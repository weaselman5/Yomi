import SwiftUI
import UIKit
import ImageIO

private let accent = Color(red: 1, green: 0.12, blue: 0.17)
private let cream = Color(red: 1, green: 0.91, blue: 0.75)

struct TVComic: Codable, Identifiable, Hashable {
    let sourceID: String
    let remoteID: Int
    let path: String?
    let title: String
    let cover: String?
    var hub: String? = nil
    init(hub name: String, cover: String?, libraryKey: String? = nil) {
        self.hub = name
        sourceID = libraryKey == nil ? "directory" : "library"
        remoteID = TVExtension.key(libraryKey ?? name)
        title = name
        self.cover = cover
        path = libraryKey
    }
    var libraryKey: String? { sourceID == "library" ? path : nil }
    private var metadata: Data?
    var external: PanelPunkExternalComic? {
        metadata.flatMap { try? JSONDecoder().decode(PanelPunkExternalComic.self, from: $0) }
    }
    init(_ record: PanelPunkExternalComic) {
        sourceID = "metadata"
        remoteID = TVExtension.key(record.id)
        title = record.displayTitle
        path = nil
        cover = record.cover?.absoluteString
        metadata = try? JSONEncoder().encode(record)
    }
    var id: String { "suwayomi_\(sourceID)_\(remoteID)" }

    init(_ item: SuwayomiMangaItem, sourceID: String) {
        self.sourceID = sourceID
        remoteID = item.id
        path = item.url
        title = item.title
        cover = item.thumbnailUrl
    }
}

struct TVResume: Codable, Identifiable {
    let comic: TVComic
    let issue: SuwayomiChapterItem
    var progress: TVReadingProgress
    var importedFraction: Double? = nil
    // Older records have no browser flag. Preserve their native page for the reader fallback.
    var browserOpened: Bool? = nil
    var issueCover: String? = nil
    var issueOnly: Bool { browserOpened == true }

    func recordBrowserOpen(in history: inout [TVResume]) {
        var entry = self
        if let saved = history.first(where: { $0.id == id }) {
            entry.issueCover = issueCover ?? saved.issueCover
            entry.progress = saved.progress
            entry.importedFraction = saved.importedFraction
        }
        entry.browserOpened = true
        entry.progress.completed = false
        entry.progress.updated = .now
        history.removeAll { $0.id == id }
        history.insert(entry, at: 0)
    }
    var id: String { "\(comic.id)_c\(issue.id)" }
}

@main struct PanelPunkTVApp: App {
    @State private var showStartup = !ProcessInfo.processInfo.arguments.contains {
        ["-homeCheck", "-checkExtensions"].contains($0)
    }
    private var home: some View {
        TVHome()
            .preferredColorScheme(.dark)
            .modifier(PanelPunkStartup(isPresented: $showStartup))
            .onOpenURL { _ in showStartup = false }
    }

    var body: some Scene {
        WindowGroup {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-parityCheck") {
                TVParityCheck()
            } else if ProcessInfo.processInfo.arguments.contains("-readerCheck") {
                ReaderCheck()
            } else if ProcessInfo.processInfo.arguments.contains("-batCheck") {
                BatCaveCheck {}
            } else {
                home
            }
            #else
            home
            #endif
        }
    }
}

private enum TVHomeLayout: String, CaseIterable {
    case cinematic = "Cinematic"
    case classic = "Classic"

    var alternate: Self { self == .cinematic ? .classic : .cinematic }
    var symbol: String { self == .classic ? "rectangle.grid.1x2" : "rectangle.bottomthird.inset.filled" }
}

private struct TVShelf: Identifiable {
    let id: TVRow
    let comics: [TVComic]
    var reading: [TVResume] = []

    var hasViewAll = false

    var ids: [String] {
        if id == .resume { return reading.map(\.id) }
        return comics.map(\.id) + (hasViewAll ? [id.viewAllID] : [])
    }
    var circular: Bool { id == .resume || id == .discover || id == .books }
    var cardsHeight: CGFloat { circular ? 286 : 364 }

}

private struct TVCardFocus: Hashable {
    let row: TVRow
    let id: String
}

struct TVHome: View {
    @AppStorage("home.row.sizes.v1") private var savedSizes = Data()
    private func rowScale(_ row: TVShelf) -> CGFloat {
        HomeSizing(saved: $savedSizes, classic: layout == .classic).size(row.id.rawValue).scale
    }
    private func advance(_ row: TVShelf) -> CGFloat {
        row.cardsHeight * rowScale(row) + 66
    }
    private func heroScale(_ row: TVShelf) -> CGFloat {
        // Reserve space for the focused card, its heading and the bottom inset.
        min(1, (880 - advance(row)) / 390)
    }

    @AppStorage("tv.home.layout") private var layout = TVHomeLayout.cinematic
    @State private var browsing: TVRow?
    @State private var returningToHero = false
    @State private var restoringCard: TVCardFocus?
    @State private var nextRowMove = ContinuousClock.now
    private var homeCanFocus: Bool {
        pinned && navigation.isEmpty && presented == nil && !returningToHero
    }
    @State private var layoutNotice: TVHomeLayout?
    @State private var remembered: [TVRow: String] = [:]
    #if targetEnvironment(simulator)
    @FocusState private var testSearchFocus: Route?
    #endif
    @FocusState private var cardFocus: TVCardFocus?
    @FocusState private var heroFocus: HeroAction?
    private enum HeroAction { case resume, details, watchlist, favorite }
    private var pinned: Bool { layout == .cinematic && route == .home }
    private var rotating: Bool { rotate && route == .home && !reduceMotion && browsing == nil }

    @AppStorage("tv.source.address") private var address = ""
    @AppStorage("tv.source.username") private var username = ""
    @AppStorage("tv.source.id") private var serverSource = ""
    private var selectedSource: String {
        get { local?.sourceID ?? serverSource }
        nonmutating set { if local == nil { serverSource = newValue } }
    }
    @AppStorage("tv.reader.default") private var readingMode = TVReadingMode.full
    @AppStorage("tv.hero.rotate") private var rotate = true
    @AppStorage("tv.storyboard") private var storyboard = false
    @AppStorage("tv.read.rtl") private var rtl = false
    @AppStorage("tv.read.private") private var incognito = false
    @AppStorage("tv.read.indicator") private var pageNumbers = false
    @AppStorage("ppPageTurnSound") private var pageTurnSound = false
    @StateObject private var store = TVCollections()
    @State private var importing = false
    @StateObject private var feeds = TVFeeds()
    @AppStorage("tv.topShelf.layout") private var shelfLayout = ShelfLayout.posters
    @AppStorage("tv.topShelf.resume") private var shelfResume = 2
    @AppStorage("tv.topShelf.releases") private var shelfReleases = 6
    @AppStorage("tv.coverRevision") private var coverRevision = 0
    @State private var shelfRefresh = 0
    @State private var shelfStatus = "Preparing Top Shelf…"
    @State private var pendingShelfLink: URL?
    @AppStorage("tv.home.rows") private var rowSettings = TVRowOrder()
    @AppStorage("tv.provider.generation") private var generation = 0
    private var collection: TVCollection { store.entries[namespace] ?? TVCollection() }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var navigation = NavigationPath()
    @State private var sections: [TVLibrarySection] = []
    private struct DirectoryInputs: Equatable {
        let namespace: String
        let revision: Int
        let releases, upcoming: [TVComic]
    }
    @AppStorage("ppRouletteSound") private var rouletteSound = true
    @State private var sourcePicker = false
    @State private var showBatCheck = false
    @State private var sources: [SuwayomiSource] = []
    @State private var popular: [TVComic] = []
    @State private var latest: [TVComic] = []
    @State private var index = 0
    @State private var error: String?
    @State private var password = ""
    @State private var draftAddress = ""
    @State private var draftUsername = ""
    @State private var route = Route.home
    @State private var catalogRefresh = 0
    @State private var loadingCatalog = false
    @State private var needsVerification = false
    @State private var presented: TVReaderPresentation?
    @State private var websiteIssue: TVResume?
    @State private var nativeIssue: TVResume?
    @State private var isOpening = false
    @State private var openError: String?

    private enum Route: String, CaseIterable { case home = "Home", discover = "Discover", library = "My Library", settings = "Settings" }
    @AppStorage("tv.source.mode") private var mode = ""
    private var local: TVExtension? {
        guard TVExtension.available else { return nil }
        if mode.isEmpty && address.isEmpty { return .xoxocomics }
        return TVExtension(rawValue: mode)
    }
    private var source: TVComicSource? {
        if let local { return TVComicSource(local: local) }
        return try? TVComicSource(address: address, username: username)
    }
    private var namespace: String { local.map { "local-" + $0.rawValue } ?? (address + "\n" + username) }
    private var tag: String { namespace + "\n" + selectedSource + "\n" + String(catalogRefresh) }

    private var history: [TVResume] {
        collection.progress
    }

    private var library: [TVComic] { collection.saved }
    private var favorites: [TVComic] { collection.favorites }
    private var heroComics: [TVComic] { Array(unique(history.filter { !$0.progress.completed }.map(\.comic) + (latest.isEmpty ? popular : latest) + collection.all).prefix(8)) }

    private var homeNavigation: some View {
        NavigationStack(path: $navigation) {
            VStack(spacing: 0) {
                if route != .home && route != .settings { topBar }
                Group {
                    switch route {
                    case .home: home
                    case .settings: settings
                    case .library: myLibrary
                    case .discover:
                        if let source, !selectedSource.isEmpty {
                            TVCatalog(source: source, sourceID: selectedSource, title: "Discover", feeds: feeds, collection: collection)
                                .id(tag)
                        } else { empty }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationDestination(for: TVRow.self) { row in
                if let source { fullList(row, source: source) }
            }
            .navigationDestination(for: TVComic.self) { comic in
                if let source {
                    if let key = comic.libraryKey, let section = sections.first(where: { $0.id == key }) {
                        if key == "roulette" {
                            TVPunkRoulette(candidates: section.items, collection: collection, source: source, open: open)
                        } else {
                            TVLibraryPage(section: section, collection: collection, source: source, open: open)
                        }
                    } else if let hub = comic.hub {
                        if TVIndex.groups.contains(hub) {
                            TVIndex(title: hub, collection: collection, source: source)
                        } else if hub == "All Discovery" {
                            TVDiscover(source: source, feeds: feeds, collection: collection)
                        } else { TVListings(title: hub, source: source) }
                    } else if let external = comic.external {
                        TVMetadataDetail(item: external, source: source, sourceID: selectedSource, collection: collection, catalog: popular + latest)
                    } else {
                        TVComicDetail(comic: comic, source: source, store: store, namespace: namespace, catalog: popular + latest,
                                      openIssue: { issue, cover in await open(comic, issue: issue, issueCover: cover) })
                    }
                }
            }
        }
        .onChange(of: DirectoryInputs(namespace: namespace, revision: store.revision,
                                      releases: feeds.releases, upcoming: feeds.upcoming), initial: true) { _, values in
            sections = TVLibrarySection.directory(collection, releases: values.releases, upcoming: values.upcoming)
        }
    }

    private var feedKey: String {
        "\(generation):\(rowSettings.rawValue):\(shelfReleases > 0):\(shelfRefresh)"
    }

    private var homeWithFeeds: some View {
        let job = shelfJob
        return homeNavigation
        .onOpenURL { url in
            guard url.scheme == "panelpunktv" else { return }
            if websiteIssue != nil {
                pendingShelfLink = url
                websiteIssue = nil
            } else if presented != nil {
                pendingShelfLink = url
                presented = nil
            } else { Task { await openShelf(url) } }
        }
        .task(id: job) {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-homeCheck") || ProcessInfo.processInfo.arguments.contains("-checkExtensions") { return }
            #endif
            do {
                let result = try await TVShelfPublisher.shared.publish(job, source: source)
                if !Task.isCancelled { shelfStatus = result }
            } catch {
                if !Task.isCancelled { shelfStatus = "Top Shelf could not update. " + error.localizedDescription }
            }
        }
        .task(id: feedKey) {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-homeCheck") || ProcessInfo.processInfo.arguments.contains("-checkExtensions") { return }
            #endif
            var rows = rowSettings.visible
            if shelfReleases > 0 && !rows.contains(.releases) { rows.append(.releases) }
            await feeds.load(rows: rows)
        }
    }

    private var configuredHome: some View {
        homeWithFeeds
        .fullScreenCover(isPresented: $importing) {
            TVImportView { data in try store.merge(data, mode: readingMode) }
        }
        .task(id: tag) {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-homeCheck") {
                latest = (1...16).map { TVComic(.init(id: $0, title: "Volume \($0)", thumbnailUrl: "test-cover-\($0)", url: nil), sourceID: selectedSource) }
                let samples = latest.prefix(12).map { TVResume(comic: $0, issue: .init(id: 1, index: 0, name: "Issue 1", chapterNumber: 1, pageCount: 24, uploadDate: nil, scanlator: nil, read: false), progress: .init(page: ($0.remoteID * 3) % 24, mode: .full)) }
                store.update(namespace) { value in
                    value.progress = samples
                    value.books = latest
                    for (i, book) in latest.enumerated() {
                        value.recordAddition(book.id, at: Double(latest.count - i))
                    }
                    value.profiles = Dictionary(uniqueKeysWithValues: latest.map {
                        ($0.id, TVProfile(writer: "Sample author", artist: nil, publisher: "PanelPunk", genres: ["30 days of night 16", "Marvel", $0.remoteID.isMultiple(of: 2) ? "horror" : "whodunit"]))
                    })
                }
                await checkHomeLayout(samples)
                return
            }
            if ProcessInfo.processInfo.arguments.contains("-checkExtensions") {
                await TVEngineCheck.run()
                return
            }
            #endif
            await refresh()
        }
        .onChange(of: layout) { _, _ in
            browsing = nil
            restoringCard = nil
            returningToHero = false
        }
        .onChange(of: tag) { _, _ in
            browsing = nil
            restoringCard = nil
            remembered.removeAll()
        }
        .onChange(of: route) { _, _ in
            browsing = nil
            restoringCard = nil
            layoutNotice = nil
        }
        .task(id: rotating) { await rotateHero() }
    }

    private func rotateHero() async {
        guard rotating else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard heroFocus == nil, navigation.isEmpty else { continue }
            guard presented == nil, websiteIssue == nil, !sourcePicker else { continue }
            let count = heroComics.count
            guard count > 1 else { continue }
            withAnimation(.easeInOut(duration: 0.7)) { index = (index + 1) % count }
        }
    }

    var body: some View {
        configuredHome
        .fullScreenCover(isPresented: $showBatCheck) {
            BatCaveCheck(target: local == .batcave && !incognito
                         ? readingShelf.reading.first(where: { $0.comic.sourceID == TVExtension.batcave.sourceID })
                         : nil) {
                mode = TVExtension.batcave.rawValue
                navigation = NavigationPath()
                route = .home
                catalogRefresh += 1
            }
        }
        .sheet(isPresented: $sourcePicker) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Comic Source").font(TVType.heading)
                    ForEach(sources) { item in
                        Button {
                            selectedSource = item.id
                            sourcePicker = false
                        } label: {
                            Label(item.name, systemImage: item.id == selectedSource ? "checkmark.circle.fill" : "circle")
                        }
                    }
                    Button("Close") { sourcePicker = false }
                }.padding(70)
            }
        }
        .fullScreenCover(item: $websiteIssue, onDismiss: {
            let next = nativeIssue
            nativeIssue = nil
            if let url = pendingShelfLink {
                pendingShelfLink = nil
                Task { await openShelf(url) }
            } else if let next {
                Task { await openNative(next.comic, issue: next.issue) }
            }
        }) { item in
            if let url = BatCaveIssueLink.resolve(item.issue.path) {
                let scope = namespace
                BatCaveWebsite(item: item, url: url, onBrowserOpen: {
                    store.update(scope) { item.recordBrowserOpen(in: &$0.progress) }
                }) {
                    nativeIssue = item
                    websiteIssue = nil
                }
            }
        }
        .fullScreenCover(item: $presented, onDismiss: {
            if let url = pendingShelfLink {
                pendingShelfLink = nil
                Task { await openShelf(url) }
            }
        }) { item in
            TVComicReader(title: item.comic.title, issue: item.issue.name, pages: item.pages,
                          source: item.source, progress: item.progress,
                          resume: TVResume(comic: item.comic, issue: item.issue, progress: item.progress)) { state, page in
                if !state.completed {
                    let saved = TVResume(comic: item.comic, issue: item.issue, progress: state)
                    TVReaderCache.shared.remember(page, for: saved.previewKey(item.source))
                }
                record(item.comic, issue: item.issue, progress: state)
            }
        }
        .alert("Unable to open issue", isPresented: Binding(get: { openError != nil }, set: { if !$0 { openError = nil } })) {
            Button("OK", role: .cancel) { openError = nil }
        } message: { Text(openError ?? "") }
        .overlay { if isOpening { ProgressView("Opening issue").padding(45).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24)) } }
    }

    #if targetEnvironment(simulator)
    // The simulator relaunches between preference checks. Exercise the same
    // focus bindings and vertical move handler as the remote, using local covers.
    private func checkHomeLayout(_ samples: [TVResume]) async {
        let args = ProcessInfo.processInfo.arguments
        let result = FileManager.default.temporaryDirectory.appendingPathComponent("layout.txt")
        func report(_ value: String) {
            try? value.write(to: result, atomically: true, encoding: .utf8)
        }
        if args.contains("-nav") {
            try? await Task.sleep(for: .seconds(1))
            testSearchFocus = .discover
            try? await Task.sleep(for: .milliseconds(600))
            report(testSearchFocus == .discover ? "Focused" : "Missing focus")
        } else if args.contains("-roulette") || args.contains("-reading") {
            try? await Task.sleep(for: .milliseconds(800))
            let key = args.contains("-roulette") ? "roulette" : "reading"
            guard let section = sections.first(where: { $0.id == key }) else { report("Missing section"); return }
            navigation.append(section.link)
            report(section.title)
        } else if args.contains("-filters") {
            try? await Task.sleep(for: .milliseconds(500))
            navigation.append(TVComic(hub: "Genres", cover: nil))
            report("Filters")
        } else if args.contains("-detail") || args.contains("-shelves") {
            try? await Task.sleep(for: .milliseconds(500))
            navigation.append(latest[0])
            report("Detail")
        } else if args.contains("-wall") || args.contains("-edge") || args.contains("-libraryRow") {
            layout = .cinematic
            try? await Task.sleep(for: .seconds(1))
            let wall = args.contains("-wall")
            let row: TVRow = args.contains("-libraryRow") ? .books : wall ? .discover : .resume
            let i = homeShelves.firstIndex { $0.id == row }!
            remembered[row] = homeShelves[i].ids[row == .books ? 4 : wall ? 0 : 9]
            browsing = row
            try? await Task.sleep(for: .seconds(2))
            report(cardFocus?.row == row ? "Focused" : "Missing focus")
        } else if args.contains("-appearance") {
            route = .settings
            layout = .classic
            report(layout.rawValue)
        } else if args.contains("-heroReturn") {
            try? await Task.sleep(for: .seconds(1))
            cardFocus = TVCardFocus(row: .resume, id: samples[2].id)
            try? await Task.sleep(for: .seconds(1))
            guard browsing == .resume else { report("Cannot enter Resume"); return }
            moveShelf(.up, rows: homeShelves, selected: 0)
            try? await Task.sleep(for: .seconds(1))
            report(browsing == nil && heroFocus == .details && cardFocus == nil ? "Focused" : "Lost hero focus")
        } else if args.contains("-rows") {
            layout = .cinematic
            popular = Array(latest.reversed())
            try? await Task.sleep(for: .seconds(1))
            let target = TVCardFocus(row: .resume, id: samples[2].id)
            cardFocus = target
            try? await Task.sleep(for: .seconds(1))
            guard browsing == .resume else { report("Cannot enter Resume"); return }
            moveShelf(.down, rows: homeShelves, selected: 0)
            // A second event from the same swipe must not skip Latest.
            moveShelf(.down, rows: homeShelves, selected: 0)
            moveShelf(.down, rows: homeShelves, selected: 1)
            try? await Task.sleep(for: .seconds(1))
            guard cardFocus?.row == .latest else { report("Cannot enter Latest"); return }
            moveShelf(.up, rows: homeShelves, selected: 1)
            try? await Task.sleep(for: .seconds(1))
            guard cardFocus == target else { report("Lost Resume focus"); return }
            report("Restored")
        } else {
            report(layout.rawValue)
        }
    }
    #endif

    private var topBar: some View {
        HStack(spacing: 20) {
            Button { route = .home } label: {
                TVWordmark().frame(width: 255, height: 62, alignment: .leading)
            }.buttonStyle(TVNavigationStyle(logo: true)).accessibilityLabel("PanelPunk Home")
            Spacer()
            if route == .home, needsVerification, local == .batcave {
                Button { showBatCheck = true } label: {
                    Text("Verify BatCave").font(TVType.action).padding(.horizontal, 20).padding(.vertical, 12)
                }.buttonStyle(TVNavigationStyle())
            }
            ForEach([Route.discover, .library, .settings], id: \.self) { item in
                if item == .settings, route == .home {
                    Button {
                        layout = layout.alternate
                        layoutNotice = layout
                    } label: {
                        Image(systemName: layout.alternate.symbol)
                            .font(TVType.action)
                            .frame(width: 64, height: 54)
                    }
                    .buttonStyle(TVNavigationStyle())
                    .accessibilityLabel("Switch to " + layout.alternate.rawValue + " Home")
                }
                Button { route = item } label: {
                    Label(item == .discover ? "Search" : item.rawValue,
                          systemImage: item == .discover ? "magnifyingglass" : item == .library ? "books.vertical" : "gearshape")
                        .font(TVType.action)
                        .padding(.horizontal, 20).padding(.vertical, 12)
                }.buttonStyle(TVNavigationStyle(selected: route == item))
                #if targetEnvironment(simulator)
                .focused($testSearchFocus, equals: item)
                #endif
            }
        }.padding(.horizontal, 22).focusSection()
    }

    @State private var tones: [String: Color] = [:]

    private var ambient: some View {
        let featured = tones["hero"] ?? .black
        let posters = tones["focus"] ?? tones["poster"] ?? featured
        return ZStack {
            Color.black
            RadialGradient(colors: [featured.opacity(0.64), .clear], center: UnitPoint(x: 0.78, y: 0.55),
                           startRadius: 40, endRadius: 1100)
            RadialGradient(colors: [posters.opacity(0.43), .clear], center: UnitPoint(x: 0.35, y: 0.94),
                           startRadius: 0, endRadius: 880)
        }.ignoresSafeArea().animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: tones)
    }

    private var readingShelf: TVShelf {
        var seen = Set<String>()
        let entries = history.filter { !$0.progress.completed && seen.insert($0.comic.id).inserted }
        return TVShelf(id: .resume, comics: entries.map(\.comic), reading: entries)
    }

    private func titles(for row: TVRow) -> [TVComic] {
        switch row {
        case .latest: return collection.recentlyAdded
        case .uploads: return latest
        case .popular: return popular
        case .daily: return dailyPicks
        case .watchlist: return library
        case .books: return sections.map(\.link)
        case .discover:
            let labels = ["Release Calendar","Genres","Decades","Key Issues","Essentials","Eisner Awards","Publishers","Writers","Artists","Collections","From Page to Screen","Historical Comics","All Discovery"]
            let covers = (collection.all + latest + popular).compactMap(\.cover)
            return labels.enumerated().map { i, name in
                TVComic(hub: name, cover: covers.isEmpty ? nil : covers[i % covers.count])
            }
        case .favorites: return favorites
        case .history: return unique(history.map(\.comic))
        case .resume: return readingShelf.comics
        default: return feeds.shelves[row] ?? []
        }
    }

    private var homeShelves: [TVShelf] {
        rowSettings.visible.compactMap { row -> TVShelf? in
            if row == .resume { return readingShelf.comics.isEmpty ? nil : readingShelf }
            let items = titles(for: row)
            guard !items.isEmpty else { return nil }
            return TVShelf(id: row, comics: Array(items.prefix(row.previewLimit)),
                           hasViewAll: row.showsViewAll(count: items.count))
        }
    }

    @ViewBuilder private func fullList(_ row: TVRow, source: TVComicSource) -> some View {
        switch row {
        case .popular, .uploads:
            TVCatalog(source: source, sourceID: selectedSource, title: row.rawValue,
                      feeds: feeds, collection: collection, latest: row == .uploads)
        case .arcs:
            TVDirectory(title: row.rawValue, source: source, directory: .arcs)
        case .creator:
            if let person = feeds.creator {
                TVListings(title: person.name, source: source, directory: .creators, entity: person)
            } else { TVDirectory(title: row.rawValue, source: source, directory: .creators) }
        default:
            TVShelfGrid(row: row, titles: titles(for: row), source: source)
        }
    }

    private var home: some View {
        let rows = homeShelves
        let spotlight = heroComics
        let current = rows.firstIndex { $0.id == browsing }
        return Group {
            if pinned, !rows.isEmpty, let source {
                VStack(alignment: .leading, spacing: 20) {
                    topBar.padding(.horizontal, 76).disabled(current != nil).zIndex(2)
                    let factor = heroScale(rows[current ?? 0])
                    homeHero(spotlight, rows: rows, current: current, source: source)
                        .scaleEffect(factor, anchor: .leading)
                        .frame(height: 390 * factor)
                        .disabled(current != nil)
                    cinematicRows(rows, selected: current ?? 0, source: source)
                        .disabled(returningToHero)
                }
                .padding(.top, 46)
                .task(id: returningToHero) {
                    guard returningToHero else { return }
                    // Re-enable the spotlight and mount its buttons before requesting focus.
                    do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
                    heroFocus = .details
                    returningToHero = false
                }
                .onChange(of: rows.map(\.id)) { _, available in
                    if let browsing, !available.contains(browsing) {
                        restoringCard = nil
                        self.browsing = nil
                        returningToHero = true
                    }
                }
                .onChange(of: cardFocus) { _, focus in
                    // Ignore late callbacks from a disappearing shelf or a temporary
                    // first-card selection while the remembered card is mounting.
                    guard homeCanFocus, let focus,
                          focus.row == (browsing ?? rows.first?.id),
                          restoringCard == nil || restoringCard == focus else { return }
                    remembered[focus.row] = focus.id
                    browsing = focus.row
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        topBar.padding(.horizontal, 76).zIndex(2)
                        if let source, !spotlight.isEmpty || !rows.isEmpty {
                            homeHero(spotlight, rows: rows, current: nil, source: source)
                        } else { empty }
                        if let source {
                            ForEach(rows) { row in shelf(row, source: source) }
                        }
                    }
                    .padding(.bottom, 70).padding(.top, 46)
                }
            }
        }
        .background(ambient)
        .overlay(alignment: .topTrailing) {
            if let layoutNotice {
                Label(layoutNotice.rawValue, systemImage: layoutNotice.symbol)
                    .font(TVType.eyebrow).padding(.horizontal, 24).padding(.vertical, 12)
                    .background(Color.black.opacity(0.90), in: Capsule())
                    .padding(.top, 142).padding(.trailing, 108)
                    .allowsHitTesting(false)
                    .task(id: layoutNotice) {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        self.layoutNotice = nil
                    }
            }
        }
        .ignoresSafeArea()
        .onPreferenceChange(CoverTones.self) { tones = $0 }
    }

    @ViewBuilder private func homeHero(_ spotlight: [TVComic], rows: [TVShelf], current: Int?, source: TVComicSource) -> some View {
        if let current, rows[current].hasViewAll, remembered[rows[current].id] == rows[current].id.viewAllID {
            let row = rows[current]
            TVHero(title: row.id.rawValue, cover: nil, source: source, eyebrow: "VIEW ALL",
                   position: current, total: rows.count, wall: row.comics, hub: row.id.rawValue, symbol: "square.grid.2x2") {
                NavigationLink(value: row.id) { Label("View All", systemImage: "arrow.right") }
                    .buttonStyle(TVActionStyle(primary: true)).focused($heroFocus, equals: .details)
            }
            .padding(.horizontal, 76)
            .id(row.id.viewAllID)
        } else {
            comicHero(spotlight, rows: rows, current: current, source: source)
        }
    }

    private func comicHero(_ spotlight: [TVComic], rows: [TVShelf], current: Int?, source: TVComicSource) -> some View {
        let row = current.map { rows[$0] }
        let selected = row.flatMap { shelf in
            shelf.ids.prefix(shelf.comics.count).firstIndex { $0 == remembered[shelf.id] }
        } ?? 0
        let comic = row?.comics[selected] ?? (spotlight.isEmpty ? rows[0].comics[0] : spotlight[index % spotlight.count])
        let resume = row?.reading.first(where: { $0.id == remembered[.resume] })
            ?? history.first { $0.comic.id == comic.id && !$0.progress.completed }
        let eyebrow = row?.id.rawValue.uppercased() ?? (resume == nil ? "FEATURED" : "RESUME")
        let position = current ?? index % max(1, spotlight.count)
        let total = current == nil ? spotlight.count : rows.count
        let section = comic.libraryKey.flatMap { key in sections.first { $0.id == key } }
        let wall = row?.id == .discover || section != nil
        let posters = wall ? wallCovers(for: row?.id, hub: comic.hub, section: section) : []
        let saved = library.contains { $0.id == comic.id }
        let liked = favorites.contains { $0.id == comic.id }
        let profile = collection.profiles?[comic.id]
        let facts = [profile?.publisher, PanelPunkMetron.year(comic.title).map { String($0) }, profile?.credits].compactMap { $0 }.joined(separator: "   ·   ")
        let hubFacts = comic.hub == "Release Calendar" ? "Upcoming releases" : (TVIndex.groups.contains(comic.hub ?? "") ? "\(collection.all.count) comics" : "")
        return TVHero(title: comic.title, cover: comic.cover, source: source, synopsis: comic.introduction, comicID: comic.id,
               eyebrow: eyebrow + (resume.map { "   /   " + $0.resumeLabel.uppercased() } ?? ""),
               position: position, total: total, wall: posters, facts: section?.countLabel ?? (comic.hub == nil ? facts : hubFacts), hub: comic.hub, profiles: collection.profiles, symbol: section?.symbol) {
            if let resume {
                Button { Task { await open(comic, issue: resume.issue) } } label: {
                    Label("Resume", systemImage: "play.fill")
                }.buttonStyle(TVActionStyle(primary: true)).focused($heroFocus, equals: .resume)
            }
            NavigationLink(value: comic) {
                if let hub = comic.hub { Label("Open " + hub, systemImage: "arrow.right") }
                else if resume != nil { Image(systemName: "book").accessibilityLabel("View Comic") }
                else { Label("View Comic", systemImage: "book") }
            }.buttonStyle(TVActionStyle(primary: resume == nil))
                .focused($heroFocus, equals: .details)
            if comic.hub == nil {
            Button { store.toggle(comic, in: namespace, \.saved) } label: {
                Image(systemName: saved ? "bookmark.fill" : "bookmark")
            }.accessibilityLabel(saved ? "Remove from Watchlist" : "Watchlist").focused($heroFocus, equals: .watchlist)
            Button { store.toggle(comic, in: namespace, \.favorites) } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
            }.accessibilityLabel(liked ? "Remove from Favorites" : "Favorite").focused($heroFocus, equals: .favorite)
            }
        }
        .padding(.horizontal, 76)
        .id(wall ? row?.id.rawValue ?? comic.id : comic.id)
        .transition(.opacity)
    }

    // The next row peeks through below the active one. Only the active row
    // participates in focus so Up cannot skip a row and jump to the toolbar.
    private func cinematicRows(_ rows: [TVShelf], selected: Int, source: TVComicSource) -> some View {
        let active = rows[selected]
        return GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                ForEach(rows) { row in
                    let i = rows.firstIndex { $0.id == row.id } ?? 0
                    if abs(i - selected) <= 1 {
                        let enabled = i == selected
                        shelf(row, source: source)
                            .frame(width: geometry.size.width)
                            .disabled(!enabled)
                            .accessibilityHidden(!enabled)
                            .onMoveCommand(perform: enabled ? { direction in
                                moveShelf(direction, rows: rows, selected: selected)
                            } : nil)
                            .opacity(i < selected ? 0 : 1)
                            .transition(.opacity)
                            .offset(y: i < selected ? -advance(row) : (enabled ? 0 : advance(active)))
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .modifier(TVShelfFade(position: CGFloat(selected)))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: active.id)
        }
        .clipped()
    }

    private func moveShelf(_ direction: MoveCommandDirection, rows: [TVShelf], selected: Int) {
        guard direction == .up || direction == .down, homeCanFocus,
              rows.indices.contains(selected), browsing == rows[selected].id,
              cardFocus?.row == browsing, restoringCard == nil,
              ContinuousClock.now >= nextRowMove else { return }
        let next = selected + (direction == .up ? -1 : 1)
        if next < 0 {
            browsing = nil
            restoringCard = nil
            returningToHero = true
        } else if rows.indices.contains(next) {
            let destination = rows[next]
            guard let target = preferredCard(in: destination) else { return }
            nextRowMove = ContinuousClock.now.advanced(by:.milliseconds(reduceMotion ? 80 : 280))
            restoringCard = target
            browsing = destination.id
        }
    }

    private var dailyPicks: [TVComic] {
        let day = Calendar.current.startOfDay(for: .now).timeIntervalSince1970
        let pool = unique(collection.all + popular + latest)
        return Array(pool.sorted { dailyScore($0.id, day: day) < dailyScore($1.id, day: day) }.prefix(12))
    }

    private func dailyScore(_ id: String, day: TimeInterval) -> UInt64 {
        (id + String(day)).utf8.reduce(14695981039346656037) { ($0 ^ UInt64($1)) &* 1099511628211 }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let local {
                Label(local.name, systemImage: "appletv").font(TVType.title).foregroundStyle(cream)
            }
            if needsVerification && local == .batcave {
                Text("BatCave denied access").font(TVType.section)
                Text("Retry a page on this TV and check the preview.")
                    .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Retry on Apple TV") { catalogRefresh += 1 }
                    Button("Verify BatCave") { showBatCheck = true }
                }.buttonStyle(TVCardStyle())
            } else if loadingCatalog {
                ProgressView("Loading catalog…")
            } else {
                Text(error ?? (source == nil ? "Connect a comic source" : "No comics to show yet"))
                    .font(.title2)
                if source != nil {
                    Button("Reload Catalog") { catalogRefresh += 1 }.buttonStyle(TVCardStyle())
                }
            }
            Button("Source Settings") { route = .settings }.buttonStyle(TVCardStyle())
        }
        .frame(maxWidth: 1050, alignment: .leading)
    }

    private var myLibrary: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("My Library").font(TVType.heading)
                if let source {
                    TVLibraryMenu(sections: sections)
                    shelf(readingShelf, source: source)
                    shelf(TVShelf(id: .watchlist, comics: library), source: source)
                    shelf(TVShelf(id: .favorites, comics: favorites), source: source)
                    shelf(TVShelf(id: .history, comics: unique(history.map(\.comic))), source: source)
                }
            }
            .padding(.vertical, 64)
        }
    }

    private func shelfHeading(_ row: TVRow) -> some View {
        let title = row == .resume ? "Continue Reading" : row.rawValue
        let words = title.uppercased().split(whereSeparator: { $0.isWhitespace })
        let icon: String = switch row {
        case .resume: "book"
        case .discover: "safari"
        case .books: "books.vertical"
        case .releases: "calendar"
        case .soon: "calendar.badge.clock"
        case .anticipated: "clock"
        case .newSeries: "sparkles"
        case .rated: "star"
        case .essentials: "checkmark.seal"
        case .arcs: "square.stack"
        case .creator: "person.crop.circle"
        case .latest: "plus.circle"
        case .popular: "flame"
        case .daily: "shuffle"
        case .watchlist: "bookmark"
        case .favorites: "heart"
        case .history: "clock.arrow.circlepath"
        case .uploads: "icloud.and.arrow.up"
        }
        return HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 28, weight: .semibold)).foregroundStyle(accent)
            if words.count == 2 {
                (Text(String(words[0]) + " ").foregroundColor(.white) + Text(String(words[1])).foregroundColor(accent))
            } else {
                Text(title.uppercased()).foregroundStyle(.white)
            }
        }
        .font(.system(size: 28, weight: .black)).tracking(0.4).lineLimit(1).minimumScaleFactor(0.8)
        .frame(height: 36).accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityAddTraits(.isHeader)
    }

    private func resumeCard(_ item: TVResume, source: TVComicSource) -> some View {
        Button {
            Task { await open(item.comic, issue: item.issue) }
        } label: {
            if storyboard {
                VStack(alignment: .leading, spacing: 10) {
                    ZStack(alignment: .bottomLeading) {
                        TVArtwork(path: item.issueCover ?? item.comic.cover, source: source, fill: true, comicID: item.comic.id, fallback: item.comic.cover)
                        LinearGradient(colors: [.clear, .black.opacity(0.92)], startPoint: .center, endPoint: .bottom)
                        Text(item.resumeLabel).font(TVType.eyebrow).padding(15)
                    }.frame(width: 346, height: 200).clipShape(RoundedRectangle(cornerRadius: 15))
                    Text(item.comic.title).font(TVType.metadata).lineLimit(1).frame(width: 346, alignment: .leading)
                }
            } else {
                TVRoundCard(comic: item.comic, source: source, resume: item, showPage: presented == nil && !incognito)
            }
        }
        .buttonStyle(TVCardStyle(round: !storyboard))
        .contextMenu {
            Button("Remove from Resume", role: .destructive) {
                store.update(namespace) { $0.progress.removeAll { $0.id == item.id } }
            }
            Button("Mark as Read") {
                var progress = item.progress
                progress.completed = true
                progress.updated = .now
                record(item.comic, issue: item.issue, progress: progress)
            }
        }
    }

    private func wallCovers(for row: TVRow?, hub: String? = nil, section: TVLibrarySection? = nil) -> [TVComic] {
        let library = Array(collection.all.prefix(40))
        let catalog = Array(latest.prefix(24)) + popular.prefix(16)
        let featured: [TVComic]
        switch section == nil ? hub : nil {
        case "Release Calendar": featured = Array((feeds.upcoming + feeds.releases).prefix(28))
        case "Essentials": featured = feeds.shelves[.essentials] ?? []
        case "Eisner Awards": featured = PanelPunkEisners.comics.prefix(28).map { TVComic($0) }
        case "From Page to Screen": featured = PanelPunkAdaptations.curated.prefix(28).map { TVComic($0) }
        default: featured = Array((section?.items ?? []).prefix(28))
        }
        let useLibrary = row == .books || TVIndex.groups.contains(hub ?? "")
        let pool = featured + (useLibrary ? library + catalog : catalog + library)
        var seen = Set<String>()
        return Array(pool.filter { item in
            guard let path = item.cover else { return false }
            return seen.insert(path).inserted
        }.prefix(28))
    }

    private func roundLink(_ comic: TVComic, source: TVComicSource, covers: [TVComic]) -> some View {
        let section = comic.libraryKey.flatMap { key in sections.first { $0.id == key } }
        let start = covers.isEmpty ? 0 : comic.remoteID % covers.count
        let samples = section.map { Array($0.items.lazy.filter { $0.cover != nil }.prefix(3)) }
            ?? (0..<min(3,covers.count)).map { covers[(start + $0) % covers.count] }
        return NavigationLink(value: comic) {
            TVRoundCard(comic: comic, source: source, covers: samples, symbol: section?.symbol)
        }.buttonStyle(TVCardStyle(round: true))
    }

    private func preferredCard(in row: TVShelf) -> TVCardFocus? {
        let ids = row.ids
        guard let first = ids.first else { return nil }
        let id = remembered[row.id].flatMap { ids.contains($0) ? $0 : nil } ?? first
        return TVCardFocus(row:row.id,id:id)
    }

    @ViewBuilder private func shelf(_ row: TVShelf, source: TVComicSource) -> some View {
        if !row.comics.isEmpty {
            let samples = row.id == .discover ? wallCovers(for: .discover) : []
            let scale = rowScale(row)
            let readingCircles = row.id == .resume && !storyboard
            let inset: CGFloat = route == .home ? 76 : 0
            VStack(alignment: .leading, spacing: 10) {
                shelfHeading(row.id).padding(.leading, inset)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: (readingCircles ? 14 : 28) * scale) {
                            if row.id == .resume {
                                ForEach(row.reading) { item in
                                    resumeCard(item, source: source)
                                        .scaleEffect(scale, anchor: .top)
                                        .frame(width: (storyboard ? 362 : 231) * scale, height: (row.cardsHeight - 20) * scale, alignment: .top)
                                        .focused($cardFocus, equals: TVCardFocus(row: row.id, id: item.id))
                                        .id(item.id)
                                }
                            } else {
                                ForEach(row.comics) { comic in
                                    Group {
                                        if row.circular {
                                            roundLink(comic, source: source, covers: samples)
                                        } else {
                                            TVPoster(comic: comic, source: source)
                                        }
                                    }
                                    .scaleEffect(scale, anchor: .top)
                                    .frame(width: (row.circular ? 231 : 204) * scale, height: (row.cardsHeight - 20) * scale, alignment: .top)
                                    .focused($cardFocus, equals: TVCardFocus(row: row.id, id: comic.id))
                                    .id(comic.id)
                                }
                                if row.hasViewAll {
                                    TVViewAllPoster(row: row.id)
                                        .scaleEffect(scale, anchor: .top)
                                        .frame(width: (204) * scale, height: (row.cardsHeight - 20) * scale, alignment: .top)
                                        .focused($cardFocus, equals: TVCardFocus(row: row.id, id: row.id.viewAllID))
                                        .id(row.id.viewAllID)
                                }
                            }
                        }
                        .padding(.vertical, 10 * scale)
                    }
                    // Let the focused circle's shadow extend into the gap below the heading.
                    .scrollClipDisabled(readingCircles)
                    .scrollIndicators(.hidden)
                    .contentMargins(.leading, inset, for: .scrollContent)
                    .contentMargins(.trailing, inset + 16, for: .scrollContent)
                    .frame(height: row.cardsHeight * scale)
                    .task(id: homeCanFocus && browsing == row.id ? row.ids : []) {
                        guard homeCanFocus, browsing == row.id, let target = preferredCard(in:row) else { return }
                        restoringCard = target
                        defer { if restoringCard == target { restoringCard = nil } }
                        if cardFocus != target {
                            proxy.scrollTo(target.id, anchor: target.id == row.ids.first ? .leading : .center)
                            // The incoming shelf begins outside the viewport. Retry after
                            // the slide only if the focus engine missed the first request.
                            for delay in [60, 235] {
                                do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
                                guard !Task.isCancelled, homeCanFocus, browsing == row.id else { return }
                                if cardFocus == target { break }
                                cardFocus = target
                                do { try await Task.sleep(for:.milliseconds(24)) } catch { return }
                                if cardFocus == target { break }
                            }
                        }
                        guard !Task.isCancelled, homeCanFocus, browsing == row.id else { return }
                        if let actual = cardFocus, actual.row == row.id {
                            remembered[row.id] = actual.id
                        } else {
                            browsing = nil
                            returningToHero = true
                        }
                    }
                }
            }
        }
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Appearance").font(TVType.section)
            Text("Home Layout").font(TVType.title).foregroundStyle(cream)
            HStack(spacing: 24) {
                ForEach(TVHomeLayout.allCases, id: \.self) { choice in
                    Button { layout = choice } label: {
                        HStack {
                            Label(choice.rawValue, systemImage: choice.symbol)
                            Spacer()
                            Image(systemName: layout == choice ? "checkmark.circle.fill" : "circle")
                        }
                        .font(TVType.title)
                        .frame(width: 365).padding(.horizontal, 26).padding(.vertical, 18)
                        .background(layout == choice ? accent.opacity(0.5) : Color.white.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(TVCardStyle())
                    .accessibilityAddTraits(layout == choice ? .isSelected : [])
                }
            }
            Text(layout == .cinematic ? "Keep the hero in view. Move up or down one row at a time." :
                 "Scroll the whole page with all rows stacked below the hero.")
                .font(TVType.metadata).foregroundStyle(.secondary)
        }
    }

    private var settings: some View {
        PunkSettingsIndex(name:"PanelPunk",logo:UIImage(named:"panelpunk-logo") ?? UIImage(),
                          stats:["\(library.count.formatted()) saved comics",
                                 "\(favorites.count.formatted()) favorites",
                                 "\(history.count.formatted()) in history"]) {
            settingsPage("General") {
                Toggle("Punk Roulette Sound", isOn: $rouletteSound)
                Toggle("Private Reading · Do not save progress", isOn: $incognito)
            }
            settingsPage("Customize Home") {
                appearance
                Toggle("Rotate Spotlight", isOn: $rotate)
                Toggle("Storyboard Resume Cards", isOn: $storyboard)
                NavigationLink("Home Row Sizes") { PanelSizeEditor(classic: layout == .classic) }
                NavigationLink("Home Rows") { TVRowsEditor() }
            }
            settingsLink("Top Shelf") {
                TVTopShelfSettings(layout: $shelfLayout, resume: $shelfResume, releases: $shelfReleases,
                                   refresh: $shelfRefresh, status: $shelfStatus)
            }
            settingsPage("Connections & Sources") {
                sourceOptions
                if let error { Text(error).foregroundStyle(.secondary) }
            }
            settingsLink("Metadata & Artwork") { TVProviderSettings(feeds: feeds) }
            settingsPage("Reading") {
                Text("While reading, press Play/Pause for Guided View or Full Page. Use Left and Right to move between panels. Press Select for controls.")
                    .font(TVType.metadata).foregroundStyle(.secondary)
                Picker("Default Reading Mode", selection: $readingMode) {
                    ForEach(TVReadingMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Page Turn Sound", isOn: $pageTurnSound)
                Toggle("Right-to-Left Navigation", isOn: $rtl)
                Toggle("Show Page Numbers", isOn: $pageNumbers)
            }
            settingsPage("Sync & Backup") {
                Button("Import from iPhone") { importing = true }.buttonStyle(TVActionStyle())
                Text("Import a fresh JSON backup to include library dates in Recently Added. Older backups still work. Keep your backup because Apple TV may reclaim cached data.")
                    .font(TVType.metadata).foregroundStyle(.secondary)
                if let failure = store.failure { Text(failure) }
            }
            settingsPage("About") { settingsAbout("PanelPunk") }
        }
        .onAppear { draftAddress = address; draftUsername = username }
        .onExitCommand { route = .home }
    }

    @ViewBuilder private var sourceOptions: some View {
        if TVExtension.available {
            Button("Verify BatCave") { showBatCheck = true }
                .buttonStyle(TVCardStyle())
            Text("Read directly on Apple TV").font(TVType.title)
            ForEach(TVExtension.allCases, id: \.rawValue) { item in
                Button {
                    mode = item.rawValue
                    catalogRefresh += 1
                } label: {
                    Label(item.name, systemImage: local == item ? "checkmark.circle.fill" : "circle")
                }
                .buttonStyle(TVCardStyle(selected: local == item))
            }
            if local != nil {
                Button("Use Suwayomi") { mode = "server" }
            }
        }
        if local == nil {
            TextField("Suwayomi HTTPS URL", text: $draftAddress)
            TextField("HTTP Basic username", text: $draftUsername)
            SecureField("HTTP Basic password", text: $password)
            Button("Save Source Credentials") {
                guard let source = try? TVComicSource(address: draftAddress, username: draftUsername) else {
                    error = TVSourceError.configuration.localizedDescription
                    return
                }
                let account = TVComicSource.account(base: source.base, username: draftUsername)
                if !password.isEmpty, !TVSourceCredentials.save(password, for: account) {
                    error = "Could not save the password to Keychain."
                    return
                }
                address = source.base.absoluteString
                username = draftUsername
                password = ""
                catalogRefresh += 1
            }
            if !sources.isEmpty {
                Button("Comic Source · " + (sources.first { $0.id == selectedSource }?.name ?? "Choose")) {
                    sourcePicker = true
                }
            }
        }
    }

    private func refresh() async {
        loadingCatalog = false
        needsVerification = false
        error = nil
        guard let source else { sources = []; popular = []; latest = []; return }
        let captured = tag
        sources = []
        popular = []
        latest = []
        index = 0
        loadingCatalog = true
        defer { if captured == tag { loadingCatalog = false } }
        do {
            let available = try await source.sources()
            guard !Task.isCancelled, captured == tag else { return }
            sources = available
            guard let selected = available.first(where: { $0.id == selectedSource }) else {
                if let first = available.first { selectedSource = first.id }
                else { error = "No comics sources are available on this server." }
                return
            }
            let items: SuwayomiMangaPage
            do {
                items = try await source.catalog(selected.id, page: 1)
            } catch TVSourceError.verification where local == .batcave {
                let feed = try await source.catalog(selected.id, page: 1, latest: true)
                guard !Task.isCancelled, captured == tag else { return }
                guard !feed.mangaList.isEmpty else { throw TVSourceError.verification }
                latest = unique(feed.mangaList.map { TVComic($0, sourceID: selected.id) })
                return
            }
            guard !Task.isCancelled, captured == tag else { return }
            popular = unique(items.mangaList.map { TVComic($0, sourceID: selected.id) })
            if selected.supportsLatest {
                let items = try await source.catalog(selected.id, page: 1, latest: true)
                guard !Task.isCancelled, captured == tag else { return }
                latest = unique(items.mangaList.map { TVComic($0, sourceID: selected.id) })
            }
        } catch {
            guard !Task.isCancelled, captured == tag else { return }
            if case TVSourceError.verification = error { needsVerification = true }
            self.error = error.localizedDescription
        }
    }

    private var shelfJob: TVShelfJob {
        let count = source == nil || incognito ? 0 : min(10, max(0, shelfResume))
        let newCount = source == nil ? 0 : min(10, max(0, shelfReleases))
        return TVShelfJob(scope: namespace, layout: shelfLayout, resumeCount: count, releaseCount: newCount,
                          revision: coverRevision, refresh: shelfRefresh,
                          reading: readingShelf.reading.prefix(count).map(TVShelfJob.Reading.init),
                          releases: feeds.shelves[.releases].map { Array($0.prefix(newCount > 0 ? 10 : 0)) })
    }

    private func openShelf(_ url: URL) async {
        guard source != nil else { return }
        let scope = namespace
        // The launcher can show more releases than our own Top Shelf.
        guard let item = ShelfStorage.snapshot()?.card(for: url) else {
            guard shelfReleases > 0, url.host == "shelf" else { return }
            let cached = await TVShelfPublisher.shared.cached(scope)
            guard namespace == scope, shelfReleases > 0, let comic = cached.first(where: {
                let token = ShelfCard.token(.releases, scope: scope, key: $0.id)
                return url.absoluteString == "panelpunktv://shelf/" + token
            }) else { return }
            sourcePicker = false
            route = .home
            navigation = NavigationPath()
            navigation.append(comic)
            return
        }
        sourcePicker = false
        route = .home
        navigation = NavigationPath()
        switch item.section {
        case .resume:
            guard !incognito, shelfResume > 0, let entry = history.first(where: {
                !$0.progress.completed && ShelfCard.token(.resume, scope: scope, key: $0.id) == item.id
            }) else { return }
            await open(entry.comic, issue: entry.issue)
        case .releases:
            guard shelfReleases > 0 else { return }
            let cached = await TVShelfPublisher.shared.cached(scope)
            guard namespace == scope, let comic = (cached + feeds.releases).first(where: {
                ShelfCard.token(.releases, scope: scope, key: $0.id) == item.id
            }) else { return }
            navigation.append(comic)
        }
    }

    private func open(_ comic: TVComic, issue: SuwayomiChapterItem) async {
        await open(comic, issue: issue, issueCover: nil)
    }

    private func open(_ comic: TVComic, issue: SuwayomiChapterItem, issueCover: String?) async {
        guard !isOpening, websiteIssue == nil else { return }
        if source?.isBatCave == true, BatCaveIssueLink.resolve(issue.path) != nil {
            let saved = history.first { $0.comic.id == comic.id && $0.issue.id == issue.id }
            websiteIssue = TVResume(comic: comic, issue: issue,
                                    progress: saved?.progress ?? TVReadingProgress(mode: readingMode),
                                    issueCover: issueCover ?? saved?.issueCover)
            return
        }
        await openNative(comic, issue: issue)
    }

    private func openNative(_ comic: TVComic, issue: SuwayomiChapterItem) async {
        guard let source, !isOpening else { return }
        isOpening = true
        defer { isOpening = false }
        do {
            let pages = try await source.pages(comic.remoteID, issue)
            guard !Task.isCancelled else { return }
            let resume = history.first { $0.comic.id == comic.id && $0.issue.id == issue.id }
            let progress = resume?.progress ?? TVReadingProgress(mode: readingMode)
            let issueWithCount = SuwayomiChapterItem(id: issue.id, index: issue.index, name: issue.name,
                chapterNumber: issue.chapterNumber, pageCount: pages.count, uploadDate: issue.uploadDate,
                scanlator: issue.scanlator, read: issue.read, path: issue.path)
            presented = TVReaderPresentation(comic: comic, issue: issueWithCount, pages: pages, source: source, progress: progress)
        } catch { openError = error.localizedDescription }
    }

    private func unique(_ comics: [TVComic]) -> [TVComic] {
        var seen = Set<String>()
        return comics.filter { seen.insert($0.id).inserted }
    }

    private func record(_ comic: TVComic, issue: SuwayomiChapterItem, progress: TVReadingProgress) {
        let item = TVResume(comic: comic, issue: issue, progress: progress)
        var entries = history.filter { $0.id != item.id }
        entries.insert(item, at: 0)
        store.update(namespace) { $0.progress = entries }
    }
}

private struct TVReaderPresentation: Identifiable {
    let comic: TVComic
    let issue: SuwayomiChapterItem
    let pages: [TVComicPage]
    let source: TVComicSource
    let progress: TVReadingProgress
    var id: String { "\(comic.id)_c\(issue.id)" }
}

private struct TVSynopsisStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(focused ? cream : .white)
            .overlay(alignment: .leading) {
                Capsule().fill(accent).frame(width: 5).offset(x: -18).opacity(focused ? 1 : 0)
            }
    }
}

struct TVWordmark: View {
    var body: some View {
        HStack(spacing: 8) {
            if let path = Bundle.main.path(forResource: "panelpunk-logo", ofType: "png"),
               let logo = UIImage(contentsOfFile: path) {
                Image(uiImage: logo).resizable().scaledToFit().frame(width: 46, height: 46)
            }
            (Text("PANEL").foregroundColor(.white) + Text("PUNK").foregroundColor(accent))
                .font(TVType.brand).tracking(0.4).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

struct TVNavigationStyle: ButtonStyle {
    var logo = false
    var selected = false
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background(logo ? Color.clear : focused ? accent : selected ? accent.opacity(0.55) : Color.white.opacity(0.15), in: Capsule())
            .brightness(logo && focused ? 0.14 : 0)
            .shadow(color: logo && focused ? accent.opacity(0.48) : .clear, radius: 12)
            .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 0.96 : focused ? 1.06 : 1)
            .padding(8)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: focused)
    }
}

// Only feather the edge during a vertical slide. At rest even the focus halo is opaque.
private struct TVShelfFade: ViewModifier, Animatable {
    var position: CGFloat
    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }
    func body(content: Content) -> some View {
        let depth = min(36, abs(position - position.rounded()) * 306)
        content.mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: depth)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: depth)
            }
        }
    }
}

struct TVCardStyle: ButtonStyle {
    var selected = false
    var round = false
    func makeBody(configuration: Configuration) -> some View {
        TVCardBody(label: configuration.label, pressed: configuration.isPressed, selected: selected, round: round)
    }
}

private struct TVCardBody<Label: View>: View {
    let label: Label
    let pressed: Bool
    let selected: Bool
    let round: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        label.padding(8)
            .background(!round && (focused || selected) ? accent.opacity(0.34) : .clear, in: RoundedRectangle(cornerRadius: 13))
            .overlay {
                if focused && !round { RoundedRectangle(cornerRadius: 13).strokeBorder(cream, lineWidth: 3) }
            }
            .scaleEffect(pressed ? 0.97 : focused && !reduceMotion ? 1.045 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: focused)
    }
}

private struct CoverTones: PreferenceKey {
    static var defaultValue: [String: Color] { [:] }
    static func reduce(value: inout [String: Color], nextValue: () -> [String: Color]) {
        value.merge(nextValue()) { first, _ in first }
    }

    // Prefer saturated midtones over paper, lettering and black panel borders.
    static func sample(_ image: CGImage) -> Color {
        guard let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return .black }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        var score = -1.0
        var color = Color.black
        for i in stride(from: 0, to: 256, by: 4) {
            let r = Double(bytes[i])/255, g = Double(bytes[i+1])/255, b = Double(bytes[i+2])/255
            let strength = max(r,g,b) - min(r,g,b) - abs((r+g+b)/3 - 0.46) * 0.4
            if strength > score {
                score = strength
                color = Color(red: r, green: g, blue: b)
            }
        }
        return color
    }
}

struct TVArtwork: View {
    let path: String?
    let source: TVComicSource
    var fill = false
    var featured = false
    var comicID: String? = nil
    var fallback: String? = nil
    @AppStorage("tv.coverRevision") private var revision = 0
    @Environment(\.isFocused) private var focused
    @State private var tone: Color?
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(white: 0.14)
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    Image(systemName: "book.closed").foregroundStyle(.secondary)
                }
            }.clipped()
        }
        .preference(key: CoverTones.self, value: tone.map { [featured ? "hero" : focused ? "focus" : "poster": $0] } ?? [:])
        .onChange(of: image) { _, new in tone = new?.cgImage.map(CoverTones.sample) }
        .task(id: (comicID ?? "") + (path ?? "") + String(revision)) {
            image = nil
            var loaded = await TVCoverCache.shared.image(source: source, path: path, comicID: comicID,
                                                         revision: revision, pixels: featured ? 1500 : 530)
            if loaded == nil, !Task.isCancelled, let fallback, fallback != path {
                loaded = await TVCoverCache.shared.image(source: source, path: fallback, comicID: comicID,
                                                        revision: revision, pixels: 530)
            }
            if !Task.isCancelled { image = loaded }
        }
        .accessibilityHidden(true)
    }
}

struct TVPoster: View {
    let comic: TVComic
    let source: TVComicSource
    var body: some View {
        NavigationLink(value: comic) {
            VStack(alignment: .leading, spacing: 8) {
                TVArtwork(path: comic.cover, source: source, fill: true, comicID: comic.id)
                    .frame(width: 188, height: 282)
                    .overlay {
                        if let hub = comic.hub ?? (comic.cover == nil ? comic.title : nil) {
                            ZStack {
                                LinearGradient(colors: [.black.opacity(0.25),.black.opacity(0.88)], startPoint: .top, endPoint: .bottom)
                                Text(hub).multilineTextAlignment(.center).font(TVType.action).minimumScaleFactor(0.65).padding(10)
                            }
                        }
                    }.clipShape(RoundedRectangle(cornerRadius: 10))
                Text(comic.title).font(TVType.poster).lineLimit(1).frame(width: 188, alignment: .leading)
            }
        }
        .buttonStyle(TVCardStyle())
    }
}

struct TVActionStyle: ButtonStyle {
    var primary = false
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(TVType.action)
            .foregroundStyle(focused ? Color.black : Color.white)
            .padding(.horizontal, 26).padding(.vertical, 16)
            .background(focused ? cream : (primary ? accent : Color(white: 0.20)), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : focused ? 1.06 : 1)
    }
}

struct TVHero<Controls: View>: View {
    let title: String
    let cover: String?
    let source: TVComicSource
    var synopsis: String? = nil
    var comicID: String? = nil
    var eyebrow: String? = nil
    var position = 0
    var total = 0
    var wall: [TVComic] = []
    var facts: String? = nil
    var byline: String? = nil
    var hub: String? = nil
    var profiles: [String:TVProfile]? = nil
    var symbol: String? = nil
    @ViewBuilder let controls: () -> Controls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                ZStack {
                    Color.black
                    Group {
                        if wall.isEmpty {
                            TVArtwork(path: cover, source: source, fill: true, featured: true, comicID: comicID)
                                .scaleEffect(drift ? 1.07 : 1)
                        } else {
                            TVPosterWall(comics: wall, source: source, hub: hub, profiles: profiles)
                        }
                    }
                        .frame(width: geometry.size.width * (wall.isEmpty ? 0.76 : 1.09))
                        .clipped()
                        .mask(LinearGradient(colors: [.clear, .black.opacity(0.4), .black, .black],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    LinearGradient(colors: [.black, .black.opacity(0.74), .clear],
                                   startPoint: .leading, endPoint: UnitPoint(x: wall.isEmpty ? 0.68 : 0.57, y: 0.5))
                    LinearGradient(colors: [.black.opacity(0.42), .clear, .clear, .black.opacity(0.54)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.62),
                                             .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .padding(.horizontal, eyebrow == nil ? 0 : -76)
                .padding(.top, eyebrow == nil ? 0 : -165)
                .padding(.bottom, eyebrow == nil ? 0 : -315)
                .allowsHitTesting(false)
                if eyebrow == nil, cover != nil {
                    TVArtwork(path: cover, source: source, comicID: comicID)
                        .frame(width: 236, height: 354)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.8), radius: 24, y: 12)
                        .padding(.trailing, 108)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                VStack(alignment: .leading, spacing: 16) {
                    if let eyebrow {
                        Text(eyebrow).font(TVType.eyebrow).tracking(2.4)
                    }
                    HStack(spacing: 23) {
                        if eyebrow != nil {
                            Image(systemName: symbol ?? (hub == nil ? "book" : "safari"))
                                .font(.system(size: 52, weight: .semibold)).foregroundStyle(accent)
                        }
                        if let hub {
                            let words = hub.uppercased().split(separator: " ")
                            (Text(words.dropLast().joined(separator: " ") + (words.count > 1 ? " " : ""))
                                + Text(String(words.last ?? "")).foregroundColor(words.count > 1 ? accent : .white))
                                .font(TVType.hero).lineLimit(1).minimumScaleFactor(0.6)
                        } else {
                            TVLogoTitle(title: title, comicID: comicID)
                        }
                    }.frame(maxWidth: geometry.size.width * 0.55, alignment: .leading)
                    if let facts, !facts.isEmpty { Text(facts).font(TVType.title).lineLimit(1).minimumScaleFactor(0.75) }
                    if let byline { Text(byline).font(TVType.metadata).lineLimit(1) }
                    if let synopsis, !synopsis.isEmpty {
                        Text(synopsis).font(TVType.synopsis).lineLimit(eyebrow == nil ? 3 : 2)
                            .frame(maxWidth: geometry.size.width * 0.47, alignment: .leading)
                    }
                    HStack(spacing: 18, content: controls)
                        .buttonStyle(TVActionStyle())
                    if total > 1 {
                        HStack(spacing: 13) {
                            ForEach(0..<total, id: \.self) { i in
                                Capsule().fill(i == position ? accent : Color.white.opacity(0.45))
                                    .frame(width: i == position ? 26 : 8, height: 8)
                            }
                        }
                    }
                }
                .frame(maxWidth: geometry.size.width * 0.68, alignment: .leading)
                .padding(.horizontal, eyebrow == nil ? 108 : 32)
            }
        }
        .frame(height: eyebrow == nil ? 504 : 390)
        .onAppear {
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) { drift = true }
            }
        }
    }
}

extension Array where Element == SuwayomiChapterItem {
    var tvReadingOrder: [Element] {
        let sorted = self.sorted { $0.index < $1.index }
        let numbers = sorted.filter { $0.chapterNumber >= 0 }
        let reversed = (numbers.first?.chapterNumber ?? 0) > (numbers.last?.chapterNumber ?? 0)
        return reversed ? Array(sorted.reversed()) : sorted
    }
}

private struct TVComicDetail: View {
    let comic: TVComic
    let source: TVComicSource
    @ObservedObject var store: TVCollections
    let namespace: String
    let catalog: [TVComic]
    @State private var covers: [String:String] = [:]
    @State private var ready = false
    @State private var descending = false
    @State private var expanded = false
    private var cover: String? { info?.cover?.absoluteString ?? detail?.thumbnailUrl ?? comic.cover }
    private var summary: String? {
        let text = [detail?.description, info?.summary].compactMap { $0 }.max { $0.count < $1.count }
        return text?.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }
    private var subtitle: String {
        let sourceName = TVExtension.allCases.first { $0.sourceID == comic.sourceID }?.name ?? "Suwayomi"
        let year = info?.publicationLabel ?? PanelPunkMetron.year(comic.title).map { String($0) }
        let count = issues.isEmpty ? nil : "\(issues.count) " + (issues.count == 1 ? "issue" : "issues")
        return [info?.publisher, year, sourceName, count].compactMap { $0 }.joined(separator: "   ·   ")
    }
    private var ordered: [SuwayomiChapterItem] {
        let forward = issues.tvReadingOrder
        return descending ? Array(forward.reversed()) : forward
    }
    private var firstIssue: SuwayomiChapterItem? { descending ? ordered.last : ordered.first }
    private var profile: TVProfile? { collection.profiles?[comic.id] }

    private var collection: TVCollection { store.entries[namespace] ?? TVCollection() }
    private var saved: Bool { collection.saved.contains { $0.id == comic.id } }
    private var favorite: Bool { collection.favorites.contains { $0.id == comic.id } }
    private var marks: [TVResume] { collection.progress.filter { $0.comic.id == comic.id } }
    private var resume: TVResume? { marks.first { !$0.progress.completed } }
    private func toggleSave() { store.toggle(comic, in: namespace, \.saved) }
    private func toggleFavorite() { store.toggle(comic, in: namespace, \.favorites) }
    @State private var info: PanelPunkExternalComic?
    let openIssue: (SuwayomiChapterItem, String?) async -> Void

    private func open(_ issue: SuwayomiChapterItem) async {
        let number = PanelPunkArtwork.number(String(issue.issueLabel.dropFirst()))
        await openIssue(issue, covers[number])
    }
    @State private var detail: SuwayomiMangaDetail?
    @State private var issues: [SuwayomiChapterItem] = []
    @State private var error: String?
    @State private var retry = 0

    private func updateProfile() {
        guard !Task.isCancelled, detail != nil || info != nil else { return }
        let old = collection.profiles?[comic.id]
        let profile = TVProfile(writer: old?.writer ?? detail?.author, artist: old?.artist,
            publisher: info?.publisher ?? old?.publisher,
            genres: TVGenres.merged(old?.genres, detail?.genre, info?.genres))
        guard old != profile else { return }
        store.update(namespace) { value in
            if value.profiles == nil { value.profiles = [:] }
            value.profiles?[comic.id] = profile
        }
    }

    private var key: String { "tv.issues." + source.scope + "." + comic.id }

    private func tile(_ issue: SuwayomiChapterItem) -> some View {
        let read = marks.contains { $0.issue.id == issue.id && $0.progress.completed }
        let mark = TVBookmark(comic: comic, issue: issue)
        let pinned = collection.bookmarks?[mark.id] != nil
        let number = PanelPunkArtwork.number(String(issue.issueLabel.dropFirst()))
        return Button { Task { await open(issue) } } label: {
            TVIssueTile(issue: issue, comic: comic, source: source, artwork: covers[number],
                        ready: ready, read: read, pinned: pinned)
        }
        .buttonStyle(TVCardStyle())
        .contextMenu {
            Button(pinned ? "Remove Bookmark" : "Bookmark Issue") {
                store.update(namespace) { value in
                    if pinned { value.bookmarks?[mark.id] = nil }
                    else { value.addBookmark(mark) }
                }
            }
            Button(read ? "Mark Unread" : "Mark Read") {
                store.update(namespace) {
                    $0.progress.removeAll { $0.comic.id == comic.id && $0.issue.id == issue.id }
                    if !read { $0.progress.insert(TVResume(comic: comic, issue: issue, progress: .init(mode: .full, completed: true)), at: 0) }
                }
            }
        }
    }

    private var issueShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 20) {
                TVCaption(title: "Issues", symbol: "book")
                Text("\(issues.count)").foregroundStyle(.secondary)
                Spacer()
                Button {
                    descending.toggle()
                } label: {
                    Label(descending ? "Newest first" : "Oldest first", systemImage: descending ? "arrow.down" : "arrow.up")
                        .font(TVType.metadata).padding(.horizontal, 20).padding(.vertical, 12)
                }.buttonStyle(TVNavigationStyle())
            }
            if !issues.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 17) {
                        ForEach(ordered) { issue in tile(issue) }
                    }.padding(12)
                }.frame(height: 352).scrollIndicators(.hidden).focusSection()
            }
            if let error {
                Text(error)
                Button("Retry Issues") { retry += 1 }.buttonStyle(TVActionStyle())
            } else if issues.isEmpty { ProgressView("Loading issues") }
        }
    }

    private var detailHero: some View {
        TVHero(title: comic.title, cover: cover, source: source, comicID: comic.id, facts: subtitle,
               byline: profile?.credits ?? detail?.author) {
            if let resume {
                Button { Task { await open(resume.issue) } } label: {
                    Label("Resume", systemImage: "book")
                }.buttonStyle(TVActionStyle(primary: true))
            } else if let first = firstIssue {
                Button { Task { await open(first) } } label: {
                    Label("Start", systemImage: "book")
                }.buttonStyle(TVActionStyle(primary: true))
            }
            Button(action: toggleSave) { Image(systemName: saved ? "bookmark.fill" : "bookmark") }
                .accessibilityLabel(saved ? "Remove from Watchlist" : "Watchlist")
            Button(action: toggleFavorite) { Image(systemName: favorite ? "heart.fill" : "heart") }
                .accessibilityLabel(favorite ? "Remove from Favorites" : "Favorite")
            NavigationLink {
                TVBookSettings(comic: comic, namespace: namespace, store: store)
            } label: { Image(systemName: "ellipsis") }.accessibilityLabel("Manage Library & Artwork")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                detailHero
                VStack(alignment: .leading, spacing: 20) {
                    if let summary, !summary.isEmpty {
                        TVCaption(title: "Synopsis", symbol: "text.bubble")
                        Button { expanded.toggle() } label: {
                            Text(summary).font(.system(size: 28)).multilineTextAlignment(.leading)
                                .lineLimit(expanded ? nil : 3).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                        }.buttonStyle(TVSynopsisStyle()).accessibilityHint("Select to expand or collapse")
                    }
                    if let tags = profile?.genreLabels, !tags.isEmpty {
                        Text(tags.prefix(6).joined(separator: "   ·   ")).font(TVType.metadata).foregroundStyle(cream).lineLimit(1)
                    }
                    issueShelf
                    TVRelated(title: comic.title, profile: profile, info: info, collection: collection, catalog: catalog, source: source)
                    if let info { TVCredits(info: info) }
                }.padding(.horizontal, 108)
            }.padding(.bottom, 90)
        }
        .ignoresSafeArea()
        .background(TVDetailBackground(cover: cover, source: source, id: comic.id))
        .task {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-homeCheck") { return }
            #endif
            detail = try? await source.detail(comic.remoteID, path: comic.path)
            updateProfile()
        }
        .task {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-homeCheck") { return }
            #endif
            info = await TVFeeds.enrich(comic.title)
            updateProfile()
            covers = await PanelPunkDiscovery.issueImages(info)
            ready = true
        }
        .task(id: retry) {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-homeCheck") {
                detail = SuwayomiMangaDetail(id: 1, title: comic.title, thumbnailUrl: comic.cover, author: "Sample author",
                    description: "A limited series in twelve issues.", genre: ["Mystery", "Adventure"], status: nil)
                issues = (1...12).map { n in
                    SuwayomiChapterItem(id: n, index: n, name: "Issue #\(n)", chapterNumber: Float(n), pageCount: 24, uploadDate: nil, scanlator: nil, read: false)
                }
                covers = Dictionary(uniqueKeysWithValues: (1...12).map { (String($0) + ".0", "test-cover-\($0)") })
                ready = true
                updateProfile()
                return
            }
            #endif
            if let data = try? Data(contentsOf: TVFiles.file(key)),
               let cached = try? JSONDecoder().decode([SuwayomiChapterItem].self, from: data) { issues = cached }
            error = nil
            do {
                let fetched = try await source.issues(comic.remoteID, path: comic.path).sorted { $0.index < $1.index }
                guard !Task.isCancelled else { return }
                issues = fetched
                if fetched.isEmpty { error = "This source has no issues for this comic." }
                if let data = try? JSONEncoder().encode(issues) { try? data.write(to: TVFiles.file(key), options: .atomic) }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct TVCatalog: View {
    let source: TVComicSource
    let sourceID: String
    let title: String
    let feeds: TVFeeds
    let collection: TVCollection
    var latest = false
    @State private var comics: [TVComic] = []
    @State private var input = ""
    @State private var query = ""
    @State private var page = 1
    @State private var more = false
    @State private var error: String?
    @State private var loading = false
    @State private var attempt = 0
    @State private var alphabetical = false

    var body: some View {
        HStack(alignment: .top, spacing: 36) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210))], spacing: 24) {
                    ForEach(alphabetical ? comics.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } : comics) {
                        TVPoster(comic: $0, source: source)
                    }
                }
                if loading { ProgressView().padding() }
                if let error { Text(error).padding(); Button("Retry") { attempt += 1 } }
                else if more { Button("Load More") { page += 1 }.padding() }
                else if comics.isEmpty, !loading { Text("No comics found").padding() }
            }
            VStack(alignment: .leading, spacing: 25) {
                Text(title).font(TVType.section)
                NavigationLink("Discover Comics") { TVDiscover(source: source, feeds: feeds, collection: collection) }.buttonStyle(TVActionStyle())
                TextField("Comic title", text: $input).onSubmit { search(input) }
                Button("Search") { search(input) }
                Toggle("Sort Loaded Titles A–Z", isOn: $alphabetical)
                Button("Reset") { input = ""; alphabetical = false; search("") }
            }.frame(width: 350)
        }
        .padding(55)
        .background(Color.black.ignoresSafeArea())
        .task(id: "\(query)\n\(page)\n\(attempt)") {
            let requestedPage = page
            loading = true
            error = nil
            defer { if !Task.isCancelled { loading = false } }
            do {
                let result = try await source.catalog(sourceID, page: requestedPage, search: query, latest: latest)
                guard !Task.isCancelled else { return }
                if requestedPage == 1 { comics = [] }
                var seen = Set(comics.map(\.id))
                comics += result.mangaList.map { TVComic($0, sourceID: sourceID) }
                    .filter { seen.insert($0.id).inserted }
                more = result.hasNextPage
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func search(_ text: String) {
        query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        page = 1
        attempt += 1
    }
}

private enum HomeCardSize: String, CaseIterable {
    case compact = "Compact", standard = "Standard", large = "Large", wide = "Wide"
    var scale: CGFloat {
        switch self {
        case .compact: return 220 / 280
        case .standard: return 1
        case .large: return 340 / 280
        case .wide: return 420 / 280
        }
    }
}

private struct HomeSizing {
    @Binding var saved: Data
    var classic: Bool
    private var prefix: String { classic ? "Classic/" : "Cinematic/" }
    private var values: [String:String] {
        (try? JSONDecoder().decode([String:String].self, from: saved)) ?? [:]
    }
    private func choice(_ id: String) -> HomeCardSize? {
        values[prefix + id].flatMap(HomeCardSize.init(rawValue:))
    }
    func size(_ id: String) -> HomeCardSize {
        choice(id) ?? choice("") ?? .standard
    }
    func control(_ id: String, _ title: String) -> some View {
        let current = choice(id)
        let effective = size(id)
        return Button {
            var options: [HomeCardSize?] = HomeCardSize.allCases.map { Optional($0) }
            if !id.isEmpty { options.insert(nil, at: 0) }
            let index = options.firstIndex(of: id.isEmpty ? effective : current) ?? 0
            var changed = values
            changed[prefix + id] = options[(index + 1) % options.count]?.rawValue
            if let data = try? JSONEncoder().encode(changed) { saved = data }
        } label: {
            HStack {
                Text(title).lineLimit(1)
                Spacer()
                Text((!id.isEmpty && current == nil ? "Default · " : "") + effective.rawValue)
                Image(systemName: "arrow.triangle.2.circlepath")
            }
        }
    }
}

private struct HomeSizeEditor: View {
    let classic: Bool
    let rows: [(id:String, title:String)]
    let exit: () -> Void
    @AppStorage("home.row.sizes.v1") private var saved = Data()
    var body: some View {
        let sizing = HomeSizing(saved: $saved, classic: classic)
        VStack {
            HStack {
                Text((classic ? "Classic" : "Cinematic") + " Home Row Sizes").font(.title2)
                Spacer()
                Button("Done", action: exit)
            }
            List {
                sizing.control("", "Default Size")
                ForEach(rows, id: \.id) { row in
                    sizing.control(row.id, row.title)
                }
            }
        }.padding(60).onExitCommand(perform: exit)
    }
}

private struct PanelSizeEditor: View {
    @Environment(\.dismiss) private var dismiss
    let classic: Bool
    var body: some View {
        HomeSizeEditor(classic: classic, rows: TVRow.allCases.map {
            ($0.rawValue, $0 == .resume ? "Continue Reading" : $0.rawValue)
        }) { dismiss() }
    }
}

// Match StreamPunk's TV settings geometry and remote focus treatment.
private struct PunkSettingsIndex<Rows: View>: View {
    let name: String
    let logo: UIImage
    let stats: [String]
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        GeometryReader { geometry in
            let gutter: CGFloat = 72
            let profileWidth: CGFloat = 400
            VStack(spacing:36) {
                Text("Settings").font(.system(size:56,weight:.semibold))
                HStack(spacing:gutter) {
                    VStack(spacing:12) {
                        Image(uiImage:logo).resizable().scaledToFit().frame(width:350,height:350)
                            .accessibilityHidden(true)
                        Text(name.uppercased()).font(.system(size:32,weight:.black)).italic().foregroundStyle(accent)
                        ForEach(stats.indices,id:\.self) { index in
                            Text(stats[index]).font(.system(size:30)).foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.76)
                        }
                    }.frame(width:profileWidth)
                    VStack(spacing:16) { rows() }
                        .frame(width:max(0,geometry.size.width-profileWidth-gutter*3)).focusSection()
                }
            }.padding(.horizontal,gutter).frame(maxWidth:.infinity,maxHeight:.infinity)
        }.background(PunkSettingsCanvas()).toolbar(.hidden,for:.navigationBar)
    }
}

private struct PunkSettingsCanvas: View {
    var body: some View {
        ZStack {
            Color(white:0.035)
            RadialGradient(colors:[accent.opacity(0.19),.clear],center:UnitPoint(x:0.19,y:0.52),
                           startRadius:10,endRadius:960)
        }.ignoresSafeArea()
    }
}

private struct PunkSettingsPill: ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        Face(label:configuration.label,pressed:configuration.isPressed).focusEffectDisabled()
    }
    private struct Face: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var still
        var body: some View {
            label.foregroundStyle(focused ? Color.white : Color.white)
                .background(focused ? accent : Color.white.opacity(0.22),in:Capsule())
                .shadow(color:.black.opacity(focused ? 0.22 : 0),radius:10,y:5)
                .scaleEffect(still ? 1 : pressed ? 0.99 : focused ? 1.025 : 1)
                .animation(still ? nil : .easeInOut(duration:0.18),value:focused)
        }
    }
}

private func settingsLink<Page: View>(_ title:String,@ViewBuilder page:@escaping () -> Page) -> some View {
    NavigationLink {
        page().frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(PunkSettingsCanvas()).toolbar(.hidden,for:.navigationBar)
    } label: {
        HStack {
            Text(title)
            Spacer()
            Image(systemName:"chevron.right").opacity(0.72)
        }.font(.system(size:36)).padding(.horizontal,26).frame(height:68)
    }.buttonStyle(PunkSettingsPill())
}

private func settingsPage<Content: View>(_ title:String,@ViewBuilder content:@escaping () -> Content) -> some View {
    settingsLink(title) {
        ScrollView {
            VStack(alignment:.leading,spacing:24) {
                Text(title).font(.largeTitle.bold())
                content()
            }.frame(maxWidth:.infinity,alignment:.leading).padding(80)
        }
    }
}

private func settingsAbout(_ name:String) -> some View {
    VStack(alignment:.leading,spacing:16) {
        Text(name + " for Apple TV")
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        Text("Version " + version + " · Build " + build).foregroundStyle(.secondary)
    }
}
