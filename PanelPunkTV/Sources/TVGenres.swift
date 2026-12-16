import Foundation

struct TVProfile: Codable, Equatable {
    let writer, artist, publisher: String?
    // Preserve the original tags and the on-disk key used by existing TV libraries.
    let genres: [String]
    var genreLabels: [String] { TVGenres.labels(genres) }
}

enum TVGenres {
    // Match PanelPunkCollectionsView on iOS, including overlapping aliases like
    // detective. Only complete tags count. Titles and numbered lists are not genres.
    private static let categories: [(String, [String])] = [
        ("Action", ["martial arts", "fighting"]),
        ("Adventure", ["quest"]),
        ("Anthology", ["short stories"]),
        ("Comedy", ["humor", "humour", "satire", "parody"]),
        ("Crime", ["detective", "gangster", "mafia"]),
        ("Drama", []),
        ("Fantasy", ["high fantasy", "dark fantasy", "sword and sorcery"]),
        ("Historical", ["history", "historical fiction"]),
        ("Horror", ["zombie", "zombies", "slasher", "body horror"]),
        ("Mystery", ["detective", "whodunit"]),
        ("Noir", ["neo noir", "neo-noir"]),
        ("Post-Apocalyptic", ["post apocalyptic", "apocalyptic", "dystopian", "dystopia"]),
        ("Romance", ["love story"]),
        ("Science Fiction", ["sci-fi", "sci fi", "scifi", "cyberpunk", "space opera", "science-fiction"]),
        ("Slice of Life", ["slice-of-life"]),
        ("Superheroes", ["superhero", "super hero", "super heroes", "super-hero"]),
        ("Supernatural", ["paranormal", "ghosts", "occult", "vampires", "werewolves"]),
        ("Thriller", ["suspense", "psychological thriller"]),
        ("War", ["military"]),
        ("Western", ["westerns"]),
        ("Biography", ["autobiography", "memoir"]),
        ("Nonfiction", ["non-fiction", "non fiction", "educational", "documentary"]),
        ("Kids & Family", ["kids", "children", "children's", "family", "all ages", "all-ages"]),
        ("Sports", ["sport"]),
    ]

    private static let lookup: [String: [String]] = {
        var result: [String: [String]] = [:]
        for (label, aliases) in categories {
            for key in [label.lowercased()] + aliases {
                result[key, default: []].append(label)
            }
        }
        return result
    }()

    static func labels(_ tags: [String]) -> [String] {
        var found = Set<String>()
        for tag in tags {
            let key = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let matches = lookup[key] { found.formUnion(matches) }
        }
        return categories.compactMap { found.contains($0.0) ? $0.0 : nil }
    }

    // Imports, source details and metadata can arrive in any order.
    static func merged(_ sources: [String]?...) -> [String] {
        var seen = Set<String>()
        return sources.compactMap { $0 }.flatMap { $0 }.filter { seen.insert($0).inserted }
    }
}
