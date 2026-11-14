import SwiftUI

// MARK: - Novel migration screens (S215)
//
// The novel side of Browse → Migrate, same steps as manga (`MigrateView.swift`): a source's novels → pick → options
// → review (every installed novel plugin searched, the match with the most chapters suggested, a row tap searches by
// hand) → Copy or Migrate. Novels only move between novel plugins.

// MARK: - NovelMigrateTitlesView

struct NovelMigrateTitlesView: View {
    let sourceId: String
    let sourceName: String

    @Environment(\.yomiCanvas) private var canvas
    @State private var titles: [Novel] = []
    @State private var selected: Set<String> = []
    @State private var isLoading = true
    @State private var showFlow = false

    var body: some View {
        Group {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if titles.isEmpty {
                YomiEmptyState(systemImage: "checkmark.circle", title: "All moved",
                               message: "No novels from \(sourceName) are left in your library.")
            } else {
                CalmList {
                    ForEach(titles) { novel in
                        Button { toggle(novel.id) } label: { row(novel) }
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
                Button { showFlow = true } label: {
                    Text("Migrate \(selected.count) Novels").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $showFlow, onDismiss: { Task { await load() } }) {
            NovelMigrationFlowSheet(sourceId: sourceId, sourceName: sourceName,
                                    titles: titles.filter { selected.contains($0.id) })
        }
        .task { await load() }
    }

    private func row(_ novel: Novel) -> some View {
        let isOn = selected.contains(novel.id)
        return HStack(spacing: 12) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isOn ? Color.accentColor : canvas.textSecondary)
            CoverImage(url: novel.coverURL)
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Text(novel.title)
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
        let library = await Task.detached(priority: .userInitiated) { (try? NovelQueries.fetchLibrary()) ?? [] }.value
        titles = library.filter { $0.sourceId == id && safe.allows($0) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        selected.formIntersection(titles.map(\.id))
        isLoading = false
    }
}

// MARK: - NovelMigrationFlowSheet

struct NovelMigrationFlowSheet: View {
    let sourceId: String
    let sourceName: String
    let titles: [Novel]

    @Environment(\.dismiss) private var dismiss
    @State private var run: NovelMassMigration?

    var body: some View {
        NavigationStack {
            NovelMigrateTargetView(sourceId: sourceId, sourceName: sourceName, titles: titles, run: $run,
                                   close: { dismiss() })
        }
        .onDisappear { run?.cancel() }
    }
}

// MARK: - NovelMigrateTargetView

struct NovelMigrateTargetView: View {
    let sourceId: String
    let sourceName: String
    let titles: [Novel]
    @Binding var run: NovelMassMigration?
    let close: () -> Void

    @Environment(\.yomiCanvas) private var canvas
    @State private var available: [NovelMigrationTarget] = []
    @State private var options = MigrationService.Options()
    @State private var isLoading = true
    @State private var showReview = false

    var body: some View {
        Group {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if available.isEmpty {
                YomiEmptyState(systemImage: "puzzlepiece.extension", title: "No other novel sources",
                               message: "Add a novel extension in Browse → Extensions, then come back.")
            } else {
                CalmList {
                    Section {
                        Toggle("Read chapters", isOn: $options.chapters)
                        Toggle("Categories", isOn: $options.categories)
                        Toggle("Custom cover", isOn: $options.customCover)
                        Toggle("Notes", isOn: $options.notes)
                        Toggle("Remove downloads", isOn: $options.removeDownloads)
                    } header: { CalmSectionHeader("Carry over") } footer: {
                        Text("Yomi searches every other novel source on this iPhone and suggests the match with the most chapters. Read chapters, bookmarks and your place in a chapter move by chapter number. At the end you choose Copy (the novels stay in the Library from \(sourceName) too) or Migrate (they leave it, but stay saved).")
                            .font(.footnote)
                            .foregroundStyle(canvas.textSecondary)
                    }
                }
            }
        }
        .background(canvas.bg.ignoresSafeArea())
        .navigationTitle("Migrate \(titles.count) Novels")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { close() } }
        }
        .safeAreaInset(edge: .bottom) {
            if !available.isEmpty {
                Button {
                    let model = NovelMassMigration(titles: titles, targets: available, options: options)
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
            if let run { NovelMigrationReviewView(model: run, sourceName: sourceName, close: close) }
        }
        .task {
            available = await NovelMigrationTarget.available(excluding: sourceId)
            isLoading = false
        }
    }
}

// MARK: - NovelMigrationReviewView

struct NovelMigrationReviewView: View {
    let model: NovelMassMigration
    let sourceName: String
    let close: () -> Void

    @Environment(\.yomiCanvas) private var canvas
    @State private var manualItem: NovelMassMigration.Item?
    @State private var confirm = false

    var body: some View {
        Group {
            if let summary = model.summary { summaryView(summary) } else { list }
        }
        .background(canvas.bg.ignoresSafeArea())
        .navigationTitle(model.summary == nil ? "Review" : "")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.isMigrating || model.summary != nil)
        .safeAreaInset(edge: .bottom) {
            if model.summary == nil {
                Button { confirm = true } label: {
                    Text(model.readyCount == 0 ? "Migrate" : "Migrate \(model.readyCount) Novels")
                        .font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(model.readyCount == 0 || model.isMigrating)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
        .confirmationDialog("Move \(model.readyCount) novels?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Migrate") { Task { await model.migrateReady() } }
            Button("Copy") { Task { await model.migrateReady(keepOld: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.isSearching
                 ? "Novels still searching stay where they are. Copy keeps the old entries in the Library; Migrate takes them out (they stay saved)."
                 : "They move to the matches shown. Copy keeps the old entries in the Library from \(sourceName); Migrate takes them out (they stay saved).")
        }
        .navigationDestination(item: $manualItem) { item in
            NovelManualSearchView(old: item.old, targets: model.targets) { picked, target in
                try await model.choose(picked, on: target, for: item.id)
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
                if model.isSearching {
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

    private func row(_ item: NovelMassMigration.Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                CoverImage(url: item.old.coverURL)
                    .frame(width: 36, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.old.title).foregroundStyle(canvas.textPrimary).lineLimit(1)
                    Text("\(item.oldRead) of \(item.oldCount) chapters read")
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
    private func matchView(_ item: NovelMassMigration.Item) -> some View {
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
                    Text(match.title).foregroundStyle(canvas.textPrimary).lineLimit(1)
                    Text(item.error ?? (item.migrated ? String(localized: "Migrated · \(target.name)")
                                        : String(localized: "\(target.name) · \(chapters.count) chapters")))
                        .font(.footnote)
                        .foregroundStyle(item.error == nil ? canvas.textSecondary : Color.red)
                        .lineLimit(2)
                }
            }
        }
    }

    private func summaryView(_ summary: MassMigration.Summary) -> some View {
        let notFound = model.items.filter { if case .notFound = $0.state { return true }; return false }.count
        let left = model.items.count - summary.migrated
        return VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(Color.accentColor)
            Text(model.options.keepOld ? "Copied \(summary.migrated) novels" : "Migrated \(summary.migrated) novels")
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

// MARK: - NovelManualSearchView

/// Search every novel source for one title by hand and pick the match.
struct NovelManualSearchView: View {
    let old: Novel
    let targets: [NovelMigrationTarget]
    let onPick: (NovelItem, NovelMigrationTarget) async throws -> Void

    struct Hit: Identifiable {
        let target: NovelMigrationTarget
        let item: NovelItem
        var id: String { target.id + "|" + item.path }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.yomiCanvas) private var canvas
    @State private var query: String
    @State private var hits: [Hit] = []
    @State private var isSearching = false
    @State private var picking: String?
    @State private var error: String?

    init(old: Novel, targets: [NovelMigrationTarget],
         onPick: @escaping (NovelItem, NovelMigrationTarget) async throws -> Void) {
        self.old = old
        self.targets = targets
        self.onPick = onPick
        _query = State(initialValue: old.title)
    }

    var body: some View {
        CalmList {
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            ForEach(targets) { target in
                let found = hits.filter { $0.target.id == target.id }
                if !found.isEmpty {
                    Section {
                        ForEach(found) { hit in
                            Button { pick(hit) } label: { row(hit) }
                                .buttonStyle(.plain)
                                .disabled(picking != nil)
                        }
                    } header: { CalmSectionHeader(LocalizedStringKey(target.name)) }
                }
            }
            if !isSearching, hits.isEmpty {
                Text("No results. Try a shorter title.")
                    .font(.footnote)
                    .foregroundStyle(canvas.textSecondary)
            }
        }
        .background(canvas.bg.ignoresSafeArea())
        .navigationTitle(old.title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
        .onSubmit(of: .search) { Task { await search() } }
        .overlay { if isSearching && hits.isEmpty { ProgressView() } }
        .task { await search() }
    }

    private func row(_ hit: Hit) -> some View {
        HStack(spacing: 12) {
            CoverImage(url: URL(string: hit.item.cover ?? ""))
                .frame(width: 36, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            Text(hit.item.name).foregroundStyle(canvas.textPrimary).lineLimit(2)
            Spacer(minLength: 0)
            if picking == hit.id { ProgressView() }
        }
        .contentShape(Rectangle())
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        hits = []
        error = nil
        let oldPath = old.path
        await withTaskGroup(of: [Hit].self) { group in
            for target in targets {
                group.addTask {
                    await target.search(q).filter { $0.path != oldPath }.map { Hit(target: target, item: $0) }
                }
            }
            for await found in group where query.trimmingCharacters(in: .whitespacesAndNewlines) == q {
                hits.append(contentsOf: found)
            }
        }
        isSearching = false
    }

    private func pick(_ hit: Hit) {
        picking = hit.id
        Task {
            do {
                try await onPick(hit.item, hit.target)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            picking = nil
        }
    }
}
