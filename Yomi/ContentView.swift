//
//  ContentView.swift
//  Yomi
//
//  Created by PacoDealer on 13/03/2026.
//

import SwiftUI

struct ContentView: View {
    @Bindable var router = appRouter
    @State private var settings = AppSettings.shared
    @State private var updatesVM = UpdatesViewModel.shared
    @AppStorage("tabViewCustomization") private var customization = TabViewCustomization()
    @State private var listen = ListenPlayer.shared
    @State private var showListenPlayer = false
    @State private var listenReader: ListenReaderTarget?
    /// Result of a CBZ/EPUB opened from Files or the share sheet ("Open in Yomi", S148).
    @State private var openedFileReport: String?
    /// `yomi://add-repo?url=…` (A9, S212): a repository link waiting for the user's OK — a link never adds one alone.
    @State private var pendingRepoLink: String?
    @State private var repoLinkResult: String?
    /// The device's light/dark setting — the Automatic theme follows it (S142).
    @Environment(\.colorScheme) private var colorScheme
    /// Increase Contrast (S178) strengthens the palette's secondary text and dividers.
    @Environment(\.colorSchemeContrast) private var contrast

    private var palette: YomiTokens.CanvasColors { settings.canvasColors(for: colorScheme, contrast: contrast) }

    /// Visible tabs in the user's chosen order — CustomizeTabsView is iPhone's only way to
    /// reorder/hide tabs, since the system's own sidebar-editing UI never renders in compact
    /// width (see ROADMAP.md's S108 finding). "more" is never hidden (see AppSettings.hiddenTabIDs).
    private var visibleTabIDs: [YomiTabID] {
        settings.tabOrder.compactMap { YomiTabID(rawValue: $0) }
            .filter { !settings.hiddenTabIDs.contains($0.rawValue) }
    }

    var body: some View {
        TabView(selection: $router.selectedTab) {
            ForEach(visibleTabIDs, id: \.self) { id in
                tabContent(for: id)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .toolbarVisibility(.hidden, for: .tabBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 16) {
                Button { router.selectedTab = AppRouter.tabLibrary } label: {
                    Text("PANEL").foregroundStyle(.primary) + Text("PUNK").foregroundStyle(.red)
                }.font(.system(size: 22, weight: .black, design: .default)).buttonStyle(.plain)
                Spacer()
                if router.selectedTab != AppRouter.tabLibrary {
                    Button { router.selectedTab = AppRouter.tabLibrary } label: { Image(systemName: "house") }
                }
                Button { router.selectedTab = AppRouter.tabBrowse } label: { Image(systemName: "magnifyingglass") }
                Button { router.selectedTab = AppRouter.tabUpdates } label: { Image(systemName: "arrow.clockwise") }
                Button { router.selectedTab = AppRouter.tabMore } label: { Image(systemName: "gearshape") }
            }.font(.title3.weight(.semibold)).padding(.horizontal, 20).padding(.vertical, 8)
        }
        .tabViewCustomization($customization)
        // Listening carries on outside the reader (S143): Apple Music's mini-player spot.
        .tabViewBottomAccessory(isEnabled: listen.isActive && listen.readersOpen == 0) {
            ListenMiniPlayer(onOpen: { showListenPlayer = true }, inTabBar: true)
        }
        .sheet(isPresented: $showListenPlayer) {
            ListenPlayerView(onOpenReader: { listenReader = ListenReaderTarget.current() })
        }
        .fullScreenCover(item: $listenReader) { target in
            NavigationStack {
                TextReaderView(novel: target.novel, bridge: target.bridge, chapters: target.chapters,
                               startIndex: target.index)   // its Back button dismisses the cover
            }
            .tint(Color(hex: settings.accentColor))
        }
        // The legacy "pure black" tab-bar override is gone (S142): Midnight is the true-black theme,
        // and the old switch had no UI left, so anyone who had it on was stuck with it.
        .environment(\.yomiCanvas, palette)
        .background(palette.bg.ignoresSafeArea())
        // Extension updates on the Browse tab badge without opening Extensions first — a few seconds in, so it
        // doesn't compete with the launch itself.
        .task {
            try? await Task.sleep(for: .seconds(3))
            await ExtensionUpdates.refreshIfStale()
        }
        .onOpenURL { url in
            if url.scheme == "yomi", url.host == "open" { openTitle(from: url); return }
            // yomi://link?url=<website link> (S196): open a title from its web page.
            if url.scheme == "yomi", url.host == "link" {
                let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "url" })?.value
                if let link, SharedLink.url(in: link) != nil { appRouter.openSharedLink(link) }
                return
            }
            // <scheme>://add-repo?url=<index link> (A9, J2K/Komikku): the "add to app" buttons on repository pages.
            // Accepted from Yomi's own scheme (and tachiyomi/mihon if they are ever registered); always asks first.
            if ["yomi", "tachiyomi", "mihon"].contains(url.scheme ?? ""), url.host == "add-repo" {
                let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "url" })?.value?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let link, let target = URL(string: link), target.scheme == "https", target.host() != nil {
                    pendingRepoLink = link
                } else {
                    repoLinkResult = String(localized: "That isn't a valid repository URL.")
                }
                return
            }
            guard url.isFileURL else { TrackerManager.route(url: url); return }
            Task {
                let report = await Task.detached(priority: .userInitiated) { () -> String in
                    let imported = LocalLibrary.importItems([url])
                    let scan = LocalLibrary.scan()
                    if !imported.imported.isEmpty {
                        return scan.newTitles > 0
                            ? String(localized: "Added to your Library — find it in Browse → Local Files too.")
                            : String(localized: "Added \(scan.newChapters) chapters to a title you already have.")
                    }
                    return imported.skipped.joined(separator: "\n")
                }.value
                openedFileReport = report.isEmpty ? nil : report
            }
        }
        .alert("Add Repository?", isPresented: Binding(get: { pendingRepoLink != nil },
                                                       set: { if !$0 { pendingRepoLink = nil } })) {
            Button("Add") {
                guard let link = pendingRepoLink else { return }
                pendingRepoLink = nil
                Task {
                    do {
                        try await KeiyoushiRepository.shared.addRepository(link)
                        repoLinkResult = String(localized: "Repository added. Its extensions are in Browse → Extensions.")
                    } catch {
                        repoLinkResult = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingRepoLink = nil }
        } message: {
            Text("Only add repositories you trust. Yomi will list the extensions from:\n\(pendingRepoLink ?? "")")
        }
        .alert("Repositories", isPresented: Binding(get: { repoLinkResult != nil },
                                                    set: { if !$0 { repoLinkResult = nil } })) {
            Button("OK") { repoLinkResult = nil }
        } message: {
            Text(repoLinkResult ?? "")
        }
        .alert("Local Files", isPresented: Binding(get: { openedFileReport != nil },
                                                   set: { if !$0 { openedFileReport = nil } })) {
            Button("OK") { openedFileReport = nil }
        } message: {
            Text(openedFileReport ?? "")
        }
    }

    /// `yomi://open?id=…&type=manga|novel` from a Continue Reading widget title (S182) — same route as a tapped
    /// update notification (`AppDelegate`).
    private func openTitle(from url: URL) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let id = query.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return }
        router.selectedTab = AppRouter.tabLibrary
        if query.first(where: { $0.name == "type" })?.value == "novel" {
            router.pendingOpenNovelId = id
        } else {
            router.pendingOpenMangaId = id
        }
    }

    @TabContentBuilder<Int>
    private func tabContent(for id: YomiTabID) -> some TabContent<Int> {
        switch id {
        case .library:
            Tab("Library", systemImage: "books.vertical", value: AppRouter.tabLibrary) {
                LibraryView()
            }
            .customizationID("com.Yomi.Library")

        case .browse:
            Tab("Browse", systemImage: "safari", value: AppRouter.tabBrowse) {
                BrowseView()
            }
            .badge(ExtensionUpdates.count)
            .customizationID("com.Yomi.Browse")

        case .history:
            Tab("History", systemImage: "clock", value: AppRouter.tabHistory) {
                HistoryView()
            }
            .customizationID("com.Yomi.History")

        case .updates:
            Tab("Updates", systemImage: "arrow.clockwise", value: AppRouter.tabUpdates) {
                NavigationStack {
                    UpdatesView()
                }
            }
            .badge(updatesVM.totalCount)
            .customizationID("com.Yomi.Updates")

        case .more:
            Tab("More", systemImage: "ellipsis.circle", value: AppRouter.tabMore) {
                MoreView()
            }
            .customizationID("com.Yomi.More")
        }
    }
}

/// The novel being listened to, to open in the reader from the tab-bar player.
struct ListenReaderTarget: Identifiable {
    let id = UUID()
    let novel: Novel
    let bridge: JSBridge
    let chapters: [NovelChapter]
    let index: Int

    static func current() -> ListenReaderTarget? {
        let p = ListenPlayer.shared
        guard let novel = p.novel, let bridge = p.bridge, p.chapters.indices.contains(p.chapterIndex) else { return nil }
        // Open at the sentence being read, not wherever the chapter list last had it.
        var chapters = p.chapters
        chapters[p.chapterIndex].lastScrollPercent = p.progress
        return ListenReaderTarget(novel: novel, bridge: bridge, chapters: chapters, index: p.chapterIndex)
    }
}

#Preview {
    ContentView()
}
