import Foundation
import TVServices

final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        guard let shelf = ShelfStorage.snapshot() else { return nil }
        let folder = URL.cachesDirectory.appendingPathComponent("ShelfCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func localImage(_ card: ShelfCard) -> URL? {
            for suffix in [".jpg", "-title.jpg"] {
                let name = card.artwork + suffix
                if let shared = ShelfStorage.folder {
                    let file = shared.appendingPathComponent(name)
                    if FileManager.default.fileExists(atPath: file.path) { return file }
                } else {
                    let file = folder.appendingPathComponent(name)
                    if FileManager.default.fileExists(atPath: file.path) { return file }
                    guard let bytes = ShelfStorage.read(name) else { continue }
                    do { try bytes.write(to: file, options: .atomic); return file } catch { continue }
                }
            }
            return nil
        }
        let entries: [(ShelfCard, URL)] = shelf.cards.compactMap { card in
            guard let image = card.imageURL(local: { localImage(card) }) else { return nil }
            return (card, image)
        }
        let files = entries.map(\.1).filter(\.isFileURL)
        let active = Set(files.map(\.lastPathComponent))
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            if !active.contains(file.lastPathComponent) { try? FileManager.default.removeItem(at: file) }
        }
        let titles = files.filter { $0.lastPathComponent.hasSuffix("-title.jpg") }.count
        let report = "\(entries.count - files.count) HTTPS · \(files.count - titles) local · \(titles) title cards · \(shelf.cards.count - entries.count) missing"
        try? ShelfStorage.write(Data(report.utf8), to: "artwork-report")
        guard !entries.isEmpty else { return nil }

        func configure(_ item: TVTopShelfItem, _ card: ShelfCard, _ image: URL) {
            item.title = card.title
            item.setImageURL(image, for: .screenScale1x)
            item.setImageURL(image, for: .screenScale2x)
            item.displayAction = TVTopShelfAction(url: card.link)
            if card.section == .resume { item.playAction = TVTopShelfAction(url: card.link) }
        }

        if shelf.layout == .fullScreen {
            let items = entries.map { card, image in
                let item = TVTopShelfCarouselItem(identifier: card.itemIdentifier(image: image))
                configure(item, card, image)
                item.contextTitle = card.section.displayTitle
                item.summary = card.detail
                return item
            }
            return TVTopShelfCarouselContent(style: .details, items: items)
        }

        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        for category in ShelfSection.allCases {
            let items = entries.filter { $0.0.section == category }.map { card, image in
                let item = TVTopShelfSectionedItem(identifier: card.itemIdentifier(image: image))
                configure(item, card, image)
                item.imageShape = shelf.layout == .posters ? .poster : .hdtv
                item.playbackProgress = card.progress
                return item
            }
            if items.isEmpty { continue }
            let section = TVTopShelfItemCollection(items: items)
            section.title = category.displayTitle
            sections.append(section)
        }
        return TVTopShelfSectionedContent(sections: sections)
    }
}
