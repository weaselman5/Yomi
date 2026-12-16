import SwiftUI

struct TVRelated: View {
    let title: String
    let profile: TVProfile?
    let info: PanelPunkExternalComic?
    let collection: TVCollection
    let catalog: [TVComic]
    let source: TVComicSource
    @State private var items: [TVComic] = []
    @State private var loading = true

    #if targetEnvironment(simulator)
    @FocusState private var sampleSelection: String?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TVCaption(title: "You May Also Like", symbol: "sparkles")
            if items.isEmpty {
                if loading { ProgressView() }
                else { Text("No related comics available yet.").font(TVType.metadata).foregroundStyle(.secondary) }
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 20) {
                        ForEach(items) { item in
                            TVPoster(comic: item, source: source)
                                #if targetEnvironment(simulator)
                                .focused($sampleSelection, equals: item.id)
                                #endif
                        }
                    }.padding(12)
                }.scrollIndicators(.hidden).frame(height: 370).focusSection()
            }
        }
        .task(id: [title, info?.id, profile?.writer, profile?.publisher, profile?.genres.joined(), String(catalog.count)].compactMap { $0 }.joined(separator: "|")) {
            let pool = collection.all + catalog
            let local = await Task.detached(priority: .utility) { [profile, title, collection] in
                Self.ranked(title: title, profile: profile, collection: collection, pool: pool)
            }.value
            guard !Task.isCancelled else { return }
            items = Self.distinct(title, local + catalog)
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-shelves") {
                try? await Task.sleep(for: .seconds(1))
                sampleSelection = items.first?.id
            }
            #endif
            let additions = await PanelPunkDiscovery.relatedBooks(info)
            guard !Task.isCancelled else { return }
            items = Self.distinct(title, local + additions + catalog)
            loading = false
        }
    }

    nonisolated private static func key(_ title: String) -> String {
        title.lowercased().replacingOccurrences(of: #"\s*\((?:19|20)\d\d[^)]*\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
    nonisolated static func distinct(_ title: String, _ candidates: [TVComic]) -> [TVComic] {
        var seen = Set([key(title)])
        var ids = Set<String>()
        var result: [TVComic] = []
        for comic in candidates where comic.hub == nil {
            let name = key(comic.external?.searchTitle ?? comic.title)
            if seen.insert(name).inserted && ids.insert(comic.id).inserted { result.append(comic) }
            if result.count == 16 { break }
        }
        return result
    }
    // Match iPad weighting, with a title hint for source listings without credits.
    nonisolated static func ranked(title: String, profile: TVProfile?, collection: TVCollection, pool: [TVComic]) -> [TVComic] {
        func people(_ value: TVProfile?) -> Set<String> {
            Set([value?.writer, value?.artist].compactMap { $0?.lowercased() }
                .flatMap { $0.components(separatedBy: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        }
        func genres(_ value: TVProfile?) -> Set<String> {
            Set((value?.genres ?? []).map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
                .filter { !["comic","comics",""].contains($0) })
        }
        func words(_ value: String) -> Set<String> {
            Set(value.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { $0.count > 3 })
        }
        let authors = people(profile), tags = genres(profile), terms = words(title)
        var scores: [(Int,TVComic)] = []
        for item in pool {
            let other = collection.profiles?[item.id]
            var score = 10 * authors.intersection(people(other)).count
            score += 2 * tags.intersection(genres(other)).count
            if let publisher = profile?.publisher, publisher == other?.publisher { score += 1 }
            score += 3 * terms.intersection(words(item.title)).count
            if score > 0 { scores.append((score,item)) }
        }
        return scores.sorted { $0.0 > $1.0 }.map(\.1)
    }
}

struct TVDetailBackground: View {
    let cover: String?
    let source: TVComicSource
    var id: String?
    var body: some View {
        ZStack {
            Color.black
            TVArtwork(path: cover, source: source, fill: true, comicID: id)
                .scaleEffect(1.18).blur(radius: 100).opacity(0.45)
            LinearGradient(colors: [.black, .black.opacity(0.18)], startPoint: .top, endPoint: .bottom)
        }.ignoresSafeArea().allowsHitTesting(false)
    }
}
