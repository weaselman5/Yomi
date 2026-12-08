import SwiftUI
import StoreKit
import Kingfisher
import Vision

/// Split out of ChapterReaderView.swift (S183, #106): the paged readers (horizontal + vertical) and their single-page view.

// MARK: - MangaReaderView

struct MangaReaderView: View {
    let pages: [String]
    @Binding var currentPage: Int
    @Binding var showOverlay: Bool
    var isRTL: Bool = true
    var onPageTurn: () -> Void = {}

    @State private var settings = AppSettings.shared
    @State private var viewportIsLandscape = false
    @State private var isZoomed = false
    @State private var viewSize: CGSize = .zero
    @AppStorage("panelpunkPageCurl") private var pageCurl = true

    // MARK: - Double-page spreads
    //
    // "double"/"automatic" group pages into spreads (`PageSpreads`, F17: cover alone, wide pages alone, shapes must
    // match). currentPage keeps its normal meaning everywhere else (progress, resume, scrubber) — it's just an index
    // into `pages`. TabView only ever selects/produces spread-start indices via `spreadSelection`, a proxy binding
    // that snaps any raw page index down to the start of its enclosing spread. Groups change as page shapes are
    // learned; the page on screen stays on screen.

    private var isDoubleActive: Bool {
        switch settings.pageLayout {
        case "double":    return true
        case "automatic": return viewportIsLandscape
        default:          return false
        }
    }

    private var spreadGroups: [[Int]] {
        guard isDoubleActive, pages.count > 1 else { return pages.indices.map { [$0] } }
        _ = PageShapes.changes.count   // re-pair when a shape is learned
        return PageSpreads.groups(count: pages.count, aspect: { PageShapes.aspect(pages[$0]).map(Double.init) },
                                  coverAlone: settings.doublePageCoverAlone)
    }

    private func spreadStart(for page: Int) -> Int {
        spreadGroups.first(where: { $0.contains(page) })?.first ?? page
    }

    private var spreadSelection: Binding<Int> {
        Binding(
            get: { spreadStart(for: currentPage) },
            set: { page in
                guard page != spreadStart(for: currentPage) else { return }
                onPageTurn()
                currentPage = page
            }
        )
    }

    var body: some View {
        ZStack {
            if pageCurl {
                ComicCurlPager(groups: spreadGroups, selection: $currentPage, selectedSpread: spreadStart(for: currentPage),
                               rtl: isRTL, zoomed: isZoomed, onPageTurn: onPageTurn) { group in
                    AnyView(spreadContent(group))
                }
                .ignoresSafeArea()
            } else {
            TabView(selection: spreadSelection) {
                ForEach(spreadGroups, id: \.self) { group in
                    spreadContent(group)
                        .tag(group.first!)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .scrollDisabled(isZoomed)   // zoomed in: one finger pans the page instead of turning it
            .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
            .ignoresSafeArea()
            }
        }
            .background {
                GeometryReader { geo in
                    Color.clear
                        .onAppear { viewportIsLandscape = geo.size.width > geo.size.height }
                        .onChange(of: geo.size) { _, newSize in
                            viewportIsLandscape = newSize.width > newSize.height
                        }
                }
            }
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewSize = $0 }
        .onTapGesture(coordinateSpace: .local) { handleTap(at: $0, in: viewSize) }
        .onChange(of: currentPage) { _, _ in isZoomed = false }
        .contextMenu {
            Button(pageCurl ? "Use Slide Animation" : "Use Page Curl Animation") { pageCurl.toggle() }
        }
        // Shapes of downloaded pages (and web pages already cached) before they're reached, so spreads pair right.
        .task(id: isDoubleActive ? pages : []) { if isDoubleActive { await PageShapes.learn(pages) } }
    }

    @ViewBuilder
    private func spreadContent(_ group: [Int]) -> some View {
        if group.count == 2 {
            // "Invert double pages" (L3c): the pair swaps sides; reading order (and `currentPage`) stays the same.
            let (first, second) = settings.doublePageInvert ? (group[1], group[0]) : (group[0], group[1])
            HStack(spacing: 0) {
                MangaPageView(url: pages[first], isZoomed: $isZoomed).readerPageMenu(url: pages[first])
                MangaPageView(url: pages[second], isZoomed: $isZoomed).readerPageMenu(url: pages[second])
            }
        } else {
            MangaPageView(url: pages[group[0]], isZoomed: $isZoomed).readerPageMenu(url: pages[group[0]])
        }
    }

    // MARK: - Tap zone actions
    //
    // Moves by a whole spread (1 or 2 pages) so it always lands on a valid TabView tag.

    private func moveSpread(forward: Bool) {
        let groups = spreadGroups
        guard let idx = groups.firstIndex(where: { $0.first == spreadStart(for: currentPage) }) else { return }
        let targetIdx = forward ? min(idx + 1, groups.count - 1) : max(idx - 1, 0)
        let next = groups[targetIdx].first!
        if targetIdx != idx {
            onPageTurn()
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            withMotion(.easeInOut(duration: 0.3)) { currentPage = next }   // slide, like novel Pages mode
        }
    }

    private func tapMenu() {
        withMotion(.easeInOut(duration: 0.2)) { showOverlay.toggle() }
    }

    // MARK: - Tap zones
    //
    // Resolved from the tap location instead of an overlay of tap views: an overlay sits on top of
    // the pages and swallows pinch + swipe (#200 — pinch never worked on device). Geometry: `ReaderTapZones.paged`.

    private func handleTap(at p: CGPoint, in size: CGSize) {
        // Zoomed in: a tap zooms back out rather than turning the page under your finger.
        if isZoomed { withMotion(.spring(duration: 0.3)) { isZoomed = false }; return }
        switch ReaderTapZones.paged(settings.tapZoneLayout, at: p, in: size, isRTL: isRTL) {
        case .back:    moveSpread(forward: false)
        case .forward: moveSpread(forward: true)
        case .menu:    tapMenu()
        }
    }
}

// MARK: - MangaPageView (single page with pinch-to-zoom; tap zooms back out)

private struct MangaPageView: View {
    let url: String
    /// Shared with the reader: true while this page is pinched in (TabView paging is off); the reader sets it
    /// back to false on a tap or a page change, which zooms the page out.
    @Binding var isZoomed: Bool

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var loadFailed = false
    @State private var attempt = 0
    @State private var settings = AppSettings.shared
    /// Margins + background colour (F17), from `PageLooks`; nil until the page has been measured.
    @State private var look: PageLook?
    /// Loaded and being measured: hidden for that moment when cropping, so the margins don't flash before the crop.
    @State private var measuring = false
    /// Shows the page again (from cache) so a setting turned on mid-chapter measures the page on screen.
    @State private var reload = 0

    var body: some View {
        GeometryReader { geo in
            // KFImage, not AsyncImage: page hosts behind Cloudflare (e.g. AquaManga) need the same
            // UA-matching requestModifier YomiApp.swift registers globally on KingfisherManager —
            // AsyncImage uses a bare URLSession with no way to attach that, so it 403s silently.
            Group {
                if loadFailed {
                    PageRetryButton(url: url) { attempt = 0; loadFailed = false }
                        .onReceive(NotificationCenter.default.publisher(for: PageRetry.retryAllNote)) { _ in
                            attempt = 0; loadFailed = false
                        }
                } else {
                    KFImage(source: PageNames.source(url))
                        .readerPage()
                        .placeholder {
                            ProgressView()
                                .tint(ReaderBackdrop.isLight(settings.readerBackground) ? .black : .white)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .onSuccess { result in
                            let size = result.image.size
                            if size.height > 0 { PageShapes.remember(url, size.width / size.height) }
                            guard look == nil, settings.cropBorders || settings.readerBackground == "automatic" else { return }
                            let page = url
                            measuring = true
                            Task {
                                let measured = await PageLooks.look(for: page, image: result.image)
                                if page == url { look = measured }
                                measuring = false
                            }
                        }
                        .onFailure { error in
                            PageRetry.report(error, url: url)
                            Task {
                                if await PageRetry.shouldRetry(url, attempt: attempt) { attempt += 1 } else { loadFailed = true }
                            }
                        }
                        .resizable()
                        .modifier(PageCrop(crop: settings.cropBorders ? look?.crop : nil, aspect: PageShapes.aspect(url)))
                        .opacity(settings.cropBorders && measuring ? 0 : 1)
                        .scaleEffect(scale)
                        .offset(offset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .id("\(attempt)-\(reload)")
            .onChange(of: url) { _, new in loadFailed = false; attempt = 0; look = PageLooks.cached(new) }
            .onChange(of: settings.cropBorders) { if look == nil { reload += 1 } }
            .onChange(of: settings.readerBackground) { if look == nil { reload += 1 } }
            .onAppear { if look == nil { look = PageLooks.cached(url) } }
            .background { pageBackground(landscape: geo.size.width > geo.size.height) }
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        scale = min(max(lastScale * value.magnification, 1.0), 4.0)
                        // Zoom around the fingers, not the page centre: keep the content point that was under the
                        // pinch's start location under it. Position on screen = centre + point * scale + offset.
                        let f = CGPoint(x: value.startLocation.x - geo.size.width / 2,
                                        y: value.startLocation.y - geo.size.height / 2)
                        let px = (f.x - lastOffset.width) / lastScale, py = (f.y - lastOffset.height) / lastScale
                        offset = clamped(CGSize(width: f.x - px * scale, height: f.y - py * scale), in: geo.size)
                        if scale > 1.0, !isZoomed { isZoomed = true }
                    }
                    .onEnded { _ in
                        lastScale = scale
                        lastOffset = offset
                        if scale <= 1.0 { resetZoom() }
                    },
                including: settings.readerPinchZoom ? .all : .subviews
            )
            // Pan only while zoomed: a drag gesture on the page at 1x steals the page swipe from the TabView.
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        offset = clamped(CGSize(width: lastOffset.width + value.translation.width,
                                                height: lastOffset.height + value.translation.height), in: geo.size)
                    }
                    .onEnded { _ in
                        lastOffset = offset
                    },
                including: isZoomed ? .all : .subviews
            )
            .onChange(of: isZoomed) { _, zoomed in
                if !zoomed { withMotion(.spring(duration: 0.3)) { resetZoom() } }
            }
        }
    }

    /// The reader's background colour; "Automatic" uses the page's own margins once it has been measured (F17).
    @ViewBuilder private func pageBackground(landscape: Bool) -> some View {
        if settings.readerBackground == "automatic", let look {
            ReaderBackdrop.view(landscape ? look.landscape : look.portrait)
        } else {
            ReaderBackdrop.base(settings.readerBackground)
        }
    }

    /// Keeps the zoomed page covering the screen: no panning past its edges.
    private func clamped(_ o: CGSize, in size: CGSize) -> CGSize {
        let maxX = (scale - 1) * size.width / 2, maxY = (scale - 1) * size.height / 2
        return CGSize(width: min(max(o.width, -maxX), maxX), height: min(max(o.height, -maxY), maxY))
    }

    private func resetZoom() {
        scale = 1.0; lastScale = 1.0; offset = .zero; lastOffset = .zero
        isZoomed = false
    }
}


// MARK: - VerticalPagedReaderView

struct VerticalPagedReaderView: View {
    let pages: [String]
    @Binding var currentPage: Int
    @Binding var showOverlay: Bool
    var onPageTurn: () -> Void = {}
    @State private var isZoomed = false
    @State private var settings = AppSettings.shared
    @State private var viewSize: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            TabView(selection: Binding(get: { currentPage }, set: { page in
                guard page != currentPage else { return }
                onPageTurn()
                currentPage = page
            })) {
                ForEach(Array(pages.enumerated()), id: \.offset) { index, url in
                    MangaPageView(url: url, isZoomed: $isZoomed)
                        .readerPageMenu(url: url)
                        .frame(width: geo.size.height, height: geo.size.width)
                        .rotationEffect(.degrees(-90))
                        .tag(index)
                }
            }
            .frame(width: geo.size.height, height: geo.size.width)
            .rotationEffect(.degrees(90))
            .frame(width: geo.size.width, height: geo.size.height)
            .tabViewStyle(.page(indexDisplayMode: .never))
            .scrollDisabled(isZoomed)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewSize = $0 }
        // Paged tap zones here too (F16; before, every tap only showed the menu). Left side = previous page.
        .onTapGesture(coordinateSpace: .local) { p in
            if isZoomed { isZoomed = false; return }
            switch ReaderTapZones.paged(settings.tapZoneLayout, at: p, in: viewSize, isRTL: false) {
            case .back:    step(-1)
            case .forward: step(1)
            case .menu:    withMotion(.easeInOut(duration: 0.2)) { showOverlay.toggle() }
            }
        }
        .onChange(of: currentPage) { _, _ in isZoomed = false }
    }

    private func step(_ delta: Int) {
        let target = min(max(currentPage + delta, 0), pages.count - 1)
        guard target != currentPage else { return }
        onPageTurn()
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        withMotion(.easeInOut(duration: 0.3)) { currentPage = target }
    }
}

 
// MARK: - PanelPunk Guided View (experimental)
struct GuidedComicReader: View {
    let pages: [String]
    @Binding var currentPage: Int
    @Binding var showOverlay: Bool
    var onPageTurn: () -> Void = {}
    @State private var panels: [CGRect] = []
    @State private var panel = 0
    @State private var aspect: CGFloat = 1
    @State private var ready = false
    @State private var backward = false
    @State private var failed = false
    @State private var previousImage: UIImage?
    @State private var displayedImage: UIImage?
    @State private var previousRect: CGRect = .zero
    @State private var previousAspect: CGFloat = 1
    @State private var crossing = false
    @State private var direction: CGFloat = 1
    @State private var transitionOffset: CGFloat = 0
    private var url: String { pages.indices.contains(currentPage) ? pages[currentPage] : "" }
    private var whole: CGRect { CGRect(x: 0, y: 0, width: 1, height: 1) }

    var body: some View {
        GeometryReader { geo in
            let width = min(geo.size.width, geo.size.height * aspect)
            let height = width / max(aspect, 0.01)
            let rect = panels.indices.contains(panel) ? panels[panel] : whole
            let zoom = min(geo.size.width / max(1, width * rect.width), geo.size.height / max(1, height * rect.height))
            ZStack {
                Color.black
                if let previousImage {
                    let oldWidth = min(geo.size.width, geo.size.height * previousAspect)
                    let oldHeight = oldWidth / max(previousAspect, 0.01)
                    let oldZoom = min(geo.size.width / max(1, oldWidth * previousRect.width), geo.size.height / max(1, oldHeight * previousRect.height))
                    Image(uiImage: previousImage)
                        .resizable()
                        .frame(width: oldWidth, height: oldHeight)
                        .mask(alignment: .topLeading) {
                            Rectangle().frame(width: oldWidth * previousRect.width, height: oldHeight * previousRect.height)
                                .offset(x: oldWidth * previousRect.minX, y: oldHeight * previousRect.minY)
                                .frame(width: oldWidth, height: oldHeight, alignment: .topLeading)
                        }
                        .scaleEffect(oldZoom)
                        .offset(x: (0.5 - previousRect.midX) * oldWidth * oldZoom - direction * geo.size.width * (1 - transitionOffset),
                                y: (0.5 - previousRect.midY) * oldHeight * oldZoom)
                }
                KFImage(source: PageNames.source(url))
                    .readerPage()
                    .onSuccess { result in
                        let loadedURL = url
                        let image = result.image
                        if image.size.height > 0 { aspect = image.size.width / image.size.height }
                        let found = Self.detect(image)
                        guard loadedURL == url else { return }
                        panels = found.isEmpty ? [whole] : found
                        panel = backward ? panels.count - 1 : 0
                        backward = false
                        displayedImage = image
                        if crossing {
                            onPageTurn()
                            ready = true
                            withAnimation(.easeInOut(duration: 0.38), completionCriteria: .logicallyComplete) {
                                transitionOffset = 0
                            } completion: {
                                previousImage = nil
                                crossing = false
                            }
                        } else { ready = true }
                    }
                    .onFailure { error in PageRetry.report(error, url: url); failed = true }
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: width, height: height)
                    // Mask in page coordinates before applying the camera transform.
                    // The aperture animates with the same panel change as the zoom and pan.
                    .mask(alignment: .topLeading) {
                        Rectangle()
                            .frame(width: width * rect.width, height: height * rect.height)
                            .offset(x: width * rect.minX, y: height * rect.minY)
                            .frame(width: width, height: height, alignment: .topLeading)
                    }
                    .scaleEffect(zoom)
                    .offset(x: (0.5 - rect.midX) * width * zoom,
                            y: (0.5 - rect.midY) * height * zoom)
                    .offset(x: crossing ? direction * geo.size.width * transitionOffset : 0)
                    .opacity(ready ? 1 : 0)
                    .id(url)
                if !ready {
                    if failed {
                        Button("Retry page") { failed = false; retry += 1 }
                    } else { ProgressView().tint(.white) }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { point in
                if point.x < geo.size.width * 0.3 { step(-1) }
                else if point.x > geo.size.width * 0.7 { step(1) }
                else { showOverlay.toggle() }
            }
            .simultaneousGesture(DragGesture(minimumDistance: 45).onEnded { value in
                if abs(value.translation.width) > abs(value.translation.height) {
                    step(value.translation.width < 0 ? 1 : -1)
                }
            })
            .overlay(alignment: .bottom) {
                if ready && !showOverlay {
                    Text("Panel \(panel + 1) / \(panels.count)")
                        .font(.caption.monospacedDigit())
                        .padding(6).background(.black.opacity(0.7), in: Capsule())
                        .foregroundStyle(.white).padding(.bottom, 12)
                        .allowsHitTesting(false)
                }
            }
        }
        .ignoresSafeArea()
        .id(retry)
        .onChange(of: url) { _, _ in ready = false; failed = false; panels = []; panel = 0 }
    }

    @State private var retry = 0

    private func step(_ delta: Int) {
        guard ready, !crossing else { return }
        let next = panel + delta
        if panels.indices.contains(next) {
            withAnimation(.easeInOut(duration: 0.32)) { panel = next }
        } else if pages.indices.contains(currentPage + delta) {
            previousImage = displayedImage
            previousRect = panels.indices.contains(panel) ? panels[panel] : whole
            previousAspect = aspect
            direction = CGFloat(delta)
            transitionOffset = 1
            crossing = true
            backward = delta < 0
            ready = false
            panels = []
            panel = 0
            currentPage += delta
        }
    }

    private static func detect(_ image: UIImage) -> [CGRect] {
        guard let cg = image.cgImage else { return [] }
        let request = VNDetectRectanglesRequest()
        request.maximumObservations = 64
        request.minimumConfidence = 0.65
        request.minimumSize = 0.08
        request.minimumAspectRatio = 0.15
        request.maximumAspectRatio = 1
        request.quadratureTolerance = 25
        do { try VNImageRequestHandler(cgImage: cg).perform([request]) }
        catch { return [] }
        let candidates = (request.results ?? []).map { observation in
            let r = observation.boundingBox
            return CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
        }.filter { $0.width * $0.height > 0.025 && $0.width * $0.height < 0.85 }
        // Prefer distinct inner panels when they account for most of a detected section.
        let refined = candidates.filter { outer in
            let area = outer.width * outer.height
            let inner = candidates.filter { child in
                let childArea = child.width * child.height
                let overlap = outer.intersection(child)
                return childArea < area * 0.72 && !overlap.isNull &&
                    overlap.width * overlap.height > childArea * 0.94
            }.sorted { $0.width * $0.height > $1.width * $1.height }
            var distinct: [CGRect] = []
            for child in inner {
                if !distinct.contains(where: { other in
                    let overlap = other.intersection(child)
                    return !overlap.isNull && overlap.width * overlap.height > child.width * child.height * 0.15
                }) { distinct.append(child) }
            }
            return distinct.count < 2 || distinct.reduce(CGFloat.zero, { $0 + $1.width * $1.height }) < area * 0.70
        }
        let ordered = refined.sorted { $0.width * $0.height > $1.width * $1.height }
        var kept: [CGRect] = []
        for r in ordered {
            if !kept.contains(where: { other in
                let overlap = other.intersection(r)
                return !overlap.isNull && overlap.width * overlap.height > r.width * r.height * 0.55
            }) { kept.append(r) }
        }
        guard kept.count > 1 else { return [] }
        // Avoid skipping large portions of a page when only a few internal rectangles are found.
        guard kept.reduce(CGFloat.zero, { $0 + $1.width * $1.height }) > 0.48 else { return [] }
        var rows: [[CGRect]] = []
        for r in kept.sorted(by: { $0.minY < $1.minY }) {
            if let i = rows.firstIndex(where: { abs(($0.first?.minY ?? 0) - r.minY) < 0.07 }) {
                rows[i].append(r)
            } else { rows.append([r]) }
        }
        return rows.flatMap { $0.sorted(by: { $0.minX < $1.minX }) }
    }
}


// UIKit's native interactive page curl, with one hosted SwiftUI spread per leaf.
private struct ComicCurlPager: UIViewControllerRepresentable {
    let groups: [[Int]]
    @Binding var selection: Int
    let selectedSpread: Int
    let rtl: Bool
    let zoomed: Bool
    let onPageTurn: () -> Void
    let content: ([Int]) -> AnyView

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                                              options: [.spineLocation: UIPageViewController.SpineLocation.min.rawValue])
        controller.view.backgroundColor = .black
        controller.isDoubleSided = false
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        if let page = context.coordinator.page(selectedSpread) {
            controller.setViewControllers([page], direction: .forward, animated: false)
        }
        return controller
    }
    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        let c = context.coordinator
        c.parent = self
        for gesture in controller.gestureRecognizers { gesture.isEnabled = !zoomed }
        guard !c.transitioning else { return }
        let old = (controller.viewControllers?.first as? Leaf)?.index
        if old == selectedSpread, let leaf = controller.viewControllers?.first as? Leaf,
           let group = groups.first(where: { $0.first == selectedSpread }) {
            leaf.rootView = content(group)
            return
        }
        guard let page = c.page(selectedSpread) else { return }
        let forward = (selectedSpread > (old ?? selectedSpread)) != rtl
        c.transitioning = true
        controller.setViewControllers([page], direction: forward ? .forward : .reverse, animated: old != nil) { _ in
            c.transitioning = false
        }
    }
    final class Leaf: UIHostingController<AnyView> {
        let index: Int
        init(index: Int, content: AnyView) {
            self.index = index
            super.init(rootView: content)
            view.backgroundColor = .black
        }
        @MainActor required dynamic init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: ComicCurlPager
        var transitioning = false
        private var interactiveTurn: UUID?
        private var sounded = false
        init(_ parent: ComicCurlPager) { self.parent = parent }
        func page(_ index: Int) -> Leaf? {
            guard let group = parent.groups.first(where: { $0.first == index }) else { return nil }
            return Leaf(index: index, content: parent.content(group))
        }
        func neighbor(_ controller: UIViewController, delta: Int) -> UIViewController? {
            guard let leaf = controller as? Leaf,
                  let i = parent.groups.firstIndex(where: { $0.first == leaf.index }),
                  parent.groups.indices.contains(i + delta),
                  let index = parent.groups[i + delta].first else { return nil }
            return page(index)
        }
        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
            neighbor(viewController, delta: parent.rtl ? 1 : -1)
        }
        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            neighbor(viewController, delta: parent.rtl ? -1 : 1)
        }
        func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
            transitioning = true
            sounded = false
            let turn = UUID()
            interactiveTurn = turn
            pageViewController.transitionCoordinator?.notifyWhenInteractionChanges { [weak self] context in
                guard let self, interactiveTurn == turn, !context.isCancelled, !sounded else { return }
                sounded = true
                parent.onPageTurn()
            }
        }
        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            transitioning = false
            interactiveTurn = nil
            if completed, let leaf = pageViewController.viewControllers?.first as? Leaf {
                if !sounded { parent.onPageTurn() }
                parent.selection = leaf.index
            }
            sounded = false
        }
    }
}
