import SwiftUI

struct AccountView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var account: OrivioAccountManager
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var addonManager: AddonManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var progress: ProgressStore
    @EnvironmentObject private var watched: WatchedStore
    @EnvironmentObject private var stremio: StremioAccountStore
    @EnvironmentObject private var trakt: TraktStore
    @EnvironmentObject private var debrid: DebridStore
    @EnvironmentObject private var plugins: PluginStore

    private enum AccountFocus: Hashable {
        case orivioSignIn
        case orivioEmailSignIn
        case stremioSignIn
        case stremioEmailSignIn
        case cancelOrivioSignIn
        case mergeSync
        case pullUpdates
        case pushDevice
        case stremioSync
        case stremioDisconnect
        case clearHistory
        case clearLog
        case exportBackup
        case importBackup
        case providerCheck
        case signOut
        case navOrivio
        case navStremio
        case navSync
        case navBackups
    }

    private enum AccountSection: CaseIterable {
        case orivio
        case stremio
        case sync
        case backups

        var title: String {
            switch self {
            case .orivio: return "Orivio"
            case .stremio: return "Stremio"
            case .sync: return "Synchronisation"
            case .backups: return "Sauvegardes"
            }
        }

        var icon: String {
            switch self {
            case .orivio: return "person.crop.circle"
            case .stremio: return "link.circle"
            case .sync: return "arrow.triangle.2.circlepath"
            case .backups: return "archivebox"
            }
        }

        var focus: AccountFocus {
            switch self {
            case .orivio: return .navOrivio
            case .stremio: return .navStremio
            case .sync: return .navSync
            case .backups: return .navBackups
            }
        }
    }

    @FocusState private var focusedControl: AccountFocus?
    // Email/password sign-in, the alternative to each service's QR flow. The
    // credentials live only for the length of the sheet — nothing is persisted
    // here; each manager keeps its own token once the exchange succeeds.
    @State private var showOrivioEmailSignIn = false
    @State private var orivioEmailField = ""
    @State private var orivioPasswordField = ""
    @State private var orivioEmailBusy = false
    @State private var showStremioEmailSignIn = false
    @State private var stremioEmailField = ""
    @State private var stremioPasswordField = ""
    @State private var stremioEmailBusy = false
    @State private var stremioEmailError: String?
    @State private var confirmClearHistory = false
    @State private var selectedSection: AccountSection = .orivio

    var body: some View {
        // Transparent background so the Settings workspace card shows through
        // (this pane is rendered inside that card).
        content
            .padding(.horizontal, OrivioSpacing.huge)
            .padding(.vertical, OrivioSpacing.xxl)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onDisappear { stremioPollTask?.cancel() }
            .onChange(of: focusedControl, correctSkippedFocus)
            .fullScreenCover(isPresented: $showStremioConnect) {
                ZStack {
                    ATVBackground()
                    if let code = stremioLinkCode {
                        StremioConnectPage(code: code, status: stremioConnectStatus).id(code.code)
                    }
                }
                .environmentObject(theme)
                .onExitCommand { cancelStremioConnect() }
            }
            .fullScreenCover(isPresented: $showOrivioEmailSignIn) {
                EmailSignInView(
                    service: "Orivio",
                    email: $orivioEmailField,
                    password: $orivioPasswordField,
                    status: account.errorMessage,
                    isError: account.errorMessage != nil,
                    busy: orivioEmailBusy,
                    onSubmit: submitOrivioEmailSignIn,
                    onCancel: cancelOrivioEmailSignIn
                )
                .environmentObject(theme)
            }
            .fullScreenCover(isPresented: $showStremioEmailSignIn) {
                EmailSignInView(
                    service: "Stremio",
                    email: $stremioEmailField,
                    password: $stremioPasswordField,
                    status: stremioEmailError,
                    isError: stremioEmailError != nil,
                    busy: stremioEmailBusy,
                    onSubmit: submitStremioEmailSignIn,
                    onCancel: cancelStremioEmailSignIn
                )
                .environmentObject(theme)
            }
            .fullScreenCover(isPresented: $showBackupExport) {
                AccountBackupExportView(text: backupText, onDone: { showBackupExport = false })
                    .environmentObject(theme)
            }
            .fullScreenCover(isPresented: $showBackupImport) {
                AccountBackupImportView(
                    text: $backupImportText,
                    status: backupImportStatus,
                    importing: importingBackup,
                    onImport: importBackup,
                    onDone: { showBackupImport = false }
                )
                .environmentObject(theme)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch account.authState {
        case .loading:
            OrivioLoadingView(label: "Chargement du compte")
        case .signedIn(_, let email):
            accountShell(orivioEmail: email)
        case .signedOut:
            if let qr = account.qrLogin {
                qrLoginView(qr)
            } else {
                accountShell(orivioEmail: nil)
            }
        }
    }

    // MARK: - Account shell

    private func accountShell(orivioEmail: String?) -> some View {
        HStack(alignment: .top, spacing: OrivioSpacing.huge) {
            accountNavigationRail(orivioEmail: orivioEmail)
                .frame(width: 400)

            accountDetailPane(orivioEmail: orivioEmail)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            syncLog = OrivioSyncDiagnostics.entries()
            focusedControl = selectedSection.focus
        }
        .alert("Se déconnecter ?", isPresented: $confirmSignOut) {
            Button("Se déconnecter", role: .destructive) { account.signOut() }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Votre progression, votre bibliothèque et vos addons restent sur cet appareil. Leur synchronisation reprendra à votre prochaine connexion.")
        }
    }

    private func accountNavigationRail(orivioEmail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Compte")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(theme.palette.textPrimary)
                .padding(.horizontal, OrivioSpacing.lg)
                .padding(.bottom, OrivioSpacing.xl)

            ForEach(AccountSection.allCases, id: \.self) { section in
                Button {
                    selectedSection = section
                    focusedControl = section.focus
                } label: {
                    AccountNavRow(title: section.title,
                                  subtitle: railSubtitle(section, orivioEmail: orivioEmail),
                                  systemImage: section.icon,
                                  selected: selectedSection == section)
                }
                .buttonStyle(PlainCardButtonStyle())
                .focused($focusedControl, equals: section.focus)
                .accessibilityIdentifier("ntv.account.section.\(section)")
            }
            Spacer(minLength: 0)
        }
        .focusSection()
    }

    private func accountDetailPane(orivioEmail: String?) -> some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.xl) {
            SettingsDetailHeader(title: selectedSection.title, subtitle: detailSubtitle(orivioEmail: orivioEmail))
                .fixedSize(horizontal: false, vertical: true)

            switch selectedSection {
            case .orivio: orivioActions(signedIn: orivioEmail != nil)
            case .stremio: stremioActions
            case .sync:
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: OrivioSpacing.xl) {
                        syncActions
                        syncStatusPanel
                    }
                    .padding(.bottom, OrivioSpacing.xxl)
                }
            case .backups: backupActions
            }
        }
        .frame(maxWidth: 1120, maxHeight: .infinity, alignment: .topLeading)
        .focusSection()
    }

    private func railSubtitle(_ section: AccountSection, orivioEmail: String?) -> String {
        switch section {
        case .orivio: return orivioEmail ?? "Non connecté"
        case .stremio: return stremio.isSignedIn ? (stremio.email ?? "Connecté") : "Non connecté"
        case .sync: return sync?.isSyncing == true ? "En cours" : "État et actions"
        case .backups: return "Exporter et importer"
        }
    }

    private func detailSubtitle(orivioEmail: String?) -> String {
        switch selectedSection {
        case .orivio:
            return orivioEmail.map { "Connecté avec \($0). La synchronisation est automatique quand l’app est ouverte, en dehors de la lecture." }
                ?? "Connectez votre compte pour synchroniser vos addons, profils, réglages, bibliothèque et progression."
        case .stremio:
            return stremio.isSignedIn
                ? "Connecté avec \(stremio.email ?? "votre compte Stremio"). \(localCounts)"
                : "Retrouvez ici vos addons, votre bibliothèque et votre progression Stremio."
        case .sync:
            return "Synchronisez vos comptes et consultez leur état."
        case .backups:
            return "Sauvegardez ou restaurez vos addons, plugins, bibliothèque et progression."
        }
    }

    private var localCounts: String {
        func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n < 2 ? one : many)" }
        return "Sur cette TV : " + [
            count(addonManager.addons.count, "addon", "addons"),
            count(library.items.count, "titre enregistré", "titres enregistrés"),
            count(progress.continueWatching.count, "à reprendre", "à reprendre"),
            count(watched.items.count, "vu", "vus")
        ].joined(separator: ", ") + "."
    }

    private func actionRow(_ title: String, subtitle: String? = nil, icon: String,
                           focus: AccountFocus, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingsActionRow(title: title, subtitle: subtitle, leadingIcon: icon)
        }
        .buttonStyle(PlainCardButtonStyle())
        .focused($focusedControl, equals: focus)
        .accessibilityIdentifier("ntv.account.action.\(focus)")
    }

    @ViewBuilder
    private func orivioActions(signedIn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if signedIn {
                actionRow("Se déconnecter", icon: "rectangle.portrait.and.arrow.right", focus: .signOut) {
                    confirmSignOut = true
                }
            } else {
                actionRow("Connexion par code QR", subtitle: "À scanner avec votre téléphone", icon: "qrcode", focus: .orivioSignIn) {
                    account.startQRLogin()
                }
                actionRow("Connexion par e-mail", icon: "envelope", focus: .orivioEmailSignIn) {
                    beginOrivioEmailSignIn()
                }
                if let error = account.errorMessage {
                    statusLabel(error, isError: true)
                }
            }
        }
    }

    private var syncActions: some View {
        VStack(alignment: .leading, spacing: 4) {
            actionRow(syncing ? "Synchronisation…" : "Synchroniser", icon: "arrow.triangle.2.circlepath", focus: .mergeSync) {
                runSyncAction(label: "Synchronisation") { sync in
                    await sync.syncNow()
                }
            }
            actionRow("Récupérer les changements", icon: "arrow.down.circle", focus: .pullUpdates) {
                runSyncAction(label: "Récupération des changements") { sync in
                    await sync.pullAccountUpdates()
                }
            }
            actionRow("Envoyer les données de cette TV", icon: "arrow.up.circle", focus: .pushDevice) {
                runSyncAction(label: "Envoi des données de cette TV") { sync in
                    await sync.pushThisDevice()
                }
            }
            actionRow(checkingProviders ? "Vérification des fournisseurs…" : "Vérifier les fournisseurs",
                      subtitle: providerStatus, icon: "waveform.path.ecg", focus: .providerCheck) {
                Task { await runProviderCheck() }
            }
            actionRow("Effacer l’historique", icon: "trash", focus: .clearHistory) {
                confirmClearHistory = true
            }
            .alert("Effacer l’historique ?", isPresented: $confirmClearHistory) {
                Button("Effacer sur tous les appareils", role: .destructive) {
                    runSyncAction(label: "Effacement de l’historique") { sync in
                        await sync.clearWatchHistoryEverywhere()
                    }
                }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Supprime l’historique et la progression sur cet appareil et votre compte, puis empêche Trakt de réimporter les anciennes lectures. Cette action est définitive.")
            }
            if let syncStatus {
                statusLabel(syncStatus, isError: syncStatus.hasPrefix("Échec"))
            }
        }
    }

    private var backupActions: some View {
        VStack(alignment: .leading, spacing: 4) {
            actionRow("Exporter une sauvegarde", icon: "square.and.arrow.up", focus: .exportBackup) {
                backupText = OrivioLocalBackupService.exportBackup(
                    addonManager: addonManager,
                    plugins: plugins,
                    library: library,
                    progress: progress,
                    watched: watched
                ) ?? ""
                showBackupExport = true
            }
            actionRow("Importer une sauvegarde", icon: "square.and.arrow.down", focus: .importBackup) {
                backupImportText = ""
                backupImportStatus = nil
                showBackupImport = true
            }
            statusLabel("Cette sauvegarde reste locale. Elle peut contenir des liens privés d’addons ou de listes de chaînes : ne la partagez pas. Les mots de passe et sessions de connexion ne sont pas exportés.", isError: false)
        }
    }

    private var stremioActions: some View {
        VStack(alignment: .leading, spacing: 4) {
            if stremio.isSignedIn {
                actionRow(stremio.isSyncing ? "Synchronisation…" : "Synchroniser Stremio",
                          icon: "arrow.triangle.2.circlepath", focus: .stremioSync) {
                    syncStremioNow()
                }
                actionRow("Se déconnecter", icon: "rectangle.portrait.and.arrow.right", focus: .stremioDisconnect) {
                    confirmStremioSignOut = true
                }
                .alert("Se déconnecter de Stremio ?", isPresented: $confirmStremioSignOut) {
                    Button("Se déconnecter", role: .destructive) {
                        stremio.signOut()
                        focusedControl = .stremioSignIn
                    }
                    Button("Annuler", role: .cancel) {}
                }
            } else {
                actionRow("Connexion par code QR", subtitle: "À scanner avec votre téléphone", icon: "qrcode", focus: .stremioSignIn) {
                    startStremioLogin()
                }
                actionRow("Connexion par e-mail", icon: "envelope", focus: .stremioEmailSignIn) {
                    beginStremioEmailSignIn()
                }
            }
            if let status = stremioStatus ?? (stremio.isSignedIn ? stremio.lastSyncStatus : nil) {
                statusLabel(frenchSyncStatus(status), isError: stremioStatus != nil || !StremioSync.pullSucceeded(status))
            }
        }
    }

    /// Display only: the sync keeps its own wording, which tests read.
    private func frenchSyncStatus(_ text: String) -> String {
        [("Pulled ", "Reçu : "), (" add-ons", " addons"), (" library", " en bibliothèque"),
         (" in-progress", " en cours"), (" watched", " vus"), (" · ", ", ")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    private func statusLabel(_ text: String, isError: Bool) -> some View {
        Text(text)
            .font(.system(size: 22))
            .foregroundStyle(isError ? OrivioPrimitives.error : theme.palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 900, alignment: .leading)
            .padding(.horizontal, OrivioSpacing.lg)
            .padding(.top, OrivioSpacing.md)
    }

    private func qrLoginView(_ qr: QRLoginState) -> some View {
        HStack(spacing: OrivioSpacing.huge) {
            QRCodeView(string: qr.webURL, side: 360)

            VStack(alignment: .leading, spacing: OrivioSpacing.lg) {
                Text("Scanner pour se connecter")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(theme.palette.textPrimary)

                stepRow(1, "Scannez le code QR avec votre téléphone")
                stepRow(2, "Connectez-vous sur la page qui s’ouvre")
                stepRow(3, "Cette TV se connectera automatiquement")

                Text(qr.webURL)
                    .font(.system(size: 22).monospaced())
                    .foregroundStyle(theme.palette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 520, alignment: .leading)

                HStack(spacing: OrivioSpacing.md) {
                    ProgressView().tint(theme.palette.secondary)
                    Text(qr.statusText)
                        .font(.system(size: 23, weight: .medium))
                        .foregroundStyle(theme.palette.textSecondary)
                }
                .padding(.top, OrivioSpacing.sm)

                if let error = account.errorMessage {
                    errorLabel(error)
                }

                AccountPrimaryButton(title: "Annuler", systemImage: "xmark", filled: false) {
                    account.cancelQRLogin()
                }
                .focused($focusedControl, equals: .cancelOrivioSignIn)
                .padding(.top, OrivioSpacing.sm)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
        .onAppear { focusedControl = .cancelOrivioSignIn }
    }

    private func stepRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .center, spacing: OrivioSpacing.md) {
            Text("\(number)")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(theme.palette.onSecondary)
                .frame(width: 40, height: 40)
                .background(Circle().fill(theme.palette.secondary))
            Text(text)
                .font(.system(size: 24))
                .foregroundStyle(theme.palette.textPrimary)
        }
    }

    @State private var confirmSignOut = false
    @State private var confirmStremioSignOut = false
    @State private var syncing = false
    @State private var syncStatus: String?
    @State private var syncLog: [OrivioSyncLogEntry] = []
    @State private var providerStatus: String?
    @State private var checkingProviders = false
    @State private var showBackupExport = false
    @State private var showBackupImport = false
    @State private var backupText = ""
    @State private var backupImportText = ""
    @State private var backupImportStatus: String?
    @State private var importingBackup = false
    @State private var showStremioConnect = false
    @State private var stremioLinkCode: StremioLinkCode?
    @State private var stremioPollTask: Task<Void, Never>?
    @State private var stremioConnectStatus = "Préparation de la connexion…"
    @State private var stremioStatus: String?
    private var sync: OrivioSyncManager? { OrivioSyncManager.shared }

    private var syncStatusPanel: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.lg) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: OrivioSpacing.xxl), count: 2),
                      spacing: OrivioSpacing.md) {
                AccountSyncStatusRow(title: "Profil", value: activeProfileName)
                AccountSyncStatusRow(title: "Addons", value: "\(addonManager.addons.count)")
                AccountSyncStatusRow(title: "Bibliothèque", value: "\(library.items.count)")
                AccountSyncStatusRow(title: "À reprendre", value: "\(progress.continueWatching.count)")
                AccountSyncStatusRow(title: "Vus", value: "\(watched.items.count)")
                AccountSyncStatusRow(title: "Plugins", value: "\(plugins.enabledScrapers.count)")
                AccountSyncStatusRow(title: "Stremio", value: stremio.isSignedIn ? (stremio.email ?? "Connecté") : "Non connecté")
                AccountSyncStatusRow(title: "Trakt", value: trakt.isSignedIn ? (trakt.username ?? "Connecté") : "Non connecté")
                AccountSyncStatusRow(title: "Débridage", value: debridProvidersLabel)
                AccountSyncStatusRow(title: "En attente", value: pendingQueueLabel)
            }
            .padding(.horizontal, OrivioSpacing.lg)

            if let error = sync?.lastSyncError {
                statusLabel("Dernière erreur : \(error)", isError: true)
            }

            if !syncLog.isEmpty {
                Text("Événements récents")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(theme.palette.textPrimary)
                    .padding(.horizontal, OrivioSpacing.lg)
                ForEach(syncLog.prefix(6)) { entry in
                    AccountSyncLogRow(entry: entry)
                }
                actionRow("Effacer les événements", icon: "trash", focus: .clearLog) {
                    OrivioSyncDiagnostics.clear()
                    syncLog = []
                    focusedControl = .clearHistory
                }
            }
        }
    }

    private var activeProfileName: String {
        profiles.profiles.first { $0.id == profiles.activeProfileID }?.name ?? "Profil \(profiles.activeProfileID)"
    }

    private var debridProvidersLabel: String {
        let providers = debrid.configuredProviders.map(\.displayName)
        return providers.isEmpty ? "Aucun configuré" : providers.joined(separator: ", ")
    }

    private var pendingQueueLabel: String {
        guard let counts = sync?.pendingSyncCounts else { return "Indisponible" }
        guard counts.total > 0 else { return "Vide" }
        return [NTVFrench.count(counts.progressDeletes, "progression"),
                NTVFrench.count(counts.libraryDeletes, "titre enregistré", "titres enregistrés"),
                NTVFrench.count(counts.watchedDeletes, "titre vu", "titres vus")].joined(separator: ", ")
    }

    private func correctSkippedFocus(_ oldFocus: AccountFocus?, _ newFocus: AccountFocus?) {
        guard let newFocus else { return }
        // Right enters a section by its first action, not by the row that
        // happens to face the rail (it was "send this TV's data").
        if let oldFocus, railSection(for: oldFocus) != nil, railSection(for: newFocus) == nil {
            focusedControl = firstAction
            return
        }
        if let section = railSection(for: newFocus), selectedSection != section {
            // Left from the pane lands on the nearest row: return to the open
            // section instead of switching to another one.
            if let oldFocus, railSection(for: oldFocus) == nil {
                focusedControl = selectedSection.focus
            } else {
                selectedSection = section
            }
        }
    }

    private var firstAction: AccountFocus {
        switch selectedSection {
        case .orivio: return account.authState.isSignedIn ? .signOut : .orivioSignIn
        case .stremio: return stremio.isSignedIn ? .stremioSync : .stremioSignIn
        case .sync: return .mergeSync
        case .backups: return .exportBackup
        }
    }

    private func railSection(for focus: AccountFocus?) -> AccountSection? {
        switch focus {
        case .navOrivio: return .orivio
        case .navStremio: return .stremio
        case .navSync: return .sync
        case .navBackups: return .backups
        default: return nil
        }
    }

    private func startStremioLogin() {
        let generation = stremio.beginAuthentication()
        stremioStatus = nil
        stremioConnectStatus = "Préparation de la connexion…"
        showStremioConnect = true
        Task { await loadStremioCode(generation: generation) }
    }

    private func loadStremioCode(generation: Int) async {
        do {
            let code = try await StremioAccountService.createLink()
            guard !Task.isCancelled, showStremioConnect, generation == stremio.sessionGeneration else { return }
            stremioLinkCode = code
            stremioConnectStatus = "En attente de votre autorisation…"
            beginStremioPolling(code, generation: generation)
        } catch {
            guard generation == stremio.sessionGeneration, showStremioConnect else { return }
            stremioStatus = "Impossible de démarrer la connexion à Stremio."
            showStremioConnect = false
        }
    }

    private func beginStremioPolling(_ code: StremioLinkCode, generation: Int) {
        stremioPollTask?.cancel()
        stremioPollTask = Task {
            let deadline = Date().addingTimeInterval(300)
            while !Task.isCancelled && Date() < deadline {
                let result = await StremioAccountService.readLink(code: code.code)
                guard !Task.isCancelled, showStremioConnect, generation == stremio.sessionGeneration else { return }
                switch result {
                case .pending:
                    stremioConnectStatus = "En attente de votre autorisation…"
                case .authorized(let authKey):
                    stremioConnectStatus = "Connexion autorisée. Synchronisation du compte…"
                    let user = await StremioAccountService.getUser(authKey: authKey)
                    guard !Task.isCancelled, showStremioConnect,
                          stremio.signIn(authKey: authKey, user: user, expectedGeneration: generation) else { return }
                    stremioLinkCode = nil
                    showStremioConnect = false
                    syncStremioNow()
                    focusedControl = .stremioSync
                    return
                case .failed(let message):
                    stremioStatus = message
                    stremioConnectStatus = message
                    stremioLinkCode = nil
                    showStremioConnect = false
                    focusedControl = .stremioSignIn
                    return
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            if !Task.isCancelled && showStremioConnect && generation == stremio.sessionGeneration {
                await loadStremioCode(generation: generation)
            }
        }
    }

    // MARK: - Email sign-in

    private func beginOrivioEmailSignIn() {
        orivioPasswordField = ""
        orivioEmailBusy = false
        account.errorMessage = nil
        showOrivioEmailSignIn = true
    }

    private func cancelOrivioEmailSignIn() {
        guard !orivioEmailBusy else { return }
        showOrivioEmailSignIn = false
        orivioPasswordField = ""
        account.errorMessage = nil
        focusedControl = .orivioEmailSignIn
    }

    private func submitOrivioEmailSignIn() {
        guard !orivioEmailBusy else { return }
        orivioEmailBusy = true
        Task {
            await account.signIn(email: orivioEmailField, password: orivioPasswordField)
            orivioEmailBusy = false
            // The manager reports failures through `errorMessage`; on success
            // it flips authState, which swaps this whole pane for the signed-in
            // shell. Only close the sheet when it actually worked, so a wrong
            // password leaves the form up with the reason on it.
            if account.authState.isSignedIn {
                showOrivioEmailSignIn = false
                orivioPasswordField = ""
            }
        }
    }

    private func beginStremioEmailSignIn() {
        stremio.cancelAuthentication()
        stremioPollTask?.cancel()
        stremioPasswordField = ""
        stremioEmailError = nil
        stremioEmailBusy = false
        showStremioEmailSignIn = true
    }

    private func cancelStremioEmailSignIn() {
        stremio.cancelAuthentication()
        stremioEmailBusy = false
        showStremioEmailSignIn = false
        stremioPasswordField = ""
        stremioEmailError = nil
        focusedControl = .stremioEmailSignIn
    }

    private func submitStremioEmailSignIn() {
        guard !stremioEmailBusy else { return }
        let generation = stremio.beginAuthentication()
        stremioEmailBusy = true
        stremioEmailError = nil
        Task {
            do {
                let result = try await StremioAccountService.login(email: stremioEmailField,
                                                                   password: stremioPasswordField)
                guard !Task.isCancelled, showStremioEmailSignIn,
                      stremio.signIn(authKey: result.authKey, user: result.user, expectedGeneration: generation) else { return }
                stremioPasswordField = ""
                stremioEmailBusy = false
                showStremioEmailSignIn = false
                // Same landing as the QR flow: pull the account straight away
                // so the panel shows real numbers instead of an empty shell.
                syncStremioNow()
                focusedControl = .stremioSync
            } catch {
                guard generation == stremio.sessionGeneration, showStremioEmailSignIn else { return }
                stremioEmailBusy = false
                stremioEmailError = (error as? LocalizedError)?.errorDescription
                    ?? "Connexion à Stremio impossible."
            }
        }
    }

    private func cancelStremioConnect() {
        stremio.cancelAuthentication()
        stremioPollTask?.cancel()
        stremioLinkCode = nil
        showStremioConnect = false
        focusedControl = .stremioSignIn
    }

    private func syncStremioNow() {
        if let manager = StremioSyncManager.shared {
            manager.syncNow(reason: "Synchronisation manuelle de Stremio")
            focusedControl = .stremioSync
            return
        }

        guard let key = stremio.authKey else { return }
        let generation = stremio.sessionGeneration
        stremio.setSyncing(true)
        stremio.setStatus("Synchronisation…")
        Task {
            let result = await StremioSync.pull(
                authKey: key,
                addonManager: addonManager,
                library: library,
                progress: progress,
                watched: watched,
                isCurrent: { stremio.sessionGeneration == generation && stremio.authKey == key }
            )
            guard !Task.isCancelled, generation == stremio.sessionGeneration, stremio.authKey == key else { return }
            stremio.setStatus(result)
            stremio.setSyncing(false)
            focusedControl = .stremioSync
        }
    }

    private func runProviderCheck() async {
        guard !checkingProviders else { return }
        focusedControl = .providerCheck
        checkingProviders = true
        defer {
            checkingProviders = false
            focusedControl = .providerCheck
        }

        let addonResults = await addonManager.healthCheck()
        let addonFailures = addonResults.filter {
            if case .failed = $0.status { return true }
            return false
        }.count
        let addonSlow = addonResults.filter { $0.status == .slow }.count

        let pluginFailures = await pluginManifestFailures()
        let traktStatus = trakt.isSignedIn ? "Trakt connecté" : "Trakt désactivé"
        let debridStatus = debrid.configuredProviders.isEmpty
            ? "aucun débridage"
            : "\(debrid.configuredProviders.count) débridage"

        providerStatus = "\(addonFailures) addon en échec, \(addonSlow) lent · \(pluginFailures) dépôt de plugins en échec · \(traktStatus) · \(debridStatus)"
        OrivioSyncDiagnostics.record(.info, area: "Fournisseurs", providerStatus ?? "Vérification des fournisseurs terminée.")
        syncLog = OrivioSyncDiagnostics.entries()
    }

    private func runSyncAction(label: String, action: @escaping (OrivioSyncManager) async -> Void) {
        guard !syncing, let sync else { return }
        syncing = true
        syncStatus = nil
        Task {
            await action(sync)
            syncing = false
            syncStatus = sync.lastSyncError.map { "Échec : \(label). \($0)" }
                ?? "\(label) : terminé"
            syncLog = OrivioSyncDiagnostics.entries()
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            syncStatus = nil
        }
    }

    private func pluginManifestFailures() async -> Int {
        var failures = 0
        for repo in plugins.repositories where repo.enabled {
            guard let url = URL(string: repo.url) else {
                failures += 1
                continue
            }
            do {
                let (_, response) = try await URLSession.shared.data(from: url)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if !(200..<300).contains(code) { failures += 1 }
            } catch {
                failures += 1
            }
        }
        return failures
    }

    private func importBackup() {
        guard !importingBackup else { return }
        importingBackup = true
        backupImportStatus = "Importation…"
        Task {
            let result = await OrivioLocalBackupService.importBackup(
                backupImportText,
                addonManager: addonManager,
                plugins: plugins,
                library: library,
                progress: progress,
                watched: watched
            )
            backupImportStatus = result
            importingBackup = false
        }
    }

    private func errorLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 21, weight: .medium))
            .foregroundStyle(OrivioPrimitives.error)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 640)
    }
}

private struct AccountNavRow: View {
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let title: String
    let subtitle: String
    let systemImage: String
    let selected: Bool

    var body: some View {
        let ink = SettingsInk(theme: theme, focused: isFocused)
        HStack(spacing: OrivioSpacing.lg) {
            Image(systemName: systemImage)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(ink.primary)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(ink.primary)
                Text(subtitle)
                    .font(.system(size: 21))
                    .foregroundStyle(ink.secondary)
                    .truncationMode(.middle)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, OrivioSpacing.lg)
        .frame(minHeight: 92)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(theme.palette.textPrimary.opacity(selected && !isFocused ? 0.08 : 0))
        }
        .background(SettingsRowBackground(isFocused: isFocused))
        .animation(perf.motion(FusionFocus.liftAnimation), value: isFocused)
    }
}

private struct AccountSyncStatusRow: View {
    @EnvironmentObject private var theme: ThemeManager
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: OrivioSpacing.lg) {
            Text(title)
                .foregroundStyle(theme.palette.textSecondary)
            Spacer(minLength: 0)
            Text(value)
                .foregroundStyle(theme.palette.textPrimary)
                .truncationMode(.middle)
        }
        .font(.system(size: 23, weight: .medium))
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

private struct AccountSyncLogRow: View {
    @EnvironmentObject private var theme: ThemeManager
    let entry: OrivioSyncLogEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: OrivioSpacing.lg) {
            Text(entry.date.formatted(.dateTime.locale(Locale(identifier: "fr_FR")).hour().minute().second()))
                .monospacedDigit()
                .foregroundStyle(theme.palette.textSecondary)
            Text(entry.message)
                .foregroundStyle(entry.level == .failure ? OrivioPrimitives.error : theme.palette.textPrimary)
                .lineLimit(2)
        }
        .font(.system(size: 22))
        .padding(.horizontal, OrivioSpacing.lg)
    }
}

private struct AccountBackupExportView: View {
    @EnvironmentObject private var theme: ThemeManager
    let text: String
    let onDone: () -> Void

    var body: some View {
        ZStack {
            ATVBackground()
            VStack(alignment: .leading, spacing: OrivioSpacing.lg) {
                Text("Sauvegarde locale")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(theme.palette.textPrimary)
                Text("\(text.count) caractères · peut contenir des liens privés, à conserver pour vous")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(theme.palette.textSecondary)

                ScrollView {
                    Text(text.isEmpty ? "Sauvegarde indisponible." : text)
                        .font(.system(size: 20).monospaced())
                        .foregroundStyle(theme.palette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(OrivioSpacing.lg)
                }
                .frame(maxHeight: 560)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(theme.palette.backgroundElevated)
                )

                Button("Terminé", action: onDone)
                    .buttonStyle(NTVActionButtonStyle(prominent: true))
            }
            .padding(OrivioSpacing.huge)
        }
        .onExitCommand(perform: onDone)
    }
}

private struct AccountBackupImportView: View {
    @EnvironmentObject private var theme: ThemeManager
    @Binding var text: String
    let status: String?
    let importing: Bool
    let onImport: () -> Void
    let onDone: () -> Void

    var body: some View {
        ZStack {
            ATVBackground()
            VStack(alignment: .leading, spacing: OrivioSpacing.lg) {
                Text("Importer une sauvegarde")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(theme.palette.textPrimary)

                TextField("Collez votre sauvegarde JSON", text: $text, axis: .vertical)
                    .font(.system(size: 20, weight: .medium).monospaced())
                    .foregroundStyle(theme.palette.textPrimary)
                    .padding(OrivioSpacing.md)
                    .frame(height: 520)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(theme.palette.backgroundElevated)
                    )

                if let status {
                    Text(status)
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(status.hasPrefix("Import") ? theme.palette.textSecondary : OrivioPrimitives.error)
                }

                HStack(spacing: OrivioSpacing.md) {
                    Button(importing ? "Importation…" : "Importer", action: onImport)
                        // Stays enabled while importing (disabling the focused
                        // button drops focus); importBackup() guards re-entry.
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .opacity(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
                    Button("Terminé", action: onDone)
                }
                .buttonStyle(NTVActionButtonStyle(prominent: true))
            }
            .padding(OrivioSpacing.huge)
        }
        .onExitCommand(perform: onDone)
    }
}

/// Internal, not private: `EmailSignInView` is a separate file and uses the
/// same pill so the sign-in page matches the panels it is opened from.
struct AccountPrimaryButton: View {
    let title: String
    let systemImage: String
    var filled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
        }
        .buttonStyle(NTVActionButtonStyle(prominent: filled))
    }
}
