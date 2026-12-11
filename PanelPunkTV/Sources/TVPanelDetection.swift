import CoreGraphics
import Vision

// Ported from the PanelPunk iPad Guided View reader.
enum TVPanelDetection {
    // Row-first gutter detection for comics with staggered panel boundaries.
    // Work on a small RGBA raster so the full-resolution image stays untouched.
    private static func detectGutters(_ image: CGImage) -> [CGRect] {
        let w = 360
        let h = min(900, max(120, Int(Double(image.height) / Double(max(1, image.width)) * Double(w))))
        let stride = w * 4
        var pixels = [UInt8](repeating: 255, count: stride * h)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return [] }
        func paper(_ x: Int, _ y: Int) -> Bool {
            let i = y * stride + x * 4
            let a = Int(pixels[i]), b = Int(pixels[i+1]), c = Int(pixels[i+2])
            return min(a, min(b, c)) >= 225 && max(a, max(b, c)) - min(a, min(b, c)) <= 24
        }
        // Discard exterior white margins; isolated speckles do not set bounds.
        let rowInk = (0..<h).map { y in (0..<w).reduce(0) { $0 + (paper($1, y) ? 0 : 1) } }
        let colInk = (0..<w).map { x in (0..<h).reduce(0) { $0 + (paper(x, $1) ? 0 : 1) } }
        guard let top = rowInk.firstIndex(where: { $0 > w / 12 }),
              let bottom = rowInk.lastIndex(where: { $0 > w / 12 }),
              let left = colInk.firstIndex(where: { $0 > h / 12 }),
              let right = colInk.lastIndex(where: { $0 > h / 12 }),
              bottom - top > h / 2, right - left > w / 2 else { return [] }
        func divisions(_ low: Int, _ high: Int, minimum: Int, isGutter: (Int) -> Bool) -> [Range<Int>] {
            var pieces: [Range<Int>] = []
            var start = low
            var i = low
            while i < high {
                if !isGutter(i) { i += 1; continue }
                let first = i
                while i < high && isGutter(i) { i += 1 }
                // A gutter must be more than a single pixel, with substantial art on either side.
                if i - first >= 2 && first - start >= minimum && high - i >= minimum {
                    pieces.append(start..<first)
                    start = i
                }
            }
            if high - start >= minimum { pieces.append(start..<high) }
            return pieces
        }
        let rows = divisions(top, bottom + 1, minimum: max(12, h / 38)) { y in
            let count = (left...right).reduce(0) { $0 + (paper($1, y) ? 1 : 0) }
            return Double(count) / Double(right - left + 1) >= 0.91
        }
        var result: [CGRect] = []
        for row in rows {
            let cols = divisions(left, right + 1, minimum: max(24, w / 10)) { x in
                let count = row.reduce(0) { $0 + (paper(x, $1) ? 1 : 0) }
                return Double(count) / Double(row.count) >= 0.86
            }
            for col in cols {
                // Small margin includes irregular panel borders and speech balloons.
                let x = max(0, col.lowerBound - 2), y = max(0, row.lowerBound - 2)
                let endX = min(w, col.upperBound + 2), endY = min(h, row.upperBound + 2)
                result.append(CGRect(x: CGFloat(x) / CGFloat(w), y: CGFloat(y) / CGFloat(h),
                    width: CGFloat(endX - x) / CGFloat(w), height: CGFloat(endY - y) / CGFloat(h)))
            }
        }
        guard result.count >= 2, result.count <= 24,
              result.reduce(CGFloat.zero, { $0 + $1.width * $1.height }) > 0.48 else { return [] }
        return result
    }

    static func detect(_ cg: CGImage) -> [CGRect] {
        let gutters = detectGutters(cg)
        if gutters.count >= 2 { return gutters }
        let request = VNDetectRectanglesRequest()
        request.maximumObservations = 64
        request.minimumConfidence = 0.65
        request.minimumSize = 0.035
        request.minimumAspectRatio = 0.055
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
