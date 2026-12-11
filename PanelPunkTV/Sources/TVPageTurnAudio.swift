import Foundation

// Ported from the PanelPunk iPad reader.
enum TVPageTurnAudio {
    // Short synthesized paper rustle, no network or external audio asset.
    static func pageTurnAudio() -> Data {
        let rate = 22050
        let count = rate / 4
        var pcm = Data()
        var seed: UInt32 = 719
        var previous = 0.0
        for i in 0..<count {
            seed = seed &* 1664525 &+ 1013904223
            let noise = Double(seed) / Double(UInt32.max) * 2 - 1
            let t = Double(i) / Double(count)
            let envelope = sin(Double.pi * t) * (0.55 + 0.45 * sin(t * 19) * sin(t * 19))
            let sample = Int16(max(-32767, min(32767, (noise - previous * 0.7) * envelope * 3600)))
            previous = noise
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { pcm.append(contentsOf: $0) }
        }
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ n: T) {
            var le = n.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + pcm.count))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: "data".utf8); append(UInt32(pcm.count)); data.append(pcm)
        return data
    }
}
