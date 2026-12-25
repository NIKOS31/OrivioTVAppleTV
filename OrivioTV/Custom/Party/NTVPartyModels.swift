import Foundation

/// The wire format shared with nTV on Fire TV and Windows. A party is about a
/// title, never about a file: everyone plays their own source, in their own
/// quality, and only the position and the play state travel.
struct NTVPartyMedia: Codable, Equatable {
    var type: String
    var metaID: String
    var metaType: String
    var videoID: String?
    var season: Int?
    var episode: Int?
    var title = ""
    var episodeTitle: String?
    var poster: String?
    var background: String?

    enum CodingKeys: String, CodingKey {
        case type, season, episode, title, poster, background
        case metaID = "meta_id", metaType = "meta_type", videoID = "video_id", episodeTitle = "episode_title"
    }

    var key: String { Self.key(type: metaType, id: metaID, season: season, episode: episode) }

    static func key(type: String, id: String, season: Int?, episode: Int?) -> String {
        [type.lowercased(), id, season.map(String.init) ?? "", episode.map(String.init) ?? ""].joined(separator: "|")
    }

    var displayTitle: String {
        guard let season, let episode else { return title }
        return "\(title), S\(season) É\(episode)"
    }

    /// Whether a title open here is the party's. Apps name the same film
    /// differently (IMDb here, TMDB there): across two kinds of id, the title decides.
    func isSameTitle(id: String, title: String, season: Int?, episode: Int?) -> Bool {
        guard season == self.season, episode == self.episode else { return false }
        if id == metaID { return true }
        func kind(_ id: String) -> String { id.hasPrefix("tt") ? "tt" : String(id.prefix { $0 != ":" }) }
        guard kind(id) != kind(metaID), !title.isEmpty else { return false }
        return title.compare(self.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}

extension NTVPartyMedia {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        metaID = try c.decode(String.self, forKey: .metaID)
        metaType = try c.decode(String.self, forKey: .metaType)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? metaType
        videoID = try c.decodeIfPresent(String.self, forKey: .videoID)
        season = try c.decodeIfPresent(Int.self, forKey: .season)
        episode = try c.decodeIfPresent(Int.self, forKey: .episode)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        episodeTitle = try c.decodeIfPresent(String.self, forKey: .episodeTitle)
        poster = try c.decodeIfPresent(String.self, forKey: .poster)
        background = try c.decodeIfPresent(String.self, forKey: .background)
    }
}

struct NTVPartyPlayback: Codable, Equatable {
    var seq: Int64
    var memberID: String?
    var paused: Bool
    var positionMs: Int64
    var rate: Float = 1
    var at: Int64
    var mediaKey: String?
    var waiting = false

    enum CodingKeys: String, CodingKey {
        case seq, paused, rate, at, waiting
        case memberID = "member_id", positionMs = "position_ms", mediaKey = "media_key"
    }

    init(seq: Int64, memberID: String?, paused: Bool, positionMs: Int64, rate: Float = 1, at: Int64,
         mediaKey: String?, waiting: Bool = false) {
        self.seq = seq; self.memberID = memberID; self.paused = paused; self.positionMs = positionMs
        self.rate = rate; self.at = at; self.mediaKey = mediaKey; self.waiting = waiting
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = try c.decode(Int64.self, forKey: .seq)
        memberID = try c.decodeIfPresent(String.self, forKey: .memberID)
        paused = try c.decode(Bool.self, forKey: .paused)
        positionMs = try c.decode(Int64.self, forKey: .positionMs)
        rate = try c.decodeIfPresent(Float.self, forKey: .rate) ?? 1
        at = try c.decode(Int64.self, forKey: .at)
        mediaKey = try c.decodeIfPresent(String.self, forKey: .mediaKey)
        waiting = try c.decodeIfPresent(Bool.self, forKey: .waiting) ?? false
    }
}

struct NTVPartyMember: Codable, Equatable, Identifiable {
    let id: String
    let displayName: String
    enum CodingKeys: String, CodingKey { case id, displayName = "display_name" }
}

enum NTVPartyStatus: String, Codable {
    case browsing, loading, buffering, ready, behind
}

struct NTVPartyPresence: Codable, Equatable {
    var memberID: String
    var status = NTVPartyStatus.browsing
    var mediaKey: String?
    var behindMs: Int64?

    enum CodingKeys: String, CodingKey {
        case status, memberID = "member_id", mediaKey = "media_key", behindMs = "behind_ms"
    }

    init(memberID: String, status: NTVPartyStatus = .browsing, mediaKey: String? = nil, behindMs: Int64? = nil) {
        self.memberID = memberID; self.status = status; self.mediaKey = mediaKey; self.behindMs = behindMs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        memberID = try c.decode(String.self, forKey: .memberID)
        status = (try? c.decodeIfPresent(NTVPartyStatus.self, forKey: .status)) ?? .browsing
        mediaKey = try c.decodeIfPresent(String.self, forKey: .mediaKey)
        behindMs = try c.decodeIfPresent(Int64.self, forKey: .behindMs)
    }
}

struct NTVPartySnapshot: Decodable {
    struct Info: Decodable {
        let id: String
        let code: String
        let hostMemberID: String?
        let hostOnly: Bool
        let media: NTVPartyMedia
        let playback: NTVPartyPlayback?
        let maxMembers: Int
        enum CodingKeys: String, CodingKey {
            case id, code, media, playback
            case hostMemberID = "host_member_id", hostOnly = "host_only", maxMembers = "max_members"
        }
    }
    let party: Info?
    let members: [NTVPartyMember]?
    let memberID: String?
    let serverTimeMs: Int64?
    let error: String?
    enum CodingKeys: String, CodingKey {
        case party, members, error, memberID = "member_id", serverTimeMs = "server_time_ms"
    }
}

/// The party this device is in.
struct NTVActiveParty: Equatable {
    let id: String
    let code: String
    let memberID: String
    var hostMemberID: String?
    var hostOnly: Bool
    var members: [NTVPartyMember]
    var presence: [String: NTVPartyPresence] = [:]
    var media: NTVPartyMedia
    var maxMembers: Int
    var connected = false

    var isHost: Bool { memberID == hostMemberID }
    var canControl: Bool { !hostOnly || isHost }
    var formattedCode: String { "\(code.prefix(3)) \(code.dropFirst(3))" }
    func name(_ id: String?) -> String? { members.first { $0.id == id }?.displayName }

    init?(_ snapshot: NTVPartySnapshot) {
        guard let info = snapshot.party, let memberID = snapshot.memberID else { return nil }
        id = info.id; code = info.code; self.memberID = memberID; hostMemberID = info.hostMemberID
        hostOnly = info.hostOnly; members = snapshot.members ?? []; media = info.media; maxMembers = info.maxMembers
    }
}

/// The rules of the common clock. Same numbers as on Fire TV and Windows: two
/// apps correcting differently would keep pulling each other around.
enum NTVPartySync {
    static let codeLength = 6
    static let nudgeStartMs: Int64 = 250
    static let nudgeStopMs: Int64 = 80
    static let seekThresholdMs: Int64 = 1_500
    static let pausedToleranceMs: Int64 = 500
    static let nudgeFactor: Float = 0.05
    /// A device that keeps stalling on a heavy version no longer stops
    /// everyone; it catches up instead.
    static let maxStalls = 3

    enum Correction: Equatable { case inSync, seek(Int64), nudge(Float) }

    static func expectedMs(_ playback: NTVPartyPlayback, nowMs: Int64, durationMs: Int64 = 0) -> Int64 {
        let elapsed = playback.paused ? 0 : Int64(Double(max(nowMs - playback.at, 0)) * Double(playback.rate))
        let position = max(playback.positionMs + elapsed, 0)
        return durationMs > 0 ? min(position, durationMs) : position
    }

    static func isNewer(_ candidate: NTVPartyPlayback, than current: NTVPartyPlayback?) -> Bool {
        guard let current else { return true }
        if candidate.seq != current.seq { return candidate.seq > current.seq }
        return (candidate.memberID ?? "") > (current.memberID ?? "")
    }

    static func correction(localMs: Int64, expectedMs: Int64, playback: NTVPartyPlayback, nudging: Bool) -> Correction {
        let drift = localMs - expectedMs
        if playback.paused { return abs(drift) > pausedToleranceMs ? .seek(expectedMs) : .inSync }
        if abs(drift) > seekThresholdMs { return .seek(expectedMs) }
        guard abs(drift) > (nudging ? nudgeStopMs : nudgeStartMs) else { return .inSync }
        return .nudge(playback.rate * (drift > 0 ? 1 - nudgeFactor : 1 + nudgeFactor))
    }

    /// One device decides when the party waits: the host, or the next one.
    static func coordinatorID(_ party: NTVActiveParty) -> String? {
        let online = Set(party.presence.keys).union([party.memberID])
        if let host = party.hostMemberID, online.contains(host) || party.hostOnly { return host }
        return party.members.first { online.contains($0.id) }?.id ?? party.memberID
    }

    static func waitingIDs(_ party: NTVActiveParty, ignored: Set<String>) -> [String] {
        party.presence.values.filter {
            $0.mediaKey == party.media.key && ($0.status == .loading || $0.status == .buffering)
                && !ignored.contains($0.memberID)
        }.map(\.memberID)
    }

    /// Without 0, 1, I and O, which are read wrong from a sofa.
    static func normalize(code: String) -> String {
        String(code.uppercased().filter { "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".contains($0) }.prefix(codeLength))
    }

    static func message(for error: String) -> String {
        switch error {
        case "party_not_found": return "Aucune watch party trouvée avec ce code."
        case "party_full": return "Cette watch party est complète."
        case "removed": return "Vous ne pouvez pas rejoindre cette watch party."
        case "party_ended": return "Cette watch party est terminée."
        case "sign_in": return "Connectez-vous à votre compte nTV pour regarder à plusieurs."
        default: return "Impossible de joindre la watch party. Vérifiez votre connexion."
        }
    }
}

/// The server's clock, from the quickest answer seen: two devices whose own
/// clocks disagree still agree on where the film is.
struct NTVPartyClock {
    private var offsetMs: Int64?
    private var bestTrip = Double.infinity

    private static var uptimeMs: Double { ProcessInfo.processInfo.systemUptime * 1000 }
    static func mark() -> Double { uptimeMs }

    var nowMs: Int64 {
        offsetMs.map { $0 + Int64(Self.uptimeMs) } ?? Int64(Date().timeIntervalSince1970 * 1000)
    }

    mutating func addSample(serverMs: Int64, sentAt: Double, receivedAt: Double = NTVPartyClock.mark()) {
        let trip = max(receivedAt - sentAt, 0)
        guard trip <= bestTrip else { return }
        bestTrip = trip
        offsetMs = serverMs + Int64(trip / 2) - Int64(receivedAt)
    }
}
