import Foundation

/// Represents a chapter of a work
struct Chapter: Identifiable, Codable, Hashable {
    /// Local unique identifier
    var id: String
    /// ID of the manga this chapter belongs to
    let mangaId: String
    /// Relative path within the source (used to fetch pages)
    let path: String
    /// Chapter name or title (e.g. "Chapter 1" or "Prologue")
    var name: String
    /// Chapter number; may be nil if the source doesn't provide one
    var chapterNumber: Double?
    /// Whether the user has already read this chapter
    var isRead: Bool
    /// Whether the chapter is downloaded for offline reading
    var isDownloaded: Bool
    /// Date and time the chapter's download completed (nil if not downloaded)
    var downloadedAt: Date?
    /// Date and time the user finished or marked the chapter as read
    var readAt: Date?
    /// Reading progress between 0.0 (unread) and 1.0 (completed)
    var progress: Double
    /// Total recorded reading time in seconds for this chapter
    var readingSeconds: Int
    /// Last page read (0 = not started); restored when the chapter is opened
    var lastPageRead: Int
    /// Scanlation group that published this chapter (optional, provided by the plugin)
    var scanlator: String? = nil
    /// Bookmarked by the user (v28). Read from the row, never written by a whole-row save — `setBookmarked` only.
    var isBookmarked: Bool = false

    nonisolated static func pluginID(mangaId: String, rawID: String) -> String {
        pluginPrefix(mangaId) + rawID
    }

    nonisolated static func pluginIDAlias(mangaId: String, id: String) -> String {
        let prefix = pluginPrefix(mangaId)
        return id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : prefix + id
    }

    nonisolated private static func pluginPrefix(_ mangaId: String) -> String {
        "plugin-chapter:\(Data(mangaId.utf8).base64EncodedString()):"
    }
}
