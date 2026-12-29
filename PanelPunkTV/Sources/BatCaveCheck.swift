import SwiftUI
import UIKit

/// A decoded image can still be unreadable. Only the viewer can accept the preview.
struct BatCaveCheck: View {
    @Environment(\.dismiss) private var dismiss
    var target: TVResume? = nil
    var expectedCount: Int? = nil
    var onAccept: (([TVComicPage]) -> Void)? = nil
    let useBatCave: () -> Void

    @State private var preview: CGImage?
    @State private var pages: [TVComicPage] = []
    @State private var message = "Requesting a fresh page…"
    @State private var attempt = 0
    @State private var running = true
    @State private var showHelp = false
    private var index: Int { target?.progress.page ?? 0 }

    var body: some View {
        HStack(spacing: 60) {
            VStack(alignment: .leading, spacing: 28) {
                Text("Verify BatCave").font(.largeTitle.bold())
                if let target {
                    Text("\(target.comic.title) · \(target.issue.name) · Page \(index + 1)")
                        .lineLimit(2)
                }
                Text(message).foregroundStyle(.secondary)
                if running {
                    ProgressView()
                } else {
                    if let preview, !showHelp {
                        Button("Page looks right") {
                            TVReaderCache.shared.accept(preview, at: index, pages: pages,
                                                        source: TVComicSource(local: .batcave))
                            onAccept?(pages)
                            useBatCave()
                            dismiss()
                        }
                        Button("Still scrambled") { showHelp = true }
                    }
                    if showHelp {
                        Text("You can check batcave.biz on your phone. The QR opens the website only. It doesn’t sign in this TV. Retry here to check the TV’s own copy.")
                            .font(.callout)
                    }
                    Button("Retry on Apple TV") {
                        running = true
                        preview = nil
                        showHelp = false
                        attempt += 1
                    }
                }
                Button("Close") { dismiss() }
            }.frame(width: 790, alignment: .leading).buttonStyle(TVActionStyle())
            ZStack {
                if showHelp {
                    if let path = Bundle.main.path(forResource: "BatCaveLink", ofType: "png"),
                       let code = UIImage(contentsOfFile: path) {
                        Image(uiImage: code).resizable().interpolation(.none).frame(width: 380, height: 380)
                    }
                } else if let preview {
                    Image(uiImage: UIImage(cgImage: preview)).resizable().scaledToFit()
                }
            }.frame(width: 700, height: 880)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.045)).preferredColorScheme(.dark)
        .task(id: attempt) { await check() }
    }

    @MainActor private func check() async {
        let source = TVComicSource(local: .batcave)
        message = "Requesting a fresh page…"
        do {
            let list: [TVComicPage]
            var label = "Is this page readable?"
            if let target {
                list = try await source.pages(target.comic.remoteID, target.issue)
            } else {
                let feed = try await source.catalog(TVExtension.batcave.sourceID, page: 1, latest: true)
                guard let comic = feed.mangaList.first,
                      let issue = try await source.issues(comic.id, path: comic.url).first else {
                    throw TVSourceError.emptyIssue
                }
                label = "Sample · \(comic.title) · \(issue.name) · Page 1. Is this page readable?"
                list = try await source.pages(comic.id, issue)
            }
            try Task.checkCancellation()
            guard list.indices.contains(index), expectedCount == nil || expectedCount == list.count else {
                throw TVSourceError.emptyIssue
            }
            let image = try await TVReaderCache.shared.image(list[index], source: source, previewOnly: true)
            try Task.checkCancellation()
            pages = list
            preview = image
            message = label
        } catch {
            guard !Task.isCancelled else { return }
            showHelp = true
            switch error {
            case TVSourceError.verification: message = "BatCave denied this TV’s request."
            case TVSourceError.emptyIssue: message = "The issue changed or the requested page is unavailable."
            case is URLError: message = "Check the TV’s network connection."
            default: message = "Apple TV couldn’t load the page."
            }
        }
        running = false
        #if targetEnvironment(simulator)
        try? message.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("batcheck.txt"),
                           atomically: true, encoding: .utf8)
        #endif
    }
}
