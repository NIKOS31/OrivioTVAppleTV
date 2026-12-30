import XCTest

/// Exercises the actual tvOS remote and the existing navigation callbacks.
/// Navigation remains covered offline. The catalog journey additionally uses
/// the engine's default Cinemeta addon, exercising real generic catalog data.
final class NTVDesignSmoke: XCTestCase {
    func testMovieAndSeriesRecommendationCarouselsKeepDetailsAndRowsReachable() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvCatalogCategoriesDemo",
            "-ntvRowLayoutFixture", "-ntvCatalogThreeRowsFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.buttons["ntv.poster.movie.fixture.catalog.fixture-row-0.0"].waitForExistence(timeout: 20))
        for (type, destination) in [("movie", "5"), ("series", "6")] {
            openMainDestination(destination, in: app)
            let first = app.buttons["ntv.poster.\(type).fixture.catalog.fixture-row-0.0"]
            // Selecting the open section can restore its recommendation action.
            if app.buttons["ntv.catalog.\(type).spotlight"].hasFocus { remote.press(.down) }
            XCTAssertTrue(focused(first, timeout: 10))
            let categories = app.buttons["ntv.catalog.\(type).openCategories"]
            let feature = app.buttons["ntv.catalog.\(type).spotlight"]
            remote.press(.up)
            XCTAssertTrue(focused(feature, timeout: 8), "Up from the first shelf must reach See details directly.")
            remote.press(.up)
            XCTAssertTrue(focused(categories, timeout: 8), "Categories stays one Up above See details.")
            remote.press(.left)
            XCTAssertTrue(focused(feature, timeout: 8))
            XCTAssertEqual(feature.value as? String, "Proposition 1 sur 10")
            let firstLabel = feature.label
            remote.press(.right)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", "Proposition 2 sur 10"), object: feature)], timeout: 8), .completed)
            XCTAssertNotEqual(feature.label, firstLabel)
            XCTAssertTrue(focused(feature, timeout: 5))
            XCTAssertTrue(backdropMatches(app, identifier: "ntv.catalog.\(type).backdrop",
                contentID: "fixture.catalog.fixture-row-0.1"))
            remote.press(.left)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", "Proposition 1 sur 10"), object: feature)], timeout: 8), .completed)
            XCTAssertEqual(feature.label, firstLabel)
            if type == "movie" {
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "value != %@", "Proposition 1 sur 10"), object: feature)], timeout: 16), .completed,
                    "A visible, idle recommendation must advance without removing focus.")
                XCTAssertTrue(focused(feature, timeout: 5))
                for _ in 0..<10 {
                    if feature.value as? String == "Proposition 1 sur 10" { break }
                    remote.press(.left)
                }
                XCTAssertEqual(feature.value as? String, "Proposition 1 sur 10")
            }
            capture("ntv-\(type)-recommendation-carousel")
            remote.press(.select)
            let detailTitle = app.descendants(matching: .any)["ntv.detail.title"].firstMatch
            XCTAssertTrue(detailTitle.waitForExistence(timeout: 15))
            XCTAssertEqual(detailTitle.label, "Titre de catalogue 1")
            remote.press(.menu)
            XCTAssertTrue(focused(feature, timeout: 10), "Back must restore the selected recommendation action.")
            remote.press(.down)
            XCTAssertTrue(focused(first, timeout: 8))
            remote.press(.up)
            XCTAssertTrue(focused(feature, timeout: 8), "After a detail round trip, Up from the first shelf reaches See details again.")
            remote.press(.up)
            XCTAssertTrue(focused(categories, timeout: 8), "The Categories route remains intact, one Up above See details.")
        }
    }

    func testDisablingBackdropKeepsHomeRecommendationsAvailable() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture", "-panePerformance"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["ntv.home.spotlight"].waitForExistence(timeout: 20))
        func backdropSetting() -> XCUIElement {
            openMainDestination("3", in: app, enterContent: false)
            let category = app.buttons["ntv.settings.category.performance"]
            focusVertically(category, in: app)
            XCUIRemote.shared.press(.select)
            XCUIRemote.shared.press(.right)
            let toggle = app.buttons["ntv.performance.heroBackdrop"]
            focusVertically(toggle, in: app)
            return toggle
        }
        let toggle = backdropSetting()
        let original = try XCTUnwrap(toggle.value as? String)
        XCTAssertTrue(["Activé", "Désactivé"].contains(original))
        if original == "Activé" { XCUIRemote.shared.press(.select) }
        defer {
            let restored = backdropSetting()
            if restored.value as? String != original { XCUIRemote.shared.press(.select) }
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "Désactivé"), object: toggle)], timeout: 5), .completed)
        openMainDestination("0", in: app)
        let feature = app.buttons["ntv.home.spotlight"]
        XCTAssertTrue(feature.waitForExistence(timeout: 15), "Turning off artwork must not remove recommendations or their action.")
        XCTAssertTrue(focused(feature, timeout: 8))
        XCTAssertEqual(feature.value as? String, "Proposition 1 sur 2")
        capture("ntv-home-recommendations-with-backdrop-disabled")
    }

    /// Settings build their groups lazily since the Christmas build (53 fps on the
    /// owner's TV). A lazy stack releases groups off screen, and on tvOS a run of
    /// Up presses can then find nothing above and leave the pane. It must not.
    func testSettingsPlaybackRunOfUpPressesStaysInThePane() {
        continueAfterFailure = false
        executionTimeAllowance = 300
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["ntv.home.spotlight"].waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        openMainDestination("3", in: app, enterContent: false)
        focusVertically(app.buttons["ntv.settings.category.playback"], in: app)
        remote.press(.select)
        remote.press(.right)
        let first = app.buttons["ntv.settings.resumePrompt"]
        focusVertically(first, in: app)
        func current() -> String {
            let element = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
            return element.exists ? element.identifier + "|" + element.label : ""
        }
        var trail = [current()]
        var still = 0
        while trail.count < 90, still < 2 {
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.6)
            let now = current()
            XCTAssertFalse(now.isEmpty)
            if now == trail.last { still += 1 } else { still = 0; trail.append(now) }
        }
        XCTAssertGreaterThan(trail.count, 15, "The playback pane must be long enough to release its first groups.")
        XCTAssertFalse(first.exists && first.isHittable, "The first group must be off screen before the climb.")
        capture("ntv-settings-playback-bottom")
        for _ in 1..<trail.count { remote.press(.up) }
        Thread.sleep(forTimeInterval: 1)
        let landed = current()
        capture("ntv-settings-playback-after-up-run")
        XCTAssertTrue(trail.contains(landed), "A run of Up presses left the playback settings for \(landed).")
        focusVertically(first, in: app)
    }

    /// The caption settings show the caption: a panel above them, and the
    /// option a list has focus on, drawn where captions sit.
    func testSubtitleSettingsPreviewTheCaption() {
        continueAfterFailure = false
        executionTimeAllowance = 300
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["ntv.home.spotlight"].waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        openMainDestination("3", in: app, enterContent: false)
        focusVertically(app.buttons["ntv.settings.category.playback"], in: app)
        remote.press(.select)
        remote.press(.right)
        focusVertically(app.buttons["ntv.settings.resumePrompt"], in: app)
        let size = app.buttons.matching(NSPredicate(
            format: "hasFocus == true AND label CONTAINS %@", "Taille du texte")).firstMatch
        for _ in 0..<60 where !size.exists {
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.4)
        }
        XCTAssertTrue(size.exists, "The pane reaches the caption size.")
        let panel = app.descendants(matching: .any)["ntv.subtitle.previewPanel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(panel.frame), "The preview sits above the size, on screen.")
        capture("ntv-settings-subtitle-preview")
        remote.press(.select)
        let strip = app.descendants(matching: .any)["ntv.subtitle.preview"]
        XCTAssertTrue(strip.waitForExistence(timeout: 5), "The size list previews the caption.")
        XCTAssertGreaterThan(strip.frame.maxY, app.windows.firstMatch.frame.height * 0.6,
                             "The preview is drawn low, where captions sit.")
        remote.press(.down)
        Thread.sleep(forTimeInterval: 0.6)
        capture("ntv-settings-subtitle-preview-size")
        remote.press(.menu)
        XCTAssertTrue(strip.waitForNonExistence(timeout: 5))
        XCTAssertTrue(focused(size, timeout: 5), "Back returns to the size row.")
    }

    private func openMainDestination(_ destination: String, in app: XCUIApplication, enterContent: Bool = true) {
        let remote = XCUIRemote.shared
        let navigation = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.navigation."))
        for _ in 0..<3 {
            if navigation.firstMatch.exists { break }
            remote.press(.menu)
            _ = navigation.firstMatch.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(navigation.firstMatch.exists)
        let target = app.buttons["ntv.navigation." + destination]
        focusVertically(target, in: app)
        remote.press(.select)
        if enterContent, target.hasFocus { remote.press(.right) }
    }

    private func focusVertically(_ target: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(target.waitForExistence(timeout: 15))
        for _ in 0..<24 {
            if target.hasFocus { return }
            let current = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
            XCTAssertTrue(current.exists)
            XCUIRemote.shared.press(current.frame.midY < target.frame.midY ? .down : .up)
        }
        XCTAssertTrue(focused(target, timeout: 5))
    }

    func testCatalogVerticalMovesKeepTheCatalogBodyUnchanged() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvCatalogCategoriesDemo",
            "-ntvRowLayoutFixture", "-ntvCatalogThreeRowsFixture", "-ntvCatalogEvaluationFixture",
            "-orivio.diag.capture.v1", "YES"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let first = app.buttons["ntv.poster.movie.fixture.catalog.fixture-row-0.0"]
        let second = app.buttons["ntv.poster.movie.fixture.catalog.fixture-row-1.0"]
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        let movies = app.buttons["ntv.navigation.5"]
        for _ in 0..<3 {
            if movies.hasFocus { break }
            remote.press(.menu)
            if focused(movies, timeout: 2) { break }
        }
        XCTAssertTrue(focused(movies, timeout: 5))
        remote.press(.right)
        XCTAssertTrue(focused(first, timeout: 8))
        // Mount both shelves before measuring; this checks updates, not initial loading.
        remote.press(.down)
        XCTAssertTrue(focused(second, timeout: 8))
        remote.press(.up)
        XCTAssertTrue(focused(first, timeout: 8))
        let heading = app.staticTexts["ntv.catalog.movie.heading"]
        let before = try XCTUnwrap(Int(heading.value as? String ?? ""))
        XCTAssertGreaterThan(before, 0, "The test must read the actual app's enabled render probe.")
        remote.press(.down)
        XCTAssertTrue(focused(second, timeout: 8))
        remote.press(.up)
        XCTAssertTrue(focused(first, timeout: 8))
        let after = try XCTUnwrap(Int(heading.value as? String ?? ""))
        let counts = XCTAttachment(string: "catalogBodyBefore=\(before); catalogBodyAfter=\(after); verticalCommands=2")
        counts.name = "ntv-catalog-body-evaluations"
        counts.lifetime = .keepAlways
        add(counts)
        XCTAssertEqual(after, before, "Moving between loaded shelves must not recompute the whole catalog body.")
    }

    /// Owner's TV (3 Dec 2026): Up/Down in the side rail drops to 48 fps.
    /// Runs 47194722579 and 47370897306 measured one catalog body per rail step
    /// (+6 for 6), the second with the rail's focus watched from a leaf. The
    /// page is now an equatable NTVStablePage. Still a measurement: it becomes
    /// a rule once a run shows +0.
    func testMeasureCatalogBodyWorkPerRailStep() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvCatalogCategoriesDemo",
            "-ntvRowLayoutFixture", "-ntvCatalogThreeRowsFixture", "-ntvCatalogEvaluationFixture",
            "-orivio.diag.capture.v1", "YES"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let first = app.buttons["ntv.poster.movie.fixture.catalog.fixture-row-0.0"]
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        let movies = app.buttons["ntv.navigation.5"]
        for _ in 0..<3 {
            if movies.hasFocus { break }
            remote.press(.menu)
            if focused(movies, timeout: 2) { break }
        }
        XCTAssertTrue(focused(movies, timeout: 5))
        let heading = app.staticTexts["ntv.catalog.movie.heading"]
        let before = try XCTUnwrap(Int(heading.value as? String ?? ""))
        let rail = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true",
                                                    "ntv.navigation."))
        var steps = 0
        for direction in [XCUIRemote.Button.down, .up, .down, .up, .down, .up] {
            remote.press(direction)
            Thread.sleep(forTimeInterval: 0.8)
            XCTAssertTrue(rail.firstMatch.exists, "Each step stays in the rail.")
            steps += 1
        }
        XCTAssertTrue(focused(movies, timeout: 5))
        let after = try XCTUnwrap(Int(heading.value as? String ?? ""))
        let counts = XCTAttachment(string: "catalogBodyBefore=\(before); catalogBodyAfter=\(after); railSteps=\(steps)")
        counts.name = "ntv-catalog-body-per-rail-step"
        counts.lifetime = .keepAlways
        add(counts)
        print("NTV-RAIL-MEASURE catalogBody +\(after - before) for \(steps) rail steps")
        // +6 for 6 steps before NTVStablePage (48 fps on the owner's TV), +0 in run 47511481576.
        XCTAssertEqual(after - before, 0, "A step in the rail must not rebuild the Films page behind it.")
    }

    /// Same check on Home, still rebuilt on each rail step until 5 Dec 2026:
    /// the owner's rail stayed at 48 fps there after Films was fixed.
    func testHomeBodyStaysStillWhileTheRailMoves() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture",
                               "-ntvCatalogEvaluationFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.buttons["ntv.home.spotlight"].waitForExistence(timeout: 20))
        let home = app.buttons["ntv.navigation.0"]
        for _ in 0..<3 {
            if home.hasFocus { break }
            remote.press(.menu)
            if focused(home, timeout: 2) { break }
        }
        XCTAssertTrue(focused(home, timeout: 5))
        let heading = app.staticTexts["ntv.home.heading"]
        let before = try XCTUnwrap(Int(heading.value as? String ?? ""))
        let rail = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true",
                                                    "ntv.navigation."))
        for direction in [XCUIRemote.Button.down, .up, .down, .up, .down, .up] {
            remote.press(direction)
            Thread.sleep(forTimeInterval: 0.8)
            XCTAssertTrue(rail.firstMatch.exists, "Each step stays in the rail.")
        }
        XCTAssertTrue(focused(home, timeout: 5))
        let after = try XCTUnwrap(Int(heading.value as? String ?? ""))
        let counts = XCTAttachment(string: "homeBodyBefore=\(before); homeBodyAfter=\(after); railSteps=6")
        counts.name = "ntv-home-body-per-rail-step"
        counts.lifetime = .keepAlways
        add(counts)
        print("NTV-RAIL-MEASURE homeBody +\(after - before) for 6 rail steps")
        XCTAssertEqual(after - before, 0, "A step in the rail must not rebuild Home behind it.")
    }

    /// What one step in the open rail costs, page aside: how often the app's
    /// root and the rail itself run again, and main-thread time in the 300 ms
    /// after the press. Owner's TV, 12 Dec 2026: 56 fps opening the rail, 50
    /// while moving in it.
    func testMeasureRailStepCost() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture",
                               "-ntvRailCostFixture", "-orivio.diag.capture.v1", "YES"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.buttons["ntv.home.spotlight"].waitForExistence(timeout: 20))
        let home = app.buttons["ntv.navigation.0"]
        for _ in 0..<3 {
            if home.hasFocus { break }
            remote.press(.menu)
            if focused(home, timeout: 2) { break }
        }
        XCTAssertTrue(focused(home, timeout: 5))
        let probe = app.descendants(matching: .any)["ntv.rail.probe"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 5))
        func fields() throws -> [String: String] {
            let text = try XCTUnwrap(probe.value as? String)
            return Dictionary(text.split(separator: ";").compactMap { part in
                let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                return pair.count == 2 ? (pair[0], pair[1]) : nil
            }, uniquingKeysWith: { $1 })
        }
        // One step first: it settles what the opening itself still redraws.
        remote.press(.down)
        Thread.sleep(forTimeInterval: 1)
        let before = try fields()
        for direction in [XCUIRemote.Button.down, .down, .up, .down, .up, .up] {
            remote.press(direction)
            Thread.sleep(forTimeInterval: 0.8)
        }
        let after = try fields()
        func delta(_ key: String) throws -> Int {
            try XCTUnwrap(Int(after[key] ?? "")) - XCTUnwrap(Int(before[key] ?? ""))
        }
        let root = try delta("root"), rail = try delta("rail")
        let report = "root +\(root), rail +\(rail) for 6 steps; main thread per step (ms): \(after["stepms"] ?? "none")"
        print("NTV-RAIL-MEASURE stepCost " + report)
        let attachment = XCTAttachment(string: report)
        attachment.name = "ntv-rail-step-cost"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(root, 0, "A step in the rail must not run the app's root again.")
        XCTAssertEqual(rail, 0, "A step in the rail redraws the two labels concerned, not the whole rail.")
    }

    /// Right out of the open rail, from an entry level with the posters, where
    /// tvOS finds a card of its own past the panel's edge (the second one) before
    /// the app hands focus to the first: the double hop of the owner's video.
    /// Then Up must still reach the recommendation and Categories.
    func testRightOutOfTheRailLandsOnceAndUpStillLeaves() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvCatalogCategoriesDemo",
            "-ntvRowLayoutFixture", "-ntvCatalogThreeRowsFixture", "-ntvRailCostFixture",
            "-orivio.diag.capture.v1", "YES"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let first = app.buttons["ntv.poster.movie.fixture.catalog.fixture-row-0.0"]
        let second = app.buttons["ntv.poster.movie.fixture.catalog.fixture-row-1.0"]
        let movies = app.buttons["ntv.navigation.5"], search = app.buttons["ntv.navigation.1"]
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        func openRail() {
            for _ in 0..<3 {
                if movies.hasFocus { break }
                remote.press(.menu)
                if focused(movies, timeout: 2) { break }
            }
            XCTAssertTrue(focused(movies, timeout: 5))
        }
        openRail()
        remote.press(.right)
        XCTAssertTrue(focused(first, timeout: 8))
        remote.press(.down)
        XCTAssertTrue(focused(second, timeout: 8))
        openRail()
        for _ in 0..<3 { remote.press(.down) }
        XCTAssertTrue(focused(search, timeout: 5), "Films, Séries, Animés, then Recherche.")
        remote.press(.right)
        XCTAssertTrue(focused(first, timeout: 8), "Right out of the rail enters the first shelf at its first poster.")
        XCTAssertTrue(reachCategories(app, type: "movie"), "Up must still leave the first shelf after the rail.")
        openRail()
        let value = app.descendants(matching: .any)["ntv.rail.probe"].firstMatch.value as? String ?? ""
        let hops = value.split(separator: ";").first { $0.hasPrefix("posters=") }.flatMap { Int($0.dropFirst(8)) }
        print("NTV-RAIL-MEASURE postersFocusedPerExit \(hops.map(String.init) ?? "none")")
        XCTAssertEqual(hops, 1, "Right out of the rail must not stop on another poster on its way to the first.")
    }

    func testFirstCardStaysClearOfTheRailHoweverItWasReached() throws {
        try exerciseRailExits(late: false)
    }

    /// The row's scroll arriving after the focus move, as on a slow box.
    func testFirstCardStaysClearOfTheRailWhenTheRowScrollsLate() throws {
        try exerciseRailExits(late: true)
    }

    /// Leaves the rail to each kind of row, after several ways into the rail,
    /// and reports where the first card ends up. Every case is measured before
    /// anything is asserted: one run must tell which rows are wrong.
    private func exerciseRailExits(late: Bool) throws {
        continueAfterFailure = false
        executionTimeAllowance = 420
        let remote = XCUIRemote.shared
        var wrong: [String] = []
        // Left on a catalog's first poster has its own meaning: Back opens the rail there.
        func run(_ page: String, _ arguments: [String], tab: String, opening: XCUIRemote.Button,
                 rows: [(String, String)]) {
            let app = XCUIApplication()
            app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture"] + arguments
                + (late ? ["-ntvLateRowScrollFixture"] : [])
            app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
            app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
            app.launch()
            defer { app.terminate() }
            let rail = app.buttons[tab]
            XCTAssertTrue(rail.waitForExistence(timeout: 20))
            func openRail() {
                for _ in 0..<3 {
                    if rail.hasFocus { break }
                    remote.press(opening)
                    if focused(rail, timeout: 2) { break }
                }
                XCTAssertTrue(focused(rail, timeout: 5))
            }
            for (name, id) in rows {
                let first = app.buttons[id]
                for _ in 0..<5 {
                    if first.hasFocus { break }
                    remote.press(.down)
                    if focused(first, timeout: 2) { break }
                }
                XCTAssertTrue(focused(first, timeout: 5), "\(page) \(name)")
                Thread.sleep(forTimeInterval: 0.8)
                let before = first.frame.minX
                for way in ["rest", "back", "lefts"] {
                    if way != "rest" { for _ in 0..<5 { remote.press(.right) } }
                    if way == "back" {
                        remote.press(.menu)
                        XCTAssertTrue(focused(first, timeout: 5), "\(page) \(name) \(way)")
                    }
                    if way == "lefts" { for _ in 0..<5 { remote.press(.left) } }
                    openRail()
                    remote.press(.right)
                    XCTAssertTrue(focused(first, timeout: 8), "\(page) \(name) \(way)")
                    Thread.sleep(forTimeInterval: 1.2)
                    let after = first.frame.minX
                    let line = "\(page) \(name) \(way) late=\(late): \(before) -> \(after)"
                    print("NTV-RAIL-MEASURE exitX \(line)")
                    if abs(after - before) > 2 {
                        wrong.append(line)
                        capture("ntv-rail-exit-\(page)-\(name)-\(way)")
                    }
                }
            }
        }
        run("home", ["-ntvContinueRowFixture"], tab: "ntv.navigation.0", opening: .left,
            rows: [("continue", "ntv.home.continue.fixture.continue.0"),
                   ("posters", "ntv.home.poster.movie.fixture.row.0.item.0")])
        run("movies", ["-ntvCatalogCategoriesDemo", "-ntvCatalogThreeRowsFixture"], tab: "ntv.navigation.5", opening: .menu,
            rows: [("posters", "ntv.poster.movie.fixture.catalog.fixture-row-0.0")])
        XCTAssertTrue(wrong.isEmpty, "First cards left out of place: \(wrong.joined(separator: " | "))")
    }

    /// Owner's TV, 12 Dec 2026: leaving the rail, the first card sat partly
    /// under it. The hand-off scrolls the row back to its first card, and that
    /// must bring it to the page's margin, not to the screen's edge.
    func testLeavingTheRailKeepsTheFirstContinueCardClearOfIt() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture", "-ntvContinueRowFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.buttons["ntv.home.spotlight"].waitForExistence(timeout: 20))
        let first = app.buttons["ntv.home.continue.fixture.continue.0"]
        let home = app.buttons["ntv.navigation.0"]
        for _ in 0..<4 {
            if first.hasFocus { break }
            remote.press(.down)
            if focused(first, timeout: 2) { break }
        }
        XCTAssertTrue(focused(first, timeout: 5))
        Thread.sleep(forTimeInterval: 0.8)
        // An episode still does not name its show: every card is captioned.
        let second = app.buttons["ntv.home.continue.fixture.continue.1"]
        for (name, card) in [("Les Marées", first), ("Le Dernier Phare", second)] {
            let captions = app.staticTexts.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex
            XCTAssertTrue(captions.contains { $0.frame.minY >= card.frame.maxY - 2 && $0.frame.minX < card.frame.maxX
                              && $0.frame.maxX > card.frame.minX },
                          "\(name) must be named under its card, selected or not.")
        }
        let before = first.frame.minX
        for _ in 0..<3 {
            if home.hasFocus { break }
            remote.press(.left)
            if focused(home, timeout: 2) { break }
        }
        XCTAssertTrue(focused(home, timeout: 5))
        remote.press(.right)
        XCTAssertTrue(focused(first, timeout: 8))
        Thread.sleep(forTimeInterval: 0.8)
        let after = first.frame.minX
        capture("ntv-continue-row-after-rail")
        print("NTV-RAIL-MEASURE continueCardX \(before) -> \(after), rail ends at \(home.frame.maxX)")
        XCTAssertEqual(after, before, accuracy: 2, "The first card must come back where it was, clear of the rail.")
    }

    /// "Prochains épisodes" announces what cannot be watched yet: smaller than
    /// the rows around it, and as easy to cross as any of them.
    func testUpcomingEpisodesAreASmallRowUnderContinueWatching() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture", "-ntvContinueRowFixture", "-ntvUpcomingFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.buttons["ntv.home.spotlight"].waitForExistence(timeout: 20))
        let resume = app.buttons["ntv.home.continue.fixture.continue.0"]
        func upcoming(_ index: Int) -> XCUIElement { app.buttons["ntv.home.upcoming.fixture.upcoming.\(index)"] }
        let first = upcoming(0)
        let poster = app.buttons["ntv.home.poster.movie.fixture.row.0.item.0"]
        for _ in 0..<4 {
            if resume.hasFocus { break }
            remote.press(.down)
            if focused(resume, timeout: 2) { break }
        }
        XCTAssertTrue(focused(resume, timeout: 5))
        let resumeHeight = resume.frame.height
        // From a card further along, so the entry itself is what finds the first.
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(focused(app.buttons["ntv.home.continue.fixture.continue.2"], timeout: 5))
        remote.press(.down)
        XCTAssertTrue(focused(first, timeout: 8), "Down must enter the row at its first card.")
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertTrue(app.staticTexts["ntv.home.upcoming.heading"].exists)
        XCTAssertLessThan(first.frame.height, resumeHeight * 0.6)
        XCTAssertEqual(first.label, "Demain, Les Marées, saison 2, épisode 1")
        XCTAssertGreaterThanOrEqual(first.frame.minX, app.buttons["ntv.navigation.0"].frame.maxX, "Clear of the rail.")
        capture("ntv-home-upcoming-row")
        let restingX = first.frame.minX

        for _ in 0..<4 { remote.press(.right) }
        XCTAssertTrue(focused(upcoming(4), timeout: 5))
        capture("ntv-home-upcoming-row-scrolled")
        remote.press(.menu)
        XCTAssertTrue(focused(first, timeout: 8), "Back returns to the first card before leaving the row.")
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(first.frame.minX, restingX, accuracy: 2)

        remote.press(.down)
        XCTAssertTrue(focused(poster, timeout: 8))
        remote.press(.up)
        XCTAssertTrue(focused(first, timeout: 8))
        remote.press(.up)
        XCTAssertTrue(focused(resume, timeout: 8))
        remote.press(.down)
        XCTAssertTrue(focused(first, timeout: 8))

        let home = app.buttons["ntv.navigation.0"]
        for _ in 0..<3 {
            if home.hasFocus { break }
            remote.press(.left)
            if focused(home, timeout: 2) { break }
        }
        XCTAssertTrue(focused(home, timeout: 5))
        remote.press(.right)
        XCTAssertTrue(focused(first, timeout: 8), "Leaving the rail returns to the row it was opened from.")
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(first.frame.minX, restingX, accuracy: 2)

        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["ntv.detail.screen"].firstMatch.waitForExistence(timeout: 15),
                      "An episode to come opens its show, never the player.")
    }

    func testAnimeOpensSharedMovieAndEpisodeSourcesWithoutAddonSearch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvTopMenuDemo", "-ntvAnimeDirectFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let settings = app.buttons["ntv.navigation.3"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        for _ in 0..<3 {
            if settings.hasFocus { break }
            remote.press(.menu)
            if focused(settings, timeout: 2) { break }
        }
        XCTAssertTrue(focused(settings, timeout: 5))
        let anime = app.buttons["ntv.navigation.8"]
        for _ in 0..<8 {
            if anime.hasFocus { break }
            remote.press(.left)
        }
        XCTAssertTrue(focused(anime, timeout: 5))
        remote.press(.select)
        let featured = app.buttons["ntv.anime.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 20))
        XCTAssertTrue(focused(app.buttons["ntv.anime.season"], timeout: 8))
        remote.press(.down)
        remote.press(.down)
        XCTAssertTrue(focused(featured, timeout: 5))
        for _ in 0..<6 {
            if featured.value as? String == "Proposition 1 sur 6" { break }
            remote.press(.left)
        }
        XCTAssertEqual(featured.value as? String, "Proposition 1 sur 6")
        for movie in [false, true] {
            remote.press(.select)
            let play = app.buttons["ntv.detail.play"]
            let sources = app.buttons["ntv.detail.sources"]
            XCTAssertTrue(play.waitForExistence(timeout: 15), "A click must open the same playable detail as Home.")
            XCTAssertFalse(app.buttons["ntv.anime.searchSources"].exists)
            XCTAssertFalse(app.textFields["ntv.search.field"].exists)
            XCTAssertTrue(focused(play, timeout: 8))
            remote.press(.right)
            XCTAssertTrue(focused(sources, timeout: 5))
            remote.press(.select)
            let row = app.buttons.matching(identifier: "ntv.sources.row").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 15))
            XCTAssertTrue(focused(row, timeout: 5))
            let expected = movie ? "Film de test · 1080p" : "Épisode 3.7 de test · 1080p"
            XCTAssertTrue(app.staticTexts[expected].exists, "The requested source must belong to the mapped movie or the addon's actual episode.")
            capture(movie ? "ntv-anime-direct-movie-sources" : "ntv-anime-direct-episode-sources")
            remote.press(.menu)
            XCTAssertTrue(play.waitForExistence(timeout: 8))
            remote.press(.menu)
            XCTAssertTrue(featured.waitForExistence(timeout: 8))
            XCTAssertTrue(focused(featured, timeout: 8))
            if !movie {
                remote.press(.right)
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "value == %@", "Proposition 2 sur 6"), object: featured)], timeout: 5), .completed)
            }
        }
    }

    func testSeanimeCatalogRapidMovesYieldToNewNavigation() {
        exerciseCatalogRapidMoves(seanime: true)
    }

    func testTopMenuCatalogRapidMovesYieldToNewNavigation() {
        exerciseCatalogRapidMoves(seanime: false)
    }

    private func exerciseCatalogRapidMoves(seanime: Bool) {
        continueAfterFailure = false
        executionTimeAllowance = 300
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvCatalogCategoriesDemo", "-ntvRowLayoutFixture"]
        if seanime { app.launchArguments += ["-ntvSeanimeDemo", "-ntvCatalogThreeRowsFixture"] }
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let movies = app.buttons["ntv.navigation.5"]
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        for _ in 0..<3 {
            if movies.hasFocus { break }
            remote.press(.menu)
            if focused(movies, timeout: 2) { break }
        }
        XCTAssertTrue(focused(movies, timeout: 5))
        remote.press(seanime ? .right : .down)
        XCTAssertTrue(focused(first, timeout: 8))
        if seanime {
            XCTAssertTrue(reachCategories(app, type: "movie"))
            remote.press(.select)
        } else { remote.press(.left) }
        let categoryPrefix = "ntv.category.movie."
        let categories = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", categoryPrefix))
        XCTAssertTrue(categories.firstMatch.waitForExistence(timeout: 8))
        let ids = categories.allElementsBoundByIndex.map(\.identifier)
        XCTAssertGreaterThanOrEqual(ids.count, 2)
        let sourceIDs = ids.prefix(2).map { String($0.dropFirst(categoryPrefix.count)) }
        let rows = sourceIDs.map { app.descendants(matching: .any)["ntv.catalog.shelf." + $0].firstMatch }
        remote.press(.right)
        let rowFirst = rows[0].buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).firstMatch
        XCTAssertTrue(focused(rowFirst, timeout: 8))
        for _ in 0..<6 { remote.press(.right) }
        remote.press(.down)
        let nextPosters = rows[1].buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.poster.movie."))
        let nextFirst = nextPosters.firstMatch
        XCTAssertTrue(focused(nextFirst, timeout: 8), "A vertical entry starts the next shelf at its first poster.")
        remote.press(.right)
        let nextSecond = nextPosters.element(boundBy: 1)
        XCTAssertTrue(focused(nextSecond, timeout: 5))
        // Covers the full existing 360ms retry window after the next action.
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(nextSecond.hasFocus, "An old category entry must not pull the viewer back after Right.")
        remote.press(.up)
        remote.press(.down)
        remote.press(.up)
        XCTAssertTrue(focused(rowFirst, timeout: 8), "Alternating rows must finish on the destination of the latest command.")
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(rowFirst.hasFocus)
        XCTAssertFalse(app.descendants(matching: .any)["ntv.catalog.movie.categoryPanel"].firstMatch.exists)
        capture(seanime ? "ntv-seanime-catalog-rapid-row-moves" : "ntv-top-catalog-rapid-row-moves")
        if seanime {
            // Separate geometry diagnostic: keep the earlier Down → Right retry regression unchanged.
            for _ in 0..<6 { remote.press(.right) }
            XCTAssertTrue(nextSecond.waitForExistence(timeout: 8))
            let viewport = app.scrollViews.containing(.any, identifier: "ntv.catalog.shelf." + sourceIDs[0]).firstMatch
            XCTAssertTrue(viewport.waitForExistence(timeout: 5))
            let beforeDown = settledFrame(nextSecond)
            XCTAssertGreaterThan(beforeDown.height, 0)
            XCTAssertGreaterThanOrEqual(beforeDown.minY, viewport.frame.minY)
            // Build 59: tvOS owns the scroll between adjacent shelves, as on
            // Home, and keeps the focused shelf near the middle, so the next
            // shelf may be partly below the edge (approved change, 2026-11-27).
            let wasFullyVisible = beforeDown.maxY <= viewport.frame.maxY
            capture("ntv-seanime-visible-row-before-down")
            remote.press(.down)
            XCTAssertTrue(focused(nextFirst, timeout: 8))
            // The second card stays unfocused, separating page movement from the focused card's scale.
            let afterDown = settledFrame(nextSecond)
            capture("ntv-seanime-visible-row-after-down")
            let geometry = XCTAttachment(string: "viewportY=\(viewport.frame.minY)...\(viewport.frame.maxY); beforeY=\(beforeDown.minY); afterY=\(afterDown.minY); posterHeight=\(beforeDown.height)")
            geometry.name = "ntv-catalog-visible-row-geometry"
            geometry.lifetime = .keepAlways
            add(geometry)
            if wasFullyVisible {
                XCTAssertLessThanOrEqual(abs(afterDown.minY - beforeDown.minY), beforeDown.height / 2,
                                         "An already visible poster may make room for its caption, but must not jump a whole shelf to the top.")
            } else {
                // A partly hidden shelf is brought fully on screen by one move.
                let landed = settledFrame(nextFirst)
                XCTAssertGreaterThanOrEqual(landed.minY, viewport.frame.minY - 2)
                XCTAssertLessThanOrEqual(landed.maxY, viewport.frame.maxY + 2,
                                         "Down must bring the focused poster of a partly hidden shelf fully on screen.")
            }
            Thread.sleep(forTimeInterval: 0.8)
            XCTAssertEqual(nextSecond.frame.minY, afterDown.minY, accuracy: 2,
                           "Settled row entry must not cause a second vertical adjustment.")
            remote.press(.up)
            XCTAssertTrue(focused(rowFirst, timeout: 8))
            // End separate geometry diagnostic.
            for _ in 0..<3 {
                remote.press(.menu)
                if focused(movies, timeout: 2) { break }
            }
            XCTAssertTrue(focused(movies, timeout: 5))
            let series = app.buttons["ntv.navigation.6"]
            remote.press(.down)
            XCTAssertTrue(focused(series, timeout: 5))
            remote.press(.select)
            XCTAssertTrue(app.staticTexts["ntv.catalog.series.heading"].waitForExistence(timeout: 20))
            let firsts = (0..<3).map {
                app.buttons["ntv.poster.series.fixture.catalog.fixture-row-\($0).0"]
            }
            XCTAssertTrue(focused(firsts[0], timeout: 8))
            for _ in 0..<9 { remote.press(.right) }
            XCTAssertTrue(focused(app.buttons["ntv.poster.series.fixture.catalog.fixture-row-0.9"], timeout: 5))
            remote.press(.down)
            XCTAssertTrue(focused(firsts[1], timeout: 8), "Down must enter the immediate neighbouring shelf, at its first poster.")
            for _ in 0..<9 { remote.press(.right) }
            XCTAssertTrue(focused(app.buttons["ntv.poster.series.fixture.catalog.fixture-row-1.9"], timeout: 5))
            remote.press(.down)
            XCTAssertTrue(focused(firsts[2], timeout: 8))
            remote.press(.up)
            XCTAssertTrue(focused(firsts[1], timeout: 8), "A shelf scrolled horizontally must reset before receiving vertical focus.")
            remote.press(.up)
            XCTAssertTrue(focused(firsts[0], timeout: 8))
            remote.press(.down)
            XCTAssertTrue(focused(firsts[1], timeout: 8), "Down must not skip the middle shelf.")
            remote.press(.up)
            remote.press(.down)
            remote.press(.up)
            XCTAssertTrue(focused(firsts[0], timeout: 8))
            Thread.sleep(forTimeInterval: 0.5)
            XCTAssertTrue(firsts[0].hasFocus, "A stale row transition cannot override the last command.")
            XCTAssertTrue(app.windows.firstMatch.frame.contains(firsts[0].frame))
            capture("ntv-seanime-series-three-adjacent-shelves")
            // Check the focused edge after returning to a horizontally scrolled shelf.
            let seriesViewport = app.scrollViews.containing(.button, identifier: firsts[0].identifier).firstMatch
            XCTAssertTrue(seriesViewport.waitForExistence(timeout: 5))
            let leftEdge = seriesViewport.frame.minX
            for index in 0...1 {
                if index == 1 { remote.press(.down) }
                XCTAssertTrue(focused(firsts[index], timeout: 8))
                let posterFrame = settledFrame(firsts[index])
                capture("ntv-seanime-series-focused-left-edge-\(index)")
                let geometry = XCTAttachment(string: "viewportMinX=\(leftEdge); posterMinX=\(posterFrame.minX); posterWidth=\(posterFrame.width)")
                geometry.name = "ntv-catalog-focused-left-edge-\(index)"
                geometry.lifetime = .keepAlways
                add(geometry)
                XCTAssertGreaterThanOrEqual(posterFrame.minX, leftEdge + 8,
                    "The focused poster must retain visible clearance inside the catalog viewport after row entry.")
            }
        }
    }

    func testSeanimeCategoriesAndMainRailHaveDistinctRemotePaths() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvCatalogCategoriesDemo", "-ntvRowLayoutFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        let movies = app.buttons["ntv.navigation.5"]
        let remote = XCUIRemote.shared
        for _ in 0..<3 {
            if movies.hasFocus { break }
            remote.press(.menu)
            if focused(movies, timeout: 2) { break }
        }
        XCTAssertTrue(focused(movies, timeout: 5))
        remote.press(.right)
        XCTAssertTrue(focused(first, timeout: 8))
        let trigger = app.buttons["ntv.catalog.movie.openCategories"]
        for _ in 0..<3 {
            XCTAssertTrue(reachCategories(app, type: "movie"),
                "Up from the first shelf must reach Categories, through See details when it exists, in the left-menu layout.")
            remote.press(.down)
            // Owner's order (28 Nov 2026): Categories, then See details just
            // below it when a recommendation exists, then the first shelf.
            let feature = app.buttons["ntv.catalog.movie.spotlight"]
            if feature.exists {
                XCTAssertTrue(focused(feature, timeout: 8), "Down from Categories must reach See details first.")
                remote.press(.down)
            }
            XCTAssertTrue(focused(first, timeout: 8), "Down must then reach the first poster even if UIKit initially chooses See All.")
        }
        XCTAssertTrue(reachCategories(app, type: "movie"))
        remote.press(.select)
        let panel = app.descendants(matching: .any)["ntv.catalog.movie.categoryPanel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        let category = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.category.movie.")).firstMatch
        XCTAssertTrue(focused(category, timeout: 8))
        capture("ntv-seanime-categories-from-header")
        remote.press(.right)
        XCTAssertTrue(focused(first, timeout: 8))
        XCTAssertFalse(panel.exists)
        remote.press(.left)
        XCTAssertTrue(focused(movies, timeout: 8), "The left boundary belongs to the main rail, without opening a second drawer.")
        XCTAssertFalse(panel.exists)
        capture("ntv-seanime-catalog-main-rail")
    }

    func testSeanimeRailFitsAndKeepsHomeGeometryStableWhenExpanded() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let spotlight = app.buttons["ntv.home.spotlight"]
        let home = app.buttons["ntv.navigation.0"]
        XCTAssertTrue(spotlight.waitForExistence(timeout: 20))
        let screen = app.windows.firstMatch.frame
        let heading = app.staticTexts["ntv.home.heading"]
        capture("ntv-seanime-home-cover-and-summary")
        XCTAssertGreaterThan(heading.frame.minX, home.frame.maxX + 8)
        let headingBefore = heading.frame
        let feature = app.descendants(matching: .any)["ntv.seanime.home.feature"].firstMatch
        XCTAssertTrue(feature.exists)
        let canvas = app.descendants(matching: .any)["ntv.canvas"].firstMatch
        XCTAssertTrue(canvas.exists)
        let canvasBefore = canvas.frame
        let remote = XCUIRemote.shared
        for _ in 0..<4 {
            if home.hasFocus { break }
            remote.press(.menu)
            if focused(home, timeout: 2) { break }
        }
        XCTAssertTrue(focused(home, timeout: 5))
        for id in [0, 5, 6, 8, 1, 2, 4, 7, 3] {
            let item = app.buttons["ntv.navigation.\(id)"]
            if item.exists { XCTAssertTrue(screen.contains(item.frame), "Every available rail item must fit the screen.") }
        }
        XCTAssertEqual(heading.frame.minX, headingBefore.minX, accuracy: 1)
        // Accessibility reports the feature's opaque text bounds, which vary
        // with metadata and focus. The canvas measures the actual page width.
        XCTAssertEqual(canvas.frame.width, canvasBefore.width, accuracy: 1,
                       "Opening the rail must overlay content rather than squeeze its feature.")
        capture("ntv-seanime-expanded-navigation")
        remote.press(.menu)
        XCTAssertTrue(focused(spotlight, timeout: 8), "Back closes the rail into Home's existing content route.")
        XCTAssertEqual(heading.frame.minX, headingBefore.minX, accuracy: 1)
        capture("ntv-seanime-home-after-menu")
        let initialProposal = spotlight.value as? String
        XCTAssertTrue(["Proposition 1 sur 2", "Proposition 2 sur 2"].contains(initialProposal ?? ""),
                      "The offline fixture must provide two eligible spotlight proposals before testing Right/Left.")
        if initialProposal == "Proposition 2 sur 2" {
            remote.press(.left)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", "Proposition 1 sur 2"), object: spotlight)], timeout: 5), .completed)
            XCTAssertTrue(focused(spotlight, timeout: 5))
        }
        let firstProposal = "Proposition 1 sur 2"
        XCTAssertEqual(spotlight.value as? String, firstProposal)
        remote.press(.right)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value != %@", firstProposal), object: spotlight)], timeout: 8), .completed,
            "Right on the minimal hero must change the proposal without opening its detail.")
        XCTAssertTrue(focused(spotlight, timeout: 5))
        remote.press(.left)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", firstProposal), object: spotlight)], timeout: 8), .completed,
            "Left must return to the previous proposal, without opening the rail.")
        XCTAssertTrue(focused(spotlight, timeout: 5))
        remote.press(.left)
        XCTAssertTrue(focused(home, timeout: 8), "Left from the first proposal must reach the main rail instead of wrapping.")
        XCTAssertEqual(spotlight.value as? String, firstProposal)
        remote.press(.menu)
        XCTAssertTrue(focused(spotlight, timeout: 8), "Closing the rail must return to the same hero action.")
        let firstPoster = app.buttons["ntv.home.poster.movie.fixture.row.0.item.0"]
        for _ in 0..<6 {
            if firstPoster.hasFocus { break }
            remote.press(.down)
        }
        XCTAssertTrue(focused(firstPoster, timeout: 8), "Manual hero navigation must retain the native Down path to the first row.")
    }

    func testRecentSearchesLeaveSpaceForPostersAndClearBackToTheField() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvTopMenuDemo", "-searchDemo",
            "-ntvSearchLayoutFixture", "-ntvRecentSearchesFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let field = app.buttons["ntv.search.field"]
        let clear = app.buttons["ntv.search.recent.clear"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        let posters = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.search.poster.")).allElementsBoundByIndex
        XCTAssertGreaterThanOrEqual(posters.count, 6)
        let screen = app.windows.firstMatch.frame
        let top = posters.map(\.frame.minY).min() ?? screen.maxY
        XCTAssertGreaterThan(top, clear.frame.maxY, "History and posters must be separate rows.")
        XCTAssertLessThan(top, screen.minY + screen.height * 0.6,
                          "A horizontal history scroller must not consume the result grid's height.")
        capture("ntv-search-recent-with-posters")
        let remote = XCUIRemote.shared
        for _ in 0..<4 {
            if field.hasFocus { break }
            remote.press(.down)
            if focused(field, timeout: 2) { break }
        }
        XCTAssertTrue(focused(field, timeout: 5))
        remote.press(.down)
        XCTAssertTrue(focused(app.buttons["ntv.search.recent.query.Dune"], timeout: 5),
                      "Down from the field lands on the latest search (owner's TV, 3 Dec 2026).")
        for _ in 0..<3 {
            if clear.hasFocus { break }
            remote.press(.right)
            _ = focused(clear, timeout: 2)
        }
        XCTAssertTrue(clear.hasFocus, "The clear action must be reachable without opening the keyboard.")
        remote.press(.select)
        XCTAssertTrue(focused(field, timeout: 5), "Removing the focused history must return to Search.")
        XCTAssertFalse(clear.exists)
        XCTAssertFalse(app.textFields["ntv.search.editor"].exists)
        capture("ntv-search-history-cleared-focus-restored")
    }

    /// Owner's report (29 Nov 2026): recent searches could not be selected.
    func testRecentSearchesAreReachableAndRunAgain() {
        continueAfterFailure = false
        for topMenu in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["-homeDemo", "-searchDemo", "-ntvSearchLayoutFixture", "-ntvRecentSearchesFixture"]
                + (topMenu ? ["-ntvTopMenuDemo"] : [])
            app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
            app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
            app.launch()
            let field = app.buttons["ntv.search.field"]
            let clear = app.buttons["ntv.search.recent.clear"]
            let dune = app.buttons["ntv.search.recent.query.Dune"]
            let silo = app.buttons["ntv.search.recent.query.Silo"]
            XCTAssertTrue(field.waitForExistence(timeout: 20))
            XCTAssertTrue(dune.waitForExistence(timeout: 10))
            let recents = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true",
                                                           "ntv.search.recent.query."))
            let remote = XCUIRemote.shared
            for _ in 0..<6 {
                if field.hasFocus { break }
                remote.press(topMenu ? .down : .right)
                if focused(field, timeout: 2) { break }
            }
            XCTAssertTrue(focused(field, timeout: 5), "topMenu=\(topMenu)")
            // Field, then the latest search, before any poster.
            remote.press(.down)
            XCTAssertTrue(recents.firstMatch.waitForExistence(timeout: 5),
                          "Down must not skip the recent searches for the posters (topMenu=\(topMenu)).")
            XCTAssertTrue(focused(dune, timeout: 5), "One Down reaches the latest search (topMenu=\(topMenu)).")
            XCTAssertFalse(clear.hasFocus)
            capture("ntv-search-recent-query-focused")
            remote.press(.right)
            XCTAssertTrue(focused(silo, timeout: 5), "Each recent search is its own focus stop.")
            remote.press(.select)
            let value = NSPredicate(format: "value == %@", "Silo")
            expectation(for: value, evaluatedWith: field)
            waitForExpectations(timeout: 8)
            XCTAssertFalse(app.textFields["ntv.search.editor"].exists, "Running a recent search never opens the keyboard.")
            app.terminate()
        }
    }

    func testAdvancedSubtitleOptionsStayNearTransportAndRestoreFocus() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvPlayerDemo"]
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
        XCTAssertTrue(opened, "The native fixture must expose its transport before pausing.")
        // Pause the fresh autoplay fixture before the slower accessibility queries.
        // Otherwise its five-second idle timer can remove Play between snapshots.
        remote.press(.playPause)
        XCTAssertTrue(focused(play, timeout: 8))
        XCTAssertEqual(play.label, "Lecture")
        remote.press(.down)
        XCTAssertTrue(focused(app.buttons["ntv.player.restart"], timeout: 5), "Down from Lecture lands on the first pill.")
        remote.press(.right)
        XCTAssertTrue(focused(app.buttons["ntv.player.info"], timeout: 5))
        for _ in 0..<3 { remote.press(.right) }
        let subtitles = app.buttons["ntv.player.subtitles"]
        XCTAssertTrue(focused(subtitles, timeout: 5))
        remote.press(.select)
        let settings = app.buttons["ntv.player.tracks.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        let trackPicker = app.descendants(matching: .any)["ntv.player.trackPicker"].firstMatch
        let playerScreen = app.windows.firstMatch.frame
        XCTAssertTrue(playerScreen.contains(trackPicker.frame))
        XCTAssertLessThan(trackPicker.frame.width, playerScreen.width / 3,
                          "Track selection must stay compact beside the transport.")
        XCTAssertLessThan(trackPicker.frame.height, playerScreen.height / 2)
        for _ in 0..<8 {
            if settings.hasFocus { break }
            remote.press(.down)
        }
        XCTAssertTrue(focused(settings, timeout: 5))
        remote.press(.select)
        let tab = app.buttons["ntv.player.settings.tab.3"]
        XCTAssertTrue(focused(tab, timeout: 8))
        let card = app.descendants(matching: .any)["ntv.player.settings.card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        let screen = app.windows.firstMatch.frame
        XCTAssertTrue(screen.contains(card.frame))
        XCTAssertLessThanOrEqual(card.frame.height, 380, "Advanced options must scroll inside a bounded card.")
        XCTAssertGreaterThan(card.frame.midY, screen.midY, "Advanced subtitle settings must be anchored in the lower half.")
        capture("ntv-player-subtitle-advanced-settings-bottom")
        remote.press(.down)
        let font = app.buttons["ntv.player.settings.row.sub.font"]
        if !font.hasFocus { remote.press(.right) }
        if !font.hasFocus { remote.press(.down) }
        XCTAssertTrue(focused(font, timeout: 5), "Font must be reachable from the subtitle track and option columns.")
        remote.press(.select)
        let picker = app.descendants(matching: .any)["ntv.player.picker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let gap = screen.maxY - picker.frame.maxY
        capture("ntv-player-subtitle-font-picker-bottom")
        XCTAssertTrue(screen.contains(picker.frame))
        XCTAssertLessThan(picker.frame.width, screen.width / 3)
        XCTAssertLessThan(picker.frame.height, screen.height / 2)
        XCTAssertGreaterThanOrEqual(gap, 96, "A nested option must inherit the transport anchor, not open as a full-screen picker.")
        XCTAssertLessThanOrEqual(gap, 180)
        remote.press(.menu)
        XCTAssertTrue(focused(font, timeout: 8), "Back from a nested choice must restore its settings row.")
    }

    func testSearchFocusKeepsGlassAndOpensNativeInputOnSelection() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvTopMenuDemo", "-searchDemo", "-ntvSearchLayoutFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let field = app.buttons["ntv.search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        let posters = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.search.poster.")).allElementsBoundByIndex
        XCTAssertFalse(posters.isEmpty)
        let screen = app.windows.firstMatch.frame
        let top = posters.map(\.frame.minY).min() ?? 0
        let firstRow = posters.filter { abs($0.frame.minY - top) < 30 }
        XCTAssertLessThanOrEqual(firstRow.map(\.frame.minX).min() ?? screen.maxX, screen.minX + 60)
        XCTAssertGreaterThanOrEqual(firstRow.map(\.frame.maxX).max() ?? 0, screen.maxX - 60,
                                    "Search must use both sides of the available viewport.")
        let remote = XCUIRemote.shared
        for _ in 0..<4 {
            if field.hasFocus { break }
            remote.press(.down)
            if focused(field, timeout: 2) { break }
        }
        XCTAssertTrue(focused(field, timeout: 8))
        XCTAssertFalse(app.textFields["ntv.search.editor"].exists, "Focusing Search alone must not mount the native editing surface.")
        capture("ntv-search-glass-focused")
        remote.press(.select)
        let editor = app.textFields["ntv.search.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "Selection must retain the native keyboard and dictation entry.")
        capture("ntv-search-native-input")
        for _ in 0..<3 {
            if !editor.exists { break }
            remote.press(.menu)
            Thread.sleep(forTimeInterval: 0.4)
        }
        XCTAssertTrue(focused(field, timeout: 8), "Dismissal must restore the glass field, not strand focus in the keyboard.")
    }

    func testPlayerQuickSkipStaysDiscreetAndVisibleControlsDwell() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvPlayerDemo"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let play = app.buttons["ntv.player.play"]
        // Stabilize startup snapshots paused, then exercise the live skip and dwell.
        remote.press(.playPause)
        for _ in 0..<10 {
            if play.waitForExistence(timeout: 2) { break }
            remote.press(.up)
        }
        XCTAssertTrue(play.exists)
        XCTAssertTrue(focused(play, timeout: 8))
        XCTAssertEqual(play.label, "Lecture")
        remote.press(.playPause)
        remote.press(.right)
        Thread.sleep(forTimeInterval: 1.2)
        // Read presence and playback atomically; a second live query can outlast the idle dwell.
        let runningControl = try play.snapshot()
        XCTAssertEqual(runningControl.identifier, "ntv.player.play", "Already-open controls must survive the seek commit and remain visible for their dwell.")
        XCTAssertEqual(runningControl.label, "Pause", "The quick skip and its dwell must run during playback.")
        // Screenshot capture can exceed the idle dwell; freeze only this evidence step.
        remote.press(.playPause)
        XCTAssertEqual(play.label, "Lecture")
        capture("ntv-player-quick-skip-visible-controls")
        // Once playback has started the bar stays built and hidden means
        // disabled, not gone: XCUITest still lists it (CI run 48650538319).
        // The whole bar, as its play row is also disabled mid-scrub.
        let transport = app.descendants(matching: .any)["ntv.player.transport"].firstMatch
        let barShown = { transport.exists && transport.isEnabled }
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 0.4)
        // The tree is read only on failure.
        XCTAssertFalse(barShown(), "Menu must hide the bar. Tree:\n\(app.debugDescription)")
        remote.press(.playPause)
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertFalse(barShown(), "A skip over bare video must not flash a timeline that disappears at commit.")
        Thread.sleep(forTimeInterval: 0.7)
        XCTAssertFalse(barShown(), "A skip over bare video must not raise the bar. Tree:\n\(app.debugDescription)")
        capture("ntv-player-discreet-quick-skip")
        remote.press(.up)
        let raised = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND isEnabled == true"),
                                               object: transport)
        XCTAssertEqual(XCTWaiter.wait(for: [raised], timeout: 8), .completed,
                       "Explicit Up must still open all transport controls after the skip.")
        remote.press(.playPause)
        XCTAssertEqual(play.label, "Lecture", "The bare-video skip must also preserve playback.")
    }

    /// Cards shown at the end of a title were never captured (audit, 29 Nov 2026).
    func testPlayerEndCardsFocusTheirMainAction() {
        for (kind, identifier) in [("upNext", "ntv.player.upNext.play"),
                                   ("stillWatching", "ntv.player.stillWatching.continue"),
                                   ("postPlay", "ntv.player.postPlay.close"),
                                   ("error", "ntv.player.error.retry")] {
            let app = XCUIApplication()
            app.launchArguments = ["-ntvPlayerDemo", "-ntvEndCard-" + kind]
            app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
            app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
            app.launch()
            let action = app.buttons[identifier]
            XCTAssertTrue(action.waitForExistence(timeout: 25), kind)
            XCTAssertTrue(focused(action, timeout: 8), "The \(kind) card must never leave the remote without focus.")
            XCTAssertTrue(app.windows.firstMatch.frame.contains(action.frame), kind)
            if kind == "stillWatching" {
                XCTAssertEqual(app.staticTexts["ntv.player.stillWatching.next"].label, "À suivre : S1:E4 · Le dernier train",
                               "The anti-spoiler hides summaries only: the next episode keeps its name.")
            }
            capture("ntv-player-end-card-" + kind)
            app.terminate()
        }
    }

    /// The end of a film offers its rating beside Close, which keeps focus.
    func testThePostPlayCardRatesTheFilmWithoutTakingCloseAway() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvPlayerDemo", "-ntvEndCard-postPlay"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let close = app.buttons["ntv.player.postPlay.close"]
        let rate = app.buttons["ntv.player.postPlay.rate"]
        XCTAssertTrue(close.waitForExistence(timeout: 25))
        XCTAssertTrue(focused(close, timeout: 8), "Close stays the default action.")
        XCTAssertTrue(rate.exists)
        for _ in 0..<3 where !rate.hasFocus { remote.press(.left) }
        XCTAssertTrue(focused(rate, timeout: 5))
        capture("ntv-player-postplay-rate")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Noter"].waitForExistence(timeout: 5), "OK opens the 1–10 picker.")
        let note = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        if note.label != "10" { remote.press(.right) }
        let chosen = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.label
        XCTAssertNotNil(Int(chosen), "Focus sits on a note: \(chosen)")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Noter"].waitForNonExistence(timeout: 5))
        let status = app.staticTexts["ntv.player.postPlay.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(status.label.contains("\(chosen)/10"), "The card says the new note: \(status.label)")
        XCTAssertTrue(focused(close, timeout: 5), "After rating, Close has focus again.")
        capture("ntv-player-postplay-rated")
    }

    /// The Library's Journal lists what was finished, day by day; OK rates.
    /// The anti-spoiler switch sits under the episode blur and starts on.
    func testTheAntiSpoilerSwitchIsOnByDefaultInLayout() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture", "-paneLayout"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["ntv.home.spotlight"].waitForExistence(timeout: 20))
        openMainDestination("3", in: app, enterContent: false)
        let category = app.buttons["ntv.settings.category.layout"]
        focusVertically(category, in: app)
        XCUIRemote.shared.press(.select)
        XCUIRemote.shared.press(.right)
        // The pane is lazy: the toggle is only built once scrolled near it.
        let toggle = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND hasFocus == true", "ntv.settings.hideEpisodeText")).firstMatch
        for _ in 0..<60 where !toggle.exists {
            XCUIRemote.shared.press(.down)
            Thread.sleep(forTimeInterval: 0.4)
        }
        XCTAssertTrue(toggle.exists, "The layout pane reaches the anti-spoiler switch.")
        XCTAssertEqual(toggle.value as? String, "Activé")
        capture("ntv-settings-hide-episode-text")
    }

    /// No TMDB key in CI, so « À découvrir aussi » must come from Home's
    /// catalogs: same kind, shared genres, never the open title itself.
    func testTheDetailPageSuggestsSimilarTitlesWithoutTMDB() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvRowLayoutFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["ntv.home.heading"].waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        let firstShelfFocus = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true",
            "ntv.home.poster.movie.fixture.row.0.item.")).firstMatch
        for _ in 0..<6 {
            if firstShelfFocus.exists { break }
            remote.press(.down)
        }
        XCTAssertTrue(firstShelfFocus.waitForExistence(timeout: 8))
        let firstPoster = app.buttons["ntv.home.poster.movie.fixture.row.0.item.0"]
        for _ in 0..<24 {
            if firstPoster.hasFocus { break }
            remote.press(.left)
        }
        XCTAssertTrue(focused(firstPoster, timeout: 8))
        remote.press(.right)
        XCTAssertTrue(focused(app.buttons["ntv.home.poster.movie.fixture.row.0.item.1"], timeout: 8))
        remote.press(.select)
        XCTAssertTrue(focused(app.buttons["ntv.detail.play"], timeout: 8))

        let header = app.descendants(matching: .any)["ntv.detail.similar"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 15), "Without TMDB the row must come from Home's catalogs.")
        // Item 2 is the first other fixture title sharing the genres; item 0
        // has none and item 1 is the open title.
        let firstPick = app.buttons["ntv.detail.similar.fixture.row.0.item.2"]
        XCTAssertTrue(firstPick.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["ntv.detail.similar.fixture.row.0.item.1"].exists, "The open title is not its own suggestion.")
        XCTAssertFalse(app.buttons["ntv.detail.similar.fixture.row.0.item.0"].exists, "A title without genres is not suggested.")
        for _ in 0..<12 {
            if firstPick.hasFocus { break }
            remote.press(.down)
        }
        XCTAssertTrue(focused(firstPick, timeout: 8), "Down from the header must reach the suggestions.")
        capture("ntv-detail-similar-local")
        remote.press(.select)
        // The previous page stays in the stack, so match the new title by label.
        let opened = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "ntv.detail.title", "Titre court")).firstMatch
        XCTAssertTrue(opened.waitForExistence(timeout: 10), "A suggestion opens its own detail page.")
    }

    func testTheJournalListsFinishedTitlesByDay() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-libraryDemo", "-ntvSeanimeDemo", "-ntvLibraryFixture", "-ntvJournalFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.staticTexts["ntv.library.heading"].waitForExistence(timeout: 20))
        let chip = app.buttons["ntv.library.filter.Journal"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        let anyChip = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.library.filter.")).firstMatch
        for _ in 0..<4 {
            if anyChip.exists { break }
            remote.press(app.buttons["ntv.navigation.2"].hasFocus ? .right : .up)
            if anyChip.waitForExistence(timeout: 2) { break }
        }
        for _ in 0..<6 where !chip.hasFocus { remote.press(.right) }
        XCTAssertTrue(focused(chip, timeout: 5))
        remote.press(.select)
        let days = app.staticTexts.matching(identifier: "ntv.journal.day")
        XCTAssertTrue(days.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(days.count, 3, "Today, yesterday and three days ago.")
        XCTAssertEqual(days.firstMatch.label, "Aujourd’hui")
        XCTAssertEqual(app.buttons.matching(identifier: "ntv.journal.entry").count, 4)
        XCTAssertTrue(app.buttons["ntv.journal.entry"].firstMatch.label.contains("Les Lumières du port"))
        XCTAssertFalse(app.buttons["ntv.library.pick"].exists, "The diary has no « Choisis pour moi ».")
        remote.press(.down)
        let row = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND hasFocus == true", "ntv.journal.entry")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Down from the chips lands on the first line.")
        remote.press(.down)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Les Rails"), "An episode line names its show: \(row.label)")
        capture("ntv-library-journal")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Noter"].waitForExistence(timeout: 5), "OK on a line opens the rating.")
        capture("ntv-library-journal-rate")
        remote.press(.menu)
        XCTAssertTrue(app.staticTexts["Noter"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Back returns to the same line.")
    }

    func testSkipIntroIsReachableFromTheTransportAndReturnsFocus() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvPlayerDemo", "-ntvIntroFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let play = app.buttons["ntv.player.play"]
        let timeline = app.buttons["ntv.player.timeline"]
        let skip = app.buttons["ntv.player.skipIntro"]
        // Paused, so the idle timer and the end of the intro cannot interfere.
        remote.press(.playPause)
        for _ in 0..<10 {
            if play.waitForExistence(timeout: 2) { break }
            remote.press(.up)
        }
        XCTAssertTrue(focused(play, timeout: 8), "Opening the transport during an intro must focus Play, not the pill.")
        XCTAssertTrue(skip.exists)
        // The pill must not capture moves that belong to the transport.
        remote.press(.down)
        XCTAssertTrue(focused(app.buttons["ntv.player.restart"], timeout: 5))
        remote.press(.up)
        XCTAssertTrue(focused(play, timeout: 5))
        remote.press(.up)
        XCTAssertTrue(focused(timeline, timeout: 5))
        remote.press(.up)
        XCTAssertTrue(focused(skip, timeout: 5), "Up from the timeline must reach Skip Intro.")
        capture("ntv-player-skip-intro-focused")
        remote.press(.down)
        XCTAssertTrue(focused(play, timeout: 5), "Down from Skip Intro must return to the transport.")
        remote.press(.up)
        XCTAssertTrue(focused(timeline, timeout: 5))
        remote.press(.up)
        XCTAssertTrue(focused(skip, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(skip.waitForNonExistence(timeout: 8), "Skipping must remove the pill.")
        XCTAssertTrue(focused(play, timeout: 8), "Skipping must hand focus back to the transport, never to nothing.")
        let position = app.staticTexts["ntv.player.position"].firstMatch
        func shownSeconds() -> Int {
            position.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
        }
        let deadline = Date().addingTimeInterval(8)
        while shownSeconds() < 120, Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertGreaterThanOrEqual(shownSeconds(), 120, "Skipping must land past the intro.")
    }

    func testPlaybackOptionsOpenNearTransportAndKeepSubtitleTabReachable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvPlayerDemo"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let play = app.buttons["ntv.player.play"]
        for _ in 0..<10 {
            remote.press(.up)
            if play.waitForExistence(timeout: 2) { break }
        }
        // Pause before snapshotting so the five-second idle timer cannot close the controls.
        remote.press(.playPause)
        XCTAssertTrue(focused(play, timeout: 8))
        XCTAssertEqual(play.label, "Lecture")
        remote.press(.down)
        XCTAssertTrue(focused(app.buttons["ntv.player.restart"], timeout: 8))
        remote.press(.right)
        let info = app.buttons["ntv.player.info"]
        XCTAssertTrue(focused(info, timeout: 8))
        remote.press(.select)
        let first = app.buttons["ntv.player.settings.tab.0"]
        XCTAssertTrue(focused(first, timeout: 8))
        let screen = app.windows.firstMatch.frame
        XCTAssertGreaterThan(first.frame.minY, screen.minY + screen.height * 0.35,
                             "The options must open in the transport area, not at the upper edge of the film.")
        capture("ntv-player-bottom-options")
        let sleep = app.buttons["ntv.player.settings.row.info.sleep"]
        remote.press(.down)
        XCTAssertTrue(focused(sleep, timeout: 5), "Arrêt automatique must be the first option, on the tab the panel opens on.")
        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["ntv.player.picker"].firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        capture("ntv-player-sleep-timer")
        remote.press(.menu)
        XCTAssertTrue(focused(sleep, timeout: 8))
        for _ in 0..<3 {
            if first.hasFocus { break }
            remote.press(.up)
            if focused(first, timeout: 2) { break }
        }
        XCTAssertTrue(focused(first, timeout: 5))
        for _ in 0..<3 { remote.press(.right) }
        let subtitles = app.buttons["ntv.player.settings.tab.3"]
        XCTAssertTrue(focused(subtitles, timeout: 8))
        XCTAssertGreaterThan(subtitles.frame.minY, screen.minY + screen.height * 0.35)
        capture("ntv-player-bottom-subtitle-settings")
        remote.press(.menu)
        XCTAssertTrue(play.waitForExistence(timeout: 8) || !first.exists,
                      "Back must close the settings and hand focus back to the normal player.")
    }

    func testRepeatedHomeRowMovesKeepFocusVisibleAndViewportStable() {
        exerciseRepeatedHomeRows(seanime: false)
    }

    func testSeanimeRepeatedHomeRowMovesKeepFocusVisibleAndViewportStable() {
        exerciseRepeatedHomeRows(seanime: true)
    }

    private func exerciseRepeatedHomeRows(seanime: Bool) {
        continueAfterFailure = false
        executionTimeAllowance = 300
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvTopMenuDemo", "-ntvRowLayoutFixture"]
        if seanime { app.launchArguments.append("-ntvSeanimeDemo") }
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let settings = app.buttons["ntv.navigation.3"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        remote.press(.menu)
        XCTAssertTrue(focused(settings, timeout: 8))
        for _ in 0..<9 {
            if app.buttons["ntv.navigation.0"].hasFocus { break }
            remote.press(seanime ? .up : .left)
        }
        XCTAssertTrue(focused(app.buttons["ntv.navigation.0"], timeout: 5))
        remote.press(.select)
        if seanime { remote.press(.right) }
        let spotlight = app.buttons["ntv.home.spotlight"]
        XCTAssertTrue(spotlight.waitForExistence(timeout: 15))
        let feature = app.descendants(matching: .any)["ntv.seanime.home.feature"].firstMatch
        XCTAssertEqual(feature.buttons.count, 1, "The minimal feature has one detail action, without arrow or pause targets.")
        // The editorial action is offset from poster zero. Enter the first
        // shelf before aligning its first column through real remote moves.
        let firstShelfFocus = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true",
            "ntv.home.poster.movie.fixture.row.0.item.")).firstMatch
        for _ in 0..<6 {
            if firstShelfFocus.exists { break }
            remote.press(.down)
        }
        XCTAssertTrue(firstShelfFocus.exists)
        let first = app.buttons["ntv.home.poster.movie.fixture.row.0.item.0"]
        for _ in 0..<24 {
            if first.hasFocus { break }
            remote.press(.left)
        }
        XCTAssertTrue(focused(first, timeout: 8))
        let navigation = app.buttons["ntv.navigation.0"]
        for row in 1...4 {
            // The device recording starts its vertical moves from a column
            // well beyond poster zero. First-column-only checks missed this.
            for _ in 0..<9 { remote.press(.right) }
            let departing = app.buttons["ntv.home.poster.movie.fixture.row.\(row - 1).item.9"]
            XCTAssertTrue(focused(departing, timeout: 8))
            remote.press(.down)
            let destination = app.buttons["ntv.home.poster.movie.fixture.row.\(row).item.0"]
            XCTAssertTrue(focused(destination, timeout: 8))
            Thread.sleep(forTimeInterval: 0.35)
            let settled = destination.frame
            XCTAssertGreaterThan(settled.minY, seanime ? app.windows.firstMatch.frame.minY + 8 : navigation.frame.maxY + 8)
            XCTAssertLessThan(settled.maxY, app.windows.firstMatch.frame.maxY - 8)
            Thread.sleep(forTimeInterval: 0.8)
            XCTAssertTrue(destination.hasFocus, "No delayed retry may pull focus to a different row.")
            XCTAssertFalse(navigation.hasFocus, "Up/Down inside Home must never expand the side rail or jump to the hero.")
            XCTAssertEqual(destination.frame.minY, settled.minY, accuracy: 2,
                           "Settled focus must not cause a second vertical adjustment.")
            remote.press(.right)
            XCTAssertTrue(focused(app.buttons["ntv.home.poster.movie.fixture.row.\(row).item.1"], timeout: 8))
            Thread.sleep(forTimeInterval: 0.45)
            XCTAssertTrue(app.buttons["ntv.home.poster.movie.fixture.row.\(row).item.1"].hasFocus,
                          "A new remote command must cancel the first-poster landing.")
            remote.press(.left)
            XCTAssertTrue(focused(destination, timeout: 8))
            remote.press(.up)
            XCTAssertTrue(focused(app.buttons["ntv.home.poster.movie.fixture.row.\(row - 1).item.0"], timeout: 8))
            remote.press(.down)
            XCTAssertTrue(focused(destination, timeout: 8))
        }
        capture(seanime ? "ntv-seanime-home-repeated-row-navigation" : "ntv-home-repeated-row-navigation")
    }

    func testSystemPrimaryIconRefreshIsPerformedOnceForLegacyInstalls() {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let system = XCUIApplication(bundleIdentifier: "com.apple.PineBoard")
        defer { app.terminate() }
        let baseArguments = ["-homeDemo", "-ntvTopMenuDemo", "-ntvIconRegistrationProbe"]
        let probe = app.descendants(matching: .any)["ntv.systemIcon.registration"].firstMatch
        func waitForPrimary(notificationsBeforeSnapshot: Int? = nil) -> String {
            // Expected system dialogs must be handled before querying the covered app.
            for _ in 0..<(notificationsBeforeSnapshot ?? 2) {
                let confirmation = system.buttons["OK"]
                guard confirmation.waitForExistence(timeout: notificationsBeforeSnapshot == nil ? 2 : 15) else {
                    if notificationsBeforeSnapshot != nil {
                        capture("ntv-icon-confirmation-missing")
                        XCTFail("Each icon request must present its genuine system confirmation.")
                        return "missing-confirmation"
                    }
                    break
                }
                XCTAssertTrue(system.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "icon for")).firstMatch.exists)
                remote.press(.select)
                // The next identical dialog can arrive only after dismissal finishes.
                Thread.sleep(forTimeInterval: 2)
            }
            guard probe.waitForExistence(timeout: 15) else { return "missing" }
            let deadline = Date().addingTimeInterval(35)
            while Date() < deadline {
                let value = probe.value as? String ?? ""
                if value.hasPrefix("applied#primary#") || value.hasPrefix("failed#") ||
                    value.hasPrefix("unavailable#") || value.hasPrefix("mismatch#") { return value }
                Thread.sleep(forTimeInterval: 0.2)
            }
            return probe.value as? String ?? "timed-out"
        }
        // Establish a real primary state without assuming test ordering.
        app.launchArguments = baseArguments
        app.launch()
        XCTAssertTrue(waitForPrimary().hasPrefix("applied#primary#"))
        app.terminate()
        app.launchArguments = baseArguments + ["-ntvPrimaryIconRefreshFixture"]
        app.launch()
        XCTAssertEqual(waitForPrimary(notificationsBeforeSnapshot: 2), "applied#primary#2",
                       "A legacy install already reporting primary must actually select the alternate and restore the primary.")
        remote.press(.home)
        remote.press(.home)
        Thread.sleep(forTimeInterval: 1)
        let switcher = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        switcher.name = "ntv-system-primary-refresh-app-switcher"
        switcher.lifetime = .keepAlways
        add(switcher)
        remote.press(.menu)
        app.terminate()
        app.launchArguments = baseArguments
        app.launch()
        XCTAssertEqual(waitForPrimary(notificationsBeforeSnapshot: 0), "applied#primary#0",
                       "A completed refresh must not repeat notifications at the next launch.")
    }

    func testSystemIconRegistrationAndActualSwitcherCapture() {
        continueAfterFailure = false
        executionTimeAllowance = 180
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvTopMenuDemo", "-ntvIconRegistrationProbe", "-ntvLegacyIconFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        let remote = XCUIRemote.shared
        let iconNotificationMonitor = addUIInterruptionMonitor(withDescription: "Acknowledge the genuine icon-change notification") { alert in
            let iconMessage = alert.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "icon for")).firstMatch
            guard iconMessage.exists, alert.buttons["OK"].exists else { return false }
            remote.press(.select)
            return true
        }
        defer { removeUIInterruptionMonitor(iconNotificationMonitor) }
        app.launch()
        defer { app.terminate() }
        // The genuine icon confirmation prevents snapshots of app elements.
        // UIKit presents it after launch has already returned (observed at
        // 3.94s after a 3.62s launch). Let its presentation settle before the
        // remote click; querying the app while it is covered can time out.
        Thread.sleep(forTimeInterval: 1)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "ntv-system-icon-registration"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        remote.press(.select)
        let probe = app.descendants(matching: .any)["ntv.systemIcon.registration"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 15))
        let deadline = Date().addingTimeInterval(25)
        var confirmations = 0
        while Date() < deadline {
            let value = probe.value as? String ?? ""
            if value.hasPrefix("applied#NTVSystemIcon#") { break }
            if value.hasPrefix("failed#") || value.hasPrefix("unavailable#") || value.hasPrefix("mismatch#") { break }
            if value.hasPrefix("applying#"), confirmations < 3 {
                // The genuine Apple icon request can present a system dialog.
                // This remote journey can acknowledge it; a unit test cannot.
                Thread.sleep(forTimeInterval: 1)
                remote.press(.select)
                confirmations += 1
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertTrue((probe.value as? String ?? "").hasPrefix("applied#NTVSystemIcon#"),
                      "The seed must observe the actual selected alternate, whether previously present or set by UIKit now.")
        // A fresh install alone hid the physical switcher regression. Start
        // with the previous selected alternate, then relaunch with migration.
        app.terminate()
        app.launchArguments = ["-homeDemo", "-ntvTopMenuDemo", "-ntvIconRegistrationProbe"]
        app.launch()
        Thread.sleep(forTimeInterval: 1)
        let primary = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        primary.name = "ntv-system-primary-icon-migration"
        primary.lifetime = .keepAlways
        add(primary)
        remote.press(.select)
        XCTAssertTrue(probe.waitForExistence(timeout: 15))
        let primaryDeadline = Date().addingTimeInterval(25)
        var primaryConfirmations = 0
        while Date() < primaryDeadline {
            let value = probe.value as? String ?? ""
            if value == "applied#primary#1" { break }
            if value.hasPrefix("failed#") || value.hasPrefix("unavailable#") || value.hasPrefix("mismatch#") { break }
            if value.hasPrefix("applying#"), primaryConfirmations < 3 {
                Thread.sleep(forTimeInterval: 1)
                remote.press(.select)
                primaryConfirmations += 1
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertEqual(probe.value as? String, "applied#primary#1",
                       "Restoring the verified primary n must perform one real public UIKit request after the previous alternate state.")
        remote.press(.home)
        remote.press(.home)
        Thread.sleep(forTimeInterval: 1)
        let switcher = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        switcher.name = "ntv-system-app-switcher"
        switcher.lifetime = .keepAlways
        add(switcher)
        remote.press(.menu)
    }

    func testEntirelyFilteredCatalogKeepsCategoriesAndTopMenuReachable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvTopMenuDemo", "-ntvCatalogCategoriesDemo", "-ntvUpcomingCatalogFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let movies = app.buttons["ntv.navigation.5"]
        let recovery = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.catalog.filteredEmpty.")).firstMatch
        XCTAssertTrue(recovery.waitForExistence(timeout: 60))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).count, 0)
        let remote = XCUIRemote.shared
        for _ in 0..<3 {
            if movies.hasFocus { break }
            remote.press(.menu)
            if focused(movies, timeout: 2) { break }
        }
        XCTAssertTrue(focused(movies, timeout: 8))
        remote.press(.down)
        let focusedRecovery = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.catalog.filteredEmpty.")).firstMatch
        XCTAssertTrue(focusedRecovery.waitForExistence(timeout: 8), "All-hidden filters must not leave focus trapped in the top menu.")
        // A hashed catalog identity can exceed XCTest's 128-character
        // string-subscript limit. Explicit predicates accept the full ID.
        let selectedRecovery = app.buttons.matching(NSPredicate(format: "identifier == %@", focusedRecovery.identifier)).firstMatch
        capture("ntv-catalog-all-filtered-empty")
        remote.press(.select)
        let panel = app.descendants(matching: .any)["ntv.catalog.movie.categoryPanel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        remote.press(.right)
        XCTAssertTrue(focused(selectedRecovery, timeout: 8), "A filtered category must retain its recovery control after closing the drawer.")
        XCTAssertFalse(panel.exists)
        remote.press(.menu)
        XCTAssertTrue(focused(movies, timeout: 8))
    }

    func testHomeDoesNotUseOtherAddonsWithoutXperience() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        XCTAssertTrue(app.staticTexts["ntv.home.heading"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.descendants(matching: .any)["ntv.home.empty"].firstMatch.waitForExistence(timeout: 20))
        // Continue Watching may legitimately seed a spotlight after another
        // journey. Catalog exclusion concerns addon rows, not local progress.
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.home.poster.")).count, 0)
        capture("ntv-home-without-xperience")
        app.terminate()
    }

    func testChristmasDecorAndSnowStayOutOfNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        // 1. Snow: a screen capture only. The snowfall animates continuously,
        //    so this phase takes no accessibility snapshot (XCTest waits for
        //    an idle app before evaluating a query).
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture", "-ntvChristmasDemo", "-ntvSnowDemo"]
        app.launch()
        Thread.sleep(forTimeInterval: 8)
        capture("ntv-christmas-home-snow")
        app.terminate()
        // 2. Navigation with the static December decor.
        app.launchArguments = ["-homeDemo", "-ntvSeanimeDemo", "-ntvRowLayoutFixture", "-ntvChristmasDemo"]
        app.launch()
        defer { app.terminate() }
        let spotlight = app.buttons["ntv.home.spotlight"]
        XCTAssertTrue(spotlight.waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        let home = app.buttons["ntv.navigation.0"]
        for _ in 0..<4 {
            if home.hasFocus { break }
            remote.press(.menu)
            if focused(home, timeout: 2) { break }
        }
        XCTAssertTrue(focused(home, timeout: 5), "The rail must stay reachable with the December decor.")
        remote.press(.right)
        let content = app.buttons.matching(NSPredicate(format: "hasFocus == true AND NOT (identifier BEGINSWITH %@)",
                                                       "ntv.navigation.")).firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 8), "Ornaments must never take focus from the content.")
        Thread.sleep(forTimeInterval: 0.5)
        capture("ntv-christmas-home-content")
        // 3. Preview captures of the decor on other screens (no layout
        //    assertions): Films and its band, the category drawer, Settings.
        //    Same launch as the catalog tests, which open on Films.
        app.terminate()
        app.launchArguments = ["-homeDemo", "-ntvCatalogCategoriesDemo", "-ntvRowLayoutFixture", "-ntvSeanimeDemo",
                               "-ntvCatalogThreeRowsFixture", "-ntvChristmasDemo"]
        app.launch()
        let firstMovie = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).firstMatch
        XCTAssertTrue(firstMovie.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 1.5)
        capture("ntv-christmas-films")
        openMainDestination("5", in: app)
        let categories = app.buttons["ntv.catalog.movie.openCategories"]
        for _ in 0..<4 {
            if categories.hasFocus { break }
            remote.press(.up)
            _ = focused(categories, timeout: 2)
        }
        if categories.hasFocus {
            remote.press(.select)
            Thread.sleep(forTimeInterval: 1.5)
            capture("ntv-christmas-categories")
            remote.press(.menu)
        }
        openMainDestination("3", in: app, enterContent: false)
        Thread.sleep(forTimeInterval: 1.5)
        capture("ntv-christmas-settings")
    }

    func testCatalogCategoryPanelReturnsToItsPosterRow() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvTopMenuDemo", "-ntvCatalogCategoriesDemo", "-ntvHalloweenDemo"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        let panel = app.descendants(matching: .any)["ntv.catalog.movie.categoryPanel"].firstMatch
        let firstMovie = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).firstMatch
        XCTAssertTrue(firstMovie.waitForExistence(timeout: 60))
        XCTAssertFalse(panel.exists, "The side menu must stay hidden while browsing.")
        let remote = XCUIRemote.shared
        // Enter the gallery, then open the drawer only at its left edge.
        let topMovies = app.buttons["ntv.navigation.5"]
        for _ in 0..<3 {
            if topMovies.hasFocus { break }
            remote.press(.menu)
            if focused(topMovies, timeout: 2) { break }
        }
        XCTAssertTrue(focused(topMovies, timeout: 8))
        remote.press(.down)
        XCTAssertTrue(focused(firstMovie, timeout: 8), "Down from the top menu must reach the first poster.")
        XCTAssertFalse(panel.exists, "Down must not open the category drawer.")
        let openingPosterFrame = settledFrame(firstMovie)
        let canvas = app.descendants(matching: .any)["ntv.canvas"].firstMatch
        let openingCanvasFrame = canvas.frame
        remote.press(.right)
        remote.press(.left)
        XCTAssertTrue(focused(firstMovie, timeout: 8))
        XCTAssertFalse(panel.exists, "Returning to the first poster does not open the menu until another Left.")
        remote.press(.left)
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.category.movie.")).firstMatch
        XCTAssertTrue(focused(first, timeout: 8))
        let categoryIDs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.category.movie.")).allElementsBoundByIndex.map(\.identifier)
        XCTAssertGreaterThanOrEqual(categoryIDs.count, 2, "The row-change regression needs two distinct catalogs.")
        let firstCategoryID = first.identifier
        capture("ntv-catalog-categories")
        XCTAssertEqual(canvas.frame, openingCanvasFrame, "Opening the drawer must not resize the artwork.")
        remote.press(.select)
        let poster = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.poster.movie.")).firstMatch
        XCTAssertTrue(poster.waitForExistence(timeout: 60), "Selecting a category must land on a loaded poster row.")
        XCTAssertFalse(panel.exists, "Selecting a category must close its drawer.")
        XCTAssertEqual(canvas.frame, openingCanvasFrame)
        XCTAssertEqual(settledFrame(firstMovie).minX, openingPosterFrame.minX, accuracy: 2, "Closing the drawer must restore the same poster position.")
        capture("ntv-catalog-category-selected")
        let prefix = "ntv.category.movie."
        let firstRow = app.descendants(matching: .any)["ntv.catalog.shelf." + String(firstCategoryID.dropFirst(prefix.count))].firstMatch
        let firstPoster = firstRow.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).firstMatch
        XCTAssertTrue(focused(firstPoster, timeout: 8))
        // Start away from the first column, exactly as the physical report.
        for _ in 0..<10 { remote.press(.right) }
        XCTAssertFalse(firstPoster.exists && firstPoster.hasFocus)
        XCTAssertFalse(panel.exists, "A long horizontal browse must not open the side menu.")
        remote.press(.down)
        let nextRow = app.descendants(matching: .any)["ntv.catalog.shelf." + String(categoryIDs[1].dropFirst(prefix.count))].firstMatch
        let nextFirst = nextRow.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).firstMatch
        XCTAssertTrue(focused(nextFirst, timeout: 15), "Down from a later column must select the FIRST poster of the next row.")
        capture("ntv-catalog-down-first-poster")
        remote.press(.up)
        remote.press(.down)
        remote.press(.up)
        XCTAssertTrue(focused(firstPoster, timeout: 8))
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(firstPoster.hasFocus, "A stale row-transfer retry must not pull focus back after fast Up/Down/Up moves.")
        remote.press(.down)
        XCTAssertTrue(focused(nextFirst, timeout: 8))
        remote.press(.up)
        XCTAssertTrue(focused(firstPoster, timeout: 8), "Up must return to the first poster, without a far-end landing.")
        remote.press(.left)
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        XCTAssertTrue(focused(first, timeout: 8), "Left from the first poster must reach its visible category.")
        remote.press(.up)
        let header = app.buttons["ntv.catalog.movie.categories"]
        XCTAssertTrue(focused(header, timeout: 8), "The Categories button must be reachable with the remote.")
        capture("ntv-catalog-categories-header-focused")
        remote.press(.select)
        XCTAssertTrue(focused(first, timeout: 8))
        remote.press(.right)
        XCTAssertTrue(focused(firstPoster, timeout: 8), "Right from categories must land on a poster, without bouncing back to the top bar.")
        XCTAssertFalse(panel.exists)
        remote.press(.left)
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        XCTAssertTrue(focused(first, timeout: 8))
        remote.press(.menu)
        XCTAssertTrue(focused(firstPoster, timeout: 8), "Back must close the drawer and return to its row.")
        XCTAssertFalse(panel.exists)
        remote.press(.menu)
        let movies = app.buttons["ntv.navigation.5"]
        XCTAssertTrue(focused(movies, timeout: 8), "Back from categories must still reach the top menu.")
        let moviesFrame = movies.frame
        let series = app.buttons["ntv.navigation.6"]
        let seriesCenter = series.frame.midX
        remote.press(.right)
        XCTAssertTrue(focused(series, timeout: 8))
        // tvOS reports only a label's opaque content when it has no focus
        // fill. Compare stable centres and the two FOCUSED hit areas instead.
        XCTAssertEqual(movies.frame.midX, moviesFrame.midX, accuracy: 2, "Leaving a tab must not move its label.")
        XCTAssertEqual(series.frame.midX, seriesCenter, accuracy: 2, "Entering a tab must not move its label.")
        // Owner's request (audit D4, 5 Dec 2026): each tab as wide as its word,
        // one constant gap. Equal widths were what spread the short words apart.
        let gap = series.frame.minX - moviesFrame.maxX
        XCTAssertGreaterThanOrEqual(gap, 0, "Adjacent focused tabs must not overlap.")
        XCTAssertLessThanOrEqual(gap, 16, "Adjacent tabs keep the bar's small constant gap, not a wide cell.")
        XCTAssertLessThan(series.frame.width, 260, "A tab is as wide as its word, not a fixed share of the bar.")
        XCTAssertEqual(series.frame.height, moviesFrame.height, accuracy: 2)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.catalog.series.heading"].waitForExistence(timeout: 20))
        let seriesPoster = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.poster.series.")).firstMatch
        for _ in 0..<4 {
            if seriesPoster.exists { break }
            remote.press(.down)
            if seriesPoster.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(seriesPoster.exists)
        let selectedSeriesID = seriesPoster.identifier
        let seriesPanel = app.descendants(matching: .any)["ntv.catalog.series.categoryPanel"].firstMatch
        XCTAssertFalse(seriesPanel.exists)
        remote.press(.left)
        XCTAssertTrue(seriesPanel.waitForExistence(timeout: 8))
        let seriesCategory = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.category.series.")).firstMatch
        XCTAssertTrue(focused(seriesCategory, timeout: 8))
        capture("ntv-series-categories-reachable")
        remote.press(.right)
        XCTAssertTrue(seriesPoster.waitForExistence(timeout: 60), "The same side menu hand-off must work on Séries.")
        XCTAssertEqual(seriesPoster.identifier, selectedSeriesID)
        XCTAssertFalse(seriesPanel.exists)
        app.terminate()
    }
    func testLiveTabSeparatesTelevisionAndTwitchWithoutATVAddon() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvTopMenuDemo", "-liveTVDemo", "-ntvTwitchDemo"]
        app.launch()
        let remote = XCUIRemote.shared
        let heading = app.staticTexts["ntv.live.hub.heading"]
        let television = app.buttons["ntv.live.section.television"]
        let twitch = app.buttons["ntv.live.section.twitch"]
        XCTAssertTrue(heading.waitForExistence(timeout: 20))
        XCTAssertTrue(focused(television, timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(twitch.frame))
        capture("ntv-live-hub-television")
        remote.press(.right)
        XCTAssertTrue(focused(twitch, timeout: 5))
        remote.press(.select)
        let connect = app.buttons["ntv.twitch.connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10), "Twitch is reachable even with no TV channels configured.")
        XCTAssertTrue(focused(connect, timeout: 5))
        XCTAssertTrue(heading.exists, "The Twitch browser remains inside the Live TV page.")
        XCTAssertFalse(app.buttons["ntv.twitch.close"].exists, "The embedded browser uses the common section navigation.")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.twitch.code"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["ntv.twitch.followed"].waitForExistence(timeout: 20))
        let followed = app.buttons["ntv.twitch.followed"]
        XCTAssertTrue(focused(followed, timeout: 5))
        let stream = app.buttons["ntv.twitch.stream.fixture-live"]
        XCTAssertTrue(stream.waitForExistence(timeout: 10))
        capture("ntv-live-hub-twitch")
        for _ in 0..<5 {
            if stream.hasFocus { break }
            remote.press(.down)
        }
        XCTAssertTrue(focused(stream, timeout: 5))
        remote.press(.select)
        // Freeze AVKit before snapshot queries, as in the standalone Twitch journey.
        Thread.sleep(forTimeInterval: 2)
        remote.press(.playPause)
        let video = app.descendants(matching: .any)["ntv.twitch.player.video"].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 20))
        // The native AVPlayer controls can consume Back to hide their HUD first.
        // Keep the same bounded return gesture as the standalone player test.
        for _ in 0..<3 {
            remote.press(.menu)
            if followed.waitForExistence(timeout: 3) { break }
        }
        XCTAssertTrue(followed.waitForExistence(timeout: 5))
        XCTAssertFalse(video.exists)
        XCTAssertTrue(heading.exists, "Back from the player preserves the embedded Twitch browser.")
        remote.press(.menu)
        XCTAssertTrue(focused(television, timeout: 5), "Back from Twitch returns to the television selector.")
        XCTAssertTrue(heading.exists)
        XCTAssertFalse(app.buttons["ntv.twitch.followed"].exists)
        remote.press(.right)
        let reopenFocused = focused(twitch, timeout: 5)
        let reopenDescription = app.debugDescription
        capture("ntv-live-hub-reentry")
        remote.press(.select)
        let reopened = followed.waitForExistence(timeout: 20)
        XCTAssertTrue(reopenFocused, "The viewer can reopen Twitch from the common section bar. Opened: \(reopened)\n" + reopenDescription)
        XCTAssertTrue(reopened, "Reopening Twitch restores its saved connection.")
        XCTAssertTrue(focused(followed, timeout: 5))
        app.terminate()
    }

    /// No launch introduction any more (owner's choice, 5 Dec 2026): nTV opens
    /// straight on its first screen, Home or the welcome cover on a fresh install.
    func testLaunchOpensOnTheFirstScreenWithoutAnIntroduction() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvLaunchTest"]
        app.launch()
        defer { app.terminate() }
        let home = app.buttons["ntv.navigation.0"], welcome = app.staticTexts["Bienvenue sur nTV"]
        let chooser = app.staticTexts["Qui regarde ?"]
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !home.exists, !welcome.exists, !chooser.exists { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertTrue(home.exists || welcome.exists || chooser.exists, "The first screen shows without waiting for a logo.")
        XCTAssertFalse(app.images["ntv.launch.logo"].exists, "No launch logo is drawn.")
        capture("ntv-launch-first-screen")
    }

    func testTwitchConnectionAndFollowedChannelsFromSettings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvTopMenuDemo", "-ntvTwitchDemo"]
        app.launch()
        let remote = XCUIRemote.shared
        let integration = app.buttons["ntv.settings.category.integration"]
        XCTAssertTrue(integration.waitForExistence(timeout: 20))
        for _ in 0..<8 {
            if integration.hasFocus { break }
            remote.press(.down)
        }
        XCTAssertTrue(focused(integration, timeout: 5))
        remote.press(.select)
        remote.press(.right)
        let entry = app.buttons["ntv.integration.twitch"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        // Entering a two-column pane preserves the remote's vertical position.
        // Reach the first service naturally instead of assuming Right lands there.
        for _ in 0..<7 {
            if entry.hasFocus { break }
            remote.press(.up)
        }
        XCTAssertTrue(focused(entry, timeout: 5))
        remote.press(.select)
        let connect = app.buttons["ntv.twitch.connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        XCTAssertTrue(focused(connect, timeout: 5))
        remote.press(.select)
        let code = app.staticTexts["ntv.twitch.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        XCTAssertEqual(code.label, "NTVTEST")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(code.frame))
        capture("ntv-twitch-device-code")
        let stream = app.descendants(matching: .any)["ntv.twitch.stream.fixture-live"].firstMatch
        XCTAssertTrue(stream.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["ntv.twitch.disconnect"].exists)
        capture("ntv-twitch-followed")
        XCTAssertTrue(focused(app.buttons["ntv.twitch.followed"], timeout: 5))
        for _ in 0..<5 {
            if stream.hasFocus { break }
            remote.press(.down)
        }
        XCTAssertTrue(focused(stream, timeout: 5), "A followed channel must be selectable with the remote.")
        remote.press(.select)
        // Pause AVKit before querying its continuously updating accessibility tree.
        Thread.sleep(forTimeInterval: 2)
        remote.press(.playPause)
        let video = app.descendants(matching: .any)["ntv.twitch.player.video"].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 20), "Selecting a channel opens the native player inside nTV.")
        XCTAssertFalse(app.staticTexts["ntv.twitch.player.error"].exists)
        capture("ntv-twitch-native-player")
        // AVKit exposes transport-bar custom menus as collection cells,
        // including their accessibility label and remote focus behaviour.
        let quality = app.cells["Qualité"].firstMatch
        XCTAssertTrue(quality.waitForExistence(timeout: 5),
                      "The native transport bar must expose the quality menu.\n" + app.debugDescription)
        capture("ntv-twitch-quality-control")
        remote.press(.playPause)
        for _ in 0..<3 {
            remote.press(.menu)
            if app.buttons["ntv.twitch.followed"].waitForExistence(timeout: 3) { break }
        }
        XCTAssertFalse(video.exists, "Back closes the native player and returns to the Twitch browser.")
        XCTAssertTrue(focused(stream, timeout: 5), "Closing playback must restore the selected live.")
        // The wider 16:9 card is centred below Search. Follow the spatial
        // navigation used by tvOS instead of assuming Up targets Followed.
        let search = app.buttons["ntv.twitch.search"]
        remote.press(.up)
        XCTAssertTrue(focused(search, timeout: 5), "Up from the first live reaches the nearest browser action.")
        let followed = app.buttons["ntv.twitch.followed"]
        remote.press(.left)
        XCTAssertTrue(focused(followed, timeout: 5))
        remote.press(.right)
        XCTAssertTrue(focused(search, timeout: 5))
        remote.press(.select)
        let query = app.textFields["ntv.twitch.query"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(query.frame))
        capture("ntv-twitch-search")
        remote.press(.menu)
        XCTAssertTrue(app.staticTexts["ntv.settings.heading"].waitForExistence(timeout: 5))
        app.terminate()
    }

    /// Owner's request, 5 Dec 2026: long press a profile in "Qui regarde ?" to
    /// open nTV on it next time, and again to bring the chooser back.
    func testLongPressAProfileToOpenNTVOnItAtLaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvTopMenuDemo"]
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let navigation = app.buttons["ntv.navigation.3"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 20))
        for _ in 0..<3 {
            if navigation.hasFocus { break }
            remote.press(.menu)
            if focused(navigation, timeout: 3) { break }
        }
        XCTAssertTrue(navigation.hasFocus)
        remote.press(.right)
        let chip = app.buttons["ntv.navigation.profile"]
        XCTAssertTrue(focused(chip, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Qui regarde ?"].waitForExistence(timeout: 10))
        let tile = app.buttons["ntv.profiles.gate.1"]
        XCTAssertTrue(focused(tile, timeout: 5))
        let hint = app.staticTexts["ntv.profiles.startup.hint"]
        XCTAssertTrue(hint.exists, "The gate says how to choose the launch profile.")
        let badge = app.descendants(matching: .any)["ntv.profiles.startup.badge"]
        XCTAssertFalse(badge.exists)

        // tvOS exposes a context-menu item as an "Other" inside the menu's
        // Cell, and it is the Cell that takes focus (run 47523831784).
        func menuItem(_ id: String) -> (item: XCUIElement, cell: XCUIElement) {
            (app.descendants(matching: .any)[id],
             app.cells.containing(.any, identifier: id).firstMatch)
        }
        remote.press(.select, forDuration: 1.6)
        let setStartup = menuItem("ntv.profiles.startup.set")
        XCTAssertTrue(setStartup.item.waitForExistence(timeout: 5), "A long press offers to open nTV on this profile.")
        XCTAssertEqual(setStartup.item.label, "Ouvrir nTV sur ce profil")
        XCTAssertTrue(focused(setStartup.cell, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(badge.waitForExistence(timeout: 5), "The launch profile is marked on its tile.")
        capture("ntv-profiles-launch-profile-set")

        // Leave the simulator as found: the next tests expect the chooser.
        XCTAssertTrue(focused(tile, timeout: 5))
        remote.press(.select, forDuration: 1.6)
        let clear = menuItem("ntv.profiles.startup.clear")
        XCTAssertTrue(clear.item.waitForExistence(timeout: 5))
        XCTAssertEqual(clear.item.label, "Ne plus ouvrir nTV sur ce profil")
        XCTAssertTrue(focused(clear.cell, timeout: 5))
        remote.press(.select)
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: badge)
        wait(for: [gone], timeout: 5)
    }

    func testSettingsWorkspaceAndProfileCustomization() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvTopMenuDemo"]
        app.launch()
        let heading = app.staticTexts["ntv.settings.heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 20))
        XCTAssertEqual(heading.label, "Réglages")
        let navigation = app.buttons["ntv.navigation.3"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(heading.frame.minY, navigation.frame.maxY + 8, "The page title must clear the floating menu.")
        let screen = app.windows.firstMatch.frame
        XCTAssertTrue(screen.contains(heading.frame))
        XCTAssertTrue(screen.contains(app.buttons["ntv.settings.customize"].frame))
        capture("ntv-settings-workspace-fr")

        let remote = XCUIRemote.shared
        for _ in 0..<3 {
            if navigation.hasFocus { break }
            remote.press(.menu)
            if focused(navigation, timeout: 3) { break }
        }
        XCTAssertTrue(navigation.hasFocus)
        remote.press(.right)
        let profile = app.buttons["ntv.navigation.profile"]
        XCTAssertTrue(focused(profile, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Qui regarde ?"].waitForExistence(timeout: 10))
        remote.press(.down)
        let manage = app.buttons["ntv.profiles.manage"]
        XCTAssertTrue(focused(manage, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Gérer les profils"].waitForExistence(timeout: 10))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.profile.edit.heading"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["ntv.profile.avatar.ntv.glasses"].exists)
        capture("ntv-profile-real-entry")
        let done = app.buttons["ntv.profile.done"]
        for _ in 0..<3 {
            if done.hasFocus { break }
            remote.press(.up)
        }
        XCTAssertTrue(focused(done, timeout: 5), "Done must be reachable from the avatar grid.")
        XCTAssertTrue(screen.contains(done.frame), "The Done control remains visible above scrolling settings.")
        capture("ntv-profile-done-focused")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Gérer les profils"].waitForExistence(timeout: 5), "Selecting Done must close the editor.")
        XCTAssertFalse(app.staticTexts["ntv.profile.edit.heading"].exists)
        app.terminate()
    }

    /// Watch parties, with a fixture: the player's panel, then the page that
    /// gives the code and leads to one's own version.
    func testWatchPartyPanelAndPage() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvPlayerDemo", "-ntvPartyDemo"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        let remote = XCUIRemote.shared
        let screen = app.windows.firstMatch.frame
        let play = app.buttons["ntv.player.play"]
        var opened = false
        for _ in 0..<10 {
            remote.press(.up)
            if play.waitForExistence(timeout: 2) { opened = true; break }
        }
        XCTAssertTrue(opened, "The native fixture must expose its transport.")
        remote.press(.playPause)
        XCTAssertTrue(focused(play, timeout: 8))
        remote.press(.down)
        let control = app.buttons["ntv.player.party"]
        for _ in 0..<10 {
            if control.hasFocus { break }
            remote.press(.right)
        }
        XCTAssertTrue(focused(control, timeout: 5))
        remote.press(.select)
        let leave = app.buttons["ntv.player.picker.item.party.leave"]
        XCTAssertTrue(leave.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["ntv.player.picker.item.b"].exists)
        capture("ntv-party-player")
        remote.press(.menu)
        XCTAssertTrue(control.waitForExistence(timeout: 5), "Back returns to the bar.")
        app.terminate()

        app.launchArguments = ["-ntvPartyScreenDemo"]
        app.launch()
        defer { app.terminate() }
        let open = app.buttons["ntv.party.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 25))
        XCTAssertTrue(focused(open, timeout: 8))
        XCTAssertEqual(app.staticTexts["ntv.party.code"].label, "K7P Q4M")
        XCTAssertTrue(screen.contains(open.frame))
        capture("ntv-party-page")
    }

    /// The Account screen was never captured (audit, 29 Nov 2026).
    func testAccountSectionsAreReachableAndKeepTheOpenOne() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-accountDemo"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let screen = app.windows.firstMatch.frame
        let sections = [("orivio", "orivioEmailSignIn"), ("stremio", "stremioSignIn"), ("sync", "mergeSync"), ("backups", "exportBackup")]
        for (index, (name, first)) in sections.enumerated() {
            let section = app.buttons["ntv.account.section." + name]
            XCTAssertTrue(section.waitForExistence(timeout: 25), name)
            if index > 0 { remote.press(.down) }
            XCTAssertTrue(focused(section, timeout: 8), name)
            XCTAssertTrue(screen.contains(section.frame), name)
            capture("ntv-account-" + name)
            remote.press(.right)
            let action = app.buttons["ntv.account.action." + first]
            XCTAssertTrue(focused(action, timeout: 5), "Right must enter the open section by its first action (\(name)).")
            XCTAssertTrue(screen.contains(action.frame), name)
            capture("ntv-account-" + name + "-action")
            remote.press(.left)
            XCTAssertTrue(focused(section, timeout: 5), "Left must return to the open section (\(name)).")
        }
    }

    func testProfileCharacterPersistsOffline() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvProfileDemo"]
        app.launch()
        XCTAssertTrue(app.staticTexts["ntv.profile.edit.heading"].waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        let initial = app.buttons["ntv.profile.avatar.initial"]
        let focusedAvatar = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.profile.avatar.")).firstMatch
        XCTAssertTrue(focusedAvatar.waitForExistence(timeout: 10), "The editor must initially focus the selected character.")
        for _ in 0..<4 {
            if initial.hasFocus { break }
            remote.press(.left)
        }
        XCTAssertTrue(focused(initial, timeout: 5))
        remote.press(.right)
        XCTAssertTrue(focused(app.buttons["ntv.profile.avatar.ntv.glasses"], timeout: 5))
        remote.press(.right)
        let curls = app.buttons["ntv.profile.avatar.ntv.curls"]
        XCTAssertTrue(focused(curls, timeout: 5))
        remote.press(.select)
        XCTAssertEqual(curls.value as? String, "Sélectionné")
        capture("ntv-profile-characters")
        app.terminate()
        app.launch()
        XCTAssertTrue(curls.waitForExistence(timeout: 20))
        XCTAssertEqual(curls.value as? String, "Sélectionné", "The bundled character must survive relaunch without an account.")
        XCTAssertTrue(focused(curls, timeout: 5))
        remote.press(.left)
        remote.press(.left)
        XCTAssertTrue(focused(initial, timeout: 5))
        remote.press(.select)
        let done = app.buttons["ntv.profile.done"]
        for _ in 0..<3 {
            if done.hasFocus { break }
            remote.press(.up)
        }
        XCTAssertTrue(focused(done, timeout: 5))
        remote.press(.down)
        XCTAssertTrue(focused(app.textFields["ntv.profile.name"], timeout: 5))
        remote.press(.up)
        XCTAssertTrue(focused(done, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.home.heading"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(initial.waitForExistence(timeout: 20))
        XCTAssertNotEqual(curls.value as? String, "Sélectionné", "Choosing initials must replace the previous character.")
        app.terminate()
    }

    func testProfileGridSecondRowPersistsOffline() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvProfileDemo"]
        app.launch()
        let remote = XCUIRemote.shared
        let initial = app.buttons["ntv.profile.avatar.initial"]
        XCTAssertTrue(initial.waitForExistence(timeout: 20))
        XCTAssertTrue(focused(initial, timeout: 10))
        remote.press(.down)
        XCTAssertTrue(focused(app.buttons["ntv.profile.avatar.ntv.beard"], timeout: 5), "Down must reach the second row of characters.")
        for _ in 0..<7 { remote.press(.right) }
        let last = app.buttons["ntv.profile.avatar.ntv.dylan"]
        XCTAssertTrue(focused(last, timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(last.frame), "The last character must be visible within the TV screen.")
        remote.press(.select)
        XCTAssertEqual(last.value as? String, "Sélectionné")
        capture("ntv-profile-all-characters")
        app.terminate()
        app.launch()
        XCTAssertTrue(last.waitForExistence(timeout: 20))
        XCTAssertEqual(last.value as? String, "Sélectionné")
        XCTAssertTrue(focused(last, timeout: 10))
        remote.press(.up)
        XCTAssertTrue(focused(app.buttons["ntv.profile.avatar.ntv.cap"], timeout: 5))
        for _ in 0..<7 { remote.press(.left) }
        XCTAssertTrue(focused(initial, timeout: 5))
        remote.press(.select)
        app.terminate()
    }

    func testAnimeSeasonCalendarDetailsAndAddonSearchWithRemote() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvTopMenuDemo", "-ntvAnimeFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let settings = app.buttons["ntv.navigation.3"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        for _ in 0..<3 {
            if settings.hasFocus { break }
            remote.press(.menu)
            if focused(settings, timeout: 2) { break }
        }
        XCTAssertTrue(focused(settings, timeout: 5))
        let animeTab = app.buttons["ntv.navigation.8"]
        for _ in 0..<8 {
            if animeTab.hasFocus { break }
            remote.press(.left)
        }
        XCTAssertTrue(focused(animeTab, timeout: 5))
        remote.press(.select)
        let season = app.buttons["ntv.anime.season"]
        let planning = app.buttons["ntv.anime.planning"]
        let featured = app.buttons["ntv.anime.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 20))
        XCTAssertTrue(focused(season, timeout: 8), "The new page must seed a reachable section selector.")
        let screen = app.windows.firstMatch.frame
        XCTAssertTrue(screen.contains(featured.frame))
        XCTAssertGreaterThan(featured.frame.minY, app.buttons["ntv.navigation.8"].frame.maxY + 8)
        XCTAssertTrue(app.buttons["ntv.anime.seasonPicker"].exists)
        XCTAssertTrue(app.buttons["ntv.anime.yearPicker"].exists)
        XCTAssertTrue(screen.contains(app.buttons["ntv.anime.currentSeason"].frame))
        capture("ntv-anime-season")
        let focusedFilter = app.buttons.matching(NSPredicate(format:
            "identifier IN %@ AND hasFocus == true", ["ntv.anime.seasonPicker", "ntv.anime.yearPicker", "ntv.anime.currentSeason"])).firstMatch
        remote.press(.down)
        XCTAssertTrue(focusedFilter.waitForExistence(timeout: 5), "Down from the season selector must reach the season filters.")
        remote.press(.down)
        XCTAssertTrue(focused(featured, timeout: 5), "Down from the filters must reach the featured action before the poster grid.")
        for _ in 0..<6 {
            if featured.value as? String == "Proposition 1 sur 6" { break }
            let previous = featured.value as? String ?? ""
            remote.press(.left)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value != %@", previous), object: featured)], timeout: 5), .completed)
            XCTAssertTrue(focused(featured, timeout: 5))
        }
        XCTAssertEqual(featured.value as? String, "Proposition 1 sur 6")
        remote.press(.right)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "Proposition 2 sur 6"), object: featured)], timeout: 5), .completed)
        XCTAssertTrue(focused(featured, timeout: 5))
        remote.press(.left)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "Proposition 1 sur 6"), object: featured)], timeout: 5), .completed)
        XCTAssertTrue(focused(featured, timeout: 5))
        let firstSeasonCard = app.buttons["ntv.anime.card.media.195516"]
        remote.press(.down)
        XCTAssertTrue(focused(firstSeasonCard, timeout: 5), "Down from the featured action must enter the first poster row in one move.")
        remote.press(.up)
        XCTAssertTrue(focused(featured, timeout: 5), "Up from the first poster must return to the featured action.")
        remote.press(.up)
        XCTAssertTrue(focusedFilter.waitForExistence(timeout: 5), "Up from the featured action must return to the filters.")
        remote.press(.up)
        XCTAssertTrue(focused(season, timeout: 5))
        capture("ntv-anime-featured-remote-navigation")
        remote.press(.right)
        XCTAssertTrue(focused(planning, timeout: 5))
        remote.press(.select)
        let dayButtons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.anime.day."))
        XCTAssertEqual(dayButtons.count, 7, "The calendar must display a complete local week.")
        for id in ["previousWeek", "nextWeek", "followingOnly", "weekView"] {
            let control = app.buttons["ntv.anime.\(id)"]
            XCTAssertTrue(control.exists)
            XCTAssertTrue(screen.contains(control.frame), "Calendar controls must fit inside the screen.")
        }
        let card = app.buttons["ntv.anime.card.airing.195516"]
        // The row opens on the next release, whatever the hour of the run.
        let dayCards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.anime.card.airing."))
        XCTAssertTrue(dayCards.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(dayCards.allElementsBoundByIndex.contains { screen.contains($0.frame) }, "A whole poster of the day is on screen.")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "La diffusion ne garantit pas")).firstMatch.exists)
        capture("ntv-anime-planning")
        let focusedDay = dayButtons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        // The week is one press away, and Back returns to the day.
        let weekView = app.buttons["ntv.anime.weekView"]
        remote.press(.down)
        for _ in 0..<10 {
            if weekView.hasFocus { break }
            remote.press(.right)
        }
        XCTAssertTrue(focused(weekView, timeout: 5))
        remote.press(.select)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Jour"), object: weekView)], timeout: 5), .completed)
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertEqual(dayButtons.count, 7, "Every day of the week has its column.")
        XCTAssertTrue(screen.contains(card.frame))
        capture("ntv-anime-planning-week")
        remote.press(.menu)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Semaine"), object: weekView)], timeout: 5), .completed)
        XCTAssertTrue(focused(weekView, timeout: 5))
        for _ in 0..<10 {
            if focusedDay.exists { break }
            remote.press(.left)
            if focusedDay.waitForExistence(timeout: 1) { break }
        }
        XCTAssertTrue(focusedDay.waitForExistence(timeout: 5))
        remote.press(.select)
        XCTAssertTrue(focusedDay.value as? String == "Sélectionné")
        let focusedCard = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.anime.card.airing.")).firstMatch
        for _ in 0..<3 {
            if focusedCard.exists { break }
            remote.press(.down)
            if focusedCard.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(focusedCard.waitForExistence(timeout: 5))
        let selectedCard = app.buttons[focusedCard.identifier]
        let selectedTitle = focusedCard.label.components(separatedBy: ", épisode ").first ?? ""
        XCTAssertFalse(selectedTitle.isEmpty)
        remote.press(.select)
        let search = app.buttons["ntv.anime.searchSources"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        XCTAssertTrue(focused(search, timeout: 5))
        XCTAssertTrue(screen.contains(search.frame))
        capture("ntv-anime-detail")
        let follow = app.buttons["ntv.anime.follow"]
        let wasFollowed = follow.label.contains("Ne plus suivre")
        for _ in 0..<3 {
            if follow.hasFocus { break }
            remote.press(.down)
        }
        XCTAssertTrue(focused(follow, timeout: 5), "Following must be reachable from the detail search action.")
        if !wasFollowed { remote.press(.select) }
        XCTAssertTrue(follow.label.contains("Ne plus suivre"))
        // The page says what the title is and when its next episode comes,
        // and opens the seasons around it in place.
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["ntv.anime.detail.facts"].waitForExistence(timeout: 5), "The facts line is under the title.")
        XCTAssertTrue(any["ntv.anime.detail.next"].exists, "The next episode is on the page.")
        let sequel = app.buttons["ntv.anime.sequel"]
        XCTAssertTrue(sequel.waitForExistence(timeout: 5))
        remote.press(.down)
        let landed = app.buttons.matching(NSPredicate(format: "identifier IN %@ AND hasFocus == true",
            ["ntv.anime.prequel", "ntv.anime.sequel"])).firstMatch
        XCTAssertTrue(landed.waitForExistence(timeout: 5), "The seasons sit under the follow action.")
        if landed.identifier == "ntv.anime.prequel" { remote.press(.right) }
        XCTAssertTrue(focused(sequel, timeout: 5))
        capture("ntv-anime-detail-seasons")
        remote.press(.select)
        let shownTitle = any["ntv.anime.detail.title"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", selectedTitle), object: shownTitle)], timeout: 8), .completed,
            "The next season opens in place.")
        XCTAssertTrue(focused(search, timeout: 5), "The selection lands on the new season's first action.")
        capture("ntv-anime-detail-sequel")
        remote.press(.menu)
        XCTAssertTrue(focused(selectedCard, timeout: 8), "Closing an anime must return to its selected calendar card.")
        remote.press(.select)
        XCTAssertTrue(focused(search, timeout: 8))
        remote.press(.select)
        let searchField = app.buttons["ntv.search.field"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 15), "The title must route to existing addon search after dismissal.")
        XCTAssertEqual(searchField.value as? String, selectedTitle, "The selected anime title must be retained as the search query.")
        XCTAssertTrue(app.staticTexts["ntv.anime.sources.heading"].exists, "Anime source search must remain inside its own space.")
        capture("ntv-anime-addon-search")
        remote.press(.menu)
        XCTAssertTrue(season.waitForExistence(timeout: 10))
        let animeLibrary = app.buttons["ntv.anime.library"]
        for _ in 0..<5 {
            if animeLibrary.hasFocus { break }
            remote.press(.right)
        }
        XCTAssertTrue(focused(animeLibrary, timeout: 5))
        remote.press(.select)
        let followedCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "ntv.anime.followed.", selectedTitle)).firstMatch
        XCTAssertTrue(followedCard.waitForExistence(timeout: 8))
        // Followed, with an episode out this week: first in « Ma liste ».
        let newEpisode = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
            "ntv.anime.new.", selectedTitle + ", épisode ")).firstMatch
        XCTAssertTrue(newEpisode.waitForExistence(timeout: 8), "A followed anime out this week is in « Nouveaux épisodes ».")
        XCTAssertLessThan(newEpisode.frame.minY, followedCard.frame.minY, "Above the followed anime.")
        capture("ntv-anime-library-followed")
        for _ in 0..<6 {
            if followedCard.hasFocus { break }
            remote.press(.down)
        }
        XCTAssertTrue(focused(followedCard, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(focused(search, timeout: 8))
        if !wasFollowed {
            for _ in 0..<3 {
                if follow.hasFocus { break }
                remote.press(.down)
            }
            XCTAssertTrue(focused(follow, timeout: 5))
            remote.press(.select)
            XCTAssertTrue(follow.label.contains("Suivre cet animé"), "Restore the fixture’s original follow state.")
        }
        remote.press(.menu)
    }

    func testTopMenuRemoteRoundTrip() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ntvTopMenuDemo", "-ntvHalloweenDemo", "-ntvXperienceHomeFixture", "-ntvNewEpisodeFixture"]
        app.launch()
        let settings = app.buttons["ntv.navigation.3"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        for _ in 0..<3 {
            if settings.hasFocus { break }
            remote.press(.menu)
            if focused(settings, timeout: 3) { break }
        }
        XCTAssertTrue(settings.hasFocus)
        remote.press(.left)
        XCTAssertTrue(focused(app.buttons["ntv.navigation.7"], timeout: 5))
        remote.press(.left)
        XCTAssertTrue(focused(app.buttons["ntv.navigation.1"], timeout: 5))
        remote.press(.left)
        XCTAssertTrue(focused(app.buttons["ntv.navigation.4"], timeout: 5))
        remote.press(.left)
        let library = app.buttons["ntv.navigation.2"]
        XCTAssertTrue(focused(library, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.library.heading"].waitForExistence(timeout: 15))
        let pageEdge = app.staticTexts["ntv.library.heading"].frame.minX
        remote.press(.menu)
        XCTAssertTrue(focused(library, timeout: 5), "Back must restore the selected top tab.")
        capture("ntv-top-glass-navigation")
        let screen = app.windows.firstMatch.frame
        for id in [0, 1, 2, 3, 4, 5, 6, 7, 8] {
            let button = app.buttons["ntv.navigation.\(id)"]
            XCTAssertTrue(screen.contains(button.frame), "Top tab \(id) must stay within the TV screen.")
        }
        for _ in 0..<4 { remote.press(.left) }
        let home = app.buttons["ntv.navigation.0"]
        XCTAssertTrue(focused(home, timeout: 5))
        remote.press(.select)
        let heading = app.staticTexts["ntv.home.heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["ntv.home.spotlight"].waitForExistence(timeout: 80))
        XCTAssertGreaterThan(heading.frame.minY, home.frame.maxY + 8,
                             "Home must reserve a visible band below the floating top menu.")
        XCTAssertTrue(screen.contains(heading.frame))
        XCTAssertEqual(heading.frame.minX, pageEdge, accuracy: 2,
                       "Under the top menu, Home and Library start on the same edge.")
        let newEpisode = app.staticTexts["Nouvel épisode"].firstMatch
        XCTAssertTrue(newEpisode.waitForExistence(timeout: 5))
        XCTAssertTrue(screen.contains(newEpisode.frame), "The explicit new-episode badge must fit within Continue Watching.")
        capture("ntv-home-top-menu-clearance")
        let canvas = app.descendants(matching: .any)["ntv.canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        XCTAssertEqual(canvas.frame.minY, screen.minY, accuracy: 2, "Artwork must reach behind the floating menu.")
        XCTAssertEqual(canvas.frame.width, screen.width, accuracy: 2)
        remote.press(.menu)
        XCTAssertTrue(focused(home, timeout: 5))
        remote.press(.right)
        let movies = app.buttons["ntv.navigation.5"]
        XCTAssertTrue(focused(movies, timeout: 5))
        remote.press(.select)
        let firstMovie = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).firstMatch
        XCTAssertTrue(firstMovie.waitForExistence(timeout: 80))
        let posters = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).allElementsBoundByIndex
        let row = posters.filter { abs($0.frame.minY - firstMovie.frame.minY) < 30 }
        XCTAssertFalse(app.descendants(matching: .any)["ntv.catalog.movie.categoryPanel"].firstMatch.exists)
        XCTAssertLessThanOrEqual(firstMovie.frame.minX, screen.minX + 70, "The closed drawer must leave the full gallery width available.")
        XCTAssertGreaterThanOrEqual(row.map { $0.frame.maxX }.max() ?? 0, screen.maxX - 80,
                                    "The last column must reach the right content margin.")
        XCTAssertTrue(app.staticTexts["ntv.catalog.band.title"].waitForExistence(timeout: 5),
                      "Under the top menu the presentation's title is hidden: the band must name it.")
        XCTAssertFalse(app.staticTexts["ntv.spotlight.title"].exists)
        capture("ntv-films-full-width")
        app.terminate()
    }

    func testPlayerTimelineCancelAndCommit() throws {
        continueAfterFailure = false
        func seconds(_ value: String) -> Int {
            let parts = value.split(separator: ":").compactMap { Int($0) }
            XCTAssertTrue(parts.count == 2 || parts.count == 3, "The timeline must expose a readable time.")
            return parts.reduce(0) { $0 * 60 + $1 }
        }
        let app = XCUIApplication()
        app.launchArguments = ["-ntvPlayerDemo"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        let remote = XCUIRemote.shared
        let play = app.buttons["ntv.player.play"]
        // A fresh video starts without chrome. Open it as a viewer does;
        // early Up presses are ignored while the local fixture is loading.
        var openingControl: XCUIElementSnapshot?
        for _ in 0..<10 {
            remote.press(.up)
            if let snapshot = try? play.snapshot() { openingControl = snapshot; break }
        }
        if openingControl == nil { capture("ntv-player-startup-failure") }
        // Like the live quick-skip journey, read presence and state atomically:
        // another accessibility query can outlast the five-second idle dwell.
        let runningControl = try XCTUnwrap(openingControl, "The local video fixture must open nTV controls.")
        XCTAssertEqual(runningControl.identifier, "ntv.player.play")
        XCTAssertEqual(runningControl.label, "Pause")
        // Pause for the focus read: slow AX snapshots can outlast the live chrome's idle dwell.
        remote.press(.playPause)
        XCTAssertEqual(try play.snapshot().label, "Lecture")
        remote.press(.up)
        let liveTimeline = app.buttons["ntv.player.timeline"]
        XCTAssertTrue(focused(liveTimeline, timeout: 5))
        // Resume before opening the preview so its real-clock assertions still exercise playback.
        remote.press(.playPause)
        remote.press(.select)
        let livePreview = app.descendants(matching: .any)["ntv.player.seek.preview"].firstMatch
        func previewTimes() throws -> (live: Int, target: Int) {
            let snapshot = try livePreview.snapshot()
            XCTAssertEqual(snapshot.identifier, "ntv.player.seek.preview")
            let value = try XCTUnwrap(snapshot.value as? String, "The preview must expose its playback and target times.")
            XCTAssertTrue(value.hasPrefix("Lecture "), "The preview must identify the real playback time.")
            let parts = value.components(separatedBy: ", cible ")
            XCTAssertEqual(parts.count, 2, "The preview must distinguish real playback from its proposed target.")
            return (seconds(parts.first?.replacingOccurrences(of: "Lecture ", with: "") ?? ""),
                    seconds(parts.last ?? ""))
        }
        // Give the preview a 40-second lead before slow AX reads let playback catch up.
        for _ in 0..<4 { remote.press(.right) }
        let liveBeforePreview = try previewTimes().live
        var whilePreviewing = (live: liveBeforePreview, target: 0)
        let previewDeadline = Date().addingTimeInterval(5)
        repeat {
            remote.press(.right)
            whilePreviewing = try previewTimes()
        } while whilePreviewing.live <= liveBeforePreview && Date() < previewDeadline
        XCTAssertGreaterThan(whilePreviewing.live, liveBeforePreview,
                             "Opening and moving the Nuvio timeline must keep the real video clock running.")
        XCTAssertGreaterThan(whilePreviewing.target - whilePreviewing.live, 10,
                             "Previewing must not seek the underlying video before confirmation.")
        remote.press(.menu)
        let cancelledControl = try play.snapshot()
        XCTAssertEqual(cancelledControl.identifier, "ntv.player.play", "Cancelling the preview must restore the controls.")
        XCTAssertEqual(cancelledControl.label, "Pause", "Cancelling a running preview must preserve playback.")
        // Pause only after cancellation so the remaining geometry and paused
        // seek checks stay stable while the real running preview was verified.
        remote.press(.playPause)
        XCTAssertTrue(focused(play, timeout: 8))
        XCTAssertEqual(play.label, "Lecture")
        XCTAssertLessThan(seconds(app.staticTexts["ntv.player.position"].firstMatch.label), whilePreviewing.target,
                          "Cancelling must discard the proposed seek target.")
        let quickPosition = app.staticTexts["ntv.player.position"].firstMatch
        XCTAssertTrue(quickPosition.waitForExistence(timeout: 5))
        let beforeQuickSeek = quickPosition.label
        remote.press(.right)
        XCTAssertNotEqual(quickPosition.label, beforeQuickSeek, "Right from the compact play control must perform a quick skip.")
        XCTAssertTrue(focused(play, timeout: 8))
        XCTAssertEqual(play.label, "Lecture")
        remote.press(.up)
        let timeline = app.buttons["ntv.player.timeline"]
        XCTAssertTrue(focused(timeline, timeout: 5))
        let scrubStart = seconds(quickPosition.label)
        remote.press(.right)
        let position = app.staticTexts["ntv.player.position"].firstMatch
        let firstPosition = try position.snapshot()
        XCTAssertEqual(firstPosition.identifier, "ntv.player.position")
        let first = firstPosition.label
        XCTAssertLessThanOrEqual(abs(seconds(first) - scrubStart - 10), 1,
                                 "Entering the timeline must use the same precise 10-second step as quick skips.")
        remote.press(.right)
        let adjustedPosition = try position.snapshot()
        XCTAssertNotEqual(adjustedPosition.label, first, "Right must move the seek preview before committing.")
        let repeatedStart = seconds(adjustedPosition.label)
        for _ in 0..<8 { remote.press(.right) }
        // Owner's request (1 Dec 2026): a run of presses speeds up, within bounds.
        let repeated = seconds(position.label) - repeatedStart
        XCTAssertGreaterThanOrEqual(repeated, 79, "No press of the run may be lost.")
        XCTAssertLessThanOrEqual(repeated, 241, "A run of eight presses must stay bounded.")
        capture("ntv-player-seek-preview")
        remote.press(.menu)
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        XCTAssertEqual(play.label, "Lecture", "Cancelling a seek must keep a paused video paused.")
        XCTAssertTrue(focused(play, timeout: 5))
        // Owner's request (5 Dec 2026): restart the episode from the controls,
        // and Down from Lecture lands on it, not on Infos beside it.
        XCTAssertGreaterThan(seconds(position.label), 0, "Restart must have somewhere to come back from.")
        remote.press(.down)
        let restart = app.buttons["ntv.player.restart"]
        XCTAssertTrue(focused(restart, timeout: 5), "Down from Lecture lands on Recommencer, the first pill.")
        XCTAssertEqual(restart.label, "Reprendre au début")
        remote.press(.select)
        let backToStart = expectation(for: NSPredicate(format: "label == %@", "0:00"), evaluatedWith: position)
        wait(for: [backToStart], timeout: 8)
        XCTAssertEqual(play.label, "Lecture", "Restarting keeps a paused video paused.")
        remote.press(.right)
        XCTAssertTrue(focused(app.buttons["ntv.player.info"], timeout: 5), "The information pill must remain reachable below the bar.")
        remote.press(.right)
        let videoTool = app.buttons["ntv.player.video"]
        XCTAssertTrue(focused(videoTool, timeout: 5), "The lower action rail must connect Infos to the video, audio and subtitle tools.")
        XCTAssertGreaterThan(videoTool.frame.minY, timeline.frame.maxY,
                             "Tools belong below the timeline, next to the other lower actions.")
        let toolTop = videoTool.frame.minY
        remote.press(.right)
        let speedTool = app.buttons["ntv.player.speed"]
        XCTAssertTrue(focused(speedTool, timeout: 5))
        remote.press(.select)
        let optionPicker = app.descendants(matching: .any)["ntv.player.picker"].firstMatch
        XCTAssertTrue(optionPicker.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Vitesse de lecture"].exists)
        XCTAssertLessThanOrEqual(optionPicker.frame.maxY, toolTop)
        XCTAssertLessThan(toolTop - optionPicker.frame.maxY, 96)
        capture("ntv-player-speed-near-actions")
        let normalSpeed = app.buttons["ntv.player.picker.item.1.0"]
        XCTAssertTrue(focused(normalSpeed, timeout: 5))
        for speed in ["0.75", "0.5"] {
            remote.press(.up)
            let row = app.buttons["ntv.player.picker.item.\(speed)"]
            XCTAssertTrue(focused(row, timeout: 5))
            XCTAssertTrue(optionPicker.frame.contains(row.frame), "The focused speed must stay inside its card, including its focus margin.")
        }
        capture("ntv-player-speed-first-option")
        for speed in ["0.75", "1.0", "1.25", "1.5", "2.0"] {
            remote.press(.down)
            let row = app.buttons["ntv.player.picker.item.\(speed)"]
            XCTAssertTrue(focused(row, timeout: 5))
            XCTAssertTrue(optionPicker.frame.contains(row.frame), "Every speed must remain reachable inside the scrolling card.")
        }
        capture("ntv-player-speed-last-option")
        for _ in 0..<3 { remote.press(.up) }
        XCTAssertTrue(focused(normalSpeed, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(focused(speedTool, timeout: 5), "Choosing a speed must restore its toolbar control.")
        remote.press(.right)
        let subtitlesTool = app.buttons["ntv.player.subtitles"]
        XCTAssertTrue(focused(subtitlesTool, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.buttons["ntv.player.tracks.settings"].waitForExistence(timeout: 5),
                      "Subtitle settings must remain reachable even when the stream has no embedded tracks.")
        let trackPicker = app.descendants(matching: .any)["ntv.player.trackPicker"].firstMatch
        let transport = app.descendants(matching: .any)["ntv.player.transport"].firstMatch
        func assertTrackMenuClearsTransport() {
            XCTAssertTrue(trackPicker.waitForExistence(timeout: 5))
            XCTAssertTrue(transport.exists)
            XCTAssertFalse(trackPicker.frame.intersects(transport.frame),
                           "Audio and subtitle menus must leave the title, timeline, times and tools uncovered. Menu \(trackPicker.frame), transport \(transport.frame).")
            XCTAssertGreaterThanOrEqual(transport.frame.minY - trackPicker.frame.maxY, 16,
                                        "The menu must have a visible gap above the entire transport.")
            XCTAssertLessThanOrEqual(transport.frame.minY - trackPicker.frame.maxY, 48,
                                     "The menu must remain adjacent to the transport, rather than at the top of the screen.")
            XCTAssertTrue(app.windows.firstMatch.frame.contains(trackPicker.frame),
                          "The menu must remain entirely on screen.")
        }
        for identifier in ["earlier", "reset", "later"] {
            let delay = app.buttons["ntv.player.tracks.delay." + identifier]
            XCTAssertTrue(delay.exists, "Quick subtitle timing must be available even without embedded tracks.")
            XCTAssertTrue(trackPicker.frame.contains(delay.frame))
            // The recording of CI run 48657595598 shows the menu clear of the
            // bar while this failed: report the frames XCUITest resolved.
            XCTAssertFalse(delay.frame.intersects(transport.frame),
                           "Delay \(identifier) \(delay.frame) meets transport \(transport.frame), menu \(trackPicker.frame). Tree:\n\(app.debugDescription)")
        }
        capture("ntv-player-subtitle-menu-near-actions")
        assertTrackMenuClearsTransport()
        remote.press(.menu)
        XCTAssertTrue(focused(subtitlesTool, timeout: 5))
        remote.press(.right)
        let audioTool = app.buttons["ntv.player.audio"]
        XCTAssertTrue(focused(audioTool, timeout: 5))
        remote.press(.select)
        capture("ntv-player-audio-near-actions")
        assertTrackMenuClearsTransport()
        remote.press(.menu)
        XCTAssertTrue(focused(audioTool, timeout: 5))
        remote.press(.right)
        let sourcesTool = app.buttons["ntv.player.sources"]
        XCTAssertTrue(focused(sourcesTool, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(optionPicker.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Sources"].exists)
        XCTAssertLessThanOrEqual(optionPicker.frame.maxY, toolTop)
        capture("ntv-player-sources-near-actions")
        remote.press(.menu)
        XCTAssertTrue(focused(sourcesTool, timeout: 5), "Back from sources must return to its toolbar control.")
        remote.press(.right)
        XCTAssertTrue(focused(app.buttons["ntv.player.more"], timeout: 5))
        remote.press(.up)
        // Owner's request (28 Nov 2026): the time is not a focus stop. Up from
        // the rightmost tool reaches the timeline; the time remaining is read only.
        XCTAssertTrue(focused(timeline, timeout: 5), "Up from the rightmost tool must reach the timeline, not the time.")
        let runtime = app.staticTexts["ntv.player.runtime"].firstMatch
        XCTAssertTrue(runtime.exists)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(runtime.frame))
        XCTAssertTrue(runtime.label.hasPrefix("−"), "The trailing time shows the time remaining.")
        // « Fin à » joins it once more than a minute is left.
        let left = runtime.label.dropFirst().prefix { $0 != " " }.split(separator: ":").compactMap { Int($0) }
            .reduce(0) { $0 * 60 + $1 }
        if left >= 60 {
            XCTAssertTrue(runtime.label.contains("· Fin à "), "The end time follows the time remaining: \(runtime.label)")
        }
        capture("ntv-player-nuvio-remaining-time")
        remote.press(.down)
        XCTAssertTrue(focused(play, timeout: 5))
        remote.press(.up)
        XCTAssertTrue(focused(timeline, timeout: 5))
        remote.press(.select)
        remote.press(.right)
        _ = try previewTimes()
        remote.press(.select)
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        // Keep the real transport clock mounted while playback continues.
        // Accessibility snapshots can exceed the normal five-second idle
        // dwell; an open track menu keeps chrome visible without pausing or
        // restarting playback and therefore cannot unstick a failed seek.
        // Down lands on Recommencer, then Infos, video, speed, subtitles.
        remote.press(.down)
        XCTAssertTrue(focused(app.buttons["ntv.player.restart"], timeout: 5))
        for _ in 0..<4 { remote.press(.right) }
        XCTAssertTrue(focused(app.buttons["ntv.player.subtitles"], timeout: 5))
        remote.press(.select)
        XCTAssertTrue(trackPicker.waitForExistence(timeout: 5))
        XCTAssertEqual(play.label, "Lecture", "A seek started while paused must remain paused, as in Nuvio.")
        remote.press(.playPause)
        // Seeking completes asynchronously. Verify the resulting transport
        // state after completion rather than during the demuxer transition.
        let playbackResumed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Pause"), object: play
        )
        XCTAssertEqual(XCTWaiter.wait(for: [playbackResumed], timeout: 8), .completed,
                       "The explicit Play command after a paused seek must resume playback.")
        // An AX snapshot can exceed the predicate deadline before its first evaluation.
        let resumedPosition = transport.staticTexts["ntv.player.position"].firstMatch.label
        Thread.sleep(forTimeInterval: 2)
        let advancedPosition = transport.staticTexts["ntv.player.position"].firstMatch.label
        if advancedPosition == resumedPosition { capture("ntv-player-clock-after-commit-failure") }
        XCTAssertNotEqual(advancedPosition, resumedPosition,
                       "The real playback clock must advance after committing, not just change the button label.")
        // Close the menu and pause before the geometry snapshots. Playback
        // and its advancing clock were checked above while actually running.
        remote.press(.menu)
        remote.press(.playPause)
        XCTAssertEqual(play.label, "Lecture", "Pausing after the successful seek keeps the controls available for inspection.")
        let screen = app.windows.firstMatch.frame
        for element in [play, timeline, app.staticTexts["ntv.player.heading"], app.buttons["ntv.player.info"]] {
            XCTAssertTrue(screen.contains(element.frame), "The minimal transport must stay within the TV screen.")
        }
        capture("ntv-player-controls")
        app.terminate()
    }

    func testBrandAndSidebarRoundTrip() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-settingsTabDemo"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()

        XCTAssertTrue(app.images["ntv.brand"].firstMatch.waitForExistence(timeout: 20))
        let settings = app.buttons["ntv.navigation.3"]
        let library = app.buttons["ntv.navigation.2"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))

        let remote = XCUIRemote.shared
        // Some settings panes consume the first Back to restore their category.
        for _ in 0..<3 {
            if settings.hasFocus { break }
            remote.press(.menu)
            if focused(settings, timeout: 3) { break }
        }
        XCTAssertTrue(settings.hasFocus, "Back should restore focus to the active sidebar destination.")
        capture("ntv-sidebar-navigation")

        let addons = app.buttons["ntv.navigation.7"]
        remote.press(.up)
        XCTAssertTrue(focused(addons, timeout: 5), "Up from Settings should focus Addons.")

        // Live TV is enabled by default and sits above Addons.
        // Verify its focus when present rather than hiding an existing feature.
        let liveTV = app.buttons["ntv.navigation.4"]
        if liveTV.exists {
            remote.press(.up)
            XCTAssertTrue(focused(liveTV, timeout: 5), "Up from Addons should focus Live TV.")
        }
        remote.press(.up)
        XCTAssertTrue(focused(library, timeout: 5), "Up should reach Library in the left sidebar.")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.library.heading"].waitForExistence(timeout: 15))
        capture("ntv-library")

        remote.press(.menu)
        XCTAssertTrue(focused(library, timeout: 5), "Back from Library should restore its own tab.")
        XCTAssertTrue(app.staticTexts["ntv.library.heading"].exists)
        capture("ntv-library-focus-restored")
        app.terminate()
    }

    func testLibraryPicksATitleForTheViewer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-libraryDemo", "-ntvSeanimeDemo", "-ntvLibraryFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        XCTAssertTrue(app.staticTexts["ntv.library.heading"].waitForExistence(timeout: 20))
        let pick = app.buttons["ntv.library.pick"]
        XCTAssertTrue(pick.waitForExistence(timeout: 10))
        let chip = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.library.filter.")).firstMatch
        for _ in 0..<4 {
            if chip.exists || pick.hasFocus { break }
            // Out of the rail, or up from the posters.
            remote.press(app.buttons["ntv.navigation.2"].hasFocus ? .right : .up)
            if chip.waitForExistence(timeout: 2) { break }
        }
        for _ in 0..<6 {
            if pick.hasFocus { break }
            remote.press(.right)
            if focused(pick, timeout: 1) { break }
        }
        XCTAssertTrue(focused(pick, timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(pick.frame))
        capture("ntv-library-pick")
        remote.press(.select)
        let again = app.buttons["ntv.library.pick.again"]
        XCTAssertTrue(again.waitForExistence(timeout: 15), "The press opens a selection.")
        let proposals = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND identifier CONTAINS %@", "ntv.poster.", "fixture.catalog."))
        XCTAssertEqual(proposals.count, 12, "Twelve catalog titles, not a single one.")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "fixture.library."))
            .firstMatch.exists, "The saved titles stay out of the selection.")
        let focusedProposal = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.poster.")).firstMatch
        XCTAssertTrue(focusedProposal.waitForExistence(timeout: 5), "Focus lands on the first proposal.")
        let opened = app.buttons[focusedProposal.identifier]
        capture("ntv-library-selection")
        let detail = app.descendants(matching: .any)["ntv.detail.screen"].firstMatch
        remote.press(.select)
        XCTAssertTrue(detail.waitForExistence(timeout: 15), "A proposal opens the title's page.")
        remote.press(.menu)
        XCTAssertTrue(detail.waitForNonExistence(timeout: 10))
        XCTAssertTrue(focused(opened, timeout: 8), "Back returns to the same selection, on that poster.")

        // Hold → "Pas pour moi": the title leaves, another takes its place.
        let setAsideID = opened.identifier
        remote.press(.select, forDuration: 1.6)
        let notForMe = app.descendants(matching: .any)["ntv.poster.hold.notForMe"]
        XCTAssertTrue(notForMe.waitForExistence(timeout: 5), "A long press offers « Pas pour moi ».")
        // First in the menu, where it opens (pressing on and checking each
        // step overshot it in run 50147760274: hasFocus lags a menu move).
        let notForMeCell = app.cells.containing(.any, identifier: "ntv.poster.hold.notForMe").firstMatch
        XCTAssertTrue(focused(notForMeCell, timeout: 5), "« Pas pour moi » is where the menu opens.")
        remote.press(.select)
        XCTAssertTrue(app.buttons[setAsideID].waitForNonExistence(timeout: 8), "The title set aside leaves.")
        XCTAssertEqual(proposals.count, 12, "Another catalog title takes its place.")
        let restore = app.buttons["ntv.library.pick.restore"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5), "Titles set aside can be brought back.")
        // A fresh query: the one above stays bound to the poster just set
        // aside (run 50327867952 waited for that poster to come back).
        let focusedAfterSetAside = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.poster.")).firstMatch
        XCTAssertTrue(focusedAfterSetAside.waitForExistence(timeout: 5), "Focus stays in the selection.")
        XCTAssertNotEqual(focusedAfterSetAside.identifier, setAsideID)
        capture("ntv-library-selection-set-aside")

        // Genre: up to the actions, right to the Genre pill, then Action.
        remote.press(.up)
        XCTAssertTrue(focused(again, timeout: 5))
        let genre = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label BEGINSWITH %@", "ntv.library.pick.genre", "Genre")).firstMatch
        XCTAssertTrue(genre.exists, "The catalogs' genres are on offer.")
        remote.press(.right)
        XCTAssertTrue(focused(genre, timeout: 5))
        remote.press(.select)
        let action = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Action")).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        // The list opens on « Tous les genres »; Action comes right after.
        let allGenres = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Tous les genres")).firstMatch
        XCTAssertTrue(focused(allGenres, timeout: 5))
        remote.press(.down)
        XCTAssertTrue(focused(action, timeout: 5))
        remote.press(.select)
        let actionProposals = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND identifier CONTAINS %@", "ntv.poster.", "fixture.catalog.action."))
        // Five action fixtures, less the one set aside if it was one.
        let expected = setAsideID.contains(".action.") ? 4 : 5
        var settled = false
        for _ in 0..<30 where !settled {
            settled = actionProposals.count == expected && proposals.count == expected
            if !settled { usleep(500_000) }
        }
        XCTAssertEqual(actionProposals.count, expected, "The Action genre proposes only action titles.")
        XCTAssertEqual(proposals.count, expected, "Nothing outside the genre.")
        XCTAssertTrue(focused(genre, timeout: 5), "Focus returns to the Genre pill.")
        capture("ntv-library-selection-genre")

        remote.press(.menu)
        XCTAssertTrue(again.waitForNonExistence(timeout: 8))
        XCTAssertTrue(focused(pick, timeout: 8), "Back again closes the selection, on its button.")
    }

    func testHomeMoviesAndSeriesJourney() {
        continueAfterFailure = false
        executionTimeAllowance = 420
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvXperienceHomeFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        XCTAssertTrue(app.staticTexts["ntv.home.heading"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["ntv.home.spotlight"].waitForExistence(timeout: 80),
                      "Home should display the explicit XPERIENCE native-UI fixture.")
        capture("ntv-home-real-catalogs")
        XCTAssertGreaterThan(app.staticTexts["ntv.home.heading"].frame.minX,
                             app.buttons["ntv.navigation.0"].frame.maxX + 8,
                             "Home must leave horizontal space beside the collapsed left menu.")
        let pageEdge = app.staticTexts["ntv.home.heading"].frame.minX
        let remote = XCUIRemote.shared
        let home = app.buttons["ntv.navigation.0"]
        let homePoster = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.home.poster.")).firstMatch
        for _ in 0..<4 {
            if homePoster.exists { break }
            remote.press(.down)
            if homePoster.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(homePoster.exists, "Home posters must be reachable from the spotlight.")
        let homeID = homePoster.identifier.components(separatedBy: ".").dropFirst(4).joined(separator: ".")
        XCTAssertTrue(backdropMatches(app, identifier: "ntv.home.backdrop", contentID: homeID))
        capture("ntv-home-focus-backdrop")
        for _ in 0..<3 {
            if home.hasFocus { break }
            remote.press(.menu)
            if focused(home, timeout: 2) { break }
        }
        XCTAssertTrue(focused(home, timeout: 8))
        remote.press(.down)
        let movies = app.buttons["ntv.navigation.5"]
        XCTAssertTrue(focused(movies, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.catalog.movie.heading"].waitForExistence(timeout: 15))
        let firstMovie = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).firstMatch
        XCTAssertTrue(firstMovie.waitForExistence(timeout: 80), "Films should load real movie metadata.")
        XCTAssertEqual(app.staticTexts["ntv.catalog.movie.heading"].frame.minX, pageEdge, accuracy: 2,
                       "Beside the left menu, Films starts on the same edge as Home.")
        let focusedMovie = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.poster.movie.")).firstMatch
        for _ in 0..<4 {
            if focusedMovie.exists { break }
            remote.press(.down)
            if focusedMovie.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(focusedMovie.exists, "The movie posters must remain reachable while the drawer is closed.")
        let initialMovieID = focusedMovie.identifier
        XCTAssertTrue(backdropMatches(app, identifier: "ntv.catalog.movie.backdrop",
                                      contentID: String(initialMovieID.dropFirst("ntv.poster.movie.".count))))
        remote.press(.right)
        XCTAssertTrue(focusedMovie.waitForExistence(timeout: 5))
        XCTAssertNotEqual(focusedMovie.identifier, initialMovieID, "Right must select another movie without opening details.")
        XCTAssertTrue(backdropMatches(app, identifier: "ntv.catalog.movie.backdrop",
                                      contentID: String(focusedMovie.identifier.dropFirst("ntv.poster.movie.".count))))
        remote.press(.left)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ AND hasFocus == true", initialMovieID)).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(backdropMatches(app, identifier: "ntv.catalog.movie.backdrop",
                                      contentID: String(initialMovieID.dropFirst("ntv.poster.movie.".count))),
                      "Returning left must restore this movie's backdrop, never a stale pending title.")
        // The same title can occur in several category rows. Only one button
        // holds focus, so this query identifies the selected copy unambiguously.
        let selectedPoster = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND hasFocus == true", focusedMovie.identifier)).firstMatch
        XCTAssertTrue(app.staticTexts["ntv.spotlight.title"].exists)
        XCTAssertFalse(app.staticTexts["ntv.catalog.band.title"].exists,
                       "On the first shelf the presentation already names the title: the band must not repeat it.")
        capture("ntv-films-real-catalog")
        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["ntv.detail.screen"].firstMatch.waitForExistence(timeout: 30),
                      "Selecting a poster must open the existing detail screen.")
        let artwork = app.descendants(matching: .any)["ntv.detail.artwork"].firstMatch
        XCTAssertTrue(artwork.waitForExistence(timeout: 5))
        let firstArtworkFrame = artwork.frame
        XCTAssertEqual(firstArtworkFrame.height, app.windows.firstMatch.frame.height, accuracy: 2,
                       "A detail must have a full-screen image immediately, before late metadata.")
        capture("ntv-detail-first-viewport")
        capture("ntv-film-detail")
        let play = app.buttons["ntv.detail.play"]
        XCTAssertTrue(focused(play, timeout: 8), "The existing Play control must keep opening focus.")
        XCTAssertEqual(play.label, "Regarder")
        let openingPlayFrame = play.frame
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(artwork.frame, firstArtworkFrame, "The hidden top menu must never resize the detail background.")
        XCTAssertEqual(play.frame.minY, openingPlayFrame.minY, accuracy: 2,
                       "Late metadata must not move the focused action or recenter the page.")
        capture("ntv-detail-settled")
        assertDetailHeaderHierarchy(app)
        let sources = app.buttons["ntv.detail.sources"]
        remote.press(.right)
        XCTAssertTrue(focused(sources, timeout: 5), "Sources must be directly reachable beside Play.")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.sources.heading"].waitForExistence(timeout: 15))
        let openAddons = app.buttons["ntv.sources.addons"]
        XCTAssertTrue(openAddons.waitForExistence(timeout: 60), "With no stream addon installed, offer a real route to Addons.")
        XCTAssertTrue(app.descendants(matching: .any)["ntv.sources.empty"].firstMatch.exists)
        capture("ntv-sources-empty-recovery")
        let retry = app.buttons["ntv.sources.retry"]
        XCTAssertTrue(focused(retry, timeout: 5), "The empty source page must open on its recovery action.")
        XCTAssertGreaterThan(openAddons.frame.minX, retry.frame.maxX,
                             "Addons must sit to the right of Retry in the compact empty state.")
        XCTAssertEqual(openAddons.frame.midY, retry.frame.midY, accuracy: 2)
        remote.press(.right)
        XCTAssertTrue(focused(openAddons, timeout: 5), "Right from Retry must reach the adjacent Addons action.")
        XCTAssertTrue(openAddons.hasFocus)
        capture("ntv-sources-empty-addons-focus")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.addons.heading"].waitForExistence(timeout: 15))
        remote.press(.menu)
        XCTAssertTrue(focused(app.buttons["ntv.navigation.7"], timeout: 8))
        // Addons are another tab: the Films stack must retain its source page.
        for _ in 0..<8 {
            if movies.hasFocus { break }
            remote.press(.up)
            if focused(movies, timeout: 1) { break }
        }
        XCTAssertTrue(movies.hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.sources.heading"].waitForExistence(timeout: 15))
        remote.press(.menu)
        XCTAssertTrue(app.buttons["ntv.detail.sources"].waitForExistence(timeout: 15))
        capture("ntv-detail-return-from-sources")
        remote.press(.menu)
        XCTAssertTrue(app.staticTexts["ntv.catalog.movie.heading"].waitForExistence(timeout: 15))
        XCTAssertTrue(selectedPoster.waitForExistence(timeout: 8), "Returning from details should restore focus to the selected movie.")
        // Back from a later poster first returns to the grid's start; Back
        // from that start then opens the rail, matching the upstream behavior.
        for _ in 0..<3 {
            if movies.hasFocus { break }
            remote.press(.menu)
            if focused(movies, timeout: 2) { break }
        }
        XCTAssertTrue(focused(movies, timeout: 8))
        remote.press(.down)
        let series = app.buttons["ntv.navigation.6"]
        XCTAssertTrue(focused(series, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.catalog.series.heading"].waitForExistence(timeout: 15))
        let firstSeries = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "ntv.poster.series.")).firstMatch
        XCTAssertTrue(firstSeries.waitForExistence(timeout: 80), "Séries should load real series metadata.")
        XCTAssertFalse(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "ntv.poster.movie.")).firstMatch.exists,
                       "The Séries page must not contain movie posters.")
        capture("ntv-series-real-catalog")
        let focusedSeries = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.poster.series.")).firstMatch
        for _ in 0..<4 {
            if focusedSeries.exists { break }
            remote.press(.down)
            if focusedSeries.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(focusedSeries.exists)
        XCTAssertTrue(backdropMatches(app, identifier: "ntv.catalog.series.backdrop",
                                      contentID: String(focusedSeries.identifier.dropFirst("ntv.poster.series.".count))))
        capture("ntv-series-focus-backdrop")
        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["ntv.detail.screen"].firstMatch.waitForExistence(timeout: 30))
        XCTAssertTrue(focused(play, timeout: 8), "A series must share the movie detail's opening Play focus.")
        let openingSeriesPlayFrame = play.frame
        assertDetailHeaderHierarchy(app)
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(play.frame.minY, openingSeriesPlayFrame.minY, accuracy: 2,
                       "Loading episodes and credits must not move the series actions.")
        capture("ntv-series-detail-hierarchy")
        remote.press(.menu)
        XCTAssertTrue(app.staticTexts["ntv.catalog.series.heading"].waitForExistence(timeout: 15))
        for _ in 0..<3 {
            if series.hasFocus { break }
            remote.press(.menu)
            if focused(series, timeout: 2) { break }
        }
        XCTAssertTrue(focused(series, timeout: 8))
        app.terminate()
        exerciseSourcesLayoutFixture()
    }

    private func assertDetailHeaderHierarchy(_ app: XCUIApplication) {
        let title = app.descendants(matching: .any)["ntv.detail.title"].firstMatch
        let metadata = app.descendants(matching: .any)["ntv.detail.metadata"].firstMatch
        let synopsis = app.buttons["ntv.detail.synopsis"]
        let play = app.buttons["ntv.detail.play"]
        XCTAssertTrue(app.descendants(matching: .any)["ntv.seanime.detail.header"].firstMatch.exists)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(metadata.waitForExistence(timeout: 5))
        XCTAssertTrue(synopsis.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(title.frame.maxY, metadata.frame.minY)
        XCTAssertLessThanOrEqual(metadata.frame.maxY, synopsis.frame.minY)
        XCTAssertLessThanOrEqual(synopsis.frame.maxY, play.frame.minY)
        XCTAssertEqual(title.frame.minX, metadata.frame.minX, accuracy: 2)
        XCTAssertEqual(metadata.frame.minX, synopsis.frame.minX, accuracy: 2)
    }

    private func exerciseSourcesLayoutFixture() {
        let app = XCUIApplication()
        app.launchArguments = ["-homeDemo", "-ntvRowLayoutFixture", "-ntvSourcesLayoutFixture"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["ntv.home.heading"].waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        let firstShelfFocus = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true",
            "ntv.home.poster.movie.fixture.row.0.item.")).firstMatch
        for _ in 0..<6 {
            if firstShelfFocus.exists { break }
            remote.press(.down)
        }
        XCTAssertTrue(firstShelfFocus.waitForExistence(timeout: 8))
        let firstPoster = app.buttons["ntv.home.poster.movie.fixture.row.0.item.0"]
        for _ in 0..<24 {
            if firstPoster.hasFocus { break }
            remote.press(.left)
        }
        XCTAssertTrue(focused(firstPoster, timeout: 8))
        remote.press(.right)
        XCTAssertTrue(focused(app.buttons["ntv.home.poster.movie.fixture.row.0.item.1"], timeout: 8))
        remote.press(.select)
        let play = app.buttons["ntv.detail.play"]
        XCTAssertTrue(focused(play, timeout: 8))
        assertDetailHeaderHierarchy(app)
        let sources = app.buttons["ntv.detail.sources"]
        remote.press(.right)
        XCTAssertTrue(focused(sources, timeout: 5))
        remote.press(.select)

        XCTAssertTrue(app.staticTexts["ntv.sources.heading"].waitForExistence(timeout: 15))
        let context = app.descendants(matching: .any)["ntv.sources.context"].firstMatch
        let choices = app.descendants(matching: .any)["ntv.sources.choices"].firstMatch
        let rows = app.buttons.matching(identifier: "ntv.sources.row")
        XCTAssertTrue(focused(rows.firstMatch, timeout: 8))
        XCTAssertTrue(context.exists && choices.exists)
        XCTAssertLessThan(context.frame.maxX, choices.frame.minX)
        XCTAssertLessThan(context.frame.width, choices.frame.width)
        XCTAssertTrue(app.staticTexts["3 sources"].exists, "The link without a quality is hidden and not counted.")
        let screen = app.windows.firstMatch.frame
        XCTAssertLessThanOrEqual(rows.firstMatch.frame.maxX, screen.maxX - 20)
        XCTAssertLessThan(rows.firstMatch.frame.height, screen.height / 2)
        capture("ntv-sources-quality-layout")

        remote.press(.down)
        XCTAssertTrue(focused(rows.element(boundBy: 1), timeout: 5))
        remote.press(.up)
        XCTAssertTrue(focused(rows.firstMatch, timeout: 5), "Up must return to the preceding source.")
        for index in 1..<3 {
            remote.press(.down)
            XCTAssertTrue(focused(rows.element(boundBy: index), timeout: 5))
        }
        // The fixture's fourth link gives no quality: hidden at the owner's
        // request while others give one (6 Dec 2026).
        XCTAssertEqual(rows.count, 3)
        let qualities = app.staticTexts.matching(identifier: "ntv.sources.quality").allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(Set(qualities), Set(["1080p", "720p"]))
        XCTAssertFalse(app.staticTexts["Qualité non précisée"].exists)
        capture("ntv-sources-quality-last-focus")
        for index in (0..<2).reversed() {
            remote.press(.up)
            XCTAssertTrue(focused(rows.element(boundBy: index), timeout: 5))
        }
        remote.press(.up)
        let focusedFilter = app.buttons.matching(NSPredicate(
            format: "hasFocus == true AND label IN %@", ["Tous", "Démonstration", "Source sans résultat"])).firstMatch
        XCTAssertTrue(focusedFilter.waitForExistence(timeout: 5), "Up from the list must reach an addon filter.")
        let emptyFilter = app.buttons["Source sans résultat"]
        for _ in 0..<3 {
            if emptyFilter.hasFocus { break }
            remote.press(.right)
        }
        XCTAssertTrue(focused(emptyFilter, timeout: 5))
        // Select only filters: the example.invalid source rows are never activated.
        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["ntv.sources.status"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(rows.firstMatch.exists)
        XCTAssertTrue(focused(emptyFilter, timeout: 5), "Filtering must not steal focus from the selected chip.")
        let retry = app.buttons["ntv.sources.retry"]
        XCTAssertTrue(retry.exists)
        XCTAssertTrue(app.buttons["ntv.sources.addons"].exists)
        remote.press(.down)
        XCTAssertTrue(focused(retry, timeout: 5), "The filtered empty state must retain a focusable recovery action.")
        capture("ntv-sources-empty-addon-filter")
        remote.press(.up)
        XCTAssertTrue(focusedFilter.waitForExistence(timeout: 5))
        let allFilter = app.buttons["Tous"]
        for _ in 0..<3 {
            if allFilter.hasFocus { break }
            remote.press(.left)
        }
        XCTAssertTrue(focused(allFilter, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(focused(allFilter, timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["ntv.sources.status"].firstMatch.exists)
        remote.press(.down)
        XCTAssertTrue(focused(rows.firstMatch, timeout: 5))
        capture("ntv-sources-all-restored")
        remote.press(.menu)
        XCTAssertTrue(sources.waitForExistence(timeout: 8), "Back must return to the same detail without starting a source.")
        XCTAssertFalse(app.staticTexts["ntv.sources.heading"].exists)
        capture("ntv-sources-fixture-back-to-detail")
    }

    func testAddonsQRAndEnabledStatePersistence() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-settingsTabDemo"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "0"
        app.launchEnvironment["MTL_SHADER_VALIDATION"] = "0"
        app.launch()
        openAddonsFromSettings(app)

        let remote = XCUIRemote.shared
        let phone = app.buttons["ntv.addons.phone"]
        XCTAssertTrue(focused(phone, timeout: 8))
        remote.press(.select)
        let address = app.staticTexts["ntv.addons.phone.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 20), "The real LAN server must provide an address for the QR.")
        XCTAssertTrue(address.label.hasPrefix("http://"))
        XCTAssertTrue(app.descendants(matching: .any)["ntv.addons.phone.qr"].firstMatch.exists)
        capture("ntv-addons-phone-qr")
        remote.press(.menu)
        XCTAssertTrue(app.staticTexts["ntv.addons.heading"].waitForExistence(timeout: 8))
        XCTAssertTrue(focused(phone, timeout: 5), "Closing QR must restore its button.")

        // Reopening exercises listener cleanup and restart, rather than a mock QR.
        remote.press(.select)
        XCTAssertTrue(address.waitForExistence(timeout: 20))
        remote.press(.menu)
        XCTAssertTrue(focused(phone, timeout: 5))
        let management = app.buttons["ntv.addons.manage"]
        remote.press(.right)
        XCTAssertTrue(focused(management, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["ntv.addons.manage.screen"].firstMatch.waitForExistence(timeout: 10))
        remote.press(.menu)
        XCTAssertTrue(app.staticTexts["ntv.addons.heading"].waitForExistence(timeout: 8))
        XCTAssertTrue(focused(management, timeout: 5))

        // Export: a warning comes before the codes, which may carry service keys.
        let export = app.buttons["ntv.addons.export"]
        let code = app.descendants(matching: .any)["ntv.addons.export.code"].firstMatch
        remote.press(.right)
        XCTAssertTrue(focused(export, timeout: 5))
        remote.press(.select)
        XCTAssertTrue(focused(app.buttons["ntv.addons.export.reveal"], timeout: 8), "The warning comes first, its button focused.")
        XCTAssertFalse(code.exists, "No code before the warning is accepted.")
        capture("ntv-addons-export-warning")
        remote.press(.select)
        XCTAssertTrue(code.waitForExistence(timeout: 8))
        XCTAssertTrue(focused(app.buttons["ntv.addons.export.done"], timeout: 5))
        capture("ntv-addons-export-code")
        remote.press(.menu)
        XCTAssertTrue(app.staticTexts["ntv.addons.heading"].waitForExistence(timeout: 8))
        XCTAssertTrue(focused(export, timeout: 5), "Closing the export must restore its button.")
        remote.press(.left)
        XCTAssertTrue(focused(management, timeout: 5))

        let focusedRow = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true", "ntv.addon.row.")).firstMatch
        for _ in 0..<4 {
            if focusedRow.exists { break }
            remote.press(.down)
        }
        XCTAssertTrue(focusedRow.exists)
        let rowID = focusedRow.identifier
        let row = app.buttons[rowID]
        let originalState = row.value as? String
        XCTAssertTrue(originalState == "Activé" || originalState == "Désactivé")
        remote.press(.select)
        let changedState = originalState == "Activé" ? "Désactivé" : "Activé"
        XCTAssertEqual(row.value as? String, changedState)
        app.terminate()

        app.launch()
        openAddonsFromSettings(app)
        let restoredRow = app.buttons[rowID]
        XCTAssertTrue(restoredRow.waitForExistence(timeout: 8))
        XCTAssertEqual(restoredRow.value as? String, changedState, "Addon state must survive relaunch through the original store.")
        for _ in 0..<4 {
            if restoredRow.hasFocus { break }
            remote.press(.down)
        }
        XCTAssertTrue(restoredRow.hasFocus)
        remote.press(.select)
        XCTAssertEqual(restoredRow.value as? String, originalState)
        capture("ntv-addons-installed")

        // A destructive item kept this menu from opening at all: an addon could
        // be neither moved nor removed. Row 0 is Cinemeta, which stays.
        let removable = app.buttons["ntv.addon.row.1"]
        remote.press(.down)
        XCTAssertTrue(focused(removable, timeout: 5))
        let heldState = removable.value as? String
        remote.press(.select, forDuration: 1.5)
        let remove = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Retirer")).firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 8), "Holding Select must open the addon's menu.")
        capture("ntv-addons-hold-menu")
        remote.press(.menu)
        XCTAssertTrue(focused(removable, timeout: 8), "Closing the menu must give its row back.")
        XCTAssertEqual(removable.value as? String, heldState, "Holding must not switch the addon off.")
        remote.press(.menu)
        XCTAssertTrue(focused(app.buttons["ntv.navigation.7"], timeout: 5))
        capture("ntv-addons-sidebar-restored")
        app.terminate()
    }

    private func openAddonsFromSettings(_ app: XCUIApplication) {
        let settings = app.buttons["ntv.navigation.3"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        let remote = XCUIRemote.shared
        for _ in 0..<3 {
            if settings.hasFocus { break }
            remote.press(.menu)
            if focused(settings, timeout: 3) { break }
        }
        XCTAssertTrue(settings.hasFocus)
        remote.press(.up)
        XCTAssertTrue(focused(app.buttons["ntv.navigation.7"], timeout: 5))
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["ntv.addons.heading"].waitForExistence(timeout: 10))
    }

    /// Compare settled native focus geometry, never one intermediate platter
    /// animation frame against a fully raised poster. Keep the 2pt assertion.
    private func settledFrame(_ element: XCUIElement, timeout: TimeInterval = 5) -> CGRect {
        let deadline = Date().addingTimeInterval(timeout)
        var previous = element.frame
        var stableSamples = 0
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
            let current = element.frame
            let unchanged = abs(current.minX - previous.minX) < 0.5 &&
                abs(current.minY - previous.minY) < 0.5 &&
                abs(current.width - previous.width) < 0.5 &&
                abs(current.height - previous.height) < 0.5
            stableSamples = unchanged ? stableSamples + 1 : 0
            previous = current
            if stableSamples >= 3 { return current }
        }
        XCTFail("Native focus geometry did not settle within the deadline.")
        return previous
    }

    /// From the first shelf, Up lands on See details when recommendations exist
    /// (build 58), and one more Up reaches Categories.
    private func reachCategories(_ app: XCUIApplication, type: String) -> Bool {
        let remote = XCUIRemote.shared
        let categories = app.buttons["ntv.catalog.\(type).openCategories"]
        let feature = app.buttons["ntv.catalog.\(type).spotlight"]
        remote.press(.up)
        if focused(categories, timeout: 3) { return true }
        guard feature.hasFocus else { return false }
        remote.press(.up)
        return focused(categories, timeout: 8)
    }

    private func focused(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hasFocus == true"), object: element
        )
        let completed = XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
        if !completed {
            capture("ntv-focus-failure")
            let hierarchy = XCTAttachment(string: XCUIApplication().debugDescription)
            hierarchy.name = "ntv-focus-failure-hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        return completed
    }

    private func backdropMatches(_ app: XCUIApplication, identifier: String, contentID: String) -> Bool {
        let backdrop = app.descendants(matching: .any)[identifier].firstMatch
        guard !contentID.isEmpty, backdrop.waitForExistence(timeout: 8) else { return false }
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", contentID), object: backdrop
        )], timeout: 8) == .completed
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
