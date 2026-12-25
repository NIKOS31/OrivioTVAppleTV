import Foundation
import TVServices
import CryptoKit

/// Writes the Continue Watching list into the shared app-group container so
/// the Top Shelf extension can render it on the tvOS home screen. Called from
/// ProgressStore whenever progress persists — the snapshot is tiny (≤10
/// entries) and written off-main alongside the progress save itself.
///
/// Sideload caveat: if the signing tool strips the app-group entitlement,
/// `containerURL` is nil and this is a silent no-op — the app works, the
/// shelf falls back to the independent nTV brand image.
enum TopShelfExporter {
    /// App-only input. Private artwork origins are removed when exporting the
    /// shared NTVTopShelfSnapshot; the extension never receives these URLs.
    struct Entry: Codable {
        let id: String
        let type: String
        let title: String
        let subtitle: String?
        let imageURL: String?
        /// How far in, 0...1 — drawn as the bar across the bottom of the card.
        /// Optional so a snapshot written by an older build still decodes; it
        /// reads back as nil and the card simply has no bar.
        var progress: Double? = nil
    }

    /// Build the export entries on the caller's (main) side — cheap — so the
    /// disk write can happen on a background task with plain value data.
    static func entries(from progresses: [WatchProgress]) -> [Entry] {
        progresses.prefix(10).map { p in
            var subtitle: String?
            if let s = p.season, let e = p.episode {
                subtitle = "S\(s):E\(e)"
                if let t = EpisodeName.proper(p.episodeTitle, episode: e) { subtitle! += " · \(t)" }
            }
            return Entry(
                id: p.metaID,
                type: p.type,
                title: p.name,
                subtitle: subtitle,
                // The system continuation section uses portrait posters.
                imageURL: p.poster ?? p.background ?? p.episodeThumbnail,
                // `fraction` is already position/duration guarded against a
                // zero duration; clamp anyway because playbackProgress is
                // documented as 0...1 and a row restored from another device
                // can carry a position past its duration.
                progress: min(max(p.fraction, 0), 1)
            )
        }
    }

    /// The newest saved titles. More than the shelf shows: the ones already in
    /// « Continuer à regarder », or whose poster is not on disk, are left out later.
    static func entries(library items: [SavedLibraryItem]) -> [Entry] {
        items.filter { ["movie", "series"].contains($0.type) && $0.poster != nil }
            .sorted { $0.addedAt > $1.addedAt }
            .prefix(30)
            .map { Entry(id: $0.id, type: $0.type, title: $0.name, subtitle: nil, imageURL: $0.poster) }
    }

    /// A title shows once: the row that resumes it wins.
    static func library(_ library: [Entry], without continuing: [Entry]) -> [Entry] {
        let shown = Set(continuing.map { "\($0.type)#\($0.id)" })
        return library.filter { !shown.contains("\($0.type)#\($0.id)") }
    }

    /// Whether the profile whose data would be exported is PIN-locked.
    ///
    /// The Top Shelf draws on the tvOS home screen — OUTSIDE the app, before
    /// the "Who's watching?" gate ever appears. Exporting a locked profile's
    /// Continue Watching would put the titles, episode names and artwork that
    /// the PIN exists to hide in front of anyone who walks up to the TV, with
    /// no PIN asked for. Read straight from the profile blob rather than
    /// taking a ProfileStore dependency: this runs on the persist path, off
    /// the main actor, where the store isn't reachable.
    fileprivate static var profileScope: (id: Int, locked: Bool) {
        struct Row: Decodable { let id: Int; let pinEnabled: Bool? }
        let defaults = UserDefaults.standard
        let active = defaults.object(forKey: "orivio.profiles.active") as? Int ?? 1
        guard let data = defaults.data(forKey: "orivio.profiles.v1"),
              let rows = try? JSONDecoder().decode([Row].self, from: data)
        else { return (active, true) }
        guard let row = rows.first(where: { $0.id == active }) else { return (active, true) }
        return (active, row.pinEnabled ?? false)
    }

    /// Monotonic ticket for shelf writes, taken on the main actor at each
    /// call site so the ORDER the app decided on is the order the file sees.
    /// Three writers used to race unordered (the periodic persister, the
    /// profile-switch reload and the PIN refresh), and a profile switch could
    /// have the previous profile's queued write land last — its titles on the
    /// home screen under the new profile.
    @MainActor private static var sequence: UInt64 = 0
    @MainActor static func nextSequence() -> UInt64 {
        sequence += 1
        return sequence
    }

    /// Ordered write: a ticket older than the last one written is dropped.
    static func writeOrdered(_ entries: [Entry], sequence: UInt64, force: Bool = false) async {
        await TopShelfWriter.shared.write(entries, sequence: sequence, force: force)
    }

    /// The saved titles of `profile`, ordered like the progress rows.
    static func writeOrdered(library entries: [Entry], profile: Int, sequence: UInt64) async {
        await TopShelfWriter.shared.write(library: entries, profile: profile, sequence: sequence)
    }

}

/// Serialises Top Shelf snapshot writes and enforces their ticket order.
private actor TopShelfWriter {
    static let shared = TopShelfWriter()
    private var lastSequence: UInt64 = 0
    private var fingerprint: String?
    private var lastPublish = Date.distantPast

    private var progress: (profile: Int, entries: [TopShelfExporter.Entry])?
    private var library: (profile: Int, entries: [TopShelfExporter.Entry])?
    private var lastLibrarySequence: UInt64 = 0
    /// The newest publication wins: an older one still loading posters gives up.
    private var generation: UInt64 = 0

    func write(_ entries: [TopShelfExporter.Entry], sequence: UInt64, force: Bool) async {
        guard sequence > lastSequence else { return }
        lastSequence = sequence
        progress = (TopShelfExporter.profileScope.id, entries)
        await publish(force: force)
    }

    func write(library entries: [TopShelfExporter.Entry], profile: Int, sequence: UInt64) async {
        guard sequence > lastLibrarySequence else { return }
        lastLibrarySequence = sequence
        library = (profile, entries)
        // Rows of two profiles never meet: after a switch, the progress write
        // that follows it publishes both.
        guard let progress, progress.profile == profile,
              TopShelfExporter.profileScope.id == profile else { return }
        await publish(force: false)
    }

    private func publish(force: Bool) async {
        guard let entries = progress?.entries else { return }
        generation += 1
        let ticket = generation
        // No authorized shared container: retain the independent brand shelf.
        // No extra request or signing/account operation is attempted here.
        guard let file = AppGroupResolver.sharedFile("topshelf.json") else { return }
        let scope = TopShelfExporter.profileScope
        let input = scope.locked ? [] : Array(entries.prefix(10))
        let saved = scope.locked || library?.profile != scope.id ? []
            : TopShelfExporter.library(library?.entries ?? [], without: input)
        let identity = String(scope.id) + "#" + saved.map { "\($0.type)#\($0.id)#\($0.imageURL ?? "")" }.joined(separator: "|")
            + "##" + input.map { "\($0.type)#\($0.id)#\($0.title)#\($0.subtitle ?? "")#\($0.imageURL ?? "")" }.joined(separator: "|")
        let nextFingerprint = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        guard force || fingerprint != nextFingerprint || Date().timeIntervalSince(lastPublish) >= 20 else { return }
        let directory = file.deletingLastPathComponent()
        var exported: [NTVTopShelfSnapshot.Entry] = []
        for entry in input { exported.append(await export(entry, to: directory)) }
        var exportedLibrary: [NTVTopShelfSnapshot.Entry] = []
        for entry in saved where exportedLibrary.count < 10 {
            // A title whose poster was never displayed would show the nTV image: it waits.
            let row = await export(entry, to: directory)
            if row.imageFileName != nil { exportedLibrary.append(row) }
            guard ticket == generation else { return }
        }
        let current = TopShelfExporter.profileScope
        guard ticket == generation, current.id == scope.id, current.locked == scope.locked else { return }
        let snapshot = NTVTopShelfSnapshot(version: 1, writtenAt: Date(), profileID: scope.id, entries: exported,
                                           library: exportedLibrary)
        guard let data = try? JSONEncoder().encode(snapshot), data.count <= NTVTopShelfSnapshot.maximumBytes else { return }
        do { try data.write(to: file, options: .atomic) } catch { return }
        fingerprint = nextFingerprint; lastPublish = Date()
        let retained = Set((exported + exportedLibrary).compactMap(\.imageFileName))
        if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for old in files where NTVTopShelfSnapshot.safeArtworkName(old.lastPathComponent) && !retained.contains(old.lastPathComponent) {
                try? FileManager.default.removeItem(at: old)
            }
        }
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    /// Reuses decoded/disk artwork only. Top Shelf adds no network requests
    /// while the app navigates or plays a film.
    private func export(_ entry: TopShelfExporter.Entry, to directory: URL) async -> NTVTopShelfSnapshot.Entry {
        var imageFileName: String?
        if let source = entry.imageURL {
            let hash = SHA256.hash(data: Data((entry.id + "#" + source).utf8)).map { String(format: "%02x", $0) }.joined()
            let name = "topshelf-artwork-\(hash).jpg"
            let destination = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: destination.path) { imageFileName = name }
            else if let image = await ImageCache.shared.diskImage(for: source, budget: 600),
                    let data = image.jpegData(compressionQuality: 0.82), data.count <= 1024 * 1024 {
                try? data.write(to: destination, options: .atomic)
                if FileManager.default.fileExists(atPath: destination.path) { imageFileName = name }
            }
        }
        return .init(id: entry.id, type: entry.type, title: String(entry.title.prefix(160)),
            subtitle: entry.subtitle.map { String($0.prefix(80)) }, imageFileName: imageFileName,
            progress: entry.progress.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil })
    }
}
