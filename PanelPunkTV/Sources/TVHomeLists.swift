import Foundation

struct TVLibraryDates: Codable {
    private var timestamps: [String: Double] = [:]

    mutating func record(_ id: String, at seconds: Double) {
        // A repeat transfer can fill gaps, but an older backup cannot undo a re-add.
        guard seconds.isFinite, seconds > (timestamps[id] ?? 0) else { return }
        timestamps[id] = seconds
    }

    mutating func remove(_ id: String) { timestamps.removeValue(forKey: id) }

    func ordered<Book: Identifiable>(_ books: [Book]) -> [Book] where Book.ID == String {
        books.compactMap { book in timestamps[book.id].map { (book, $0) } }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
    }
}

enum TVRow: String, Hashable, CaseIterable {
    case discover = "Discover", books = "My Library", releases = "New Releases", soon = "Coming Soon", anticipated = "Most Anticipated"
    case newSeries = "New Series", rated = "Top Rated", essentials = "Essentials", arcs = "Story Arcs", creator = "Today's Creator"
    case resume = "Resume", latest = "Recently Added", popular = "Popular", daily = "Daily Picks", watchlist = "Watchlist"
    case favorites = "Favorites", history = "Reading History"
    case uploads = "Latest Uploads"

    var previewLimit: Int {
        switch self {
        case .latest: return 20
        case .daily: return 12
        case .books, .discover, .resume: return .max
        default: return 24
        }
    }

    func showsViewAll(count: Int) -> Bool {
        guard count > 0 else { return false }
        switch self {
        case .popular, .uploads, .releases, .soon, .anticipated, .newSeries, .rated,
             .essentials, .arcs, .creator: return true
        default: return count > previewLimit
        }
    }

    var viewAllID: String { "view-all-" + rawValue }
}

struct TVRowOrder: RawRepresentable {
    static let defaults: [TVRow] = [.resume,.latest,.daily,.books,.discover,.watchlist,.releases,.soon,.anticipated,.newSeries,.popular,.rated,.essentials,.arcs,.creator,.favorites,.history,.uploads]
    var rows = defaults
    var hidden: Set<TVRow> = [.uploads]
    var visible: [TVRow] { rows.filter { !hidden.contains($0) } }
    init() {}
    init?(rawValue: String) {
        guard let parts = try? JSONDecoder().decode([[String]].self, from: Data(rawValue.utf8)), parts.count == 2 else { return nil }
        var used = Set<TVRow>()
        rows = (parts[0].compactMap(TVRow.init(rawValue:)) + Self.defaults).filter { used.insert($0).inserted }
        hidden = Set(parts[1].compactMap(TVRow.init(rawValue:)))
        if !parts[0].contains(TVRow.uploads.rawValue) { hidden.insert(.uploads) }
    }
    var rawValue: String {
        let values = [rows.map(\.rawValue), hidden.map(\.rawValue).sorted()]
        return String(decoding: (try? JSONEncoder().encode(values)) ?? Data(), as: UTF8.self)
    }
}
