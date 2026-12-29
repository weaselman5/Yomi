import Foundation
import Security
import CryptoKit

struct SuwayomiSource: Codable, Identifiable {
    let id: String
    let name: String
    let lang: String
    let iconUrl: String
    let supportsLatest: Bool
    let isNsfw: Bool
}

struct SuwayomiMangaItem: Codable, Identifiable, Sendable {
    let id: Int
    let title: String
    let thumbnailUrl: String?
    let url: String?
}

struct SuwayomiMangaPage: Codable, Sendable {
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
    var path: String? = nil
}

enum TVSourceError: LocalizedError {
    case missingPage, verification
    case configuration, invalidResponse, http(Int, String?), emptyIssue, invalidImage

    var errorDescription: String? {
        switch self {
        case .missingPage: return "XOXO marked this page as missing. Retry, or move to another page."
        case .verification: return "BatCave denied access. It may require a browser check. Retry later or select another source."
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

struct TVComicSource: Sendable {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 3
        config.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 96 << 20)
        return URLSession(configuration: config, delegate: TVSourceSessionDelegate(), delegateQueue: nil)
    }()

    private var local: TVExtension? = nil
    var isBatCave: Bool { local == .batcave }
    init(local: TVExtension) {
        self.local = local
        base = local.home
        scope = "local-" + local.rawValue
        authorization = nil
    }

    let base: URL
    private let authorization: String?
    let scope: String

    init(address: String, username: String) throws {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw TVSourceError.configuration }
        base = url
        let password = TVSourceCredentials.password(for: Self.account(base: url, username: username))
        authorization = username.isEmpty ? nil : "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        scope = SHA256.hash(data: Data(Self.account(base: url, username: username).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func account(base: URL, username: String) -> String {
        "\(base.absoluteString)\n\(username)"
    }

    func request(_ url: URL, accept: String? = nil, headers: [String: String]? = nil, fresh: Bool = false, cover: Bool = false) async throws -> Data {
        if local != nil, url.scheme == "keiyoushi-image", let id = url.host {
            let (status, type, bytes) = await KeiyoushiJVMHost.shared.image(withId: id)
            #if targetEnvironment(simulator)
            NSLog("Extension image status %d type %@ bytes %d", status, type ?? "unknown", bytes?.count ?? 0)
            #endif
            guard status == 200, let bytes else { throw TVSourceError.invalidImage }
            return bytes
        }
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
            throw TVSourceError.invalidImage
        }
        var request = URLRequest(url: url, timeoutInterval: 25)
        // XOXO sometimes marks HTML error pages as cacheable for a month.
        if fresh || local == .xoxocomics { request.cachePolicy = .reloadIgnoringLocalCacheData }
        if let local, !cover || TVCoverRoutes.belongsToSource(url, home: local.home) {
            // A stored thumbnail is usable even when the extension cannot start.
            // Page requests still require the reader's full setup.
            let fields: [String: String]
            if cover {
                fields = await TVEngine.shared.cachedHeaders(local)
            } else {
                fields = try await TVEngine.shared.prepare(local)
            }
            for (key,value) in fields.merging(headers ?? [:], uniquingKeysWith: { _, page in page })
                where ["referer","origin","accept","accept-language"].contains(key.lowercased()) {
                request.setValue(value, forHTTPHeaderField: key)
            }
            if request.value(forHTTPHeaderField: "Referer") == nil {
                request.setValue(local.home.absoluteString + "/", forHTTPHeaderField: "Referer")
            }
            if request.value(forHTTPHeaderField: "Accept") == nil {
                request.setValue("image/*", forHTTPHeaderField: "Accept")
            }
            request.setValue(TVEngine.agent, forHTTPHeaderField: "User-Agent")
        }
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        if url.scheme == base.scheme, url.host == base.host, url.port == base.port {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw TVSourceError.invalidResponse }
        #if targetEnvironment(simulator)
        if local != nil { NSLog("Direct image %@ status %d type %@ bytes %d", url.host ?? "", http.statusCode, http.mimeType ?? "", data.count) }
        #endif
        if local == .batcave, [401,403].contains(http.statusCode) { throw TVSourceError.verification }
        if local == .xoxocomics, http.statusCode == 404, http.mimeType?.hasPrefix("image/") == true { return data }
        if local != nil, http.mimeType == "text/html" {
            if local == .xoxocomics, String(decoding: data.prefix(256 * 1024), as: UTF8.self).contains("error-404") {
                throw TVSourceError.missingPage
            }
            throw TVSourceError.invalidImage
        }
        guard (200..<300).contains(http.statusCode) else {
            throw TVSourceError.http(http.statusCode, http.value(forHTTPHeaderField: "Retry-After"))
        }
        return data
    }

    func endpoint(_ path: String) -> URL { base.appendingPathComponent("api/v1/" + path) }

    func coverFallback(path: String?, comicID: String?) async -> URL? {
        guard let local else { return nil }
        return await TVEngine.shared.coverFallback(local, path: path, comicID: comicID)
    }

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
        if let local {
            return [.init(id: local.sourceID, name: local.name, lang: "en", iconUrl: "", supportsLatest: true, isNsfw: false)]
        }
        let sources: [SuwayomiSource] = try await fetch("source/list")
        return sources.filter { $0.id.range(of: #"^-?[0-9]+$"#, options: .regularExpression) != nil }
    }

    func catalog(_ id: String, page: Int, search: String = "", latest: Bool = false) async throws -> SuwayomiMangaPage {
        if let local {
            guard id == local.sourceID else { throw TVSourceError.configuration }
            return try await TVEngine.shared.catalog(local, page: page, search: search, latest: latest)
        }
        if !search.isEmpty {
            return try await fetch("source/\(id)/search/\(page)", query: [.init(name: "searchTerm", value: search)])
        }
        let path = "source/\(id)/\(latest ? "latest" : "popular")/\(page)"
        guard page == 1 else { return try await fetch(path) }
        let key = "\(scope)-\(id)-\(latest ? "recent" : "popular")"
        return try await TVCatalogCache.shared.value(key, lifetime: latest ? 3600 : 86400) {
            try await fetch(path)
        }
    }

    func detail(_ manga: Int, path: String?) async throws -> SuwayomiMangaDetail {
        if let local {
            guard let path else { throw TVSourceError.invalidResponse }
            return try await TVEngine.shared.detail(local, path)
        }
        return try await fetch("manga/\(manga)")
    }

    func issues(_ manga: Int, path: String?) async throws -> [SuwayomiChapterItem] {
        if let local {
            guard let path else { throw TVSourceError.invalidResponse }
            return try await TVEngine.shared.issues(local, path)
        }
        return try await fetch("manga/\(manga)/chapters", query: [.init(name: "onlineFetch", value: "true")])
    }

    func pages(_ manga: Int, _ issue: SuwayomiChapterItem) async throws -> [TVComicPage] {
        if let local { return try await TVEngine.shared.pages(local, issue) }
        let path = "manga/\(manga)/chapter/\(issue.index)"
        let chapter: SuwayomiChapterItem = try await fetch(path, query: [.init(name: "onlineFetch", value: "true")])
        guard let count = chapter.pageCount, (1...5000).contains(count) else { throw TVSourceError.emptyIssue }
        return (0..<count).map { TVComicPage(id: "\(issue.id):\($0)", url: endpoint(path + "/page/\($0)")) }
    }
}

private actor TVCatalogCache {
    static let shared = TVCatalogCache()
    private var requests: [String: Task<SuwayomiMangaPage, Error>] = [:]

    func value(_ key: String, lifetime: TimeInterval,
               loader: @escaping @Sendable () async throws -> SuwayomiMangaPage) async throws -> SuwayomiMangaPage {
        let file = URL.cachesDirectory.appendingPathComponent("PanelPunk-Catalog", isDirectory: true)
            .appendingPathComponent(key + ".json")
        if let attributes = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
           let age = attributes.contentModificationDate.map({ Date().timeIntervalSince($0) }), age < lifetime,
           let bytes = try? Data(contentsOf: file),
           let cached = try? JSONDecoder().decode(SuwayomiMangaPage.self, from: bytes) {
            return cached
        }
        if let inFlight = requests[key] { return try await inFlight.value }
        let request = Task { try await loader() }
        requests[key] = request
        defer { requests[key] = nil }
        let result = try await request.value
        if let data = try? JSONEncoder().encode(result) {
            let folder = file.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return result
    }
}
