import SwiftUI

/// What the subtitle settings look like before a film is started: the same
/// caption view the player draws, with a sample line.
enum NTVSubtitlePreview {
    static let sample = "Je ne pensais pas te revoir ici, pas ce soir."
}

/// The sample caption where captions really sit: full screen, bottom
/// centre, at the configured height. Shown over the option lists of the
/// caption settings, for the option that has focus.
struct NTVSubtitlePreviewStrip: View {
    let settings: PlayerSettings

    var body: some View {
        SubtitleCaption(NTVSubtitlePreview.sample, settings: settings)
            .frame(maxWidth: 1200)
            .padding(.bottom, SubtitleCaption.bottomInset(offset: settings.subtitleVerticalOffset))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .background(alignment: .bottom) {
                // A film's dark lower third, so a white caption without a
                // plate reads as it would over a picture.
                LinearGradient(colors: [.black.opacity(0), .black.opacity(0.75)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 300)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Aperçu des sous-titres")
            .accessibilityIdentifier("ntv.subtitle.preview")
    }
}

/// The sample caption on a dark scene, at its real size, at the top of the
/// caption settings: toggles such as Gras or Contour change it in place.
struct NTVSubtitlePreviewPanel: View {
    @EnvironmentObject private var theme: ThemeManager
    let settings: PlayerSettings

    var body: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.sm) {
            Text("Aperçu")
                .font(.system(size: 23, weight: .semibold))
                .foregroundStyle(theme.palette.textSecondary)
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Color(white: 0.16), Color(white: 0.05)],
                               startPoint: .top, endPoint: .bottom)
                SubtitleCaption(NTVSubtitlePreview.sample, settings: settings)
                    .lineLimit(2)
                    .padding(.horizontal, OrivioSpacing.lg)
                    .padding(.bottom, OrivioSpacing.lg)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 230)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Aperçu des sous-titres")
        .accessibilityIdentifier("ntv.subtitle.previewPanel")
    }
}
