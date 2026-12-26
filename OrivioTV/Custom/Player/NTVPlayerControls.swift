import QuartzCore
import SwiftUI

/// Clock updates stay in the bar and time labels, away from focus targets.
struct NTVPlayerControls: View {
    @ObservedObject var viewModel: PlayerViewModel
    var initialControlID: String? = nil
    var onOpenPicker: (String) -> Void = { _ in }
    var onRestoreFocus: () -> Void = {}
    /// The bar is on screen. PlayerScreen keeps it built once playback has
    /// started and only flips this: building it on every press (heading,
    /// timeline, ten buttons) was the 21 fps drop the owner saw each time the
    /// controls came up (TV, 6 Dec 2026).
    var presented = true
    @FocusState private var focus: Control?
    /// While false (the bar hidden and its fade over), the time views read
    /// the view model's resting clock, so the film's ticks do not
    /// re-evaluate an invisible bar.
    @State private var clockLive = true
    @State private var clockGeneration = 0
    /// The control the bar should land on while it is coming up, until the
    /// focus engine's first choice has been checked against it.
    @State private var landing: Control?
    /// The last landing's target, for the engine-level reset in `land()`.
    @State private var landingTarget: Control = .play
    /// Focus changes seen since the landing was armed: the engine's pick,
    /// then the correction's own echo. Anything more is a move of the user's.
    @State private var landingChanges = 0
    @State private var landingCorrected = false
    @State private var landingSerial = 0
    @Namespace private var barScope
    @Environment(\.resetFocus) private var resetFocus

    private struct Presentation: Equatable { let shown: Bool; let session: Int }
    private var shownClock: PlaybackClock { presented || clockLive ? viewModel.clock : viewModel.restingClock }

    private enum Control: String, Hashable { case timeline, play, video, speed, audio, subtitles, sources, episodes, party, more, restart, info, next }
    private var pickingTracks: Bool { viewModel.overlay == .audio || viewModel.overlay == .subtitles }
    private var toolOrder: [Control] {
        var order: [Control] = [.video, .speed, .subtitles, .audio, .sources]
        if viewModel.currentVideo?.season != nil { order.append(.episodes) }
        if NTVPartyCenter.isAvailable { order.append(.party) }
        order.append(.more)
        return order
    }
    private var detailOrder: [Control] { [.restart, .info] + (viewModel.nextEpisodeAvailable ? [.next] : []) }
    private var footerOrder: [Control] { detailOrder + toolOrder }

    var body: some View {
        let _ = NTVRenderProbe.evaluated(.playerControls)
        VStack(alignment: .trailing, spacing: 12) {
            // Reserve the picker's real height above the entire transport.
            // An offset above the tool row still covers the timeline and time.
            if pickingTracks {
                NTVPlayerTrackPicker(viewModel: viewModel)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .bottom, spacing: 28) {
                    NTVPlayerHeading(viewModel: viewModel)
                    Spacer(minLength: 28)
                }
                .frame(height: 64)

                ZStack {
                    NTVPlayerTimeline(viewModel: viewModel, clock: shownClock,
                                      highlighted: viewModel.isScrubbing || focus == .timeline,
                                      scrubbing: viewModel.isScrubbing)
                    // Keep the clock's accessible value outside the focus button's label.
                    Button {
                        viewModel.noteSelectPressed()
                        if viewModel.isScrubbing { viewModel.commitScrub() }
                        else { viewModel.beginScrub() }
                    } label: { Color.clear.frame(height: 28) }
                    .buttonStyle(PlainCardButtonStyle())
                    .focused($focus, equals: .timeline)
                    .prefersDefaultFocus(landingTarget == .timeline, in: barScope)
                    .accessibilityLabel("Parcourir la vidéo")
                    .accessibilityHint("Glissez ou utilisez gauche et droite pour prévisualiser. OK pour confirmer, Retour pour annuler.")
                    .accessibilityIdentifier("ntv.player.timeline")
                    .onMoveCommand { direction in
                        guard !viewModel.moveSuppressed else { return }
                        viewModel.noteSelectPressed()
                        switch direction {
                        case .left, .right:
                            viewModel.beginScrub()
                            viewModel.stepNTVScrub(forward: direction == .right)
                        case .down:
                            if viewModel.isScrubbing { viewModel.cancelScrub() }
                            else { focus = .play }
                        case .up where viewModel.isScrubbing: viewModel.cancelScrub()
                        // Skip Intro sits above the transport while an intro plays.
                        case .up: viewModel.focusSkipIntroFromTransport()
                        default: break
                        }
                    }
                }

                HStack(spacing: 12) {
                    NTVPlayerTimeValue(viewModel: viewModel, clock: shownClock)
                    playControl
                    // The centre spinner stands down while the bar is up.
                    if viewModel.showBufferSpinner {
                        HStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text("Chargement…").font(.system(size: 23, weight: .medium))
                                .foregroundStyle(.white.opacity(0.9))
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("ntv.player.buffering")
                    }
                    Spacer()
                    // Time remaining, read only (build 59): it was a focusable
                    // toggle, so Up from the rightmost tool landed on "04:03".
                    NTVPlayerRuntimeLabel(clock: shownClock, speed: Double(viewModel.playbackSpeed))
                        .accessibilityIdentifier("ntv.player.runtime")
                }
                .frame(height: 42)
                .disabled(viewModel.isScrubbing)

                Group {
                    if viewModel.isScrubbing {
                        Text("Glissez pour parcourir, OK pour valider, Retour pour annuler")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.white.opacity(0.7))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        // Recreate the footer's accessible focus targets after the preview.
                        HStack(spacing: 14) {
                            // First pill, so Down from Lecture lands on it; Infos and the
                            // tools follow to the right (owner, 5 Dec 2026).
                            pillControl(.restart, title: "Recommencer", label: "Reprendre au début") {
                                viewModel.seek(to: 0)
                            }
                            pillControl(.info, title: "Infos", label: "Informations") { viewModel.showInfoPanel() }
                            if viewModel.nextEpisodeAvailable {
                                pillControl(.next, title: "Suivant", label: "Épisode suivant") { viewModel.playNextEpisodeFromControls() }
                            }
                            Spacer()
                            // Nuvio's lower action rail: keep tools next to the
                            // timeline instead of a second floating cluster by the title.
                            HStack(spacing: 14) {
                                circleControl(.video, symbol: "arrow.up.left.and.arrow.down.right",
                                              label: viewModel.aspectMode == .fit ? "Remplir l’écran" : "Ajuster à l’écran") {
                                    viewModel.setAspect(viewModel.aspectMode == .fit ? .zoom : .fit)
                                }
                                circleControl(.speed, symbol: "speedometer", label: "Vitesse de lecture") {
                                    openPicker(.speed, overlay: .speed)
                                }
                                .accessibilityValue(String(format: "%gx", viewModel.playbackSpeed))
                                circleControl(.subtitles, symbol: "captions.bubble", label: "Sous-titres") { viewModel.overlay = .subtitles }
                                circleControl(.audio, symbol: "speaker.wave.2", label: "Audio") { viewModel.overlay = .audio }
                                circleControl(.sources, symbol: "cloud", label: "Sources") {
                                    viewModel.loadSourcesIfNeeded()
                                    openPicker(.sources, overlay: .sources)
                                }
                                if viewModel.currentVideo?.season != nil {
                                    circleControl(.episodes, symbol: "rectangle.stack", label: "Épisodes") {
                                        openPicker(.episodes, overlay: .episodes)
                                    }
                                }
                                if NTVPartyCenter.isAvailable {
                                    circleControl(.party, symbol: "person.2", label: "Watch party") {
                                        openPicker(.party, overlay: .party)
                                    }
                                }
                                circleControl(.more, symbol: "ellipsis", label: "Options de lecture") { viewModel.showInfoPanel() }
                            }
                        }
                        .focusSection()
                    }
                }
                .frame(height: 52)
            }
            .disabled(pickingTracks)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ntv.player.transport")
            // Hidden, the bar stays built but is invisible, unfocusable and out
            // of the accessibility tree (see `presented`). On the transport
            // alone: around the track menu as well, the transport's
            // accessibility frame grew over that menu (CI run 48853672706).
            // The menu needs none of it, it only exists while the bar is up.
            .opacity(presented ? 1 : 0)
            .disabled(!presented)
            .allowsHitTesting(presented)
            // XCUITest still lists the hidden bar's controls, as disabled, with
            // this or with its children folded (CI runs 48402032346, 48650538319).
            .accessibilityHidden(!presented)
        }
        // PlayerScreen supplies the single bottom gradient for all overlays.
        .padding(.horizontal, 72)
        .padding(.bottom, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea()
        .defaultFocus($focus, viewModel.isScrubbing ? .timeline : .play)
        .focusScope(barScope)
        .onAppear {
            trace("appear presented=\(presented)")
            // Mounted already up (before playback starts, PlayerScreen keeps
            // the bar only while presented): the same landing as coming up,
            // a direct assignment is dropped here too (CI run 48123271267).
            if presented { land() } else { settleClock(shown: false) }
        }
        .onChange(of: viewModel.isScrubbing) { _, scrubbing in
            if scrubbing { focus = .timeline }
        }
        // One handler for both, so the two cannot race: the bar coming up is
        // what a fresh mount used to be (the remembered control, or Play); a
        // new session while it is already up starts again on Play.
        .onChange(of: Presentation(shown: presented, session: viewModel.controlsSession)) { old, new in
            trace("presentation shown \(old.shown)->\(new.shown) session \(old.session)->\(new.session)")
            if new.shown, !old.shown { land() }
            else if new.shown, new.session != old.session { focus = .play }
            if !new.shown { landing = nil; landingSerial &+= 1 }
            if new.shown != old.shown { settleClock(shown: new.shown) }
        }
        .onChange(of: focus) { old, selected in
            trace("focus \(old?.rawValue ?? "nil")->\(selected?.rawValue ?? "nil") landing=\(landing?.rawValue ?? "nil")")
            landingChanges += 1
            // Coming up, the focus engine lands on the top control (the
            // timeline) by itself, CI runs 48105910761 and 48111373636. Its
            // first landing is corrected once, now that the bar is focusable;
            // the fade-in hides that frame.
            if let target = landing, let selected {
                landing = nil
                if selected != target { landingCorrected = true; focus = target; return }
            }
            // @Published announces every write, equal or not, and each
            // announcement re-evaluates the whole player screen. Focus moves
            // as the bar appears and as it leaves, mid-fade.
            let onBar = selected == .timeline
            if viewModel.controlsFocusOnBar != onBar { viewModel.controlsFocusOnBar = onBar }
            if presented { viewModel.restartHideTimer() }
        }
        .onChange(of: viewModel.overlay) { old, new in
            if new == .controls {
                if old == .audio { focus = .audio }
                if old == .subtitles { focus = .subtitles }
            }
        }
    }

    private func openPicker(_ control: Control, overlay: PlayerOverlay) {
        onOpenPicker(control.rawValue)
        viewModel.overlay = overlay
    }

    /// The bar coming up lands on `landingControl`. Not by assigning `focus`:
    /// the bar becomes focusable in this same update, the engine drops the
    /// assignment but @FocusState still reports it, so nothing would correct
    /// the engine's own pick. The pick is checked in onChange(of: focus).
    ///
    /// The correction itself can be dropped too: in CI run 48146560272 the
    /// engine's pick (the timeline) was the last focus update of the quick
    /// skip test, and @FocusState cannot tell. So once the landing settles,
    /// unless the user has moved, the engine itself re-evaluates the bar's
    /// default focus (`prefersDefaultFocus`, the target), which no
    /// @FocusState echo can hide.
    ///
    /// CI run 48364902021 showed why the correction never came: the settle
    /// ran before the engine had placed focus at all (main thread busy as
    /// playback starts; focus nil, no change), closed the landing, and the
    /// engine's pick arrived 90 ms later with nothing left to correct it.
    /// So the settle waits for the engine's first pick, up to ~2 s.
    private func land() {
        let target = landingControl
        landing = target
        landingTarget = target
        landingChanges = 0
        landingCorrected = false
        landingSerial &+= 1
        let serial = landingSerial
        trace("land target=\(target.rawValue) focus=\(focus?.rawValue ?? "nil")")
        onRestoreFocus()
        settle(serial: serial, target: target, tries: 1)
    }

    private func settle(serial: Int, target: Control, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            // Hidden or landed again since: not this landing's to settle.
            guard serial == landingSerial else { return }
            // No focus yet: keep the landing open for the engine's first pick.
            if landingChanges == 0, tries < 7 {
                trace("settle wait target=\(target.rawValue) tries=\(tries)")
                settle(serial: serial, target: target, tries: tries + 1)
                return
            }
            landing = nil
            let moved = landingChanges > (landingCorrected ? 2 : 1)
            trace("settle target=\(target.rawValue) focus=\(focus?.rawValue ?? "nil") changes=\(landingChanges) moved=\(moved)")
            // Never later than this, and never over a move of the user's own.
            if !moved { resetFocus(in: barScope) }
        }
    }

    /// Diagnostics for the bar's landing, beside the engine's own updates
    /// (FocusTrace, debug builds with focus logging on).
    private func trace(_ line: @autoclosure () -> String) {
        #if DEBUG
        guard FocusTrace.enabled else { return }
        NSLog("[FocusTrace] bar %@", line())
        #endif
    }

    /// Focus as the bar comes up: the timeline mid-scrub, else the control a
    /// picker was opened from, else Play.

    private var landingControl: Control {
        viewModel.isScrubbing ? .timeline : initialControlID.flatMap(Control.init(rawValue:)) ?? .play
    }

    /// The time views follow the live clock while the bar is up and through
    /// its fade-out, then rest on a copy. Going back to live waits for the
    /// fade-in (the views already read live through `presented`), so the
    /// press itself costs no extra evaluation; the copy is refreshed on the
    /// way up so a bar dropped within that wait still shows the current time.
    private func settleClock(shown: Bool) {
        clockGeneration &+= 1
        let generation = clockGeneration
        if shown {
            viewModel.restingClock.mirror(viewModel.clock)
            guard !clockLive else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if clockGeneration == generation { clockLive = true }
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard clockGeneration == generation else { return }
                viewModel.restingClock.mirror(viewModel.clock)
                clockLive = false
            }
        }
    }

    private var playControl: some View {
        Button {
            viewModel.noteSelectPressed()
            viewModel.togglePlayPause()
            viewModel.restartHideTimer()
        } label: {
            NTVPlayerCircleLabel(symbol: viewModel.pausesOnPress ? "pause.fill" : "play.fill", size: 42, bare: true)
        }
        .buttonStyle(PlainCardButtonStyle())
        .focused($focus, equals: .play)
        .prefersDefaultFocus(landingTarget == .play, in: barScope)
        .accessibilityLabel(viewModel.pausesOnPress ? "Pause" : "Lecture")
        .accessibilityHint("Haut pour parcourir la vidéo. Gauche ou droite pour un saut rapide.")
        .accessibilityIdentifier("ntv.player.play")
        #if DEBUG
        // Redraw counters for the player measurement test (player split, step 0).
        .accessibilityValue(NTVPlayerProbeFixture.enabled
            ? NTVPlayerProbeFixture.counts() : "")
        #endif
        .onMoveCommand { direction in
            guard !viewModel.moveSuppressed else { return }
            viewModel.noteSelectPressed()
            viewModel.restartHideTimer()
            switch direction {
            case .up: focus = .timeline
            // The first pill, Recommencer: landing on Infos skipped it (owner's TV, 5 Dec 2026).
            case .down: focus = detailOrder.first
            case .left, .right:
                viewModel.nudgeSeek(Double(viewModel.settings.skipSeconds) * (direction == .right ? 1 : -1))
                focus = .play
            default: break
            }
        }
    }

    private func circleControl(_ control: Control, symbol: String, label: String,
                               action: @escaping () -> Void) -> some View {
        Button {
            viewModel.noteSelectPressed()
            action()
            viewModel.restartHideTimer()
        } label: { NTVPlayerCircleLabel(symbol: symbol) }
        .buttonStyle(PlainCardButtonStyle())
        .focused($focus, equals: control)
        .prefersDefaultFocus(landingTarget == control, in: barScope)
        .accessibilityLabel(label)
        .accessibilityIdentifier("ntv.player.\(control.rawValue)")
        .onMoveCommand { direction in
            guard !viewModel.moveSuppressed else { return }
            viewModel.noteSelectPressed()
            viewModel.restartHideTimer()
            switch direction {
            case .up: focus = .timeline
            case .left, .right:
                if let index = footerOrder.firstIndex(of: control) {
                    let next = index + (direction == .right ? 1 : -1)
                    if footerOrder.indices.contains(next) { focus = footerOrder[next] }
                }
            default: break
            }
        }
    }

    private func pillControl(_ control: Control, title: String, label: String,
                             action: @escaping () -> Void) -> some View {
        Button {
            viewModel.noteSelectPressed()
            action()
            viewModel.restartHideTimer()
        } label: { NTVPlayerPillLabel(title: title) }
        .buttonStyle(PlainCardButtonStyle())
        .focused($focus, equals: control)
        .prefersDefaultFocus(landingTarget == control, in: barScope)
        .accessibilityLabel(label)
        .accessibilityIdentifier("ntv.player.\(control.rawValue)")
        .onMoveCommand { direction in
            guard !viewModel.moveSuppressed else { return }
            viewModel.noteSelectPressed()
            viewModel.restartHideTimer()
            switch direction {
            case .up: focus = .play
            case .left, .right:
                if let index = footerOrder.firstIndex(of: control) {
                    let next = index + (direction == .right ? 1 : -1)
                    if footerOrder.indices.contains(next) { focus = footerOrder[next] }
                }
            default: break
            }
        }
    }
}

private struct NTVPlayerCircleLabel: View {
    @Environment(\.isFocused) private var focused
    let symbol: String
    var size: CGFloat = 52
    var bare = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: bare ? 20 : 22, weight: .medium))
            .foregroundStyle(focused ? .black : .white)
            .frame(width: size, height: size)
            .background {
                if focused { Circle().fill(.white) }
            }
            .contentShape(Circle())
    }
}

private struct NTVPlayerPillLabel: View {
    @Environment(\.isFocused) private var focused
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 21, weight: .medium))
            .foregroundStyle(focused ? .black : .white)
            .padding(.horizontal, 24)
            .frame(height: 48)
            .background {
                if focused { Capsule().fill(.white) }
                else { NTVGlassSurface(shape: Capsule(), clear: true, overVideo: true) }
            }
            .overlay(Capsule().strokeBorder(focused ? .clear : .white.opacity(0.18), lineWidth: 1))
    }
}

private struct NTVPlayerHeading: View {
    @ObservedObject var viewModel: PlayerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(viewModel.displayTitle).font(.system(size: 32, weight: .semibold)).lineLimit(1)
                .accessibilityIdentifier("ntv.player.heading")
            if let episode = viewModel.episodeLine {
                Text(episode).font(.system(size: 22)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .frame(height: 64, alignment: .bottomLeading)
        .allowsHitTesting(false)
    }
}

/// Time remaining at the trailing end of the transport, and the clock time
/// the title ends at. Only this leaf observes the playback clock; ticking
/// time does not rebuild the rail.
private struct NTVPlayerRuntimeLabel: View {
    @ObservedObject var clock: PlaybackClock
    var speed: Double = 1

    var body: some View {
        // Paused, the clock stops ticking but the end keeps moving: the
        // minute timeline keeps « Fin à » true while the controls stay up.
        TimelineView(.everyMinute) { context in
            Text(text(now: context.date))
                .font(.system(size: 23, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
                .frame(height: 42)
                // On the text itself: the timeline is a container.
                .accessibilityIdentifier("ntv.player.runtime")
        }
    }

    private func text(now: Date) -> String {
        let position = clock.scrubTarget ?? clock.position
        let remaining = NTVNuvioRuntime.text(position: position, duration: clock.duration, remaining: true)
        guard clock.duration.isFinite, clock.duration > 0,
              let end = NTVEndTime.label(remaining: clock.duration - position, speed: speed, now: now) else {
            return remaining
        }
        return remaining + " · " + end
    }
}

private struct NTVPlayerTimeValue: View {
    @ObservedObject var viewModel: PlayerViewModel
    @ObservedObject var clock: PlaybackClock

    private var target: Double {
        min(max(clock.scrubTarget ?? viewModel.pendingNTVSeekTarget ?? (clock.position + viewModel.pendingSeekDelta), 0), max(clock.duration, 1))
    }

    var body: some View {
        let _ = NTVRenderProbe.evaluated(.playerTime)
        Text(TimeFormat.clock(target))
            .font(.system(size: 23, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.9))
            .accessibilityIdentifier("ntv.player.position")
            #if DEBUG
            .accessibilityValue(NTVPlayerProbeFixture.enabled ? NTVPlayerProbeFixture.counts() : "")
            #endif
    }
}

/// The part of the film already downloaded that the bar shows: one stretch,
/// from the playhead on.
///
/// Every seek leaves a separate piece on disk, and each was painted over the
/// track, under the part already watched too: the bar looked full of holes
/// (owner's TV, 12 Dec 2026). Only what plays next without waiting says
/// something to the viewer.
enum NTVBufferedBand {
    /// The cache maps bytes to time, so the playhead can sit just outside the
    /// piece it is being read from.
    private static let tolerance = 0.003

    static func end(of spans: [ClosedRange<Double>], from playhead: Double) -> Double? {
        spans.first { $0.lowerBound - tolerance <= playhead && playhead < $0.upperBound }?.upperBound
    }
}

/// The bar's three parts, told apart by lightness alone: played is plain
/// white, downloaded is grey, the rest is dark. All three used to be white,
/// more or less transparent (owner's TV, 24 Dec 2026); the grey was then
/// still a little too white (25 Dec).
enum NTVTimelineTone {
    static let trackShade = 0.65
    static let trackLight = 0.08
    static let buffered = 0.28

    /// Lightness, 0…1, of the track and of the downloaded part over a picture.
    static func levels(over picture: Double) -> (track: Double, buffered: Double) {
        let shaded = picture * (1 - trackShade)
        let track = shaded + (1 - shaded) * trackLight
        return (track, track + (1 - track) * buffered)
    }
}

private struct NTVPlayerTimeline: View {
    @ObservedObject var viewModel: PlayerViewModel
    @ObservedObject var clock: PlaybackClock
    var highlighted = false
    var scrubbing = false

    private var duration: Double { max(clock.duration, 1) }
    private var target: Double { min(max(clock.scrubTarget ?? viewModel.pendingNTVSeekTarget ?? (clock.position + viewModel.pendingSeekDelta), 0), duration) }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let x = width * CGFloat(target / duration)
            // Build 59: one thickness in every state (it jumped from 6 to 10
            // on focus). The knob always marks the position; it grows with
            // focus and again while scrubbing.
            let thickness: CGFloat = 8
            let knob: CGFloat = scrubbing ? 26 : highlighted ? 20 : 14
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Rectangle().fill(.black.opacity(NTVTimelineTone.trackShade))
                    Rectangle().fill(.white.opacity(NTVTimelineTone.trackLight))
                    if let end = NTVBufferedBand.end(of: clock.cachedSpans, from: clock.position / duration) {
                        Rectangle().fill(.white.opacity(NTVTimelineTone.buffered))
                            .frame(width: max(width * CGFloat(min(end, 1)) - x, 0))
                            .offset(x: x)
                    }
                }
                .frame(height: thickness)
                .clipShape(Capsule())
                Capsule().fill(.white).frame(width: max(x, thickness), height: thickness)
                Circle().fill(.white).frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                    .offset(x: min(max(x - knob / 2, 0), max(width - knob, 0)))
            }
            .frame(height: 28)
            .overlay(alignment: .topLeading) {
                if scrubbing, let preview = viewModel.thumbnail(at: target) {
                    Image(uiImage: preview).resizable().scaledToFill()
                        .frame(width: 256, height: 144)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.55), lineWidth: 1))
                        .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                        .offset(x: min(max(x - 128, 0), max(width - 256, 0)), y: -240)
                }
            }
        }
        .frame(height: 28)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(scrubbing ? "Aperçu de la recherche" : "Progression de lecture")
        .accessibilityValue(scrubbing
            ? "Lecture \(TimeFormat.clock(clock.position)), cible \(TimeFormat.clock(target))"
            : TimeFormat.clock(target))
        .accessibilityIdentifier(scrubbing ? "ntv.player.seek.preview" : "ntv.player.seek.progress")
        // The playhead follows the requested position, never an overlay's fade transaction.
        .transaction { $0.animation = nil }
    }
}

// Track choices retain their readable panel; only the transport is minimal.
private struct NTVTransportLabel: View {
    @Environment(\.isFocused) private var focused
    let symbol: String
    let title: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 22, weight: .medium))
            if let title { Text(title).font(.system(size: 25, weight: .medium)).lineLimit(2) }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .foregroundStyle(focused ? .black : .white)
        // Quiet at rest, like the speed and source lists: no grey box per line.
        .background(focused ? .white : .clear, in: RoundedRectangle(cornerRadius: 16))
    }
}

/// Value grouping is done outside the focus-owning leaf, never on clock ticks.
struct NTVTrackLanguageGroup: Identifiable {
    let id: String
    let title: String
    let options: [TrackOption]

    static func build(_ options: [TrackOption]) -> [Self] {
        var grouped: [String: [TrackOption]] = [:]
        for option in options where option.id != "sub-off" {
            let code: String
            if let tag = option.languageCode, !tag.isEmpty, tag != "und" {
                code = AudioLanguageMatch.normalizedCode(tag)
            } else {
                // Addon labels append their name after ·; that provider name
                // is not evidence of a track's language.
                let label = String(option.displayName.split(separator: "·", maxSplits: 1).first ?? "")
                code = PlayerSettings.allAudioLanguageOptions.first {
                    !$0.0.isEmpty && AudioLanguageMatch.matches(code: nil, label: label, preferred: $0.0)
                }?.0 ?? "und"
            }
            grouped[code, default: []].append(option)
        }
        return grouped.keys.sorted { a, b in
            if a == "und" { return false }
            if b == "und" { return true }
            return a < b
        }.map { code in
            Self(id: code, title: code == "und" ? "Langue non précisée" :
                (AudioLanguageMatch.frenchName(for: code) ?? code), options: grouped[code] ?? [])
        }
    }

    /// The label of one track, its leading English language name put in French.
    func shownLabel(_ option: TrackOption) -> String {
        guard id != "und", let english = Locale(identifier: "en_US").localizedString(forLanguageCode: id),
              let range = option.displayName.range(of: english, options: [.anchored, .caseInsensitive])
        else { return option.displayName }
        return title + option.displayName[range.upperBound...]
    }
}

private struct NTVPlayerTrackPicker: View {
    @ObservedObject var viewModel: PlayerViewModel
    private var subtitles: Bool { viewModel.overlay == .subtitles }
    var body: some View {
        let options = subtitles ? viewModel.subtitleOptions : viewModel.audioOptions
        NTVTrackPickerContent(groups: subtitles ? viewModel.subtitleLanguageGroups : viewModel.audioLanguageGroups,
            off: options.first { $0.id == "sub-off" }, subtitles: subtitles,
            current: subtitles ? viewModel.selectedSubtitleID : viewModel.selectedAudioID,
            language: $viewModel.trackPickerLanguage, delay: viewModel.subtitleDelay,
            onSelect: { option in
                viewModel.noteSelectPressed()
                if subtitles { viewModel.selectSubtitle(option) } else { viewModel.selectAudio(option) }
                viewModel.trackPickerLanguage = nil
                viewModel.overlay = .controls
                viewModel.restartHideTimer()
            }, onDelay: { viewModel.nudgeSubtitleDelay(by: $0) },
            onReset: { viewModel.resetSubtitleDelay() },
            onSettings: { viewModel.showInfoPanel(initialTab: subtitles ? 3 : 2) },
            onExit: { _ = viewModel.handleExit() },
            kept: subtitles ? viewModel.keepsTitleSubtitles : viewModel.keepsTitleAudio,
            seriesWide: viewModel.meta.isSeries,
            onForget: { if subtitles { viewModel.forgetTitleSubtitles() } else { viewModel.forgetTitleAudio() } })
        .onAppear { viewModel.trackPickerLanguage = nil }
    }
}

private struct NTVTrackPickerContent: View {
    let groups: [NTVTrackLanguageGroup]
    let off: TrackOption?
    let subtitles: Bool
    let current: String?
    @Binding var language: String?
    let delay: Double
    let onSelect: (TrackOption) -> Void
    let onDelay: (Double) -> Void
    let onReset: () -> Void
    let onSettings: () -> Void
    let onExit: () -> Void
    /// A choice made by hand is kept for this title (a series: every episode).
    var kept = false
    var seriesWide = false
    var onForget: () -> Void = {}
    @FocusState private var selected: String?
    private var group: NTVTrackLanguageGroup? { groups.first { $0.id == language } }
    private var visibleRows: Int { group.map { $0.options.count + 1 } ?? groups.count + (off == nil ? 0 : 1) }
    private var initialFocus: String {
        if let group { return group.options.first { $0.id == current }?.id ?? group.options.first?.id ?? "languages" }
        if current == "sub-off", off != nil { return "sub-off" }
        let preferred = groups.first { $0.options.contains { $0.id == current } } ?? groups.first
        return preferred.map { "language:" + $0.id } ?? (off == nil ? "settings" : "sub-off")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(subtitles ? "Sous-titres" : "Audio").font(.system(size: 30, weight: .semibold))
            ScrollView {
                VStack(spacing: 8) {
                    if let group {
                        Button { language = nil } label: {
                            NTVTransportLabel(symbol: "chevron.left", title: group.title + " · Langues")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(PlainCardButtonStyle()).focused($selected, equals: "languages")
                        .accessibilityIdentifier("ntv.player.tracks.languages")
                        ForEach(group.options) { option in trackButton(option) }
                    } else {
                        if let off { trackButton(off) }
                        if groups.isEmpty {
                            Text("Aucune piste disponible").font(.system(size: 25)).foregroundStyle(.white.opacity(0.7))
                        }
                        ForEach(groups) { group in
                            Button { language = group.id } label: {
                                NTVTransportLabel(symbol: group.options.contains { $0.id == current } ? "checkmark.circle.fill" : "globe",
                                    title: "\(group.title) · \(group.options.count) piste\(group.options.count > 1 ? "s" : "")")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(PlainCardButtonStyle())
                            .focused($selected, equals: "language:" + group.id)
                            .accessibilityIdentifier("ntv.player.tracks.language." + group.id)
                        }
                    }
                }.padding(6)
            }
            .frame(height: CGFloat(min(max(visibleRows, 1), 3)) * 56 + 12)
            if subtitles {
                HStack(spacing: 10) {
                    delayButton("−0,5 s", id: "earlier") { onDelay(-0.5) }
                    delayButton(PlayerViewModel.formatDelay(delay), id: "reset") { onReset() }
                    delayButton("+0,5 s", id: "later") { onDelay(0.5) }
                }
                .accessibilityLabel("Décalage des sous-titres, valeur centrale pour remettre à zéro")
            }
            if kept {
                // Back to the Settings languages from the next episode on.
                Button(action: onForget) {
                    NTVTransportLabel(symbol: "arrow.uturn.backward",
                                      title: seriesWide ? "Oublier le choix de la série" : "Oublier le choix du film")
                }
                .buttonStyle(PlainCardButtonStyle()).focused($selected, equals: "forget")
                .accessibilityIdentifier("ntv.player.tracks.forget")
            }
            Button(action: onSettings) {
                NTVTransportLabel(symbol: "slider.horizontal.3", title: subtitles ? "Réglages des sous-titres" : "Réglages audio")
            }
            .buttonStyle(PlainCardButtonStyle()).focused($selected, equals: "settings")
            .accessibilityIdentifier("ntv.player.tracks.settings")
        }
        .foregroundStyle(.white).padding(24).frame(width: 520)
        .background { NTVGlassSurface(shape: RoundedRectangle(cornerRadius: 24), emphasized: true, overVideo: true) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("ntv.player.trackPicker")
        .focusSection().defaultFocus($selected, initialFocus)
        .task(id: language) { selected = initialFocus }
        .onChange(of: groups.map(\.id)) { _, ids in
            if let language, !ids.contains(language) { self.language = nil }
        }
        .onExitCommand(perform: onExit)
    }
    private func trackButton(_ option: TrackOption) -> some View {
        Button { onSelect(option) } label: {
            NTVTransportLabel(symbol: option.id == current ? "checkmark.circle.fill" : "circle",
                title: option.id == "sub-off" ? "Désactivés" : group?.shownLabel(option) ?? option.displayName)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(PlainCardButtonStyle()).focused($selected, equals: option.id)
    }
    private func delayButton(_ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 24, weight: .medium)).monospacedDigit()
                .frame(maxWidth: .infinity).frame(height: 48)
        }
        .buttonStyle(NTVActionButtonStyle(capsule: true)).focused($selected, equals: "delay:" + id)
        .accessibilityLabel(id == "reset" ? "Remettre le décalage à zéro, \(label)" : "Décalage \(label)")
        .accessibilityIdentifier("ntv.player.tracks.delay." + id)
    }
}

#if DEBUG
/// The player measurement test's read-out: how many times the screen, the
/// controls and the time label have been evaluated, as "screen=…;controls=…;time=…".
/// Each element refreshes it only when its own view is evaluated, so a count
/// that does not move means that view was not redrawn.
enum NTVPlayerProbeFixture {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-ntvPlayerEvaluationFixture")
    static func counts() -> String {
        let samples = NTVRenderProbe.snapshot() ?? [:]
        return "screen=\(samples[.playerScreen]?.evaluations ?? -1);controls=\(samples[.playerControls]?.evaluations ?? -1);time=\(samples[.playerTime]?.evaluations ?? -1)"
            + NTVPlayerTransportCost.shared.summary()
    }
}

/// What one Up/Down in the side rail costs: root and rail bodies run again,
/// and main-thread time (owner's TV, 12 Dec 2026: 50 fps while moving in it).
enum NTVRailProbeFixture {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-ntvRailCostFixture")
    @MainActor static func counts() -> String {
        let samples = NTVRenderProbe.snapshot() ?? [:]
        return "root=\(samples[.root]?.evaluations ?? -1);rail=\(samples[.rail]?.evaluations ?? -1)"
            + ";posters=\(posters)" + NTVPlayerTransportCost.shared.summary()
    }
    /// Posters that took focus since the last step inside the rail: 2 after a
    /// Right out of it is the double hop of the owner's video (6 Dec 2026).
    @MainActor private(set) static var posters = 0
    @MainActor static func posterFocused() { if enabled { posters += 1 } }
    @MainActor static func railStepped() { posters = 0 }
}

/// Main-thread time spent in the 300 ms after the transport is raised or
/// dropped: the main run loop's awake time (after-waiting to before-waiting,
/// observed last, so after the Core Animation commit), summed over the
/// window. The cost of the press itself, independent of the display rate.
/// Also used per step of the side rail (NTVRailProbeFixture).
/// Only with -ntvPlayerEvaluationFixture or -ntvRailCostFixture.
final class NTVPlayerTransportCost: @unchecked Sendable {
    static let shared = NTVPlayerTransportCost()
    private let lock = NSLock()
    private var observer: CFRunLoopObserver?
    private var iterationStart: CFTimeInterval = 0
    private var windowEnd: CFTimeInterval = 0
    private var busy: CFTimeInterval = 0
    private var kind: String?
    private var samples: [String: [Double]] = [:]

    func begin(_ kind: String) {
        guard NTVPlayerProbeFixture.enabled || NTVRailProbeFixture.enabled else { return }
        lock.lock(); defer { lock.unlock() }
        if observer == nil {
            let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
            let created = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { [weak self] _, activity in
                self?.note(activity)
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), created, .commonModes)
            observer = created
            iterationStart = CACurrentMediaTime()
        }
        // A window still open when the next edge comes is closed as it stands.
        if let open = self.kind { samples[open, default: []].append(busy * 1000) }
        self.kind = kind
        windowEnd = CACurrentMediaTime() + 0.3
        busy = 0
    }

    private func note(_ activity: CFRunLoopActivity) {
        let now = CACurrentMediaTime()
        lock.lock(); defer { lock.unlock() }
        if activity == .afterWaiting { iterationStart = now; return }
        guard let open = kind else { return }
        busy += now - iterationStart
        if now >= windowEnd {
            samples[open, default: []].append(busy * 1000)
            kind = nil
        }
    }

    /// ";showms=a/b/…;hidems=a/b/…", in milliseconds, or "" before any edge.
    func summary() -> String {
        lock.lock(); defer { lock.unlock() }
        return ["show", "hide", "step"].compactMap { key -> String? in
            guard let values = samples[key], !values.isEmpty else { return nil }
            return ";\(key)ms=" + values.map { String(format: "%.1f", $0) }.joined(separator: "/")
        }.joined()
    }
}
#endif
