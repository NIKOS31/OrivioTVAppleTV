import Foundation

/// Anti-spoiler for episode text: an episode the viewer has neither watched
/// nor started keeps its number, but not its title or its summary. Titles
/// like « La mort de … » give away as much as a still does.
enum NTVSpoilerGuard {
    static let hiddenSummary = "Résumé masqué jusqu’à ce que vous l’ayez vu"

    /// Under 2 % counts as not started, the threshold the episode blur uses.
    static func isProtected(enabled: Bool, watched: Bool, progress: Double?) -> Bool {
        enabled && !watched && (progress ?? 0) <= 0.02
    }

    /// The list line: « 4. Le dernier train », or « Épisode 4 » when protected.
    static func listedTitle(_ title: String?, episode: Int?, protected: Bool) -> String {
        EpisodeName.listed(protected ? nil : title, episode: episode)
    }

    /// The bare episode title, nil when protected (or when it says nothing).
    static func properTitle(_ title: String?, episode: Int?, protected: Bool) -> String? {
        protected ? nil : EpisodeName.proper(title, episode: episode)
    }

    /// The summary, replaced by a short notice when protected; nil when the
    /// episode has none, so no notice stands in for a summary that never was.
    static func summary(_ overview: String?, protected: Bool) -> String? {
        guard let text = overview?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return protected ? hiddenSummary : text
    }
}
