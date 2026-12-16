import Foundation
import UIKit
import CryptoKit
import Security
import GRDB

struct PanelPunkExternalComic: Codable, Identifiable, Sendable {
    let id: String
    var title: String
    var seriesTitle: String? = nil
    var seriesID: String? = nil
    var year: Int? = nil
    var yearEnd: Int? = nil
    var issue: String? = nil
    var tradePaperback: Bool? = nil
    var date: String? = nil
    var cover: URL? = nil
    var summary: String? = nil
    var publisher: String? = nil
    var genres: [String] = []
    var credits: [String] = []
    var creditScope: String? = nil
    var issueCount: Int? = nil
#if !os(tvOS)
    var sources: [Manga] = []
    var screenAdaptations: [PanelPunkScreenAdaptation]? = nil
    var eisnerAwards: [PanelPunkEisnerAward]? = nil
#endif
    var pullbox: PanelPunkPullboxInfo? = nil
    var averageRating: Double? = nil

    var publicationLabel: String? {
        guard let year else { return nil }
        if let yearEnd, yearEnd > year { return "\(year)–\(yearEnd)" }
        return String(year)
    }
    var searchTitle: String { seriesTitle ?? title }
    var displayTitle: String {
        if let pullbox { return pullbox.displayTitle }
        if tradePaperback == true { return "\(title) · TPB" }
        return issue.map { "\(title) #\($0)" } ?? title
    }
    /// Keep already-known metadata and source matches when an API detail is incomplete.
    func fillingMissing(from fallback: Self) -> Self {
        var result = self
        result.seriesTitle = seriesTitle ?? fallback.seriesTitle
        result.seriesID = seriesID ?? fallback.seriesID
        result.year = year ?? fallback.year
        result.yearEnd = yearEnd ?? fallback.yearEnd
        result.issue = issue ?? fallback.issue
        result.tradePaperback = tradePaperback ?? fallback.tradePaperback
        result.date = date ?? fallback.date
        result.cover = cover ?? fallback.cover
        if summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { result.summary = fallback.summary }
        result.publisher = publisher ?? fallback.publisher
        if genres.isEmpty { result.genres = fallback.genres }
        if credits.isEmpty { result.credits = fallback.credits; result.creditScope = fallback.creditScope }
        result.issueCount = issueCount ?? fallback.issueCount
#if !os(tvOS)
        if sources.isEmpty { result.sources = fallback.sources }
        result.screenAdaptations = screenAdaptations ?? fallback.screenAdaptations
        result.eisnerAwards = eisnerAwards ?? fallback.eisnerAwards
#endif
        result.pullbox = pullbox ?? fallback.pullbox
        return result
    }
    var provider: String {
        if pullbox != nil { return "Pullbox / League of Comic Geeks" }
        if id.hasPrefix("verse:") { return "VerseDB" }
        if id.hasPrefix("gcd:") { return "Grand Comics Database" }
        if id.hasPrefix("cv:") { return "Comic Vine" }
        if id.hasPrefix("metron:") { return "Metron" }
        if id.hasPrefix("adaptation:wikidata:") { return "Wikidata" }
        #if os(tvOS)
        return "Curated selection"
        #else
        return sources.isEmpty ? "Curated selection" : "Reading sources"
        #endif
    }
}

enum PanelPunkPopularRanking: String, CaseIterable, Identifiable {
    case issues = "Trending Issues"
    case series = "Trending Series"
    case allTime = "All-Time Popular"
    case bestsellers = "Bestsellers"
    case rated = "Top Rated"
    var id: String { rawValue }
}

@MainActor enum PanelPunkDiscovery {
    private static var artworkInFlight = Set<String>()
    static func manualArtwork(_ id: String) -> URL? {
        UserDefaults.standard.string(forKey: "ppManualArtwork:" + id).flatMap(URL.init(string:))
    }
    static func applyArtwork(_ url: URL, to id: String) {
        UserDefaults.standard.set(url.absoluteString, forKey: "ppManualArtwork:" + id)
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: "ppArtworkRevision") + 1, forKey: "ppArtworkRevision")
    }
    static func cachedArtwork(_ comic: PanelPunkExternalComic) -> URL? {
        let key = "ppCatalogArtwork.v1:" + comic.id + ":" + (comic.cover?.absoluteString ?? "")
        return manualArtwork(comic.id) ?? UserDefaults.standard.string(forKey: key).flatMap(URL.init(string:))
    }
    static func upgradedArtwork(_ comic: PanelPunkExternalComic, retry: Bool = false) async -> URL? {
        let key = "ppCatalogArtwork.v1:" + comic.id + ":" + (comic.cover?.absoluteString ?? "")
        if !retry, let manual = manualArtwork(comic.id) { return manual }
        if !retry, let saved = UserDefaults.standard.string(forKey: key), let url = URL(string: saved) { return url }
        guard artworkInFlight.insert(key).inserted else { return nil }
        defer { artworkInFlight.remove(key) }
        var candidate: URL?
        if let id = comic.pullbox?.comicVineIssueID, !PanelPunkArtwork.apiKey().isEmpty {
            let record = try? await cvDetail("issue/4000-\(id)", fields: "id,image")
            candidate = (record?.image?.super_url ?? record?.image?.medium_url).flatMap(URL.init(string:))
        }
        if candidate == nil, let id = comic.pullbox?.metronIssueID, !PanelPunkMetron.token().isEmpty {
            let issue: Issue? = try? await metron("issue/\(id)")
            candidate = issue?.comic.cover
        }
        if candidate == nil, let year = comic.year, let number = comic.issue,
           let series = try? await searchSeries(comic.searchTitle, year: year),
           series.year == year, PanelPunkMetron.normalized(series.title) == PanelPunkMetron.normalized(comic.searchTitle),
           let id = series.id.split(separator: ":").last {
            if series.id.hasPrefix("metron:") {
                let page: Page<Issue>? = try? await metron("issue", [.init(name: "series_id", value: String(id)), .init(name: "number", value: number)])
                let matches = page?.results.filter { PanelPunkArtwork.number($0.number) == PanelPunkArtwork.number(number) } ?? []
                if matches.count == 1 { candidate = matches.first?.comic.cover }
            } else if series.id.hasPrefix("cv:") {
                let records = try? await cvList("issues", [.init(name: "filter", value: "volume:\(id),issue_number:\(number)"), .init(name: "field_list", value: "id,issue_number,image"), .init(name: "limit", value: "10")])
                let matches = records?.filter { PanelPunkArtwork.number($0.issue_number ?? "") == PanelPunkArtwork.number(number) } ?? []
                if matches.count == 1 { candidate = (matches.first?.image?.super_url ?? matches.first?.image?.medium_url).flatMap(URL.init(string:)) }
            }
        }
        guard !Task.isCancelled, let candidate, candidate.scheme == "https",
              let image = await PanelPunkArtwork.image(candidate.absoluteString) else { return nil }
        let pixels = image.size.width * image.scale
        if let original = comic.cover, let old = await PanelPunkArtwork.image(original.absoluteString),
           pixels <= old.size.width * old.scale { return nil }
        guard pixels >= 500 else { return nil }
        if !retry { UserDefaults.standard.set(candidate.absoluteString, forKey: key) }
        return candidate
    }
#if !os(tvOS)
    static func rankedPopular(_ ranking: PanelPunkPopularRanking = .issues, fresh: Bool = false, expanded: Bool = false) async throws -> [PanelPunkExternalComic] {
        switch ranking {
        case .rated: return try await topRated(fresh: fresh, expanded: expanded)
        case .issues: return try await xoxoPopular(fresh: fresh, expanded: expanded)
        case .series:
            let issues = try await xoxoPopular(fresh: fresh, expanded: expanded)
            var seen = Set<String>()
            return issues.compactMap { item in
                let key = PanelPunkMetron.normalized(item.searchTitle) + ":" + String(item.year ?? 0)
                guard seen.insert(key).inserted else { return nil }
                var series = item
                series.issue = nil
                return series
            }
        default:
            throw NSError(domain: "Popular", code: 1, userInfo: [NSLocalizedDescriptionKey: "This ranking provider is not connected yet."])
        }
    }
#endif

    static func topRated(fresh: Bool = false, expanded: Bool = false) async throws -> [PanelPunkExternalComic] {
        guard !SafeMode.filter.isOn else { throw Failure.missingRelationship }
        guard !PanelPunkProviderSecrets.read("verse").isEmpty else {
            throw NSError(domain: "VerseDB", code: 401, userInfo: [NSLocalizedDescriptionKey: "Connect VerseDB in Metadata Providers."])
        }
        return try await cached("popular:verse-rated:v1:\(expanded ? 4 : 1)", fresh: fresh) {
            var results: [PanelPunkExternalComic] = []
            for page in 1...(expanded ? 4 : 1) {
                let response: PanelPunkVerse.Envelope<[PanelPunkVersePopularityTest.Record]> = try await PanelPunkVerse.envelope("series", query: [
                    .init(name: "medium", value: "comic"), .init(name: "languages", value: "en"),
                    .init(name: "hide_unreleased", value: "true"), .init(name: "sort", value: "average_rating"),
                    .init(name: "direction", value: "desc"), .init(name: "limit", value: "50"),
                    .init(name: "page", value: String(page))
                ], fresh: true)
                results += response.data.compactMap { record in
                    guard let title = record.name, let rating = record.average_rating, rating.isFinite, rating > 0 else { return nil }
                    var comic = PanelPunkExternalComic(id: "verse:series:\(record.id)", title: title, year: record.start_year, cover: record.cover, publisher: record.publisher_name)
                    comic.averageRating = rating
                    return comic
                }
                if response.data.isEmpty || (response.meta?.last_page ?? 4) <= page { break }
            }
            guard !results.isEmpty else { throw Failure.missingRelationship }
            return unique(results)
        }
    }

    struct Page<T: Codable>: Codable {
        let next: String?
        let results: [T]
    }

    struct Reference: Codable, Identifiable {
        let id: Int
        let name: String?
        let api_detail_url: String?
        let role: String?

        private enum CodingKeys: String, CodingKey { case id, name, api_detail_url, role }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(Int.self, forKey: .id)
            name = try fields.decodeIfPresent(String.self, forKey: .name)
            api_detail_url = try fields.decodeIfPresent(String.self, forKey: .api_detail_url)
            role = (try? fields.decode(String.self, forKey: .role))
                ?? (try? fields.decode([String].self, forKey: .role)).map { $0.joined(separator: ", ") }
        }

        var creditLabel: String? {
            guard let name else { return nil }
            guard let role, !role.isEmpty else { return name }
            return "\(name) · \(role)"
        }
    }

    struct Entity: Codable, Identifiable {
        let id: Int
        let name: String
        let image: String?
        let desc: String?
    }

    struct CVRecord: Codable, Identifiable {
        let id: Int
        let name: String?
        let description: String?
        let deck: String?
        let image: PanelPunkArtwork.CVImage?
        let start_year: String?
        let count_of_issues: Int?
        let issue_number: String?
        let store_date: String?
        let volume: Reference?
        let publisher: Reference?
        let person_credits: [Reference]?
        let character_credits: [Reference]?
        let story_arc_credits: [Reference]?
        let last_issue: Reference?
        let issue_credits: [Reference]?
        let issues: [Reference]?

        func comic(resource: String) -> PanelPunkExternalComic {
            let series = volume?.name
            return PanelPunkExternalComic(id: "cv:\(resource):\(id)", title: series ?? name ?? "Untitled",
                                         seriesTitle: series, seriesID: volume.map { "cv:4050:\($0.id)" },
                                         year: start_year.flatMap(Int.init),
                                         issue: issue_number, date: store_date,
                                         cover: (image?.super_url ?? image?.medium_url).flatMap(URL.init(string:)),
                                         summary: description, publisher: publisher?.name,
                                         credits: person_credits?.compactMap(\.creditLabel) ?? [], issueCount: count_of_issues)
        }
    }

    struct Series: Codable {
        let id: Int
        let series: String?
        let name: String?
        let year_began: Int?
        let year_end: Int?
        let issue_count: Int?
        let publisher: Entity?
        let genres: [Entity]?
        let desc: String?
        let associated: [Associated]?

        var comic: PanelPunkExternalComic {
            PanelPunkExternalComic(id: "metron:series:\(id)",
                                  title: name ?? ComicMigrationMatch(series ?? "Untitled").title,
                                  year: year_began, yearEnd: year_end, summary: desc, publisher: publisher?.name,
                                  genres: genres?.map(\.name) ?? [], issueCount: issue_count)
        }
    }

    struct Associated: Codable {
        let id: Int
        let series: String
    }

    struct Issue: Codable {
        struct SeriesRef: Codable {
            let id: Int
            let name: String
            let year_began: Int?
            let genres: [Entity]?
        }
        /// The live Metron CreditReadSerializer emits {id, creator: "Name", role: [{id, name}]}.
        /// Older PanelPunk caches may contain a nested creator object. Decode both without
        /// letting one malformed optional credit invalidate the issue or the whole list.
        struct Credit: Codable {
            let creatorID: Int?
            let creatorName: String?
            let roles: [String]

            var creator: Entity? {
                guard let creatorID, let creatorName else { return nil }
                return Entity(id: creatorID, name: creatorName, image: nil, desc: nil)
            }

            private enum CodingKeys: String, CodingKey { case id, creator, role, roles }
            private struct NamedValue: Decodable {
                let id: Int?
                let name: String?
                private enum CodingKeys: String, CodingKey { case id, name }
                init(from decoder: Decoder) throws {
                    if let value = try? decoder.singleValueContainer().decode(String.self) {
                        id = nil
                        name = value
                    } else if let fields = try? decoder.container(keyedBy: CodingKeys.self) {
                        id = (try? fields.decode(Int.self, forKey: .id))
                            ?? (try? fields.decode(String.self, forKey: .id)).flatMap(Int.init)
                        name = try? fields.decode(String.self, forKey: .name)
                    } else {
                        id = nil
                        name = nil
                    }
                }
            }

            init(from decoder: Decoder) throws {
                guard let fields = try? decoder.container(keyedBy: CodingKeys.self) else {
                    creatorID = nil; creatorName = nil; roles = []
                    return
                }
                let person = try? fields.decode(NamedValue.self, forKey: .creator)
                creatorID = (try? fields.decode(Int.self, forKey: .id))
                    ?? (try? fields.decode(String.self, forKey: .id)).flatMap(Int.init)
                    ?? person?.id
                creatorName = person?.name.flatMap { name in
                    let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    return value.isEmpty ? nil : value
                }
                var names: [String] = []
                for key in [CodingKeys.role, .roles] {
                    let values = (try? fields.decode([NamedValue].self, forKey: key))
                        ?? (try? fields.decode(NamedValue.self, forKey: key)).map { [$0] } ?? []
                    for name in values.compactMap(\.name) {
                        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !value.isEmpty, !names.contains(value) { names.append(value) }
                    }
                }
                roles = names
            }

            func encode(to encoder: Encoder) throws {
                var fields = encoder.container(keyedBy: CodingKeys.self)
                try fields.encodeIfPresent(creatorID, forKey: .id)
                try fields.encodeIfPresent(creatorName, forKey: .creator)
                try fields.encode(roles, forKey: .role)
            }
        }

        struct Credits: Codable {
            let values: [Credit]
            init(from decoder: Decoder) throws {
                if let list = try? decoder.singleValueContainer().decode([Credit].self) {
                    values = list
                } else if let single = try? Credit(from: decoder), single.creatorName != nil {
                    values = [single]
                } else {
                    values = []
                }
            }
            func encode(to encoder: Encoder) throws {
                var container = encoder.singleValueContainer()
                try container.encode(values)
            }
        }
        let id: Int
        let series: SeriesRef
        let number: String
        let issue: String?
        let store_date: String?
        let image: String?
        let desc: String?
        let publisher: Entity?
        let credits: Credits?
        let characters: [Entity]?

        var comic: PanelPunkExternalComic {
            PanelPunkExternalComic(id: "metron:issue:\(id)", title: series.name, seriesTitle: series.name,
                                  seriesID: "metron:series:\(series.id)", year: series.year_began,
                                  issue: number, date: store_date,
                                  cover: image.flatMap(URL.init(string:)), summary: desc, publisher: publisher?.name,
                                  genres: series.genres?.map(\.name) ?? [], credits: credits?.values.compactMap {
                guard let name = $0.creatorName else { return nil }
                let roles = $0.roles.joined(separator: ", ")
                return roles.isEmpty ? name : "\(name) · \(roles)"
            } ?? [])
        }
    }

    enum Directory: String, CaseIterable, Identifiable {
        case characters = "Characters"
        case teams = "Teams"
        case locations = "Locations"
        case imprints = "Imprints"
        case arcs = "Story Arcs"
        case creators = "Creator Spotlight"

        var id: String { rawValue }
        var coverCacheKey: String { "ppDiscoverCovers." + rawValue }
        func entityCoverCacheKey(_ id: Int) -> String { coverCacheKey + ".entity.\(id)" }
        var icon: String {
            switch self {
            case .characters: "person.crop.circle"
            case .teams: "person.3"
            case .locations: "map"
            case .imprints: "seal"
            case .arcs: "point.3.connected.trianglepath.dotted"
            case .creators: "person.crop.rectangle"
            }
        }
        var metronPath: String? {
            switch self {
            case .characters: "character"
            case .teams: "team"
            case .imprints: "imprint"
            case .creators: "creator"
            case .locations, .arcs: nil
            }
        }
        var cvPath: String? {
            switch self {
            case .locations: "location"
            case .arcs: "story_arc"
            default: nil
            }
        }
    }

    enum Failure: LocalizedError {
        case metronCredentials, comicVineCredentials, noSources, missingRelationship
        var errorDescription: String? {
            switch self {
            case .metronCredentials: "Connect Metron in Metadata settings."
            case .comicVineCredentials: "Connect Comic Vine in Metadata settings."
            case .noSources: "Install or enable a comic reading source."
            case .missingRelationship: "No matching metadata relationship was found."
            }
        }
    }

    private struct CacheEntry<Value: Codable>: Codable {
        let saved: Date
        let value: Value
    }

    private static var cacheDirectory: URL {
        PanelPunkMetron.cacheURL.deletingLastPathComponent().appendingPathComponent("PanelPunkDiscovery", isDirectory: true)
    }

    private static var failedRequests: [String: (until: Date, failure: Error)] = [:]
    private static var inFlightRequests = Set<String>()

    /// Keep directory and stable detail data much longer than live release feeds.
    /// Cache keys are unchanged so existing installations reuse their saved responses.
    private static func cacheLifetime(_ key: String) -> TimeInterval {
        if key.hasPrefix("pullbox:") { return 86_400 }
        if key.hasPrefix("verse:") { return 7 * 86_400 }
        if key.hasPrefix("gcd:") { return 3600 } // GCD cover URLs can be signed and expire.
        if key.hasPrefix("popular:") { return 86_400 }
        if key.contains("store_date_range") { return 21_600 }
        let directoryPaths = ["character", "team", "imprint", "creator"]
        if directoryPaths.contains(where: { key.hasPrefix("metron:\($0):") || key.hasPrefix("metron:\($0)/") })
            || key.hasPrefix("cv:list:locations:") || key.hasPrefix("cv:list:story_arcs:")
            || key.hasPrefix("cv:detail:location/") || key.hasPrefix("cv:detail:story_arc/") {
            return 30 * 86_400
        }
        return 7 * 86_400
    }

    private static func cachedValue<Value: Codable>(_ key: String, as type: Value.Type) -> CacheEntry<Value>? {
        let filename = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let url = cacheDirectory.appendingPathComponent(filename)
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(CacheEntry<Value>.self, from: $0) }
    }

    static func cached<Value: Codable>(_ key: String, fresh: Bool, cacheOnly: Bool = false,
                                       load: () async throws -> Value) async throws -> Value {
        let filename = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let url = cacheDirectory.appendingPathComponent(filename)
        let saved = cachedValue(key, as: Value.self)
        if cacheOnly {
            guard let saved else { throw Failure.missingRelationship }
            return saved.value
        }
        if !fresh, let saved, Date().timeIntervalSince(saved.saved) < cacheLifetime(key) { return saved.value }
        try Task.checkCancellation()
        if let prior = failedRequests[key], prior.until > Date() {
            if let saved { return saved.value }
            throw prior.failure
        }

        // Coalesce callers while preserving cancellation of the request owner.
        if inFlightRequests.contains(key) {
            if let saved { return saved.value }
            while inFlightRequests.contains(key) {
                try await Task.sleep(for: .milliseconds(150))
            }
            try Task.checkCancellation()
            if let completed = cachedValue(key, as: Value.self) { return completed.value }
            if let prior = failedRequests[key], prior.until > Date() { throw prior.failure }
        }
        inFlightRequests.insert(key)
        defer { inFlightRequests.remove(key) }
        do {
            let value = try await load()
            try Task.checkCancellation()
            failedRequests[key] = nil
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try? JSONEncoder().encode(CacheEntry(saved: Date(), value: value)).write(to: url, options: .atomic)
            return value
        } catch {
            try Task.checkCancellation()
            let now = Date()
            failedRequests = failedRequests.filter { $0.value.until > now }
            if !(error is Failure) {
                let failure = error as NSError
                // A local queue wait is not a provider throttle: let a retry run shortly.
                let delay: TimeInterval = failure.code == 429 ? 12 : 60
                failedRequests[key] = (now.addingTimeInterval(delay), error)
            }
            // Preserve useful stale results during provider errors, including manual retries.
            if let saved { return saved.value }
            throw error
        }
    }

    static func metron<T: Codable>(_ path: String, _ query: [URLQueryItem] = [],
                                  fresh: Bool = false, cacheOnly: Bool = false) async throws -> T {
        try await cached("metron:\(path):\(query)", fresh: fresh, cacheOnly: cacheOnly) {
            let token = PanelPunkMetron.token()
            guard !token.isEmpty else { throw Failure.metronCredentials }
            return try await PanelPunkMetron.get(path + "/", query: query, token: token, maximumWait: 15)
        }
    }

    static func cvList(_ path: String, _ query: [URLQueryItem], fresh: Bool = false, cacheOnly: Bool = false) async throws -> [CVRecord] {
        try await cached("cv:list:\(path):\(query)", fresh: fresh, cacheOnly: cacheOnly) {
            guard !PanelPunkArtwork.apiKey().isEmpty else { throw Failure.comicVineCredentials }
            return try await PanelPunkArtwork.cv(path + "/", query, maximumWait: 22)
        }
    }

    static func cvDetail(_ path: String, fields: String, fresh: Bool = false, cacheOnly: Bool = false) async throws -> CVRecord {
        try await cached("cv:detail:\(path):\(fields)", fresh: fresh, cacheOnly: cacheOnly) {
            guard !PanelPunkArtwork.apiKey().isEmpty else { throw Failure.comicVineCredentials }
            struct Envelope: Decodable { let results: CVRecord; let status_code: Int }
            let data = try await PanelPunkArtwork.cvData(path + "/", [.init(name: "field_list", value: fields)], maximumWait: 22)
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            guard envelope.status_code == 1 else { throw NSError(domain: "Comic Vine API", code: envelope.status_code) }
            return envelope.results
        }
    }

    // These publisher feeds primarily catalogue American periodicals and collected editions.
    // Mixed manga/comic publishers are omitted until the issue list exposes a reliable format filter.
    private static let releasePublishers = ["Marvel", "DC Comics", "Image Comics", "IDW Publishing", "BOOM! Studios", "Dynamite Entertainment"]

    static func releases(fresh: Bool = false, update: ([PanelPunkExternalComic]) -> Void = { _ in }) async throws -> [PanelPunkExternalComic] {
        if PanelPunkPullbox.enabled {
            do {
                let week = try await PanelPunkPullbox.current()
                let comics = PanelPunkPullbox.comics(week).sorted(by: PanelPunkPullbox.popularityOrder)
                update(comics)
                return comics
            } catch {
                try Task.checkCancellation()
            }
        }
        return try await metronReleases(fresh: fresh, update: update)
    }

    private static func metronReleases(fresh: Bool = false, update: ([PanelPunkExternalComic]) -> Void = { _ in }) async throws -> [PanelPunkExternalComic] {
        let calendar = Calendar(identifier: .gregorian)
        let today = Date()
        let start = calendar.date(byAdding: .day, value: -20, to: today) ?? today
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let first = formatter.string(from: start)
        let last = formatter.string(from: today)
        var results: [PanelPunkExternalComic] = []
        var lastError: Error?
        var reachedProvider = false

        for publisher in releasePublishers {
            do {
                for number in 1...2 {
                    let page: Page<Issue> = try await metron("issue", [
                        .init(name: "publisher_name", value: publisher),
                        .init(name: "store_date_range_after", value: first),
                        .init(name: "store_date_range_before", value: last),
                        .init(name: "page", value: String(number))
                    ], fresh: fresh)
                    reachedProvider = true
                    results = unique(results + page.results.compactMap {
                        releaseComic($0, publisher: publisher, first: first, last: last)
                    }).sorted {
                        if $0.date == $1.date { return $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                        return ($0.date ?? "") > ($1.date ?? "")
                    }
                    try Task.checkCancellation()
                    if !results.isEmpty { update(results) }
                    if page.next == nil { break }
                }
            } catch {
                try Task.checkCancellation()
                lastError = error
                let failure = error as NSError
                if error is Failure || (failure.domain == "Metron" && [401, 403, 429].contains(failure.code)) { break }
            }
        }
        if let lastError, !reachedProvider || (fresh && results.isEmpty) { throw lastError }
        return results
    }

    static func releaseComic(_ issue: Issue, publisher: String, first: String, last: String) -> PanelPunkExternalComic? {
        guard let date = issue.store_date, (first...last).contains(date),
              let label = issue.issue, !issue.number.isEmpty else { return nil }
        let format = label.replacingOccurrences(of: #"^.*?\((?:19|20)[0-9]{2}\)\s*"#, with: "", options: .regularExpression)
        let text = label.lowercased()
        guard text.range(of: #"\b(?:manga|manhwa|manhua|hardcover|omnibus|graphic novel)\b|\s(?:hc|gn)\s*\("#,
                         options: .regularExpression) == nil,
              format.hasPrefix("#") else { return nil }
        var comic = issue.comic
        comic.publisher = publisher
        comic.tradePaperback = text.range(of: #"\btpb\s*\("#, options: .regularExpression) != nil
        return comic
    }

    static func featuredArcs(fresh: Bool = false) async throws -> [Entity] {
        let results = try await cvList("story_arcs", [
            .init(name: "sort", value: "date_last_updated:desc"),
            .init(name: "limit", value: "16"),
            .init(name: "field_list", value: "id,name,image")
        ], fresh: fresh)
        return results.compactMap { row in
            guard let name = row.name else { return nil }
            return Entity(id: row.id, name: name, image: row.image?.medium_url, desc: nil)
        }
    }

    static func entities(_ directory: Directory, search: String = "", page: Int = 1, fresh: Bool = false) async throws -> [Entity] {
        let name = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if let path = directory.metronPath {
            var query = [URLQueryItem(name: "page", value: String(page))]
            if !name.isEmpty { query.append(.init(name: "name", value: name)) }
            let results: Page<Entity> = try await metron(path, query, fresh: fresh)
            return results.results
        }
        guard let path = directory.cvPath else { return [] }
        var query: [URLQueryItem] = [
            .init(name: "limit", value: "20"), .init(name: "offset", value: String((page - 1) * 20)),
            .init(name: "field_list", value: "id,name,image,deck")
        ]
        if !name.isEmpty {
            query.append(.init(name: "filter", value: "name:" + name.replacingOccurrences(of: ",", with: " ")))
        }
        return try await cvList(path + "s", query, fresh: fresh).compactMap {
            guard let name = $0.name else { return nil }
            return Entity(id: $0.id, name: name, image: $0.image?.medium_url, desc: $0.description ?? $0.deck)
        }
    }

    /// Directory list endpoints omit Metron artwork/descriptions. Fetch only the selected
    /// entity's detail, not a request per visible grid cell; use the existing provider cache.
    static func entityDetail(_ directory: Directory, entity: Entity, cacheOnly: Bool = false) async throws -> Entity {
        if let path = directory.metronPath {
            let detail: Entity = try await metron("\(path)/\(entity.id)", cacheOnly: cacheOnly)
            return Entity(id: entity.id, name: detail.name, image: detail.image ?? entity.image,
                          desc: detail.desc ?? entity.desc)
        }
        let isArc = directory == .arcs
        let type = isArc ? "4045" : "4020"
        let path = isArc ? "story_arc" : "location"
        let field = isArc ? "issues" : "issue_credits"
        let detail = try await cvDetail("\(path)/\(type)-\(entity.id)", fields: "id,name,description,deck,image,\(field)", cacheOnly: cacheOnly)
        return Entity(id: entity.id, name: detail.name ?? entity.name,
                      image: detail.image?.medium_url ?? entity.image, desc: detail.description ?? detail.deck ?? entity.desc)
    }

    static func bibliography(_ directory: Directory, entity: Entity, page: Int = 1, fresh: Bool = false) async throws -> [PanelPunkExternalComic] {
        if let path = directory.metronPath {
            let results: Page<Series> = try await metron("series", [
                .init(name: "\(path)_id", value: String(entity.id)),
                .init(name: "page", value: String(page))
            ], fresh: fresh)
            return unique(results.results.map(\.comic))
        }
        let isArc = directory == .arcs
        let type = isArc ? "4045" : "4020"
        let path = isArc ? "story_arc" : "location"
        let field = isArc ? "issues" : "issue_credits"
        let details = try await cvDetail("\(path)/\(type)-\(entity.id)", fields: "id,name,description,deck,image,\(field)", fresh: fresh)
        let refs = Array((isArc ? details.issues : details.issue_credits) ?? [])
        let start = (page - 1) * 20
        let batch = refs.dropFirst(start).prefix(20)
        guard !batch.isEmpty else { return [] }
        let ids = batch.map { String($0.id) }.joined(separator: "|")
        let issues = try await cvList("issues", [
            .init(name: "filter", value: "id:" + ids), .init(name: "limit", value: "20"),
            .init(name: "field_list", value: "id,name,image,issue_number,volume,store_date")
        ], fresh: fresh)
        return unique(issues.map { $0.comic(resource: "4000") }).sorted {
            ($0.date ?? "9999") < ($1.date ?? "9999")
        }
    }

    static func bibliographyCovers(_ directory: Directory, entity: Entity, page: Int, cacheOnly: Bool = false) async throws -> [String: URL] {
        guard let path = directory.metronPath else { return [:] }
        let issues: Page<Issue> = try await metron("issue", [
            .init(name: "\(path)_id", value: String(entity.id)),
            .init(name: "page", value: String(page))
        ], cacheOnly: cacheOnly)
        return Dictionary(uniqueKeysWithValues: coveredSeries(issues.results).compactMap { comic in
            comic.cover.map { (comic.id, $0) }
        })
    }

    static func detail(_ comic: PanelPunkExternalComic, includeSeriesCredits: Bool = false) async throws -> PanelPunkExternalComic {
        if comic.id.hasPrefix("verse:issue:"), let id = Int(comic.id.split(separator: ":").last ?? "") {
            return try await PanelPunkVerse.issue(id).comic.fillingMissing(from: comic)
        }
        if comic.id.hasPrefix("gcd:issue:"), let id = Int(comic.id.split(separator: ":").last ?? "") {
            return try await PanelPunkGCD.onlineIssue(id, fallback: comic)
        }
        if let info = comic.pullbox {
            var exact: PanelPunkExternalComic?
            if let id = info.metronIssueID, !PanelPunkMetron.token().isEmpty {
                exact = PanelPunkExternalComic(id: "metron:issue:\(id)", title: comic.searchTitle)
            } else if let id = info.comicVineIssueID, !PanelPunkArtwork.apiKey().isEmpty {
                exact = PanelPunkExternalComic(id: "cv:4000:\(id)", title: comic.searchTitle)
            }
            guard let exact else { return comic }
            return comic.fillingMissing(from: try await self.detail(exact))
        }
        let parts = comic.id.split(separator: ":")
        guard parts.count == 3, let id = Int(parts[2]) else { return comic }
        if parts[0] == "cv" {
            let issue = parts[1] == "4000"
            let path = issue ? "issue" : "volume"
            let fields = issue ? "id,name,description,image,issue_number,volume,store_date,person_credits"
                : "id,name,description,image,start_year,publisher,count_of_issues,person_credits"
            let record = try await cvDetail("\(path)/\(parts[1])-\(id)", fields: fields)
            return record.comic(resource: String(parts[1])).fillingMissing(from: comic)
        }
        if parts[0] == "metron", parts[1] == "issue" {
            let issue: Issue = try await metron("issue/\(id)")
            var result = issue.comic
            result.tradePaperback = comic.tradePaperback
            result.publisher = result.publisher ?? comic.publisher
            return result.fillingMissing(from: comic)
        }
        if parts[0] == "metron" {
            let series: Series = try await metron("series/\(id)")
            var result = series.comic.fillingMissing(from: comic)
            if result.cover == nil || (includeSeriesCredits && result.credits.isEmpty) {
                let issues: Page<Issue>? = try? await metron("issue", [.init(name: "series_id", value: String(id))])
                result.cover = result.cover ?? issues?.results.lazy.compactMap { $0.comic.cover }.first
                if includeSeriesCredits, result.credits.isEmpty, let sample = issues?.results.first,
                   let issue: Issue = try? await metron("issue/\(sample.id)"), !Task.isCancelled {
                    result.credits = issue.comic.credits
                    if !result.credits.isEmpty { result.creditScope = "Credits · Issue #\(issue.number)" }
                    result.publisher = result.publisher ?? issue.comic.publisher
                    if result.genres.isEmpty { result.genres = issue.comic.genres }
                }
            }
            return result
        }
        return comic
    }

    static func unique(_ comics: [PanelPunkExternalComic]) -> [PanelPunkExternalComic] {
        var seen = Set<String>()
        return comics.filter { seen.insert($0.id).inserted }
    }
}

extension PanelPunkDiscovery {
#if !os(tvOS)
    private enum SourceBackend { case plugin, keiyoushi(String), suwayomi(String) }
    private struct ReadingSource {
        let id: String
        let backend: SourceBackend
    }

    private static var suwayomiSources: (server: String, expires: Date, sources: [SuwayomiSource])?

    static func suwayomiSourceName(_ sourceId: String) -> String? {
        suwayomiSources?.sources.first { "suwayomi_" + $0.id == sourceId }?.name
    }

    static func suwayomiSourceIcon(_ sourceId: String) -> URL? {
        guard let snapshot = suwayomiSources, snapshot.server == SuwayomiService.shared.baseURL,
              let source = snapshot.sources.first(where: { "suwayomi_" + $0.id == sourceId }) else { return nil }
        return URL(string: snapshot.server + source.iconUrl)
    }

    private static func enabledSources() async -> [ReadingSource] {
        let disabled = Set(AppSettings.shared.turnedOffSourceIds)
        let safe = SafeMode.filter
        let native = ExtensionManager.shared.installed.map { ReadingSource(id: $0.id, backend: .plugin) }
        let keiyoushi = KeiyoushiJVMHost.isAvailable ? KeiyoushiRepository.shared.installedSources.map {
            ReadingSource(id: KeiyoushiMapping.sourcePrefix + $0.source.id, backend: .keiyoushi($0.source.id))
        } : []
        let service = SuwayomiService.shared
        var remote: [ReadingSource] = []
        if service.isEnabled {
            let server = service.baseURL
            if suwayomiSources?.server != server || (suwayomiSources?.expires ?? .distantPast) < Date() {
                if let sources = try? await service.fetchSources(), !Task.isCancelled {
                    suwayomiSources = (server, Date(timeIntervalSinceNow: 900), sources)
                }
            }
            if let snapshot = suwayomiSources, snapshot.server == server {
                remote = snapshot.sources.filter { !safe.isOn || !$0.isNsfw }.map {
                    ReadingSource(id: "suwayomi_" + $0.id, backend: .suwayomi($0.id))
                }
            }
        }
        return (native + keiyoushi + remote).filter { !disabled.contains($0.id) && !safe.hidesSource($0.id) }
    }

    private static func sourcePage(_ source: ReadingSource, query: String?, page: Int) async throws -> [Manga] {
        try Task.checkCancellation()
        let items: [Manga]
        switch source.backend {
        case .keiyoushi(let id):
            let result = if let query {
                try await KeiyoushiBridge.shared.search(sourceId: id, query: query, page: page)
            } else {
                try await KeiyoushiBridge.shared.popular(sourceId: id, page: page)
            }
            items = (result.mangas ?? []).map { KeiyoushiMapping.manga(from: $0, sourceId: id) }
        case .suwayomi(let id):
            let service = SuwayomiService.shared
            let result = if let query {
                try await service.fetchSearch(sourceId: id, query: query, page: page)
            } else {
                try await service.fetchPopular(sourceId: id, page: page)
            }
            items = result.mangaList.map { service.toManga(item: $0, sourceId: id) }
        case .plugin:
            let id = source.id
            let worker = Task.detached(priority: .userInitiated) {
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let script = docs.appendingPathComponent("Extensions/\(id).js")
                guard let bridge = JSBridge(scriptURL: script), !bridge.isLNReaderPlugin else { return [Manga]() }
                return query.map { bridge.searchManga(query: $0, page: page, sourceId: id) }
                    ?? bridge.getMangaList(page: page, sourceId: id)
            }
            items = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        }
        try Task.checkCancellation()
        return items.filter { !SafeMode.hidesGenres($0.genres) }
    }

    static func popular(fresh: Bool = false, expanded: Bool = false, update: ([PanelPunkExternalComic]) -> Void = { _ in }) async throws -> [PanelPunkExternalComic] {
        let sources = await enabledSources()
        try Task.checkCancellation()
        guard !sources.isEmpty else { throw Failure.noSources }
        let key = sources.map(\.id).sorted().joined(separator: ",") + "|" + SuwayomiService.shared.baseURL
        return try await cached("popular:v3:\(expanded ? 3 : 1):\(key)", fresh: fresh) {
            var grouped: [String: PanelPunkExternalComic] = [:]
            var feedPositions: [String: Int] = [:]
            var success = false
            var lastError: Error?
            func ordered() -> [PanelPunkExternalComic] {
                grouped.keys.sorted { first, second in
                    let left = feedPositions[first, default: 0]
                    let right = feedPositions[second, default: 0]
                    return left == right ? first < second : left < right
                }.compactMap { grouped[$0] }
            }
            for source in sources {
                do {
                    var seen = Set<String>()
                    var offset = 0
                    for page in 1...(expanded ? 3 : 1) {
                    let results = try await sourcePage(source, query: nil, page: page)
                    success = true
                    let unique = results.filter { seen.insert($0.id).inserted }
                    if unique.isEmpty { break }
                    for (index, manga) in unique.enumerated() {
                        let position = offset + index
                        let match = ComicMigrationMatch(manga.title)
                        let key = PanelPunkMetron.normalized(match.title) + ":" + (match.year ?? "")
                        feedPositions[key] = min(feedPositions[key] ?? position, position)
                        if grouped[key] == nil {
                            grouped[key] = PanelPunkExternalComic(id: "source:\(key)", title: match.title,
                                                                  year: match.year.flatMap(Int.init), cover: manga.coverURL,
                                                                  summary: manga.summary)
                        }
                        if grouped[key]?.sources.contains(where: { $0.id == manga.id }) == false {
                            grouped[key]?.sources.append(manga)
                        }
                    }
                    offset += unique.count
                    if !grouped.isEmpty { update(ordered()) }
                    }
                } catch {
                    try Task.checkCancellation()
                    lastError = error
                }
            }
            if !success, let lastError { throw lastError }
            return ordered()
        }
    }

    private static func xoxoSource(_ id: String) -> Bool {
        (SourceStatus.sourceName(id) + " " + id).lowercased().filter { $0.isLetter || $0.isNumber }.contains("xoxo")
    }

    private static func xoxoPopular(fresh: Bool, expanded: Bool) async throws -> [PanelPunkExternalComic] {
        let sources = await enabledSources()
        let xoxo = sources.filter { xoxoSource($0.id) }
        if let source = xoxo.first {
            do {
                return try await cached("popular:xoxo:v1:\(expanded ? 3 : 1):\(source.id)", fresh: fresh) {
                    var rows: [PanelPunkExternalComic] = []
                    var seen = Set<String>()
                    for page in 1...(expanded ? 3 : 1) {
                        let items = try await sourcePage(source, query: nil, page: page)
                        if items.isEmpty { break }
                        for manga in items where seen.insert(manga.id).inserted {
                            let match = ComicMigrationMatch(manga.title)
                            let title = match.title
                            let pattern = #"(?i)^(.+?)\s+#\s*([0-9]+(?:\.[0-9]+)?[A-Z]?)\s*$"#
                            if let regex = try? NSRegularExpression(pattern: pattern),
                               let result = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
                               let series = Range(result.range(at: 1), in: title),
                               let issue = Range(result.range(at: 2), in: title) {
                                let name = String(title[series])
                                rows.append(PanelPunkExternalComic(id: "xoxo:issue:\(manga.id)", title: name, seriesTitle: name, year: match.year.flatMap(Int.init), issue: String(title[issue]), cover: manga.coverURL, summary: manga.summary))
                            } else {
                                rows.append(PanelPunkExternalComic(id: "xoxo:series:\(manga.id)", title: title, year: match.year.flatMap(Int.init), cover: manga.coverURL, summary: manga.summary))
                            }
                        }
                    }
                    guard !rows.isEmpty else { throw Failure.missingRelationship }
                    let issues = rows.filter { $0.issue != nil }
                    return issues.isEmpty ? rows : issues
                }
            } catch { try Task.checkCancellation() }
        }
        // Keep the previous working catalog when XOXO is unavailable.
        return try await popular(fresh: fresh, expanded: expanded)
    }

    // Prefer Batcave without forcing a migration or bypassing disabled/safety settings.
    private static func preferredReadingSource(_ id: String) -> Bool {
        let label = SourceStatus.sourceName(id) + " " + id
        return label.lowercased().filter { $0.isLetter || $0.isNumber }.contains("batcave")
    }

    struct ReadingVerification: Identifiable {
        let id: String
        let name: String
        let url: String
    }

    // The manual source website stays in the existing browser sheet. Do not attempt
    // to solve challenges automatically or change the source's session policy.
    static func batcaveVerificationOptions() -> [ReadingVerification] {
        let off = Set(AppSettings.shared.turnedOffSourceIds)
        let safe = SafeMode.filter
        guard KeiyoushiJVMHost.isAvailable else { return [] }
        return KeiyoushiRepository.shared.installedSources.compactMap { installed in
            let source = installed.source
            let id = KeiyoushiMapping.sourcePrefix + source.id
            guard !off.contains(id), !safe.hidesSource(id), preferredReadingSource(id),
                  let url = URL(string: source.homeURL),
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  url.host != nil else { return nil }
            return ReadingVerification(id: id, name: source.name, url: source.homeURL)
        }
    }

    static func sourceMatches(_ comic: PanelPunkExternalComic, onlySourceID: String? = nil,
                              verification: (ReadingVerification) -> Void = { _ in },
                              update: ([Manga]) -> Void = { _ in }) async throws -> [Manga] {
        let enabled = await enabledSources().filter { (onlySourceID == nil || $0.id == onlySourceID) && (!comic.id.hasPrefix("xoxo:") || !xoxoSource($0.id)) }
        let sources = enabled.filter { preferredReadingSource($0.id) } + enabled.filter { !preferredReadingSource($0.id) }
        try Task.checkCancellation()
        guard !sources.isEmpty else { throw Failure.noSources }
        let name = comic.searchTitle
        let match = ComicMigrationMatch(comic.year.map { "\(name) (\($0))" } ?? name)
        let queries = match.queries + [match.fallbackQuery].compactMap { $0 }
        func preferredFirst(_ items: [Manga]) -> [Manga] {
            items.filter { preferredReadingSource($0.sourceId) } + items.filter { !preferredReadingSource($0.sourceId) }
        }
        var matches = preferredFirst(comic.sources.filter { manga in sources.contains { $0.id == manga.sourceId } })
        if !matches.isEmpty { update(matches) }
        var seen = Set(matches.map(\.id))
        var lastError: Error?
        var searched = false
        for source in sources {
            for query in queries {
                do {
                    let candidates = try await sourcePage(source, query: query, page: 1)
                    searched = true
                    let compatible = candidates.filter { candidate in
                        let candidateYear = ComicMigrationMatch(candidate.title).year
                        return match.hasCompatibleTitle(in: [candidate.title])
                            && (match.year == nil || candidateYear == nil || match.year == candidateYear)
                    }
                    let appended = compatible.filter { seen.insert($0.id).inserted }
                    if !appended.isEmpty {
                        matches = preferredFirst(matches + appended)
                        update(matches)
                    }
                    if !compatible.isEmpty { break }
                } catch {
                    try Task.checkCancellation()
                    let message = error.localizedDescription
                    if case .keiyoushi = source.backend, message.hasPrefix("CLOUDFLARE:") {
                        let address = String(message.dropFirst("CLOUDFLARE:".count))
                        if let url = URL(string: address), let scheme = url.scheme?.lowercased(),
                           ["http", "https"].contains(scheme), url.host != nil {
                            verification(ReadingVerification(id: source.id, name: SourceStatus.sourceName(source.id), url: address))
                        }
                    }
                    lastError = error
                    break
                }
            }
        }
        if matches.isEmpty, !searched, let lastError { throw lastError }
        return matches
    }

#endif
    // Cover references point to matching editions in Open Library's Covers API.
    private static let essentialTitles: [(title: String, year: Int, publisher: String, cover: String)] = [
        ("Watchmen", 1986, "DC Comics", "isbn/9781401245252"),
        ("Maus", 1986, "Pantheon", "isbn/9780679748403"),
        ("The Sandman", 1989, "DC Comics", "isbn/9781401284770"),
        ("Akira", 1982, "Kodansha", "isbn/9781935429005"),
        ("Understanding Comics", 1993, "Tundra", "isbn/9780060976255"),
        ("Bone", 1991, "Cartoon Books", "isbn/9780439706407"),
        ("Hellboy: Seed of Destruction", 1994, "Dark Horse Comics", "id/5273865"),
        ("Marvels", 1994, "Marvel", "id/950586"),
        ("Persepolis", 2000, "L’Association", "isbn/9780375714573"),
        ("Love and Rockets", 1982, "Fantagraphics", "id/12778881"),
        ("Saga", 2012, "Image Comics", "isbn/9781607066019"),
        ("March", 2013, "Top Shelf Productions", "isbn/9781603093002"),
        ("Monstress", 2015, "Image Comics", "isbn/9781632157096"),
        ("A Contract with God", 1978, "Baronet", "isbn/9780393328042"),
        ("The Eternaut", 1957, "Editorial Frontera", "id/11348505")
    ]

    static let essentials = essentialTitles.map { entry in
        PanelPunkExternalComic(id: "essential:\(entry.year):\(entry.title)", title: entry.title, year: entry.year,
                               cover: URL(string: "https://covers.openlibrary.org/b/\(entry.cover)-M.jpg?default=false"),
                               publisher: entry.publisher)
    }

    static func coveredSeries(_ issues: [Issue]) -> [PanelPunkExternalComic] {
        unique(issues.compactMap { issue in
            guard let cover = issue.comic.cover else { return nil }
            return PanelPunkExternalComic(id: "metron:series:\(issue.series.id)", title: issue.series.name,
                                          year: issue.series.year_began, cover: cover)
        })
    }

    private static func creatorComics(_ creator: Entity, page: Int = 1, fresh: Bool = false) async throws -> Page<Issue> {
        try await metron("issue", [
            .init(name: "creator_id", value: String(creator.id)),
            .init(name: "page", value: String(page))
        ], fresh: fresh)
    }

    static func searchSeries(_ title: String, year: Int? = nil, fresh: Bool = false) async throws -> PanelPunkExternalComic? {
        let match = ComicMigrationMatch(year.map { "\(title) (\($0))" } ?? title)
        if !PanelPunkMetron.token().isEmpty || PanelPunkArtwork.apiKey().isEmpty {
            do {
                var query = [URLQueryItem(name: "name", value: match.title)]
                if let year { query.append(.init(name: "year_began", value: String(year))) }
                let page: Page<Series> = try await metron("series", query, fresh: fresh)
                let comics = page.results.map(\.comic).filter { year == nil || $0.year == year }
                let names = comics.map { comic in
                    comic.year.map { "\(comic.title) (\($0))" } ?? comic.title
                }
                if let index = match.bestIndex(in: names), page.next == nil { return comics[index] }
            } catch {
                try Task.checkCancellation()
                if PanelPunkArtwork.apiKey().isEmpty { throw error }
            }
        }
        guard !PanelPunkArtwork.apiKey().isEmpty else { return nil }
        let volumes = try await cvList("volumes", [
            .init(name: "filter", value: "name:" + match.title.replacingOccurrences(of: ",", with: " ")),
            .init(name: "field_list", value: "id,name,start_year,image,publisher,count_of_issues"),
            .init(name: "limit", value: "50")
        ], fresh: fresh).map { $0.comic(resource: "4050") }
        let scoped = volumes.filter { year == nil || $0.year == year }
        let names = scoped.map { comic in comic.year.map { "\(comic.title) (\($0))" } ?? comic.title }
        guard volumes.count < 50, let index = match.bestIndex(in: names) else { return nil }
        return scoped[index]
    }

#if !os(tvOS)
    static func recommended(_ manga: Manga, fresh: Bool = false,
                            update: ([PanelPunkExternalComic]) -> Void = { _ in }) async throws -> [PanelPunkExternalComic] {
        let title = ComicMigrationMatch(manga.title)
        let year = title.year.flatMap(Int.init) ?? PanelPunkMetron.cache[PanelPunkMetron.key(manga)]?.series?.year_began
        let local = localRecommendations(manga)
        update(relatedResults(local, excluding: manga))
        var creatorMatches: [PanelPunkExternalComic] = []
        if !PanelPunkMetron.token().isEmpty {
            let names = PanelPunkCollectionsView.names(manga.author) + PanelPunkCollectionsView.names(manga.artist)
            if let name = names.first {
                let people = try? await entities(.creators, search: name, fresh: fresh)
                if let creator = people?.first(where: {
                    $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                }), let issues = try? await creatorComics(creator, fresh: fresh) {
                    creatorMatches = coveredSeries(issues.results)
                    try Task.checkCancellation()
                    update(relatedResults(creatorMatches + local, excluding: manga))
                }
            }
        }
        try Task.checkCancellation()
        let current: PanelPunkExternalComic?
        let key = PanelPunkMetron.key(manga)
        if !fresh, let match = PanelPunkMetron.cache[key]?.series {
            current = PanelPunkExternalComic(id: "metron:series:\(match.id)", title: title.title, year: year)
        } else if !fresh, let match = PanelPunkArtwork.metadata[key]?.volume {
            current = PanelPunkExternalComic(id: "cv:4050:\(match.id)", title: title.title, year: year)
        } else if fresh {
            current = try await searchSeries(title.title, year: year, fresh: true)
        } else {
            current = try? await searchSeries(title.title, year: year)
        }
        var candidates: [PanelPunkExternalComic] = []
        do {
            if let current, current.id.hasPrefix("metron:"), let id = current.id.split(separator: ":").last {
                let series: Series = try await metron("series/\(id)", fresh: fresh)
                candidates += (series.associated ?? []).map {
                    PanelPunkExternalComic(id: "metron:series:\($0.id)", title: ComicMigrationMatch($0.series).title,
                                          year: ComicMigrationMatch($0.series).year.flatMap(Int.init))
                }
                let issues: Page<Issue> = try await metron("issue", [.init(name: "series_id", value: String(id))], fresh: fresh)
                if let sample = issues.results.first {
                    let issue: Issue = try await metron("issue/\(sample.id)", fresh: fresh)
                    if let character = issue.characters?.first {
                        candidates += try await bibliography(.characters, entity: character, fresh: fresh)
                    }
                    if let person = issue.credits?.values.first(where: { credit in
                        credit.creator != nil && credit.roles.contains { ["writer", "artist", "penciller", "penciler"].contains($0.lowercased()) }
                    }), let creator = person.creator {
                        let issues = try await creatorComics(creator, fresh: fresh)
                        candidates += coveredSeries(issues.results)
                    }
                }
            } else if let current, let id = current.id.split(separator: ":").last {
                let volume = try await cvDetail("volume/4050-\(id)", fields: "id,last_issue,character_credits,person_credits", fresh: fresh)
                if let last = volume.last_issue {
                    let issue = try await cvDetail("issue/4000-\(last.id)", fields: "id,story_arc_credits", fresh: fresh)
                    if let arc = issue.story_arc_credits?.first, let name = arc.name {
                        let entity = Entity(id: arc.id, name: name, image: nil, desc: nil)
                        let issues = try await bibliography(.arcs, entity: entity, fresh: fresh)
                        candidates += issues.filter { !title.hasCompatibleTitle(in: [$0.title]) }
                    }
                }
                for (path, type, ref) in [
                    ("character", "4005", volume.character_credits?.first),
                    ("person", "4040", volume.person_credits?.first)
                ] {
                    guard let ref else { continue }
                    let record = try await cvDetail("\(path)/\(type)-\(ref.id)", fields: "id,issue_credits", fresh: fresh)
                    let ids = (record.issue_credits ?? []).prefix(20).map { String($0.id) }.joined(separator: "|")
                    guard !ids.isEmpty else { continue }
                    let issues = try await cvList("issues", [
                        .init(name: "filter", value: "id:" + ids), .init(name: "limit", value: "20"),
                        .init(name: "field_list", value: "id,volume,image")
                    ], fresh: fresh)
                    candidates += issues.compactMap { issue in
                        guard let volume = issue.volume, let name = volume.name else { return nil }
                        return PanelPunkExternalComic(id: "cv:4050:\(volume.id)", title: name,
                                                      cover: issue.image?.medium_url.flatMap(URL.init(string:)))
                    }
                }
            } else if fresh && creatorMatches.isEmpty {
                throw Failure.missingRelationship
            }

        } catch {
            try Task.checkCancellation()
            if fresh { throw error }
        }

        return relatedResults(candidates + creatorMatches + local, excluding: manga, providerID: current?.id)
    }

    private static func localRecommendations(_ manga: Manga) -> [PanelPunkExternalComic] {
        let genres = Set(PanelPunkMetron.genres(manga))
        let publishers = Set(PanelPunkMetron.publishers(manga))
        let creators = Set((PanelPunkCollectionsView.names(manga.author) + PanelPunkCollectionsView.names(manga.artist)).map { $0.lowercased() })
        let library = (try? MangaQueries.fetchLibrary()) ?? []
        let ranked = library.compactMap { item -> (Int, PanelPunkExternalComic)? in
            let commonGenres = genres.intersection(PanelPunkMetron.genres(item))
            let commonPublishers = publishers.intersection(PanelPunkMetron.publishers(item))
            let names = PanelPunkCollectionsView.names(item.author) + PanelPunkCollectionsView.names(item.artist)
            let commonCreators = creators.intersection(names.map { $0.lowercased() })
            guard !commonCreators.isEmpty || !commonGenres.isEmpty else { return nil }
            let rank = 10 * commonCreators.count + 2 * commonGenres.count + commonPublishers.count
            return (rank, PanelPunkExternalComic(id: "library:\(item.id)", title: item.title,
                year: ComicMigrationMatch(item.title).year.flatMap(Int.init),
                cover: PanelPunkArtwork.seriesCover(item) ?? item.coverURL, summary: item.summary, sources: [item]))
        }.sorted { $0.0 > $1.0 }
        return ranked.map(\.1)
    }

    private static func relatedResults(_ candidates: [PanelPunkExternalComic], excluding manga: Manga,
                                       providerID: String? = nil) -> [PanelPunkExternalComic] {
        let title = ComicMigrationMatch(manga.title)
        var seen = Set<String>()
        return Array(candidates.filter { candidate in
            let match = ComicMigrationMatch(candidate.title)
            guard !title.hasCompatibleTitle(in: [candidate.title]), providerID != candidate.id else { return false }
            return seen.insert(PanelPunkMetron.normalized(match.title)).inserted
        }.prefix(16))
    }
#endif
}

extension PanelPunkDiscovery {
    static func spotlight(on date: Date, fresh: Bool = false, update: (Entity, String, [PanelPunkExternalComic]) -> Void = { _, _, _ in }) async throws -> (entity: Entity, role: String, comics: [PanelPunkExternalComic]) {
        let creators = [
            ("Gail Simone", "Writer"), ("Jack Kirby", "Writer and artist"), ("Alison Bechdel", "Writer and artist"),
            ("Fiona Staples", "Artist"), ("Brian K. Vaughan", "Writer"), ("Rumiko Takahashi", "Writer and artist"),
            ("Marjorie Liu", "Writer"), ("George Pérez", "Artist"), ("Kelly Sue DeConnick", "Writer"),
            ("David Mazzucchelli", "Artist"), ("Christopher Priest", "Writer"), ("Jill Thompson", "Artist")
        ]
        let calendar = Calendar.current
        let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date(timeIntervalSince1970: 0)), to: date).day ?? 0
        let index = (offset % creators.count + creators.count) % creators.count
        let (name, role) = creators[index]
        let people = try await entities(.creators, search: name, fresh: fresh)
        guard let person = people.first(where: { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else {
            throw Failure.missingRelationship
        }
        update(person, role, [])
        var comics: [PanelPunkExternalComic] = []
        for page in 1...2 {
            let issues = try await creatorComics(person, page: page, fresh: fresh)
            comics = unique(comics + coveredSeries(issues.results))
            try Task.checkCancellation()
            update(person, role, comics)
            if comics.count >= 16 || issues.next == nil { break }
        }
        let biography: Entity = (try? await metron("creator/\(person.id)", fresh: fresh)) ?? person
        return (biography, role, comics)
    }
}


// MARK: - Pullbox release discovery
nonisolated struct PanelPunkPullboxInfo: Codable, Sendable {
    let displayTitle: String
    let week: String
    let locgIssueID: Int
    let locgSeriesID: Int?
    let locgURL: URL?
    let metronIssueID: Int?
    let comicVineIssueID: Int?
    let gcdIssueID: Int?
    let metronSeriesID: Int?
    let comicVineSeriesID: Int?
    let gcdSeriesID: Int?
    let price: String?
    let currency: String?
    let pulls: Int?
    let rating: Double?
    let variantCount: Int?
    let format: String
}

@MainActor enum PanelPunkPullbox {
    static let enabledKey = "ppPullboxReleasesEnabled"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    nonisolated struct Publisher: Codable, Sendable {
        let name: String
        let excluded: Bool?
    }
    nonisolated struct Series: Codable, Sendable {
        let title: String
        let locg_series_id: Int?
        let start_year: Int?
        let metron_series_id: Int?
        let comicvine_series_id: Int?
        let gcd_series_id: Int?
    }
    nonisolated struct Counts: Codable, Sendable { let pull: Int? }
    nonisolated struct FlexibleNumber: Codable, Sendable {
        let text: String
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let value = try? c.decode(String.self) { text = value }
            else if let value = try? c.decode(Double.self) { text = String(value) }
            else { throw DecodingError.typeMismatch(String.self, .init(codingPath: decoder.codingPath, debugDescription: "Expected string or number")) }
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(text)
        }
    }
    nonisolated struct Release: Codable, Sendable {
        let locg_issue_id: Int
        let locg_series_id: Int?
        let locg_url: URL?
        let metron_issue_id: Int?
        let comicvine_issue_id: Int?
        let gcd_issue_id: Int?
        let title: String
        let display_title: String?
        let issue_number: String?
        let price: FlexibleNumber?
        let currency: String?
        let store_date: String?
        let release_week_date: String?
        let cover_url: URL?
        let variant_count: Int?
        let community_rating: FlexibleNumber?
        let community_counts: Counts?
        let publisher: Publisher
        let series: Series?
    }
    nonisolated struct Entry: Codable, Sendable {
        let release: Release?
        init(from decoder: Decoder) throws { release = try? Release(from: decoder) }
        func encode(to encoder: Encoder) throws {
            if let release { try release.encode(to: encoder) }
            else { var c = encoder.singleValueContainer(); try c.encodeNil() }
        }
    }
    nonisolated struct Week: Codable, Sendable {
        let store_date: String
        let count: Int
        let last_updated: String?
        let issues: [Entry]
    }
    nonisolated struct Upcoming: Codable, Sendable {
        let weeks: [Week]
        let lookahead_weeks: Int?
    }

    private static var archiveURL: URL {
        PanelPunkMetron.cacheURL.deletingLastPathComponent().appendingPathComponent("PanelPunkPullboxWeeks.json")
    }
    private static var archive: [String: Week] = {
        (try? JSONDecoder().decode([String: Week].self, from: Data(contentsOf: archiveURL))) ?? [:]
    }()
    static func history() -> [PanelPunkExternalComic] {
        guard enabled else { return [] }
        return archive.keys.sorted().flatMap { key in archive[key].map { comics($0) } ?? [] }
    }
    private static func save(_ weeks: [Week]) {
        for week in weeks { archive[week.store_date] = week }
        for key in Array(archive.keys.sorted().dropLast(52)) { archive.removeValue(forKey: key) }
        try? FileManager.default.createDirectory(at: archiveURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(archive).write(to: archiveURL, options: .atomic)
    }
    private static var currentSession: (loaded: Date, week: Week)?
    private static var upcomingSession: (loaded: Date, weeks: [Week])?
    static func current() async throws -> Week {
        guard enabled else { throw URLError(.cancelled) }
        if let currentSession, Date().timeIntervalSince(currentSession.loaded) < 300 { return currentSession.week }
        let week: Week = try await PanelPunkDiscovery.cached("pullbox:current:v1", fresh: false) {
            let value: Week = try await request(upcoming: false)
            try validate(value)
            return value
        }
        save([week])
        currentSession = (Date(), week)
        return week
    }
    static func upcoming() async throws -> [Week] {
        guard enabled else { throw URLError(.cancelled) }
        if let upcomingSession, Date().timeIntervalSince(upcomingSession.loaded) < 300 { return upcomingSession.weeks }
        let response: Upcoming = try await PanelPunkDiscovery.cached("pullbox:upcoming:v1", fresh: false) {
            let value: Upcoming = try await request(upcoming: true)
            for week in value.weeks { try validate(week) }
            return value
        }
        save(response.weeks)
        upcomingSession = (Date(), response.weeks)
        return response.weeks
    }
    private static func validate(_ week: Week) throws {
        guard week.store_date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              week.count >= 0, week.count == 0 || week.issues.contains(where: { $0.release != nil }) else {
            throw NSError(domain: "Pullbox", code: 422, userInfo: [NSLocalizedDescriptionKey: "Pullbox returned an unusable release week."])
        }
    }
    private static func request<T: Decodable>(upcoming: Bool) async throws -> T {
        guard enabled else { throw NSError(domain: "Pullbox", code: 403, userInfo: [NSLocalizedDescriptionKey: "Enable Pullbox in Settings → Release Discovery."]) }
        let key = upcoming ? "ppPullboxNextUpcoming" : "ppPullboxNextCurrent"
        let sharedKey = "ppPullboxCooldown"
        let defaults = UserDefaults.standard
        let next = max(defaults.object(forKey: key) as? Date ?? .distantPast,
                       defaults.object(forKey: sharedKey) as? Date ?? .distantPast)
        guard next <= Date() else {
            throw NSError(domain: "Pullbox", code: 429, userInfo: [NSLocalizedDescriptionKey: "Pullbox refresh is deferred until \(next.formatted()). Cached weeks remain available."])
        }
        try Task.checkCancellation()
        defaults.set(Date(timeIntervalSinceNow: 3600), forKey: key)
        var components = URLComponents(string: "https://api.pullbox.app/api/v1/releases")!
        if upcoming { components.queryItems = [.init(name: "upcoming", value: "true")] }
        var req = URLRequest(url: components.url!, timeoutInterval: 15)
        req.setValue("PanelPunk/1.0 (release discovery)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 429 || http.statusCode == 503 {
            let header = http.value(forHTTPHeaderField: "Retry-After")
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            let seconds = header.flatMap(Double.init) ?? header.flatMap { formatter.date(from: $0)?.timeIntervalSinceNow } ?? 3600
            defaults.set(Date(timeIntervalSinceNow: max(3600, seconds.isFinite ? seconds : 3600)), forKey: sharedKey)
        }
        guard http.statusCode == 200 else { throw NSError(domain: "Pullbox HTTP", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Pullbox returned HTTP \(http.statusCode)."]) }
        let decoded = try JSONDecoder().decode(T.self, from: data)
        defaults.set(max(defaults.object(forKey: key) as? Date ?? .distantPast, Date(timeIntervalSinceNow: 86_400)), forKey: key)
        return decoded
    }
    static func comics(_ week: Week) -> [PanelPunkExternalComic] {
        PanelPunkDiscovery.unique(week.issues.compactMap { entry -> PanelPunkExternalComic? in
            guard let issue = entry.release, issue.publisher.excluded != true else { return nil }
            let title = issue.series?.title ?? issue.title
            let display = issue.display_title ?? issue.title
            let format = releaseFormat(display, issue: issue.issue_number)
            let info = PanelPunkPullboxInfo(displayTitle: display, week: week.store_date,
                locgIssueID: issue.locg_issue_id, locgSeriesID: issue.locg_series_id ?? issue.series?.locg_series_id,
                locgURL: issue.locg_url, metronIssueID: issue.metron_issue_id,
                comicVineIssueID: issue.comicvine_issue_id, gcdIssueID: issue.gcd_issue_id,
                metronSeriesID: issue.series?.metron_series_id, comicVineSeriesID: issue.series?.comicvine_series_id,
                gcdSeriesID: issue.series?.gcd_series_id, price: issue.price?.text, currency: issue.currency,
                pulls: issue.community_counts?.pull, rating: issue.community_rating.flatMap { Double($0.text) },
                variantCount: issue.variant_count, format: format)
            return PanelPunkExternalComic(id: "pullbox:issue:\(issue.locg_issue_id)", title: title,
                seriesTitle: title, seriesID: info.locgSeriesID.map { "pullbox:series:\($0)" },
                year: issue.series?.start_year, issue: issue.issue_number, tradePaperback: format == "TPBs" ? true : nil,
                date: issue.store_date ?? week.store_date, cover: issue.cover_url,
                publisher: issue.publisher.name, pullbox: info)
        })
    }
    nonisolated static func releaseFormat(_ display: String, issue: String?) -> String {
        let text = display.lowercased()
        if text.range(of: #"\b(?:tpb|trade paperback)\b"#, options: .regularExpression) != nil { return "TPBs" }
        if text.range(of: #"\b(?:graphic novel|hardcover|omnibus|hc|gn)\b"#, options: .regularExpression) != nil { return "Collected editions" }
        if let issue, !issue.isEmpty, text.contains("#") { return "Issues" }
        return "Unclassified"
    }
    static func popularityOrder(_ lhs: PanelPunkExternalComic, _ rhs: PanelPunkExternalComic) -> Bool {
        let a = lhs.pullbox?.pulls ?? 0, b = rhs.pullbox?.pulls ?? 0
        if a != b { return a > b }
        return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
    }
#if !os(tvOS)
    static func libraryMatches(_ comics: [PanelPunkExternalComic], library: [Manga]) -> Set<String> {
        func key(_ title: String) -> String {
            let folded = ComicMigrationMatch(title).title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            var words = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            if words.first == "the" { words.removeFirst() }
            return words.joined()
        }
        func publisherKey(_ title: String) -> String {
            key(title.replacingOccurrences(of: " comics", with: "", options: .caseInsensitive))
        }
        let byTitle = Dictionary(grouping: library) { key($0.title) }
        let metronIDs = Set(library.compactMap { PanelPunkMetron.cache[PanelPunkMetron.key($0)]?.series?.id })
        let cvIDs = Set(library.compactMap { PanelPunkArtwork.metadata[PanelPunkMetron.key($0)]?.volume?.id })
        return Set(comics.compactMap { comic -> String? in
            if let id = comic.pullbox?.metronSeriesID, metronIDs.contains(id) { return comic.id }
            if let id = comic.pullbox?.comicVineSeriesID, cvIDs.contains(id) { return comic.id }
            let candidates = byTitle[key(comic.searchTitle)] ?? []
            let compatible = candidates.filter { manga in
                let year = ComicMigrationMatch(manga.title).year.flatMap(Int.init)
                    ?? PanelPunkMetron.publicationYear(manga).flatMap { Int($0.prefix(4)) }
                if let a = comic.year, let b = year, a != b { return false }
                let publishers = PanelPunkMetron.publishers(manga)
                if let publisher = comic.publisher, !publishers.isEmpty,
                   !publishers.contains(where: { publisherKey($0) == publisherKey(publisher) }) { return false }
                return true
            }
            // Missing years are common. Do not guess when multiple editions are possible.
            return compatible.count == 1 ? comic.id : nil
        })
    }
#endif
}


// MARK: - Metadata provider credentials and protected requests

@MainActor enum PanelPunkProviderSecrets {
    static func query(_ provider: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "PanelPunk.Metadata." + provider,
         kSecAttrAccount as String: "token"]
    }
    static func read(_ provider: String) -> String {
        var q = query(provider)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func save(_ provider: String, token: String) -> Bool {
        let q = query(provider)
        let data = Data(token.utf8)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var new = q
        new[kSecValueData as String] = data
        new[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(new as CFDictionary, nil) == errSecSuccess
    }
    static func remove(_ provider: String) { SecItemDelete(query(provider) as CFDictionary) }
}

@MainActor enum PanelPunkProviderHTTP {
    static func get<T: Codable>(_ provider: String, url: URL, token: String, scheme: String,
                                fresh: Bool = false, interval: TimeInterval = 3) async throws -> T {
        let fingerprint = SHA256.hash(data: Data(token.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let key = provider + ":" + fingerprint + ":" + url.absoluteString
        return try await PanelPunkDiscovery.cached(key, fresh: fresh) {
            let defaults = UserDefaults.standard
            let cooldownKey = "ppProviderCooldown." + provider
            let requestsKey = "ppProviderRequests." + provider
            let now = Date()
            let cooldown = defaults.object(forKey: cooldownKey) as? Date ?? .distantPast
            guard cooldown <= now else {
                throw NSError(domain: provider, code: 429, userInfo: [NSLocalizedDescriptionKey: "Provider cooling down until \(cooldown.formatted())."])
            }
            // Conservative shared client limits below the published free allowance.
            var times = (defaults.array(forKey: requestsKey) as? [Double] ?? []).filter { $0 > now.timeIntervalSince1970 - 86_400 }
            let perHour = times.filter { $0 > now.timeIntervalSince1970 - 3600 }
            let perMinute = times.filter { $0 > now.timeIntervalSince1970 - 60 }
            let hourly = provider == "verse" ? 240 : (token.isEmpty ? 25 : 240)
            let daily = provider == "verse" ? 3500 : (token.isEmpty ? 500 : 1800)
            guard times.count < daily, perHour.count < hourly, perMinute.count < 20 else {
                throw NSError(domain: provider, code: 429, userInfo: [NSLocalizedDescriptionKey: "Local request budget reached. Cached results remain available."])
            }
            if let last = times.last, now.timeIntervalSince1970 - last < interval {
                try await Task.sleep(for: .seconds(interval - (now.timeIntervalSince1970 - last)))
            }
            try Task.checkCancellation()
            // Serialize the final reservation after any suspension.
            let latest = defaults.array(forKey: requestsKey) as? [Double] ?? []
            if let last = latest.last, Date().timeIntervalSince1970 - last < interval {
                throw NSError(domain: provider, code: 429, userInfo: [NSLocalizedDescriptionKey: "Another metadata request is running. Try again shortly."])
            }
            let activeCooldown = defaults.object(forKey: cooldownKey) as? Date ?? .distantPast
            guard activeCooldown <= Date() else { throw NSError(domain: provider, code: 429) }
            times = latest.filter { $0 > Date().timeIntervalSince1970 - 86_400 }
            times.append(Date().timeIntervalSince1970)
            defaults.set(times, forKey: requestsKey)
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("PanelPunk/1.0 (personal comic metadata)", forHTTPHeaderField: "User-Agent")
            if !token.isEmpty { request.setValue(scheme + " " + token, forHTTPHeaderField: "Authorization") }
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 429 || http.statusCode == 503 {
                let value = http.value(forHTTPHeaderField: "Retry-After")
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
                let wait = value.flatMap(Double.init) ?? value.flatMap { formatter.date(from: $0)?.timeIntervalSinceNow } ?? 60
                defaults.set(Date(timeIntervalSinceNow: max(60, wait.isFinite ? wait : 60)), forKey: cooldownKey)
            }
            guard http.statusCode == 200 else {
                throw NSError(domain: provider, code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Provider returned HTTP \(http.statusCode)."])
            }
            return try JSONDecoder().decode(T.self, from: data)
        }
    }
}

@MainActor enum PanelPunkVerse {
    static let preference = "ppVersePrimary"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: preference) && !PanelPunkProviderSecrets.read("verse").isEmpty }
    nonisolated struct Images: Codable, Sendable {
        let cover_sm: String?
        let cover_md: String?
        let cover_lg: String?
        let tile_sm: String?
        let profile_md: String?
        let full_lg: String?
        var url: URL? { (cover_lg ?? full_lg ?? cover_md ?? profile_md ?? cover_sm ?? tile_sm).flatMap(URL.init(string:)) }
    }
    nonisolated struct Name: Codable, Sendable, Identifiable {
        let id: Int
        let name: String?
        let description: String?
        let biography: String?
        let image_url: String?
        let photo_url: String?
        let cover_url: String?
        let images: Images?
        var label: String { name ?? "Unnamed record" }
        var cover: URL? { images?.url ?? (image_url ?? photo_url ?? cover_url).flatMap(URL.init(string:)) }
    }
    nonisolated struct Series: Codable, Sendable {
        let id: Int
        let name: String?
        let start_year: Int?
        let end_year: Int?
        let publisher_name: String?
        let cached_issues_count: Int?
    }
    nonisolated struct Issue: Codable, Sendable, Identifiable {
        let id: Int
        let series_id: Int?
        let name: String?
        let issue_number: String?
        let solicitation: String?
        let release_date: String?
        let cover_date: String?
        let cover_url: String?
        let images: Images?
        let series: Series?
        let min_age: Int?
        let is_nsfw: Bool?
        var comic: PanelPunkExternalComic {
            let title = series?.name ?? name ?? "Issue"
            return PanelPunkExternalComic(id: "verse:issue:\(id)", title: title, seriesTitle: series?.name,
                seriesID: (series?.id ?? series_id).map { "verse:series:\($0)" },
                year: series?.start_year, yearEnd: series?.end_year, issue: issue_number,
                date: release_date ?? cover_date, cover: images?.url ?? cover_url.flatMap(URL.init(string:)),
                summary: solicitation, publisher: series?.publisher_name, issueCount: series?.cached_issues_count)
        }
    }
    nonisolated struct Variant: Codable, Sendable, Identifiable {
        let id: Int
        let variant_name: String?
        let cover_url: String?
        let images: Images?
        var cover: URL? { images?.url ?? cover_url.flatMap(URL.init(string:)) }
    }
    nonisolated struct Reason: Codable, Sendable, Identifiable {
        let id: Int
        let name: String?
        let category: String?
        let description: String?
        let notes: String?
    }
    nonisolated struct Envelope<T: Codable>: Codable { let data: T; let meta: PageMeta? }
    nonisolated struct PageMeta: Codable { let current_page: Int?; let last_page: Int?; let total: Int? }
    static func request<T: Codable>(_ path: String, query: [URLQueryItem] = [], fresh: Bool = false) async throws -> T {
        let result: Envelope<T> = try await envelope(path, query: query, fresh: fresh)
        return result.data
    }
    static func envelope<T: Codable>(_ path: String, query: [URLQueryItem] = [], fresh: Bool = false) async throws -> Envelope<T> {
        let token = PanelPunkProviderSecrets.read("verse")
        guard !token.isEmpty else { throw NSError(domain: "VerseDB", code: 401, userInfo: [NSLocalizedDescriptionKey: "Add your VerseDB API token in Metadata Providers."]) }
        var components = URLComponents(string: "https://versedb.com/api/v1/" + path)!
        if !query.isEmpty { components.queryItems = query }
        let envelope: Envelope<T> = try await PanelPunkProviderHTTP.get("verse", url: components.url!, token: token, scheme: "Bearer", fresh: fresh)
        return envelope
    }
    static func namePage(_ path: String, query: String, page: Int, fresh: Bool = false) async throws -> Envelope<[Name]> {
        var params = [URLQueryItem(name: "page", value: String(page)), .init(name: "limit", value: "40")]
        if !query.isEmpty { params.append(.init(name: "q", value: query)) }
        return try await envelope(path, query: params, fresh: fresh)
    }
    static func names(_ path: String, query: String, page: Int) async throws -> [Name] {
        var params = [URLQueryItem(name: "page", value: String(page)), .init(name: "limit", value: "20")]
        if !query.isEmpty { params.append(.init(name: "q", value: query)) }
        return try await request(path, query: params)
    }
    static func issuePage(path: String = "issues", query: String = "", page: Int = 1, keyOnly: Bool = false, fresh: Bool = false) async throws -> ([PanelPunkExternalComic], PageMeta?, Int) {
        var params = [URLQueryItem(name: "page", value: String(page)), .init(name: "limit", value: "20"), .init(name: "include", value: "series")]
        if keyOnly { params.append(.init(name: "key_issues_only", value: "true")) }
        if !query.isEmpty { params.append(.init(name: "q", value: query)) }
        let response: Envelope<[Issue]> = try await envelope(path, query: params, fresh: fresh)
        let records = response.data
        let safe = SafeMode.filter
        return (records.filter { !safe.isOn || ($0.is_nsfw == false && ($0.min_age ?? 0) < 18) }.map(\.comic), response.meta, records.count)
    }
    static func issues(path: String = "issues", query: String = "", page: Int = 1, keyOnly: Bool = false) async throws -> [PanelPunkExternalComic] {
        let response = try await issuePage(path: path, query: query, page: page, keyOnly: keyOnly)
        return response.0
    }
    static func issue(_ id: Int) async throws -> Issue { try await request("issues/\(id)") }
}

// MARK: - Grand Comics Database offline index
nonisolated struct PanelPunkGCDSeries: Identifiable, Sendable {
    let id: Int
    let name: String
    let year: Int?
    let end: Int?
    let publisher: String?
    let count: Int?
    var comic: PanelPunkExternalComic {
        PanelPunkExternalComic(id: "gcd:series:\(id)", title: name, seriesTitle: name, year: year,
                               yearEnd: end, publisher: publisher, issueCount: count)
    }
}
nonisolated struct PanelPunkGCDIssue: Identifiable, Sendable {
    let id: Int
    let number: String
    let date: String?
}
nonisolated struct PanelPunkGCDBond: Identifiable, Sendable {
    let series: PanelPunkGCDSeries
    let type: String
    let direction: String
    var id: String { "\(series.id):\(type):\(direction)" }
}
nonisolated enum PanelPunkGCD {
    static let manifestURL = URL(string: "https://raw.githubusercontent.com/heisehis/paperbunkr-gcd-data/main/gcd-data.json")!
    nonisolated struct Manifest: Decodable, Sendable {
        let dumpDate: String
        let url: URL
        let sha256: String
        let sizeBytes: Int
        let schemaVersion: Int
    }
    static var dumpDate: String {
        (try? database().read { db in try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'dump_date'") }) ?? "Unknown"
    }
    static var file: URL {
        #if os(tvOS)
        let root = URL.cachesDirectory
        #else
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        return root.appendingPathComponent("PanelPunkGCD", isDirectory: true).appendingPathComponent("gcd.sqlite")
    }
    static var installed: Bool { FileManager.default.fileExists(atPath: file.path) }
    static func error(_ message: String) -> NSError {
        NSError(domain: "Grand Comics Database", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    static func install() async throws {
        let (manifestData, manifestResponse) = try await URLSession.shared.data(from: manifestURL)
        guard let manifestHTTP = manifestResponse as? HTTPURLResponse, manifestHTTP.statusCode == 200 else { throw URLError(.badServerResponse) }
        let manifest = try JSONDecoder().decode(Manifest.self, from: manifestData)
        guard manifest.schemaVersion == 1, manifest.sizeBytes > 0, manifest.sizeBytes < 100_000_000,
              manifest.dumpDate.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              manifest.sha256.range(of: #"^[a-fA-F0-9]{64}$"#, options: .regularExpression) != nil,
              manifest.url.scheme == "https", manifest.url.host == "github.com",
              manifest.url.path == "/heisehis/paperbunkr-gcd-data/releases/download/gcd-\(manifest.dumpDate)/gcd-\(manifest.dumpDate).zip" else {
            throw error("Unsupported or invalid GCD data manifest.")
        }
        let (temporary, downloadResponse) = try await URLSession.shared.download(from: manifest.url)
        guard let downloadHTTP = downloadResponse as? HTTPURLResponse, downloadHTTP.statusCode == 200 else { throw URLError(.badServerResponse) }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        let data = try Data(contentsOf: temporary, options: .alwaysMapped)
        guard data.count == manifest.sizeBytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == manifest.sha256.lowercased() else {
            throw error("Database download failed checksum verification.")
        }
        let zip = try ZipArchive(url: temporary)
        guard let entry = zip.files.first(where: { $0.path == "gcd.sqlite" }), entry.uncompressedSize < 150_000_000 else {
            throw error("Unexpected database archive.")
        }
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: staging) }
        try zip.contents(of: entry).write(to: staging, options: .atomic)
        var configuration = Configuration()
        configuration.readonly = true
        do {
            let db = try DatabaseQueue(path: staging.path, configuration: configuration)
            let valid = try await db.read { database in
                let version = try String.fetchOne(database, sql: "SELECT value FROM meta WHERE key = 'schema_version'")
                let date = try String.fetchOne(database, sql: "SELECT value FROM meta WHERE key = 'dump_date'")
                return version == "1" && date == manifest.dumpDate
            }
            guard valid else { throw error("Unsupported offline database schema.") }
        }
        try Task.checkCancellation()
        if installed { _ = try FileManager.default.replaceItemAt(file, withItemAt: staging) }
        else { try FileManager.default.moveItem(at: staging, to: file) }
        var folderURL = folder
        var resource = URLResourceValues()
        resource.isExcludedFromBackup = true
        try? folderURL.setResourceValues(resource)
    }
    static func remove() throws { if installed { try FileManager.default.removeItem(at: file) } }
    static func database() throws -> DatabaseQueue {
        guard installed else { throw error("Download the offline comic database in Metadata Providers.") }
        var config = Configuration()
        config.readonly = true
        return try DatabaseQueue(path: file.path, configuration: config)
    }
    static func series(_ row: Row) -> PanelPunkGCDSeries {
        PanelPunkGCDSeries(id: row["id"], name: row["name"], year: row["year_began"],
                           end: row["year_ended"], publisher: row["publisher"], count: row["issue_count"])
    }
    static func search(_ query: String, page: Int = 1) throws -> [PanelPunkGCDSeries] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2 else { return [] }
        let literal = term.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        return try database().read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM series WHERE name LIKE ? ESCAPE '\\' COLLATE NOCASE ORDER BY name, year_began LIMIT 50 OFFSET ?",
                             arguments: [literal + "%", max(0, page - 1) * 50]).map(series)
        }
    }
    static func issues(_ id: Int) throws -> [PanelPunkGCDIssue] {
        try database().read { db in
            try Row.fetchAll(db, sql: "SELECT id, number, key_date, on_sale_date FROM issue WHERE series_id = ? ORDER BY COALESCE(on_sale_date,key_date), id", arguments: [id])
                .map { row in
                    let sale: String? = row["on_sale_date"]
                    let key: String? = row["key_date"]
                    return PanelPunkGCDIssue(id: row["id"], number: row["number"], date: sale ?? key)
                }
        }
    }
    static func bonds(_ id: Int) throws -> [PanelPunkGCDBond] {
        try database().read { db in
            let sql = """
                SELECT s.*, b.bond_type, 'Previous' AS direction FROM series_bond b JOIN series s ON s.id=b.origin_id WHERE b.target_id=?
                UNION ALL
                SELECT s.*, b.bond_type, 'Next' AS direction FROM series_bond b JOIN series s ON s.id=b.target_id WHERE b.origin_id=?
                """
            return try Row.fetchAll(db, sql: sql, arguments: [id, id]).map { row in
                PanelPunkGCDBond(series: series(row), type: row["bond_type"], direction: row["direction"])
            }
        }
    }
    // Use the extract's indexed normalization to find all candidates, then
    // require a complete compatible title and an unambiguous publication.
    private static func nameKey(_ title: String) -> String {
        title.replacingOccurrences(of: #"[^a-z0-9]|\bthe\b|\band\b"#, with: "", options: [.regularExpression, .caseInsensitive]).lowercased()
    }
    static func match(_ title: String, year: Int?, in db: Database) throws -> PanelPunkGCDSeries? {
        let matcher = ComicMigrationMatch(title)
        let key = nameKey(matcher.title)
        guard !key.isEmpty else { return nil }
        let candidates = try Row.fetchAll(db, sql: "SELECT * FROM series WHERE name_key = ?", arguments: [key]).map(series)
        let exact = candidates.filter { candidate in
            matcher.hasCompatibleTitle(in: [candidate.name]) && (year == nil || candidate.year == year)
        }
        return exact.count == 1 ? exact.first : nil
    }
    static func match(_ title: String, year: Int?) throws -> PanelPunkGCDSeries? {
        try database().read { db in try match(title, year: year, in: db) }
    }
#if !os(tvOS)
    static func duplicateKeys(_ titles: [Manga]) throws -> [String: Int] {
        guard installed else { return [:] }
        return try database().read { db in
            var result: [String: Int] = [:]
            for title in titles {
                try Task.checkCancellation()
                let year = ComicMigrationMatch(title.title).year.flatMap(Int.init)
                if let matched = try match(title.title, year: year, in: db) { result[title.id] = matched.id }
            }
            return result
        }
    }
#endif
    nonisolated struct Online: Codable, Sendable {
        let id: Int
        let number: String?
        let cover_url: String?
        let on_sale_date: String?
        let key_date: String?
        let stories: [Story]?
    }
    nonisolated struct Story: Codable, Sendable {
        let title: String?
        let synopsis: String?
        let script: [String]?
        let pencils: [String]?
        let inks: [String]?
        let colors: [String]?
        let letters: [String]?
    }
    @MainActor static func onlineIssue(_ id: Int, fallback: PanelPunkExternalComic, fresh: Bool = false) async throws -> PanelPunkExternalComic {
        let token = PanelPunkProviderSecrets.read("gcd")
        let record: Online = try await PanelPunkProviderHTTP.get("gcd", url: URL(string: "https://www.comics.org/api/v2/issues/\(id)/")!,
            token: token, scheme: "Token", fresh: fresh, interval: 5)
        var comic = fallback
        if let cover = record.cover_url, !cover.isEmpty, let url = URL(string: cover), url.scheme == "https" { comic.cover = url }
        comic.date = record.on_sale_date ?? record.key_date ?? comic.date
        comic.issue = record.number ?? comic.issue
        let stories = record.stories ?? []
        let synopses = stories.compactMap { story -> String? in
            guard let summary = story.synopsis, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            if let title = story.title, !title.isEmpty { return title + "\n" + summary }
            return summary
        }
        if !synopses.isEmpty { comic.summary = synopses.joined(separator: "\n\n") }
        var credits: [String] = []
        for story in stories {
            let roles = [("Writer", story.script), ("Pencils", story.pencils), ("Inks", story.inks), ("Colors", story.colors), ("Letters", story.letters)]
            for (role, names) in roles {
                for name in names ?? [] where !name.isEmpty {
                    let value = role + ": " + name
                    if !credits.contains(value) { credits.append(value) }
                }
            }
        }
        if !credits.isEmpty { comic.credits = credits; comic.creditScope = "Story credits · GCD" }
        return comic
    }
}
