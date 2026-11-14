import Foundation

// MARK: - NovelMigrationPlan
//
// S215: which chapters of a novel's new source take the reading state of the old one. Same rule as manga
// (`MigrationService.readStatePlan`, Mihon's): every new chapter numbered at or below the highest read old chapter is
// read, a chapter with the same number takes its time, bookmark and place in the chapter. Novel plugins often give no
// chapter numbers, so the caller passes numbers recognized from the names (`ChapterRecognition.numbers`). When either
// list still has no numbers, chapters are matched by position instead (both lists in reading order): the new list is
// read up to the same position as the old one.
//
// Foundation only — `scripts/novel-migration-tests` compiles it on macOS.

enum NovelMigrationPlan {

    nonisolated struct Old: Sendable {
        var number: Double?
        var isRead: Bool
        var readAt: Date?
        var readingSeconds: Int = 0
        var scrollPercent: Double? = nil
        var isBookmarked: Bool = false
    }

    nonisolated struct New: Sendable {
        let id: String
        var number: Double?
    }

    nonisolated struct Update: Sendable, Equatable {
        let id: String
        let isRead: Bool
        let readAt: Date?
        let readingSeconds: Int
        /// Where the reader was inside the chapter; only carried for a chapter that isn't finished.
        let scrollPercent: Double?
        let isBookmarked: Bool
    }

    /// `old` and `new` in reading order (first chapter first).
    nonisolated static func updates(old: [Old], new: [New]) -> [Update] {
        let readOld = old.filter(\.isRead)
        let numbered = readOld.contains { $0.number != nil } && new.contains { $0.number != nil }
        return numbered ? byNumber(old: old, new: new) : byPosition(old: old, new: new)
    }

    // MARK: Numbers

    /// The numbers chapters are matched by. Novel plugins often number chapters by position (NovelBin: "Chapter 0" is
    /// chapterNumber 1), so the number in the NAME wins; the plugin's numbers are used only when no name has one.
    /// The two are never mixed in one list — they can be on different scales.
    nonisolated static func numbers(title: String, names: [String], pluginNumbers: [Double?]) -> [Double?] {
        let fromNames = ChapterRecognition.numbers(mangaTitle: title, names: names,
                                                   sourceNumbers: names.map { _ in nil })
        return fromNames.contains { $0 != nil } ? fromNames : pluginNumbers
    }

    // MARK: By number

    nonisolated private static func byNumber(old: [Old], new: [New]) -> [Update] {
        let maxRead = old.filter(\.isRead).compactMap(\.number).max()
        var oldByNumber: [Double: Old] = [:]
        for ch in old {
            guard let n = ch.number else { continue }
            // A number listed twice: keep the read copy.
            if let seen = oldByNumber[n], seen.isRead || !ch.isRead { continue }
            oldByNumber[n] = ch
        }
        let readDates = old.filter(\.isRead).compactMap { ch in ch.number.map { ($0, ch.readAt) } }
            .sorted { $0.0 < $1.0 }

        var updates: [Update] = []
        for ch in new {
            guard let n = ch.number else { continue }
            let match = oldByNumber[n]
            let read = (maxRead.map { n <= $0 } ?? false) || match?.isRead == true
            if let update = update(id: ch.id, read: read, match: match,
                                   fallbackReadAt: readDates.last(where: { $0.0 <= n })?.1 ?? readDates.first?.1) {
                updates.append(update)
            }
        }
        return updates
    }

    // MARK: By position

    nonisolated private static func byPosition(old: [Old], new: [New]) -> [Update] {
        guard let lastRead = old.lastIndex(where: \.isRead) else {
            // Nothing read: only a chapter in progress or bookmarked can carry over, at the same position.
            return new.indices.compactMap { i in
                i < old.count ? update(id: new[i].id, read: false, match: old[i], fallbackReadAt: nil) : nil
            }
        }
        let lastReadAt = old[...lastRead].compactMap(\.readAt).max()
        return new.indices.compactMap { i in
            let match = i < old.count ? old[i] : nil
            return update(id: new[i].id, read: i <= lastRead || match?.isRead == true, match: match,
                          fallbackReadAt: lastReadAt)
        }
    }

    // MARK: One chapter

    nonisolated private static func update(id: String, read: Bool, match: Old?, fallbackReadAt: Date?) -> Update? {
        let inProgress = !read && (match?.scrollPercent ?? 0) > 0
        let bookmarked = match?.isBookmarked == true
        guard read || inProgress || bookmarked || (match?.readingSeconds ?? 0) > 0 else { return nil }
        return Update(
            id: id,
            isRead: read,
            readAt: read ? (match?.isRead == true ? match?.readAt : nil) ?? fallbackReadAt : nil,
            readingSeconds: match?.readingSeconds ?? 0,
            scrollPercent: inProgress ? match?.scrollPercent : nil,
            isBookmarked: bookmarked
        )
    }
}
