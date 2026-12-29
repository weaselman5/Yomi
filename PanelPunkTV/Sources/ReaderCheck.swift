#if targetEnvironment(simulator)
import SwiftUI
import UIKit

// Exercise the real focused reader without relying on an external comic host.
struct ReaderCheck: View {
    static let url = URL(string: "https://reader.invalid/test")!
    static func page() -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1350), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 1350))
            for (i, color) in [UIColor.systemIndigo, .systemRed, .systemTeal].enumerated() {
                let y = CGFloat(i * 440 + 25)
                color.setFill()
                context.fill(CGRect(x: 20, y: y, width: 860, height: 420))
                ("Panel \(i + 1)" as NSString).draw(at: CGPoint(x: 80, y: y + 130),
                    withAttributes: [.font: UIFont.boldSystemFont(ofSize: 100), .foregroundColor: UIColor.white])
            }
        }.cgImage!
    }
    var body: some View {
        let guided = ProcessInfo.processInfo.arguments.contains("-guided")
        TVComicReader(title: "Reader check", issue: "1",
                      pages: [TVComicPage(id: "1", url: Self.url)],
                      source: TVComicSource(local: .batcave),
                      progress: TVReadingProgress(panel: guided ? 1 : 0, mode: guided ? .guided : .full)) { _, _ in }
            .preferredColorScheme(.dark)
    }
}
#endif
