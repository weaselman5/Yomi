import Foundation

struct Book: Identifiable { let id: String }
struct Library: Codable { var libraryDates: TVLibraryDates? }

let legacy = try JSONDecoder().decode(Library.self, from: Data("{}".utf8))
precondition(legacy.libraryDates == nil)
var dates = TVLibraryDates()
let books = (1...60).map { Book(id: String($0)) }
for n in 1...59 { dates.record(String(n), at: Double(n)) }
dates.record("watchlist-only", at: 1000)
dates.record("58", at: 1)
dates.record("59", at: .nan)
dates.remove("57")
let encoded = try JSONEncoder().encode(Library(libraryDates: dates))
let decoded = try JSONDecoder().decode(Library.self, from: encoded)
let recent = decoded.libraryDates!.ordered(books)
precondition(recent.count == 58 && recent.prefix(3).map(\.id) == ["59","58","56"])
precondition(recent.prefix(TVRow.latest.previewLimit).count == 20)
precondition(!TVRow.latest.showsViewAll(count: 20) && TVRow.latest.showsViewAll(count: recent.count))
precondition(books.prefix(TVRow.releases.previewLimit).count == 24 && books.count == 60)
for row in [TVRow.releases, .soon, .anticipated, .newSeries, .popular, .rated, .essentials, .arcs, .creator, .uploads] {
    precondition(row.showsViewAll(count: 16))
}
for row in [TVRow.resume, .discover, .books] { precondition(!row.showsViewAll(count: 100)) }
for row in TVRow.allCases { precondition(!row.showsViewAll(count: 0)) }
let before = #"[["Popular","Recently Added"],["Popular"]]"#
var order = TVRowOrder(rawValue: before)!
precondition(!order.visible.contains(.uploads) && order.visible.first == .latest)
order.hidden.remove(.uploads)
precondition(TVRowOrder(rawValue: order.rawValue)?.visible.contains(.uploads) == true)
precondition(Set(order.rows).count == TVRow.allCases.count)
print("PASS library dates, transfer compatibility, Home previews and View All routes")
