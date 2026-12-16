import SwiftUI
import ImageIO
import UIKit

/// Compare independent TV requests before and after the viewer uses Safari.
/// The QR is a public URL. There is no pairing, browser state transfer or phone relay.
struct BatCaveCheck: View {
    @Environment(\.dismiss) private var dismiss
    @State private var baseline: Result?
    @State private var followup: Result?
    @State private var running = false
    @State private var stage = ""
    @State private var attempt = 0
    let useBatCave: () -> Void

    private struct Result {
        var popular = "Waiting"
        var latest = "Waiting"
        var page = "Waiting"
        var readable = false
    }

    var body: some View {
        HStack(alignment: .center, spacing: 85) {
            VStack(alignment: .leading, spacing: 26) {
                Text("PANELPUNK   /   APPLE TV").font(.caption.bold()).foregroundStyle(.secondary)
                Text("BatCave verification test").font(.largeTitle.bold())
                Text("Can this TV read on its own after you verify on iPhone?")
                    .foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 45, verticalSpacing: 16) {
                    GridRow { Text("TV request"); Text("Before"); Text("After") }.foregroundStyle(.secondary)
                    GridRow { Text("Popular"); Text(baseline?.popular ?? "—"); Text(followup?.popular ?? "—") }
                    GridRow { Text("Latest"); Text(baseline?.latest ?? "—"); Text(followup?.latest ?? "—") }
                    GridRow { Text("First page"); Text(baseline?.page ?? "—"); Text(followup?.page ?? "—") }
                }.font(.callout).padding(.vertical, 16)
                if running {
                    HStack { ProgressView(); Text(stage) }
                } else if let after = followup {
                    Text(after.readable ? "The TV decoded a page. Try another issue with the phone locked."
                         : "The TV couldn’t confirm independent reading. Look for access errors or a missing page above.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if baseline?.readable == true {
                    Text("The TV already has access. Repeat this test when BatCave asks for verification.")
                        .font(.callout)
                }
                HStack(spacing: 25) {
                    if !running && baseline != nil {
                        if (followup ?? baseline)?.readable == true {
                            Button("Open BatCave") { useBatCave(); dismiss() }
                        } else {
                            Button(followup == nil ? "Test TV after verification" : "Retry TV test") { attempt += 1 }
                        }
                    }
                    Button("Close") { dismiss() }
                }.buttonStyle(TVActionStyle())
            }.frame(maxWidth: 950, alignment: .leading)
            VStack(spacing: 23) {
                if baseline != nil {
                    if let path = Bundle.main.path(forResource: "BatCaveLink", ofType: "png"),
                       let code = UIImage(contentsOfFile: path) {
                        Image(uiImage: code).renderingMode(.original).resizable().interpolation(.none)
                            .frame(width: 330, height: 330)
                    }
                    Text("batcave.biz").font(.headline)
                    Text("1. Use the same Wi-Fi as Apple TV.\n2. Scan or open batcave.biz on iPhone and complete any browser check.\n3. Confirm comics appear, then lock your phone and test the TV.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text("No cookies or pages are sent from your phone.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Wait for the first TV check before opening BatCave on your phone.").font(.headline)
                }
            }.padding(38).frame(width: 560)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 32))
        }
        .padding(70).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.045)).preferredColorScheme(.dark)
        .task(id: attempt) {
            running = true
            let result = await check()
            guard !Task.isCancelled else { return }
            if attempt == 0 { baseline = result } else { followup = result }
            running = false
            #if targetEnvironment(simulator)
            let summary = "Popular \(result.popular), Latest \(result.latest), page \(result.page)"
            try? summary.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("batcheck.txt"),
                               atomically: true, encoding: .utf8)
            #endif
        }
    }

    private func failure(_ error: Error) -> String {
        if case TVSourceError.verification = error { return "Access denied" }
        if case TVSourceError.invalidImage = error { return "Invalid image" }
        if error is URLError { return "Network error" }
        return "Request failed"
    }

    @MainActor private func check() async -> Result {
        let source = TVComicSource(local: .batcave)
        var result = Result()
        var first: SuwayomiMangaItem?
        for latest in [false, true] {
            if Task.isCancelled { return result }
            stage = latest ? "Checking Latest…" : "Checking Popular…"
            let summary: String
            do {
                let feed = try await source.catalog(TVExtension.batcave.sourceID, page: 1, latest: latest)
                if first == nil { first = feed.mangaList.first }
                summary = "\(feed.mangaList.count) titles"
            } catch { summary = failure(error) }
            if latest { result.latest = summary } else { result.popular = summary }
        }
        guard let first, !Task.isCancelled else { result.page = "No catalog"; return result }
        stage = "Opening the first issue on Apple TV…"
        do {
            guard let issue = try await source.issues(first.id, path: first.url).first else {
                result.page = "No issues"; return result
            }
            guard let page = try await source.pages(first.id, issue).first else {
                result.page = "No pages"; return result
            }
            let bytes = try await source.request(page.url, headers: page.headers, fresh: true)
            guard let input = CGImageSourceCreateWithData(bytes as CFData, nil),
                  CGImageSourceCreateThumbnailAtIndex(input, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 512,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) != nil else { throw TVSourceError.invalidImage }
            result.page = "Decoded"
            result.readable = true
        } catch { result.page = failure(error) }
        return result
    }
}
