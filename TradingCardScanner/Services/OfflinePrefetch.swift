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

/// When prefetching may run. Large downloads are Wi-Fi only.
struct OfflinePrefetchConditions: Sendable, Equatable {
    var isNetworkSatisfied: Bool
    var isExpensive: Bool
    var isConstrained: Bool
    var isLowPowerMode: Bool

    var allowsPrefetch: Bool { isNetworkSatisfied && !isExpensive && !isConstrained && !isLowPowerMode }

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
                                         isLowPowerMode: lowPower)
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

/// Fills the price-group cache ahead of need, one verified group at a time.
///
/// - Writes only speculative group files. Prices are still resolved by the
///   normal lookup, with its mapping and catalog-authority checks, when shown.
/// - Never writes collection prices, saved quotes or portfolio history.
/// - Stops before replaceable data would pass the 300 MB budget. The starting
///   figure is measured on disk and includes catalogs and caches. Each group
///   is charged twice its raw size (stored copy plus a possible HTTP-cache
///   copy). The margin covers the temporary file of an atomic write.
/// - Evicts nothing: a group that does not fit in free group-cache space is
///   refused (`TCGCSVSnapshotFiles`), so groups in use are never displaced.
/// - Resumes on the next run: groups already at the current build are skipped.
enum OfflinePriceFeedPrefetcher {
    /// Room kept under the budget for catalogs and caches that grow on their
    /// own, and for one atomic write's temporary file (a group is at most 16 MB).
    static let budgetMarginBytes = 20 * 1_000 * 1_000
    /// The stored group plus a possible copy in the shared HTTP cache.
    static let overheadFactor = 2

    @MainActor
    static func run(
        source: TCGCSVProductPriceSource = .shared,
        isEnabled: Bool = OfflinePrefetchSource.priceFeedGroups.isEnabled(),
        conditions: () async -> OfflinePrefetchConditions = { await .current() },
        replaceableBytes: () async -> Int = {
            let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            return await Task.detached(priority: .utility) {
                OfflineAvailabilityReport.measureReplaceableStorage(library: library).byteCount
            }.value
        },
        budgetBytes: Int = OfflineAvailabilityReport.ReplaceableStorage.budgetBytes,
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
        guard await conditions().allowsPrefetch else { return stop(.conditions) }
        guard shouldContinue(), !Task.isCancelled else { return stop(.preempted) }

        let allowance = budgetBytes - budgetMarginBytes - (await replaceableBytes())
        guard allowance > 0 else { return stop(.storageBudget) }
        let manifest: TCGCSVPriceManifest
        do {
            manifest = try await source.prefetchManifest()
        } catch {
            return stop(.feedUnavailable)
        }
        var chargedBytes = 0
        for entry in manifest.completeGroups {
            guard shouldContinue(), !Task.isCancelled else { return stop(.preempted) }
            // Stored groups are a little smaller than their raw files, so raw
            // size times the overhead factor is a safe upper bound.
            let charge = entry.byteCount * overheadFactor
            guard chargedBytes + charge <= allowance else { return stop(.storageBudget) }
            do {
                switch try await source.prefetch(category: entry.category, group: entry.group, manifest: manifest) {
                case let .downloaded(byteCount):
                    chargedBytes += charge
                    summary.downloadedGroups += 1
                    summary.downloadedBytes += byteCount
                case .alreadyCurrent:
                    summary.currentGroups += 1
                case .inUse:
                    summary.skippedInUse += 1
                case .refusedForSpace:
                    return stop(.groupCacheFull)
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
