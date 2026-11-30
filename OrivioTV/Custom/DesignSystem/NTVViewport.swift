import SwiftUI

enum NTVViewport {
    static let horizontalInset: CGFloat = 48
    static let posterGap: CGFloat = 24

    static func posterWidth(available: CGFloat, preferred: CGFloat) -> CGFloat {
        guard available.isFinite, preferred.isFinite, available > 0, preferred > 0 else { return 210 }
        let count = max(1, Int((available + posterGap) / (preferred + posterGap)))
        return max(1, (available - CGFloat(count - 1) * posterGap) / CGFloat(count))
    }
}

struct NTVFullWidthViewport: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.ignoresSafeArea(edges: .horizontal) }
        else { content }
    }
}

/// Reserve menu clearance on root pages, never on the NavigationStack itself.
/// A pushed detail gets the same full-screen viewport from its first frame;
/// removing the menu must not resize its image during the push transition.
struct NTVPageTopClearance: ViewModifier {
    var isHome = false
    @ScaledMetric(relativeTo: .body) private var topClearance: CGFloat = NTVDesign.topChromeClearance
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.navigationIsTop) private var navigationIsTop
    func body(content: Content) -> some View {
        content.padding(.top, navigationIsTop && theme.palette.id == NTVDesign.palette.id
                         ? topClearance : 0)
            .padding(.leading, !navigationIsTop && !isHome && theme.palette.id == NTVDesign.palette.id
                     ? NTVDesign.sidebarClearance : 0)
            // The clearance replaces the overscan margin instead of adding to
            // it: every tab starts on the same edge as Accueil.
            .ignoresSafeArea(edges: theme.palette.id == NTVDesign.palette.id ? .horizontal : [])
    }
}

/// The root owns this object without observing its artwork. Only the canvas
/// redraws when focus changes, preserving the catalog rows' rendering policy.
private struct NTVBackdropCanvasKey: EnvironmentKey {
    static let defaultValue: NTVBackdropCanvas? = nil
}
extension EnvironmentValues {
    /// Reporting layers need a reference, not a subscription to artwork.
    var ntvBackdropCanvas: NTVBackdropCanvas? {
        get { self[NTVBackdropCanvasKey.self] }
        set { self[NTVBackdropCanvasKey.self] = newValue }
    }
}

/// "Lumière" (owner's choice, 29 Nov 2026): the dominant colour of a title's
/// artwork, reduced to two readable uses. Nil for near-grey artwork, which
/// keeps the neutral palette.
struct NTVArtworkTint: Equatable, Sendable {
    let hue: Double
    let saturation: Double

    /// Page shade: as dark as the neutral background, so text keeps its contrast.
    var deep: Color { Color(hue: hue, saturation: 0.30 + 0.35 * saturation, brightness: 0.105) }

    /// Small accents. Its saturation drops until it is light enough to be
    /// read on the shade and to carry dark text (contrast above 7:1).
    var glow: Color {
        let (r, g, b) = glowComponents
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
    var glowComponents: (Double, Double, Double) {
        var s = 0.24 + 0.26 * saturation
        var rgb = Self.rgb(hue, s, 0.97)
        while Self.luminance(rgb) < 0.42, s > 0.02 {
            s -= 0.02
            rgb = Self.rgb(hue, s, 0.97)
        }
        return rgb
    }

    init(hue: Double, saturation: Double) {
        self.hue = hue
        self.saturation = min(max(saturation, 0), 1)
    }

    init?(_ image: UIImage) {
        guard let source = image.cgImage else { return nil }
        let width = 32, height = 18
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let bins = 24
        var weight = [Double](repeating: 0, count: bins)
        var colour = [Double](repeating: 0, count: bins)
        var angle = [(x: Double, y: Double)](repeating: (0, 0), count: bins)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let high = max(r, g, b), delta = high - min(r, g, b)
            guard high > 0.10, delta / high > 0.14 else { continue }
            let sector = high == r ? (g - b) / delta : high == g ? (b - r) / delta + 2 : (r - g) / delta + 4
            let hue = (sector / 6 + 1).truncatingRemainder(dividingBy: 1)
            let s = delta / high, w = s * high
            let bin = min(bins - 1, Int(hue * Double(bins)))
            weight[bin] += w
            colour[bin] += w * s
            angle[bin].x += w * cos(hue * 2 * .pi)
            angle[bin].y += w * sin(hue * 2 * .pi)
        }
        func around(_ bin: Int) -> [Int] { [(bin + bins - 1) % bins, bin, (bin + 1) % bins] }
        func total(_ bin: Int) -> Double { around(bin).reduce(0) { $0 + weight[$1] } }
        guard let best = (0..<bins).max(by: { total($0) < total($1) }),
              total(best) / Double(width * height) > 0.02 else { return nil }
        let x = around(best).reduce(0) { $0 + angle[$1].x }, y = around(best).reduce(0) { $0 + angle[$1].y }
        self.init(hue: (atan2(y, x) / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1),
                  saturation: around(best).reduce(0) { $0 + colour[$1] } / total(best))
    }

    static func luminance(_ c: (Double, Double, Double)) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.0) + 0.7152 * linear(c.1) + 0.0722 * linear(c.2)
    }
    private static func rgb(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
        func channel(_ n: Double) -> Double {
            let k = (n + h * 6).truncatingRemainder(dividingBy: 6)
            return v - v * s * max(0, min(k, 4 - k, 1))
        }
        return (channel(5), channel(3), channel(1))
    }
}

/// Separate from the artwork URL: only small leaves observe the colour, never
/// the catalog rows. Each title is measured once, off the main thread, on the
/// bitmap that is already decoded for display.
@MainActor final class NTVCanvasTint: ObservableObject {
    @Published private(set) var value: NTVArtworkTint?
    private(set) var url: String?
    private static var known: [String: NTVArtworkTint?] = [:]

    /// An unmeasured title keeps the previous colour until its own is ready,
    /// so browsing never flashes through grey.
    func show(_ url: String?) {
        self.url = url
        guard let url else { set(nil); return }
        if let measured = Self.known[url] { set(measured) }
    }
    func learn(_ image: UIImage, for url: String) async {
        if Self.known[url] == nil {
            let tint = await Task.detached(priority: .utility) { NTVArtworkTint(image) }.value
            if Self.known.count >= 128 { Self.known.removeAll() }
            Self.known.updateValue(tint, forKey: url)
        }
        if self.url == url, let measured = Self.known[url] { set(measured) }
    }
    static func forget() { known.removeAll() }
    private func set(_ tint: NTVArtworkTint?) { if value != tint { value = tint } }
}

struct NTVTintObserver<Content: View>: View {
    @ObservedObject var store: NTVCanvasTint
    @ObservedObject private var performance = PerformanceSettingsStore.shared
    @ViewBuilder let content: (NTVArtworkTint?) -> Content

    init(store: NTVCanvasTint, @ViewBuilder content: @escaping (NTVArtworkTint?) -> Content) {
        self.store = store
        self.content = content
    }

    var body: some View {
        let tint = performance.settings.lumiere ? store.value : nil
        // No fade: redrawing two full-screen gradients while the picture
        // dissolves cost frames on Left/Right (bench run 46305416869).
        content(tint).animation(nil, value: tint)
    }
}

/// Reads the current page's colour; neutral where no canvas is installed.
struct NTVTinted<Content: View>: View {
    @Environment(\.ntvBackdropCanvas) private var canvas
    @ViewBuilder let content: (NTVArtworkTint?) -> Content
    var body: some View {
        if let canvas { NTVTintObserver(store: canvas.tint, content: content) } else { content(nil) }
    }
}

@MainActor final class NTVBackdropCanvas: ObservableObject {
    @Published private(set) var url: String? {
        didSet { if url != oldValue { tint.show(url) } }
    }
    /// Not published here: rows and pages holding the canvas are not redrawn.
    let tint = NTVCanvasTint()
    private var active: String?
    private var images: [String: String] = [:]
    private var pending: Task<Void, Never>?
    private let settleDelay: Duration

    init(settleDelay: Duration = .milliseconds(180)) { self.settleDelay = settleDelay }

    func activate(_ identifier: String?) {
        guard active != identifier else { return }
        pending?.cancel()
        active = identifier
        let next = identifier.flatMap { images[$0] }
        if url != next { url = next }
    }
    func update(_ identifier: String, url: String?) {
        images[identifier] = url
        guard active == identifier else { return }
        // Cancel before equality: X → Y → X must cancel the pending Y.
        pending?.cancel()
        guard self.url != url else { return }
        // First artwork and explicitly cleared artwork do not wait.
        guard self.url != nil, url != nil else { self.url = url; return }
        pending = Task { @MainActor [weak self, settleDelay] in
            do { try await Task.sleep(for: settleDelay) } catch { return }
            guard let self, !Task.isCancelled, self.active == identifier,
                  self.images[identifier] == url, self.url != url else { return }
            self.url = url
        }
    }
    func clear() { pending?.cancel(); images = [:]; url = nil; NTVCanvasTint.forget() }
}

/// Dark under the titles, open on the right; a shade at the top keeps the
/// page controls readable on bright artwork.
private struct NTVCanvasShade: View {
    let colour: Color
    var body: some View {
        ZStack {
            LinearGradient(stops: [.init(color: colour.opacity(0.94), location: 0),
                                   .init(color: colour.opacity(0.84), location: 0.28),
                                   .init(color: colour.opacity(0.62), location: 0.48),
                                   .init(color: colour.opacity(0.34), location: 0.68),
                                   .init(color: colour.opacity(0.18), location: 0.84),
                                   .init(color: colour.opacity(0.12), location: 1)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: colour.opacity(0.50), location: 0),
                                   .init(color: colour.opacity(0.22), location: 0.18),
                                   .init(color: colour.opacity(0.34), location: 0.36),
                                   .init(color: colour.opacity(0.78), location: 0.62),
                                   .init(color: colour.opacity(0.98), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
    }
}

struct NTVCanvasBackdrop: View {
    @ObservedObject var canvas: NTVBackdropCanvas
    @ObservedObject private var performance = PerformanceSettingsStore.shared
    var body: some View {
        let _ = NTVRenderProbe.evaluated(.canvas)
        GeometryReader { geometry in
            ZStack {
                NTVDesign.background
                if performance.settings.heroBackdrop, let url = canvas.url {
                    RemoteImage(url: url, maxDimension: geometry.size.width,
                                maxPixels: PerformanceProfile.backdropPixelCap,
                                onImage: { await canvas.tint.learn($0, for: url) })
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    NTVTintObserver(store: canvas.tint) { NTVCanvasShade(colour: $0?.deep ?? NTVDesign.background) }
                }
            }
        }
        .ignoresSafeArea()
        .ntvSeasonalDecor(.stage)
        // The edge ornament uses the screen edge, not the inset content area.
        // It cannot drift onto a shelf's See All control as that shelf scrolls.
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Fond plein écran")
        .accessibilityIdentifier("ntv.canvas")
    }
}
