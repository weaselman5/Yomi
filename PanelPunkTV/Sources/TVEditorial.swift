import Foundation
import SwiftUI

struct PanelPunkScreenAdaptation: Codable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case movie = "Movie"
        case tv = "TV"

        var id: String { rawValue }
        var filterTitle: String { self == .movie ? "Movies" : "TV" }
    }

    let title: String
    let kind: Kind
    let year: Int
    var sourceURL: URL? = nil
    var tmdbID: Int? = nil

    var streamPunkURL: URL? {
        guard let tmdbID, tmdbID > 0 else { return nil }
        let mediaType = kind == .movie ? "movie" : "tv"
        return URL(string: "streampunk://detail/\(mediaType)/\(tmdbID)")
    }

    var caption: String { "\(title) · \(kind.rawValue) \(year)" }
}

@MainActor enum PanelPunkAdaptations {
    static let title = "From Page to Screen"

    private struct Statement: Decodable {
        struct Value: Decodable { let value: String }
        let comic: Value
        let comicTitle: Value
        let screen: Value
        let screenTitle: Value
        let kind: Value
        let year: Value
        let tmdb: Value?
    }

    private struct Response: Decodable {
        struct Results: Decodable { let bindings: [Statement] }
        let results: Results
    }

    static var curated: [PanelPunkExternalComic] {
        let covers = Dictionary(uniqueKeysWithValues: PanelPunkDiscovery.essentials.compactMap { comic in
            comic.cover.map { (comic.title, $0) }
        })
        return [
            seed("The Sandman", 1989, "The Sandman", .tv, 2022, tmdbID: 90802),
            seed("Invincible", 2003, "Invincible", .tv, 2021, tmdbID: 95557, cover: "id/844977"),
            seed("Scott Pilgrim", 2004, "Scott Pilgrim vs. the World", .movie, 2010, tmdbID: 22538, cover: "isbn/9781932664089"),
            seed("Watchmen", 1986, "Watchmen", .movie, 2009, tmdbID: 13183),
            seed("The Walking Dead", 2003, "The Walking Dead", .tv, 2010, tmdbID: 1402, cover: "isbn/9781582406725"),
            seed("Persepolis", 2000, "Persepolis", .movie, 2007, tmdbID: 2011),
            seed("The Eternaut", 1957, "The Eternaut", .tv, 2025, tmdbID: 226362),
            seed("Locke & Key", 2008, "Locke & Key", .tv, 2020, tmdbID: 86423, cover: "isbn/9781600102370"),
            seed("Road to Perdition", 1998, "Road to Perdition", .movie, 2002, tmdbID: 4147, cover: "id/2787567"),
            seed("American Born Chinese", 2006, "American Born Chinese", .tv, 2023, tmdbID: 135615, cover: "isbn/9781596431522"),
            seed("A History of Violence", 1997, "A History of Violence", .movie, 2005, tmdbID: 59, cover: "id/798183"),
            seed("The Umbrella Academy", 2007, "The Umbrella Academy", .tv, 2019, tmdbID: 75006, cover: "isbn/9781593079789")
        ].map { entry in
            var comic = entry
            comic.cover = covers[entry.title] ?? entry.cover
            return comic
        }
    }

    private static func seed(_ comic: String, _ year: Int, _ title: String,
                             _ kind: PanelPunkScreenAdaptation.Kind, _ release: Int, tmdbID: Int, cover: String? = nil) -> PanelPunkExternalComic {
        PanelPunkExternalComic(id: "adaptation:curated:\(comic)", title: comic, year: year,
                              cover: cover.flatMap { URL(string: "https://covers.openlibrary.org/b/\($0)-M.jpg?default=false") },
                              screenAdaptations: [.init(title: title, kind: kind, year: release, tmdbID: tmdbID)])
    }

    static func fetch() async throws -> [PanelPunkExternalComic] {
        try await PanelPunkDiscovery.cached("wikidata:screen-adaptations:v2", fresh: false) {
            var url = URLComponents(string: "https://query.wikidata.org/sparql")!
            url.queryItems = [.init(name: "query", value: query)]
            guard let endpoint = url.url else { throw URLError(.badURL) }
            var request = URLRequest(url: endpoint, timeoutInterval: 12)
            request.setValue("application/sparql-results+json", forHTTPHeaderField: "Accept")
            request.setValue("PanelPunk/1.0 (comic adaptation catalog; https://github.com/weaselman5/Yomi)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return try decode(data)
        }
    }

    static func decode(_ data: Data) throws -> [PanelPunkExternalComic] {
        let rows = try JSONDecoder().decode(Response.self, from: data).results.bindings
        var pairings: [String: PanelPunkExternalComic] = [:]
        for row in rows {
            guard let kind = PanelPunkScreenAdaptation.Kind(rawValue: row.kind.value),
                  let year = Int(row.year.value),
                  let comicID = URL(string: row.comic.value)?.lastPathComponent,
                  comicID.range(of: #"^Q[1-9][0-9]*$"#, options: .regularExpression) != nil,
                  let screenID = URL(string: row.screen.value)?.lastPathComponent,
                  screenID.range(of: #"^Q[1-9][0-9]*$"#, options: .regularExpression) != nil,
                  !row.comicTitle.value.isEmpty, !row.screenTitle.value.isEmpty else { continue }
            let key = "\(comicID):\(screenID)"
            let previous = pairings[key]?.screenAdaptations?.first
            let rawID = row.tmdb.flatMap { Int($0.value) }
            let tmdbID = rawID.flatMap { $0 > 0 ? $0 : nil } ?? previous?.tmdbID
            let adaptation = PanelPunkScreenAdaptation(title: row.screenTitle.value, kind: kind,
                                                       year: min(year, previous?.year ?? year),
                                                       sourceURL: URL(string: "https://www.wikidata.org/wiki/\(screenID)"),
                                                       tmdbID: tmdbID)
            pairings[key] = PanelPunkExternalComic(id: "adaptation:wikidata:\(comicID)", title: row.comicTitle.value,
                                         screenAdaptations: [adaptation])
        }
        return pairings.keys.sorted().compactMap { pairings[$0] }
    }

    static func merged(_ additional: [PanelPunkExternalComic]) -> [PanelPunkExternalComic] {
        var entries = curated
        var itemIndexes: [String: Int] = [:]
        var pairingIndexes: [String: Int] = [:]
        for (index, comic) in entries.enumerated() {
            for adaptation in comic.screenAdaptations ?? [] {
                pairingIndexes[pairingKey(comic.title, adaptation)] = index
            }
        }
        for comic in additional {
            guard let adaptation = comic.screenAdaptations?.first else { continue }
            if let index = pairingIndexes[pairingKey(comic.title, adaptation)] {
                itemIndexes[comic.id] = index
            }
        }
        for comic in additional {
            guard let adaptation = comic.screenAdaptations?.first else { continue }
            let key = pairingKey(comic.title, adaptation)
            if let index = pairingIndexes[key] {
                if let matching = entries[index].screenAdaptations?.firstIndex(where: { pairingKey(entries[index].title, $0) == key }) {
                    if entries[index].screenAdaptations?[matching].sourceURL == nil {
                        entries[index].screenAdaptations?[matching].sourceURL = adaptation.sourceURL
                    }
                    if entries[index].screenAdaptations?[matching].tmdbID == nil {
                        entries[index].screenAdaptations?[matching].tmdbID = adaptation.tmdbID
                    }
                }
            } else if let index = itemIndexes[comic.id] {
                entries[index].screenAdaptations?.append(adaptation)
                pairingIndexes[key] = index
            } else {
                itemIndexes[comic.id] = entries.count
                pairingIndexes[key] = entries.count
                entries.append(comic)
            }
        }
        return entries
    }

    private static func pairingKey(_ comic: String, _ adaptation: PanelPunkScreenAdaptation) -> String {
        [PanelPunkMetron.normalized(comic), PanelPunkMetron.normalized(adaptation.title),
         adaptation.kind.rawValue, String(adaptation.year)].joined(separator: "|")
    }

    private static let query = """
    SELECT ?comic ?comicTitle ?screen ?screenTitle ?kind ?year ?tmdb WHERE {
      VALUES ?comicType { wd:Q14406742 wd:Q725377 wd:Q1760610 wd:Q2831984 }
      VALUES (?screenType ?kind ?tmdbProperty) { (wd:Q11424 "Movie" wdt:P4947) (wd:Q5398426 "TV" wdt:P4983) }
      ?screen wdt:P144 ?comic; wdt:P31 ?screenType; wdt:P577 ?released;
              rdfs:label ?screenTitle.
      ?comic wdt:P31 ?comicType; rdfs:label ?comicTitle.
      OPTIONAL { ?screen ?tmdbProperty ?tmdb }
      FILTER(?released <= NOW())
      BIND(YEAR(?released) AS ?year)
      FILTER(LANG(?screenTitle) = "en" && LANG(?comicTitle) = "en")
    }
    LIMIT 120
    """
}

struct PanelPunkEisnerAward: Codable, Hashable, Sendable {
    enum Category: String, Codable, CaseIterable, Identifiable, Sendable {
        case continuing = "Best Continuing Series"
        case limited = "Best Limited Series"
        case newSeries = "Best New Series"
        case album = "Best Graphic Album"
        case newAlbum = "Best Graphic Album — New"
        case reprint = "Best Graphic Album — Reprint"
        case memoir = "Best Graphic Memoir"

        var id: String { rawValue }
    }

    let year: Int
    let category: Category

    var caption: String { "\(year) · \(category.rawValue)" }

    var sourceURL: URL? {
        let decade = year / 10 * 10
        let slug = decade >= 2010 ? "past-recipenties" : "past-recipients"
        return URL(string: "https://www.comic-con.org/awards/eisner-awards/past-recipients/\(slug)-\(decade)s/")
    }
}

@MainActor enum PanelPunkEisners {
    static let title = "Eisner Awards"

    // Work-level winners checked against Comic-Con's official past-recipient lists.
    static var comics: [PanelPunkExternalComic] {
        let essentials = Dictionary(uniqueKeysWithValues: PanelPunkDiscovery.essentials.map { ($0.title, $0) })
        let adaptations = Dictionary(uniqueKeysWithValues: PanelPunkAdaptations.curated.map { ($0.title, $0) })
        return [
            winner("Lunar New Year Love Story", 2024, "First Second", "14570438", [award(2025, .newAlbum)]),
            winner("Feeding Ghosts", 2024, "MCD", "15279423", [award(2025, .memoir)]),
            winner("Absolute Wonder Woman", 2024, "DC Comics", "15108588", [award(2025, .newSeries)]),
            winner("Ducks: Two Years in the Oil Sands", 2022, "Drawn & Quarterly", "12554333", [award(2023, .memoir)]),
            winner("The Human Target", 2021, "DC Comics", "12953452", [award(2023, .limited)]),
            winner("Monsters", 2021, "Fantagraphics", "10831859", [award(2022, .newAlbum)]),
            winner("The Nice House on the Lake", 2021, "DC Black Label", "12705638", [award(2022, .newSeries)]),
            winner("Giant Days", 2015, "BOOM! Box", "9395952", [award(2019, .continuing)]),
            winner("Monstress", 2015, "Image Comics", nil, [award(2018, .continuing)]),
            winner("My Favorite Thing Is Monsters", 2017, "Fantagraphics", "8263418", [award(2018, .newAlbum)]),
            winner("Saga", 2012, "Image Comics", nil, [award(2017, .continuing), award(2015, .continuing),
                   award(2014, .continuing), award(2013, .continuing), award(2013, .newSeries)]),
            winner("Paper Girls", 2015, "Image Comics", "10456615", [award(2016, .newSeries)]),
            winner("Daytripper", nil, "Vertigo", "6927903", [award(2011, .limited)]),
            winner("All-Star Superman", nil, "DC Comics", "11956378", [award(2009, .continuing), award(2007, .continuing), award(2006, .newSeries)]),
            winner("Exit Wounds", 2007, "Drawn & Quarterly", "945160", [award(2008, .newAlbum)]),
            winner("The Umbrella Academy", 2007, "Dark Horse Comics", nil, [award(2008, .limited)]),
            winner("Y: The Last Man", 2002, "Vertigo", "12293475", [award(2008, .continuing)]),
            winner("American Born Chinese", 2006, "First Second", nil, [award(2007, .newAlbum)]),
            winner("Black Hole", 1995, "Pantheon", "226975", [award(2006, .reprint)]),
            winner("DC: The New Frontier", 2004, "DC Comics", "15271587", [award(2005, .limited)]),
            winner("Blankets", 2003, "Top Shelf Productions", "940324", [award(2004, .newAlbum)]),
            winner("Watchmen", 1986, "DC Comics", nil, [award(1988, .album), award(1988, .newSeries)])
        ].map { entry in
            var comic = entry
            comic.cover = comic.cover ?? essentials[comic.title]?.cover ?? adaptations[comic.title]?.cover
            return comic
        }
    }

    private static func award(_ year: Int, _ category: PanelPunkEisnerAward.Category) -> PanelPunkEisnerAward {
        PanelPunkEisnerAward(year: year, category: category)
    }

    private static func winner(_ title: String, _ year: Int?, _ publisher: String, _ coverID: String?,
                               _ awards: [PanelPunkEisnerAward]) -> PanelPunkExternalComic {
        PanelPunkExternalComic(id: "eisner:\(title)", title: title, year: year,
                              cover: coverID.flatMap { URL(string: "https://covers.openlibrary.org/b/id/\($0)-M.jpg?default=false") },
                              publisher: publisher, eisnerAwards: awards)
    }

    static func filtered(_ comics: [PanelPunkExternalComic], category: PanelPunkEisnerAward.Category?,
                         year: Int?, query: String) -> [PanelPunkExternalComic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return comics.compactMap { comic in
            guard term.isEmpty || comic.title.localizedCaseInsensitiveContains(term) else { return nil }
            let awards = (comic.eisnerAwards ?? []).filter {
                (category == nil || $0.category == category) && (year == nil || $0.year == year)
            }
            guard !awards.isEmpty else { return nil }
            var result = comic
            result.eisnerAwards = awards
            return result
        }
    }
}

