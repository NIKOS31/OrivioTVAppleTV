import XCTest
import Combine
@testable import OrivioTV

@MainActor
final class NTVPlayerTouchTests: XCTestCase {
    private func playingFixture(episode: MetaVideo? = nil, of episodes: [MetaVideo]? = nil) async throws -> PlayerViewModel {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ntv-player-fixture", withExtension: "mp4"))
        let stream = Stream(name: "Local fixture", title: nil, description: nil,
                            url: url.absoluteString, infoHash: nil, behaviorHints: nil)
        let request = PlaybackRequest(meta: MetaItem(id: "ntv-touch-test", type: "collection", name: "Local fixture", videos: episodes),
                                      video: episode, entry: StreamEntry(addonName: "Fixture", stream: stream),
                                      allEntries: [], resumePosition: nil)
        var settings = PlayerSettings.default
        settings.playerEngine = .native
        let model = PlayerViewModel(request: request, addonManager: AddonManager(startRefresh: false),
                                    progressStore: ProgressStore(), settings: settings)
        model.usesNTVControls = true
        let ready = expectation(description: "Production player starts the bundled fixture")
        let observation = model.$hasStartedPlayback.combineLatest(model.clock.$duration)
            .filter { $0.0 && $0.1 > 300 }.first().sink { _ in ready.fulfill() }
        defer { observation.cancel() }
        await fulfillment(of: [ready], timeout: 20)
        guard model.hasStartedPlayback, model.clock.duration > 300 else {
            model.teardown()
            return try XCTUnwrap(nil as PlayerViewModel?, "The real player fixture must start before testing touch input.")
        }
        return model
    }

    private func wait(_ seconds: Double = 10, until condition: () -> Bool) async throws {
        let limit = Date().addingTimeInterval(seconds)
        while !condition(), Date() < limit { try await Task.sleep(for: .milliseconds(100)) }
    }

    func testSleepTimerLabels() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(NTVSleepTimer.off.label(now: now), "Désactivé")
        XCTAssertEqual(NTVSleepTimer.endOfEpisode.label(now: now), "Fin de l’épisode")
        XCTAssertEqual(NTVSleepTimer.at(now.addingTimeInterval(3_600)).label(now: now), "Dans 1 h")
        XCTAssertEqual(NTVSleepTimer.at(now.addingTimeInterval(1_799)).label(now: now), "Dans 30 min")
        XCTAssertEqual(NTVSleepTimer.at(now.addingTimeInterval(20)).label(now: now), "Dans 1 min")
    }

    func testSleepTimerPausesOnceAndCanBeCancelled() async throws {
        let model = try await playingFixture()
        defer { model.teardown() }
        model.setSleepTimer(.at(Date().addingTimeInterval(1)))
        model.setSleepTimer(.off)
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(model.isPlaying, "A cancelled timer must not stop the film.")

        model.setSleepTimer(.at(Date().addingTimeInterval(1)))
        try await wait { !model.isPlaying }
        XCTAssertFalse(model.isPlaying)
        XCTAssertEqual(model.sleepTimer, .off)
        XCTAssertEqual(model.overlay, .controls, "Like any pause, the bar says where the film stopped.")

        model.togglePlayPause()
        try await wait { model.isPlaying }
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(model.isPlaying, "Once spent, the timer leaves playback alone.")
    }

    func testSleepTimerAtTheEndOfTheEpisodeOffersTheNextWithoutStartingIt() async throws {
        let episodes = (1...2).map { MetaVideo(id: "ntv-touch-test:1:\($0)", title: nil, season: 1, episode: $0) }
        for stops in [false, true] {
            let model = try await playingFixture(episode: episodes[0], of: episodes)
            defer { model.teardown() }
            if stops { model.setSleepTimer(.endOfEpisode) }
            model.seek(to: model.clock.duration - 20)
            try await wait { model.overlay == .upNext }
            XCTAssertEqual(model.overlay, .upNext)
            XCTAssertEqual(model.upNextCountdown == nil, stops, "Only the timer holds the countdown back.")
            XCTAssertEqual(model.sleepTimer, stops ? .endOfEpisode : .off)
            model.dismissUpNext()
        }
    }

    private func drag(_ model: PlayerViewModel, points: CGFloat, cancelled: Bool = false) {
        model.remoteTouchBegan()
        model.remoteTouchMoved(dx: points, dy: 0)
        model.remoteTouchEnded(dx: points, dy: 0, cancelled: cancelled)
    }

    func testBarTouchLiftKeepsPreviewAcrossContactsAndIdleUntilCancel() async throws {
        let model = try await playingFixture()
        defer { model.teardown() }
        model.showControls()
        model.controlsFocusOnBar = true
        let session = model.controlsSession
        drag(model, points: 400)
        let first = try XCTUnwrap(model.clock.scrubTarget)
        XCTAssertTrue(model.isScrubbing, "Lifting a finger on the bar must not validate the proposed position.")
        XCTAssertEqual(model.controlsSession, session, "A lift must not reopen transport and reset its focus to Play.")
        try await Task.sleep(for: .milliseconds(6300))
        XCTAssertTrue(model.isScrubbing, "The bar preview must survive both the five-second hide and six-second scrub timers.")
        XCTAssertEqual(model.clock.scrubTarget, first)
        drag(model, points: 200)
        let second = try XCTUnwrap(model.clock.scrubTarget)
        XCTAssertGreaterThan(second, first, "The next contact must continue from the previous preview target.")
        XCTAssertLessThan(model.clock.position, second - 5, "Previewing must not seek the real player.")
        model.cancelScrub()
        XCTAssertFalse(model.isScrubbing)
        XCTAssertNil(model.clock.scrubTarget)
        XCTAssertEqual(model.overlay, .controls)
        XCTAssertTrue(model.isPlaying, "Cancelling a running preview must keep playback running.")
        XCTAssertLessThan(model.clock.position, second - 5)
    }

    func testBarTouchCommitKeepsPausedIntent() async throws {
        let model = try await playingFixture()
        defer { model.teardown() }
        model.togglePlayPause()
        XCTAssertFalse(model.isPlaying)
        model.showControls()
        model.controlsFocusOnBar = true
        drag(model, points: 400)
        let target = try XCTUnwrap(model.clock.scrubTarget)
        XCTAssertTrue(model.isScrubbing)
        XCTAssertFalse(model.isPlaying)
        model.commitScrub()
        XCTAssertFalse(model.isScrubbing)
        XCTAssertNil(model.clock.scrubTarget)
        XCTAssertEqual(model.clock.position, target, accuracy: 0.1)
        XCTAssertFalse(model.isPlaying, "Confirming from pause must not force playback.")
        XCTAssertEqual(model.overlay, .controls)
    }

    func testBareVideoDragStillCommitsOnLift() async throws {
        let model = try await playingFixture()
        defer { model.teardown() }
        model.hideControls()
        model.controlsFocusOnBar = false
        model.remoteTouchBegan()
        model.remoteTouchMoved(dx: 400, dy: 0)
        let target = try XCTUnwrap(model.clock.scrubTarget)
        model.remoteTouchEnded(dx: 400, dy: 0, cancelled: false)
        XCTAssertFalse(model.isScrubbing, "A discreet gesture on bare video keeps its existing release-to-seek behavior.")
        XCTAssertNil(model.clock.scrubTarget)
        XCTAssertEqual(model.clock.position, target, accuracy: 0.1)
        XCTAssertEqual(model.overlay, .controls)
    }

    func testCancelledBarContactDiscardsPreviewWithoutSeeking() async throws {
        let model = try await playingFixture()
        defer { model.teardown() }
        model.showControls()
        model.controlsFocusOnBar = true
        model.remoteTouchBegan()
        model.remoteTouchMoved(dx: 400, dy: 0)
        let target = try XCTUnwrap(model.clock.scrubTarget)
        model.remoteTouchEnded(dx: 400, dy: 0, cancelled: true)
        XCTAssertFalse(model.isScrubbing)
        XCTAssertNil(model.clock.scrubTarget)
        XCTAssertLessThan(model.clock.position, target - 5)
        XCTAssertEqual(model.overlay, .controls)
    }

    /// TV, 1 Dec 2026: a thumb put back on the pad between two gestures is a
    /// light tap, and it made the bar vanish.
    func testALightTapNeverHidesTheBar() async throws {
        let model = try await playingFixture()
        defer { model.teardown() }
        model.hideControls()
        model.remoteTapped()
        XCTAssertEqual(model.overlay, .controls)
        model.remoteTapped()
        XCTAssertEqual(model.overlay, .controls)
        model.controlsFocusOnBar = true
        drag(model, points: 400)
        model.commitScrub()
        model.remoteTapped()
        XCTAssertEqual(model.overlay, .controls, "The bar stays a moment after a seek.")
        XCTAssertTrue(model.isPlaying)
        for _ in 0..<150 where model.overlay == .controls { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(model.overlay, .none, "And leaves on its own while the film runs.")
    }

    func testOtherTransportKeepsItsExistingIdleCancellation() async throws {
        let model = try await playingFixture()
        defer { model.teardown() }
        model.usesNTVControls = false
        model.showControls()
        model.beginScrub()
        drag(model, points: 400)
        XCTAssertTrue(model.isScrubbing)
        try await Task.sleep(for: .milliseconds(6300))
        XCTAssertFalse(model.isScrubbing, "The nTV bar change must not disable other transports’ idle cancellation.")
        XCTAssertNil(model.clock.scrubTarget)
    }
}
