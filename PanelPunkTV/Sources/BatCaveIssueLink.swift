import Foundation

enum BatCaveIssueLink {
    // Use the browser's ordinary URL handoff. Its BitPunk-only mode redirects Back to the game library.
    static func browser(_ page: URL) -> URL? {
        guard resolve(page.absoluteString) == page else { return nil }
        var parts = URLComponents()
        parts.scheme = "appletvbrowser"
        parts.host = "open"
        parts.queryItems = [URLQueryItem(name: "url", value: page.absoluteString)]
        return parts.url
    }

    static func resolve(_ path: String?) -> URL? {
        guard let path, !path.isEmpty, !path.contains("\\"),
              let home = URL(string: "https://batcave.biz/"),
              let url = URL(string: path, relativeTo: home)?.absoluteURL,
              url.scheme == "https", let host = url.host?.lowercased(),
              host == "batcave.biz" || host == "www.batcave.biz",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              !url.path.isEmpty, url.path != "/" else { return nil }
        return url
    }
}
