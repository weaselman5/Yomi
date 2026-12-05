import Foundation

enum MangaStatus: String, Codable {
    case unknown    = "unknown"
    case ongoing    = "ongoing"
    case completed  = "completed"
    case hiatus     = "hiatus"
    case cancelled  = "cancelled"
}

enum ReadingStatus: String, Codable, CaseIterable, Identifiable {
    case none       = "none"
    case planToRead = "planToRead"
    case reading    = "reading"
    case onHold     = "onHold"
    case completed  = "completed"
    case dropped    = "dropped"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none:       return String(localized: "Not set")
        case .planToRead: return String(localized: "Plan to read")
        case .reading:    return String(localized: "Reading")
        case .onHold:     return String(localized: "On hold")
        case .completed:  return String(localized: "Completed")
        case .dropped:    return String(localized: "Dropped")
        }
    }

    var systemImage: String {
        switch self {
        case .none:       return "circle.dotted"
        case .planToRead: return "bookmark"
        case .reading:    return "book" // "book.open" isn't an SF Symbol (#219)
        case .onHold:     return "pause.circle"
        case .completed:  return "checkmark.circle"
        case .dropped:    return "xmark.circle"
        }
    }
}

struct Manga: Identifiable, Codable {
    let id: String
    var path: String
    let sourceId: String
    var title: String
    var coverURL: URL?
    var summary: String?
    var author: String?
    var artist: String?
    var status: MangaStatus
    var genres: [String]
    var inLibrary: Bool
    var isLocal: Bool
    var lastReadAt: Date?
    var lastUpdatedAt: Date?
    var readingSeconds: Int
    var readingStatus: ReadingStatus = .none
    /// Relative path under Documents (e.g. "Covers/<id>.jpg"). Absolute paths are legacy.
    var customCoverPath: String? = nil
    var notes: String? = nil
    /// The name trackers search for, when it differs from `title` — set by Migrate (S149) so a title keeps syncing
    /// after moving to a source that names it differently.
    var trackingTitle: String? = nil

    /// Returns the absolute filesystem path for the custom cover, handling both
    /// legacy absolute paths (stored before S78 fix) and new relative paths.
    nonisolated var resolvedCustomCoverPath: String? {
        guard let stored = customCoverPath else { return nil }
        if stored.hasPrefix("/") { return stored }
        return FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(stored).path
    }
}
