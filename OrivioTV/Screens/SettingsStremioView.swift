import SwiftUI

/// Full-screen QR page for Stremio Link. Menu/Back cancels (handled by presenter).
struct StremioConnectPage: View {
    @EnvironmentObject private var theme: ThemeManager
    let code: StremioLinkCode
    let status: String

    var body: some View {
        VStack(spacing: OrivioSpacing.xl) {
            VStack(spacing: OrivioSpacing.sm) {
                Text("Connecter Stremio")
                    .font(.system(size: 48, weight: .heavy))
                    .foregroundStyle(theme.palette.textPrimary)
                Text("Scannez le code avec votre téléphone, ou ouvrez \(code.link) et connectez-vous à votre compte Stremio.")
                    .font(.system(size: 24))
                    .foregroundStyle(theme.palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 900)
            }

            // The QR encodes the Stremio Link URL; opening it authorizes this code.
            QRCodeView(string: code.link, side: 360)

            Text(code.code)
                .font(.system(size: 64, weight: .heavy, design: .monospaced))
                .tracking(10)
                .foregroundStyle(theme.palette.secondary)

            HStack(spacing: OrivioSpacing.sm) {
                ProgressView().tint(theme.palette.secondary)
                Text(status)
                    .font(.system(size: 22))
                    .foregroundStyle(theme.palette.textTertiary)
            }

            Text("Retour pour annuler")
                .font(.system(size: 23))
                .foregroundStyle(theme.palette.textTertiary)
            // Nothing else here is focusable; without this Menu never reaches
            // the presenter's onExitCommand.
            FocusAnchor()
        }
        .padding(OrivioSpacing.huge)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
