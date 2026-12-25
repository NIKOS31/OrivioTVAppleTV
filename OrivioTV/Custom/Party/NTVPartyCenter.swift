import Combine
import Foundation

/// The watch party this Apple TV is in: who is there, what is playing, and
/// where everyone should be. The player reads it; it never touches the player.
@MainActor
final class NTVPartyCenter: ObservableObject {
    static let shared = NTVPartyCenter()

    enum Event: Equatable { case mediaChanged(NTVPartyMedia), notice(String) }

    @Published private(set) var party: NTVActiveParty?
    @Published private(set) var busy = false
    /// A title to open, for the root view.
    let openRequests = PassthroughSubject<NTVPartyMedia, Never>()
    private(set) var playback: NTVPartyPlayback?
    /// The player on screen, if any. Without one, notices go to the app's toast.
    var onEvent: ((Event) -> Void)?

    private weak var account: OrivioAccountManager?
    private weak var profiles: ProfileStore?
    private let urlSession = NTVAuthenticatedSession.make(timeout: 20)
    private var clock = NTVPartyClock()
    private var channel: NTVPartyChannel?
    private var tasks: [Task<Void, Never>] = []
    private var persistTask: Task<Void, Never>?
    private var presenceTask: Task<Void, Never>?
    private var localPresence: NTVPartyPresence?
    private var waitStartedAt: Date?
    private var resumedAt: Date?
    private var ignoredWaiting: Set<String> = []
    private var stalls: [String: Int] = [:]
    private var rejoining = false

    func configure(account: OrivioAccountManager, profiles: ProfileStore) {
        self.account = account
        self.profiles = profiles
    }

    /// Only with the owner's own base in the build.
    nonisolated static var isAvailable: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ntvPartyDemo") { return true }
        #endif
        return OrivioConfig.isConfigured
    }

    #if DEBUG
    /// Fixture for the screen captures: no account, no network.
    func showDemo() {
        let json = """
        {"party":{"id":"demo","code":"K7PQ4M","host_member_id":"a","host_only":false,"max_members":6,
        "media":{"type":"movie","meta_id":"ntv-player-test","meta_type":"movie","title":"Validation nTV"}},
        "members":[{"id":"a","display_name":"Alex"},{"id":"b","display_name":"Camille"}],"member_id":"a"}
        """
        guard party == nil, let answer = try? JSONDecoder().decode(NTVPartySnapshot.self, from: Data(json.utf8)) else { return }
        party = NTVActiveParty(answer)
        party?.presence = ["a": NTVPartyPresence(memberID: "a", status: .ready),
                           "b": NTVPartyPresence(memberID: "b", status: .loading)]
    }
    #endif

    var isSignedIn: Bool { account?.authState.isSignedIn == true }
    var nowMs: Int64 { clock.nowMs }

    // MARK: Actions

    /// Returns what went wrong, in words, or nil.
    func create(_ media: NTVPartyMedia) async -> String? {
        await start("watch_party_create", ["p_media": Self.object(media) ?? [:]])
    }

    func join(code: String) async -> String? {
        let code = NTVPartySync.normalize(code: code)
        guard code.count == NTVPartySync.codeLength else { return "Le code comporte 6 lettres ou chiffres." }
        return await start("watch_party_join", ["p_code": code])
    }

    func leave() {
        guard let party else { return }
        stop()
        Task { _ = try? await call("watch_party_leave", member(party)) }
    }

    func end() {
        guard let party, party.isHost else { return }
        Task {
            guard let answer = await snapshot("watch_party_end", member(party)), answer.error == nil else {
                announce(NTVPartySync.message(for: "network"))
                return
            }
            stop()
        }
    }

    /// The account left: the seat goes with it.
    func signedOut() { stop() }

    // MARK: From the player

    func publish(paused: Bool, positionMs: Int64, rate: Float, waiting: Bool = false) {
        guard let party, party.canControl else { return }
        let current = playback
        let next = makePlayback(party, paused: paused, positionMs: positionMs, rate: rate,
                                waiting: waiting, mediaKey: party.media.key)
        if let current, current.paused, !paused {
            resumedAt = Date()
            if current.waiting, !waiting { ignoredWaiting.formUnion(NTVPartySync.waitingIDs(party, ignored: [])) }
        }
        if !waiting { waitStartedAt = nil }
        playback = next
        if let payload = Self.object(next) { channel?.send("state", payload) }
        schedulePersist()
    }

    /// The host moved on to another title or episode.
    func publish(media: NTVPartyMedia) {
        guard let party, party.isHost, media.key != party.media.key else { return }
        self.party?.media = media
        forgetWaits()
        let next = makePlayback(party, paused: false, positionMs: 0, rate: 1, waiting: false, mediaKey: media.key)
        playback = next
        persistTask?.cancel()
        Task {
            var body = member(party)
            body["p_media"] = Self.object(media)
            body["p_playback"] = Self.object(next)
            if let answer = await snapshot("watch_party_update", body) { apply(answer) }
        }
    }

    func setStatus(_ status: NTVPartyStatus, mediaKey: String?) {
        guard let party else { return }
        let next = NTVPartyPresence(memberID: party.memberID, status: status, mediaKey: mediaKey)
        guard next != localPresence else { return }
        localPresence = next
        note(next)
        self.party?.presence[party.memberID] = next
        presenceTask?.cancel()
        presenceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let payload = Self.object(next) else { return }
            self?.channel?.send("status", payload)
        }
    }

    // MARK: Session

    private func start(_ rpc: String, _ body: [String: Any]) async -> String? {
        guard !busy else { return nil }
        guard isSignedIn else { return NTVPartySync.message(for: "sign_in") }
        busy = true
        defer { busy = false }
        let sentAt = NTVPartyClock.mark()
        guard let answer = await snapshot(rpc, body.merging(identity()) { $1 }) else {
            return NTVPartySync.message(for: "network")
        }
        if let error = answer.error { return NTVPartySync.message(for: error) }
        guard let party = NTVActiveParty(answer) else { return NTVPartySync.message(for: "network") }
        stop()
        clock = NTVPartyClock()
        if let time = answer.serverTimeMs { clock.addSample(serverMs: time, sentAt: sentAt) }
        begin(party, playback: answer.party?.playback)
        return nil
    }

    private func begin(_ party: NTVActiveParty, playback: NTVPartyPlayback?) {
        self.party = party
        self.playback = playback.flatMap { Self.matches($0, party.media) ? $0 : nil }
        let channel = NTVPartyChannel(partyID: party.id, memberID: party.memberID,
                                      token: { [weak self] in self?.account?.accessToken },
                                      refreshToken: { [weak self] in await self?.account?.refreshSession() ?? false })
        channel.onMessage = { [weak self] in self?.received($0, $1) }
        channel.onPresence = { [weak self] in self?.presenceChanged(joins: $0, leaves: $1) }
        channel.onConnected = { [weak self] in self?.connectionChanged($0) }
        self.channel = channel
        channel.open()
        tasks = [
            repeating(every: 120) { center in
                guard let party = center.party else { return }
                if let answer = await center.snapshot("watch_party_heartbeat", center.member(party)) { center.apply(answer) }
            },
            repeating(every: 0.5) { $0.coordinate() },
            Task { [weak self] in
                for _ in 0..<4 {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    guard !Task.isCancelled, let self else { return }
                    let sentAt = NTVPartyClock.mark()
                    guard let data = try? await self.call("watch_party_clock", [:]),
                          let time = Int64(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                    else { continue }
                    self.clock.addSample(serverMs: time, sentAt: sentAt)
                }
            }
        ]
    }

    private func repeating(every seconds: Double, _ body: @escaping (NTVPartyCenter) async -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await body(self)
            }
        }
    }

    private func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        persistTask?.cancel(); persistTask = nil
        presenceTask?.cancel(); presenceTask = nil
        channel?.close(); channel = nil
        localPresence = nil
        playback = nil
        resumedAt = nil
        forgetWaits()
        party = nil
    }

    private func forgetWaits() {
        ignoredWaiting = []
        stalls = [:]
        waitStartedAt = nil
    }

    private func finish(_ message: String) {
        stop()
        announce(message)
    }

    private func announce(_ message: String) {
        if let onEvent { onEvent(.notice(message)) } else { ToastCenter.shared.show(message, icon: "person.2") }
    }

    // MARK: From the others

    private func connectionChanged(_ connected: Bool) {
        guard var party else { return }
        party.connected = connected
        if !connected { party.presence = party.presence.filter { $0.key == party.memberID } }
        self.party = party
        guard connected else { return }
        if let own = Self.object(ownPresence(party)) {
            channel?.track(own)
            channel?.send("status", own)
        }
        if let playback, let payload = Self.object(playback) { channel?.send("state", payload) }
        channel?.send("state_request", ["member_id": party.memberID])
    }

    private func received(_ event: String, _ payload: [String: Any]) {
        guard let party else { return }
        switch event {
        case "state":
            if let candidate: NTVPartyPlayback = Self.decode(payload) { accept(candidate) }
        case "state_request":
            guard payload["member_id"] as? String != party.memberID else { return }
            if let own = Self.object(ownPresence(party)) { channel?.send("status", own) }
            if let playback, let state = Self.object(playback) { channel?.send("state", state) }
        case "status":
            guard let status: NTVPartyPresence = Self.decode(payload), status.memberID != party.memberID else { return }
            note(status)
            self.party?.presence[status.memberID] = status
        case "control":
            guard let hostOnly = payload["host_only"] as? Bool, hostOnly != party.hostOnly else { return }
            self.party?.hostOnly = hostOnly
            if !party.isHost {
                announce(hostOnly ? "Seul l’hôte contrôle la lecture" : "Tout le monde contrôle la lecture")
            }
        case "member_joined":
            let id = payload["member_id"] as? String
            Task {
                guard let answer = await snapshot("watch_party_heartbeat", member(party)) else { return }
                apply(answer)
                if id != party.memberID, let name = self.party?.name(id) { announce("\(name) a rejoint la watch party") }
            }
        case "member_left":
            left(payload["member_id"] as? String, reason: payload["reason"] as? String,
                 host: payload["host_member_id"] as? String)
        case "ended":
            finish(NTVPartySync.message(for: "party_ended"))
        case "media":
            guard let body = payload["media"] as? [String: Any], let media: NTVPartyMedia = Self.decode(body) else { return }
            apply(media, (payload["playback"] as? [String: Any]).flatMap { Self.decode($0) })
        default:
            break
        }
    }

    private func presenceChanged(joins: [String: [String: Any]], leaves: [String]) {
        guard var party else { return }
        let gone = leaves.filter { $0 != party.memberID }
        gone.forEach { party.presence[$0] = nil }
        for (key, meta) in joins where key != party.memberID && party.presence[key] == nil {
            var status: NTVPartyPresence = Self.decode(meta) ?? NTVPartyPresence(memberID: key)
            status.memberID = key
            if status.status == .ready { ignoredWaiting.remove(key) }
            party.presence[key] = status
        }
        self.party = party
        if !gone.isEmpty { channel?.send("state_request", ["member_id": party.memberID]) }
    }

    private func left(_ id: String?, reason: String?, host: String?) {
        guard let party, let id else { return }
        if id == party.memberID {
            if reason == "removed" { finish("Vous avez été retiré de la watch party") } else { rejoin(party) }
            return
        }
        let name = party.name(id)
        self.party?.members.removeAll { $0.id == id }
        self.party?.presence[id] = nil
        if let host { self.party?.hostMemberID = host }
        ignoredWaiting.remove(id)
        if let name { announce("\(name) a quitté la watch party") }
    }

    private func apply(_ answer: NTVPartySnapshot) {
        guard let party else { return }
        if answer.error == "not_member" { rejoin(party); return }
        if answer.error == "party_ended" { finish(NTVPartySync.message(for: "party_ended")); return }
        guard answer.error == nil, let info = answer.party, info.id == party.id else { return }
        let members = answer.members ?? party.members
        self.party?.members = members
        self.party?.hostMemberID = info.hostMemberID
        self.party?.hostOnly = info.hostOnly
        self.party?.maxMembers = info.maxMembers
        self.party?.presence = party.presence.filter { entry in members.contains { $0.id == entry.key } }
        apply(info.media, info.playback)
    }

    private func apply(_ media: NTVPartyMedia, _ playback: NTVPartyPlayback?) {
        guard let party else { return }
        let changed = media.key != party.media.key
        self.party?.media = media
        guard changed else {
            if let playback { accept(playback) }
            return
        }
        self.playback = playback.flatMap { Self.matches($0, media) ? $0 : nil }
        forgetWaits()
        onEvent?(.mediaChanged(media))
    }

    private func accept(_ candidate: NTVPartyPlayback) {
        guard let party, Self.matches(candidate, party.media),
              !party.hostOnly || candidate.memberID == party.hostMemberID,
              NTVPartySync.isNewer(candidate, than: playback) else { return }
        let current = playback
        if let current, current.paused, !candidate.paused {
            resumedAt = Date()
            if current.waiting { ignoredWaiting.formUnion(NTVPartySync.waitingIDs(party, ignored: [])) }
        }
        playback = candidate
        guard candidate.memberID != party.memberID, let name = party.name(candidate.memberID) else { return }
        if candidate.waiting {
            let late = NTVPartySync.waitingIDs(party, ignored: []).compactMap { party.name($0) }
            announce(late.isEmpty ? "En attente des autres" : "En attente de \(late.joined(separator: ", "))")
        } else if let current, !current.waiting, current.paused != candidate.paused {
            announce(candidate.paused ? "\(name) a mis en pause" : "\(name) a repris la lecture")
        }
    }

    // MARK: Waiting for each other

    /// One device at a time pauses the party while someone's version loads,
    /// and starts it again: at once when everyone is ready, or after 15 s.
    private func coordinate() {
        guard let party, party.connected, NTVPartySync.coordinatorID(party) == party.memberID else {
            waitStartedAt = nil
            return
        }
        guard let playback, Self.matches(playback, party.media) else { return }
        let tired = stalls.filter { $0.value >= NTVPartySync.maxStalls }.keys
        let waiting = NTVPartySync.waitingIDs(party, ignored: ignoredWaiting.union(tired))
        if !playback.paused {
            let settled = resumedAt.map { Date().timeIntervalSince($0) > 3 } ?? true
            guard !waiting.isEmpty, settled else { return }
            for id in waiting where party.presence[id]?.status == .buffering { stalls[id, default: 0] += 1 }
            publish(paused: true, positionMs: NTVPartySync.expectedMs(playback, nowMs: nowMs),
                    rate: playback.rate, waiting: true)
            waitStartedAt = Date()
        } else if playback.waiting {
            let started = waitStartedAt ?? Date()
            waitStartedAt = started
            guard waiting.isEmpty || Date().timeIntervalSince(started) > 15 else { return }
            ignoredWaiting.formUnion(waiting)
            publish(paused: false, positionMs: playback.positionMs, rate: playback.rate)
        }
    }

    private func note(_ status: NTVPartyPresence) {
        if status.status == .ready { ignoredWaiting.remove(status.memberID) }
        if status.status == .loading { stalls[status.memberID] = nil }
    }

    private func ownPresence(_ party: NTVActiveParty) -> NTVPartyPresence {
        localPresence ?? NTVPartyPresence(memberID: party.memberID)
    }

    private func makePlayback(_ party: NTVActiveParty, paused: Bool, positionMs: Int64, rate: Float,
                              waiting: Bool, mediaKey: String) -> NTVPartyPlayback {
        NTVPartyPlayback(seq: (playback?.seq ?? 0) + 1, memberID: party.memberID, paused: paused,
                         positionMs: max(positionMs, 0), rate: min(max(rate, 0.25), 4), at: nowMs,
                         mediaKey: mediaKey, waiting: waiting)
    }

    private func schedulePersist() {
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, let party = self.party, let playback = self.playback else { return }
            var body = self.member(party)
            body["p_playback"] = Self.object(playback)
            if let answer = await self.snapshot("watch_party_update", body) { self.apply(answer) }
        }
    }

    /// The server freed this seat (box asleep for too long): take one again.
    private func rejoin(_ party: NTVActiveParty) {
        guard !rejoining else { return }
        rejoining = true
        Task {
            defer { rejoining = false }
            var body = identity()
            body["p_code"] = party.code
            guard let answer = await snapshot("watch_party_join", body) else { return }
            guard self.party?.id == party.id else { return }
            guard answer.error == nil, let again = NTVActiveParty(answer) else {
                finish(NTVPartySync.message(for: answer.error ?? "party_ended"))
                return
            }
            if again.memberID == party.memberID {
                self.party?.members = again.members
                self.party?.hostMemberID = again.hostMemberID
            } else {
                stop()
                begin(again, playback: answer.party?.playback)
            }
        }
    }

    // MARK: The base

    private func member(_ party: NTVActiveParty) -> [String: Any] {
        ["p_party_id": party.id, "p_device_id": Self.deviceID]
    }

    private func identity() -> [String: Any] {
        let profile = profiles?.activeProfile
        let name = (profile?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var body: [String: Any] = ["p_device_id": Self.deviceID, "p_display_name": name.isEmpty ? "nTV" : String(name.prefix(40))]
        if let profile { body["p_profile_index"] = profile.id }
        return body
    }

    /// The same id the account sync already uses for this Apple TV.
    private static let deviceID: String = {
        let key = "orivio.sync.client.v1"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    private func snapshot(_ rpc: String, _ body: [String: Any]) async -> NTVPartySnapshot? {
        guard let data = try? await call(rpc, body) else { return nil }
        return try? JSONDecoder().decode(NTVPartySnapshot.self, from: data)
    }

    private func call(_ rpc: String, _ body: [String: Any]) async throws -> Data {
        do {
            return try await attempt(rpc, body)
        } catch URLError.userAuthenticationRequired {
            guard await account?.refreshSession() == true else { throw URLError(.userAuthenticationRequired) }
            return try await attempt(rpc, body)
        }
    }

    private func attempt(_ rpc: String, _ body: [String: Any]) async throws -> Data {
        guard let url = URL(string: OrivioConfig.supabaseURL.trimmingCharacters(in: ["/"]) + "/rest/v1/rpc/\(rpc)"),
              NTVAuthenticatedSession.permits(url), let token = account?.accessToken else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(OrivioConfig.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await urlSession.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw URLError(.userAuthenticationRequired) }
        guard (200..<300).contains(code) else { throw URLError(.badServerResponse) }
        return data
    }

    private static func matches(_ playback: NTVPartyPlayback, _ media: NTVPartyMedia) -> Bool {
        playback.mediaKey == nil || playback.mediaKey == media.key
    }

    private static func object<T: Encodable>(_ value: T) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func decode<T: Decodable>(_ payload: [String: Any]) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
