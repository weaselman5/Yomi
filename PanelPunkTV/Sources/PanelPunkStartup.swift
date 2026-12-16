import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The app owns this flag so returning to the foreground never replays the intro.
struct PanelPunkStartup: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var start = Date()
    @State private var settled = false

    // TV ships a standalone PNG like the Home wordmark. Mobile and Catalyst
    // store the same art in Assets.car. Decode once before showing the bubble.
    @MainActor static let artwork: Image? = {
        #if canImport(UIKit)
        let file = Bundle.main.path(forResource: "panelpunk-logo", ofType: "png")
        guard let image = file.flatMap({ UIImage(contentsOfFile: $0) }) ?? UIImage(named: "panelpunk-logo")
        else { return nil }
        return Image(uiImage: image).renderingMode(.original)
        #else
        guard let url = Bundle.main.url(forResource: "panelpunk-logo", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        return Image(nsImage: image).renderingMode(.original)
        #endif
    }()

    func body(content: Content) -> some View {
        let showing = isPresented && Self.artwork != nil
        content
            .disabled(showing)
            .accessibilityHidden(showing)
            .overlay {
                if showing, let logo = Self.artwork {
                    GeometryReader { proxy in
                        let size = min(maxSize, min(proxy.size.width, proxy.size.height) * 0.78)
                        ZStack {
                            Color.black
                            if reduceMotion || settled {
                                logo.resizable().scaledToFit().frame(width: size, height: size)
                            } else {
                                TimelineView(.animation) { tick in
                                    PanelPunkIntroFrame(logo: logo, elapsed: tick.date.timeIntervalSince(start))
                                        .frame(width: size, height: size)
                                }
                            }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .transition(.opacity)
                    .task(id: reduceMotion) {
                        start = Date()
                        settled = reduceMotion
                        do {
                            if !reduceMotion {
                                try await Task.sleep(for: .milliseconds(1580))
                                // Always display the complete logo even if startup work
                                // interrupted the animation timeline.
                                settled = true
                            }
                            try await Task.sleep(for: .milliseconds(500))
                        } catch { return }
                        withAnimation(.easeOut(duration: 0.22)) { isPresented = false }
                    }
                }
            }
            .onChange(of: phase) { _, phase in
                if phase == .background { isPresented = false }
            }
    }

    private var maxSize: CGFloat {
        #if os(tvOS)
        return 560
        #else
        return 480
        #endif
    }
}

/// All positions are in the approved 1024-point logo's coordinate system.
/// A single clock keeps the stages in sync when launch work drops a frame.
struct PanelPunkIntroFrame: View {
    let logo: Image
    let elapsed: TimeInterval

    private func ramp(_ start: Double, _ duration: Double) -> Double {
        min(1, max(0, (elapsed - start) / duration))
    }

    private func pop(_ start: Double, _ duration: Double) -> Double {
        let t = ramp(start, duration)
        return 1 - pow(1 - t, 3) * cos(8 * t)
    }

    var body: some View {
        GeometryReader { proxy in
            let unit = proxy.size.width / 1024
            let finish = ramp(1.46, 0.12)
            ZStack {
                if finish < 1 {
                    backgroundArt
                    reveal(Self.skull, at: 0.54, x: 481, y: 532, unit: unit, skull: true)
                    reveal(Self.boltA, at: 1.06, x: 673, y: 245, unit: unit)
                    reveal(Self.boltB, at: 1.21, x: 735, y: 239, unit: unit)
                }
                logo.resizable().opacity(finish)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    // Render the image layers as native SwiftUI images, independent of Canvas
    // texture resolution. The last frame is the unmasked original.
    @ViewBuilder private func reveal(_ outline: Path, at time: Double, x: CGFloat, y: CGFloat,
                                     unit: CGFloat, skull: Bool = false) -> some View {
        if elapsed > time {
            let amount = pop(time, skull ? 0.42 : 0.22)
            let scale = skull ? 0.22 + 0.78 * amount : 0.1 + 0.9 * amount
            logo.resizable()
                .clipShape(outline.applying(CGAffineTransform(scaleX: unit, y: unit)))
                .scaleEffect(scale, anchor: UnitPoint(x: x / 1024, y: y / 1024))
                .offset(y: skull ? 88 * unit * (1 - amount) : 0)
                .opacity(ramp(time, 0.09))
        }
    }

    private var backgroundArt: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 1024, y: size.height / 1024)
            let power = 1 - pow(1 - ramp(0.12, 0.36), 3)
            var balloon = context
            balloon.opacity = ramp(0.12, 0.09)
            balloon.translateBy(x: 512, y: 512)
            balloon.scaleBy(x: 0.04 + 0.96 * power, y: 0.008 + 0.992 * power)
            balloon.translateBy(x: -512, y: -512)
            balloon.stroke(Self.bubble, with: .color(.white), lineWidth: 74)
            balloon.stroke(Self.bubble, with: .color(.black), lineWidth: 32)
            balloon.fill(Self.bubble, with: .color(Color(red: 1, green: 0, blue: 0.04)))
            balloon.clip(to: Self.bubble)
            balloon.fill(Self.dots, with: .color(.black))

            let width = 12 + 560 * ramp(0, 0.2)
            var beam = context
            beam.opacity = 1 - ramp(0.12, 0.13)
            beam.addFilter(.shadow(color: .red, radius: 16))
            beam.fill(Path(roundedRect: CGRect(x: 512 - width / 2, y: 509, width: width, height: 6),
                           cornerRadius: 3), with: .color(.white))
        }
    }

    private static let bubble = Path { p in
        p.move(to: CGPoint(x: 291, y: 290))
        p.addLine(to: CGPoint(x: 722, y: 290))
        p.addArc(center: CGPoint(x: 722, y: 416), radius: 126, startAngle: .degrees(-90), endAngle: .zero, clockwise: false)
        p.addLine(to: CGPoint(x: 848, y: 629))
        p.addArc(center: CGPoint(x: 722, y: 629), radius: 126, startAngle: .zero, endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: 401, y: 755))
        p.addLine(to: CGPoint(x: 286, y: 845))
        p.addLine(to: CGPoint(x: 328, y: 755))
        p.addLine(to: CGPoint(x: 291, y: 755))
        p.addArc(center: CGPoint(x: 291, y: 629), radius: 126, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: 165, y: 416))
        p.addArc(center: CGPoint(x: 291, y: 416), radius: 126, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
    }

    private static let dots = Path { p in
        for row in 0...32 {
            for col in 0...25 {
                let x = CGFloat(157 + 28 * col + 14 * (row % 2))
                let y = CGFloat(288 + 15 * row)
                let radius = min(12, max(0, (abs(x - 449) + abs(y - 450) - 225) / 36))
                if radius > 0.5 {
                    p.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
                }
            }
        }
    }

    // Clip the original art so the skull and each bolt can move independently.
    private static let skull = Path { p in
        p.move(to: CGPoint(x: 298, y: 116))
        p.addQuadCurve(to: CGPoint(x: 453, y: 86), control: CGPoint(x: 376, y: 59))
        p.addCurve(to: CGPoint(x: 702, y: 439), control1: CGPoint(x: 613, y: 132), control2: CGPoint(x: 742, y: 256))
        p.addQuadCurve(to: CGPoint(x: 608, y: 603), control: CGPoint(x: 712, y: 577))
        p.addQuadCurve(to: CGPoint(x: 559, y: 670), control: CGPoint(x: 638, y: 666))
        p.addLine(to: CGPoint(x: 561, y: 708))
        p.addQuadCurve(to: CGPoint(x: 346, y: 694), control: CGPoint(x: 461, y: 745))
        p.addLine(to: CGPoint(x: 350, y: 659))
        p.addQuadCurve(to: CGPoint(x: 339, y: 596), control: CGPoint(x: 316, y: 646))
        p.addCurve(to: CGPoint(x: 386, y: 330), control1: CGPoint(x: 249, y: 515), control2: CGPoint(x: 280, y: 380))
        p.closeSubpath()
    }

    private static let boltA = Path { p in
        p.addLines([CGPoint(x: 648, y: 180), CGPoint(x: 752, y: 40), CGPoint(x: 773, y: 123), CGPoint(x: 672, y: 248),
                    CGPoint(x: 668, y: 225)])
        p.closeSubpath()
    }
    private static let boltB = Path { p in
        p.addLines([CGPoint(x: 730, y: 242), CGPoint(x: 748, y: 186), CGPoint(x: 857, y: 117), CGPoint(x: 825, y: 190)])
        p.closeSubpath()
    }
}
