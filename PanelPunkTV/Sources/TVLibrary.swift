import SwiftUI
import CryptoKit

struct TVBookmark: Codable, Identifiable {
    let comic: TVComic
    let issue: SuwayomiChapterItem
    var id: String { "\(comic.id)_c\(issue.id)" }
}

struct TVCollection: Codable {
    var bookmarks: [String:TVBookmark]?
    mutating func addBookmark(_ mark: TVBookmark) {
        if bookmarks == nil { bookmarks = [:] }
        bookmarks?[mark.id] = mark
    }
    var profiles: [String:TVProfile]?
    var saved: [TVComic] = []
    var favorites: [TVComic] = []
    var progress: [TVResume] = []
    var categories: [String: Set<String>] = [:]
    var status: [String: String] = [:]
    var books: [TVComic] = []
    // Missing on existing TVs and in older backups. A transfer is not a new addition.
    var libraryDates: TVLibraryDates?

    var recentlyAdded: [TVComic] { libraryDates?.ordered(books) ?? [] }

    mutating func addBook(_ comic: TVComic) {
        guard !books.contains(where: { $0.id == comic.id }) else { return }
        books.append(comic)
        recordAddition(comic.id, at: Date().timeIntervalSince1970)
    }

    mutating func recordAddition(_ id: String, at seconds: Double) {
        if libraryDates == nil { libraryDates = TVLibraryDates() }
        libraryDates?.record(id, at: seconds)
    }

    mutating func toggleBook(_ comic: TVComic) {
        if let index = books.firstIndex(where: { $0.id == comic.id }) {
            books.remove(at: index)
            libraryDates?.remove(comic.id)
        } else { addBook(comic) }
    }

    var all: [TVComic] {
        var seen = Set<String>()
        return (books + saved + favorites).filter { seen.insert($0.id).inserted }
    }
}

@MainActor final class TVCollections: ObservableObject {
    @Published private(set) var entries: [String: TVCollection] = [:]
    private(set) var revision = 0
    @Published var failure: String?
    static let file = URL.cachesDirectory.appendingPathComponent("TVCollections-v1.json")
    private static let smallBackup = "tv.collection.v1"
    init() {
        let defaults = UserDefaults.standard
        if let bytes = (try? Data(contentsOf: Self.file)) ?? defaults.data(forKey: Self.smallBackup) {
            do { entries = try JSONDecoder().decode([String: TVCollection].self, from: bytes) }
            catch { failure = "Could not read TV library. Check your backup." }
            return
        }
        // Keep pre-migration preferences intact. Never put large imports in tvOS defaults.
        func read<T: Decodable>(_ key: String, _ type: T.Type) -> [String: T] {
            (try? JSONDecoder().decode([String: T].self, from: defaults.data(forKey: key) ?? Data())) ?? [:]
        }
        var old: [String: TVCollection] = [:]
        for (key, value) in read("tv.library", [TVComic].self) { old[key, default: TVCollection()].saved = value }
        for (key, value) in read("tv.favorites", [TVComic].self) { old[key, default: TVCollection()].favorites = value }
        for (key, value) in read("tv.resume", [TVResume].self) { old[key, default: TVCollection()].progress = value }
        entries = old
    }

    func commit(_ next: [String: TVCollection]) throws {
        let bytes = try JSONEncoder().encode(next)
        try bytes.write(to: Self.file, options: .atomic)
        revision &+= 1
        entries = next
        let defaults = UserDefaults.standard
        if bytes.count < 160000 && defaults.dictionaryRepresentation().values.compactMap({ ($0 as? Data)?.count }).reduce(0,+) < 480000 {
            defaults.set(bytes, forKey: Self.smallBackup)
        } else { defaults.removeObject(forKey: Self.smallBackup) }
    }

    func update(_ key: String, _ change: (inout TVCollection) -> Void) {
        var copy = entries
        change(&copy[key, default: TVCollection()])
        do { try commit(copy) } catch { failure = "Unable to save TV library. Check available storage." }
    }
    func toggle(_ comic: TVComic, in key: String, _ field: WritableKeyPath<TVCollection,[TVComic]>) {
        update(key) { item in
            if item[keyPath: field].contains(where: { $0.id == comic.id }) {
                item[keyPath: field].removeAll { $0.id == comic.id }
            } else { item[keyPath: field].insert(comic, at: 0) }
        }
    }

    func merge(_ data: Data, mode: TVReadingMode) throws -> String {
        let backup = try JSONDecoder().decode(TVBackup.self, from: data)
        var copy = entries
        let counts = backup.merge(into: &copy, mode: mode)
        guard counts.0 > 0 else { return "No supported BatCave or XOXO library entries or reading history were found." }
        try commit(copy)
        return "Merged \(counts.0) titles and \(counts.1) issue records. Skipped \(backup.skipped) unsupported titles. Select each source to see its library."
    }
}

struct TVBackup: Decodable {
    struct Book: Decodable {
        let id, sourceId, path, title: String
        let inLibrary: Bool
        let libraryAddedAt: Double?
        let coverURL, lastReadAt, readingStatus: String?
        let author, artist: String?
        let genres: [String]?
    }
    struct Position: Decodable {
        let mangaId, name, path: String
        let chapterNumber: Float?
        let isRead: Bool
        let isBookmarked: Bool?
        let progress: Double?
        let readAt: String?
        let lastPageRead: Int?
    }
    struct Category: Decodable { let id, name: String }
    struct Link: Decodable { let mangaId, categoryId: String }
    let mangas: [Book]
    let chapters: [Position]
    let categories: [Category]
    let links: [Link]
    let skipped: Int

    private func unwrapped(_ path: String, source: TVExtension) -> String? {
        guard path.hasPrefix("keiyoushi://") else { return nil }
        var raw = path.dropFirst("keiyoushi://".count).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while raw.count % 4 != 0 { raw += "=" }
        guard let data = Data(base64Encoded: raw),
              let fields = try? JSONDecoder().decode([String:String].self, from: data),
              fields["s"] == source.sourceID else { return nil }
        return fields["u"]
    }

    private func valid(_ path: String, for source: TVExtension) -> Bool {
        guard !path.isEmpty, let url = URL(string: path, relativeTo: source.home)?.absoluteURL,
              url.scheme == "https", url.user == nil, url.password == nil, let host = url.host,
              let allowed = source.home.host else { return false }
        return host == allowed || host.hasSuffix("." + allowed)
    }

    func merge(into library: inout [String: TVCollection], mode: TVReadingMode) -> (Int,Int) {
        let groups = Dictionary(grouping: chapters, by: \.mangaId)
        let memberships = Dictionary(grouping: links, by: \.mangaId)
        let labels = Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { old,_ in old })
        let dates = ISO8601DateFormatter()
        var titles = 0, positions = 0
        for source in TVExtension.allCases {
            let key = "local-" + source.rawValue
            var collection = library[key] ?? TVCollection()
            var known = Set(collection.books.map(\.id))
            var progress = Dictionary(collection.progress.map { ($0.id, $0) }, uniquingKeysWith: { first,_ in first })
            for book in mangas where book.sourceId == "keiyoushi_" + source.sourceID {
                guard valid(book.path, for: source), book.inLibrary || groups[book.id] != nil else { continue }
                let comic = TVComic(.init(id: TVExtension.key(book.path), title: book.title,
                                          thumbnailUrl: book.coverURL, url: book.path), sourceID: source.sourceID)
                titles += 1
                if book.inLibrary {
                    if known.insert(comic.id).inserted { collection.books.append(comic) }
                    if let added = book.libraryAddedAt { collection.recordAddition(comic.id, at: added) }
                }
                if collection.profiles == nil { collection.profiles = [:] }
                let existing = collection.profiles?[comic.id]
                collection.profiles?[comic.id] = TVProfile(writer: existing?.writer ?? book.author,
                    artist: existing?.artist ?? book.artist, publisher: existing?.publisher,
                    genres: TVGenres.merged(existing?.genres, book.genres))
                if let status = book.readingStatus, collection.status[comic.id] == nil { collection.status[comic.id] = status }
                for link in memberships[book.id] ?? [] {
                    if let label = labels[link.categoryId], !label.isEmpty { collection.categories[label,default: []].insert(comic.id) }
                }
                for state in groups[book.id] ?? [] {
                    guard let path = unwrapped(state.path, source: source), valid(path, for: source) else { continue }
                    let issue = SuwayomiChapterItem(id: TVExtension.key(path), index: 0, name: state.name,
                        chapterNumber: state.chapterNumber ?? -1, pageCount: nil, uploadDate: nil, scanlator: nil, read: state.isRead, path: path)
                    if state.isBookmarked == true {
                        let mark = TVBookmark(comic: comic, issue: issue)
                        if collection.bookmarks?[mark.id] == nil { collection.addBookmark(mark) }
                    }
                    guard state.isRead || (state.lastPageRead ?? 0) > 0 || (state.progress ?? 0) > 0 else { continue }
                    let date = (state.readAt ?? book.lastReadAt).flatMap { dates.date(from: $0) } ?? .distantPast
                    let mark = TVReadingProgress(page: max(0,min(4999,state.lastPageRead ?? 0)), mode: mode,
                                                 completed: state.isRead, updated: date)
                    let entry = TVResume(comic: comic, issue: issue, progress: mark, importedFraction: state.progress)
                    // A series timestamp is not proof of a newer per-issue bookmark.
                    if progress[entry.id] == nil { progress[entry.id] = entry; positions += 1 }
                    else if let existing = progress[entry.id], existing.issue.pageCount == nil,
                            existing.importedFraction == nil, existing.progress.page == mark.page {
                        progress[entry.id]?.importedFraction = state.progress
                    }
                }
            }
            collection.progress = progress.values.sorted { $0.progress.updated > $1.progress.updated }
            library[key] = collection
        }
        return (titles,positions)
    }
}

enum TVFiles {
    static func file(_ key: String) -> URL {
        let id = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.cachesDirectory.appendingPathComponent("pp-" + id)
    }
}

// One directory drives both the header menu and the home shelf. Keep category IDs
// separate so a custom list called "History" never opens the system History page.
struct TVLibrarySection: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let items: [TVComic]
    var link: TVComic { TVComic(hub: title, cover: items.first?.cover, libraryKey: id) }

    var countLabel: String {
        if id == "roulette" { return "Hey Ho, Let's Go!" }
        let issue = ["bookmarks", "new", "upcoming"].contains(id)
        let unit = issue ? "issue" : "comic"
        return "\(items.count) " + unit + (items.count == 1 ? "" : "s")
    }

    @MainActor static func directory(_ library: TVCollection, releases: [TVComic] = [], upcoming: [TVComic] = []) -> [Self] {
        func unique(_ comics: [TVComic]) -> [TVComic] {
            var seen = Set<String>()
            return comics.filter { seen.insert($0.id).inserted }
        }
        let all = library.all
        let history = unique(library.progress.map(\.comic))
        let started = Set(history.map(\.id))
        let finished = Set(library.progress.filter(\.progress.completed).map(\.comic.id))
        let reading = unique(library.progress.filter { !$0.progress.completed }.map(\.comic)
                             + all.filter { library.status[$0.id] == "reading" })
        let eligible = all.filter {
            !started.contains($0.id) && ["none", "planToRead", ""].contains(library.status[$0.id] ?? "none")
        }
        var sections: [Self] = []
        func add(_ id: String, _ name: String, _ icon: String, _ items: [TVComic]) {
            sections.append(Self(id: id, title: name, symbol: icon, items: items))
        }
        add("all", "All Comics", "books.vertical", all)
        add("reading", "Reading", "book", reading)
        add("completed", "Completed", "checkmark.circle", all.filter { library.status[$0.id] == "completed" })
        add("history", "History", "clock.arrow.circlepath", history)
        add("roulette", "Punk Roulette", "dice", eligible)
        add("watchlist", "Watchlist", "bookmark", library.saved)
        add("favorites", "Favorites", "heart", library.favorites)
        add("bookmarks", "Bookmarked Issues", "bookmark.fill", library.sortedBookmarks.map(\.comic))
        add("plan", "Plan to Read", "calendar", all.filter { library.status[$0.id] == "planToRead" })
        add("hold", "On Hold", "pause.circle", all.filter { library.status[$0.id] == "onHold" })
        add("dropped", "Dropped", "minus.circle", all.filter { library.status[$0.id] == "dropped" })
        add("read", "Read Issues", "book.closed", all.filter { library.status[$0.id] == "completed" || finished.contains($0.id) })
        let names = releases.isEmpty && upcoming.isEmpty ? Set<String>() :
            Set(all.map { PanelPunkMetron.normalized(PanelPunkMetron.base($0.title)) })
        func matching(_ items: [TVComic]) -> [TVComic] {
            unique(items.filter { names.contains(PanelPunkMetron.normalized($0.external?.searchTitle ?? $0.title)) })
        }
        add("new", "New Issues", "sparkles", matching(releases))
        add("upcoming", "My Upcoming Issues", "calendar", matching(upcoming))
        for name in library.categories.keys.sorted() {
            let members = library.categories[name] ?? []
            add("category-" + name, name, "folder", all.filter { members.contains($0.id) })
        }
        return sections
    }
}

extension TVCollection {
    var sortedBookmarks: [TVBookmark] {
        (bookmarks ?? [:]).values.sorted {
            $0.comic.title == $1.comic.title
                ? $0.issue.name.localizedStandardCompare($1.issue.name) == .orderedAscending
                : $0.comic.title < $1.comic.title
        }
    }
}

struct TVLibraryMenu: View {
    let sections: [TVLibrarySection]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 390))], spacing: 18) {
            ForEach(sections) { section in
                NavigationLink(value: section.link) {
                    Text(section.title + (section.id == "roulette" ? "" : "  ·  \(section.items.count)"))
                        .font(TVType.caption).lineLimit(1).minimumScaleFactor(0.65)
                        .padding(20).frame(width: 355)
                }.buttonStyle(TVNavigationStyle())
            }
        }
    }
}

struct TVLibraryPage: View {
    let section: TVLibrarySection
    let collection: TVCollection
    let source: TVComicSource
    let open: (TVComic, SuwayomiChapterItem) async -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                Label(section.title, systemImage: section.symbol).font(TVType.heading)
                if section.items.isEmpty {
                    Text("No items in \(section.title) yet.").font(TVType.title)
                    if section.id == "all" {
                        Text("Add a comic on its detail screen or import a backup from Settings.").font(TVType.metadata)
                    }
                } else if section.id == "bookmarks" {
                    ForEach(collection.sortedBookmarks) { bookmark in
                        Button(bookmark.comic.title + " · " + bookmark.issue.name) {
                            Task { await open(bookmark.comic, bookmark.issue) }
                        }.buttonStyle(TVActionStyle())
                    }
                } else {
                    TVGrid(items: section.items, source: source)
                }
            }.padding(60)
        }.background(Color.black.ignoresSafeArea())
    }
}

struct TVBookSettings: View {
    private static let labels = ["reading":"Reading","completed":"Completed","onHold":"On hold",
                                 "planToRead":"Plan to read","dropped":"Dropped","none":"Not set"]
    let comic: TVComic
    let namespace: String
    @ObservedObject var store: TVCollections
    @State private var category = ""
    @State private var target: Artwork?
    @State private var message = ""
    @AppStorage("tv.coverRevision") private var revision = 0
    enum Artwork: String, Identifiable { case cover, logo; var id: String { rawValue } }
    private var collection: TVCollection { store.entries[namespace] ?? TVCollection() }
    private func assign(_ name: String) {
        store.update(namespace) { value in
            if value.categories[name]?.contains(comic.id) == true { value.categories[name]?.remove(comic.id) }
            else {
                value.categories[name,default: []].insert(comic.id)
                value.addBook(comic)
            }
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text(comic.title).font(TVType.heading)
                let added = collection.books.contains { $0.id == comic.id }
                Button(added ? "Remove from Library" : "Add to Library") {
                    store.update(namespace) { $0.toggleBook(comic) }
                }
                Menu("Reading Status · " + (Self.labels[collection.status[comic.id] ?? "none"] ?? "Not set")) {
                    ForEach(["reading","planToRead","completed","onHold","dropped","none"], id: \.self) { choice in
                        Button(Self.labels[choice] ?? choice) {
                            store.update(namespace) { value in
                                value.status[comic.id] = choice
                                value.addBook(comic)
                            }
                        }
                    }
                }
                Text("Categories").font(TVType.section)
                TextField("Category name", text: $category)
                Button("Add Category") {
                    let name = category.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty, collection.categories[name]?.contains(comic.id) != true else { return }
                    assign(name)
                    category = ""
                }
                ForEach(collection.categories.keys.sorted(), id: \.self) { name in
                    Button { assign(name) } label: {
                        Label(name, systemImage: collection.categories[name]?.contains(comic.id) == true ? "checkmark.circle.fill" : "circle")
                    }
                }
                Text("Artwork").font(TVType.section)
                ForEach([Artwork.cover, .logo]) { kind in
                    HStack {
                        Button("Import " + kind.rawValue.capitalized) { target = kind }
                        Button("Reset " + kind.rawValue.capitalized) {
                            try? FileManager.default.removeItem(at: TVFiles.file(kind.rawValue + "-" + comic.id))
                            revision += 1
                            message = "Using default " + kind.rawValue
                        }
                    }
                }
                if !message.isEmpty { Text(message) }
            }.buttonStyle(TVActionStyle()).frame(maxWidth: 1050,alignment: .leading).padding(65)
        }.background(Color.black.ignoresSafeArea())
        .fullScreenCover(item: $target) { kind in
            TVImportView(cover: true, artworkName: kind.rawValue.capitalized) { bytes in
                guard let image = UIImage(data: bytes), image.size.width > 0,
                      image.size.width * image.size.height <= 24000000 else { throw TVSourceError.invalidImage }
                try bytes.write(to: TVFiles.file(kind.rawValue + "-" + comic.id), options: .atomic)
                revision += 1
                return "Saved on this Apple TV."
            }
        }
    }
}
