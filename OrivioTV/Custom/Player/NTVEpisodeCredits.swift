import Foundation

/// When an episode's end credits start, from IntroDB (introdb.app): a
/// community database, read without an account or a key. Asked only for an
/// episode whose file does not say it, so that Up Next comes with the credits
/// and not a fixed time before the end (owner's TV, 12 Dec 2026: the card came
/// well after the credits had started).
///
/// The request carries the show's IMDb id, the season and the episode, nothing
/// else (owner's decision, 12 Dec 2026).
enum NTVEpisodeCredits {
    struct Episode: Hashable { let imdbID: String; let season: Int; let episode: Int }

    private struct Response: Decodable {
        struct Segment: Decodable { let start_ms: Double?; let end_ms: Double? }
        let outro: Segment?
        let post_credits: Segment?
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    static func url(for episode: Episode) -> URL? {
        guard episode.imdbID.range(of: "^tt[0-9]{7,8}$", options: .regularExpression) != nil,
              episode.season > 0, episode.episode > 0 else { return nil }
        var components = URLComponents(string: "https://api.introdb.app/segments")
        components?.queryItems = [
            URLQueryItem(name: "imdb_id", value: episode.imdbID),
            URLQueryItem(name: "season", value: String(episode.season)),
            URLQueryItem(name: "episode", value: String(episode.episode)),
        ]
        return components?.url
    }

    static func start(of episode: Episode, duration: Double) async -> Double? {
        guard let url = url(for: episode),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return start(in: data, duration: duration)
    }

    /// The card can start the next episode by itself, so a time that cannot
    /// belong to THIS file is refused and the fixed lead applies instead: not
    /// in the last quarter, or credits ending after the file does (timed on a
    /// longer cut). Also refused when a scene follows the credits: the card
    /// would cut it.
    static func start(in data: Data, duration: Double) -> Double? {
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              response.post_credits == nil,
              let outro = response.outro, let milliseconds = outro.start_ms else { return nil }
        let start = milliseconds / 1000
        guard start >= duration * 0.75, start < duration else { return nil }
        if let end = outro.end_ms, end / 1000 > duration + 5 { return nil }
        return start
    }
}
