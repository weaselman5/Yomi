import Foundation
import GRDB
import Observation

// MARK: - ICloudSyncStatus

enum ICloudSyncStatus: Equatable {
    case idle
    case uploading
    case downloading
    case success
    case unavailable
    case error(String)
}

/// The app's iCloud folder couldn't be opened — iCloud Drive off for Yomi, or (S155, every TestFlight build up to
/// 515) the build signed without the iCloud Documents service. Was a bare "The file doesn't exist."
struct ICloudFolderError: LocalizedError {
    var errorDescription: String? {
        String(localized: "Yomi couldn't open its iCloud folder. Check that iCloud Drive is on for Yomi in Settings → your name → iCloud.")
    }
}

// MARK: - BackupManager

@Observable final class BackupManager {
    static let shared = BackupManager()
    private init() {}

    var isExporting = false
    var isImporting = false
    var lastBackupDate: Date? = nil
    var errorMessage: String? = nil

    // MARK: - iCloud state

    var iCloudStatus: ICloudSyncStatus = .idle
    var lastICloudUploadDate: Date? = {
        UserDefaults.standard.object(forKey: "lastICloudUploadDate") as? Date
    }()

    var isICloudAvailable: Bool {
        FileManager.default.ubiquityIdentityToken != nil
    }

    private nonisolated static let containerID  = "iCloud.pacodealer.Yomi"
    private nonisolated static let backupFilePrefix = "YomiBackup-"
    private nonisolated static let backupFileSuffix = ".json"
    private nonisolated static let maxRetainedBackups = 8

    struct ICloudBackupEntry: Identifiable, Equatable, Sendable {
        let url: URL
        let date: Date
        let size: Int64
        var id: String { url.lastPathComponent }
    }

    // MARK: - Tachiyomi Import

    /// What a `.tachibk` or Tachimanga `.tmb` import brought in — the import sheet resolves each source against the user's
    /// repositories live (S147).
    struct TachiyomiImportReport: Identifiable {
        let id = UUID()
        let titleCount: Int
        let libraryCount: Int
        let categoryCount: Int
        /// Mihon source id → number of imported titles from it.
        let titlesPerSource: [String: Int]
        /// Mihon source id → name, as the backup recorded it.
        let sourceNames: [String: String]
        /// Repository links the backup carried.
        let repoURLs: [String]
    }

    var lastTachiyomiImport: TachiyomiImportReport? = nil

    /// The one way in for every backup Yomi reads (S155): a .tachibk or Tachimanga .tmb is told by its first bytes,
    /// anything else is a Yomi backup. `lastTachiyomiImport` is set only for the first two.
    func importAnyBackup(from url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        lastTachiyomiImport = nil
        if TachiyomiBackupParser.isOtherReaderBackup(url) {
            await importTachiyomiBackup(from: url)
        } else {
            await importBackup(from: url)
        }
    }

    func importTachiyomiBackup(from url: URL) async {
        isImporting = true
        errorMessage = nil
        lastTachiyomiImport = nil
        defer { isImporting = false }

        do {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            lastTachiyomiImport = try await Task.detached(priority: .userInitiated) {
                let result = try TachiyomiBackupParser.isTachimangaBackup(url)
                    ? TachiyomiBackupParser.parseTachimanga(at: url)
                    : TachiyomiBackupParser.parse(Data(contentsOf: url))
                guard !result.mangas.isEmpty else { throw BackupParseError.empty }
                let categoryCount = try Self.mergeTachiyomiImport(result)
                var names = UserDefaults.standard.dictionary(forKey: SourceStatus.importedNamesKey) as? [String: String] ?? [:]
                names.merge(result.sourceNames) { _, new in new }
                UserDefaults.standard.set(names, forKey: SourceStatus.importedNamesKey)
                var perSource: [String: Int] = [:]
                for manga in result.mangas { perSource[KeiyoushiMapping.mihonSourceId(manga.sourceId), default: 0] += 1 }
                return TachiyomiImportReport(
                    titleCount: result.mangas.count,
                    libraryCount: result.mangas.filter(\.inLibrary).count,
                    categoryCount: categoryCount,
                    titlesPerSource: perSource,
                    sourceNames: result.sourceNames,
                    repoURLs: result.repoURLs)
            }.value
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Merges an import into the library in one transaction — nothing the user already has is replaced:
    /// a title already present keeps its row (it only gains "in library" and a later last-read date), chapters
    /// are INSERT OR IGNORE, and a chapter read in the backup is marked read here too. Categories are matched by
    /// name. Returns how many categories the imported titles were filed into.
    nonisolated private static func mergeTachiyomiImport(_ result: TachiyomiBackupParser.ImportResult) throws -> Int {
        let existingCategories = try CategoryQueries.fetchAll()
        var categoryIdByName = Dictionary(existingCategories.map { ($0.name.lowercased(), $0.id) },
                                          uniquingKeysWith: { first, _ in first })
        // Only the categories some imported title is actually in.
        let usedOrders = Set(result.mangaCategoryOrders.values.flatMap { $0 })
        var categoryIdByOrder: [Int64: String] = [:]
        for category in result.categories where usedOrders.contains(category.order) {
            let key = category.name.lowercased()
            if categoryIdByName[key] == nil {
                categoryIdByName[key] = try CategoryQueries.insert(name: category.name).id
            }
            categoryIdByOrder[category.order] = categoryIdByName[key]
        }

        var links: [(mangaId: String, categoryId: String)] = []
        for (mangaId, orders) in result.mangaCategoryOrders {
            for order in orders { if let c = categoryIdByOrder[order] { links.append((mangaId, c)) } }
        }

        _ = try appDatabase.write { db in
            for manga in result.mangas {
                try manga.insert(db, onConflict: .ignore)
                if manga.inLibrary {
                    try db.execute(sql: "UPDATE manga SET inLibrary = 1 WHERE id = ?", arguments: [manga.id])
                }
                // A cover missing here, or a dead pre-S134 bridge proxy link, is replaced by the backup's.
                if let cover = manga.coverURL, !KeiyoushiCovers.isProxyURL(cover) {
                    try db.execute(sql: """
                        UPDATE manga SET coverURL = ? WHERE id = ?
                        AND (coverURL IS NULL OR coverURL LIKE 'http://127.0.0.1:%/image/%')
                        """, arguments: [cover.absoluteString, manga.id])
                }
                if let last = manga.lastReadAt {
                    try db.execute(sql: "UPDATE manga SET lastReadAt = ? WHERE id = ? AND (lastReadAt IS NULL OR lastReadAt < ?)",
                                   arguments: [last, manga.id, last])
                }
            }
            for chapter in result.chapters {
                try chapter.insert(db, onConflict: .ignore)
                if chapter.isRead {
                    try db.execute(sql: "UPDATE chapter SET isRead = 1, progress = 1, readAt = COALESCE(readAt, ?) WHERE id = ?",
                                   arguments: [chapter.readAt, chapter.id])
                } else if chapter.lastPageRead > 0 {
                    try db.execute(sql: "UPDATE chapter SET lastPageRead = ? WHERE id = ? AND isRead = 0 AND lastPageRead < ?",
                                   arguments: [chapter.lastPageRead, chapter.id, chapter.lastPageRead])
                }
                if chapter.isBookmarked {
                    try db.execute(sql: "UPDATE chapter SET isBookmarked = 1 WHERE id = ?", arguments: [chapter.id])
                }
            }
            // Hidden groups only add — an import never shows a group the user hid here.
            for (mangaId, groups) in result.excludedScanlators {
                for group in groups {
                    try db.execute(sql: "INSERT OR IGNORE INTO excluded_scanlator (mangaId, scanlator) VALUES (?, ?)",
                                   arguments: [mangaId, group])
                }
            }
            for link in links {
                try db.execute(sql: "INSERT OR IGNORE INTO manga_category (mangaId, categoryId) VALUES (?, ?)",
                               arguments: [link.mangaId, link.categoryId])
            }
        }
        markCloudDirtyBatch(.manga, keys: result.mangas.map(\.id))
        markCloudDirtyBatch(.mangaChapterState, keys: result.chapters.map { "\($0.mangaId)|\($0.id)" })
        markCloudDirtyBatch(.mangaCategoryLink, keys: links.map { "\($0.mangaId)|\($0.categoryId)" })
        return Set(links.map(\.categoryId)).count
    }

    // MARK: - Export

    func exportBackup() async -> URL? {
        isExporting = true
        errorMessage = nil
        defer { isExporting = false }

        do {
            let data = try await buildBackupData(includeLibraryDates: true)
            let datePart = Date().formatted(.iso8601)
                .replacingOccurrences(of: ":", with: "-")
            let filename = "yomi-backup-\(datePart).json"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
            try data.write(to: url)
            lastBackupDate = Date()
            return url
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: - Tachiyomi Export

    /// Migrating *out* to Tachiyomi/Mihon or a fork — one-way interop, the reverse of
    /// importTachiyomiBackup. Metadata + read-state only, matching TachiyomiBackupExporter's scope.
    func exportTachiyomiBackup() async -> URL? {
        isExporting = true
        errorMessage = nil
        defer { isExporting = false }

        do {
            // One bulk query grouped client-side, off MainActor — was one synchronous DB round-trip
            // per library manga, on the main thread (Known Issue #140).
            let (mangas, chaptersByMangaId, excluded) = try await Task.detached(priority: .userInitiated) {
                let mangas = try MangaQueries.fetchLibrary()
                let grouped = try ChapterQueries.fetchAllGrouped(mangaIds: mangas.map { $0.id })
                var excluded: [String: Set<String>] = [:]
                for manga in mangas {
                    let groups = try ChapterQueries.excludedScanlators(mangaId: manga.id)
                    if !groups.isEmpty { excluded[manga.id] = groups }
                }
                return (mangas, grouped, excluded)
            }.value
            let data = TachiyomiBackupExporter.export(mangas: mangas, chaptersByMangaId: chaptersByMangaId,
                                                      excludedScanlatorsByMangaId: excluded)
            let datePart = Date().formatted(.iso8601)
                .replacingOccurrences(of: ":", with: "-")
            let filename = "yomi-export-\(datePart).tachibk"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
            try data.write(to: url)
            return url
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private nonisolated struct Snapshot: @unchecked Sendable {
        var libraryDates: [String: Double] = [:]
        var mangas: [Manga] = [], chapters: [Chapter] = [], novels: [Novel] = [], novelChapters: [NovelChapter] = []
        var novelCatPairs: [[String: String]] = [], mangaCatPairs: [[String: String]] = []
        var categories: [Category] = [], termReplacements: [[String: Any]] = []
        var excludedScanlators: [String: [String]] = [:]
    }

    private func buildBackupData(includeLibraryDates: Bool = false) async throws -> Data {
        // ONE read transaction (S190): eight separate reads could catch a delete half-way, and a chapter whose manga
        // was gone failed the foreign key on restore.
        let snap = try await appDatabase.read { db -> Snapshot in
            var s = Snapshot()
            s.mangas = try Manga.fetchAll(db)
            if includeLibraryDates {
                // Manual TV transfer only. Convert SQLite Julian days to Unix seconds in the same snapshot.
                let sql = "SELECT id, (libraryAddedAt - 2440587.5) * 86400.0 AS added FROM manga WHERE inLibrary = 1 AND libraryAddedAt IS NOT NULL"
                for row in try Row.fetchAll(db, sql: sql) {
                    let id: String = row["id"]
                    s.libraryDates[id] = row["added"] as Double
                }
            }
            s.chapters = try Chapter.fetchAll(db)
            s.novels = try Novel.fetchAll(db)
            s.novelChapters = try NovelChapter.fetchAll(db)
            s.novelCatPairs = try Row.fetchAll(db, sql: "SELECT novelId, categoryId FROM novel_category").map {
                ["novelId": $0["novelId"], "categoryId": $0["categoryId"]]
            }
            s.mangaCatPairs = try Row.fetchAll(db, sql: "SELECT mangaId, categoryId FROM manga_category").map {
                ["mangaId": $0["mangaId"], "categoryId": $0["categoryId"]]
            }
            s.categories = try Category.order(Column("sort").asc, Column("name").asc).fetchAll(db)
            s.termReplacements = try TermReplacementQueries.exportRows(db)
            // Hidden scanlation groups per manga (v28).
            for row in try Row.fetchAll(db, sql: "SELECT mangaId, scanlator FROM excluded_scanlator ORDER BY scanlator") {
                s.excludedScanlators[row["mangaId"] as String, default: []].append(row["scanlator"] as String)
            }
            return s
        }
        let libraryDates = snap.libraryDates
        let (mangas, chapters, novels, novelChapters) = (snap.mangas, snap.chapters, snap.novels, snap.novelChapters)
        let (novelCatPairs, mangaCatPairs, categories) = (snap.novelCatPairs, snap.mangaCatPairs, snap.categories)
        let (termReplacements, excludedScanlators) = (snap.termReplacements, snap.excludedScanlators)

        // Encoding + serializing a whole library is pure CPU work and used to run on MainActor,
        // freezing "Export Backup"/"Upload to iCloud" for a large library (Known Issue #139).
        // `.prettyPrinted` is gone too — this format is only ever read back by `decodeBackup`.
        let exportedAt = ISO8601DateFormatter().string(from: Date())
        return try await Task.detached(priority: .userInitiated) {
            let payload: [String: Any] = [
                "version":         3,
                "exportedAt":      exportedAt,
                "categories":      categories.map     { Self.encodeCategory($0) },
                "mangas":          mangas.map         { Self.encodeManga($0, added: libraryDates[$0.id]) },
                "chapters":        chapters.map       { Self.encodeChapter($0) },
                "novels":          novels.map         { Self.encodeNovel($0) },
                "novelChapters":   novelChapters.map  { Self.encodeNovelChapter($0) },
                "novelCategories": novelCatPairs,
                "mangaCategories": mangaCatPairs,
                "excludedScanlators": excludedScanlators,
                "termReplacements": termReplacements
            ]
            return try JSONSerialization.data(withJSONObject: payload)
        }.value
    }

    // MARK: - iCloud upload / download

    func uploadToICloud() async {
        guard isICloudAvailable else { iCloudStatus = .unavailable; return }
        iCloudStatus = .uploading
        do {
            let data = try await buildBackupData()
            try await Task.detached {
                guard let dir = Self.iCloudBackupsDirectory() else { throw ICloudFolderError() }
                let datePart = Date().formatted(.iso8601)
                    .replacingOccurrences(of: ":", with: "-")
                let dest = dir.appendingPathComponent(
                    "\(Self.backupFilePrefix)\(datePart)\(Self.backupFileSuffix)"
                )
                try data.write(to: dest)
                try Self.pruneOldBackups(in: dir)
            }.value
            let now = Date()
            UserDefaults.standard.set(now, forKey: "lastICloudUploadDate")
            lastICloudUploadDate = now
            iCloudStatus = .success
        } catch {
            iCloudStatus = .error(error.localizedDescription)
        }
    }

    func downloadFromICloud(_ entry: ICloudBackupEntry) async {
        guard isICloudAvailable else { iCloudStatus = .unavailable; return }
        iCloudStatus = .downloading
        do {
            let data = try await Task.detached {
                let url = entry.url
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                // Ensure the file is downloaded locally before reading
                let vals = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                if vals.ubiquitousItemDownloadingStatus != .current {
                    try FileManager.default.startDownloadingUbiquitousItem(at: url)
                    let deadline = Date().addingTimeInterval(30)
                    while Date() < deadline {
                        try await Task.sleep(nanoseconds: 500_000_000)
                        let status = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                        if status.ubiquitousItemDownloadingStatus == .current { break }
                    }
                }
                return try Data(contentsOf: url)
            }.value

            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("YomiBackup_restore.json")
            try data.write(to: tmp)
            await importBackup(from: tmp)
            iCloudStatus = errorMessage == nil ? .success : .error(errorMessage ?? String(localized: "Unknown error"))
        } catch {
            iCloudStatus = .error(error.localizedDescription)
        }
    }

    // MARK: - On-device backups (S156)
    //
    // The same Yomi backup file, kept in Application Support/Backups — not Documents (that holds yomi.db and
    // must stay private) and not iCloud, so it works for everyone. Automatic = at most one a day, written when
    // the app goes to the background; the newest `maxRetainedBackups` are kept.

    var isSavingLocalBackup = false

    @discardableResult
    func saveLocalBackup() async -> Bool {
        guard !isSavingLocalBackup else { return false }
        isSavingLocalBackup = true
        defer { isSavingLocalBackup = false }
        errorMessage = nil
        do {
            let data = try await buildBackupData()
            try await Task.detached {
                let dir = try Self.localBackupsDirectory()
                let datePart = Date().formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
                try data.write(to: dir.appendingPathComponent(
                    "\(Self.backupFilePrefix)\(datePart)\(Self.backupFileSuffix)"), options: .atomic)
                try Self.pruneOldBackups(in: dir)
            }.value
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// The automatic one: skipped when today's backup exists, or when there is nothing to back up yet.
    func saveLocalBackupIfDue() async {
        let due = await Task.detached {
            if let newest = (try? Self.listBackupFiles(in: Self.localBackupsDirectory()))?.first,
               Calendar.current.isDateInToday(newest.date) { return false }
            let titles = ((try? MangaQueries.fetchLibrary().count) ?? 0) + ((try? NovelQueries.fetchLibrary().count) ?? 0)
            return titles > 0
        }.value
        if due { await saveLocalBackup() }
    }

    func listLocalBackups() async -> [ICloudBackupEntry] {
        await Task.detached {
            (try? Self.listBackupFiles(in: Self.localBackupsDirectory())) ?? []
        }.value
    }

    private nonisolated static func localBackupsDirectory() throws -> URL {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
            .appendingPathComponent("Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func deleteICloudBackup(_ entry: ICloudBackupEntry) async {
        await Task.detached {
            try? FileManager.default.removeItem(at: entry.url)
        }.value
    }

    func listICloudBackups() async -> [ICloudBackupEntry] {
        guard isICloudAvailable else { return [] }
        return await Task.detached {
            guard let dir = Self.iCloudBackupsDirectory() else { return [] }
            return (try? Self.listBackupFiles(in: dir)) ?? []
        }.value
    }

    private nonisolated static func iCloudBackupsDirectory() -> URL? {
        guard let container = FileManager.default.url(
            forUbiquityContainerIdentifier: containerID
        ) else { return nil }
        let docs = container.appendingPathComponent("Documents")
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        return docs
    }

    private nonisolated static func listBackupFiles(in dir: URL) throws -> [ICloudBackupEntry] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )
        let entries: [ICloudBackupEntry] = urls.compactMap { url in
            guard url.lastPathComponent.hasPrefix(backupFilePrefix) else { return nil }
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let date = vals?.contentModificationDate ?? .distantPast
            let size = Int64(vals?.fileSize ?? 0)
            return ICloudBackupEntry(url: url, date: date, size: size)
        }
        return entries.sorted { $0.date > $1.date }
    }

    private nonisolated static func pruneOldBackups(in dir: URL) throws {
        let entries = try listBackupFiles(in: dir)
        guard entries.count > maxRetainedBackups else { return }
        for entry in entries.dropFirst(maxRetainedBackups) {
            try? FileManager.default.removeItem(at: entry.url)
        }
    }

    // MARK: - Import

    func importBackup(from url: URL) async {
        isImporting = true
        errorMessage = nil
        defer { isImporting = false }

        do {
            // File read + JSON parse + model decoding all run off MainActor; the writes below go
            // through GRDB's own writer queue in bulk transactions rather than one per row. This
            // used to be entirely main-thread with a separate transaction (plus its own
            // markCloudDirty write) per manga/chapter — 24,000+ sequential transactions for a
            // realistic library, which froze the UI for the whole restore.
            let decoded = try await Task.detached(priority: .userInitiated) {
                try Self.decodeBackup(at: url)
            }.value

            _ = try await appDatabase.write { db in
                for manga in decoded.mangas {
                    if let local = try Manga.fetchOne(db, key: manga.id) {
                        try Manga.mergedForRestore(backup: manga, local: local).update(db)
                    } else {
                        try manga.insert(db)
                    }
                }
                // Merge with the chapter already on this phone instead of overwriting it (S189 audit #1): a whole-row
                // save cleared `isDownloaded` on every chapter (files left as orphans) and could put progress back.
                for chapter in decoded.chapters {
                    // A chapter whose manga is in neither the backup nor the library (an export taken mid-delete)
                    // failed the foreign key and rolled back the WHOLE restore (S190). Skip it instead.
                    guard try Manga.exists(db, key: chapter.mangaId) else { continue }
                    if let local = try Chapter.fetchOne(db, key: chapter.id) {
                        try Chapter.mergedForRestore(backup: chapter, local: local).update(db)
                    } else {
                        try chapter.insert(db, onConflict: .ignore)
                    }
                }
                // `isBookmarked` isn't part of a whole-row save (v28) — set it here. A restore only adds bookmarks.
                for chapter in decoded.chapters where chapter.isBookmarked {
                    try db.execute(sql: "UPDATE chapter SET isBookmarked = 1 WHERE id = ?", arguments: [chapter.id])
                }
                for (mangaId, groups) in decoded.excludedScanlators {
                    for group in groups where !group.isEmpty {
                        try db.execute(sql: """
                            INSERT OR IGNORE INTO excluded_scanlator (mangaId, scanlator)
                            SELECT ?, ? WHERE EXISTS (SELECT 1 FROM manga WHERE id = ?)
                            """, arguments: [mangaId, group, mangaId])
                    }
                }

                // Categories (v3 backup) — must restore before assignment pairs
                for category in decoded.categories {
                    try db.execute(
                        sql: "INSERT OR IGNORE INTO category (id, name, sort) VALUES (?, ?, ?)",
                        arguments: [category.id, category.name, category.sort]
                    )
                }

                // Novels (v2 backup)
                for novel in decoded.novels {
                    if let local = try Novel.fetchOne(db, key: novel.id) {
                        try Novel.mergedForRestore(backup: novel, local: local).update(db)
                    } else {
                        try novel.insert(db)
                    }
                }
                // INSERT OR IGNORE, matching NovelQueries.insertAllIgnoringConflicts — never
                // overwrites existing read/progress state for a chapter already present locally.
                for chapter in decoded.novelChapters where try Novel.exists(db, key: chapter.novelId) {
                    try chapter.insert(db, onConflict: .ignore)
                }
                for chapter in decoded.novelChapters where chapter.isBookmarked {
                    try db.execute(sql: "UPDATE novel_chapter SET isBookmarked = 1 WHERE id = ?", arguments: [chapter.id])
                }
                try CloudSyncManager.applyPendingNovelChapterStates(decoded.novelChapters, db: db)
                // Term replacements (S177) — after the novels they belong to.
                try TermReplacementQueries.importRows(decoded.termReplacements, db: db)

                for pair in decoded.novelCatPairs {
                    guard let novelId = pair["novelId"], let catId = pair["categoryId"] else { continue }
                    try db.execute(
                        sql: """
                            INSERT OR IGNORE INTO novel_category (novelId, categoryId) SELECT ?, ?
                            WHERE EXISTS (SELECT 1 FROM novel WHERE id = ?) AND EXISTS (SELECT 1 FROM category WHERE id = ?)
                            """,
                        arguments: [novelId, catId, novelId, catId]
                    )
                }
                for pair in decoded.mangaCatPairs {
                    guard let mangaId = pair["mangaId"], let catId = pair["categoryId"] else { continue }
                    try db.execute(
                        sql: """
                            INSERT OR IGNORE INTO manga_category (mangaId, categoryId) SELECT ?, ?
                            WHERE EXISTS (SELECT 1 FROM manga WHERE id = ?) AND EXISTS (SELECT 1 FROM category WHERE id = ?)
                            """,
                        arguments: [mangaId, catId, mangaId, catId]
                    )
                }
            }

            // One batched dirty-mark per record type instead of one write per restored row.
            markCloudDirtyBatch(.manga, keys: decoded.mangas.map(\.id))
            markCloudDirtyBatch(
                .mangaChapterState,
                keys: decoded.chapters.map { "\($0.mangaId)|\($0.id)" }
            )
            markCloudDirtyBatch(.novel, keys: decoded.novels.map(\.id))
            let bookmarkedNovelChapters = decoded.novelChapters.filter(\.isBookmarked)
            markCloudDirtyBatch(.novelChapterState, keys: bookmarkedNovelChapters.map { "\($0.novelId)|\($0.id)" })
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Everything a Yomi JSON backup restores, already decoded into models.
    private nonisolated struct DecodedBackup: Sendable {
        nonisolated struct CategoryRow: Sendable {
            let id: String
            let name: String
            let sort: Int
        }
        var mangas: [Manga] = []
        var chapters: [Chapter] = []
        var categories: [CategoryRow] = []
        var novels: [Novel] = []
        var novelChapters: [NovelChapter] = []
        var novelCatPairs: [[String: String]] = []
        var mangaCatPairs: [[String: String]] = []
        var excludedScanlators: [String: [String]] = [:]
        nonisolated(unsafe) var termReplacements: [[String: Any]] = []
    }

    /// Reads and fully decodes a backup file. Pure I/O + parsing, no DB access and no observable
    /// state — safe to call from `Task.detached`.
    private nonisolated static func decodeBackup(at url: URL) throws -> DecodedBackup {
        let data = try Data(contentsOf: url)
        guard
            let payload      = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let mangaDicts   = payload["mangas"]   as? [[String: Any]],
            let chapterDicts = payload["chapters"] as? [[String: Any]]
        else {
            throw NSError(
                domain: "Yomi", code: 1,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid backup file")]
            )
        }

        var result = DecodedBackup()
        result.mangas   = mangaDicts.compactMap   { decodeManga($0) }
        result.chapters = chapterDicts.compactMap { decodeChapter($0) }
        result.categories = (payload["categories"] as? [[String: Any]] ?? []).compactMap { dict in
            guard
                let id   = dict["id"]   as? String,
                let name = dict["name"] as? String,
                let sort = dict["sort"] as? Int
            else { return nil }
            return DecodedBackup.CategoryRow(id: id, name: name, sort: sort)
        }
        result.novels = (payload["novels"] as? [[String: Any]] ?? [])
            .compactMap { decodeNovel($0) }
        result.novelChapters = (payload["novelChapters"] as? [[String: Any]] ?? [])
            .compactMap { decodeNovelChapter($0) }
        result.novelCatPairs = payload["novelCategories"] as? [[String: String]] ?? []
        result.mangaCatPairs = payload["mangaCategories"] as? [[String: String]] ?? []
        result.excludedScanlators = payload["excludedScanlators"] as? [String: [String]] ?? [:]
        result.termReplacements = payload["termReplacements"] as? [[String: Any]] ?? []
        return result
    }

    // MARK: - Encode Helpers

    private nonisolated static func encodeCategory(_ c: Category) -> [String: Any] {
        ["id": c.id, "name": c.name, "sort": c.sort]
    }

    private nonisolated static func encodeManga(_ m: Manga, added: Double?) -> [String: Any] {
        var d: [String: Any] = [
            "id":             m.id,
            "path":           m.path,
            "sourceId":       m.sourceId,
            "title":          m.title,
            "status":         m.status.rawValue,
            "genres":         m.genres,
            "inLibrary":      m.inLibrary,
            "isLocal":        m.isLocal,
            "readingSeconds": m.readingSeconds
        ]
        if let added, added.isFinite { d["libraryAddedAt"] = added }
        if let v = m.coverURL?.absoluteString { d["coverURL"]      = v }
        if let v = m.summary                  { d["summary"]       = v }
        if let v = m.author                   { d["author"]        = v }
        if let v = m.artist                   { d["artist"]        = v }
        if let v = m.lastReadAt               { d["lastReadAt"]       = ISO8601DateFormatter().string(from: v) }
        if let v = m.lastUpdatedAt            { d["lastUpdatedAt"]    = ISO8601DateFormatter().string(from: v) }
        if m.readingStatus != .none            { d["readingStatus"]    = m.readingStatus.rawValue }
        if let v = m.customCoverPath          { d["customCoverPath"]  = v }
        if let v = m.notes                    { d["notes"]            = v }
        return d
    }

    private nonisolated static func encodeChapter(_ c: Chapter) -> [String: Any] {
        var d: [String: Any] = [
            "id":             c.id,
            "mangaId":        c.mangaId,
            "path":           c.path,
            "name":           c.name,
            "isRead":         c.isRead,
            "isDownloaded":   c.isDownloaded,
            "progress":       c.progress,
            "readingSeconds": c.readingSeconds
        ]
        if let v = c.chapterNumber { d["chapterNumber"] = v }
        if let v = c.readAt        { d["readAt"]        = ISO8601DateFormatter().string(from: v) }
        if let v = c.scanlator     { d["scanlator"]     = v }
        if c.lastPageRead > 0      { d["lastPageRead"]  = c.lastPageRead }
        if c.isBookmarked          { d["isBookmarked"]  = true }
        return d
    }

    // MARK: - Decode Helpers

    private nonisolated static func decodeManga(_ d: [String: Any]) -> Manga? {
        guard
            let id       = d["id"]       as? String,
            let path     = d["path"]     as? String,
            let sourceId = d["sourceId"] as? String,
            let title    = d["title"]    as? String
        else { return nil }
        let fmt = ISO8601DateFormatter()
        return Manga(
            id:             id,
            path:           path,
            sourceId:       sourceId,
            title:          title,
            coverURL:       (d["coverURL"] as? String).flatMap { URL(string: $0) },
            summary:        d["summary"] as? String,
            author:         d["author"]  as? String,
            artist:         d["artist"]  as? String,
            status:         MangaStatus(rawValue: d["status"] as? String ?? "") ?? .unknown,
            genres:         d["genres"]  as? [String] ?? [],
            inLibrary:      d["inLibrary"]  as? Bool ?? false,
            isLocal:        d["isLocal"]    as? Bool ?? false,
            lastReadAt:     (d["lastReadAt"]    as? String).flatMap { fmt.date(from: $0) },
            lastUpdatedAt:  (d["lastUpdatedAt"] as? String).flatMap { fmt.date(from: $0) },
            readingSeconds: d["readingSeconds"] as? Int ?? 0,
            readingStatus:  ReadingStatus(rawValue: d["readingStatus"] as? String ?? "none") ?? .none,
            customCoverPath: d["customCoverPath"] as? String,
            notes: d["notes"] as? String
        )
    }

    private nonisolated static func decodeChapter(_ d: [String: Any]) -> Chapter? {
        guard
            let id      = d["id"]      as? String,
            let mangaId = d["mangaId"] as? String,
            let path    = d["path"]    as? String,
            let name    = d["name"]    as? String
        else { return nil }
        let fmt = ISO8601DateFormatter()
        return Chapter(
            id:             id,
            mangaId:        mangaId,
            path:           path,
            name:           name,
            chapterNumber:  d["chapterNumber"]  as? Double,
            isRead:         d["isRead"]         as? Bool ?? false,
            // The backup never contains the actual downloaded page files (only on-disk, never
            // serialized) — trusting a backed-up isDownloaded=true here would leave the chapter
            // showing as "downloaded" in the UI (filterable/badged) with nothing on disk to back
            // it up. See finding #102.
            isDownloaded:   false,
            downloadedAt:   nil,
            readAt:         (d["readAt"] as? String).flatMap { fmt.date(from: $0) },
            progress:       d["progress"]       as? Double ?? 0,
            readingSeconds: d["readingSeconds"] as? Int ?? 0,
            lastPageRead:   d["lastPageRead"]   as? Int ?? 0,
            scanlator:      d["scanlator"]      as? String,
            isBookmarked:   d["isBookmarked"]   as? Bool ?? false
        )
    }

    private nonisolated static func encodeNovel(_ n: Novel) -> [String: Any] {
        var d: [String: Any] = [
            "id":             n.id,
            "path":           n.path,
            "sourceId":       n.sourceId,
            "title":          n.title,
            "status":         n.status,
            "genres":         n.genres,
            "inLibrary":      n.inLibrary,
            "readingSeconds": n.readingSeconds,
            "readingStatus":  n.readingStatus.rawValue
        ]
        if let v = n.coverURL?.absoluteString { d["coverURL"]      = v }
        if let v = n.summary                  { d["summary"]       = v }
        if let v = n.author                   { d["author"]        = v }
        if let v = n.lastReadAt               { d["lastReadAt"]    = ISO8601DateFormatter().string(from: v) }
        if let v = n.lastUpdatedAt            { d["lastUpdatedAt"] = ISO8601DateFormatter().string(from: v) }
        if let v = n.notes                    { d["notes"]           = v }
        if let v = n.customCoverPath          { d["customCoverPath"] = v }
        return d
    }

    private nonisolated static func encodeNovelChapter(_ c: NovelChapter) -> [String: Any] {
        var d: [String: Any] = [
            "id":             c.id,
            "novelId":        c.novelId,
            "path":           c.path,
            "name":           c.name,
            "isRead":         c.isRead,
            "readingSeconds": c.readingSeconds
        ]
        if let v = c.chapterNumber    { d["chapterNumber"]    = v }
        if let v = c.readAt           { d["readAt"]           = ISO8601DateFormatter().string(from: v) }
        if let v = c.releaseTime      { d["releaseTime"]      = v }
        if let v = c.lastScrollPercent { d["lastScrollPercent"] = v }
        if c.isBookmarked              { d["isBookmarked"]      = true }
        return d
    }

    private nonisolated static func decodeNovel(_ d: [String: Any]) -> Novel? {
        guard
            let id       = d["id"]       as? String,
            let path     = d["path"]     as? String,
            let sourceId = d["sourceId"] as? String,
            let title    = d["title"]    as? String
        else { return nil }
        let fmt = ISO8601DateFormatter()
        return Novel(
            id:             id,
            path:           path,
            sourceId:       sourceId,
            title:          title,
            coverURL:       (d["coverURL"] as? String).flatMap { URL(string: $0) },
            summary:        d["summary"] as? String,
            author:         d["author"]  as? String,
            status:         d["status"]  as? String ?? "",
            genres:         d["genres"]  as? [String] ?? [],
            inLibrary:      d["inLibrary"]      as? Bool ?? false,
            lastReadAt:     (d["lastReadAt"]    as? String).flatMap { fmt.date(from: $0) },
            lastUpdatedAt:  (d["lastUpdatedAt"] as? String).flatMap { fmt.date(from: $0) },
            readingSeconds: d["readingSeconds"] as? Int ?? 0,
            readingStatus:  ReadingStatus(rawValue: d["readingStatus"] as? String ?? "none") ?? .none,
            notes:          d["notes"] as? String,
            customCoverPath: d["customCoverPath"] as? String
        )
    }

    private nonisolated static func decodeNovelChapter(_ d: [String: Any]) -> NovelChapter? {
        guard
            let id      = d["id"]      as? String,
            let novelId = d["novelId"] as? String,
            let path    = d["path"]    as? String,
            let name    = d["name"]    as? String
        else { return nil }
        let fmt = ISO8601DateFormatter()
        return NovelChapter(
            id:             id,
            novelId:        novelId,
            path:           path,
            name:           name,
            chapterNumber:  d["chapterNumber"] as? Double,
            isRead:         d["isRead"]        as? Bool ?? false,
            readAt:         (d["readAt"] as? String).flatMap { fmt.date(from: $0) },
            releaseTime:    d["releaseTime"]   as? String,
            readingSeconds:    d["readingSeconds"]    as? Int ?? 0,
            lastScrollPercent: d["lastScrollPercent"] as? Double,
            isBookmarked:   d["isBookmarked"] as? Bool ?? false
        )
    }
}
