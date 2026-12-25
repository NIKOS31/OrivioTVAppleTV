import SwiftUI
import UIKit

extension Color {
    /// Parses a "#RRGGBB" profile color, falling back to blue.
    init(profileHex: String) {
        var s = profileHex
        if s.hasPrefix("#") { s.removeFirst() }
        self.init(hex: UInt32(s, radix: 16) ?? 0x1E88E5)
    }
}

// MARK: - Avatar

/// A profile's avatar: catalog image if it has one, otherwise a colored circle
/// with the name's initial.
struct ProfileAvatarView: View {
    @EnvironmentObject private var profiles: ProfileStore
    let profile: UserProfile
    var size: CGFloat = 140

    @State private var image: UIImage?

    private var avatarURLString: String? { profiles.avatarURL(for: profile) }
    private var localAvatar: NTVProfileAvatar? {
        profile.localAvatarID.flatMap(NTVProfileAvatar.init(rawValue:))
    }

    var body: some View {
        ZStack {
            Circle().fill(Color(profileHex: profile.avatarColorHex))
            if let avatar = localAvatar {
                Image(avatar.assetName)
                    .resizable()
                    .scaledToFit()
                    .clipShape(Circle())
                    .accessibilityIdentifier("ntv.profile.artwork.\(avatar.id)")
            } else if let image {
                // Chosen avatar fully REPLACES the initial (drawn over the
                // colored circle, clipped to it).
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .clipShape(Circle())
            } else if avatarURLString == nil {
                // No avatar chosen → colored initial. When an avatar IS chosen
                // but still loading, we deliberately show ONLY the circle (no
                // initial) so the "P" never flashes before the icon.
                initial
            }
        }
        .frame(width: size, height: size)
        .task(id: avatarURLString) { await loadAvatar() }
    }

    /// Cached avatar load (via the shared ImageCache) so a decoded avatar shows
    /// instantly on every re-appearance instead of re-downloading and flashing.
    private func loadAvatar() async {
        guard let urlString = avatarURLString, URL(string: urlString) != nil else {
            image = nil
            return
        }
        let memoryKey = ImageCache.artworkKey(urlString, budget: 256)
        if let cached = ImageCache.shared.image(for: memoryKey) {
            image = cached
            return
        }
        // Through the pipeline, not URLSession.shared + UIImage(data:): the
        // avatar renders at ≤120pt, and the raw path decoded the original
        // full-size (lazily, ON the render path) and then re-encoded it to
        // JPEG on the main actor inside insert(). Downsampled decode happens
        // off-main; the original bytes go to disk as-is.
        let decoded = try? await ImageCache.shared.loadImage(for: urlString, budget: 256, memoryKey: memoryKey)
        guard let decoded, !Task.isCancelled else { return }
        image = decoded
    }

    private var initial: some View {
        Text(profile.initial)
            .font(.system(size: size * 0.42, weight: .heavy))
            .foregroundStyle(.white)
    }
}

// MARK: - "Qui regarde ?" gate

struct ProfileGateView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var profiles: ProfileStore
    let onSelected: () -> Void
    /// Back handler when the gate is opened as a MODAL (rail profile chip,
    /// Settings → Switch Profile). nil on cold launch, where Back is a no-op.
    var onCancel: (() -> Void)? = nil
    /// Cold launch on a PIN-locked launch profile: open its keypad first.
    var unlockFirst: Int? = nil

    @State private var pinProfile: UserProfile?
    @State private var openedUnlockFirst = false
    @State private var showManagement = false
    // Open with focus on the profile you last used, so the trackpad starts on a
    // sensible tile rather than an arbitrary one.
    @FocusState private var focusedProfile: Int?
    var body: some View {
        ZStack {
            ATVBackground()
            // PIN entry is rendered INLINE (not a nested fullScreenCover) so it
            // reliably appears every time a locked profile is entered — the
            // nested cover only presented on the first launch, so later profile
            // switches skipped the PIN.
            if let locked = pinProfile {
                PinEntryView(
                    title: "Saisir le code",
                    subtitle: locked.name,
                    onSubmit: { pin in
                        let outcome = await profiles.verifyPin(id: locked.id, pin: pin)
                        if outcome.unlocked {
                            pinProfile = nil
                            profiles.setActive(locked.id)
                            onSelected()
                            return nil
                        }
                        if outcome.retryAfterSeconds > 0 {
                            return "Trop de tentatives. Réessayez dans \(outcome.retryAfterSeconds) s."
                        }
                        return outcome.message ?? "Code incorrect"
                    },
                    onCancel: { pinProfile = nil }
                )
            } else {
                VStack(spacing: OrivioSpacing.huge) {
                    Text("Qui regarde ?")
                        .font(.system(size: 58, weight: .heavy))
                        .foregroundStyle(theme.palette.textPrimary)

                    HStack(alignment: .top, spacing: OrivioSpacing.xl) {
                        ForEach(profiles.profiles) { profile in
                            Button { select(profile) } label: {
                                GateTile(title: profile.name, locked: profile.pinEnabled,
                                         startup: profiles.startupProfileID == profile.id) {
                                    ProfileAvatarView(profile: profile, size: 180)
                                }
                            }
                            .buttonStyle(PlainCardButtonStyle())
                            .focused($focusedProfile, equals: profile.id)
                            .accessibilityIdentifier("ntv.profiles.gate.\(profile.id)")
                            // Long press: the profile nTV opens on next time.
                            .contextMenu {
                                if profiles.startupProfileID == profile.id {
                                    Button("Ne plus ouvrir nTV sur ce profil", systemImage: "star.slash") {
                                        profiles.setStartupProfile(nil)
                                    }
                                    .accessibilityIdentifier("ntv.profiles.startup.clear")
                                } else {
                                    Button("Ouvrir nTV sur ce profil", systemImage: "star") {
                                        profiles.setStartupProfile(profile.id)
                                    }
                                    .accessibilityIdentifier("ntv.profiles.startup.set")
                                }
                            }
                        }
                        // Hidden ONLY when it would actually defeat a lock: on
                        // the non-cancellable launch gate with a PIN-enabled
                        // profile present. `addProfile` activates the new profile
                        // and dismisses immediately, so there the tile walked
                        // straight past the PIN.
                        //
                        // Everywhere else it stays. With no PIN anywhere there is
                        // nothing to bypass, and this gate is the only place a
                        // profile can be added at launch — hiding it outright
                        // took that away from everyone.
                        if profiles.canAddProfile, !addWouldBypassALock {
                            Button { addProfile() } label: {
                                GateTile(title: "Ajouter") { DashedCircle(systemName: "plus").frame(width: 180, height: 180) }
                            }
                            .buttonStyle(PlainCardButtonStyle())
                        }
                        // Manage Profiles and Orivio Account moved to Settings → Account.
                    }
                    .defaultFocus($focusedProfile, profiles.active.id)
                    Text(profiles.startupProfile.map { "nTV s’ouvre sur « \($0.name) ». Maintiens OK sur un profil pour changer." }
                         ?? "Maintiens OK sur un profil pour ouvrir nTV directement dessus.")
                        .font(.system(size: 24))
                        .foregroundStyle(theme.palette.textSecondary)
                        .accessibilityIdentifier("ntv.profiles.startup.hint")
                    if onCancel != nil {
                        Button("Personnaliser les profils") { showManagement = true }
                            .buttonStyle(NTVActionButtonStyle())
                            .accessibilityIdentifier("ntv.profiles.manage")
                    }
                }
                .padding(OrivioSpacing.huge)
            }
        }
        // On cold launch this is the very first screen — there's nothing to
        // go back to, so Back is a no-op instead of falling through to the
        // system (which would otherwise exit the app). Opened from the rail
        // or Settings, Back closes it and keeps the current profile.
        .onExitCommand { onCancel?() }
        .onAppear {
            guard !openedUnlockFirst, let id = unlockFirst else { return }
            openedUnlockFirst = true
            pinProfile = profiles.profiles.first { $0.id == id && $0.pinEnabled }
        }
        .task { await profiles.loadAvatarCatalog() }
        .fullScreenCover(isPresented: $showManagement) {
            ProfileManageView { showManagement = false }
        }
    }

    private func select(_ profile: UserProfile) {
        if profile.pinEnabled {
            pinProfile = profile
        } else {
            profiles.setActive(profile.id)
            onSelected()
        }
    }

    /// True when this is the launch gate (no cancel) AND some profile is
    /// PIN-locked — the only combination in which adding a profile from here
    /// lets someone walk past a lock.
    private var addWouldBypassALock: Bool {
        onCancel == nil && profiles.profiles.contains { $0.pinEnabled }
    }

    private func addProfile() {
        if let created = profiles.addProfile(name: "") {
            profiles.setActive(created.id)
            onSelected()
        } else {
            // Every free slot has a deletion still syncing — say so instead
            // of a button that visibly does nothing.
            ToastCenter.shared.show("Impossible d’ajouter un profil pour le moment. Réessayez dans quelques instants.",
                                    icon: "person.crop.circle.badge.exclamationmark")
        }
    }
}

/// Avatar + caption tile with a focus ring, used across profile screens.
private struct GateTile<Content: View>: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let title: String
    var locked: Bool = false
    /// The profile nTV opens on at launch.
    var startup: Bool = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: OrivioSpacing.md) {
            ZStack(alignment: .bottomTrailing) {
                content
                    .overlay(
                        Circle().strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 6)
                    )
                if locked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(9)
                        .background(Circle().fill(.black.opacity(0.65)))
                }
            }
            .focusLift(OrivioFocus.avatar, isFocused)

            Text(title)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(isFocused ? theme.palette.textPrimary : theme.palette.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: 200)
            if startup {
                Label("Au démarrage", systemImage: "star.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(theme.palette.textSecondary)
                    .accessibilityIdentifier("ntv.profiles.startup.badge")
            }
        }
    }
}

/// A color choice with a clear focus ring (the swatches had none, so you
/// couldn't tell which was selected while moving). White inner ring = current
/// color; accent outer ring + scale = focused.
private struct ColorSwatchLabel: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let hex: String
    let selected: Bool

    var body: some View {
        Circle().fill(Color(profileHex: hex)).frame(width: 52, height: 52)
            .overlay(Circle().strokeBorder(selected ? .white : .clear, lineWidth: 3))
            .overlay(
                Circle().strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 4)
                    .padding(-6)
            )
            .focusLift(OrivioFocus.avatar, isFocused)
    }
}

/// An avatar choice with a focus ring (same problem as the color swatches).
private struct AvatarPickLabel<Content: View>: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let selected: Bool
    @ViewBuilder let content: Content

    var body: some View {
        content
            .overlay(Circle().strokeBorder(selected ? theme.palette.secondary : .clear, lineWidth: 4))
            .overlay(
                Circle().strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 5)
                    .padding(-6)
            )
            .focusLift(OrivioFocus.avatar, isFocused)
    }
}

private struct DashedCircle: View {
    @EnvironmentObject private var theme: ThemeManager
    let systemName: String
    var body: some View {
        Circle()
            .strokeBorder(.white.opacity(0.35), style: StrokeStyle(lineWidth: 3, dash: [10]))
            .background(Circle().fill(.white.opacity(0.06)))
            .frame(width: 140, height: 140)
            .overlay(
                Image(systemName: systemName)
                    .font(.system(size: 52, weight: .semibold))
                    .foregroundStyle(theme.palette.textSecondary)
            )
    }
}

// MARK: - PIN entry

/// Reusable 4-digit PIN pad. `onSubmit` returns an error string to display, or
/// nil on success.
struct PinEntryView: View {
    @EnvironmentObject private var theme: ThemeManager
    let title: String
    var subtitle: String?
    let onSubmit: (String) async -> String?
    let onCancel: () -> Void

    @State private var digits = ""
    @State private var error: String?
    @State private var busy = false

    private let pinLength = 4

    var body: some View {
        ZStack {
            ATVBackground()
            VStack(spacing: OrivioSpacing.xl) {
                Text(title)
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(theme.palette.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 24))
                        .foregroundStyle(theme.palette.textSecondary)
                }

                HStack(spacing: OrivioSpacing.lg) {
                    ForEach(0..<pinLength, id: \.self) { i in
                        Circle()
                            .fill(i < digits.count ? theme.palette.secondary : .white.opacity(0.2))
                            .frame(width: 28, height: 28)
                    }
                }
                .padding(.vertical, OrivioSpacing.md)

                if let error {
                    Text(error)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(OrivioPrimitives.error)
                }

                VStack(spacing: OrivioSpacing.md) {
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: OrivioSpacing.md) {
                            ForEach(1...3, id: \.self) { col in
                                digitButton("\(row * 3 + col)")
                            }
                        }
                    }
                    HStack(spacing: OrivioSpacing.md) {
                        actionButton("Effacer un chiffre", systemName: "delete.left") { if !digits.isEmpty { digits.removeLast() } }
                        digitButton("0")
                        actionButton("Annuler", systemName: "xmark") { onCancel() }
                    }
                }
                // Not `.disabled(busy)`: disabling the whole keypad mid-press
                // dropped focus, and left the page's onExitCommand with no
                // focused descendant. `append` ignores digits while busy.
            }
            .padding(OrivioSpacing.huge)
        }
        // Back cancels (same as the on-screen xmark) instead of falling
        // through to the system, which would otherwise exit the app.
        .onExitCommand { onCancel() }
    }

    private func digitButton(_ digit: String) -> some View {
        Button { append(digit) } label: {
            Text(digit)
                .font(.system(size: 40, weight: .semibold))
        }
        .buttonStyle(PinKeyStyle())
    }

    private func actionButton(_ label: String, systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName).font(.system(size: 34, weight: .semibold))
        }
        .buttonStyle(PinKeyStyle())
        .accessibilityLabel(label)
    }

    private func append(_ digit: String) {
        guard digits.count < pinLength, !busy else { return }
        error = nil
        digits += digit
        if digits.count == pinLength { submit() }
    }

    private func submit() {
        busy = true
        let entered = digits
        Task {
            let result = await onSubmit(entered)
            if let result {
                error = result
                digits = ""
            }
            busy = false
        }
    }
}

private struct PinKeyStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    func makeBody(configuration: Configuration) -> some View {
        // ONE foregroundStyle. An inner `.foregroundStyle(.white)` used to sit
        // above this and resolve the label first, so the outer conditional never
        // reached the glyph: a focused key drew white-on-0.9-white and the digit
        // vanished — on the keypad guarding a profile's PIN.
        configuration.label
            .foregroundStyle(isFocused ? .black : .white)
            .frame(width: 90, height: 90)
            .background(Circle().fill(isFocused ? Color.white.opacity(0.9) : Color.white.opacity(0.12)))
            .focusLift(OrivioFocus.control, isFocused)
            .cardPressDip(configuration.isPressed)
    }
}

// MARK: - Management

struct ProfileManageView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var addonManager: AddonManager
    let onDone: () -> Void

    @State private var editing: UserProfile?
    // Without an explicit focus binding the tiles' `@Environment(\.isFocused)`
    // ring didn't light up inside this fullScreenCover — the "nothing is
    // highlighted" bug. Driving focus explicitly (like the Who's-watching gate)
    // makes the highlight reliable and lands focus on a tile.
    @FocusState private var focusedTile: Int?

    var body: some View {
        ZStack {
            ATVBackground()
            VStack(alignment: .leading, spacing: OrivioSpacing.xl) {
                // No Done button: Menu/Back already dismisses this screen
                // (`onExitCommand` below), and having it here put a focusable
                // control above the tiles that the viewer had to step past.
                Text("Gérer les profils")
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(theme.palette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(alignment: .top, spacing: OrivioSpacing.xl) {
                    ForEach(profiles.profiles) { profile in
                        Button { editing = profile } label: {
                            GateTile(title: profile.name, locked: profile.pinEnabled) {
                                ProfileAvatarView(profile: profile, size: 120)
                            }
                        }
                        .buttonStyle(PlainCardButtonStyle())
                        .focused($focusedTile, equals: profile.id)
                    }
                    if profiles.canAddProfile {
                        Button {
                            if profiles.addProfile(name: "") == nil {
                                ToastCenter.shared.show("Impossible d’ajouter un profil pour le moment. Réessayez dans quelques instants.",
                                                        icon: "person.crop.circle.badge.exclamationmark")
                            }
                        } label: {
                            GateTile(title: "Ajouter") { DashedCircle(systemName: "plus") }
                        }
                        .buttonStyle(PlainCardButtonStyle())
                        .focused($focusedTile, equals: -1)
                    }
                }
                .focusSection()
                .defaultFocus($focusedTile, profiles.active.id)
                Spacer()
            }
            .padding(OrivioSpacing.huge)
        }
        .onExitCommand { onDone() }
        .task { await profiles.loadAvatarCatalog() }
        .fullScreenCover(item: $editing) { profile in
            ProfileEditView(profile: profile) { editing = nil }
                .environmentObject(theme)
                .environmentObject(profiles)
                .environmentObject(addonManager)
        }
    }
}

struct ProfileEditView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var addonManager: AddonManager
    @EnvironmentObject private var collections: CollectionsStore
    let profile: UserProfile
    let onDone: () -> Void

    @State private var name = ""
    @State private var showSetPin = false
    @State private var showRemovePin = false
    @State private var pinError: String?
    @State private var confirmingDelete = false
    @State private var editingCollection: OrivioCollection?
    private enum EditorFocus: Hashable { case avatar(String), name, done }
    @FocusState private var editorFocus: EditorFocus?
    /// Eight by row: the initial and the fifteen characters fill two rows.
    private static let charactersPerRow = 8
    private let characterColumns = Array(repeating: GridItem(.fixed(184), spacing: 8, alignment: .top), count: Self.charactersPerRow)

    private var current: UserProfile {
        profiles.profiles.first { $0.id == profile.id } ?? profile
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: OrivioSpacing.md), count: 8)

    var body: some View {
        ZStack {
            ATVBackground()
            VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Personnaliser le profil").font(.system(size: 40, weight: .bold))
                            .foregroundStyle(theme.palette.textPrimary)
                            .accessibilityIdentifier("ntv.profile.edit.heading")
                        Spacer()
                        Button("Terminé") { commitName(); onDone() }
                            .buttonStyle(NTVActionButtonStyle())
                            .focused($editorFocus, equals: .done)
                            .accessibilityIdentifier("ntv.profile.done")
                            .onMoveCommand { direction in
                                if direction == .down { editorFocus = .name }
                            }
                    }
                    .padding(.horizontal, OrivioSpacing.huge)
                    .padding(.vertical, OrivioSpacing.lg)
                    .focusSection()

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: OrivioSpacing.xl) {
                    HStack(spacing: OrivioSpacing.lg) {
                        ProfileAvatarView(profile: current, size: 120)
                        TextField("Nom", text: $name)
                            .font(.system(size: 28))
                            // tvOS already draws the field: no second box,
                            // only an outline to find it at rest.
                            .overlay { Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1).allowsHitTesting(false) }
                            .frame(maxWidth: 560)
                            .focused($editorFocus, equals: .name)
                            .accessibilityIdentifier("ntv.profile.name")
                            .onSubmit { commitName() }
                            .onMoveCommand { direction in
                                if direction == .up { editorFocus = .done }
                                else if direction == .down {
                                    editorFocus = .avatar(current.localAvatarID ?? "initial")
                                }
                            }
                    }

                    sectionLabel("Personnage")
                    LazyVGrid(columns: characterColumns, alignment: .leading, spacing: 24) {
                        Button { profiles.setAvatar(id: profile.id, avatarID: nil) } label: {
                            VStack(spacing: 12) {
                                AvatarPickLabel(selected: current.localAvatarID == nil
                                                && current.avatarID == nil && current.avatarURL == nil) {
                                    Circle().fill(Color(profileHex: current.avatarColorHex))
                                        .overlay(Text(current.initial).font(.system(size: 30, weight: .medium)).foregroundStyle(.white))
                                        .frame(width: 128, height: 128)
                                }
                                Text("Initiale").font(.system(size: 20)).frame(height: 48, alignment: .top)
                            }
                        }
                        .buttonStyle(PlainCardButtonStyle())
                        .accessibilityIdentifier("ntv.profile.avatar.initial")
                        .focused($editorFocus, equals: .avatar("initial"))
                        .onMoveCommand { moveFromAvatar($0, id: "initial") }
                        ForEach(NTVProfileAvatar.allCases) { avatar in
                            Button { profiles.setLocalAvatar(id: profile.id, avatar: avatar) } label: {
                                VStack(spacing: 12) {
                                    AvatarPickLabel(selected: current.localAvatarID == avatar.id) {
                                        Image(avatar.assetName).resizable().scaledToFit()
                                            .frame(width: 128, height: 128)
                                            .background(Color(profileHex: current.avatarColorHex), in: Circle())
                                            .clipShape(Circle())
                                    }
                                    Text(avatar.title).font(.system(size: 20))
                                        .multilineTextAlignment(.center)
                                        .lineLimit(2)
                                        .frame(height: 48, alignment: .top)
                                }
                            }
                            .buttonStyle(PlainCardButtonStyle())
                            .accessibilityLabel(avatar.title)
                            .accessibilityValue(current.localAvatarID == avatar.id ? "Sélectionné" : "")
                            .accessibilityIdentifier("ntv.profile.avatar.\(avatar.id)")
                            .focused($editorFocus, equals: .avatar(avatar.id))
                            .onMoveCommand { moveFromAvatar($0, id: avatar.id) }
                        }
                    }
                    .foregroundStyle(theme.palette.textPrimary)
                    // The circles, not their wider cells, start on the page margin.
                    .padding(.leading, -28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()

                    sectionLabel("Couleur")
                    HStack(spacing: OrivioSpacing.md) {
                        ForEach(ProfileStore.avatarColors, id: \.self) { hex in
                            Button { profiles.setColor(id: profile.id, hex: hex) } label: {
                                ColorSwatchLabel(hex: hex, selected: current.avatarColorHex == hex)
                            }
                            .buttonStyle(PlainCardButtonStyle())
                        }
                    }
                    .focusSection()

                    if !profiles.avatarCatalog.isEmpty {
                        sectionLabel("Autres avatars")
                        LazyVGrid(columns: columns, spacing: OrivioSpacing.md) {
                            Button { profiles.setAvatar(id: profile.id, avatarID: nil) } label: {
                                AvatarPickLabel(selected: current.avatarID == nil && current.localAvatarID == nil) {
                                    Circle().fill(Color(profileHex: current.avatarColorHex))
                                        .overlay(Text(current.initial).font(.system(size: 30, weight: .heavy)).foregroundStyle(.white))
                                        .frame(width: 96, height: 96)
                                }
                            }
                            .buttonStyle(PlainCardButtonStyle())
                            ForEach(profiles.avatarCatalog) { item in
                                Button { profiles.setAvatar(id: profile.id, avatarID: item.id) } label: {
                                    AvatarPickLabel(selected: current.avatarID == item.id && current.localAvatarID == nil) {
                                        AsyncImage(url: URL(string: item.imageURL)) { img in
                                            img.resizable().scaledToFill()
                                        } placeholder: {
                                            Circle().fill(.white.opacity(0.1))
                                        }
                                        .frame(width: 96, height: 96)
                                        .clipShape(Circle())
                                    }
                                }
                                .buttonStyle(PlainCardButtonStyle())
                            }
                        }
                        .focusSection()
                    }

                    sectionLabel("Verrouillage par code")
                    if let pinError {
                        Text(pinError).font(.system(size: 23)).foregroundStyle(OrivioPrimitives.error)
                    }
                    if profiles.accountAvailable {
                        HStack(spacing: OrivioSpacing.lg) {
                            if current.pinEnabled {
                                // Removing a lock requires proving you know the
                                // PIN — the backend rejects a clear with no
                                // current PIN, so a nil-PIN remove silently failed.
                                Button(role: .destructive) {
                                    showRemovePin = true
                                } label: { Label("Retirer le code", systemImage: "lock.open") }
                            } else {
                                Button { showSetPin = true } label: { Label("Définir un code", systemImage: "lock") }
                            }
                        }
                    } else {
                        Text(current.pinEnabled
                             ? "Ce profil est verrouillé. Connectez votre compte pour modifier ou retirer le code."
                             : "Connectez votre compte pour définir un code pour ce profil.")
                            .font(.system(size: 23))
                            .foregroundStyle(theme.palette.textSecondary)
                    }

                    autoLinkSection

                    collectionsSection

                    if profile.id != 1 {
                        Button(role: .destructive) {
                            confirmingDelete = true
                        } label: {
                            Label("Supprimer le profil", systemImage: "trash").font(.system(size: 24, weight: .semibold))
                        }
                        .padding(.top, OrivioSpacing.lg)
                    }
                }
                .padding(OrivioSpacing.huge)
            }
            }
        }
        // The preference belongs to the entire editor. A preference limited
        // to the character row lets the earlier Name field take initial focus.
        .defaultFocus($editorFocus, .avatar(current.localAvatarID ?? "initial"))
        .onAppear {
            name = current.name
            editorFocus = .avatar(current.localAvatarID.flatMap(NTVProfileAvatar.init(rawValue:))?.id ?? "initial")
        }
        // Same as pressing Done: commit the pending name edit, then dismiss.
        .onExitCommand { commitName(); onDone() }
        .fullScreenCover(item: $editingCollection) { collection in
            ProfileCollectionFoldersView(collection: collection) { editingCollection = nil }
                .environmentObject(theme)
                .environmentObject(collections)
        }
        .fullScreenCover(isPresented: $showSetPin) {
            PinEntryView(
                title: "Créer un code à 4 chiffres",
                subtitle: profile.name,
                onSubmit: { pin in
                    let outcome = await profiles.setPin(id: profile.id, pin: pin, currentPin: nil)
                    switch outcome {
                    case .success:
                        showSetPin = false
                        return nil
                    case .currentPinRequired:
                        return "Ce profil possède déjà un code."
                    case .failure(let message):
                        return message
                    }
                },
                onCancel: { showSetPin = false }
            )
            .environmentObject(theme)
            .environmentObject(profiles)
        }
        .fullScreenCover(isPresented: $showRemovePin) {
            PinEntryView(
                title: "Saisir le code actuel",
                subtitle: "Déverrouiller \(profile.name)",
                onSubmit: { pin in
                    let ok = await profiles.clearPin(id: profile.id, currentPin: pin)
                    if ok { showRemovePin = false; return nil }
                    return "Code incorrect ou suppression impossible."
                },
                onCancel: { showRemovePin = false }
            )
            .environmentObject(theme)
            .environmentObject(profiles)
        }
        // Deleting also pushes to the Orivio account (ProfileStore.delete →
        // onLocalChange → profile sync).
        .confirmationDialog(
            "Supprimer « \(current.name) » ?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Supprimer le profil", role: .destructive) {
                profiles.delete(id: profile.id)
                onDone()
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Le profil et ses réglages seront supprimés sur cet appareil et sur votre compte. Cette action est définitive.")
        }
    }

    // MARK: Auto Link Selector

    /// Write-through binding to one field of this profile's auto-link prefs.
    private func autoBind<T>(_ keyPath: WritableKeyPath<AutoLinkPreferences, T>) -> Binding<T> {
        Binding(
            get: { current.autoLinkPrefs[keyPath: keyPath] },
            set: { newValue in
                var prefs = current.autoLinkPrefs
                prefs[keyPath: keyPath] = newValue
                profiles.setAutoLink(id: profile.id, prefs)
            }
        )
    }

    /// Installed stream addons, as dropdown options (with a leading "Toutes les qualités"/"Aucun").
    private func addonOptions(includeNone: Bool) -> [OrivioDropdownOption] {
        var names: [String] = []
        for addon in addonManager.streamAddons {
            let name = addon.manifest.name
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        let head = OrivioDropdownOption("", includeNone ? "Aucun" : "Tous les addons")
        return [head] + names.map { OrivioDropdownOption($0) }
    }

    /// Per-profile collection visibility, as a drill-down: pick a collection,
    /// then switch its individual FOLDERS on or off (keep Streaming Services
    /// but drop HBO Max). Folders also have an account-wide default in
    /// Settings → Collections; this only trims further for THIS profile.
    ///
    /// Only meaningful for the ACTIVE profile: the hidden sets are stored per
    /// profile and the store is scoped to whoever is signed in, so editing
    /// another profile's list from here would write to the wrong one.
    @ViewBuilder
    private var collectionsSection: some View {
        if !collections.library.isEmpty {
            VStack(alignment: .leading, spacing: OrivioSpacing.md) {
                Text("Collections")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(theme.palette.textPrimary)

                if profile.id == profiles.activeProfileID {
                    Text("Choisissez les contenus visibles sur ce profil. Ouvrez une collection pour choisir ses dossiers.")
                        .font(.system(size: 23))
                        .foregroundStyle(theme.palette.textSecondary)

                    ForEach(collections.library) { collection in
                        let globallyOff = !collections.isGloballyVisible(collection.id)
                        Button {
                            guard !globallyOff else { return }
                            editingCollection = collection
                        } label: {
                            ProfileCollectionRow(
                                title: collection.title,
                                detail: folderSummary(collection),
                                shown: collections.isVisible(collection.id),
                                showsChevron: !globallyOff
                            )
                        }
                        .buttonStyle(PlainCardButtonStyle())
                        .disabled(globallyOff)
                        .opacity(globallyOff ? 0.45 : 1)
                    }
                } else {
                    Text("Activez le profil « \(current.name) » pour choisir ses collections parmi celles de votre bibliothèque.")
                        .font(.system(size: 23))
                        .foregroundStyle(theme.palette.textSecondary)
                }
            }
            .padding(.top, OrivioSpacing.lg)
        }
    }

    /// "3 of 19 folders" — so the row says what's on without opening it.
    private func folderSummary(_ collection: OrivioCollection) -> String {
        guard collections.isGloballyVisible(collection.id) else {
            return "Masqué pour tous · Réglages → Collections"
        }
        guard collections.isVisible(collection.id) else { return "Masqué sur ce profil" }
        let total = collection.folders.count
        let on = collection.folders.filter { collections.isFolderVisible($0.id) }.count
        return on == total ? (total > 1 ? "Les \(total) dossiers" : NTVFrench.count(total, "dossier"))
            : "\(NTVFrench.count(on, "dossier")) sur \(total)"
    }

    private var autoLinkSection: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.md) {
            sectionLabel("Sélection automatique des sources")
            Text("Le bouton Regarder lance la source correspondant le mieux à vos préférences. Maintenez-le pour choisir une source manuellement.")
                .font(.system(size: 23))
                .foregroundStyle(theme.palette.textSecondary)
                .frame(maxWidth: 820, alignment: .leading)

            Toggle("Sélection automatique des sources", isOn: Binding(
                get: { current.autoLinkPrefs.enabled },
                set: { on in
                    var prefs = current.autoLinkPrefs
                    // Turning the selector ON starts with DV allowed — the old
                    // avoid-by-default survives in profiles saved back then,
                    // and re-enabling is the natural moment to shed it. While
                    // the selector stays on, the toggle below is authoritative.
                    if on, !prefs.enabled { prefs.avoidDolbyVision = false }
                    prefs.enabled = on
                    profiles.setAutoLink(id: profile.id, prefs)
                }
            ))
                .font(.system(size: 24, weight: .medium))
                .tint(theme.palette.secondary)
                .frame(maxWidth: 560)

            if current.autoLinkPrefs.enabled {
                OrivioDropdown(
                    title: "Addon préféré",
                    selection: current.autoLinkPrefs.preferredAddon,
                    options: addonOptions(includeNone: false),
                    onSelect: { autoBind(\.preferredAddon).wrappedValue = $0 }
                )
                OrivioDropdown(
                    title: "Addon de secours",
                    subtitle: "Utilisé si l’addon préféré ne propose aucune source correspondante",
                    selection: current.autoLinkPrefs.secondaryAddon,
                    options: addonOptions(includeNone: true),
                    onSelect: { autoBind(\.secondaryAddon).wrappedValue = $0 }
                )
                OrivioDropdown(
                    title: "Qualité minimale",
                    selection: current.autoLinkPrefs.minResolution,
                    options: [
                        .init("", "Toutes les qualités"),
                        .init("2160p", "4K (2160p)"),
                        .init("1080p", "1080p"),
                        .init("720p", "720p"),
                        .init("480p", "480p")
                    ],
                    onSelect: { autoBind(\.minResolution).wrappedValue = $0 }
                )
                OrivioDropdown(
                    title: "Taille maximale",
                    selection: String(Int(AutoLinkPreferences.sanitizedMaxSizeGB(current.autoLinkPrefs.maxSizeGB))),
                    options: [
                        .init("0", "Sans limite"),
                        .init("5", "5 Go"),
                        .init("10", "10 Go"),
                        .init("20", "20 Go"),
                        .init("40", "40 Go"),
                        .init("60", "60 Go")
                    ],
                    onSelect: { autoBind(\.maxSizeGB).wrappedValue = Double(Int($0) ?? 0) }
                )
                Toggle("Sources immédiates pour la lecture auto", isOn: autoBind(\.cachedOnly))
                    .font(.system(size: 24, weight: .medium))
                    .tint(theme.palette.secondary)
                    .frame(maxWidth: 560)

                Text("Ce choix concerne le lancement automatique. Les affiches se filtrent avec « Masquer les titres sans source ».")
                    .font(.system(size: 23))
                    .foregroundStyle(theme.palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560, alignment: .leading)

                Toggle("Éviter le Dolby Vision", isOn: autoBind(\.avoidDolbyVision))
                    .font(.system(size: 24, weight: .medium))
                    .tint(theme.palette.secondary)
                    .frame(maxWidth: 560)
            }
        }
        .padding(.top, OrivioSpacing.lg)
    }

    private func moveFromAvatar(_ direction: MoveCommandDirection, id: String) {
        // Horizontal moves and second-row Up retain native grid navigation.
        // From the top row, Up reaches Name, then Up reaches the pinned Done.
        let topRow = ["initial"] + NTVProfileAvatar.allCases.prefix(Self.charactersPerRow - 1).map(\.id)
        if direction == .up, topRow.contains(id) { editorFocus = .name }
    }

    @ViewBuilder
    private func sectionLabel(_ text: String) -> some View {
        if theme.palette.id == NTVDesign.palette.id {
            // nTV (build 59 audit): readable section titles from the sofa,
            // like Settings, instead of small grey capitals.
            Text(text)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(theme.palette.textPrimary)
        } else {
            Text(text.uppercased())
                .font(.system(size: 23, weight: .bold))
                .foregroundStyle(theme.palette.textTertiary)
                .kerning(2)
        }
    }

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { profiles.rename(id: profile.id, to: trimmed) }
    }
}


/// A row in the profile editor's collection list. Rendered with an explicit
/// FOCUS state — the previous version used a bare checkmark and, on tvOS,
/// focus only moved a system highlight the row didn't respond to, so you
/// couldn't tell what was selected while moving over it.
private struct ProfileCollectionRow: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let title: String
    let detail: String
    let shown: Bool
    var showsChevron = false

    var body: some View {
        HStack(spacing: OrivioSpacing.md) {
            Image(systemName: shown ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 30))
                .foregroundStyle(shown ? theme.palette.focusRing : theme.palette.textTertiary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(isFocused ? theme.palette.textPrimary : theme.palette.textSecondary)
                Text(detail)
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textTertiary)
            }
            Spacer()
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(theme.palette.textTertiary)
            }
        }
        .padding(.horizontal, OrivioSpacing.lg)
        .padding(.vertical, OrivioSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                .fill(isFocused ? theme.palette.surface : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: OrivioRadius.md, style: .continuous)
                .strokeBorder(isFocused ? theme.palette.focusRing : .clear, lineWidth: 3)
        )
        .contentShape(Rectangle())
    }
}

/// Folder picker for ONE collection on the active profile. Mirrors the
/// collection's own folder layout so it reads like the row it controls.
struct ProfileCollectionFoldersView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var collections: CollectionsStore
    let collection: OrivioCollection
    let onDone: () -> Void

    /// Live copy — `collection` is a snapshot taken when the cover opened.
    private var live: OrivioCollection {
        collections.library.first { $0.id == collection.id } ?? collection
    }

    var body: some View {
        ZStack {
            ATVBackground()
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: OrivioSpacing.lg) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(live.title)
                                .font(.system(size: 40, weight: .bold))
                                .foregroundStyle(theme.palette.textPrimary)
                            Text("Choisissez les dossiers visibles sur ce profil")
                                .font(.system(size: 22))
                                .foregroundStyle(theme.palette.textSecondary)
                        }
                        Spacer()
                        Button("Terminé", action: onDone)
                    }

                    Button {
                        collections.setVisible(!collections.isVisible(live.id), id: live.id)
                    } label: {
                        ProfileCollectionRow(
                            title: "Afficher cette collection",
                            detail: collections.isVisible(live.id)
                                ? "Visible sur ce profil" : "Masqué sur ce profil",
                            shown: collections.isVisible(live.id))
                    }
                    .buttonStyle(PlainCardButtonStyle())

                    if collections.isVisible(live.id) {
                        Text("Dossiers")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(theme.palette.textPrimary)
                            .padding(.top, OrivioSpacing.md)

                        ForEach(live.folders) { folder in
                            let globallyOff = !collections.isFolderGloballyVisible(folder.id)
                            Button {
                                guard !globallyOff else { return }
                                collections.setFolderVisible(
                                    !collections.isFolderVisible(folder.id), id: folder.id)
                            } label: {
                                ProfileCollectionRow(
                                    title: folder.title,
                                    detail: globallyOff
                                        ? "Masqué pour tous · Réglages → Collections"
                                        : (collections.isFolderVisible(folder.id) ? "Visible" : "Masqué"),
                                    shown: collections.isFolderVisible(folder.id))
                            }
                            .buttonStyle(PlainCardButtonStyle())
                            .disabled(globallyOff)
                            .opacity(globallyOff ? 0.45 : 1)
                        }
                    }
                }
                .padding(OrivioSpacing.huge)
            }
            .scrollClipDisabled()
        }
        .onExitCommand(perform: onDone)
    }
}
