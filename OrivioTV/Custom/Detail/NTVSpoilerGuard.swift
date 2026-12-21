import SwiftUI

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

    /// « S1:E5 · Titre », or the code alone when protected. An episode without
    /// a number has only its title, which then stays.
    static func episodeLine(_ video: MetaVideo, protected: Bool) -> String {
        let code = video.seasonEpisodeCode
        guard let title = properTitle(video.title, episode: video.episode, protected: protected && !code.isEmpty) else { return code }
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
/// suivre » and « Vous regardez toujours ? ». One view, so the anti-spoiler
/// cannot be forgotten on one of them.
struct NTVEpisodeLine: View {
    @EnvironmentObject private var layout: HomeCatalogSettingsStore
    @EnvironmentObject private var watched: WatchedStore
    @EnvironmentObject private var progressStore: ProgressStore
    let metaID: String
    let video: MetaVideo
    var prefix = ""

    var body: some View {
        let protected = NTVSpoilerGuard.isProtected(
            enabled: layout.hideUnwatchedEpisodeText,
            watched: watched.isWatched(contentID: metaID, season: video.season, episode: video.episode),
            progress: progressStore.progress(for: ProgressStore.key(metaID: metaID, video: video))?.fraction)
        Text(prefix + NTVSpoilerGuard.episodeLine(video, protected: protected))
    }
}
