import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Keep the intro outside Home's scrolling and loading tasks. The app owns
/// isPresented so foregrounding or refreshing the library cannot replay it.
struct PanelPunkStartup: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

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
        Group {
            if isPresented, let logo = Self.artwork {
                // Mount the shelves only after the intro. Initial library layout,
                // cover decoding and discovery must not compete with the animation.
                IntroScreen(logo: logo, reduceMotion: reduceMotion, isPresented: $isPresented)
                    .transition(.opacity)
            } else {
                content
            }
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { isPresented = false }
        }
    }
}

private struct IntroScreen: View {
    let logo: Image
    let reduceMotion: Bool
    @Binding var isPresented: Bool
    @State private var started = false
    @State private var elapsed: TimeInterval = 0

    var body: some View {
        GeometryReader { proxy in
            let size = min(maxSize, min(proxy.size.width, proxy.size.height) * 0.78)
            ZStack {
                Color.black
                if reduceMotion {
                    logo.resizable().scaledToFit().frame(width: size, height: size)
                } else {
                    PanelPunkIntroFrame(logo: logo, elapsed: elapsed)
                        .frame(width: size, height: size)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .onAppear { startOnce() }
    }

    // Use a fixed deadline independent of the animation and of cancellable
    // SwiftUI view tasks. Only the five stage changes need main-thread work.
    private func startOnce() {
        guard !started else { return }
        started = true
        let start = DispatchTime.now()
        DispatchQueue.main.asyncAfter(deadline: start + (reduceMotion ? 0.5 : 2.08)) {
            guard isPresented else { return }
            withAnimation(.easeOut(duration: 0.22)) { isPresented = false }
        }
        guard !reduceMotion else { return }
        for time in PanelPunkIntroFrame.stages {
            DispatchQueue.main.asyncAfter(deadline: start + time) {
                guard isPresented else { return }
                elapsed = time
            }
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

struct PanelPunkIntroFrame: View {
    let logo: Image
    let elapsed: TimeInterval

    static let bubbleTime = 0.12, skullTime = 0.54, firstBolt = 1.06, secondBolt = 1.21, finish = 1.46
    static let stages = [bubbleTime, skullTime, firstBolt, secondBolt, finish]

    var body: some View {
        GeometryReader { proxy in
            let unit = proxy.size.width / 1024
            let open = elapsed >= Self.bubbleTime
            let complete = elapsed >= Self.finish
            ZStack {
                ZStack {
                    Capsule().fill(.white)
                        .frame(width: 560 * unit, height: 6 * unit)
                        .shadow(color: .red, radius: 16 * unit)
                        .opacity(open ? 0 : 1)
                        .animation(.easeOut(duration: 0.13), value: open)
                    backgroundArt
                        .scaleEffect(x: open ? 1 : 0.04, y: open ? 1 : 0.008)
                        .opacity(open ? 1 : 0)
                        .animation(.easeOut(duration: 0.36), value: open)
                    reveal(Self.skull, at: Self.skullTime, x: 481, y: 532, unit: unit, skull: true)
                    reveal(Self.boltA, at: Self.firstBolt, x: 673, y: 245, unit: unit)
                    reveal(Self.boltB, at: Self.secondBolt, x: 735, y: 239, unit: unit)
                }
                .opacity(complete ? 0 : 1)
                // The final image never depends on the bubble or a mask.
                logo.resizable().opacity(complete ? 1 : 0)
            }
            .animation(.easeOut(duration: 0.12), value: complete)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private func reveal(_ outline: Path, at time: Double, x: CGFloat, y: CGFloat,
                        unit: CGFloat, skull: Bool = false) -> some View {
        let visible = elapsed >= time
        return logo.resizable()
            .clipShape(outline.applying(CGAffineTransform(scaleX: unit, y: unit)))
            .scaleEffect(visible ? 1 : 0.22, anchor: UnitPoint(x: x / 1024, y: y / 1024))
            .offset(y: skull && !visible ? 88 * unit : 0)
            .opacity(visible ? 1 : 0)
            .animation(.spring(duration: skull ? 0.42 : 0.22, bounce: 0.24), value: visible)
    }

    // Draw the static halftone once and animate its transform. The skull
    // and lightning are native image layers, independent of Canvas textures.
    private var backgroundArt: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 1024, y: size.height / 1024)
            context.stroke(Self.bubble, with: .color(.white), lineWidth: 74)
            context.stroke(Self.bubble, with: .color(.black), lineWidth: 32)
            context.fill(Self.bubble, with: .color(Color(red: 1, green: 0, blue: 0.04)))
            context.clip(to: Self.bubble)
            context.fill(Self.dots, with: .color(.black))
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
