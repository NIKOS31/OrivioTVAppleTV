import SwiftUI

/// Settings categories shown in the left rail. Order, titles, icons and
/// subtitles match the Android app's `SettingsSectionSpec` list exactly.
/// (The APK's mode-gated Experience/Advanced/Debug sections aren't ported —
/// those are unbuilt features.) The APK folds add-ons, catalogs and
/// collections into one "Content & Discovery" section.
enum SettingsCategory: String, CaseIterable, Identifiable {
    // Matches the live APK rail (Essential mode): no Account/Profiles (those
    // live on the sidebar profile avatar). Only categories whose settings are
    // actually wired up are shown — no stub panes.
    case account, appearance, layout, contentDiscovery, integration, plugins, playback, performance, trakt, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .account: return "Compte"
        case .appearance: return "Apparence"
        case .layout: return "Disposition"
        case .contentDiscovery: return "Contenu et découverte"
        case .integration: return "Intégrations"
        case .plugins: return "Plugins"
        case .playback: return "Lecture"
        case .performance: return "Performances"
        case .trakt: return "Trakt & SIMKL"
        case .about: return "À propos"
        }
    }

    var subtitle: String {
        switch self {
        case .account: return "Comptes et profils"
        case .appearance: return "Thème, couleur et police"
        case .layout: return "Organisation de l’accueil et des affiches"
        case .contentDiscovery: return "Addons, catalogues et collections"
        case .integration: return "Gérer les services connectés"
        case .plugins: return "Dépôts et plugins de sources"
        case .playback: return "Lecture automatique et épisodes suivants"
        case .performance: return "Adapter les effets pour une navigation plus fluide"
        case .trakt: return "Synchroniser votre historique avec Trakt ou SIMKL"
        case .about: return "Informations, mises à jour et licences"
        }
    }

    // SF Symbols matched to the APK's Material icons.
    var icon: String {
        switch self {
        case .account: return "person.crop.circle.fill"
        case .appearance: return "paintpalette.fill"
        case .layout: return "square.grid.2x2.fill"
        case .contentDiscovery: return "safari.fill"
        case .integration: return "link"
        case .plugins: return "puzzlepiece.extension.fill"
        case .playback: return "play.fill"
        case .performance: return "speedometer"
        case .trakt: return "checkmark.seal.fill"
        case .about: return "info.circle.fill"
        }
    }

    /// Categories hidden from the rail in Essential experience mode.
    var isAdvanced: Bool { self == .plugins }

    /// Shorter label for the narrow rail (the detail header still uses `title`).
    var railTitle: String {
        switch self {
        case .contentDiscovery: return "Contenu"
        default: return title
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var addonManager: AddonManager
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var account: OrivioAccountManager
    @EnvironmentObject private var trakt: TraktStore
    @FocusState private var railFocus: SettingsCategory?
    /// True while focus is inside the rail; used to tell the entry event apart
    /// from in-rail moves (entry snaps to `selected` instead of previewing).
    @State private var inRail = false

    // Dev: the settings demo opens on Layout (a content-rich, scrollable pane)
    // so the workspace card + grouped cards + fit can be screenshot-verified.
    @State private var selected: SettingsCategory = {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-paneAccount") { return .account }
        if args.contains("-paneTrakt") { return .trakt }
        if args.contains("-paneLayout") { return .layout }
        if args.contains("-paneContent") { return .contentDiscovery }
        if args.contains("-paneIntegration") { return .integration }
        if args.contains("-panePlayback") { return .playback }
        if args.contains("-panePerformance") { return .performance }
        if args.contains("-paneAbout") { return .about }
        return .appearance
    }()

    // Matches the APK's default "Classic" settings: everything sits inside a
    // rounded "workspace" card (inset from the screen edges, faint border) with
    // a vertical rail of tall pill buttons on the LEFT and the detail pane on
    // the RIGHT. Focusing a rail pill live-previews its detail (as the APK
    // does); both regions are focus sections so Right enters the detail and
    // Left returns to the rail without locking up.
    /// Rail categories, minus advanced ones when Essential mode is on.
    private var visibleCategories: [SettingsCategory] {
        SettingsCategory.allCases.filter { theme.experienceMode.isAdvanced || !$0.isAdvanced }
    }

    var body: some View {
        HStack(alignment: .top, spacing: OrivioSpacing.xl) {
            rail
            detail
                // Fill the pane instead of capping at 900 — the old cap left
                // the right ~40% empty and forced descriptions to truncate.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .focusSection()
        }
        // Essential mode may hide the category you're viewing — fall back.
        .onChange(of: theme.experienceMode) { _, _ in
            if !visibleCategories.contains(selected) { selected = .appearance }
        }
        .padding(OrivioSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The APK "workspace" card: rounded (28dp), BackgroundElevated fill,
        // hairline border, inset from the screen edges on near-black. Content is
        // CLIPPED to the card so scrolled detail rows never spill outside it.
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(theme.palette.backgroundElevated)
        )
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(OrivioPrimitives.neutral750, lineWidth: 1)
        )
        .padding(.horizontal, OrivioSpacing.xxl)
        .padding(.vertical, OrivioSpacing.xl)
        .background(ATVBackground())
    }

    // MARK: - Vertical rail (Classic — tall pills)

    private var rail: some View {
        // 220dp rail, pills vertically centered (matches the APK's
        // spacedBy(10, CenterVertically)). 10 categories fit at 56dp each.
        VStack(spacing: OrivioSpacing.sm) {
            ForEach(visibleCategories) { category in
                Button {
                    selected = category
                } label: {
                    SettingsRailButton(category: category, selected: selected == category)
                }
                .buttonStyle(PlainCardButtonStyle())
                .focused($railFocus, equals: category)
                // Live-preview: focusing a pill shows its detail (APK behavior)
                // — EXCEPT on the entry event. tvOS enters the rail at the
                // geometrically nearest pill; snapping back to `selected` there
                // keeps the pane you were on. Later moves preview normally.
                .onFocusChange { focused in
                    guard focused else { return }
                    if inRail {
                        selected = category
                    } else {
                        inRail = true
                        if category != selected { railFocus = selected }
                    }
                }
            }
        }
        .frame(width: 300)
        .frame(maxHeight: .infinity, alignment: .center)
        .focusSection()
        // Entering the rail lands on the pane you're viewing, not a stale row.
        .defaultFocus($railFocus, selected)
        .onChange(of: railFocus) { _, newValue in
            if newValue == nil { inRail = false }
        }
    }

    // MARK: - Detail

    private var detail: some View {
        SettingsCategoryPane(category: selected)
    }
}

/// The detail pane for one settings category.
///
/// Every settings shell renders the SAME panes — Classic's two-pane rail, the
/// Apple TV list, Stremio, Max and Hulu. This is the single switch they all go
/// through, so adding or retiring a category is one edit, not five (each shell
/// keeps its own chrome around this).
struct SettingsCategoryPane: View {
    let category: SettingsCategory

    var body: some View {
        let _ = NTVRenderProbe.evaluated(.settingsPane)
        switch category {
        case .account:           AccountSettingsDetail()
        case .appearance:        AppearanceDetail()
        case .layout:            LayoutSettingsDetail()
        case .contentDiscovery:  ContentDiscoveryDetail()
        case .integration:       IntegrationsDetail()
        case .plugins:           PluginsSettingsDetail()
        case .playback:          PlaybackSettingsDetail()
        case .performance:       PerformanceSettingsDetail()
        case .trakt:             TraktDetail()
        case .about:             AboutDetail()
        }
    }
}

// MARK: - Rail button (Classic — icon + title + chevron, pill highlight)

private struct SettingsRailButton: View {
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let category: SettingsCategory
    let selected: Bool

    private var active: Bool { isFocused || selected }

    // Selected pill = solid accent fill with dark text (a real "you are here"
    // marker); focused-but-not-selected = accent ring on a faint fill; idle =
    // fully transparent so the rail reads as a clean list, not a stack of boxes.
    private var textColor: Color {
        if selected { return theme.palette.onSecondary }
        return isFocused ? theme.palette.textPrimary : theme.palette.textSecondary
    }

    var body: some View {
        HStack(spacing: OrivioSpacing.sm) {
            Image(systemName: category.icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(textColor)
                .frame(width: 24)
            Text(category.railTitle)
                .font(.system(size: 21, weight: active ? .bold : .medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: OrivioSpacing.xs)
        }
        .padding(.horizontal, 20)
        .frame(height: 58)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    selected ? theme.palette.secondary
                    : (isFocused ? theme.palette.backgroundCard.opacity(0.6) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isFocused && !selected ? theme.palette.focusRing : .clear,
                    lineWidth: 3
                )
        )
        .animation(perf.motion(FusionFocus.liftAnimation), value: isFocused)
        .animation(perf.motion(FusionMotion.focusMove), value: selected)
    }
}

// MARK: - Detail scaffolding

/// A rounded, accent-tinted tile holding an SF Symbol. Gives every settings row
/// a consistent, scannable icon "chip" (iOS-Settings style) — the core visual
/// motif of the redesigned panes.
struct SettingsIconTile: View {
    @EnvironmentObject private var theme: ThemeManager
    let symbol: String
    var size: CGFloat = 48
    /// True inside a focused nTV row (off-white): a dark glyph on a faint tile.
    var onLight = false

    var body: some View {
        if onLight {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(NTVDesign.background.opacity(0.08))
                .overlay(
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.46, weight: .semibold))
                        .foregroundStyle(NTVDesign.background)
                )
                .frame(width: size, height: size)
        } else {
            tile
        }
    }

    private var tile: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [theme.palette.secondary.opacity(0.32), theme.palette.secondary.opacity(0.16)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(theme.palette.secondary.opacity(0.35), lineWidth: 1)
            )
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(theme.palette.secondary)
            )
            .frame(width: size, height: size)
    }
}

struct SettingsDetailHeader: View {
    @EnvironmentObject private var theme: ThemeManager
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: OrivioSpacing.md) {
                // Accent spine: legacy looks only. In nTV it read as a stray
                // selection mark and pushed the title off the rows' column.
                if !isNTV {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(theme.palette.secondary)
                        .frame(width: 6, height: 44)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 40, weight: isNTV ? .semibold : .heavy))
                        .foregroundStyle(theme.palette.textPrimary)
                    Text(subtitle)
                        .font(.system(size: isNTV ? 24 : 21))
                        .foregroundStyle(theme.palette.textSecondary)
                }
            }
        }
        .padding(.horizontal, isNTV ? OrivioSpacing.lg : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isNTV: Bool { theme.palette.id == NTVDesign.palette.id }
}

/// A grouped settings section rendered as a rounded card (title + optional
/// subtitle + rows), matching the APK's `secondaryCardRadius` (18dp) groups.
struct SettingsGroupCard<Content: View>: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.colorScheme) private var scheme
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        let _ = NTVRenderProbe.evaluated(.settingsGroup)
        VStack(alignment: .leading, spacing: OrivioSpacing.sm) {
            // Section label sits ABOVE the card (grouped-list style) — the
            // accent-tinted, letter-spaced title reads as a real section break
            // instead of another boxed header stacked inside the card.
            if !title.isEmpty || (subtitle?.isEmpty == false) {
                VStack(alignment: .leading, spacing: 3) {
                    if !title.isEmpty {
                        // nTV: a readable section title instead of small caps.
                        if isNTV {
                            Text(title)
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundStyle(theme.palette.textPrimary)
                        } else {
                            Text(title.uppercased())
                                .font(.system(size: 18, weight: .bold))
                                .tracking(1.6)
                                .foregroundStyle(theme.palette.secondary)
                        }
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: isNTV ? 22 : 19))
                            .foregroundStyle(isNTV ? theme.palette.textSecondary : theme.palette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // nTV: one text column, titles and rows alike.
                .padding(.horizontal, isNTV ? OrivioSpacing.lg : 8)
                .padding(.bottom, 2)
            }
            // The rows live in one shared surface; each row is flat until
            // focused, so the card groups them like a single list.
            VStack(spacing: 4) {
                content
            }
            .padding(isNTV ? 0 : OrivioSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            // nTV: no translucent card. Rows sit straight on the opaque pane;
            // three stacked alpha layers over the full-screen artwork were the
            // likely cause of the Settings frame drops (build 59 audit).
            .background(
                RoundedRectangle(cornerRadius: theme.settingsCardRadius, style: .continuous)
                    .fill(isNTV ? Color.clear : theme.palette.backgroundCard.opacity(0.32))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.settingsCardRadius, style: .continuous)
                    // Hairline reads mid-grey on dark; in ATV light mode that
                    // same grey is a heavy outline — use a soft dark line.
                    .strokeBorder(isNTV ? Color.clear : (scheme == .light ? Color.black.opacity(0.10)
                                  : OrivioPrimitives.neutral750.opacity(0.55)), lineWidth: 1)
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isNTV: Bool { theme.palette.id == NTVDesign.palette.id }
}

/// A tappable settings row with strong focus, matching the Android SettingsActionRow.
struct SettingsActionRow: View {
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let title: String
    var subtitle: String?
    var value: String?
    var leadingIcon: String?

    var body: some View {
        let ink = SettingsInk(theme: theme, focused: isFocused)
        HStack(spacing: OrivioSpacing.md) {
            if let leadingIcon {
                SettingsIconTile(symbol: leadingIcon, onLight: ink.onLight)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: ink.titleSize, weight: .semibold))
                    .foregroundStyle(ink.primary)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: ink.subtitleSize))
                        .foregroundStyle(ink.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 1000, alignment: .leading)
                }
            }
            Spacer(minLength: OrivioSpacing.lg)
            if let value, !value.isEmpty {
                Text(NTVFrench.label(value))
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(ink.accent)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(ink.secondary)
        }
        .padding(.horizontal, OrivioSpacing.md)
        .padding(.vertical, OrivioSpacing.md)
        .frame(minHeight: 72)
        .frame(maxWidth: .infinity)
        .background(SettingsRowBackground(isFocused: isFocused))
        // Was a spring, so one row type bounced while the value row directly
        // beneath it eased. One focus response for the whole app.
        .animation(perf.motion(FusionFocus.liftAnimation), value: isFocused)
    }
}

/// A service to connect: its name, its state, and a check once it is done.
struct SettingsAccountRow: View {
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let title: String
    let subtitle: String
    let connected: Bool
    /// Short name of a debrid service, in place of an icon.
    var badge: String? = nil
    var preferred = false

    var body: some View {
        let ink = SettingsInk(theme: theme, focused: isFocused)
        // Green does not read on the off-white surface: the check says it.
        let state = connected && !ink.onLight ? OrivioPrimitives.success : ink.secondary
        HStack(spacing: OrivioSpacing.lg) {
            if let badge {
                Text(badge)
                    .font(.system(size: 23, weight: .heavy))
                    .foregroundStyle(connected ? Color.white : ink.primary)
                    .frame(width: 58, height: 42)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(connected ? OrivioPrimitives.success
                                  : ink.onLight ? Color.black.opacity(0.1) : Color.white.opacity(0.1))
                    )
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: ink.titleSize, weight: .semibold))
                    .foregroundStyle(ink.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: ink.subtitleSize))
                    .foregroundStyle(state)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: OrivioSpacing.lg)
            if preferred {
                Text("Préféré")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(ink.accent)
            }
            Image(systemName: connected ? "checkmark.circle.fill" : "plus.circle")
                .font(.system(size: 28))
                .foregroundStyle(state)
        }
        .padding(.horizontal, OrivioSpacing.md)
        .padding(.vertical, OrivioSpacing.md)
        .frame(minHeight: 72)
        .frame(maxWidth: .infinity)
        .background(SettingsRowBackground(isFocused: isFocused))
        .animation(perf.motion(FusionFocus.liftAnimation), value: isFocused)
    }
}

/// nTV settings rows (build 59): focus is the solid off-white surface every
/// focused nTV control uses, so a focused row's text turns dark, and rows
/// are set larger for the sofa. Other themes keep their palette and sizes.
@MainActor
struct SettingsInk {
    let theme: ThemeManager
    let focused: Bool
    var isNTV: Bool { theme.palette.id == NTVDesign.palette.id }
    var onLight: Bool { isNTV && focused }
    var onLightAccessory: Bool { onLight }
    var primary: Color { onLight ? NTVDesign.background : theme.palette.textPrimary }
    var secondary: Color { onLight ? NTVDesign.background.opacity(0.72) : theme.palette.textSecondary }
    var tertiary: Color { onLight ? NTVDesign.background.opacity(0.6) : theme.palette.textTertiary }
    var accent: Color { onLight ? NTVDesign.background : theme.palette.secondary }
    var titleSize: CGFloat { isNTV ? 29 : 25 }
    var subtitleSize: CGFloat { isNTV ? 23 : 20 }
}

/// Shared row backdrop for the redesigned settings: transparent when idle so
/// rows read as one grouped list, and a highlight when focused (nTV: solid
/// off-white, no ring). No per-row scale — the fill alone carries focus.
struct SettingsRowBackground: View {
    @EnvironmentObject private var theme: ThemeManager
    let isFocused: Bool

    var body: some View {
        if theme.palette.id == NTVDesign.palette.id {
            // Opacity 0 draws nothing: a clear shadow was a blur per row at rest.
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(NTVDesign.textPrimary)
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                .opacity(isFocused ? 1 : 0)
        } else {
            RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                .fill(isFocused ? theme.palette.focusBackground : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                        .strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 3)
                )
        }
    }
}

struct DetailScaffold<Content: View>: View {
    @EnvironmentObject private var theme: ThemeManager
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical) {
            // Lazy: opening a section built all of it in one frame, 53 fps on
            // the owner's TV (1 Dec 2026). Only the groups on screen are built.
            LazyVStack(alignment: .leading, spacing: OrivioSpacing.xl) {
                SettingsDetailHeader(title: title, subtitle: subtitle)
                    .padding(.bottom, OrivioSpacing.xs)
                content
            }
            .padding(.horizontal, OrivioSpacing.xl)
            .padding(.top, OrivioSpacing.lg)
            .padding(.bottom, OrivioSpacing.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Clips scrolled content to the pane so rows stay inside the workspace card.
    }
}

// MARK: - Appearance detail

/// Settings → Appearance: every "how the app looks" control in one pane —
/// the app theme, the accent palette, AMOLED, font, the independent
/// detail/profile/player look axes, and how much of settings to expose.
/// (Was split across an Appearance and a Themes pane; they were the same
/// subject and the rail listed them twice.)
struct AppearanceDetail: View {
    @EnvironmentObject private var theme: ThemeManager
    @AppStorage("ntv.seasonal.halloween.enabled") private var halloweenEnabled = true
    @AppStorage("ntv.seasonal.christmas.enabled") private var christmasEnabled = true
    @AppStorage("ntv.seasonal.snow.enabled") private var snowEnabled = false

    var body: some View {
        DetailScaffold(title: SettingsCategory.appearance.title, subtitle: SettingsCategory.appearance.subtitle) {
            SettingsGroupCard(title: "Décor saisonnier", subtitle: "De petits ornements en octobre et pour les fêtes, avec les couleurs habituelles de l’app") {
                SettingsToggleCard(title: "Décor d’octobre", subtitle: "Citrouille, chauve-souris et détails discrets sur les bords des menus", isOn: $halloweenEnabled)
                    .accessibilityIdentifier("ntv.settings.halloween")
                SettingsToggleCard(title: "Décor de Noël", subtitle: "Du 20 novembre au 6 janvier : traîneau du Père Noël, flocons, étoile, sapin et guirlande sur le menu", isOn: $christmasEnabled)
                    .accessibilityIdentifier("ntv.settings.christmas")
                SettingsToggleCard(title: "Neige sur l’Accueil", subtitle: "Une neige légère derrière les affiches, dès qu’elle est activée. Coupée avec Réduire les animations et sur les Apple TV plus anciennes", isOn: $snowEnabled)
                    .disabled(!christmasEnabled)
                    .accessibilityIdentifier("ntv.settings.snow")
            }
            SettingsGroupCard(title: "Couleur d’accent", subtitle: "Couleur des éléments sélectionnés") {
                ScrollView(.horizontal) {
                    HStack(spacing: OrivioSpacing.md) {
                        ForEach(OrivioThemes.all) { palette in
                            Button { theme.setPalette(palette) } label: {
                                ColorSwatchCard(palette: palette, selected: theme.palette.id == palette.id)
                            }
                            .buttonStyle(PlainCardButtonStyle())
                        }
                    }
                    // Breathing room for the focus ring; the scroll stays
                    // CLIPPED so swatches don't ride over the rest of the pane.
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                }

                SettingsToggleCard(
                    title: "Fond noir",
                    subtitle: "Utiliser un fond noir uni",
                    isOn: Binding(get: { theme.amoled }, set: { theme.amoled = $0 })
                )
            }

            SettingsGroupCard(title: "Police", subtitle: "Police utilisée dans l’app") {
                HStack(spacing: OrivioSpacing.md) {
                    ForEach(AppFont.allCases) { font in
                        Button { theme.font = font } label: {
                            SelectableChip(title: font.displayName, selected: theme.font == font)
                                .fontDesign(font.design)
                        }
                        .buttonStyle(PlainCardButtonStyle())
                    }
                }
            }

            SettingsGroupCard(title: "Mode d’utilisation", subtitle: theme.experienceMode.summary) {
                HStack(spacing: OrivioSpacing.md) {
                    ForEach(ExperienceMode.allCases) { mode in
                        Button { theme.experienceMode = mode } label: {
                            SelectableChip(title: mode.displayName, selected: theme.experienceMode == mode)
                        }
                        .buttonStyle(PlainCardButtonStyle())
                    }
                }
                Text("Le mode Essentiel affiche les réglages courants. Le mode Avancé donne aussi accès aux plugins et aux options du lecteur.")
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textTertiary)
            }

            SettingsGroupCard(title: "Style des réglages", subtitle: theme.settingsUiStyle.summary) {
                HStack(spacing: OrivioSpacing.md) {
                    ForEach(SettingsUiStyle.allCases) { style in
                        Button { theme.settingsUiStyle = style } label: {
                            SelectableChip(title: style.displayName, selected: theme.settingsUiStyle == style)
                        }
                        .buttonStyle(PlainCardButtonStyle())
                    }
                }
                Text("Choisissez la forme des cartes et des lignes de réglages.")
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textTertiary)
            }
        }
    }

}

/// Reusable focus-aware selection chip (accent fill on focus, readable in
/// every state) — used by the theme font picker and other inline selectors.
struct SelectableChip: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let title: String
    let selected: Bool

    var body: some View {
        if theme.palette.id == NTVDesign.palette.id { ntvChip } else { legacyChip }
    }

    /// nTV: text first like the Sources filters — the current choice is
    /// outlined, focus is the solid off-white pill.
    private var ntvChip: some View {
        Text(NTVFrench.label(title))
            .font(.system(size: 24, weight: selected || isFocused ? .semibold : .medium))
            .foregroundStyle(isFocused ? NTVDesign.background : (selected ? NTVDesign.textPrimary : NTVDesign.textSecondary))
            .frame(maxWidth: .infinity)
            .padding(.vertical, OrivioSpacing.md)
            .ntvFocusSurface(Capsule(style: .continuous), isFocused, shadow: 0.4, radius: 14, y: 6)
            .overlay(Capsule(style: .continuous)
                .strokeBorder(NTVDesign.textPrimary.opacity(selected && !isFocused ? 0.8 : 0), lineWidth: 2))
            .focusLift(1.05, isFocused)
    }

    private var legacyChip: some View {
        Text(NTVFrench.label(title))
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(isFocused ? theme.palette.onSecondary : (selected ? theme.palette.onAccentTint : theme.palette.textSecondary))
            .frame(maxWidth: .infinity)
            .padding(.vertical, OrivioSpacing.md)
            .background(
                RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                    .fill(isFocused ? theme.palette.secondary
                          : (selected ? theme.palette.secondary.opacity(0.28) : theme.palette.backgroundCard.opacity(0.85)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                    .strokeBorder(isFocused ? theme.palette.focusRing : (selected ? theme.palette.secondary : .clear),
                                  lineWidth: isFocused ? 4 : 2)
            )
            .focusLift(OrivioFocus.card, isFocused)
    }
}

/// A colored accent swatch card (circle + name, check when selected) for the
/// horizontal Color Theme row.
private struct ColorSwatchCard: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let palette: ThemePalette
    let selected: Bool

    var body: some View {
        VStack(spacing: OrivioSpacing.sm) {
            ZStack {
                Circle().fill(palette.secondary).frame(width: 60, height: 60)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(palette.onSecondary)
                }
            }
            Text(palette.displayName)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(theme.palette.textPrimary)
        }
        .frame(width: 150, height: 130)
        .background(
            RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                .fill(isFocused ? theme.palette.focusBackground : theme.palette.background.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                .strokeBorder(isFocused ? theme.palette.focusRing
                              : (selected ? theme.palette.secondary : .clear), lineWidth: isFocused ? 4 : 2)
        )
    }
}

/// A pill switch matching the APK's toggle (dark when off, accent when on,
/// with a sliding white knob).
struct OrivioSwitch: View {
    @EnvironmentObject private var theme: ThemeManager
    let isOn: Bool
    /// True inside a focused nTV row (off-white): dark track when on.
    var onLight = false

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                // `.primary` == white under Classic's forced-dark scheme;
                // flips to a visible dark track in ATV light mode.
                .fill(onLight ? (isOn ? NTVDesign.background : NTVDesign.background.opacity(0.2))
                      : (isOn ? theme.palette.secondary : Color.primary.opacity(0.18)))
                .frame(width: 64, height: 36)
            Circle()
                // The knob has to read against TWO different tracks: the dark
                // off-track and the accent on-track. A hardcoded white knob
                // vanished on the White theme, whose accent track is white too
                // — the "toggles are invisible with the white colour" report.
                // `onSecondary` is the accent's own ink (dark on White), so the
                // knob contrasts when on; white is right for the dark off-track.
                .fill(onLight ? Color.white : (isOn ? theme.palette.onSecondary : Color.white))
                .frame(width: 28, height: 28)
                .padding(4)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isOn)
    }
}

/// A toggle row rendered as a focusable card (title + subtitle + pill switch),
/// matching the APK's toggle rows.
struct SettingsToggleCard: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            ToggleCardLabel(title: title, subtitle: subtitle, isOn: isOn)
        }
        .buttonStyle(PlainCardButtonStyle())
    }
}

private struct ToggleCardLabel: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let title: String
    let subtitle: String
    let isOn: Bool

    var body: some View {
        let ink = SettingsInk(theme: theme, focused: isFocused)
        HStack(spacing: OrivioSpacing.lg) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: ink.isNTV ? 28 : 24, weight: .medium))
                    .foregroundStyle(ink.primary)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: ink.isNTV ? 22 : 18))
                        .foregroundStyle(ink.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            OrivioSwitch(isOn: isOn, onLight: ink.onLight)
        }
        .padding(.horizontal, OrivioSpacing.lg)
        .padding(.vertical, ink.isNTV ? 8 : 0)
        .frame(minHeight: 68)
        .background(
            RoundedRectangle(cornerRadius: theme.settingsRowRadius, style: .continuous)
                .fill(ink.isNTV ? (isFocused ? NTVDesign.textPrimary : Color.clear)
                      : (isFocused ? theme.palette.focusBackground : theme.palette.backgroundCard.opacity(0.5)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.settingsRowRadius, style: .continuous)
                .strokeBorder(isFocused && !ink.isNTV ? theme.palette.focusRing : .clear, lineWidth: 4)
        )
    }
}

/// A navigation-style row with a trailing value + chevron. Focus = brighter
/// fill + thick accent ring so the selected row is always unmistakable.
struct SettingsValueCard: View {
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let title: String
    let subtitle: String
    let value: String
    var icon: String = "puzzlepiece.extension.fill"

    var body: some View {
        let ink = SettingsInk(theme: theme, focused: isFocused)
        HStack(spacing: OrivioSpacing.md) {
            SettingsIconTile(symbol: icon, onLight: ink.onLight)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: ink.titleSize, weight: .semibold))
                    .foregroundStyle(ink.primary)
                Text(subtitle).font(.system(size: ink.subtitleSize))
                    .foregroundStyle(ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: OrivioSpacing.lg)
            Text(NTVFrench.label(value)).font(.system(size: ink.isNTV ? 26 : 24, weight: .bold))
                .foregroundStyle(ink.accent)
            Image(systemName: "chevron.right").font(.system(size: 18, weight: .semibold))
                .foregroundStyle(ink.secondary)
        }
        .padding(.horizontal, OrivioSpacing.md)
        .padding(.vertical, OrivioSpacing.md)
        .frame(minHeight: 72)
        .background(SettingsRowBackground(isFocused: isFocused))
        .animation(perf.motion(FusionFocus.liftAnimation), value: isFocused)
    }
}

// MARK: - Add-ons detail

/// Settings → Account: Orivio account sign-in/status + Manage Profiles. Both
/// were moved here from the "Who's watching" gate so account and profile
/// management live in Settings.
struct AccountSettingsDetail: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var account: OrivioAccountManager
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var addonManager: AddonManager
    @EnvironmentObject private var stremio: StremioAccountStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var progressStore: ProgressStore
    @EnvironmentObject private var watchedStore: WatchedStore
    @EnvironmentObject private var trakt: TraktStore
    @EnvironmentObject private var debrid: DebridStore
    @EnvironmentObject private var plugins: PluginStore
    @EnvironmentObject private var playerSettings: PlayerSettingsStore
    @EnvironmentObject private var tmdbSettings: TMDBSettingsStore
    @EnvironmentObject private var streamBadges: StreamBadgeStore
    @State private var showAccount = false
    @State private var showProfiles = false
    @State private var showParty = false
    @State private var partyTitle: NTVPartyMedia?

    var body: some View {
        DetailScaffold(title: SettingsCategory.account.title, subtitle: SettingsCategory.account.subtitle) {
            SettingsGroupCard(title: "") {
                Button { showAccount = true } label: {
                    SettingsValueCard(
                        title: "Comptes",
                        subtitle: account.authState.isSignedIn
                            ? "Comptes, synchronisation et sauvegardes"
                            : "Connecter votre compte ou Stremio",
                        value: accountStatus
                    )
                }
                .buttonStyle(PlainCardButtonStyle())

                Button { showProfiles = true } label: {
                    SettingsActionRow(
                        title: "Personnaliser les profils",
                        subtitle: "Choisir un avatar, renommer et gérer vos profils",
                        value: "\(profiles.profiles.count)",
                        leadingIcon: "person.2.fill"
                    )
                }
                .buttonStyle(PlainCardButtonStyle())

                if NTVPartyCenter.isAvailable {
                    Button { showParty = true } label: {
                        SettingsActionRow(
                            title: "Watch party",
                            subtitle: "Regarder à plusieurs, chacun chez soi et dans sa qualité",
                            leadingIcon: "tv.fill"
                        )
                    }
                    .buttonStyle(PlainCardButtonStyle())
                    .accessibilityIdentifier("ntv.settings.party")
                }

            }

            // Which pieces each profile keeps for itself vs. shares — the same
            // choice the Trakt pane's "Separate Trakt per profile" switch
            // offers, one switch per category. Only meaningful with 2+
            // profiles. Watch data (progress, library, watched, collections,
            // home layout) is ALWAYS per profile — profiles would be
            // meaningless otherwise — and the Trakt & SIMKL switch stays in
            // its own pane next to the logins it governs.
            if profiles.profiles.count > 1 {
                SettingsGroupCard(
                    title: "Réglages propres à chaque profil",
                    subtitle: "Activé : chaque profil garde ses propres réglages. Désactivé : les réglages sont partagés sur cette TV. Les anciennes préférences restent conservées."
                ) {
                    separationToggles
                }
            }
        }
        .fullScreenCover(isPresented: $showAccount) {
            ZStack {
                ATVBackground()
                AccountView()
            }
            .environmentObject(theme)
            .environmentObject(account)
            .environmentObject(profiles)
            .environmentObject(addonManager)
            .environmentObject(library)
            .environmentObject(progressStore)
            .environmentObject(watchedStore)
            .environmentObject(stremio)
            .environmentObject(trakt)
            .environmentObject(debrid)
            .environmentObject(plugins)
            .onExitCommand { showAccount = false }
        }
        // The title opens once this cover is gone: a push under it is lost.
        .fullScreenCover(isPresented: $showParty, onDismiss: {
            if let partyTitle { NTVPartyCenter.shared.openRequests.send(partyTitle) }
            partyTitle = nil
        }) {
            NTVPartyView(onOpen: { partyTitle = $0; showParty = false }, onClose: { showParty = false })
                .environmentObject(theme)
        }
        .fullScreenCover(isPresented: $showProfiles) {
            ProfileManageView { showProfiles = false }
                .environmentObject(theme)
                .environmentObject(profiles)
                .environmentObject(addonManager)
        }
    }

    private var accountStatus: String {
        switch account.authState {
        case .signedIn(_, let email): return email.isEmpty ? "Compte nTV connecté" : email
        case .loading: return "..."
        case .signedOut:
            return stremio.isSignedIn ? (stremio.email ?? "Stremio connecté") : ""
        }
    }

    /// One switch per split category. Add-ons/plugins/debrid also resync so
    /// the account converges on the new scope (shared = profile 1's rows).
    @ViewBuilder
    private var separationToggles: some View {
        SettingsToggleCard(
            title: "Addons",
            subtitle: "Chaque profil choisit et organise ses addons",
            isOn: Binding(
                get: { addonManager.perProfileEnabled },
                set: { addonManager.setPerProfile($0); resyncAfterScopeChange() }
            )
        )
        SettingsToggleCard(
            title: "Plugins",
            subtitle: "Chaque profil garde ses dépôts et plugins",
            isOn: Binding(
                get: { plugins.perProfileEnabled },
                set: { plugins.setPerProfile($0); resyncAfterScopeChange() }
            )
        )
        SettingsToggleCard(
            title: "Comptes de débridage",
            subtitle: "Chaque profil choisit ses comptes et son service de débridage préféré",
            isOn: Binding(
                get: { debrid.perProfileEnabled },
                set: { debrid.setPerProfile($0); resyncAfterScopeChange() }
            )
        )
        SettingsToggleCard(
            title: "Lecteur et sous-titres",
            subtitle: "Chaque profil garde ses réglages de lecture et de sous-titres",
            isOn: Binding(
                get: { playerSettings.perProfileEnabled },
                set: { playerSettings.setPerProfile($0) }
            )
        )
        SettingsToggleCard(
            title: "TMDB",
            subtitle: "Chaque profil choisit sa clé TMDB, sa langue et ses métadonnées",
            isOn: Binding(
                get: { tmdbSettings.perProfileEnabled },
                set: { tmdbSettings.setPerProfile($0) }
            )
        )
        SettingsToggleCard(
            title: "Thème et apparence",
            subtitle: "Chaque profil choisit ses couleurs, sa police et son style",
            isOn: Binding(
                get: { theme.perProfileEnabled },
                set: { theme.setPerProfile($0) }
            )
        )
        SettingsToggleCard(
            title: "Badges des sources",
            subtitle: "Chaque profil choisit ses badges et leur taille",
            isOn: Binding(
                get: { streamBadges.perProfileEnabled },
                set: { streamBadges.setPerProfile($0) }
            )
        )
    }

    private func resyncAfterScopeChange() {
        SyncCoordinator.shared.requestFullSync("per-profile scope changed")
    }
}

/// Content & Discovery — the APK folds add-ons, catalogs and collections into
/// one section, so this pane hosts add-on management plus a Collections entry.
/// Content & Discovery pane: a single "Addons" drill-in row (APK behavior).
struct ContentDiscoveryDetail: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var addonManager: AddonManager
    @EnvironmentObject private var collections: CollectionsStore
    @EnvironmentObject private var homeCatalogSettings: HomeCatalogSettingsStore
    @EnvironmentObject private var streamBadges: StreamBadgeStore
    @ObservedObject private var liveTV = LiveTVSettingsStore.shared
    @State private var showAddons = false
    @State private var badgeURLInput = ""
    @State private var badgeImporting = false
    @State private var iptvURLInput = ""
    @State private var iptvImporting = false
    @State private var iptvStatus: String?
    @State private var showIPTVPhoneAdd = false
    @State private var providerServer = ""
    @State private var providerUsername = ""
    @State private var providerPassword = ""
    @State private var providerStatus: String?
    @State private var providerImporting = false

    var body: some View {
        DetailScaffold(title: SettingsCategory.contentDiscovery.title, subtitle: SettingsCategory.contentDiscovery.subtitle) {
            SettingsGroupCard(title: "") {
                Button { showAddons = true } label: {
                    SettingsValueCard(
                        title: "Addons",
                        subtitle: "Gérer les addons, l’ordre des catalogues et les collections",
                        value: "\(addonManager.addons.count)"
                    )
                }
                .buttonStyle(PlainCardButtonStyle())
            }
            SettingsGroupCard(title: "Catalogues") {
                OrivioDropdown(
                    title: "Actualisation automatique",
                    subtitle: "Actualiser les catalogues pendant que l’app est ouverte",
                    icon: "arrow.triangle.2.circlepath",
                    selection: String(homeCatalogSettings.autoRefreshMinutes),
                    options: [
                        OrivioDropdownOption("0", "Désactivé"),
                        OrivioDropdownOption("15", "Toutes les 15 minutes"),
                        OrivioDropdownOption("30", "Toutes les 30 minutes"),
                        OrivioDropdownOption("60", "Toutes les heures")
                    ]
                ) { homeCatalogSettings.autoRefreshMinutes = Int($0) ?? 0 }
            }
            SettingsGroupCard(title: "IPTV et TV en direct", subtitle: "Choisir où utiliser votre source personnelle") {
                SettingsToggleCard(
                    title: "Onglet TV en direct",
                    subtitle: "Afficher l’onglet TV en direct dans le menu",
                    isOn: $liveTV.enabled
                )

                iptvPlaylistControls

                if liveTV.enabled {
                    // Location/language are paths into iptv-org's playlist
                    // tree — meaningless against a custom playlist, so they
                    // hide rather than sit there doing nothing.
                    if !liveTV.usesCustomPlaylist {
                        OrivioDropdown(
                            title: "Pays",
                            subtitle: "Choisir le pays des chaînes intégrées",
                            icon: "globe",
                            selection: liveTV.countryCode,
                            options: LiveTVSettingsStore.countries.map { country in
                                OrivioDropdownOption(country.code, country.code.isEmpty ? country.name
                                    : Locale(identifier: "fr_FR").localizedString(forRegionCode: country.code.uppercased()) ?? country.name)
                            }
                        ) { liveTV.countryCode = $0 }

                        OrivioDropdown(
                            title: "Langue préférée",
                            subtitle: "Filtrer les chaînes intégrées par langue",
                            icon: "character.bubble",
                            selection: liveTV.languageCode,
                            options: LiveTVSettingsStore.languages.map { language in
                                OrivioDropdownOption(language.code, language.code.isEmpty ? language.name
                                    : Locale(identifier: "fr_FR").localizedString(forLanguageCode: language.code)?.capitalized ?? language.name)
                            }
                        ) { liveTV.languageCode = $0 }
                    }
                }
            }
            SettingsGroupCard(title: "Badges", subtitle: "Afficher les badges Badger dans les listes de sources") {
                badgeControls
            }
        }
        .fullScreenCover(isPresented: $showAddons) {
            ZStack {
                ATVBackground()
                AddonsManagementView()
            }
            .environmentObject(theme)
            .environmentObject(addonManager)
            .environmentObject(collections)
            .environmentObject(homeCatalogSettings)
            .onExitCommand { showAddons = false }
        }
    }

    /// Custom IPTV playlist: paste an M3U/M3U8 URL, validate it by actually
    /// fetching and parsing it (a URL that yields zero channels is refused —
    /// storing it would just blank the Live TV tab), then it REPLACES the
    /// built-in iptv-org list until removed. Same shape as the badge import
    /// below.
    @ViewBuilder
    private var iptvPlaylistControls: some View {
        if liveTV.usesCustomPlaylist {
            HStack(spacing: OrivioSpacing.md) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(theme.palette.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Source IPTV configurée")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(theme.palette.textPrimary)
                    Text(liveTV.customPlaylistDisplayURL)
                        .font(.system(size: 22))
                        .foregroundStyle(theme.palette.textTertiary)
                        .lineLimit(1)
                }
                Spacer()
                Button("Supprimer") {
                    liveTV.customPlaylistURL = ""
                    iptvStatus = nil
                }
                .font(.system(size: 22, weight: .semibold))
            }
            .padding(.vertical, 4)
            iptvDestinationsControls
        } else {
            // Playlist URLs are long; the QR page (the add-ons phone-paste
            // server, re-worded) is the comfortable way in. The field below
            // stays for short URLs and boxes with no phone handy.
            Button { showIPTVPhoneAdd = true } label: {
                SettingsActionRow(
                    title: "Ajouter avec mon téléphone",
                    subtitle: "Scanner le code QR puis coller le lien de la liste sur votre téléphone",
                    leadingIcon: "qrcode"
                )
            }
            .buttonStyle(PlainCardButtonStyle())
            .fullScreenCover(isPresented: $showIPTVPhoneAdd) {
                IPTVPhoneAddView { showIPTVPhoneAdd = false }
                    .environmentObject(theme)
            }

            HStack(spacing: OrivioSpacing.md) {
                TextField("Lien de votre liste M3U", text: $iptvURLInput)
                    .font(.system(size: 22))
                Button {
                    guard !iptvImporting else { return }
                    var url = iptvURLInput.trimmingCharacters(in: .whitespaces)
                    guard !url.isEmpty else { return }
                    if !url.contains("://") { url = "https://" + url }
                    guard let target = URL(string: url), NTVIPTVConfiguration.secure(target) else {
                        iptvStatus = "Utilisez le lien HTTPS fourni par votre service pour protéger vos identifiants."
                        return
                    }
                    iptvImporting = true
                    iptvStatus = nil
                    Task {
                        let channels = await M3UService.channels(from: url)
                        if channels.isEmpty {
                            iptvStatus = "Aucune chaîne trouvée. Vérifiez que le lien correspond à une liste M3U ou M3U8."
                        } else {
                            liveTV.customPlaylistURL = url
                            iptvStatus = nil
                            iptvURLInput = ""
                        }
                        iptvImporting = false
                    }
                } label: {
                    if iptvImporting {
                        ProgressView()
                    } else {
                        Text("Ajouter")
                            .font(.system(size: 22, weight: .semibold))
                    }
                }
            }
            if let iptvStatus {
                Text(iptvStatus)
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textSecondary)
            }
            Text("Collez le lien de votre liste M3U ou M3U8. Avec un compte nTV, elle suit aussi sur votre PC. Les filtres de pays et de langue concernent seulement la liste intégrée.")
                .font(.system(size: 22))
                .foregroundStyle(theme.palette.textTertiary)

            iptvProviderLogin
        }
    }

    /// Sign in with an IPTV provider's own login — the server address,
    /// username and password (Xtream Codes) most services hand out instead of
    /// a playlist link. Turned into that provider's playlist URL and checked
    /// exactly like a pasted one, so nothing downstream changes.
    @ViewBuilder
    private var iptvProviderLogin: some View {
        Text("Ou connecter votre fournisseur IPTV")
            .font(.system(size: 24, weight: .medium))
            .foregroundStyle(theme.palette.textPrimary)
            .padding(.top, OrivioSpacing.sm)
        TextField("Adresse HTTPS du serveur", text: $providerServer)
            .font(.system(size: 22))
            .textContentType(.URL)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
        TextField("Nom d’utilisateur", text: $providerUsername)
            .font(.system(size: 22))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
        HStack(spacing: OrivioSpacing.md) {
            SecureField("Mot de passe", text: $providerPassword)
                .font(.system(size: 22))
            Button {
                guard !providerImporting else { return }
                guard !providerUsername.trimmingCharacters(in: .whitespaces).isEmpty,
                      !providerPassword.trimmingCharacters(in: .whitespaces).isEmpty,
                      let url = LiveTVSettingsStore.providerPlaylistURL(
                          server: providerServer, username: providerUsername,
                          password: providerPassword) else {
                    providerStatus = "Saisissez une adresse HTTPS et les identifiants fournis par votre service."
                    return
                }
                providerImporting = true
                providerStatus = nil
                Task {
                    do {
                        guard let config = NTVIPTVConfiguration(playlist: url, destinations: [.tv], untyped: .tv) else {
                            throw StremioAPIError.invalidResponse
                        }
                        try await NTVIPTVCatalogService.shared.validateAccount(config: config)
                        liveTV.customPlaylistURL = url
                        providerStatus = nil
                        providerServer = ""; providerUsername = ""; providerPassword = ""
                    } catch {
                        providerStatus = "Connexion impossible. Vérifiez l’adresse HTTPS, les identifiants et l’état de votre abonnement."
                    }
                    providerImporting = false
                }
            } label: {
                if providerImporting {
                    ProgressView()
                } else {
                    Text("Se connecter")
                        .font(.system(size: 22, weight: .semibold))
                }
            }
        }
        if let providerStatus {
            Text(providerStatus)
                .font(.system(size: 22))
                .foregroundStyle(theme.palette.textSecondary)
        }
        Text("Connexion Xtream Codes. Après ajout, choisissez TV, Films, Séries ou plusieurs destinations.")
            .font(.system(size: 22))
            .foregroundStyle(theme.palette.textTertiary)
    }

    @ViewBuilder
    private var iptvDestinationsControls: some View {
        if liveTV.configuration == nil {
            Text("Cette source nécessite une adresse HTTPS. Remplacez son lien pour protéger vos identifiants.")
                .font(.system(size: 24)).foregroundStyle(theme.palette.textSecondary)
        }
        ForEach(NTVIPTVSection.allCases, id: \.self) { section in
            SettingsToggleCard(title: "Utiliser dans " + section.title,
                subtitle: section == .tv ? "Chaînes en direct" : "Afficher le catalogue dans " + section.title,
                isOn: Binding(get: { liveTV.destinations.contains(section) }, set: { enabled in
                    if enabled { liveTV.destinations.insert(section) }
                    else { liveTV.destinations.remove(section) }
                }))
                .accessibilityIdentifier("ntv.settings.iptv.destination." + section.rawValue)
        }
        if liveTV.destinations.isEmpty {
            Text("Source conservée, sans destination active.").font(.system(size: 24)).foregroundStyle(theme.palette.textSecondary)
        }
        if liveTV.configuration?.isXtream == false {
            OrivioDropdown(title: "Liens M3U sans type", subtitle: "Destination des liens qui ne précisent pas s’il s’agit de TV, films ou séries",
                icon: "line.3.horizontal.decrease", selection: liveTV.untypedM3USection.rawValue,
                options: NTVIPTVSection.allCases.map { OrivioDropdownOption($0.rawValue, $0.title) }) {
                    if let section = NTVIPTVSection(rawValue: $0) { liveTV.untypedM3USection = section }
                }
                .accessibilityIdentifier("ntv.settings.iptv.untyped")
            Text("Pour les séries M3U, les titres d’épisodes doivent préciser S01E01, S01E02… La présence de films et séries dépend de votre source.")
                .font(.system(size: 24)).foregroundStyle(theme.palette.textSecondary)
        }
    }

    /// Badger badge-pack import: paste a config URL (from the Badger editor's
    /// export / a community template), fetch + validate, show the live state,
    /// and allow removal. The chips then appear on Sources-page rows.
    @ViewBuilder
    private var badgeControls: some View {
        if streamBadges.isConfigured {
            HStack(spacing: OrivioSpacing.md) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(theme.palette.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(NTVFrench.count(streamBadges.filterCount, "filtre de badges actif", "filtres de badges actifs"))
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(theme.palette.textPrimary)
                    Text(streamBadges.sourceURL)
                        .font(.system(size: 22))
                        .foregroundStyle(theme.palette.textTertiary)
                        .lineLimit(1)
                }
                Spacer()
                Button("Récupérer depuis mon compte") {
                    Task { await streamBadges.syncFromAccount() }
                }
                .font(.system(size: 22, weight: .semibold))
                Button("Supprimer") { streamBadges.removeConfig() }
                    .font(.system(size: 22, weight: .semibold))
            }
            .padding(.vertical, 4)
            badgeExtraControls
            if let status = streamBadges.lastStatus {
                Text(NTVFrench.message(status))
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textSecondary)
            }
        } else {
            HStack(spacing: OrivioSpacing.md) {
                TextField("Lien de configuration des badges ou lien Pastebin", text: $badgeURLInput)
                    .font(.system(size: 22))
                Button {
                    guard !badgeImporting, !badgeURLInput.isEmpty else { return }
                    badgeImporting = true
                    Task {
                        await streamBadges.importConfig(from: badgeURLInput)
                        badgeImporting = false
                        if streamBadges.isConfigured { badgeURLInput = "" }
                    }
                } label: {
                    if badgeImporting {
                        ProgressView()
                    } else {
                        Text("Importer")
                            .font(.system(size: 22, weight: .semibold))
                    }
                }
            }
            Button("Récupérer depuis mon compte") {
                Task { await streamBadges.syncFromAccount() }
            }
            .font(.system(size: 22, weight: .semibold))

            badgeExtraControls
            if let status = streamBadges.lastStatus {
                Text(NTVFrench.message(status))
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textSecondary)
            }
            Text("Créez ou choisissez un pack de badges sur nintle.github.io/Badger, puis collez ici l’adresse de son fichier JSON, ou récupérez le pack déjà enregistré sur votre compte.")
                .font(.system(size: 22))
                .foregroundStyle(theme.palette.textTertiary)
        }
    }

    /// Size + profile pickers, shown in BOTH the configured and empty states.
    @ViewBuilder
    private var badgeExtraControls: some View {
        OrivioDropdown(
            title: "Taille des badges",
            icon: "textformat.size",
            selection: streamBadges.sizeRawUI,
            options: StreamBadgeStore.sizeOptions.map { OrivioDropdownOption($0.0, $0.1) }
        ) { streamBadges.setSize($0) }

        // Only when the account carries badge configs from 2+ Orivio apps —
        // run Sync from Account once to discover them.
        if !streamBadges.remoteProfiles.isEmpty {
            OrivioDropdown(
                title: "Profil de badges",
                icon: "person.2",
                selection: streamBadges.preferredRemoteProfileID.isEmpty
                    ? streamBadges.remoteProfiles[0].id
                    : streamBadges.preferredRemoteProfileID,
                options: streamBadges.remoteProfiles.map { OrivioDropdownOption($0.id, $0.label) }
            ) { id in
                streamBadges.preferredRemoteProfileID = id
                streamBadges.applyChosenRemoteProfile()
            }
        }
    }
}

/// Full add-ons management screen, opened from Content & Discovery. Structured
/// to mirror the APK's Add-ons screen: Install card → Catalog Order → Collections
/// → Refresh → Installed Add-ons list (with per-addon on/off, reorder, remove).
struct AddonsManagementView: View {
    @State private var showPhoneAdd = false
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var addonManager: AddonManager
    @EnvironmentObject private var collections: CollectionsStore
    @EnvironmentObject private var homeCatalogSettings: HomeCatalogSettingsStore

    @State private var newAddonURL = ""
    @State private var installing = false
    @State private var installMessage: String?
    @State private var showCollections = false
    @State private var showDiscover = false
    @State private var showCommunityCollections = false
    @State private var refreshing = false
    /// Bumped per refresh so a fast second sync can't have its status message
    /// overwritten by the first one's trailing "idle" linger.
    @State private var refreshGeneration = 0
    @State private var showExport = false
    @State private var showImport = false
    @State private var showHealth = false
    @State private var pendingRemoval: InstalledAddon?

    private static let refreshIdle = "Synchronise les addons avec votre compte et vos autres appareils"
    @State private var refreshSubtitle = AddonsManagementView.refreshIdle

    var body: some View {
        DetailScaffold(title: "Addons", subtitle: "Gérer les addons, l’ordre des catalogues et les collections") {
            // Install Add-on
            SettingsGroupCard(title: "Installer un addon", subtitle: "Ajouter un addon avec son lien d’installation") {
                HStack(spacing: OrivioSpacing.md) {
                    TextField("https://.../manifest.json", text: $newAddonURL)
                        .font(.system(size: 23))
                        .padding(.horizontal, OrivioSpacing.lg)
                        .padding(.vertical, OrivioSpacing.md)
                        .background(theme.palette.field, in: RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous))
                        .frame(maxWidth: 640)
                    Button { install() } label: {
                        if installing {
                            ProgressView().tint(theme.palette.onSecondary)
                        } else {
                            Text("Installer").font(.system(size: 23, weight: .semibold))
                        }
                    }
                    // Not disabled while installing: that disables the button
                    // you just pressed and drops focus to an arbitrary row.
                    // install() guards re-entry.
                    .disabled(newAddonURL.isEmpty)
                }

                if let installMessage {
                    Text(installMessage)
                        .font(.system(size: 23))
                        .foregroundStyle(installMessage.hasPrefix("Installé") ? OrivioPrimitives.success : OrivioPrimitives.error)
                }
            }

            // Discover: curated one-tap-install directory.
            Button { showDiscover = true } label: {
                SettingsActionRow(
                    title: "Découvrir des addons",
                    subtitle: "Parcourir les addons de sources, catalogues, métadonnées et sous-titres",
                    leadingIcon: "sparkle.magnifyingglass"
                )
            }
            .buttonStyle(PlainCardButtonStyle())

            // Collections
            Button { showCollections = true } label: {
                SettingsActionRow(
                    title: "Collections",
                    subtitle: "Regrouper les catalogues dans des lignes sur l’accueil",
                    value: collections.collections.isEmpty ? nil : "\(collections.collections.count)",
                    leadingIcon: "rectangle.stack.fill"
                )
            }
            .buttonStyle(PlainCardButtonStyle())

            // Community Collections — curated, HQ, one-tap-install collections
            // (major streaming services / studios) that need zero setup.
            Button { showCommunityCollections = true } label: {
                SettingsActionRow(
                    title: "Collections de la communauté",
                    subtitle: "Installer des collections de plateformes et de studios",
                    leadingIcon: "square.stack.3d.up.fill"
                )
            }
            .buttonStyle(PlainCardButtonStyle())

            // Sync Add-ons (two-way)
            Button { refresh() } label: {
                SettingsActionRow(
                    title: "Synchroniser les addons",
                    subtitle: refreshSubtitle,
                    value: refreshing ? "…" : nil,
                    leadingIcon: "arrow.clockwise"
                )
            }
            .buttonStyle(PlainCardButtonStyle())
            .disabled(refreshing)

            Button { showHealth = true } label: {
                SettingsActionRow(
                    title: "État des addons",
                    subtitle: "Repérer les addons lents ou indisponibles",
                    leadingIcon: "waveform.path.ecg"
                )
            }
            .buttonStyle(PlainCardButtonStyle())

            // Export Setup: QR with every installed manifest URL — scan with a
            // phone to keep your addon list for a fresh install.
            Button { showPhoneAdd = true } label: {
                SettingsActionRow(
                    title: "Ajouter avec mon téléphone",
                    subtitle: "Scanner le QR puis coller les liens d’installation sur votre téléphone",
                    leadingIcon: "qrcode"
                )
            }
            .buttonStyle(PlainCardButtonStyle())

            Button { showExport = true } label: {
                SettingsActionRow(
                    title: "Exporter mes addons",
                    subtitle: "Afficher un QR contenant les liens des addons installés",
                    leadingIcon: "qrcode"
                )
            }
            .buttonStyle(PlainCardButtonStyle())

            Button { showImport = true } label: {
                SettingsActionRow(
                    title: "Importer mes addons",
                    subtitle: "Restaurer vos addons avec une liste de liens exportés",
                    leadingIcon: "square.and.arrow.down"
                )
            }
            .buttonStyle(PlainCardButtonStyle())

            // Installed Add-ons
            SettingsGroupCard(title: "Addons installés") {
                if addonManager.addons.isEmpty {
                    Text("Aucun addon installé pour le moment.")
                        .font(.system(size: 23))
                        .foregroundStyle(theme.palette.textSecondary)
                } else {
                    ForEach(Array(addonManager.addons.enumerated()), id: \.element.id) { index, addon in
                        AddonRowView(
                            addon: addon,
                            canMoveUp: index > 0,
                            canMoveDown: index < addonManager.addons.count - 1,
                            onMoveUp: { addonManager.moveUp(addon) },
                            onMoveDown: { addonManager.moveDown(addon) },
                            onToggle: { addonManager.setEnabled(addon, !addon.enabled) },
                            onRemove: { pendingRemoval = addon }
                        )
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showCollections) {
            CollectionsCoverView { showCollections = false }
                .environmentObject(theme)
                .environmentObject(collections)
                .environmentObject(addonManager)
        }
        .fullScreenCover(isPresented: $showCommunityCollections) {
            CommunityCollectionsView { showCommunityCollections = false }
                .environmentObject(theme)
                .environmentObject(collections)
        }
        .fullScreenCover(isPresented: $showDiscover) {
            AddonDiscoverView { showDiscover = false }
                .environmentObject(theme)
                .environmentObject(addonManager)
        }
        .alert("Supprimer cet addon ?",
               isPresented: Binding(get: { pendingRemoval != nil },
                                    set: { if !$0 { pendingRemoval = nil } }),
               presenting: pendingRemoval) { addon in
            Button("Supprimer", role: .destructive) {
                addonManager.remove(addon)
                pendingRemoval = nil
            }
            Button("Annuler", role: .cancel) { pendingRemoval = nil }
        } message: { addon in
            Text("\(addon.manifest.name) sera supprimé de cet appareil et de votre compte. Vous pourrez le réinstaller avec son lien.")
        }
        .fullScreenCover(isPresented: $showPhoneAdd) {
            AddonPhoneAddView(addonManager: addonManager) { showPhoneAdd = false }
                .environmentObject(theme)
        }
        .fullScreenCover(isPresented: $showExport) {
            AddonExportView(
                urls: addonManager.addons.map(\.manifestURL),
                onDone: { showExport = false }
            )
            .environmentObject(theme)
        }
        .fullScreenCover(isPresented: $showImport) {
            AddonImportView(onDone: { showImport = false })
                .environmentObject(theme)
                .environmentObject(addonManager)
        }
        .fullScreenCover(isPresented: $showHealth) {
            AddonHealthView(onDone: { showHealth = false })
                .environmentObject(theme)
                .environmentObject(addonManager)
        }
    }

    private func install() {
        guard !installing else { return }
        installing = true
        installMessage = nil
        let url = newAddonURL
        Task {
            do {
                try await addonManager.install(manifestURL: url)
                installMessage = "Installé avec succès"
                newAddonURL = ""
            } catch {
                installMessage = "Installation impossible : \(error.localizedDescription)"
            }
            installing = false
        }
    }

    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        refreshGeneration &+= 1
        let generation = refreshGeneration
        Task {
            // Report what ACTUALLY happened. This used to say "Add-ons
            // refreshed just now" unconditionally, including when the account
            // pull had failed or been skipped entirely.
            let outcome = await addonManager.syncWithAccount()
            guard generation == refreshGeneration else { return }
            refreshing = false
            refreshSubtitle = outcome.message
            // Leave a failure on screen longer than a success — it's the one
            // the user needs to read.
            let linger: UInt64 = { if case .failed = outcome { return 10 } else { return 4 } }()
            try? await Task.sleep(nanoseconds: linger * 1_000_000_000)
            // A second refresh may have started during the linger; its message
            // owns the row now.
            guard generation == refreshGeneration else { return }
            refreshSubtitle = Self.refreshIdle
        }
    }
}

/// Full-screen Collections manager, opened from Content & Discovery. Menu/Back
/// closes it back to the settings pane.
private struct CollectionsCoverView: View {
    @EnvironmentObject private var theme: ThemeManager
    let onDone: () -> Void

    var body: some View {
        ZStack {
            ATVBackground()
            CollectionsSettingsDetail()
                .padding(.horizontal, OrivioSpacing.xxl)
                .padding(.vertical, OrivioSpacing.xl)
        }
        .onExitCommand { onDone() }
    }
}

private struct AddonRowView: View {
    @EnvironmentObject private var theme: ThemeManager
    let addon: InstalledAddon
    var canMoveUp: Bool = false
    var canMoveDown: Bool = false
    var onMoveUp: () -> Void = {}
    var onMoveDown: () -> Void = {}
    var onToggle: () -> Void = {}
    let onRemove: () -> Void

    private var isCinemeta: Bool { addon.manifestURL == AddonManager.cinemetaURL }

    var body: some View {
        HStack(spacing: OrivioSpacing.md) {
            // On/off toggle (APK's per-addon switch).
            Button(action: onToggle) { AddonToggle(isOn: addon.enabled) }
                .buttonStyle(PlainCardButtonStyle())
                .accessibilityLabel(addon.manifest.name)
                .accessibilityValue(addon.enabled ? "Activé" : "Désactivé")

            VStack(alignment: .leading, spacing: 3) {
                Text(addon.manifest.name)
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(theme.palette.textPrimary)
                HStack(spacing: OrivioSpacing.sm) {
                    if let version = addon.manifest.version {
                        Text("v\(version)").font(.system(size: 22)).foregroundStyle(theme.palette.textTertiary)
                    }
                    if addon.manifest.providesCatalogs { capability("Catalogues") }
                    if addon.manifest.providesStreams { capability("Sources") }
                    if addon.manifest.providesMeta { capability("Métadonnées") }
                }
            }
            // Dim the info when the addon is off.
            .opacity(addon.enabled ? 1 : 0.45)

            Spacer()

            // Reorder controls (dimmed + non-focusable at the ends).
            // Dimmed at the ends but never `.disabled`: moving an add-on to
            // the top disabled the chevron you were standing on and dropped
            // focus. The actions no-op at the bounds instead.
            RowActionCircle(icon: "chevron.up", action: { if canMoveUp { onMoveUp() } })
                .opacity(canMoveUp ? 1 : 0.3)
                .accessibilityLabel("Monter \(addon.manifest.name)")
            RowActionCircle(icon: "chevron.down", action: { if canMoveDown { onMoveDown() } })
                .opacity(canMoveDown ? 1 : 0.3)
                .accessibilityLabel("Descendre \(addon.manifest.name)")

            // Cinemeta is the bundled meta provider and can't be removed.
            if !isCinemeta {
                Button(action: onRemove) { TrashCircle() }
                    .buttonStyle(PlainCardButtonStyle())
                    .accessibilityLabel("Retirer \(addon.manifest.name)")
            }
        }
        .padding(.horizontal, OrivioSpacing.lg)
        .padding(.vertical, OrivioSpacing.sm)
        .frame(minHeight: 84)
        .background(
            RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                .fill(theme.palette.backgroundCard.opacity(0.5))
        )
    }

    private func capability(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(theme.palette.secondary)
            .padding(.horizontal, 10).padding(.vertical, 3)
            .background(theme.palette.secondary.opacity(0.15), in: Capsule())
    }
}

/// The addon on/off switch, with a focus ring so it reads as selectable.
private struct AddonToggle: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let isOn: Bool

    var body: some View {
        OrivioSwitch(isOn: isOn)
            .padding(6)
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 3)
            )
            .focusLift(OrivioFocus.control, isFocused)
    }
}

/// A round reorder button (up/down chevron) for addon rows.
private struct RowActionCircle: View {
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { RowActionCircleLabel(icon: icon) }
            .buttonStyle(PlainCardButtonStyle())
    }
}

private struct RowActionCircleLabel: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let icon: String

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 22, weight: .bold))
            .foregroundStyle(isFocused ? theme.palette.onSecondary : theme.palette.textPrimary)
            .frame(width: 60, height: 60)
            .background(Circle().fill(isFocused ? theme.palette.secondary : Color.white.opacity(0.12)))
            .overlay(Circle().strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 3))
            .focusLift(OrivioFocus.control, isFocused)
    }
}

/// Readable, clearly-focusable delete control for addon rows: a red trash
/// circle that fills solid red with a ring on focus.
private struct TrashCircle: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        Image(systemName: "trash.fill")
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(isFocused ? .white : OrivioPrimitives.red300)
            .frame(width: 64, height: 64)
            .background(Circle().fill(isFocused ? OrivioPrimitives.red500 : OrivioPrimitives.red500.opacity(0.18)))
            .overlay(Circle().strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 3))
            .focusLift(OrivioFocus.control, isFocused)
    }
}

// MARK: - About detail

struct AboutDetail: View {
    @EnvironmentObject private var theme: ThemeManager
    @State private var info: AboutInfo?
    @State private var showReleaseNotes = false
    // Starts empty and is filled by .task below. The default value used to be
    // `DiagnosticsService.cacheSizeLabel()`, which walks the whole cache
    // directory synchronously on the main thread — and a @State default is
    // evaluated every time the view struct is built, not once, so opening
    // About (and every redraw of it) stuttered.
    @State private var cacheLabel = "…"
    @State private var clearing = false

    var body: some View {
        DetailScaffold(title: SettingsCategory.about.title, subtitle: SettingsCategory.about.subtitle) {
            SettingsGroupCard(title: "") {
                VStack(spacing: OrivioSpacing.sm) {
                    HStack(spacing: OrivioSpacing.sm) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(theme.palette.secondary)
                        Text("nTV")
                            .font(.system(size: 40, weight: .heavy))
                            .foregroundStyle(theme.palette.textPrimary)
                    }
                    Text("Version \(DiagnosticsService.appVersion)")
                        .font(.system(size: 22))
                        .foregroundStyle(theme.palette.textTertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, OrivioSpacing.md)

                Button { showReleaseNotes = true } label: {
                    SettingsValueCard(title: "Nouveautés et tests", subtitle: "Revoir les améliorations et ce qu’il faut vérifier sur la TV", value: "", icon: "checklist")
                }.buttonStyle(PlainCardButtonStyle())
                    .accessibilityIdentifier("ntv.settings.releaseNotes")
                Button { info = .privacy } label: {
                    SettingsValueCard(title: "Confidentialité", subtitle: "Consulter notre politique de confidentialité", value: "", icon: "hand.raised.fill")
                }.buttonStyle(PlainCardButtonStyle())
                Button { info = .licenses } label: {
                    SettingsValueCard(title: "Licences et crédits", subtitle: "Composants libres utilisés dans l’app", value: "", icon: "doc.text.fill")
                }.buttonStyle(PlainCardButtonStyle())
                Button { info = .terms } label: {
                    SettingsValueCard(title: "Conditions d’utilisation", subtitle: "Rôle du lecteur et utilisation des services tiers", value: "", icon: "doc.plaintext")
                }.buttonStyle(PlainCardButtonStyle())
                    .accessibilityIdentifier("ntv.settings.terms")
            }

            SettingsGroupCard(title: "Diagnostic", subtitle: "Informations sur l’appareil et le stockage") {
                SettingsValueCard(title: "Système", subtitle: DiagnosticsService.deviceModel, value: DiagnosticsService.systemVersion, icon: "appletv.fill")
                SettingsValueCard(
                    title: "Rangées sur l’écran d’accueil",
                    subtitle: "Continuer à regarder et Ma liste, avec nTV sur la première ligne de l’Apple TV",
                    value: AppGroupResolver.containerURL == nil ? "Indisponibles" : "Disponibles",
                    icon: "rectangle.stack.fill"
                )
                Button {
                    guard !clearing else { return }
                    clearing = true
                    // Off the main thread for the same reason as the initial
                    // measurement: clearing and re-measuring both enumerate the
                    // cache directory recursively.
                    Task {
                        await Task.detached(priority: .userInitiated) {
                            DiagnosticsService.clearCaches()
                        }.value
                        cacheLabel = await Self.measureCache()
                        clearing = false
                    }
                } label: {
                    SettingsValueCard(
                        title: "Vider le cache",
                        subtitle: "Supprimer les sources, métadonnées et images en cache",
                        value: clearing ? "…" : cacheLabel,
                        icon: "trash.fill"
                    )
                }.buttonStyle(PlainCardButtonStyle())
            }
        }
        .task {
            // Measure the cache once the view is on screen, off the main
            // thread — see cacheLabel above.
            cacheLabel = await Self.measureCache()
        }
        .fullScreenCover(item: $info) { item in
            AboutInfoView(info: item)
                .environmentObject(theme)
        }
        .fullScreenCover(isPresented: $showReleaseNotes) {
            NTVReleaseNotesView(notes: .current) { showReleaseNotes = false }
        }
    }

    private static func measureCache() async -> String {
        await Task.detached(priority: .utility) {
            DiagnosticsService.cacheSizeLabel()
        }.value
    }
}

/// The static info pages reachable from About.
private enum AboutInfo: String, Identifiable {
    case privacy, licenses, terms
    var id: String { rawValue }

    var title: String {
        switch self {
        case .privacy: return "Confidentialité"
        case .licenses: return "Licences et crédits"
        case .terms: return "Conditions d’utilisation"
        }
    }

    var body: String {
        switch self {
        case .privacy:
            return "nTV conserve vos réglages, votre bibliothèque et vos sessions sur cette TV. Les services que vous connectez gèrent leurs propres données. Les liens d’addons et sauvegardes peuvent contenir des accès privés. Aucun suivi publicitaire n’est ajouté par nTV."
        case .licenses:
            return "nTV utilise notamment KSPlayer, FFmpeg et VLC, ainsi que les métadonnées TMDB lorsque ce service est configuré. Ce produit utilise l’API TMDB sans être approuvé ou certifié par TMDB.\n\nLe formatage et la bascule du temps de lecture sont adaptés de NuvioDesktop (contributeurs NuvioMedia), sous GPLv3. Les métadonnées de l’espace Animés proviennent d’AniList.\n\nLes licences et crédits sont disponibles dans le dépôt source ; les notices Nuvio/GPLv3 et les licences FFmpeg sont aussi embarquées dans l’app. Source nTV : https://github.com/NIKOS31/OrivioTVAppleTV"
        case .terms:
            return "nTV est un lecteur multimédia et un agrégateur de services configurés par vous. nTV n’héberge ni ne redistribue les fichiers de films, séries ou directs de vos fournisseurs. Les métadonnées, affiches et sous-titres peuvent provenir de services tiers.\n\nUtilisez uniquement des contenus auxquels vous avez légalement accès. Ajouter un addon, un lien ou un abonnement ne confère aucun droit sur les œuvres. Vous choisissez vos sources et devez respecter les droits d’auteur, les restrictions d’accès et les conditions de chaque fournisseur.\n\nLes fournisseurs gèrent leurs offres, leurs autorisations et leur disponibilité. nTV ne vend aucun abonnement à ces services et n’est pas leur représentant. Gardez vos clés et liens configurés privés.\n\nCes conditions ne suppriment ni vos droits impératifs ni les obligations légales de l’éditeur. Version de ces informations : 11 octobre 2026."
        }
    }
}

private struct AboutInfoView: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let info: AboutInfo

    var body: some View {
        DetailScaffold(title: info.title, subtitle: "") {
            SettingsGroupCard(title: "") {
                Text(info.body)
                    .accessibilityIdentifier(info == .terms ? "ntv.terms.body" : "ntv.about.info.body")
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineSpacing(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(OrivioSpacing.md)
            }
        }
        .onExitCommand { dismiss() }
    }
}

private struct AddonImportView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var addonManager: AddonManager
    let onDone: () -> Void

    @State private var input = ""
    @State private var importing = false
    @State private var message: String?

    var body: some View {
        ZStack {
            ATVBackground()
            DetailScaffold(title: "Importer mes addons", subtitle: "Restaurer une configuration avec ses liens d’installation") {
                SettingsGroupCard(title: "Liens d’installation", subtitle: "Un lien par ligne, ou le texte complet d’un export") {
                    TextField("https://.../manifest.json", text: $input, axis: .vertical)
                        .font(.system(size: 22))
                        .lineLimit(5...10)
                        .padding(OrivioSpacing.lg)
                        .background(theme.palette.field, in: RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous))

                    HStack(spacing: OrivioSpacing.md) {
                        Button {
                            importAddons()
                        } label: {
                            if importing {
                                ProgressView().tint(theme.palette.onSecondary)
                            } else {
                                Text("Importer").font(.system(size: 23, weight: .semibold))
                            }
                        }
                        // Stays enabled while importing (disabling the focused
                        // button drops focus); importAddons() guards re-entry.
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button("Terminer", action: onDone)
                            .font(.system(size: 23, weight: .semibold))
                    }

                    if let message {
                        Text(message)
                            .font(.system(size: 23, weight: .medium))
                            .foregroundStyle(message.hasPrefix("Importés") ? OrivioPrimitives.success : OrivioPrimitives.error)
                    }
                }
            }
        }
        .onExitCommand(perform: onDone)
    }

    private func importAddons() {
        guard !importing else { return }
        importing = true
        message = nil
        Task {
            let result = await addonManager.importManifestURLs(from: input)
            importing = false
            if result.installed == 0 && result.failed == 0 {
                message = "Aucun lien d’installation trouvé."
            } else {
                message = "Importés : \(result.installed). Échecs : \(result.failed)."
                if result.installed > 0 { input = "" }
            }
        }
    }
}

private struct AddonHealthView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var addonManager: AddonManager
    let onDone: () -> Void

    @State private var scanning = false
    @State private var results: [AddonManager.HealthResult] = []

    var body: some View {
        ZStack {
            ATVBackground()
            DetailScaffold(title: "État des addons", subtitle: "Temps de réponse des addons installés") {
                SettingsGroupCard(title: "Vérification", subtitle: summary) {
                    Button { scan() } label: {
                        SettingsActionRow(
                            title: scanning ? "Vérification…" : "Vérifier les addons",
                            subtitle: "Vérifier les liens installés sans modifier votre configuration",
                            value: scanning ? "..." : nil,
                            leadingIcon: "waveform.path.ecg"
                        )
                    }
                    .buttonStyle(PlainCardButtonStyle())
                    .disabled(scanning)
                }

                if !results.isEmpty {
                    SettingsGroupCard(title: "Résultats") {
                        ForEach(results) { result in
                            AddonHealthRow(
                                result: result,
                                onDisable: { disable(result) }
                            )
                        }
                    }
                }
            }
        }
        .task {
            if results.isEmpty { scan() }
        }
        .onExitCommand(perform: onDone)
    }

    private var summary: String {
        guard !results.isEmpty else {
            return scanning ? "Vérification des addons installés…" : "Aucune vérification effectuée"
        }
        let failed = results.filter {
            if case .failed = $0.status { return true }
            return false
        }.count
        let slow = results.filter { $0.status == .slow }.count
        if failed > 0 || slow > 0 {
            return [NTVFrench.count(failed, "indisponible"), NTVFrench.count(slow, "lent"),
                    NTVFrench.count(results.count, "vérifié")].joined(separator: ", ")
        }
        return "Les \(results.count) addons ont répondu normalement"
    }

    private func scan() {
        guard !scanning else { return }
        scanning = true
        Task {
            results = await addonManager.healthCheck().sorted { lhs, rhs in
                rank(lhs.status) < rank(rhs.status)
            }
            scanning = false
        }
    }

    private func rank(_ status: AddonManager.HealthResult.Status) -> Int {
        switch status {
        case .failed: return 0
        case .slow: return 1
        case .ok: return 2
        case .disabled: return 3
        }
    }

    private func disable(_ result: AddonManager.HealthResult) {
        guard let addon = addonManager.addons.first(where: { $0.id == result.id }) else { return }
        addonManager.setEnabled(addon, false)
        scan()
    }
}

private struct AddonHealthRow: View {
    @EnvironmentObject private var theme: ThemeManager
    let result: AddonManager.HealthResult
    let onDisable: () -> Void

    var body: some View {
        HStack(spacing: OrivioSpacing.md) {
            Image(systemName: icon)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 56, height: 56)
                .background(Circle().fill(color.opacity(0.16)))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: OrivioSpacing.sm) {
                    Text(result.name)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(theme.palette.textPrimary)
                    Text(result.status.label)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(color)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(color.opacity(0.16)))
                }
                Text(detail)
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(2)
                Text(result.manifestURL)
                    .font(.system(size: 20).monospaced())
                    .foregroundStyle(theme.palette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if canDisable {
                Button("Désactiver", action: onDisable)
                    .font(.system(size: 23, weight: .semibold))
            }
        }
        .padding(.horizontal, OrivioSpacing.lg)
        .padding(.vertical, OrivioSpacing.sm)
        .background(theme.palette.backgroundCard.opacity(0.5), in: RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous))
    }

    private var detail: String {
        let timing = result.elapsedMS.map { "\($0) ms" } ?? "non vérifié"
        switch result.status {
        case .failed(let reason):
            return "\(result.capabilities) · \(timing) · \(reason)"
        default:
            return "\(result.capabilities) · \(timing)"
        }
    }

    private var canDisable: Bool {
        switch result.status {
        case .failed, .slow: return true
        case .ok, .disabled: return false
        }
    }

    private var icon: String {
        switch result.status {
        case .ok: return "checkmark.circle.fill"
        case .slow: return "speedometer"
        case .disabled: return "pause.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch result.status {
        case .ok: return OrivioPrimitives.success
        case .slow: return theme.palette.secondary
        case .disabled: return theme.palette.textTertiary
        case .failed: return OrivioPrimitives.error
        }
    }
}


/// Full-screen QR export of the installed addon manifest URLs — scan with a
/// phone to carry the setup to a fresh install (one URL per line).
private struct AddonExportView: View {
    @EnvironmentObject private var theme: ThemeManager
    let urls: [String]
    let onDone: () -> Void
    private var publicURLs: [String] { urls.filter(NTVExportPolicy.permitsPublicManifest) }

    var body: some View {
        ZStack {
            ATVBackground()
            VStack(spacing: OrivioSpacing.xl) {
                Text("Exporter mes addons")
                    .font(FusionType.pageTitle(theme.font))
                    .foregroundStyle(theme.palette.textPrimary)
                Text("Ce QR contient uniquement les addons publics intégrés. Les liens configurés privés ne sont pas exportés : récupérez-les auprès de leurs fournisseurs.")
                    .font(FusionType.bodyText(theme.font))
                    .foregroundStyle(theme.palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 900)
                QRCodeView(string: publicURLs.joined(separator: "\n"))
                    .frame(width: 460, height: 460)
                Text("\(publicURLs.count) addon\(publicURLs.count == 1 ? "" : "s") public\(publicURLs.count == 1 ? "" : "s")")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(theme.palette.textTertiary)
                Button("Terminer", action: onDone)
            }
            .padding(OrivioSpacing.huge)
        }
        .onExitCommand(perform: onDone)
    }
}
