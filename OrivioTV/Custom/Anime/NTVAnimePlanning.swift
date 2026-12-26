import SwiftUI

/// The services an anime is streamed on, shown by their own logo.
enum NTVAnimePlatform: String, CaseIterable, Sendable {
    // In the order they are shown when a title is on several.
    case adn, crunchyroll, primeVideo, netflix, disney

    /// Nil for a service nTV has no logo for: better none than a wrong one.
    init?(site: String) {
        switch site {
        case "Crunchyroll": self = .crunchyroll
        case "ADN", "Animation Digital Network": self = .adn
        case "Amazon Prime Video", "Prime Video": self = .primeVideo
        case "Netflix": self = .netflix
        case "Disney Plus", "Disney+": self = .disney
        default: return nil
        }
    }
    var title: String {
        switch self {
        case .adn: return "ADN"
        case .crunchyroll: return "Crunchyroll"
        case .primeVideo: return "Prime Video"
        case .netflix: return "Netflix"
        case .disney: return "Disney+"
        }
    }
    var asset: String {
        switch self {
        case .adn: return "NTVPlatformADN"
        case .crunchyroll: return "NTVPlatformCrunchyroll"
        case .primeVideo: return "NTVPlatformPrimeVideo"
        case .netflix: return "NTVPlatformNetflix"
        case .disney: return "NTVPlatformDisney"
        }
    }
}

/// ADN's own public calendar: what comes out in France, at the French hour.
/// AniList does not know ADN. Only a date is sent, never a title or a list.
actor NTVAnimeFrenchSchedule {
    struct Release: Equatable, Sendable { let titles: [String]; let episode: Int; let date: Date }
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    static let shared = NTVAnimeFrenchSchedule()
    private let transport: Transport
    private var cache: [String: (Date, [Release])] = [:]

    init(transport: @escaping Transport = NTVAnimeFrenchSchedule.send) { self.transport = transport }

    /// The calendar with ADN's hours and logo. ADN not answering changes nothing else.
    static func feed(for request: NTVAnimeRequest, page: Int) async throws -> NTVAnimeFeed {
        switch request {
        case let .day(start, end), let .week(start, end):
            async let french = shared.releases(from: start, to: end)
            let feed = try await NTVAnimeService.shared.load(request, page: page)
            let hours = await french
            return NTVAnimeFeed(entries: NTVAnimePlanning.merged(feed.entries, hours), hasMore: feed.hasMore)
        case .season, .recent:
            return try await NTVAnimeService.shared.load(request, page: page)
        }
    }

    func releases(from start: Int, to end: Int) async -> [Release] {
        await withTaskGroup(of: [Release].self) { group in
            for date in Self.dates(from: start, to: end) { group.addTask { await self.releases(on: date) } }
            var all: [Release] = []
            for await part in group { all += part }
            return all
        }
    }

    /// A failure is kept ten minutes too: ADN down must not slow every visit.
    private func releases(on date: String) async -> [Release] {
        if let (saved, value) = cache[date], Date().timeIntervalSince(saved) < 600 { return value }
        guard let url = URL(string: "https://gw.api.animationdigitalnetwork.com/video/calendar?date=" + date) else { return [] }
        var request = URLRequest(url: url)
        request.setValue("fr", forHTTPHeaderField: "X-Target-Distribution")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var value: [Release] = []
        if let (data, response) = try? await transport(request), response.statusCode == 200 { value = Self.decode(data) }
        guard !Task.isCancelled else { return [] }
        cache = cache.filter { Date().timeIntervalSince($0.value.0) < 600 }
        cache[date] = (Date(), value)
        return value
    }

    /// The French calendar days the window covers, one per noon.
    static func dates(from start: Int, to end: Int) -> [String] {
        guard start > 0, end > start, end - start <= 8 * 86400 else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
        return stride(from: start + 43_200, to: max(end, start + 43_201), by: 86_400).map {
            let day = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double($0)))
            return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        }
    }

    static func decode(_ data: Data) -> [Release] {
        guard let body = try? JSONDecoder().decode(Body.self, from: data) else { return [] }
        let formatter = ISO8601DateFormatter()
        return (body.videos ?? []).prefix(1000).compactMap { video in
            // The same calendar also lists what ADN streams in other countries.
            guard video.languages?.contains(where: { $0 == "vostf" || $0 == "vf" }) == true,
                  let episode = video.shortNumber.flatMap({ Int($0) }), episode > 0,
                  let date = video.releaseDate.flatMap({ formatter.date(from: $0) }) else { return nil }
            let titles = [video.show?.title, video.show?.originalTitle].compactMap { $0 }.filter { !$0.isEmpty }
            return titles.isEmpty ? nil : Release(titles: titles, episode: episode, date: date)
        }
    }
    private struct Body: Decodable { let videos: [Video]? }
    private struct Video: Decodable {
        struct Show: Decodable { let title: String?; let originalTitle: String? }
        let shortNumber: String?
        let releaseDate: String?
        let languages: [String]?
        let show: Show?
    }

    private static let session = NTVAuthenticatedSession.make(timeout: 5)
    private static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await NTVBoundedResponse.data(for: request, session: session, maximumBytes: 4 << 20)
    }
}

/// One line of the calendar: an episode, or several out at the same minute.
struct NTVAnimeRelease: Identifiable, Equatable {
    let entry: NTVAnimeEntry
    let lastEpisode: Int?
    var id: String { entry.id }
    var media: NTVAnimeMedia { entry.media }
    var episodeLabel: String? {
        guard let first = entry.episode else { return media.episodesLabel }
        guard let lastEpisode, lastEpisode > first else { return "Épisode \(first)" }
        return "Épisodes \(first) à \(lastEpisode)"
    }
    var time: String {
        entry.airingAt?.formatted(.dateTime.locale(NTVAnimePlanning.french).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) ?? ""
    }
    var accessibilityLabel: String {
        var parts = [media.displayTitle]
        if let episode = entry.episode { parts.append("épisode \(episode)") }
        if entry.airingAt != nil { parts.append(time) }
        if !entry.platforms.isEmpty { parts.append("sur " + entry.platforms.map(\.title).joined(separator: " et ")) }
        return parts.joined(separator: ", ")
    }
}

enum NTVAnimePlanning {
    static let french = Locale(identifier: "fr_FR")

    /// In order of release, a whole season out at once being one line.
    static func releases(_ entries: [NTVAnimeEntry]) -> [NTVAnimeRelease] {
        var order: [String] = []
        var groups: [String: [NTVAnimeEntry]] = [:]
        for entry in entries {
            let key = "\(entry.media.id).\(Int(entry.airingAt?.timeIntervalSince1970 ?? 0))"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(entry)
        }
        var result: [(index: Int, date: Date, release: NTVAnimeRelease)] = []
        for (index, key) in order.enumerated() {
            let group = (groups[key] ?? []).sorted { ($0.episode ?? 0) < ($1.episode ?? 0) }
            guard let first = group.first else { continue }
            result.append((index, first.airingAt ?? .distantPast, NTVAnimeRelease(entry: first, lastEpisode: group.last?.episode)))
        }
        result.sort { $0.date == $1.date ? $0.index < $1.index : $0.date < $1.date }
        return result.map { $0.release }
    }

    /// The one to show first: the next to come out, else the day's first.
    static func featured(_ releases: [NTVAnimeRelease], now: Date) -> NTVAnimeRelease? {
        releases.first { ($0.entry.airingAt ?? .distantPast) > now } ?? releases.first
    }

    /// "dans 25 min", "dans 3 h", "demain". Nil when the day already says it.
    static func countdown(to date: Date, now: Date, calendar: Calendar = .current) -> String? {
        let seconds = date.timeIntervalSince(now)
        if seconds <= 0 { return "Sorti" }
        if seconds < 3600 { return "dans \(max(1, Int((seconds / 60).rounded(.up)))) min" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return "dans \(Int((seconds / 3600).rounded())) h"
        case 1: return "demain"
        default: return nil
        }
    }

    /// AniList's airings, those ADN streams taking its hour and its logo. The
    /// same episode, within a day and a half, and the same title; a title that
    /// only starts the same comes second, so a spin-off does not take the place.
    static func merged(_ entries: [NTVAnimeEntry], _ french: [NTVAnimeFrenchSchedule.Release]) -> [NTVAnimeEntry] {
        guard !french.isEmpty else { return entries }
        let known = entries.map { entry in
            [entry.media.title.romaji, entry.media.title.english, entry.media.title.native].compactMap { $0 }.map(titleKey)
        }
        let wanted = french.map { $0.titles.map(titleKey) }
        var found: [Int: Date] = [:]
        var placed = Set<Int>()
        for exact in [true, false] {
            for (index, release) in french.enumerated() where !placed.contains(index) {
                for (position, entry) in entries.enumerated() where found[position] == nil {
                    guard entry.episode == release.episode, let aired = entry.airingAt,
                          abs(aired.timeIntervalSince(release.date)) < 36 * 3600,
                          known[position].contains(where: { title in
                              wanted[index].contains { same(title, $0, exact: exact) }
                          }) else { continue }
                    found[position] = release.date
                    placed.insert(index)
                    break
                }
            }
        }
        guard !found.isEmpty else { return entries }
        return entries.enumerated().map { position, entry in
            guard let date = found[position] else { return entry }
            return NTVAnimeEntry(id: entry.id, media: entry.media, episode: entry.episode, airingAt: date, french: [.adn])
        }
    }

    /// Letters and digits only, long vowels written one way ("Gensô", "Gensou").
    static func titleKey(_ title: String) -> String {
        let plain = title.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX")).lowercased()
        return plain.filter { $0.isLetter || $0.isNumber }
            .replacingOccurrences(of: "ou", with: "o")
            .replacingOccurrences(of: "oo", with: "o")
            .replacingOccurrences(of: "uu", with: "u")
    }
    private static func same(_ a: String, _ b: String, exact: Bool) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        return exact ? a == b : min(a.count, b.count) >= 8 && (a.hasPrefix(b) || b.hasPrefix(a))
    }
}

struct NTVPlatformLogos: View {
    let platforms: [NTVAnimePlatform]
    let size: CGFloat
    var body: some View {
        HStack(spacing: 6) {
            ForEach(platforms.prefix(2), id: \.self) { platform in
                Image(platform.asset).resizable().frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(platforms.prefix(2).map(\.title).joined(separator: " et "))
    }
}

/// The selected release, above the day's posters.
struct NTVAnimeDayHero: View {
    let release: NTVAnimeRelease
    let now: Date
    let followed: Bool
    let onOpen: () -> Void
    let onFollow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 20) {
                Text(release.time).font(.system(size: 64, weight: .bold).monospacedDigit())
                if let date = release.entry.airingAt, let countdown = NTVAnimePlanning.countdown(to: date, now: now) {
                    Text(countdown).font(.system(size: 27, weight: .medium)).foregroundStyle(NTVDesign.textSecondary)
                }
                NTVPlatformLogos(platforms: release.entry.platforms, size: 38)
            }
            Text(release.media.displayTitle).font(.system(size: 48, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityIdentifier("ntv.anime.selected.title")
            Text(release.episodeLabel ?? " ").font(.system(size: 27, weight: .medium)).foregroundStyle(NTVDesign.textSecondary)
            HStack(spacing: 16) {
                Button("Voir la fiche", action: onOpen)
                    .accessibilityIdentifier("ntv.anime.selected.open")
                Button(followed ? "Retirer de ma liste" : "Ajouter à ma liste", action: onFollow)
                    .accessibilityIdentifier("ntv.anime.selected.follow")
            }
            .buttonStyle(NTVQuietPillButtonStyle())
            .padding(.top, 8)
        }
        .foregroundStyle(NTVDesign.textPrimary)
        .frame(maxWidth: 1100, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One release of the day: its hour above its poster.
struct NTVAnimeDayCard: View, Equatable {
    // The whole poster and its title fit under the top menu.
    static let width: CGFloat = 200
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.release == rhs.release && lhs.past == rhs.past }

    @Environment(\.isFocused) private var focused
    let release: NTVAnimeRelease
    let past: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(release.time).font(.system(size: 29, weight: .bold).monospacedDigit())
                if past { Text("Sorti").font(.system(size: 22)).foregroundStyle(NTVDesign.textSecondary) }
            }
            RemoteImage(url: release.media.artwork, maxDimension: 300)
                .frame(width: Self.width, height: 300)
                .overlay { Color.black.opacity(past && !focused ? 0.45 : 0) }
                .overlay(alignment: .bottomTrailing) {
                    NTVPlatformLogos(platforms: release.entry.platforms, size: 38).padding(12)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                // The same focus as every nTV poster: lifted, no white frame.
                .ntvFocusSurface(RoundedRectangle(cornerRadius: 16), focused, fill: NTVDesign.raised,
                                 shadow: 0.55, radius: 22, y: 12)
            Text(release.media.displayTitle).font(.system(size: 24, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(past && !focused ? NTVDesign.textSecondary : NTVDesign.textPrimary)
        .frame(width: Self.width, alignment: .leading)
        .scaleEffect(focused ? 1.06 : 1)
    }
}

/// Today's column is wider; the other days share what is left.
struct NTVAnimeWeekColumn: ViewModifier {
    let today: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if today { content.frame(width: 284) } else { content.frame(maxWidth: .infinity) }
    }
}

/// One release of the week: a small picture carrying its hour and title.
struct NTVAnimeWeekCard: View, Equatable {
    static let height: CGFloat = 190
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.release == rhs.release && lhs.past == rhs.past }

    @Environment(\.isFocused) private var focused
    let release: NTVAnimeRelease
    let past: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Color.clear.frame(maxWidth: .infinity).frame(height: Self.height)
            .overlay(alignment: .top) {
                RemoteImage(url: release.media.artwork, alignment: .top, maxDimension: 350)
                    .aspectRatio(2.0 / 3.0, contentMode: .fill)
            }
            .overlay {
                LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.55), .black.opacity(0.92)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay { Color.black.opacity(past && !focused ? 0.45 : 0) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(release.time).font(.system(size: 27, weight: .bold).monospacedDigit())
                    Text(release.media.displayTitle).font(.system(size: 21, weight: .medium))
                        .lineLimit(2, reservesSpace: true)
                }
                .foregroundStyle(past && !focused ? NTVDesign.textSecondary : NTVDesign.textPrimary)
                .padding(12)
            }
            .overlay(alignment: .topTrailing) {
                NTVPlatformLogos(platforms: release.entry.platforms, size: 34).padding(10)
            }
            .clipShape(shape)
            // Ninety small pictures side by side: a lift alone does not show.
            .overlay { shape.strokeBorder(NTVDesign.textPrimary.opacity(focused ? 1 : 0), lineWidth: 4) }
            .scaleEffect(focused ? 1.04 : 1)
    }
}
