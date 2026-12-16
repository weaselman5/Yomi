import AppKit
import SwiftUI

// Exercise the bundle lookup and the production layers, without injecting an image.
@main struct StartupFrames {
    @MainActor static func main() throws {
        guard let logo = PanelPunkStartup.artwork else { fatalError("No bundled PanelPunk logo") }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        for frame in [12, 27, 36, 42, 55] {
            let view = PanelPunkIntroFrame(logo: logo, elapsed: Double(frame) / 30)
                .frame(width: 560, height: 560).background(Color.black)
            let renderer = ImageRenderer(content: view)
            guard let image = renderer.cgImage else { fatalError("Startup render failed") }
            let pixels = NSBitmapImageRep(cgImage: image)
            let data = pixels.representation(using: .png, properties: [:])!
            try data.write(to: folder.appendingPathComponent("startup-\(frame).png"))
            var cream = 0, red = 0
            for y in stride(from: 0, to: 560, by: 2) {
                for x in stride(from: 0, to: 560, by: 2) {
                    guard let c = pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if (190..<330).contains(x), (215..<325).contains(y),
                       c.redComponent > 0.8, c.greenComponent > 0.8, c.blueComponent > 0.7 { cream += 1 }
                    if (355..<480).contains(x), y < 130,
                       c.redComponent > 0.7, c.greenComponent < 0.35 { red += 1 }
                }
            }
            print("Frame \(frame), skull pixels \(cream), bolt pixels \(red)")
            precondition(frame == 12 ? cream < 100 : cream > 500)
            precondition(frame < 36 ? red < 10 : red > 40)
        }
    }
}
