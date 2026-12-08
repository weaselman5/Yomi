import SwiftUI
import Kingfisher

// MARK: - BrowseView
//
// Design spec: YOMI Screens.dc.html N.06 (Browse) + N.16 (Browse — search).
// Three tabs, like Tachimanga: Sources (installed sources to browse), Extensions (install / update / repos —
// PluginsView embedded) and Migrate.

struct BrowseView: View {
    @State private var extensionManager = ExtensionManager.shared
    @State private var settings         = AppSettings.shared
    @Environment(\.yomiCanvas) private var canvas
    @State private var suwayomiSources: [SuwayomiSource] = []
    @State private var suwayomiLoading  = false
    /// A load that genuinely failed, kept distinct from "never loaded" — otherwise an unreachable
    /// self-hosted server looks identical to a feature the user simply hasn't opened yet (#146).
    @State private var suwayomiError: String? = nil
    @State private var opdsError: String? = nil
    @State private var opdsRootFeed: OPDSFeed? = nil
    @State private var opdsRootEntries: [OPDSEntry] = []
    @State private var opdsNextHref: String? = nil
    @State private var opdsLoading = false
    @State private var opdsLoadingMore = false
    @State private var showSearch = false
    /// The link Search all sources starts with (S196); a new link makes a new search screen.
    @State private var searchSeed = ""
    @State private var tab: BrowseTab = .sources
    @State private var catalogService = PluginCatalogService.shared
    @State private var keiyoushi = KeiyoushiRepository.shared
    /// Plugin id → is it a novel plugin. Seeded from the in-memory cache so a revisit sorts instantly.
    @State private var pluginIsNovel: [String: Bool] = PluginKindCache.isNovel

    enum BrowseTab: String, CaseIterable {
        case sources = "Sources"
        case collections = "Explore"
        case web = "Web Sources"
        case extensions = "Extensions"
        case migrate = "Migrate"
    }

    /// Plugin + Keiyoushi updates waiting — shown on the Extensions tab (and on the Browse tab icon).
    private var updateCount: Int { ExtensionUpdates.count }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                tabStrip
                switch tab {
                case .sources: sourcesTab
                case .collections: PanelPunkBrowseCollections()
                case .web: PanelPunkWebLinksView(storageKey: "panelpunk.webSources")
                case .extensions: PluginsView(embedded: true)
                case .migrate: MigrateView(embedded: true)
                }
            }
            .background(PanelPunkPaperBackground().ignoresSafeArea())
            .navigationTitle("Browse")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showSearch) { SearchScreen(seed: searchSeed).id(searchSeed) }
        }
        .task { await ExtensionUpdates.refreshIfStale() }
        .onChange(of: appRouter.pendingSharedLink, initial: true) { _, link in
            guard let link else { return }
            appRouter.pendingSharedLink = nil
            tab = .sources
            // A search (and the title an earlier link opened) may still be on screen: close it, then open afresh.
            if showSearch {
                showSearch = false
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    searchSeed = link
                    showSearch = true
                }
            } else {
                searchSeed = link
                showSearch = true
            }
        }
        // "Add Sources" (Library) and first run land here.
        .onChange(of: appRouter.openBrowseExtensions, initial: true) { _, open in
            if open {
                tab = .extensions
                appRouter.openBrowseExtensions = false
            }
        }
    }

    // MARK: Tab strip

    private var tabStrip: some View {
        HStack(spacing: 0) {
            ForEach(BrowseTab.allCases, id: \.self) { item in
                Button {
                    tab = item
                } label: {
                    VStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Text(LocalizedStringKey(item.rawValue))
                                .font(.subheadline.weight(.semibold))
                            if item == .extensions && updateCount > 0 {
                                Text("\(updateCount)")
                                    .font(.caption2.weight(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(AppSettings.shared.accentForeground)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor, in: Capsule())
                            }
                        }
                        .foregroundStyle(tab == item ? Color.accentColor : canvas.textSecondary)
                        Capsule()
                            .fill(tab == item ? Color.accentColor : .clear)
                            .frame(width: 44, height: 3)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
        .padding(.top, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(canvas.hairline).frame(height: 1) }
    }

    // MARK: Sources

    @ViewBuilder
    private var sourcesTab: some View {
        let hasSuwayomi = SuwayomiService.shared.isEnabled
        let hasOPDS     = OPDSService.shared.isEnabled
        let hasKeiyoushi = !keiyoushi.installed.isEmpty
        if extensionManager.installed.isEmpty && !hasSuwayomi && !hasOPDS && !hasKeiyoushi {
            // Local files need no extension, so the row stays reachable on a fresh install (S148).
            VStack(spacing: 0) {
                localSection
                emptyState
            }
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    searchPill
                    if !pinnedItems.isEmpty { sourceSection("Pinned", pinnedItems) }
                    if !recentItems.isEmpty { sourceSection("Last Used", recentItems) }
                    if !mangaItems.isEmpty { sourceSection("Manga", mangaItems, count: mangaItems.count) }
                    if !novelItems.isEmpty { sourceSection("Novels", novelItems, count: novelItems.count) }
                    if hasSuwayomi { suwayomiSection }
                    if hasOPDS { opdsSection }
                    localSection
                    if !turnedOffItems.isEmpty { turnedOffSection }
                    Color.clear.frame(height: 24)
                }
            }
            .task {
                if hasSuwayomi && suwayomiSources.isEmpty { await loadSuwayomiSources() }
                if hasOPDS && opdsRootFeed == nil { await loadOPDSRoot() }
            }
            .task(id: extensionManager.installed.map(\.id)) { await classifyPlugins() }
        }
    }

    // MARK: Source items

    /// Plugins and Keiyoushi extensions in one list. Keiyoushi extensions are always manga; a plugin is a novel
    /// source when its script is an LNReader plugin. Until a new plugin is classified it counts as manga.
    private var allItems: [BrowseSourceItem] {
        (extensionManager.installed.map { .plugin($0, isNovel: pluginIsNovel[$0.id] ?? false) }
            + keiyoushi.installed.map { .keiyoushi($0) })
            .filter { !$0.isHiddenBySafeMode }
    }

    private func sorted(_ items: [BrowseSourceItem]) -> [BrowseSourceItem] {
        items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Sources the user turned off (S196) sit in their own section at the bottom, out of every other list.
    private func isTurnedOff(_ item: BrowseSourceItem) -> Bool {
        let off = Set(settings.turnedOffSourceIds)
        return !item.sourceIds.isEmpty && item.sourceIds.allSatisfy(off.contains)
    }

    private var activeItems: [BrowseSourceItem] { allItems.filter { !isTurnedOff($0) } }
    private var mangaItems: [BrowseSourceItem] { sorted(activeItems.filter { !$0.isNovel }) }
    private var novelItems: [BrowseSourceItem] { sorted(activeItems.filter(\.isNovel)) }
    private var turnedOffItems: [BrowseSourceItem] { sorted(allItems.filter(isTurnedOff)) }

    /// The last 3 sources opened, most recent first, leaving out pinned ones (they're listed above). A Keiyoushi
    /// entry is one language of an extension, so it opens that language directly.
    private var recentItems: [BrowseSourceItem] {
        let pinned = Set(settings.pinnedSourceKeys)
        return Array(items(for: settings.recentSourceKeys.filter { !pinned.contains($0) }).prefix(3))
    }

    /// Pinned sources in pin order (context menu → Pin, S170). Uninstalled ones drop out until reinstalled.
    private var pinnedItems: [BrowseSourceItem] { items(for: settings.pinnedSourceKeys) }

    private func items(for keys: [String]) -> [BrowseSourceItem] {
        keys.compactMap { key in
            if let id = BrowseSourceKey.pluginId(key),
               let ext = extensionManager.installed.first(where: { $0.id == id }) {
                return .plugin(ext, isNovel: pluginIsNovel[id] ?? false)
            }
            if let sourceId = BrowseSourceKey.keiyoushiSourceId(key),
               let ext = keiyoushi.installedExtension(forSourceId: sourceId),
               let source = ext.info.sources.first(where: { $0.id == sourceId }) {
                return .keiyoushiSource(ext, source)
            }
            return nil
        }
        .filter { !$0.isHiddenBySafeMode && !isTurnedOff($0) }
    }

    @ViewBuilder
    private func turnOffButton(_ item: BrowseSourceItem) -> some View {
        if isTurnedOff(item) {
            Button { settings.setSources(item.sourceIds, turnedOff: false) } label: {
                Label("Turn on", systemImage: "power")
            }
        } else {
            Button { settings.setSources(item.sourceIds, turnedOff: true) } label: {
                Label("Turn off", systemImage: "power")
            }
        }
    }

    /// Turned-off sources (S196): still installed, dimmed, and skipped by search and library updates.
    private var turnedOffSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Turned Off", count: turnedOffItems.count)
            Text("Not searched and not checked for updates. Touch and hold one to turn it back on.")
                .font(.footnote)
                .foregroundStyle(canvas.textSecondary)
                .padding(.horizontal, YomiTokens.Layout.screenMargin)
            VStack(spacing: 0) {
                ForEach(turnedOffItems) { item in
                    sourceLink(item).opacity(0.5)
                }
            }
            .padding(.horizontal, YomiTokens.Layout.screenMargin)
        }
        .padding(.top, 28)
    }

    @ViewBuilder
    private func pinButton(_ key: String) -> some View {
        let pinned = settings.pinnedSourceKeys.contains(key)
        Button { settings.togglePinned(key) } label: {
            Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
        }
    }

    /// "Manga      5" — the Library's Apple Music-style section title (S138/S140).
    private func sectionTitle(_ title: LocalizedStringKey, count: Int? = nil) -> some View {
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
        .padding(.bottom, 4)
    }

    private func sourceSection(_ title: LocalizedStringKey, _ items: [BrowseSourceItem], count: Int? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(title, count: count)

            VStack(spacing: 0) {
                ForEach(items) { item in
                    sourceLink(item)
                }
            }
            .padding(.horizontal, YomiTokens.Layout.screenMargin)
        }
        .padding(.top, 28)
    }

    /// Names more than one installed source shares (e.g. Asura Scans as a plugin and as a Keiyoushi extension) —
    /// those rows also say where they come from, or they'd be indistinguishable.
    private var duplicateNames: Set<String> {
        let names = allItems.map { $0.name.lowercased() }
        return Set(names.filter { name in names.filter { $0 == name }.count > 1 })
    }

    @ViewBuilder
    private func sourceLink(_ item: BrowseSourceItem) -> some View {
        let origin = duplicateNames.contains(item.name.lowercased()) ? item.origin : ""
        switch item {
        case .plugin(let ext, let isNovel):
            NavigationLink {
                SourceBrowseView(ext: ext)
            } label: {
                SourceRow(name: ext.name, iconURL: ext.iconURL,
                          subtitle: "\(SourceLanguage.displayName(for: ext.language)) · \(isNovel ? String(localized: "Novels") : String(localized: "Manga"))\(origin)",
                          isNSFW: ext.isNSFW)
            }
            .buttonStyle(.plain)
            .contextMenu {
                pinButton(BrowseSourceKey.plugin(ext.id))
                turnOffButton(item)
                Button(role: .destructive) {
                    extensionManager.remove(ext)
                } label: {
                    Label("Uninstall", systemImage: "trash")
                }
            }
        case .keiyoushi(let ext):
            let sources = ext.enabledSources
            NavigationLink {
                if sources.count == 1, let only = sources.first {
                    KeiyoushiBrowseView(source: only)
                } else {
                    KeiyoushiLanguagesView(packageName: ext.id)
                }
            } label: {
                SourceRow(name: ext.info.name, iconURL: URL(string: ext.info.iconURL),
                          subtitle: sources.count == 1
                              ? "\(SourceLanguage.displayName(for: sources[0].lang)) · Manga\(origin)"
                              : "\(sources.count) languages · Manga\(origin)",
                          isNSFW: ext.info.isNSFW, isMihonIcon: true)
            }
            .buttonStyle(.plain)
            .contextMenu {
                // One language pins that language; an extension with several is pinned from its language list.
                if sources.count == 1, let only = sources.first { pinButton(BrowseSourceKey.keiyoushi(only.id)) }
                turnOffButton(item)
            }
        case .keiyoushiSource(let ext, let source):
            NavigationLink {
                KeiyoushiBrowseView(source: source)
            } label: {
                SourceRow(name: ext.info.name, iconURL: URL(string: ext.info.iconURL),
                          subtitle: "\(SourceLanguage.displayName(for: source.lang)) · Manga\(origin)", isNSFW: ext.info.isNSFW, isMihonIcon: true)
            }
            .buttonStyle(.plain)
            .contextMenu {
                pinButton(BrowseSourceKey.keiyoushi(source.id))
                turnOffButton(item)
            }
        }
    }

    /// Reads each installed plugin's script once, off the main actor, to tell novel plugins from manga ones.
    private func classifyPlugins() async {
        let unknown = extensionManager.installed.map(\.id).filter { pluginIsNovel[$0] == nil }
        guard !unknown.isEmpty else { return }
        let found = await Task.detached(priority: .userInitiated) { () -> [String: Bool] in
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            var result: [String: Bool] = [:]
            for id in unknown {
                let url = docs.appendingPathComponent("Extensions/\(id).js")
                result[id] = (try? String(contentsOf: url, encoding: .utf8))?.contains("popularNovels") ?? false
            }
            return result
        }.value
        pluginIsNovel.merge(found) { _, new in new }
        PluginKindCache.isNovel = pluginIsNovel
    }

    private var emptyState: some View {
        YomiEmptyState(
            systemImage: "puzzlepiece.extension",
            title: "No sources installed",
            message: "Add a repository and its extensions in the Extensions tab.",
            actionLabel: "Open Extensions",
            actionIcon: "puzzlepiece.extension"
        ) {
            tab = .extensions
        }
    }

    // MARK: Search pill (N.06)

    private var searchPill: some View {
        Button { searchSeed = ""; showSearch = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15))
                Text("Search all sources")
                    .font(.body)
                Spacer()
            }
            .foregroundStyle(canvas.textSecondary)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(canvas.surface2, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, YomiTokens.Layout.screenMargin)
        .padding(.top, 8)
    }

    // MARK: Suwayomi section

    @ViewBuilder
    private var suwayomiSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Suwayomi Server")

            if suwayomiLoading {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
            } else if suwayomiSources.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if let suwayomiError {
                        Text("Couldn't reach the Suwayomi server — \(suwayomiError)")
                            .font(YomiTokens.Font.grotesk(YomiTokens.TypeScale.footnote))
                            .foregroundStyle(canvas.textSecondary)
                    }
                    Button(suwayomiError == nil ? "Load sources" : "Try again") {
                        Task { await loadSuwayomiSources() }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    ForEach(suwayomiSources) { src in
                        NavigationLink {
                            SuwayomiBrowseView(source: src)
                        } label: {
                            HStack(spacing: 12) {
                                KFImage(URL(string: "\(SuwayomiService.shared.baseURL)\(src.iconUrl)"))
                                    .placeholder { Image(systemName: "network").foregroundStyle(canvas.textSecondary) }
                                    .fade(duration: 0.2)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 36, height: 36)
                                    .clipShape(RoundedRectangle(cornerRadius: 9))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(src.name)
                                        .font(YomiTokens.Font.grotesk(YomiTokens.TypeScale.body))
                                        .foregroundStyle(canvas.textPrimary)
                                    Text(src.lang.uppercased())
                                        .font(YomiTokens.Font.mono(11))
                                        .foregroundStyle(canvas.textSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(canvas.textSecondary.opacity(0.6))
                            }
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                            .overlay(alignment: .bottom) { Rectangle().fill(canvas.hairline).frame(height: 1) }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.top, 22)
    }

    // MARK: Local files (S148)

    private var localSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("On This iPhone")
            NavigationLink {
                LocalSourceView()
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "folder.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 44, height: 44)
                        .background(canvas.textSecondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Local Files")
                            .font(.body)
                            .foregroundStyle(canvas.textPrimary)
                        Text("CBZ, CBR, CB7, EPUB and image folders")
                            .font(.subheadline)
                            .foregroundStyle(canvas.textSecondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(canvas.textSecondary.opacity(0.6))
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
        }
        .padding(.top, 22)
    }

    // MARK: OPDS section

    @ViewBuilder
    private var opdsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("OPDS Library")

            if opdsLoading {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
            } else if opdsRootFeed != nil {
                VStack(spacing: 0) {
                    ForEach(opdsRootEntries) { entry in
                        NavigationLink {
                            OPDSBrowseView(title: entry.title, feedHref: entry.navigationHref ?? OPDSService.shared.baseURL)
                        } label: {
                            opdsRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                    }
                    // A paginated OPDS root (Calibre-Web/Komga page by default) would otherwise
                    // silently truncate to page 1 with no indication more exists. See finding #87.
                    if opdsNextHref != nil {
                        HStack {
                            Spacer()
                            if opdsLoadingMore {
                                ProgressView()
                            } else {
                                Button("Load More") { Task { await loadMoreOPDSRoot() } }
                            }
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, 16)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let opdsError {
                        Text("Couldn't reach the OPDS server — \(opdsError)")
                            .font(YomiTokens.Font.grotesk(YomiTokens.TypeScale.footnote))
                            .foregroundStyle(canvas.textSecondary)
                    }
                    Button(opdsError == nil ? "Load library" : "Try again") {
                        Task { await loadOPDSRoot() }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
        .padding(.top, 22)
    }

    private func opdsRow(entry: OPDSEntry) -> some View {
        HStack(spacing: 12) {
            if let coverURL = OPDSService.shared.coverURL(for: entry) {
                KFImage(coverURL)
                    .placeholder { Image(systemName: "folder").foregroundStyle(canvas.textSecondary) }
                    .fade(duration: 0.2)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
            } else {
                Image(systemName: "folder")
                    .frame(width: 36, height: 36)
                    .foregroundStyle(canvas.textSecondary)
            }
            Text(entry.title)
                .font(YomiTokens.Font.grotesk(YomiTokens.TypeScale.body))
                .foregroundStyle(canvas.textPrimary)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(canvas.textSecondary.opacity(0.6))
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(canvas.hairline).frame(height: 1) }
    }

    private func loadSuwayomiSources() async {
        suwayomiLoading = true
        suwayomiError = nil
        do {
            let sources = try await SuwayomiService.shared.fetchSources()
            await MainActor.run {
                suwayomiSources = sources.filter { !$0.isNsfw || settings.allowsAdultExtensions }
                suwayomiLoading = false
            }
        } catch {
            await MainActor.run {
                suwayomiError = error.localizedDescription
                suwayomiLoading = false
            }
        }
    }

    private func loadOPDSRoot() async {
        opdsLoading = true
        opdsError = nil
        do {
            let feed = try await OPDSService.shared.fetchFeed(href: OPDSService.shared.baseURL)
            await MainActor.run {
                opdsRootFeed = feed
                opdsRootEntries = feed.entries
                opdsNextHref = feed.nextPageHref
                opdsLoading  = false
            }
        } catch {
            await MainActor.run {
                opdsError = error.localizedDescription
                opdsLoading = false
            }
        }
    }

    private func loadMoreOPDSRoot() async {
        guard !opdsLoadingMore, let href = opdsNextHref else { return }
        opdsLoadingMore = true
        do {
            let feed = try await OPDSService.shared.fetchFeed(href: href)
            await MainActor.run {
                opdsRootEntries.append(contentsOf: feed.entries)
                opdsNextHref = feed.nextPageHref
                opdsLoadingMore = false
            }
        } catch {
            // A failed "Load More" keeps the already-loaded page 1 on screen, so the error goes in
            // the same slot the empty state uses rather than replacing working content.
            await MainActor.run {
                opdsError = error.localizedDescription
                opdsLoadingMore = false
            }
        }
    }
}

// MARK: - SourceIconBadge
//
// Gradient-initials icon chip (N.06 installed-source rows). Falls back to a stable,
// name-derived gradient + initials when the source has no icon or it fails to load.

struct SourceIconBadge: View {
    let name: String
    let iconURL: URL?
    var size: CGFloat = 36
    /// Mihon extension icons are Android launcher icons with a transparent margin all round; zoomed so the artwork
    /// fills the badge like every other icon.
    var isMihonIcon = false

    private static let gradients: [[Color]] = [
        [Color(hex: "#7A1C14"), Color(hex: "#C23A2B")],
        [Color(hex: "#1C4A63"), Color(hex: "#2F7EA0")],
        [Color(hex: "#324E7A"), Color(hex: "#5878B0")],
        [Color(hex: "#4A3D22"), Color(hex: "#7D6A3A")],
        [Color(hex: "#265036"), Color(hex: "#3F8058")],
        [Color(hex: "#5F2749"), Color(hex: "#A6427E")],
    ]

    private var initials: String {
        let letters = name.split(separator: " ").prefix(2).compactMap { $0.first }
        return String(letters).uppercased()
    }

    private var gradient: [Color] {
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return SourceIconBadge.gradients[sum % SourceIconBadge.gradients.count]
    }

    var body: some View {
        // The image lives in an overlay so a non-square icon can't widen the badge (it shifted rows, S140).
        // The gradient is only the fallback: behind a real icon it showed through the icon's transparent margin
        // as a coloured border (Keiyoushi icons, S150).
        Color.clear
            .frame(width: size, height: size)
            .overlay {
                if let iconURL {
                    KFImage(iconURL)
                        .diskCacheExpiration(.days(120))
                        .placeholder { fallback }
                        .fade(duration: 0.2)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(isMihonIcon ? 1.2 : 1)
                } else {
                    fallback
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
    }

    private var fallback: some View {
        LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay { initialsText }
    }

    private var initialsText: some View {
        Text(initials)
            .font(.system(size: size * 0.36, weight: .semibold))
            .foregroundStyle(.white)
    }
}

// MARK: - SourceRow

private struct SourceRow: View {
    let name: String
    let iconURL: URL?
    let subtitle: String
    let isNSFW: Bool
    var isMihonIcon = false
    @Environment(\.yomiCanvas) private var canvas

    var body: some View {
        HStack(spacing: 14) {
            SourceIconBadge(name: name, iconURL: iconURL, size: 44, isMihonIcon: isMihonIcon)

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body)
                    .foregroundStyle(canvas.textPrimary)
                    .lineLimit(1)
                Text(isNSFW ? "\(subtitle) · 18+" : subtitle)
                    .font(.subheadline)
                    .foregroundStyle(canvas.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(canvas.textSecondary.opacity(0.6))
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle().fill(canvas.hairline).frame(height: 0.5).padding(.leading, 58)
        }
    }
}

// MARK: - Browse source items

/// One row in Browse's source list.
private enum BrowseSourceItem: Identifiable {
    case plugin(Extension, isNovel: Bool)
    /// A whole Keiyoushi extension — one row even when it serves many languages.
    case keiyoushi(InstalledKeiyoushiExtension)
    /// One language of a Keiyoushi extension (Last used remembers the exact language opened).
    case keiyoushiSource(InstalledKeiyoushiExtension, KeiyoushiSource)

    var id: String {
        switch self {
        case .plugin(let ext, _): return BrowseSourceKey.plugin(ext.id)
        case .keiyoushi(let ext): return "keiext:\(ext.id)"
        case .keiyoushiSource(_, let source): return BrowseSourceKey.keiyoushi(source.id)
        }
    }

    var name: String {
        switch self {
        case .plugin(let ext, _): return ext.name
        case .keiyoushi(let ext), .keiyoushiSource(let ext, _): return ext.info.name
        }
    }

    var isNovel: Bool {
        if case .plugin(_, let isNovel) = self { return isNovel }
        return false
    }

    /// The Yomi source ids behind this row (what titles store in `sourceId`). A whole Keiyoushi extension is every
    /// language it has, so turning it off also covers languages turned on later.
    var sourceIds: [String] {
        switch self {
        case .plugin(let ext, _): return [ext.id]
        case .keiyoushi(let ext): return ext.info.sources.map { KeiyoushiMapping.sourcePrefix + $0.id }
        case .keiyoushiSource(_, let source): return [KeiyoushiMapping.sourcePrefix + source.id]
        }
    }

    /// True when Safe Mode hides this source.
    var isHiddenBySafeMode: Bool {
        switch self {
        case .plugin(let ext, _): return AppSettings.shared.safeMode && ext.isNSFW
        case .keiyoushi(let ext), .keiyoushiSource(let ext, _): return SafeMode.hides(ext.info)
        }
    }

    /// Subtitle suffix naming where the source comes from, shown only when two sources share a name.
    var origin: String {
        if case .plugin = self { return " · Yomi" }
        return " · Keiyoushi"
    }
}

/// Keys stored in `AppSettings.recentSourceKeys`.
enum BrowseSourceKey {
    static func plugin(_ id: String) -> String { "js:\(id)" }
    static func keiyoushi(_ sourceId: String) -> String { "kei:\(sourceId)" }
    static func pluginId(_ key: String) -> String? { key.hasPrefix("js:") ? String(key.dropFirst(3)) : nil }
    static func keiyoushiSourceId(_ key: String) -> String? { key.hasPrefix("kei:") ? String(key.dropFirst(4)) : nil }
}

/// Which installed plugins are novel plugins, so Browse doesn't re-read every script. Saved across launches:
/// in memory only, the first frame after a cold launch listed every novel plugin under Manga (#172).
enum PluginKindCache {
    private static let key = "pluginKindIsNovel"
    static var isNovel: [String: Bool] = (UserDefaults.standard.dictionary(forKey: key) as? [String: Bool]) ?? [:] {
        didSet { UserDefaults.standard.set(isNovel, forKey: key) }
    }
}

// MARK: - SearchScreen

private struct SearchScreen: View {
    /// A shared link (S196) to start with; "" = an empty search.
    var seed: String = ""
    var body: some View {
        GlobalSearchView(initialQuery: seed)
    }
}

// MARK: - GlobalSearchView

struct GlobalSearchView: View {
    @State private var extensionManager = ExtensionManager.shared
    @State private var searchQuery: String
    @State private var isSearchPresented = true
    /// S196: a pasted or shared link — what it resolved to, and whether that is still being worked out.
    @State private var linkResult: LinkResult? = nil
    @State private var isResolvingLink = false
    @State private var openedFromLink: LinkResult? = nil
    /// Set when no source could open the link and the search runs on its words instead.
    @State private var linkFallbackWords: String? = nil

    init(initialQuery: String = "") {
        _searchQuery = State(initialValue: initialQuery)
    }

    /// A title a link opened. Identity is per resolve, so opening the same link twice pushes again.
    struct LinkResult: Identifiable, Hashable {
        let id = UUID()
        let manga: Manga?
        let novel: Novel?
        let bridge: JSBridge?
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }
    @State private var sections: [SearchSection] = []
    @State private var pendingCount = 0
    @State private var debounceTask: Task<Void, Never>? = nil
    @Environment(\.yomiCanvas) private var canvas

    struct SearchSection: Identifiable {
        let id: String
        let sourceName: String
        let isNovel: Bool
        var mangas: [Manga]
        let novels: [NovelItem]
        let bridge: JSBridge?
    }

    var body: some View {
        Group {
            if extensionManager.installed.isEmpty && KeiyoushiRepository.shared.installed.isEmpty {
                YomiEmptyState(
                    systemImage: "puzzlepiece.extension",
                    title: "No sources installed",
                    message: "Add an extension from Browse → Extensions before searching."
                )
            } else if isResolvingLink {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Opening link…")
                        .font(YomiTokens.Font.mono(12))
                        .foregroundStyle(canvas.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let linkResult {
                linkResultView(linkResult)
            } else if pendingCount > 0 && sections.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Searching \(pendingCount) sources…")
                        .font(YomiTokens.Font.mono(12))
                        .foregroundStyle(canvas.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !sections.isEmpty {
                resultsList
            } else if let words = linkFallbackWords {
                if words.isEmpty {
                    YomiEmptyState(systemImage: "link",
                                   title: "Couldn't open this link",
                                   message: "None of your sources opens links from this website.")
                } else {
                    ContentUnavailableView.search(text: words)
                }
            } else if searchQuery.count >= 2 {
                ContentUnavailableView.search(text: searchQuery)
            } else if searchQuery.isEmpty {
                YomiEmptyState(
                    systemImage: "magnifyingglass",
                    title: "Search all sources",
                    message: "Results stream in from all your installed sources. Paste a link to a title to open it."
                )
            } else {
                YomiEmptyState(
                    systemImage: "magnifyingglass",
                    title: "Keep typing",
                    message: "Type at least 2 characters to search."
                )
            }
        }
        .navigationTitle("Search")
        .searchable(text: $searchQuery, isPresented: $isSearchPresented, prompt: "Search titles or paste a link")
        .onChange(of: searchQuery, initial: true) { _, newValue in
            scheduleSearch(query: newValue)
        }
        .navigationDestination(item: $openedFromLink) { result in
            linkDestination(result)
        }
    }

    // MARK: Link (S196)

    @ViewBuilder
    private func linkDestination(_ result: LinkResult) -> some View {
        if let manga = result.manga {
            MangaDetailView(manga: manga)
        } else if let novel = result.novel {
            NovelDetailView(novel: novel, bridge: result.bridge)
        }
    }

    /// The opened title stays here as one cover, so Back from it doesn't land on an empty screen.
    private func linkResultView(_ result: LinkResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("From this link")
                .font(YomiTokens.Font.grotesk(YomiTokens.TypeScale.headline, weight: .medium))
                .foregroundStyle(canvas.textPrimary)
            if let manga = result.manga {
                MangaCoverCell(manga: manga).frame(width: 108)
            } else if let novel = result.novel, let bridge = result.bridge {
                NovelCoverCell(novel: novel, bridge: bridge).frame(width: 108)
            }
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openLink(_ link: URL) {
        isResolvingLink = true
        debounceTask = Task {
            // Typed letter by letter, a link is "complete" at every step — wait until the typing stops.
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            let target = await SharedLinkResolver.resolve(link)
            guard !Task.isCancelled else { return }
            isResolvingLink = false
            switch target {
            case .manga(let manga):
                let result = LinkResult(manga: manga, novel: nil, bridge: nil)
                linkResult = result
                openedFromLink = result
            case .novel(let novel, let bridge):
                let result = LinkResult(manga: nil, novel: novel, bridge: bridge)
                linkResult = result
                openedFromLink = result
            case .search(let words):
                linkFallbackWords = words
                if words.count >= 2 { await runParallelSearch(query: words) }
            }
        }
    }

    // MARK: Results

    private var resultsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22, pinnedViews: [.sectionHeaders]) {
                if let words = linkFallbackWords, !words.isEmpty {
                    Text("No source opens this link directly. Results for \u{201C}\(words)\u{201D}.")
                        .font(.footnote)
                        .foregroundStyle(canvas.textSecondary)
                        .padding(.horizontal, 16)
                }
                ForEach(sections) { section in
                    sectionView(section)
                }
                if pendingCount > 0 {
                    HStack {
                        ProgressView()
                        Text("Searching \(pendingCount) more…")
                            .font(YomiTokens.Font.mono(12))
                            .foregroundStyle(canvas.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
            }
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func sectionView(_ section: SearchSection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .lastTextBaseline) {
                Text(section.sourceName)
                    .font(YomiTokens.Font.grotesk(YomiTokens.TypeScale.headline, weight: .medium))
                    .foregroundStyle(canvas.textPrimary)
                Spacer()
                Text("\(section.isNovel ? section.novels.count : section.mangas.count)")
                    .font(YomiTokens.Font.mono(11))
                    .foregroundStyle(canvas.textSecondary)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    if section.isNovel, let bridge = section.bridge {
                        ForEach(section.novels, id: \.path) { item in
                            let novel = Novel(
                                id: "\(section.id)_\(item.path)", path: item.path, sourceId: section.id,
                                title: item.name, coverURL: URL(string: item.cover ?? ""),
                                summary: nil, author: nil,
                                status: "unknown", genres: [],
                                inLibrary: false, lastReadAt: nil,
                                lastUpdatedAt: nil, readingSeconds: 0,
                                readingStatus: .none, notes: nil
                            )
                            NovelCoverCell(novel: novel, bridge: bridge)
                                .frame(width: 108)
                        }
                    } else {
                        ForEach(section.mangas) { manga in
                            MangaCoverCell(manga: manga)
                                .frame(width: 108)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: Search logic

    private func scheduleSearch(query: String) {
        debounceTask?.cancel()
        linkResult = nil
        linkFallbackWords = nil
        isResolvingLink = false
        if let link = SharedLink.url(in: query) {
            sections = []
            pendingCount = 0
            openLink(link)
            return
        }
        guard query.count >= 2 else {
            sections = []
            pendingCount = 0
            return
        }
        sections = []
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await runParallelSearch(query: query)
        }
    }

    private func runParallelSearch(query: String) async {
        let safe = SafeMode.filter
        let off = Set(AppSettings.shared.turnedOffSourceIds)
        let sources = extensionManager.installed.filter { !safe.hidesSource($0.id) && !off.contains($0.id) }
        let keiyoushi = KeiyoushiJVMHost.isAvailable ? KeiyoushiRepository.shared.installedSources.map(\.source)
            .filter {
                let id = KeiyoushiMapping.sourcePrefix + $0.id
                return !safe.hidesSource(id) && !off.contains(id)
            } : []
        guard !Task.isCancelled, searchQuery == query || linkFallbackWords == query else { return }
        pendingCount = sources.count + keiyoushi.count

        await withTaskGroup(of: SearchSection?.self) { group in
            for ext in sources {
                let extId   = ext.id
                let extName = ext.name
                group.addTask {
                    await Task.detached(priority: .userInitiated) {
                        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        let url = docs
                            .appendingPathComponent("Extensions", isDirectory: true)
                            .appendingPathComponent("\(extId).js")
                        guard let bridge = JSBridge(scriptURL: url) else { return nil }
                        if bridge.isLNReaderPlugin {
                            let items = bridge.searchNovels(query: query, page: 1)
                            guard !items.isEmpty else { return nil }
                            return SearchSection(id: extId, sourceName: extName, isNovel: true,
                                                mangas: [], novels: items, bridge: bridge)
                        } else {
                            let items = bridge.searchManga(query: query, page: 1, sourceId: extId)
                            guard !items.isEmpty else { return nil }
                            return SearchSection(id: extId, sourceName: extName, isNovel: false,
                                                mangas: items, novels: [], bridge: bridge)
                        }
                    }.value
                }
            }
            for source in keiyoushi {
                let id = source.id
                let name = source.name
                group.addTask {
                    guard let page = try? await KeiyoushiBridge.shared.search(sourceId: id, query: query, page: 1)
                    else { return nil }
                    var seen = Set<String>()
                    let mangas = (page.mangas ?? []).map { KeiyoushiMapping.manga(from: $0, sourceId: id) }
                        .filter { seen.insert($0.id).inserted }
                    guard !mangas.isEmpty else { return nil }
                    return SearchSection(id: KeiyoushiMapping.sourcePrefix + id, sourceName: name,
                                         isNovel: false, mangas: mangas, novels: [], bridge: nil)
                }
            }
            for await result in group {
                guard !Task.isCancelled, searchQuery == query || linkFallbackWords == query else { group.cancelAll(); return }
                await MainActor.run {
                    pendingCount = max(0, pendingCount - 1)
                    if var section = result {
                        section.mangas = section.mangas.filter { !SafeMode.hidesGenres($0.genres) }
                        let label = (section.sourceName + " " + section.id).lowercased()
                            .filter { $0.isLetter || $0.isNumber }
                        if label.contains("batcave") {
                            sections.insert(section, at: 0)
                        } else {
                            sections.append(section)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - SourceBrowseView

struct SourceBrowseView: View {
    let ext: Extension

    enum FeedTab: String, CaseIterable {
        case popular = "Popular"
        case latest  = "Latest"
    }

    // MARK: State

    @State private var mangas: [Manga] = []
    @State private var novels: [Novel] = []
    @State private var bridge: JSBridge? = nil
    @State private var isNovelSource = false
    @State private var supportsLatest = false
    @State private var selectedFeed: FeedTab = .popular
    @State private var isLoading = false
    @State private var errorMessage: String? = nil
    @State private var searchText = ""
    /// #218 (S188): what the source's own search returned for `submittedQuery` (nil = not searched). Typing still
    /// filters the loaded titles instantly; pressing Search asks the source, which finds titles not loaded yet.
    @State private var searchedMangas: [Manga]? = nil
    @State private var searchedNovels: [Novel]? = nil
    @State private var submittedQuery = ""
    @State private var isSearchingSource = false
    @State private var currentPage = 1
    @State private var isLoadingMore = false
    /// Bumped by every fresh load (feed, filters): a page still loading for the old list must not land in the new one.
    @State private var loadGeneration = 0
    @State private var hasMoreContent = true

    /// Hard backstop for sources whose pagination never returns an empty page (e.g. AquaManga,
    /// Known Issue #9) — paired with the dedup check below, which is the primary termination signal.
    private let maxPage = 300
    @State private var showCFBypass = false
    /// The plugin's own filters (LNReader `plugin.filters`, S170): its defaults, and what's applied (nil = defaults).
    @State private var filterDefaults: [PluginFilter] = []
    @State private var appliedFilters: [PluginFilter]? = nil
    @State private var showFilters = false
    @State private var bypassAttempted = false
    @State private var isBypassing = false
    @State private var autoBypassFailed = false

    private let columns = [
        GridItem(.adaptive(minimum: 100, maximum: 160), spacing: 12, alignment: .top)
    ]

    // MARK: Filtered Content

    private var filteredMangas: [Manga] {
        if !searchText.isEmpty, let searchedMangas { return searchedMangas.filter { !SafeMode.hidesGenres($0.genres) } }
        let shown = mangas.filter { !SafeMode.hidesGenres($0.genres) }
        guard !searchText.isEmpty else { return shown }
        return shown.filter { $0.title.localizedStandardContains(searchText) }
    }

    private var filteredNovels: [Novel] {
        if !searchText.isEmpty, let searchedNovels { return searchedNovels.filter { !SafeMode.hidesGenres($0.genres) } }
        let shown = novels.filter { !SafeMode.hidesGenres($0.genres) }
        guard !searchText.isEmpty else { return shown }
        return shown.filter { $0.title.localizedStandardContains(searchText) }
    }

    private var isContentEmpty: Bool {
        isNovelSource ? filteredNovels.isEmpty : filteredMangas.isEmpty
    }

    // MARK: Body

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = errorMessage {
                YomiEmptyState(
                    systemImage: "exclamationmark.triangle",
                    title: "Failed to load",
                    message: "\(error)"
                )
            } else if isContentEmpty && searchText.isEmpty {
                YomiEmptyState(
                    systemImage: "books.vertical",
                    title: "No titles found",
                    message: "This source returned no results. The site may be down or Cloudflare-protected.",
                    actionLabel: "Try again",
                    actionIcon: "arrow.clockwise"
                ) {
                    Task { await loadWithBypass() }
                }
            } else if isSearchingSource && isContentEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isContentEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        if isNovelSource {
                            if let b = bridge {
                                ForEach(filteredNovels) { novel in
                                    NovelCoverCell(novel: novel, bridge: b)
                                }
                            }
                        } else {
                            ForEach(filteredMangas) { manga in
                                MangaCoverCell(manga: manga)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 8)

                    if hasMoreContent && searchText.isEmpty {
                        Group {
                            if isLoadingMore {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 16)
                            } else {
                                Color.clear
                                    .frame(height: 40)
                                    .onAppear { Task { await loadMore() } }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(ext.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search \(ext.name)")
        .onSubmit(of: .search) { Task { await searchSource() } }
        .onChange(of: searchText) { _, text in
            // A result list belongs to the query that produced it.
            if text.trimmingCharacters(in: .whitespaces) != submittedQuery {
                searchedMangas = nil
                searchedNovels = nil
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if supportsLatest {
                Picker("Feed", selection: $selectedFeed) {
                    ForEach(FeedTab.allCases, id: \.self) { tab in
                        Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
        .onChange(of: selectedFeed) { _, _ in
            Task { await loadContent() }
        }
        .onAppear { AppSettings.shared.noteSourceOpened(BrowseSourceKey.plugin(ext.id)) }
        .task { await loadWithBypass() }
        .overlay {
            if isBypassing {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text("Bypassing Cloudflare…")
                            .font(.subheadline)
                            .foregroundStyle(.white)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if autoBypassFailed {
                HStack(spacing: 10) {
                    Image(systemName: "shield.slash").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-bypass failed")
                            .font(.subheadline).fontWeight(.medium)
                        Text("Tap the shield button to bypass manually.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { autoBypassFailed = false } label: {
                        Image(systemName: "xmark").font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
            }
        }
        .toolbar {
            if !filterDefaults.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showFilters = true
                    } label: {
                        Image(systemName: appliedFilters == nil ? "line.3.horizontal.decrease.circle"
                                                                : "line.3.horizontal.decrease.circle.fill")
                    }
                    .accessibilityLabel("Filters")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCFBypass = true
                } label: {
                    Image(systemName: "shield.slash")
                }
                .accessibilityLabel("Bypass Cloudflare")
                .help("Bypass Cloudflare")
            }
        }
        .sheet(isPresented: $showFilters) {
            PluginFilterSheet(defaults: filterDefaults, draft: appliedFilters ?? filterDefaults) { chosen in
                appliedFilters = chosen == filterDefaults ? nil : chosen
                // LNReader's filters apply to the browse list, not to Latest.
                if selectedFeed == .latest { selectedFeed = .popular } else { Task { await loadContent() } }
            }
        }
        .sheet(isPresented: $showCFBypass) {
            CFBypassView(initialURL: bridge?.cfBlockedURL ?? "https://", cookieJar: bridge?.cookieJar) {
                Task { await loadContent() }
            }
        }
    }

    // MARK: Load With Auto-Bypass

    private func loadWithBypass() async {
        bypassAttempted = false
        autoBypassFailed = false
        await loadContent()
        guard isContentEmpty, !bypassAttempted,
              let cfURL = bridge?.cfBlockedURL,
              let url = URL(string: cfURL) else { return }
        bypassAttempted = true
        isBypassing = true
        let success = await CFBypassManager.autoBypass(url: url, cookieJar: bridge?.cookieJar)
        bridge?.clearCFBlock()
        isBypassing = false
        if success {
            await loadContent()
        } else {
            autoBypassFailed = true
        }
    }

    // MARK: Load Content

    private func loadContent() async {
        let perf = Perf.begin("BrowseSource")
        defer { perf.end() }
        isLoading = true
        errorMessage = nil
        currentPage = 1
        hasMoreContent = true
        isLoadingMore = false
        mangas = []
        novels = []
        loadGeneration += 1
        let generation = loadGeneration
        let sourceId = ext.id

        // Reuse existing bridge when switching tabs; only build one on first load
        let b: JSBridge
        if let existing = bridge {
            b = existing
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let url = docs
                .appendingPathComponent("Extensions", isDirectory: true)
                .appendingPathComponent("\(ext.id).js")
            guard let newBridge = JSBridge(scriptURL: url) else {
                errorMessage = String(localized: "Failed to load source plugin.")
                isLoading = false
                return
            }
            bridge = newBridge
            b = newBridge
        }

        // isLNReaderPlugin must be read inside the same Task.detached as the JSContext work it
        // gates — JSContext is only ever safe to touch off the main actor (see JSBridge's own rule).
        let currentFeed = selectedFeed
        let filters = appliedFilters
        let needsFilterList = filterDefaults.isEmpty
        enum ContentResult {
            case novels([NovelItem], filtersJSON: String?)
            case mangas([Manga], hasLatest: Bool)
        }
        let result = await Task.detached(priority: .userInitiated) { () -> ContentResult in
            if b.isLNReaderPlugin {
                let items = currentFeed == .latest ? b.latestNovels(page: 1) : b.popularNovels(page: 1, filters: filters)
                return .novels(items, filtersJSON: needsFilterList ? b.lnreaderFiltersJSON : nil)
            } else {
                let hasLatest = b.supportsLatest
                let list: [Manga]
                if hasLatest && currentFeed == .latest {
                    list = b.getLatestManga(page: 1, sourceId: sourceId)
                } else {
                    list = b.getMangaList(page: 1, sourceId: sourceId)
                }
                return .mangas(list, hasLatest: hasLatest)
            }
        }.value
        // A newer load started while this one waited (switched feed/filters again): its result wins.
        guard generation == loadGeneration else { return }

        switch result {
        case .novels(let items, let filtersJSON):
            isNovelSource = true
            supportsLatest = true
            if let filtersJSON { filterDefaults = PluginFilter.parse(filtersJSON) }
            novels = items.map { item in
                Novel(id: "\(sourceId)_\(item.path)", path: item.path, sourceId: sourceId,
                      title: item.name, coverURL: URL(string: item.cover ?? ""),
                      summary: nil, author: nil, status: "unknown", genres: [],
                      inLibrary: false, lastReadAt: nil, lastUpdatedAt: nil,
                      readingSeconds: 0, readingStatus: .none, notes: nil)
            }
        case .mangas(let results, let hasLatest):
            isNovelSource = false
            supportsLatest = hasLatest
            mangas = results
        }

        isLoading = false
    }

    // MARK: Search the Source (#218)

    private func searchSource() async {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let b = bridge else { return }
        submittedQuery = query
        isSearchingSource = true
        defer { isSearchingSource = false }
        let sourceId = ext.id
        let novelSource = isNovelSource
        if novelSource {
            let items = await Task.detached(priority: .userInitiated) { b.searchNovels(query: query, page: 1) }.value
            guard submittedQuery == query else { return }
            searchedNovels = items.map { Self.novel(from: $0, sourceId: sourceId) }
        } else {
            let items = await Task.detached(priority: .userInitiated) {
                b.searchManga(query: query, page: 1, sourceId: sourceId)
            }.value
            guard submittedQuery == query else { return }
            searchedMangas = items
        }
    }

    private static func novel(from item: NovelItem, sourceId: String) -> Novel {
        Novel(id: "\(sourceId)_\(item.path)", path: item.path, sourceId: sourceId,
              title: item.name, coverURL: URL(string: item.cover ?? ""),
              summary: nil, author: nil, status: "unknown", genres: [],
              inLibrary: false, lastReadAt: nil, lastUpdatedAt: nil,
              readingSeconds: 0, readingStatus: .none, notes: nil)
    }

    // MARK: Load More

    private func loadMore() async {
        // Also bail while loadContent() is still in flight — both dispatch their own
        // Task.detached against the same cached `bridge`'s JSContext, which isn't safe to touch
        // from two concurrent tasks at once.
        guard !isLoading, !isLoadingMore, hasMoreContent, let b = bridge else { return }
        guard currentPage < maxPage else {
            hasMoreContent = false
            return
        }
        isLoadingMore = true
        let generation = loadGeneration
        let nextPage = currentPage + 1
        let sourceId = ext.id
        let feed = selectedFeed
        let filters = appliedFilters

        if isNovelSource {
            let items = await Task.detached(priority: .userInitiated) {
                feed == .latest ? b.latestNovels(page: nextPage) : b.popularNovels(page: nextPage, filters: filters)
            }.value
            guard generation == loadGeneration else { return }   // the list was reset meanwhile (S190)
            let existingIds = Set(novels.map { $0.id })
            let newNovels = items
                .map { item in
                    Novel(id: "\(sourceId)_\(item.path)", path: item.path, sourceId: sourceId,
                          title: item.name, coverURL: URL(string: item.cover ?? ""),
                          summary: nil, author: nil, status: "unknown", genres: [],
                          inLibrary: false, lastReadAt: nil, lastUpdatedAt: nil,
                          readingSeconds: 0, readingStatus: .none, notes: nil)
                }
                .filter { !existingIds.contains($0.id) }
            // A source is out of new content once a page comes back empty OR every item on it
            // duplicates what's already loaded — some sources (AquaManga) repeat the last page
            // forever instead of returning empty, so an empty-only check never terminates.
            if newNovels.isEmpty {
                hasMoreContent = false
            } else {
                novels.append(contentsOf: newNovels)
                currentPage = nextPage
            }
        } else {
            let results = await Task.detached(priority: .userInitiated) {
                feed == .latest
                    ? b.getLatestManga(page: nextPage, sourceId: sourceId)
                    : b.getMangaList(page: nextPage, sourceId: sourceId)
            }.value
            guard generation == loadGeneration else { return }   // the list was reset meanwhile (S190)
            let existingIds = Set(mangas.map { $0.id })
            let newMangas = results.filter { !existingIds.contains($0.id) }
            if newMangas.isEmpty {
                hasMoreContent = false
            } else {
                mangas.append(contentsOf: newMangas)
                currentPage = nextPage
            }
        }
        isLoadingMore = false
    }
}

// MARK: - NovelCoverCell

private struct NovelCoverCell: View {
    let novel: Novel
    let bridge: JSBridge
    @State private var dbInLibrary: Bool = false
    @Environment(\.yomiCanvas) private var canvas

    var body: some View {
        NavigationLink {
            NovelDetailView(novel: novel, bridge: bridge)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                CoverImage(url: novel.coverURL)
                    .cornerRadius(YomiTokens.Radius.cover)
                    .clipped()
                .overlay(alignment: .topLeading) {
                    if !novel.inLibrary && dbInLibrary {
                        Image(systemName: "bookmark.fill")
                            .font(.caption2)
                            .foregroundStyle(AppSettings.shared.accentForeground)
                            .padding(4)
                            .background(Color.accentColor.opacity(0.9), in: RoundedRectangle(cornerRadius: 4))
                            .padding(5)
                    }
                }

                Text(novel.title)
                    .font(YomiTokens.Font.grotesk(YomiTokens.TypeScale.footnote))
                    .lineLimit(2)
                    .foregroundStyle(canvas.textPrimary)
            }
        }
        .buttonStyle(.plain)
        .task(id: novel.id) {
            dbInLibrary = await Task.detached {
                (try? NovelQueries.fetchOne(id: novel.id))?.inLibrary ?? false
            }.value
        }
    }
}

// MARK: - Previews

#Preview("Browse — empty") {
    BrowseView()
}

#Preview("SourceBrowse — loading") {
    NavigationStack {
        SourceBrowseView(ext: Extension(
            id: "com.yomi.test",
            name: "Test Source",
            version: "1.0.0",
            language: "en",
            iconURL: nil,
            sourceListURL: Bundle.main.url(forResource: "test-source", withExtension: "js")!,
            isInstalled: true,
            isNSFW: false,
            sourceIds: []
        ))
    }
}

// MARK: - ExtensionUpdates

/// Installed extensions (JS plugins + Keiyoushi) with a newer version in their repository. Counted the way the
/// Extensions list shows them — Safe Mode's hidden extensions aren't counted. Read from a view's body, so the badge
/// follows the catalogs (all three singletons are @Observable).
@MainActor
enum ExtensionUpdates {
    static var count: Int {
        let settings = AppSettings.shared
        let catalog = PluginCatalogService.shared
        let keiyoushi = KeiyoushiRepository.shared
        return ExtensionManager.shared.installed
            .filter { !(settings.safeMode && $0.isNSFW) && catalog.availableUpdate(for: $0) != nil }.count
            + keiyoushi.installed
            .filter { !SafeMode.hides($0.info) && keiyoushi.availableUpdate(for: $0) != nil }.count
    }

    /// Both catalogs, each only when its own copy is old — at launch and when Browse opens, so updates show on the
    /// tab badge without visiting Extensions first (S199, PacoDealer's fix list).
    static func refreshIfStale() async {
        async let js: Void = PluginCatalogService.shared.fetchCatalog()
        async let kei: Void = KeiyoushiRepository.shared.refreshIfStale()
        _ = await (js, kei)
    }
}


// Discovery is explicitly title-search based until a metadata catalog is integrated.
private struct PanelPunkBrowseCollections: View {
    @Environment(\.yomiCanvas) private var canvas
    @State private var titles: [Manga] = []
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Explore Publishers").font(.title2.bold())
                Text("Search installed sources by publisher name. Results depend on each source's search support.").font(.footnote).foregroundStyle(canvas.textSecondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                    ForEach(PanelPunkCollectionsView.publishers, id: \.self) { name in
                        NavigationLink {
                            SearchScreen(seed: name).id(name)
                        } label: {
                            PanelPunkCategoryCard(name: name, publisher: true)
                        }.buttonStyle(.plain)
                    }
                }
                Text("Explore Genres").font(.title2.bold())
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 8)], spacing: 8) {
                    ForEach(PanelPunkCollectionsView.genres, id: \.self) { name in
                        NavigationLink { SearchScreen(seed: name).id(name) } label: {
                            PanelPunkCategoryCard(name: name, publisher: false)
                        }.buttonStyle(.plain)
                    }
                }
                NavigationLink {
                    PanelPunkCollectionsView(titles: titles)
                } label: {
                    Label("Explore Library Creators & Genres", systemImage: "books.vertical")
                }
                Text("Full publisher, creator and genre discovery will require an independent metadata catalog.").font(.footnote).foregroundStyle(canvas.textSecondary)
            }.padding()
        }.task {
            titles = await Task.detached { (try? MangaQueries.fetchLibrary()) ?? [] }.value
        }
    }
}


// User-managed bookmarks only; open ordinary web pages in the system browser.
struct PanelPunkWebLinksView: View {
    let storageKey: String
    @State private var links: [String] = []
    @State private var draft = ""
    @Environment(\.openURL) private var openURL

    private var validURL: URL? {
        guard let url = URL(string: draft.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    var body: some View {
        List {
            Section("Add website") {
                TextField("https://example.com", text: $draft)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save link") {
                    guard let url = validURL else { return }
                    if !links.contains(url.absoluteString) { links.append(url.absoluteString); save() }
                    draft = ""
                }.disabled(validURL == nil)
            }
            Section("Saved links") {
                ForEach(links, id: \.self) { link in
                    Button {
                        if let url = URL(string: link) { openURL(url) }
                    } label: {
                        Label(link, systemImage: "safari").lineLimit(2)
                    }
                }.onDelete { offsets in links.remove(atOffsets: offsets); save() }
            }
            Section {
                Text("Links open in your browser. They do not migrate comics or change reading progress.").font(.footnote)
            }
        }
        .navigationTitle("Web Sources")
        .onAppear { links = UserDefaults.standard.stringArray(forKey: storageKey) ?? [] }
    }

    private func save() { UserDefaults.standard.set(links, forKey: storageKey) }
}
