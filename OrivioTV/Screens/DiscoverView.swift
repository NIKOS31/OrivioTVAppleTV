import SwiftUI

@MainActor
final class DiscoverViewModel: ObservableObject {
    @Published var items: [MetaItem] = []
    @Published var isLoading = false
    @Published var reachedEnd = false
    private var seen = Set<String>()
    private var current: (addon: InstalledAddon, catalog: ManifestCatalog)?
    private var genre: String?
    /// Bumped by every `reset`. The grid's "load the next page" trigger lives on
    /// the last cell and fires an unstructured Task that nothing cancels, so a
    /// page request routinely outlives the selection that started it.
    private var generation = 0
    /// Set by `reset`, cleared when the replacement's first page lands.
    private var replacingSelection = false

    func reset(addon: InstalledAddon, catalog: ManifestCatalog, genre: String?) async {
        // `.task(id:)` re-runs on every re-appearance with the SAME key (a
        // return from a poster's Detail page). Nothing changed: keep the pages
        // and the focused cell instead of snapping back to page one.
        if let current, current.addon.id == addon.id, current.catalog.id == catalog.id,
           current.catalog.type == catalog.type,   // Cinemeta: {movie,"top"} vs {series,"top"}
           self.genre == genre, !items.isEmpty {
            return
        }
        generation += 1
        current = (addon, catalog)
        self.genre = genre
        // Deliberately NOT clearing `items` here. Doing so replaced the grid the
        // viewer was reading with a spinner for a whole network round trip and
        // destroyed the focused cell with it — focus then landed wherever the
        // engine could find it. The outgoing results stay until the first page
        // of the new selection actually arrives (see `loadMore`).
        seen = []
        reachedEnd = false
        replacingSelection = true
        // Deliberately NOT waiting on the in-flight page: `loadMore` is gated on
        // `isLoading`, so leaving it set meant the new selection never fetched
        // anything. The grid was then empty, and the only thing that retriggers
        // a load is the last cell appearing — of which there were none, so
        // "Nothing here" stuck until the selectors were changed again.
        isLoading = false
        await loadMore()
    }

    func loadMore() async {
        guard let current, !isLoading, !reachedEnd else { return }
        let token = generation
        isLoading = true
        // `reset` deliberately keeps the OUTGOING selection's items on screen
        // (so the grid doesn't blank and lose focus), which means `items.count`
        // is the previous catalog's length until the first new page lands.
        // Paging from it skipped that many entries of the NEW catalog: switch
        // genre after scrolling 400 items into a catalog with fewer than 400
        // and the first request returns empty, which latches `reachedEnd` and
        // shows "Nothing here" for a catalog that has content — with no last
        // cell left to retrigger a load.
        let offset = replacingSelection ? 0 : items.count
        // nil = the request FAILED (timeout, network blip): not the end of
        // the catalog, and not an empty selection — leave everything as it
        // was so the trigger cell (or a selector wiggle) can try again,
        // instead of latching `reachedEnd` on a page that never arrived.
        let fetched = try? await StremioAPI.catalog(
            addon: current.addon, catalog: current.catalog,
            genre: genre, skip: offset
        )
        // The selection changed while this page was loading. Its items belong to
        // a catalog nobody is looking at, and its emptiness (a cancelled request
        // returns []) must not mark the NEW selection as finished. Leave
        // `isLoading` alone too — it now belongs to the newer request.
        guard token == generation else { return }
        isLoading = false
        guard let page = fetched else { return }
        // First page of a NEW selection: this is the moment to replace what is
        // on screen, so the swap happens once, with content, instead of via an
        // empty grid.
        if items.isEmpty || replacingSelection {
            replacingSelection = false
            items = []
        }
        // Keyed on `id` alone — the grid's `ForEach` identifies rows by
        // `MetaItem.id`, and the same title typed `series` by one addon and
        // `tv` by another would otherwise land twice under one identifier.
        let fresh = page.filter { seen.insert($0.id).inserted }
        if fresh.isEmpty { reachedEnd = true } else { items.append(contentsOf: fresh) }
    }
}

/// Browse-by-catalog screen with Type / Catalog / Genre selectors and a
/// paginated poster grid, matching the APK's Discover screen (opened from the
/// Search compass button).
struct DiscoverView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var posterLayout: HomeCatalogSettingsStore
    @EnvironmentObject private var addonManager: AddonManager
    @StateObject private var viewModel = DiscoverViewModel()

    let onSelect: (MetaItem) -> Void

    @State private var type = "Film"          // Movie / Series
    @State private var catalogIndex = 0
    @State private var genre = ""              // "" = Default (no filter)
    @FocusState private var focusedID: String?
    @State private var unavailableUntil: [String: Date] = [:]
    @Environment(\.dismiss) private var dismiss

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: posterLayout.posterSize.posterWidth, maximum: posterLayout.posterSize.posterWidth), spacing: OrivioSpacing.lg, alignment: .top)] }

    private var stremioType: String { type == "Séries" || type == "Series" ? "series" : "movie" }
    private struct Inputs: Equatable {
        let profile: Int
        let animeRevision: Int
        let hideUnreleased: Bool
        let items: [MetaItem]
    }
    @State private var memo = NTVMemo<Inputs, [MetaItem]>()
    /// Read it ONCE per body pass: the focus lives on this view, and every cell
    /// that appeared used to filter the whole catalogue again on its own.
    private var displayedItems: [MetaItem] {
        let inputs = Inputs(profile: ProfileScopedDefaults.activeProfileID,
                            animeRevision: NTVAnimeLibrary.shared.revision,
                            hideUnreleased: posterLayout.hideUnreleasedContent, items: viewModel.items)
        let items = memo(inputs) {
            inputs.items.filter {
                !NTVAnimeLibrary.shared.contains($0, profile: inputs.profile) &&
                (!inputs.hideUnreleased || !$0.isUnreleased)
            }
        }
        guard posterLayout.hideUnavailableSources, !unavailableUntil.isEmpty else { return items }
        let now = Date()
        return items.filter { (unavailableUntil[$0.id] ?? .distantPast) <= now || $0.id == focusedID }
    }

    /// Catalogs of the selected type, across installed add-ons (no search-only).
    private var catalogs: [(addon: InstalledAddon, catalog: ManifestCatalog)] {
        addonManager.catalogAddons.flatMap { addon in
            (addon.manifest.catalogs ?? [])
                .filter { $0.type == stremioType && !$0.requiresExtra && !NTVAnimeDomain.contains($0) }
                .map { (addon, $0) }
        }
    }


    var body: some View {
        // Derived ONCE per body pass. `catalogs` flatMaps every installed
        // addon's manifest, and the body used to touch it four times per pass
        // (dropdown options, `selected` twice, `reloadKey`) — `focusedID` is
        // `@FocusState` here, so a 40-addon install paid thousands of struct
        // copies per D-pad move in the grid on an A8.
        let catalogs = self.catalogs
        let displayed = displayedItems
        let selected: (addon: InstalledAddon, catalog: ManifestCatalog)? =
            catalogs.isEmpty ? nil : catalogs[min(catalogIndex, catalogs.count - 1)]
        ZStack {
            ATVBackground()
            ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: OrivioSpacing.lg) {
                    Text("Découvrir")
                        .font(FusionType.pageTitle(theme.font))
                        .foregroundStyle(theme.palette.textPrimary)
                        .padding(.leading, OrivioSpacing.huge)

                    HStack(spacing: OrivioSpacing.lg) {
                        OrivioDropdown(
                            title: "Type",
                            selection: type,
                            options: [OrivioDropdownOption("Film"), OrivioDropdownOption("Séries")],
                            triggerWidth: 380
                        ) { type = $0; catalogIndex = 0; genre = "" }

                        OrivioDropdown(
                            title: "Catalogue",
                            selection: String(catalogIndex),
                            options: catalogs.enumerated().map { index, entry in
                                OrivioDropdownOption(String(index), entry.catalog.name ?? entry.catalog.id.capitalized)
                            },
                            triggerWidth: 460
                        ) { catalogIndex = Int($0) ?? 0; genre = "" }

                        OrivioDropdown(
                            title: "Genre",
                            selection: genre,
                            options: [OrivioDropdownOption("", "Par défaut")]
                                + (selected?.catalog.genreOptions ?? []).map { OrivioDropdownOption($0) },
                            triggerWidth: 380
                        ) { genre = $0 }
                    }
                    .padding(.horizontal, OrivioSpacing.huge)

                    if viewModel.items.isEmpty && viewModel.isLoading {
                        OrivioLoadingView(label: "Chargement").frame(height: 420)
                    } else if viewModel.items.isEmpty {
                        OrivioEmptyState(icon: "safari", title: "Aucun titre disponible",
                                        message: "Ce catalogue est vide. Ajoutez d’autres addons dans les réglages.")
                            .frame(height: 420)
                    } else {
                        if displayed.isEmpty {
                            Text("Aucun titre correspondant aux filtres.").foregroundStyle(theme.palette.textSecondary)
                                .padding(.horizontal, OrivioSpacing.huge)
                            Button("Vérifier la suite du catalogue") { Task { await viewModel.loadMore() } }
                                .buttonStyle(NTVActionButtonStyle())
                                .padding(.horizontal, OrivioSpacing.huge)
                        }
                        LazyVGrid(columns: columns, alignment: .leading, spacing: OrivioSpacing.xl) {
                            ForEach(displayed) { item in
                                GridPosterCell(
                                    item: item,
                                    captionWidth: posterLayout.posterSize.posterWidth,
                                    onSelect: onSelect,
                                    gridFocus: $focusedID
                                )
                                .id(item.id)
                                .onAppear {
                                    if item.id == displayed.last?.id {
                                        Task { await viewModel.loadMore() }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, OrivioSpacing.huge)
                        .padding(.bottom, OrivioSpacing.huge)
                    }
                }
                .padding(.top, OrivioSpacing.xl)
            }
            .scrollClipDisabled()
            .onExitCommand { backToTop(proxy) }
            }
        }
        .background {
            if posterLayout.hideUnavailableSources {
                NTVAvailabilityObserver(items: viewModel.items, focusedID: focusedID,
                    hideUpcoming: posterLayout.hideUnreleasedContent, unavailableUntil: $unavailableUntil)
            }
        }
        .task(id: "\(type)#\(catalogIndex)#\(selected?.catalog.id ?? "")#\(genre)") {
            if let sel = selected {
                await viewModel.reset(addon: sel.addon, catalog: sel.catalog,
                                      genre: genre.isEmpty ? nil : genre)
            }
        }
    }

    /// Back deep in the grid scrolls to (and focuses) the first poster; a second
    /// Back — already at the top — pops back to the previous screen.
    private func backToTop(_ proxy: ScrollViewProxy) {
        // `focusedID` is nil while the selector pills hold focus — Back from
        // there pops the screen; it used to yank focus down into the grid.
        guard let first = displayedItems.first?.id, let focused = focusedID, focused != first else {
            dismiss(); return
        }
        withAnimation(FusionMotion.focusMove) { proxy.scrollTo(first, anchor: .top) }
        DispatchQueue.main.async { focusedID = first }
    }

}
