import Foundation
import CryptoKit
import ImageIO

enum TVExtension: String, CaseIterable, Sendable {
    case batcave, xoxocomics
    var name: String { self == .batcave ? "BatCave" : "XOXO Comics" }
    var home: URL { URL(string: self == .batcave ? "https://batcave.biz" : "https://xoxocomic.com")! }
    var sourceID: String { self == .batcave ? "7422099479605463706" : "2385956107618754468" }
    static var available: Bool {
        KeiyoushiJVMHost.isAvailable && allCases.allSatisfy {
            FileManager.default.fileExists(atPath: TVEngine.directory.appendingPathComponent($0.rawValue + ".apk").path)
        }
    }
    static func key(_ value: String) -> Int {
        SHA256.hash(data: Data(value.utf8)).prefix(8).reduce(0) { ($0 << 8) | Int($1) } & Int.max
    }
}

struct TVExtensionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// Only bundled, hash-checked APKs are visible to the JNI host.
actor TVEngine {
    static let shared = TVEngine()
    static let directory = Bundle.main.bundleURL.appendingPathComponent("Extensions")
    static let agent = "Mozilla/5.0 (Apple TV) AppleWebKit/605.1.15 PanelPunk/1.0"
    private var handles: [TVExtension: String] = [:]
    private var headers: [TVExtension: [String: String]] = [:]
    private let startup = Task<Void, Error> {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            KeiyoushiJVMHost.shared.startEngine(withAPKDirectory: TVEngine.directory.path) { error in
                if let error { cont.resume(throwing: TVExtensionError(message: error)) }
                else { cont.resume() }
            }
        }
    }

    private func call<T: Decodable>(_ ext: TVExtension, _ method: String, _ params: [String: Any] = [:]) async throws -> T {
        try await startup.value
        for _ in 0...1 {
            try Task.checkCancellation()
            var body = params
            body["method"] = method
            body["sourceId"] = ext.sourceID
            if let handle = handles[ext] { body["extensionId"] = handle }
            else { body["apkPath"] = Self.directory.appendingPathComponent(ext.rawValue + ".apk").path }
            let json = try JSONSerialization.data(withJSONObject: body)
            let (status, data, handle) = await KeiyoushiJVMHost.shared.call(withRequest: json, userAgent: Self.agent, cookies: nil)
            #if targetEnvironment(simulator)
            if status != 200 { NSLog("%@ %@ %d %@", ext.name, method, status, String(decoding: data.prefix(220), as: UTF8.self)) }
            #endif
            if status == 409 { handles[ext] = nil; continue }
            if let handle { handles[ext] = handle }
            guard status == 200 else {
                let msg = String(decoding: data.prefix(2048), as: UTF8.self)
                if ext == .batcave && ([401,403].contains(status) || msg.localizedCaseInsensitiveContains("cloudflare") || msg.localizedCaseInsensitiveContains("Open in WebView")) {
                    throw TVSourceError.verification
                }
                if status == 401 || status == 403 {
                    throw TVExtensionError(message: "\(ext.name) denied access (HTTP \(status)). Try another source in Settings.")
                }
                let denied = msg.localizedCaseInsensitiveContains("cloudflare") || msg.contains("403")
                throw TVExtensionError(message: denied
                    ? "\(ext.name) requires website verification. Choose another source in Settings."
                    : "\(ext.name) could not complete \(method) (\(status)). Try again or switch sources.")
            }
            return try JSONDecoder().decode(T.self, from: data)
        }
        throw TVSourceError.invalidResponse
    }

    func cachedHeaders(_ ext: TVExtension) -> [String: String] { headers[ext] ?? [:] }

    func prepare(_ ext: TVExtension) async throws -> [String: String] {
        if let ready = headers[ext] { return ready }
        let flat: [String] = try await call(ext, "headersManga")
        guard flat.count.isMultiple(of: 2) else { throw TVSourceError.invalidResponse }
        var values: [String: String] = [:]
        for i in stride(from: 0, to: flat.count, by: 2) { values[flat[i]] = flat[i+1] }
        headers[ext] = values
        return values
    }

    private struct Manga: Decodable {
        let url: String
        let title: String
        let thumbnail_url, thumbnail_proxy_url, author, description, genre: String?
    }
    private let covers = TVCoverRoutes()

    private func rememberCover(_ item: Manga, path: String, source: TVExtension) {
        covers.remember(scope: source.rawValue, path: item.thumbnail_url,
                        comicID: "suwayomi_\(source.sourceID)_\(TVExtension.key(path))",
                        proxy: item.thumbnail_proxy_url)
    }

    func coverFallback(_ source: TVExtension, path: String?, comicID: String?) -> URL? {
        covers.fallback(scope: source.rawValue, path: path, comicID: comicID)
    }

    private struct Catalog: Decodable { let mangas: [Manga]; let hasNextPage: Bool? }
    private struct Chapter: Decodable {
        let name, url: String
        let chapter_number: Float?
        let date_upload: Int64?
        let scanlator: String?
    }
    private struct Page: Decodable { let imageUrl: String?; let headers: [String:String]? }

    func catalog(_ ext: TVExtension, page: Int, search: String, latest: Bool) async throws -> SuwayomiMangaPage {
        var params: [String: Any] = ["page":page]
        var method = latest ? "getLatestManga" : "getPopularManga"
        if !search.isEmpty {
            method = "getSearchManga"
            params["search"] = search
            params["filterList"] = [String]()
        }
        let result: Catalog = try await call(ext, method, params)
        for item in result.mangas { rememberCover(item, path: item.url, source: ext) }
        return .init(mangaList: result.mangas.map {
            .init(id: TVExtension.key($0.url), title: $0.title, thumbnailUrl: $0.thumbnail_url, url: $0.url)
        }, hasNextPage: result.hasNextPage ?? false)
    }

    func detail(_ ext: TVExtension, _ path: String) async throws -> SuwayomiMangaDetail {
        let item: Manga = try await call(ext, "getDetailsManga", ["mangaData":["url":path]])
        rememberCover(item, path: path, source: ext)
        return .init(id: TVExtension.key(path), title: item.title, thumbnailUrl: item.thumbnail_url,
                     author: item.author, description: item.description, genre: item.genre?.components(separatedBy: ","), status: nil)
    }

    func issues(_ ext: TVExtension, _ path: String) async throws -> [SuwayomiChapterItem] {
        let items: [Chapter] = try await call(ext, "getChapterList", ["mangaData":["url":path]])
        return items.enumerated().map { index, item in
            .init(id: TVExtension.key(item.url), index: index, name: item.name, chapterNumber: item.chapter_number ?? -1,
                  pageCount: nil, uploadDate: item.date_upload, scanlator: item.scanlator, read: nil, path: item.url)
        }
    }

    func pages(_ ext: TVExtension, _ issue: SuwayomiChapterItem) async throws -> [TVComicPage] {
        guard let path = issue.path else { throw TVSourceError.invalidResponse }
        let items: [Page] = try await call(ext, "getPageList", ["chapterData":["url":path,"name":issue.name]])
        #if targetEnvironment(simulator)
        if let first = items.first?.imageUrl, let url = URL(string: first) {
            NSLog("Page delivery %@ %@ %@", url.scheme ?? "", url.scheme == "https" ? url.host ?? "" : "JNI", url.pathExtension)
        }
        #endif
        guard (1...5000).contains(items.count) else { throw TVSourceError.emptyIssue }
        return try items.enumerated().map { index, item in
            guard let raw = item.imageUrl, let url = URL(string: raw), ["https","keiyoushi-image"].contains(url.scheme) else {
                throw TVSourceError.invalidImage
            }
            return TVComicPage(id: "\(issue.id):\(index)", url: url, headers: item.headers)
        }
    }
}

#if targetEnvironment(simulator)
enum TVEngineCheck {
    // Engine checks are deterministic. Record live service availability separately.
    static func run() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("result.txt")
        var report = ""
        var loaded = 0
        for ext in TVExtension.allCases {
            do {
                _ = try await TVEngine.shared.prepare(ext)
                loaded += 1
                report += "\(ext.name) loaded\n"
            } catch {
                report += "\(ext.name) failed to load. \(error.localizedDescription)\n"
            }
        }
        if loaded == TVExtension.allCases.count {
            for ext in TVExtension.allCases {
                if ext == .batcave {
                    do {
                        let feed = try await TVComicSource(local: ext).catalog(ext.sourceID, page: 1, latest: true)
                        report += "BatCave Latest returned \(feed.mangaList.count) titles\n"
                    } catch { report += "BatCave Latest failed. \(error.localizedDescription)\n" }
                }
                var step = "catalog"
                do {
                    let source = TVComicSource(local: ext)
                    let catalog = try await source.catalog(ext.sourceID, page: 1)
                    report += "\(ext.name) returned \(catalog.mangaList.count) titles\n"
                    for (index, first) in catalog.mangaList.prefix(3).enumerated() {
                        do {
                            step = "issues"
                            let issues = try await source.issues(first.id, path: first.url)
                            report += "\(ext.name) sample \(index+1) returned \(issues.count) issues\n"
                            guard let issue = issues.first else { continue }
                            step = "page list"
                            let pages = try await source.pages(first.id, issue)
                            report += "\(ext.name) returned \(pages.count) pages\n"
                            for (n, page) in pages.prefix(3).enumerated() {
                                step = "image \(n+1)"
                                do {
                                    let bytes = try await source.request(page.url, headers: page.headers)
                                    guard let input = CGImageSourceCreateWithData(bytes as CFData, nil),
                                          let image = CGImageSourceCreateImageAtIndex(input, 0, nil) else {
                                        throw TVSourceError.invalidImage
                                    }
                                    report += "\(ext.name) sample \(index+1) page \(n+1) decoded \(image.width)x\(image.height)\n"
                                } catch {
                                    report += "\(ext.name) sample \(index+1) page \(n+1) failed. \(error.localizedDescription)\n"
                                }
                            }
                        } catch {
                            report += "\(ext.name) sample \(index+1) stopped at \(step). \(error.localizedDescription)\n"
                        }
                    }
                } catch {
                    report += "\(ext.name) stopped at \(step). \(error.localizedDescription)\n"
                }
            }
            report += "PASS local extension loading\n"
        }
        try? report.write(to: file, atomically: true, encoding: .utf8)
    }
}
#endif
