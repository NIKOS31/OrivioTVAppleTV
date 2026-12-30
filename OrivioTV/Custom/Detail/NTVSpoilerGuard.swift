import SwiftUI

/// Anti-spoiler for episode text: an episode the viewer has neither watched
/// nor started does not show its summary. Its title always shows (owner's
/// choice, 30 Dec 2026).
enum NTVSpoilerGuard {
    static let hiddenSummary = "Résumé masqué jusqu’à ce que vous l’ayez vu"

    /// Under 2 % counts as not started, the threshold the episode blur uses.
    static func isProtected(enabled: Bool, watched: Bool, progress: Double?) -> Bool {
        enabled && !watched && (progress ?? 0) <= 0.02
    }

    /// « S1:E5 · Titre », or the code alone when the title says nothing.
    static func episodeLine(_ video: MetaVideo) -> String {
        let code = video.seasonEpisodeCode
        guard let title = EpisodeName.proper(video.title, episode: video.episode) else { return code }
        return code.isEmpty ? title : code + " · " + title
    }

    /// The summary, replaced by a short notice when protected; nil when the
    /// episode has none, so no notice stands in for a summary that never was.
    static func summary(_ overview: String?, protected: Bool) -> String? {
        guard let text = overview?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return protected ? hiddenSummary : text
    }
}

/// The episode line shown before an episode plays: the source list, « À
/// suivre » and « Vous regardez toujours ? ».
struct NTVEpisodeLine: View {
    let video: MetaVideo
    var prefix = ""

    var body: some View {
        Text(prefix + NTVSpoilerGuard.episodeLine(video))
    }
}
