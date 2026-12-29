import Foundation

enum BatCaveIssueLink {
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
