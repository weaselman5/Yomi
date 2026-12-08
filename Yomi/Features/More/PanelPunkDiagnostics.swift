import SwiftUI

struct PanelPunkDiagnostics: View {
    private enum Check: String, CaseIterable, Identifiable {
        case comicVine = "Comic Vine connection"
        case metron = "Metron connection"
        case logos = "Logo Comics connection"
        case releases = "New Releases"
        case popular = "Popular reading-source feeds"
        case bibliography = "Creator bibliographies"
        case characters = "Characters"
        case teams = "Teams"
        case locations = "Locations"
        case imprints = "Imprints"
        case arcs = "Story Arcs"
        case related = "Related comics"
        case sources = "Reading-source matching"

        var id: String { rawValue }
    }

    private struct Result {
        let success: Bool
        let text: String
    }

    @State private var pending: [Check] = []
    @State private var active: Check?
    @State private var results: [Check: Result] = [:]
    @State private var runID = UUID()
    @State private var running = false

    var body: some View {
        List {
            Section {
                Button("Run All Tests") { start(Check.allCases) }.disabled(running)
                if running {
                    Button("Cancel") {
                        pending = []
                        running = false
                        active = nil
                        runID = UUID()
                    }
                }
            }
            ForEach(Check.allCases) { check in
                VStack(alignment: .leading, spacing: 6) {
                    Button(check.rawValue) { start([check]) }.disabled(running)
                    if active == check { ProgressView("Testing…") }
                    if let result = results[check] {
                        Label(result.text, systemImage: result.success ? "checkmark.circle" : "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(result.success ? Color.secondary : Color.red)
                    }
                }
            }
        }
        .navigationTitle("API Diagnostics")
        .task(id: runID) {
            let current = runID
            for check in pending {
                guard !Task.isCancelled, current == runID else { return }
                active = check
                let result = await run(check)
                guard !Task.isCancelled, current == runID else { return }
                results[check] = result
            }
            if current == runID {
                active = nil
                pending = []
                running = false
            }
        }
        .onDisappear {
            pending = []
            active = nil
            running = false
            runID = UUID()
        }
    }

    private func start(_ checks: [Check]) {
        for check in checks { results.removeValue(forKey: check) }
        pending = checks
        running = true
        runID = UUID()
    }

    private func run(_ check: Check) async -> Result {
        let start = Date()
        do {
            let findings = try await execute(check)
            let elapsed = Date().timeIntervalSince(start).formatted(.number.precision(.fractionLength(2)))
            let status = findings.count > 0 ? "Success" : "No results"
            let message = [status, findings.http, "\(findings.count) results", "\(elapsed) s", findings.note]
                .compactMap { $0 }.joined(separator: " · ")
            return Result(success: findings.count > 0, text: message)
        } catch {
            let elapsed = Date().timeIntervalSince(start).formatted(.number.precision(.fractionLength(2)))
            let failure = error as NSError
            let status = ["Metron", "Comic Vine HTTP", "Logo Comics"].contains(failure.domain) ? "HTTP \(failure.code) · " : ""
            let rateLimit = failure.code == 429 ? "Rate limit reached. Retry after the service cooldown." : failure.localizedDescription
            return Result(success: false, text: "Failed · \(status)\(elapsed) s · \(rateLimit)")
        }
    }

    private struct Findings {
        let count: Int
        var http: String? = nil
        var note: String? = nil
    }

    private func execute(_ check: Check) async throws -> Findings {
        switch check {
        case .comicVine:
            let records = try await PanelPunkDiscovery.cvList("volumes", [
                .init(name: "field_list", value: "id,name"), .init(name: "limit", value: "1")
            ], fresh: true)
            return Findings(count: records.count, http: "HTTP 200", note: "\(records.filter { $0.name == nil }.count) missing titles")
        case .metron:
            let records = try await PanelPunkDiscovery.entities(.creators, fresh: true)
            return Findings(count: records.count, http: "HTTP 200")
        case .logos:
            let result = try await PanelPunkLogoComics.test()
            return Findings(count: result, http: "HTTP 200", note: "Catalog response decoded")
        case .releases:
            return coverFindings(try await PanelPunkDiscovery.releases(fresh: true), http: "HTTP 200")
        case .popular:
            return coverFindings(try await PanelPunkDiscovery.popular(fresh: true))
        case .bibliography:
            let creators = try await PanelPunkDiscovery.entities(.creators, search: "Jack Kirby", fresh: true)
            guard let creator = creators.first(where: { $0.name == "Jack Kirby" }) else { throw PanelPunkDiscovery.Failure.missingRelationship }
            let records = try await PanelPunkDiscovery.bibliography(.creators, entity: creator, fresh: true)
            return Findings(count: records.count, http: "HTTP 200", note: "\(records.filter { $0.year == nil }.count) missing years")
        case .characters: return try await directory(.characters, sample: "Batman")
        case .teams: return try await directory(.teams, sample: "Avengers")
        case .locations: return try await directory(.locations, sample: "Gotham City")
        case .imprints: return try await directory(.imprints, sample: "Vertigo")
        case .arcs: return try await directory(.arcs, sample: "Civil War")
        case .related:
            let item = try MangaQueries.fetchLibrary().first ?? PanelPunkDiscovery.diagnosticComic
            return coverFindings(try await PanelPunkDiscovery.recommended(item, fresh: true))
        case .sources:
            let comic = PanelPunkDiscovery.essentials[0]
            let matches = try await PanelPunkDiscovery.sourceMatches(comic)
            return Findings(count: matches.count, note: "\(Set(matches.map(\.sourceId)).count) matching sources")
        }
    }

    private func directory(_ kind: PanelPunkDiscovery.Directory, sample: String) async throws -> Findings {
        let entities = try await PanelPunkDiscovery.entities(kind, search: sample, fresh: true)
        guard let entity = entities.first(where: { $0.name.localizedCaseInsensitiveCompare(sample) == .orderedSame }) ?? entities.first else {
            return Findings(count: 0, http: "HTTP 200", note: "No directory entries for \(sample)")
        }
        let comics = try await PanelPunkDiscovery.bibliography(kind, entity: entity, fresh: true)
        return Findings(count: comics.count, http: "HTTP 200", note: "Linked comics for \(entity.name)")
    }

    private func coverFindings(_ comics: [PanelPunkExternalComic], http: String? = nil) -> Findings {
        Findings(count: comics.count, http: http, note: "\(comics.filter { $0.cover == nil }.count) missing covers")
    }
}

private extension PanelPunkDiscovery {
    static var diagnosticComic: Manga {
        Manga(id: "", path: "", sourceId: "", title: "Watchmen (1986)", coverURL: nil, summary: nil,
              author: nil, artist: nil, status: .unknown, genres: [], inLibrary: false, isLocal: false,
              lastReadAt: nil, lastUpdatedAt: nil, readingSeconds: 0)
    }
}
