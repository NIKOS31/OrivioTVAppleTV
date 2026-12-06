import SwiftUI

enum NTVSearchOutcome: Equatable {
    case idle, searching, complete, empty, noCatalogs, unavailable
    case partial(failed: Int)

    var notice: String? {
        if case let .partial(failed) = self {
            return "Résultats partiels : \(failed) catalogue\(failed > 1 ? "s" : "") n’\(failed > 1 ? "ont" : "a") pas répondu correctement."
        }
        return nil
    }
    var emptyTitle: String {
        switch self {
        case .noCatalogs: return "Aucun catalogue de recherche"
        case .unavailable: return "Recherche indisponible"
        case .partial: return "Recherche incomplète"
        default: return "Aucun résultat"
        }
    }
    var emptyMessage: String {
        switch self {
        case .noCatalogs: return "Ajoutez ou activez dans Addons un addon qui propose la recherche."
        case .unavailable: return "Vos addons n’ont pas répondu. Vérifiez la connexion, puis réessayez."
        case .partial: return "Rien dans les catalogues qui ont répondu. D’autres n’ont pas répondu : réessayez pour compléter la recherche."
        default: return "Aucun titre ne correspond dans vos addons."
        }
    }
    var canRetry: Bool {
        if case .partial = self { return true }
        return self == .unavailable
    }
}

@MainActor
final class SearchViewModel: ObservableObject {
    @Published var query = ""
    @Published var results: [MetaItem] = []
    @Published var isSearching = false
    @Published private(set) var outcome: NTVSearchOutcome = .idle
    /// Shown while the query is empty — the tab opens onto something browseable
    /// (Apple TV style) instead of a bare "start typing" void. Loaded once.
    @Published var trending: [MetaItem] = []

    private var searchTask: Task<Void, Never>?
    private var loadedTrending = false
    private var completedQuery: String?
    private var sourceConfiguration: String?
    private var searchRevision = UUID()
    private struct Batch { let items: [MetaItem]; let succeeded: Bool }
    /// The query `results` answers. Searching it again keeps them on screen:
    /// emptying the rows lost the selection on the way back from a title, every
    /// time one add-on was down.
    private var shownQuery: String?
    private var keepsShownResults = false
    private var arrivals = NTVOrderedArrivals<Batch>()
    private var ready: [Batch] = []
    private var lastPublication: ContinuousClock.Instant?
    private let requestLimit: Int
    private let debounce: Duration
    /// How long the ranking of the providers comes before speed.
    private let patience: Duration
    let includesAnime: Bool
    private let catalogLoader: @Sendable (InstalledAddon, ManifestCatalog, String) async throws -> [MetaItem]

    init(includesAnime: Bool = false, requestLimit: Int = AddonSweepLimits.catalogs,
         debounce: Duration = .milliseconds(350), patience: Duration = .seconds(3),
         catalogLoader: @escaping @Sendable (InstalledAddon, ManifestCatalog, String) async throws -> [MetaItem] = {
             try await StremioAPI.catalog(addon: $0, catalog: $1, search: $2)
         }) {
        self.requestLimit = max(1, requestLimit)
        self.includesAnime = includesAnime
        self.debounce = debounce
        self.patience = patience
        self.catalogLoader = catalogLoader
    }

    func suspendSearch() {
        searchRevision = UUID()
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        if outcome == .searching { outcome = .idle }
    }

    func resetForProfile() {
        suspendSearch()
        query = ""; results = []; trending = []
        loadedTrending = false; completedQuery = nil; shownQuery = nil
        outcome = .idle
    }

    func updateSourceConfiguration(_ fingerprint: String) {
        guard sourceConfiguration != fingerprint else { return }
        sourceConfiguration = fingerprint
        suspendSearch()
        completedQuery = nil; shownQuery = nil; loadedTrending = false; results = []; trending = []
        outcome = .idle
    }

    func resumeSearchIfNeeded(addonManager: AddonManager) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2, completedQuery != trimmed {
            search(addonManager: addonManager)
        }
    }

    func search(addonManager: AddonManager) {
        search(targets: Self.searchTargets(addonManager))
    }

    /// The same path accepts explicit targets for offline model tests.
    func search(targets: [(InstalledAddon, ManifestCatalog)]) {
        searchTask?.cancel()
        let revision = UUID()
        searchRevision = revision
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            results = []
            isSearching = false
            completedQuery = nil; shownQuery = nil
            outcome = .idle
            return
        }
        isSearching = true
        outcome = .searching
        keepsShownResults = shownQuery == trimmed && !results.isEmpty
        if !keepsShownResults { results = [] }
        shownQuery = trimmed
        arrivals = NTVOrderedArrivals(); ready = []; lastPublication = nil
        let work = targets.filter { includesAnime || !NTVAnimeDomain.contains($0.1) }
            .map { ($0.0, $0.1, Self.limit(for: $0.0)) }
        guard !work.isEmpty else {
            results = []; isSearching = false; outcome = .noCatalogs; completedQuery = nil
            return
        }
        let loader = catalogLoader, limit = requestLimit, delay = debounce, patience = self.patience
        searchTask = Task {
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            let late = Task { [weak self] in
                do { try await Task.sleep(for: patience) } catch { return }
                self?.stopWaiting(revision)
            }
            defer { late.cancel() }

            // Collect by target INDEX, not by completion. `for await` on a task
            // group yields in the order tasks finish, so the merged list was
            // ordered by whichever add-on answered fastest — a race. A slow
            // Cinemeta behind a fast torrent aggregator put junk on top, and
            // the same search could come back in a different order twice in a
            // row. Now the order is the one `searchTargets` decided, and the
            // fast providers show without waiting for a slow one.
            let batches = await boundedConcurrentMap(work, limit: limit, onResult: { [weak self] index, batch in
                await self?.receive(batch, at: index, revision: revision)
            }) { target in
                do {
                    let items = try await loader(target.0, target.1, trimmed)
                    return Batch(items: Array(items.prefix(target.2)), succeeded: true)
                } catch { return Batch(items: [], succeeded: false) }
            }
            guard !Task.isCancelled, searchRevision == revision else { return }

            if keepsShownResults {
                let fresh = merged(batches, after: [])
                let ids = Set(fresh.map(\.id))
                let next = fresh + results.filter { !ids.contains($0.id) }
                if next != results { results = next }
            } else {
                ready += arrivals.stopWaiting()
                publishReady(force: true)
            }
            isSearching = false
            let failures = batches.filter { !$0.succeeded }.count
            if failures == batches.count { outcome = .unavailable }
            else if failures > 0 { outcome = .partial(failed: failures) }
            else { outcome = results.isEmpty ? .empty : .complete }
            // A failed or partial query must be retryable on return to Search.
            completedQuery = failures == 0 ? trimmed : nil
        }
    }

    private func receive(_ batch: Batch, at index: Int, revision: UUID) {
        guard searchRevision == revision, !keepsShownResults else { return }
        ready += arrivals.receive(batch, at: index)
        publishReady(force: false)
    }

    private func stopWaiting(_ revision: UUID) {
        guard searchRevision == revision, !keepsShownResults else { return }
        ready += arrivals.stopWaiting()
        publishReady(force: true)
    }

    /// Each publication redraws the rows: several fast answers share one.
    private func publishReady(force: Bool) {
        guard !ready.isEmpty else { return }
        let now = ContinuousClock.now
        if !force, let lastPublication, now - lastPublication < .milliseconds(250) { return }
        let added = merged(ready, after: results)
        ready = []
        guard !added.isEmpty else { return }
        lastPublication = now
        results += added
    }

    private func merged(_ batches: [Batch], after shown: [MetaItem]) -> [MetaItem] {
        var seen = Set(shown.map(\.id))
        var merged: [MetaItem] = []
        for batch in batches {
            // Keyed on `id` alone: the grids' `ForEach` identify rows by
            // `MetaItem.id`, so "tt123" as `series` from one addon and
            // as `tv` from another must not both survive.
            for item in batch.items where !seen.contains(item.id) {
                guard includesAnime || !NTVAnimeLibrary.shared.contains(item) else { continue }
                seen.insert(item.id)
                merged.append(item)
            }
        }
        return merged
    }

    /// Most results one catalog may contribute to a search.
    private static let perCatalogLimit = 40
    /// A much tighter cap for stream-only source add-ons. Ranking them last
    /// stops them leading the results but not from filling the tail: four
    /// searchable catalogs at the normal cap is still 160 per-release rows
    /// behind the real titles. They keep a foothold rather than a flood.
    private static let sourceAddonLimit = 8

    private static func limit(for addon: InstalledAddon) -> Int {
        searchRank(addon) == 2 ? sourceAddonLimit : perCatalogLimit
    }

    /// Every searchable catalog, metadata add-ons first.
    ///
    /// Search is for finding TITLES. An add-on that provides `meta` describes
    /// titles; one that only provides `stream` is a source aggregator whose
    /// catalog lists individual releases. When such an add-on sat above
    /// Cinemeta in the list, search filled up with single torrents for random
    /// episodes and users had to reorder their add-ons by hand to get it back.
    /// Ordering by capability rather than by install position is that
    /// workaround, done automatically.
    ///
    /// Source add-ons are still searched, just last — excluding them outright
    /// would silently drop results from a legitimately configured add-on.
    static func searchTargets(_ addonManager: AddonManager) -> [(InstalledAddon, ManifestCatalog)] {
        addonManager.catalogAddons
            .enumerated()
            // `sorted` is not documented as stable, so the install index is an
            // explicit tiebreaker — without it, add-ons of equal rank could
            // reshuffle between searches.
            .sorted { a, b in
                let (ra, rb) = (Self.searchRank(a.element), Self.searchRank(b.element))
                return ra == rb ? a.offset < b.offset : ra < rb
            }
            .flatMap { entry in
                (entry.element.manifest.catalogs ?? [])
                    .filter { $0.supportsSearch }
                    .map { (entry.element, $0) }
            }
    }

    /// Lower sorts first: metadata providers, then anything else, then
    /// stream-only source add-ons.
    private static func searchRank(_ addon: InstalledAddon) -> Int {
        if addon.manifest.providesMeta { return 0 }
        if addon.manifest.providesStreams { return 2 }
        return 1
    }

    /// First extra-free catalog's top titles, fetched once per session.
    func loadTrendingIfNeeded(addonManager: AddonManager) async {
        guard !loadedTrending else { return }
        loadedTrending = true
        let revision = searchRevision
        // Same ordering problem as search: "the first add-on with an
        // extra-free catalog" made a torrent aggregator's release listing the
        // Trending shelf whenever one happened to be installed above Cinemeta.
        let ranked = addonManager.catalogAddons
            .enumerated()
            .sorted { a, b in
                let (ra, rb) = (Self.searchRank(a.element), Self.searchRank(b.element))
                return ra == rb ? a.offset < b.offset : ra < rb
            }
            .map(\.element)
        for addon in ranked {
            guard searchRevision == revision else { return }
            guard !Task.isCancelled else { loadedTrending = false; return }
            guard let catalog = (addon.manifest.catalogs ?? []).first(where: { !$0.requiresExtra && NTVAnimeDomain.contains($0) == includesAnime })
            else { continue }
            if let items = try? await StremioAPI.catalog(addon: addon, catalog: catalog),
               !items.isEmpty {
                guard searchRevision == revision else { return }
                guard !Task.isCancelled else { loadedTrending = false; return }
                trending = Array(items.deduplicatedByID().filter { includesAnime || !NTVAnimeLibrary.shared.contains($0) }.prefix(18))
                return
            }
        }
    }
}

/// One titled row of search results (Films, Séries or Animés).
struct SearchResultRow: Identifiable {
    let title: String
    let items: [MetaItem]
    var id: String { title }
}

struct SearchView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var posterLayout: HomeCatalogSettingsStore
    @EnvironmentObject private var addonManager: AddonManager
    @ObservedObject private var iptv = LiveTVSettingsStore.shared
    // Owned by RootView so the query + results PERSIST across tab switches.
    // A local @StateObject would be rebuilt (and cleared) every time the Search
    // tab is re-entered.
    @ObservedObject var viewModel: SearchViewModel

    let onSelect: (MetaItem) -> Void
    var onOpenDiscover: () -> Void = {}
    var animeContext = false
    @FocusState private var searchFieldFocused: Bool

    private struct RelevantInputs: Equatable { let items: [MetaItem]; let query: String }
    @State private var relevantMemo = NTVMemo<RelevantInputs, [MetaItem]>()

    private var usesNTVLayout: Bool { theme.palette.id == NTVDesign.palette.id }
    private var contentInset: CGFloat { usesNTVLayout ? NTVViewport.horizontalInset : OrivioSpacing.huge }

    private func posterWidth(in availableWidth: CGFloat?) -> CGFloat {
        guard let availableWidth, usesNTVLayout else { return posterLayout.posterSize.posterWidth }
        return NTVViewport.posterWidth(available: max(1, availableWidth - 2 * contentInset),
                                       preferred: posterLayout.posterSize.posterWidth)
    }

    var body: some View {
        let _ = NTVRenderProbe.evaluated(.search)
        Group {
            if usesNTVLayout {
                GeometryReader { geometry in searchContent(availableWidth: geometry.size.width) }
                    .ignoresSafeArea(edges: .horizontal)
            } else { searchContent(availableWidth: nil) }
        }
        .task(id: iptv.routingFingerprint) {
            viewModel.updateSourceConfiguration(iptv.routingFingerprint)
            if viewModel.query.trimmingCharacters(in: .whitespaces).count >= 2 {
                viewModel.resumeSearchIfNeeded(addonManager: addonManager)
            } else {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-ntvSearchLayoutFixture") {
                    viewModel.trending = (0..<18).map { MetaItem(id: "fixture.search.\($0)", type: "movie", name: "Film \($0 + 1)", releaseInfo: "2026") }
                    return
                }
                #endif
                await viewModel.loadTrendingIfNeeded(addonManager: addonManager)
            }
        }
        .onDisappear { viewModel.suspendSearch() }
        .onChange(of: viewModel.query) { _, _ in viewModel.search(addonManager: addonManager) }
    }

    private func searchContent(availableWidth: CGFloat?) -> some View {
        let profile = ProfileScopedDefaults.activeProfileID
        let presentation = NTVRenderProbe.measure(.searchPartition) {
            // Through the add-on's own search inside Animés: titles differ there.
            let results = animeContext ? viewModel.results : relevantMemo(RelevantInputs(
                items: viewModel.results, query: viewModel.query)) {
                Self.relevant(viewModel.results, query: viewModel.query) {
                    NTVAnimeLibrary.shared.contains($0, profile: profile)
                }
            }
            let trending = viewModel.trending.filter { animeContext || !NTVAnimeLibrary.shared.contains($0, profile: profile) }
            // Main search: anime get their own row instead of being dropped.
            let anime = animeContext ? [] : results.filter { NTVAnimeLibrary.shared.contains($0, profile: profile) }
            let animeIDs = Set(anime.map(\.id))
            let rest = results.filter { !animeIDs.contains($0.id) }
            return (results: results, trending: trending, movies: rest.filter { !$0.isSeries },
                    shows: rest.filter(\.isSeries), anime: anime)
        }
        let results = presentation.results, trending = presentation.trending
        let movieResults = presentation.movies, showResults = presentation.shows, animeResults = presentation.anime
        return ZStack {
            ATVBackground()
            VStack(alignment: .leading, spacing: OrivioSpacing.lg) {
                if animeContext {
                    Text("Animés · Mes sources").font(.system(size: 38, weight: .semibold))
                        .padding(.horizontal, contentInset)
                        .accessibilityIdentifier("ntv.anime.sources.heading")
                }
                // Above the grid in z as well as in layout: the scroller below
                // is deliberately unclipped (see `scrollClipDisabled`), so a
                // row riding up used to draw straight over the field.
                searchBar
                    .zIndex(1)
                if viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    NTVRecentSearchRow(onFocusSearch: { searchFieldFocused = true }) { query in
                        searchFieldFocused = true
                        NTVRecentSearches.current.record(query)
                        viewModel.query = query
                    }
                    .padding(.horizontal, contentInset)
                }
                ScrollView(.vertical) {
                    if viewModel.isSearching && results.isEmpty {
                        OrivioLoadingView(label: "Recherche").frame(height: 480)
                    } else if !results.isEmpty {
                        // Results split by type: Movies on top, Shows below.
                        VStack(alignment: .leading, spacing: OrivioSpacing.xl) {
                            if let notice = viewModel.outcome.notice {
                                HStack(spacing: 24) {
                                    Text(notice).font(.system(size: 26)).foregroundStyle(NTVDesign.textSecondary)
                                    Spacer(minLength: 0)
                                    Button("Réessayer") { viewModel.search(addonManager: addonManager) }
                                        .buttonStyle(NTVActionButtonStyle())
                                        .accessibilityIdentifier("ntv.search.retry")
                                }.padding(.horizontal, contentInset).focusSection()
                            }
                            // Build 59: one horizontal row per type, both on the
                            // first screen. The old stacked grids put up to 40
                            // films (seven rows) above the first series, so a
                            // series search looked like it returned films only.
                            // The type holding the closest title leads.
                            ForEach(Self.orderedRows([
                                SearchResultRow(title: animeContext ? "Films et résultats de mes addons" : "Films", items: movieResults),
                                SearchResultRow(title: animeContext ? "Séries et épisodes" : "Séries", items: showResults),
                                SearchResultRow(title: "Animés", items: animeResults)
                            ], query: viewModel.query)) { row in
                                resultRow(title: row.title, items: row.items, availableWidth: availableWidth)
                            }
                        }
                        .padding(.top, OrivioSpacing.sm)
                        .padding(.bottom, OrivioSpacing.huge)
                    } else if viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 {
                        VStack(spacing: 24) {
                            OrivioEmptyState(
                                icon: viewModel.outcome.canRetry ? "wifi.exclamationmark" : "magnifyingglass",
                                title: viewModel.outcome.emptyTitle,
                                message: viewModel.outcome.emptyMessage
                            )
                            if viewModel.outcome.canRetry {
                                Button("Réessayer") { viewModel.search(addonManager: addonManager) }
                                    .buttonStyle(NTVActionButtonStyle())
                                    .accessibilityIdentifier("ntv.search.retry")
                            }
                        }.frame(minHeight: 420).padding(.horizontal, contentInset)
                    } else if !trending.isEmpty {
                        // Idle: something to browse instead of an empty void.
                        resultSection(title: animeContext ? "Animés de mes sources" : "Tendances", items: trending, availableWidth: availableWidth)
                            .padding(.top, OrivioSpacing.sm)
                            .padding(.bottom, OrivioSpacing.huge)
                    } else {
                        OrivioEmptyState(
                            icon: "magnifyingglass",
                            title: "Commencer une recherche",
                            message: "Saisissez au moins deux caractères"
                        )
                        .frame(height: 480)
                    }
                }
                // Unclipped so a focused poster's platter and lift are not
                // sheared off at the left and right ends of the grid.
                .scrollClipDisabled()
                // …but that let rows travel straight up the page and over the
                // search field. This mask puts the ceiling back WITHOUT
                // restoring the side clipping: black (keep) everywhere the
                // scroller draws, extended far past its left, right and bottom
                // edges, and faded out across the top so a row scrolling away
                // dissolves just under the field instead of being cut. The
                // headroom above the fade is the focus lift of the first row,
                // which has to stay whole.
                .mask(alignment: .top) {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 34)
                        Color.black
                    }
                    .padding(.top, -18)
                    .padding(.horizontal, -600)
                    .padding(.bottom, -600)
                }
            }
            .padding(.top, OrivioSpacing.xl)
        }
    }

    private var searchBar: some View {
        HStack(spacing: OrivioSpacing.md) {
            SearchField(text: $viewModel.query,
                        focused: $searchFieldFocused,
                        placeholder: animeContext ? "Rechercher un animé dans mes addons" : "Rechercher un film ou une série",
                        onCommit: { NTVRecentSearches.current.record(viewModel.query) })
            if !animeContext {
                Button(action: onOpenDiscover) { SearchBarIcon(systemName: "square.grid.2x2") }
                    .buttonStyle(PlainCardButtonStyle())
            }
        }
        .padding(.horizontal, contentInset)
        .focusSection()
    }

    /// Non-empty result rows. Animés always leads when it has results (they
    /// passed the same relevance floor as the rest); then the row holding the
    /// closest title, then the given order (Films, Séries). Ranking Animés by
    /// title too let "FOOL NIGHT" come third on a tie (3 Dec 2026), then second
    /// behind films that only share its words (5 Dec): the anime add-on names
    /// it its own way, so its title can score lower than an unrelated film.
    static func orderedRows(_ rows: [SearchResultRow], query: String) -> [SearchResultRow] {
        let scored = rows.enumerated()
            .filter { !$0.element.items.isEmpty }
            .map { entry -> (anime: Bool, rank: Int, row: SearchResultRow, score: Int) in
                (entry.element.title == "Animés", entry.offset, entry.element,
                 matchScore(entry.element.items, query: query))
            }
        return scored
            .sorted {
                if $0.anime != $1.anime { return $0.anime }
                return $0.score == $1.score ? $0.rank < $1.rank : $0.score > $1.score
            }
            .map { $0.row }
    }

    /// How closely the best title in `items` matches the query.
    static func matchScore(_ items: [MetaItem], query: String) -> Int {
        let words = Self.words(query)
        var best = 0
        for item in items where best < 5 { best = max(best, matchScore(item.name, words: words)) }
        return best
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// 5 the title itself, 4 begins with it, 3 has the words side by side,
    /// 2 has every word with at most one word between them, 1 shares nothing
    /// (a translated title the add-on found by another name), 0 shares only
    /// some of the words, has them far apart ("3 Lads, an American Fool and One
    /// Night" for "fool night", owner's TV, 6 Dec 2026) or has a word one letter
    /// off ("food", "foot" for "fool"): the noise of fuzzy catalogues. The last
    /// word may be unfinished.
    private static func matchScore(_ name: String, words: [String]) -> Int {
        guard let last = words.last else { return 0 }
        let title = Self.words(name)
        if title == words { return 5 }
        let head = Array(words.dropLast())
        func phrase(at start: Int) -> Bool {
            Array(title[start..<start + head.count]) == head && title[start + head.count].hasPrefix(last)
        }
        if title.count >= words.count {
            if phrase(at: 0) { return 4 }
            if (1..<(title.count - words.count + 1)).contains(where: phrase) { return 3 }
        }
        let places = head.map { title.firstIndex(of: $0) } + [title.firstIndex { $0.hasPrefix(last) }]
        let found = places.compactMap { $0 }
        if found.count == words.count, let first = found.min(), let end = found.max() {
            return end - first <= 2 * (words.count - 1) ? 2 : 0
        }
        let lookAlike = words.enumerated().contains { index, word in
            word.count >= 3 && title.contains { candidate in
                // The unfinished last word is compared with as much of the title word.
                oneLetterOff(index == words.count - 1 ? String(candidate.prefix(word.count)) : candidate, word)
            }
        }
        return found.isEmpty && !lookAlike ? 1 : 0
    }

    /// One substitution, insertion or deletion apart (never equal).
    private static func oneLetterOff(_ a: String, _ b: String) -> Bool {
        let a = Array(a), b = Array(b)
        guard a != b, abs(a.count - b.count) <= 1 else { return false }
        var i = 0
        while i < min(a.count, b.count), a[i] == b[i] { i += 1 }
        if a.count == b.count { return a[(i + 1)...] == b[(i + 1)...] }
        return a.count < b.count ? a[i...] == b[(i + 1)...] : a[(i + 1)...] == b[i...]
    }

    /// Closest titles first. Once a title carries the searched name, the ones
    /// that only look like it are left out: "FOOL NIGHT" brought rows of films
    /// with "night" in them above the anime itself (owner's TV, 1 Dec 2026).
    /// Partial and look-alike titles go even when the anime is listed under
    /// another name: "foot" and "food" films came with it (owner's TV, 5 Dec).
    /// A title sharing no word is a translation only when it is an anime or is
    /// written in another script; "Killer Party", "Pluribus" and "Black Mirror"
    /// came with FOOL NIGHT (owner's TV, 5 Dec). So did "3 Lads, an American
    /// Fool and One Night", which has both words apart (6 Dec). If that leaves nothing, the
    /// catalogue may know a name we do not: its unmatched titles stay.
    static func relevant(_ items: [MetaItem], query: String,
                         isAnime: (MetaItem) -> Bool = { _ in false }) -> [MetaItem] {
        let words = Self.words(query)
        guard !words.isEmpty else { return items }
        let scored = items.enumerated().map { (index: $0.offset, item: $0.element, score: matchScore($0.element.name, words: words)) }
        let best = scored.map(\.score).max() ?? 0
        let floor = best >= 4 ? 3 : best >= 1 ? 1 : 0
        // Words apart go as soon as one title has them side by side.
        let kept = scored.filter { $0.score >= floor && ($0.score != 2 || best < 3) }
        let translated = kept.filter { entry in
            entry.score != 1 || !entry.item.name.contains { $0.isASCII && $0.isLetter } || isAnime(entry.item)
        }
        return (translated.isEmpty ? kept : translated)
            .sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
            .map(\.item)
    }

    /// One titled horizontal row of results, its own focus section so Up/Down
    /// move between the Films and Séries rows.
    private func resultRow(title: String, items: [MetaItem], availableWidth: CGFloat?) -> some View {
        let width = posterWidth(in: availableWidth)
        return VStack(alignment: .leading, spacing: OrivioSpacing.md) {
            RowHeader(title: title)   // pads itself to the content inset
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: usesNTVLayout ? NTVViewport.posterGap : OrivioSpacing.lg) {
                    ForEach(items) { item in
                        GridPosterCell(
                            item: item,
                            captionWidth: width,
                            onSelect: { item in
                                NTVRecentSearches.current.record(viewModel.query)
                                onSelect(item)
                            }
                        )
                        .accessibilityIdentifier("ntv.search.poster.\(item.type).\(item.id)")
                    }
                }
                .padding(.horizontal, contentInset)
                .padding(.vertical, OrivioSpacing.lg)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }

    /// One titled grid section ("Movies" / "Shows" / "Trending"), its own focus
    /// section so up/down moves cleanly between the groups.
    private func resultSection(title: String, items: [MetaItem], availableWidth: CGFloat?) -> some View {
        let width = posterWidth(in: availableWidth)
        let columns = [GridItem(.adaptive(minimum: width, maximum: width),
                                spacing: usesNTVLayout ? NTVViewport.posterGap : OrivioSpacing.lg, alignment: .top)]
        return VStack(alignment: .leading, spacing: OrivioSpacing.md) {
            RowHeader(title: title)
                .padding(.leading, -contentInset)   // RowHeader pads itself
            LazyVGrid(columns: columns, alignment: .leading, spacing: OrivioSpacing.xl) {
                ForEach(items) { item in
                    GridPosterCell(
                        item: item,
                        captionWidth: width,
                        onSelect: { item in
                            NTVRecentSearches.current.record(viewModel.query)
                            onSelect(item)
                        }
                    )
                    .accessibilityIdentifier("ntv.search.poster.\(item.type).\(item.id)")
                }
            }
        }
        .padding(.horizontal, contentInset)
        .focusSection()
    }
}


/// Round glass icon button in the Search top bar (opens Discover).
private struct SearchBarIcon: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(isFocused ? theme.palette.onSecondary : theme.palette.textPrimary)
            .frame(width: 74, height: 74)
            .background {
                if isFocused { Circle().fill(theme.palette.secondary) }
            }
            .liquidGlassIf(!isFocused, in: Circle())
            .overlay(Circle().strokeBorder(isFocused ? Color.white.opacity(0.95) : .clear, lineWidth: 3))
            .focusLift(OrivioFocus.card, isFocused)
            .animation(PerformanceSettingsStore.shared.buttonMotion(FusionMotion.focusEntry),
                       value: isFocused)
    }
}

/// The pill search field on glass. A plain `TextField` in a frosted resting
/// capsule; on focus tvOS draws its own light editing surface, and we DON'T add
/// a competing ring — otherwise the system fill sits inset inside our ring with
/// a dark gap between them (the "weird bar" the user saw). Letting the system
/// focus be the sole highlight means the highlight and the field are one shape.
private struct SearchField: View {
    @EnvironmentObject private var theme: ThemeManager
    @Binding var text: String
    @FocusState.Binding var focused: Bool
    var placeholder = "Rechercher un film ou une série"
    var onCommit: () -> Void = {}
    @State private var editing = false

    @ViewBuilder
    var body: some View {
        if theme.palette.id == NTVDesign.palette.id {
            Button { editing = true } label: {
                HStack(spacing: 16) {
                    Image(systemName: "magnifyingglass")
                    Text(text.isEmpty ? placeholder : text)
                        .foregroundStyle(text.isEmpty ? NTVDesign.textSecondary : NTVDesign.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Label("Rechercher", systemImage: "magnifyingglass")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(NTVDesign.background)
                        .padding(.horizontal, 18)
                        .frame(height: 52)
                        .background(NTVDesign.textPrimary, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityHidden(true)
                }
                .font(.system(size: 29, weight: .medium))
                .padding(.leading, 24)
                .padding(.trailing, 6)
                .frame(height: 68)
                .background { NTVGlassSurface(shape: Capsule(), clear: true) }
                .overlay { Capsule().strokeBorder(.white.opacity(focused ? 0.8 : 0.18), lineWidth: focused ? 2 : 1) }
            }
            .buttonStyle(PlainCardButtonStyle())
            .focused($focused)
            .accessibilityLabel(placeholder)
            .accessibilityValue(text)
            .accessibilityHint("Ouvrir la saisie et la dictée.")
            .accessibilityIdentifier("ntv.search.field")
            .fullScreenCover(isPresented: $editing, onDismiss: { focused = true }) {
                NTVSearchEntry(text: $text, placeholder: placeholder,
                               done: { onCommit(); editing = false }, cancel: { editing = false })
            }
        } else {
            legacyField
        }
    }

    private var legacyField: some View {
        HStack(spacing: OrivioSpacing.sm) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(theme.palette.textTertiary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .font(.system(size: 26))
                .foregroundStyle(theme.palette.textPrimary)
                .tint(theme.palette.secondary)
                .submitLabel(.search)
                .onSubmit(onCommit)
        }
        .padding(.horizontal, OrivioSpacing.xl)
        .frame(height: 74)
        .frame(maxWidth: .infinity)
        .background(Color.clear.liquidGlass(in: Capsule()))
        // No auto-focus: merely moving focus over the Search tab must not pop
        // the keyboard. Focus the field only when the user actually selects it.
    }
}

/// Keep the system keyboard, dictation and phone text entry. The browsing
/// surface remains glass; the native editor appears only after selection.
private struct NTVSearchEntry: View {
    @Binding var text: String
    var placeholder = "Film ou série"
    let done: () -> Void
    let cancel: () -> Void
    @FocusState private var editing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            Text("Rechercher").font(.system(size: 38, weight: .semibold))
            TextField(placeholder, text: $text)
                .font(.system(size: 29))
                .foregroundStyle(editing ? .black : .white)
                .focused($editing)
                .submitLabel(.search)
                .onSubmit(done)
                .accessibilityIdentifier("ntv.search.editor")
            Button("Terminé", action: done)
                .buttonStyle(NTVActionButtonStyle())
                .accessibilityIdentifier("ntv.search.done")
        }
        .padding(60)
        .frame(maxWidth: 1120, maxHeight: .infinity, alignment: .center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NTVDesign.background.ignoresSafeArea())
        .onAppear { editing = true }
        .onExitCommand(perform: cancel)
    }
}
