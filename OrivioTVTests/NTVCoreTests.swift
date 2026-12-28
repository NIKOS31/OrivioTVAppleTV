import XCTest
import UIKit
@testable import OrivioTV

final class NTVIPTVRoutingTests: XCTestCase {
    private func config(_ destinations: Set<NTVIPTVSection> = [.tv, .movie, .series],
                        playlist: String = "https://provider.example/get.php?username=demo&password=demo",
                        untyped: NTVIPTVSection = .tv) throws -> NTVIPTVConfiguration {
        try XCTUnwrap(NTVIPTVConfiguration(playlist: playlist, destinations: destinations, untyped: untyped))
    }

    func testCredentialsRequireTLSAndNeverEnterInternalAddonOrContentIDs() throws {
        for raw in ["http://provider.example/list.m3u", "file:///tmp/list.m3u", "https://user:pass@provider.example/list", "https://provider.example/list#secret"] {
            XCTAssertNil(NTVIPTVConfiguration(playlist: raw, destinations: [.movie], untyped: .movie))
        }
        let config = try config()
        let addon = try XCTUnwrap(config.catalogAddon)
        XCTAssertEqual(addon.manifestURL, "ntv-iptv://local")
        XCTAssertFalse(addon.manifestURL.contains("demo"))
        XCTAssertFalse(config.prefix.contains("demo"))
        XCTAssertEqual(Set(addon.manifest.catalogs?.map(\.type) ?? []), Set(["movie", "series"]))
        XCTAssertTrue(addon.handles(id: config.prefix + "movie.1"))
        XCTAssertNil(try self.config([.tv]).catalogAddon)
        XCTAssertNil(try self.config([]).catalogAddon)
    }

    func testProviderURLKeepsSubpathsAndEncodesCredentialsInQueryAndMediaSegments() throws {
        let url = try XCTUnwrap(LiveTVSettingsStore.providerPlaylistURL(server: "provider.example/service/", username: "u/+", password: "p +&/"))
        let config = try self.config(playlist: url)
        let api = try config.apiURL(action: "get_series_info", seriesID: "12")
        let query = try XCTUnwrap(URLComponents(url: api, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(api.path, "/service/player_api.php")
        XCTAssertEqual(query.first { $0.name == "username" }?.value, "u/+")
        XCTAssertEqual(query.first { $0.name == "password" }?.value, "p +&/")
        let media = try XCTUnwrap(config.mediaURL(section: .movie, id: "12", ext: "MKV"))
        XCTAssertTrue(media.hasSuffix("/movie/u%2F%2B/p%20%2B%26%2F/12.mkv"))
        XCTAssertNil(config.mediaURL(section: .movie, id: "../12", ext: "mkv"))
        XCTAssertNil(config.mediaURL(section: .movie, id: "12", ext: "mkv/../../"))
        XCTAssertNil(config.mediaURL(section: .tv, id: "12", ext: "ts"))
        XCTAssertThrowsError(try config.apiURL(action: "delete_user"))
        XCTAssertThrowsError(try config.apiURL(action: "get_series_info", seriesID: "١٢"))
        let endpoint = try XCTUnwrap(LiveTVSettingsStore.providerPlaylistURL(server: "https://provider.example/service/get.php", username: "demo", password: "demo"))
        XCTAssertEqual(URL(string: endpoint)?.path, "/service/get.php")
        XCTAssertNil(LiveTVSettingsStore.providerPlaylistURL(server: "http://provider.example", username: "demo", password: "demo"))
        XCTAssertNil(LiveTVSettingsStore.providerPlaylistURL(server: "https://provider.example/?token=x", username: "demo", password: "demo"))
    }

    func testM3UTypesAreExplicitOrPathBasedAndUntypedLinksHaveOneFallback() throws {
        let text = """
        #EXTM3U
        #EXTINF:-1 media-type="movie",Film
        https://provider.example/plain/1
        #EXTINF:-1 tvg-type="series",Show S01E01
        https://provider.example/plain/2
        #EXTINF:-1,Live
        https://provider.example/live/movie/demo/3.ts
        #EXTINF:-1,Unknown
        https://provider.example/plain/4
        """
        let channels = M3UService.parse(text)
        let config = try self.config(playlist: "https://provider.example/list.m3u", untyped: .movie)
        XCTAssertEqual(channels.count, 4)
        XCTAssertEqual(channels.map { config.section(for: $0) }, [.movie, .series, .tv, .movie])
        XCTAssertNil(channels[3].declaredSection, "The previous entry's declaration must not leak.")
    }

    func testXtreamMoviesAreSearchablePaginatedAndResolvedWithoutAnotherProvider() async throws {
        let rows = (0..<105).map { ["stream_id": String($0), "name": "Film \($0)", "container_extension": "mkv"] }
        let data = try JSONSerialization.data(withJSONObject: rows + [rows[0]])
        let config = try self.config()
        let service = NTVIPTVCatalogService { url in
            XCTAssertTrue(url.absoluteString.contains("action=get_vod_streams"))
            return data
        }
        let page = try await service.catalog(config: config, type: "movie", search: nil, skip: nil)
        let next = try await service.catalog(config: config, type: "movie", search: nil, skip: 100)
        let search = try await service.catalog(config: config, type: "movie", search: "Film 104", skip: nil)
        XCTAssertEqual(page.count, 100)
        XCTAssertEqual(next.count, 5)
        XCTAssertEqual(search.map(\.id), [config.prefix + "movie.104"])
        let streams = try await service.streams(config: config, type: "movie", id: search[0].id)
        XCTAssertEqual(streams.first?.url, "https://provider.example/movie/demo/demo/104.mkv")
    }

    func testDisabledDestinationMakesNoProviderRequest() async throws {
        let service = NTVIPTVCatalogService { _ in XCTFail("A disabled section must not fetch."); return Data() }
        let results = try await service.catalog(config: config([.tv]), type: "movie", search: nil, skip: nil)
        XCTAssertTrue(results.isEmpty)
    }

    func testXtreamEpisodesUseDeclaredSeasonAndEpisodeAndSortBeforePlayback() async throws {
        let list = Data(#"[{"series_id":7,"name":"Show","cover":"https://images.example/show.jpg"}]"#.utf8)
        let info = Data(#"{"episodes":{"2":[{"id":"72","episode_num":2,"title":"Second","container_extension":"mkv"},{"id":"71","episode_num":1,"title":"First","container_extension":"mp4"},{"id":"71","episode_num":1},{"id":"73","title":"No number"}]}}"#.utf8)
        let service = NTVIPTVCatalogService { url in url.query?.contains("get_series_info") == true ? info : list }
        let config = try config()
        let meta = try await service.meta(config: config, type: "series", id: config.prefix + "series.7")
        XCTAssertEqual(meta.videos?.map(\.episode), [1, 2])
        XCTAssertEqual(meta.videos?.map(\.season), [2, 2])
        let episode = try XCTUnwrap(meta.videos?.first)
        let streams = try await service.streams(config: config, type: "series", id: episode.id)
        XCTAssertEqual(streams.first?.url, "https://provider.example/series/demo/demo/71.mp4")
    }

    func testXtreamFlatEpisodeVariantKeepsOnlyUsableEntries() async throws {
        let list = Data(#"[{"series_id":"1","name":"Show"}]"#.utf8)
        let info = Data(#"{"episodes":[{"id":11,"season":1,"episode_num":1},{"id":12,"episode_num":2},{"id":13,"season":1,"episode_num":3,"container_extension":"exe"}]}"#.utf8)
        let service = NTVIPTVCatalogService { url in url.query?.contains("get_series_info") == true ? info : list }
        let config = try config()
        let meta = try await service.meta(config: config, type: "series", id: config.prefix + "series.1")
        XCTAssertEqual(meta.videos?.count, 1)
        XCTAssertEqual(meta.videos?.first?.episode, 1)
    }

    func testM3USeriesGroupOnlyExplicitEpisodeNumbersAndRetainPlaybackHeaders() async throws {
        let text = """
        #EXTM3U
        #EXTINF:-1 media-type="series",Show S01E02
        https://provider.example/series/two.mkv
        #EXTINF:-1 media-type="series",Show S01E01
        #EXTVLCOPT:http-user-agent=nTV-test
        https://provider.example/series/one.mkv
        #EXTINF:-1 media-type="series",Show unknown
        https://provider.example/series/unknown.mkv
        #EXTINF:-1 media-type="series",Show S01E03
        http://provider.example/series/cleartext.mkv
        """
        let service = NTVIPTVCatalogService { _ in Data(text.utf8) }
        let config = try self.config(playlist: "https://provider.example/list.m3u")
        let page = try await service.catalog(config: config, type: "series", search: nil, skip: nil)
        XCTAssertEqual(page.count, 1)
        let meta = try await service.meta(config: config, type: "series", id: page[0].id)
        XCTAssertEqual(meta.videos?.map(\.episode), [1, 2])
        let streams = try await service.streams(config: config, type: "series", id: XCTUnwrap(meta.videos?.first?.id))
        XCTAssertEqual(streams.first?.behaviorHints?.proxyHeaders?.request?["User-Agent"], "nTV-test")
    }

    func testM3UMovieRoutingExcludesTVUnsafeURLsAndUnsupportedDRM() async throws {
        let text = """
        #EXTM3U
        #EXTINF:-1 media-type="movie",Film
        https://provider.example/movie/1.mkv
        #EXTINF:-1 media-type="tv",Live
        https://provider.example/live/1.m3u8
        #EXTINF:-1 media-type="movie",Insecure
        http://provider.example/movie/2.mkv
        #EXTINF:-1 media-type="movie",DRM
        #KODIPROP:inputstream.adaptive.license_type=com.widevine.alpha
        https://provider.example/movie/3.mpd
        """
        let service = NTVIPTVCatalogService { _ in Data(text.utf8) }
        let page = try await service.catalog(config: config(playlist: "https://provider.example/list.m3u"), type: "movie", search: nil, skip: nil)
        XCTAssertEqual(page.map(\.name), ["Film"])
    }

    func testProviderFailuresAndHTMLAreErrorsRatherThanEmptyCatalogEvidence() async throws {
        for data in [Data("<html>Login</html>".utf8), Data(#"{"error":"denied"}"#.utf8)] {
            let service = NTVIPTVCatalogService { _ in data }
            do {
                _ = try await service.catalog(config: config(), type: "movie", search: nil, skip: nil)
                XCTFail("Malformed provider payload must fail.")
            } catch { XCTAssertFalse(error is CancellationError) }
        }
    }

    func testProviderCatalogCountIsBounded() async throws {
        let data = try JSONSerialization.data(withJSONObject: Array(repeating: ["stream_id": 1, "name": "Film"], count: 10_001))
        let service = NTVIPTVCatalogService { _ in data }
        do {
            _ = try await service.catalog(config: config(), type: "movie", search: nil, skip: nil)
            XCTFail("Oversized catalogs must fail.")
        } catch StremioAPIError.responseTooLarge { } catch { XCTFail("Unexpected error type.") }
    }

    func testAccountValidationAcceptsVODOnlyAccountsAndRejectsExpiredOrDeniedAccounts() async throws {
        let config = try config()
        let active = NTVIPTVCatalogService { url in
            XCTAssertNil(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "action" })
            return Data(#"{"user_info":{"auth":1,"status":"Active"}}"#.utf8)
        }
        try await active.validateAccount(config: config)
        for info in [#"{"auth":0,"status":"Active"}"#, #"{"auth":1,"status":"Expired"}"#] {
            let rejected = NTVIPTVCatalogService { _ in Data(("{\"user_info\":" + info + "}").utf8) }
            do { try await rejected.validateAccount(config: config); XCTFail("Account must be refused.") }
            catch StremioAPIError.invalidResponse { } catch { XCTFail("Unexpected error type.") }
        }
    }

    func testInternalIPTVIDsCannotFallThroughToAnExternalAddon() async throws {
        let config = try config()
        let addon = InstalledAddon(manifestURL: "https://external.example/manifest.json",
            manifest: AddonManifest(id: "external", name: "External", version: nil, description: nil, logo: nil, types: ["movie"], idPrefixes: nil, catalogs: nil, resources: [.simple("stream")]))
        XCTAssertFalse(addon.handles(id: config.prefix + "movie.1"))
        do {
            _ = try await StremioAPI.streams(addon: addon, type: "movie", id: config.prefix + "movie.1")
            XCTFail("Internal IDs must be rejected before network access.")
        } catch StremioAPIError.invalidResponse { } catch { XCTFail("Unexpected error type.") }
        let service = NTVIPTVCatalogService { _ in XCTFail("Foreign IDs must not fetch."); return Data() }
        do {
            _ = try await service.streams(config: config, type: "movie", id: "ntv.iptv.foreign.movie.1")
            XCTFail("A different source must not resolve.")
        } catch StremioAPIError.invalidResponse { } catch { XCTFail("Unexpected error type.") }
    }

    @MainActor
    func testRoutingChangesInvalidateSearchResultsButAnUnchangedRoutingDoesNot() {
        let model = SearchViewModel()
        model.updateSourceConfiguration("source-A.tv")
        model.query = "Film"
        let item = MetaItem(id: "local", type: "movie", name: "Film")
        model.results = [item]; model.trending = [item]
        model.updateSourceConfiguration("source-A.tv")
        XCTAssertEqual(model.results.map(\.id), ["local"])
        model.updateSourceConfiguration("source-A.movie")
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertTrue(model.trending.isEmpty)
        XCTAssertEqual(model.query, "Film")
    }

    func testAnOlderProviderResponseCannotReplaceTheNewSourcesCache() async throws {
        let started = expectation(description: "Old provider request is suspended")
        let probe = NTVIPTVDelayedReply(started: started)
        let service = NTVIPTVCatalogService { url in await probe.load(url) }
        let old = try config(playlist: "https://old.example/get.php?username=demo&password=demo")
        let new = try config(playlist: "https://new.example/get.php?username=demo&password=demo")
        let pending = Task { try await service.catalog(config: old, type: "movie", search: nil, skip: nil) }
        await fulfillment(of: [started], timeout: 2)
        let current = try await service.catalog(config: new, type: "movie", search: nil, skip: nil)
        await probe.finish()
        do { _ = try await pending.value; XCTFail("Stale source reply must be rejected.") }
        catch is CancellationError { } catch { XCTFail("Unexpected error type.") }
        XCTAssertTrue(current.first?.id.hasPrefix(new.prefix) == true)
        let repeated = try await service.catalog(config: new, type: "movie", search: nil, skip: nil)
        XCTAssertEqual(repeated.map(\.id), current.map(\.id))
    }
}

private actor NTVIPTVDelayedReply {
    private var pending: CheckedContinuation<Data, Never>?
    private let started: XCTestExpectation
    init(started: XCTestExpectation) { self.started = started }
    private let data = Data(#"[{"stream_id":1,"name":"Film"}]"#.utf8)
    func load(_ url: URL) async -> Data {
        if url.host == "old.example" { return await withCheckedContinuation { pending = $0; started.fulfill() } }
        return data
    }
    func finish() { pending?.resume(returning: data); pending = nil }
}

final class NTVCoreTests: XCTestCase {
    func testNuvioSeekBurstKeepsAnchorAcrossOldClockTicks() {
        var seek = NTVAccumulatedSeek()
        XCTAssertEqual(seek.append(10, position: 100, duration: 1000, at: 0), 110)
        XCTAssertEqual(seek.append(10, position: 101, duration: 1000, at: 0.3), 120,
                       "A decoder tick after the first batch cannot move the burst's anchor.")
        XCTAssertEqual(seek.append(10, position: 90, duration: 1000, at: 0.65), 130,
                       "A late clock from the previous seek cannot lose the third skip.")
        XCTAssertEqual(seek.target, 130)
    }

    func testNuvioSeekBurstReanchorsOnDirectionChangeAndExpiry() {
        var seek = NTVAccumulatedSeek()
        XCTAssertEqual(seek.append(10, position: 100, duration: 1000, at: 0), 110)
        XCTAssertEqual(seek.append(-10, position: 105, duration: 1000, at: 0.1), 95,
                       "Like Nuvio, reversing uses the current playback snapshot, not the previous target.")
        XCTAssertEqual(seek.append(-10, position: 106, duration: 1000, at: 0.2), 85)
        XCTAssertEqual(seek.append(-10, position: 200, duration: 1000, at: 1), 190,
                       "Eight hundred milliseconds without input ends the burst.")
    }

    func testNuvioSeekBurstClampsAndRejectsInvalidSamples() {
        var seek = NTVAccumulatedSeek()
        XCTAssertEqual(seek.append(10, position: 95, duration: 100, at: 0), 99)
        XCTAssertEqual(seek.append(-10, position: 5, duration: 100, at: 0.1), 0)
        XCTAssertNil(seek.append(.nan, position: 5, duration: 100, at: 0.2))
        XCTAssertNil(seek.append(10, position: .infinity, duration: 100, at: 0.2))
        XCTAssertNil(seek.append(10, position: 5, duration: .nan, at: 0.2))
        XCTAssertNil(seek.append(10, position: 5, duration: 100, at: .infinity))
        XCTAssertEqual(seek.target, 0, "Invalid input cannot replace the last valid target.")
        XCTAssertEqual(seek.append(.greatestFiniteMagnitude, position: 5, duration: 100, at: 0.3), 99)
        XCTAssertEqual(seek.append(.greatestFiniteMagnitude, position: 5, duration: 100, at: 0.4), 99)
    }

    func testNuvioSeekBurstResetDropsPreviousSourceTarget() {
        var seek = NTVAccumulatedSeek()
        _ = seek.append(10, position: 100, duration: 1000, at: 0)
        seek.reset()
        XCTAssertNil(seek.target)
        XCTAssertEqual(seek.append(10, position: 500, duration: 1000, at: 0.1), 510,
                       "A source change, explicit seek or scrub starts a fresh burst.")
    }

    @MainActor
    func testShortTouchPanDeliversInitialTranslationAndCancellation() {
        let input = TouchHostView()
        var active = true
        var sourceGeneration = 0
        var events: [String] = []
        var cancellations: [Bool] = []
        input.configure(isActive: { active }, sourceGeneration: { sourceGeneration }, onBegan: { events.append("begin") },
                        onMoved: { x, _ in events.append("move\(Int(x))") },
                        onEnded: { x, _, cancelled in
                            events.append("end\(Int(x))"); cancellations.append(cancelled)
                        })
        input.receivePan(state: .began, translation: .init(x: 40, y: 0))
        input.receivePan(state: .ended, translation: .init(x: 80, y: 0))
        XCTAssertEqual(events, ["begin", "move40", "end80"],
                       "A short pan with no .changed must still preview its initial movement before release.")
        XCTAssertEqual(cancellations, [false])
        events.removeAll()
        input.receivePan(state: .began, translation: .init(x: 40, y: 0))
        input.receivePan(state: .cancelled, translation: .init(x: 80, y: 0))
        XCTAssertEqual(events, ["begin", "move40", "end80"])
        XCTAssertEqual(cancellations, [false, true], "Cancellation must never turn the short pan into a commit.")
        input.receivePan(state: .began, translation: .init(x: 40, y: 0))
        input.removeRecognizers()
        XCTAssertEqual(cancellations, [false, true, true], "Detaching a window must also finish the accepted contact as cancelled.")
        input.receivePan(state: .began, translation: .init(x: 40, y: 0))
        active = false
        input.receivePan(state: .changed, translation: .init(x: 60, y: 0))
        input.removeRecognizers()
        XCTAssertEqual(cancellations, [false, true, true, true],
                       "Losing the gate before detaching still requires cancellation cleanup.")
        events.removeAll()
        active = true
        input.receivePan(state: .began, translation: .init(x: 12, y: 0))
        active = false
        sourceGeneration += 1
        active = true
        input.receivePan(state: .changed, translation: .init(x: 100, y: 0))
        input.receivePan(state: .ended, translation: .init(x: 100, y: 0))
        XCTAssertEqual(events, ["begin", "move12", "end100"],
                       "A source change must reject the old contact even without a sample while input was blocked.")
        XCTAssertEqual(cancellations, [false, true, true, true, true])
        events.removeAll()
        input.receivePan(state: .began, translation: .init(x: 40, y: 0))
        input.receivePan(state: .changed, translation: .init(x: 80, y: 0))
        input.receivePan(state: .ended, translation: .init(x: 100, y: 0))
        XCTAssertEqual(events, ["begin", "move40", "move80", "end100"])
        XCTAssertEqual(cancellations, [false, true, true, true, true, false],
                       "The next new contact on the new source must remain usable.")
        events.removeAll()
        input.receivePan(state: .began, translation: .init(x: 12, y: 0))
        active = false
        sourceGeneration += 1
        active = true
        input.receivePan(state: .ended, translation: .init(x: 100, y: 0))
        XCTAssertEqual(events, ["begin", "move12", "end100"])
        XCTAssertEqual(cancellations.last, true,
                       "A source change followed directly by release must cancel too.")
        events.removeAll()
        input.receivePan(state: .began, translation: .init(x: 40, y: 0))
        input.receivePan(state: .ended, translation: .init(x: 80, y: 0))
        XCTAssertEqual(events, ["begin", "move40", "end80"])
        XCTAssertEqual(cancellations, [false, true, true, true, true, false, true, false],
                       "Direct-release cancellation must not block the next contact either.")
    }

    func testSeanimeNavigationStartsOnTheLeftWithoutReplacingReferencePreferences() throws {
        let suite = "ntv.seanime.navigation.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reference = Data("reference-layout-with-top-menu".utf8)
        defaults.set(reference, forKey: "orivio.homecatalog.v1")
        XCTAssertEqual(NTVInterfaceVariant.navigation(profileID: 1, defaults: defaults), .left)
        NTVInterfaceVariant.saveNavigation(.top, profileID: 1, defaults: defaults)
        XCTAssertEqual(NTVInterfaceVariant.navigation(profileID: 1, defaults: defaults), .top)
        XCTAssertEqual(defaults.data(forKey: "orivio.homecatalog.v1"), reference,
                       "Trying the new interface must preserve the old layout for rollback.")
    }

    func testSeanimeNavigationChoiceDoesNotLeakAcrossProfiles() throws {
        let suite = "ntv.seanime.profiles.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        NTVInterfaceVariant.saveNavigation(.top, profileID: 1, defaults: defaults)
        XCTAssertEqual(NTVInterfaceVariant.navigation(profileID: 2, defaults: defaults), .left)
        NTVInterfaceVariant.saveNavigation(.left, profileID: 2, defaults: defaults)
        XCTAssertEqual(NTVInterfaceVariant.navigation(profileID: 1, defaults: defaults), .top)
        defaults.set("unknown-future-value", forKey: NTVInterfaceVariant.navigationKey(profileID: 2))
        XCTAssertEqual(NTVInterfaceVariant.navigation(profileID: 2, defaults: defaults), .left)
    }

    func testSourceStatusDoesNotConfuseHealthyEmptyPartialAndTotalOutages() {
        XCTAssertEqual(NTVSourceStatus.resolve(unreleased: false, requests: 2, failures: 0), .empty)
        XCTAssertEqual(NTVSourceStatus.resolve(unreleased: false, requests: 2, failures: 1), .incomplete)
        XCTAssertEqual(NTVSourceStatus.resolve(unreleased: false, requests: 2, failures: 2), .unavailable)
        // Two configurations with the same display name are still two requests.
        XCTAssertEqual(NTVSourceStatus.resolve(unreleased: false, requests: 3, failures: 2), .incomplete)
        XCTAssertEqual(NTVSourceStatus.resolve(unreleased: false, requests: 0, failures: 0), .noCompatibleAddon)
        XCTAssertEqual(NTVSourceStatus.resolve(unreleased: false, requests: 0, failures: 0, unavailableManifests: 1), .unavailable)
        XCTAssertEqual(NTVSourceStatus.resolve(unreleased: true, requests: 1, failures: 0), .unreleased)
        XCTAssertEqual(NTVSourceStatus.resolve(unreleased: false, requests: 1, failures: 0, filtered: true), .filtered)
    }

    func testSourceErrorReasonsNeverEchoURLsOrErrorUserInfo() {
        let privateURL = "https://example.invalid/config/test-credential/stream.json"
        let error = URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLStringErrorKey: privateURL,
            NSLocalizedDescriptionKey: "failed " + privateURL])
        XCTAssertEqual(StreamsViewModel.shortReason(for: error), "connexion à l’addon impossible")
        XCTAssertEqual(StreamsViewModel.shortReason(for: StremioAPIError.badURL(privateURL)), "adresse de l’addon invalide")
        XCTAssertEqual(StreamsViewModel.shortReason(for: URLError(.timedOut)), "délai de réponse dépassé")
        XCTAssertEqual(StreamsViewModel.shortReason(for: StremioAPIError.badResponse(403)), "accès refusé (HTTP 403)")
    }

    @MainActor
    func testUnreleasedSourceMessageUsesTheEpisodeDateBeforeTheSeriesPremiere() {
        let show = MetaItem(id: "show", type: "series", name: "Série", released: "2020-01-01T00:00:00Z")
        let episode = MetaVideo(id: "show:1:2", title: "Épisode", season: 1, episode: 2, released: "2999-01-01T00:00:00Z")
        XCTAssertEqual(StreamsViewModel(meta: show, video: episode).emptyStatus, .unreleased)
        let unknown = MetaItem(id: "unknown", type: "movie", name: "Date inconnue")
        XCTAssertNotEqual(StreamsViewModel(meta: unknown, video: nil).emptyStatus, .unreleased)
        let future = MetaItem(id: "future", type: "movie", name: "Film", released: "2999-01-01T00:00:00Z")
        XCTAssertEqual(StreamsViewModel(meta: future, video: nil).emptyStatus, .unreleased)
    }

    @MainActor
    func testRecentSearchesPersistPerProfileAndCanBeRemovedWithoutAffectingOthers() throws {
        let suite = "ntv.recent.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = NTVRecentSearches(defaults: defaults)
        history.record("  Silo  ", profile: 1)
        history.record("Le   voyage de Chihiro", profile: 1)
        history.record("silo", profile: 1)
        history.record("Frieren", profile: 2)
        XCTAssertEqual(NTVRecentSearches(defaults: defaults).queries(profile: 1), ["silo", "Le voyage de Chihiro"])
        XCTAssertEqual(history.queries(profile: 2), ["Frieren"])
        history.remove("SILO", profile: 1)
        XCTAssertEqual(history.queries(profile: 1), ["Le voyage de Chihiro"])
        history.clear(profile: 1)
        XCTAssertTrue(history.queries(profile: 1).isEmpty)
        XCTAssertEqual(history.queries(profile: 2), ["Frieren"])
        XCTAssertNil(defaults.object(forKey: "ntv.search.recent.v1"), "There must be no shared fallback across profiles.")
    }

    @MainActor
    func testRecentSearchesRejectSensitivePastesAndBoundStorage() throws {
        let suite = "ntv.recent.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = NTVRecentSearches(defaults: defaults)
        for input in ["https://example.invalid/private/config", "Bearer test-value", "api_key=test-value",
                      "person@example.invalid", String(repeating: "a", count: 40), "a", "ab\u{0000}cd"] {
            history.record(input, profile: 1)
        }
        XCTAssertTrue(history.queries(profile: 1).isEmpty)
        for number in 0..<20 { history.record("Film \(number)", profile: 1) }
        XCTAssertEqual(history.queries(profile: 1).count, NTVRecentSearches.limit)
        XCTAssertEqual(history.queries(profile: 1).first, "Film 19")
        XCTAssertEqual(NTVRecentSearches.title("Mr. Robot"), "Mr. Robot")
        defaults.set(Data(repeating: 0, count: 8193), forKey: ProfileScopedDefaults.key("ntv.search.recent.v1", 2))
        XCTAssertTrue(history.queries(profile: 2).isEmpty)
    }

    @MainActor
    func testResumeSuggestionIsOncePerProfileAndAnEmptyLoadDoesNotConsumeIt() throws {
        let suite = "ntv.resume.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = NTVResumeSuggestion(defaults: defaults)
        session.setMode(.latest, profile: 1)
        session.setMode(.latest, profile: 2)
        let now = Date(timeIntervalSince1970: 1_000_000)
        func row(_ id: String, position: Double = 180, duration: Double = 3600, date: Date? = nil) -> WatchProgress {
            WatchProgress(id: id, metaID: id, type: "movie", name: "Film", poster: nil,
                background: nil, logo: nil, season: nil, episode: nil, episodeTitle: nil,
                positionSeconds: position, durationSeconds: duration, updatedAt: date ?? now)
        }
        XCTAssertNil(session.claim(profile: 1, items: [], now: now))
        let rows = [row("older", date: now.addingTimeInterval(-100)), row("latest")]
        XCTAssertEqual(session.claim(profile: 1, items: rows, now: now)?.id, "latest")
        XCTAssertNil(session.claim(profile: 1, items: rows, now: now))
        XCTAssertEqual(session.claim(profile: 2, items: [row("other-profile")], now: now)?.id, "other-profile")
        XCTAssertNil(NTVResumeSuggestion.latest(in: [row("finished", position: 3500),
            row("next-up", position: 0), row("invalid", position: .nan),
            row("unknown", duration: .infinity), row("future", date: now.addingTimeInterval(120)),
            row("stale", date: now.addingTimeInterval(-31 * 86400))], now: now))
        XCTAssertEqual(NTVResumeSuggestion.latest(in: [row("a"), row("b")], now: now)?.id, "b")
    }

    @MainActor
    func testADeferredCatalogEntryCanBeClaimedOnlyOnceAcrossRemounts() {
        let router = ContentFocusRouter()
        let request = router.makeEntryRequest(in: "ntv.catalog.shelf.a")
        XCTAssertTrue(router.isPendingEntry(request))
        XCTAssertTrue(router.consumeEntry(request))
        XCTAssertFalse(router.isPendingEntry(request))
        XCTAssertFalse(router.consumeEntry(request), "Remounting with the same task ID must not replay an old category selection.")
    }

    @MainActor
    func testANewerCategoryRequestSurvivesAnOlderViewsCleanupAndClaim() {
        let router = ContentFocusRouter()
        let old = router.makeEntryRequest(in: "ntv.catalog.shelf.a")
        let current = router.makeEntryRequest(in: "ntv.catalog.shelf.b")
        router.cancelEntry(old)
        XCTAssertFalse(router.consumeEntry(old))
        XCTAssertTrue(router.isPendingEntry(current))
        XCTAssertTrue(router.consumeEntry(current))
    }

    @MainActor
    func testMovingWithinTheDestinationCancelsItsUnclaimedRestoration() {
        let router = ContentFocusRouter()
        let request = router.makeEntryRequest(in: "ntv.catalog.shelf.a")
        router.noteUserMovement(in: "ntv.catalog.shelf.a")
        XCTAssertFalse(router.consumeEntry(request), "A delayed detail return must yield to the viewer's next movement.")
    }

    @MainActor
    func testTheDepartingRowsLateCommandDoesNotInvalidateTheNewEntry() {
        let router = ContentFocusRouter()
        let request = router.makeEntryRequest(in: "ntv.catalog.shelf.b")
        router.noteUserMovement(in: "ntv.catalog.shelf.a")
        XCTAssertTrue(router.consumeEntry(request), "The command that caused a transfer may arrive after its failed-move notification.")
    }

    @MainActor
    func testEnteringAnotherRowInvalidatesAnUnclaimedCatalogRequest() {
        let router = ContentFocusRouter()
        let request = router.makeEntryRequest(in: "ntv.catalog.shelf.a")
        router.noteFocused(row: "ntv.catalog.shelf.b")
        XCTAssertFalse(router.consumeEntry(request), "A lazy row must not reclaim focus after native navigation has already moved elsewhere.")
    }

    @MainActor
    func testDetailRestorationSurvivesNativeFallbackButYieldsToMovementInAnyRow() {
        let router = ContentFocusRouter()
        let request = router.makeEntryRequest(in: "ntv.catalog.shelf.remembered", kind: .restoration)
        router.noteFocused(row: "ntv.catalog.shelf.nearby")
        XCTAssertTrue(router.hasPendingRestoration)
        XCTAssertTrue(router.isPendingEntry(request), "An automatic pop-transition fallback must not lose the remembered poster.")
        router.noteUserMovement(in: "ntv.catalog.shelf.nearby")
        XCTAssertFalse(router.hasPendingRestoration)
        XCTAssertFalse(router.consumeEntry(request), "A real command in the fallback row must prevent a later pull back.")
    }

    @MainActor
    func testNativeEntryIntoTheRequestedRowKeepsItsPendingRestoration() {
        let router = ContentFocusRouter()
        let request = router.makeEntryRequest(in: "ntv.catalog.shelf.a")
        router.noteFocused(row: "ntv.catalog.shelf.a")
        XCTAssertTrue(router.isPendingEntry(request))
        XCTAssertTrue(router.consumeEntry(request))
        router.land(in: "ntv.catalog.shelf.a", assign: {}, landed: { false })
        XCTAssertTrue(router.isLanding(in: "ntv.catalog.shelf.a"), "An explicit restoration owns the destination while the lazy poster mounts.")
        XCTAssertFalse(router.isLanding(in: "ntv.catalog.shelf.b"))
        router.cancelLanding()
        XCTAssertFalse(router.isLanding(in: "ntv.catalog.shelf.a"))
    }

    @MainActor
    func testUnmountingOrLeavingThePageInvalidatesAnUnclaimedEntry() {
        let router = ContentFocusRouter()
        let first = router.makeEntryRequest(in: "ntv.catalog.shelf.a")
        router.unregister("ntv.catalog.shelf.a")
        XCTAssertFalse(router.consumeEntry(first))
        let second = router.makeEntryRequest(in: "ntv.catalog.shelf.b")
        router.noteUserMovement()
        XCTAssertFalse(router.consumeEntry(second), "Opening a menu or changing page supersedes all pending catalog entry work.")
    }

    @MainActor
    func testCategoryHeaderHasDistinctFailedMoveOwnershipFromPosterShelves() {
        let router = ContentFocusRouter()
        router.noteFocused(row: "ntv.catalog.shelf.a")
        XCTAssertTrue(router.hasCatalogRowFocus)
        let pending = router.makeEntryRequest(in: "ntv.catalog.shelf.a", kind: .restoration)
        router.noteFocused(row: "ntv.catalog.movie.entry")
        XCTAssertFalse(router.hasCatalogRowFocus, "The Categories trigger must allow Up to reach the top navigation.")
        XCTAssertFalse(router.consumeEntry(pending), "Focusing Categories must invalidate a pending poster landing.")
        router.noteFocused(row: "fixture.row.0")
        XCTAssertFalse(router.hasCatalogRowFocus, "Home retains its existing native boundary routing.")
    }

    @MainActor
    func testLazyFocusLandingScrollsOnceAndOnlyRetriesFocus() async throws {
        let router = ContentFocusRouter()
        var scrolls = 0, assignments = 0
        let landed = expectation(description: "Lazy first poster became focusable")
        router.land(in: "ntv.catalog.shelf.fixture", prepare: { scrolls += 1 }, assign: {
            assignments += 1
            if assignments == 3 { landed.fulfill() }
        }, landed: { assignments >= 3 })
        await fulfillment(of: [landed], timeout: 2)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(scrolls, 1, "Deferred focus must not repeatedly reposition the viewport.")
        XCTAssertEqual(assignments, 3, "Focus still retries until the lazy poster is available.")
    }

    @MainActor
    func testANewRemoteMovementCancelsSameRowRetriesAndInvalidatesPendingRestoration() async throws {
        let router = ContentFocusRouter()
        var assignments = 0
        let restoreGeneration = router.interactionGeneration
        router.land(in: "row-a", assign: { assignments += 1 }, landed: { false })
        router.noteUserMovement()
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(assignments, 1, "Right after arriving in a row must not be followed by a pull back to its start.")
        XCTAssertNotEqual(router.interactionGeneration, restoreGeneration)
    }

    @MainActor
    func testRequestedFocusDoesNotCompleteAnUnconfirmedLanding() async throws {
        let router = ContentFocusRouter()
        var requested: String?, observed: String? = "native-candidate", assignments = 0
        let retried = expectation(description: "The real target still has not received focus")
        router.land(in: "home-row", assign: {
            requested = "first"
            assignments += 1
            if assignments == 3 { retried.fulfill() }
        }, landed: { observed == "first" })
        XCTAssertEqual(requested, "first")
        await fulfillment(of: [retried], timeout: 2)
        XCTAssertEqual(observed, "native-candidate")
        observed = "first"
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(router.isLanding(in: "home-row"))
        XCTAssertEqual(assignments, 3)
    }
    /// tvOS can drop a focus request. A Boolean focus state then still reads
    /// true and writing true again asks nothing, so the landing must withdraw it
    /// and ask again (Up after leaving the side rail, run 47690413789).
    @MainActor
    func testADroppedButtonFocusRequestIsAskedAgain() async throws {
        let router = ContentFocusRouter()
        var requested = false, requests = 0, hasFocus = false
        let landed = expectation(description: "The second request reaches the button")
        router.landRequest(in: "spotlight", get: { requested }, set: { value in
            if value, !requested {
                requests += 1
                if requests == 2 { hasFocus = true; landed.fulfill() }
            }
            requested = value
        }, landed: { hasFocus })
        XCTAssertTrue(requested)
        XCTAssertEqual(requests, 1, "The first request is the one tvOS drops here.")
        await fulfillment(of: [landed], timeout: 2)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(requested, "A landed request must not be withdrawn.")
        XCTAssertEqual(requests, 2)
        XCTAssertFalse(router.isLanding(in: "spotlight"))
    }

    @MainActor
    func testOnlyAMountedRowOffersTheRailAnExit() {
        let router = ContentFocusRouter()
        XCTAssertFalse(router.canFocusRowStart(nil))
        XCTAssertFalse(router.canFocusRowStart("row"))
        router.register("row") { true }
        XCTAssertTrue(router.canFocusRowStart("row"))
        router.unregister("row")
        XCTAssertFalse(router.canFocusRowStart("row"))
    }

    @MainActor
    func testTheDepartingRowsMoveNotificationCannotCancelTheNewRowsLanding() async throws {
        let router = ContentFocusRouter()
        var assignments = 0
        let retried = expectation(description: "The destination keeps its deferred landing")
        router.land(in: "row-b", assign: {
            assignments += 1
            if assignments == 2 { retried.fulfill() }
        }, landed: { false })
        router.noteUserMovement(in: "row-a")
        await fulfillment(of: [retried], timeout: 2)
        XCTAssertGreaterThan(assignments, 1)
        router.noteUserMovement(in: "row-b")
        let stoppedAt = assignments
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(assignments, stoppedAt)
    }

    @MainActor
    func testADeferredFocusLandingCannotPullTheUserBackFromAnotherRow() async throws {
        let router = ContentFocusRouter()
        var oldAssignments = 0
        router.land(in: "row-a", assign: { oldAssignments += 1 }, landed: { false })
        XCTAssertEqual(oldAssignments, 1)
        router.noteFocused(row: "row-b")
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(oldAssignments, 1, "An old landing must never reassign focus after another row takes it.")
    }

    @MainActor
    func testANewerLandingCancelsThePreviousRowsRetries() async throws {
        let router = ContentFocusRouter()
        var first = 0
        var second = 0
        router.land(in: "row-a", assign: { first += 1 }, landed: { false })
        router.land(in: "row-b", assign: { second += 1 }, landed: { true })
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 1)
    }

    @MainActor
    func testUnmountingARowCancelsItsDeferredScrollAndFocusWork() async throws {
        let router = ContentFocusRouter()
        var assignments = 0
        router.register("row-a") { true }
        router.land(in: "row-a", assign: { assignments += 1 }, landed: { false })
        router.unregister("row-a")
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(assignments, 1)
    }

    func testNuvioRuntimePortFloorsTimeAndTogglesRemainingWithoutNegativeDurations() {
        XCTAssertEqual(NTVNuvioRuntime.time(0), "00:00")
        XCTAssertEqual(NTVNuvioRuntime.time(59.99), "00:59")
        XCTAssertEqual(NTVNuvioRuntime.time(3601.8), "1:00:01")
        XCTAssertEqual(NTVNuvioRuntime.text(position: 373, duration: 5842, remaining: false), "06:13 / 1:37:22")
        XCTAssertEqual(NTVNuvioRuntime.text(position: 373, duration: 5842, remaining: true), "−1:31:09")
        XCTAssertEqual(NTVNuvioRuntime.text(position: 120, duration: 90, remaining: true), "−00:00")
        XCTAssertEqual(NTVNuvioRuntime.text(position: -20, duration: -30, remaining: true), "−00:00")
        XCTAssertEqual(NTVNuvioRuntime.time(.infinity), "00:00")
        XCTAssertEqual(NTVNuvioRuntime.time(.nan), "00:00")
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func testTheEndTimeFollowsTheTimeLeftAndTheSpeed() throws {
        let now = try XCTUnwrap(ReleaseDateParser.parse("2026-12-19T20:00:00Z"))
        XCTAssertEqual(NTVEndTime.label(remaining: 5842, now: now, calendar: utc), "Fin à 21:37")
        XCTAssertEqual(NTVEndTime.label(remaining: 5842, speed: 2, now: now, calendar: utc), "Fin à 20:48")
        XCTAssertEqual(NTVEndTime.clock(remaining: 4 * 3600 + 15 * 60, now: now, calendar: utc), "00:15",
                       "Past midnight, the clock simply turns.")
        XCTAssertNil(NTVEndTime.label(remaining: 59, now: now, calendar: utc), "Under a minute says nothing.")
        XCTAssertNil(NTVEndTime.label(remaining: .infinity, now: now, calendar: utc), "A live stream has no end.")
        XCTAssertNil(NTVEndTime.label(remaining: .nan, now: now, calendar: utc))
        XCTAssertEqual(NTVEndTime.label(remaining: 5842, speed: 0, now: now, calendar: utc), "Fin à 21:37",
                       "A rate the player has not reported counts as normal speed.")
    }

    func testTheSpoilerGuardHidesUnwatchedEpisodeTextOnly() {
        XCTAssertTrue(NTVSpoilerGuard.isProtected(enabled: true, watched: false, progress: nil))
        XCTAssertTrue(NTVSpoilerGuard.isProtected(enabled: true, watched: false, progress: 0.02))
        XCTAssertFalse(NTVSpoilerGuard.isProtected(enabled: true, watched: false, progress: 0.3), "A started episode shows its text.")
        XCTAssertFalse(NTVSpoilerGuard.isProtected(enabled: true, watched: true, progress: nil))
        XCTAssertFalse(NTVSpoilerGuard.isProtected(enabled: false, watched: false, progress: nil))

        XCTAssertEqual(NTVSpoilerGuard.listedTitle("La mort de Hank", episode: 14, protected: true), "Épisode 14")
        XCTAssertEqual(NTVSpoilerGuard.listedTitle("La mort de Hank", episode: 14, protected: false), "14. La mort de Hank")
        XCTAssertNil(NTVSpoilerGuard.properTitle("La mort de Hank", episode: 14, protected: true))
        XCTAssertEqual(NTVSpoilerGuard.properTitle("La mort de Hank", episode: 14, protected: false), "La mort de Hank")
        XCTAssertEqual(NTVSpoilerGuard.summary(" Hank tombe. ", protected: true), NTVSpoilerGuard.hiddenSummary)
        XCTAssertEqual(NTVSpoilerGuard.summary(" Hank tombe. ", protected: false), "Hank tombe.")
        XCTAssertNil(NTVSpoilerGuard.summary("  ", protected: true), "No notice for an episode without a summary.")
        let episode = MetaVideo(id: "e", title: "La mort de Hank", season: 5, episode: 14)
        XCTAssertEqual(NTVSpoilerGuard.episodeLine(episode, protected: true), "S5:E14")
        XCTAssertEqual(NTVSpoilerGuard.episodeLine(episode, protected: false), "S5:E14 · La mort de Hank")
        let unnumbered = MetaVideo(id: "u", title: "Bande-annonce", season: nil, episode: nil)
        XCTAssertEqual(NTVSpoilerGuard.episodeLine(unnumbered, protected: true), "Bande-annonce", "Never an empty line.")
        XCTAssertTrue(HomePresentationSnapshot().hideUnwatchedEpisodeText, "The anti-spoiler is on by default.")
    }

    func testSimilarTitlesShareGenresAndKindAndSkipWatched() {
        let open = MetaItem(id: "tt-open", type: "movie", name: "Ouvert", genres: ["Comédie", "Drame"])
        let pool = [
            MetaItem(id: "tt-open", type: "movie", name: "Ouvert", genres: ["Comédie", "Drame"]),
            MetaItem(id: "tt-one", type: "movie", name: "Un genre", imdbRating: "8.1", genres: ["comedie"]),
            MetaItem(id: "tt-two", type: "movie", name: "Deux genres", imdbRating: "6,0", genres: ["Drame", " Comédie "]),
            MetaItem(id: "tt-one-better", type: "movie", name: "Un genre mieux noté", imdbRating: "9.0", genres: ["Drame"]),
            MetaItem(id: "tt-show", type: "series", name: "Série", genres: ["Comédie", "Drame"]),
            MetaItem(id: "tt-none", type: "movie", name: "Sans genre"),
            MetaItem(id: "tt-other", type: "movie", name: "Autre", genres: ["Horreur"]),
            MetaItem(id: "tt-seen", type: "movie", name: "Déjà vu", genres: ["Comédie", "Drame"]),
            MetaItem(id: "tt-one", type: "movie", name: "Doublon", genres: ["Comédie"]),
        ]
        let picks = NTVSimilarTitles.pick(for: open, from: pool, excluding: ["tt-seen"])
        XCTAssertEqual(picks.map(\.id), ["tt-two", "tt-one-better", "tt-one"],
            "Most shared genres first, then the better IMDb rating; never itself, another kind, a watched title or a duplicate.")
        XCTAssertEqual(NTVSimilarTitles.pick(for: open, from: pool, excluding: ["tt-seen"], limit: 1).map(\.id), ["tt-two"])
        XCTAssertTrue(NTVSimilarTitles.pick(for: MetaItem(id: "tt-bare", type: "movie", name: "Sans genre"), from: pool).isEmpty)
    }

    func testTheJournalGroupsByDayNewestFirstAndNamesTheShow() throws {
        let now = try XCTUnwrap(ReleaseDateParser.parse("2026-12-19T22:00:00Z"))
        func at(_ text: String) throws -> Date { try XCTUnwrap(ReleaseDateParser.parse(text)) }
        let items = [
            WatchedItem(contentID: "tt1", contentType: "movie", title: "Les Lumières du port",
                        season: nil, episode: nil, watchedAt: try at("2026-12-19T21:05:00Z")),
            WatchedItem(contentID: "tt2", contentType: "series", title: "Le dernier train",
                        season: 1, episode: 4, watchedAt: try at("2026-12-18T23:10:00Z")),
            WatchedItem(contentID: "tt3", contentType: "series", title: "Breaking Bad",
                        season: 2, episode: 3, watchedAt: try at("2026-12-16T20:00:00Z")),
            WatchedItem(contentID: "tt4", contentType: "movie", title: "Nuit blanche",
                        season: nil, episode: nil, watchedAt: try at("2025-12-16T20:00:00Z")),
            WatchedItem(contentID: "tt5", contentType: "movie", title: "Importé sans date",
                        season: nil, episode: nil, watchedAt: SyncTimestamp.unknown)
        ]
        let days = NTVJournal.days(from: items, names: ["tt2": "Les Rails"], now: now, calendar: utc)
        XCTAssertEqual(days.map(\.title), ["Aujourd’hui", "Hier", "Mercredi 16 décembre", "Mardi 16 décembre 2025"])
        XCTAssertFalse(days.flatMap(\.entries).contains { $0.contentID == "tt5" }, "A play with no date has no day.")
        let today = try XCTUnwrap(days.first?.entries.first)
        XCTAssertEqual(today.title, "Les Lumières du port")
        XCTAssertNil(today.detail)
        XCTAssertEqual(today.time, "21:05")
        let episode = try XCTUnwrap(days[1].entries.first)
        XCTAssertEqual(episode.title, "Les Rails", "A remembered show name heads the episode.")
        XCTAssertEqual(episode.detail, "S1 · É4 · Le dernier train")
        let imported = try XCTUnwrap(days[2].entries.first)
        XCTAssertEqual(imported.title, "Breaking Bad", "A Trakt import already stores the show's name.")
        XCTAssertEqual(imported.detail, "S2 · É3")
        let newest = NTVJournal.days(from: items, names: [:], now: now, calendar: utc, limit: 2)
        XCTAssertEqual(newest.flatMap(\.entries).map(\.contentID), ["tt1", "tt2"])
    }

    func testTheJournalNamesStayPerProfileAndIgnoreBlanks() throws {
        let suite = "ntv.journal.names.tests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        NTVJournalNames.remember(id: "tt2", name: "  Les Rails ", profile: 1, defaults: defaults)
        NTVJournalNames.remember(id: "tt3", name: "   ", profile: 1, defaults: defaults)
        NTVJournalNames.remember(id: "", name: "Sans id", profile: 1, defaults: defaults)
        XCTAssertEqual(NTVJournalNames.all(profile: 1, defaults: defaults), ["tt2": "Les Rails"])
        XCTAssertEqual(NTVJournalNames.all(profile: 2, defaults: defaults), [:])
    }

    func testPrimaryIconNameUsesTheCompiledReference() {
        XCTAssertEqual(NTVSystemIconManifest.primaryName(in: ["CFBundleIcons": ["CFBundlePrimaryIcon": "NTVPrimaryIconV2"]]), "NTVPrimaryIconV2")
        XCTAssertEqual(NTVSystemIconManifest.primaryName(in: ["CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconName": "NTVPrimaryIconV2"]]]), "NTVPrimaryIconV2")
        XCTAssertNil(NTVSystemIconManifest.primaryName(in: ["CFBundleIcons": ["CFBundlePrimaryIcon": 39]]))
        XCTAssertNil(NTVSystemIconManifest.primaryName(in: [:]))
    }

    func testLegacyPrimaryIconNeedsOneRealRefreshAndThenStaysQuiet() {
        XCTAssertEqual(NTVSystemIconMigration.steps(current: nil, legacyRegistration: true, refreshed: false),
                       ["NTVSystemIcon", nil])
        XCTAssertEqual(NTVSystemIconMigration.steps(current: nil, legacyRegistration: true, refreshed: true), [])
        XCTAssertEqual(NTVSystemIconMigration.steps(current: nil, legacyRegistration: false, refreshed: false), [])
        XCTAssertEqual(NTVSystemIconMigration.steps(current: "NTVSystemIcon", legacyRegistration: true, refreshed: true),
                       [nil], "A selected alternate must still return to the primary even after a past refresh.")
    }

    func testFrameCadenceSeparatesARegularRateFromLongMainLoopGaps() {
        var regular = FrameCadenceWindow()
        XCTAssertNil(regular.record(timestamp: 0, expectedInterval: 1.0 / 60))
        var result: FrameCadenceSnapshot?
        for tick in 1...60 { result = regular.record(timestamp: Double(tick) / 60, expectedInterval: 1.0 / 60) ?? result }
        XCTAssertEqual(result?.callbacksPerSecond, 60)
        XCTAssertEqual(result?.lateCallbacks, 0)
        XCTAssertEqual(result?.worstGapMilliseconds ?? 0, 1000.0 / 60, accuracy: 0.001)
        var delayed = FrameCadenceWindow()
        _ = delayed.record(timestamp: 0, expectedInterval: 1.0 / 60)
        _ = delayed.record(timestamp: 0.2, expectedInterval: 1.0 / 60)
        let late = delayed.record(timestamp: 1, expectedInterval: 1.0 / 60)
        XCTAssertEqual(late?.lateCallbacks, 2)
        XCTAssertEqual(late?.worstGapMilliseconds ?? 0, 800, accuracy: 0.001)
        XCTAssertEqual(late?.callbacksPerSecond, 2)
    }

    func testFrameCadenceRejectsInvalidInputsAndResetsABackwardsClock() {
        var window = FrameCadenceWindow()
        XCTAssertNil(window.record(timestamp: .nan, expectedInterval: 1.0 / 60))
        XCTAssertNil(window.record(timestamp: 1, expectedInterval: 0))
        XCTAssertNil(window.record(timestamp: 1, expectedInterval: 1.0 / 60))
        XCTAssertNil(window.record(timestamp: 0, expectedInterval: 1.0 / 60))
        XCTAssertNil(window.record(timestamp: 0, expectedInterval: 1.0 / 60))
        XCTAssertEqual(window.record(timestamp: 1, expectedInterval: 1.0 / 60)?.callbacksPerSecond, 1)
    }

    func testSystemIconAcceptsTheActualMergedDictionaryAndTVArray() {
        let name = "NTVSystemIcon"
        XCTAssertTrue(NTVSystemIconManifest.declares(name, in: ["CFBundleIcons": [
            "CFBundlePrimaryIcon": "NTVPrimaryIcon",
            "CFBundleAlternateIcons": [name: ["CFBundleIconName": name]]]]))
        XCTAssertTrue(NTVSystemIconManifest.declares(name, in: ["CFBundleIcons": [
            "CFBundleAlternateIcons": [name]]]))
        XCTAssertFalse(NTVSystemIconManifest.declares(name, in: ["CFBundleIcons": [
            "CFBundleAlternateIcons": [name: ["CFBundleIconName": "OtherIcon"]]]]))
        XCTAssertFalse(NTVSystemIconManifest.declares(name, in: [:]))
    }

    func testSystemIconRecognizerAcceptsTheRealHostBundleDeclaration() {
        XCTAssertTrue(NTVSystemIconManifest.declares("NTVSystemIcon", in: Bundle.main.infoDictionary ?? [:]),
                      "The runtime recognizer must accept the actual Xcode-merged app plist, not just actool's intermediate plist.")
    }

    @MainActor
    func testCompiledAppSupportsTheSystemIconAPI() {
        XCTAssertTrue(UIApplication.shared.supportsAlternateIcons,
                      "Recognizing plist entries alone must not mask a declaration UIKit cannot use.")
    }

    func testFutureAddonDateDoesNotOverwriteTheDisplayYearAndSurvivesIdentityRepair() throws {
        let future = try JSONDecoder().decode(MetaItem.self, from: Data(#"{"id":"future","type":"movie","name":"Future","releaseInfo":"2026","released":"2999-01-01T00:00:00Z"}"#.utf8))
        XCTAssertEqual(future.releaseInfo, "2026")
        XCTAssertTrue(future.isUnreleased)
        XCTAssertTrue(future.withID("canonical").isUnreleased)
        let restored = try JSONDecoder().decode(MetaItem.self, from: JSONEncoder().encode(future))
        XCTAssertEqual(restored.released, future.released)
        XCTAssertFalse(MetaItem(id: "unknown", type: "movie", name: "Unknown").isUnreleased)
    }

    func testAvailabilityUsesAllSourcesAndNeverTreatsFailureAsAbsence() async throws {
        func addon(_ id: String) throws -> InstalledAddon {
            let manifest = try JSONDecoder().decode(AddonManifest.self, from: JSONSerialization.data(withJSONObject:
                ["id": id, "name": "Fixture", "version": "1", "types": ["movie", "series"], "resources": ["stream"]]))
            return InstalledAddon(manifestURL: "https://example.invalid/\(id)/manifest.json", manifest: manifest)
        }
        let sources = try [addon("empty"), addon("available")]
        let item = MetaItem(id: "title", type: "movie", name: "Fixture")
        let stream = try JSONDecoder().decode(Stream.self, from: Data(#"{"url":"https://example.invalid/video.mp4"}"#.utf8))
        let store = NTVSourceAvailabilityStore()
        let positive = try await store.check(item: item, sources: sources, scope: "positive") { addon, _, _ in
            addon.manifest.id == "available" ? [stream] : []
        }
        XCTAssertEqual(positive, .available, "One source must preserve the title even when another returns empty.")
        let absent = try await store.check(item: item, sources: sources, scope: "empty") { _, _, _ in [] }
        XCTAssertEqual(absent, .absent)
        let uncertain = try await store.check(item: item, sources: sources, scope: "failed") { addon, _, _ in
            if addon.manifest.id == "available" { throw URLError(.timedOut) }
            return []
        }
        XCTAssertEqual(uncertain, .unknown)
        let unconfigured = try await store.check(item: item, sources: [], scope: "none") { _, _, _ in XCTFail("No unconfigured request"); return [] }
        XCTAssertEqual(unconfigured, .unknown)
        let unresolved = try await store.check(item: MetaItem(id: "tmdb:123", type: "movie", name: "Fixture"),
            sources: sources, scope: "unresolved") { _, _, _ in
            XCTFail("An unresolved TMDB ID must not be queried or treated as proof of absence.")
            return []
        }
        XCTAssertEqual(unresolved, .unknown)
        XCTAssertNotEqual(NTVSourceAvailabilityStore.scope(profile: 1, addons: sources),
                          NTVSourceAvailabilityStore.scope(profile: 2, addons: sources))
    }

    func testAvailabilityCannotHideAWholeSeriesAfterOnlyCheckingItsFirstEpisodes() async throws {
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: Data(#"{"id":"fixture","name":"Fixture","version":"1","types":["series"],"resources":["stream"]}"#.utf8))
        let addon = InstalledAddon(manifestURL: "https://example.invalid/manifest.json", manifest: manifest)
        let item = try JSONDecoder().decode(MetaItem.self, from: Data(#"{"id":"series","type":"series","name":"Fixture","videos":[{"id":"series:1:1","season":1,"episode":1,"released":"2000-01-01"},{"id":"series:1:2","season":1,"episode":2,"released":"2000-01-01"},{"id":"series:1:3","season":1,"episode":3,"released":"2000-01-01"},{"id":"series:1:4","season":1,"episode":4,"released":"2000-01-01"}]}"#.utf8))
        let store = NTVSourceAvailabilityStore()
        let result = try await store.check(item: item, sources: [addon], scope: "series") { _, _, _ in [] }
        XCTAssertEqual(result, .unknown, "A later season or episode may still be playable.")
        let resumed = try JSONDecoder().decode(MetaItem.self, from: Data(#"{"id":"tt1234567","type":"series","name":"Fixture","videos":[{"id":"tt1234567","season":1,"episode":2,"released":"2000-01-01"}]}"#.utf8))
        let playable = try JSONDecoder().decode(Stream.self, from: Data(#"{"url":"https://example.invalid/video.mp4"}"#.utf8))
        let canonical = try await store.check(item: resumed, sources: [addon], scope: "resumed") { _, _, id in
            XCTAssertEqual(id, "tt1234567:1:2", "Availability must use the same episode identity as playback.")
            return id == "tt1234567:1:2" ? [playable] : []
        }
        XCTAssertEqual(canonical, .available)
    }

    func testHomeRecommendationsUseXperienceIdentityAndEnabledCatalogs() throws {
        func addon(_ id: String, name: String = "Fixture", enabled: Bool = true) throws -> InstalledAddon {
            let manifest = try JSONDecoder().decode(AddonManifest.self, from: JSONSerialization.data(withJSONObject: [
                "id": id, "name": name, "version": "1", "types": ["movie"],
                "resources": ["catalog"], "catalogs": [["type": "movie", "id": "latest"]]
            ]))
            return InstalledAddon(manifestURL: "https://example.invalid/\(id)/manifest.json", manifest: manifest, enabled: enabled)
        }
        let configured = try addon("app.xperience.configured-fixture")
        let another = try addon("APP.XPERIENCE.second-fixture")
        let cinemeta = try addon("com.linvo.cinemeta")
        let sameName = try addon("unrelated.provider", name: "XPERIENCE")
        let similarPrefix = try addon("app.xperience-other")
        let disabled = try addon("app.xperience.disabled", enabled: false)
        let recommendr = try addon("tv.recommendr")
        let personal = try addon("TV.Recommendr.fixture")
        let noID = try JSONDecoder().decode(AddonManifest.self, from: Data(
            #"{"name":"tv.recommendr","catalogs":[{"type":"movie","id":"one"}]}"#.utf8))
        let onlyName = InstalledAddon(manifestURL: "https://example.invalid/no-id/manifest.json", manifest: noID)
        let excluded = try [cinemeta, sameName, disabled, similarPrefix,
                            onlyName, addon("tv.recommendr.disabled", enabled: false),
                            addon("tv.recommendr-other"), addon("other.provider", name: "Recommendr")]
        let available = excluded + [configured, recommendr, another, personal]
        XCTAssertEqual(NTVHomeSources.recommendations(from: available), [configured, recommendr, another, personal])
        XCTAssertEqual(available.count, 12, "Home selection must not remove providers used by other sections.")
        XCTAssertTrue(NTVHomeSources.recommendations(from: excluded).isEmpty,
                      "Home must not silently fall back to another provider.")
    }

    @MainActor
    func testHomeFingerprintTracksOrderedCatalogsWithoutChangingRowIdentity() throws {
        func rail(_ id: String, _ name: String, type: String = "movie", required: Bool = false) -> ManifestCatalog {
            ManifestCatalog(type: type, id: id, name: name, extra: nil,
                            extraRequired: required ? ["search"] : nil, extraSupported: nil)
        }
        func addon(_ catalogs: [ManifestCatalog], name: String = "Recommendr") -> InstalledAddon {
            let manifest = AddonManifest(id: "tv.recommendr", name: name, version: "1", description: nil,
                                         logo: nil, types: nil, idPrefixes: nil, catalogs: catalogs, resources: nil)
            return InstalledAddon(manifestURL: "https://example.invalid/fixture/manifest.json", manifest: manifest)
        }
        let first = rail("one", "First"), second = rail("two", "Second")
        let renamed = rail("one", "Renamed")
        let original = addon([first, second])
        let fingerprint = NTVHomeSources.fingerprint(for: original)
        XCTAssertEqual(fingerprint, NTVHomeSources.fingerprint(for: addon([first, second])))
        XCTAssertNotEqual(fingerprint, NTVHomeSources.fingerprint(for: addon([first, second], name: "Changed")))
        for catalogs in [[renamed, second], [second, first], [rail("new", "First"), second],
                         [rail("one", "First", type: "series"), second],
                         [rail("one", "First", required: true), second]] {
            XCTAssertNotEqual(fingerprint, NTVHomeSources.fingerprint(for: addon(catalogs)))
        }
        let rowID = HomeViewModel.rowID((original, first))
        XCTAssertEqual(rowID, HomeViewModel.rowID((addon([second, renamed]), renamed)))
        XCTAssertFalse(rowID.contains(original.manifestURL))
    }

    @MainActor
    func testHomeManifestRefreshWaitsAnHourSkipsPlaybackAndDoesNotOverlap() async throws {
        let defaults = UserDefaults.standard
        let key = "orivio.addons.lastRefresh.v1"
        let previous = defaults.object(forKey: key)
        let playing = OrivioSyncManager.playbackActive
        defer {
            defaults.set(previous, forKey: key)
            OrivioSyncManager.playbackActive = playing
        }
        let url = "https://example.invalid/recommendr/manifest.json"
        let original = try JSONDecoder().decode(AddonManifest.self, from: Data(
            #"{"id":"tv.recommendr","catalogs":[{"type":"movie","id":"one","name":"First"}]}"#.utf8))
        let updated = try JSONDecoder().decode(AddonManifest.self, from: Data(
            #"{"id":"tv.recommendr","catalogs":[{"type":"movie","id":"one","name":"Renamed"}]}"#.utf8))
        let started = expectation(description: "Refresh started")
        let gate = TVSlowCatalogGate()
        actor Requests {
            var count = 0
            func record() -> Int { count += 1; return count }
        }
        let requests = Requests()
        let manager = AddonManager(startRefresh: false) { request in
            guard request == url else { throw URLError(.notConnectedToInternet) }
            switch await requests.record() {
            case 1: return original
            case 2:
                started.fulfill()
                await gate.wait()
                return updated
            default: throw URLError(.notConnectedToInternet)
            }
        }
        try await manager.install(manifestURL: url)
        defer { if let addon = manager.addons.first(where: { $0.id == url }) { manager.remove(addon) } }
        let due = Date()
        defaults.set(due.addingTimeInterval(-3601).timeIntervalSince1970, forKey: key)
        OrivioSyncManager.playbackActive = false
        let refresh = Task { @MainActor in
            await manager.refreshManifestsIfNeeded(now: due.addingTimeInterval(-2))
            OrivioSyncManager.playbackActive = true
            await manager.refreshManifestsIfNeeded(now: due)
            OrivioSyncManager.playbackActive = false
            let before = await requests.count
            XCTAssertEqual(before, 1, "Only installation before the deadline or during playback")
            await manager.refreshManifestsIfNeeded(now: due)
        }
        await fulfillment(of: [started], timeout: 2)
        await manager.refreshManifestsIfNeeded(now: due)
        await gate.open()
        await refresh.value
        await manager.refreshManifestsIfNeeded(now: due)
        let count = await requests.count
        XCTAssertEqual(count, 2, "One installation and one refresh")
        XCTAssertEqual(manager.addons.first { $0.id == url }?.manifest, updated)
        await manager.refreshManifestsIfNeeded(now: Date().addingTimeInterval(3601))
        let afterFailure = await requests.count
        XCTAssertEqual(afterFailure, 3)
        XCTAssertEqual(manager.addons.first { $0.id == url }?.manifest, updated, "Keep the last good manifest offline")
    }

    @MainActor
    func testCatalogLoadInputsObserveEveryRoutingDependency() throws {
        func addon(catalog: String = "first", enabled: Bool = true) throws -> InstalledAddon {
            let manifest = try JSONDecoder().decode(AddonManifest.self, from: JSONSerialization.data(withJSONObject: [
                "id": "fixture", "name": "Fixture", "version": "1", "types": ["movie"],
                "resources": ["catalog"], "catalogs": [["type": "movie", "id": catalog]]
            ]))
            return InstalledAddon(manifestURL: "https://example.invalid/manifest.json", manifest: manifest, enabled: enabled)
        }
        let installed = try [addon()]
        func inputs(profile: Int = 1, addons: [InstalledAddon]? = nil, playlist: String = "",
                    destinations: Set<NTVIPTVSection> = [.tv], untyped: NTVIPTVSection = .tv) -> NTVCatalogView.LoadInputs {
            .init(profileID: profile, addons: addons ?? installed, playlist: playlist,
                  destinations: destinations, untyped: untyped)
        }
        let initial = inputs()
        XCTAssertEqual(initial, inputs(), "Focus-only redraws must keep the same catalog task input.")
        XCTAssertNotEqual(initial, inputs(profile: 2))
        XCTAssertNotEqual(initial, inputs(addons: try [addon(enabled: false)]))
        XCTAssertNotEqual(initial, inputs(addons: try [addon(catalog: "changed")]))
        XCTAssertNotEqual(initial, inputs(playlist: "https://example.invalid/list.m3u"))
        XCTAssertNotEqual(initial, inputs(destinations: [.movie, .series]))
        XCTAssertNotEqual(initial, inputs(untyped: .series))
    }

    @MainActor
    func testCatalogShelvesReuseTheirStateAcrossVisitsAndSeparateProfiles() throws {
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: Data(#"{"id":"fixture","name":"Fixture","version":"1","types":["movie","series"],"resources":["catalog"],"catalogs":[{"type":"movie","id":"new","name":"Latest"},{"type":"series","id":"new"},{"type":"movie","id":"search","extraRequired":["search"]}]}"#.utf8))
        let addon = InstalledAddon(manifestURL: "https://example.invalid/manifest.json", manifest: manifest)
        let model = NTVCatalogBrowserModel()
        model.configure(addons: [addon], type: "movie", scope: "1")
        XCTAssertEqual(model.sources.count, 1, "Search-only catalogs and other media types must not create shelves.")
        let source = try XCTUnwrap(model.sources.first), shelf = model.shelf(source)
        model.rememberSelection(sourceID: source.id, itemID: "selected-fixture")
        model.configure(addons: [addon], type: "movie", scope: "1")
        XCTAssertTrue(shelf === model.shelf(source), "Returning from a detail must retain loaded catalog state.")
        XCTAssertEqual(model.lastSelection?.itemID, "selected-fixture", "A tab round-trip must retain the selected poster without a new catalog request.")
        model.configure(addons: [addon], type: "movie", scope: "2")
        XCTAssertFalse(shelf === model.shelf(source), "A different profile must not inherit the former profile's cache.")
        XCTAssertNil(model.lastSelection, "Focus must not cross profile boundaries.")
    }

    @MainActor
    func testCatalogEntrySkipsAFilteredEmptyRowAndForgetsItForAnotherProfile() throws {
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: Data(#"{"id":"fixture","name":"Fixture","version":"1","types":["movie"],"resources":["catalog"],"catalogs":[{"type":"movie","id":"first"},{"type":"movie","id":"second"},{"type":"movie","id":"third"}]}"#.utf8))
        let addon = InstalledAddon(manifestURL: "https://example.invalid/manifest.json", manifest: manifest)
        let model = NTVCatalogBrowserModel()
        model.configure(addons: [addon], type: "movie", scope: "profile-one")
        let first = try XCTUnwrap(model.sources.first?.id)
        let second = model.sources[1].id
        let third = model.sources[2].id
        model.noteVisibleStart(sourceID: first, itemID: nil)
        XCTAssertEqual(model.firstNavigableSourceID, second)
        model.noteVisibleStart(sourceID: first, itemID: "visible")
        XCTAssertEqual(model.firstNavigableSourceID, first)
        model.noteVisibleStart(sourceID: second, itemID: nil)
        XCTAssertEqual(model.adjacentNavigableSourceID(to: first, forward: true), third)
        XCTAssertEqual(model.adjacentNavigableSourceID(to: third, forward: false), first)
        XCTAssertNil(model.adjacentNavigableSourceID(to: third, forward: true))
        model.noteVisibleStart(sourceID: first, itemID: nil)
        model.noteVisibleStart(sourceID: third, itemID: nil)
        XCTAssertEqual(model.firstNavigableSourceID, first, "An entirely filtered gallery must keep its Categories recovery action reachable.")
        model.configure(addons: [addon], type: "movie", scope: "profile-two")
        XCTAssertEqual(model.firstNavigableSourceID, first)
    }

    @MainActor
    func testCatalogEntryUsesThePreviousRowEvenWhenLocalFocusWasRetained() {
        let first = "ntv.catalog.shelf.first", second = "ntv.catalog.shelf.second"
        XCTAssertTrue(ContentFocusRouter.startsCatalogRow(previousItem: "remembered-tenth-poster", previousRow: first,
            currentRow: second, restorationItem: nil), "A retained local focus value must not bypass first-poster entry from another row.")
        XCTAssertFalse(ContentFocusRouter.startsCatalogRow(previousItem: "remembered-tenth-poster", previousRow: second,
            currentRow: second, restorationItem: nil), "An ordinary step inside the row must stay native.")
        XCTAssertFalse(ContentFocusRouter.startsCatalogRow(previousItem: "remembered-tenth-poster", previousRow: first,
            currentRow: second, restorationItem: "remembered-tenth-poster"), "An explicit detail restoration must still retain its chosen poster.")
    }

    @MainActor
    func testCatalogHeaderEntryStartsAtTheFirstPosterWithoutChangingRestoration() {
        let row = "ntv.catalog.shelf.first"
        for header in ["ntv.catalog.movie.entry", "ntv.catalog.series.entry"] {
            XCTAssertTrue(ContentFocusRouter.startsCatalogRow(previousItem: nil, previousRow: header,
                currentRow: row, restorationItem: nil), "Entering via See All must also normalize to the first poster.")
            XCTAssertTrue(ContentFocusRouter.startsCatalogRow(previousItem: "remembered-seventh-poster", previousRow: header,
                currentRow: row, restorationItem: nil), "Retained local focus must not bypass entry from Categories.")
            XCTAssertFalse(ContentFocusRouter.startsCatalogRow(previousItem: nil, previousRow: header,
                currentRow: row, restorationItem: "remembered-seventh-poster"))
        }
        XCTAssertFalse(ContentFocusRouter.startsCatalogRow(previousItem: nil, previousRow: "ntv.home.entry",
            currentRow: row, restorationItem: nil), "The Home router keeps ownership of its own entry.")
    }

    @MainActor
    func testCatalogTouchEntryDoesNotResetHorizontalFocusOrDetailRestoration() {
        let first = "ntv.catalog.shelf.first", second = "ntv.catalog.shelf.second"
        XCTAssertTrue(ContentFocusRouter.startsCatalogRow(previousItem: nil, previousRow: first,
            currentRow: second, restorationItem: nil))
        XCTAssertFalse(ContentFocusRouter.startsCatalogRow(previousItem: "second-poster", previousRow: second,
            currentRow: second, restorationItem: nil), "A horizontal or diagonal move inside a row stays where the viewer chose.")
        XCTAssertFalse(ContentFocusRouter.startsCatalogRow(previousItem: nil, previousRow: first,
            currentRow: second, restorationItem: "remembered"), "Returning from a detail preserves its poster.")
        XCTAssertFalse(ContentFocusRouter.startsCatalogRow(previousItem: nil, previousRow: second,
            currentRow: second, restorationItem: nil))
        XCTAssertFalse(ContentFocusRouter.startsCatalogRow(previousItem: nil, previousRow: "home",
            currentRow: second, restorationItem: nil), "The root router owns entry from other pages.")
    }

    func testAvailabilityRequiresAnExplicitValidEmptyList() throws {
        let decoder = JSONDecoder()
        let source = try XCTUnwrap(URL(string: "https://example.invalid/stream/movie/fixture.json"))
        func probeResponse(_ payload: String) throws -> StremioAPI.AvailabilityStreamsResponse {
            let checked = try NTVAddonPayloadPolicy.checkedData(Data(payload.utf8), resource: .availabilityStreams, source: source)
            return try decoder.decode(StremioAPI.AvailabilityStreamsResponse.self, from: checked)
        }
        let empty = try probeResponse(#"{"streams":[]}"#)
        XCTAssertTrue(empty.streams.isEmpty)
        for payload in [#"{}"#, #"{"streams":null}"#, #"{"streams":[null]}"#, #"{"streams":[42]}"#,
                        #"{"streams":[{"url":"javascript:alert(1)"}]}"#,
                        #"{"streams":[{"title":"Provider error"}]}"#] {
            XCTAssertThrowsError(try probeResponse(payload))
        }
        let playable = try probeResponse(#"{"streams":[{"url":"https://example.invalid/video.mp4"}]}"#)
        XCTAssertEqual(playable.streams.count, 1)
        let tolerantPayload = try NTVAddonPayloadPolicy.checkedData(
            Data(#"{"streams":[null,{"url":"https://example.invalid/video.mp4"}]}"#.utf8), resource: .streams, source: source)
        let tolerant = try decoder.decode(StreamsResponse.self, from: tolerantPayload)
        XCTAssertEqual(tolerant.streams?.count, 1, "Normal Sources keeps its existing tolerant behavior.")
    }

    @MainActor
    func testCatalogPreviewIsBoundedDeduplicatedAndDoesNotReloadOnReturn() async throws {
        let addon = try fixtureAddon(), source = NTVCatalogSource(addon: addon, catalog: try catalog(type: "movie"))
        let fixture = CatalogPreviewFixture()
        let shelf = NTVCatalogShelfModel(source: source, scope: UUID().uuidString) { _ in
            await fixture.page()
        }
        XCTAssertTrue(shelf.items.isEmpty, "Constructing an offscreen row must not request its catalog.")
        await shelf.load(); await shelf.load()
        let calls = await fixture.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(shelf.items.count, 24)
        XCTAssertEqual(Set(shelf.items.map(\.id)).count, 24)
        XCTAssertFalse(shelf.failed)
    }
    @MainActor
    func testDetailOpeningArtworkSurvivesLateProviderMetadata() {
        let model = DetailViewModel(item: MetaItem(id: "fixture", type: "movie", name: "Opening", poster: "https://example.invalid/poster.jpg", background: "https://example.invalid/catalog.jpg", logo: "https://example.invalid/first-logo.png"))
        model.meta = MetaItem(id: "fixture", type: "movie", name: "Enriched", poster: "https://example.invalid/new-poster.jpg", background: "https://example.invalid/alternate-crop.jpg", logo: "https://example.invalid/second-logo.png")
        XCTAssertEqual(model.openingBackground, "https://example.invalid/catalog.jpg")
        XCTAssertEqual(model.openingLogo, "https://example.invalid/first-logo.png")
        XCTAssertEqual(model.openingPoster, "https://example.invalid/poster.jpg",
                       "The Seanime detail cover must not swap crop after enrichment.")
        XCTAssertEqual(model.meta.name, "Enriched", "Metadata enrichment remains available.")
    }

    @MainActor
    func testDetailFallbackArtworkDoesNotSwitchFromPosterToBackdrop() {
        let model = DetailViewModel(item: MetaItem(id: "fixture", type: "movie", name: "Opening", poster: "https://example.invalid/poster.jpg"))
        model.meta = MetaItem(id: "fixture", type: "movie", name: "Enriched", background: "https://example.invalid/late.jpg", logo: "https://example.invalid/late-logo.png")
        XCTAssertEqual(model.openingBackground, "https://example.invalid/poster.jpg")
        XCTAssertNil(model.openingLogo)
        XCTAssertEqual(model.openingPoster, "https://example.invalid/poster.jpg")
    }
    @MainActor
    func testBlockedTouchCannotBeAdoptedWhenAnOverlayCloses() {
        let input = TouchHostView()
        var active = false
        var begins = 0, moves = 0, ends = 0
        var cancellations: [Bool] = []
        input.configure(isActive: { active }, sourceGeneration: { 0 }, onBegan: { begins += 1 },
                        onMoved: { _, _ in moves += 1 }, onEnded: { _, _, cancelled in
                            ends += 1; cancellations.append(cancelled)
                        })
        input.receivePan(state: .began, translation: .zero)
        active = true
        input.receivePan(state: .changed, translation: .init(x: 500, y: 0))
        input.receivePan(state: .ended, translation: .init(x: 500, y: 0))
        XCTAssertEqual(begins, 0)
        XCTAssertEqual(moves, 0, "A gesture rejected at touch-down cannot move the playhead later")
        XCTAssertEqual(ends, 1, "The existing unconditional end still clears transport state")
        XCTAssertEqual(cancellations, [true], "A rejected contact cannot commit a seek on release.")
        input.receivePan(state: .began, translation: .zero)
        input.receivePan(state: .changed, translation: .init(x: 20, y: 0))
        XCTAssertEqual(begins, 1)
        XCTAssertEqual(moves, 1, "The next accepted contact remains usable")
        input.receivePan(state: .ended, translation: .init(x: 20, y: 0))
        XCTAssertEqual(cancellations, [true, false], "A normal release must remain distinguishable from cancellation.")
    }

    @MainActor
    func testOverlayOpeningDuringTouchStillDeliversCancellationCleanup() {
        let input = TouchHostView()
        var active = true
        var moves = 0, ends = 0
        var cancellations: [Bool] = []
        input.configure(isActive: { active }, sourceGeneration: { 0 }, onBegan: {},
                        onMoved: { _, _ in moves += 1 }, onEnded: { _, _, cancelled in
                            ends += 1; cancellations.append(cancelled)
                        })
        input.receivePan(state: .began, translation: .zero)
        input.receivePan(state: .changed, translation: .init(x: 20, y: 0))
        active = false
        input.receivePan(state: .changed, translation: .init(x: 80, y: 0))
        input.receivePan(state: .cancelled, translation: .init(x: 80, y: 0))
        XCTAssertEqual(moves, 1)
        XCTAssertEqual(ends, 1, "An interrupted contact must clear pan-in-flight flags even while input is blocked")
        XCTAssertEqual(cancellations, [true], "Interruption must cancel rather than seek behind an open panel.")
        active = true
        input.receivePan(state: .changed, translation: .init(x: 150, y: 0))
        XCTAssertEqual(moves, 1, "A late sample after cancellation is not a new contact")
        input.receivePan(state: .began, translation: .zero)
        input.receivePan(state: .changed, translation: .init(x: 20, y: 0))
        active = false
        input.receivePan(state: .changed, translation: .init(x: 80, y: 0))
        active = true
        input.receivePan(state: .changed, translation: .init(x: 120, y: 0))
        input.receivePan(state: .ended, translation: .init(x: 120, y: 0))
        XCTAssertEqual(moves, 2, "Closing a panel must not revive the contact it interrupted.")
        XCTAssertEqual(ends, 2)
        XCTAssertEqual(cancellations, [true, true], "The revived gate cannot turn the interrupted release into a seek.")
        input.receivePan(state: .began, translation: .zero)
        input.receivePan(state: .changed, translation: .init(x: 20, y: 0))
        input.receivePan(state: .ended, translation: .init(x: 20, y: 0))
        XCTAssertEqual(moves, 3, "A new contact must work normally after the interruption.")
        XCTAssertEqual(cancellations, [true, true, false])
    }

    func testPosterColumnsUseAvailableWidthAtDifferentTVSizes() {
        for width in [CGFloat(1280), 1920, 2560] {
            for preferred in [CGFloat(180), 210, 260] {
                let available = width - 2 * NTVViewport.horizontalInset
                let count = Int((available + NTVViewport.posterGap) / (preferred + NTVViewport.posterGap))
                let fitted = NTVViewport.posterWidth(available: available, preferred: preferred)
                XCTAssertEqual(CGFloat(count) * fitted + CGFloat(count - 1) * NTVViewport.posterGap,
                               available, accuracy: 0.01, "The last column cannot leave unused width.")
                XCTAssertGreaterThanOrEqual(fitted, preferred)
            }
        }
    }

    func testTouchScrubSlowDragKeepsScenePrecision() {
        let target = NTVScrubMotion.position(points: 2, viewportWidth: 1920, anchor: 120, duration: 7200)
        XCTAssertEqual(target, 120.125, accuracy: 0.001, "Small movement must preserve scene precision.")
    }

    func testTouchScrubSpeedsUpAlongTheSwipeAndOverARun() {
        // Displacement, not velocity, maps to the same target from a fixed anchor.
        for (duration, range) in [(1200.0, 60.0), (1800, 90), (3600, 120)] {
            let half = NTVScrubMotion.position(points: 960, viewportWidth: 1920, anchor: 300, duration: duration)
            XCTAssertEqual(half, 300 + range * 0.75, accuracy: 0.001)
            XCTAssertEqual(NTVScrubMotion.position(points: -960, viewportWidth: 1920, anchor: 300, duration: duration),
                           max(0, 300 - range * 0.75), accuracy: 0.001)
            XCTAssertEqual(NTVScrubMotion.position(points: 960, viewportWidth: 1920, anchor: 300, duration: duration, gain: 2),
                           300 + min(range * 1.5, duration / 3), accuracy: 0.001)
            XCTAssertEqual(NTVScrubMotion.position(points: 960, viewportWidth: 1920, anchor: 300, duration: duration), half,
                           "Repeated samples at the same finger position cannot accumulate another jump.")
        }
    }

    func testOneTouchGestureCannotTraverseTheWholeFilm() {
        XCTAssertEqual(NTVScrubMotion.position(points: 7000, viewportWidth: 1920, anchor: 120, duration: 7200), 480)
        XCTAssertEqual(NTVScrubMotion.position(points: 7000, viewportWidth: 1920, anchor: 0, duration: 7200, gain: 1000), 2400,
                       "Never more than a third of the film in one gesture.")
        XCTAssertEqual(NTVScrubMotion.position(points: -7000, viewportWidth: 1920, anchor: 120, duration: 7200), 0)
        XCTAssertEqual(NTVScrubMotion.position(points: 1920, viewportWidth: 1920, anchor: 60, duration: 90), 89)
        XCTAssertEqual(NTVScrubMotion.position(points: -1920, viewportWidth: 1920, anchor: 10, duration: 90), 0)
    }

    func testARunOfPressesSpeedsUpThenStartsOver() {
        var run = NTVSeekRun()
        var total = 0.0, time = 0.0
        for _ in 0..<15 {
            total += NTVSeekRun.step(10, previous: run.next(forward: true, at: time, window: 0.8), duration: 7200)
            time += 0.3
        }
        // Six presses of 10 s, six of 15, three of 20.
        XCTAssertEqual(total, 210, accuracy: 0.001)
        XCTAssertEqual(NTVSeekRun.step(10, previous: 5, duration: 7200), 10, "The sixth press is still plain.")
        XCTAssertEqual(NTVSeekRun.step(10, previous: 6, duration: 7200), 15, "Then it grows by half a step.")
        XCTAssertEqual(NTVSeekRun.step(10, previous: 40, duration: 7200), 30, "Never more than three steps at once.")
        XCTAssertEqual(run.next(forward: false, at: time, window: 0.8), 0, "Turning back is precise again.")
        XCTAssertEqual(run.next(forward: false, at: time + 5, window: 0.8), 0, "So is a press after a pause.")
        XCTAssertEqual(NTVSeekRun.step(-10, previous: 0, duration: 7200), -10)
        XCTAssertEqual(NTVSeekRun.step(10, previous: 20, duration: 240), 20, "A short title keeps short steps.")
        XCTAssertEqual(NTVSeekRun.step(10, previous: 20, duration: 0), 10)
    }

    func testTouchScrubRejectsUnknownDurationAndInvalidSamples() {
        XCTAssertEqual(NTVScrubMotion.position(points: 100, viewportWidth: 1920, anchor: 10, duration: 0), 0)
        XCTAssertEqual(NTVScrubMotion.position(points: .nan, viewportWidth: 1920, anchor: 10, duration: 7200), 0)
        XCTAssertEqual(NTVScrubMotion.position(points: 100, viewportWidth: 0, anchor: 10, duration: 7200), 0)
        XCTAssertEqual(NTVScrubMotion.position(points: 100, viewportWidth: 1920, anchor: .nan, duration: 7200), 0)
        XCTAssertTrue(NTVScrubMotion.position(points: .greatestFiniteMagnitude, viewportWidth: .leastNonzeroMagnitude,
                                             anchor: 10, duration: .greatestFiniteMagnitude).isFinite)
    }

    func testOldProfileDecodePreservesSettings() throws {
        let data = Data(##"{"id":3,"name":"Invité","avatarColorHex":"#123456","avatarURL":"https://example.invalid/old.png","pinEnabled":true}"##.utf8)
        let profile = try JSONDecoder().decode(UserProfile.self, from: data)
        XCTAssertEqual(profile.id, 3)
        XCTAssertEqual(profile.avatarColorHex, "#123456")
        XCTAssertTrue(profile.pinEnabled)
        XCTAssertNil(profile.localAvatarID)
        XCTAssertEqual(profile.avatarURL, "https://example.invalid/old.png")
    }

    /// Owner's request, 5 Dec 2026: a launch profile skips "Qui regarde ?".
    @MainActor
    func testLaunchProfileOpensDirectlyButNeverSkipsItsPIN() throws {
        let defaults = UserDefaults.standard
        let keys = ["orivio.profiles.v1", "orivio.profiles.active", "ntv.profiles.startup.v1",
                    "orivio.profiles.deleted.v1"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        let stored = [UserProfile(id: 1, name: "Nicolas", avatarColorHex: "#123456"),
                      UserProfile(id: 2, name: "Invité", avatarColorHex: "#654321")]
        defaults.set(try JSONEncoder().encode(stored), forKey: keys[0])
        defaults.set(1, forKey: keys[1])
        defaults.removeObject(forKey: keys[2])
        defaults.removeObject(forKey: keys[3])
        let store = ProfileStore()
        XCTAssertEqual(store.launchEntry, .usual, "No choice yet: the usual chooser.")
        store.setStartupProfile(2)
        XCTAssertEqual(ProfileStore().launchEntry, .open(2), "The choice survives a relaunch.")
        store.setPinEnabled(id: 2, true)
        XCTAssertEqual(ProfileStore().launchEntry, .unlock(2), "A PIN is never skipped.")
        store.setStartupProfile(99)
        XCTAssertEqual(ProfileStore().launchEntry, .usual, "An unknown profile brings the chooser back.")
        store.setStartupProfile(2)
        store.delete(id: 2)
        XCTAssertNil(ProfileStore().startupProfileID, "A later profile reusing the id must not inherit it.")
        XCTAssertEqual(ProfileStore().launchEntry, .usual)
    }

    @MainActor
    func testLocalAvatarPersistsAndSurvivesRemoteSync() throws {
        let defaults = UserDefaults.standard
        let keys = ["orivio.profiles.v1", "orivio.profiles.active"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        let old = UserProfile(id: 1, name: "Nicolas", avatarColorHex: "#123456",
                              avatarID: "old", avatarURL: "https://example.invalid/old.png")
        defaults.set(try JSONEncoder().encode([old]), forKey: keys[0])
        defaults.set(1, forKey: keys[1])
        let store = ProfileStore()
        var pushes = 0
        store.onLocalChange = { pushes += 1 }
        store.setLocalAvatar(id: 1, avatar: .curls)
        XCTAssertEqual(pushes, 1, "The portrait follows the profile to the other devices.")
        XCTAssertEqual(store.active.accountAvatarID, NTVProfileAvatar.curls.id)
        XCTAssertEqual(ProfileStore().active.localAvatarID, NTVProfileAvatar.curls.id)
        store.replaceRemote([UserProfile(id: 1, name: "Nicolas", avatarColorHex: "#654321")])
        XCTAssertEqual(store.active.localAvatarID, NTVProfileAvatar.curls.id)
        XCTAssertEqual(store.active.avatarColorHex, "#654321")
        XCTAssertNil(store.avatarURL(for: store.active))
        store.setAvatar(id: 1, avatarID: nil)
        XCTAssertNil(ProfileStore().active.localAvatarID)
        XCTAssertNil(store.active.avatarURL)
        XCTAssertNil(store.avatarURL(for: store.active))
        XCTAssertNil(store.active.accountAvatarID)
        XCTAssertEqual(pushes, 2)
        for (sent, shown) in [("ntv.bob", NTVProfileAvatar.bob.id), ("ntv.zaza", NTVProfileAvatar.zaza.id),
                              ("ntv.alain", NTVProfileAvatar.alain.id), ("ntv.dylan", NTVProfileAvatar.dylan.id),
                              ("ntv.initial", nil)] as [(String, String?)] {
            store.replaceRemote([UserProfile(id: 1, name: "Nicolas", avatarColorHex: "#654321", avatarID: sent)])
            XCTAssertEqual(store.active.localAvatarID, shown, sent)
            XCTAssertNil(store.active.avatarID, sent)
        }
        XCTAssertEqual(pushes, 2, "What comes from the account is not sent back.")
    }

    func testEveryPortraitHasItsPicture() {
        for avatar in NTVProfileAvatar.allCases {
            XCTAssertNotNil(UIImage(named: avatar.assetName), avatar.id)
        }
    }

    func testFrenchTextsCoverCountsAndTheMessagesOfTheEngine() {
        XCTAssertEqual(NTVFrench.count(0, "titre"), "0 titre")
        XCTAssertEqual(NTVFrench.count(1, "titre"), "1 titre")
        XCTAssertEqual(NTVFrench.count(2, "titre"), "2 titres")
        XCTAssertEqual(NTVFrench.count(2, "titre vu", "titres vus"), "2 titres vus")
        XCTAssertEqual(NTVFrench.label("Off"), "Désactivé")
        XCTAssertEqual(NTVFrench.label("Netflix"), "Netflix")
        XCTAssertEqual(NTVFrench.genre("Sci-Fi & Fantasy"), "Science-fiction et fantastique")
        XCTAssertEqual(NTVFrench.catalogTitle("Popular - Movie · Addon"), "Films populaires · Addon")
        XCTAssertEqual(NTVFrench.catalogTitle("Popular"), "Populaires")
        XCTAssertEqual(NTVFrench.message("Imported 1 badge filters"), "Importé : 1 filtre de badges")
        XCTAssertEqual(NTVFrench.message("Synced 12 badge filters from your Orivio account"), "Récupéré du compte : 12 filtres de badges")
        XCTAssertEqual(NTVFrench.message("Trakt returned HTTP 503"), "Trakt a répondu par une erreur (HTTP 503).")
        XCTAssertEqual(NTVFrench.message("Message inconnu"), "Message inconnu")
        // These texts live in a file the secret scanner keeps untouched.
        for mode in CollectionLayoutMode.allCases {
            XCTAssertNotEqual(NTVFrench.label(mode.displayName), mode.displayName, mode.rawValue)
            XCTAssertNotEqual(NTVFrench.label(mode.summary), mode.summary, mode.rawValue)
        }
    }

    /// Detail capture, 13 Dec 2026: "1. Episode 1" and "Dec 3, 2026".
    func testEpisodeNamesAndDatesAreShownInFrench() {
        XCTAssertNil(EpisodeName.proper("Episode 4", episode: 4))
        XCTAssertNil(EpisodeName.proper(" épisode 4 ", episode: 4))
        XCTAssertNil(EpisodeName.proper("", episode: 4))
        XCTAssertNil(EpisodeName.proper(nil, episode: 4))
        XCTAssertEqual(EpisodeName.proper("Episode 1071", episode: 3), "Épisode 1071", "An absolute number says more than the code.")
        for real in ["Le dernier train", "Episode One", "Episode 4: The Return", "Pilot"] {
            XCTAssertEqual(EpisodeName.proper(real, episode: 4), real)
        }
        XCTAssertEqual(EpisodeName.listed("Episode 4", episode: 4), "Épisode 4")
        XCTAssertEqual(EpisodeName.listed("Le dernier train", episode: 4), "4. Le dernier train")
        XCTAssertEqual(EpisodeName.listed(nil, episode: nil), "Épisode")
        XCTAssertEqual(MetaVideo(id: "show:1:4", title: "Episode 4", season: 1, episode: 4).title, "Episode 4",
                       "Only the shown text changes, never the stored title.")
        XCTAssertEqual(DateFormat.airDate("2026-12-03"), "3 déc. 2026")
        XCTAssertEqual(DateFormat.releaseDate("2026-12-03T12:00:00Z"), "3 décembre 2026")
    }

    func testUpcomingEpisodeIsTheNextDatedOneWithinThirtyDays() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-14T18:00:00Z"))
        func episode(_ season: Int, _ number: Int, _ released: String?) -> MetaVideo {
            MetaVideo(id: "show:\(season):\(number)", title: nil, season: season, episode: number, released: released)
        }
        func next(_ episodes: [MetaVideo], watched: Set<String> = []) -> String? {
            NTVUpcomingEpisode.next(in: episodes, now: now) { watched.contains($0.id) }?.episode.id
        }
        let season = [episode(0, 1, "2026-12-15"), episode(2, 1, "2026-12-10"), episode(2, 3, "2026-12-24"),
                      episode(2, 2, "2026-12-17"), episode(2, 4, nil), episode(2, 5, "bientôt")]
        XCTAssertEqual(next(season), "show:2:2", "Neither an aired episode, nor a special, nor one without a date.")
        XCTAssertEqual(next(season, watched: ["show:2:2"]), "show:2:3")
        XCTAssertEqual(next([episode(3, 2, "2026-12-20"), episode(3, 1, "2026-12-20")]), "show:3:1", "A season out in one day starts at its first episode.")
        XCTAssertNil(next([episode(2, 1, "2027-03-01")]), "Too far to announce.")
        XCTAssertNil(next([episode(2, 1, "2026-12-10"), episode(2, 2, nil)]))
    }

    func testUpcomingDayLabels() throws {
        let iso = ISO8601DateFormatter()
        func label(_ aired: String, zone: String = "Europe/Paris", now: String = "2026-12-14T18:00:00Z") throws -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let show = WatchProgress(id: "show:1:1", metaID: "show", type: "series", name: "Série", poster: nil, background: nil,
                logo: nil, season: 1, episode: 1, episodeTitle: nil, positionSeconds: 0, durationSeconds: 1, streamURL: nil, updatedAt: Date())
            return NTVUpcomingEpisode(show: show, airDate: try XCTUnwrap(iso.date(from: aired)))
                .dayLabel(now: try XCTUnwrap(iso.date(from: now)), calendar: calendar)
        }
        XCTAssertEqual(try label("2026-12-14T21:00:00Z"), "Aujourd’hui")
        XCTAssertEqual(try label("2026-12-15T00:00:00Z"), "Demain")
        XCTAssertEqual(try label("2026-12-14T23:30:00Z"), "Demain", "Past midnight here.")
        XCTAssertEqual(try label("2026-12-17T00:00:00Z"), "Jeudi")
        XCTAssertEqual(try label("2026-12-20T00:00:00Z"), "Dimanche")
        XCTAssertEqual(try label("2026-12-21T00:00:00Z"), "21 déc.", "The same weekday as today would be read as today.")
        XCTAssertEqual(try label("2027-01-01T00:00:00Z"), "1er janv.")
        XCTAssertEqual(try label("2026-12-17T00:00:00Z", zone: "America/Los_Angeles"), "Jeudi", "A bare date keeps its written day.")
    }

    func testUpcomingEpisodesAreKeptPerProfile() {
        let show = WatchProgress(id: "show:1:2", metaID: "show", type: "series", name: "Série", poster: nil, background: nil,
            logo: nil, season: 1, episode: 2, episodeTitle: nil, positionSeconds: 0, durationSeconds: 1, streamURL: nil,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let saved = [NTVUpcomingEpisode(show: show, airDate: Date(timeIntervalSince1970: 1_800_000_000))]
        defer { UserDefaults.standard.removeObject(forKey: NTVUpcomingEpisode.key(987)) }
        NTVUpcomingEpisode.save(saved, profile: 987)
        XCTAssertEqual(NTVUpcomingEpisode.saved(profile: 987), saved)
        XCTAssertEqual(NTVUpcomingEpisode.saved(profile: 988), [])
        XCTAssertTrue(NTVUpcomingEpisode.key(987).hasSuffix(".p987"), "Deleting a profile sweeps what ends with its suffix.")
    }

    func testLibraryProposesOnlyNewCatalogTitlesAndDoesNotRepeatItself() {
        func meta(_ id: String, _ type: String = "movie", year: String? = nil) -> MetaItem {
            MetaItem(id: id, type: type, name: id, releaseInfo: year)
        }
        let items = [meta("seen"), meta("saved", "series"), meta("future", year: "2999"),
                     meta("a"), meta("b", "series"), meta("c", year: "2001")]
        // Started, seen or already in the library: no discovery.
        let excluded: Set<String> = ["seen", "saved"]
        var generator = SystemRandomNumberGenerator()
        func picks(_ from: [MetaItem] = items, series: Bool? = nil, proposed: Set<String> = [],
                   count: Int) -> [String] {
            LibraryView.proposals(from: from, wantsSeries: series, excluded: excluded, proposed: proposed,
                                  count: count, using: &generator).map(\.id)
        }
        for _ in 0..<20 {
            var proposed: Set<String> = [], order: [String] = []
            for _ in 0..<3 {
                guard let pick = picks(proposed: proposed, count: 1).first else { break }
                proposed.insert(pick)
                order.append(pick)
            }
            XCTAssertEqual(order.sorted(), ["a", "b", "c"], "Each new title once before any comes back.")
            XCTAssertEqual(picks(proposed: proposed, count: 1).count, 1)
            XCTAssertEqual(picks(proposed: ["a", "b"], count: 2).first, "c", "Titles not yet proposed come first.")
        }
        XCTAssertEqual(picks(count: LibraryView.selectionSize).sorted(), ["a", "b", "c"],
                       "A selection, each title once, never an excluded or unreleased one.")
        XCTAssertEqual(Set(picks(count: 2)).count, 2)
        XCTAssertEqual(picks(series: true, count: 1).first, "b", "The Séries chip proposes a series.")
        XCTAssertEqual(picks(series: true, count: 12), ["b"])
        XCTAssertNotEqual(picks(series: false, count: 1).first, "b", "The Films chip proposes a film.")
        XCTAssertFalse(picks(series: false, count: 12).contains("b"))
        XCTAssertTrue(picks(Array(items.prefix(3)), count: 12).isEmpty)
    }

    func testABareFutureDateIsNotAired() {
        func aired(_ released: String?) -> Bool {
            MetaVideo(id: "show:1:1", title: nil, season: 1, episode: 1, released: released).hasAired
        }
        XCTAssertFalse(aired("2999-01-01"), "TMDB writes bare dates: an episode still to come counted as aired.")
        XCTAssertFalse(aired("2999-01-01T00:00:00.000Z"))
        XCTAssertTrue(aired("2001-01-01"))
        XCTAssertTrue(aired("2001-01-01T00:00:00Z"))
        XCTAssertTrue(aired(nil))
        XCTAssertTrue(aired("bientôt"))
        XCTAssertEqual(DateFormat.airDate("2025-01-06"), DateFormat.airDate("2025-01-06T00:00:00.000Z"))
        XCTAssertNil(DateFormat.airDate("bientôt"))
    }

    func testCatalogNamesAreFrenchInSettings() {
        func name(_ name: String, _ type: String) -> String {
            ManifestCatalog(type: type, id: "top", name: name, extra: nil, extraRequired: nil, extraSupported: nil).displayName
        }
        XCTAssertEqual(name("Popular", "movie"), "Populaires · Films")
        XCTAssertEqual(name("Netflix", "series"), "Netflix · Séries")
        XCTAssertEqual(name("Films de Noël", "movie"), "Films de Noël")
        XCTAssertEqual(name("Popular - Series", "series"), "Séries populaires")
    }

    func testTVDoesNotBecomeMovieOrSeriesHomeRow() throws {
        let tv = try catalog(type: "tv")
        XCTAssertFalse(tv.appearsOnHome)
        XCTAssertTrue(tv.supportsSkip)
        XCTAssertEqual(tv.genreOptions, ["Sports", "Films"])
        XCTAssertTrue(try catalog(type: "movie").appearsOnHome)
        XCTAssertTrue(try catalog(type: "series").appearsOnHome)
    }

    @MainActor
    func testTVPaginationDeduplicatesAndStopsRepeatedPages() async throws {
        let addon = try fixtureAddon()
        let viewModel = LiveTVViewModel { _, _, _, skip in
            let ids = skip == nil ? ["a", "b"] : ["b", "c"]
            return ids.map { MetaItem(id: $0, type: "tv", name: $0) }
        }
        await viewModel.load(addons: [addon])
        let sectionID = try XCTUnwrap(viewModel.sections.first?.id)
        XCTAssertTrue(viewModel.sections[0].canLoadMore)
        await viewModel.loadMore(sectionID: sectionID)
        XCTAssertEqual(viewModel.sections[0].channels.map(\.id), ["a", "b", "c"])
        await viewModel.loadMore(sectionID: sectionID)
        XCTAssertFalse(viewModel.sections[0].canLoadMore)
        XCTAssertEqual(viewModel.sections[0].channels.count, 3)
        XCTAssertFalse(viewModel.sections[0].loadingMore)
    }

    @MainActor
    func testNewTVCategoryWinsOverLatePreviousRequest() async throws {
        let addon = try fixtureAddon()
        let gate = TVCategoryTestGate()
        let viewModel = LiveTVViewModel { _, _, genre, _ in
            await gate.started(genre)
            try await Task.sleep(nanoseconds: genre == nil ? 150_000_000 : 10_000_000)
            return [MetaItem(id: genre ?? "old", type: "tv", name: genre ?? "old")]
        }
        let old = Task { await viewModel.load(addons: [addon]) }
        while !(await gate.oldRequestStarted) { await Task.yield() }
        viewModel.selectedGenre = "Sports"
        await viewModel.load(addons: [addon])
        await old.value
        XCTAssertEqual(viewModel.sections.first?.channels.first?.id, "Sports")
        XCTAssertEqual(viewModel.selectedGenre, "Sports")
        XCTAssertFalse(viewModel.isLoading)
    }

    @MainActor
    func testTVPaginationCanRetryAfterNetworkFailure() async throws {
        let addon = try fixtureAddon()
        let fixture = TVPageRetryFixture()
        let viewModel = LiveTVViewModel { _, _, _, skip in try await fixture.page(skip: skip) }
        await viewModel.load(addons: [addon])
        let sectionID = try XCTUnwrap(viewModel.sections.first?.id)
        await viewModel.loadMore(sectionID: sectionID)
        XCTAssertEqual(viewModel.sections[0].channels.map(\.id), ["a"])
        XCTAssertNotNil(viewModel.sections[0].loadError)
        XCTAssertFalse(viewModel.sections[0].loadingMore)
        XCTAssertTrue(viewModel.sections[0].canLoadMore)
        await viewModel.loadMore(sectionID: sectionID)
        XCTAssertEqual(viewModel.sections[0].channels.map(\.id), ["a", "b"])
        XCTAssertNil(viewModel.sections[0].loadError)
        let offsets = await fixture.offsets
        XCTAssertEqual(offsets, [1, 1], "Retry must request the failed page, without skipping channels.")
    }

    @MainActor
    func testAHungTVCatalogDoesNotHoldThePageAndLaterFollowsTheOthers() async throws {
        let data = Data(#"{"id":"ntv.test.tv2","name":"Test TV","version":"1","types":["tv"],"resources":["catalog"],"catalogs":[{"type":"tv","id":"slow","name":"Lent"},{"type":"tv","id":"fast","name":"Rapide"}]}"#.utf8)
        let addon = InstalledAddon(manifestURL: "https://example.invalid/tv2/manifest.json",
                                   manifest: try JSONDecoder().decode(AddonManifest.self, from: data))
        let gate = TVSlowCatalogGate()
        let viewModel = LiveTVViewModel(patience: .milliseconds(20)) { _, catalog, _, _ in
            if catalog.id == "slow" { await gate.wait() }
            return [MetaItem(id: catalog.id, type: "tv", name: catalog.id)]
        }
        let load = Task { await viewModel.load(addons: [addon]) }
        for _ in 0..<500 where viewModel.sections.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(viewModel.sections.map(\.title), ["Rapide"])
        XCTAssertFalse(viewModel.isLoading)
        await gate.open()
        await load.value
        XCTAssertEqual(viewModel.sections.map(\.title), ["Rapide", "Lent"], "Rows already on screen must not move.")
    }

    private func catalog(type: String) throws -> ManifestCatalog {
        let data = Data("{\"type\":\"\(type)\",\"id\":\"channels\",\"extra\":[{\"name\":\"genre\",\"options\":[\"Sports\",\"Films\"]},{\"name\":\"skip\"}]}".utf8)
        return try JSONDecoder().decode(ManifestCatalog.self, from: data)
    }
    private func fixtureAddon() throws -> InstalledAddon {
        let data = Data(#"{"id":"ntv.test.tv","name":"Test TV","version":"1","types":["tv"],"resources":["catalog"],"catalogs":[{"type":"tv","id":"channels","extra":[{"name":"genre","options":["Sports","Films"]},{"name":"skip"}]}]}"#.utf8)
        return InstalledAddon(manifestURL: "https://example.invalid/manifest.json",
                              manifest: try JSONDecoder().decode(AddonManifest.self, from: data))
    }
}

private actor TVSlowCatalogGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private actor TVCategoryTestGate {
    private(set) var oldRequestStarted = false
    func started(_ genre: String?) { if genre == nil { oldRequestStarted = true } }
}

private actor CatalogPreviewFixture {
    private(set) var calls = 0
    func page() -> [MetaItem] {
        calls += 1
        return (0..<200).flatMap { index in
            [MetaItem(id: String(index), type: "movie", name: "Fixture"), MetaItem(id: String(index), type: "movie", name: "Duplicate")]
        }
    }
}
private actor TVPageRetryFixture {
    private(set) var offsets: [Int] = []
    func page(skip: Int?) throws -> [MetaItem] {
        guard let skip else { return [MetaItem(id: "a", type: "tv", name: "A")] }
        offsets.append(skip)
        if offsets.count == 1 { throw URLError(.notConnectedToInternet) }
        return [MetaItem(id: "b", type: "tv", name: "B")]
    }
}


@MainActor
final class NTVPlayerComfortTests: XCTestCase {
    func testTheNextEpisodeIsOfferedOnlyOnceItCanBeOut() throws {
        let now = try XCTUnwrap(ReleaseDateParser.parse("2026-12-01T20:00:00Z"))
        func offers(_ date: String?, unaired: Bool) -> Bool {
            let episode = MetaVideo(id: "show:1:2", title: nil, season: 1, episode: 2, released: date)
            return PlayerViewModel.offersNext(episode, allowUnaired: unaired, now: now)
        }
        XCTAssertTrue(offers("2026-11-24", unaired: false))
        XCTAssertTrue(offers(nil, unaired: false))
        XCTAssertFalse(offers("2026-12-02T10:00:00Z", unaired: false))
        XCTAssertTrue(offers("2026-12-02T10:00:00Z", unaired: true), "Some are out before their date.")
        XCTAssertFalse(offers("2026-12-08", unaired: true), "Next week's episode has no source yet.")
    }

    /// The retry counted its wait from the advance: a slow add-on used it up and
    /// the retry stopped a link that was still opening.
    func testNextEpisodeWaitsForItsSourcesBeforeCountingTheOpening() async {
        var searching = [true, true, false, false]
        let ready = await PlayerViewModel.waitForOpening(.milliseconds(5), poll: .milliseconds(5)) {
            searching.isEmpty ? false : searching.removeFirst()
        }
        XCTAssertTrue(ready)
        XCTAssertTrue(searching.isEmpty, "Two polls while searching, then the check after the wait.")
    }

    func testNextEpisodeWaitsAgainWhenAnotherSearchStarts() async {
        // Nothing searching, then a failover starts during the wait.
        var searching = [false, true, true, false, false]
        let ready = await PlayerViewModel.waitForOpening(.milliseconds(5), poll: .milliseconds(5)) {
            searching.isEmpty ? false : searching.removeFirst()
        }
        XCTAssertTrue(ready)
        XCTAssertTrue(searching.isEmpty)
    }

    func testNextEpisodeGivesUpOnASearchThatNeverEnds() async {
        let ready = await PlayerViewModel.waitForOpening(.milliseconds(5), poll: .milliseconds(1), searchLimit: 3) { true }
        XCTAssertFalse(ready)
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "ntv.player.comfort.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
    private let now = Date(timeIntervalSince1970: 1_750_000_000)
    private func row(_ id: String = "film", position: Double = 180) -> WatchProgress {
        WatchProgress(id: id, metaID: id, type: "movie", name: "Film", poster: nil,
            background: nil, logo: nil, season: nil, episode: nil, episodeTitle: nil,
            positionSeconds: position, durationSeconds: 3600, updatedAt: now)
    }
    func testDefaultLatestOffersProgressAfterAVoluntaryExitOnlyOncePerProcess() throws {
        try withDefaults { defaults in
            let live = NTVResumeSuggestion(defaults: defaults), session = UUID()
            XCTAssertEqual(live.mode(profile: 1), .latest)
            live.record(id: "film", profile: 1, session: session, position: 180, duration: 3600, now: now)
            live.clear(profile: 1, session: session)
            XCTAssertNil(defaults.data(forKey: ProfileScopedDefaults.key("ntv.resume.marker.v2", 1)))
            let relaunched = NTVResumeSuggestion(defaults: defaults)
            XCTAssertNil(relaunched.claim(profile: 1, items: [row("finished", position: 3590)], now: now))
            XCTAssertEqual(relaunched.claim(profile: 1, items: [row()], now: now)?.id, "film")
            XCTAssertNil(relaunched.claim(profile: 1, items: [row()], now: now))
            XCTAssertEqual(NTVResumeSuggestion(defaults: defaults).claim(profile: 1, items: [row()], now: now)?.id, "film")
        }
    }
    func testOnlyANewProcessCanClaimAnInterruptedPlayback() throws {
        try withDefaults { defaults in
            let live = NTVResumeSuggestion(defaults: defaults)
            live.setMode(.interrupted, profile: 1)
            live.record(id: "film", profile: 1, session: UUID(), position: 180, duration: 3600, now: now)
            XCTAssertNil(live.claim(profile: 1, items: [row()], now: now), "Returning from PiP or changing tabs is not a crash.")
            let relaunched = NTVResumeSuggestion(defaults: defaults)
            XCTAssertNil(relaunched.claim(profile: 1, items: [], now: now))
            XCTAssertEqual(relaunched.claim(profile: 1, items: [row()], now: now)?.id, "film")
            XCTAssertNil(NTVResumeSuggestion(defaults: defaults).claim(profile: 1, items: [row()], now: now))
        }
    }
    func testVoluntaryExitDoesNotSuggestResumeOnRelaunch() throws {
        try withDefaults { defaults in
            let live = NTVResumeSuggestion(defaults: defaults), session = UUID()
            live.setMode(.interrupted, profile: 1)
            live.record(id: "film", profile: 1, session: session, position: 180, duration: 3600, now: now)
            live.clear(profile: 1, session: session)
            XCTAssertNil(NTVResumeSuggestion(defaults: defaults).claim(profile: 1, items: [row()], now: now))
        }
    }
    func testLateTeardownCannotClearTheReplacementPlayersMarker() throws {
        try withDefaults { defaults in
            let live = NTVResumeSuggestion(defaults: defaults), old = UUID(), replacement = UUID()
            live.setMode(.interrupted, profile: 1)
            live.record(id: "old", profile: 1, session: old, position: 180, duration: 3600, now: now)
            live.record(id: "new", profile: 1, session: replacement, position: 180, duration: 3600, now: now)
            live.clear(profile: 1, session: old)
            XCTAssertEqual(NTVResumeSuggestion(defaults: defaults).claim(profile: 1, items: [row("new")], now: now)?.id, "new")
        }
    }
    func testResumePreferencesAndInterruptionMarkersAreProfileScoped() throws {
        try withDefaults { defaults in
            let live = NTVResumeSuggestion(defaults: defaults)
            live.setMode(.off, profile: 1)
            live.setMode(.latest, profile: 2)
            live.setMode(.interrupted, profile: 3)
            live.record(id: "film", profile: 1, session: UUID(), position: 180, duration: 3600, now: now)
            let relaunched = NTVResumeSuggestion(defaults: defaults)
            XCTAssertEqual(relaunched.mode(profile: 1), .off)
            XCTAssertEqual(relaunched.mode(profile: 2), .latest)
            XCTAssertEqual(relaunched.mode(profile: 3), .interrupted)
            XCTAssertNil(relaunched.claim(profile: 1, items: [row()], now: now))
            XCTAssertNotNil(relaunched.claim(profile: 2, items: [row()], now: now))
            XCTAssertNil(relaunched.claim(profile: 3, items: [row()], now: now))
            relaunched.purge(profile: 2)
            XCTAssertEqual(relaunched.mode(profile: 2), .latest)
        }
    }
    func testFinishedContentCannotBecomeAnInterruptionOffer() throws {
        try withDefaults { defaults in
            let live = NTVResumeSuggestion(defaults: defaults), session = UUID()
            live.setMode(.interrupted, profile: 1)
            live.record(id: "film", profile: 1, session: session, position: 180, duration: 3600, now: now)
            live.record(id: "film", profile: 1, session: session, position: 3590, duration: 3600, now: now)
            XCTAssertNil(NTVResumeSuggestion(defaults: defaults).claim(profile: 1, items: [row()], now: now))
        }
    }
    func testInterruptionMarkersHaveNoRawIdentifiersAndDoNotInvalidateHomeOnSave() throws {
        try withDefaults { defaults in
            let live = NTVResumeSuggestion(defaults: defaults), id = "https://example.invalid/private/fixture"
            live.setMode(.interrupted, profile: 1)
            let initialRevision = live.revision
            live.record(id: id, profile: 1, session: UUID(), position: 180, duration: 3600, now: now)
            let data = try XCTUnwrap(defaults.data(forKey: ProfileScopedDefaults.key("ntv.resume.marker.v2", 1)))
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(id))
            XCTAssertEqual(live.revision, initialRevision, "Periodic progress must not invalidate the Home prompt subtree.")
            XCTAssertEqual(NTVResumeSuggestion(defaults: defaults).claim(profile: 1, items: [row(id)], now: now)?.id, id)
        }
    }
    func testExpiredOrFinishedSavedRowsDoNotConsumeAnUnrelatedOffer() throws {
        try withDefaults { defaults in
            let live = NTVResumeSuggestion(defaults: defaults)
            live.setMode(.interrupted, profile: 1)
            live.record(id: "film", profile: 1, session: UUID(), position: 180, duration: 3600, now: now.addingTimeInterval(-31 * 86400))
            XCTAssertNil(NTVResumeSuggestion(defaults: defaults).claim(profile: 1, items: [row()], now: now))
            defaults.set(Data(repeating: 0, count: 1025), forKey: ProfileScopedDefaults.key("ntv.resume.marker.v2", 1))
            XCTAssertNil(NTVResumeSuggestion(defaults: defaults).claim(profile: 1, items: [row()], now: now))
        }
    }
    func testTransportStaysVisibleAcrossEveryBusyOrPausedState() {
        XCTAssertTrue(NTVTransportIdlePolicy.canHide(playing: true, buffering: false, switching: false, scrubbing: false, seeking: false))
        for flags in [(false,false,false,false,false),(true,true,false,false,false),
                      (true,false,true,false,false),(true,false,false,true,false),(true,false,false,false,true)] {
            XCTAssertFalse(NTVTransportIdlePolicy.canHide(playing: flags.0, buffering: flags.1, switching: flags.2, scrubbing: flags.3, seeking: flags.4))
        }
    }
    func testTrackLanguageMetadataWinsOverAnAmbiguousLabel() {
        let options = [TrackOption(id: "one", displayName: "French commentary", payload: .off, languageCode: "eng"),
                       TrackOption(id: "two", displayName: "Français SDH", payload: .off)]
        let groups = NTVTrackLanguageGroup.build(options)
        XCTAssertEqual(groups.first { $0.id == "en" }?.options.map(\.id), ["one"])
        XCTAssertEqual(groups.first { $0.id == "fr" }?.options.map(\.id), ["two"])
    }
    func testSubtitleProviderNameCannotInventATrackLanguage() {
        let groups = NTVTrackLanguageGroup.build([
            TrackOption(id: "sub-off", displayName: "Off", payload: .off),
            TrackOption(id: "unknown", displayName: "Track 1 · French Provider", payload: .off),
            TrackOption(id: "fr", displayName: "fr · Provider", payload: .off),
            TrackOption(id: "fr-sdh", displayName: "French (SDH) · Provider", payload: .off)])
        XCTAssertEqual(groups.map(\.id), ["fr", "und"])
        XCTAssertEqual(groups.first?.options.map(\.id), ["fr", "fr-sdh"])
        XCTAssertEqual(groups.last?.options.map(\.id), ["unknown"])
    }
    /// Owner's TV, 26 Dec 2026: the picker read "Arabic · 6 pistes".
    func testTrackLanguagesReadInFrenchWithoutTouchingTheTracks() {
        let arabic = TrackOption(id: "ar", displayName: "Arabic · OpenSubtitles", payload: .off)
        let sdh = TrackOption(id: "fr", displayName: "French (SDH) · Provider", payload: .off)
        let groups = NTVTrackLanguageGroup.build([arabic, sdh])
        XCTAssertEqual(groups.map(\.title), ["Arabe", "Français"])
        XCTAssertEqual(groups.first?.shownLabel(arabic), "Arabe · OpenSubtitles")
        XCTAssertEqual(groups.last?.shownLabel(sdh), "Français (SDH) · Provider")
        XCTAssertEqual(groups.first?.options.first?.displayName, "Arabic · OpenSubtitles", "Labels are matched again later.")
        XCTAssertEqual(AudioLanguageMatch.frenchName(for: "bul"), "Bulgare")
        XCTAssertEqual(AudioLanguageMatch.frenchName(for: "orig"), "Voix originale")
    }
    @MainActor func testSpotlightTranslatesATitleShownBeforeTheTranslatorArrives() async {
        let hero = HeroFocus()
        hero.item = MetaItem(id: "tt1", type: "movie", name: "Dune", description: "English")
        hero.localize = { _ in "Français" }
        for _ in 0..<50 where hero.item?.description != "Français" { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(hero.item?.description, "Français")
    }
    func testArrivingTracksRetainLanguageAndTrackIdentities() {
        let french = TrackOption(id: "fr", displayName: "French", payload: .off)
        let before = NTVTrackLanguageGroup.build([french])
        let after = NTVTrackLanguageGroup.build([TrackOption(id: "en", displayName: "English", payload: .off), french])
        XCTAssertEqual(before.first?.id, after.first { $0.id == "fr" }?.id)
        XCTAssertEqual(before.first?.options.map(\.id), after.first { $0.id == "fr" }?.options.map(\.id))
    }
    func testNewSeasonIsDifferentFromBackCatalogueAndFutureEpisodes() {
        func ep(_ season: Int, _ episode: Int, _ date: String) -> MetaVideo {
            MetaVideo(id: "\(season):\(episode)", title: nil, season: season, episode: episode, released: date)
        }
        let started = ReleaseDateParser.parse("2025-01-01")!, today = ReleaseDateParser.parse("2025-06-01")!
        let episodes = [ep(1,1,"2024-01-01"), ep(1,2,"2024-02-01"), ep(2,1,"2025-05-01"),
                        ep(2,1,"2025-05-01"), ep(2,2,"2025-07-01")]
        let result = NTVEpisodeReleaseStatus.resolve(episodes: episodes, startedAt: started,
            reached: [SeasonEpisode(season: 1, episode: 1)], now: today)
        XCTAssertEqual(result, NTVEpisodeReleaseStatus(count: 1, newSeason: 2), "Do not count duplicate specials, back catalogue or future episodes.")
        XCTAssertEqual(result.label, "Nouvelle saison · S2")
    }
    func testFutureWatchedMarkersDoNotHideActuallyNewEpisodes() {
        let first = MetaVideo(id: "1", title: nil, season: 1, episode: 1, released: "2024-01-01")
        let next = MetaVideo(id: "2", title: nil, season: 1, episode: 2, released: "2025-05-01")
        let future = MetaVideo(id: "3", title: nil, season: 1, episode: 3, released: "2028-01-01")
        let result = NTVEpisodeReleaseStatus.resolve(episodes: [first,next,future], startedAt: ReleaseDateParser.parse("2025-01-01"),
            reached: [SeasonEpisode(season: 1, episode: 1), SeasonEpisode(season: 1, episode: 3)],
            now: ReleaseDateParser.parse("2025-06-01")!)
        XCTAssertEqual(result, NTVEpisodeReleaseStatus(count: 1, newSeason: nil))
        XCTAssertEqual(result.label, "Nouvel épisode")
    }
    func testUnknownAirDatesOrHistoryDoNotInventReleaseBadges() {
        let unknown = MetaVideo(id: "unknown", title: nil, season: 2, episode: 1)
        XCTAssertEqual(NTVEpisodeReleaseStatus.resolve(episodes: [unknown], startedAt: now,
            reached: [SeasonEpisode(season: 1, episode: 1)], now: now), .none)
        XCTAssertEqual(NTVEpisodeReleaseStatus.resolve(episodes: [], startedAt: nil, reached: [], now: now), .none)
    }
    func testRuntimeUsesOneFrenchFormatForEveryAddonSpelling() {
        func label(_ runtime: String) -> String? {
            MetaItem(id: "r", type: "movie", name: "R", runtime: runtime).runtimeFormatted
        }
        XCTAssertEqual(label("109 min"), "1 h 49 min")
        XCTAssertEqual(label("1h49min"), "1 h 49 min")
        XCTAssertEqual(label("2 hr"), "2 h")
        XCTAssertEqual(label("55"), "55 min")
        XCTAssertEqual(label("inconnue"), "inconnue")
    }
    func testAbsoluteEpisodeDisplayRequiresExplicitMetadataAndRoundTrips() throws {
        let base = MetaVideo(id: "anime", title: nil, season: 2, episode: 2, originalEpisode: 26)
        XCTAssertEqual(base.displayEpisodeCode, "S2:E2", "Linked-special numbering is not an absolute anime number.")
        let data = Data(#"{"id":"anime","season":2,"episode":2,"absolute_number":26}"#.utf8)
        let explicit = try JSONDecoder().decode(MetaVideo.self, from: data)
        XCTAssertEqual(explicit.displayEpisodeCode, "S2:E2 · Ép. 26")
        XCTAssertEqual(try JSONDecoder().decode(MetaVideo.self, from: JSONEncoder().encode(explicit)).absoluteEpisode, 26)
        XCTAssertNil(MetaVideo(id: "bad", title: nil, season: 2, episode: 2, absoluteEpisode: -1).absoluteEpisode)
    }
}

@MainActor
final class NTVSourceNameTests: XCTestCase {
    func testSourceNameDropsTheQualityItsGroupAlreadyShows() {
        func name(_ value: String, _ resolution: String?) -> String { StreamRowView.withoutQuality(value, resolution: resolution) }
        XCTAssertEqual(name("1080p · Une seconde version", "1080p"), "Une seconde version")
        XCTAssertEqual(name("Torrentio · 4k DV | HDR", "2160p"), "Torrentio · DV | HDR")
        XCTAssertEqual(name("Torrentio · 1080p", "1080p"), "Torrentio")
        XCTAssertEqual(name("1080pFlix · Source", "1080p"), "1080pFlix · Source", "Part of a word is not the quality.")
        XCTAssertEqual(name("720p · Une version", "1080p"), "720p · Une version", "Only the group's own quality goes.")
        XCTAssertEqual(name("1080p", "1080p"), "1080p", "A name that is only the quality stays whole.")
        XCTAssertEqual(name("Source sans définition", nil), "Source sans définition")
    }

    private func entry(_ name: String, file: String? = nil) -> StreamEntry {
        StreamEntry(addonName: "Démonstration", stream: Stream(
            name: name, title: nil, description: nil, url: "https://example.invalid/source.mp4",
            infoHash: nil, behaviorHints: StreamBehaviorHints(videoSize: nil, filename: file)))
    }

    /// Owner's request, 6 Dec 2026: no "Qualité non précisée" rows.
    func testSourcesWithoutQualityAreHiddenUnlessNoneGiveIt() {
        let mixed = [entry("1080p · Une version"), entry("Source sans définition"), entry("720p · Une autre")]
        XCTAssertEqual(SourceSelection.withKnownQuality(mixed).map(\.displayName).count, 2)
        XCTAssertTrue(SourceSelection.withKnownQuality(mixed).allSatisfy { $0.resolutionLabel != nil })
        let unknown = [entry("Source sans définition"), entry("Autre source")]
        XCTAssertEqual(SourceSelection.withKnownQuality(unknown).count, 2, "Nothing would be left to play.")
    }

    func testSourceRowNamesDolbyVisionAndHDR() {
        XCTAssertEqual(entry("2160p · REMUX DV HDR10").videoRangeLabel, "Dolby Vision")
        XCTAssertEqual(entry("2160p · Dolby Vision").videoRangeLabel, "Dolby Vision")
        XCTAssertEqual(entry("2160p · REMUX HDR10").videoRangeLabel, "HDR")
        XCTAssertNil(entry("1080p · REMUX").videoRangeLabel)
        // Owner, 6 Dec 2026: the range was only in the file name.
        XCTAssertEqual(entry("2160p · REMUX", file: "Film.2026.2160p.REMUX.DV.HDR10.mkv").videoRangeLabel, "Dolby Vision")
        XCTAssertEqual(entry("2160p · REMUX", file: "Film_2026_2160p_HDR10+_x265.mkv").videoRangeLabel, "HDR")
        XCTAssertEqual(entry("2160p · DolbyVision").videoRangeLabel, "Dolby Vision")
        XCTAssertEqual(entry("2160p · DV_HDR10").videoRangeLabel, "Dolby Vision")
        XCTAssertNil(entry("720p · DVDRip").videoRangeLabel)
        XCTAssertNil(entry("1080p · HDRip").videoRangeLabel)
    }
}

/// Audit D6: which title logos give way to the title in text.
final class NTVLogoShapeTests: XCTestCase {
    /// An alpha map with opaque rectangles (x, y, width, height).
    private func map(_ width: Int, _ height: Int, _ boxes: [(Int, Int, Int, Int)]) -> [UInt8] {
        var alpha = [UInt8](repeating: 0, count: width * height)
        for (x0, y0, w, h) in boxes {
            for y in y0 ..< y0 + h { for x in x0 ..< x0 + w { alpha[y * width + x] = 255 } }
        }
        return alpha
    }

    private func verdict(_ width: Int, _ height: Int, _ boxes: [(Int, Int, Int, Int)]) -> NTVLogoShape.Verdict {
        NTVLogoShape.verdict(alpha: map(width, height, boxes), width: width, height: height)
    }

    func testTwoLinesSetOffFromEachOtherGiveWayToText() {
        // "YOU CAN SEE" pushed right over a wider "EVERYTHING" that starts left.
        XCTAssertEqual(verdict(240, 80, [(90, 5, 120, 30), (10, 45, 170, 30)]), .useText)
    }

    func testStackedLinesSharingAnEdgeOrACentreAreKept() {
        XCTAssertEqual(verdict(240, 80, [(10, 5, 120, 30), (10, 45, 200, 30)]), .keep, "Left-aligned.")
        XCTAssertEqual(verdict(240, 80, [(60, 5, 120, 30), (20, 45, 200, 30)]), .keep, "Centred.")
        XCTAssertEqual(verdict(240, 80, [(100, 5, 120, 30), (20, 45, 200, 30)]), .keep, "Right-aligned.")
    }

    func testASmallTaglineIsNotASecondLine() {
        XCTAssertEqual(verdict(240, 80, [(10, 5, 220, 50), (150, 64, 60, 10)]), .keep)
    }

    func testOneLineIsKeptUnlessFarTooWide() {
        XCTAssertEqual(verdict(240, 60, [(10, 10, 220, 40)]), .keep)
        XCTAssertEqual(verdict(240, 20, [(0, 4, 240, 12)]), .useText, "20 to 1: the letters would be tiny.")
    }

    func testTheDotOfAnIDoesNotSplitALine() {
        XCTAssertEqual(verdict(240, 60, [(100, 5, 6, 6), (10, 13, 220, 40)]), .keep)
    }

    func testAnEmptyOrOpaqueMapIsKept() {
        XCTAssertEqual(verdict(240, 60, []), .keep)
        XCTAssertEqual(verdict(240, 60, [(0, 0, 240, 60)]), .keep, "A logo on a solid plate is one block.")
    }
}
