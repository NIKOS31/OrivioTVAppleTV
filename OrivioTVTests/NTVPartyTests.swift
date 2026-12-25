import XCTest
@testable import OrivioTV

/// The rules every nTV must share for a party to hold together.
@MainActor
final class NTVPartyTests: XCTestCase {
    private func playback(seq: Int64 = 1, by member: String? = "a", paused: Bool = false, at position: Int64 = 10_000,
                          rate: Float = 1, sent: Int64 = 1_000, waiting: Bool = false) -> NTVPartyPlayback {
        NTVPartyPlayback(seq: seq, memberID: member, paused: paused, positionMs: position, rate: rate,
                         at: sent, mediaKey: nil, waiting: waiting)
    }

    private func party(hostOnly: Bool = false, me: String = "a") throws -> NTVActiveParty {
        let json = """
        {"party":{"id":"p","code":"K7PQ4M","host_member_id":"a","host_only":\(hostOnly),"max_members":6,"playback":null,
        "media":{"type":"movie","meta_id":"tt1","meta_type":"movie","title":"Film","source":{"name":"4K Dolby Vision"}}},
        "members":[{"id":"a","display_name":"Alex"},{"id":"b","display_name":"Camille","avatar_color":"#112233"}],
        "member_id":"\(me)","server_time_ms":1766650000000}
        """
        return try XCTUnwrap(NTVActiveParty(JSONDecoder().decode(NTVPartySnapshot.self, from: Data(json.utf8))))
    }

    func testThePartyIsAboutTheTitleNeverTheVersion() throws {
        XCTAssertEqual(NTVPartyMedia.key(type: "Series", id: "tt1", season: 2, episode: 5), "series|tt1|2|5")
        XCTAssertEqual(try party().media.key, "movie|tt1||", "The host's own 4K source must not be part of the key.")
        let movie = NTVPartyMedia(type: "movie", metaID: "tmdb:603", metaType: "movie", title: "Matrix")
        XCTAssertTrue(movie.isSameTitle(id: "tt0133093", title: "MATRIX", season: nil, episode: nil))
        XCTAssertFalse(movie.isSameTitle(id: "tmdb:604", title: "Matrix", season: nil, episode: nil), "Same kind of id: the id decides.")
        XCTAssertFalse(movie.isSameTitle(id: "tt0133093", title: "", season: nil, episode: nil))
        XCTAssertFalse(movie.isSameTitle(id: "tmdb:603", title: "Matrix", season: 1, episode: 1))
    }

    /// Fire TV and Windows leave out what has its default value.
    func testMessagesFromTheOtherAppsAreRead() throws {
        let state = try JSONDecoder().decode(NTVPartyPlayback.self, from: Data("""
        {"seq":4,"member_id":"b","paused":false,"position_ms":125000,"at":1766650000000,"media_key":"movie|tt1||"}
        """.utf8))
        XCTAssertEqual(state.rate, 1)
        XCTAssertFalse(state.waiting)
        XCTAssertEqual(state.positionMs, 125_000)
        let status = try JSONDecoder().decode(NTVPartyPresence.self, from: Data(#"{"member_id":"b"}"#.utf8))
        XCTAssertEqual(status.status, .browsing)
        let later = try JSONDecoder().decode(NTVPartyPresence.self, from: Data(#"{"member_id":"b","status":"dancing"}"#.utf8))
        XCTAssertEqual(later.status, .browsing, "A status from a newer app must not break the party.")
        let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(playback(waiting: true))) as? [String: Any]
        XCTAssertEqual(Set(sent?.keys.map { $0 } ?? []), ["seq", "member_id", "paused", "position_ms", "rate", "at", "waiting"])
    }

    func testTheCommonPositionMovesOnlyWhilePlaying() {
        XCTAssertEqual(NTVPartySync.expectedMs(playback(), nowMs: 4_000), 13_000)
        XCTAssertEqual(NTVPartySync.expectedMs(playback(paused: true), nowMs: 4_000), 10_000)
        XCTAssertEqual(NTVPartySync.expectedMs(playback(rate: 1.5), nowMs: 5_000), 16_000)
        XCTAssertEqual(NTVPartySync.expectedMs(playback(), nowMs: 500), 10_000, "A message from the future does not rewind.")
        XCTAssertEqual(NTVPartySync.expectedMs(playback(), nowMs: 9_000_000, durationMs: 60_000), 60_000)
    }

    func testTwoMessagesAtOnceGiveTheSameWinnerEverywhere() {
        XCTAssertTrue(NTVPartySync.isNewer(playback(seq: 2), than: playback(seq: 1, by: "z")))
        XCTAssertTrue(NTVPartySync.isNewer(playback(by: "b"), than: playback(by: "a")))
        XCTAssertFalse(NTVPartySync.isNewer(playback(by: "a"), than: playback(by: "b")))
        XCTAssertFalse(NTVPartySync.isNewer(playback(), than: playback()))
    }

    func testSmallDriftsAreAbsorbedAndLargeOnesJump() {
        func fix(_ local: Int64, paused: Bool = false, nudging: Bool = false) -> NTVPartySync.Correction {
            NTVPartySync.correction(localMs: local, expectedMs: 10_000, playback: playback(paused: paused), nudging: nudging)
        }
        XCTAssertEqual(fix(10_200), .inSync)
        XCTAssertEqual(fix(10_200, nudging: true), .nudge(0.95), "Once started, a correction goes on to 80 ms.")
        XCTAssertEqual(fix(9_600), .nudge(1.05))
        XCTAssertEqual(fix(8_000), .seek(10_000))
        XCTAssertEqual(fix(10_400, paused: true), .inSync)
        XCTAssertEqual(fix(10_600, paused: true), .seek(10_000))
    }

    func testOneDeviceDecidesWhenToWait() throws {
        var room = try party(me: "b")
        XCTAssertEqual(NTVPartySync.coordinatorID(room), "b", "The host is offline: the next one takes over.")
        room.presence["a"] = NTVPartyPresence(memberID: "a", status: .ready, mediaKey: room.media.key)
        XCTAssertEqual(NTVPartySync.coordinatorID(room), "a")
        XCTAssertEqual(NTVPartySync.coordinatorID(try self.party(hostOnly: true, me: "b")), "a")
        XCTAssertFalse(try self.party(hostOnly: true, me: "b").canControl)
        XCTAssertTrue(try self.party(hostOnly: true, me: "a").canControl)
    }

    func testOnlyThoseLoadingThisTitleAreWaitedFor() throws {
        var room = try party()
        room.presence = [
            "a": NTVPartyPresence(memberID: "a", status: .ready, mediaKey: room.media.key),
            "b": NTVPartyPresence(memberID: "b", status: .buffering, mediaKey: room.media.key)
        ]
        XCTAssertEqual(NTVPartySync.waitingIDs(room, ignored: []), ["b"])
        XCTAssertEqual(NTVPartySync.waitingIDs(room, ignored: ["b"]), [])
        room.presence["b"]?.mediaKey = "movie|tt2||"
        XCTAssertEqual(NTVPartySync.waitingIDs(room, ignored: []), [])
    }

    func testCodesAreForgiving() throws {
        XCTAssertEqual(NTVPartySync.normalize(code: " k7p q4m "), "K7PQ4M")
        XCTAssertEqual(NTVPartySync.normalize(code: "K7PQ4MXX"), "K7PQ4M")
        XCTAssertEqual(try party().formattedCode, "K7P Q4M")
    }

    func testTheQuickestAnswerSetsTheClock() {
        var clock = NTVPartyClock()
        let now = NTVPartyClock.mark()
        clock.addSample(serverMs: 5_000_000, sentAt: now - 40, receivedAt: now)
        clock.addSample(serverMs: 9_000_000, sentAt: now - 900, receivedAt: now)
        XCTAssertLessThan(abs(clock.nowMs - 5_000_020), 1_000)
    }

    func testTheLiveChannelIsAlwaysEncrypted() throws {
        let url = try XCTUnwrap(NTVPartyChannel.address(base: "https://exemple.supabase.co", key: "sb_publishable_x"))
        XCTAssertEqual(url.scheme, "wss")
        XCTAssertEqual(url.path, "/realtime/v1/websocket")
        XCTAssertNil(NTVPartyChannel.address(base: "http://exemple.supabase.co", key: "k"))
        XCTAssertNil(NTVPartyChannel.address(base: "", key: ""))
    }

    /// The owner's bench has no base: nothing of this may show there.
    func testWithoutABaseNothingIsOffered() async {
        guard !OrivioConfig.isConfigured else { return }
        XCTAssertFalse(NTVPartyCenter.isAvailable)
        let problem = await NTVPartyCenter.shared.join(code: "K7PQ4M")
        XCTAssertNotNil(problem)
        XCTAssertNil(NTVPartyCenter.shared.party)
    }
}
