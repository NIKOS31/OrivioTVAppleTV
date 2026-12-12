import SwiftUI

/// Append destinations to preserve the existing tab IDs and saved focus state.
enum AppTab: Int, CaseIterable, Identifiable {
    case home, search, library, settings, liveTV, movies, series, addons, anime
    var id: Int { rawValue }

    /// Order the rail renders in (Live TV above Settings, despite raw value).
    static let sidebarOrder: [AppTab] = [.home, .movies, .series, .anime, .search, .library, .liveTV, .addons, .settings]

    var label: String {
        switch self {
        case .home: return "Accueil"
        case .movies: return "Films"
        case .series: return "Séries"
        case .anime: return "Animés"
        case .addons: return "Addons"
        case .search: return "Recherche"
        case .library: return "Bibliothèque"
        case .liveTV: return "TV en direct"
        case .settings: return "Réglages"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .movies: return "film.fill"
        case .series: return "play.rectangle.on.rectangle.fill"
        case .anime: return "play.rectangle"
        case .addons: return "puzzlepiece.extension.fill"
        case .search: return "magnifyingglass"
        case .library: return "bookmark.fill"
        case .liveTV: return "tv.fill"
        case .settings: return "gearshape.fill"
        }
    }

    @ViewBuilder
    var navigationIcon: some View {
        if self == .anime {
            Image("NTVAnimeCategory")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 32, height: 20)
                .accessibilityHidden(true)
        } else {
            Image(systemName: icon)
        }
    }
}

/// The rail's focus as the app's root sees it. The state itself belongs to
/// `NTVRailHost`: owned by the root, every Up/Down in the rail ran the root
/// body again (all its navigation stacks and modifiers), then the whole rail.
/// Owner's TV, 12 Dec 2026: 56 fps opening the rail, 50 while moving in it.
/// Deliberately not observable.
@MainActor
final class NTVRailFocus {
    private var binding: FocusState<Int?>.Binding?
    private var owner: UUID?
    private var pending: (value: Int, since: Date)?
    /// The last value the host reported, for a rail removed while it held focus.
    private(set) var reported: Int?

    var value: Int? {
        get { binding?.wrappedValue }
        set {
            // Asked for just before a hidden rail is on screen: kept for its arrival.
            guard let binding else { pending = newValue.map { ($0, Date()) }; return }
            binding.wrappedValue = newValue
        }
    }

    func attach(_ binding: FocusState<Int?>.Binding, owner: UUID) {
        self.binding = binding
        self.owner = owner
    }

    func claimPending() -> Int? {
        defer { pending = nil }
        // An old request must not pull the viewer into a rail that returns later.
        guard let pending, Date().timeIntervalSince(pending.since) < 1 else { return nil }
        return pending.value
    }

    func report(_ value: Int?) { reported = value }

    /// True when `owner` was still the current rail and left with focus in it.
    func detach(owner: UUID) -> Bool {
        guard self.owner == owner else { return false }
        binding = nil
        self.owner = nil
        defer { reported = nil }
        return reported != nil
    }
}

/// Owns the rail's focus, so a step in it runs this small body again and
/// nothing above it. The rail below is equatable: it runs again when it opens,
/// closes or changes tab; on a step only the two labels concerned redraw.
struct NTVRailHost: View {
    let rail: NTVRailFocus
    @Binding var selected: Int
    let position: NavigationPosition
    let onProfileTap: () -> Void
    let onTabSelected: (Int) -> Void
    /// Whether a Right out of the open rail has a row to hand focus to.
    let canExitToRow: () -> Bool
    let onFocusChange: (Int?, Int?) -> Void
    @FocusState private var focus: Int?
    @State private var owner = UUID()

    var body: some View {
        // Refreshed on every change: a binding kept from an older pass can read stale.
        let _ = rail.attach($focus, owner: owner)
        let expanded = focus != nil
        GlassSidebar(selected: $selected, selectedTab: selected, focusBinding: $focus,
                     expanded: expanded, exitStrip: expanded && canExitToRow(),
                     onProfileTap: onProfileTap, onTabSelected: onTabSelected, position: position)
            .equatable()
            .background {
                NTVRailFocusObserver(focus: $focus) { old, new in
                    rail.report(new)
                    onFocusChange(old, new)
                }
            }
            .onAppear {
                guard let target = rail.claimPending() else { return }
                DispatchQueue.main.async { rail.value = target }
            }
            .onDisappear {
                let last = rail.reported
                if rail.detach(owner: owner) { onFocusChange(last, nil) }
            }
    }
}

/// The always-visible left navigation rail, drawn as Liquid Glass (tvOS 26;
/// translucent material before that). Collapsed it is a floating glass pill of
/// icons, vertically centered at the left edge. When focus enters it expands
/// rightward into a wider glass panel with the profile chip on top and
/// labeled rows; the parent dims the content behind it.
struct GlassSidebar: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.selectedTab == rhs.selectedTab && lhs.expanded == rhs.expanded
            && lhs.exitStrip == rhs.exitStrip && lhs.position == rhs.position
    }

    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var profiles: ProfileStore
    @ObservedObject private var liveTV = LiveTVSettingsStore.shared
    @Binding var selected: Int
    /// `selected` as a plain value, for the comparison above.
    let selectedTab: Int
    var focusBinding: FocusState<Int?>.Binding
    /// Focus is in the rail. Given by the host: read here, it would run this
    /// body on every step.
    let expanded: Bool
    /// The open nTV panel's invisible exit strip is wanted (see ntvVerticalBody).
    let exitStrip: Bool
    var onProfileTap: () -> Void = {}
    /// Fires when a tab is tapped, BEFORE `selected` is mutated, so the root
    /// can tell whether this is actually a change of tab (vs. re-tapping the
    /// tab you're already on) and react accordingly.
    var onTabSelected: (Int) -> Void = { _ in }
    /// Which edge the rail lives on. The ONLY thing that differs between the
    /// two layouts: same items, same icons and labels, same focus bindings,
    /// same glass — laid out along the other axis.
    var position: NavigationPosition = .left

    private var horizontal: Bool { position.isHorizontal }

    /// Space (inside the safe area) the content reserves so it clears the
    /// floating collapsed pill, which hugs the screen edge at absolute
    /// 28..112pt — the safe inset (~90) covers most of it.
    static let collapsedWidth: CGFloat = 60
    static let expandedWidth: CGFloat = 240
    /// Focus values: tabs are their raw values.
    static let profileID = -1
    static let exitStripID = -2

    /// Transparent leading extension added to every rail item's focus frame.
    ///
    /// The rail is an OVERLAY, so the content's focus region runs UNDERNEATH it.
    /// The content's leading-edge focus filler (a `UIKitFocusableFillerItem` at
    /// x≈0, the vertical scroll's own region) is therefore a valid LEFT
    /// candidate from a rail item — the engine steps onto it, the panel
    /// collapses (it expands only while `sidebarFocus != nil`), the rows scroll,
    /// and on the pinned-Hybrid pin/unpin swap the screen blanks. Extending each
    /// item's focus frame to the screen edge leaves LEFT with no candidate, so
    /// the press is swallowed exactly like a LEFT at the content's own edge.
    ///
    /// The gutter is TRANSPARENT and sits inside the button (its content is
    /// pushed back by the same amount via the container's negative leading
    /// padding), so nothing moves and nothing is drawn — only the focus frame
    /// grows. Up/Down are unaffected: the gutter is part of each item, not a
    /// separate item the engine can land on.
    private static let focusGuard: CGFloat = 40
    /// The narrower library rail starts 12pt from the edge. Its transparent
    /// focus extension must reach x=0 without extending outside the screen.
    private static let ntvFocusGuard: CGFloat = 22
    /// Clearance a tab gives the TOP bar, applied as SAFE-AREA padding rather
    /// than plain padding.
    ///
    /// That distinction is the whole behaviour: plain padding shrinks the
    /// page's frame, so a scroll view's viewport starts below the bar and its
    /// content is CLIPPED at that line — a black band under the bar with rows
    /// disappearing into it. As safe-area padding the page still fills the
    /// screen and draws under the glass; only its content's resting inset
    /// moves, so rows slide up under the bar the way they should.
    ///
    /// Sized to sit just under the bar (28pt offset + ~100pt of bar) minus the
    /// top title-safe inset the system already gives, then trimmed so headings
    /// sit CLOSE to the bar rather than marooned below it.
    static let topBarClearance: CGFloat = 52

    private var railMotion: Animation? {
        PerformanceSettingsStore.shared.sidebarAnimationEffective
            ? (expanded ? FusionMotion.focusEntry : FusionMotion.focusExit) : nil
    }

    private var panelShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: expanded ? 34 : 42, style: .continuous)
    }

    var body: some View {
        let _ = NTVRenderProbe.evaluated(.rail)
        // Two orientations of ONE layout. The horizontal bar keeps the profile
        // chip ahead of the items on the same line, exactly as the vertical
        // panel keeps it above them.
        Group {
            if horizontal && theme.palette.id == NTVDesign.palette.id {
                ntvHorizontalBody
            } else if horizontal {
                horizontalBody
            } else if theme.palette.id == NTVDesign.palette.id {
                ntvVerticalBody
            } else {
                verticalBody
            }
        }
    }

    /// The top layout keeps primary destinations readable and groups tools
    /// separately. Each group uses one clear glass surface, without per-item blur.
    private var ntvHorizontalBody: some View {
        HStack(spacing: 16) {
            NTVWordmark(size: 18)
                .padding(.trailing, 8)

            // Each tab as wide as its word, one constant gap: equal-width cells
            // left Accueil and Films far apart and Bibliothèque against TV en
            // direct (audit, 5 Dec 2026).
            HStack(spacing: 8) {
                ForEach(AppTab.sidebarOrder.filter {
                    [AppTab.home, .movies, .series, .anime, .library, .liveTV].contains($0)
                        && ($0 != .liveTV || liveTV.enabled)
                }) { tab in
                    ntvTopButton(tab, iconOnly: false)
                }
            }
            .fixedSize(horizontal: true, vertical: true)
            .padding(6)
            .background { ntvTopGlass }

            HStack(spacing: 4) {
                ForEach([AppTab.search, .addons, .settings]) { tab in
                    ntvTopButton(tab, iconOnly: true)
                }
                Button(action: onProfileTap) {
                    NTVTopProfileLabel(profile: profiles.active)
                }
                .buttonStyle(PlainCardButtonStyle())
                .focused(focusBinding, equals: -1)
                .accessibilityLabel("Profil : \(profiles.active.name)")
                .accessibilityIdentifier("ntv.navigation.profile")
            }
            .fixedSize(horizontal: true, vertical: true)
            .padding(6)
            .background { ntvTopGlass }
        }
        .padding(.horizontal, NTVViewport.horizontalInset)
        .defaultFocus(focusBinding, selected)
        .padding(.top, 22)
        .frame(maxWidth: .infinity, alignment: .center)
        .ignoresSafeArea()
    }

    private var ntvTopGlass: some View {
        NTVGlassSurface(shape: Capsule(style: .continuous), clear: true)
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.48), .white.opacity(0.05),
                                                .white.opacity(0.28)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1)
            }
    }

    private func ntvTopButton(_ tab: AppTab, iconOnly: Bool) -> some View {
        Button {
            onTabSelected(tab.rawValue)
            selected = tab.rawValue
        } label: {
            NTVTopNavigationLabel(tab: tab, selected: selected == tab.rawValue,
                                  iconOnly: iconOnly)
        }
        .buttonStyle(PlainCardButtonStyle())
        .focused(focusBinding, equals: tab.rawValue)
        .accessibilityLabel(NTVBrand.navigationTitle(for: tab))
        .accessibilityIdentifier("ntv.navigation.\(tab.rawValue)")
    }

    /// The top bar is ALWAYS fully drawn — every tab's word and the profile
    /// chip, focused or not. The left rail collapses to icons because it is a
    /// narrow column against the screen edge and labels would cost content
    /// width; a horizontal bar has the width to spare, and a row of unlabelled
    /// icons reads as a toolbar rather than as navigation. Focus still expands
    /// nothing here, so there is no widening lurch when you step into it.
    private var horizontalBody: some View {
        HStack(alignment: .center, spacing: 0) {
            NTVWordmark(size: 24)
                .padding(.trailing, OrivioSpacing.lg)
            Button(action: onProfileTap) {
                GlassProfileHeader(profile: profiles.active, compact: true)
            }
            .buttonStyle(PlainCardButtonStyle())
            .focused(focusBinding, equals: -1)
            .padding(.trailing, OrivioSpacing.sm)

            HStack(alignment: .center, spacing: 10) {
                ForEach(AppTab.sidebarOrder.filter { $0 != .liveTV || liveTV.enabled }) { tab in
                    Button {
                        onTabSelected(tab.rawValue)
                        selected = tab.rawValue
                    } label: {
                        if theme.palette.id == NTVDesign.palette.id {
                            NTVNavigationLabel(tab: tab, selected: selected == tab.rawValue)
                        } else {
                            GlassItemLabel(tab: tab, selected: selected == tab.rawValue,
                                           expanded: true, horizontal: true)
                        }
                    }
                    .buttonStyle(PlainCardButtonStyle())
                    .focused(focusBinding, equals: tab.rawValue)
                    .accessibilityIdentifier("ntv.navigation.\(tab.rawValue)")
                }
            }
            .padding(.vertical, 12)
            .defaultFocus(focusBinding, selected)
        }
        .padding(.horizontal, OrivioSpacing.md)
        .fixedSize(horizontal: true, vertical: true)
        .background {
            if theme.palette.id == NTVDesign.palette.id {
                NTVGlassSurface(shape: panelShape)
            } else {
                Color.clear.liquidGlass(in: panelShape)
            }
        }
        .padding(.top, 28)
        .frame(maxWidth: .infinity, alignment: .center)
        // Hug the top edge the way the vertical rail hugs the left one.
        .ignoresSafeArea(edges: .vertical)
        .animation(PerformanceSettingsStore.shared.sidebarAnimationEffective
                   ? .spring(response: 0.34, dampingFraction: 0.86) : nil, value: expanded)
        .onChange(of: expanded) { _, isExpanded in
            if isExpanded && focusBinding.wrappedValue != selected {
                focusBinding.wrappedValue = selected
            }
        }
    }

    /// One quiet surface carries the rail; item highlights use lightweight fills.
    /// The root's existing focus routing, Back and Right hand-off remain in charge.
    private var ntvVerticalBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The mark keeps the collapsed rail's centre while the panel opens.
            NTVWordmark(size: 22)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(NTVBrand.name)
                .frame(width: 80)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 64)

            Spacer(minLength: 20)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(AppTab.sidebarOrder.filter { $0 != .liveTV || liveTV.enabled }) { tab in
                    Button {
                        onTabSelected(tab.rawValue)
                        selected = tab.rawValue
                    } label: {
                        NTVSidebarLabel(tab: tab, selected: selected == tab.rawValue,
                                        expanded: expanded)
                            .padding(.leading, Self.ntvFocusGuard)
                    }
                    .buttonStyle(PlainCardButtonStyle())
                    .focused(focusBinding, equals: tab.rawValue)
                    .accessibilityIdentifier("ntv.navigation.\(tab.rawValue)")
                    .disabled(!expanded && tab.rawValue != selected)
                }
            }
            // Redesign: closed, the icons sit in one floating pill over the
            // artwork instead of a bare column; it fades as the rail opens.
            .background(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(NTVDesign.surface.opacity(0.78))
                    .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 1))
                    .frame(width: 72)
                    .padding(.vertical, -12)
                    .ntvSeasonalDecor(.rail)
                    .offset(x: Self.ntvFocusGuard - 8)
                    .opacity(expanded ? 0 : 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // Same leading inset open and closed: the icons stay put and only
            // the labels arrive beside them (build 59).
            .padding(.leading, 12 - Self.ntvFocusGuard)
            .padding(.trailing, expanded ? OrivioSpacing.sm : 12)
            // Right from the open panel: without this, tvOS moved focus to the
            // card nearest the panel's edge (the second of the row) and the
            // root's hand-off then moved it to the first, a visible double hop
            // with the backdrop changing twice (owner's video, 6 Dec 2026).
            // This strip in the panel's trailing margin is the nearest
            // candidate; the root hands focus on from it (railExitCaught).
            // Same height as the items, so Up/Down never reach it.
            .overlay(alignment: .trailing) {
                if exitStrip {
                    // Not Color.clear: a view with nothing drawn may not be
                    // offered to the focus engine at all.
                    Color.white.opacity(0.001)
                        .frame(width: OrivioSpacing.sm)
                        .frame(maxHeight: .infinity)
                        .focusable()
                        .focused(focusBinding, equals: Self.exitStripID)
                        .accessibilityHidden(true)
                }
            }
            .defaultFocus(focusBinding, selected)

            Spacer(minLength: 20)

                Button(action: onProfileTap) {
                    GlassProfileHeader(profile: profiles.active)
                        // Hidden profile content cannot widen the collapsed rail's focus frames.
                        .frame(width: expanded ? nil : 48, alignment: .leading)
                        .clipped()
                        .padding(.leading, Self.ntvFocusGuard)
                }
                .buttonStyle(PlainCardButtonStyle())
                .focused(focusBinding, equals: -1)
                .padding(.leading, OrivioSpacing.sm - Self.ntvFocusGuard)
                .padding(.trailing, OrivioSpacing.sm)
                .accessibilityLabel("Profil : \(profiles.active.name)")
                .accessibilityIdentifier("ntv.navigation.profile")
                // Mount once; opening the rail only fades the cached avatar.
                .opacity(expanded ? 1 : 0)
                .animation(railMotion, value: expanded)
                .disabled(!expanded)
                .accessibilityHidden(!expanded)
        }
        .padding(.vertical, 20)
        .frame(width: expanded ? NTVDesign.sidebarExpandedWidth : 80, alignment: .leading)
        .clipped()
        // The width only decides the focus frames: it snaps, and the panel
        // drawn behind fades in at its final size (build 59).
        .animation(nil, value: expanded)
        .frame(maxHeight: .infinity)
        // Redesign: no grey panel when open. The labels float on a deep
        // cinematic fade that swallows the page's leading edge.
        .padding(.leading, 12)
        .padding(.vertical, 20)
        // Opening dims the page's leading edge so the labels read over any
        // artwork; opacity only, nothing behind it is laid out again.
        .background(alignment: .leading) {
            // Opaque behind the labels: page text must never show through them.
            LinearGradient(stops: [.init(color: .black, location: 0),
                                   .init(color: .black.opacity(0.99), location: 0.36),
                                   .init(color: .black.opacity(0.86), location: 0.52),
                                   .init(color: .black.opacity(0.48), location: 0.72),
                                   .init(color: .black.opacity(0.16), location: 0.88),
                                   .init(color: .black.opacity(0), location: 1)],
                           startPoint: .leading, endPoint: .trailing)
                // 440 past the labels, not 640: a third fewer pixels blended
                // while the menu opens, still opaque behind every label.
                .frame(width: NTVDesign.sidebarExpandedWidth + 440)
                .frame(maxHeight: .infinity)
                .opacity(expanded ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea()
        // Opening decelerates into place; closing leaves a little quicker.
        .animation(railMotion, value: expanded)
        .onChange(of: expanded) { _, isExpanded in
            if isExpanded && focusBinding.wrappedValue != selected {
                focusBinding.wrappedValue = selected
            }
        }
    }

    private var verticalBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if expanded { Spacer(minLength: 0) }

            // Profile chip — expanded panel only, sitting DIRECTLY above the
            // nav items (one centered group, not pinned to the panel top).
            if expanded {
                Button(action: onProfileTap) {
                    GlassProfileHeader(profile: profiles.active)
                        // Transparent focus extension — see `focusGuard`.
                        .padding(.leading, Self.focusGuard)
                }
                .buttonStyle(PlainCardButtonStyle())
                .focused(focusBinding, equals: -1)
                .transition(.opacity)
                .padding(.leading, OrivioSpacing.sm - Self.focusGuard)
                .padding(.trailing, OrivioSpacing.sm)
                .padding(.bottom, 14)
            }

            VStack(alignment: .leading, spacing: expanded ? 10 : 24) {
                ForEach(AppTab.sidebarOrder.filter { $0 != .liveTV || liveTV.enabled }) { tab in
                    Button {
                        // Fire BEFORE mutating `selected` so the root can still
                        // see which tab we're coming FROM.
                        onTabSelected(tab.rawValue)
                        selected = tab.rawValue
                        // NOTE: do NOT clear focusBinding here — unfocusing
                        // with no destination makes the engine grab the nearest
                        // candidate. The root force-moves focus into content.
                    } label: {
                        GlassItemLabel(tab: tab, selected: selected == tab.rawValue,
                                       expanded: expanded, horizontal: false)
                            // Transparent focus extension — see `focusGuard`.
                            .padding(.leading, Self.focusGuard)
                    }
                    .buttonStyle(PlainCardButtonStyle())
                    .focused(focusBinding, equals: tab.rawValue)
                    // COLLAPSED, only the current tab can take focus, so a Left
                    // press or a swipe from any card enters the rail ON the tab
                    // you're on. With every icon focusable the engine picked
                    // the one geometrically nearest the card, and the snap to
                    // the current tab below then moved focus a second time —
                    // the jump on every entry, all the way to the top when the
                    // current tab is Home. Never disables the focused item:
                    // collapsed means nothing in the rail holds focus, and the
                    // others unlock the moment it opens.
                    .disabled(!expanded && tab.rawValue != selected)
                }
            }
            // Negative leading cancels the transparent extension inside each
            // button, so the visible items stay exactly where they were.
            .padding(.leading, (expanded ? OrivioSpacing.sm : 12) - Self.focusGuard)
            .padding(.trailing, expanded ? OrivioSpacing.sm : 12)
            // Entering the sidebar lands on the tab you're on, not a stale row.
            .defaultFocus(focusBinding, selected)
            .padding(.vertical, expanded ? 0 : 20)

            if expanded { Spacer(minLength: 0) }
        }
        .frame(width: expanded ? Self.expandedWidth : 84, alignment: .leading)
        // Clip to the ANIMATING width so labels are revealed by the expanding
        // edge instead of rendering at their final position over the content.
        .clipped()
        // The pill hugs its icons vertically; the expanded panel stretches.
        .frame(maxHeight: expanded ? .infinity : nil)
        // Background-style glass: glassEffect WRAPPING focusable content hides
        // it from the focus engine (see liquidGlassIf).
        .background(Color.clear.liquidGlass(in: panelShape))
        .padding(.vertical, expanded ? OrivioSpacing.xl : 0)
        .padding(.leading, 28)
        .frame(maxHeight: .infinity, alignment: .center)
        // Hug the screen edge: the rail sits INSIDE the TV safe inset, not
        // pushed to the content's title-safe column.
        .ignoresSafeArea(edges: .horizontal)
        .animation(PerformanceSettingsStore.shared.sidebarAnimationEffective
                   ? .spring(response: 0.34, dampingFraction: 0.86) : nil, value: expanded)
        // On ENTRY (collapsed → expanded), snap focus to the current tab —
        // tvOS otherwise lands on the geometrically nearest row. A backstop
        // now: collapsed, the current tab is the only candidate.
        .onChange(of: expanded) { _, isExpanded in
            if isExpanded && focusBinding.wrappedValue != selected {
                focusBinding.wrappedValue = selected
            }
        }
    }
}

/// The tappable profile chip at the top of the expanded panel.
private struct GlassProfileHeader: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let profile: UserProfile
    /// The top bar's chip hugs its content instead of filling a panel width.
    var compact: Bool = false

    var body: some View {
        HStack(spacing: OrivioSpacing.sm) {
            ProfileAvatarView(profile: profile, size: compact ? 44 : 52)
            Text(profile.name)
                .font(.system(size: compact ? 22 : 26, weight: .medium))
                .foregroundStyle(theme.palette.textPrimary)
                .lineLimit(1)
            if !compact { Spacer(minLength: 0) }
        }
        .padding(.horizontal, OrivioSpacing.sm)
        .frame(height: compact ? 56 : 64)
        .background(
            Capsule(style: .continuous)
                .fill(isFocused ? Color.white.opacity(0.18) : .clear)
        )
    }
}

/// Page selection uses text weight; remote focus uses a separate soft fill.
/// Neither changes the tab's dimensions or moves neighbouring labels.
private struct NTVTopNavigationLabel: View {
    @Environment(\.isFocused) private var focused
    @Environment(\.legibilityWeight) private var legibility
    @ScaledMetric(relativeTo: .body) private var labelSize: CGFloat = 26
    let tab: AppTab
    let selected: Bool
    let iconOnly: Bool

    var body: some View {
        Group {
            if iconOnly {
                tab.navigationIcon
                    .font(.system(size: 24, weight: .medium))
                    .frame(width: 56)
            } else {
                Text(NTVBrand.navigationTitle(for: tab))
                    .font(.system(size: labelSize, weight: legibility == .bold ? .bold : selected ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, 28)
            }
        }
        .frame(minHeight: 56)
        // The same language as the side rail: the solid pill in focus (grey on
        // grey did not read from the sofa), a dot under the open section.
        .foregroundStyle(focused ? NTVDesign.background
                         : NTVDesign.textPrimary.opacity(selected ? 1 : 0.8))
        .ntvFocusSurface(Capsule(style: .continuous), focused, shadow: 0.4, radius: 12, y: 6)
        .overlay(alignment: .bottom) {
            Circle()
                .fill(NTVDesign.textPrimary)
                .frame(width: 6, height: 6)
                .offset(y: -4)
                .opacity(selected && !focused ? 1 : 0)
                .accessibilityHidden(true)
        }
        .focusLift(1.035, focused)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct NTVTopProfileLabel: View {
    @Environment(\.isFocused) private var focused
    let profile: UserProfile

    var body: some View {
        ProfileAvatarView(profile: profile, size: 38)
            .frame(width: 48, height: 48)
            .ntvFocusSurface(Circle(), focused, shadow: 0.4, radius: 12, y: 6)
    }
}

private struct GlassItemLabel: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let tab: AppTab
    let selected: Bool
    let expanded: Bool
    /// Laid out in the top bar: the tile hugs its content rather than
    /// stretching to a panel's width, and there is no trailing `Spacer`.
    var horizontal: Bool = false

    private var highlighted: Bool { isFocused || selected }

    var body: some View {
        HStack(spacing: OrivioSpacing.sm) {
            tab.navigationIcon
                .font(.system(size: expanded ? 30 : 36, weight: .semibold))
                .foregroundStyle(highlighted ? theme.palette.textPrimary : theme.palette.textSecondary)
                .frame(width: expanded ? 44 : 60, height: expanded ? nil : 60, alignment: .center)

            if expanded {
                Text(tab.label)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(highlighted ? theme.palette.textPrimary : theme.palette.textSecondary)
                    .lineLimit(1)
                    .transition(.opacity)
                if !horizontal { Spacer(minLength: 0) }
            }
        }
        .padding(.leading, expanded ? OrivioSpacing.md : 0)
        .padding(.trailing, expanded ? OrivioSpacing.md : 0)
        .frame(height: expanded ? 76 : 60)
        .frame(maxWidth: (expanded && !horizontal) ? .infinity : nil, alignment: .leading)
        .background(
            Capsule(style: .continuous)
                .fill(highlighted ? Color.white.opacity(isFocused ? 0.22 : 0.10) : .clear)
        )
    }
}
