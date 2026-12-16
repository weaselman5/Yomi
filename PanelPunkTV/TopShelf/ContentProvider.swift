import Foundation
import TVServices

final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        guard let shelf = ShelfStorage.snapshot() else { return nil }
        let folder = URL.cachesDirectory.appendingPathComponent("ShelfCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entries: [(ShelfCard, URL)] = shelf.cards.compactMap { card in
            let cover = card.artwork + ".jpg"
            let name = ShelfStorage.contains(cover) ? cover : card.artwork + "-title.jpg"
            if let shared = ShelfStorage.folder {
                let file = shared.appendingPathComponent(name)
                return FileManager.default.fileExists(atPath: file.path) ? (card, file) : nil
            }
            let file = folder.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: file.path) {
                guard let bytes = ShelfStorage.read(name) else { return nil }
                do { try bytes.write(to: file, options: .atomic) } catch { return nil }
            }
            return (card, file)
        }
        let active = Set(entries.map { $0.1.lastPathComponent })
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            if !active.contains(file.lastPathComponent) { try? FileManager.default.removeItem(at: file) }
        }
        try? ShelfStorage.write(Data("\(entries.count)".utf8), to: "received")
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
                let item = TVTopShelfCarouselItem(identifier: card.id)
                configure(item, card, image)
                item.contextTitle = card.section.rawValue
                item.summary = card.detail
                return item
            }
            return TVTopShelfCarouselContent(style: .details, items: items)
        }

        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        for category in ShelfSection.allCases {
            let items = entries.filter { $0.0.section == category }.map { card, image in
                let item = TVTopShelfSectionedItem(identifier: card.id)
                configure(item, card, image)
                item.imageShape = shelf.layout == .posters ? .poster : .hdtv
                item.playbackProgress = card.progress
                return item
            }
            if items.isEmpty { continue }
            let section = TVTopShelfItemCollection(items: items)
            section.title = category.rawValue
            sections.append(section)
        }
        return TVTopShelfSectionedContent(sections: sections)
    }
}
