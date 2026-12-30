import SwiftUI
import UIKit

struct NTVCatalogSource: Identifiable {
    let addon: InstalledAddon
    let catalog: ManifestCatalog
    let id: String
    let title: String

    init(addon: InstalledAddon, catalog: ManifestCatalog) {
        self.addon = addon
        self.catalog = catalog
        // Both inputs are immutable values. Derive their opaque identity once,
        // rather than rebuilding its string and consulting the image-key
        // cache for every ForEach/focus/router lookup.
        id = ImageCache.artworkKey("\(addon.id)#\(catalog.type)#\(catalog.id)", budget: nil)
        title = NTVFrench.catalogTitle(catalog.name ?? catalog.id.capitalized)
    }
}

/// Only visible shelves load. Focus stays inside a row and cannot republish
/// the browser or enumerate every installed manifest on each remote movement.
@MainActor final class NTVCatalogShelfModel: ObservableObject {
    static let previews = 24
    private static let requests = NTVSharedWorkPool<[MetaItem]>(limit: 3)
    @Published private(set) var items: [MetaItem] = []
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    @Published fileprivate(set) var focusRequest: NTVCatalogBrowserModel.FocusRequest?
    private var loadedAt: Date?
    var hasLoaded: Bool { loadedAt != nil }
    let source: NTVCatalogSource
    let scope: String
    private let fetch: @Sendable (NTVCatalogSource) async throws -> [MetaItem]
    init(source: NTVCatalogSource, scope: String,
         fetch: @escaping @Sendable (NTVCatalogSource) async throws -> [MetaItem] = {
             #if DEBUG
             if ProcessInfo.processInfo.arguments.contains("-ntvCatalogRetryFixture"),
                $0.catalog.id == "fixture-row-1" {
                 throw URLError(.notConnectedToInternet)
             }
             if ProcessInfo.processInfo.arguments.contains("-ntvRowLayoutFixture") {
                 let source = $0
                 return (0..<24).map { index in
                     MetaItem(id: "fixture.catalog.\(source.catalog.id).\(index)", type: source.catalog.type,
                              name: "Titre de catalogue \(index + 1)", releaseInfo: "2025")
                 }
             }
             if ProcessInfo.processInfo.arguments.contains("-ntvUpcomingCatalogFixture") {
                 return [MetaItem(id: "fixture.future.\($0.catalog.id)", type: $0.catalog.type,
                                  name: "Sortie à venir", releaseInfo: "2999", released: "2999-01-01")]
             }
             #endif
             return try await StremioAPI.catalog(addon: $0.addon, catalog: $0.catalog)
         }) { self.source = source; self.scope = scope; self.fetch = fetch }
    func load() async {
        guard !loading, loadedAt.map({ Date().timeIntervalSince($0) < 300 }) != true else { return }
        loading = true
        defer { loading = false }
        do {
            let source = self.source
            let fetch = self.fetch
            let page = try await Self.requests.value(for: "\(scope)#\(source.id)") {
                try await fetch(source)
            }
            try Task.checkCancellation()
            var seen = Set<String>()
            // A lazy filter must be pure: Collection can evaluate its predicate
            // repeatedly while finding indices. Mutating `seen` inside it made
            // its bounds inconsistent and crashed both live rows and tests.
            var preview: [MetaItem] = []
            preview.reserveCapacity(Self.previews)
            for item in page where seen.insert(item.id).inserted {
                guard !NTVAnimeLibrary.shared.contains(item) else { continue }
                preview.append(item)
                if preview.count == Self.previews { break }
            }
            items = preview
            loadedAt = Date(); failed = false
        } catch is CancellationError {} catch { failed = true }
    }
}

@MainActor final class NTVCatalogBrowserModel: ObservableObject {
    @Published private(set) var sources: [NTVCatalogSource] = []
    struct Selection: Equatable { let sourceID: String; let itemID: String }
    struct FocusRequest: Equatable {
        let sourceID: String
        let entry: ContentFocusRouter.EntryRequest
        var scrollToStart = true
    }
    // A row entry must update its shelves without republishing the entire browser.
    var requestedCategory: FocusRequest? {
        didSet {
            guard oldValue != requestedCategory else { return }
            if let oldValue, oldValue.sourceID != requestedCategory?.sourceID {
                shelves[oldValue.sourceID]?.focusRequest = nil
            }
            if let requestedCategory {
                shelves[requestedCategory.sourceID]?.focusRequest = requestedCategory
            }
        }
    }
    // Unpublished: remembering a clicked poster must not redraw the shelves.
    private(set) var lastSelection: Selection?
    private var fingerprint = ""
    private var shelves: [String: NTVCatalogShelfModel] = [:]
    private var order: [String] = []
    private var emptyVisibleSources: Set<String> = []
    func noteVisibleStart(sourceID: String, itemID: String?) {
        if itemID == nil { emptyVisibleSources.insert(sourceID) }
        else { emptyVisibleSources.remove(sourceID) }
    }
    var firstNavigableSourceID: String? {
        // When every loaded shelf is filtered out, its empty-state Categories
        // action still provides a reachable destination from the top menu.
        sources.first { !emptyVisibleSources.contains($0.id) }?.id ?? sources.first?.id
    }
    func adjacentNavigableSourceID(to sourceID: String, forward: Bool) -> String? {
        guard let index = sources.firstIndex(where: { $0.id == sourceID }) else { return nil }
        if forward {
            return sources.dropFirst(index + 1).first { !emptyVisibleSources.contains($0.id) }?.id
        }
        return sources.prefix(index).reversed().first { !emptyVisibleSources.contains($0.id) }?.id
    }
    func configure(addons: [InstalledAddon], type: String, scope: String) {
        var available = addons.flatMap { addon in
            (addon.manifest.catalogs ?? []).filter { $0.type == type && !$0.requiresExtra && !NTVAnimeDomain.contains($0) }
                .map { NTVCatalogSource(addon: addon, catalog: $0) }
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ntvCatalogThreeRowsFixture"), let addon = available.first?.addon {
            available = (0..<3).map { index in
                NTVCatalogSource(addon: addon, catalog: ManifestCatalog(type: type,
                    id: "fixture-row-\(index)", name: "Rangée de démonstration \(index + 1)",
                    extra: nil, extraRequired: nil, extraSupported: nil))
            }
        }
        #endif
        let next = scope + "#" + available.map { "\($0.id)#\($0.catalog.hashValue)" }.joined(separator: "#")
        guard next != fingerprint else { return }
        ContentFocusRouter.shared.cancelEntry(requestedCategory?.entry)
        requestedCategory = nil
        fingerprint = next; shelves = [:]; order = []; lastSelection = nil; emptyVisibleSources = []
        var seen = Set<String>()
        sources = available.filter { seen.insert($0.id).inserted }
    }
    func shelf(_ source: NTVCatalogSource) -> NTVCatalogShelfModel {
        if let cached = shelves[source.id] { return cached }
        let value = NTVCatalogShelfModel(source: source, scope: fingerprint)
        if requestedCategory?.sourceID == source.id { value.focusRequest = requestedCategory }
        shelves[source.id] = value; order.append(source.id)
        while order.count > 24 { shelves.removeValue(forKey: order.removeFirst()) }
        return value
    }
    func rememberSelection(sourceID: String, itemID: String) {
        guard sources.contains(where: { $0.id == sourceID }) else { return }
        lastSelection = Selection(sourceID: sourceID, itemID: itemID)
    }
    func forgetSelection() { lastSelection = nil }
}

struct NTVCatalogView: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.navigationIsTop) private var navigationIsTop
    @EnvironmentObject private var addons: AddonManager
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var tmdbSettings: TMDBSettingsStore
    @ObservedObject private var iptv = LiveTVSettingsStore.shared
    @ObservedObject var viewModel: NTVCatalogBrowserModel
    let mediaType: String
    let title: String
    let isAtRoot: Bool
    let onSelect: (MetaItem) -> Void
    let onPlayManually: (MetaItem, MetaVideo?) -> Void
    let onSeeAll: (InstalledAddon, ManifestCatalog, String) -> Void
    let onBackAtRoot: () -> Void
    let onOpenSettings: () -> Void
    @State private var hero = HeroFocus()
    /// Unobserved here (like `hero`): only the band's selection label redraws.
    @State private var band = NTVCatalogBandState()
    @State private var restoreSelection: NTVCatalogBrowserModel.Selection?
    @State private var restoreFocusRequest: ContentFocusRouter.EntryRequest?
    @State private var menuVisible = false
    @State private var menuSourceID: String?
    @State private var initialEntryGeneration: UInt64?
    @State private var returnToSpotlight = false
    @FocusState private var categoryFocus: String?
    @FocusState private var categoryTriggerFocused: Bool
    @FocusState private var spotlightFocused: Bool
    private var routerID: String { "ntv.catalog.\(mediaType).entry" }
    private var spotlightID: String { "ntv.catalog.\(mediaType).spotlight" }
    struct LoadInputs: Equatable {
        let profileID: Int
        let addons: [InstalledAddon]
        let playlist: String
        let destinations: Set<NTVIPTVSection>
        let untyped: NTVIPTVSection
    }
    private var loadKey: LoadInputs {
        // Keep the unchanged Array storage; focus must not rehash every manifest or rebuild the IPTV addon.
        LoadInputs(profileID: profiles.activeProfileID, addons: addons.addons,
            playlist: iptv.customPlaylistURL, destinations: iptv.destinations, untyped: iptv.untypedM3USection)
    }
    var body: some View {
        let _ = NTVRenderProbe.evaluated(.catalog)
        ZStack(alignment: .leading) {
            NTVFocusBackdrop(hero: hero, identifier: "ntv.catalog.\(mediaType).backdrop")
            ScrollViewReader { proxy in
              // Build 59 redesign: the section title and Categories form a
              // fixed band above the page. Once the recommendation has
              // scrolled away, the band also names the selected title, so the
              // presentation never disappears entirely while browsing rows.
              // Constant height: nothing below it moves when it changes.
              VStack(alignment: .leading, spacing: 0) {
                catalogBand(proxy)
                ZStack(alignment: .leading) {
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            VStack(alignment: .leading, spacing: 22) {
                                ZStack(alignment: .topTrailing) {
                                    catalogSpotlight(proxy)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        // Its own full-width section right under the
                                        // band: UIKit's Down from Categories enters it
                                        // instead of the first shelf's See all.
                                        .focusSection()
                                    // Top-menu layout keeps Categories in the page.
                                    if navigationIsTop {
                                        categoriesTrigger(proxy)
                                            .padding(.trailing, NTVViewport.horizontalInset)
                                    }
                                }
                                // Written to an object the catalog body does
                                // not observe: a row move redraws the band only.
                                .onGeometryChange(for: Bool.self) { geometry in
                                    // Once the title itself goes under the band. The page
                                    // rests near -71 on the first shelf with the side menu
                                    // (title in full) and -146 with the top menu (title gone).
                                    geometry.frame(in: .scrollView).minY < -90
                                } action: { collapsed in
                                    band.collapsed = collapsed
                                }
                            }
                            // The full header bridges the gap between the shelves and Categories.
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()
                            .id("catalogTop")
                            if viewModel.sources.isEmpty {
                                NTVEmptyCatalog(message: "Ajoutez un addon proposant des catalogues de \(title.lowercased()).", onOpenSettings: onOpenSettings)
                                    .padding(.horizontal, NTVViewport.horizontalInset)
                            }
                            ForEach(viewModel.sources) { source in
                                NTVCatalogShelf(model: viewModel.shelf(source), hero: hero,
                                    onSelect: { item in
                                        ContentFocusRouter.shared.cancelLanding()
                                        viewModel.requestedCategory = nil
                                        restoreSelection = nil; restoreFocusRequest = nil
                                        viewModel.rememberSelection(sourceID: source.id, itemID: item.id)
                                        onSelect(item)
                                    }, onPlayManually: onPlayManually,
                                    onSeeAll: onSeeAll,
                                    onBackAtRoot: onBackAtRoot,
                                    onLeftAtStart: { openCategory(source.id) }, interceptLeftEdge: navigationIsTop,
                                    onVerticalMove: { move in moveFromRow(source.id, direction: move, proxy: proxy) },
                                    restoreItemID: restoreSelection?.sourceID == source.id ? restoreSelection?.itemID : nil,
                                    restoreFocusRequest: restoreSelection?.sourceID == source.id ? restoreFocusRequest : nil)
                                    .onFirstVisibleItem { itemID in
                                        viewModel.noteVisibleStart(sourceID: source.id, itemID: itemID)
                                        guard itemID != nil, source.id == viewModel.sources.first?.id,
                                              let generation = initialEntryGeneration else { return }
                                        initialEntryGeneration = nil
                                        guard isAtRoot, generation == ContentFocusRouter.shared.interactionGeneration else { return }
                                        // Initial focus keeps the header visible; only explicit row navigation scrolls to its top.
                                        let entry = ContentFocusRouter.shared.makeEntryRequest(in: "ntv.catalog.shelf.\(source.id)")
                                        viewModel.requestedCategory = .init(sourceID: source.id, entry: entry, scrollToStart: false)
                                    }
                                    .accessibilityElement(children: .contain)
                                    .accessibilityIdentifier("ntv.catalog.shelf.\(source.id)")
                                    .id(source.id)
                            }
                        }.padding(.top, 6).padding(.bottom, 100)
                    }
                    // Vertical clipping reserves the top bar; horizontal rows
                    // retain their own focus-lift margin.
                    // A shelf scrolling under the fixed band fades into it
                    // instead of being cut (build 59 audit, P3). An overlay,
                    // not a mask: no offscreen pass over the page.
                    .overlay(alignment: .top) {
                        NTVCatalogBandScrim(state: band, darkEdge: .top).frame(height: 72)
                    }
                    .focusSection()
                    .disabled(menuVisible)
                    .overlay {
                        // Past every screen edge and over the band: no visible
                        // border. The side rail is drawn later and stays lit.
                        if menuVisible {
                            Color.black.opacity(0.3).padding(-300).allowsHitTesting(false)
                        }
                    }
                    if menuVisible {
                        // Overlay the gallery: opening the menu never changes
                        // poster sizes, row spacing or the backdrop viewport.
                        categoryPanel(proxy)
                            .frame(width: 360)
                            .padding(.leading, NTVViewport.horizontalInset)
                            .padding(.vertical, 20)
                            .transition(.opacity)
                            .zIndex(1)
                    }
                }
                .task(id: isAtRoot) {
                    ContentFocusRouter.shared.cancelEntry(restoreFocusRequest)
                    restoreFocusRequest = nil
                    restoreSelection = nil
                    guard isAtRoot else {
                        ContentFocusRouter.shared.cancelEntry(viewModel.requestedCategory?.entry)
                        viewModel.requestedCategory = nil
                        return
                    }
                    if returnToSpotlight {
                        returnToSpotlight = false
                        proxy.scrollTo("catalogTop", anchor: .top)
                        landOnSpotlight()
                        return
                    }
                    guard let selection = viewModel.lastSelection else { return }
                    ContentFocusRouter.shared.cancelEntry(viewModel.requestedCategory?.entry)
                    viewModel.requestedCategory = nil
                    restoreSelection = selection
                    restoreFocusRequest = ContentFocusRouter.shared.makeEntryRequest(
                        in: "ntv.catalog.shelf.\(selection.sourceID)", kind: .restoration)
                    if selection.sourceID != viewModel.sources.first?.id {
                        proxy.scrollTo(selection.sourceID, anchor: .top)
                    }
                }
                .onAppear {
                    ContentFocusRouter.shared.register(spotlightID) {
                        guard isAtRoot, !menuVisible, !hero.spotlight.isEmpty else { return false }
                        glide(proxy, to: "catalogTop", anchor: .top, motion: FusionMotion.pageEnter)
                        spotlightFocused = true
                        return true
                    }
                    ContentFocusRouter.shared.register(routerID) {
                        guard let first = viewModel.firstNavigableSourceID else { return false }
                        // Entering from the menu: scroll first, instantly, so the
                        // focus write never lands while the row is still gliding
                        // in from off screen (intermittent CI failure).
                        requestRow(first, proxy: proxy, animated: false); return true
                    }
                }
                .onDisappear {
                    cancelEntryRequests()
                    ContentFocusRouter.shared.unregister(routerID)
                    ContentFocusRouter.shared.unregister(spotlightID)
                }
              }
            }
        }
        .foregroundStyle(theme.palette.textPrimary)
        .ignoresSafeArea(edges: .horizontal)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { hero.localizeSummaries(with: tmdbSettings) }
        .task(id: loadKey) {
            hero.layout = .hybrid
            // A fresh tab waits for its first real poster; any intervening
            // remote command cancels this initial hand-off.
            if viewModel.sources.isEmpty {
                initialEntryGeneration = ContentFocusRouter.shared.interactionGeneration
            }
            viewModel.configure(addons: addons.catalogAddons, type: mediaType, scope: String(profiles.activeProfileID) + "#" + iptv.routingFingerprint)
            if let first = viewModel.sources.first {
                let shelf = viewModel.shelf(first)
                await shelf.load()
                guard !Task.isCancelled else { return }
                if hero.item == nil, let item = shelf.items.first { hero.focus(item) }
            }
        }
        .onChange(of: profiles.activeProfileID) { _, _ in
            cancelEntryRequests(); restoreFocusRequest = nil
            hero.clearSpotlight()
            returnToSpotlight = false; restoreSelection = nil; viewModel.requestedCategory = nil
            menuVisible = false; menuSourceID = nil; categoryFocus = nil
        }
        .onExitCommand { onBackAtRoot() }
    }
    /// Fixed above the page: the page title, the selected title once the
    /// recommendation has scrolled away, and Categories, always reachable.
    /// Down from Categories enters the recommendation section just below
    /// (owner's order, 28 Nov 2026), then the first shelf.
    private func catalogBand(_ proxy: ScrollViewProxy) -> some View {
        HStack(alignment: .center, spacing: 26) {
            Text(title).font(.system(size: 38, weight: .semibold))
                .ntvSeasonalDecor(.heading)
                .accessibilityIdentifier("ntv.catalog.\(mediaType).heading")
                #if DEBUG
                .accessibilityValue(ProcessInfo.processInfo.arguments.contains("-ntvCatalogEvaluationFixture")
                    ? String(NTVRenderProbe.snapshot()?[.catalog]?.evaluations ?? -1) : "")
                #endif
                .layoutPriority(1)
            NTVCatalogBandSelection(hero: hero, state: band)
            Spacer(minLength: 0)
            // Side-rail layout only: under a top menu, the band would sit
            // straight below it and catch the Down meant for the shelves.
            if !navigationIsTop {
                categoriesTrigger(proxy)
                    .disabled(menuVisible)
            }
        }
        .frame(minHeight: 62)
        .padding(.horizontal, NTVViewport.horizontalInset)
        .padding(.top, 26)
        .padding(.bottom, 4)
        .background { NTVCatalogBandScrim(state: band, darkEdge: .bottom) }
        .focusSection()
    }
    /// Categories, at the trailing end of the fixed band.
    @ViewBuilder
    private func categoriesTrigger(_ proxy: ScrollViewProxy) -> some View {
        if !viewModel.sources.isEmpty {
            Button {
                if let source = viewModel.lastSelection?.sourceID ?? viewModel.firstNavigableSourceID {
                    openCategory(source)
                }
            } label: {
                Label("Catégories", systemImage: "line.3.horizontal.decrease")
                    .background(NTVFocusReport { band.categoriesHoldFocus = $0 })
            }
            .buttonStyle(NTVActionButtonStyle(capsule: true))
            .focused($categoryTriggerFocused)
            .onChange(of: categoryTriggerFocused) { _, focused in
                if focused { ContentFocusRouter.shared.noteFocused(row: routerID) }
            }
            .accessibilityIdentifier("ntv.catalog.\(mediaType).openCategories")
            .onMoveCommand { direction in
                guard categoryTriggerFocused else { return }
                // Owner's order (28 Nov 2026): Categories, then the
                // recommendation just below it, then the first shelf.
                if direction == .down, !hero.spotlight.isEmpty, !menuVisible {
                    spotlightFocused = true
                } else if direction == .down, let first = viewModel.firstNavigableSourceID {
                    requestRow(first, proxy: proxy)
                } else if direction == .left, !hero.spotlight.isEmpty {
                    spotlightFocused = true
                }
            }
        }
    }
    @ViewBuilder
    private func catalogSpotlight(_ proxy: ScrollViewProxy) -> some View {
        if let first = viewModel.sources.first {
            NTVCatalogSpotlight(model: viewModel.shelf(first), hero: hero,
                focus: $spotlightFocused, band: band, mediaType: mediaType, active: isAtRoot && !menuVisible,
                onSelect: { item in
                    ContentFocusRouter.shared.cancelLanding()
                    cancelEntryRequests()
                    viewModel.requestedCategory = nil
                    returnToSpotlight = true
                    onSelect(item)
                }, onBack: onBackAtRoot, onMove: { direction in
                    if direction == .up { categoryTriggerFocused = true }
                    if direction == .down, let source = viewModel.firstNavigableSourceID {
                        requestRow(source, proxy: proxy)
                    }
                })
                .padding(.horizontal, NTVViewport.horizontalInset)
        }
    }
    private func categoryPanel(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Button {
                categoryFocus = viewModel.sources.first?.id
            } label: {
                Label("Catégories", systemImage: "line.3.horizontal.decrease")
                    .font(.system(size: 29, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(NTVCategoryButtonStyle())
            .focused($categoryFocus, equals: "header")
            .accessibilityIdentifier("ntv.catalog.\(mediaType).categories")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(viewModel.sources) { source in
                        Button { requestRow(source.id, proxy: proxy) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(source.title).font(.system(size: 29, weight: .medium)).lineLimit(2)
                                Text(source.addon.manifest.name).font(.system(size: 25))
                                    .foregroundStyle(categoryFocus == source.id ? NTVDesign.background.opacity(0.7) : NTVDesign.textSecondary)
                                    .lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(NTVCategoryButtonStyle())
                        .focused($categoryFocus, equals: source.id)
                        .accessibilityIdentifier("ntv.category.\(mediaType).\(source.id)")
                    }
                }.padding(4)
            }
            .ntvSeasonalDecor(.panel)
        }
        .padding(20).frame(maxHeight: 760)
        .background {
            RoundedRectangle(cornerRadius: 20).fill(NTVDesign.surface)
                .overlay { RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 1) }
        }
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ntv.catalog.\(mediaType).categoryPanel")
        .onChange(of: categoryFocus) { _, value in
            if value != nil { ContentFocusRouter.shared.noteFocused(row: routerID) }
        }
        .onMoveCommand { direction in
            guard let focused = categoryFocus else { return }
            if direction == .right, let source = focused == "header" ? viewModel.sources.first?.id : focused {
                requestRow(source, proxy: proxy)
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIFocusSystem.movementDidFailNotification)) { note in
            // Reaching the header from the first category is a successful Up.
            // Leave the panel only on an additional Up at its actual edge.
            guard categoryFocus == "header",
                  let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                    as? UIFocusUpdateContext,
                  context.focusHeading == .up else { return }
                menuVisible = false; categoryFocus = nil
                onBackAtRoot()
        }
        .onAppear { categoryFocus = menuSourceID ?? viewModel.sources.first?.id }
        .defaultFocus($categoryFocus, menuSourceID ?? viewModel.sources.first?.id)
        .onExitCommand { closeCategory(proxy) }
    }
    private func openCategory(_ sourceID: String) {
        ContentFocusRouter.shared.noteUserMovement()
        categoryTriggerFocused = false
        viewModel.requestedCategory = nil; restoreSelection = nil; restoreFocusRequest = nil
        menuSourceID = sourceID
        withAnimation(PerformanceSettingsStore.shared.buttonMotion(.easeOut(duration: 0.15))) {
            menuVisible = true
        }
    }
    private func closeCategory(_ proxy: ScrollViewProxy) {
        guard let sourceID = menuSourceID ?? viewModel.sources.first?.id else {
            menuVisible = false; categoryFocus = nil; return
        }
        requestRow(sourceID, proxy: proxy)
    }
    private func requestRow(_ sourceID: String, proxy: ScrollViewProxy,
                            kind: ContentFocusRouter.EntryKind = .rowStart, animated: Bool = true) {
        if initialEntryGeneration != nil { initialEntryGeneration = nil }
        let keepViewport = menuVisible && menuSourceID == sourceID
        if categoryFocus != nil { categoryFocus = nil }
        if menuVisible { menuVisible = false }
        viewModel.forgetSelection()
        if restoreSelection != nil { restoreSelection = nil }
        if restoreFocusRequest != nil { restoreFocusRequest = nil }
        // The drawer is entered from the first poster. Returning to that same
        // row needs focus only: scrollTo(.leading) would rewrite its native
        // horizontal offset and make the posters slide after the drawer closes.
        let entry = ContentFocusRouter.shared.makeEntryRequest(in: "ntv.catalog.shelf.\(sourceID)", kind: kind)
        viewModel.requestedCategory = .init(sourceID: sourceID, entry: entry, scrollToStart: !keepViewport)
        // One scroll owner per move. An Up/Down between adjacent rows is
        // scrolled by tvOS following the focus, as on Home: an app scroll on
        // top of it (instant in 58, animated in 59) fought the native one and
        // the page jumped, sometimes backwards, mid-move (TV video, build 59).
        // Only real jumps (a category chosen in the drawer) move the page here.
        if !keepViewport, kind != .orderedRow {
            if animated { glide(proxy, to: sourceID, anchor: .top, motion: FusionMotion.pageEnter) }
            else { proxy.scrollTo(sourceID, anchor: .top) }
        }
    }
    /// A remote-driven scroll glides on the app's motion curve (build 59):
    /// the plain scrollTo moved the page in one frame, which read as a jump
    /// on every Up/Down between rows. Reduce Motion keeps the instant move;
    /// returning from a detail keeps its instant restore elsewhere.
    private func glide(_ proxy: ScrollViewProxy, to id: some Hashable, anchor: UnitPoint?, motion: Animation) {
        if let animation = PerformanceSettingsStore.shared.motion(motion) {
            withAnimation(animation) { proxy.scrollTo(id, anchor: anchor) }
        } else {
            proxy.scrollTo(id, anchor: anchor)
        }
    }
    private func cancelEntryRequests() {
        ContentFocusRouter.shared.cancelEntry(viewModel.requestedCategory?.entry)
        ContentFocusRouter.shared.cancelEntry(restoreFocusRequest)
    }
    private func landOnSpotlight() {
        ContentFocusRouter.shared.landRequest(in: spotlightID,
            get: { spotlightFocused }, set: { spotlightFocused = $0 },
            landed: { hero.heroButtonHoldsFocus })
    }
    private func moveFromRow(_ sourceID: String, direction: MoveCommandDirection, proxy: ScrollViewProxy) {
        guard direction == .up || direction == .down else { return }
        NTVRenderProbe.evaluated(.catalogVerticalMove)
        if let target = viewModel.adjacentNavigableSourceID(to: sourceID, forward: direction == .down) {
            requestRow(target, proxy: proxy, kind: .orderedRow)
        } else if direction == .up {
            if navigationIsTop { onBackAtRoot() }
            else {
                cancelEntryRequests()
                viewModel.requestedCategory = nil; restoreSelection = nil; restoreFocusRequest = nil
                // The header may already be unloaded by the lazy stack, so
                // this one jump keeps its app scroll (unlike row-to-row moves).
                glide(proxy, to: "catalogTop", anchor: .top, motion: FusionMotion.pageEnter)
                // Up reaches the recommendation directly above the shelves (build 58):
                // going through Categories, then Left, was the only path and the TV
                // feedback showed it was not found. Categories stays one Up above it.
                if !hero.spotlight.isEmpty, !menuVisible {
                    landOnSpotlight()
                } else {
                    ContentFocusRouter.shared.landRequest(in: routerID,
                        get: { categoryTriggerFocused }, set: { categoryTriggerFocused = $0 },
                        landed: { band.categoriesHoldFocus })
                }
            }
        }
    }
}

/// One glazed panel, simple rows: no blur or protruding focus ring per category.
private struct NTVCategoryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Chrome(configuration: configuration) }
    private struct Chrome: View {
        @Environment(\.isFocused) private var focused
        let configuration: ButtonStyle.Configuration
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? NTVDesign.background : NTVDesign.textPrimary)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14).fill(focused ? .white.opacity(0.96) : .black.opacity(0.2)))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(focused ? 0.6 : 0.08), lineWidth: 1))
                .cardPressDip(configuration.isPressed)
        }
    }
}

private struct NTVCatalogShelf: View {
    @EnvironmentObject private var layout: HomeCatalogSettingsStore
    private enum EmptyFocus: Hashable { case retry, categories }
    @FocusState private var emptyFocus: EmptyFocus?
    @ObservedObject var model: NTVCatalogShelfModel
    let hero: HeroFocus
    let onSelect: (MetaItem) -> Void
    let onPlayManually: (MetaItem, MetaVideo?) -> Void
    let onSeeAll: (InstalledAddon, ManifestCatalog, String) -> Void
    let onBackAtRoot: () -> Void
    let onLeftAtStart: () -> Void
    var interceptLeftEdge = true
    let onVerticalMove: (MoveCommandDirection) -> Void
    private var focusRequest: ContentFocusRouter.EntryRequest? { model.focusRequest?.entry }
    private var focusScrollToStart: Bool { model.focusRequest?.scrollToStart ?? true }
    let restoreItemID: String?
    let restoreFocusRequest: ContentFocusRouter.EntryRequest?
    var firstVisibleChanged: ((String?) -> Void)?
    func onFirstVisibleItem(_ action: @escaping (String?) -> Void) -> Self {
        var copy = self; copy.firstVisibleChanged = action; return copy
    }
    var body: some View {
        Group {
            if !model.items.isEmpty {
                HomePosterRow(row: HomeRow(id: "ntv.catalog.shelf.\(model.source.id)", title: model.source.title,
                    items: model.items, addon: model.source.addon, catalog: model.source.catalog),
                    useLandscape: false, hero: hero, onSelect: onSelect,
                    onPlayManually: onPlayManually, onSeeAll: onSeeAll,
                    onBackAtStart: onBackAtRoot, accessibilityPrefix: "ntv.poster",
                    restoreItemID: restoreItemID, onVerticalMove: onVerticalMove,
                    focusFirstRequest: focusRequest,
                    restoreFocusRequest: restoreFocusRequest,
                    onLeftAtStart: interceptLeftEdge ? onLeftAtStart : nil,
                    onFirstVisibleChange: firstVisibleChanged,
                    focusFirstScroll: focusScrollToStart)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    Text(model.source.title).font(.system(size: 28, weight: .semibold))
                    if model.failed {
                        Button("Réessayer ce catalogue") {
                            ContentFocusRouter.shared.noteUserMovement(in: "ntv.catalog.shelf.\(model.source.id)")
                            Task { await model.load() }
                        }
                        .buttonStyle(NTVActionButtonStyle())
                        .focused($emptyFocus, equals: .retry)
                        .accessibilityIdentifier("ntv.catalog.retry.\(model.source.id)")
                        .onMoveCommand(perform: moveFromEmptyRow)
                    } else if model.loading { ProgressView("Chargement") }
                    else { Text("Aucun titre disponible").foregroundStyle(NTVDesign.textSecondary) }
                    if !model.loading {
                        Button(action: onLeftAtStart) {
                            Label("Catégories", systemImage: "line.3.horizontal.decrease")
                        }
                        .buttonStyle(NTVActionButtonStyle())
                        .focused($emptyFocus, equals: .categories)
                        .accessibilityIdentifier("ntv.catalog.empty.\(model.source.id)")
                        .onMoveCommand(perform: moveFromEmptyRow)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: layout.posterSize.posterWidth * 1.5 + 148, alignment: .leading)
                .padding(.horizontal, NTVViewport.horizontalInset)
                .onExitCommand(perform: onBackAtRoot)
                .onChange(of: emptyFocus) { _, focused in
                    if focused != nil { ContentFocusRouter.shared.noteFocused(row: "ntv.catalog.shelf.\(model.source.id)") }
                }
                .task(id: focusRequest) { claimEmptyEntry() }
                .onChange(of: model.loading) { _, loading in
                    if !loading { claimEmptyEntry() }
                }
            }
        }.task { await model.load() }
            .onChange(of: model.loading) { _, loading in
                if !loading && !model.failed && model.hasLoaded && model.items.isEmpty { firstVisibleChanged?(nil) }
            }
    }
    private func moveFromEmptyRow(_ direction: MoveCommandDirection) {
        ContentFocusRouter.shared.noteUserMovement(in: "ntv.catalog.shelf.\(model.source.id)")
        if direction == .up || direction == .down { onVerticalMove(direction) }
        if direction == .left { onLeftAtStart() }
    }
    private func claimEmptyEntry() {
        guard !model.loading, model.items.isEmpty, model.hasLoaded || model.failed,
              let focusRequest,
              ContentFocusRouter.shared.consumeEntry(focusRequest) else { return }
        emptyFocus = model.failed ? .retry : .categories
    }
}

/// Whether the catalog recommendation has scrolled out of view (build 59).
final class NTVCatalogBandState: ObservableObject {
    @Published var collapsed = false
    /// The focus Categories really has (NTVFocusReport); read, never observed.
    var categoriesHoldFocus = false
}

/// What the band names is not also shown, half faded, right under it.
private struct NTVUnderBand: ViewModifier {
    @ObservedObject var state: NTVCatalogBandState
    let identifier: String

    func body(content: Content) -> some View {
        content
            // UI tests also list hidden elements: the name follows the display.
            .accessibilityIdentifier(state.collapsed ? "" : identifier)
            .opacity(state.collapsed ? 0 : 1)
            .animation(PerformanceSettingsStore.shared.motion(.easeOut(duration: 0.2)), value: state.collapsed)
            .accessibilityHidden(state.collapsed)
    }
}

extension View {
    @ViewBuilder func ntvUnderBand(_ state: NTVCatalogBandState?, identifier: String = "") -> some View {
        if let state {
            modifier(NTVUnderBand(state: state, identifier: identifier))
        } else {
            accessibilityIdentifier(identifier)
        }
    }
}

/// Half of the shade where shelves pass under the band: darkest where the two
/// halves meet, clear at both ends, and gone while the recommendation shows.
private struct NTVCatalogBandScrim: View {
    @ObservedObject var state: NTVCatalogBandState
    let darkEdge: UnitPoint

    var body: some View {
        NTVTinted(fades: true) { tint in
            // Opaque where the shelves are cut, so the cut itself is never seen.
            Image(uiImage: NTVShadeMap.edge).resizable()
                .foregroundStyle(tint?.deep ?? NTVDesign.background)
                .rotationEffect(.degrees(darkEdge == .top ? 0 : 180))
        }
            // Past the screen edges, so the shade has no vertical border.
            .padding(.horizontal, -300)
            .opacity(state.collapsed ? 1 : 0)
            .animation(PerformanceSettingsStore.shared.motion(.easeOut(duration: 0.2)), value: state.collapsed)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The selected title in the fixed catalog band, shown once the full
/// presentation has scrolled away. Opacity only: the band keeps its height.
private struct NTVCatalogBandSelection: View {
    @ObservedObject var hero: HeroFocus
    @ObservedObject var state: NTVCatalogBandState
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 30
    @ScaledMetric(relativeTo: .callout) private var metaSize: CGFloat = 25

    var body: some View {
        let item = hero.item
        let visible = state.collapsed && item != nil
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            NTVLocalizedTitle(id: item?.id ?? "", type: item?.type ?? "", name: item?.name ?? "")
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(NTVDesign.textPrimary)
                .lineLimit(1)
                .accessibilityIdentifier(visible ? "ntv.catalog.band.title" : "")
            Text([item?.year, item?.genres?.prefix(2).map(NTVFrench.genre).joined(separator: " · ")]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: metaSize, weight: .medium))
                .foregroundStyle(NTVDesign.textSecondary)
                .lineLimit(1)
        }
        .padding(.leading, 26)
        .overlay(alignment: .leading) {
            Capsule().fill(NTVDesign.textSecondary.opacity(0.6)).frame(width: 3, height: 30)
        }
        .opacity(visible ? 1 : 0)
        .animation(PerformanceSettingsStore.shared.motion(.easeOut(duration: 0.2)), value: visible)
        .accessibilityHidden(!visible)
        .allowsHitTesting(false)
    }
}
