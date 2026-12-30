import Foundation

/// nTV: trailer add-ons (Bandes-Annonces VF, Streailer) find dubbed trailers
/// TMDB does not list, but they answer as sources. This gives their answer to
/// the trailer button and the backdrop preview.
enum AddonTrailerFinder {
    private static let patience: Duration = .seconds(8)

    /// The first trailer one of `addons` offers for `id`.
    static func find(addons: [InstalledAddon], isSeries: Bool, id: String) async -> TMDBService.Trailer? {
        for addon in addons where addon.handles(id: id) {
            let found = await withTaskGroup(of: TMDBService.Trailer?.self) { group -> TMDBService.Trailer? in
                group.addTask {
                    // Many add-ons only know a series by its episodes.
                    for streamID in isSeries ? [id, "\(id):1:1"] : [id] {
                        let streams = try? await StremioAPI.streams(addon: addon, type: isSeries ? "series" : "movie", id: streamID)
                        if let video = (streams ?? []).lazy.compactMap({ trailer(from: $0) }).first { return video }
                    }
                    return nil
                }
                group.addTask {
                    try? await Task.sleep(for: patience)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            if let found { return found }
            if Task.isCancelled { return nil }
        }
        return nil
    }

    /// Nil for anything that is not a video, such as the donation link these
    /// add-ons may put first.
    static func trailer(from stream: Stream) -> TMDBService.Trailer? {
        let key = stream.ytId
            ?? [stream.externalUrl, stream.url].compactMap { $0 }.lazy.compactMap { youtubeID(in: $0) }.first
            ?? (stream.isPlayable ? stream.url : nil)
        return key.map { TMDBService.Trailer(id: "addon:\($0)", name: stream.title ?? stream.name ?? "", youtubeKey: $0) }
    }

    private static func youtubeID(in link: String) -> String? {
        guard let parts = URLComponents(string: link), let host = parts.host?.lowercased() else { return nil }
        let id: String?
        if host == "youtu.be" {
            id = parts.path.split(separator: "/").first.map(String.init)
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            id = parts.queryItems?.first { $0.name == "v" }?.value
        } else {
            id = nil
        }
        return id.flatMap { isYouTubeID($0) ? $0 : nil }
    }

    static func isYouTubeID(_ text: String) -> Bool {
        text.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil
    }
}

extension AddonManifest {
    var isTrailerAddon: Bool {
        [id, name].contains {
            $0.range(of: "trailer|bandes?[ -]?annonces?", options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
}
