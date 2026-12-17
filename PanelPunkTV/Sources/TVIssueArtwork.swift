import SwiftUI

@MainActor extension PanelPunkDiscovery {
    static func issueImages(_ info: PanelPunkExternalComic?) async -> [String:String] {
        guard let info, let id = info.id.split(separator: ":").last, Int(id) != nil else { return [:] }
        var pairs: [(String,String)] = []
        if info.id.hasPrefix("metron:series:") {
            let page: Page<Issue>? = try? await metron("issue", [.init(name: "series_id", value: String(id))])
            pairs = (page?.results ?? []).compactMap { item in
                guard let image = item.image, item.series.id == Int(id) else { return nil }
                return (PanelPunkArtwork.number(item.number), image)
            }
        } else if info.id.hasPrefix("cv:4050:") {
            let records = try? await cvList("issues", [
                .init(name: "filter", value: "volume:\(id)"), .init(name: "limit", value: "100"),
                .init(name: "field_list", value: "id,issue_number,image")
            ])
            pairs = (records ?? []).compactMap { item in
                guard let number = item.issue_number, let image = item.image?.medium_url ?? item.image?.super_url else { return nil }
                return (PanelPunkArtwork.number(number), image)
            }
        }
        return Dictionary(grouping: pairs, by: { $0.0 }).compactMapValues { $0.count == 1 ? $0[0].1 : nil }
    }

    static func relatedBooks(_ info: PanelPunkExternalComic?) async -> [TVComic] {
        guard let info, let id = info.id.split(separator: ":").last, Int(id) != nil else { return [] }
        if info.id.hasPrefix("metron:series:") {
            let page: Page<Issue>? = try? await metron("issue", [.init(name: "series_id", value: String(id))])
            guard !Task.isCancelled, let first = page?.results.first,
                  let sample: Issue = try? await metron("issue/\(first.id)") else { return [] }
            if let person = sample.credits?.values.first(where: { credit in
                credit.creator != nil && credit.roles.contains { ["writer","artist","penciller","penciler"].contains($0.lowercased()) }
            })?.creator, !Task.isCancelled,
               let books = try? await creatorComics(person) {
                return coveredSeries(books.results).map { TVComic($0) }
            }
            if let character = sample.characters?.first, !Task.isCancelled,
               let titles = try? await bibliography(.characters, entity: character) {
                return titles.map { TVComic($0) }
            }
        } else if info.id.hasPrefix("cv:4050:") {
            guard let volume = try? await cvDetail("volume/4050-\(id)", fields: "id,character_credits"),
                  let character = volume.character_credits?.first, !Task.isCancelled,
                  let record = try? await cvDetail("character/4005-\(character.id)", fields: "id,issue_credits") else { return [] }
            let ids = (record.issue_credits ?? []).prefix(20).map { String($0.id) }.joined(separator: "|")
            guard !ids.isEmpty, !Task.isCancelled else { return [] }
            let candidates = try? await cvList("issues", [
                .init(name: "filter", value: "id:" + ids), .init(name: "limit", value: "20"),
                .init(name: "field_list", value: "id,volume,image")
            ])
            return (candidates ?? []).compactMap { item in
                guard let ref = item.volume, let title = ref.name else { return nil }
                return TVComic(PanelPunkExternalComic(id: "cv:4050:\(ref.id)", title: title,
                    cover: item.image?.medium_url.flatMap(URL.init(string:))))
            }
        }
        return []
    }
}

// Background previews serialize source lookups. Selecting an issue still opens the normal reader directly.
@MainActor final class TVIssueCache {
    static let shared = TVIssueCache()
    private var fetching = false
    private var failures: [String:Date] = [:]
    private let images = NSCache<NSString, UIImage>()
    private init() { images.countLimit = 36 }

    static func key(_ issue: SuwayomiChapterItem, comic: TVComic, source: TVComicSource, page: Int) -> String {
        let base = [source.scope, comic.id, String(issue.id), issue.path ?? ""].joined(separator: "|")
        return page == 0 ? base : "reading:\(page):" + base
    }

    func image(_ issue: SuwayomiChapterItem, comic: TVComic, source: TVComicSource, index: Int = 0) async -> UIImage? {
        guard index >= 0 else { return nil }
        let key = Self.key(issue, comic: comic, source: source, page: index)
        let file = TVFiles.file("preview:" + key)
        if let image = images.object(forKey: key as NSString) { return image }
        if let image = UIImage(contentsOfFile: file.path) {
            images.setObject(image, forKey: key as NSString)
            return image
        }
        if let loaded = await TVReaderCache.shared.thumbnail(for: key, source: source) {
            store(loaded, key: key, file: file)
            return loaded
        }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-homeCheck") { return nil }
        #endif
        while fetching {
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return nil }
        }
        guard !Task.isCancelled, failures[key].map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return nil }
        if let image = images.object(forKey: key as NSString) { return image }
        fetching = true
        defer { fetching = false }
        guard let list = try? await source.pages(comic.remoteID, issue), list.indices.contains(index),
              !Task.isCancelled, let bytes = try? await source.request(list[index].url, headers: list[index].headers),
              let image = await TVCoverCache.thumbnail(bytes, pixels: 510) else {
            if !Task.isCancelled { failures[key] = .now }
            return nil
        }
        store(image, key: key, file: file)
        return image
    }

    private func store(_ image: UIImage, key: String, file: URL) {
        failures[key] = nil
        images.setObject(image, forKey: key as NSString)
        Task.detached(priority: .utility) {
            try? image.jpegData(compressionQuality: 0.88)?.write(to: file, options: .atomic)
        }
    }
}

struct TVIssueTile: View {
    let issue: SuwayomiChapterItem
    let comic: TVComic
    let source: TVComicSource
    let artwork: String?
    let ready: Bool
    let read: Bool
    let pinned: Bool
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image { Image(uiImage: image).resizable().scaledToFill() }
                    else {
                        LinearGradient(colors: [Color(red: 0.35, green: 0.06, blue: 0.1), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                            .overlay {
                                VStack(spacing: 20) {
                                    Image(systemName: "book")
                                    Text(comic.title).lineLimit(4).multilineTextAlignment(.center)
                                        .font(.system(size: 23, weight: .heavy))
                                }.padding(10)
                            }
                    }
                }.frame(width: 176, height: 264).clipped()
                HStack(spacing: 4) {
                    if pinned { Image(systemName: "bookmark.fill") }
                    if read { Image(systemName: "checkmark.circle.fill") }
                }
                .font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                .shadow(color: .black, radius: 4).padding(9)
            }.clipShape(RoundedRectangle(cornerRadius: 9))
            Text(issue.issueLabel).font(.system(size: 32, weight: .black))
                .foregroundStyle(Color(red: 1, green: 0.28, blue: 0.30))
                .lineLimit(1).minimumScaleFactor(0.6).frame(width: 176)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(issue.name)
        .accessibilityValue((read ? "Read" : "Unread") + (pinned ? ", bookmarked" : ""))
        .task(id: (artwork ?? "") + String(ready)) {
            if let artwork, let loaded = await TVCoverCache.shared.image(source: source, path: artwork, comicID: nil, revision: 0, pixels: 530) {
                if !Task.isCancelled { image = loaded }
                return
            }
            guard ready, image == nil else { return }
            do { try await Task.sleep(for: .milliseconds(380)) } catch { return }
            if let loaded = await TVIssueCache.shared.image(issue, comic: comic, source: source), !Task.isCancelled {
                image = loaded
            }
        }
    }
}
