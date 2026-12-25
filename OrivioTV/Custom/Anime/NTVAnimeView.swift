import SwiftUI

@MainActor
final class NTVAnimeModel: ObservableObject {
    typealias Loader = @Sendable (NTVAnimeRequest, Int) async throws -> NTVAnimeFeed
    struct Snapshot {
        var feed = NTVAnimeFeed(entries: [], hasMore: false)
        var visibleEntries: [NTVAnimeEntry] = []
        var loading = false
        var loadingMore = false
        var errorMessage: String?
        var paginationError: String?
        var pageLimitReached = false
    }
    @Published private(set) var snapshot = Snapshot()
    var feed: NTVAnimeFeed { snapshot.feed }
    var loading: Bool { snapshot.loading }
    var errorMessage: String? { snapshot.errorMessage }
    private let loader: Loader
    private var selection: NTVAnimeRequest?
    private(set) var page = 0
    private var following: Set<Int>?
    private var paginationTask: Task<Void, Never>?
    private var revision = UUID()
    private var refreshToken = 0

    init(loader: @escaping Loader = { request, page in
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ntvAnimeFixture") || NTVAnimeFixture.directPlayback {
            return NTVAnimeFixture.feed(for: request, page: page)
        }
        #endif
        return try await NTVAnimeService.shared.load(request, page: page)
    }) { self.loader = loader }

    func filterFollowing(_ ids: Set<Int>?) {
        guard following != ids else { return }
        following = ids
        var next = snapshot
        next.visibleEntries = visible(next.feed.entries)
        snapshot = next
    }
    private func visible(_ entries: [NTVAnimeEntry]) -> [NTVAnimeEntry] {
        guard let following else { return entries }
        return entries.filter { following.contains($0.media.id) }
    }
    func suspend() {
        revision = UUID()
        paginationTask?.cancel(); paginationTask = nil
        var next = snapshot
        next.loading = false; next.loadingMore = false
        snapshot = next
    }
    func load(_ request: NTVAnimeRequest, refresh: Int = 0) async {
        // Returning from a detail cover must keep the loaded pages and IDs.
        if selection == request, page > 0, refreshToken == refresh, snapshot.errorMessage == nil { return }
        paginationTask?.cancel(); paginationTask = nil
        let current = UUID()
        revision = current
        selection = request; refreshToken = refresh; page = 0
        snapshot = Snapshot(loading: true)
        do {
            let value = try await loader(request, 1)
            guard !Task.isCancelled, revision == current else { return }
            page = 1
            snapshot = Snapshot(feed: value, visibleEntries: visible(value.entries))
        } catch {
            guard revision == current else { return }
            snapshot = Snapshot(errorMessage: error is CancellationError || Task.isCancelled ? nil : Self.message(error))
        }
    }
    func requestMore() {
        guard paginationTask == nil, !snapshot.loading, !snapshot.loadingMore, snapshot.feed.hasMore else { return }
        let current = revision
        paginationTask = Task { [weak self] in
            guard let self else { return }
            await self.loadMore()
            if self.revision == current { self.paginationTask = nil }
        }
    }
    func loadMore() async {
        guard let selection, page > 0, page < NTVAnimeService.maximumPages,
              !snapshot.loading, !snapshot.loadingMore, snapshot.feed.hasMore else { return }
        let current = revision, requestedPage = page + 1
        var next = snapshot
        next.loadingMore = true; next.paginationError = nil
        snapshot = next
        do {
            let value = try await loader(selection, requestedPage)
            guard !Task.isCancelled, revision == current else { return }
            var seen = Set(snapshot.feed.entries.map(\.id))
            let entries = snapshot.feed.entries + value.entries.filter { seen.insert($0.id).inserted }
            page = requestedPage
            let capped = page == NTVAnimeService.maximumPages && value.hasMore
            snapshot = Snapshot(feed: NTVAnimeFeed(entries: entries, hasMore: value.hasMore && !capped),
                visibleEntries: visible(entries), pageLimitReached: capped)
        } catch {
            guard revision == current else { return }
            var failed = snapshot
            failed.loadingMore = false
            failed.paginationError = error is CancellationError || Task.isCancelled ? nil : Self.message(error)
            snapshot = failed
        }
    }
    private static func message(_ error: Error) -> String {
        (error as? NTVAnimeError) == .limited
            ? "AniList limite temporairement les demandes. Patientez un peu avant de réessayer."
            : "Impossible de charger les informations des animés pour le moment."
    }
}

struct NTVAnimeView: View {
    private enum Section: String, CaseIterable { case season = "Cette saison", calendar = "Planning", library = "Ma liste" }
    @StateObject private var model = NTVAnimeModel()
    @State private var section: Section = .season
    // A calendar snapshot is seeded once, then refreshed on foreground entry.
    @State private var days = NTVAnimeDay.week(containing: Date())
    @State private var selectedDay = Calendar.current.startOfDay(for: Date())
    @State private var seasonRequest = NTVAnimeRequest.season(at: Date())
    @State private var followsCurrentSeason = true
    @State private var followsCurrentWeek = true
    @State private var followingOnly = false
    @State private var selection: NTVAnimeMedia?
    @State private var opening: NTVAnimeMedia?
    @State private var selectedEntryID: String?
    @State private var pendingSearch: String?
    @State private var refresh = 0
    @State private var featuredIndex = 0
    @FocusState private var featuredFocused: Bool
    @FocusState private var focus: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ntvBackdropCanvas) private var canvas
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var addonManager: AddonManager
    @ObservedObject private var follows = NTVAnimeFollows.shared
    let onSearch: (String) -> Void
    let onOpenItem: (MetaItem) -> Void
    let onBackAtRoot: () -> Void

    private var request: NTVAnimeRequest {
        if section == .calendar, let day = days.first(where: { $0.contains(selectedDay) }) { return .day(day) }
        return seasonRequest
    }
    private var requestID: String { request.cacheKey + ".\(refresh).p\(profiles.activeProfileID)" }
    private var profileFollowing: Set<Int>? { section == .calendar && followingOnly ? follows.ids(profile: profiles.activeProfileID) : nil }
    private var followingRevision: String { "\(profiles.activeProfileID).\(follows.revision).\(followingOnly).\(section.rawValue)" }
    private var featuredEntries: [NTVAnimeEntry] { Array(model.feed.entries.prefix(6)) }
    private var featuredEntry: NTVAnimeEntry? {
        let entries = featuredEntries
        return entries.isEmpty ? nil : entries[featuredIndex % entries.count]
    }
    private var usesSharedBackdrop: Bool { theme.palette.id == NTVDesign.palette.id }
    private var canRotateFeatured: Bool {
        section == .season && scenePhase == .active && !reduceMotion && !featuredFocused
            && !model.loading && selection == nil && opening == nil && featuredEntries.count > 1
            && (focus == nil || focus == Section.season.rawValue)
    }
    private func reportFeaturedBackdrop() {
        guard usesSharedBackdrop else { return }
        canvas?.update("ntv.anime.backdrop", url: section == .season ? featuredEntry?.media.backdrop : nil)
    }
    private func stepFeatured(_ delta: Int) {
        guard !featuredEntries.isEmpty else { return }
        featuredIndex = (featuredIndex + delta + featuredEntries.count) % featuredEntries.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 20) {
                Text("Animés").font(.system(size: 38, weight: .semibold))
                    .accessibilityIdentifier("ntv.anime.heading")
                Spacer()
                ForEach(Section.allCases, id: \.self) { value in
                    Button { section = value } label: {
                        Label(value.rawValue, systemImage: value == .calendar ? "calendar" : value == .library ? "bookmark" : "sparkles")
                    }
                    .buttonStyle(NTVActionButtonStyle(capsule: true))
                    .focused($focus, equals: value.rawValue)
                    .accessibilityValue(section == value ? "Sélectionné" : "")
                    .accessibilityIdentifier(value == .calendar ? "ntv.anime.planning" : value == .library ? "ntv.anime.library" : "ntv.anime.season")
                    .overlay(alignment: .bottom) {
                        if section == value { Capsule().fill(NTVDesign.textPrimary).frame(width: 24, height: 3).padding(.bottom, 4) }
                    }
                }
                Button { onSearch("") } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(NTVActionButtonStyle(capsule: true))
                    .accessibilityLabel("Rechercher dans mes sources d’animés")
                    .accessibilityIdentifier("ntv.anime.sources")
            }
            .focusSection()

            if section == .calendar {
                calendarControls
                HStack(spacing: 14) {
                    ForEach(days) { day in
                        Button { selectedDay = day.start } label: {
                            VStack(spacing: 5) {
                                Text(day.start.formatted(.dateTime.locale(Locale(identifier: "fr_FR")).weekday(.abbreviated)))
                                Text(day.start.formatted(.dateTime.day())).fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(NTVActionButtonStyle(capsule: true))
                        .focused($focus, equals: "day.\(day.id)")
                        .accessibilityLabel(day.start.formatted(.dateTime.locale(Locale(identifier: "fr_FR")).weekday(.wide).day().month(.wide)))
                        .accessibilityValue(day.contains(selectedDay) ? "Sélectionné" : "")
                        .accessibilityIdentifier("ntv.anime.day.\(day.id)")
                        .overlay(alignment: .bottom) {
                            if day.contains(selectedDay) { Capsule().fill(NTVDesign.textPrimary).frame(width: 24, height: 3).padding(.bottom, 4) }
                        }
                    }
                }
                .focusSection()
                Text("À l’heure de votre Apple TV. La diffusion ne garantit pas une source disponible.")
                    .font(.system(size: 24)).foregroundStyle(NTVDesign.textSecondary)
            } else if section == .season {
                seasonControls
            }

            if section == .library {
                NTVAnimeSavedLibrary(onSelect: onOpenItem,
                    onSelectFollow: { open($0, focusID: nil) },
                    onShowInfo: { showInfo($0, focusID: nil) })
            } else { content }
        }
        .padding(.horizontal, NTVViewport.horizontalInset)
        .padding(.top, 28)
        .foregroundStyle(NTVDesign.textPrimary)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background((usesSharedBackdrop ? Color.clear : NTVDesign.background).ignoresSafeArea())
        .onAppear { reportFeaturedBackdrop() }
        .onChange(of: featuredEntry?.id) { _, _ in reportFeaturedBackdrop() }
        .onChange(of: featuredEntry?.media.backdrop) { _, _ in reportFeaturedBackdrop() }
        .onChange(of: section) { _, _ in reportFeaturedBackdrop() }
        .task(id: canRotateFeatured) {
            guard canRotateFeatured else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(9)) } catch { return }
                guard canRotateFeatured, !Task.isCancelled else { return }
                featuredIndex = (featuredIndex + 1) % featuredEntries.count
            }
        }
        .ignoresSafeArea(edges: .horizontal)
        .task(id: requestID + "." + section.rawValue) {
            guard section != .library else { return }
            model.filterFollowing(profileFollowing)
            await model.load(request, refresh: refresh)
        }
        .onChange(of: followingRevision) { _, _ in model.filterFollowing(profileFollowing) }
        .onDisappear { opening = nil; model.suspend() }
        .task(id: opening?.id) { await openSelection() }
        .overlay(alignment: .bottom) {
            if opening != nil {
                HStack(spacing: 16) { ProgressView(); Text("Ouverture de la fiche…") }
                    .font(.system(size: 26)).padding(24)
                    .background(NTVDesign.surface, in: Capsule())
                    .accessibilityIdentifier("ntv.anime.opening")
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if followsCurrentSeason { seasonRequest = .season(at: Date()) }
                if followsCurrentWeek {
                    days = NTVAnimeDay.week(containing: Date())
                    if !days.contains(where: { $0.contains(selectedDay) }) { selectedDay = Calendar.current.startOfDay(for: Date()) }
                }
            }
        }
        .defaultFocus($focus, Section.season.rawValue)
        .onExitCommand {
            if opening != nil { opening = nil }
            else { onBackAtRoot() }
        }
        .fullScreenCover(item: $selection, onDismiss: {
            if let title = pendingSearch {
                pendingSearch = nil
                onSearch(title)
            } else if selectedEntryID == "featured" { featuredFocused = true }
            else { focus = selectedEntryID }
        }) { media in
            NTVAnimeDetail(media: media) { shown in
                // Change tabs only after the cover actually closes. Otherwise
                // tvOS can leave its focus environment attached to a stale tab.
                // The season on screen, which may be one reached from the page.
                NTVAnimeLibrary.shared.noteSearch(title: shown.searchTitle, originalLanguage: shown.originalLanguage)
                pendingSearch = shown.searchTitle
                selection = nil
            }
        }
    }

    /// Built once: 128 of them on every remote press otherwise, the focus of the
    /// whole grid living on this view.
    private static let years = (1900...(Calendar.current.component(.year, from: Date()) + 1)).reversed().map {
        OrivioDropdownOption(String($0))
    }

    private var seasonControls: some View {
        HStack(spacing: 24) {
            OrivioDropdown(title: "Saison", subtitle: "", icon: "leaf",
                selection: seasonRequest.seasonName ?? "FALL",
                options: NTVAnimeRequest.seasons.map { OrivioDropdownOption($0.0, $0.1) }, triggerWidth: 230) { name in
                    followsCurrentSeason = false
                    seasonRequest = .season(year: seasonRequest.seasonYear ?? Calendar.current.component(.year, from: Date()), name: name)
                }
                .accessibilityIdentifier("ntv.anime.seasonPicker")
            OrivioDropdown(title: "Année", subtitle: "", icon: "calendar",
                selection: String(seasonRequest.seasonYear ?? Calendar.current.component(.year, from: Date())),
                options: Self.years, triggerWidth: 170) { year in
                    guard let value = Int(year), (1900...2200).contains(value) else { return }
                    followsCurrentSeason = false
                    seasonRequest = .season(year: value, name: seasonRequest.seasonName ?? "FALL")
                }
                .accessibilityIdentifier("ntv.anime.yearPicker")
            Button("Saison actuelle") {
                followsCurrentSeason = true; seasonRequest = .season(at: Date())
            }
            .buttonStyle(NTVActionButtonStyle(capsule: true))
            .accessibilityIdentifier("ntv.anime.currentSeason")
            Spacer(minLength: 0)
        }.focusSection()
    }

    private var calendarControls: some View {
        HStack(spacing: 20) {
            Button { changeWeek(-1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(NTVActionButtonStyle(capsule: true)).accessibilityLabel("Semaine précédente")
                .accessibilityIdentifier("ntv.anime.previousWeek")
            Button("Cette semaine") {
                followsCurrentWeek = true
                selectedDay = Calendar.current.startOfDay(for: Date())
                days = NTVAnimeDay.week(containing: selectedDay)
            }
            .buttonStyle(NTVActionButtonStyle(capsule: true)).accessibilityIdentifier("ntv.anime.currentWeek")
            Button { changeWeek(1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(NTVActionButtonStyle(capsule: true)).accessibilityLabel("Semaine suivante")
                .accessibilityIdentifier("ntv.anime.nextWeek")
            Spacer(minLength: 10)
            if let first = days.first, let last = days.last {
                Text(first.start.formatted(.dateTime.locale(Locale(identifier: "fr_FR")).day().month(.abbreviated)) + " – " + last.start.formatted(.dateTime.locale(Locale(identifier: "fr_FR")).day().month(.abbreviated).year()))
                    .font(.system(size: 25)).foregroundStyle(NTVDesign.textSecondary)
            }
            Button { followingOnly.toggle() } label: {
                Label(followingOnly ? "Mes animés suivis" : "Tous les animés", systemImage: followingOnly ? "bookmark.fill" : "calendar")
            }
            .buttonStyle(NTVActionButtonStyle(capsule: true))
            .accessibilityValue(followingOnly ? "Filtre personnel activé" : "Toutes les diffusions")
            .accessibilityIdentifier("ntv.anime.followingOnly")
        }.focusSection()
    }
    private func changeWeek(_ offset: Int) {
        guard let shifted = Calendar.current.date(byAdding: .weekOfYear, value: offset, to: selectedDay),
              (1971...2037).contains(Calendar.current.component(.year, from: shifted)) else { return }
        followsCurrentWeek = false
        selectedDay = shifted
        days = NTVAnimeDay.week(containing: shifted)
    }

    @ViewBuilder private var content: some View {
        if model.loading {
            VStack(spacing: 20) { ProgressView(); Text("Chargement des animés…") }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let message = model.errorMessage {
            VStack(spacing: 24) {
                Text(message).font(.title2).multilineTextAlignment(.center)
                Button("Réessayer") { refresh += 1 }.buttonStyle(NTVActionButtonStyle(capsule: true))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                if section == .season, let entry = featuredEntry {
                    NTVAnimeFeature(media: entry.media, focus: $featuredFocused,
                        index: featuredIndex, count: featuredEntries.count,
                        onSelect: { open(entry.media, focusID: "featured") }, onStep: stepFeatured,
                        onBack: {
                            if opening != nil { opening = nil }
                            else { onBackAtRoot() }
                        })
                        .contextMenu { Button("Fiche et suivi") { showInfo(entry.media, focusID: "featured") } }
                        .padding(.bottom, 24)
                        .focusSection()
                    HStack(alignment: .firstTextBaseline) {
                        Text("À suivre cette saison").font(.system(size: 30, weight: .semibold))
                        Spacer()
                        Text(seasonRequest.seasonLabel ?? "Cette saison")
                            .font(.system(size: 25)).foregroundStyle(NTVDesign.textSecondary)
                    }
                    .padding(.bottom, 22)
                }
                if section == .calendar {
                    Text(selectedDay.formatted(.dateTime.locale(Locale(identifier: "fr_FR")).weekday(.wide).day().month(.wide)))
                        .font(.system(size: 30, weight: .semibold))
                        .padding(.bottom, 22)
                }
                LazyVGrid(columns: section == .calendar
                          ? [GridItem(.flexible(), spacing: 28), GridItem(.flexible(), spacing: 28)]
                          : [GridItem(.adaptive(minimum: 238), spacing: 28)], spacing: 28) {
                    ForEach(model.snapshot.visibleEntries) { entry in
                        Button { open(entry.media, focusID: entry.id) } label: {
                            if section == .calendar { NTVAnimeCard(entry: entry).equatable() }
                            else { NTVAnimePoster(media: entry.media).equatable() }
                        }
                            .buttonStyle(PlainCardButtonStyle())
                            .focused($focus, equals: entry.id)
                            .accessibilityLabel(entry.media.displayTitle + (entry.episode.map { ", épisode \($0)" } ?? "")
                                + (entry.airingAt.map { ", " + $0.formatted(.dateTime.locale(Locale(identifier: "fr_FR")).hour().minute()) } ?? ""))
                            .accessibilityIdentifier("ntv.anime.card.\(entry.id)")
                            .contextMenu { Button("Fiche et suivi") { showInfo(entry.media, focusID: entry.id) } }
                    }
                }
                if model.snapshot.visibleEntries.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(followingOnly && section == .calendar ? "Aucun animé suivi dans les pages chargées" : section == .calendar ? "Aucune diffusion renseignée" : "Aucun animé dans cette sélection")
                            .font(.system(size: 30, weight: .semibold))
                        Text(followingOnly && section == .calendar
                             ? "Ajoutez des animés à suivre depuis leur fiche, ou affichez toutes les diffusions."
                             : "Changez de date ou de saison. Le planning peut encore évoluer.")
                            .font(.system(size: 26)).foregroundStyle(NTVDesign.textSecondary)
                    }.padding(.vertical, 28)
                }
                if let error = model.snapshot.paginationError {
                    Text(error).font(.system(size: 26)).foregroundStyle(NTVDesign.textSecondary).padding(.top, 20)
                }
                // The footer stays mounted through an append, including the last
                // page, so a focused load button does not vanish underneath tvOS.
                Button {
                    if model.feed.hasMore { model.requestMore() }
                    else { refresh += 1 }
                } label: {
                    HStack(spacing: 14) {
                        if model.snapshot.loadingMore { ProgressView() }
                        Text(model.snapshot.loadingMore ? "Chargement…" : model.feed.hasMore ? model.snapshot.paginationError == nil ? "Charger la suite" : "Réessayer la suite" : "Actualiser la sélection")
                    }.frame(minWidth: 260)
                }
                .buttonStyle(NTVActionButtonStyle(capsule: true))
                .focused($focus, equals: "pagination")
                .accessibilityIdentifier("ntv.anime.loadMore")
                .padding(.top, 24)
                if model.snapshot.pageLimitReached {
                    Text("Affinez votre sélection pour parcourir d’autres titres.")
                        .font(.system(size: 24)).foregroundStyle(NTVDesign.textSecondary).padding(.top, 16)
                }
                Text("Diffusions : AniList")
                    .font(.system(size: 22)).foregroundStyle(NTVDesign.textSecondary).padding(.top, 20)
                }
                .padding([.top, .horizontal], 12)
                .padding(.bottom, 60)
            }
            .padding(.horizontal, -12)
        }
    }

    @MainActor
    private func openSelection() async {
        guard let media = opening else { return }
        let profile = profiles.activeProfileID
        let item: MetaItem?
        do {
            #if DEBUG
            if NTVAnimeFixture.directPlayback {
                item = try await NTVAnimePlaybackResolver.resolve(media, addons: [NTVAnimeFixture.addon]) { _ in
                    NTVAnimeFixture.mapping(for: media)
                }
            } else if ProcessInfo.processInfo.arguments.contains("-ntvAnimeFixture") {
                item = nil
            } else {
                item = try await NTVAnimePlaybackResolver.resolve(media, addons: addonManager.addons)
            }
            #else
            item = try await NTVAnimePlaybackResolver.resolve(media, addons: addonManager.addons)
            #endif
        } catch {
            guard !Task.isCancelled else { return }
            item = nil
        }
        guard !Task.isCancelled, opening?.id == media.id, profiles.activeProfileID == profile else { return }
        opening = nil
        if let item {
            NTVAnimeLibrary.shared.remember(item, profile: profile, originalLanguage: media.originalLanguage)
            // From the season and the calendar too, even before « Ma liste » loaded.
            follows.markOpened(media.id, profile: profile)
            onOpenItem(item)
        } else { selection = media }
    }

    private func open(_ media: NTVAnimeMedia, focusID: String?) {
        selectedEntryID = focusID
        opening = media
    }

    private func showInfo(_ media: NTVAnimeMedia, focusID: String?) {
        opening = nil
        selectedEntryID = focusID
        selection = media
    }
}

/// Home and Anime share the same minimal hero and directional navigation.
private struct NTVAnimeFeature: View {
    let media: NTVAnimeMedia
    var focus: FocusState<Bool>.Binding
    let index: Int
    let count: Int
    let onSelect: () -> Void
    let onStep: (Int) -> Void
    let onBack: () -> Void
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 48
    @ScaledMetric(relativeTo: .body) private var synopsisSize: CGFloat = 29

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ZStack(alignment: .bottomLeading) {
                Text("\u{00A0}\n\u{00A0}")
                    .font(.system(size: titleSize, weight: .semibold))
                    .lineLimit(2)
                    .hidden()
                    .accessibilityHidden(true)
                Text(media.displayTitle)
                    .font(.system(size: titleSize, weight: .semibold))
                    .lineLimit(2).minimumScaleFactor(0.75)
            }
            NTVTinted { tint in
                Text([media.formatLabel, media.episodesLabel].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(tint?.glow ?? NTVDesign.textSecondary).lineLimit(1)
            }
            NTVAnimeSummaryText(media: media)
                .font(.system(size: synopsisSize)).lineLimit(2, reservesSpace: true)
                .foregroundStyle(NTVDesign.textSecondary)
            NTVSpotlightAction(focus: focus, index: index, count: count, title: media.displayTitle,
                identifier: "ntv.anime.featured", onSelect: onSelect, onStep: onStep, onBack: onBack)
        }
        .foregroundStyle(NTVDesign.textPrimary)
        .frame(maxWidth: 920, minHeight: 350, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Equatable, like every poster cell: a press redraws the two cards whose focus
/// changes, not the whole grid.
struct NTVAnimePoster: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.media == rhs.media }

    @Environment(\.isFocused) private var focused
    let media: NTVAnimeMedia
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { RemoteImage(url: media.artwork, maxDimension: 640) }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                // Build 59 audit: the format only when it is not the usual
                // series (Film, OVA, special…); "Série" on every poster was noise.
                .overlay(alignment: .topLeading) {
                    if media.formatLabel != "Série" {
                        Text(media.formatLabel).font(.system(size: 21, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.black.opacity(0.76), in: Capsule())
                            .padding(12)
                    }
                }
                // Same focus as every nTV poster: lifted with a shadow, no white frame.
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(focused ? 0 : 0.08), lineWidth: 1) }
                .ntvFocusSurface(RoundedRectangle(cornerRadius: 16), focused, fill: NTVDesign.raised,
                                 shadow: 0.55, radius: 22, y: 12)
            Text(media.displayTitle).font(.system(size: 27, weight: .semibold)).lineLimit(2)
                .frame(height: 68, alignment: .topLeading)
            // A blank line when unknown keeps every caption the same height.
            Text(media.episodesLabel ?? " ")
                .font(.system(size: 23)).foregroundStyle(NTVDesign.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .scaleEffect(focused ? 1.06 : 1)
    }
}

private struct NTVAnimeCard: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.entry == rhs.entry }

    @Environment(\.isFocused) private var focused
    let entry: NTVAnimeEntry
    private var secondary: Color { focused ? NTVDesign.background.opacity(0.68) : NTVDesign.textSecondary }
    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            RemoteImage(url: entry.media.artwork, maxDimension: 126)
                .frame(width: 84, height: 126)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    if let date = entry.airingAt {
                        Text(date.formatted(.dateTime.locale(Locale(identifier: "fr_FR")).hour().minute()))
                            .font(.system(size: 24, weight: .bold).monospacedDigit())
                    }
                    if entry.media.formatLabel != "Série" {
                        Text(entry.media.formatLabel)
                            .font(.system(size: 21)).foregroundStyle(secondary)
                    }
                }
                Text(entry.media.displayTitle)
                    .font(.system(size: 27, weight: .semibold))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 12) {
                    if let episode = entry.episode { Text("Épisode \(episode)") }
                    else if let label = entry.media.episodesLabel { Text(label) }
                }
                .font(.system(size: 23)).foregroundStyle(secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 126, alignment: .topLeading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Build 59 audit: no grey card or white frame. A quiet line at rest,
        // the solid off-white surface with dark text in focus, no scale.
        .foregroundStyle(focused ? NTVDesign.background : NTVDesign.textPrimary)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(focused ? NTVDesign.textPrimary : Color.white.opacity(0.05))
            .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 16, y: 8))
    }
}

private struct NTVAnimeDetail: View {
    @Environment(\.dismiss) private var dismiss
    /// The season on screen: the one opened, or one reached from it.
    @State private var media: NTVAnimeMedia
    let search: (NTVAnimeMedia) -> Void
    @State private var details: NTVAnimeDetails?
    @FocusState private var searchFocused: Bool
    @ObservedObject private var follows = NTVAnimeFollows.shared
    @EnvironmentObject private var profiles: ProfileStore
    @State private var followError = false

    init(media: NTVAnimeMedia, search: @escaping (NTVAnimeMedia) -> Void) {
        _media = State(initialValue: media)
        self.search = search
    }

    /// What the title is, on one quiet line: the next episode is the one
    /// fact worth full contrast.
    private var facts: String {
        [media.formatLabel == "Animé" ? nil : media.formatLabel, media.episodesLabel, media.statusLabel,
         details?.studio, media.originLabel].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 60) {
            RemoteImage(url: media.artwork, maxDimension: 900)
                .frame(width: 380, height: 570).clipShape(RoundedRectangle(cornerRadius: 24))
                .id(media.id)
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(media.displayTitle).font(.system(size: 46, weight: .semibold)).lineLimit(2)
                        .accessibilityIdentifier("ntv.anime.detail.title")
                    if !facts.isEmpty {
                        Text(facts).font(.system(size: 25)).foregroundStyle(NTVDesign.textSecondary).lineLimit(1)
                            .accessibilityIdentifier("ntv.anime.detail.facts")
                    }
                }
                if let episode = details?.nextEpisode, let date = details?.nextAiringAt, date > Date() {
                    Label(NTVAnimeDetails.nextEpisodeLabel(episode: episode, at: date), systemImage: "calendar")
                        .font(.system(size: 27, weight: .medium))
                        .accessibilityLabel("Prochain épisode : " + NTVAnimeDetails.nextEpisodeLabel(episode: episode, at: date))
                        .accessibilityIdentifier("ntv.anime.detail.next")
                }
                // Nothing in it takes the selection, so tvOS could not scroll it:
                // a long summary was cut mid-line. End it cleanly instead.
                NTVAnimeSummaryText(media: media).font(.system(size: 29)).foregroundStyle(NTVDesign.textSecondary)
                    .lineLimit(details?.previous != nil || details?.next != nil ? 5 : 6)
                // The one way on: Menu on the remote closes the page, so no
                // « Retour » button competes with it.
                Button("Chercher dans mes addons") { search(media) }
                    .buttonStyle(NTVActionButtonStyle(prominent: true, capsule: true)).focused($searchFocused)
                    .accessibilityIdentifier("ntv.anime.searchSources")
                Button {
                    followError = !follows.toggle(media, profile: profiles.activeProfileID)
                } label: {
                    Label(follows.contains(media.id, profile: profiles.activeProfileID) ? "Ne plus suivre" : "Suivre cet animé",
                          systemImage: follows.contains(media.id, profile: profiles.activeProfileID) ? "bookmark.fill" : "bookmark")
                }
                .buttonStyle(NTVActionButtonStyle(capsule: true))
                .accessibilityIdentifier("ntv.anime.follow")
                if followError {
                    Text("Impossible de modifier la liste. Elle peut contenir jusqu’à 200 animés.")
                        .font(.system(size: 25)).foregroundStyle(NTVDesign.textSecondary)
                }
                if details?.previous != nil || details?.next != nil {
                    HStack(spacing: 24) {
                        if let previous = details?.previous {
                            seasonButton(previous, label: "Saison précédente", icon: "chevron.left", id: "ntv.anime.prequel")
                        }
                        if let next = details?.next {
                            seasonButton(next, label: "Saison suivante", icon: "chevron.right", id: "ntv.anime.sequel")
                        }
                    }
                }
                Text("Métadonnées AniList").font(.system(size: 22)).foregroundStyle(NTVDesign.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(90)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NTVDesign.background.ignoresSafeArea())
        .foregroundStyle(NTVDesign.textPrimary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ntv.anime.detail")
        .defaultFocus($searchFocused, true)
        .onExitCommand { dismiss() }
        .task(id: media.id) {
            details = nil
            let loaded = await Self.loadDetails(media)
            guard !Task.isCancelled else { return }
            details = loaded
        }
    }

    /// Opens that season in place. The pressed button may not exist on the
    /// new page (no season after the last one), so the selection moves to the
    /// search action, which is always there.
    private func seasonButton(_ target: NTVAnimeMedia, label: String, icon: String, id: String) -> some View {
        Button {
            media = target
            followError = false
            searchFocused = true
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                Text(label)
                // Inherits the style's colour, dark once focused.
                Text(verbatim: target.displayTitle).opacity(0.72)
            }
            .lineLimit(1)
        }
        .buttonStyle(NTVActionButtonStyle(capsule: true))
        .accessibilityLabel("\(label) : \(target.displayTitle)")
        .accessibilityIdentifier(id)
    }

    /// Nil when AniList cannot answer: the page keeps what the list knew.
    private static func loadDetails(_ media: NTVAnimeMedia) async -> NTVAnimeDetails? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ntvAnimeFixture") { return NTVAnimeFixture.details(for: media) }
        #endif
        return try? await NTVAnimeService.shared.details(id: media.id)
    }
}
