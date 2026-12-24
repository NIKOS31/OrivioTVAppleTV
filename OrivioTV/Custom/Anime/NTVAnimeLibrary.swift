import Foundation
import Combine
import CryptoKit

/// Explicit AniList follows, local to each profile. Only public metadata is
/// retained. Personal selections are never included in API requests or logs.
@MainActor
final class NTVAnimeFollows: ObservableObject {
    static let shared = NTVAnimeFollows()
    static let limit = 200
    private static let maximumBytes = 1 << 20
    @Published private(set) var revision = 0
    private let defaults: UserDefaults
    private var cache: [Int: [NTVAnimeMedia]] = [:]
    private var cachedIDs: [Int: Set<Int>] = [:]

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    private func key(_ profile: Int) -> String { "ntv.anime.follows.v1.p\(profile)" }

    func items(profile: Int = ProfileScopedDefaults.activeProfileID) -> [NTVAnimeMedia] {
        if let saved = cache[profile] { return saved }
        guard let data = defaults.data(forKey: key(profile)), data.count <= Self.maximumBytes,
              let decoded = try? JSONDecoder().decode([NTVAnimeMedia].self, from: data), decoded.count <= Self.limit else {
            cache[profile] = []; return []
        }
        var seen = Set<Int>()
        let values = decoded.filter { $0.canDisplay && $0.id <= Int(Int32.max) && seen.insert($0.id).inserted }.map(Self.sanitized)
        cache[profile] = values
        return values
    }
    func ids(profile: Int = ProfileScopedDefaults.activeProfileID) -> Set<Int> {
        if let ids = cachedIDs[profile] { return ids }
        let ids = Set(items(profile: profile).map(\.id))
        cachedIDs[profile] = ids
        return ids
    }
    func contains(_ id: Int, profile: Int = ProfileScopedDefaults.activeProfileID) -> Bool {
        ids(profile: profile).contains(id)
    }
    @discardableResult
    func toggle(_ media: NTVAnimeMedia, profile: Int = ProfileScopedDefaults.activeProfileID) -> Bool {
        guard media.canDisplay, media.id <= Int(Int32.max) else { return false }
        var values = items(profile: profile)
        if let index = values.firstIndex(where: { $0.id == media.id }) { values.remove(at: index) }
        else {
            guard values.count < Self.limit else { return false }
            values.insert(Self.sanitized(media), at: 0)
        }
        guard let data = try? JSONEncoder().encode(values), data.count <= Self.maximumBytes else { return false }
        defaults.set(data, forKey: key(profile))
        cache[profile] = values
        cachedIDs[profile] = Set(values.map(\.id))
        revision += 1
        return true
    }
    func forget(profile: Int) {
        defaults.removeObject(forKey: key(profile))
        defaults.removeObject(forKey: openedKey(profile))
        cache.removeValue(forKey: profile); cachedIDs.removeValue(forKey: profile)
        openedCache.removeValue(forKey: profile)
        revision += 1
    }

    // « Nouveaux épisodes »: when each followed anime was last opened, in epoch
    // seconds. The key once held episode numbers: read as times they are long
    // past, so they hide nothing and leave with the next opening.
    private static let openedKept = 8 * 86400
    private var openedCache: [Int: [Int: Int]] = [:]
    private func openedKey(_ profile: Int) -> String { "ntv.anime.seenEpisodes.v1.p\(profile)" }
    func openedAt(profile: Int = ProfileScopedDefaults.activeProfileID) -> [Int: Int] {
        if let saved = openedCache[profile] { return saved }
        var values: [Int: Int] = [:]
        if let raw = defaults.dictionary(forKey: openedKey(profile)), raw.count <= Self.limit * 2 {
            for (key, value) in raw {
                if let id = Int(key), id > 0, let time = value as? Int, time > 0 { values[id] = time }
            }
        }
        openedCache[profile] = values
        return values
    }
    /// Only for what is followed. `revision` stays: the follows did not change.
    func markOpened(_ mediaID: Int, profile: Int = ProfileScopedDefaults.activeProfileID, now: Date = Date()) {
        guard contains(mediaID, profile: profile) else { return }
        let time = Int(now.timeIntervalSince1970)
        // Only the past week's episodes are ever compared: older openings go.
        var values = openedAt(profile: profile).filter { $0.value > time - Self.openedKept }
        values[mediaID] = time
        objectWillChange.send()
        defaults.set(Dictionary(uniqueKeysWithValues: values.map { (String($0.key), $0.value) }), forKey: openedKey(profile))
        openedCache[profile] = values
    }
    private static func sanitized(_ value: NTVAnimeMedia) -> NTVAnimeMedia {
        NTVAnimeMedia(id: value.id, title: .init(romaji: value.displayTitle, english: nil, native: nil),
            coverImage: .init(large: value.artwork), bannerImage: value.backdrop,
            // A few lines are enough in the list: 200 full summaries would weigh
            // half of the 1 MB tvOS allows for all the app's settings.
            description: String(value.summary.prefix(600)), episodes: value.episodes.flatMap { (1...100_000).contains($0) ? $0 : nil },
            format: ["TV", "TV_SHORT", "MOVIE", "OVA", "ONA", "SPECIAL", "MUSIC"].contains(value.format ?? "") ? value.format : nil,
            isAdult: false, countryOfOrigin: value.originalLanguage == nil ? nil : value.countryOfOrigin)
    }
}

/// Explicit provider hints only. "Animation" alone also includes Pixar and
/// other non-anime films: neither that genre nor a title spelling is evidence.
enum NTVAnimeDomain {
    private static let wordCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 2048
        return cache
    }()
    private static func normalized(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
    }
    private static func hasAnimeWord(_ value: String) -> Bool {
        guard value.utf8.count <= 512 else { return false }
        if let hit = wordCache.object(forKey: value as NSString) { return hit.boolValue }
        let text = normalized(value)
        let result = text == "japanese animation" || text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .contains { ["anime", "animes", "japanimation"].contains($0) }
        wordCache.setObject(NSNumber(value: result), forKey: value as NSString)
        return result
    }
    static func contains(_ item: MetaItem) -> Bool {
        if hasAnimeWord(item.type) { return true }
        let id = item.id.lowercased()
        if ["kitsu:", "anilist:", "mal:", "myanimelist:"].contains(where: { id.hasPrefix($0) }) { return true }
        return (item.genres ?? []).contains { hasAnimeWord($0) }
    }
    static func contains(_ catalog: ManifestCatalog) -> Bool {
        hasAnimeWord(catalog.type) || hasAnimeWord(catalog.id) || hasAnimeWord(catalog.name ?? "")
    }
}

/// Local classification learned when the viewer explicitly opens a result
/// from the anime space. Sparse IMDb metadata can otherwise lose its genre
/// when reconstructed from watch progress. No title, URL or token is stored.
/// Only an opaque digest is persisted (an addon ID can itself contain a URL).
/// Records are profile scoped, bounded, and never sent to AniList or sync.
@MainActor
final class NTVAnimeLibrary: ObservableObject {
    static let shared = NTVAnimeLibrary()
    @Published private(set) var revision = 0
    private let defaults: UserDefaults
    private var cached: [Int: Set<String>] = [:]
    private static let limit = 4096
    private let digests: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4096
        cache.totalCostLimit = 1 << 20
        return cache
    }()

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ profile: Int) -> String { ProfileScopedDefaults.key("ntv.anime.identities.v1", profile) }
    private func identity(type: String, id: String) -> String {
        // Keep TMDB movie/show numeric IDs distinct; tv and series are aliases.
        let kind = ["series", "tv", "anime"].contains(type.lowercased()) ? "series" : type.lowercased()
        let raw = "ntv.anime.identity|" + kind + "|" + (MetaItem.upNextShowID(from: id) ?? id)
        if let hit = digests.object(forKey: raw as NSString) { return hit as String }
        let digest = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        digests.setObject(digest as NSString, forKey: raw as NSString, cost: raw.utf8.count + 64)
        return digest
    }
    private func identities(_ profile: Int) -> Set<String> {
        if let hit = cached[profile] { return hit }
        let stored = (defaults.stringArray(forKey: key(profile)) ?? [])
            .prefix(Self.limit).filter { $0.count == 64 && $0.allSatisfy { $0.isASCII && $0.isHexDigit } }
        let value = Set(stored)
        cached[profile] = value
        return value
    }
    func contains(_ item: MetaItem, profile: Int = ProfileScopedDefaults.activeProfileID) -> Bool {
        if NTVAnimeDomain.contains(item) { return true }
        let known = identities(profile)
        guard !known.isEmpty, item.id.utf8.count <= 512 else { return false }
        return known.contains(identity(type: item.type, id: item.id))
    }
    /// `originalLanguage`: the voice AniList's country of origin gives the
    /// title (ja, zh, ko), kept beside its digest for the player.
    func remember(_ item: MetaItem, profile: Int = ProfileScopedDefaults.activeProfileID,
                  originalLanguage: String? = nil) {
        guard !item.id.isEmpty, item.id.utf8.count <= 512 else { return }
        let value = identity(type: item.type, id: item.id)
        if let originalLanguage { rememberOrigin(originalLanguage, identity: value, profile: profile) }
        var values = identities(profile)
        guard !values.contains(value), values.count < Self.limit else { return }
        values.insert(value)
        cached[profile] = values
        defaults.set(values.sorted(), forKey: key(profile))
        revision += 1
    }

    // MARK: Original voice

    private static let originLanguages: Set<String> = ["ja", "zh", "ko"]
    private var originCache: [Int: [String: String]] = [:]
    private func originKey(_ profile: Int) -> String { ProfileScopedDefaults.key("ntv.anime.origins.v1", profile) }
    private func origins(_ profile: Int) -> [String: String] {
        if let hit = originCache[profile] { return hit }
        let stored = (defaults.dictionary(forKey: originKey(profile)) as? [String: String] ?? [:])
            .filter { $0.key.count == 64 && Self.originLanguages.contains($0.value) }
        originCache[profile] = stored
        return stored
    }
    private func rememberOrigin(_ language: String, identity: String, profile: Int) {
        guard Self.originLanguages.contains(language) else { return }
        var values = origins(profile)
        guard values[identity] != language, values[identity] != nil || values.count < Self.limit else { return }
        values[identity] = language
        originCache[profile] = values
        defaults.set(values, forKey: originKey(profile))
    }
    /// The original voice of this title, when it was opened from the anime
    /// space (or found from there). Nil when unknown: the player then takes
    /// whichever of Japanese, Chinese or Korean the file carries.
    func originalLanguage(for item: MetaItem, profile: Int = ProfileScopedDefaults.activeProfileID) -> String? {
        guard item.id.utf8.count <= 512 else { return nil }
        let known = origins(profile)
        guard !known.isEmpty else { return nil }
        return known[identity(type: item.type, id: item.id)]
    }

    /// A search started from an anime's page carries that anime's voice to
    /// the result picked in it. Memory only, a few titles at most.
    private var searchedOrigins: [(title: String, language: String)] = []
    func noteSearch(title: String, originalLanguage: String?) {
        searchedOrigins.removeAll { $0.title == title }
        guard let originalLanguage, Self.originLanguages.contains(originalLanguage) else { return }
        searchedOrigins.append((title, originalLanguage))
        if searchedOrigins.count > 8 { searchedOrigins.removeFirst() }
    }
    func originalLanguage(searchedFor title: String) -> String? {
        searchedOrigins.last { $0.title == title }?.language
    }
    func forget(_ item: MetaItem, profile: Int = ProfileScopedDefaults.activeProfileID) {
        guard item.id.utf8.count <= 512 else { return }
        var values = identities(profile)
        guard values.remove(identity(type: item.type, id: item.id)) != nil else { return }
        cached[profile] = values
        defaults.set(values.sorted(), forKey: key(profile))
        revision += 1
    }
}
