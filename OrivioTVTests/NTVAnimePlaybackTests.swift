import XCTest
@testable import OrivioTV

extension NTVAnimeTests {
    private func playbackMedia(_ format: String = "TV") throws -> NTVAnimeMedia {
        try JSONDecoder().decode(NTVAnimeMedia.self, from: Data("{\"id\":1,\"title\":{\"romaji\":\"Titre test\"},\"format\":\"\(format)\",\"isAdult\":false}".utf8))
    }
    private func addon(types: [String], prefixes: [String], enabled: Bool = true, resource: String = "meta") -> InstalledAddon {
        InstalledAddon(manifestURL: "https://example.invalid/manifest.json",
            manifest: AddonManifest(id: "fixture", name: "Fixture", version: "1", description: nil,
                logo: nil, types: types, idPrefixes: nil, catalogs: nil,
                resources: [.detailed(name: resource, types: types, idPrefixes: prefixes)]), enabled: enabled)
    }

    func testExactIMDbMappingOpensTheSharedDetailWithoutInventingEpisodes() throws {
        let item = try NTVAnimePlaybackResolver.item(from: Data(#"{"anilist":1,"imdb":"tt0213338","kitsu":1,"media":"TV","themoviedb-season":3}"#.utf8),
            media: playbackMedia(), addons: [addon(types: ["series"], prefixes: ["tt"])])
        XCTAssertEqual(item?.id, "tt0213338")
        XCTAssertEqual(item?.type, "series")
        XCTAssertNil(item?.videos, "The shared detail must load real episode IDs, never invent season/episode numbers.")
        XCTAssertTrue(item.map(NTVAnimeDomain.contains) ?? false)
    }

    func testMovieAndKitsuRoutesRespectEnabledMetadataResourceCapabilities() throws {
        let data = Data(#"{"anilist":1,"imdb":"tt0213338","kitsu":42,"media":"MOVIE"}"#.utf8)
        XCTAssertEqual(try NTVAnimePlaybackResolver.item(from: data, media: playbackMedia("MOVIE"),
            addons: [addon(types: ["movie"], prefixes: ["tt"])])?.type, "movie")
        let series = Data(#"{"anilist":1,"imdb":"tt0213338","kitsu":42,"media":"TV"}"#.utf8)
        let item = try NTVAnimePlaybackResolver.item(from: series, media: playbackMedia(),
            addons: [addon(types: ["series"], prefixes: ["tt"], enabled: false), addon(types: ["anime"], prefixes: ["kitsu:"])])
        XCTAssertEqual(item?.id, "kitsu:42")
        XCTAssertEqual(item?.type, "anime")
        let kitsu = addon(types: ["anime"], prefixes: ["kitsu:"])
        let kitsuStreams = addon(types: ["anime"], prefixes: ["kitsu:"], resource: "stream")
        XCTAssertEqual(try NTVAnimePlaybackResolver.item(from: series, media: playbackMedia(),
            addons: [addon(types: ["series"], prefixes: ["tt"]), kitsu, kitsuStreams])?.id, "kitsu:42",
            "IMDb metadata alone must not bypass the installed anime stream provider.")
        XCTAssertNil(try NTVAnimePlaybackResolver.item(from: data, media: playbackMedia("MOVIE"), addons: [addon(types: ["series"], prefixes: ["tt"])]))
    }

    func testAWebSeriesOpensAsASeriesButASpecialDoesNot() throws {
        let addons = [addon(types: ["series"], prefixes: ["tt"])]
        let web = Data(#"{"anilist":1,"imdb":"tt12590266","media":"ONA","themoviedb":105248,"themoviedb-season":1}"#.utf8)
        let item = try NTVAnimePlaybackResolver.item(from: web, media: playbackMedia(), addons: addons)
        XCTAssertEqual(item?.id, "tt12590266")
        XCTAssertEqual(item?.type, "series")
        XCTAssertEqual(NTVAnimePlaybackResolver.tmdbTitle(from: web, media: try playbackMedia())?.1, "series")
        let special = Data(#"{"anilist":1,"imdb":"tt12590266","media":"OVA","themoviedb":5,"themoviedb-season":0}"#.utf8)
        XCTAssertNil(try NTVAnimePlaybackResolver.item(from: special, media: playbackMedia(), addons: addons))
    }

    func testUnmappedMismatchedAndMalformedIDsFallBackWithoutTitleGuessing() throws {
        for json in [#"{"anilist":2,"imdb":"tt0213338","media":"TV"}"#,
                     #"{"anilist":1,"imdb":"tt1:1:2","kitsu":-1,"media":"TV"}"#,
                     #"{"anilist":1,"imdb":null,"kitsu":null,"media":"TV"}"#,
                     #"{"anilist":1,"imdb":"tt0213338","media":"UNKNOWN"}"#] {
            XCTAssertNil(try NTVAnimePlaybackResolver.item(from: Data(json.utf8), media: playbackMedia(),
                addons: [addon(types: ["series"], prefixes: ["tt"])]))
        }
        XCTAssertNil(try NTVAnimePlaybackResolver.item(from: Data(#"{"anilist":1,"imdb":"tt0213338","media":"TV"}"#.utf8), media: playbackMedia(), addons: []))
        XCTAssertNil(try NTVAnimePlaybackResolver.item(from: Data(repeating: 32, count: (16 << 10) + 1),
            media: playbackMedia(), addons: [addon(types: ["series"], prefixes: ["tt"])]))
        XCTAssertThrowsError(try NTVAnimePlaybackResolver.item(from: Data("invalid".utf8),
            media: playbackMedia(), addons: [addon(types: ["series"], prefixes: ["tt"])]))
    }

    @MainActor
    func testSummaryIsReadInFrenchThroughTheMappedTMDBTitle() async throws {
        let media = try JSONDecoder().decode(NTVAnimeMedia.self, from: Data(
            #"{"id":987654,"title":{"romaji":"Titre test"},"description":"English text","format":"TV","isAdult":false}"#.utf8))
        let mapped = Data(#"{"anilist":987654,"media":"TV","themoviedb":209867}"#.utf8)
        let missing = await NTVAnimePlaybackResolver.summary(media, load: { _ in mapped }, overview: { _, _ in nil })
        XCTAssertEqual(missing, "English text", "No French summary: AniList's own one rather than nothing.")
        let french = await NTVAnimePlaybackResolver.summary(media, load: { _ in mapped }, overview: { id, type in
            id == "tmdb:209867" && type == "series" ? "Texte français" : nil
        })
        XCTAssertEqual(french, "Texte français")
        XCTAssertEqual(NTVAnimePlaybackResolver.knownSummary(media), "Texte français")

        for json in [#"{"anilist":1,"media":"TV","themoviedb":5}"#, #"{"anilist":987654,"media":"TV","themoviedb":null}"#,
                     #"{"anilist":987654,"media":"OTHER","themoviedb":5}"#, "invalid"] {
            XCTAssertNil(NTVAnimePlaybackResolver.tmdbTitle(from: Data(json.utf8), media: media))
        }
    }

    func testLookupUsesOnlyThePublicAniListIDAndPropagatesCancellation() async throws {
        let value = try playbackMedia()
        let addons = [addon(types: ["series"], prefixes: ["tt"])]
        let item = try await NTVAnimePlaybackResolver.resolve(value, addons: addons) { request in
            XCTAssertEqual(request.url?.absoluteString, "https://arm.haglund.dev/api/v2/ids?source=anilist&id=1")
            XCTAssertLessThanOrEqual(request.timeoutInterval, 8)
            return Data(#"{"anilist":1,"imdb":"tt0213338","media":"TV"}"#.utf8)
        }
        XCTAssertEqual(item?.id, "tt0213338")
        do {
            _ = try await NTVAnimePlaybackResolver.resolve(value, addons: addons) { _ in throw CancellationError() }
            XCTFail("A cancelled lookup must not navigate to a fallback detail.")
        } catch is CancellationError {} catch { XCTFail("Unexpected error type") }
    }
}
