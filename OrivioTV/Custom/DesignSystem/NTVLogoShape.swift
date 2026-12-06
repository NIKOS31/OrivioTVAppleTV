import UIKit

/// Whether a title logo reads well at the detail page's size, or whether the
/// title set in text is the better choice (audit D6, 5 Dec 2026): some logos
/// are drawn on two lines set off from each other ("YOU CAN SEE" over
/// "EVERYTHING", neither aligned nor centred), others are so wide that the
/// letters end up tiny. A stacked logo whose lines share an edge or a centre,
/// or a title with a small tagline under it, is kept.
enum NTVLogoShape {
    enum Verdict: Equatable { case keep, useText }

    /// Verdicts by logo URL, written off the main thread and read in `body`.
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var verdicts: [String: Verdict] = [:]
    }
    private static let store = Store()

    /// A verdict already reached for this logo URL, so a second visit decides
    /// on the first frame.
    static func cached(_ key: String) -> Verdict? {
        store.lock.lock(); defer { store.lock.unlock() }
        return store.verdicts[key]
    }

    static func verdict(for image: UIImage, key: String) -> Verdict {
        if let known = cached(key) { return known }
        let result = analyze(image)
        store.lock.lock()
        if store.verdicts.count > 300 { store.verdicts.removeAll() }
        store.verdicts[key] = result
        store.lock.unlock()
        return result
    }

    /// Reads the logo's coverage on a small copy (240 px wide).
    static func analyze(_ image: UIImage) -> Verdict {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else { return .keep }
        let width = 240
        let height = min(240, max(4, Int((Double(cg.height) / Double(cg.width) * Double(width)).rounded())))
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return .keep }
        var alpha = [UInt8](repeating: 0, count: width * height)
        for index in 0 ..< width * height { alpha[index] = rgba[index * 4 + 3] }
        return verdict(alpha: alpha, width: width, height: height)
    }

    /// The rule itself, on an alpha map (row-major, any orientation of rows:
    /// only the bands and their horizontal extents matter).
    static func verdict(alpha: [UInt8], width: Int, height: Int) -> Verdict {
        guard width > 0, height > 0, alpha.count == width * height else { return .keep }
        let ink: (Int, Int) -> Bool = { x, y in alpha[y * width + x] > 40 }

        // Rows that carry ink, and the whole inked box.
        var rowHasInk = [Bool](repeating: false, count: height)
        var top = height, bottom = -1, left = width, right = -1
        for y in 0 ..< height {
            for x in 0 ..< width where ink(x, y) {
                rowHasInk[y] = true
                top = min(top, y); bottom = max(bottom, y)
                left = min(left, x); right = max(right, x)
            }
        }
        guard bottom >= top, right >= left else { return .keep }
        let inkWidth = right - left + 1, inkHeight = bottom - top + 1

        // Far wider than tall: at 480 pt the letters end up too small to read.
        if Double(inkWidth) / Double(inkHeight) > 11 { return .useText }

        // Lines of text: runs of inked rows, joined across gaps too thin to
        // separate two lines (the dot of an i, a thin stroke).
        let minGap = max(2, inkHeight / 16)
        var bands: [(top: Int, bottom: Int)] = []
        var y = top
        while y <= bottom {
            guard rowHasInk[y] else { y += 1; continue }
            var end = y
            while end + 1 <= bottom, rowHasInk[end + 1] { end += 1 }
            if let last = bands.last, y - last.bottom - 1 < minGap {
                bands[bands.count - 1].bottom = end
            } else {
                bands.append((y, end))
            }
            y = end + 1
        }
        // Only lines of comparable size count: a small tagline is not a line.
        let tallest = bands.map { $0.bottom - $0.top + 1 }.max() ?? 0
        let lines = bands.filter { Double($0.bottom - $0.top + 1) >= Double(tallest) * 0.6 }
        guard lines.count >= 2 else { return .keep }

        let extents = lines.map { band -> (left: Int, right: Int) in
            var l = width, r = -1
            for row in band.top ... band.bottom {
                for x in 0 ..< width where ink(x, row) { l = min(l, x); r = max(r, x) }
            }
            return (l, r)
        }
        let tolerance = Double(inkWidth) * 0.08
        for (a, b) in zip(extents, extents.dropFirst()) {
            let sameLeft = abs(Double(a.left - b.left)) <= tolerance
            let sameRight = abs(Double(a.right - b.right)) <= tolerance
            let sameCentre = abs(Double(a.left + a.right) / 2 - Double(b.left + b.right) / 2) <= tolerance
            if !(sameLeft || sameRight || sameCentre) { return .useText }
        }
        return .keep
    }
}
