import Foundation

func make(_ section: ShelfSection, _ key: String, progress: Double = 0) -> ShelfCard {
    ShelfCard(section, scope: "private-server", key: key, title: "Title", detail: "Page 7",
              progress: progress, imageKey: "https://private-image")
}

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
