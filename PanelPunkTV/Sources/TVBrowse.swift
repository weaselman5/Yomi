import SwiftUI

struct TVGrid: View {
    let items: [TVComic]
    let source: TVComicSource
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 22)], spacing: 26) {
            ForEach(items) { comic in TVPoster(comic: comic, source: source) }
        }.padding(.vertical, 18)
    }
}

struct TVCredits: View {
    let info: PanelPunkExternalComic
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(([info.provider,info.publisher,info.publicationLabel,info.date,
                   info.averageRating.map { String(format: "★ %.1f", $0) },
                   info.issueCount.map { "\($0) issues" }]).compactMap { $0 }.joined(separator: "   ·   "))
                .font(TVType.caption).foregroundStyle(Color(red: 1, green: 0.86, blue: 0.58))
            if !info.credits.isEmpty { Text(info.credits.prefix(10).joined(separator: "  ·  ")).font(TVType.metadata) }
            let genres = TVGenres.labels(info.genres)
            if !genres.isEmpty { Text(genres.joined(separator: "  ·  ")) }
            ForEach(info.screenAdaptations ?? [], id: \.self) { title in
                if let url = title.streamPunkURL { Link(title.caption + " · StreamPunk", destination: url) }
                else { Text(title.caption) }
            }
            ForEach(info.eisnerAwards ?? [], id: \.self) { award in Text(award.caption) }
            if info.id.hasPrefix("gcd:") { Text("Grand Comics Database · comics.org").font(TVType.metadata) }
        }
    }
}

struct TVMetadataDetail: View {
    let item: PanelPunkExternalComic
    let source: TVComicSource
    let sourceID: String
    let collection: TVCollection
    let catalog: [TVComic]
    @State private var details: PanelPunkExternalComic?
    @State private var matches: [TVComic] = []
    @State private var related: [TVComic] = []
    @State private var search = ""
    @State private var request = 0
    @State private var status = ""
    @State private var providerError = ""
    @State private var upgraded: URL?
    private var info: PanelPunkExternalComic { details ?? item }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                TVHero(title: item.displayTitle, cover: (upgraded ?? info.cover)?.absoluteString, source: source, synopsis: info.summary) {
                    if !item.id.hasPrefix("arc:") {
                        Button("Find in Reading Source") { request += 1 }
                        Button("Check Artwork") {
                            Task {
                                upgraded = await PanelPunkDiscovery.upgradedArtwork(info)
                                providerError = upgraded == nil ? "No higher-resolution artwork found." : ""
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 24) {
                    TVCredits(info: info)
                    if !providerError.isEmpty { Text(providerError).font(TVType.metadata) }
                    if !item.id.hasPrefix("arc:") {
                        Text("Reading source matches").font(TVType.section)
                        TextField("Search for series", text: $search).onSubmit { request += 1 }
                        if !status.isEmpty { Text(status) }
                        TVGrid(items: matches, source: source)
                    }
                    if !related.isEmpty {
                        Text("Issues and related series").font(TVType.section)
                        TVGrid(items: related, source: source)
                    }
                    TVRelated(title: info.searchTitle, profile: TVProfile(writer: nil, artist: nil, publisher: info.publisher, genres: info.genres),
                              info: info, collection: collection, catalog: catalog, source: source)
                }.padding(.horizontal, 108)
            }.padding(.bottom, 90)
        }.ignoresSafeArea().background(TVDetailBackground(cover: (upgraded ?? info.cover)?.absoluteString, source: source))
        .task(id: request) {
            guard !item.id.hasPrefix("arc:") else { return }
            if request == 0 { search = item.searchTitle }
            let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { return }
            status = "Searching…"
            do {
                let page = try await source.catalog(sourceID, page: 1, search: term)
                guard !Task.isCancelled else { return }
                var seen = Set<Int>()
                matches = page.mangaList.filter { seen.insert($0.id).inserted }.map { TVComic($0, sourceID: sourceID) }
                status = matches.isEmpty ? "No matches. Try a shorter title." : ""
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
        .task {
            do {
                if item.id.hasPrefix("arc:"), let id = Int(item.id.dropFirst(4)) {
                    let entity = PanelPunkDiscovery.Entity(id: id, name: item.title, image: nil, desc: nil)
                    let comics = try await PanelPunkDiscovery.bibliography(.arcs, entity: entity)
                    related = comics.map { TVComic($0) }
                } else if item.id.hasPrefix("gcd:series:"), let id = Int(item.id.dropFirst(11)) {
                    let list = try await Task.detached { try PanelPunkGCD.issues(id) }.value
                    let title = item.title
                    related = list.map { TVComic(PanelPunkExternalComic(id: "gcd:issue:\($0.id)", title: title, seriesTitle: title, issue: $0.number, date: $0.date)) }
                    let bonds = try await Task.detached { try PanelPunkGCD.bonds(id) }.value
                    related += bonds.map { TVComic($0.series.comic) }
                } else {
                    details = try await PanelPunkDiscovery.detail(item, includeSeriesCredits: true)
                }
            } catch { providerError = error.localizedDescription }
        }
    }
}

struct TVDiscover: View {
    @AppStorage("ppVersePrimary") private var preferVerse = false
    private static let paths: [PanelPunkDiscovery.Directory:String] = [
        .characters:"characters", .teams:"teams", .creators:"creators", .arcs:"story-arcs"
    ]
    let source: TVComicSource
    let feeds: TVFeeds
    let collection: TVCollection
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Discover").font(TVType.heading)
                Text("Collections").font(TVType.section)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 405))], spacing: 22) {
                    ForEach(["Release Calendar","Essentials","Key Issues","Historical Comics","From Page to Screen","Eisner Awards","VerseDB Issues"], id: \.self) { title in
                        NavigationLink(title) { TVListings(title: title, source: source) }
                    }
                }
                Text("In your library").font(TVType.section)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 405))], spacing: 22) {
                    ForEach(TVIndex.groups, id: \.self) { group in
                        NavigationLink(group) { TVIndex(title: group, collection: collection, source: source) }
                    }
                }
                let verse = preferVerse && PanelPunkVerse.enabled
                Text("Creators and worlds").font(TVType.section)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 410))], spacing: 22) {
                    ForEach(PanelPunkDiscovery.Directory.allCases) { dir in
                        if verse, let path = Self.paths[dir] {
                            NavigationLink(dir.rawValue) { TVDirectory(title: dir.rawValue, source: source, path: path) }
                            NavigationLink(dir.rawValue + " · Original") { TVDirectory(title: dir.rawValue, source: source, directory: dir) }
                        } else {
                            NavigationLink(dir.rawValue) { TVDirectory(title: dir.rawValue, source: source, directory: dir) }
                        }
                    }
                    ForEach(verse ? ["universes"] : ["universes","characters","teams","creators","story-arcs"], id: \.self) { path in
                        NavigationLink("VerseDB · " + path.capitalized) {
                            TVDirectory(title: path.capitalized, source: source, path: path)
                        }
                    }
                }
                Text("Metadata Providers").font(TVType.section)
                NavigationLink("Connections and Diagnostics") { TVProviderSettings(feeds: feeds) }
            }.padding(60).buttonStyle(TVActionStyle())
        }.background(Color.black.ignoresSafeArea())
    }
}

struct TVDirectory: View {
    let title: String
    let source: TVComicSource
    var directory: PanelPunkDiscovery.Directory?
    var path = ""
    @State private var search = ""
    @State private var page = 1
    @State private var reload = 0
    @State private var entries: [PanelPunkDiscovery.Entity] = []
    @State private var message = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(title).font(TVType.heading)
                TextField("Search names", text: $search).onSubmit { page = 1; reload += 1 }
                HStack {
                    Button("Search") { page = 1; reload += 1 }
                    if page > 1 { Button("Previous") { page -= 1 } }
                    Text("Page \(page)")
                    if !entries.isEmpty { Button("Next") { page += 1 } }
                }.buttonStyle(TVActionStyle())
                if !message.isEmpty { Text(message) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 290))], spacing: 20) {
                    ForEach(entries) { entry in
                        NavigationLink {
                            TVListings(title: entry.name, source: source, directory: directory, entity: entry, path: path)
                        } label: {
                            VStack {
                                TVArtwork(path: entry.image, source: source, fill: true)
                                    .frame(width: 248,height: 185).clipShape(RoundedRectangle(cornerRadius: 16))
                                Text(entry.name).font(TVType.metadata).lineLimit(2).frame(width: 265)
                            }
                        }.buttonStyle(TVCardStyle())
                    }
                }
            }.padding(60)
        }.background(Color.black.ignoresSafeArea())
        .task(id: "\(page)/\(reload)") {
            entries = []
            message = "Loading…"
            do {
                let results: [PanelPunkDiscovery.Entity]
                if let directory { results = try await PanelPunkDiscovery.entities(directory, search: search, page: page) }
                else {
                    results = try await PanelPunkVerse.names(path, query: search, page: page).map {
                        .init(id: $0.id, name: $0.label, image: $0.cover?.absoluteString, desc: $0.description)
                    }
                }
                guard !Task.isCancelled else { return }
                entries = results
                message = entries.isEmpty ? "No matches" : ""
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
}

struct TVListings: View {
    let title: String
    let source: TVComicSource
    var directory: PanelPunkDiscovery.Directory?
    var entity: PanelPunkDiscovery.Entity?
    var path = ""
    @State private var query = ""
    @State private var items: [TVComic] = []
    @State private var message = ""
    @State private var page = 1
    @State private var attempt = 0
    private var fixed: Bool { entity == nil && ["Release Calendar","Essentials","Eisner Awards","From Page to Screen"].contains(title) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(title).font(TVType.heading)
                if !fixed, entity == nil {
                    TextField("Search comics", text: $query).onSubmit { page = 1; attempt += 1 }
                }
                HStack {
                    Button("Refresh") { page = 1; attempt += 1 }
                    if page > 1 { Button("Previous") { page -= 1 } }
                    if !fixed && !items.isEmpty { Button("Next Page") { page += 1 } }
                }.buttonStyle(TVActionStyle())
                if !message.isEmpty { Text(message).font(TVType.metadata) }
                if title == "Release Calendar", entity == nil {
                    let dates = Dictionary(grouping: items) { $0.external?.date ?? "Unknown" }
                    ForEach(dates.keys.sorted(), id: \.self) { date in
                        Text(date).font(TVType.section)
                        TVGrid(items: dates[date] ?? [], source: source)
                    }
                } else { TVGrid(items: items, source: source) }
            }.padding(60)
        }.background(Color.black.ignoresSafeArea())
        .task(id: "\(page)/\(attempt)") {
            message = "Loading…"
            items = []
            do {
                let results = try await load()
                guard !Task.isCancelled else { return }
                items = PanelPunkDiscovery.unique(results).map { TVComic($0) }
                message = items.isEmpty ? "No matching comics." : ""
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
    private func load() async throws -> [PanelPunkExternalComic] {
        if let entity {
            if let directory { return try await PanelPunkDiscovery.bibliography(directory, entity: entity, page: page) }
            return try await PanelPunkVerse.issues(path: "\(path)/\(entity.id)/issues", page: page)
        }
        switch title {
        case "Essentials": return PanelPunkDiscovery.essentials
        case "Eisner Awards": return PanelPunkEisners.comics
        case "From Page to Screen": return PanelPunkAdaptations.merged((try? await PanelPunkAdaptations.fetch()) ?? [])
        case "Release Calendar":
            var comics = try await PanelPunkDiscovery.releases()
            if PanelPunkPullbox.enabled, let weeks = try? await PanelPunkPullbox.upcoming() {
                comics += weeks.flatMap { PanelPunkPullbox.comics($0) }
            }
            return comics
        case "Historical Comics":
            guard PanelPunkGCD.installed else { message = "Install the offline index in Metadata Providers."; throw PanelPunkGCD.error(message) }
            guard query.count >= 2 else { throw PanelPunkGCD.error("Enter at least two characters to search Grand Comics Database.") }
            let search = query, number = page
            return try await Task.detached { try PanelPunkGCD.search(search, page: number).map(\.comic) }.value
        default: return try await PanelPunkVerse.issues(query: query, page: page, keyOnly: title == "Key Issues")
        }
    }
}

struct TVIndex: View {
    static let groups = ["Collections", "Decades", "Publishers", "Writers", "Artists", "Genres"]
    let title: String
    let collection: TVCollection
    let source: TVComicSource
    private var groupsByTitle: [String:[TVComic]] {
        var result: [String:[TVComic]] = [:]
        for comic in collection.all {
            let profile = collection.profiles?[comic.id]
            let labels: [String]
            switch title {
            case "Collections": labels = collection.categories.compactMap { $0.value.contains(comic.id) ? $0.key : nil }
            case "Decades": labels = PanelPunkMetron.year(comic.title).map { ["\($0 / 10 * 10)s"] } ?? []
            case "Publishers": labels = [profile?.publisher].compactMap { $0 }
            case "Genres": labels = profile?.genreLabels ?? []
            default:
                let names = title == "Writers" ? profile?.writer : profile?.artist
                labels = names?.components(separatedBy: ",") ?? []
            }
            for name in Set(labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !name.isEmpty {
                result[name,default: []].append(comic)
            }
        }
        return result
    }
    @State private var selected: String?
    @State private var query = ""
    @State private var newest = false

    var body: some View {
        let groups = groupsByTitle
        let names = groups.keys.sorted().filter { $0 == selected || query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
        let filtered = selected.flatMap { groups[$0] } ?? collection.all
        let items = newest ? filtered.sorted { (PanelPunkMetron.year($0.title) ?? 0) > (PanelPunkMetron.year($1.title) ?? 0) } : filtered
        HStack(alignment: .top, spacing: 52) {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 20) {
                    TVCaption(title: title, symbol: "books.vertical")
                    Text(selected ?? "All").font(TVType.title).lineLimit(1)
                    Spacer()
                    Text("\(items.count) comics").font(TVType.metadata)
                }
                ScrollView {
                    TVGrid(items: items, source: source)
                }.id((selected ?? "") + String(newest)).focusSection()
            }
            VStack(alignment: .leading, spacing: 18) {
                Text("Filters").font(TVType.section)
                TextField(title == "Genres" ? "Search genre" : "Search " + title.lowercased(), text: $query)
                Button { newest.toggle() } label: {
                    Label(newest ? "Newest first" : "Library order", systemImage: "arrow.up.arrow.down")
                }.buttonStyle(TVCardStyle())
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        filter(nil)
                        ForEach(names, id: \.self) { name in filter(name) }
                        if groups.isEmpty {
                            Text("Import a library or open a comic to load its metadata.").font(TVType.metadata)
                        } else if names.isEmpty { Text("No matches").font(TVType.metadata) }
                    }
                }
            }
            .frame(width: 434).padding(32).background(.black.opacity(0.44), in: RoundedRectangle(cornerRadius: 30))
            .focusSection()
        }.padding(34)
        .background(TVDetailBackground(cover: items.first?.cover, source: source))
    }

    private func filter(_ value: String?) -> some View {
        Button { selected = value } label: {
            HStack {
                Text(value ?? "All").font(TVType.poster).lineLimit(1)
                Spacer()
                if value == selected { Image(systemName: "checkmark") }
            }.padding(.horizontal, 24).padding(.vertical, 12)
        }.buttonStyle(TVNavigationStyle(selected: value == selected))
    }
}

struct TVViewAllPoster: View {
    let row: TVRow
    var body: some View {
        NavigationLink(value: row) {
            VStack(spacing: 8) {
                VStack(spacing: 22) {
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.system(size: 58, weight: .bold))
                        .foregroundStyle(Color(red: 1, green: 0.91, blue: 0.75))
                    Text("View All").font(TVType.section)
                }
                .frame(width: 188, height: 282)
                .background(LinearGradient(colors: [Color(red: 0.84, green: 0.07, blue: 0.12),
                                                    Color(red: 0.24, green: 0.02, blue: 0.07)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 10))
                Text(row.rawValue).font(TVType.poster).lineLimit(1).minimumScaleFactor(0.7).frame(width: 188)
            }.foregroundStyle(.white)
        }
        .buttonStyle(TVCardStyle())
        .accessibilityLabel("View all \(row.rawValue)")
    }
}

// The same feed and ordering as Home, with no poster limit. Keep the first
// results available if the optional expanded VerseDB request fails.
struct TVShelfGrid: View {
    let row: TVRow
    let titles: [TVComic]
    let source: TVComicSource
    @State private var expanded: [TVComic]?
    @State private var attempt = 0
    @State private var error: String?
    @State private var query = ""

    private var items: [TVComic] {
        let all = expanded ?? titles
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? all : all.filter { $0.title.localizedStandardContains(term) }
    }

    var body: some View {
        let results = items
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 24) {
                    TVCaption(title: row.rawValue, symbol: "square.grid.2x2")
                    Text("\(results.count) comics").font(TVType.metadata)
                    if row == .rated, expanded == nil, error == nil { ProgressView() }
                    Spacer()
                    TextField("Filter titles", text: $query).frame(width: 480)
                    if !query.isEmpty { Button("Clear") { query = "" }.buttonStyle(TVActionStyle()) }
                }
                if let error {
                    HStack {
                        Text(error).font(TVType.metadata)
                        Button("Retry") { attempt += 1 }.buttonStyle(TVActionStyle())
                    }
                }
                if results.isEmpty { Text("No matching comics.").font(TVType.title) }
                TVGrid(items: results, source: source)
            }.padding(60)
        }
        .background(Color.black.ignoresSafeArea())
        .task(id: attempt) {
            guard row == .rated, expanded == nil else { return }
            error = nil
            do {
                let comics = try await PanelPunkDiscovery.topRated(expanded: true)
                guard !Task.isCancelled else { return }
                expanded = comics.map { TVComic($0) }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
