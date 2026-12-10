import SwiftUI

/// Standalone tvOS reader foundation. The catalog adapter supplies authorized page URLs
/// and optional normalized panel rectangles in reading order (top-left origin).
struct TVComicPage: Codable, Identifiable {
    var id: String
    var url: URL
    var panels: [CGRect] = []
}

struct TVComicReader: View {
    let issueID: String
    let title: String
    let pages: [TVComicPage]
    var onProgress: (Int) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var controls = false
    @State private var zoom = false
    private var progressKey: String { "panelpunk.tv.reader." + issueID }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()
                if pages.indices.contains(page) {
                    AsyncImage(url: pages[page].url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fit)
                                .scaleEffect(zoom ? 1.6 : 1)
                        case .failure:
                            Text("Unable to load page").foregroundStyle(.white)
                        default:
                            ProgressView()
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    .id(pages[page].id)
                    .focusable(!controls)
                    .onMoveCommand { direction in
                        switch direction {
                        case .right, .down: advance(1)
                        case .left, .up: advance(-1)
                        @unknown default: break
                        }
                    }
                    .onPlayPauseCommand { controls.toggle() }
                } else {
                    Text("No pages available").foregroundStyle(.white)
                }
                VStack {
                    Spacer()
                    if controls || pages.isEmpty {
                        VStack(spacing: 18) {
                            Text(title).font(.headline)
                            Text(pages.isEmpty ? "No pages" : "Page \(page + 1) of \(pages.count)")
                            if !pages.isEmpty {
                                ProgressView(value: Double(page + 1), total: Double(pages.count))
                                HStack {
                                    Button("Previous") { advance(-1) }.disabled(page == 0)
                                    Button(zoom ? "Fit Page" : "Zoom") { zoom.toggle() }
                                    Button("Next") { advance(1) }.disabled(page + 1 >= pages.count)
                                    Button("Continue Reading") { controls = false }
                                }
                            }
                            Button("Close") { dismiss() }
                        }
                        .padding(32)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
                        .padding(60)
                    } else {
                        Text("\(page + 1) / \(pages.count)")
                            .font(.caption).padding(12)
                            .background(.black.opacity(0.75), in: Capsule())
                            .padding(30)
                    }
                }
            }
        }
        .onAppear {
            page = min(max(0, UserDefaults.standard.integer(forKey: progressKey)), max(0, pages.count - 1))
        }
        .onExitCommand {
            if controls { dismiss() } else { controls = true }
        }
    }

    private func advance(_ delta: Int) {
        guard !pages.isEmpty else { return }
        let next = min(max(page + delta, 0), pages.count - 1)
        guard next != page else { return }
        page = next
        UserDefaults.standard.set(page, forKey: progressKey)
        onProgress(page)
    }
}
