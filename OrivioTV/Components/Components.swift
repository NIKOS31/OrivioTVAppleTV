import SwiftUI
import UIKit
import CryptoKit
import ImageIO
import CoreImage

// MARK: - Image cache

/// Process-wide image cache with two layers:
///
/// * **Memory** (`NSCache`) — decoded pixels, instant re-show. `AsyncImage`
///   re-downloads and re-decodes every time its view is recreated (which the
///   home hero does on every focus move) — that was the backdrop flicker.
/// * **Disk** (`Caches/orivio-images`) — the original encoded bytes, so posters
///   and backdrops survive an app relaunch and don't have to be refetched.
///   LRU-trimmed to a byte budget on launch.
///
/// Memory lookups are synchronous; disk lookups are async (off the main
/// thread) and promote hits back into the memory layer.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache(directory: ImageCache.diskDirectory, session: ImageCache.downloadSession)

    /// Dedicated artwork session. The shared work pool below bounds transfers
    /// independently of host connection counts, including HTTP/2 multiplexing.
    static let downloadSession = URLSession(configuration: NTVArtworkTransfer.configuration())
    private let session: URLSession
    private let beforePersist: (@Sendable () async -> Void)?
    /// Purges invalidate old writes/decodes even when their asynchronous work
    /// completes afterwards. Requests in the new epoch never share old work.
    private let cacheEpoch = Atomic<UUID>(wrappedValue: UUID())

    private let memory = NSCache<NSString, UIImage>()
    /// All sharp and blurred still-image preparations share this window.
    /// UIImage is built off-main, then only read by its consumers.
    private struct PreparedArtwork: @unchecked Sendable { let image: UIImage? }
    /// A slot covers disk/network bytes THROUGH preparation and persistence,
    /// but delivers the prepared pixels before the disk write completes.
    /// A fast disk cannot fill an unbounded queue with full encoded bodies.
    private let loads: NTVSharedWorkPool<PreparedArtwork>
    private let diskReads = NTVSharedWorkPool<Data?>(limit: PerformanceProfile.artworkDownloads)
    private let preparations = NTVSharedWorkPool<PreparedArtwork>(limit: PerformanceProfile.artworkPreparations)
    /// CONCURRENT and user-initiated. As a serial `.utility` queue this made
    /// the best-cached path the slowest one: every newly visible poster queued
    /// behind every other one, single file, at background priority, while the
    /// network path hopped to `.userInitiated` and overtook it. A screenful of
    /// already-cached art cost hundreds of milliseconds of placeholders over
    /// bytes sitting on local disk.
    ///
    /// Writes are atomic and serialize with clear/trim through barriers. Reads
    /// use their own bounded file handles; an already-open handle can finish
    /// safely when its pathname is replaced or removed.
    private let ioQueue = DispatchQueue(label: "orivio.imagecache.io",
                                        qos: .userInitiated, attributes: .concurrent)
    private let fm = FileManager.default
    private let diskURL: URL
    private let diskBudget = 512 * 1024 * 1024   // ~512 MB of encoded images
    private var memoryWarningObserver: NSObjectProtocol?

    /// Injectable cache/session let tests exercise the actual production path
    /// without touching the app's normal cache or any personal provider.
    init(directory: URL, session: URLSession, loadLimit: Int = PerformanceProfile.artworkDownloads,
         beforePersist: (@Sendable () async -> Void)? = nil) {
        self.session = session
        self.beforePersist = beforePersist
        loads = NTVSharedWorkPool(limit: loadLimit)
        // Sized to the hardware: the Apple TV HD has 2 GB total — a 256 MB
        // decoded-pixel cache there gets the app jetsammed.
        memory.countLimit = PerformanceProfile.imageCacheCount
        memory.totalCostLimit = PerformanceProfile.imageCacheBytes
        diskURL = directory
        try? fm.createDirectory(at: diskURL, withIntermediateDirectories: true)
        // The LRU trim walks every cached file's attributes under a BARRIER —
        // thousands of files on a full 512 MB cache — and it used to run at
        // launch, exactly when the first screenful of posters is trying to
        // read from this same queue. Deferred past first paint; a trim is
        // housekeeping, and a cache a little over budget for ten seconds
        // costs nothing.
        ioQueue.asyncAfter(deadline: .now() + 10) { [weak self] in self?.trimDisk() }
        // Under real memory pressure, decoded pixels are the cheapest thing to
        // give back (they re-decode from disk on demand) — dropping them here
        // is what keeps tvOS from jetsamming the whole app instead.
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main
        ) { [weak self] _ in self?.memory.removeAllObjects() }
    }

    deinit {
        if let memoryWarningObserver { NotificationCenter.default.removeObserver(memoryWarningObserver) }
    }

    /// Kind, size and a URL digest have separate fields. A URL containing
    /// '#340' or '#blur60' cannot impersonate another rendition's cache key.
    static func artworkKey(_ url: String, budget: CGFloat?, kind: String = "sharp") -> String {
        let digest: String
        if let cached = urlDigests.object(forKey: url as NSString) { digest = cached as String }
        else {
            digest = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
            urlDigests.setObject(digest as NSString, forKey: url as NSString, cost: url.utf8.count + 64)
        }
        return "ntv-art:\(kind):\(budget.map { String(describing: $0) } ?? "display"):\(digest)"
    }

    /// Focus changes rebuild view descriptions. Rehashing long image URLs on
    /// the main thread every pass adds work while the underlying art is cached.
    /// NSCache is thread-safe; this memory-only cache has no disk export.
    private static let urlDigests: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 512
        cache.totalCostLimit = 256 << 10
        return cache
    }()

    var loadActivity: (running: Int, queued: Int, waiters: Int) {
        get async { await loads.activity }
    }

    /// Decode `data` off the render path, downsampled (via ImageIO) to
    /// `budget` pixels on the longest side when the source is larger.
    ///
    /// Callers that know their rendered size pass a tight budget (a poster
    /// card never needs a 2000×3000 "original" — decoding it full-size costs
    /// ~24 MB where ~3 MB carries the identical rendered pixels). With no
    /// budget the device framebuffer cap applies (1920 on the 1080p HD, 3840
    /// on 4K devices) — beyond the framebuffer there is nothing more to show,
    /// so every path stays pixel-identical.
    static func decodeDownsampled(_ data: Data, budget: CGFloat? = nil) -> UIImage? {
        let maxDim = min(budget ?? .greatestFiniteMagnitude,
                         PerformanceProfile.maxImagePixelSize)
        guard maxDim.isFinite, maxDim >= 1,
              let src = CGImageSourceCreateWithData(data as CFData,
                        [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,   // decode now, off-main
            kCGImageSourceThumbnailMaxPixelSize: maxDim
        ]
        // A failed bounded decode stays a placeholder. A full-resolution
        // fallback would discard the memory limit this path exists to enforce.
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    func preparedImage(_ data: Data, budget: CGFloat?, memoryKey: String) async throws -> UIImage? {
        guard data.count <= NTVArtworkTransfer.maximumBytes else { throw NTVBoundedResponse.Failure.tooLarge }
        return try await prepare(memoryKey: memoryKey) { Self.decodeDownsampled(data, budget: budget) }
    }

    func loadImage(for key: String, budget: CGFloat?, memoryKey: String) async throws -> UIImage? {
        try await loadArtwork(for: key, memoryKey: memoryKey) { Self.decodeDownsampled($0, budget: budget) }
    }

    private func loadArtwork(for key: String, memoryKey: String,
                             decode: @escaping @Sendable (Data) -> UIImage?) async throws -> UIImage? {
        try Task.checkCancellation()
        guard let url = URL(string: key), NTVArtworkTransfer.permits(url) else { throw URLError(.unsupportedURL) }
        let epoch = cacheEpoch.wrappedValue
        if let hit = image(for: memoryKey) { return hit }
        let loaded = try await loads.valueBeforeFinishing(for: "\(epoch):\(memoryKey)") { [self] deliver in
            if let hit = image(for: memoryKey) { return PreparedArtwork(image: hit) }
            if let cached = await diskData(for: key) {
                try Task.checkCancellation()
                let cachedImage = try await prepare(memoryKey: memoryKey, epoch: epoch) { decode(cached) }
                if let prepared = cachedImage {
                    return PreparedArtwork(image: prepared)
                }
                // Invalid old bytes must not leave this URL stuck on a
                // placeholder forever. A fresh response gets one attempt.
            }
            try Task.checkCancellation()
            let data = try await download(url)
            let prepared = try await prepare(memoryKey: memoryKey, epoch: epoch) { decode(data) }
            try Task.checkCancellation()
            let result = PreparedArtwork(image: prepared)
            if prepared != nil {
                // UI waiters resume now. The SAME work slot continues to own
                // the encoded bytes until persistence ends, preserving the
                // memory bound instead of spawning detached writes per image.
                await deliver(result)
                await persist(data, for: key, epoch: epoch)
            }
            return result
        }
        return loaded.image
    }

    private func prepare(memoryKey: String, epoch requestedEpoch: UUID? = nil,
                         _ work: @escaping @Sendable () -> UIImage?) async throws -> UIImage? {
        try Task.checkCancellation()
        let epoch = requestedEpoch ?? cacheEpoch.wrappedValue
        if let hit = image(for: memoryKey) { return hit }
        let result = try await preparations.value(for: "\(epoch):\(memoryKey)") { [self] in
            if let hit = image(for: memoryKey) { return PreparedArtwork(image: hit) }
            let task = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                let prepared = autoreleasepool { PreparedArtwork(image: work()) }
                try Task.checkCancellation()
                return prepared
            }
            let prepared = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            try Task.checkCancellation()
            if let image = prepared.image {
                cacheEpoch.mutate { current in
                    if current == epoch { insertMemory(image, for: memoryKey) }
                }
            }
            return prepared
        }
        return result.image
    }

    /// Synchronous memory-only lookup.
    func image(for key: String) -> UIImage? { memory.object(forKey: key as NSString) }

    /// Off-main disk lookup. On a hit the image is promoted back into memory
    /// (under `memoryKey`, which carries the decode-budget bucket) and its
    /// file's mtime is touched so it survives LRU trimming. Disk always stores
    /// the original encoded bytes keyed by URL — one file serves every size.
    func diskImage(for key: String, budget: CGFloat? = nil, memoryKey: String? = nil) async -> UIImage? {
        let rendition = memoryKey ?? Self.artworkKey(key, budget: budget)
        let epoch = cacheEpoch.wrappedValue
        let result = try? await loads.value(for: "disk:\(epoch):" + rendition) { [self] in
            guard let data = await diskData(for: key) else { return PreparedArtwork(image: nil) }
            return PreparedArtwork(image: try await prepare(memoryKey: rendition, epoch: epoch) {
                Self.decodeDownsampled(data, budget: budget)
            })
        }
        return result?.image
    }

    /// Store in memory now and persist the encoded bytes to disk in the
    /// background. Pass the original downloaded `data` to avoid re-encoding.
    /// `memoryKey` (when given) carries the decode-budget bucket; disk is
    /// always keyed by the plain URL.
    func insert(_ image: UIImage, for key: String, data: Data? = nil, memoryKey: String? = nil) {
        let epoch = cacheEpoch.wrappedValue
        cacheEpoch.mutate { current in
            if current == epoch { insertMemory(image, for: memoryKey ?? key) }
        }
        let payload = data ?? image.jpegData(compressionQuality: 0.9)
        guard let payload else { return }
        let fileURL = fileURL(for: key)
        ioQueue.async { [self] in
            if cacheEpoch.wrappedValue == epoch { writeCacheFile(payload, to: fileURL) }
        }
    }

    /// Raw encoded bytes from the disk layer, no decode — for consumers that
    /// decode themselves (the animated collection GIFs). Touches the file's
    /// mtime so a GIF in active rotation survives LRU trimming.
    func diskData(for key: String) async -> Data? {
        let fileURL = fileURL(for: key)
        let epoch = cacheEpoch.wrappedValue
        return try? await diskReads.value(for: "\(epoch):\(key)") { [self] in
            let task = Task.detached(priority: .userInitiated) { try NTVArtworkTransfer.fileData(from: fileURL) }
            let data: Data
            do {
                data = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: { task.cancel() }
            } catch is CancellationError { throw CancellationError() }
              catch { return nil }
            try Task.checkCancellation()
            ioQueue.async { [weak self] in
                try? self?.fm.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
            }
            return data
        }
    }

    /// Persist encoded bytes with no decoded image attached (same disk layer
    /// and LRU budget as artwork).
    func insertData(_ data: Data, for key: String) {
        guard data.count <= NTVArtworkTransfer.maximumBytes else { return }
        let fileURL = fileURL(for: key)
        let epoch = cacheEpoch.wrappedValue
        ioQueue.async { [self] in
            if cacheEpoch.wrappedValue == epoch { writeCacheFile(data, to: fileURL) }
        }
    }

    private func persist(_ data: Data, for key: String, epoch: UUID) async {
        // A test can hold the real persistence path here while asserting that
        // the decoded image has already reached its actual loadImage caller.
        await beforePersist?()
        guard !Task.isCancelled else { return }
        let fileURL = fileURL(for: key)
        await withCheckedContinuation { continuation in
            ioQueue.async {
                if self.cacheEpoch.wrappedValue == epoch { self.writeCacheFile(data, to: fileURL) }
                continuation.resume()
            }
        }
    }

    /// Where the disk layer lives, derived the same way `init` does so callers
    /// can measure/clear it without reaching into the singleton. "Clear cache"
    /// needs it because this directory is a SIBLING of `Caches/OrivioCache`,
    /// not a child — so the About screen neither counted nor deleted it while
    /// its subtitle promised cached images were included, and up to 512 MB of
    /// artwork survived every clear.
    static var diskDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("orivio-images", isDirectory: true)
    }

    /// Drop every cached image: decoded pixels AND the encoded bytes on disk.
    /// Backs Settings → "Clear cache" (see `DiagnosticsService.clearCaches`).
    ///
    /// The deletion runs ON `ioQueue` so it serializes with pending writes: a
    /// store already writing lands first and is deleted; old-generation writes
    /// queued after the purge are discarded. New requests use the recreated
    /// directory. It is `sync` so the caller can
    /// re-measure the cache immediately and see the freed bytes — call it OFF
    /// the main thread (the one caller, "Clear cache", already does).
    func clearDisk() {
        memory.removeAllObjects()
        // An in-flight prefetch would otherwise refill the cache we were just
        // asked to empty. Hopped to the main actor because that is where
        // `prefetch(urls:)` writes this property from.
        Task { @MainActor [weak self] in
            self?.prefetchTask?.cancel()
            self?.warmTask?.cancel()
        }
        // `.barrier` now that the queue is concurrent: this is the one operation
        // that must not run alongside a read or a write, since it deletes the
        // directory both of them are using.
        ioQueue.sync(flags: .barrier) {
            cacheEpoch.mutate { epoch in
                epoch = UUID()
                memory.removeAllObjects()
            }
            try? fm.removeItem(at: diskURL)
            try? fm.createDirectory(at: diskURL, withIntermediateDirectories: true)
        }
    }

    /// One download per URL, however many callers want it.
    ///
    /// The same poster routinely appears in two rows, and the prefetch may
    /// already be fetching it — each of those was a separate round trip. Uses an
    /// unstructured task deliberately, so one caller cancelling (a cell
    /// scrolling away) does not cancel the fetch the others are waiting on.
    private let downloads = NTVSharedWorkPool<Data>(limit: PerformanceProfile.artworkDownloads)

    func download(_ url: URL, background: Bool = false) async throws -> Data {
        try await downloads.value(for: url.absoluteString, priority: background ? .background : .visible) {
            try await NTVArtworkTransfer.data(from: url, session: self.session)
        }
    }

    /// Write one cached image body, recreating the cache directory if it has
    /// gone missing. Without the retry, anything that deletes the directory
    /// (Settings → "Clear cache", or tvOS reclaiming Caches/ under pressure)
    /// left every subsequent write failing silently — the disk layer was dead
    /// until the next launch and every poster came off the network again.
    private func writeCacheFile(_ data: Data, to fileURL: URL) {
        guard data.count <= NTVArtworkTransfer.maximumBytes else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            try? fm.createDirectory(at: diskURL, withIntermediateDirectories: true)
            try? data.write(to: fileURL, options: .atomic)
        }
        // Re-arm the LRU trim after enough new bytes. It used to run exactly
        // once per launch (10s in), so a long browsing session could push the
        // store well past its 512 MB budget with no trim until next launch —
        // and an oversized Caches directory is what invites tvOS to purge the
        // WHOLE directory under pressure. Atomic: writes run on the
        // CONCURRENT ioQueue, so a plain counter would race.
        var shouldTrim = false
        bytesWrittenSinceTrim.mutate { count in
            count += data.count
            if count >= Self.trimRearmBytes { count = 0; shouldTrim = true }
        }
        if shouldTrim {
            trimDisk()
        }
    }

    /// Bytes written between trims (~one trim per 64 MB of fresh artwork —
    /// rare enough that the barrier walk stays negligible).
    private let bytesWrittenSinceTrim = Atomic<Int>(wrappedValue: 0)
    private static let trimRearmBytes = 64 << 20

    /// Release every decoded image held in RAM.
    ///
    /// Invisible: anything still on screen re-decodes from the disk layer,
    /// which is the whole reason that layer exists. Called when playback
    /// starts, because the player's peak is the app's peak — a read-ahead
    /// buffer (up to 400 MB on a 3 GB box), the decoder, and the Metal
    /// surfaces all arrive at once, and until now a browsing session's worth
    /// of decoded posters (up to 160 MB) was still being held underneath it.
    /// tvOS does not reliably deliver a memory warning before jetsam on a
    /// spike that fast, so waiting for one is not a strategy.
    func dropDecoded() {
        memory.removeAllObjects()
        Task { @MainActor [weak self] in
            self?.prefetchTask?.cancel()
            self?.warmTask?.cancel()
        }
    }

    private func insertMemory(_ image: UIImage, for key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale) * 4
        memory.setObject(image, forKey: key as NSString, cost: cost)
    }

    private func fileURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return diskURL.appendingPathComponent(name)
    }

    /// Warm the cache for images that will be needed soon (posters in rows
    /// below the fold). DISK-ONLY: persists the encoded bytes so the first real
    /// display is a disk hit (no network round-trip), and stops there.
    ///
    /// It deliberately does NOT decode or populate memory. The old version
    /// decoded each prefetched image at the full device cap (1920px on the HD —
    /// ~9 MB decoded for a poster drawn at ~330px) and inserted it under the
    /// PLAIN url key, but the display path (`RemoteImage`) only ever reads under
    /// a budget-bucketed key (`url#<budget>`). So every prefetch decode was both
    /// far too large AND stored under a key nothing reads — it just churned CPU
    /// and RAM (a real jetsam risk on the 2 GB box when a Home load prefetched
    /// 100+ posters) before being evicted, for zero display benefit. The display
    /// path decodes from this disk cache at its own tight per-card budget.
    /// The one live prefetch pass. Each Home reload used to spawn ANOTHER
    /// uncancellable detached task — N reloads stacked N endless download
    /// loops that kept running during playback.
    @MainActor private var prefetchTask: Task<Void, Never>?
    @MainActor private var warmTask: Task<Void, Never>?

    @MainActor
    func prefetch(urls: [String]) {
        var seen = Set<String>()
        let unique = urls.filter { seen.insert($0).inserted }
        // Capped on EVERY tier — "all of them" was unbounded on 4K boxes.
        let limit = PerformanceProfile.isLowPower ? 36 : (PerformanceProfile.isMidPower ? 60 : 96)
        let candidates = Array(unique.prefix(limit))
        prefetchTask?.cancel()
        // Bounded, not one at a time. Serially this warmed up to 96 posters at
        // roughly 60ms each — about six seconds on a session configured for
        // twelve connections per host — so the prefetch usually lost its race
        // against the user and the scroll hit the network anyway. Kept modest so
        // it cannot starve the posters currently on screen.
        let window = PerformanceProfile.isLowPower ? 4 : (PerformanceProfile.isMidPower ? 6 : 8)
        prefetchTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                var next = 0
                func startNext() {
                    guard next < candidates.count, !Task.isCancelled else { return }
                    let urlString = candidates[next]
                    next += 1
                    group.addTask { [weak self] in
                        guard !Task.isCancelled, let self,
                              let url = URL(string: urlString) else { return }
                        let epoch = self.cacheEpoch.wrappedValue
                        let fileURL = self.fileURL(for: urlString)
                        if self.fm.fileExists(atPath: fileURL.path) { return }
                        // Same coalescer as the on-screen path, so a prefetch
                        // and a visible cell never download the same poster
                        // twice.
                        guard let data = try? await self.download(url, background: true), !Task.isCancelled else { return }
                        await self.persist(data, for: urlString, epoch: epoch)
                    }
                }
                for _ in 0 ..< min(window, candidates.count) { startNext() }
                while await group.next() != nil { startNext() }
            }
        }
    }

    /// Warm a short list of hero backdrops separately from the poster pass.
    ///
    /// Deliberately not routed through `prefetch(urls:)`: that keeps a single
    /// cancellable task handle, so the hero and the poster warm-up would cancel
    /// each other depending on which ran last, and the loser would silently do
    /// nothing. Both passes are cancellable and share the download window;
    /// actual visible artwork has priority over these speculative requests.
    @MainActor
    func warm(urls: [String]) {
        var seen = Set<String>()
        // Older tiers speculate on fewer full-size backdrops.
        let limit = PerformanceProfile.isLowPower ? 3 : (PerformanceProfile.isMidPower ? 5 : 8)
        let unique = urls.filter { seen.insert($0).inserted }.prefix(limit)
        warmTask?.cancel()
        warmTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            _ = await boundedConcurrentMap(Array(unique), limit: PerformanceProfile.artworkDownloads) { urlString in
                guard !Task.isCancelled, let url = URL(string: urlString) else { return }
                let epoch = self.cacheEpoch.wrappedValue
                let fileURL = self.fileURL(for: urlString)
                if self.fm.fileExists(atPath: fileURL.path) { return }
                // `download` coalesces, so warming a URL a visible view is
                // already fetching costs one request, not two.
                guard let data = try? await self.download(url, background: true), !Task.isCancelled else { return }
                await self.persist(data, for: urlString, epoch: epoch)
            }
        }
    }

    // MARK: Pre-blurred renditions (hero "progressive blur")

    /// Shared CIContext for the pre-blur path. Creating one per blur would
    /// re-initialize a Metal pipeline each hero change.
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// A small pre-blurred rendition of the image at `key`, built ONCE off-main
    /// and memory-cached. Replaces live `.blur(radius:)` layers: Core Animation
    /// re-applies a live gaussian on EVERY composited frame, so a full-screen
    /// blurred backdrop was one of the heaviest recurring GPU costs on the
    /// A10X/A8 while Home scrolls. A 60pt blur destroys all detail anyway, so
    /// blurring a ~480px copy once and stretching it is visually identical —
    /// and the per-frame cost drops to an ordinary image composite.
    ///
    /// `screenBlurRadius` is the SwiftUI blur the rendition stands in for, at
    /// the 1920pt reference width — the CI sigma is scaled to the downsampled
    /// copy so the softness matches what `.blur(radius:)` showed.
    func blurredImage(for key: String, screenBlurRadius: CGFloat = 60) async -> UIImage? {
        guard screenBlurRadius.isFinite, screenBlurRadius >= 0 else { return nil }
        let baseWidth: CGFloat = 480
        let blurKey = Self.artworkKey(key, budget: baseWidth, kind: "blur:\(screenBlurRadius)")
        return try? await loadArtwork(for: key, memoryKey: blurKey) { data in
            guard let base = Self.decodeDownsampled(data, budget: baseWidth),
                  let cg = base.cgImage else { return nil }
            let input = CIImage(cgImage: cg)
            // Match the live blur's softness at this scale (blur radius is
            // proportional to layer size).
            let sigma = screenBlurRadius * (input.extent.width / 1920)
            guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
            // Clamp first so the gaussian doesn't pull in transparent edges
            // (the dark-vignette artifact), then crop back to the frame.
            filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(sigma, forKey: kCIInputRadiusKey)
            guard let output = filter.outputImage?.cropped(to: input.extent),
                  let rendered = Self.ciContext.createCGImage(output, from: input.extent) else {
                return nil
            }
            return UIImage(cgImage: rendered)
        }
    }

    /// Evict oldest files (by mtime) until the directory is under budget.
    ///
    /// The SCAN runs on its own queue, not on `ioQueue`: `contentsOfDirectory`
    /// plus a `resourceValues` call per file is thousands of stats on a full
    /// 512 MB cache, and running that under a `.barrier` on the concurrent read
    /// queue drained and then blocked every already-cached poster's read for the
    /// whole walk — placeholders persisted on a warm cache. Only the removals
    /// take the barrier, and those are fast.
    private let trimQueue = DispatchQueue(label: "orivio.imagecache.trim", qos: .utility)

    private func trimDisk() {
        trimQueue.async { [weak self] in
            guard let self else { return }
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
            guard let contents = try? self.fm.contentsOfDirectory(
                at: self.diskURL, includingPropertiesForKeys: keys
            ) else { return }
            var files = contents.compactMap { url -> (url: URL, size: Int, date: Date)? in
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      let size = values.fileSize,
                      let date = values.contentModificationDate else { return nil }
                return (url, size, date)
            }
            var total = files.reduce(0) { $0 + $1.size }
            guard total > self.diskBudget else { return }
            files.sort { $0.date < $1.date }   // oldest first
            var doomed: [URL] = []
            for file in files {
                if total <= self.diskBudget { break }
                doomed.append(file.url)
                total -= file.size
            }
            guard !doomed.isEmpty else { return }
            self.ioQueue.sync(flags: .barrier) { [weak self] in
                guard let self else { return }
                for url in doomed { try? self.fm.removeItem(at: url) }
            }
        }
    }
}

// MARK: - Remote image

/// Cached async image with a shimmer placeholder and a crossfade-in. Keeps the
/// previously shown image on screen while a new URL loads, so changing the hero
/// backdrop is a smooth crossfade rather than a flash.
struct RemoteImage: View {
    let url: String?
    var contentMode: ContentMode = .fill
    var alignment: Alignment = .center
    /// Longest rendered side in POINTS, when the caller knows it (poster and
    /// episode cards do). Decoding keeps 10% headroom above the displayed pixels
    /// still supersampled relative to what's drawn, so the rendered output is
    /// identical, but a grid of cards stops decoding full "original" TMDB art
    /// it can never show. `nil` (heroes/backdrops) = device framebuffer cap.
    var maxDimension: CGFloat? = nil
    /// Hard decode cap in PIXELS on the longest side, for full-bleed art that
    /// has no point size to derive from (see `PerformanceProfile.backdropPixelCap`).
    var maxPixels: CGFloat? = nil
    /// Receives the bitmap once displayed (Lumière reads its colour there).
    var onImage: ((UIImage) async -> Void)? = nil

    @State private var image: UIImage?
    @State private var shownKey: String?

    init(url: String?, contentMode: ContentMode = .fill, alignment: Alignment = .center,
         maxDimension: CGFloat? = nil, maxPixels: CGFloat? = nil,
         onImage: ((UIImage) async -> Void)? = nil) {
        self.onImage = onImage
        self.url = url
        self.contentMode = contentMode
        self.alignment = alignment
        self.maxDimension = maxDimension
        self.maxPixels = maxPixels
        // A memory-cache hit is on screen from the FIRST frame, with no
        // placeholder and no fade. Without this a poster inside a view that
        // slides in (the player's info sheet) appeared a beat after its card,
        // fading in over a black box while the card was still moving.
        if let url, let cached = ImageCache.shared.image(for: Self.memoryKey(url, maxDimension: maxDimension, maxPixels: maxPixels)) {
            _image = State(initialValue: cached)
            _shownKey = State(initialValue: Self.memoryKey(url, maxDimension: maxDimension, maxPixels: maxPixels))
        }
    }

    var body: some View {
        Color.clear.overlay(alignment: alignment) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .id(shownKey)
                    .transition(.opacity)
            } else {
                placeholder
            }
        }
        .clipped()
        .task(id: url.map { memoryKey($0) }) { await load(url) }
    }

    /// Pixel budget for the decode (longest side), from the rendered size
    /// and/or an explicit pixel cap.
    private var pixelBudget: CGFloat? {
        Self.pixelBudget(maxDimension: maxDimension, maxPixels: maxPixels)
    }

    /// Coarse budget ladder (≈√2 steps). The raw budget derives from each call
    /// site's point size, so the same poster URL rendered at 150/168/180 pt in
    /// different rows produced three distinct memory keys — three decodes of
    /// the same bytes, three slots in the A8's 96 MB cache. Rounding UP to a
    /// shared rung keeps every consumer supersampled (never softer than asked)
    /// while nearby sizes collapse into one decode.
    private static let budgetLadder: [CGFloat] = [240, 340, 480, 680, 960, 1360, 1920, 2720, 3840]

    static func pixelBudget(maxDimension: CGFloat?, maxPixels: CGFloat?) -> CGFloat? {
        let fromPoints = maxDimension.map { $0 * UIScreen.main.scale * 1.1 }
        let raw: CGFloat?
        switch (fromPoints, maxPixels) {
        case (let a?, let b?): raw = min(a, b)
        case (let a?, nil): raw = a
        case (nil, let b?): raw = b
        case (nil, nil): raw = nil
        }
        guard let raw else { return nil }
        let rounded = budgetLadder.first { $0 >= raw } ?? raw
        // Bucket sharing must never round above an explicit hard pixel cap.
        return min(rounded, maxPixels ?? PerformanceProfile.maxImagePixelSize)
    }

    private static func memoryKey(_ value: String, maxDimension: CGFloat?, maxPixels: CGFloat?) -> String {
        ImageCache.artworkKey(value, budget: pixelBudget(maxDimension: maxDimension, maxPixels: maxPixels))
    }

    /// Memory-cache key: the URL plus the budget bucket, so a small card decode
    /// is never handed to a full-screen consumer of the same URL (and vice
    /// versa). Disk stays keyed by plain URL — encoded bytes fit every size.
    private func memoryKey(_ value: String) -> String {
        Self.memoryKey(value, maxDimension: maxDimension, maxPixels: maxPixels)
    }

    /// Commit a loaded image, fading only when "Artwork fade-in" is on
    /// (Settings → Performance) — each fade re-renders the cell for its
    /// duration, which adds up during a fast row scroll on older boxes.
    private func show(_ newImage: UIImage?, key: String?, duration: Double) {
        if PerformanceSettingsStore.shared.artworkFadeInEffective {
            withAnimation(.easeOut(duration: duration)) { image = newImage; shownKey = key }
        } else {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { image = newImage; shownKey = key }
        }
    }

    private func load(_ value: String?) async {
        guard let value, URL(string: value) != nil else {
            show(nil, key: nil, duration: 0.2)
            return
        }
        let key = memoryKey(value)
        if key == shownKey {
            if let image { await onImage?(image) }
            return
        }
        if let cached = ImageCache.shared.image(for: memoryKey(value)) {
            show(cached, key: key, duration: 0.28)
            await onImage?(cached)
            return
        }
        // One shared slot covers disk lookup, a possible download, bounded
        // preparation and persistence; pixels are delivered before persistence
        // finishes, while that slot continues to bound retained encoded bytes.
        guard let prepared = try? await ImageCache.shared.loadImage(for: value, budget: pixelBudget, memoryKey: key) else { return }
        if Task.isCancelled { return }
        show(prepared, key: key, duration: 0.35)
        await onImage?(prepared)
    }

    private var placeholder: some View {
        PlaceholderShimmer()
    }
}

/// A pre-blurred rendition of a remote image, for the hero's "progressive
/// blur" dissolve. Displays `ImageCache.blurredImage` — blurred ONCE off-main
/// at ~1/4 scale — as a plain stretched image, so the per-frame compositor
/// cost is an ordinary alpha blend instead of a live full-screen gaussian
/// (see `blurredImage` for why that mattered on the A10X/A8 tiers).
/// Mirrors RemoteImage's keep-last-image crossfade so hero changes dissolve.
struct BlurredRemoteImage: View {
    let url: String?
    var screenBlurRadius: CGFloat = 60

    @State private var image: UIImage?
    @State private var shownKey: String?

    var body: some View {
        Color.clear.overlay {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .id(shownKey)
                    .transition(.opacity)
            }
        }
        .clipped()
        .task(id: url) { await load(url) }
    }

    private func load(_ value: String?) async {
        guard let value else {
            shownKey = nil
            image = nil
            return
        }
        if value == shownKey { return }
        guard let blurred = await ImageCache.shared.blurredImage(
            for: value, screenBlurRadius: screenBlurRadius
        ), !Task.isCancelled else { return }
        // Ride the hero-crossfade setting like the sharp layer beneath, so the
        // two renditions always dissolve (or snap) together.
        if PerformanceSettingsStore.shared.heroCrossfadeEffective {
            withAnimation(.easeOut(duration: 0.3)) { image = blurred; shownKey = value }
        } else {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { image = blurred; shownKey = value }
        }
    }
}

/// Dimmed placeholder shown while an image downloads. Deliberately STATIC:
/// the earlier breathing animation started a repeat-forever animation in
/// every freshly created cell — during a fast row scroll that's dozens of
/// simultaneous animations spinning up, which visibly stuttered scrolling on
/// the A10X.
private struct PlaceholderShimmer: View {
    var body: some View {
        OrivioPrimitives.neutral875
            .overlay(
                Image(systemName: "film")
                    .font(.system(size: 30))
                    .foregroundStyle(OrivioPrimitives.neutral700)
            )
            .opacity(0.7)
    }
}

// MARK: - Marquee title

/// Focus-marquee for long titles (the Android app's default): while `active`
/// (card focused) an overflowing title scrolls horizontally in a seamless
/// loop; inactive (or fitting) it renders as a plain truncated Text. The
/// measuring/animating variant exists ONLY on the focused card, so grids pay
/// zero extra cost — critical after the row-perf work.
struct MarqueeText: View {
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    let text: String
    let font: Font
    let color: Color
    let active: Bool

    var body: some View {
        // A title that scrolls indefinitely on the focused card is the textbook
        // Reduce Motion violation, and it had no gate at all — the loop is
        // `repeatForever`, so it ran for as long as the card held focus. The
        // inactive branch below already renders a clean truncated label, so the
        // focus state change is still visible; only the movement goes.
        if active, !perf.reduceMotion {
            ActiveMarquee(text: text, font: font, color: color)
        } else {
            Text(text).font(font).foregroundStyle(color).lineLimit(1)
        }
    }
}

private struct ActiveMarquee: View {
    let text: String
    let font: Font
    let color: Color

    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var marqueeTask: Task<Void, Never>?

    /// Gap between the looping copies, and scroll speed in pt/s.
    private let gap: CGFloat = 60
    private let speed: CGFloat = 55

    private var overflows: Bool { textWidth > boxWidth + 1 }

    var body: some View {
        HStack(spacing: gap) {
            measuredText
            if overflows {
                // Second copy so the loop wraps seamlessly instead of
                // snapping back to the start.
                Text(text).font(font).foregroundStyle(color).fixedSize()
            }
        }
        .offset(x: offset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(
            GeometryReader { geo in
                Color.clear.onAppear { boxWidth = geo.size.width }
            }
        )
        .onChange(of: textWidth) { _, _ in startIfNeeded() }
        .onChange(of: boxWidth) { _, _ in startIfNeeded() }
        .onDisappear { marqueeTask?.cancel() }
    }

    private var measuredText: some View {
        Text(text).font(font).foregroundStyle(color)
            .fixedSize()   // natural width, so overflow is measurable
            .background(
                GeometryReader { geo in
                    Color.clear.onAppear { textWidth = geo.size.width }
                }
            )
    }

    private func startIfNeeded() {
        marqueeTask?.cancel()
        guard overflows, offset == 0 else { return }
        let distance = textWidth + gap
        // Brief hold so the title is readable before it starts moving.
        marqueeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, overflows, offset == 0 else { return }
            withAnimation(.linear(duration: distance / speed)
                .delay(0.4)
                .repeatForever(autoreverses: false)) {
                offset = -distance
            }
        }
    }
}

// MARK: - Poster card

struct PosterCard: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var watched: WatchedStore
    @EnvironmentObject private var progressStore: ProgressStore
    @EnvironmentObject private var layout: HomeCatalogSettingsStore
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @Environment(\.isFocused) private var isFocused

    let item: MetaItem
    var progress: Double? = nil
    var widthOverride: CGFloat? = nil

    private var cardWidth: CGFloat { widthOverride ?? layout.posterSize.posterWidth }
    private var cardHeight: CGFloat { cardWidth * 3 / 2 }
    private var stremio: Bool { theme.isStremioTheme }
    /// Stremio uses generously rounded poster corners.
    private var cornerRadius: CGFloat {
        CGFloat(layout.posterCornerRadius)
    }

    /// Explicit progress wins; otherwise an O(1) Continue Watching lookup so
    /// a started movie/show carries its progress bar EVERYWHERE it appears
    /// (home rows, search, discover, library…), not just the CW row.
    private var effectiveProgress: Double? {
        if let progress { return progress }
        return progressStore.continueFractions[item.id]
    }

    /// The native CardButtonStyle platter supplies focus (raise + trackpad
    /// wiggle), so the card's own ring / scale / shadow / caption are
    /// suppressed — posters read as clean "icons".
    // NOTE: a `private var atv: Bool { true }` used to sit here, left over from
    // the multi-theme era. Because it was a constant, `&& !atv` made two shipped
    // settings unreachable: the focused-poster drop shadow (Settings →
    // Performance → "Card shadows", whose copy promises shadows under posters)
    // and the poster caption (Settings → Layout → "Poster labels"). Both are
    // wired to their real settings below.

    /// Focus ring fallback. Classic always rings its focused card. Fusion
    /// normally lets the accent GLOW mark focus — but the glow rides the Card
    /// Shadows switch (off by default on the A8/A10X tiers), and with parallax
    /// and zoom also off that left NO focus indicator at all. When the glow is
    /// unavailable, fall back to the ring: a single stroked outline is one
    /// vector stroke — no offscreen pass, nothing recomposited per frame.
    private var showsFocusRing: Bool {
        guard isFocused else { return false }
        // (The retired always-true theme flag used to short-circuit here.)
        // The glow this used to defer to no longer exists (it was always
        // `.clear` and has been removed), and the black drop shadow below is
        // disabled on this style too — so "shadows are on" can no longer stand
        // in for a focus cue. Ring unless something else actually moves the
        // card: the platter's raise/wiggle, or the zoom. With Reduce Motion on,
        // BOTH of those are suppressed while `cardShadows` stays on, which left
        // a focused poster with no indicator at all.
        return !(perf.cardParallaxEffective || perf.focusZoomEffective)
    }

    var body: some View {
        if theme.palette.id == NTVDesign.palette.id {
            NTVPosterArtwork(
                imageURL: item.poster, title: item.name,
                width: cardWidth, height: cardHeight,
                focused: isFocused && !perf.cardParallaxEffective, watched: watched.isWatched(item),
                progress: effectiveProgress, shadowsEnabled: perf.settings.cardShadows && !perf.cardParallaxEffective,
                placeholderSymbol: item.isSeries ? "tv" : "film", cornerRadius: cornerRadius,
                showsRing: !perf.focusZoomEffective
            )
            // Cache only the artwork description; the button keeps its live focus binding.
            .equatable()
        } else {
            upstreamArtwork
        }
    }

    private var upstreamArtwork: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.sm) {
            ZStack(alignment: .bottom) {
                RemoteImage(url: item.poster, maxDimension: cardHeight)
                    .aspectRatio(2 / 3, contentMode: .fill)
                if let progress = effectiveProgress, progress > 0 {
                    ProgressStrip(fraction: progress)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            .background(theme.palette.backgroundCard)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            // Fusion (§13.4): dim unfocused cards a touch so the focused one
            // pops. This USED to be .saturation(0.94) + .brightness(-0.05) — two
            // color-matrix filters, each an offscreen render pass, on EVERY
            // unfocused card, every scroll frame (the single biggest scroll cost
            // in this theme, and brutal in the simulator, which composites
            // offscreen passes far slower than the device). A flat dark overlay
            // is a plain alpha composite — no offscreen pass — for the same
            // "focused pops" read. Nothing is drawn when focused.
            .overlay {
                // Fusion: unfocused cards rest slightly darker so the focused
                // one pops (flat overlay — no live filters).
                if !isFocused {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.black.opacity(0.11))
                }
            }
            .overlay(alignment: .topTrailing) {
                if watched.isWatched(item) { WatchedBadge().padding(10) }
            }
            .overlay(
                // Stremio marks focus with a thicker purple border.
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(showsFocusRing ? theme.palette.focusRing : .clear,
                                  lineWidth: 3)
            )
            // FOCUSED card only. A drop shadow is an offscreen render pass per
            // card; with the old always-on ambient shadow every visible poster
            // paid one, which is a large share of the scroll cost on the
            // A8/A10X boxes. One shadow (the focused pop) keeps the depth cue.
            .shadow(color: .black.opacity(perf.settings.cardShadows && isFocused ? 0.65 : 0),
                    radius: perf.settings.cardShadows && isFocused ? 22 : 0, y: 10)

            // No caption here. Every screen that wants one wraps this card in
            // `GridPosterCell`, which draws `ATVCardCaption` as a SIBLING below
            // the button — keeping the poster a clean tile instead of letting
            // the native platter bridge artwork and text together. That is where
            // Settings → Layout → "Poster labels" is honoured.
        }
        // 1.0, i.e. no scale of our own: the native tvOS card platter supplies
        // the lift and the trackpad tilt. (This used to branch on a theme flag
        // that has been a constant `true` since the other themes were retired.)
        .focusLift(1.0, isFocused)
    }
}

struct ProgressStrip: View {
    @EnvironmentObject private var theme: ThemeManager
    let fraction: Double

    var body: some View {
        // No GeometryReader: a full-width fill Capsule scaled horizontally to
        // the fraction. Every Continue Watching card carries one of these, and
        // GeometryReader forces each into its own layout pass — measurable
        // scroll cost across a row of them. scaleEffect is a cheap transform.
        Capsule().fill(Color.white.opacity(0.35))
            .overlay(alignment: .leading) {
                NTVTinted { tint in
                    Capsule()
                        .fill(tint?.glow ?? theme.palette.secondary)
                        .scaleEffect(x: CGFloat(min(max(fraction, 0.02), 1)), y: 1, anchor: .leading)
                }
            }
            .frame(height: 6)
    }
}

enum LandscapeSubtitleBehavior: Equatable {
    case compact
    case readableOnFocus
}

/// Landscape card used for Continue Watching and episode thumbnails.
struct LandscapeCard: View {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    @Environment(\.isFocused) private var isFocused

    private var stremio: Bool { theme.isStremioTheme }
    private var cardRadius: CGFloat { OrivioRadius.md }

    let imageURL: String?
    let title: String
    let subtitle: String?
    var progress: Double? = nil
    var watched: Bool = false
    var rating: String? = nil
    var width: CGFloat = 380
    var subtitleBehavior: LandscapeSubtitleBehavior = .compact
    var detailLine: String? = nil
    var remainingText: String? = nil
    /// Episodes that have aired since the viewer started the show and are
    /// still unwatched. 0 hides the badge.
    var newEpisodeCount: Int = 0
    var newSeasonNumber: Int? = nil
    /// Spoiler-blur the still until the card is focused (then it reveals).
    var blurImage: Bool = false
    /// When false, the title/subtitle caption is omitted — the Apple TV theme
    /// renders it BELOW the focus platter instead (see `ATVCardCaption`), so
    /// the platter doesn't bridge art and label into one slab.
    var showsCaption: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.sm) {
            ZStack(alignment: .bottom) {
                RemoteImage(url: imageURL, maxDimension: width)
                    .aspectRatio(16 / 9, contentMode: .fill)
                    // Attach `.blur` ONLY on the rare spoiler card. Applied
                    // unconditionally (even at radius 0) it forces every card
                    // into an offscreen render pass that the focus scale
                    // animation re-composites each frame — that, not the row
                    // re-render, is why Continue Watching scrolled heavier
                    // than the poster rows. `blurImage` is fixed per card, so
                    // the branch never flips on focus.
                    .modifier(SpoilerBlur(active: blurImage, revealed: isFocused))
                if let progress, progress > 0 {
                    ProgressStrip(fraction: progress)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                }
            }
            .frame(width: width, height: width * 9 / 16)
            .background {
                // nTV (build 59 audit): a still that has not loaded, or never
                // will, reads as a soft dark gradient, not a flat grey slab.
                if theme.palette.id == NTVDesign.palette.id {
                    LinearGradient(colors: [NTVDesign.raised, NTVDesign.surface],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                } else {
                    theme.palette.backgroundCard
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
            .overlay(alignment: .topLeading) {
                if let rating { RatingBadge(rating: rating).padding(10) }
            }
            .overlay(alignment: .topTrailing) {
                if newEpisodeCount > 0 {
                    NewEpisodeBadge(count: newEpisodeCount, season: newSeasonNumber).padding(10)
                } else if watched {
                    WatchedBadge().padding(10)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let remainingText {
                    RemainingTimeBadge(text: remainingText)
                        .padding(.trailing, 12)
                        .padding(.bottom, progress == nil ? 12 : 24)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    // Same rule as `PosterCard.showsFocusRing`, which this used
                    // to disagree with. Keying the ring on the Card Shadows
                    // switch was wrong twice over: the accent glow it deferred to
                    // no longer exists, and this card draws no shadow of its own
                    // — so with shadows ON (the default on 4K gen 2/3) a focused
                    // Continue Watching or episode card had NO marker at all
                    // once the platter and the zoom were suppressed, which is
                    // exactly what Reduce Motion does. Ring unless something else
                    // actually moves the card.
                    .strokeBorder(isFocused && !(perf.cardParallaxEffective || perf.focusZoomEffective)
                                      ? theme.palette.focusRing : .clear,
                                  lineWidth: 3)
            )

            if showsCaption {
                caption
            }
        }
        // Native card platter carries the lift.
        .focusLift(1.0, isFocused)
    }

    private var caption: some View {
        LandscapeCardCaption(
            title: title,
            subtitle: subtitle,
            detailLine: detailLine,
            width: width,
            subtitleBehavior: subtitleBehavior,
            isFocused: isFocused
        )
    }
}

/// A `LandscapeCard`'s title / description / cast block. It lives out here so a
/// caller can draw it as a SIBLING of the button rather than inside it (pass
/// `showsCaption: false` to the card) — then the native platter raises and
/// sheens only the still, and the text underneath stays put instead of riding
/// up with the artwork as one slab. Same reason `ATVCardCaption` exists for
/// posters; this one keeps the episode caption's expanding description and
/// cast line, which that simpler caption has no room for.
struct LandscapeCardCaption: View {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var perf = PerformanceSettingsStore.shared

    let title: String
    /// A short line under the title, always shown — an episode's air date.
    var dateLine: String? = nil
    var subtitle: String? = nil
    var detailLine: String? = nil
    var width: CGFloat
    var subtitleBehavior: LandscapeSubtitleBehavior = .compact
    /// Focus is passed IN: outside the button `\.isFocused` never turns true,
    /// so a sibling caption has to be told (see `.onFocusChange` on the label).
    var isFocused: Bool = false
    /// Ease down while focused so the gap to the still stays constant as the
    /// platter grows the artwork downward. Gated on the platter actually being
    /// on, like ATVCardCaption — otherwise it slides away from a card that
    /// never moved.
    var lowered: Bool = false
    var dropDistance: CGFloat = 13

    /// Whether the caller draws this itself; the card reserves the same height
    /// either way so rows don't change height when the treatment changes.
    static let expandedEpisodeDescriptionsEnabled = true
    static let episodeCastLineEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MarqueeText(
                text: title,
                font: .system(size: 25, weight: .medium),
                color: isFocused ? theme.palette.textPrimary : theme.palette.textSecondary,
                active: isFocused
            )
            .frame(width: width, alignment: .leading)
            .clipped()

            if let dateLine, !dateLine.isEmpty {
                Text(dateLine)
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(theme.palette.textTertiary)
                    .lineLimit(1)
                    .frame(width: width, alignment: .leading)
            }

            if let subtitle, !subtitle.isEmpty {
                subtitleText(subtitle)
            }

            if let detailLine, !detailLine.isEmpty, Self.episodeCastLineEnabled {
                Text(detailLine)
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(theme.palette.textTertiary)
                    .lineLimit(1)
                    .frame(width: width, alignment: .leading)
                    .opacity(isFocused ? 1 : 0)
                    .offset(y: isFocused ? 0 : 4)
            }
        }
        .frame(width: width, height: captionHeight, alignment: .topLeading)
        .clipped()
        .offset(y: lowered && (perf.cardParallaxEffective || perf.focusZoomEffective) ? dropDistance : 0)
        .animation(perf.motion(FusionMotion.focusEntry), value: lowered)
    }

    @ViewBuilder
    private func subtitleText(_ subtitle: String) -> some View {
        if subtitleBehavior == .readableOnFocus && Self.expandedEpisodeDescriptionsEnabled {
            ZStack(alignment: .topLeading) {
                episodeSubtitle(subtitle, lines: 2, color: theme.palette.textTertiary)
                    .opacity(isFocused ? 0 : 1)
                    .offset(y: isFocused ? -4 : 0)
                episodeSubtitle(subtitle, lines: 4, color: theme.palette.textSecondary)
                    .opacity(isFocused ? 1 : 0)
                    .offset(y: isFocused ? 0 : 6)
            }
            // Sized by the text, not a fixed 98pt (five lines) slot: that
            // slot put the cast line ~130pt down whatever the synopsis said,
            // so a one-line overview had three lines of nothing between it
            // and its cast. Both copies are always laid out, so the box is
            // still stable across focus — it is just the height of the
            // longest one the text needs.
            .frame(width: width, alignment: .topLeading)
            .clipped()
            .animation(perf.motion(FusionFocus.liftAnimation), value: isFocused)
        } else {
            episodeSubtitle(subtitle, lines: 2, color: theme.palette.textTertiary)
        }
    }

    private func episodeSubtitle(_ subtitle: String, lines: Int, color: Color) -> some View {
        Text(subtitle)
            .font(.system(size: 22))
            .foregroundStyle(color)
            .lineSpacing(2)
            .lineLimit(lines)
            .frame(width: width, alignment: .leading)
            .clipped()
    }

    private var captionHeight: CGFloat {
        let expanded = subtitleBehavior == .readableOnFocus && Self.expandedEpisodeDescriptionsEnabled
        // Title, four lines of synopsis, and the cast line when there is one.
        let base: CGFloat = expanded ? (Self.episodeCastLineEnabled && detailLine?.isEmpty == false ? 182 : 152) : 92
        // The date line's own row (21pt text + the stack's 4pt spacing), so
        // it never squeezes the synopsis or cast line out of the box.
        return base + (dateLine?.isEmpty == false ? 30 : 0)
    }
}

private struct RemainingTimeBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.68), in: Capsule())
    }
}

/// Explicit French release status instead of an ambiguous green "+1".
/// The underlying count still comes from aired, unwatched episode metadata.
private struct NewEpisodeBadge: View {
    let count: Int
    let season: Int?

    private var label: String { NTVEpisodeReleaseStatus(count: count, newSeason: season).label ?? "" }

    var body: some View {
        Text(label)
            .font(.system(size: 21, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Color(red: 0.11, green: 0.31, blue: 0.78),
                        in: Capsule(style: .continuous))
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 1)
            )
            .accessibilityLabel(label)
    }
}

/// Spoiler blur that is entirely ABSENT when inactive — no radius-0 blur
/// layer, so an unblurred card has no offscreen render pass to re-composite
/// during its focus animation. `active` is fixed per card (never toggles on
/// focus), so this branch is identity-stable.
private struct SpoilerBlur: ViewModifier {
    let active: Bool
    let revealed: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if active {
            content
                .blur(radius: revealed ? 0 : 28)
                .animation(nil, value: revealed)   // snap, don't ride the spring
        } else {
            content
        }
    }
}

/// Liquid Glass on tvOS 26, translucent material earlier — the one frosted
/// treatment every glass surface in the app goes through (rail, filter pills,
/// search bar, detail icon circles, season chips).
extension View {
    @ViewBuilder
    func liquidGlass<S: Shape>(in shape: S) -> some View {
        // `atvGlass` has had a solid fallback for the slower boxes for a while;
        // this one — which is what the rail, the filter pills, the search bar,
        // the detail icon circles and EVERY unselected season chip actually call
        // — had none. A fifteen-season show meant fourteen live glass capsules
        // in one scroller, and the rail was a full-height live blur that
        // re-composited through its own expand/collapse animation.
        if PerformanceProfile.isLowPower || PerformanceProfile.isMidPower {
            self.background(FusionMaterials.dialog, in: shape)
        } else if #available(tvOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }
}

extension View {
    /// `liquidGlass` only while `active` — for controls whose focused state
    /// swaps the glass for a solid fill. Rendered as a BACKGROUND view, never
    /// wrapping the content: a `glassEffect` wrapped around focusable content
    /// hides it from the tvOS focus engine (the detail page's action row
    /// became a focus trap that swallowed every direction).
    func liquidGlassIf<S: Shape>(_ active: Bool, in shape: S) -> some View {
        background { if active { Color.clear.liquidGlass(in: shape) } }
    }
}

/// Caption shown BELOW an Apple TV–theme card, OUTSIDE the focus platter.
/// The native `CardButtonStyle` draws its raised platter behind the whole
/// button label, so any caption kept inside the button gets bridged to the
/// artwork by a connecting slab (the "weird square"). Rendering the label as a
/// sibling below the button — the way the real tvOS home screen and TV app do
/// it — keeps the poster a clean tile and the title a free-floating label.
struct ATVCardCaption: View {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    let title: String
    var subtitle: String? = nil
    var width: CGFloat
    /// True while this caption's card is focused: the native platter grows the
    /// artwork downward past the caption's resting gap, so the caption eases
    /// down in step to keep a constant distance from the poster's bottom edge.
    var lowered: Bool = false
    /// How far to drop while lowered — the platter's bottom-edge growth plus
    /// breathing room, so the gap reads clearly at couch distance.
    var dropDistance: CGFloat = 18
    /// Keep the caption, quieter, on the cards that are not selected. For
    /// artwork that does not name its title: an episode still, not a poster.
    var showsAtRest = false
    /// The id and type of the film or series behind `title`, to show its translated name.
    var work: (id: String, type: String)? = nil

    private var isNTV: Bool { theme.palette.id == NTVDesign.palette.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Group {
                if let work { NTVLocalizedTitle(id: work.id, type: work.type, name: title, active: lowered || !isNTV || showsAtRest) } else { Text(title) }
            }
                .font(FusionType.cardTitle(theme.font))
                .foregroundStyle(isNTV && !lowered ? theme.palette.textSecondary : theme.palette.textPrimary)
                .lineLimit(1)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(FusionType.metadata(theme.font))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)
            }
        }
        .frame(width: width, alignment: .leading)
        .padding(.top, 4)
        // The drop exists to keep a constant gap as the native platter grows the
        // artwork downward — so it must not happen when the platter is off. With
        // the parallax suppressed (Reduce Motion, or the Apple TV HD's own tier
        // defaults) the caption used to slide 18pt away from a poster that had
        // not moved: an unrequested animation AND a layout bug. It also had no
        // Reduce Motion gate of its own, unlike everything else on the card.
        .offset(y: lowered && (perf.cardParallaxEffective || perf.focusZoomEffective) ? dropDistance : 0)
        // nTV redesign (build 59): like the Apple TV app, only the selected
        // poster is captioned; the rows read as artwork. The space stays
        // reserved, so nothing moves when the caption appears.
        .opacity(isNTV && !lowered && !showsAtRest ? 0 : 1)
        .animation(perf.motion(FusionMotion.focusEntry), value: lowered)
    }
}

/// A grid poster cell in the app's one look: native platter focus, hold menu,
/// ⏯ straight to the source picker, and the caption easing down while focused
/// so the grown platter never crowds it. Used by the Home grid and Search.
struct GridPosterCell: View {
    @EnvironmentObject private var layout: HomeCatalogSettingsStore
    let item: MetaItem
    let captionWidth: CGFloat
    let onSelect: (MetaItem) -> Void
    var onPlayManually: (MetaItem, MetaVideo?) -> Void = { _, _ in }
    /// Optional external focus tracking (Discover's back-to-top uses it).
    var gridFocus: FocusState<String?>.Binding? = nil
    /// Adds "Pas pour moi" to the hold menu (the "Choisis pour moi" selection).
    var onNotForMe: (() -> Void)? = nil
    @State private var focused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            button

            // Settings → Layout → "Poster labels". The switch used to be wired
            // to a branch inside `PosterCard` that a constant made unreachable,
            // so it did nothing at all; this is the caption it was always meant
            // to control.
            if layout.showPosterLabels {
                ATVCardCaption(
                    title: item.name,
                    subtitle: item.year,
                    width: captionWidth,
                    lowered: focused,
                    work: (item.id, item.type)
                )
            }
        }
    }

    @ViewBuilder
    private var button: some View {
        let base = Button {
            onSelect(item)
        } label: {
            PosterCard(item: item, widthOverride: captionWidth)
                .onFocusChange {
                    focused = $0
                    // Honest router note (no handler): a rail exit from a grid
                    // falls back to the engine's pick instead of teleporting
                    // to the last routed ROW the viewer was in.
                    if $0 { ContentFocusRouter.shared.noteFocused(row: "grid") }
                }
        }
        .mediaCardButtonStyle()
        .buttonBorderShape(.roundedRectangle(radius: CGFloat(layout.posterCornerRadius)))
        .posterHoldMenu(item, notForMe: onNotForMe) { onSelect(item) }
        .onPlayPauseCommand { onPlayManually(item, nil) }
        .accessibilityLabel(item.name)
        .accessibilityIdentifier("ntv.poster.\(item.type).\(item.id)")

        if let gridFocus {
            base.focused(gridFocus, equals: item.id)
        } else {
            base
        }
    }
}

/// Card-button chrome per app theme. The Apple TV theme uses the native tvOS
/// `CardButtonStyle` — the raised platter with the trackpad tilt/wiggle
/// parallax, exactly like home-screen icons — while Classic keeps the
/// borderless style so cards draw their own focus ring. Reads the theme from
/// the environment so call sites don't need a ThemeManager in scope.
private struct MediaCardButtonStyleModifier: ViewModifier {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    var onPressChanged: ((Bool) -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if perf.cardParallaxEffective {
            // Native platter: raised card + trackpad tilt/parallax.
            content.buttonStyle(CardButtonStyle())
        } else {
            // "Card wiggle & lift" off (Settings → Performance): a lightweight
            // scale-only focus that never re-composites the card as the finger
            // moves — the cheap path for the A8. Cards still respond to focus;
            // their own glow/border (drawn off \.isFocused) still shows.
            content.buttonStyle(FlatCardButtonStyle(onPressChanged: onPressChanged))
        }
    }
}

/// Apple TV theme, parallax OFF: focus is a plain scale (like Classic's
/// PlainCardButtonStyle) with no native platter — so there's no per-frame tilt
/// recomposition of the focused poster. The card's own focus glow/border still
/// render (they read `\.isFocused`, which this style leaves intact).
struct FlatCardButtonStyle: ButtonStyle {
    var onPressChanged: ((Bool) -> Void)? = nil

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, onPressChanged: onPressChanged)
    }

    private struct Chrome: View {
        @Environment(\.isFocused) private var isFocused
        let configuration: ButtonStyle.Configuration
        let onPressChanged: ((Bool) -> Void)?

        var body: some View {
            configuration.label
                // Redesign: a clear lift (tvOS 1.05-1.1 range) replaces the ring.
                .focusLift(1.1, isFocused)
                .cardPressDip(configuration.isPressed)
                .onChange(of: configuration.isPressed) { _, pressed in
                    onPressChanged?(pressed)
                }
        }
    }
}

extension View {
    /// Apply to Buttons whose label is a media card (poster / landscape).
    func mediaCardButtonStyle(onPressChanged: ((Bool) -> Void)? = nil) -> some View {
        modifier(MediaCardButtonStyleModifier(onPressChanged: onPressChanged))
    }
}

/// Borderless button wrapper so cards manage their own focus visuals.
struct PlainCardButtonStyle: ButtonStyle {
    /// Reports Select press begin/end so screens can pause state changes that
    /// would re-render mid-hold and break context-menu long presses.
    var onPressChanged: ((Bool) -> Void)? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .cardPressDip(configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                onPressChanged?(pressed)
            }
    }
}

/// The shared Select-press feedback for a card button style. Every theme that
/// suppresses the native tvOS platter (Classic, Onyx, Cinematic, Marquee,
/// Streamline, and Apple TV with parallax off) draws its own press, so they all
/// go through this: the same dip, the same curve, and **nothing at all** when
/// "Button animations" is off or Reduce Motion is on. Before this, Marquee and
/// Streamline cards had no press response whatsoever and Onyx/Cinematic dipped
/// regardless of the setting.
private struct CardPressDip: ViewModifier {
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    let isPressed: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(perf.buttonAnimationsEffective && isPressed ? FusionFocus.pressScale : 1)
            .animation(perf.buttonMotion(FusionFocus.pressAnimation), value: isPressed)
    }
}

/// The one focus-motion vocabulary the whole app speaks.
///
/// Every focusable element picks a ROLE here instead of writing its own
/// `.scaleEffect(isFocused ? 1.0x : 1)`. A poster therefore lifts by the same
/// amount in Classic, Apple TV, Cinematic, Theater, Aurora, Onyx, Marquee,
/// Streamline and Stremio — and in any theme added later — and settles on the
/// same curve, because they all go through `View.focusLift(_:_:)`.
///
/// Roles differ from ONE ANOTHER on purpose: a 300pt poster and a 72pt
/// settings row should not grow by the same fraction. What they never differ
/// by is which theme happens to be on screen.
///
/// Adding a theme? Don't add scales — reuse these roles and the theme
/// automatically inherits the app's focus behaviour, the "Focus zoom"
/// performance switch and Reduce Motion.
enum OrivioFocus {
    /// Full-width list rows: settings rows, side-panel rows, dropdown options.
    static let row: CGFloat = 1.02
    /// The default for anything card-shaped: posters, tiles, episode cards,
    /// chips, pills and ordinary buttons.
    static let card: CGFloat = 1.05
    /// Small circular icon controls — trash, reorder, player transport, keypad
    /// keys. Small targets need a larger fraction to read as focused at all.
    static let control: CGFloat = 1.08
    /// Deliberately-large focus targets: profile avatars and their tiles.
    static let avatar: CGFloat = 1.12
    /// Carousel position dots — tiny, so they take the largest scale.
    static let dot: CGFloat = 1.4

    /// The single curve every focus move settles on, app-wide.
    static let animation: Animation = FusionFocus.liftAnimation
}

/// The shared focus lift for a themed card/tile: the theme's own scale, but
/// gated by "Cards spring slightly larger when focused" + Reduce Motion, and
/// animated on one curve so a focus move settles at the same rate in every
/// theme. The `.animation` also carries the card's focus ring / colour change,
/// so under Reduce Motion those snap instead of easing.
private struct FocusLift: ViewModifier {
    @ObservedObject private var perf = PerformanceSettingsStore.shared
    let scale: CGFloat
    let focused: Bool
    let animation: Animation

    func body(content: Content) -> some View {
        content
            .scaleEffect(perf.focusScale(scale, focused))
            .animation(perf.motion(animation), value: focused)
    }
}

/// Applies an external `.focused(_:)` binding only when one is supplied, so a
/// reusable card can accept an optional focus binding from its parent.
/// (Was duplicated verbatim as MaxExternalFocus and HuluExternalFocus.)
private struct OptionalExternalFocus: ViewModifier {
    let binding: FocusState<Bool>.Binding?
    func body(content: Content) -> some View {
        if let binding { content.focused(binding) } else { content }
    }
}

extension View {
    /// Attach `binding` with `.focused(_:)` when it exists, otherwise no-op.
    func externalFocus(_ binding: FocusState<Bool>.Binding?) -> some View {
        modifier(OptionalExternalFocus(binding: binding))
    }
}

extension View {
    /// Apply inside a card `ButtonStyle.makeBody` to get the shared press dip.
    func cardPressDip(_ isPressed: Bool) -> some View {
        modifier(CardPressDip(isPressed: isPressed))
    }

    /// Replaces a hand-rolled `.scaleEffect(focused ? x : 1)` +
    /// `.animation(…, value: focused)` pair so the themes ported from other
    /// apps (Marquee, Streamline, Onyx, Cinematic, Aurora) obey the same
    /// performance switches Classic and Apple TV always have.
    func focusLift(_ scale: CGFloat, _ focused: Bool,
                   animation: Animation = FusionFocus.liftAnimation) -> some View {
        modifier(FocusLift(scale: scale, focused: focused, animation: animation))
    }
}

// MARK: - Badges & meta

/// A `•` separator dot for meta lines (APK style).
struct MetaDot: View {
    @EnvironmentObject private var theme: ThemeManager
    var body: some View {
        Text("•")
            .font(.system(size: 22, weight: .medium))
            .foregroundStyle(theme.palette.textTertiary)
    }
}

/// A meta-line text segment styled like the APK's "Type • Genre • Year" line.
struct MetaDotText: View {
    @EnvironmentObject private var theme: ThemeManager
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 22, weight: .medium))
            .foregroundStyle(theme.palette.textSecondary)
    }
}

/// A dot-separated meta line ("A • B • C"), optionally ending with an IMDb badge.
/// Matches the APK's detail/home meta rows.
struct MetaLine: View {
    let segments: [String]
    var imdbRating: String? = nil

    var body: some View {
        HStack(spacing: OrivioSpacing.sm) {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, seg in
                if index > 0 { MetaDot() }
                MetaDotText(seg)
            }
            if let imdbRating {
                if !segments.isEmpty { MetaDot() }
                ImdbBadge(rating: imdbRating)
            }
        }
    }
}

struct ContentRatingBadge: View {
    let rating: String

    var body: some View {
        Text(rating)
            .font(.system(size: 21, weight: .heavy))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(.white.opacity(0.5), lineWidth: 1)
            )
    }
}

struct MetaBadge: View {
    let text: String
    // `.primary` == white under Classic's forced-dark scheme (identical to
    // the old hardcoded white) and flips dark in ATV light mode.
    var tint: Color = .primary.opacity(0.14)
    var textColor: Color = .primary

    var body: some View {
        Text(text)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(textColor)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Small "watched" checkmark chip shown on poster/landscape cards.
struct WatchedBadge: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 20, weight: .heavy))
            .foregroundStyle(.white)
            .padding(9)
            .background(Circle().fill(OrivioPrimitives.success))
            // The white ring provides the contrast; no shadow — each shadow is
            // an offscreen pass, and one rides on EVERY watched card in a row.
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 2))
    }
}

/// Small star-rating chip (e.g. "★ 8.4") shown on episode cards.
struct RatingBadge: View {
    let rating: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "star.fill")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(OrivioPrimitives.imdb)
            Text(rating)
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.black.opacity(0.65), in: Capsule())
    }
}

/// A row of MDBList source ratings (IMDb, TMDB, RT, Metacritic, …), each a
/// small labeled chip. Mirrors the Android hero `MDBListRatingsRow`.
struct MDBListRatingsRow: View {
    @EnvironmentObject private var theme: ThemeManager
    let entries: [MDBListRatingEntry]

    var body: some View {
        HStack(spacing: OrivioSpacing.md) {
            ForEach(entries) { entry in
                HStack(spacing: 6) {
                    Text(entry.provider.label)
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(theme.palette.textPrimary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(theme.palette.secondary.opacity(0.22),
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    Text(entry.text)
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(theme.palette.textSecondary)
                }
            }
        }
    }
}

struct ImdbBadge: View {
    let rating: String

    var body: some View {
        HStack(spacing: 7) {
            Text("IMDb")
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(.black)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(OrivioPrimitives.imdb, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            Text(rating)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.primary)
        }
    }
}

// MARK: - Section header

struct RowHeader: View {
    @EnvironmentObject private var theme: ThemeManager
    let title: String

    var body: some View {
        // nTV redesign (build 59): row titles a step larger and bolder, so
        // the page reads as clear sections from the sofa now that the posters
        // carry no captions at rest.
        Text(NTVFrench.catalogTitle(title))
            .font(theme.palette.id == NTVDesign.palette.id
                  ? .system(size: 36, weight: .bold) : FusionType.moduleHeading(theme.font))
            .foregroundStyle(theme.palette.textPrimary)
            .padding(.leading, theme.palette.id == NTVDesign.palette.id
                     ? NTVViewport.horizontalInset : OrivioSpacing.huge)
    }
}

/// The margin of a page's content: the one its titles (`RowHeader`) have.
private struct PageInset: ViewModifier {
    @EnvironmentObject private var theme: ThemeManager
    let edges: Edge.Set

    func body(content: Content) -> some View {
        content.padding(edges, theme.palette.id == NTVDesign.palette.id
                        ? NTVViewport.horizontalInset : OrivioSpacing.huge)
    }
}

extension View {
    func pageInset(_ edges: Edge.Set = .horizontal) -> some View { modifier(PageInset(edges: edges)) }
}

/// A titled group (header + content) that separates a labelled grid/list, the
/// same Movies/Shows split the Search screen uses. Owns its horizontal padding
/// so the content lines up under the header, and is its own focus section so
/// up/down moves cleanly between groups.
struct LibrarySection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: OrivioSpacing.md) {
            RowHeader(title: title)
            content
                .pageInset()
        }
        .focusSection()
    }
}

// MARK: - Hero gradients (ported from Orivio's ModernHeroGradientLayer)

struct HeroGradient: View {
    let background: Color
    var fullBleed: Bool = false
    var protectsText: Bool = false
    /// Light appearance (Apple TV theme only — Classic is always dark): the
    /// dark-tuned scrim opacities read as fog when the background is white,
    /// so light mode uses tighter ramps that leave the art vivid.
    @Environment(\.colorScheme) private var scheme
    private var isLight: Bool { scheme == .light }

    var body: some View {
        ZStack {
            LinearGradient(
                stops: protectsText
                    ? [
                        // Dark under the text column, then an eased ramp:
                        // a single steep step drew a vertical edge on the art.
                        .init(color: background.opacity(0.94), location: 0),
                        .init(color: background.opacity(0.88), location: 0.28),
                        .init(color: background.opacity(0.72), location: 0.46),
                        .init(color: background.opacity(0.46), location: 0.62),
                        .init(color: background.opacity(0.22), location: 0.78),
                        .init(color: background.opacity(0.08), location: 0.90),
                        .init(color: background.opacity(0), location: 1)
                    ]
                    : isLight
                    ? [
                        .init(color: background, location: 0),
                        .init(color: background.opacity(0.86), location: 0.20),
                        .init(color: background.opacity(0.50), location: 0.42),
                        .init(color: background.opacity(0.12), location: 0.62),
                        .init(color: .clear, location: 0.78)
                    ]
                    : [
                        .init(color: background, location: 0),
                        .init(color: background.opacity(0.86), location: 0.22),
                        .init(color: background.opacity(0.56), location: 0.46),
                        .init(color: background.opacity(0.16), location: 0.76),
                        .init(color: .clear, location: 1)
                    ],
                startPoint: .leading,
                endPoint: protectsText ? .trailing : UnitPoint(x: fullBleed ? 0.65 : 0.45, y: 0.5)
            )
            LinearGradient(
                stops: isLight
                    ? [
                        .init(color: .clear, location: 0),
                        .init(color: .clear, location: 0.38),
                        .init(color: background.opacity(0.40), location: 0.62),
                        .init(color: background.opacity(0.80), location: 0.85),
                        .init(color: background, location: 1)
                    ]
                    : [
                        .init(color: .clear, location: 0),
                        .init(color: background.opacity(0.25), location: 0.4),
                        .init(color: background.opacity(0.65), location: 0.75),
                        .init(color: background, location: 1)
                    ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

// MARK: - Loading / error states

/// An invisible 1pt focusable. Put one in any state that would otherwise have
/// NO focusable view (loading screens, QR sign-in pages): with nothing focused
/// the tvOS focus engine has no responder, so `.onExitCommand` never fires and
/// a Menu press falls through to the system — suspending the app at a root, or
/// bypassing a page's own Back handling.
struct FocusAnchor: View {
    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .focusable()
            .accessibilityHidden(true)
    }
}

struct OrivioLoadingView: View {
    @EnvironmentObject private var theme: ThemeManager
    var label: String = "Chargement"
    /// Hold focus while this is the only thing on screen (see FocusAnchor).
    var holdsFocus: Bool = false

    var body: some View {
        VStack(spacing: OrivioSpacing.lg) {
            if holdsFocus { FocusAnchor() }
            ProgressView()
                .tint(theme.palette.secondary)
                .scaleEffect(1.4)
            Text(label)
                .font(.system(size: 24))
                .foregroundStyle(theme.palette.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct OrivioEmptyState: View {
    @EnvironmentObject private var theme: ThemeManager
    let icon: String
    let title: String
    let message: String
    /// Hold focus while this is the only thing on a PUSHED screen: with
    /// nothing focusable, Menu never reaches `.onExitCommand` and suspends
    /// the app instead of popping the page (see FocusAnchor).
    var holdsFocus: Bool = false

    var body: some View {
        VStack(spacing: OrivioSpacing.md) {
            if holdsFocus { FocusAnchor() }
            Image(systemName: icon)
                .font(.system(size: 60))
                .foregroundStyle(theme.palette.textTertiary)
            Text(title)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(theme.palette.textPrimary)
            Text(message)
                .font(.system(size: 23))
                .foregroundStyle(theme.palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 700)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Formatting helpers

enum DateFormat {
    /// The app speaks French whatever the Apple TV's own language is.
    private static let french = Locale(identifier: "fr_FR")
    private static let isoWithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private static let plainDate: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "UTC"); f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
    private static let output: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .long; f.timeStyle = .none; f.locale = french; return f
    }()

    private static let mediumOutput: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; f.locale = french; return f
    }()
    private static let mediumOutputUTC: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none
        f.timeZone = TimeZone(identifier: "UTC"); f.locale = french; return f
    }()

    /// An episode's original air date, medium style ("6 janv. 2025").
    ///
    /// A DATE-ONLY value — TMDB's plain `yyyy-MM-dd`, or an ISO stamp at
    /// exactly midnight UTC, which is how add-ons write a bare date — is shown
    /// as that calendar date. Formatted in the viewer's zone, every one of
    /// those lands a day EARLY anywhere west of Greenwich. A stamp carrying a
    /// real air time is shown in the viewer's zone, where it airs for them.
    static func airDate(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if let known = airDates.object(forKey: raw as NSString) { return known as String }
        guard let text = formattedAirDate(raw) else { return nil }
        airDates.setObject(text as NSString, forKey: raw as NSString)
        return text
    }
    /// The visible episodes ask for theirs on every pass of the series page.
    private static let airDates: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 512
        return cache
    }()

    private static func formattedAirDate(_ raw: String) -> String? {
        if raw.count == 10, let date = plainDate.date(from: raw) {
            return mediumOutputUTC.string(from: date)
        }
        guard let date = isoWithFraction.date(from: raw) ?? iso.date(from: raw)
                ?? plainDate.date(from: String(raw.prefix(10))) else { return nil }
        let utcMidnight = Int(date.timeIntervalSince1970) % 86_400 == 0
        return (utcMidnight ? mediumOutputUTC : mediumOutput).string(from: date)
    }

    /// French long date ("5 juillet 2026") from an ISO date or a plain
    /// `yyyy-MM-dd`. Returns nil if unparseable/empty.
    static func releaseDate(_ isoDate: String?) -> String? {
        guard let isoDate, !isoDate.isEmpty else { return nil }
        let date = isoWithFraction.date(from: isoDate)
            ?? iso.date(from: isoDate)
            ?? plainDate.date(from: String(isoDate.prefix(10)))
        return date.map { output.string(from: $0) }
    }
}

enum TimeFormat {
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    static func signedDelta(_ seconds: Double) -> String {
        let sign = seconds < 0 ? "-" : "+"
        return sign + clock(abs(seconds))
    }
}

// MARK: - Toasts (§54)

/// Lightweight app-wide toast center for browsing-side confirmations
/// (Added to Library, Marked Watched, Rating Saved…). Separate from the
/// player's own `toast`. Auto-dismisses after `FusionMotion.toastVisibleSeconds`.
@MainActor
final class ToastCenter: ObservableObject {
    static let shared = ToastCenter()
    @Published var message: String?
    @Published var icon: String?
    private var task: Task<Void, Never>?

    func show(_ message: String, icon: String? = nil) {
        withAnimation(FusionMotion.toastEnter) {
            self.message = message
            self.icon = icon
        }
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(FusionMotion.toastVisibleSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(FusionMotion.toastExit) { self?.message = nil }
        }
    }
}

/// Lower-center toast (§54): dark glass pill, white text, optional accent icon.
/// Never takes focus. Hosted at the app root; only renders in the Fusion theme.
struct FusionToastHost: View {
    @EnvironmentObject private var theme: ThemeManager
    @ObservedObject private var center = ToastCenter.shared

    var body: some View {
        VStack {
            Spacer()
            if let message = center.message {
                HStack(spacing: OrivioSpacing.sm) {
                    if let icon = center.icon {
                        Image(systemName: icon)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(theme.palette.secondary)
                    }
                    Text(message)
                        .font(FusionType.button(theme.font))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, OrivioSpacing.xl)
                .padding(.vertical, OrivioSpacing.md)
                .atvGlass(in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                .padding(.bottom, OrivioSpacing.huge)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Shared themed card row

// NOTE: `ThemedCardRow` lived here — "the horizontal card strip every themed
// home builds" — along with `View.focusExpand` and the `FocusExpand` modifier it
// drove. It had ZERO call sites: the 210->560pt focused-card growth belonged to
// the themes that were retired in the glass redesign, and the four rows that
// remain (HomePosterRow, ContinueWatchingRow, and the two collection rows) each
// build their own strip. `FusionMotion.rowExpand`, whose comment recorded a real
// fix for a spring that visibly wobbled, went with it.


// MARK: - Shared content-rating lookup

extension View {
    /// Keep `rating` in sync with the TMDB certification ("TV-MA", "PG-13") for
    /// the item a hero is showing.
    ///
    /// Every hero in the app needed this and each carried its own copy of the
    /// same `loadContentRating()` — seven of them, differing only in how they
    /// reached the item. The staleness guard each one hand-rolled ("is this
    /// still the item I fetched for?") is what `.task(id:)` already does: it
    /// cancels the in-flight fetch when the id changes, so a slow lookup can't
    /// land on the next title.
    ///
    /// Collections have no certification and are skipped.
    func contentRating(for item: MetaItem?, into rating: Binding<String?>) -> some View {
        task(id: item?.id) {
            guard let item, item.type != "collection" else {
                rating.wrappedValue = nil
                return
            }
            let value = await TMDBService.contentRating(imdbID: item.id, type: item.type)
            guard !Task.isCancelled else { return }
            rating.wrappedValue = value
        }
    }
}
