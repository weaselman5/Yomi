import SwiftUI
import Kingfisher
import ImageIO

// MARK: - ContinueItem

private enum ContinueItem: Identifiable {
    case manga(Manga)
    case novel(Novel)

    var id: String {
        switch self {
        case .manga(let m): return "manga-\(m.id)"
        case .novel(let n): return "novel-\(n.id)"
        }
    }

    var lastReadAt: Date? {
        switch self {
        case .manga(let m): return m.lastReadAt
        case .novel(let n): return n.lastReadAt
        }
    }

    var coverURL: URL? {
        switch self {
        case .manga(let m): return m.coverURL
        case .novel(let n): return n.coverURL
        }
    }

    var title: String {
        switch self {
        case .manga(let m): return m.title
        case .novel(let n): return n.title
        }
    }
}

/// Shared Reading/Resume visibility. The timestamp is part of the token so reading
/// the comic again restores it automatically without changing stored progress.
enum PanelPunkReadingShelf {
    static let key = "panelPunkHiddenResume"
    nonisolated static func token(id: String, date: Date?) -> String {
        Data(id.utf8).base64EncodedString() + ":" + String(date?.timeIntervalSince1970 ?? 0)
    }
    nonisolated static func isHidden(_ manga: Manga, in hidden: String) -> Bool {
        hidden.split(separator: ",").contains(Substring(token(id: "manga-" + manga.id, date: manga.lastReadAt)))
    }
    static func hide(_ manga: Manga) {
        let saved = (try? MangaQueries.fetchOne(id: manga.id)) ?? manga
        var values = Set((UserDefaults.standard.string(forKey: key) ?? "").split(separator: ",").map(String.init))
        values.insert(token(id: "manga-" + saved.id, date: saved.lastReadAt))
        UserDefaults.standard.set(values.sorted().joined(separator: ","), forKey: key)
    }
    nonisolated static func recentComics(safe: SafeFilter) -> [Manga] {
        let limit = safe.isOn ? 200 : 20
        return Array(((try? MangaQueries.fetchRecentlyRead(limit: limit)) ?? []).filter(safe.allows).prefix(20))
    }
}

// MARK: - ContinueReadingRow

struct ContinueReadingRow: View {
    /// The Library's Manga | Novels switch (S200, PacoDealer: Continue follows it). Both true = no switch shown.
    var showsManga = true
    var showsNovels = true
    var branded = false
    @State private var items: [ContinueItem] = []
    @AppStorage("panelPunkHiddenResume") private var hiddenResume = ""
    private func token(_ item: ContinueItem) -> String {
        PanelPunkReadingShelf.token(id: item.id, date: item.lastReadAt)
    }
    private var visibleItems: [ContinueItem] {
        items.filter { !hiddenResume.split(separator: ",").contains(Substring(token($0))) }
    }
    @Environment(\.yomiCanvas) private var canvas

    @AppStorage(PanelPunkHomeLayout.key) private var homeLayout = PanelPunkHomeLayout()
    @AppStorage("ppResumeStyle") private var resumeStyle = "Storyboard"
    @AppStorage("ppResumeBackground") private var resumeBackground = "Shelf Band"
    private var resumeSize: Int {
        homeLayout.size(homeLayout[.rows].first { $0.id == "Resume" } ?? PanelPunkLayoutItem(id: "Resume"), in: .rows)
    }
    private var storyboardRailHeight: CGFloat {
        PanelPunkShelfSize.width(resumeSize, base: 235) * 0.8 + 53
    }

    var body: some View {
        // Outer VStack always present so .onAppear fires even when items is empty.
        // A Group containing EmptyView() has no layout presence — onAppear never fires.
        // S138: one Apple Music-style shelf replaces the hero card + "Up next" (RESEARCH §26).
        VStack(alignment: .leading, spacing: 0) {
            if !visibleItems.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if branded && resumeStyle == "Circles" {
                        PanelPunkShelf {
                            PanelPunkVerticalShelfLabel(title: "Resume", icon: "book",
                                height: PanelPunkShelfSize.width(resumeSize, base: 130) + 26, branded: true)
                        } content: {
                            LazyHStack(alignment: .top, spacing: 15) {
                                ForEach(visibleItems) { item in
                                    resumeCell(item)
                                        .environment(\.panelPunkCircularResume, true)
                                }
                            }
                        }
                    } else if branded {
                        PanelPunkShelf {
                            PanelPunkVerticalShelfLabel(title: "Resume", icon: "book", height: storyboardRailHeight, branded: true)
                        } content: {
                            LazyHStack(alignment: .top, spacing: 5) {
                                if let first = visibleItems.first {
                                    resumeCell(first)
                                        .environment(\.panelPunkStoryboardRole, 1)
                                }
                                ForEach(Array(stride(from: 1, to: visibleItems.count, by: 2)), id: \.self) { index in
                                    VStack(spacing: 5) {
                                        resumeCell(visibleItems[index])
                                        if index + 1 < visibleItems.count {
                                            resumeCell(visibleItems[index + 1])
                                        }
                                    }
                                    .environment(\.panelPunkStoryboardRole, 2)
                                }
                            }
                        }
                    } else {
                        #if targetEnvironment(macCatalyst)
                        let layout = AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                        #else
                        let layout = AnyLayout(HStackLayout(alignment: .top, spacing: 4))
                        #endif
                        layout {
                            PanelPunkVerticalShelfLabel(title: "Resume", icon: "book", height: 150, branded: false)
                            #if targetEnvironment(macCatalyst)
                            .padding(.leading, YomiTokens.Layout.screenMargin)
                            #endif
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: YomiTokens.Layout.coverGutter) {
                                    ForEach(visibleItems) { item in resumeCell(item) }
                                }
                                .padding(.leading, 2).padding(.trailing, YomiTokens.Layout.screenMargin)
                            }
                        }
                    }
                }
                .padding(.bottom, branded ? 15 : 24)
                .padding(.top, branded ? 15 : 0)
                .environment(\.panelPunkResumeBranded, branded)
                .background {
                    if branded && resumeBackground != "Integrated" {
                        Color(red: 0.67, green: 0.055, blue: 0.13)
                    }
                }
                .overlay(alignment: .top) { if branded && resumeBackground != "Integrated" { Color.black.frame(height: 2).allowsHitTesting(false) } }
                .overlay(alignment: .bottom) { if branded && resumeBackground != "Integrated" { Color.black.frame(height: 2).allowsHitTesting(false) } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { Task { await loadItems() } }
        .onReceive(NotificationCenter.default.publisher(for: .panelPunkReadingSaved)) { _ in Task { await loadItems() } }
        .onChange(of: showsManga) { Task { await loadItems() } }
        .onChange(of: showsNovels) { Task { await loadItems() } }
    }

    @ViewBuilder
    private func resumeCell(_ item: ContinueItem) -> some View {
        switch item {
        case .manga(let manga):
            ContinueReadingCell(manga: manga)
                .modifier(PanelPunkComicMenu(manga: manga, hideShelfItem: { PanelPunkReadingShelf.hide(manga) }, hideShelfLabel: "Remove from Reading"))
        case .novel(let novel):
            ContinueReadingNovelCell(novel: novel)
                .contextMenu {
                    Button("Remove from Continue Reading", systemImage: "eye.slash") {
                        hiddenResume += "," + token(item)
                    }
                }
        }
    }

    /// At most two titles, most recent first (KNOWN_ISSUES #165 — PacoDealer wants "what I'm reading now", not a
    /// history row): the last manga and the last novel; with the Manga | Novels switch on one type, the last two
    /// of that type (S200), so the shelf stays the same size.
    private func loadItems() async {
        // Safe Mode: the last titles it allows (a few more rows, so a hidden one doesn't empty the shelf).
        let safe = SafeMode.filter
        let perType = 20
        let limit = safe.isOn ? 200 : perType
        let wantsManga = showsManga, wantsNovels = showsNovels
        async let mangaFetch = Task.detached(priority: .userInitiated) {
            guard wantsManga else { return [Manga]() }
            return PanelPunkReadingShelf.recentComics(safe: safe)
        }.value
        async let novelFetch = Task.detached(priority: .userInitiated) {
            guard wantsNovels else { return [Novel]() }
            return Array(((try? NovelQueries.fetchRecentlyRead(limit: limit)) ?? []).filter(safe.allows).prefix(perType))
        }.value
        let (mangas, novels) = await (mangaFetch, novelFetch)

        let merged: [ContinueItem] = (mangas.map { .manga($0) } + novels.map { .novel($0) })
            .sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }

        await MainActor.run { items = Array(merged.prefix(20)) }
    }
}

// MARK: - ResumeReading

/// "Take me back to where I was" for one title — the chapter last touched, at its saved page/scroll position (the
/// readers restore those). Shared by the Continue shelf and History (S141: PacoDealer wants History taps to go
/// straight into the chapter). Nil = nothing to resume from here (no saved chapters, plugin missing) → callers
/// open the detail page instead, which loads the chapters.
enum ResumeReading {
    struct MangaTarget { let bridge: JSBridge?; let chapters: [Chapter]; let index: Int }
    /// `bridge` is nil for Local novels: they read from files, like the detail page (`LocalLibrary.isLocalSourceId`).
    struct NovelTarget { let bridge: JSBridge?; let chapters: [NovelChapter]; let index: Int }

    /// The chapter Continue opens (S144), for every Continue in the app. `chapters` in reading order.
    ///
    /// Where the reader IS = the end of their run of read chapters (a read chapter whose previous one is read
    /// too; or the first chapter). After it: the first chapter in progress, else the next one. No run yet: the
    /// chapter in progress, else the one after the furthest read, else the first. All read → the last.
    ///
    /// Why a run, on PacoDealer's real data: "first unread with any progress" sent him back 24 chapters to an
    /// Author's Q&A left at 85 % (under the 90 % mark), while "furthest read" took Bad Born Blood to chapter
    /// 102 — a peek at the newest chapter — though he'd started from chapter 1. "Most recent readAt" isn't
    /// safe either: a bulk mark-read stamps every chapter at once.
    nonisolated static func chapter<C>(in chapters: [C], isRead: (C) -> Bool, started: (C) -> Bool) -> C? {
        guard !chapters.isEmpty else { return nil }
        let run = chapters.indices.last { i in isRead(chapters[i]) && (i == 0 || isRead(chapters[i - 1])) }
        if let run {
            let after = chapters[(run + 1)...]
            return after.first { !isRead($0) && started($0) } ?? chapters[min(run + 1, chapters.count - 1)]
        }
        if let inProgress = chapters.first(where: { !isRead($0) && started($0) }) { return inProgress }
        if let furthest = chapters.lastIndex(where: isRead) { return chapters[min(furthest + 1, chapters.count - 1)] }
        return chapters.first
    }

    nonisolated static func novelChapter(in chapters: [NovelChapter]) -> NovelChapter? {
        chapter(in: chapters, isRead: \.isRead, started: { ($0.lastScrollPercent ?? 0) > 0.01 })
    }

    nonisolated static func mangaChapter(in chapters: [Chapter]) -> Chapter? {
        chapter(in: chapters, isRead: \.isRead, started: { $0.lastPageRead > 0 || $0.progress > 0 })
    }

    static func manga(_ manga: Manga) async -> MangaTarget? {
        let mangaId = manga.id
        // Same list the detail page reads from, so Next/Prev don't step through other groups' copies or hidden groups.
        let chapters = await Task.detached(priority: .userInitiated) {
            MangaDetailView.readingList(
                ((try? ChapterQueries.fetchAll(mangaId: mangaId)) ?? [])
                    .sorted { ($0.chapterNumber ?? .greatestFiniteMagnitude) < ($1.chapterNumber ?? .greatestFiniteMagnitude) },
                mangaId: mangaId)
        }.value
        guard !chapters.isEmpty else { return nil }
        let resume = PanelPunkReadingPreview.load(manga.id).flatMap { saved in chapters.first { $0.id == saved.chapterId } } ?? mangaChapter(in: chapters)
        let index = resume.flatMap { r in chapters.firstIndex { $0.id == r.id } } ?? chapters.count - 1

        // Keiyoushi titles read through the embedded JVM, Suwayomi over REST and Local from files — none has a JS plugin,
        // so the reader takes no bridge (the detail page's `canOpenReader` rule; Continue/History missed the last two).
        if KeiyoushiMapping.isKeiyoushiSourceId(manga.sourceId) || SuwayomiService.isSuwayomiSourceId(manga.sourceId)
            || manga.isLocal {
            return MangaTarget(bridge: nil, chapters: chapters, index: index)
        }
        guard let ext = ExtensionManager.shared.installed.first(where: { $0.id == manga.sourceId }),
              let bridge = await ExtensionManager.shared.loadBridge(for: ext) else { return nil }
        return MangaTarget(bridge: bridge, chapters: chapters, index: index)
    }

    static func novel(_ novel: Novel) async -> NovelTarget? {
        let novelId = novel.id
        let chapters = await Task.detached(priority: .userInitiated) {
            (try? NovelQueries.fetchChapters(novelId: novelId)) ?? []
        }.value
        guard !chapters.isEmpty else { return nil }
        let resume = novelChapter(in: chapters)
        let index = resume.flatMap { r in chapters.firstIndex { $0.id == r.id } } ?? 0
        if LocalLibrary.isLocalSourceId(novel.sourceId) {
            return NovelTarget(bridge: nil, chapters: chapters, index: index)
        }
        guard let ext = ExtensionManager.shared.installed.first(where: { $0.id == novel.sourceId }),
              let bridge = await ExtensionManager.shared.loadBridge(for: ext) else { return nil }
        return NovelTarget(bridge: bridge, chapters: chapters, index: index)
    }
}

// MARK: - ContinueShelfLabel

/// Cover, title, "Chapter 25 · 3%" and a thin progress bar — shared by the manga and novel
/// shelf cells (S138 calm design; the old cells had a "NOVEL" pill and centred 11 pt text).
private struct PanelPunkResumeBrandedKey: EnvironmentKey { static let defaultValue = false }
private extension EnvironmentValues { var panelPunkResumeBranded: Bool { get { self[PanelPunkResumeBrandedKey.self] } set { self[PanelPunkResumeBrandedKey.self] = newValue } } }

private struct PanelPunkCircularResumeKey: EnvironmentKey { static let defaultValue = false }
private extension EnvironmentValues {
    var panelPunkCircularResume: Bool {
        get { self[PanelPunkCircularResumeKey.self] }
        set { self[PanelPunkCircularResumeKey.self] = newValue }
    }
}

private struct PanelPunkStoryboardRoleKey: EnvironmentKey { static let defaultValue = 0 }
private extension EnvironmentValues {
    var panelPunkStoryboardRole: Int {
        get { self[PanelPunkStoryboardRoleKey.self] }
        set { self[PanelPunkStoryboardRoleKey.self] = newValue }
    }
}

private struct ContinueShelfLabel: View {
    @Environment(\.panelPunkResumeBranded) private var branded
    let customCoverPath: String?
    let coverURL: URL?
    let title: String
    let chapterName: String?
    let progress: Double
    let isLoading: Bool
    @Environment(\.yomiCanvas) private var canvas

    var preview: UIImage? = nil
    var pageNumber: Int? = nil
    @AppStorage(PanelPunkHomeLayout.key) private var homeLayout = PanelPunkHomeLayout()
    private var resumeSize: Int {
        homeLayout.size(homeLayout[.rows].first { $0.id == "Resume" } ?? PanelPunkLayoutItem(id: "Resume"), in: .rows)
    }
    @Environment(\.panelPunkStoryboardRole) private var storyboardRole
    @Environment(\.panelPunkCircularResume) private var circular
    private var baseWidth: CGFloat { PanelPunkShelfSize.width(resumeSize, base: 235) }
    private var width: CGFloat { storyboardRole == 1 ? baseWidth * 0.82 : storyboardRole == 2 ? baseWidth * 0.88 : baseWidth }
    private var smallHeight: CGFloat { baseWidth * 0.40 }
    private var artHeight: CGFloat { storyboardRole == 1 ? smallHeight * 2 + 29 : storyboardRole == 2 ? smallHeight : width * 9 / 16 }

    private var meta: String {
        if branded { return pageNumber.map { "Page \($0)" } ?? "" }
        let chapter = chapterName.map { name -> String in
            let stripped = name.replacingOccurrences(of: title, with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespacesAndNewlines)
            return Notation.shortChapter(stripped.isEmpty ? name : stripped)
        }
        return [chapter, pageNumber.map { "Page \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        if circular {
            circleLabel
        } else {
            storyboardLabel
        }
    }

    private var circleLabel: some View {
        let diameter = PanelPunkShelfSize.width(resumeSize, base: 130)
        let cream = Color(red: 245.0 / 255, green: 230.0 / 255, blue: 200.0 / 255)
        let issue = chapterName.map { name -> String in
            let stripped = name.replacingOccurrences(of: title, with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Notation.shortChapter(stripped.isEmpty ? name : stripped)
        }
        let shortIssue = issue.flatMap { value -> String? in
            let pattern = #"(?i)(?:issue\s*#?\s*|#)\s*(\d+(?:\.\d+)?)"#
            guard let match = value.range(of: pattern, options: .regularExpression) else { return nil }
            let number = value[match].filter { $0.isNumber || $0 == "." }
            return number.isEmpty ? nil : "#" + number
        }
        let detail = [shortIssue, pageNumber.map { "Pg \($0)" }].compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: 6) {
            ZStack {
                Circle().fill(.black.opacity(0.25))
                Group {
                    if let preview {
                        Image(uiImage: preview).resizable().scaledToFill()
                    } else if let customCoverPath, let uiImage = UIImage(contentsOfFile: customCoverPath) {
                        Image(uiImage: uiImage).resizable().scaledToFill()
                    } else {
                        CoverImage(url: coverURL)
                    }
                }
                .frame(width: diameter, height: diameter)
                .clipShape(Circle())
                #if !targetEnvironment(macCatalyst)
                Circle().strokeBorder(Color.red, lineWidth: 5)
                Circle().trim(from: 0, to: min(max(progress, 0), 1))
                    .stroke(cream, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(4)
                Circle().strokeBorder(Color.red, lineWidth: 1.5)
                #endif
                if isLoading {
                    ProgressView().padding(12).background(.ultraThinMaterial, in: Circle())
                } else {
                    Image(systemName: "play.fill").font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 40, height: 40)
                        .background(.black.opacity(0.6), in: Circle())
                }
            }
            .frame(width: diameter, height: diameter)
            .overlay(alignment: .bottom) {
                if !detail.isEmpty {
                    Text(detail).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                        .lineLimit(1).padding(.horizontal, 6).padding(.vertical, 4)
                        .background(.black.opacity(0.8), in: Capsule())
                        .frame(maxWidth: diameter * 0.78).padding(.bottom, diameter * 0.13)
                }
            }
            #if targetEnvironment(macCatalyst)
            .modifier(MacShelfCircle())
            #endif
            #if targetEnvironment(macCatalyst)
            Capsule().fill(.black.opacity(0.55))
                .frame(width: diameter * 0.70, height: 3)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.red)
                        .frame(width: diameter * 0.70 * CGFloat(min(max(progress, 0), 1)), height: 3)
                }
                .accessibilityHidden(true)
            #endif
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.white)
                .lineLimit(1).truncationMode(.tail).frame(height: 17)
                .frame(maxWidth: .infinity).multilineTextAlignment(.center)
        }
        .frame(width: diameter + 8, alignment: .center)
        .contentShape(Rectangle())
    }

    private var storyboardLabel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFill()
                } else if let customCoverPath, let uiImage = UIImage(contentsOfFile: customCoverPath) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .aspectRatio(2 / 3, contentMode: .fill)
                        .coverAspectSized()
                } else {
                    CoverImage(url: coverURL)
                }
            }
            .frame(width: width, height: artHeight)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: YomiTokens.Radius.cover))
            .overlay(alignment: .bottomTrailing) {
                if !meta.isEmpty {
                    Text(meta).font(.caption2.weight(.semibold)).lineLimit(1)
                        .foregroundStyle(.white).padding(5)
                        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 5)).padding(.trailing, branded ? 20 : 5).padding(.bottom, 7)
                }
            }
            .overlay(alignment: .bottomLeading) {
                GeometryReader { geo in
                    (branded ? Color.white : Color.red).frame(width: geo.size.width * min(max(progress, 0), 1), height: 4)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .clipShape(branded ? AnyShape(PanelPunkStoryboardPanel()) : AnyShape(RoundedRectangle(cornerRadius: 9)))
            .overlay {
                if branded {
                    PanelPunkStoryboardPanel().stroke(Color(red: 0.98, green: 0.95, blue: 0.86), lineWidth: 5)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if isLoading {
                    ProgressView()
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }

            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(branded ? Color.white : canvas.textPrimary)
                .lineLimit(storyboardRole == 0 ? 2 : 1)
                .frame(height: storyboardRole == 0 ? nil : 17, alignment: .leading)
                .padding(.top, 7)
                .padding(.horizontal, branded ? 10 : 0)

        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - ContinueReadingCell (manga)

private struct ContinueReadingCell: View {
    let manga: Manga

    @Environment(\.yomiCanvas) private var canvas
    @State private var isLoading = false
    @State private var navigateToReader = false
    @State private var navigateToDetail = false
    @State private var readerBridge: JSBridge? = nil
    @State private var readerChapters: [Chapter] = []
    @State private var readerChapterIndex: Int = 0
    @Environment(\.panelPunkCircularResume) private var circle
    @State private var previewRevision = 0
    @State private var pagePreview: PanelPunkReadingPreview.Entry?
    @State private var lastChapterName: String? = nil
    @State private var readProgress: Double = 0

    var body: some View {
        Button {
            guard !isLoading else { return }
            Task { await openReader() }
        } label: {
            ContinueShelfLabel(
                customCoverPath: manga.resolvedCustomCoverPath,
                coverURL: manga.coverURL,
                title: manga.title,
                chapterName: lastChapterName,
                progress: readProgress,
                isLoading: isLoading,
                preview: pagePreview?.image,
                pageNumber: pagePreview?.page
            )
        }
        .buttonStyle(.plain)
        .onReceive(NotificationCenter.default.publisher(for: .panelPunkReadingSaved)) { _ in
            previewRevision += 1
        }
        .task(id: "\(manga.id)-\(String(describing: manga.lastReadAt))-\(previewRevision)-\(circle)") {
            // The list and rule the tap uses (ResumeReading.manga): hidden groups and other groups' copies left out,
            // so the card names the chapter that opens. "Newest readAt" picked at random among a bulk mark-read.
            let mangaId = manga.id
            let chapters = await Task.detached {
                MangaDetailView.readingList(
                    ((try? ChapterQueries.fetchAll(mangaId: mangaId)) ?? [])
                        .sorted { ($0.chapterNumber ?? .greatestFiniteMagnitude) < ($1.chapterNumber ?? .greatestFiniteMagnitude) },
                    mangaId: mangaId)
            }.value
            guard !Task.isCancelled else { return }
            let saved = PanelPunkReadingPreview.load(manga.id)
            let chapter = saved.flatMap { entry in chapters.first { $0.id == entry.chapterId } } ?? ResumeReading.mangaChapter(in: chapters)
            lastChapterName = chapter?.name
            pagePreview = saved?.chapterId == chapter?.id ? saved : nil
            if circle, let chapter, pagePreview?.jpeg == nil {
                let recovered = await PanelPunkReadingPreview.recover(manga: manga, chapter: chapter, saved: pagePreview)
                guard !Task.isCancelled else { return }
                if let recovered { pagePreview = recovered }
            }
            if !chapters.isEmpty {
                let readCount = chapters.filter { $0.isRead }.count
                readProgress = Double(readCount) / Double(chapters.count)
            }
        }
        .navigationDestination(isPresented: $navigateToReader) {
            ChapterReaderView(
                manga: manga,
                bridge: readerBridge,
                chapters: readerChapters,
                chapterIndex: readerChapterIndex
            )
        }
        .navigationDestination(isPresented: $navigateToDetail) {
            MangaDetailView(manga: manga)
        }
    }

    private func openReader() async {
        isLoading = true
        defer { isLoading = false }
        guard let target = await ResumeReading.manga(manga) else {
            navigateToDetail = true
            return
        }
        readerBridge = target.bridge
        readerChapters = target.chapters
        readerChapterIndex = target.index
        navigateToReader = true
    }
}

// MARK: - ContinueReadingNovelCell

private struct ContinueReadingNovelCell: View {
    let novel: Novel

    @Environment(\.yomiCanvas) private var canvas
    @State private var isLoading = false
    @State private var navigateToReader = false
    @State private var navigateToDetail = false
    @State private var readerBridge: JSBridge? = nil
    @State private var readerChapters: [NovelChapter] = []
    @State private var readerChapterIndex: Int = 0
    @State private var lastChapterName: String? = nil
    @State private var readProgress: Double = 0

    var body: some View {
        Button {
            guard !isLoading else { return }
            Task { await openReader() }
        } label: {
            ContinueShelfLabel(
                customCoverPath: novel.resolvedCustomCoverPath,
                coverURL: novel.coverURL,
                title: novel.title,
                chapterName: lastChapterName,
                progress: readProgress,
                isLoading: isLoading
            )
        }
        .buttonStyle(.plain)
        .task(id: novel.id) {
            let chapters = await Task.detached {
                (try? NovelQueries.fetchChapters(novelId: novel.id)) ?? []
            }.value
            // Same chapter tapping opens.
            let resume = ResumeReading.novelChapter(in: chapters)
            lastChapterName = resume?.name
            if !chapters.isEmpty {
                let readCount = chapters.filter { $0.isRead }.count
                readProgress = Double(readCount) / Double(chapters.count)
            }
        }
        .navigationDestination(isPresented: $navigateToReader) {
            if readerBridge != nil || LocalLibrary.isLocalSourceId(novel.sourceId) {
                TextReaderView(novel: novel, bridge: readerBridge, chapters: readerChapters, startIndex: readerChapterIndex)
            }
        }
        .navigationDestination(isPresented: $navigateToDetail) {
            NovelDetailView(novel: novel)
        }
    }

    private func openReader() async {
        isLoading = true
        defer { isLoading = false }
        // Read outside the library: no chapters were saved, so let the detail page load them (S141 — the
        // cell used to do nothing).
        guard let target = await ResumeReading.novel(novel) else {
            navigateToDetail = true
            return
        }
        readerBridge = target.bridge
        readerChapters = target.chapters
        readerChapterIndex = target.index
        navigateToReader = true
    }
}


extension Notification.Name {
    static let panelPunkReadingSaved = Notification.Name("PanelPunkReadingSaved")
}

@MainActor enum PanelPunkReadingPreview {
    struct Entry: Codable {
        let chapterId: String
        let chapterName: String
        let page: Int
        let jpeg: Data?
        var image: UIImage? { jpeg.flatMap { UIImage(data: $0) } }
    }
    private static func file(_ id: String) -> URL {
        let key = Data(id.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("PanelPunkPreview-" + key + ".json")
    }
    static func load(_ id: String) -> Entry? {
        guard let data = try? Data(contentsOf: file(id)) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }
    // Older reading positions have no preview file. Resolve the same source-page index
    // as the reader, without initiating network requests while scrolling Home.
    static func recover(manga: Manga, chapter: Chapter, saved: Entry?) async -> Entry? {
        let index = saved.map { $0.page - 1 } ?? chapter.lastPageRead
        guard index >= 0, saved != nil || index > 0 || chapter.progress > 0 else { return nil }
        let address: String
        if chapter.isDownloaded, let local = DownloadManager.shared.localPages(for: chapter) {
            guard let i = local.sourcePages.firstIndex(of: index), local.urls.indices.contains(i) else { return nil }
            address = local.urls[i].absoluteString
        } else if manga.isLocal {
            let path = chapter.path
            let pages = await Task.detached(priority:.utility) { try? LocalLibrary.pageURLs(chapterPath:path) }.value
            guard let pages, pages.indices.contains(index) else { return nil }
            address = pages[index].absoluteString
        } else {
            let key = PageListCache.Key(sourceId:manga.sourceId,chapterId:chapter.id,path:chapter.path)
            let pages = await Task.detached(priority:.utility) { PageListCache.pages(for:key) }.value
            guard let pages, pages.indices.contains(index) else { return nil }
            address = PageNames.scoped(pages,to:key)[index]
        }
        guard !Task.isCancelled, let jpeg = thumbnail(address) else { return nil }
        return Entry(chapterId:chapter.id,chapterName:chapter.name,page:index + 1,jpeg:jpeg)
    }

    private static func thumbnail(_ url: String) -> Data? {
        var jpeg: Data?
        if let u = URL(string: url) {
            let path = u.isFileURL ? u.path : ImageCache.default.cachePath(forKey: PageNames.cacheKey(url) ?? u.cacheKey)
            if let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
               let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                   kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceThumbnailMaxPixelSize: 640,
                   kCGImageSourceCreateThumbnailWithTransform: true
               ] as CFDictionary) {
                jpeg = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.78)
            }
        }
        if jpeg == nil, let source = PageNames.source(url),
           let image = ImageCache.default.retrieveImageInMemoryCache(forKey: source.cacheKey) {
            jpeg = image.preparingThumbnail(of: CGSize(width:640,height:640))?.jpegData(compressionQuality:0.78)
        }
        return jpeg
    }

    static func save(id: String, chapterId: String, chapterName: String, page: Int, url: String) {
        let jpeg = thumbnail(url)
        let entry = Entry(chapterId: chapterId, chapterName: chapterName, page: page, jpeg: jpeg)
        if let data = try? JSONEncoder().encode(entry) { try? data.write(to: file(id), options: .atomic) }
    }
}

struct PanelPunkVerticalShelfLabel: View {
    let title: String
    let icon: String
    let height: CGFloat
    var branded = false
    var body: some View {
        #if targetEnvironment(macCatalyst)
        let label = title == "Resume" ? "Continue Reading" : title
        let words = label.uppercased().split(whereSeparator: { $0.isWhitespace })
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.red)
            if words.count == 2 {
                (Text(String(words[0]) + " ").foregroundColor(.primary) + Text(String(words[1])).foregroundColor(.red))
            } else {
                Text(label.uppercased())
            }
        }
        .font(.system(size: 18, weight: .black)).lineLimit(1).minimumScaleFactor(0.75)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityAddTraits(.isHeader)
        #else
        HStack(spacing: 5) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .black).italic())
                .tracking(0.4)
            Image(systemName: icon).font(.caption2.weight(.semibold))
        }
        .foregroundStyle(Color.black)
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(red: 0.98, green: 0.95, blue: 0.86))
        .overlay { Rectangle().strokeBorder(Color.black, lineWidth: 1.5) }
        .rotationEffect(.degrees(-87))
        .frame(width: 48, height: min(height, CGFloat(title.count) * 8 + 36))
        .frame(width: 48, height: height, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        #endif
    }
}

private struct PanelPunkStoryboardPanel: Shape {
    func path(in rect: CGRect) -> Path {
        let slant = min(14, rect.width * 0.07)
        let inset: CGFloat = 3
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + slant + inset, y: rect.minY + inset))
        p.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.minY + inset))
        p.addLine(to: CGPoint(x: rect.maxX - slant - inset, y: rect.maxY - inset))
        p.addLine(to: CGPoint(x: rect.minX + inset, y: rect.maxY - inset))
        p.closeSubpath()
        return p
    }
}
