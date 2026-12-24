import Foundation
import OSLog
import SwiftData

struct GradedRescanPriceIdentity: Equatable, Sendable {
    let finish: PhysicalVariant?
    let printRun: PokemonPrintRun?
}

/// A single recorded change, kept only so it can be taken back.
struct CollectionMutation: Equatable, Sendable {
    let collectionKey: String
    let activityID: UUID?
    /// Whether the change created the row or incremented an existing one, which
    /// is the difference between deleting it and counting back down.
    let didInsert: Bool
    /// The ordered ledger lineage for this session-only mutation. A scan starts
    /// with its acquisition operation; each correction appends another
    /// operation without discarding what came before it.
    let ledgerOperationIDs: [UUID]
    /// A certified slab re-scan is a successful no-op: the certificate already
    /// identifies the physical object, so it must not create a second row or a
    /// second ledger acquisition.
    let wasDuplicate: Bool
    /// A certified rescan may refine identity without acquiring another copy.
    /// Resolve its final durable identity when that refinement unbinds pricing.
    let gradedIdentityToResolve: GradedRescanPriceIdentity?

    init(
        collectionKey: String,
        activityID: UUID?,
        didInsert: Bool,
        ledgerOperationIDs: [UUID] = [],
        wasDuplicate: Bool = false,
        gradedIdentityToResolve: GradedRescanPriceIdentity? = nil
    ) {
        self.collectionKey = collectionKey
        self.activityID = activityID
        self.didInsert = didInsert
        self.ledgerOperationIDs = ledgerOperationIDs
        self.wasDuplicate = wasDuplicate
        self.gradedIdentityToResolve = gradedIdentityToResolve
    }
}

/// Pricing evidence read from the corrected durable identity in the same write.
struct ScannerCorrectionReceipt: Sendable {
    let mutation: CollectionMutation
    let retainedGradedQuote: PriceLookup?
}

enum CollectionQuantityLimits {
    static let maximum = 1_000_000

    static func checkedAdd(_ lhs: Int, _ rhs: Int) throws -> Int {
        guard lhs >= 0, rhs >= 0 else {
            throw CollectionStoreError.quantityOutOfRange("negative quantity")
        }
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow, sum <= maximum else {
            throw CollectionStoreError.quantityOutOfRange("quantity exceeds \(maximum)")
        }
        return sum
    }

    static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow else { return rhs >= 0 ? Int.max : Int.min }
        return sum
    }
}

/// Keeps device-local artwork attached to a collection identity when that
/// identity is normalized or a physical copy is corrected to another key.
enum LocalArtworkOverrideRekeyer {
    private final class CleanupQueue: @unchecked Sendable {
        private final class ContextEntry {
            weak var context: ModelContext?
            var filenames = Set<String>()

            init(context: ModelContext) {
                self.context = context
            }
        }

        private let lock = NSLock()
        private var entriesByContext: [ObjectIdentifier: ContextEntry] = [:]

        func add(_ filename: String, context: ModelContext) {
            guard !filename.isEmpty else { return }
            lock.lock()
            let identifier = ObjectIdentifier(context)
            let entry: ContextEntry
            if let existing = entriesByContext[identifier], existing.context === context {
                entry = existing
            } else {
                entry = ContextEntry(context: context)
                entriesByContext[identifier] = entry
            }
            entry.filenames.insert(filename)
            lock.unlock()
        }

        func take(context: ModelContext) -> Set<String> {
            lock.lock()
            defer { lock.unlock() }
            let identifier = ObjectIdentifier(context)
            guard let entry = entriesByContext[identifier], entry.context === context else {
                entriesByContext[identifier] = nil
                return []
            }
            entriesByContext[identifier] = nil
            return entry.filenames
        }

        func restore(_ filenames: Set<String>, context: ModelContext) {
            guard !filenames.isEmpty else { return }
            lock.lock()
            let identifier = ObjectIdentifier(context)
            let entry: ContextEntry
            if let existing = entriesByContext[identifier], existing.context === context {
                entry = existing
            } else {
                entry = ContextEntry(context: context)
                entriesByContext[identifier] = entry
            }
            entry.filenames.formUnion(filenames)
            lock.unlock()
        }

        func discard(context: ModelContext) {
            lock.lock()
            let identifier = ObjectIdentifier(context)
            if entriesByContext[identifier]?.context === context {
                entriesByContext[identifier] = nil
            }
            lock.unlock()
        }
    }

    private static let cleanupQueue = CleanupQueue()

    enum DestinationPolicy {
        /// Combine overrides for two rows that represent the same identity.
        case newestWins
        /// Keep the destination's own artwork when moving a different identity
        /// onto it, using source artwork only when the destination has none.
        case preserveExisting
    }

    struct PreparedMove {
        fileprivate let destinationKey: String
        fileprivate let sourceRows: [LocalArtworkOverride]
        fileprivate let destinationRows: [LocalArtworkOverride]
        fileprivate let preferred: LocalArtworkOverride
        fileprivate let preservingSource: Bool
        fileprivate let destinationPolicy: DestinationPolicy
    }

    static func rekey(
        from sourceKey: String,
        to destinationKey: String,
        preservingSource: Bool = false,
        destinationPolicy: DestinationPolicy = .newestWins,
        in context: ModelContext
    ) throws {
        apply(
            try prepareMove(
                from: sourceKey,
                to: destinationKey,
                preservingSource: preservingSource,
                destinationPolicy: destinationPolicy,
                in: context
            ),
            in: context
        )
    }

    /// Fetches and resolves both sides before a caller begins a larger write.
    /// Applying the returned plan performs only in-memory model edits.
    static func prepareMove(
        from sourceKey: String,
        to destinationKey: String,
        preservingSource: Bool = false,
        destinationPolicy: DestinationPolicy = .newestWins,
        in context: ModelContext
    ) throws -> PreparedMove? {
        guard sourceKey != destinationKey else { return nil }
        let sourceRows = try context.fetch(
            FetchDescriptor<LocalArtworkOverride>(
                predicate: #Predicate { $0.collectionKey == sourceKey }
            )
        )
        guard !sourceRows.isEmpty else { return nil }
        let destinationRows = try context.fetch(
            FetchDescriptor<LocalArtworkOverride>(
                predicate: #Predicate { $0.collectionKey == destinationKey }
            )
        )
        let sourcePreferred = sourceRows.max(by: isOlder)
        let destinationPreferred = destinationRows.max(by: isOlder)
        let preferred: LocalArtworkOverride?
        switch destinationPolicy {
        case .newestWins:
            preferred = (sourceRows + destinationRows).max(by: isOlder)
        case .preserveExisting:
            preferred = destinationPreferred ?? sourcePreferred
        }
        guard let preferred else { return nil }

        return PreparedMove(
            destinationKey: destinationKey,
            sourceRows: sourceRows,
            destinationRows: destinationRows,
            preferred: preferred,
            preservingSource: preservingSource,
            destinationPolicy: destinationPolicy
        )
    }

    static func apply(_ move: PreparedMove?, in context: ModelContext) {
        guard let move else { return }

        let destinationPreferred = move.destinationRows.max(by: isOlder)
        if case .preserveExisting = move.destinationPolicy {
            let sourcePreferred = move.sourceRows.max(by: isOlder)
            if destinationPreferred == nil, let sourcePreferred {
                context.insert(
                    LocalArtworkOverride(
                        collectionKey: move.destinationKey,
                        filename: sourcePreferred.filename,
                        updatedAt: sourcePreferred.updatedAt
                    )
                )
            }
            for duplicate in move.sourceRows where duplicate !== sourcePreferred {
                delete(duplicate, in: context)
            }
            if let destinationPreferred {
                for duplicate in move.destinationRows where duplicate !== destinationPreferred {
                    delete(duplicate, in: context)
                }
            }
            // Keep one mapping on the source key even when the source row is
            // about to disappear. Undo and recent-removal restore can then
            // recover that card's own image.
            return
        }

        if move.preservingSource {
            if let destination = destinationPreferred {
                if destination.filename != move.preferred.filename {
                    cleanupQueue.add(destination.filename, context: context)
                }
                destination.filename = move.preferred.filename
                destination.updatedAt = move.preferred.updatedAt
                for duplicate in move.destinationRows where duplicate !== destination {
                    delete(duplicate, in: context)
                }
            } else {
                context.insert(
                    LocalArtworkOverride(
                        collectionKey: move.destinationKey,
                        filename: move.preferred.filename,
                        updatedAt: move.preferred.updatedAt
                    )
                )
            }
            return
        }

        move.preferred.collectionKey = move.destinationKey
        for duplicate in move.sourceRows + move.destinationRows where duplicate !== move.preferred {
            delete(duplicate, in: context)
        }
    }

    /// Files are removed only after the model save that deleted their mappings.
    /// If a reference lookup fails, retain the candidate for another save on
    /// this context; launch-time sweeping eventually handles a context that is
    /// no longer active.
    static func removePendingFilesAfterSave(in context: ModelContext) {
        let candidates = takePendingFilesAfterSave(in: context)
        let failedChecks = Set(candidates.filter {
            !CollectionArtworkStore.removeIfUnreferenced($0, in: context)
        })
        cleanupQueue.restore(failedChecks, context: context)
    }

    /// Returns durable cleanup candidates so a caller with expensive directory
    /// work can release the ownership serializer before touching the filesystem.
    static func takePendingFilesAfterSave(in context: ModelContext) -> Set<String> {
        cleanupQueue.take(context: context)
    }

    static func discardPendingFilesAfterRollback(in context: ModelContext) {
        cleanupQueue.discard(context: context)
    }

    private static func delete(_ override: LocalArtworkOverride, in context: ModelContext) {
        cleanupQueue.add(override.filename, context: context)
        context.delete(override)
    }

    static func enqueueFileRemoval(_ filename: String, in context: ModelContext) {
        cleanupQueue.add(filename, context: context)
    }

    private static func isOlder(_ lhs: LocalArtworkOverride, _ rhs: LocalArtworkOverride) -> Bool {
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt < rhs.updatedAt }
        return lhs.filename < rhs.filename
    }
}

/// Repairs the local half of artwork identity transitions and retires only
/// references that are outside the collection's restore window.
enum ArtworkOrphanSweep {
    struct OverrideSnapshot: Equatable, Sendable {
        let collectionKey: String
        let filename: String
        let updatedAt: Date
    }

    struct Snapshot: Sendable {
        let liveCardKeys: Set<String>
        let canonicalKeysByLegacyKey: [String: Set<String>]
        let overrides: [OverrideSnapshot]
        let recentActivityKeys: Set<String>
        let referencedFilenames: Set<String>
        let restorableFilenames: Set<String>
    }

    struct Report: Equatable, Sendable {
        let repairedLegacyAliases: Int
        let removedOverrides: Int
        let removedFiles: Int
    }

    struct CleanupPlan: Equatable, Sendable {
        let repairedLegacyAliases: Int
        let removedOverrides: Int
        let filesToRemove: Set<String>
    }

    /// Captures the read-only artwork inventory away from the ownership
    /// lock. `prepare` re-fetches every candidate it plans to mutate.
    static func snapshot(in container: ModelContainer, now: Date = .now) throws -> Snapshot {
        let context = ModelContext(container)
        let cards = try context.fetch(FetchDescriptor<CollectedCard>())
        let overrides = try context.fetch(FetchDescriptor<LocalArtworkOverride>())
        let recentActivityCutoff = now.addingTimeInterval(-CollectionActivity.restoreWindow)
        let activities = try context.fetch(
            FetchDescriptor<CollectionActivity>(
                predicate: #Predicate { $0.occurredAt >= recentActivityCutoff }
            )
        )
        let liveKeys = Set(cards.map(\.collectionKey))
        var canonicalKeysByLegacyKey: [String: Set<String>] = [:]
        for canonicalKey in liveKeys {
            for legacyKey in MagicTreatmentKeyCodec.legacyCollectionKeys(for: canonicalKey) {
                canonicalKeysByLegacyKey[legacyKey, default: []].insert(canonicalKey)
            }
        }
        let recentActivities = activities.filter {
            now.timeIntervalSince($0.occurredAt) <= CollectionActivity.restoreWindow
        }
        // A legacy photo may be reachable only through the removal snapshot
        // until the card is restored or its undo window expires.
        let decoder = JSONDecoder()
        let restorableFilenames = Set(recentActivities.compactMap {
            removalArtworkFilename(in: $0, decoder: decoder)
        })
        return Snapshot(
            liveCardKeys: liveKeys,
            canonicalKeysByLegacyKey: canonicalKeysByLegacyKey,
            overrides: overrides.map {
                OverrideSnapshot(
                    collectionKey: $0.collectionKey,
                    filename: $0.filename,
                    updatedAt: $0.updatedAt
                )
            },
            recentActivityKeys: Set(recentActivities.map(\.collectionKey)),
            referencedFilenames: Set(overrides.map(\.filename))
                .union(cards.compactMap(\.userArtworkFilename)),
            restorableFilenames: restorableFilenames
        )
    }

    static func removalArtworkFilename(in activity: CollectionActivity, decoder: JSONDecoder) -> String? {
        guard activity.kind == .removed, let data = activity.removalSnapshotData else { return nil }
        return (try? decoder.decode(RemovedCardSnapshot.self, from: data))?.userArtworkFilename
    }

    /// Compatibility entry point for isolated callers. Production runs
    /// `prepare` inside the writer and performs its returned file cleanup
    /// after releasing the serializer.
    static func run(in context: ModelContext, now: Date = .now) throws -> Report {
        let agedFiles = CollectionArtworkStore.agedFilenames(
            olderThan: now.addingTimeInterval(-24 * 60 * 60)
        )
        let plan = try prepare(
            in: context,
            snapshot: snapshot(in: context.container, now: now),
            agedFileCandidates: agedFiles,
            now: now
        )
        let removedFiles = CollectionArtworkStore.removeFiles(named: plan.filesToRemove)
        return Report(
            repairedLegacyAliases: plan.repairedLegacyAliases,
            removedOverrides: plan.removedOverrides,
            removedFiles: removedFiles
        )
    }

    static func prepare(
        in context: ModelContext,
        snapshot: Snapshot,
        agedFileCandidates: Set<String>,
        now: Date = .now
    ) throws -> CleanupPlan {
        var repairedAliases = 0
        var removedOverrides = 0
        let recentActivityCutoff = now.addingTimeInterval(-CollectionActivity.restoreWindow)
        do {
            let orphanKeys = Set(
                snapshot.overrides
                    .map(\.collectionKey)
                    .filter { !snapshot.liveCardKeys.contains($0) }
            )
            for legacyKey in orphanKeys {
                guard let canonicalKeys = snapshot.canonicalKeysByLegacyKey[legacyKey],
                      canonicalKeys.count == 1,
                      let canonicalKey = canonicalKeys.first,
                      try context.fetchCount(
                        FetchDescriptor<CollectedCard>(
                            predicate: #Predicate { $0.collectionKey == legacyKey }
                        )
                      ) == 0,
                      try context.fetchCount(
                        FetchDescriptor<CollectedCard>(
                            predicate: #Predicate { $0.collectionKey == canonicalKey }
                        )
                      ) > 0 else { continue }
                try LocalArtworkOverrideRekeyer.rekey(
                    from: legacyKey,
                    to: canonicalKey,
                    destinationPolicy: .newestWins,
                    in: context
                )
                repairedAliases += 1
            }

            for candidate in snapshot.overrides
            where !snapshot.liveCardKeys.contains(candidate.collectionKey)
                && !snapshot.recentActivityKeys.contains(candidate.collectionKey)
                && now.timeIntervalSince(candidate.updatedAt) > CollectionActivity.restoreWindow {
                let key = candidate.collectionKey
                let filename = candidate.filename
                let updatedAt = candidate.updatedAt
                guard try context.fetchCount(
                    FetchDescriptor<CollectedCard>(
                        predicate: #Predicate { $0.collectionKey == key }
                    )
                ) == 0,
                      try context.fetchCount(
                        FetchDescriptor<CollectionActivity>(
                            predicate: #Predicate {
                                $0.collectionKey == key
                                    && $0.occurredAt > recentActivityCutoff
                            }
                        )
                      ) == 0 else { continue }
                let currentOverrides = try context.fetch(
                    FetchDescriptor<LocalArtworkOverride>(
                        predicate: #Predicate { $0.collectionKey == key }
                    )
                )
                guard let current = currentOverrides.first(where: {
                    $0.filename == filename && $0.updatedAt == updatedAt
                }) else { continue }
                LocalArtworkOverrideRekeyer.enqueueFileRemoval(current.filename, in: context)
                context.delete(current)
                removedOverrides += 1
            }

            if context.hasChanges {
                try context.save()
            }
            let pendingCleanupFiles = LocalArtworkOverrideRekeyer.takePendingFilesAfterSave(
                in: context
            )

            let candidateFiles = agedFileCandidates
                .subtracting(snapshot.referencedFilenames)
                .union(pendingCleanupFiles)
                .subtracting(snapshot.restorableFilenames)
            var filesToRemove = Set<String>()
            let candidateFilenameList = Array(candidateFiles)
            if !candidateFilenameList.isEmpty {
                let currentOverrideFilenames = Set(
                    try context.fetch(
                        FetchDescriptor<LocalArtworkOverride>(
                            predicate: #Predicate {
                                candidateFilenameList.contains($0.filename)
                            }
                        )
                    ).map(\.filename)
                )
                let currentLegacyFilenames = Set(
                    try context.fetch(
                        FetchDescriptor<CollectedCard>(
                            predicate: #Predicate {
                                $0.userArtworkFilename != nil
                            }
                        )
                    ).compactMap(\.userArtworkFilename)
                    .filter(candidateFiles.contains)
                )
                filesToRemove = candidateFiles.subtracting(currentOverrideFilenames)
                    .subtracting(currentLegacyFilenames)
            }
            return CleanupPlan(
                repairedLegacyAliases: repairedAliases,
                removedOverrides: removedOverrides,
                filesToRemove: filesToRemove
            )
        } catch {
            context.rollback()
            LocalArtworkOverrideRekeyer.discardPendingFilesAfterRollback(in: context)
            throw error
        }
    }
}

enum CollectionVariantCorrectionMode: Equatable, Sendable {
    case visibleCorrection
    case quietBackfill
}

struct CollectionVariantCorrectionClaim: Equatable, Sendable {
    let activityID: UUID
    let quantity: Int
}

/// Owns the scanner's durable writes on a SwiftData model actor.
///
/// The scanner view model is deliberately main-actor isolated because it owns
/// presentation and recognition state. This actor owns the context used for
/// collection identity lookup, price staging, inventory/activity writes, undo,
/// and variant correction. Only value snapshots and `CollectionMutation` cross
/// the boundary; no SwiftData model object is returned to the view model.
@ModelActor
actor ScannerCollectionWriter: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    #if DEBUG
    private var saveOverrideForTesting: (@Sendable () throws -> Void)?

    func setSaveOverrideForTesting(_ override: (@Sendable () throws -> Void)?) {
        saveOverrideForTesting = override
    }
    #endif

    private func performOwnershipWrite<T>(
        _ body: (ModelContext) throws -> T
    ) throws -> T {
        try CollectionWriteSerializer.perform(
            container: modelContext.container,
            timeout: .wait,
            body
        )
    }

    func addCatalog(
        _ details: CatalogCardDetails, resolved: ResolvedVariant, pokemonPrintRun: PokemonPrintRun?,
        displayedPrice: PriceLookup? = nil,
        shouldContinue: StorageGenerationContinuation
    ) throws -> (mutation: CollectionMutation, storageID: String, catalogLookup: PriceLookup, priceSaved: Bool) {
        let (mutation, storageID) = try performOwnershipWrite { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            try validateCatalogSelection(details, resolved: resolved, pokemonPrintRun: pokemonPrintRun, in: context)
            let store = CollectionStore(context: context)
            let mutation = try store.add(details.card, resolved: resolved, pokemonPrintRun: pokemonPrintRun,
                identityResolution: .catalogSelected, setReleaseOrder: details.set.releaseOrder,
                matchCatalogAliases: true, savesChanges: false)
            let key = mutation.collectionKey
            var descriptor = FetchDescriptor<CollectedCard>(predicate: #Predicate { $0.collectionKey == key })
            descriptor.fetchLimit = 1
            guard let row = try context.fetch(descriptor).first else {
                throw CollectionStoreError.missingDestinationRow(key)
            }
            let storageID = row.priceStorageID
            try validatePokemonAuthority(details.card, in: context)
            try saveModelContext(context)
            return (mutation, storageID)
        }
        let treatments = MagicTreatmentKeyCodec.storedIDs(from: details.card.magicTreatments(for: resolved.variant))
        // The quote on screen can be newer than the one inside the card's
        // details. Saving the older one made the price change on adding.
        let lookup = displayedPrice ?? CardPricing.price(for: details.card, variant: resolved.variant,
            magicTreatments: details.card.magicTreatments(for: resolved.variant),
            pokemonPrintRun: pokemonPrintRun, at: details.retrievedAt)
        // Ownership has committed. A later price failure must return the
        // durable receipt, never throw into a retry of the acquisition.
        let priceSaved = (try? storeCatalogPrice(lookup, game: details.card.game, printingID: storageID,
            variantID: resolved.variant?.id, at: details.retrievedAt, treatments: treatments,
            collectionKey: mutation.collectionKey,
            shouldContinue: shouldContinue)) ?? false
        return (mutation, storageID, lookup, priceSaved)
    }

    /// The admission a collector's own catalog pick must pass, shared by a
    /// Browse addition and a scan's card replacement.
    private func validateCatalogSelection(
        _ details: CatalogCardDetails, resolved: ResolvedVariant, pokemonPrintRun: PokemonPrintRun?,
        in context: ModelContext
    ) throws {
        let authority = CollectionStoreSessionRegistry.shared
            .mutationAuthority(for: details.card.game, container: context.container)
        try authority.adapter?.validateBrowseAcquisition(
            printingID: details.card.physicalPrintingID, variantID: resolved.variant?.id)
        if details.card.game == .pokemon, details.collectionWriteUnavailableReason != nil {
            throw CollectionStoreError.unverifiedPokemonPrinting
        }
        try validatePokemonAcquisition(details.card, finish: resolved.variant, printRun: pokemonPrintRun, in: context)
    }

    /// Swaps a scanned copy for the card the collector picked. The new card
    /// passes the same admission as a Browse addition, and its catalog price
    /// is staged in the same save as the swap. Returns nil when the scanned
    /// copy is no longer in the collection.
    func replace(
        card previousCard: IdentifiedCard,
        variant previousVariant: PhysicalVariant?,
        printRun previousPrintRun: PokemonPrintRun?,
        previousCollectionKey: String,
        previousLedgerOperationIDs: [UUID],
        activityID: UUID?,
        with details: CatalogCardDetails,
        resolved: ResolvedVariant,
        pokemonPrintRun: PokemonPrintRun?,
        price: PriceLookup
    ) throws -> CollectionMutation? {
        let signpostID = PerformanceSignpost.makeID()
        let signpostState = PerformanceSignpost.beginInterval(
            "scannerPersistence", id: signpostID, "operation=replace")
        defer { PerformanceSignpost.endInterval("scannerPersistence", signpostState, "operation=replace") }

        return try performOwnershipWrite { context in
            try validateCatalogSelection(details, resolved: resolved, pokemonPrintRun: pokemonPrintRun, in: context)
            stagePrice(price, for: details.card, variant: resolved.variant,
                       pokemonPrintRun: pokemonPrintRun, in: context)
            let mutation = try CollectionStore(context: context).replaceIdentity(
                of: previousCard, variant: previousVariant, printRun: previousPrintRun,
                previousCollectionKey: previousCollectionKey,
                previousLedgerOperationIDs: previousLedgerOperationIDs, activityID: activityID,
                with: details.card, resolved: resolved, pokemonPrintRun: pokemonPrintRun,
                setReleaseOrder: details.set.releaseOrder
            )
            if mutation == nil {
                // Like a finish correction: a missing source must not leave an
                // unsaved price in this context for a later write.
                context.rollback()
            }
            return mutation
        }
    }

    func undoCatalog(_ mutation: CollectionMutation, shouldContinue: StorageGenerationContinuation) throws {
        try performOwnershipWrite { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            try CollectionStore(context: context).undo(mutation)
        }
    }

    func storeCatalogPrice(
        _ lookup: PriceLookup, game: CardGame, printingID: String, variantID: String?,
        at fetchedAt: Date = .now, treatments: [String] = [], marketVariantID: String? = nil,
        collectionKey: String? = nil,
        shouldContinue: StorageGenerationContinuation
    ) throws -> Bool {
        try performOwnershipWrite { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            guard lookup.hasObservation else { return true }
            // Already inside the fresh serialized checkpoint; this store saves
            // directly rather than recursively acquiring the ownership lock.
            let prices = PriceStore(context: context)
            // Match PriceStore's checkpoint replay: quote provenance is in
            // lookup.fetchedAt, while clock-skew checks use the actual write time.
            let writeDate: Date
            if case .price = lookup { writeDate = .now }
            else { writeDate = fetchedAt }
            let accepted: Bool
            if let collectionKey {
                accepted = prices.storeOwnedPrice(lookup, collectionKey: collectionKey,
                    at: writeDate, marketVariantID: marketVariantID)
            } else {
                accepted = prices.store(lookup, game: game, printingID: printingID, variantID: variantID,
                    marketVariantID: marketVariantID, at: writeDate, treatmentIDs: treatments)
            }
            guard accepted else {
                context.rollback()
                return false
            }
            return prices.save(shouldContinue: shouldContinue)
        }
    }

    func reconcileOwnedPrice(_ lookup: PriceLookup, collectionKey: String,
                             expectedSelectedKey: String? = nil, expectedRowCount: Int? = nil,
                             shouldContinue: StorageGenerationContinuation) throws -> OwnedPriceReconciliation {
        try performOwnershipWrite { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            let rows = try context.fetch(FetchDescriptor<CollectedCard>(
                predicate: #Predicate { $0.collectionKey == collectionKey }))
            guard let card = rows.first else {
                throw CollectionStoreError.missingDestinationRow(collectionKey)
            }
            let prices = PriceStore(context: context)
            if let expectedSelectedKey {
                guard expectedRowCount.map({ $0 == rows.count }) ?? true,
                      Set(rows.map(\.priceKey)).count == 1,
                      try rows.allSatisfy({ row in
                          guard row.quantity > 0, row.itemKind == .rawCard,
                                !UnverifiedReportKey.hasReport(row.collectionKey),
                                !PokemonReviewedPhysicalObjects.requiresReview(row) else { return false }
                          return (try prices.selectedRecord(for: row)?.key ?? row.priceKey) == expectedSelectedKey
                      }) else { throw CollectionStoreError.staleQuantity }
            }
            // Every caller crossed a network await. A catalog activation in that
            // window can replace this instrument's mapping, and an owner with no
            // prior price left activation nothing to withdraw. Check the quote
            // against the live authority for the key it would be written under.
            let existingSelected = try prices.selectedRecord(for: card)
            let reason = PriceStore.ownedPriceRetentionReason(existing: existingSelected, incoming: lookup)
            let destinationKey = expectedSelectedKey
                ?? (reason != nil ? existingSelected?.key : nil)
                ?? card.priceKey
            if let price = lookup.usablePrice,
               !CollectionStore.acceptsCatalogPrice(price, game: card.cardGame,
                   key: destinationKey, in: context.container) {
                throw PriceQuoteError.identityMismatch
            }
            guard prices.storeOwnedPrice(lookup, collectionKey: collectionKey) else {
                context.rollback()
                throw PriceStore.CheckpointWriteError()
            }
            guard prices.save(shouldContinue: shouldContinue) else {
                context.rollback()
                guard shouldContinue() else { throw CancellationError() }
                throw PriceStore.CheckpointWriteError()
            }
            let selected = try prices.selectedRecord(for: card)
            return OwnedPriceReconciliation(selectedKey: selected?.key ?? card.priceKey,
                display: PokemonReviewedPhysicalObjects.requiresReview(card) ? .unknown : (selected?.display ?? .unknown),
                retainedReason: reason)
        }
    }

    /// The detail lookup spans a network await. Match the current owner in
    /// the serialized write and let an eligible price from another check win.
    func fillMissingMarketPrice(
        _ quote: CardMarketHistoryResult.Quote, request: CardMarketHistoryRequest,
        collectionKey: String, at date: Date = .now,
        shouldContinue: StorageGenerationContinuation
    ) throws -> PriceDisplay? {
        try performOwnershipWrite { context in
            try Task.checkCancellation()
            guard shouldContinue(), let price = quote.current(at: date) else { return nil }
            let rows = try context.fetch(FetchDescriptor<CollectedCard>(
                predicate: #Predicate { $0.collectionKey == collectionKey }))
            guard let card = rows.first, !request.exactQuotePrintings.isEmpty else { return nil }
            if request.requiresCatalogMapping {
                let authority = CollectionStoreSessionRegistry.shared.mutationAuthority(
                    for: request.game, container: context.container)
                guard let adapter = authority.adapter, adapter.generation == request.authorityGeneration else { return nil }
                try adapter.validateBrowseAcquisition(printingID: request.catalogID ?? request.printingID,
                    variantID: request.variantID)
            }
            for row in rows {
                let current = CardMarketHistoryRequest(card: row)
                guard row.quantity > 0, current.itemKind == request.itemKind, current.game == request.game,
                      current.catalogID == request.catalogID, current.variantID == request.variantID,
                      current.printRun == request.printRun, current.treatments.sorted() == request.treatments.sorted(),
                      request.requiresCatalogMapping || current.exactProductID == nil
                        || current.exactProductID == request.exactProductID,
                      !PokemonReviewedPhysicalObjects.requiresReview(row) else { return nil }
            }
            let prices = PriceStore(context: context)
            let selected = try prices.selectedRecord(for: card)
            if let selected, PortfolioPriceEligibility.eligibleUnitPrice(
                amount: selected.display(at: date).amount, currencyCode: selected.currencyCode) != nil {
                return selected.display(at: date)
            }
            guard prices.storeOwnedPrice(.price(price), collectionKey: collectionKey,
                at: date, marketVariantID: price.sourceVariantID) else {
                context.rollback()
                throw PriceStore.CheckpointWriteError()
            }
            guard prices.save(shouldContinue: shouldContinue) else {
                context.rollback()
                guard shouldContinue() else { return nil }
                throw PriceStore.CheckpointWriteError()
            }
            return try prices.selectedRecord(for: card)?.display(at: date)
        }
    }

    func addGradedSelection(
        underlying card: IdentifiedCard, variant: GradedVariant, finish: PhysicalVariant? = nil,
        certificationNumber: String?, setReleaseOrder: Int?, pokemonPrintRun: PokemonPrintRun?,
        shouldContinue: StorageGenerationContinuation
    ) throws -> CollectionMutation {
        try withoutActuallyEscaping(shouldContinue) { escapingShouldContinue in
            try performOwnershipWrite { context in
                try Task.checkCancellation()
                guard escapingShouldContinue() else { throw CancellationError() }
                try validatePokemonAcquisition(card, finish: finish, printRun: pokemonPrintRun, in: context)
                return try CollectionStore(context: context).addGraded(underlying: card, variant: variant,
                    certificationNumber: certificationNumber, setReleaseOrder: setReleaseOrder,
                    pokemonPrintRun: pokemonPrintRun,
                    resolved: ResolvedVariant(variant: finish, resolution: .userConfirmed),
                    shouldContinue: escapingShouldContinue)
            }
        }
    }

    /// A slab the user describes by grader and grade when the market has no
    /// listing for it yet. It is stored unbound; the background graded refresh
    /// binds and prices it once the vendor publishes that exact slab.
    func addManualGradedSelection(
        underlying card: IdentifiedCard, company: GradingCompany, grade: CardGrade,
        finish: PhysicalVariant?, certificationNumber: String?,
        setReleaseOrder: Int?, pokemonPrintRun: PokemonPrintRun?,
        shouldContinue: StorageGenerationContinuation
    ) throws -> CollectionMutation {
        try withoutActuallyEscaping(shouldContinue) { escapingShouldContinue in
            try performOwnershipWrite { context in
                try Task.checkCancellation()
                guard escapingShouldContinue() else { throw CancellationError() }
                try validatePokemonAcquisition(card, finish: finish, printRun: pokemonPrintRun, in: context)
                return try CollectionStore(context: context).addScannedGraded(underlying: card, company: company,
                    grade: grade, certificationNumber: certificationNumber, setReleaseOrder: setReleaseOrder,
                    pokemonPrintRun: pokemonPrintRun,
                    resolved: ResolvedVariant(variant: finish, resolution: .userConfirmed),
                    source: .gradedCatalog)
            }
        }
    }

    func addSealedSelection(_ product: SealedProductSummary, game: CardGame,
                            shouldContinue: StorageGenerationContinuation) throws -> CollectionMutation {
        try performOwnershipWrite { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            return try CollectionStore(context: context).addSealed(product, game: game)
        }
    }

    func repairQuantities(_ defects: [LedgerIntegrityDefect],
                          shouldContinue: StorageGenerationContinuation) throws {
        try performOwnershipWrite { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            try CollectionStore.repairQuantityMismatches(defects, in: context)
        }
    }

    func backfillPokemonReleaseOrder(_ sets: [CatalogSet],
                                     shouldContinue: StorageGenerationContinuation) throws {
        let setByProviderID = sets.reduce(into: [String: CatalogSet]()) { result, set in
            result[set.providerID] = result[set.providerID] ?? set
        }
        func set(for providerID: String) -> CatalogSet? {
            let components = providerID.split(separator: "-")
            guard components.count > 1 else { return nil }
            for end in stride(from: components.count - 1, through: 1, by: -1) {
                if let set = setByProviderID[components[..<end].joined(separator: "-")] { return set }
            }
            return nil
        }
        try performOwnershipWrite { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            let pokemonRawValue = CardGame.pokemon.rawValue
            let cards = try context.fetch(FetchDescriptor<CollectedCard>(predicate: #Predicate { $0.game == pokemonRawValue }))
            for card in cards {
                guard let set = set(for: card.catalogProviderID ?? card.providerID) else { continue }
                if card.pokemonPrintRunRaw != nil,
                   !PokemonMasterSetDefinition.hasSeparatePrintRuns(setProviderID: set.providerID) {
                    let oldPriceKey = card.priceKey
                    card.pokemonPrintRunRaw = nil
                    try PriceIdentityLineageMigration.migrate(from: oldPriceKey, to: card.priceKey,
                        game: card.cardGame, printingID: card.priceStorageID, variantID: card.variantID,
                        treatmentIDs: card.priceTreatmentIDs, in: context)
                }
                if card.setReleaseOrder != set.sortRank { card.setReleaseOrder = set.sortRank }
            }
            if context.hasChanges { try context.save() }
        }
    }

    func add(_ candidate: CollectionCommitCandidate,
             shouldContinue: @escaping StorageGenerationContinuation = { true }) throws -> CollectionMutation {
        let persistenceID = PerformanceSignpost.makeID()
        let signpostState = PerformanceSignpost.beginInterval(
            "scannerPersistence",
            id: persistenceID,
            "operation=add"
        )
        defer {
            PerformanceSignpost.endInterval("scannerPersistence", signpostState, "operation=add")
        }

        return try performOwnershipWrite { context in
          do {
            guard shouldContinue() else { throw CancellationError() }
            try validateScanAcquisition(candidate, in: context)
            let store = CollectionStore(context: context)

            if let slab = candidate.subject.slab {
                switch candidate.gradedOutcome {
                case let .bound(variant):
                    return try store.addGraded(
                        underlying: candidate.card,
                        variant: variant,
                        certificationNumber: slab.certificationNumber,
                        setReleaseOrder: candidate.card.setReleaseOrder,
                        pokemonPrintRun: candidate.pokemonPrintRun,
                        identityResolution: candidate.identityResolution,
                        resolved: candidate.resolved,
                        source: .scan,
                        shouldContinue: shouldContinue
                    )
                case .cardNotTracked, .noGradedListings, .gradeNotTracked,
                     .blocked, .unavailable, .none:
                    let mutation = try store.addScannedGraded(
                        underlying: candidate.card,
                        company: slab.company,
                        grade: slab.grade,
                        certificationNumber: slab.certificationNumber,
                        setReleaseOrder: candidate.card.setReleaseOrder,
                        pokemonPrintRun: candidate.pokemonPrintRun,
                        identityResolution: candidate.identityResolution,
                        resolved: candidate.resolved,
                        savesChanges: false
                    )
                    try saveModelContext(context, acquisitionIdentifier: candidate.acquisitionIdentifier,
                        shouldContinue: shouldContinue)
                    store.invalidateIdentityAliasCache()
                    return mutation
                }
            }

            // Resolve/import aliases before deriving the price key. Imported rows
            // deliberately keep their local identity while catalog normalization
            // may have found a canonical provider id; staging first could write the
            // quote under the obsolete synthetic key and lose lineage on re-import.
            let mutation = try store.add(
                candidate.card,
                resolved: candidate.resolved,
                source: .scan,
                pokemonPrintRun: candidate.pokemonPrintRun,
                identityResolution: candidate.identityResolution,
                matchCatalogAliases: true,
                savesChanges: false,
                signpostID: persistenceID
            )
            guard let stored = store.card(forKey: mutation.collectionKey) else {
                throw CollectionStoreError.missingDestinationRow(mutation.collectionKey)
            }
            // Both add and correction use the same staging gate: a lookup with
            // no provider observation must leave the price ledger untouched.
            stagePrice(candidate.price, for: stored, in: context)
            try validateScanAcquisition(candidate, in: context)
            try saveModelContext(context, acquisitionIdentifier: candidate.acquisitionIdentifier,
                shouldContinue: shouldContinue)
            return mutation
          } catch {
            // The staged add, ledger event, activity and price write are one
            // transaction from the writer's perspective. In particular, a
            // failed final save must not leave the context carrying the add
            // into the next successful scan.
            context.rollback()
            throw error
          }
        }
    }

    func containsCollectionEntry(for candidate: CollectionCommitCandidate) throws -> Bool {
        try performOwnershipWrite { context in
            if candidate.identifier.game == .onePiece || candidate.identifier.game == .pokemon {
                try validateScanAcquisition(candidate, in: context)
            }
            try validateAcquisitionContext(candidate.acquisitionIdentifier, in: context)
            let baseKey = candidate.card.collectionKey(variant: candidate.resolved.variant)
            let key = candidate.pokemonPrintRun.map {
                "\(baseKey)@\($0.rawValue)"
            } ?? baseKey
            return CollectionStore(context: context).card(forKey: key) != nil
        }
    }

    /// A newly scanned slab is a plain ownership insert. Only the uncommon
    /// case that merges into an existing unbound slab needs the price-identity
    /// migration gate before `addGraded` promotes its vendor identity.
    func requiresPriceIdentityExclusivity(
        for candidate: CollectionCommitCandidate
    ) -> Bool {
        guard let slab = candidate.subject.slab else { return false }
        let treatmentIDs = MagicTreatmentKeyCodec.storedIDs(
            from: candidate.card.unambiguousMagicTreatments
        )
        let isBound: Bool
        if case .bound? = candidate.gradedOutcome { isBound = true } else { isBound = false }
        // An unbound certless scan never rewrites an existing holding's
        // identity; it merges an exact match or inserts a separate holding.
        if slab.certificationNumber != nil || isBound,
           PriceIdentityWritePreflight.requiresScannedGradedVariantRepair(
            container: modelContainer,
            game: candidate.card.game,
            providerID: candidate.card.providerID,
            grade: slab.grade,
            company: slab.company,
            certificationNumber: slab.certificationNumber,
            pokemonPrintRun: candidate.pokemonPrintRun,
            treatmentIDs: treatmentIDs,
            toVariantID: candidate.resolved.variant?.id
        ) { return true }
        guard isBound else { return false }
        return PriceIdentityWritePreflight.requiresGradedPromotion(
            container: modelContainer,
            game: candidate.card.game,
            providerID: candidate.card.providerID,
            grade: slab.grade,
            company: slab.company,
            certificationNumber: slab.certificationNumber,
            pokemonPrintRun: candidate.pokemonPrintRun,
            treatmentIDs: treatmentIDs
        )
    }

    func requiresPriceIdentityExclusivity(
        forRawConversion scan: RecentScan,
        evidence: GradedSlabEvidence
    ) -> Bool {
        // Conversion uses the unbound scanned path; see above.
        guard evidence.certificationNumber != nil else { return false }
        return PriceIdentityWritePreflight.requiresScannedGradedVariantRepair(
            container: modelContainer,
            game: scan.card.game,
            providerID: scan.card.providerID,
            grade: evidence.grade,
            company: evidence.company,
            certificationNumber: evidence.certificationNumber,
            pokemonPrintRun: scan.pokemonPrintRun,
            treatmentIDs: MagicTreatmentKeyCodec.storedIDs(
                from: scan.card.unambiguousMagicTreatments
            ),
            toVariantID: scan.resolved.variant?.id
        )
    }

    func requiresGradedVariantIdentityRewrite(
        forCollectionKey collectionKey: String,
        toVariantID: String?
    ) -> Bool {
        PriceIdentityWritePreflight.requiresGradedVariantIdentityRewrite(
            container: modelContainer,
            collectionKey: collectionKey,
            toVariantID: toVariantID
        )
    }

    func requiresGradedBindingPromotion(for collectionKey: String) -> Bool {
        let context = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<CollectedCard>(
            predicate: #Predicate { $0.collectionKey == collectionKey }
        )
        descriptor.fetchLimit = 1
        guard let rows = try? context.fetch(descriptor),
              let row = rows.first else { return false }
        return row.itemKind == .gradedCard && row.justTCGVariantID == nil
    }


    func refineGradedCertification(
        for scan: RecentScan,
        to evidence: GradedSlabEvidence
    ) throws -> CollectionMutation? {
        guard let certificationNumber = evidence.certificationNumber else { return nil }
        return try performOwnershipWrite { context in
            try CollectionStore(context: context).recordGradedCertificationRefinement(
                underlying: scan.card,
                previous: scan.mutation,
                company: evidence.company,
                grade: evidence.grade,
                certificationNumber: certificationNumber
            )
        }
    }

    /// Replaces one raw scanner acquisition with its graded identity in one
    /// model-context save. Both inverses and the graded acquisition are staged
    /// together so a failure cannot leave the card missing or double counted.
    func convertRawScanToGraded(
        _ scan: RecentScan,
        evidence: GradedSlabEvidence
    ) throws -> CollectionMutation {
        guard scan.subject.slab == nil else {
            throw CollectionStoreError.ledgerConflict("scan is already graded")
        }
        return try performOwnershipWrite { context in
          do {
            let store = CollectionStore(context: context)
            try store.undo(scan.mutation, savesChanges: false)
            let mutation = try store.addScannedGraded(
                underlying: scan.card,
                company: evidence.company,
                grade: evidence.grade,
                certificationNumber: evidence.certificationNumber,
                setReleaseOrder: scan.card.setReleaseOrder,
                pokemonPrintRun: scan.pokemonPrintRun,
                identityResolution: .catalogSelected,
                resolved: scan.resolved,
                savesChanges: false
            )
            try saveModelContext(context)
            store.invalidateIdentityAliasCache()
            return mutation
        } catch {
            context.rollback()
            throw error
          }
        }
    }

    /// Resolves and binds a committed unbound slab after the acquisition has
    /// already been saved. The current collection key is supplied by the view
    /// model after any certificate refinement has completed.
    func bindScannedGraded(
        collectionKey: String,
        variant: GradedVariant,
        expectedIdentity: GradedBindingIdentity? = nil
    ) throws -> GradedVariantBindingReceipt? {
        return try performOwnershipWrite { context in
          do {
            let collectionStore = CollectionStore(context: context)
            guard let row = try collectionStore.card(forAnyKey: collectionKey),
                  row.itemKind == .gradedCard else { return nil }
            // This comparison belongs inside the serialized write: correction
            // may complete after the lookup and even after its UI preflight.
            if let expectedIdentity,
               row.variantID != expectedIdentity.finishID || row.pokemonPrintRun != expectedIdentity.printRun {
                context.rollback()
                return nil
            }
            let priceStore = PriceStore(context: context)
            let receipt = try GradedVariantBinding.apply(
                variant,
                to: row,
                store: priceStore,
                context: context,
                variantID: row.variantID,
                treatmentIDs: row.priceTreatmentIDs,
                at: .now
            )
            guard receipt.wasAccepted else {
                context.rollback()
                return nil
            }
            try saveModelContext(context)
            collectionStore.invalidateIdentityAliasCache()
            return receipt
          } catch {
            context.rollback()
            throw error
          }
        }
    }

    /// Persists the graded catalogue coverage returned for a committed slab
    /// when its exact market variant is absent.
    @discardableResult
    func recordGradedMarketCoverage(
        collectionKey: String,
        coverage: GradedMarketCoverage,
        expectedIdentity: GradedBindingIdentity? = nil,
        at date: Date = .now
    ) throws -> Bool {
        return try performOwnershipWrite { context in
          do {
            let collectionStore = CollectionStore(context: context)
            guard let row = try collectionStore.card(forAnyKey: collectionKey),
                  row.itemKind == .gradedCard else { return false }
            if let expectedIdentity,
               row.variantID != expectedIdentity.finishID || row.pokemonPrintRun != expectedIdentity.printRun {
                context.rollback()
                return false
            }
            let accepted = PriceStore(context: context).recordGradedMarketCoverage(
                coverage,
                game: row.cardGame,
                printingID: row.priceStorageID,
                variantID: row.variantID,
                at: date,
                treatmentIDs: row.priceTreatmentIDs
            )
            guard accepted else {
                context.rollback()
                return false
            }
            try saveModelContext(context)
            return true
          } catch {
            context.rollback()
            throw error
          }
        }
    }

    private func saveModelContext(_ context: ModelContext, acquisitionIdentifier: ScanIdentifier? = nil,
                                  shouldContinue: StorageGenerationContinuation? = nil) throws {
        try CollectionStore(context: context).validatePendingGameWrites()
        try validateAcquisitionContext(acquisitionIdentifier, in: context)
        guard shouldContinue?() ?? true else { throw CancellationError() }
        #if DEBUG
        if let saveOverrideForTesting {
            self.saveOverrideForTesting = nil
            try saveOverrideForTesting()
            return
        }
        #endif
        try context.save()
    }

    private func validateAcquisitionContext(_ identifier: ScanIdentifier?, in context: ModelContext) throws {
        // The catalog may activate after scanner preflight but before this
        // background transaction. Exact UUID validity alone cannot preserve an
        // automatic decision made under an older physical-printing universe.
        if let identifier, [CardGame.lorcana, .yuGiOh].contains(identifier.game) {
            guard let adapter = CollectionStoreSessionRegistry.shared
                .mutationAuthority(for: identifier.game, container: context.container).adapter else {
                throw CatalogLookupError.staleCatalog
            }
            _ = try adapter.prepareLookupIdentifier(identifier)
        }
    }

    /// Saves copies the collector confirmed but the catalog cannot verify.
    /// A known base printing still has to pass the same catalog authority as a
    /// scan, with no finish: the finish is exactly what is being reported.
    func addUnverified(
        report: UnverifiedReport,
        baseCard: IdentifiedCard?,
        pokemonPrintRun: PokemonPrintRun? = nil,
        quantity: Int = 1,
        source: CollectionActivitySource = .scan,
        shouldContinue: @escaping StorageGenerationContinuation = { true }
    ) throws -> CollectionMutation {
        try performOwnershipWrite { context in
            guard shouldContinue() else { throw CancellationError() }
            var report = report
            // The positive-evidence rule depends on these, so they come from
            // the catalog this write validated against, never from the caller.
            report.catalogRevisionAtCreation = CollectionStoreSessionRegistry.shared
                .pokemonCatalogCoordinator(for: context.container)?.activeRevisionSnapshot
            report.knownVariantIDsAtCreation = []
            if report.kind == .knownCard, let baseCard {
                try validatePokemonAcquisition(baseCard, finish: nil, printRun: pokemonPrintRun, in: context)
                report.knownVariantIDsAtCreation = UnverifiedReportEvaluator.knownVariantIDs(for: baseCard).sorted()
            }
            return try CollectionStore(context: context).addUnverified(
                report: report,
                baseCard: baseCard,
                pokemonPrintRun: pokemonPrintRun,
                quantity: quantity,
                source: source
            )
        }
    }

    /// "Report a different variant" from a scan receipt or collection history.
    func moveAcquisitionToReport(activityID: UUID, report: UnverifiedReport, baseCard: IdentifiedCard,
                                 shouldContinue: @escaping StorageGenerationContinuation = { true }) throws -> CollectionMutation {
        try performOwnershipWrite { context in
            guard shouldContinue() else { throw CancellationError() }
            var report = report
            report.catalogRevisionAtCreation = CollectionStoreSessionRegistry.shared
                .pokemonCatalogCoordinator(for: context.container)?.activeRevisionSnapshot
            try validatePokemonAuthority(baseCard, in: context)
            report.knownVariantIDsAtCreation = UnverifiedReportEvaluator.knownVariantIDs(for: baseCard).sorted()
            return try CollectionStore(context: context).moveAcquisitionToReport(
                activityID: activityID, report: report, baseCard: baseCard)
        }
    }

    /// Every report row still waiting for the catalog, with its exact JSON so
    /// a later write can prove nothing changed in between.
    func pendingReports() throws -> [(reportID: String, reportJSON: String)] {
        try performOwnershipWrite { context in
            let marker = UnverifiedReportKey.unverifiedMarker
            let rows = try context.fetch(FetchDescriptor<CollectedCard>(
                predicate: #Predicate { $0.collectionKey.contains(marker) }))
            return rows.compactMap { row in
                row.unverifiedReportJSON.map { (UnverifiedReportKey.reportToken(in: row.collectionKey) ?? "", $0) }
            }
        }
    }

    /// Links a report under catalog authority. The active revision, the
    /// report's bytes and, for an automatic link, the evaluator's decision are
    /// all re-checked inside the serialized write.
    func linkUnverified(
        reportID: UUID,
        expectedReportJSON: String,
        catalogRevision: Int,
        to card: IdentifiedCard,
        variant: PhysicalVariant?,
        resolution: VariantResolution,
        setReleaseOrder: Int,
        linkedAt: Date = .now
    ) throws -> CollectionMutation {
        try performOwnershipWrite { context in
            let coordinator = CollectionStoreSessionRegistry.shared.pokemonCatalogCoordinator(for: context.container)
            guard coordinator?.activeRevisionSnapshot ?? catalogRevision == catalogRevision else {
                throw CollectionStoreError.staleReport
            }
            let store = CollectionStore(context: context)
            let rows = try store.reportRows(reportID: reportID)
            guard rows.count == 1, let row = rows.first else {
                throw CollectionStoreError.reportLinkUnavailable("the report has no single row")
            }
            if row.isUnverified {
                guard let report = row.unverifiedReport, row.unverifiedReportJSON == expectedReportJSON else {
                    throw CollectionStoreError.staleReport
                }
                if resolution == .linkedFromReport {
                    guard UnverifiedReportEvaluator.evaluate(report, catalogRevision: catalogRevision, baseCard: card)
                            == .autoLink(variant ?? .normal), variant != nil else {
                        throw CollectionStoreError.staleReport
                    }
                }
                try validatePokemonAcquisition(card, finish: variant,
                    printRun: row.pokemonPrintRunRaw.flatMap(PokemonPrintRun.init(rawValue:)), in: context)
            }
            return try store.linkUnverified(reportID: reportID, expectedReportJSON: expectedReportJSON, to: card,
                variant: variant, resolution: resolution, setReleaseOrder: setReleaseOrder, linkedAt: linkedAt)
        }
    }

    /// The collector's own confirmation of which verified card a report is.
    /// The collector, not new catalog evidence, is the authority, so this
    /// needs no newer revision; the target must still be a valid catalog
    /// printing and finish.
    func confirmReportLink(reportID: UUID, expectedReportJSON: String, to card: IdentifiedCard,
                           variant: PhysicalVariant?, setReleaseOrder: Int,
                           shouldContinue: @escaping StorageGenerationContinuation = { true }) throws -> CollectionMutation {
        try performOwnershipWrite { context in
            guard shouldContinue() else { throw CancellationError() }
            let store = CollectionStore(context: context)
            let rows = try store.reportRows(reportID: reportID)
            guard rows.count == 1, let row = rows.first, row.isUnverified else { throw CollectionStoreError.staleReport }
            try validatePokemonAcquisition(card, finish: variant,
                printRun: row.pokemonPrintRunRaw.flatMap(PokemonPrintRun.init(rawValue:)), in: context)
            return try store.linkUnverified(reportID: reportID, expectedReportJSON: expectedReportJSON, to: card,
                variant: variant, resolution: .userConfirmed, setReleaseOrder: setReleaseOrder)
        }
    }

    func keepReportUnverified(reportID: UUID, expectedReportJSON: String,
                              shouldContinue: @escaping StorageGenerationContinuation = { true }) throws {
        try performOwnershipWrite { context in
            guard shouldContinue() else { throw CancellationError() }
            try CollectionStore(context: context).keepReportUnverified(reportID: reportID,
                                                                         expectedReportJSON: expectedReportJSON)
        }
    }

    func unlinkReport(reportID: UUID) throws -> CollectionMutation {
        try performOwnershipWrite { context in
            try CollectionStore(context: context).unlinkReport(reportID: reportID)
        }
    }

    func recordReportEvaluation(reportID: UUID, expectedReportJSON: String, catalogRevision: Int,
                                state: UnverifiedReport.ReviewState) throws {
        try performOwnershipWrite { context in
            try CollectionStore(context: context).recordReportEvaluation(reportID: reportID,
                expectedReportJSON: expectedReportJSON, catalogRevision: catalogRevision, state: state)
        }
    }

    private func validateScanAcquisition(_ candidate: CollectionCommitCandidate, in context: ModelContext) throws {
        try validatePokemonAcquisition(candidate.card, finish: candidate.resolved.variant,
            printRun: candidate.pokemonPrintRun,
            automaticIdentifier: candidate.identityResolution == .printedIdentifier ? candidate.acquisitionIdentifier : nil,
            in: context)
        if candidate.identifier.game == .onePiece {
            guard let adapter = CollectionStoreSessionRegistry.shared
                .mutationAuthority(for: .onePiece, container: context.container).adapter as? OnePieceCatalogAdapter else {
                throw CatalogLookupError.staleCatalog
            }
            try adapter.validateAcquisition(candidate)
            return
        }
        guard candidate.identifier.game == .yuGiOh else { return }
        guard let adapter = CollectionStoreSessionRegistry.shared
            .mutationAuthority(for: .yuGiOh, container: context.container).adapter as? YuGiOhCatalogAdapter else {
            throw CatalogLookupError.staleCatalog
        }
        try adapter.validateAcquisition(candidate)
    }

    private func validatePokemonAcquisition(_ card: IdentifiedCard, finish: PhysicalVariant?,
                                             printRun: PokemonPrintRun?, automaticIdentifier: ScanIdentifier? = nil,
                                             in context: ModelContext) throws {
        try validatePokemonAuthority(card, automaticIdentifier: automaticIdentifier, in: context)
        guard PokemonVariantPolicy.allowsAcquisition(of: card, finish: finish, printRun: printRun) else {
            throw CollectionStoreError.unverifiedPokemonPrinting
        }
    }

    private func validatePokemonAuthority(_ card: IdentifiedCard, automaticIdentifier: ScanIdentifier? = nil,
                                          in context: ModelContext) throws {
        guard case let .pokemon(payload, _) = card.legacyIdentity,
              let coordinator = CollectionStoreSessionRegistry.shared.pokemonCatalogCoordinator(for: context.container) else { return }
        guard coordinator.acceptsAcquisition(payload, automaticIdentifier: automaticIdentifier) else {
            throw CatalogLookupError.staleCatalog
        }
    }

    func undo(_ mutation: CollectionMutation) throws {
        let signpostID = PerformanceSignpost.makeID()
        let signpostState = PerformanceSignpost.beginInterval(
            "scannerPersistence",
            id: signpostID,
            "operation=undo"
        )
        defer {
            PerformanceSignpost.endInterval("scannerPersistence", signpostState, "operation=undo")
        }
        try performOwnershipWrite { context in
            try CollectionStore(context: context).undo(mutation)
        }
    }

    func correct(
        card: IdentifiedCard,
        from current: PhysicalVariant?,
        to corrected: ResolvedVariant,
        pokemonPrintRun: PokemonPrintRun?,
        previousCollectionKey: String,
        previousLedgerOperationIDs: [UUID],
        activityID: UUID?,
        quantity: Int,
        price: PriceLookup,
        isGraded: Bool = false
    ) throws -> ScannerCorrectionReceipt? {
        let signpostID = PerformanceSignpost.makeID()
        let signpostState = PerformanceSignpost.beginInterval(
            "scannerPersistence",
            id: signpostID,
            "operation=correct"
        )
        defer {
            PerformanceSignpost.endInterval("scannerPersistence", signpostState, "operation=correct")
        }

        return try performOwnershipWrite { context in
            if !isGraded {
                stagePrice(
                    price,
                    for: card,
                    variant: corrected.variant,
                    pokemonPrintRun: pokemonPrintRun,
                    in: context
                )
            }

            let mutation = try CollectionStore(context: context).recordVariantCorrection(
                for: card,
                from: current,
                to: corrected,
                pokemonPrintRun: pokemonPrintRun,
                previousCollectionKey: previousCollectionKey,
                previousLedgerOperationIDs: previousLedgerOperationIDs,
                activityID: activityID,
                quantity: quantity
            )
            guard let mutation else {
                // Price staging happens before correction so a successful correction
                // saves both facts atomically. A missing/stale source must not leave
                // an unsaved price mutation in this call's context for a later scan.
                context.rollback()
                return nil
            }
            let retainedGradedQuote: PriceLookup?
            if isGraded {
                retainedGradedQuote = try? compatibleGradedQuote(
                    collectionKey: mutation.collectionKey, finish: corrected.variant, in: context)
            } else {
                retainedGradedQuote = nil
            }
            return ScannerCorrectionReceipt(mutation: mutation, retainedGradedQuote: retainedGradedQuote)
        }
    }

    private func compatibleGradedQuote(
        collectionKey: String,
        finish: PhysicalVariant?,
        in context: ModelContext
    ) throws -> PriceLookup? {
        // Fetch directly: alias resolution can stage repairs, while this read
        // must leave the already-saved correction transaction clean.
        let rows = try context.fetch(FetchDescriptor<CollectedCard>(
            predicate: #Predicate { $0.collectionKey == collectionKey }))
        guard rows.count == 1, let row = rows.first,
              row.itemKind == .gradedCard, row.variantID == finish?.id,
              let finish, let marketID = row.justTCGVariantID,
              let record = PriceStore(context: context).record(forKey: row.priceKey),
              record.source == .justTCG, record.marketVariantID == marketID,
              GradedCardIdentity.matchesFinish(finish, printing: record.gradedPrinting,
                  printRun: row.pokemonPrintRun, isJapanese: ProductCatalogIdentity.game(for: row.cardGame,
                    catalogID: row.catalogProviderID ?? row.underlyingPrintingID) == .pokemonJapan,
                  catalogID: row.catalogProviderID ?? row.underlyingPrintingID, verifiedProductID: row.tcgplayerProductID),
              let amount = record.effectiveUnitMarketPriceUSD,
              let fetchedAt = record.fetchedAt else { return nil }
        return .price(NormalizedPrice(unitMarketPriceUSD: amount, currencyCode: record.currencyCode,
            source: .justTCG, sourceVariantID: record.sourceVariantID ?? marketID,
            sourceUpdatedAt: record.sourceUpdatedAt, fetchedAt: fetchedAt))
    }

    private func stagePrice(
        _ lookup: PriceLookup,
        for card: CollectedCard,
        in context: ModelContext
    ) {
        guard lookup.hasObservation else { return }
        PriceStore(context: context).storeOwnedPrice(lookup, collectionKey: card.collectionKey)
    }

    private func stagePrice(
        _ lookup: PriceLookup,
        for card: IdentifiedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?,
        in context: ModelContext
    ) {
        guard lookup.hasObservation else { return }
        let printingID = pokemonPrintRun.map { "\(card.providerID)@\($0.rawValue)" }
            ?? card.providerID
        PriceStore(context: context).store(
            lookup,
            game: card.game,
            printingID: printingID,
            variantID: variant?.id,
            treatmentIDs: MagicTreatmentKeyCodec.storedIDs(
                from: card.magicTreatments(for: variant)
            )
        )
    }
}

/// Read-only checks used to avoid pausing a refresh for ordinary ownership
/// writes. A pause is needed only when an existing unbound market identity is
/// about to move to a vendor-native price key.
enum PriceIdentityWritePreflight {
    static func requiresGradedPromotion(
        container: ModelContainer,
        game: CardGame,
        providerID: String,
        grade: CardGrade,
        company: GradingCompany,
        certificationNumber: String?,
        pokemonPrintRun: PokemonPrintRun? = nil,
        treatmentIDs: [String]
    ) -> Bool {
        guard let certificationNumber, !certificationNumber.isEmpty else { return false }
        let context = ModelContext(container)
        let certification = certificationNumber
        guard let rows = try? context.fetch(
            FetchDescriptor<CollectedCard>(
                predicate: #Predicate { $0.certificationNumber == certification }
            )
        ) else { return true }
        let expectedTreatments = Set(MagicTreatmentKeyCodec.storedIDs(from: treatmentIDs))
        return rows.contains { row in
            row.itemKind == .gradedCard
                && row.cardGame == game
                && (row.catalogProviderID == providerID || row.providerID == providerID)
                && row.gradingCompany == company
                && row.gradeRaw == grade.value
                && row.gradeLabel == grade.label
                && row.gradingQualifier == grade.qualifier
                && row.pokemonPrintRun == pokemonPrintRun
                && Set(MagicTreatmentKeyCodec.storedIDs(from: row.magicTreatmentIDsRaw))
                    == expectedTreatments
                && row.justTCGVariantID == nil
        }
    }

    static func requiresScannedGradedVariantRepair(
        container: ModelContainer,
        game: CardGame,
        providerID: String,
        grade: CardGrade,
        company: GradingCompany,
        certificationNumber: String?,
        pokemonPrintRun: PokemonPrintRun? = nil,
        treatmentIDs: [String],
        toVariantID: String?
    ) -> Bool {
        let context = ModelContext(container)
        let expectedTreatments = Set(MagicTreatmentKeyCodec.canonicalIDs(from: treatmentIDs))
        let matchesIdentity: (CollectedCard) -> Bool = { row in
            row.itemKind == .gradedCard
                && row.cardGame == game
                && (row.catalogProviderID == providerID || row.providerID == providerID)
                && row.gradingCompany == company
                && row.gradeRaw == grade.value
                && row.gradeLabel == grade.label
                && row.gradingQualifier == grade.qualifier
                && (certificationNumber != nil || row.pokemonPrintRun == pokemonPrintRun)
                && Set(MagicTreatmentKeyCodec.canonicalIDs(from: row.magicTreatmentIDsRaw))
                    == expectedTreatments
        }
        if let certificationNumber, !certificationNumber.isEmpty {
            let certification = certificationNumber
            guard let rows = try? context.fetch(
                FetchDescriptor<CollectedCard>(
                    predicate: #Predicate { $0.certificationNumber == certification }
                )
            ) else { return true }
            return rows.contains {
                matchesIdentity($0) && ($0.variantID != toVariantID
                    || ($0.pokemonPrintRunRaw == nil && pokemonPrintRun != nil))
            }
        }

        let gradedKind = CollectionItemKind.gradedCard.rawValue
        let companyRaw = company.rawValue
        let gradeValue = grade.value
        guard let rows = try? context.fetch(
            FetchDescriptor<CollectedCard>(
                predicate: #Predicate {
                    $0.itemKindRaw == gradedKind
                        && $0.certificationNumber == nil
                        && $0.gradingCompanyRaw == companyRaw
                        && $0.gradeRaw == gradeValue
                }
            )
        ) else { return true }
        // A certless merge refines only an unknown finish. A known different
        // finish becomes its own holding and rewrites no price identity.
        return rows.contains { matchesIdentity($0) && $0.variantID == nil && toVariantID != nil }
    }

    static func requiresGradedVariantIdentityRewrite(
        container: ModelContainer,
        collectionKey: String,
        toVariantID: String?
    ) -> Bool {
        let context = ModelContext(container)
        let directKeys = Array(
            Set([collectionKey] + MagicTreatmentKeyCodec.legacyCollectionKeys(for: collectionKey))
        )
        let canonicalPrefix = collectionKey + "#treatment="
        guard let rows = try? context.fetch(
            FetchDescriptor<CollectedCard>(
                predicate: #Predicate {
                    directKeys.contains($0.collectionKey)
                        || $0.collectionKey.starts(with: canonicalPrefix)
                }
            )
        ) else { return true }
        return rows.contains {
            $0.itemKind == .gradedCard && $0.variantID != toVariantID
        }
    }
}

enum CollectionStoreError: Error, Equatable {
    case collectionBusy
    case priceIdentityExclusivityRequired
    case staleQuantity
    case missingDestinationRow(String)
    case missingActivity(UUID)
    case invalidActivity(UUID)
    case activityAlreadyResolved(UUID)
    case missingRemovalSnapshot(UUID)
    case missingLedgerOperation(UUID)
    case invalidLedgerOperation(UUID)
    case ledgerConflict(String)
    case insufficientQuantity(String)
    case quantityOutOfRange(String)
    case restoreConflict(String)
    case staleQuantityDefect(String)
    case unverifiedPokemonPrinting
    /// The report stays unverified: this build cannot move its history.
    case reportLinkUnavailable(String)
    /// The report or catalog changed after it was evaluated.
    case staleReport
    /// Only the report flow may change a report row's identity or finish.
    case reportRowProtected
    /// An imported report would duplicate or contradict the collection.
    case reportImportConflict(String)
    /// A replacement would leave the copy on the card it already is.
    case identityUnchanged
    /// Graded and sealed items, and a change of game, cannot be swapped.
    case identityReplacementUnavailable
}

extension CollectionStoreError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .collectionBusy:
            return "Your collection is being updated. Try again in a moment."
        case .priceIdentityExclusivityRequired:
            return "The price identity changed while this write was starting. Try again."
        case .staleQuantity:
            return "This quantity changed while you were editing it. Review the current quantity and try again."
        case let .missingDestinationRow(key):
            return "The collection position \(key) is no longer available."
        case let .missingActivity(id):
            return "That history entry \(id.uuidString) is no longer available."
        case let .invalidActivity(id):
            return "That history entry \(id.uuidString) cannot be changed."
        case .activityAlreadyResolved:
            return "That history entry has already been acted on."
        case let .missingRemovalSnapshot(id):
            return "The removal snapshot for history entry \(id.uuidString) is missing."
        case let .missingLedgerOperation(id):
            return "The ledger operation \(id.uuidString) is missing."
        case let .invalidLedgerOperation(id):
            return "The ledger operation \(id.uuidString) is incomplete."
        case let .ledgerConflict(detail):
            return "The ledger could not be changed: \(detail)"
        case let .insufficientQuantity(key):
            return "The current quantity for \(key) is too small for this action."
        case let .quantityOutOfRange(detail):
            return "The quantity is outside the supported range: \(detail)."
        case let .restoreConflict(detail):
            return "This removal cannot be restored: \(detail)."
        case let .staleQuantityDefect(key):
            return "The quantity mismatch for \(key) is no longer current."
        case .unverifiedPokemonPrinting:
            return "Scan Stash couldn't verify this printing."
        case let .reportLinkUnavailable(detail):
            return "This unverified card can't be linked yet: \(detail)."
        case .staleReport:
            return "This unverified card changed. Review it again."
        case .reportRowProtected:
            return "Cards from an unverified report change only through that report."
        case let .reportImportConflict(detail):
            return "This unverified card report wasn't imported: \(detail)."
        case .identityUnchanged:
            return "That's already the card in your collection."
        case .identityReplacementUnavailable:
            return "This card can't be changed here. Remove it and scan the right card."
        }
    }
}

/// Cache isolation follows the owner of the ModelContext: ProductIdentityIndex
/// is @MainActor because its context is main-actor-owned, PriceRefreshDataIndex
/// stays context-owned, and a cache shared beyond one store value must
/// synchronize itself. This session cache is the last case — its registry
/// shares it by container, so CollectionStore values created for one container
/// see the same aliases even though each value is only a wrapper around the
/// context.
private final class CollectionStoreSession: @unchecked Sendable {
    enum LegacyIdentityLookup: Equatable {
        case resolved(String)
        case noMatch
    }

    private static let capacity = 1_024
    private let lock = NSLock()
    private var lookups: [String: LegacyIdentityLookup] = [:]
    private var usage: [String] = []

    func lookup(for legacyKey: String) -> LegacyIdentityLookup? {
        lock.lock()
        defer { lock.unlock() }
        guard let result = lookups[legacyKey] else { return nil }
        touch(legacyKey)
        return result
    }

    func store(_ result: LegacyIdentityLookup, for legacyKey: String) {
        lock.lock()
        defer { lock.unlock() }
        lookups[legacyKey] = result
        touch(legacyKey)
        while lookups.count > Self.capacity, let oldest = usage.first {
            usage.removeFirst()
            lookups[oldest] = nil
        }
    }

    func invalidate() {
        lock.lock()
        lookups.removeAll(keepingCapacity: true)
        usage.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    private func touch(_ legacyKey: String) {
        usage.removeAll { $0 == legacyKey }
        usage.append(legacyKey)
    }
}

/// Keeps the alias cache session-scoped without making callers thread a
/// reference through every view and service that creates a `CollectionStore`.
/// Weak container entries keep test containers and discarded app sessions from
/// being retained by the registry.
private final class CollectionStoreSessionRegistry: @unchecked Sendable {
    static let shared = CollectionStoreSessionRegistry()

    private final class Entry {
        weak var container: ModelContainer?
        let session: CollectionStoreSession
        var gameRegistry: CardGameRegistry?
        var catalogAdapters: GameCatalogAdapterRegistry?
        var pokemonCatalogCoordinator: PokemonCatalogCoordinator?
        var legacyCorrectionGames = Set<CardGame>()
        var catalogRevisions: [CardGame: Int] = [:]
        var priceAuthorities: [CardGame: GameCatalogPriceAuthority] = [:]
        var hasCatalogAuthority = false

        init(container: ModelContainer, session: CollectionStoreSession) {
            self.container = container
            self.session = session
        }
    }

    private let lock = NSLock()
    private var entries: [ObjectIdentifier: Entry] = [:]

    func configure(_ registry: CardGameRegistry, for container: ModelContainer) {
        _ = session(for: container)
        lock.lock()
        defer { lock.unlock() }
        entries[ObjectIdentifier(container)]?.gameRegistry = registry
    }

    func configureCatalogAdapters(
        _ adapters: GameCatalogAdapterRegistry,
        legacyCorrectionGames: Set<CardGame>,
        pokemonCatalogCoordinator: PokemonCatalogCoordinator?,
        staticPriceAuthorities: [GameCatalogPriceAuthority],
        for container: ModelContainer
    ) {
        _ = session(for: container)
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[ObjectIdentifier(container)] else { return }
        var active = adapters
        if let installed = entry.catalogAdapters {
            for (game, revision) in entry.catalogRevisions where revision >= 0 {
                if let adapter = installed.adapter(for: game) { active = active.replacing(adapter) }
            }
        }
        entry.catalogAdapters = active
        entry.pokemonCatalogCoordinator = pokemonCatalogCoordinator
        entry.legacyCorrectionGames = legacyCorrectionGames
        for authority in staticPriceAuthorities { entry.priceAuthorities[authority.game] = authority }
        entry.hasCatalogAuthority = true
    }

    @discardableResult
    func installCatalogAdapter(
        _ adapter: any GameCatalogAdapter,
        revision: Int,
        priceAuthority: GameCatalogPriceAuthority?,
        for container: ModelContainer
    ) -> Bool {
        _ = session(for: container)
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[ObjectIdentifier(container)], revision >= 0 else { return false }
        let installedRevision = entry.catalogRevisions[adapter.game, default: -1]
        if revision == installedRevision {
            guard entry.catalogAdapters?.adapter(for: adapter.game)?.generation == adapter.generation else { return false }
            if let priceAuthority { entry.priceAuthorities[adapter.game] = priceAuthority }
            return true
        }
        guard revision > installedRevision else { return false }
        let current = entry.catalogAdapters ?? (try! GameCatalogAdapterRegistry(adapters: []))
        entry.catalogAdapters = current.replacing(adapter)
        entry.catalogRevisions[adapter.game] = revision
        entry.priceAuthorities[adapter.game] = priceAuthority
        return true
    }

    func priceAuthority(for game: CardGame, container: ModelContainer) -> GameCatalogPriceAuthority? {
        lock.withLock { entries[ObjectIdentifier(container)]?.priceAuthorities[game] }
    }

    func canInstallCatalogAdapter(_ adapter: any GameCatalogAdapter, revision: Int,
                                 for container: ModelContainer) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard revision >= 0 else { return false }
        guard let entry = entries[ObjectIdentifier(container)] else { return true }
        let installedRevision = entry.catalogRevisions[adapter.game, default: -1]
        return revision > installedRevision || (revision == installedRevision
            && entry.catalogAdapters?.adapter(for: adapter.game)?.generation == adapter.generation)
    }

    func variantCorrectionAuthority(
        for game: CardGame,
        container: ModelContainer
    ) -> (adapter: (any GameCatalogAdapter)?, allowsLegacyCorrection: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[ObjectIdentifier(container)] else {
            return (nil, CardGameRegistry.standard.supports(game, .collectionWrite))
        }
        if entry.hasCatalogAuthority {
            return (entry.catalogAdapters?.adapter(for: game), entry.legacyCorrectionGames.contains(game))
        }
        // Stores constructed by older call sites and tests retain the existing
        // Pokémon/Magic correction path until the app runtime configures authority.
        return (nil, CardGameRegistry.standard.supports(game, .collectionWrite))
    }

    func mutationAuthority(for game: CardGame, container: ModelContainer)
        -> (adapter: (any GameCatalogAdapter)?, requiresCatalog: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries[ObjectIdentifier(container)], entry.hasCatalogAuthority else { return (nil, false) }
        return (entry.catalogAdapters?.adapter(for: game), !entry.legacyCorrectionGames.contains(game))
    }

    func pokemonCatalogCoordinator(for container: ModelContainer) -> PokemonCatalogCoordinator? {
        lock.withLock { entries[ObjectIdentifier(container)]?.pokemonCatalogCoordinator }
    }

    func gameRegistry(for container: ModelContainer, fallback: CardGameRegistry = .standard) -> CardGameRegistry {
        lock.lock()
        defer { lock.unlock() }
        return entries[ObjectIdentifier(container)]?.gameRegistry ?? fallback
    }

    func session(for container: ModelContainer) -> CollectionStoreSession {
        lock.lock()
        defer { lock.unlock() }

        entries = entries.filter { $0.value.container != nil }
        let identifier = ObjectIdentifier(container)
        if let entry = entries[identifier], entry.container != nil {
            return entry.session
        }

        let session = CollectionStoreSession()
        entries[identifier] = Entry(container: container, session: session)
        return session
    }
}

/// Reads the detail screen's logical quantity without doing SwiftData fetches
/// on the main actor. Only the value crosses back to the view.
@ModelActor
actor CollectionDetailQuantityReader: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    func logicalQuantity(
        forAnyKey key: String,
        magicTreatmentIDsRaw: [String]
    ) throws -> Int? {
        try CollectionStore(context: modelContext).logicalQuantity(
            forAnyKey: key,
            magicTreatmentIDsRaw: magicTreatmentIDsRaw
        )
    }
}

/// Read only the positions and ledger lineage used by the visible activity
/// page. Both correction legs and reversals can live on another position, so
/// collection-key filtering alone cannot safely authorize history actions.
struct CollectionActivityReadScope {
    private let collectionKeys: [String]
    private let operationIDs: [UUID]

    init(activities: [CollectionActivity]) {
        collectionKeys = Array(Set(activities.map(\.collectionKey)))
        operationIDs = Array(Set(activities.flatMap(\.ledgerOperationIDs)))
    }

    func cards(in context: ModelContext) throws -> [CollectedCard] {
        guard !collectionKeys.isEmpty else { return [] }
        let keys = collectionKeys
        return try context.fetch(FetchDescriptor<CollectedCard>(
            predicate: #Predicate { keys.contains($0.collectionKey) }))
    }

    func events(in context: ModelContext) throws -> [InventoryEvent] {
        guard !collectionKeys.isEmpty || !operationIDs.isEmpty else { return [] }
        let keys = collectionKeys
        let operations = operationIDs
        let events = try context.fetch(FetchDescriptor<InventoryEvent>(predicate: #Predicate {
            keys.contains($0.collectionKey) || operations.contains($0.operationID)
        }))
        guard !events.isEmpty else { return [] }
        let eventIDs = events.map(\.eventID)
        let reversedIDs = eventIDs.map { Optional($0) }
        let reversals = try context.fetch(FetchDescriptor<InventoryEvent>(predicate: #Predicate {
            reversedIDs.contains($0.reversesEventID)
        }))
        let included = Set(eventIDs)
        return events + reversals.filter { !included.contains($0.eventID) }
    }
}

/// Detail actions use the same fresh-context ownership transaction as scanner
/// writes, on a dedicated executor. Only immutable inputs and receipts cross it.
@ModelActor
actor CollectionDetailWriter: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    private func perform<T>(
        shouldContinue: StorageGenerationContinuation,
        _ body: (ModelContext) throws -> T
    ) throws -> T {
        try CollectionWriteSerializer.perform(container: modelContainer, timeout: .wait) { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            return try body(context)
        }
    }

    func unlinkReport(reportID: UUID, shouldContinue: StorageGenerationContinuation) throws {
        _ = try perform(shouldContinue: shouldContinue) { try CollectionStore(context: $0).unlinkReport(reportID: reportID) }
    }

    /// Preparation and file ownership stay on this executor. Once the mapping
    /// commits, a canceled UI task must not delete its now-referenced file.
    func saveArtwork(data: Data, collectionKey: String,
                     shouldContinue: StorageGenerationContinuation) throws -> String? {
        try Task.checkCancellation()
        guard shouldContinue() else { throw CancellationError() }
        guard let filename = CollectionArtworkStore.save(data) else { return nil }
        do {
            try setArtwork(filename: filename, collectionKey: collectionKey, shouldContinue: shouldContinue)
            return filename
        } catch {
            CollectionArtworkStore.remove(filename: filename)
            throw error
        }
    }

    func removeArtwork(collectionKey: String, shouldContinue: StorageGenerationContinuation) throws {
        try setArtwork(filename: nil, collectionKey: collectionKey, shouldContinue: shouldContinue)
    }

    private func setArtwork(filename: String?, collectionKey: String,
                            shouldContinue: StorageGenerationContinuation) throws {
        try perform(shouldContinue: shouldContinue) { context in
            let key = collectionKey
            var descriptor = FetchDescriptor<CollectedCard>(predicate: #Predicate { $0.collectionKey == key })
            descriptor.fetchLimit = 1
            guard let liveCard = try context.fetch(descriptor).first else {
                throw CollectionStoreError.missingDestinationRow(collectionKey)
            }
            let store = CollectionStore(context: context)
            let oldFilename = CollectionArtworkStore.filename(for: collectionKey,
                legacyFilename: liveCard.userArtworkFilename, in: context)
            let permitsSyncedWrite = store.permitsSyncedMetadataWrite(for: liveCard)
            try CollectionArtworkStore.set(filename: filename, for: collectionKey, in: context,
                suppressLegacyFallback: filename == nil && !permitsSyncedWrite)
            if permitsSyncedWrite { liveCard.userArtworkFilename = nil }
            try store.validatePendingGameWrites()
            try context.save()
            CollectionArtworkStore.removeIfUnreferenced(oldFilename, in: context)
        }
    }

    @discardableResult
    func correctFinish(collectionKey: String, treatments: [String], activityID: UUID,
                       quantity: Int, variant: PhysicalVariant,
                       shouldContinue: StorageGenerationContinuation) throws -> CollectionMutation? {
        try perform(shouldContinue: shouldContinue) { context in
            let mutation = try CollectionStore(context: context).recordVariantCorrection(forCollectionKey: collectionKey,
                magicTreatmentIDsRaw: treatments, to: .init(variant: variant, resolution: .userConfirmed),
                activityID: activityID, quantity: quantity)
            // Read-through identity repair can dirty this fresh context even
            // when the finish is already current. A no-op has nothing to save.
            if mutation == nil { context.rollback() }
            return mutation
        }
    }

    func updateMarketplaceLink(_ url: String, collectionKey: String, game: CardGame,
                               providerID: String, treatments: [String],
                               shouldContinue: StorageGenerationContinuation) throws {
        try perform(shouldContinue: shouldContinue) { context in
            let key = collectionKey
            var descriptor = FetchDescriptor<CollectedCard>(predicate: #Predicate { $0.collectionKey == key })
            descriptor.fetchLimit = 1
            guard game == .magic, treatments.isEmpty,
                  MagicTreatmentKeyCodec.collectionTreatmentIDs(from: collectionKey).isEmpty,
                  let liveCard = try context.fetch(descriptor).first,
                  liveCard.tcgplayerURL == nil, liveCard.cardGame == game,
                  (liveCard.catalogProviderID ?? liveCard.providerID) == providerID,
                  liveCard.magicTreatmentIDsRaw == treatments else { return }
            liveCard.tcgplayerURL = url
            try CollectionStore(context: context).validatePendingGameWrites()
            try context.save()
        }
    }

    func setQuantity(
        _ quantity: Int, collectionKey: String, treatments: [String], expectedCurrent: Int,
        shouldContinue: StorageGenerationContinuation
    ) throws -> Int {
        try perform(shouldContinue: shouldContinue) { context in
            return try CollectionStore(context: context).setQuantity(quantity,
                forCollectionKey: collectionKey, magicTreatmentIDsRaw: treatments, expectedCurrent: expectedCurrent)
        }
    }

    func remove(
        collectionKey: String, treatments: [String], expectedCurrent: Int,
        quantity: Int? = nil, disposition: CollectionDisposition? = nil,
        shouldContinue: StorageGenerationContinuation
    ) throws -> RemovedCardSnapshot {
        try perform(shouldContinue: shouldContinue) { context in
            return try CollectionStore(context: context).remove(collectionKey: collectionKey,
                magicTreatmentIDsRaw: treatments, expectedCurrent: expectedCurrent,
                quantity: quantity, disposition: disposition)
        }
    }
}

/// History and removal-banner writes retain a fresh serialized transaction on
/// the established background executor. Models stay inside; receipts are values.
@ModelActor
actor CollectionActivityWriter: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    private func perform<T>(
        shouldContinue: StorageGenerationContinuation,
        _ body: (CollectionStore) throws -> T
    ) throws -> T {
        try CollectionWriteSerializer.perform(container: modelContainer, timeout: .wait) { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            return try body(CollectionStore(context: context))
        }
    }

    func backfill(shouldContinue: StorageGenerationContinuation) throws {
        try perform(shouldContinue: shouldContinue) { store in
            try store.backfillExistingCollectionIfNeeded { !Task.isCancelled && shouldContinue() }
        }
    }

    func remove(activityID: UUID, quantity: Int, shouldContinue: StorageGenerationContinuation) throws {
        try perform(shouldContinue: shouldContinue) { _ = try $0.remove(activityID: activityID, quantity: quantity) }
    }

    func restore(activityID: UUID, shouldContinue: StorageGenerationContinuation) throws {
        try perform(shouldContinue: shouldContinue) { try $0.restore(activityID: activityID) }
    }

    func restore(snapshot: RemovedCardSnapshot, shouldContinue: StorageGenerationContinuation) throws {
        try perform(shouldContinue: shouldContinue) { try $0.restore(snapshot) }
    }

    func correct(
        collectionKey: String, treatments: [String], activityID: UUID, quantity: Int,
        variant: PhysicalVariant, catalogCard: IdentifiedCard,
        shouldContinue: StorageGenerationContinuation
    ) throws -> (input: PriceFallbackCardInput, priceKey: String, collectionKey: String)? {
        try perform(shouldContinue: shouldContinue) { store in
            guard let mutation = try store.recordVariantCorrection(forCollectionKey: collectionKey,
                magicTreatmentIDsRaw: treatments, to: .init(variant: variant, resolution: .userConfirmed),
                activityID: activityID, quantity: quantity, catalogCard: catalogCard),
                let card = store.card(forKey: mutation.collectionKey) else { return nil }
            return (PriceFallbackCardInput(card: card, variant: card.variant, pokemonPrintRun: card.pokemonPrintRun),
                card.priceKey, mutation.collectionKey)
        }
    }
}

/// Every write to the collection goes through here.
///
/// Auto-add means mutations now happen without a confirmation step, so the
/// upsert, the undo, and the after-the-fact variant correction have to be one
/// mechanism rather than three lookalike blocks scattered through views.
///
/// Deliberately not `@MainActor`, and for the same reason `InventoryLedger`,
/// `PriceStore`, `PriceObservationLog` and `QuoteCache` are not: the real
/// invariant is *a store may only be used on whatever owns its `ModelContext`*,
/// which main-actor isolation cannot express and only approximates. Annotating
/// it forced CSV import — which owns an isolated context precisely so a large
/// write stays off the main actor — to keep its own transcription of identity
/// merging, and the two copies had already drifted apart. One implementation of
/// the ownership invariant is worth more than an annotation that describes the
/// wrong half of it.
struct CollectionStore {
    let context: ModelContext
    private let session: CollectionStoreSession
    private let initialGameRegistry: CardGameRegistry?
    #if DEBUG
    private var beforeSaveForTesting: ((ModelContext) throws -> Void)?

    /// Injects a failure after staging, inside the normal rollback boundary.
    init(context: ModelContext, beforeSaveForTesting: @escaping (ModelContext) throws -> Void) {
        self.init(context: context)
        self.beforeSaveForTesting = beforeSaveForTesting
    }
    #endif
    private var gameRegistry: CardGameRegistry {
        CollectionStoreSessionRegistry.shared.gameRegistry(for: context.container,
                                                         fallback: initialGameRegistry ?? .standard)
    }

    init(context: ModelContext, gameRegistry: CardGameRegistry? = nil) {
        self.context = context
        self.initialGameRegistry = gameRegistry
        self.session = CollectionStoreSessionRegistry.shared.session(for: context.container)
    }

    static func configureGames(_ registry: CardGameRegistry, for container: ModelContainer) {
        CollectionStoreSessionRegistry.shared.configure(registry, for: container)
    }

    static func configureCatalogAdapters(
        _ adapters: GameCatalogAdapterRegistry,
        legacyCorrectionGames: Set<CardGame>,
        pokemonCatalogCoordinator: PokemonCatalogCoordinator? = nil,
        staticPriceAuthorities: [GameCatalogPriceAuthority] = [],
        for container: ModelContainer
    ) {
        CollectionStoreSessionRegistry.shared.configureCatalogAdapters(
            adapters, legacyCorrectionGames: legacyCorrectionGames,
            pokemonCatalogCoordinator: pokemonCatalogCoordinator, staticPriceAuthorities: staticPriceAuthorities,
            for: container
        )
    }

    @discardableResult
    static func installCatalogAdapter(
        _ adapter: any GameCatalogAdapter,
        revision: Int,
        priceAuthority: GameCatalogPriceAuthority? = nil,
        for container: ModelContainer
    ) -> Bool {
        CollectionStoreSessionRegistry.shared.installCatalogAdapter(adapter, revision: revision,
            priceAuthority: priceAuthority, for: container)
    }

    static func acceptsCatalogPrice(_ price: NormalizedPrice, game: CardGame, key: String,
                                    in container: ModelContainer) -> Bool {
        guard let authority = CollectionStoreSessionRegistry.shared.priceAuthority(for: game, container: container),
              authority.managedSources.contains(price.source) else { return true }
        return authority.identityByPriceKey[key].map { $0 == price.catalogIdentity } ?? false
    }

    static func canInstallCatalogAdapter(_ adapter: any GameCatalogAdapter, revision: Int,
                                        for container: ModelContainer) -> Bool {
        CollectionStoreSessionRegistry.shared.canInstallCatalogAdapter(adapter, revision: revision, for: container)
    }

    static func activeCatalogAdapter(for game: CardGame, in container: ModelContainer) -> (any GameCatalogAdapter)? {
        CollectionStoreSessionRegistry.shared.mutationAuthority(for: game, container: container).adapter
    }

    private func requireWritableGame(_ game: CardGame) throws {
        guard gameRegistry.supports(game, .collectionWrite) else {
            throw CardGameSupportError.unsupportedGame(game)
        }
    }

    /// Discovery availability permits maintenance, never admission. New rows
    /// still pass the catalog's acquisition checks at the final save boundary.
    private func requireMaintainableGame(_ game: CardGame) throws {
        if game == .yuGiOh,
           CollectionStoreSessionRegistry.shared.mutationAuthority(for: game, container: context.container).adapter != nil { return }
        try requireWritableGame(game)
    }

    private func isPersistedCatalogMaintenance(_ row: CollectedCard) throws -> Bool {
        guard row.cardGame == .yuGiOh || row.cardGame == .lorcana else { return false }
        // A separate context reads the durable starting point, not a caller's
        // staged, existing-looking object. Identity changes are new admissions.
        let durable = ModelContext(context.container)
        let key = row.collectionKey
        let originals = try durable.fetch(FetchDescriptor<CollectedCard>(predicate: #Predicate { $0.collectionKey == key }))
        let original = originals.first { $0.persistentModelID == row.persistentModelID }
        guard original != nil || originals.isEmpty else { return false }
        var originalQuantity = 0
        var finalQuantity = row.quantity
        let deletedIDs = Set(context.deletedModelsArray.map(\.persistentModelID))
        let survivors = try context.fetch(FetchDescriptor<CollectedCard>(predicate: #Predicate { $0.collectionKey == key }))
            .filter { !deletedIDs.contains($0.persistentModelID) }
        // A restore into an empty durable position admits one exact row, not
        // multiple inserted lookalikes sharing the same disposal inverse.
        if original == nil {
            guard survivors.count == 1, survivors.first?.persistentModelID == row.persistentModelID else { return false }
        }
        if let original {
            guard original.providerID == row.providerID, original.catalogProviderID == row.catalogProviderID,
                  original.cardGame == row.cardGame, original.variantID == row.variantID,
                  original.itemKindRaw == row.itemKindRaw, original.priceKey == row.priceKey,
                  original.quantity > 0 else { return false }
            // Consolidation deletes physical contributors before changing the
            // representative. Ledger deltas describe their logical position.
            // Every surviving contributor must still have its durable identity;
            // an inserted lookalike cannot borrow that position's authority.
            let touched = survivors + context.deletedModelsArray.compactMap { $0 as? CollectedCard }.filter { $0.collectionKey == key }
            guard Set(touched.map(\.persistentModelID)) == Set(originals.map(\.persistentModelID)),
                  touched.allSatisfy({ candidate in
                originals.contains { persisted in
                    persisted.persistentModelID == candidate.persistentModelID
                        && persisted.providerID == candidate.providerID
                        && persisted.catalogProviderID == candidate.catalogProviderID
                        && persisted.cardGame == candidate.cardGame
                        && persisted.variantID == candidate.variantID
                        && persisted.itemKindRaw == candidate.itemKindRaw
                        && persisted.priceKey == candidate.priceKey
                        && persisted.quantity > 0
                }
            }), survivors.allSatisfy({ $0.quantity >= 0 }) else { return false }
            originalQuantity = try originals.reduce(0) { try CollectionQuantityLimits.checkedAdd($0, $1.quantity) }
            finalQuantity = try survivors.reduce(0) { try CollectionQuantityLimits.checkedAdd($0, $1.quantity) }
            if finalQuantity <= originalQuantity {
                let changes = context.insertedModelsArray.compactMap { $0 as? InventoryEvent }.filter { $0.collectionKey == key }
                var pendingQuantity = 0
                for change in changes {
                    guard (-CollectionQuantityLimits.maximum...CollectionQuantityLimits.maximum).contains(change.deltaQuantity) else { return false }
                    let sum = pendingQuantity.addingReportingOverflow(change.deltaQuantity)
                    guard !sum.overflow else { return false }
                    pendingQuantity = sum.partialValue
                }
                guard pendingQuantity == finalQuantity - originalQuantity else { return false }
                if changes.allSatisfy({ $0.deltaQuantity <= 0 }) { return true }
                guard finalQuantity == originalQuantity - 1 else { return false }
                return try isDurableAcquisitionUndo(for: row, durable: durable)
            }
        }
        // Restoring a retired edition requires a persisted removal snapshot and
        // the exact inverse of its durable disposal. Legacy/unproven snapshots
        // continue to require current admission.
        let activities = try durable.fetch(FetchDescriptor<CollectionActivity>(predicate: #Predicate { $0.collectionKey == key }))
        let durableEvents = try durable.fetch(FetchDescriptor<InventoryEvent>(predicate: #Predicate { $0.collectionKey == key }))
        let pending = context.insertedModelsArray.compactMap { $0 as? InventoryEvent }.filter { $0.collectionKey == key }
        let restoredQuantity = finalQuantity - originalQuantity
        guard restoredQuantity > 0, restoredQuantity <= CollectionQuantityLimits.maximum,
              pending.count == 1, let inverse = pending.first, inverse.deltaQuantity == restoredQuantity,
              let reversedID = inverse.reversesEventID,
              let disposal = durableEvents.first(where: { $0.eventID == reversedID && $0.kind == .dispose }),
              disposal.deltaQuantity == -restoredQuantity,
              inverse.priceStorageKey == disposal.priceStorageKey,
              inverse.kindRaw == disposal.kindRaw, inverse.sourceRaw == disposal.sourceRaw,
              inverse.legRaw == disposal.legRaw, inverse.operationID != disposal.operationID,
              inverse.idempotencyKey == InventoryEvent.idempotencyKey(operationID: inverse.operationID, leg: disposal.leg),
              !durableEvents.contains(where: { $0.reversesEventID == reversedID }),
              !Self.positionWasReacquired(events: durableEvents, since: disposal.recordedAt),
              Date.now.timeIntervalSince(disposal.recordedAt) <= CollectionActivity.restoreWindow else { return false }
        return activities.contains { activity in
            guard let data = activity.removalSnapshotData,
                  let snapshot = try? JSONDecoder().decode(RemovedCardSnapshot.self, from: data) else { return false }
            return snapshot.operationID == disposal.operationID && snapshot.game == row.cardGame
                && snapshot.providerID == row.providerID && snapshot.catalogProviderID == row.catalogProviderID
                && snapshot.variant?.id == row.variantID && snapshot.itemKindRaw == row.itemKindRaw
                && snapshot.pokemonPrintRunRaw == row.pokemonPrintRunRaw
                && snapshot.quantity == restoredQuantity && activity.remainingQuantity == activity.claimedQuantity
        }
    }

    /// A cyclic correction can contain a positive inverse at a retired key.
    /// Establish authority from the durable acquisition, never from net deltas
    /// or a caller's receipt. This deliberately admits only one complete scan
    /// Undo; ordinary disposal and restoration retain their separate proofs.
    private func isDurableAcquisitionUndo(for row: CollectedCard, durable: ModelContext) throws -> Bool {
        let pending = context.insertedModelsArray.compactMap { $0 as? InventoryEvent }
        guard !pending.isEmpty, pending.allSatisfy({ $0.reversesEventID != nil }),
              context.deletedModelsArray.allSatisfy({ !($0 is InventoryEvent) }) else { return false }
        // Duplicate consolidation assigns the canonical key even when it is
        // unchanged. SwiftData marks that setter dirty; require exact durable
        // contents rather than rejecting the legitimate no-op assignment.
        for event in context.changedModelsArray.compactMap({ $0 as? InventoryEvent }) {
            let id = event.eventID
            let matches = try durable.fetch(FetchDescriptor<InventoryEvent>(predicate: #Predicate { $0.eventID == id }))
            guard matches.count == 1, let saved = matches.first,
                  saved.persistentModelID == event.persistentModelID, saved.payload == event.payload,
                  saved.operationID == event.operationID, saved.idempotencyKey == event.idempotencyKey,
                  saved.legRaw == event.legRaw, saved.recordedAt == event.recordedAt,
                  saved.acquiredAt == event.acquiredAt, saved.pricePaidUSDTenThousandths == event.pricePaidUSDTenThousandths,
                  saved.priceSourceAtEvent == event.priceSourceAtEvent, saved.priceEffectiveAtEvent == event.priceEffectiveAtEvent,
                  saved.priceReceivedAtEvent == event.priceReceivedAtEvent, saved.localObservationID == event.localObservationID else { return false }
        }
        let undone = context.insertedModelsArray.compactMap { $0 as? CollectionActivity }.filter { $0.kind == .undone }
        guard undone.count == 1, let undo = undone.first,
              undo.collectionKey == row.collectionKey, undo.game == row.cardGame,
              undo.itemKindRaw == row.itemKindRaw, undo.variantID == row.variantID,
              undo.signedQuantity == -1, undo.quantity == 1, undo.resolvedQuantity == 0 else { return false }
        let key = row.collectionKey
        let acquisitions = try durable.fetch(FetchDescriptor<CollectionActivity>(predicate: #Predicate { $0.collectionKey == key }))
        let durableStore = CollectionStore(context: durable)
        for acquisition in acquisitions where acquisition.kind == .added && acquisition.remainingQuantity == 1
            && acquisition.claimedQuantity == 1 && acquisition.game == row.cardGame
            && acquisition.itemKindRaw == row.itemKindRaw && acquisition.variantID == row.variantID {
            let operations = acquisition.ledgerOperationIDs
            guard let lineage = try? durableStore.preflightLineage(operations, expectedCollectionKey: key, expectedQuantity: 1),
                  let first = lineage.first, first.1.count == 1,
                  first.1[0].kind.isInflow, first.1[0].deltaQuantity == 1 else { continue }
            let originals = lineage.flatMap { $0.1 }
            guard originals.count == pending.count,
                  Set(originals.map(\.eventID)).count == originals.count,
                  Set(pending.compactMap(\.reversesEventID)) == Set(originals.map(\.eventID)),
                  originals.allSatisfy({ $0.reversesEventID == nil && abs($0.deltaQuantity) == 1 }) else { continue }
            // Check the ordered physical move, in addition to the shared net
            // and complete-leg validation. No unrelated correction can borrow
            // this acquisition merely by balancing to zero.
            var position = first.1[0].collectionKey
            var valid = true
            for (_, events) in lineage.dropFirst() {
                guard events.count == 2,
                      let from = events.first(where: { $0.leg == .from }),
                      let to = events.first(where: { $0.leg == .to }),
                      from.kind == .correction, to.kind == .correction,
                      from.collectionKey == position, from.deltaQuantity == -1, to.deltaQuantity == 1 else {
                    valid = false; break
                }
                position = to.collectionKey
            }
            guard valid, position == key else { continue }
            var inverseOperations: [UUID] = []
            for (_, events) in lineage.reversed() {
                let inverses = pending.filter { inverse in events.contains { $0.eventID == inverse.reversesEventID } }
                guard inverses.count == events.count, let operation = inverses.first?.operationID,
                      !operations.contains(operation), !inverseOperations.contains(operation),
                      try durableStore.ledger.events(forOperationID: operation).isEmpty,
                      inverses.allSatisfy({ inverse in
                    inverse.operationID == operation && events.contains { original in
                        inverse.reversesEventID == original.eventID
                            && inverse.collectionKey == original.collectionKey
                            && inverse.priceStorageKey == original.priceStorageKey
                            && inverse.deltaQuantity == -original.deltaQuantity
                            && inverse.kindRaw == original.kindRaw && inverse.sourceRaw == original.sourceRaw
                            && inverse.legRaw == original.legRaw
                            && inverse.idempotencyKey == InventoryEvent.idempotencyKey(operationID: operation, leg: original.leg)
                    }
                }) else { valid = false; break }
                inverseOperations.append(operation)
            }
            guard valid, undo.ledgerOperationIDs == inverseOperations,
                  undo.sourceRaw == acquisition.sourceRaw else { continue }
            let staged = context.changedModelsArray.compactMap { $0 as? CollectionActivity }.filter {
                $0.persistentModelID == acquisition.persistentModelID
            }
            guard staged.count == 1, let resolved = staged.first,
                  resolved.id == acquisition.id, resolved.collectionKey == acquisition.collectionKey,
                  resolved.gameRaw == acquisition.gameRaw, resolved.itemKindRaw == acquisition.itemKindRaw,
                  resolved.variantID == acquisition.variantID, resolved.sourceRaw == acquisition.sourceRaw,
                  resolved.kindRaw == acquisition.kindRaw, resolved.signedQuantity == acquisition.signedQuantity,
                  resolved.quantity == acquisition.quantity, resolved.deltaQuantity == acquisition.deltaQuantity,
                  resolved.occurredAt == acquisition.occurredAt, resolved.correctedAt == acquisition.correctedAt,
                  resolved.ledgerOperationIDs == operations,
                  resolved.resolvedQuantity == acquisition.resolvedQuantity + 1 else { continue }
            return true
        }
        return false
    }

    private func requireSupportedVariantCorrection(for card: CollectedCard, to variant: PhysicalVariant?) throws {
        try requireSupportedVariant(game: card.cardGame, printingID: card.providerID, variant: variant)
    }

    /// The finish must belong to the printing it will be saved on: the row's
    /// own printing for a finish correction, the new printing for a swap.
    private func requireSupportedVariant(game: CardGame, printingID: String, variant: PhysicalVariant?) throws {
        // Pokémon edition belongs to the print run, never to a new finish
        // correction. Keep legacy values readable without creating more of them.
        guard game != .pokemon || variant?.id != PhysicalVariant.firstEdition.id else {
            throw CatalogLookupError.invalidPrintingChoice
        }
        let authority = CollectionStoreSessionRegistry.shared.variantCorrectionAuthority(
            for: game, container: context.container
        )
        if authority.allowsLegacyCorrection { return }
        guard let adapter = authority.adapter else { throw CatalogLookupError.invalidPrintingChoice }
        try adapter.validateVariantCorrection(printingID: printingID, variantID: variant?.id)
    }

    /// Whether a replacement would leave the copy where it already is: same
    /// printing (directly or through its catalog identity), finish, and print run.
    private func isSameIdentity(_ row: CollectedCard, as card: IdentifiedCard,
                                variant: PhysicalVariant?, printRun: PokemonPrintRun?) -> Bool {
        return [row.providerID, row.catalogProviderID].contains(card.providerID)
            && row.variantID == variant?.id
            && row.pokemonPrintRunRaw == printRun?.rawValue
    }

    func permitsSyncedMetadataWrite(for card: CollectedCard) -> Bool {
        gameRegistry.supports(card.cardGame, .collectionWrite)
    }

    func correctedCatalogRarity(for card: CollectedCard) -> String? {
        guard card.itemKind == .rawCard, permitsSyncedMetadataWrite(for: card),
              let stored = card.rarity else { return nil }
        let authority = CollectionStoreSessionRegistry.shared.mutationAuthority(for: card.cardGame, container: context.container)
        return authority.adapter?.correctedRarity(printingID: card.catalogProviderID ?? card.providerID,
            cardNumber: card.cardNumber, storedRarity: stored)
    }

    /// Namespaced keys retain unknown games. Only the historic unnamespaced
    /// Pokémon key format may infer a game without a corresponding live row.
    private func historyGame(for key: String, gamesByKey: [String: Set<CardGame>]? = nil,
                             recordedGame: CardGame? = nil) throws -> CardGame {
        let games: Set<CardGame>
        if let gamesByKey { games = gamesByKey[key] ?? [] }
        else {
            games = Set(try context.fetch(FetchDescriptor<CollectedCard>(predicate: #Predicate { $0.collectionKey == key })).map(\.cardGame))
        }
        if let game = games.first {
            for candidate in games { try requireMaintainableGame(candidate) }
            return game
        }
        if let recordedGame { return recordedGame }
        let parts = key.split(separator: ":", omittingEmptySubsequences: false)
        if parts.first == "graded" || parts.first == "sealed" {
            return CardGame(rawValue: parts.count > 1 ? String(parts[1]) : "")
        }
        if parts.count > 1 { return CardGame(rawValue: String(parts[0])) }
        return key.isEmpty ? CardGame(rawValue: "") : .pokemon
    }

    private func requireWritableActivity(_ activity: CollectionActivity, gamesByKey: [String: Set<CardGame>]? = nil) throws {
        if !activity.gameRaw.isEmpty { try requireMaintainableGame(activity.game) }
        if let anchor = activity.backfillAnchorCard { try requireMaintainableGame(anchor.cardGame) }
        try requireMaintainableGame(historyGame(for: activity.collectionKey, gamesByKey: gamesByKey,
                                           recordedGame: activity.gameRaw.isEmpty ? nil : activity.game))
    }

    /// Also runs for staged transactions. A caller saving later must never
    /// receive staged changes to an unsupported synced ownership identity.
    func validatePendingGameWrites() throws {
        let models = context.insertedModelsArray + context.changedModelsArray + context.deletedModelsArray
        let historyKeys = Set(models.compactMap { model -> String? in
            if let activity = model as? CollectionActivity { return activity.collectionKey }
            return (model as? InventoryEvent)?.collectionKey
        })
        var gamesByKey: [String: Set<CardGame>] = [:]
        if !historyKeys.isEmpty {
            let keys = Array(historyKeys)
            let rows = try context.fetch(FetchDescriptor<CollectedCard>(predicate: #Predicate { keys.contains($0.collectionKey) }))
            for row in rows + models.compactMap({ $0 as? CollectedCard }) {
                gamesByKey[row.collectionKey, default: []].insert(row.cardGame)
            }
            // Removed rows may have provider IDs containing colons. Their
            // recorded activity game is more reliable than parsing the key.
            let missing = keys.filter { gamesByKey[$0] == nil }
            if !missing.isEmpty {
                let missingKeys = Set(missing)
                let activities = try context.fetch(FetchDescriptor<CollectionActivity>(predicate: #Predicate {
                    missing.contains($0.collectionKey)
                }))
                for activity in activities + models.compactMap({ $0 as? CollectionActivity })
                    where missingKeys.contains(activity.collectionKey) && !activity.gameRaw.isEmpty {
                    gamesByKey[activity.collectionKey, default: []].insert(activity.game)
                }
            }
        }
        for model in models {
            if let row = model as? CollectedCard {
                if row.cardGame == .yuGiOh, try isPersistedCatalogMaintenance(row) {
                    try requireMaintainableGame(row.cardGame)
                    continue
                }
                try requireWritableGame(row.cardGame)
                let authority = CollectionStoreSessionRegistry.shared.mutationAuthority(for: row.cardGame, container: context.container)
                guard authority.adapter != nil || !authority.requiresCatalog else { throw CatalogLookupError.invalidPrintingChoice }
                do {
                    try authority.adapter?.validateCollectionMutation(printingID: row.providerID, catalogProviderID: row.catalogProviderID,
                        variantID: row.variantID, itemKindRaw: row.itemKindRaw, collectionKey: row.collectionKey)
                } catch {
                    // Ordinary Lorcana writes use current admission without
                    // reading durable history. Only withdrawn identities need
                    // the stricter maintenance proof.
                    guard row.cardGame == .lorcana, try isPersistedCatalogMaintenance(row) else { throw error }
                }
            }
            if let activity = model as? CollectionActivity { try requireWritableActivity(activity, gamesByKey: gamesByKey) }
            if let event = model as? InventoryEvent {
                try requireMaintainableGame(historyGame(for: event.collectionKey, gamesByKey: gamesByKey))
            }
        }
    }

    private static let existingCollectionBackfillVersionKey =
        "collectionActivity.existingCollectionBackfillVersion"
    private static let existingCollectionBackfillVersion = 1

    static func existingCollectionBackfillVersionKey(
        for container: ModelContainer
    ) -> String {
        let identity = container.configurations
            .map { configuration -> String in
                if configuration.isStoredInMemoryOnly {
                    // In-memory stores have no cross-launch identity and must
                    // remain independent inside one test/process.
                    return "memory:\(ObjectIdentifier(container).hashValue)"
                }
                return [
                    configuration.name,
                    configuration.url.standardizedFileURL.path,
                    configuration.cloudKitContainerIdentifier ?? "",
                    String(describing: configuration.cloudKitDatabase)
                ].joined(separator: "|")
            }
            .sorted()
            .joined(separator: "||")
        let encodedIdentity = Data(identity.utf8).base64EncodedString()
        return "\(existingCollectionBackfillVersionKey).store.\(encodedIdentity)"
    }

    private var ledger: InventoryLedger { InventoryLedger(context: context) }

    /// Read-only lineage materialized by a history screen. The write path keeps
    /// its strict per-operation fetches, while presentation can validate every
    /// row against one snapshot of the events already observed by SwiftUI.
    struct LineageIndex {
        let eventsByOperationID: [UUID: [InventoryEvent]]
        let reversedEventIDs: Set<UUID>

        init(events: [InventoryEvent]) {
            self.eventsByOperationID = Dictionary(grouping: events, by: \.operationID)
            self.reversedEventIDs = Set(events.compactMap(\.reversesEventID))
        }
    }

    /// Independent disposal reversals restore existing copies; they are not
    /// acquisitions. Unproven or multiply-reversed lineage stays conservative.
    static func positionWasReacquired(events: [InventoryEvent], since removalRecordedAt: Date) -> Bool {
        events.contains { event in
            guard event.recordedAt >= removalRecordedAt, event.deltaQuantity > 0 else { return false }
            guard event.kind == .dispose, let originalID = event.reversesEventID,
                  let original = events.first(where: { $0.eventID == originalID }),
                  original.kind == .dispose, original.reversesEventID == nil,
                  original.deltaQuantity < 0, original.deltaQuantity != .min,
                  event.deltaQuantity == -original.deltaQuantity,
                  original.collectionKey == event.collectionKey,
                  original.priceStorageKey == event.priceStorageKey,
                  original.recordedAt <= event.recordedAt,
                  events.filter({ $0.reversesEventID == originalID }).count == 1 else { return true }
            return false
        }
    }

    /// Which flow a source represents.
    ///
    /// The app cannot tell a card bought this morning from one that has been in
    /// a shoebox for ten years, and does not pretend to: both are "added to the
    /// tracked collection" and both belong in the day's reconciliation. Only a
    /// CSV, which explicitly describes a collection that already existed, is
    /// recorded as such. `initialBalance` is reserved for the migration epoch
    /// and is never written here.
    private func inventoryKind(for source: CollectionActivitySource) -> InventoryEventKind {
        source == .csvImport ? .recordExisting : .acquire
    }

    /// Appends history without saving. Callers can therefore stage the activity,
    /// ledger and collection row in one transaction. This is internal rather
    /// than private because CSV import is a service-level write that shares the
    /// store's context and must use the same history path.
    @discardableResult
    func appendActivity(
        _ card: CollectedCard,
        source: CollectionActivitySource,
        kind: CollectionActivityKind,
        deltaQuantity: Int,
        ledgerOperationIDs: [UUID] = [],
        occurredAt: Date = .now,
        removalSnapshot: RemovedCardSnapshot? = nil,
        resolvedQuantity: Int = 0
    ) throws -> CollectionActivity {
        try requireMaintainableGame(card.cardGame)
        let snapshotData = try removalSnapshot.map { try JSONEncoder().encode($0) }
        let activity = CollectionActivity(
            card: card,
            source: source,
            quantity: abs(deltaQuantity),
            occurredAt: occurredAt,
            kind: kind,
            deltaQuantity: deltaQuantity,
            ledgerOperationIDs: ledgerOperationIDs,
            removalSnapshotData: snapshotData,
            resolvedQuantity: resolvedQuantity
        )
        context.insert(activity)
        return activity
    }

    /// Brings acquisition-only activity rows and collections from older builds
    /// into the history vocabulary. This is intentionally idempotent and saves
    /// once, so opening the history screen cannot create one transaction per row.
    /// The watermark is scoped to this active container. A process-wide claim
    /// would let the first store opened on a device suppress the migration for
    /// a second store or a newly delivered CloudKit store.
    /// The read-only fast path of `backfillExistingCollectionIfNeeded`. Launch
    /// asks it from a plain read context first so an already-backfilled store
    /// never waits behind another writer for the collection write lock.
    func existingCollectionBackfillIsCurrent(
        defaults: UserDefaults = .standard
    ) throws -> Bool {
        let watermarkKey = Self.existingCollectionBackfillVersionKey(for: context.container)
        let backfillVersion = Self.existingCollectionBackfillVersion
        guard defaults.integer(forKey: watermarkKey) >= backfillVersion else { return false }
        let writableGames = gameRegistry.games(supporting: .collectionWrite).map(\.rawValue)
        let uncovered = try context.fetchCount(FetchDescriptor<CollectedCard>(predicate: #Predicate {
            writableGames.contains($0.game) && ($0.activityBackfillVersion < backfillVersion || $0.activityBackfillAnchor == nil)
        }))
        guard uncovered == 0 else { return false }
        let legacy = try context.fetch(FetchDescriptor<CollectionActivity>(predicate: #Predicate {
            $0.kindRaw == "" && ($0.gameRaw == "" || writableGames.contains($0.gameRaw))
        }))
        return !legacy.contains(where: { (try? requireWritableActivity($0)) != nil })
    }

    func backfillExistingCollectionIfNeeded(
        defaults: UserDefaults = .standard,
        shouldContinue: StorageGenerationContinuation = { true }
    ) throws {
        do {
            let watermarkKey = Self.existingCollectionBackfillVersionKey(for: context.container)
            let backfillVersion = Self.existingCollectionBackfillVersion
            if try existingCollectionBackfillIsCurrent(defaults: defaults) { return }
            let allCards = try context.fetch(FetchDescriptor<CollectedCard>())
            let gamesByKey = Dictionary(grouping: allCards, by: \.collectionKey).mapValues { Set($0.map(\.cardGame)) }
            let cards = allCards
                .filter { gameRegistry.supports($0.cardGame, .collectionWrite) }
            let existingActivities = try context.fetch(FetchDescriptor<CollectionActivity>())
            let writableActivities = existingActivities.filter { (try? requireWritableActivity($0, gamesByKey: gamesByKey)) != nil }
            let hasLegacyActivities = writableActivities.contains { $0.kindRaw.isEmpty }
            let hasCompletedWatermark = defaults.integer(
                forKey: watermarkKey
            ) >= Self.existingCollectionBackfillVersion
            let existingActivityIDs = Set(writableActivities.map(\.id))
            let hasUncoveredCards = cards.contains {
                $0.activityBackfillVersion < backfillVersion || $0.activityBackfillAnchor == nil
            }
            let hasMissingAnchor = cards.contains {
                !($0.activityBackfillAnchor.map { existingActivityIDs.contains($0.id) } ?? false)
            }
            let keysWithActivities = Set(writableActivities.map(\.collectionKey))
            let hasMissingActivity = cards.contains { !keysWithActivities.contains($0.collectionKey) }
            if !hasLegacyActivities,
               hasCompletedWatermark,
               !hasUncoveredCards,
               !hasMissingAnchor,
               !hasMissingActivity {
                return
            }

            var didChange = false

            for activity in writableActivities {
                if activity.kindRaw.isEmpty {
                    activity.kindRaw = CollectionActivityKind.added.rawValue
                    didChange = true
                }
                if activity.kind == .added, activity.deltaQuantity == 0 {
                    activity.deltaQuantity = activity.quantity
                    didChange = true
                }
            }

            let activitiesByKey = Dictionary(grouping: writableActivities, by: \.collectionKey)
            for card in cards {
                guard gameRegistry.supports(card.cardGame, .collectionWrite) else { continue }
                let anchorIsPresent = card.activityBackfillAnchor.map {
                    existingActivityIDs.contains($0.id)
                } ?? false
                guard card.activityBackfillVersion < backfillVersion
                    || !anchorIsPresent else { continue }
                if let existing = activitiesByKey[card.collectionKey]?.first {
                    card.activityBackfillAnchor = existing
                } else {
                    let source: CollectionActivitySource
                    switch card.itemKind {
                    case .sealedProduct:
                        source = .sealedCatalog
                    case .gradedCard:
                        source = .gradedCatalog
                    case .rawCard:
                        switch card.identityResolution {
                        case .imported: source = .csvImport
                        case .printedIdentifier, .userSelectedPrinting: source = .scan
                        case .catalogSelected, .userCorrected, .none: source = .catalog
                        }
                    }
                    let activity = try appendActivity(
                        card,
                        source: source,
                        kind: .added,
                        deltaQuantity: card.quantity,
                        occurredAt: card.dateAdded
                    )
                    card.activityBackfillAnchor = activity
                }
                card.activityBackfillVersion = backfillVersion
                didChange = true
            }

            guard shouldContinue() else { throw CancellationError() }
            if didChange {
                try withoutActuallyEscaping(shouldContinue) { escapingShouldContinue in
                    try commit(shouldContinue: escapingShouldContinue)
                }
            }
            defaults.set(
                Self.existingCollectionBackfillVersion,
                forKey: watermarkKey
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    func card(forKey key: String) -> CollectedCard? {
        let descriptor = FetchDescriptor<CollectedCard>(
            predicate: #Predicate { $0.collectionKey == key }
        )
        // The projection's rule, not a second one: a read must name the row a
        // write would keep, or the two disagree about which duplicate survives.
        return LogicalCollection.chooseRepresentative(
            from: (try? context.fetch(descriptor)) ?? []
        )
    }

    /// Returns the same merged position quantity that a mutating lookup will
    /// compare and update. This includes duplicate physical rows and supported
    /// legacy aliases, so detail-screen compare-and-set values match writes.
    func logicalQuantity(
        forAnyKey key: String,
        magicTreatmentIDsRaw: [String] = []
    ) throws -> Int? {
        let canonical = try canonicalKeyForLegacyRow(key) ?? key
        _ = try validatedTreatmentIDs(for: canonical, suppliedTreatmentIDs: magicTreatmentIDsRaw)
        let keys = Set([key, canonical] + MagicTreatmentKeyCodec.legacyCollectionKeys(for: canonical))
        let rows = try keys.flatMap(cards(forKey:))
        guard !rows.isEmpty else { return nil }
        return try rows.reduce(0) { try CollectionQuantityLimits.checkedAdd($0, $1.quantity) }
    }

    private func cards(forKey key: String) throws -> [CollectedCard] {
        try context.fetch(
            FetchDescriptor<CollectedCard>(
                predicate: #Predicate { $0.collectionKey == key }
            )
        )
    }

    private func activities(forKey key: String) throws -> [CollectionActivity] {
        try context.fetch(
            FetchDescriptor<CollectionActivity>(
                predicate: #Predicate { $0.collectionKey == key }
            )
        )
    }

    /// Finds the one treatment-qualified identity that a newer device may have
    /// written into the synced ledger while this device still has the old row.
    /// A legacy finish can map to more than one treatment, so ambiguity is
    /// intentionally left unresolved rather than guessed into the wrong card.
    private func canonicalKeyForLegacyRow(_ legacyKey: String) throws -> String? {
        // Pokémon, sealed, and imported keys cannot have Magic treatment
        // aliases. Avoid fetching the entire ownership ledger for every
        // ordinary scan just to prove that fact.
        guard legacyKey.lowercased().hasPrefix("magic:") else { return nil }
        // Only the treatment-free shape has a canonical counterpart to look
        // for. A key that already carries its own `#treatment=` marker *is* the
        // canonical form, and `legacyCollectionKeys` is non-empty for exactly
        // that case — so this guard asks whether the argument is still legacy.
        guard MagicTreatmentKeyCodec.legacyCollectionKeys(for: legacyKey).isEmpty else {
            return nil
        }
        if let cached = session.lookup(for: legacyKey) {
            switch cached {
            case let .resolved(canonicalKey): return canonicalKey
            case .noMatch: return nil
            }
        }
        // A canonical key is this key with one or more `#treatment=` components
        // spliced in ahead of any legacy Pokémon print-run suffix, so every
        // candidate begins with this prefix. Narrowing on it keeps an ordinary
        // write from materialising three whole tables.
        let canonicalPrefix = String(legacyKey.prefix { $0 != "@" }) + "#treatment="
        let rowKeys = try context.fetch(
            FetchDescriptor<CollectedCard>(
                predicate: #Predicate { $0.collectionKey.starts(with: canonicalPrefix) }
            )
        ).map(\.collectionKey)
        let activityKeys = try context.fetch(
            FetchDescriptor<CollectionActivity>(
                predicate: #Predicate { $0.collectionKey.starts(with: canonicalPrefix) }
            )
        ).map(\.collectionKey)
        let eventKeys = try context.fetch(
            FetchDescriptor<InventoryEvent>(
                predicate: #Predicate { $0.collectionKey.starts(with: canonicalPrefix) }
            )
        ).map(\.collectionKey)
        // The prefix only narrows the search. The codec still decides identity,
        // so a key that merely looks similar can never be adopted.
        let candidates = Set(
            (rowKeys + activityKeys + eventKeys).filter { canonicalKey in
                MagicTreatmentKeyCodec.legacyCollectionKeys(for: canonicalKey)
                    .contains(legacyKey)
            }
        )
        guard candidates.count == 1, let canonicalKey = candidates.first else {
            session.store(.noMatch, for: legacyKey)
            return nil
        }
        session.store(.resolved(canonicalKey), for: legacyKey)
        return canonicalKey
    }

    /// Consolidates the physical rows that represent one logical position.
    ///
    /// CloudKit can legitimately deliver two rows for the same collection key:
    /// each device may have passed its local uniqueness check while offline.
    /// The projection sums those rows, so writes must use the same truth. This
    /// helper makes one deterministic representative, retargets all durable
    /// history and ledger rows, and deletes only the redundant collection rows.
    /// It deliberately does not save; callers can include the merge in the
    /// mutation transaction that caused the lookup.
    private func isBoundVendorPriceAlias(
        _ rows: [CollectedCard],
        priceKeys: Set<String>
    ) -> Bool {
        guard rows.count > 1,
              priceKeys.count == 2,
              let representative = rows.first,
              representative.itemKind != .rawCard,
              rows.allSatisfy({ row in
                  row.collectionKey == representative.collectionKey
                      && row.itemKind == representative.itemKind
                      && row.cardGame == representative.cardGame
                      && row.providerID == representative.providerID
                      && row.variantID == representative.variantID
                      && row.gradingCompanyRaw == representative.gradingCompanyRaw
                      && row.gradeRaw == representative.gradeRaw
                      && row.gradeLabel == representative.gradeLabel
                      && row.gradingQualifier == representative.gradingQualifier
                      && row.certificationNumber == representative.certificationNumber
                      && Set(MagicTreatmentKeyCodec.canonicalIDs(from: row.priceTreatmentIDs))
                          == Set(MagicTreatmentKeyCodec.canonicalIDs(from: representative.priceTreatmentIDs))
              }) else {
            return false
        }

        let boundRows = rows.filter { $0.justTCGVariantID != nil }
        let unboundRows = rows.filter { $0.justTCGVariantID == nil }
        guard !boundRows.isEmpty,
              !unboundRows.isEmpty,
              Set(boundRows.compactMap(\.justTCGVariantID)).count == 1,
              Set(boundRows.map { row in
                  row.justTCGAPIVersion ?? (row.itemKind == .gradedCard ? "v2" : "v1")
              }).count == 1,
              Set(boundRows.map(\.priceKey)).count == 1,
              Set(unboundRows.map(\.priceKey)).count == 1 else {
            return false
        }

        return priceKeys == Set(rows.map(\.priceKey))
    }

    private func mergeCollectionRows(
        _ rows: [CollectedCard],
        canonicalKey: String,
        suppliedTreatmentIDs: [String] = [],
        suppliedTreatmentQualifiers: [String: String] = [:]
    ) throws -> CollectedCard {
        guard let representative = LogicalCollection.chooseRepresentative(from: rows) else {
            throw CollectionStoreError.missingDestinationRow(canonicalKey)
        }

        let sourceKeys = Set(rows.map(\.collectionKey))
        let priceKeys = Set(rows.map(\.priceKey))
        // Physical duplicates of one report row (same key, e.g. CloudKit) may
        // still consolidate. A report row never merges with another identity:
        // only an explicit user action or a validated link may change it.
        if sourceKeys.count > 1, rows.contains(where: \.hasReport) {
            throw CollectionStoreError.ledgerConflict(
                "a reported collection row cannot be merged with another identity"
            )
        }
        if sourceKeys.count > 1, rows.contains(where: { $0.itemKind == .gradedCard }) {
            // A treatment-qualified graded key can describe a different slab
            // when the certificate/market handle is incomplete. Exact duplicate
            // rows are still safe to consolidate, but a legacy/canonical pair
            // must retain its explicit ambiguity until the slab is enriched.
            throw CollectionStoreError.ledgerConflict(
                "graded collection rows with different identities cannot be merged safely"
            )
        }
        let keyTreatmentIDs = MagicTreatmentKeyCodec.collectionTreatmentIDs(from: canonicalKey)
        let suppliedIDs = MagicTreatmentKeyCodec.storedIDs(from: suppliedTreatmentIDs)
        let representativeIDs = MagicTreatmentKeyCodec.storedIDs(
            from: representative.magicTreatmentIDsRaw
        )
        let finalTreatmentIDs = suppliedIDs.isEmpty
            ? (keyTreatmentIDs.isEmpty ? representativeIDs : keyTreatmentIDs)
            : suppliedIDs
        let finalTreatmentSet = Set(MagicTreatmentKeyCodec.canonicalIDs(from: finalTreatmentIDs))

        // A treatment-qualified Magic row and its treatment-free predecessor
        // intentionally have different price keys until the predecessor is
        // re-read through the canonical treatment. That is a known alias pair,
        // not a conflict. Keep the guard strict for every other combination so
        // two genuinely different price lineages can never be merged merely
        // because their collection keys look similar.
        let isKnownTreatmentAliasPair = sourceKeys.count > 1
            && !finalTreatmentIDs.isEmpty
            && rows.allSatisfy { row in
                row.cardGame == .magic
                    && row.itemKind == .rawCard
                    && row.providerID == representative.providerID
                    && row.variantID == representative.variantID
            }
        let isBoundVendorAlias = isBoundVendorPriceAlias(rows, priceKeys: priceKeys)
        if priceKeys.count > 1 {
            let allowedAliasKeys = isKnownTreatmentAliasPair
                ? Set(rows.flatMap { row in
                    [
                        PriceRecord.key(
                            game: row.cardGame,
                            printingID: row.priceStorageID,
                            variantID: row.variantID
                        ),
                        PriceRecord.key(
                            game: row.cardGame,
                            printingID: row.priceStorageID,
                            variantID: row.variantID,
                            treatmentIDs: finalTreatmentIDs
                        )
                    ]
                })
                : (isBoundVendorAlias ? priceKeys : [])
            guard !allowedAliasKeys.isEmpty, priceKeys.isSubset(of: allowedAliasKeys) else {
                throw CollectionStoreError.ledgerConflict(
                    "duplicate collection rows use different price identities"
                )
            }
        }

        for row in rows {
            let rowIDs = MagicTreatmentKeyCodec.storedIDs(from: row.magicTreatmentIDsRaw)
            let rowSet = Set(MagicTreatmentKeyCodec.canonicalIDs(from: rowIDs))
            guard rowSet.isEmpty || rowSet == finalTreatmentSet else {
                throw CollectionStoreError.ledgerConflict(
                    "stored treatment ids disagree with \(canonicalKey)"
                )
            }
        }

        var finalQualifiers = representative.magicTreatmentQualifiers
        for row in rows {
            for (key, value) in row.magicTreatmentQualifiers
                where finalTreatmentSet.contains(key) {
                if let existing = finalQualifiers[key], existing != value {
                    throw CollectionStoreError.ledgerConflict(
                        "stored treatment qualifier disagrees with \(canonicalKey)"
                    )
                }
                finalQualifiers[key] = value
            }
        }
        for (key, value) in MagicTreatmentKeyCodec.storedQualifiers(
            from: suppliedTreatmentQualifiers
        ) where finalTreatmentSet.contains(key) {
            if let existing = finalQualifiers[key], existing != value {
                throw CollectionStoreError.ledgerConflict(
                    "stored treatment qualifier disagrees with \(canonicalKey)"
                )
            }
            finalQualifiers[key] = value
        }

        // Preserve useful fields when the deterministic representative is the
        // older/less enriched row. The identity key and quantity remain owned by
        // this merge, while optional metadata is filled only when absent.
        for row in rows where row !== representative {
            if representative.providerID.isEmpty { representative.providerID = row.providerID }
            if representative.name.isEmpty { representative.name = row.name }
            if representative.setName.isEmpty { representative.setName = row.setName }
            if representative.setCode.isEmpty { representative.setCode = row.setCode }
            if representative.cardNumber.isEmpty { representative.cardNumber = row.cardNumber }
            if representative.rarity == nil { representative.rarity = row.rarity }
            if representative.imageURL == nil { representative.imageURL = row.imageURL }
            if representative.thumbnailURL == nil { representative.thumbnailURL = row.thumbnailURL }
            if representative.userArtworkFilename == nil {
                representative.userArtworkFilename = row.userArtworkFilename
            }
            if representative.variantID == nil { representative.variantID = row.variantID }
            if representative.variantLabel == nil { representative.variantLabel = row.variantLabel }
            if representative.catalogProviderID == nil {
                representative.catalogProviderID = row.catalogProviderID
            }
            if representative.tcgplayerURL == nil { representative.tcgplayerURL = row.tcgplayerURL }
            if representative.tcgplayerProductID == nil {
                representative.tcgplayerProductID = row.tcgplayerProductID
            }
            if representative.tcgplayerSKUID == nil { representative.tcgplayerSKUID = row.tcgplayerSKUID }
            if representative.justTCGCardID == nil { representative.justTCGCardID = row.justTCGCardID }
            if representative.justTCGVariantID == nil {
                representative.justTCGVariantID = row.justTCGVariantID
            }
            if representative.justTCGAPIVersion == nil {
                representative.justTCGAPIVersion = row.justTCGAPIVersion
            }
            if representative.gradingCompanyRaw == nil {
                representative.gradingCompanyRaw = row.gradingCompanyRaw
            }
            if representative.gradeRaw == nil { representative.gradeRaw = row.gradeRaw }
            if representative.gradeLabel == nil { representative.gradeLabel = row.gradeLabel }
            if representative.gradingQualifier == nil {
                representative.gradingQualifier = row.gradingQualifier
            }
            if representative.certificationNumber == nil {
                representative.certificationNumber = row.certificationNumber
            }
            if representative.marketRegionRaw == nil { representative.marketRegionRaw = row.marketRegionRaw }
            if representative.variantResolutionRaw == nil {
                representative.variantResolutionRaw = row.variantResolutionRaw
            }
            if representative.identityResolutionRaw.isEmpty {
                representative.identityResolutionRaw = row.identityResolutionRaw
            }
            if representative.setReleaseOrder == 0 {
                representative.setReleaseOrder = row.setReleaseOrder
            }
            if representative.itemKindRaw == CollectionItemKind.rawCard.rawValue,
               row.itemKindRaw != CollectionItemKind.rawCard.rawValue {
                representative.itemKindRaw = row.itemKindRaw
            }
            if representative.magicContentKindRaw == MagicContentKind.regular.rawValue,
               row.magicContentKindRaw != MagicContentKind.regular.rawValue {
                representative.magicContentKindRaw = row.magicContentKindRaw
            }
        }
        for sourceKey in sourceKeys {
            try LocalArtworkOverrideRekeyer.rekey(
                from: sourceKey,
                to: canonicalKey,
                in: context
            )
        }
        representative.collectionKey = canonicalKey
        representative.quantity = try rows.reduce(into: 0) { total, row in
            total = try CollectionQuantityLimits.checkedAdd(total, row.quantity)
        }
        representative.dateAdded = rows.map(\.dateAdded).max() ?? representative.dateAdded
        representative.magicTreatmentIDsRaw = finalTreatmentIDs
        representative.magicTreatmentQualifiers = finalQualifiers

        if representative.itemKind == .rawCard,
           !representative.hasReport,
           representative.variantID == nil,
           let finishID = MagicTreatmentKeyCodec.collectionKeyParts(from: canonicalKey)?.finishID {
            representative.variantID = finishID
            representative.variantLabel = finishID.capitalized
        }

        let allActivities = try sourceKeys.sorted().flatMap { key in
            try activities(forKey: key)
        }
        var rewrittenSnapshots: [(CollectionActivity, Data?)] = []
        rewrittenSnapshots.reserveCapacity(allActivities.count)
        for activity in allActivities {
            let activityIDs = MagicTreatmentKeyCodec.storedIDs(
                from: activity.magicTreatmentIDsRaw
            )
            let activitySet = Set(MagicTreatmentKeyCodec.canonicalIDs(from: activityIDs))
            guard activitySet.isEmpty || activitySet == finalTreatmentSet else {
                throw CollectionStoreError.ledgerConflict(
                    "history treatment ids disagree with \(canonicalKey)"
                )
            }
            var snapshotData: Data?
            if let data = activity.removalSnapshotData {
                guard var snapshot = try? JSONDecoder().decode(
                    RemovedCardSnapshot.self,
                    from: data
                ), sourceKeys.contains(snapshot.collectionKey) || snapshot.collectionKey == canonicalKey else {
                    throw CollectionStoreError.ledgerConflict(
                        "removal snapshot for history entry \(activity.id.uuidString) could not be reconciled"
                    )
                }
                let snapshotIDs = MagicTreatmentKeyCodec.storedIDs(
                    from: snapshot.magicTreatmentIDsRaw ?? []
                )
                let snapshotSet = Set(MagicTreatmentKeyCodec.canonicalIDs(from: snapshotIDs))
                guard snapshotSet.isEmpty || snapshotSet == finalTreatmentSet else {
                    throw CollectionStoreError.ledgerConflict(
                        "removal snapshot treatment ids disagree with \(canonicalKey)"
                    )
                }
                snapshot.collectionKey = canonicalKey
                if snapshotIDs.isEmpty { snapshot.magicTreatmentIDsRaw = finalTreatmentIDs }
                if snapshot.variant == nil, representative.itemKind == .rawCard {
                    snapshot.variant = representative.variant
                }
                if snapshot.magicContentKindRaw == nil,
                   representative.magicContentKindRaw != MagicContentKind.regular.rawValue {
                    snapshot.magicContentKindRaw = representative.magicContentKindRaw
                }
                var snapshotQualifiers = MagicTreatmentKeyCodec.decodeQualifiers(
                    snapshot.magicTreatmentQualifiersJSON
                )
                for (key, value) in finalQualifiers where snapshotQualifiers[key] == nil {
                    snapshotQualifiers[key] = value
                }
                snapshot.magicTreatmentQualifiersJSON =
                    MagicTreatmentKeyCodec.encodeQualifiers(snapshotQualifiers)
                snapshotData = try JSONEncoder().encode(snapshot)
            }
            rewrittenSnapshots.append((activity, snapshotData))
        }

        let events = try sourceKeys.sorted().flatMap { key in
            try context.fetch(
                FetchDescriptor<InventoryEvent>(
                    predicate: #Predicate { $0.collectionKey == key }
                )
            )
        }
        for activity in allActivities {
            activity.collectionKey = canonicalKey
            activity.name = representative.name
            activity.setName = representative.setName
            activity.setCode = representative.setCode
            activity.cardNumber = representative.cardNumber
            activity.variantID = representative.variantID
            activity.variantLabel = representative.variantLabel
            if activity.magicTreatmentIDsRaw.isEmpty {
                activity.magicTreatmentIDsRaw = finalTreatmentIDs
            }
            var activityQualifiers = activity.magicTreatmentQualifiers
            for (key, value) in finalQualifiers where activityQualifiers[key] == nil {
                activityQualifiers[key] = value
            }
            activity.magicTreatmentQualifiersJSON =
                MagicTreatmentKeyCodec.encodeQualifiers(activityQualifiers)
            if activity.magicContentKindRaw == MagicContentKind.regular.rawValue,
               representative.magicContentKindRaw != MagicContentKind.regular.rawValue {
                activity.magicContentKindRaw = representative.magicContentKindRaw
            }
            activity.pokemonPrintRunRaw = representative.pokemonPrintRunRaw
        }
        for (activity, snapshotData) in rewrittenSnapshots where snapshotData != nil {
            activity.removalSnapshotData = snapshotData
        }
        for event in events { event.collectionKey = canonicalKey }

        if representative.itemKind != .rawCard {
            let canonicalPriceKey = representative.priceKey
            for legacyPriceKey in priceKeys where legacyPriceKey != canonicalPriceKey {
                try PriceIdentityLineageMigration.migrate(
                    from: legacyPriceKey,
                    to: canonicalPriceKey,
                    game: representative.cardGame,
                    printingID: representative.priceStorageID,
                    variantID: representative.variantID,
                    treatmentIDs: representative.priceTreatmentIDs,
                    in: context
                )
            }
        }
        for row in rows where row !== representative { context.delete(row) }
        return representative
    }

    /// Resolves a collection row against its canonical identity and every
    /// treatment-free identity that preceded it. A match on a legacy key is
    /// repaired in the same context transaction as the caller's mutation, so
    /// scanning a treated printing increments the old row instead of creating a
    /// second position.
    ///
    /// `magicTreatmentIDsRaw` is supplied by a live provider response when one
    /// exists. When a caller only has a persisted canonical key, the codec can
    /// recover the normalized ids from that key; live ids are preferred because
    /// they preserve the spelling of an unknown future treatment.
    func card(
        forAnyKey canonicalKey: String,
        magicTreatmentIDsRaw suppliedTreatmentIDs: [String] = [],
        resolveLegacyIdentity: Bool = true,
        requiredTreatmentQualifiers: [String: String]? = nil
    ) throws -> CollectedCard? {
        // Direct ownership lookup is still the common path, but a treatment-free
        // Magic key cannot use an empty result as proof that no position exists.
        // A newer device may already have synced only the treatment-qualified
        // row, leaving no local legacy row for the direct lookup to find. Probe
        // that shape even when `directRows` is empty, or the next scan creates a
        // second position under the old key. Bulk callers can pass
        // `resolveLegacyIdentity: false` after building one projection-wide
        // alias index; that keeps a large import or delete from repeating the
        // three unindexed prefix scans.
        let directKeys = Array(
            Set(
                [canonicalKey]
                    + MagicTreatmentKeyCodec.legacyCollectionKeys(for: canonicalKey)
            )
        )
        let directRows = try directKeys.flatMap(cards(forKey:))
        let shouldProbeLegacyIdentity = MagicTreatmentKeyCodec
            .collectionTreatmentIDs(from: canonicalKey)
            .isEmpty
        let resolvedCanonicalKey = resolveLegacyIdentity && shouldProbeLegacyIdentity
            ? (try canonicalKeyForLegacyRow(canonicalKey) ?? canonicalKey)
            : canonicalKey
        let rows: [CollectedCard]
        if resolvedCanonicalKey == canonicalKey, !directRows.isEmpty {
            rows = directRows
        } else {
            let keys = Array(
                Set(
                    [canonicalKey, resolvedCanonicalKey]
                        + MagicTreatmentKeyCodec.legacyCollectionKeys(for: resolvedCanonicalKey)
                )
            )
            rows = try keys.flatMap(cards(forKey:))
        }
        let requestedTreatmentIDs = try validatedTreatmentIDs(
            for: resolvedCanonicalKey,
            suppliedTreatmentIDs: suppliedTreatmentIDs
        )

        guard !rows.isEmpty else { return nil }
        // A catalog acquisition proves the new copy's qualifier only. A
        // row on the same key (including read-through aliases) needs review
        // before copies with different or missing evidence can be combined.
        if let requiredTreatmentQualifiers,
           !rows.allSatisfy({ $0.magicTreatmentQualifiers == requiredTreatmentQualifiers }) {
            throw CollectionStoreError.ledgerConflict("a saved copy on this key has a different or missing treatment qualifier")
        }
        if rows.count > 1 {
            return try mergeCollectionRows(
                rows,
                canonicalKey: resolvedCanonicalKey,
                suppliedTreatmentIDs: requestedTreatmentIDs
            )
        }
        guard let row = rows.first else { return nil }

        try repairCollectionIdentity(
            row,
            canonicalKey: resolvedCanonicalKey,
            treatmentIDs: requestedTreatmentIDs
        )
        return row
    }

    /// Migration-only rekeying for an exact source row whose old identity is
    /// not one of the safe runtime aliases. The bare `magic:<printingID>` form
    /// is intentionally not a general read-through alias for a selected finish:
    /// a dual-finish printing could represent either physical copy. Slice 8 may
    /// use this method only after exact enrichment has proved the source row's
    /// finish, and the method still performs the same destination, treatment,
    /// activity, snapshot, and ledger checks as ordinary read-through repair.
    func rekey(
        _ row: CollectedCard,
        to canonicalKey: String,
        magicTreatmentIDsRaw suppliedTreatmentIDs: [String] = [],
        magicTreatmentQualifiers suppliedTreatmentQualifiers: [String: String] = [:]
    ) throws -> CollectedCard {
        let sourceRows = try cards(forKey: row.collectionKey)
        guard sourceRows.contains(where: { $0 === row }) else {
            throw CollectionStoreError.ledgerConflict(
                "the migration source row is not uniquely identifiable"
            )
        }
        let destinationRows = try cards(forKey: canonicalKey)
        let requestedTreatmentIDs = try validatedTreatmentIDs(
            for: canonicalKey,
            suppliedTreatmentIDs: suppliedTreatmentIDs
        )

        if row.collectionKey == canonicalKey {
            if sourceRows.count > 1 {
                return try mergeCollectionRows(
                    sourceRows,
                    canonicalKey: canonicalKey,
                    suppliedTreatmentIDs: requestedTreatmentIDs,
                    suppliedTreatmentQualifiers: suppliedTreatmentQualifiers
                )
            } else {
                try repairCollectionIdentity(
                    row,
                    canonicalKey: canonicalKey,
                    treatmentIDs: requestedTreatmentIDs,
                    treatmentQualifiers: suppliedTreatmentQualifiers
                )
            }
            return row
        }

        if !destinationRows.isEmpty {
            return try mergeCollectionRows(
                sourceRows + destinationRows,
                canonicalKey: canonicalKey,
                suppliedTreatmentIDs: requestedTreatmentIDs,
                suppliedTreatmentQualifiers: suppliedTreatmentQualifiers
            )
        }

        guard sourceRows.count == 1 else {
            return try mergeCollectionRows(
                sourceRows,
                canonicalKey: canonicalKey,
                suppliedTreatmentIDs: requestedTreatmentIDs,
                suppliedTreatmentQualifiers: suppliedTreatmentQualifiers
            )
        }
        try repairCollectionIdentity(
            row,
            canonicalKey: canonicalKey,
            treatmentIDs: requestedTreatmentIDs,
            treatmentQualifiers: suppliedTreatmentQualifiers
        )
        return row
    }

    private func validatedTreatmentIDs(
        for canonicalKey: String,
        suppliedTreatmentIDs: [String]
    ) throws -> [String] {
        let keyTreatmentIDs = MagicTreatmentKeyCodec.collectionTreatmentIDs(
            from: canonicalKey
        )
        let requestedTreatmentIDs = suppliedTreatmentIDs.isEmpty
            ? keyTreatmentIDs
            : MagicTreatmentKeyCodec.storedIDs(from: suppliedTreatmentIDs)
        let keyTreatmentSet = Set(MagicTreatmentKeyCodec.canonicalIDs(from: keyTreatmentIDs))
        let requestedTreatmentSet = Set(
            MagicTreatmentKeyCodec.canonicalIDs(from: requestedTreatmentIDs)
        )
        guard keyTreatmentSet == requestedTreatmentSet else {
            throw CollectionStoreError.ledgerConflict(
                "treatment ids do not match canonical collection key \(canonicalKey)"
            )
        }
        return requestedTreatmentIDs
    }

    /// Repairs the row, its durable activity projections, removal snapshots,
    /// and ownership-ledger collection references as one staged identity
    /// operation. Existing price records stay under their original identity;
    /// treatment-bearing rows read through to the same finish's legacy price
    /// until an exact provider refresh writes the canonical treatment key.
    private func repairCollectionIdentity(
        _ row: CollectedCard,
        canonicalKey: String,
        treatmentIDs requestedTreatmentIDs: [String],
        treatmentQualifiers suppliedTreatmentQualifiers: [String: String] = [:]
    ) throws {
        let oldKey = row.collectionKey
        // A report row has no legacy identity to repair, and its marker-bearing
        // key must never be replaced or have a finish inferred automatically.
        if row.hasReport {
            guard canonicalKey == oldKey else {
                throw CollectionStoreError.ledgerConflict(
                    "a reported collection row cannot be rekeyed automatically"
                )
            }
            return
        }
        let existingTreatmentIDs = MagicTreatmentKeyCodec.storedIDs(
            from: row.magicTreatmentIDsRaw
        )
        let requestedTreatmentIDs = MagicTreatmentKeyCodec.storedIDs(
            from: requestedTreatmentIDs
        )
        let requestedTreatmentSet = Set(
            MagicTreatmentKeyCodec.canonicalIDs(from: requestedTreatmentIDs)
        )
        let existingTreatmentSet = Set(
            MagicTreatmentKeyCodec.canonicalIDs(from: existingTreatmentIDs)
        )
        guard existingTreatmentSet.isEmpty
                || existingTreatmentSet == requestedTreatmentSet else {
            throw CollectionStoreError.ledgerConflict(
                "stored treatment ids disagree with \(canonicalKey)"
            )
        }
        let finalTreatmentIDs = existingTreatmentIDs.isEmpty
            ? requestedTreatmentIDs
            : existingTreatmentIDs
        let requestedTreatmentQualifiers = MagicTreatmentKeyCodec.storedQualifiers(
            from: suppliedTreatmentQualifiers
        ).filter { requestedTreatmentSet.contains($0.key) }
        let existingTreatmentQualifiers = row.magicTreatmentQualifiers
        for (key, value) in existingTreatmentQualifiers where requestedTreatmentSet.contains(key) {
            if let requested = requestedTreatmentQualifiers[key], requested != value {
                throw CollectionStoreError.ledgerConflict(
                    "stored treatment qualifier disagrees with \(canonicalKey)"
                )
            }
        }
        var finalTreatmentQualifiers = existingTreatmentQualifiers
        for (key, value) in requestedTreatmentQualifiers {
            finalTreatmentQualifiers[key] = value
        }
        let inferredRawFinish: PhysicalVariant? = {
            guard row.itemKind == .rawCard,
                  row.variantID == nil,
                  let finishID = MagicTreatmentKeyCodec
                    .collectionKeyParts(from: canonicalKey)?.finishID else {
                return nil
            }
            return PhysicalVariant(id: finishID, label: finishID.capitalized)
        }()

        let relatedActivities = try activities(forKey: oldKey)
        let activityRewrites = try relatedActivities.map { activity -> (CollectionActivity, Data?) in
            let activityTreatmentIDs = MagicTreatmentKeyCodec.storedIDs(
                from: activity.magicTreatmentIDsRaw
            )
            let activityTreatmentSet = Set(
                MagicTreatmentKeyCodec.canonicalIDs(from: activityTreatmentIDs)
            )
            let finalTreatmentSet = Set(
                MagicTreatmentKeyCodec.canonicalIDs(from: finalTreatmentIDs)
            )
            guard activityTreatmentSet.isEmpty
                    || activityTreatmentSet == finalTreatmentSet else {
                throw CollectionStoreError.ledgerConflict(
                    "history treatment ids disagree with \(canonicalKey)"
                )
            }
            let activityQualifiers = activity.magicTreatmentQualifiers
            for (key, value) in activityQualifiers where finalTreatmentSet.contains(key) {
                if let requested = finalTreatmentQualifiers[key], requested != value {
                    throw CollectionStoreError.ledgerConflict(
                        "history treatment qualifier disagrees with \(canonicalKey)"
                    )
                }
            }

            guard let data = activity.removalSnapshotData else {
                return (activity, nil)
            }
            guard var snapshot = try? JSONDecoder().decode(
                RemovedCardSnapshot.self,
                from: data
            ) else {
                throw CollectionStoreError.ledgerConflict(
                    "removal snapshot for history entry \(activity.id.uuidString) could not be decoded"
                )
            }
            guard snapshot.collectionKey == oldKey || snapshot.collectionKey == canonicalKey else {
                throw CollectionStoreError.ledgerConflict(
                    "removal snapshot for history entry \(activity.id.uuidString) points at a different collection key"
                )
            }
            let snapshotTreatmentIDs = MagicTreatmentKeyCodec.storedIDs(
                from: snapshot.magicTreatmentIDsRaw ?? []
            )
            let snapshotTreatmentSet = Set(
                MagicTreatmentKeyCodec.canonicalIDs(from: snapshotTreatmentIDs)
            )
            guard snapshotTreatmentSet.isEmpty
                    || snapshotTreatmentSet == finalTreatmentSet else {
                throw CollectionStoreError.ledgerConflict(
                    "removal snapshot treatment ids disagree with \(canonicalKey)"
                )
            }
            let snapshotQualifiers = MagicTreatmentKeyCodec.decodeQualifiers(
                snapshot.magicTreatmentQualifiersJSON
            )
            for (key, value) in snapshotQualifiers where finalTreatmentSet.contains(key) {
                if let requested = finalTreatmentQualifiers[key], requested != value {
                    throw CollectionStoreError.ledgerConflict(
                        "removal snapshot treatment qualifier disagrees with \(canonicalKey)"
                    )
                }
            }
            snapshot.collectionKey = canonicalKey
            if snapshotTreatmentIDs.isEmpty {
                snapshot.magicTreatmentIDsRaw = finalTreatmentIDs
            }
            if snapshot.magicTreatmentQualifiersJSON == nil {
                snapshot.magicTreatmentQualifiersJSON =
                    MagicTreatmentKeyCodec.encodeQualifiers(finalTreatmentQualifiers)
            } else {
                var snapshotQualifiers = MagicTreatmentKeyCodec.decodeQualifiers(
                    snapshot.magicTreatmentQualifiersJSON
                )
                for (key, value) in finalTreatmentQualifiers where snapshotQualifiers[key] == nil {
                    snapshotQualifiers[key] = value
                }
                snapshot.magicTreatmentQualifiersJSON =
                    MagicTreatmentKeyCodec.encodeQualifiers(snapshotQualifiers)
            }
            if snapshot.variant == nil, row.itemKind == .rawCard {
                snapshot.variant = row.variant ?? inferredRawFinish
            }
            if snapshot.magicContentKindRaw == nil,
               row.magicContentKindRaw != MagicContentKind.regular.rawValue {
                snapshot.magicContentKindRaw = row.magicContentKindRaw
            }
            return (activity, try JSONEncoder().encode(snapshot))
        }

        let oldEvents = try ledger.events(collectionKey: oldKey)

        if row.itemKind == .gradedCard,
           row.justTCGVariantID == nil {
            let oldPriceKey = row.priceKey
            let newPriceKey = PriceRecord.key(
                game: row.cardGame,
                printingID: canonicalKey,
                variantID: row.variantID,
                treatmentIDs: finalTreatmentIDs
            )
            try PriceIdentityLineageMigration.migrate(
                from: oldPriceKey,
                to: newPriceKey,
                game: row.cardGame,
                printingID: canonicalKey,
                variantID: row.variantID,
                treatmentIDs: finalTreatmentIDs,
                in: context
            )
        }

        try LocalArtworkOverrideRekeyer.rekey(
            from: oldKey,
            to: canonicalKey,
            in: context
        )
        row.collectionKey = canonicalKey
        if let inferredRawFinish {
            row.variantID = inferredRawFinish.id
            row.variantLabel = inferredRawFinish.label
        }
        if row.magicTreatmentIDsRaw.isEmpty {
            row.magicTreatmentIDsRaw = finalTreatmentIDs
        }
        if !finalTreatmentQualifiers.isEmpty {
            row.magicTreatmentQualifiers = finalTreatmentQualifiers
        }
        for (activity, snapshotData) in activityRewrites {
            activity.collectionKey = canonicalKey
            activity.variantID = row.variantID
            activity.variantLabel = row.variantLabel
            if activity.magicTreatmentIDsRaw.isEmpty {
                activity.magicTreatmentIDsRaw = finalTreatmentIDs
            }
            var activityQualifiers = activity.magicTreatmentQualifiers
            for (key, value) in finalTreatmentQualifiers where activityQualifiers[key] == nil {
                activityQualifiers[key] = value
            }
            if activityQualifiers != activity.magicTreatmentQualifiers {
                activity.magicTreatmentQualifiersJSON =
                    MagicTreatmentKeyCodec.encodeQualifiers(activityQualifiers)
            }
            if activity.magicContentKindRaw == MagicContentKind.regular.rawValue,
               row.magicContentKindRaw != MagicContentKind.regular.rawValue {
                activity.magicContentKindRaw = row.magicContentKindRaw
            }
            if let snapshotData {
                activity.removalSnapshotData = snapshotData
            }
        }
        for event in oldEvents where oldKey != canonicalKey {
            // This is an ownership-identity repair only. Keeping the old
            // priceStorageKey preserves the historical observation; the
            // repaired card reads through it until an exact treatment refresh
            // writes the canonical price key.
            event.collectionKey = canonicalKey
        }
    }

    private func activity(id: UUID) throws -> CollectionActivity {
        let descriptor = FetchDescriptor<CollectionActivity>(
            predicate: #Predicate { $0.id == id }
        )
        let matches = try context.fetch(descriptor)
        guard matches.count == 1, let match = matches.first else {
            throw CollectionStoreError.missingActivity(id)
        }
        return match
    }

    /// Checks a complete lineage before any collection or activity mutation is
    /// staged. Corrections must have both legs and an operation may not already
    /// have an inverse.
    private func preflightLineage(
        _ operationIDs: [UUID],
        expectedCollectionKey: String? = nil,
        expectedQuantity: Int? = nil
    ) throws -> [(UUID, [InventoryEvent])] {
        var eventsByOperationID: [UUID: [InventoryEvent]] = [:]
        var reversedEventIDs: Set<UUID> = []
        for operationID in operationIDs {
            let events = try ledger.events(forOperationID: operationID)
            for event in events {
                let reversals = try ledger.reversalEvents(forEventID: event.eventID)
                if !reversals.isEmpty {
                    reversedEventIDs.insert(event.eventID)
                }
            }
            eventsByOperationID[operationID] = events
        }

        return try Self.validateLineage(
            operationIDs,
            eventsByOperationID: eventsByOperationID,
            reversedEventIDs: reversedEventIDs,
            expectedCollectionKey: expectedCollectionKey,
            expectedQuantity: expectedQuantity
        )
    }

    private static func validateLineage(
        _ operationIDs: [UUID],
        eventsByOperationID: [UUID: [InventoryEvent]],
        reversedEventIDs: Set<UUID>,
        expectedCollectionKey: String? = nil,
        expectedQuantity: Int? = nil
    ) throws -> [(UUID, [InventoryEvent])] {
        guard !operationIDs.isEmpty, Set(operationIDs).count == operationIDs.count else {
            throw CollectionStoreError.invalidLedgerOperation(UUID())
        }

        let lineage = try operationIDs.map { operationID in
            guard let events = eventsByOperationID[operationID], !events.isEmpty else {
                throw CollectionStoreError.missingLedgerOperation(operationID)
            }
            guard events.allSatisfy({ $0.kind != .initialBalance }) else {
                throw CollectionStoreError.invalidLedgerOperation(operationID)
            }

            let correctionLegs = Set(events.compactMap { $0.leg })
            if events.contains(where: { $0.kind == .correction }) {
                guard events.count == 2,
                      events.allSatisfy({ $0.kind == .correction }),
                      correctionLegs == Set([.from, .to]) else {
                    throw CollectionStoreError.invalidLedgerOperation(operationID)
                }
            } else {
                guard events.count == 1, correctionLegs.isEmpty else {
                    throw CollectionStoreError.invalidLedgerOperation(operationID)
                }
            }

            for event in events {
                guard !reversedEventIDs.contains(event.eventID) else {
                    throw CollectionStoreError.ledgerConflict(
                        "\(operationID.uuidString) was already reversed"
                    )
                }
            }
            return (operationID, events)
        }

        if let expectedCollectionKey, let expectedQuantity {
            guard expectedQuantity > 0 else {
                throw CollectionStoreError.invalidLedgerOperation(UUID())
            }
            let net = try lineage.reduce(into: [String: Int]()) { result, item in
                for event in item.1 {
                    let sum = result[event.collectionKey, default: 0].addingReportingOverflow(event.deltaQuantity)
                    guard !sum.overflow else {
                        throw CollectionStoreError.invalidLedgerOperation(item.0)
                    }
                    result[event.collectionKey] = sum.partialValue
                }
            }
            guard net[expectedCollectionKey, default: 0] == expectedQuantity,
                  net.allSatisfy({ key, quantity in
                      key == expectedCollectionKey ? quantity == expectedQuantity : quantity == 0
                  }) else {
                throw CollectionStoreError.invalidLedgerOperation(UUID())
            }
        }

        return lineage
    }

    /// Read-only form of the mutation preflight for history controls. Views can
    /// use the exact same validation without reaching into the private write
    /// path or duplicating its reversal checks.
    func hasValidLineage(
        _ operationIDs: [UUID],
        for collectionKey: String,
        quantity: Int
    ) -> Bool {
        (try? preflightLineage(
            operationIDs,
            expectedCollectionKey: collectionKey,
            expectedQuantity: quantity
        )) != nil
    }

    /// Bulk, read-only equivalent used by history rows. It intentionally shares
    /// the same pure validator as the write preflight so disabled actions cannot
    /// drift from the checks a mutation will enforce.
    static func hasValidLineage(
        _ operationIDs: [UUID],
        for collectionKey: String,
        quantity: Int,
        using index: LineageIndex
    ) -> Bool {
        (try? validateLineage(
            operationIDs,
            eventsByOperationID: index.eventsByOperationID,
            reversedEventIDs: index.reversedEventIDs,
            expectedCollectionKey: collectionKey,
            expectedQuantity: quantity
        )) != nil
    }

    /// Removal activities point at their disposal operation, whose sign is the
    /// inverse of an acquisition lineage. Keep this check beside the store's
    /// restore preflight so the disabled reason in the history UI is truthful.
    func hasValidRemovalLineage(_ activity: CollectionActivity) -> Bool {
        guard activity.kind == .removed,
              let data = activity.removalSnapshotData,
              let snapshot = try? JSONDecoder().decode(RemovedCardSnapshot.self, from: data),
              snapshot.collectionKey == activity.collectionKey,
              snapshot.quantity > 0,
              let operationID = snapshot.operationID,
              activity.ledgerOperationIDs == [operationID] else {
            return false
        }

        guard let lineage = try? preflightLineage([operationID]),
              lineage.count == 1,
              lineage[0].1.count == 1 else {
            return false
        }
        let event = lineage[0].1[0]
        return event.kind == .dispose
            && event.collectionKey == activity.collectionKey
            && event.deltaQuantity == -snapshot.quantity
    }

    static func hasValidRemovalLineage(
        _ activity: CollectionActivity,
        using index: LineageIndex
    ) -> Bool {
        guard activity.kind == .removed,
              let data = activity.removalSnapshotData,
              let snapshot = try? JSONDecoder().decode(RemovedCardSnapshot.self, from: data),
              snapshot.collectionKey == activity.collectionKey,
              snapshot.quantity > 0,
              let operationID = snapshot.operationID,
              activity.ledgerOperationIDs == [operationID] else {
            return false
        }

        guard let lineage = try? validateLineage(
            [operationID],
            eventsByOperationID: index.eventsByOperationID,
            reversedEventIDs: index.reversedEventIDs
        ),
        lineage.count == 1,
        lineage[0].1.count == 1 else {
            return false
        }
        let event = lineage[0].1[0]
        return event.kind == .dispose
            && event.collectionKey == activity.collectionKey
            && event.deltaQuantity == -snapshot.quantity
    }

    private func reverseLineage(
        _ lineage: [(UUID, [InventoryEvent])],
        at date: Date = .now
    ) throws -> [UUID] {
        var inverseOperationIDs: [UUID] = []
        for (operationID, events) in lineage.reversed() {
            let inverseOperationID = UUID()
            let outcomes = try ledger.reverseOperation(
                operationID,
                at: date,
                inverseOperationID: inverseOperationID
            )
            guard outcomes.count == events.count else {
                throw CollectionStoreError.missingLedgerOperation(operationID)
            }
            for outcome in outcomes {
                switch outcome {
                case .appended:
                    break
                case .duplicate:
                    throw CollectionStoreError.ledgerConflict(
                        "\(operationID.uuidString) inverse already exists"
                    )
                case let .conflict(defect):
                    throw CollectionStoreError.ledgerConflict(defect.detail)
                case let .unreadableStore(defect):
                    throw CollectionStoreError.ledgerConflict(defect.detail)
                }
            }
            inverseOperationIDs.append(inverseOperationID)
        }
        return inverseOperationIDs
    }

    private func requireAppended(_ outcome: InventoryLedger.WriteOutcome) throws {
        switch outcome {
        case .appended:
            break
        case .duplicate:
            throw CollectionStoreError.ledgerConflict("ledger operation already exists")
        case let .conflict(defect):
            throw CollectionStoreError.ledgerConflict(defect.detail)
        case let .unreadableStore(defect):
            throw CollectionStoreError.ledgerConflict(defect.detail)
        }
    }

    /// Changes a position's quantity while recording the matching ownership
    /// event in the same persistence transaction.
    @discardableResult
    func setQuantity(_ newQuantity: Int, for card: CollectedCard) throws -> Int {
        guard let current = try self.card(
            forAnyKey: card.collectionKey,
            magicTreatmentIDsRaw: card.magicTreatmentIDsRaw
        ) else {
            throw CollectionStoreError.missingDestinationRow(card.collectionKey)
        }
        return try setQuantity(
            newQuantity,
            forCollectionKey: card.collectionKey,
            magicTreatmentIDsRaw: card.magicTreatmentIDsRaw,
            expectedCurrent: current.quantity
        )
    }

    /// Compare-and-set quantity update. The expected value is the quantity the
    /// user actually saw; a newer row is left untouched until they review it.
    @discardableResult
    func setQuantity(
        _ newQuantity: Int,
        forCollectionKey collectionKey: String,
        magicTreatmentIDsRaw: [String] = [],
        expectedCurrent: Int
    ) throws -> Int {
        guard newQuantity >= 0 else {
            throw CollectionStoreError.quantityOutOfRange("quantity cannot be negative")
        }
        if newQuantity == 0 {
            _ = try remove(collectionKey: collectionKey, magicTreatmentIDsRaw: magicTreatmentIDsRaw,
                           expectedCurrent: expectedCurrent)
            return 0
        }
        guard newQuantity <= CollectionQuantityLimits.maximum else {
            throw CollectionStoreError.quantityOutOfRange(
                "quantity exceeds \(CollectionQuantityLimits.maximum)"
            )
        }

        do {
            guard let target = try self.card(
                forAnyKey: collectionKey,
                magicTreatmentIDsRaw: magicTreatmentIDsRaw
            ) else {
                throw CollectionStoreError.missingDestinationRow(collectionKey)
            }
            guard target.quantity == expectedCurrent else {
                throw CollectionStoreError.staleQuantity
            }
            if newQuantity <= target.quantity { try requireMaintainableGame(target.cardGame) }
            else { try requireWritableGame(target.cardGame) }
            guard target.allowsQuantityAggregation || newQuantity <= target.quantity else {
                throw CollectionStoreError.quantityOutOfRange(
                    "a certified slab represents one physical item"
                )
            }
            let delta = newQuantity - target.quantity
            guard delta != 0 else { return target.quantity }
            let operationID = UUID()
            try requireAppended(
                ledger.record(
                    target,
                    kind: .quantityAdjust,
                    source: .correction,
                    deltaQuantity: delta,
                    operationID: operationID
                )
            )
            _ = try appendActivity(
                target,
                source: .correction,
                kind: .quantityAdjusted,
                deltaQuantity: delta,
                ledgerOperationIDs: [operationID]
            )
            target.quantity = newQuantity
            try commit()
            return target.quantity
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Repairs only persisted quantity mismatches. The caller must have already
    /// established that the active defect set contains only collection/ledger
    /// quantity mismatches; activity-projection disagreements are diagnostic
    /// only because this repair cannot reconstruct their missing history.
    /// This method repeats that guard so it is safe to call outside the view as
    /// well.
    static func repairQuantityMismatches(
        _ defects: [LedgerIntegrityDefect],
        in context: ModelContext
    ) throws {
        guard !defects.isEmpty,
              defects.allSatisfy({ $0.reason == .quantityMismatch && $0.canRepairQuantity }) else {
            throw CollectionStoreError.ledgerConflict(
                "quantity repair is not valid for the active defect set"
            )
        }

        do {
            let collectionStore = CollectionStore(context: context)
            let ledger = InventoryLedger(context: context)
            let cards = try context.fetch(FetchDescriptor<CollectedCard>())
            let projection = LogicalCollection.project(cards: cards, ledger: ledger)
            let reading = ledger.read()
            let events = reading.events
            let collectionKeyAliases = LogicalCollection.readThroughAliases(
                projection: projection,
                eventKeys: Set(events.map(\.collectionKey))
            )
            let normalizedEvents = events.map { event -> LedgerEntry in
                var entry = PortfolioEngine.entry(from: event)
                entry.collectionKey = collectionKeyAliases[entry.collectionKey] ?? entry.collectionKey
                return entry
            }
            let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
            let activityDefects = CollectionActivity.integrityDefects(
                activities: activities,
                events: events,
                collectionKeyAliases: collectionKeyAliases
            )
            let activeDefects = reading.defects
                + projection.defects
                + PortfolioEngine.reconcile(
                    projection: projection,
                    events: normalizedEvents
                )
                + activityDefects
            let requestedKeys = Set(
                defects.map { collectionKeyAliases[$0.collectionKey] ?? $0.collectionKey }
            )
            guard !activeDefects.isEmpty,
                  activeDefects.allSatisfy({ $0.reason == .quantityMismatch && $0.canRepairQuantity }),
                  Set(activeDefects.map { $0.collectionKey }) == requestedKeys else {
                throw CollectionStoreError.ledgerConflict(
                    "active integrity defects changed; quantity repair was not applied"
                )
            }
            let ledgerQuantities = events.reduce(into: [String: Int]()) { quantities, event in
                let key = collectionKeyAliases[event.collectionKey] ?? event.collectionKey
                quantities[key, default: 0] += event.deltaQuantity
            }
            let eventPriceKeys = Dictionary(
                grouping: events,
                by: { collectionKeyAliases[$0.collectionKey] ?? $0.collectionKey }
            )
                .compactMapValues { events in
                    events.map { $0.priceStorageKey }.first(where: { !$0.isEmpty })
                }
            let keys = requestedKeys

            for key in keys {
                let collectionQuantity = projection.quantities[key] ?? 0
                let ledgerQuantity = ledgerQuantities[key] ?? 0
                let delta = collectionQuantity - ledgerQuantity
                guard delta != 0 else {
                    throw CollectionStoreError.staleQuantityDefect(key)
                }

                let priceKey = projection.byKey[key]?.priceStorageKey
                    ?? eventPriceKeys[key] ?? key
                guard let card = projection.byKey[key]?.representative else {
                    throw CollectionStoreError.missingDestinationRow(key)
                }
                try collectionStore.requireWritableGame(card.cardGame)
                let operationID = UUID()
                let outcome = ledger.record(
                    collectionKey: key,
                    priceStorageKey: priceKey,
                    valuation: ledger.valuation(forPriceKey: priceKey),
                    kind: .quantityAdjust,
                    source: .correction,
                    deltaQuantity: delta,
                    operationID: operationID
                )
                switch outcome {
                case .appended:
                    _ = try collectionStore.appendActivity(
                        card,
                        source: .correction,
                        kind: .quantityAdjusted,
                        deltaQuantity: delta,
                        ledgerOperationIDs: [operationID]
                    )
                case .duplicate:
                    throw CollectionStoreError.ledgerConflict(
                        "quantity repair operation unexpectedly duplicated"
                    )
                case let .conflict(defect):
                    throw CollectionStoreError.ledgerConflict(defect.detail)
                case let .unreadableStore(defect):
                    throw CollectionStoreError.ledgerConflict(defect.detail)
                }
            }
            try collectionStore.commit()
            collectionStore.invalidateIdentityAliasCache()
        } catch {
            context.rollback()
            throw error
        }
    }

    // MARK: - Graded and sealed
    //
    // Both go through their own namespaced key rather than the raw card's, so a
    // slab or a booster box can never share a row, a quantity or a price record
    // with the raw copy of the same printing.

    /// Add one graded slab.
    ///
    /// A slab with a certificate number is one specific physical object and
    /// never stacks — two PSA 10s of the same card are two rows. Without a
    /// certificate they are indistinguishable to the app, so identical grades
    /// aggregate the way raw copies do.
    @discardableResult
    func addGraded(
        underlying card: IdentifiedCard,
        variant: GradedVariant,
        certificationNumber: String?,
        setReleaseOrder: Int? = nil,
        pokemonPrintRun: PokemonPrintRun? = nil,
        identityResolution: IdentityResolution = .catalogSelected,
        resolved: ResolvedVariant = ResolvedVariant(
            variant: nil,
            resolution: .userConfirmed
        ),
        source: CollectionActivitySource = .gradedCatalog,
        shouldContinue: StorageGenerationContinuation? = nil
    ) throws -> CollectionMutation {
        do {
            try requireWritableGame(card.game)
            let magicTreatments = card.unambiguousMagicTreatments
            let magicTreatmentQualifiers = card.variantEvidence.catalogVariants.count == 1
                ? card.magicTreatmentQualifiers(for: card.variantEvidence.catalogVariants[0])
                : [:]
            let key = CollectedCard.gradedCollectionKey(
                game: card.game,
                underlyingPrintingID: card.providerID,
                variantUUID: variant.id,
                certificationNumber: certificationNumber,
                pokemonPrintRun: pokemonPrintRun,
                magicTreatments: magicTreatments
            )
            let treatmentIDs = MagicTreatmentKeyCodec.storedIDs(from: magicTreatments)

            if let certificationNumber,
               let existing = try certifiedGradedCard(
                   underlyingProviderID: card.providerID,
                   company: variant.company,
                   grade: variant.grade,
                   certificationNumber: certificationNumber,
                   treatmentIDs: treatmentIDs
               ) {
                var owner = existing
                if let boundVariantID = owner.justTCGVariantID,
                   boundVariantID != variant.id {
                    throw CollectionStoreError.ledgerConflict(
                        "certificate \(certificationNumber) is bound to a different market variant"
                    )
                }
                if owner.justTCGVariantID == nil {
                    owner = try rekey(
                        owner,
                        to: key,
                        magicTreatmentIDsRaw: treatmentIDs,
                        magicTreatmentQualifiers: magicTreatmentQualifiers
                    )
                    try PriceIdentityLineageMigration.promoteUnboundPriceIdentity(
                        for: owner,
                        toMarketVariantID: variant.id,
                        apiVersion: JustTCGV2GradedClient.apiVersion,
                        in: context
                    )
                    owner.justTCGVariantID = variant.id
                    owner.justTCGCardID = variant.cardID
                    owner.justTCGAPIVersion = JustTCGV2GradedClient.apiVersion
                }
                if owner.variantID == nil, resolved.variant != nil {
                    try updateGradedVariantIdentity(
                        on: owner,
                        to: resolved.variant,
                        resolution: resolved.resolution
                    )
                }
                if owner.pokemonPrintRunRaw == nil {
                    owner.pokemonPrintRunRaw = pokemonPrintRun?.rawValue
                }
                markLiveMagicTreatmentMigrationComplete(for: card, on: owner)
                storeGradedQuote(variant, for: owner)
                try commit(shouldContinue: shouldContinue)
                return CollectionMutation(
                    collectionKey: owner.collectionKey,
                    activityID: nil,
                    didInsert: false,
                    wasDuplicate: true
                )
            }

            if certificationNumber == nil,
               let existing = try certlessGradedCard(
                   forKey: key,
                   legacyKey: CollectedCard.gradedCollectionKey(
                       game: card.game,
                       underlyingPrintingID: card.providerID,
                       variantUUID: variant.id,
                       magicTreatments: magicTreatments
                   ),
                   pokemonPrintRun: pokemonPrintRun,
                   treatmentIDs: treatmentIDs
               ) {
            existing.quantity = try CollectionQuantityLimits.checkedAdd(existing.quantity, 1)
            existing.dateAdded = .now
            if existing.magicTreatmentQualifiersJSON == nil {
                existing.magicTreatmentQualifiers = magicTreatmentQualifiers
            }
            if existing.magicContentKind == .regular {
                existing.magicContentKindRaw = card.magicContentKind.rawValue
            }
            if existing.variantID == nil, resolved.variant != nil {
                try updateGradedVariantIdentity(
                    on: existing,
                    to: resolved.variant,
                    resolution: resolved.resolution
                )
            }
            markLiveMagicTreatmentMigrationComplete(for: card, on: existing)
            storeGradedQuote(variant, for: existing)
            let operationID = UUID()
            try requireAppended(
                ledger.record(
                    existing,
                    kind: inventoryKind(for: source),
                    source: source,
                    deltaQuantity: 1,
                    operationID: operationID
                )
            )
            let activity = try appendActivity(
                existing,
                source: source,
                kind: .added,
                deltaQuantity: 1,
                ledgerOperationIDs: [operationID]
            )
            try commit(shouldContinue: shouldContinue)
            return CollectionMutation(
                collectionKey: existing.collectionKey,
                activityID: activity.id,
                didInsert: false,
                ledgerOperationIDs: [operationID]
            )
        }

            let row = CollectedCard(
            collectionKey: key,
            game: card.game,
            providerID: key,
            name: card.name,
            setName: card.setName,
            setCode: card.setCode,
            cardNumber: card.cardNumber,
            rarity: card.rarity,
            imageURL: imageURL(for: card),
            thumbnailURL: card.thumbnailImageURL?.absoluteString,
            // A slab has no raw finish. `PhysicalVariant` stays raw-only, and the
            // grade lives in its own fields.
            variant: resolved.variant,
            variantResolution: resolved.resolution,
            identityResolution: identityResolution,
            setReleaseOrder: setReleaseOrder ?? card.setReleaseOrder,
            magicTreatments: magicTreatments,
            magicTreatmentQualifiers: magicTreatmentQualifiers,
            magicContentKind: card.magicContentKind
        )
        row.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        row.justTCGVariantID = variant.id
        // Both handles. Without the card handle a refresh has no way back to
        // this slab: graded variants live only in v2, and v2 finds a card by
        // set and name rather than by the catalog id the row already had.
        row.justTCGCardID = variant.cardID
        row.justTCGAPIVersion = JustTCGV2GradedClient.apiVersion
        row.gradingCompanyRaw = variant.company.rawValue
        row.gradeRaw = variant.grade.value
        row.gradeLabel = variant.grade.label
        row.gradingQualifier = variant.grade.qualifier
        row.certificationNumber = certificationNumber
        row.pokemonPrintRunRaw = pokemonPrintRun?.rawValue
        row.catalogProviderID = card.providerID
        markLiveMagicTreatmentMigrationComplete(for: card, on: row)
        context.insert(row)
        storeGradedQuote(variant, for: row)
        let operationID = UUID()
        try requireAppended(
            ledger.record(
                row,
                kind: inventoryKind(for: source),
                source: source,
                deltaQuantity: 1,
                operationID: operationID
            )
        )
        let activity = try appendActivity(
            row,
            source: source,
            kind: .added,
            deltaQuantity: 1,
            ledgerOperationIDs: [operationID]
        )
        try commit(shouldContinue: shouldContinue)
            return CollectionMutation(
                collectionKey: key,
                activityID: activity.id,
                didInsert: true,
                ledgerOperationIDs: [operationID]
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Add a slab whose label is trusted but whose vendor variant has not yet
    /// been bound. The row is still a complete graded object; a later refresh
    /// may attach the vendor handles without changing its ownership identity.
    @discardableResult
    func addScannedGraded(
        underlying card: IdentifiedCard,
        company: GradingCompany,
        grade: CardGrade,
        certificationNumber: String?,
        setReleaseOrder: Int? = nil,
        pokemonPrintRun: PokemonPrintRun? = nil,
        identityResolution: IdentityResolution = .catalogSelected,
        resolved: ResolvedVariant = ResolvedVariant(
            variant: nil,
            resolution: .userConfirmed
        ),
        source: CollectionActivitySource = .scan,
        savesChanges: Bool = true
    ) throws -> CollectionMutation {
        do {
            try requireWritableGame(card.game)
            let magicTreatments = card.unambiguousMagicTreatments
            let magicTreatmentQualifiers = card.variantEvidence.catalogVariants.count == 1
                ? card.magicTreatmentQualifiers(for: card.variantEvidence.catalogVariants[0])
                : [:]
            let keyBase = CollectedCard.scannedGradedCollectionKey(
                game: card.game,
                underlyingPrintingID: card.providerID,
                company: company,
                grade: grade,
                certificationNumber: certificationNumber,
                pokemonPrintRun: pokemonPrintRun
            )
            var key = MagicTreatmentKeyCodec.appendCollectionSuffix(
                to: keyBase, treatments: magicTreatments
            )
            let treatmentIDs = MagicTreatmentKeyCodec.storedIDs(from: magicTreatments)

            if let certificationNumber,
               let existing = try certifiedGradedCard(
                   underlyingProviderID: card.providerID,
                   company: company,
                   grade: grade,
                   certificationNumber: certificationNumber,
                   treatmentIDs: treatmentIDs
               ) {
                // Refine the complete physical identity before validating its
                // quote. The certificate still represents just one owned slab.
                let refinesFinish = existing.variantID == nil && resolved.variant != nil
                let refinesRun = existing.pokemonPrintRunRaw == nil && pokemonPrintRun != nil
                if refinesRun {
                    existing.pokemonPrintRunRaw = pokemonPrintRun?.rawValue
                }
                if refinesFinish || refinesRun {
                    try updateGradedVariantIdentity(
                        on: existing,
                        to: refinesFinish ? resolved.variant : existing.variant,
                        resolution: refinesFinish ? resolved.resolution : (existing.variantResolution ?? .userConfirmed),
                        revalidateBinding: true
                    )
                }
                markLiveMagicTreatmentMigrationComplete(for: card, on: existing)
                try commit(savesChanges: savesChanges)
                return CollectionMutation(
                    collectionKey: existing.collectionKey,
                    activityID: nil,
                    didInsert: false,
                    wasDuplicate: true,
                    gradedIdentityToResolve: (refinesFinish || refinesRun) && existing.justTCGVariantID == nil
                        ? GradedRescanPriceIdentity(finish: existing.variant, printRun: existing.pokemonPrintRun) : nil
                )
            }

            if certificationNumber == nil,
               let existing = try certlessScannedGradedCard(
                   game: card.game,
                   underlyingProviderID: card.providerID,
                   company: company,
                   grade: grade,
                   variantID: resolved.variant?.id,
                   pokemonPrintRun: pokemonPrintRun,
                   treatmentIDs: treatmentIDs
               ) {
                existing.quantity = try CollectionQuantityLimits.checkedAdd(existing.quantity, 1)
                existing.dateAdded = .now
                if existing.magicTreatmentQualifiersJSON == nil {
                    existing.magicTreatmentQualifiers = magicTreatmentQualifiers
                }
                markLiveMagicTreatmentMigrationComplete(for: card, on: existing)
                let operationID = UUID()
                try requireAppended(
                    ledger.record(
                        existing,
                        kind: inventoryKind(for: source),
                        source: source,
                        deltaQuantity: 1,
                        operationID: operationID
                    )
                )
                let activity = try appendActivity(
                    existing,
                    source: source,
                    kind: .added,
                    deltaQuantity: 1,
                    ledgerOperationIDs: [operationID]
                )
                try commit(savesChanges: savesChanges)
                return CollectionMutation(
                    collectionKey: existing.collectionKey,
                    activityID: activity.id,
                    didInsert: false,
                    ledgerOperationIDs: [operationID]
                )
            }

            // Corrections keep ownership keys stable. An incompatible finish
            // may therefore occupy the old key; give this holding its own key
            // without rekeying the existing row or guessing its past quantity.
            if certificationNumber == nil,
               try uniqueCard(forAnyKey: key, magicTreatmentIDsRaw: treatmentIDs) != nil {
                key = MagicTreatmentKeyCodec.appendCollectionSuffix(
                    to: "\(keyBase):holding:\(UUID().uuidString)",
                    treatments: magicTreatments
                )
            }

            let row = CollectedCard(
                collectionKey: key,
                game: card.game,
                providerID: key,
                name: card.name,
                setName: card.setName,
                setCode: card.setCode,
                cardNumber: card.cardNumber,
                rarity: card.rarity,
                imageURL: imageURL(for: card),
                thumbnailURL: card.thumbnailImageURL?.absoluteString,
                variant: resolved.variant,
                variantResolution: resolved.resolution,
                identityResolution: identityResolution,
                setReleaseOrder: setReleaseOrder ?? card.setReleaseOrder,
                magicTreatments: magicTreatments,
                magicTreatmentQualifiers: magicTreatmentQualifiers,
                magicContentKind: card.magicContentKind
            )
            row.itemKindRaw = CollectionItemKind.gradedCard.rawValue
            row.gradingCompanyRaw = company.rawValue
            row.gradeRaw = grade.value
            row.gradeLabel = grade.label
            row.gradingQualifier = grade.qualifier
            row.certificationNumber = certificationNumber
            row.pokemonPrintRunRaw = pokemonPrintRun?.rawValue
            row.catalogProviderID = card.providerID
            markLiveMagicTreatmentMigrationComplete(for: card, on: row)
            context.insert(row)

            let operationID = UUID()
            try requireAppended(
                ledger.record(
                    row,
                    kind: inventoryKind(for: source),
                    source: source,
                    deltaQuantity: 1,
                    operationID: operationID
                )
            )
            let activity = try appendActivity(
                row,
                source: source,
                kind: .added,
                deltaQuantity: 1,
                ledgerOperationIDs: [operationID]
            )
            try commit(savesChanges: savesChanges)
            return CollectionMutation(
                collectionKey: key,
                activityID: activity.id,
                didInsert: true,
                ledgerOperationIDs: [operationID]
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Refines the certificate on the exact scanner acquisition that produced
    /// a certless graded row. When that row also represents other certless
    /// copies, move only this encounter's ledger-backed unit to the certified
    /// key. This keeps certificate discovery from creating a second collection
    /// entry for the same continuously tracked slab.
    @discardableResult
    func recordGradedCertificationRefinement(
        underlying card: IdentifiedCard,
        previous mutation: CollectionMutation,
        company: GradingCompany,
        grade: CardGrade,
        certificationNumber: String
    ) throws -> CollectionMutation? {
        guard !certificationNumber.isEmpty,
              let activityID = mutation.activityID else { return nil }

        do {
            guard let previous = try self.card(forAnyKey: mutation.collectionKey) else {
                return nil
            }
            let previousKey = previous.collectionKey
            guard previous.itemKind == .gradedCard,
                  previous.certificationNumber == nil,
                  previous.gradingCompany == company,
                  previous.cardGrade == grade else { return nil }

            let activityToRetarget = try activity(id: activityID)
            guard activityToRetarget.collectionKey == previousKey,
                  activityToRetarget.kind.hasQuantityClaim,
                  activityToRetarget.signedQuantity > 0,
                  activityToRetarget.remainingQuantity == 1,
                  activityToRetarget.ledgerOperationIDs == mutation.ledgerOperationIDs,
                  previous.quantity >= 1 else {
                throw CollectionStoreError.invalidActivity(activityID)
            }
            let operationIDs = activityToRetarget.ledgerOperationIDs
            _ = try preflightLineage(
                operationIDs,
                expectedCollectionKey: previousKey,
                expectedQuantity: 1
            )

            let treatments = previous.magicTreatments
            let destinationKey: String
            if let marketVariantID = previous.justTCGVariantID {
                destinationKey = CollectedCard.gradedCollectionKey(
                    game: previous.cardGame,
                    underlyingPrintingID: card.providerID,
                    variantUUID: marketVariantID,
                    certificationNumber: certificationNumber,
                    pokemonPrintRun: previous.pokemonPrintRun,
                    magicTreatments: treatments
                )
            } else {
                destinationKey = CollectedCard.scannedGradedCollectionKey(
                    game: previous.cardGame,
                    underlyingPrintingID: card.providerID,
                    company: company,
                    grade: grade,
                    certificationNumber: certificationNumber,
                    pokemonPrintRun: previous.pokemonPrintRun,
                    magicTreatments: treatments
                )
            }

            let existingDestination = try certifiedGradedCard(
                underlyingProviderID: card.providerID,
                company: company,
                grade: grade,
                certificationNumber: certificationNumber,
                treatmentIDs: MagicTreatmentKeyCodec.storedIDs(from: treatments)
            )
            let rowsAtDestination = try cards(forKey: destinationKey)
            if existingDestination == nil, !rowsAtDestination.isEmpty {
                throw CollectionStoreError.ledgerConflict(
                    "graded certification destination is occupied by a different slab"
                )
            }
            guard existingDestination == nil else {
                // The certificate already names a stored physical slab. Undo
                // only this just-added certless acquisition instead of
                // inflating the certified slab's quantity.
                let lineage = try preflightLineage(
                    operationIDs,
                    expectedCollectionKey: previousKey,
                    expectedQuantity: 1
                )
                let inverseOperationIDs = try reverseLineage(lineage)
                try LocalArtworkOverrideRekeyer.rekey(
                    from: previousKey,
                    to: destinationKey,
                    preservingSource: previous.quantity > 1,
                    destinationPolicy: .preserveExisting,
                    in: context
                )
                activityToRetarget.resolvedQuantity += 1
                _ = try appendActivity(
                    previous,
                    source: activityToRetarget.source,
                    kind: .undone,
                    deltaQuantity: -1,
                    ledgerOperationIDs: inverseOperationIDs
                )
                if previous.quantity == 1 {
                    context.delete(previous)
                } else {
                    previous.quantity -= 1
                }
                try commit()
                return CollectionMutation(
                    collectionKey: destinationKey,
                    activityID: nil,
                    didInsert: false,
                    wasDuplicate: true
                )
            }

            let previousPriceStorageKey = ledger.priceStorageKey(for: previous)
            try LocalArtworkOverrideRekeyer.rekey(
                from: previousKey,
                to: destinationKey,
                preservingSource: previous.quantity > 1,
                destinationPolicy: .preserveExisting,
                in: context
            )
            if previous.quantity == 1 {
                context.delete(previous)
            } else {
                previous.quantity -= 1
            }

            let certified = CollectedCard(
                collectionKey: destinationKey,
                game: previous.cardGame,
                providerID: destinationKey,
                name: previous.name,
                setName: previous.setName,
                setCode: previous.setCode,
                cardNumber: previous.cardNumber,
                rarity: previous.rarity,
                imageURL: previous.imageURL,
                thumbnailURL: previous.thumbnailURL,
                variant: previous.variant,
                variantResolution: previous.variantResolution ?? .catalogSilent,
                identityResolution: previous.identityResolution ?? .printedIdentifier,
                setReleaseOrder: previous.setReleaseOrder,
                quantity: 1,
                magicTreatments: treatments,
                magicTreatmentQualifiers: previous.magicTreatmentQualifiers,
                magicContentKind: previous.magicContentKind
            )
            certified.catalogProviderID = previous.catalogProviderID ?? card.providerID
            certified.userArtworkFilename = previous.userArtworkFilename
            certified.pokemonPrintRunRaw = previous.pokemonPrintRunRaw
            certified.tcgplayerURL = previous.tcgplayerURL
            certified.tcgplayerProductID = previous.tcgplayerProductID
            certified.tcgplayerSKUID = previous.tcgplayerSKUID
            certified.catalogMetadataCheckedAt = previous.catalogMetadataCheckedAt
            certified.catalogMetadataVersion = previous.catalogMetadataVersion
            certified.justTCGCardID = previous.justTCGCardID
            certified.justTCGVariantID = previous.justTCGVariantID
            certified.justTCGAPIVersion = previous.justTCGAPIVersion
            certified.itemKindRaw = CollectionItemKind.gradedCard.rawValue
            certified.gradingCompanyRaw = company.rawValue
            certified.gradeRaw = grade.value
            certified.gradeLabel = grade.label
            certified.gradingQualifier = grade.qualifier
            certified.certificationNumber = certificationNumber
            certified.marketRegionRaw = previous.marketRegionRaw
            certified.dateAdded = previous.dateAdded
            certified.magicTreatmentIDsRaw = previous.magicTreatmentIDsRaw
            certified.magicTreatmentQualifiersJSON = previous.magicTreatmentQualifiersJSON
            context.insert(certified)

            let correctionOperationID = UUID()
            let correction = ledger.recordCorrection(
                fromCollectionKey: previousKey,
                fromPriceStorageKey: previousPriceStorageKey,
                toCard: certified,
                source: .correction,
                quantity: 1,
                operationID: correctionOperationID
            )
            try requireAppended(correction.from)
            try requireAppended(correction.to)

            activityToRetarget.collectionKey = destinationKey
            activityToRetarget.name = certified.name
            activityToRetarget.setName = certified.setName
            activityToRetarget.setCode = certified.setCode
            activityToRetarget.cardNumber = certified.cardNumber
            activityToRetarget.variantID = certified.variantID
            activityToRetarget.variantLabel = certified.variantLabel
            activityToRetarget.magicTreatmentIDsRaw = certified.magicTreatmentIDsRaw
            activityToRetarget.magicTreatmentQualifiersJSON = certified.magicTreatmentQualifiersJSON
            activityToRetarget.magicContentKindRaw = certified.magicContentKindRaw
            activityToRetarget.pokemonPrintRunRaw = certified.pokemonPrintRunRaw
            activityToRetarget.correctedAt = .now
            activityToRetarget.ledgerOperationIDs = operationIDs + [correctionOperationID]
            _ = try appendActivity(
                certified,
                source: .correction,
                kind: .corrected,
                deltaQuantity: 0,
                ledgerOperationIDs: [correctionOperationID]
            )
            try commit()

            return CollectionMutation(
                collectionKey: destinationKey,
                activityID: activityToRetarget.id,
                didInsert: mutation.didInsert,
                ledgerOperationIDs: operationIDs + [correctionOperationID]
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Add one sealed product. These aggregate normally — three identical
    /// booster boxes are a quantity of three.
    @discardableResult
    func addSealed(
        _ product: SealedProductSummary,
        game: CardGame
    ) throws -> CollectionMutation {
        do {
            try requireWritableGame(game)
            let variantUUID = product.variantID ?? product.id
            let key = CollectedCard.sealedCollectionKey(
                game: game,
                productUUID: product.id,
                variantUUID: variantUUID
            )

            if let existing = try uniqueCard(forAnyKey: key) {
            existing.quantity = try CollectionQuantityLimits.checkedAdd(existing.quantity, 1)
            existing.dateAdded = .now
            if game == .magic {
                existing.magicTreatmentMigrationVersion = MagicTreatmentMigration.currentVersion
            }
            // Re-adding also heals rows saved before sealed artwork support.
            if existing.justTCGCardID == product.id,
               existing.justTCGVariantID == product.variantID {
                existing.catalogProviderID = product.id
            }
            if existing.imageURL == nil {
                existing.imageURL = product.imageURL?.absoluteString
            }
            if existing.justTCGVariantID == nil,
               let marketVariantID = product.variantID {
                try PriceIdentityLineageMigration.promoteUnboundPriceIdentity(
                    for: existing,
                    toMarketVariantID: marketVariantID,
                    apiVersion: JustTCGV1Client.apiVersion,
                    in: context
                )
                existing.justTCGCardID = product.id
                existing.justTCGVariantID = marketVariantID
                existing.justTCGAPIVersion = JustTCGV1Client.apiVersion
            }
            storeMarketPrice(
                product.marketPriceUSD,
                updatedAt: product.updatedAt,
                retrievedAt: product.retrievedAt,
                marketVariantID: product.variantID,
                for: existing
            )
            let operationID = UUID()
            try requireAppended(
                ledger.record(
                    existing,
                    kind: inventoryKind(for: .sealedCatalog),
                    source: .sealedCatalog,
                    deltaQuantity: 1,
                    operationID: operationID
                )
            )
            let activity = try appendActivity(
                existing,
                source: .sealedCatalog,
                kind: .added,
                deltaQuantity: 1,
                ledgerOperationIDs: [operationID]
            )
            try commit()
            return CollectionMutation(
                collectionKey: key,
                activityID: activity.id,
                didInsert: false,
                ledgerOperationIDs: [operationID]
            )
        }

            let row = CollectedCard(
            collectionKey: key,
            game: game,
            providerID: key,
            name: product.name,
            setName: product.setName ?? "",
            // Sealed products are not part of a printed set's numbering, so they
            // carry no set code and no collector number rather than a fabricated
            // one that would collide with real cards.
            setCode: "",
            cardNumber: "",
            rarity: nil,
            imageURL: product.imageURL?.absoluteString,
            thumbnailURL: nil,
            variant: nil,
            variantResolution: .userConfirmed,
            identityResolution: .catalogSelected
        )
        row.itemKindRaw = CollectionItemKind.sealedProduct.rawValue
        row.catalogProviderID = product.id
        row.justTCGCardID = product.id
        row.justTCGVariantID = product.variantID
        row.tcgplayerProductID = product.tcgplayerProductID
        row.justTCGAPIVersion = JustTCGV1Client.apiVersion
        if game == .magic {
            row.magicTreatmentMigrationVersion = MagicTreatmentMigration.currentVersion
        }
        context.insert(row)
        storeMarketPrice(
            product.marketPriceUSD,
            updatedAt: product.updatedAt,
            retrievedAt: product.retrievedAt,
            marketVariantID: product.variantID,
            for: row
        )
        let operationID = UUID()
        try requireAppended(
            ledger.record(
                row,
                kind: inventoryKind(for: .sealedCatalog),
                source: .sealedCatalog,
                deltaQuantity: 1,
                operationID: operationID
            )
        )
        let activity = try appendActivity(
            row,
            source: .sealedCatalog,
            kind: .added,
            deltaQuantity: 1,
            ledgerOperationIDs: [operationID]
        )
        try commit()
            return CollectionMutation(
                collectionKey: key,
                activityID: activity.id,
                didInsert: true,
                ledgerOperationIDs: [operationID]
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    private func imageURL(for card: IdentifiedCard) -> String? {
        card.storedImageURL
    }

    private func updateGradedVariantIdentity(
        on row: CollectedCard,
        to variant: PhysicalVariant?,
        resolution: VariantResolution,
        revalidateBinding: Bool = false,
        migratesPriceLineage: Bool = true
    ) throws {
        let oldPriceKey = row.priceKey
        let oldRecord = PriceStore(context: context).record(forKey: oldPriceKey)
        let compatibleBinding = variant.map { finish in
            GradedCardIdentity.matchesFinish(finish, printing: oldRecord?.gradedPrinting,
                printRun: row.pokemonPrintRun, isJapanese: ProductCatalogIdentity.game(for: row.cardGame,
                    catalogID: row.catalogProviderID ?? row.underlyingPrintingID) == .pokemonJapan,
                catalogID: row.catalogProviderID ?? row.underlyingPrintingID, verifiedProductID: row.tcgplayerProductID)
        } ?? false
        let changesKnownFinish = (row.variantID != variant?.id || revalidateBinding) && !compatibleBinding
        let printingID = changesKnownFinish ? row.collectionKey : row.priceStorageID
        let treatmentIDs = row.priceTreatmentIDs
        let newPriceKey = PriceRecord.key(
            game: row.cardGame,
            printingID: printingID,
            variantID: variant?.id,
            treatmentIDs: treatmentIDs
        )
        if oldPriceKey != newPriceKey {
            try PriceIdentityRewritePermit.requireForSerializedOwnershipWrite()
            if migratesPriceLineage {
                try PriceIdentityLineageMigration.migrate(
                    from: oldPriceKey, to: newPriceKey, game: row.cardGame,
                    printingID: printingID, variantID: variant?.id,
                    treatmentIDs: treatmentIDs, in: context)
            } else if compatibleBinding, let oldRecord,
                      let amount = oldRecord.effectiveUnitMarketPriceUSD,
                      let source = oldRecord.source, let fetchedAt = oldRecord.fetchedAt,
                      let listingID = oldRecord.sourceVariantID ?? row.justTCGVariantID {
                // The vendor instrument can price other slabs. Reuse a quote
                // only when its published finish agrees, retaining its date
                // and leaving the original quote and history in place.
                let prices = PriceStore(context: context)
                _ = prices.store(.price(.init(unitMarketPriceUSD: amount,
                    currencyCode: oldRecord.currencyCode, source: source,
                    sourceVariantID: listingID,
                    sourceUpdatedAt: oldRecord.sourceUpdatedAt, fetchedAt: fetchedAt)),
                    game: row.cardGame, printingID: printingID, variantID: variant?.id,
                    marketVariantID: row.justTCGVariantID, at: fetchedAt, treatmentIDs: treatmentIDs)
                if let record = prices.record(forKey: newPriceKey) {
                    if record.gradedPrinting == nil { record.gradedPrinting = oldRecord.gradedPrinting }
                    if record.canonicalMarketID == nil { record.canonicalMarketID = oldRecord.canonicalMarketID }
                    if record.marketRegionRaw == nil { record.marketRegionRaw = oldRecord.marketRegionRaw }
                    record.itemKindRaw = CollectionItemKind.gradedCard.rawValue
                }
            }
        }
        row.variantID = variant?.id
        row.variantLabel = variant?.label
        row.variantResolutionRaw = resolution.rawValue
        if changesKnownFinish {
            row.tcgplayerProductID = nil
            row.tcgplayerSKUID = nil
            row.tcgplayerURL = nil
            row.justTCGCardID = nil
            row.justTCGVariantID = nil
            let records = try context.fetch(FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.key == newPriceKey }))
            for record in records {
                _ = PriceObservationLog(context: context).recordInvalidation(instrumentKey: newPriceKey,
                    source: record.source ?? .justTCG)
                record.marketVariantID = nil
            }
            let caches = try context.fetch(FetchDescriptor<ProductIdentity>(predicate: #Predicate { $0.key == oldPriceKey || $0.key == newPriceKey }))
            for cache in caches where migratesPriceLineage || cache.key != oldPriceKey {
                context.delete(cache)
            }
        }
    }

    /// Scanner and catalog paths already carry the exact live provider evidence
    /// needed by Magic treatment migration. Stamp those rows so migration stays
    /// reserved for historical and imported rows.
    private func markLiveMagicTreatmentMigrationComplete(
        for card: IdentifiedCard,
        on row: CollectedCard
    ) {
        guard card.game == .magic else { return }
        row.magicTreatmentMigrationVersion = MagicTreatmentMigration.currentVersion
    }

    /// Sealed and graded browse responses already contain the exact variant's
    /// current market observation. Persist it at add time under the exact vendor
    /// variant identity; adding an item must not make the price that was just
    /// shown disappear until a later refresh.
    private func storeGradedQuote(_ variant: GradedVariant, for row: CollectedCard) {
        _ = GradedVariantBinding.storeVariantQuote(
            variant, game: row.cardGame, printingID: row.priceStorageID,
            variantID: row.variantID, treatmentIDs: row.priceTreatmentIDs,
            store: PriceStore(context: context), at: .now
        )
    }

    private func storeMarketPrice(
        _ amount: Double?,
        updatedAt: Date?,
        retrievedAt: Date?,
        marketVariantID: String?,
        for card: CollectedCard
    ) {
        guard let amount, let retrievedAt = retrievedAt ?? updatedAt else { return }
        PriceStore(context: context).store(
            .price(
                NormalizedPrice(
                    unitMarketPriceUSD: amount,
                    currencyCode: "USD",
                    source: .justTCG,
                    sourceVariantID: marketVariantID
                        ?? card.justTCGCardID
                        ?? card.priceStorageID,
                    sourceUpdatedAt: updatedAt,
                    fetchedAt: retrievedAt
                )
            ),
            game: card.cardGame,
            printingID: card.priceStorageID,
            variantID: card.variantID,
            marketVariantID: marketVariantID,
            treatmentIDs: card.priceTreatmentIDs
        )
    }

    @discardableResult
    func add(
        _ card: IdentifiedCard,
        resolved: ResolvedVariant,
        source: CollectionActivitySource = .catalog,
        pokemonPrintRun: PokemonPrintRun? = nil,
        identityResolution: IdentityResolution = .printedIdentifier,
        setReleaseOrder: Int? = nil,
        matchCatalogAliases: Bool = false,
        quantity: Int = 1,
        /// Off only for `recordVariantCorrection`, which writes a two-leg
        /// correction group of its own. A correction is a copy moving between
        /// identities, not an acquisition, and recording it as one would put a
        /// card the user already owned into "Added to collection".
        writesInventoryEvent: Bool = true,
        /// False only while a larger ledger-bearing mutation is being staged.
        /// The caller then writes every event and performs the single save.
        savesChanges: Bool = true,
        signpostID: OSSignpostID? = nil
    ) throws -> CollectionMutation {
        // The scan commit's persistence half, which is what a hitch on the tap
        // that dismisses the choice bar would show up in.
        let addID = signpostID ?? PerformanceSignpost.makeID()
        let signpostState = PerformanceSignpost.beginInterval(
            "CollectionStore.add",
            id: addID,
            "source=\(source.rawValue)"
        )
        defer {
            PerformanceSignpost.endInterval(
                "CollectionStore.add",
                signpostState,
                "source=\(source.rawValue)"
            )
        }
        guard quantity > 0, quantity <= CollectionQuantityLimits.maximum else {
            throw CollectionStoreError.insufficientQuantity(card.providerID)
        }
        do {
            try requireWritableGame(card.game)
            let baseKey = card.collectionKey(variant: resolved.variant)
            let key = pokemonPrintRun.map { "\(baseKey)@\($0.rawValue)" } ?? baseKey
            let mutation: CollectionMutation
            let stored: CollectedCard
            let treatmentIDs = MagicTreatmentKeyCodec.storedIDs(
                from: card.magicTreatments(for: resolved.variant)
            )
            let treatmentQualifiers = card.magicTreatmentQualifiers(for: resolved.variant)
            let requiredQualifiers = matchCatalogAliases && !treatmentQualifiers.isEmpty ? treatmentQualifiers : nil

            let existing = try self.card(
                forAnyKey: key, magicTreatmentIDsRaw: treatmentIDs,
                requiredTreatmentQualifiers: requiredQualifiers
            ) ?? (matchCatalogAliases
                ? try catalogAliasCard(
                    providerID: card.providerID,
                    variantID: resolved.variant?.id,
                    pokemonPrintRun: pokemonPrintRun,
                    requiredTreatmentQualifiers: requiredQualifiers
                )
                : nil)

            if let existing {
                existing.quantity = try CollectionQuantityLimits.checkedAdd(existing.quantity, quantity)
                existing.dateAdded = .now
                // Any row still missing its catalog identity can take the one
                // this scan just resolved. Requiring a synthetic `csv:`
                // provider id here excluded rows imported with a real
                // provider id, which are exactly the rows that never get a
                // catalog identity from normalization either.
                if existing.catalogProviderID == nil {
                    existing.catalogProviderID = card.providerID
                }
                if existing.imageURL == nil {
                    existing.imageURL = imageURL(for: card)
                }
                if existing.thumbnailURL == nil {
                    existing.thumbnailURL = card.thumbnailImageURL?.absoluteString
                }
                if existing.magicTreatmentIDsRaw.isEmpty {
                    existing.magicTreatmentIDsRaw = treatmentIDs
                }
                if existing.magicTreatmentQualifiersJSON == nil {
                    existing.magicTreatmentQualifiers = treatmentQualifiers
                }
                if existing.magicContentKind == .regular {
                    existing.magicContentKindRaw = card.magicContentKind.rawValue
                }
                mutation = CollectionMutation(
                    collectionKey: existing.collectionKey,
                    activityID: nil,
                    didInsert: false
                )
                stored = existing
            } else {
                let inserted = CollectedCard(
                    card: card,
                    resolved: resolved,
                    identityResolution: identityResolution,
                    setReleaseOrder: setReleaseOrder
                )
                // `CollectedCard` can derive the finish-qualified base key, but the
                // independent Pokémon print run is known only at this layer.
                inserted.collectionKey = key
                inserted.pokemonPrintRunRaw = pokemonPrintRun?.rawValue
                inserted.quantity = quantity
                context.insert(inserted)
                mutation = CollectionMutation(collectionKey: key, activityID: nil, didInsert: true)
                stored = inserted
            }

            // Adding a copy may use an identity-only offline snapshot. It can
            // supply an exact product, but cannot revoke a previously saved
            // one; authoritative catalog refresh owns mapping withdrawals.
            if mutation.didInsert || TCGplayerLinkBuilder.destination(for: card,
                variant: stored.variant, pokemonPrintRun: stored.pokemonPrintRun) != nil {
                stored.applyMarketplaceMetadata(from: card)
            }
            markLiveMagicTreatmentMigrationComplete(for: card, on: stored)

            if let stamped = PokemonStampedReleaseCatalog.entry(
                providerID: card.providerID,
                variantID: resolved.variant?.id
            ) {
                // The catalog identity still points at the source artwork/number,
                // while the owned object belongs to the separate stamped release.
                // Display and artwork must describe what is physically held.
                stored.setName = "Trick or Trade \(stamped.year)"
                stored.setCode = "TOT\(String(stamped.year).suffix(2))"
                let artwork = JustTCGV1Client.productImageURL(
                    tcgplayerID: stamped.tcgplayerProductID
                )?.absoluteString
                stored.imageURL = artwork
                stored.thumbnailURL = artwork
            }

            let operationID = writesInventoryEvent ? UUID() : nil
            if let operationID {
                try requireAppended(
                    ledger.record(
                        stored,
                        kind: inventoryKind(for: source),
                        source: source,
                        deltaQuantity: quantity,
                        operationID: operationID
                    )
                )
            }
            let activity = try appendActivity(
                stored,
                source: source,
                kind: writesInventoryEvent ? .added : .corrected,
                deltaQuantity: writesInventoryEvent ? quantity : 0,
                ledgerOperationIDs: operationID.map { [$0] } ?? []
            )
            if savesChanges { try commit() }
            return CollectionMutation(
                collectionKey: mutation.collectionKey,
                activityID: activity.id,
                didInsert: mutation.didInsert,
                ledgerOperationIDs: operationID.map { [$0] } ?? []
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Records copies of a Pokémon card the catalog cannot verify yet.
    ///
    /// The row is an ordinary synced ownership position with its own activity
    /// and an unpriced ledger acquisition, but its identity is synthetic: the
    /// key carries the report marker and `providerID` is `unverified:<id>`.
    /// No path that matches rows by catalog identity or price key can reach it,
    /// so the copies stay unpriced and untouched until a validated link.
    ///
    /// Catalog authority for a `.knownCard` base printing is the caller's job
    /// (`ScannerCollectionWriter.addUnverified`); this method validates only the
    /// report's own shape. Another copy of the same report increments its row.
    @discardableResult
    func addUnverified(
        report: UnverifiedReport,
        baseCard: IdentifiedCard?,
        pokemonPrintRun: PokemonPrintRun? = nil,
        quantity: Int = 1,
        source: CollectionActivitySource = .scan,
        savesChanges: Bool = true
    ) throws -> CollectionMutation {
        guard quantity > 0, quantity <= CollectionQuantityLimits.maximum else {
            throw CollectionStoreError.insufficientQuantity(report.reportID.uuidString)
        }
        do {
            try requireWritableGame(.pokemon)
            try Self.validateUnverifiedReportShape(report, baseCard: baseCard)
            let (stored, didInsert) = try unverifiedRow(for: report, baseCard: baseCard,
                                                         pokemonPrintRun: pokemonPrintRun, quantity: quantity)
            let mutation = CollectionMutation(collectionKey: stored.collectionKey, activityID: nil, didInsert: didInsert)
            let operationID = UUID()
            try requireAppended(
                ledger.record(
                    stored,
                    kind: inventoryKind(for: source),
                    source: source,
                    deltaQuantity: quantity,
                    operationID: operationID
                )
            )
            let activity = try appendActivity(
                stored,
                source: source,
                kind: .added,
                deltaQuantity: quantity,
                ledgerOperationIDs: [operationID]
            )
            if savesChanges { try commit() }
            return CollectionMutation(
                collectionKey: mutation.collectionKey,
                activityID: activity.id,
                didInsert: mutation.didInsert,
                ledgerOperationIDs: [operationID]
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    /// The report's row, inserted or incremented. Writes no ledger event or
    /// activity; the caller records how the copies arrived.
    private func unverifiedRow(
        for report: UnverifiedReport, baseCard: IdentifiedCard?, pokemonPrintRun: PokemonPrintRun?, quantity: Int
    ) throws -> (CollectedCard, Bool) {
        let key = Self.unverifiedCollectionKey(for: report.reportID)
        let reportJSON = try report.encodedJSON()
        if let existing = LogicalCollection.chooseRepresentative(from: try cards(forKey: key)) {
            // The marker is the identity; the JSON must describe the same
            // report or the increment would attach copies to another claim.
            guard let existingReport = existing.unverifiedReport,
                  existingReport.reportID == report.reportID else {
                throw CollectionStoreError.ledgerConflict(
                    "an unverified row does not carry the report its key names"
                )
            }
            existing.quantity = try CollectionQuantityLimits.checkedAdd(existing.quantity, quantity)
            existing.dateAdded = .now
            return (existing, false)
        }
        let observed = report.observed
        let inserted = CollectedCard(
            collectionKey: key,
            game: .pokemon,
            providerID: UnverifiedReportKey.providerID(reportID: report.reportID),
            name: baseCard?.name ?? observed?.name ?? "",
            setName: baseCard?.setName ?? observed?.setName ?? observed?.setCode ?? "",
            setCode: baseCard?.setCode ?? observed?.setCode ?? "",
            cardNumber: baseCard?.cardNumber ?? observed?.number ?? "",
            rarity: baseCard?.rarity,
            imageURL: baseCard?.storedImageURL,
            thumbnailURL: baseCard?.thumbnailImageURL?.absoluteString,
            variant: nil,
            // Non-automatic, and understood by every shipped build, so an
            // older client's finish backfill leaves the row alone.
            variantResolution: .userConfirmed,
            identityResolution: baseCard == nil ? .userSelectedPrinting : .catalogSelected,
            setReleaseOrder: baseCard?.setReleaseOrder ?? 0,
            quantity: quantity
        )
        inserted.variantLabel = report.label
        inserted.pokemonPrintRunRaw = pokemonPrintRun?.rawValue
        inserted.unverifiedReportJSON = reportJSON
        context.insert(inserted)
        return (inserted, true)
    }

    /// "Report a different variant": moves one intact acquisition out of a
    /// verified row into a new unverified report row, through a dated
    /// correction. A partly consumed acquisition cannot move.
    @discardableResult
    func moveAcquisitionToReport(
        activityID: UUID, report: UnverifiedReport, baseCard: IdentifiedCard, movedAt: Date = .now,
        savesChanges: Bool = true
    ) throws -> CollectionMutation {
        do {
            try requireWritableGame(.pokemon)
            try Self.validateUnverifiedReportShape(report, baseCard: baseCard)
            guard try cards(forKey: Self.unverifiedCollectionKey(for: report.reportID)).isEmpty else {
                throw CollectionStoreError.ledgerConflict("this report already has a row")
            }
            let claim = try activity(id: activityID)
            guard claim.kind.hasQuantityClaim, claim.signedQuantity > 0 else {
                throw CollectionStoreError.invalidActivity(activityID)
            }
            guard claim.resolvedQuantity == 0, !claim.ledgerOperationIDs.isEmpty else {
                throw CollectionStoreError.insufficientQuantity(claim.collectionKey)
            }
            guard let source = try uniqueCard(forKey: claim.collectionKey), !source.hasReport,
                  source.itemKind == .rawCard, source.cardGame == .pokemon,
                  (source.catalogProviderID ?? source.providerID) == baseCard.providerID,
                  source.quantity >= claim.claimedQuantity else {
                throw CollectionStoreError.invalidActivity(activityID)
            }
            let quantity = claim.claimedQuantity
            let sourceKey = source.collectionKey
            _ = try preflightLineage(claim.ledgerOperationIDs, expectedCollectionKey: sourceKey,
                                     expectedQuantity: quantity)
            let fromPriceKey = ledger.priceStorageKey(for: source)
            let printRun = source.pokemonPrintRun
            if source.quantity == quantity {
                context.delete(source)
            } else {
                source.quantity -= quantity
            }
            let (row, _) = try unverifiedRow(for: report, baseCard: baseCard, pokemonPrintRun: printRun,
                                             quantity: quantity)
            let operationID = UUID()
            let legs = ledger.recordCorrection(fromCollectionKey: sourceKey, fromPriceStorageKey: fromPriceKey,
                toCard: row, source: .correction, quantity: quantity, occurredAt: movedAt, operationID: operationID)
            try requireAppended(legs.from)
            try requireAppended(legs.to)
            claim.collectionKey = row.collectionKey
            claim.name = row.name
            claim.setName = row.setName
            claim.setCode = row.setCode
            claim.cardNumber = row.cardNumber
            claim.variantID = row.variantID
            claim.variantLabel = row.variantLabel
            claim.pokemonPrintRunRaw = row.pokemonPrintRunRaw
            claim.correctedAt = movedAt
            claim.ledgerOperationIDs += [operationID]
            _ = try appendActivity(row, source: .correction, kind: .corrected, deltaQuantity: 0,
                                   ledgerOperationIDs: [operationID], occurredAt: movedAt)
            if savesChanges { try commit() }
            return CollectionMutation(collectionKey: row.collectionKey, activityID: claim.id, didInsert: true,
                                      ledgerOperationIDs: claim.ledgerOperationIDs)
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Restores an exported report row (unverified or linked) as its own row.
    /// Returns `nil` when this exact report is already in the collection. A
    /// report already present with other data, or one removed earlier, is a
    /// conflict: it is never merged or resurrected by an import.
    func restoreImportedReport(entry: CollectionCSVEntry, report: UnverifiedReport, operationID: UUID,
                               recordedAt: Date) throws -> CollectedCard? {
        try requireWritableGame(.pokemon)
        guard entry.quantity > 0, entry.quantity <= CollectionQuantityLimits.maximum else {
            throw CollectionStoreError.quantityOutOfRange(entry.collectionKey)
        }
        if !(try ledger.events(forOperationID: operationID)).isEmpty { return nil }
        let existing = try reportRows(reportID: report.reportID)
        if let row = existing.first {
            guard existing.count == 1, row.collectionKey == entry.collectionKey, row.quantity == entry.quantity,
                  row.providerID == entry.providerID,
                  // An unverified row exports its report label as the finish name.
                  row.isUnverified || row.variantID == entry.variant?.id else {
                throw CollectionStoreError.reportImportConflict("it's already in your collection with other details")
            }
            return nil
        }
        let token = report.reportID.uuidString.lowercased()
        let history = try context.fetch(FetchDescriptor<CollectionActivity>(
            predicate: #Predicate { $0.collectionKey.contains(token) }))
        guard history.isEmpty else {
            throw CollectionStoreError.reportImportConflict("it was removed earlier; restore it from history instead")
        }
        let isLinked = report.linkedAt != nil
        let row = CollectedCard(
            collectionKey: entry.collectionKey, game: .pokemon, providerID: entry.providerID,
            name: entry.name, setName: entry.setName, setCode: entry.setCode, cardNumber: entry.cardNumber,
            rarity: entry.rarity, imageURL: entry.imageURL, thumbnailURL: entry.thumbnailURL,
            variant: isLinked ? entry.variant : nil,
            variantResolution: isLinked && entry.variant != nil ? .linkedFromReport : .userConfirmed,
            identityResolution: .imported, quantity: entry.quantity, dateAdded: entry.dateAdded)
        if !isLinked { row.variantLabel = report.label }
        row.pokemonPrintRunRaw = entry.pokemonPrintRun?.rawValue
        row.unverifiedReportJSON = entry.unverifiedReportJSON
        context.insert(row)
        try requireAppended(ledger.record(row, kind: .recordExisting, source: .csvImport,
                                          deltaQuantity: entry.quantity, operationID: operationID,
                                          occurredAt: recordedAt, acquiredAt: entry.dateAdded))
        _ = try appendActivity(row, source: .csvImport, kind: .added, deltaQuantity: entry.quantity,
                               ledgerOperationIDs: [operationID], occurredAt: recordedAt)
        return row
    }

    /// One namespace for every report row, so history attributes it to Pokémon
    /// even after the row itself is gone.
    static func unverifiedCollectionKey(for reportID: UUID) -> String {
        UnverifiedReportKey.unverifiedKey(base: "\(CardGame.pokemon.rawValue):report", reportID: reportID)
    }

    static func validateUnverifiedReportShape(_ report: UnverifiedReport, baseCard: IdentifiedCard?) throws {
        guard report.isUnderstood, report.linkedAt == nil else {
            throw CatalogLookupError.invalidPrintingChoice
        }
        switch report.kind {
        case .knownCard:
            guard let baseCard,
                  baseCard.game == .pokemon,
                  report.baseProviderID == baseCard.providerID,
                  report.reportedFinishID != nil || report.note != nil else {
                throw CatalogLookupError.invalidPrintingChoice
            }
        case .unknownSet:
            guard baseCard == nil,
                  report.baseProviderID == nil,
                  let observed = report.observed,
                  !observed.setCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !observed.number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CatalogLookupError.invalidPrintingChoice
            }
        }
    }

    // MARK: - Report links

    /// Every row whose key names this report, unverified or linked. The report
    /// ID lives in the key permanently, so this finds the row in either state.
    func reportRows(reportID: UUID) throws -> [CollectedCard] {
        let token = reportID.uuidString.lowercased()
        let unverified = UnverifiedReportKey.unverifiedMarker + token
        let linked = UnverifiedReportKey.linkedMarker + token
        return try context.fetch(FetchDescriptor<CollectedCard>(
            predicate: #Predicate { $0.collectionKey.contains(unverified) || $0.collectionKey.contains(linked) }
        ))
    }

    /// The acquisition claims a report row can move as a whole.
    ///
    /// Beta rule: a report links (or unlinks) only when every acquisition claim
    /// is intact, each claim's ledger lineage validates under the row's key,
    /// and the claims account for exactly the row's quantity. Anything else (a
    /// removed or undone copy, a stepper adjustment, a missing ledger event)
    /// leaves the report where it is, with linking unavailable.
    func intactReportClaims(for row: CollectedCard) throws -> [CollectionActivity] {
        guard row.hasReport, row.itemKind == .rawCard, row.cardGame == .pokemon else {
            throw CollectionStoreError.reportLinkUnavailable("not a Pokémon report row")
        }
        let key = row.collectionKey
        let history = try activities(forKey: key)
        let claims = history.filter { $0.kind.hasQuantityClaim && $0.signedQuantity != 0 }
        guard history.allSatisfy({ $0.kind.hasQuantityClaim || $0.signedQuantity == 0 }) else {
            throw CollectionStoreError.reportLinkUnavailable("the quantity was changed outside an acquisition")
        }
        guard !claims.isEmpty,
              claims.allSatisfy({ $0.signedQuantity > 0 && $0.resolvedQuantity == 0 && !$0.ledgerOperationIDs.isEmpty }),
              claims.reduce(0, { $0 + $1.claimedQuantity }) == row.quantity else {
            throw CollectionStoreError.reportLinkUnavailable("not every acquisition is intact")
        }
        for claim in claims {
            do {
                _ = try preflightLineage(claim.ledgerOperationIDs, expectedCollectionKey: key,
                                         expectedQuantity: claim.claimedQuantity)
            } catch {
                throw CollectionStoreError.reportLinkUnavailable("an acquisition's ledger history does not validate")
            }
        }
        let ledgerNet = try ledger.events(collectionKey: key).reduce(0) { $0 + $1.deltaQuantity }
        guard ledgerNet == row.quantity else {
            throw CollectionStoreError.reportLinkUnavailable("the ledger does not reconcile to the quantity")
        }
        return claims.sorted { $0.occurredAt < $1.occurredAt }
    }

    /// Links an unverified report to the catalog identity it turned out to be.
    ///
    /// The row is rekeyed in place to `<verifiedKey>~report=<id>` and is never
    /// merged into an ordinary holding. Ownership moves through dated ledger
    /// corrections, one per acquisition claim, so the copies are unpriced
    /// before `linkedAt` and priced as the verified card after it. No existing
    /// ledger event is edited. Catalog authority for the target is the caller's
    /// job (`ScannerCollectionWriter.linkUnverified`).
    @discardableResult
    func linkUnverified(
        reportID: UUID,
        expectedReportJSON: String,
        to card: IdentifiedCard,
        variant: PhysicalVariant?,
        resolution: VariantResolution,
        setReleaseOrder: Int,
        linkedAt: Date = .now,
        savesChanges: Bool = true
    ) throws -> CollectionMutation {
        do {
            try requireWritableGame(.pokemon)
            guard card.game == .pokemon,
                  resolution == .userConfirmed || (resolution == .linkedFromReport && variant != nil) else {
                throw CatalogLookupError.invalidPrintingChoice
            }
            let rows = try reportRows(reportID: reportID)
            guard rows.count == 1, let row = rows.first else {
                throw CollectionStoreError.reportLinkUnavailable(rows.isEmpty ? "the report is gone" : "the report has duplicate rows")
            }
            guard var report = row.unverifiedReport, report.isUnderstood, report.reportID == reportID else {
                throw CollectionStoreError.reportLinkUnavailable("the report cannot be read")
            }
            if row.isUnverified == false, report.linkedAt != nil,
               row.providerID == card.providerID, row.variantID == variant?.id {
                // Applying the same link twice is a no-op.
                return CollectionMutation(collectionKey: row.collectionKey, activityID: nil, didInsert: false,
                                          ledgerOperationIDs: report.linkOperationIDs)
            }
            guard row.isUnverified, report.linkedAt == nil,
                  row.unverifiedReportJSON == expectedReportJSON else {
                throw CollectionStoreError.staleReport
            }
            let claims = try intactReportClaims(for: row)
            let oldKey = row.collectionKey
            let printRunSuffix = row.pokemonPrintRunRaw.map { "@\($0)" } ?? ""
            let newKey = UnverifiedReportKey.linkedKey(
                base: card.collectionKey(variant: variant) + printRunSuffix, reportID: reportID)
            guard try cards(forKey: newKey).isEmpty else {
                throw CollectionStoreError.ledgerConflict("a row already uses the linked key")
            }
            let fromPriceKey = ledger.priceStorageKey(for: row)
            let preLink = UnverifiedReport.PreLinkIdentity(row)

            row.collectionKey = newKey
            row.providerID = card.providerID
            row.catalogProviderID = nil
            row.name = card.name
            row.setName = card.setName
            row.setCode = card.setCode
            row.cardNumber = card.cardNumber
            row.rarity = card.rarity
            row.imageURL = card.storedImageURL
            row.thumbnailURL = card.thumbnailImageURL?.absoluteString
            row.variantID = variant?.id
            row.variantLabel = variant?.label
            row.variantResolutionRaw = resolution.rawValue
            row.identityResolutionRaw = IdentityResolution.catalogSelected.rawValue
            row.setReleaseOrder = setReleaseOrder
            clearPendingCatalogFinish(on: row)
            try LocalArtworkOverrideRekeyer.rekey(from: oldKey, to: newKey, destinationPolicy: .preserveExisting, in: context)

            let operationIDs = try moveReportClaims(claims, from: oldKey, fromPriceKey: fromPriceKey,
                                                    to: row, at: linkedAt)
            report.linkedAt = linkedAt
            report.unlinkedAt = nil
            report.preLinkIdentity = preLink
            report.linkOperationIDs = operationIDs
            report.reviewStateRaw = UnverifiedReport.ReviewState.waiting.rawValue
            row.unverifiedReportJSON = try report.encodedJSON()
            let activity = try appendActivity(row, source: .correction, kind: .corrected, deltaQuantity: 0,
                                              ledgerOperationIDs: operationIDs, occurredAt: linkedAt)
            if savesChanges { try commit() }
            return CollectionMutation(collectionKey: newKey, activityID: activity.id, didInsert: false,
                                      ledgerOperationIDs: operationIDs)
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Undoes a link: the row returns to its exact pre-link identity and key,
    /// and the copies move back through new dated corrections, so they are
    /// unpriced again from `unlinkedAt` on. A linked row whose report cannot be
    /// read stays verified and offers no undo.
    @discardableResult
    func unlinkReport(reportID: UUID, unlinkedAt: Date = .now, savesChanges: Bool = true) throws -> CollectionMutation {
        do {
            try requireWritableGame(.pokemon)
            let rows = try reportRows(reportID: reportID)
            guard rows.count == 1, let row = rows.first, !row.isUnverified else {
                throw CollectionStoreError.reportLinkUnavailable("the report is not linked")
            }
            guard var report = row.unverifiedReport, report.isUnderstood, report.reportID == reportID,
                  report.linkedAt != nil, let preLink = report.preLinkIdentity,
                  preLink.collectionKey == Self.unverifiedCollectionKey(for: reportID) else {
                throw CollectionStoreError.reportLinkUnavailable("the link cannot be undone")
            }
            guard try cards(forKey: preLink.collectionKey).isEmpty else {
                throw CollectionStoreError.ledgerConflict("a row already uses the unverified key")
            }
            let claims = try intactReportClaims(for: row)
            let linkedKey = row.collectionKey
            let fromPriceKey = ledger.priceStorageKey(for: row)

            row.collectionKey = preLink.collectionKey
            row.providerID = preLink.providerID
            row.catalogProviderID = preLink.catalogProviderID
            row.name = preLink.name
            row.setName = preLink.setName
            row.setCode = preLink.setCode
            row.cardNumber = preLink.cardNumber
            row.rarity = preLink.rarity
            row.imageURL = preLink.imageURL
            row.thumbnailURL = preLink.thumbnailURL
            row.variantID = preLink.variantID
            row.variantLabel = preLink.variantLabel
            row.variantResolutionRaw = preLink.variantResolutionRaw
            row.identityResolutionRaw = preLink.identityResolutionRaw
            row.setReleaseOrder = preLink.setReleaseOrder
            row.pokemonPrintRunRaw = preLink.pokemonPrintRunRaw
            clearPendingCatalogFinish(on: row)
            try LocalArtworkOverrideRekeyer.rekey(from: linkedKey, to: preLink.collectionKey,
                                                  destinationPolicy: .preserveExisting, in: context)

            let operationIDs = try moveReportClaims(claims, from: linkedKey, fromPriceKey: fromPriceKey,
                                                    to: row, at: unlinkedAt)
            report.linkedAt = nil
            report.unlinkedAt = unlinkedAt
            report.preLinkIdentity = nil
            report.linkOperationIDs = []
            // A collector who undid a link decides what happens next.
            report.reviewStateRaw = UnverifiedReport.ReviewState.needsReview.rawValue
            row.unverifiedReportJSON = try report.encodedJSON()
            let activity = try appendActivity(row, source: .correction, kind: .corrected, deltaQuantity: 0,
                                              ledgerOperationIDs: operationIDs, occurredAt: unlinkedAt)
            if savesChanges { try commit() }
            return CollectionMutation(collectionKey: row.collectionKey, activityID: activity.id, didInsert: false,
                                      ledgerOperationIDs: operationIDs)
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Records what the evaluator decided, so the same revision is not
    /// evaluated again. Only the report JSON changes; identity never does.
    func recordReportEvaluation(reportID: UUID, expectedReportJSON: String, catalogRevision: Int,
                                state: UnverifiedReport.ReviewState) throws {
        do {
            let rows = try reportRows(reportID: reportID)
            guard rows.count == 1, let row = rows.first, row.isUnverified,
                  row.unverifiedReportJSON == expectedReportJSON,
                  var report = row.unverifiedReport, report.isUnderstood else {
                throw CollectionStoreError.staleReport
            }
            report.lastEvaluatedCatalogRevision = catalogRevision
            report.reviewStateRaw = state.rawValue
            row.unverifiedReportJSON = try report.encodedJSON()
            try commit()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// The collector reviewed the report and chose to keep it unverified. It
    /// waits for the next catalog revision instead of asking again.
    func keepReportUnverified(reportID: UUID, expectedReportJSON: String) throws {
        do {
            let rows = try reportRows(reportID: reportID)
            guard rows.count == 1, let row = rows.first, row.isUnverified,
                  row.unverifiedReportJSON == expectedReportJSON,
                  var report = row.unverifiedReport, report.isUnderstood else {
                throw CollectionStoreError.staleReport
            }
            report.reviewStateRaw = UnverifiedReport.ReviewState.waiting.rawValue
            report.reviewDismissedAt = .now
            row.unverifiedReportJSON = try report.encodedJSON()
            try commit()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// One dated two-leg correction per claim, appended to that claim's
    /// lineage so later removals and undo validate under the new key. Every
    /// activity on the old key follows the row; the ledger is only appended to.
    private func moveReportClaims(
        _ claims: [CollectionActivity], from oldKey: String, fromPriceKey: String,
        to row: CollectedCard, at date: Date
    ) throws -> [UUID] {
        var operationIDs: [UUID] = []
        for claim in claims {
            let operationID = UUID()
            let legs = ledger.recordCorrection(fromCollectionKey: oldKey, fromPriceStorageKey: fromPriceKey,
                                               toCard: row, source: .correction, quantity: claim.claimedQuantity,
                                               occurredAt: date, operationID: operationID)
            try requireAppended(legs.from)
            try requireAppended(legs.to)
            claim.ledgerOperationIDs += [operationID]
            operationIDs.append(operationID)
        }
        for activity in try activities(forKey: oldKey) {
            activity.collectionKey = row.collectionKey
            activity.name = row.name
            activity.setName = row.setName
            activity.setCode = row.setCode
            activity.cardNumber = row.cardNumber
            activity.variantID = row.variantID
            activity.variantLabel = row.variantLabel
            activity.pokemonPrintRunRaw = row.pokemonPrintRunRaw
        }
        return operationIDs
    }

    /// Imported entries retain a synthetic storage key after catalog
    /// normalization. The real provider id is still authoritative for deciding
    /// whether a catalog selection is another copy of that same physical object.
    private func catalogAliasCard(
        providerID: String,
        variantID: String?,
        pokemonPrintRun: PokemonPrintRun?,
        requiredTreatmentQualifiers: [String: String]?
    ) throws -> CollectedCard? {
        // Vendor identity is an indexed equality match, so it belongs in the
        // query rather than in a filter over every row the store has ever held.
        // The finish and print-run rules stay in Swift: `pokemonPrintRun` is a
        // computed view over the stored raw value, which the predicate grammar
        // cannot reach.
        let catalogID: String? = providerID
        let rawCardKind = CollectionItemKind.rawCard.rawValue
        let candidates = try context.fetch(
            FetchDescriptor<CollectedCard>(
                predicate: #Predicate {
                    ($0.providerID == providerID || $0.catalogProviderID == catalogID)
                        && $0.itemKindRaw == rawCardKind
                }
            )
        ).filter {
            // A report row is a different, unverified object even when its
            // fields resemble this printing.
            !$0.hasReport
                && $0.variantID == variantID
                && (pokemonPrintRun == .unlimited
                    ? ($0.pokemonPrintRun == .unlimited || $0.pokemonPrintRun == nil)
                    : $0.pokemonPrintRun == pokemonPrintRun)
        }
        let rows: [CollectedCard]
        if let requiredTreatmentQualifiers {
            rows = candidates.filter { $0.magicTreatmentQualifiers == requiredTreatmentQualifiers }
            let matchingKeys = Set(rows.map(\.collectionKey))
            guard !candidates.contains(where: {
                matchingKeys.contains($0.collectionKey) && $0.magicTreatmentQualifiers != requiredTreatmentQualifiers
            }) else {
                throw CollectionStoreError.ledgerConflict("a saved copy on this key has a different or missing treatment qualifier")
            }
        } else {
            rows = candidates
        }
        guard rows.count <= 1 else {
            let keys = Set(rows.map(\.collectionKey))
            guard keys.count == 1, let key = keys.first else {
                throw CollectionStoreError.ledgerConflict(
                    "more than one collection row matches catalog identity \(providerID)"
                )
            }
            return try mergeCollectionRows(rows, canonicalKey: key)
        }
        return rows.first
    }

    /// An import may use a grader/grade key before a market variant is known.
    /// The certificate still names one physical owner; a conflicting import
    /// must remain a failed row rather than create a second acquisition.
    func certifiedGradedCard(for entry: CollectionCSVEntry) throws -> CollectedCard? {
        guard entry.itemKind == .gradedCard,
              let certificate = entry.certificationNumber, !certificate.isEmpty else { return nil }
        let rows = try gradedCards(certificationNumber: certificate).filter {
            entry.gradingCompany == nil || $0.gradingCompany == nil
                || $0.gradingCompany == entry.gradingCompany
        }
        guard rows.count <= 1 else {
            throw CollectionStoreError.ledgerConflict("certificate \(certificate) matches multiple graded rows")
        }
        guard let row = rows.first else { return nil }
        guard row.cardGame == entry.game,
              (row.catalogProviderID ?? row.providerID) == (entry.catalogProviderID ?? entry.providerID),
              row.gradingCompany == entry.gradingCompany,
              entry.gradingCompany != nil || row.collectionKey == entry.collectionKey,
              row.gradeRaw == entry.grade?.value,
              row.gradeLabel == entry.grade?.label,
              row.gradingQualifier == entry.grade?.qualifier,
              Set(MagicTreatmentKeyCodec.canonicalIDs(from: row.magicTreatmentIDsRaw))
                == Set(MagicTreatmentKeyCodec.canonicalIDs(from: entry.magicTreatmentIDsRaw)),
              row.magicTreatmentQualifiers.isEmpty || entry.magicTreatmentQualifiers.isEmpty
                || row.magicTreatmentQualifiers == entry.magicTreatmentQualifiers else {
            throw CollectionStoreError.ledgerConflict("certificate \(certificate) has conflicting physical identity")
        }
        for (stored, imported) in [
            (row.variantID, entry.variant?.id),
            (row.pokemonPrintRunRaw, entry.pokemonPrintRun?.rawValue),
            (row.justTCGCardID, entry.justTCGCardID),
            (row.justTCGVariantID, entry.justTCGVariantID),
            (row.justTCGAPIVersion, entry.justTCGAPIVersion),
            (row.marketRegionRaw, entry.marketRegionRaw)
        ] where stored != nil && imported != nil && stored != imported {
            throw CollectionStoreError.ledgerConflict("certificate \(certificate) has conflicting market or finish identity")
        }
        return row
    }

    private func gradedCards(certificationNumber: String) throws -> [CollectedCard] {
        let gradedRaw = CollectionItemKind.gradedCard.rawValue
        return try context.fetch(FetchDescriptor<CollectedCard>(predicate: #Predicate {
            $0.itemKindRaw == gradedRaw && $0.certificationNumber == certificationNumber
        }))
    }

    private func certifiedGradedCard(
        underlyingProviderID: String,
        company: GradingCompany,
        grade: CardGrade,
        certificationNumber: String,
        treatmentIDs: [String]
    ) throws -> CollectedCard? {
        let rows = try gradedCards(certificationNumber: certificationNumber).filter { row in
            let sharesUnderlyingID = row.catalogProviderID == underlyingProviderID
                || row.providerID == underlyingProviderID
            guard sharesUnderlyingID,
                  row.gradingCompany == company,
                  row.gradeRaw == grade.value,
                  row.gradeLabel == grade.label,
                  row.gradingQualifier == grade.qualifier else { return false }
            return Set(MagicTreatmentKeyCodec.canonicalIDs(from: row.magicTreatmentIDsRaw))
                == Set(MagicTreatmentKeyCodec.canonicalIDs(from: treatmentIDs))
        }
        guard rows.count <= 1 else {
            throw CollectionStoreError.ledgerConflict(
                "certificate \(certificationNumber) matches multiple graded rows"
            )
        }
        return rows.first
    }

    /// Reverses exactly one scan mutation. Every precondition is checked before
    /// the first inverse is staged, and one save commits the ledger, collection
    /// row, and activity together. This is intentionally strict: a stale UI
    /// value must fail and remain retryable, never become a partial undo.
    func undo(_ mutation: CollectionMutation, savesChanges: Bool = true) throws {
        do {
            guard let row = try card(forAnyKey: mutation.collectionKey) else {
                throw CollectionStoreError.missingDestinationRow(mutation.collectionKey)
            }
            try requireMaintainableGame(row.cardGame)
            // `card(forAnyKey:)` may have repaired a legacy row to the
            // treatment-qualified key inferred from synced ledger events. All
            // lineage checks and the appended inverse must use that repaired
            // key, not the stale in-memory mutation key.
            let collectionKey = row.collectionKey

            guard let activityID = mutation.activityID else {
                throw CollectionStoreError.invalidLedgerOperation(UUID())
            }
            let activity = try activity(id: activityID)
            guard activity.collectionKey == collectionKey else {
                throw CollectionStoreError.missingActivity(activityID)
            }
            guard activity.remainingQuantity >= 1 else {
                throw CollectionStoreError.activityAlreadyResolved(activityID)
            }
            guard row.quantity >= 1 else {
                throw CollectionStoreError.insufficientQuantity(collectionKey)
            }

            let operationIDs = mutation.ledgerOperationIDs
            guard activity.ledgerOperationIDs.isEmpty
                    || activity.ledgerOperationIDs == operationIDs else {
                throw CollectionStoreError.invalidLedgerOperation(UUID())
            }
            let lineage = try preflightLineage(
                operationIDs,
                expectedCollectionKey: collectionKey,
                expectedQuantity: 1
            )
            guard lineage.allSatisfy({ _, events in
                events.allSatisfy { abs($0.deltaQuantity) == 1 }
            }) else {
                throw CollectionStoreError.invalidLedgerOperation(UUID())
            }
            let inverseOperationIDs = try reverseLineage(lineage)

            activity.resolvedQuantity += 1
            _ = try appendActivity(
                row,
                source: activity.source,
                kind: .undone,
                deltaQuantity: -1,
                ledgerOperationIDs: inverseOperationIDs
            )

            if activity.ledgerOperationIDs.isEmpty {
                activity.ledgerOperationIDs = operationIDs
            }

            if row.quantity <= 1 {
                context.delete(row)
            } else {
                row.quantity -= 1
            }
            try commit(savesChanges: savesChanges)
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Removes only the copies represented by one history entry. It is separate
    /// from removing a collection position, which intentionally removes all of
    /// that position.
    @discardableResult
    func remove(
        _ activity: CollectionActivity,
        quantity requestedQuantity: Int? = nil
    ) throws -> RemovedCardSnapshot {
        try remove(activityID: activity.id, quantity: requestedQuantity)
    }

    func remove(
        activityID: UUID,
        quantity requestedQuantity: Int? = nil
    ) throws -> RemovedCardSnapshot {
        do {
            let selectedActivity = try self.activity(id: activityID)
            guard selectedActivity.kind.hasQuantityClaim,
                  selectedActivity.signedQuantity > 0,
                  selectedActivity.claimedQuantity > 0 else {
                throw CollectionStoreError.invalidActivity(selectedActivity.id)
            }
            let quantity = requestedQuantity ?? selectedActivity.remainingQuantity
            guard quantity > 0, quantity == selectedActivity.remainingQuantity else {
                throw CollectionStoreError.activityAlreadyResolved(selectedActivity.id)
            }
            guard let row = try card(forAnyKey: selectedActivity.collectionKey) else {
                throw CollectionStoreError.missingDestinationRow(selectedActivity.collectionKey)
            }
            try requireMaintainableGame(row.cardGame)
            guard row.quantity >= quantity else {
                throw CollectionStoreError.insufficientQuantity(selectedActivity.collectionKey)
            }
            _ = try preflightLineage(
                selectedActivity.ledgerOperationIDs,
                expectedCollectionKey: selectedActivity.collectionKey,
                expectedQuantity: selectedActivity.claimedQuantity
            )

            var snapshot = RemovedCardSnapshot(card: row, quantity: quantity)
            let removedAt = Date.now
            snapshot.removedAt = removedAt
            let operationID = UUID()
            try requireAppended(
                ledger.record(
                    row,
                    kind: .dispose,
                    source: .correction,
                    deltaQuantity: -quantity,
                    operationID: operationID
                )
            )
            snapshot.operationID = operationID
            let removed = try appendActivity(
                row,
                source: .correction,
                kind: .removed,
                deltaQuantity: -quantity,
                ledgerOperationIDs: [operationID],
                occurredAt: removedAt,
                removalSnapshot: snapshot
            )
            _ = removed
            selectedActivity.resolvedQuantity += quantity

            if row.quantity == quantity {
                context.delete(row)
            } else {
                row.quantity -= quantity
            }
            try commit()
            return snapshot
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Removes an entire position, preserving the previous snapshot and the
    /// activity rows that explain how each copy entered it.
    func remove(_ card: CollectedCard) throws -> RemovedCardSnapshot {
        try remove(
            collectionKey: card.collectionKey,
            magicTreatmentIDsRaw: card.magicTreatmentIDsRaw
        )
    }

    func remove(
        collectionKey: String,
        magicTreatmentIDsRaw: [String] = [],
        expectedCurrent: Int? = nil,
        quantity requestedQuantity: Int? = nil,
        disposition: CollectionDisposition? = nil
    ) throws -> RemovedCardSnapshot {
        do {
            let disposition = try disposition?.validated()
            guard let row = try self.card(
                forAnyKey: collectionKey,
                magicTreatmentIDsRaw: magicTreatmentIDsRaw
            ) else {
                throw CollectionStoreError.missingDestinationRow(collectionKey)
            }
            if let expectedCurrent, row.quantity != expectedCurrent {
                throw CollectionStoreError.staleQuantity
            }
            let quantity = requestedQuantity ?? row.quantity
            guard quantity > 0, quantity <= row.quantity else {
                throw CollectionStoreError.insufficientQuantity(collectionKey)
            }
            var snapshot = RemovedCardSnapshot(card: row, quantity: quantity)
            let removedAt = Date.now
            snapshot.removedAt = removedAt
            try requireMaintainableGame(row.cardGame)
            let operationID = UUID()
            try requireAppended(
                ledger.record(
                    row,
                    kind: .dispose,
                    source: .correction,
                    deltaQuantity: -quantity,
                    operationID: operationID
                )
            )
            snapshot.operationID = operationID
            let removal = try appendActivity(
                row,
                source: .correction,
                kind: .removed,
                deltaQuantity: -quantity,
                ledgerOperationIDs: [operationID],
                occurredAt: removedAt,
                removalSnapshot: snapshot
            )
            removal.dispositionKindRaw = disposition?.kind.rawValue
            removal.saleTotalUSDTenThousandths = disposition?.saleTotal?.tenThousandths
            removal.dispositionNote = disposition?.note

            var unresolved = quantity
            for activity in try activities(forKey: row.collectionKey)
                where activity.kind.hasQuantityClaim && activity.remainingQuantity > 0 {
                if quantity == row.quantity {
                    activity.resolvedQuantity = activity.claimedQuantity
                    continue
                }
                let consumed = min(unresolved, activity.remainingQuantity)
                activity.resolvedQuantity += consumed
                unresolved -= consumed
                if unresolved == 0 { break }
            }
            if quantity == row.quantity {
                context.delete(row)
            } else {
                row.quantity -= quantity
            }
            try commit()
            return snapshot
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Restores a removal activity when its snapshot is still current. A row
    /// may remain when sibling copies survived a per-entry removal; the ledger
    /// proves that case safe. A later positive event for the same key is a
    /// re-acquisition and is rejected so restore cannot double the collection.
    func restore(_ activity: CollectionActivity) throws {
        try restore(activityID: activity.id)
    }

    func restore(activityID: UUID) throws {
        let selectedActivity = try self.activity(id: activityID)
        guard selectedActivity.kind == .removed else {
            throw CollectionStoreError.invalidActivity(selectedActivity.id)
        }
        guard let data = selectedActivity.removalSnapshotData,
              let snapshot = try? JSONDecoder().decode(RemovedCardSnapshot.self, from: data) else {
            throw CollectionStoreError.missingRemovalSnapshot(selectedActivity.id)
        }
        try restore(snapshot, removalActivity: selectedActivity)
    }

    /// Compatibility entry point used by the recent-removal banner. Current
    /// snapshots are also represented by a removal activity, so the same
    /// preflight and history append path is used.
    func restore(_ snapshot: RemovedCardSnapshot) throws {
        // Only removal rows carry a removal snapshot, so the kind is a query
        // predicate rather than a decode-everything-then-discard filter. The
        // order is now explicit as well: matching used to depend on whatever
        // the unpredicated fetch returned first, which decided arbitrarily
        // between two removals sharing an id or operation id. Newest-first is
        // the row the undo banner is offering.
        let removedKind = CollectionActivityKind.removed.rawValue
        var removalDescriptor = FetchDescriptor<CollectionActivity>(
            predicate: #Predicate { $0.kindRaw == removedKind }
        )
        removalDescriptor.sortBy = [SortDescriptor(\.occurredAt, order: .reverse)]
        let removalActivity = try context.fetch(removalDescriptor)
            .first { activity in
                guard let data = activity.removalSnapshotData,
                      let stored = try? JSONDecoder().decode(RemovedCardSnapshot.self, from: data)
                else { return false }
                return stored.id == snapshot.id
                    || (snapshot.operationID != nil && stored.operationID == snapshot.operationID)
            }
        if let removalActivity {
            guard let data = removalActivity.removalSnapshotData,
                  let storedSnapshot = try? JSONDecoder().decode(RemovedCardSnapshot.self, from: data) else {
                throw CollectionStoreError.missingRemovalSnapshot(removalActivity.id)
            }
            try restore(storedSnapshot, removalActivity: removalActivity)
        } else {
            try restore(snapshot, removalActivity: nil)
        }
    }

    private func restore(
        _ snapshot: RemovedCardSnapshot,
        removalActivity: CollectionActivity?
    ) throws {
        do {
            try requireMaintainableGame(snapshot.game)
            var snapshot = snapshot
            if let canonicalKey = try canonicalKeyForLegacyRow(snapshot.collectionKey) {
                snapshot.collectionKey = canonicalKey
                if snapshot.magicTreatmentIDsRaw?.isEmpty ?? true {
                    snapshot.magicTreatmentIDsRaw = MagicTreatmentKeyCodec
                        .collectionTreatmentIDs(from: canonicalKey)
                }
            }
            let existing = try card(
                forAnyKey: snapshot.collectionKey,
                magicTreatmentIDsRaw: snapshot.magicTreatmentIDsRaw ?? []
            )
            guard snapshot.quantity > 0 else {
                throw CollectionStoreError.restoreConflict("snapshot has no copies")
            }
            if existing != nil, removalActivity == nil || snapshot.operationID == nil {
                // A legacy snapshot has no disposal event with which to prove
                // that an existing row is merely a surviving sibling copy.
                // Treat it conservatively as a re-acquisition.
                throw CollectionStoreError.restoreConflict(
                    "\(snapshot.collectionKey) was acquired again"
                )
            }
            if removalActivity != nil, let operationID = snapshot.operationID {
                // A row can still exist because this removal took only the
                // copies claimed by one entry while sibling copies remained.
                // A missing row can also mean a later acquisition was removed.
                // Check the ledger in both cases so restoring an older removal
                // cannot bring the same physical copy back a second time.
                let removalEvents = try ledger.events(forOperationID: operationID)
                let removalRecordedAt = removalEvents.map(\.recordedAt).max() ?? .distantPast
                let wasReacquired = Self.positionWasReacquired(
                    events: try ledger.events(collectionKey: snapshot.collectionKey), since: removalRecordedAt)
                guard !wasReacquired else {
                    throw CollectionStoreError.restoreConflict(
                        "\(snapshot.collectionKey) was acquired again"
                    )
                }
            }
            if let removalActivity, let operationID = snapshot.operationID {
                guard removalActivity.ledgerOperationIDs == [operationID] else {
                    throw CollectionStoreError.invalidLedgerOperation(operationID)
                }
            }
            if let removalActivity {
                guard removalActivity.remainingQuantity == removalActivity.claimedQuantity else {
                    throw CollectionStoreError.activityAlreadyResolved(removalActivity.id)
                }
                guard Date.now.timeIntervalSince(removalActivity.occurredAt)
                    <= CollectionActivity.restoreWindow else {
                    throw CollectionStoreError.restoreConflict("removal is outside the restore window")
                }
            } else if let operationID = snapshot.operationID {
                let removalEvents = try ledger.events(forOperationID: operationID)
                let removalRecordedAt = removalEvents.map(\.recordedAt).max() ?? .distantPast
                guard Date.now.timeIntervalSince(removalRecordedAt)
                    <= CollectionActivity.restoreWindow else {
                    throw CollectionStoreError.restoreConflict("removal is outside the restore window")
                }
            }

            var restoredLineage: [UUID] = []
            if let operationID = snapshot.operationID {
                let lineage = try preflightLineage([operationID])
                guard lineage.count == 1,
                      lineage[0].1.count == 1,
                      lineage[0].1[0].kind == .dispose,
                      lineage[0].1[0].collectionKey == snapshot.collectionKey,
                      abs(lineage[0].1[0].deltaQuantity) == snapshot.quantity else {
                    throw CollectionStoreError.invalidLedgerOperation(operationID)
                }
                restoredLineage = try reverseLineage(lineage)
            } else {
                let restoredOperationID = UUID()
                try snapshot.reinsert(in: context)
                guard let row = try card(
                    forAnyKey: snapshot.collectionKey,
                    magicTreatmentIDsRaw: snapshot.magicTreatmentIDsRaw ?? []
                ) else {
                    throw CollectionStoreError.missingDestinationRow(snapshot.collectionKey)
                }
                try requireAppended(
                    ledger.record(
                        row,
                        kind: .recordExisting,
                        source: .correction,
                        deltaQuantity: snapshot.quantity,
                        operationID: restoredOperationID
                    )
                )
                restoredLineage = [restoredOperationID]
            }

            if snapshot.operationID != nil {
                try snapshot.reinsert(in: context)
            }
            guard let restoredCard = try card(
                forAnyKey: snapshot.collectionKey,
                magicTreatmentIDsRaw: snapshot.magicTreatmentIDsRaw ?? []
            ) else {
                throw CollectionStoreError.missingDestinationRow(snapshot.collectionKey)
            }
            _ = try appendActivity(
                restoredCard,
                source: .correction,
                kind: .restored,
                deltaQuantity: snapshot.quantity,
                ledgerOperationIDs: restoredLineage
            )
            if let removalActivity {
                removalActivity.resolvedQuantity = removalActivity.claimedQuantity
            }
            try commit()
        } catch {
            context.rollback()
            throw error
        }
    }

    private func uniqueCard(forKey key: String) throws -> CollectedCard? {
        let rows = try cards(forKey: key)
        guard rows.count > 1 else { return rows.first }
        return try mergeCollectionRows(rows, canonicalKey: key)
    }

    /// Scanned ownership keys predate finish identity and stay stable during
    /// corrections. Aggregate by the current physical facts, including unknown
    /// finish, rather than assuming that a matching key still means that finish.
    private func certlessScannedGradedCard(
        game: CardGame,
        underlyingProviderID: String,
        company: GradingCompany,
        grade: CardGrade,
        variantID: String?,
        pokemonPrintRun: PokemonPrintRun?,
        treatmentIDs: [String]
    ) throws -> CollectedCard? {
        let prefix = CollectedCard.scannedGradedCollectionKey(
            game: game, underlyingPrintingID: underlyingProviderID,
            company: company, grade: grade, certificationNumber: nil
        )
        let gradedKind = CollectionItemKind.gradedCard.rawValue
        let expectedTreatments = Set(MagicTreatmentKeyCodec.canonicalIDs(from: treatmentIDs))
        let rows = try context.fetch(FetchDescriptor<CollectedCard>(
            predicate: #Predicate {
                $0.itemKindRaw == gradedKind && $0.certificationNumber == nil
                    && $0.collectionKey.starts(with: prefix)
            },
            sortBy: [SortDescriptor(\CollectedCard.collectionKey)]
        ))
        guard let existing = rows.first(where: {
            $0.cardGame == game && $0.gradingCompany == company
                && $0.gradeRaw == grade.value && $0.gradeLabel == grade.label
                && $0.gradingQualifier == grade.qualifier
                && $0.variantID == variantID && $0.pokemonPrintRun == pokemonPrintRun
                && Set(MagicTreatmentKeyCodec.canonicalIDs(from: $0.magicTreatmentIDsRaw)) == expectedTreatments
        }) else { return nil }
        return try uniqueCard(forAnyKey: existing.collectionKey, magicTreatmentIDsRaw: treatmentIDs)
    }

    /// Old certless keys did not encode the run. Only an explicit matching
    /// stored run proves that such a row represents this incoming printing.
    private func certlessGradedCard(
        forKey key: String,
        legacyKey: String,
        pokemonPrintRun: PokemonPrintRun?,
        treatmentIDs: [String]
    ) throws -> CollectedCard? {
        if let row = try uniqueCard(forAnyKey: key, magicTreatmentIDsRaw: treatmentIDs) {
            return row
        }
        guard let pokemonPrintRun, legacyKey != key,
              let legacy = try uniqueCard(forAnyKey: legacyKey, magicTreatmentIDsRaw: treatmentIDs),
              legacy.pokemonPrintRunRaw == pokemonPrintRun.rawValue else { return nil }
        return legacy
    }

    private func uniqueCard(
        forAnyKey key: String,
        magicTreatmentIDsRaw: [String] = []
    ) throws -> CollectedCard? {
        try card(
            forAnyKey: key,
            magicTreatmentIDsRaw: magicTreatmentIDsRaw
        )
    }

    /// Removes every owned card while leaving catalog and price data alone.
    /// Each position gets its own snapshot and history row, while the whole
    /// destructive action still commits once.
    @discardableResult
    func deleteAll(
        shouldContinue: StorageGenerationContinuation? = nil
    ) throws -> Bool {
        do {
            guard shouldContinue?() ?? true else { return false }
            let physicalCards = try context.fetch(FetchDescriptor<CollectedCard>())
            for row in physicalCards { try requireMaintainableGame(row.cardGame) }
            let projection = LogicalCollection.project(cards: physicalCards, ledger: ledger)
            let collectionKeyAliases = LogicalCollection.readThroughAliases(
                projection: projection,
                eventKeys: Set(ledger.read().events.map(\.collectionKey))
            )
            let occurredAt = Date.now
            for position in projection.positions {
                guard shouldContinue?() ?? true else {
                    context.rollback()
                    return false
                }
                // If another device already rekeyed the ledger, address the
                // position through that canonical key so the row is repaired as
                // part of this deletion. This also keeps delete-all from
                // invoking the per-row legacy prefix probe for every card.
                let writeKey = collectionKeyAliases.first {
                    $0.value == position.collectionKey
                }?.key ?? position.collectionKey
                guard let card = try self.card(
                    forAnyKey: writeKey,
                    magicTreatmentIDsRaw: position.representative.magicTreatmentIDsRaw,
                    // `readThroughAliases` above is the bulk identity index
                    // for this destructive operation. Avoid rebuilding the
                    // prefix-scan alias search for every position.
                    resolveLegacyIdentity: false
                ) else {
                    throw CollectionStoreError.missingDestinationRow(position.collectionKey)
                }
                let quantity = card.quantity
                var snapshot = RemovedCardSnapshot(card: card)
                snapshot.removedAt = occurredAt
                let operationID = UUID()
                try requireAppended(
                    ledger.record(
                        card,
                        kind: .dispose,
                        source: .correction,
                        deltaQuantity: -quantity,
                        operationID: operationID,
                        occurredAt: occurredAt
                    )
                )
                snapshot.operationID = operationID
                _ = try appendActivity(
                    card,
                    source: .correction,
                    kind: .removed,
                    deltaQuantity: -quantity,
                    ledgerOperationIDs: [operationID],
                    occurredAt: occurredAt,
                    removalSnapshot: snapshot
                )
                for activity in try activities(forKey: card.collectionKey)
                    where activity.kind.hasQuantityClaim && activity.remainingQuantity > 0 {
                    activity.resolvedQuantity = activity.claimedQuantity
                }
                context.delete(card)
            }
            guard shouldContinue?() ?? true else {
                context.rollback()
                return false
            }
            try commit(shouldContinue: shouldContinue)
            return true
        } catch is CancellationError where !(shouldContinue?() ?? true) {
            context.rollback()
            return false
        } catch {
            context.rollback()
            throw error
        }
    }

    /// SwiftData commits the ownership mutation, ledger rows, activity, and
    /// price metadata in one store transaction. On any persistence failure the
    /// in-memory context is rolled back before the error reaches the caller, so
    /// a later unrelated save cannot accidentally commit a half-failed action.
    private func commit(savesChanges: Bool = true,
                        shouldContinue: StorageGenerationContinuation? = nil) throws {
        try validatePendingGameWrites()
        guard shouldContinue?() ?? true else { throw CancellationError() }
        guard savesChanges else { return }
        if CollectionWriteSerializer.enforcesOwnershipRule {
            assert(
                CollectionWriteSerializer.isHeldByCurrentThread,
                "Collection ownership changes must use CollectionWriteSerializer"
            )
        }
        do {
            #if DEBUG
            try beforeSaveForTesting?(context)
            #endif
            try context.save()
            LocalArtworkOverrideRekeyer.removePendingFilesAfterSave(in: context)
            session.invalidate()
        } catch {
            context.rollback()
            LocalArtworkOverrideRekeyer.discardPendingFilesAfterRollback(in: context)
            throw error
        }
    }

    /// Clears the interactive alias memo after a successful save performed by
    /// a bulk or repair path that owns the context directly.
    func invalidateIdentityAliasCache() {
        session.invalidate()
    }

    /// Moves one copy from the variant it was recorded as to the one it really
    /// is. A different variant is a different physical object, so this is a move
    /// between rows rather than an edit in place.
    @discardableResult
    func recordVariantCorrection(
        for card: IdentifiedCard,
        from current: PhysicalVariant?,
        to corrected: ResolvedVariant,
        pokemonPrintRun: PokemonPrintRun? = nil,
        previousCollectionKey: String? = nil,
        previousLedgerOperationIDs: [UUID] = [],
        activityID: UUID? = nil,
        quantity: Int = 1,
        source: CollectionActivitySource = .correction
    ) throws -> CollectionMutation? {
        guard current != corrected.variant else { return nil }
        return try moveScannedCopy(
            from: card, variant: current, printRun: pokemonPrintRun,
            previousCollectionKey: previousCollectionKey, previousLedgerOperationIDs: previousLedgerOperationIDs,
            activityID: activityID, quantity: quantity, source: source,
            to: card, resolved: corrected, pokemonPrintRun: pokemonPrintRun, replacement: nil
        )
    }

    /// How a scanned copy that becomes a different card is admitted.
    struct IdentityReplacement: Equatable, Sendable {
        var setReleaseOrder: Int?
    }

    /// Moves one scanned copy to a different card, for a scan that picked the
    /// wrong card. Like a finish correction it keeps the copy's acquisition
    /// activity, date added and ledger lineage, and records a correction rather
    /// than a removal and an addition. Unlike one, the identity comparison
    /// covers the whole card, so a swap that keeps the finish (Normal Pikachu
    /// to Normal Raichu) is a real change, and the new finish is checked
    /// against the new printing. The caller checks catalog admission of the new
    /// card; the save re-checks every changed row.
    ///
    /// Returns nil when the scanned copy is no longer in the collection.
    @discardableResult
    func replaceIdentity(
        of previousCard: IdentifiedCard,
        variant previousVariant: PhysicalVariant?,
        printRun previousPrintRun: PokemonPrintRun?,
        previousCollectionKey: String,
        previousLedgerOperationIDs: [UUID],
        activityID: UUID?,
        with card: IdentifiedCard,
        resolved: ResolvedVariant,
        pokemonPrintRun: PokemonPrintRun?,
        setReleaseOrder: Int? = nil,
        quantity: Int = 1
    ) throws -> CollectionMutation? {
        try moveScannedCopy(
            from: previousCard, variant: previousVariant, printRun: previousPrintRun,
            previousCollectionKey: previousCollectionKey, previousLedgerOperationIDs: previousLedgerOperationIDs,
            activityID: activityID, quantity: quantity, source: .correction,
            to: card, resolved: resolved, pokemonPrintRun: pokemonPrintRun,
            replacement: IdentityReplacement(setReleaseOrder: setReleaseOrder)
        )
    }

    /// The one implementation behind a scanner finish correction and an
    /// identity replacement. `replacement` is nil for a finish correction.
    private func moveScannedCopy(
        from previousCard: IdentifiedCard,
        variant current: PhysicalVariant?,
        printRun previousPrintRun: PokemonPrintRun?,
        previousCollectionKey: String?,
        previousLedgerOperationIDs: [UUID],
        activityID: UUID?,
        quantity: Int,
        source: CollectionActivitySource,
        to card: IdentifiedCard,
        resolved corrected: ResolvedVariant,
        pokemonPrintRun: PokemonPrintRun?,
        replacement: IdentityReplacement?
    ) throws -> CollectionMutation? {
        guard quantity > 0, quantity <= CollectionQuantityLimits.maximum else {
            throw CollectionStoreError.insufficientQuantity(card.providerID)
        }

        do {
        let previousBaseKey = previousCard.collectionKey(variant: current)
        try requireMaintainableGame(previousCard.game)
        let requestedPreviousKey = previousCollectionKey
            ?? previousPrintRun.map { "\(previousBaseKey)@\($0.rawValue)" }
            ?? previousBaseKey
        let previousTreatmentIDs = previousCard.magicTreatments(for: current)
        // A stale scanner entry can outlive the collection row it was created
        // from (for example, the row may have been removed on another screen or
        // device). Do not manufacture the destination row and then record a
        // `-1` correction for a source that is no longer present: that leaves
        // the ledger permanently ahead of the collection and triggers the
        // reconciliation warning on the next portfolio pass.
        guard let previous = try self.card(
            forAnyKey: requestedPreviousKey,
            magicTreatmentIDsRaw: previousTreatmentIDs.map(\.id)
        ) else { return nil }
        try requireMaintainableGame(previous.cardGame)
        if replacement != nil {
            // Slabs carry a cert, label and graded quote that a card swap
            // would have to move too; reports change only through their flow.
            guard previous.itemKind == .rawCard else { throw CollectionStoreError.identityReplacementUnavailable }
            guard !previous.hasReport else { throw CollectionStoreError.reportRowProtected }
            guard card.game == previous.cardGame else { throw CollectionStoreError.identityReplacementUnavailable }
            guard !isSameIdentity(previous, as: card, variant: corrected.variant, printRun: pokemonPrintRun) else {
                throw CollectionStoreError.identityUnchanged
            }
            try requireSupportedVariant(game: card.game, printingID: card.providerID, variant: corrected.variant)
        } else {
            try requireSupportedVariantCorrection(for: previous, to: corrected.variant)
        }
        let previousKey = previous.collectionKey

        let candidates = try activities(forKey: previousKey)
            .filter {
                $0.kind.hasQuantityClaim
                    && $0.signedQuantity > 0
                    && $0.remainingQuantity >= quantity
            }
        let activityToRetarget: CollectionActivity?
        if let activityID {
            let selected = try activity(id: activityID)
            guard selected.collectionKey == previousKey else {
                throw CollectionStoreError.missingActivity(activityID)
            }
            guard selected.kind.hasQuantityClaim, selected.signedQuantity > 0 else {
                throw CollectionStoreError.invalidActivity(activityID)
            }
            guard previousLedgerOperationIDs.isEmpty
                    || selected.ledgerOperationIDs.isEmpty
                    || selected.ledgerOperationIDs == previousLedgerOperationIDs else {
                throw CollectionStoreError.invalidLedgerOperation(activityID)
            }
            activityToRetarget = selected
        } else if !previousLedgerOperationIDs.isEmpty {
            activityToRetarget = candidates.first {
                $0.ledgerOperationIDs == previousLedgerOperationIDs
            }
        } else {
            activityToRetarget = candidates.max(by: { $0.occurredAt < $1.occurredAt })
        }
        guard let activityToRetarget else { return nil }
        guard activityToRetarget.collectionKey == previousKey else {
            throw CollectionStoreError.missingActivity(activityToRetarget.id)
        }
        guard activityToRetarget.remainingQuantity == quantity else {
            throw CollectionStoreError.insufficientQuantity(previousKey)
        }
        guard previous.quantity >= quantity else {
            throw CollectionStoreError.insufficientQuantity(previousKey)
        }
        let operationIDs = activityToRetarget.ledgerOperationIDs.isEmpty
            ? previousLedgerOperationIDs
            : activityToRetarget.ledgerOperationIDs
        _ = try preflightLineage(
            operationIDs,
            expectedCollectionKey: previousKey,
            expectedQuantity: quantity
        )

        // Graded corrections share the claim-aware transaction below. A
        // certless holding can represent more than this scanner acquisition.
        if previous.itemKind == .gradedCard {
            activityToRetarget.ledgerOperationIDs = operationIDs
            return try recordVariantCorrection(for: previous, to: corrected,
                claims: [.init(activityID: activityToRetarget.id, quantity: quantity)],
                source: source, mode: .visibleCorrection)
        }

        // Read the outgoing side's price key before the row is decremented or
        // deleted — afterwards there is nothing left to ask.
        let previousPriceStorageKey = ledger.priceStorageKey(for: previous)
        let preservesSourceArtwork = previous.quantity > quantity
        if previous.quantity == quantity {
            context.delete(previous)
        } else {
            previous.quantity -= quantity
            clearPendingCatalogFinish(on: previous)
        }

        let mutation = try add(
            card,
            resolved: corrected,
            source: source,
            pokemonPrintRun: pokemonPrintRun,
            // A replacement is the collector's own pick from the catalog, so
            // it is admitted and merged the way a Browse addition is.
            identityResolution: replacement == nil ? .printedIdentifier : .catalogSelected,
            setReleaseOrder: replacement?.setReleaseOrder,
            matchCatalogAliases: replacement != nil,
            quantity: quantity,
            writesInventoryEvent: false,
            savesChanges: false
        )
        if replacement != nil, mutation.collectionKey == previousKey {
            // Only reachable through an alias that resolves back to the source.
            throw CollectionStoreError.identityUnchanged
        }
        try LocalArtworkOverrideRekeyer.rekey(
            from: previousKey,
            to: mutation.collectionKey,
            preservingSource: preservesSourceArtwork,
            destinationPolicy: .preserveExisting,
            in: context
        )

        // Two legs, one operation: −1 of the wrong identity and +1 of the right
        // one. Later price movement then follows the corrected identity by
        // itself, and the pair is what makes undo a group inversion.
        let correctionOperationID = UUID()
        guard let correctedRow = try uniqueCard(forKey: mutation.collectionKey) else {
            throw CollectionStoreError.missingDestinationRow(mutation.collectionKey)
        }
        clearPendingCatalogFinish(on: correctedRow)
        let correction = ledger.recordCorrection(
            fromCollectionKey: previousKey,
            fromPriceStorageKey: previousPriceStorageKey,
            toCard: correctedRow,
            source: source,
            quantity: quantity,
            operationID: correctionOperationID
        )
        for outcome in [correction.from, correction.to] {
            switch outcome {
            case .appended:
                break
            case .duplicate:
                throw CollectionStoreError.ledgerConflict("correction leg already exists")
            case let .conflict(defect):
                throw CollectionStoreError.ledgerConflict(defect.detail)
            case let .unreadableStore(defect):
                throw CollectionStoreError.ledgerConflict(defect.detail)
            }
        }

        guard let correctedCard = try uniqueCard(forKey: mutation.collectionKey) else {
            throw CollectionStoreError.missingDestinationRow(mutation.collectionKey)
        }

        // Remove the provisional correction event created by `add`, then move
        // the original acquisition event to the corrected row so history has
        // neither an orphan nor an extra card addition.
        if let provisionalID = mutation.activityID {
            let descriptor = FetchDescriptor<CollectionActivity>(
                predicate: #Predicate { $0.id == provisionalID }
            )
            if let provisional = try context.fetch(descriptor).first {
                context.delete(provisional)
            }
        }
        activityToRetarget.collectionKey = correctedCard.collectionKey
        activityToRetarget.name = correctedCard.name
        activityToRetarget.setName = correctedCard.setName
        activityToRetarget.setCode = correctedCard.setCode
        activityToRetarget.cardNumber = correctedCard.cardNumber
        activityToRetarget.variantID = correctedCard.variantID
        activityToRetarget.variantLabel = correctedCard.variantLabel
        activityToRetarget.magicTreatmentIDsRaw = correctedCard.magicTreatmentIDsRaw
        activityToRetarget.magicTreatmentQualifiersJSON = correctedCard.magicTreatmentQualifiersJSON
        activityToRetarget.magicContentKindRaw = correctedCard.magicContentKindRaw
        activityToRetarget.pokemonPrintRunRaw = correctedCard.pokemonPrintRunRaw
        activityToRetarget.correctedAt = .now
        activityToRetarget.ledgerOperationIDs = operationIDs + [correctionOperationID]
        _ = try appendActivity(
            correctedCard,
            source: source,
            kind: .corrected,
            deltaQuantity: 0,
            ledgerOperationIDs: [correctionOperationID]
        )
        try commit()

        return CollectionMutation(
            collectionKey: mutation.collectionKey,
            activityID: activityToRetarget.id,
            didInsert: mutation.didInsert,
            ledgerOperationIDs: operationIDs + [correctionOperationID]
        )
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Variant correction from an existing collection row. The stored row
    /// already contains the catalog metadata, so this overload shares the same
    /// preflight and transaction rules without reconstructing a provider
    /// response in a view or refresh worker.
    @discardableResult
    func recordVariantCorrection(
        for card: CollectedCard,
        to corrected: ResolvedVariant,
        activityID: UUID,
        quantity: Int,
        source: CollectionActivitySource = .correction
    ) throws -> CollectionMutation? {
        guard quantity > 0, corrected.variant != card.variant else { return nil }
        // A report's identity changes only through its link or undo.
        guard !card.hasReport else { throw CollectionStoreError.reportRowProtected }

        do {
            try requireMaintainableGame(card.cardGame)
            guard let previous = try self.card(
                forAnyKey: card.collectionKey,
                magicTreatmentIDsRaw: card.magicTreatmentIDs(for: card.variant)
            ) else {
                throw CollectionStoreError.missingDestinationRow(card.collectionKey)
            }
            try requireMaintainableGame(previous.cardGame)
            try requireSupportedVariantCorrection(for: previous, to: corrected.variant)
            let previousKey = previous.collectionKey
            let activityToRetarget = try activity(id: activityID)
            guard activityToRetarget.collectionKey == previousKey,
                  activityToRetarget.kind.hasQuantityClaim,
                  activityToRetarget.signedQuantity > 0 else {
                throw CollectionStoreError.invalidActivity(activityID)
            }
            guard activityToRetarget.remainingQuantity == quantity else {
                throw CollectionStoreError.insufficientQuantity(previousKey)
            }
            let operationIDs = activityToRetarget.ledgerOperationIDs
            _ = try preflightLineage(
                operationIDs,
                expectedCollectionKey: previousKey,
                expectedQuantity: quantity
            )
            guard previous.quantity >= quantity else {
                throw CollectionStoreError.insufficientQuantity(previousKey)
            }

            if previous.itemKind == .gradedCard {
                return try recordVariantCorrection(for: previous, to: corrected,
                    claims: [.init(activityID: activityToRetarget.id, quantity: quantity)],
                    source: source, mode: .visibleCorrection)
            }

            let parts = previous.collectionKey.split(separator: "@", maxSplits: 1)
            let base = parts.first.map(String.init) ?? previous.collectionKey
            let runSuffix = parts.dropFirst().first.map { "@\($0)" } ?? ""
            let identityBase = base.split(separator: "#", maxSplits: 1).first.map(String.init) ?? base
            let correctedTreatmentEvidence = MagicTreatmentEvidence(
                treatments: previous.magicTreatmentIDs(for: corrected.variant)
                    .compactMap(MagicTreatment.init(id:)),
                qualifiers: previous.magicTreatmentQualifiers
            )
            let correctedTreatments = correctedTreatmentEvidence.treatments
            let correctedTreatmentIDs = MagicTreatmentKeyCodec.storedIDs(
                from: correctedTreatments
            )
            let correctedTreatmentQualifiers = Dictionary(uniqueKeysWithValues: correctedTreatments.compactMap { treatment in
                correctedTreatmentEvidence.qualifier(for: treatment).map { (treatment.id, $0) }
            })
            let destinationKey = MagicTreatmentKeyCodec.finishQualifiedCollectionKey(
                base: identityBase,
                game: previous.cardGame,
                finish: corrected.variant,
                rawTreatmentIDs: correctedTreatmentIDs
            ) + runSuffix
            guard destinationKey != previous.collectionKey else {
                throw CollectionStoreError.invalidActivity(activityID)
            }
            try LocalArtworkOverrideRekeyer.rekey(
                from: previousKey,
                to: destinationKey,
                preservingSource: previous.quantity > quantity,
                destinationPolicy: .preserveExisting,
                in: context
            )
            let previousPriceStorageKey = ledger.priceStorageKey(for: previous)
            let previousSnapshot = RemovedCardSnapshot(card: previous, quantity: quantity)
            if previous.quantity == quantity {
                context.delete(previous)
            } else {
                previous.quantity -= quantity
                clearPendingCatalogFinish(on: previous)
            }

            let correctedRow: CollectedCard
            if let existing = try self.card(
                forAnyKey: destinationKey,
                magicTreatmentIDsRaw: correctedTreatmentIDs
            ) {
                existing.quantity = try CollectionQuantityLimits.checkedAdd(existing.quantity, quantity)
                if existing.magicTreatmentIDsRaw.isEmpty {
                    existing.magicTreatmentIDsRaw = correctedTreatmentIDs
                }
                if existing.magicTreatmentQualifiersJSON == nil {
                    existing.magicTreatmentQualifiers = correctedTreatmentQualifiers
                }
                existing.variantID = corrected.variant?.id
                existing.variantLabel = corrected.variant?.label
                let provenanceRank: (VariantResolution) -> Int = { resolution in
                    switch resolution {
                    case .userConfirmed, .imported, .linkedFromReport: return 3
                    case .finishLock, .printedLabel: return 2
                    case .uniqueInCatalog, .deterministicSetRule: return 1
                    case .catalogSilent: return 0
                    }
                }
                if source == .correction
                    || provenanceRank(corrected.resolution)
                        >= provenanceRank(existing.variantResolution ?? .catalogSilent) {
                    existing.variantResolutionRaw = corrected.resolution.rawValue
                }
                clearPendingCatalogFinish(on: existing)
                correctedRow = existing
            } else {
                let inserted = CollectedCard(
                    collectionKey: destinationKey,
                    game: previousSnapshot.game,
                    providerID: previousSnapshot.providerID,
                    name: previousSnapshot.name,
                    setName: previousSnapshot.setName,
                    setCode: previousSnapshot.setCode,
                    cardNumber: previousSnapshot.cardNumber,
                    rarity: previousSnapshot.rarity,
                    imageURL: previousSnapshot.imageURL,
                    thumbnailURL: previousSnapshot.thumbnailURL,
                    variant: corrected.variant,
                    variantResolution: corrected.resolution,
                    identityResolution: previousSnapshot.identityResolution,
                    setReleaseOrder: previousSnapshot.setReleaseOrder,
                    quantity: quantity,
                    dateAdded: previousSnapshot.dateAdded,
                    magicTreatments: correctedTreatments,
                    magicTreatmentQualifiers: correctedTreatmentQualifiers
                )
                inserted.catalogProviderID = previousSnapshot.catalogProviderID
                inserted.tcgplayerURL = nil
                inserted.tcgplayerProductID = nil
                // A SKU is finish-specific just like the marketplace variant.
                // The correction must resolve the destination independently.
                inserted.tcgplayerSKUID = nil
                inserted.userArtworkFilename = previousSnapshot.userArtworkFilename
                inserted.itemKindRaw = previousSnapshot.itemKindRaw
                inserted.justTCGCardID = nil
                // The old marketplace variant is exact for the outgoing row;
                // carrying it over would price the corrected finish as the old
                // one during the next refresh.
                inserted.justTCGVariantID = nil
                inserted.justTCGAPIVersion = previousSnapshot.justTCGAPIVersion
                inserted.pokemonPrintRunRaw = previousSnapshot.pokemonPrintRunRaw
                inserted.magicTreatmentIDsRaw = correctedTreatmentIDs
                inserted.magicTreatmentQualifiersJSON = MagicTreatmentKeyCodec.encodeQualifiers(
                    correctedTreatmentQualifiers
                )
                inserted.magicContentKindRaw = previousSnapshot.magicContentKindRaw ?? MagicContentKind.regular.rawValue
                inserted.catalogMetadataCheckedAt = previousSnapshot.catalogMetadataCheckedAt
                inserted.catalogMetadataVersion = previousSnapshot.catalogMetadataVersion
                inserted.gradingCompanyRaw = previousSnapshot.gradingCompanyRaw
                inserted.gradeRaw = previousSnapshot.gradeRaw
                inserted.gradeLabel = previousSnapshot.gradeLabel
                inserted.gradingQualifier = previousSnapshot.gradingQualifier
                inserted.certificationNumber = previousSnapshot.certificationNumber
                inserted.marketRegionRaw = previousSnapshot.marketRegionRaw
                clearPendingCatalogFinish(on: inserted)
                context.insert(inserted)
                correctedRow = inserted
            }

            let correctionOperationID = UUID()
            let correction = ledger.recordCorrection(
                fromCollectionKey: previousSnapshot.collectionKey,
                fromPriceStorageKey: previousPriceStorageKey,
                toCard: correctedRow,
                source: source,
                quantity: quantity,
                operationID: correctionOperationID
            )
            try requireAppended(correction.from)
            try requireAppended(correction.to)

            activityToRetarget.collectionKey = correctedRow.collectionKey
            activityToRetarget.name = correctedRow.name
            activityToRetarget.setName = correctedRow.setName
            activityToRetarget.setCode = correctedRow.setCode
            activityToRetarget.cardNumber = correctedRow.cardNumber
            activityToRetarget.variantID = correctedRow.variantID
            activityToRetarget.variantLabel = correctedRow.variantLabel
            activityToRetarget.magicTreatmentIDsRaw = correctedRow.magicTreatmentIDsRaw
            activityToRetarget.magicTreatmentQualifiersJSON = correctedRow.magicTreatmentQualifiersJSON
            activityToRetarget.pokemonPrintRunRaw = correctedRow.pokemonPrintRunRaw
            activityToRetarget.correctedAt = .now
            activityToRetarget.ledgerOperationIDs = operationIDs + [correctionOperationID]
            _ = try appendActivity(
                correctedRow,
                source: source,
                kind: .corrected,
                deltaQuantity: 0,
                ledgerOperationIDs: [correctionOperationID]
            )
            try commit()

            return CollectionMutation(
                collectionKey: correctedRow.collectionKey,
                activityID: activityToRetarget.id,
                didInsert: false,
                ledgerOperationIDs: operationIDs + [correctionOperationID]
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Value-only entry point for async/UI callers. The row is resolved in the
    /// current write context so a model object captured before a suspension
    /// point is never used as the basis for a correction.
    @discardableResult
    func recordVariantCorrection(
        forCollectionKey collectionKey: String,
        magicTreatmentIDsRaw: [String] = [],
        to corrected: ResolvedVariant,
        activityID: UUID,
        quantity: Int,
        source: CollectionActivitySource = .correction,
        catalogCard: IdentifiedCard? = nil
    ) throws -> CollectionMutation? {
        guard let card = try self.card(
            forAnyKey: collectionKey,
            magicTreatmentIDsRaw: magicTreatmentIDsRaw
        ) else {
            throw CollectionStoreError.missingDestinationRow(collectionKey)
        }
        if let catalogCard {
            guard catalogCard.game == card.cardGame,
                  catalogCard.providerID == (card.catalogProviderID ?? card.providerID),
                  let policy = gameRegistry.variantPolicy(for: card.cardGame),
                  policy.correctionOptions(for: catalogCard.variantEvidence)
                    .contains(where: { $0.id == corrected.variant?.id }) else {
                throw CatalogLookupError.invalidPrintingChoice
            }
        }
        return try recordVariantCorrection(
            for: card,
            to: corrected,
            activityID: activityID,
            quantity: quantity,
            source: source
        )
    }

    /// Moves a set of acquisition claims as one transaction. Catalog finish
    /// reconciliation passes every outstanding acquisition for the row so a
    /// failure cannot leave some copies under the old finish and others under
    /// the new one.
    @discardableResult
    func recordVariantCorrection(
        for card: CollectedCard,
        to corrected: ResolvedVariant,
        claims: [CollectionVariantCorrectionClaim],
        source: CollectionActivitySource,
        mode: CollectionVariantCorrectionMode,
        shouldContinue: StorageGenerationContinuation? = nil
    ) throws -> CollectionMutation? {
        guard !claims.isEmpty, corrected.variant != card.variant else { return nil }
        guard !card.hasReport else { throw CollectionStoreError.reportRowProtected }
        try requireMaintainableGame(card.cardGame)
        guard claims.allSatisfy({
            $0.quantity > 0 && $0.quantity <= CollectionQuantityLimits.maximum
        }), Set(claims.map(\.activityID)).count == claims.count else {
            throw CollectionStoreError.insufficientQuantity(card.collectionKey)
        }

        do {
            guard let previous = try self.card(
                forAnyKey: card.collectionKey,
                magicTreatmentIDsRaw: card.magicTreatmentIDs(for: card.variant)
            ) else {
                throw CollectionStoreError.missingDestinationRow(card.collectionKey)
            }
            let previousKey = previous.collectionKey
            guard corrected.variant != previous.variant else { return nil }
            try requireMaintainableGame(previous.cardGame)
            try requireSupportedVariantCorrection(for: previous, to: corrected.variant)
            guard mode != .quietBackfill
                    || (source == .catalogBackfill
                        && previous.variantID == nil
                        && (previous.variantResolution == nil || previous.variantResolution?.isAutomatic == true)
                        && corrected.variant != nil) else {
                throw CollectionStoreError.invalidActivity(claims[0].activityID)
            }

            var totalQuantity = 0
            var selected: [(claim: CollectionVariantCorrectionClaim, activity: CollectionActivity, operationIDs: [UUID])] = []
            for claim in claims {
                totalQuantity = try CollectionQuantityLimits.checkedAdd(totalQuantity, claim.quantity)
                let activity = try activity(id: claim.activityID)
                guard activity.collectionKey == previousKey,
                      activity.kind.hasQuantityClaim,
                      activity.signedQuantity > 0 else {
                    throw CollectionStoreError.invalidActivity(claim.activityID)
                }
                guard activity.remainingQuantity == claim.quantity else {
                    throw CollectionStoreError.insufficientQuantity(previousKey)
                }
                let operationIDs = activity.ledgerOperationIDs
                _ = try preflightLineage(
                    operationIDs,
                    expectedCollectionKey: previousKey,
                    expectedQuantity: claim.quantity
                )
                selected.append((claim, activity, operationIDs))
            }
            guard previous.quantity >= totalQuantity else {
                throw CollectionStoreError.insufficientQuantity(previousKey)
            }

            if previous.itemKind == .gradedCard {
                guard mode == .visibleCorrection,
                      previous.quantity == totalQuantity || previous.certificationNumber == nil else {
                    throw CollectionStoreError.invalidActivity(claims[0].activityID)
                }
            }

            // One slab (or all claims in a holding) can keep its identity. A
            // partial correction instead uses the existing split/ledger path,
            // leaving the other copies and their price evidence untouched.
            if previous.itemKind == .gradedCard, previous.quantity == totalQuantity {
                let previousPriceKey = ledger.priceStorageKey(for: previous)
                let selectedIDs = Set(selected.map { $0.activity.id })
                let hasOtherAcquisitions = try activities(forKey: previousKey).contains {
                    $0.kind.hasQuantityClaim && $0.signedQuantity > 0 && !selectedIDs.contains($0.id)
                }
                let preservesPriceHistory = previous.justTCGVariantID != nil || hasOtherAcquisitions
                try updateGradedVariantIdentity(
                    on: previous,
                    to: corrected.variant,
                    resolution: corrected.resolution,
                    migratesPriceLineage: !preservesPriceHistory
                )
                clearPendingCatalogFinish(on: previous)
                var operationIDs: [UUID] = []
                for entry in selected {
                    var correctedOperationIDs = entry.operationIDs
                    var correctionOperationIDs = entry.operationIDs
                    if preservesPriceHistory, previousPriceKey != ledger.priceStorageKey(for: previous) {
                        let correctionID = UUID()
                        let correction = ledger.recordCorrection(fromCollectionKey: previousKey,
                            fromPriceStorageKey: previousPriceKey, toCard: previous,
                            source: source, quantity: entry.claim.quantity, operationID: correctionID)
                        try requireAppended(correction.from)
                        try requireAppended(correction.to)
                        correctedOperationIDs.append(correctionID)
                        correctionOperationIDs = [correctionID]
                    }
                    entry.activity.variantID = previous.variantID
                    entry.activity.variantLabel = previous.variantLabel
                    entry.activity.correctedAt = .now
                    entry.activity.ledgerOperationIDs = correctedOperationIDs
                    operationIDs.append(contentsOf: correctedOperationIDs)
                    _ = try appendActivity(
                        previous,
                        source: source,
                        kind: .corrected,
                        deltaQuantity: 0,
                        ledgerOperationIDs: correctionOperationIDs
                    )
                }
                try commit(shouldContinue: shouldContinue)
                return CollectionMutation(
                    collectionKey: previousKey,
                    activityID: selected.first?.activity.id,
                    didInsert: false,
                    ledgerOperationIDs: operationIDs
                )
            }

            let parts = previousKey.split(separator: "@", maxSplits: 1)
            let base = parts.first.map(String.init) ?? previousKey
            let runSuffix = parts.dropFirst().first.map { "@\($0)" } ?? ""
            let identityBase = base.split(separator: "#", maxSplits: 1).first.map(String.init) ?? base
            let correctedTreatmentEvidence = MagicTreatmentEvidence(
                treatments: (previous.itemKind == .gradedCard
                    ? previous.magicTreatmentIDsRaw
                    : previous.magicTreatmentIDs(for: corrected.variant))
                    .compactMap(MagicTreatment.init(id:)),
                qualifiers: previous.magicTreatmentQualifiers
            )
            let correctedTreatments = correctedTreatmentEvidence.treatments
            let correctedTreatmentIDs = MagicTreatmentKeyCodec.storedIDs(from: correctedTreatments)
            let correctedTreatmentQualifiers = Dictionary(uniqueKeysWithValues: correctedTreatments.compactMap { treatment in
                correctedTreatmentEvidence.qualifier(for: treatment).map { (treatment.id, $0) }
            })
            let destinationKey: String
            if previous.itemKind == .gradedCard {
                var keyBase = identityBase
                var existing: CollectedCard?
                if let printingID = previous.underlyingPrintingID,
                   let company = previous.gradingCompany, let grade = previous.cardGrade {
                    keyBase = CollectedCard.scannedGradedCollectionKey(game: previous.cardGame,
                        underlyingPrintingID: printingID, company: company, grade: grade,
                        certificationNumber: nil, pokemonPrintRun: previous.pokemonPrintRun)
                    existing = try certlessScannedGradedCard(game: previous.cardGame,
                        underlyingProviderID: printingID, company: company, grade: grade,
                        variantID: corrected.variant?.id, pokemonPrintRun: previous.pokemonPrintRun,
                        treatmentIDs: correctedTreatmentIDs)
                }
                destinationKey = existing?.collectionKey ?? MagicTreatmentKeyCodec.appendCollectionSuffix(
                    to: "\(keyBase):holding:\(UUID().uuidString)", rawIDs: correctedTreatmentIDs)
            } else {
                destinationKey = MagicTreatmentKeyCodec.finishQualifiedCollectionKey(
                    base: identityBase,
                    game: previous.cardGame,
                    finish: corrected.variant,
                    rawTreatmentIDs: correctedTreatmentIDs
                ) + runSuffix
            }
            guard destinationKey != previousKey else {
                throw CollectionStoreError.invalidActivity(claims[0].activityID)
            }

            try LocalArtworkOverrideRekeyer.rekey(
                from: previousKey,
                to: destinationKey,
                preservingSource: previous.quantity > totalQuantity,
                destinationPolicy: .preserveExisting,
                in: context
            )
            let previousPriceStorageKey = ledger.priceStorageKey(for: previous)
            let previousSnapshot = RemovedCardSnapshot(card: previous, quantity: totalQuantity)
            if previous.quantity == totalQuantity {
                context.delete(previous)
            } else {
                previous.quantity -= totalQuantity
                clearPendingCatalogFinish(on: previous)
            }

            let correctedRow: CollectedCard
            let didInsert: Bool
            if let existing = try self.card(
                forAnyKey: destinationKey,
                magicTreatmentIDsRaw: correctedTreatmentIDs
            ) {
                existing.quantity = try CollectionQuantityLimits.checkedAdd(
                    existing.quantity,
                    totalQuantity
                )
                if existing.magicTreatmentIDsRaw.isEmpty {
                    existing.magicTreatmentIDsRaw = correctedTreatmentIDs
                }
                if existing.magicTreatmentQualifiersJSON == nil {
                    existing.magicTreatmentQualifiers = correctedTreatmentQualifiers
                }
                existing.variantID = corrected.variant?.id
                existing.variantLabel = corrected.variant?.label
                let provenanceRank: (VariantResolution) -> Int = { resolution in
                    switch resolution {
                    case .userConfirmed, .imported, .linkedFromReport: return 3
                    case .finishLock, .printedLabel: return 2
                    case .uniqueInCatalog, .deterministicSetRule: return 1
                    case .catalogSilent: return 0
                    }
                }
                if source == .correction
                    || provenanceRank(corrected.resolution)
                        >= provenanceRank(existing.variantResolution ?? .catalogSilent) {
                    existing.variantResolutionRaw = corrected.resolution.rawValue
                }
                clearPendingCatalogFinish(on: existing)
                correctedRow = existing
                didInsert = false
            } else {
                let inserted = CollectedCard(
                    collectionKey: destinationKey,
                    game: previousSnapshot.game,
                    providerID: previous.itemKind == .gradedCard ? destinationKey : previousSnapshot.providerID,
                    name: previousSnapshot.name,
                    setName: previousSnapshot.setName,
                    setCode: previousSnapshot.setCode,
                    cardNumber: previousSnapshot.cardNumber,
                    rarity: previousSnapshot.rarity,
                    imageURL: previousSnapshot.imageURL,
                    thumbnailURL: previousSnapshot.thumbnailURL,
                    variant: corrected.variant,
                    variantResolution: corrected.resolution,
                    identityResolution: previousSnapshot.identityResolution,
                    setReleaseOrder: previousSnapshot.setReleaseOrder,
                    quantity: totalQuantity,
                    dateAdded: previousSnapshot.dateAdded,
                    magicTreatments: correctedTreatments,
                    magicTreatmentQualifiers: correctedTreatmentQualifiers
                )
                inserted.catalogProviderID = previousSnapshot.catalogProviderID
                inserted.tcgplayerURL = nil
                inserted.tcgplayerProductID = nil
                // A finish-specific marketplace handle belongs to the outgoing
                // row. The corrected finish must be resolved independently.
                inserted.tcgplayerSKUID = nil
                inserted.userArtworkFilename = previousSnapshot.userArtworkFilename
                inserted.itemKindRaw = previousSnapshot.itemKindRaw
                inserted.justTCGCardID = nil
                inserted.justTCGVariantID = nil
                inserted.justTCGAPIVersion = previousSnapshot.justTCGAPIVersion
                inserted.pokemonPrintRunRaw = previousSnapshot.pokemonPrintRunRaw
                inserted.magicTreatmentIDsRaw = correctedTreatmentIDs
                inserted.magicTreatmentQualifiersJSON = MagicTreatmentKeyCodec.encodeQualifiers(
                    correctedTreatmentQualifiers
                )
                inserted.magicContentKindRaw = previousSnapshot.magicContentKindRaw ?? MagicContentKind.regular.rawValue
                inserted.catalogMetadataCheckedAt = previousSnapshot.catalogMetadataCheckedAt
                inserted.catalogMetadataVersion = previousSnapshot.catalogMetadataVersion
                inserted.gradingCompanyRaw = previousSnapshot.gradingCompanyRaw
                inserted.gradeRaw = previousSnapshot.gradeRaw
                inserted.gradeLabel = previousSnapshot.gradeLabel
                inserted.gradingQualifier = previousSnapshot.gradingQualifier
                inserted.certificationNumber = previousSnapshot.certificationNumber
                inserted.marketRegionRaw = previousSnapshot.marketRegionRaw
                if previous.itemKind == .gradedCard {
                    inserted.magicTreatmentMigrationVersion = previous.magicTreatmentMigrationVersion
                }
                clearPendingCatalogFinish(on: inserted)
                context.insert(inserted)
                correctedRow = inserted
                didInsert = true
            }

            var returnedOperationIDs: [UUID] = []
            for entry in selected {
                let correctionOperationID = UUID()
                let correction = ledger.recordCorrection(
                    fromCollectionKey: previousSnapshot.collectionKey,
                    fromPriceStorageKey: previousPriceStorageKey,
                    toCard: correctedRow,
                    source: source,
                    quantity: entry.claim.quantity,
                    operationID: correctionOperationID
                )
                try requireAppended(correction.from)
                try requireAppended(correction.to)

                entry.activity.collectionKey = correctedRow.collectionKey
                entry.activity.name = correctedRow.name
                entry.activity.setName = correctedRow.setName
                entry.activity.setCode = correctedRow.setCode
                entry.activity.cardNumber = correctedRow.cardNumber
                entry.activity.variantID = correctedRow.variantID
                entry.activity.variantLabel = correctedRow.variantLabel
                entry.activity.magicTreatmentIDsRaw = correctedRow.magicTreatmentIDsRaw
                entry.activity.magicTreatmentQualifiersJSON = correctedRow.magicTreatmentQualifiersJSON
                entry.activity.magicContentKindRaw = correctedRow.magicContentKindRaw
                entry.activity.pokemonPrintRunRaw = correctedRow.pokemonPrintRunRaw
                entry.activity.ledgerOperationIDs = entry.operationIDs + [correctionOperationID]
                if mode == .visibleCorrection {
                    entry.activity.correctedAt = .now
                    _ = try appendActivity(
                        correctedRow,
                        source: source,
                        kind: .corrected,
                        deltaQuantity: 0,
                        ledgerOperationIDs: [correctionOperationID]
                    )
                }
                returnedOperationIDs.append(contentsOf: entry.operationIDs)
                returnedOperationIDs.append(correctionOperationID)
            }

            try commit(shouldContinue: shouldContinue)
            return CollectionMutation(
                collectionKey: correctedRow.collectionKey,
                activityID: selected.first?.activity.id,
                didInsert: didInsert,
                ledgerOperationIDs: returnedOperationIDs
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    private func clearPendingCatalogFinish(on card: CollectedCard) {
        card.pendingCatalogFinishID = nil
        card.pendingCatalogFinishFirstSeenAt = nil
        card.pendingCatalogFinishRefreshID = nil
    }
}

/// Runs the whole-collection deletion on a context isolated from SwiftUI's
/// main-actor context. The continuation is checked before each position and
/// before commit so a storage transition rolls the operation back atomically.
@ModelActor
actor CollectionDeletionModelActor: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    func deleteAll(
        shouldContinue: @escaping StorageGenerationContinuation,
        exclusiveToken: UUID? = nil
    ) throws -> Bool {
        try CollectionWriteSerializer.perform(
            container: modelContext.container,
            timeout: .wait,
            exclusiveToken: exclusiveToken
        ) { context in
            try CollectionStore(context: context).deleteAll(shouldContinue: shouldContinue)
        }
    }
}

/// Everything needed to put a removed position back exactly as it was.
///
/// Lives beside `CollectionStore` because restoring is an ownership change, not
/// a view concern: it has to invert a ledger event, and only the store knows
/// how.
struct RemovedCardSnapshot: Identifiable, Codable, Sendable {
    var id = UUID()
    /// The ledger operation that recorded the disposal, so restoring can invert
    /// exactly that rather than recording a fresh acquisition. `nil` only for a
    /// snapshot taken before the ledger existed.
    var operationID: UUID?
    /// Absent only in older snapshots. New removal banners share the history
    /// entry's timestamp, so time spent waiting or backgrounded cannot extend Undo.
    var removedAt: Date?
    var restoreExpiresAt: Date? { removedAt?.addingTimeInterval(CollectionActivity.restoreWindow) }
    var collectionKey: String
    let game: CardGame
    let providerID: String
    let catalogProviderID: String?
    let name: String
    let setName: String
    let setCode: String
    let cardNumber: String
    let rarity: String?
    /// Optional so snapshots written before treatment identity existed decode
    /// as the empty treatment axis during restore.
    var magicTreatmentIDsRaw: [String]?
    var magicTreatmentQualifiersJSON: String?
    var magicContentKindRaw: String?
    let imageURL: String?
    let thumbnailURL: String?
    let userArtworkFilename: String?
    let pokemonPrintRunRaw: String?
    let tcgplayerURL: String?
    let tcgplayerProductID: String?
    let tcgplayerSKUID: String?
    let catalogMetadataCheckedAt: Date?
    let catalogMetadataVersion: Int
    let itemKindRaw: String
    let justTCGCardID: String?
    let justTCGVariantID: String?
    let justTCGAPIVersion: String?
    let gradingCompanyRaw: String?
    let gradeRaw: String?
    let gradeLabel: String?
    let gradingQualifier: String?
    let certificationNumber: String?
    let marketRegionRaw: String?
    let quantity: Int
    let dateAdded: Date
    var variant: PhysicalVariant?
    let variantResolution: VariantResolution
    let identityResolution: IdentityResolution
    let setReleaseOrder: Int
    /// Optional so snapshots written before unverified reports existed decode.
    /// A restored unverified copy keeps its report and its marker-bearing key.
    var unverifiedReportJSON: String?

    init(card: CollectedCard, quantity: Int? = nil) {
        collectionKey = card.collectionKey
        game = card.cardGame
        providerID = card.providerID
        catalogProviderID = card.catalogProviderID
        name = card.name
        setName = card.setName
        setCode = card.setCode
        cardNumber = card.cardNumber
        rarity = card.rarity
        magicTreatmentIDsRaw = card.magicTreatmentIDsRaw
        magicTreatmentQualifiersJSON = card.magicTreatmentQualifiersJSON
        magicContentKindRaw = card.magicContentKindRaw
        imageURL = card.imageURL
        thumbnailURL = card.thumbnailURL
        userArtworkFilename = card.userArtworkFilename
        pokemonPrintRunRaw = card.pokemonPrintRunRaw
        tcgplayerURL = card.tcgplayerURL
        tcgplayerProductID = card.tcgplayerProductID
        tcgplayerSKUID = card.tcgplayerSKUID
        catalogMetadataCheckedAt = card.catalogMetadataCheckedAt
        catalogMetadataVersion = card.catalogMetadataVersion
        itemKindRaw = card.itemKindRaw
        justTCGCardID = card.justTCGCardID
        justTCGVariantID = card.justTCGVariantID
        justTCGAPIVersion = card.justTCGAPIVersion
        gradingCompanyRaw = card.gradingCompanyRaw
        gradeRaw = card.gradeRaw
        gradeLabel = card.gradeLabel
        gradingQualifier = card.gradingQualifier
        certificationNumber = card.certificationNumber
        marketRegionRaw = card.marketRegionRaw
        self.quantity = quantity ?? card.quantity
        dateAdded = card.dateAdded
        variant = card.variant
        variantResolution = card.variantResolution ?? .catalogSilent
        identityResolution = card.identityResolution ?? .printedIdentifier
        setReleaseOrder = card.setReleaseOrder
        unverifiedReportJSON = card.unverifiedReportJSON
    }

    /// Re-materialises the collection row. Ownership accounting is
    /// `CollectionStore.restore(_:)`'s job, not this type's. Isolation follows
    /// the caller's context, like the rest of the store.
    func reinsert(in context: ModelContext) throws {
        let key = collectionKey
        let rows = try context.fetch(
            FetchDescriptor<CollectedCard>(
                predicate: #Predicate { $0.collectionKey == key }
            )
        )
        if let existing = LogicalCollection.chooseRepresentative(from: rows) {
            let mergedQuantity = try rows.reduce(into: 0) { total, row in
                total = try CollectionQuantityLimits.checkedAdd(total, row.quantity)
            }
            existing.quantity = try CollectionQuantityLimits.checkedAdd(mergedQuantity, quantity)
            existing.dateAdded = max(existing.dateAdded, dateAdded)
            if existing.magicTreatmentIDsRaw.isEmpty {
                existing.magicTreatmentIDsRaw = MagicTreatmentKeyCodec.storedIDs(
                    from: magicTreatmentIDsRaw ?? []
                )
            }
            if existing.magicTreatmentQualifiersJSON == nil {
                existing.magicTreatmentQualifiersJSON = magicTreatmentQualifiersJSON
            }
            if existing.magicContentKindRaw == MagicContentKind.regular.rawValue,
               let magicContentKindRaw,
               magicContentKindRaw != MagicContentKind.regular.rawValue {
                existing.magicContentKindRaw = magicContentKindRaw
            }
            if existing.unverifiedReportJSON == nil {
                existing.unverifiedReportJSON = unverifiedReportJSON
            }
            for row in rows where row !== existing {
                context.delete(row)
            }
        } else {
            let restored = CollectedCard(
                collectionKey: collectionKey,
                game: game,
                providerID: providerID,
                name: name,
                setName: setName,
                setCode: setCode,
                cardNumber: cardNumber,
                rarity: rarity,
                imageURL: imageURL,
                thumbnailURL: thumbnailURL,
                variant: variant,
                variantResolution: variantResolution,
                identityResolution: identityResolution,
                setReleaseOrder: setReleaseOrder,
                quantity: quantity,
                dateAdded: dateAdded,
                magicTreatments: (magicTreatmentIDsRaw ?? []).compactMap(MagicTreatment.init(id:)),
                magicTreatmentQualifiers: MagicTreatmentKeyCodec.decodeQualifiers(
                    magicTreatmentQualifiersJSON
                ),
                magicContentKind: MagicContentKind(rawValue: magicContentKindRaw ?? "") ?? .regular
            )
            restored.tcgplayerURL = tcgplayerURL
            restored.tcgplayerProductID = tcgplayerProductID
            restored.tcgplayerSKUID = tcgplayerSKUID
            restored.userArtworkFilename = userArtworkFilename
            restored.pokemonPrintRunRaw = pokemonPrintRunRaw
            restored.catalogProviderID = catalogProviderID
            restored.catalogMetadataCheckedAt = catalogMetadataCheckedAt
            restored.catalogMetadataVersion = catalogMetadataVersion
            restored.itemKindRaw = itemKindRaw
            restored.justTCGCardID = justTCGCardID
            restored.justTCGVariantID = justTCGVariantID
            restored.justTCGAPIVersion = justTCGAPIVersion
            restored.gradingCompanyRaw = gradingCompanyRaw
            restored.gradeRaw = gradeRaw
            restored.gradeLabel = gradeLabel
            restored.gradingQualifier = gradingQualifier
            restored.certificationNumber = certificationNumber
            restored.marketRegionRaw = marketRegionRaw
            restored.magicContentKindRaw = magicContentKindRaw ?? MagicContentKind.regular.rawValue
            restored.unverifiedReportJSON = unverifiedReportJSON
            context.insert(restored)
        }

    }
}
