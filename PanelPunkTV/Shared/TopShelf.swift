import Foundation
import CryptoKit

enum ShelfLayout: String, CaseIterable, Codable {
    case posters = "Posters"
    case landscape = "Landscape"
    case fullScreen = "Full Screen"
}

enum ShelfSection: String, Codable, CaseIterable {
    case resume = "Resume"
    case releases = "New Releases"
}

// Only pass opaque references to the extension. Library paths, source accounts
// and release records stay inside the app, even for a cold launch from Home.
struct ShelfCard: Codable, Equatable {
    let section: ShelfSection
    let id: String
    let title: String
    let detail: String
    let progress: Double
    let artwork: String

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func token(_ section: ShelfSection, scope: String, key: String) -> String {
        digest([section.rawValue, scope, key].joined(separator: "\u{0}"))
    }

    init(_ section: ShelfSection, scope: String, key: String, title: String,
         detail: String, progress: Double = 0, imageKey: String) {
        self.section = section
        id = Self.token(section, scope: scope, key: key)
        self.title = title
        self.detail = detail
        self.progress = progress.isFinite ? min(1, max(0, progress)) : 0
        artwork = Self.digest(id + imageKey)
    }

    var link: URL { URL(string: "panelpunktv://shelf/" + id)! }
}

struct ShelfSnapshot: Codable, Equatable {
    static let counts = 0...10
    let layout: ShelfLayout
    let cards: [ShelfCard]

    init(layout: ShelfLayout, resume: [ShelfCard], releases: [ShelfCard], resumeCount: Int, releaseCount: Int) {
        self.layout = layout
        func take(_ values: [ShelfCard], _ count: Int) -> [ShelfCard] {
            var seen = Set<String>()
            return Array(values.filter { seen.insert($0.id).inserted }.prefix(min(Self.counts.upperBound, max(0, count))))
        }
        cards = take(resume, resumeCount) + take(releases, releaseCount)
    }

    func card(for url: URL) -> ShelfCard? {
        cards.first { $0.link.absoluteString == url.absoluteString }
    }
}
