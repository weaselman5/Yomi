import SwiftUI
import WebKit
import StoreKit
import Kingfisher
import AVFoundation

// MARK: - ReaderMode

enum ReaderMode: String, CaseIterable {
    case horizontalRTL  = "Manga (RTL)"
    case horizontalLTR  = "Manhwa (LTR)"
    case verticalScroll = "Webtoon"
    case verticalPaged  = "Paged (Vertical)"
    case continuousRTL  = "Continuous (RTL)"
    case continuousLTR  = "Continuous (LTR)"
}

// MARK: - ChapterReaderView

struct ChapterReaderView: View {
    let manga: Manga
    /// `nil` for a Suwayomi-sourced manga: that backend has no JS plugin, so pages are resolved
    /// over REST from the chapter's own `suwayomi://` path instead (Known Issue #131).
    let bridge: JSBridge?
    let chapters: [Chapter]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase

    @State private var settings = AppSettings.shared
    @State private var shouldRequestReview = false
    @State private var currentChapterIndex: Int
    @State private var pages: [String] = []
    @State private var isLoading = true
    @State private var isReloadingSource = false
    @State private var reloadGeneration = 0
    @State private var batCaveReview = false

    @State private var pageListStatus: [String: String] = [:]
    @State private var failedImageURL: String?
    @State private var errorMessage: String? = nil
    @State private var readerMode: ReaderMode
    @State private var showOverlay = true
    @State private var guidedView = false
    @AppStorage("ppPageTurnSound") private var pageTurnSound = false
    @State private var pageTurnPlayer: AVAudioPlayer?
    @State private var currentPage = 0
    /// The overlay's page slider is being dragged (see `WebtoonReaderView.isScrubbing`).
    @State private var isScrubbing = false
    @State private var sessionStart: Date = Date()
    @State private var discussURL: URL? = nil
    @State private var showDiscussSheet = false
    @State private var sourceURL: URL? = nil
    @State private var showSourceSheet = false
    /// A failed page's "Open in WebView" (A7): the chapter's page in the verify sheet, then every failed page retries.
    @State private var showPageWebView = false
    @State private var failedImageHost: String? = nil
    @State private var failureDetails: [String: String] = [:]
    @State private var showFailureDetails = false
    @State private var showReaderSourcePicker = false
    @State private var showFinishedBanner = false
    @State private var didMarkCurrentChapterRead = false
    @State private var toastMessage: String? = nil
    /// Non-error banner (page menu: "Saved to Photos", "Page copied").
    @State private var infoMessage: String? = nil
    @State private var nextPreload: (chapter: Chapter, pages: [String], sources: [Int]?)? = nil
    /// Source page of each entry in `pages` when a downloaded chapter has tall pages stored as parts (D12); nil = the
    /// same index. Saved progress (`lastPageRead`) is always in source pages.
    @State private var pageSources: [Int]? = nil
    /// Chapters whose shown page list came from `PageListCache` and hasn't been fetched again yet (D12b).
    @State private var cachedListPaths: Set<String> = []
    @State private var isPreloadingNextChapter = false
    @State private var didUpdateTrackerForCurrentChapter = false
    @State private var pagePrefetcher = ReaderPagePrefetcher()
    /// Toolbar quick actions (L3c) change chapters the reader was handed as a `let`: kept here so the bookmark button
    /// and the chapter list show them.
    @State private var bookmarkOverrides: [String: Bool] = [:]
    @State private var markedReadIds: Set<String> = []

    init(manga: Manga, bridge: JSBridge?, chapters: [Chapter], chapterIndex: Int) {
        self.manga = manga
        self.bridge = bridge
        self.chapters = chapters
        _currentChapterIndex = State(initialValue: chapterIndex)
        let modeString = AppSettings.shared.readerMode
        var initialMode = ReaderMode(rawValue: modeString) ?? .horizontalLTR
        // A mode picked in the reader for this title wins (v34, synced); only without one does the webtoon-tag
        // guess apply (J2K). One primary-key read.
        if let saved = (try? MangaQueries.readerMode(mangaId: manga.id)).flatMap(ReaderMode.init(rawValue:)) {
            initialMode = saved
        } else if AppSettings.shared.autoWebtoonFromTags {
            let webtoonTags = ["webtoon", "long strip", "manhwa", "manhua"]
            let genres = manga.genres.map { $0.lowercased() }
            if webtoonTags.contains(where: { tag in genres.contains(where: { $0.contains(tag) }) }) {
                initialMode = .verticalScroll
            }
        }
        _readerMode = State(initialValue: initialMode)
    }

    // MARK: - Computed

    private var activeChapter: Chapter { chapters[currentChapterIndex] }
    private func cacheKey(for chapter: Chapter) -> PageListCache.Key {
        .init(sourceId: manga.sourceId, chapterId: chapter.id, path: chapter.path)
    }

    private var canReloadSource: Bool { !manga.isLocal && !isLoading && !isReloadingSource }

    private var hasPrevChapter: Bool { currentChapterIndex > 0 }
    private var hasNextChapter: Bool { currentChapterIndex < chapters.count - 1 }
    private var isActiveBookmarked: Bool { bookmarkOverrides[activeChapter.id] ?? activeChapter.isBookmarked }

    /// `chapters` with the toolbar's bookmark / mark-read changes, for the overlay's chapter list.
    private var shownChapters: [Chapter] {
        guard !bookmarkOverrides.isEmpty || !markedReadIds.isEmpty else { return chapters }
        return chapters.map { ch in
            var c = ch
            if let b = bookmarkOverrides[ch.id] { c.isBookmarked = b }
            if markedReadIds.contains(ch.id) { c.isRead = true }
            return c
        }
    }

    /// Only continuous-scroll modes get the seamless in-scroll chapter-boundary transition —
    /// paged modes keep the explicit tap-to-advance flow via the overlay's Next button.
    private var isContinuousReaderMode: Bool {
        switch readerMode {
        case .verticalScroll, .continuousRTL, .continuousLTR: return true
        default: return false
        }
    }

    private var isBatCave: Bool {
        guard let host = sourceURL?.host?.lowercased() else { return false }
        return host == "batcave.biz" || host.hasSuffix(".batcave.biz")
    }

    @ViewBuilder private var batCaveRecovery: some View {
        if isBatCave && (showOverlay || batCaveReview || errorMessage != nil) && !isLoading {
            VStack(spacing: 8) {
                if isReloadingSource {
                    ProgressView("Refreshing page…")
                } else if batCaveReview {
                    Text("Is page \(sourcePage(currentPage) + 1) readable?").font(.subheadline)
                    HStack {
                        Button("Looks right") { batCaveReview = false }
                        Button("Still scrambled") { showPageWebView = true }
                    }
                    .buttonStyle(.bordered)
                    Button("Retry page") { Task { await reloadFromSource() } }
                } else {
                    Button("Verify BatCave") { showPageWebView = true }
                        .disabled(!canReloadSource)
                }
            }
            .font(.footnote.weight(.semibold))
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .padding(.top, 104)
        }
    }

    // MARK: - Body

    @State private var useNativeReader = false

    private var websiteIssue: URL? {
        guard !useNativeReader, !manga.isLocal, !activeChapter.isDownloaded,
              let url = KeiyoushiMapping.chapterWebURL(from: activeChapter.path),
              BatCaveSiteReader.accepts(url) else { return nil }
        return url
    }

    var body: some View {
        if let url = websiteIssue {
            // Do not start the native downloader or save a fictitious page position.
            BatCaveSiteReader(issue: url, manga: manga, chapter: activeChapter, incognito: settings.isIncognito,
                              close: { dismiss() }, native: { useNativeReader = true })
                .id(activeChapter.id)
        } else {
            nativeReader
        }
    }

    private var nativeReader: some View {
        ZStack {
            ReaderBackdrop.base(settings.readerBackground).ignoresSafeArea()

            #if DEBUG
            // UI tests (perf gates, S179) read the page on screen here: "page/pages", "loading" until pages arrive.
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier("reader.mangaPage")
                .accessibilityValue(pages.isEmpty ? "loading" : "\(currentPage + 1)/\(pages.count)")
            #endif

            // Tap-to-hide chrome — sits behind all reader content so
            // scroll/pinch gestures on the reader views still take priority.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { showOverlay.toggle() }

            if isLoading {
                ProgressView()
                    .tint(ReaderBackdrop.isLight(settings.readerBackground) ? .black : .white)
            } else if let error = errorMessage {
                Text(error)
                    .foregroundStyle(ReaderBackdrop.isLight(settings.readerBackground) ? .black : .white)
                    .multilineTextAlignment(.center)
                    .padding()
            } else if !pages.isEmpty {
                if guidedView {
                    GuidedComicReader(pages: pages, currentPage: $currentPage, showOverlay: $showOverlay)
                } else {
                switch readerMode {
                case .horizontalRTL:
                    MangaReaderView(
                        pages: pages,
                        currentPage: $currentPage,
                        showOverlay: $showOverlay,
                        isRTL: true,
                        onPageTurn: playPageTurn
                    )
                case .horizontalLTR:
                    MangaReaderView(
                        pages: pages,
                        currentPage: $currentPage,
                        showOverlay: $showOverlay,
                        isRTL: false,
                        onPageTurn: playPageTurn
                    )
                case .verticalScroll:
                    WebtoonReaderView(
                        pages: pages,
                        chapterKey: activeChapter.id,
                        currentPage: $currentPage,
                        showOverlay: $showOverlay,
                        isScrubbing: isScrubbing,
                        nextChapter: nextPreload?.chapter,
                        nextPages: nextPreload?.pages ?? [],
                        boundaryTitles: nextPreload.map { (activeChapter.name, $0.chapter.name) },
                        onNeedsNextChapterPreload: preloadNextChapterIfNeeded,
                        onCrossedIntoNextChapter: { crossIntoPreloadedChapter(atLocalIndex: $0) }
                    )
                case .verticalPaged:
                    VerticalPagedReaderView(
                        pages: pages,
                        currentPage: $currentPage,
                        showOverlay: $showOverlay,
                        onPageTurn: playPageTurn
                    )
                case .continuousRTL:
                    ContinuousHorizontalReaderView(
                        pages: pages,
                        currentPage: $currentPage,
                        showOverlay: $showOverlay,
                        isRTL: true,
                        isScrubbing: isScrubbing,
                        nextChapter: nextPreload?.chapter,
                        nextPages: nextPreload?.pages ?? [],
                        boundaryTitles: nextPreload.map { (activeChapter.name, $0.chapter.name) },
                        onNeedsNextChapterPreload: preloadNextChapterIfNeeded,
                        onCrossedIntoNextChapter: { crossIntoPreloadedChapter(atLocalIndex: $0) }
                    )
                case .continuousLTR:
                    ContinuousHorizontalReaderView(
                        pages: pages,
                        currentPage: $currentPage,
                        showOverlay: $showOverlay,
                        isRTL: false,
                        isScrubbing: isScrubbing,
                        nextChapter: nextPreload?.chapter,
                        nextPages: nextPreload?.pages ?? [],
                        boundaryTitles: nextPreload.map { (activeChapter.name, $0.chapter.name) },
                        onNeedsNextChapterPreload: preloadNextChapterIfNeeded,
                        onCrossedIntoNextChapter: { crossIntoPreloadedChapter(atLocalIndex: $0) }
                    )
                }
                }
            }

            if showFinishedBanner {
                chapterFinishedBanner
            }

            ReaderOverlayView(
                manga: manga,
                chapter: activeChapter,
                currentChapterIndex: currentChapterIndex,
                chapters: shownChapters,
                currentPage: $currentPage,
                totalPages: pages.count,
                readerMode: $readerMode,
                showOverlay: $showOverlay,
                showPageNumber: true,
                discussURL: discussURL,
                sourceURL: sourceURL,
                hasPrevChapter: hasPrevChapter,
                hasNextChapter: hasNextChapter,
                onDismiss: { dismiss() },
                onDiscuss: { showDiscussSheet = true },
                onViewSource: { showSourceSheet = true },
                onPrevChapter: { navigateToChapter(currentChapterIndex - 1) },
                onNextChapter: { navigateToChapter(currentChapterIndex + 1) },
                onJumpToChapter: { navigateToChapter($0) },
                isBookmarked: isActiveBookmarked,
                onToggleBookmark: toggleBookmark,
                onMarkPreviousRead: markPreviousRead,
                currentPageURL: pages.indices.contains(currentPage) ? pages[currentPage] : nil,
                onScrubbingChanged: { isScrubbing = $0 }
            )
            if showOverlay && !pages.isEmpty && !isLoading {
                VStack {
                    Spacer()
                    Button {
                        guidedView.toggle()
                        showOverlay = false
                    } label: {
                        Label(guidedView ? "Full Page" : "Guided View", systemImage: "viewfinder")
                            .font(.subheadline.weight(.semibold))
                            .padding(12)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 110)
                }
            }
        }
        .overlay(alignment: .top) { batCaveRecovery }
        .onChange(of: activeChapter.id) { _, _ in batCaveReview = false }
        .onChange(of: currentPage) { _, _ in batCaveReview = false }
        .environment(\.readerCanOpenWebView, sourceURL != nil)
        .onReceive(NotificationCenter.default.publisher(for: PageRetry.openWebViewNote)) { _ in showPageWebView = true }
        .navigationBarHidden(true)
        .swipeBackEnabled()
        .navigationBarStaysHidden(true)   // #206: opened while a search was active
        .statusBarHidden(!showOverlay)
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .tabBar)
        .yomiToast($toastMessage)
        .yomiToast($infoMessage, isError: false)
        .onReceive(NotificationCenter.default.publisher(for: ReaderPageActions.toast)) { infoMessage = $0.object as? String }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = settings.keepScreenOn
            sessionStart = Date()
            preparePageTurn()
        }
        .onChange(of: pageTurnSound) { _, enabled in
            if enabled { preparePageTurn() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            pagePrefetcher.stop()
            PageShapes.save()
            PageLooks.save()

            let incognito = AppSettings.shared.isIncognito

            // Mark as read if reached last page, or read ≥80% of a multi-page chapter
            let readProgress = pages.isEmpty ? 0.0 : Double(currentPage + 1) / Double(pages.count)
            if !incognito && !pages.isEmpty && (currentPage == pages.count - 1 || (pages.count > 1 && readProgress >= 0.8)) {
                markChapterRead()
            }

            // No pages = the chapter never loaded (offline, Cloudflare, source error): saving would overwrite the
            // real position with page 0 — S141 lost "Chapter 1 · 55%, page 21" this way.
            guard !incognito, !pages.isEmpty else { return }

            let elapsed = takeReadingSeconds()
            let progress = pages.isEmpty ? 0.0 : Double(currentPage + 1) / Double(pages.count)
            let cid = activeChapter.id
            let page = sourcePage(currentPage)
            if pages.indices.contains(currentPage) {
                PanelPunkReadingPreview.save(id: manga.id, chapterId: cid, chapterName: activeChapter.name, page: page + 1, url: pages[currentPage])
            }
            Task {
                await Task.detached {
                    try? ChapterQueries.updateProgress(id: cid, progress: progress, addingSeconds: elapsed, lastPageRead: page)
                }.value
                NotificationCenter.default.post(name: .panelPunkReadingSaved, object: nil)
            }
        }
        // S182 (PacoDealer's phone): the exit save above never runs when Yomi is closed from the app switcher or by iOS while
        // a chapter is open, so reopening it started at page 1. Save the position each time Yomi goes to the background.
        .onChange(of: scenePhase) { _, phase in
            // Time spent in the background isn't reading (S189 audit #10): the clock restarts on return.
            if phase == .active { sessionStart = Date() }
            if phase == .background { PageShapes.save(); PageLooks.save() }   // S182: a kill skips onDisappear
            guard phase == .background, !AppSettings.shared.isIncognito, !pages.isEmpty else { return }
            let elapsed = takeReadingSeconds()
            let progress = Double(currentPage + 1) / Double(pages.count)
            let cid = activeChapter.id
            let page = sourcePage(currentPage)
            if pages.indices.contains(currentPage) {
                PanelPunkReadingPreview.save(id: manga.id, chapterId: cid, chapterName: activeChapter.name, page: page + 1, url: pages[currentPage])
            }
            Task {
                await Task.detached {
                    try? ChapterQueries.updateProgress(id: cid, progress: progress, addingSeconds: elapsed, lastPageRead: page)
                }.value
                NotificationCenter.default.post(name: .panelPunkReadingSaved, object: nil)
            }
        }
        // Pages ahead load before they're reached (S161): on every page change, a new page list, the next chapter's list.
        // Changing the mode in the reader remembers it for this title (A3, S209).
        .onChange(of: readerMode) { _, mode in
            let mangaId = manga.id, raw = mode.rawValue
            Task.detached(priority: .utility) { try? MangaQueries.setReaderMode(raw, mangaId: mangaId) }
        }
        .onChange(of: pages) { prefetchAhead() }
        .onReceive(NotificationCenter.default.publisher(for: PageRetry.diagnosticNote)) { note in
            if let url = note.object as? String, pages.contains(url) {
                failedImageURL = url
                failedImageHost = URL(string: url)?.host() ?? "Unavailable"
                failureDetails = note.userInfo as? [String: String] ?? [:]
            }
        }
        .onChange(of: currentChapterIndex) { _, _ in
            failedImageHost = nil
            failedImageURL = nil
            failureDetails = [:]
        }
        .onReceive(NotificationCenter.default.publisher(for: PageRetry.pageFailed)) { note in
            if let url = note.object as? String {
                if pages.contains(url) {
                    failedImageHost = URL(string: url)?.host() ?? "Unavailable"
                }
                refreshCachedList(afterFailing: url)
            }
        }
        .onChange(of: nextPreload?.pages ?? []) { prefetchAhead() }
        .onChange(of: currentPage) { _, newPage in
            prefetchAhead()
            if pages.count > 0 { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            // #264: the banner is the paged modes' Next button, so it waits for the last page. Continuous modes
            // never show it (their chapter boundary card does the job; tall strip pages made it pop up mid-read).
            if !guidedView && !isContinuousReaderMode && pages.count > 0 && newPage == pages.count - 1 {
                withMotion(.spring(duration: 0.4)) { showFinishedBanner = true }
            }
            if !AppSettings.shared.isIncognito && pages.count > 0 && newPage >= pages.count - 2 {
                markChapterRead()
                if AppSettings.shared.trackerAutoUpdate && !didUpdateTrackerForCurrentChapter {
                    didUpdateTrackerForCurrentChapter = true
                    let mangaTitle = manga.trackingTitle ?? manga.title
                    let finished = activeChapter.chapterNumber
                    let mangaId = manga.id
                    Task {
                        // Never lower the tracker's count, never send 0 for an unnumbered chapter (S189 #2).
                        guard let chapNum = TrackerProgress.count(
                            finished: finished, highestRead: TrackerProgress.highestReadManga(mangaId: mangaId)) else { return }
                        for tracker in TrackerManager.loggedInTrackers {
                            if let trackerId = await tracker.searchManga(title: mangaTitle) {
                                await tracker.updateMangaProgress(trackerId: trackerId, chaptersRead: chapNum)
                            }
                        }
                    }
                }
            }
        }
        .task { await loadPages() }
        .task(id: activeChapter.id) {
            let path = activeChapter.path
            sourceURL = nil
            discussURL = nil
            // No bridge means a Suwayomi-sourced chapter: neither a discussion URL nor a plugin
            // BASE_URL exists to resolve, so both icons stay hidden.
            guard let b = bridge else {
                discussURL = nil
                // Keiyoushi chapters have no JS bridge but do have a page on the site (A7: "Open in WebView").
                sourceURL = KeiyoushiMapping.chapterWebURL(from: path)
                return
            }
            let discuss = await Task.detached(priority: .background) {
                b.getDiscussionURL(chapterPath: path)
            }.value
            let source = await Task.detached(priority: .background) {
                b.resolveSourceURL(path: path)
            }.value
            // The chapter changed while these resolved: its own task sets them (S190 concurrency review).
            guard !Task.isCancelled, activeChapter.path == path else { return }
            discussURL = discuss
            sourceURL = source
        }
        .sheet(isPresented: $showDiscussSheet) {
            if let url = discussURL {
                DiscussWebSheet(url: url)
            }
        }
        .sheet(isPresented: $showSourceSheet) {
            if let url = sourceURL {
                CFBypassView(initialURL: url.absoluteString, isWebsite: true, cookieJar: bridge?.cookieJar) {
                    bridge?.clearCFBlock()
                    if canReloadSource { Task { await reloadFromSource() } }
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if showOverlay && !isLoading {
                Button {
                    showFailureDetails = true
                } label: {
                    Label("Reader Diagnostics", systemImage: failedImageHost == nil ? "info.circle" : "exclamationmark.triangle")
                        .labelStyle(.iconOnly)
                        .font(.caption).padding(10)
                        .background(.regularMaterial, in: Capsule())
                }.padding(.top, 64).padding(.trailing, 12)
            }
        }
        .sheet(isPresented: $showFailureDetails) {
            NavigationStack {
                Form {
                    Section("Source and cache") {
                        let fields = diagnosticFields
                        ForEach(fields.indices, id: \.self) { index in
                            LabeledContent(fields[index].label, value: fields[index].value)
                        }
                    }
                    Section("Share diagnostics") {
                        Button {
                            UIPasteboard.general.string = diagnosticFields.map {
                                "\($0.label): \($0.value)"
                            }.joined(separator: "\n")
                        } label: {
                            Label("Copy Diagnostics", systemImage: "doc.on.doc")
                        }
                        Text("Review paths before sharing; query strings and URL credentials are omitted. The response body is not captured.")
                    }
                    Section("Recovery") {
                        Button("Reload from Source") {
                            showFailureDetails = false
                            Task { await reloadFromSource() }
                        }
                        .disabled(!canReloadSource)
                        Button("Retry pages") { PageRetry.retryAll(); showFailureDetails = false }
                        Button("Find Another Source") { showFailureDetails = false; showReaderSourcePicker = true }
                        Button("Return to comic details") { showFailureDetails = false; dismiss() }
                    }
                }
                .navigationTitle("Reader Diagnostics")
                .toolbar { ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showFailureDetails = false }
                } }
            }
        }
        .sheet(isPresented: $showReaderSourcePicker) {
            NavigationStack { MigrateSourcePickerView(oldManga: manga) }
        }
        .sheet(isPresented: $showPageWebView) {
            if let url = sourceURL {
                // Website mode: Done is always there and copies the site's cookies (a solved check, a login) to the
                // plugin and to the store page images are fetched with.
                CFBypassView(initialURL: url.absoluteString, isWebsite: true, cookieJar: bridge?.cookieJar) {
                    bridge?.clearCFBlock()
                    if canReloadSource { Task { await reloadFromSource() } }
                }
            }
        }
        .onChange(of: shouldRequestReview) { _, should in
            if should { requestReview(); shouldRequestReview = false }
        }
    }

    // MARK: - Toolbar quick actions (L3c)

    private var diagnosticFields: [(label: String, value: String)] {
        let path = activeChapter.path
        let ref = KeiyoushiMapping.chapterRef(from: path)
        let resolvedSource = ref.map { KeiyoushiMapping.sourcePrefix + $0.sourceId } ?? manga.sourceId
        let page = failedImageURL ?? (pages.indices.contains(currentPage) ? pages[currentPage] : nil)
        let address = page.flatMap(URL.init(string:))
        let chapterURL = sourceURL?.absoluteString ?? ref?.url ?? path
        let chapterPath = URLComponents(string: chapterURL)?.percentEncodedPath
        let imageCache: String
        if let address, address.isFileURL {
            imageCache = "Local file"
        } else if let address, let page {
            switch ImageCache.default.imageCachedType(forKey: PageNames.cacheKey(page) ?? address.cacheKey) {
            case .memory: imageCache = "Memory"
            case .disk: imageCache = "Disk"
            case .none: imageCache = "Miss"
            }
        } else {
            imageCache = "No image URL"
        }
        return [
            ("Library source", SourceStatus.sourceName(manga.sourceId)),
            ("Chapter source", SourceStatus.sourceName(resolvedSource)),
            ("Chapter source ID", resolvedSource),
            ("Source host", sourceURL?.host() ?? URL(string: chapterURL)?.host() ?? "Unavailable"),
            ("Chapter path", address?.isFileURL == true && manga.isLocal ? "Local archive" : chapterPath ?? "Unavailable"),
            ("Page list", pageListStatus[activeChapter.id] ?? "Unavailable"),
            ("Page count", String(pages.count)),
            ("Image route", KeiyoushiBridge.isBridgeImage(address) ? "Keiyoushi image bridge" : address?.scheme ?? "Unavailable"),
            ("Image host", address?.host() ?? "Unavailable"),
            ("Image cache", imageCache)
        ] + failureDetails.keys.sorted().compactMap { label in
            failureDetails[label].map { (label, $0) }
        }
    }

    private func toggleBookmark() {
        let id = activeChapter.id, mangaId = manga.id, bookmarked = !isActiveBookmarked
        bookmarkOverrides[id] = bookmarked
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        infoMessage = bookmarked ? String(localized: "Chapter bookmarked") : String(localized: "Bookmark removed")
        Task.detached { try? ChapterQueries.setBookmarked(chapterIds: [id], mangaId: mangaId, bookmarked: bookmarked) }
    }

    /// Every chapter before this one (reading order), like the detail screen's "Mark previous". Only unread ones are
    /// written: `setReadBatch` stamps `readAt`, and chapters already read keep their real read date.
    private func markPreviousRead() {
        let ids = shownChapters[..<currentChapterIndex].filter { !$0.isRead }.map(\.id), mangaId = manga.id
        guard !ids.isEmpty else { infoMessage = String(localized: "Earlier chapters are already read"); return }
        markedReadIds.formUnion(ids)
        infoMessage = ids.count == 1 ? "1 chapter marked as read" : "\(ids.count) chapters marked as read"
        Task.detached { try? ChapterQueries.setReadBatch(chapterIds: ids, mangaId: mangaId, isRead: true) }
    }

    // MARK: - Chapter Finished Banner

    @ViewBuilder private var chapterFinishedBanner: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.title3)
                Text(hasNextChapter ? "Chapter finished" : "All caught up!")
                    .font(.subheadline).fontWeight(.medium)
                    .foregroundStyle(.primary)
                Spacer()
                if hasNextChapter {
                    Button {
                        navigateToChapter(currentChapterIndex + 1)
                    } label: {
                        Label("Next", systemImage: "chevron.right")
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline).fontWeight(.semibold)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
            .padding(.horizontal, 16)
            .padding(.bottom, 36)
        }
        .transition(Motion.slide(.bottom))
        .onAppear {
            Task {
                try? await Task.sleep(for: .seconds(5))
                withMotion(.easeOut(duration: 0.25)) { showFinishedBanner = false }
            }
        }
    }

    // MARK: - Mark as Read

    private func markChapterRead() {
        guard !didMarkCurrentChapterRead else { return }
        didMarkCurrentChapterRead = true
        let cid = activeChapter.id
        let mid = activeChapter.mangaId
        let wasDownloaded = activeChapter.isDownloaded
        let deleteAfterReading = AppSettings.shared.deleteDownloadAfterReading
        Task.detached {
            do {
                try ChapterQueries.markRead(id: cid, mangaId: mid)
            } catch {
                print("markChapterRead error: \(error)")
                await MainActor.run {
                    toastMessage = String(localized: "Couldn't save read status")
                    YomiHaptics.error()
                }
            }
            // Auto-delete download after finishing a downloaded chapter
            if wasDownloaded && deleteAfterReading {
                let dir = FileManager.default
                    .urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Downloads/\(mid)/\(cid)")
                try? FileManager.default.removeItem(at: dir)
                try? DownloadQueries.markNotDownloaded(chapterId: cid)
            }
            await MainActor.run {
                if AppSettings.shared.recordChapterRead() {
                    self.shouldRequestReview = true
                }
            }
        }
    }

    // MARK: - Chapter boundary preload (continuous/webtoon modes only)
    //
    // Tachimanga-style seamless transition: as the user nears the end of a chapter, fetch the
    // next chapter's pages in the background and hand them to the reader view, which appends a
    // boundary card + those pages directly into the same scroll content. When the user scrolls
    // past the boundary, `crossIntoPreloadedChapter` swaps ChapterReaderView's state (chapter
    // index, active `pages`, progress bookkeeping) without touching the scroll view at all — the
    // content the user is already looking at doesn't move, only its meaning changes.

    private func prefetchAhead() {
        pagePrefetcher.update(pages: pages, current: currentPage, nextChapterPages: nextPreload?.pages ?? [])
    }

    private func preloadNextChapterIfNeeded() {
        guard isContinuousReaderMode, hasNextChapter, nextPreload == nil, !isPreloadingNextChapter else { return }
        let next = chapters[currentChapterIndex + 1]

        // Prefer local files first, exactly like loadPages() does — otherwise every
        // chapter-boundary preload for a downloaded (offline-read) chapter burns the full
        // network timeout below trying and failing to reach the network, silently degrading
        // the seamless-crossing feature for the offline case it matters most in. See #90.
        if next.isDownloaded, let local = DownloadManager.shared.localPages(for: next) {
            pageListStatus[next.id] = "Offline download"
            nextPreload = (next, local.urls.map(\.absoluteString), local.sourcePages)
            return
        }

        isPreloadingNextChapter = true
        let key = cacheKey(for: next)
        let path = key.path
        let b = bridge

        // SOURCE._fetchSync (JSBridge.swift) blocks synchronously on a DispatchSemaphore with no
        // timeout — fine for a foreground chapter load the user is already waiting on, but this
        // preload is opportunistic and silent. A slow/rate-limited/Cloudflare-challenged source
        // must not be allowed to tie things up indefinitely just because the user kept scrolling.
        // The race below only bounds how long we WAIT for a result — cancelAll() can't preempt the
        // underlying blocking call itself, so a truly stuck fetch still burns one background thread
        // until it eventually resolves; it just no longer holds up the preload state machine.
        Task {
            let result: (pages: [String], fromCache: Bool)? = await withTaskGroup(of: (pages: [String], fromCache: Bool)?.self) { group in
                group.addTask { await Self.readerPages(bridge: b, key: key) }
                group.addTask {
                    try? await Task.sleep(for: .seconds(12))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard isPreloadingNextChapter, nextPreload == nil,
                  hasNextChapter, chapters[currentChapterIndex + 1].id == next.id else { return }
            if let result, !result.pages.isEmpty {
                pageListStatus[next.id] = result.fromCache ? "Cache hit" : "Fetched from source"
                nextPreload = (next, result.pages, nil)
                if result.fromCache { cachedListPaths.insert(path) }
            }
            isPreloadingNextChapter = false
        }
    }

    /// Seconds read since the last save, and the clock restarts — every save adds only its own share (S190).
    private func takeReadingSeconds() -> Int {
        let elapsed = Int(Date().timeIntervalSince(sessionStart))
        sessionStart = Date()
        return elapsed
    }

    private func crossIntoPreloadedChapter(atLocalIndex idx: Int) {
        guard let preload = nextPreload,
              hasNextChapter, preload.chapter.id == chapters[currentChapterIndex + 1].id else { return }

        // Close out the chapter being left, same bookkeeping navigateToChapter does explicitly.
        let leavingElapsed = takeReadingSeconds()
        let leavingProgress = pages.isEmpty ? 0.0 : Double(currentPage + 1) / Double(pages.count)
        let leavingId = activeChapter.id
        let leavingPage = sourcePage(currentPage)
        if !AppSettings.shared.isIncognito {
            Task.detached {
                try? ChapterQueries.updateProgress(id: leavingId, progress: leavingProgress, addingSeconds: leavingElapsed, lastPageRead: leavingPage)
            }
        }
        markChapterRead()

        currentChapterIndex += 1
        pages = preload.pages
        pageSources = preload.sources
        currentPage = min(idx, max(pages.count - 1, 0))
        nextPreload = nil
        didMarkCurrentChapterRead = false
        didUpdateTrackerForCurrentChapter = false
        sessionStart = Date()
    }

    // MARK: - Navigation

    private func navigateToChapter(_ index: Int) {
        showFinishedBanner = false
        didMarkCurrentChapterRead = false
        didUpdateTrackerForCurrentChapter = false
        nextPreload = nil
        isPreloadingNextChapter = false

        let elapsed = takeReadingSeconds()
        let progress = pages.isEmpty ? 0.0 : Double(currentPage + 1) / Double(pages.count)
        let cid = activeChapter.id
        let page = sourcePage(currentPage)
        if !AppSettings.shared.isIncognito, !pages.isEmpty {   // see the exit save: empty = never loaded
            Task.detached {
                try? ChapterQueries.updateProgress(id: cid, progress: progress, addingSeconds: elapsed, lastPageRead: page)
            }
        }

        currentChapterIndex = index
        pages = []
        pageSources = nil
        isLoading = true
        errorMessage = nil
        currentPage = 0
        sessionStart = Date()

        // A downloaded chapter opens from its files, offline too (it went to the network before D12).
        if chapters[index].isDownloaded, let local = DownloadManager.shared.localPages(for: chapters[index]) {
            pageListStatus[chapters[index].id] = "Offline download"
            pages = local.urls.map(\.absoluteString)
            pageSources = local.sourcePages
            isLoading = false
            resumeSavedPage()
            return
        }

        let key = cacheKey(for: chapters[index])
        let path = key.path
        let b = bridge
        Task {
            let result = await Self.readerPages(bridge: b, key: key)
            // A second, faster navigateToChapter() call (rapid double-tap, or two picks from
            // the Chapters sheet in quick succession) may have already moved past `index` by
            // the time this resolves — applying it now would overwrite the newer chapter's
            // pages with a stale result. See finding #88.
            guard currentChapterIndex == index, !Task.isCancelled else { return }
            pageListStatus[chapters[index].id] = result.fromCache ? "Cache hit" : result.pages.isEmpty ? "Source returned no pages" : "Fetched from source"
            pages = result.pages
            if result.fromCache { cachedListPaths.insert(path) }
            isLoading = false
            if result.pages.isEmpty {
                errorMessage = await Self.localArchiveError(path: path) ?? String(localized: "No pages found.")
            } else {
                resumeSavedPage()
            }
        }
    }

    /// Why a local chapter has no pages ("password-protected", "a 7z method Yomi doesn't read"…) — `fetchPages` only
    /// returns pages, so on failure ask once more for the error (S175; before, every case said "No pages found").
    private static func localArchiveError(path: String) async -> String? {
        guard path.hasPrefix(LocalLibrary.mangaScheme) else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> String? in
            do { _ = try LocalLibrary.pageURLs(chapterPath: path); return nil }
            catch { return error.localizedDescription }
        }.value
    }

    /// A stale cached list gets one automatic refresh. Leave the current pages visible if that fails.
    private func refreshCachedList(afterFailing url: String) {
        let chapter: Chapter
        if !isReloadingSource, pageSources == nil, pages.contains(url) {
            chapter = activeChapter
        } else if let preload = nextPreload, preload.pages.contains(url) {
            chapter = preload.chapter
        } else { return }
        guard cachedListPaths.remove(chapter.path) != nil else { return }
        let key = cacheKey(for: chapter)
        let revision = reloadGeneration
        Task {
            let result = await Self.readerPages(bridge: bridge, key: key, bypassCache: true)
            guard !result.pages.isEmpty, reloadGeneration == revision else { return }
            if activeChapter.id == chapter.id, !isReloadingSource {
                pageListStatus[chapter.id] = "Refetched from source"
                if result.pages != pages {
                    currentPage = min(currentPage, result.pages.count - 1)
                    pages = result.pages
                }
            } else if nextPreload?.chapter.id == chapter.id {
                pageListStatus[chapter.id] = "Refetched from source"
                nextPreload = (chapter, result.pages, nil)
            }
        }
    }

    private func reloadFromSource() async {
        guard canReloadSource else { return }
        isReloadingSource = true
        reloadGeneration += 1
        defer { isReloadingSource = false }
        let chapter = activeChapter
        let key = cacheKey(for: chapter)
        let checkingBatCave = isBatCave
        let position = sourcePage(currentPage)
        let result = await Self.readerPages(bridge: bridge, key: key, bypassCache: true,
                                            requiredPage: checkingBatCave ? position : nil)
        guard !Task.isCancelled, activeChapter.id == chapter.id else { return }
        if checkingBatCave && !result.pages.indices.contains(position) {
            pageListStatus[chapter.id] = "Requested page unavailable"
            infoMessage = "BatCave didn’t return page \(position + 1). Kept existing pages."
            return
        }
        guard !result.pages.isEmpty else {
            pageListStatus[chapter.id] = "Reload failed · kept existing pages"
            infoMessage = String(localized: "The source returned no pages.")
            return
        }
        let restorePage = sourcePage(currentPage)
        guard !checkingBatCave || restorePage == position else { return }
        let previousPages = pages
        pagePrefetcher.stop()
        isLoading = true
        for page in Set(previousPages + result.pages) {
            guard let url = URL(string: page), !url.isFileURL else { continue }
            var requestURL = URLComponents(url: url, resolvingAgainstBaseURL: false)
            requestURL?.fragment = nil
            URLCache.shared.removeCachedResponse(for: URLRequest(url: requestURL?.url ?? url))
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                ImageCache.default.removeImage(forKey: PageNames.cacheKey(page) ?? url.cacheKey) {
                    continuation.resume()
                }
            }
        }
        guard activeChapter.id == chapter.id else { return }
        cachedListPaths.remove(chapter.path)
        pageListStatus[chapter.id] = "Reloaded from source"
        failedImageHost = nil
        failedImageURL = nil
        failureDetails = [:]
        errorMessage = nil
        pageSources = nil
        currentPage = min(restorePage, result.pages.count - 1)
        pages = result.pages
        isLoading = false
        batCaveReview = checkingBatCave
        prefetchAhead()
    }

    // MARK: - Page Source

    /// Resolves a chapter's page URLs from whichever backend the manga came from.
    ///
    /// The JS-plugin path stays on a detached task — `SOURCE._fetchSync` blocks its thread on a
    /// `DispatchSemaphore` and must never run on MainActor. The Suwayomi path is ordinary async
    /// `URLSession` work and needs no hop. So is the Keiyoushi path: the extension runs in the embedded JVM
    /// and pages come back as `http://127.0.0.1:<port>/image/<id>` URLs served by the on-device bridge.
    static func fetchPages(bridge: JSBridge?, path: String) async -> [String] {
        await fetchPagesReportingCloudflare(bridge: bridge, path: path).pages
    }

    /// `fetchPages`, plus the address a Cloudflare check blocked when that is why the list came back empty (A5).
    static func fetchPagesReportingCloudflare(bridge: JSBridge?, path: String) async -> (pages: [String], cloudflare: URL?) {
        if path.hasPrefix(LocalLibrary.mangaScheme) {
            // A CBZ is unpacked into Caches on first open — off the main actor (S148).
            let pages = await Task.detached(priority: .userInitiated) {
                ((try? LocalLibrary.pageURLs(chapterPath: path)) ?? []).map(\.absoluteString)
            }.value
            return (pages, nil)
        }
        if SuwayomiService.chapterRef(from: path) != nil {
            return ((try? await SuwayomiService.shared.fetchPageURLs(chapterPath: path)) ?? [], nil)
        }
        if let ref = KeiyoushiMapping.chapterRef(from: path) {
            // Twice: the first call after a launch once lost its reply on device ("Socket closed", S144).
            var pages: [KeiyoushiPage] = []
            var cloudflare: URL?
            for _ in 0..<2 where pages.isEmpty && cloudflare == nil {
                do {
                    pages = try await KeiyoushiBridge.shared.pages(sourceId: ref.sourceId, chapterURL: ref.url,
                                                                   chapterName: ref.name)
                } catch {
                    // The bridge reports a Cloudflare challenge as "CLOUDFLARE:<url>" (MangaDetailView reads it too).
                    let message = error.localizedDescription
                    if message.hasPrefix("CLOUDFLARE:") { cloudflare = URL(string: String(message.dropFirst(11))) }
                }
            }
            let urls = pages.sorted { $0.index < $1.index }.compactMap { page -> String? in
                if let image = page.imageUrl, !image.isEmpty { return image }
                return page.url
            }
            return (urls, urls.isEmpty ? cloudflare : nil)
        }
        guard let bridge else { return ([], nil) }
        return await Task.detached(priority: .userInitiated) {
            bridge.clearCFBlock()   // this call's block only, not one left by an earlier request
            let pages = bridge.getPageList(chapterPath: path)
            return (pages, pages.isEmpty ? bridge.cfBlockedURL.flatMap(URL.init(string:)) : nil)
        }.value
    }

    /// Cached lists are scoped to the selected source, and keep the original, untagged URLs.
    static func readerPages(bridge: JSBridge?, key: PageListCache.Key,
                            bypassCache: Bool = false, requiredPage: Int? = nil) async -> (pages: [String], fromCache: Bool) {
        let path = key.path
        let chapterSource = KeiyoushiMapping.chapterRef(from: path)?.sourceId
        if KeiyoushiMapping.isKeiyoushiSourceId(key.sourceId) {
            guard chapterSource == KeiyoushiMapping.mihonSourceId(key.sourceId) else { return ([], false) }
        } else if chapterSource != nil {
            return ([], false)
        }
        if !bypassCache,
           let kept = await Task.detached(priority: .userInitiated, operation: { PageListCache.pages(for: key) }).value {
            return (PageNames.scoped(kept, to: key), true)
        }
        var (fetched, cloudflare) = await fetchPagesReportingCloudflare(bridge: bridge, path: path)
        if fetched.isEmpty, let cloudflare,
           await CFBypassManager.autoBypass(url: cloudflare, cookieJar: bridge?.cookieJar) {
            bridge?.clearCFBlock()
            fetched = await fetchPages(bridge: bridge, path: path)
        }
        if let requiredPage, !fetched.indices.contains(requiredPage) { return ([], false) }
        let rawPages = fetched
        await Task.detached(priority: .utility) { PageListCache.store(rawPages, for: key) }.value
        return (PageNames.scoped(rawPages, to: key), false)
    }

    // MARK: - Page numbers

    /// The source page of local page `index` — what progress is saved as.
    private func sourcePage(_ index: Int) -> Int {
        guard let pageSources, pageSources.indices.contains(index) else { return index }
        return pageSources[index]
    }

    /// The first local page of source page `page` (its top part when split).
    nonisolated static func localPage(forSource page: Int, in sources: [Int]?) -> Int {
        guard let sources else { return page }
        return sources.firstIndex { $0 >= page } ?? max(sources.count - 1, 0)
    }

    // MARK: - Load Pages

    private func loadPages() async {
        sessionStart = Date()
        // Next/Prev/chapter list while this first load is still in flight moves to another chapter — this result
        // must not land on it (S189 audit; navigateToChapter has had the same guard since #88).
        let startIndex = currentChapterIndex

        let result: [String]
        if activeChapter.isDownloaded, let local = DownloadManager.shared.localPages(for: activeChapter) {
            pageListStatus[activeChapter.id] = "Offline download"
            result = local.urls.map(\.absoluteString)
            pageSources = local.sourcePages
        } else {
            let path = activeChapter.path
            let loaded = await Self.readerPages(bridge: bridge, key: cacheKey(for: activeChapter))
            guard currentChapterIndex == startIndex, !Task.isCancelled else { return }
            pageListStatus[activeChapter.id] = loaded.fromCache ? "Cache hit" : loaded.pages.isEmpty ? "Source returned no pages" : "Fetched from source"
            result = loaded.pages
            pageSources = nil
            if loaded.fromCache { cachedListPaths.insert(path) }
        }
        pages = result
        isLoading = false
        if result.isEmpty {
            errorMessage = String(localized: "No pages found for this chapter.")
        } else {
            resumeSavedPage()
        }
    }

    /// Restore reading progress (prefer the stored page number) of the chapter now on screen. Downloaded chapters resume
    /// too (D12). Called on open AND after Next/Prev/chapter-list moves — before S189 those always opened at page 1.
    private func resumeSavedPage() {
        let index = currentChapterIndex
        let chapterId = activeChapter.id
        let pageCount = pages.count
        let sources = pageSources
        Task.detached {
            if let saved = try? ChapterQueries.fetchOne(id: chapterId),
               !saved.isRead, pageCount > 1 {
                let resumePage: Int
                if saved.lastPageRead > 0 {
                    resumePage = min(Self.localPage(forSource: saved.lastPageRead, in: sources), pageCount - 1)
                } else if saved.progress > 0 {
                    resumePage = min(Int(saved.progress * Double(pageCount - 1)), pageCount - 1)
                } else {
                    resumePage = 0
                }
                if resumePage > 0 {
                    // Only if the reader is still on that chapter and the user hasn't moved yet.
                    await MainActor.run { if currentChapterIndex == index, currentPage == 0 { currentPage = resumePage } }
                }
            }
        }
    }
}

// MARK: - Preview

#Preview {
    ChapterReaderView(
        manga: Manga(
            id: "1", path: "/manga/berserk", sourceId: "com.yomi.test",
            title: "Berserk", coverURL: nil, summary: nil,
            author: "Kentaro Miura", artist: "Kentaro Miura",
            status: .hiatus, genres: [], inLibrary: true, isLocal: false,
            lastReadAt: nil, lastUpdatedAt: nil, readingSeconds: 0
        ),
        bridge: {
            guard let url = Bundle.main.url(forResource: "test-source", withExtension: "js"),
                  let b = JSBridge(scriptURL: url) else {
                fatalError("test-source.js must be in the Debug target for Simulator previews")
            }
            return b
        }(),
        chapters: [],
        chapterIndex: 0
    )
}

private extension ChapterReaderView {
    private func preparePageTurn() {
        guard pageTurnSound, pageTurnPlayer == nil else { return }
        pageTurnPlayer = try? AVAudioPlayer(data: Self.pageTurnAudio())
        pageTurnPlayer?.prepareToPlay()
    }

    private func playPageTurn() {
        guard pageTurnSound, !guidedView, !isLoading, !isScrubbing else { return }
        preparePageTurn()
        pageTurnPlayer?.currentTime = 0
        pageTurnPlayer?.play()
    }

    // Short synthesized paper rustle, no network or external audio asset.
    static func pageTurnAudio() -> Data {
        let rate = 22050
        let count = rate / 4
        var pcm = Data()
        var seed: UInt32 = 719
        var previous = 0.0
        for i in 0..<count {
            seed = seed &* 1664525 &+ 1013904223
            let noise = Double(seed) / Double(UInt32.max) * 2 - 1
            let t = Double(i) / Double(count)
            let envelope = sin(Double.pi * t) * (0.55 + 0.45 * sin(t * 19) * sin(t * 19))
            let sample = Int16(max(-32767, min(32767, (noise - previous * 0.7) * envelope * 3600)))
            previous = noise
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { pcm.append(contentsOf: $0) }
        }
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ n: T) {
            var le = n.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + pcm.count))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: "data".utf8); append(UInt32(pcm.count)); data.append(pcm)
        return data
    }
}

/// The site controls navigation, authentication and page rendering inside WebKit.
private struct BatCaveSiteReader: View {
    let issue: URL
    let manga: Manga
    let chapter: Chapter
    let incognito: Bool
    let close: () -> Void
    let native: () -> Void
    @State private var browser: WKWebView?
    @Environment(\.scenePhase) private var phase
    @State private var lastSavedPage: Int?
    @State private var recordedIssue = false
    @State private var issueJPEG: Data?
    @State private var restored = false
    @AppStorage("ppBatCaveFrames") private var startInFrames = true
    @State private var error: String?

    nonisolated static func accepts(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return host == "batcave.biz" || host.hasSuffix(".batcave.biz")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                Button("Done", action: close)
                Spacer()
                Text(lastSavedPage.map { "BatCave · Pg \($0 + 1)" } ?? "BatCave")
                    .font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                Spacer()
                Button { browser?.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Reload website")
                Menu {
                    Toggle("Start issues in Frames", isOn: $startInFrames)
                    Button("Return to issue") { browser?.load(URLRequest(url: issue)) }
                    if !incognito { Link("Open in Safari", destination: issue) }
                    Button("Use PanelPunk reader", action: native)
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Reading options")
            }.padding()
            if let error {
                Text(error).font(.callout).padding(.horizontal)
                Button("Try again") { browser?.load(URLRequest(url: issue)) }.padding()
            }
            Site(issue: issue, incognito: incognito, startInFrames: startInFrames, browser: $browser, error: $error)
                .task(id: browser != nil && phase == .active && !incognito) {
                    guard let browser, phase == .active, !incognito else { return }
                    await track(browser)
                }
                .task(id: recordedIssue) {
                    guard recordedIssue, !incognito, issueJPEG == nil,
                          let url = await PanelPunkArtwork.cover(manga, chapter: chapter),
                          let image = await PanelPunkArtwork.image(url),
                          !Task.isCancelled, !AppSettings.shared.isIncognito,
                          let jpeg = PanelPunkReadingPreview.issueJPEG(image),
                          let mark = PanelPunkReadingPreview.load(manga.id), mark.chapterId == chapter.id else { return }
                    issueJPEG = jpeg
                    PanelPunkReadingPreview.saveWebsite(id: manga.id, chapter: chapter, page: mark.page, jpeg: jpeg)
                    NotificationCenter.default.post(name: .panelPunkReadingSaved, object: nil)
                }
                .onDisappear {
                    if !incognito, recordedIssue {
                        NotificationCenter.default.post(name: .panelPunkReadingSaved, object: nil)
                    }
                }
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar, .tabBar)
    }

    // Only inspect the current issue's layout. WebKit remains responsible for loading
    // and displaying the pages. Never use the underlying image URLs for Home.
    private static let pageLayout = """
    if (document.visibilityState !== 'visible' || document.querySelector('input[type=password],iframe:focus')) return null;
    const elements = Array.from(document.querySelectorAll('img,canvas'));
    const pages = elements.filter(el => {
        const r = el.getBoundingClientRect();
        return r.width >= Math.min(innerWidth * .55, 360) && r.height >= r.width * .9
            && r.height >= 240 && !el.closest('header,footer,nav,aside,form,[role=dialog]');
    });
    if (!pages.length || pages.length > 5000) return null;
    // Single-page mode can expose a numbered page selector instead of stacked panels.
    const picker = Array.from(document.querySelectorAll('select')).find(s =>
        /page/i.test([s.name,s.id,s.className,s.getAttribute('aria-label')].join(' ')) &&
        s.options.length >= 2 && s.options.length <= 5000 && s.selectedIndex >= 0 &&
        Array.from(s.options).every((o,i) => o.text.trim().replace(/^page */i,'') === String(i+1)));
    if (pages.length === 1 && !picker) return null;
    if (pages.length === 1 && resume > 0 && picker.selectedIndex === 0 && resume < picker.options.length) {
        picker.selectedIndex = resume;
        picker.dispatchEvent(new Event('change',{bubbles:true}));
        return {restoring:true};
    }
    if (pages.length > 1 && resume > 0 && scrollY < 8) {
        if (resume >= pages.length) return null;
        pages[resume].scrollIntoView({block:'start',behavior:'instant'});
        return {restoring:true};
    }
    let best = null, area = 0;
    for (const [index,el] of pages.entries()) {
        const r = el.getBoundingClientRect();
        const left = Math.max(0,r.left), right = Math.min(innerWidth,r.right);
        const top = Math.max(0,r.top), bottom = Math.min(innerHeight,r.bottom);
        const visible = (right-left)*(bottom-top);
        if (bottom-top < innerHeight*.25 || right-left < innerWidth*.33 || visible <= area) continue;
        if (el.tagName === 'IMG' && (!el.complete || el.naturalWidth < 200)) continue;
        if (document.elementFromPoint((left+right)/2,(top+bottom)/2) !== el) continue;
        area = visible;
        best = {index, count:pages.length};
    }
    if (best && pages.length === 1) {
        best.index = picker.selectedIndex;
        best.count = picker.options.length;
    }
    return best;
    """

    private func onIssue(_ view: WKWebView) -> Bool {
        guard !incognito, !AppSettings.shared.isIncognito, !view.isLoading,
              let url = view.url, Self.accepts(url) else { return false }
        return url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ==
               issue.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) && url.query == issue.query
    }

    private func track(_ view: WKWebView) async {
        let current = (try? ChapterQueries.fetchOne(id: chapter.id)) ?? chapter
        let saved = PanelPunkReadingPreview.load(chapter.mangaId)
        let resume = current.isRead ? 0 : max(0, current.lastPageRead)
        var started = Date()
        var candidate: Int?
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            guard onIssue(view), error == nil else { candidate = nil; continue }
            // Frames can display an issue without a numbered picker or stacked page images.
            if !recordedIssue {
                let loaded = try? await view.callAsyncJavaScript(Self.issueLoaded, arguments: [:], in: nil, contentWorld: .defaultClient)
                guard !Task.isCancelled, onIssue(view), loaded as? Bool == true else { continue }
                let mangaID = chapter.mangaId
                do {
                    try await Task.detached { try MangaQueries.touchLastRead(mangaId: mangaID) }.value
                } catch { continue }
                let prior = saved?.chapterId == chapter.id ? saved : nil
                let page = prior?.displayPage ?? (resume > 0 || current.progress > 0 ? resume + 1 : 0)
                issueJPEG = prior?.jpeg
                PanelPunkReadingPreview.saveWebsite(id: mangaID, chapter: chapter, page: page, jpeg: issueJPEG)
                recordedIssue = true
                NotificationCenter.default.post(name: .panelPunkReadingSaved, object: nil)
            }
            guard onIssue(view), !view.scrollView.isDragging, !view.scrollView.isDecelerating,
                  !view.scrollView.isZooming, view.scrollView.zoomScale <= view.scrollView.minimumZoomScale + 0.01
            else { candidate = nil; continue }
            let result = try? await view.callAsyncJavaScript(Self.pageLayout,
                arguments: ["resume": restored ? 0 : resume], in: nil, contentWorld: .defaultClient)
            guard !Task.isCancelled, onIssue(view), let state = result as? [String: Any] else { continue }
            if state["restoring"] as? Bool == true { restored = true; continue }
            guard let index = state["index"] as? Int, let count = state["count"] as? Int,
                  (2...5000).contains(count), (0..<count).contains(index) else { continue }
            restored = true
            guard candidate == index else { candidate = index; continue }
            guard lastSavedPage != index else { continue }
            let elapsed = max(0,Int(Date().timeIntervalSince(started)))
            let id = chapter.id
            do {
                try await Task.detached {
                    try ChapterQueries.updateProgress(id: id, progress: Double(index+1)/Double(count),
                                                      addingSeconds: elapsed, lastPageRead: index)
                }.value
            } catch { continue }
            started = Date()
            lastSavedPage = index
            PanelPunkReadingPreview.saveWebsite(id: chapter.mangaId, chapter: chapter, page: index+1, jpeg: issueJPEG)
        }
    }

    private static let issueLoaded = """
    if (document.visibilityState !== 'visible' || document.querySelector('input[type=password],iframe:focus')) return false;
    if (/not found|access denied|verify you are human|just a moment|checking your browser/i.test(document.title)) return false;
    return /^Read .+ comics? online/i.test(document.title) ||
        Array.from(document.querySelectorAll('canvas,img')).some(el => {
            const r = el.getBoundingClientRect();
            return !el.closest('nav,header,aside,footer,form,[role=dialog]') &&
                r.width >= innerWidth * 0.5 && r.height >= 240 &&
                (el.tagName === 'CANVAS' || (el.complete && el.naturalWidth >= 200));
        });
    """

    private static let framesScript = #"""
    (() => {
      if (window !== top || !['https://batcave.biz','https://www.batcave.biz'].includes(location.origin)) return;
      const path = location.pathname;
      if (!/^\/reader\/\d+\/\d+(?:\/|$)/.test(path)) return;
      const clean = text => (text || '').trim().toLowerCase();
      const matches = e => [e.textContent, e.title, e.getAttribute('aria-label')].some(s => clean(s) === 'frames');
      function selectFrames() {
        if (location.pathname !== path) return true;
        for (const picker of document.querySelectorAll('select')) {
          const option = Array.from(picker.options).find(matches);
          if (!option || option.disabled || picker.disabled) continue;
          if (!option.selected) {
            picker.selectedIndex = option.index;
            picker.dispatchEvent(new Event('input',{bubbles:true}));
            picker.dispatchEvent(new Event('change',{bubbles:true}));
          }
          return true;
        }
        for (const e of document.querySelectorAll('label,button,[role="option"],[role="menuitemradio"],[role="radio"],[role="switch"],[role="tab"]')) {
          if (!matches(e)) continue;
          if (e.disabled || e.getAttribute('aria-disabled') === 'true') continue;
          const input = e.control || e.querySelector('input');
          if (input && ['checkbox','radio'].includes(input.type)) {
            if (input.disabled) continue;
            if (!input.checked) input.click();
            return true;
          }
          const status = e.getAttribute('aria-checked') ?? e.getAttribute('aria-selected') ?? e.getAttribute('aria-pressed');
          if (status === 'true' || e.classList.contains('active')) return true;
          // Some mode pickers mark only the current option.
          const group = e.closest('[role="radiogroup"],[role="tablist"],[role="listbox"],.btn-group');
          if (status === 'false' || (group && e.parentElement === group &&
              group.querySelector(':scope > .active,:scope > [aria-selected="true"],:scope > [aria-checked="true"],:scope > [aria-pressed="true"]'))) {
            e.click();
            return true;
          }
        }
        return false;
      }
      // Give the reader time to attach handlers and restore its saved mode.
      let tries = 0;
      function start() {
        if (selectFrames()) return;
        const timer = setInterval(() => {
          if (++tries >= 50 || selectFrames()) clearInterval(timer);
        }, 400);
      }
      if (document.readyState === 'complete') start();
      else window.addEventListener('load', start, {once:true});
    })();
    """#

    private struct Site: UIViewRepresentable {
        let issue: URL
        let incognito: Bool
        let startInFrames: Bool
        @Binding var browser: WKWebView?
        @Binding var error: String?

        func makeCoordinator() -> Delegate { Delegate(error: $error) }
        func makeUIView(context: Context) -> WKWebView {
            let config = WKWebViewConfiguration()
            if incognito { config.websiteDataStore = .nonPersistent() }
            if startInFrames {
                config.userContentController.addUserScript(WKUserScript(
                    source: BatCaveSiteReader.framesScript, injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true, in: .defaultClient))
            }
            let view = WKWebView(frame: .zero, configuration: config)
            view.navigationDelegate = context.coordinator
            view.allowsBackForwardNavigationGestures = true
            DispatchQueue.main.async { self.browser = view }
            view.load(URLRequest(url: issue))
            return view
        }
        func updateUIView(_ view: WKWebView, context: Context) {
            let controller = view.configuration.userContentController
            guard controller.userScripts.isEmpty == startInFrames else { return }
            // This reader owns its controller. Update future loads without losing the current page.
            controller.removeAllUserScripts()
            if startInFrames {
                controller.addUserScript(WKUserScript(
                    source: BatCaveSiteReader.framesScript, injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true, in: .defaultClient))
            }
        }
        static func dismantleUIView(_ view: WKWebView, coordinator: Delegate) {
            view.navigationDelegate = nil
            view.stopLoading()
        }

        @MainActor final class Delegate: NSObject, WKNavigationDelegate {
            let error: Binding<String?>
            init(error: Binding<String?>) { self.error = error }
            func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                         decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
                guard let target = action.targetFrame else { decisionHandler(.cancel); return }
                if target.isMainFrame && action.request.url.map(BatCaveSiteReader.accepts) != true {
                    decisionHandler(.cancel)
                } else { decisionHandler(.allow) }
            }
            func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
                error.wrappedValue = nil
            }
            func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError e: Error) {
                if (e as NSError).code != NSURLErrorCancelled { error.wrappedValue = e.localizedDescription }
            }
            func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError e: Error) {
                if (e as NSError).code != NSURLErrorCancelled { error.wrappedValue = e.localizedDescription }
            }
            func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
                error.wrappedValue = "The website stopped responding."
            }
        }
    }
}
