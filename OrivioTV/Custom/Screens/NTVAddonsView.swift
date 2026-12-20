import SwiftUI

/// A direct rail destination over the existing per-profile AddonManager.
/// Installation, sync and all advanced tools remain owned by upstream.
struct NTVAddonsView: View {
    @EnvironmentObject private var addons: AddonManager
    let onBackAtRoot: () -> Void
    @FocusState private var focusedAction: String?
    @State private var presentation: Presentation?
    @State private var lastPresentationAction = "phone"
    @State private var pendingRemoval: InstalledAddon?

    private enum Presentation: String, Identifiable {
        case phone, management, export
        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            ATVBackground()
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 26) {
                    Text("Addons")
                        .font(.system(size: 38, weight: .semibold))
                        .accessibilityIdentifier("ntv.addons.heading")
                    Text("Vos addons fournissent les catalogues, les affiches et les sources de lecture.")
                        .font(.system(size: 23))
                        .foregroundStyle(NTVDesign.textSecondary)

                    HStack(spacing: 24) {
                        Button { open(.phone) } label: {
                            Label("Ajouter avec mon téléphone", systemImage: "qrcode")
                        }
                        .buttonStyle(NTVActionButtonStyle(prominent: true))
                        .focused($focusedAction, equals: "phone")
                        .accessibilityIdentifier("ntv.addons.phone")

                        Button { open(.management) } label: {
                            Label("Gestion avancée", systemImage: "slider.horizontal.3")
                        }
                        .buttonStyle(NTVActionButtonStyle())
                        .focused($focusedAction, equals: "management")
                        .accessibilityIdentifier("ntv.addons.manage")

                        // nTV: hands the links to another device (Fire TV) through the phone.
                        if !NTVAddonExport.links(from: addons.addons).isEmpty {
                            Button { open(.export) } label: {
                                Label("Exporter mes addons", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(NTVActionButtonStyle())
                            .focused($focusedAction, equals: "export")
                            .accessibilityIdentifier("ntv.addons.export")
                        }
                    }
                    .focusSection()

                    Text("Installés")
                        .font(.system(size: 28, weight: .semibold))
                        .padding(.top, 10)

                    if addons.addons.isEmpty {
                        Text("Aucun addon installé. Ajoutez le lien de votre addon depuis votre téléphone ou dans Gestion avancée.")
                            .font(.system(size: 23))
                            .foregroundStyle(NTVDesign.textSecondary)
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(Array(addons.addons.enumerated()), id: \.element.id) { index, addon in
                                Button {
                                    addons.setEnabled(addon, !addon.enabled)
                                } label: {
                                    NTVAddonLabel(addon: addon)
                                }
                                .buttonStyle(PlainCardButtonStyle())
                                .focused($focusedAction, equals: "row.\(index)")
                                // Use an index, never a configured URL that may contain a token.
                                .accessibilityIdentifier("ntv.addon.row.\(index)")
                                .accessibilityLabel(addon.manifest.name)
                                .accessibilityValue(addon.enabled ? "Activé" : "Désactivé")
                                .contextMenu {
                                    Button("Monter", systemImage: "arrow.up") { addons.moveUp(addon) }
                                    Button("Descendre", systemImage: "arrow.down") { addons.moveDown(addon) }
                                    // No destructive role: tvOS refuses to open a menu that
                                    // has one, and reordering went with it. The alert confirms.
                                    if addon.manifestURL != AddonManager.cinemetaURL {
                                        Button("Retirer", systemImage: "trash") { pendingRemoval = addon }
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: 1200)
                        Text("Sélectionnez un addon pour l’activer ou le désactiver. Maintenez la sélection pour changer son ordre ou le retirer.")
                            .font(.system(size: 23))
                            .foregroundStyle(NTVDesign.textSecondary)
                            .frame(maxWidth: 1200, alignment: .leading)
                    }
                }
                .foregroundStyle(NTVDesign.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, NTVViewport.horizontalInset)
                .padding(.top, OrivioSpacing.xl)
                .padding(.bottom, 120)
            }
            .scrollClipDisabled()
            .defaultFocus($focusedAction, "phone")
        }
        .onExitCommand(perform: onBackAtRoot)
        .fullScreenCover(item: $presentation, onDismiss: {
            focusedAction = lastPresentationAction
        }) { destination in
            switch destination {
            case .phone:
                AddonPhoneAddView(addonManager: addons, localizedForNTV: true) {
                    presentation = nil
                }
            case .management:
                ZStack {
                    ATVBackground()
                    AddonsManagementView()
                        .padding(.horizontal, NTVViewport.horizontalInset)
                        .padding(.vertical, OrivioSpacing.xl)
                        .accessibilityIdentifier("ntv.addons.manage.screen")
                }
                .onExitCommand { presentation = nil }
            case .export:
                NTVAddonExportView(addons: addons.addons) { presentation = nil }
            }
        }
        .alert("Retirer cet addon ?",
            isPresented: Binding(get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }),
            presenting: pendingRemoval) { addon in
                Button("Retirer", role: .destructive) {
                    addons.remove(addon)
                    pendingRemoval = nil
                    focusedAction = "phone"
                }
                Button("Annuler", role: .cancel) { pendingRemoval = nil }
            } message: { addon in
                Text("\(addon.manifest.name) sera retiré de ce profil et de votre compte synchronisé. Vous pourrez le réinstaller avec son lien.")
            }
    }

    private func open(_ destination: Presentation) {
        lastPresentationAction = destination.rawValue
        presentation = destination
    }
}

private struct NTVAddonLabel: View {
    @Environment(\.isFocused) private var focused
    let addon: InstalledAddon

    private var capabilities: String {
        var parts: [String] = []
        if addon.manifest.providesCatalogs { parts.append("Catalogues") }
        if addon.manifest.providesStreams { parts.append("Sources") }
        if addon.manifest.providesMeta { parts.append("Métadonnées") }
        if addon.manifest.providesSubtitles { parts.append("Sous-titres") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 24) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(NTVDesign.raised)
                if let logo = addon.manifest.logo, !logo.isEmpty {
                    RemoteImage(url: logo, contentMode: .fit, maxDimension: 72)
                        .padding(8)
                } else {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 28))
                        .foregroundStyle(NTVDesign.textSecondary)
                }
            }
            .frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 8) {
                Text(addon.manifest.name)
                    .font(.system(size: 28, weight: .semibold))
                    .lineLimit(1)
                if !capabilities.isEmpty {
                    Text(capabilities)
                        .font(.system(size: 22))
                        .foregroundStyle(focused ? NTVDesign.background.opacity(0.68) : NTVDesign.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 20)
            Label(addon.enabled ? "Activé" : "Désactivé",
                systemImage: addon.enabled ? "checkmark.circle.fill" : "minus.circle")
                .font(.system(size: 23, weight: .medium))
                .foregroundStyle(focused ? NTVDesign.background
                                 : addon.enabled ? NTVDesign.textPrimary : NTVDesign.textSecondary)
        }
        // Build 59: an airy list like the Sources — no grey card, a hairline
        // between rows, and the solid off-white surface with dark text in
        // focus instead of a white frame. No scale on a full-width row.
        .foregroundStyle(focused ? NTVDesign.background : NTVDesign.textPrimary)
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .ntvFocusSurface(RoundedRectangle(cornerRadius: 24, style: .continuous), focused)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                .padding(.horizontal, 24)
                .opacity(focused ? 0 : 1)
                .accessibilityHidden(true)
        }
        .opacity(addon.enabled || focused ? 1 : 0.7)
    }
}
