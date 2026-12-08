import Foundation
import GRDB

// MARK: - MigrationService
//
// Tachimanga/Mihon parity: move a library manga from one source to another, preserving reading
// progress/categories/status. S148 (PacoDealer's picks): the old entry leaves the Library but stays in the database
// (nothing is deleted unless "Remove downloads" is on — S149); every chapter up to the highest one read becomes read (Mihon's
// `MigrateMangaUseCase` rule — sources number a little differently, e.g. 107 vs 107.5); real read dates move with
// the title, so History and the "Last Read" sort don't jump to today; one transaction per title.

enum MigrationService {

    nonisolated struct Result: Sendable {
        /// Chapters marked read on the new source.
        let readChapters: Int
        let oldReadChapters: Int
        let newChapterCount: Int
    }

    /// What moves with a title — Tachimanga's "Select data to include" (S149): Mihon's `MigrationFlag` + Copy.
    nonisolated struct Options: Sendable, Equatable {
        var chapters = true
        var categories = true
        var customCover = true
        var notes = true
        /// Trackers find a title by name: keep searching under the old name when the new source names it differently.
        var tracking = true
        /// Delete the old entry's downloaded chapters (off by default — PacoDealer, S148: nothing deleted unless asked).
        var removeDownloads = false
        /// Copy instead of Migrate: the old entry stays in the Library too.
        var keepOld = false
    }

    enum MigrationError: LocalizedError {
        case noChaptersFromNewSource
        case invalidDestination
        case verificationFailed

        var errorDescription: String? {
            switch self {
            case .verificationFailed:
                return "Migration verification failed. Changes were rolled back."
            case .invalidDestination:
                return String(localized: "The selected result and returned chapters have different source identities.")
            case .noChaptersFromNewSource:
                return String(localized: "The new source returned no chapters. Nothing was changed — your original entry is untouched. The source may be temporarily blocked or unreachable.")
            }
        }
    }

    /// Runs entirely off MainActor — safe to call from Task.detached.
    ///
    /// `newChapters` is the new source's chapter list, fetched by the caller FIRST (a JS plugin via its bridge,
    /// a Keiyoushi source via `KeiyoushiBridge` — S147). A plugin swallows its own JS exceptions and returns []
    /// on failure, indistinguishable from "this title genuinely has no chapters" — either way there is nothing to
    /// migrate to, so bail before touching the library.
    nonisolated static func migrate(
        from oldManga: Manga,
        to newManga: Manga,
        newChapters: [Chapter],
        options: Options = Options()
    ) throws -> Result {
        guard !newChapters.isEmpty else { throw MigrationError.noChaptersFromNewSource }
        guard oldManga.id != newManga.id, newChapters.allSatisfy({ chapter in
            guard chapter.mangaId == newManga.id else { return false }
            if KeiyoushiMapping.isKeiyoushiSourceId(newManga.sourceId) {
                return KeiyoushiMapping.chapterRef(from: chapter.path)?.sourceId
                    == KeiyoushiMapping.mihonSourceId(newManga.sourceId)
            }
            return KeiyoushiMapping.chapterRef(from: chapter.path) == nil
        }) else { throw MigrationError.invalidDestination }
        let coverPath = options.customCover ? copyCustomCover(from: oldManga, to: newManga.id) : nil

        var categoryKeys: [String] = []
        var chapterKeys: [String] = []
        let result: Result = try appDatabase.write { db in
            // The target may already be saved (in the Library, or browsed before) — merge into it, never replace.
            let existing = try Manga.fetchOne(db, key: newManga.id)
            var target = existing ?? newManga
            guard target.sourceId == newManga.sourceId else { throw MigrationError.invalidDestination }
            target.path = newManga.path
            if let freshCover = newManga.coverURL { target.coverURL = freshCover }
            target.inLibrary = true
            if target.readingStatus == .none { target.readingStatus = oldManga.readingStatus }
            if options.notes, let notes = oldManga.notes, !notes.isEmpty {
                let current = target.notes ?? ""
                target.notes = current.isEmpty ? notes : current.contains(notes) ? current : "\(current)\n\n\(notes)"
            }
            if target.customCoverPath == nil, let coverPath { target.customCoverPath = coverPath }
            if options.tracking, target.trackingTitle == nil {
                let name = oldManga.trackingTitle ?? oldManga.title
                if name != target.title { target.trackingTitle = name }
            }
            target.lastReadAt = [target.lastReadAt, oldManga.lastReadAt].compactMap { $0 }.max()
            // max, not sum: migrating the same pair twice must not double the time.
            target.readingSeconds = max(target.readingSeconds, oldManga.readingSeconds)
            let originalAdded = try Double.fetchOne(db, sql: "SELECT MIN(libraryAddedAt) FROM manga WHERE id IN (?, ?) AND inLibrary = 1", arguments: [oldManga.id, newManga.id])
            try target.save(db)
            if !options.keepOld {
                if let originalAdded {
                    try db.execute(sql: "UPDATE manga SET libraryAddedAt = ? WHERE id = ?", arguments: [originalAdded, newManga.id])
                }
                if try Bool.fetchOne(db, sql: "SELECT panelPunkFavorite FROM manga WHERE id = ?", arguments: [oldManga.id]) == true {
                    try db.execute(sql: "UPDATE manga SET panelPunkFavorite = 1 WHERE id = ?", arguments: [newManga.id])
                    try db.execute(sql: "UPDATE manga SET panelPunkFavorite = 0 WHERE id = ?", arguments: [oldManga.id])
                }
            }

            for chapter in newChapters { try chapter.insert(db, onConflict: .ignore) }
            try ChapterQueries.refreshPaths(newChapters, db: db)
            try CloudSyncManager.applyPendingChapterStates(newChapters, db: db)

            if options.categories {
                let ids = try String.fetchAll(db, sql: "SELECT categoryId FROM manga_category WHERE mangaId = ?",
                                              arguments: [oldManga.id])
                for id in ids {
                    try db.execute(sql: "INSERT OR IGNORE INTO manga_category (mangaId, categoryId) VALUES (?, ?)",
                                   arguments: [newManga.id, id])
                    categoryKeys.append("\(newManga.id)|\(id)")
                }
            }

            let oldChapters = try Chapter.filter(Column("mangaId") == oldManga.id).fetchAll(db)
            let readOld = oldChapters.filter(\.isRead)
            var marked = 0
            if options.chapters {
                let currentIds = Set(newChapters.map(\.id))
                let fresh = try Chapter.filter(Column("mangaId") == newManga.id).fetchAll(db)
                    .filter { currentIds.contains($0.id) }
                let plan = readStatePlan(old: oldChapters, new: fresh)
                for update in plan {
                    try db.execute(
                        sql: """
                            UPDATE chapter SET isRead = ?, readAt = COALESCE(readAt, ?), progress = MAX(progress, ?),
                                readingSeconds = MAX(readingSeconds, ?), lastPageRead = MAX(lastPageRead, ?)
                            WHERE id = ?
                            """,
                        arguments: [update.isRead, update.readAt, update.progress, update.readingSeconds,
                                    update.lastPageRead, update.id])
                    chapterKeys.append("\(newManga.id)|\(update.id)")
                    if update.isRead { marked += 1 }
                }
            }

            // Migrate: the old entry stays (chapters, read flags, category links) — it only leaves the Library, and
            // its last-read date moved to the new title, so History doesn't show the title twice. Copy: untouched.
            if !options.keepOld {
                try db.execute(sql: "UPDATE manga SET inLibrary = 0, lastReadAt = NULL WHERE id = ?",
                               arguments: [oldManga.id])
            }

            guard let verified = try Manga.fetchOne(db, key: newManga.id),
                  verified.inLibrary, verified.sourceId == newManga.sourceId, verified.path == newManga.path,
                  let original = try Manga.fetchOne(db, key: oldManga.id),
                  options.keepOld || !original.inLibrary else { throw MigrationError.verificationFailed }
            let savedChapters = try Chapter.filter(Column("mangaId") == newManga.id).fetchAll(db)
            guard Set(newChapters.map(\.id)).isSubset(of: Set(savedChapters.map(\.id))) else { throw MigrationError.verificationFailed }
            return Result(readChapters: marked, oldReadChapters: readOld.count,
                          newChapterCount: Set(newChapters.map(\.id)).count)
        }

        if options.removeDownloads {
            let downloaded = (try? DownloadQueries.fetchDownloaded(mangaId: oldManga.id)) ?? []
            Task { @MainActor in for chapter in downloaded { DownloadManager.shared.deleteDownload(chapter: chapter) } }
        }

        markCloudDirty(.manga, key: newManga.id)
        markCloudDirty(.manga, key: oldManga.id)
        markCloudDirtyBatch(.mangaCategoryLink, keys: categoryKeys)
        markCloudDirtyBatch(.mangaChapterState, keys: chapterKeys)
        return result
    }

    // MARK: - Read state

    nonisolated struct ChapterUpdate: Sendable {
        let id: String
        let isRead: Bool
        let readAt: Date?
        let progress: Double
        let readingSeconds: Int
        let lastPageRead: Int
    }

    /// Mihon's rule: every new chapter numbered at or below the highest read old chapter is read. A new chapter
    /// with the same number as an old one also takes its progress/time/page. The read date is the matching old
    /// chapter's, else the closest read old chapter below it — never "now".
    nonisolated static func readStatePlan(old: [Chapter], new: [Chapter]) -> [ChapterUpdate] {
        let maxRead = old.filter(\.isRead).compactMap(\.chapterNumber).max()
        var oldByNumber: [Double: Chapter] = [:]
        for ch in old {
            guard let n = ch.chapterNumber else { continue }
            // Prefer the read copy when a source lists a number twice (two scanlators).
            if let seen = oldByNumber[n], seen.isRead || !ch.isRead { continue }
            oldByNumber[n] = ch
        }
        let readDates = old.filter(\.isRead).compactMap { ch in ch.chapterNumber.map { ($0, ch.readAt) } }
            .sorted { $0.0 < $1.0 }

        var updates: [ChapterUpdate] = []
        for ch in new {
            guard let n = ch.chapterNumber else { continue }
            let match = oldByNumber[n]
            let read = (maxRead.map { n <= $0 } ?? false) || match?.isRead == true
            let hasProgress = (match?.progress ?? 0) > 0 || (match?.lastPageRead ?? 0) > 0
            guard read || hasProgress else { continue }
            let readAt = read ? (match?.readAt ?? readDates.last(where: { $0.0 <= n })?.1 ?? readDates.first?.1) : nil
            updates.append(ChapterUpdate(
                id: ch.id,
                isRead: read || ch.isRead,
                readAt: readAt,
                progress: match?.progress ?? (read ? 1 : 0),
                readingSeconds: match?.readingSeconds ?? 0,
                lastPageRead: match?.lastPageRead ?? 0
            ))
        }
        return updates
    }

    // MARK: - Cover

    /// Copies the old title's custom cover file for the new one (the old entry keeps its own).
    nonisolated private static func copyCustomCover(from old: Manga, to newId: String) -> String? {
        guard let source = old.resolvedCustomCoverPath, FileManager.default.fileExists(atPath: source) else {
            return nil
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let relative = "Covers/\(newId).jpg"
        let destination = docs.appendingPathComponent(relative)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            guard (try? FileManager.default.copyItem(atPath: source, toPath: destination.path)) != nil else {
                return nil
            }
        }
        return relative
    }
}
