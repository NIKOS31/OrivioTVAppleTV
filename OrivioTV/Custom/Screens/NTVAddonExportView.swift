import SwiftUI

/// Splits the installed add-on links into QR-sized pages of plain text, for another
/// device that pastes them in one go (nTV on Fire TV: « Coller plusieurs addons »).
/// Nothing leaves the screen: no network, no log, no pasteboard.
enum NTVAddonExport {
    /// Bytes of links per code: dense enough for few codes, sparse enough to scan from the sofa.
    static let pageLimit = 800
    /// A single link above this cannot fit one code at a readable density.
    static let linkLimit = 2200

    struct Page: Equatable {
        let text: String
        let count: Int
    }

    /// The default Cinemeta add-on is left out: every nTV install already has it.
    static func links(from addons: [InstalledAddon]) -> [String] {
        var seen = Set<String>()
        return addons.map(\.manifestURL)
            .filter { $0 != AddonManager.cinemetaURL && $0.utf8.count <= linkLimit && seen.insert($0).inserted }
    }

    /// Names of the add-ons whose link cannot fit one code, so the screen says which to add by hand.
    static func tooLong(in addons: [InstalledAddon]) -> [String] {
        addons.filter { $0.manifestURL.utf8.count > linkLimit }.map(\.manifest.name)
    }

    /// One header line, so a phone reads the code as text instead of opening a link, then one link per line.
    static func pages(_ links: [String], limit: Int = pageLimit) -> [Page] {
        var groups: [[String]] = []
        var current: [String] = []
        var size = 0
        for link in links {
            let bytes = link.utf8.count + 1
            if !current.isEmpty && size + bytes > limit {
                groups.append(current)
                current = []
                size = 0
            }
            current.append(link)
            size += bytes
        }
        if !current.isEmpty { groups.append(current) }
        return groups.enumerated().map { index, group in
            // ASCII only: some scanners misread UTF-8 without an ECI marker.
            let header = "nTV addons \(index + 1)/\(groups.count) - Coller plusieurs addons"
            return Page(text: ([header] + group).joined(separator: "\n"), count: group.count)
        }
    }
}

/// « Exporter mes addons »: a warning first (the links can hold service keys), then the codes.
struct NTVAddonExportView: View {
    let addons: [InstalledAddon]
    let onClose: () -> Void
    @State private var revealed = false
    @State private var index = 0
    @FocusState private var focus: String?

    private var links: [String] { NTVAddonExport.links(from: addons) }
    private var pages: [NTVAddonExport.Page] { NTVAddonExport.pages(links) }

    var body: some View {
        ZStack {
            ATVBackground()
            VStack(alignment: .leading, spacing: 28) {
                Text("Exporter mes addons")
                    .font(.system(size: 38, weight: .semibold))
                    .accessibilityIdentifier("ntv.addons.export.heading")
                if links.isEmpty {
                    Text("Aucun addon à exporter : seul l’addon par défaut est installé.")
                        .font(.system(size: 26))
                        .foregroundStyle(NTVDesign.textSecondary)
                } else if !revealed {
                    warning
                } else {
                    codes
                }
            }
            .foregroundStyle(NTVDesign.textPrimary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, NTVViewport.horizontalInset)
            .padding(.top, OrivioSpacing.xl)
        }
        .onExitCommand(perform: onClose)
    }

    private var warning: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("\(links.count) addon\(links.count > 1 ? "s" : "") à transférer vers un autre appareil, par l’appareil photo de votre téléphone.")
                .font(.system(size: 27))
            Text("Ces liens peuvent contenir vos clés de service. Affichez les codes seulement quand personne d’autre ne regarde l’écran, et effacez le texte de votre téléphone une fois collé.")
                .font(.system(size: 25))
                .foregroundStyle(NTVDesign.textSecondary)
                .frame(maxWidth: 1200, alignment: .leading)
            let tooLong = NTVAddonExport.tooLong(in: addons)
            if !tooLong.isEmpty {
                Text("Lien trop long pour un code, à ajouter à la main : \(tooLong.joined(separator: ", ")).")
                    .font(.system(size: 25))
                    .foregroundStyle(NTVDesign.textSecondary)
                    .frame(maxWidth: 1200, alignment: .leading)
            }
            HStack(spacing: 24) {
                Button("Afficher les codes") { index = 0; revealed = true }
                    .buttonStyle(NTVActionButtonStyle(prominent: true))
                    .focused($focus, equals: "reveal")
                    .accessibilityIdentifier("ntv.addons.export.reveal")
                Button("Annuler", action: onClose)
                    .buttonStyle(NTVActionButtonStyle())
                    .accessibilityIdentifier("ntv.addons.export.cancel")
            }
            .focusSection()
        }
        .defaultFocus($focus, "reveal")
    }

    private var codes: some View {
        let all = pages
        let current = min(index, max(all.count - 1, 0))
        return HStack(alignment: .top, spacing: 60) {
            QRCodeView(string: all[current].text, side: 560)
                .accessibilityLabel("Code \(current + 1) sur \(all.count)")
                .accessibilityIdentifier("ntv.addons.export.code")
            VStack(alignment: .leading, spacing: 22) {
                Text(all.count > 1 ? "Code \(current + 1) sur \(all.count)" : "Un seul code")
                    .font(.system(size: 30, weight: .semibold))
                Text("\(all[current].count) addon\(all[current].count > 1 ? "s" : "") dans ce code.")
                    .font(.system(size: 25))
                    .foregroundStyle(NTVDesign.textSecondary)
                Text("1. Scannez le code avec l’appareil photo de votre téléphone et copiez le texte.\n2. Sur l’autre appareil, ouvrez Addons, puis « Gérer depuis le téléphone ».\n3. Collez le texte dans « Coller plusieurs addons ».")
                    .font(.system(size: 25))
                    .frame(maxWidth: 760, alignment: .leading)
                HStack(spacing: 24) {
                    if all.count > 1 {
                        Button("Précédent") { index = max(current - 1, 0) }
                            .buttonStyle(NTVActionButtonStyle())
                            .disabled(current == 0)
                            .accessibilityIdentifier("ntv.addons.export.previous")
                        Button("Suivant") { index = min(current + 1, all.count - 1) }
                            .buttonStyle(NTVActionButtonStyle(prominent: true))
                            .focused($focus, equals: "next")
                            .disabled(current == all.count - 1)
                            .accessibilityIdentifier("ntv.addons.export.next")
                    }
                    Button("Terminé", action: onClose)
                        .buttonStyle(NTVActionButtonStyle(prominent: all.count == 1))
                        .focused($focus, equals: all.count == 1 ? "next" : "done")
                        .accessibilityIdentifier("ntv.addons.export.done")
                }
                .focusSection()
                .padding(.top, 10)
            }
        }
        .defaultFocus($focus, "next")
    }
}
