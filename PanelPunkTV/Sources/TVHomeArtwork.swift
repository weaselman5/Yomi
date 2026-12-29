import SwiftUI
import ImageIO
import UIKit

private let punkRed = Color(red: 1, green: 0.09, blue: 0.14)
private let paper = Color(red: 245/255, green: 230/255, blue: 200/255)

extension TVResume {
    @MainActor func previewKey(_ source: TVComicSource) -> String {
        TVIssueCache.key(issue, comic: comic, source: source, page: progress.page)
    }

    var resumeLabel: String {
        issueOnly ? issue.issueLabel : "Page " + String(progress.page + 1)
    }

    var fraction: CGFloat {
        if issueOnly { return 0 }
        if progress.completed { return 1 }
        if let count = issue.pageCount, count > 0 {
            return min(1, max(0, (CGFloat(progress.page) + 1) / CGFloat(count)))
        }
        return CGFloat(min(1, max(0, importedFraction ?? 0)))
    }
}

extension SuwayomiChapterItem {
    var issueLabel: String {
        if let range = name.range(of: #"(?i)(?:issue\s*#?\s*|#)\s*(\d+(?:\.\d+)?[a-z]?)"#, options: .regularExpression) {
            let digits = name[range].drop(while: { !$0.isNumber })
            return "#" + digits
        }
        if chapterNumber.isFinite, chapterNumber >= 0 {
            return "#" + String(chapterNumber).replacingOccurrences(of: #"\.0$"#, with: "", options: .regularExpression)
        }
        return name
    }
}

struct TVRoundCard: View {
    let comic: TVComic
    let source: TVComicSource
    var resume: TVResume? = nil
    var showPage = false
    @State private var preview: (key: String, image: UIImage)?
    private var previewID: String? {
        // Never fetch or reuse a raw BatCave page, even for pre-browser history.
        guard showPage, !source.isBatCave, let resume, !resume.issueOnly else { return nil }
        return resume.previewKey(source)
    }
    var covers: [TVComic] = []
    var symbol: String? = nil
    @Environment(\.isFocused) private var focused

    private var badge: String {
        guard let resume else { return "" }
        let label = resume.issue.issueLabel
        if resume.issueOnly { return label }
        let page = "Pg \(resume.progress.page + 1)"
        return label.hasPrefix("#") ? "\(label) · \(page)" : page
    }

    var body: some View {
        VStack(spacing: resume == nil ? 10 : 5) {
            ZStack {
                if comic.hub != nil {
                    collage
                } else if let preview, preview.key == previewID {
                    Image(uiImage: preview.image).resizable().scaledToFill()
                        .frame(width: 204, height: 204).clipped()
                } else {
                    TVArtwork(path: resume?.issueCover ?? comic.cover, source: source, fill: true, comicID: comic.id, fallback: comic.cover)
                }
                Circle().strokeBorder(punkRed, lineWidth: resume == nil ? 5 : 3)
                if resume != nil {
                    Image(systemName: "play.fill").font(.system(size: 25, weight: .semibold))
                        .frame(width: 58, height: 58).background(.black.opacity(0.66), in: Circle())
                    Text(badge).font(.system(size: 21, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.black.opacity(0.8), in: Capsule()).frame(maxWidth: 154).offset(y: 53)
                }
            }
            .frame(width: 204, height: 204).clipShape(Circle())
            .overlay { if focused && resume == nil { Circle().strokeBorder(paper, lineWidth: 4).padding(-7) } }
            .shadow(color: focused ? punkRed.opacity(0.7) : .black.opacity(0.42), radius: focused ? (resume == nil ? 13 : 10) : 6)
            if let resume {
                Capsule().fill(.black.opacity(0.55))
                    .opacity(resume.issueOnly ? 0 : 1)
                    .frame(width: 144, height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(punkRed).frame(width: 144 * resume.fraction, height: 4)
                    }
                    .accessibilityHidden(true)
            }
            Text(comic.title).font(TVType.caption)
                .lineLimit(1).minimumScaleFactor(0.82).frame(width: 215, height: 32)
                .foregroundStyle(focused ? paper : .white).shadow(color: .black, radius: 4)
        }
        .foregroundStyle(.white).accessibilityElement(children: .combine)
        .task(id: previewID) {
            preview = nil
            guard let resume, let key = previewID else { return }
            guard let image = await TVIssueCache.shared.image(resume.issue, comic: comic, source: source,
                                                             index: resume.progress.page),
                  !Task.isCancelled else { return }
            preview = (key, image)
        }
    }

    private var collage: some View {
        let colors = [Color.indigo, .teal, .purple, .orange, .pink, .blue]
        let tint = colors[comic.remoteID % colors.count]
        return ZStack {
            LinearGradient(colors: [tint, tint.opacity(0.45), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            if comic.libraryKey == "roulette" {
                HStack(spacing: 6) {
                    if let logo = UIImage(named: "panelpunk-logo") {
                        Image(uiImage: logo).resizable().scaledToFit().frame(width: 90, height: 90)
                    }
                    Text("?").font(.system(size: 94, weight: .black, design: .rounded))
                }
            } else if comic.libraryKey == nil && comic.hub == "Key Issues" { Image(systemName: "key").font(.system(size: 74)) }
            else if covers.isEmpty {
                Image(systemName: symbol ?? "books.vertical.fill").font(.system(size: 76, weight: .medium))
            } else {
                ForEach(Array(covers.prefix(3).enumerated()), id: \.offset) { i, cover in
                    let shift = CGFloat(i) - CGFloat(min(3, covers.count) - 1) / 2
                    TVArtwork(path: cover.cover, source: source, fill: true, comicID: cover.id)
                        .frame(width: 86, height: 129)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .shadow(color: .black.opacity(0.7), radius: 5, y: 3)
                        .rotationEffect(.degrees(Double(shift) * 13))
                        .offset(x: shift * 41)
                }
            }
        }
    }
}

// Match StreamPunk's motion while keeping only the visible rows and a buffer alive.
// Stable row IDs keep existing artwork in place as each new poster enters the wall.
struct TVPosterWall: View {
    let comics: [TVComic]
    let source: TVComicSource
    let hub: String?
    let profiles: [String:TVProfile]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var started = Date()

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width / 5.5
            if !comics.isEmpty {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || phase != .active)) { context in
                    let elapsed = reduceMotion ? 0 : max(0, context.date.timeIntervalSince(started))
                    HStack(spacing: 14) {
                        ForEach(0..<7, id: \.self) { column in
                            TVWallColumn(comics: comics, source: source, hub: hub, profiles: profiles,
                                         column: column, width: width, elapsed: elapsed)
                        }
                    }
                    .rotationEffect(.degrees(-11))
                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct TVWallColumn: View {
    let comics: [TVComic]
    let source: TVComicSource
    let hub: String?
    let profiles: [String:TVProfile]?
    let column: Int
    let width: CGFloat
    let elapsed: TimeInterval

    private func caption(_ comic: TVComic) -> String? {
        let profile = profiles?[comic.id]
        switch hub {
        case "Genres": return profile?.genreLabels.first
        case "Decades": return PanelPunkMetron.year(comic.title).map { "\($0 / 10 * 10)s" }
        case "Publishers": return profile?.publisher
        case "Writers": return profile?.writer
        case "Artists": return profile?.artist
        default: return nil
        }
    }

    var body: some View {
        let pitch = width * 1.5 + 14
        let up = column.isMultiple(of: 2)
        let step = comics.count >= 21 ? 7 : max(1, (comics.count - 1) / 2)
        let distance = CGFloat(elapsed) * (up ? 12 : -12) + (up ? 0 : pitch / 2)
        let base = Int(floor(distance / pitch))
        let remainder = distance - CGFloat(base) * pitch
        VStack(spacing: 14) {
            ForEach((base - 2)..<(base + 3), id: \.self) { row in
                let index = (column + row * step) % comics.count
                let comic = comics[(index + comics.count) % comics.count]
                TVArtwork(path: comic.cover, source: source, fill: true, featured: column == 4 && row == base, comicID: comic.id)
                    .frame(width: width, height: width * 1.5)
                    .overlay(alignment: .bottom) {
                        if let name = caption(comic) {
                            Text(name.uppercased()).font(.system(size: 37, weight: .black))
                                .minimumScaleFactor(0.6).lineLimit(2).padding(14)
                                .frame(maxWidth: .infinity).background(.black.opacity(0.86))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .offset(y: -remainder)
    }
}

struct TVCaption: View {
    let title: String
    var symbol: String
    var body: some View {
        HStack(spacing: 10) {
            Text(title.uppercased()).font(.system(size: 21, weight: .black)).italic().tracking(1)
            Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
        }
        .fixedSize().foregroundStyle(.black).padding(.horizontal, 13).padding(.vertical, 7)
        .background(paper).border(.black, width: 2).rotationEffect(.degrees(-2))
    }
}

@MainActor final class TVCoverCache {
    static let shared = TVCoverCache()
    private let images = NSCache<NSString, UIImage>()
    private var requests: [String: Task<UIImage?,Never>] = [:]
    private init() { images.totalCostLimit = 64 << 20 }

    func image(source: TVComicSource, path: String?, comicID: String?, revision: Int, pixels: Int) async -> UIImage? {
        let key = [source.scope, path ?? "", comicID ?? "", String(revision), String(pixels)].joined(separator: "\n")
        if let ready = images.object(forKey: key as NSString) { return ready }
        if let request = requests[key] { return await request.value }
        let request = Task<UIImage?,Never> {
            #if targetEnvironment(simulator)
            if let path, path.hasPrefix("test-cover-"), ProcessInfo.processInfo.arguments.contains("-homeCheck") {
                let n = Int(path.dropFirst(11)) ?? 1
                let size = CGSize(width: 360, height: 540)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                return UIGraphicsImageRenderer(size: size, format: format).image { context in
                    let canvas = context.cgContext
                    UIColor(hue: CGFloat(n % 13) / 13, saturation: 0.78, brightness: 0.68, alpha: 1).setFill()
                    canvas.fill(CGRect(origin: .zero, size: size))
                    UIColor.black.withAlphaComponent(0.48).setFill()
                    canvas.fillEllipse(in: CGRect(x: -30, y: 60, width: 420, height: 420))
                    let number = String(format: "%02d", n) as NSString
                    number.draw(at: CGPoint(x: 47, y: 157), withAttributes: [.font: UIFont.systemFont(ofSize: 186, weight: .black), .foregroundColor: UIColor.white])
                }
            }
            #endif
            let file = comicID.map { TVFiles.file("cover-" + $0) }
            let local = file.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
            if let local, let image = await Self.thumbnail(local, pixels: pixels) { return image }
            if let url = source.artwork(path), let data = try? await source.request(url, cover: true),
               let image = await Self.thumbnail(data, pixels: pixels) { return image }
            // A successful HTTP response may still contain an undecodable image.
            guard !Task.isCancelled,
                  let fallback = await source.coverFallback(path: path, comicID: comicID),
                  let bytes = try? await source.request(fallback) else { return nil }
            return await Self.thumbnail(bytes, pixels: pixels)
        }
        requests[key] = request
        let result = await request.value
        requests[key] = nil
        if let result, let cg = result.cgImage {
            images.setObject(result, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
        }
        return result
    }

    static func thumbnail(_ bytes: Data, pixels: Int) async -> UIImage? {
        let decoded = await Task.detached(priority: .utility) {
            guard let input = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil as CGImage? }
            return CGImageSourceCreateThumbnailAtIndex(input, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }.value
        return decoded.map { UIImage(cgImage: $0) }
    }
}
