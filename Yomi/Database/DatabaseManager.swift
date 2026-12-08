import Foundation
import GRDB

// MARK: - appDatabase

/// Module-level DatabaseQueue accessible from any isolation context.
/// Assigned once in DatabaseManager.setup() before any query runs.
/// GRDB DatabaseQueue is internally thread-safe.
nonisolated(unsafe) var appDatabase: DatabaseQueue!

// MARK: - DatabaseManager

/// Manages the SQLite database connection and migrations.
final class DatabaseManager {

    // MARK: - Singleton

    static let shared = DatabaseManager()
    private init() {}

    // MARK: - Setup

    /// Why the library couldn't be opened at launch — nil once it is open. YomiApp shows `DatabaseFailureView` instead
    /// of the app while it is set (S185; before, a failed open or migration was a `fatalError` at every launch).
    private(set) var openError: Error?

    /// Opens the library; on failure keeps the error and leaves `appDatabase` nil instead of stopping Yomi.
    @discardableResult
    func open() -> Bool {
        do {
            try setup()
            openError = nil
            return true
        } catch {
            appDatabase = nil
            openError = error
            print("Failed to open or migrate the Yomi database: \(error)")
            return false
        }
    }

    /// The files the failure screen shares: the library and, when there is one, the copy taken before migrating.
    func filesForSupport() -> [URL] {
        let fm = FileManager.default
        let library = fm.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("yomi.db")
        let copy = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("yomi-before-migration.db")
        return [library, copy].compactMap { $0 }.filter { fm.fileExists(atPath: $0.path) }
    }

    /// Opens (or creates) yomi.db in the user's Documents directory and runs migrations.
    func setup() throws {
        let fileURL = try FileManager.default
            .url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("yomi.db")

        appDatabase = try DatabaseQueue(path: fileURL.path)
        try migrate(appDatabase)
    }

    #if DEBUG
    /// `-yomiFailMigrationOnce`: the first open in this process registers a migration that throws, so the failure
    /// screen and its Try Again can be checked in the simulator (the failed migration isn't recorded — no lasting effect).
    private var simulatedFailureUsed = false
    #endif

    // MARK: - Migrations

    private func migrate(_ db: DatabaseQueue) throws {
        var migrator = Self.makeMigrator()
        #if DEBUG
        if CommandLine.arguments.contains("-yomiFailMigrationOnce") && !simulatedFailureUsed {
            simulatedFailureUsed = true
            migrator.registerMigration("zz_debug_simulated_failure") { _ in
                throw DatabaseError(message: "Simulated migration failure (-yomiFailMigrationOnce)")
            }
        }
        #endif
        snapshotBeforeMigrating(db, migrator)
        try migrator.migrate(db)
    }

    /// Every schema migration, in order. Static and free of app state so `scripts/migration-chain-tests` runs the
    /// real chain on macOS (S193, S189 audit #15).
    nonisolated static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()

        // v1 — initial tables
        migrator.registerMigration("v1_initial") { db in

            try db.create(table: "manga", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("path",          .text).notNull()
                t.column("sourceId",      .text).notNull()
                t.column("title",         .text).notNull()
                t.column("coverURL",      .text)
                t.column("summary",       .text)
                t.column("author",        .text)
                t.column("artist",        .text)
                t.column("status",        .text).notNull().defaults(to: "unknown")
                t.column("genres",        .text).notNull().defaults(to: "[]")
                t.column("inLibrary",     .boolean).notNull().defaults(to: false)
                t.column("isLocal",       .boolean).notNull().defaults(to: false)
                t.column("lastReadAt",    .datetime)
                t.column("lastUpdatedAt", .datetime)
            }

            try db.create(table: "chapter", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("mangaId",       .text).notNull().references("manga", onDelete: .cascade)
                t.column("path",          .text).notNull()
                t.column("name",          .text).notNull()
                t.column("chapterNumber", .double)
                t.column("isRead",        .boolean).notNull().defaults(to: false)
                t.column("isDownloaded",  .boolean).notNull().defaults(to: false)
                t.column("readAt",        .datetime)
                t.column("progress",      .double).notNull().defaults(to: 0.0)
            }

            try db.create(table: "category", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("sort", .integer).notNull().defaults(to: 0)
            }

            try db.create(table: "source", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("name",        .text).notNull()
                t.column("language",    .text).notNull()
                t.column("version",     .text).notNull()
                t.column("iconURL",     .text)
                t.column("baseURL",     .text).notNull()
                t.column("isInstalled", .boolean).notNull().defaults(to: false)
                t.column("isNSFW",      .boolean).notNull().defaults(to: false)
            }
        }

        migrator.registerMigration("v2_extensions") { db in
            try db.create(table: "extension", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("name",          .text).notNull()
                t.column("version",       .text).notNull()
                t.column("language",      .text).notNull()
                t.column("iconURL",       .text)
                t.column("sourceListURL", .text).notNull()
                t.column("isInstalled",   .boolean).notNull().defaults(to: false)
                t.column("isNSFW",        .boolean).notNull().defaults(to: false)
                t.column("sourceIds",     .text).notNull().defaults(to: "[]")
            }
        }

        migrator.registerMigration("v3_novels") { db in

            try db.create(table: "novel", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("path",          .text).notNull()
                t.column("sourceId",      .text).notNull()
                t.column("title",         .text).notNull()
                t.column("coverURL",      .text)
                t.column("summary",       .text)
                t.column("author",        .text)
                t.column("status",        .text).notNull().defaults(to: "unknown")
                t.column("genres",        .text).notNull().defaults(to: "[]")
                t.column("inLibrary",     .boolean).notNull().defaults(to: false)
                t.column("lastReadAt",    .datetime)
                t.column("lastUpdatedAt", .datetime)
            }

            try db.create(table: "novel_chapter", ifNotExists: true) { t in
                t.primaryKey("id", .text)
                t.column("novelId",       .text).notNull().references("novel", onDelete: .cascade)
                t.column("path",          .text).notNull()
                t.column("name",          .text).notNull()
                t.column("chapterNumber", .double)
                t.column("isRead",        .boolean).notNull().defaults(to: false)
                t.column("readAt",        .datetime)
                t.column("releaseTime",   .text)
            }
        }

        migrator.registerMigration("v4_reading_insights") { db in
            try db.alter(table: "manga") { t in
                t.add(column: "readingSeconds", .integer).notNull().defaults(to: 0)
            }
            try db.alter(table: "novel") { t in
                t.add(column: "readingSeconds", .integer).notNull().defaults(to: 0)
            }
        }

        migrator.registerMigration("v4_reading_time") { db in
            try db.alter(table: "chapter") { t in
                t.add(column: "readingSeconds", .integer).notNull().defaults(to: 0)
            }
        }

        migrator.registerMigration("v5_categories") { db in
            // Join table: manga ↔ category (many-to-many)
            try db.create(table: "manga_category", ifNotExists: true) { t in
                t.column("mangaId",    .text).notNull().references("manga",    onDelete: .cascade)
                t.column("categoryId", .text).notNull().references("category", onDelete: .cascade)
                t.primaryKey(["mangaId", "categoryId"])
            }
            // category.sort already exists from v1_initial — no ALTER needed
        }

        migrator.registerMigration("v6_downloads") { db in
            try db.alter(table: "chapter") { t in
                t.add(column: "downloadedAt", .text)
            }
        }

        migrator.registerMigration("v7_reading_status") { db in
            try db.alter(table: "manga") { t in
                t.add(column: "readingStatus", .text).notNull().defaults(to: "none")
            }
        }

        migrator.registerMigration("v8_last_page") { db in
            try db.alter(table: "chapter") { t in
                t.add(column: "lastPageRead", .integer).notNull().defaults(to: 0)
            }
        }

        migrator.registerMigration("v9_novel_chapter_reading_time") { db in
            try db.alter(table: "novel_chapter") { t in
                t.add(column: "readingSeconds", .integer).notNull().defaults(to: 0)
            }
        }

        migrator.registerMigration("v10_novel_category") { db in
            try db.create(table: "novel_category", ifNotExists: true) { t in
                t.column("novelId", .text).notNull()
                    .references("novel", onDelete: .cascade)
                t.column("categoryId", .text).notNull()
                    .references("category", onDelete: .cascade)
                t.primaryKey(["novelId", "categoryId"])
            }
        }

        migrator.registerMigration("v11_novel_reading_status") { db in
            try db.alter(table: "novel") { t in
                t.add(column: "readingStatus", .text).notNull().defaults(to: "none")
            }
        }

        migrator.registerMigration("v12_scanlator") { db in
            try db.alter(table: "chapter") { t in
                t.add(column: "scanlator", .text)
            }
        }

        migrator.registerMigration("v13_custom_cover") { db in
            try db.alter(table: "manga") { t in
                t.add(column: "customCoverPath", .text)
            }
        }

        migrator.registerMigration("v14_manga_notes") { db in
            try db.alter(table: "manga") { t in
                t.add(column: "notes", .text)
            }
        }

        migrator.registerMigration("v15_novel_notes") { db in
            try db.alter(table: "novel") { t in
                t.add(column: "notes", .text)
            }
        }

        migrator.registerMigration("v16_novel_custom_cover") { db in
            try db.alter(table: "novel") { t in
                t.add(column: "customCoverPath", .text)
            }
        }

        migrator.registerMigration("v17_novel_scroll") { db in
            try db.alter(table: "novel_chapter") { t in
                t.add(column: "lastScrollPercent", .double)
            }
        }

        migrator.registerMigration("v18_indexes") { db in
            try db.create(index: "idx_chapter_mangaid",
                          on: "chapter", columns: ["mangaId"], ifNotExists: true)
            try db.create(index: "idx_chapter_unread",
                          on: "chapter", columns: ["mangaId", "isRead"], ifNotExists: true)
            try db.create(index: "idx_novel_chapter_novelid",
                          on: "novel_chapter", columns: ["novelId"], ifNotExists: true)
        }

        migrator.registerMigration("v19_source_indexes") { db in
            try db.create(index: "idx_manga_sourceid",
                          on: "manga", columns: ["sourceId"], ifNotExists: true)
            try db.create(index: "idx_novel_sourceid",
                          on: "novel", columns: ["sourceId"], ifNotExists: true)
        }

        // CloudKit sync (S102): recordName -> (recordType, localKey) reverse index.
        // CKSyncEngine's pending-change queue only carries CKRecord.IDs (recordName is a SHA256 hash
        // of the local key, to stay within CloudKit's recordName limits regardless of source-URL
        // length) — this table is what lets CloudSyncManager turn a bare recordID back into "which
        // GRDB row do I re-fetch to build this record" when the engine asks for a send batch.
        migrator.registerMigration("v20_cloud_sync_map") { db in
            try db.create(table: "cloud_sync_map", ifNotExists: true) { t in
                t.column("recordName", .text).primaryKey()
                t.column("recordType", .text).notNull()
                t.column("key", .text).notNull()
                // Archived CKRecord (NSSecureCoding via CKRecord's own coder) from the last time we
                // saved or fetched this record — reused as the base for the next save so it carries
                // the real server recordChangeTag. Without this, every save would be a "fresh" record
                // with no change tag, defeating CloudKit's conflict detection entirely.
                t.column("recordData", .blob)
            }
        }

        // CloudKit sync fixes (S105, code-review findings #41/#43):
        // - `pendingChange` on cloud_sync_map durably records a dirty/delete mark made while no
        //   CKSyncEngine is running yet (the async window during CloudSyncManager.enable()'s
        //   accountStatus check) — drained into the engine's own persisted state right after the
        //   engine is created, instead of being silently dropped.
        // - `pending_chapter_state`/`pending_novel_chapter_state` hold a remote chapter-state change
        //   that arrived before the chapter row itself was ever locally cached (its detail page was
        //   never opened on this device). A real upsert isn't possible here — the sync payload only
        //   carries read-state fields, not the full chapter row (title/url/chapterNumber/etc. only
        //   exist plugin-side) — so the change is stashed and replayed once the chapter actually gets
        //   inserted locally (ChapterQueries.insertAllIgnoringConflicts/insertMangaAndChapters,
        //   NovelQueries.insertAllIgnoringConflicts).
        migrator.registerMigration("v21_cloud_sync_pending") { db in
            try db.alter(table: "cloud_sync_map") { t in
                t.add(column: "pendingChange", .text)
            }
            try db.create(table: "pending_chapter_state", ifNotExists: true) { t in
                t.column("mangaId", .text).notNull()
                t.column("chapterId", .text).notNull()
                t.column("isRead", .boolean).notNull()
                t.column("progress", .double).notNull()
                t.column("lastPageRead", .integer).notNull()
                t.column("readAt", .datetime)
                t.column("readingSeconds", .integer).notNull()
                t.primaryKey(["mangaId", "chapterId"])
            }
            try db.create(table: "pending_novel_chapter_state", ifNotExists: true) { t in
                t.column("novelId", .text).notNull()
                t.column("chapterId", .text).notNull()
                t.column("isRead", .boolean).notNull()
                t.column("readAt", .datetime)
                t.column("readingSeconds", .integer).notNull()
                t.column("lastScrollPercent", .double)
                t.primaryKey(["novelId", "chapterId"])
            }
        }

        // `NovelQueries.fetchUnreadCountsByNovel()` runs `WHERE isRead = 0 GROUP BY novelId` on
        // every Library load; `chapter` had `idx_chapter_unread` for the identical query since
        // v18, `novel_chapter` never got its counterpart (Known Issue #144).
        migrator.registerMigration("v22_novel_chapter_unread_index") { db in
            try db.create(index: "idx_novel_chapter_unread",
                          on: "novel_chapter", columns: ["novelId", "isRead"], ifNotExists: true)
        }

        // When a library refresh first saw a chapter — the Updates feed lists these, one row per chapter
        // (S141, PacoDealer: Tachimanga-style "Chapter 28", tap = read it). Not in the Chapter/NovelChapter
        // structs on purpose: whole-row writes of those models then can't overwrite it.
        migrator.registerMigration("v23_chapter_fetched_at") { db in
            try db.alter(table: "chapter") { t in t.add(column: "fetchedAt", .datetime) }
            try db.alter(table: "novel_chapter") { t in t.add(column: "fetchedAt", .datetime) }
            try db.create(index: "idx_chapter_fetched", on: "chapter", columns: ["fetchedAt"], ifNotExists: true)
            try db.create(index: "idx_novel_chapter_fetched", on: "novel_chapter",
                          columns: ["fetchedAt"], ifNotExists: true)
        }

        // Chapters saved without a number get one read from their name, by Mihon's rules (S144). Keiyoushi
        // extensions that report -1 (Asura) saved EVERY chapter without one, so their titles sat in the
        // source's newest-first order and Continue / Next ran backwards. New chapters are parsed on arrival
        // (KeiyoushiMapping.chapter); this fixes the ones already saved. Names without a number stay NULL.
        migrator.registerMigration("v24_parse_missing_chapter_numbers") { db in
            let tables = [("chapter", "manga", "mangaId"), ("novel_chapter", "novel", "novelId")]
            for (table, parent, key) in tables {
                let rows = try Row.fetchAll(db, sql: """
                    SELECT c.id, c.name, p.title FROM \(table) c JOIN \(parent) p ON p.id = c.\(key)
                    WHERE c.chapterNumber IS NULL
                    """)
                for row in rows {
                    guard let n = ChapterRecognition.number(mangaTitle: row["title"], chapterName: row["name"],
                                                            sourceNumber: nil) else { continue }
                    try db.execute(sql: "UPDATE \(table) SET chapterNumber = ? WHERE id = ?",
                                   arguments: [n, row["id"] as String])
                }
            }
        }

        // S147: before S147 a .tachibk import filed every non-MangaDex title under `tachiyomi_<id>`, a source id
        // nothing can serve — rows that can never open or refresh (PacoDealer's phone: 106 titles, 12,759 chapters, all
        // hidden). Removes only titles no user state touches: not in the library, never read, no reading time, no
        // category, no downloaded or timed chapter. `substr` because `_` is a LIKE wildcard. Chapters and category
        // links cascade; pending chapter state has no FK, so it's cleared explicitly. Sync mappings never uploaded
        // (no recordData) are dropped; an uploaded one is marked for deletion instead of being forgotten.
        migrator.registerMigration("v25_remove_dead_tachiyomi_imports") { db in
            try db.execute(sql: """
                CREATE TEMP TABLE dead_import_ids AS
                SELECT m.id FROM manga m
                WHERE substr(m.sourceId, 1, 10) = 'tachiyomi_'
                  AND m.inLibrary = 0 AND m.lastReadAt IS NULL AND m.readingSeconds = 0
                  AND NOT EXISTS (SELECT 1 FROM manga_category mc WHERE mc.mangaId = m.id)
                  AND NOT EXISTS (SELECT 1 FROM chapter c WHERE c.mangaId = m.id
                                  AND (c.isDownloaded = 1 OR c.readingSeconds > 0))
                """)
            let ownsKey = """
                recordType IN ('manga', 'mangaChapterState', 'mangaCategoryLink')
                AND (key IN (SELECT id FROM dead_import_ids)
                     OR (instr(key, '|') > 0 AND substr(key, 1, instr(key, '|') - 1) IN (SELECT id FROM dead_import_ids)))
                """
            try db.execute(sql: "DELETE FROM cloud_sync_map WHERE recordData IS NULL AND \(ownsKey)")
            try db.execute(sql: "UPDATE cloud_sync_map SET pendingChange = 'delete' WHERE recordData IS NOT NULL AND \(ownsKey)")
            try db.execute(sql: "DELETE FROM pending_chapter_state WHERE mangaId IN (SELECT id FROM dead_import_ids)")
            try db.execute(sql: "DELETE FROM chapter WHERE mangaId IN (SELECT id FROM dead_import_ids)")
            try db.execute(sql: "DELETE FROM manga WHERE id IN (SELECT id FROM dead_import_ids)")
            try db.execute(sql: "DROP TABLE dead_import_ids")
        }

        // Migrate's "Tracking" option (S149, Tachimanga parity): trackers find a title by NAME, so a title migrated
        // to a source that names it differently would stop syncing. The old name rides along here.
        migrator.registerMigration("v26_manga_tracking_title") { db in
            try db.alter(table: "manga") { t in t.add(column: "trackingTitle", .text) }
        }

        // Smart updates (S166, Mihon's FetchInterval): when each library title is next expected to get a chapter, read
        // from its release days. `uploadedAt` = the source's date for a chapter (Keiyoushi `date_upload`; JS plugins
        // give none). `fetchInterval` 0 = not worked out yet, negative = set by the user. Like v23 `fetchedAt`, none
        // of these are in the model structs, so whole-row writes of those can't overwrite them.
        migrator.registerMigration("v27_fetch_interval") { db in
            try db.alter(table: "chapter") { t in t.add(column: "uploadedAt", .datetime) }
            for table in ["manga", "novel"] {
                try db.alter(table: table) { t in
                    t.add(column: "fetchInterval", .integer).notNull().defaults(to: 0)
                    t.add(column: "nextUpdate", .datetime)
                }
            }
        }

        // E15 (S167, Mihon's excluded_scanlator + chapter bookmarks). Groups hidden per manga, applied to the chapter
        // list, unread counts, Updates and Continue. `isBookmarked` is read into the chapter structs but never written
        // by a whole-row save — only `setBookmarked`, so a stale copy can't clear it. Both sync (MangaChapterState /
        // NovelChapterState `isBookmarked`, Manga `excludedScanlators`); the pending tables carry the bookmark too.
        migrator.registerMigration("v28_scanlator_exclusion_bookmarks") { db in
            try db.create(table: "excluded_scanlator") { t in
                t.column("mangaId", .text).notNull().references("manga", onDelete: .cascade)
                t.column("scanlator", .text).notNull()
                t.primaryKey(["mangaId", "scanlator"])
            }
            for table in ["chapter", "novel_chapter", "pending_chapter_state", "pending_novel_chapter_state"] {
                try db.alter(table: table) { t in t.add(column: "isBookmarked", .boolean).notNull().defaults(to: false) }
            }
        }

        // L3a (S171): when a library title was last checked against its source — by a refresh or by opening it. Opening
        // asks the source again only after an hour (Tachimanga v3.4). Device-local like v27, not in the model or sync.
        migrator.registerMigration("v29_last_checked") { db in
            for table in ["manga", "novel"] {
                try db.alter(table: table) { t in t.add(column: "lastCheckedAt", .datetime) }
            }
        }

        // I (S177): term replacement rules for novels — `novelId` NULL = every novel. Device-local (not synced), but in
        // backups. Applied when a chapter is read (`NovelContent.html`, `TermReplacer`).
        migrator.registerMigration("v30_term_replacement") { db in
            try db.create(table: "term_replacement") { t in
                t.column("id", .text).primaryKey()
                // No foreign key: a novel opened from Browse may not have a row yet, and its rules should still save.
                t.column("novelId", .text)
                t.column("find", .text).notNull()
                t.column("replacement", .text).notNull()
                t.column("matchCase", .boolean).notNull().defaults(to: true)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "term_replacement_novel", on: "term_replacement", columns: ["novelId"])
        }

        // Novel chapter ids are list POSITIONS on the detail page (`<novelId>-ch-<index>`), so the same id can name a
        // different chapter on another device. Synced novel chapter state now carries the chapter's path and is
        // matched by it (S191, S189 audit #4): the stash keeps the path, and the lookup needs an index.
        migrator.registerMigration("v31_novel_sync_path") { db in
            try db.alter(table: "pending_novel_chapter_state") { t in t.add(column: "path", .text) }
            try db.create(index: "idx_novel_chapter_path", on: "novel_chapter", columns: ["novelId", "path"],
                          ifNotExists: true)
        }

        // S192 (#242): WHEN a chapter's reading state last changed on this device (Unix seconds), so a CloudKit
        // conflict keeps the newer change instead of "server wins". Stamped by a trigger on every REAL change (a
        // write that sets the same values doesn't count), so no reader/list/backup path can forget it. Applying a
        // record from iCloud overwrites the stamp with the record's own time right after (CloudSyncManager). NULL =
        // never changed here since this migration. Not in the model structs; the stashes carry the remote time.
        migrator.registerMigration("v32_chapter_state_changed_at") { db in
            for table in ["chapter", "novel_chapter", "pending_chapter_state", "pending_novel_chapter_state"] {
                try db.alter(table: table) { t in t.add(column: "stateChangedAt", .double) }
            }
            let now = "(julianday('now') - 2440587.5) * 86400.0"
            func changed(_ columns: [String]) -> String {
                columns.map { "NEW.\($0) IS NOT OLD.\($0)" }.joined(separator: " OR ")
            }
            let manga = ["isRead", "progress", "lastPageRead", "readAt", "readingSeconds", "isBookmarked"]
            let novel = ["isRead", "readAt", "readingSeconds", "lastScrollPercent", "isBookmarked"]
            try db.execute(sql: """
                CREATE TRIGGER chapter_state_changed_at AFTER UPDATE OF \(manga.joined(separator: ", ")) ON chapter
                WHEN \(changed(manga))
                BEGIN UPDATE chapter SET stateChangedAt = \(now) WHERE id = NEW.id; END
                """)
            try db.execute(sql: """
                CREATE TRIGGER novel_chapter_state_changed_at AFTER UPDATE OF \(novel.joined(separator: ", ")) ON novel_chapter
                WHEN \(changed(novel))
                BEGIN UPDATE novel_chapter SET stateChangedAt = \(now) WHERE id = NEW.id; END
                """)
        }

        // A2 (S209, Komikku's library update errors, Apache-2.0): the titles whose last library update FAILED and why,
        // so the list survives a relaunch. One row per title (`kind` = "manga"/"novel"), replaced on the next failure,
        // deleted on the next success. Device-local: not synced, not in backups. No foreign key (two parent tables) —
        // rows of titles no longer in the library are skipped and pruned when read (`UpdateErrorQueries.fetchAll`).
        migrator.registerMigration("v33_update_error") { db in
            try db.create(table: "update_error") { t in
                t.column("kind", .text).notNull()
                t.column("titleId", .text).notNull()
                t.column("message", .text).notNull()
                t.column("failedAt", .datetime).notNull()
                t.primaryKey(["kind", "titleId"])
            }
        }

        // A3 (S209, J2K's per-series viewer, Apache-2.0): the reading mode chosen INSIDE the reader for this manga
        // (`ReaderMode` raw value); NULL = follow Settings (and the webtoon-tag guess). Not in the model struct, like
        // v27/v29 — read and written by `MangaQueries.readerMode` / `setReaderMode`; synced on the Manga record.
        migrator.registerMigration("v34_manga_reader_mode") { db in
            try db.alter(table: "manga") { t in t.add(column: "readerMode", .text) }
        }

        migrator.registerMigration("v35_panelpunk_library_added") { db in
            try db.alter(table: "manga") { t in t.add(column: "libraryAddedAt", .double) }
            try db.execute(sql: """
                CREATE TRIGGER panelpunk_added_insert AFTER INSERT ON manga
                WHEN NEW.inLibrary = 1 BEGIN
                    UPDATE manga SET libraryAddedAt = julianday('now') WHERE id = NEW.id;
                END
                """)
            try db.execute(sql: """
                CREATE TRIGGER panelpunk_added_update AFTER UPDATE OF inLibrary ON manga
                WHEN NEW.inLibrary = 1 AND OLD.inLibrary = 0 BEGIN
                    UPDATE manga SET libraryAddedAt = julianday('now') WHERE id = NEW.id;
                END
                """)
        }
        migrator.registerMigration("v36_panelpunk_favorite") { db in
            try db.alter(table: "manga") { $0.add(column: "panelPunkFavorite", .boolean) }
        }
        return migrator
    }

    /// A failed migration keeps Yomi on `DatabaseFailureView` (S185), so before pending migrations run on an
    /// existing library, the database is copied as it was to Application Support/`yomi-before-migration.db` (one
    /// file, replaced each time) — the data can then be recovered from the device. Never blocks the launch (S184).
    private func snapshotBeforeMigrating(_ db: DatabaseQueue, _ migrator: DatabaseMigrator) {
        do {
            let pending: Bool = try db.read { db in
                try !migrator.completedMigrations(db).isEmpty && !migrator.hasCompletedMigrations(db)
            }
            guard pending else { return }
            let folder = try FileManager.default
                .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let copyURL = folder.appendingPathComponent("yomi-before-migration.db")
            try? FileManager.default.removeItem(at: copyURL)
            try db.backup(to: DatabaseQueue(path: copyURL.path))
        } catch {
            print("Pre-migration copy failed: \(error)")
        }
    }

    // MARK: - Repair

    /// User-facing "Repair Database" action (Tachimanga parity — Storage screen). Runs SQLite's
    /// own integrity check, then VACUUMs to reclaim space and defragment. `integrity_check`
    /// returns a single row "ok" when clean, or one row per problem found — surfaced verbatim to
    /// the user rather than summarized, since a real corruption report needs the raw detail.
    nonisolated func repair() throws -> String {
        let issues: [String] = try appDatabase.read { db in
            try String.fetchAll(db, sql: "PRAGMA integrity_check")
        }
        // VACUUM must run outside a transaction — appDatabase.write wraps its closure in one,
        // which SQLite rejects VACUUM inside of.
        try appDatabase.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM")
        }
        if issues == ["ok"] {
            return String(localized: "No issues found. Database optimized.")
        }
        return String(localized: "Issues found and left as-is (repair doesn't rewrite data):\n") + issues.joined(separator: "\n")
    }
}

// MARK: - GRDB: Manga

extension Manga: FetchableRecord, PersistableRecord {
    static let databaseTableName = "manga"

    nonisolated init(row: Row) throws {
        id            = row["id"]
        path          = row["path"]
        sourceId      = row["sourceId"]
        title         = row["title"]
        coverURL      = (row["coverURL"] as String?).flatMap { URL(string: $0) }
        summary       = row["summary"]
        author        = row["author"]
        artist        = row["artist"]
        status        = MangaStatus(rawValue: row["status"]) ?? .unknown
        let raw: String = row["genres"] ?? "[]"
        genres        = (try? JSONDecoder().decode([String].self, from: Data(raw.utf8))) ?? []
        inLibrary      = row["inLibrary"]
        isLocal        = row["isLocal"]
        lastReadAt     = row["lastReadAt"]
        lastUpdatedAt  = row["lastUpdatedAt"]
        readingSeconds  = row["readingSeconds"] ?? 0
        readingStatus   = ReadingStatus(rawValue: row["readingStatus"] ?? "none") ?? .none
        customCoverPath = row["customCoverPath"]
        notes           = row["notes"]
        trackingTitle   = row["trackingTitle"]   // v26; was never read or written before S189 (Migrate's Tracking did nothing)
    }

    nonisolated func encode(to container: inout PersistenceContainer) throws {
        container["id"]              = id
        container["path"]            = path
        container["sourceId"]        = sourceId
        container["title"]           = title
        container["coverURL"]        = coverURL?.absoluteString
        container["summary"]         = summary
        container["author"]          = author
        container["artist"]          = artist
        container["status"]          = status.rawValue
        container["genres"]          = (try? JSONEncoder().encode(genres))
                                           .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        container["inLibrary"]       = inLibrary
        container["isLocal"]         = isLocal
        container["lastReadAt"]      = lastReadAt
        container["lastUpdatedAt"]   = lastUpdatedAt
        container["readingSeconds"]  = readingSeconds
        container["readingStatus"]   = readingStatus.rawValue
        container["customCoverPath"] = customCoverPath
        container["notes"]           = notes
        container["trackingTitle"]   = trackingTitle
    }
}

// MARK: - GRDB: Chapter

extension Chapter: FetchableRecord, PersistableRecord {
    static let databaseTableName = "chapter"

    nonisolated init(row: Row) throws {
        id            = row["id"]
        mangaId       = row["mangaId"]
        path          = row["path"]
        name          = row["name"]
        chapterNumber = row["chapterNumber"]
        isRead          = row["isRead"]
        isDownloaded    = row["isDownloaded"]
        downloadedAt    = row["downloadedAt"]
        readAt          = row["readAt"]
        progress        = row["progress"]
        readingSeconds  = row["readingSeconds"] ?? 0
        lastPageRead    = row["lastPageRead"] ?? 0
        scanlator       = row["scanlator"]
        isBookmarked    = row["isBookmarked"] ?? false
    }

    nonisolated func encode(to container: inout PersistenceContainer) throws {
        container["id"]             = id
        container["mangaId"]        = mangaId
        container["path"]           = path
        container["name"]           = name
        container["chapterNumber"]  = chapterNumber
        container["isRead"]         = isRead
        container["isDownloaded"]   = isDownloaded
        container["downloadedAt"]   = downloadedAt
        container["readAt"]         = readAt
        container["progress"]       = progress
        container["readingSeconds"] = readingSeconds
        container["lastPageRead"]   = lastPageRead
        container["scanlator"]      = scanlator
    }
}

// MARK: - GRDB: Category

extension Category: FetchableRecord, PersistableRecord {
    static let databaseTableName = "category"

    nonisolated init(row: Row) throws {
        id   = row["id"]
        name = row["name"]
        sort = row["sort"]
    }

    nonisolated func encode(to container: inout PersistenceContainer) throws {
        container["id"]   = id
        container["name"] = name
        container["sort"] = sort
    }
}

// MARK: - GRDB: Extension

extension Extension: FetchableRecord, PersistableRecord {
    static let databaseTableName = "extension"

    nonisolated init(row: Row) throws {
        id            = row["id"]
        name          = row["name"]
        version       = row["version"]
        language      = row["language"]
        iconURL       = (row["iconURL"] as String?).flatMap { URL(string: $0) }
        guard let rawURL: String = row["sourceListURL"], let parsed = URL(string: rawURL) else {
            throw DatabaseError(message: "Extension row has invalid sourceListURL")
        }
        sourceListURL = parsed
        isInstalled   = row["isInstalled"]
        isNSFW        = row["isNSFW"]
        let raw: String = row["sourceIds"] ?? "[]"
        sourceIds     = (try? JSONDecoder().decode([String].self, from: Data(raw.utf8))) ?? []
    }

    nonisolated func encode(to container: inout PersistenceContainer) throws {
        container["id"]            = id
        container["name"]          = name
        container["version"]       = version
        container["language"]      = language
        container["iconURL"]       = iconURL?.absoluteString
        container["sourceListURL"] = sourceListURL.absoluteString
        container["isInstalled"]   = isInstalled
        container["isNSFW"]        = isNSFW
        container["sourceIds"]     = (try? JSONEncoder().encode(sourceIds))
                                         .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

// MARK: - GRDB: Novel

extension Novel: FetchableRecord, PersistableRecord {
    static let databaseTableName = "novel"

    nonisolated init(row: Row) throws {
        id            = row["id"]
        path          = row["path"]
        sourceId      = row["sourceId"]
        title         = row["title"]
        coverURL      = (row["coverURL"] as String?).flatMap { URL(string: $0) }
        summary       = row["summary"]
        author        = row["author"]
        status        = row["status"] ?? "unknown"
        let raw: String = row["genres"] ?? "[]"
        genres        = (try? JSONDecoder().decode([String].self, from: Data(raw.utf8))) ?? []
        inLibrary      = row["inLibrary"]
        lastReadAt     = row["lastReadAt"]
        lastUpdatedAt  = row["lastUpdatedAt"]
        readingSeconds = row["readingSeconds"] ?? 0
        readingStatus  = ReadingStatus(rawValue: row["readingStatus"] ?? "none") ?? .none
        notes          = row["notes"]
        customCoverPath = row["customCoverPath"]
    }

    nonisolated func encode(to container: inout PersistenceContainer) throws {
        container["id"]              = id
        container["path"]            = path
        container["sourceId"]        = sourceId
        container["title"]           = title
        container["coverURL"]        = coverURL?.absoluteString
        container["summary"]         = summary
        container["author"]          = author
        container["status"]          = status
        container["genres"]          = (try? JSONEncoder().encode(genres))
                                           .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        container["inLibrary"]       = inLibrary
        container["lastReadAt"]      = lastReadAt
        container["lastUpdatedAt"]   = lastUpdatedAt
        container["readingSeconds"]  = readingSeconds
        container["readingStatus"]   = readingStatus.rawValue
        container["notes"]           = notes
        container["customCoverPath"] = customCoverPath
    }
}

// MARK: - GRDB: NovelChapter

extension NovelChapter: FetchableRecord, PersistableRecord {
    static let databaseTableName = "novel_chapter"

    nonisolated init(row: Row) throws {
        id                = row["id"]
        novelId           = row["novelId"]
        path              = row["path"]
        name              = row["name"]
        chapterNumber     = row["chapterNumber"]
        isRead            = row["isRead"]
        readAt            = row["readAt"]
        releaseTime       = row["releaseTime"]
        readingSeconds    = row["readingSeconds"] ?? 0
        lastScrollPercent = row["lastScrollPercent"]
        isBookmarked      = row["isBookmarked"] ?? false
    }

    nonisolated func encode(to container: inout PersistenceContainer) throws {
        container["id"]                = id
        container["novelId"]           = novelId
        container["path"]              = path
        container["name"]              = name
        container["chapterNumber"]     = chapterNumber
        container["isRead"]            = isRead
        container["readAt"]            = readAt
        container["releaseTime"]       = releaseTime
        container["readingSeconds"]    = readingSeconds
        container["lastScrollPercent"] = lastScrollPercent
    }
}
