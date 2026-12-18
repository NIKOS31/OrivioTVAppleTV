import SwiftUI

/// The past week of the public airing schedule, latest episode per anime.
/// Matched against the follows on the device; loaded at most once an hour.
@MainActor
final class NTVAnimeNewEpisodes: ObservableObject {
    typealias Loader = @Sendable (NTVAnimeRequest, Int) async throws -> NTVAnimeFeed
    static let shared = NTVAnimeNewEpisodes()
    /// 50 per page, newest first: a week of airings fits well inside.
    static let maximumPages = 6
    @Published private(set) var aired: [NTVAnimeEntry] = []
    private var loadedWindow: NTVAnimeRequest?
    private var loading = false
    private let loader: Loader

    init(loader: @escaping Loader = { request, page in
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ntvAnimeFixture") || NTVAnimeFixture.directPlayback {
            return NTVAnimeFixture.feed(for: request, page: page)
        }
        #endif
        return try await NTVAnimeService.shared.load(request, page: page)
    }) { self.loader = loader }

    func refresh(now: Date = Date()) async {
        let request = NTVAnimeRequest.recent(now: now)
        guard request != loadedWindow, !loading else { return }
        loading = true
        defer { loading = false }
        var collected: [NTVAnimeEntry] = []
        var complete = false
        for page in 1...Self.maximumPages {
            // A failed page keeps what came before it (the newest) and
            // tries again on the next visit.
            guard !Task.isCancelled, let feed = try? await loader(request, page) else { break }
            collected += feed.entries
            if !feed.hasMore { complete = true; break }
        }
        guard !collected.isEmpty || complete else { return }
        aired = Self.latestPerAnime(collected, now: now)
        if complete { loadedWindow = request }
    }

    nonisolated static func latestPerAnime(_ entries: [NTVAnimeEntry], now: Date) -> [NTVAnimeEntry] {
        var shown = Set<Int>()
        return entries
            .filter { ($0.airingAt ?? .distantFuture) <= now && ($0.episode ?? 0) > 0 }
            .sorted { ($0.airingAt ?? .distantPast) > ($1.airingAt ?? .distantPast) }
            .filter { shown.insert($0.media.id).inserted }
    }

    /// Followed, and aired past the episode last opened.
    nonisolated static func fresh(_ aired: [NTVAnimeEntry], following: Set<Int>, seen: [Int: Int]) -> [NTVAnimeEntry] {
        aired.filter { following.contains($0.media.id) && ($0.episode ?? 0) > (seen[$0.media.id] ?? 0) }
    }

    nonisolated static func whenLabel(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "aujourd’hui"
        case 1: return "hier"
        default: return "il y a \(days) jours"
        }
    }
}

/// Separate leaf: progress updates never invalidate the season/calendar tree.
struct NTVAnimeSavedLibrary: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var progress: ProgressStore
    @ObservedObject private var anime = NTVAnimeLibrary.shared
    @ObservedObject private var follows = NTVAnimeFollows.shared
    @EnvironmentObject private var profiles: ProfileStore
    @ObservedObject private var newEpisodes = NTVAnimeNewEpisodes.shared
    let onSelect: (MetaItem) -> Void
    var onSelectFollow: (NTVAnimeMedia) -> Void = { _ in }
    var onShowInfo: (NTVAnimeMedia) -> Void = { _ in }

    private struct Entry: Identifiable {
        let meta: MetaItem
        let progress: WatchProgress?
        var id: String { (meta.isSeries ? "series" : meta.type) + "|" + meta.id }
    }
    private var entries: [Entry] {
        let profile = ProfileScopedDefaults.activeProfileID
        let saved = library.sorted
        let savedByID = Dictionary(saved.map { (Entry(meta: $0.metaItem, progress: nil).id, $0.metaItem) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var result: [Entry] = []
        for row in progress.continueWatching(sortMode: .recentlyWatched) {
            let fallback = MetaItem(id: row.metaID, type: row.type, name: row.name,
                poster: row.poster, background: row.background, logo: row.logo)
            let meta = savedByID[Entry(meta: fallback, progress: nil).id] ?? fallback
            guard anime.contains(meta, profile: profile), seen.insert(Entry(meta: meta, progress: nil).id).inserted else { continue }
            result.append(Entry(meta: meta, progress: row))
        }
        for item in saved where anime.contains(item.metaItem, profile: profile) && seen.insert(Entry(meta: item.metaItem, progress: nil).id).inserted {
            result.append(Entry(meta: item.metaItem, progress: nil))
        }
        return result
    }

    var body: some View {
        let current = entries
        let profile = profiles.activeProfileID
        let followed = follows.items(profile: profile)
        let fresh = NTVAnimeNewEpisodes.fresh(newEpisodes.aired, following: follows.ids(profile: profile),
                                              seen: follows.seenEpisodes(profile: profile))
        let now = Date()
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !fresh.isEmpty {
                    Text("Nouveaux épisodes · \(fresh.count)").font(.system(size: 30, weight: .semibold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 238), spacing: 28)], spacing: 28) {
                        ForEach(fresh) { entry in
                            let episode = entry.episode ?? 0
                            Button {
                                follows.markSeen(entry.media.id, episode: episode, profile: profile)
                                onSelectFollow(entry.media)
                            } label: {
                                NTVAnimeNewEpisodeCard(media: entry.media, episode: episode,
                                    when: entry.airingAt.map { NTVAnimeNewEpisodes.whenLabel($0, now: now) } ?? "")
                            }
                            .buttonStyle(PlainCardButtonStyle())
                            .accessibilityLabel("\(entry.media.displayTitle), épisode \(episode)")
                            .accessibilityIdentifier("ntv.anime.new.\(entry.media.id)")
                        }
                    }.focusSection()
                }
                if !followed.isEmpty {
                    Text("Animés suivis · \(followed.count)").font(.system(size: 30, weight: .semibold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 238), spacing: 28)], spacing: 28) {
                        ForEach(followed) { media in
                            // The season's poster: this one drew no selection at all.
                            Button {
                                // Opening the anime counts as catching up with it.
                                if let latest = fresh.first(where: { $0.media.id == media.id }), let episode = latest.episode {
                                    follows.markSeen(media.id, episode: episode, profile: profile)
                                }
                                onSelectFollow(media)
                            } label: { NTVAnimePoster(media: media).equatable() }
                            .buttonStyle(PlainCardButtonStyle())
                            .accessibilityLabel(media.displayTitle)
                            .accessibilityIdentifier("ntv.anime.followed.\(media.id)")
                            .contextMenu { Button("Fiche et suivi") { onShowInfo(media) } }
                        }
                    }.focusSection()
                }
                if current.isEmpty && followed.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Votre liste commence ici").font(.system(size: 34, weight: .semibold))
                        Text("Ouvrez un animé depuis cet espace : votre progression et vos favoris apparaîtront ici.")
                            .font(.system(size: 29)).foregroundStyle(NTVDesign.textSecondary)
                    }
                    .padding(.top, 24)
                    .accessibilityIdentifier("ntv.anime.library.empty")
                } else if !current.isEmpty {
                    Text("Reprendre et retrouver").font(.system(size: 30, weight: .semibold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 470), spacing: 28)], spacing: 28) {
                        ForEach(current) { entry in
                            Button { onSelect(entry.meta) } label: {
                                NTVAnimeSavedCard(meta: entry.meta, progress: entry.progress)
                            }
                            .buttonStyle(PlainCardButtonStyle())
                            .accessibilityLabel(entry.meta.name)
                            .accessibilityIdentifier("ntv.anime.saved.\(entry.id)")
                            .contextMenu {
                                if !NTVAnimeDomain.contains(entry.meta) {
                                    Button(entry.meta.isSeries ? "Remettre dans Séries" : "Remettre dans Films", systemImage: "arrow.uturn.backward") {
                                        anime.forget(entry.meta)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding([.top, .horizontal], 12)
            .padding(.bottom, 60)
        }
        .padding(.horizontal, -12)
        .task { await newEpisodes.refresh() }
    }
}

/// A followed anime's latest episode: the same poster as everywhere in the
/// space, the episode on it, when it aired below the title.
private struct NTVAnimeNewEpisodeCard: View {
    @Environment(\.isFocused) private var focused
    let media: NTVAnimeMedia
    let episode: Int
    let when: String
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { RemoteImage(url: media.artwork, maxDimension: 640) }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(alignment: .topLeading) {
                    Text("Épisode \(episode)").font(.system(size: 21, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.black.opacity(0.76), in: Capsule())
                        .padding(12)
                }
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(focused ? 0 : 0.08), lineWidth: 1) }
                .ntvFocusSurface(RoundedRectangle(cornerRadius: 16), focused, fill: NTVDesign.raised,
                                 shadow: 0.55, radius: 22, y: 12)
            Text(media.displayTitle).font(.system(size: 27, weight: .semibold)).lineLimit(2)
                .frame(height: 68, alignment: .topLeading)
            Text(when.isEmpty ? " " : "Sorti \(when)")
                .font(.system(size: 23)).foregroundStyle(NTVDesign.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .scaleEffect(focused ? 1.06 : 1)
    }
}

private struct NTVAnimeSavedCard: View {
    @Environment(\.isFocused) private var focused
    let meta: MetaItem
    let progress: WatchProgress?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay { RemoteImage(url: progress?.episodeThumbnail ?? meta.background ?? meta.poster, maxDimension: 700) }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(alignment: .bottom) {
                    if let progress {
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.3))
                                Capsule().fill(.white).frame(width: geometry.size.width * CGFloat(progress.fraction))
                            }
                        }.frame(height: 5).padding(12)
                    }
                }
                // Same focus as every nTV poster: lifted with a shadow, no white frame.
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(focused ? 0 : 0.08), lineWidth: 1) }
                .ntvFocusSurface(RoundedRectangle(cornerRadius: 16), focused, fill: NTVDesign.raised,
                                 shadow: 0.55, radius: 22, y: 12)
            Text(meta.name).font(.system(size: 29, weight: .semibold)).lineLimit(2)
                .frame(height: 70, alignment: .topLeading)
            Text(progress.map { row in
                if let season = row.season, let episode = row.episode { return "S\(season) · Épisode \(episode)" }
                return "Continuer la lecture"
            } ?? "Dans ma bibliothèque")
            .font(.system(size: 25)).foregroundStyle(NTVDesign.textSecondary)
        }
        .scaleEffect(focused ? 1.05 : 1)
    }
}
