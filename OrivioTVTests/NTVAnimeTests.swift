import XCTest
@testable import OrivioTV

final class NTVAnimeTests: XCTestCase {
    func testAnimeDomainUsesExplicitProviderHintsInsteadOfAnimationOrTitleGuessing() {
        XCTAssertTrue(NTVAnimeDomain.contains(MetaItem(id: "fixture", type: "anime", name: "Titre")))
        XCTAssertTrue(NTVAnimeDomain.contains(MetaItem(id: "kitsu:123", type: "series", name: "Titre")))
        XCTAssertTrue(NTVAnimeDomain.contains(MetaItem(id: "fixture", type: "movie", name: "Titre", genres: ["Animés", "Action"])))
        XCTAssertTrue(NTVAnimeDomain.contains(MetaItem(id: "fixture", type: "series", name: "Titre", genres: ["Japanese Animation"])))
        XCTAssertFalse(NTVAnimeDomain.contains(MetaItem(id: "fixture", type: "movie", name: "Film d’animation", genres: ["Animation", "Family"])))
        XCTAssertFalse(NTVAnimeDomain.contains(MetaItem(id: "fixture", type: "movie", name: "Anime dans le titre", genres: ["Documentary"])))
        XCTAssertTrue(MetaItem(id: "kitsu:123", type: "anime", name: "Série").isSeries)
        XCTAssertFalse(MetaItem(id: "fixture", type: "movie", name: "Film", genres: ["Anime"]).isSeries)
    }

    @MainActor
    func testSearchStateDoesNotCarryResultsAcrossProfiles() {
        let model = SearchViewModel(includesAnime: true)
        model.query = "Ancienne recherche"
        model.results = [MetaItem(id: "fixture", type: "anime", name: "Titre du profil précédent")]
        model.trending = model.results
        model.resetForProfile()
        XCTAssertTrue(model.query.isEmpty)
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertTrue(model.trending.isEmpty)
        XCTAssertFalse(model.isSearching)
    }

    @MainActor
    func testAnimeRecognitionPersistsPerProfileAndKeepsMovieAndSeriesIDsDistinct() throws {
        let suite = "ntv.anime.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sparse = MetaItem(id: "tmdb:123", type: "series", name: "Titre")
        let store = NTVAnimeLibrary(defaults: defaults)
        XCTAssertFalse(store.contains(sparse, profile: 1))
        store.remember(sparse, profile: 1)
        store.remember(sparse, profile: 1)
        XCTAssertEqual(store.revision, 1, "A duplicate selection must not republish the library.")
        XCTAssertTrue(store.contains(MetaItem(id: "tmdb:123", type: "tv", name: "Autre nom"), profile: 1))
        XCTAssertFalse(store.contains(MetaItem(id: "tmdb:123", type: "movie", name: "Film"), profile: 1))
        XCTAssertFalse(store.contains(sparse, profile: 2))
        XCTAssertTrue(NTVAnimeLibrary(defaults: defaults).contains(sparse, profile: 1))
        XCTAssertTrue(store.contains(MetaItem(id: "simkl_upnext_tmdb:123_S1E2", type: "series", name: "Épisode"), profile: 1))
        XCTAssertFalse(String(describing: defaults.dictionaryRepresentation()).contains("Autre nom"), "Persist identifiers only, not metadata or URLs.")
        XCTAssertFalse(String(describing: defaults.dictionaryRepresentation()).contains("tmdb:123"), "Persist opaque digests rather than raw addon identifiers.")
        store.forget(sparse, profile: 2)
        XCTAssertTrue(store.contains(sparse, profile: 1), "A different profile cannot undo this profile’s classification.")
        store.forget(sparse, profile: 1)
        XCTAssertFalse(NTVAnimeLibrary(defaults: defaults).contains(sparse, profile: 1))
    }

    @MainActor
    func testGeneralCatalogDoesNotOfferAnExplicitAnimeShelf() throws {
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: Data(#"{"id":"fixture","name":"Fixture","version":"1","types":["series"],"resources":["catalog"],"catalogs":[{"type":"series","id":"all","name":"Populaires"},{"type":"series","id":"anime-top","name":"Animés"},{"type":"series","id":"animation","name":"Animation"}]}"#.utf8))
        let addon = InstalledAddon(manifestURL: "https://example.invalid/manifest.json", manifest: manifest)
        let model = NTVCatalogBrowserModel()
        model.configure(addons: [addon], type: "series", scope: "fixture")
        XCTAssertEqual(model.sources.map(\.catalog.id), ["all", "animation"])
    }

    @MainActor
    func testFilteringAnimeDoesNotRepeatTheFirstPageOrHideLaterMovies() async throws {
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: Data(#"{"id":"fixture","name":"Fixture","version":"1","types":["movie"],"resources":["catalog"],"catalogs":[{"type":"movie","id":"all"}]}"#.utf8))
        let addon = InstalledAddon(manifestURL: "https://example.invalid/manifest.json", manifest: manifest)
        var offsets: [Int] = []
        let model = CatalogSeeAllViewModel(addon: addon, catalog: manifest.catalogs![0], fetch: { offset in
            offsets.append(offset)
            if offset == 0 { return [MetaItem(id: "fixture.anime", type: "movie", name: "Animé", genres: ["Anime"])] }
            if offset == 1 { return [MetaItem(id: "fixture.movie", type: "movie", name: "Film")] }
            return []
        })
        await model.loadMore()
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertFalse(model.reachedEnd)
        XCTAssertTrue(model.needsPageAdvance)
        await model.loadMore()
        XCTAssertEqual(offsets, [0, 1])
        XCTAssertEqual(model.items.map(\.id), ["fixture.movie"])
        XCTAssertFalse(model.needsPageAdvance)
        await model.loadMore()
        XCTAssertTrue(model.reachedEnd)
    }

    func testAnimePresentationUsesFrenchSeasonAndFormatLabels() throws {
        XCTAssertEqual(NTVAnimeRequest.season(year: 2026, name: "FALL").seasonLabel, "Automne 2026")
        XCTAssertNil(NTVAnimeRequest.day(start: 1, end: 2).seasonLabel)
        let data = Data(#"{"id":1,"title":{"romaji":"Titre"},"isAdult":false,"format":"MOVIE"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(NTVAnimeMedia.self, from: data).formatLabel, "Film")
    }

    func testSeasonAndCalendarPaginationUseSeparateBoundedVariables() throws {
        for request in [NTVAnimeRequest.season(year: 1998, name: "SPRING"), .day(start: 100_000, end: 186_400)] {
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: NTVAnimeService.payload(for: request, page: 2)) as? [String: Any])
            let variables = try XCTUnwrap(payload["variables"] as? [String: Any])
            XCTAssertEqual(variables["page"] as? Int, 2)
            XCTAssertTrue((payload["query"] as? String)?.contains("Page(page: $page") == true)
            for page in [0, -1, NTVAnimeService.maximumPages + 1, Int.max] {
                XCTAssertThrowsError(try NTVAnimeService.payload(for: request, page: page))
            }
        }
    }

    func testNavigatingCalendarWeeksPreservesWeekdayAcrossDST() throws {
        let calendar = calendar()
        let sunday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 12)))
        let previous = NTVAnimeDay.shiftedWeek(from: sunday, by: -1, calendar: calendar)
        let next = NTVAnimeDay.shiftedWeek(from: sunday, by: 1, calendar: calendar)
        XCTAssertEqual(previous.count, 7)
        XCTAssertEqual(next.count, 7)
        XCTAssertEqual(calendar.component(.day, from: previous.last!.start), 22)
        XCTAssertEqual(calendar.component(.day, from: next.last!.start), 5)
        XCTAssertEqual(calendar.component(.weekday, from: next.first!.start), 2)
        XCTAssertTrue(NTVAnimeDay.shiftedWeek(from: sunday, by: Int.max, calendar: calendar).isEmpty)
    }

    @MainActor
    func testAnimePaginationKeepsStableOrderAndPagesWhenReturningFromDetail() async throws {
        actor Requests {
            var pages: [Int] = []
            func record(_ page: Int) { pages.append(page) }
        }
        let requests = Requests()
        let first = try entry(1), second = try entry(2), third = try entry(3)
        let model = NTVAnimeModel { _, page in
            await requests.record(page)
            return NTVAnimeFeed(entries: page == 1 ? [first, second] : [second, third], hasMore: page == 1)
        }
        let season = NTVAnimeRequest.season(year: 2004, name: "FALL")
        await model.load(season)
        await model.loadMore()
        XCTAssertEqual(model.feed.entries.map(\.id), [first.id, second.id, third.id])
        XCTAssertFalse(model.feed.hasMore)
        model.suspend()
        await model.load(season)
        let pages = await requests.pages
        XCTAssertEqual(pages, [1, 2], "Returning from a detail must not replace two pages with page one.")
        XCTAssertEqual(model.page, 2)
    }

    @MainActor
    func testAnimePaginationFailureRetainsCardsAndRetriesTheSamePage() async throws {
        actor Attempts {
            var pages: [Int] = []
            func record(_ page: Int) -> Bool {
                pages.append(page)
                return page == 2 && pages.filter { $0 == 2 }.count == 1
            }
        }
        let attempts = Attempts()
        let first = try entry(1), second = try entry(2)
        let model = NTVAnimeModel { _, page in
            if await attempts.record(page) { throw NTVAnimeError.limited }
            return NTVAnimeFeed(entries: [page == 1 ? first : second], hasMore: page == 1)
        }
        await model.load(.season(year: 2026, name: "FALL"))
        await model.loadMore()
        XCTAssertEqual(model.feed.entries.map(\.id), [first.id])
        XCTAssertEqual(model.page, 1)
        XCTAssertNotNil(model.snapshot.paginationError)
        XCTAssertFalse(model.snapshot.loadingMore)
        await model.loadMore()
        XCTAssertEqual(model.feed.entries.map(\.id), [first.id, second.id])
        XCTAssertNil(model.snapshot.paginationError)
        let pages = await attempts.pages
        XCTAssertEqual(pages, [1, 2, 2])
    }

    @MainActor
    func testFollowedCalendarFilterIncludesLaterPagesWithoutChangingThePublicFeed() async throws {
        let first = try entry(1), second = try entry(2)
        let model = NTVAnimeModel { _, page in
            NTVAnimeFeed(entries: [page == 1 ? first : second], hasMore: page == 1)
        }
        model.filterFollowing([second.media.id])
        await model.load(.day(start: 100_000, end: 186_400))
        XCTAssertTrue(model.snapshot.visibleEntries.isEmpty)
        XCTAssertTrue(model.feed.hasMore, "An empty personal page is not the end of the public schedule.")
        await model.loadMore()
        XCTAssertEqual(model.snapshot.visibleEntries.map(\.id), [second.id])
        XCTAssertEqual(model.feed.entries.count, 2)
        model.filterFollowing([])
        XCTAssertTrue(model.snapshot.visibleEntries.isEmpty)
        model.filterFollowing(nil)
        XCTAssertEqual(model.snapshot.visibleEntries.map(\.id), [first.id, second.id])
    }

    @MainActor
    func testLateAnimePageCannotReplaceTheNewSeason() async throws {
        let gate = NTVAnimeFeedGate()
        let oldEntry = try entry(1), newEntry = try entry(2)
        let model = NTVAnimeModel { request, _ in
            if request.seasonYear == 2001 { return await gate.wait() }
            return NTVAnimeFeed(entries: [newEntry], hasMore: false)
        }
        let old = Task { await model.load(.season(year: 2001, name: "FALL")) }
        try await until { await gate.started }
        await model.load(.season(year: 2026, name: "FALL"))
        await gate.release(NTVAnimeFeed(entries: [oldEntry], hasMore: false))
        await old.value
        XCTAssertEqual(model.feed.entries.map(\.id), [newEntry.id])
        XCTAssertFalse(model.loading)
    }

    @MainActor
    func testSuspendingAnimePaginationDiscardsItsLateReply() async throws {
        let gate = NTVAnimeFeedGate()
        let first = try entry(1), second = try entry(2)
        let model = NTVAnimeModel { _, page in
            if page == 2 { return await gate.wait() }
            return NTVAnimeFeed(entries: [first], hasMore: true)
        }
        let request = NTVAnimeRequest.season(year: 2026, name: "FALL")
        await model.load(request)
        let more = Task { await model.loadMore() }
        try await until { await gate.started }
        model.suspend()
        await gate.release(NTVAnimeFeed(entries: [second], hasMore: false))
        await more.value
        await model.load(request)
        XCTAssertEqual(model.feed.entries.map(\.id), [first.id])
        XCTAssertFalse(model.snapshot.loadingMore)
        XCTAssertEqual(model.page, 1)
    }

    @MainActor
    func testAnimeFollowsRemainLocalAndIsolatedBetweenProfiles() throws {
        let suite = "ntv.anime.follows.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NTVAnimeFollows(defaults: defaults)
        let item = try entry(1).media
        XCTAssertTrue(store.toggle(item, profile: 1))
        XCTAssertTrue(store.contains(1, profile: 1))
        XCTAssertFalse(store.contains(1, profile: 2))
        XCTAssertTrue(NTVAnimeFollows(defaults: defaults).contains(1, profile: 1))
        XCTAssertTrue(store.toggle(item, profile: 2))
        XCTAssertTrue(store.toggle(item, profile: 1))
        XCTAssertFalse(store.contains(1, profile: 1))
        XCTAssertTrue(store.contains(1, profile: 2))
    }

    @MainActor
    func testDeletingAProfilePurgesPersistedAndCachedAnimeFollows() throws {
        let suite = "ntv.anime.follows.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NTVAnimeFollows(defaults: defaults)
        XCTAssertTrue(store.toggle(try entry(1).media, profile: 2))
        XCTAssertTrue(store.toggle(try entry(2).media, profile: 3))
        XCTAssertEqual(store.ids(profile: 2), [1])
        store.forget(profile: 2)
        XCTAssertTrue(store.ids(profile: 2).isEmpty)
        XCTAssertTrue(NTVAnimeFollows(defaults: defaults).items(profile: 2).isEmpty)
        XCTAssertEqual(store.ids(profile: 3), [2])
    }

    @MainActor
    func testAnimeFollowsStripUntrustedArtworkAndBoundStoredMetadata() throws {
        let suite = "ntv.anime.follows.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let value = NTVAnimeMedia(id: 9, title: .init(romaji: String(repeating: "a", count: 1000), english: nil, native: nil),
            coverImage: .init(large: "http://127.0.0.1/private"), bannerImage: "file:///private/image.jpg",
            description: "<b>Résumé</b>", episodes: -3, format: "untrusted", isAdult: false)
        let store = NTVAnimeFollows(defaults: defaults)
        XCTAssertTrue(store.toggle(value, profile: 1))
        let restored = try XCTUnwrap(NTVAnimeFollows(defaults: defaults).items(profile: 1).first)
        XCTAssertEqual(restored.displayTitle.count, 160)
        XCTAssertNil(restored.coverImage?.large)
        XCTAssertNil(restored.bannerImage)
        XCTAssertEqual(restored.description, "Résumé")
        XCTAssertNil(restored.episodes)
        XCTAssertNil(restored.format)
        let stored = try XCTUnwrap(defaults.data(forKey: followsStorageName(profile: 1)))
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("127.0.0.1"))
    }

    @MainActor
    func testSearchPutsTheTitleFirstAndDropsLookAlikes() {
        func item(_ name: String) -> MetaItem { MetaItem(id: name, type: "movie", name: name) }
        func names(_ list: [String], _ query: String) -> [String] {
            SearchView.relevant(list.map(item), query: query).map(\.name)
        }
        XCTAssertEqual(names(["Night at the Museum", "Fool's Paradise", "Fool Night"], "FOOL NIGHT"), ["Fool Night"])
        XCTAssertEqual(names(["Fool Night", "Fool Nights 2"], "fool ni"), ["Fool Night", "Fool Nights 2"])
        XCTAssertEqual(names(["Le Seigneur des anneaux : Les Deux Tours", "Les Anneaux"], "seigneur anneaux"),
                       ["Le Seigneur des anneaux : Les Deux Tours"])
        XCTAssertEqual(names(["Élite", "Elite Squad", "Autre"], "elite"), ["Élite", "Elite Squad"])
        XCTAssertEqual(names(["フールナイト", "Night Fool Moon"], "fool night").first, "Night Fool Moon")
        XCTAssertEqual(names(["Night School", "フールナイト"], "fool night"), ["フールナイト"],
                       "Nothing carries the name: the translated one stays, the partial match goes (owner's TV, 5 Dec 2026).")
        XCTAssertEqual(names(["Food Fight", "Fūru Naito", "Foot Soldier", "Good Night", "Fool Nihgt"], "fool night"),
                       ["Fūru Naito"], "Words one letter off are look-alikes, not translations.")
        XCTAssertEqual(names(["Food Fight", "Fool Night"], "fool nig"), ["Fool Night"])
        XCTAssertEqual(names(["Night School", "Nightmare"], "fool night"), ["Night School", "Nightmare"],
                       "Only partial matches: nothing better to show, keep them.")
        let anime = MetaItem(id: "kitsu:1", type: "anime", name: "Fūru Naito")
        XCTAssertEqual(names(["3 Lads, an American Fool and One Night", "Fool Night"], "fool night"), ["Fool Night"],
                       "Both words, but apart: they go once the title is found (owner's TV, 6 Dec 2026).")
        let lads = MetaItem(id: "tt1", type: "movie", name: "3 Lads, an American Fool and One Night")
        XCTAssertEqual(SearchView.relevant([lads, anime], query: "fool night", isAnime: NTVAnimeDomain.contains).map(\.name),
                       ["Fūru Naito"], "The anime under its own name: the film with the words far apart still goes.")
        XCTAssertEqual(names(["3 Lads, an American Fool and One Night", "The Fool Night Club"], "fool night"),
                       ["The Fool Night Club"], "Side by side inside a title still beats words apart.")
        XCTAssertEqual(names(["Batman", "The Batman", "Batman Returns"], "batman"), ["Batman", "Batman Returns", "The Batman"])
        XCTAssertEqual(names(["Dune"], ""), ["Dune"])
        XCTAssertEqual(SearchView.relevant(["Killer Party", "Pluribus", "Black Mirror"].map(item) + [anime],
                                           query: "fool night", isAnime: NTVAnimeDomain.contains).map(\.name),
                       ["Fūru Naito"], "Unrelated titles that share no word go; the anime stays (owner's TV, 5 Dec 2026).")
        XCTAssertEqual(names(["Pluribus", "フールナイト"], "fool night"), ["フールナイト"],
                       "Another script cannot share a word: it stays.")
        XCTAssertEqual(names(["Le Parrain"], "the godfather"), ["Le Parrain"],
                       "Nothing else found: the catalogue's own name stays.")
        let rows = SearchView.orderedRows([
            SearchResultRow(title: "Films", items: [item("Night School")]),
            SearchResultRow(title: "Animés", items: (0..<20).map { item("Titre \($0)") } + [item("FOOL NIGHT")])
        ], query: "fool night")
        XCTAssertEqual(rows.map(\.title), ["Animés", "Films"], "Even past the twelfth result.")
        let tied = SearchView.orderedRows([
            SearchResultRow(title: "Films", items: [item("Fool Night")]),
            SearchResultRow(title: "Séries", items: [item("FOOL NIGHT")]),
            SearchResultRow(title: "Animés", items: [item("Fool Night")])
        ], query: "fool night")
        XCTAssertEqual(tied.map(\.title), ["Animés", "Films", "Séries"],
                       "The same title in every row: the anime leads.")
        let renamed = SearchView.orderedRows([
            SearchResultRow(title: "Films", items: [item("A Fool's Night Out")]),
            SearchResultRow(title: "Animés", items: [item("Fūru Naito")])
        ], query: "fool night")
        XCTAssertEqual(renamed.map(\.title), ["Animés", "Films"],
                       "The anime add-on's own title shares no word: the anime still leads (owner's TV, 5 Dec 2026).")
    }

    func testEpisodeCountIsSingularAndLeftOutForAFilm() throws {
        func label(_ episodes: String, _ format: String) throws -> String? {
            let json = "{\"id\":1,\"title\":{\"romaji\":\"Test\"},\"episodes\":\(episodes),\"format\":\"\(format)\",\"isAdult\":false}"
            return try JSONDecoder().decode(NTVAnimeMedia.self, from: Data(json.utf8)).episodesLabel
        }
        XCTAssertEqual(try label("12", "TV"), "12 épisodes")
        XCTAssertEqual(try label("1", "OVA"), "1 épisode")
        XCTAssertNil(try label("1", "MOVIE"))
        XCTAssertNil(try label("0", "TV"))
        XCTAssertNil(try label("null", "TV"))
    }

    /// 200 full summaries would take half of what tvOS allows for all settings.
    @MainActor
    func testAFullFollowedListStaysFarFromTheSettingsLimit() throws {
        let suite = "ntv.anime.follows.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = (1...150).map { id in
            NTVAnimeMedia(id: id, title: .init(romaji: "Animé \(id)", english: nil, native: nil),
                coverImage: nil, bannerImage: nil, description: String(repeating: "a", count: 2000),
                episodes: 12, format: "TV", isAdult: false)
        }
        let before = try JSONEncoder().encode(saved)
        XCTAssertGreaterThan(before.count, 300_000)
        defaults.set(before, forKey: followsStorageName(profile: 1))
        // A list saved by an earlier build shrinks at the next change, nothing lost.
        let store = NTVAnimeFollows(defaults: defaults)
        XCTAssertTrue(store.toggle(try entry(151).media, profile: 1))
        XCTAssertEqual(store.ids(profile: 1).count, 151)
        let stored = try XCTUnwrap(defaults.data(forKey: followsStorageName(profile: 1)))
        XCTAssertLessThan(stored.count, 150_000)
        XCTAssertEqual(NTVAnimeFollows(defaults: defaults).ids(profile: 1).count, 151)
    }

    @MainActor
    func testAnimeFollowsRejectOverflowAndCorruptStorage() throws {
        let suite = "ntv.anime.follows.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let items = try (1...NTVAnimeFollows.limit).map { try entry($0).media }
        defaults.set(try JSONEncoder().encode(items), forKey: followsStorageName(profile: 1))
        let store = NTVAnimeFollows(defaults: defaults)
        XCTAssertFalse(store.toggle(try entry(201).media, profile: 1))
        XCTAssertTrue(store.toggle(items[0], profile: 1), "A full list must still allow removal.")
        XCTAssertTrue(store.toggle(try entry(201).media, profile: 1))
        // Writing >1 MiB to real tvOS defaults terminates the test host.
        let oversized = try XCTUnwrap(NTVAnimeOversizedDefaults(suiteName: suite))
        XCTAssertTrue(NTVAnimeFollows(defaults: oversized).items(profile: 2).isEmpty)
        defaults.set(Data("invalid JSON".utf8), forKey: followsStorageName(profile: 3))
        XCTAssertTrue(store.items(profile: 3).isEmpty)
    }

    func testAnimeLanguagesPreserveLegacySettingsUntilExplicitlyEnabled() throws {
        let legacy = try JSONDecoder().decode(PlayerSettings.self, from: Data(#"{"preferredAudioLanguage":"fr","preferredSubtitleLanguage":"en","subtitlesOnByDefault":false}"#.utf8))
        XCTAssertFalse(legacy.animeLanguages.enabled)
        XCTAssertEqual(legacy.resolvedForAnime(true).preferredAudioLanguage, "fr")
        var value = legacy
        value.animeLanguages.enabled = true
        let anime = value.resolvedForAnime(true)
        XCTAssertEqual(anime.preferredAudioLanguage, "ja")
        XCTAssertEqual(anime.preferredSubtitleLanguage, "fr")
        XCTAssertTrue(anime.subtitlesOnByDefault)
        XCTAssertEqual(value.resolvedForAnime(false).preferredAudioLanguage, "fr")
        XCTAssertFalse(value.subtitlesOnByDefault, "Resolving an anime must not mutate the stored global preferences.")
        XCTAssertEqual(anime.playerEngine, value.playerEngine)
        let restored = try JSONDecoder().decode(PlayerSettings.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(restored.animeLanguages, value.animeLanguages)
    }

    func testAnimeLanguagesCanDisableSubtitlesAndRejectUnknownLanguageCodes() {
        var value = PlayerSettings.default
        value.animeLanguages.enabled = true
        value.animeLanguages.audio = "invalid-code"
        value.animeLanguages.subtitle = "invalid-code"
        value.animeLanguages.subtitlesEnabled = false
        value.subtitleSecondaryLanguage = "en"
        value.subtitlePreferForced = true
        let anime = value.resolvedForAnime(true)
        XCTAssertEqual(anime.preferredAudioLanguage, "ja")
        XCTAssertEqual(anime.preferredSubtitleLanguage, "fr")
        XCTAssertFalse(anime.subtitlesOnByDefault)
        XCTAssertTrue(anime.subtitleSecondaryLanguage.isEmpty)
        XCTAssertFalse(anime.subtitlePreferForced)
        XCTAssertEqual(value.subtitleSecondaryLanguage, "en")
    }

    @MainActor
    func testSearchDistinguishesNoSearchableCatalogFromEmptySuccess() async throws {
        let model = SearchViewModel(debounce: .zero) { _, _, _ in [] }
        defer { model.suspendSearch() }
        model.query = "film"
        model.search(targets: [])
        XCTAssertEqual(model.outcome, .noCatalogs)
        XCTAssertFalse(model.isSearching)
        model.search(targets: try searchTargets(1))
        try await until { !model.isSearching }
        XCTAssertEqual(model.outcome, .empty)
        XCTAssertFalse(model.outcome.canRetry)
    }

    @MainActor
    func testSearchDistinguishesTotalOutageFromHealthyEmptyResults() async throws {
        let model = SearchViewModel(debounce: .zero) { _, _, _ in throw NTVAnimeError.unavailable }
        defer { model.suspendSearch() }
        model.query = "film"
        model.search(targets: try searchTargets(2))
        try await until { !model.isSearching }
        XCTAssertEqual(model.outcome, .unavailable)
        XCTAssertTrue(model.outcome.canRetry)
        XCTAssertTrue(model.results.isEmpty)
    }

    @MainActor
    func testSearchRetainsHealthyResultsAndReportsPartialFailure() async throws {
        let model = SearchViewModel(debounce: .zero) { _, catalog, _ in
            if catalog.id == "1" { throw NTVAnimeError.unavailable }
            return [MetaItem(id: "movie", type: "movie", name: "Un film")]
        }
        defer { model.suspendSearch() }
        model.query = "film"
        model.search(targets: try searchTargets(2))
        try await until { !model.isSearching }
        XCTAssertEqual(model.outcome, .partial(failed: 1))
        XCTAssertEqual(model.results.map(\.id), ["movie"])
        XCTAssertNotNil(model.outcome.notice)
        XCTAssertTrue(model.outcome.canRetry)
    }

    @MainActor
    func testSearchPartialFailureWithNoMatchDoesNotClaimCompleteEmptySuccess() async throws {
        let model = SearchViewModel(debounce: .zero) { _, catalog, _ in
            if catalog.id == "1" { throw NTVAnimeError.unavailable }
            return []
        }
        defer { model.suspendSearch() }
        model.query = "film"
        model.search(targets: try searchTargets(2))
        try await until { !model.isSearching }
        XCTAssertEqual(model.outcome, .partial(failed: 1))
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertEqual(model.outcome.emptyTitle, "Recherche incomplète")
    }

    @MainActor
    func testSearchShowsFastAddonsWithoutWaitingForASlowOne() async throws {
        let gate = NTVAnimeFeedGate()
        let model = SearchViewModel(debounce: .zero) { _, catalog, _ in
            if catalog.id == "1" { _ = await gate.wait() }
            return [MetaItem(id: "film." + catalog.id, type: "movie", name: "Film")]
        }
        defer { model.suspendSearch() }
        model.query = "film"
        model.search(targets: try searchTargets(2))
        try await until { model.results.map(\.id) == ["film.0"] }
        XCTAssertTrue(model.isSearching, "The slow add-on is still awaited.")
        try await until { await gate.started }
        await gate.release(NTVAnimeFeed(entries: [], hasMore: false))
        try await until { !model.isSearching }
        XCTAssertEqual(model.results.map(\.id), ["film.0", "film.1"])
        XCTAssertEqual(model.outcome, .complete)
    }

    @MainActor
    func testALateAddonFollowsTheSearchResultsAlreadyShown() async throws {
        let gate = NTVAnimeFeedGate()
        let model = SearchViewModel(debounce: .zero, patience: .milliseconds(20)) { _, catalog, _ in
            if catalog.id == "0" { _ = await gate.wait() }
            return [MetaItem(id: "film." + catalog.id, type: "movie", name: "Film")]
        }
        defer { model.suspendSearch() }
        model.query = "film"
        model.search(targets: try searchTargets(2))
        try await until { model.results.map(\.id) == ["film.1"] }
        await gate.release(NTVAnimeFeed(entries: [], hasMore: false))
        try await until { !model.isSearching }
        XCTAssertEqual(model.results.map(\.id), ["film.1", "film.0"], "Nothing already on screen may move.")
    }

    /// With one add-on down the search stays retryable, so every return from a
    /// title searched again and emptied the rows under the remote.
    @MainActor
    func testSearchingTheSameTitleAgainKeepsItsResultsOnScreen() async throws {
        actor Pass {
            private(set) var number = 1
            func next() { number += 1 }
        }
        let pass = Pass(), gate = NTVAnimeFeedGate()
        let model = SearchViewModel(debounce: .zero, patience: .milliseconds(20)) { _, catalog, _ in
            if catalog.id == "1" { throw NTVAnimeError.unavailable }
            let number = await pass.number
            if number > 1 { _ = await gate.wait() }
            return [MetaItem(id: "film", type: "movie", name: "Film")]
        }
        defer { model.suspendSearch() }
        model.query = "film"
        model.search(targets: try searchTargets(2))
        try await until { !model.isSearching }
        XCTAssertEqual(model.outcome, .partial(failed: 1))
        XCTAssertEqual(model.results.map(\.id), ["film"])
        await pass.next()
        model.search(targets: try searchTargets(2))
        XCTAssertEqual(model.results.map(\.id), ["film"])
        try await until { await gate.started }
        XCTAssertEqual(model.results.map(\.id), ["film"], "The rows stay while the same search runs again.")
        await gate.release(NTVAnimeFeed(entries: [], hasMore: false))
        try await until { !model.isSearching }
        XCTAssertEqual(model.results.map(\.id), ["film"])
    }

    @MainActor
    func testProfileResetRejectsAnOldSearchResponseEvenIfTransportIgnoresCancellation() async throws {
        let gate = NTVAnimeFeedGate()
        let model = SearchViewModel(debounce: .zero) { _, _, _ in
            _ = await gate.wait()
            return [MetaItem(id: "old", type: "movie", name: "Ancien profil")]
        }
        defer { model.suspendSearch() }
        model.query = "film"
        model.search(targets: try searchTargets(1))
        try await until { await gate.started }
        model.resetForProfile()
        await gate.release(NTVAnimeFeed(entries: [], hasMore: false))
        // Let both the child transport and its cancelled parent finish.
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.outcome, .idle)
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertTrue(model.query.isEmpty)
        XCTAssertFalse(model.isSearching)
    }

    private func followsStorageName(profile: Int) -> String { "ntv.anime.follows.v1.p\(profile)" }
    private func entry(_ id: Int) throws -> NTVAnimeEntry {
        NTVAnimeEntry(id: "media.\(id)", media: try JSONDecoder().decode(NTVAnimeMedia.self, from: Data(media(id).utf8)), episode: nil, airingAt: nil)
    }
    private func searchTargets(_ count: Int) throws -> [(InstalledAddon, ManifestCatalog)] {
        try (0..<count).map { index in
            let manifest = try JSONDecoder().decode(AddonManifest.self, from: Data("{\"id\":\"fixture.\(index)\",\"name\":\"Fixture\",\"version\":\"1\",\"resources\":[\"meta\",\"catalog\"],\"types\":[\"movie\"],\"catalogs\":[{\"id\":\"\(index)\",\"type\":\"movie\",\"extraSupported\":[\"search\"]}]}".utf8))
            return (InstalledAddon(manifestURL: "https://example.invalid/fixture.\(index)/manifest.json", manifest: manifest), manifest.catalogs![0])
        }
    }
    @MainActor private func until(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for an offline model transition")
        throw NTVAnimeError.unavailable
    }

    private func calendar() -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Europe/Paris")!
        return value
    }
    private func media(_ id: Int = 1, adult: String = "false", image: String = "https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/test.jpg") -> String {
        "{\"id\":\(id),\"title\":{\"romaji\":\"Animé de test\"},\"isAdult\":\(adult),\"coverImage\":{\"large\":\"\(image)\"}}"
    }
    // « Nouveaux épisodes »: the public week of airings, nothing personal sent.
    func testNewEpisodesAskThePublicScheduleOfThePastWeekOnly() throws {
        // On the hour, the window ends there; within the hour, at its end.
        let onTheHour = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(NTVAnimeRequest.recent(now: onTheHour), .recent(from: 1_800_000_000 - 7 * 86400, to: 1_800_000_000))
        let now = onTheHour.addingTimeInterval(1200)
        let request = NTVAnimeRequest.recent(now: now)
        guard case let .recent(from, to) = request else { return XCTFail("Not the week's schedule") }
        XCTAssertGreaterThanOrEqual(Double(to), now.timeIntervalSince1970)
        XCTAssertLessThan(Double(to) - now.timeIntervalSince1970, 3600, "Rounded to the hour, not further.")
        XCTAssertEqual(to - from, NTVAnimeRequest.recentDays * 86400)
        XCTAssertEqual(NTVAnimeRequest.recent(now: now.addingTimeInterval(60)), request, "One answer serves the hour.")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: NTVAnimeService.payload(for: request)) as? [String: Any])
        let variables = try XCTUnwrap(payload["variables"] as? [String: Any])
        XCTAssertEqual(Set(variables.keys), ["from", "to", "page"], "No followed title is ever sent.")
        XCTAssertTrue((payload["query"] as? String)?.contains("sort: TIME_DESC") == true)
        XCTAssertThrowsError(try NTVAnimeService.payload(for: .recent(from: 100, to: 100 + 9 * 86400)))
        XCTAssertThrowsError(try NTVAnimeService.payload(for: .recent(from: 200, to: 100)))
    }

    func testNewEpisodesDecodeNewestFirstInsideTheWeek() throws {
        let from = 1_000_000, to = from + 7 * 86400
        func airing(_ id: Int, _ media: Int, _ episode: Int, _ at: Int) -> String {
            "{\"id\":\(id),\"episode\":\(episode),\"airingAt\":\(at),\"media\":\(self.media(media))}"
        }
        let body = "{\"data\":{\"Page\":{\"pageInfo\":{\"hasNextPage\":false},\"airingSchedules\":[" + [
            airing(1, 10, 3, from + 100), airing(2, 11, 7, from + 900), airing(3, 12, 1, to + 5)
        ].joined(separator: ",") + "]}}}"
        let feed = try NTVAnimeService.decode(Data(body.utf8), for: .recent(from: from, to: to))
        XCTAssertEqual(feed.entries.map(\.media.id), [11, 10], "Newest first; outside the week left out.")
    }

    func testNewEpisodesShowTheFollowedAiredPastTheLastOneOpened() throws {
        let now = Date(timeIntervalSince1970: 2_000_000)
        func aired(_ media: Int, _ episode: Int, hoursAgo: Double) throws -> NTVAnimeEntry {
            NTVAnimeEntry(id: "airing.\(media).\(episode)", media: try entry(media).media, episode: episode,
                          airingAt: now.addingTimeInterval(-hoursAgo * 3600))
        }
        func opened(hoursAgo: Double) -> Int { Int(now.timeIntervalSince1970 - hoursAgo * 3600) }
        let latest = NTVAnimeNewEpisodes.latestPerAnime([
            try aired(1, 4, hoursAgo: 30), try aired(1, 5, hoursAgo: 2), try aired(2, 9, hoursAgo: 50),
            try aired(3, 2, hoursAgo: -1)
        ], now: now)
        XCTAssertEqual(latest.map(\.media.id), [1, 2], "One card per anime; not before it airs.")
        XCTAssertEqual(latest.first?.episode, 5, "The anime's latest episode.")
        let fresh = NTVAnimeNewEpisodes.fresh(latest, following: [1, 2], openedAt: [2: opened(hoursAgo: 49)])
        XCTAssertEqual(fresh.map(\.media.id), [1], "Opened since it aired: no longer new.")
        XCTAssertTrue(NTVAnimeNewEpisodes.fresh(latest, following: [], openedAt: [:]).isEmpty, "Only what is followed.")
        XCTAssertEqual(NTVAnimeNewEpisodes.fresh(latest, following: [1], openedAt: [1: opened(hoursAgo: 3)]).count, 1,
                       "An episode aired after the opening is new again.")
    }

    func testNewEpisodesSayWhenTheyAired() {
        let calendar = calendar()
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 9))!
        let at = { (day: Int, hour: Int) in calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))! }
        XCTAssertEqual(NTVAnimeNewEpisodes.whenLabel(at(18, 1), now: now, calendar: calendar), "aujourd’hui")
        XCTAssertEqual(NTVAnimeNewEpisodes.whenLabel(at(17, 23), now: now, calendar: calendar), "hier")
        XCTAssertEqual(NTVAnimeNewEpisodes.whenLabel(at(14, 12), now: now, calendar: calendar), "il y a 4 jours")
    }

    @MainActor
    func testOpeningsStayPerProfileAndLeaveWithTheProfile() throws {
        let suite = "ntv.anime.opened.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 2_000_000)
        let store = NTVAnimeFollows(defaults: defaults)
        XCTAssertTrue(store.toggle(try entry(7).media, profile: 1))
        XCTAssertTrue(store.toggle(try entry(8).media, profile: 1))
        let revision = store.revision
        store.markOpened(7, profile: 1, now: now)
        XCTAssertEqual(store.openedAt(profile: 1), [7: 2_000_000])
        XCTAssertEqual(store.revision, revision, "Opening does not reload the followed calendar.")
        XCTAssertTrue(store.openedAt(profile: 2).isEmpty)
        XCTAssertEqual(NTVAnimeFollows(defaults: defaults).openedAt(profile: 1), [7: 2_000_000])
        store.markOpened(9, profile: 1, now: now)
        XCTAssertNil(store.openedAt(profile: 1)[9], "Only what is followed.")
        store.markOpened(8, profile: 1, now: now.addingTimeInterval(9 * 86400))
        XCTAssertEqual(Set(store.openedAt(profile: 1).keys), [8], "An opening older than the week shown is dropped.")
        store.forget(profile: 1)
        XCTAssertTrue(NTVAnimeFollows(defaults: defaults).openedAt(profile: 1).isEmpty)
    }

    @MainActor
    func testAnAnimeOpenedBeforeTheListLoadedIsNotNew() throws {
        let suite = "ntv.anime.opened.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 2_000_000)
        // What an earlier version stored: the episode last opened.
        defaults.set(["2": 9], forKey: "ntv.anime.seenEpisodes.v1.p1")
        let store = NTVAnimeFollows(defaults: defaults)
        for id in [1, 2] { XCTAssertTrue(store.toggle(try entry(id).media, profile: 1)) }
        store.markOpened(1, profile: 1, now: now)
        let aired = try [1, 2].map {
            NTVAnimeEntry(id: "airing.\($0)", media: try entry($0).media, episode: 10, airingAt: now.addingTimeInterval(-3600))
        }
        let fresh = NTVAnimeNewEpisodes.fresh(aired, following: store.ids(profile: 1), openedAt: store.openedAt(profile: 1))
        XCTAssertEqual(fresh.map(\.media.id), [2])
    }

    func testCalendarDaysUseRealLocalMidnightsThroughBothDSTChanges() {
        let calendar = calendar()
        for (month, expectedHours) in [(3, 23.0), (10, 25.0)] {
            let date = calendar.date(from: DateComponents(year: 2026, month: month, day: month == 3 ? 29 : 25, hour: 12))!
            let days = NTVAnimeDay.week(containing: date, calendar: calendar)
            XCTAssertEqual(days.count, 7)
            XCTAssertEqual(calendar.component(.weekday, from: days[0].start), 2)
            let current = days.first { $0.contains(date) }!
            XCTAssertEqual(current.end.timeIntervalSince(current.start) / 3600, expectedHours)
            XCTAssertTrue(current.contains(current.start))
            XCTAssertFalse(current.contains(current.end))
            for index in 1..<days.count { XCTAssertEqual(days[index - 1].end, days[index].start) }
        }
    }
    func testSeasonBoundaryDoesNotDependOnElapsedDaySeconds() {
        let calendar = calendar()
        for (month, season) in [(1, "WINTER"), (4, "SPRING"), (7, "SUMMER"), (10, "FALL")] {
            let date = calendar.date(from: DateComponents(year: 2026, month: month, day: 1))!
            XCTAssertEqual(NTVAnimeRequest.season(at: date, calendar: calendar), .season(year: 2026, name: season))
        }
    }
    private func airing(_ id: Int, _ title: String, english: String? = nil, episode: Int, at time: Double, sites: [String] = []) -> NTVAnimeEntry {
        let media = NTVAnimeMedia(id: id, title: .init(romaji: title, english: english, native: nil), coverImage: nil, bannerImage: nil,
            description: nil, episodes: nil, format: "TV", isAdult: false,
            externalLinks: sites.map { NTVAnimeMedia.Link(site: $0, type: "STREAMING", isDisabled: false) })
        return NTVAnimeEntry(id: "airing.\(id).\(episode)", media: media, episode: episode, airingAt: Date(timeIntervalSince1970: time))
    }
    func testPlanningShowsKnownPlatformsOnly() throws {
        let data = Data(#"{"id":1,"title":{"romaji":"T"},"isAdult":false,"externalLinks":[{"site":"Netflix","type":"STREAMING","isDisabled":false},{"site":"Crunchyroll","type":"STREAMING"},{"site":"Disney Plus","type":"INFO"},{"site":"Prime Video","type":"STREAMING","isDisabled":true},{"site":"Bilibili TV","type":"STREAMING"}]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(NTVAnimeMedia.self, from: data).platforms, [.crunchyroll, .netflix])
        for platform in NTVAnimePlatform.allCases {
            XCTAssertNotNil(UIImage(named: platform.asset), "\(platform.title) needs its logo.")
        }
        let query = try XCTUnwrap(String(data: NTVAnimeService.payload(for: .day(start: 100_000, end: 186_400)), encoding: .utf8))
        XCTAssertTrue(query.contains("externalLinks"))
    }
    func testPlanningTakesTheFrenchHourAndLogoOfTheSameEpisodeOnly() {
        let noon = 1_798_000_000.0
        let entries = [
            airing(1, "Kanojo no Tomodachi Mini Anime Gekijou", episode: 12, at: noon),
            airing(2, "Kanojo no Tomodachi", episode: 12, at: noon, sites: ["Crunchyroll"]),
            airing(3, "Gensou Suikoden", english: "Suikoden: The Anime", episode: 12, at: noon),
            airing(4, "Black Clover 2nd Season", episode: 13, at: noon, sites: ["Crunchyroll"]),
        ]
        func french(_ titles: [String], _ episode: Int, _ hours: Double) -> NTVAnimeFrenchSchedule.Release {
            .init(titles: titles, episode: episode, date: Date(timeIntervalSince1970: noon + hours * 3600))
        }
        let merged = NTVAnimePlanning.merged(entries, [
            french(["My Girlfriend's Friend", "Kanojo no Tomodachi"], 12, 2), french(["Suikoden", "Gensô Suikoden"], 12, 1.5),
            french(["Black Clover"], 12, 0), french(["Black Clover"], 13, 60)])
        XCTAssertEqual(merged.map(\.platforms), [[], [.adn], [.adn], [.crunchyroll]],
                       "Not the spin-off, another episode, nor another week.")
        XCTAssertEqual(merged[1].airingAt?.timeIntervalSince1970, noon + 7200)
        XCTAssertEqual(merged[3].airingAt?.timeIntervalSince1970, noon)
        XCTAssertEqual(merged.map(\.id), entries.map(\.id))
    }
    func testFrenchCalendarKeepsFrenchEpisodesAndAsksOnlyForDates() async throws {
        actor Seen { var urls: [URL] = []; func add(_ url: URL?) { if let url { urls.append(url) } } }
        let seen = Seen()
        let body = Data(#"{"videos":[{"shortNumber":"12","releaseDate":"2026-12-26T17:00:00Z","languages":["vostf"],"show":{"title":"A","originalTitle":"B"}},{"shortNumber":"12","releaseDate":"2026-12-26T17:00:00Z","languages":["vostpl"],"show":{"title":"C"}},{"shortNumber":"OAV","releaseDate":"2026-12-26T17:00:00Z","languages":["vf"],"show":{"title":"D"}}]}"#.utf8)
        let schedule = NTVAnimeFrenchSchedule { request in
            await seen.add(request.url)
            return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        // 26 December 2026, midnight to midnight in Paris.
        let start = 1_798_239_600
        let releases = await schedule.releases(from: start, to: start + 86_400)
        XCTAssertEqual(releases.map(\.titles), [["A", "B"]])
        _ = await schedule.releases(from: start, to: start + 86_400)
        let urls = await seen.urls
        XCTAssertEqual(urls.map(\.query), ["date=2026-12-26"], "One request a day, kept for the next visit.")
        XCTAssertEqual(NTVAnimeFrenchSchedule.dates(from: start, to: start + 7 * 86_400).count, 7)
        XCTAssertTrue(NTVAnimeFrenchSchedule.decode(Data("<html>".utf8)).isEmpty)
    }
    func testPlanningLeavesOutWebSeriesAndShortsWithoutAServiceUnlessFollowed() {
        func entry(_ id: Int, _ format: String, _ country: String, _ site: String) -> NTVAnimeEntry {
            NTVAnimeEntry(id: "airing.\(id)", media: NTVAnimeMedia(id: id, title: .init(romaji: "T", english: nil, native: nil),
                coverImage: nil, bannerImage: nil, description: nil, episodes: nil, format: format, isAdult: false, countryOfOrigin: country,
                externalLinks: [.init(site: site, type: "STREAMING", isDisabled: false)]), episode: 1, airingAt: nil)
        }
        var french = entry(7, "ONA", "JP", "YouTube")
        french.french = [.adn]
        let entries = [entry(1, "ONA", "CN", "Crunchyroll"), entry(2, "ONA", "CN", "YouTube"), entry(3, "ONA", "CN", "YouTube"),
                       entry(4, "TV", "JP", "YouTube"), entry(5, "TV_SHORT", "JP", "YouTube"), entry(6, "TV", "CN", "YouTube"), french]
        XCTAssertEqual(NTVAnimePlanning.streamed(entries, followed: [3]).map(\.media.id), [1, 3, 4, 7])
    }
    func testATitleOnlyOnHuluIsOnDisneyInFrance() {
        XCTAssertEqual(NTVAnimePlatform.all(["Hulu", "YouTube"]), [.disney])
        XCTAssertEqual(NTVAnimePlatform.all(["Hulu", "Netflix"]), [.netflix])
        XCTAssertEqual(NTVAnimePlatform.all(["Hulu", "Max"]), [])
    }
    func testADNGivesItsLogoToATitleItStreamedLastWeek() {
        let noon = 1_798_000_000.0
        let entries = [airing(1, "Seitokai", english: "Even the Student Council Has Its Holes!", episode: 12, at: noon),
                       airing(2, "Even the Student Council Has Its Holes! Mini", episode: 1, at: noon),
                       airing(3, "Autre", episode: 1, at: noon, sites: ["Crunchyroll"])]
        let before = ["Even the Student Council Has Its Holes!", "Autre"].map {
            NTVAnimeFrenchSchedule.Release(titles: [$0], episode: 11, date: Date(timeIntervalSince1970: noon - 7 * 86_400))
        }
        let merged = NTVAnimePlanning.merged(entries, [], lastWeek: before)
        XCTAssertEqual(merged.map(\.platforms), [[.adn], [], [.crunchyroll]])
        XCTAssertEqual(merged[0].airingAt?.timeIntervalSince1970, noon)
    }
    func testPlanningGroupsAWholeSeasonOutAtOnceAndSaysWhatComesNext() {
        let noon = 1_798_000_000.0
        let releases = NTVAnimePlanning.releases([
            airing(1, "Spirit Circle", episode: 2, at: noon), airing(1, "Spirit Circle", episode: 1, at: noon),
            airing(1, "Spirit Circle", episode: 3, at: noon), airing(2, "Autre", episode: 5, at: noon - 3600)])
        XCTAssertEqual(releases.map(\.episodeLabel), ["Épisode 5", "Épisodes 1 à 3"])
        XCTAssertEqual(NTVAnimePlanning.featured(releases, now: Date(timeIntervalSince1970: noon - 60))?.media.id, 1)
        XCTAssertEqual(NTVAnimePlanning.featured(releases, now: Date(timeIntervalSince1970: noon + 60))?.media.id, 2)
        let calendar = calendar()
        let now = Date(timeIntervalSince1970: 1_798_282_800) // 26 December 2026, 12:00 in Paris.
        func said(_ hours: Double) -> String? { NTVAnimePlanning.countdown(to: now.addingTimeInterval(hours * 3600), now: now, calendar: calendar) }
        XCTAssertEqual([said(-1), said(0.4), said(3), said(24), said(72)], ["Sorti", "dans 24 min", "dans 3 h", "demain", nil])
    }
    func testWeekIsOneBoundedRequest() throws {
        let days = NTVAnimeDay.week(containing: Date(timeIntervalSince1970: 1_798_282_800), calendar: calendar())
        let week = try XCTUnwrap(NTVAnimeRequest.week(days))
        XCTAssertNoThrow(try NTVAnimeService.payload(for: week))
        XCTAssertNil(NTVAnimeRequest.week([]))
        XCTAssertThrowsError(try NTVAnimeService.payload(for: .week(start: 100_000, end: 100_000 + 8 * 86_400)))
    }
    @MainActor func testCalendarLoadsItsFollowingPagesByItselfAndStopsOnAnError() async throws {
        let pages = [try entry(1), try entry(2), try entry(3)]
        let model = NTVAnimeModel { _, page in NTVAnimeFeed(entries: [pages[page - 1]], hasMore: page < 3) }
        await model.load(.week(start: 100_000, end: 200_000))
        await model.loadRemaining()
        XCTAssertEqual(model.feed.entries.count, 3)
        let failing = NTVAnimeModel { _, page in
            if page > 1 { throw NTVAnimeError.unavailable }
            return NTVAnimeFeed(entries: [pages[0]], hasMore: true)
        }
        await failing.load(.week(start: 100_000, end: 200_000))
        await failing.loadRemaining()
        XCTAssertEqual(failing.feed.entries.count, 1)
        XCTAssertNotNil(failing.snapshot.paginationError)
    }
    func testSeasonRejectsAdultOrUnspecifiedRatingAndDeduplicatesMedia() throws {
        let json = "{\"data\":{\"Page\":{\"media\":[\(media()),\(media()),\(media(2, adult: "true")),\(media(3, adult: "null"))]}}}"
        let feed = try NTVAnimeService.decode(Data(json.utf8), for: .season(year: 2026, name: "FALL"))
        XCTAssertEqual(feed.entries.map(\.media.id), [1])
    }
    func testScheduleKeepsOnlyTheSelectedHalfOpenDayAndSortsAirings() throws {
        let request = NTVAnimeRequest.day(start: 100_000, end: 186_400)
        func airing(_ id: Int, _ time: Int) -> String {
            "{\"id\":\(id),\"episode\":2,\"airingAt\":\(time),\"media\":\(media())}"
        }
        let json = "{\"data\":{\"Page\":{\"pageInfo\":{\"hasNextPage\":true},\"airingSchedules\":[\(airing(1, 186_399)),\(airing(2, 100_000)),\(airing(3, 186_400)),\(airing(4, 99_999)),\(airing(2, 100_000))]}}}"
        let feed = try NTVAnimeService.decode(Data(json.utf8), for: request)
        XCTAssertEqual(feed.entries.map(\.id), ["airing.2", "airing.1"])
        XCTAssertTrue(feed.hasMore)
    }
    func testGraphQLErrorsAndOversizedOrExcessivePagesAreNotPresentedAsEmptySuccess() throws {
        let request = NTVAnimeRequest.season(year: 2026, name: "FALL")
        XCTAssertThrowsError(try NTVAnimeService.decode(Data("{\"data\":{\"Page\":{\"media\":[]}},\"errors\":[{\"message\":\"private remote error\"}]}".utf8), for: request))
        XCTAssertThrowsError(try NTVAnimeService.decode(Data(repeating: 32, count: (1 << 20) + 1), for: request))
        let many = (1...25).map { media($0) }.joined(separator: ",")
        XCTAssertThrowsError(try NTVAnimeService.decode(Data("{\"data\":{\"Page\":{\"media\":[\(many)]}}}".utf8), for: request))
    }
    func testArtworkCannotUseLocalHostsCredentialsOrNonHTTPS() throws {
        for image in ["http://s4.anilist.co/file/anilistcdn/media/a.jpg", "https://127.0.0.1/file/anilistcdn/media/a.jpg", "https://secret@s4.anilist.co/file/anilistcdn/media/a.jpg", "file:///private/a.jpg", "https://s4.anilist.co/file/anilistcdn/media/a.jpg?redirect=http://127.0.0.1"] {
            let item = try JSONDecoder().decode(NTVAnimeMedia.self, from: Data(media(image: image).utf8))
            XCTAssertNil(item.artwork)
        }
        XCTAssertNotNil(try JSONDecoder().decode(NTVAnimeMedia.self, from: Data(media().utf8)).artwork)
        let ordinary = "https://s4.anilist.co/file/anilistcdn/media/anime/cover/medium/test.jpg"
        let larger = "https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/test.jpg"
        func cover(_ extra: String?) throws -> NTVAnimeMedia {
            let images: [String: Any] = ["large": ordinary, "extraLarge": extra.map { $0 as Any } ?? NSNull()]
            let object: [String: Any] = ["id": 1, "title": ["romaji": "Test"], "coverImage": images]
            return try JSONDecoder().decode(NTVAnimeMedia.self, from: JSONSerialization.data(withJSONObject: object))
        }
        XCTAssertEqual(try cover(larger).artwork, larger)
        XCTAssertEqual(try cover(nil).artwork, ordinary)
        XCTAssertEqual(try cover("https://127.0.0.1/private.jpg").artwork, ordinary)
    }
    func testCalendarQueryUsesBoundedVariablesAndDoesNotEmbedSearchText() throws {
        let data = try NTVAnimeService.payload(for: .day(start: 100_000, end: 186_400))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue((payload["query"] as? String)?.contains("coverImage { extraLarge large }") == true)
        let variables = try XCTUnwrap(payload["variables"] as? [String: Int])
        XCTAssertEqual(variables["from"], 99_999)
        XCTAssertEqual(variables["to"], 186_400)
        XCTAssertThrowsError(try NTVAnimeService.payload(for: .day(start: 20, end: 10)))
        XCTAssertThrowsError(try NTVAnimeService.payload(for: .day(start: 20, end: Int.max)))
        XCTAssertThrowsError(try NTVAnimeService.payload(for: .season(year: 2026, name: "FALL) { other }")))
    }
    func testRateLimitStopsSubsequentRequestsWithoutExposingResponseBody() async throws {
        actor Counter { var count = 0; func increment() { count += 1 } }
        let counter = Counter()
        let client = NTVAnimeService { request in
            await counter.increment()
            XCTAssertEqual(request.url?.absoluteString, "https://graphql.anilist.co")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "nan"])!
            return (Data("untrusted body".utf8), response)
        }
        for _ in 0..<2 {
            do { _ = try await client.load(.season(year: 2026, name: "FALL")); XCTFail("Expected backoff") }
            catch { XCTAssertEqual(error as? NTVAnimeError, .limited) }
        }
        let count = await counter.count
        XCTAssertEqual(count, 1)
    }

    func testSummaryRemainsBoundedPlainTextInsteadOfHTML() throws {
        let json = "{\"id\":1,\"title\":{\"romaji\":\"Test\"},\"description\":\"<i>Un titre</i><br><br/>Texte &amp; suite\",\"isAdult\":false}"
        let item = try JSONDecoder().decode(NTVAnimeMedia.self, from: Data(json.utf8))
        XCTAssertFalse(item.summary.contains("<"))
        XCTAssertTrue(item.summary.contains("Texte & suite"))
        XCTAssertTrue(item.summary.contains("\n"))
        let long = "{\"id\":1,\"title\":{\"romaji\":\"Test\"},\"description\":\"" + String(repeating: "a", count: 8000) + "\"}"
        XCTAssertEqual(try JSONDecoder().decode(NTVAnimeMedia.self, from: Data(long.utf8)).summary.count, 2000)
    }

    func testPublicMetadataIsReusedWithoutSendingAnAccountOrAddon() async throws {
        actor Counter { var count = 0; func increment() { count += 1 } }
        let counter = Counter()
        let body = Data("{\"data\":{\"Page\":{\"media\":[]}}}".utf8)
        let client = NTVAnimeService { request in
            await counter.increment()
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (body, response)
        }
        let request = NTVAnimeRequest.season(year: 2026, name: "FALL")
        _ = try await client.load(request)
        _ = try await client.load(request)
        let count = await counter.count
        XCTAssertEqual(count, 1, "Returning to the same season must use its short-lived cache.")
    }

    func testAnimeOriginalVoiceTakesJapaneseChineseOrKorean() {
        let orig = AudioLanguageMatch.originalVoice
        XCTAssertTrue(AudioLanguageMatch.matches(code: "jpn", label: nil, preferred: orig))
        XCTAssertTrue(AudioLanguageMatch.matches(code: "chi", label: nil, preferred: orig), "A donghua keeps its Chinese voices.")
        XCTAssertTrue(AudioLanguageMatch.matches(code: "ko", label: nil, preferred: orig))
        XCTAssertTrue(AudioLanguageMatch.matches(code: nil, label: "Japanese · AAC · 2ch", preferred: orig))
        XCTAssertFalse(AudioLanguageMatch.matches(code: "fre", label: nil, preferred: orig))
        XCTAssertFalse(AudioLanguageMatch.matches(code: nil, label: "French · AC3 · 6ch", preferred: orig))
        XCTAssertFalse(AudioLanguageMatch.matches(code: "eng", label: nil, preferred: orig))
        XCTAssertEqual(AudioLanguageMatch.displayName(for: orig), "Voix originale")
        var value = PlayerSettings.default
        value.preferredAudioLanguage = "fr"
        value.animeLanguages.enabled = true
        value.animeLanguages.audio = orig
        XCTAssertEqual(value.resolvedForAnime(true).preferredAudioLanguage, orig)
        XCTAssertEqual(value.resolvedForAnime(false).preferredAudioLanguage, "fr", "Films and series keep their own language.")
    }

    func testUntouchedAnimeSettingsMoveToVOSTFROnlyOnce() {
        var untouched = PlayerSettings.default
        PlayerSettingsStore.migrateAnimeToOriginalVoice(&untouched)
        XCTAssertTrue(untouched.animeLanguages.enabled)
        XCTAssertEqual(untouched.animeLanguages.audio, AudioLanguageMatch.originalVoice)
        XCTAssertTrue(untouched.animeLanguages.subtitlesEnabled)
        XCTAssertEqual(untouched.animeLanguages.subtitle, "fr")
        var chosen = PlayerSettings.default
        chosen.animeLanguages.subtitlesEnabled = false
        PlayerSettingsStore.migrateAnimeToOriginalVoice(&chosen)
        XCTAssertFalse(chosen.animeLanguages.enabled, "A choice made in Settings is left alone.")
        var english = PlayerSettings.default
        english.animeLanguages.enabled = true
        english.animeLanguages.audio = "en"
        PlayerSettingsStore.migrateAnimeToOriginalVoice(&english)
        XCTAssertEqual(english.animeLanguages.audio, "en")
    }

    func testTheSeriesOwnLanguageLeadsTheSettingsLanguage() {
        func order(_ remembered: String?, _ setting: String) -> [String] {
            PlayerViewModel.audioPreferenceOrder(remembered: remembered, setting: setting).map(\.language)
        }
        XCTAssertEqual(order("ja", "fr"), ["ja", "fr"], "A series switched to Japanese stays Japanese; French catches files without it.")
        XCTAssertEqual(order(nil, "fr"), ["fr"])
        XCTAssertEqual(order("", "fr"), ["fr"])
        XCTAssertEqual(order("fr", "fra"), ["fr"], "One language, asked once.")
        XCTAssertEqual(order("ja", ""), ["ja"])
        XCTAssertTrue(order(nil, "").isEmpty)
        XCTAssertEqual(PlayerViewModel.audioPreferenceOrder(remembered: "ja", setting: "fr").first?.why,
                       "remembered for this title")
    }

    // Voix originale: the anime's own country decides which voice leads.
    func testTheOriginalVoiceFollowsTheAnimesCountry() throws {
        func origin(_ country: String) throws -> String? {
            try JSONDecoder().decode(NTVAnimeMedia.self, from: Data(
                "{\"id\":1,\"title\":{\"romaji\":\"A\"},\"isAdult\":false,\"countryOfOrigin\":\"\(country)\"}".utf8)).originalLanguage
        }
        XCTAssertEqual(try origin("JP"), "ja")
        XCTAssertEqual(try origin("CN"), "zh")
        XCTAssertEqual(try origin("TW"), "zh")
        XCTAssertEqual(try origin("KR"), "ko")
        XCTAssertNil(try origin("US"))
        func order(_ remembered: String?, _ setting: String, _ original: String?) -> [String] {
            PlayerViewModel.audioPreferenceOrder(remembered: remembered, setting: setting, original: original).map(\.language)
        }
        XCTAssertEqual(order(nil, "orig", "zh"), ["zh", "orig"], "A donghua asks for Chinese first, any original voice after.")
        XCTAssertEqual(order(nil, "orig", "ja"), ["ja", "orig"], "A Japanese anime with a Chinese dub stays Japanese.")
        XCTAssertEqual(order(nil, "orig", nil), ["orig"], "Unknown country: as before.")
        XCTAssertEqual(order("ja", "orig", "ja"), ["ja", "orig"], "One language, asked once.")
        XCTAssertEqual(order("fr", "orig", "ko"), ["fr", "ko", "orig"], "The series' own choice still leads.")
        XCTAssertEqual(order(nil, "fr", "zh"), ["fr"], "Only « Voix originale » follows the country.")
        let payload = try XCTUnwrap(String(data: try NTVAnimeService.payload(for: .season(year: 2026, name: "FALL")), encoding: .utf8))
        XCTAssertTrue(payload.contains("countryOfOrigin") && payload.contains("status"))
    }

    @MainActor
    func testTheOriginStaysPerProfileAndFollowsTheSearchStartedFromTheAnime() throws {
        let suite = "ntv.anime.origin.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let item = MetaItem(id: "tt123", type: "series", name: "Donghua")
        let store = NTVAnimeLibrary(defaults: defaults)
        XCTAssertNil(store.originalLanguage(for: item, profile: 1))
        store.remember(item, profile: 1, originalLanguage: "zh")
        XCTAssertEqual(store.originalLanguage(for: item, profile: 1), "zh")
        XCTAssertEqual(NTVAnimeLibrary(defaults: defaults).originalLanguage(
            for: MetaItem(id: "tt123", type: "tv", name: "Autre nom"), profile: 1), "zh", "Kept across launches.")
        XCTAssertNil(store.originalLanguage(for: item, profile: 2))
        store.remember(item, profile: 1, originalLanguage: "fr")
        XCTAssertEqual(store.originalLanguage(for: item, profile: 1), "zh", "Only Japanese, Chinese or Korean.")
        XCTAssertFalse(String(describing: defaults.dictionaryRepresentation()).contains("tt123"), "Digests only.")
        store.noteSearch(title: "Link Click", originalLanguage: "zh")
        XCTAssertEqual(store.originalLanguage(searchedFor: "Link Click"), "zh")
        XCTAssertNil(store.originalLanguage(searchedFor: "Autre titre"))
    }

    func testTheDetailsAskTheTitlesIdAndKeepOnlyTheAnimeSeasonsAround() throws {
        let payload = try XCTUnwrap(String(data: try NTVAnimeService.detailsPayload(id: 42), encoding: .utf8))
        XCTAssertTrue(payload.contains("\"id\":42") && payload.contains("relations") && payload.contains("nextAiringEpisode"))
        XCTAssertThrowsError(try NTVAnimeService.detailsPayload(id: 0))
        func edge(_ kind: String, _ type: String, _ id: Int) -> String {
            let node = media(id).dropLast() + ",\"type\":\"\(type)\"}"
            return "{\"relationType\":\"\(kind)\",\"node\":\(node)}"
        }
        let body = "{\"data\":{\"Media\":{\"id\":42,\"studios\":{\"nodes\":[{\"name\":\" MAPPA \"}]},"
            + "\"nextAiringEpisode\":{\"episode\":10,\"airingAt\":2000000000},\"relations\":{\"edges\":["
            + [edge("ADAPTATION", "MANGA", 5), edge("SEQUEL", "MANGA", 6), edge("PREQUEL", "ANIME", 7),
               edge("SEQUEL", "ANIME", 8)].joined(separator: ",") + "]}}}}"
        let details = try NTVAnimeService.decodeDetails(Data(body.utf8), id: 42)
        XCTAssertEqual(details.studio, "MAPPA")
        XCTAssertEqual(details.nextEpisode, 10)
        XCTAssertEqual(details.nextAiringAt, Date(timeIntervalSince1970: 2_000_000_000))
        XCTAssertEqual(details.previous?.id, 7)
        XCTAssertEqual(details.next?.id, 8, "The manga sequel is left out.")
        XCTAssertThrowsError(try NTVAnimeService.decodeDetails(Data(body.utf8), id: 43), "Another title's answer is refused.")
    }

    func testTheNextEpisodeSaysTheShortestClearDay() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 10)))
        func at(_ day: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 17, minute: 30)))
        }
        func label(_ day: Int) throws -> String {
            NTVAnimeDetails.nextEpisodeLabel(episode: 10, at: try at(day), now: now, calendar: calendar)
        }
        XCTAssertEqual(try label(19), "Épisode 10 · aujourd’hui à 17:30")
        XCTAssertEqual(try label(20), "Épisode 10 · demain à 17:30")
        XCTAssertEqual(try label(22), "Épisode 10 · mardi à 17:30")
        let far = try label(29)
        XCTAssertTrue(far.hasPrefix("Épisode 10 · mardi") && far.contains("29 décembre") && far.hasSuffix("à 17:30"), far)
    }
}

private final class NTVAnimeOversizedDefaults: UserDefaults, @unchecked Sendable {
    override func data(forKey defaultName: String) -> Data? {
        Data(repeating: 32, count: (1 << 20) + 1)
    }
}

private actor NTVAnimeFeedGate {
    private var continuation: CheckedContinuation<NTVAnimeFeed, Never>?
    private(set) var started = false
    func wait() async -> NTVAnimeFeed {
        started = true
        return await withCheckedContinuation { continuation = $0 }
    }
    func release(_ feed: NTVAnimeFeed) {
        continuation?.resume(returning: feed)
        continuation = nil
    }
}
