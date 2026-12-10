import SwiftUI
import PhotosUI
import Kingfisher

struct MangaDetailView: View {

    // MARK: - State

    @State private var manga: Manga
    @State private var chapters: [Chapter] = []
    @State private var bridge: JSBridge? = nil
    @State private var isLoadingChapters = false
    /// Set only by the Suwayomi path, which — unlike the JS-plugin path — has a real `throw` to
    /// surface instead of a silent empty list.
    @State private var chapterLoadError: String? = nil

    /// A plugin-backed manga needs its `JSBridge` to fetch pages; a Suwayomi one has no plugin at
    /// all and resolves pages over REST instead, so `bridge != nil` alone must not gate the reader
    /// (Known Issue #131).
    private var canOpenReader: Bool {
        bridge != nil || SuwayomiService.isSuwayomiSourceId(manga.sourceId)
            || KeiyoushiMapping.isKeiyoushiSourceId(manga.sourceId) || manga.isLocal
    }
    @State private var showCFBypass = false
    /// Site to open in `CFBypassView` when a Keiyoushi extension got a Cloudflare 403 (its cookies then reach
    /// the extension through the bridge's Cookie forwarding).
    @State private var keiyoushiCFURL: String? = nil
    /// A5 (S209): the hidden Cloudflare pass runs once per visit; while it runs the empty state says so.
    @State private var cloudflareAutoTried = false
    @State private var isPassingCloudflare = false
    /// The last plugin fetch returned no chapters (library titles still show their saved ones).
    @State private var lastFetchCameBackEmpty = false
    @State private var downloadManager = DownloadManager.shared

    // Feature 1 — Category assignment
    @State private var allCategories: [Category] = []
    @State private var assignedCategoryIds: Set<String> = []
    @State private var showCategorySheet = false

    // Feature 2 — Chapter pagination + filter
    @AppStorage("ppIssueSize") private var issueSize = 1
    @AppStorage(PanelPunkHomeLayout.key) private var homeLayout = PanelPunkHomeLayout()
    private var issueLayout = PanelPunkIssueLayoutPreference()
    @State private var issueRange: Int? = nil
    @State private var displayedChapterCount: Int = 50
    @State private var chaptersDescending: Bool = false
    @State private var chapterFilter: ChapterFilter = .all
    @State private var chapterSortOption: ChapterSortOption = .chapterNumber

    enum ChapterFilter: String, CaseIterable {
        case all        = "All"
        case unread     = "Unread"
        case downloaded = "Downloaded"
        case bookmarked = "Bookmarked"

        var emptyMessage: LocalizedStringKey {
            switch self {
            case .all:        "No chapters"
            case .unread:     "No unread chapters"
            case .downloaded: "No downloaded chapters"
            case .bookmarked: "No bookmarked chapters"
            }
        }
    }

    enum ChapterSortOption: String, CaseIterable {
        case chapterNumber = "Chapter Number"
        case name          = "Name"
    }

    // Feature 3 — Storage size
    @State private var storageSizeLabel: String? = nil
    @State private var toastMessage: String? = nil
    @State private var pullStatus: PullRefreshStatus? = nil

    // Feature 4 — Chapter selection
    @State private var isSelectingChapters = false
    @State private var selectedChapterIds: Set<String> = []
    /// The last bulk Mark read / unread, while its Undo bar shows (A13).
    @State private var readUndo: ReadUndo?
    /// "Mark all as read/unread" waits for this confirmation (A13): one tap used to change every chapter.
    @State private var confirmMarkAll: Bool?
    @State private var chapterForNav: Chapter? = nil

    // Feature 5 — Scanlator filter
    @State private var scanlatorFilter: String? = nil
    /// One translation per chapter (S124): sources like MangaFire/MangaDex list the same chapter once per
    /// scanlation group ("feels like clones"). On by default; the preferred group is remembered per title.
    @AppStorage("oneTranslationPerChapter") private var oneTranslationPerChapter = true
    @State private var preferredScanlator: String? = nil
    /// Groups hidden for this title (v28, Mihon's excluded scanlators) — gone from the list, counts, Continue, Updates.
    @State private var excludedScanlators: Set<String> = []
    @State private var chapterSearchText: String = ""

    // Feature 6 — Custom cover
    @State private var showCoverPicker = false
    @State private var selectedCoverItem: PhotosPickerItem? = nil

    // Feature 7 — Notes
    @State private var showNotesSheet = false
    @State private var notesText: String = ""

    // AniList score
    @State private var aniListScore: Int? = nil

    /// True once the header's buttons have scrolled away — the floating bar then gets a material
    /// background and the title, like Apple Music's album pages.
    @State private var scrolledPastHeader = false
    @State private var isAddingSource = false
    @State private var showMigratePicker = false
    @State private var recoveryOffered = false
    @State private var showRecovery = false
    /// E15: library titles that look like the one being added (Mihon's duplicate dialog).
    @State private var duplicates: [(manga: Manga, chapterCount: Int)] = []
    @State private var showDuplicateDialog = false
    @State private var duplicateToOpen: Manga? = nil
    @State private var showDuplicate = false

    @Environment(\.yomiCanvas) private var canvas
    @Environment(\.dismiss) private var dismiss

    private let readOnArrival: Bool
    @State private var didAutoRead = false
    init(manga: Manga, readOnArrival: Bool = false) {
        self.readOnArrival = readOnArrival
        _manga = State(initialValue: manga)
        let prefs = ChapterListPrefs.load(titleId: manga.id, defaultDescending: false)
        _chaptersDescending = State(initialValue: prefs.descending)
        _chapterFilter = State(initialValue: ChapterFilter(rawValue: prefs.filter) ?? .all)
        _chapterSortOption = State(initialValue: ChapterSortOption(rawValue: prefs.sort) ?? .chapterNumber)
    }

    private var chapterListPrefs: ChapterListPrefs {
        ChapterListPrefs(descending: chaptersDescending, filter: chapterFilter.rawValue, sort: chapterSortOption.rawValue)
    }

    // MARK: - Resume helpers

    private var resumeChapter: Chapter? { ResumeReading.mangaChapter(in: readingChapters) }

    private var hasStartedReading: Bool {
        readingChapters.contains { $0.isRead || $0.lastPageRead > 0 }
    }

    /// `chapters` without the hidden groups' versions.
    private var shownChapters: [Chapter] { Self.withoutExcluded(chapters, excluded: excludedScanlators) }

    /// True when some chapter number appears more than once (one entry per scanlation group).
    private var hasDuplicateTranslations: Bool {
        var seen = Set<Double>()
        return shownChapters.contains { ch in ch.chapterNumber.map { !seen.insert($0).inserted } ?? false }
    }

    /// The chapter list the reader, resume button, progress and the visible list all use: with
    /// one-translation-per-chapter on, each chapter number appears once, so Next/Prev never steps through
    /// clones. `chapters` itself stays complete (it's what gets persisted and marked read).
    private var readingChapters: [Chapter] {
        guard oneTranslationPerChapter, hasDuplicateTranslations else { return shownChapters }
        return Self.oneTranslationPerChapter(shownChapters, preferred: preferredScanlator)
    }

    /// Drops the chapters of hidden groups; a chapter without a group is always kept.
    nonisolated static func withoutExcluded(_ chapters: [Chapter], excluded: Set<String>) -> [Chapter] {
        guard !excluded.isEmpty else { return chapters }
        return chapters.filter { ch in ch.scanlator.map { !excluded.contains($0) } ?? true }
    }

    /// The list every screen reads a title from outside this view (Continue, History): hidden groups dropped, then
    /// one translation per chapter when that's on — the same rules as `readingChapters`.
    nonisolated static func readingList(_ chapters: [Chapter], mangaId: String) -> [Chapter] {
        let excluded = (try? ChapterQueries.excludedScanlators(mangaId: mangaId)) ?? []
        let shown = withoutExcluded(chapters, excluded: excluded)
        guard UserDefaults.standard.object(forKey: "oneTranslationPerChapter") as? Bool ?? true else { return shown }
        return oneTranslationPerChapter(shown, preferred: UserDefaults.standard.string(forKey: "preferredScanlator.\(mangaId)"))
    }

    /// Keeps one version per chapter number, in the list's existing (ascending) order. Choice per number:
    /// the preferred group's version, else one already read or started (so progress never disappears), else
    /// the group that covers the most chapters. Chapters without a number are all kept.
    nonisolated static func oneTranslationPerChapter(_ chapters: [Chapter], preferred: String?) -> [Chapter] {
        var coverage: [String: Int] = [:]
        for ch in chapters { coverage[ch.scanlator ?? "", default: 0] += 1 }
        func rank(_ ch: Chapter) -> (Int, Int, Int) {
            let group = ch.scanlator ?? ""
            return (preferred != nil && group == preferred ? 1 : 0,
                    ch.isRead || ch.lastPageRead > 0 ? 1 : 0,
                    coverage[group] ?? 0)
        }
        var best: [Double: Chapter] = [:]
        for ch in chapters {
            guard let n = ch.chapterNumber else { continue }
            if let current = best[n], rank(current) >= rank(ch) { continue }
            best[n] = ch
        }
        var emitted = Set<Double>()
        return chapters.compactMap { ch in
            guard let n = ch.chapterNumber else { return ch }
            guard !emitted.contains(n), let pick = best[n] else { return nil }
            emitted.insert(n)
            return pick
        }
    }

    private var preferredScanlatorKey: String { "preferredScanlator.\(manga.id)" }

    private var resumeButtonTitle: String {
        // "Continue" while chapters load, so the label doesn't flash "Start" → "Chapter 25".
        if chapters.isEmpty { return String(localized: "Continue") }
        guard hasStartedReading, let ch = resumeChapter else { return String(localized: "Start") }
        if let num = ch.chapterNumber { return Notation.chapter(num).replacingOccurrences(of: "Chapter", with: "Issue") }
        return String(localized: "Continue")
    }

    private var sourceName: String? {
        ExtensionManager.shared.installed.first(where: { $0.id == manga.sourceId })?.name
    }

    /// "Author · Ongoing · 142 chapters · 84%"
    private var metaLine: String {
        var parts: [String] = []
        if manga.status != .unknown { parts.append(Notation.status(manga.status.rawValue)) }
        if !readingChapters.isEmpty { parts.append(String(localized: "\(readingChapters.count) issues")) }
        if let score = aniListScore { parts.append("\(score)%") }
        return parts.joined(separator: " · ")
    }

    /// The rows on screen: sorted, filtered, scanlator-filtered and searched — before "Load more" paging. The
    /// selection toolbar's range/all/invert work on the same list.
    private var displayedChapters: [Chapter] {
        let sorted: [Chapter]
        switch chapterSortOption {
        case .chapterNumber:
            sorted = readingChapters.enumerated().sorted { lhs, rhs in
                let a = lhs.element.chapterNumber.flatMap { $0.isFinite ? $0 : nil }
                let b = rhs.element.chapterNumber.flatMap { $0.isFinite ? $0 : nil }
                if let a, let b, a != b { return chaptersDescending ? a > b : a < b }
                if (a == nil) != (b == nil) { return a != nil }
                let order = lhs.element.name.localizedStandardCompare(rhs.element.name)
                if order != .orderedSame { return chaptersDescending ? order == .orderedDescending : order == .orderedAscending }
                return lhs.offset < rhs.offset
            }.map(\.element)
        case .name:
            sorted = readingChapters.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                if order == .orderedSame { return $0.id < $1.id }
                return chaptersDescending ? order == .orderedDescending : order == .orderedAscending
            }
        }
        var result: [Chapter]
        switch chapterFilter {
        case .all:        result = sorted
        case .unread:     result = sorted.filter { !$0.isRead }
        case .downloaded: result = sorted.filter { $0.isDownloaded }
        case .bookmarked: result = sorted.filter { $0.isBookmarked }
        }
        // In one-per-chapter mode the chips pick the *preferred* group (applied in readingChapters);
        // only the classic mode filters the list down to a single group.
        if !(oneTranslationPerChapter && hasDuplicateTranslations), let s = scanlatorFilter {
            result = result.filter { $0.scanlator == s }
        }
        if !chapterSearchText.isEmpty {
            result = result.filter { $0.name.localizedStandardContains(chapterSearchText) }
        }
        return result
    }

    private var visibleChapterOrder: [String] {
        displayedChapters.prefix(displayedChapterCount).map(\.id)
    }

    /// Apple Music-style album backdrop: the cover blurred into a soft colour wash that fades into the
    /// canvas (S138, RESEARCH §26) — same as NovelDetailView.
    private var backdrop: some View {
        Group {
            if let customPath = manga.resolvedCustomCoverPath,
               let uiImage = UIImage(contentsOfFile: customPath) {
                Image(uiImage: uiImage).resizable().aspectRatio(contentMode: .fill)
            } else {
                KFImage(PanelPunkArtwork.seriesCover(manga) ?? manga.coverURL)
                    .coverSized()
                    .keiyoushiCoverFallback(manga.coverURL)
                    .placeholder { canvas.bg }
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
        }
        .blur(radius: 60)
        .saturation(1.4)
        .opacity(0.55)
        .mask(LinearGradient(colors: [.black, .black.opacity(0.6), .clear],
                             startPoint: .top, endPoint: .bottom))
    }

    // MARK: - Body

    @State private var showPanelPunkActions = false
    @State private var showTitleLogoEditor = false
    @State private var showArtworkInspector = false
    @State private var inspectedArtwork: URL?
    @State private var showAutoLogo = false
    @State private var showPanelPunkLinks = false
    @State private var confirmLibraryRemoval = false
    @State private var recommendations: [PanelPunkExternalComic] = []
    @State private var loadingRecommendations = true
    @State private var recommendationAttempt = 0

    private var visibleDetailRows: [PanelPunkLayoutItem] {
        homeLayout[.detail].filter(\.visible)
    }

    private var showsRecommendations: Bool {
        visibleDetailRows.contains { $0.id == PanelPunkDetailRow.related.rawValue }
    }

    private var recommendationKey: String {
        guard showsRecommendations else { return "" }
        return [manga.id, manga.author ?? "", manga.artist ?? "", String(recommendationAttempt)].joined(separator: "|")
    }

    var body: some View {
        List {
            headerSection
            sourceMissingSection
            ForEach(visibleDetailRows) { item in
                detailRow(item)
            }
            if PanelPunkGCD.installed {
                Section {
                    PanelPunkGCDLibraryLink(manga: manga)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .onScrollGeometryChange(for: Bool.self) { geo in
            geo.contentOffset.y + geo.contentInsets.top > 410
        } action: { _, past in
            withMotion(.easeInOut(duration: 0.2)) { scrolledPastHeader = past }
        }
        // The header's cover tint runs up under the status bar, like an Apple Music album page.
        .ignoresSafeArea(edges: isSelectingChapters ? [] : .top)
        .background(canvas.bg.ignoresSafeArea())
        .refreshable { await pullToRefresh() }
        .navigationTitle(isSelectingChapters
            ? (selectedChapterIds.isEmpty ? "Select" : "\(selectedChapterIds.count) selected")
            : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isSelectingChapters ? .visible : .hidden, for: .navigationBar)
        .navigationBarStaysHidden(!isSelectingChapters)   // #206: an active search on the screen below
        // Selecting: Cancel is the way out and the select bar replaces the tab bar (Tachimanga).
        .navigationBarBackButtonHidden(isSelectingChapters)
        .toolbar(isSelectingChapters ? .hidden : .automatic, for: .tabBar)
        .onChange(of: chapterListPrefs) { _, prefs in prefs.save(titleId: manga.id) }
        .toolbar {
            if isSelectingChapters {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { endSelection() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    let visibleOrder = visibleChapterOrder
                    let visibleIds = Set(visibleOrder)
                    // Tachimanga's selection toolbar: range, all, invert.
                    Button {
                        withMotion(.spring(duration: 0.15)) {
                            selectedChapterIds = ChapterSelection.range(selectedChapterIds, in: visibleOrder)
                        }
                    } label: { Image(systemName: "arrow.up.and.down") }
                    .accessibilityLabel("Select range")
                    .disabled(selectedChapterIds.count < 2)
                    Button {
                        withMotion(.spring(duration: 0.15)) {
                            selectedChapterIds = selectedChapterIds.count == visibleIds.count ? [] : visibleIds
                        }
                    } label: { Image(systemName: "checklist") }
                    .accessibilityLabel(selectedChapterIds.count == visibleIds.count ? "Deselect all" : "Select all")
                    Button {
                        withMotion(.spring(duration: 0.15)) {
                            selectedChapterIds = visibleIds.subtracting(selectedChapterIds)
                        }
                    } label: { Image(systemName: "circle.lefthalf.filled") }
                    .accessibilityLabel("Invert selection")
                }
            }
        }
        .overlay(alignment: .top) {
            if !isSelectingChapters {
                glassNavBar
            }
        }
        // After the floating bar, so its ⋯ menu (website, share) is covered too; Go Back is the way out.
        .safeModeCover(sourceId: manga.sourceId, genres: manga.genres)
        .safeAreaInset(edge: .bottom) {
            if isSelectingChapters {
                selectionActionBar
            }
        }
        .onAppear { Task { await refreshChapterStates() } }
        .onChange(of: downloadManager.completedDownloadCount) { _, _ in
            Task { await refreshChapterStates() }
        }
        .onChange(of: chapterForNav) { old, new in
            // User returned from reader — wait for DB writes to finish then refresh
            guard new == nil, old != nil else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                await refreshChapterStates()
            }
        }
        .navigationDestination(isPresented: $showMigratePicker) {
            MigrateSourcePickerView(oldManga: manga, onMigrated: { destination in
                duplicateToOpen = destination
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    showDuplicate = true
                }
            })
        }
        .navigationDestination(isPresented: $showDuplicate) {
            if let duplicateToOpen { MangaDetailView(manga: duplicateToOpen) }
        }
        .confirmationDialog("Remove from Library?", isPresented: $confirmLibraryRemoval, titleVisibility: .visible) {
            Button("Remove from Library", role: .destructive) { Task { await toggleLibrary() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your reading history will be kept.")
        }
        .confirmationDialog("Already in your library?", isPresented: $showDuplicateDialog, titleVisibility: .visible) {
            ForEach(duplicates, id: \.manga.id) { entry in
                Button("Open \(entry.manga.title)") {
                    duplicateToOpen = entry.manga
                    showDuplicate = true
                }
            }
            Button("Add Anyway") { Task { await toggleLibrary() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            // No count when none are saved yet (never opened here) — "0 chapters" read like a broken entry.
            Text(duplicates.map { entry in
                let source = SourceStatus.sourceName(entry.manga.sourceId)
                let count = entry.chapterCount
                return count == 0 ? "\(entry.manga.title) — \(source)"
                                  : String(localized: "\(entry.manga.title) — \(source) · \(count) chapters")
            }.joined(separator: "\n"))
        }
        .navigationDestination(item: $chapterForNav) { chapter in
            // A Suwayomi chapter has no bridge — the reader resolves its pages over REST instead,
            // so this must not be gated on a non-nil bridge (Known Issue #131).
            if canOpenReader {
                ChapterReaderView(
                    manga: manga,
                    bridge: bridge,
                    chapters: readingChapters,
                    chapterIndex: readingChapters.firstIndex(where: { $0.id == chapter.id }) ?? 0
                )
            }
        }
        .task { preferredScanlator = UserDefaults.standard.string(forKey: preferredScanlatorKey) }
        .task {
            let mangaId = manga.id
            excludedScanlators = await Task.detached { (try? ChapterQueries.excludedScanlators(mangaId: mangaId)) ?? [] }.value
        }
        .task {
            await adoptSavedState()
            await loadChaptersPassingCloudflare()
            if readOnArrival && !didAutoRead && canOpenReader, let chapter = resumeChapter {
                didAutoRead = true
                chapterForNav = chapter
            }
            if manga.inLibrary && !SourceStatus.isInstalled(manga) && !recoveryOffered && !Task.isCancelled {
                recoveryOffered = true
                showRecovery = true
            }
        }
        .alert("Source unavailable", isPresented: $showRecovery) {
            Button("Find Another Source") { showMigratePicker = true }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Search your installed sources for this comic. Nothing changes until you confirm a match.")
        }
        .task { await loadCategories() }
        .task { computeStorageSize() }
        .task { notesText = manga.notes ?? "" }
        .task { aniListScore = await AniListService.shared.fetchScore(title: manga.title, isManga: true) }
        .sheet(isPresented: $showCFBypass) {
            CFBypassView(initialURL: bridge?.cfBlockedURL ?? keiyoushiCFURL ?? "https://", cookieJar: bridge?.cookieJar) {
                bridge?.clearCFBlock()
                keiyoushiCFURL = nil
                Task { await loadChapters(force: true) }
            }
        }
        .sheet(isPresented: $showNotesSheet) {
            NotesEditorSheet(mangaTitle: manga.title, text: $notesText) {
                let id = manga.id
                let saved = notesText.isEmpty ? nil : notesText
                manga.notes = saved
                Task.detached { try? MangaQueries.updateNotes(mangaId: id, notes: saved) }
            }
        }
        .photosPicker(isPresented: $showCoverPicker, selection: $selectedCoverItem, matching: .images)
        .onChange(of: selectedCoverItem) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else { return }
                let coversDir = FileManager.default
                    .urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Covers")
                try? FileManager.default.createDirectory(at: coversDir, withIntermediateDirectories: true)
                let fileURL = coversDir.appendingPathComponent("\(manga.id).jpg")
                try? data.write(to: fileURL)
                manga.customCoverPath = "Covers/\(manga.id).jpg"
                let id = manga.id
                let path = manga.customCoverPath
                Task.detached { try? MangaQueries.updateCustomCover(mangaId: id, path: path) }
            }
        }
        .sheet(isPresented: $showCategorySheet) {
            NavigationStack {
                List {
                    ForEach(allCategories) { cat in
                        HStack {
                            Text(cat.name)
                            Spacer()
                            if assignedCategoryIds.contains(cat.id) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            Task { await toggleCategory(cat) }
                        }
                    }
                }
                .navigationTitle("Categories")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { showCategorySheet = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .yomiToast($toastMessage)
        .pullRefreshStatus($pullStatus)
        .overlay(alignment: .bottom) {
            if let readUndo, !isSelectingChapters { undoBar(readUndo) }
        }
        .confirmationDialog(confirmMarkAll == true ? "Mark every chapter as read?" : "Mark every chapter as unread?",
                            isPresented: Binding(get: { confirmMarkAll != nil }, set: { if !$0 { confirmMarkAll = nil } }),
                            titleVisibility: .visible) {
            if let read = confirmMarkAll {
                Button(read ? "Mark all as read" : "Mark all as unread") {
                    confirmMarkAll = nil
                    Task { await markAllChapters(read: read) }
                }
            }
            Button("Cancel", role: .cancel) { confirmMarkAll = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.downloadsRemovedNote)) { note in
            guard note.object as? String == manga.id else { return }
            Task { await refreshChapterStates() }
        }
        .yomiToast(Binding(
            get: { NetworkMonitor.shared.queuedNotice },
            set: { NetworkMonitor.shared.queuedNotice = $0 }
        ), isError: false)
        // A partially-failed download no longer marks itself "Downloaded" silently (#149) —
        // surface the failure here too, since this is where downloads are usually started.
        .onChange(of: DownloadManager.shared.failureMessage) { _, message in
            guard let message else { return }
            toastMessage = message
            DownloadManager.shared.failureMessage = nil
        }
    }

    // MARK: - Glass nav bar (floating chrome over the backdrop; material + title once the header scrolls away)

    private var glassNavBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .accessibilityLabel("Back")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.black.opacity(0.55), in: Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()
            if scrolledPastHeader {
                Text(PanelPunkMetron.displayTitle(manga))
                    .font(.headline)
                    .foregroundStyle(canvas.textPrimary)
                    .lineLimit(1)
                    .transition(.opacity)
            }
            Spacer()

            Button {
                Task { await heartTapped() }
            } label: {
                Image(systemName: manga.inLibrary ? "books.vertical.fill" : "plus")
                    .accessibilityLabel(manga.inLibrary ? Text("Remove from Library") : Text("Add to Library"))
                    .foregroundStyle(manga.inLibrary ? Color.accentColor : .white)
                    .frame(width: 44, height: 44)
                    .background(Color.black.opacity(0.55), in: Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(manga.inLibrary ? "Remove from library" : "Add to library")

            Button { showPanelPunkActions = true } label: {
                Image(systemName: "ellipsis").font(.headline).frame(width: 44, height: 44).foregroundStyle(.white).background(Color.black.opacity(0.55), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More")
            .popover(isPresented: $showPanelPunkActions) {
                VStack(alignment: .leading, spacing: 12) {
                if manga.inLibrary {
                    Picker(selection: Binding(
                        get: { manga.readingStatus },
                        set: { newStatus in Task { await updateReadingStatus(newStatus) } }
                    )) {
                        ForEach(ReadingStatus.allCases) { status in
                            Label(status.label, systemImage: status.systemImage).tag(status)
                        }
                    } label: {
                        Label("Reading status", systemImage: manga.readingStatus.systemImage)
                    }
                    .pickerStyle(.menu)
                }

                Button {
                    showPanelPunkActions = false
                    showCategorySheet = true
                } label: {
                    Label("Edit categories", systemImage: "tag")
                }
                .disabled(!manga.inLibrary)

                Button {
                    showPanelPunkActions = false
                    notesText = manga.notes ?? ""
                    showNotesSheet = true
                } label: {
                    Label(manga.notes?.isEmpty == false ? "Edit note" : "Add note", systemImage: "note.text")
                }

                Button {
                    showPanelPunkActions = false
                    showCoverPicker = true
                } label: {
                    Label("Change cover", systemImage: "photo")
                }

                if !manga.isLocal {
                    // Tachimanga parity (S149): migrate / copy one title from its own page.
                    Button {
                        showPanelPunkActions = false
                    showMigratePicker = true
                    } label: {
                        Label("Migrate", systemImage: "arrow.left.arrow.right")
                    }
                }

                Button {
                    showPanelPunkActions = false
                    withMotion(.spring(duration: 0.2)) {
                        isSelectingChapters = true
                        selectedChapterIds = []
                    }
                } label: {
                    Label("Select Issues", systemImage: "checkmark.circle")
                }
                .disabled(chapters.isEmpty)

                if !chapters.isEmpty {
                    Divider()
                    Button {
                        showPanelPunkActions = false
                    confirmMarkAll = true
                    } label: {
                        Label("Mark all as read", systemImage: "checkmark.circle.fill")
                    }
                    Button {
                        showPanelPunkActions = false
                    confirmMarkAll = false
                    } label: {
                        Label("Mark all as unread", systemImage: "circle")
                    }
                }
                Divider()
                Button { showPanelPunkActions = false; showAutoLogo = true } label: {
                    Label("Auto Extract Logo", systemImage: "wand.and.stars")
                }.disabled(PanelPunkArtwork.seriesCover(manga) == nil && manga.coverURL == nil)
                Button { showPanelPunkActions = false; showArtworkInspector = true } label: { Label("Inspect Artwork", systemImage: "photo") }
                Button { showPanelPunkActions = false; showTitleLogoEditor = true } label: {
                    Label("Edit Title Logo", systemImage: "text.viewfinder")
                }
                Divider()
                Button { showPanelPunkActions = false; showPanelPunkLinks = true } label: {
                    Label("Alternate Website Links", systemImage: "globe")
                }
                }.padding(20).frame(minWidth: 290).buttonStyle(.plain).foregroundStyle(.white).preferredColorScheme(.dark).presentationCompactAdaptation(.popover)
            }
            .fullScreenCover(isPresented: $showAutoLogo) {
                if let cover = PanelPunkArtwork.seriesCover(manga) ?? manga.coverURL {
                    NavigationStack {
                        PanelPunkLogoLab(coverURL: cover, title: PanelPunkMetron.displayTitle(manga), automatic: true) { image in
                            do {
                                let key = try PanelPunkLogoComics.importLogo(image)
                                PanelPunkLogoComics.overrides["comic:" + manga.id] = key
                                UserDefaults.standard.set(PanelPunkLogoComics.overrides, forKey: "ppLogoOverrides")
                                UserDefaults.standard.set(UserDefaults.standard.integer(forKey: "ppLogoRevision") + 1, forKey: "ppLogoRevision")
                                showAutoLogo = false
                            } catch { toastMessage = error.localizedDescription; showAutoLogo = false }
                        }
                    }
                }
            }
            .sheet(isPresented: $showArtworkInspector) {
                NavigationStack {
                    PanelPunkArtworkInspector(comic: PanelPunkExternalComic(id: "library:" + manga.id, title: PanelPunkMetron.displayTitle(manga), year: PanelPunkMetron.publicationYear(manga).flatMap(Int.init), cover: manga.coverURL), current: inspectedArtwork ?? PanelPunkArtwork.heroCover(manga) ?? manga.coverURL) { inspectedArtwork = $0 }
                }
            }
            .sheet(isPresented: $showTitleLogoEditor) {
                NavigationStack { PanelPunkLogoSettings(comicID: manga.id, comicTitle: PanelPunkMetron.displayTitle(manga), comicYear: PanelPunkMetron.publicationYear(manga), coverURL: PanelPunkArtwork.seriesCover(manga) ?? manga.coverURL) }
            }
            .sheet(isPresented: $showPanelPunkLinks) {
                NavigationStack { PanelPunkWebLinksView(storageKey: "panelpunk.webLinks." + manga.id) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background {
            if scrolledPastHeader {
                Rectangle().fill(.bar).ignoresSafeArea(edges: .top)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder private func detailRow(_ item: PanelPunkLayoutItem) -> some View {
        switch PanelPunkDetailRow(rawValue: item.id) {
        case .synopsis: synopsisSection
        case .notes: notesSection
        case .issues: chaptersSection
        case .related:
            PanelPunkRelatedShelf(comics: recommendations, size: homeLayout.size(item, in: .detail),
                                  loading: loadingRecommendations, retry: { recommendationAttempt += 1 })
            .task(id: recommendationKey) {
                guard showsRecommendations else { return }
                loadingRecommendations = true
                defer { if !Task.isCancelled { loadingRecommendations = false } }
                if let related = try? await PanelPunkDiscovery.recommended(manga, fresh: recommendationAttempt > 0, update: { results in
                    if !Task.isCancelled { recommendations = results }
                }), !Task.isCancelled {
                    recommendations = related
                }
            }
        case nil: EmptyView()
        }
    }

    @AppStorage("ppDetailCoverSize") private var detailCoverSize = 1
    @Environment(\.horizontalSizeClass) private var detailSizeClass

    private var coverWidth: CGFloat {
        PanelPunkShelfSize.width(detailCoverSize, base: detailSizeClass == .compact ? 100 : 120)
    }

    @ViewBuilder private var headerSection: some View {
        Section {
            PanelPunkDetailHero(title: PanelPunkMetron.displayTitle(manga),
                                preferred: inspectedArtwork ?? PanelPunkDiscovery.manualArtwork("library:" + manga.id) ?? PanelPunkArtwork.heroCover(manga) ?? manga.coverURL,
                                fallback: manga.coverURL, customPath: manga.resolvedCustomCoverPath,
                                coverWidth: coverWidth, comicID: manga.id, logoYear: PanelPunkMetron.publicationYear(manga)) {
                let metadata = PanelPunkMetron.heroMetadata(manga)
                if !metadata.isEmpty {
                    Text(metadata).font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                }
                let credits = PanelPunkMetron.heroCredits(manga)
                if !credits.isEmpty {
                    Text(credits).font(.footnote).foregroundStyle(.white.opacity(0.85))
                }
                Label(SourceStatus.sourceName(manga.sourceId), systemImage: "books.vertical")
                    .font(.footnote).foregroundStyle(.white.opacity(0.85))
                if !metaLine.isEmpty {
                    Text(metaLine).font(.footnote).foregroundStyle(.white.opacity(0.85))
                }
            } actions: {
                HStack(spacing: 12) {
                    Button {
                        if let ch = resumeChapter {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            chapterForNav = ch
                        }
                    } label: {
                        Label(resumeButtonTitle, systemImage: "book")
                            .font(.headline).padding(.horizontal, 24).padding(.vertical, 12)
                            .foregroundStyle(.white).background(Color.red, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(chapters.isEmpty || !canOpenReader)
                    if !manga.isLocal { downloadMenu }
                    PanelPunkFavoriteButton(manga: manga)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    /// The Download pill. JS-plugin titles download through their JSBridge; Keiyoushi/Suwayomi titles (no bridge)
    /// fetch pages from the on-device extension / the server (S142 — they used to get a disabled pill).
    @ViewBuilder private var downloadMenu: some View {
        let unread = readingChapters.filter { !$0.isDownloaded && !$0.isRead }
        let undownloaded = readingChapters.filter { !$0.isDownloaded }
        Menu {
            if DownloadManager.canDownload(manga, bridge: bridge) {
                let b = bridge
                if !unread.isEmpty {
                    Button("Next chapter") { enqueue(unread.prefix(1), bridge: b) }
                    if unread.count >= 5 {
                        Button("Next 5 unread") { enqueue(unread.prefix(5), bridge: b) }
                    }
                    if unread.count >= 10 {
                        Button("Next 10 unread") { enqueue(unread.prefix(10), bridge: b) }
                    }
                    Button("All unread (\(unread.count))") { enqueue(unread[...], bridge: b) }
                }
                Button("All chapters (\(undownloaded.count))") { enqueue(undownloaded[...], bridge: b) }
                if storageSizeLabel != nil {
                    Divider()
                    Text("\(storageSizeLabel ?? "") downloaded")
                }
            }
        } label: {
            Label("Download", systemImage: "arrow.down")
                .detailPillLabel()
        }
        .disabled(!DownloadManager.canDownload(manga, bridge: bridge) || undownloaded.isEmpty)
    }

    private func enqueue(_ targets: ArraySlice<Chapter>, bridge b: JSBridge?) {
        targets.forEach { DownloadManager.shared.enqueue($0, manga: manga, bridge: b) }
    }

    @ViewBuilder private var synopsisSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                if let rawSummary = PanelPunkArtwork.summary(manga) ?? manga.summary, !rawSummary.isEmpty {
                    PanelPunkCaptionHeader(title: "Synopsis", icon: "text.bubble")
                    PanelPunkSynopsis(rawSummary, previewLines: 6)
                }
                if !manga.genres.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(manga.genres, id: \.self) { genre in
                                Text(genre)
                                    .font(.footnote)
                                    .foregroundStyle(canvas.textSecondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(canvas.surface1, in: Capsule())
                            }
                        }
                        .padding(.horizontal, YomiTokens.Layout.screenMargin)
                    }
                    .padding(.horizontal, -YomiTokens.Layout.screenMargin)
                }
            }
            .padding(.top, 24)
            .listRowInsets(EdgeInsets(top: 0, leading: YomiTokens.Layout.screenMargin,
                                      bottom: 0, trailing: YomiTokens.Layout.screenMargin))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    /// Only shown once a note exists — adding one lives in the ⋯ menu (S138: less on screen).
    @ViewBuilder private var notesSection: some View {
        if let notes = manga.notes, !notes.isEmpty {
            Section {
                Button {
                    notesText = notes
                    showNotesSheet = true
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Note")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(canvas.textSecondary)
                        Text(notes)
                            .font(.subheadline)
                            .foregroundStyle(canvas.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(12)
                    .background(canvas.surface1, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .padding(.top, 16)
                .listRowInsets(EdgeInsets(top: 0, leading: YomiTokens.Layout.screenMargin,
                                          bottom: 0, trailing: YomiTokens.Layout.screenMargin))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// S147: a title whose source isn't on this iPhone (typically from a Mihon/Tachimanga import) keeps its saved
    /// chapters and progress; this card offers the extension when a repository has it, and Migrate otherwise.
    @ViewBuilder private var sourceMissingSection: some View {
        if !SourceStatus.isInstalled(manga) {
            let addable = SourceStatus.addableExtension(for: manga)
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Source not installed")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(canvas.textPrimary)
                        Text(addable != nil
                             ? "Add \(addable!.name) to read and update this title, or move it to another source."
                             : "\(SourceStatus.sourceName(manga.sourceId)) isn't in your repositories. Move this title to a source you have — your progress comes along.")
                            .font(.footnote)
                            .foregroundStyle(canvas.textSecondary)
                    }
                    HStack(spacing: 10) {
                        if let addable {
                            Button {
                                Task { await addMissingSource(addable) }
                            } label: {
                                if isAddingSource { ProgressView() } else { Text("Add \(addable.name)") }
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .tint(Color.accentColor)
                            .disabled(isAddingSource)
                        }
                        Button("Find on Another Source") { showMigratePicker = true }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .tint(addable == nil ? Color.accentColor : canvas.textPrimary)
                    }
                    .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(canvas.surface1, in: RoundedRectangle(cornerRadius: 12))
                .padding(.top, 16)
                .listRowInsets(EdgeInsets(top: 0, leading: YomiTokens.Layout.screenMargin,
                                          bottom: 0, trailing: YomiTokens.Layout.screenMargin))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    private func addMissingSource(_ ext: KeiyoushiExtension) async {
        isAddingSource = true
        defer { isAddingSource = false }
        let sourceId = KeiyoushiMapping.mihonSourceId(manga.sourceId)
        let langs = ext.sources.filter { $0.id == sourceId }.map(\.lang)
        do {
            try await KeiyoushiRepository.shared.install(ext, langs: langs.isEmpty ? nil : langs)
            await loadChapters(force: true)
        } catch {
            toastMessage = String(localized: "Couldn't add \(ext.name): \(error.localizedDescription)")
        }
    }

    @ViewBuilder private var chaptersSection: some View {
        Section {
            chaptersHeaderRow
            if isLoadingChapters && chapters.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .padding(.vertical, 4)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else if chapters.isEmpty {
                chaptersEmptyState
                    .listRowInsets(EdgeInsets(top: 4, leading: YomiTokens.Layout.screenMargin,
                                              bottom: 4, trailing: YomiTokens.Layout.screenMargin))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                scanlatorChipRow
                if chapters.count > 30 {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.subheadline)
                        TextField("Search chapters", text: $chapterSearchText)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if !chapterSearchText.isEmpty {
                            Button { chapterSearchText = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .accessibilityLabel("Clear search")
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(canvas.surface1, in: Capsule())
                    .listRowInsets(EdgeInsets(top: 4, leading: YomiTokens.Layout.screenMargin,
                                              bottom: 8, trailing: YomiTokens.Layout.screenMargin))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                let filtered = displayedChapters
                if issueLayout.value != .list && !isSelectingChapters && !filtered.isEmpty {
                    issueCarousel(filtered)
                } else {
                let shown = Array(filtered.prefix(displayedChapterCount))
                // "N chapters missing" between neighbours (A15 #32, Mihon) — only on the whole list: a filter or a
                // search leaves holes on purpose.
                let gaps = chapterFilter == .all && chapterSearchText.isEmpty
                    ? ChapterGaps.after(shown.map(\.chapterNumber)) : [:]
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, chapter in
                    chapterRow(chapter)
                    if let gap = gaps[i] { missingChaptersRow(gap) }
                }
                Group {
                    if filtered.count > displayedChapterCount {
                        Button("Show \(min(50, filtered.count - displayedChapterCount)) more") {
                            displayedChapterCount += 50
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    } else if filtered.isEmpty && !chapterSearchText.isEmpty {
                        Text("No chapters matching \"\(chapterSearchText)\"")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    } else if filtered.isEmpty && chapterFilter != .all {
                        Text(chapterFilter.emptyMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                }
            }
        }
    }

    private var issueLayoutMenu: some View {
        Menu {
            Picker("Issues layout", selection: issueLayout.selection) {
                ForEach(PanelPunkIssueLayout.allCases) { layout in
                    Label(layout.rawValue, systemImage: layout.icon).tag(layout)
                }
            }
        } label: {
            Image(systemName: issueLayout.value.icon)
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 42, minHeight: 36)
                .foregroundStyle(canvas.textPrimary)
                .background(canvas.surface1, in: Capsule())
        }
        .accessibilityLabel("Issues layout")
        .accessibilityValue(issueLayout.value.rawValue)
    }

    private func issueRangeLabel(_ items: [Chapter], start: Int) -> String {
        let end = min(start + 25, items.count) - 1
        if let first = items[start].chapterNumber, let last = items[end].chapterNumber,
           first.isFinite, last.isFinite {
            return "\(min(first, last).formatted(.number.precision(.fractionLength(0...2))))–\(max(first, last).formatted(.number.precision(.fractionLength(0...2))))"
        }
        return "\(start + 1)–\(end + 1)"
    }

    private func issueCarousel(_ items: [Chapter]) -> some View {
        let count = (items.count + 24) / 25
        let selected = min(max(0, issueRange ?? 0), count - 1)
        let subset = Array(items.dropFirst(selected * 25).prefix(25))
        return VStack(alignment: .leading, spacing: 12) {
            if count > 1 {
                HStack {
                    Menu {
                        ForEach(0..<count, id: \.self) { range in
                            Button(issueRangeLabel(items, start: range * 25)) { issueRange = range }
                        }
                    } label: {
                        Label("Issues " + issueRangeLabel(items, start: selected * 25), systemImage: "chevron.down")
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                    Button { issueRange = max(0, selected - 1) } label: { Image(systemName: "chevron.left") }
                        .disabled(selected == 0)
                    Button { issueRange = min(count - 1, selected + 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(selected == count - 1)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.accentColor)
            }
            Group {
                if issueLayout.value == .row {
                    let width = PanelPunkShelfSize.width(issueSize, base: 115)
                    ScrollViewReader { reader in
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(subset) { chapter in
                                    issueCoverCard(chapter, width: width).id(chapter.id)
                                }
                            }.padding(.vertical, 4)
                        }
                        .scrollIndicators(.visible)
                        .onChange(of: chaptersDescending) { _, _ in
                            if let first = subset.first { reader.scrollTo(first.id, anchor: .leading) }
                        }
                    }
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12, alignment: .top),
                                            count: [5, 4, 3, 2][min(max(issueSize, 0), 3)]),
                              alignment: .center, spacing: 16) {
                        ForEach(subset) { chapter in
                            issueCoverCard(chapter)
                        }
                    }.padding(.vertical, 4)
                }
            }
            .background { PanelPunkCatalogDots() }
            .id(selected)
        }
        .task(id: subset.map(\.id)) {
            await PanelPunkArtwork.prefetchVisible(manga, chapters: subset)
        }
        .onChange(of: chapterSearchText) { _, _ in issueRange = nil }
        .onChange(of: chapterFilter) { _, _ in issueRange = nil }
        .onChange(of: chaptersDescending) { _, _ in issueRange = nil }
        .listRowInsets(EdgeInsets(top: 4, leading: YomiTokens.Layout.screenMargin, bottom: 12, trailing: YomiTokens.Layout.screenMargin))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func issueCoverCard(_ chapter: Chapter, width: CGFloat? = nil) -> some View {
        return Button {
            if canOpenReader { chapterForNav = chapter }
        } label: {
            VStack(spacing: 6) {
                PanelPunkIssueCover(chapter: chapter, manga: manga, bridge: bridge, width: width)
                    .overlay(alignment: .topTrailing) {
                        if !chapter.isRead {
                            Circle().fill(Color.accentColor).frame(width: 9, height: 9).padding(7)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if chapter.progress > 0 && !chapter.isRead {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.black.opacity(0.65))
                                    Capsule().fill(Color.accentColor).frame(width: geo.size.width * CGFloat(min(1, max(0, chapter.progress))))
                                }
                            }.frame(height: 4).padding(5)
                        }
                    }
                if let number = chapter.chapterNumber, number.isFinite {
                    PanelPunkOutlineNumber(value: number.formatted(.number.precision(.fractionLength(0...2))), size: 25)
                } else {
                    Text(chapter.name).font(.caption).lineLimit(1)
                }
            }
            .frame(width: width)
            .frame(maxWidth: width == nil ? .infinity : width)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                let read = !chapter.isRead
                let id = chapter.id
                let mangaId = manga.id
                Task.detached { try? ChapterQueries.setRead(chapterId: id, mangaId: mangaId, isRead: read) }
                if let i = chapters.firstIndex(where: { $0.id == id }) { chapters[i].isRead = read }
            } label: { Label(chapter.isRead ? "Mark unread" : "Mark read", systemImage: "checkmark.circle") }
            Button { setBookmarked([chapter.id], !chapter.isBookmarked) } label: {
                Label(chapter.isBookmarked ? "Unbookmark" : "Bookmark", systemImage: "bookmark")
            }
            if !chapter.isDownloaded && DownloadManager.canDownload(manga, bridge: bridge) {
                Button { DownloadManager.shared.enqueue(chapter, manga: manga, bridge: bridge) } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
            }
        }
    }

    private func missingChaptersRow(_ count: Int) -> some View {
        HStack(spacing: 10) {
            Rectangle().fill(canvas.textSecondary.opacity(0.3)).frame(height: 1)
            Text("\(count) chapters missing")
                .font(.caption)
                .foregroundStyle(canvas.textSecondary)
                .fixedSize()
            Rectangle().fill(canvas.textSecondary.opacity(0.3)).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 2, leading: YomiTokens.Layout.screenMargin,
                                  bottom: 2, trailing: YomiTokens.Layout.screenMargin))
    }

    @ViewBuilder private var chaptersEmptyState: some View {
        if isPassingCloudflare {
            HStack(spacing: 10) {
                ProgressView()
                Text("Bypassing Cloudflare…")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } else if let chapterLoadError {
            VStack(alignment: .leading, spacing: 10) {
                Text(chapterLoadError)
                    .font(.subheadline).foregroundStyle(.secondary)
                if keiyoushiCFURL != nil {
                    Button {
                        showCFBypass = true
                    } label: {
                        Label("Bypass Cloudflare", systemImage: "shield.slash")
                    }
                    .buttonStyle(.bordered)
                }
            }
        } else if bridge == nil && !SuwayomiService.isSuwayomiSourceId(manga.sourceId)
                    && !KeiyoushiMapping.isKeiyoushiSourceId(manga.sourceId) && !manga.isLocal {
            Text("No source available for this manga.")
                .font(.subheadline).foregroundStyle(.secondary)
        } else if let cfURL = bridge?.cfBlockedURL, !cfURL.isEmpty {
            VStack(spacing: 10) {
                Label("Cloudflare blocked this source.", systemImage: "shield.slash")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button {
                    showCFBypass = true
                } label: {
                    Label("Bypass Cloudflare", systemImage: "shield.slash")
                        .font(.subheadline)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.vertical, 4)
        } else {
            Text("No chapters found.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    /// "Chapters   12 of 142 read" — a plain row, not a section header: a plain List pins headers, and
    /// with the cover tint running under the status bar the pinned title sat on top of the clock.
    @ViewBuilder private var chaptersHeaderRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            PanelPunkCaptionHeader(title: "Issues", icon: "book.closed")
            if !readingChapters.isEmpty {
                let readCount = readingChapters.filter { $0.isRead }.count
                Text(verbatim: readCount > 0 ? "\(readCount) of \(readingChapters.count) read" : "\(readingChapters.count)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(canvas.textSecondary)
            }
            Spacer()
            if !chapters.isEmpty && !isSelectingChapters {
                issueLayoutMenu
                Button {
                    chaptersDescending.toggle()
                    issueRange = nil
                } label: {
                    Image(systemName: chaptersDescending ? "arrow.down" : "arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 36, minHeight: 36)
                        .foregroundStyle(.white)
                        .background(Color.red, in: Capsule())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Issue order")
                .accessibilityValue(chaptersDescending ? "Newest first" : "Oldest first")
            }
            if !chapters.isEmpty {
                Menu {
                    Picker("Show", selection: Binding(
                        get: { chapterFilter },
                        set: { chapterFilter = $0; displayedChapterCount = 50 }
                    )) {
                        Label("All chapters", systemImage: "list.bullet").tag(ChapterFilter.all)
                        Label("Unread only", systemImage: "circle").tag(ChapterFilter.unread)
                        Label("Downloaded", systemImage: "arrow.down.circle").tag(ChapterFilter.downloaded)
                        Label("Bookmarked", systemImage: "bookmark").tag(ChapterFilter.bookmarked)
                    }
                    let groups = allScanlators
                    if groups.count > 1 {
                        Menu {
                            ForEach(groups, id: \.self) { group in
                                Toggle(group, isOn: Binding(
                                    get: { !excludedScanlators.contains(group) },
                                    set: { setGroup(group, shown: $0) }
                                ))
                            }
                        } label: {
                            Label(excludedScanlators.isEmpty ? "Scanlation groups"
                                                             : "Scanlation groups (\(excludedScanlators.count) hidden)",
                                  systemImage: "person.2")
                        }
                    }
                    Picker("Sort by", selection: $chapterSortOption) {
                        Label("Chapter number", systemImage: "number").tag(ChapterSortOption.chapterNumber)
                        Label("Name", systemImage: "textformat").tag(ChapterSortOption.name)
                    }
                    Picker("Order", selection: $chaptersDescending) {
                        Label("Newest first", systemImage: "arrow.down").tag(true)
                        Label("Oldest first", systemImage: "arrow.up").tag(false)
                    }
                } label: {
                    Image(systemName: chapterFilter != .all
                          ? "line.3.horizontal.decrease.circle.fill"
                          : "line.3.horizontal.decrease.circle")
                        .font(.title3)
                        .foregroundStyle(chapterFilter != .all ? Color.accentColor : canvas.textSecondary)
                }
                .accessibilityLabel("Filter and sort")
            }
        }
        .padding(.top, 28)
        .padding(.bottom, 4)
        .listRowInsets(EdgeInsets(top: 0, leading: YomiTokens.Layout.screenMargin,
                                  bottom: 0, trailing: YomiTokens.Layout.screenMargin))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func chapterRow(_ chapter: Chapter) -> some View {
        ChapterRow(
            chapter: chapter,
            manga: manga,
            bridge: bridge,
            isSelecting: isSelectingChapters,
            isSelected: selectedChapterIds.contains(chapter.id),
            showScanlator: !(oneTranslationPerChapter && hasDuplicateTranslations),
            onTap: {
                if isSelectingChapters {
                    withMotion(.spring(duration: 0.15)) {
                        if selectedChapterIds.contains(chapter.id) {
                            selectedChapterIds.remove(chapter.id)
                        } else {
                            selectedChapterIds.insert(chapter.id)
                        }
                    }
                } else if canOpenReader {
                    chapterForNav = chapter
                }
            },
            onLongPress: {
                guard !isSelectingChapters else { return }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withMotion(.spring(duration: 0.2)) {
                    isSelectingChapters = true
                    selectedChapterIds = [chapter.id]
                }
            },
            onToggleRead: {
                let id = chapter.id
                let mangaId = manga.id
                let newRead = !chapter.isRead
                Task.detached { try? ChapterQueries.setRead(chapterId: id, mangaId: mangaId, isRead: newRead) }
                chapters = chapters.map { ch in
                    ch.id == id ? { var c = ch; c.isRead = newRead; return c }() : ch
                }
            },
            onToggleBookmark: { setBookmarked([chapter.id], !chapter.isBookmarked) },
            onMarkPreviousRead: {
                let list = readingChapters
                guard let pos = list.firstIndex(where: { $0.id == chapter.id }),
                      pos > 0 else { return }
                let ids = list[0..<pos].filter { !$0.isRead }.map { $0.id }
                guard !ids.isEmpty else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let markSet = Set(ids)
                let mangaId = manga.id
                Task.detached { ids.forEach { try? ChapterQueries.setRead(chapterId: $0, mangaId: mangaId, isRead: true) } }
                chapters = chapters.map { ch in
                    markSet.contains(ch.id) ? { var c = ch; c.isRead = true; return c }() : ch
                }
            }
        )
    }

    // MARK: - Scanlator Chip Row

    @ViewBuilder
    private var scanlatorChipRow: some View {
        let available = allScanlators.filter { !excludedScanlators.contains($0) }
        if oneTranslationPerChapter && hasDuplicateTranslations {
            preferredScanlatorRow(available)
        } else if available.count > 1 || hasDuplicateTranslations {
            chipScroller {
                if hasDuplicateTranslations {
                    chip("One per chapter", selected: false) { oneTranslationPerChapter = true }
                }
                chip("All", selected: scanlatorFilter == nil) { scanlatorFilter = nil }
                ForEach(available, id: \.self) { s in
                    chip("\(s)", selected: scanlatorFilter == s) {
                        scanlatorFilter = scanlatorFilter == s ? nil : s
                    }
                }
            }
        }
    }

    /// Every group the source lists for this title, hidden ones included (the groups menu shows them all).
    private var allScanlators: [String] {
        Array(Set(chapters.compactMap { $0.scanlator }.filter { !$0.isEmpty })).sorted()
    }

    /// Shows or hides a group (saved, synced). The last shown group can't be hidden — the list would be empty.
    private func setGroup(_ group: String, shown: Bool) {
        var next = excludedScanlators
        if shown { next.remove(group) } else { next.insert(group) }
        guard next.count < allScanlators.count else { return }
        excludedScanlators = next
        if !shown, scanlatorFilter == group { scanlatorFilter = nil }
        if !shown, preferredScanlator == group {
            preferredScanlator = nil
            UserDefaults.standard.removeObject(forKey: preferredScanlatorKey)
        }
        let mangaId = manga.id
        Task.detached { try? ChapterQueries.setExcludedScanlators(next, mangaId: mangaId) }
    }

    /// One-per-chapter mode: "All versions" leaves the mode; each group chip makes that group preferred (tap
    /// again to clear). Preference is per title.
    private func preferredScanlatorRow(_ available: [String]) -> some View {
        chipScroller {
            chip("All versions", selected: false) {
                oneTranslationPerChapter = false
                scanlatorFilter = nil
            }
            .accessibilityHint("Shows every translation of each chapter")
            ForEach(available, id: \.self) { group in
                chip("\(group)", systemImage: preferredScanlator == group ? "star.fill" : "star",
                     selected: preferredScanlator == group) {
                    preferredScanlator = preferredScanlator == group ? nil : group
                    UserDefaults.standard.set(preferredScanlator, forKey: preferredScanlatorKey)
                }
                .accessibilityLabel("Prefer \(group)")
                .accessibilityAddTraits(preferredScanlator == group ? .isSelected : [])
            }
        }
    }

    private func chipScroller<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) { content() }
                .padding(.horizontal, YomiTokens.Layout.screenMargin)
        }
        .padding(.vertical, 2)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    /// Same capsule as the genre chips; the selected one is filled with the accent (Library's filter chips).
    private func chip(_ title: LocalizedStringKey, systemImage: String? = nil, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage).imageScale(.small) }
                Text(title)
            }
            .font(.footnote.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? AppSettings.shared.accentForeground : canvas.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(canvas.surface1),
                        in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Selection Action Bar

    private var selectionActionBar: some View {
        let selected = chapters.filter { selectedChapterIds.contains($0.id) }
        return HStack(spacing: 0) {
            selectionButton("Read", systemImage: "checkmark.circle") {
                Task { await markSelected(read: true) }
            }
            .disabled(selectedChapterIds.isEmpty)

            // Mihon/Tachimanga "mark previous as read": everything before the one selected chapter.
            selectionButton("Read before", systemImage: "text.badge.checkmark") {
                guard selectedChapterIds.count == 1, let id = selectedChapterIds.first,
                      let pos = readingChapters.firstIndex(where: { $0.id == id }) else { return }
                // By chapter number across every translation, so hidden duplicate groups get marked too.
                let earlier: [Chapter]
                if let n = readingChapters[pos].chapterNumber {
                    earlier = chapters.filter { ($0.chapterNumber ?? .infinity) < n }
                } else {
                    earlier = Array(readingChapters[..<pos])
                }
                selectedChapterIds = Set(earlier.filter { !$0.isRead }.map(\.id))
                Task { await markSelected(read: true) }
            }
            .disabled(selectedChapterIds.count != 1)

            selectionButton("Unread", systemImage: "circle") {
                Task { await markSelected(read: false) }
            }
            .disabled(selectedChapterIds.isEmpty)

            // Bookmarks all selected, or clears them when every one is already bookmarked.
            let allBookmarked = !selected.isEmpty && selected.allSatisfy(\.isBookmarked)
            selectionButton(allBookmarked ? "Unmark" : "Bookmark",
                            systemImage: allBookmarked ? "bookmark.slash" : "bookmark") {
                setBookmarked(selected.map(\.id), !allBookmarked)
                endSelection()
            }
            .disabled(selectedChapterIds.isEmpty)

            selectionButton("Download", systemImage: "arrow.down.circle") {
                selected.filter { !$0.isDownloaded }
                    .forEach { DownloadManager.shared.enqueue($0, manga: manga, bridge: bridge) }
                endSelection()
            }
            .disabled(!DownloadManager.canDownload(manga, bridge: bridge) || !selected.contains { !$0.isDownloaded })

            selectionButton("Delete", systemImage: "trash") {
                selected.filter(\.isDownloaded).forEach { DownloadManager.shared.deleteDownload(chapter: $0) }
                endSelection()
                Task { await loadChapters() }
            }
            .disabled(!selected.contains { $0.isDownloaded })
        }
        .padding(.vertical, 12)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    /// Bookmarks (or clears) chapters on screen and in the DB.
    private func setBookmarked(_ ids: [String], _ bookmarked: Bool) {
        let idSet = Set(ids)
        chapters = chapters.map { ch in
            idSet.contains(ch.id) ? { var c = ch; c.isBookmarked = bookmarked; return c }() : ch
        }
        let mangaId = manga.id
        Task.detached { try? ChapterQueries.setBookmarked(chapterIds: ids, mangaId: mangaId, bookmarked: bookmarked) }
    }

    private func selectionButton(_ title: LocalizedStringKey, systemImage: String,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func endSelection() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withMotion(.spring(duration: 0.2)) {
            isSelectingChapters = false
            selectedChapterIds = []
        }
    }

    // MARK: - Refresh Chapter States

    /// Re-reads persisted state (isRead, isDownloaded, progress, lastPageRead) from DB
    /// and merges it into the in-memory chapters array. Lightweight — no network call.
    private func refreshChapterStates() async {
        guard !chapters.isEmpty else { return }
        let mangaId = manga.id
        let saved = await Task.detached(priority: .userInitiated) {
            (try? ChapterQueries.fetchAll(mangaId: mangaId)) ?? []
        }.value
        guard !saved.isEmpty else { return }
        let savedMap = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
        chapters = chapters.map { ch in
            guard let p = savedMap[ch.id] else { return ch }
            var merged = ch
            merged.isRead       = p.isRead
            merged.isDownloaded = p.isDownloaded
            merged.progress     = p.progress
            merged.lastPageRead = p.lastPageRead
            merged.readAt       = p.readAt
            merged.isBookmarked = p.isBookmarked
            return merged
        }
    }

    // MARK: - Toggle Library

    /// Adding checks for duplicate titles; removing keeps the saved reading state.
    private func heartTapped() async {
        if manga.inLibrary {
            confirmLibraryRemoval = true
        } else {
            let snapshot = manga
            // Safe Mode hides 18+ titles here too: the dialog would otherwise name and open them (#233).
            let safe = SafeMode.filter
            let found = await Task.detached(priority: .userInitiated) {
                ((try? MangaQueries.possibleDuplicates(of: snapshot)) ?? []).filter { safe.allows($0.manga) }
            }.value
            if !found.isEmpty {
                duplicates = found
                showDuplicateDialog = true
                return
            }
            await toggleLibrary()
        }
    }

    private func toggleLibrary() async {
        do {
            let snapshot = manga
            let updated = try await Task.detached {
                try MangaQueries.toggleLibrary(manga: snapshot)
            }.value
            manga = updated
            NotificationCenter.default.post(name: .panelPunkLibraryChanged, object: nil)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            // Request notification permission on first library save
            if manga.inLibrary && !AppSettings.shared.hasRequestedNotifications {
                AppSettings.shared.hasRequestedNotifications = true
                Task {
                    await NotificationManager.shared.requestPermission()
                }
            }
            // Auto-assign the configured default category on fresh add
            if manga.inLibrary, let defaultCatId = AppSettings.shared.defaultCategoryId {
                let mangaId = manga.id
                Task.detached {
                    try? CategoryQueries.assign(mangaId: mangaId, categoryId: defaultCatId)
                }
            }
            // Removing keeps downloaded chapters (S190): deleting the folder here left them flagged as downloaded,
            // and the other Remove paths keep them. The Downloads screen deletes them.
        } catch {
            print("toggleLibrary error: \(error)")
            toastMessage = String(localized: "Couldn't update library")
            YomiHaptics.error()
        }
    }

    /// A manga opened from Browse/search is the source's fresh model (not in library, never read). If this
    /// device already has a row for it, adopt the user-owned state from that row, so the heart, reading status,
    /// notes and cover are right and nothing later writes browse defaults over them (S124).
    private func adoptSavedState() async {
        let id = manga.id
        guard let saved = await Task.detached(priority: .userInitiated, operation: {
            try? MangaQueries.fetchOne(id: id)
        }).value else { return }
        manga.inLibrary = saved.inLibrary
        manga.lastReadAt = saved.lastReadAt
        manga.lastUpdatedAt = saved.lastUpdatedAt
        manga.readingSeconds = saved.readingSeconds
        manga.readingStatus = saved.readingStatus
        manga.customCoverPath = saved.customCoverPath
        manga.notes = saved.notes
        if manga.summary?.isEmpty ?? true { manga.summary = saved.summary }
        if manga.author == nil { manga.author = saved.author }
        if manga.artist == nil { manga.artist = saved.artist }
        if manga.genres.isEmpty { manga.genres = saved.genres }
        if manga.status == .unknown { manga.status = saved.status }
    }

    // MARK: - Load Chapters

    /// `force` = pull to refresh (or a retry): always asks the source. Otherwise a library title checked within the
    /// hour shows its saved chapters only (`skipsSource`).
    /// Pull down on the page: this title's chapters from its source, like one row of the Updates tab (Tachimanga),
    /// with a visible result — the system spinner doesn't show under this page's header.
    private func pullToRefresh() async {
        guard pullStatus != .checking else { return }
        let id = manga.id
        let isLocal = LocalLibrary.isLocalSourceId(manga.sourceId)
        let before = Set(chapters.map(\.id))
        let checkedBefore = await Task.detached { try? UpdateScheduleQueries.lastChecked(.manga, id: id) }.value
        pullStatus = .checking
        await loadChaptersPassingCloudflare(force: true)
        let checkedAfter = await Task.detached { try? UpdateScheduleQueries.lastChecked(.manga, id: id) }.value
        let added = chapters.filter { !before.contains($0.id) }.count
        if !isLocal, checkedAfter == nil || checkedAfter == checkedBefore {
            pullStatus = .done(String(localized: "Couldn't check \(sourceName ?? String(localized: "the source"))"))
        } else if before.isEmpty {
            pullStatus = .done(String(localized: "\(chapters.count) chapters"))
        } else {
            pullStatus = .done(added == 0 ? String(localized: "No new chapters")
                                          : String(localized: "\(added) new chapters"))
        }
    }

    /// `loadChapters`, and when the source was blocked by a Cloudflare check, one hidden pass in an off-screen web view
    /// and a second try (A5, S209 — Browse and Novel detail have done this since #86). Only if that fails does the
    /// manual "Bypass Cloudflare" button show. Works for JS plugins (their jar) and Keiyoushi (the shared store).
    private func loadChaptersPassingCloudflare(force: Bool = false) async {
        bridge?.clearCFBlock()
        await loadChapters(force: force)
        guard !cloudflareAutoTried else { return }
        let blocked = keiyoushiCFURL ?? (lastFetchCameBackEmpty ? bridge?.cfBlockedURL : nil)
        guard let blocked, let url = URL(string: blocked) else { return }
        cloudflareAutoTried = true
        isPassingCloudflare = true
        let passed = await CFBypassManager.autoBypass(url: url, cookieJar: bridge?.cookieJar)
        isPassingCloudflare = false
        guard passed else { return }
        bridge?.clearCFBlock()
        keiyoushiCFURL = nil
        await loadChapters(force: true)
    }

    private func loadChapters(force: Bool = false) async {
        let perf = Perf.begin("OpenManga")
        defer { perf.end() }
        let sourceId = manga.sourceId
        let mangaPath = manga.path
        let mangaId = manga.id

        // Library manga: show the saved chapter list at once; every path below refreshes it from the source
        // (opening took ~470 ms on device and far longer for Keiyoushi sources under the JVM, RESEARCH §23.6).
        if chapters.isEmpty {
            let saved = await Task.detached(priority: .userInitiated) {
                (try? ChapterQueries.fetchAll(mangaId: mangaId)) ?? []
            }.value
            if !saved.isEmpty { chapters = saved }
        }

        // A Suwayomi-sourced manga has no JS plugin at all — its `sourceId` ("suwayomi_{id}") can
        // never match an `ExtensionManager.installed` entry, so it used to fall into the
        // extension-not-installed branch below and show no chapters, ever (Known Issue #131).
        if SuwayomiService.isSuwayomiSourceId(sourceId) {
            await loadSuwayomiChapters()
            return
        }
        if KeiyoushiMapping.isKeiyoushiSourceId(sourceId) {
            await loadKeiyoushiChapters(force: force)
            return
        }
        // Local files (S148): "refresh" = look for new chapter files, then show what's saved.
        if LocalLibrary.isLocalSourceId(sourceId) {
            chapters = await Task.detached(priority: .userInitiated) {
                _ = LocalLibrary.scan()
                return (try? ChapterQueries.fetchAll(mangaId: mangaId)) ?? []
            }.value
            isLoadingChapters = false
            return
        }

        guard let ext = ExtensionManager.shared.installed.first(where: { $0.id == sourceId }) else {
            // Extension not installed — show whatever chapters are already in DB
            let saved = await Task.detached(priority: .userInitiated) {
                (try? ChapterQueries.fetchAll(mangaId: mangaId)) ?? []
            }.value
            chapters = saved
            isLoadingChapters = false
            return
        }

        isLoadingChapters = true

        let loadedBridge = await ExtensionManager.shared.loadBridge(for: ext)
        if await skipsSource(force: force),
           let saved = try? MangaQueries.fetchOne(id: mangaId), saved.path == mangaPath {
            bridge = loadedBridge
            chapters = await savedChapters(mangaId: mangaId)
            isLoadingChapters = false
            return
        }
        let (loadedChapters, mangayomiMeta) = await Task.detached(priority: .userInitiated) {
            loadedBridge?.clearCFBlock()   // so `cfBlockedURL` afterwards is this fetch's, not an older request's (A5)
            let result = loadedBridge?.getChapterListWithMeta(mangaPath: mangaPath, mangaId: mangaId)
            return (result?.chapters ?? [], result?.meta)
        }.value

        // Apply Mangayomi detail metadata (synopsis, cover, status) if missing
        if let meta = mangayomiMeta {
            if let summary = meta.summary, !summary.isEmpty, (manga.summary == nil || manga.summary!.isEmpty) {
                manga.summary = summary
            }
            if let coverURL = meta.coverURL, manga.coverURL == nil {
                manga.coverURL = coverURL
            }
            if let status = meta.status, !status.isEmpty {
                let mapped = MangaStatus(rawValue: status.lowercased()) ?? .unknown
                if mapped != .unknown { manga.status = mapped }
            }
            let updated = manga
            Task.detached { try? MangaQueries.updateSourceMetadata(updated) }
        }

        // Ensure manga row exists first (FK constraint on chapter.mangaId),
        // then insert chapters — INSERT OR IGNORE preserves existing read/download state.
        // Manga INSERT OR IGNORE is a no-op for library manga; creates a browse-only row otherwise.
        let mangaSnapshot = manga
        await Task.detached(priority: .userInitiated) {
            _ = try? ChapterQueries.carryOverMovedChapters(mangaId: mangaSnapshot.id, remote: loadedChapters) // #208 — before the insert
            try? ChapterQueries.insertMangaAndChapters(manga: mangaSnapshot, chapters: loadedChapters)
            if !loadedChapters.isEmpty { try? MangaQueries.updateSourceMetadata(mangaSnapshot) }
        }.value

        bridge = loadedBridge
        if !loadedChapters.isEmpty {
            await Task.detached { try? UpdateScheduleQueries.markChecked(.manga, id: mangaId) }.value
        }

        // Fetch persisted chapters from DB (off main thread per GRDB rule)
        let saved = await Task.detached(priority: .userInitiated) {
            (try? ChapterQueries.fetchAll(mangaId: mangaId)) ?? []
        }.value

        lastFetchCameBackEmpty = loadedChapters.isEmpty
        if loadedChapters.isEmpty {
            // API returned nothing (network failure, Cloudflare block, etc.) —
            // fall back to DB so previously-loaded chapters remain accessible.
            chapters = saved
        } else {
            let savedMap = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
            chapters = loadedChapters.map { ch in
                guard let persisted = savedMap[ch.id] else { return ch }
                var merged = ch
                merged.isRead = persisted.isRead
                merged.isDownloaded = persisted.isDownloaded
                merged.readingSeconds = persisted.readingSeconds
                merged.progress = persisted.progress
                merged.lastPageRead = persisted.lastPageRead
                merged.readAt = persisted.readAt
                merged.isBookmarked = persisted.isBookmarked
                // A source that names no group keeps the saved one (a backup or another source's import).
                merged.scanlator = ch.scanlator ?? persisted.scanlator
                return merged
            }
            // `loadedChapters` is in whatever order the source plugin returns (often
            // newest-first, confirmed for AsuraScans) — ChapterReaderView's prev/next
            // navigation and boundary-preload both assume `chapters[index ± 1]` means
            // the numerically adjacent chapter, so this must be canonical ascending,
            // matching ChapterQueries.fetchAll's ordering.
            chapters.sort { ($0.chapterNumber ?? .greatestFiniteMagnitude) < ($1.chapterNumber ?? .greatestFiniteMagnitude) }
        }

        isLoadingChapters = false
    }

    /// L3a (S171, Tachimanga v3.4): a library title whose saved chapters are on screen and that was checked against
    /// its source less than an hour ago — by a refresh or an earlier visit — isn't fetched again on open.
    private func skipsSource(force: Bool) async -> Bool {
        guard !force, !chapters.isEmpty, AppSettings.shared.detailRefreshHourly else { return false }
        let id = manga.id
        return await Task.detached { (try? UpdateScheduleQueries.checkedRecently(.manga, id: id)) ?? false }.value
    }

    // MARK: - Load Chapters (Suwayomi)

    /// Chapter loading for a manga browsed from a self-hosted Suwayomi server. Talks to the REST
    /// API directly — there is no JS plugin and no `JSBridge` in this path — then persists and
    /// merges local read/download state exactly like the plugin path above.
    private func loadSuwayomiChapters() async {
        let mangaId = manga.id
        chapterLoadError = nil

        guard SuwayomiService.shared.isEnabled else {
            chapters = await savedChapters(mangaId: mangaId)
            chapterLoadError = chapters.isEmpty
                ? "No Suwayomi server configured. Add one in Settings → Suwayomi."
                : nil
            isLoadingChapters = false
            return
        }
        guard let remoteId = SuwayomiService.shared.suwayomiMangaId(from: mangaId) else {
            chapters = await savedChapters(mangaId: mangaId)
            chapterLoadError = chapters.isEmpty ? String(localized: "Unrecognized Suwayomi manga id.") : nil
            isLoadingChapters = false
            return
        }

        isLoadingChapters = true

        // Detail first: a browse-only manga carries only title + cover, so summary/author/status
        // would otherwise stay blank on this screen forever. A failure here is not fatal.
        if let detail = try? await SuwayomiService.shared.fetchMangaDetail(mangaId: remoteId) {
            if let summary = detail.description, !summary.isEmpty,
               manga.summary == nil || manga.summary!.isEmpty {
                manga.summary = summary
            }
            if let author = detail.author, !author.isEmpty, manga.author == nil {
                manga.author = author
            }
            if let genre = detail.genre, !genre.isEmpty, manga.genres.isEmpty {
                manga.genres = genre
            }
            if let status = detail.status,
               let mapped = MangaStatus(rawValue: status.lowercased()), mapped != .unknown {
                manga.status = mapped
            }
        }

        let fetched: [Chapter]
        do {
            let items = try await SuwayomiService.shared.fetchChapters(mangaId: remoteId)
            fetched = items.map {
                SuwayomiService.shared.toChapter(item: $0, mangaId: mangaId, remoteMangaId: remoteId)
            }
        } catch {
            chapters = await savedChapters(mangaId: mangaId)
            chapterLoadError = String(localized: "Could not reach the Suwayomi server — \(error.localizedDescription)")
            isLoadingChapters = false
            return
        }

        let mangaSnapshot = manga
        await Task.detached(priority: .userInitiated) {
            _ = try? ChapterQueries.carryOverMovedChapters(mangaId: mangaSnapshot.id, remote: fetched) // #208 — before the insert
            try? ChapterQueries.insertMangaAndChapters(manga: mangaSnapshot, chapters: fetched)
            try? MangaQueries.updateSourceMetadata(mangaSnapshot)
            if !fetched.isEmpty { try? UpdateScheduleQueries.markChecked(.manga, id: mangaSnapshot.id) }
        }.value

        let saved = await savedChapters(mangaId: mangaId)
        if fetched.isEmpty {
            chapters = saved
            if saved.isEmpty { chapterLoadError = String(localized: "No chapters found on the Suwayomi server.") }
        } else {
            let savedMap = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
            chapters = fetched.map { ch in
                guard let persisted = savedMap[ch.id] else { return ch }
                var merged = ch
                merged.isRead = persisted.isRead
                merged.isDownloaded = persisted.isDownloaded
                merged.readingSeconds = persisted.readingSeconds
                merged.progress = persisted.progress
                merged.lastPageRead = persisted.lastPageRead
                merged.readAt = persisted.readAt
                merged.isBookmarked = persisted.isBookmarked
                // A source that names no group keeps the saved one (a backup or another source's import).
                merged.scanlator = ch.scanlator ?? persisted.scanlator
                return merged
            }
            // Suwayomi returns chapters newest-first; the reader's prev/next navigation assumes
            // ascending order (see #50).
            chapters.sort {
                ($0.chapterNumber ?? .greatestFiniteMagnitude) < ($1.chapterNumber ?? .greatestFiniteMagnitude)
            }
        }

        isLoadingChapters = false
    }

    // MARK: - Load Chapters (Keiyoushi)

    /// Chapter loading for a manga from an on-device Keiyoushi (Mihon) extension, run by the embedded JVM through
    /// `KeiyoushiBridge`. Same persist-and-merge shape as the Suwayomi path above.
    private func loadKeiyoushiChapters(force: Bool = false) async {
        let mangaId = manga.id
        let mangaTitle = manga.title
        let mangaURL = manga.path
        let sourceId = KeiyoushiMapping.mihonSourceId(manga.sourceId)
        chapterLoadError = nil
        keiyoushiCFURL = nil

        guard KeiyoushiRepository.shared.installedExtension(forSourceId: sourceId) != nil else {
            chapters = await savedChapters(mangaId: mangaId)
            chapterLoadError = chapters.isEmpty
                ? "This Keiyoushi source isn't installed. Add it in Settings → Keiyoushi." : nil
            isLoadingChapters = false
            return
        }

        if await skipsSource(force: force),
           let saved = try? MangaQueries.fetchOne(id: mangaId), saved.path == mangaURL {
            chapters = await savedChapters(mangaId: mangaId)
            isLoadingChapters = false
            return
        }
        isLoadingChapters = true

        let fetched: [Chapter]
        let uploadDates: [String: Date]
        do {
            let items = try await KeiyoushiBridge.shared.chapters(sourceId: sourceId, mangaURL: mangaURL)
            fetched = KeiyoushiMapping.chapters(from: items, mangaId: mangaId, sourceId: sourceId, mangaTitle: mangaTitle)
            uploadDates = KeiyoushiMapping.uploadDates(from: items, mangaId: mangaId)
        } catch {
            chapters = await savedChapters(mangaId: mangaId)
            let message = error.localizedDescription
            if message.hasPrefix("CLOUDFLARE:") {
                keiyoushiCFURL = String(message.dropFirst("CLOUDFLARE:".count))
                chapterLoadError = String(localized: "Cloudflare blocked this source.")
            } else {
                chapterLoadError = message
            }
            isLoadingChapters = false
            return
        }

        let mangaSnapshot = manga
        await Task.detached(priority: .userInitiated) {
            _ = try? ChapterQueries.carryOverMovedChapters(mangaId: mangaSnapshot.id, remote: fetched) // #208 — before the insert
            try? ChapterQueries.insertMangaAndChapters(manga: mangaSnapshot, chapters: fetched)
            try? UpdateScheduleQueries.setUploadDates(uploadDates)
            try? MangaQueries.updateSourceMetadata(mangaSnapshot)
            if !fetched.isEmpty { try? UpdateScheduleQueries.markChecked(.manga, id: mangaId) }
        }.value

        let saved = await savedChapters(mangaId: mangaId)
        if fetched.isEmpty {
            chapters = saved
            if saved.isEmpty { chapterLoadError = String(localized: "This source returned no chapters.") }
        } else {
            let savedMap = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            chapters = fetched.map { ch in
                guard let persisted = savedMap[ch.id] else { return ch }
                var merged = ch
                merged.isRead = persisted.isRead
                merged.isDownloaded = persisted.isDownloaded
                merged.readingSeconds = persisted.readingSeconds
                merged.progress = persisted.progress
                merged.lastPageRead = persisted.lastPageRead
                merged.readAt = persisted.readAt
                merged.isBookmarked = persisted.isBookmarked
                // A source that names no group keeps the saved one (a backup or another source's import).
                merged.scanlator = ch.scanlator ?? persisted.scanlator
                return merged
            }
            // Mihon extensions return chapters newest-first; the reader assumes ascending order (see #50).
            chapters.sort {
                ($0.chapterNumber ?? .greatestFiniteMagnitude) < ($1.chapterNumber ?? .greatestFiniteMagnitude)
            }
        }

        isLoadingChapters = false
        guard !Task.isCancelled else { return }
        // Details first: a browse result usually carries only title + cover. A failure here is not fatal.
        if let detail = try? await KeiyoushiBridge.shared.details(sourceId: sourceId, mangaURL: mangaURL) {
            if let summary = detail.description, !summary.isEmpty,
               manga.summary == nil || manga.summary!.isEmpty {
                manga.summary = summary
            }
            if let author = detail.author, !author.isEmpty, manga.author == nil { manga.author = author }
            if let artist = detail.artist, !artist.isEmpty, manga.artist == nil { manga.artist = artist }
            let genres = KeiyoushiMapping.genres(detail.genre)
            if !genres.isEmpty, manga.genres.isEmpty { manga.genres = genres }
            let status = KeiyoushiMapping.status(detail.status)
            if status != .unknown { manga.status = status }
            // Also replaces a pre-S134 cover that points at the bridge's per-launch image proxy.
            if manga.coverURL == nil || KeiyoushiCovers.isProxyURL(manga.coverURL),
               let cover = detail.thumbnail_url.flatMap({ URL(string: $0) }) {
                manga.coverURL = cover
            }
        }

        let enriched = manga
        await Task.detached { try? MangaQueries.updateSourceMetadata(enriched) }.value
    }

    private func savedChapters(mangaId: String) async -> [Chapter] {
        await Task.detached(priority: .userInitiated) {
            (try? ChapterQueries.fetchAll(mangaId: mangaId)) ?? []
        }.value
    }

    // MARK: - Mark Selected Read/Unread

    private func markSelected(read: Bool) async {
        await applyRead(ids: selectedChapterIds, read: read)
        withMotion(.spring(duration: 0.2)) {
            isSelectingChapters = false
            selectedChapterIds = []
        }
    }

    // MARK: - Mark All Chapters

    private func markAllChapters(read: Bool) async {
        await applyRead(ids: Set(chapters.map(\.id)), read: read)
    }

    // MARK: - Read / unread with Undo (A13, S212 — J2K)

    /// What a bulk read change replaced, for Undo. Downloads that "Delete manga after reading" would remove wait out
    /// the Undo window (`deletion`), so Undo has nothing to bring back from disk.
    struct ReadUndo: Identifiable {
        let id = UUID()
        let message: String
        let previous: [ChapterQueries.ReadState]
        let deletion: Task<Void, Never>?
    }

    /// Marks `ids` read or unread. Only chapters that change are written: a chapter already read keeps its real
    /// read date (before, Mark all as read stamped every chapter with now, one write each). Offers Undo for 5 s.
    private func applyRead(ids: Set<String>, read: Bool) async {
        let changed = chapters.filter { ids.contains($0.id) && $0.isRead != read }
        guard !changed.isEmpty else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            return
        }
        let changedIds = changed.map(\.id)
        let previous = changed.map { ChapterQueries.ReadState(id: $0.id, isRead: $0.isRead, readAt: $0.readAt) }
        let mangaId = manga.id
        // Downloaded chapters to remove — only if "Delete manga after reading" is on (S195: these two bulk paths
        // deleted downloads even with the setting off; the reader always checked it).
        let downloadedIds: Set<String> = read && AppSettings.shared.deleteDownloadAfterReading
            ? Set(changed.filter(\.isDownloaded).map(\.id))
            : []
        await Task.detached(priority: .userInitiated) {
            try? ChapterQueries.setReadBatch(chapterIds: changedIds, mangaId: mangaId, isRead: read)
        }.value
        let now = Date()
        let changedSet = Set(changedIds)
        chapters = chapters.map { ch in
            guard changedSet.contains(ch.id) else { return ch }
            var updated = ch
            updated.isRead = read
            updated.readAt = read ? now : nil
            return updated
        }
        var deletion: Task<Void, Never>?
        if !downloadedIds.isEmpty {
            // Not tied to this screen: leaving it within the 5 s still deletes, as the setting asks.
            deletion = Task.detached(priority: .utility) {
                try? await Task.sleep(for: .seconds(Self.undoSeconds))
                guard !Task.isCancelled else { return }
                let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                for id in downloadedIds {
                    try? FileManager.default.removeItem(at: root.appendingPathComponent("Downloads/\(mangaId)/\(id)"))
                    try? DownloadQueries.markNotDownloaded(chapterId: id)
                }
                await MainActor.run { NotificationCenter.default.post(name: Self.downloadsRemovedNote, object: mangaId) }
            }
        }
        let message = read ? String(localized: "Marked \(changed.count) chapters as read")
                           : String(localized: "Marked \(changed.count) chapters as unread")
        withMotion(.spring(duration: 0.25)) {
            readUndo = ReadUndo(message: message, previous: previous, deletion: deletion)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    nonisolated static let undoSeconds = 5.0
    /// Posted (object: manga id) once the downloads a bulk Mark read removed are gone, so the list drops their badges.
    static let downloadsRemovedNote = Notification.Name("YomiBulkReadDownloadsRemoved")

    private func undoRead(_ undo: ReadUndo) {
        undo.deletion?.cancel()
        let previous = undo.previous, mangaId = manga.id
        let byId = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
        chapters = chapters.map { ch in
            guard let old = byId[ch.id] else { return ch }
            var restored = ch
            restored.isRead = old.isRead
            restored.readAt = old.readAt
            return restored
        }
        withMotion(.spring(duration: 0.25)) { readUndo = nil }
        Task.detached(priority: .userInitiated) { try? ChapterQueries.restoreReadStates(previous, mangaId: mangaId) }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func undoBar(_ undo: ReadUndo) -> some View {
        HStack(spacing: 12) {
            Text(undo.message)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Undo") { undoRead(undo) }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .transition(Motion.slide(.bottom))
        .task(id: undo.id) {
            try? await Task.sleep(for: .seconds(Self.undoSeconds))
            if readUndo?.id == undo.id { withMotion(.spring(duration: 0.25)) { readUndo = nil } }
        }
    }

    // MARK: - Storage size

    private func computeStorageSize() {
        let mangaDir = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads/\(manga.id)", isDirectory: true)

        guard FileManager.default.fileExists(atPath: mangaDir.path) else { return }

        var totalBytes: Int64 = 0
        if let enumerator = FileManager.default.enumerator(
            at: mangaDir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                totalBytes += Int64(size)
            }
        }

        if totalBytes > 0 {
            storageSizeLabel = ByteCountFormatter.string(
                fromByteCount: totalBytes,
                countStyle: .file
            )
        }
    }

    // MARK: - Load Categories

    private func loadCategories() async {
        let mangaId = manga.id
        let (all, assigned) = await Task.detached(priority: .userInitiated) {
            let all = (try? CategoryQueries.fetchAll()) ?? []
            let assigned = (try? CategoryQueries.categoriesForManga(mangaId: mangaId)) ?? []
            return (all, Set(assigned.map { $0.id }))
        }.value
        allCategories = all
        assignedCategoryIds = assigned
    }

    // MARK: - Update Reading Status

    private func updateReadingStatus(_ status: ReadingStatus) async {
        let mangaId = manga.id
        await Task.detached(priority: .userInitiated) {
            try? MangaQueries.updateReadingStatus(mangaId: mangaId, status: status)
        }.value
        manga.readingStatus = status
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Toggle Category

    private func toggleCategory(_ category: Category) async {
        let mangaId = manga.id
        let catId = category.id
        let isAssigned = assignedCategoryIds.contains(catId)
        await Task.detached(priority: .userInitiated) {
            if isAssigned {
                try? CategoryQueries.unassign(mangaId: mangaId, categoryId: catId)
            } else {
                try? CategoryQueries.assign(mangaId: mangaId, categoryId: catId)
            }
        }.value
        if isAssigned {
            assignedCategoryIds.remove(catId)
        } else {
            assignedCategoryIds.insert(catId)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

// MARK: - ChapterRow

/// Calm chapter row, same shape as NovelDetailView's: name + one detail line, download state and an accent
/// unread dot on the right (S139). Downloading a single chapter = leading swipe or the select bar.
private struct ChapterRow: View {
    // Ink and Midnight define deliberately different `textSecondary` (warm vs. cool) and both force
    // a dark colorScheme, so system `Color.secondary` erases that distinction (Known Issue #118).
    @Environment(\.yomiCanvas) private var canvas
    let chapter: Chapter
    let manga: Manga
    let bridge: JSBridge?
    var isSelecting: Bool = false
    var isSelected: Bool = false
    /// Off in one-translation-per-chapter mode, where the chips above already name the group.
    var showScanlator: Bool = true
    var onTap: (() -> Void)? = nil
    var onLongPress: (() -> Void)? = nil
    var onToggleRead: (() -> Void)? = nil
    var onToggleBookmark: (() -> Void)? = nil
    var onMarkPreviousRead: (() -> Void)? = nil

    private var dm: DownloadManager { DownloadManager.shared }

    /// "Page 12" while in progress, then the scanlation group and when it was read.
    private var detail: String? {
        var parts: [String] = []
        if chapter.lastPageRead > 0 && !chapter.isRead { parts.append("Page \(chapter.lastPageRead + 1)") }
        if showScanlator, let s = chapter.scanlator, !s.isEmpty { parts.append(s) }
        if chapter.isRead, let readAt = chapter.readAt {
            parts.append(String(localized: "Read \(readAt.formatted(.relative(presentation: .named)))"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : canvas.textSecondary)
                    .font(.title3)
            }
            PanelPunkIssueCover(chapter: chapter, manga: manga, bridge: bridge)
            if let number = chapter.chapterNumber, number.isFinite {
                PanelPunkOutlineNumber(value: number.formatted(.number.precision(.fractionLength(0...2))), size: 36).frame(minWidth: 48)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(Notation.chapterTitle(chapter.name, number: chapter.chapterNumber))
                    .font(.body)
                    .foregroundStyle(chapter.isRead ? canvas.textSecondary : canvas.textPrimary)
                    .lineLimit(2)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(canvas.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 6)
            Spacer(minLength: 0)

            if chapter.isBookmarked {
                Image(systemName: "bookmark.fill")
                    .font(.footnote)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Bookmarked")
            }
            if chapter.isDownloaded {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(canvas.textSecondary)
                    .accessibilityLabel("Downloaded")
            } else if dm.activeChapterId == chapter.id {
                ProgressView(value: dm.progress[chapter.id] ?? 0)
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
            } else if dm.queue.contains(where: { $0.id == chapter.id }) {
                Image(systemName: "clock")
                    .font(.footnote)
                    .foregroundStyle(canvas.textSecondary)
                    .accessibilityLabel("Queued")
            }
            if !chapter.isRead && !isSelecting {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 8, height: 8)
                    .accessibilityLabel("Unread")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { onTap?() }
        .onLongPressGesture(minimumDuration: 0.4) { onLongPress?() }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: YomiTokens.Layout.screenMargin,
                                  bottom: 0, trailing: YomiTokens.Layout.screenMargin))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .listRowSeparatorTint(canvas.hairline)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !isSelecting {
                if chapter.isDownloaded {
                    Button(role: .destructive) {
                        DownloadManager.shared.deleteDownload(chapter: chapter)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } else if DownloadManager.canDownload(manga, bridge: bridge) {
                    Button {
                        DownloadManager.shared.enqueue(chapter, manga: manga, bridge: bridge)
                    } label: {
                        Label("Download", systemImage: "arrow.down.circle")
                    }
                    .tint(.blue)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !isSelecting {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onToggleRead?()
                } label: {
                    Label(chapter.isRead ? "Unread" : "Read",
                          systemImage: chapter.isRead ? "circle" : "checkmark.circle.fill")
                }
                .tint(chapter.isRead ? .orange : .green)
                if let toggleBookmark = onToggleBookmark {
                    Button(action: toggleBookmark) {
                        Label(chapter.isBookmarked ? "Unbookmark" : "Bookmark",
                              systemImage: chapter.isBookmarked ? "bookmark.slash" : "bookmark")
                    }
                    .tint(.indigo)
                }
                if let markPrev = onMarkPreviousRead {
                    Button(action: markPrev) {
                        Label("Mark previous", systemImage: "checkmark.circle")
                    }
                    .tint(.blue)
                }
            }
        }
    }
}

// MARK: - ReadingStatusMenu

struct ReadingStatusMenu: View {
    // Same canvas-vs-system-color gap as `ChapterRow` above (Known Issue #118).
    @Environment(\.yomiCanvas) private var canvas
    let readingStatus: ReadingStatus
    let onSelect: (ReadingStatus) -> Void

    var body: some View {
        Menu {
            ForEach(ReadingStatus.allCases) { status in
                Button {
                    onSelect(status)
                } label: {
                    Label(status.label, systemImage: status.systemImage)
                    if readingStatus == status {
                        Image(systemName: "checkmark")
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: readingStatus.systemImage)
                    .font(.caption)
                Text(readingStatus.label)
                    .font(YomiTokens.Font.mono(11))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(canvas.surface2)
            .clipShape(Capsule())
            .foregroundStyle(readingStatus == .none ? canvas.textSecondary : Color.accentColor)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - NotesEditorSheet

struct NotesEditorSheet: View {
    let mangaTitle: String
    @Binding var text: String
    let onSave: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .padding(12)
                .navigationTitle("Notes")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save") {
                            onSave()
                            dismiss()
                        }
                        .fontWeight(.semibold)
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Preview

#Preview {
    NavigationStack {
        MangaDetailView(manga: Manga(
            id: "1", path: "/berserk", sourceId: "en.mangadex",
            title: "Berserk",
            coverURL: nil,
            summary: "Guts, a former mercenary now known as the 'Black Swordsman', is on a hunt for revenge. After a tumultuous childhood, he finally finds someone he respects and admires: Griffith, the leader of a mercenary band called the Band of the Hawk.",
            author: "Kentaro Miura", artist: "Kentaro Miura",
            status: .hiatus,
            genres: ["Action", "Dark Fantasy", "Adventure"],
            inLibrary: true, isLocal: false, lastReadAt: nil, lastUpdatedAt: nil, readingSeconds: 0
        ))
    }
}

// MARK: - Chapter selection helpers (shared with NovelDetailView)

enum ChapterSelection {
    /// Tachimanga's "select range": everything between the first and last selected row, in on-screen order.
    static func range(_ selected: Set<String>, in order: [String]) -> Set<String> {
        let positions = order.indices.filter { selected.contains(order[$0]) }
        guard let lo = positions.first, let hi = positions.last else { return selected }
        return selected.union(order[lo...hi])
    }
}

// MARK: - ChapterListPrefs

/// A title's chapter-list order, filter and sort, kept until changed (S144, PacoDealer: "the filter and order you
/// choose for a specific series should stay that way until you change it"). Novels use `filter` "All"/"Unread".
nonisolated struct ChapterListPrefs: Codable, Equatable {
    var descending: Bool
    var filter: String
    var sort: String

    private static func key(_ titleId: String) -> String { "chapterListPrefs.\(titleId)" }

    static func load(titleId: String, defaultDescending: Bool) -> ChapterListPrefs {
        if let data = UserDefaults.standard.data(forKey: key(titleId)),
           let prefs = try? JSONDecoder().decode(ChapterListPrefs.self, from: data) { return prefs }
        return ChapterListPrefs(descending: defaultDescending, filter: "All", sort: "Chapter Number")
    }

    func save(titleId: String) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key(titleId))
    }
}


// Issue artwork is scoped to source and chapter, never the series cover.
@MainActor
private final class PanelPunkIssueCoverLoader {
    static let shared = PanelPunkIssueCoverLoader()
    private var fetching = false
    private var failed = [String: Date]()

    func firstPage(chapter: Chapter, manga: Manga, bridge: JSBridge?) async -> String? {
        // This path only reads existing local files and cached page lists.
        // Independent issues need not wait for each other.
        guard !Task.isCancelled else { return nil }
        if chapter.isDownloaded, let url = DownloadManager.shared.localURLs(for: chapter)?.first {
            return url.absoluteString
        }
        let key = PageListCache.Key(sourceId: manga.sourceId, chapterId: chapter.id, path: chapter.path)
        if KeiyoushiMapping.isKeiyoushiSourceId(manga.sourceId) {
            guard KeiyoushiMapping.chapterRef(from: chapter.path)?.sourceId == KeiyoushiMapping.mihonSourceId(manga.sourceId) else { return nil }
        } else if KeiyoushiMapping.chapterRef(from: chapter.path) != nil { return nil }
        if let cached = await Task.detached(priority: .utility, operation: { PageListCache.pages(for: key) }).value {
            return PageNames.scoped(cached, to: key).first
        }
        guard !Task.isCancelled else { return nil }
        // Serialize fallback requests and avoid repeating failures during this session.
        while fetching {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return nil }
        }
        guard !Task.isCancelled, (failed[key.digest].map { Date().timeIntervalSince($0) > 30 } ?? true) else { return nil }
        if let cached = await Task.detached(priority: .utility, operation: { PageListCache.pages(for: key) }).value {
            return PageNames.scoped(cached, to: key).first
        }
        guard !fetching else { return nil }
        fetching = true
        defer { fetching = false }
        let pages: [String]
        if let ref = KeiyoushiMapping.chapterRef(from: chapter.path) {
            let items = (try? await KeiyoushiBridge.shared.pages(sourceId: ref.sourceId, chapterURL: ref.url, chapterName: ref.name)) ?? []
            pages = items.sorted { $0.index < $1.index }.compactMap { $0.imageUrl ?? $0.url }
        } else if SuwayomiService.chapterRef(from: chapter.path) != nil {
            pages = (try? await SuwayomiService.shared.fetchPageURLs(chapterPath: chapter.path)) ?? []
        } else if let bridge {
            pages = await Task.detached(priority: .utility) { bridge.getPageList(chapterPath: chapter.path) }.value
        } else { return nil }
        guard !pages.isEmpty else { if !Task.isCancelled { failed[key.digest] = Date() }; return nil }
        await Task.detached(priority: .utility) { PageListCache.store(pages, for: key) }.value
        return PageNames.scoped(pages, to: key).first
    }
}

private struct PanelPunkIssueCover: View {
    let chapter: Chapter
    let manga: Manga
    let bridge: JSBridge?
    var width: CGFloat? = 52
    @State private var page: String?
    @State private var metadataImage: UIImage?
    private var key: String { PageListCache.Key(sourceId: manga.sourceId, chapterId: chapter.id, path: chapter.path).digest }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.12))
            Image(systemName: "book.closed").font(.caption).foregroundStyle(.secondary)
            if let image = metadataImage ?? PanelPunkArtwork.cachedURL(manga, chapter).flatMap({ PanelPunkArtwork.cachedImage($0) }) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let page {
                if let url = URL(string: page), url.isFileURL, let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    KFImage(source: PageNames.source(page))
                        .coverSized()
                        .resizable()
                        .scaledToFill()
                }
            }
        }
        .frame(width: width, height: width.map { $0 * 1.5 })
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
        .frame(maxWidth: width == nil ? .infinity : width)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: key + String(bridge != nil)) {
            let cachedURL = PanelPunkArtwork.cachedURL(manga, chapter)
            if let cachedURL, let image = PanelPunkArtwork.cachedImage(cachedURL) {
                metadataImage = image
                return
            }
            // Prefer persistent metadata artwork; only contact the reading source
            // when the metadata lookup or image download cannot supply this issue.
            let artworkURL: String?
            if let cachedURL { artworkURL = cachedURL }
            else { artworkURL = await PanelPunkArtwork.cover(manga, chapter: chapter) }
            guard !Task.isCancelled else { return }
            if let artworkURL, let image = await PanelPunkArtwork.image(artworkURL) {
                guard !Task.isCancelled else { return }
                metadataImage = image
                return
            }
            guard !Task.isCancelled else { return }
            page = await PanelPunkIssueCoverLoader.shared.firstPage(chapter: chapter, manga: manga, bridge: bridge)
            // A provider cooldown or a later batch may make artwork available.
            if page == nil {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard !Task.isCancelled else { return }
                if let url = await PanelPunkArtwork.cover(manga, chapter: chapter),
                   let image = await PanelPunkArtwork.image(url), !Task.isCancelled {
                    metadataImage = image
                }
            }
        }
    }
}
