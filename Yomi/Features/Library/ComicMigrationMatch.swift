import Foundation

/// Matches comic titles across source naming conventions while keeping edition suffixes meaningful.
nonisolated struct ComicMigrationMatch {
    let title: String
    let year: String?

    private static let yearSuffix = #"(?:\s*[‐‑‒–—−-]\s*(?:19|20)[0-9]{2}|\s*(?:[‐‑‒–—−-]\s*)?(?:\((?:19|20)[0-9]{2}\)|\[(?:19|20)[0-9]{2}\]))\s*$"#

    init(_ raw: String) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let suffix = value.range(of: Self.yearSuffix, options: .regularExpression) {
            let base = value[..<suffix.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !base.isEmpty {
                title = base
                year = String(value[suffix].filter(\.isNumber))
                return
            }
        }
        title = value
        year = nil
    }

    /// Keep the original punctuation for the source's search, then retry with spaces if needed.
    var queries: [String] {
        let normalized = Self.key(title)
        return normalized.count >= 2 && normalized != title.lowercased() ? [title, normalized] : [title]
    }

    func bestIndex(in names: [String]) -> Int? {
        let target = Self.key(title)
        guard !target.isEmpty else { return nil }
        let matches = names.enumerated().compactMap { index, name -> (Int, ComicMigrationMatch)? in
            let candidate = ComicMigrationMatch(name)
            return Self.key(candidate.title) == target ? (index, candidate) : nil
        }

        if let year {
            let sameYear = matches.filter { $0.1.year == year }
            return sameYear.count == 1 ? sameYear.first?.0 : nil
        }
        return matches.count == 1 ? matches.first?.0 : nil
    }

    private static func key(_ title: String) -> String {
        let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let characters = folded.unicodeScalars.compactMap { scalar -> Character? in
            if scalar == "'" || scalar == "’" { return nil }
            return CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(characters).split(separator: " ").joined(separator: " ")
    }
}
