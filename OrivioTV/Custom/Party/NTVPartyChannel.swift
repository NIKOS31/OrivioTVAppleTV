import Foundation

/// One party's live channel on the base (Supabase Realtime, Phoenix protocol).
/// Reconnects by itself for as long as it is open.
@MainActor
final class NTVPartyChannel {
    var onMessage: (String, [String: Any]) -> Void = { _, _ in }
    var onPresence: (_ joins: [String: [String: Any]], _ leaves: [String]) -> Void = { _, _ in }
    var onConnected: (Bool) -> Void = { _ in }

    private let topic: String
    private let memberID: String
    private let token: () -> String?
    private let refreshToken: () async -> Bool
    private let session = NTVAuthenticatedSession.make(timeout: 60, lifetime: 24 * 3600)
    private var socket: URLSessionWebSocketTask?
    private var loop: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var ref = 0
    private var joinRef = ""
    private var joined = false
    private var sentToken: String?

    init(partyID: String, memberID: String, token: @escaping () -> String?, refreshToken: @escaping () async -> Bool) {
        topic = "realtime:watch-party:\(partyID)"
        self.memberID = memberID
        self.token = token
        self.refreshToken = refreshToken
    }

    /// The key in the address is the public client key; the member's own token
    /// only travels inside the encrypted channel.
    static func address(base: String, key: String) -> URL? {
        guard let http = URL(string: base), NTVAuthenticatedSession.permits(http),
              var parts = URLComponents(url: http, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "wss"
        parts.path = "/realtime/v1/websocket"
        parts.queryItems = [URLQueryItem(name: "apikey", value: key), URLQueryItem(name: "vsn", value: "1.0.0")]
        return parts.url
    }

    func open() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                guard let self else { return }
                if await self.runOnce() { failures = 0 } else { failures += 1 }
                if Task.isCancelled { return }
                // A refused join is most often an access token that ran out.
                if failures == 1 { _ = await self.refreshToken() }
                try? await Task.sleep(nanoseconds: UInt64(min(1 << min(failures, 4), 10)) * 1_000_000_000)
            }
        }
    }

    func close() {
        loop?.cancel(); loop = nil
        heartbeat?.cancel(); heartbeat = nil
        joined = false
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        session.invalidateAndCancel()
    }

    func send(_ event: String, _ payload: [String: Any]) {
        guard joined else { return }
        push("broadcast", ["type": "broadcast", "event": event, "payload": payload])
    }

    func track(_ payload: [String: Any]) {
        guard joined else { return }
        push("presence", ["type": "presence", "event": "track", "payload": payload])
    }

    /// One connection, from the join to its loss. True when it was accepted.
    private func runOnce() async -> Bool {
        guard let url = Self.address(base: OrivioConfig.supabaseURL, key: OrivioConfig.anonKey),
              let token = token() else { return false }
        let socket = session.webSocketTask(with: url)
        self.socket = socket
        socket.resume()
        sentToken = token
        ref += 1
        joinRef = String(ref)
        write(topic: topic, event: "phx_join", payload: [
            "config": ["broadcast": ["ack": false, "self": false], "presence": ["key": memberID, "enabled": true] as [String: Any],
                       "postgres_changes": [Any](), "private": true] as [String: Any],
            "access_token": token
        ], ref: joinRef)
        startHeartbeat()
        var accepted = false
        while !Task.isCancelled {
            guard let message = try? await socket.receive() else { break }
            guard case .string(let text) = message,
                  let frame = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
                  frame["topic"] as? String == topic, let event = frame["event"] as? String else { continue }
            let payload = frame["payload"] as? [String: Any] ?? [:]
            switch event {
            case "phx_reply" where frame["ref"] as? String == joinRef:
                guard payload["status"] as? String == "ok" else { break }
                accepted = true
                joined = true
                onConnected(true)
            case "broadcast":
                if let name = payload["event"] as? String { onMessage(name, payload["payload"] as? [String: Any] ?? [:]) }
            case "presence_state":
                onPresence(Self.metas(payload), [])
            case "presence_diff":
                let joins = Self.metas(payload["joins"] as? [String: Any] ?? [:])
                let leaves = (payload["leaves"] as? [String: Any] ?? [:]).keys.filter { joins[$0] == nil }
                onPresence(joins, Array(leaves))
            case "phx_error", "phx_close":
                socket.cancel(with: .goingAway, reason: nil)
            default:
                break
            }
            if event == "phx_reply", frame["ref"] as? String == joinRef, !accepted { break }
        }
        heartbeat?.cancel()
        socket.cancel(with: .goingAway, reason: nil)
        if joined {
            joined = false
            onConnected(false)
        }
        return accepted
    }

    private static func metas(_ entries: [String: Any]) -> [String: [String: Any]] {
        entries.compactMapValues { (($0 as? [String: Any])?["metas"] as? [[String: Any]])?.last }
    }

    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.ref += 1
                self.write(topic: "phoenix", event: "heartbeat", payload: [:], ref: String(self.ref))
                // The account renews its token about every hour; the channel is
                // closed by the server if it never hears about it.
                if let token = self.token(), token != self.sentToken {
                    self.sentToken = token
                    self.push("access_token", ["access_token": token])
                }
            }
        }
    }

    private func push(_ event: String, _ payload: [String: Any]) {
        ref += 1
        write(topic: topic, event: event, payload: payload, ref: String(ref))
    }

    private func write(topic: String, event: String, payload: [String: Any], ref: String) {
        let frame: [String: Any] = ["topic": topic, "event": event, "payload": payload, "ref": ref, "join_ref": joinRef]
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: frame),
              let text = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(text)) { _ in }
    }
}
