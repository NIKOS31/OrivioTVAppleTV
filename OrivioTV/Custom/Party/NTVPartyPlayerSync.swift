import Foundation

/// Keeps the player on screen at the party's position: four times a second it
/// compares, and corrects as little as it can. The same loop as on Fire TV
/// and Windows.
@MainActor
final class NTVPartyPlayerSync {
    private let center = NTVPartyCenter.shared
    private var synced = false
    private var localKey: String?
    private var lastApplied: String?
    private var publishedInitial = false
    /// Paused alone, in a party only the host controls.
    private var held = false
    private var bufferingSince: Date?
    private var mismatchSince: Date?
    private var lastSeek = Date.distantPast
    private var lastCorrection = Date.distantPast
    private var nudge: Float?
    private var seekLeadMs: Int64 = 0
    private var measuringLead = false
    private var failedSeeks = 0

    func run(_ player: PlayerViewModel) async {
        center.onEvent = { [weak player] event in
            guard let player else { return }
            switch event {
            case .notice(let text): player.partyToast(text)
            case .mediaChanged(let media): Self.follow(media, in: player)
            }
        }
        player.onViewerSeek = { [weak self, weak player] target in
            guard let self, let player else { return }
            self.viewerSought(to: target, in: player)
        }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { break }
            tick(player)
        }
        leave(player)
    }

    private func tick(_ player: PlayerViewModel) {
        guard let party = center.party else {
            if synced || lastApplied != nil { forget(player) }
            return
        }
        let media = player.partyMedia
        let same = party.media.isSameTitle(id: media.metaID, title: media.title, season: media.season, episode: media.episode)
        // This screen moved on (next episode): the host takes the party along.
        if synced, !same, let localKey, localKey != media.key, party.isHost {
            self.localKey = media.key
            forget(player)
            center.publish(media: media)
            return
        }
        localKey = media.key
        synced = same
        let activity = player.partyActivity
        report(activity, key: same ? party.media.key : media.key)
        guard same, activity != .away, activity != .loading else {
            clearNudge(player)
            if activity == .away { lastApplied = nil }
            return
        }
        let positionMs = Int64(player.position * 1000)
        guard let playback = center.playback else {
            if party.isHost, !publishedInitial {
                publishedInitial = true
                center.publish(paused: !player.partyWantsPlaying, positionMs: positionMs, rate: player.playbackSpeed)
            }
            return
        }
        publishedInitial = true
        if held {
            clearNudge(player)
            guard player.partyWantsPlaying || party.canControl else { return }
            held = false
            lastApplied = nil
        }
        let expected = NTVPartySync.expectedMs(playback, nowMs: center.nowMs, durationMs: Int64(player.duration * 1000))
        let identity = "\(playback.seq)|\(playback.memberID ?? "")"
        if identity != lastApplied {
            let own = playback.memberID == party.memberID && lastApplied != nil
            lastApplied = identity
            apply(playback, own: own, drift: positionMs - expected, expected: expected, to: player)
            return
        }
        guard activity == .playing, !player.partyPositionUnsettled else {
            mismatchSince = nil
            return
        }
        if player.partyWantsPlaying == playback.paused {
            settleTransport(player, party: party, playback: playback, positionMs: positionMs)
            return
        }
        mismatchSince = nil
        if abs(player.playbackSpeed - playback.rate) > 0.01 {
            if party.canControl {
                center.publish(paused: playback.paused, positionMs: positionMs, rate: player.playbackSpeed)
            } else {
                player.partySetSpeed(playback.rate)
            }
            return
        }
        correct(player, playback: playback, positionMs: positionMs, expected: expected)
    }

    private func apply(_ playback: NTVPartyPlayback, own: Bool, drift: Int64, expected: Int64, to player: PlayerViewModel) {
        clearNudge(player)
        mismatchSince = nil
        failedSeeks = 0
        player.partySetPlaying(!playback.paused)
        player.partySetSpeed(playback.rate)
        if !own || playback.paused, abs(drift) > NTVPartySync.pausedToleranceMs {
            seek(player, to: expected, paused: playback.paused)
        }
        lastSeek = Date()
    }

    /// Play or pause changed here, by whatever button: the party follows, once
    /// it is clear it was not the engine catching its breath.
    private func settleTransport(_ player: PlayerViewModel, party: NTVActiveParty, playback: NTVPartyPlayback, positionMs: Int64) {
        guard let since = mismatchSince else { mismatchSince = Date(); return }
        guard Date().timeIntervalSince(since) > 0.4 else { return }
        mismatchSince = nil
        if party.canControl {
            center.publish(paused: !player.partyWantsPlaying, positionMs: positionMs, rate: playback.rate)
        } else if player.partyWantsPlaying {
            player.partySetPlaying(false)
            player.partyToast("Seul l’hôte contrôle la lecture")
        } else {
            held = true
            player.partyToast("En pause chez vous, la watch party continue")
        }
    }

    private func correct(_ player: PlayerViewModel, playback: NTVPartyPlayback, positionMs: Int64, expected: Int64) {
        let now = Date()
        guard now.timeIntervalSince(lastSeek) > 2.5, now.timeIntervalSince(lastCorrection) >= 0.5 else { return }
        lastCorrection = now
        let drift = positionMs - expected
        if measuringLead, !playback.paused {
            measuringLead = false
            // A seek costs this box a moment: aim that much further next time.
            if abs(drift) < 3_000 { seekLeadMs = min(max(seekLeadMs - drift, 0), 3_000) }
        }
        switch NTVPartySync.correction(localMs: positionMs, expectedMs: expected, playback: playback, nudging: nudge != nil) {
        case .inSync:
            clearNudge(player)
            failedSeeks = 0
        case .nudge(let rate):
            setNudge(rate, player)
        case .seek:
            // Some files only land on a distant key frame. Seeking again and
            // again would never play: speed up a little instead, and retry later.
            if failedSeeks >= 2, now.timeIntervalSince(lastSeek) < 20 {
                if !playback.paused { setNudge(playback.rate * (drift > 0 ? 1 - NTVPartySync.nudgeFactor : 1 + NTVPartySync.nudgeFactor), player) }
                return
            }
            // With Dolby Atmos a seek is the only tool, and it is heard.
            if !playback.paused, !player.partyCanNudge, abs(drift) < 3_000 { return }
            clearNudge(player)
            failedSeeks += 1
            seek(player, to: expected, paused: playback.paused)
        }
    }

    private func seek(_ player: PlayerViewModel, to expected: Int64, paused: Bool) {
        player.partySeek(toMs: paused ? expected : expected + seekLeadMs)
        measuringLead = !paused
        lastSeek = Date()
    }

    private func setNudge(_ rate: Float, _ player: PlayerViewModel) {
        guard player.partyCanNudge, nudge != rate else { return }
        nudge = rate
        player.partyNudge(rate)
    }

    private func clearNudge(_ player: PlayerViewModel) {
        guard nudge != nil else { return }
        nudge = nil
        player.partyNudge(player.playbackSpeed)
    }

    private func viewerSought(to seconds: Double, in player: PlayerViewModel) {
        guard synced, let party = center.party, let playback = center.playback, player.partyActivity != .loading else { return }
        guard party.canControl else {
            player.partyToast("Seul l’hôte contrôle la lecture")
            return
        }
        center.publish(paused: !player.partyWantsPlaying, positionMs: Int64(seconds * 1000), rate: playback.rate)
    }

    private func report(_ activity: PlayerViewModel.PartyActivity, key: String) {
        if activity != .buffering { bufferingSince = nil }
        let status: NTVPartyStatus
        switch activity {
        case .away: status = .browsing
        case .loading: status = .loading
        case .ended: status = .ready
        case .playing: status = held ? .behind : .ready
        case .buffering:
            let since = bufferingSince ?? Date()
            bufferingSince = since
            status = Date().timeIntervalSince(since) > 1 ? .buffering : .ready
        }
        center.setStatus(status, mediaKey: key)
    }

    /// Someone changed what is being watched. The next episode opens here with
    /// this box's own choice of version; another title is only announced.
    private static func follow(_ media: NTVPartyMedia, in player: PlayerViewModel) {
        let here = player.partyMedia
        guard !media.isSameTitle(id: here.metaID, title: here.title, season: here.season, episode: here.episode) else { return }
        if let season = media.season, let number = media.episode, media.metaID == here.metaID,
           let episode = player.displayMeta.episodes(season: season).first(where: { $0.episode == number }) {
            player.play(episode: episode)
        } else {
            player.partyToast("La watch party est passée à \(media.displayTitle)")
        }
    }

    private func forget(_ player: PlayerViewModel) {
        clearNudge(player)
        synced = false
        lastApplied = nil
        publishedInitial = false
        held = false
        mismatchSince = nil
        failedSeeks = 0
        seekLeadMs = 0
        measuringLead = false
    }

    private func leave(_ player: PlayerViewModel) {
        center.onEvent = nil
        player.onViewerSeek = nil
        clearNudge(player)
        guard let party = center.party else { return }
        let othersWatching = party.presence.values.contains {
            $0.memberID != party.memberID && $0.mediaKey == party.media.key && $0.status != .browsing
        }
        if synced, let playback = center.playback, !playback.paused, !othersWatching {
            center.publish(paused: true, positionMs: Int64(player.position * 1000), rate: playback.rate)
        }
        center.setStatus(.browsing, mediaKey: nil)
    }
}
