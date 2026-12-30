import SwiftUI
import AVKit

@MainActor
final class DetailViewModel: ObservableObject {
    /// Keep the artwork selected in the catalog throughout this visit. An addon
    /// can return a different crop a second later; it must not replace this one.
    let openingBackground: String?
    let openingLogo: String?
    let openingPoster: String?
    @Published var meta: MetaItem {
        didSet {
            episodeCache.removeAll()
            allEpisodesCache = nil
        }
    }

    /// Memoized per-season episode lists. `episodes(season:)` filters, sorts
    /// and dedups the FULL `videos` array per call, and the page's body used
    /// to call it per season, twice per body pass (`seriesPlayTarget` + the
    /// episode row) — on an A8, per D-pad move, for a 400-episode series.
    /// The lists only change when `meta` itself is reassigned (didSet above).
    private var episodeCache: [Int: [MetaVideo]] = [:]
    private var allEpisodesCache: [MetaVideo]?

    func episodes(season: Int) -> [MetaVideo] {
        if let cached = episodeCache[season] { return cached }
        let list = meta.episodesIncludingLinkedSpecials(season: season)
        episodeCache[season] = list
        return list
    }

    /// Every episode in playback order (season by season), memoized.
    var allEpisodesInPlayOrder: [MetaVideo] {
        if let allEpisodesCache { return allEpisodesCache }
        let all = meta.playbackSeasons.flatMap { episodes(season: $0) }
        allEpisodesCache = all
        return all
    }
    @Published var selectedSeason: Int?
    @Published var isLoading = true
    @Published var cast: [TMDBService.CastMember] = []
    var displayCast: [MetaCastMember] {
        let enriched = crew + cast
        let supplied = meta.castDetails ?? []
        guard !enriched.isEmpty else {
            return supplied.contains(where: { $0.profileURL != nil }) ? supplied : []
        }
        return enriched.map { member in
            let photo = member.profileURL ?? supplied.first(where: { $0.tmdbID == member.id })?.profileURL
            return MetaCastMember(name: member.name, character: member.character, profileURL: photo, tmdbID: member.id)
        }
    }
    @Published var moreLikeThis: [MetaItem] = []
    /// TMDB had its chance at « À découvrir aussi » (answered, failed, or is
    /// not configured). Until then the local fallback stays out, so the row
    /// does not swap its posters under the viewer when TMDB answers.
    @Published var similarSettled = false
    @Published var collection: TMDBService.CollectionRef?
    @Published var collectionParts: [MetaItem] = []
    @Published var companies: [TMDBService.Company] = []
    @Published var trailers: [TMDBService.Trailer] = []
    /// The trailer add-ons and TMDB have answered. Until then the trailer
    /// button shows anyway, and waits when pressed.
    @Published var trailersSettled = false
    private var addonTrailer: TMDBService.Trailer?
    @Published var comments: [TraktService.Comment] = []
    @Published var mdbRatings: MDBListRatings?
    @Published var crew: [TMDBService.CastMember] = []
    @Published var director: String?
    @Published var country: String?
    @Published var language: String?
    @Published var releaseDate: String?
    @Published var contentRating: String?
    @Published var parentalGuide: [ParentalGuideEntry] = []
    /// Per-season episode extras (rating / air date), keyed season → episode.
    @Published var episodeExtras: [Int: [Int: TMDBService.EpisodeExtra]] = [:]
    @Published var episodeCasts: [String: [TMDBService.CastMember]] = [:]
    private var loadingEpisodeCast = Set<String>()

    init(item: MetaItem) {
        meta = item
        openingBackground = item.background ?? item.poster
        openingLogo = item.logo
        openingPoster = item.poster
    }

    /// The `.task` that calls this re-runs on every return from Sources or
    /// the player (the cover hides this view); reloading six endpoints and
    /// republishing every row each time was pure churn with a visible flash.
    private var hasLoaded = false

    /// The TMDB enrichment (cast, more-like-this, collection, trailers,
    /// director…) came back empty on the last try. One flaked request used to
    /// leave the page permanently half-loaded — everything below the Play
    /// button missing, latched behind `hasLoaded` with nothing that would
    /// ever ask again. Now the `.task` re-run on every reappearance retries
    /// just the enrichment while this is set.
    private var enrichmentPending = false

    /// The core load (identity + episodes) reached its natural end. Distinct
    /// from `hasLoaded`, which latches at ENTRY: a reappearance while a
    /// cancelled load is still unwinding used to read the latch, skip loading,
    /// and only then have the old task's defer reset it — a page stuck on the
    /// stub for that whole visit.
    private var coreLoaded = false

    func load(addonManager: AddonManager, mdbSettings: MDBListSettings = .default, tmdb: TMDBSettings = .default, parentalGuideEnabled: Bool = false) async {
        // A previous load is mid-flight or mid-unwind: wait it out briefly.
        // Either it completes (we then just handle the enrichment retry) or
        // its cancellation defer drops the latch and this run loads for real.
        var waited = 0
        while hasLoaded, !coreLoaded, !Task.isCancelled, waited < 30 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 1
        }
        guard !hasLoaded else {
            if enrichmentPending { await enrich(tmdb: tmdb) }
            return
        }
        hasLoaded = true
        // The `.task` is cancelled by `onDisappear` (Play is focusable from
        // the first frame), and a cancelled load leaves the stub meta — with
        // no episodes. Un-latch so the next appearance loads for real.
        defer { if Task.isCancelled { hasLoaded = false } }
        useEpisodeExtras = tmdb.useEpisodes
        // Canonicalize the identity FIRST: TMDB-sourced items arrive as
        // `tmdb:<n>`, but progress / watched / library are keyed by id — the
        // same movie found via different addons would otherwise never match
        // its own Continue Watching entry (and Cinemeta can't serve tmdb: ids
        // at all). Resolve to the IMDb tt id once, cached inside TMDBService.
        if meta.id.hasPrefix("tmdb:"), let n = Int(meta.id.dropFirst("tmdb:".count)),
           let tt = await TMDBService.imdbID(tmdbID: n, isMovie: !meta.isSeries) {
            meta = MetaItem(
                id: tt, type: meta.type, name: meta.name,
                poster: meta.poster, background: meta.background, logo: meta.logo,
                description: meta.description, releaseInfo: meta.releaseInfo,
                imdbRating: meta.imdbRating, runtime: meta.runtime,
                genres: meta.genres, cast: meta.cast, videos: meta.videos,
                posterFallback: meta.posterFallback, released: meta.released, castDetails: meta.castDetails
            )
        }
        // Kick off TMDB enrichment + Trakt comments in parallel with the meta fetch.
        // No key, no enrichment: TMDB now runs on the viewer's own key, and
        // without one every one of these requests is a guaranteed 401.
        let enrichTask = tmdb.isUsable
            ? Task { await TMDBService.detail(imdbID: meta.id, type: meta.type, language: tmdb.language) }
            : nil
        let trailerAddons = addonManager.trailerAddons
        let trailerSeries = meta.isSeries, trailerID = MetaItem.upNextShowID(from: meta.id) ?? meta.id
        let trailerTask = Task { await AddonTrailerFinder.find(addons: trailerAddons, isSeries: trailerSeries, id: trailerID) }
        let commentsTask = Task { await TraktService.comments(imdbID: meta.id, type: meta.type) }
        let ratingsTask = Task { await loadMDBRatings(settings: mdbSettings) }

        // Ask every meta add-on that could serve this id, not just the first.
        //
        // The first answer used to be the only answer, so a series from a
        // catalog-only add-on (Kaptain's mega collection and friends) whose id
        // no installed meta provider really serves came back with a name and
        // NO `videos` — a detail page with no season or episode list at all,
        // and nothing that tried anybody else. Keep the first usable meta as a
        // floor and keep going until one carries episodes.
        //
        // Capped: a viewer with a dozen meta add-ons installed should not pay a
        // dozen round trips on a title none of them can serve. Four is past the
        // id-prefix matches and a couple of long shots.
        //
        // A movie has nothing more to find; a series is only done when it has
        // an episode list. A hung add-on no longer holds the page (and Play
        // with it) for 20 s: after 3 s the next one is asked as well.
        let addons = Array(addonManager.metaAddons(for: meta.type, id: meta.id).prefix(4))
        let type = meta.type, id = meta.id, isSeries = meta.isSeries
        if let best = await firstUsefulAnswer(addons, isComplete: { (found: MetaItem) in
            !isSeries || !(found.videos ?? []).isEmpty
        }, {
            try? await StremioAPI.meta(addon: $0, type: type, id: id)
        }) { meta = best }
        // An add-on "Up Next" row (`simkl_upnext_tt0903747_S3E7`, see
        // `MetaItem.upNextShowID`) is fetched under its own id above — that is
        // what makes it open on its one next episode — but kept under that id,
        // everything played from here saved progress and watched history
        // against an id no other store or stream add-on knows, and resuming it
        // from Continue Watching found nothing. Same meta, the show's real id.
        if let showID = MetaItem.upNextShowID(from: meta.id) {
            meta = meta.withID(showID)
        }
        // Still no episodes: TMDB knows the structure of essentially every
        // series, and an episode list from there is far better than a detail
        // page that can't be played.
        if meta.isSeries, (meta.videos ?? []).isEmpty, TMDBService.hasAPIKey {
            let episodes = await TMDBService.episodes(for: meta.id, type: meta.type)
            if !episodes.isEmpty {
                meta = MetaItem(
                    id: meta.id, type: meta.type, name: meta.name,
                    poster: meta.poster, background: meta.background, logo: meta.logo,
                    description: meta.description, releaseInfo: meta.releaseInfo,
                    imdbRating: meta.imdbRating, runtime: meta.runtime,
                    genres: meta.genres, cast: meta.cast, videos: episodes,
                    posterFallback: meta.posterFallback, released: meta.released, castDetails: meta.castDetails
                )
            }
        }
        if selectedSeason == nil {
            selectedSeason = meta.regularSeasons.first ?? meta.seasons.first
        }
        if let season = selectedSeason { await loadSeason(season) }
        // Episodes are ready now — stop blocking the episode section (gated on
        // `isLoading`) behind Trakt comments / MDBList ratings / parental guide
        // below. Those are unrelated to episodes and can each be slow
        // themselves; a meta addon that aggregates several sources per request
        // (e.g. AIOMetadata) was already the slow part of this load, and
        // chaining three more independent network calls after it responded
        // just made "episodes" wait even longer for no reason.
        isLoading = false

        // Unwinding on cancellation: the garnish tasks below were already
        // launched — kill them rather than let three network round trips run
        // to completion for a page the viewer left. (Each aborted visit used
        // to orphan all three.)
        if Task.isCancelled {
            enrichTask?.cancel()
            trailerTask.cancel()
            commentsTask.cancel()
            ratingsTask.cancel()
            return
        }
        coreLoaded = true
        // An add-on's trailer comes first and does not wait for TMDB; without
        // one, nothing is published before TMDB has answered too.
        Task { [weak self] in
            let found = await trailerTask.value
            if let self, let found {
                self.addonTrailer = found
                self.trailers = [found]
                self.trailersSettled = true
            }
            let detail = await enrichTask?.value ?? nil
            guard let self else { return }
            if tmdb.useTrailers, let detail { self.publishTrailers(detail.trailers) }
            self.trailersSettled = true
        }
        // The rest is garnish riding slow endpoints. Awaiting it HERE kept the
        // load task alive for the whole TMDB round trip, so a cancelled task
        // could not unwind (the latch stayed up, and a quick exit-and-return
        // found a page that refused to load). Applied from its own task; each
        // publish is main-actor via the view model.
        Task { [weak self] in
            guard let self else { return }
            await self.apply(detail: await enrichTask?.value ?? nil, tmdb: tmdb)
            self.similarSettled = true
            self.comments = await commentsTask.value
            self.mdbRatings = await ratingsTask.value
            // Content advisories (IMDb parents guide) once the id is canonical tt.
            if parentalGuideEnabled, self.meta.id.hasPrefix("tt") {
                self.parentalGuide = await ParentalGuideService.guide(imdbID: self.meta.id)
            }
        }
    }

    /// Fetch (or re-fetch) the TMDB enrichment and fold it in. Sets
    /// `enrichmentPending` while it has not succeeded, so a reappearance of
    /// the page tries again instead of leaving the sections empty for good.
    private func enrich(tmdb: TMDBSettings) async {
        guard tmdb.isUsable else { enrichmentPending = false; return }
        await apply(detail: await TMDBService.detail(imdbID: meta.id, type: meta.type, language: tmdb.language), tmdb: tmdb)
    }

    private func publishTrailers(_ listed: [TMDBService.Trailer]) {
        let all = [addonTrailer].compactMap { $0 } + listed.filter { $0.youtubeKey != addonTrailer?.youtubeKey }
        if all != trailers { trailers = all }
    }

    func apply(detail: TMDBService.Detail?, tmdb: TMDBSettings) async {
        guard tmdb.isUsable else { enrichmentPending = false; return }
        guard let detail else {
            // Nothing came back (network flake, TMDB hiccup). Remember to
            // retry — but only when a key exists and enrichment was expected.
            enrichmentPending = TMDBService.hasAPIKey
            return
        }
        enrichmentPending = false
        // Granular TMDB toggles gate which enriched sections appear.
        if tmdb.useCredits {
            cast = detail.cast
            crew = detail.crew
            director = detail.director
        }
        if tmdb.useDetails {
            if let overview = detail.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !overview.isEmpty {
                meta.description = overview
            }
            country = detail.country
            language = detail.language
        }
        contentRating = detail.contentRating
        if tmdb.useReleaseDates { releaseDate = detail.releaseDate }
        if tmdb.useMoreLikeThis { moreLikeThis = detail.moreLikeThis.deduplicatedByID() }
        if tmdb.useProductions { companies = detail.companies }
        // While the add-ons are still looking, `load` publishes them.
        if tmdb.useTrailers, trailersSettled { publishTrailers(detail.trailers) }
        if tmdb.useCollections {
            collection = detail.collection
            if let collection {
                collectionParts = await TMDBService.collectionItems(id: collection.id)
                    .filter { $0.id != meta.id }
                    .deduplicatedByID()
            }
        }
    }

    /// Fetch MDBList source ratings, resolving a tmdb id to imdb first if needed.
    private func loadMDBRatings(settings: MDBListSettings) async -> MDBListRatings? {
        guard settings.isConfigured else { return nil }
        let imdbID: String?
        if meta.id.hasPrefix("tt") {
            imdbID = meta.id
        } else if let (tid, isMovie) = await TMDBService.resolveTMDBID(from: meta.id, type: meta.type) {
            imdbID = await TMDBService.imdbID(tmdbID: tid, isMovie: isMovie)
        } else {
            imdbID = nil
        }
        guard let imdbID else { return nil }
        return await MDBListService.ratings(imdbID: imdbID, type: meta.type, settings: settings)
    }

    /// Whether to fetch per-episode TMDB extras (ratings / air dates). Set from
    /// the TMDB "Episodes" toggle when the detail loads.
    var useEpisodeExtras = true

    /// Load per-episode ratings + air dates for a season (once, cached).
    func loadSeason(_ season: Int) async {
        guard useEpisodeExtras, episodeExtras[season] == nil, meta.isSeries else { return }
        let extras = await TMDBService.seasonEpisodes(imdbID: meta.id, type: meta.type, season: season)
        if !extras.isEmpty { episodeExtras[season] = extras }
    }

    func loadCast(for episode: MetaVideo) async {
        guard meta.isSeries, episodeCasts[episode.id] == nil, !loadingEpisodeCast.contains(episode.id) else { return }
        loadingEpisodeCast.insert(episode.id)
        defer { loadingEpisodeCast.remove(episode.id) }
        let cast = await TMDBService.episodeCast(imdbID: meta.id, type: meta.type, episode: episode)
        // A cancelled cell task (scrolled away / page dismissed) must not
        // publish — each insert re-renders the whole page.
        if !Task.isCancelled, !cast.isEmpty { episodeCasts[episode.id] = cast }
    }
}

private extension View {
    /// Adds the hold-Select menu to the Play button ONLY while an auto-select
    /// feature is armed (Play Manually / Play in Infuse); with both off, Play
    /// already opens the source list, so there is no menu at all.
    ///
    /// `key` names what the actions capture (the episode Play would start):
    /// the page observes every store, so without it each publish rebuilt this
    /// menu while open — see `StableContextMenu`.
    @ViewBuilder
    func playManuallyMenu(enabled: Bool,
                          key: String,
                          action: @escaping () -> Void,
                          infuse: (() -> Void)? = nil) -> some View {
        if enabled {
            modifier(PlayManuallyMenu(key: key, action: action, infuse: infuse))
        } else {
            self
        }
    }
}

/// A modifier, not a plain wrapper: inside `StableContextMenu` its `content`
/// is the modifier's proxy, so the Play button itself keeps updating (its
/// title changes when episodes load) while only the menu is held.
private struct PlayManuallyMenu: ViewModifier {
    let key: String
    let action: () -> Void
    let infuse: (() -> Void)?

    func body(content: Content) -> some View {
        StableContextMenu(content: content, key: key + (infuse == nil ? "" : "|infuse")) {
            // Marks that tvOS actually asked for this menu's content, so a
            // "hold does nothing" report can be split into "the press
            // never became a long-press" vs "the menu built and failed to
            // present" without guessing. Costs nothing when the hold probe
            // is off.
            let _ = HoldProbe.log("MENU BUILT — detail Play")
            Button(action: action) {
                Label("Choisir une source", systemImage: "list.and.film")
            }
            if let infuse {
                Button(action: infuse) {
                    Label("Lire avec Infuse", systemImage: "arrow.up.forward.app.fill")
                }
            }
        }
        .equatable()
    }
}

struct DetailView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var addonManager: AddonManager
    @EnvironmentObject private var progressStore: ProgressStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var watched: WatchedStore
    @EnvironmentObject private var ratings: RatingsStore
    @EnvironmentObject private var mdblist: MDBListSettingsStore
    @EnvironmentObject private var tmdbSettings: TMDBSettingsStore
    @EnvironmentObject private var layout: HomeCatalogSettingsStore
    @EnvironmentObject private var playerSettings: PlayerSettingsStore
    @EnvironmentObject private var profiles: ProfileStore
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @StateObject private var viewModel: DetailViewModel

    let onPlay: (MetaItem, MetaVideo?) -> Void
    /// Open the manual source list, bypassing Auto Link Selector (hold-Play).
    var onPlayManually: (MetaItem, MetaVideo?) -> Void = { _, _ in }
    /// Resolve the auto-picked link and hand it to Infuse (hold-Play).
    var onPlayInInfuse: (MetaItem, MetaVideo?) -> Void = { _, _ in }
    let onPlayFromBeginning: (MetaItem, MetaVideo?) -> Void
    /// Shuffle (the dice, shows only): play this random episode, then keep
    /// going on random episodes with no source list.
    var onShuffle: (MetaItem, MetaVideo) -> Void = { _, _ in }
    var onSelectItem: (MetaItem) -> Void = { _ in }
    var onSelectPerson: (Int, String) -> Void = { _, _ in }
    var onSelectCompany: (Int, String) -> Void = { _, _ in }
    @State private var activeTrailer: TMDBService.Trailer?
    /// The trailer button was pressed before the trailer was found.
    @State private var trailerRequested = false
    /// The preview plays once per visit; watching the trailer counts too.
    @State private var trailerSeen = false
    /// The last move at the top of the page; the preview waits from there.
    @State private var lastMoveAt = Date()
    /// « À découvrir aussi » built from Home's catalogs when TMDB gave nothing.
    @State private var localSimilar: [MetaItem] = []
    /// The action row's controls, for the enter-lands-on-Play redirect.
    private enum ActionControl: Hashable {
        case play, sources, startOver, library, watched, rate, trailer, shuffle
    }
    /// Entering the action row from ANY direction lands on the Play button:
    /// when focus arrives on any other control while the row didn't previously
    /// hold focus, it's immediately redirected to Play. (`.focusScope`, and
    /// `.defaultFocus` applied to the ROW, both BROKE directional entry into
    /// the row's focusSection on tvOS 26; this manual redirect doesn't. The
    /// `.defaultFocus` on the scroll view in `body` is a different thing —
    /// it only decides the page's OPENING focus, not directional moves.)
    @FocusState private var actionFocus: ActionControl?
    /// How Play was pressed while a series' episode list was still loading —
    /// replayed against the real episode the moment it resolves.
    private enum PendingPlay { case auto, manual, infuse }
    @State private var pendingSeriesPlay: PendingPlay?
    @State private var showRatingPicker = false
    /// Title logo already judged (audit D6): until then it stays hidden, so an
    /// unbalanced logo never shows for a frame before the text replaces it.
    @State private var judgedLogo: String?
    /// The logo judged unbalanced: the title is set in text instead.
    @State private var textInsteadOfLogo: String?
    /// Colour of this title's artwork, observed by its own leaves only.
    @State private var artworkTint = NTVCanvasTint()
    /// Trailer playing silently in the backdrop after the idle delay.
    @State private var backdropPlayer: AVPlayer?
    @State private var showBackdropTrailer = false
    /// Loop observer for the backdrop trailer, removed on teardown — otherwise
    /// every Detail visit leaves a dead block registered with the notification
    /// center forever.
    /// Fires when the backdrop trailer reaches its end — see
    /// `restoreBackdropArtwork()`.
    @State private var backdropEndToken: NSObjectProtocol?
    /// Holds the teardown until the fade has finished. Cancellable, because a
    /// page leaving (or a new trailer arming) must win over a fade in flight.
    @State private var backdropFadeTask: Task<Void, Never>?
    /// Netflix-style: once the muted backdrop trailer has been playing and the
    /// user stays idle a beat longer, the page chrome fades away and the
    /// trailer takes the full screen (with sound). Any press/move restores.
    @State private var trailerFullscreen = false
    @State private var teaserFocused = false
    /// The synopsis teaser becomes focusable only once Play has held focus
    /// (or a moment has passed). It is the topmost focusable on the page, so
    /// whenever the engine re-resolved — the page's data landing a beat after
    /// the first frame — it went there, and the correction back to Play was
    /// the visible "starts on the plot, then jumps" hop. Unfocusable, it can't
    /// be the engine's pick; Up from Play reaches it as soon as it is armed.
    @State private var teaserArmed = false
    /// Bumped on any tracked focus change; re-arms (or cancels) the idle timer.
    @State private var interactionCount = 0
    /// Set when the user backs OUT of full-screen: the idle timer stays
    /// disarmed until they actually move again, so exiting doesn't bounce
    /// straight back into full-screen after the next 2 idle seconds.
    @State private var fullscreenCooldown = false
    /// When full-screen was last exited; focus changes inside a short window
    /// after it are the programmatic restore, not the user moving.
    @State private var fullscreenExitedAt = Date.distantPast
    /// True only while the muted backdrop trailer is actually rendering
    /// frames. `showBackdropTrailer` flips as soon as the player is created,
    /// long before the first frame — full-screen used to fade the chrome out
    /// over the static backdrop, then eat the next press to come back.
    @State private var backdropTrailerPlaying = false
    @State private var backdropStatusObserver: NSKeyValueObservation?
    /// Watches the ITEM, not the player — see `startBackdropTrailerIfEnabled`.
    @State private var backdropItemObserver: NSKeyValueObservation?
    @FocusState private var fullscreenTrailerFocus: Bool

    init(
        item: MetaItem,
        onPlay: @escaping (MetaItem, MetaVideo?) -> Void,
        onPlayManually: @escaping (MetaItem, MetaVideo?) -> Void = { _, _ in },
        onPlayInInfuse: @escaping (MetaItem, MetaVideo?) -> Void = { _, _ in },
        onPlayFromBeginning: @escaping (MetaItem, MetaVideo?) -> Void = { _, _ in },
        onShuffle: @escaping (MetaItem, MetaVideo) -> Void = { _, _ in },
        onSelectItem: @escaping (MetaItem) -> Void = { _ in },
        onSelectPerson: @escaping (Int, String) -> Void = { _, _ in },
        onSelectCompany: @escaping (Int, String) -> Void = { _, _ in }
    ) {
        _viewModel = StateObject(wrappedValue: DetailViewModel(item: item))
        self.onPlay = onPlay
        self.onPlayManually = onPlayManually
        self.onPlayInInfuse = onPlayInInfuse
        self.onShuffle = onShuffle
        self.onPlayFromBeginning = onPlayFromBeginning
        self.onSelectItem = onSelectItem
        self.onSelectPerson = onSelectPerson
        self.onSelectCompany = onSelectCompany
    }

    /// Whether SOME auto-selection will act on Play — the per-profile Auto
    /// Link Selector or the global "Auto-play best source". Either one means
    /// Play skips the source list, so either one earns the hold-for-manual
    /// menu; gating on the selector alone left global-auto-play users with no
    /// way to reach the list at all.
    private var autoLinkOn: Bool {
        profiles.activeAutoLink.enabled || playerSettings.settings.autoPlaySourceEnabled
    }

    private var isNTV: Bool { theme.palette.id == NTVDesign.palette.id }
    @ScaledMetric(relativeTo: .title) private var seanimeTitleSize: CGFloat = 56
    @ScaledMetric(relativeTo: .callout) private var metadataLineHeight: CGFloat = 34
    @ScaledMetric(relativeTo: .body) private var synopsisHeight: CGFloat = 130

    var body: some View {
        ZStack {
            ATVBackground()
            backdrop
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: OrivioSpacing.xl) {
                    header
                    if viewModel.meta.isSeries {
                        episodesSection
                    }
                    castSection
                    collectionSection
                    moreLikeThisSection
                    companiesSection
                    if isNTV, hasDetailFacts {
                        VStack(alignment: .leading, spacing: OrivioSpacing.md) {
                            RowHeader(title: viewModel.meta.isSeries ? "Détails de la série" : "Détails du film")
                            detailFacts.padding(.horizontal, NTVViewport.horizontalInset)
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("ntv.detail.facts")
                    }
                    commentsSection
                }
                .padding(.bottom, OrivioSpacing.huge)
            }
            .scrollClipDisabled()
            // Play owns the page from the first frame. Without this the focus
            // engine picks the topmost focusable — the synopsis teaser — and
            // the action row's entry redirect then hops focus down to Play in
            // a later frame, which reads as the page snatching focus away from
            // whatever you were looking at.
            .defaultFocus($actionFocus, .play)
            .opacity(trailerFullscreen ? 0 : 1)
            // Hidden is NOT unfocusable: without this, focus could stay on the
            // invisible synopsis during full-screen — whose move-handler then
            // swallowed every press, locking full-screen mode in.
            .disabled(trailerFullscreen)

            // Full-screen trailer mode: an invisible focusable overlay holds
            // focus; ANY input — move, Select, Menu, ⏯ — restores the page.
            // NOT a Button: one with a fully transparent label never becomes
            // focusable, so nothing held focus and full-screen locked in.
            if trailerFullscreen {
                Color.black.opacity(0.001)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                    .focusable()
                    .focused($fullscreenTrailerFocus)
                    .onMoveCommand { _ in exitTrailerFullscreen() }
                    .onExitCommand { exitTrailerFullscreen() }
                    .onPlayPauseCommand { exitTrailerFullscreen() }
                    .onTapGesture { exitTrailerFullscreen() }
            }
        }
        .toolbar(isNTV ? .hidden : .automatic, for: .navigationBar)
        // Arm the idle → full-screen countdown only while the viewer is resting
        // on the SYNOPSIS — never while focus is on the action row.
        //
        // Resting on Play is not idling: Play is this page's DEFAULT focus, so
        // the countdown fired on every visit and dissolved the page a few
        // seconds after it opened (device trailer delay 3s + 6s idle). The
        // chrome goes to `.opacity(0)` and `.disabled`, which DELETES the Play
        // button mid-visit: a hold-Select that overlaps the takeover is
        // cancelled, and one attempted after it only restores the chrome. That
        // is the second, independent half of "the hold menu on Play doesn't
        // work" — measured on the sim: without this gate the page reached
        // `fs=1` 17s after opening and focus was stranded off the row; with it,
        // Play held focus for 14m45s across 205 samples and it never fired.
        // Full screen is still reachable on demand from the trailer button.
        .task(id: "\(backdropTrailerPlaying)#\(interactionCount)#\(trailerFullscreen)") {
            guard backdropTrailerPlaying, !trailerFullscreen, !fullscreenCooldown,
                  activeTrailer == nil, !showRatingPicker,
                  teaserFocused, actionFocus == nil else { return }
            // A real rest, not a reading pause: the first press after the
            // chrome fades only brings it back, so this must never fire while
            // someone is still deciding.
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, backdropTrailerPlaying, !trailerFullscreen,
                  !fullscreenCooldown, activeTrailer == nil, !showRatingPicker,
                  teaserFocused, actionFocus == nil,
                  !PiPHandoff.shared.isActive else { return }
            // Un-muting needs a live audio session — the muted backdrop
            // deliberately runs without one (a raw AVPlayer can stall on tvOS
            // otherwise), so without this the full-screen trailer was SILENT.
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            backdropPlayer?.isMuted = false
            // A bare AVPlayerLayer doesn't suppress the tvOS screensaver the
            // way AVPlayerViewController does — without this the Aerial saver
            // rolled in over a full-screen trailer.
            UIApplication.shared.isIdleTimerDisabled = true
            withAnimation(.easeInOut(duration: 0.6)) { trailerFullscreen = true }
            // Deferred: set in the same transaction as the button's insertion
            // it can be ignored.
            try? await Task.sleep(for: .milliseconds(120))
            fullscreenTrailerFocus = true
        }
        .task {
            // Dev: -focusLog prints the focused item every 2s (sim key
            // delivery is flaky; this is the only reliable focus truth).
            if ProcessInfo.processInfo.arguments.contains("-focusLog") {
                while !Task.isCancelled {
                    let env = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow
                    let item = env.flatMap { UIFocusSystem.focusSystem(for: $0)?.focusedItem }
                    NSLog("[OrivioFocus] focused=%@ fs=%d captureFocus=%d teaser=%d action=%@",
                          item.map { String(describing: $0).prefix(200) }.map(String.init) ?? "NONE",
                          trailerFullscreen ? 1 : 0,
                          fullscreenTrailerFocus ? 1 : 0,
                          teaserFocused ? 1 : 0,
                          actionFocus.map { String(describing: $0) } ?? "nil")
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
        // Play pressed before the episode list arrived: run it now, against
        // the episode the loaded data actually points at.
        .onChange(of: seriesPlayTarget?.id) { _, _ in
            guard let pending = pendingSeriesPlay, let target = seriesPlayTarget else { return }
            pendingSeriesPlay = nil
            switch pending {
            case .auto: onPlay(viewModel.meta, target)
            case .manual: onPlayManually(viewModel.meta, target)
            case .infuse: onPlayInInfuse(viewModel.meta, target)
            }
        }
        // `.defaultFocus($actionFocus, .play)` opens the page on Play, but it
        // LOSES A RACE on a cold start: the page's data lands a beat after the
        // first frame, the focus engine re-resolves, and the topmost focusable
        // — the synopsis teaser — takes focus instead. A show hides this (its
        // Play title changes to "Play S1:E1" when episodes arrive, which
        // re-settles the row); a movie's title never changes, so the page just
        // sits there with the synopsis lit. Reproduced against a freshly
        // installed app in `FocusTour.testDetailPlayHold`.
        //
        // So: for a short window after the page opens, move focus back to Play
        // whenever it is resting on the teaser. ONE writer, deferred, and it
        // stops the moment the action row holds focus — the rules the rest of
        // this page's focus code follows. It never touches a move to anywhere
        // else, so pressing Down into the cast row still works immediately.
        .task {
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(150))
                if actionFocus != nil || trailerFullscreen { return }
                guard teaserFocused else { continue }
                actionFocus = .play
            }
        }
        // Arm the teaser even if Play somehow never took focus, so the
        // synopsis is always reachable.
        .task {
            try? await Task.sleep(for: .seconds(2))
            teaserArmed = true
        }
        .task { await viewModel.load(addonManager: addonManager, mdbSettings: mdblist.settings, tmdb: tmdbSettings.settings, parentalGuideEnabled: playerSettings.settings.parentalGuideEnabled) }
        .task(id: localSimilarKey) { refreshLocalSimilar() }
        // Auto-play the trailer in the backdrop after the configured idle
        // delay. Re-runs once trailers finish loading. Resolves silently — no
        // loading UI — and only swaps in when the video is actually ready.
        .task(id: autoTrailerKey) {
            await startBackdropTrailerIfEnabled()
        }
        .onDisappear {
            trailerRequested = false
            teardownBackdropTrailer()
        }
        .onChange(of: viewModel.trailersSettled) { _, settled in
            guard settled, trailerRequested else { return }
            trailerRequested = false
            openTrailer()
        }
        // The player just handed its picture to the PiP window and dismissed
        // onto this page: a trailer already rolling underneath must go, for
        // the same reasons the auto-start above declines to begin one.
        .onReceive(NotificationCenter.default.publisher(for: PiPHandoff.didBeginNotification)) { _ in
            teardownBackdropTrailer()
        }
        // Opening the full-screen trailer or navigating to play: stop the
        // muted backdrop so two players don't fight over audio.
        .onChange(of: activeTrailer?.id) { _, newValue in
            guard newValue != nil else { return }
            trailerSeen = true
            backdropPlayer?.pause()
        }
        .fullScreenCover(item: $activeTrailer) { trailer in
            // The alternates come along so a first pick that this connection
            // can't reach falls through to the next one instead of landing on
            // "Trailer unavailable".
            TrailerPlayerView(trailer: trailer,
                              alternates: viewModel.trailers.map(\.youtubeKey))
                .environmentObject(theme)
        }
        .fullScreenCover(isPresented: $showRatingPicker) {
            RatingPickerOverlay(
                title: viewModel.meta.name,
                current: ratings.rating(for: viewModel.meta.id)
            ) { newRating in
                ratings.setRating(newRating, for: viewModel.meta.id, type: viewModel.meta.type)
                showRatingPicker = false
                ToastCenter.shared.show("Note enregistrée", icon: "star.fill")
            } onCancel: { showRatingPicker = false }
            .environmentObject(theme)
        }
    }

    private var backdrop: some View {
        GeometryReader { geo in
            ZStack {
                // Decorative backdrop — kept out of hit testing so it cannot
                // swallow the action row's context-menu hit test (the same bug
                // the home Featured bar caused for Continue Watching).
                if !isNTV || perf.settings.heroBackdrop {
                    let artwork = isNTV ? (viewModel.openingBackground ?? viewModel.meta.background)
                        : (viewModel.meta.background ?? viewModel.meta.poster)
                    RemoteImage(url: artwork, maxPixels: PerformanceProfile.backdropPixelCap,
                                onImage: { image in
                                    guard isNTV, let artwork else { return }
                                    artworkTint.show(artwork)
                                    await artworkTint.learn(image, for: artwork)
                                })
                    .allowsHitTesting(false)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Fond de la fiche")
                    .accessibilityIdentifier("ntv.detail.artwork")
                }
                // MOUNTED ALWAYS, revealed by opacity — never inserted into
                // the tree while the page is on screen. Inserting a
                // UIViewRepresentable makes the focus engine re-resolve (the
                // reason this view is `isUserInteractionEnabled = false` in
                // the first place), and the insertion lands ~3s after the page
                // opens: exactly when a viewer is reaching for hold-Select on
                // Play, whose long-press the re-resolve then cancels — the
                // "hold panel doesn't work any more" report. It used to be
                // hidden by how OFTEN extraction failed or ran long; caching
                // resolved URLs made it punctual and the collision routine.
                BackdropVideoView(player: backdropPlayer)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .allowsHitTesting(false)
                    .opacity(showBackdropTrailer ? 1 : 0)
                NTVTintObserver(store: artworkTint) { tint in
                    HeroGradient(background: tint?.deep ?? theme.stageBlend, fullBleed: true, protectsText: isNTV)
                }
                .opacity(trailerFullscreen ? 0 : 1)
            }
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ntv.detail.viewport")
    }

    /// Changes when the delay setting or the first trailer changes, so the
    /// timed `.task` restarts appropriately.
    private var autoTrailerKey: String {
        "\(playerSettings.settings.autoPlayTrailerSeconds)#\(viewModel.trailers.first?.youtubeKey ?? "")#\(perf.settings.heroBackdrop)"
    }

    private func openTrailer() {
        if let trailer = viewModel.trailers.first {
            activeTrailer = trailer
        } else if viewModel.trailersSettled {
            ToastCenter.shared.show("Aucune bande-annonce trouvée", icon: "play.slash.fill")
        } else {
            trailerRequested = true
        }
    }

    private func startBackdropTrailerIfEnabled() async {
        if isNTV, !perf.settings.heroBackdrop {
            teardownBackdropTrailer()
            return
        }
        let delay = playerSettings.settings.autoPlayTrailerSeconds
        // Reduce Motion keeps the still backdrop. An auto-starting, looping
        // trailer is unrequested motion by definition, and it escalates itself
        // to full screen a few seconds later — a large positional transition
        // the viewer never asked for and the setting's copy never mentions.
        guard !perf.reduceMotion else { return }
        guard delay > 0, !trailerSeen, !viewModel.trailers.isEmpty else { return }
        // EVERY trailer the title has, best first — not just the top one. A
        // geo-restricted first pick (routine when the connection leaves the
        // house through a VPN exit in another country) used to be the end of
        // it; `backdropItem` now falls through to the next candidate.
        let candidates = viewModel.trailers.map(\.youtubeKey)
        // Resolve WHILE the idle delay runs, not after it — extraction (and
        // the remote fallback especially) can take several seconds, and
        // serializing it behind the delay made the trailer feel like forever.
        async let resolved = TrailerResolver.backdropItem(candidates: candidates)
        // Every move starts the wait again, and it only runs while the viewer
        // rests at the top of the page with nothing open over it.
        while !Task.isCancelled {
            let resting = (actionFocus != nil || teaserFocused) && activeTrailer == nil
                && !showRatingPicker && !trailerRequested
            if !resting { lastMoveAt = Date() }
            let left = Double(delay) - Date().timeIntervalSince(lastMoveAt)
            guard left > 0 else { break }
            try? await Task.sleep(for: .seconds(min(left, 0.5)))
        }
        guard !Task.isCancelled, !trailerSeen else { return }
        // The title is playing in the Picture in Picture window (the player
        // dismissed onto this page): a second decoder and a full-screen
        // trailer that grabs and then drops the audio session would stall it.
        guard !PiPHandoff.shared.isActive else { return }
        guard let resolvedTrailer = await resolved else {
            NSLog("[OrivioTrailer] backdrop resolve failed for %@", candidates.joined(separator: ","))
            return
        }
        let item = resolvedTrailer.item
        guard !Task.isCancelled, !trailerSeen else { return }
        trailerSeen = true
        // This task re-runs whenever `autoTrailerKey` changes (the delay setting
        // or the trailer list). Tear the previous player down first, or the old
        // AVPlayer kept decoding/playing with its reference simply dropped —
        // two players fighting, and a leaked decoder. Full teardown also clears
        // its observers, item, audio session and fullscreen state.
        teardownBackdropTrailer()
        let player = AVPlayer(playerItem: item)
        // Silent hero preview (Netflix-style). Muting also means we don't need
        // an active audio session, which on tvOS can otherwise stall a raw
        // AVPlayer's playback entirely.
        player.isMuted = true
        // Play ONCE and give the backdrop art back, rather than restarting
        // forever. `.none` rather than `.pause` so the player holds its last
        // frame at the end instead of resetting — that held frame is what
        // dissolves back into the artwork.
        player.actionAtItemEnd = .none
        // The task can re-run within one visit (autoTrailerKey change) —
        // release the previous observer before installing a new one.
        if let token = backdropEndToken { NotificationCenter.default.removeObserver(token) }
        backdropEndToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item, queue: .main
        ) { _ in
            Task { @MainActor in restoreBackdropArtwork() }
        }
        backdropPlayer = player
        // A URL minted for a network path the box has since left (a VPN going
        // up or down mid-session) answers 403 rather than video, and the item
        // fails instead of ever playing. Forget it, so the next visit to this
        // title extracts again rather than replaying the same dead link for
        // the rest of the cache window.
        backdropItemObserver?.invalidate()
        // Capture the KEY, not the resolved pair — the observation outlives
        // this scope and shouldn't be the reason the item stays alive.
        let resolvedKey = resolvedTrailer.youtubeKey
        backdropItemObserver = item.observe(\.status, options: [.new]) { observed, _ in
            guard observed.status == .failed else { return }
            NSLog("[OrivioTrailer] backdrop %@ failed to load: %@", resolvedKey,
                  String(describing: observed.error))
            TrailerResolver.invalidate(youtubeKey: resolvedKey)
        }
        backdropStatusObserver?.invalidate()
        backdropStatusObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) { player, _ in
            let playing = player.timeControlStatus == .playing
            Task { @MainActor in backdropTrailerPlaying = playing }
        }
        player.play()
        withAnimation(.easeInOut(duration: 0.6)) { showBackdropTrailer = true }
    }

    /// How long the backdrop trailer takes to dissolve back into the still
    /// art. Matches the Home hero's, so the two read as one behaviour.
    private static let backdropFadeSeconds: TimeInterval = 0.7

    /// The backdrop trailer finished. Dissolve it back into the still artwork,
    /// and only then take the player down.
    ///
    /// The order matters: `teardownBackdropTrailer` clears the layer's player,
    /// which empties it to black at once — doing that first and animating
    /// afterwards would fade out a black rectangle over the artwork instead of
    /// the trailer's last frame.
    ///
    /// A trailer that ends while the viewer has escalated it to FULL SCREEN is
    /// put back on the page first, through the same `exitTrailerFullscreen`
    /// that a Menu press uses — so the audio session, the idle timer, the
    /// cooldown and the focus hand-back to Play all happen exactly as they
    /// already do, rather than being re-implemented here. The dissolve follows
    /// once the page is back.
    @MainActor
    private func restoreBackdropArtwork() {
        guard backdropPlayer != nil else { return }
        guard showBackdropTrailer else { teardownBackdropTrailer(); return }
        let wasFullscreen = trailerFullscreen
        if wasFullscreen { exitTrailerFullscreen() }
        backdropFadeTask?.cancel()
        backdropFadeTask = Task { @MainActor in
            if wasFullscreen {
                // Let the page settle back before dissolving, so the two
                // animations read as one move rather than fighting.
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, backdropPlayer != nil else { return }
            }
            withAnimation(.easeInOut(duration: Self.backdropFadeSeconds)) {
                showBackdropTrailer = false
            }
            try? await Task.sleep(for: .seconds(Self.backdropFadeSeconds))
            guard !Task.isCancelled else { return }
            teardownBackdropTrailer()
        }
    }

    /// Restore the detail page from full-screen trailer mode and put focus
    /// back on Play.
    private func exitTrailerFullscreen() {
        fullscreenCooldown = true
        fullscreenExitedAt = Date()
        UIApplication.shared.isIdleTimerDisabled = false
        backdropPlayer?.isMuted = true
        // Give interrupted audio (another app's music) its shouldResume back —
        // full-screen mode activated the session to un-mute. Never while a
        // PiP session owns the session: deactivating it stops that audio.
        if !PiPHandoff.shared.isActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        withAnimation(.easeInOut(duration: 0.35)) { trailerFullscreen = false }
        // AFTER the capture button leaves the tree and the focus engine's own
        // re-resolve has settled — set too early it gets overridden by the
        // geometrically nearest item (the synopsis). One request is not always
        // honored either (the engine can re-resolve onto the synopsis a beat
        // later), so keep asking for a few ticks until Play actually holds it.
        Task { @MainActor in
            for _ in 0..<4 {
                try? await Task.sleep(for: .milliseconds(150))
                guard !trailerFullscreen else { return }
                if actionFocus == .play && !teaserFocused { return }
                if actionFocus == .play {
                    // Stale binding (focus moved on without SwiftUI noticing):
                    // clear it on one tick so the next set is a real request.
                    actionFocus = nil
                    try? await Task.sleep(for: .milliseconds(30))
                }
                actionFocus = .play
            }
        }
    }

    private func teardownBackdropTrailer() {
        // A fade still in flight is answered by whatever called this — the page
        // leaving, a new trailer arming, PiP taking over — so drop it rather
        // than letting it tear down a preview that has already been replaced.
        backdropFadeTask?.cancel()
        backdropFadeTask = nil
        if trailerFullscreen {
            UIApplication.shared.isIdleTimerDisabled = false
            if !PiPHandoff.shared.isActive {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        trailerFullscreen = false
        backdropStatusObserver?.invalidate()
        backdropStatusObserver = nil
        backdropItemObserver?.invalidate()
        backdropItemObserver = nil
        backdropTrailerPlaying = false
        // Clear the item too, not just pause — otherwise the muted backdrop
        // player stays the system "Now Playing" item and the tvOS transport
        // overlay can pop up over Home when Play/Pause is pressed.
        backdropPlayer?.pause()
        backdropPlayer?.replaceCurrentItem(with: nil)
        backdropPlayer = nil
        if let token = backdropEndToken {
            NotificationCenter.default.removeObserver(token)
            backdropEndToken = nil
        }
        showBackdropTrailer = false
    }

    @ViewBuilder
    private var header: some View {
        if isNTV {
            headerInformation
                .padding(.horizontal, NTVViewport.horizontalInset)
                .padding(.top, viewModel.meta.isSeries ? 84 : 140)
                .padding(.bottom, 24)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("ntv.seanime.detail.header")
        } else {
            headerInformation.padding(.leading, OrivioSpacing.huge)
        }
    }

    /// Audit D6: a logo on two lines set off from each other, or far too
    /// wide, gives way to the title in text. Judged off the main thread once
    /// per logo URL.
    @MainActor
    private func judgeLogo(_ image: UIImage, url: String) async {
        let verdict = await Task.detached(priority: .userInitiated) {
            NTVLogoShape.verdict(for: image, key: url)
        }.value
        if verdict == .useText { textInsteadOfLogo = url }
        judgedLogo = url
    }

    private var headerInformation: some View {
        VStack(alignment: .leading, spacing: isNTV ? 28 : OrivioSpacing.lg) {
            // Push the logo down so it sits lower on the backdrop (APK layout).
            if !isNTV { Spacer().frame(height: 260) }

            VStack(alignment: .leading, spacing: OrivioSpacing.lg) {
                // One stable baseline for a wide film logo, a tall series logo or text.
                Group {
                    if let logo = isNTV ? viewModel.openingLogo : viewModel.meta.logo,
                       !(isNTV && (textInsteadOfLogo == logo || NTVLogoShape.cached(logo) == .useText)) {
                        RemoteImage(url: logo, contentMode: .fit, alignment: .bottomLeading, maxDimension: 520,
                                    onImage: { image in if isNTV { await judgeLogo(image, url: logo) } })
                            .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
                            .frame(width: isNTV ? 480 : 520)
                            .opacity(!isNTV || judgedLogo == logo || NTVLogoShape.cached(logo) == .keep ? 1 : 0)
                    } else {
                        Text(viewModel.meta.name)
                            .font(isNTV ? .system(size: seanimeTitleSize, weight: .semibold)
                                  : FusionType.heroTitle(theme.font))
                            .foregroundStyle(theme.palette.textPrimary)
                            .lineLimit(2)
                            .frame(maxWidth: isNTV ? 840 : 900, alignment: .leading)
                            .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                    }
                }
                .frame(height: isNTV ? seanimeTitleSize * 2.4 : 180, alignment: .bottomLeading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(viewModel.meta.name)
                .accessibilityIdentifier("ntv.detail.title")

                if isNTV {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 16) {
                            if !primaryMetaSegments.isEmpty {
                                NTVTintObserver(store: artworkTint) { tint in
                                    Text(primaryMetaSegments.joined(separator: " · "))
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(tint?.glow ?? NTVDesign.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                            if let rating = viewModel.meta.imdbRating, !rating.isEmpty { ImdbBadge(rating: rating) }
                        }
                        .frame(height: metadataLineHeight, alignment: .leading)
                        // Each minute, so « Fin à » stays true on a page left open.
                        TimelineView(.everyMinute) { context in
                            Text(secondaryMetaSegments(now: context.date).joined(separator: " · "))
                                .font(.callout)
                                .lineLimit(1)
                                .frame(height: metadataLineHeight, alignment: .leading)
                        }
                    }
                    .foregroundStyle(NTVDesign.textSecondary)
                    .shadow(color: .black.opacity(0.6), radius: 6, y: 2)
                    .frame(maxWidth: 1040, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("ntv.detail.metadata")
                } else {
                    MetaLine(segments: primaryMetaSegments, imdbRating: viewModel.meta.imdbRating)
                    let secondary = secondaryMetaSegments(now: Date())
                    if !secondary.isEmpty { MetaLine(segments: secondary) }
                }
            }

            if isNTV || viewModel.meta.description != nil {
                // Clickable teaser → full-description overlay (the Android
                // app's scrollable hero-description feature).
                DescriptionTeaser(
                    text: viewModel.meta.description ?? "",
                    title: viewModel.meta.name,
                    onFocusChanged: { focused in
                        teaserFocused = focused
                        // NOT clearing fullscreenCooldown here: focus falls
                        // back onto the teaser as part of exiting full-screen.
                        interactionCount += 1
                        lastMoveAt = Date()
                    }
                )
                .frame(height: isNTV ? synopsisHeight : nil, alignment: .topLeading)
                .frame(maxWidth: isNTV ? 940 : nil, alignment: .leading)
                .accessibilityIdentifier("ntv.detail.synopsis")
                .disabled(!teaserArmed)
            }

            actionRow

            if !isNTV { detailFacts }
        }
    }

    private var hasDetailFacts: Bool {
        viewModel.director != nil || viewModel.contentRating != nil || !viewModel.parentalGuide.isEmpty
            || viewModel.mdbRatings?.entries(settings: mdblist.settings).isEmpty == false
    }

    private var detailFacts: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let director = viewModel.director {
                Text("Réalisation : \(director)")
                    .font(FusionType.metadata(theme.font))
                    .foregroundStyle(theme.palette.textTertiary)
            }

            // Fact chips grouped on one tight block under the actions.
            if let contentRating = viewModel.contentRating {
                ContentRatingBadge(rating: contentRating)
            }

            if let mdbRatings = viewModel.mdbRatings {
                let entries = mdbRatings.entries(settings: mdblist.settings)
                if !entries.isEmpty {
                    MDBListRatingsRow(entries: entries)
                }
            }

            if !viewModel.parentalGuide.isEmpty {
                ParentalGuideRow(entries: viewModel.parentalGuide)
            }
        }
    }

    /// Play/Resume (+ Start Over) + circular add / watched / rate / trailer.
    /// Its own focus section so Down/Up move cleanly to/from the rows below
    /// instead of the focus engine skipping a row.
    private var actionRow: some View {
            HStack(spacing: OrivioSpacing.md) {
                if viewModel.meta.isSeries {
                    // The Play button is present from the FIRST frame, even
                    // before the episode list has loaded and `seriesPlayTarget`
                    // can say which episode it starts. It used to be wrapped in
                    // `if let target = seriesPlayTarget`, so a series page
                    // opened with no Play button at all: focus settled on the
                    // synopsis or a circle icon, then Play appeared a moment
                    // later and the entry redirect yanked focus across the row
                    // — the visible jump. Pressing it early is not lost either:
                    // `pendingSeriesPlay` fires it as soon as the target lands.
                    let target = seriesPlayTarget
                    PlayActionButton(title: target.map(seriesPlayTitle) ?? (isNTV ? "Regarder" : "Lecture")) {
                        if let target {
                            onPlay(viewModel.meta, target)
                        } else {
                            pendingSeriesPlay = .auto
                        }
                    }
                    .focused($actionFocus, equals: .play)
                    .accessibilityIdentifier("ntv.detail.play")
                    // Auto Link Selector on: hold Play to pick a source
                    // manually instead of auto-playing the best match.
                    .playManuallyMenu(
                        enabled: autoLinkOn,
                        key: target?.id ?? "pending",
                        action: {
                            if let target { onPlayManually(viewModel.meta, target) }
                            else { pendingSeriesPlay = .manual }
                        },
                        infuse: {
                            if let target { onPlayInInfuse(viewModel.meta, target) }
                            else { pendingSeriesPlay = .infuse }
                        }
                    )
                    // Start Over sits right next to Resume: replay the
                    // in-progress episode from 0:00.
                    if let target, episodeInProgress(target) {
                        CircleIconButton(systemName: "gobackward", active: false) {
                            onPlayFromBeginning(viewModel.meta, target)
                        }
                        .focused($actionFocus, equals: .startOver)
                        .accessibilityLabel("Reprendre du début")
                    }
                } else {
                    PlayActionButton(title: playButtonTitle) {
                        onPlay(viewModel.meta, nil)
                    }
                    .focused($actionFocus, equals: .play)
                    .accessibilityIdentifier("ntv.detail.play")
                    .playManuallyMenu(
                        enabled: autoLinkOn,
                        key: viewModel.meta.id,
                        action: { onPlayManually(viewModel.meta, nil) },
                        infuse: { onPlayInInfuse(viewModel.meta, nil) }
                    )
                    // Movie with saved progress → offer a fresh start.
                    if movieInProgress {
                        CircleIconButton(systemName: "gobackward", active: false) {
                            onPlayFromBeginning(viewModel.meta, nil)
                        }
                        .focused($actionFocus, equals: .startOver)
                        .accessibilityLabel("Reprendre du début")
                    }
                }
                if isNTV {
                    Button {
                        if viewModel.meta.isSeries {
                            if let target = seriesPlayTarget { onPlayManually(viewModel.meta, target) }
                            else { pendingSeriesPlay = .manual }
                        } else {
                            onPlayManually(viewModel.meta, nil)
                        }
                    } label: {
                        Label("Sources", systemImage: "list.bullet")
                    }
                    .buttonStyle(NTVActionButtonStyle(capsule: true))
                    .focused($actionFocus, equals: .sources)
                    .accessibilityIdentifier("ntv.detail.sources")
                }
                // The secondary icons are one focus section, so a vertical
                // move into the row resolves against the section as a unit
                // instead of picking whichever circle's centre happens to be
                // nearest. tvOS chooses a Down/Up target by horizontal CENTRE
                // distance, and from the synopsis (centre ~564) or an episode
                // card (centre ~344) a bare circle always beat Play at x=64 —
                // so focus visibly landed on an icon before the row's redirect
                // pulled it back. That flash is the "jump".
                HStack(spacing: OrivioSpacing.md) {
                CircleIconButton(
                    systemName: library.contains(viewModel.meta) ? "checkmark" : "plus",
                    active: library.contains(viewModel.meta)
                ) {
                    let wasSaved = library.contains(viewModel.meta)
                    library.toggle(viewModel.meta)
                    ToastCenter.shared.show(wasSaved ? "Retiré de la bibliothèque" : "Ajouté à la bibliothèque",
                                            icon: wasSaved ? "bookmark.slash" : "checkmark")
                }
                .focused($actionFocus, equals: .library)
                .accessibilityLabel(library.contains(viewModel.meta) ? "Retirer de ma liste" : "Ajouter à ma liste")
                if !viewModel.meta.isSeries {
                    // Eye = seen. Filled + accent when watched, outline when not.
                    CircleIconButton(
                        systemName: watched.isWatched(viewModel.meta) ? "eye.fill" : "eye",
                        active: watched.isWatched(viewModel.meta)
                    ) {
                        let wasWatched = watched.isWatched(viewModel.meta)
                        watched.toggleMovie(viewModel.meta)
                        ToastCenter.shared.show(wasWatched ? "Marqué comme non vu" : "Marqué comme vu",
                                                icon: "eye.fill")
                    }
                    .focused($actionFocus, equals: .watched)
                    .accessibilityLabel(watched.isWatched(viewModel.meta) ? "Marquer comme non vu" : "Marquer comme vu")
                }
                // Rate (Trakt) — star fills when you've rated; opens a 1–10 picker.
                CircleIconButton(
                    systemName: ratings.rating(for: viewModel.meta.id) != nil ? "star.fill" : "star",
                    active: ratings.rating(for: viewModel.meta.id) != nil
                ) { showRatingPicker = true }
                .focused($actionFocus, equals: .rate)
                .accessibilityLabel("Noter ce titre")
                // There from the first frame. With no trailer in the end it
                // stays until focus leaves it, so focus is never dropped.
                if layout.detailPageTrailerButtonEnabled,
                   !viewModel.trailersSettled || !viewModel.trailers.isEmpty || actionFocus == .trailer {
                    CircleIconButton(systemName: "play.rectangle.fill", active: false, loading: trailerRequested) {
                        openTrailer()
                    }
                    .focused($actionFocus, equals: .trailer)
                    .accessibilityLabel(trailerRequested ? "Chargement de la bande-annonce" : "Voir la bande-annonce")
                }
                if viewModel.meta.isSeries {
                    // Shuffle: a random aired episode from the whole show.
                    // Last in the row so nothing already here moves.
                    CircleIconButton(systemName: "dice", active: false) {
                        let pool = viewModel.allEpisodesInPlayOrder
                            .filter { ($0.season ?? 0) > 0 && $0.hasAired }
                        guard let episode = pool.randomElement() else {
                            ToastCenter.shared.show("Chargement des épisodes en cours", icon: "dice")
                            return
                        }
                        onShuffle(viewModel.meta, episode)
                    }
                    .focused($actionFocus, equals: .shuffle)
                    .accessibilityLabel("Lire un épisode au hasard")
                }
                }
                .focusSection()
                Spacer(minLength: 0)
            }
            .padding(.top, OrivioSpacing.xs)
            // Full-width focus section: the buttons stay left-aligned, but the
            // section spans the row so pressing Up from a right-scrolled cast
            // card still lands here (a narrow left-only section is missed when
            // the card below is scrolled far right).
            .frame(maxWidth: .infinity, alignment: .leading)
            // NO .focusSection() here: a programmatic `actionFocus = .play`
            // from OUTSIDE a focus section is silently ignored on tvOS 26,
            // which broke the teaser's direct Down-to-Play jump. Reachability
            // from below is covered by the entry redirect instead.
            //
            // The circle buttons are ALWAYS focusable. They used to carry
            // `.focusable(actionFocus != nil)` so that entering the row could
            // only land on Play — but that makes the focusable SET depend on
            // focus itself: pressing Down on the synopsis set actionFocus,
            // which re-rendered the row and flipped the circles to focusable
            // mid-move, so the focus engine invalidated and bounced focus back
            // up to the synopsis. Never gate focusability on focus state.
            // The enter-lands-on-Play redirect: focus arriving on any control
            // while the row previously held NOTHING gets moved to Play. Moves
            // WITHIN the row (old != nil) are left alone.
            .onChange(of: actionFocus) { old, new in
                interactionCount += 1
                lastMoveAt = Date()
                if new != .trailer { trailerRequested = false }
                // Deferred one turn: arming flips the teaser from unfocusable
                // to focusable, and doing that INSIDE the focus change that
                // put Play in focus is the "focusable set depends on focus"
                // trap this row's own comment bans — the engine can invalidate
                // the in-flight move and bounce it.
                if new == .play, !teaserArmed {
                    Task { @MainActor in teaserArmed = true }
                }
                // Only a USER move re-arms full-screen. Leaving full-screen
                // restores focus to Play programmatically; treating that as
                // interaction cleared the cooldown, so the page went back to
                // full-screen two seconds later and swallowed every other
                // press — the details page felt dead.
                if Date().timeIntervalSince(fullscreenExitedAt) > 1.0 {
                    fullscreenCooldown = false
                }
                if old == nil, let new, new != .play {
                    // DEFERRED, not immediate: setting @FocusState while the
                    // engine's own move is still in flight made it revert —
                    // Down from the synopsis went circle -> Play -> back to the
                    // synopsis, so the press appeared to do nothing at all.
                    // The icon it lands on never PAINTS in the meantime; see
                    // CircleIconLabel.
                    Task { @MainActor in
                        guard actionFocus != nil, actionFocus != .play else { return }
                        actionFocus = .play
                    }
                }
            }
    }

    private var primaryMetaSegments: [String] {
        var segments: [String] = []
        if let genres = viewModel.meta.genres, !genres.isEmpty {
            segments.append(genres.prefix(3).map { isNTV ? NTVFrench.genre($0) : $0 }.joined(separator: ", "))
        }
        if let contentRating = viewModel.contentRating {
            segments.append(contentRating)
        }
        if let full = DateFormat.releaseDate(viewModel.releaseDate) ?? viewModel.meta.releaseInfo {
            if layout.showFullReleaseDate {
                segments.append(full)
            } else {
                segments.append(Self.firstYear(in: viewModel.releaseDate ?? full) ?? full)
            }
        }
        return segments
    }

    /// First 4-digit year found in a date/string (for the year-only display).
    private static func firstYear(in text: String) -> String? {
        let digits = Array(text)
        for i in 0...(max(0, digits.count - 4)) where i + 4 <= digits.count {
            let slice = String(digits[i..<i + 4])
            if slice.allSatisfy(\.isNumber), let year = Int(slice), (1900...2100).contains(year) {
                return slice
            }
        }
        return nil
    }

    private func secondaryMetaSegments(now: Date) -> [String] {
        var segments: [String] = []
        if let runtime = viewModel.meta.runtimeFormatted { segments.append(runtime) }
        if let end = movieEndLabel(now: now) { segments.append(end) }
        if let country = viewModel.country { segments.append(country) }
        if let language = viewModel.language { segments.append(language) }
        return segments
    }

    /// When the film ends if it starts, or resumes, now. Films only: a
    /// show's runtime is one episode's.
    private func movieEndLabel(now: Date) -> String? {
        guard !viewModel.meta.isSeries, let runtime = viewModel.meta.runtimeSeconds else { return nil }
        let key = ProgressStore.key(metaID: viewModel.meta.id, video: nil)
        let watched = min(max(progressStore.progress(for: key)?.fraction ?? 0, 0), 1)
        return NTVEndTime.label(remaining: runtime * (watched > 0.02 ? 1 - watched : 1), now: now)
    }

    private var movieInProgress: Bool {
        let key = ProgressStore.key(metaID: viewModel.meta.id, video: nil)
        return (progressStore.progress(for: key)?.fraction ?? 0) > 0.02
    }

    private var playButtonTitle: String {
        movieInProgress ? "Reprendre" : (isNTV ? "Regarder" : "Lecture")
    }

    /// Whether this episode has saved progress worth restarting from 0.
    private func episodeInProgress(_ episode: MetaVideo) -> Bool {
        guard let progress = progressStore.progress(for: episode.id) else { return false }
        return progress.fraction > 0.02 && progress.fraction < 0.95
    }

    /// For a series, the episode the Play button should start: an in-progress
    /// episode, else the next-up episode, else the very first — like the APK.
    ///
    /// Kept until something it depends on changes: the action row's focus lives
    /// on this page, so its body runs on every press there, and the answer walks
    /// the whole series, twice per pass.
    private struct PlayTargetInputs: Equatable {
        let contentID: String
        let episodes: [MetaVideo]
        let progress: [String: WatchProgress]
        let watched: [String: WatchedItem]
        let aliases: Int
        let showUnaired: Bool
        let fromFurthest: Bool
        /// An episode can air while the page is open.
        let minute: Int
    }
    @State private var playTarget = NTVMemo<PlayTargetInputs, MetaVideo?>()

    private var seriesPlayTarget: MetaVideo? {
        let all = viewModel.allEpisodesInPlayOrder
        guard !all.isEmpty else { return nil }
        let inputs = PlayTargetInputs(
            contentID: viewModel.meta.id, episodes: all, progress: progressStore.items, watched: watched.items,
            aliases: watched.aliasRevision, showUnaired: layout.showUnairedNextUp,
            fromFurthest: layout.nextUpFromFurthestEpisode, minute: Int(Date().timeIntervalSince1970 / 60))
        return playTarget(inputs) { resolvePlayTarget(all) }
    }

    private func resolvePlayTarget(_ all: [MetaVideo]) -> MetaVideo? {
        // The in-progress episode touched MOST RECENTLY — the one Continue
        // Watching resumes — not the first in play order, and not one the
        // viewer has moved past: when an episode at or after it has been
        // watched since, Play goes on to the next-up episode below, as Home's
        // row does (`supersededContinueRows`). First in play order would offer
        // "Resume S1:E3" to someone who left S1E3 half-watched a month ago and
        // has finished every episode through S2E2 since.
        var latest: (index: Int, progress: WatchProgress)?
        for (index, ep) in all.enumerated() {
            guard let p = progressStore.progress(for: ep.id), p.fraction > 0.02, p.fraction < 0.95 else { continue }
            if let current = latest, (current.progress.updatedAt, current.progress.id) >= (p.updatedAt, p.id) { continue }
            latest = (index, p)
        }
        if let latest {
            let movedPast = all[latest.index...].contains { ep in
                guard let mark = watched.items[WatchedItem.key(contentID: viewModel.meta.id,
                                                               season: ep.season ?? 0,
                                                               episode: ep.episode)] else { return false }
                return mark.watchedAt > latest.progress.updatedAt
            }
            if !movedPast { return all[latest.index] }
        }

        func isWatched(_ ep: MetaVideo) -> Bool {
            watched.isWatched(contentID: viewModel.meta.id, season: ep.season ?? 0, episode: ep.episode)
        }
        // Candidate unwatched episodes, honoring the "skip unaired" preference.
        let unwatched = all.filter { !isWatched($0) && (layout.showUnairedNextUp || $0.hasAired) }

        if layout.nextUpFromFurthestEpisode {
            // Next-up = the episode right after the FURTHEST watched one.
            if let furthestIndex = all.lastIndex(where: isWatched) {
                if let next = all[(furthestIndex + 1)...].first(where: {
                    layout.showUnairedNextUp || $0.hasAired
                }) { return next }
            }
        }
        if let firstUnwatched = unwatched.first { return firstUnwatched }
        return all.first
    }

    /// Anti-spoiler text: the episode keeps its number only while it is neither
    /// watched nor started.
    private func hidesEpisodeText(_ episode: MetaVideo, season: Int) -> Bool {
        NTVSpoilerGuard.isProtected(
            enabled: layout.hideUnwatchedEpisodeText,
            watched: watched.isWatched(contentID: viewModel.meta.id, season: season, episode: episode.episode),
            progress: progressStore.progress(for: episode.id)?.fraction)
    }

    /// Blur an episode still when spoiler-blur is on and the episode is neither
    /// watched nor in progress.
    private func shouldBlurEpisode(_ episode: MetaVideo, season: Int) -> Bool {
        guard layout.blurUnwatchedEpisodes else { return false }
        let isWatched = watched.isWatched(contentID: viewModel.meta.id, season: season, episode: episode.episode)
        let inProgress = (progressStore.progress(for: episode.id)?.fraction ?? 0) > 0.02
        return !isWatched && !inProgress
    }

    private func seriesPlayTitle(_ episode: MetaVideo) -> String {
        let inProgress = progressStore.progress(for: episode.id).map { $0.fraction > 0.02 } ?? false
        let sxe = "S\(episode.season ?? 1):E\(episode.episode ?? 1)"
        let action = isNTV ? (inProgress ? "Reprendre" : "Regarder") : (inProgress ? "Reprendre" : "Lecture")
        return "\(action) \(sxe)"
    }

    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.md) {
            if viewModel.meta.seasons.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: OrivioSpacing.sm) {
                        ForEach(viewModel.meta.seasons, id: \.self) { season in
                            Button {
                                viewModel.selectedSeason = season
                            } label: {
                                SeasonChip(season: season, selected: viewModel.selectedSeason == season)
                            }
                            .buttonStyle(PlainCardButtonStyle())
                        }
                    }
                    .pageInset()
                    .padding(.vertical, OrivioSpacing.sm)
                }
                .scrollClipDisabled()
            }

            if let season = viewModel.selectedSeason {
                HStack(alignment: .firstTextBaseline) {
                    RowHeader(title: season == 0 ? (isNTV ? "Épisodes spéciaux" : "Spéciaux") : "\(isNTV ? "Saison" : "Saison") \(season)")
                    // How many AIRED episodes are still unwatched. The count
                    // deliberately excludes anything that has not aired — a
                    // season listed through to next month's finale is not
                    // "12 left", it is however many you can actually watch.
                    let left = episodesLeft(season: season)
                    if left > 0 {
                        Text(isNTV ? "\(left) épisode\(left > 1 ? "s" : "") à voir" : (left == 1 ? "1 episode left" : "\(left) episodes left"))
                            .font(.system(size: 23, weight: .semibold))
                            .foregroundStyle(theme.palette.textSecondary)
                            .padding(.leading, OrivioSpacing.sm)
                    }
                    Spacer()
                    // Mark/unmark the whole season in one press.
                    Button {
                        let episodes = viewModel.episodes(season: season)
                        for episode in episodes where episode.hasAired && !watched.isWatched(
                            contentID: viewModel.meta.id, season: episode.season ?? season, episode: episode.episode
                        ) {
                            // `hasAired` matters: this marked every episode the
                            // season LISTS, including ones that have not been
                            // broadcast yet. Those phantom rows are pushed to
                            // Trakt and SIMKL as real plays, and they make the
                            // show look permanently caught-up — the new-episode
                            // badge measures against the furthest episode you
                            // have reached, so a season marked through to a
                            // finale that airs next month can never report a
                            // new episode again.
                            watched.mark(meta: viewModel.meta, video: episode)
                        }
                    } label: {
                        SeeAllLabel(text: isNTV ? "Marquer la saison comme vue" : "Marquer la saison comme vue")
                    }
                    .buttonStyle(PlainCardButtonStyle())
                    .pageInset(.trailing)
                }
                ScrollView(.horizontal) {
                    // Leave room for the native focus platter between 400pt episode stills.
                    LazyHStack(alignment: .top, spacing: OrivioSpacing.xxl) {
                        ForEach(viewModel.episodes(season: season)) { episode in
                            let extra = episode.episode.flatMap { viewModel.episodeExtras[season]?[$0] }
                            let hidesText = hidesEpisodeText(episode, season: season)
                            EpisodeCell(
                                imageURL: episode.thumbnail ?? extra?.still
                                    ?? viewModel.meta.background ?? viewModel.meta.poster,
                                title: NTVSpoilerGuard.listedTitle(episode.title, episode: episode.episode, protected: hidesText),
                                airDateText: DateFormat.airDate(extra?.airDate ?? episode.released),
                                subtitle: episodeSubtitle(episode, extra: extra, hidesText: hidesText),
                                progress: progressStore.progress(for: episode.id)?.fraction,
                                isWatched: watched.isWatched(
                                    contentID: viewModel.meta.id,
                                    season: season,
                                    episode: episode.episode
                                ),
                                rating: extra?.rating.map { String(format: "%.1f", $0) },
                                detailLine: episodeCastLine(viewModel.episodeCasts[episode.id]),
                                unreleasedText: episode.airCountdownText,
                                blurImage: shouldBlurEpisode(episode, season: season),
                                onPlay: { onPlay(viewModel.meta, episode) },
                                onToggleWatched: { toggleWatched(episode, season: season) },
                                // Auto-select armed: holding an episode offers
                                // the manual source list, same as hold-Play.
                                onPlayManually: autoLinkOn
                                    ? { onPlayManually(viewModel.meta, episode) }
                                    : nil
                            )
                            .task {
                                // Debounce: a fast scroll across a 24-episode
                                // season materializes every cell, and each used
                                // to fire a TMDB cast request immediately —
                                // each response republishing the whole page.
                                // Waiting a beat lets the `.task` cancellation
                                // of scrolled-past cells win before any fetch.
                                try? await Task.sleep(nanoseconds: 300_000_000)
                                guard !Task.isCancelled else { return }
                                await viewModel.loadCast(for: episode)
                            }
                        }
                    }
                    .pageInset()
                    .padding(.vertical, OrivioSpacing.lg)
                }
                .scrollClipDisabled()
                // The EPISODE ROW is the focus section, not the whole block.
                // With the section around the block, Down from Play entered it
                // and the engine picked the section's nearest item — "Mark
                // Season Watched", parked at the far right — so leaving Play
                // threw focus 1400pt across the screen. Sectioning only the row
                // leaves the header button to the ordinary directional rules,
                // which never pick it for a Down out of Play: it isn't below
                // Play, the episodes are.
                .focusSection()
            } else if viewModel.isLoading {
                OrivioLoadingView(label: isNTV ? "Chargement des épisodes" : "Chargement des épisodes")
                    .frame(height: 260)
            }
        }
        .onChange(of: viewModel.selectedSeason) { _, newSeason in
            if let newSeason { Task { await viewModel.loadSeason(newSeason) } }
        }
    }

    private func isWatched(_ episode: MetaVideo, season: Int) -> Bool {
        watched.isWatched(contentID: viewModel.meta.id,
                          season: episode.season ?? season,
                          episode: episode.episode)
    }

    /// Flip one episode's watched state from the hold menu.
    private func toggleWatched(_ episode: MetaVideo, season: Int) {
        if isWatched(episode, season: season) {
            watched.remove(contentID: viewModel.meta.id,
                           season: episode.season ?? season,
                           episode: episode.episode)
        } else {
            watched.mark(meta: viewModel.meta, video: episode)
        }
    }

    /// Episode caption: the overview. An episode that has not aired yet leads
    /// with when it WILL — the overview is written for the episode, not for
    /// the wait. The air date has its own line under the title
    /// (`EpisodeCell.airDateText`), so it is no longer the fallback here.
    private func episodeSubtitle(_ episode: MetaVideo, extra: TMDBService.EpisodeExtra?, hidesText: Bool = false) -> String? {
        let air = episode.airCountdownText
        if let overview = NTVSpoilerGuard.summary(episode.overview, protected: hidesText) {
            return air.map { "\($0) · \(overview)" } ?? overview
        }
        return air
    }

    /// Aired episodes in this season the viewer has not watched.
    private func episodesLeft(season: Int) -> Int {
        viewModel.episodes(season: season).filter {
            $0.hasAired && !watched.isWatched(contentID: viewModel.meta.id,
                                              season: $0.season ?? season,
                                              episode: $0.episode)
        }.count
    }

    private func episodeCastLine(_ cast: [TMDBService.CastMember]?) -> String? {
        guard let names = cast?.prefix(3).map(\.name), !names.isEmpty else { return nil }
        return "Distribution : \(names.joined(separator: ", "))"
    }

    // MARK: - Cast

    @ViewBuilder
    private var castSection: some View {
        let people = viewModel.displayCast
        let namedCast = viewModel.meta.cast ?? []
        let fallbackNames = (namedCast.isEmpty ? (viewModel.meta.castDetails ?? []).map(\.name) : namedCast)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if layout.detailShowCast, !people.isEmpty {
            VStack(alignment: .leading, spacing: OrivioSpacing.md) {
                // The trailer lives only in the action row above; the cast
                // header is just a title (removed the duplicate trailer tab).
                RowHeader(title: isNTV ? "Création et distribution" : "Créateurs et distribution")

                ScrollView(.horizontal) {
                    LazyHStack(spacing: OrivioSpacing.lg) {
                        ForEach(people) { member in
                            if let id = member.tmdbID {
                                Button {
                                    onSelectPerson(id, member.name)
                                } label: {
                                    CastChip(name: member.name, character: member.character, profileURL: member.profileURL)
                                }
                                .buttonStyle(PlainCardButtonStyle())
                            } else {
                                CastChip(name: member.name, character: member.character, profileURL: member.profileURL)
                                    .focusable()
                                    .accessibilityAddTraits(.isImage)
                            }
                        }
                    }
                    .pageInset()
                    .padding(.vertical, OrivioSpacing.md)
                }
                .scrollClipDisabled()
            }
            .focusSection()
        } else if isNTV, layout.detailShowCast, !fallbackNames.isEmpty {
            VStack(alignment: .leading, spacing: OrivioSpacing.md) {
                RowHeader(title: "Distribution")
                Text(fallbackNames.joined(separator: " · "))
                    .font(.body)
                    .foregroundStyle(NTVDesign.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 1100, alignment: .leading)
                    .padding(.horizontal, NTVViewport.horizontalInset)
                    .accessibilityIdentifier("ntv.detail.cast.names")
            }
        }
    }

    // MARK: - Collection ("belongs to")

    @ViewBuilder
    private var collectionSection: some View {
        if layout.detailShowCollection, let collection = viewModel.collection,
           !viewModel.collectionParts.isEmpty {
            VStack(alignment: .leading, spacing: OrivioSpacing.md) {
                RowHeader(title: collection.name)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: OrivioSpacing.lg) {
                        ForEach(viewModel.collectionParts) { item in
                            Button {
                                onSelectItem(item)
                            } label: {
                                PosterCard(item: item)
                            }
                            .mediaCardButtonStyle()
                            .posterHoldMenu(item) { onSelectItem(item) }
                        }
                    }
                    .pageInset()
                    .padding(.vertical, OrivioSpacing.lg)
                }
                .scrollClipDisabled()
            }
            .focusSection()
        }
    }

    // MARK: - More Like This

    /// TMDB's picks when it has some, else the local genre matches.
    private var similarItems: [MetaItem] {
        viewModel.moreLikeThis.isEmpty ? localSimilar : viewModel.moreLikeThis
    }

    /// Re-runs the local pick once TMDB has settled, and when the title, its
    /// genres or the watched list change.
    private var localSimilarKey: String {
        let genres = (viewModel.meta.genres ?? []).joined(separator: ",")
        return "\(viewModel.meta.id)|\(viewModel.meta.type)|\(genres)|\(viewModel.similarSettled)|\(viewModel.moreLikeThis.isEmpty)|\(watched.items.count)"
    }

    private func refreshLocalSimilar() {
        guard layout.detailShowMoreLikeThis, viewModel.similarSettled, viewModel.moreLikeThis.isEmpty else {
            if !localSimilar.isEmpty { localSimilar = [] }
            return
        }
        let picks = NTVSimilarTitles.pick(for: viewModel.meta, from: NTVSimilarTitles.pool,
                                          excluding: watched.watchedTitleIDs)
        if picks.map(\.id) != localSimilar.map(\.id) { localSimilar = picks }
    }

    @ViewBuilder
    private var moreLikeThisSection: some View {
        let items = similarItems
        if layout.detailShowMoreLikeThis, !items.isEmpty {
            VStack(alignment: .leading, spacing: OrivioSpacing.md) {
                RowHeader(title: isNTV ? "À découvrir aussi" : "Titres similaires")
                    .accessibilityIdentifier("ntv.detail.similar")
                ScrollView(.horizontal) {
                    LazyHStack(spacing: OrivioSpacing.lg) {
                        ForEach(items) { item in
                            Button {
                                onSelectItem(item)
                            } label: {
                                PosterCard(item: item)
                            }
                            .mediaCardButtonStyle()
                            .posterHoldMenu(item) { onSelectItem(item) }
                            .accessibilityIdentifier("ntv.detail.similar.\(item.id)")
                        }
                    }
                    .pageInset()
                    .padding(.vertical, OrivioSpacing.lg)
                }
                .scrollClipDisabled()
            }
            .focusSection()
        }
    }

    // MARK: - Production companies

    @ViewBuilder
    private var companiesSection: some View {
        if layout.detailShowProduction, !viewModel.companies.isEmpty {
            VStack(alignment: .leading, spacing: OrivioSpacing.md) {
                RowHeader(title: "Production")
                ScrollView(.horizontal) {
                    LazyHStack(spacing: OrivioSpacing.lg) {
                        ForEach(viewModel.companies) { company in
                            Button {
                                onSelectCompany(company.id, company.name)
                            } label: {
                                CompanyLogo(company: company)
                            }
                            .buttonStyle(PlainCardButtonStyle())
                        }
                    }
                    .pageInset()
                    .padding(.vertical, OrivioSpacing.md)
                }
                .scrollClipDisabled()
            }
            .focusSection()
        }
    }

    // MARK: - Comments (Trakt)

    @ViewBuilder
    private var commentsSection: some View {
        if layout.detailShowComments, !viewModel.comments.isEmpty {
            VStack(alignment: .leading, spacing: OrivioSpacing.md) {
                RowHeader(title: isNTV ? "Commentaires" : "Commentaires")
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: OrivioSpacing.lg) {
                        ForEach(viewModel.comments) { comment in
                            CommentCard(comment: comment)
                        }
                    }
                    .pageInset()
                    .padding(.vertical, OrivioSpacing.md)
                }
                .scrollClipDisabled()
            }
            .focusSection()
        }
    }
}

/// A button style with NO chrome at all — used by the full-screen trailer's
/// invisible input-capture button.
private struct InertButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// One episode in the season row. The still is the only thing inside the
/// button, so the native platter raises and sheens JUST the artwork; the
/// caption is a sibling below it and stays put, easing down only far enough to
/// hold its gap as the platter grows the still downward. Putting the caption
/// inside the button instead bridged art and text into one lifting slab.
private struct EpisodeCell: View {
    let imageURL: String?
    let title: String
    /// Original air date, "Jan 6, 2025" — its own line under the title.
    var airDateText: String?
    var subtitle: String?
    var progress: Double?
    var isWatched: Bool
    var rating: String?
    var detailLine: String?
    /// "Airs in 3 days" / "Airs tomorrow" for an episode that has not aired yet.
    var unreleasedText: String?
    var blurImage: Bool
    let onPlay: () -> Void
    let onToggleWatched: () -> Void
    /// Present only while an auto-select feature is armed: the hold menu's
    /// "Play Manually" escape hatch to the full source list for THIS episode.
    var onPlayManually: (() -> Void)?

    /// Focus mirrored out of the button: a sibling caption cannot read
    /// `\.isFocused`, which only resolves inside the focusable view.
    @State private var focused = false

    private static let cardWidth: CGFloat = 400

    var body: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.sm) {
            Button(action: onPlay) {
                LandscapeCard(
                    imageURL: imageURL,
                    title: title,
                    subtitle: subtitle,
                    progress: progress,
                    watched: isWatched,
                    rating: rating,
                    width: Self.cardWidth,
                    subtitleBehavior: .readableOnFocus,
                    detailLine: detailLine,
                    remainingText: unreleasedText,
                    blurImage: blurImage,
                    showsCaption: false
                )
                .onFocusChange { focused = $0 }
            }
            // The same focus treatment every other card in the app gets — the
            // native platter, or a scale lift when "Card wiggle & lift" is off.
            // It was PlainCardButtonStyle, which is neither, and LandscapeCard
            // suppresses its own focus ring whenever the GLOBAL parallax/zoom
            // settings are on (assuming a platter is carrying the highlight).
            // With the defaults that left a focused episode with no ring, no
            // platter and no lift — only the caption brightening — so you could
            // not tell which episode you were on.
            .mediaCardButtonStyle()
            // Hold Select on an episode to flip its watched state without
            // opening it — and, when auto-select is armed, to reach the manual
            // source list (a plain press auto-picks a link).
            .modifier(EpisodeHoldMenu(isWatched: isWatched, onToggleWatched: onToggleWatched,
                                      onPlayManually: onPlayManually))

            LandscapeCardCaption(
                title: title,
                dateLine: airDateText,
                subtitle: subtitle,
                detailLine: detailLine,
                width: Self.cardWidth,
                subtitleBehavior: .readableOnFocus,
                isFocused: focused,
                lowered: focused
            )
        }
    }
}

/// The page publishes while this menu is open (credits, ratings, sync), and
/// each rebuild dropped its highlight for a moment: see `StableContextMenu`.
private struct EpisodeHoldMenu: ViewModifier {
    let isWatched: Bool
    let onToggleWatched: () -> Void
    let onPlayManually: (() -> Void)?

    func body(content: Content) -> some View {
        StableContextMenu(content: content, key: "\(isWatched)|\(onPlayManually != nil)") {
            if let onPlayManually {
                Button(action: onPlayManually) {
                    Label("Choisir une source", systemImage: "list.and.film")
                }
            }
            Button(action: onToggleWatched) {
                Label(isWatched ? "Marquer comme non vu" : "Marquer comme vu",
                      systemImage: isWatched ? "eye.slash" : "checkmark.circle")
            }
        }
        .equatable()
    }
}

/// Circular cast headshot with name + character, focusable and clickable
/// through to the actor's filmography.
struct CastChip: View {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @Environment(\.isFocused) private var isFocused

    let name: String
    let character: String?
    let profileURL: String?
    private var isNTV: Bool { theme.palette.id == NTVDesign.palette.id }

    var body: some View {
        VStack(spacing: OrivioSpacing.sm) {
            Group {
                if let profileURL {
                    RemoteImage(url: profileURL, maxDimension: 150)
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .resizable()
                        .foregroundStyle(theme.palette.textTertiary)
                }
            }
                .frame(width: 150, height: 150)
                .background(theme.palette.backgroundCard)
                .clipShape(Circle())
                .overlay(
                    Circle().strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 4)
                )
                // Resting shadow rides the Card Shadows switch: every chip in the
                // cast row paid a radius-8 offscreen blur per scroll frame even
                // unfocused — a whole row of them is real cost on the A8 tier,
                // where the switch defaults off. Focused-only otherwise-shaped
                // identically.
                // nTV: black on near-black cannot be seen at rest, and it cost
                // a blur per portrait on every frame of a scroll. The focused
                // one alone is lifted.
                .ntvFocusSurface(Circle(), isNTV && isFocused && perf.settings.cardShadows,
                                 fill: NTVDesign.raised, shadow: 0.6, radius: 18, y: 6)
                .shadow(color: perf.settings.cardShadows && !isNTV
                            ? .black.opacity(isFocused ? 0.6 : 0.3) : .clear,
                        radius: perf.settings.cardShadows && !isNTV ? (isFocused ? 18 : 8) : 0, y: 6)
                .accessibilityHidden(true)

            Text(name)
                .font(.system(size: 23, weight: .semibold))
                .foregroundStyle(isFocused ? theme.palette.textPrimary : theme.palette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            if let character, !character.isEmpty {
                Text(character)
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textTertiary)
                    .lineLimit(1)
            }
        }
        .frame(width: 200)
        .focusLift(OrivioFocus.card, isFocused)
    }
}

/// A production-company logo tile on a light plate (TMDB logos are usually
/// transparent white/dark art that needs a neutral background to read).
struct CompanyLogo: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let company: TMDBService.Company

    var body: some View {
        RemoteImage(url: company.logoURL, contentMode: .fit, maxDimension: 180)
            .frame(width: 180, height: 90)
            .padding(.horizontal, OrivioSpacing.md)
            .background(Color.white.opacity(isFocused ? 0.95 : 0.8))
            .clipShape(RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous))
            // Around the plate: on the plate itself the light ring of nTV and of
            // the white theme could not be seen.
            .overlay(
                RoundedRectangle(cornerRadius: OrivioRadius.md + 7, style: .continuous)
                    .strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 4)
                    .padding(-9)
            )
            .focusLift(OrivioFocus.card, isFocused)
    }
}

/// A single Trakt comment card. Spoilers stay hidden until focused.
struct CommentCard: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let comment: TraktService.Comment

    var body: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.sm) {
            HStack(spacing: OrivioSpacing.sm) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(theme.palette.textTertiary)
                Text(NTVFrench.message(comment.user))
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(theme.palette.textPrimary)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Image(systemName: "heart.fill").font(.system(size: 14))
                    Text("\(comment.likes)").font(.system(size: 22, weight: .semibold))
                }
                .foregroundStyle(theme.palette.textTertiary)
            }
            if comment.spoiler && !isFocused {
                Text("Contient des révélations : sélectionnez pour lire")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(theme.palette.secondary)
            } else {
                Text(comment.text)
                    .font(.system(size: 23))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(6)
            }
        }
        .padding(OrivioSpacing.lg)
        .frame(width: 460, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                .fill(isFocused ? theme.palette.focusBackground : Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                .strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 3)
        )
        .focusable()
        .focusLift(OrivioFocus.row, isFocused)
    }
}

/// Circular icon button used for the Detail action row (add / watched / trailer),
/// matching the APK's dark round buttons that fill with the accent on focus.
struct CircleIconButton: View {
    let systemName: String
    var active: Bool = false
    var loading: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Focus must be read INSIDE the button's label — read outside the
            // Button, `\.isFocused` never turns true and the highlight never
            // shows (only ancestors' focus reaches the environment).
            CircleIconLabel(systemName: systemName, active: active, loading: loading)
        }
        .buttonStyle(PlainCardButtonStyle())
    }
}

private struct CircleIconLabel: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var rawFocused
    let systemName: String
    let active: Bool
    var loading = false

    /// Real focus, mirrored into state so the debounce below can re-read it.
    @State private var focusedNow = false
    /// Focus as DRAWN — real focus that has survived `paintDelay`.
    @State private var painted = false

    /// A vertical move into the action row lands on one of these icons before
    /// the row's redirect puts focus on Play: tvOS resolves such a move by
    /// horizontal centre distance and an icon's centre always beats Play's at
    /// x=64. The move itself can't be vetoed — SwiftUI reports focus after the
    /// engine has committed it — so the icon simply doesn't draw the highlight
    /// until it has held focus for three frames. A correction takes about one,
    /// so the visit never reaches the screen; a real Left/Right move onto an
    /// icon is 50ms behind, well inside the focus animation that follows.
    /// (Driving this off the row's @FocusState instead does NOT work:
    /// @FocusState updates a beat AFTER the focus system, so the icon has
    /// already painted by the time the row knows anything moved.)
    private static let paintDelay = Duration.milliseconds(50)

    private var isFocused: Bool { painted }
    private var isNTV: Bool { theme.palette.id == NTVDesign.palette.id }

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 30, weight: .semibold))
            .opacity(loading ? 0 : 1)
            .overlay { if loading { ProgressView().tint(theme.palette.onSecondary) } }
            .foregroundStyle(isFocused || (active && !isNTV) ? theme.palette.onSecondary : theme.palette.textPrimary)
            .frame(width: 78, height: 78)
            .background {
                if isFocused || (active && !isNTV) {
                    Circle().fill(active && !isFocused
                                  ? theme.palette.secondary.opacity(0.85)
                                  : theme.palette.secondary)
                        .shadow(color: .black.opacity(isFocused && isNTV ? 0.45 : 0), radius: 16, y: 8)
                }
            }
            // Glass circle at rest, matching the rail.
            .liquidGlassIf(!isFocused && !active && theme.palette.id != NTVDesign.palette.id, in: Circle())
            // nTV redesign: "text first" like the action pills. The icon sits
            // on the artwork at rest, an outline marks an active state, focus
            // is a solid off-white disc with a soft shadow.
            .overlay {
                if !isFocused && active && theme.palette.id == NTVDesign.palette.id {
                    Circle().strokeBorder(NTVDesign.textPrimary.opacity(0.8), lineWidth: 2)
                }
            }
            .overlay(Circle().strokeBorder(isFocused && theme.palette.id != NTVDesign.palette.id
                                           ? Color.white.opacity(0.95) : .clear, lineWidth: 3))
            .focusLift(OrivioFocus.control, isFocused)
            .onAppear {
                focusedNow = rawFocused
                painted = rawFocused
            }
            .onChange(of: rawFocused) { _, focused in
                focusedNow = focused
                guard focused else { painted = false; return }
                Task { @MainActor in
                    try? await Task.sleep(for: Self.paintDelay)
                    if focusedNow { painted = true }
                }
            }
    }
}

/// Primary Play/Resume pill — the SAME chrome as the home hero's button
/// (white pill at rest, accent fill + white ring + accent glow on focus), so
/// the app's main action reads identically everywhere.
///
/// The label carries a MINIMUM WIDTH, and that is load-bearing, not cosmetic:
/// **tvOS silently declines to present a `.contextMenu` on a focused view
/// that is too narrow.** A show's pill reads "Play S1:E1" (214pt) and its
/// hold menu opened; a movie's reads "Play" or "Resume" (152pt) and holding
/// it did nothing at all — no error, no log, the interaction simply never
/// fired. That is the whole of the "hold menu works on shows but not movies"
/// report. Verified both ways in the simulator with
/// `FocusTour.testDetailPlayHold*`: widening the label alone turns the movie
/// case from no-menu to menu, with no other change.
struct PlayActionButton: View {
    @EnvironmentObject private var theme: ThemeManager

    let title: String
    let action: () -> Void

    @ViewBuilder
    var body: some View {
        if theme.palette.id == NTVDesign.palette.id {
            Button(action: action) { label }
                .buttonStyle(NTVActionButtonStyle(prominent: true, capsule: true))
        } else {
            Button(action: action) { label }
                .buttonStyle(DetailPillButtonStyle())
        }
    }

    private var label: some View {
        HStack(spacing: 12) {
            Image(systemName: "play.fill").font(.system(size: 24, weight: .bold))
            Text(title).font(FusionType.button(theme.font))
        }
        // Preserve the width needed by the hold-Play menu in every theme.
        .frame(minWidth: 150)
    }
}

/// The hero pill chrome, shared by the detail page's primary action.
struct DetailPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration)
    }

    private struct Chrome: View {
        @EnvironmentObject private var theme: ThemeManager
        @Environment(\.isFocused) private var isFocused
        let configuration: ButtonStyle.Configuration

        var body: some View {
            configuration.label
                // The palette's own text colour for its fill — White, Lavender
                // and Mint are light fills, and white text vanished into them.
                .foregroundStyle(isFocused ? theme.palette.onSecondary
                                 : (restsOnGlass ? .white : .black))
                .padding(.horizontal, 36)
                .padding(.vertical, 16)
                // White's accent fill is the same white this pill rests on, so
                // focus needs a resting look that differs from it. It used to
                // rest on BARE GLASS with `textPrimary` — white label on a
                // translucent light material, i.e. INVISIBLE, which is the
                // "white theme: play button text is gone" report. A dark
                // translucent pill keeps the white label readable on any
                // backdrop and still leaves the focused white fill distinct.
                .background(Capsule().fill(isFocused ? theme.palette.secondary
                                           : (restsOnGlass ? Color.black.opacity(0.5)
                                                           : Color.white.opacity(0.9))))
                .overlay(
                    Capsule().strokeBorder(isFocused ? Color.white.opacity(0.95) : .clear, lineWidth: 4)
                )
                .shadow(color: isFocused ? theme.palette.secondary.opacity(0.7) : .black.opacity(0.14),
                        radius: isFocused ? 26 : 6, y: isFocused ? 12 : 6)
                .focusLift(OrivioFocus.card, isFocused)
                .cardPressDip(configuration.isPressed)
        }

        /// White's accent fill is the same white this pill rests on, so on White
        /// focus changed nothing and the resting pill looked focused beside the
        /// icon circles. There it rests on glass, the way the circles do.
        private var restsOnGlass: Bool { theme.palette.id == OrivioThemes.white.id }
    }
}

struct SeasonChip: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused

    let season: Int
    let selected: Bool
    private var title: String { season == 0 ? "Spéciaux" : "Saison \(season)" }

    var body: some View {
        if theme.palette.id == NTVDesign.palette.id {
            NTVChip(title: title, selected: selected)
        } else {
            legacyChip
        }
    }

    private var legacyChip: some View {
        Text(title)
            .font(.system(size: 23, weight: .semibold))
            .foregroundStyle(isFocused ? .black
                             : (selected ? theme.palette.onAccentTint : theme.palette.textSecondary))
            .padding(.horizontal, OrivioSpacing.lg)
            .padding(.vertical, OrivioSpacing.sm)
            .background {
                if isFocused {
                    Capsule(style: .continuous).fill(Color.white.opacity(0.92))
                } else if selected {
                    Capsule(style: .continuous).fill(theme.palette.secondary.opacity(0.28))
                }
            }
            .liquidGlassIf(!isFocused && !selected, in: Capsule(style: .continuous))
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(selected && !isFocused ? theme.palette.secondary.opacity(0.8) : .clear,
                                  lineWidth: 2.5)
            )
            .focusLift(OrivioFocus.card, isFocused)
    }
}

/// A compact IMDb parental-guide advisory row: one chip per category, tinted
/// by severity (mild → amber, moderate → orange, severe → red).
private struct ParentalGuideRow: View {
    @EnvironmentObject private var theme: ThemeManager
    let entries: [ParentalGuideEntry]
    private var isNTV: Bool { theme.palette.id == NTVDesign.palette.id }

    var body: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.xs) {
            Text("Guide parental")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(theme.palette.textSecondary)
            HStack(spacing: OrivioSpacing.sm) {
                ForEach(entries.sorted { $0.severity.rank > $1.severity.rank }) { entry in
                    HStack(spacing: 6) {
                        Text(isNTV ? NTVFrench.label(entry.label) : entry.label)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(theme.palette.textPrimary)
                        Text(isNTV ? NTVFrench.label(entry.severity.display) : entry.severity.display)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(tint(entry.severity))
                    }
                    .padding(.horizontal, OrivioSpacing.md)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(tint(entry.severity).opacity(0.16))
                    )
                }
            }
        }
        .padding(.top, 2)
    }

    private func tint(_ s: ParentalSeverity) -> Color {
        switch s {
        case .mild: return OrivioPrimitives.warning
        case .moderate: return OrivioPrimitives.amber500
        case .severe: return OrivioPrimitives.error
        }
    }
}

// MARK: - Full description overlay

/// The truncated synopsis on the hero, clickable: opens a full-screen
/// overlay with the complete text (the Android app's scrollable
/// hero-description). Brightens on focus so it reads as selectable.
private struct DescriptionTeaser: View {
    @EnvironmentObject private var theme: ThemeManager
    let text: String
    let title: String
    var onFocusChanged: (Bool) -> Void = { _ in }
    @State private var showFull = false

    var body: some View {
        Button { showFull = true } label: {
            TeaserLabel(text: text, onFocusChanged: onFocusChanged)
        }
        .buttonStyle(PlainCardButtonStyle())
        // No .onMoveCommand redirect here. It set `actionFocus = .play` while
        // the engine's own Down was still in flight, and the engine won: focus
        // went to a circle icon anyway, then the action row's entry redirect
        // moved it to Play, then the whole update reverted to the teaser — so
        // pressing Down on the synopsis LOOKED like it did nothing. The row's
        // redirect (deferred by one turn) is the single owner of that move now.
        .fullScreenCover(isPresented: $showFull) {
            DescriptionOverlay(title: title, text: text) { showFull = false }
                .environmentObject(theme)
        }
    }
}

private struct TeaserLabel: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let text: String
    var onFocusChanged: (Bool) -> Void = { _ in }

    var body: some View {
        Text(text)
            .font(theme.palette.id == NTVDesign.palette.id ? .body : .system(size: 25))
            .foregroundStyle(isFocused || theme.palette.id == NTVDesign.palette.id ? theme.palette.textPrimary : theme.palette.textSecondary)
            .lineLimit(theme.palette.id == NTVDesign.palette.id ? 3 : 4)
            .frame(maxWidth: 1000, alignment: .leading)
            .shadow(color: .black.opacity(theme.palette.id == NTVDesign.palette.id ? 0.6 : 0), radius: 6, y: 2)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            // Soft glass highlight on focus — reads as selectable without
            // the old solid accent slab shouting over the art.
            .liquidGlassIf(isFocused, in: RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                    .strokeBorder(isFocused ? Color.white.opacity(0.35) : .clear, lineWidth: 2)
            )
            .padding(.horizontal, -14)   // keep the resting text aligned as before
            .onChange(of: isFocused) { _, focused in onFocusChanged(focused) }
    }
}

/// Full synopsis, arrow-scrollable. A full-screen invisible button holds
/// focus (the player's remote-catcher pattern): up/down scroll by a step,
/// Select or Back closes.
private struct DescriptionOverlay: View {
    @EnvironmentObject private var theme: ThemeManager
    let title: String
    let text: String
    let onClose: () -> Void

    @State private var offset: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var viewportHeight: CGFloat = 0

    private var maxOffset: CGFloat { max(contentHeight - viewportHeight, 0) }

    var body: some View {
        ZStack {
            ATVBackground()

            VStack(alignment: .leading, spacing: OrivioSpacing.xl) {
                Text(title)
                    .font(.system(size: 46, weight: .bold))
                    .foregroundStyle(theme.palette.textPrimary)

                GeometryReader { viewport in
                    Text(text)
                        .font(.system(size: 28))
                        .foregroundStyle(theme.palette.textSecondary)
                        .lineSpacing(8)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            GeometryReader { geo in
                                Color.clear.onAppear { contentHeight = geo.size.height }
                            }
                        )
                        .offset(y: -offset)
                        .onAppear { viewportHeight = viewport.size.height }
                }
                .clipped()

                Text(maxOffset > 0 ? "Glissez pour défiler, Retour pour fermer"
                                   : "Retour pour fermer")
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textTertiary)
            }
            .padding(.horizontal, 220)
            .padding(.vertical, 90)

            // Invisible focus holder: Select closes, moves scroll.
            Button(action: onClose) { Color.clear }
                .buttonStyle(PlainCardButtonStyle())
        }
        .onMoveCommand { direction in
            let step: CGFloat = 340
            withAnimation(.easeOut(duration: 0.25)) {
                switch direction {
                case .down: offset = min(offset + step, maxOffset)
                case .up: offset = max(offset - step, 0)
                default: break
                }
            }
        }
        .onExitCommand { onClose() }
        .onPlayPauseCommand { onClose() }
    }
}

/// A 1–10 Trakt-style rating picker: a row of ten number buttons plus Clear.
/// tvOS-focusable, dismisses on selection.
/// The 1–10 picker. Shared by the title page, the end of a film and the
/// diary.
struct RatingPickerOverlay: View {
    @EnvironmentObject private var theme: ThemeManager
    let title: String
    let current: Int?
    let onRate: (Int?) -> Void
    let onCancel: () -> Void
    @FocusState private var focus: Int?

    var body: some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()
                .onTapGesture { onCancel() }
            VStack(spacing: OrivioSpacing.xl) {
                Text("Noter")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(theme.palette.textPrimary)
                Text(title)
                    .font(.system(size: 24))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)

                HStack(spacing: OrivioSpacing.md) {
                    ForEach(1...10, id: \.self) { n in
                        Button { onRate(n) } label: {
                            Text("\(n)")
                                .font(.system(size: 30, weight: .heavy))
                                .foregroundStyle(current == n ? theme.palette.onSecondary : theme.palette.textPrimary)
                                .frame(width: 74, height: 90)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(current == n ? theme.palette.secondary : theme.palette.backgroundElevated)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(focus == n ? theme.palette.secondary : .clear, lineWidth: 4)
                                )
                                .focusLift(OrivioFocus.control, focus == n)
                        }
                        .buttonStyle(.plain)
                        .focused($focus, equals: n)
                    }
                }
                .animation(.easeOut(duration: 0.12), value: focus)

                if current != nil {
                    Button { onRate(nil) } label: {
                        Text("Effacer la note")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(OrivioPrimitives.error)
                            .padding(.horizontal, 28).padding(.vertical, 12)
                            .background(Capsule().fill(theme.palette.backgroundElevated))
                            .overlay(Capsule().strokeBorder(focus == 0 ? OrivioPrimitives.error : .clear, lineWidth: 4))
                    }
                    .buttonStyle(.plain)
                    .focused($focus, equals: 0)
                }

                Text("Retour pour annuler")
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textTertiary)
            }
            .padding(OrivioSpacing.huge)
            .background(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(theme.palette.background)
            )
        }
        .onExitCommand { onCancel() }
        .onAppear { focus = current ?? 8 }
    }
}
