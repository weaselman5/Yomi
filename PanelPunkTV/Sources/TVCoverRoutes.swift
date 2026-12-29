import Foundation

/// The JVM issues temporary image handles. Only original cover URLs belong in saved comics.
struct TVCoverRoutes {
    static func belongsToSource(_ url: URL, home: URL) -> Bool {
        guard url.scheme == "https", url.port == home.port,
              let host = url.host?.lowercased(), let domain = home.host?.lowercased() else { return false }
        return host == domain || host.hasSuffix("." + domain)
    }

    private let routes = NSCache<NSString, NSURL>()

    init() { routes.countLimit = 2048 }

    private func key(_ scope: String, _ field: String, _ value: String) -> NSString {
        "\(scope)/\(field)/\(value)" as NSString
    }

    func remember(scope: String, path: String?, comicID: String, proxy: String?) {
        guard let proxy, let url = URL(string: proxy),
              url.scheme == "keiyoushi-image", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.port == nil,
              url.path.isEmpty, url.query == nil, url.fragment == nil else { return }
        routes.setObject(url as NSURL, forKey: key(scope, "id", comicID))
        if let path, !path.isEmpty {
            routes.setObject(url as NSURL, forKey: key(scope, "url", path))
        }
    }

    func fallback(scope: String, path: String?, comicID: String?) -> URL? {
        if let path, let proxy = routes.object(forKey: key(scope, "url", path)) {
            return proxy as URL
        }
        guard let comicID, let proxy = routes.object(forKey: key(scope, "id", comicID)) else { return nil }
        return proxy as URL
    }
}
