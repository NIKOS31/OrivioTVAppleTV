import SwiftUI
import AVFoundation
import UIKit


struct HomeRow: Identifiable {
    let id: String
    let title: String
    let items: [MetaItem]
    /// Source catalog, so the row can navigate to a paginated "See All".
    var addon: InstalledAddon?
    var catalog: ManifestCatalog?

    /// This row's key in `HomeCatalogSettingsStore` terms, so a setting that
    /// NAMES a catalog can be matched back to the row it produced.
    ///
    /// The row ID distinguishes installations using a digest of the manifest URL,
    /// while the settings keys use `manifest.id`. Two different strings for
    /// the same addon — matching one against the other would never hit.
    var catalogKey: String? {
        guard let addon, let catalog else { return nil }
        return HomeCatalogSettingsStore.catalogKey(
            addonID: addon.manifest.id, type: catalog.type, catalogID: catalog.id)
    }
}

private extension Sequence where Element == WatchedItem {
    func deduplicatedByContentID() -> [WatchedItem] {
        var seen = Set<String>()
        return filter { seen.insert($0.contentID).inserted }
    }
}

/// A home screen row: either a catalog of posters or a collection of folders.
enum HomeEntry: Identifiable {
    case catalog(HomeRow)
    case collection(OrivioCollection)

    var id: String {
        switch self {
        case .catalog(let row): return row.id
        case .collection(let collection): return "collection|\(collection.id)"
        }
    }
}

enum NTVHomeSources {
    static func fingerprint(for addon: InstalledAddon) -> [String] {
        let catalogs = addon.manifest.catalogs ?? []
        var fields = [addon.id, addon.manifest.id, addon.manifest.name, String(catalogs.count)]
        for catalog in catalogs {
            fields += [catalog.type, catalog.id, catalog.name.map { "name=\($0)" } ?? "", String(catalog.requiresExtra)]
        }
        return fields
    }

    /// Configured manifests can append a dot-separated suffix to the provider ID.
    static func recommendations(from addons: [InstalledAddon]) -> [InstalledAddon] {
        addons.filter {
            $0.enabled && $0.manifest.providesCatalogs && AddonManifest.isRecommendationProviderID($0.manifest.id)
        }
    }
}

/// Persists the last-rendered Home catalog rows (their items) to disk, keyed by
/// catalog key, so the screen paints instantly on a cold start and then
/// refreshes in the background (stale-while-revalidate).
enum HomeCatalogCache {
    private static let writes = DispatchQueue(label: "ntv.home.catalog-cache", qos: .utility)
    private static let fileURL: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("orivio-home-catalogs.json")
    }()

    static func load(from url: URL? = nil) -> [String: [MetaItem]] {
        guard let data = try? Data(contentsOf: url ?? fileURL),
              let decoded = try? JSONDecoder().decode([String: [MetaItem]].self, from: data) else { return [:] }
        return decoded
    }

    static func save(_ rows: [String: [MetaItem]], to url: URL? = nil) {
        // Encode + write OFF the main thread. This is called from the @MainActor
        // Home load right after a refresh; encoding ~15 rows × 30 MetaItems and
        // writing the file synchronously there is a visible hitch on the A8 the
        // moment Home finishes loading. It's fire-and-forget persistence, so a
        // utility-queue hop costs the UI nothing.
        let destination = url ?? fileURL
        writes.async {
            guard let data = try? JSONEncoder().encode(rows) else { return }
            try? data.write(to: destination, options: .atomic)
        }
    }

    static func waitForPendingWrites() async {
        await withCheckedContinuation { continuation in
            writes.async { continuation.resume() }
        }
    }
}

@MainActor
final class HomeViewModel: ObservableObject {
    private var recommendationIdentity: String?
    @Published var entries: [HomeEntry] = [] {
        didSet { rebuildItemIndex() }
    }
    @Published var isLoading = false
    /// Current phase label for the first-run stepped loading backdrop
    /// (nil when not doing a cold, cache-less load).
    @Published var loadingStep: String?
    @Published var loadError: String?
    /// The default billboard title (first catalog item with art), computed on
    /// load. The LIVE hero — which changes as focus moves — lives in a separate
    /// `HeroFocus` object so its frequent animated updates only re-render the
    /// billboard, NOT the poster rows. That full re-render was cancelling the
    /// first long-press on a card right after moving to it.
    /// Published, so the hero can paint the MOMENT the disk cache decodes it.
    /// As a plain var the view only read it after `loadIfNeeded` returned — i.e.
    /// after every add-on had answered or timed out — so on a warm launch the
    /// whole first screen, an 880pt hero, sat blank while the rows underneath it
    /// were already drawn from cache and the answer was sitting right here.
    @Published var initialHero: MetaItem?

    /// Bumped when the hero SOURCE changes (Settings → Layout → Hero source).
    /// `initialHero` is otherwise seeded once and never reassigned, so a source
    /// change left the old catalog's first title on the rolling billboard until
    /// rotation happened to walk the new spotlight. The view observes this to
    /// force one reseed.
    @Published private(set) var heroSourceRevision = 0

    /// Settings → Layout → Hero source, captured at the start of each `load`.
    ///
    /// Stored rather than read live because every derivation below runs inside
    /// `load` or straight off `entries`, and the key is in the load fingerprint
    /// — so changing the setting reloads Home, which re-reads it here. That
    /// keeps `initialHero`, the spotlight and the Featured bar deciding from
    /// one value instead of three reads that could disagree mid-load.
    private var heroCatalogKey: String = ""

    /// The row the hero draws from: the chosen catalog, or the first row when
    /// nothing is chosen.
    ///
    /// Falls back for a chosen key that isn't on screen, which is a real case
    /// and not a corner one — the row can be switched off in the list right
    /// below this setting, or ranked past `maxHomeRows`, or come from an addon
    /// that has since been removed. A hero that silently went blank in any of
    /// those would look like a bug in the hero rather than a stale preference.
    private var heroCatalogRow: HomeRow? {
        Self.heroCatalogRow(entries, heroKey: heroCatalogKey)
    }

    static func heroCatalogRow(_ entries: [HomeEntry], heroKey: String) -> HomeRow? {
        let catalogs = entries.compactMap { entry -> HomeRow? in
            if case .catalog(let row) = entry {
                let profile = ProfileScopedDefaults.activeProfileID
                let items = row.items.filter { !NTVAnimeLibrary.shared.contains($0, profile: profile) }
                guard !items.isEmpty else { return nil }
                return HomeRow(id: row.id, title: row.title, items: items, addon: row.addon, catalog: row.catalog)
            }
            return nil
        }
        if !heroKey.isEmpty, let chosen = catalogs.first(where: { $0.catalogKey == heroKey }) {
            return chosen
        }
        return catalogs.first
    }

    private var loadedFingerprint: [String] = []
    /// Bumped by every `load`. Loads overlap constantly on launch —
    /// `.task` fires one, then the account sync lands and collections,
    /// order keys and add-ons each trip their own `.onChange` — and each
    /// run holds its OWN `orderedKeys`, captured before its awaits. With
    /// no generation check the run that finishes last wins, which is
    /// routinely the OLDEST one: it republishes a row list assembled
    /// before the collections existed, so the collection rows vanish and
    /// stay gone (the fingerprint already says "loaded"). That is the
    /// intermittent "my categories didn't show up" — a race, which is
    /// why a relaunch usually 'fixes' it.
    private var loadGeneration = 0

    // MARK: - Shared home assembly
    //
    // Every themed home derives the same things from `entries`: the catalog
    // rows, the Continue Watching list with its artwork fallback, the shared
    // collections strip. Each theme used to carry its own copy — `catalogRows`
    // in five files, `metaFor` in six, `progressWithCatalogArt` in four — so a
    // fix (or a performance bug) in one never reached the others. They live
    // here once now; a theme supplies only the look.

    /// Catalog rows, in Home order.
    var catalogRows: [HomeRow] {
        entries.compactMap { if case .catalog(let row) = $0 { return row } else { return nil } }
    }

    /// Every catalog item by id, rebuilt only when `entries` changes. The
    /// per-theme copies re-derived this inside a loop over Continue Watching
    /// items — 45 rows x 30 items scanned per card, on every body pass.
    private(set) var itemIndex: [String: MetaItem] = [:]

    /// Every catalog item, de-duplicated, in HOME ORDER. Order matters — the
    /// Max and Hulu spotlights take the first few with backdrop art, so this
    /// cannot be served from `itemIndex.values`, which is unordered.
    private(set) var orderedItems: [MetaItem] = []

    private func rebuildItemIndex() {
        var index: [String: MetaItem] = [:]
        var ordered: [MetaItem] = []
        var posters: [String: [String]] = [:]
        for case .catalog(let row) in entries {
            if let key = row.catalogKey {
                posters[key] = row.items.prefix(LayoutRowPosters.count).compactMap(\.poster)
            }
            for item in row.items where index[item.id] == nil {
                index[item.id] = item
                ordered.append(item)
            }
        }
        itemIndex = index
        orderedItems = ordered
        NTVSimilarTitles.pool = ordered
        HomeCatalogSettingsStore.previewPosters = posters
    }

    /// A Continue Watching row's full MetaItem, upgraded from the catalog copy
    /// when one is loaded (CW rows carry only name + art fragments).
    func metaFor(_ progress: WatchProgress) -> MetaItem {
        itemIndex[progress.metaID]
            ?? MetaItem(id: progress.metaID, type: progress.type, name: progress.name,
                        poster: progress.poster, background: progress.background,
                        logo: progress.logo)
    }

    /// Fill in artwork/title a Continue Watching row is missing from the
    /// catalog copy of the same title, when Home has one loaded.
    func withCatalogArt(_ progress: WatchProgress) -> WatchProgress {
        guard progress.poster == nil || progress.background == nil || progress.name.isEmpty,
              let meta = itemIndex[progress.metaID] else { return progress }
        return progress.withFallbackMetadata(meta)
    }

    /// Continue Watching for a themed home: sorted per the user's setting, with
    /// the catalog artwork fallback applied.
    func continueItems(
        progress store: ProgressStore, sortMode: ContinueWatchingSortMode
    ) -> [WatchProgress] {
        store.continueWatching(sortMode: sortMode).filter { !NTVAnimeLibrary.shared.contains(metaFor($0)) }.map(withCatalogArt)
    }

    /// Collections that share ONE combined "Collections" row (viewMode other
    /// than ROWS); a theme renders them at `firstSharedCollectionID`'s slot.
    var sharedCollections: [OrivioCollection] {
        entries.compactMap {
            if case .collection(let c) = $0, c.viewMode != "ROWS" { return c } else { return nil }
        }
    }

    var firstSharedCollectionID: String? { sharedCollections.first?.id }

    /// One folder presented as its own single-folder collection — what every
    /// theme opens when a folder tile is selected.
    nonisolated static func folderCollection(
        _ folder: OrivioCollectionFolder, in collection: OrivioCollection
    ) -> OrivioCollection {
        OrivioCollection(id: "folder:\(collection.id):\(folder.id)",
                        title: folder.title, folders: [folder])
    }

    func loadIfNeeded(
        addonManager: AddonManager,
        collections: CollectionsStore,
        settings: HomeCatalogSettingsStore,
        providers: CollectionProviders,
        xperienceOnly: Bool = false
    ) async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ntvRowLayoutFixture") {
            if entries.isEmpty {
                let rows = (0..<6).map { row in
                    HomeRow(id: "fixture.row.\(row)", title: "Rangée \(row + 1)",
                        items: (0..<24).map { column in
                            MetaItem(id: "fixture.row.\(row).item.\(column)", type: "movie",
                                name: column.isMultiple(of: 2) ? "Titre court" : "Un titre volontairement plus long",
                                // Two offline placeholders let this fixture exercise manual spotlight navigation.
                                background: column < 2 ? "ntv-fixture://background/\(column)" : nil,
                                description: column.isMultiple(of: 2) ? nil : "Une description sur plusieurs lignes pour contrôler la stabilité du bandeau pendant la navigation entre les rangées.",
                                releaseInfo: column.isMultiple(of: 3) ? nil : "2026",
                                genres: column.isMultiple(of: 3) ? nil : ["Adventure", "Science Fiction"])
                        })
                }
                entries = rows.map(HomeEntry.catalog)
                initialHero = rows.first?.items.first
            }
            isLoading = false; return
        }
        #endif
        var fingerprint = recommendationAddons(addonManager, xperienceOnly: xperienceOnly)
            .flatMap(NTVHomeSources.fingerprint(for:))
        fingerprint.append("xperienceOnly=\(xperienceOnly)/profile=\(addonManager.profileID)")
        fingerprint.append(settings.orderKeys.joined(separator: ","))
        fingerprint.append(settings.disabledKeys.sorted().joined(separator: ","))
        fingerprint.append(settings.customTitles.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ","))
        fingerprint.append("hideUnreleased=\(settings.hideUnreleasedContent)")
        // "Poster banners" swaps the artwork as catalogs are fetched, so the
        // rows must be fetched again for a flip of it to show.
        fingerprint.append("posterBanners=\(settings.showPosterBanners)")
        // Row titles are baked in at load time by rowTitle(), so the two
        // switches that change them belong in the fingerprint. Without these,
        // toggling "Show add-on name" or the type suffix left every row header
        // stale until some unrelated refresh happened to rebuild Home.
        fingerprint.append("addonName=\(settings.catalogAddonNameEnabled)")
        fingerprint.append("typeSuffix=\(settings.catalogTypeSuffixEnabled)")
        // Hero source. `initialHero` and the spotlight are both derived during
        // the load, so picking a different catalog has to re-run it — nothing
        // downstream re-derives them on its own.
        fingerprint.append("heroCatalog=\(settings.heroCatalogKey)")
        fingerprint.append(collections.collections.map {
            "\($0.id)#\($0.folders.count)#\($0.title)#\($0.viewMode)#\($0.pinToTop)"
        }.joined(separator: ","))
        // Collection rows no longer come and go with TMDB / Trakt, but keep
        // the connections in the fingerprint anyway — cheap, and any future
        // provider-dependent rendering rebuilds without a relaunch.
        fingerprint.append("providers=\(providers.tmdb)/\(providers.trakt)")
        guard entries.isEmpty || fingerprint != loadedFingerprint else { return }
        loadedFingerprint = fingerprint
        await load(addonManager: addonManager, collections: collections,
                   settings: settings, providers: providers, xperienceOnly: xperienceOnly)
    }

    private func recommendationAddons(_ manager: AddonManager, xperienceOnly: Bool) -> [InstalledAddon] {
        var addons = manager.catalogAddons
        #if DEBUG
        // Explicit native-UI fixture: public metadata, no private addon URL,
        // no installation or persistence, and never enabled in Release.
        if xperienceOnly, ProcessInfo.processInfo.arguments.contains("-ntvXperienceHomeFixture"),
           let source = addons.first(where: { $0.manifestURL == AddonManager.cinemetaURL }) {
            let m = source.manifest
            let manifest = AddonManifest(id: "app.xperience.ui-fixture", name: "XPERIENCE · fixture",
                version: m.version, description: m.description, logo: m.logo, types: m.types,
                idPrefixes: m.idPrefixes, catalogs: m.catalogs, resources: m.resources)
            addons.append(InstalledAddon(manifestURL: source.manifestURL, manifest: manifest))
        }
        #endif
        return xperienceOnly ? NTVHomeSources.recommendations(from: addons) : addons
    }

    func load(
        addonManager: AddonManager,
        collections: CollectionsStore,
        settings: HomeCatalogSettingsStore,
        /// TMDB / Trakt. Collections ALWAYS show on Home, whatever is
        /// connected — a collection opened with nothing connected explains
        /// inside (per folder) that TMDB or Trakt needs setting up. Hiding
        /// them here just made the feature look broken with no pointer to why.
        providers: CollectionProviders,
        xperienceOnly: Bool = false
    ) async {
        loadGeneration &+= 1
        let generation = loadGeneration
        /// False once a newer load has started; a superseded run stops
        /// publishing instead of overwriting the newer one's rows.
        func isCurrent() -> Bool { loadGeneration == generation && !Task.isCancelled }

        isLoading = entries.isEmpty
        loadError = nil
        // Read ONCE per load: everything derived below (the first hero, the
        // spotlight, the Featured bar) must agree about which catalog the
        // hero is on, and `loadIfNeeded` re-runs this whenever it changes.
        let resolvedHeroKey = settings.heroCatalogKey
        if resolvedHeroKey != heroCatalogKey {
            // A different source must be able to replace the billboard, so let
            // the `initialHero == nil` guards below recompute it and tell the
            // view to force one reseed.
            initialHero = nil
            heroSourceRevision &+= 1
        }
        heroCatalogKey = resolvedHeroKey

        let activeCatalogAddons = recommendationAddons(addonManager, xperienceOnly: xperienceOnly)
        let identity = "\(xperienceOnly)/\(addonManager.profileID)/" + activeCatalogAddons.map(\.id).joined(separator: "|")
        if recommendationIdentity != identity {
            recommendationIdentity = identity
            entries = []
            initialHero = nil
            heroSourceRevision &+= 1
            isLoading = true
        }

        // Assemble the available rows keyed the same way the sync payload is,
        // then let the layout settings decide order and visibility.
        var catalogByKey: [String: (addon: InstalledAddon, catalog: ManifestCatalog)] = [:]
        var catalogKeys: [String] = []
        // Enumerate EVERY catalog the addon declares — the same rule
        // Settings → Layout uses. These two lists must agree: a per-addon
        // `.prefix(6)` here meant an addon declaring 10 catalogs showed all 10
        // in the Layout editor (with live toggles and reorder arrows) while
        // Home silently never fetched 7-10, and no amount of reordering could
        // rescue them because the cut was taken in MANIFEST order, before the
        // user's order was merged in. `maxHomeRows` below is the real ceiling,
        // and it cuts in the user's own order.
        for addon in activeCatalogAddons {
            for catalog in (addon.manifest.catalogs ?? []) where catalog.appearsOnHome && !NTVAnimeDomain.contains(catalog) {
                let key = HomeCatalogSettingsStore.catalogKey(
                    addonID: addon.manifest.id, type: catalog.type, catalogID: catalog.id
                )
                guard catalogByKey[key] == nil else { continue }
                catalogKeys.append(key)
                catalogByKey[key] = (addon, catalog)
            }
        }
        var collectionByKey: [String: OrivioCollection] = [:]
        var collectionKeys: [String] = []
        for collection in collections.collections {
            let key = HomeCatalogSettingsStore.collectionKey(collection.id)
            collectionKeys.append(key)
            collectionByKey[key] = collection
        }
        NSLog("[OrivioHome] load: %d catalogs, %d collections (%d pinned), %d order keys",
              catalogKeys.count, collectionKeys.count,
              collections.collections.filter(\.pinToTop).count,
              settings.orderKeys.count)
        AppProbe.data("home load: \(catalogKeys.count) catalogs,"
                      + " \(collectionKeys.count) collections"
                      + " (\(collections.collections.filter(\.pinToTop).count) pinned),"
                      + " \(settings.orderKeys.count) order keys")

        let mergedKeys = settings
            .mergedOrder(catalogKeys: catalogKeys, collectionKeys: collectionKeys)
            .filter { settings.isEnabled(key: $0) }
        // Pin to top: a collection flagged pinToTop jumps to the front of the
        // Home order (keeping relative order among pins), so it renders above
        // the catalogs instead of wherever the merged order placed it.
        let pinnedKeys = Set(collections.collections.filter(\.pinToTop)
            .map { HomeCatalogSettingsStore.collectionKey($0.id) })
        let prioritized = pinnedKeys.isEmpty ? mergedKeys
            : mergedKeys.filter { pinnedKeys.contains($0) } + mergedKeys.filter { !pinnedKeys.contains($0) }

        // Cap the number of CATALOG rows Home will build. Row layouts render
        // their rows eagerly (see rowsContent), so an account carrying 40+
        // addons — each declaring up to 6 catalogs — would materialize hundreds
        // of rows and fetch every one of them on a single load. That is the
        // "app dies after signing in with lots of addons" case: it isn't the
        // login, it's the Home load that follows it. Collections are exempt:
        // they're markers with no fetch, and the user explicitly created them.
        // The order is the user's own (Settings → Layout), so the cut is always
        // "the rows you ranked lowest", and everything remains reachable from
        // Discover.
        var catalogRowBudget = AddonSweepLimits.maxHomeRows
        let orderedKeys = prioritized.filter { key in
            guard catalogByKey[key] != nil else { return true }   // collections: always keep
            guard catalogRowBudget > 0 else { return false }
            catalogRowBudget -= 1
            return true
        }

        // Rows painted from the on-disk cache, by key. These are REAL content
        // already on screen, so every republish below composes against them:
        // a row that hasn't come back from the network yet keeps showing its
        // cached items rather than disappearing.
        var staleByKey: [String: HomeEntry] = [:]

        /// The published row list: fresh where we have it, cached where we
        /// don't, collections always.
        ///
        /// Everything that assigns `entries` during a refresh goes through
        /// this. The old code assigned raw partial results instead — first the
        /// collection markers alone (wiping every cached row the moment a
        /// refresh started), then each progressive batch (a screen of cached
        /// rows collapsing to the one or two that had answered so far). That
        /// is the "categories flash for a split second and vanish" on a cold
        /// start: the rows were never lost, they were being republished a few
        /// at a time over a full screen that had already painted.
        func compose(fresh: [String: HomeEntry]) -> [HomeEntry] {
            orderedKeys.compactMap { key in
                if let collection = collectionByKey[key] { return .collection(collection) }
                return fresh[key] ?? staleByKey[key]
            }
        }

        // A refresh over an already-populated Home (coming back to the tab, a
        // settings change, a manual refresh) has to be protected the same way
        // — seed the fallback from what is currently on screen, or the
        // progressive republish blanks those rows exactly like a cold start.
        if !entries.isEmpty {
            var keyByRowID: [String: String] = [:]
            for key in orderedKeys {
                if let request = catalogByKey[key] { keyByRowID[Self.rowID(request)] = key }
            }
            for entry in entries {
                if case .catalog(let row) = entry, let key = keyByRowID[row.id], let request = catalogByKey[key] {
                    staleByKey[key] = .catalog(HomeRow(
                        id: row.id, title: Self.rowTitle(key: key, request: request, settings: settings),
                        items: row.items, addon: request.addon, catalog: request.catalog
                    ))
                }
            }
        }

        // STALE: on a cold start, paint the last-saved catalog items instantly
        // (paired with the live addon/catalog so "See All" still works), then
        // refresh below.
        if entries.isEmpty {
            // Read + JSON-decode the on-disk cache OFF the main thread — on the
            // A8 this blocked the very first frame (the loading backdrop) until
            // the file was parsed. Awaiting a detached read lets the backdrop
            // paint immediately, then the stale rows swap in when it returns.
            let cached = await Task.detached(priority: .userInitiated) {
                HomeCatalogCache.load()
            }.value
            var stale: [HomeEntry] = []
            for key in orderedKeys {
                if let collection = collectionByKey[key] {
                    // Collections are pure markers (buttons/tiles, no content
                    // fetch) in every view mode, so all paint instantly.
                    stale.append(.collection(collection))
                } else if let request = catalogByKey[key], let items = cached[key], !items.isEmpty {
                    // Dedup: a cache written before the source-side dedup
                    // shipped could still hold duplicate ids. Unreleased items
                    // are dropped here too — the cache may predate the setting
                    // (or the title's release date may have passed since).
                    var staleItems = items.deduplicatedByID().filter { !NTVAnimeLibrary.shared.contains($0) }
                    if settings.hideUnreleasedContent {
                        staleItems = staleItems.filter { !$0.isUnreleased }
                    }
                    staleItems = Array(staleItems.prefix(30))
                    guard !staleItems.isEmpty else { continue }
                    let staleRow = HomeEntry.catalog(HomeRow(
                        id: Self.rowID(request),
                        title: Self.rowTitle(key: key, request: request, settings: settings),
                        items: staleItems, addon: request.addon, catalog: request.catalog
                    ))
                    // Remembered by key so the refresh below can fall back to
                    // it PER ROW instead of blanking the screen.
                    staleByKey[key] = staleRow
                    stale.append(staleRow)
                }
            }
            if !isCurrent() { return }
            if !stale.isEmpty {
                entries = stale
                if initialHero == nil { initialHero = Self.firstHero(stale, heroKey: heroCatalogKey) }
                // As early as the rows exist, before the network revalidation
                // even starts. Backdrops are the one image class nothing warms:
                // the poster prefetch below only takes `\.poster` from rows 3+,
                // so every spotlight title used to hit the network at the
                // moment it rotated in — a full-screen download while you are
                // looking at the frame it belongs in.
                warmSpotlightArt()
            }
        }

        // The stepped backdrop only shows when there's genuinely nothing on
        // screen (true first run). Warm starts render from cache instantly.
        isLoading = entries.isEmpty
        if isLoading {
            // No artificial pause — go straight to fetching so the first-run
            // load is as fast as the network allows.
            loadingStep = "Chargement des catalogues…"
        }

        // REVALIDATE: fetch the catalogs, a bounded number at a time.
        // Collections are just markers here — Home shows them as buttons/tiles;
        // their catalog content is resolved on demand when the user opens a
        // folder/collection's discover page, so Home never eagerly fetches
        // collection content.
        var fetched: [(index: Int, key: String?, entry: HomeEntry)] = []
        /// Fresh rows by key, for `compose`.
        var freshByKey: [String: HomeEntry] = [:]
        // The catalog rows still to fetch, paired with their slot in
        // orderedKeys. Titles and row ids are resolved HERE, on the main actor,
        // so the fetch loop below needs no isolated state of its own.
        var pending: [(index: Int, key: String, title: String, rowID: String,
                       request: (addon: InstalledAddon, catalog: ManifestCatalog))] = []
        for (index, key) in orderedKeys.enumerated() {
            if let collection = collectionByKey[key] {
                fetched.append((index, nil, .collection(collection)))
            } else if let request = catalogByKey[key] {
                pending.append((
                    index, key,
                    Self.rowTitle(key: key, request: request, settings: settings),
                    Self.rowID(request),
                    request
                ))
            }
        }
        // Collections resolve instantly; publish them WITH the cached rows
        // still in place (compose keeps them) rather than in place of them.
        if !fetched.isEmpty, isCurrent() { entries = compose(fresh: [:]) }

        await withTaskGroup(of: (Int, String, HomeEntry?).self) { group in
            // Keep at most `catalogs` requests outstanding. Unbounded, a large
            // install fired one request per row simultaneously and held every
            // decoded response at once — the peak that killed the app.
            let window = max(1, min(AddonSweepLimits.catalogs, pending.count))
            var next = 0
            // Read once here, not inside the task: `settings` is main-actor state.
            let hideUnreleased = settings.hideUnreleasedContent
            func startNext() {
                // Generation is checked on the main actor before replenishing
                // this window. The local scheduler needs only cancellation.
                guard next < pending.count, !Task.isCancelled else { return }
                let (index, key, title, rowID, request) = pending[next]
                next += 1
                group.addTask {
                    // A row that yields nothing is dropped silently — it just
                    // isn't on Home, while Settings → Layout still lists it.
                    // That is indistinguishable from "the addon is down" unless
                    // we say which happened, so log the reason.
                    var items: [MetaItem]
                    do {
                        items = try await StremioAPI.catalog(addon: request.addon, catalog: request.catalog)
                    } catch {
                        let reason = NTVAddonDiagnostics.failure(error)
                        NSLog("[OrivioHome] row %d dropped: %@", index, reason)
                        AppProbe.warn("home row", "\(index) — \(reason)")
                        return (index, key, nil)
                    }
                    let fetched = items.count
                    // "Hide unreleased content" (Settings → Layout). Filtered
                    // BEFORE the 30-item trim so a row full of upcoming titles
                    // still fills up with things you can actually watch.
                    items = items.filter { !NTVAnimeDomain.contains($0) }
                    if hideUnreleased { items = items.filter { !$0.isUnreleased } }
                    guard !items.isEmpty else {
                        NSLog("[OrivioHome] row dropped — %@: %@ (%@)",
                              fetched == 0 ? "addon returned no items"
                                           : "all \(fetched) items hidden by Hide unreleased content",
                              title, key)
                        AppProbe.data("home row dropped — \(title) [\(key)]: "
                                      + (fetched == 0 ? "add-on returned no items"
                                         : "all \(fetched) hidden by Hide unreleased content"))
                        return (index, key, nil)
                    }
                    let row = HomeRow(
                        id: rowID,
                        title: title,
                        // Dedupe by id, exactly as the cache-paint path above
                        // does: a repeated MetaItem.id inside a tvOS ForEach
                        // crashes the focus engine, and aggregator catalogs do
                        // return the same title twice.
                        items: Array(items.deduplicatedByID().prefix(30)),
                        addon: request.addon,
                        catalog: request.catalog
                    )
                    return (index, key, .catalog(row))
                }
            }
            for _ in 0..<window { startNext() }

            // Reveal rows AS SOURCES RESPOND so a slow aggregator doesn't hold
            // up the whole screen — but coalesce the republishes. Re-sorting and
            // reassigning `entries` on every single completion made SwiftUI
            // rebuild the entire (eagerly-built) row stack once per row; with
            // many rows that is quadratic work on the main actor. Same throttle
            // the Sources sweep uses.
            var lastFlush = Date.distantPast
            var needsFinalPublication = true
            for await (index, key, entry) in group {
                // Stop the whole sweep once superseded, rather than only muting
                // its results. The generation check below prevented a stale
                // publish, but the abandoned run carried on issuing and decoding
                // every remaining catalog page — so the duplicated work and the
                // memory peak both survived it.
                guard isCurrent() else { group.cancelAll(); break }
                startNext()
                guard let entry else { continue }
                fetched.append((index: index, key: String?.some(key), entry: entry))
                freshByKey[key] = entry
                needsFinalPublication = true
                if Date().timeIntervalSince(lastFlush) > 0.4, isCurrent() {
                    entries = compose(fresh: freshByKey)
                    needsFinalPublication = false
                    lastFlush = Date()
                }
            }
            // The last response may already have flushed this exact snapshot.
            if isCurrent(), needsFinalPublication { entries = compose(fresh: freshByKey) }
        }

        // Superseded mid-flight: a newer load owns the screen now. Bail before
        // republishing this run's (older) row list over it.
        guard isCurrent() else { return }

        if isLoading { loadingStep = "Chargement des illustrations…" }

        let ordered = fetched.sorted { $0.index < $1.index }
        // Per-row fallback, so one dead catalog can't blank its row and an
        // offline refresh can't blank the screen.
        // The task group's last publication above already includes every
        // response and cached fallback. Publishing it again would rebuild the
        // item index and invalidate Home a second time with identical rows.

        // Persist fresh catalog items for the next cold start. Only real
        // add-on catalog rows (whose key maps back to a live catalog) are
        // cached; collection-derived rows re-resolve on next launch.
        var toCache: [String: [MetaItem]] = [:]
        for row in ordered {
            if let key = row.key, catalogByKey[key] != nil, case .catalog(let r) = row.entry {
                toCache[key] = r.items
            }
        }
        // A row that didn't answer this run is still on screen from cache —
        // carry its items forward, or saving here would drop it and the next
        // cold start would have nothing to paint for it.
        for (key, entry) in staleByKey where toCache[key] == nil {
            if catalogByKey[key] != nil, case .catalog(let r) = entry { toCache[key] = r.items }
        }
        if !toCache.isEmpty { HomeCatalogCache.save(toCache) }

        if initialHero == nil { initialHero = Self.firstHero(entries, heroKey: heroCatalogKey) }
        // Again with the live rows: the fresh top titles may differ from the
        // cached ones, and an already-cached URL costs a `fileExists` here.
        warmSpotlightArt()
        if entries.isEmpty {
            loadError = "Aucun catalogue disponible. Vérifiez vos addons et votre connexion."
        }
        isLoading = false
        loadingStep = nil

        // Warm the poster cache for the below-the-fold rows so scrolling down
        // hits disk, not the network. First rows render on their own.
        let prefetchURLs = entries.dropFirst(2).flatMap { entry -> [String] in
            guard case .catalog(let row) = entry else { return [] }
            return row.items.prefix(12).compactMap(\.poster)
        }
        if !prefetchURLs.isEmpty, PerformanceSettingsStore.shared.settings.artworkPrefetch {
            ImageCache.shared.prefetch(urls: Array(prefetchURLs))
        }
    }

    // MARK: Row builders (shared between the cache-paint and live-fetch paths)

    static func rowID(_ request: (addon: InstalledAddon, catalog: ManifestCatalog)) -> String {
        NTVIPTVConfiguration.digest("\(request.addon.id)|\(request.catalog.type)|\(request.catalog.id)")
    }

    static func rowTitle(
        key: String,
        request: (addon: InstalledAddon, catalog: ManifestCatalog),
        settings: HomeCatalogSettingsStore
    ) -> String {
        // APK row header format: "{Catalog Name} - {Type}" (e.g. "Trending Movies - Movie").
        let typeLabel: String
        switch request.catalog.type {
        case "series", "tv": typeLabel = "Séries"
        case "movie": typeLabel = "Film"
        default: typeLabel = request.catalog.type.capitalized
        }
        let baseName = request.catalog.name ?? request.catalog.id.capitalized
        if let custom = settings.customTitle(for: key) { return custom }
        var title = baseName
        if settings.catalogAddonNameEnabled { title += " · \(request.addon.manifest.name)" }
        if settings.catalogTypeSuffixEnabled { title += " - \(typeLabel)" }
        return title
    }

    static func firstHero(_ entries: [HomeEntry], heroKey: String) -> MetaItem? {
        let source = heroCatalogRow(entries, heroKey: heroKey)
        return source?.items.first { $0.background != nil } ?? source?.items.first
    }

    /// Pull the spotlight's backdrops into the image cache. Gated on the same
    /// switch as the poster prefetch — this is art that is not on screen yet.
    private func warmSpotlightArt() {
        guard PerformanceSettingsStore.shared.settings.artworkPrefetch else { return }
        let art = spotlightItems(max: 6).compactMap { $0.background ?? $0.poster }
        guard !art.isEmpty else { return }
        ImageCache.shared.warm(urls: art)
    }

    /// The top titles for the Apple TV hero's spotlight rotation: the hero
    /// catalog's items that actually have backdrop art (a hero with no
    /// backdrop is a dead frame), capped at `max`.
    func spotlightItems(max: Int) -> [MetaItem] {
        let items = (heroCatalogRow?.items ?? []).filter { $0.background != nil }
        return Array(items.prefix(max))
    }

    /// Titles for the inline Fusion hero bar: the first catalog row that ISN'T
    /// the hero's, so the bar doesn't echo the spotlight above it.
    ///
    /// This used to say "the second row" and mean the same thing, because the
    /// hero was always the first. With the hero's source now a setting, the
    /// second row can BE the hero — so the rule has to name what it actually
    /// wants. Falls back to the hero's own row when there is only one catalog,
    /// exactly as before.
    func heroBarItems(max: Int) -> [MetaItem] {
        let catalogs = entries.compactMap { entry -> HomeRow? in
            if case .catalog(let row) = entry { return row }
            return nil
        }
        let heroRowID = heroCatalogRow?.id
        let source = catalogs.first { $0.id != heroRowID } ?? catalogs.first
        let items = (source?.items ?? []).filter { $0.background != nil }
        return Array(items.prefix(max))
    }
}

/// Fades the top of the row list out, so content scrolling up under a PINNED
/// hero dissolves into the stage instead of sliding out from behind it.
///
/// A mask rather than a colour scrim: the stage is `ATVBackground` — a wash
/// plus an accent bloom that changes with y — so any opaque strip painted over
/// it would show as a seam. Fading the content itself to transparent reveals
/// the real background underneath and can't mismatch.
///
/// Applied ONLY in the pinned layout. `scrollClipDisabled` (which the rows need
/// so a focused card's lift isn't cut off) is exactly what let them draw up
/// over the billboard in the first place, and a full-screen mask is an
/// offscreen compositing pass — not something to impose on the default layout
/// for a problem it doesn't have. Flipping `active` remounts the scroll view,
/// which only happens when the setting itself is toggled.
private struct HeroFadeMask: ViewModifier {
    /// Whether the mask is INSTALLED AT ALL, and it must stay constant for as
    /// long as the view it wraps lives.
    ///
    /// `if/else` inside a `ViewModifier` body is `_ConditionalContent`:
    /// flipping it does not toggle an effect, it tears the wrapped subtree
    /// down and builds a new one. Here the wrapped subtree is the ENTIRE home
    /// ScrollView, so a flip would destroy the focused card along with it.
    /// That never mattered while this tracked the pinned hero, which was fixed
    /// per mode — but Hybrid pins mid-browse, on the very press that moves
    /// focus into the first row, which is the worst possible moment to rebuild
    /// the thing holding focus. So the pin now drives `faded` below, which
    /// changes only gradient STOPS, and this stays constant across it.
    let installed: Bool
    /// Whether the strip above the scroll view actually dissolves right now —
    /// true only while a hero is really pinned over it.
    let faded: Bool

    /// How much of the strip above the scroll view a row dissolves across on
    /// its way under the billboard. In POINTS, not a fraction: the mask is
    /// deliberately larger than the view it masks, so a proportional stop
    /// would drift as that overhang changed.
    private static let fadeHeight: CGFloat = 60
    /// How far the mask spills PAST the scroll view's frame on the other three
    /// sides. tvOS keeps a title-safe inset, and `scrollClipDisabled` is what
    /// lets a row draw into it — which is where a poster's caption lands when
    /// the focused card is near the bottom. A mask sized to the frame clipped
    /// exactly that strip, so the titles and release dates under the last
    /// visible row vanished. The overhang keeps the fade at the top and leaves
    /// every other edge alone.
    private static let overhang: CGFloat = 260

    func body(content: Content) -> some View {
        if installed {
            content.mask(
                VStack(spacing: 0) {
                    // The fade sits ENTIRELY ABOVE the scroll view's top edge,
                    // in the strip that `scrollClipDisabled` lets a row draw
                    // into as it rides up under the billboard. Everything from
                    // the top edge down is fully opaque.
                    //
                    // It was the other way round at first — the gradient ran
                    // downward FROM the top edge — which faded the first row's
                    // header and See All while they were sitting in perfectly
                    // ordinary, un-overlapped space. The only content that
                    // should be dimmed is the content actually behind the hero.
                    // Opaque at both stops = an all-black mask = visually
                    // identical to no mask, which is what Hybrid needs while
                    // its hero is still rolling inside the scroll.
                    LinearGradient(colors: faded ? [.clear, .black] : [.black, .black],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.fadeHeight)
                    Color.black
                }
                .padding(.top, -Self.fadeHeight)
                .padding(.bottom, -Self.overhang)
                .padding(.horizontal, -Self.overhang)
            )
        } else {
            content
        }
    }
}

/// True while the glass rail is auto-hidden and not currently summoned
/// (Layout → "Hide the sidebar"). Injected by RootView, which owns that state.
///
/// The hero needs it because it flanks its Play button with two invisible
/// focusable sentinels that turn LEFT/RIGHT into spotlight steps — and the
/// hero's Play button is where focus lands at launch. With the rail hidden,
/// the left sentinel swallowed the very press that is supposed to call the
/// rail back, so the first thing a viewer tried did nothing.
private struct RailIsHiddenKey: EnvironmentKey { static let defaultValue = false }

/// Whether the navigation runs across the TOP rather than down the left edge.
///
/// Separate from `railIsHidden` on purpose — the two answer different
/// questions and in the top layout they want opposite values. `railIsHidden`
/// is about INPUT ("must a Left press escape to the rail?"); this one is about
/// LAYOUT ("is there a rail at the left edge to clear?").
private struct NavigationIsTopKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var railIsHidden: Bool {
        get { self[RailIsHiddenKey.self] }
        set { self[RailIsHiddenKey.self] = newValue }
    }

    var navigationIsTop: Bool {
        get { self[NavigationIsTopKey.self] }
        set { self[NavigationIsTopKey.self] = newValue }
    }
}

/// A leading inset that clears the floating glass rail while the rail is on
/// screen, and goes back to Home's own inset while the rail is hidden.
///
/// Home ignores the horizontal safe area so its art can bleed to the edges, so
/// it doesn't get the padding RootView gives every other tab while the rail is
/// on screen. It carries the rail's clearance in these insets instead, and
/// nothing took that clearance away when "Hide the sidebar" removed the rail:
/// the rows and hero text stayed exactly as far from the edge as they sit
/// beside the pill. Keyed to whether the rail is actually on screen, the way
/// RootView's padding is for the other tabs — whenever the rail comes back (a
/// Left at the edge, Back, or a rail left parked after focus moves out of it)
/// the clearance returns with it, so nothing ever sits under the pill.
private struct RailClearingLeading: ViewModifier {
    @Environment(\.railIsHidden) private var railIsHidden
    /// With the navigation across the top there is no rail at the left edge to
    /// clear, so Home goes back to its own title-safe inset — the same one it
    /// uses when the rail is hidden.
    @Environment(\.navigationIsTop) private var navigationIsTop
    /// The inset beside the rail.
    let withRail: CGFloat
    /// The inset with no rail: the title-safe `lg` Home's rows had before the
    /// rail existed, which puts cards and text 84pt from the edge.
    let withoutRail: CGFloat

    func body(content: Content) -> some View {
        content.padding(.leading, (railIsHidden || navigationIsTop) ? withoutRail : withRail)
    }
}

/// A pinned Live TV channel on the home screen: its logo on a plate, sized to
/// match the poster rows around it rather than the wider Live TV tiles.
private struct HomeLiveChannelCard: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let favorite: FavoriteChannel

    private let width: CGFloat = 260

    var body: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.sm) {
            ZStack {
                theme.palette.backgroundCard
                if let logo = favorite.logo {
                    RemoteImage(url: logo, contentMode: .fit, maxDimension: width)
                        .padding(OrivioSpacing.md)
                } else {
                    Image(systemName: "tv")
                        .font(.system(size: 40))
                        .foregroundStyle(theme.palette.textTertiary)
                }
            }
            .frame(width: width, height: width * 9 / 16)
            .clipShape(RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                    .strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 3)
            )

            Text(favorite.name)
                .font(.system(size: 23, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(isFocused ? theme.palette.textPrimary : theme.palette.textSecondary)
                .frame(width: width, alignment: .leading)
        }
        .focusLift(OrivioFocus.card, isFocused)
    }
}

/// Owns the one delayed initial focus request. A later navigation or row entry
/// wins even if the wait operation finishes after cancellation.
@MainActor
final class NTVInitialHeroFocusRequest {
    private let wait: @Sendable () async throws -> Void
    private var task: Task<Void, Never>?
    private var generation: UUID?

    init(wait: @escaping @Sendable () async throws -> Void = {
        try await Task.sleep(for: .milliseconds(100))
    }) { self.wait = wait }

    @discardableResult
    func schedule(router: ContentFocusRouter, hero: HeroFocus,
                  isEligible: @escaping @MainActor () -> Bool,
                  apply: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        cancel()
        let ticket = UUID(), interaction = router.interactionGeneration
        let heroInteraction = hero.interactionRevision
        let row = router.lastRowID, wait = self.wait
        generation = ticket
        let request = Task<Void, Never> { @MainActor [weak self] in
            defer { self?.finish(ticket) }
            do { try await wait() } catch { return }
            guard !Task.isCancelled, self?.generation == ticket,
                  router.interactionGeneration == interaction,
                  hero.interactionRevision == heroInteraction,
                  router.lastRowID == row, isEligible() else { return }
            apply()
        }
        task = request
        return request
    }

    func cancel() {
        generation = nil
        task?.cancel()
        task = nil
    }

    private func finish(_ ticket: UUID) {
        guard generation == ticket else { return }
        generation = nil
        task = nil
    }

    deinit { task?.cancel() }
}

/// Whether the side menu is in use, for the spotlight's idle gate. Plain
/// statics, never published: a rail step must not redraw anything behind it.
/// A rotation is a full-screen backdrop fade; under the opening menu it was
/// the 51 fps dips on Home (owner's TV, 5 Dec 2026).
@MainActor
enum NTVRailActivity {
    static var isOpen = false
    static var lastChange = Date.distantPast

    static func note(open: Bool, now: Date = Date()) {
        isOpen = open
        lastChange = now
    }

    /// Closed, and left alone as long as any other interaction holds the hero.
    static func isQuiet(now: Date) -> Bool {
        !isOpen && now.timeIntervalSince(lastChange) > 6
    }
}

/// The live billboard title, updated as focus moves across cards. Kept separate
/// from HomeViewModel and owned by HomeView WITHOUT observation, so its frequent
/// animated changes re-render only the billboard subviews — not the poster rows.
@MainActor
final class HeroFocus: ObservableObject {
    @Published var item: MetaItem? { didSet { localizeIfNeeded() } }
    /// The summary in the viewer's TMDB language, when TMDB is set up — set by
    /// HomeView, Films and Séries. Catalogue items carry Cinemeta's English text (audit, 5 Dec
    /// 2026); the detail page already switched, the spotlight did not.
    var localize: (@MainActor (MetaItem) async -> String?)? { didSet { localizeIfNeeded() } }
    func localizeSummaries(with store: TMDBSettingsStore) {
        localize = { item in
            let settings = store.settings
            guard settings.isUsable, settings.useDetails else { return nil }
            return await TMDBService.overview(imdbID: item.id, type: item.type, language: settings.language)
        }
    }
    private var localized: [String: String] = [:]
    private var localizing: Set<String> = []
    /// Continue-Watching context for the committed item (episode line,
    /// remaining time), committed atomically with `item` by themes whose hero
    /// surfaces it (Onyx). nil whenever the committed item isn't a CW card.
    @Published private(set) var progress: WatchProgress?
    /// Fetches full metadata for a bare item (Continue Watching rows only
    /// store name + art) — set by HomeView. Successful results are cached.
    var enrich: ((MetaItem) async -> MetaItem?)?
    /// Classic only enriches items with NO synopsis (CW cards). Themes whose
    /// hero shows fields catalog items never carry (Stremio board: runtime,
    /// cast) enrich every committed item instead — still debounced and cached.
    var enrichAlways = false
    private var task: Task<Void, Never>?

    // MARK: Spotlight rotation (Apple TV theme)
    /// The top titles the hero auto-cycles through when idle. Empty disables
    /// rotation (Classic keeps the pure focus-follow behavior).
    var spotlight: [MetaItem] = []
    /// Position within `spotlight` — published (read-only outside this class)
    /// so the Fusion spotlight can render pagination dots (§20.5).
    @Published private(set) var spotlightIndex = 0
    /// Last time the user drove the hero (focused a card / touched the hero),
    /// so rotation pauses while browsing and resumes once idle.
    private var lastInteraction = Date.distantPast
    /// Unpublished: invalidates a pending initial landing without redrawing Home.
    /// A move away and back must still supersede the original request.
    private(set) var interactionRevision: UInt64 = 0
    /// When the spotlight last advanced, so each title stays up for a readable
    /// dwell instead of flipping on every timer tick.
    private var lastRotation = Date.distantPast
    /// Seconds each spotlight title stays on screen before the next.
    private let dwellSeconds: TimeInterval = 9
    @Published var spotlightPaused = false
    /// True while the hero's own Play button holds focus. Read by the
    /// spotlight stepper to tell a real Left/Right press from a stray focus
    /// resolve — it no longer FREEZES rotation.
    ///
    /// It used to, and that made Hybrid a closed trap: focus is seeded onto
    /// the hero's Play button, so the roll was frozen from the first frame,
    /// and the only way off that button is DOWN into a card — which ends the
    /// roll for good. Hybrid could never roll once. Rolling had the same hole,
    /// just less visibly: the banner froze for as long as you rested on it,
    /// which is the one moment a rotating billboard is meant to be rotating.
    /// The `lastInteraction` gate below still covers what this was protecting:
    /// landing on the button marks an interaction, so nothing moves for 6s
    /// after you arrive, and every manual step re-arms that window.
    var heroButtonFocused = false
    /// The focus the spotlight button really has (NTVFocusReport), where
    /// `heroButtonFocused` follows the request.
    var heroButtonHoldsFocus = false
    /// True while the billboard trailer preview is playing (HeroTrailerLayer).
    /// Rotation holds — the trailer earned the spotlight by the viewer
    /// resting on this title, and swapping it mid-play is the same yank the
    /// idle window exists to prevent.
    var trailerPlaying = false
    /// A scrolling nTV banner has no visible work to do below the viewport.
    /// Keep the newest selection as values, then publish it once on re-entry.
    private(set) var presentationActive = true
    var suspendsWhenOffscreen = false {
        didSet { if !suspendsWhenOffscreen { setPresentationActive(true) } }
    }
    private var latestBrowseSelection: (item: MetaItem, progress: WatchProgress?)?

    func setPresentationActive(_ active: Bool) {
        let active = active || !suspendsWhenOffscreen
        guard presentationActive != active else { return }
        presentationActive = active
        if active {
            if let selection = latestBrowseSelection {
                focus(selection.item, progress: selection.progress)
            }
        } else {
            task?.cancel()
            pendingID = nil
        }
    }

    // MARK: Hero Layout (Settings → Layout)

    /// Which Hero Layout Home is running. Set by HomeView.
    ///
    /// The MODEL owns the rule rather than each call site re-deriving it: cards
    /// simply report that they took focus and `focus(_:)` decides whether that
    /// should move the hero. That is what makes the Hybrid hand-off exact —
    /// the same call that ends the roll also commits the title under the
    /// highlight, instead of the hero lagging one card behind.
    /// Matches the store's default so there is no window — before HomeView's
    /// `onAppear` assigns the real mode — where the model and the settings
    /// disagree about which layout is running.
    var layout: HeroLayout = .hybrid
    /// Hybrid only: true once a content card has taken focus, which is the
    /// moment the rolling banner hands over to the browse.
    ///
    /// Still NOT `@Published`. HomeView holds `hero` as plain `@State` and so
    /// never observes it anyway — publishing would buy nothing and cost a
    /// re-render of every row. The layout swap this drives is delivered by
    /// `onBrowseStateChange` instead, into a HomeView `@State` mirror.
    private(set) var browsedIntoContent = false {
        didSet {
            guard oldValue != browsedIntoContent else { return }
            onBrowseStateChange?(browsedIntoContent)
        }
    }
    /// Fires on every `browsedIntoContent` transition. THE single source of
    /// truth stays this property; the mirror is written only from here, so the
    /// two cannot drift apart.
    var onBrowseStateChange: ((Bool) -> Void)?

    /// Does the hero follow the focused card right now?
    var followsFocus: Bool {
        switch layout {
        case .pinnedFocus: return true
        case .hybrid:      return browsedIntoContent
        case .rolling:     return false
        }
    }

    /// Does the spotlight still advance on its own right now?
    var rolls: Bool {
        switch layout {
        case .pinnedFocus: return false
        case .hybrid:      return !browsedIntoContent
        case .rolling:     return true
        }
    }

    /// Home appeared fresh: a new visit starts the Hybrid roll again.
    func resetBrowseHandoff() { browsedIntoContent = false }

    /// Seed the rotation set and show its first title. Safe to call repeatedly;
    /// only re-seeds when the set actually changed.
    func setSpotlight(_ items: [MetaItem]) {
        guard items.map(\.id) != spotlight.map(\.id) else { return }
        spotlight = items
        spotlightIndex = 0
        // A fresh spotlight starts its dwell NOW. Left at .distantPast, the
        // first auto-advance fired the moment the idle gate opened (~6s in),
        // cutting the first title short — on the pinned billboard, right
        // after its trailer had finally started.
        lastRotation = Date()
        if item == nil || item.map({ NTVAnimeLibrary.shared.contains($0) }) == true { item = items.first }
    }

    /// Swaps in the translated summary once per title, without animation: the
    /// text changes in place, the picture does not.
    private func localizeIfNeeded() {
        guard let current = item, let localize else { return }
        if let text = localized[current.id] {
            if current.description != text { item?.description = text }
            return
        }
        guard !localizing.contains(current.id) else { return }
        localizing.insert(current.id)
        Task { @MainActor [weak self] in
            let text = await localize(current)
            guard let self else { return }
            self.localizing.remove(current.id)
            guard let text else { return }
            if self.localized.count >= 200 { self.localized.removeAll() }
            self.localized[current.id] = text
            if self.item?.id == current.id, self.item?.description != text { self.item?.description = text }
        }
    }

    /// Record a user interaction so the timer holds off for a beat.
    func markInteraction() {
        lastInteraction = Date()
        interactionRevision &+= 1
    }

    /// Re-entering the recommendations retires any older poster's delayed work.
    func resumeSpotlight() {
        guard spotlight.indices.contains(spotlightIndex) else { return }
        task?.cancel()
        pendingID = nil
        resetBrowseHandoff()
        markInteraction()
        lastRotation = Date()
        progress = nil
        let fade = PerformanceSettingsStore.shared.heroCrossfadeEffective
        withAnimation(fade ? FusionMotion.heroCrossfade : nil) { item = spotlight[spotlightIndex] }
    }

    func clearSpotlight() {
        task?.cancel()
        pendingID = nil
        latestBrowseSelection = nil
        spotlight = []; spotlightIndex = 0
        item = nil; progress = nil
        enriched = [:]; enrichedOrder = []
        resetBrowseHandoff()
    }

    /// Manual prev/next through the spotlight (Left/Right on the hero). Wraps,
    /// pauses auto-rotation, and shows the chosen title immediately.
    func stepSpotlight(by delta: Int) {
        guard spotlight.count > 1 else { return }
        markInteraction()
        lastRotation = Date()
        spotlightIndex = (spotlightIndex + delta + spotlight.count) % spotlight.count
        let next = spotlight[spotlightIndex]
        let fade = PerformanceSettingsStore.shared.heroCrossfadeEffective
        withAnimation(fade ? FusionMotion.heroCrossfade : nil) { item = next }
    }

    /// Timer tick: advance to the next spotlight title, but only if the user
    /// hasn't touched anything for a few seconds (so it never yanks the hero
    /// out from under someone browsing).
    ///
    /// NOT reachable from the PINNED hero, which never auto-advances at all
    /// (HomeView's tick skips it). The pinned billboard's whole contract is
    /// "show the title under the highlight", and a timer that moves it on is
    /// that contract broken: the trailer for the card you are sitting on
    /// played for a moment and then the art, name and synopsis all jumped to
    /// a title you had not selected. Browsing IS the only thing that changes
    /// a pinned billboard.
    func rotateIfIdle(now: Date = Date()) {
        // Reduce Motion disables automatic rotation, exactly as FusionHeroBar
        // already does. Without it the billboard kept swapping every few
        // seconds — and because `heroCrossfadeEffective` is false under that
        // setting, it swapped as a HARD CUT, which is strictly worse for the
        // person the setting exists to protect. Manual stepping still works.
        guard !PerformanceSettingsStore.shared.reduceMotion,
              presentationActive,
              spotlight.count > 1, !trailerPlaying, !spotlightPaused,
              now.timeIntervalSince(lastInteraction) > 6,
              NTVRailActivity.isQuiet(now: now),
              now.timeIntervalSince(lastRotation) >= dwellSeconds else { return }
        lastRotation = now
        spotlightIndex = (spotlightIndex + 1) % spotlight.count
        let next = spotlight[spotlightIndex]
        let fade = PerformanceSettingsStore.shared.heroCrossfadeEffective
        withAnimation(fade ? FusionMotion.heroAutoRotate : nil) { item = next }
    }
    /// The id the debounce is ABOUT to commit. Guarding only against the
    /// COMMITTED item had a race: moving X→Y→X inside the debounce window
    /// passed the guard (item still X) without cancelling the pending Y, so Y
    /// landed while focus sat on X — the "wrong hero" flash.
    private var pendingID: String?
    private var focusSettle = NTVFocusSettlePolicy()
    private var enriched: [String: MetaItem] = [:]
    /// Insertion order for `enriched`, so the cache can be capped. Each entry
    /// can be a full series (hundreds of episodes); unbounded, a long browse
    /// retained every series ever focused (worst on a 2 GB Apple TV HD).
    private var enrichedOrder: [String] = []
    private static let enrichedCap = 40

    /// Debounced so fast scrolling through a row doesn't thrash the backdrop,
    /// animated for a smooth crossfade.
    ///
    /// The settle window is tier-aware. Committing the hero means decoding a
    /// full-screen backdrop (~1920px on the HD) and compositing it edge to
    /// edge — at 60ms nearly every D-pad step through a row commits, so on the
    /// A8 the CPU spends the whole browse decoding backdrops it immediately
    /// replaces (the core "stepping through a row stutters" cost on that box).
    /// 220ms means a steady step-step-step never commits; the hero lands the
    /// moment you rest, which is when anyone actually looks at it. The 3 GB
    /// 4K gen 1 decodes up-to-3840px backdrops (~33 MB each), so it gets a
    /// middle window: fast enough to feel live, long enough that a steady
    /// scrub skips most intermediate commits.
    private var settleNanos: UInt64 {
        if PerformanceProfile.isLowPower { return 220_000_000 }
        if PerformanceProfile.isMidPower { return 120_000_000 }
        return 60_000_000
    }

    func focus(_ newItem: MetaItem, progress newProgress: WatchProgress? = nil) {
        AppProbe.focus("home card focus \(newItem.id) \"\(newItem.name)\""
                       + " layout=\(layout) browsed=\(browsedIntoContent)")
        // Browsing cards counts as interaction — pause spotlight rotation.
        markInteraction()
        // THE HYBRID HAND-OFF, and it happens BEFORE the gate below so the very
        // first content focus both ends the roll and commits its own title.
        // Ordered the other way the hero would keep the rolling title until the
        // viewer moved to a second card.
        if layout == .hybrid, !browsedIntoContent { browsedIntoContent = true }
        // ROLLING never follows the browse; that is what makes it "rolling".
        guard followsFocus else { return }
        latestBrowseSelection = (newItem, newProgress)
        guard presentationActive else { return }
        guard newItem.id != (pendingID ?? item?.id) else {
            // Same title, different context (catalog card ↔ its CW card):
            // nothing to decode, just swap the progress line.
            if progress?.id != newProgress?.id { progress = newProgress }
            return
        }
        task?.cancel()
        pendingID = newItem.id
        let settle = focusSettle.delay(at: ProcessInfo.processInfo.systemUptime, minimumNanoseconds: settleNanos)
        task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: settle)   // let focus settle
            guard !Task.isCancelled else { return }
            let display = enriched[newItem.id] ?? newItem
            let fade = PerformanceSettingsStore.shared.heroCrossfadeEffective
            withAnimation(fade ? FusionMotion.heroCrossfade : nil) {
                item = display
                progress = newProgress
            }
            pendingID = nil
            // Bare item (no synopsis): fetch the full meta so the billboard
            // shows description/genres/rating, and swap it in if still current.
            guard enrichAlways || display.description == nil, let enrich,
                  enriched[display.id] == nil else { return }
            guard let full = await enrich(display), !Task.isCancelled,
                  self.item?.id == display.id else { return }
            if enriched[display.id] == nil {
                enrichedOrder.append(display.id)
                while enrichedOrder.count > Self.enrichedCap {
                    enriched.removeValue(forKey: enrichedOrder.removeFirst())
                }
            }
            enriched[display.id] = full
            withAnimation(fade ? FusionMotion.heroCrossfade : nil) { self.item = full }
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var addonManager: AddonManager
    @EnvironmentObject private var progressStore: ProgressStore
    @EnvironmentObject private var collections: CollectionsStore
    @EnvironmentObject private var homeCatalogSettings: HomeCatalogSettingsStore
    @EnvironmentObject private var watched: WatchedStore
    @EnvironmentObject private var tmdbSettings: TMDBSettingsStore
    @EnvironmentObject private var trakt: TraktStore

    /// The services collections can resolve from right now (see
    /// `CollectionProviders`). Collection rows always render; this only tells
    /// the loader what a collection opened from them will be able to fill.
    private var collectionProviders: CollectionProviders {
        CollectionProviders(tmdb: tmdbSettings.isEnabled, trakt: trakt.isSignedIn)
    }
    // Owned by RootView so it PERSISTS across tab switches. If it were a local
    // @StateObject, switching away and back would rebuild HomeView with a fresh
    // (empty) model → a "Loading catalogs" spinner with no focusable element →
    // focus falls back to the sidebar, which reopened the panel.
    @ObservedObject var viewModel: HomeViewModel
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @ObservedObject private var liveFavorites = LiveChannelFavorites.shared

    let onSelect: (MetaItem) -> Void
    let onResume: (WatchProgress) -> Void
    var onResumeFromStart: (WatchProgress) -> Void = { _ in }
    /// Opens the source list (StreamsView) so the user picks a stream manually.
    var onPlayManually: (MetaItem, MetaVideo?) -> Void = { _, _ in }
    /// Same, from a Continue Watching card's hold menu — takes the STORED row
    /// so the root can run the identity repair a resume gets (tmdb: → tt,
    /// "tv"-typed rows, dropped season/episode) before opening the picker.
    var onPlayManuallyProgress: (WatchProgress) -> Void = { _ in }
    let onOpenCollection: (OrivioCollection) -> Void
    /// A channel pinned to Home from the Live TV tab's hold menu.
    var onPlayChannel: (LiveChannel) -> Void = { _ in }
    var onSeeAll: (InstalledAddon, ManifestCatalog, String) -> Void = { _, _, _ in }
    /// Fires when the first load attempt finishes (success or error), so the
    /// root can re-enable the sidebar only once content exists to hold focus.
    var onContentReady: () -> Void = {}
    /// Called when Back is pressed at the START of a row (or on the hero/other
    /// non-row content): opens the sidebar (Classic) or focuses the tab bar
    /// (Fusion). Passed from RootView.
    var onHomeBack: () -> Void = {}
    var onOpenSettings: () -> Void = {}

    private var usesNTVLayout: Bool { theme.palette.id == NTVDesign.palette.id }
    private var recommendationSourceIsMissing: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ntvXperienceHomeFixture") { return false }
        #endif
        return NTVHomeSources.recommendations(from: addonManager.catalogAddons).isEmpty
    }

    private var layout: HomeLayout { homeCatalogSettings.homeLayout }

    /// Whether the hero chases card focus is NO LONGER decided here. Cards
    /// report every focus move to `HeroFocus.focus(_:)` and the model applies
    /// the Hero Layout rule (`followsFocus`). Passing the answer down as a
    /// per-cell flag could not express Hybrid at all: that mode flips mid-
    /// browse, and the flag would arrive one card late.
    ///
    /// The pinned hero sits OUTSIDE the scroll view, so the rows scroll under
    /// a billboard that stays put.
    /// ONLY `.pinnedFocus` changes the LAYOUT (a fixed header above the
    /// scroll). Hybrid deliberately keeps the rolling banner's geometry and
    /// changes only behaviour: swapping the hero between two very different
    /// containers mid-browse is a view-tree change, and this app has learned
    /// repeatedly that those make the focus engine re-resolve — which is the
    /// exact bug this redesign exists to remove.
    private var heroIsPinned: Bool {
        guard perf.settings.heroBackdrop else { return false }
        switch homeCatalogSettings.heroLayout {
        case .pinnedFocus: return true
        // The MODEL, not the mirror, and that ordering is the whole bug.
        //
        // The handoff is raised synchronously from a cell's focus callback,
        // inside the same transaction as the press that moved focus off the
        // hero — and that press also flips `heroPlayFocused`, which invalidates
        // this view. Reading the model means the container swap is computed in
        // THAT render pass, before tvOS works out where to scroll.
        //
        // Routed through the `@State` mirror it always landed a turn LATE, and
        // late is what the viewer saw: tvOS measured its focus scroll against
        // the old layout, where the Continue Watching card sits ~900pt down
        // past the 880pt banner, and scrolled there — then the banner was
        // removed under it, leaving that offset in a layout whose first row
        // starts at ~20. The row ended up shoved under the pinned header.
        // Only the FIRST row could show it; further down, the old and new
        // offsets are close enough to look right.
        case .hybrid:      return hybridPinned
        case .rolling:     return false
        }
    }

    /// NOT read for layout — `heroIsPinned` above reads the model directly.
    /// This exists only to guarantee an INVALIDATION: `hero` is deliberately
    /// unobserved `@State`, so mutating it redraws nothing on its own. Every
    /// normal handoff already redraws Home (focus leaving the hero's Play
    /// button moves `heroPlayFocused`); this covers the paths that don't, such
    /// as focus arriving from the sidebar straight onto a card.
    @State private var hybridBrowsing = false
    /// Hybrid's pinned hero carries one invisible focusable strip along its
    /// bottom edge, bound to the SAME `heroPlayFocused` the rolling banner's
    /// Play button uses. See `hybridReturnStrip`.
    /// THE Hybrid pin decision — one expression, so the pinned header and the
    /// focusable strip inside it can never disagree about whether they exist.
    ///
    /// The model is the value and it is never behind. `hybridBrowsing` is read
    /// FIRST purely to register a dependency: `hero` is unobserved, so without
    /// a `@State` read here a handoff that nothing else redraws would invalidate
    /// nothing. Their only disagreement is on the way back, where the mirror
    /// lands a turn after the model and holds the pin one extra frame — with
    /// focus safely on the strip, which is still there for exactly that frame.
    private var hybridPinned: Bool {
        guard homeCatalogSettings.heroLayout == .hybrid else { return false }
        return hybridBrowsing || hero.browsedIntoContent
    }
    /// When focus last LEFT the hero, so the scroll repair below can tell the
    /// ordinary "down into the first row" handoff from one raised somewhere
    /// else entirely.
    @State private var heroLostFocusAt: Date?
    /// Scroll anchor for the row stack. Under a pinned hero the rows start at
    /// the very top of the scroll, so this is where the offset belongs.
    private static let rowsTopID = "home-rows-top"

    /// Whether this MODE ever pins a hero over the rows — constant while Home
    /// is on screen, which is what `HeroFadeMask.installed` requires.
    private var heroLayoutCanPin: Bool {
        perf.settings.heroBackdrop && homeCatalogSettings.heroLayout != .rolling
    }

    // Owned via @State (NOT @StateObject) so HomeView does NOT observe it —
    // hero changes must re-render only the billboard subviews, never the rows.
    @State private var hero = HeroFocus()
    /// Seeds initial focus onto the hero Play button once content exists. The
    /// rail boots disabled, and without an explicit landing spot the focus
    /// engine can end up holding NOTHING — then Menu falls through to tvOS and
    /// suspends the app.
    @FocusState private var heroPlayFocused: Bool
    /// Initial focus is seeded ONCE per mount. `reload()` also runs on every
    /// add-on / collection / catalog-settings change (account sync fires those
    /// in the background), and re-seeding there yanked focus out of whatever
    /// row you were browsing back up to the hero.
    @State private var didSeedHeroFocus = false
    @State private var initialHeroFocusRequest = NTVInitialHeroFocusRequest()
    @Environment(\.scenePhase) private var scenePhase
    /// Set when the hero source changes, so `seedHero` replaces the billboard
    /// once even though `hero.item` is already populated (see `seedHero`).
    @State private var forceHeroReseed = false
    /// Coalesces the launch burst of store publishes into one reload.
    @State private var reloadDebounce: Task<Void, Never>?
    /// The deferred `onContentReady` nudge from `reload()`. Held so a repeat
    /// reload or a teardown can cancel it instead of firing into a gone view.
    @State private var contentReadyTask: Task<Void, Never>?
    @State private var nextUpContinueItems: [WatchProgress] = []
    /// Episodes to come of followed shows, by date, and the profile they are for.
    @State private var upcomingEpisodes: [NTVUpcomingEpisode] = []
    @State private var upcomingProfile: Int?
    /// Bumped when one of them airs, so it moves to Continue Watching.
    @State private var upcomingAired = 0
    /// Coarse wall-clock tick. Air dates are day-granular, so a newly aired
    /// episode only becomes eligible when the DAY changes — nothing else in the
    /// stores moves at midnight. Bumping this on the hour is enough to notice
    /// the rollover and re-run the Next Up refresh (see `nextUpRefreshKey`).
    @State private var clockTick = Date()
    /// Continue Watching rows the viewer has moved past (see
    /// `supersededContinueRows`), by `continueRowStamp`. Their show gets a
    /// Next Up card instead.
    @State private var supersededContinueRows: Set<String> = []
    /// metaID → how many episodes have aired since the viewer started that
    /// show and are still unwatched. Drives the green "+N" badge. Covers shows
    /// with a real progress row too, not just the synthesised Next Up cards.
    @State private var episodeReleaseStatuses: [String: NTVEpisodeReleaseStatus] = [:]

    /// Drives the Apple TV hero's spotlight rotation. Ticks every 2s; the hero
    /// only advances when it's been idle for a few seconds (see rotateIfIdle).
    /// `.default`, NOT `.common`: a common-mode timer fires inside the
    /// run-loop tracking mode that focus/scroll animations run in, waking
    /// SwiftUI mid-scroll every 2s on the A8 for a check whose real pacing is
    /// the idle-dwell gate (see the HeroTrailerLayer watchdog note).
    private let spotlightTick = Timer.publish(every: 2, on: .main, in: .default).autoconnect()

    /// False while Home is covered (player fullScreenCover, pushed screen,
    /// other tab). Home stays mounted in those states, so without this gate the
    /// spotlight kept rotating unseen — decoding a full-screen backdrop every
    /// 9s DURING playback, real decode/memory contention on the 2–3 GB boxes.
    @State private var isVisible = true

    var body: some View {
        let _ = NTVRenderProbe.evaluated(.home)
        catalogContent
        .task(id: nextUpRefreshKey) { await refreshNextUpContinueItems() }
        // Hourly clock nudge so the day bucket in `nextUpRefreshKey` notices a
        // midnight rollover while Home is left open. The key only changes once
        // per day, so this does NOT re-run the Next Up fetch every hour.
        .task { await runClockTick() }
        // Paint the hero from the cached rows without waiting for the network.
        .onChange(of: viewModel.initialHero) { _, item in
            if item == nil { initialHeroFocusRequest.cancel() }
            if item == nil, usesNTVLayout {
                hero.item = nil
                didSeedHeroFocus = false
            } else {
                seedHero(item)
            }
        }
        // Hero source changed: arm one forced reseed for the recomputed hero.
        .onChange(of: viewModel.heroSourceRevision) { _, _ in forceHeroReseed = true }
    }

    // Opaque return types bound compiler inference without adding view containers.
    private var focusContent: some View {
        layoutContent
        .overlay(alignment: .bottom) {
            if usesNTVLayout {
                NTVResumePrompt(onResume: onResume)
            }
        }
        .onAppear {
            isVisible = true
            hero.suspendsWhenOffscreen = usesNTVLayout
            hero.layout = usesNTVLayout ? .hybrid : homeCatalogSettings.heroLayout
            hero.onBrowseStateChange = { browsing in
                guard !usesNTVLayout else { return }
                AppProbe.focus("home handoff browsedIntoContent=\(browsing)")
                // DEFERRED BY ONE TURN, and that is the whole fix for "the
                // first time I go down, the hero doesn't pin".
                //
                // The handoff is raised from a poster/Continue-Watching cell's
                // focus callback — inside SwiftUI's update pass for a
                // DESCENDANT of this view. Writing an ancestor's `@State`
                // there is the "Modifying state during view update" case: the
                // value lands in the box, but no invalidation is scheduled for
                // HomeView, so the pin only appeared once something unrelated
                // redrew Home (going back up, which moves `heroPlayFocused`).
                // Hopping to the next main-actor turn makes it an ordinary
                // state change with an ordinary re-render — and lands the
                // container swap one frame AFTER the focus move rather than in
                // the middle of it, which is the safer moment for it anyway.
                Task { @MainActor in hybridBrowsing = browsing }
            }
            // Re-sync rather than assume. The callback only delivers
            // TRANSITIONS, so a flip that somehow landed before this ran would
            // otherwise leave the mirror wrong for the rest of the session.
            hybridBrowsing = hero.browsedIntoContent
            registerHeroRouterHandler()
        }
        .onDisappear {
            isVisible = false
            initialHeroFocusRequest.cancel()
            reloadDebounce?.cancel()
            contentReadyTask?.cancel()
            ContentFocusRouter.shared.unregister(Self.heroRouterID)
        }
        // Profile scoping republishes the home settings shortly after launch
        // (see the debounced-reload block below), so the mode read in
        // `onAppear` is not necessarily the final one. Switching modes also
        // clears the handoff, so arriving in Hybrid from Pinned Focus starts
        // on the roll instead of inheriting a browse that already happened.
        .onChange(of: homeCatalogSettings.heroLayout) { _, mode in
            initialHeroFocusRequest.cancel()
            AppProbe.focus("home heroLayout=\(mode)")
            hero.layout = usesNTVLayout ? .hybrid : mode
            hero.resetBrowseHandoff()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { initialHeroFocusRequest.cancel() }
        }
        .onChange(of: perf.settings.heroBackdrop) { _, enabled in
            if !enabled && !usesNTVLayout { initialHeroFocusRequest.cancel() }
        }
        // HYBRID, going back UP. The pinned hero's return strip binds the same
        // `heroPlayFocused` as the rolling banner's Play button, so reaching it
        // from the first row hands the roll back. Focus is NEVER unowned across
        // that swap: the binding reads `true` before it, during it and after
        // it — only which view claims it changes.
        .onChange(of: heroPlayFocused) { _, focused in
            // Owned HERE, not only in `ATVHeroInfoView`, because that view's
            // own handler cannot cover the swap: the rolling banner is INSERTED
            // already holding focus, and `onChange` does not fire for the value
            // a view appears with. Left to it alone, returning to the roll left
            // `heroButtonFocused` stale-false and the first Left/Right press
            // after it was swallowed by the stepper's guard.
            hero.heroButtonFocused = focused
            AppProbe.focus("home heroPlayFocused=\(focused) pinned=\(hybridPinned)"
                           + " browsed=\(hero.browsedIntoContent)")
            if focused {
                hero.markInteraction()
                // The hero is somewhere the viewer can BE: leaving the rail
                // from here comes back here (see `heroRouterID`).
                ContentFocusRouter.shared.noteFocused(row: Self.heroRouterID)
            } else {
                heroLostFocusAt = Date()
            }
            guard focused, hybridPinned else { return }
            AppProbe.focus("home hero UNPIN via strip (focused & pinned)")
            hero.resetBrowseHandoff()
        }
        .onReceive(spotlightTick) { _ in
            // §55: Reduce Motion disables automatic hero rotation in every
            // mode. `hero.rolls` is the Hero Layout gate: Pinned Focus never
            // rotates (a timer swapping the highlighted title out from under
            // someone browsing is a bug, not a feature), and Hybrid stops
            // rotating the moment the browse takes over.
            guard isVisible && !perf.reduceMotion, hero.rolls else { return }
            hero.rotateIfIdle()
        }
    }

    private var catalogContent: some View {
        focusContent
        .task { await configureHeroAndReload() }
        // Periodic catalog auto-refresh (Settings → Content & Discovery).
        // Restarts whenever the cadence changes; 0 = off. Uses the FORCED
        // load (not loadIfNeeded — the fingerprint wouldn't have changed) so
        // new releases appear without relaunching.
        .task(id: homeCatalogSettings.autoRefreshMinutes) {
            await runCatalogAutoRefresh(minutes: homeCatalogSettings.autoRefreshMinutes)
        }
        // Eight separate triggers, ONE debounced reload. Each of these used to
        // fire its own unthrottled `reload()`, and at launch they arrive in a
        // burst: the first load runs, then the collections library finishes
        // decoding, then profile scoping republishes four settings at once — so
        // a cold start ran the whole catalog sweep two to four times over.
        .onChange(of: addonManager.addons) { _, _ in scheduleReload() }
        .onChange(of: usesNTVLayout) { _, enabled in
            hero.suspendsWhenOffscreen = enabled
            scheduleReload()
        }
        .onChange(of: collections.collections) { _, _ in scheduleReload() }
        // Collection rows render regardless, but a provider change still
        // reloads Home so anything downstream of the connections is fresh.
        .onChange(of: collectionProviders) { _, _ in scheduleReload() }
        .onChange(of: homeCatalogSettings.orderKeys) { _, _ in scheduleReload() }
        .onChange(of: homeCatalogSettings.disabledKeys) { _, _ in scheduleReload() }
        .onChange(of: homeCatalogSettings.customTitles) { _, _ in scheduleReload() }
        // Same reason as the three above: these three change what the loader
        // produces, and nothing else asked Home to rebuild when they flipped —
        // the row titles (and the unreleased filter) stayed stale.
        .onChange(of: homeCatalogSettings.catalogAddonNameEnabled) { _, _ in scheduleReload() }
        .onChange(of: homeCatalogSettings.catalogTypeSuffixEnabled) { _, _ in scheduleReload() }
        .onChange(of: homeCatalogSettings.hideUnreleasedContent) { _, _ in scheduleReload() }
        .onChange(of: homeCatalogSettings.showPosterBanners) { _, _ in scheduleReload() }
    }

    /// The ONLY focusable thing in Hybrid's pinned hero, and the way back to
    /// the roll: an invisible strip along the header's bottom edge, so UP out
    /// of the first row reaches it.
    ///
    /// An OVERLAY, not a child, so it adds no height and cannot shift the rows.
    /// Absent in Pinned Focus, which stays a pure display with nothing to focus
    /// — that mode has no roll to go back to.
    ///
    /// Bound to `heroPlayFocused` on purpose. When the swap drops this strip
    /// and inserts the rolling banner, the banner's Play button binds the very
    /// same value, so the request carries across instead of being dropped and
    /// re-resolved by the focus engine.
    @ViewBuilder
    private var hybridReturnStrip: some View {
        if hybridPinned {
            // Wrapped and sectioned. The pinned header sits OUTSIDE the
            // ScrollView, and the sibling comment below explains why it
            // carries no `.focusSection()` of its own — there was never
            // anything focusable in it to aim at. Now there is exactly one
            // thing, so it gets the region the engine needs to find on an UP
            // press out of the first row. (An EMPTY section is what that
            // comment warns against; this one is never empty, because the
            // header only exists in Hybrid while `hybridPinned` is true.)
            HStack(spacing: 0) {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 60)
                    .focusable()
                    .focused($heroPlayFocused)
            }
            // Clear the rail's lane. The strip exists to catch an UP press out
            // of the first row, but full-width it reached all the way to x=0 —
            // so a LEFT move out of the RAIL (which sits at the leading edge)
            // found it as a candidate, landed on it, and its focus runs
            // `resetBrowseHandoff()` (unpinning the hero and removing the
            // strip). That re-resolved focus and the two fought: the rail
            // opened and bounced, the rows scrolled, the screen went black.
            // Insetting the leading edge to the content's own rail clearance
            // keeps the strip above the first row (its only intended entry)
            // while taking it out of the rail's path. 100 matches the rows'
            // own `RailClearingLeading(withRail: 100)`.
            .padding(.leading, 100)
            .focusSection()
        }
    }

    /// The rolling hero's Play button as a ContentFocusRouter destination.
    ///
    /// Leaving the rail hands focus to "the row the viewer was last in". Every
    /// row registers for that; the hero never did, so Back on the hero's Play
    /// button and then Right out of the rail landed on whichever ROW had been
    /// browsed earlier. In Hybrid that programmatic landing pinned the hero
    /// without the scroll repair a Down press gets, parking the focused card
    /// under the pinned header, and the next sideways press hit the header's
    /// invisible return strip and threw focus back up to the hero.
    private static let heroRouterID = "home.heroPlay"

    private func registerHeroRouterHandler() {
        ContentFocusRouter.shared.register(Self.heroRouterID) {
            // Only while the rolling banner, the one with a Play button, is on
            // screen. Declining keeps the rail's old fallback everywhere else
            // (Pinned Focus, a pinned Hybrid, no hero art, nothing loaded yet).
            guard usesNTVLayout || perf.settings.heroBackdrop,
                  (usesNTVLayout || homeCatalogSettings.heroLayout != .pinnedFocus),
                  !hero.browsedIntoContent,
                  hero.item != nil else { return false }
            heroPlayFocused = true
            DispatchQueue.main.async { if !heroPlayFocused { heroPlayFocused = true } }
            return true
        }
    }

    /// Put a title in the billboard and land initial focus on its Play button.
    /// Idempotent and one-shot for focus: called both from the cache (early, via
    /// `onChange`) and after the live load, whichever happens first.
    private func seedHero(_ item: MetaItem?) {
        guard let item else { return }
        AppProbe.focus("home seedHero \(item.id) force=\(forceHeroReseed)"
                       + " pinned=\(heroIsPinned) didSeedFocus=\(didSeedHeroFocus)")
        // `hero.item == nil` is the normal one-shot seed. After a SOURCE change
        // the model republishes a recomputed `initialHero` while the old
        // source's title is still up, so allow one forced reseed. Never while
        // the hero follows focus — there it tracks the focused card, and forcing
        // it back to `initialHero` would yank the billboard.
        let force = forceHeroReseed
        forceHeroReseed = false
        if hero.item == nil || (force && !hero.followsFocus) {
            hero.item = item
            hero.setSpotlight(viewModel.spotlightItems(max: 10))
        }
        // The PINNED hero has no Play button to land on — it is a display, and
        // its title is whatever the focused card is. Seeding focus at it would
        // be a request into a view that isn't in the tree, leaving the page
        // with nothing focused at all; let the first row take it instead.
        guard !didSeedHeroFocus, usesNTVLayout || perf.settings.heroBackdrop,
              (usesNTVLayout || !heroIsPinned) else { return }
        didSeedHeroFocus = true
        initialHeroFocusRequest.schedule(router: .shared, hero: hero, isEligible: {
            isVisible && scenePhase == .active && (usesNTVLayout || perf.settings.heroBackdrop) &&
                (usesNTVLayout || !heroIsPinned) && hero.item != nil && !heroPlayFocused
        }) {
            heroPlayFocused = true
        }
    }

    @ViewBuilder
    private var layoutContent: some View {
        if usesNTVLayout { ntvLayout } else { fusionModernLayout }
    }

    /// Presentation only: existing loading, history, rows and context menus
    /// remain owned by HomeView and its persistent model.
    private var ntvLayout: some View {
        ZStack {
            NTVFocusBackdrop(hero: hero, identifier: "ntv.home.backdrop")
            // Optional December snowfall, behind every control (build 59).
            NTVSnowfall()
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 32) {
                    Text("Accueil")
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(NTVDesign.textPrimary)
                        .accessibilityIdentifier("ntv.home.heading")
                        #if DEBUG
                        .accessibilityValue(ProcessInfo.processInfo.arguments.contains("-ntvCatalogEvaluationFixture")
                            ? String(NTVRenderProbe.snapshot()?[.home]?.evaluations ?? -1) : "")
                        #endif
                        .ntvSeasonalDecor(.heading)
                        .padding(.horizontal, NTVViewport.horizontalInset)
                    NTVHomeSpotlight(hero: hero, playFocus: $heroPlayFocused,
                                     onSelect: heroSelect, onBack: onHomeBack)
                        .padding(.horizontal, NTVViewport.horizontalInset)
                        .modifier(NTVSpotlightVisibility(hero: hero))
                        .focusSection()
                    if viewModel.entries.isEmpty && !viewModel.isLoading {
                        let continued = mergedContinueItems()
                        if !continued.isEmpty { continueRow(continued) }
                        upcomingRow
                        NTVEmptyCatalog(
                            message: recommendationSourceIsMissing ? "Ajoutez XPERIENCE ou Recommendr pour afficher vos recommandations."
                                : viewModel.loadError ?? "Vos recommandations apparaîtront ici dès qu’elles seront disponibles.",
                            onOpenSettings: onOpenSettings,
                            onRetry: { Task { await reload() } }
                        )
                        .accessibilityIdentifier("ntv.home.empty")
                        .padding(.horizontal, NTVViewport.horizontalInset)
                    } else {
                        rowsContent
                    }
                }
                .modifier(RailClearingLeading(withRail: NTVDesign.sidebarClearance, withoutRail: 0))
                .padding(.top, OrivioSpacing.lg)
                .padding(.bottom, 120)
            }
        }
        .ignoresSafeArea(edges: .horizontal)
    }

    private var fusionModernLayout: some View {
        ZStack {
            ATVBackground()
            VStack(spacing: 0) {
                // Pinned: the hero is a fixed header the rows scroll beneath,
                // and it renders whichever card holds focus. A VStack rather
                // than an overlay, so the ScrollView is laid out in the space
                // that's LEFT and its content can't start underneath the
                // billboard.
                if heroIsPinned {
                    // 500, against the scrolling hero's 880: pinned, every
                    // point the billboard takes is a point the rows never get
                    // back. `ATVHeroInfoView` bottom-anchors its content inside
                    // its own box, so a shorter header lifts the whole billboard
                    // rather than cropping it — and those points go to the row
                    // below, where they are the difference between a focused
                    // card's release date being on screen and being cut off by
                    // the bottom edge.
                    FusionHeroHeader(hero: hero, onPlay: { heroSelect($0) },
                                     playFocus: $heroPlayFocused, height: 500,
                                     artCropBias: 0.75, showsTopBadge: false,
                                     playsTrailer: true, showsActions: false)
                        .overlay(alignment: .bottom) { hybridReturnStrip }
                        // NO `.focusSection()` here, unlike the scrolling
                        // banner. A section exists to give the engine a region
                        // to aim at, and with `showsActions: false` there is
                        // nothing focusable inside this one — an empty region
                        // is only something for focus resolution to trip over.
                        .ignoresSafeArea(edges: [.top, .horizontal])
                        // ABOVE the rows. `scrollClipDisabled` below lets row
                        // content draw outside the scroll view's bounds (that's
                        // what keeps a focused card's lift and shadow from
                        // being cut off), and a later sibling in a VStack draws
                        // on top — so without this the rows painted over the
                        // billboard as they scrolled up under it.
                        .zIndex(1)
                }

                ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: OrivioSpacing.xl) {
                        if perf.settings.heroBackdrop && !heroIsPinned {
                            FusionHeroHeader(hero: hero, onPlay: { heroSelect($0) }, playFocus: $heroPlayFocused)
                                // Group the hero as its own focus section so a vertical
                                // UP from ANY card in the row below reaches it.
                                .focusSection()
                        }
                        // LAZY: with a signed-in account this list is dozens of
                        // rows; an eager VStack materializes every row body and
                        // rebuilds ALL of them on any parent re-render (measured
                        // before at ~40 row bodies per D-pad step vs 1.3 lazy) —
                        // that's the "super slow signed in" case.
                        LazyVStack(alignment: .leading, spacing: OrivioSpacing.xl) {
                            rowsContent
                        }
                        .id(Self.rowsTopID)
                        // Rows keep a title-safe inset that also clears the
                        // floating glass rail; the hero (above) does not, so
                        // its art can bleed to the very edges.
                        .modifier(RailClearingLeading(withRail: 100, withoutRail: OrivioSpacing.lg))
                        .padding(.trailing, OrivioSpacing.lg)
                    }
                    // Under a pinned hero the first row would otherwise sit
                    // flush against the billboard's bottom edge.
                    .padding(.top, heroIsPinned ? OrivioSpacing.lg : 0)
                    // The pinned layout leaves ~520pt of viewport, and a poster
                    // row plus its caption very nearly fills it. The extra
                    // run-out gives the scroll somewhere to go, so the last
                    // row's title and release date can clear the bottom edge
                    // instead of being scrolled to the very limit and cut.
                    .padding(.bottom, heroIsPinned ? 160 : OrivioSpacing.huge)
                }
                // The whole scroll ignores the safe area so the hero backdrop fills
                // edge to edge (like the Detail page); rows re-inset themselves above.
                // NOT at the top when the hero is pinned — there the billboard owns
                // the top of the screen and the rows must start below it.
                .ignoresSafeArea(edges: heroIsPinned ? [.horizontal] : [.top, .horizontal])
                .scrollClipDisabled()
                // `installed` is per-MODE and so never flips mid-browse;
                // `faded` is the one that follows the Hybrid handoff.
                .modifier(HeroFadeMask(installed: heroLayoutCanPin, faded: heroIsPinned))
                // THE SCROLL REPAIR, and a safety net rather than the fix.
                //
                // Pinning removes the 880pt banner from this scroll's content.
                // Any offset tvOS had already chosen for the old, taller layout
                // is meaningless afterwards — and the one row where that shows
                // is the first, whose correct offset is zero. Reading the model
                // above should make the swap early enough that tvOS never
                // measures the old layout at all; this puts the rows back at
                // the top if it ever does.
                //
                // Guarded to a handoff that immediately followed leaving the
                // hero, which is the only one that lands on the first row.
                // Focus arriving from somewhere else must keep its own scroll.
                .onChange(of: heroIsPinned) { _, pinned in
                    AppProbe.focus("home heroIsPinned=\(pinned) (layout=\(homeCatalogSettings.heroLayout))")
                    guard pinned, homeCatalogSettings.heroLayout == .hybrid,
                          let left = heroLostFocusAt,
                          Date().timeIntervalSince(left) < 1 else { return }
                    AppProbe.focus("home scroll repair → rowsTop")
                    proxy.scrollTo(Self.rowsTopID, anchor: .top)
                }
                }
            }
        }
    }

    @MainActor
    private func configureHeroAndReload() async {
        // Continue Watching rows only persist name/art — fetch full billboard metadata on demand.
        hero.enrich = { [weak addonManager] (bare: MetaItem) async -> MetaItem? in
            guard let addonManager,
                  let addon = addonManager.metaAddon(for: bare.type, id: bare.id),
                  let full = try? await StremioAPI.meta(addon: addon, type: bare.type, id: bare.id)
            else { return nil }
            // Preserve cached artwork when the metadata add-on returns none.
            return MetaItem(
                id: full.id, type: full.type, name: full.name,
                poster: full.poster ?? bare.poster,
                background: full.background ?? bare.background,
                logo: full.logo ?? bare.logo,
                description: full.description, releaseInfo: full.releaseInfo,
                imdbRating: full.imdbRating, runtime: full.runtime,
                genres: full.genres, cast: full.cast, videos: full.videos, castDetails: full.castDetails
            )
        }
        hero.localizeSummaries(with: tmdbSettings)
        await reload()
    }

    // Keep polling loops outside the View expression for Swift type checking.
    @MainActor
    private func runClockTick() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 3_600_000_000_000)
            guard !Task.isCancelled else { return }
            clockTick = Date()
            if upcomingEpisodes.contains(where: { $0.airDate <= clockTick }) { upcomingAired &+= 1 }
        }
    }

    @MainActor
    private func runCatalogAutoRefresh(minutes: Int) async {
        guard minutes > 0 else { return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60_000_000_000)
            guard !Task.isCancelled else { return }
            // Never compete with playback or a screen covering Home for bandwidth.
            guard isVisible, !OrivioSyncManager.playbackActive else { continue }
            await viewModel.load(
                addonManager: addonManager,
                collections: collections,
                settings: homeCatalogSettings,
                providers: collectionProviders,
                xperienceOnly: usesNTVLayout
            )
        }
    }

    /// Coalesce a burst of store publishes into one reload. `loadIfNeeded` is
    /// fingerprint-guarded, so a redundant call is cheap — but only after it has
    /// already re-derived the whole request list, and at launch these arrive
    /// several at a time.
    private func scheduleReload() {
        reloadDebounce?.cancel()
        reloadDebounce = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    private func reload() async {
        // Let the root enable focus/sidebar input after the first frame instead
        // of waiting for every Home catalog request to finish. Slow or broken
        // add-ons should leave Home loading, not make the whole app feel frozen.
        contentReadyTask?.cancel()
        contentReadyTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            onContentReady()
        }

        let done = AppProbe.begin("data", "Home reload")
        await viewModel.loadIfNeeded(
            addonManager: addonManager,
            collections: collections,
            settings: homeCatalogSettings,
            providers: collectionProviders,
            xperienceOnly: usesNTVLayout
        )
        done("\(viewModel.entries.count) rows")
        // Usually already done from the cache above; this covers a cold launch
        // where there was nothing to seed from.
        seedHero(viewModel.initialHero)
        // Re-seed the auto-rotating spotlight now the live rows are in, so it
        // cycles the fresh top titles rather than the cached ones.
        hero.setSpotlight(viewModel.spotlightItems(max: 10))
        onContentReady()
    }

    @ViewBuilder
    private var rowsContent: some View {
        if viewModel.isLoading && viewModel.entries.isEmpty {
            HomeLoadingBackdrop(step: viewModel.loadingStep)
                .frame(maxWidth: .infinity)
                .frame(height: 460)
        } else if let error = viewModel.loadError, viewModel.entries.isEmpty {
            VStack(spacing: OrivioSpacing.lg) {
                OrivioEmptyState(icon: "antenna.radiowaves.left.and.right.slash", title: "Aucun contenu à afficher", message: error)
                Button {
                    Task { await reload() }
                } label: {
                    RetryLabel()
                }
                .buttonStyle(PlainCardButtonStyle())
            }
            .frame(maxWidth: .infinity)
            .frame(height: 460)
        } else {
            rowsList
        }
    }

    @ViewBuilder
    private var rowsList: some View {
        let continueItems = mergedContinueItems()
        if !continueItems.isEmpty {
            continueRow(continueItems)
        }
        upcomingRow

        // §21: an inline hero bar between Continue Watching and the catalog
        // rows, sourced from a different row than the top spotlight. Two
        // gates: the performance switch (device) and the Layout pane's
        // "Featured section" toggle (per profile).
        if !usesNTVLayout && perf.settings.heroBackdrop && homeCatalogSettings.showFeaturedBar {
            let barItems = viewModel.heroBarItems(max: 6)
            if barItems.count >= 2 {
                FusionHeroBar(
                    items: barItems,
                    eyebrow: "Featured",
                    // "Go to Movie" opens the title's Detail page (not the source
                    // list) — matches the reference and the spotlight button.
                    onPlay: { onSelect($0) },
                    onDetails: { onSelect($0) }
                )
                .focusSection()
            }
        }

        // Channels pinned from Live TV (hold a channel → Favorite → Add to
        // Home Page). Below Continue Watching and below the Featured window,
        // which is where they were asked for.
        liveChannelsRow

        // Collections render by viewMode:
        // • ROWS      → each collection is its OWN row of folder buttons; a
        //               folder button opens that folder's discover page.
        // • FOLDERS/COMBINED → all share ONE "Collections" row of collection
        //               buttons (rendered at the first such collection's slot);
        //               a button opens that whole collection's discover/browse.
        let sharedCollections = viewModel.sharedCollections
        let firstSharedID = viewModel.firstSharedCollectionID

        ForEach(viewModel.entries) { entry in
            switch entry {
            case .catalog:
                rowEntry(entry)
            case .collection(let collection):
                if collection.viewMode == "ROWS" {
                    let key = HomeCatalogSettingsStore.collectionKey(collection.id)
                    CollectionRowSection(
                        collection: collection,
                        title: homeCatalogSettings.customTitle(for: key) ?? collection.title,
                        onOpenFolder: { openFolder($0, in: collection) },
                        onOpenCollection: { onOpenCollection(collection) },
                        // The pinned hero follows categories too: the folder's
                        // backdrop (or the collection's) with its brand logo
                        // rendered whole — see `heroItem(for:in:)`. A folder
                        // with no art of its own still shows its name on the
                        // stage, which beats the billboard silently holding a
                        // title from three rows up.
                        onFolderFocus: { folder in
                            hero.focus(heroItem(for: folder, in: collection))
                        },
                        onBackAtStart: onHomeBack
                    )
                } else if collection.id == firstSharedID {
                    CollectionsRowSection(
                        collections: sharedCollections,
                        onOpen: onOpenCollection,
                        onFocus: { hero.focus(heroItem(for: $0)) },
                        onBackAtStart: onHomeBack
                    )
                }
            }
        }
    }

    /// Live TV channels the viewer pinned to Home. Drawn from the stored
    /// favourites, so this needs neither the Live TV tab to have been visited
    /// nor the IPTV playlist to be loaded.
    @ViewBuilder
    private var liveChannelsRow: some View {
        let pinned = liveFavorites.homeChannels
        if !pinned.isEmpty {
            VStack(alignment: .leading, spacing: OrivioSpacing.md) {
                RowHeader(title: "Chaînes en direct")
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: OrivioSpacing.lg) {
                        ForEach(pinned) { favorite in
                            Button { onPlayChannel(LiveChannel(favorite)) } label: {
                                HomeLiveChannelCard(favorite: favorite)
                                    // No hand-off handler — the note keeps the
                                    // router honest so leaving the rail from
                                    // here falls back to the engine instead of
                                    // teleporting to the last ROUTED row.
                                    .onFocusChange { if $0 { ContentFocusRouter.shared.noteFocused(row: "live") } }
                            }
                            .buttonStyle(PlainCardButtonStyle())
                            .channelHoldMenu(favorite)
                        }
                    }
                    .pageInset()
                    .padding(.vertical, OrivioSpacing.lg)
                }
                .scrollClipDisabled()
            }
        }
    }

    /// Open one folder's discover page: a browse view scoped to just that
    /// folder (its content + Sort, no tabs), reusing the collection browser
    /// with a synthetic single-folder collection.
    private func openFolder(_ folder: OrivioCollectionFolder, in collection: OrivioCollection) {
        let single = HomeViewModel.folderCollection(folder, in: collection)
        onOpenCollection(single)
    }

    /// A collection has no "meta" of its own, so build a lightweight stand-in
    /// for the shared hero panel. `background` feeds `HeroBackdropView`, which
    /// renders full-bleed at RemoteImage's default `.fill` (crop-to-cover) —
    /// exactly right for a wide backdrop PHOTO, but a small brand logo blown up
    /// that way just shows a zoomed-in, unrecognizable crop of the mark. So
    /// `background` is ONLY set when the collection has a genuine backdrop
    /// photo; the logo goes ONLY into `logo`, which HeroInfoView already
    /// renders correctly-contained (`.fit`, bounded 460×150 frame — no zoom).
    /// `description` is set to "" (not nil) so HeroFocus doesn't try to enrich
    /// a synthetic id.
    private func heroItem(for collection: OrivioCollection) -> MetaItem {
        let firstFolder = collection.folders.first
        let realBackdrop = collection.backdropImageUrl?.isEmpty == false ? collection.backdropImageUrl : nil
        return MetaItem(
            id: "collection:\(collection.id)",
            type: "collection",
            name: collection.title,
            background: realBackdrop,
            logo: TMDBService.originalSize(firstFolder?.coverImageUrl),
            description: ""
        )
    }

    /// Hero stand-in for ONE focused folder (category): its own backdrop if it
    /// has one, and its brand logo (full-res) shown WHOLE by the hero — so the
    /// billboard changes per category and the logo never renders zoomed/cropped.
    private func heroItem(for folder: OrivioCollectionFolder, in collection: OrivioCollection) -> MetaItem {
        let backdrop = folder.heroBackdropUrl?.isEmpty == false ? folder.heroBackdropUrl
            : (collection.backdropImageUrl?.isEmpty == false ? collection.backdropImageUrl : nil)
        return MetaItem(
            id: "collection:\(collection.id):\(folder.id)",
            type: "collection",
            name: folder.title,
            background: backdrop,
            logo: TMDBService.originalSize(folder.coverImageUrl),
            description: ""
        )
    }

    /// Select on the hero. A real title opens its detail page; a collection
    /// stand-in (the pinned hero following a category) opens that collection
    /// or folder instead — its synthetic `collection:` id names nothing any
    /// meta add-on could serve, so routing it to the detail page would land on
    /// an empty screen.
    private func heroSelect(_ item: MetaItem) {
        guard item.type == "collection", item.id.hasPrefix("collection:") else {
            onSelect(item)
            return
        }
        let parts = item.id.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count >= 2 else { return }
        let all = viewModel.entries.compactMap { entry -> OrivioCollection? in
            if case .collection(let c) = entry { return c }
            return nil
        } + viewModel.sharedCollections
        guard let collection = all.first(where: { $0.id == parts[1] }) else { return }
        if parts.count == 3, let folder = collection.folders.first(where: { $0.id == parts[2] }) {
            openFolder(folder, in: collection)
        } else {
            onOpenCollection(collection)
        }
    }

    /// Only catalog rows go through here; collection rows are handled directly
    /// in `rowsList` (they render by viewMode).
    @ViewBuilder
    private func rowEntry(_ entry: HomeEntry) -> some View {
        if case .catalog(let row) = entry {
            if layout == .grid {
                posterGrid(row)
            } else {
                horizontalRow(row)
            }
        }
    }

    private func continueRow(_ items: [WatchProgress]) -> some View {
        ContinueWatchingRow(
            items: items,
            hero: hero,
            imageFor: continueImage,
            subtitleFor: { [hide = homeCatalogSettings.hideUnwatchedEpisodeText] progress in
                continueSubtitle(progress, hidesTitle: hide)
            },
            blurFor: { [blur = homeCatalogSettings.blurContinueWatchingNextUp] progress in
                blur && progress.fraction < 0.02
            },
            heroItemFor: heroItem(from:),
            onResume: onResume,
            onDetails: { onSelect(heroItem(from: $0)) },
            onPlayManuallyMenu: { onPlayManuallyProgress($0) },
            onResumeFromStartMenu: { onResumeFromStart($0) },
            onBackAtStart: onHomeBack,
            resetsRowEntry: usesNTVLayout
        )
    }

    /// Small on purpose: none of these can be watched yet.
    @ViewBuilder
    private var upcomingRow: some View {
        let items = announcedEpisodes()
        if !items.isEmpty {
            UpcomingEpisodesRow(
                items: items,
                hero: hero,
                // The show's art, never the episode's own still.
                imageFor: { show in
                    show.background ?? catalogMeta(for: show.metaID)?.background
                        ?? show.poster ?? catalogMeta(for: show.metaID)?.poster
                },
                heroItemFor: heroItem(from:),
                onDetails: { onSelect(heroItem(from: $0)) },
                onHide: { progressStore.dismissNextUp(metaID: $0.metaID) },
                onBackAtStart: onHomeBack
            )
        }
    }

    private func announcedEpisodes() -> [NTVUpcomingEpisode] {
        guard usesNTVLayout else { return [] }
        let now = Date()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ntvUpcomingFixture") {
            let names = ["Les Marées", "Hors saison", "Un titre de série volontairement très long",
                         "Grand Nord", "Onze heures", "Nuit blanche"]
            return names.indices.map { index in
                NTVUpcomingEpisode(show: WatchProgress(
                    id: "fixture.upcoming.\(index):2:\(index + 1)", metaID: "fixture.upcoming.\(index)", type: "series",
                    name: names[index], poster: nil, background: nil, logo: nil,
                    season: 2, episode: index + 1, episodeTitle: nil,
                    positionSeconds: 0, durationSeconds: 1, streamURL: nil,
                    updatedAt: Date(timeIntervalSince1970: 1_700_000_000)),
                    airDate: Calendar.current.startOfDay(for: now).addingTimeInterval(Double(index * 2 + 1) * 86_400 + 43_200))
            }
        }
        #endif
        guard homeCatalogSettings.showUnairedNextUp, upcomingProfile == progressStore.scopedProfileID else { return [] }
        return Array(upcomingEpisodes.filter {
            $0.airDate > now
                && !progressStore.dismissedNextUpShows.contains($0.id)
                && !trakt.droppedShowIDs.contains($0.id)
                && !NTVAnimeLibrary.shared.contains(viewModel.metaFor($0.show))
        }.prefix(10))
    }

    private var nextUpRefreshKey: String {
        // CHEAP. This is a `.task(id:)` key recomputed on every Home body
        // pass; it used to sort-and-join the full watch history (a ~100KB
        // string after a Trakt import) plus a full Continue Watching sort,
        // twice over per invalidation. An order-insensitive hash of the same
        // inputs changes exactly when they do, for a few microseconds.
        var watchedHash = 0, progressHash = 0, dismissedHash = 0
        for key in watched.items.keys { watchedHash ^= key.hashValue }
        for item in progressStore.continueWatching(sortMode: .recentlyWatched) {
            progressHash ^= item.id.hashValue &+ (Int(exactly: item.positionSeconds.rounded(.down)) ?? 0)
        }
        for show in progressStore.dismissedNextUpShows { dismissedHash ^= show.hashValue }
        // Dropped on Trakt frees a Next Up slot for another show, which only a
        // re-run can fill.
        for show in trakt.droppedShowIDs { dismissedHash ^= show.hashValue &* 31 }
        // Day bucket: an episode "becomes available" on its air DATE, which is
        // invisible to every store. Without this the row only recomputed when
        // something else changed, so a new episode that aired while the app sat
        // open (or overnight) stayed absent until the next launch.
        let dayBucket = Int(clockTick.timeIntervalSince1970 / 86_400)
        return "\(watchedHash)#\(progressHash)#\(homeCatalogSettings.showUnairedNextUp)"
            + "#\(dismissedHash)#\(dayBucket)#\(progressStore.scopedProfileID)#\(homeCatalogSettings.nextUpFromFurthestEpisode)"
            + "#\(upcomingAired)#\(usesNTVLayout)"
    }

    private func mergedContinueItems() -> [WatchProgress] {
        #if DEBUG
        // Wider than the screen, so the row really scrolls.
        if ProcessInfo.processInfo.arguments.contains("-ntvContinueRowFixture") {
            let names = ["Les Marées", "Le Dernier Phare", "Un titre de série volontairement très long", "Nuit blanche",
                         "Hors saison", "La Traversée", "Onze heures", "Grand Nord"]
            return names.indices.map { index in
                // Series and films in turn: two caption lines, then one.
                let series = index.isMultiple(of: 2)
                let season: Int? = series ? 1 : nil
                let episode: Int? = series ? index + 1 : nil
                let episodeTitle: String? = index == 0 ? "Le départ" : episode.map { "Episode \($0)" }
                return WatchProgress(id: "fixture.continue.\(index)", metaID: "fixture.continue.\(index)",
                    type: series ? "series" : "movie",
                    name: names[index], poster: nil, background: nil, logo: nil,
                    season: season, episode: episode, episodeTitle: episodeTitle,
                    positionSeconds: 600, durationSeconds: 6_000, streamURL: nil,
                    updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-ntvNewEpisodeFixture") {
            return [WatchProgress(id: "fixture.new:1:2", metaID: "fixture.new", type: "series",
                name: "Série de validation", poster: nil, background: nil, logo: nil,
                season: 1, episode: 2, episodeTitle: "Le prochain épisode",
                positionSeconds: 0, durationSeconds: 1, streamURL: nil,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000), newEpisodeCount: 1)]
        }
        #endif
        let sortMode = homeCatalogSettings.continueWatchingSortMode
        // By stamp, not by show: a row saved AFTER the judgement (the viewer
        // went back to that episode) is shown at once, without waiting for the
        // refresh to re-judge it.
        let active = progressStore.continueWatching(sortMode: sortMode)
            .filter { !supersededContinueRows.contains(Self.continueRowStamp($0)) && !NTVAnimeLibrary.shared.contains(viewModel.metaFor($0)) }
        let activeMetaIDs = Set(active.map(\.metaID))
        // Also filtered here, not only in the async refresh: `removeShow` on a
        // synthesised card has no progress rows to delete, so the card would sit
        // on screen until the refresh re-ran — and that does up to twenty
        // sequential metadata fetches first.
        let additions = nextUpContinueItems.filter {
            !activeMetaIDs.contains($0.metaID)
                && !NTVAnimeLibrary.shared.contains(viewModel.metaFor($0))
                && !progressStore.dismissedNextUpShows.contains($0.metaID)
                && !trakt.droppedShowIDs.contains($0.metaID)
        }
        // Synthesised Next Up rows already carry their count; stamp real progress rows too.
        let stamped = active.map { row -> WatchProgress in
            var copy = row
            let status = episodeReleaseStatuses[row.metaID] ?? .none
            copy.newEpisodeCount = status.count
            copy.newSeasonNumber = status.newSeason
            return copy
        }
        // Next Up cards take their place by recency — each is dated by the
        // show's last watched episode — instead of queueing behind every
        // in-progress row. Appended, a show whose episode had just been
        // finished sat after the show watched the day before, so leaving the
        // player put the PREVIOUS show at the front. The reference Nuvio client
        // sorts the two kinds together the same way.
        return Self.continueOrder(stamped + additions, sortMode: sortMode)
    }

    /// `ProgressStore.continueWatching(sortMode:)`'s ordering, applied to the
    /// row once Next Up cards have joined it: newest first on (timestamp, id),
    /// and for Streaming style the mid-episode titles ahead of the rest.
    private nonisolated static func continueOrder(
        _ rows: [WatchProgress], sortMode: ContinueWatchingSortMode
    ) -> [WatchProgress] {
        let byRecency = rows.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
        switch sortMode {
        case .recentlyWatched:
            return byRecency
        case .streamingStyle:
            return byRecency.filter { $0.fraction >= 0.02 } + byRecency.filter { $0.fraction < 0.02 }
        }
    }

    /// Identifies one version of a row: its key and when it was written.
    private nonisolated static func continueRowStamp(_ row: WatchProgress) -> String {
        "\(row.id)|\(row.updatedAt.timeIntervalSinceReferenceDate)"
    }

    /// The Continue Watching rows the viewer has moved PAST: an episode at or
    /// after the row's own was marked watched after the row was last written.
    ///
    /// The row keeps one card per show — its newest unfinished episode — and a
    /// finished episode's row is retired. So finishing S2E2 handed the card to
    /// whatever older row the show still had, S2E1 at twenty seconds or S1E3
    /// half-watched weeks ago, and Continue Watching went BACK instead of on to
    /// S2E3; the furthest-episode rule never ran, because a show with any
    /// unfinished row gets no Next Up card. A row newer than every such mark is
    /// the viewer going back to it on purpose, and stays.
    private nonisolated static func supersededContinueRows(
        _ rows: [WatchProgress], watched: [WatchedItem]
    ) -> Set<String> {
        let episodic = rows.filter { $0.season != nil && $0.episode != nil }
        guard !episodic.isEmpty else { return [] }
        let shows = Set(episodic.map(\.metaID))
        var marks: [String: [(season: Int, episode: Int, at: Date)]] = [:]
        for item in watched where shows.contains(item.contentID) {
            guard let season = item.season, let episode = item.episode else { continue }
            marks[item.contentID, default: []].append((season, episode, item.watchedAt))
        }
        var superseded: Set<String> = []
        for row in episodic {
            guard let season = row.season, let episode = row.episode,
                  let showMarks = marks[row.metaID] else { continue }
            if showMarks.contains(where: { ($0.season, $0.episode) >= (season, episode) && $0.at > row.updatedAt }) {
                superseded.insert(continueRowStamp(row))
            }
        }
        return superseded
    }

    /// One show this pass needs metadata for.
    ///
    /// Two kinds, fetched together in a single bounded pass: shows that are
    /// ALREADY in Continue Watching (metadata is needed only to count their
    /// new episodes) and shows the viewer has watched but has no progress row
    /// for (which additionally get a synthesised Next Up card).
    private struct NextUpTarget {
        let contentID: String
        let contentType: String
        let lastWatchedAt: Date
        let wantsCard: Bool
    }

    private func refreshNextUpContinueItems() async {
        let requestKey = nextUpRefreshKey
        let allActiveRows = progressStore.continueWatching(sortMode: homeCatalogSettings.continueWatchingSortMode)
        let superseded = Self.supersededContinueRows(allActiveRows, watched: Array(watched.items.values))
        // Published before any fetch below. A stale row that stayed up while
        // up to twenty shows' metadata loaded WAS the wrong-episode card; for
        // that moment the show simply has no card until its Next Up is ready.
        if superseded != supersededContinueRows { supersededContinueRows = superseded }
        // A superseded show counts as having no progress row, so it gets a
        // synthesised Next Up card like any other watched show.
        let activeRows = allActiveRows.filter { !superseded.contains(Self.continueRowStamp($0)) }
        let activeMetaIDs = Set(activeRows.map(\.metaID))
        // Series already on the row. No card is synthesised for these — they
        // have a real progress row — but they still need their episode list so
        // the "+N new episodes" badge can be computed for them.
        let activeSeries = activeRows
            .filter { $0.season != nil && ($0.type == "series" || $0.type == "tv") }
            .prefix(20)
            .map { NextUpTarget(contentID: $0.metaID, contentType: $0.type,
                                lastWatchedAt: $0.updatedAt, wantsCard: false) }

        let watchedSeries = watched.items.values
            .filter { ($0.contentType == "series" || $0.contentType == "tv") && $0.season != nil && $0.episode != nil }
            .sorted { $0.watchedAt > $1.watchedAt }
            .deduplicatedByContentID()
            .filter { !activeMetaIDs.contains($0.contentID) }
            // Removed from Continue Watching means removed, including the
            // synthesised suggestion that would otherwise replace the card.
            .filter { !progressStore.dismissedNextUpShows.contains($0.contentID) }
            // Dropped on Trakt ("Stop watching"): official Nuvio keeps these
            // out of Next Up too. The set holds every id form of each show.
            .filter { !trakt.droppedShowIDs.contains($0.contentID) }
            // 32 shows, official Nuvio's `CW_MAX_NEXT_UP_LOOKUPS`. Fetched
            // bounded-concurrent below, so this costs time, not a burst.
            .prefix(32)
            .map { NextUpTarget(contentID: $0.contentID, contentType: $0.contentType,
                                lastWatchedAt: $0.watchedAt, wantsCard: true) }

        let targets = activeSeries + watchedSeries
        // The last known announcements of these shows, until the fetch answers.
        let profile = progressStore.scopedProfileID
        let followed = Set(targets.map(\.contentID))
        let announced = (upcomingProfile == profile ? upcomingEpisodes : NTVUpcomingEpisode.saved(profile: profile))
            .filter { followed.contains($0.id) }
        if upcomingProfile != profile { upcomingProfile = profile }
        if upcomingEpisodes != announced { upcomingEpisodes = announced }
        // When the viewer first STARTED each show, and how far they have got.
        // Built once, off the per-show loop, from data that already syncs
        // everywhere (see `startedWatchingByShow`).
        let startedAt = startedWatchingByShow()
        let reached = reachedEpisodesByShow()

        // Bounded-concurrent, not serial. These are full-series metadata
        // responses — among the largest payloads in the app — and fetching up to
        // twenty of them one after another meant ten to twenty seconds on a cold
        // cache before a single Next Up card appeared. `boundedConcurrentMap`
        // preserves order, and the result is re-sorted below anyway.
        let fetched = await boundedConcurrentMap(
            targets, limit: AddonSweepLimits.catalogs
        ) { target -> (meta: MetaItem, target: NextUpTarget)? in
            guard let addon = addonManager.metaAddon(for: target.contentType, id: target.contentID),
                  let meta = try? await StremioAPI.meta(
                      addon: addon, type: target.contentType, id: target.contentID
                  )
            else { return nil }
            return (meta, target)
        }
        // The episode walking below is pure computation over the fetched
        // metas — up to 40 FULL series' episode lists, each walked several
        // times with per-episode date parses. Snapshot what it needs from the
        // main-actor stores (cheap: a key set and two bools), then run it
        // detached; only the publish hops back. On an A8 this loop used to be
        // hundreds of milliseconds ON the main actor at every launch and
        // after every watched/progress mutation.
        let watchedKeys = Set(watched.items.keys)
        // nTV announces an unaired episode in its own row: Continue Watching
        // keeps only what can be played.
        let announces = usesNTVLayout
        let showUnaired = homeCatalogSettings.showUnairedNextUp && !announces
        let fromFurthest = homeCatalogSettings.nextUpFromFurthestEpisode
        let entries = fetched.compactMap { $0 }
        let work = Task.detached(priority: .userInitiated) {
            var rows: [WatchProgress] = []
            var statuses: [String: NTVEpisodeReleaseStatus] = [:]
            var upcoming: [NTVUpcomingEpisode] = []
            for entry in entries {
                if Task.isCancelled { break }
                // Keyed by the CANONICAL id the watch/progress stores use, not
                // the id the meta addon echoed back — a fallback meta addon can
                // answer with its own scheme (tvdb:, anidb:…), and rows/badges
                // keyed by that never matched the stores (badge missing) and
                // resumed into a sources page no stream addon claims.
                let contentID = entry.target.contentID
                let episodes = entry.meta.playbackSeasons.flatMap { entry.meta.episodesIncludingLinkedSpecials(season: $0) }
                let status = NTVEpisodeReleaseStatus.resolve(episodes: episodes, startedAt: startedAt[contentID],
                    reached: reached[contentID] ?? [], now: Date())
                statuses[contentID] = status
                if announces, let next = NTVUpcomingEpisode.next(in: episodes, now: Date(), isWatched: {
                    watchedKeys.contains(WatchedItem.key(contentID: contentID, season: $0.season ?? 0, episode: $0.episode))
                }) {
                    upcoming.append(NTVUpcomingEpisode(
                        show: Self.nextUpProgress(meta: entry.meta, contentID: contentID, episode: next.episode,
                                                  lastWatchedAt: entry.target.lastWatchedAt, status: .none),
                        airDate: next.airDate))
                }
                guard entry.target.wantsCard,
                      let next = Self.nextUpEpisode(in: entry.meta, contentID: contentID,
                                                    watchedKeys: watchedKeys,
                                                    showUnaired: showUnaired,
                                                    fromFurthest: fromFurthest) else { continue }
                rows.append(Self.nextUpProgress(meta: entry.meta, contentID: contentID, episode: next,
                                                lastWatchedAt: entry.target.lastWatchedAt,
                                                status: status))
            }
            return (rows, statuses, upcoming)
        }
        let (rows, statuses, upcoming) = await withTaskCancellationHandler {
            await work.value
        } onCancel: { work.cancel() }
        guard !Task.isCancelled, requestKey == nextUpRefreshKey else { return }
        if nextUpContinueItems != rows { nextUpContinueItems = rows }
        if episodeReleaseStatuses != statuses { episodeReleaseStatuses = statuses }
        guard announces else { return }
        // A show whose metadata did not answer keeps its last announcement.
        let answered = Set(entries.map(\.target.contentID))
        let merged = (upcoming + announced.filter { !answered.contains($0.id) })
            .sorted { ($0.airDate, $0.id) < ($1.airDate, $1.id) }
        guard merged != announced else { return }
        upcomingEpisodes = merged
        NTVUpcomingEpisode.save(merged, profile: profile)
    }

    /// metaID → when this viewer first watched anything of that title.
    ///
    /// Derived rather than stored, from the two things that already sync
    /// everywhere: watch history (account, Trakt, SIMKL, Stremio) and stored
    /// playback positions. That is what makes the badge agree across devices
    /// without a new synced field — and it means an imported Trakt history,
    /// which carries each episode's ORIGINAL watch time, gives the true start
    /// date rather than the import date.
    private func startedWatchingByShow() -> [String: Date] {
        var out: [String: Date] = [:]
        for item in watched.items.values {
            if let existing = out[item.contentID], existing <= item.watchedAt { continue }
            out[item.contentID] = item.watchedAt
        }
        for row in progressStore.items.values {
            if let existing = out[row.metaID], existing <= row.updatedAt { continue }
            out[row.metaID] = row.updatedAt
        }
        return out
    }

    /// metaID → every episode the viewer has reached, watched or merely
    /// started. "Reached" deliberately includes a part-watched episode: the
    /// one you are in the middle of is not something you are behind on.
    ///
    /// A SET rather than a single furthest point, because the furthest point
    /// has to be resolved against AIR DATES, which only the metadata knows —
    /// see `newEpisodeCount`.
    private func reachedEpisodesByShow() -> [String: Set<SeasonEpisode>] {
        var out: [String: Set<SeasonEpisode>] = [:]
        func offer(_ id: String, _ season: Int?, _ episode: Int?) {
            guard let season, let episode else { return }
            out[id, default: []].insert(SeasonEpisode(season: season, episode: episode))
        }
        for item in watched.items.values { offer(item.contentID, item.season, item.episode) }
        for row in progressStore.items.values { offer(row.metaID, row.season, row.episode) }
        return out
    }

    private nonisolated static func nextUpEpisode(in meta: MetaItem, contentID: String,
                                                  watchedKeys: Set<String>,
                                                  showUnaired: Bool,
                                                  fromFurthest: Bool) -> MetaVideo? {
        let all = meta.playbackSeasons.flatMap { meta.episodesIncludingLinkedSpecials(season: $0) }
        guard !all.isEmpty else { return nil }

        func isWatched(_ episode: MetaVideo) -> Bool {
            // The canonical store id, not `meta.id` — a fallback meta addon
            // can echo its own id scheme, and history is not keyed by that.
            // (`watchedKeys` is a snapshot of the watched store's keys, taken
            // on the main actor by the caller.)
            watchedKeys.contains(WatchedItem.key(contentID: contentID,
                                                 season: episode.season ?? 0,
                                                 episode: episode.episode))
        }
        // "Show unaired Next Up" was in this row's refresh key but never in the
        // selection, so Home offered an episode airing next week — with no
        // streams behind it — while Detail's Play button, which does honour the
        // setting, offered something watchable for the very same show.
        func isEligible(_ episode: MetaVideo) -> Bool {
            showUnaired || episode.hasAired
        }

        if fromFurthest,
           let furthestIndex = all.lastIndex(where: isWatched),
           furthestIndex + 1 < all.endIndex {
            return all[(furthestIndex + 1)...].first(where: isEligible)
        }

        return all.first { !isWatched($0) && isEligible($0) }
    }

    private nonisolated static func nextUpProgress(meta: MetaItem, contentID: String, episode: MetaVideo,
                                                   lastWatchedAt: Date, status: NTVEpisodeReleaseStatus) -> WatchProgress {
        // The canonical show id + a canonical episode key under it. Using the
        // addon-echoed `meta.id`/`episode.id` made the synthesised row an
        // identity no other store row (or stream addon) matched. Only tt ids
        // take the `show:season:episode` form — exotic schemes (kitsu: …)
        // shape their episode ids differently, so keep theirs.
        var episodeID = episode.id
        if contentID.hasPrefix("tt"), let s = episode.season, let e = episode.episode {
            episodeID = "\(contentID):\(s):\(e)"
        }
        // A Next Up episode that has AIRED since the viewer last watched the
        // show is newly available and belongs near the top; one that had
        // already aired before their last watch is just the next back-catalogue
        // episode and keeps the show's own recency. Stamping with the air date
        // (stable across refreshes, unlike `Date()`) floats the new episode up
        // through `continueOrder`'s recency sort without reordering everything
        // on every pass.
        let lastWatched = lastWatchedAt
        var availableAt = lastWatched
        if let aired = episode.airedDate, aired > lastWatched, aired <= Date() {
            availableAt = aired
        }
        return WatchProgress(
            id: episodeID,
            metaID: contentID,
            type: "series",
            name: meta.name,
            poster: meta.poster,
            background: meta.background,
            logo: meta.logo,
            season: episode.season,
            episode: episode.episode,
            episodeTitle: episode.title,
            episodeThumbnail: episode.thumbnail,
            positionSeconds: 0,
            durationSeconds: 1,
            streamURL: nil,
            updatedAt: availableAt,
            newEpisodeCount: status.count,
            newSeasonNumber: status.newSeason
        )
    }

    // MARK: Rows

    /// Row header with a focusable "See All" affordance when the catalog can
    /// be paginated.
    @ViewBuilder
    private func catalogHeader(_ row: HomeRow) -> some View {
        HStack(alignment: .firstTextBaseline) {
            RowHeader(title: row.title)
                .ntvSeasonalDecor(.row)
            if let addon = row.addon, let catalog = row.catalog {
                Spacer()
                Button {
                    onSeeAll(addon, catalog, row.title)
                } label: {
                    SeeAllLabel()
                }
                .buttonStyle(PlainCardButtonStyle())
                .pageInset(.trailing)
            }
        }
    }

    /// Modern view can show landscape cards instead of portrait posters (APK's
    /// "Landscape Posters" toggle).
    private var useLandscape: Bool {
        layout == .modern && homeCatalogSettings.landscapePosters
    }

    // Thin wrapper — the row lives in its own view (HomePosterRow) so it can
    // own local @FocusState for the Back-to-start-of-row behavior without
    // re-rendering all of Home on every focus move.
    private func horizontalRow(_ row: HomeRow) -> some View {
        HomePosterRow(
            row: row,
            useLandscape: useLandscape,
            hero: hero,
            onSelect: onSelect,
            onPlayManually: onPlayManually,
            onSeeAll: onSeeAll,
            onBackAtStart: onHomeBack,
            resetsRowEntry: usesNTVLayout
        )
    }

    private func posterGrid(_ row: HomeRow) -> some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.md) {
            catalogHeader(row)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: homeCatalogSettings.posterSize.posterWidth,
                                             maximum: homeCatalogSettings.posterSize.posterWidth),
                                   spacing: OrivioSpacing.lg, alignment: .top)],
                alignment: .leading,
                spacing: OrivioSpacing.xl
            ) {
                ForEach(row.items) { item in
                    // Grid shows no billboard, so it deliberately does NOT
                    // drive the hero — that per-focus enrich fetch was firing
                    // a network request on every D-pad move and is what made
                    // grid navigation lag.
                    GridPosterCell(
                        item: item,
                        captionWidth: homeCatalogSettings.posterSize.posterWidth,
                        onSelect: onSelect,
                        onPlayManually: onPlayManually
                    )
                }
            }
            .pageInset()
            .padding(.vertical, OrivioSpacing.md)
            // No .focusSection() — a LazyVGrid already preserves the column on
            // vertical moves, and the section wrapper made cross-grid moves
            // re-home to a center poster ("focus goes to the middle").
        }
    }

    private func continueSubtitle(_ progress: WatchProgress, hidesTitle: Bool) -> String? {
        if let season = progress.season, let episode = progress.episode {
            var line = "S\(season):E\(episode)"
            // A next-up card (not started) is the episode most likely to spoil.
            let protected = NTVSpoilerGuard.isProtected(enabled: hidesTitle, watched: false, progress: progress.fraction)
            if let title = NTVSpoilerGuard.properTitle(progress.episodeTitle, episode: episode, protected: protected) { line += " · \(title)" }
            return line
        }
        return nil
    }

    /// Continue Watching card art: the episode still when enabled and present,
    /// otherwise the show backdrop/poster.
    private func continueImage(_ progress: WatchProgress) -> String? {
        if homeCatalogSettings.useEpisodeThumbnailsInCw, let thumb = progress.episodeThumbnail, !thumb.isEmpty {
            return thumb
        }
        return progress.background ?? progress.poster ?? catalogMeta(for: progress.metaID)?.background ?? catalogMeta(for: progress.metaID)?.poster
    }

    /// A hero-bar item for a Continue Watching entry. Progress rows only carry
    /// name/art, so prefer the full MetaItem when the title is also in a
    /// loaded catalog row (description, genres, rating…).
    private func heroItem(from progress: WatchProgress) -> MetaItem {
        if let match = catalogMeta(for: progress.metaID) { return match }
        return MetaItem(
            id: progress.metaID, type: progress.type, name: progress.name,
            poster: progress.poster, background: progress.background, logo: progress.logo
        )
    }

    private func catalogMeta(for id: String) -> MetaItem? {
        // O(1) via the index the view model already maintains — this is called
        // twice per Continue Watching card image and once per card on every
        // focus step, so the old linear scan of every row × item showed up as
        // per-keypress cost on the A8/A10X.
        viewModel.itemIndex[id]
    }
}

/// A visibility snapshot changes with content, filters, classification and
/// expiry, not with every arrow press. A currently focused unavailable item
/// stays in its original position until focus leaves, matching the old policy.
struct NTVPosterVisibility {
    private let available: [MetaItem]
    private let availableIDs: Set<String>
    private let hidden: [String: (item: MetaItem, insertion: Int)]
    let nextRefresh: Date?

    init(items: [MetaItem], hideUnreleased: Bool, hideUnavailable: Bool,
         unavailableUntil: [String: Date], now: Date, isAnime: (MetaItem) -> Bool) {
        var available: [MetaItem] = [], ids: Set<String> = []
        var hidden: [String: (item: MetaItem, insertion: Int)] = [:]
        var refresh: Date?
        func reconsider(at date: Date?) {
            guard let date, date > now else { return }
            refresh = min(refresh ?? date, date)
        }
        for item in items {
            guard !isAnime(item) else { continue }
            if hideUnreleased && item.isUnreleased(at: now) {
                reconsider(at: Self.releaseTransition(item))
                continue
            }
            if hideUnavailable, let until = unavailableUntil[item.id], until > now {
                hidden[item.id] = (item, available.count)
                reconsider(at: until)
                continue
            }
            available.append(item); ids.insert(item.id)
        }
        self.available = available; availableIDs = ids; self.hidden = hidden; nextRefresh = refresh
    }

    func items(keeping focusedID: String?) -> [MetaItem] {
        guard let focusedID, !availableIDs.contains(focusedID), let pinned = hidden[focusedID] else { return available }
        var result = available
        result.insert(pinned.item, at: pinned.insertion)
        return result
    }

    private static func releaseTransition(_ item: MetaItem) -> Date? {
        if let released = item.released, let date = ReleaseDateParser.parse(released) { return date }
        guard let info = item.releaseInfo, !info.isEmpty else { return nil }
        if info.count >= 10, let date = ReleaseDateParser.ymdGMT.date(from: String(info.prefix(10))) { return date }
        let start = info.prefix { $0 != "-" && $0 != "–" && $0 != "—" }
        guard let year = Int(start), year > 1800 else { return nil }
        return Calendar.current.date(from: DateComponents(year: year, month: 1, day: 1))
    }
}

/// Input-driven filtering is outside the view that owns per-arrow FocusState.
/// The inner row keeps the existing item IDs, remote handlers and layout.
struct HomePosterRow: View {
    @EnvironmentObject private var homeCatalogSettings: HomeCatalogSettingsStore
    @EnvironmentObject private var profiles: ProfileStore
    @ObservedObject private var animeLibrary = NTVAnimeLibrary.shared
    @State private var unavailableUntil: [String: Date] = [:]
    @State private var filterClock = Date()
    let row: HomeRow
    let useLandscape: Bool
    let hero: HeroFocus
    let onSelect: (MetaItem) -> Void
    let onPlayManually: (MetaItem, MetaVideo?) -> Void
    let onSeeAll: (InstalledAddon, ManifestCatalog, String) -> Void
    let onBackAtStart: () -> Void
    var accessibilityPrefix = "ntv.home.poster"
    var restoreItemID: String? = nil
    var onVerticalMove: ((MoveCommandDirection) -> Void)? = nil
    var focusFirstRequest: ContentFocusRouter.EntryRequest? = nil
    var restoreFocusRequest: ContentFocusRouter.EntryRequest? = nil
    var onLeftAtStart: (() -> Void)? = nil
    var onFirstVisibleChange: ((String?) -> Void)? = nil
    var focusFirstScroll = true
    var resetsRowEntry = false

    var body: some View {
        let _ = NTVRenderProbe.evaluated(.posterContainer)
        let now = max(filterClock, Date()), profile = profiles.activeProfileID
        let visibility = NTVRenderProbe.measure(.posterEligibility) {
            NTVPosterVisibility(items: row.items, hideUnreleased: homeCatalogSettings.hideUnreleasedContent,
                hideUnavailable: homeCatalogSettings.hideUnavailableSources, unavailableUntil: unavailableUntil,
                now: now, isAnime: { animeLibrary.contains($0, profile: profile) })
        }
        HomePosterRowContent(unavailableUntil: $unavailableUntil,
            row: row, useLandscape: useLandscape, hero: hero, onSelect: onSelect,
            onPlayManually: onPlayManually, onSeeAll: onSeeAll, onBackAtStart: onBackAtStart,
            accessibilityPrefix: accessibilityPrefix, restoreItemID: restoreItemID, onVerticalMove: onVerticalMove,
            focusFirstRequest: focusFirstRequest, restoreFocusRequest: restoreFocusRequest,
            onLeftAtStart: onLeftAtStart, onFirstVisibleChange: onFirstVisibleChange,
            focusFirstScroll: focusFirstScroll, resetsRowEntry: resetsRowEntry, visibility: visibility)
        .task(id: visibility.nextRefresh) {
            guard let deadline = visibility.nextRefresh else { return }
            // Addon dates are external input. Never convert an arbitrarily
            // distant timestamp into an overflowing Duration; long waits are
            // checked at most once a day and remain cancellation-aware.
            while deadline > Date() {
                let remaining = deadline.timeIntervalSinceNow
                guard remaining.isFinite else { return }
                do { try await Task.sleep(for: .seconds(min(max(0, remaining), 86_400))) } catch { return }
                guard !Task.isCancelled else { return }
            }
            guard !Task.isCancelled else { return }
            filterClock = max(Date(), deadline)
        }
        .onChange(of: profiles.activeProfileID) { _, _ in
            unavailableUntil = [:]
            filterClock = Date()
        }
    }
}

private struct HomePosterRowContent: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var homeCatalogSettings: HomeCatalogSettingsStore
    @Binding var unavailableUntil: [String: Date]
    let row: HomeRow
    let useLandscape: Bool
    let hero: HeroFocus
    let onSelect: (MetaItem) -> Void
    let onPlayManually: (MetaItem, MetaVideo?) -> Void
    let onSeeAll: (InstalledAddon, ManifestCatalog, String) -> Void
    let onBackAtStart: () -> Void

    var accessibilityPrefix = "ntv.home.poster"
    var restoreItemID: String? = nil
    var onVerticalMove: ((MoveCommandDirection) -> Void)? = nil
    var focusFirstRequest: ContentFocusRouter.EntryRequest? = nil
    var restoreFocusRequest: ContentFocusRouter.EntryRequest? = nil
    var onLeftAtStart: (() -> Void)? = nil
    var onFirstVisibleChange: ((String?) -> Void)? = nil
    var focusFirstScroll = true
    var resetsRowEntry = false
    let visibility: NTVPosterVisibility

    @FocusState private var focusedID: String?
    @FocusState private var emptyRowFocused: Bool
    @FocusState private var seeAllFocused: Bool
    @State private var actualFocusedID: String?

    private var displayedItems: [MetaItem] {
        visibility.items(keeping: focusedID)
    }

    var body: some View {
        let _ = NTVRenderProbe.evaluated(.posterRow)
        let visible = displayedItems
        VStack(alignment: .leading, spacing: OrivioSpacing.md) {
            header
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    // Keep neighbouring nTV posters clear of the raised native focus platter.
                    LazyHStack(alignment: .top, spacing: theme.palette.id == NTVDesign.palette.id
                               ? OrivioSpacing.xxl : OrivioSpacing.lg) {
                        if visible.isEmpty, let onLeftAtStart {
                            VStack(alignment: .leading, spacing: 18) {
                                Text("Aucun titre correspondant aux filtres.")
                                    .font(.system(size: 29))
                                    .foregroundStyle(theme.palette.textSecondary)
                                Button(action: onLeftAtStart) {
                                    Label("Catégories", systemImage: "line.3.horizontal.decrease")
                                }
                                .buttonStyle(NTVActionButtonStyle())
                                .focused($emptyRowFocused)
                                .accessibilityIdentifier("ntv.catalog.filteredEmpty.\(row.id)")
                                .modifier(CatalogRowMovementObserver(
                                    enabled: resetsRowEntry || onVerticalMove != nil,
                                    rowID: row.id, onVerticalMove: onVerticalMove))
                            }
                            .frame(minHeight: homeCatalogSettings.posterSize.posterWidth * 1.5, alignment: .topLeading)
                        }
                        ForEach(visible) { item in
                            // Equatable cell: a focus step writes the row's
                            // @FocusState, which re-runs THIS row body — with
                            // plain cells every materialized card re-built its
                            // Button/card/caption tree per step. The == gate
                            // (item + layout inputs) lets SwiftUI skip every
                            // unchanged cell body, so a step re-renders nothing
                            // but the two cards whose focus visuals actually
                            // change (they invalidate via \.isFocused, which
                            // bypasses ==). The shared focus binding belongs
                            // to the actual button, rather than its caption stack.
                            HomePosterCell(
                                item: item,
                                useLandscape: useLandscape,
                                captionWidth: useLandscape ? 340 : homeCatalogSettings.posterSize.posterWidth,
                                showLabel: homeCatalogSettings.showPosterLabels,
                                cornerRadius: CGFloat(homeCatalogSettings.posterCornerRadius),
                                hero: hero,
                                onSelect: onSelect,
                                onPlayManually: onPlayManually,
                                accessibilityPrefix: accessibilityPrefix,
                                rowID: row.id, onVerticalMove: onVerticalMove,
                                tracksMovement: resetsRowEntry,
                                focusBinding: $focusedID,
                                onFocusChanged: { id, focused in
                                    if focused { actualFocusedID = id }
                                    else if actualFocusedID == id { actualFocusedID = nil }
                                }
                            )
                            // Scroll target for the Back-to-start jump.
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, theme.palette.id == NTVDesign.palette.id
                             ? 0 : OrivioSpacing.huge)
                    .padding(.vertical, OrivioSpacing.lg)
                }
                // Keep the focus-lift margin when scrollTo aligns the first poster.
                .contentMargins(.horizontal, theme.palette.id == NTVDesign.palette.id
                                ? NTVViewport.horizontalInset : nil, for: .scrollContent)
                .scrollClipDisabled()
                .modifier(HomeRowDefaultFocus(enabled: resetsRowEntry,
                    binding: $focusedID, firstID: displayedItems.first?.id))
                // No .focusSection() here: it blocks the card's long-press hold
                // menu on tvOS (verified). Full poster rows never get skipped on
                // vertical moves anyway (there's always a card under any column),
                // so the "never skip" fix only needs the SPARSE rows (collections).
                // Back: jump to the first card if scrolled in; on the first
                // card, bubble up (sidebar / tab bar).
                .onExitCommand { backToStart(proxy) }
                .onReceive(NotificationCenter.default.publisher(
                    for: UIFocusSystem.movementDidFailNotification)) { note in
                    // A move command also fires when UIKit successfully moves
                    // second -> first. Only a failed LEFT is the extra press
                    // at the boundary, after the first poster already has focus.
                    guard focusedID != nil || emptyRowFocused,
                          let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                            as? UIFocusUpdateContext else { return }
                    if context.focusHeading == .left,
                       emptyRowFocused || focusedID == displayedItems.first?.id {
                        onLeftAtStart?()
                    }
                }
                // Coming back out of the rail lands on THIS row's first card
                // when this was the row the viewer left (ContentFocusRouter).
                // Re-registered whenever the first card CHANGES, not just on
                // appear: the handler captures the id, and Home rows are
                // replaced in place by refreshes and sync pulls — a stale
                // handler scrolled to a card that no longer exists and its
                // focus write was silently dropped.
                .onAppear { registerRowHandler(proxy); onFirstVisibleChange?(displayedItems.first?.id) }
                .onChange(of: visible.first?.id) { _, first in
                    registerRowHandler(proxy); onFirstVisibleChange?(first)
                }
                .onDisappear { ContentFocusRouter.shared.unregister(row.id) }
                .onChange(of: actualFocusedID) { old, new in
                    let router = ContentFocusRouter.shared
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-ntvRowLayoutFixture") {
                        NSLog("[FocusTrace] home observed row=%@ item=%@ requested=%@ previousRow=%@",
                              row.id, new ?? "nil", focusedID ?? "nil", router.lastRowID ?? "nil")
                    }
                    #endif
                    guard let new else { return }
                    #if DEBUG
                    NTVRailProbeFixture.posterFocused()
                    #endif
                    let enteredRow = startsRowEntry(previousItem: old)
                    ContentFocusRouter.shared.noteFocused(row: row.id)
                    guard enteredRow, let first = displayedItems.first?.id, first != new else { return }
                    // Normalize in this update, rather than scheduling an
                    // unowned next-turn jump that can outlive a quick Up/Down.
                    // The router owns/cancels retries while lazy cards mount.
                    ContentFocusRouter.shared.land(in: row.id, prepare: {
                        // Mounted lazy posters can still sit outside the visible shelf.
                        proxy.scrollTo(first, anchor: .leading)
                    }, assign: { focusedID = first }, landed: { actualFocusedID == first },
                       focusToken: resetsRowEntry ? nil : { actualFocusedID })
                }
                .onChange(of: emptyRowFocused) { _, focused in
                    if focused { ContentFocusRouter.shared.noteFocused(row: row.id) }
                }
                .onChange(of: seeAllFocused) { _, focused in
                    guard focused else { return }
                    let router = ContentFocusRouter.shared
                    let enteredRow = startsRowEntry(previousItem: nil)
                    ContentFocusRouter.shared.noteFocused(row: row.id)
                    guard enteredRow, let first = displayedItems.first?.id else { return }
                    // At a far-right column UIKit can enter the NEXT shelf via
                    // its See All header, before any poster receives focus.
                    // Treat that as a row entry too; otherwise poster-only
                    // normalization never runs and Down strands focus here.
                    ContentFocusRouter.shared.land(in: row.id, prepare: {
                        proxy.scrollTo(first, anchor: .leading)
                    }, assign: { focusedID = first }, landed: { actualFocusedID == first },
                       focusToken: resetsRowEntry ? nil : { actualFocusedID })
                }
                .task(id: focusFirstRequest) {
                    guard let focusFirstRequest,
                          ContentFocusRouter.shared.consumeEntry(focusFirstRequest) else { return }
                    guard let first = displayedItems.first?.id else {
                        // A filtered-out row lands on its Categories action with
                        // the same retries as a poster: a single write made
                        // while the page is still gliding can be dropped.
                        if onLeftAtStart != nil {
                            ContentFocusRouter.shared.land(in: row.id, kind: focusFirstRequest.kind,
                                assign: { emptyRowFocused = true }, landed: { emptyRowFocused })
                        }
                        return
                    }
                    // This task belongs to ONE catalog move. A newer move, a
                    // detail push or disappearance cancels it; no detached
                    // router retry may drag focus back to an obsolete row.
                    ContentFocusRouter.shared.land(in: row.id, kind: focusFirstRequest.kind, prepare: {
                        if focusFirstScroll { proxy.scrollTo(first, anchor: .leading) }
                    }, assign: { focusedID = first }, landed: { actualFocusedID == first },
                       focusToken: resetsRowEntry ? nil : { actualFocusedID })
                }
                .task(id: restoreFocusRequest) {
                    guard let request = restoreFocusRequest else { return }
                    guard let target = restoreItemID, displayedItems.contains(where: { $0.id == target }) else {
                        ContentFocusRouter.shared.cancelEntry(request)
                        return
                    }
                    // Allow the pop transition to mount this row before a focus
                    // write. Reuse its loaded data and scroll only this shelf.
                    do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                    guard !Task.isCancelled, ContentFocusRouter.shared.consumeEntry(request) else { return }
                    ContentFocusRouter.shared.land(in: row.id, prepare: {
                        proxy.scrollTo(target, anchor: .center)
                    }, assign: { focusedID = target }, landed: { actualFocusedID == target },
                       focusToken: resetsRowEntry ? nil : { actualFocusedID })
                }
            }
        }
        .background {
            if homeCatalogSettings.hideUnavailableSources {
                NTVAvailabilityObserver(items: row.items, focusedID: focusedID,
                    hideUpcoming: homeCatalogSettings.hideUnreleasedContent, unavailableUntil: $unavailableUntil)
            }
        }
    }

    private func startsRowEntry(previousItem: String?) -> Bool {
        let router = ContentFocusRouter.shared
        guard !router.hasPendingRestoration, router.movingToRowID == nil,
              !router.isLanding(in: row.id) else { return false }
        if resetsRowEntry {
            return router.lastRowID != nil && router.lastRowID != row.id
        }
        return onVerticalMove != nil && ContentFocusRouter.startsCatalogRow(
            previousItem: previousItem, previousRow: router.lastRowID, currentRow: row.id,
            restorationItem: router.isPendingEntry(restoreFocusRequest) ? restoreItemID : nil)
    }

    private func registerRowHandler(_ proxy: ScrollViewProxy) {
        let firstID = displayedItems.first?.id
        ContentFocusRouter.shared.register(row.id) {
            guard let first = firstID else {
                guard onLeftAtStart != nil else { return false }
                ContentFocusRouter.shared.land(in: row.id,
                    assign: { emptyRowFocused = true }, landed: { emptyRowFocused })
                return true
            }
            // Retry until the card actually holds focus: deep in the row the
            // first card is unloaded, and it takes the scroll a few ticks to
            // materialize it on the slower boxes.
            ContentFocusRouter.shared.land(in: row.id, prepare: {
                ContentFocusRouter.scrollRow { proxy.scrollTo(first, anchor: .leading) }
            }, assign: { focusedID = first }, landed: { actualFocusedID == first },
               focusToken: resetsRowEntry ? nil : { actualFocusedID })
            return true
        }
    }

    /// Back: if scrolled into the row, scroll back to the first card AND focus
    /// it. The scroll is essential — a `LazyHStack` unloads off-screen cards, so
    /// when you're deep in the row the first card doesn't exist yet and setting
    /// focus alone fails (the "doesn't work far into the row" bug). Scrolling it
    /// into view renders it, then focus can land on it.
    private func backToStart(_ proxy: ScrollViewProxy) {
        guard let first = displayedItems.first?.id, focusedID != first else {
            onBackAtStart()
            return
        }
        ContentFocusRouter.shared.land(in: row.id, prepare: {
            withAnimation(FusionMotion.focusMove) { proxy.scrollTo(first, anchor: .leading) }
        }, assign: { focusedID = first }, landed: { actualFocusedID == first },
           focusToken: resetsRowEntry ? nil : { actualFocusedID })
    }

    @ViewBuilder
    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            RowHeader(title: row.title)
            if let addon = row.addon, let catalog = row.catalog {
                Spacer()
                Button {
                    ContentFocusRouter.shared.noteUserMovement()
                    onSeeAll(addon, catalog, row.title)
                } label: {
                    SeeAllLabel()
                }
                .buttonStyle(PlainCardButtonStyle())
                .focused($seeAllFocused)
                .modifier(CatalogRowMovementObserver(
                    enabled: resetsRowEntry || onVerticalMove != nil, rowID: row.id, onVerticalMove: onVerticalMove))
                .padding(.trailing, theme.palette.id == NTVDesign.palette.id
                         ? NTVViewport.horizontalInset : OrivioSpacing.huge)
            }
        }
    }
}

private struct HomeRowDefaultFocus: ViewModifier {
    let enabled: Bool
    let binding: FocusState<String?>.Binding
    let firstID: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            // Choose at entry, before a scroll can recycle UIKit's remembered candidate.
            content.defaultFocus(binding, firstID, priority: .userInitiated)
        } else {
            content
        }
    }
}

/// Catalog vertical commands use the ordered shelf neighbor even when UIKit
/// finds a geometric candidate in a more distant row. Home keeps native movement.
/// `enabled` is fixed for the lifetime of a row, preserving its view identity.
private struct CatalogRowMovementObserver: ViewModifier {
    let enabled: Bool
    let rowID: String
    let onVerticalMove: ((MoveCommandDirection) -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.onMoveCommand { direction in
                let router = ContentFocusRouter.shared
                // A new command after landing cancels stale retries that
                // could otherwise pull the viewer back to the first card.
                router.noteUserMovement(in: rowID)
                guard direction == .up || direction == .down else { return }
                onVerticalMove?(direction)
            }
        } else {
            content
        }
    }
}

/// Mounted only when the source filter is enabled. Ordinary poster rows do
/// not subscribe to profile/addon updates or launch a task on every focus step.
struct NTVAvailabilityObserver: View {
    @EnvironmentObject private var addons: AddonManager
    @EnvironmentObject private var profiles: ProfileStore
    let items: [MetaItem]
    let focusedID: String?
    let hideUpcoming: Bool
    @Binding var unavailableUntil: [String: Date]
    private var scope: String {
        NTVSourceAvailabilityStore.scope(profile: profiles.activeProfileID, addons: addons.addons.filter(\.enabled))
    }
    private var taskKey: String {
        scope + "#\(focusedID ?? "")#\(hideUpcoming)#" + items.map(\.id).joined(separator: "#")
    }
    var body: some View {
        Color.clear.frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
            .onAppear { unavailableUntil = [:] }
            .onChange(of: scope) { _, _ in unavailableUntil = [:] }
            .task(id: taskKey) {
                guard focusedID != nil else { return }
                let selectedScope = scope
                let sources = addons.streamAddons
                let start = max(0, (items.firstIndex { $0.id == focusedID } ?? 0) - 1)
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                while !Task.isCancelled {
                    for item in items.dropFirst(start).prefix(6) {
                        if hideUpcoming && item.isUnreleased { continue }
                        do {
                            _ = try await NTVSourceAvailabilityStore.shared.check(item: item, sources: sources,
                                metadata: addons.metaAddons(for: item.type, id: item.id), scope: selectedScope)
                        } catch { return }
                        guard !Task.isCancelled, selectedScope == scope else { return }
                    }
                    let absent = await NTVSourceAvailabilityStore.shared.absentUntil(for: items, scope: selectedScope)
                    guard !Task.isCancelled, selectedScope == scope else { return }
                    if unavailableUntil != absent { unavailableUntil = absent }
                    // Expired absence must not hide a newly available release.
                    // This loop stops immediately when focus leaves the row.
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
    }
}

/// A reused lazy cell must receive the current row's focus binding and callbacks.
private struct HomePosterCell: View {
    @EnvironmentObject private var theme: ThemeManager
    let item: MetaItem
    let useLandscape: Bool
    let captionWidth: CGFloat
    /// Settings → Layout → Posters → "Poster labels".
    let showLabel: Bool
    let cornerRadius: CGFloat
    let hero: HeroFocus
    let onSelect: (MetaItem) -> Void
    let onPlayManually: (MetaItem, MetaVideo?) -> Void
    let accessibilityPrefix: String
    let rowID: String
    let onVerticalMove: ((MoveCommandDirection) -> Void)?
    let tracksMovement: Bool
    let focusBinding: FocusState<String?>.Binding
    let onFocusChanged: (String, Bool) -> Void
    @State private var focused = false

    var body: some View {
        let _ = NTVRenderProbe.evaluated(.posterCell)
        let _ = HoldProbe.renderTick("poster \(item.name)")
        VStack(alignment: .leading, spacing: 0) {
            Button {
                onSelect(item)
            } label: {
                Group {
                    if useLandscape {
                        LandscapeCard(
                            imageURL: item.background ?? item.poster,
                            title: item.name,
                            subtitle: nil,
                            width: 340,
                            showsCaption: false
                        )
                    } else {
                        PosterCard(item: item)
                    }
                }
                .onFocusChange { isFocused in
                    focused = isFocused
                    onFocusChanged(item.id, isFocused)
                    if isFocused, PerformanceSettingsStore.shared.settings.showHoldProbe {
                        HoldProbe.log("focus — poster \(item.name)")
                    }
                    // REPORTED UNCONDITIONALLY, in every mode. `focus(_:)`
                    // marks the interaction before deciding whether to commit,
                    // and that mark is what holds the rolling banner still
                    // while someone is browsing. Gating the call meant Rolling
                    // never marked anything, so the spotlight advanced every
                    // 9s straight through an active browse — the hero moving
                    // under the viewer, which is the whole complaint.
                    if isFocused { hero.focus(item) }
                }
            }
            .mediaCardButtonStyle()
            .buttonBorderShape(.roundedRectangle(radius: useLandscape ? 16 : cornerRadius))
            .holdProbe("poster \(item.name)", enabled: PerformanceSettingsStore.shared.settings.showHoldProbe)
            .posterHoldMenu(item) { onSelect(item) }
            .onPlayPauseCommand { onPlayManually(item, nil) }
            .accessibilityIdentifier("\(accessibilityPrefix).\(item.type).\(item.id)")
            .focused(focusBinding, equals: item.id)
            // The focused button receives the command before its enclosing scroll view.
            .modifier(CatalogRowMovementObserver(
                enabled: tracksMovement || onVerticalMove != nil, rowID: rowID, onVerticalMove: onVerticalMove))

            if showLabel {
                ATVCardCaption(
                    title: item.name,
                    // nTV redesign: the year is already in the spotlight that
                    // follows focus; one line per poster keeps two rows on screen.
                    subtitle: theme.palette.id == NTVDesign.palette.id ? nil : item.year,
                    width: captionWidth,
                    lowered: focused,
                    // Half the 1.1 lift's growth plus breathing room.
                    dropDistance: useLandscape ? 16 : captionWidth * 1.5 * 0.05 + 8
                )
            }
        }
    }
}

private struct ContinueWatchingRow: View {
    @EnvironmentObject private var theme: ThemeManager
    let items: [WatchProgress]
    /// Plain let (not observed): the row only CALLS into the hero, it never
    /// renders from it.
    let hero: HeroFocus
    let imageFor: (WatchProgress) -> String?
    let subtitleFor: (WatchProgress) -> String?
    let blurFor: (WatchProgress) -> Bool
    let heroItemFor: (WatchProgress) -> MetaItem
    let onResume: (WatchProgress) -> Void
    // Hold-Select actions fed into the shared `continueHoldMenu` modifier.
    let onDetails: (WatchProgress) -> Void
    let onPlayManuallyMenu: (WatchProgress) -> Void
    let onResumeFromStartMenu: (WatchProgress) -> Void
    /// Back on the first card bubbles up (sidebar / tab bar).
    var onBackAtStart: () -> Void = {}
    var resetsRowEntry = false

    // Modern keeps its plain focus model to preserve the hold-menu long-press;
    // only nTV opts into the native first-card preference on row entry.
    @FocusState private var focusedCWCard: String?
    @State private var actualFocusedCWCard: String?
    private static let routerID = "row.continueWatching"

    private func registerRowHandler(_ proxy: ScrollViewProxy) {
        let firstID = items.first?.id
        ContentFocusRouter.shared.register(Self.routerID) {
            guard let first = firstID else { return false }
            ContentFocusRouter.shared.land(in: Self.routerID, prepare: {
                ContentFocusRouter.scrollRow { proxy.scrollTo(first, anchor: .leading) }
            }, assign: { focusedCWCard = first }, landed: { actualFocusedCWCard == first },
               focusToken: resetsRowEntry ? nil : { actualFocusedCWCard })
            return true
        }
    }

    var body: some View {
        // Focus model mirrors HomePosterRow (plain @FocusState, no .focusScope /
        // .focusSection).
        VStack(alignment: .leading, spacing: OrivioSpacing.md) {
            RowHeader(title: "Continuer à regarder")
            ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                // Wider gap than the poster rows (.xl, not .lg): these cards
                // are 380pt landscape stills, so the 1.05 focus lift adds
                // ~9.5pt per side — at .lg the lifted card sat nearly flush
                // against its unlifted neighbours.
                LazyHStack(alignment: .top, spacing: OrivioSpacing.xl) {
                    ForEach(items) { progress in
                      // LandscapeCard owns its focus glow; a row-level shadow cancelled hold menus.
                      ContinueWatchingCell(
                        progress: progress,
                        imageURL: imageFor(progress),
                        subtitle: subtitleFor(progress),
                        blur: blurFor(progress),
                        hero: hero,
                        heroItemFor: heroItemFor,
                        onResume: onResume,
                        onDetails: { onDetails(progress) },
                        onPlayManuallyMenu: { onPlayManuallyMenu(progress) },
                        onResumeFromStartMenu: { onResumeFromStartMenu(progress) },
                        focusBinding: $focusedCWCard,
                        tracksMovement: resetsRowEntry,
                        onFocusChanged: { id, focused in
                            if focused { actualFocusedCWCard = id }
                            else if actualFocusedCWCard == id { actualFocusedCWCard = nil }
                        }
                      )
                      .id(progress.id)
                    }
                }
                .padding(.horizontal, theme.palette.id == NTVDesign.palette.id
                         ? 0 : OrivioSpacing.huge)
                .padding(.vertical, OrivioSpacing.lg)
            }
            // A margin, not padding, as in HomePosterRow: scrollTo aligns the
            // first card inside a margin, and scrolled the padding away, which
            // left that card partly under the side rail.
            .contentMargins(.horizontal, theme.palette.id == NTVDesign.palette.id
                            ? NTVViewport.horizontalInset : nil, for: .scrollContent)
            .scrollClipDisabled()
            // Back: scroll to + focus the first card if scrolled in; on the first
            // card, bubble up (tab bar).
            .onExitCommand {
                if let first = items.first?.id, focusedCWCard != first {
                    withAnimation(FusionMotion.focusMove) { proxy.scrollTo(first, anchor: .leading) }
                    DispatchQueue.main.async { focusedCWCard = first }
                } else {
                    onBackAtStart()
                }
            }
            // A card removed while focused hands focus to the next available card.
            .onChange(of: items.map(\.id)) { oldIDs, newIDs in
                guard let focused = focusedCWCard, !newIDs.contains(focused),
                      !newIDs.isEmpty else { return }
                let oldIndex = oldIDs.firstIndex(of: focused) ?? 0
                focusedCWCard = newIDs[min(oldIndex, newIDs.count - 1)]
            }
            // Coming back out of the rail lands on the first card when this
            // was the row the viewer left (ContentFocusRouter). Re-registered
            // when the first card changes — Continue Watching reorders on
            // every sync pull, and a handler holding the old first id dropped
            // its focus write on the floor.
            .onAppear { registerRowHandler(proxy) }
            .onChange(of: items.first?.id) { _, _ in registerRowHandler(proxy) }
            .onDisappear { ContentFocusRouter.shared.unregister(Self.routerID) }
            .onChange(of: actualFocusedCWCard) { _, new in
                guard let new else { return }
                let router = ContentFocusRouter.shared
                let entered = resetsRowEntry && router.lastRowID != nil && router.lastRowID != Self.routerID
                    && !router.isLanding(in: Self.routerID) && !router.hasPendingRestoration
                router.noteFocused(row: Self.routerID)
                guard entered, let first = items.first?.id, new != first else { return }
                router.land(in: Self.routerID, prepare: {
                    proxy.scrollTo(first, anchor: .leading)
                }, assign: { focusedCWCard = first }, landed: { actualFocusedCWCard == first },
                   focusToken: resetsRowEntry ? nil : { actualFocusedCWCard })
            }
            .modifier(HomeRowDefaultFocus(enabled: resetsRowEntry,
                binding: $focusedCWCard, firstID: items.first?.id))
            }   // ScrollViewReader
        }
        // No .focusSection() — matches HomePosterRow. The focus section governs
        // focus transitions, and on Modern it blocked the hold-menu context menu
        // from presenting even though the long-press reached the card (confirmed
        // via a press probe). Poster rows never had it and their hold menu works.
    }
}

/// Home's "Prochains épisodes": a small picture, then the day, the show and the
/// episode. Same entry, Back and rail hand-off as Continue Watching above it.
private struct UpcomingEpisodesRow: View {
    let items: [NTVUpcomingEpisode]
    /// Plain let, as in ContinueWatchingRow: called, never rendered from.
    let hero: HeroFocus
    let imageFor: (WatchProgress) -> String?
    let heroItemFor: (WatchProgress) -> MetaItem
    let onDetails: (WatchProgress) -> Void
    let onHide: (WatchProgress) -> Void
    let onBackAtStart: () -> Void

    @FocusState private var focusedID: String?
    @State private var actualFocusedID: String?
    private static let routerID = "row.upcoming"

    private func land(_ first: String, animated: Bool = false, _ proxy: ScrollViewProxy) {
        ContentFocusRouter.shared.land(in: Self.routerID, prepare: {
            ContentFocusRouter.scrollRow {
                withAnimation(animated ? FusionMotion.focusMove : nil) { proxy.scrollTo(first, anchor: .leading) }
            }
        }, assign: { focusedID = first }, landed: { actualFocusedID == first })
    }

    private func registerRowHandler(_ proxy: ScrollViewProxy) {
        let firstID = items.first?.id
        ContentFocusRouter.shared.register(Self.routerID) {
            guard let firstID else { return false }
            land(firstID, proxy)
            return true
        }
    }

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: OrivioSpacing.lg) {
            Text("Prochains épisodes")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(NTVDesign.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("ntv.home.upcoming.heading")
                .padding(.leading, NTVViewport.horizontalInset)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: OrivioSpacing.xl) {
                        ForEach(items) { item in
                            Button { onDetails(item.show) } label: {
                                UpcomingEpisodeCard(item: item, day: item.dayLabel(now: now),
                                                    imageURL: imageFor(item.show))
                                    .onFocusChange { isFocused in
                                        if isFocused {
                                            actualFocusedID = item.id
                                            hero.focus(heroItemFor(item.show))
                                        } else if actualFocusedID == item.id {
                                            actualFocusedID = nil
                                        }
                                    }
                            }
                            .buttonStyle(PlainCardButtonStyle())
                            .modifier(UpcomingHoldMenu(id: item.id, onDetails: { onDetails(item.show) },
                                                       onHide: { onHide(item.show) }))
                            .focused($focusedID, equals: item.id)
                            .accessibilityIdentifier("ntv.home.upcoming.\(item.id)")
                            .modifier(CatalogRowMovementObserver(enabled: true, rowID: Self.routerID, onVerticalMove: nil))
                            .id(item.id)
                        }
                    }
                }
                // The picture, not the card's edge, lines up with the page.
                .contentMargins(.horizontal, NTVViewport.horizontalInset - UpcomingEpisodeCard.inset, for: .scrollContent)
                .scrollClipDisabled()
                .onExitCommand {
                    if let first = items.first?.id, actualFocusedID != first {
                        land(first, animated: true, proxy)
                    } else {
                        onBackAtStart()
                    }
                }
                // A card that leaves while selected hands over to its neighbour.
                .onChange(of: items.map(\.id)) { oldIDs, newIDs in
                    guard let focused = focusedID, !newIDs.contains(focused), !newIDs.isEmpty else { return }
                    focusedID = newIDs[min(oldIDs.firstIndex(of: focused) ?? 0, newIDs.count - 1)]
                }
                .onAppear { registerRowHandler(proxy) }
                .onChange(of: items.first?.id) { _, _ in registerRowHandler(proxy) }
                .onDisappear { ContentFocusRouter.shared.unregister(Self.routerID) }
                .onChange(of: actualFocusedID) { _, new in
                    guard let new else { return }
                    let router = ContentFocusRouter.shared
                    let entered = router.lastRowID != nil && router.lastRowID != Self.routerID
                        && !router.isLanding(in: Self.routerID) && !router.hasPendingRestoration
                    router.noteFocused(row: Self.routerID)
                    guard entered, let first = items.first?.id, new != first else { return }
                    land(first, proxy)
                }
                .modifier(HomeRowDefaultFocus(enabled: true, binding: $focusedID, firstID: items.first?.id))
            }
        }
    }
}

private struct UpcomingHoldMenu: ViewModifier {
    let id: String
    let onDetails: () -> Void
    let onHide: () -> Void

    func body(content: Content) -> some View {
        StableContextMenu(content: content, key: id) {
            Button { onDetails() } label: { Label("Voir la fiche", systemImage: "info.circle") }
            // No `role: .destructive`: tvOS would not present the menu at all.
            Button { onHide() } label: { Label("Ne plus annoncer cette série", systemImage: "xmark") }
        }
        .equatable()
    }
}

private struct UpcomingEpisodeCard: View {
    static let inset: CGFloat = 10
    @Environment(\.isFocused) private var isFocused
    let item: NTVUpcomingEpisode
    let day: String
    let imageURL: String?

    private var code: String { "S\(item.show.season ?? 1):E\(item.show.episode ?? 1)" }

    var body: some View {
        HStack(spacing: 16) {
            RemoteImage(url: imageURL, maxDimension: 152)
                .frame(width: 152, height: 86)
                .background {
                    LinearGradient(colors: [NTVDesign.raised, NTVDesign.surface],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .clipShape(RoundedRectangle(cornerRadius: OrivioRadius.sm, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                Text(day)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(isFocused ? NTVDesign.background : NTVDesign.textPrimary)
                Group {
                    Text(item.show.name).font(.system(size: 22, weight: .medium))
                    Text(code).font(.system(size: 20, weight: .medium))
                }
                .foregroundStyle(isFocused ? NTVDesign.background.opacity(0.75) : NTVDesign.textSecondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(Self.inset)
        .frame(width: 410, height: 106)
        .ntvFocusSurface(RoundedRectangle(cornerRadius: 18, style: .continuous), isFocused)
        .focusLift(NTVDesign.controlFocusScale, isFocused)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(day), \(item.show.name), saison \(item.show.season ?? 1), épisode \(item.show.episode ?? 1)")
    }
}

/// Keep focus bindings fresh and build the hold menu inline for the native card style.
private struct ContinueWatchingCell: View {
    @EnvironmentObject private var theme: ThemeManager
    let progress: WatchProgress
    let imageURL: String?
    let subtitle: String?
    let blur: Bool
    let hero: HeroFocus
    let heroItemFor: (WatchProgress) -> MetaItem
    let onResume: (WatchProgress) -> Void
    let onDetails: () -> Void
    let onPlayManuallyMenu: () -> Void
    let onResumeFromStartMenu: () -> Void
    let focusBinding: FocusState<String?>.Binding
    let tracksMovement: Bool
    let onFocusChanged: (String, Bool) -> Void
    @State private var focused = false

    var body: some View {
        let _ = HoldProbe.renderTick("CW \(progress.name)")
        VStack(alignment: .leading, spacing: 0) {
            Button {
                onResume(progress)
            } label: {
                LandscapeCard(
                    imageURL: imageURL,
                    title: progress.name,
                    subtitle: subtitle,
                    progress: progress.fraction,
                    remainingText: progress.remainingTimeText,
                    newEpisodeCount: progress.newEpisodeCount ?? 0,
                    newSeasonNumber: progress.newSeasonNumber,
                    blurImage: blur,
                    // Caption goes BELOW the platter (see below) so it isn't
                    // bridged to the still by the slab.
                    showsCaption: false
                )
                // Hero bar follows focus here too, like every other row.
                // Inside the label: `\.isFocused` only resolves within the
                // focusable Button, not around it.
                .onFocusChange { isFocused in
                    focused = isFocused
                    onFocusChanged(progress.id, isFocused)
                    if isFocused, PerformanceSettingsStore.shared.settings.showHoldProbe {
                        HoldProbe.log("focus — CW \(progress.name)")
                    }
                    if isFocused { hero.focus(heroItemFor(progress)) }
                }
            }
            // Was FlatCardButtonStyle, under a comment claiming the native
            // platter "swallows contextMenu" on landscape cards. That claim was
            // wrong, but so was the theory that replaced it: the button style
            // had nothing to do with the hold menu (see the FusionHeroBar
            // artwork note — a hit-testable backdrop was covering this row).
            // Kept on the platter purely so this card lifts and catches the
            // sheen like every other one.
            .mediaCardButtonStyle()
            .holdProbe("CW \(progress.name)", enabled: PerformanceSettingsStore.shared.settings.showHoldProbe)
            .continueHoldMenu(progress, onDetails: onDetails,
                              onPlayManually: onPlayManuallyMenu,
                              onResumeFromStart: onResumeFromStartMenu)
            // ⏯ resumes instantly from a focused CW card too.
            .onPlayPauseCommand { onResume(progress) }
            .focused(focusBinding, equals: progress.id)
            .accessibilityIdentifier("ntv.home.continue.\(progress.id)")
            .modifier(CatalogRowMovementObserver(enabled: tracksMovement,
                rowID: "row.continueWatching", onVerticalMove: nil))

            ATVCardCaption(
                title: progress.name,
                subtitle: subtitle,
                width: 380,
                lowered: focused,
                dropDistance: 13,
                showsAtRest: true
            )
        }
    }
}

/// First-run loading backdrop that announces each phase as it happens (add-ons
/// → catalogs → artwork), mirroring the Android app. Completed steps show a
/// check, the active step spins, and pending steps are dimmed. Only shown on a
/// cold, cache-less launch; warm starts render instantly from the disk cache.
private struct HomeLoadingBackdrop: View {
    @EnvironmentObject private var theme: ThemeManager
    let step: String?

    private let steps = ["Chargement des addons…", "Chargement des catalogues…", "Chargement des illustrations…"]
    private var activeIndex: Int { steps.firstIndex(of: step ?? "") ?? 0 }

    var body: some View {
        // NB: this view is mounted as a ~460pt hero strip inside Home's scroll
        // content, NOT full-screen — so the branded art rides as a clipped
        // .background (which doesn't affect layout) rather than a ZStack child,
        // where scaledToFill would blow past the strip and bleed over the rows.
        VStack(alignment: .leading, spacing: OrivioSpacing.md) {
            // Holds focus while Home has nothing else to: with NOTHING focused a
            // Menu press falls through to tvOS and suspends the app.
            FocusAnchor()
            ForEach(Array(steps.enumerated()), id: \.offset) { index, label in
                HStack(spacing: OrivioSpacing.md) {
                    icon(for: index)
                        .frame(width: 34, height: 34)
                    Text(label.replacingOccurrences(of: "…", with: ""))
                        .font(.system(size: 27, weight: index == activeIndex ? .semibold : .regular))
                        .foregroundStyle(index <= activeIndex
                            ? theme.palette.textPrimary
                            : theme.palette.textSecondary.opacity(0.5))
                }
            }
        }
        .padding(OrivioSpacing.huge)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background {
            NTVDesign.background
                .overlay(alignment: .topTrailing) {
                    NTVWordmark(size: 48).padding(OrivioSpacing.huge)
                }
        }
        .clipped()
    }

    @ViewBuilder
    private func icon(for index: Int) -> some View {
        if index < activeIndex {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(theme.palette.secondary)
        } else if index == activeIndex {
            ProgressView()
                .progressViewStyle(.circular)
        } else {
            Image(systemName: "circle")
                .font(.system(size: 26))
                .foregroundStyle(theme.palette.textSecondary.opacity(0.35))
        }
    }
}

/// Focus-styled "Try Again" pill shared by network-failure empty states.
struct RetryLabel: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: OrivioSpacing.sm) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 20, weight: .semibold))
            Text("Réessayer")
                .font(.system(size: 24, weight: .semibold))
        }
        .foregroundStyle(isFocused ? theme.palette.onSecondary : theme.palette.textPrimary)
        .padding(.horizontal, 30)
        .padding(.vertical, 12)
        .background(Capsule().fill(isFocused ? theme.palette.secondary : Color.primary.opacity(0.1)))
        .overlay(Capsule().strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 3))
        .focusLift(OrivioFocus.card, isFocused)
        .animation(PerformanceSettingsStore.shared.buttonMotion(FusionMotion.focusEntry),
                   value: isFocused)
    }
}

/// "See All ›" pill shown in a catalog row header (text is reusable for other
/// header-side actions, e.g. "Mark Season Watched").
struct SeeAllLabel: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    var text: String = "Tout voir"
    private var isNTV: Bool { theme.palette.id == NTVDesign.palette.id }

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.system(size: 22, weight: .semibold))
            Image(systemName: "chevron.right")
                .font(.system(size: 18, weight: .bold))
        }
        .foregroundStyle(isNTV ? (isFocused ? NTVDesign.background : NTVDesign.textSecondary)
                         : isFocused ? theme.palette.textPrimary : theme.palette.textSecondary)
        .padding(.horizontal, OrivioSpacing.md)
        .padding(.vertical, 6)
        .background(
            // nTV redesign: text first, a solid off-white pill only in focus.
            Capsule(style: .continuous)
                .fill(isNTV ? (isFocused ? NTVDesign.textPrimary : .clear)
                      : isFocused ? theme.palette.focusBackground : Color.primary.opacity(0.08))
                .shadow(color: .black.opacity(isNTV && isFocused ? 0.45 : 0), radius: 14, y: 8)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(isFocused && !isNTV ? theme.palette.focusRing : .clear, lineWidth: 3)
        )
        .focusLift(isNTV ? 1.08 : OrivioFocus.card, isFocused)
        .animation(PerformanceSettingsStore.shared.buttonMotion(FusionMotion.focusEntry),
                   value: isFocused)
    }
}

extension View {
    /// Small helper because `.onFocusChange` reads better at call sites than
    /// the focusable/onChange dance.
    func onFocusChange(_ action: @escaping (Bool) -> Void) -> some View {
        modifier(FocusChangeModifier(action: action))
    }
}

private struct FocusChangeModifier: ViewModifier {
    @Environment(\.isFocused) private var isFocused
    let action: (Bool) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: isFocused) { _, newValue in
                action(newValue)
            }
            // onChange misses the INITIAL value: a lazy cell created by a fast
            // scroll (or at launch) can be born already-focused with no change
            // event.
            .onAppear {
                if isFocused { action(true) }
            }
            // …and the mirror: a cell that leaves the tree (a lazy row
            // unloading it, a reload remounting the row) never gets the
            // false, so its caption stayed "lowered" — a card that read as
            // focused while the card actually under focus only moved its
            // name and date. Reset on the way out; `onAppear` re-seeds a
            // card that comes back already focused.
            .onDisappear {
                action(false)
            }
    }
}

// MARK: - Billboard (isolated so hero updates don't re-render the rows)

/// Fusion (§22.1): the Classic home layout's shallow "backdrop sliver" —
/// artwork confined to the upper-right of a 300pt band, faded hard into the
/// background, with only a compact title label (no synopsis, no buttons).
/// Classic is meant to feel lighter/faster than Modern's full spotlight.
/// Netflix-style billboard preview: once the hero has RESTED on one title for
/// a few seconds, its trailer fades in behind the info block — muted and
/// strictly decorative — and the still art returns when the trailer finishes,
/// or the moment the hero moves on.
///
/// Reuses the Detail page's whole trailer stack (TMDB key lookup, YouTubeKit
/// extraction, `BackdropVideoView`) and its switches: the Detail page's
/// auto-play delay doubles as the rest time here (0 = off), the TMDB
/// "trailers" enrichment switch is where the keys come from, and Reduce
/// Motion keeps the still art. The player layer is decoration — no hit
/// testing, no user interaction — per the hard-won focus rule (a focusable
/// or hit-testable layer inserted mid-browse makes the engine re-resolve
/// and throws the highlight).
private struct HeroTrailerLayer: View {
    @ObservedObject var hero: HeroFocus
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @EnvironmentObject private var tmdbSettings: TMDBSettingsStore
    @EnvironmentObject private var homeCatalogSettings: HomeCatalogSettingsStore

    @State private var player: AVPlayer?
    @State private var visible = false
    /// Fires when the trailer reaches its end — see `restoreArtwork()`.
    @State private var endToken: NSObjectProtocol?
    /// Holds the teardown until the fade has actually finished. Cancellable,
    /// because the hero can move on mid-fade and `teardown` must win.
    @State private var fadeOutTask: Task<Void, Never>?
    /// Fires when the player actually starts rendering — see `run()`.
    @State private var statusObserver: NSKeyValueObservation?
    /// Watches the ITEM rather than the player: a googlevideo URL that was
    /// minted for a network path the box has since left (a VPN tunnel raised
    /// or dropped mid-browse) is answered with 403, and the item fails. The
    /// resolved URL is cached for half an hour, so without this the same dead
    /// link would be handed back on every later rest on the title.
    @State private var itemFailureObserver: NSKeyValueObservation?
    /// Whether THIS layer activated the audio session (sound on) — teardown
    /// only deactivates what it activated, and never out from under the real
    /// player or a Picture in Picture session.
    @State private var activatedAudio = false

    var body: some View {
        // MOUNTED ALWAYS, revealed by opacity. `if visible { ... }` inserted
        // and removed a UIViewRepresentable in the middle of a browse, and the
        // focus engine re-resolves on a view-tree change like that: the lift
        // could be left stranded on the card the viewer had already stepped
        // off, while the caption (plain @State) tracked the new one. Opacity
        // is a pure render change and touches neither the tree nor focus.
        ZStack {
            BackdropVideoView(player: player)
                .allowsHitTesting(false)
                .opacity(visible ? 1 : 0)
        }
        .task(id: hero.item?.id) { await run() }
        .onDisappear { teardown() }
        // Layout toggles apply to a preview already on screen too, not just
        // the next one.
        .onChange(of: homeCatalogSettings.heroTrailersEnabled) { _, enabled in
            if !enabled { teardown() }
        }
        .onChange(of: homeCatalogSettings.heroTrailerSound) { _, sound in
            guard let player else { return }
            setSound(sound, on: player)
        }
        // Backgrounding pauses the muted player for good; resume on return.
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.didBecomeActiveNotification)) { _ in player?.play() }
        // A pinned Live TV channel starts the real player straight FROM Home,
        // with no push to fire `onDisappear` — don't keep a second decoder
        // looping behind the movie.
        // A `.task` gated on `player`, not a timer publisher: the old
        // `.onReceive(Timer.publish…)` built a fresh publisher on every body
        // evaluation (this layer re-renders on every settled hero change), so
        // the watchdog ticked for the life of Home even with no trailer
        // playing — and each rebuild could reset its 3s deadline. This one
        // exists only while a trailer player does.
        .task(id: player != nil) {
            guard player != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if OrivioSyncManager.playbackActive { teardown(); break }
            }
        }
    }

    /// How long the hero has to hold one title before the trailer pipeline
    /// commits. A DEBOUNCE, not a Netflix-style idle wait: the resolve runs
    /// ALONGSIDE it, so time-to-motion is `max(debounce, resolve)` and every
    /// tenth of a second here is a tenth added to a preview that already
    /// waits on the network. Kept only long enough that stepping across a row
    /// doesn't fire a TMDB lookup and a YouTube extraction per card.
    private static let restDebounce: TimeInterval = 0.5

    /// Give up on a resolve that has taken this long. Past it the viewer has
    /// been looking at a still for so long that a preview snapping in reads
    /// as a glitch rather than a flourish — and the extraction is very likely
    /// wedged behind a slow remote fallback.
    private static let resolveTimeout: TimeInterval = 12

    private func run() async {
        teardown()
        guard let item = hero.item, item.type != "collection" else { return }
        guard homeCatalogSettings.heroTrailersEnabled else { return }
        guard !perf.reduceMotion,
              tmdbSettings.settings.isUsable, tmdbSettings.settings.useTrailers else { return }
        // The pipeline — TMDB key lookup AND the YouTube extraction — overlaps
        // the rest delay (after the short settle above). It was only the key
        // lookup at first, with extraction serialized after the sleep, and
        // extraction is the slow half: the preview routinely started seconds
        // after the delay ended, which reads as "the trailer takes too long".
        // The wait is max(delay, settle + resolve) instead of delay + resolve,
        // and a repeat visit (TrailerResolver's URL cache) resolves in
        // milliseconds.
        let t0 = Date()
        // A SHORT SETTLE BEFORE THE EXPENSIVE RESOLVE.
        //
        // The resolve used to start immediately, so every title the hero
        // settled on — and a browse step is well past `HeroFocus`'s commit —
        // fired a TMDB lookup and a YouTube extraction. `.task(id:)` can cancel
        // the previous one, but a request already on the wire cannot be
        // un-sent, so stepping across a row saturated the link with
        // extractions that were thrown away: artwork crawled and the focus
        // stuttered. 200ms is under any deliberate rest, so a real rest still
        // overlaps the rest debounce below; a fast browse cancels here, before
        // a request leaves the box.
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        // EVERY trailer TMDB ranked, not just the best one: the top pick can
        // be geo-restricted where the connection comes out (routine on a VPN),
        // and the next one down usually isn't. `backdropItem` walks them.
        async let prepared: (item: AVPlayerItem, youtubeKey: String)? = {
            let keys = await TMDBService.trailerKeys(id: item.id, type: item.type)
            guard !keys.isEmpty else { return nil }
            NSLog("[OrivioHeroTrailer] %d key(s) resolved in %.2fs", keys.count, Date().timeIntervalSince(t0))
            let r = await TrailerResolver.backdropItem(candidates: keys)
            NSLog("[OrivioHeroTrailer] item ready in %.2fs (nil=%@)", Date().timeIntervalSince(t0), r == nil ? "y" : "n")
            return r
        }()
        try? await Task.sleep(for: .seconds(Self.restDebounce))
        guard !Task.isCancelled, !PiPHandoff.shared.isActive,
              !OrivioSyncManager.playbackActive else { return }
        guard let resolved = await prepared, !Task.isCancelled else { return }
        let avItem = resolved.item
        guard Date().timeIntervalSince(t0) < Self.resolveTimeout else {
            NSLog("[OrivioHeroTrailer] gave up after %.2fs", Date().timeIntervalSince(t0))
            return
        }
        // Small buffer target + play-when-ready: first frames on screen as
        // soon as the stream can sustain them, rather than after AVPlayer's
        // default (much larger) buffer fills.
        avItem.preferredForwardBufferDuration = 2
        let p = AVPlayer(playerItem: avItem)
        // Muted by default: no audio session is needed then — activating one
        // would duck whatever music another app is playing, for a silent
        // preview. Layout → "Hero trailer sound" opts into the session.
        setSound(homeCatalogSettings.heroTrailerSound, on: p)
        // Play ONCE and hand the hero back, rather than restarting forever.
        // `.none` rather than `.pause` so the player holds its last frame at
        // the end instead of resetting — that held frame is what dissolves
        // into the artwork below.
        p.actionAtItemEnd = .none
        endToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: avItem, queue: .main
        ) { _ in
            Task { @MainActor in restoreArtwork() }
        }
        player = p
        // A dead URL never reaches `.playing`, so the reveal observer below
        // would simply wait forever — leaving the title looking trailer-less
        // for the whole cache window. Drop what we resolved so the next rest
        // on this title extracts again instead of replaying the same 403.
        // Capture the KEY, not the resolved pair — the observation outlives
        // this scope and shouldn't be the reason the item stays alive.
        let resolvedKey = resolved.youtubeKey
        itemFailureObserver = avItem.observe(\.status, options: [.new]) { observed, _ in
            guard observed.status == .failed else { return }
            NSLog("[OrivioHeroTrailer] %@ failed to load: %@", resolvedKey,
                  String(describing: observed.error))
            TrailerResolver.invalidate(youtubeKey: resolvedKey)
        }
        // Reveal on the FIRST FRAME, not on the call to play(). Fading the
        // layer in at `play()` put an empty (black) video layer over the
        // artwork for however long the stream took to buffer — a black hole
        // where the backdrop had been, which is a good part of what "takes
        // too long to start" looked like. `.playing` is AVPlayer saying
        // frames are actually flowing.
        statusObserver = p.observe(\.timeControlStatus, options: [.initial, .new]) { observed, _ in
            guard observed.timeControlStatus == .playing else { return }
            Task { @MainActor in
                guard player === observed else { return }   // a later title won the layer
                hero.trailerPlaying = true
                NSLog("[OrivioHeroTrailer] first frame at %.2fs", Date().timeIntervalSince(t0))
                withAnimation(.easeInOut(duration: 0.45)) { visible = true }
            }
        }
        p.playImmediately(atRate: 1)
    }

    /// Un-muting needs an ACTIVE audio session or a raw AVPlayer on tvOS can
    /// stall outright; muting hands the session back (so another app's music
    /// resumes) — but never touches a session the real player or a Picture in
    /// Picture window owns.
    private func setSound(_ sound: Bool, on player: AVPlayer) {
        if sound {
            if !PiPHandoff.shared.isActive, !OrivioSyncManager.playbackActive {
                try? AVAudioSession.sharedInstance().setActive(true)
                activatedAudio = true
            }
            player.isMuted = false
        } else {
            player.isMuted = true
            releaseAudioIfHeld()
        }
    }

    private func releaseAudioIfHeld() {
        guard activatedAudio else { return }
        activatedAudio = false
        // Never while real playback owns the session — deactivating it there
        // stops the movie's (or PiP window's) audio dead.
        guard !PiPHandoff.shared.isActive, !OrivioSyncManager.playbackActive else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// How long the trailer takes to dissolve back into the hero artwork.
    /// A shade slower than the 0.45s fade IN: arriving wants to feel prompt,
    /// leaving wants to feel like the picture settling rather than being cut.
    private static let fadeOutSeconds: TimeInterval = 0.7

    /// The trailer finished. Dissolve it back into the still artwork, and only
    /// then take the player down.
    ///
    /// The order is the whole point. `teardown` clears the layer's player,
    /// which empties it to black at once — doing that first and animating
    /// afterwards would fade out a black rectangle over the artwork rather
    /// than the last frame of the trailer. So the opacity animates first and
    /// the teardown waits for it.
    @MainActor
    private func restoreArtwork() {
        // The preview may already be gone: the hero moved on, Home went away,
        // or a real player took over — all of which run `teardown` and leave
        // `player` nil. Nothing to dissolve, and nothing to schedule.
        guard player != nil else { return }
        // Never revealed (the item ended while still buffering behind the
        // artwork): there is no fade to run, just let go.
        guard visible else { teardown(); return }
        withAnimation(.easeInOut(duration: Self.fadeOutSeconds)) { visible = false }
        fadeOutTask?.cancel()
        fadeOutTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.fadeOutSeconds))
            guard !Task.isCancelled else { return }
            teardown()
        }
    }

    private func teardown() {
        // A fade still in flight is answered by whatever called this — a new
        // hero, Home leaving, real playback starting — so drop it rather than
        // letting it tear down a preview that has already been replaced.
        fadeOutTask?.cancel()
        fadeOutTask = nil
        hero.trailerPlaying = false
        visible = false
        statusObserver?.invalidate()
        statusObserver = nil
        itemFailureObserver?.invalidate()
        itemFailureObserver = nil
        player?.pause()
        // Clear the item, not just pause — a paused muted player otherwise
        // stays the system "Now Playing" target and the transport overlay
        // pops up over Home on a Play/Pause press (same as the Detail page).
        player?.replaceCurrentItem(with: nil)
        player = nil
        releaseAudioIfHeld()
        if let endToken {
            NotificationCenter.default.removeObserver(endToken)
            self.endToken = nil
        }
    }
}

private struct FusionHeroHeader: View {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject var hero: HeroFocus
    let onPlay: (MetaItem) -> Void
    var playFocus: FocusState<Bool>.Binding
    /// Tall like the Detail page's backdrop — the art dominates the first
    /// screen, with the first content row peeking at the very bottom.
    var height: CGFloat = 880
    /// Where the visible slice of the backdrop sits. 0 = the middle of the
    /// image (what a plain aspect-fill gives you); 1 = its very top.
    ///
    /// Only matters when the band is SHORT. A 16:9 backdrop in a 1920x880
    /// header shows 81% of the image and a centre crop is fine, but the same
    /// art in the pinned hero's 1920x500 band shows 46% — a horizontal slice
    /// through the middle of the frame, which on a standing figure is a torso
    /// with the head cut off. Biasing the slice upward gets the composed part
    /// of the shot back without shrinking the art (nothing can show MORE of a
    /// 16:9 image across a 3.84:1 window while still filling the width).
    var artCropBias: CGFloat = 0
    /// The "TOP 10" eyebrow belongs to the rotating spotlight. The pinned hero
    /// shows whatever is highlighted — often not a top-ten title at all — so it
    /// passes false.
    var showsTopBadge = true
    /// Only the PINNED hero plays a billboard trailer. The default rotating
    /// banner stays still art — a preview restarting on every 9s rotation would
    /// never get going, and the viewer never asked the banner to move.
    var playsTrailer = false
    /// The Play button and the spotlight dots. The pinned hero has neither: it
    /// mirrors the card the viewer is already sitting on, so a "Go to Movie"
    /// button is a second way to open the thing under their thumb, and the
    /// dots count a rotation the viewer is not driving.
    var showsActions = true

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Full-bleed backdrop (the scroll ignores the safe area, so this
            // fills the whole screen width like the Detail-page backdrop).
            // The art's ALPHA fades out toward the bottom so the shared
            // ATVBackground stage shows through — an opaque blend color can
            // never match the stage's bloom and always left a seam line.
            GeometryReader { geo in
                // The subtree KEEPS ITS SHAPE whether or not the committed
                // item has art. `if let art { …everything… }` used to wrap the
                // trailer layer too, so committing an art-less item (a
                // collection-folder hero stand-in) tore the BackdropVideoView
                // representable out of the tree and re-inserted it on the
                // next commit — a UIKit focus re-resolve landing 60–220ms
                // after a focus move, mid-raise: the stranded-platter bug
                // HeroTrailerLayer's own MOUNTED-ALWAYS note describes. Only
                // the plain RemoteImage is conditional now.
                let art = hero.item?.background ?? hero.item?.poster
                // Two frames, not an offset. `RemoteImage` fills the frame
                // it is GIVEN, so the only way to move the crop is to fill
                // a taller frame (which recentres the slice further down the
                // image) and then take the TOP of that. Offsetting the
                // finished view instead would drag its clip rect along with
                // it and just leave a gap.
                //
                // The taller frame's extra height is twice the shift, and
                // the shift is measured against how far a 16:9 source
                // actually overflows this band — so `artCropBias` reads as
                // a true fraction of the distance from centre to top, and at
                // 1.0 it can never exceed the image (H + 2s ≤ the rendered
                // height for any bias ≤ 1).
                let overflow = max(0, (geo.size.width * 9 / 16 - geo.size.height) / 2)
                let shift = artCropBias * overflow
                ZStack {
                    if let art {
                        // Decorative — see the FusionHeroBar note. A full-bleed
                        // RemoteImage overflows the frame it is clipped to and
                        // stays hit-testable, which swallows a neighbouring
                        // card's context-menu hit test.
                        RemoteImage(url: art, maxPixels: PerformanceProfile.backdropPixelCap)
                            .allowsHitTesting(false)
                            .frame(width: geo.size.width, height: geo.size.height + shift * 2)
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                            .clipped()
                    }
                    // The billboard trailer draws OVER the still art and
                    // UNDER the wash/mask, so it inherits exactly the
                    // treatment the art has and the info block stays
                    // readable on top of it.
                    if playsTrailer {
                        HeroTrailerLayer(hero: hero)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                        // Left readability wash rides INSIDE the mask so it
                        // fades away with the art instead of tinting the stage.
                        .overlay(
                            LinearGradient(
                                stops: [
                                    .init(color: .black.opacity(0.72), location: 0),
                                    .init(color: .black.opacity(0.5), location: 0.22),
                                    .init(color: .black.opacity(0.25), location: 0.38),
                                    .init(color: .clear, location: 0.60)
                                ],
                                startPoint: .leading, endPoint: .trailing
                            )
                        )
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .white, location: 0),
                                    .init(color: .white, location: 0.55),
                                    .init(color: .white.opacity(0.35), location: 0.82),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .top, endPoint: .bottom
                            )
                        )
            }
            // Spotlight info — extra leading inset so text/logo stay title-safe
            // even though the art bleeds to the edge.
            ATVHeroInfoView(hero: hero, onPlay: onPlay, playFocus: playFocus,
                            showsActions: showsActions)
                .modifier(RailClearingLeading(withRail: 100, withoutRail: OrivioSpacing.lg))
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        // "TOP 10" eyebrow at the very top-left of the hero.
        .overlay(alignment: .topLeading) {
            if showsTopBadge, hero.spotlight.count > 1 {
                Text("TOP 10")
                    .font(FusionType.badge(theme.font))
                    .tracking(2)
                    .foregroundStyle(theme.palette.secondary)
                    .modifier(RailClearingLeading(withRail: OrivioSpacing.huge + 100,
                                                withoutRail: OrivioSpacing.huge + OrivioSpacing.lg))
                    .padding(.top, 64)
            }
        }
    }
}

/// The Apple TV theme's prominent spotlight hero: a tall, bottom-anchored
/// billboard (logo, rating/meta line, synopsis, and a focusable Play button)
/// over the full-bleed backdrop. Auto-rotates through the top titles when idle
/// (see `HeroFocus.rotateIfIdle`) and follows card focus while browsing.
private struct ATVHeroInfoView: View {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var hero: HeroFocus
    let onPlay: (MetaItem) -> Void
    var playFocus: FocusState<Bool>.Binding
    /// Play button + spotlight dots (see `FusionHeroHeader.showsActions`).
    var showsActions = true
    /// -1 / 1 while an invisible stepping sentinel beside the Play button
    /// holds focus for a beat (see the hero button HStack).
    @FocusState private var spotlightStep: Int?
    /// When focus last LEFT the hero's Play button — a real Left/Right press
    /// lands on a stepping sentinel within milliseconds of that. See the
    /// `spotlightStep` handler.
    @State private var heroFocusLeftAt: Date?
    @State private var contentRating: String?
    @Environment(\.railIsHidden) private var railIsHidden

    var body: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.md) {
            Spacer(minLength: 0)
            if let item = hero.item {
                content(item)
            }
        }
        .frame(height: 560, alignment: .bottomLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 40)
        .padding(.leading, OrivioSpacing.huge)
        .padding(.bottom, OrivioSpacing.md)
        .contentRating(for: hero.item, into: $contentRating)
    }

    @ViewBuilder
    private func content(_ item: MetaItem) -> some View {
        if item.type == "collection" {
            // The category's NAME — deliberately not its cover tile, which
            // reads as a stray poster floating on the billboard. Raised by the
            // height of the meta line / synopsis / button block a real title
            // renders below its logo, so "Netflix" sits where a movie's title
            // treatment sits rather than on the very bottom edge of the band.
            Text(item.name)
                .font(.system(size: 60, weight: .heavy))
                .foregroundStyle(theme.palette.textPrimary)
                .lineLimit(2)
                .shadow(color: .black.opacity(scheme == .light ? 0 : 0.4), radius: 10, y: 4)
                .padding(.bottom, 180)
        } else {
            // (The "TOP 10" eyebrow now lives at the hero's top-left corner —
            // see FusionHeroHeader.)
            // Title treatment (logo) or big text fallback.
            if let logo = item.logo {
                RemoteImage(url: logo, contentMode: .fit, alignment: .bottomLeading, maxDimension: 540)
                    .frame(width: 540, height: 180)
                    // Grounds a white logo on both a light frost and dark art.
                    .shadow(color: .black.opacity(scheme == .light ? 0.32 : 0.5),
                            radius: 16, y: 6)
            } else {
                Text(item.name)
                    .font(FusionType.heroTitle(theme.font))
                    .foregroundStyle(theme.palette.textPrimary)
                    .lineLimit(2)
                    .shadow(color: .black.opacity(scheme == .light ? 0 : 0.4), radius: 10, y: 4)
            }

            metaLine(item)

            if let description = item.description, !description.isEmpty {
                Text(description)
                    .font(FusionType.bodyText(theme.font))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(2)
                    .frame(maxWidth: 820, alignment: .leading)
            }

            // Left/Right on the Play button browse the spotlight titles via
            // two invisible focusable sentinels flanking it — each bounces
            // focus straight back after stepping. NOT `.onMoveCommand`: that
            // swallows EVERY direction on the focused view, so Down could
            // never leave the hero and the catalog rows were unreachable.
            if showsActions {
            HStack(spacing: 0) {
                // Dropped while the rail is hidden, so LEFT finds no candidate
                // here, bubbles up to RootView's `onMoveCommand`, and brings
                // the sidebar back (see `railIsHidden`). Stepping the spotlight
                // backwards costs nothing there — RIGHT still cycles it.
                if !railIsHidden {
                    Color.clear.frame(width: 1, height: 44)
                        .focusable()
                        .focused($spotlightStep, equals: -1)
                }
                ATVHeroPlayButton(title: item.type == "series" ? "Go to Show" : "Go to Movie") {
                    onPlay(item)
                }
                .focused(playFocus)
                // NOT `.onFocusChange`: `\.isFocused` resolves inside the
                // focusable Button, not on a modifier wrapped around it, so
                // that never fired and the spotlight kept rotating under a
                // focused Play button (Select then opened the wrong title).
                .onChange(of: playFocus.wrappedValue) { _, focused in
                    hero.heroButtonFocused = focused
                    if focused {
                        hero.markInteraction()
                        // HYBRID: navigating back UP to the hero is what ends
                        // the browse and resumes rolling — not `onAppear`,
                        // which also fires on every return from a detail page,
                        // where focus is restored DOWN in the rows and the
                        // static hero is still the correct thing to show.
                        // `markInteraction()` above holds the first rotation
                        // for the idle window, so nothing changes the instant
                        // focus lands here.
                        hero.resetBrowseHandoff()
                    } else {
                        heroFocusLeftAt = Date()
                    }
                }
                Color.clear.frame(width: 1, height: 44)
                    .focusable()
                    .focused($spotlightStep, equals: 1)
            }
            .onChange(of: spotlightStep) { _, step in
                guard let step else { return }
                spotlightStep = nil
                // THE ONE PLACE ANYTHING MOVES FOCUS TO THE HERO, so it answers
                // to the rule this redesign is built on: focus moves only when
                // the VIEWER navigates. The sentinels are 1pt focusable slivers
                // beside the Play button; a step is only real if the viewer was
                // ON that button a moment ago. A focus resolve that lands on a
                // sliver while they are down in the rows now steps nothing and
                // pulls nobody back to the top.
                //
                // TWO conditions for ONE question, because Play→sentinel writes
                // both `heroButtonFocused` and `heroFocusLeftAt` in the SAME
                // focus transaction as this handler, and SwiftUI does not
                // promise which of two `@FocusState` observers runs first. Ran
                // this one first, `heroButtonFocused` is still true; ran the
                // other first, the timestamp is microseconds old. Either order
                // satisfies exactly one of these — and browsing down in the
                // rows satisfies neither.
                let cameFromPlay = hero.heroButtonFocused
                    || (heroFocusLeftAt.map { Date().timeIntervalSince($0) < 0.35 } ?? false)
                if cameFromPlay { hero.stepSpotlight(by: step) }
                // The bounce is UNCONDITIONAL, and deliberately so. Reaching
                // here means the focus engine has ALREADY put focus on a 1pt
                // invisible sliver — pressing UP out of the first row can pick
                // one when the card happens to line up with it. Returning
                // early would leave focus stranded on something the viewer
                // cannot see and Select cannot use; this moves it the last
                // millimetre to the real button. It does not pull focus INTO
                // the hero — focus was already here — so the rule this
                // redesign is built on still holds. Only the SPOTLIGHT STEP is
                // gated, which is the part that was lurching on its own.
                playFocus.wrappedValue = true
            }
            .padding(.top, OrivioSpacing.xs)

            // §20.5 pagination — tracks spotlight rotation position.
            if hero.spotlight.count > 1 {
                paginationDots
                    .padding(.top, OrivioSpacing.sm)
            }
            }
        }
    }

    @ViewBuilder
    private var paginationDots: some View {
        HStack(spacing: 8) {
            ForEach(hero.spotlight.indices, id: \.self) { i in
                Capsule()
                    .fill(i == hero.spotlightIndex ? theme.palette.secondary : Color.white.opacity(0.35))
                    .frame(width: i == hero.spotlightIndex ? 24 : 7, height: 7)
            }
        }
        .animation(FusionMotion.focusEntry, value: hero.spotlightIndex)
    }

    /// Rating (green, TV-app style) then a dot-separated Year • Genre • Runtime.
    @ViewBuilder
    private func metaLine(_ item: MetaItem) -> some View {
        let segments = [contentRating, item.year, item.genres?.first, item.runtimeFormatted].compactMap { $0 }
        HStack(spacing: OrivioSpacing.sm) {
            if let rating = item.imdbRating {
                HStack(spacing: 6) {
                    Image(systemName: "star.fill").font(.system(size: 17, weight: .bold))
                    Text(rating).font(.system(size: 23, weight: .bold))
                }
                .foregroundStyle(OrivioPrimitives.success)
                if !segments.isEmpty { MetaDot() }
            }
            ForEach(Array(segments.enumerated()), id: \.offset) { index, seg in
                if index > 0 { MetaDot() }
                MetaDotText(seg)
            }
        }
    }
}

/// White capsule Play button for the Apple TV hero (reference "Go to Movie"
/// affordance). Lifts on focus with the native-feeling scale + shadow.
private struct ATVHeroPlayButton: View {
    let title: String
    let action: () -> Void

    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "play.fill").font(.system(size: 24, weight: .bold))
                Text(title).font(FusionType.button(theme.font))
            }
        }
        .buttonStyle(ATVHeroPlayButtonStyle())
    }
}

private struct ATVHeroPlayButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration)
    }

    private struct Chrome: View {
        @EnvironmentObject private var theme: ThemeManager
        @Environment(\.isFocused) private var isFocused
        let configuration: ButtonStyle.Configuration

        var body: some View {
            configuration.label
                // Focused: accent fill + the palette's text colour for it (dark
                // on White, Lavender and Mint); at rest: neutral white pill, or
                // glass on White, whose accent fill is that same white.
                .foregroundStyle(isFocused ? theme.palette.onSecondary
                                 : (restsOnGlass ? theme.palette.textPrimary : .black))
                .padding(.horizontal, 36)
                .padding(.vertical, 16)
                .background(Capsule().fill(isFocused ? theme.palette.secondary
                                           : (restsOnGlass ? Color.clear : Color.white.opacity(0.9))))
                .liquidGlassIf(restsOnGlass && !isFocused, in: Capsule())
                // Bright ring on focus so it reads as selected even over busy art.
                .overlay(
                    Capsule().strokeBorder(isFocused ? Color.white.opacity(0.95) : .clear, lineWidth: 4)
                )
                // Accent glow beneath the focused pill.
                .shadow(color: isFocused ? theme.palette.secondary.opacity(0.7) : .black.opacity(0.14),
                        radius: isFocused ? 26 : 6, y: isFocused ? 12 : 6)
                .focusLift(OrivioFocus.card, isFocused)
                .cardPressDip(configuration.isPressed)
        }

        /// Same rule as the detail page's `DetailPillButtonStyle`: White's accent
        /// fill is the white this pill rests on, so there it rests on glass.
        private var restsOnGlass: Bool { theme.palette.id == OrivioThemes.white.id }
    }
}
