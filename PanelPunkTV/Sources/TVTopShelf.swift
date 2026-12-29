import SwiftUI
import TVServices
import UIKit

struct TVShelfJob: Equatable {
    struct Reading: Equatable {
        let comic: TVComic
        let key: String
        let detail: String
        let progress: Double
        init(_ entry: TVResume) {
            comic = entry.comic
            key = entry.id
            detail = entry.issueOnly ? entry.issue.issueLabel : "\(entry.issue.issueLabel) · \(entry.resumeLabel)"
            progress = Double(entry.fraction)
        }
    }
    let scope: String
    let layout: ShelfLayout
    let resumeCount: Int
    let releaseCount: Int
    let revision: Int
    let refresh: Int
    let reading: [Reading]
    let releases: [TVComic]?
}

// Serialize publication independently of the UI. The extension never contacts
// the source, needs its credentials, or starts the reader runtime.
actor TVShelfPublisher {
    static let shared = TVShelfPublisher()

    private var failedArtwork = Set<String>()
    private var lastRefresh = 0

    private func savedReleases(_ scope: String) -> URL { TVFiles.file("shelf-releases-" + scope) }
    func cached(_ scope: String) -> [TVComic] {
        guard let data = try? Data(contentsOf: savedReleases(scope)) else { return [] }
        return (try? JSONDecoder().decode([TVComic].self, from: data)) ?? []
    }

    func publish(_ job: TVShelfJob, source: TVComicSource?) async throws -> String {
        // While providers are refreshing, keep the last successful release
        // selection available, including for a cold launch from a shelf link.
        let releases = job.releaseCount == 0 ? [] : Array((job.releases ?? cached(job.scope)).prefix(10))
        var comics: [String: TVComic] = [:]
        func card(_ section: ShelfSection, comic: TVComic, key: String, detail: String, progress: Double = 0) -> ShelfCard {
            let imageKey = [job.layout.rawValue, comic.cover ?? "", String(job.revision)].joined(separator: "\n")
            let custom = FileManager.default.fileExists(atPath: TVFiles.file("cover-" + comic.id).path)
            let cover = custom ? nil : source?.artwork(comic.cover)
            let item = ShelfCard(section, scope: job.scope, key: key, title: comic.title,
                                 detail: detail, progress: progress, imageKey: imageKey, cover: cover)
            comics[item.id] = comic
            return item
        }
        let resumeCards = job.reading.map { card(.resume, comic: $0.comic, key: $0.key, detail: $0.detail, progress: $0.progress) }
        let newCards = releases.map { comic in
            let record = comic.external
            let detail = [record?.publisher, record?.date].compactMap { $0 }.joined(separator: " · ")
            return card(.releases, comic: comic, key: comic.id, detail: detail)
        }
        let snapshot = ShelfSnapshot(layout: job.layout, resume: resumeCards, releases: newCards,
                                     resumeCount: job.resumeCount, releaseCount: job.releaseCount)
        try Task.checkCancellation()
        let previous = ShelfStorage.snapshot()
        // Clear hidden history even if a later artwork or disk write fails.
        if job.reading.isEmpty { try? LaunchReading.publish(snapshot) }
        if lastRefresh != job.refresh {
            failedArtwork.removeAll()
            lastRefresh = job.refresh
        }
        // Publish privacy changes and usable links immediately, even if a
        // cover server is slow. A title card never masks a later successful fetch.
        let missing = snapshot.cards.filter { $0.publicCover == nil && !ShelfStorage.contains($0.artwork + ".jpg") }
        for item in missing where !ShelfStorage.contains(item.artwork + "-title.jpg") {
            let data = autoreleasepool { Self.render(nil, title: item.title, layout: job.layout) }
            if let data { try ShelfStorage.write(data, to: item.artwork + "-title.jpg") }
        }
        let cache = savedReleases(job.scope)
        if releases.isEmpty { try? FileManager.default.removeItem(at: cache) }
        else if job.releases != nil && cached(job.scope) != releases {
            try JSONEncoder().encode(releases).write(to: cache, options: .atomic)
        }
        if previous != snapshot {
            try ShelfStorage.write(JSONEncoder().encode(snapshot), to: "snapshot")
            let active = Set(snapshot.cards.filter { $0.publicCover == nil }.map(\.artwork))
            failedArtwork.formIntersection(active)
            for old in previous?.cards ?? [] where old.publicCover == nil && !active.contains(old.artwork) {
                ShelfStorage.remove(old.artwork + ".jpg")
                ShelfStorage.remove(old.artwork + "-title.jpg")
            }
        }
        // A positive release count enables the launcher's independent Top 10.
        do { try LaunchReading.write(newCards, account: "releases") } catch {
            NSLog("LaunchPunk release sync unavailable. Check activity signing.")
        }
        do { try LaunchReading.publish(snapshot) } catch {
            NSLog("LaunchPunk reading sync unavailable. Check activity signing.")
        }
        await MainActor.run { TVTopShelfContentProvider.topShelfContentDidChange() }
        var added = 0
        for item in missing where !failedArtwork.contains(item.artwork) {
            try Task.checkCancellation()
            guard let comic = comics[item.id], let source else { continue }
            let image = await TVCoverCache.shared.image(source: source, path: comic.cover, comicID: comic.id,
                                                        revision: job.revision, pixels: job.layout == .fullScreen ? 1080 : 720)
            try Task.checkCancellation()
            if let image, let data = autoreleasepool(invoking: { Self.render(image, title: item.title, layout: job.layout) }) {
                try ShelfStorage.write(data, to: item.artwork + ".jpg")
                ShelfStorage.remove(item.artwork + "-title.jpg")
                added += 1
            } else { failedArtwork.insert(item.artwork) }
        }
        if added > 0 { await MainActor.run { TVTopShelfContentProvider.topShelfContentDidChange() } }
        if snapshot.cards.isEmpty { return "No titles to show on Top Shelf." }
        return "Prepared \(snapshot.cards.filter { $0.section == .resume }.count) to resume and \(min(job.releaseCount, releases.count)) new releases."
    }

    // Keep the comic intact. On wide canvases use a darkened bleed of the
    // same illustration and leave the left side free for Apple TV's labels.
    private static func render(_ cover: UIImage?, title: String, layout: ShelfLayout) -> Data? {
        let size: CGSize
        switch layout {
        case .posters: size = CGSize(width: 480, height: 720)
        case .landscape: size = CGSize(width: 960, height: 540)
        case .fullScreen: size = CGSize(width: 1920, height: 1080)
        }
        let rect = CGRect(origin: .zero, size: size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.83) { ctx in
            let canvas = ctx.cgContext
            UIColor(white: 0.065, alpha: 1).setFill()
            canvas.fill(rect)
            guard let cover, cover.size.width > 0, cover.size.height > 0 else {
                let box = layout == .fullScreen
                    ? CGRect(x: 1090, y: 370, width: 680, height: 500)
                    : rect.insetBy(dx: size.width * 0.09, dy: size.height * 0.22)
                UIColor.systemRed.setFill()
                canvas.fill(CGRect(x: box.minX, y: box.minY - 28, width: 90, height: 9))
                (title as NSString).draw(in: box, withAttributes: [
                    .font: UIFont.systemFont(ofSize: size.height * 0.065, weight: .black), .foregroundColor: UIColor.white])
                return
            }
            func draw(scale: CGFloat, center: CGFloat) {
                let w = cover.size.width * scale, h = cover.size.height * scale
                cover.draw(in: CGRect(x: size.width * center - w / 2, y: rect.midY - h / 2, width: w, height: h))
            }
            let w = size.width / cover.size.width, h = size.height / cover.size.height
            draw(scale: max(w, h), center: 0.5)
            UIColor.black.withAlphaComponent(layout == .fullScreen ? 0.72 : 0.55).setFill()
            canvas.fill(rect)
            canvas.setShadow(offset: CGSize(width: 0, height: 5), blur: 24, color: UIColor.black.cgColor)
            if layout == .fullScreen { draw(scale: min(w * 0.40, h * 0.80), center: 0.735) }
            else { draw(scale: min(w, h), center: 0.5) }
        }
    }
}

struct TVTopShelfSettings: View {
    @Binding var layout: ShelfLayout
    @Binding var resume: Int
    @Binding var releases: Int
    @Binding var refresh: Int
    @Binding var status: String
    @State private var receipt: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Text("Top Shelf").font(TVType.heading)
                Text("Move PanelPunk to the first row on Apple TV Home. Highlight its icon to see your comics.")
                HStack(spacing: 30) {
                    ForEach(ShelfLayout.allCases, id: \.self) { style in
                        Button { layout = style } label: {
                            Label(style.rawValue, systemImage: layout == style ? "checkmark.circle.fill" : "circle")
                        }.buttonStyle(TVActionStyle(primary: layout == style))
                    }
                }
                Text(layout == .fullScreen ? "One carousel with a wide image. Apple TV may crop portrait covers." :
                     "Two groups with reading progress. Set either count to Off to hide that group.")
                    .foregroundStyle(.secondary)
                count("Continue Reading", $resume)
                count("New Releases", $releases)
                Text("Private Reading hides Continue Reading. New Releases uses Pullbox or Metron from Metadata Providers.")
                    .foregroundStyle(.secondary)
                Button("Refresh Top Shelf") { refresh += 1 }.buttonStyle(TVActionStyle())
                Text(status)
                Text(receipt.map { "Last Top Shelf request · " + $0 } ??
                     "Waiting for Apple TV to request the shelf. The app and extension need shared storage.")
                    .foregroundStyle(.secondary)
            }.font(TVType.metadata).padding(70).frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.black.ignoresSafeArea())
        .task {
            while !Task.isCancelled {
                receipt = await Task.detached { ShelfStorage.read("artwork-report").flatMap { String(data: $0, encoding: .utf8) } }.value
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func count(_ title: String, _ value: Binding<Int>) -> some View {
        HStack(spacing: 24) {
            Text(title).font(TVType.title).frame(width: 300, alignment: .leading)
            ForEach([-1, 1], id: \.self) { delta in
                if delta == 1 {
                    Text(value.wrappedValue == 0 ? "Off" : String(value.wrappedValue))
                        .font(TVType.title).monospacedDigit().frame(width: 80)
                }
                Button { value.wrappedValue += delta } label: { Image(systemName: delta < 0 ? "minus" : "plus") }
                    .buttonStyle(TVActionStyle())
                    .disabled(!ShelfSnapshot.counts.contains(value.wrappedValue + delta))
                    .accessibilityLabel((delta < 0 ? "Decrease " : "Increase ") + title)
            }
        }
    }
}
