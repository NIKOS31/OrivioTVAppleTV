#if DEBUG
import Foundation

/// Deterministic public metadata for the remote-navigation test only.
/// No account, private source, availability claim or playback URL is seeded.
enum NTVAnimeFixture {
    static var directPlayback: Bool { ProcessInfo.processInfo.arguments.contains("-ntvAnimeDirectFixture") }
    static let addon = InstalledAddon(manifestURL: "https://example.invalid/ntv-anime-fixture/manifest.json",
        manifest: AddonManifest(id: "ntv-anime-fixture", name: "Sources de test", version: "1", description: nil,
            logo: nil, types: ["movie", "series"], idPrefixes: ["tt999999"], catalogs: nil,
            resources: [.simple("meta"), .simple("stream")]))
    static func mapping(for media: NTVAnimeMedia) -> Data {
        let movie = media.format == "MOVIE"
        return Data("{\"anilist\":\(media.id),\"imdb\":\"tt999999\(movie ? 2 : 1)\",\"media\":\"\(movie ? "MOVIE" : "TV")\"}".utf8)
    }
    static func meta(id: String) -> MetaItem? {
        guard directPlayback, ["tt9999991", "tt9999992"].contains(id) else { return nil }
        let movie = id == "tt9999992"
        return MetaItem(id: id, type: movie ? "movie" : "series", name: movie ? "Film de test" : "Série de test",
            description: "Validation du parcours direct Animés.", genres: ["Anime"],
            videos: movie ? nil : [MetaVideo(id: id + ":3:7", title: "Épisode de test", season: 3, episode: 7)])
    }
    static func streams(id: String) -> [Stream]? {
        guard directPlayback, ["tt9999991:3:7", "tt9999992"].contains(id) else { return nil }
        return [Stream(name: "Source de test", title: id == "tt9999992" ? "Film de test · 1080p" : "Épisode 3.7 de test · 1080p",
            description: nil, url: "https://example.invalid/ntv-anime-fixture.mp4", infoHash: nil, behaviorHints: nil)]
    }
    /// Each example is the sequel of the one before it, in a loop, and the
    /// next episode comes out in two days.
    static func details(for media: NTVAnimeMedia) -> NTVAnimeDetails {
        let all = feed(for: .season(year: 2026, name: "FALL")).entries.map(\.media)
        let index = all.firstIndex { $0.id == media.id } ?? 0
        return NTVAnimeDetails(studio: "Studio de démonstration", nextEpisode: 10,
            nextAiringAt: Date().addingTimeInterval(2 * 86400),
            previous: all[(index + all.count - 1) % all.count], next: all[(index + 1) % all.count])
    }
    static func feed(for request: NTVAnimeRequest, page: Int = 1) -> NTVAnimeFeed {
        let examples: [(Int, String, String)] = [
            (195516, "Kusuriya no Hitorigoto 3rd Season", "bx195516-MJpUZlOberqH.jpg"),
            (195604, "Black Clover 2nd Season", "bx195604-tSZcfKbVqSEG.jpg"),
            (195539, "Cyberpunk: Edgerunners 2", "bx195539-t0GQQ9J9qtBW.jpg"),
            (159042, "Tensei Shitara Ken Deshita 2nd Season", "bx159042-GGFwlDskc5vR.png"),
            (189123, "Ao no Hako Season 2", "bx189123-0secXELIhkIW.jpg"),
            (160275, "Made in Abyss: Mezameru Shinpi", "bx160275-cBOWJpcCGeMq.jpg")
        ]
        let entries = examples.enumerated().map { index, example in
            let sites = ["Crunchyroll", "Prime Video", "Netflix", "ADN", "Disney Plus", "YouTube"]
            let link = NTVAnimeMedia.Link(site: sites[index], type: "STREAMING", isDisabled: false)
            let media = NTVAnimeMedia(id: example.0 + (page - 1) * 1_000_000,
                title: .init(romaji: example.1, english: nil, native: nil),
                coverImage: .init(
                    large: "https://s4.anilist.co/file/anilistcdn/media/anime/cover/medium/" + example.2,
                    extraLarge: "https://s4.anilist.co/file/anilistcdn/media/anime/cover/large/" + example.2),
                bannerImage: index == 0 ? "https://s4.anilist.co/file/anilistcdn/media/anime/banner/195516-B5M0cPaQbQXI.jpg" : nil,
                description: "Fiche de démonstration du parcours Animés. La disponibilité se vérifie dans les addons.",
                episodes: nil, format: directPlayback && index == 1 ? "MOVIE" : "TV", isAdult: false,
                countryOfOrigin: "JP", status: "RELEASING",
                externalLinks: [link])
            switch request {
            case .season:
                return NTVAnimeEntry(id: "media.\(media.id)", media: media, episode: nil, airingAt: nil)
            case let .day(start, _):
                return NTVAnimeEntry(id: "airing.\(media.id)", media: media, episode: index + 2,
                    airingAt: Date(timeIntervalSince1970: Double(start + (12 + index) * 3600)))
            case let .week(start, _):
                // One each evening, the last one left on its own day.
                return NTVAnimeEntry(id: "airing.\(media.id)", media: media, episode: index + 2,
                    airingAt: Date(timeIntervalSince1970: Double(start + index * 86400 + (12 + index) * 3600)))
            case let .recent(_, to):
                // Aired over the past days, newest first.
                return NTVAnimeEntry(id: "airing.recent.\(media.id)", media: media, episode: index + 8,
                    airingAt: Date(timeIntervalSince1970: Double(to - 3600 - index * 20 * 3600)))
            }
        }
        guard case .season = request else { return NTVAnimeFeed(entries: page == 1 ? entries : [], hasMore: false) }
        return NTVAnimeFeed(entries: entries, hasMore: page == 1)
    }
}
#endif
