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

    /// The renderer empties the queue as it fills: what it holds counts.
    func testSoundAlreadyInTheRendererStartsTheFilmAfterASeek() {
        func ready(_ queued: Int, _ lead: Double, _ video: Int = 10) -> Bool {
            DVSampleEngine.audioReady(queued: queued, rendererLead: lead, videoQueued: video, videoCap: 60)
        }
        XCTAssertTrue(ready(0, 2.1), "Two seconds in the renderer are enough.")
        XCTAssertTrue(ready(4, 0))
        XCTAssertTrue(ready(0, 0, 60), "A full video queue parks the demuxer: waiting cannot succeed.")
        XCTAssertFalse(ready(0, 1.2), "Starting there would stop again at the hold's one second.")
        XCTAssertFalse(ready(3, -300), "Nothing handed over since the seek.")
        XCTAssertGreaterThan(DVSampleEngine.audioStartLead, DVSampleEngine.audioHoldLead)
    }

    func testASeekReportsItsWaitForDataAndItsWholeLength() {
        var timing = DVSeekTiming()
        timing.dataArrived(at: 5)
        timing.resumed(at: 5)
        XCTAssertNil(timing.line(now: 6), "Opening a film is not a seek.")
        timing.issue(at: 10)
        XCTAssertEqual(timing.line(now: 13), "en cours 3 s (sans données)")
        timing.dataArrived(at: 14)
        timing.dataArrived(at: 15)
        timing.resumed(at: 16.5)
        timing.resumed(at: 20)
        XCTAssertEqual(timing.line(now: 30), "6.5 s (données 4.0 s)")
        timing.issue(at: 40)
        XCTAssertEqual(timing.line(now: 41), "en cours 1 s (sans données)", "Each seek starts its own count.")
    }

    func testNetworkLineNamesRefusalsOnlyWhenThereAreSome() {
        var health = MediaCacheServer.HealthSnapshot()
        XCTAssertNil(health.hudLine)
        health.hasSession = true
        health.downloadRate = 50 * 1_048_576
        health.busyWorkers = 3
        health.workerLimit = 6
        XCTAssertEqual(health.hudLine, "50 Mo/s · 3/6")
        health.refusals = 4
        XCTAssertEqual(health.hudLine, "50 Mo/s · 3/6 · 4 refus")
    }

    /// Owner's TV, 24 Dec 2026: after a skip the film looked paused.
    func testAForwardSeekHeldForItsRefillIsNotPlayback() {
        XCTAssertFalse(PlayerViewModel.dvClockRan(from: 600, to: 630, playing: false), "The seek moved the time, not the film.")
        XCTAssertFalse(PlayerViewModel.dvClockRan(from: 600, to: 600, playing: true), "A starved clock keeps its rate.")
        XCTAssertTrue(PlayerViewModel.dvClockRan(from: 630, to: 630.5, playing: true))
    }

    func testThePlayButtonShowsWhatThePressDoes() {
        func pauses(playing: Bool = false, paused: Bool = false, started: Bool = true, over: Bool = false) -> Bool {
            PlayerViewModel.pausesOnPress(playing: playing, pauseIntent: paused, started: started, stoppedForGood: over)
        }
        XCTAssertTrue(pauses(playing: true))
        XCTAssertTrue(pauses(), "Held after a seek: the film restarts by itself.")
        XCTAssertFalse(pauses(paused: true))
        XCTAssertFalse(pauses(started: false))
        XCTAssertFalse(pauses(over: true), "Finished or failed: the press starts again.")
    }

    func testTheBarTellsPlayedDownloadedAndRemainingApart() {
        for picture in [0.0, 0.5, 1.0] {
            let levels = NTVTimelineTone.levels(over: picture)
            XCTAssertGreaterThan(levels.buffered - levels.track, 0.15, "Over a picture at \(picture).")
            XCTAssertGreaterThan(1 - levels.buffered, 0.25, "Over a picture at \(picture).")
        }
    }

    /// Owner's TV, 12 Dec 2026: the bar was full of holes after a few seeks.
    func testTheBarShowsOneBufferedStretchFromThePlayhead() {
        let pieces = [0.05...0.10, 0.20...0.30, 0.50...0.60]
        XCTAssertEqual(NTVBufferedBand.end(of: pieces, from: 0.25), 0.30)
        XCTAssertEqual(NTVBufferedBand.end(of: pieces, from: 0.199), 0.30, "Bytes and time do not line up exactly.")
        XCTAssertNil(NTVBufferedBand.end(of: pieces, from: 0.40), "Pieces further on are not shown.")
        XCTAssertNil(NTVBufferedBand.end(of: [], from: 0.40))
    }
}
