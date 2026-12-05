import Foundation

/// Nuvio PlayerSurfaceGestures.kt (GPL-3.0): a fixed anchor and a 60/90/120-second
/// range per viewport. Owner's request (TV, 1 Dec 2026): the further the finger
/// goes the faster it moves, and `gain` grows over swipes in a row. A small
/// movement keeps its precision.
enum NTVScrubMotion {
    static func position(points: Double, viewportWidth: Double, anchor: Double, duration: Double,
                         gain: Double = 1) -> Double {
        guard points.isFinite, viewportWidth.isFinite, viewportWidth > 0,
              anchor.isFinite, duration.isFinite, duration > 0 else { return 0 }
        let range: Double = duration >= 3600 ? 120 : duration >= 1800 ? 90 : 60
        // A remote can project beyond the window; cap one contact to one viewport.
        let fraction = min(max(points / viewportWidth, -1), 1)
        let end = max(duration - 1, 0)
        // Half a pad: 1.5 times a linear move. The whole pad: 3 times.
        let reach = min(range * max(gain.isFinite ? gain : 1, 1) * fraction.magnitude
                        * (1 + 2 * fraction * fraction), max(duration / 3, range))
        return max(0, min(min(max(anchor, 0), end) + (fraction < 0 ? -reach : reach), end))
    }
}

/// Presses or swipes in a row, in one direction: the same gesture again means
/// "further", so each one covers more. Stopping, or turning back, starts over.
struct NTVSeekRun {
    private var count = 0
    private var forward = true
    private var lastAt: TimeInterval?

    /// How many came before this one in the same run.
    mutating func next(forward: Bool, at now: TimeInterval, window: TimeInterval) -> Int {
        let continues = lastAt.map { now >= $0 && now - $0 < window } ?? false
        count = continues && forward == self.forward ? count + 1 : 0
        self.forward = forward
        lastAt = now
        return count
    }

    /// A long swipe ends well after it began.
    mutating func touch(at now: TimeInterval) { lastAt = now }

    /// Six plain presses, then gentle steps up to three times: from 3 and up to
    /// 12 it started too soon and ran too fast (owner's TV, 3 Dec 2026), and
    /// 1, 2, 3, 6 still felt a bit too steep after five or six presses (5 Dec).
    static func pressFactor(_ previous: Int) -> Double {
        switch previous {
        case ..<6: return 1
        case ..<12: return 1.5
        case ..<18: return 2
        default: return 3
        }
    }

    static func swipeGain(_ previous: Int) -> Double { [1, 1.6, 2.6, 4][min(max(previous, 0), 3)] }

    /// One press never crosses more than a twelfth of the film.
    static func step(_ base: Double, previous: Int, duration: Double) -> Double {
        let factor = pressFactor(previous)
        let limit = duration > 0 ? max(duration / 12, base.magnitude) : base.magnitude
        return (base < 0 ? -1 : 1) * min(base.magnitude * factor, limit)
    }
}
