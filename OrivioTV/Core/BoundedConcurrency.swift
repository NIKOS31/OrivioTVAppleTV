import Foundation

/// Runs `work` over `items` with at most `limit` tasks in flight, returning the
/// results in the ORIGINAL order of `items`.
/// A cancelled sweep returns no results: a partial compacted array could
/// otherwise pair later metadata with an earlier item's index at the caller.
///
/// Every addon sweep in the app used to be an unbounded `withTaskGroup` — one
/// task per addon (or per catalog). That is fine for the ~5 addons a default
/// install has, but an account with 40–60 installed addons turned a single Home
/// load into 300+ simultaneous URLSession requests, each holding its response
/// buffer, all landing on the main actor at once. On an Apple TV that is a
/// jetsam kill, not a slow load. Capping the window keeps peak memory flat and
/// barely costs wall-clock time: the tail is dominated by the slowest addon,
/// not by how many start at t=0.
///
/// `onResult` hears each result as it lands, for a caller that can show it
/// without waiting for the slowest one.
func boundedConcurrentMap<Item: Sendable, Result: Sendable>(
    _ items: [Item],
    limit: Int,
    onResult: (@Sendable (Int, Result) async -> Void)? = nil,
    _ work: @escaping @Sendable (Item) async -> Result
) async -> [Result] {
    guard !items.isEmpty else { return [] }
    let window = max(1, min(limit, items.count))

    return await withTaskGroup(of: (Int, Result).self) { group in
        var results = [Result?](repeating: nil, count: items.count)
        var next = 0

        // Prime the window, then top it back up as each task finishes so there
        // are never more than `window` requests outstanding.
        while next < window, !Task.isCancelled {
            let index = next
            let item = items[index]
            group.addTask { (index, await work(item)) }
            next += 1
        }
        for await (index, value) in group {
            results[index] = value
            if next < items.count, !Task.isCancelled {
                let nextIndex = next
                let item = items[nextIndex]
                group.addTask { (nextIndex, await work(item)) }
                next += 1
            }
            if let onResult, !Task.isCancelled { await onResult(index, value) }
        }
        guard !Task.isCancelled else { return [] }
        return results.compactMap { $0 }
    }
}

/// Like `boundedConcurrentMap`, for a caller that cannot wait for a hung
/// provider. From each deadline on, `enough` says whether what has arrived will
/// do; if so the stragglers are cancelled and left out. Results keep the order
/// of `items`; `complete` tells whether every provider answered.
func patientConcurrentMap<Item: Sendable, Result: Sendable>(
    _ items: [Item],
    limit: Int,
    deadlines: [Duration],
    enough: @escaping @Sendable (_ arrived: [Result], _ deadline: Int) -> Bool,
    _ work: @escaping @Sendable (Item) async -> Result
) async -> (results: [Result], complete: Bool) {
    guard !items.isEmpty else { return ([], true) }
    let window = max(1, min(limit, items.count))

    return await withTaskGroup(of: (index: Int, value: Result?).self) { group in
        var results = [Result?](repeating: nil, count: items.count)
        var next = 0, finished = 0, passed = -1

        while next < window, !Task.isCancelled {
            let index = next
            let item = items[index]
            group.addTask { (index, await work(item)) }
            next += 1
        }
        for (number, deadline) in deadlines.enumerated() {
            group.addTask {
                try? await Task.sleep(for: deadline)
                return (number, nil)
            }
        }
        for await event in group {
            if let value = event.value {
                results[event.index] = value
                finished += 1
                if next < items.count, !Task.isCancelled {
                    let nextIndex = next
                    let item = items[nextIndex]
                    group.addTask { (nextIndex, await work(item)) }
                    next += 1
                }
            } else {
                passed = max(passed, event.index)
            }
            if finished == items.count || Task.isCancelled { break }
            if passed >= 0, enough(results.compactMap { $0 }, passed) { break }
        }
        group.cancelAll()
        guard !Task.isCancelled else { return ([], false) }
        return (results.compactMap { $0 }, finished == items.count)
    }
}

/// Asks providers in order of preference without letting a hung one hold the
/// screen: the next is asked as soon as one has nothing more to offer, or after
/// `patience`. The first complete answer wins; failing that, the partial one of
/// the best ranked provider.
func firstUsefulAnswer<Item: Sendable, Answer: Sendable>(
    _ items: [Item],
    patience: Duration = .seconds(3),
    isComplete: @escaping @Sendable (Answer) -> Bool,
    _ ask: @escaping @Sendable (Item) async -> Answer?
) async -> Answer? {
    await withTaskGroup(of: (index: Int, answer: Answer?, late: Bool).self) { group -> Answer? in
        var next = 0, waiting = 0
        var partial: (index: Int, answer: Answer)?
        var askNext = true
        while true {
            if askNext, next < items.count, !Task.isCancelled {
                let index = next
                let item = items[index]
                group.addTask { (index, await ask(item), false) }
                group.addTask {
                    try? await Task.sleep(for: patience)
                    return (index, nil, true)
                }
                next += 1
                waiting += 1
            }
            guard waiting > 0, let event = await group.next() else { break }
            if event.late {
                // Only for the last one asked: the others had their turn.
                askNext = event.index == next - 1
                continue
            }
            waiting -= 1
            if let answer = event.answer {
                if isComplete(answer) {
                    group.cancelAll()
                    return answer
                }
                if partial == nil || event.index < partial!.index { partial = (event.index, answer) }
            }
            askNext = true
        }
        group.cancelAll()
        return Task.isCancelled ? nil : partial?.answer
    }
}

/// Providers answer in any order; a screen shows them without waiting for the
/// slowest one (a hung host keeps its request for 20 s). While patient, only
/// the leading providers that have all answered are released, so the ranking
/// holds. Once patience ends, whatever arrived is released and later answers
/// follow: nothing already on screen moves.
struct NTVOrderedArrivals<Value> {
    private var held: [Int: Value] = [:]
    private var next = 0
    private var patient = true

    /// The values that may be shown now, in order.
    mutating func receive(_ value: Value, at index: Int) -> [Value] {
        held[index] = value
        return release()
    }

    mutating func stopWaiting() -> [Value] {
        patient = false
        return release()
    }

    private mutating func release() -> [Value] {
        var ready: [Value] = []
        while let value = held.removeValue(forKey: next) {
            ready.append(value)
            next += 1
        }
        guard !patient else { return ready }
        for index in held.keys.sorted() {
            if let value = held.removeValue(forKey: index) { ready.append(value) }
        }
        return ready
    }
}

/// Concurrency ceilings for the addon sweeps. Sized so a big install stays
/// within a couple of hundred MB of peak transfer buffers while still
/// saturating a typical connection.
enum AddonSweepLimits {
    /// Manifest fetches (login pull, launch refresh). Small responses, but one
    /// per installed addon.
    static var manifests: Int {
        PerformanceProfile.isLowPower ? 4 : 6
    }
    /// Home catalog rows. The heaviest payloads in the app (a catalog page is
    /// easily 100s of KB) and every result is retained for the whole load.
    static var catalogs: Int {
        if PerformanceProfile.isLowPower { return 3 }
        if PerformanceProfile.isMidPower { return 4 }
        return 6
    }
    /// Per-title stream sweeps. Higher than the others because the user is
    /// actively waiting on this one and responses are small.
    static var streams: Int {
        PerformanceProfile.isLowPower ? 5 : 8
    }
    /// Plugin scrapers. Lowest of the lot: each concurrent run stands up its own
    /// JSContext, which costs orders of magnitude more than an HTTP request.
    static var plugins: Int {
        if PerformanceProfile.isLowPower { return 2 }
        if PerformanceProfile.isMidPower { return 3 }
        return 4
    }
    /// Hard ceiling on Home rows regardless of how many catalogs the installed
    /// addons declare. Row layouts build their rows EAGERLY (a non-lazy VStack,
    /// so the LazyHStacks inside keep their scroll position), so an account
    /// with 50 addons would otherwise materialize 300 rows up front and take
    /// the focus engine down with it. Rows past the cap are still reachable
    /// from Discover / See All; the user can also reorder Home in
    /// Settings → Layout to pull a specific catalog into the visible set.
    static var maxHomeRows: Int {
        PerformanceProfile.isLowPower ? 42 : 60
    }
}
