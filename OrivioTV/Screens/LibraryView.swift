import SwiftUI

/// One chip row drives the whole screen: All / Movies / Shows filter the one
/// unified grid, Plex / Jellyfin (only while that server is connected) swap
/// to the server's own library, Cloud swaps to the debrid cloud pane.
private enum LibraryFilter: String, CaseIterable {
    case all = "All", movies = "Movies", shows = "Shows", journal = "Journal",
         plex = "Plex", jellyfin = "Jellyfin", cloud = "Cloud"

    var title: String {
        switch self {
        case .all: return "Tous"
        case .movies: return "Films"
        case .shows: return "Séries"
        case .journal: return "Journal"
        case .cloud: return "Fichiers cloud"
        case .plex, .jellyfin: return rawValue
        }
    }

    var mediaServer: MediaServerKind? {
        switch self {
        case .plex: return .plex
        case .jellyfin: return .jellyfin
        default: return nil
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var posterLayout: HomeCatalogSettingsStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var progressStore: ProgressStore
    @EnvironmentObject private var watched: WatchedStore
    @EnvironmentObject private var mediaServers: MediaServerStore
    @EnvironmentObject private var addonManager: AddonManager

    let onSelect: (MetaItem) -> Void
    /// Opens the full Cloud Library screen (debrid cloud files).
    var onOpenCloud: () -> Void = {}
    /// Plays a Plex / Jellyfin item straight from the server.
    var onPlayMediaServer: (PlaybackRequest) -> Void = { _ in }
    /// Opens a Plex / Jellyfin show's episode list.
    var onOpenMediaServerShow: (MediaServerItem) -> Void = { _ in }
    /// Back pressed while already at the top of the grid: leave the screen.
    var onBackAtRoot: () -> Void = {}

    @State private var filter: LibraryFilter = .all
    @State private var sort = "Added"              // Added / Name / Recently Watched
    @FocusState private var focusedID: String?
    /// What "Choisis pour moi" has already proposed, so it does not repeat itself.
    @State private var proposed: Set<String> = []
    @State private var nothingToPropose = false
    /// The catalogs are being asked: further presses wait for the answer.
    @State private var picking = false
    /// The open "Choisis pour moi" selection; empty = the library itself.
    /// Kept here so Back from a title's page lands on the same posters.
    @State private var selection: [MetaItem] = []
    @FocusState private var pickFocused: Bool
    /// Where focus goes once that view is really on screen: a FocusState set
    /// before the view exists is dropped, and tvOS then picks the first button
    /// itself (run 50124514631 landed on "Autres idées"). `pickButtonID` = the
    /// "Choisis pour moi" button.
    @State private var pendingFocus: String?
    private static let pickButtonID = "ntv.library.pick"
    static let selectionSize = 12
    /// The genre the selection is drawn in ("" = every genre).
    @State private var pickGenre = ""
    /// What the catalogs last returned, to replace a poster set aside.
    @State private var lastPool: [MetaItem] = []
    /// Titles the viewer set aside with "Pas pour moi" (this profile).
    @State private var dismissed: Set<String> = []

    private var isNTV: Bool { theme.palette.id == NTVDesign.palette.id }
    /// The posters fill the page, like the rows of Films and the search.
    private func posterWidth(_ available: CGFloat) -> CGFloat {
        guard isNTV else { return posterLayout.posterSize.posterWidth }
        return NTVViewport.posterWidth(available: available - 2 * NTVViewport.horizontalInset,
                                       preferred: posterLayout.posterSize.posterWidth)
    }

    struct Lists {
        var all: [SavedLibraryItem] = []
        var movies: [SavedLibraryItem] = []
        var shows: [SavedLibraryItem] = []
    }
    struct Inputs: Equatable {
        let sort: String
        let profile: Int
        let animeRevision: Int
        let items: [String: SavedLibraryItem]
        /// Only for the order that reads it: playback saves change it often.
        let progress: [String: WatchProgress]?
    }
    @State private var memo = NTVMemo<Inputs, Lists>()

    private var savedItems: [String: SavedLibraryItem] {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ntvLibraryFixture") {
            let names = ["Les Marées", "Le Dernier Phare", "Nuit blanche", "Hors saison", "La Traversée", "Grand Nord"]
            return Dictionary(uniqueKeysWithValues: names.enumerated().map { index, name in
                let item = SavedLibraryItem(id: "fixture.library.\(index)", type: index.isMultiple(of: 2) ? "series" : "movie",
                                            name: name, addedAt: Date(timeIntervalSince1970: 1_700_000_000 - Double(index)))
                return (item.key, item)
            })
        }
        #endif
        return library.items
    }

    /// Up to `count` titles at random from the add-on catalogs: out, of the
    /// kind the chip asks for (`wantsSeries` nil = both), and not in
    /// `excluded` (started, seen or already saved — the library itself is no
    /// discovery). Titles not yet proposed come first; once they run out,
    /// earlier ones fill the rest.
    static func proposals<G: RandomNumberGenerator>(from items: [MetaItem], wantsSeries: Bool?, excluded: Set<String>,
                                                    proposed: Set<String>, count: Int,
                                                    using generator: inout G) -> [MetaItem] {
        let candidates = items.filter {
            (wantsSeries == nil || $0.isSeries == wantsSeries) && !excluded.contains($0.id) && !$0.isUnreleased
        }
        let fresh = candidates.filter { !proposed.contains($0.id) }.shuffled(using: &generator)
        let earlier = candidates.filter { proposed.contains($0.id) }.shuffled(using: &generator)
        return Array((fresh + earlier).prefix(count))
    }

    private static var isFixture: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-ntvLibraryFixture")
        #else
        false
        #endif
    }
    private static let fixtureGenres = ["Action", "Comedy", "Drama"]

    /// "Pas pour moi" is kept per profile; the test fixture keeps it in memory.
    private static var dismissedKey: String {
        ProfileScopedDefaults.key("ntv.library.notForMe.v1", ProfileScopedDefaults.activeProfileID)
    }
    private static func loadDismissed() -> Set<String> {
        guard !isFixture else { return [] }
        return Set(NTVSecurePreferences.standard.object(forKey: dismissedKey) as? [String] ?? [])
    }
    private func saveDismissed() {
        guard !Self.isFixture else { return }
        NTVSecurePreferences.standard.set(dismissed.sorted(), forKey: Self.dismissedKey)
    }

    /// The kind the chip asks for: nil = films and series.
    private var wantsSeries: Bool? { filter == .movies ? false : (filter == .shows ? true : nil) }

    /// The film and series catalogs Home may show (rows hidden in Settings
    /// stay out, anime has its own space), of the kind the chip asks for.
    private var eligibleCatalogs: [(addon: InstalledAddon, catalog: ManifestCatalog)] {
        var requests: [(addon: InstalledAddon, catalog: ManifestCatalog)] = []
        for addon in addonManager.catalogAddons {
            for catalog in addon.manifest.catalogs ?? [] where catalog.appearsOnHome && !NTVAnimeDomain.contains(catalog) {
                if let wantsSeries, (catalog.type == "series") != wantsSeries { continue }
                let key = HomeCatalogSettingsStore.catalogKey(addonID: addon.manifest.id, type: catalog.type, catalogID: catalog.id)
                if posterLayout.isEnabled(key: key) { requests.append((addon, catalog)) }
            }
        }
        return requests
    }

    /// The genres those catalogs can filter by, in French order.
    private var genreChoices: [String] {
        let raw = Self.isFixture ? Self.fixtureGenres : eligibleCatalogs.flatMap(\.catalog.genreOptions)
        var seen = Set<String>()
        return raw.filter { seen.insert($0).inserted }
            .sorted { NTVFrench.genre($0).localizedStandardCompare(NTVFrench.genre($1)) == .orderedAscending }
    }

    /// A few of those catalogs at random per press, in `genre` when one is set.
    private func catalogPool(genre: String) async -> [MetaItem] {
        #if DEBUG
        if Self.isFixture {
            let names = ["Le Grand Large", "Après la pluie", "Les Veilleurs", "Marée basse", "Terre d’hiver",
                         "Le Col", "Sous la glace", "L’Été suivant", "Les Phares", "Contre-jour", "La Dune",
                         "Nuit d’orage", "Le Ferry", "Au large"]
            let items = names.enumerated().map { index, name in
                let kind = Self.fixtureGenres[index % Self.fixtureGenres.count]
                return MetaItem(id: "fixture.catalog.\(kind.lowercased()).\(index)",
                                type: index.isMultiple(of: 2) ? "movie" : "series",
                                name: name, releaseInfo: "2020", genres: [kind])
            }
            return genre.isEmpty ? items : items.filter { $0.genres?.contains(genre) == true }
        }
        #endif
        let requests = eligibleCatalogs.filter { genre.isEmpty || $0.catalog.genreOptions.contains(genre) }
        let chosen = Array(requests.shuffled().prefix(6))
        let pool = await withTaskGroup(of: [MetaItem].self) { group in
            for request in chosen {
                group.addTask {
                    (try? await StremioAPI.catalog(addon: request.addon, catalog: request.catalog,
                                                   genre: genre.isEmpty ? nil : genre)) ?? []
                }
            }
            var all: [MetaItem] = []
            for await items in group { all += items }
            return all
        }
        return pool.deduplicatedByID().filter { !NTVAnimeLibrary.shared.contains($0) }
    }

    /// Started, seen, saved or set aside: never proposed.
    private var excludedTitles: Set<String> {
        watched.watchedTitleIDs
            .union(progressStore.items.values.map(\.metaID))
            .union(savedItems.values.map(\.id))
            .union(dismissed)
    }

    /// Draws a selection; `genre` (from the Genre menu) only sticks once
    /// that genre has something to propose.
    private func propose(genre: String? = nil) {
        guard !picking else { return }
        picking = true
        let opening = selection.isEmpty
        if opening { dismissed = Self.loadDismissed() }
        let genre = genre ?? pickGenre
        let wantsSeries = self.wantsSeries
        Task {
            defer { picking = false }
            let pool = await catalogPool(genre: genre)
            var generator = SystemRandomNumberGenerator()
            let picks = Self.proposals(from: pool, wantsSeries: wantsSeries, excluded: excludedTitles,
                                       proposed: proposed, count: Self.selectionSize, using: &generator)
            guard !picks.isEmpty else {
                nothingToPropose = true
                return
            }
            let ids = Set(picks.map(\.id))
            // A title coming back means the new ones ran out: start over.
            if ids.isDisjoint(with: proposed) { proposed.formUnion(ids) } else { proposed = ids }
            pickGenre = genre
            lastPool = pool
            selection = picks
            // Opening lands on the first poster; "Autres idées" keeps its focus.
            if opening { pendingFocus = picks.first?.id }
        }
    }

    /// "Pas pour moi": never proposed again on this profile; another title
    /// from the same answer takes its place.
    private func setAside(_ item: MetaItem) {
        dismissed.insert(item.id)
        saveDismissed()
        guard let index = selection.firstIndex(where: { $0.id == item.id }) else { return }
        var generator = SystemRandomNumberGenerator()
        let replacement = Self.proposals(from: lastPool, wantsSeries: wantsSeries,
                                         excluded: excludedTitles.union(selection.map(\.id)),
                                         proposed: proposed, count: 1, using: &generator).first
        if let replacement {
            // Same slot, new poster: the focus stays where it is; the binding
            // follows the title now in it.
            selection[index] = replacement
            proposed.insert(replacement.id)
            focusedID = replacement.id
        } else {
            selection.remove(at: index)
            guard !selection.isEmpty else { closeSelection(); return }
            // The next title moves into this slot (the last slot goes).
            focusedID = selection[min(index, selection.count - 1)].id
        }
    }

    /// Runs `focus` on the next turn, once the view that just appeared is
    /// part of the focus engine's tree.
    private func focusIfPending(_ id: String, _ focus: @escaping () -> Void) {
        guard pendingFocus == id else { return }
        pendingFocus = nil
        DispatchQueue.main.async(execute: focus)
    }

    private func restoreSetAside() {
        dismissed = []
        saveDismissed()
    }

    private func closeSelection() {
        selection = []
        pickGenre = ""
        pendingFocus = Self.pickButtonID
    }

    /// "12 films de vos catalogues" under the selection's title.
    private var selectionLine: String {
        let count = selection.count
        let kind = selection.allSatisfy(\.isSeries) ? "série"
            : (selection.contains(where: \.isSeries) ? "titre" : "film")
        return "\(count) \(kind)\(count == 1 ? "" : "s") de vos catalogues"
    }

    private var lists: Lists {
        let inputs = Inputs(sort: sort, profile: ProfileScopedDefaults.activeProfileID,
                            animeRevision: NTVAnimeLibrary.shared.revision, items: savedItems,
                            progress: sort == "Recently Watched" ? progressStore.items : nil)
        return memo(inputs) { Self.lists(inputs) { NTVAnimeLibrary.shared.contains($0) } }
    }

    static func lists(_ inputs: Inputs, isAnime: (MetaItem) -> Bool) -> Lists {
        var items = inputs.items.values.sorted { $0.addedAt > $1.addedAt }
            .filter { !isAnime($0.metaItem) }
        switch inputs.sort {
        case "Name":
            // As a person reads it: "Élite" with the E, "Saison 10" after 9.
            items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case "Recently Watched":
            // Latest Continue Watching activity per title; unwatched titles
            // keep their added order at the bottom.
            let lastWatched = Dictionary(
                (inputs.progress ?? [:]).values.map { ($0.metaID, $0.updatedAt) },
                uniquingKeysWith: max
            )
            items.sort {
                let a = lastWatched[$0.id] ?? .distantPast
                let b = lastWatched[$1.id] ?? .distantPast
                return a == b ? $0.addedAt > $1.addedAt : a > b
            }
        default:
            break
        }
        return Lists(all: items, movies: items.filter { !$0.metaItem.isSeries },
                     shows: items.filter { $0.metaItem.isSeries })
    }

    /// "12 movies · 8 shows" beside the title.
    private func countLine(movies: Int, shows: Int) -> String? {
        guard movies + shows > 0 else { return nil }
        var parts: [String] = []
        if movies > 0 { parts.append("\(movies) film\(movies == 1 ? "" : "s")") }
        if shows > 0 { parts.append("\(shows) série\(shows == 1 ? "" : "s")") }
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        // Derived ONCE per body pass. These used to be chained computed
        // properties (`sorted` → `savedMovies`/`savedShows` → `visibleItems`
        // → `countLine`), and one pass touched the chain 6–8 times — each
        // touch re-sorting the whole library. `focusedID` is `@FocusState`
        // on this view, so every D-pad move in the grid pays a body pass;
        // on an A8 with a few hundred saved items that was per-press jank.
        let lists = self.lists
        let movies = lists.movies, shows = lists.shows
        let visibleItems: [SavedLibraryItem] = {
            switch filter {
            case .movies: return movies
            case .shows: return shows
            default: return lists.all
            }
        }()
        GeometryReader { geometry in
            let width = posterWidth(geometry.size.width)
            let columns = [GridItem(.adaptive(minimum: width, maximum: width),
                                    spacing: isNTV ? NTVViewport.posterGap : OrivioSpacing.lg, alignment: .top)]
        ZStack {
            ATVBackground()
            ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: OrivioSpacing.lg) {
                    if !selection.isEmpty {
                        header(title: "Choisis pour moi", countLine: selectionLine)
                        selectionActions()
                        LazyVGrid(columns: columns, alignment: .leading, spacing: OrivioSpacing.xl) {
                            // Slots, not titles: « Pas pour moi » swaps a slot's poster
                            // while the hold menu is still up, and the menu then hands
                            // focus back to that same slot. With the title as identity
                            // the slot vanished and nothing kept focus (run 50414338366).
                            ForEach(Array(selection.enumerated()), id: \.offset) { _, item in
                                GridPosterCell(item: item, captionWidth: width, onSelect: onSelect,
                                               gridFocus: $focusedID, onNotForMe: { setAside(item) })
                                    .onAppear { focusIfPending(item.id) { focusedID = item.id } }
                            }
                        }
                        .pageInset()
                        .padding(.bottom, OrivioSpacing.huge)
                        .focusSection()
                    } else {
                    header(title: "Bibliothèque", countLine: countLine(movies: movies.count, shows: shows.count))
                    chipRow()
                    if filter == .cloud {
                        cloudPane
                    } else if filter == .journal {
                        NTVJournalPane()
                    } else if let kind = filter.mediaServer {
                        MediaServerPane(kind: kind, onPlay: onPlayMediaServer, onOpenShow: onOpenMediaServerShow)
                    } else if visibleItems.isEmpty {
                        OrivioEmptyState(icon: "bookmark",
                                        title: emptyTitle,
                                        message: "Ajoutez des titres avec le bouton + sur leur fiche pour les retrouver ici.")
                            .frame(height: 460)
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: OrivioSpacing.xl) {
                            // Identified by the store's own type|id key: one
                            // title saved under two types (`series`/`tv`, or a
                            // `tmdb:<n>` that names a movie AND a show) would
                            // otherwise be a duplicate `ForEach` identifier —
                            // undefined in SwiftUI, and it crashes the tvOS
                            // focus engine.
                            ForEach(visibleItems, id: \.key) { item in
                                GridPosterCell(
                                    item: item.metaItem,
                                    captionWidth: width,
                                    onSelect: onSelect,
                                    gridFocus: $focusedID
                                )
                                .id(item.id)
                            }
                        }
                        .pageInset()
                        .padding(.bottom, OrivioSpacing.huge)
                        .focusSection()
                    }
                    }
                }
                .padding(.top, OrivioSpacing.xl)
            }
            .scrollClipDisabled()
            .onExitCommand {
                // Back closes the selection first, onto its button.
                if selection.isEmpty { backToTop(proxy, firstID: visibleItems.first?.id) } else { closeSelection() }
            }
            }
        }
        }
        .alert("Rien de nouveau à proposer", isPresented: $nothingToPropose) {
            Button("Revenir à la bibliothèque", role: .cancel) {}
        } message: {
            Text("Vos catalogues n’ont renvoyé aucun titre sorti que vous n’ayez pas déjà commencé, vu ou enregistré. Réessayez plus tard.")
        }
        // A server tab whose server was disconnected falls back to All.
        .onChange(of: mediaServers.connected) { _, connected in
            if let kind = filter.mediaServer, !connected.contains(kind) { filter = .all }
        }
    }

    /// The chips on offer: a server tab only while that server is connected.
    private var filters: [LibraryFilter] {
        LibraryFilter.allCases.filter { f in
            guard let kind = f.mediaServer else { return true }
            return mediaServers.connected.contains(kind)
        }
    }

    private var emptyTitle: String {
        switch filter {
        case .movies: return "Aucun film enregistré"
        case .shows: return "Aucune série enregistrée"
        default: return "Votre bibliothèque est vide"
        }
    }

    /// Back deep in the grid scrolls to (and focuses) the first poster; a second
    /// Back — already at the top — leaves the screen via `onBackAtRoot`.
    private func backToTop(_ proxy: ScrollViewProxy, firstID: String?) {
        // `focusedID` is nil while the chips / Sort pill hold focus — Back from
        // there leaves the screen; it used to yank focus down into the grid.
        guard let first = firstID, let focused = focusedID, focused != first else {
            onBackAtRoot(); return
        }
        withAnimation(FusionMotion.focusMove) { proxy.scrollTo(first, anchor: .top) }
        DispatchQueue.main.async { focusedID = first }
    }

    /// "Autres idées" draws a new selection, Genre narrows it, and titles set
    /// aside can be brought back. Back (the remote) closes the selection.
    private func selectionActions() -> some View {
        let genres = genreChoices
        return HStack(spacing: OrivioSpacing.md) {
            Button { propose() } label: {
                Label(picking ? "Recherche…" : "Autres idées", systemImage: "dice")
            }
            .buttonStyle(NTVActionButtonStyle(capsule: true))
            .accessibilityIdentifier("ntv.library.pick.again")
            // Its focus lift must not reach the Genre pill.
            .padding(.trailing, OrivioSpacing.xl)
            if !genres.isEmpty {
                OrivioDropdown(
                    title: "Genre",
                    selection: pickGenre,
                    options: [OrivioDropdownOption("", "Tous les genres")]
                        + genres.map { OrivioDropdownOption($0, NTVFrench.genre($0)) },
                    triggerWidth: 380
                ) { if $0 != pickGenre { propose(genre: $0) } }
                .accessibilityIdentifier("ntv.library.pick.genre")
            }
            Spacer()
            if !dismissed.isEmpty {
                Button(action: restoreSetAside) {
                    Label(dismissed.count == 1 ? "Remettre le titre écarté"
                                               : "Remettre les \(dismissed.count) titres écartés",
                          systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(NTVActionButtonStyle(capsule: true))
                .accessibilityIdentifier("ntv.library.pick.restore")
            }
        }
        .pageInset()
        .focusSection()
    }

    private func header(title: String, countLine: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .accessibilityIdentifier("ntv.library.heading")
                .font(isNTV ? NTVDesign.pageTitle : FusionType.pageTitle(theme.font))
                .foregroundStyle(theme.palette.textPrimary)
            if let countLine {
                Text(countLine)
                    .font(FusionType.metadata(theme.font))
                    .foregroundStyle(theme.palette.textTertiary)
                    .padding(.leading, OrivioSpacing.sm)
            }
            Spacer()
            if theme.palette.id != NTVDesign.palette.id {
                NTVWordmark(size: 40)
            }
        }
        .pageInset()
    }

    /// One row drives everything: All / Movies / Shows / Cloud chips on the
    /// left, the Sort pill on the right.
    private func chipRow() -> some View {
        HStack(spacing: OrivioSpacing.md) {
            ForEach(filters, id: \.self) { f in
                Button { filter = f } label: {
                    LibraryChip(title: f.title, selected: filter == f)
                }
                .buttonStyle(PlainCardButtonStyle())
                .accessibilityIdentifier("ntv.library.filter.\(f.rawValue)")
            }
            Spacer()
            if filter != .cloud, filter != .journal, filter.mediaServer == nil {
                // From the add-on catalogs, of the kind the chip shows.
                Button { propose() } label: {
                    Label(picking ? "Recherche…" : "Choisis pour moi", systemImage: "dice")
                }
                .buttonStyle(NTVActionButtonStyle(capsule: true))
                .focused($pickFocused)
                .onAppear { focusIfPending(Self.pickButtonID) { pickFocused = true } }
                .accessibilityIdentifier("ntv.library.pick")
                // Its focus lift must not reach the Sort pill.
                .padding(.trailing, OrivioSpacing.xl)
                OrivioDropdown(
                    title: "Trier par",
                    selection: sort,
                    options: [
                        OrivioDropdownOption("Added", "Date d’ajout"),
                        OrivioDropdownOption("Name", "Nom"),
                        OrivioDropdownOption("Recently Watched", "Vus récemment")
                    ],
                    triggerWidth: 380
                ) { sort = $0 }
            }
        }
        .pageInset()
        .focusSection()
    }

    private var cloudPane: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.lg) {
            OrivioEmptyState(icon: "externaldrive.connected.to.line.below",
                            title: "Fichiers de vos services de débridage",
                            message: "Retrouvez les fichiers de vos comptes Real-Debrid, Premiumize, TorBox ou AllDebrid.")
                .frame(maxWidth: .infinity)
            // Left-aligned under the chips so focus drops straight down onto it
            // (a centered button forces a sideways hop).
            Button(action: onOpenCloud) {
                SeeAllLabel(text: "Ouvrir les fichiers cloud")
            }
            .buttonStyle(PlainCardButtonStyle())
        }
        .frame(maxWidth: .infinity, minHeight: 460, alignment: .leading)
        .pageInset()
    }
}

/// A Liquid Glass filter chip: glass in every state, accent tint + accent ring
/// when selected, white ring + lift while focused.
private struct LibraryChip: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let title: String
    let selected: Bool

    var body: some View {
        if theme.palette.id == NTVDesign.palette.id { NTVChip(title: title, selected: selected) }
        else { legacyChip }
    }

    private var legacyChip: some View {
        Text(title)
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(selected ? theme.palette.onAccentTint : theme.palette.textSecondary)
            .padding(.horizontal, OrivioSpacing.xl)
            .padding(.vertical, OrivioSpacing.sm)
            .background {
                if selected {
                    Capsule().fill(theme.palette.secondary.opacity(0.30))
                }
            }
            .liquidGlassIf(!selected, in: Capsule())
            .overlay(Capsule().strokeBorder(
                isFocused ? Color.white.opacity(0.9)
                          : (selected ? theme.palette.secondary.opacity(0.7) : .clear),
                lineWidth: 3))
            .shadow(color: isFocused ? .black.opacity(0.35) : .clear, radius: isFocused ? 16 : 0, y: 6)
            .focusLift(OrivioFocus.card, isFocused)
            .animation(PerformanceSettingsStore.shared.buttonMotion(FusionMotion.focusEntry),
                       value: isFocused)
    }
}
