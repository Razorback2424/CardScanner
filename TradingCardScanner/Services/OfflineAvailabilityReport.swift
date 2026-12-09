import Foundation
import SwiftData

/// What this device can show without a network, measured only from data
/// already on it. Building the report makes no network request and writes
/// nothing.
struct OfflineAvailabilityReport: Sendable, Equatable {
    /// Prices counted by `PriceDisplay.Availability`.
    struct StateCounts: Sendable, Equatable {
        private(set) var counts: [PriceDisplay.Availability: Int] = [:]

        subscript(state: PriceDisplay.Availability) -> Int { counts[state, default: 0] }
        var total: Int { counts.values.reduce(0, +) }

        mutating func add(_ state: PriceDisplay.Availability) { counts[state, default: 0] += 1 }
    }

    /// Replaceable catalog and price data, measured against the approved
    /// budget. User-owned stores are never counted here and never evicted to
    /// meet it.
    struct ReplaceableStorage: Sendable, Equatable {
        struct Item: Sendable, Equatable, Identifiable {
            let name: String
            let byteCount: Int
            var id: String { name }
        }

        /// The offline catalog delivery plan's limit for replaceable catalog
        /// and price data.
        static let budgetBytes = 300 * 1_000 * 1_000

        let items: [Item]
        var byteCount: Int { items.reduce(0) { $0 + $1.byteCount } }
    }

    var collectionPrices = StateCounts()
    var savedQuotes = StateCounts()
    var priceGroups = TCGCSVSnapshotFiles.Usage()
    var storage = ReplaceableStorage(items: [])
    var lastBackgroundRun: BackgroundPriceRefresh.RunRecord?
    var generatedAt: Date

    static func availability(of quote: ReferenceQuote, now: Date) -> PriceDisplay.Availability {
        if quote.hasConfirmedMiss { return .confirmedUnavailable }
        guard let price = quote.normalizedPrice else { return .unchecked }
        return PriceDisplay(price).availability(now: now)
    }

    /// Top-level replaceable locations, relative to the app's Library folder.
    /// Anything not listed here is not claimed as replaceable.
    static let replaceableLocations: [(name: String, path: String)] = [
        ("Browse catalogs and older catalog releases", "Application Support/BrowseCatalogCache"),
        ("Magic catalog", "Application Support/CatalogChannels"),
        ("Yu-Gi-Oh! catalog", "Application Support/YuGiOhCatalogV2"),
        ("Older Yu-Gi-Oh! catalog", "Application Support/YuGiOhApprovedCatalog"),
        ("Lorcana catalog", "Application Support/LorcanaCatalogV2"),
        ("Pokémon catalog assets", "Application Support/PokemonCatalogAssets"),
        ("Price groups", "Application Support/\(TCGCSVSnapshotFiles.productPricesDirectoryName)"),
        ("Price feed markers", "Application Support/TCGCSVMirrorBuildMarker-v1"),
        ("Market history", "Application Support/CardMarketHistory"),
        ("Magic price table", "Application Support/\(MagicOfflinePriceTable.directoryName)"),
        ("Caches (artwork and downloads)", "Caches"),
    ]

    static func measureReplaceableStorage(library: URL) -> ReplaceableStorage {
        ReplaceableStorage(items: replaceableLocations.compactMap { location in
            let bytes = allocatedBytes(at: library.appendingPathComponent(location.path, isDirectory: true))
            return bytes > 0 ? .init(name: location.name, byteCount: bytes) : nil
        }.sorted { $0.byteCount > $1.byteCount })
    }

    static func allocatedBytes(at url: URL) -> Int {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0
        }
        return total
    }
}

/// Counts stored prices off the main actor. Only the counts cross back.
@ModelActor
actor OfflineAvailabilityReader: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    func priceCounts(now: Date = .now) -> (collection: OfflineAvailabilityReport.StateCounts,
                                          saved: OfflineAvailabilityReport.StateCounts) {
        let context = ModelContext(modelContainer)
        var collection = OfflineAvailabilityReport.StateCounts()
        var saved = OfflineAvailabilityReport.StateCounts()
        for record in (try? context.fetch(FetchDescriptor<PriceRecord>())) ?? [] {
            collection.add(record.display.availability(now: now))
        }
        for quote in (try? context.fetch(FetchDescriptor<ReferenceQuote>())) ?? [] {
            saved.add(OfflineAvailabilityReport.availability(of: quote, now: now))
        }
        return (collection, saved)
    }
}

extension OfflineAvailabilityReport {
    /// Builds the report for the active storage session, or nil if the
    /// session changed while it was being built.
    @MainActor
    static func build(now: Date = .now) async -> OfflineAvailabilityReport? {
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken(), let container = generation.activeSession()?.container else {
            return nil
        }
        let reader = await OfflineAvailabilityReader.makeBackground(modelContainer: container)
        let counts = await reader.priceCounts(now: now)
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let files = TCGCSVSnapshotFiles.live(TCGCSVSnapshotFiles.productPricesDirectoryName,
                                             byteLimit: TCGCSVSnapshotFiles.productPricesByteLimit)
        let (groups, storage) = await Task.detached(priority: .utility) {
            (files.usage(), measureReplaceableStorage(library: library))
        }.value
        guard generation.isCurrent(token) else { return nil }
        return OfflineAvailabilityReport(
            collectionPrices: counts.collection,
            savedQuotes: counts.saved,
            priceGroups: groups,
            storage: storage,
            lastBackgroundRun: BackgroundPriceRefresh.HistoryStore.shared.latestRecord(),
            generatedAt: now
        )
    }
}
