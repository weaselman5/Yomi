import Foundation
import GRDB

/// CRUD operations for the manga table
enum MangaQueries {

    // MARK: - Read

    /// Returns all manga stored in the database
    nonisolated static func fetchAll() throws -> [Manga] {
        try appDatabase.read { db in
            try Manga.fetchAll(db)
        }
    }

    /// Returns the manga with the given id, or nil if not found
    nonisolated static func fetchOne(id: String) throws -> Manga? {
        try appDatabase.read { db in
            try Manga.fetchOne(db, key: id)
        }
    }

    /// Returns only manga the user has added to their library
    nonisolated static func fetchLibrary() throws -> [Manga] {
        try appDatabase.read { db in
            try Manga
                .filter(Column("inLibrary") == true)
                .fetchAll(db)
        }
    }

    nonisolated static func fetchLibraryAddedDates() throws -> [String: Double] {
        try appDatabase.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT id, libraryAddedAt FROM manga WHERE inLibrary = 1 AND libraryAddedAt IS NOT NULL")
            var dates: [String: Double] = [:]
            for row in rows {
                let id: String = row["id"]
                dates[id] = row["libraryAddedAt"] as Double
            }
            return dates
        }
    }

    /// Returns manga with lastReadAt != nil, ordered by read date descending
    nonisolated static func fetchHistory() throws -> [Manga] {
        try appDatabase.read { db in
            try Manga
                .filter(Column("lastReadAt") != nil)
                .order(Column("lastReadAt").desc)
                .fetchAll(db)
        }
    }

    /// Returns recently read manga, ordered by read date descending, up to limit
    nonisolated static func fetchRecentlyRead(limit: Int = 50) throws -> [Manga] {
        try appDatabase.read { db in
            try Manga
                .filter(Column("lastReadAt") != nil)
                .order(Column("lastReadAt").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    /// Returns library manga ordered by lastUpdatedAt DESC, excluding rows with nil lastUpdatedAt
    nonisolated static func fetchLibraryByLastUpdated() throws -> [Manga] {
        try appDatabase.read { db in
            try Manga
                .filter(Column("inLibrary") == true)
                .filter(Column("lastUpdatedAt") != nil)
                .order(Column("lastUpdatedAt").desc)
                .fetchAll(db)
        }
    }

    /// Library titles that may be the same work as `manga` (E15, Mihon's `getDuplicateLibraryManga`): the saved title
    /// contains the new one, ignoring case. Mihon also matches a shared tracker entry; Yomi keeps no tracker ids.
    /// Each with its chapter count, hidden groups left out.
    nonisolated static func possibleDuplicates(of manga: Manga) throws -> [(manga: Manga, chapterCount: Int)] {
        let title = manga.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return [] }
        return try appDatabase.read { db in
            try Row.fetchAll(db, sql: """
                SELECT manga.*, (SELECT COUNT(*) FROM chapter WHERE chapter.mangaId = manga.id
                                 AND \(ChapterQueries.notExcluded)) AS chapterCount
                FROM manga
                WHERE inLibrary = 1 AND id != ? AND instr(lower(title), lower(?)) > 0
                ORDER BY title
                """, arguments: [manga.id, title])
            .map { (try Manga(row: $0), $0["chapterCount"] as Int) }
        }
    }

    nonisolated static func favorite(id: String) throws -> Bool? {
        try appDatabase.read { db in
            try Bool.fetchOne(db, sql: "SELECT panelPunkFavorite FROM manga WHERE id = ?", arguments: [id])
        }
    }

    nonisolated static func favorites(in db: Database) throws -> [Manga] {
        try Manga.filter(Column("panelPunkFavorite") == true).order(Column("title").asc).fetchAll(db)
    }

    @discardableResult
    nonisolated static func toggleFavorite(_ manga: Manga) throws -> Bool {
        let favorite = try appDatabase.write { db in
            try manga.insert(db, onConflict: .ignore)
            let previous = try Bool.fetchOne(db, sql: "SELECT panelPunkFavorite FROM manga WHERE id = ?",
                                             arguments: [manga.id]) ?? false
            try db.execute(sql: "UPDATE manga SET panelPunkFavorite = ? WHERE id = ?",
                           arguments: [!previous, manga.id])
            return !previous
        }
        markCloudDirty(.manga, key: manga.id)
        return favorite
    }

    // MARK: - Write

    /// Toggles inLibrary, sets lastUpdatedAt to now and returns the row as saved. Writes only those two columns:
    /// saving the caller's whole snapshot put back reading time / last-read date written by the reader since the
    /// snapshot was taken (S189 audit). A title only browsed so far is inserted.
    @discardableResult
    nonisolated static func toggleLibrary(manga: Manga) throws -> Manga {
        var updated = manga
        updated.inLibrary = !manga.inLibrary
        updated.lastUpdatedAt = Date()
        let saved = try appDatabase.write { db -> Manga in
            try updated.insert(db, onConflict: .ignore)
            try db.execute(sql: "UPDATE manga SET inLibrary = ?, lastUpdatedAt = ? WHERE id = ?",
                           arguments: [updated.inLibrary, updated.lastUpdatedAt, updated.id])
            return try Manga.fetchOne(db, key: updated.id) ?? updated
        }
        markCloudDirty(.manga, key: updated.id)
        return saved
    }

    /// Sets only `inLibrary` on a saved title (bulk Remove).
    nonisolated static func setInLibrary(id: String, _ inLibrary: Bool) throws {
        _ = try appDatabase.write { db in
            try db.execute(sql: "UPDATE manga SET inLibrary = ? WHERE id = ?", arguments: [inLibrary, id])
        }
        markCloudDirty(.manga, key: id)
    }

    /// Atomic, local-only library cleanup. Recheck the kept copy in the transaction
    /// so a stale preview cannot remove every copy of a title.
    nonisolated static func removeDuplicateCopies(_ groups: [(keep: String, remove: [String])]) throws -> Int {
        let changed = try appDatabase.write { db -> [String] in
            var removed = Set<String>()
            let kept = Set(groups.map(\.keep))
            for group in groups {
                guard let keeper = try Manga.fetchOne(db, key: group.keep), keeper.inLibrary else { continue }
                for id in group.remove where !kept.contains(id) && !removed.contains(id) {
                    guard let duplicate = try Manga.fetchOne(db, key: id), duplicate.inLibrary,
                          duplicate.sourceId != keeper.sourceId else { continue }
                    try db.execute(sql: "UPDATE manga SET inLibrary = 0 WHERE id = ?", arguments: [id])
                    removed.insert(id)
                }
            }
            return Array(removed)
        }
        for id in changed { markCloudDirty(.manga, key: id) }
        return changed.count
    }

    /// Updates all fields of an existing manga by id
    nonisolated static func update(_ manga: Manga) throws {
        _ = try appDatabase.write { db in
            try manga.update(db)
        }
        markCloudDirty(.manga, key: manga.id)
    }

    /// Refreshes only what a *source* knows about a manga — title, cover, summary, author, artist, genres,
    /// status — on the saved row, inside one transaction. Never touches user state (library membership,
    /// lastReadAt, reading status, notes, custom cover, reading time). A full-row `update(_:)` of a manga opened
    /// from Browse wrote that model's defaults over all of it (S124: Keiyoushi/Suwayomi titles vanished from
    /// History). No-op if the row doesn't exist yet.
    nonisolated static func updateSourceMetadata(_ source: Manga) throws {
        let changed: Bool = try appDatabase.write { db in
            guard var row = try Manga.fetchOne(db, key: source.id), row.sourceId == source.sourceId else { return false }
            row.path = source.path
            row.title = source.title
            if let cover = source.coverURL { row.coverURL = cover }
            if let summary = source.summary, !summary.isEmpty { row.summary = summary }
            if let author = source.author, !author.isEmpty { row.author = author }
            if let artist = source.artist, !artist.isEmpty { row.artist = artist }
            if !source.genres.isEmpty { row.genres = source.genres }
            if source.status != .unknown { row.status = source.status }
            try row.update(db)
            return true
        }
        if changed { markCloudDirty(.manga, key: source.id) }
    }

    /// Cover repair updates only artwork, never source identity or reading state.
    nonisolated static func repairCover(id: String, expected: URL?, replacement: URL) throws -> Bool {
        let changed = try appDatabase.write { db in
            guard var row = try Manga.fetchOne(db, key: id), row.inLibrary,
                  row.customCoverPath == nil, row.coverURL == expected else { return false }
            row.coverURL = replacement
            try row.update(db)
            return true
        }
        if changed { markCloudDirty(.manga, key: id) }
        return changed
    }

    /// Adds reading time atomically. The reader used to fetch the row, add, and write the whole row back on a
    /// detached task racing the progress save's `touchLastRead` — whichever wrote last won, and lastReadAt could
    /// be restored to NULL (S124).
    nonisolated static func addReadingSeconds(mangaId: String, seconds: Int) throws {
        guard seconds > 0 else { return }
        _ = try appDatabase.write { db in
            try db.execute(sql: "UPDATE manga SET readingSeconds = readingSeconds + ? WHERE id = ?",
                           arguments: [seconds, mangaId])
        }
        markCloudDirty(.manga, key: mangaId)
    }

    /// Sets only the custom cover path (relative to Documents), leaving the rest of the row alone.
    nonisolated static func updateCustomCover(mangaId: String, path: String?) throws {
        _ = try appDatabase.write { db in
            try db.execute(sql: "UPDATE manga SET customCoverPath = ? WHERE id = ?", arguments: [path, mangaId])
        }
        markCloudDirty(.manga, key: mangaId)
    }

    /// Inserts or updates a manga (save = INSERT OR REPLACE)
    nonisolated static func upsert(_ manga: Manga) throws {
        _ = try appDatabase.write { db in
            try manga.save(db)
        }
        markCloudDirty(.manga, key: manga.id)
    }

    /// Sets lastReadAt to now for the given manga
    nonisolated static func touchLastRead(mangaId: String) throws {
        _ = try appDatabase.write { db in
            try Manga
                .filter(Column("id") == mangaId)
                .updateAll(db, [Column("lastReadAt").set(to: Date())])
        }
        markCloudDirty(.manga, key: mangaId)
    }

    /// Clears lastReadAt for the given manga (removes it from history)
    nonisolated static func clearLastRead(mangaId: String) throws {
        _ = try appDatabase.write { db in
            try db.execute(
                sql: "UPDATE manga SET lastReadAt = NULL WHERE id = ?",
                arguments: [mangaId]
            )
        }
        markCloudDirty(.manga, key: mangaId)
    }

    /// Sets lastUpdatedAt to now for the given manga
    /// The reading mode saved for this manga in the reader (v34), nil = follow Settings.
    nonisolated static func readerMode(mangaId: String) throws -> String? {
        try appDatabase.read { db in
            try String.fetchOne(db, sql: "SELECT readerMode FROM manga WHERE id = ?", arguments: [mangaId])
        }
    }

    /// Saves the mode picked in the reader and marks the manga for sync. A title without a row (opened from
    /// Browse and never saved) has nothing to update — it follows Settings next time.
    nonisolated static func setReaderMode(_ mode: String?, mangaId: String) throws {
        let changed = try appDatabase.write { db -> Bool in
            try db.execute(sql: "UPDATE manga SET readerMode = ? WHERE id = ? AND readerMode IS NOT ?",
                           arguments: [mode, mangaId, mode])
            return db.changesCount > 0
        }
        if changed { markCloudDirty(.manga, key: mangaId) }
    }

    nonisolated static func touchLastUpdated(mangaId: String) throws {
        _ = try appDatabase.write { db in
            try Manga
                .filter(Column("id") == mangaId)
                .updateAll(db, [Column("lastUpdatedAt").set(to: Date())])
        }
        markCloudDirty(.manga, key: mangaId)
    }

    /// Updates the user-defined reading status for a manga
    nonisolated static func updateReadingStatus(mangaId: String, status: ReadingStatus) throws {
        _ = try appDatabase.write { db in
            try Manga
                .filter(Column("id") == mangaId)
                .updateAll(db, [Column("readingStatus").set(to: status.rawValue)])
        }
        markCloudDirty(.manga, key: mangaId)
    }

    /// Saves the user's personal notes for a manga
    nonisolated static func updateNotes(mangaId: String, notes: String?) throws {
        _ = try appDatabase.write { db in
            try Manga
                .filter(Column("id") == mangaId)
                .updateAll(db, [Column("notes").set(to: notes)])
        }
        markCloudDirty(.manga, key: mangaId)
    }

    // MARK: - Delete

    /// Deletes the manga with the given id (no-op if not found)
    nonisolated static func delete(id: String) throws {
        _ = try appDatabase.write { db in
            _ = try Manga.deleteOne(db, key: id)
        }
    }
}
