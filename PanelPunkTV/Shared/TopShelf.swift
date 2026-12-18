import Foundation
import CryptoKit

enum ShelfLayout: String, CaseIterable, Codable {
    case posters = "Posters"
    case landscape = "Landscape"
    case fullScreen = "Full Screen"
}

enum ShelfSection: String, Codable, CaseIterable {
    case resume = "Resume"
    case releases = "New Releases"

    // Keep the serialized value stable for saved snapshots and deep-link tokens.
    var displayTitle: String { self == .resume ? "Continue Reading" : rawValue }
}

// Home fetches images without the app's cookies, headers or file access.
// Only publish recognized public artwork, never a server endpoint or signed URL.
enum ShelfArtwork {
    static func publicURL(_ url: URL?) -> URL? {
        guard let url = url?.absoluteURL, url.scheme == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.fragment == nil, url.port == nil,
              ["jpg", "jpeg", "webp", "png"].contains(url.pathExtension.lowercased()) else { return nil }
        let path = url.path
        guard !path.contains("\\"), !path.split(separator: "/").contains("..") else { return nil }
        // Pullbox appends a numeric cache timestamp to League of Comic Geeks covers.
        if let query = url.query {
            guard !query.isEmpty, query.count <= 13, query.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        }
        switch host {
        case "batcave.biz", "www.batcave.biz":
            guard path.hasPrefix("/uploads/posts/") else { return nil }
        case "xoxocomic.com", "www.xoxocomic.com":
            guard path.hasPrefix("/images/") else { return nil }
        case "blogger.googleusercontent.com", "1.bp.blogspot.com", "2.bp.blogspot.com",
             "3.bp.blogspot.com", "4.bp.blogspot.com":
            break
        case "s3.amazonaws.com":
            guard path.hasPrefix("/comicgeeks/comics/covers/") else { return nil }
        case "comicgeeks.s3.amazonaws.com", "leagueofcomicgeeks.com":
            guard path.hasPrefix("/comics/covers/") else { return nil }
        case "metron.cloud", "static.metron.cloud", "cdn.metron.cloud":
            guard path.hasPrefix("/media/") || path.hasPrefix("/issue/") else { return nil }
        default:
            return nil
        }
        return url
    }
}

// Library paths, source accounts and full release records stay inside the app.
struct ShelfCard: Codable, Equatable {
    let section: ShelfSection
    let id: String
    let title: String
    let detail: String
    let progress: Double
    let artwork: String
    // Optional so a shelf saved by build 35 still decodes after an upgrade.
    let publicCover: URL?

    func imageURL(local: () -> URL?) -> URL? {
        ShelfArtwork.publicURL(publicCover) ?? local()
    }

    // Keep the deep link stable but invalidate cached Home placeholders when
    // the underlying image, delivery method or layout changes.
    func itemIdentifier(image: URL) -> String {
        let imageKey = image.isFileURL ? image.lastPathComponent : image.absoluteString
        return Self.digest(id + artwork + imageKey)
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func token(_ section: ShelfSection, scope: String, key: String) -> String {
        digest([section.rawValue, scope, key].joined(separator: "\u{0}"))
    }

    init(_ section: ShelfSection, scope: String, key: String, title: String,
         detail: String, progress: Double = 0, imageKey: String, cover: URL? = nil) {
        self.section = section
        id = Self.token(section, scope: scope, key: key)
        self.title = title
        self.detail = detail
        self.progress = progress.isFinite ? min(1, max(0, progress)) : 0
        artwork = Self.digest(id + imageKey)
        let localReader = scope == "local-batcave" || scope == "local-xoxocomics"
        publicCover = section == .releases || localReader ? ShelfArtwork.publicURL(cover) : nil
    }

    var link: URL { URL(string: "panelpunktv://shelf/" + id)! }
}

struct ShelfSnapshot: Codable, Equatable {
    static let counts = 0...10
    let layout: ShelfLayout
    let cards: [ShelfCard]

    init(layout: ShelfLayout, resume: [ShelfCard], releases: [ShelfCard], resumeCount: Int, releaseCount: Int) {
        self.layout = layout
        func take(_ values: [ShelfCard], _ count: Int) -> [ShelfCard] {
            var seen = Set<String>()
            return Array(values.filter { seen.insert($0.id).inserted }.prefix(min(Self.counts.upperBound, max(0, count))))
        }
        cards = take(resume, resumeCount) + take(releases, releaseCount)
    }

    func card(for url: URL) -> ShelfCard? {
        cards.first { $0.link.absoluteString == url.absoluteString }
    }
}
