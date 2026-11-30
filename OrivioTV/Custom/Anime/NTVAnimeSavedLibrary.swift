import SwiftUI

/// Separate leaf: progress updates never invalidate the season/calendar tree.
struct NTVAnimeSavedLibrary: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var progress: ProgressStore
    @ObservedObject private var anime = NTVAnimeLibrary.shared
    @ObservedObject private var follows = NTVAnimeFollows.shared
    @EnvironmentObject private var profiles: ProfileStore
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
        let followed = follows.items(profile: profiles.activeProfileID)
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !followed.isEmpty {
                    Text("Animés suivis · \(followed.count)").font(.system(size: 30, weight: .semibold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 238), spacing: 28)], spacing: 28) {
                        ForEach(followed) { media in
                            // The season's poster: this one drew no selection at all.
                            Button { onSelectFollow(media) } label: { NTVAnimePoster(media: media).equatable() }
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
