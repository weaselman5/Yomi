import Foundation
import GRDB
import Observation

// MARK: - NovelMigrationTarget
//
// S215: a source novels can move TO — an installed JS novel plugin (LNReader format: Yomi's own novel plugins and
// LNReader's). Calls go through the cached bridge; its call lock keeps two titles from using it at once.

struct NovelMigrationTarget: Identifiable, Hashable, Sendable {
    let ext: Extension
    var id: String { ext.id }
    var name: String { ext.name }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Every installed novel plugin except `sourceId`, alphabetical.
    static func available(excluding sourceId: String?) async -> [NovelMigrationTarget] {
        let plugins = ExtensionManager.shared.installed.filter { $0.id != sourceId }
        let manager = ExtensionManager.shared
        let off = Set(AppSettings.shared.turnedOffSourceIds)
        let safe = SafeMode.filter
        let novel = await Task.detached(priority: .userInitiated) {
            plugins.filter { ext in manager.bridge(for: ext)?.isLNReaderPlugin ?? false }
        }.value
        return novel.filter { !safe.hidesSource($0.id) && !off.contains($0.id) }
            .map(NovelMigrationTarget.init)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func search(_ query: String) async -> [NovelItem] {
        let ext = ext
        let manager = ExtensionManager.shared
        return await Task.detached(priority: .userInitiated) {
            manager.bridge(for: ext)?.searchNovels(query: query, page: 1) ?? []
        }.value
    }

    /// The novel as it would be saved from this source, with its chapters (source order). Nil when the plugin fails.
    func details(for item: NovelItem) async -> (novel: Novel, chapters: [NovelChapter])? {
        let ext = ext
        let manager = ExtensionManager.shared
        guard let source = await Task.detached(priority: .userInitiated, operation: {
            manager.bridge(for: ext)?.parseNovel(path: item.path)
        }).value else { return nil }
        let novelId = "\(ext.id)_\(item.path)"
        let novel = Novel(
            id: novelId, path: item.path, sourceId: ext.id,
            title: source.name.isEmpty ? item.name : source.name,
            coverURL: URL(string: source.cover ?? item.cover ?? ""),
            summary: source.summary, author: source.author, status: source.status ?? "unknown",
            genres: source.genres, inLibrary: false, lastReadAt: nil, lastUpdatedAt: nil,
            readingSeconds: 0, readingStatus: .none, notes: nil)
        // Same ids as the novel's detail screen gives them.
        let chapters = source.chapters.enumerated().map { index, c in
            NovelChapter(id: "\(novelId)-ch-\(index)", novelId: novelId, path: c.path, name: c.name,
                         chapterNumber: c.chapterNumber, isRead: false, readAt: nil, releaseTime: c.releaseTime,
                         readingSeconds: 0)
        }
        return (novel, chapters)
    }
}

// MARK: - NovelMigrationService
//
// The novel twin of `MigrationService`: the same options and rules (old entry leaves the Library but stays saved,
// Copy keeps it, nothing deleted unless "Remove downloads"), chapters matched by `NovelMigrationPlan`.

enum NovelMigrationService {

    /// Runs off the main actor. `newChapters` come from `NovelMigrationTarget.details`, fetched first: an empty list
    /// means the plugin failed, so nothing is touched.
    nonisolated static func migrate(
        from old: Novel,
        to new: Novel,
        newChapters: [NovelChapter],
        options: MigrationService.Options
    ) throws -> MigrationService.Result {
        guard !newChapters.isEmpty else { throw MigrationService.MigrationError.noChaptersFromNewSource }
        let coverPath = options.customCover ? copyCustomCover(from: old, to: new.id) : nil

        var categoryKeys: [String] = []
        var chapterKeys: [String] = []
        let result: MigrationService.Result = try appDatabase.write { db in
            let existing = try Novel.fetchOne(db, key: new.id)
            var target = existing ?? new
            target.inLibrary = true
            if target.readingStatus == .none { target.readingStatus = old.readingStatus }
            if options.notes, let notes = old.notes, !notes.isEmpty {
                let current = target.notes ?? ""
                target.notes = current.isEmpty ? notes : current.contains(notes) ? current : "\(current)\n\n\(notes)"
            }
            if target.customCoverPath == nil, let coverPath { target.customCoverPath = coverPath }
            target.lastReadAt = [target.lastReadAt, old.lastReadAt].compactMap { $0 }.max()
            target.readingSeconds = max(target.readingSeconds, old.readingSeconds)
            try target.save(db)
            // After the novel row (chapters reference it). `insertAllIgnoringConflicts`'s rules: a saved path is
            // skipped, a taken id gets the path hash; then replay sync states that arrived before the chapters.
            var paths = Set(try String.fetchAll(db, sql: "SELECT path FROM novel_chapter WHERE novelId = ?",
                                                arguments: [new.id]))
            var ids = Set(try String.fetchAll(db, sql: "SELECT id FROM novel_chapter WHERE novelId = ?",
                                              arguments: [new.id]))
            for var ch in newChapters where !paths.contains(ch.path) {
                if ids.contains(ch.id) { ch = ch.withId(NovelChapter.pathId(novelId: ch.novelId, path: ch.path)) }
                try ch.insert(db, onConflict: .ignore)
                paths.insert(ch.path)
                ids.insert(ch.id)
            }
            try CloudSyncManager.applyPendingNovelChapterStates(newChapters, db: db)

            if options.categories {
                let ids = try String.fetchAll(db, sql: "SELECT categoryId FROM novel_category WHERE novelId = ?",
                                              arguments: [old.id])
                for id in ids {
                    try db.execute(sql: "INSERT OR IGNORE INTO novel_category (novelId, categoryId) VALUES (?, ?)",
                                   arguments: [new.id, id])
                    categoryKeys.append("\(new.id)|\(id)")
                }
            }

            let oldChapters = try NovelChapter.filter(Column("novelId") == old.id)
                .order(Column("chapterNumber").ascNullsLast).fetchAll(db)
            var marked = 0
            if options.chapters {
                // The ids actually saved (a taken id became the path hash) — matched back by path.
                let savedIds = Dictionary(
                    try Row.fetchAll(db, sql: "SELECT path, id FROM novel_chapter WHERE novelId = ?", arguments: [new.id])
                        .map { ($0["path"] as String, $0["id"] as String) },
                    uniquingKeysWith: { first, _ in first })
                let plan = NovelMigrationPlan.updates(
                    old: planInput(oldChapters, title: old.title),
                    new: zip(newChapters, numbers(newChapters, title: new.title)).compactMap { ch, n in
                        savedIds[ch.path].map { NovelMigrationPlan.New(id: $0, number: n) }
                    })
                for update in plan {
                    try db.execute(
                        sql: """
                            UPDATE novel_chapter SET isRead = MAX(isRead, ?), readAt = COALESCE(readAt, ?),
                                readingSeconds = MAX(readingSeconds, ?),
                                lastScrollPercent = COALESCE(?, lastScrollPercent),
                                isBookmarked = MAX(isBookmarked, ?)
                            WHERE id = ? AND novelId = ?
                            """,
                        arguments: [update.isRead, update.readAt, update.readingSeconds, update.scrollPercent,
                                    update.isBookmarked, update.id, new.id])
                    chapterKeys.append("\(new.id)|\(update.id)")
                    if update.isRead { marked += 1 }
                }
            }

            if !options.keepOld {
                try db.execute(sql: "UPDATE novel SET inLibrary = 0, lastReadAt = NULL WHERE id = ?", arguments: [old.id])
            }
            let newCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM novel_chapter WHERE novelId = ?",
                                            arguments: [new.id]) ?? 0
            return MigrationService.Result(readChapters: marked, oldReadChapters: oldChapters.filter(\.isRead).count,
                                           newChapterCount: newCount)
        }

        if options.removeDownloads {
            let oldId = old.id
            Task { @MainActor in NovelDownloadManager.shared.deleteAll(novelId: oldId) }
        }
        markCloudDirty(.novel, key: new.id)
        markCloudDirty(.novel, key: old.id)
        markCloudDirtyBatch(.novelCategoryLink, keys: categoryKeys)
        markCloudDirtyBatch(.novelChapterState, keys: chapterKeys)
        return result
    }

    /// Chapter numbers for matching — see `NovelMigrationPlan.numbers`.
    nonisolated static func numbers(_ chapters: [NovelChapter], title: String) -> [Double?] {
        NovelMigrationPlan.numbers(title: title, names: chapters.map(\.name), pluginNumbers: chapters.map(\.chapterNumber))
    }

    nonisolated private static func planInput(_ chapters: [NovelChapter], title: String) -> [NovelMigrationPlan.Old] {
        zip(chapters, numbers(chapters, title: title)).map { ch, n in
            NovelMigrationPlan.Old(number: n, isRead: ch.isRead, readAt: ch.readAt, readingSeconds: ch.readingSeconds,
                                   scrollPercent: ch.lastScrollPercent, isBookmarked: ch.isBookmarked)
        }
    }

    nonisolated private static func copyCustomCover(from old: Novel, to newId: String) -> String? {
        guard let source = old.resolvedCustomCoverPath, FileManager.default.fileExists(atPath: source) else { return nil }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let relative = "Covers/\(NovelChapter.pathId(novelId: newId, path: "cover")).jpg"
        let destination = docs.appendingPathComponent(relative)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            guard (try? FileManager.default.copyItem(atPath: source, toPath: destination.path)) != nil else { return nil }
        }
        return relative
    }
}

// MARK: - NovelMassMigration
//
// One run of Browse → Migrate for novels: every installed novel plugin is searched for each title, the match with
// the most chapters is suggested, the user reviews, then migrates.

@Observable
final class NovelMassMigration {
    enum SearchState {
        case waiting
        case searching
        case found(match: Novel, target: NovelMigrationTarget, chapters: [NovelChapter])
        case notFound
    }

    struct Item: Identifiable, Hashable {
        let old: Novel
        var oldCount = 0
        var oldRead = 0
        var state: SearchState = .waiting
        var migrated = false
        var error: String?
        var id: String { old.id }

        static func == (a: Item, b: Item) -> Bool { a.id == b.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    var items: [Item]
    let targets: [NovelMigrationTarget]
    private(set) var options: MigrationService.Options
    private(set) var isMigrating = false
    private(set) var migratedCount = 0
    var summary: MassMigration.Summary?

    @ObservationIgnored private var searchTask: Task<Void, Never>?

    init(titles: [Novel], targets: [NovelMigrationTarget], options: MigrationService.Options) {
        self.items = titles.map { Item(old: $0) }
        self.targets = targets
        self.options = options
    }

    var searchedCount: Int {
        items.filter { if case .waiting = $0.state { return false }; if case .searching = $0.state { return false }; return true }.count
    }
    var isSearching: Bool { searchedCount < items.count }
    var readyCount: Int { items.filter { if case .found = $0.state { return !$0.migrated }; return false }.count }

    func start() {
        guard searchTask == nil else { return }
        for i in items.indices {
            let chapters = (try? NovelQueries.fetchChapters(novelId: items[i].id)) ?? []
            items[i].oldCount = chapters.count
            items[i].oldRead = chapters.filter(\.isRead).count
        }
        let ids = items.map(\.id)
        searchTask = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                var next = 0
                func addNext() {
                    guard next < ids.count, let self else { return }
                    let id = ids[next]
                    next += 1
                    group.addTask { await self.search(itemId: id) }
                }
                for _ in 0..<2 { addNext() }
                for await _ in group {
                    if Task.isCancelled { break }
                    addNext()
                }
            }
        }
    }

    func cancel() { searchTask?.cancel() }

    private func index(_ id: String) -> Int? { items.firstIndex { $0.id == id } }

    private func search(itemId: String) async {
        guard let i = index(itemId), case .waiting = items[i].state else { return }
        items[i].state = .searching
        let title = items[i].old.title
        let oldPath = items[i].old.path
        var hits: [(Int, Novel, [NovelChapter])] = []
        await withTaskGroup(of: (Int, Novel, [NovelChapter])?.self) { group in
            for (n, target) in targets.enumerated() {
                group.addTask {
                    guard !Task.isCancelled, let item = await Self.find(title, on: target, excludingPath: oldPath),
                          let details = await target.details(for: item), !details.chapters.isEmpty else { return nil }
                    return (n, details.novel, details.chapters)
                }
            }
            for await hit in group { if let hit { hits.append(hit) } }
        }
        if Task.isCancelled { return }
        // Most chapters wins; a tie goes to the source first by name.
        let best = hits.sorted { $0.0 < $1.0 }
            .reduce(nil as (Int, Novel, [NovelChapter])?) { best, hit in
                if let best, hit.2.count <= best.2.count { return best }
                return hit
            }
        guard let i = index(itemId) else { return }
        items[i].state = best.map { .found(match: $0.1, target: targets[$0.0], chapters: $0.2) } ?? .notFound
    }

    nonisolated static func find(_ title: String, on target: NovelMigrationTarget, excludingPath: String) async -> NovelItem? {
        let first = await target.search(title).filter { $0.path != excludingPath }
        if let i = TitleMatch.bestIndex(for: title, in: first.map(\.name)) { return first[i] }
        let cleaned = TitleMatch.clean(title)
        guard cleaned != title.lowercased(), cleaned.count >= 2 else { return nil }
        let second = await target.search(cleaned).filter { $0.path != excludingPath }
        return TitleMatch.bestIndex(for: title, in: second.map(\.name)).map { second[$0] }
    }

    /// A match picked by hand.
    func choose(_ item: NovelItem, on target: NovelMigrationTarget, for id: String) async throws {
        guard let details = await target.details(for: item), !details.chapters.isEmpty else {
            throw MigrationService.MigrationError.noChaptersFromNewSource
        }
        guard let i = index(id) else { return }
        items[i].state = .found(match: details.novel, target: target, chapters: details.chapters)
    }

    func migrateReady(keepOld: Bool = false) async {
        guard !isMigrating else { return }
        options.keepOld = keepOld
        isMigrating = true
        var summary = MassMigration.Summary()
        let options = options
        for item in items {
            guard case .found(let match, _, let chapters) = item.state, !item.migrated else { continue }
            let old = item.old
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try NovelMigrationService.migrate(from: old, to: match, newChapters: chapters, options: options)
                }.value
                if let i = index(item.id) { items[i].migrated = true }
                summary.migrated += 1
                summary.readChapters += result.readChapters
            } catch {
                if let i = index(item.id) { items[i].error = error.localizedDescription }
                summary.failed.append("\(old.title) (\(error.localizedDescription))")
            }
            migratedCount += 1
        }
        isMigrating = false
        self.summary = summary
    }
}
