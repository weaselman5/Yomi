import Foundation

/// Matches comic titles across source naming conventions while keeping edition suffixes meaningful.
nonisolated struct ComicMigrationMatch {
    let title: String
    let year: String?

    private static let year = #"(?:19|20)[0-9]{2}"#
    private static let rangeEnd = #"(?:\s*[‐‑‒–—−-]\s*(?:"# + year + #"|present)?)?"#
    private static let yearSuffix =
        #"(?:\s*[‐‑‒–—−-]\s*"# + year + rangeEnd +
        #"|\s*(?:[‐‑‒–—−-]\s*)?(?:\("# + year + rangeEnd +
        #"\)|\["# + year + rangeEnd + #"\]))\s*$"#

    init(_ raw: String) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let suffix = value.range(of: Self.yearSuffix, options: [.regularExpression, .caseInsensitive]) {
            let base = value[..<suffix.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !base.isEmpty {
                title = base
                year = value[suffix].range(of: Self.year, options: .regularExpression).map { String(value[$0]) }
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

    /// Search a shorter title when the source returns no recognizable candidates for the full spelling.
    var fallbackQuery: String? {
        guard let separator = title.firstIndex(of: ":") else { return nil }
        let prefix = title[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.count >= 3 ? prefix : nil
    }

    func bestIndex(in names: [String]) -> Int? {
        let matches = compatibleMatches(in: names)
        if let year {
            let sameYear = matches.filter { $0.year == year }
            return sameYear.count == 1 ? sameYear.first?.index : nil
        }
        return matches.count == 1 ? matches.first?.index : nil
    }

    func hasCompatibleTitle(in names: [String]) -> Bool {
        !compatibleMatches(in: names).isEmpty
    }

    private func compatibleMatches(in names: [String]) -> [(index: Int, year: String?)] {
        let target = Self.comparisonKey(title)
        guard !target.isEmpty else { return [] }
        return names.enumerated().compactMap { index, name in
            let candidate = ComicMigrationMatch(name)
            let key = Self.comparisonKey(candidate.title)
            if key == target { return (index, candidate.year) }

            // A bare year can be part of the title (e.g. Spider-Man 2099). Interpret it as a
            // publication year only when the other source explicitly labels the same year.
            if let year, candidate.year == nil, candidate.hasBareYear(year, after: target) {
                return (index, year)
            }
            if let candidateYear = candidate.year, year == nil, hasBareYear(candidateYear, after: key) {
                return (index, candidateYear)
            }
            return nil
        }
    }

    private func hasBareYear(_ year: String, after base: String) -> Bool {
        let normalized = Self.key(title)
        let suffix = " " + year
        guard normalized.hasSuffix(suffix) else { return false }
        return Self.comparisonKey(String(normalized.dropLast(suffix.count))) == base
    }

    private static func comparisonKey(_ title: String) -> String {
        var words = key(title).split(separator: " ")
        if words.count > 1, words.first == "the" { words.removeFirst() }
        // Allow a hyphen to be a space or to disappear between words, as in Spider-Man and Spiderman.
        return words.joined()
    }

    private static func key(_ title: String) -> String {
        let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let characters = folded.replacingOccurrences(of: "&", with: " and ").unicodeScalars.compactMap { scalar -> Character? in
            if scalar == "'" || scalar == "’" { return nil }
            return CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(characters).split(separator: " ").joined(separator: " ")
    }
}
