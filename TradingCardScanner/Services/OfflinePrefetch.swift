import Foundation
import Network

/// Each kind of data that may be downloaded ahead of need has its own switch.
///
/// A switch is on only when the build sets its Info.plist value to `enabled`.
/// No shipped configuration sets one. Turning a switch on is an engineering
/// change; it is not evidence that the provider permits that use. The release
/// gates in docs/plans/proactive-offline-caching.md decide that.
enum OfflinePrefetchSource: String, CaseIterable, Sendable {
    /// Whole groups of the app's R2 price feed (TCGplayer-derived via TCGCSV).
    case priceFeedGroups = "OFFLINE_PREFETCH_PRICE_FEED"
    /// A compact Magic price table built from Scryfall bulk data
    /// (`MagicBulkPricePrefetcher`).
    case magicBulkPrices = "OFFLINE_PREFETCH_MAGIC_BULK"
    /// Card details beyond the signed catalog. Not built yet.
    case cardDetails = "OFFLINE_PREFETCH_CARD_DETAILS"
    /// Small artwork thumbnails. Not built yet.
    case artworkThumbnails = "OFFLINE_PREFETCH_THUMBNAILS"

    var label: String {
        switch self {
        case .priceFeedGroups: "Price feed groups"
        case .magicBulkPrices: "Magic bulk prices"
        case .cardDetails: "Card details"
        case .artworkThumbnails: "Artwork thumbnails"
        }
    }

    func isEnabled(in bundle: Bundle = .main) -> Bool {
        (bundle.object(forInfoDictionaryKey: rawValue) as? String)?
            .trimmingCharacters(in: .whitespaces).lowercased() == "enabled"
    }
}

/// When prefetching may run. Large downloads are Wi-Fi only: the active path
/// must use a Wi-Fi interface, so a cellular path the system does not mark
/// expensive (an unlimited plan, say) is still refused.
struct OfflinePrefetchConditions: Sendable, Equatable {
    var isNetworkSatisfied: Bool
    var isExpensive: Bool
    var isConstrained: Bool
    var isLowPowerMode: Bool
    /// The active path uses a Wi-Fi interface. Defaults to true so fixtures
    /// describe Wi-Fi unless they say otherwise; `current()` always sets it.
    var usesWiFi = true

    var allowsPrefetch: Bool {
        isNetworkSatisfied && usesWiFi && !isExpensive && !isConstrained && !isLowPowerMode
    }

    static func current() async -> OfflinePrefetchConditions {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let monitor = NWPathMonitor()
        let path: NWPath = await withCheckedContinuation { continuation in
            let resumed = LockedFlag()
            monitor.pathUpdateHandler = { path in
                guard resumed.setOnce() else { return }
                monitor.cancel()
                continuation.resume(returning: path)
            }
            monitor.start(queue: DispatchQueue(label: "TradingCardScanner.OfflinePrefetchConditions"))
        }
        return OfflinePrefetchConditions(isNetworkSatisfied: path.status == .satisfied,
                                         isExpensive: path.isExpensive, isConstrained: path.isConstrained,
                                         isLowPowerMode: lowPower, usesWiFi: path.usesInterfaceType(.wifi))
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isSet = false
    func setOnce() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !isSet else { return false }
        isSet = true
        return true
    }
}

/// What one prefetch pass did. Persisted so diagnostics can show the last one.
struct OfflinePrefetchRunSummary: Codable, Sendable, Equatable {
    enum StopReason: String, Codable, Sendable {
        case finished
        case disabled
        case conditions
        case storageBudget
        case groupCacheFull
        case feedUnavailable
        case preempted
        /// Newer prices than this run's download already exist, so the
        /// download was discarded rather than saved over them.
        case superseded
    }

    var finishedAt: Date
    var stopReason: StopReason
    var downloadedGroups = 0
    var downloadedBytes = 0
    var currentGroups = 0
    var skippedInUse = 0
    var failedGroups = 0
    /// Magic price table runs only: the table's bulk `updated_at` and row
    /// count after the run. Optional so earlier saved summaries still decode.
    var tableCapturedAt: Date?
    var tablePrintings: Int?

    var label: String {
        switch stopReason {
        case .finished: "Finished"
        case .disabled: "Off in this build"
        case .conditions: "Waiting for Wi-Fi"
        case .storageBudget: "Stopped at the storage limit"
        case .groupCacheFull: "Stopped: price group space is full"
        case .feedUnavailable: "Price feed unavailable"
        case .preempted: "Paused for the app"
        case .superseded: "Stopped: newer prices exist"
        }
    }

    static let defaultsKey = "OfflinePrefetch.lastPriceFeedRun.v1"
    static let magicBulkDefaultsKey = "OfflinePrefetch.lastMagicBulkRun.v1"

    static func load(from defaults: UserDefaults = .standard, key: String = defaultsKey) -> Self? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    func save(to defaults: UserDefaults = .standard, key: String = Self.defaultsKey) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: key) }
    }
}

/// Rechecks a running prefetch, so a run that started on Wi-Fi with room to
/// spare stops cleanly when either changes. Shared by
/// `OfflinePriceFeedPrefetcher` and `MagicBulkPricePrefetcher`.
///
/// - Conditions (a Wi-Fi interface, no expensive or constrained network, no
///   Low Power Mode) are read on every check that includes them. Checks run
///   between steps or on a timer; they do not watch the network continuously.
/// - Replaceable storage is measured on disk again once `remeasureInterval`
///   has passed, or when a check asks for it, so catalogs and caches that
///   other work grew at the same time count against the allowance. Bytes
///   the run charged since the last measurement count on top of it until a
///   measurement sees them on disk.
/// - A check passes only if measured bytes, plus bytes charged since that
///   measurement, plus the bytes the caller is about to use (temporary files
///   included) stay within the budget minus its margin.
/// - The first failure is kept: `stopReason` for the run's summary, and
///   `stopFlag` for synchronous work (table ingestion) that cannot await.
///   Callers stop with that reason and keep their resume state.
@MainActor
final class OfflinePrefetchRunGuard {
    typealias StopReason = OfflinePrefetchRunSummary.StopReason

    /// Budget minus margin: the most replaceable data a run may leave behind
    /// or hold at any moment.
    let limitBytes: Int
    let remeasureInterval: Duration
    private let conditions: () async -> OfflinePrefetchConditions
    private let replaceableBytes: () async -> Int
    private let clock = ContinuousClock()
    private var measurement: (bytes: Int, at: ContinuousClock.Instant)?
    private var chargedSinceMeasurement = 0
    private(set) var stopReason: StopReason?
    nonisolated let stopFlag = OfflinePrefetchStopFlag()

    init(conditions: @escaping () async -> OfflinePrefetchConditions,
         replaceableBytes: @escaping () async -> Int,
         budgetBytes: Int, marginBytes: Int, remeasureInterval: Duration = .seconds(10)) {
        self.conditions = conditions
        self.replaceableBytes = replaceableBytes
        limitBytes = budgetBytes - marginBytes
        self.remeasureInterval = remeasureInterval
    }

    /// Nil when the run may go on. `reserving` is the storage the next step
    /// may add above what is measured; nil skips the storage check.
    /// `conditions: false` skips the network and power check, for local work
    /// such as replacing a file that is already downloaded.
    func check(reserving bytes: Int?, conditions includeConditions: Bool = true,
               remeasure: Bool = false) async -> StopReason? {
        if let stopReason { return stopReason }
        if includeConditions, !(await conditions()).allowsPrefetch { return trip(.conditions) }
        guard let bytes else { return nil }
        if remeasure || measurement.map({ clock.now - $0.at >= remeasureInterval }) ?? true {
            let measured = await replaceableBytes()
            measurement = (measured, clock.now)
            chargedSinceMeasurement = 0
        }
        if let stopReason { return stopReason }
        guard (measurement?.bytes ?? 0) + chargedSinceMeasurement + bytes <= limitBytes else {
            return trip(.storageBudget)
        }
        return nil
    }

    /// Records bytes the run stored, until the next measurement sees them.
    func charge(_ bytes: Int) { chargedSinceMeasurement += bytes }

    /// Checks every `interval`, measuring storage each time, while a long
    /// step runs. Calls `onStop` once if a check fails. Cancel the returned
    /// task when the step ends.
    func watch(every interval: Duration, reserving bytes: @escaping @MainActor () -> Int,
               onStop: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                if await self.check(reserving: bytes(), remeasure: true) != nil {
                    onStop()
                    return
                }
            }
        }
    }

    private func trip(_ reason: StopReason) -> StopReason {
        stopReason = reason
        stopFlag.raise()
        return reason
    }
}

/// Raised once when a run guard stops a run. Safe to read from any thread.
final class OfflinePrefetchStopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var isRaised: Bool { lock.withLock { raised } }
    fileprivate func raise() { lock.withLock { raised = true } }
}

/// Fills the price-group cache ahead of need, one verified group at a time.
///
/// - Writes only speculative group files. Prices are still resolved by the
///   normal lookup, with its mapping and catalog-authority checks, when shown.
/// - Never writes collection prices, saved quotes or portfolio history.
/// - Wi-Fi for the whole run: conditions are rechecked before every group
///   download (`OfflinePrefetchRunGuard`), and a run stops with
///   `.conditions` when the device moves to cellular, a constrained network
///   or Low Power Mode. A group already downloading finishes first (a group
///   is at most 16 MB); the next one is not started.
/// - Stops before replaceable data would pass the 300 MB budget minus the
///   margin. Storage is measured on disk at the start and again every
///   `remeasureInterval` during the run, so catalogs and caches growing from
///   other work count. Each group is charged twice its raw size until a
///   measurement sees it: the stored copy (whose atomic-write temporary
///   becomes that copy) plus a possible HTTP-cache copy. The margin covers
///   growth between measurements.
/// - Never saves a superseded build: after a group downloads and before it is
///   saved, the source rechecks the published build and discards the group
///   if a newer one exists; the run then stops with `.superseded`.
/// - Evicts nothing: a group that does not fit in free group-cache space is
///   refused (`TCGCSVSnapshotFiles`), so groups in use are never displaced.
/// - Resumes on the next run: groups already at the current build are skipped.
enum OfflinePriceFeedPrefetcher {
    /// Room kept under the budget for catalogs and caches that grow between
    /// measurements, and for one atomic write's temporary file (a group is at
    /// most 16 MB).
    static let budgetMarginBytes = 20 * 1_000 * 1_000
    /// The stored group plus a possible copy in the shared HTTP cache.
    static let overheadFactor = 2
    /// How often storage is measured again during a run.
    static let remeasureInterval: Duration = .seconds(10)

    @MainActor
    static func run(
        source: TCGCSVProductPriceSource = .shared,
        isEnabled: Bool = OfflinePrefetchSource.priceFeedGroups.isEnabled(),
        conditions: @escaping () async -> OfflinePrefetchConditions = { await .current() },
        replaceableBytes: @escaping () async -> Int = OfflinePrefetchStorage.measureReplaceableBytes,
        budgetBytes: Int = OfflineAvailabilityReport.ReplaceableStorage.budgetBytes,
        remeasureInterval: Duration = OfflinePriceFeedPrefetcher.remeasureInterval,
        shouldContinue: () -> Bool,
        now: () -> Date = { .now }
    ) async -> OfflinePrefetchRunSummary {
        var summary = OfflinePrefetchRunSummary(finishedAt: now(), stopReason: .finished)
        func stop(_ reason: OfflinePrefetchRunSummary.StopReason) -> OfflinePrefetchRunSummary {
            summary.stopReason = reason
            summary.finishedAt = now()
            return summary
        }
        guard isEnabled else { return stop(.disabled) }
        let runGuard = OfflinePrefetchRunGuard(conditions: conditions, replaceableBytes: replaceableBytes,
                                               budgetBytes: budgetBytes, marginBytes: budgetMarginBytes,
                                               remeasureInterval: remeasureInterval)
        if let reason = await runGuard.check(reserving: nil) { return stop(reason) }
        guard shouldContinue(), !Task.isCancelled else { return stop(.preempted) }
        // Some room must be left before the feed is even asked.
        if let reason = await runGuard.check(reserving: 1, conditions: false) { return stop(reason) }

        let manifest: TCGCSVPriceManifest
        do {
            manifest = try await source.prefetchManifest()
        } catch {
            return stop(.feedUnavailable)
        }
        for entry in manifest.completeGroups {
            guard shouldContinue(), !Task.isCancelled else { return stop(.preempted) }
            // Stored groups are a little smaller than their raw files, so raw
            // size times the overhead factor is a safe upper bound.
            let charge = entry.byteCount * overheadFactor
            if let reason = await runGuard.check(reserving: charge) { return stop(reason) }
            do {
                switch try await source.prefetch(category: entry.category, group: entry.group, manifest: manifest) {
                case let .downloaded(byteCount):
                    runGuard.charge(charge)
                    summary.downloadedGroups += 1
                    summary.downloadedBytes += byteCount
                case .alreadyCurrent:
                    summary.currentGroups += 1
                case .inUse:
                    summary.skippedInUse += 1
                case .refusedForSpace:
                    return stop(.groupCacheFull)
                case .superseded:
                    // The next run starts from the newer manifest.
                    return stop(.superseded)
                }
            } catch is CancellationError {
                return stop(.preempted)
            } catch is URLError {
                return stop(.feedUnavailable)
            } catch PriceQuoteError.providerUnavailable {
                // An outage or a new feed build: the next run resumes.
                return stop(.feedUnavailable)
            } catch {
                summary.failedGroups += 1
            }
        }
        return stop(.finished)
    }
}

/// The on-disk measurement both prefetchers use by default.
enum OfflinePrefetchStorage {
    static func measureReplaceableBytes() async -> Int {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return await Task.detached(priority: .utility) {
            OfflineAvailabilityReport.measureReplaceableStorage(library: library).byteCount
        }.value
    }
}
