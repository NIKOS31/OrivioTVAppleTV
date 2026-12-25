import Foundation

/// One note as the account keeps it for every nTV. A title goes by several ids
/// depending on the device; a removed note stays, as 0, or an older device
/// would bring it back. Same format and same rules as `NtvSharedNote` on the
/// computer: change both.
struct NTVSharedNote: Codable, Equatable {
    var ids: [String]
    /// 1…10, or 0 once removed.
    var rating: Int
    /// "movie" or "series"; nil when the device did not know.
    var type: String?
    /// Milliseconds since 1970; 1 for a note older than this sharing.
    var at: Int64

    static let undated: Int64 = 1

    /// The latest note of each title wins and gathers the ids of the others.
    static func merge(_ notes: [NTVSharedNote]) -> [NTVSharedNote] {
        let newestFirst = notes
            .filter { !$0.ids.isEmpty && (0...10).contains($0.rating) }
            .sorted { ($0.at, $0.rating, $1.ids.min() ?? "") > ($1.at, $1.rating, $0.ids.min() ?? "") }
        var result: [NTVSharedNote] = []
        var owner: [String: Int] = [:]
        for note in newestFirst {
            let index: Int
            if let known = note.ids.sorted().lazy.compactMap({ owner[$0] }).first {
                index = known
                if result[index].type == nil { result[index].type = note.type }
            } else {
                index = result.count
                result.append(NTVSharedNote(ids: [], rating: note.rating, type: note.type, at: note.at))
            }
            for id in note.ids where owner[id] == nil {
                owner[id] = index
                result[index].ids.append(id)
            }
        }
        return result
            .map { NTVSharedNote(ids: $0.ids.sorted(), rating: $0.rating, type: $0.type, at: $0.at) }
            .sorted { $0.ids[0] < $1.ids[0] }
    }

    /// The account's answer. Nil when it cannot be read, which is not "no note yet":
    /// writing over it would lose the notes of the other devices.
    static func decode(rows data: Data) -> [NTVSharedNote]? {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        guard let row = rows.first else { return [] }
        guard let blob = row["settings_json"] as? [String: Any], let notes = blob["notes"],
              JSONSerialization.isValidJSONObject(notes),
              let payload = try? JSONSerialization.data(withJSONObject: notes) else { return nil }
        return try? JSONDecoder().decode([NTVSharedNote].self, from: payload)
    }

    /// The shared id of a title of this app; nil for an add-on's private id.
    static func id(metaID: String, type: String) -> String? {
        if metaID.hasPrefix("tt") { return "imdb:" + metaID }
        let parts = metaID.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, Int(parts[1]) != nil else { return nil }
        switch parts[0] {
        case "tmdb": return "tmdb:\(type == "movie" ? "movie" : "tv"):\(parts[1])"
        case "kitsu", "mal", "anilist", "tvdb": return metaID
        default: return nil
        }
    }

    static func title(id: String) -> (metaID: String, type: String?)? {
        if id.hasPrefix("imdb:tt") { return (String(id.dropFirst(5)), nil) }
        if id.hasPrefix("tmdb:movie:") { return ("tmdb:\(id.dropFirst(11))", "movie") }
        if id.hasPrefix("tmdb:tv:") { return ("tmdb:\(id.dropFirst(8))", "series") }
        guard self.id(metaID: id, type: "") == id else { return nil }
        return (id, nil)
    }
}

/// Personal 1–10 star ratings per title (movie/show), keyed by metaID. Synced
/// two-way with Trakt, and with the viewer's other devices through the account.
@MainActor
final class RatingsStore: ObservableObject {
    /// metaID → rating (1…10). Also carries the type so a push can pick the
    /// right Trakt bucket.
    @Published private(set) var ratings: [String: Int] = [:]
    private var types: [String: String] = [:]

    /// Fired on a genuine local rate/unrate so every tracking service can
    /// push. Lists, not single closures — see the note in WatchedStore.
    var onTrackerRate: [(_ metaID: String, _ type: String, _ rating: Int) -> Void] = []
    var onTrackerUnrate: [(_ metaID: String, _ type: String) -> Void] = []
    private var suppressChange = false

    /// The notes as last exchanged with the account, removed ones included.
    private var notes: [NTVSharedNote] = []
    /// Fired when the viewer rates or unrates here, for the account.
    var onSharedChange: (() -> Void)?
    var activeProfile: Int { profileID }

    /// Active profile scope. Profile 1 keeps the original (unsuffixed) key so
    /// existing ratings survive this change; other profiles get a namespace.
    ///
    /// Ratings used to be device-wide while Trakt sign-in can be PER-PROFILE, so
    /// a sync pulled profile A's Trakt ratings into the shared store and then
    /// pushed them into profile B's different Trakt account.
    private static let baseKey = "orivio.ratings.v1"
    /// Same key ProfileStore uses, read directly so the scope is right from
    /// LAUNCH. `setProfile` is only called from `ProfileStore.onSwitchLocal`,
    /// which fires on `setActive` — and `setActive` never runs at launch (the
    /// active id is restored straight from defaults, and it early-returns when
    /// the id is unchanged). Without this a device whose active profile is 3
    /// booted holding profile 1's ratings and pushed them to profile 3's Trakt
    /// account: exactly the leak the scoping was added to stop. TraktStore
    /// solves it the same way.
    private static let activeProfileKey = "orivio.profiles.active"
    private var profileID = UserDefaults.standard.object(forKey: activeProfileKey) as? Int ?? 1
    private var storageKey: String {
        profileID == 1 ? Self.baseKey : "\(Self.baseKey).p\(profileID)"
    }

    private var notesKey: String { Self.notesKey(profileID) }
    private static func notesKey(_ id: Int) -> String { "ntv.ratings.shared.v1.p\(id)" }

    init() { load() }

    /// Switch to another profile's ratings. The current profile is already
    /// persisted, so just re-point storage and reload.
    func setProfile(_ id: Int) {
        guard id != profileID else { return }
        profileID = id
        suppressChange = true
        ratings = [:]
        types = [:]
        notes = []
        load()
        suppressChange = false
    }

    func rating(for metaID: String) -> Int? { ratings[metaID] }

    /// Set (1…10) or clear (nil/0) the rating for a title.
    func setRating(_ value: Int?, for metaID: String, type: String) {
        if let value, (1...10).contains(value) {
            ratings[metaID] = value
            types[metaID] = type
            save()
            share(metaID, type: type, rating: value)
            if !suppressChange { for hook in onTrackerRate { hook(metaID, type, value) } }
        } else {
            ratings.removeValue(forKey: metaID)
            let t = types.removeValue(forKey: metaID) ?? type
            save()
            share(metaID, type: t, rating: 0)
            if !suppressChange { for hook in onTrackerUnrate { hook(metaID, t) } }
        }
    }

    func type(for metaID: String) -> String { types[metaID] ?? "movie" }

    /// Apply ratings pulled from Trakt without echoing back (additive: adds a
    /// rating only where none exists locally).
    func mergeRemote(_ remote: [(metaID: String, type: String, rating: Int)]) {
        suppressChange = true
        defer { suppressChange = false }
        var changed = false
        for r in remote where ratings[r.metaID] == nil {
            ratings[r.metaID] = r.rating
            types[r.metaID] = r.type
            changed = true
        }
        if changed { save() }
    }

    // MARK: - The viewer's other devices

    private static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    private func share(_ metaID: String, type: String, rating: Int) {
        guard let id = NTVSharedNote.id(metaID: metaID, type: type) else { return }
        // Later than what it replaces, even next to a device whose clock runs ahead.
        let previous = notes.first { $0.ids.contains(id) }?.at ?? 0
        notes = NTVSharedNote.merge(notes + [
            NTVSharedNote(ids: [id], rating: rating, type: type == "movie" ? "movie" : "series",
                          at: max(Self.now(), previous + 1))
        ])
        saveNotes()
        onSharedChange?()
    }

    /// Takes the account's notes in and returns what it should hold afterwards.
    func exchange(with remote: [NTVSharedNote]) -> [NTVSharedNote] {
        var known: [String: NTVSharedNote] = [:]
        for note in notes { for id in note.ids { known[id] = note } }
        // Notes from before the sharing carry no date; one that differs from
        // the last exchange came from Trakt or SIMKL since.
        let local = ratings.compactMap { metaID, rating -> NTVSharedNote? in
            let type = types[metaID] ?? "movie"
            guard let id = NTVSharedNote.id(metaID: metaID, type: type), known[id]?.rating != rating else { return nil }
            return NTVSharedNote(ids: [id], rating: rating, type: type == "movie" ? "movie" : "series",
                                 at: known[id].map { max(Self.now(), $0.at + 1) } ?? NTVSharedNote.undated)
        }
        let merged = NTVSharedNote.merge(notes + local + remote)
        apply(merged)
        if merged != notes {
            notes = merged
            saveNotes()
        }
        return merged
    }

    private func apply(_ merged: [NTVSharedNote]) {
        var rated: [(String, String, Int)] = []
        var unrated: [(String, String)] = []
        var changed = false
        for note in merged {
            let titles = note.ids.compactMap { id in NTVSharedNote.title(id: id).map { (id: id, title: $0) } }
            let here = titles.filter { entry in
                ratings[entry.title.metaID] != nil
                    && NTVSharedNote.id(metaID: entry.title.metaID, type: type(for: entry.title.metaID)) == entry.id
            }.map { $0.title.metaID }
            if note.rating == 0 {
                for metaID in here {
                    unrated.append((metaID, type(for: metaID)))
                    ratings.removeValue(forKey: metaID)
                    types.removeValue(forKey: metaID)
                    changed = true
                }
            } else if here.isEmpty {
                // One id is enough: the IMDb one, the one the pages use.
                guard let title = (titles.first { $0.id.hasPrefix("imdb:") } ?? titles.first)?.title,
                      ratings[title.metaID] == nil else { continue }
                ratings[title.metaID] = note.rating
                types[title.metaID] = title.type ?? note.type ?? "movie"
                changed = true
            } else {
                for metaID in here where ratings[metaID] != note.rating {
                    ratings[metaID] = note.rating
                    rated.append((metaID, type(for: metaID), note.rating))
                    changed = true
                }
            }
        }
        if changed { save() }
        // Connected services follow, or they would bring the old note back.
        for (metaID, type, rating) in rated { for hook in onTrackerRate { hook(metaID, type, rating) } }
        for (metaID, type) in unrated { for hook in onTrackerUnrate { hook(metaID, type) } }
    }

    private func saveNotes() {
        guard let data = try? JSONEncoder().encode(notes) else { return }
        UserDefaults.standard.set(data, forKey: notesKey)
    }

    /// Wipe every profile slot's ratings (account switch). No tracker hooks
    /// fire: this retires the previous user's data, it is not an un-rate.
    func clearAllProfiles() {
        suppressChange = true
        defer { suppressChange = false }
        UserDefaults.standard.removeObject(forKey: Self.baseKey)
        for id in 1...ProfileStore.maxProfiles { UserDefaults.standard.removeObject(forKey: Self.notesKey(id)) }
        notes = []
        for id in 2...ProfileStore.maxProfiles {
            UserDefaults.standard.removeObject(forKey: "\(Self.baseKey).p\(id)")
        }
        ratings = [:]
        types = [:]
    }

    func allForSync() -> [(metaID: String, type: String, rating: Int)] {
        ratings.map { ($0.key, types[$0.key] ?? "movie", $0.value) }
    }

    // MARK: - Persistence

    private struct Persisted: Codable { var ratings: [String: Int]; var types: [String: String] }

    private func load() {
        notes = UserDefaults.standard.data(forKey: notesKey)
            .flatMap { try? JSONDecoder().decode([NTVSharedNote].self, from: $0) } ?? []
        guard let data = UserDefaults.standard.data(forKey: storageKey) else { return }
        guard let p = try? JSONDecoder().decode(Persisted.self, from: data) else {
            UnreadableBlobGuard.preserve(data, key: storageKey)   // see ProgressStore
            return
        }
        ratings = p.ratings
        types = p.types
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Persisted(ratings: ratings, types: types)) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
