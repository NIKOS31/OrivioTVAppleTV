import SwiftUI

/// One presentation per app process, including when a scene is reconstructed.
@MainActor final class NTVLaunchSession {
    static let shared = NTVLaunchSession()
    private var presented = false
    func claim() -> Bool {
        guard !presented else { return false }
        presented = true
        return true
    }
}

/// True while the launch mark still owns the screen: the welcome, profile and
/// release-notes covers wait for it instead of hiding it.
private struct NTVLaunchActiveKey: EnvironmentKey { static let defaultValue = false }
/// True while the mark flies to the navigation, so the real one does not show twice.
private struct NTVLaunchMarkHiddenKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var ntvLaunchActive: Bool {
        get { self[NTVLaunchActiveKey.self] }
        set { self[NTVLaunchActiveKey.self] = newValue }
    }
    var ntvLaunchMarkHidden: Bool {
        get { self[NTVLaunchMarkHiddenKey.self] }
        set { self[NTVLaunchMarkHiddenKey.self] = newValue }
    }
}

/// Where the navigation draws its nTV mark: the launch mark lands there.
struct NTVLaunchMarkAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// Raised by the root when a cover (welcome, profiles, release notes) will open
/// at launch: the mark then hands over to it instead of revealing Home.
struct NTVLaunchCoverPendingKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// The navigation's nTV mark: the launch mark's landing spot, hidden while it flies.
private struct NTVLaunchMarkTarget: ViewModifier {
    @Environment(\.ntvLaunchMarkHidden) private var hidden
    func body(content: Content) -> some View {
        content
            .opacity(hidden ? 0 : 1)
            .anchorPreference(key: NTVLaunchMarkAnchorKey.self, value: .bounds) { $0 }
    }
}

extension View {
    func ntvLaunchMarkTarget() -> some View { modifier(NTVLaunchMarkTarget()) }
}

/// Build 59, 5 Dec 2026: under a second, and Home loads from the first frame.
/// The old introduction (about 3 s) mounted the app only once it ended, so
/// every launch waited for it before Home even started loading, and the owner
/// no longer liked it. Now the large mark appears in the centre, then flies
/// into the navigation's own mark while Home fades in behind it. When a cover
/// opens at launch, the mark stays on its dark screen and the cover takes over.
/// Bundled mark and one solid fill only: no video, shader or gradient.
@MainActor struct NTVLaunchPresentation: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false
    @State private var entered = false
    @State private var flying = false
    @State private var landed = false
    @State private var released = false
    @State private var coverPending = false

    /// The overlay's mark: NTVWordmark(size: 156) is 280.8 points wide.
    private static let markSize: CGFloat = 156

    init() {
        var enabled = true
        #if DEBUG
        enabled = !ProcessInfo.processInfo.arguments.contains(where: {
            $0.contains("Demo") || $0.contains("Probe")
        })
        #endif
        _visible = State(initialValue: enabled && NTVLaunchSession.shared.claim())
    }

    func body(content: Content) -> some View {
        content
            .environment(\.ntvLaunchActive, visible && !released)
            .environment(\.ntvLaunchMarkHidden, visible && !landed)
            .onPreferenceChange(NTVLaunchCoverPendingKey.self) { coverPending = $0 }
            .overlayPreferenceValue(NTVLaunchMarkAnchorKey.self) { anchor in
                if visible {
                    GeometryReader { proxy in
                        launchLayer(in: proxy, target: anchor.map { proxy[$0] })
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                // Ignore the transient inactive phase during scene creation.
                // Going home consumes this launch; activation cannot replay it.
                if phase == .background { visible = false }
            }
            .task {
                guard visible else { return }
                do { try await run() } catch { visible = false }
            }
    }

    private func launchLayer(in proxy: GeometryProxy, target: CGRect?) -> some View {
        let centre = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
        let screen = CGRect(origin: .zero, size: proxy.size)
        // Only a mark actually on screen is a landing spot: an auto-hidden
        // rail keeps its mark off the edge.
        let landing = target.flatMap { screen.contains(CGPoint(x: $0.midX, y: $0.midY)) ? $0 : nil }
        let lands = landing != nil && !coverPending && !reduceMotion
        let landingScale = landing.map { $0.width / (Self.markSize * 1.8) } ?? 1
        let markScale: CGFloat = reduceMotion ? 1
            : flying ? (lands ? landingScale : 0.86) : entered ? 1 : 0.92
        let markOpacity: Double = !entered ? 0 : flying && !lands && !coverPending ? 0 : 1
        let backdropOpacity: Double = flying && !coverPending ? 0 : 1
        return ZStack {
            NTVDesign.background.opacity(backdropOpacity)
            NTVWordmark(size: Self.markSize)
                .scaleEffect(markScale)
                .position(flying && lands ? CGPoint(x: landing!.midX, y: landing!.midY) : centre)
                .opacity(markOpacity)
                .accessibilityIdentifier("ntv.launch.logo")
        }
    }

    private func run() async throws {
        // Give the initial pose a rendered frame before animating it.
        try await Task.sleep(nanoseconds: 50_000_000)
        guard visible else { return }
        withAnimation(.easeOut(duration: 0.25)) { entered = true }
        var hold: UInt64 = reduceMotion ? 600_000_000 : 300_000_000
        #if DEBUG
        // XCTest needs time to inspect the centred pose.
        if ProcessInfo.processInfo.arguments.contains("-ntvLaunchTest") { hold = 20_000_000_000 }
        #endif
        try await Task.sleep(nanoseconds: hold)
        guard visible else { return }
        if coverPending {
            // The cover slides over this dark screen; Home never flashes.
            released = true
            try await Task.sleep(nanoseconds: 900_000_000)
            visible = false
            return
        }
        // A curve that ends exactly on time (a spring would still be a few
        // points short when the real mark takes over, and jump).
        withAnimation(reduceMotion ? .easeInOut(duration: 0.3) : .timingCurve(0.3, 0, 0.15, 1, duration: 0.5)) {
            flying = true
        }
        try await Task.sleep(nanoseconds: reduceMotion ? 300_000_000 : 520_000_000)
        guard visible else { return }
        // The navigation's own mark sits exactly under the landed one.
        landed = true
        released = true
        visible = false
    }
}
