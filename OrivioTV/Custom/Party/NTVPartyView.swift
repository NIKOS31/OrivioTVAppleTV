import SwiftUI

extension NTVActiveParty {
    /// One line per person: who, and what their screen is doing.
    func status(of member: NTVPartyMember) -> String {
        let role = member.id == hostMemberID ? "Hôte, " : ""
        guard member.id == memberID || presence[member.id] != nil else { return role + "hors ligne" }
        let state: String
        switch presence[member.id]?.status ?? .browsing {
        case .browsing: state = "pas encore dans le lecteur"
        case .loading: state = "chargement de sa version"
        case .buffering: state = "mise en mémoire"
        case .ready: state = "prêt"
        case .behind: state = "en pause de son côté"
        }
        let line = role + state
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    func label(of member: NTVPartyMember) -> String { member.id == memberID ? "\(member.displayName) (vous)" : member.displayName }
}

/// The party panel of the player bar.
struct NTVPartyPicker: View {
    @ObservedObject var viewModel: PlayerViewModel
    @ObservedObject private var center = NTVPartyCenter.shared
    var anchoredToTransport: Bool
    let onClose: () -> Void

    var body: some View {
        InfusePickerScreen(viewModel: viewModel,
                           spec: InfusePickerSpec(title: title, content: .items(items)),
                           anchoredToTransport: anchoredToTransport, onClose: onClose)
    }

    private var title: String { center.party.map { "Watch party \($0.formattedCode)" } ?? "Watch party" }

    private var items: [InfusePickerItem] {
        guard let party = center.party else {
            guard center.isSignedIn else {
                return [InfusePickerItem(id: "party.signin", title: "Compte nTV nécessaire",
                                         subtitle: "Connectez-vous dans Réglages, Compte", selected: false) {}]
            }
            return [InfusePickerItem(id: "party.create", title: "Créer une watch party",
                                     subtitle: "Un code à partager. Chacun regarde dans sa qualité.", selected: false) { create() }]
        }
        var items = party.members.map { member in
            InfusePickerItem(id: member.id, title: party.label(of: member), subtitle: party.status(of: member), selected: false) {}
        }
        let here = viewModel.partyMedia
        if party.isHost, !party.media.isSameTitle(id: here.metaID, title: here.title, season: here.season, episode: here.episode) {
            items.append(InfusePickerItem(id: "party.switch", title: "Regarder ce titre ensemble",
                                          subtitle: "À la place de \(party.media.displayTitle)", selected: false) {
                center.publish(media: here)
            })
        }
        items.append(InfusePickerItem(id: "party.leave", title: "Quitter la watch party", selected: false) { center.leave() })
        if party.isHost, party.members.count > 1 {
            items.append(InfusePickerItem(id: "party.end", title: "Terminer pour tout le monde", selected: false) { center.end() })
        }
        return items
    }

    private func create() {
        Task { @MainActor in
            if let problem = await center.create(viewModel.partyMedia) {
                viewModel.partyToast(problem)
            } else if !viewModel.isExiting {
                // Back on screen with the code to give.
                viewModel.overlay = .party
            }
        }
    }
}

/// Réglages › Compte › Watch party: join with a code, see who is there, and go
/// to the title to pick one's own version of it.
struct NTVPartyView: View {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var center = NTVPartyCenter.shared
    let onOpen: (NTVPartyMedia) -> Void
    let onClose: () -> Void

    private enum Field: Hashable { case code, join, open, leave, close }
    @FocusState private var focused: Field?
    @State private var code = ""
    @State private var problem: String?

    var body: some View {
        ZStack {
            ATVBackground()
            Group {
                if let party = center.party { inside(party) }
                else if center.isSignedIn { entry }
                else { signIn }
            }
            .padding(.horizontal, 160)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .onExitCommand(perform: onClose)
    }

    private func heading(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.sm) {
            Text(title).font(.system(size: 56, weight: .semibold)).foregroundStyle(theme.palette.textPrimary)
            Text(text).font(.system(size: 28)).foregroundStyle(theme.palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 900, alignment: .leading)
        }
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.xxl) {
            heading("Watch party", "Connectez-vous d’abord à votre compte nTV, dans Réglages, Compte, Comptes.")
            AccountPrimaryButton(title: "Retour", systemImage: "chevron.left", action: onClose)
                .focused($focused, equals: .close)
        }
        .onAppear { focused = .close }
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.xxl) {
            heading("Rejoindre une watch party",
                    "Saisissez le code affiché par la personne qui l’a créée. Pour en créer une, lancez un film et ouvrez Watch party dans la barre du lecteur.")
            TextField("Code à 6 caractères", text: $code)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.system(size: 32, weight: .semibold))
                .frame(width: 560)
                .focused($focused, equals: .code)
                .onSubmit(join)
                .accessibilityIdentifier("ntv.party.code-field")
            AccountPrimaryButton(title: center.busy ? "Connexion…" : "Rejoindre", systemImage: "person.2.fill", action: join)
                .disabled(center.busy)
                .focused($focused, equals: .join)
                .accessibilityIdentifier("ntv.party.join")
            if let problem {
                Text(problem).font(.system(size: 26, weight: .medium)).foregroundStyle(OrivioPrimitives.error)
            }
        }
        .onAppear { focused = .code }
    }

    private func inside(_ party: NTVActiveParty) -> some View {
        HStack(alignment: .center, spacing: 72) {
            RemoteImage(url: party.media.poster, maxPixels: 700)
                .frame(width: 340, height: 510)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OrivioSpacing.xl) {
                VStack(alignment: .leading, spacing: OrivioSpacing.sm) {
                    Text(party.media.displayTitle).font(.system(size: 52, weight: .semibold)).lineLimit(2)
                        .foregroundStyle(theme.palette.textPrimary)
                    HStack(spacing: OrivioSpacing.md) {
                        Text("Code à partager").foregroundStyle(theme.palette.textSecondary)
                        Text(party.formattedCode).fontWeight(.semibold).monospacedDigit()
                            .foregroundStyle(theme.palette.textPrimary)
                            .accessibilityIdentifier("ntv.party.code")
                    }
                    .font(.system(size: 34))
                }
                VStack(alignment: .leading, spacing: OrivioSpacing.md) {
                    ForEach(party.members) { member in
                        HStack(spacing: OrivioSpacing.lg) {
                            Text(party.label(of: member)).font(.system(size: 28, weight: .medium))
                                .foregroundStyle(theme.palette.textPrimary)
                                .frame(width: 340, alignment: .leading).lineLimit(1)
                            Text(party.status(of: member)).font(.system(size: 26))
                                .foregroundStyle(theme.palette.textSecondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                HStack(spacing: OrivioSpacing.lg) {
                    AccountPrimaryButton(title: "Choisir ma version", systemImage: "play.fill") { onOpen(party.media) }
                        .focused($focused, equals: .open)
                        .accessibilityIdentifier("ntv.party.open")
                    AccountPrimaryButton(title: "Quitter", systemImage: "xmark", filled: false) { center.leave() }
                        .focused($focused, equals: .leave)
                }
                .focusSection()
            }
        }
        .onAppear { focused = .open }
    }

    private func join() {
        guard !center.busy else { return }
        Task { @MainActor in problem = await center.join(code: code) }
    }
}
