import Combine
import CoreData
import CryptoKit
import OSLog
import SwiftData
import SwiftUI

@MainActor
final class PriceRefreshCompletionSignal: ObservableObject {
    @Published private(set) var generation: UInt = 0

    func advance() {
        generation &+= 1
    }
}

struct StoreRevisionTables: OptionSet, Sendable {
    let rawValue: UInt8
    static let cards = Self(rawValue: 1 << 0)
    static let inventory = Self(rawValue: 1 << 1)
    static let activities = Self(rawValue: 1 << 2)
    static let prices = Self(rawValue: 1 << 3)
    static let artwork = Self(rawValue: 1 << 4)
    static let all: Self = [.cards, .inventory, .activities, .prices, .artwork]
}

enum StoreRevisionSaveFilter {
    private static let derivedOnlyEntityNames: Set<String> = [
        "PriceObservation",
        "PriceCheckDay",
        "PortfolioDailyClose",
        "ReferenceQuote",
        "ProductIdentity"
    ]

    static func changedTables(
        userInfo: [AnyHashable: Any]?,
        passInFlight: Bool
    ) -> StoreRevisionTables {
        guard let userInfo else { return .all }
        let keys: [(ModelContext.NotificationKey, String)] = [
            (.insertedIdentifiers, "inserted"),
            (.updatedIdentifiers, "updated"),
            (.deletedIdentifiers, "deleted")
        ]
        var allIdentifiers: [PersistentIdentifier] = []
        for (notificationKey, stringKey) in keys {
            let value = userInfo.first { key, _ in
                if let typed = key.base as? ModelContext.NotificationKey {
                    return typed.rawValue == notificationKey.rawValue
                }
                return (key.base as? String) == stringKey
            }?.value
            guard let values = value as? [PersistentIdentifier] else { return .all }
            allIdentifiers.append(contentsOf: values)
        }
        guard !allIdentifiers.isEmpty else { return .all }
        var tables: StoreRevisionTables = []
        for entityName in Set(allIdentifiers.map(\.entityName)) {
            switch entityName {
            case "CollectedCard": tables.insert(.cards)
            case "InventoryEvent": tables.insert(.inventory)
            case "CollectionActivity": tables.insert(.activities)
            case "PriceRecord": tables.insert(.prices)
            case "LocalArtworkOverride": tables.insert(.artwork)
            case _ where derivedOnlyEntityNames.contains(entityName): break
            default: return .all
            }
        }
        // The refresh completion signal settles price-only checkpoints.
        return passInFlight && tables == .prices ? [] : tables
    }

}

/// One off-main read of the durable inputs that can drive a derived snapshot.
/// The hashes are session-local change tokens, not persisted identifiers.
struct StoreRevisionFingerprint: Equatable, Sendable {
    var cards: Int
    var cardCount: Int
    var inventoryEvents: Int
    var collectionActivities: Int
    var priceValues: Int
    var priceShape: Int
    var artwork: Int
    var magicCards: Int
    var stalePriceCollectionFingerprint: Int
    var stalePriceTargetFingerprint: Int
    var pendingMagicMigrationKeys: Set<String> = []

    fileprivate static let empty = Self(
        cards: 0, cardCount: 0, inventoryEvents: 0, collectionActivities: 0,
        priceValues: 0, priceShape: 0, artwork: 0, magicCards: 0,
        stalePriceCollectionFingerprint: 0, stalePriceTargetFingerprint: 0
    )
}

enum StoreRevisionDecisions {
    static func shouldRunMagicMigration(
        previousPendingFingerprint: String?,
        currentPendingKeys: Set<String>
    ) -> Bool {
        guard !currentPendingKeys.isEmpty else { return false }
        guard let previousPendingFingerprint else { return true }
        return previousPendingFingerprint
            != StoreRevisionFingerprinting.pendingMagicMigrationFingerprint(currentPendingKeys)
    }

    static func shouldRunMagicMigration(
        previous: StoreRevisionFingerprint,
        current: StoreRevisionFingerprint
    ) -> Bool {
        shouldRunMagicMigration(
            previousPendingKeys: previous.pendingMagicMigrationKeys,
            currentPendingKeys: current.pendingMagicMigrationKeys
        )
    }

    static func shouldRunMagicMigration(
        previousPendingKeys: Set<String>,
        currentPendingKeys: Set<String>
    ) -> Bool {
        !currentPendingKeys.subtracting(previousPendingKeys).isEmpty
    }

    @MainActor
    @discardableResult
    static func runMagicMigrationIfNeeded(
        previousPendingKeys: Set<String>,
        currentPendingKeys: Set<String>,
        migration: () async -> Void
    ) async -> Bool {
        guard shouldRunMagicMigration(
            previousPendingKeys: previousPendingKeys,
            currentPendingKeys: currentPendingKeys
        ) else { return false }
        await migration()
        return true
    }

}

@MainActor
final class StoreRevisionStore: ObservableObject {
    @Published private(set) var revision: UInt = 0
    private var fingerprint: StoreRevisionFingerprint?
    private var expectedPriceValuesFingerprint: Int?

    func publish(_ fingerprint: StoreRevisionFingerprint) {
        guard self.fingerprint != fingerprint else { return }
        self.fingerprint = fingerprint
        revision &+= 1
    }

    /// The refresh controller has already applied deltas and settled the one
    /// terminal portfolio replay. The next store fingerprint with this exact
    /// price value hash is therefore durable confirmation of work already
    /// handled, not a second input event.
    func expectPriceValuesFingerprint(_ value: Int) {
        expectedPriceValuesFingerprint = value
    }

    func consumeExpectedPriceValues(_ value: Int) -> Bool {
        guard let expected = expectedPriceValuesFingerprint else { return false }
        expectedPriceValuesFingerprint = nil
        return expected == value
    }
}

struct CSVMessage: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let skippedCSVText: String?
    let failedCSVText: String?

    init(
        title: String,
        message: String,
        skippedCSVText: String?,
        failedCSVText: String? = nil
    ) {
        self.title = title
        self.message = message
        self.skippedCSVText = skippedCSVText
        self.failedCSVText = failedCSVText
    }
}

struct CSVImportProgress: Equatable {
    let completedEntries: Int
    let totalEntries: Int
}

struct PendingForcedFallbackRetryState: Equatable {
    private(set) var isPending = false

    mutating func fallbackWasEnabled() {
        isPending = true
    }

    mutating func cancel() {
        isPending = false
    }

    mutating func deferRetry() {
        isPending = true
    }

    mutating func take(explicitlyForced: Bool) -> Bool {
        let shouldForce = explicitlyForced || isPending
        if shouldForce {
            isPending = false
        }
        return shouldForce
    }
}

enum StoreRevisionFingerprinting {
    static func pendingMagicMigrationFingerprint(_ keys: Set<String>) -> String {
        let digest = SHA256.hash(data: Data(keys.sorted().joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func priceValues(_ records: [PriceRecord]) -> Int {
        var hasher = Hasher()
        for record in records.sorted(by: { $0.key < $1.key }) {
            combinePriceValue(record, into: &hasher)
        }
        return hasher.finalize()
    }

    /// The caller has already sorted these records by key. Keeping this path
    /// separate preserves the unsorted-input contract of `priceValues` while
    /// allowing the store fingerprint to reuse its existing sort.
    static func priceValuesInKeyOrder(_ records: [PriceRecord]) -> Int {
        var hasher = Hasher()
        for record in records {
            combinePriceValue(record, into: &hasher)
        }
        return hasher.finalize()
    }

    /// Canonical UUID strings compare in the same order as their 16-byte
    /// representation. Comparing the bytes avoids constructing a String for
    /// every sort comparator invocation.
    static func uuidPrecedes(_ lhs: UUID, _ rhs: UUID) -> Bool {
        withUnsafeBytes(of: lhs.uuid) { lhsBytes in
            withUnsafeBytes(of: rhs.uuid) { rhsBytes in
                lhsBytes.lexicographicallyPrecedes(rhsBytes)
            }
        }
    }

    private static func combinePriceValue(_ record: PriceRecord, into hasher: inout Hasher) {
        hasher.combine(record.key)
        hasher.combine(record.effectiveUnitMarketPriceUSD)
        hasher.combine(record.currencyCode)
        hasher.combine(record.sourceRaw)
        hasher.combine(record.sourceUpdatedAt)
        hasher.combine(record.fetchedAt)
        hasher.combine(record.justTCGFetchedAt)
        hasher.combine(record.lastCheckedAt)
        hasher.combine(record.lastSuccessfulCheckAt)
        hasher.combine(record.invalidatedAt)
        hasher.combine(record.lastFailureAt)
        hasher.combine(record.lastFailureReasonRaw)
        hasher.combine(record.gradedMarketCoverageJSON)
    }
}

/// Coordinates one logical durable-write operation. Scanner sessions and CSV
/// imports can perform many saves, but derived consumers only need the final
/// store state. The generation changes once when the outermost operation ends,
/// which gives the monitor one trailing observation to reconcile everything.
@MainActor
final class DerivedStateWriteCoordinator: ObservableObject {
    enum ExclusiveOperation: Equatable {
        case csvImport
        case collectionDelete
    }

    @Published private(set) var generation: UInt = 0
    @Published private(set) var activeExclusiveOperation: ExclusiveOperation?
    @Published private(set) var csvImportProgress: CSVImportProgress?
    @Published var csvMessage: CSVMessage?
    private var depth = 0
    private var bulkIntervalState: OSSignpostIntervalState?
    private var exclusiveOperationToken: UUID?

    var isBulkWriteInFlight: Bool { depth > 0 }

    func beginBulkWrite() {
        if depth == 0 {
            bulkIntervalState = PerformanceSignpost.beginInterval(
                "derivedStateBulkWrite",
                id: PerformanceSignpost.makeID(),
                "generation=\(generation)"
            )
        }
        depth += 1
    }

    func endBulkWrite() {
        guard depth > 0 else { return }
        depth -= 1
        guard depth == 0 else { return }
        let completedGeneration = generation
        generation &+= 1
        if let bulkIntervalState {
            PerformanceSignpost.endInterval(
                "derivedStateBulkWrite",
                bulkIntervalState,
                "generation=\(completedGeneration)"
            )
        }
        bulkIntervalState = nil
    }

    func beginCSVImport(totalEntries: Int) -> UUID? {
        guard let token = beginExclusiveOperation(.csvImport) else { return nil }
        csvImportProgress = CSVImportProgress(
            completedEntries: 0,
            totalEntries: totalEntries
        )
        return token
    }

    func updateCSVImportProgress(
        _ progress: CSVImportProgress,
        token: UUID
    ) {
        guard exclusiveOperationToken == token,
              activeExclusiveOperation == .csvImport else { return }
        csvImportProgress = progress
    }

    func endCSVImport(token: UUID) {
        guard exclusiveOperationToken == token,
              activeExclusiveOperation == .csvImport else { return }
        csvImportProgress = nil
        endExclusiveOperation(token: token)
    }

    func beginCollectionDelete() -> UUID? {
        beginExclusiveOperation(.collectionDelete)
    }

    func endCollectionDelete(token: UUID) {
        guard activeExclusiveOperation == .collectionDelete else { return }
        endExclusiveOperation(token: token)
    }

    private func beginExclusiveOperation(_ operation: ExclusiveOperation) -> UUID? {
        // The scanner also owns this write interval while its camera session is
        // visible. Do not start a bulk import/delete until every current bulk
        // writer has drained.
        guard depth == 0, exclusiveOperationToken == nil else { return nil }
        let token = UUID()
        exclusiveOperationToken = token
        activeExclusiveOperation = operation
        beginBulkWrite()
        return token
    }

    private func endExclusiveOperation(token: UUID) {
        guard exclusiveOperationToken == token else { return }
        exclusiveOperationToken = nil
        activeExclusiveOperation = nil
        endBulkWrite()
    }
}

/// The app-scoped invalidation bridge for durable SwiftData changes. Its body
/// does not materialize or hash any table; it advances a counter and lets the
/// model actor decide which table revisions actually changed.
struct StoreRevisionMonitor: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var writeCoordinator: DerivedStateWriteCoordinator

    let portfolio: PortfolioEngine
    let projectionStore: CollectionProjectionStore
    let priceSnapshot: PriceSnapshotStore
    let revisionStore: StoreRevisionStore
    let refresh: PriceRefreshController
    let storageGeneration: CollectionStorageGeneration
    let hasStartedPortfolio: Bool
    @ObservedObject var completionSignal: PriceRefreshCompletionSignal
    var debounce: @Sendable () async throws -> Void = {
        try await Task.sleep(for: .milliseconds(300))
    }

    @AppStorage("usesPriceFallback") private var usesPriceFallback = false
    @State private var saveGeneration: UInt = 0
    @State private var pendingTables: StoreRevisionTables = []
    /// Set while saves that arrived together wait to become one change.
    @State private var saveSignal: Task<Void, Never>?
    @State private var revisionWorker = BackgroundModelActorSlot<StoreRevisionModelActor>()
    @State private var lastFingerprintRead: (inputs: FullReadInputs, fingerprint: StoreRevisionFingerprint)?
    @State private var processedBulkGeneration: UInt = 0
    @State private var foregroundGeneration: UInt = 0
    @State private var pendingForegroundEligibility = false
    @State private var previousFingerprint: StoreRevisionFingerprint?
    private static let pendingMagicMigrationFingerprintKey =
        "storeRevision.pendingMagicMigrationFingerprint"
    /// Multiple debounced observations can overlap while a derived store is
    /// suspended. Only the newest apply may commit its fingerprint; otherwise
    /// an older continuation can move the token backwards after a newer one
    /// has already finished.
    @State private var applyGeneration: UInt = 0
    /// One automatic pass per target set, rather than one pass per view
    /// lifetime. A card arriving from CloudKit or an import must be eligible
    /// immediately even when the monitor already ran earlier in the session.
    @State private var lastStalePriceTargetFingerprint: Int?
    /// Metadata and vendor bindings are written by the refresh itself. While
    /// that pass is active, those fields must not enqueue a second pass for the
    /// same collection. A changed collection identity still queues a trailing
    /// request so a card arriving from sync/import is not lost.
    @State private var activeStalePriceCollectionFingerprint: Int?
    /// A fallback opt-in that arrives during an active pass must survive the
    /// same-collection coalescing guard and run as soon as that pass finishes.
    @State private var pendingForcedFallbackRetry = PendingForcedFallbackRetryState()
    @AppStorage("priceRefreshObservedUsesPriceFallback")
    private var lastObservedFallbackPreference = false

    private struct FullReadInputs: Equatable {
        let hasStartedPortfolio: Bool
        let usesPriceFallback: Bool
        let bulkGeneration: UInt
        let storageToken: StorageGenerationToken?
        let refreshGeneration: UInt
        let foregroundGeneration: UInt
    }

    private struct Observation: Equatable {
        let fullReadInputs: FullReadInputs
        let saveGeneration: UInt
        let sceneIsActive: Bool
    }

    var body: some View {
        PerformanceSignpost.signposter.emitEvent("StoreRevisionMonitor.body")
        let storageToken = storageGeneration.currentToken()
        let bulkGeneration = writeCoordinator.generation
        let fullReadInputs = FullReadInputs(
            hasStartedPortfolio: hasStartedPortfolio, usesPriceFallback: usesPriceFallback,
            bulkGeneration: bulkGeneration, storageToken: storageToken,
            refreshGeneration: completionSignal.generation, foregroundGeneration: foregroundGeneration
        )
        let observation = Observation(fullReadInputs: fullReadInputs, saveGeneration: saveGeneration,
                                      sceneIsActive: scenePhase == .active)

        return Color.clear
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                pendingForegroundEligibility = true
                foregroundGeneration &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: RunLoop.main)) { notification in
                let passInFlight = refresh.isPassInFlight
                let tables = StoreRevisionSaveFilter.changedTables(
                    userInfo: notification.userInfo,
                    passInFlight: passInFlight
                )
                guard !tables.isEmpty else { return }
                // A price-only checkpoint may have been suppressed earlier
                // in this pass. Include it when a different save wakes us.
                pendingTables.formUnion(passInFlight ? tables.union(.prices) : tables)
                signalSave()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange).receive(on: RunLoop.main)) { _ in
                pendingTables = .all
                signalSave()
            }
            .task(id: observation) {
                guard let storageToken else { return }
                guard hasStartedPortfolio, !writeCoordinator.isBulkWriteInFlight else { return }
                // Outermost bulk completion is already a settled trailing
                // signal. Ordinary saves and remote changes still coalesce.
                if bulkGeneration == processedBulkGeneration {
                    try? await debounce()
                }
                guard !Task.isCancelled, !writeCoordinator.isBulkWriteInFlight else { return }

                let cachedRead = lastFingerprintRead
                let reusable = cachedRead?.inputs == fullReadInputs ? cachedRead?.fingerprint : nil
                let tables = pendingTables
                let actor = await revisionWorker.worker(for: modelContext.container, token: storageToken)
                guard let fingerprint = await actor.readFingerprint(reusing: reusable, tables: tables) else { return }
                guard !Task.isCancelled,
                      !writeCoordinator.isBulkWriteInFlight,
                      writeCoordinator.generation == bulkGeneration,
                      saveSignal == nil,
                      saveGeneration == observation.saveGeneration,
                      storageGeneration.isCurrent(storageToken) else { return }
                lastFingerprintRead = (fullReadInputs, fingerprint)
                pendingTables = []
                let fallbackWasJustEnabled = !lastObservedFallbackPreference && usesPriceFallback
                if lastObservedFallbackPreference != usesPriceFallback {
                    // The fallback capability is an input even when the
                    // collection tables did not change.
                    lastStalePriceTargetFingerprint = nil
                }
                lastObservedFallbackPreference = usesPriceFallback
                if fallbackWasJustEnabled {
                    pendingForcedFallbackRetry.fallbackWasEnabled()
                } else if !usesPriceFallback {
                    pendingForcedFallbackRetry.cancel()
                }
                revisionStore.publish(fingerprint)
                let reconsiderAge = observation.sceneIsActive && pendingForegroundEligibility && !isRefreshInFlight
                let expectedApplyGeneration = applyGeneration &+ 1
                await apply(
                    fingerprint,
                    storageToken: storageToken,
                    forceUnsupportedRetry: fallbackWasJustEnabled,
                    reconsiderAge: reconsiderAge
                )
                // A cancelled or superseded apply must leave the completion
                // pending for the next observation.
                if !Task.isCancelled,
                   !writeCoordinator.isBulkWriteInFlight,
                   writeCoordinator.generation == bulkGeneration,
                   storageGeneration.isCurrent(storageToken),
                   applyGeneration == expectedApplyGeneration,
                   previousFingerprint == fingerprint {
                    processedBulkGeneration = bulkGeneration
                }
                schedulePendingForcedFallbackRetryIfNeeded()
            }
    }

    /// One logical edit saves several times within a frame, and SwiftUI skips a
    /// `task(id:)` change it sees too often per frame. The skipped change was
    /// the newest, so the running read saw itself outdated and nothing followed.
    @MainActor
    private func signalSave() {
        guard saveSignal == nil else { return }
        saveSignal = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            saveSignal = nil
            saveGeneration &+= 1
        }
    }

    @MainActor
    private func apply(
        _ fingerprint: StoreRevisionFingerprint,
        storageToken: StorageGenerationToken,
        forceUnsupportedRetry: Bool = false,
        reconsiderAge: Bool = false
    ) async {
        guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
        let generation = applyGeneration &+ 1
        applyGeneration = generation

        guard let previousFingerprint else {
            // Launch snapshots can predate a write deferred by the scanner's
            // bulk interval. Equal row counts do not prove equal ownership,
            // prices, or metadata, so reconcile once before accepting a baseline.
            await projectionStore.rebuild(container: modelContext.container)
            await priceSnapshot.rebuild(container: modelContext.container)
            portfolio.recompute(context: modelContext)
            guard storageGeneration.isCurrent(storageToken), !Task.isCancelled,
                  applyGeneration == generation else { return }
            self.previousFingerprint = fingerprint
            let currentPendingFingerprint = StoreRevisionFingerprinting
                .pendingMagicMigrationFingerprint(fingerprint.pendingMagicMigrationKeys)
            let priorPendingFingerprint = UserDefaults.standard.string(
                forKey: Self.pendingMagicMigrationFingerprintKey
            )
            let shouldRunMigration = StoreRevisionDecisions.shouldRunMagicMigration(
                previousPendingFingerprint: priorPendingFingerprint,
                currentPendingKeys: fingerprint.pendingMagicMigrationKeys
            )
            if shouldRunMigration {
                await runMagicTreatmentMigration(
                    storageToken: storageToken,
                    generation: generation
                )
            } else {
                UserDefaults.standard.set(
                    currentPendingFingerprint,
                    forKey: Self.pendingMagicMigrationFingerprintKey
                )
            }
            let didRunMigration = shouldRunMigration
            if didRunMigration {
                guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
                let actor = await revisionWorker.worker(for: modelContext.container, token: storageToken)
                let refreshedKeys = await actor.pendingMagicMigrationKeys()
                guard storageGeneration.isCurrent(storageToken), !Task.isCancelled,
                      applyGeneration == generation else { return }
                UserDefaults.standard.set(
                    StoreRevisionFingerprinting.pendingMagicMigrationFingerprint(refreshedKeys),
                    forKey: Self.pendingMagicMigrationFingerprintKey
                )
                await portfolio.recomputeAndWait(context: modelContext)
                guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
            }
            await refreshStalePricesIfNeeded(
                using: fingerprint,
                storageToken: storageToken,
                forceUnsupportedRetry: forceUnsupportedRetry,
                reconsiderAge: reconsiderAge
            )
            return
        }
        guard !writeCoordinator.isBulkWriteInFlight else { return }

        let cardsChanged = fingerprint.cards != previousFingerprint.cards
        let inventoryChanged = fingerprint.inventoryEvents != previousFingerprint.inventoryEvents
        let activitiesChanged = fingerprint.collectionActivities != previousFingerprint.collectionActivities
        let pricesChanged = fingerprint.priceValues != previousFingerprint.priceValues
        let priceShapeChanged = fingerprint.priceShape != previousFingerprint.priceShape
        let artworkChanged = fingerprint.artwork != previousFingerprint.artwork
        let magicChanged = fingerprint.magicCards != previousFingerprint.magicCards
        let controllerOwnedPriceChange = pricesChanged
            && revisionStore.consumeExpectedPriceValues(fingerprint.priceValues)
        var requestedStalePriceRefresh = false
        var recomputedBaseline = false

        PerformanceSignpost.emitEvent(
            "storeRevisionApply",
            "cards=\(cardsChanged ? 1 : 0),inventory=\(inventoryChanged ? 1 : 0),activities=\(activitiesChanged ? 1 : 0),prices=\(pricesChanged ? 1 : 0),shape=\(priceShapeChanged ? 1 : 0),artwork=\(artworkChanged ? 1 : 0),magic=\(magicChanged ? 1 : 0)"
        )

        // Publish new cards and ownership before rebuilding the price overlay.
        // Tiles can use the projection's prices until the overlay catches up.
        if cardsChanged || priceShapeChanged || artworkChanged {
            let state = PerformanceSignpost.beginInterval(
                "storeRevision.projectionRebuild",
                id: PerformanceSignpost.makeID(),
                "generation=\(generation)"
            )
            await projectionStore.rebuild(container: modelContext.container)
            PerformanceSignpost.endInterval(
                "storeRevision.projectionRebuild",
                state,
                "generation=\(generation)"
            )
            guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
        }

        if pricesChanged || cardsChanged || artworkChanged {
            // During a refresh, deltas already update this store in O(changed).
            // The terminal controller rebuild remains authoritative, so avoid
            // turning each durable checkpoint into a second whole-table read.
            if !isRefreshInFlight && !controllerOwnedPriceChange {
                let state = PerformanceSignpost.beginInterval(
                    "storeRevision.priceSnapshotRebuild",
                    id: PerformanceSignpost.makeID(),
                    "generation=\(generation)"
                )
                await priceSnapshot.rebuild(container: modelContext.container)
                PerformanceSignpost.endInterval(
                    "storeRevision.priceSnapshotRebuild",
                    state,
                    "generation=\(generation)"
                )
                guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
            }
        }

        _ = await StoreRevisionDecisions.runMagicMigrationIfNeeded(
            previousPendingKeys: previousFingerprint.pendingMagicMigrationKeys,
            currentPendingKeys: fingerprint.pendingMagicMigrationKeys,
            migration: {
                await self.runMagicTreatmentMigration(
                    storageToken: storageToken,
                    generation: generation
                )
            }
        )
        guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }

        if cardsChanged || inventoryChanged || activitiesChanged {
            CollectionStore(context: modelContext).invalidateIdentityAliasCache()
            // Establish the baseline before the stale-price pass can begin.
            // Ownership edits must become visible even during a price pass.
            if isRefreshInFlight {
                portfolio.recompute(context: modelContext, bypassPriceRefreshGate: true)
                // This request already includes the Magic inputs below, even
                // when it coalesces behind a computation currently running.
                recomputedBaseline = true
            } else {
                let portfolioState = PerformanceSignpost.beginInterval(
                    "storeRevision.portfolioRecompute",
                    id: PerformanceSignpost.makeID(),
                    "generation=\(generation)"
                )
                await portfolio.recomputeAndWait(context: modelContext)
                recomputedBaseline = true
                PerformanceSignpost.endInterval(
                    "storeRevision.portfolioRecompute",
                    portfolioState,
                    "generation=\(generation)"
                )
                guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
            }
            let refreshState = PerformanceSignpost.beginInterval(
                "storeRevision.refreshStalePrices",
                id: PerformanceSignpost.makeID(),
                "generation=\(generation)"
            )
            await refreshStalePricesIfNeeded(
                using: fingerprint,
                storageToken: storageToken,
                forceUnsupportedRetry: forceUnsupportedRetry,
                reconsiderAge: reconsiderAge
            )
            requestedStalePriceRefresh = true
            PerformanceSignpost.endInterval(
                "storeRevision.refreshStalePrices",
                refreshState,
                "generation=\(generation)"
            )
            guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
        } else if pricesChanged && !isRefreshInFlight && !controllerOwnedPriceChange {
            CollectionStore(context: modelContext).invalidateIdentityAliasCache()
            let portfolioState = PerformanceSignpost.beginInterval(
                "storeRevision.portfolioRecompute",
                id: PerformanceSignpost.makeID(),
                "generation=\(generation)"
            )
            await portfolio.recomputeAndWait(context: modelContext)
            recomputedBaseline = true
            PerformanceSignpost.endInterval(
                "storeRevision.portfolioRecompute",
                portfolioState,
                "generation=\(generation)"
            )
            guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
            let refreshState = PerformanceSignpost.beginInterval(
                "storeRevision.refreshStalePrices",
                id: PerformanceSignpost.makeID(),
                "generation=\(generation)"
            )
            await refreshStalePricesIfNeeded(
                using: fingerprint,
                storageToken: storageToken,
                forceUnsupportedRetry: forceUnsupportedRetry,
                reconsiderAge: reconsiderAge
            )
            requestedStalePriceRefresh = true
            PerformanceSignpost.endInterval(
                "storeRevision.refreshStalePrices",
                refreshState,
                "generation=\(generation)"
            )
            guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
        }

        if magicChanged && !recomputedBaseline {
            guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
            if isRefreshInFlight {
                let portfolioState = PerformanceSignpost.beginInterval(
                    "storeRevision.portfolioRecompute",
                    id: PerformanceSignpost.makeID(),
                    "generation=\(generation),mode=queued"
                )
                portfolio.recompute(context: modelContext)
                PerformanceSignpost.endInterval(
                    "storeRevision.portfolioRecompute",
                    portfolioState,
                    "generation=\(generation),mode=queued"
                )
            } else {
                let portfolioState = PerformanceSignpost.beginInterval(
                    "storeRevision.portfolioRecompute",
                    id: PerformanceSignpost.makeID(),
                    "generation=\(generation),mode=wait"
                )
                await portfolio.recomputeAndWait(context: modelContext)
                PerformanceSignpost.endInterval(
                    "storeRevision.portfolioRecompute",
                    portfolioState,
                    "generation=\(generation),mode=wait"
                )
                guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
            }
        }

        if (forceUnsupportedRetry || reconsiderAge), !requestedStalePriceRefresh {
            await refreshStalePricesIfNeeded(
                using: fingerprint,
                storageToken: storageToken,
                forceUnsupportedRetry: forceUnsupportedRetry,
                reconsiderAge: reconsiderAge
            )
        }

        // Commit only after every derived consumer has settled. The generation
        // guard prevents an older apply, resumed after a newer one, from
        // overwriting the newer coalescing token.
        guard generation == applyGeneration else { return }
        self.previousFingerprint = fingerprint
    }

    @MainActor
    private func runMagicTreatmentMigration(
        storageToken: StorageGenerationToken,
        generation: UInt
    ) async {
        guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
        MagicTreatmentMigrationCoordinator.shared.invalidateCompletedReports()
        let migrationState = PerformanceSignpost.beginInterval(
            "storeRevision.magicMigration",
            id: PerformanceSignpost.makeID(),
            "generation=\(generation)"
        )
        _ = await MagicTreatmentMigrationCoordinator.shared.runNetwork(
            in: modelContext,
            storageToken: storageToken,
            shouldContinue: storageGeneration.continuation(for: storageToken)
        )
        PerformanceSignpost.endInterval(
            "storeRevision.magicMigration",
            migrationState,
            "generation=\(generation)"
        )
    }

    private var isRefreshInFlight: Bool {
        refresh.isPassInFlight
    }

    @MainActor
    private func refreshStalePricesIfNeeded(
        using fingerprint: StoreRevisionFingerprint,
        storageToken: StorageGenerationToken,
        forceUnsupportedRetry: Bool = false,
        reconsiderAge: Bool = false
    ) async {
        guard scenePhase == .active, fingerprint.cardCount > 0,
              storageGeneration.isCurrent(storageToken),
              !Task.isCancelled else { return }
        let shouldForceUnsupportedRetry = forceUnsupportedRetry
            || pendingForcedFallbackRetry.isPending
        var targetHasher = Hasher()
        targetHasher.combine(fingerprint.stalePriceTargetFingerprint)
        targetHasher.combine(usesPriceFallback)
        let targetFingerprint = targetHasher.finalize()
        if let activeCollectionFingerprint = activeStalePriceCollectionFingerprint,
           activeCollectionFingerprint == fingerprint.stalePriceCollectionFingerprint {
            // The active pass owns its catalog metadata, vendor binding, and
            // price writes. Do not turn those writes into a metered retry.
            if shouldForceUnsupportedRetry {
                pendingForcedFallbackRetry.deferRetry()
            }
            return
        }
        guard reconsiderAge || shouldForceUnsupportedRetry || lastStalePriceTargetFingerprint != targetFingerprint else {
            return
        }
        if reconsiderAge && !shouldForceUnsupportedRetry {
            guard let hasStaleTargets = await refresh.hasStaleTargets(
                container: modelContext.container, usesPriceFallback: usesPriceFallback
            ), scenePhase == .active,
                  storageGeneration.isCurrent(storageToken), !Task.isCancelled else { return }
            if !hasStaleTargets {
                pendingForegroundEligibility = false
                return
            }
        }
        lastStalePriceTargetFingerprint = targetFingerprint
        activeStalePriceCollectionFingerprint = fingerprint.stalePriceCollectionFingerprint
        defer {
            if activeStalePriceCollectionFingerprint == fingerprint.stalePriceCollectionFingerprint {
                activeStalePriceCollectionFingerprint = nil
            }
        }
        if shouldForceUnsupportedRetry {
            _ = pendingForcedFallbackRetry.take(explicitlyForced: forceUnsupportedRetry)
        }
        guard let result = await MagicTreatmentMigrationCoordinator.shared.withPriceRefresh(
            in: modelContext,
            runsNetworkMigration: false,
            storageToken: storageToken,
            shouldContinue: storageGeneration.continuation(for: storageToken),
            operation: { permit in
                guard self.scenePhase == .active, self.storageGeneration.isCurrent(storageToken), !Task.isCancelled else {
                    return PriceRefreshResult(didRun: false, targetBuildFailed: false)
                }
                if reconsiderAge { self.pendingForegroundEligibility = false }
                let shouldContinue = self.storageGeneration.continuation(for: storageToken)
                let request = PriceRefreshRequest(
                    usesPriceFallback: usesPriceFallback,
                    includeImported: true,
                    forceUnsupportedRetry: shouldForceUnsupportedRetry,
                    sortOldestFirst: false,
                    maximumTargetCount: nil,
                    markRecentlyCheckedIfEmpty: false,
                    gradedOnly: false
                )
                return await refresh.refresh(
                    request,
                    container: modelContext.container,
                    shouldContinue: shouldContinue,
                    identityRewritePermit: permit
                )
            }
        ) else {
            if shouldForceUnsupportedRetry && usesPriceFallback {
                pendingForcedFallbackRetry.deferRetry()
            }
            return
        }
        guard storageGeneration.isCurrent(storageToken), !Task.isCancelled else {
            if shouldForceUnsupportedRetry && usesPriceFallback {
                pendingForcedFallbackRetry.deferRetry()
            }
            return
        }
        if result.targetBuildFailed {
            lastStalePriceTargetFingerprint = nil
        } else {
            // The pass may have changed a vendor binding or catalog metadata.
            // Keep the pre-pass token; the next didSave fingerprint will decide
            // whether that target-set change needs a trailing pass.
            lastStalePriceTargetFingerprint = targetFingerprint
        }
        guard result.didRun else {
            if shouldForceUnsupportedRetry && usesPriceFallback {
                pendingForcedFallbackRetry.deferRetry()
            }
            return
        }
        refresh.dismissTransientSuccessSummary()
    }

    @MainActor
    private func schedulePendingForcedFallbackRetryIfNeeded() {
        guard pendingForcedFallbackRetry.isPending else { return }
        Task { @MainActor in
            // Multiple observation tasks can reach this point while the
            // controller is still unwinding. Wait for its terminal state,
            // then fingerprint the current collection so the retry includes
            // any writes that landed during that pass.
            while self.pendingForcedFallbackRetry.isPending
                && (self.isRefreshInFlight || self.activeStalePriceCollectionFingerprint != nil) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard self.pendingForcedFallbackRetry.isPending,
                  self.usesPriceFallback,
                  self.hasStartedPortfolio,
                  !self.writeCoordinator.isBulkWriteInFlight,
                  let storageToken = self.storageGeneration.currentToken() else { return }

            let actor = await self.revisionWorker.worker(for: self.modelContext.container, token: storageToken)
            guard let fingerprint = await actor.readFingerprint(),
                  self.pendingForcedFallbackRetry.isPending,
                  self.usesPriceFallback,
                  self.storageGeneration.isCurrent(storageToken) else { return }
            await self.refreshStalePricesIfNeeded(
                using: fingerprint,
                storageToken: storageToken,
                forceUnsupportedRetry: true
            )
        }
    }
}

/// History is derived from portfolio publications, but it must not make the
/// whole-table revision monitor observe every portfolio or history change. A
/// child view gives that dependency a narrow observation boundary.
struct StoreRevisionHistoryMonitor: View {
    @Environment(\.modelContext) private var modelContext

    @ObservedObject var portfolio: PortfolioEngine
    @ObservedObject var history: PortfolioHistoryStore
    let hasStartedPortfolio: Bool

    private var taskID: String {
        "\(hasStartedPortfolio)-\(portfolio.inputRevision)"
    }

    var body: some View {
        Color.clear.task(id: taskID) {
            guard hasStartedPortfolio else { return }
            history.recompute(
                context: modelContext,
                summary: portfolio.replaySummary,
                factors: portfolio.performanceFactors,
                contributions: portfolio.contributionIndex
            )
        }
        // Whatever this launch last showed is what the next one opens on.
        .onChange(of: history.result) { _, result in
            guard !history.isShowingLaunchResult else { return }
            portfolio.recordLaunchPresentation(history: result)
        }
    }
}

@ModelActor
actor StoreRevisionModelActor: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    private var lastReadSucceeded = false

    func readSucceeded() -> Bool { lastReadSucceeded }

    func pendingMagicMigrationKeys() -> Set<String> {
        let magicRawValue = CardGame.magic.rawValue
        let migrationVersion = MagicTreatmentMigration.currentVersion
        let context = ModelContext(modelContainer)
        defer { withExtendedLifetime(context) {} }
        guard let rows = try? context.fetch(
            FetchDescriptor<CollectedCard>(
                predicate: #Predicate {
                    $0.game == magicRawValue
                        && $0.magicTreatmentMigrationVersion < migrationVersion
                }
            )
        ) else { return [] }
        return Set(rows.map(\.collectionKey))
    }

    func fingerprint(
        reusing previous: StoreRevisionFingerprint? = nil,
        tables: StoreRevisionTables = .all
    ) -> StoreRevisionFingerprint {
        let fingerprint = readFingerprint(reusing: previous, tables: tables)
        lastReadSucceeded = fingerprint != nil
        return fingerprint ?? .empty
    }

    func readFingerprint(
        reusing previous: StoreRevisionFingerprint? = nil,
        tables: StoreRevisionTables = .all
    ) -> StoreRevisionFingerprint? {
        try? makeFingerprint(reusing: previous, tables: previous == nil ? .all : tables)
    }

    private func makeFingerprint(
        reusing previous: StoreRevisionFingerprint?,
        tables: StoreRevisionTables
    ) throws -> StoreRevisionFingerprint {
        let signpostState = PerformanceSignpost.signposter
            .beginInterval("makeStoreRevisionFingerprint")
        defer {
            PerformanceSignpost.signposter
                .endInterval("makeStoreRevisionFingerprint", signpostState)
        }

        let context = ModelContext(modelContainer)
        var result = previous ?? .empty
        if tables.contains(.cards) { try fingerprintCards(into: &result, in: context) }
        if tables.contains(.inventory) { result.inventoryEvents = try fingerprintInventory(in: context) }
        if tables.contains(.activities) { result.collectionActivities = try fingerprintActivities(in: context) }
        if tables.contains(.prices) { try fingerprintPrices(into: &result, in: context) }
        if tables.contains(.artwork) { result.artwork = try fingerprintArtwork(in: context) }
        return result
    }

    private func fingerprintCards(into result: inout StoreRevisionFingerprint, in modelContext: ModelContext) throws {
        let cards = try modelContext.fetch(FetchDescriptor<CollectedCard>())
            .sorted { $0.collectionKey < $1.collectionKey }
        var cardHasher = Hasher()
        var magicHasher = Hasher()
        var stalePriceCollectionHasher = Hasher()
        var stalePriceTargetHasher = Hasher()
        var pendingMagicMigrationKeys = Set<String>()
        for card in cards {
            cardHasher.combine(card.collectionKey)
            cardHasher.combine(card.quantity)
            cardHasher.combine(card.dateAdded)
            cardHasher.combine(card.priceKey)
            cardHasher.combine(card.name)
            cardHasher.combine(card.game)
            cardHasher.combine(card.setName)
            cardHasher.combine(card.setCode)
            cardHasher.combine(card.cardNumber)
            cardHasher.combine(card.variantID)
            cardHasher.combine(card.variantLabel)
            // CollectionRow presents this provenance (including finish overlays).
            // A provenance-only save must invalidate the cached projection.
            cardHasher.combine(card.variantResolutionRaw)
            cardHasher.combine(card.magicTreatmentIDsRaw)
            cardHasher.combine(card.magicTreatmentQualifiersJSON)
            cardHasher.combine(card.itemKindRaw)
            cardHasher.combine(card.gradingCompanyRaw)
            cardHasher.combine(card.gradeRaw)
            cardHasher.combine(card.lowImageURL)
            cardHasher.combine(card.highImageURL)
            cardHasher.combine(card.userArtworkFilename)
            cardHasher.combine(card.setReleaseOrder)
            cardHasher.combine(card.catalogMetadataCheckedAt != nil)
            cardHasher.combine(card.catalogMetadataVersion)
            cardHasher.combine(card.catalogProviderID)
            cardHasher.combine(card.gradeLabel)
            cardHasher.combine(card.gradingQualifier)

            stalePriceCollectionHasher.combine(card.collectionKey)
            stalePriceCollectionHasher.combine(card.itemKindRaw)
            stalePriceTargetHasher.combine(card.collectionKey)
            stalePriceTargetHasher.combine(card.priceKey)
            stalePriceTargetHasher.combine(card.itemKindRaw)
            stalePriceTargetHasher.combine(card.catalogProviderID)
            stalePriceTargetHasher.combine(card.justTCGCardID)
            stalePriceTargetHasher.combine(card.justTCGVariantID)
            stalePriceTargetHasher.combine(card.catalogMetadataVersion)

            if card.cardGame == .magic {
                magicHasher.combine(card.collectionKey)
                magicHasher.combine(card.quantity)
                magicHasher.combine(card.variantID)
                magicHasher.combine(card.magicTreatmentMigrationVersion)
                magicHasher.combine(card.magicTreatmentIDsRaw)
                if card.magicTreatmentMigrationVersion < MagicTreatmentMigration.currentVersion {
                    pendingMagicMigrationKeys.insert(card.collectionKey)
                }
            }
        }

        result.cards = cardHasher.finalize()
        result.cardCount = cards.count
        result.magicCards = magicHasher.finalize()
        result.stalePriceCollectionFingerprint = stalePriceCollectionHasher.finalize()
        result.stalePriceTargetFingerprint = stalePriceTargetHasher.finalize()
        result.pendingMagicMigrationKeys = pendingMagicMigrationKeys
    }

    private func fingerprintInventory(in modelContext: ModelContext) throws -> Int {
        let inventoryEvents = try modelContext.fetch(FetchDescriptor<InventoryEvent>())
            .sorted { StoreRevisionFingerprinting.uuidPrecedes($0.eventID, $1.eventID) }
        var inventoryHasher = Hasher()
        for event in inventoryEvents {
            inventoryHasher.combine(event.eventID)
            inventoryHasher.combine(event.idempotencyKey)
            inventoryHasher.combine(event.kindRaw)
            inventoryHasher.combine(event.sourceRaw)
            inventoryHasher.combine(event.collectionKey)
            inventoryHasher.combine(event.priceStorageKey)
            inventoryHasher.combine(event.deltaQuantity)
            inventoryHasher.combine(event.occurredAt)
            inventoryHasher.combine(event.unitPriceUSDTenThousandths)
            inventoryHasher.combine(event.reversesEventID)
        }

        return inventoryHasher.finalize()
    }

    private func fingerprintActivities(in modelContext: ModelContext) throws -> Int {
        let collectionActivities = try modelContext.fetch(FetchDescriptor<CollectionActivity>())
            .sorted { StoreRevisionFingerprinting.uuidPrecedes($0.id, $1.id) }
        var activityHasher = Hasher()
        for activity in collectionActivities {
            activityHasher.combine(activity.id)
            activityHasher.combine(activity.kindRaw)
            activityHasher.combine(activity.collectionKey)
            activityHasher.combine(activity.deltaQuantity)
            activityHasher.combine(activity.quantity)
            activityHasher.combine(activity.resolvedQuantity)
            activityHasher.combine(activity.ledgerOperationIDs)
        }

        return activityHasher.finalize()
    }

    private func fingerprintPrices(into result: inout StoreRevisionFingerprint, in modelContext: ModelContext) throws {
        let priceRecords = try modelContext.fetch(FetchDescriptor<PriceRecord>())
            .sorted { $0.key < $1.key }
        var priceShapeHasher = Hasher()
        for record in priceRecords {
            priceShapeHasher.combine(record.key)
            priceShapeHasher.combine(record.game)
            priceShapeHasher.combine(record.magicTreatmentIDsRaw)
        }

        result.priceShape = priceShapeHasher.finalize()
        result.priceValues = StoreRevisionFingerprinting.priceValuesInKeyOrder(priceRecords)
    }

    private func fingerprintArtwork(in modelContext: ModelContext) throws -> Int {
        let artworkOverrides = try modelContext.fetch(FetchDescriptor<LocalArtworkOverride>())
            .sorted {
                if $0.collectionKey != $1.collectionKey {
                    return $0.collectionKey < $1.collectionKey
                }
                return $0.filename < $1.filename
            }
        var artworkHasher = Hasher()
        for override in artworkOverrides {
            artworkHasher.combine(override.collectionKey)
            artworkHasher.combine(override.filename)
        }

        return artworkHasher.finalize()
    }
}
