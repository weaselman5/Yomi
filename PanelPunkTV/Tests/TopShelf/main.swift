import Foundation

func make(_ section: ShelfSection, _ key: String, progress: Double = 0) -> ShelfCard {
    ShelfCard(section, scope: "private-server", key: key, title: "Title", detail: "Page 7",
              progress: progress, imageKey: "https://private-image")
}

precondition(ShelfSection(rawValue: "Resume")?.displayTitle == "Continue Reading")
precondition(ShelfSection.releases.displayTitle == "New Releases")
let issue = make(.resume, "issue", progress: 0.42)
let release = make(.releases, "issue")
let more = (0..<15).map { make(.releases, String($0)) }
for layout in ShelfLayout.allCases {
    let shelf = ShelfSnapshot(layout: layout, resume: [issue, issue, make(.resume, "other")],
                              releases: [release] + more, resumeCount: 2, releaseCount: 6)
    let data = try JSONEncoder().encode(shelf)
    precondition(!String(decoding: data, as: UTF8.self).contains("private"))
    let decoded = try JSONDecoder().decode(ShelfSnapshot.self, from: data)
    precondition(decoded == shelf && decoded.cards.count == 8)
    precondition(decoded.cards[0].progress == 0.42 && decoded.cards[2].section == .releases)
    precondition(decoded.card(for: issue.link) == issue && decoded.card(for: release.link) == release)
    precondition(decoded.card(for: URL(string: issue.link.absoluteString + "?inject=1")!) == nil)
    precondition(decoded.card(for: make(.resume, "missing").link) == nil)
    precondition(ShelfCard.token(.resume, scope: "other", key: "issue") != issue.id)
    let hidden = ShelfSnapshot(layout: layout, resume: [issue], releases: more, resumeCount: 0, releaseCount: 99)
    precondition(hidden.cards.count == 10 && hidden.card(for: issue.link) == nil)
    precondition(ShelfSnapshot(layout: layout, resume: [issue], releases: more, resumeCount: -1, releaseCount: 0).cards.isEmpty)
}
print("PASS TV Top Shelf layouts, counts, progress, scoped links and privacy")

let poster = URL(string: "https://batcave.biz/uploads/posts/hd/1234.webp")!
let pullbox = URL(string: "https://s3.amazonaws.com/comicgeeks/comics/covers/medium-8133696.jpg?1797008852")!
let local = URL(fileURLWithPath: "/tmp/cover.jpg")
let localCard = ShelfCard(.resume, scope: "local-batcave", key: "1", title: "A",
                          detail: "Page 2", imageKey: "v1", cover: poster)
let releaseCard = ShelfCard(.releases, scope: "reader", key: "2", title: "B",
                            detail: "", imageKey: "v1", cover: pullbox)
for card in [localCard, releaseCard] {
    let bytes = try JSONEncoder().encode(card)
    let restored = try JSONDecoder().decode(ShelfCard.self, from: bytes)
    let image = restored.imageURL { preconditionFailure("Public images must not touch the file cache") }
    precondition(image == (card.section == .resume ? poster : pullbox))
    precondition(card.itemIdentifier(image: image!) != card.id)
    precondition(card.itemIdentifier(image: image!) != card.itemIdentifier(image: local))
    precondition(restored.link == card.link)
    var legacy = try JSONSerialization.jsonObject(with: bytes) as! [String:Any]
    legacy.removeValue(forKey: "publicCover")
    let old = try JSONDecoder().decode(ShelfCard.self, from: JSONSerialization.data(withJSONObject: legacy))
    precondition(old.imageURL { local } == local && old.link == card.link)
}
let privateCard = ShelfCard(.resume, scope: "https://private.example", key: "1",
                            title: "A", detail: "", imageKey: "v1", cover: poster)
precondition(privateCard.publicCover == nil && privateCard.imageURL { local } == local)
for value in ["https://xoxocomic.com/images/series/test.jpg", "https://metron.cloud/media/issue/abc.jpg",
              "https://blogger.googleusercontent.com/img/b/test.png"] {
    precondition(ShelfArtwork.publicURL(URL(string: value))?.absoluteString == value)
}
for value in ["https://user:pass@batcave.biz/uploads/posts/hd/test.jpg", "https://private.example/test.png",
              "https://s3.amazonaws.com/other-bucket/cover.jpg", "https://batcave.biz.example/uploads/posts/hd/test.jpg",
              "https://metron.cloud/api/private.jpg", "http://xoxocomic.com/images/test.jpg",
              poster.absoluteString + "?token=secret", poster.absoluteString + "#private", local.absoluteString] {
    let card = ShelfCard(.releases, scope: "test", key: "2", title: "B", detail: "", imageKey: value, cover: URL(string: value))
    let bytes = try JSONEncoder().encode(card)
    precondition(card.publicCover == nil && !String(decoding: bytes, as: UTF8.self).contains(value))
}
print("PASS TV public artwork, private fallback, cache identity and build 35 migration")
