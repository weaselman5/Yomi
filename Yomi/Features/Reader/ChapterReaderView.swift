import SwiftUI
import StoreKit
import Kingfisher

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
    /// Named for `PageNames` as they come in: Keiyoushi pages get a new address every launch (S182).
    @State private var pages: [String] = [] { didSet { PageNames.name(pages, chapterId: activeChapter.id) } }
    @State private var isLoading = true
    @State private var errorMessage: String? = nil
    @State private var readerMode: ReaderMode
    @State private var showOverlay = true
    @State private var guidedView = false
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
    @State private var nextPreload: (chapter: Chapter, pages: [String], sources: [Int]?)? = nil {
        didSet { if let nextPreload { PageNames.name(nextPreload.pages, chapterId: nextPreload.chapter.id) } }
    }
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

    // MARK: - Body

    var body: some View {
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
                        isRTL: true
                    )
                case .horizontalLTR:
                    MangaReaderView(
                        pages: pages,
                        currentPage: $currentPage,
                        showOverlay: $showOverlay,
                        isRTL: false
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
                        showOverlay: $showOverlay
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
                failedImageHost = URL(string: url)?.host() ?? "Unavailable"
                failureDetails = note.userInfo as? [String: String] ?? [:]
            }
        }
        .onChange(of: currentChapterIndex) { _, _ in
            failedImageHost = nil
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
                    PageRetry.retryAll()
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if failedImageHost != nil && showOverlay {
                Button {
                    showFailureDetails = true
                } label: {
                    Label("Page diagnostics", systemImage: "exclamationmark.triangle")
                        .font(.caption).padding(10)
                        .background(.regularMaterial, in: Capsule())
                }.padding(.top, 64).padding(.trailing, 12)
            }
        }
        .sheet(isPresented: $showFailureDetails) {
            NavigationStack {
                Form {
                    Section("Failed page") {
                        LabeledContent("Image host", value: failedImageHost ?? "Unknown")
                        LabeledContent("Source host", value: sourceURL?.host() ?? "Unknown")
                        LabeledContent("Page count", value: String(pages.count))
                        ForEach(failureDetails.keys.sorted(), id: \.self) { key in
                            LabeledContent(key, value: failureDetails[key] ?? "Unknown")
                        }
                        if failureDetails["HTTP status"] == nil {
                            Text("No HTTP response status was supplied by the image loader.")
                        }
                    }
                    Section("Share diagnostics") {
                        Button {
                            let fields = [
                                "Image host: " + (failedImageHost ?? "Unknown"),
                                "Source host: " + (sourceURL?.host() ?? "Unknown"),
                                "Page count: " + String(pages.count)
                            ] + failureDetails.keys.sorted().map { key in
                                key + ": " + (failureDetails[key] ?? "Unknown")
                            }
                            UIPasteboard.general.string = fields.joined(separator: "\n")
                        } label: {
                            Label("Copy Diagnostics", systemImage: "doc.on.doc")
                        }
                        Text("Review paths before sharing; query strings and URL credentials are omitted. The response body is not captured.")
                    }
                    Section("Recovery") {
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
                    PageRetry.retryAll()
                }
            }
        }
        .onChange(of: shouldRequestReview) { _, should in
            if should { requestReview(); shouldRequestReview = false }
        }
    }

    // MARK: - Toolbar quick actions (L3c)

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
            nextPreload = (next, local.urls.map(\.absoluteString), local.sourcePages)
            return
        }

        isPreloadingNextChapter = true
        let path = next.path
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
                group.addTask { await Self.readerPages(bridge: b, path: path) }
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
            pages = local.urls.map(\.absoluteString)
            pageSources = local.sourcePages
            isLoading = false
            resumeSavedPage()
            return
        }

        let path = chapters[index].path
        let b = bridge
        Task {
            let result = await Self.readerPages(bridge: b, path: path)
            // A second, faster navigateToChapter() call (rapid double-tap, or two picks from
            // the Chapters sheet in quick succession) may have already moved past `index` by
            // the time this resolves — applying it now would overwrite the newer chapter's
            // pages with a stale result. See finding #88.
            guard currentChapterIndex == index else { return }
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

    /// A page of a cached list failed to load (D12b): its URLs may have gone stale. Fetch the list again — once per
    /// chapter — keep it, and swap it in if it changed. Same index = same source page, so progress means the same.
    private func refreshCachedList(afterFailing url: String) {
        let path: String
        if cachedListPaths.contains(activeChapter.path), pageSources == nil, pages.contains(url) {
            path = activeChapter.path
        } else if let preload = nextPreload, cachedListPaths.contains(preload.chapter.path), preload.pages.contains(url) {
            path = preload.chapter.path
        } else { return }
        cachedListPaths.remove(path)
        let b = bridge
        Task {
            let fresh = await Self.fetchPages(bridge: b, path: path)
            #if DEBUG
            print("[PageListCache] page failed, list fetched again for \(path): \(fresh.count) pages")
            #endif
            guard !fresh.isEmpty else { return }   // offline: keep what we have, its pages may still be in Kingfisher
            Task.detached(priority: .utility) { PageListCache.store(fresh, for: path) }
            if activeChapter.path == path, pageSources == nil {
                guard fresh != pages else { return }
                pages = fresh
                currentPage = min(currentPage, fresh.count - 1)
            } else if let preload = nextPreload, preload.chapter.path == path, fresh != preload.pages {
                nextPreload = (preload.chapter, fresh, nil)
            }
        }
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

    /// The reader's page list: the one kept in `PageListCache` while it is fresh (D12b — no plugin or JVM call), else
    /// `fetchPages`, kept for the next time. Downloads keep calling `fetchPages` directly.
    static func readerPages(bridge: JSBridge?, path: String) async -> (pages: [String], fromCache: Bool) {
        if let kept = await Task.detached(priority: .userInitiated, operation: { PageListCache.pages(for: path) }).value {
            #if DEBUG
            print("[PageListCache] hit \(path): \(kept.count) pages, no plugin call")
            #endif
            return (kept, true)
        }
        let start = Date()
        var (fetched, cloudflare) = await fetchPagesReportingCloudflare(bridge: bridge, path: path)
        // Blocked by a Cloudflare check: pass it in a hidden web view once and ask again (A5, S209) — before, the
        // reader said "No pages found" until the user went back and solved it on the title's page.
        if fetched.isEmpty, let cloudflare,
           await CFBypassManager.autoBypass(url: cloudflare, cookieJar: bridge?.cookieJar) {
            bridge?.clearCFBlock()
            fetched = await fetchPages(bridge: bridge, path: path)
        }
        #if DEBUG
        print("[PageListCache] miss \(path): fetched \(fetched.count) pages in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        #endif
        Task.detached(priority: .utility) { PageListCache.store(fetched, for: path) }
        return (fetched, false)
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
            result = local.urls.map(\.absoluteString)
            pageSources = local.sourcePages
        } else {
            let path = activeChapter.path
            let loaded = await Self.readerPages(bridge: bridge, path: path)
            guard currentChapterIndex == startIndex else { return }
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
