import Foundation

struct OrivioLocalBackup: Codable {
    struct AddonState: Codable {
        let manifestURL: String
        let enabled: Bool
    }

    let version: Int
    let createdAt: Date
    let addons: [AddonState]
    let pluginRepositoryURLs: [String]
    let library: [SavedLibraryItem]
    let progress: [WatchProgress]
    let watched: [WatchedItem]
}

enum OrivioLocalBackupService {
    /// Format version this build writes and is able to read. Bump only with a
    /// reader that understands the older shape.
    static let currentVersion = 1

    @MainActor
    static func exportBackup(
        addonManager: AddonManager,
        plugins: PluginStore,
        library: LibraryStore,
        progress: ProgressStore,
        watched: WatchedStore
    ) -> String? {
        let backup = OrivioLocalBackup(
            version: currentVersion,
            createdAt: Date(),
            addons: addonManager.addons.filter { NTVExportPolicy.permitsPublicManifest($0.manifestURL) }.map {
                OrivioLocalBackup.AddonState(manifestURL: $0.manifestURL, enabled: $0.enabled)
            },
            // Repository URLs can carry private configuration. A portable
            // encrypted export requires its own key exchange; do not publish
            // these URLs in the existing plain JSON format.
            pluginRepositoryURLs: [],
            library: library.allForSync(),
            // streamURL is stripped: a resume link is routinely a debrid
            // "unrestricted" URL or otherwise carries the user's token, and the
            // backup is a plain-text document the user copies off the box —
            // while the export screen promises it holds no provider
            // credentials. Resume positions survive; only the link is dropped
            // (playback re-resolves a fresh one anyway).
            progress: progress.allForSync().map { row in
                var stripped = row
                stripped.streamURL = nil
                return stripped
            },
            watched: watched.allForSync()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(backup),
              let sanitized = try? NTVExportPolicy.sanitizedJSON(data) else { return nil }
        return String(data: sanitized, encoding: .utf8)
    }

    @MainActor
    static func importBackup(
        _ text: String,
        addonManager: AddonManager,
        plugins: PluginStore,
        library: LibraryStore,
        progress: ProgressStore,
        watched: WatchedStore
    ) async -> String {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = text.data(using: .utf8),
              let backup = try? decoder.decode(OrivioLocalBackup.self, from: data) else {
            return "Sauvegarde illisible."
        }
        // `version` was decoded and then ignored: a file written by a future
        // build imported "successfully" while silently dropping whatever it
        // added. Refuse it instead of half-restoring the user's data.
        guard backup.version > 0, backup.version <= currentVersion else {
            return "Cette sauvegarde vient d’une version plus récente. Mettez l’app à jour d’abord."
        }

        var addonInstalled = 0
        var addonFailed = 0
        for addon in backup.addons {
            do {
                try await addonManager.install(manifestURL: addon.manifestURL)
                if let installed = addonManager.addons.first(where: { $0.manifestURL == AddonManager.normalizeManifestURL(addon.manifestURL) }) {
                    addonManager.setEnabled(installed, addon.enabled)
                }
                addonInstalled += 1
            } catch {
                addonFailed += 1
            }
        }

        var pluginInstalled = 0
        for url in backup.pluginRepositoryURLs {
            await plugins.addRepository(url)
            pluginInstalled += 1
        }

        // One merge, not N adds: `add` fires the tracker hooks per item, and
        // each Trakt/SIMKL hook spawned its own health check plus watchlist
        // POST — hundreds of concurrent calls for a big backup, straight into
        // Trakt's 1 req/s POST limit. The merge is silent; the single local-
        // change ping below queues the account push, and the trackers' next
        // full sync batches whatever they are missing.
        library.importItems(backup.library)
        if !backup.library.isEmpty { library.onLocalChange?() }
        progress.importEntries(backup.progress)
        watched.importItems(backup.watched)

        var parts = [
            "Importé : " + NTVFrench.count(backup.library.count, "titre"),
            NTVFrench.count(backup.progress.count, "progression"),
            NTVFrench.count(backup.watched.count, "vu"),
            NTVFrench.count(addonInstalled, "addon"),
            NTVFrench.count(pluginInstalled, "dépôt de plugins", "dépôts de plugins")
        ]
        if addonFailed > 0 { parts.append(NTVFrench.count(addonFailed, "addon en échec", "addons en échec")) }
        return parts.joined(separator: " · ")
    }
}
