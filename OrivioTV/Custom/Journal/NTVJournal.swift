import Foundation

/// The clock time a title ends if it plays from now on: "22:41".
enum NTVEndTime {
    /// `nil` when under a minute is left, or for a length that is not a
    /// real one (live streams report no duration). `speed` is the playback
    /// rate: at 1.5× a film ends sooner.
    static func clock(remaining seconds: Double, speed: Double = 1, now: Date = Date(),
                      calendar: Calendar = .current) -> String? {
        let rate = speed.isFinite && speed > 0 ? speed : 1
        let left = seconds / rate
        guard left.isFinite, left >= 60, left < 24 * 3600 else { return nil }
        let parts = calendar.dateComponents([.hour, .minute], from: now.addingTimeInterval(left))
        guard let hour = parts.hour, let minute = parts.minute else { return nil }
        return String(format: "%02d:%02d", hour, minute)
    }

    static func label(remaining seconds: Double, speed: Double = 1, now: Date = Date(),
                      calendar: Calendar = .current) -> String? {
        clock(remaining: seconds, speed: speed, now: now, calendar: calendar).map { "Fin à \($0)" }
    }
}

/// The viewer's diary: what was finished, day by day, newest first.
enum NTVJournal {
    struct Entry: Identifiable, Hashable {
        let id: String
        let contentID: String
        let contentType: String
        /// The film or the show.
        let title: String
        /// "S2 · É4 · Le dernier train" for an episode, else nil.
        let detail: String?
        let time: String
    }

    struct Day: Identifiable, Hashable {
        let id: String
        let title: String
        let entries: [Entry]
    }

    /// What the page shows at most: the diary is for looking back over the
    /// last weeks, and a Trakt import can hold thousands of plays.
    static let limit = 300

    static func days(from items: [WatchedItem], names: [String: String], now: Date = Date(),
                     calendar: Calendar = .current, limit: Int = NTVJournal.limit) -> [Day] {
        // Imports without a date carry the epoch; they have no place in a diary.
        let dated = items.filter { $0.watchedAt > Date(timeIntervalSince1970: 946_684_800) && $0.watchedAt <= now.addingTimeInterval(3600) }
            .sorted { $0.watchedAt != $1.watchedAt ? $0.watchedAt > $1.watchedAt : $0.key < $1.key }
            .prefix(max(0, limit))
        var order: [Date] = []
        var byDay: [Date: [Entry]] = [:]
        for item in dated {
            let day = calendar.startOfDay(for: item.watchedAt)
            if byDay[day] == nil { order.append(day) }
            byDay[day, default: []].append(entry(item, names: names, calendar: calendar))
        }
        return order.map { day in
            Day(id: String(Int(day.timeIntervalSince1970)), title: dayTitle(day, now: now, calendar: calendar),
                entries: byDay[day] ?? [])
        }
    }

    static func entry(_ item: WatchedItem, names: [String: String], calendar: Calendar = .current) -> Entry {
        let parts = calendar.dateComponents([.hour, .minute], from: item.watchedAt)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        let stored = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = names[item.contentID].flatMap { $0.isEmpty ? nil : $0 }
        guard let season = item.season, let episode = item.episode else {
            return Entry(id: item.key, contentID: item.contentID, contentType: item.contentType,
                         title: name ?? (stored.isEmpty ? "Film" : stored), detail: nil, time: time)
        }
        // A mark made here stores the episode's own title; a Trakt import
        // stores the show's. The remembered show name tells them apart.
        var detail = "S\(season) · É\(episode)"
        if let name, !stored.isEmpty, stored != name { detail += " · " + stored }
        return Entry(id: item.key, contentID: item.contentID, contentType: item.contentType,
                     title: name ?? (stored.isEmpty ? "Série" : stored), detail: detail, time: time)
    }

    static func dayTitle(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        let gap = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: today).day ?? 0
        if gap == 0 { return "Aujourd’hui" }
        if gap == 1 { return "Hier" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        formatter.dateFormat = sameYear ? "EEEE d MMMM" : "EEEE d MMMM y"
        let text = formatter.string(from: day)
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// Film and show names by content id, per profile. An episode marked as seen
/// keeps the episode's own title, so the diary would otherwise say
/// « Le dernier train » without saying which show.
enum NTVJournalNames {
    static let limit = 4096

    private static func key(_ profile: Int) -> String {
        ProfileScopedDefaults.key("ntv.journal.names.v1", profile)
    }

    static func all(profile: Int = ProfileScopedDefaults.activeProfileID,
                    defaults: UserDefaults = .standard) -> [String: String] {
        defaults.dictionary(forKey: key(profile)) as? [String: String] ?? [:]
    }

    static func remember(id: String, name: String, profile: Int,
                         defaults: UserDefaults = .standard) {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !id.isEmpty, id.count <= 200, !clean.isEmpty else { return }
        var names = all(profile: profile, defaults: defaults)
        guard names[id] != clean else { return }
        if names[id] == nil, names.count >= limit { return }
        names[id] = clean
        defaults.set(names, forKey: key(profile))
    }
}

#if DEBUG
/// A diary for the UI tests: a film and a show over three days.
enum NTVJournalFixture {
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("-ntvJournalFixture") }

    static func items(now: Date = Date()) -> [WatchedItem] {
        let hour: TimeInterval = 3600
        return [
            WatchedItem(contentID: "tt-fixture-film", contentType: "movie", title: "Les Lumières du port",
                        season: nil, episode: nil, watchedAt: now.addingTimeInterval(-1 * hour)),
            WatchedItem(contentID: "tt-fixture-show", contentType: "series", title: "Le dernier train",
                        season: 1, episode: 4, watchedAt: now.addingTimeInterval(-26 * hour)),
            WatchedItem(contentID: "tt-fixture-show", contentType: "series", title: "La gare du nord",
                        season: 1, episode: 3, watchedAt: now.addingTimeInterval(-27 * hour)),
            WatchedItem(contentID: "tt-fixture-film-2", contentType: "movie", title: "Nuit blanche",
                        season: nil, episode: nil, watchedAt: now.addingTimeInterval(-72 * hour))
        ]
    }

    static let names = ["tt-fixture-show": "Les Rails", "tt-fixture-film": "Les Lumières du port"]
}
#endif
