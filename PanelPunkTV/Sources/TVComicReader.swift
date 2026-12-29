import SwiftUI
import UIKit
import ImageIO
import AVFoundation

struct TVComicPage: Codable, Identifiable {
    let id: String
    let url: URL
    var headers: [String: String]? = nil
}

enum TVReadingMode: String, CaseIterable, Identifiable, Codable {
    case full = "Full Page", guided = "Guided View", width = "Fit to Width", spread = "Double-page Spread"
    var id: Self { self }
}

struct TVReadingProgress: Codable {
    var page = 0
    var panel = 0
    var mode: TVReadingMode
    var completed = false
    var updated = Date()
}

private final class TVPageImage {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

@MainActor final class TVReaderCache {
    static let shared = TVReaderCache()
    private let images = NSCache<NSString, TVPageImage>()
    private let geometry = NSCache<NSString, NSArray>()

    private init() {
        images.totalCostLimit = 80 << 20
        geometry.countLimit = 250
    }

    // Keep only a reference to the saved page in the existing, bounded reader cache.
    // The reader can prefetch page N+1, so "most recently loaded" is not a bookmark.
    private var lastRead: (key: String, page: TVComicPage)?

    func remember(_ page: TVComicPage, for key: String) {
        lastRead = (key, page)
    }

    func thumbnail(for key: String, source: TVComicSource) async -> UIImage? {
        guard let lastRead, lastRead.key == key,
              let item = images.object(forKey: (source.scope + lastRead.page.url.absoluteString) as NSString)
        else { return nil }
        let image = UIImage(cgImage: item.image)
        return await image.byPreparingThumbnail(ofSize: CGSize(width: 510, height: 510))
    }

    private var revision = 0

    func accept(_ image: CGImage, at index: Int, pages: [TVComicPage], source: TVComicSource) {
        revision += 1
        for page in pages {
            let key = (source.scope + page.url.absoluteString) as NSString
            images.removeObject(forKey: key)
            geometry.removeObject(forKey: key)
        }
        let key = (source.scope + pages[index].url.absoluteString) as NSString
        images.setObject(TVPageImage(image), forKey: key, cost: image.bytesPerRow * image.height)
    }

    func image(_ page: TVComicPage, source: TVComicSource, previewOnly: Bool = false) async throws -> CGImage {
        let key = (source.scope + page.url.absoluteString) as NSString
        let started = revision
        if !previewOnly, let cached = images.object(forKey: key) { return cached.image }
        #if targetEnvironment(simulator)
        if page.url == ReaderCheck.url {
            let fixture = ReaderCheck.page()
            images.setObject(TVPageImage(fixture), forKey: key)
            return fixture
        }
        #endif
        let data = try await source.request(page.url, headers: page.headers, fresh: previewOnly || source.isBatCave)
        let image = try await Task.detached(priority: .userInitiated) {
            guard let input = CGImageSourceCreateWithData(data as CFData, nil),
                  let decoded = CGImageSourceCreateThumbnailAtIndex(input, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 3500,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { throw TVSourceError.invalidImage }
            return decoded
        }.value
        try Task.checkCancellation()
        guard !previewOnly, started == revision else { return image }
        images.setObject(TVPageImage(image), forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    func panels(_ image: CGImage, url: URL, source: TVComicSource) async -> [CGRect] {
        let key = (source.scope + url.absoluteString) as NSString
        if let cached = geometry.object(forKey: key) as? [NSValue] { return cached.map(\.cgRectValue) }
        let started = revision
        let panels = await Task.detached(priority: .userInitiated) { TVPanelDetection.detect(image) }.value
        if !Task.isCancelled, started == revision {
            geometry.setObject(panels.map { NSValue(cgRect: $0) } as NSArray, forKey: key)
        }
        return panels
    }
}

// A tvOS plain button can still draw a focused material over its entire bounds.
private struct PageStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

struct TVComicReader: View {
    let title: String
    let issue: String
    @State private var pages: [TVComicPage]
    @State private var verification: TVResume?
    let resume: TVResume?
    let source: TVComicSource
    let onProgress: (TVReadingProgress, TVComicPage) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: Focus?
    @State private var progress: TVReadingProgress
    @State private var controls = false
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var image: CGImage?
    @State private var loadedPage: Int?
    @State private var facing: CGImage?
    @State private var panels: [CGRect] = []
    @State private var ready = false
    @State private var error: String?
    @State private var attempt = 0
    @State private var backward = false
    @State private var player: AVAudioPlayer?
    @State private var previousSpreads: [Int: Int] = [:]
    @AppStorage("tv.read.rtl") private var rtl = false
    @AppStorage("tv.read.private") private var incognito = false
    @AppStorage("tv.read.indicator") private var pageNumbers = false
    @AppStorage("ppPageTurnSound") private var pageTurnSound = false

    private enum Focus: Hashable { case page, overlay }
    private struct Load: Hashable { let page: Int; let mode: TVReadingMode; let attempt: Int }

    init(title: String, issue: String, pages: [TVComicPage], source: TVComicSource,
         progress: TVReadingProgress, resume: TVResume? = nil, onProgress: @escaping (TVReadingProgress, TVComicPage) -> Void) {
        self.title = title
        self.issue = issue
        _pages = State(initialValue: pages)
        self.resume = resume
        self.source = source
        self.onProgress = onProgress
        var initial = progress
        initial.page = min(max(progress.page, 0), max(0, pages.count - 1))
        _progress = State(initialValue: initial)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Color.black
                Button { showControls(true) } label: {
                    artwork(in: geometry.size)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped().contentShape(Rectangle())
                }
                .buttonStyle(PageStyle())
                .focusEffectDisabled()
                .focusable(!controls)
                .disabled(controls)
                .focused($focus, equals: .page)
                .accessibilityLabel("Show reader controls")
                .onMoveCommand { direction in move(direction, size: geometry.size) }
                if controls { overlay.padding(55) }
                else if pageNumbers && ready {
                    Text("\(progress.page + 1) / \(pages.count)")
                        .font(.caption.monospacedDigit()).padding(12)
                        .background(.black.opacity(0.8), in: Capsule())
                        .frame(maxWidth: .infinity, alignment: .trailing).padding(60)
                }
            }
        }
        .ignoresSafeArea()
        .onAppear { focus = .page }
        .onPlayPauseCommand {
            if controls { showControls(false) }
            else if ready { changeMode(progress.mode == .guided ? .full : .guided) }
        }
        .onExitCommand { if controls { showControls(false) } else { dismiss() } }
        .fullScreenCover(item: $verification) { target in
            BatCaveCheck(target: target, expectedCount: pages.count, onAccept: { refreshed in
                pages = refreshed
                attempt += 1
                showControls(false)
            }, useBatCave: {})
        }
        .task(id: Load(page: progress.page, mode: progress.mode, attempt: attempt)) { await load() }
    }

    @ViewBuilder private func artwork(in size: CGSize) -> some View {
        if let error {
            VStack(spacing: 20) {
                Image(systemName: "doc.questionmark").font(.largeTitle)
                Text("Page \(progress.page + 1) of \(pages.count)").font(.title2.bold())
                Text(error).font(.body).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center).padding(.bottom, 150)
        } else if let image, loadedPage == progress.page {
            let cropped = displayed(image)
            if progress.mode == .spread, let facing {
                HStack(spacing: 0) {
                    picture(rtl ? facing : cropped).frame(width: size.width / 2, height: size.height)
                    picture(rtl ? cropped : facing).frame(width: size.width / 2, height: size.height)
                }
                .scaleEffect(zoom).offset(pan)
            } else {
                picture(cropped)
                    .scaleEffect(effectiveZoom(in: size, image: cropped))
                    .offset(pan)
                    .id(progress.mode == .guided ? progress.panel : 0)
                    .transition(reduceMotion ? .identity : .opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: progress.panel)
            }
        } else {
            ProgressView()
        }
    }

    private func picture(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).renderingMode(.original).resizable().scaledToFit()
    }

    private func displayed(_ image: CGImage) -> CGImage {
        guard progress.mode == .guided, panels.indices.contains(progress.panel) else { return image }
        let rect = panels[progress.panel].insetBy(dx: -0.012, dy: -0.012)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixels = CGRect(x: rect.minX * CGFloat(image.width), y: rect.minY * CGFloat(image.height),
                            width: rect.width * CGFloat(image.width), height: rect.height * CGFloat(image.height))
        return image.cropping(to: pixels.integral) ?? image
    }

    private func effectiveZoom(in size: CGSize, image: CGImage) -> CGFloat {
        guard progress.mode == .width else { return zoom }
        return zoom * max(1, size.width * CGFloat(image.height) / (max(1, size.height) * CGFloat(image.width)))
    }

    private var overlay: some View {
        VStack(spacing: 16) {
            Text(title).font(.headline).lineLimit(1)
            if progress.mode == .guided && ready {
                Text(panels.count > 1 ? "Panel \(progress.panel + 1) of \(panels.count)" : "Single panel · Showing full page")
            }
            Text("\(issue) · Page \(progress.page + 1) of \(pages.count)")
            ProgressView(value: Double(progress.page + 1), total: Double(max(1, pages.count)))
                .tint(Color(red: 1, green: 0.91, blue: 0.75))
            if source.isBatCave, let resume {
                Button("Verify BatCave") {
                    verification = TVResume(comic: resume.comic, issue: resume.issue, progress: progress)
                }
            }
            if error != nil {
                HStack(spacing: 22) {
                    if progress.page > 0 { Button("Previous Page") { step(-1) } }
                    Button("Retry") { attempt += 1; showControls(false) }.focused($focus, equals: .overlay)
                    if progress.page + 1 < pages.count { Button("Next Page") { step(1) } }
                    Button("Close") { dismiss() }
                }
            } else {
            HStack {
                Menu("Go to Page") {
                    ForEach(pages.indices, id: \.self) { number in
                        Button("Page " + String(number + 1)) {
                            showControls(false)
                            guard number != progress.page else { return }
                            ready = false
                            backward = false
                            zoom = 1
                            pan = .zero
                            progress.page = number
                            progress.panel = 0
                        }
                    }
                }
                Button("Previous") { step(-1) }
                Button("Next") { step(1) }
                Menu(progress.mode.rawValue) {
                    ForEach(TVReadingMode.allCases) { mode in
                        Button(mode.rawValue) { changeMode(mode) }
                    }
                }
            }
            HStack {
                Button(zoom > 1 ? "Reset Zoom" : "Zoom In") {
                    zoom = zoom > 1 ? 1 : 2
                    pan = .zero
                    showControls(false)
                }
                Button("Continue") { showControls(false) }.focused($focus, equals: .overlay)
                Button("Close") { dismiss() }
            }
            }
        }
        .padding(30)
        .buttonStyle(TVActionStyle())
        .background(Color.black.opacity(0.94), in: RoundedRectangle(cornerRadius: 24))
    }

    private func changeMode(_ mode: TVReadingMode) {
        showControls(false)
        guard mode != progress.mode else { return }
        ready = false
        progress.mode = mode
        progress.panel = 0
        zoom = 1
        pan = .zero
        backward = false
    }

    private func showControls(_ shown: Bool) {
        controls = shown
        focus = shown ? .overlay : .page
    }

    private func move(_ direction: MoveCommandDirection, size: CGSize) {
        if error != nil {
            if direction == .left { step(rtl ? 1 : -1) }
            if direction == .right { step(rtl ? -1 : 1) }
            return
        }
        if zoom > 1 || progress.mode == .width {
            let current = image.map { displayed($0) }
            let scale = current.map { effectiveZoom(in: size, image: $0) } ?? zoom
            let fittedHeight = current.map { min(size.height, size.width * CGFloat($0.height) / CGFloat($0.width)) } ?? size.height
            let fittedWidth = current.map { min(size.width, size.height * CGFloat($0.width) / CGFloat($0.height)) } ?? size.width
            let x = max(0, (fittedWidth * scale - size.width) / 2)
            let y = max(0, (fittedHeight * scale - size.height) / 2)
            switch direction {
            case .up: pan.height = min(y, pan.height + 120)
            case .down: pan.height = max(-y, pan.height - 120)
            case .left: if progress.mode == .width && zoom == 1 { step(rtl ? 1 : -1) } else { pan.width = min(x, pan.width + 120) }
            case .right: if progress.mode == .width && zoom == 1 { step(rtl ? -1 : 1) } else { pan.width = max(-x, pan.width - 120) }
            @unknown default: break
            }
        } else if direction == .left { step(rtl ? 1 : -1) }
        else if direction == .right { step(rtl ? -1 : 1) }
    }

    private func step(_ delta: Int) {
        if error != nil {
            // A failed spread has no facing page. Move by one and save only on success.
            let next = progress.page + delta
            guard pages.indices.contains(next) else { return }
            error = nil
            backward = delta < 0
            progress.page = next
            progress.panel = 0
            pan = .zero
            zoom = 1
            showControls(false)
            return
        }
        guard ready else { return }
        let nextPanel = progress.panel + delta
        if progress.mode == .guided && panels.indices.contains(nextPanel) {
            progress.panel = nextPanel
            save()
        } else {
            let next: Int
            if progress.mode == .spread && delta < 0 {
                next = previousSpreads[progress.page] ?? max(0, progress.page - 1)
            } else {
                next = max(0, progress.page + delta * (progress.mode == .spread && facing != nil ? 2 : 1))
            }
            guard next != progress.page else { return }
            guard pages.indices.contains(next) else {
                if delta > 0 { progress.completed = true; save(); showControls(true) }
                return
            }
            if progress.mode == .spread && delta > 0 { previousSpreads[next] = progress.page }
            playPageTurn()
            ready = false
            backward = delta < 0
            progress.page = next
            progress.panel = 0
            pan = .zero
        }
    }

    private func playPageTurn() {
        guard pageTurnSound, progress.mode != .guided else { return }
        if player == nil { player = try? AVAudioPlayer(data: TVPageTurnAudio.pageTurnAudio()) }
        player?.currentTime = 0
        player?.play()
    }

    private func save() {
        guard !incognito else { return }
        progress.updated = Date()
        if pages.indices.contains(progress.page) { onProgress(progress, pages[progress.page]) }
    }

    private func load() async {
        let page = progress.page
        let mode = progress.mode
        guard pages.indices.contains(page) else { return }
        ready = false
        error = nil
        facing = nil
        panels = []
        let cache = TVReaderCache.shared
        do {
            let loaded = try await cache.image(pages[page], source: source)
            try Task.checkCancellation()
            image = loaded
            loadedPage = page
            if mode == .guided {
                let detected = await cache.panels(loaded, url: pages[page].url, source: source)
                try Task.checkCancellation()
                panels = detected
                progress.panel = backward ? max(0, detected.count - 1) : min(progress.panel, max(0, detected.count - 1))
                backward = false
            } else if mode == .spread, loaded.width < loaded.height, pages.indices.contains(page + 1) {
                let next = try? await cache.image(pages[page + 1], source: source)
                try Task.checkCancellation()
                if let next, next.width < next.height { facing = next }
            }
            ready = true
            save()
            let nextPage = page + (facing == nil ? 1 : 2)
            if pages.indices.contains(nextPage) { _ = try? await cache.image(pages[nextPage], source: source) }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            image = nil
            self.error = error.localizedDescription
            showControls(true)
        }
    }
}
