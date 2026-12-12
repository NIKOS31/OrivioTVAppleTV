import XCTest

final class NTVPlayerBarTests: XCTestCase {
    func testTimelineKeepsOneBarThroughPreviewCancelAndCommit() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvPlayerDemo"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let play = app.buttons["ntv.player.play"]
        var opening: XCUIElementSnapshot?
        for _ in 0..<10 {
            remote.press(.up)
            if let snapshot = try? play.snapshot() { opening = snapshot; break }
        }
        XCTAssertEqual(try XCTUnwrap(opening).label, "Pause")
        remote.press(.playPause)
        XCTAssertEqual(try play.snapshot().label, "Lecture")
        remote.press(.up)
        let timeline = app.buttons["ntv.player.timeline"]
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: timeline)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed)
        let transport = app.descendants(matching: .any)["ntv.player.transport"].firstMatch

        func matching(_ identifier: String, in snapshot: XCUIElementSnapshot) -> [XCUIElementSnapshot] {
            (snapshot.identifier == identifier ? [snapshot] : [])
                + snapshot.children.flatMap { matching(identifier, in: $0) }
        }
        let before = try transport.snapshot()
        let originalBar = try XCTUnwrap(matching("ntv.player.seek.progress", in: before).first).frame
        for confirm in [false, true] {
            remote.press(.select)
            remote.press(.right)
            // Presence, value and geometry share one fresh AX read before idle expiry.
            let preview = try transport.snapshot()
            XCTAssertEqual(preview.identifier, "ntv.player.transport")
            XCTAssertEqual(matching("ntv.player.timeline", in: preview).count, 1)
            XCTAssertTrue(matching("ntv.player.seek.progress", in: preview).isEmpty)
            let bars = matching("ntv.player.seek.preview", in: preview)
            XCTAssertEqual(bars.count, 1, "Adjusting must retain one timeline inside the existing transport.")
            let bar = try XCTUnwrap(bars.first)
            XCTAssertEqual(bar.frame.minY, originalBar.minY, accuracy: 1)
            XCTAssertEqual(bar.frame.minX, originalBar.minX, accuracy: 1)
            XCTAssertEqual(bar.frame.width, originalBar.width, accuracy: 1)
            let value = try XCTUnwrap(bar.value as? String)
            XCTAssertTrue(value.hasPrefix("Lecture "))
            XCTAssertTrue(value.contains(", cible "))
            remote.press(confirm ? .select : .menu)
            let settled = try transport.snapshot()
            XCTAssertEqual(matching("ntv.player.timeline", in: settled).count, 1)
            XCTAssertTrue(matching("ntv.player.seek.preview", in: settled).isEmpty)
            let settledBar = try XCTUnwrap(matching("ntv.player.seek.progress", in: settled).first)
            XCTAssertEqual(settledBar.frame.minY, originalBar.minY, accuracy: 1)
            XCTAssertEqual(try XCTUnwrap(matching("ntv.player.play", in: settled).first).label, "Lecture",
                           "Cancel and commit must preserve the paused transport.")
            let playFocused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: play)
            XCTAssertEqual(XCTWaiter.wait(for: [playFocused], timeout: 5), .completed)
            remote.press(.down)
            let pillFocused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: app.buttons["ntv.player.restart"])
            XCTAssertEqual(XCTWaiter.wait(for: [pillFocused], timeout: 5), .completed,
                           "The restored first pill must expose its actual focus after cancel and commit.")
            remote.press(.up)
            let restoredPlayFocused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: play)
            XCTAssertEqual(XCTWaiter.wait(for: [restoredPlayFocused], timeout: 5), .completed)
            if !confirm {
                remote.press(.up)
                let timelineFocused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: timeline)
                XCTAssertEqual(XCTWaiter.wait(for: [timelineFocused], timeout: 5), .completed)
            }
        }
    }

    /// Player split, step 0 (owner's request, 5 Dec 2026): how often the
    /// player's views are evaluated, paused and playing with the controls up.
    /// The reference every later step of the split is compared with; the
    /// counts are attached to the result as "ntv-player-redraws".
    func testPlayerRedrawCountsReference() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvPlayerDemo", "-ntvPlayerEvaluationFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let play = app.buttons["ntv.player.play"]
        var opened = false
        for _ in 0..<10 {
            remote.press(.up)
            if play.waitForExistence(timeout: 2) { opened = true; break }
        }
        XCTAssertTrue(opened, "The demo player must show its transport.")
        let transport = app.descendants(matching: .any)["ntv.player.transport"].firstMatch

        func find(_ identifier: String, in snapshot: XCUIElementSnapshot) -> XCUIElementSnapshot? {
            if snapshot.identifier == identifier { return snapshot }
            for child in snapshot.children { if let hit = find(identifier, in: child) { return hit } }
            return nil
        }
        func counts(_ snapshot: XCUIElementSnapshot?) throws -> [String: Int] {
            let value = try XCTUnwrap(snapshot?.value as? String, "The redraw counters must be exposed.")
            var result: [String: Int] = [:]
            for part in value.split(separator: ";") {
                let pair = part.split(separator: "=")
                if pair.count == 2, let number = Int(pair[1]) { result[String(pair[0])] = number }
            }
            return result
        }
        /// Controls count from the Play button, time count from the time label,
        /// both from one snapshot.
        func read() throws -> (controls: Int, time: Int, label: String) {
            let snapshot = try transport.snapshot()
            let playSnapshot = find("ntv.player.play", in: snapshot)
            let controls = try XCTUnwrap(try counts(playSnapshot)["controls"])
            let time = try XCTUnwrap(try counts(find("ntv.player.position", in: snapshot))["time"])
            return (controls, time, playSnapshot?.label ?? "")
        }

        // Paused, controls up: nothing on screen changes.
        remote.press(.playPause)
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Lecture"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 5), .completed)
        Thread.sleep(forTimeInterval: 1.5)
        let pausedStart = try read()
        XCTAssertGreaterThan(pausedStart.controls, 0, "The controls counter must be live.")
        XCTAssertGreaterThan(pausedStart.time, 0, "The time counter must be live.")
        Thread.sleep(forTimeInterval: 4)
        let pausedEnd = try read()

        // Playing, controls still up (they hide after five idle seconds).
        remote.press(.playPause)
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Pause"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 5), .completed)
        let playingStart = try read()
        Thread.sleep(forTimeInterval: 2.5)
        let playingEnd = try read()
        XCTAssertEqual(playingEnd.label, "Pause", "The window must end before the controls hide.")
        XCTAssertGreaterThanOrEqual(playingEnd.time - playingStart.time, 2,
                                    "Playing, the time label must follow the clock.")

        // One hide and show of the transport while playing: how many times the
        // whole screen and the controls are evaluated to bring the bar back
        // (the owner's TV drops to 21 fps on that press, 6 Dec 2026).
        // The bar hides by itself (five idle seconds): Back on a hidden bar
        // would leave the player.
        func cycleCounts() throws -> (screen: Int, controls: Int, time: Int) {
            let snapshot = try transport.snapshot()
            let playCounts = try counts(find("ntv.player.play", in: snapshot))
            return (try XCTUnwrap(playCounts["screen"]), try XCTUnwrap(playCounts["controls"]),
                    try XCTUnwrap(try counts(find("ntv.player.position", in: snapshot))["time"]))
        }
        // The hidden bar stays built: its controls are absent or disabled
        // (owner's decision, 10 and 12 Dec 2026), and back means enabled again.
        let barHidden = NSPredicate(format: "exists == false OR isEnabled == false")
        let barShown = NSPredicate(format: "exists == true AND isEnabled == true")
        let cycleStart = try cycleCounts()
        let hidden = XCTNSPredicateExpectation(predicate: barHidden, object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 10), .completed,
                       "The transport must hide after five idle seconds.")
        Thread.sleep(forTimeInterval: 1)
        remote.press(.up)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: barShown, object: play)], timeout: 5), .completed,
                       "Up must bring the transport back.")
        Thread.sleep(forTimeInterval: 1)
        let cycleEnd = try cycleCounts()

        // Main-thread time of each raise and drop of the bar (ms over the 300 ms
        // after it), four more cycles: Back hides the bar, Up brings it back,
        // Down moves focus so the controls re-read the probe.
        let restart = app.buttons["ntv.player.restart"]
        for _ in 0..<4 {
            remote.press(.menu)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: barHidden, object: play)], timeout: 5), .completed,
                "Back must hide the transport.")
            Thread.sleep(forTimeInterval: 1)
            remote.press(.up)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: barShown, object: play)], timeout: 5), .completed,
                           "Up must bring the transport back.")
            Thread.sleep(forTimeInterval: 1)
            remote.press(.down)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "hasFocus == true"), object: restart)], timeout: 5), .completed,
                "Down from Play must reach Recommencer.")
        }
        let probe = (find("ntv.player.play", in: try transport.snapshot())?.value as? String) ?? ""
        func costs(_ key: String) -> String {
            probe.split(separator: ";").first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) } ?? "none"
        }

        let report = """
        paused 4 s: controls +\(pausedEnd.controls - pausedStart.controls), time +\(pausedEnd.time - pausedStart.time)
        playing 2.5 s: controls +\(playingEnd.controls - playingStart.controls), time +\(playingEnd.time - playingStart.time)
        hide and show: screen +\(cycleEnd.screen - cycleStart.screen), controls +\(cycleEnd.controls - cycleStart.controls), time +\(cycleEnd.time - cycleStart.time)
        main thread per show (ms): \(costs("showms"))
        main thread per hide (ms): \(costs("hidems"))
        """
        print("NTV-PLAYER-REDRAWS " + report.replacingOccurrences(of: "\n", with: " | "))
        let attachment = XCTAttachment(string: report)
        attachment.name = "ntv-player-redraws"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
