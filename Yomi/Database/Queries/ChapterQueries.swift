import Foundation
import GRDB

/// CRUD operations for the chapter table.
enum ChapterQueries {

    // MARK: - Read

    /// Returns all chapters for a manga ordered by chapterNumber ASC, nulls last.
    nonisolated static func fetchAll(mangaId: String) throws -> [Chapter] {
        try appDatabase.read { db in
            try Chapter
                .filter(Column("mangaId") == mangaId)
                .order(Column("chapterNumber").ascNullsLast)
                .fetchAll(db)
        }
    }

    nonisolated static func chapterIDs(mangaId: String) throws -> Set<String> {
        try appDatabase.read { db in
            Set(try String.fetchAll(db, sql: "SELECT id FROM chapter WHERE mangaId = ?", arguments: [mangaId]))
        }
    }

    /// Returns the chapter with the given id, or nil if not found.
    nonisolated static func fetchOne(id: String) throws -> Chapter? {
        try appDatabase.read { db in
            try Chapter.fetchOne(db, key: id)
        }
    }

    /// Returns the number of downloaded chapters for a manga.
    nonisolated static func downloadedCount(mangaId: String) throws -> Int {
        try appDatabase.read { db in
            try Chapter
                .filter(Column("mangaId") == mangaId)
                .filter(Column("isDownloaded") == true)
                .fetchCount(db)
        }
    }

    /// Returns a [mangaId: unreadCount] dictionary for all library manga in a single SQL query.
    nonisolated static func fetchUnreadCountsByManga() throws -> [String: Int] {
        try appDatabase.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT mangaId, COUNT(*) as cnt FROM chapter WHERE isRead = 0 AND \(notExcluded) GROUP BY mangaId"
            )
            return Dictionary(uniqueKeysWithValues: rows.map { (($0["mangaId"] as String), ($0["cnt"] as Int)) })
        }
    }

    /// Most recently read-or-started chapter name per manga, in ONE query.
    ///
    /// Backs the Home Screen widget's per-title subtitle, which was a hardcoded "Continue reading"
    /// literal for every entry (Known Issue #129). Bulk rather than per-title on purpose — the
    /// widget writes on every library load, and an N+1 here is the same shape as #140.
    nonisolated static func fetchLastTouchedChapterNames(mangaIds: [String]) throws -> [String: String] {
        guard !mangaIds.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: mangaIds.count).joined(separator: ",")
        return try appDatabase.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT mangaId, name FROM (
                    SELECT mangaId, name, ROW_NUMBER() OVER (
                        PARTITION BY mangaId
                        ORDER BY readAt DESC NULLS LAST, chapterNumber DESC
                    ) AS rn
                    FROM chapter
                    WHERE mangaId IN (\(placeholders)) AND (isRead = 1 OR progress > 0)
                ) WHERE rn = 1
                """, arguments: StatementArguments(mangaIds))
            return Dictionary(uniqueKeysWithValues: rows.map { (($0["mangaId"] as String), ($0["name"] as String)) })
        }
    }

    /// All chapters for many manga in ONE query, grouped by mangaId — the bulk form of
    /// `fetchAll(mangaId:)` for callers that would otherwise loop it (Known Issue #140).
    nonisolated static func fetchAllGrouped(mangaIds: [String]) throws -> [String: [Chapter]] {
        guard !mangaIds.isEmpty else { return [:] }
        let chapters: [Chapter] = try appDatabase.read { db in
            try Chapter
                .filter(mangaIds.contains(Column("mangaId")))
                .order(Column("chapterNumber").ascNullsLast)
                .fetchAll(db)
        }
        return Dictionary(grouping: chapters, by: { $0.mangaId })
    }

    /// Returns unread chapters for a manga ordered by chapterNumber ASC, nulls last.
    nonisolated static func fetchUnread(mangaId: String) throws -> [Chapter] {
        try appDatabase.read { db in
            try Chapter
                .filter(Column("mangaId") == mangaId)
                .filter(Column("isRead") == false)
                .filter(sql: notExcluded)
                .order(Column("chapterNumber").ascNullsLast)
                .fetchAll(db)
        }
    }

    // MARK: - Excluded scanlators (v28)

    /// SQL condition on a `chapter` row: its group isn't hidden for its manga. A chapter without a group never is.
    nonisolated static let notExcluded = """
        NOT EXISTS (SELECT 1 FROM excluded_scanlator e WHERE e.mangaId = chapter.mangaId AND e.scanlator = chapter.scanlator)
        """

    /// Groups the user hid for this manga (Mihon's excluded scanlators).
    nonisolated static func excludedScanlators(mangaId: String) throws -> Set<String> {
        try appDatabase.read { db in
            Set(try String.fetchAll(db, sql: "SELECT scanlator FROM excluded_scanlator WHERE mangaId = ?",
                                    arguments: [mangaId]))
        }
    }

    /// Replaces the hidden groups for a manga and marks the manga for sync (`Manga.excludedScanlators`).
    nonisolated static func setExcludedScanlators(_ groups: Set<String>, mangaId: String) throws {
        _ = try appDatabase.write { db in
            try replaceExcludedScanlators(groups, mangaId: mangaId, db: db)
        }
        markCloudDirty(.manga, key: mangaId)
    }

    /// The write itself, for callers already in a transaction (sync apply, backup restore). No dirty mark.
    nonisolated static func replaceExcludedScanlators(_ groups: Set<String>, mangaId: String, db: Database) throws {
        try db.execute(sql: "DELETE FROM excluded_scanlator WHERE mangaId = ?", arguments: [mangaId])
        for group in groups where !group.isEmpty {
            try db.execute(sql: "INSERT OR IGNORE INTO excluded_scanlator (mangaId, scanlator) VALUES (?, ?)",
                           arguments: [mangaId, group])
        }
    }

    // MARK: - Write

    /// Inserts or updates a chapter (save = INSERT OR REPLACE).
    nonisolated static func upsert(_ chapter: Chapter) throws {
        _ = try appDatabase.write { db in
            try chapter.save(db)
        }
        markCloudDirty(.mangaChapterState, key: "\(chapter.mangaId)|\(chapter.id)")
    }

    /// Inserts new chapters ignoring conflicts (INSERT OR IGNORE).
    /// Never overwrites existing isRead, isDownloaded, or progress values.
    /// Call after fetching the chapter list from JSBridge, before merging with DB state.
    nonisolated static func insertAllIgnoringConflicts(_ chapters: [Chapter]) throws {
        _ = try appDatabase.write { db in
            for chapter in chapters {
                try chapter.insert(db, onConflict: .ignore)
            }
            // Replays any CloudKit chapter-state change that arrived before these chapters existed
            // locally — see CloudSyncManager's code-review finding #41.
            try CloudSyncManager.applyPendingChapterStates(chapters, db: db)
        }
    }

    /// Points existing chapters at the path the source just returned (S147). Chapter ids hash only the URL, while a
    /// Keiyoushi path also carries the extension's memo (Asura's slug, whose suffix rotates) — and a chapter saved by
    /// an import or an older refresh keeps its old path under INSERT OR IGNORE. Only `path` and a newly recognized
    /// `chapterNumber` change (S165: numbers read from the whole list correct ones saved by the single-name rules,
    /// e.g. "Group 2 Chapter 387" saved as 2); a number is never cleared. Read state stays.
    nonisolated static func refreshPaths(_ chapters: [Chapter]) throws {
        guard !chapters.isEmpty else { return }
        try appDatabase.write { db in try refreshPaths(chapters, db: db) }
    }

    nonisolated static func refreshPaths(_ chapters: [Chapter], db: Database) throws {
        for chapter in chapters {
            try db.execute(sql: """
                UPDATE chapter SET path = ?, chapterNumber = COALESCE(?, chapterNumber)
                WHERE id = ? AND mangaId = ? AND (path != ? OR (? IS NOT NULL AND chapterNumber IS NOT ?))
                """, arguments: [chapter.path, chapter.chapterNumber, chapter.id, chapter.mangaId,
                                  chapter.path, chapter.chapterNumber, chapter.chapterNumber])
        }
    }

    /// #208 (S188): call with the source's whole list (`remote`) BEFORE inserting it. A saved chapter the source no
    /// longer lists and a new chapter with the same number (`ChapterCarryOver`) are the same chapter: the saved row
    /// is renamed in place to the new id, path and name, so read state, progress, bookmark and `fetchedAt` stay on it
    /// and the insert that follows skips it (INSERT OR IGNORE). Numbers are read from the chapter NAMES
    /// (`ChapterRecognition`, no source number): Mangayomi plugins store list positions as numbers, and a stored
    /// number from an older rule set could be wrong. Returns the new ids that were moves — not news.
    nonisolated static func carryOverMovedChapters(mangaId: String, remote: [Chapter]) throws -> Set<String> {
        guard !remote.isEmpty else { return [] }
        let moves: [ChapterCarryOver.Move] = try appDatabase.write { db in
            let title = try String.fetchOne(db, sql: "SELECT title FROM manga WHERE id = ?", arguments: [mangaId]) ?? ""
            func number(_ name: String) -> Double? {
                ChapterRecognition.number(mangaTitle: title, chapterName: name, sourceNumber: nil)
            }
            let local = try Row.fetchAll(db, sql: """
                SELECT id, name, scanlator, isDownloaded FROM chapter WHERE mangaId = ?
                """, arguments: [mangaId]).map {
                ChapterCarryOver.Item(id: $0["id"], number: number($0["name"]), scanlator: $0["scanlator"],
                                      isDownloaded: $0["isDownloaded"])
            }
            let remoteItems = remote.map {
                ChapterCarryOver.Item(id: $0.id, number: number($0.name), scanlator: $0.scanlator)
            }
            let byId = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let moves = ChapterCarryOver.moves(local: local, remote: remoteItems)
            for move in moves {
                guard let fresh = byId[move.newId] else { continue }
                try db.execute(sql: """
                    UPDATE chapter SET id = ?, path = ?, name = ?, chapterNumber = COALESCE(?, chapterNumber),
                        scanlator = COALESCE(?, scanlator)
                    WHERE id = ? AND mangaId = ?
                        AND NOT EXISTS (SELECT 1 FROM chapter WHERE id = ? AND mangaId = ?)
                    """, arguments: [move.newId, fresh.path, fresh.name, fresh.chapterNumber, fresh.scanlator,
                                     move.oldId, mangaId, move.newId, mangaId])
            }
            return moves
        }
        guard !moves.isEmpty else { return [] }
        markCloudDirtyBatch(.mangaChapterState, keys: moves.map { "\(mangaId)|\($0.newId)" })
        return Set(moves.map(\.newId))
    }

    /// Inserts a manga and its chapters in a single transaction (INSERT OR IGNORE).
    /// The manga INSERT OR IGNORE ensures the FK constraint is satisfied even when
    /// the manga is not yet in the library (browsing without adding to library).
    ///
    /// Chapters this call really adds to a LIBRARY title are stamped `fetchedAt` (#176: the Updates feed only knew
    /// what a refresh found; opening the detail page first hid the news). Same baseline rule as the refresh: a title
    /// with no saved chapters yet, or whose every chapter is new (a source that moved its URLs), is not news.
    nonisolated static func insertMangaAndChapters(manga: Manga, chapters: [Chapter]) throws {
        _ = try appDatabase.write { db in
            try manga.insert(db, onConflict: .ignore)
            let savedBefore = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chapter WHERE mangaId = ?",
                                               arguments: [manga.id]) ?? 0
            var added: [String] = []
            for chapter in chapters {
                try chapter.insert(db, onConflict: .ignore)
                if db.changesCount > 0 { added.append(chapter.id) }
            }
            try refreshPaths(chapters, db: db)
            let inLibrary = try Bool.fetchOne(db, sql: "SELECT inLibrary FROM manga WHERE id = ?",
                                              arguments: [manga.id]) ?? false
            if inLibrary, savedBefore > 0, !added.isEmpty, added.count < chapters.count {
                try stampFetched(added, table: "chapter", db: db)
            }
            try CloudSyncManager.applyPendingChapterStates(chapters, db: db)
        }
    }

    /// `fetchedAt = now` for chapters that have none yet; `table` is `chapter` or `novel_chapter`.
    nonisolated static func stampFetched(_ ids: [String], table: String, at date: Date = Date(), db: Database) throws {
        guard !ids.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        try db.execute(sql: "UPDATE \(table) SET fetchedAt = ? WHERE id IN (\(placeholders)) AND fetchedAt IS NULL",
                       arguments: StatementArguments([date] as [DatabaseValueConvertible?]) + StatementArguments(ids))
    }

    // MARK: - Updates feed

    /// Stamps chapters a library refresh just found (`chapter.fetchedAt`, v23).
    nonisolated static func markFetched(ids: [String], at date: Date = Date()) throws {
        guard !ids.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        _ = try appDatabase.write { db in
            try db.execute(sql: "UPDATE chapter SET fetchedAt = ? WHERE id IN (\(placeholders)) AND fetchedAt IS NULL",
                           arguments: StatementArguments([date] as [DatabaseValueConvertible?]) + StatementArguments(ids))
        }
    }

    /// Chapters of library manga found by a refresh since `since`, newest first.
    nonisolated static func fetchRecentlyFetched(since: Date, limit: Int = 300) throws -> [(Chapter, Date)] {
        try appDatabase.read { db in
            try Row.fetchAll(db, sql: """
                SELECT chapter.* FROM chapter JOIN manga ON manga.id = chapter.mangaId
                WHERE chapter.fetchedAt >= ? AND manga.inLibrary = 1 AND \(notExcluded)
                ORDER BY chapter.fetchedAt DESC, chapter.chapterNumber DESC LIMIT ?
                """, arguments: [since, limit])
            .map { (try Chapter(row: $0), $0["fetchedAt"] as Date) }
        }
    }

    // MARK: - Progress

    /// Marks a chapter as read with isRead=true and readAt=now (direct UPDATE, no prior fetch).
    nonisolated static func markRead(id: String, mangaId: String) throws {
        _ = try appDatabase.write { db in
            try db.execute(
                sql: "UPDATE chapter SET isRead = 1, readAt = ? WHERE id = ?",
                arguments: [Date(), id]
            )
        }
        markCloudDirty(.mangaChapterState, key: "\(mangaId)|\(id)")
        try? MangaQueries.touchLastRead(mangaId: mangaId)
    }

    /// Marks a chapter as read or unread.
    nonisolated static func setRead(chapterId: String, mangaId: String, isRead: Bool) throws {
        _ = try appDatabase.write { db in
            if isRead {
                try db.execute(
                    sql: "UPDATE chapter SET isRead = 1, readAt = ? WHERE id = ?",
                    arguments: [Date(), chapterId]
                )
            } else {
                try db.execute(
                    sql: "UPDATE chapter SET isRead = 0, readAt = NULL WHERE id = ?",
                    arguments: [chapterId]
                )
            }
        }
        markCloudDirty(.mangaChapterState, key: "\(mangaId)|\(chapterId)")
        if isRead {
            try? MangaQueries.touchLastRead(mangaId: mangaId)
        }
    }

    /// Marks a specific set of chapters read/unread in ONE transaction.
    ///
    /// The per-chapter `setRead` costs 4 write transactions each (UPDATE + dirty-mark +
    /// touchLastRead + its own dirty-mark); callers with a whole list — Updates' "mark all read",
    /// a source migration — were paying that per chapter (Known Issues #141/#143).
    nonisolated static func setReadBatch(chapterIds: [String], mangaId: String, isRead: Bool) throws {
        guard !chapterIds.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: chapterIds.count).joined(separator: ",")
        _ = try appDatabase.write { db in
            try db.execute(
                sql: "UPDATE chapter SET isRead = ?, readAt = ? WHERE id IN (\(placeholders))",
                arguments: StatementArguments([isRead, isRead ? Date() : nil] as [DatabaseValueConvertible?])
                    + StatementArguments(chapterIds)
            )
        }
        markCloudDirtyBatch(.mangaChapterState, keys: chapterIds.map { "\(mangaId)|\($0)" })
        if isRead { try? MangaQueries.touchLastRead(mangaId: mangaId) }
    }

    /// A chapter's read state before a bulk change, for Undo (A13, S212).
    struct ReadState: Sendable {
        let id: String
        let isRead: Bool
        let readAt: Date?
    }

    /// Puts chapters back exactly as they were (read flag and read date), in ONE transaction — the bulk Mark read /
    /// unread Undo. Synced like any read change.
    nonisolated static func restoreReadStates(_ states: [ReadState], mangaId: String) throws {
        guard !states.isEmpty else { return }
        _ = try appDatabase.write { db in
            for s in states {
                try db.execute(sql: "UPDATE chapter SET isRead = ?, readAt = ? WHERE id = ?",
                               arguments: [s.isRead, s.readAt, s.id])
            }
        }
        markCloudDirtyBatch(.mangaChapterState, keys: states.map { "\(mangaId)|\($0.id)" })
    }

    /// Bookmarks or un-bookmarks chapters in ONE transaction (v28; the only writer of `isBookmarked`).
    nonisolated static func setBookmarked(chapterIds: [String], mangaId: String, bookmarked: Bool) throws {
        guard !chapterIds.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: chapterIds.count).joined(separator: ",")
        _ = try appDatabase.write { db in
            try db.execute(sql: "UPDATE chapter SET isBookmarked = ? WHERE id IN (\(placeholders))",
                           arguments: StatementArguments([bookmarked]) + StatementArguments(chapterIds))
        }
        markCloudDirtyBatch(.mangaChapterState, keys: chapterIds.map { "\(mangaId)|\($0)" })
    }

    /// One chapter's resume/progress state, for `updateProgressBatch`.
    struct ProgressUpdate: Sendable {
        let id: String
        let progress: Double
        let readingSeconds: Int
        let lastPageRead: Int
    }

    /// Applies many chapters' progress in ONE transaction (see `setReadBatch` for why).
    nonisolated static func updateProgressBatch(_ updates: [ProgressUpdate], mangaId: String) throws {
        guard !updates.isEmpty else { return }
        _ = try appDatabase.write { db in
            for u in updates {
                try db.execute(
                    sql: "UPDATE chapter SET progress = ?, readingSeconds = ?, lastPageRead = ? WHERE id = ?",
                    arguments: [u.progress, u.readingSeconds, u.lastPageRead, u.id]
                )
            }
        }
        markCloudDirtyBatch(.mangaChapterState, keys: updates.map { "\(mangaId)|\($0.id)" })
        try? MangaQueries.touchLastRead(mangaId: mangaId)
    }

    /// Marks all chapters for a manga as read with isRead=true and readAt=now.
    nonisolated static func markAllRead(mangaId: String) throws {
        let chapterIds: [String] = try appDatabase.write { db in
            try db.execute(
                sql: "UPDATE chapter SET isRead = 1, readAt = ? WHERE mangaId = ?",
                arguments: [Date(), mangaId]
            )
            return try String.fetchAll(db, sql: "SELECT id FROM chapter WHERE mangaId = ?", arguments: [mangaId])
        }
        markCloudDirtyBatch(.mangaChapterState, keys: chapterIds.map { "\(mangaId)|\($0)" })
        try? MangaQueries.touchLastRead(mangaId: mangaId)
    }

    /// Saves the reading position and ADDS the seconds read since the last save — to the chapter and to the manga's
    /// total (S190). It used to SET `readingSeconds` to the current session, so reopening a chapter erased its time,
    /// and the manga total only ever got the last chapter of a session (S189 audit #10).
    nonisolated static func updateProgress(id: String, progress: Double, addingSeconds: Int, lastPageRead: Int = 0) throws {
        var mangaId: String?
        let seconds = max(0, addingSeconds)
        _ = try appDatabase.write { db in
            try db.execute(
                sql: "UPDATE chapter SET progress = ?, readingSeconds = readingSeconds + ?, lastPageRead = ? WHERE id = ?",
                arguments: [progress, seconds, lastPageRead, id]
            )
            mangaId = try String.fetchOne(db, sql: "SELECT mangaId FROM chapter WHERE id = ?", arguments: [id])
            if seconds > 0, let mangaId {
                try db.execute(sql: "UPDATE manga SET readingSeconds = readingSeconds + ? WHERE id = ?",
                               arguments: [seconds, mangaId])
            }
        }
        if let mangaId {
            markCloudDirty(.mangaChapterState, key: "\(mangaId)|\(id)")
            if seconds > 0 { markCloudDirty(.manga, key: mangaId) }
            // This is the only write on the ordinary "closed the reader partway through" path — the
            // ≥80% markChapterRead() path never runs for it. Without this touch, a manga genuinely
            // being read but never finished keeps lastReadAt NULL and never appears in History or
            // the Continue shelf at all (Known Issue #114).
            try? MangaQueries.touchLastRead(mangaId: mangaId)
        }
    }

    /// Accumulates reading seconds into the chapter's readingSeconds total.
    nonisolated static func addReadingTime(id: String, seconds: Int) throws {
        guard seconds > 0 else { return }
        var mangaId: String?
        _ = try appDatabase.write { db in
            try Chapter
                .filter(Column("id") == id)
                .updateAll(db, Column("readingSeconds") += seconds)
            mangaId = try String.fetchOne(db, sql: "SELECT mangaId FROM chapter WHERE id = ?", arguments: [id])
        }
        if let mangaId {
            markCloudDirty(.mangaChapterState, key: "\(mangaId)|\(id)")
        }
    }

    // MARK: - Delete

    /// Deletes the chapter with the given id (no-op if not found).
    nonisolated static func delete(id: String) throws {
        _ = try appDatabase.write { db in
            _ = try Chapter.deleteOne(db, key: id)
        }
    }

    /// Deletes all chapters for a manga.
    nonisolated static func deleteAll(mangaId: String) throws {
        _ = try appDatabase.write { db in
            try Chapter
                .filter(Column("mangaId") == mangaId)
                .deleteAll(db)
        }
    }
}
