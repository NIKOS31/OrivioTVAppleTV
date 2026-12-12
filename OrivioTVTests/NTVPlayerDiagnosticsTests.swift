import XCTest
@testable import OrivioTV

@MainActor
final class NTVPlayerDiagnosticsTests: XCTestCase {
    func testMissingEngineMetricsStayUnavailableInsteadOfReportingZero() {
        for engine in ["—", "VLC", "Dolby Vision direct"] {
            let snapshot = PlayerViewModel.DiagnosticsSnapshot(engine: engine)
            XCTAssertNil(snapshot.fps)
            XCTAssertNil(snapshot.droppedFrames)
            XCTAssertNil(snapshot.avSyncDiff)
            XCTAssertNil(snapshot.bitrateMbps)
            XCTAssertNil(snapshot.bufferSeconds)
            XCTAssertNil(snapshot.downloadedMB)
        }
    }

    func testBufferUsesAnAbsoluteReadHeadForBothDVAndKSPlayer() {
        for engine in ["Dolby Vision direct", "FFmpeg", "Natif"] {
            let snapshot = PlayerViewModel.DiagnosticsSnapshot(engine: engine, bufferedUpTo: 125, position: 120)
            XCTAssertEqual(snapshot.bufferSeconds, 5)
            XCTAssertNil(snapshot.droppedFrames, "Buffer availability does not imply frame metrics are available.")
            let seeking = PlayerViewModel.DiagnosticsSnapshot(engine: engine, bufferedUpTo: 125, position: 130)
            XCTAssertEqual(seeking.bufferSeconds, 0, "A measured empty buffer differs from an unavailable buffer.")
        }
        XCTAssertNil(PlayerViewModel.DiagnosticsSnapshot(bufferedUpTo: .nan, position: 120).bufferSeconds)
        XCTAssertNil(PlayerViewModel.DiagnosticsSnapshot(bufferedUpTo: 125, position: .infinity).bufferSeconds)
    }

    /// Film and panel at 24 Hz; `late[i]` is how late the main thread handles
    /// refresh i, `lost` the refreshes after which the film really jumps.
    private func tally(late: [Int: Double] = [:], lostAfter lost: Set<Int> = []) -> DVFrameTally {
        let frame = 1.0 / 24
        var tally = DVFrameTally()
        var jumped = 0.0
        for i in 0..<48 {
            let refresh = 100 + Double(i) * frame
            let now = refresh + (late[i] ?? 0.001)
            let reading = 10 + frame / 2 + (now - 100) + jumped
            let media = DVFrameTally.media(reading, at: refresh, now: now, rate: 1)
            tally.tick(media: media, refresh: refresh, interval: frame, frameDuration: frame)
            if lost.contains(i) { jumped += frame }
        }
        return tally
    }

    func testABusyMainThreadIsNotReportedAsLostFrames() {
        XCTAssertEqual(tally().skipped, 0)
        let busy = tally(late: [10: 0.125, 20: 0.06, 30: 0.04])
        XCTAssertEqual(busy.skipped, 0, "The picture was on time, only the tick was handled late.")
        XCTAssertEqual(busy.distinct, 47)
    }

    func testFramesReallySkippedAreStillCounted() {
        XCTAssertEqual(tally(lostAfter: [5, 25]).skipped, 2)
        XCTAssertEqual(tally(late: [10: 0.125], lostAfter: [5, 25]).skipped, 2)
    }
}
