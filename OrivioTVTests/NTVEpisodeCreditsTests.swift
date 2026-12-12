import XCTest
@testable import OrivioTV

final class NTVEpisodeCreditsTests: XCTestCase {
    private func start(_ json: String, duration: Double = 3000) -> Double? {
        NTVEpisodeCredits.start(in: Data(json.utf8), duration: duration)
    }

    func testCreditsStartIsReadInSeconds() {
        XCTAssertEqual(start(#"{"intro":null,"outro":{"start_sec":2940.5,"end_sec":3000,"start_ms":2940500,"end_ms":3000000,"confidence":0.9},"post_credits":null}"#), 2940.5)
        XCTAssertEqual(start(#"{"outro":{"start_ms":2940500,"end_ms":null}}"#), 2940.5)
    }

    func testAnUntimedEpisodeKeepsTheFixedLead() {
        XCTAssertNil(start(#"{"intro":null,"recap":null,"outro":null,"post_credits":null,"no_outro":false}"#))
        XCTAssertNil(start(#"{"outro":{"end_ms":3000000}}"#))
        XCTAssertNil(start("<html></html>"))
    }

    func testATimeThatCannotBelongToThisFileIsRefused() {
        XCTAssertNil(start(#"{"outro":{"start_ms":1500000,"end_ms":1560000}}"#), "Mid-episode.")
        XCTAssertNil(start(#"{"outro":{"start_ms":3100000,"end_ms":3160000}}"#), "After the end.")
        XCTAssertNil(start(#"{"outro":{"start_ms":2940000,"end_ms":3100000}}"#), "Timed on a longer cut.")
        XCTAssertNil(start(#"{"outro":{"start_ms":2940000,"end_ms":3000000}}"#, duration: 0))
    }

    func testASceneAfterTheCreditsIsNeverCut() {
        XCTAssertNil(start(#"{"outro":{"start_ms":2800000,"end_ms":2900000},"post_credits":{"start_ms":2900000,"end_ms":2980000}}"#))
    }

    func testOnlyTheShowSeasonAndEpisodeAreSent() {
        let url = NTVEpisodeCredits.url(for: .init(imdbID: "tt0903747", season: 1, episode: 2))
        XCTAssertEqual(url?.absoluteString, "https://api.introdb.app/segments?imdb_id=tt0903747&season=1&episode=2")
        XCTAssertNil(NTVEpisodeCredits.url(for: .init(imdbID: "kitsu:12", season: 1, episode: 2)))
        XCTAssertNil(NTVEpisodeCredits.url(for: .init(imdbID: "tt0903747", season: 0, episode: 2)))
    }

    func testStoredSettingsWithoutTheKeyLookTheCreditsUp() throws {
        XCTAssertTrue(try JSONDecoder().decode(PlayerSettings.self, from: Data("{}".utf8)).creditsLookupEnabled)
        XCTAssertFalse(try JSONDecoder().decode(PlayerSettings.self,
                                                from: Data(#"{"creditsLookupEnabled":false}"#.utf8)).creditsLookupEnabled)
    }
}
