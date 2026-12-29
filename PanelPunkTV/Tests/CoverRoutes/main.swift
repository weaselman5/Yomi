import Foundation

let routes = TVCoverRoutes()
let cover = "https://example.org/cover.jpg"
let handle = "keiyoushi-image://019764db-66b1-4ecd-aa7a-8eaeadb48297"
let scope = "batcave"
routes.remember(scope: scope, path: cover, comicID: "book", proxy: handle)
precondition(routes.fallback(scope: scope, path: cover, comicID: nil)?.absoluteString == handle)
precondition(routes.fallback(scope: scope, path: nil, comicID: "book")?.absoluteString == handle)
precondition(routes.fallback(scope: "other", path: cover, comicID: "book") == nil)
precondition(TVCoverRoutes().fallback(scope: scope, path: cover, comicID: "book") == nil)
for invalid in ["https://example.org", "file:///tmp/book", "keiyoushi-image://", "keiyoushi-image://x?q=1"] {
    routes.remember(scope: scope, path: cover, comicID: "book", proxy: invalid)
    precondition(routes.fallback(scope: scope, path: cover, comicID: "book")?.absoluteString == handle)
}
let newer = "keiyoushi-image://abcd"
routes.remember(scope: scope, path: cover, comicID: "book", proxy: newer)
precondition(routes.fallback(scope: scope, path: cover, comicID: "book")?.absoluteString == newer)
print("Cover route tests passed")
let home = URL(string: "https://batcave.biz")!
for host in ["batcave.biz", "cdn.batcave.biz"] {
    precondition(TVCoverRoutes.belongsToSource(URL(string: "https://"+host+"/a")!, home: home))
}
for host in ["comicvine.gamespot.com", "notbatcave.biz", "batcave.biz.example.org", "batcave.biz:8443"] {
    precondition(!TVCoverRoutes.belongsToSource(URL(string: "https://"+host+"/a")!, home: home))
}
