import Foundation
import SwiftUI

/// AniList IDs are not stream IDs; ARM is also used by AnimeSkipService.
enum NTVAnimePlaybackResolver {
    private struct Mapping: Decodable {
        let anilist: Int
        let imdb: String?
        let kitsu: Int?
        let media: String?
        let season: Int?

        enum CodingKeys: String, CodingKey {
            case anilist, imdb, kitsu, media
            case season = "themoviedb-season"
        }
    }

    /// A series made for the web ("ONA") is a series like another one, once it has a real season.
    private static func kind(_ media: String?, season: Int?) -> String? {
        if media == "TV" || media == "MOVIE" { return media }
        return (season ?? 0) > 0 ? "TV" : nil
    }

    static func resolve(_ media: NTVAnimeMedia, addons: [InstalledAddon],
                        load: (URLRequest) async throws -> Data = fetch) async throws -> MetaItem? {
        guard media.canDisplay, media.id <= Int(Int32.max) else { return nil }
        var request = URLRequest(url: URL(string: "https://arm.haglund.dev/api/v2/ids?source=anilist&id=\(media.id)")!)
        request.timeoutInterval = 8
        let data = try await load(request)
        try Task.checkCancellation()
        return try item(from: data, media: media, addons: addons)
    }

    private static func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await NTVBoundedResponse.data(for: request, session: .shared, maximumBytes: 16 << 10)
        guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    static func item(from data: Data, media: NTVAnimeMedia, addons: [InstalledAddon]) throws -> MetaItem? {
        guard data.count <= 16 << 10, media.canDisplay else { return nil }
        let mapping = try JSONDecoder().decode(Mapping.self, from: data)
        guard mapping.anilist == media.id,
              let kind = kind(mapping.media, season: mapping.season) else { return nil }
        let type = kind == "MOVIE" ? "movie" : "series"
        var candidates: [(String, String)] = []
        if let imdb = mapping.imdb, imdb.range(of: #"^tt[0-9]{7,10}$"#, options: .regularExpression) != nil {
            candidates.append((imdb, type))
        }
        if let kitsu = mapping.kitsu, (1...Int(Int32.max)).contains(kitsu) {
            candidates.append(("kitsu:\(kitsu)", type))
            if type == "series" { candidates.append(("kitsu:\(kitsu)", "anime")) }
        }
        let playable = candidates.filter { id, type in
            addons.contains { supports($0, resource: "meta", id: id, type: type) }
        }
        let withStreamProvider = playable.first { id, type in
            addons.contains { !$0.manifest.isTrailerAddon && supports($0, resource: "stream", id: id, type: type) }
        }
        guard let (id, contentType) = withStreamProvider ?? playable.first else { return nil }
        // The normal detail obtains episodes from the addon; calendar numbers
        // must never be treated as an IMDb season or an episode stream ID.
        return MetaItem(id: id, type: contentType, name: media.displayTitle,
            poster: media.artwork, background: media.backdrop, description: media.summary, genres: ["Anime"])
    }

    private static func supports(_ addon: InstalledAddon, resource name: String, id: String, type: String) -> Bool {
        guard addon.enabled else { return false }
        return (addon.manifest.resources ?? []).contains { resource in
            guard resource.name == name else { return false }
            let types: [String]?
            let prefixes: [String]?
            switch resource {
            case .simple:
                types = addon.manifest.types; prefixes = addon.manifest.idPrefixes
            case let .detailed(_, resourceTypes, resourcePrefixes):
                types = resourceTypes ?? addon.manifest.types
                prefixes = resourcePrefixes ?? addon.manifest.idPrefixes
            }
            return (types?.contains(type) ?? true)
                && (prefixes.map { $0.isEmpty || $0.contains { id.hasPrefix($0) } } ?? true)
        }
    }
}

/// AniList only writes in English: the French summary is TMDB's, read with the
/// viewer's own key. ARM already gives the TMDB id.
extension NTVAnimePlaybackResolver {
    private struct SummaryMapping: Decodable {
        let anilist: Int
        let media: String?
        let themoviedb: Int?
        let season: Int?

        enum CodingKeys: String, CodingKey {
            case anilist, media, themoviedb
            case season = "themoviedb-season"
        }
    }

    @MainActor private static var summaries: [Int: String] = [:]

    /// What can be shown at once; nil while the French one is still to be read.
    @MainActor static func knownSummary(_ media: NTVAnimeMedia) -> String? {
        summaries[media.id] ?? (TMDBService.hasAPIKey ? nil : media.summary)
    }

    @MainActor static func summary(_ media: NTVAnimeMedia,
                                   load: (URLRequest) async throws -> Data = { try await fetch($0) },
                                   overview: (String, String) async -> String? = { await frenchOverview($0, $1) }) async -> String {
        if let known = summaries[media.id] { return known }
        var request = URLRequest(url: URL(string: "https://arm.haglund.dev/api/v2/ids?source=anilist&id=\(media.id)")!)
        request.timeoutInterval = 8
        guard let data = try? await load(request), let (id, type) = tmdbTitle(from: data, media: media),
              let french = await overview("tmdb:\(id)", type) else { return media.summary }
        if summaries.count >= 300 { summaries.removeAll() }
        summaries[media.id] = french
        return french
    }

    static func tmdbTitle(from data: Data, media: NTVAnimeMedia) -> (Int, String)? {
        guard data.count <= 16 << 10, let mapping = try? JSONDecoder().decode(SummaryMapping.self, from: data),
              mapping.anilist == media.id, let id = mapping.themoviedb, id > 0 else { return nil }
        switch kind(mapping.media, season: mapping.season) {
        case "TV": return (id, "series")
        case "MOVIE": return (id, "movie")
        default: return nil
        }
    }

    private static func frenchOverview(_ id: String, _ type: String) async -> String? {
        await TMDBService.overview(imdbID: id, type: type, language: "fr-FR")
    }
}

/// The summary of an anime, in French when TMDB has it. Blank for the moment
/// it takes to read it: English first, then French, would flicker.
struct NTVAnimeSummaryText: View {
    let media: NTVAnimeMedia
    @State private var loaded: [Int: String] = [:]

    var body: some View {
        Text(verbatim: loaded[media.id] ?? NTVAnimePlaybackResolver.knownSummary(media) ?? "\u{00A0}")
            .task(id: media.id) {
                guard NTVAnimePlaybackResolver.knownSummary(media) == nil else { return }
                // The selection crosses several titles: only the one it stays on is asked.
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                let text = await NTVAnimePlaybackResolver.summary(media)
                guard !Task.isCancelled else { return }
                loaded = [media.id: text]
            }
    }
}
