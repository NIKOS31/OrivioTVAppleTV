import Foundation

/// « À découvrir aussi » when TMDB has nothing to offer (no key, or a title
/// TMDB does not know): titles of the same kind that share genres with this
/// one, taken from the catalogs Home already loaded. No network call — the
/// pool is whatever the viewer's own add-ons returned, so every pick is a
/// title those add-ons can open.
enum NTVSimilarTitles {
    static let limit = 12

    /// Home's catalog items, in row order. Home refreshes it whenever its rows
    /// change; the detail page only reads it. Not observable on purpose: a
    /// Home reload must not redraw an open detail page.
    @MainActor static var pool: [MetaItem] = []

    /// Up to `limit` titles of `meta`'s type sharing at least one genre,
    /// most shared genres first, then best IMDb rating, then catalog order.
    /// `hidden` holds ids to leave out (titles already watched).
    static func pick(for meta: MetaItem, from pool: [MetaItem],
                     excluding hidden: Set<String> = [], limit: Int = limit) -> [MetaItem] {
        let wanted = genreSet(meta.genres)
        guard !wanted.isEmpty, limit > 0 else { return [] }
        var seen: Set<String> = [meta.id]
        var scored: [(item: MetaItem, shared: Int, rating: Double, order: Int)] = []
        for (order, item) in pool.enumerated() {
            guard item.type == meta.type, !hidden.contains(item.id),
                  seen.insert(item.id).inserted else { continue }
            let shared = genreSet(item.genres).intersection(wanted).count
            guard shared > 0 else { continue }
            let rating = item.imdbRating.flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } ?? 0
            scored.append((item, shared, rating, order))
        }
        scored.sort { a, b in
            if a.shared != b.shared { return a.shared > b.shared }
            if a.rating != b.rating { return a.rating > b.rating }
            return a.order < b.order
        }
        return scored.prefix(limit).map(\.item)
    }

    /// Genres compared without case or accents (« Comédie » = « comedie »).
    private static func genreSet(_ genres: [String]?) -> Set<String> {
        Set((genres ?? []).compactMap { genre in
            let key = genre.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
            return key.isEmpty ? nil : key
        })
    }
}
