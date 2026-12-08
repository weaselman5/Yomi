import SwiftUI

// MARK: - SourceStatus
//
// S147: whether a title's source can serve it on this phone. A Mihon/Tachimanga import keeps titles whose source
// the user hasn't added (or that no repository has); those show "Source not installed" and are offered for migration.

enum SourceStatus {
    /// True when the source a title was saved from is installed (or needs nothing installed).
    static func isInstalled(_ manga: Manga) -> Bool {
        if manga.isLocal || SuwayomiService.isSuwayomiSourceId(manga.sourceId) { return true }
        if KeiyoushiMapping.isKeiyoushiSourceId(manga.sourceId) {
            return KeiyoushiRepository.shared.installedExtension(
                forSourceId: KeiyoushiMapping.mihonSourceId(manga.sourceId)) != nil
        }
        return ExtensionManager.shared.installed.contains { $0.id == manga.sourceId }
    }

    /// An extension in the user's repositories that provides this title's source, when it isn't installed yet.
    static func addableExtension(for manga: Manga) -> KeiyoushiExtension? {
        guard KeiyoushiMapping.isKeiyoushiSourceId(manga.sourceId), !isInstalled(manga) else { return nil }
        let id = KeiyoushiMapping.mihonSourceId(manga.sourceId)
        return KeiyoushiRepository.shared.available.first { $0.sources.contains { $0.id == id } }
    }

    /// Source names a Mihon/Tachimanga backup recorded (Mihon id → name) — the only name Yomi knows for a source
    /// no repository lists.
    nonisolated static let importedNamesKey = "importedSourceNames"
    static var importedNames: [String: String] {
        UserDefaults.standard.dictionary(forKey: importedNamesKey) as? [String: String] ?? [:]
    }

    /// What kind of source an id is — shown next to the name when two sources share one (Asura Scans as a Keiyoushi
    /// extension and as a Yomi plugin, S148).
    static func kindLabel(_ sourceId: String) -> String {
        if KeiyoushiMapping.isKeiyoushiSourceId(sourceId) { return "Keiyoushi" }
        if SuwayomiService.isSuwayomiSourceId(sourceId) { return "Suwayomi" }
        return "Plugin"
    }

    /// The source's icon for a stored source id; nil when Yomi knows none (the badge then shows initials).
    static func icon(_ sourceId: String) -> (url: URL?, isMihon: Bool) {
        if let ext = ExtensionManager.shared.installed.first(where: { $0.id == sourceId }) { return (ext.iconURL, false) }
        guard KeiyoushiMapping.isKeiyoushiSourceId(sourceId) else { return (nil, false) }
        let keiyoushiId = KeiyoushiMapping.mihonSourceId(sourceId)
        let icon = KeiyoushiRepository.shared.installedExtension(forSourceId: keiyoushiId)?.info.iconURL
            ?? KeiyoushiRepository.shared.available.first { $0.sources.contains { $0.id == keiyoushiId } }?.iconURL
        return (icon.flatMap(URL.init(string:)), true)
    }

    /// The installed source's display name for a stored source id (a plugin id or `keiyoushi_<id>`).
    static func sourceName(_ sourceId: String) -> String {
        if LocalLibrary.isLocalSourceId(sourceId) { return String(localized: "Local Files") }
        if SuwayomiService.isSuwayomiSourceId(sourceId) {
            return PanelPunkDiscovery.suwayomiSourceName(sourceId) ?? "Suwayomi"
        }
        if let ext = ExtensionManager.shared.installed.first(where: { $0.id == sourceId }) { return ext.name }
        if KeiyoushiMapping.isKeiyoushiSourceId(sourceId) {
            let keiyoushiId = KeiyoushiMapping.mihonSourceId(sourceId)
            if let ext = KeiyoushiRepository.shared.installedExtension(forSourceId: keiyoushiId),
               let source = ext.info.sources.first(where: { $0.id == keiyoushiId }) {
                return ext.info.sources.count > 1 ? "\(source.name) · \(source.lang.uppercased())" : source.name
            }
            if let source = KeiyoushiRepository.shared.available.lazy.flatMap(\.sources)
                .first(where: { $0.id == keiyoushiId }) {
                return source.name
            }
            if let name = importedNames[keiyoushiId] { return name }
        }
        return String(localized: "Unknown source")
    }
}

// MARK: - MigrateView
//
// Browse's Migrate tab. S148 (PacoDealer): migrate by SOURCE — sources with title counts, missing sources first →
// a source's titles → pick some or all → choose where to move them → review → migrate together (Mihon's mass
// migration, Tachimanga's Bulk Migrate). No delete here: migrated titles only leave the Library. S215: novels too,
// in their own section (they move between novel plugins only — `NovelMigrateView.swift`).

struct MigrateView: View {
    /// Shown as Browse's Migrate tab (Browse owns the title).
    var embedded = false

    struct SourceGroup: Identifiable {
        let sourceId: String
        let name: String
        let count: Int
        let isMissing: Bool
        let isNovel: Bool
        /// A plugin id can hold both a manga and a novel group only in theory — keep the two apart.
        var id: String { (isNovel ? "novel:" : "manga:") + sourceId }
    }

    @Environment(\.yomiCanvas) private var canvas
    @State private var groups: [SourceGroup] = []
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groups.isEmpty {
                YomiEmptyState(
                    systemImage: "arrow.triangle.2.circlepath",
                    title: "Nothing to migrate",
                    message: "Add manga or novels to your library first — Migrate moves titles to a different source."
                )
            } else {
                CalmList {
                    let missing = groups.filter(\.isMissing)
                    let manga = groups.filter { !$0.isMissing && !$0.isNovel }
                    let novels = groups.filter { !$0.isMissing && $0.isNovel }
                    if !missing.isEmpty {
                        Section {
                            ForEach(missing) { row($0) }
                        } header: { CalmSectionHeader("Source missing") } footer: {
                            Text("These sources aren't on this iPhone. Move their titles to a source you have.")
                                .font(.footnote)
                                .foregroundStyle(canvas.textSecondary)
                        }
                    }
                    if !manga.isEmpty {
                        Section {
                            ForEach(manga) { row($0) }
                        } header: {
                            if !missing.isEmpty || !novels.isEmpty { CalmSectionHeader("Manga") }
                        }
                    }
                    if !novels.isEmpty {
                        Section {
                            ForEach(novels) { row($0) }
                        } header: { CalmSectionHeader("Novels") }
                    }
                }
            }
        }
        .background(canvas.bg.ignoresSafeArea())
        .navigationTitle(embedded ? "Browse" : "Migrate")
        .navigationBarTitleDisplayMode(.inline)
        // Every appearance: titles migrated on a pushed screen have left their source by the time we're back.
        .onAppear { Task { await load() } }
    }

    private func row(_ group: SourceGroup) -> some View {
        NavigationLink {
            if group.isNovel {
                NovelMigrateTitlesView(sourceId: group.sourceId, sourceName: group.name)
            } else {
                MigrateTitlesView(sourceId: group.sourceId, sourceName: group.name)
            }
        } label: {
            HStack(spacing: 14) {
                let icon = SourceStatus.icon(group.sourceId)
                SourceIconBadge(name: group.name, iconURL: icon.url, size: 44, isMihonIcon: icon.isMihon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.name)
                        .foregroundStyle(canvas.textPrimary)
                        .lineLimit(1)
                    Text(subtitle(group))
                        .font(.footnote)
                        .foregroundStyle(canvas.textSecondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func subtitle(_ group: SourceGroup) -> String {
        let count = group.isNovel ? String(localized: "\(group.count) novels") : String(localized: "\(group.count) titles")
        if group.isMissing, group.isNovel { return count + " · " + String(localized: "Novels") }
        let shared = groups.filter { $0.name == group.name && $0.isNovel == group.isNovel }.count > 1
        return shared ? count + " · " + SourceStatus.kindLabel(group.sourceId) : count
    }

    private func load() async {
        let safe = SafeMode.filter
        let (library, novels) = await Task.detached(priority: .userInitiated) {
            (((try? MangaQueries.fetchLibrary()) ?? []), ((try? NovelQueries.fetchLibrary()) ?? []))
        }.value
        let mangaBySource = Dictionary(grouping: library.filter(safe.allows).filter { !$0.isLocal }, by: \.sourceId)
        let novelsBySource = Dictionary(
            grouping: novels.filter(safe.allows).filter { !LocalLibrary.isLocalSourceId($0.sourceId) }, by: \.sourceId)
        let installed = Set(ExtensionManager.shared.installed.map(\.id))
        let mangaGroups = mangaBySource.map { id, titles in
            SourceGroup(sourceId: id, name: SourceStatus.sourceName(id), count: titles.count,
                        isMissing: !SourceStatus.isInstalled(titles[0]), isNovel: false)
        }
        let novelGroups = novelsBySource.map { id, titles in
            SourceGroup(sourceId: id, name: SourceStatus.sourceName(id), count: titles.count,
                        isMissing: !installed.contains(id), isNovel: true)
        }
        groups = (mangaGroups + novelGroups).sorted {
            $0.count != $1.count ? $0.count > $1.count
                : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        isLoading = false
    }
}

// MARK: - MigrateTitlesView

/// One source's library titles; pick some or all, then "Migrate".
struct MigrateTitlesView: View {
    let sourceId: String
    let sourceName: String

    @Environment(\.yomiCanvas) private var canvas
    @State private var titles: [Manga] = []
    @State private var selected: Set<String> = []
    @State private var isLoading = true
    @State private var showFlow = false

    var body: some View {
        Group {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if titles.isEmpty {
                YomiEmptyState(systemImage: "checkmark.circle", title: "All moved",
                               message: "No titles from \(sourceName) are left in your library.")
            } else {
                CalmList {
                    ForEach(titles) { manga in
                        Button { toggle(manga.id) } label: { row(manga) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
        .background(canvas.bg.ignoresSafeArea())
        .navigationTitle(selected.isEmpty ? sourceName : "\(selected.count) selected")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !titles.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    let all = selected.count == titles.count
                    Button(all ? "Deselect All" : "Select All") {
                        selected = all ? [] : Set(titles.map(\.id))
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !selected.isEmpty {
                Button {
                    showFlow = true
                } label: {
                    Text("Migrate \(selected.count) Titles")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $showFlow, onDismiss: { Task { await load() } }) {
            MigrationFlowSheet(
                sourceId: sourceId,
                sourceName: sourceName,
                titles: titles.filter { selected.contains($0.id) }
            )
        }
        .task { await load() }
    }

    private func row(_ manga: Manga) -> some View {
        let isOn = selected.contains(manga.id)
        return HStack(spacing: 12) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isOn ? Color.accentColor : canvas.textSecondary)
            CoverImage(url: manga.coverURL)
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Text(manga.title)
                .foregroundStyle(canvas.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func load() async {
        let id = sourceId
        let safe = SafeMode.filter
        let library = ((try? await Task.detached(priority: .userInitiated) { try MangaQueries.fetchLibrary() }.value) ?? [])
            .filter(safe.allows)
        titles = library.filter { $0.sourceId == id }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        selected.formIntersection(titles.map(\.id))
        isLoading = false
    }
}

// MARK: - MigrationFlowSheet

/// Target choice → review → result, in a sheet: Done (or a swipe down) closes the whole flow at once.
struct MigrationFlowSheet: View {
    let sourceId: String
    let sourceName: String
    let titles: [Manga]

    @Environment(\.dismiss) private var dismiss
    @State private var run: MassMigration?

    var body: some View {
        NavigationStack {
            MigrateTargetView(sourceId: sourceId, sourceName: sourceName, titles: titles, run: $run,
                              close: { dismiss() })
        }
        .onDisappear { run?.cancel() }
    }
}

// MARK: - MigrateTargetView

struct MigrateTargetView: View {
    let sourceId: String
    let sourceName: String
    let titles: [Manga]
    @Binding var run: MassMigration?
    /// Closes the whole sheet (a pushed screen's `dismiss` would only pop itself).
    let close: () -> Void

    @Environment(\.yomiCanvas) private var canvas
    @State private var available: [MigrationTarget] = []
    @State private var destinationId = ""
    @State private var options = MigrationService.Options()
    @State private var isLoading = true
    @State private var showReview = false

    var body: some View {
        Group {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if available.isEmpty {
                YomiEmptyState(systemImage: "puzzlepiece.extension", title: "No other sources",
                               message: "Add an extension in Browse → Extensions, then come back.")
            } else {
                CalmList {
                    Section {
                        Picker("Destination", selection: $destinationId) {
                            Text("All installed sources").tag("")
                            ForEach(available) { target in
                                Text(target.name).tag(target.id)
                            }
                        }
                    } header: { CalmSectionHeader("Destination source") }
                    Section {
                        Toggle("Read chapters", isOn: $options.chapters)
                        Toggle("Categories", isOn: $options.categories)
                        Toggle("Custom cover", isOn: $options.customCover)
                        Toggle("Notes", isOn: $options.notes)
                        Toggle("Tracking", isOn: $options.tracking)
                        Toggle("Remove downloads", isOn: $options.removeDownloads)
                    } header: { CalmSectionHeader("Carry over") } footer: {
                        Text("PanelPunk searches the selected destination (or all installed sources). Matching ignores punctuation and optional year suffixes. When the original title includes a year, the suggestion must match that year. At the end you choose Copy (the titles stay in the Library from \(sourceName) too) or Migrate (they leave it, but stay saved).")
                            .font(.footnote)
                            .foregroundStyle(canvas.textSecondary)
                    }
                }
            }
        }
        .background(canvas.bg.ignoresSafeArea())
        .navigationTitle("Migrate \(titles.count) Titles")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { close() }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !available.isEmpty {
                Button {
                    let chosenTargets = available.filter { destinationId.isEmpty || $0.id == destinationId }
                    let model = MassMigration(titles: titles, targets: chosenTargets, options: options)
                    run?.cancel()
                    run = model
                    model.start()
                    showReview = true
                } label: {
                    Text("Search").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
        .navigationDestination(isPresented: $showReview) {
            if let run { MigrationReviewView(model: run, sourceName: sourceName, close: close) }
        }
        .task {
            available = await MigrationTarget.available(excluding: sourceId)
            isLoading = false
        }
    }
}

// MARK: - MigrationReviewView

struct MigrationReviewView: View {
    let model: MassMigration
    let sourceName: String
    let close: () -> Void

    @Environment(\.yomiCanvas) private var canvas
    @State private var manualItem: MassMigration.Item?
    @State private var confirm = false

    var body: some View {
        Group {
            if let summary = model.summary {
                summaryView(summary)
            } else {
                list
            }
        }
        .background(canvas.bg.ignoresSafeArea())
        .navigationTitle(model.summary == nil ? "Review" : "")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.isMigrating || model.summary != nil)
        .safeAreaInset(edge: .bottom) {
            if model.summary == nil {
                Button { confirm = true } label: {
                    Text(model.readyCount == 0 ? "Migrate" : "Migrate \(model.readyCount) Titles")
                        .font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(model.readyCount == 0 || model.isMigrating || model.isSearching || model.pausedSource != nil)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
        .confirmationDialog(
            "Move \(model.readyCount) titles?",
            isPresented: $confirm, titleVisibility: .visible
        ) {
            Button("Migrate") { Task { await model.migrateReady() } }
            Button("Copy") { Task { await model.migrateReady(keepOld: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.isSearching
                 ? "Titles still searching stay where they are. Copy keeps the old entries in the Library; Migrate takes them out (they stay saved)."
                 : "They move to the matches shown. Copy keeps the old entries in the Library from \(sourceName); Migrate takes them out (they stay saved).")
        }
        .navigationDestination(item: $manualItem) { item in
            MigrateSourcePickerView(oldManga: item.old, targets: model.targets) { match, target in
                try await model.choose(match, on: target, for: item.id)
            }
        }
        .overlay {
            if model.isMigrating {
                ZStack {
                    Color.black.opacity(0.4).ignoresSafeArea()
                    ProgressView("Migrating \(model.migratedCount + 1) of \(model.readyCount + model.migratedCount)…")
                        .tint(.white).foregroundStyle(.white)
                }
            }
        }
    }

    private var list: some View {
        CalmList {
            Section {
                ForEach(model.items) { item in
                    Button { manualItem = item } label: { row(item) }
                        .buttonStyle(.plain)
                        .disabled(model.isMigrating || item.migrated)
                }
            } header: {
                if let source = model.pausedSource {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Search paused · \(source)").font(.headline)
                        Text("The source blocked or limited requests. Matches are kept while this review stays open. Resume once the source is accepting searches again.")
                            .font(.footnote)
                            .foregroundStyle(canvas.textSecondary)
                        Button("Resume Search") { model.start() }
                            .buttonStyle(.bordered)
                    }
                    .textCase(nil)
                    .padding(.vertical, 8)
                } else if model.isSearching {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Searching \(model.searchedCount) of \(model.items.count)…")
                            .font(.footnote)
                            .foregroundStyle(canvas.textSecondary)
                    }
                    .textCase(nil)
                    .padding(.top, 8)
                }
            }
        }
    }

    private func row(_ item: MassMigration.Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                CoverImage(url: item.old.coverURL)
                    .frame(width: 36, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.old.title)
                        .foregroundStyle(canvas.textPrimary)
                        .lineLimit(1)
                    Text(item.oldLatest.map { String(localized: "Up to \(Notation.chapter($0))") } ?? sourceName)
                        .font(.footnote)
                        .foregroundStyle(canvas.textSecondary)
                }
            }
            HStack(spacing: 12) {
                Image(systemName: "arrow.turn.down.right")
                    .foregroundStyle(canvas.textSecondary)
                    .frame(width: 36)
                matchView(item)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func matchView(_ item: MassMigration.Item) -> some View {
        switch item.state {
        case .waiting, .searching:
            Text("Searching…").font(.footnote).foregroundStyle(canvas.textSecondary)
        case .notFound:
            Text("Not found — tap to search by hand").font(.footnote).foregroundStyle(canvas.textSecondary)
        case .found(let match, let target, let chapters):
            HStack(spacing: 12) {
                CoverImage(url: match.coverURL)
                    .frame(width: 36, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 2) {
                    Text(match.title)
                        .foregroundStyle(canvas.textPrimary)
                        .lineLimit(1)
                    Text(status(item, target: target, chapters: chapters))
                        .font(.footnote)
                        .foregroundStyle(item.error == nil ? canvas.textSecondary : Color.red)
                        .lineLimit(2)
                }
            }
        }
    }

    private func status(_ item: MassMigration.Item, target: MigrationTarget, chapters: [Chapter]) -> String {
        if let error = item.error { return error }
        if item.migrated { return String(localized: "Migrated · \(target.name)") }
        let latest = chapters.compactMap(\.chapterNumber).max().map { String(localized: " · up to \(Notation.chapter($0))") } ?? ""
        return String(localized: "\(target.name) · \(chapters.count) chapters") + latest
    }

    private func summaryView(_ summary: MassMigration.Summary) -> some View {
        let notFound = model.items.filter { if case .notFound = $0.state { return true }; return false }.count
        let left = model.items.count - summary.migrated
        return VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(Color.accentColor)
            Text(model.options.keepOld ? "Copied \(summary.migrated) titles" : "Migrated \(summary.migrated) titles")
                .font(.title2.weight(.bold))
                .foregroundStyle(canvas.textPrimary)
            Text("\(summary.readChapters) read chapters carried over.")
                .font(.footnote)
                .foregroundStyle(canvas.textSecondary)
            if left > 0, !model.options.keepOld {
                Text("\(left) still in the Library from \(sourceName)\(notFound > 0 ? " (\(notFound) not found)" : "").")
                    .font(.footnote)
                    .foregroundStyle(canvas.textSecondary)
            }
            if !summary.failed.isEmpty {
                Text("Failed: \(summary.failed.joined(separator: ", "))")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button("Done") { close() }
                .buttonStyle(.borderedProminent)
                .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - MigrateSourcePickerView
//
// Search every source (or the given ones) for one title. Two uses: from a title's detail screen ("Find on Another
// Source") it migrates the title itself; from the mass-migration review (`onPick`) it only picks the match.

struct MigrateSourcePickerView: View {
    let oldManga: Manga
    /// Sources to search; nil = every installed source except the title's own.
    var targets: [MigrationTarget]? = nil
    /// Pick mode: called with the chosen match, then the screen closes. Nil = migrate right here.
    var onPick: ((Manga, MigrationTarget) async throws -> Void)? = nil
    var onMigrated: ((Manga) -> Void)? = nil
    @State private var migratedManga: Manga?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.yomiCanvas) private var canvas
    @State private var query: String
    @State private var sections: [MatchSection] = []
    @State private var searchedQuery = ""
    @State private var pendingCount = 0
    @State private var isSearching = false
    @State private var searchGeneration = 0
    @State private var verifyingSource: MatchSection?

    @State private var chosen: (manga: Manga, target: MigrationTarget)? = nil
    @State private var lastKeptOld = false
    @State private var isWorking = false
    @State private var migrationResult: MigrationService.Result? = nil
    @State private var migrationError: String? = nil

    struct MatchSection: Identifiable {
        let target: MigrationTarget
        let matches: [Manga]
        var issue: String? = nil
        var verificationURL: URL? = nil
        var id: String { target.id }
    }

    init(oldManga: Manga, targets: [MigrationTarget]? = nil,
         onMigrated: ((Manga) -> Void)? = nil,
         onPick: ((Manga, MigrationTarget) async throws -> Void)? = nil) {
        self.oldManga = oldManga
        self.targets = targets
        self.onPick = onPick
        self.onMigrated = onMigrated
        _query = State(initialValue: oldManga.title)
    }

    var body: some View {
        Group {
            if let result = migrationResult {
                migratedConfirmation(result)
            } else if isSearching && sections.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Searching \(pendingCount) sources…")
                        .font(.footnote)
                        .foregroundStyle(canvas.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sections.isEmpty {
                YomiEmptyState(
                    systemImage: "magnifyingglass",
                    title: "No matches found",
                    message: "None of your other sources returned a match for \"\(query)\". Try editing the search text below."
                )
            } else {
                resultsList
            }
        }
        .background(canvas.bg.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if migrationResult == nil {
                searchField
            }
        }
        .navigationTitle(oldManga.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { runSearch() }
        .confirmationDialog(
            onPick == nil ? "Migrate to this source?" : "Use this match?",
            isPresented: Binding(get: { chosen != nil && onPick != nil }, set: { if !$0 { chosen = nil } }),
            titleVisibility: .visible
        ) {
            // Capture `target` by value — the auto-dismiss setter clears `chosen` in the same transaction as the tap,
            // so reading it again after a suspension point would race and see nil.
            if let target = chosen {
                Button(onPick == nil ? "Migrate" : "Use This Match") { Task { await confirm(target) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let target = chosen {
                Text(onPick == nil
                     ? String(localized: "Read chapters, status, and categories carry over to \"\(target.manga.title)\" on \(target.target.name). The old entry leaves the Library; nothing is deleted.")
                     : "\"\(target.manga.title)\" on \(target.target.name).")
            }
        }
        .sheet(isPresented: Binding(get: { chosen != nil && onPick == nil }, set: { if !$0 { chosen = nil } })) {
            if let choice = chosen {
                MigrateChoiceSheet(manga: choice.manga, sourceName: choice.target.name) { options in
                    chosen = nil
                    Task { await confirm(choice, options: options) }
                }
            }
        }
        .sheet(item: $verifyingSource) { section in
            if let url = section.verificationURL {
                CFBypassView(initialURL: url.absoluteString, isWebsite: true) {
                    retrySource(section.target)
                }
            }
        }
        .overlay {
            if isWorking {
                ZStack {
                    Color.black.opacity(0.4).ignoresSafeArea()
                    ProgressView(onPick == nil ? "Migrating…" : "Loading chapters…").tint(.white).foregroundStyle(.white)
                }
            }
        }
        .alert(onPick == nil ? "Migration failed" : "Couldn't use this match",
               isPresented: Binding(get: { migrationError != nil }, set: { if !$0 { migrationError = nil } })) {
            Button("OK") { migrationError = nil }
        } message: {
            Text(migrationError ?? "")
        }
    }

    // MARK: - Results

    private var resultsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(section.target.name)
                                .font(.title3.weight(.bold))
                                .foregroundStyle(canvas.textPrimary)
                            Spacer()
                            Text(section.matches.isEmpty ? (section.issue == nil ? "No results returned" : "Search failed") : "\(section.matches.count) match\(section.matches.count == 1 ? "" : "es")")
                                .font(.footnote)
                                .foregroundStyle(canvas.textSecondary)
                        }
                        .padding(.horizontal, 16)

                        if let issue = section.issue {
                            Text(issue).font(.footnote).foregroundStyle(canvas.textPrimary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16)
                        }
                        if section.verificationURL != nil {
                            Button("Open Source Verification") { verifyingSource = section }
                                .font(.footnote).padding(.horizontal, 16).disabled(isSearching)
                        }
                        if section.matches.isEmpty {
                            Button("Retry source") { retrySource(section.target) }
                                .font(.footnote).padding(.horizontal, 16).disabled(isSearching)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(section.matches) { match in
                                    Button {
                                        chosen = (match, section.target)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            CoverImage(url: match.coverURL)
                                                .frame(width: 100, height: 150)
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                            Text(match.title)
                                                .font(.footnote)
                                                .lineLimit(2)
                                                .foregroundStyle(canvas.textPrimary)
                                                .frame(width: 100, alignment: .leading)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
                if pendingCount > 0 {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Searching \(pendingCount) more…")
                            .font(.footnote)
                            .foregroundStyle(canvas.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 12)
        }
    }

    private func migratedConfirmation(_ result: MigrationService.Result) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(Color.accentColor)
            Text(lastKeptOld ? "Copied" : "Migrated")
                .font(.title2.weight(.bold))
                .foregroundStyle(canvas.textPrimary)
            // Always state the new source's real chapter count — a migration that "succeeded"
            // with far fewer chapters than expected is the user's only signal something is off.
            Text("\(result.newChapterCount) chapters from the new source.")
                .font(.footnote)
                .foregroundStyle(canvas.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Text(result.oldReadChapters > 0
                 ? "Chapters marked read: \(result.readChapters) (you had read \(result.oldReadChapters))."
                 : "No prior reading progress to carry over.")
                .font(.footnote)
                .foregroundStyle(canvas.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            if let migratedManga { Text(SourceStatus.sourceName(oldManga.sourceId) + " → " + SourceStatus.sourceName(migratedManga.sourceId)).font(.footnote) }
            Button("Open Migrated Comic") {
                if let migratedManga { onMigrated?(migratedManga) }
                dismiss()
            }
                .buttonStyle(.borderedProminent)
                .tint(Color.accentColor)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Search field

    private var searchField: some View {
        HStack {
            TextField("Search title", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { runSearch() }
            Button("Search") { runSearch() }
        }
        .padding(12)
        .background(.bar)
    }

    // MARK: - Search

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else { return }
        searchedQuery = trimmed
        sections = []
        searchGeneration += 1
        let generation = searchGeneration
        Task { await runParallelSearch(query: trimmed, generation: generation) }
    }

    private func runParallelSearch(query: String, generation: Int) async {
        isSearching = true
        let sources: [MigrationTarget]
        if let targets { sources = targets } else { sources = await MigrationTarget.available(excluding: oldManga.sourceId) }
        guard generation == searchGeneration else { return }
        pendingCount = sources.count
        let oldPath = oldManga.path

        await withTaskGroup(of: MatchSection.self) { group in
            for target in sources {
                group.addTask {
                    await Self.searchSection(target, query: query, oldSource: oldManga.sourceId, oldPath: oldPath)
                }
            }
            for await result in group {
                guard generation == searchGeneration else { continue }
                pendingCount = max(0, pendingCount - 1)
                accept(result)
            }
        }
        if generation == searchGeneration { isSearching = false }
    }

    private nonisolated static func searchSection(_ target: MigrationTarget, query: String, oldSource: String, oldPath: String) async -> MatchSection {
        do {
            var items: [Manga] = []
            let lookup = ComicMigrationMatch(query)
            for search in lookup.queries {
                items = try await target.diagnosticSearch(search).filter { target.id != oldSource || $0.path != oldPath }
                if !items.isEmpty { break }
            }
            return MatchSection(target: target, matches: items)
        } catch {
            let message = error.localizedDescription
            let verificationPrefix = "CLOUDFLARE:"
            if message.hasPrefix(verificationPrefix),
               let url = URL(string: String(message.dropFirst(verificationPrefix.count))),
               let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
               url.host != nil {
                return MatchSection(
                    target: target, matches: [],
                    issue: String(localized: "The source blocked this search. Open its verification page, complete any check it shows, then tap Done to retry."),
                    verificationURL: url
                )
            }
            let e = error as NSError
            return MatchSection(target: target, matches: [], issue: "Search failed (\(e.domain), \(e.code)): " + String(error.localizedDescription.prefix(500)))
        }
    }

    private func accept(_ result: MatchSection) {
        sections.removeAll { $0.id == result.id }
        sections.append(result)
        sections.sort {
            if $0.matches.isEmpty != $1.matches.isEmpty { return !$0.matches.isEmpty }
            return $0.target.name.localizedCaseInsensitiveCompare($1.target.name) == .orderedAscending
        }
    }

    private func retrySource(_ target: MigrationTarget) {
        let generation = searchGeneration
        let q = searchedQuery
        isSearching = true
        Task {
            let result = await Self.searchSection(target, query: q, oldSource: oldManga.sourceId, oldPath: oldManga.path)
            guard generation == searchGeneration else { return }
            accept(result)
            isSearching = false
        }
    }

    // MARK: - Confirm

    private func confirm(_ choice: (manga: Manga, target: MigrationTarget),
                         options: MigrationService.Options = MigrationService.Options()) async {
        isWorking = true
        defer { isWorking = false }
        do {
            if let onPick {
                try await onPick(choice.manga, choice.target)
                dismiss()
                return
            }
            let old = oldManga
            let new = choice.manga
            lastKeptOld = options.keepOld
            let newChapters = try await choice.target.chapters(for: new)
            let result = try await Task.detached(priority: .userInitiated) {
                try MigrationService.migrate(from: old, to: new, newChapters: newChapters, options: options)
            }.value
            migratedManga = try await Task.detached { try MangaQueries.fetchOne(id: new.id) }.value
            migrationResult = result
            NotificationCenter.default.post(name: Notification.Name("PanelPunkMigrationCompleted"), object: nil)
        } catch {
            migrationError = error.localizedDescription
        }
    }
}

// MARK: - MigrateChoiceSheet
//
// Tachimanga's "Select data to include" (S149): what carries over, then Show Entry / Copy / Migrate.

private struct MigrateChoiceSheet: View {
    let manga: Manga
    let sourceName: String
    let onConfirm: (MigrationService.Options) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.yomiCanvas) private var canvas
    @State private var options = MigrationService.Options()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Read chapters", isOn: $options.chapters)
                    Toggle("Categories", isOn: $options.categories)
                    Toggle("Tracking", isOn: $options.tracking)
                    Toggle("Custom cover", isOn: $options.customCover)
                    Toggle("Notes", isOn: $options.notes)
                    Toggle("Remove downloads", isOn: $options.removeDownloads)
                } header: { CalmSectionHeader("Carry over") } footer: {
                    Text("Downloaded chapters don't move with a migration.")
                        .font(.footnote)
                        .foregroundStyle(canvas.textSecondary)
                }
                Section {
                    NavigationLink("Show Entry") { MangaDetailView(manga: manga) }
                } footer: {
                    Text("Copy keeps the old entry in the Library too. Migrate takes it out of the Library; it stays saved.")
                        .font(.footnote)
                        .foregroundStyle(canvas.textSecondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(canvas.bg.ignoresSafeArea())
            .navigationTitle("\(manga.title) · \(sourceName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button { confirm(keepOld: true) } label: {
                        Text("Copy").font(.headline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    Button { confirm(keepOld: false) } label: {
                        Text("Migrate").font(.headline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                }
                .controlSize(.large)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func confirm(keepOld: Bool) {
        var picked = options
        picked.keepOld = keepOld
        onConfirm(picked)
    }
}
