import SwiftUI
import Kingfisher
import AVFoundation
import GRDB

struct LibraryView: View {
    @State private var viewModel: LibraryViewModel
    @State private var extensionManager = ExtensionManager.shared
    @State private var settings = AppSettings.shared
    @Environment(\.yomiCanvas) private var canvas
    @AppStorage("panelPunkHiddenRecent") private var hiddenRecent = ""
    @AppStorage("panelPunkHiddenResume") private var hiddenResume = ""
    @AppStorage(PanelPunkHomeLayout.key) private var homeLayout = PanelPunkHomeLayout()
    @State private var favorites: [Manga] = []
    @AppStorage("ppResumeBackground") private var resumeBackground = "Shelf Band"
    @State private var spotlightAmbient: UIImage?
    @AppStorage("ppHeroSize") private var ambientHeroSize = 1
    @Environment(\.accessibilityReduceMotion) private var ambientReduceMotion
    private var ambientHeroHeight: CGFloat { PanelPunkShelfSize.width(ambientHeroSize, base: 390) }
    @AppStorage("ppResumeStyle") private var ambientResumeStyle = "Storyboard"
    @Environment(\.colorScheme) private var ambientScheme
    private var ambientResumeHeight: CGFloat {
        guard let item = homeLayout[.rows].first(where: { $0.id == "Resume" && $0.visible }) else { return 0 }
        let size = homeLayout.size(item, in: .rows)
        return ambientResumeStyle == "Circles"
            ? PanelPunkShelfSize.width(size, base: 130) + 56
            : PanelPunkShelfSize.width(size, base: 235) * 0.8 + 83
    }
    private var ambientNextHeight: CGFloat {
        let rows = homeLayout[.rows].filter(\.visible)
        let next = rows.first { $0.id != "Resume" }
        guard let next else { return 200 }
        let size = homeLayout.size(next, in: .rows)
        if ["Discover", "My Library"].contains(next.id) {
            return PanelPunkShelfSize.width(size, base: 105) + 14
        }
        return PanelPunkShelfSize.width(size, base: 135) * 1.5 + 32
    }
    private var integratedAmbient: some View {
        let hero = ambientHeroHeight
        let sharpHeight = hero + ambientResumeHeight * 0.82
        let resumeEnd = hero + ambientResumeHeight
        let neutralAt = resumeEnd + max(65, ambientNextHeight * 0.55)
        let total = resumeEnd + max(240, ambientNextHeight * 1.65)
        return GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                if let image = spotlightAmbient {
                    ZStack(alignment: .topTrailing) {
                        Color.black
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: geo.size.width, height: total)
                            .clipped().blur(radius: 65).saturation(1.6)
                            .overlay(Color.black.opacity(0.35))
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: geo.size.width * 0.71, height: sharpHeight)
                            .clipped()
                            .mask(LinearGradient(stops: [
                                .init(color: .white, location: 0),
                                .init(color: .white, location: min(0.82, hero / sharpHeight * 0.82)),
                                .init(color: .white.opacity(0.45), location: 0.88),
                                .init(color: .clear, location: 1)
                            ], startPoint: .top, endPoint: .bottom))
                            .mask(LinearGradient(stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .white.opacity(0.5), location: 0.35),
                                .init(color: .white, location: 0.72)
                            ], startPoint: .leading, endPoint: .trailing))
                        LinearGradient(stops: [
                            .init(color: .black.opacity(0.95), location: 0),
                            .init(color: .black.opacity(0.7), location: 0.25),
                            .init(color: .clear, location: 0.72)
                        ], startPoint: .leading, endPoint: .trailing)
                    }
                    .frame(width: geo.size.width, height: total)
                    .clipped()
                    .mask(LinearGradient(stops: [
                        .init(color: .white, location: 0),
                        .init(color: .white, location: min(0.80, (hero + ambientResumeHeight * 0.65) / total)),
                        .init(color: .white.opacity(ambientScheme == .light ? 0.22 : 0.48), location: neutralAt / total),
                        .init(color: .white.opacity(0.10), location: 0.92),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom))
                    .id(ObjectIdentifier(image))
                    .transition(.opacity)
                } else {
                    Color.black.frame(height: hero)
                }
            }
            .animation(ambientReduceMotion ? nil : .easeInOut(duration: 0.65), value: spotlightAmbient.map { ObjectIdentifier($0) })
        }.frame(height: total).allowsHitTesting(false).accessibilityHidden(true)
    }
    @State private var heroSeed = UUID().uuidString
    @State private var spotlightIndex = 0
    @State private var featured: [PanelPunkHeroItem] = []
    @State private var heroReleases: [PanelPunkExternalComic] = []
    @State private var heroPopular: [PanelPunkExternalComic] = []
    @State private var spotlightLabels: [String: String] = [:]
    private var spotlightHero: some View {
        PanelPunkSpotlight(candidates: featured, labels: spotlightLabels, index: $spotlightIndex, ambient: $spotlightAmbient)
            .onAppear { heroSeed = UUID().uuidString; refreshSpotlight() }
            .task(id: spotlightRefreshKey) { refreshSpotlight() }
            .task(id: Calendar.current.startOfDay(for: Date())) {
                heroReleases = (try? await PanelPunkDiscovery.releases()) ?? []
                guard !Task.isCancelled else { return }
                refreshSpotlight()
                heroPopular = (try? await PanelPunkDiscovery.rankedPopular(.issues)) ?? []
                guard !Task.isCancelled else { return }
                refreshSpotlight()
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name.panelPunkReadingSaved)) { _ in
                Task { await viewModel.loadLibrary(); refreshSpotlight() }
            }
    }
    private var spotlightRefreshKey: String {
        let ids = shownManga.map { $0.id + ":" + String($0.lastReadAt?.timeIntervalSince1970 ?? 0) }.joined(separator: ",")
        let dates = viewModel.libraryAddedDates.count
        let unread = viewModel.unreadCounts.values.reduce(0, +)
        let categories = favorites.map(\.id).joined(separator: ",")
        return ids + "|\(dates)|\(unread)|" + categories + "|" + hiddenRecent + "|" + hiddenResume
    }
    private func refreshSpotlight() {
        let pool = shownManga.filter { PanelPunkArtwork.seriesCover($0) != nil || $0.coverURL != nil }
        let day = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        func rank(_ manga: Manga) -> UInt64 {
            ("\(day):" + manga.id).utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        }
        let daily = pool.filter { !PanelPunkReadingShelf.isHidden($0, in: hiddenResume) }.sorted { rank($0) < rank($1) }
        let resume = pool.filter { !PanelPunkReadingShelf.isHidden($0, in: hiddenResume) && $0.lastReadAt != nil && $0.readingStatus != .completed && (viewModel.unreadCounts[$0.id] ?? 0) > 0 }.sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
        let hidden = Set(hiddenRecent.split(separator: ",").map(String.init))
        let recent = pool.filter { !PanelPunkReadingShelf.isHidden($0, in: hiddenResume) && viewModel.libraryAddedDates[$0.id] != nil && !hidden.contains(Data($0.id.utf8).base64EncodedString()) }.sorted { (viewModel.libraryAddedDates[$0.id] ?? 0) > (viewModel.libraryAddedDates[$1.id] ?? 0) }
        let groups: [(String, [PanelPunkHeroItem])] = [
            ("RESUME", resume.map { PanelPunkHeroItem(local: $0) }),
            ("NEW RELEASE", heroReleases.filter { $0.cover != nil }.map { PanelPunkHeroItem(external: $0) }),
            ("RECENTLY ADDED", recent.map { PanelPunkHeroItem(local: $0) }),
            ("POPULAR", heroPopular.filter { $0.cover != nil }.map { PanelPunkHeroItem(external: $0) }),
            ("DAILY PICK", Array(daily.prefix(20)).map { PanelPunkHeroItem(local: $0) }),
            ("UNREAD", daily.filter { $0.lastReadAt == nil && $0.readingStatus != .completed && $0.readingStatus != .reading && (viewModel.unreadCounts[$0.id] ?? 0) > 0 }.map { PanelPunkHeroItem(local: $0) })
        ]
        var picked: [PanelPunkHeroItem] = []
        var labels: [String: String] = [:]
        var seen = Set<String>()
        func heroRank(_ item: PanelPunkHeroItem, category: String) -> UInt64 {
            (heroSeed + ":" + category + ":" + item.id).utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        }
        for (label, candidates) in groups {
            var count = 0
            let randomized = candidates.sorted { a, b in
                let first = heroRank(a, category: label)
                let second = heroRank(b, category: label)
                return first == second ? a.id < b.id : first < second
            }
            for item in randomized {
                let key = PanelPunkMetron.normalized(item.title)
                guard !key.isEmpty, labels[item.id] == nil, seen.insert(key).inserted else { continue }
                picked.append(item)
                labels[item.id] = label
                count += 1
                if count == (label == "DAILY PICK" || label == "UNREAD" ? 1 : 2) { break }
            }
        }
        for manga in daily where picked.count < 10 {
            let item = PanelPunkHeroItem(local: manga)
            guard labels[item.id] == nil, seen.insert(PanelPunkMetron.normalized(item.title)).inserted else { continue }
            picked.append(item)
            labels[item.id] = "DAILY PICK"
        }
        var remaining = picked.sorted { heroRank($0, category: "ORDER") < heroRank($1, category: "ORDER") }
        picked = []
        while !remaining.isEmpty {
            let previous = picked.last.flatMap { labels[$0.id] }
            let next = remaining.firstIndex { labels[$0.id] != previous } ?? 0
            picked.append(remaining.remove(at: next))
        }
        if featured.map(\.id) != picked.map(\.id) {
            let current = featured.indices.contains(spotlightIndex) ? featured[spotlightIndex].id : nil
            featured = picked
            spotlightIndex = picked.firstIndex { $0.id == current } ?? min(spotlightIndex, max(0, picked.count - 1))
        }
        spotlightLabels = labels
    }
    private var collectionMembership: [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for category in viewModel.categories {
            if let ids = try? CategoryQueries.mangaIds(inCategory: category.id) {
                result[category.name] = Set(ids)
            }
        }
        return result
    }
    @State private var catalogOpen = false
    private var cinematicHome: Bool { !catalogOpen && !isSelecting && showsManga && viewModel.searchText.isEmpty && viewModel.selectedCategoryId == nil && viewModel.statusFilter == nil && !viewModel.sourceFilterActive }
    @State private var isSelecting = false
    @State private var showCoverRepair = false
    @State private var selectedIds: Set<String> = []
    @State private var selectedNovelIds: Set<String> = []
    @State private var confirmRemoveSelected = false
    @State private var showNewCategorySheet = false
    @State private var newCategoryName = ""
    @State private var selectedNovel: Novel? = nil
    @State private var showNovelDetail = false
    @State private var randomMangaDest: Manga? = nil
    @State private var showRandomManga = false
    @State private var deepLinkManga: Manga? = nil
    @State private var showDeepLinkManga = false
    var onBrowseTap: (() -> Void)? = nil

    init(viewModel: LibraryViewModel = LibraryViewModel(), onBrowseTap: (() -> Void)? = nil) {
        _viewModel = State(initialValue: viewModel)
        self.onBrowseTap = onBrowseTap
    }

    /// Manga | Novels switch (S199, PacoDealer): with a big library the novels sat below every manga. Only shown when
    /// the library has both; the choice is remembered. Continue reading follows it too (S200, PacoDealer).
    @AppStorage("libraryContentType") private var contentType = "manga"
    private var showsTypeSwitch: Bool { !viewModel.mangas.isEmpty && !viewModel.novels.isEmpty }
    private var showsManga: Bool { !showsTypeSwitch || contentType != "novels" }
    private var showsNovels: Bool { !showsTypeSwitch || contentType == "novels" }
    private var shownManga: [Manga] { showsManga ? viewModel.displayedManga : [] }
    private var shownNovels: [Novel] { showsNovels ? viewModel.displayedNovels : [] }

    private func observeFavorites() async {
        let observation = ValueObservation.tracking { db in
            try MangaQueries.favorites(in: db)
        }
        do {
            for try await comics in observation.values(in: appDatabase, scheduling: .immediate) {
                favorites = comics.filter(SafeMode.filter.allows)
            }
        } catch {
            if !Task.isCancelled { favorites = [] }
        }
    }

    @ViewBuilder private func homeRow(_ item: PanelPunkLayoutItem) -> some View {
        let size = homeLayout.size(item, in: .rows)
        switch item.id {
        case "Resume":
            ContinueReadingRow(showsManga: showsManga, showsNovels: showsNovels, branded: true)
        case "Recently Added":
            let dates = viewModel.libraryAddedDates
            let hidden = Set(hiddenRecent.split(separator: ",").map(String.init))
            let recent = shownManga.filter {
                dates[$0.id] != nil && !hidden.contains(Data($0.id.utf8).base64EncodedString())
            }.sorted {
                (dates[$0.id] ?? 0) > (dates[$1.id] ?? 0)
            }.prefix(20)
            if !recent.isEmpty {
                let width = PanelPunkShelfSize.width(size, base: 135)
                PanelPunkShelf {
                    PanelPunkVerticalShelfLabel(title: item.id, icon: "clock", height: width * 1.5)
                } content: {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(recent) { manga in
                            PanelPunkHomePoster(manga: manga, unread: viewModel.unreadCounts[manga.id] ?? 0, width: width, singleLineTitle: true) {
                                hiddenRecent += "," + Data(manga.id.utf8).base64EncodedString()
                            }
                        }
                    }
                }
            }
        case "Daily Picks", "Watchlist", "My Library", "Discover":
            PanelPunkHomeHubs(row: item.id, size: size, titles: shownManga,
                              favorites: favorites, collections: item.id == "Discover" ? collectionMembership : [:])
        case "Coming Soon", "Most Anticipated", "New Series":
            PanelPunkPullboxShelf(title: item.id, size: size)
        default:
            PanelPunkExternalShelf(title: item.id, size: size)
        }
    }

    /// What a category chip counts: the type the switch shows.
    private func shownCount(_ categoryId: String) -> Int {
        guard showsTypeSwitch else { return viewModel.categoryItemCounts[categoryId] ?? 0 }
        return showsNovels ? viewModel.categoryNovelCounts[categoryId] ?? 0 : viewModel.categoryMangaCounts[categoryId] ?? 0
    }

    @ViewBuilder
    private var typeSwitch: some View {
        if showsTypeSwitch && !isSelecting {
            Picker("Show", selection: $contentType) {
                Text("Manga").tag("manga")
                Text("Novels").tag("novels")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, YomiTokens.Layout.screenMargin)
            .padding(.top, 4)
        }
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: YomiTokens.Layout.coverGutter, alignment: .top),
              count: max(2, settings.libraryColumns))
    }

    /// "Sort" for All; "Sort · Favourites" when the category shown keeps its own sort (S170).
    private var sortTitle: String {
        guard let id = viewModel.selectedCategoryId,
              let name = viewModel.categories.first(where: { $0.id == id })?.name else { return String(localized: "Sort") }
        return String(localized: "Sort · \(name)")
    }

    /// Sources → each one cycles show only → hide → all (S170).
    @ViewBuilder
    private var sourceFilterMenu: some View {
        let sources = viewModel.librarySources
        if sources.count > 1 {
            Menu {
                if viewModel.sourceFilterActive {
                    Button("Show All Sources", systemImage: "arrow.counterclockwise") { viewModel.clearSourceFilter() }
                }
                Section("Tap: show only, hide, all") {
                    ForEach(sources, id: \.id) { source in
                        Button {
                            viewModel.cycleSourceFilter(source.id)
                        } label: {
                            switch viewModel.sourceFilterState(source.id) {
                            case .all: Label("\(source.name) (\(source.count))", systemImage: "circle")
                            case .only: Label("\(source.name) (\(source.count))", systemImage: "checkmark.circle.fill")
                            case .hidden: Label("\(source.name) (\(source.count))", systemImage: "minus.circle.fill")
                            }
                        }
                    }
                }
            } label: {
                Label(viewModel.sourceFilterActive ? "Sources (filtered)" : "Sources", systemImage: "square.stack.3d.up")
            }
            .menuActionDismissBehavior(.disabled)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                let hasAnyContent = !shownManga.isEmpty || !shownNovels.isEmpty
                if !hasAnyContent && !viewModel.hasLoaded {
                    // First read still running (#252): an empty canvas, not the empty-library screen.
                    Color.clear
                } else if !hasAnyContent && (!cinematicHome || viewModel.errorMessage != nil) && viewModel.searchText.isEmpty && viewModel.selectedCategoryId == nil {
                    if let error = viewModel.errorMessage {
                        // A failed library read (DB corruption, disk I/O) used to render as the
                        // ordinary "you haven't added anything yet" empty state — indistinguishable
                        // from a genuinely empty library, with the real error written to a property
                        // nothing displayed (Known Issue #150).
                        YomiEmptyState(
                            systemImage: "exclamationmark.triangle",
                            title: "Couldn't load your library",
                            message: "\(error)",
                            actionLabel: "Try again",
                            actionIcon: "arrow.clockwise"
                        ) {
                            Task { await viewModel.loadLibrary() }
                        }
                    } else if extensionManager.installed.isEmpty && KeiyoushiRepository.shared.installed.isEmpty {
                        // S147: counted only JS plugins, so a Keiyoushi-only user was told they had none; old "plugins" copy.
                        YomiEmptyState(
                            systemImage: "puzzlepiece.extension",
                            title: "No sources yet",
                            message: "Paste a repository link in Browse → Extensions and add the sources you want — or bring your library over from More → Backup.",
                            actionLabel: "Add Sources",
                            actionIcon: "puzzlepiece.extension"
                        ) {
                            appRouter.openBrowseExtensions = true
                            appRouter.selectedTab = AppRouter.tabBrowse
                        }
                    } else {
                        YomiEmptyState(
                            systemImage: "magnifyingglass",
                            title: "Your library is empty",
                            message: "Titles you add from Browse will live here as a catalog — with covers, progress and notation.",
                            actionLabel: "Browse sources",
                            actionIcon: "magnifyingglass"
                        ) {
                            appRouter.selectedTab = AppRouter.tabBrowse
                        }
                    }
                } else if !hasAnyContent && !cinematicHome {
                    // Keep the chips here too, or an empty category leaves no way back to "All".
                    VStack(spacing: 0) {
                        typeSwitch
                        categoryTabBar
                        if viewModel.searchText.isEmpty {
                            ContentUnavailableView("Nothing in this category",
                                                   systemImage: "books.vertical",
                                                   description: Text("Add titles to it from their detail page."))
                        } else {
                            ContentUnavailableView.search(text: viewModel.searchText)
                        }
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            if !cinematicHome { typeSwitch; categoryTabBar }
                            if cinematicHome && !shownManga.isEmpty {
                                spotlightHero
                                    .padding(.bottom, 0)
                            } else if catalogOpen && !isSelecting {
                                Button { catalogOpen = false } label: { Label("Home", systemImage: "chevron.left") }.padding()
                            }
                            if cinematicHome {
                                LazyVStack(spacing: 14) {
                                    ForEach(homeLayout[.rows].filter(\.visible)) { item in
                                        homeRow(item)
                                    }
                                }

                            }
                            if !cinematicHome && !shownManga.isEmpty {
                                // Show "Manga" header only when novels are also present
                                LibrarySectionHeader(title: viewModel.selectedCategoryId == nil && viewModel.searchText.isEmpty ? "All Comics" : "Comics", count: shownManga.count)
                                if settings.libraryDisplayMode == "list" {
                                    LazyVStack(spacing: 0) {
                                        ForEach(shownManga) { manga in
                                            ZStack(alignment: .leading) {
                                                NavigationLink(destination: MangaDetailView(manga: manga)) {
                                                    MangaListRow(manga: manga,
                                                                 unreadCount: viewModel.unreadCounts[manga.id] ?? 0,
                                                                 isSelecting: isSelecting,
                                                                 isSelected: selectedIds.contains(manga.id))
                                                }
                                                .buttonStyle(.plain)
                                                .disabled(isSelecting)

                                                if isSelecting {
                                                    Color.clear
                                                        .contentShape(Rectangle())
                                                        .onTapGesture {
                                                            withMotion(.spring(duration: 0.15)) {
                                                                if selectedIds.contains(manga.id) {
                                                                    selectedIds.remove(manga.id)
                                                                } else {
                                                                    selectedIds.insert(manga.id)
                                                                }
                                                            }
                                                        }
                                                }
                                            }
                                            .contentShape(Rectangle())
                                            .modifier(PanelPunkComicMenu(
                                                manga: manga, available: !isSelecting, categoryID: viewModel.selectedCategoryId,
                                                select: {
                                                    withMotion(.spring(duration: 0.2)) {
                                                        isSelecting = true
                                                        selectedIds.insert(manga.id)
                                                    }
                                                },
                                                changeReadingStatus: { status in
                                                    let id = manga.id
                                                    Task.detached { try? MangaQueries.updateReadingStatus(mangaId: id, status: status) }
                                                }
                                            ))
                                            Divider().padding(.leading, 76)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                } else {
                                    LazyVGrid(columns: columns, spacing: 20) {
                                        ForEach(shownManga) { manga in
                                            MangaCoverCell(
                                                manga: manga,
                                                isSelecting: isSelecting,
                                                isSelected: selectedIds.contains(manga.id),
                                                onLongPress: {
                                                    withMotion(.spring(duration: 0.2)) {
                                                        isSelecting = true
                                                        selectedIds.insert(manga.id)
                                                    }
                                                },
                                                onSelect: {
                                                    withMotion(.spring(duration: 0.15)) {
                                                        if selectedIds.contains(manga.id) {
                                                            selectedIds.remove(manga.id)
                                                        } else {
                                                            selectedIds.insert(manga.id)
                                                        }
                                                    }
                                                },
                                                onReadingStatusChange: { status in
                                                    let id = manga.id
                                                    Task.detached { try? MangaQueries.updateReadingStatus(mangaId: id, status: status) }
                                                },
                                                categoryID: viewModel.selectedCategoryId
                                            )
                                        }
                                    }
                                    .padding(.horizontal, YomiTokens.Layout.screenMargin)
                                }
                            }
                            if !cinematicHome && !shownNovels.isEmpty {
                                VStack(alignment: .leading, spacing: 0) {
                                    // Like the Manga header: only when both are on the page (the switch shows one type).
                                    if !shownManga.isEmpty {
                                        LibrarySectionHeader(title: "Novels", count: shownNovels.count)
                                    }
                                    if settings.libraryDisplayMode == "list" {
                                        LazyVStack(spacing: 0) {
                                            ForEach(shownNovels) { novel in
                                                ZStack(alignment: .leading) {
                                                    Button { selectedNovel = novel; showNovelDetail = true } label: {
                                                        NovelLibraryListRow(
                                                            novel: novel,
                                                            unreadCount: viewModel.novelUnreadCounts[novel.id] ?? 0,
                                                            isSelecting: isSelecting,
                                                            isSelected: selectedNovelIds.contains(novel.id)
                                                        )
                                                    }
                                                    .buttonStyle(.plain)
                                                    .disabled(isSelecting)

                                                    if isSelecting {
                                                        Color.clear
                                                            .contentShape(Rectangle())
                                                            .onTapGesture {
                                                                withMotion(.spring(duration: 0.15)) {
                                                                    if selectedNovelIds.contains(novel.id) {
                                                                        selectedNovelIds.remove(novel.id)
                                                                    } else {
                                                                        selectedNovelIds.insert(novel.id)
                                                                    }
                                                                }
                                                            }
                                                    }
                                                }
                                                .contentShape(Rectangle())
                                                .contextMenu {
                                                    if !isSelecting {
                                                    Button {
                                                        withMotion(.spring(duration: 0.2)) {
                                                            isSelecting = true
                                                            selectedNovelIds.insert(novel.id)
                                                        }
                                                    } label: {
                                                        Label("Select", systemImage: "checkmark.circle")
                                                    }
                                                    Menu {
                                                        ForEach(ReadingStatus.allCases) { status in
                                                            Button {
                                                                let id = novel.id
                                                                Task.detached { try? NovelQueries.updateReadingStatus(novelId: id, status: status) }
                                                            } label: {
                                                                Label(status.label, systemImage: status.systemImage)
                                                            }
                                                        }
                                                    } label: {
                                                        Label("Reading Status", systemImage: "bookmark")
                                                    }
                                                    Divider()
                                                    Button(role: .destructive) {
                                                        let n = novel
                                                        // Write first (only the inLibrary column), then reload (S184).
                                                        Task {
                                                            _ = await Task.detached { try? NovelQueries.setInLibrary(n, false) }.value
                                                            await viewModel.loadLibrary()
                                                        }
                                                    } label: {
                                                        Label("Remove from Library", systemImage: "trash")
                                                    }
                                                    }
                                                }
                                                Divider().padding(.leading, 76)
                                            }
                                        }
                                        .padding(.horizontal, 16)
                                    } else {
                                        LazyVGrid(columns: columns, spacing: 20) {
                                            ForEach(shownNovels) { novel in
                                                NovelLibraryCoverCell(
                                                    novel: novel,
                                                    unreadCount: viewModel.novelUnreadCounts[novel.id] ?? 0,
                                                    onTap: { selectedNovel = novel; showNovelDetail = true },
                                                    isSelecting: isSelecting,
                                                    isSelected: selectedNovelIds.contains(novel.id),
                                                    onLongPress: {
                                                        withMotion(.spring(duration: 0.2)) {
                                                            isSelecting = true
                                                            selectedNovelIds.insert(novel.id)
                                                        }
                                                    },
                                                    onSelect: {
                                                        withMotion(.spring(duration: 0.15)) {
                                                            if selectedNovelIds.contains(novel.id) {
                                                                selectedNovelIds.remove(novel.id)
                                                            } else {
                                                                selectedNovelIds.insert(novel.id)
                                                            }
                                                        }
                                                    },
                                                    onReadingStatusChange: { status in
                                                        let id = novel.id
                                                        Task.detached { try? NovelQueries.updateReadingStatus(novelId: id, status: status) }
                                                    },
                                                    onRemoveFromLibrary: {
                                                        let n = novel
                                                        // Write first (only the inLibrary column), then reload (S184).
                                                        Task {
                                                            _ = await Task.detached { try? NovelQueries.setInLibrary(n, false) }.value
                                                            await viewModel.loadLibrary()
                                                        }
                                                    }
                                                )
                                            }
                                        }
                                        .padding(.horizontal, YomiTokens.Layout.screenMargin)
                                    }
                                }
                            }
                        }.background(alignment: .top) {
                            if cinematicHome && resumeBackground == "Integrated" {
                                integratedAmbient
                            }
                        }
                        .background(canvas.bg)
                        .padding(.bottom, 24)
                    }
                    .refreshable { await viewModel.loadLibrary() }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 40, coordinateSpace: .local)
                            .onEnded { value in
                                guard abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                                let tabIds: [String?] = [nil] + viewModel.categories.map { Optional($0.id) }
                                guard let idx = tabIds.firstIndex(where: { $0 == viewModel.selectedCategoryId }) else { return }
                                if value.translation.width < -50 && idx < tabIds.count - 1 {
                                    withMotion(.easeInOut(duration: 0.2)) { viewModel.selectedCategoryId = tabIds[idx + 1] }
                                } else if value.translation.width > 50 && idx > 0 {
                                    withMotion(.easeInOut(duration: 0.2)) { viewModel.selectedCategoryId = tabIds[idx - 1] }
                                }
                            }
                    )
                    .safeAreaInset(edge: .bottom) {
                        if isSelecting {
                            selectionActionBar
                        }
                    }
                }
            }
            .task { await observeFavorites() }
            .onReceive(NotificationCenter.default.publisher(for: .panelPunkLibraryChanged)) { _ in
                Task { await viewModel.loadLibrary() }
            }
            .background(canvas.bg.ignoresSafeArea())
            .navigationTitle(isSelecting
                ? { let total = selectedIds.count + selectedNovelIds.count; return total == 0 ? "Select" : "\(total) selected" }()
                : "Library")
            .confirmationDialog("Remove selected titles from Library?", isPresented: $confirmRemoveSelected, titleVisibility: .visible) {
                Button("Remove from Library", role: .destructive) { Task { await removeSelected() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your reading history will be kept.")
            }
            .sheet(isPresented: $showCoverRepair, onDismiss: { Task { await viewModel.loadLibrary() } }) {
                NavigationStack { PanelPunkCoverRepairView(titles: viewModel.mangas) }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .searchable(text: $viewModel.searchText, prompt: "Search library")
            .toolbarVisibility(cinematicHome ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                if !isSelecting && !cinematicHome {
                    ToolbarItem(placement: .topBarLeading) {
                        Image("PanelPunkWordmark")
                            .resizable().scaledToFit().frame(maxWidth: 120, maxHeight: 26)
                            .accessibilityLabel("PanelPunk Library")
                    }
                }
                if isSelecting {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") {
                            withMotion(.spring(duration: 0.2)) {
                                isSelecting = false
                                selectedIds = []
                                selectedNovelIds = []
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        let allManga = Set(shownManga.map { $0.id })
                        let allNovels = Set(shownNovels.map { $0.id })
                        let allSelected = selectedIds == allManga && selectedNovelIds == allNovels
                        Button(allSelected ? "Deselect All" : "Select All") {
                            withMotion(.spring(duration: 0.15)) {
                                if allSelected {
                                    selectedIds = []
                                    selectedNovelIds = []
                                } else {
                                    selectedIds = allManga
                                    selectedNovelIds = allNovels
                                }
                            }
                        }
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            catalogOpen = true
                            settings.libraryDisplayMode = settings.libraryDisplayMode == "grid" ? "list" : "grid"
                        } label: {
                            Image(systemName: settings.libraryDisplayMode == "grid" ? "list.bullet" : "square.grid.2x2")
                        }
                        .accessibilityLabel(settings.libraryDisplayMode == "grid" ? Text("Show as list") : Text("Show as grid"))
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            if let pick = shownManga.randomElement() {
                                randomMangaDest = pick
                                showRandomManga = true
                            }
                        } label: {
                            Image(systemName: "shuffle")
                        }
                        .accessibilityLabel("Random title")
                        .disabled(shownManga.isEmpty)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Section(sortTitle) {
                                ForEach(SortOrder.allCases) { order in
                                    Button {
                                        viewModel.sortOrder = order
                                    } label: {
                                        Label(LocalizedStringKey(order.rawValue), systemImage: order.systemImage)
                                        if viewModel.sortOrder == order {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                            Button("Repair Missing Covers", systemImage: "photo.badge.arrow.down") { showCoverRepair = true }
                            sourceFilterMenu
                            Divider()
                            Button {
                                viewModel.statusFilter = nil
                            } label: {
                                Label("All statuses", systemImage: "line.3.horizontal.decrease")
                                if viewModel.statusFilter == nil { Image(systemName: "checkmark") }
                            }
                            ForEach(ReadingStatus.allCases.filter { $0 != .none }) { status in
                                Button {
                                    viewModel.statusFilter = viewModel.statusFilter == status ? nil : status
                                } label: {
                                    Label(status.label, systemImage: status.systemImage)
                                    if viewModel.statusFilter == status { Image(systemName: "checkmark") }
                                }
                            }
                        } label: {
                            let active = viewModel.sortOrder != .alphabetical || viewModel.statusFilter != nil
                                || viewModel.sourceFilterActive
                            Image(systemName: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        }
                        .accessibilityLabel("Sort and filter")
                    }
                }
            }
            .navigationDestination(isPresented: $showRandomManga) {
                if let manga = randomMangaDest {
                    MangaDetailView(manga: manga)
                }
            }
            .navigationDestination(isPresented: $showNovelDetail) {
                if let novel = selectedNovel {
                    NovelDetailView(novel: novel)
                }
            }
            .navigationDestination(isPresented: $showDeepLinkManga) {
                if let manga = deepLinkManga {
                    MangaDetailView(manga: manga)
                }
            }
            .onAppear { Task { await viewModel.loadLibrary() } }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("PanelPunkMigrationCompleted"))) { _ in Task { await viewModel.loadLibrary() } }
            // S156: the Library appears once, behind the first-run cover — a backup imported there showed
            // "No sources yet" until the tab was left and re-entered.
            .onChange(of: settings.hasSeenOnboarding) { Task { await viewModel.loadLibrary() } }
            .onChange(of: settings.safeMode) { Task { await viewModel.loadLibrary() } }
            .onChange(of: settings.safeModeHidesMixed) { Task { await viewModel.loadLibrary() } }
            .onChange(of: appRouter.pendingOpenMangaId, initial: true) { _, id in
                guard let id else { return }
                appRouter.pendingOpenMangaId = nil
                Task.detached {
                    guard let manga = try? MangaQueries.fetchOne(id: id) else { return }
                    await MainActor.run {
                        deepLinkManga = manga
                        showDeepLinkManga = true
                    }
                }
            }
            .onChange(of: appRouter.pendingOpenNovelId, initial: true) { _, id in
                guard let id else { return }
                appRouter.pendingOpenNovelId = nil
                Task.detached {
                    guard let novel = try? NovelQueries.fetchOne(id: id) else { return }
                    await MainActor.run {
                        selectedNovel = novel
                        showNovelDetail = true
                    }
                }
            }
        }
    }

    // MARK: - Selection Action Bar

    private var selectionActionBar: some View {
        let noneSelected = selectedIds.isEmpty && selectedNovelIds.isEmpty
        return HStack {
            Spacer()
            Button { Task { await markSelectedRead() } } label: {
                VStack(spacing: 3) {
                    Image(systemName: "checkmark").font(.title3)
                    Text("Mark read").font(YomiTokens.Font.grotesk(11, weight: .medium))
                }
            }
            .disabled(noneSelected)
            Spacer()
            Button { Task { await downloadSelected() } } label: {
                VStack(spacing: 3) {
                    Image(systemName: "arrow.down").font(.title3)
                    Text("Download").font(YomiTokens.Font.grotesk(11, weight: .medium))
                }
            }
            .disabled(selectedIds.isEmpty)
            Spacer()
            Button { confirmRemoveSelected = true } label: {
                VStack(spacing: 3) {
                    Image(systemName: "trash").font(.title3)
                    Text("Remove").font(YomiTokens.Font.grotesk(11, weight: .medium))
                }
            }
            .tint(Color.accentColor)
            .disabled(noneSelected)
            Spacer()
        }
        .frame(height: 60)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26))
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
    }

    private func removeSelected() async {
        let ids = selectedIds
        let novelIds = selectedNovelIds
        await Task.detached(priority: .userInitiated) {
            // Removing from the library keeps downloads, like the context-menu Remove (S190): this path deleted the
            // files without asking and left every chapter flagged as downloaded. Downloads deletes them on purpose.
            for id in ids { try? MangaQueries.setInLibrary(id: id, false) }
            for id in novelIds {
                guard let novel = try? NovelQueries.fetchOne(id: id) else { continue }
                try? NovelQueries.setInLibrary(novel, false)
            }
        }.value
        await viewModel.loadLibrary()
        withMotion(.spring(duration: 0.2)) {
            isSelecting = false
            selectedIds = []
            selectedNovelIds = []
        }
    }

    private func markSelectedRead() async {
        let ids = selectedIds
        let novelIds = selectedNovelIds
        await Task.detached(priority: .userInitiated) {
            for id in ids { try? ChapterQueries.markAllRead(mangaId: id) }
            for id in novelIds { try? NovelQueries.markAllChapters(novelId: id, read: true) }
        }.value
        await viewModel.loadLibrary()
        withMotion(.spring(duration: 0.2)) { isSelecting = false; selectedIds = []; selectedNovelIds = [] }
    }

    private func downloadSelected() async {
        let ids = selectedIds
        let installed = ExtensionManager.shared.installed
        let em = ExtensionManager.shared
        let mangasAndChapters: [(Manga, [Chapter])] = await Task.detached(priority: .userInitiated) {
            ids.compactMap { id -> (Manga, [Chapter])? in
                guard let manga = try? MangaQueries.fetchOne(id: id) else { return nil }
                let unread = (try? ChapterQueries.fetchUnread(mangaId: id)) ?? []
                return (manga, unread)
            }
        }.value
        for (manga, unread) in mangasAndChapters {
            // Keiyoushi/Suwayomi titles download without a JS plugin (S142).
            var bridge: JSBridge? = nil
            if let ext = installed.first(where: { $0.id == manga.sourceId }) {
                bridge = await em.loadBridge(for: ext)
            }
            guard DownloadManager.canDownload(manga, bridge: bridge) else { continue }
            unread.forEach { DownloadManager.shared.enqueue($0, manga: manga, bridge: bridge) }
        }
        withMotion(.spring(duration: 0.2)) { isSelecting = false; selectedIds = []; selectedNovelIds = [] }
    }

    // MARK: - Category Tab Bar

    @ViewBuilder
    private var categoryTabBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    LibraryTab(
                        label: "All",
                        count: settings.showCategoryItemCounts
                            ? (showsManga ? viewModel.mangas.count : 0) + (showsNovels ? viewModel.novels.count : 0) : nil,
                        isSelected: viewModel.selectedCategoryId == nil
                    ) {
                        viewModel.selectedCategoryId = nil
                    }
                    .id("tab_all")
                    ForEach(viewModel.categories) { category in
                        LibraryTab(
                            label: "\(category.name)",
                            count: settings.showCategoryItemCounts ? shownCount(category.id) : nil,
                            isSelected: viewModel.selectedCategoryId == category.id
                        ) {
                            viewModel.selectedCategoryId = category.id
                        }
                        .id("tab_\(category.id)")
                    }
                    Button {
                        newCategoryName = ""
                        showNewCategorySheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(canvas.textSecondary)
                            .frame(width: 34, height: 34)
                            .background(canvas.surface1, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New category")
                }
                .padding(.horizontal, YomiTokens.Layout.screenMargin)
                .padding(.vertical, 8)
            }
            .background(canvas.bg)
            .onChange(of: viewModel.selectedCategoryId) { _, newId in
                withMotion(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(newId.map { "tab_\($0)" } ?? "tab_all", anchor: .center)
                }
            }
        }
        .sheet(isPresented: $showNewCategorySheet) {
            NavigationStack {
                Form {
                    Section("Category name") {
                        TextField("e.g. Action, Favourites", text: $newCategoryName)
                            .autocorrectionDisabled()
                    }
                }
                .navigationTitle("New Category")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") { showNewCategorySheet = false }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save") {
                            let name = newCategoryName.trimmingCharacters(in: .whitespaces)
                            guard !name.isEmpty else { return }
                            Task {
                                await Task.detached(priority: .userInitiated) {
                                    _ = try? CategoryQueries.insert(name: name)
                                }.value
                                viewModel.loadCategories()
                                showNewCategorySheet = false
                            }
                        }
                        .disabled(newCategoryName.trimmingCharacters(in: .whitespaces).isEmpty)
                        .fontWeight(.semibold)
                    }
                }
            }
            .presentationDetents([.height(180)])
        }
    }
}

// MARK: - LibrarySectionHeader

/// "Novels      2" — Apple Music-style section title (S138, RESEARCH §26).
private struct LibrarySectionHeader: View {
    let title: LocalizedStringKey
    var count: Int? = nil
    @Environment(\.yomiCanvas) private var canvas

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(canvas.textPrimary)
            Spacer()
            if let count {
                Text("\(count)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(canvas.textSecondary)
            }
        }
        .padding(.horizontal, YomiTokens.Layout.screenMargin)
        .padding(.top, 28)
        .padding(.bottom, 12)
    }
}

// MARK: - LibraryTab

/// Category chip: filled with the label colour when selected, quiet grey otherwise.
private struct LibraryTab: View {
    let label: LocalizedStringKey
    var count: Int? = nil
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.yomiCanvas) private var canvas

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(label)
                    .fontWeight(isSelected ? .semibold : .regular)
                if let count {
                    Text("\(count)")
                        .monospacedDigit()
                        .opacity(0.6)
                }
            }
            .font(.subheadline)
            .foregroundStyle(isSelected ? canvas.bg : canvas.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(isSelected ? canvas.textPrimary : canvas.surface1, in: Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .motion(.easeInOut(duration: 0.15), value: isSelected)
    }
}

// MARK: - NovelLibraryListRow

private struct NovelLibraryListRow: View {
    let novel: Novel
    let unreadCount: Int
    var isSelecting: Bool = false
    var isSelected: Bool = false
    @Environment(\.yomiCanvas) private var canvas

    var body: some View {
        HStack(spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : canvas.textSecondary)
            }

            Group {
                if let customPath = novel.resolvedCustomCoverPath,
                   let uiImage = UIImage(contentsOfFile: customPath) {
                    Image(uiImage: uiImage).resizable().scaledToFill()
                } else {
                    KFImage(novel.coverURL)
                        .coverSized()
                        .placeholder { canvas.surface2 }
                        .fade(duration: 0.2)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: 48, height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 4) {
                Text(novel.title)
                    .font(YomiTokens.Font.grotesk(YomiTokens.TypeScale.body))
                    .foregroundStyle(canvas.textPrimary)
                    .lineLimit(2)
                Text(novel.author ?? novel.sourceId)
                    .font(YomiTokens.Font.grotesk(YomiTokens.TypeScale.footnote))
                    .foregroundStyle(canvas.textSecondary)
                    .lineLimit(1)
                if unreadCount > 0 {
                    Text(verbatim: "\(unreadCount) unread")
                        .font(YomiTokens.Font.mono(YomiTokens.TypeScale.footnote))
                        .foregroundStyle(Color.accentColor)
                }
            }
            Spacer()
            if !isSelecting {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(canvas.textSecondary.opacity(0.6))
            }
        }
        .padding(.vertical, 8)
    }
}

// MARK: - NovelLibraryCoverCell

private struct NovelLibraryCoverCell: View {
    let novel: Novel
    let unreadCount: Int
    let onTap: () -> Void
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onLongPress: (() -> Void)? = nil
    var onSelect: (() -> Void)? = nil
    var onReadingStatusChange: ((ReadingStatus) -> Void)? = nil
    var onRemoveFromLibrary: (() -> Void)? = nil

    @Environment(\.yomiCanvas) private var canvas
    @State private var sourceName: String? = nil
    @State private var settings = AppSettings.shared
    @State private var currentReadingStatus: ReadingStatus = .none

    var body: some View {
        ZStack(alignment: .topLeading) {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if let customPath = novel.resolvedCustomCoverPath,
                       let uiImage = UIImage(contentsOfFile: customPath) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .aspectRatio(2 / 3, contentMode: .fill)
                            .coverAspectSized()
                    } else {
                        CoverImage(url: novel.coverURL)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: YomiTokens.Radius.cover))
                .coverHairline()
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: YomiTokens.Radius.cover)
                            .fill(Color.accentColor.opacity(0.16))
                    }
                }

                Text(novel.title)
                    .font(.subheadline)
                    .lineLimit(2)
                    .foregroundStyle(canvas.textPrimary)
                    .padding(.top, 7)

                // "5 unread" — S138: counts live under the cover, not on it.
                HStack(spacing: 0) {
                    if settings.showUnreadBadge && unreadCount > 0 {
                        Text("\(min(unreadCount, 999)) unread").foregroundStyle(Color.accentColor)
                    } else if let name = sourceName {
                        Text(name)
                    }
                }
                .font(.footnote)
                .foregroundStyle(canvas.textSecondary)
                .lineLimit(1)
                .padding(.top, 2)
            }
        }
        .buttonStyle(.plain)
        .disabled(isSelecting)
        .contextMenu {
            if !isSelecting {
                Button {
                    onLongPress?()
                } label: {
                    Label("Select", systemImage: "checkmark.circle")
                }
                Menu {
                    ForEach(ReadingStatus.allCases) { status in
                        Button {
                            onReadingStatusChange?(status)
                            currentReadingStatus = status
                        } label: {
                            Label(status.label, systemImage: status.systemImage)
                            if currentReadingStatus == status {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                } label: {
                    Label("Reading Status", systemImage: "bookmark")
                }
                Divider()
                Button(role: .destructive) {
                    onRemoveFromLibrary?()
                } label: {
                    Label("Remove from Library", systemImage: "trash")
                }
            }
        }
        .task(id: novel.id) {
            sourceName = ExtensionManager.shared.installed
                .first(where: { $0.id == novel.sourceId })?.name
            let fetched = await Task.detached { try? NovelQueries.fetchOne(id: novel.id) }.value
            currentReadingStatus = fetched?.readingStatus ?? novel.readingStatus
        }

        if isSelecting {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { onSelect?() }
        }
        } // ZStack
        .overlay(alignment: .topLeading) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .fontWeight(.semibold)
                    .foregroundStyle(isSelected ? AppSettings.shared.accentForeground : .white)
                    .background(
                        Circle()
                            .fill(isSelected ? Color.accentColor : Color.black.opacity(0.35))
                            .padding(1)
                    )
                    .padding(6)
            }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: YomiTokens.Radius.cover)
                    .stroke(Color.accentColor, lineWidth: 2.5)
            }
        }
    }
}

#Preview {
    LibraryView()
}


// A deliberately bounded, opt-in repair pass. Only missing or expired bridge URLs
// are candidates; no chapter or source migration is performed.
private struct PanelPunkCoverRepairView: View {
    let titles: [Manga]
    @Environment(\.dismiss) private var dismiss
    @State private var running = false
    @State private var finished = false
    @State private var checked = 0
    @State private var repaired = 0
    @State private var total = 0
    @State private var job: Task<Void, Never>?
    var body: some View {
        VStack(spacing: 18) {
            Text("Repair Missing Covers").font(.title2.bold())
            Text("Checks titles with missing or expired cover addresses against their installed original source. Your chapters and reading progress stay unchanged.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            if running || finished {
                ProgressView(value: Double(checked), total: Double(max(total, 1)))
                Text("\(checked) of \(total) checked · \(repaired) repaired")
                if finished { Text("Unmatched titles were left unchanged.").foregroundStyle(.secondary) }
            }
            if running {
                Button("Stop", role: .cancel) { job?.cancel() }
            } else if !finished {
                Button("Start Repair") { job = Task { await repair() } }.buttonStyle(.borderedProminent)
            } else {
                Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .navigationTitle("Cover Repair")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { job?.cancel(); dismiss() } } }
        .onDisappear { job?.cancel() }
    }

    private func repair() async {
        running = true
        defer { running = false; finished = true }
        let candidates = titles.filter {
            $0.customCoverPath == nil && ($0.coverURL == nil || KeiyoushiCovers.isProxyURL($0.coverURL))
                && !$0.isLocal
        }
        total = candidates.count
        let sources = await MigrationTarget.available(excluding: nil)
        for title in candidates {
            if Task.isCancelled { break }
            if let target = sources.first(where: { $0.id == title.sourceId }),
               let match = await MassMigration.find(title.title, on: target, excludingPath: ""),
               match.path == title.path,
               let cover = match.coverURL, !KeiyoushiCovers.isProxyURL(cover),
               !Task.isCancelled {
                let id = title.id
                let old = title.coverURL
                let changed = await Task.detached {
                    (try? MangaQueries.repairCover(id: id, expected: old, replacement: cover)) ?? false
                }.value
                if changed { repaired += 1 }
            }
            checked += 1
            try? await Task.sleep(for: .milliseconds(350))
        }
    }
}


// Shared collection taxonomy. Source metadata is read-only; no library migration required.
struct PanelPunkCollectionsView: View {
    let titles: [Manga]
    @Environment(\.yomiCanvas) private var canvas
    @State private var kind: Kind
    init(titles: [Manga], initialKind: Kind = .publisher) {
        self.titles = titles
        _kind = State(initialValue: initialKind)
    }
    @State private var filter = ""
    enum Kind: String, CaseIterable, Identifiable {
        case publisher = "Publishers", writer = "Writers", artist = "Artists", genre = "Genres"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .publisher: "building.2"
            case .writer: "pencil.line"
            case .artist: "paintbrush"
            case .genre: "tag"
            }
        }
    }
    static let publishers: [String] = ["Marvel", "DC Comics", "Image Comics", "Dark Horse Comics", "BOOM! Studios", "IDW Publishing", "Dynamite Entertainment", "Valiant", "Vertigo", "AfterShock Comics", "Oni Press", "Archie Comics", "Titan Comics", "AWA Studios", "Fantagraphics", "Top Cow", "Skybound", "Black Mask Studios", "Mad Cave Studios", "2000 AD", "Rebellion", "Humanoids", "Vault Comics", "Scout Comics", "Ahoy Comics", "DSTLRY", "Bad Idea", "Ablaze", "Zenescope", "Avatar Press", "Antarctic Press", "American Mythology", "Action Lab", "Aspen Comics", "Coffin Comics", "Drawn & Quarterly", "First Second", "Heavy Metal", "Kodansha", "VIZ Media", "Seven Seas", "Yen Press", "Scholastic", "Graphix", "Black Label", "WildStorm", "Milestone", "Icon Comics", "Epic Comics", "MAX", "Comico", "Eclipse Comics", "First Comics", "CrossGen", "Malibu Comics", "EC Comics", "Charlton Comics", "Gold Key", "Dell Comics", "Tundra", "Silver Sprocket", "Magnetic Press", "Papercutz", "UDON Entertainment", "Titan Manga", "Europe Comics", "Flesk Publications", "Sumerian Comics", "Source Point Press", "TidalWave Productions", "Alterna Comics", "Red 5 Comics", "Storm King Comics"]
    static func publisher(_ tag: String) -> String? {
        let key = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let aliases = ["marvel comics": "Marvel", "dc": "DC Comics", "image": "Image Comics", "dark horse": "Dark Horse Comics", "boom": "BOOM! Studios", "boom studios": "BOOM! Studios", "boom!": "BOOM! Studios", "idw": "IDW Publishing", "dynamite": "Dynamite Entertainment", "valiant comics": "Valiant"]
        let additional = ["dc black label": "Black Label", "dc vertigo": "Vertigo", "marvel max": "MAX", "marvel entertainment": "Marvel", "marvel worldwide": "Marvel", "image comics inc.": "Image Comics", "dark horse comics llc": "Dark Horse Comics", "boom!": "BOOM! Studios", "vault": "Vault Comics", "scout": "Scout Comics", "mad cave": "Mad Cave Studios", "aftershock": "AfterShock Comics", "zenescope entertainment": "Zenescope", "awa": "AWA Studios", "artists writers & artisans": "AWA Studios", "d& q": "Drawn & Quarterly", "2000ad": "2000 AD", "wildstorm productions": "WildStorm", "skybound entertainment": "Skybound", "top cow productions": "Top Cow", "idw comics": "IDW Publishing"]
        return aliases[key] ?? additional[key] ?? publishers.first { $0.lowercased() == key }
    }
    static let genres: [String] = ["Action","Adventure","Anthology","Comedy","Crime","Drama","Fantasy","Historical","Horror","Mystery","Noir","Post-Apocalyptic","Romance","Science Fiction","Slice of Life","Superheroes","Supernatural","Thriller","War","Western","Biography","Nonfiction","Kids & Family","Sports"]
    private static let genreAliases: [String: [String]] = [
        "Action": ["action","martial arts","fighting"],
        "Adventure": ["adventure","quest"],
        "Anthology": ["anthology","short stories"],
        "Comedy": ["comedy","humor","humour","satire","parody"],
        "Crime": ["crime","detective","gangster","mafia"],
        "Drama": ["drama"],
        "Fantasy": ["fantasy","high fantasy","dark fantasy","sword and sorcery"],
        "Historical": ["historical","history","historical fiction"],
        "Horror": ["horror","zombie","zombies","slasher","body horror"],
        "Mystery": ["mystery","detective","whodunit"],
        "Noir": ["noir","neo noir","neo-noir"],
        "Post-Apocalyptic": ["post-apocalyptic","post apocalyptic","apocalyptic","dystopian","dystopia"],
        "Romance": ["romance","love story"],
        "Science Fiction": ["science fiction","sci-fi","sci fi","scifi","cyberpunk","space opera","science-fiction"],
        "Slice of Life": ["slice of life","slice-of-life"],
        "Superheroes": ["superhero","superheroes","super hero","super heroes","super-hero"],
        "Supernatural": ["supernatural","paranormal","ghosts","occult","vampires","werewolves"],
        "Thriller": ["thriller","suspense","psychological thriller"],
        "War": ["war","military"],
        "Western": ["western","westerns"],
        "Biography": ["biography","autobiography","memoir"],
        "Nonfiction": ["nonfiction","non-fiction","non fiction","educational","documentary"],
        "Kids & Family": ["kids","children","children's","family","all ages","all-ages"],
        "Sports": ["sports","sport"]
    ]
    static func genreLabels(_ tags: [String]) -> [String] {
        let keys = Set(tags.filter { publisher($0) == nil }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return genres.filter { name in
            keys.contains(name.lowercased()) || (genreAliases[name] ?? []).contains { keys.contains($0) }
        }
    }
    static func publisherLabels(_ tags: [String]) -> [String] {
        var result = Set(tags.compactMap(publisher))
        let parents = ["Vertigo": "DC Comics", "Black Label": "DC Comics", "WildStorm": "DC Comics", "Milestone": "DC Comics", "Top Cow": "Image Comics", "Skybound": "Image Comics", "Icon Comics": "Marvel", "Epic Comics": "Marvel", "MAX": "Marvel", "Graphix": "Scholastic"]
        for name in Array(result) { if let parent = parents[name] { result.insert(parent) } }
        return result.sorted()
    }
    static func names(_ value: String?) -> [String] {
        (value ?? "").components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !["unknown", "n/a", "-"].contains($0.lowercased()) }
    }
    func labels(_ manga: Manga) -> [String] {
        switch kind {
        case .publisher: PanelPunkMetron.publishers(manga)
        case .writer: Self.names(manga.author)
        case .artist: Self.names(manga.artist)
        case .genre: PanelPunkMetron.genres(manga)
        }
    }
    struct Collection: Identifiable {
        let name: String
        let titles: [Manga]
        var id: String { name.lowercased() }
    }
    var collections: [Collection] {
        var grouped: [String: [Manga]] = [:]
        var display: [String: String] = [:]
        for title in titles {
            var seen = Set<String>()
            for label in labels(title) {
                let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = name.lowercased()
                guard !key.isEmpty, seen.insert(key).inserted else { continue }
                display[key] = display[key] ?? name
                grouped[key, default: []].append(title)
            }
        }
        return grouped.map { Collection(name: display[$0.key] ?? $0.key, titles: $0.value) }
            .filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    var body: some View {
        VStack(spacing: 12) {
            Picker("Collection", selection: $kind) {
                ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal)
            ScrollView {
                let entries = collections
                if entries.isEmpty {
                    ContentUnavailableView("No collections yet", systemImage: kind.icon, description: Text("Collections appear when your library contains matching source metadata."))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                    ForEach(entries) { entry in
                        NavigationLink {
                            PanelPunkCollectionTitles(name: entry.name, titles: entry.titles)
                        } label: {
                            if kind == .publisher || kind == .genre {
                                PanelPunkCategoryCard(name: entry.name, publisher: kind == .publisher, count: entry.titles.count)
                            } else {
                                VStack(alignment: .leading, spacing: 8) {
                                    ZStack(alignment: .bottomLeading) {
                                        Rectangle().fill(canvas.surface1)
                                        if let cover = entry.titles.first(where: { $0.coverURL != nil }) {
                                            CoverImage(url: cover.coverURL).frame(width: 70, height: 105)
                                                .frame(maxWidth: .infinity, alignment: .trailing).opacity(0.65)
                                        }
                                        Image(systemName: kind.icon).font(.title2).padding(10)
                                    }.frame(height: 105).clipped()
                                    Text(entry.name).font(.headline).lineLimit(2)
                                    Text("\(entry.titles.count) titles").font(.caption).foregroundStyle(canvas.textSecondary)
                                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(canvas.surface1, in: RoundedRectangle(cornerRadius: 12))
                            }
                        }.buttonStyle(.plain)
                    }
                }.padding()
            }
        }
        .background(canvas.bg)
        .navigationTitle("Collections")
        .searchable(text: $filter, prompt: "Find a collection")
    }
}

private struct PanelPunkFavoritesPage: View {
    @State private var titles: [Manga] = []

    var body: some View {
        PanelPunkCollectionTitles(name: "My Favorites", titles: titles)
            .task {
                let observation = ValueObservation.tracking { db in
                    try MangaQueries.favorites(in: db)
                }
                do {
                    for try await comics in observation.values(in: appDatabase, scheduling: .immediate) {
                        titles = comics.filter(SafeMode.filter.allows)
                    }
                } catch {
                    if !Task.isCancelled { titles = [] }
                }
            }
    }
}

struct PanelPunkCollectionTitles: View {
    @AppStorage("panelPunkHiddenResume") private var hiddenReading = ""
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }
    private var controlBackground: Color { dark ? Color(red: 0.16, green: 0.15, blue: 0.17) : Color(red: 0.96, green: 0.95, blue: 0.95) }
    private var filterText: Color { dark ? .white : Color(red: 0.19, green: 0.12, blue: 0.14) }
    private var longList: Bool { ["Publishers", "Writers", "Artists", "Collections"].contains(name) }
    let name: String
    let titles: [Manga]
    var collections: [String: Set<String>] = [:]
    var external: [PanelPunkExternalComic]? = nil
    var extraFilters: AnyView? = nil
    var resultsHeader: AnyView? = nil
    var resultsFooter: AnyView? = nil
    var directoryResults: AnyView? = nil
    init(name: String, titles: [Manga], collections: [String: Set<String>] = [:],
         external: [PanelPunkExternalComic]? = nil, extraFilters: AnyView? = nil,
         resultsHeader: AnyView? = nil, resultsFooter: AnyView? = nil,
         directoryResults: AnyView? = nil) {
        self.name = name
        self.titles = titles
        self.collections = collections
        self.external = external
        self.extraFilters = extraFilters
        self.resultsHeader = resultsHeader
        self.resultsFooter = resultsFooter
        self.directoryResults = directoryResults
        _sort = State(initialValue: external == nil ? (name == "Reading" ? "Last read" : "A–Z") : "As listed")
    }

    @State private var updatedCollections: [String: Set<String>]?
    @State private var collection = "All"
    @State private var collectionType = "All Collections"
    @State private var automatic: [String: Set<String>] = [:]
    private var activeCollections: [String: Set<String>] {
        let custom = updatedCollections ?? collections
        if collectionType == "My Collections" { return custom }
        if collectionType == "Automatic Collections" { return automatic }
        return custom.merging(automatic) { $0.union($1) }
    }
    private func generateCollections() -> [String: Set<String>] {
        var groups: [String: Set<String>] = [:]
        var distinct: [String: Set<String>] = [:]
        let known = ["X-Men", "Batman", "Superman", "Spider-Man", "Spawn", "30 Days of Night", "Hellboy", "Avengers", "Fantastic Four", "Teenage Mutant Ninja Turtles", "Black Hammer", "The Walking Dead", "Green Lantern", "Wonder Woman", "Daredevil", "Punisher", "Alien", "Predator", "Astro City", "Baltimore", "American Vampire", "American Jesus"]
        for manga in titles {
            let title = PanelPunkMetron.displayTitle(manga)
            let words = title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            var names = Set<String>()
            for phrase in known {
                let pattern = "(?i)(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: phrase) + "(?![a-z0-9])"
                if title.range(of: pattern, options: .regularExpression) != nil { names.insert(phrase) }
            }
            if title.localizedCaseInsensitiveContains("Detective Comics") { names.insert("Batman") }
            if title.localizedCaseInsensitiveContains("The Scorched") { names.insert("Spawn") }
            if names.isEmpty && words.count >= 2 {
                for length in 2...min(4, words.count) {
                    let prefix = words.prefix(length).joined(separator: " ")
                    if ["the", "of", "by", "and", "a", "an", "in", "to", "for", "with"].contains(words[length - 1]) { continue }
                    if !known.contains(where: { PanelPunkMetron.normalized($0) == PanelPunkMetron.normalized(prefix) }) { names.insert(prefix.capitalized) }
                }
            }
            for phrase in names {
                groups[phrase, default: []].insert(manga.id)
                distinct[phrase, default: []].insert(PanelPunkMetron.normalized(title))
            }
        }
        let eligible = groups.filter { (distinct[$0.key]?.count ?? 0) >= 3 }
        return eligible.filter { entry in
            if known.contains(entry.key) { return true }
            return !eligible.contains { other in
                other.key != entry.key &&
                entry.key.lowercased().hasPrefix(other.key.lowercased() + " ") &&
                entry.value.isSubset(of: other.value)
            }
        }
    }
    @State private var filterSearch = ""
    @State private var wide = false
    @State private var sort = "A–Z"
    @State private var reading = "All"
    @State private var publisher = "All"
    @State private var genre = "All"
    @State private var decade = "All"
    @State private var writer = "All"
    @State private var artist = "All"
    @State private var publication = "All"
    @State private var showFilters = false
    private func options(_ values: [String]) -> [String] { ["All"] + Array(Set(values)).sorted() }
    private func era(_ manga: Manga) -> String {
        guard let value = PanelPunkMetron.publicationYear(manga), let year = Int(value.prefix(4)) else { return "Unknown" }
        return "\(year / 10 * 10)s"
    }
    private var filtered: [Manga] {
        let items = titles.filter { manga in
            if name == "Reading" && PanelPunkReadingShelf.isHidden(manga, in: hiddenReading) { return false }
            if collection != "All" && !(activeCollections[collection]?.contains(manga.id) ?? false) { return false }
            if reading == "Unread" && (manga.lastReadAt != nil || manga.readingStatus == .completed || manga.readingStatus == .reading) { return false }
            if reading == "Reading" && manga.readingStatus != .reading && (manga.lastReadAt == nil || manga.readingStatus == .completed) { return false }
            if reading == "Completed" && manga.readingStatus != .completed { return false }
            if publisher != "All" && !PanelPunkMetron.publishers(manga).contains(publisher) { return false }
            if genre != "All" && !PanelPunkMetron.genres(manga).contains(genre) { return false }
            if decade != "All" && era(manga) != decade { return false }
            if writer != "All" && !PanelPunkCollectionsView.names(manga.author).contains(writer) { return false }
            if artist != "All" && !PanelPunkCollectionsView.names(manga.artist).contains(artist) { return false }
            if publication != "All" && Notation.status(manga.status.rawValue) != publication { return false }
            return true
        }
        return items.sorted { a, b in
            switch sort {
            case "Z–A": return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedDescending
            case "Newest": return (PanelPunkMetron.publicationYear(a) ?? "") > (PanelPunkMetron.publicationYear(b) ?? "")
            case "Oldest": return (PanelPunkMetron.publicationYear(a) ?? "9999") < (PanelPunkMetron.publicationYear(b) ?? "9999")
            case "Last read": return (a.lastReadAt ?? .distantPast) > (b.lastReadAt ?? .distantPast)
            default: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            }
        }
    }
    private var filteredExternal: [PanelPunkExternalComic] {
        let items = (external ?? []).filter { comic in
            (publisher == "All" || comic.publisher == publisher) &&
                (genre == "All" || comic.genres.contains(genre))
        }
        if sort == "As listed" { return items }
        return items.sorted { a, b in
            switch sort {
            case "Z–A": return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedDescending
            case "Newest":
                return (a.date ?? a.year.map { String($0) } ?? "") > (b.date ?? b.year.map { String($0) } ?? "")
            case "Oldest":
                return (a.date ?? a.year.map { String($0) } ?? "9999") < (b.date ?? b.year.map { String($0) } ?? "9999")
            default: return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
            }
        }
    }

    private func pills(_ title: String, _ values: [String], _ selection: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if title != primaryTitle { Text(title.uppercased()).font(.caption.bold()).foregroundStyle(filterText) }
            ForEach(values, id: \.self) { value in
                Button { selection.wrappedValue = value } label: {
                    Text(value).font(.caption).lineLimit(2).frame(maxWidth: .infinity).padding(7)
                        .foregroundStyle(selection.wrappedValue == value ? Color.white : filterText)
                        .background(selection.wrappedValue == value ? Color.red : controlBackground, in: Capsule())
                }.buttonStyle(.plain)
            }
        }
    }
    private func menu(_ title: String, _ values: [String], _ selection: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.bold())
            Picker(title, selection: selection) {
                ForEach(values, id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.menu).tint(filterText)
                .frame(maxWidth: .infinity, alignment: .leading).padding(5)
                .background(controlBackground, in: RoundedRectangle(cornerRadius: 8))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func primary(_ title: String, _ values: [String], _ selection: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            pills(title, values.filter { $0 == "All" || $0 == selection.wrappedValue || filterSearch.isEmpty || $0.localizedCaseInsensitiveContains(filterSearch) }, selection)
        }
    }
    private var primaryTitle: String {
        switch name {
        case "Publishers": return "Publisher"
        case "Genres": return "Genre"
        case "Writers": return "Writer"
        case "Artists": return "Artist"
        case "Decades": return "Decade"
        case "Collections": return "Collection"
        default: return ""
        }
    }
    @ViewBuilder private var primaryControls: some View {
                switch name {
                case "Publishers": primary("Publisher", options(titles.flatMap { PanelPunkMetron.publishers($0) }), $publisher)
                case "Genres": primary("Genre", options(titles.flatMap { PanelPunkMetron.genres($0) }), $genre)
                case "Writers": primary("Writer", options(titles.flatMap { PanelPunkCollectionsView.names($0.author) }), $writer)
                case "Artists": primary("Artist", options(titles.flatMap { PanelPunkCollectionsView.names($0.artist) }), $artist)
                case "Decades": pills("Decade", ["All"] + Array(Set(titles.map { era($0) }).subtracting(["Unknown"])).sorted(by: >) + (titles.contains { era($0) == "Unknown" } ? ["Unknown"] : []), $decade)
                case "Collections":
                    menu("Collection type", ["All Collections", "Automatic Collections", "My Collections"], $collectionType)
                    primary("Collection", options(Array(activeCollections.keys)), $collection)
                default: EmptyView()
                }

    }
    private var secondaryControls: some View {
        VStack(alignment: .leading, spacing: 10) {
                menu("Sort", external == nil ? ["A–Z", "Z–A", "Newest", "Oldest", "Last read"] : ["A–Z", "Z–A", "Newest", "Oldest", "As listed"], $sort)
                if let external {
                    let publishers = options(external.compactMap(\.publisher))
                    let genres = options(external.flatMap(\.genres))
                    if publishers.count > 1 { menu("Publisher", publishers, $publisher) }
                    if genres.count > 1 { menu("Genre", genres, $genre) }
                } else if name == "Collections" {
                    menu("Reading status", ["All", "Unread", "Reading", "Completed"], $reading)
                } else if name == "All Comics" || name == "My Favorites" {
                    pills("Reading status", ["All", "Unread", "Reading", "Completed"], $reading)
                }
                if ["Genres", "Writers", "Artists", "Decades", "Reading", "Completed", "Collections", "My Favorites", "All Comics"].contains(name) {
                    menu("Publisher", options(titles.flatMap { PanelPunkMetron.publishers($0) }), $publisher)
                }
                if ["Publishers", "Decades", "My Favorites", "All Comics", "Reading", "Completed"].contains(name) {
                    menu("Genre", options(titles.flatMap { PanelPunkMetron.genres($0) }), $genre)
                }
                Button("Reset filters") { sort = external == nil ? (name == "Reading" ? "Last read" : "A–Z") : "As listed"; reading = "All"; publisher = "All"; genre = "All"; decade = "All"; writer = "All"; artist = "All"; publication = "All"; collection = "All"; collectionType = "All Collections"; filterSearch = "" }.foregroundStyle(filterText)

        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var filters: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("FILTERS").font(.system(size: 15, weight: .black).italic()).tracking(1)
                .foregroundStyle(Color.white)
            if ["Publishers", "Genres", "Writers", "Artists", "Collections"].contains(name) {
                TextField("Search " + primaryTitle.lowercased(), text: $filterSearch)
                    .padding(9).background(controlBackground, in: RoundedRectangle(cornerRadius: 8))
            }
            if longList {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) { primaryControls }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: .infinity)
                Divider()
                ScrollView { secondaryControls }.frame(maxHeight: 190)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let extraFilters { extraFilters; Divider() }
                        if !primaryTitle.isEmpty { primaryControls; Divider() }
                        if directoryResults == nil { secondaryControls }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(filterText)
        .background {
            LinearGradient(colors: dark
                ? [Color(red: 0.36, green: 0.055, blue: 0.085), Color(red: 0.10, green: 0.065, blue: 0.08), Color(red: 0.065, green: 0.065, blue: 0.075)]
                : [Color(red: 0.68, green: 0.15, blue: 0.21), Color(red: 0.86, green: 0.76, blue: 0.77), Color(red: 0.84, green: 0.82, blue: 0.82)],
                startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea(edges: [.top, .bottom])
        }
    }
    private var headerName: String {
        switch name {
        case "Publishers": return publisher == "All" ? name : publisher
        case "Collections": return collection == "All" ? name : collection
        case "Genres": return genre == "All" ? name : genre
        case "Decades": return decade == "All" ? name : decade
        case "Writers": return writer == "All" ? name : writer
        case "Artists": return artist == "All" ? name : artist
        default: return name
        }
    }
    private var catalogHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            if (name == "Publishers" && publisher != "All") || (name == "Collections" && collection != "All") {
                PanelPunkLogoTitle(name: headerName, publisher: name == "Publishers", height: 72, variant: "wide") { Text(headerName).font(.system(size: 28, weight: .black).italic()) }
            } else { PanelPunkCaptionHeader(title: headerName, icon: "books.vertical", fontSize: 22) }
            if let description = PanelPunkBrowseCopy.description(name) {
                Text(description).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("\(external == nil ? filtered.count : filteredExternal.count) comics").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.top, 4)
    }
    private func grid(_ count: Int, width: CGFloat) -> some View {
        let posterWidth = max(1, (width - 32 - CGFloat(count - 1) * 12) / CGFloat(count))
        return ScrollView {
            if let directoryResults {
                directoryResults
            } else {
                catalogHeader
                if let resultsHeader { resultsHeader.padding(.horizontal) }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: count), spacing: 16) {
                if external != nil {
                    ForEach(filteredExternal) { comic in
                        PanelPunkDiscoveryPoster(comic: comic, width: posterWidth)
                    }
                }
                ForEach(filtered) { title in
                    NavigationLink { MangaDetailView(manga: title) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            CoverImage(url: PanelPunkArtwork.seriesCover(title) ?? title.coverURL).clipShape(RoundedRectangle(cornerRadius: 8))
                            Text(PanelPunkMetron.displayTitle(title)).font(.caption).lineLimit(2)
                        }
                    }.buttonStyle(.plain).modifier(PanelPunkComicMenu(manga: title,
                        hideShelfItem: name == "Reading" ? { PanelPunkReadingShelf.hide(title) } : nil,
                        hideShelfLabel: "Remove from Reading"))
                }
                }.padding(16)
                if let resultsFooter { resultsFooter.padding(.horizontal) }
            }
        }.frame(maxWidth: .infinity).background { PanelPunkCatalogDots() }
    }
    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 600 {
                HStack(spacing: 0) { grid(4, width: geo.size.width * 0.68 - 1).frame(width: geo.size.width * 0.68 - 1); Rectangle().fill(Color.red.opacity(0.8)).frame(width: 1); filters.frame(width: geo.size.width * 0.32) }.frame(width: geo.size.width, height: geo.size.height)
            } else {
                grid(3, width: geo.size.width)
            }
            Color.clear.frame(width: 0, height: 0).onAppear { wide = geo.size.width >= 600 }.onChange(of: geo.size.width) { _, value in wide = value >= 600 }
        }.navigationTitle(wide ? "" : name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(wide ? .hidden : .automatic, for: .navigationBar)
        .task { if name == "Collections" { automatic = generateCollections() } }
        .onReceive(NotificationCenter.default.publisher(for: .panelPunkLibraryChanged)) { _ in
            guard name == "Collections", let categories = try? CategoryQueries.fetchAll() else { return }
            var memberships: [String: Set<String>] = [:]
            for category in categories {
                if let ids = try? CategoryQueries.mangaIds(inCategory: category.id) {
                    memberships[category.name, default: []].formUnion(ids)
                }
            }
            updatedCollections = memberships
            if collection != "All", activeCollections[collection] == nil { collection = "All" }
        }
        .onChange(of: collectionType) { _, _ in collection = "All" }
        .toolbar { if !wide { Button("Filters", systemImage: "line.3.horizontal.decrease.circle") { showFilters = true } } }
        .sheet(isPresented: $showFilters) { NavigationStack { filters.navigationTitle("Filters").toolbar { Button("Done") { showFilters = false } } } }
    }
}


struct PanelPunkCaptionHeader: View {
    let title: String
    let icon: String
    var fontSize: CGFloat = 13
    var body: some View {
        HStack(spacing: 6) {
            Text(title.uppercased()).font(.system(size: fontSize, weight: .black).italic()).tracking(0.4)
            Image(systemName: icon).font(.caption.weight(.semibold))
        }.foregroundStyle(Color.black).padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color(red: 0.98, green: 0.95, blue: 0.86))
            .overlay { Rectangle().strokeBorder(Color.black, lineWidth: 1.5) }
            .rotationEffect(.degrees(-2))
            .accessibilityAddTraits(.isHeader)
    }
}

struct PanelPunkCatalogDots: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Canvas { context, size in
            var dots = Path()
            for x in stride(from: CGFloat(3), to: size.width, by: 7) {
                for y in stride(from: CGFloat(3), to: size.height, by: 7) {
                    dots.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
                }
            }
            context.fill(dots, with: .color((scheme == .dark ? Color.white : Color.black).opacity(0.13)))
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct PanelPunkCategoryCard: View {
    let name: String
    let publisher: Bool
    var count: Int? = nil
    private var palette: Color {
        switch name.lowercased() {
        case "marvel": .red
        case "dc comics": .blue
        case "image comics": .black
        case "dark horse comics": .black
        case "boom! studios": .orange
        case "idw publishing": .indigo
        case "horror": .red
        case "science fiction", "sci-fi": .indigo
        case "fantasy": .purple
        case "crime", "mystery", "noir": .gray
        case "romance": .pink
        case "comedy", "kids & family": .orange
        case "western", "historical": .brown
        case "war", "post-apocalyptic": .green
        case "supernatural", "thriller": .purple
        case "sports", "adventure": .cyan
        case "drama", "biography": .indigo
        case "action", "superhero", "superheroes": .blue
        default: publisher ? .black : .teal
        }
    }
    private var symbol: String {
        if publisher { return "book.closed.fill" }
        switch name.lowercased() {
        case "horror": return "moon.stars.fill"
        case "science fiction", "sci-fi": return "sparkles"
        case "fantasy": return "wand.and.stars"
        case "crime", "mystery": return "magnifyingglass"
        case "action", "superhero", "superheroes": return "bolt.fill"
        case "adventure": return "map.fill"
        case "anthology": return "books.vertical.fill"
        case "drama": return "theatermasks.fill"
        case "historical": return "hourglass"
        case "noir": return "cloud.moon.fill"
        case "post-apocalyptic": return "flame.fill"
        case "slice of life": return "cup.and.saucer.fill"
        case "supernatural": return "eye.fill"
        case "thriller": return "exclamationmark.triangle.fill"
        case "war": return "shield.fill"
        case "western": return "sun.max.fill"
        case "biography": return "person.crop.rectangle.fill"
        case "nonfiction": return "book.fill"
        case "kids & family": return "star.fill"
        case "sports": return "sportscourt.fill"
        case "romance": return "heart.fill"
        case "comedy", "humor": return "face.smiling"
        default: return "books.vertical.fill"
        }
    }
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if publisher {
                Color.white
                VStack(spacing: 4) {
                    if let image = UIImage(named: "Publisher-" + name.lowercased().replacingOccurrences(of: " ", with: "-")) {
                        Image(uiImage: image).resizable().scaledToFit().padding(8)
                    } else {
                        Text(name.uppercased()).font(.system(size: 19, weight: .black, design: .default))
                            .foregroundStyle(palette).multilineTextAlignment(.center)
                            .minimumScaleFactor(0.55).lineLimit(3)
                    }
                    if let count { Text("\(count) titles").font(.caption2).foregroundStyle(.black.opacity(0.65)) }
                }.padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Rectangle().fill(palette.gradient)
                Canvas { context, size in
                    var rays = Path()
                    let center = CGPoint(x: size.width * 0.83, y: size.height * 0.20)
                    for angle in stride(from: 0.0, to: 360.0, by: 22.5) {
                        let a = angle * Double.pi / 180
                        rays.move(to: center)
                        rays.addLine(to: CGPoint(x: center.x + CGFloat(cos(a)) * 250, y: center.y + CGFloat(sin(a)) * 250))
                        rays.addLine(to: CGPoint(x: center.x + CGFloat(cos(a + 0.10)) * 250, y: center.y + CGFloat(sin(a + 0.10)) * 250))
                        rays.closeSubpath()
                    }
                    context.fill(rays, with: .color(.black.opacity(0.14)))
                }
                Image(systemName: symbol).font(.system(size: 48, weight: .black))
                    .rotationEffect(.degrees(-12)).foregroundStyle(.white.opacity(0.42))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8)
                LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .bottom, endPoint: .top)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.uppercased()).font(.system(size: 14, weight: .black)).lineLimit(1).minimumScaleFactor(0.65)
                    if let count { Text("\(count) titles").font(.caption2) }
                }.foregroundStyle(.white).padding(8)
            }
        }
        .frame(width: 128, height: publisher ? 112 : 84)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.gray.opacity(0.2), lineWidth: 0.5) }
    }
}

private struct PanelPunkInlineCollections: View {
    let titles: [Manga]
    @Environment(\.yomiCanvas) private var canvas
    private func groups(publisher: Bool) -> [(name: String, titles: [Manga])] {
        var groups: [String: [Manga]] = [:]
        var names: [String: String] = [:]
        for title in titles {
            var seen = Set<String>()
            let labels = publisher ? PanelPunkMetron.publishers(title) : PanelPunkMetron.genres(title)
            for label in labels {
                let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = name.lowercased()
                guard !key.isEmpty, seen.insert(key).inserted else { continue }
                names[key] = names[key] ?? name
                groups[key, default: []].append(title)
            }
        }
        return groups.map { (name: names[$0.key] ?? $0.key, titles: $0.value) }
            .sorted { $0.titles.count == $1.titles.count ? $0.name < $1.name : $0.titles.count > $1.titles.count }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            shelf("Publishers", publisher: true)
            shelf("Genres", publisher: false)
            NavigationLink {
                PanelPunkCollectionsView(titles: titles)
            } label: {
                Label("All Collections · Writers & Artists", systemImage: "square.grid.2x2")
                    .font(.subheadline.weight(.semibold))
            }.padding(.horizontal, YomiTokens.Layout.screenMargin)
        }.padding(.vertical, 12)
    }
    @ViewBuilder private func shelf(_ heading: String, publisher: Bool) -> some View {
        let entries = groups(publisher: publisher)
        if !entries.isEmpty {
            #if targetEnvironment(macCatalyst)
            let layout = AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            #else
            let layout = AnyLayout(HStackLayout(alignment: .center, spacing: 4))
            #endif
            layout {
                PanelPunkVerticalShelfLabel(title: heading, icon: publisher ? "books.vertical" : "square.grid.2x2", height: publisher ? 112 : 84)
                #if targetEnvironment(macCatalyst)
                .padding(.leading, YomiTokens.Layout.screenMargin)
                #endif
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(entries, id: \.name) { entry in
                            NavigationLink {
                                PanelPunkCollectionTitles(name: entry.name, titles: entry.titles)
                            } label: {
                                PanelPunkCategoryCard(name: entry.name, publisher: publisher, count: entry.titles.count)
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, YomiTokens.Layout.screenMargin)
                }
            }
        }
    }
}


// Decorative chrome only: never applied to the reader or comic pages.
struct PanelPunkPaperBackground: View {
    @Environment(\.yomiCanvas) private var canvas
    @Environment(\.colorScheme) private var scheme
    @AppStorage("panelPunkPaperTexture") private var texture = true
    var body: some View {
        ZStack {
            canvas.bg
            if texture {
                Canvas { context, size in
                    let w = size.width, h = size.height
                    let dark = scheme == .dark
                    let red = Color(red: 0.78, green: 0.23, blue: 0.28)
                    let blue = Color(red: 0.24, green: 0.43, blue: 0.65)
                    var top = Path()
                    top.move(to: .zero)
                    top.addLine(to: CGPoint(x: w, y: 0))
                    top.addLine(to: CGPoint(x: 0, y: h * 0.38))
                    top.closeSubpath()
                    context.fill(top, with: .color(red.opacity(dark ? 0.075 : 0.065)))
                    var bottom = Path()
                    bottom.move(to: CGPoint(x: w, y: h))
                    bottom.addLine(to: CGPoint(x: 0, y: h))
                    bottom.addLine(to: CGPoint(x: w, y: h * 0.56))
                    bottom.closeSubpath()
                    context.fill(bottom, with: .color(blue.opacity(dark ? 0.085 : 0.065)))
                    var dots = Path()
                    for y in stride(from: CGFloat(4), to: h, by: 10) {
                        for x in stride(from: CGFloat(4), to: w, by: 10) {
                            let topCorner = max(0, 1 - hypot((w-x)/max(w*0.55,1), y/max(h*0.48,1)))
                            let bottomCorner = max(0, 1 - hypot(x/max(w*0.55,1), (h-y)/max(h*0.48,1)))
                            let density = max(topCorner, bottomCorner)
                            if density > 0.02 {
                                let d = 0.7 + density * 3.1
                                dots.addEllipse(in: CGRect(x: x-d/2, y: y-d/2, width: d, height: d))
                            }
                        }
                    }
                    context.fill(dots, with: .color(canvas.textPrimary.opacity(dark ? 0.09 : 0.085)))
                    var lines = Path()
                    for offset in [CGFloat(0), 9] {
                        lines.move(to: CGPoint(x: 0, y: h*0.38+offset))
                        lines.addLine(to: CGPoint(x: w, y: offset))
                        lines.move(to: CGPoint(x: 0, y: h-offset))
                        lines.addLine(to: CGPoint(x: w, y: h*0.56-offset))
                    }
                    context.stroke(lines, with: .color(canvas.textPrimary.opacity(0.045)), lineWidth: 1)
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct PanelPunkCollage: View {
    let titles: [Manga]
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { geo in
            let w = max(90, geo.size.width / 4)
            ZStack {
                scheme == .dark ? Color.black : Color(red: 0.89, green: 0.86, blue: 0.86)
                VStack(spacing: 8) {
                    ForEach(0..<5, id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(0..<5, id: \.self) { col in
                                if !titles.isEmpty {
                                    CoverImage(url: titles[(row * 5 + col) % titles.count].coverURL)
                                        .frame(width: w, height: w * 1.5).clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 7))
                                }
                            }
                        }
                    }
                }.rotationEffect(.degrees(-12))
                    .opacity(scheme == .dark ? 0.42 : 0.27)
                LinearGradient(colors: [scheme == .dark ? .black.opacity(0.3) : .white.opacity(0.38), .clear, scheme == .dark ? .black.opacity(0.65) : .white.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }.frame(width: geo.size.width, height: geo.size.height).clipped()
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
private struct PanelPunkPoster: View {
    let manga: Manga
    let unread: Int
    var width: CGFloat = 135
    @State private var artworkRevision = 0
    var body: some View {
        CoverImage(url: PanelPunkArtwork.seriesCover(manga) ?? manga.coverURL)
            .id(artworkRevision)
            .frame(width: width, height: width * 1.5).clipped()
            .overlay(alignment: .bottomLeading) {
                Text(PanelPunkMetron.genres(manga).first ?? PanelPunkMetron.publishers(manga).first ?? "")
                    .font(.system(size: 10, weight: .semibold)).lineLimit(1)
                    .padding(5).frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.black.opacity(0.9), .clear], startPoint: .bottom, endPoint: .top))
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: manga.readingStatus == .completed ? "checkmark.circle.fill" : (manga.lastReadAt != nil || manga.readingStatus == .reading ? "circle.lefthalf.filled" : "book.circle"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(manga.readingStatus == .completed ? Color.white : (manga.lastReadAt != nil || manga.readingStatus == .reading ? Color.red : Color.white))
                    .frame(width: 25, height: 25)
                    .background(manga.readingStatus == .completed ? Color.red : Color.black, in: Circle())
                    .padding(5)
            }
            .foregroundStyle(.white).clipShape(RoundedRectangle(cornerRadius: 9))
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("PanelPunkArtworkRecovered"))) { _ in artworkRevision += 1 }
    }
}
private struct PanelPunkHeroItem: Identifiable {
    var local: Manga? = nil
    var external: PanelPunkExternalComic? = nil
    var id: String { local?.id ?? external?.id ?? "" }
    var title: String { local.map { PanelPunkMetron.displayTitle($0) } ?? external?.searchTitle ?? "" }
    var year: String? { if let local { return PanelPunkMetron.publicationYear(local) }; return external?.year.map { String($0) } }
    var coverURL: URL? { local?.coverURL ?? external?.cover }
    var heroCover: URL? { if let local { return PanelPunkArtwork.heroCover(local) ?? local.coverURL }; return external.flatMap { PanelPunkDiscovery.cachedArtwork($0) ?? $0.cover } }
    var metadata: String {
        if let local { return [PanelPunkMetron.heroMetadata(local), PanelPunkMetron.heroCredits(local)].filter { !$0.isEmpty }.joined(separator: " · ") }
        return [external?.publisher, external?.publicationLabel, external.flatMap { $0.issue }.map { "#" + $0 }].compactMap { $0 }.joined(separator: " · ")
    }
}
private struct PanelPunkSpotlight: View {
    let candidates: [PanelPunkHeroItem]
    let labels: [String: String]
    @Binding var index: Int
    @Binding var ambient: UIImage?
    @AppStorage("ppResumeBackground") private var resumeBackground = "Shelf Band"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift: [String: CGFloat] = [:]
    @State private var interacting = false
    @State private var titles: [PanelPunkHeroItem] = []
    @State private var ready = Set<String>()
    @State private var probe = 0
    @State private var completed = Set<String>()
    private let batchSize = 8
    private var batch: [PanelPunkHeroItem] { Array(candidates.dropFirst(probe).prefix(batchSize)) }
    private func finish(_ candidate: PanelPunkHeroItem, image: UIImage?) {
        guard batch.contains(where: { $0.id == candidate.id }), !completed.contains(candidate.id) else { return }
        completed.insert(candidate.id)
        if let image, titles.count < 10, artwork[candidate.id] == nil {
            artwork[candidate.id] = image
            ready.insert(candidate.id)
            titles.append(candidate)
            titles.sort { a, b in (candidates.firstIndex { $0.id == a.id } ?? Int.max) < (candidates.firstIndex { $0.id == b.id } ?? Int.max) }
        }
        if batch.allSatisfy({ completed.contains($0.id) }) && titles.count < 10 { probe += batchSize }
    }
    @State private var artwork: [String: UIImage] = [:]
    private func advance() {
        guard !titles.isEmpty else { return }
        index = (index + 1) % titles.count
    }
    @AppStorage("ppHeroSize") private var heroSize = 1
    @Environment(\.displayScale) private var heroDisplayScale
    private var heroDecodeSize: CGSize {
        let height = min(3000, max(1600, PanelPunkShelfSize.width(heroSize, base: 390) * heroDisplayScale * 2.5))
        return CGSize(width: height * 0.8, height: height)
    }
    private func spotlightDescription(_ item: PanelPunkHeroItem) -> String {
        guard let manga = item.local else { return item.external?.summary ?? "" }
        let summary = Notation.synopsisText(PanelPunkArtwork.summary(manga) ?? manga.summary ?? "")
        let normalized = summary.lowercased().replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let junk = ["na", "n/a", "none", "null", "unknown", "-", "no description", "no synopsis"]
        let cleanSummary = summary.components(separatedBy: .newlines).filter { line in
            let value = line.lowercased().replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespaces)
            return !value.hasPrefix("original:") && !value.hasPrefix("translated:") && !value.hasPrefix("original language:") && !value.hasPrefix("translated language:")
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSummary.isEmpty && !junk.contains(normalized) && !PanelPunkMetron.publishers(manga).contains(where: { $0.caseInsensitiveCompare(cleanSummary) == .orderedSame }) { return cleanSummary }
        var credits: [String] = []
        if let author = manga.author, !author.isEmpty { credits.append("Writer: " + author) }
        if let artist = manga.artist, !artist.isEmpty { credits.append("Artist: " + artist) }
        if manga.status != .unknown { credits.append(manga.status.rawValue.capitalized) }
        return credits.joined(separator: " · ")
    }
    @ViewBuilder private func heroInfo(_ manga: PanelPunkHeroItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { PanelPunkOutlineNumber(value: String(index % titles.count + 1), size: 48); Label(labels[manga.id] ?? "DAILY PICK", systemImage: "bolt.fill").font(.caption.bold()).foregroundStyle(.red) }.frame(height: 50, alignment: .leading)
            PanelPunkLogoTitle(name: manga.title, variant: "wide", comicID: manga.local?.id, year: manga.year) { Text(manga.title).font(.system(size: 36, weight: .black, design: .default)).lineLimit(3).minimumScaleFactor(0.6) }.frame(height: 90, alignment: .topLeading)
            Text(manga.metadata).font(.caption).lineLimit(1).frame(height: 16, alignment: .leading)
            Text(spotlightDescription(manga)).font(.caption).lineLimit(2).frame(height: 32, alignment: .topLeading)
            HStack {
                NavigationLink { 
                    if let local = manga.local { MangaDetailView(manga: local) }
                    else if let external = manga.external { PanelPunkExternalDetail(comic: external, showReadingSources: true) }
                } label: {
                    Label(labels[manga.id] == "RESUME" ? "Continue Comic" : "Comic Details", systemImage: "book").font(.subheadline.bold()).padding(.horizontal, 22).padding(.vertical, 10).background(Color.red, in: Capsule())
                }.buttonStyle(.plain)
                Button { withAnimation(.easeInOut(duration: 0.65)) { advance() } } label: {
                    Image(systemName: "arrow.right").padding(12).background(.white.opacity(0.2), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("Next featured comic")
            }
            HStack(spacing: 4) {
                ForEach(0..<min(titles.count, 10), id: \.self) { i in
                    Capsule().fill(i == index % 10 ? Color.red : Color.white.opacity(0.4)).frame(width: i == index % 10 ? 16 : 5, height: 4)
                }
            }.padding(.top, 8)
        }.padding(.horizontal, 24).padding(.top, 40).frame(maxWidth: 380, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in interacting = true }.onEnded { _ in interacting = false })
    }
    var body: some View {
        ZStack {
        if !titles.isEmpty {
            let manga = titles[index % titles.count]
            ZStack(alignment: .leading) {
                if resumeBackground != "Integrated" || ambient == nil {
                Color.black
                GeometryReader { geo in
                    let artWidth = geo.size.width * 0.63
                    ZStack {
                        ForEach(titles, id: \.id) { item in
                            if let image = artwork[item.id] {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: artWidth + geo.size.width * 0.08, height: geo.size.height)
                                    .offset(x: !reduceMotion ? -(drift[item.id] ?? 0) * geo.size.width * 0.04 : 0)
                                    .blur(radius: image.size.width * image.scale < 650 ? 1.5 : 0)
                                    .clipped()
                                    .opacity(item.id == manga.id ? 1 : 0)
                            }
                        }
                    }
                    .frame(width: artWidth, height: geo.size.height)
                    .clipped()
                    .overlay {
                        LinearGradient(stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black.opacity(0.82), location: 0.16),
                            .init(color: .black.opacity(0.38), location: 0.40),
                            .init(color: .clear, location: 0.72)
                        ], startPoint: .leading, endPoint: .trailing)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.65), value: index)
                }.clipped()
                LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .bottom, endPoint: .center)
                }
                heroInfo(manga)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: PanelPunkShelfSize.width(heroSize, base: 390)).foregroundStyle(.white)
                .overlay(alignment: .top) {
                    HStack(spacing: 18) {
                        HStack(spacing: 8) { Image("OnboardingIcon").resizable().scaledToFit().frame(width: 30, height: 30).clipShape(RoundedRectangle(cornerRadius: 5)); HStack(spacing: 0) { Text("PANEL").foregroundStyle(.white); Text("PUNK").foregroundStyle(.red) }.font(.system(size: 23, weight: .black, design: .default)) }
                        Spacer()
                        Button { appRouter.selectedTab = AppRouter.tabBrowse } label: { Image(systemName: "magnifyingglass").frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle()).environment(\.colorScheme, .dark).overlay(Circle().fill(Color.black.opacity(0.22)).allowsHitTesting(false)) }
                        Button { appRouter.selectedTab = AppRouter.tabUpdates } label: { Image(systemName: "arrow.clockwise").frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle()).environment(\.colorScheme, .dark).overlay(Circle().fill(Color.black.opacity(0.22)).allowsHitTesting(false)) }
                        Button { appRouter.selectedTab = AppRouter.tabMore } label: { Image(systemName: "gearshape").frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle()).environment(\.colorScheme, .dark).overlay(Circle().fill(Color.black.opacity(0.22)).allowsHitTesting(false)) }
                    }.font(.title3.weight(.semibold)).foregroundStyle(.white).buttonStyle(.plain).padding(16)
                        .frame(maxWidth: .infinity)
                        .background(alignment: .top) {
                            if resumeBackground != "Integrated" { Color.black.opacity(0.2) }
                        }
                }
                .clipped()
                .background {
                    if resumeBackground != "Integrated" || ambient == nil {
                        Color.black.ignoresSafeArea(edges: .top)
                    }
                }
                .task(id: manga.id) { ambient = artwork[manga.id] }
                .task(id: "\(index)-\(reduceMotion)-\(interacting)") {
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { drift[manga.id] = 0 }
                    if !reduceMotion && !interacting {
                        withAnimation(.linear(duration: 5)) { drift[manga.id] = 1 }
                    }
                }
                .task(id: titles.map(\.id)) {
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        guard !Task.isCancelled, !titles.isEmpty else { return }
                        
                        if !interacting { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.45)) { advance() } }
                    }
                }
        } else {
            Color.black.frame(height: PanelPunkShelfSize.width(heroSize, base: 390))
                .overlay { ProgressView().tint(.white) }
        }
        }
        .overlay(alignment: .topLeading) {
            if probe < candidates.count && titles.count < 10 {
                ZStack {
                    ForEach(batch, id: \.id) { candidate in
                        KFImage(candidate.heroCover)
                            .setProcessor(DownsamplingImageProcessor(size: heroDecodeSize))
                            .scaleFactor(1)
                            .backgroundDecode()
                            .loadDiskFileSynchronously(false)
                            .diskCacheExpiration(.days(120))
                            .retry(maxCount: 1, interval: .seconds(2))
                            .cancelOnDisappear(true)
                            .keiyoushiCoverFallback(candidate.coverURL)
                            .onSuccess { result in finish(candidate, image: result.image) }
                            .onFailure { _ in finish(candidate, image: nil) }
                            .resizable()
                            .frame(width: 2, height: 2)
                            .id(candidate.id)
                    }
                }
                .opacity(0.01)
                .allowsHitTesting(false)
                .task(id: probe) {
                    let start = probe
                    do { try await Task.sleep(for: .seconds(12)) } catch { return }
                    guard !Task.isCancelled, probe == start, titles.count < 10 else { return }
                    probe += batchSize
                }
            }
        }
        .onChange(of: candidates.map(\.id)) { _, _ in
            index = 0
            titles = []
            ready = []
            artwork = [:]
            ambient = nil
            completed = []
            probe = 0
        }
    }
}
private struct PanelPunkHomePoster: View {
    let manga: Manga
    let unread: Int
    let width: CGFloat
    var singleLineTitle = false
    var hide: (() -> Void)? = nil

    var body: some View {
        NavigationLink { MangaDetailView(manga: manga) } label: {
            VStack(alignment: .leading, spacing: 5) {
                PanelPunkPoster(manga: manga, unread: unread, width: width)
                PanelPunkPosterCaption(title: manga.title, singleLine: singleLineTitle)
            }.frame(width: width, alignment: .leading)
        }.buttonStyle(.plain).modifier(PanelPunkComicMenu(manga: manga, hideShelfItem: hide))
    }
}

private struct PanelPunkHomeHubs: View {
    @AppStorage("panelPunkHiddenResume") private var hiddenReading = ""
    @State private var recentReading: [Manga] = []
    let row: String
    let size: Int
    let titles: [Manga]
    let favorites: [Manga]
    let collections: [String: Set<String>]
    @AppStorage(PanelPunkHomeLayout.key) private var homeLayout = PanelPunkHomeLayout()
    @AppStorage("ppPublisherLogoSize") private var publisherLogoSize = 1
    @AppStorage("ppPullboxReleasesEnabled") private var pullboxEnabled = false
    @State private var upcomingCovers: [URL] = []
    @State private var myUpcomingCovers: [URL] = []
    private var posterWidth: CGFloat { PanelPunkShelfSize.width(size, base: 135) }
    private var watchlist: [Manga] { titles.filter { $0.readingStatus == .planToRead } }
    @AppStorage("ppDailyPickKeys") private var dailyKeys = ""
    @AppStorage("ppDailyPickDay") private var dailyDay = ""
    private var today: String { Calendar.current.startOfDay(for: Date()).description }
    private func pickKey(_ manga: Manga) -> String { PanelPunkMetron.key(manga) }
    private var shuffled: [Manga] {
        var byKey: [String: Manga] = [:]
        for manga in titles { byKey[pickKey(manga)] = manga }
        return dailyKeys.split(separator: ",").compactMap { byKey[String($0)] }
    }
    private func shufflePicks(force: Bool = false) {
        guard !titles.isEmpty else { return }
        if force || dailyDay != today || dailyKeys.isEmpty {
            var seen = Set<String>()
            let picks = titles.filter { PanelPunkArtwork.seriesCover($0) != nil || $0.coverURL != nil }.shuffled().filter { seen.insert(pickKey($0)).inserted }
            dailyKeys = picks.prefix(20).map { pickKey($0) }.joined(separator: ",")
            dailyDay = today
        }
    }
    var body: some View {
        switch row {
        case "Daily Picks":
            PanelPunkShelf {
                Button { shufflePicks(force: true) } label: {
                    PanelPunkVerticalShelfLabel(title: row, icon: "shuffle", height: posterWidth * 1.5)
                }.buttonStyle(.plain).accessibilityLabel("Shuffle Daily Picks")
            } content: {
                posters(shuffled)
            }
            .onAppear { shufflePicks() }
            .onChange(of: titles.map(\.id)) { _, _ in shufflePicks() }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in shufflePicks() }
        case "Watchlist":
            if !watchlist.isEmpty {
                PanelPunkShelf {
                    PanelPunkVerticalShelfLabel(title: row, icon: "bookmark", height: posterWidth * 1.5)
                } content: { posters(watchlist) }
            }
        case "My Library":
            cardShelf(.library, icon: "books.vertical")
                .task(id: titles.map { $0.id + String($0.lastReadAt?.timeIntervalSince1970 ?? 0) }) { await refreshReading() }
                .onReceive(NotificationCenter.default.publisher(for: .panelPunkReadingSaved)) { _ in Task { await refreshReading() } }
        default:
            cardShelf(.discover, icon: "safari")
        }
    }

    private func refreshReading() async {
        let safe = SafeMode.filter
        let result = await Task.detached(priority: .userInitiated) {
            PanelPunkReadingShelf.recentComics(safe: safe)
        }.value
        if !Task.isCancelled { recentReading = result }
    }

    private func posters(_ comics: [Manga]) -> some View {
        LazyHStack(alignment: .top, spacing: 12) {
            ForEach(comics) { manga in PanelPunkHomePoster(manga: manga, unread: 0, width: posterWidth) }
        }
    }

    private func cardShelf(_ section: PanelPunkHomeSection, icon: String) -> some View {
        let cards = homeLayout[section].filter(\.visible)
        let height = cards.map { PanelPunkShelfSize.width(homeLayout.size($0, in: section, fallback: size), base: 130) + 26 }.max() ?? 0
        return PanelPunkShelf {
            PanelPunkVerticalShelfLabel(title: row, icon: icon, height: height)
        } content: {
            HStack(alignment: .top, spacing: 12) {
                ForEach(cards) { card in
                    let cardSize = homeLayout.size(card, in: section, fallback: size)
                    if section == .library { libraryCard(card.id, size: cardSize) }
                    else { discoverCard(card.id, size: cardSize) }
                }
            }
        }
        .task(id: "\(pullboxEnabled):\(section.rawValue):\(cards.map(\.id).joined(separator: "|")):\(section == .library ? titles.map(\.id).joined(separator: "|") : "")") {
            guard pullboxEnabled else { upcomingCovers = []; myUpcomingCovers = []; return }
            guard cards.contains(where: { $0.id == "Release Calendar" || $0.id == "My Upcoming Issues" }) else { return }
            do {
                let weeks = try await PanelPunkPullbox.upcoming()
                try Task.checkCancellation()
                let comics = PanelPunkDiscovery.unique(weeks.flatMap { PanelPunkPullbox.comics($0) })
                    .sorted {
                        if $0.date != $1.date { return ($0.date ?? "9999") < ($1.date ?? "9999") }
                        return PanelPunkPullbox.popularityOrder($0, $1)
                    }
                let dated = comics.filter { $0.date != nil }
                if section == .discover {
                    upcomingCovers = Array(dated.compactMap(\.cover).prefix(3))
                } else {
                    let matches = PanelPunkPullbox.libraryMatches(dated, library: titles)
                    myUpcomingCovers = Array(dated.filter { matches.contains($0.id) }.compactMap(\.cover).prefix(3))
                }
            } catch { /* Keep existing thumbnails if the feed is cooling down. */ }
        }
    }

    @ViewBuilder private func libraryCard(_ name: String, size: Int) -> some View {
        switch name {
        case "All Comics":
            hub(name, size: size, color: .red, items: titles)
        case "Reading":
            let resume = recentReading.filter { !PanelPunkReadingShelf.isHidden($0, in: hiddenReading) }
            let extra = titles.filter {
                ($0.readingStatus == .reading || $0.lastReadAt != nil) && $0.readingStatus != .completed
                    && !PanelPunkReadingShelf.isHidden($0, in: hiddenReading)
            }
            let items = resume + extra.filter { title in !resume.contains(where: { $0.id == title.id }) }
            NavigationLink { PanelPunkCollectionTitles(name: name, titles: items) } label: {
                tile(name, size: size, color: .blue, items: Array(resume.prefix(3)))
            }.buttonStyle(.plain)
        case "Completed":
            hub(name, size: size, color: .orange, items: titles.filter { $0.readingStatus == .completed })
        case "History":
            Button { appRouter.selectedTab = AppRouter.tabHistory } label: {
                tile(name, size: size, color: .purple, items: [])
            }.buttonStyle(.plain)
        case "New Issues":
            Button { appRouter.selectedTab = AppRouter.tabUpdates } label: {
                tile(name, size: size, color: .red, items: [])
            }.buttonStyle(.plain)
        case "My Upcoming Issues":
            NavigationLink { PanelPunkPullboxCalendar(initialMode: "My Library") } label: {
                tile(name, size: size, color: .red, items: [], icon: "calendar.badge.clock", covers: myUpcomingCovers)
            }.buttonStyle(.plain)
        case "Punk Roulette":
            NavigationLink { PanelPunkRoulette(titles: titles) } label: {
                PanelPunkHubCircle(name: name, size: size, color: .teal) { diameter in
                    HStack(spacing: 3) {
                        Image("OnboardingIcon").resizable().scaledToFit()
                            .frame(width: diameter * 0.43, height: diameter * 0.54)
                        Text("?").font(.system(size: diameter * 0.35, weight: .black))
                            .foregroundStyle(Color(red: 1, green: 0.92, blue: 0.76))
                    }
                }
            }.buttonStyle(.plain)
        default:
            NavigationLink { PanelPunkFavoritesPage() } label: {
                tile(name, size: size, color: Color(red: 0.43, green: 0.27, blue: 0.40), items: favorites, icon: "heart")
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder private func discoverCard(_ name: String, size: Int) -> some View {
        if name == "Sources" {
            Button { appRouter.selectedTab = AppRouter.tabBrowse } label: {
                tile(name, size: size, color: .blue, items: [])
            }.buttonStyle(.plain)
        } else if name == "Universes" {
            NavigationLink { PanelPunkVerseDirectory(title: "Universes", path: "universes") } label: {
                tile(name, size: size, color: .indigo, items: [], icon: "globe.americas")
            }.buttonStyle(.plain)
        } else if name == "Key Issues" {
            NavigationLink { PanelPunkVerseIssuesView(title: "Key Issues", keyOnly: true) } label: {
                tile(name, size: size, color: .orange, items: [], icon: "key")
            }.buttonStyle(.plain)
        } else if name == "Historical Comics" {
            NavigationLink { PanelPunkGCDBrowse() } label: {
                tile(name, size: size, color: .brown, items: [], icon: "books.vertical")
            }.buttonStyle(.plain)
        } else if name == "Creators" {
            NavigationLink {
                PanelPunkVerseDirectory(title: name, path: "creators")
            } label: {
                tile(name, size: size, color: .blue, items: [], icon: "person.crop.rectangle")
            }.buttonStyle(.plain)
        } else if name == "Release Calendar" {
            NavigationLink { PanelPunkPullboxCalendar() } label: {
                tile(name, size: size, color: .red, items: [], icon: "calendar", covers: upcomingCovers)
            }.buttonStyle(.plain)
        } else if name == PanelPunkEisners.title {
            NavigationLink { PanelPunkEisnersView() } label: {
                tile(name, size: size, color: .brown, items: [], icon: "trophy",
                     covers: Array(PanelPunkEisners.comics.compactMap(\.cover).prefix(3)))
            }.buttonStyle(.plain)
        } else if name == PanelPunkAdaptations.title {
            NavigationLink { PanelPunkAdaptationsView() } label: {
                tile(name, size: size, color: .indigo, items: [], icon: "film",
                     covers: Array(PanelPunkAdaptations.curated.compactMap(\.cover).prefix(3)))
            }.buttonStyle(.plain)
        } else if name == "Essentials" {
            let curated = PanelPunkDiscovery.essentials
            NavigationLink {
                PanelPunkEssentialsView()
            } label: {
                tile(name, size: size, color: .orange, items: [], icon: "star",
                     covers: Array(curated.compactMap(\.cover).prefix(3)))
            }.buttonStyle(.plain)
        } else if let directory = PanelPunkDiscovery.Directory(rawValue: name) {
            PanelPunkDirectoryTile(directory: directory, size: size)
        } else if name == "Collections" {
            NavigationLink { PanelPunkCollectionTitles(name: name, titles: titles, collections: collections) } label: {
                tile(name, size: size, color: .red, items: Array(titles.suffix(3)))
            }.buttonStyle(.plain)
        } else {
            let kind = PanelPunkCollectionsView.Kind(rawValue: name)
            let color: Color = switch kind {
            case .publisher: .orange
            case .writer: .blue
            case .artist: .teal
            case .genre: .purple
            case nil: .brown
            }
            hub(name, size: size, color: color, items: titles)
        }
    }

    private func hub(_ name: String, size: Int, color: Color, items: [Manga]) -> some View {
        NavigationLink(destination: PanelPunkCollectionTitles(name: name, titles: items)) {
            tile(name, size: size, color: color, items: Array(items.prefix(3)))
        }.buttonStyle(.plain)
    }

    private func tile(_ name: String, size: Int, color: Color, items: [Manga], icon: String = "books.vertical", covers: [URL] = []) -> some View {
        let artwork = covers.isEmpty ? items.compactMap { PanelPunkArtwork.seriesCover($0) ?? $0.coverURL } : covers
        return PanelPunkHubCircle(name: name, size: size, color: color) { diameter in
            if name == PanelPunkCollectionsView.Kind.publisher.rawValue {
                ZStack {
                    ForEach(Array(["marvel", "dc-comics", "image-comics"].enumerated()), id: \.offset) { entry in
                        ZStack {
                            Color.white
                            PanelPunkLogoTitle(name: ["Marvel", "DC Comics", "Image Comics"][entry.offset], publisher: true, height: 72, variant: "portrait") { Image("Publisher-" + entry.element).resizable().scaledToFit() }
                                .padding(2)
                        }
                        .frame(width: diameter * 0.38, height: diameter * 0.57)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .rotationEffect(.degrees(Double(entry.offset - 1) * 12))
                        .offset(x: CGFloat(entry.offset - 1) * diameter * 0.20)
                    }
                }
            } else {
                PanelPunkHubCollage(covers: artwork, icon: icon, diameter: diameter)
            }
        }
    }
}

private struct PanelPunkRoulette: View {
    let titles: [Manga]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("ppRouletteSound") private var sound = true
    @State private var spin = UUID()
    @State private var completedSpin: UUID?
    @State private var picked: Manga?
    @State private var lastPick: String?
    @State private var dealt = Set<String>()
    @State private var tiles: [Manga] = []
    @State private var winningTileIndex = 0
    @State private var wallStarted: Date?
    @State private var player: AVAudioPlayer?
    @State private var logoFlash = false
    @State private var metadata: PanelPunkExternalComic?
    @State private var issueCount: Int?
    @State private var readCount: Int?
    @State private var metadataTask: Task<Void, Never>?
    private let shuffleDuration: TimeInterval = 2.0

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 700 {
                HStack(spacing: 0) {
                    wall(size: CGSize(width: geo.size.width * 0.60, height: geo.size.height))
                    panel.frame(width: geo.size.width * 0.40)
                }
            } else {
                VStack(spacing: 0) {
                    wall(size: CGSize(width: geo.size.width, height: geo.size.height * 0.40))
                    panel
                }
            }
        }
        .background(Color(red: 0.07, green: 0.06, blue: 0.08).ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .navigationTitle("Punk Roulette").navigationBarTitleDisplayMode(.inline)
        .task(id: spin) { if completedSpin != spin { await deal(spin) } }
        .onDisappear {
            player?.stop()
            player = nil
            metadataTask?.cancel()
        }
    }

    private var panel: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image("PanelPunkWordmark").resizable().scaledToFit().frame(height: 38)
                    .brightness(logoFlash ? 0.45 : 0)
                    .shadow(color: .red.opacity(logoFlash ? 1 : 0), radius: 18)
                    .scaleEffect(logoFlash && !reduceMotion ? 1.07 : 1)
                Text("PUNK ROULETTE").font(.system(size: 20, weight: .black)).tracking(2)
                if let picked {
                    result(picked).transition(reduceMotion ? .identity : .scale(scale: 0.96).combined(with: .opacity))
                } else if completedSpin == spin {
                    Text("No unfinished comics available.").foregroundStyle(.secondary)
                } else {
                    ProgressView("Shuffling…").padding()
                }
            }.padding(20).frame(maxWidth: .infinity)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func wall(size: CGSize) -> some View {
        let moving = wallStarted != nil && picked == nil && !reduceMotion
        let width = max(1, size.width / 4.5)
        let pitch = width * 1.5 + 10
        let rows = Int(ceil((size.height + size.width * 0.2) / (2 * pitch))) + 1
        return ZStack {
            Color.black
            if !tiles.isEmpty {
                TimelineView(.animation(paused: !moving)) { timeline in
                    let progress = wallProgress(at: timeline.date, moving: moving)
                    ZStack {
                        ForEach(0..<7, id: \.self) { column in
                            wallColumn(column, progress: progress, width: width, pitch: pitch, rows: rows, size: size)
                        }
                    }.frame(width: size.width, height: size.height).rotationEffect(.degrees(-11))
                }
            }
        }.frame(width: size.width, height: size.height).clipped().accessibilityHidden(true)
    }

    private func wallColumn(_ column: Int, progress: CGFloat, width: CGFloat, pitch: CGFloat, rows: Int, size: CGSize) -> some View {
        let travel = (column.isMultiple(of: 2) ? -1 : 1) * (12 + column % 3)
        let cursor = CGFloat(travel) * progress + (column.isMultiple(of: 2) ? 0.5 : 0)
        let center = Int(floor(cursor))
        return ForEach((center - rows)...(center + rows), id: \.self) { row in
            let index = winningTileIndex + row - travel + (column - 3) * 5
            let entry = tiles[(index % tiles.count + tiles.count) % tiles.count]
            let selected = picked != nil && column == 3 && row == travel
            let muted = picked != nil && !selected
            CoverImage(url: PanelPunkArtwork.seriesCover(entry) ?? entry.coverURL)
                .frame(width: width, height: width * 1.5).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .saturation(muted ? 0 : 1).opacity(muted ? 0.56 : 1)
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red, lineWidth: selected ? 4 : 0) }
                .position(x: size.width / 2 + CGFloat(column - 3) * (width + 10),
                          y: size.height / 2 + (CGFloat(row) - cursor) * pitch)
        }
    }

    private func wallProgress(at date: Date, moving: Bool) -> CGFloat {
        guard moving, let wallStarted else { return 1 }
        let elapsed = CGFloat(min(1, max(0, date.timeIntervalSince(wallStarted) / shuffleDuration)))
        if elapsed <= 0.60 { return elapsed / 0.60 * 0.75 }
        let remaining = 1 - (elapsed - 0.60) / 0.40
        return 1 - 0.25 * remaining * remaining * remaining * remaining
    }

    private func result(_ manga: Manga) -> some View {
        let title = PanelPunkMetron.displayTitle(manga)
        let publisher = metadata?.publisher ?? PanelPunkMetron.publishers(manga).first
        let year = PanelPunkMetron.publicationYear(manga) ?? metadata?.year.map { String($0) }
        let genres = metadata?.genres.isEmpty == false ? metadata?.genres ?? [] : PanelPunkMetron.genres(manga)
        let credits = PanelPunkMetron.heroCredits(manga)
        return VStack(spacing: 12) {
            CoverImage(url: metadata?.cover ?? PanelPunkArtwork.seriesCover(manga) ?? manga.coverURL)
                .frame(width: 120, height: 180).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
            PanelPunkLogoTitle(name: title, height: 65, variant: "wide", comicID: manga.id, year: year) {
                Text(title).font(.title2.bold()).multilineTextAlignment(.center)
            }
            if let publisher {
                PanelPunkLogoTitle(name: publisher, publisher: true, height: 36, variant: "wide") {
                    Text(publisher).font(.subheadline.bold())
                }
            }
            if let year { Text(year).font(.subheadline).foregroundStyle(.secondary) }
            if !credits.isEmpty { Text(credits).font(.caption).foregroundStyle(.secondary) }
            if let extra = metadata?.credits, !extra.isEmpty, credits.isEmpty {
                Text(extra.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
            if !genres.isEmpty { Text(genres.joined(separator: " · ")).font(.caption) }
            if let count = issueCount ?? metadata?.issueCount {
                Text("\(count) issues").font(.subheadline)
            }
            if let readCount, let issueCount, issueCount > 0 {
                ProgressView(value: Double(readCount), total: Double(issueCount))
                    .tint(.red).accessibilityLabel("Reading progress")
                Text("\(readCount) of \(issueCount) issues read").font(.caption).foregroundStyle(.secondary)
            } else if let lastRead = manga.lastReadAt {
                Text(lastRead, style: .relative).font(.caption).foregroundStyle(.secondary)
            }
            Label(SourceStatus.sourceName(manga.sourceId), systemImage: "books.vertical").font(.caption)
            if let summary = metadata?.summary ?? PanelPunkArtwork.summary(manga) ?? manga.summary, !summary.isEmpty {
                PanelPunkSynopsis(summary).id(manga.id).multilineTextAlignment(.leading)
            }
            HStack {
                NavigationLink { MangaDetailView(manga: manga, readOnArrival: true) } label: { Label("Read", systemImage: "book") }.buttonStyle(.borderedProminent).tint(.red)
                NavigationLink { MangaDetailView(manga: manga) } label: { Text("Details") }.buttonStyle(.bordered)
            }
            Button {
                player?.stop()
                metadataTask?.cancel()
                picked = nil
                metadata = nil
                issueCount = nil
                readCount = nil
                wallStarted = nil
                logoFlash = false
                spin = UUID()
            } label: {
                Label("Try Again", systemImage: "shuffle").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).tint(.red)
        }
    }

    @MainActor private func deal(_ current: UUID) async {
        var seen = Set<String>()
        let candidates = titles.filter { $0.readingStatus != .completed && seen.insert(PanelPunkMetron.key($0)).inserted }
        let fresh = candidates.filter { !dealt.contains(PanelPunkMetron.key($0)) }
        let alternatives = candidates.filter { PanelPunkMetron.key($0) != lastPick }
        guard let winner = fresh.randomElement() ?? alternatives.randomElement() ?? candidates.first else {
            completedSpin = current; return
        }
        var entries = Array(candidates.filter { $0.id != winner.id }.shuffled().prefix(17))
        winningTileIndex = Int.random(in: 0...entries.count)
        entries.insert(winner, at: winningTileIndex)
        tiles = entries
        player?.stop(); player = nil
        if sound, let url = Bundle.main.url(forResource: "11 Punck", withExtension: "wav"),
           let audio = try? AVAudioPlayer(contentsOf: url) {
            audio.prepareToPlay(); player = audio
        }
        wallStarted = Date()
        player?.play()
        metadataTask = Task { await preload(winner, spin: current) }
        try? await Task.sleep(for: .seconds(shuffleDuration))
        guard !Task.isCancelled, spin == current else { return }
        lastPick = PanelPunkMetron.key(winner); dealt.insert(PanelPunkMetron.key(winner))
        completedSpin = current
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { picked = winner; logoFlash = true }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, spin == current else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { logoFlash = false }
    }
    private func preload(_ winner: Manga, spin current: UUID) async {
        let id = winner.id
        let chapters = await Task.detached {
            MangaDetailView.readingList((try? ChapterQueries.fetchAll(mangaId: id)) ?? [], mangaId: id)
        }.value
        guard !Task.isCancelled, current == spin else { return }
        issueCount = chapters.isEmpty ? nil : chapters.count
        readCount = chapters.filter(\.isRead).count

        async let artwork: Void = preloadArtwork(winner)
        let name = ComicMigrationMatch(winner.title)
        if let comic = try? await PanelPunkDiscovery.searchSeries(name.title, year: name.year.flatMap(Int.init)),
           let detail = try? await PanelPunkDiscovery.detail(comic), !Task.isCancelled, current == spin {
            metadata = detail
        }
        await artwork
    }

    private func preloadArtwork(_ winner: Manga) async {
        if let url = PanelPunkArtwork.seriesCover(winner) ?? winner.coverURL {
            _ = try? await KingfisherManager.shared.retrieveImage(with: url)
        }
        guard !Task.isCancelled else { return }
        if UserDefaults.standard.object(forKey: "ppPublisherLogos") as? Bool ?? true,
           let publisher = PanelPunkMetron.publishers(winner).first {
            _ = await PanelPunkLogoComics.logo(publisher, variant: "wide")
        }
    }

}

// Shared home hub typography: titles wrap, rather than scaling each card to a different font size.
struct PanelPunkHubTitle: View {
    let name: String
    var body: some View {
        Text(name).font(.system(size: 13, weight: .bold)).lineLimit(2)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(name)
    }
}


// Shared sizing and shape for Discover and My Library shortcuts.
struct PanelPunkHubCircle<Artwork: View>: View {
    let name: String
    let size: Int
    let color: Color
    @Environment(\.yomiCanvas) private var canvas
    @ViewBuilder let artwork: (CGFloat) -> Artwork

    var body: some View {
        let diameter = PanelPunkShelfSize.width(size, base: 130)
        VStack(spacing: 6) {
            ZStack {
                Circle().fill(LinearGradient(colors: [color, color.opacity(0.85), color.opacity(0.65)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                artwork(diameter)
                    .frame(width: diameter, height: diameter)
                    .clipShape(Circle())
            }
            .frame(width: diameter, height: diameter)
            #if targetEnvironment(macCatalyst)
            .modifier(MacShelfCircle())
            #else
            .overlay { Circle().strokeBorder(Color.red, lineWidth: 3) }
            #endif
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(canvas.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: 17)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
        }
        .frame(width: diameter + 8)
        .contentShape(Rectangle())
        .accessibilityLabel(name)
    }
}

struct PanelPunkHubCollage: View {
    let covers: [URL]
    let icon: String
    let diameter: CGFloat

    var body: some View {
        ZStack {
            if covers.isEmpty {
                Image(systemName: icon)
                    .font(.system(size: diameter * 0.34, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            } else {
                let shown = Array(covers.prefix(3))
                ForEach(Array(shown.enumerated()), id: \.offset) { entry in
                    let position = Double(entry.offset) - Double(shown.count - 1) / 2
                    CoverImage(url: entry.element)
                        .frame(width: diameter * 0.42, height: diameter * 0.63)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .rotationEffect(.degrees(position * 13))
                        .offset(x: CGFloat(position) * diameter * 0.20)
                        .shadow(color: .black.opacity(0.25), radius: 3, x: 0, y: 2)
                }
            }
        }
    }
}
