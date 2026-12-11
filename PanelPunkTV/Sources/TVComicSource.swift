import Foundation
import Security

struct SuwayomiSource: Codable, Identifiable {
    let id: String
    let name: String
    let lang: String
    let iconUrl: String
    let supportsLatest: Bool
    let isNsfw: Bool
}

struct SuwayomiMangaItem: Codable, Identifiable {
    let id: Int
    let title: String
    let thumbnailUrl: String?
    let url: String?
}

struct SuwayomiMangaPage: Codable {
    let mangaList: [SuwayomiMangaItem]
    let hasNextPage: Bool
}

struct SuwayomiMangaDetail: Codable {
    let id: Int
    let title: String
    let thumbnailUrl: String?
    let author: String?
    let description: String?
    let genre: [String]?
    let status: String?
}

struct SuwayomiChapterItem: Codable, Identifiable {
    let id: Int
    let index: Int
    let name: String
    let chapterNumber: Float
    let pageCount: Int?
    let uploadDate: Int64?
    let scanlator: String?
    let read: Bool?
}

enum TVSourceError: LocalizedError {
    case configuration, invalidResponse, http(Int, String?), emptyIssue, invalidImage

    var errorDescription: String? {
        switch self {
        case .configuration: return "Enter the HTTPS address of your authorized Suwayomi server in Settings."
        case .invalidResponse: return "The server returned an invalid response."
        case let .http(status, retry):
            if status == 429 {
                return retry.map { "Server rate limit reached. Retry after \($0)." }
                    ?? "Server rate limit reached. Try again later."
            }
            if status == 401 || status == 403 { return "The server denied access. Check your source credentials." }
            return "The source returned HTTP \(status)."
        case .emptyIssue: return "This source returned no pages for this issue."
        case .invalidImage: return "The source did not return a readable image."
        }
    }
}

enum TVSourceCredentials {
    private static let service = "PanelPunkTV.Suwayomi"

    static func password(for account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true
        ]
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ password: String, for account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let data = Data(password.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

final class TVSourceSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let original = task.originalRequest?.url, let target = request.url,
              original.scheme == target.scheme, original.host == target.host,
              original.port == target.port else { completionHandler(nil); return }
        completionHandler(request)
    }
}

struct TVComicSource {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 3
        config.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 96 << 20)
        return URLSession(configuration: config, delegate: TVSourceSessionDelegate(), delegateQueue: nil)
    }()

    let base: URL
    let authorization: String?
    var scope: String { base.absoluteString }

    init(address: String, username: String) throws {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw TVSourceError.configuration }
        base = url
        let password = TVSourceCredentials.password(for: Self.account(base: url, username: username))
        authorization = username.isEmpty ? nil : "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
    }

    static func account(base: URL, username: String) -> String {
        "\(base.absoluteString)\n\(username)"
    }

    func request(_ url: URL, accept: String? = nil) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 25)
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        if url.scheme == base.scheme, url.host == base.host, url.port == base.port {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw TVSourceError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw TVSourceError.http(http.statusCode, http.value(forHTTPHeaderField: "Retry-After"))
        }
        return data
    }

    func endpoint(_ path: String) -> URL { base.appendingPathComponent("api/v1/" + path) }

    func artwork(_ path: String?) -> URL? {
        guard let path, let url = URL(string: path, relativeTo: base)?.absoluteURL,
              url.scheme == "https" else { return nil }
        return url
    }

    private func fetch<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        guard var target = URLComponents(url: endpoint(path), resolvingAgainstBaseURL: false) else {
            throw TVSourceError.configuration
        }
        target.queryItems = query.isEmpty ? nil : query
        guard let url = target.url else { throw TVSourceError.configuration }
        return try JSONDecoder().decode(T.self, from: await request(url, accept: "application/json"))
    }

    func sources() async throws -> [SuwayomiSource] {
        let sources: [SuwayomiSource] = try await fetch("source/list")
        return sources.filter { $0.id.range(of: #"^-?[0-9]+$"#, options: .regularExpression) != nil }
    }

    func catalog(_ id: String, page: Int, search: String = "", latest: Bool = false) async throws -> SuwayomiMangaPage {
        if !search.isEmpty {
            return try await fetch("source/\(id)/search/\(page)", query: [.init(name: "searchTerm", value: search)])
        }
        return try await fetch("source/\(id)/\(latest ? "latest" : "popular")/\(page)")
    }

    func detail(_ manga: Int) async throws -> SuwayomiMangaDetail { try await fetch("manga/\(manga)") }

    func issues(_ manga: Int) async throws -> [SuwayomiChapterItem] {
        try await fetch("manga/\(manga)/chapters", query: [.init(name: "onlineFetch", value: "true")])
    }

    func pages(_ manga: Int, _ issue: SuwayomiChapterItem) async throws -> [TVComicPage] {
        let path = "manga/\(manga)/chapter/\(issue.index)"
        let chapter: SuwayomiChapterItem = try await fetch(path, query: [.init(name: "onlineFetch", value: "true")])
        guard let count = chapter.pageCount, (1...5000).contains(count) else { throw TVSourceError.emptyIssue }
        return (0..<count).map { TVComicPage(id: "\(issue.id):\($0)", url: endpoint(path + "/page/\($0)")) }
    }
}
