import Foundation

typealias O = NovelMigrationPlan.Old
typealias N = NovelMigrationPlan.New
var checks = 0
var failures = 0

func expect<T: Equatable>(_ got: T, _ want: T, _ label: String) {
    checks += 1
    if got != want { failures += 1; print("FAIL \(label)\n  got  \(got)\n  want \(want)") }
}

let d1 = Date(timeIntervalSince1970: 1_000)
let d2 = Date(timeIntervalSince1970: 2_000)
let d3 = Date(timeIntervalSince1970: 3_000)
func readIds(_ u: [NovelMigrationPlan.Update]) -> [String] { u.filter(\.isRead).map(\.id) }

// 1. Numbers on both sides: read up to the highest read number, the rest untouched.
do {
    let old = (1...10).map { O(number: Double($0), isRead: $0 <= 6, readAt: $0 <= 6 ? d1 : nil) }
    let new = (1...12).map { N(id: "n\($0)", number: Double($0)) }
    let u = NovelMigrationPlan.updates(old: old, new: new)
    expect(readIds(u), (1...6).map { "n\($0)" }, "numbered: read 1–6")
    expect(u.count, 6, "numbered: nothing else changes")
}

// 2. Read by number even when the new source numbers past a gap (old skipped 4).
do {
    let old = [1, 2, 3, 5].map { O(number: Double($0), isRead: true, readAt: d2) }
    let new = (1...6).map { N(id: "n\($0)", number: Double($0)) }
    expect(readIds(NovelMigrationPlan.updates(old: old, new: new)), (1...5).map { "n\($0)" }, "gap: 4 counts as read")
}

// 3. Chapter in progress keeps its place; a finished one doesn't carry a scroll position.
do {
    let old = [O(number: 1, isRead: true, readAt: d1, readingSeconds: 300, scrollPercent: 1),
               O(number: 2, isRead: false, readAt: nil, readingSeconds: 120, scrollPercent: 0.4)]
    let u = NovelMigrationPlan.updates(old: old, new: [N(id: "a", number: 1), N(id: "b", number: 2), N(id: "c", number: 3)])
    expect(u, [.init(id: "a", isRead: true, readAt: d1, readingSeconds: 300, scrollPercent: nil, isBookmarked: false),
               .init(id: "b", isRead: false, readAt: nil, readingSeconds: 120, scrollPercent: 0.4, isBookmarked: false)],
           "progress + time carried")
}

// 4. Read date: the matching chapter's, else the closest read one below — never now.
do {
    let old = [O(number: 1, isRead: true, readAt: d1), O(number: 3, isRead: true, readAt: d3)]
    let u = NovelMigrationPlan.updates(old: old, new: [N(id: "1", number: 1), N(id: "2", number: 2), N(id: "3", number: 3)])
    expect(u.map(\.readAt), [d1, d1, d3], "read dates")
}

// 5. Bookmarks carry by number, even on an unread chapter.
do {
    let old = [O(number: 1, isRead: true, readAt: d1), O(number: 7, isRead: false, readAt: nil, isBookmarked: true)]
    let u = NovelMigrationPlan.updates(old: old, new: (1...8).map { N(id: "n\($0)", number: Double($0)) })
    expect(u.filter(\.isBookmarked).map(\.id), ["n7"], "bookmark")
}

// 6. No numbers on the old side → by position.
do {
    let old = (0..<5).map { O(number: nil, isRead: $0 < 3, readAt: $0 < 3 ? d2 : nil) }
    let new = (0..<8).map { N(id: "p\($0)", number: nil) }
    let u = NovelMigrationPlan.updates(old: old, new: new)
    expect(readIds(u), ["p0", "p1", "p2"], "position: first 3 read")
    expect(u.compactMap(\.readAt), [d2, d2, d2], "position: read dates kept")
}

// 7. Numbers only on the old side → position too (new source unnumbered).
do {
    let old = (1...4).map { O(number: Double($0), isRead: $0 <= 2, readAt: d1) }
    let new = (0..<4).map { N(id: "q\($0)", number: nil) }
    expect(readIds(NovelMigrationPlan.updates(old: old, new: new)), ["q0", "q1"], "old numbered, new not")
}

// 8. Nothing read at all, one chapter in progress → only that position carries.
do {
    let old = [O(number: nil, isRead: false, readAt: nil), O(number: nil, isRead: false, readAt: nil, scrollPercent: 0.2)]
    let u = NovelMigrationPlan.updates(old: old, new: [N(id: "x", number: nil), N(id: "y", number: nil)])
    expect(u.map(\.id), ["y"], "unread, in progress")
    expect(u.first?.isRead, false, "unread stays unread")
}

// 9. Empty old list → nothing.
expect(NovelMigrationPlan.updates(old: [], new: [N(id: "z", number: 1)]).count, 0, "empty old")

// 10. Novel chapter names → numbers (the plan's input on a real list).
do {
    let names = ["Prologue", "Chapter 1 - The Start", "Chapter 2: Rain", "Chapter 3", "Side Story: Beach", "Chapter 4"]
    let n = ChapterRecognition.numbers(mangaTitle: "My Novel", names: names, sourceNumbers: names.map { _ in nil })
    expect(n[1], 1, "name: Chapter 1 - The Start")
    expect(n[3], 3, "name: Chapter 3")
    expect(n[5], 4, "name: Chapter 4")
    let wetried = ["Ch. 120 The Duel", "Ch. 121 Aftermath"]
    let w = ChapterRecognition.numbers(mangaTitle: "X", names: wetried, sourceNumbers: [nil, nil])
    expect(w, [120, 121], "name: Ch. 120")
}

// 11. NovelBin numbers by position ("Chapter 0" = 1): names win, so both sources line up.
do {
    let names = (0...5).map { "Chapter \($0)" }
    let n = NovelMigrationPlan.numbers(title: "ORV", names: names, pluginNumbers: (1...6).map { Double($0) })
    expect(n, (0...5).map { Optional(Double($0)) }, "names beat positional plugin numbers")
    let blank = ["Prologue", "The Start", "Rain"]
    expect(NovelMigrationPlan.numbers(title: "X", names: blank, pluginNumbers: [1, 2, 3]), [1, 2, 3],
           "no number in any name → plugin numbers")
    expect(NovelMigrationPlan.numbers(title: "X", names: blank, pluginNumbers: [nil, nil, nil]), [nil, nil, nil],
           "nothing at all → nil (position fallback)")
}

if failures > 0 { print("\(failures) of \(checks) checks FAILED"); exit(1) }
print("OK \(checks) checks")
