#if targetEnvironment(simulator)
import SwiftUI
import CryptoKit

// The fixture is produced by exercising the actual bundled browser importer.
struct TVParityCheck: View {
    @StateObject private var feeds = TVFeeds()
    @State private var result = "Checking…"
    var body: some View {
        TVProviderSettings(feeds: feeds)
            .overlay(alignment: .bottom) { Text(result).padding().background(.black) }
            .preferredColorScheme(.dark)
            .task {
                do { try await verify(); result = "PASS transfer, library, providers and rows" }
                catch { result = "FAIL " + String(describing: error) }
                try? result.write(to: URL.temporaryDirectory.appendingPathComponent("parity.txt"), atomically: true, encoding: .utf8)
            }
    }

    @MainActor private func verify() async throws {
        let file = URL.temporaryDirectory.appendingPathComponent("fixture.json")
        struct Envelope: Decodable { let key, sealed: Data }
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: file))
        let box = try ChaChaPoly.SealedBox(combined: envelope.sealed)
        let input = try ChaChaPoly.open(box, using: SymmetricKey(data: envelope.key))
        let backup = try JSONDecoder().decode(TVBackup.self, from: input)
        var library: [String: TVCollection] = [:]
        let a = backup.merge(into: &library, mode: .guided)
        let key = "local-batcave"
        guard a.0 == 2, a.1 == 1, let first = library[key]?.progress.first,
              library[key]?.bookmarks?.values.first?.issue.path == "/story/2",
              library[key]?.progress.count == 1,
              first.issue.path == "/story/1", first.progress.page == 5, first.progress.mode == .guided,
              library[key]?.categories["Drama"]?.contains(first.comic.id) == true,
              library[key]?.recentlyAdded == [first.comic],
              library["local-xoxocomics"]?.recentlyAdded.isEmpty == true,
              library["local-xoxocomics"]?.books.count == 1 else { throw Check.mapping }
        // Issue previews use page zero. A resumed page must never alias the issue
        // preview, another source, or the following page prefetched by the reader.
        let previewSource = TVComicSource(local: .batcave)
        let savedKey = first.previewKey(previewSource)
        let fixturePage = TVComicPage(id: "saved", url: ReaderCheck.url)
        let readerCache = TVReaderCache.shared
        _ = try await readerCache.image(fixturePage, source: previewSource)
        readerCache.remember(fixturePage, for: savedKey)
        var following = first
        following.progress.page += 1
        guard savedKey != following.previewKey(previewSource),
              savedKey != first.previewKey(TVComicSource(local: .xoxocomics)),
              savedKey != TVIssueCache.key(first.issue, comic: first.comic, source: previewSource, page: 0),
              let preview = await TVIssueCache.shared.image(first.issue, comic: first.comic, source: previewSource, index: first.progress.page),
              preview.size.height > preview.size.width, preview.size.height <= 510 else { throw Check.artwork }
        library[key]?.progress[0].progress.page = 10
        library[key]?.favorites = [first.comic]
        let b = backup.merge(into: &library, mode: .full)
        let stored = try JSONEncoder().encode(library)
        let roundTrip = try JSONDecoder().decode([String: TVCollection].self, from: stored)
        guard b.1 == 0, roundTrip[key]?.recentlyAdded == [first.comic], roundTrip[key]?.progress.first?.progress.page == 10,
              roundTrip[key]?.bookmarks?.count == 1, roundTrip[key]?.favorites.count == 1, roundTrip[key]?.all.count == 1 else { throw Check.merge }
        var sample = first
        sample.importedFraction = 0.42
        let next = TVComic(.init(id: 111, title: "Other title", thumbnailUrl: nil, url: nil), sourceID: first.comic.sourceID)
        let profile = TVProfile(writer: "Example", artist: nil, publisher: nil, genres: ["Mystery"])
        var collection = TVCollection()
        collection.profiles = [next.id:profile]
        let books = TVRelated.ranked(title: first.comic.title, profile: profile, collection: collection, pool: [first.comic,next])
        guard abs(sample.fraction - 0.42) < 0.001, sample.issue.issueLabel == "#1",
              books.first?.id == next.id, TVRelated.distinct(first.comic.title, [first.comic,next,next]).count == 1 else { throw Check.artwork }
        collection.books = [first.comic, next]
        collection.saved = [next]
        collection.progress = [first, sample]
        collection.categories["History"] = [next.id]
        let menu = TVLibrarySection.directory(collection)
        let choices = menu.first { $0.id == "roulette" }?.items ?? []
        var deck = TVRouletteDeck()
        guard Set(menu.map { $0.link.id }).count == menu.count,
              menu.first(where: { $0.id == "history" })?.items.count == 1,
              menu.first(where: { $0.id == "category-History" })?.items == [next],
              choices == [next], deck.draw([]) == nil, deck.draw(choices) == next else { throw Check.directory }
        collection.status[next.id] = "completed"
        guard TVLibrarySection.directory(collection).first(where: { $0.id == "roulette" })?.items.isEmpty == true,
              deck.draw(collection.all) == first.comic, deck.draw(collection.all) == next,
              Bundle.main.url(forResource: "11 Punck", withExtension: "wav") != nil else { throw Check.roulette }
        guard Bundle.main.url(forResource: "transfer", withExtension: "txt") != nil,
              TVReceiver.makeQR("http://192.168.1.2:52000/library#" + String(repeating: "a", count: 64)) != nil else { throw Check.resources }
        var test = TVRowOrder()
        test.hidden.insert(.latest)
        test.rows.swapAt(0,2)
        guard TVRowOrder(rawValue: test.rawValue)?.visible.first == .daily,
              TVRowOrder(rawValue: test.rawValue)?.visible.contains(.latest) == false else { throw Check.rows }
        let fixture = Data(#"{"store_date":"2026-12-01","count":1,"issues":[{"locg_issue_id":12,"title":"Sample #1","publisher":{"name":"Example"},"issue_number":"1","series":{"title":"Sample"}}]}"#.utf8)
        let week = try JSONDecoder().decode(PanelPunkPullbox.Week.self, from: fixture)
        guard let item = PanelPunkPullbox.comics(week).first,
              TVComic(item).external?.id == item.id, !PanelPunkEisners.comics.isEmpty,
              !PanelPunkAdaptations.curated.isEmpty else { throw Check.catalog }
        let verse = try JSONDecoder().decode(PanelPunkVerse.Issue.self, from: Data(#"{"id":111,"series":{"id":12,"name":"Sample"},"issue_number":"1"}"#.utf8))
        guard verse.comic.title == "Sample" else { throw Check.verse }
    }
    enum Check: Error { case mapping, merge, resources, rows, catalog, verse, artwork, directory, roulette }
}
#endif
