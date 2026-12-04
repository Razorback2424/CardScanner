import Foundation
import SwiftData

/// Applies the vendor identity and quote to a persisted graded row. Scanner
/// acquisition and background refresh share this path so both migrate the
/// unbound price lineage and write the exact same vendor quote key.
struct GradedVariantBindingReceipt: Sendable {
    let quote: PriceLookup
    let priceKey: String
    let wasAccepted: Bool
}

struct GradedBindingIdentity: Sendable {
    let finishID: String?
    let printRun: PokemonPrintRun?
}

enum GradedVariantBinding {
    static func apply(
        _ variant: GradedVariant,
        to row: CollectedCard,
        store: PriceStore,
        context: ModelContext,
        variantID: String?,
        treatmentIDs: [String],
        at fetchedAt: Date
    ) throws -> GradedVariantBindingReceipt {
        let catalogID = row.catalogProviderID ?? row.underlyingPrintingID
        guard let company = row.gradingCompany, let grade = row.cardGrade,
              ScannedGradedResolver.matchingVariant(in: [variant],
                for: .init(company: company, grade: grade, certificationNumber: nil, labelCardText: []),
                finish: row.variant, printRun: row.pokemonPrintRun,
                isJapanese: ProductCatalogIdentity.game(for: row.cardGame, catalogID: catalogID) == .pokemonJapan,
                boundVariantID: row.variant == nil ? row.justTCGVariantID : nil,
                catalogID: catalogID) != nil else {
            return GradedVariantBindingReceipt(quote: .unavailable(.justTCG), priceKey: row.priceKey, wasAccepted: false)
        }
        if let run = row.pokemonPrintRun,
           let printing = variant.printing,
           !ProductEdition.from(run).admits(printing: printing) {
            return GradedVariantBindingReceipt(quote: .unavailable(.justTCG), priceKey: row.priceKey, wasAccepted: false)
        }
        if let currentID = row.justTCGVariantID, currentID != variant.id {
            throw CollectionStoreError.ledgerConflict(
                "graded row is already bound to a different market variant"
            )
        }
        if row.justTCGVariantID == nil {
            try PriceIdentityLineageMigration.promoteUnboundPriceIdentity(
                for: row,
                toMarketVariantID: variant.id,
                apiVersion: JustTCGV2GradedClient.apiVersion,
                in: context,
                index: store.index
            )
        }
        row.justTCGVariantID = variant.id
        row.justTCGCardID = variant.cardID ?? row.justTCGCardID
        row.tcgplayerProductID = variant.verifiedProductID ?? row.tcgplayerProductID
        row.justTCGAPIVersion = JustTCGV2GradedClient.apiVersion
        row.itemKindRaw = CollectionItemKind.gradedCard.rawValue

        return storeVariantQuote(
            variant,
            game: row.cardGame,
            printingID: row.priceStorageID,
            variantID: variantID,
            treatmentIDs: treatmentIDs,
            store: store,
            at: fetchedAt
        )
    }

    /// Preserves the provider-key quote path for refresh targets whose row has
    /// disappeared or cannot be resolved during the pass.
    static func storeUnboundVariantQuote(
        _ variant: GradedVariant,
        game: CardGame,
        variantID: String?,
        treatmentIDs: [String],
        store: PriceStore,
        at fetchedAt: Date
    ) -> GradedVariantBindingReceipt {
        storeVariantQuote(
            variant,
            game: game,
            printingID: "justtcg:v2:\(variant.id)",
            variantID: variantID,
            treatmentIDs: treatmentIDs,
            store: store,
            at: fetchedAt
        )
    }

    static func storeVariantQuote(
        _ variant: GradedVariant,
        game: CardGame,
        printingID: String,
        variantID: String?,
        treatmentIDs: [String],
        store: PriceStore,
        at fetchedAt: Date
    ) -> GradedVariantBindingReceipt {
        let priceKey = PriceRecord.key(game: game, printingID: printingID,
            variantID: variantID, treatmentIDs: treatmentIDs)
        let record = store.record(forKey: priceKey)
        let priorEvidence = record?.exactGradedQuoteEvidence
        if !variant.hasMarketPrice, record?.marketVariantID == variant.id,
           let incoming = variant.updatedAt, let known = record?.sourceUpdatedAt, incoming < known {
            return .init(quote: .unavailable(.justTCG), priceKey: priceKey, wasAccepted: false)
        }
        if let prior = priorEvidence,
           prior.variantID == variant.id {
            let staleSale = variant.quoteLifecycle?.lastSaleAt.map { incoming in
                prior.lifecycle.lastSaleAt.map { incoming < $0 } ?? false
            } ?? false
            let staleUpdate = variant.updatedAt.map { incoming in
                prior.sourceUpdatedAt.map { incoming < $0 } ?? false
            } ?? false
            if prior.checkedAt > fetchedAt || staleSale || staleUpdate {
                return .init(quote: .unavailable(.justTCG), priceKey: priceKey, wasAccepted: false)
            }
        }
        // An entry path with no lifecycle fields supplies no evidence that a
        // known deadline disappeared. Preserve it for this exact listing.
        let lifecycle = variant.quoteLifecycle
            ?? (priorEvidence?.variantID == variant.id ? priorEvidence?.lifecycle : nil)
        let quote: PriceLookup = if let amount = variant.marketPriceUSD(at: fetchedAt),
            lifecycle?.withdrawsCurrentQuote(at: fetchedAt) != true {
            .price(
                NormalizedPrice(
                    unitMarketPriceUSD: amount,
                    currencyCode: "USD",
                    source: .justTCG,
                    sourceVariantID: variant.id,
                    sourceUpdatedAt: variant.updatedAt,
                    fetchedAt: fetchedAt
                )
            )
        } else {
            .unavailable(.justTCG)
        }
        if store.enqueueGradedQuote(variant, game: game, printingID: printingID, variantID: variantID,
                                    treatmentIDs: treatmentIDs, at: fetchedAt) {
            return .init(quote: quote, priceKey: priceKey, wasAccepted: true)
        }
        let wasAccepted = store.store(
            quote,
            game: game,
            printingID: printingID,
            variantID: variantID,
            marketVariantID: variant.id,
            at: fetchedAt,
            treatmentIDs: treatmentIDs
        )
        store.updateRecordMetadata(forKey: priceKey) { record in
            guard record.fetchedAt.map({ $0 <= fetchedAt }) ?? true else { return }
            if wasAccepted, case .price = quote, record.fetchedAt == fetchedAt {
                record.justTCGFetchedAt = fetchedAt
            }
            record.marketVariantID = variant.id
            record.gradedPrinting = variant.persistedPrinting
            record.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        }
        if wasAccepted, let lifecycle = lifecycle ?? (!variant.hasMarketPrice
            ? JustTCGQuoteLifecycle(status: nil, lastPrice: nil, lastSaleAt: nil, priceExpiresAt: nil) : nil) {
            store.recordExactGradedQuoteEvidence(.init(variantID: variant.id, lifecycle: lifecycle,
                checkedAt: fetchedAt, sourceUpdatedAt: variant.updatedAt
                    ?? (variant.quoteLifecycle == nil ? priorEvidence?.sourceUpdatedAt : nil),
                marketPriceMissing: !variant.hasMarketPrice && !lifecycle.withdrawsCurrentQuote(at: fetchedAt)
                    ? true : nil), forKey: priceKey)
        }
        return GradedVariantBindingReceipt(
            quote: quote,
            priceKey: priceKey,
            wasAccepted: wasAccepted
        )
    }
}

/// The result of one catalog fetch during a refresh.
///
/// The outcome distinguishes an ordinary provider failure from cancellation so
/// leaving the collection cannot turn an abandoned request into a recorded check.
/// File scope rather than nested, so it cannot inherit the controller's
/// main-actor isolation.
struct PriceFetchOutcome: Sendable {
    let printing: PriceTarget.Printing
    let result: Result

    enum Result: Sendable {
        case card(IdentifiedCard)
        case failed
        /// The provider itself could not be reached.
        case unreachable
        case cancelled
    }

    /// Errors that mean "the network or the host is the problem", as opposed to
    /// a provider that answered and had nothing.
    static func isUnreachable(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .cannotConnectToHost, .cannotFindHost,
             .dnsLookupFailed, .notConnectedToInternet, .networkConnectionLost,
             .internationalRoamingOff, .dataNotAllowed, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }
}

typealias PriceRefreshPokemonFetchOverride = @Sendable (
    PriceTarget.Printing
) async throws -> IdentifiedCard

/// A value-only description of a collection row observed before provider work.
/// Refresh passes retain these snapshots across awaits, then verify them again
/// in a fresh serialized context before applying any collection changes.
private struct RefreshRowIdentity: Sendable {
    let collectionKey: String
    let priceKey: String
    let providerID: String
    let variantID: String?
    let marketVariantID: String?
    let itemKind: CollectionItemKind
    let pokemonPrintRun: PokemonPrintRun?
    let imageURLIsMissing: Bool
}

/// The pending-finish fields are treated as one compare-and-set value so a
/// stale refresh cannot clear or replace evidence recorded by a newer pass.
struct PendingCatalogFinishState: Equatable, Sendable {
    let id: String?
    let firstSeenAt: Date?
    let refreshID: UUID?

    static func read(from row: CollectedCard) -> Self {
        Self(
            id: row.pendingCatalogFinishID,
            firstSeenAt: row.pendingCatalogFinishFirstSeenAt,
            refreshID: row.pendingCatalogFinishRefreshID
        )
    }
}

/// A guarded, value-only collection-row update produced by asynchronous price
/// refresh work. These patches are applied only after the price-side checkpoint
/// has saved, using a fresh context under CollectionWriteSerializer.
struct RefreshRowPatch: Sendable {
    enum Change: Sendable {
        case catalogMetadata(ImportedCatalogMetadata, checkedAt: Date)
        case marketplaceMetadata(ImportedCatalogMetadata)
        case sealedArtwork(url: String?, checkedAt: Date)
        case vendorBinding(productID: String?, sku: String?, exactProductID: String?, cardID: String?, variantID: String?)
        case pendingCatalogFinish(
            expected: PendingCatalogFinishState,
            replacement: PendingCatalogFinishState
        )
    }

    let collectionKey: String
    let expectedPriceKey: String
    let expectedVariantID: String?
    let expectedMarketVariantID: String?
    let change: Change

    fileprivate static func catalogMetadata(
        from card: IdentifiedCard,
        row: RefreshRowIdentity,
        checkedAt: Date,
        marketplaceOnly: Bool = false
    ) -> Self {
        let imageURL: String?
        let thumbnailURL: String?
        let tcgplayerURL: String?
        imageURL = card.storedImageURL
        thumbnailURL = card.catalogMetadataThumbnailURL
        let variant = row.variantID.map(PhysicalVariant.resolving)
        tcgplayerURL = card.providerPurchaseURL(for: variant, pokemonPrintRun: row.pokemonPrintRun)
        let metadata = ImportedCatalogMetadata(
            providerID: card.providerID,
            setCode: card.setCode,
            rarity: card.rarity,
            imageURL: imageURL,
            thumbnailURL: thumbnailURL,
            tcgplayerURL: tcgplayerURL,
            setReleaseOrder: card.setReleaseOrder,
            tcgplayerProductID: TCGplayerLinkBuilder.productID(for: card, variant: variant,
                pokemonPrintRun: row.pokemonPrintRun),
            updatesMarketplaceProductID: true
        )
        return Self(
            collectionKey: row.collectionKey,
            expectedPriceKey: row.priceKey,
            expectedVariantID: row.variantID,
            expectedMarketVariantID: row.marketVariantID,
            change: marketplaceOnly ? .marketplaceMetadata(metadata) : .catalogMetadata(metadata, checkedAt: checkedAt)
        )
    }
}

/// Performs one refresh queue on a context owned by this actor. The facade
/// below deliberately receives only value progress and result messages: a
/// SwiftData model object never has to cross back to the main actor while a
/// provider request is suspended.
@ModelActor
actor PriceRefreshModelActor: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    private var gamePricing = PriceQuoteService()
    func configureGamePricing(_ service: PriceQuoteService) {
        gamePricing = service
        if let existing = marketPrices {
            marketPrices = PokemonMarketPriceResolver(
                source: existing.source,
                productSource: existing.productSource,
                catalogCoordinator: service.pokemonCatalogCoordinator
            )
        }
    }
    private var tcgdex = TCGdexService()
    private var scryfall = ScryfallService()
    /// Lets an outage drill route Scryfall through a stubbed session, breaker
    /// and pacer.
    func setScryfallServiceForTesting(_ service: ScryfallService) {
        scryfall = service
    }
    private let importedResolver = ImportedCardResolver()
    private let fallbackService = ProductPriceService.shared
    private let sharedTransport = JustTCGTransport.shared
    private var marketPrices: PokemonMarketPriceResolver? = PokemonMarketPriceResolver()

    private var refreshStore: PriceStore?
    private var identityStore: ProductIdentityStore?
    private var identityIndex: ProductIdentityIndex?
    private var artworkRowIdentitiesByPriceKey: [String: [RefreshRowIdentity]] = [:]
    private var identityRowIdentitiesByPriceKey: [String: [RefreshRowIdentity]] = [:]
    private var pendingRowPatches: [RefreshRowPatch] = []
    private var skippedRowPatchCount = 0
    private var activeFallbackLastCommitAt = Date.distantPast
    private var activeFallbackStagedWrites = 0
    private var priceKeysWritten: Set<String> = []
    private var storageContinuation: StorageGenerationContinuation?
    private var pokemonFetchOverride: PriceRefreshPokemonFetchOverride?
    private var gradedLookupOverride: (@Sendable (GradedCardIdentity, CardGame) async throws -> GradedVariantLookupResult)?

    func setGradedLookupOverrideForTesting(_ override: (@Sendable (GradedCardIdentity, CardGame) async throws -> GradedVariantLookupResult)?) {
        gradedLookupOverride = `override`
    }

    func setPokemonFetchOverrideForTesting(_ override: PriceRefreshPokemonFetchOverride?) {
        pokemonFetchOverride = `override`
        // Recorded provider fixtures must not accidentally reach a live price feed.
        marketPrices = `override` == nil ? PokemonMarketPriceResolver() : nil
    }

    func setTCGCSVSourceForTesting(_ source: any PokemonTCGCSVPriceSource) {
        marketPrices = PokemonMarketPriceResolver(
            source: source,
            catalogCoordinator: gamePricing.pokemonCatalogCoordinator
        )
    }

    func setProductPriceSourceForTesting(
        _ productSource: TCGCSVProductPriceSource,
        tcgCSVSource: any PokemonTCGCSVPriceSource = PokemonTCGCSVPriceService.shared,
        catalogCoordinator: PokemonCatalogCoordinator? = nil
    ) {
        marketPrices = PokemonMarketPriceResolver(
            source: tcgCSVSource,
            productSource: productSource,
            catalogCoordinator: catalogCoordinator ?? gamePricing.pokemonCatalogCoordinator
        )
    }

    func setTCGdexForTesting(_ service: TCGdexService) {
        tcgdex = service
        marketPrices = nil
    }

    func run(
        _ request: PriceRefreshRequest,
        progress: @escaping @Sendable (PriceRefreshProgress) async -> Void,
        shouldContinue: StorageGenerationContinuation?
    ) async -> PriceRefreshWorkOutcome {
        storageContinuation = shouldContinue
        guard shouldContinue?() ?? true else {
            return .cancelled(repairedFinishes: 0, backfilledFinishes: 0)
        }
        let runState = PerformanceSignpost.beginInterval(
            "priceRefresh.run",
            id: PerformanceSignpost.makeID(),
            "targets=unknown"
        )
        var runOutcome = "target-build-failed"
        var targetCount = "unknown"
        defer {
            PerformanceSignpost.endInterval(
                "priceRefresh.run",
                runState,
                "targets=\(targetCount),outcome=\(runOutcome)"
            )
        }
        let store = makeStore()
        let targets: [PriceTarget]
        do {
            let allTargets = try PriceRefreshTargets.make(
                context: ModelContext(modelContainer),
                usesPriceFallback: request.usesPriceFallback,
                includeImported: request.includeImported
            )
            var staleTargets = PriceRefreshController.staleTargets(
                from: allTargets,
                usesPriceFallback: request.usesPriceFallback,
                forceUnsupportedRetry: request.forceUnsupportedRetry,
                pricing: gamePricing,
                usesGameRefreshIntervals: request.intent == .automatic
            )
            if request.gradedOnly {
                staleTargets = staleTargets.filter { $0.itemKind == .gradedCard }
            }
            if request.maximumTargetCount != nil {
                // A capped background window must not keep selecting vendor-only
                // rows that cannot run under the current settings/credentials.
                // Leave their provider-check evidence untouched for a later retry.
                let hasVendorCredentials = PriceVendorCredentials.hasKey
                staleTargets = staleTargets.filter {
                    PriceRefreshController.canAttemptRefresh(
                        $0,
                        usesPriceFallback: request.usesPriceFallback,
                        hasVendorCredentials: hasVendorCredentials,
                        pricing: gamePricing
                    )
                }
            }
            if request.sortOldestFirst {
                staleTargets.sort {
                    ($0.lastCheckedAt ?? .distantPast) < ($1.lastCheckedAt ?? .distantPast)
                }
            }
            if let maximumTargetCount = request.maximumTargetCount {
                targets = Array(staleTargets.prefix(maximumTargetCount))
            } else {
                targets = staleTargets
            }
        } catch {
            return .targetBuildFailed
        }
        guard shouldContinue?() ?? true else {
            return .cancelled(repairedFinishes: 0, backfilledFinishes: 0)
        }

        targetCount = String(targets.count)
        guard !targets.isEmpty else {
            runOutcome = "no-targets"
            return .noTargets
        }
        let recheck = request.intent == .manual ? TCGCSVMirrorBuildMarker.Recheck() : nil
        let result = await TCGCSVPriceMirror.$awaitsRevalidation.withValue(true) {
            await TCGCSVPriceMirror.$explicitBuildRecheck.withValue(recheck) {
                await performRefresh(targets, request: request, store: store, progress: progress)
            }
        }
        runOutcome = switch result {
        case .noTargets: "no-targets"
        case .targetBuildFailed: "target-build-failed"
        case .cancelled(_, _): "cancelled"
        case .completed(_): "completed"
        }
        return result
    }

    private func makeStore() -> PriceStore {
        if let refreshStore { return refreshStore }
        // This context only holds read-side copies. Price writes are replayed
        // in fresh serialized checkpoints after the network returns.
        let readContext = ModelContext(modelContext.container)
        readContext.autosaveEnabled = false
        let store = PriceStore(
            context: readContext,
            index: PriceRefreshDataIndex(context: readContext, refreshContextOnReload: true),
            checkpointsInFreshContext: true
        )
        refreshStore = store
        return store
    }

    fileprivate func priceValuesFingerprint() -> Int? {
        guard let records = try? modelContext.fetch(FetchDescriptor<PriceRecord>()) else {
            return nil
        }
        return StoreRevisionFingerprinting.priceValues(records)
    }

    private func rememberPriceKey(_ key: String) {
        priceKeysWritten.insert(key)
    }

    private func takePriceDeltas(from store: PriceStore) -> [PriceDelta] {
        let keys = priceKeysWritten.sorted()
        priceKeysWritten.removeAll()
        return keys.compactMap { key in
            store.record(forKey: key).map { PriceDelta(key: key, display: $0.display) }
        }
    }

    private func performRefresh(
        _ targets: [PriceTarget],
        request: PriceRefreshRequest,
        store: PriceStore,
        progress: @escaping @Sendable (PriceRefreshProgress) async -> Void
    ) async -> PriceRefreshWorkOutcome {
        let refreshState = PerformanceSignpost.beginInterval(
            "priceRefresh.performRefresh",
            id: PerformanceSignpost.makeID(),
            "targets=\(targets.count)"
        )
        var refreshOutcome = "cancelled"
        defer {
            PerformanceSignpost.endInterval(
                "priceRefresh.performRefresh",
                refreshState,
                "targets=\(targets.count),outcome=\(refreshOutcome)"
            )
        }
        var priced = 0
        var failed = 0
        var missingMappings = 0
        var latestSourceUpdate: Date?
        var checkedUnstampedProvider = false
        var mappedProviderUnreachable = false
        var changedPrices = false
        var persistenceFailed = false
        var gradedLookupMisses = 0
        var gradedTransportFailures = 0
        var gradedIncompleteChecks = 0
        var gradedUnresolvedIdentities = 0
        var reconciledDuplicateRecords = 0
        var repairedFinishes = 0
        var backfilledFinishes = 0
        var stagedPriced = 0
        var stagedChangedPrices = false
        var stagedDuplicateRepairs = store.reconcileDuplicateRecords()
        var stagedWriteCount = 0
        var lastCommitAt = Date.now
        priceKeysWritten.removeAll()
        pendingRowPatches.removeAll()
        skippedRowPatchCount = 0
        let marketPrices = self.marketPrices?.forRefresh(retry: request.intent == .manual)

        func stage(
            _ accepted: Bool,
            key: String? = nil,
            priced: Bool = false,
            changed: Bool = false
        ) {
            let stageState = PerformanceSignpost.beginInterval(
                "priceRefresh.stage",
                id: PerformanceSignpost.makeID(),
                "accepted=\(accepted ? 1 : 0),priced=\(priced ? 1 : 0),changed=\(changed ? 1 : 0)"
            )
            defer {
                PerformanceSignpost.endInterval(
                    "priceRefresh.stage",
                    stageState,
                    "accepted=\(accepted ? 1 : 0)"
                )
            }
            guard accepted else {
                persistenceFailed = true
                return
            }
            if let key { rememberPriceKey(key) }
            if priced { stagedPriced += 1 }
            stagedChangedPrices = stagedChangedPrices || changed
            stagedWriteCount += 1
        }

        @discardableResult
        func commitStaged(force: Bool = false) async -> Bool {
            guard storageContinuation?() ?? true,
                  force || !Task.isCancelled else { return false }
            let writeCount = stagedWriteCount
            let commitState = PerformanceSignpost.beginInterval(
                "priceRefresh.commitStaged",
                id: PerformanceSignpost.makeID(),
                "writes=\(writeCount)"
            )
            let saved = store.save()
            var appliedRows = 0
            var skippedRows = 0
            var rowPatchSaveFailed = false
            if saved {
                let patchResult = applyPendingRowPatches()
                appliedRows = patchResult.applied
                skippedRows = patchResult.skipped
                rowPatchSaveFailed = !patchResult.saved
                persistenceFailed = persistenceFailed || rowPatchSaveFailed
                priced += stagedPriced
                changedPrices = changedPrices || stagedChangedPrices
                reconciledDuplicateRecords += stagedDuplicateRepairs
                let deltas = takePriceDeltas(from: store)
                if !deltas.isEmpty { await progress(.prices(deltas)) }
            } else {
                persistenceFailed = true
                pendingRowPatches.removeAll()
                identityIndex?.reload()
            }
            stagedPriced = 0
            stagedChangedPrices = false
            stagedDuplicateRepairs = 0
            stagedWriteCount = 0
            lastCommitAt = .now
            PerformanceSignpost.endInterval(
                "priceRefresh.commitStaged",
                commitState,
                "writes=\(writeCount),saved=\(saved ? 1 : 0),rowPatches=\(appliedRows),rowSkipped=\(skippedRows),rowSaveFailed=\(rowPatchSaveFailed ? 1 : 0)"
            )
            return saved
        }

        func checkpointIsDue() -> Bool {
            stagedWriteCount >= PriceRefreshController.stagedWriteCeiling
                || Date.now.timeIntervalSince(lastCommitAt)
                    >= PriceRefreshController.checkpointBudget
        }

        // Only rows that cannot even form a graded request receive the
        // capability stamp here. A scanned slab with a persisted underlying
        // identity, grader and grade is requestable even when it has not yet
        // acquired the vendor's variant UUID; refreshGraded owns that lookup.
        let unsupported = targets.filter {
            CardGameRegistry.standard.supports($0.game, .gradedPricing)
                && $0.itemKind == .gradedCard
                && $0.marketVariantID == nil
                && !$0.canResolveGradedVariant
        }
        for target in unsupported {
            // A scanned slab with a known card and grade but no verified finish
            // needs a physical correction, not another vendor request.
            let needsFinish = target.gradedIdentity != nil
                && target.gradingCompany != nil
                && (target.grade != nil || target.gradeLabel != nil)
                && target.variantID == nil
            let accepted = needsFinish
                ? store.recordLookupStatus(.gradedFinishUnresolved,
                    game: target.game, printingID: target.printingID,
                    variantID: target.variantID, treatmentIDs: target.magicTreatmentIDsRaw)
                : store.recordUnsupportedProvider(
                    game: target.game, printingID: target.printingID,
                    variantID: target.variantID, treatmentIDs: target.magicTreatmentIDsRaw)
            stage(accepted, key: target.id)
        }
        let unsupportedIDs = Set(unsupported.map(\.id))
        let mappedTargets = targets.filter {
            $0.itemKind == .rawCard && $0.importedIdentity == nil
                && gamePricing.supportsStoredPrintingRefresh(for: $0.game)
        }
        let mappedTargetIDs = Set(mappedTargets.map(\.id))
        for target in mappedTargets {
            guard storageContinuation?() ?? true, !Task.isCancelled else { break }
            do {
                let lookup = try await gamePricing.refreshStoredPrinting(game: target.game,
                    printingID: target.catalogPrintingID ?? target.printingID,
                    variant: target.variantID.map(PhysicalVariant.resolving))
                guard storageContinuation?() ?? true, !Task.isCancelled else { break }
                // Check authority before writing: a rejected lookup must never
                // reach the context, where a later checkpoint would save it.
                let authorized = CollectionStore.acceptsCatalogLookup(lookup, game: target.game,
                    key: target.id, in: modelContainer)
                let previous = store.record(forKey: target.id)?.effectiveUnitMarketPriceUSD
                if let price = lookup.usablePrice, price.retainedAfterRefreshFailure == true {
                    // An outage may recover a previously acquired quote from disk,
                    // but it is not a successful check today. Never replace an
                    // existing owned amount with the fallback.
                    if previous == nil, authorized {
                        stage(store.store(lookup, game: target.game, printingID: target.printingID,
                            variantID: target.variantID, at: .now), key: target.id)
                    }
                    failed += 1
                    stage(store.recordFailure(game: target.game, printingID: target.printingID,
                        variantID: target.variantID, at: .now), key: target.id)
                    if checkpointIsDue() { _ = await commitStaged() }
                    continue
                }
                let amount: Double?
                if lookup.hasObservation { checkedUnstampedProvider = true }
                if case let .price(price) = lookup { amount = price.unitMarketPriceUSD }
                else { amount = previous }
                guard authorized else {
                    if checkpointIsDue() { _ = await commitStaged() }
                    continue
                }
                let accepted = store.store(lookup, game: target.game, printingID: target.printingID,
                    variantID: target.variantID, refreshCheckedAt: .now)
                if accepted || CollectionStore.acceptsCatalogLookup(lookup, game: target.game, key: target.id, in: modelContainer) {
                    stage(accepted, key: target.id,
                        priced: { if case .price = lookup { return true }; return false }(), changed: previous != amount)
                }
            } catch PriceQuoteError.mappingUnavailable {
                missingMappings += 1
                stage(store.recordMissingMapping(game: target.game, printingID: target.printingID,
                    variantID: target.variantID, treatmentIDs: target.magicTreatmentIDsRaw), key: target.id)
            } catch is CancellationError { break }
            catch let error as URLError where error.code == .cancelled { break }
            catch {
                guard !Task.isCancelled else { break }
                failed += 1
                stage(store.recordFailure(game: target.game, printingID: target.printingID,
                    variantID: target.variantID, at: .now), key: target.id)
                if let transport = error as? URLError, PriceFetchOutcome.isUnreachable(transport) {
                    mappedProviderUnreachable = true
                    break
                }
            }
            if checkpointIsDue() { _ = await commitStaged() }
        }
        let supportedTargets = targets.filter {
            ($0.itemKind == .sealedProduct ? gamePricing.supportsSealedPricing(for: $0.game)
                : CardGameRegistry.standard.supports($0.game, .pricing))
                && !unsupportedIDs.contains($0.id)
                && !mappedTargetIDs.contains($0.id)
        }
        let vendorNative = supportedTargets.filter(\.isVendorNative)
        // An unbound graded row is neither a catalog-card request nor a raw
        // fallback candidate. It is handled by the v2 graded pass below.
        let catalogTargets = supportedTargets.filter {
            $0.itemKind != .gradedCard
        }

        var order: [PriceTarget.Printing] = []
        var byPrinting: [PriceTarget.Printing: [PriceTarget]] = [:]
        for target in catalogTargets where !target.isVendorNative {
            if byPrinting[target.printing] == nil { order.append(target.printing) }
            byPrinting[target.printing, default: []].append(target)
        }

        let previousLatest = latestKnownSourceUpdate(in: store)
        let rowIdentitiesByPriceKey = catalogTargets.isEmpty ? [:]
            : PriceRefreshController.rowIdentitiesByPriceKey(in: modelContext)
        let importedRowIdentitiesByProviderID = Dictionary(
            grouping: rowIdentitiesByPriceKey.values.flatMap { $0 }
                .filter { $0.providerID.hasPrefix("csv:") },
            by: \.providerID
        )
        var completed = 0
        var wasCancelled = false
        let refreshID = UUID()
        var fallbackSubjects: [PriceRefreshController.FallbackCandidate] = vendorNative.map {
            PriceRefreshController.FallbackCandidate(target: $0, card: nil)
        }
        var deferredCatalogRepairs: [(repair: PokemonFinishReconciliation.Repair, card: IdentifiedCard)] = []
        var deferredPriceTargets: [String: (target: PriceTarget, card: IdentifiedCard)] = [:]
        var pricedTargetIDs = Set<String>()
        var pokemonMirrorResults: [String: PokemonLivePriceSelection.MirrorOutcome] = [:]
        var catalogAvailability = PriceRefreshController.CatalogAvailability()
        var skippedCatalogRequests = false

        let initialPrintingCount = order.count

        func publishCatalogProgress() async {
            await progress(.catalog(completed: completed, total: initialPrintingCount))
        }

        func persistLookup(_ lookup: PriceLookup, for target: PriceTarget, key: String, at now: Date) {
            let previousAmount = store.record(forKey: key)?.effectiveUnitMarketPriceUSD
            let newAmount: Double?
            switch lookup {
            case let .price(price): newAmount = price.unitMarketPriceUSD
            case .unavailable: newAmount = previousAmount
            }
            let owners = rowIdentitiesByPriceKey[key] ?? []
            if owners.isEmpty {
                guard CollectionStore.acceptsCatalogLookup(lookup, game: target.game, key: key, in: modelContainer) else {
                    return
                }
                let accepted = store.store(lookup, game: target.game, printingID: target.printingID,
                    variantID: target.variantID, at: now, treatmentIDs: target.magicTreatmentIDsRaw,
                    refreshCheckedAt: now)
                if !accepted, !CollectionStore.acceptsCatalogLookup(lookup, game: target.game, key: key, in: modelContainer) {
                    return
                }
                stage(
                    accepted,
                    key: key,
                    priced: {
                        if case .price = lookup { return true }
                        return false
                    }(),
                    changed: previousAmount != newAmount
                )
            } else {
                func authorityKey(forCollectionKey collectionKey: String) -> String {
                    guard let card = try? modelContext.fetch(FetchDescriptor<CollectedCard>(
                        predicate: #Predicate { $0.collectionKey == collectionKey }
                    )).first else {
                        return key
                    }
                    let selectedKey = (try? store.selectedRecord(for: card)?.key) ?? card.priceKey
                    return (selectedKey == card.priceKey ? card.resolvedCatalogPriceKey : nil) ?? selectedKey
                }
                var anyAccepted = false
                var anyFailed = false
                for owner in owners {
                    let authKey = authorityKey(forCollectionKey: owner.collectionKey)
                    guard CollectionStore.acceptsCatalogLookup(lookup, game: target.game, key: authKey, in: modelContainer) else {
                        continue
                    }
                    if store.storeOwnedPrice(lookup, collectionKey: owner.collectionKey,
                        fallback: (target.game, target.printingID, target.variantID, target.magicTreatmentIDsRaw),
                        at: now, refreshCheckedAt: now) {
                        anyAccepted = true
                    } else if CollectionStore.acceptsCatalogLookup(lookup, game: target.game, key: authKey, in: modelContainer) {
                        anyFailed = true
                    }
                }
                guard anyAccepted || anyFailed else { return }
                let isPrice: Bool
                if case .price = lookup { isPrice = true } else { isPrice = false }
                stage(!anyFailed, key: key, priced: anyAccepted && isPrice, changed: anyAccepted && previousAmount != newAmount)
            }
        }

        func recordFailureOnTarget(_ target: PriceTarget, at now: Date) {
            stage(store.recordFailure(
                game: target.game,
                printingID: target.printingID,
                variantID: target.variantID,
                at: now,
                treatmentIDs: target.magicTreatmentIDsRaw
            ), key: target.id)
        }

        // Mirror-primary pre-catalog pass for mapped raw Pokémon cards.
        if let activeMarketPrices = marketPrices {
            let isManualRefresh = request.intent == .manual
            let refreshMarketPrices = activeMarketPrices.forRefresh(retry: isManualRefresh)
            var mirrorCandidates: [(target: PriceTarget, cardID: String, variant: PhysicalVariant?, resolved: PokemonResolvedMarketMapping)] = []
            for target in catalogTargets where !target.isVendorNative
                && target.game == .pokemon
                && target.itemKind == .rawCard
                && target.importedIdentity == nil {
                let cardID = target.catalogPrintingID ?? target.printingID
                let variant = target.variantID.map(PhysicalVariant.resolving)
                guard let resolved = refreshMarketPrices.resolvedMapping(
                    cardID: cardID,
                    game: .pokemon,
                    variant: variant,
                    printRun: target.pokemonPrintRun
                ) else { continue }
                mirrorCandidates.append((target, cardID, variant, resolved))
            }

            if !mirrorCandidates.isEmpty {
                var excludedTargetIDs = Set<String>()
                var excludedByPrinting: [PriceTarget.Printing: Set<String>] = [:]
                var mirrorCursor = 0
                let mirrorConcurrency = min(PriceRefreshController.maxConcurrentRequests, mirrorCandidates.count)
                await withTaskGroup(of: (target: PriceTarget, cardID: String, variant: PhysicalVariant?,
                                         outcome: PokemonLivePriceSelection.MirrorOutcome,
                                         cancelled: Bool, checkedAt: Date).self) { group in
                    func enqueueNext() {
                        guard mirrorCursor < mirrorCandidates.count, !wasCancelled, !Task.isCancelled else { return }
                        let item = mirrorCandidates[mirrorCursor]
                        mirrorCursor += 1
                        group.addTask {
                            let checkedAt = Date.now
                            do {
                                let mirrorLookup = try await TCGCSVPriceMirror.$awaitsRevalidation.withValue(true) {
                                    try await refreshMarketPrices.quote(
                                        for: item.resolved,
                                        cardID: item.cardID,
                                        variant: item.variant,
                                        printRun: item.target.pokemonPrintRun,
                                        allowsStaleFallback: true,
                                        retry: isManualRefresh
                                    )
                                }
                                return (item.target, item.cardID, item.variant,
                                        PokemonLivePriceSelection.classifyMirror(mirrorLookup, now: checkedAt),
                                        false, checkedAt)
                            } catch is CancellationError {
                                return (item.target, item.cardID, item.variant, .failed, true, checkedAt)
                            } catch let error as URLError where error.code == .cancelled {
                                return (item.target, item.cardID, item.variant, .failed, true, checkedAt)
                            } catch {
                                return (item.target, item.cardID, item.variant, .failed, false, checkedAt)
                            }
                        }
                    }

                    for _ in 0..<mirrorConcurrency {
                        enqueueNext()
                    }
                    mirrorLoop: while let entry = await group.next() {
                        guard storageContinuation?() ?? true, !Task.isCancelled, !entry.cancelled else {
                            wasCancelled = true
                            group.cancelAll()
                            break mirrorLoop
                        }
                        let target = entry.target
                        pokemonMirrorResults[target.id] = entry.outcome
                        var didExclude = false
                        switch entry.outcome {
                        case let .liveCurrent(price) where !target.needsPokemonCatalogPass:
                            if !PokemonReviewedPhysicalObjects.requiresReview(priceKey: target.id) {
                                persistLookup(.price(price), for: target, key: target.id, at: entry.checkedAt)
                                checkedUnstampedProvider = true
                            }
                            pricedTargetIDs.insert(target.id)
                            didExclude = true
                        case let .verifiedUnavailable(miss) where !target.needsPokemonCatalogPass
                            && !PokemonLivePriceSelection.allowsTCGdexFallback(
                                cardID: entry.cardID,
                                variant: entry.variant,
                                printRun: target.pokemonPrintRun
                            ):
                            persistLookup(miss, for: target, key: target.id, at: entry.checkedAt)
                            checkedUnstampedProvider = true
                            pricedTargetIDs.insert(target.id)
                            didExclude = true
                        default:
                            break
                        }
                        if didExclude {
                            excludedTargetIDs.insert(target.id)
                            excludedByPrinting[target.printing, default: []].insert(target.id)
                            if let allForPrinting = byPrinting[target.printing],
                               excludedByPrinting[target.printing]?.count == allForPrinting.count {
                                completed += 1
                                await publishCatalogProgress()
                            }
                            if checkpointIsDue() {
                                guard storageContinuation?() ?? true, !Task.isCancelled else {
                                    wasCancelled = true
                                    group.cancelAll()
                                    break mirrorLoop
                                }
                                _ = await commitStaged()
                            }
                        }
                        enqueueNext()
                    }
                }
                if !excludedTargetIDs.isEmpty {
                    order.removeAll { printing in
                        let remaining = (byPrinting[printing] ?? []).filter { !excludedTargetIDs.contains($0.id) }
                        if remaining.isEmpty {
                            byPrinting.removeValue(forKey: printing)
                            return true
                        }
                        byPrinting[printing] = remaining
                        return false
                    }
                }
            }
        }

        func needsFreshQuote(_ lookup: PriceLookup) -> Bool {
            if PriceRefreshController.needsFallback(lookup, identifiedCatalogCard: true) { return true }
            if request.intent == .manual, case let .price(price) = lookup { return price.isStale() }
            return false
        }

        func handleMirrorOrFallbackOutcome(
            for target: PriceTarget,
            card: IdentifiedCard?,
            mirrorOutcome: PokemonLivePriceSelection.MirrorOutcome,
            tcgdex: Result<PriceLookup, Error>?,
            at now: Date
        ) {
            switch PokemonLivePriceSelection.select(mirror: mirrorOutcome, tcgdex: tcgdex, now: now) {
            case let .resolved(selected):
                if needsFreshQuote(selected) {
                    fallbackSubjects.append(
                        PriceRefreshController.FallbackCandidate(target: target, card: card)
                    )
                }
                if case let .price(price) = selected {
                    if let updated = price.sourceUpdatedAt,
                       updated > (latestSourceUpdate ?? .distantPast) {
                        latestSourceUpdate = updated
                    } else if price.sourceUpdatedAt == nil {
                        checkedUnstampedProvider = true
                    }
                }
                persistLookup(selected, for: target, key: target.id, at: now)
            case .failed:
                failed += 1
                if case let .retainedAfterFailure(retained) = mirrorOutcome,
                   store.record(forKey: target.id)?.effectiveUnitMarketPriceUSD == nil {
                    persistLookup(.price(retained), for: target, key: target.id, at: now)
                }
                recordFailureOnTarget(target, at: now)
                fallbackSubjects.append(
                    PriceRefreshController.FallbackCandidate(target: target, card: card)
                )
            }
        }

        func priceTarget(_ target: PriceTarget, card: IdentifiedCard, at now: Date) async {
            guard pricedTargetIDs.insert(target.id).inserted else { return }
            let card = await gamePricing.applyingCatalogSupplements(to: card)
            let variant = target.variantID.map(PhysicalVariant.resolving)

            if target.game == .pokemon, target.importedIdentity == nil,
               let activeMarketPrices = marketPrices {
                var mirrorOutcome = pokemonMirrorResults[target.id]
                if mirrorOutcome == nil,
                   let resolved = activeMarketPrices.resolvedMapping(
                       cardID: card.providerID,
                       game: .pokemon,
                       variant: variant,
                       printRun: target.pokemonPrintRun
                   ) {
                    do {
                        let mirrorQuote = try await TCGCSVPriceMirror.$awaitsRevalidation.withValue(true) {
                            try await activeMarketPrices.forRefresh(retry: request.intent == .manual).quote(
                                for: resolved,
                                cardID: card.providerID,
                                variant: variant,
                                printRun: target.pokemonPrintRun,
                                allowsStaleFallback: true,
                                retry: request.intent == .manual
                            )
                        }
                        let classified = PokemonLivePriceSelection.classifyMirror(mirrorQuote, now: now)
                        pokemonMirrorResults[target.id] = classified
                        mirrorOutcome = classified
                    } catch {
                        pokemonMirrorResults[target.id] = .failed
                        mirrorOutcome = .failed
                    }
                }

                if let mirrorOutcome {
                    guard storageContinuation?() ?? true, !Task.isCancelled else { return }
                    let embedResult: Result<PriceLookup, Error>?
                    if case .liveCurrent = mirrorOutcome {
                        embedResult = nil
                    } else if PokemonLivePriceSelection.allowsTCGdexFallback(
                        cardID: card.providerID,
                        variant: variant,
                        printRun: target.pokemonPrintRun
                    ) {
                        embedResult = .success(CardPricing.price(
                            for: card,
                            variant: variant,
                            magicTreatments: card.magicTreatments(for: variant),
                            pokemonPrintRun: target.pokemonPrintRun,
                            at: now
                        ))
                    } else {
                        embedResult = nil
                    }
                    handleMirrorOrFallbackOutcome(
                        for: target,
                        card: card,
                        mirrorOutcome: mirrorOutcome,
                        tcgdex: embedResult,
                        at: now
                    )
                    return
                }
            }

            var lookup = CardPricing.price(
                for: card,
                variant: variant,
                magicTreatments: card.magicTreatments(for: variant),
                pokemonPrintRun: target.pokemonPrintRun,
                at: now
            )
            if PriceRefreshController.needsFallback(lookup, identifiedCatalogCard: true)
                || lookup.usablePrice?.isStale(now: now) == true,
               let marketPrices,
               let bulkQuote = try? await marketPrices.fallback(
                   cardID: card.providerID, game: target.game, variant: variant,
                   printRun: target.pokemonPrintRun
               ), bulkQuote.usablePrice?.retainedAfterRefreshFailure != true {
                if let preferred = PokemonPriceSelection.preferred(
                    embed: lookup.usablePrice, tcgCSV: bulkQuote.usablePrice, now: .now
                ) {
                    lookup = .price(preferred)
                } else {
                    lookup = bulkQuote
                }
            }
            guard storageContinuation?() ?? true, !Task.isCancelled else { return }
            if needsFreshQuote(lookup) {
                fallbackSubjects.append(
                    PriceRefreshController.FallbackCandidate(target: target, card: card)
                )
            }
            if case let .price(price) = lookup {
                if let updated = price.sourceUpdatedAt,
                   updated > (latestSourceUpdate ?? .distantPast) {
                    latestSourceUpdate = updated
                } else if price.sourceUpdatedAt == nil {
                    checkedUnstampedProvider = true
                }
            }

            persistLookup(lookup, for: target, key: target.id, at: now)
        }

        func handleCatalogFetchMiss(for printing: PriceTarget.Printing, recordFailureFlag: Bool, at now: Date) async {
            let targetsForPrinting = byPrinting[printing] ?? []
            // Legacy 30th / 30th-c / mee printings retain local finish repair when
            // TCGdex is offline and the mirror succeeded for the printing.
            if let activeMarketPrices = marketPrices, printing.game == .pokemon, printing.importedIdentity == nil,
               let mapping = PokemonTCGCSVMapping.byCardID[printing.printingID],
               !targetsForPrinting.isEmpty,
               let identity = targetsForPrinting.first?.fallbackIdentity,
               !targetsForPrinting.contains(where: { target in
                   switch pokemonMirrorResults[target.id] {
                   case .failed, .retainedAfterFailure: return true
                   default: return false
                   }
               }) {
                var mirrorSucceeded = targetsForPrinting.contains(where: { target in
                    switch pokemonMirrorResults[target.id] {
                    case .liveCurrent, .revalidatedStale, .verifiedUnavailable: return true
                    default: return false
                    }
                })
                if !mirrorSucceeded {
                    mirrorSucceeded = (try? await activeMarketPrices.forRefresh(retry: request.intent == .manual)
                        .source.snapshot(setID: mapping.setID, retry: request.intent == .manual)) != nil
                }
                if mirrorSucceeded {
                    let synthetic = TCGdexCard(
                        id: mapping.cardID, localId: String(mapping.cardID.suffix(3)),
                        name: identity.name, image: nil, rarity: nil,
                        set: TCGdexSetBrief(id: mapping.setID, name: identity.setName,
                                            cardCount: TCGdexCardCount(total: mapping.setID == "30th" ? 158 : 30,
                                                                      official: mapping.setID == "30th" ? 128 : 0)),
                        variants: nil, pricing: nil, variantsDetailed: nil
                    )
                    let card: IdentifiedCard = .pokemon(synthetic, setCode: printing.setCode)
                    for target in targetsForPrinting {
                        var assessment = PokemonFinishReconciliation.Assessment(repairs: [], changedPendingRows: 0)
                        if target.itemKind == .rawCard, target.importedIdentity == nil {
                            let rows = (try? PriceRefreshController.liveRows(
                                collectionKeys: (rowIdentitiesByPriceKey[target.id] ?? []).map(\.collectionKey),
                                in: modelContext
                            )) ?? []
                            assessment = PokemonFinishReconciliation.assess(
                                targets: [target], card: card, rows: rows, refreshID: refreshID, at: now
                            )
                        }
                        if assessment.changedPendingRows > 0 {
                            pendingRowPatches.append(contentsOf: assessment.pendingPatches)
                            for patch in assessment.pendingPatches { stage(true, key: patch.expectedPriceKey) }
                        }
                        if assessment.repairs.isEmpty {
                            await priceTarget(target, card: card, at: now)
                        } else {
                            deferredPriceTargets[target.id] = (target, card)
                            deferredCatalogRepairs.append(contentsOf: assessment.repairs.map { ($0, card) })
                        }
                    }
                    return
                }
            }

            var recordedAnyFailure = false
            for target in targetsForPrinting {
                if let mirrorOutcome = pokemonMirrorResults[target.id] {
                    let canPriceFromMirror = target.variantID != nil
                        && !PokemonReviewedPhysicalObjects.requiresReview(priceKey: target.id)
                    switch mirrorOutcome {
                    case .liveCurrent where canPriceFromMirror,
                         .revalidatedStale where canPriceFromMirror,
                         .verifiedUnavailable where canPriceFromMirror:
                        guard pricedTargetIDs.insert(target.id).inserted else { continue }
                        handleMirrorOrFallbackOutcome(
                            for: target,
                            card: nil,
                            mirrorOutcome: mirrorOutcome,
                            tcgdex: .failure(PriceQuoteError.providerUnavailable),
                            at: now
                        )
                    case let .retainedAfterFailure(retained):
                        recordedAnyFailure = true
                        if store.record(forKey: target.id)?.effectiveUnitMarketPriceUSD == nil {
                            persistLookup(.price(retained), for: target, key: target.id, at: now)
                        }
                        if recordFailureFlag { recordFailureOnTarget(target, at: now) }
                        fallbackSubjects.append(PriceRefreshController.FallbackCandidate(target: target, card: nil))
                    default:
                        recordedAnyFailure = true
                        if recordFailureFlag { recordFailureOnTarget(target, at: now) }
                        fallbackSubjects.append(PriceRefreshController.FallbackCandidate(target: target, card: nil))
                    }
                } else {
                    recordedAnyFailure = true
                    if recordFailureFlag { recordFailureOnTarget(target, at: now) }
                    fallbackSubjects.append(PriceRefreshController.FallbackCandidate(target: target, card: nil))
                }
            }
            if recordFailureFlag, recordedAnyFailure { failed += 1 }
        }

        await publishCatalogProgress()

        let requestBatches = (wasCancelled || Task.isCancelled)
            ? []
            : PriceRefreshController.catalogRequestBatches(order)

        var cursor = 0
        await withTaskGroup(of: [PriceFetchOutcome].self) { group in
            let initial = min(PriceRefreshController.maxConcurrentRequests, requestBatches.count)
            for _ in 0..<initial {
                let batch = requestBatches[cursor]
                cursor += 1
                let batchID = UUID()
                group.addTask { [tcgdex, scryfall, importedResolver, pokemonFetchOverride, gamePricing] in
                    await PriceRefreshController.fetchBatch(
                        batch,
                        batchID: batchID,
                        tcgdex: tcgdex,
                        scryfall: scryfall,
                        importedResolver: importedResolver,
                        pokemonFetchOverride: pokemonFetchOverride,
                        mergedPrintingIDs: { await gamePricing.mergedPrintingIDs(game: .magic, $0) }
                    )
                }
            }

            while let outcomes = await group.next() {
                // A batch is one transport request, regardless of the number
                // of cards returned. Outages only suspend that game's provider.
                catalogAvailability.record(outcomes)
                for outcome in outcomes {
                    guard storageContinuation?() ?? true, !Task.isCancelled else {
                        wasCancelled = true
                        break
                    }
                    let printing = outcome.printing
                    let now = Date.now
                    switch outcome.result {
                    case let .card(fetchedCard):
                        var card = fetchedCard
                        if printing.importedIdentity != nil,
                           case let .pokemon(rawCard, setCode) = card.legacyIdentity,
                           (importedRowIdentitiesByProviderID[printing.printingID] ?? []).contains(where: \.imageURLIsMissing) {
                            card = .pokemon(await tcgdex.recoveringArtwork(for: rawCard,
                                locale: CatalogIdentityNormalization.locale(forCatalogCardID: rawCard.id)), setCode: setCode)
                            guard storageContinuation?() ?? true, !Task.isCancelled else {
                                wasCancelled = true
                                break
                            }
                        }
                        if printing.importedIdentity != nil {
                            for importedRow in importedRowIdentitiesByProviderID[printing.printingID] ?? [] {
                                pendingRowPatches.append(
                                    RefreshRowPatch.catalogMetadata(
                                        from: card,
                                        row: importedRow,
                                        checkedAt: now
                                    )
                                )
                                stage(true, key: importedRow.priceKey)
                            }
                        }
                        if card.game == .magic {
                            checkedUnstampedProvider = true
                        }
                        let targetsForPrinting = byPrinting[printing] ?? []
                        for target in targetsForPrinting {
                            if target.itemKind == .rawCard, target.importedIdentity == nil {
                                for row in rowIdentitiesByPriceKey[target.id] ?? [] {
                                    pendingRowPatches.append(.catalogMetadata(from: card,
                                        row: row, checkedAt: now, marketplaceOnly: true))
                                    stage(true, key: row.priceKey)
                                }
                            }
                            var assessment = PokemonFinishReconciliation.Assessment(
                                repairs: [],
                                changedPendingRows: 0
                            )
                            if card.game == .pokemon,
                               target.game == .pokemon,
                               target.itemKind == .rawCard,
                               target.importedIdentity == nil {
                                let rows = (try? PriceRefreshController.liveRows(
                                    collectionKeys: (rowIdentitiesByPriceKey[target.id] ?? [])
                                        .map(\.collectionKey),
                                    in: modelContext
                                )) ?? []
                                assessment = PokemonFinishReconciliation.assess(
                                    targets: [target],
                                    card: card,
                                    rows: rows,
                                    refreshID: refreshID,
                                    at: now
                                )
                            }
                            if assessment.changedPendingRows > 0 {
                                pendingRowPatches.append(contentsOf: assessment.pendingPatches)
                                for patch in assessment.pendingPatches {
                                    stage(true, key: patch.expectedPriceKey)
                                }
                            }

                            if assessment.repairs.isEmpty {
                                await priceTarget(target, card: card, at: now)
                            } else {
                                deferredPriceTargets[target.id] = (target, card)
                                deferredCatalogRepairs.append(contentsOf: assessment.repairs.map {
                                    ($0, card)
                                })
                            }
                        }

                    case .failed:
                        await handleCatalogFetchMiss(for: printing, recordFailureFlag: true, at: now)

                    case .unreachable:
                        await handleCatalogFetchMiss(for: printing, recordFailureFlag: false, at: now)

                    case .cancelled:
                        wasCancelled = true
                    }

                    completed += 1
                    await publishCatalogProgress()

                    if checkpointIsDue() {
                        guard storageContinuation?() ?? true, !Task.isCancelled else {
                            wasCancelled = true
                            break
                        }
                        _ = await commitStaged()
                    }
                }

                while cursor < requestBatches.count,
                      let game = requestBatches[cursor].first?.game,
                      catalogAvailability.isUnavailable(game) {
                    skippedCatalogRequests = true
                    for pending in requestBatches[cursor] {
                        await handleCatalogFetchMiss(for: pending, recordFailureFlag: false, at: Date.now)
                    }
                    cursor += 1
                }
                if cursor < requestBatches.count,
                   !wasCancelled,
                   !Task.isCancelled {
                    let batch = requestBatches[cursor]
                    cursor += 1
                    let batchID = UUID()
                    group.addTask { [tcgdex, scryfall, importedResolver, pokemonFetchOverride, gamePricing] in
                        await PriceRefreshController.fetchBatch(
                            batch,
                            batchID: batchID,
                            tcgdex: tcgdex,
                            scryfall: scryfall,
                            importedResolver: importedResolver,
                            pokemonFetchOverride: pokemonFetchOverride,
                            mergedPrintingIDs: { await gamePricing.mergedPrintingIDs(game: .magic, $0) }
                        )
                    }
                }
            }
        }

        await publishCatalogProgress()
        // A card's successful response is complete evidence on its own. Keep
        // those staged sightings even if the enclosing refresh was cancelled;
        // a storage-generation change still blocks writes to the stale store.
        _ = await commitStaged(force: true)
        if wasCancelled || Task.isCancelled || !(storageContinuation?() ?? true) {
            refreshOutcome = "cancelled"
            return .cancelled(
                repairedFinishes: repairedFinishes,
                backfilledFinishes: backfilledFinishes
            )
        }

        if !deferredCatalogRepairs.isEmpty {
            await progress(.reconciling(completed: 0, total: deferredCatalogRepairs.count))
        }
        var completedRepairs = 0
        var repairedDestinationCards: [String: IdentifiedCard] = [:]
        for deferred in deferredCatalogRepairs {
            guard storageContinuation?() ?? true, !Task.isCancelled else {
                refreshOutcome = "cancelled"
                return .cancelled(
                    repairedFinishes: repairedFinishes,
                    backfilledFinishes: backfilledFinishes
                )
            }
            if PokemonFinishReconciliation.apply(
                deferred.repair,
                card: deferred.card,
                in: modelContext.container
            ) {
                var destination = deferred.repair.target
                destination.variantID = deferred.repair.resolved.variant?.id
                repairedDestinationCards[destination.id] = deferred.card
                switch deferred.repair.kind {
                case .catalogCorrection:
                    repairedFinishes += 1
                case .quietBackfill:
                    backfilledFinishes += 1
                }
            }
            completedRepairs += 1
            await progress(.reconciling(
                completed: completedRepairs,
                total: deferredCatalogRepairs.count
            ))
        }

        // Corrections commit in sibling contexts. Rebuild from the live rows so
        // pricing picks up destination metadata and cannot carry an outgoing
        // finish's marketplace handle or failure state onto the new price key.
        let currentTargets: [PriceTarget]
        if deferredPriceTargets.isEmpty, repairedDestinationCards.isEmpty {
            currentTargets = []
        } else {
            do {
                currentTargets = try PriceRefreshTargets.make(
                    context: ModelContext(modelContext.container),
                    usesPriceFallback: request.usesPriceFallback,
                    includeImported: true
                )
            } catch {
                persistenceFailed = true
                currentTargets = []
            }
        }
        let currentTargetsByID = Dictionary(
            currentTargets.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for (sourceID, deferred) in deferredPriceTargets {
            if let liveTarget = currentTargetsByID[sourceID] {
                await priceTarget(liveTarget, card: deferred.card, at: .now)
            }
        }
        for (destinationID, card) in repairedDestinationCards {
            if let liveTarget = currentTargetsByID[destinationID] {
                await priceTarget(liveTarget, card: card, at: .now)
            }
        }
        _ = await commitStaged()
        if wasCancelled || Task.isCancelled || !(storageContinuation?() ?? true) {
            refreshOutcome = "cancelled"
            return .cancelled(
                repairedFinishes: repairedFinishes,
                backfilledFinishes: backfilledFinishes
            )
        }

        guard storageContinuation?() ?? true else {
            refreshOutcome = "cancelled"
            return .cancelled(
                repairedFinishes: repairedFinishes,
                backfilledFinishes: backfilledFinishes
            )
        }
        let fallbackResult = await runFallback(
            fallbackSubjects,
            usesPriceFallback: request.usesPriceFallback,
            marketPrices: marketPrices,
            alreadyAttemptedMirrorIDs: Set(pokemonMirrorResults.keys),
            intent: request.intent,
            progress: progress,
            store: store
        )
        if fallbackResult.priced > 0 {
            priced += fallbackResult.priced
        }
        changedPrices = changedPrices || fallbackResult.changedPrices
        failed += fallbackResult.failed
        persistenceFailed = persistenceFailed || fallbackResult.persistenceFailed

        guard storageContinuation?() ?? true, !Task.isCancelled else {
            refreshOutcome = "cancelled"
            return .cancelled(
                repairedFinishes: repairedFinishes,
                backfilledFinishes: backfilledFinishes
            )
        }
        let gradedResult = await refreshGraded(
            supportedTargets,
            store: store,
            progress: progress
        )
        if gradedResult.priced > 0 {
            priced += gradedResult.priced
            changedPrices = true
        }
        persistenceFailed = persistenceFailed || gradedResult.persistenceFailed
        gradedLookupMisses += gradedResult.lookupMisses
        gradedTransportFailures += gradedResult.transportFailures
        gradedIncompleteChecks += gradedResult.incompleteChecks
        gradedUnresolvedIdentities += gradedResult.unresolvedIdentities

        if Task.isCancelled || !(storageContinuation?() ?? true) {
            refreshOutcome = "cancelled"
            return .cancelled(
                repairedFinishes: repairedFinishes,
                backfilledFinishes: backfilledFinishes
            )
        }
        let latest = latestSourceUpdate ?? previousLatest
        let finalPriceDeltas = takePriceDeltas(from: store)
        refreshOutcome = "completed"
        return .completed(
            PriceRefreshWorkResult(
                checkedAt: .now,
                checked: targets.count,
                priced: priced,
                failed: failed,
                latestSourceUpdate: latest,
                checkedUnstampedProvider: checkedUnstampedProvider,
                changedPrices: changedPrices,
                foundNothingNewer: !isNewer(latestSourceUpdate, than: previousLatest),
                providerUnreachable: skippedCatalogRequests || catalogAvailability.hasUnavailableProvider || mappedProviderUnreachable,
                persistenceFailed: persistenceFailed,
                gradedLookupMisses: gradedLookupMisses,
                gradedTransportFailures: gradedTransportFailures,
                reconciledDuplicateRecords: reconciledDuplicateRecords,
                repairedFinishes: repairedFinishes,
                backfilledFinishes: backfilledFinishes,
                priceDeltas: finalPriceDeltas,
                missingMappings: missingMappings,
                gradedIncompleteChecks: gradedIncompleteChecks,
                gradedUnresolvedIdentities: gradedUnresolvedIdentities
            )
        )
    }

    private func latestKnownSourceUpdate(in store: PriceStore) -> Date? {
        store.allRecords().compactMap(\.sourceUpdatedAt).max()
    }

    private func isNewer(_ candidate: Date?, than previous: Date?) -> Bool {
        guard let candidate else { return false }
        guard let previous else { return true }
        return candidate > previous
    }

    private func makeIdentityState() -> (ProductIdentityStore, ProductIdentityIndex) {
        if let identityIndex {
            return (
                identityStore ?? ProductIdentityStore(context: modelContext),
                identityIndex
            )
        }
        let identities = ProductIdentityStore(context: modelContext)
        let index = ProductIdentityIndex(context: modelContext)
        identityStore = identities
        identityIndex = index
        return (identities, index)
    }

    private func applyPendingRowPatches(
        retryAfterFailure: Bool = true
    ) -> (saved: Bool, applied: Int, skipped: Int) {
        guard !pendingRowPatches.isEmpty else { return (true, 0, 0) }
        var applied = 0
        var skipped = 0
        while !pendingRowPatches.isEmpty {
            let batch = Array(pendingRowPatches.prefix(25))
            do {
                let result = try CollectionWriteSerializer.perform(
                    container: modelContainer,
                    timeout: .wait,
                    callerLabel: "PriceRefreshController.applyPendingRowPatches"
                ) { context -> (applied: Int, skipped: Int) in
                    var applied = 0
                    var skipped = 0
                    for patch in batch {
                        let key = patch.collectionKey
                        let descriptor = FetchDescriptor<CollectedCard>(
                            predicate: #Predicate { $0.collectionKey == key }
                        )
                        let rows = try context.fetch(descriptor)
                        guard !rows.isEmpty else {
                            skipped += 1
                            continue
                        }
                        for row in rows {
                            guard row.priceKey == patch.expectedPriceKey,
                                  row.variantID == patch.expectedVariantID,
                                  row.justTCGVariantID == patch.expectedMarketVariantID else {
                                skipped += 1
                                continue
                            }
                            switch patch.change {
                            case let .marketplaceMetadata(metadata):
                                row.tcgplayerProductID = metadata.tcgplayerProductID
                                row.tcgplayerURL = metadata.tcgplayerURL
                            case let .catalogMetadata(metadata, checkedAt):
                                let savedArtwork = (row.imageURL, row.thumbnailURL)
                                row.applyCatalogMetadata(metadata)
                                // Price-only fetches intentionally skip artwork
                                // recovery. Missing enrichment does not retract
                                // artwork already saved on the collection row.
                                row.imageURL = metadata.imageURL ?? savedArtwork.0
                                row.thumbnailURL = metadata.thumbnailURL ?? savedArtwork.1
                                CollectionCatalogNormalizer.recordCatalogMetadataCheck(
                                    on: row,
                                    at: checkedAt
                                )
                            case let .sealedArtwork(url, checkedAt):
                                guard row.itemKind == .sealedProduct, row.imageURL == nil else {
                                    skipped += 1
                                    continue
                                }
                                CollectionCatalogNormalizer.recordSealedArtworkCheck(
                                    on: row,
                                    at: checkedAt
                                )
                                if let url { row.imageURL = url }
                            case let .vendorBinding(productID, sku, exactProductID, cardID, variantID):
                                PriceRefreshController.applyVendorBinding(to: row, productID: productID,
                                    sku: sku, exactProductID: exactProductID, cardID: cardID, variantID: variantID)
                            case let .pendingCatalogFinish(expected, replacement):
                                guard PendingCatalogFinishState.read(from: row) == expected else {
                                    skipped += 1
                                    continue
                                }
                                row.pendingCatalogFinishID = replacement.id
                                row.pendingCatalogFinishFirstSeenAt = replacement.firstSeenAt
                                row.pendingCatalogFinishRefreshID = replacement.refreshID
                            }
                            applied += 1
                        }
                    }
                    if context.hasChanges { try context.save() }
                    return (applied, skipped)
                }
                applied += result.applied
                skipped += result.skipped
                pendingRowPatches.removeFirst(batch.count)
            } catch {
                refreshStore?.index?.reload()
                identityIndex?.reload()
                if retryAfterFailure {
                    // Earlier chunks are already durable. Retry only the
                    // unapplied tail once in a fresh context.
                    skippedRowPatchCount += skipped
                    let retried = applyPendingRowPatches(retryAfterFailure: false)
                    return (
                        retried.saved,
                        applied + retried.applied,
                        skipped + retried.skipped
                    )
                }
                skippedRowPatchCount += skipped
                return (false, applied, skipped + pendingRowPatches.count)
            }
        }
        skippedRowPatchCount += skipped
        // A graded binding may have moved price records and lineage in the
        // patch contexts. Refresh the actor's value indexes before its next
        // lookup can consult them.
        refreshStore?.index?.reload()
        identityIndex?.reload()
        return (true, applied, skipped)
    }

    private func applyActiveBatch(
        card: JustTCGCard,
        variant: JustTCGVariant,
        owners: [MarketPriceTarget]
    ) -> MarketRefreshApplyResult {
        guard storageContinuation?() ?? true else { return .rejected }
        guard let store = refreshStore,
              let identities = identityStore,
              let identityIndex else { return .rejected }
        let applied = PriceRefreshController.applyVendorBatchHitResult(
            card: card,
            variant: variant,
            owners: owners,
            store: store,
            identities: identities,
            artworkRowsByPriceKey: [:],
            identityRowsByPriceKey: [:],
            identityIndex: identityIndex
        )
        if applied.accepted {
            activeFallbackStagedWrites += owners.count
            let artworkURL = JustTCGV1Client.productImageURL(tcgplayerID: card.tcgplayerId)?.absoluteString
            for owner in owners {
                rememberPriceKey(owner.priceKey)
                for row in identityRowIdentitiesByPriceKey[owner.priceKey] ?? [] {
                    pendingRowPatches.append(
                        RefreshRowPatch(
                            collectionKey: row.collectionKey,
                            expectedPriceKey: row.priceKey,
                            expectedVariantID: row.variantID,
                            expectedMarketVariantID: row.marketVariantID,
                            change: .vendorBinding(
                                productID: card.tcgplayerId,
                                sku: variant.tcgplayerSkuId,
                                exactProductID: owner.exactPhysicalProductID,
                                cardID: card.uuid ?? card.id,
                                variantID: variant.variantId
                            )
                        )
                    )
                }
                if owner.itemKind == .sealedProduct {
                    for row in artworkRowIdentitiesByPriceKey[owner.priceKey] ?? []
                    where row.itemKind == .sealedProduct && row.imageURLIsMissing {
                        pendingRowPatches.append(
                            RefreshRowPatch(
                                collectionKey: row.collectionKey,
                                expectedPriceKey: row.priceKey,
                                expectedVariantID: row.variantID,
                                expectedMarketVariantID: row.marketVariantID,
                                change: .sealedArtwork(url: artworkURL, checkedAt: .now)
                            )
                        )
                    }
                }
            }
        }
        return applied
    }

    private func recordActiveArtworkMiss(for owners: [MarketPriceTarget]) {
        guard storageContinuation?() ?? true else { return }
        for owner in owners where owner.itemKind == .sealedProduct {
            for row in artworkRowIdentitiesByPriceKey[owner.priceKey] ?? []
            where row.itemKind == .sealedProduct && row.imageURLIsMissing {
                pendingRowPatches.append(
                    RefreshRowPatch(
                        collectionKey: row.collectionKey,
                        expectedPriceKey: row.priceKey,
                        expectedVariantID: row.variantID,
                        expectedMarketVariantID: row.marketVariantID,
                        change: .sealedArtwork(url: nil, checkedAt: .now)
                    )
                )
            }
        }
        activeFallbackStagedWrites += owners.count
    }

    @discardableResult
    private func saveActiveContext() -> Bool {
        guard storageContinuation?() ?? true, !Task.isCancelled else { return false }
        guard let identities = identityStore, let store = refreshStore else { return false }
        // Preserve identity-then-price checkpoint order. The price store
        // reevaluates its pending writes in a separate fresh context.
        guard identities.save(index: identityIndex) else {
            refreshStore?.index?.reload()
            identityIndex?.reload()
            pendingRowPatches.removeAll()
            return false
        }
        guard store.save() else {
            identityIndex?.reload()
            pendingRowPatches.removeAll()
            return false
        }
        return applyPendingRowPatches().saved
    }

    /// The coordinator calls its checkpoint callback after a successful vendor
    /// batch. That callback is a durability opportunity, not a requirement to
    /// save every batch: keep the same wall-clock budget as the other lanes.
    private func checkpointActiveContextIfDue(force: Bool = false) -> Bool {
        let checkpointState = PerformanceSignpost.beginInterval(
            "priceRefresh.checkpointActiveContext",
            id: PerformanceSignpost.makeID(),
            "staged=\(activeFallbackStagedWrites)"
        )
        var checkpointOutcome = "not-due"
        defer {
            PerformanceSignpost.endInterval(
                "priceRefresh.checkpointActiveContext",
                checkpointState,
                "staged=\(activeFallbackStagedWrites),outcome=\(checkpointOutcome)"
            )
        }
        guard storageContinuation?() ?? true, !Task.isCancelled else {
            checkpointOutcome = "cancelled"
            return false
        }
        let due = force
            || activeFallbackStagedWrites >= PriceRefreshController.stagedWriteCeiling
            || Date.now.timeIntervalSince(activeFallbackLastCommitAt)
                >= PriceRefreshController.checkpointBudget
        guard due else { return true }
        let saved = saveActiveContext()
        if saved {
            activeFallbackStagedWrites = 0
            activeFallbackLastCommitAt = .now
            checkpointOutcome = "saved"
        } else {
            checkpointOutcome = "failed"
        }
        return saved
    }

    private func runFallback(
        _ candidates: [PriceRefreshController.FallbackCandidate],
        usesPriceFallback: Bool,
        marketPrices: PokemonMarketPriceResolver?,
        alreadyAttemptedMirrorIDs: Set<String> = [],
        intent: PriceRefreshRequest.Intent,
        progress: @escaping @Sendable (PriceRefreshProgress) async -> Void,
        store: PriceStore
    ) async -> (priced: Int, persistenceFailed: Bool, changedPrices: Bool, failed: Int) {
        let fallbackState = PerformanceSignpost.beginInterval(
            "priceRefresh.runFallback",
            id: PerformanceSignpost.makeID(),
            "candidates=\(candidates.count)"
        )
        var fallbackOutcome = "skipped"
        defer {
            PerformanceSignpost.endInterval(
                "priceRefresh.runFallback",
                fallbackState,
                "candidates=\(candidates.count),outcome=\(fallbackOutcome)"
            )
        }
        guard storageContinuation?() ?? true, !Task.isCancelled else {
            fallbackOutcome = "cancelled"
            return (0, false, false, 0)
        }
        guard !candidates.isEmpty else {
            await progress(.fallbackIdle)
            return (0, false, false, 0)
        }

        // An already established mapped identity remains priceable during a
        // catalog outage, even with the paid vendor disabled or unconfigured.
        var csvPriced = 0
        var csvWriteCount = 0
        var csvChanged = false
        var csvPersistenceFailed = false
        var csvFailures = Set<String>()
        var deduplicatedCandidates: [PriceRefreshController.FallbackCandidate] = []
        for candidate in PriceRefreshController.collapsingDuplicates(candidates) {
            guard storageContinuation?() ?? true, !Task.isCancelled else { break }
            let target = candidate.target
            var csvQuote: PriceLookup?
            if target.itemKind == .rawCard, target.importedIdentity == nil,
               !alreadyAttemptedMirrorIDs.contains(target.id), let marketPrices {
                do {
                    csvQuote = try await marketPrices.fallback(
                        cardID: candidate.card?.providerID ?? target.catalogPrintingID ?? target.printingID,
                        game: target.game, variant: target.variantID.map(PhysicalVariant.resolving),
                        printRun: target.pokemonPrintRun
                    )
                    if csvQuote?.usablePrice?.retainedAfterRefreshFailure == true {
                        csvQuote = nil
                        throw PriceQuoteError.providerUnavailable
                    }
                } catch {
                    guard storageContinuation?() ?? true, !Task.isCancelled else { break }
                    csvFailures.insert(target.id)
                    if store.recordFailure(game: target.game, printingID: target.printingID,
                        variantID: target.variantID, treatmentIDs: target.magicTreatmentIDsRaw) {
                        rememberPriceKey(target.id)
                        csvWriteCount += 1
                    } else { csvPersistenceFailed = true }
                }
            }
            if let quote = csvQuote {
                guard storageContinuation?() ?? true, !Task.isCancelled else { break }
                let previous = store.record(forKey: target.id)?.effectiveUnitMarketPriceUSD
                if store.store(
                    quote, game: target.game, printingID: target.printingID,
                    variantID: target.variantID, treatmentIDs: target.magicTreatmentIDsRaw,
                    refreshCheckedAt: .now
                ) {
                    rememberPriceKey(target.id)
                    csvWriteCount += 1
                    if case let .price(price) = quote {
                        csvPriced += 1
                        csvChanged = csvChanged || previous != price.unitMarketPriceUSD
                    }
                } else { csvPersistenceFailed = true }
                // A successful exact-source miss records the cooldown, but
                // still permits the configured vendor to supply a USD quote.
                if case .unavailable = quote { deduplicatedCandidates.append(candidate) }
            } else { deduplicatedCandidates.append(candidate) }
        }
        if csvWriteCount > 0 {
            // The free lane has no paid-vendor identity store to checkpoint.
            let saved = store.save()
            csvPersistenceFailed = csvPersistenceFailed || !saved
            if !saved { csvPriced = 0; csvChanged = false }
        }
        let eligibleCandidates = deduplicatedCandidates.filter {
            PriceRefreshController.permitsVendorWork(
                for: $0.target,
                usesFallback: usesPriceFallback
            )
        }
        guard !eligibleCandidates.isEmpty else {
            await progress(.fallbackDisabled(pending: deduplicatedCandidates.count))
            return (csvPriced, csvPersistenceFailed, csvChanged, csvFailures.count)
        }
        guard PriceVendorCredentials.hasKey else {
            await progress(.fallbackUnconfigured(pending: eligibleCandidates.count))
            return (csvPriced, csvPersistenceFailed, csvChanged, csvFailures.count)
        }
        fallbackOutcome = "running"

        let (identities, identityIndex) = makeIdentityState()
        // Catalog checkpoints can rekey rows or fill the evidence used by
        // fallback. Re-read the non-slab owners after those writes settle.
        let gradedKind = CollectionItemKind.gradedCard.rawValue
        let rowIdentities = PriceRefreshController.rowIdentitiesByPriceKey(
            in: ModelContext(modelContainer),
            matching: #Predicate { $0.itemKindRaw != gradedKind }
        )
        artworkRowIdentitiesByPriceKey = rowIdentities.mapValues {
            $0.filter(\.imageURLIsMissing)
        }
        identityRowIdentitiesByPriceKey = rowIdentities
        activeFallbackLastCommitAt = .now
        activeFallbackStagedWrites = 0
        defer {
            artworkRowIdentitiesByPriceKey = [:]
            identityRowIdentitiesByPriceKey = [:]
            activeFallbackLastCommitAt = .distantPast
            activeFallbackStagedWrites = 0
        }

        var priced = 0
        var changedPrices = false
        var stagedPriced = 0
        var persistenceFailed = false
        var completed = 0
        var stoppedByAllowance = false
        var budget = await fallbackService.budgetSnapshot()

        func publishFallbackProgress() async {
            await progress(.fallback(
                completed: completed,
                total: eligibleCandidates.count,
                remainingToday: budget.remainingToday
            ))
        }

        await publishFallbackProgress()

        @discardableResult
        func checkpoint(force: Bool = false) async -> Bool {
            let checkpointState = PerformanceSignpost.beginInterval(
                "priceRefresh.fallbackCheckpoint",
                id: PerformanceSignpost.makeID(),
                "force=\(force ? 1 : 0),staged=\(activeFallbackStagedWrites)"
            )
            var checkpointOutcome = "not-due"
            defer {
                PerformanceSignpost.endInterval(
                    "priceRefresh.fallbackCheckpoint",
                    checkpointState,
                    "force=\(force ? 1 : 0),outcome=\(checkpointOutcome)"
                )
            }
            guard storageContinuation?() ?? true, !Task.isCancelled else {
                checkpointOutcome = "cancelled"
                return false
            }
            let due = force
                || activeFallbackStagedWrites >= PriceRefreshController.stagedWriteCeiling
                || Date.now.timeIntervalSince(activeFallbackLastCommitAt)
                    >= PriceRefreshController.checkpointBudget
            guard due else { return true }
            let saved = saveActiveContext()
            if saved {
                priced += stagedPriced
                activeFallbackStagedWrites = 0
                activeFallbackLastCommitAt = .now
                let deltas = takePriceDeltas(from: store)
                if !deltas.isEmpty { await progress(.prices(deltas)) }
                checkpointOutcome = "saved"
            } else {
                persistenceFailed = true
                checkpointOutcome = "failed"
            }
            stagedPriced = 0
            return saved
        }

        var batchable: [CardGame: [MarketPriceTarget]] = [:]
        // The dictionary groups targets, while this list keeps foreground
        // refresh order stable when only some games have batchable work.
        var batchOrder: [CardGame] = []
        var needsIdentity: [PriceRefreshController.FallbackCandidate] = []
        for candidate in eligibleCandidates {
            let key = ProductIdentity.key(
                game: candidate.target.game,
                printingID: candidate.target.printingID,
                variantID: candidate.target.variantID,
                treatmentIDs: candidate.target.magicTreatmentIDsRaw
            )
            let cachedVariant = candidate.permitsStoredHandles && candidate.exactPhysicalProductID == nil
                ? (candidate.target.marketVariantID ?? identities.cachedVariantID(forKey: key, using: identityIndex))
                : nil
            let cachedCard = candidate.hasVendorHold ? nil : identities.cachedCardID(forKey: key, using: identityIndex)
            let external = candidate.externalLookups
            guard identities.fallbackCheckIsDue(
                forKey: key,
                minimumInterval: intent == .manual ? 0 : PriceRefreshController.fallbackRefreshInterval,
                using: identityIndex,
                hasDirectLookup: !external.isEmpty
            ) else {
                completed += 1
                await publishFallbackProgress()
                continue
            }
            if cachedVariant == nil, cachedCard == nil, external.isEmpty, !candidate.hasVendorHold,
               !identities.needsResolution(forKey: key, using: identityIndex) {
                completed += 1
                await publishFallbackProgress()
                continue
            }

            guard cachedVariant != nil || !external.isEmpty else {
                needsIdentity.append(candidate)
                continue
            }
            guard candidate.target.itemKind != .gradedCard else {
                completed += 1
                await publishFallbackProgress()
                continue
            }

            let game = candidate.target.game
            if batchable[game] == nil {
                batchOrder.append(game)
            }
            batchable[game, default: []].append(
                MarketPriceTarget(
                    priceKey: key,
                    game: candidate.target.game,
                    printingID: candidate.target.printingID,
                    variantID: candidate.target.variantID,
                    itemKind: candidate.target.itemKind,
                    marketVariantID: cachedVariant,
                    lookupCandidates: external,
                    currentAmount: nil,
                    lastCheckedAt: candidate.target.lastCheckedAt,
                    justTCGFetchedAt: candidate.target.justTCGFetchedAt,
                    magicTreatmentIDsRaw: candidate.target.magicTreatmentIDsRaw,
                    requiresFullResponse: intent == .manual || !candidate.target.hasPrice
                        || candidate.target.needsArtwork,
                    exactPhysicalProductID: candidate.exactPhysicalProductID,
                    pokemonPrintRun: candidate.target.pokemonPrintRun,
                    isJapanese: ProductCatalogIdentity.game(for: candidate.target.game,
                        catalogID: candidate.card?.providerID ?? candidate.target.catalogPrintingID ?? candidate.target.printingID) == .pokemonJapan
                )
            )
        }

        let coordinator = JustTCGRefreshCoordinator(
            client: JustTCGV1Client(transport: sharedTransport)
        )
        for game in batchOrder {
            guard let targets = batchable[game] else { continue }
            if Task.isCancelled || !(storageContinuation?() ?? true) { break }
            let useDelta = JustTCGSyncLedger()
                .checkpoint(game: game, apiVersion: JustTCGV1Client.apiVersion)
                .supportsDeltaSync
            let completedBeforeGame = completed
            let total = eligibleCandidates.count
            let remainingToday = budget.remainingToday
            let report = await coordinator.refresh(
                targets,
                game: game,
                lane: .background,
                useDelta: intent == .automatic && useDelta,
                onProgress: { report in
                    await progress(.fallback(
                        completed: completedBeforeGame + report.targetsChecked,
                        total: total,
                        remainingToday: remainingToday
                    ))
                },
                applyDetailed: { [self] card, variant, owners in
                    await self.applyActiveBatch(card: card, variant: variant, owners: owners)
                },
                unmatched: { [self] owners in
                    await self.recordActiveArtworkMiss(for: owners)
                },
                checked: { [self] owners, checkedAt in
                    await self.recordActiveFallbackChecks(owners, at: checkedAt)
                },
                checkpoint: { [self] in
                    await self.checkpointActiveContextIfDue()
                },
                finalCheckpoint: { [self] in
                    await self.checkpointActiveContextIfDue(force: true)
                }
            )
            PriceRefreshController.accumulateMarketRefreshReport(
                report,
                priced: &priced,
                changedPrices: &changedPrices
            )
            persistenceFailed = persistenceFailed || report.persistenceFailed
            completed += report.targetsChecked
            await publishFallbackProgress()

            switch report.stoppedReason {
            case let .dailyBudget(resetAt), let .monthlyBudget(resetAt):
                stoppedByAllowance = true
                await progress(.fallbackBudgetReached(
                    pending: max(eligibleCandidates.count - completed, 0),
                    resetAt: resetAt
                ))
            case let .rateLimited(retryAt):
                stoppedByAllowance = true
                await progress(.fallbackRateLimited(
                    pending: max(eligibleCandidates.count - completed, 0),
                    retryAt: retryAt
                ))
            case .cancelled, .transportFailure, .none:
                break
            }
            if stoppedByAllowance { break }
        }

        for candidate in (stoppedByAllowance ? [] : needsIdentity) {
            if Task.isCancelled || !(storageContinuation?() ?? true) { break }
            let key = ProductIdentity.key(
                game: candidate.target.game,
                printingID: candidate.target.printingID,
                variantID: candidate.target.variantID,
                treatmentIDs: candidate.target.magicTreatmentIDsRaw
            )
            // A held printing ignores its cached handle and searches again.
            let cached = candidate.hasVendorHold ? nil : identities.cachedCardID(forKey: key, using: identityIndex)
            if cached == nil, !candidate.hasVendorHold, !identities.needsResolution(forKey: key, using: identityIndex) {
                completed += 1
                await publishFallbackProgress()
                continue
            }
            guard let subject = candidate.subject(vendorCardID: cached) else {
                completed += 1
                await publishFallbackProgress()
                continue
            }
            let outcome = await fallbackService.quote(
                for: subject,
                variant: candidate.target.variantID.map(PhysicalVariant.resolving),
                lane: .background
            )
            let identityStored = identities.record(
                outcome,
                forKey: key,
                treatmentIDs: candidate.target.magicTreatmentIDsRaw,
                using: identityIndex
            )
            guard identityStored else {
                persistenceFailed = true
                completed += 1
                await publishFallbackProgress()
                continue
            }

            switch outcome {
            case let .price(price, _, _):
                if store.store(
                    .price(price),
                    game: candidate.target.game,
                    printingID: candidate.target.printingID,
                    variantID: candidate.target.variantID,
                    treatmentIDs: candidate.target.magicTreatmentIDsRaw
                ) {
                    stagedPriced += 1
                    changedPrices = true
                    activeFallbackStagedWrites += 1
                    rememberPriceKey(candidate.target.id)
                } else {
                    persistenceFailed = true
                }
            case let .budgetReached(resetAt):
                stoppedByAllowance = true
                await progress(.fallbackBudgetReached(
                    pending: max(eligibleCandidates.count - completed, 0),
                    resetAt: resetAt
                ))
            case let .rateLimited(retryAt):
                stoppedByAllowance = true
                await progress(.fallbackRateLimited(
                    pending: max(eligibleCandidates.count - completed, 0),
                    retryAt: retryAt
                ))
            case .noListingForVariant, .noProductMatch, .unsupportedFinish,
                 .unsupportedTreatment, .requestFailed:
                break
            }
            completed += 1
            if stoppedByAllowance { break }

            budget = await fallbackService.budgetSnapshot()
            _ = await checkpoint()
            await publishFallbackProgress()
        }

        _ = await checkpoint(force: true)
        await publishFallbackProgress()
        if !stoppedByAllowance, !Task.isCancelled {
            budget = await fallbackService.budgetSnapshot()
            await progress(.fallbackFinished(
                checked: completed,
                priced: priced,
                remainingToday: budget.remainingToday
            ))
        }
        fallbackOutcome = stoppedByAllowance ? "stopped" : (Task.isCancelled ? "cancelled" : "completed")
        let unresolvedFailures = csvFailures.filter { store.record(forKey: $0)?.lastFailureAt != nil }.count
        return (priced + csvPriced, persistenceFailed || csvPersistenceFailed, changedPrices || csvChanged, unresolvedFailures)
    }

    private func recordActiveFallbackChecks(
        _ targets: [MarketPriceTarget],
        at date: Date
    ) -> Bool {
        guard storageContinuation?() ?? true else { return false }
        let (identities, index) = makeIdentityState()
        var allRecorded = true
        for target in targets {
            let recorded = identities.recordFallbackCheck(
                forKey: target.priceKey,
                treatmentIDs: target.magicTreatmentIDsRaw,
                at: date,
                using: index
            )
            allRecorded = allRecorded && recorded
        }
        return allRecorded
    }

    private func refreshGraded(
        _ targets: [PriceTarget],
        store: PriceStore,
        progress: @escaping @Sendable (PriceRefreshProgress) async -> Void
    ) async -> (
        priced: Int,
        persistenceFailed: Bool,
        lookupMisses: Int,
        transportFailures: Int,
        incompleteChecks: Int,
        unresolvedIdentities: Int
    ) {
        let gradedState = PerformanceSignpost.beginInterval(
            "priceRefresh.refreshGraded",
            id: PerformanceSignpost.makeID(),
            "targets=\(targets.count)"
        )
        var gradedOutcome = "skipped"
        defer {
            PerformanceSignpost.endInterval(
                "priceRefresh.refreshGraded",
                gradedState,
                "targets=\(targets.count),outcome=\(gradedOutcome)"
            )
        }
        let slabs = targets.filter {
            guard CardGameRegistry.standard.supports($0.game, .gradedPricing),
                  $0.itemKind == .gradedCard else { return false }
            return $0.marketVariantID != nil || $0.canResolveGradedVariant
        }
        guard !slabs.isEmpty, gradedLookupOverride != nil || PriceVendorCredentials.hasKey else {
            return (0, false, 0, 0, 0, 0)
        }
        gradedOutcome = "running"

        var byCard: [String: [PriceTarget]] = [:]
        for slab in slabs {
            guard let identity = slab.gradedIdentity else { continue }
            let handle = slab.marketVariantID.map { variant in
                slab.justTCGCardID.flatMap { $0.isEmpty ? nil : $0 }.map { "card:\($0)" } ?? "variant:\(variant)"
            } ?? "unbound"
            byCard[identity.groupingKey(game: slab.game) + "|" + handle, default: []].append(slab)
        }

        let client = JustTCGV2GradedClient(transport: sharedTransport,
            magicCardLoader: JustTCGV2GradedClient.loadMagicCard)
        var priced = 0
        var persistenceFailed = false
        var lookupMisses = 0
        var transportFailures = 0
        var incompleteChecks = 0
        var unresolvedIdentities = 0
        var stagedPriced = 0
        var stagedWriteCount = 0
        var lastCommitAt = Date.now

        // Collection state is represented by keys and identity values only.
        // A vendor response can arrive after any one of these rows was removed
        // or rekeyed, so the checkpoint will re-fetch and validate it.
        let gradedKind = CollectionItemKind.gradedCard.rawValue
        let gradedRowsByPriceKey = PriceRefreshController.rowIdentitiesByPriceKey(
            in: ModelContext(modelContainer),
            matching: #Predicate { $0.itemKindRaw == gradedKind }
        )

        func selectGradedVariant(
            from variants: [GradedVariant],
            target: PriceTarget
        ) -> GradedVariant? {
            guard let company = target.gradingCompany else { return nil }
            let value = JustTCGV2GradedClient.normalizedVendorGrade(target.grade)
            let label = target.gradeLabel ?? (value == nil ? target.grade : nil)
            guard value != nil || label != nil || target.gradingQualifier != nil else {
                return nil
            }
            return ScannedGradedResolver.matchingVariant(
                in: variants,
                for: GradedSlabEvidence(
                    company: company,
                    grade: CardGrade(
                        value: value,
                        label: label,
                        qualifier: target.gradingQualifier
                    ),
                    certificationNumber: nil,
                    labelCardText: []
                ),
                finish: target.variantID.map(PhysicalVariant.resolving),
                printRun: target.pokemonPrintRun,
                isJapanese: target.gradedIdentity?.vendorGame(for: target.game) == .pokemonJapan,
                boundVariantID: target.marketVariantID,
                catalogID: target.gradedIdentity?.catalogID ?? target.catalogPrintingID
            )
        }

        func checkpoint(force: Bool = false) async {
            let checkpointState = PerformanceSignpost.beginInterval(
                "priceRefresh.gradedCheckpoint",
                id: PerformanceSignpost.makeID(),
                "force=\(force ? 1 : 0),writes=\(stagedWriteCount)"
            )
            var checkpointOutcome = "not-due"
            defer {
                PerformanceSignpost.endInterval(
                    "priceRefresh.gradedCheckpoint",
                    checkpointState,
                    "force=\(force ? 1 : 0),outcome=\(checkpointOutcome)"
                )
            }
            guard storageContinuation?() ?? true, !Task.isCancelled else {
                checkpointOutcome = "cancelled"
                return
            }
            let due = force
                || stagedWriteCount >= PriceRefreshController.stagedWriteCeiling
                || Date.now.timeIntervalSince(lastCommitAt)
                    >= PriceRefreshController.checkpointBudget
            guard due, stagedWriteCount > 0 else { return }
            if (storageContinuation?() ?? true), !Task.isCancelled, store.save() {
                let patchResult = applyPendingRowPatches()
                persistenceFailed = persistenceFailed || !patchResult.saved
                priced += stagedPriced
                stagedPriced = 0
                stagedWriteCount = 0
                lastCommitAt = .now
                let deltas = takePriceDeltas(from: store)
                if !deltas.isEmpty { await progress(.prices(deltas)) }
                checkpointOutcome = "saved"
            } else {
                persistenceFailed = true
                pendingRowPatches.removeAll()
                identityIndex?.reload()
                // PriceStore discards this checkpoint's staged writes after a
                // failed save. Do not count them in a later successful batch.
                stagedPriced = 0
                stagedWriteCount = 0
                checkpointOutcome = "failed"
            }
        }

        func recordMiss(
            _ target: PriceTarget,
            status: GradedMarketCoverageStatus,
            variants: [GradedVariant] = []
        ) {
            let accepted: Bool
            if target.marketVariantID != nil {
                // An omitted bound listing is an attempted lookup, not new
                // price evidence. Preserve its quote and advance retry state.
                accepted = store.recordLookupStatus(
                    .gradedVariantUnavailable, game: target.game,
                    printingID: target.printingID, variantID: target.variantID,
                    treatmentIDs: target.magicTreatmentIDsRaw
                )
            } else {
                let coverage = GradedMarketCoverage(
                    status: status,
                    variants: variants,
                    targetCompany: target.gradingCompany,
                    targetGrade: CardGrade(
                        value: JustTCGV2GradedClient.normalizedVendorGrade(target.grade),
                        label: target.gradeLabel,
                        qualifier: target.gradingQualifier
                    )
                )
                accepted = store.recordGradedMarketCoverage(
                    coverage,
                    game: target.game,
                    printingID: target.printingID,
                    variantID: target.variantID,
                    treatmentIDs: target.magicTreatmentIDsRaw
                )
            }
            if accepted {
                stagedWriteCount += 1
                rememberPriceKey(target.id)
            } else {
                persistenceFailed = true
            }
        }

        for (_, group) in byCard.sorted(by: { $0.key < $1.key }) {
            if Task.isCancelled || !(storageContinuation?() ?? true) { break }
            guard let identity = group.first?.gradedIdentity,
                  let game = group.first?.game else { continue }
            let variants: [GradedVariant]
            do {
                let lookup: GradedVariantLookupResult
                if let gradedLookupOverride {
                    lookup = try await gradedLookupOverride(identity, game)
                } else if let handle = group.first?.marketVariantID {
                    lookup = try await client.lookupRetained(identity: identity, game: game,
                        cardID: group.first?.justTCGCardID, variantID: handle, lane: .background)
                } else {
                    lookup = try await client.lookup(identity: identity, game: game, lane: .background)
                }
                switch lookup {
                case let .matched(values):
                    variants = values
                case .cardFoundWithoutGradedVariants:
                    lookupMisses += group.count
                    for target in group {
                        recordMiss(target, status: .noGradedListings)
                    }
                    await checkpoint()
                    continue
                case .noProductMatch:
                    lookupMisses += group.count
                    for target in group {
                        recordMiss(target, status: .cardNotTracked)
                    }
                    await checkpoint()
                    continue
                case .incompleteSearch, .localIdentityUnresolved:
                    if lookup == .incompleteSearch { incompleteChecks += group.count }
                    else { unresolvedIdentities += group.count }
                    for target in group {
                        if store.recordLookupStatus(lookup == .incompleteSearch ? .gradedSearchIncomplete : .gradedIdentityUnresolved,
                            game: target.game, printingID: target.printingID, variantID: target.variantID,
                            treatmentIDs: target.magicTreatmentIDsRaw) { stagedWriteCount += 1 }
                    }
                    await checkpoint()
                    continue
                }
            } catch {
                // A single graded product lookup is independent of the other
                // groups. Do not abandon every later slab because one request
                // failed; leave this group untouched so its prior price and
                // retry state remain honest, then continue the bounded pass.
                if Task.isCancelled { break }
                transportFailures += group.count
                for target in group {
                    if store.recordFailure(game: target.game, printingID: target.printingID,
                        variantID: target.variantID, treatmentIDs: target.magicTreatmentIDsRaw) { stagedWriteCount += 1 }
                }
                await checkpoint()
                continue
            }

            let byVariantID = Dictionary(grouping: variants, by: \.id).compactMapValues { values in
                Set(values).count == 1 ? values.first : nil
            }
            for target in group {
                guard storageContinuation?() ?? true, !Task.isCancelled else { break }
                let variant: GradedVariant?
                if let handle = target.marketVariantID {
                    variant = byVariantID[handle].flatMap { selectGradedVariant(from: [$0], target: target) }
                } else {
                    variant = selectGradedVariant(from: variants, target: target)
                }
                guard let variant else {
                    lookupMisses += 1
                    recordMiss(target, status: .gradeNotListed, variants: variants)
                    continue
                }

                let owner = gradedRowsByPriceKey[target.id]?.first
                let priceKey = PriceRecord.key(game: target.game,
                    printingID: "justtcg:v2:\(variant.id)", variantID: target.variantID,
                    treatmentIDs: target.magicTreatmentIDsRaw)
                let accepted: Bool
                if let owner {
                    accepted = store.enqueueGradedBinding(variant, collectionKey: owner.collectionKey,
                        expectedPriceKey: owner.priceKey, expectedVariantID: owner.variantID,
                        expectedMarketVariantID: owner.marketVariantID, game: target.game,
                        treatmentIDs: target.magicTreatmentIDsRaw, at: .now)
                } else {
                    accepted = GradedVariantBinding.storeUnboundVariantQuote(variant,
                        game: target.game, variantID: target.variantID,
                        treatmentIDs: target.magicTreatmentIDsRaw, store: store, at: .now).wasAccepted
                }
                if accepted {
                    if variant.marketPriceUSD != nil { stagedPriced += 1 }
                    stagedWriteCount += 1
                    rememberPriceKey(priceKey)
                }
                else { persistenceFailed = true }
            }
            await checkpoint()
        }
        await checkpoint(force: true)
        gradedOutcome = Task.isCancelled ? "cancelled" : "completed"
        return (priced, persistenceFailed, lookupMisses, transportFailures, incompleteChecks, unresolvedIdentities)
    }
}

/// One priced thing: a printing plus the physical variant the user owns.
struct PriceTarget: Hashable, Identifiable, Sendable {
    let game: CardGame
    let printingID: String
    let catalogPrintingID: String?
    let setCode: String
    var variantID: String?
    var pokemonPrintRun: PokemonPrintRun? = nil
    let importedIdentity: ImportedPriceIdentity?
    /// Persisted card identity used only when the catalog provider is down.
    /// Kept separate from `importedIdentity` so normal catalog-backed rows still
    /// use their provider id during the primary pass.
    var fallbackIdentity: ImportedPriceIdentity? = nil
    let catalogMetadataCheckedAt: Date?
    let lastFailureAt: Date?
    var lastFailureReasonRaw: String? = nil
    var lastPriceSource: PriceSource? = nil
    let hasPrice: Bool
    /// When this app last asked about it, successfully or not.
    let lastCheckedAt: Date?
    /// When a live JustTCG refresh last supplied a price for this row.
    var justTCGFetchedAt: Date? = nil
    /// Raw card, graded slab or sealed product.
    var itemKind: CollectionItemKind = .rawCard
    /// The vendor's variant handle already stored on the row, from the sealed or
    /// graded catalogue it was added out of.
    var marketVariantID: String? = nil
    /// Set by `PriceRefreshTargets.make` once every row in the position has a
    /// confirmed/settled finish and settled artwork/marketplace metadata.
    var needsPokemonCatalogPass: Bool = true
    /// The vendor's card handle already stored on the row. This is useful when a
    /// corrected raw-card finish must be resolved again but the card itself is
    /// already known.
    var justTCGCardID: String? = nil
    /// A provider-published TCGplayer product id is a safe card-level lookup
    /// when the catalog provider is unavailable. It avoids a name/set search;
    /// the requested finish is still selected and validated from the response.
    var tcgplayerProductID: String? = nil
    /// This row has no picture and the vendor's response carries one.
    ///
    /// Artwork rides along with the price, but a row can need one without
    /// needing the other: a sealed product priced yesterday is not stale, so it
    /// never entered a refresh, so the backfill never saw it and the placeholder
    /// box stayed forever. Missing artwork is its own reason to ask.
    var needsArtwork: Bool = false
    /// Enough of the underlying card to find it again in the graded catalogue.
    var gradedIdentity: GradedCardIdentity? = nil
    /// The slab's grader and grade, so a graded request asks only about what is
    /// owned rather than every permutation the vendor publishes.
    var gradingCompany: GradingCompany? = nil
    var grade: String? = nil
    /// The vendor's grade label and qualifier are part of identity. A BGS 10,
    /// BGS 10 Black Label and BGS 10 OC are not interchangeable holdings.
    var gradeLabel: String? = nil
    var gradingQualifier: String? = nil
    /// Treatment ids are part of the price identity. A direct provider product
    /// handle belongs to the exact printing, so a response may safely write a
    /// treated record under its own key; only handle-less searches are refused.
    var magicTreatmentIDsRaw: [String] = []

    /// Whether this row exists only in the market vendor's catalogue.
    ///
    /// A booster box has no TCGdex or Scryfall identity by construction, so
    /// asking those providers about one spends a request to learn nothing and
    /// then stamps a price failure that reads as though something went wrong.
    /// These go straight to the vendor, keyed by the handle the row carries.
    ///
    /// Sealed products have no external catalog identity. Graded slabs are
    /// vendor-native only after their stored variant handle is available;
    /// requestable handle-less slabs are handled by the separate v2 graded
    /// lookup, while incomplete rows are stamped unsupported before the catalog
    /// pass. Raw cards are intentionally not vendor-native: a catalog response
    /// may still provide a free price or the identity needed for a later
    /// fallback.
    var isVendorNative: Bool {
        itemKind == .sealedProduct
            || (itemKind == .gradedCard && marketVariantID != nil)
    }

    /// An unbound graded row can be asked about by the v2 catalogue when its
    /// underlying card, grader and grade value or label are all persisted. The
    /// vendor variant UUID is deliberately not required here: acquiring that
    /// UUID is the job of the background graded refresh.
    var canResolveGradedVariant: Bool {
        itemKind == .gradedCard
            && gradedIdentity != nil
            && gradingCompany != nil
            && (grade != nil || gradeLabel != nil)
            // Market discovery cannot prove the finish of the physical slab.
            // A bound slab may retain its exact market handle without one.
            && (variantID != nil || marketVariantID != nil)
    }

    var id: String {
        PriceRecord.key(
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: magicTreatmentIDsRaw
        )
    }

    var isTreatmentQualified: Bool {
        game == .magic && !magicTreatmentIDsRaw.isEmpty
    }

    /// One catalog response answers every variant of the same printing, so a
    /// collection holding a normal and a reverse copy costs one request.
    var printing: Printing {
        Printing(
            game: game,
            printingID: catalogPrintingID ?? printingID,
            setCode: setCode,
            importedIdentity: importedIdentity
        )
    }

    struct Printing: Hashable, Sendable {
        let game: CardGame
        let printingID: String
        let setCode: String
        let importedIdentity: ImportedPriceIdentity?
    }
}

struct ImportedPriceIdentity: Hashable, Sendable {
    let name: String
    let setName: String
    let cardNumber: String
}

extension PokemonFinishReconciliation {
    enum RepairKind: Equatable, Sendable {
        case catalogCorrection
        case quietBackfill
    }

    struct Repair: Sendable {
        let collectionKey: String
        let storedVariantID: String?
        let storedResolutionRaw: String?
        let target: PriceTarget
        let resolved: ResolvedVariant
        let kind: RepairKind
        let requiresConfirmation: Bool
        let pendingFinishID: String?
        let pendingFirstSeenAt: Date?
        let pendingRefreshID: UUID?
    }

    struct Assessment {
        let repairs: [Repair]
        let changedPendingRows: Int
        let pendingPatches: [RefreshRowPatch]

        init(
            repairs: [Repair],
            changedPendingRows: Int,
            pendingPatches: [RefreshRowPatch] = []
        ) {
            self.repairs = repairs
            self.changedPendingRows = changedPendingRows
            self.pendingPatches = pendingPatches
        }
    }

    /// Identifies only raw Pokémon rows represented by this exact price target
    /// and printing. Callers pass the already-materialized rows for the target's
    /// price key, so catalog refresh does not refetch collection rows per card.
    static func candidates(
        targets: [PriceTarget],
        card: IdentifiedCard,
        rows: [CollectedCard]
    ) -> [Repair] {
        guard card.game == .pokemon else { return [] }

        var repairs: [Repair] = []
        for target in targets {
            guard target.game == .pokemon,
                  target.itemKind == .rawCard,
                  target.importedIdentity == nil,
                  target.printing.printingID == card.providerID else {
                continue
            }
            for row in rows {
                guard !row.isUnverified,
                      row.priceKey == target.id,
                      row.providerID == card.providerID,
                      row.cardGame == .pokemon,
                      row.itemKind == .rawCard,
                      row.identityResolution != .imported,
                      row.variantID == target.variantID,
                      let resolved = repair(
                        storedVariantID: row.variantID,
                        storedResolution: row.variantResolution,
                        itemKind: row.itemKind,
                        printRun: row.pokemonPrintRun,
                        card: card
                      ) else {
                    continue
                }
                repairs.append(
                    Repair(
                        collectionKey: row.collectionKey,
                        storedVariantID: row.variantID,
                        storedResolutionRaw: row.variantResolutionRaw,
                        target: target,
                        resolved: resolved,
                        kind: .catalogCorrection,
                        requiresConfirmation: false,
                        pendingFinishID: row.pendingCatalogFinishID,
                        pendingFirstSeenAt: row.pendingCatalogFinishFirstSeenAt,
                        pendingRefreshID: row.pendingCatalogFinishRefreshID
                    )
                )
            }
        }
        return repairs
    }

    /// Applies the evidence policy to the live row snapshot. A missing finish
    /// can be backfilled immediately; a change to an existing automatic finish
    /// needs a second fresh result from a different refresh at least a day later.
    /// Pending evidence is returned as a guarded value patch. The caller saves
    /// it with the normal price-refresh checkpoint in a fresh serialized context.
    static func assess(
        targets: [PriceTarget],
        card: IdentifiedCard,
        rows: [CollectedCard],
        refreshID: UUID,
        at now: Date,
        confirmationInterval: TimeInterval = 24 * 60 * 60
    ) -> Assessment {
        guard card.game == .pokemon else {
            return Assessment(repairs: [], changedPendingRows: 0)
        }

        var repairs: [Repair] = []
        var pendingPatches: [RefreshRowPatch] = []

        func stagePendingFinish(
            for row: CollectedCard,
            replacement: PendingCatalogFinishState
        ) {
            let expected = PendingCatalogFinishState.read(from: row)
            guard expected != replacement else { return }
            pendingPatches.append(
                RefreshRowPatch(
                    collectionKey: row.collectionKey,
                    expectedPriceKey: row.priceKey,
                    expectedVariantID: row.variantID,
                    expectedMarketVariantID: row.justTCGVariantID,
                    change: .pendingCatalogFinish(
                        expected: expected,
                        replacement: replacement
                    )
                )
            )
        }

        for target in targets where target.game == .pokemon
            && target.itemKind == .rawCard
            && target.importedIdentity == nil
            && target.printing.printingID == card.providerID {
            for row in rows where !row.isUnverified
                && row.priceKey == target.id
                && row.providerID == card.providerID
                && row.cardGame == .pokemon
                && row.itemKind == .rawCard
                && row.identityResolution != .imported
                && row.variantID == target.variantID {
                let storedResolution = row.variantResolution
                guard row.pokemonPrintRun == nil || row.pokemonPrintRun == .unlimited else {
                    stagePendingFinish(
                        for: row,
                        replacement: PendingCatalogFinishState(
                            id: nil,
                            firstSeenAt: nil,
                            refreshID: nil
                        )
                    )
                    continue
                }
                let canBackfill = row.variantID == nil
                    && (storedResolution == nil || storedResolution?.isAutomatic == true)
                // A finish outside a reviewed card's list waits for the person
                // holding the card, however it was originally chosen.
                let canCorrect = row.variantID != nil && storedResolution?.isAutomatic == true
                    && !(row.variantID == "normal" && !card.variantEvidence.catalogVariants.contains(.normal))
                    && !PokemonVariantRules.requiresPhysicalReview(
                        cardID: card.providerID,
                        variantID: row.variantID
                    )
                guard canBackfill || canCorrect else {
                    stagePendingFinish(
                        for: row,
                        replacement: PendingCatalogFinishState(
                            id: nil,
                            firstSeenAt: nil,
                            refreshID: nil
                        )
                    )
                    continue
                }

                let evidence = row.pokemonPrintRun == nil
                    ? card.variantEvidence
                    : card.variantEvidence.excludingFirstEditionPseudoFinish()
                // A sole supported scan option does not certify enough
                // coverage to change a previously stored finish.
                guard evidence.physicalCoverageVerified,
                      case let .resolved(resolved) = VariantResolver.resolve(evidence),
                      let variant = resolved.variant else {
                    stagePendingFinish(
                        for: row,
                        replacement: PendingCatalogFinishState(
                            id: nil,
                            firstSeenAt: nil,
                            refreshID: nil
                        )
                    )
                    continue
                }
                if variant.id == row.variantID {
                    stagePendingFinish(
                        for: row,
                        replacement: PendingCatalogFinishState(
                            id: nil,
                            firstSeenAt: nil,
                            refreshID: nil
                        )
                    )
                    continue
                }

                if canBackfill {
                    repairs.append(
                        Repair(
                            collectionKey: row.collectionKey,
                            storedVariantID: row.variantID,
                            storedResolutionRaw: row.variantResolutionRaw,
                            target: target,
                            resolved: resolved,
                            kind: .quietBackfill,
                            requiresConfirmation: false,
                            pendingFinishID: row.pendingCatalogFinishID,
                            pendingFirstSeenAt: row.pendingCatalogFinishFirstSeenAt,
                            pendingRefreshID: row.pendingCatalogFinishRefreshID
                        )
                    )
                    continue
                }

                // This reviewed app mapping is stable evidence, rather than a
                // mutable provider finish change requiring two observations.
                if PokemonTCGCSVMapping.byCardID[card.providerID] != nil, variant == .holo {
                    repairs.append(Repair(
                        collectionKey: row.collectionKey, storedVariantID: row.variantID,
                        storedResolutionRaw: row.variantResolutionRaw, target: target,
                        resolved: resolved, kind: .catalogCorrection, requiresConfirmation: false,
                        pendingFinishID: row.pendingCatalogFinishID,
                        pendingFirstSeenAt: row.pendingCatalogFinishFirstSeenAt,
                        pendingRefreshID: row.pendingCatalogFinishRefreshID
                    ))
                    continue
                }

                let pendingMatches = row.pendingCatalogFinishID == variant.id
                guard pendingMatches,
                      let firstSeenAt = row.pendingCatalogFinishFirstSeenAt,
                      let firstRefreshID = row.pendingCatalogFinishRefreshID,
                      firstRefreshID != refreshID,
                      now.timeIntervalSince(firstSeenAt) >= confirmationInterval else {
                    if !pendingMatches
                        || row.pendingCatalogFinishFirstSeenAt == nil
                        || row.pendingCatalogFinishRefreshID == nil {
                        stagePendingFinish(
                            for: row,
                            replacement: PendingCatalogFinishState(
                                id: variant.id,
                                firstSeenAt: now,
                                refreshID: refreshID
                            )
                        )
                    }
                    continue
                }

                repairs.append(
                    Repair(
                        collectionKey: row.collectionKey,
                        storedVariantID: row.variantID,
                        storedResolutionRaw: row.variantResolutionRaw,
                        target: target,
                        resolved: resolved,
                        kind: .catalogCorrection,
                        requiresConfirmation: true,
                        pendingFinishID: row.pendingCatalogFinishID,
                        pendingFirstSeenAt: row.pendingCatalogFinishFirstSeenAt,
                        pendingRefreshID: row.pendingCatalogFinishRefreshID
                    )
                )
            }
        }
        return Assessment(
            repairs: repairs,
            changedPendingRows: pendingPatches.count,
            pendingPatches: pendingPatches
        )
    }

    /// Applies all of a row's activity-backed changes in one sibling-context
    /// transaction. A row is untouched unless its outstanding acquisition
    /// activities account for its complete current quantity.
    static func apply(
        _ repair: Repair,
        card: IdentifiedCard,
        in container: ModelContainer
    ) -> Bool {
        do {
            return try CollectionWriteSerializer.perform(
                container: container,
                timeout: .wait
            ) { context in
        guard let row = CollectionStore(context: context).card(forKey: repair.collectionKey),
              row.collectionKey == repair.collectionKey,
              !row.isUnverified,
              row.variantID == repair.storedVariantID,
              row.variantResolutionRaw == repair.storedResolutionRaw,
              !repair.requiresConfirmation
                || (row.pendingCatalogFinishID == repair.pendingFinishID
                    && row.pendingCatalogFinishFirstSeenAt == repair.pendingFirstSeenAt
                    && row.pendingCatalogFinishRefreshID == repair.pendingRefreshID),
              row.priceKey == repair.target.id,
              self.repair(
                storedVariantID: row.variantID,
                storedResolution: row.variantResolution,
                itemKind: row.itemKind,
                printRun: row.pokemonPrintRun,
                card: card
              ) == repair.resolved else {
            return false
        }

        do {
            let key = row.collectionKey
            let descriptor = FetchDescriptor<CollectionActivity>(
                predicate: #Predicate { $0.collectionKey == key }
            )
            let activities = try context.fetch(descriptor)
                .filter { $0.kind.hasQuantityClaim && $0.signedQuantity > 0 && $0.remainingQuantity > 0 }
                .sorted {
                    if $0.occurredAt != $1.occurredAt {
                        return $0.occurredAt < $1.occurredAt
                    }
                    return $0.id.uuidString < $1.id.uuidString
                }

            var coveredQuantity = 0
            for activity in activities {
                let (sum, overflow) = coveredQuantity.addingReportingOverflow(
                    activity.remainingQuantity
                )
                guard !overflow else { return false }
                coveredQuantity = sum
            }
            guard coveredQuantity == row.quantity, !activities.isEmpty else {
                PerformanceSignpost.emitEvent(
                    "pokemonFinishReconciliationSkipped",
                    "reason=activityCoverage"
                )
                return false
            }

            guard let currentRow = CollectionStore(context: context).card(forKey: repair.collectionKey) else {
                return false
            }
            let claims = activities.map {
                CollectionVariantCorrectionClaim(
                    activityID: $0.id,
                    quantity: $0.remainingQuantity
                )
            }
            let mode: CollectionVariantCorrectionMode = repair.kind == .quietBackfill
                ? .quietBackfill
                : .visibleCorrection
            let source: CollectionActivitySource = repair.kind == .quietBackfill
                ? .catalogBackfill
                : .catalogUpdate
            return try CollectionStore(context: context).recordVariantCorrection(
                for: currentRow,
                to: repair.resolved,
                claims: claims,
                source: source,
                mode: mode
            ) != nil
        } catch {
            PerformanceSignpost.emitEvent(
                "pokemonFinishReconciliationSkipped",
                "reason=collectionCorrection"
            )
            return false
        }
            }
        } catch {
            PerformanceSignpost.emitEvent(
                "pokemonFinishReconciliationSkipped",
                "reason=collectionCorrection"
            )
            return false
        }
    }
}

/// The value-only request handed from the UI facade to the refresh model actor.
/// The actor builds its target snapshot after the migration gate is held, so a
/// row rekeyed while a caller waited cannot be written under an obsolete key.
struct PriceRefreshRequest: Sendable {
    enum Intent: Sendable { case automatic, manual }
    let intent: Intent
    let usesPriceFallback: Bool
    let includeImported: Bool
    let forceUnsupportedRetry: Bool
    let sortOldestFirst: Bool
    let maximumTargetCount: Int?
    let markRecentlyCheckedIfEmpty: Bool
    let gradedOnly: Bool

    init(
        usesPriceFallback: Bool,
        includeImported: Bool,
        forceUnsupportedRetry: Bool,
        sortOldestFirst: Bool,
        maximumTargetCount: Int?,
        markRecentlyCheckedIfEmpty: Bool,
        gradedOnly: Bool = false,
        intent: Intent = .automatic
    ) {
        self.intent = intent
        self.usesPriceFallback = usesPriceFallback
        self.includeImported = includeImported
        self.forceUnsupportedRetry = forceUnsupportedRetry
        self.sortOldestFirst = sortOldestFirst
        self.maximumTargetCount = maximumTargetCount
        self.markRecentlyCheckedIfEmpty = markRecentlyCheckedIfEmpty
        self.gradedOnly = gradedOnly
    }
}

struct PriceRefreshResult: Sendable, Equatable {
    let didRun: Bool
    let targetBuildFailed: Bool
    var wasPreempted: Bool = false
    var wasQueuedDuringSuspension: Bool = false
    var checkedCount: Int = 0
    var pricedCount: Int = 0
    var changedPrices: Bool = false
    var failedCount: Int = 0
}

enum PriceRefreshProgress: Sendable {
    case catalog(completed: Int, total: Int)
    case reconciling(completed: Int, total: Int)
    case prices([PriceDelta])
    case fallback(completed: Int, total: Int, remainingToday: Int)
    case fallbackIdle
    case fallbackDisabled(pending: Int)
    case fallbackUnconfigured(pending: Int)
    case fallbackBudgetReached(pending: Int, resetAt: Date)
    case fallbackRateLimited(pending: Int, retryAt: Date)
    case fallbackFinished(checked: Int, priced: Int, remainingToday: Int)
}

/// Progress is produced by the model actor at answer/checkpoint cadence. Keep
/// the actor from waking the main actor once per printing: the latest
/// presentation value is enough, while price deltas are merged losslessly and
/// a final flush preserves terminal progress.
actor PriceRefreshProgressRelay {
    private let consumer: @MainActor @Sendable (PriceRefreshProgress) -> Void
    private var pendingProgress: PriceRefreshProgress?
    private var pendingPriceDeltas: [String: PriceDelta] = [:]
    private var flushTask: Task<Void, Never>?

    init(consumer: @escaping @MainActor @Sendable (PriceRefreshProgress) -> Void) {
        self.consumer = consumer
    }

    func offer(_ value: PriceRefreshProgress) {
        switch value {
        case let .prices(deltas):
            // Price messages carry state, not presentation-only progress. Keep
            // every key's newest value even when a catalog/fallback progress
            // message arrives before the scheduled flush.
            for delta in deltas {
                pendingPriceDeltas[delta.key] = delta
            }
        default:
            pendingProgress = value
        }
        scheduleFlushIfNeeded()
    }

    func flushNow() async {
        flushTask?.cancel()
        flushTask = nil
        await flush()
    }

    private func scheduleFlushIfNeeded() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(PriceRefreshController.progressPublishInterval))
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    private func flush() async {
        // The scheduled task owns the current slot. Clearing it here allows
        // the next provider answer to schedule another coalesced hop.
        flushTask = nil
        let deltas = pendingPriceDeltas.values.sorted { $0.key < $1.key }
        pendingPriceDeltas.removeAll()
        let progress = pendingProgress
        pendingProgress = nil
        guard !deltas.isEmpty || progress != nil else { return }

        await MainActor.run {
            if !deltas.isEmpty { consumer(.prices(deltas)) }
            if let progress { consumer(progress) }
        }
    }
}

struct PriceRefreshWorkResult: Sendable {
    let checkedAt: Date
    let checked: Int
    let priced: Int
    let failed: Int
    let latestSourceUpdate: Date?
    let checkedUnstampedProvider: Bool
    let changedPrices: Bool
    let foundNothingNewer: Bool
    let providerUnreachable: Bool
    let persistenceFailed: Bool
    /// Owned graded targets for which the vendor returned no matching graded
    /// product or variant. This is distinct from a priced target and remains
    /// visible instead of being reported as though no slab needed attention.
    let gradedLookupMisses: Int
    /// Graded product requests that failed at the transport layer. These are
    /// distinct from a provider response with no matching listing.
    let gradedTransportFailures: Int
    let reconciledDuplicateRecords: Int
    let repairedFinishes: Int
    let backfilledFinishes: Int
    let priceDeltas: [PriceDelta]
    var missingMappings = 0
    /// Bounded searches without a complete provider answer, never negative coverage.
    var gradedIncompleteChecks = 0
    /// Targets whose trusted local identity could not resolve a vendor set.
    var gradedUnresolvedIdentities = 0
}

enum PriceRefreshWorkOutcome: Sendable {
    case noTargets
    case targetBuildFailed
    case cancelled(repairedFinishes: Int, backfilledFinishes: Int)
    case completed(PriceRefreshWorkResult)
}

/// Keeps prices current without ever claiming more than it knows.
///
/// Three separate promises, all of which the UI depends on:
///
/// - a refresh that fails leaves the previous price in place, labelled with its
///   real age, because yesterday's price beats no price;
/// - "checked" and "current as of" are different facts and are reported
///   separately, so a check that found no newer market data says exactly that;
/// - refreshing is per unique printing-and-variant, not per owned copy.
@MainActor
final class PriceRefreshController: ObservableObject {
    static let shared = PriceRefreshController()
    private var gamePricing = PriceQuoteService()
    func configureGamePricing(_ service: PriceQuoteService) { gamePricing = service }

    func hasStaleTargets(container: ModelContainer, usesPriceFallback: Bool) async -> Bool? {
        let pricing = gamePricing
        let actor = await PriceRefreshTargetModelActor.makeBackground(modelContainer: container)
        return await actor.hasStaleTargets(usesPriceFallback: usesPriceFallback, pricing: pricing)
    }

    func pendingCount(container: ModelContainer, usesPriceFallback: Bool, includeImported: Bool) async -> Int {
        let pricing = gamePricing
        let actor = await PriceRefreshTargetModelActor.makeBackground(modelContainer: container)
        return await actor.pendingCount(
            usesPriceFallback: usesPriceFallback, includeImported: includeImported, pricing: pricing
        )
    }

    enum Owner: Equatable, Sendable {
        case foreground
        case background
    }

    struct SuspensionToken: Hashable, Sendable {
        fileprivate let id: UUID
    }

    enum FallbackStatus: Equatable {
        case idle
        case disabled(pending: Int)
        case unconfigured(pending: Int)
        case available(remainingToday: Int)
        case running(completed: Int, total: Int, remainingToday: Int)
        case finished(checked: Int, priced: Int, remainingToday: Int)
        case budgetReached(pending: Int, resetAt: Date)
        case rateLimited(pending: Int, retryAt: Date)
    }

    struct Summary: Equatable {
        let checkedAt: Date
        let priced: Int
        let failed: Int
        /// The newest "market data current through" any provider reported.
        let latestSourceUpdate: Date?
        /// At least one successful provider response had no provider-side market
        /// timestamp. Such a response can be described as checked, but never as
        /// having no newer timestamp.
        let checkedUnstampedProvider: Bool
        /// Whether any stored unit price actually changed during this refresh.
        let changedPrices: Bool
        /// True when nothing the providers returned was newer than what was
        /// already stored. Saying so is more useful than implying an update.
        let foundNothingNewer: Bool
        /// The catalog provider could not be reached and the pass stopped early.
        /// Reported separately from `failed` because it is one fact about the
        /// network, not a count of cards with something wrong with them.
        var providerUnreachable = false
        /// At least one provider response or identity update could not be
        /// durably persisted. Network success is not presented as a complete
        /// refresh in this state.
        var persistenceFailed = false
        /// Number of redundant synced rows repaired and durably removed.
        var reconciledDuplicateRecords = 0
        /// Collection rows whose finish identity was corrected from fresh
        /// authoritative Pokémon catalog evidence.
        var repairedFinishes = 0
        /// Collection rows whose previously unknown finish was filled quietly.
        var backfilledFinishes = 0
        /// The refresh stopped after durably applying some finish work.
        var wasCancelled = false
        /// Owned graded targets with no matching vendor graded result.
        var gradedLookupMisses = 0
        /// Owned graded targets whose product lookup could not complete.
        var gradedTransportFailures = 0
        /// The target snapshot could not be read, so no refresh claim is safe.
        var targetBuildFailed = false
        var missingMappings = 0
        /// Retryable searches without a complete answer; prior coverage is retained.
        var gradedIncompleteChecks = 0
        /// Local identity gaps, separate from provider absence and transport errors.
        var gradedUnresolvedIdentities = 0
    }

    enum Status: Equatable {
        case idle
        case recentlyChecked
        case refreshing(completed: Int, total: Int)
        case reconciling(completed: Int, total: Int)
        case finished(Summary)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var fallbackStatus: FallbackStatus = .idle
    private var fallbackAvailabilityRevision: UInt = 0

    // The budget service is also used to restore fallback availability while no
    // refresh is running. The actor owns its own provider and persistence
    // services for the refresh itself.
    private let fallbackService = ProductPriceService.shared

    /// Opt-in, and off until a key is present. The catalog prices most of the
    /// collection for free; this is only for what it cannot reach.
    ///
    /// Read from `UserDefaults` rather than declared with `@AppStorage`: that
    /// wrapper is a SwiftUI `DynamicProperty` and only updates inside a `View`.
    /// The settings screen writes the same key.
    private var usesPriceFallback: Bool {
        UserDefaults.standard.bool(forKey: "usesPriceFallback")
    }

    /// Below this age a collection price check is skipped. TCGplayer itself only
    /// republishes every few hours at best, so asking more often buys nothing and
    /// costs the user's battery and the provider's bandwidth.
    nonisolated static let automaticRefreshInterval: TimeInterval = 8 * 60 * 60

    /// The fallback vendor has a monthly request ceiling. Rechecking a stable
    /// listing on every ordinary catalog refresh spends that allowance without
    /// improving the quote, so fallback requests run weekly per price identity.
    /// New items and explicit Price Check actions remain available immediately.
    nonisolated static let fallbackRefreshInterval: TimeInterval = 7 * 24 * 60 * 60

    /// Enough parallelism to make a few hundred cards quick, few enough to stay a
    /// polite client.
    nonisolated fileprivate static let maxConcurrentRequests = 4

    /// A short run of in-flight requests failing to reach the provider is taken
    /// as the provider being down. Small on purpose: the cost of being wrong is
    /// one retry, and the cost of being slow is minutes of timeouts.
    nonisolated fileprivate static let unreachableThreshold = maxConcurrentRequests

    /// The pass currently running, if any.
    ///
    /// Unstructured on purpose. A refresh is owned by this controller, not by
    /// whichever view happened to start it: the automatic pass is kicked off
    /// from a `task(id:)` whose identity is derived from the collection and its
    /// price records, which is exactly what the refresh writes. Running the work
    /// as a child of that task made every saved batch cancel the pass that
    /// produced it, silently, partway through. Cancellation is still available
    /// — `cancelRefresh()` — but it now means "the user left", which is the only
    /// thing it was ever supposed to mean.
    // Empty automatic passes can keep status idle throughout. Publish queue
    // ownership too so an observed refresh indicator clears when they finish.
    @Published private var activeRefresh: Task<PriceRefreshResult, Never>?
    private(set) var activeRefreshOwner: Owner?
    private var activeRefreshQueueID: UUID?
    private var preemptedRefreshQueueIDs: Set<UUID> = []
    private var activeRefreshContainer: ModelContainer?
    private var activeRefreshContinuation: StorageGenerationContinuation?
    private var activeQueueRequest: PriceRefreshRequest?
    private var suspensionTokens: Set<UUID> = []
    private var writeSuspensionRevision: UInt64 = 0
    private(set) var isSuspendedForWrite = false
    private var retainedQueueIDForSuspension: UUID?
    private var suspensionNeedsReplay = false
    private var statusBeforeWriteSuspension: Status?
    private var suspendedContainer: ModelContainer?
    private var suspendedContinuation: StorageGenerationContinuation?
    private weak var registeredPortfolio: PortfolioEngine?
    private weak var registeredPriceSnapshotStore: PriceSnapshotStore?
    private weak var registeredRevisionStore: StoreRevisionStore?
    private weak var registeredCompletionSignal: PriceRefreshCompletionSignal?
    private var pokemonFetchOverrideForTesting: PriceRefreshPokemonFetchOverride?
    /// A caller that arrives during a pass must not lose its newer targets.
    /// Keep a trailing request; the actor rebuilds its targets from the live
    /// context when it reaches that request rather than retaining model rows.
    private var pendingRefreshRequests: [PendingRefreshRequest] = []
    private var queueDrainWaiters: [CheckedContinuation<PriceRefreshResult, Never>] = []
    private var hasQueuedRefreshOutcomeToReport = false
    private var completedQueuedRefreshResult: PriceRefreshResult?

    private struct PendingRefreshRequest {
        var request: PriceRefreshRequest
        var owner: Owner
    }

    private var isRefreshing: Bool {
        if case .refreshing = status { return true }
        if case .reconciling = status { return true }
        return false
    }

    /// True for the whole controller-owned queue, including the brief setup
    /// and terminal windows where presentation status has not yet changed.
    var isPassInFlight: Bool {
        activeRefresh != nil || isRefreshing
    }

    /// The relay owns publication cadence. Never discard a newer count here:
    /// it may be the last answer before a slow request or a provider backoff.
    private func publishRefreshingProgress(
        completed: Int,
        total: Int,
        fallbackRemainingToday: Int? = nil
    ) {
        status = .refreshing(completed: completed, total: total)
        if let fallbackRemainingToday {
            fallbackStatus = .running(
                completed: completed,
                total: total,
                remainingToday: fallbackRemainingToday
            )
        }
    }

    private func consume(_ progress: PriceRefreshProgress) {
        switch progress {
        case let .catalog(completed, total):
            publishRefreshingProgress(
                completed: completed,
                total: total
            )
        case let .reconciling(completed, total):
            status = .reconciling(completed: completed, total: total)
        case let .prices(deltas):
            registeredPriceSnapshotStore?.apply(deltas)
            registeredPortfolio?.applyPriceDeltas(deltas)
        case let .fallback(completed, total, remainingToday):
            publishRefreshingProgress(
                completed: completed,
                total: total,
                fallbackRemainingToday: remainingToday
            )
        case .fallbackIdle:
            fallbackStatus = .idle
        case let .fallbackDisabled(pending):
            fallbackStatus = .disabled(pending: pending)
        case let .fallbackUnconfigured(pending):
            fallbackStatus = .unconfigured(pending: pending)
        case let .fallbackBudgetReached(pending, resetAt):
            fallbackStatus = .budgetReached(pending: pending, resetAt: resetAt)
        case let .fallbackRateLimited(pending, retryAt):
            fallbackStatus = .rateLimited(pending: pending, retryAt: retryAt)
        case let .fallbackFinished(checked, priced, remainingToday):
            fallbackStatus = .finished(
                checked: checked,
                priced: priced,
                remainingToday: remainingToday
            )
        }
    }

    private func apply(_ result: PriceRefreshWorkResult) {
        status = .finished(
            Summary(
                checkedAt: result.checkedAt,
                priced: result.priced,
                failed: result.failed,
                latestSourceUpdate: result.latestSourceUpdate,
                checkedUnstampedProvider: result.checkedUnstampedProvider,
                changedPrices: result.changedPrices,
                foundNothingNewer: result.foundNothingNewer,
                providerUnreachable: result.providerUnreachable,
                persistenceFailed: result.persistenceFailed,
                reconciledDuplicateRecords: result.reconciledDuplicateRecords,
                repairedFinishes: result.repairedFinishes,
                backfilledFinishes: result.backfilledFinishes,
                gradedLookupMisses: result.gradedLookupMisses,
                gradedTransportFailures: result.gradedTransportFailures,
                missingMappings: result.missingMappings,
                gradedIncompleteChecks: result.gradedIncompleteChecks,
                gradedUnresolvedIdentities: result.gradedUnresolvedIdentities
            )
        )
    }

    private func cancelledFinishSummary(from result: PriceRefreshWorkResult) -> Summary? {
        guard result.repairedFinishes > 0 || result.backfilledFinishes > 0 else { return nil }
        return Summary(
            checkedAt: result.checkedAt,
            priced: result.priced,
            failed: result.failed,
            latestSourceUpdate: result.latestSourceUpdate,
            checkedUnstampedProvider: result.checkedUnstampedProvider,
            changedPrices: result.changedPrices,
            foundNothingNewer: result.foundNothingNewer,
            providerUnreachable: result.providerUnreachable,
            persistenceFailed: result.persistenceFailed,
            reconciledDuplicateRecords: result.reconciledDuplicateRecords,
            repairedFinishes: result.repairedFinishes,
            backfilledFinishes: result.backfilledFinishes,
            wasCancelled: true,
            gradedLookupMisses: result.gradedLookupMisses,
            gradedTransportFailures: result.gradedTransportFailures,
            gradedIncompleteChecks: result.gradedIncompleteChecks,
            gradedUnresolvedIdentities: result.gradedUnresolvedIdentities
        )
    }

    /// Whether a target can make progress in a bounded refresh window.
    nonisolated static func canAttemptRefresh(
        _ target: PriceTarget,
        usesPriceFallback: Bool,
        hasVendorCredentials: Bool,
        pricing: PriceQuoteService
    ) -> Bool {
        switch target.itemKind {
        case .rawCard:
            return pricing.supportsStoredPrintingRefresh(for: target.game)
                || CardGameRegistry.standard.supports(target.game, .pricing)
        case .sealedProduct:
            return pricing.supportsSealedPricing(for: target.game)
                && hasVendorCredentials
                && permitsVendorWork(for: target, usesFallback: usesPriceFallback)
        case .gradedCard:
            guard pricing.supportsGradedPricing(for: target.game) else { return false }
            // Incomplete slabs can still receive the local capability stamp.
            return (target.marketVariantID == nil && !target.canResolveGradedVariant)
                || hasVendorCredentials
        }
    }

    /// Targets that a refresh should bother with.
    nonisolated static func staleTargets(
        from targets: [PriceTarget],
        now: Date = .now,
        usesPriceFallback: Bool = true,
        forceUnsupportedRetry: Bool = false,
        pricing: PriceQuoteService? = nil,
        usesGameRefreshIntervals: Bool = false
    ) -> [PriceTarget] {
        return targets.filter { target in
            if target.itemKind == .gradedCard,
               target.lastFailureReasonRaw == PricingDiagnosticReason.gradedFinishUnresolved.rawValue {
                return target.canResolveGradedVariant
            }
            // A recent legacy miss must not delay trying the newly available
            // source. Its shared cache/backoff bounds downloads independently.
            if target.game == .pokemon, target.itemKind == .rawCard, !target.hasPrice,
               target.lastFailureAt == nil,
               target.lastPriceSource != .tcgCSV,
               PokemonTCGCSVMapping.byCardID[target.catalogPrintingID ?? target.printingID] != nil {
                return true
            }
            if target.itemKind == .gradedCard,
               target.lastFailureAt == nil,
               target.lastFailureReasonRaw
                .flatMap(PricingDiagnosticReason.init(rawValue:))?.isGradedCoverageResult == true {
                guard target.canResolveGradedVariant else { return false }
                if forceUnsupportedRetry { return true }
                return target.lastCheckedAt.map {
                    now.timeIntervalSince($0) >= gradedCoverageRetryInterval
                } ?? true
            }
            if target.lastFailureReasonRaw == PricingDiagnosticReason.noSupportedProvider.rawValue {
                // A newly registered exact adapter supersedes a legacy raw
                // capability stamp, independently of the paid fallback setting.
                if target.itemKind == .rawCard,
                   pricing?.supportsStoredPrintingRefresh(for: target.game) == true { return true }
                // Raw capability results use the long interval. Unbound slabs
                // use their own weekly graded-catalog retry policy regardless
                // of the raw-price fallback preference.
                if forceUnsupportedRetry { return true }
                if target.itemKind == .gradedCard {
                    guard target.canResolveGradedVariant else { return false }
                    return target.lastCheckedAt.map {
                        now.timeIntervalSince($0) >= gradedCoverageRetryInterval
                    } ?? true
                }
                guard usesPriceFallback else { return false }
                return target.lastCheckedAt.map {
                    now.timeIntervalSince($0) >= noSupportedProviderRetryInterval
                } ?? true
            }
            // Automatic passes honor a provider's slower cadence for every
            // request it would make. A manual refresh keeps the shared interval.
            let refreshInterval = usesGameRefreshIntervals
                ? pricing?.automaticRefreshInterval(for: target.game) ?? automaticRefreshInterval
                : automaticRefreshInterval

            // A never-checked row needs an immediate first attempt. Later
            // passes respect the ordinary interval even if the
            // catalog has no quote or no artwork for this printing.
            if !target.hasPrice || target.needsArtwork {
                if forceUnsupportedRetry { return true }
                return target.lastCheckedAt.map {
                    now.timeIntervalSince($0) >= refreshInterval
                } ?? true
            }

            let identityResolvedAfterFailure = target.catalogPrintingID != nil
                && target.lastFailureAt != nil
                && target.catalogMetadataCheckedAt.map {
                    $0 > (target.lastCheckedAt ?? .distantPast)
                } == true
            if identityResolvedAfterFailure { return true }

            let priceNeedsRefresh = target.lastCheckedAt.map {
                now.timeIntervalSince($0) >= refreshInterval
            } ?? true
            guard target.importedIdentity != nil else { return priceNeedsRefresh }
            let metadataNeedsRefresh = target.catalogMetadataCheckedAt.map {
                now.timeIntervalSince($0) >= refreshInterval
            } ?? true
            return priceNeedsRefresh || metadataNeedsRefresh
        }
    }

    /// A capability gap is stable for much longer than a transport failure.
    /// Keeping this interval separate prevents an unpriceable identity from
    /// turning every launch into another request.
    nonisolated static let noSupportedProviderRetryInterval: TimeInterval = 30 * 24 * 60 * 60

    /// Graded catalog coverage changes as sales add new rows, so a successful
    /// miss is revisited weekly instead of treated as a stable capability gap.
    nonisolated static let gradedCoverageRetryInterval: TimeInterval = 7 * 24 * 60 * 60

    /// Every game's current valuation uses USD, independently of whether the
    /// optional paid fallback is enabled.
    nonisolated static func hasFinishedPrice(
        amount: Double?,
        currencyCode: String?,
        usesFallback: Bool
    ) -> Bool {
        guard let currencyCode else { return false }
        return PortfolioPriceEligibility.eligibleUnitPrice(
            amount: amount, currencyCode: currencyCode
        ) != nil
    }

    /// Pokémon collection valuation is always denominated in USD. Provider
    /// fallback configuration controls lookup order, never whether EUR is a
    /// completed canonical price.
    nonisolated static func hasFinishedPokemonPrice(
        amount: Double?,
        currencyCode: String?
    ) -> Bool {
        hasFinishedPrice(amount: amount, currencyCode: currencyCode, usesFallback: false)
    }

    /// Sealed artwork is part of the owned product, not an optional price
    /// enhancement. An exact sealed variant may therefore use the configured
    /// vendor connection for one missing-artwork backfill even when general
    /// catalog fallback pricing is disabled.
    nonisolated static func permitsVendorWork(
        for target: PriceTarget,
        usesFallback: Bool
    ) -> Bool {
        usesFallback || (target.itemKind == .sealedProduct && target.needsArtwork)
    }

    /// The actor rebuilds its target snapshot from the context after the
    /// migration gate is held, so the request never carries model objects or a
    /// stale display-order snapshot across the boundary.
    ///
    /// A second caller arriving while a pass is already running waits for that
    /// pass and queues any targets it added. Returning the second caller's
    /// targets was a silent no-op: pulling to refresh during the automatic
    /// startup check looked like a button that did nothing.
    func refresh(
        _ request: PriceRefreshRequest,
        container: ModelContainer,
        shouldContinue: StorageGenerationContinuation? = nil,
        owner: Owner = .foreground,
        identityRewritePermit: PriceIdentityRewritePermit? = nil
    ) async -> PriceRefreshResult {
        let controllerState = PerformanceSignpost.beginInterval(
            "priceRefresh.controller",
            id: PerformanceSignpost.makeID(),
            "maxTargets=\(request.maximumTargetCount.map(String.init) ?? "all")"
        )
        var controllerOutcome = "joined"
        defer {
            PerformanceSignpost.endInterval(
                "priceRefresh.controller",
                controllerState,
                "outcome=\(controllerOutcome)"
            )
        }
        guard shouldContinue?() ?? true else {
            controllerOutcome = "cancelled"
            return PriceRefreshResult(didRun: false, targetBuildFailed: false)
        }
        if isSuspendedForWrite {
            suspendedContainer = container
            suspendedContinuation = shouldContinue
            enqueuePending(request, owner: owner)
            hasQueuedRefreshOutcomeToReport = true
            completedQueuedRefreshResult = nil
            // Do not wait here: an enclosing migration operation may own the
            // migration gate that the exclusive writer is waiting to acquire.
            // Returning releases that gate; the queued request runs after the
            // writer resumes the controller.
            controllerOutcome = "queued-during-suspension"
            return PriceRefreshResult(
                didRun: false,
                targetBuildFailed: false,
                wasQueuedDuringSuspension: true
            )
        }
        if let activeRefresh {
            if owner == .foreground { activeRefreshOwner = .foreground }
            let suspensionRevision = writeSuspensionRevision
            enqueuePending(request, owner: owner)
            var result = await activeRefresh.value
            if writeSuspensionRevision != suspensionRevision {
                result.wasQueuedDuringSuspension = true
            }
            return result
        }

        // The active task represents the whole queue, not just the first pass.
        // A caller that joins after the first pass has completed must remain
        // suspended until its trailing targets have been processed too.
        fallbackAvailabilityRevision &+= 1
        let queueID = UUID()
        activeRefreshOwner = owner
        activeRefreshQueueID = queueID
        activeQueueRequest = request
        let task = Task { @MainActor [weak self] in
            guard let self else {
                return PriceRefreshResult(didRun: false, targetBuildFailed: false)
            }
            let runQueue = {
                await self.runRefreshQueue(
                    queueID: queueID,
                    startingWith: request,
                    container: container,
                    shouldContinue: shouldContinue
                )
            }
            if let identityRewritePermit {
                return await PriceIdentityRewriteAuthorization.withAuthorizedTask(
                    identityRewritePermit,
                    operation: runQueue
                )
            }
            return await runQueue()
        }
        activeRefresh = task
        activeRefreshContainer = container
        activeRefreshContinuation = shouldContinue
        let result = await task.value
        resumeQueueDrainWaitersIfReady(with: result)
        if let pending = pendingFallbackWork {
            await updateFallbackAvailability(pending: pending)
        }
        controllerOutcome = result.targetBuildFailed ? "target-build-failed" : (result.didRun ? "completed" : "empty-or-cancelled")
        return result
    }

    /// Pauses refresh queues for an identity rewrite. A normal suspension
    /// cancels and retains the active request; a scanner binding can instead
    /// let the active request reach its checkpoint and pause before trailing
    /// work, avoiding a full pass restart.
    func suspendPasses(cancelActivePass: Bool = true) async -> SuspensionToken {
        let token = UUID()
        suspensionTokens.insert(token)
        guard suspensionTokens.count == 1 else {
            // A scanner binding may already be waiting for the current pass
            // without cancelling it. If a real structural writer arrives
            // during that wait, upgrade the shared suspension and cancel the
            // active request instead of making that writer wait for the whole
            // provider pass as well.
            if cancelActivePass {
                retainActiveRequestForSuspension()
                activeRefresh?.cancel()
            }
            return SuspensionToken(id: token)
        }
        let passWasInFlight = activeRefresh != nil || isRefreshing
        writeSuspensionRevision &+= 1
        statusBeforeWriteSuspension = status
        isSuspendedForWrite = true
        retainedQueueIDForSuspension = nil
        suspensionNeedsReplay = false
        suspendedContainer = activeRefreshContainer
        suspendedContinuation = activeRefreshContinuation
        if cancelActivePass { retainActiveRequestForSuspension() }
        if !pendingRefreshRequests.isEmpty {
            hasQueuedRefreshOutcomeToReport = true
            completedQueuedRefreshResult = nil
        }
        if let activeRefresh {
            if cancelActivePass { activeRefresh.cancel() }
            _ = await activeRefresh.value
        }
        if passWasInFlight, suspensionNeedsReplay {
            status = .refreshing(completed: 0, total: 0)
        } else {
            // A non-cancelling scanner bind lets this request finish. Preserve
            // its terminal summary instead of replacing it with a fake 0/0
            // refresh state after the pass has already completed.
            statusBeforeWriteSuspension = status
        }
        return SuspensionToken(id: token)
    }

    private func retainActiveRequestForSuspension() {
        guard let queueID = activeRefreshQueueID,
              retainedQueueIDForSuspension != queueID else { return }
        if let activeQueueRequest {
            enqueuePending(
                activeQueueRequest,
                owner: activeRefreshOwner ?? .foreground
            )
            suspensionNeedsReplay = true
        }
        retainedQueueIDForSuspension = queueID
    }

    func resume(_ token: SuspensionToken) {
        guard suspensionTokens.remove(token.id) != nil else {
            assertionFailure("Unknown price-refresh suspension token")
            return
        }
        guard suspensionTokens.isEmpty else { return }
        isSuspendedForWrite = false
        retainedQueueIDForSuspension = nil
        suspensionNeedsReplay = false

        guard let container = suspendedContainer else {
            // Storage transitions explicitly abandon queued work when its
            // container is no longer available.
            pendingRefreshRequests.removeAll()
            suspendedContainer = nil
            suspendedContinuation = nil
            activeRefresh = nil
            activeRefreshOwner = nil
            activeRefreshQueueID = nil
            activeRefreshContainer = nil
            activeRefreshContinuation = nil
            activeQueueRequest = nil
            if case .refreshing(completed: 0, total: 0) = status {
                switch statusBeforeWriteSuspension {
                case .some(.finished), .some(.recentlyChecked), .some(.idle):
                    status = statusBeforeWriteSuspension ?? .idle
                case .some(.refreshing), .some(.reconciling), .none:
                    status = .idle
                }
            }
            statusBeforeWriteSuspension = nil
            resumeQueueDrainWaitersIfReady(
                with: PriceRefreshResult(didRun: false, targetBuildFailed: false)
            )
            return
        }
        guard let pending = takePendingRefresh() else {
            suspendedContainer = nil
            suspendedContinuation = nil
            activeRefresh = nil
            activeRefreshOwner = nil
            activeRefreshQueueID = nil
            activeRefreshContainer = nil
            activeRefreshContinuation = nil
            activeQueueRequest = nil
            if case .refreshing(completed: 0, total: 0) = status {
                switch statusBeforeWriteSuspension {
                case .some(.finished), .some(.recentlyChecked), .some(.idle):
                    status = statusBeforeWriteSuspension ?? .idle
                case .some(.refreshing), .some(.reconciling), .none:
                    status = .idle
                }
            }
            statusBeforeWriteSuspension = nil
            resumeQueueDrainWaitersIfReady(
                with: PriceRefreshResult(didRun: false, targetBuildFailed: false)
            )
            return
        }
        statusBeforeWriteSuspension = nil
        let continuation = suspendedContinuation
        let queueID = UUID()
        activeRefreshOwner = pending.owner
        activeRefreshQueueID = queueID
        activeQueueRequest = pending.request
        let task = Task { @MainActor [weak self] in
            guard let self else {
                return PriceRefreshResult(didRun: false, targetBuildFailed: false)
            }
            let result = await MagicTreatmentMigrationCoordinator.shared.withPriceRefresh(
                in: ModelContext(container),
                runsNetworkMigration: false,
                shouldContinue: continuation,
                operation: { _ in
                    await self.runRefreshQueue(
                        queueID: queueID,
                        startingWith: pending.request,
                        container: container,
                        shouldContinue: continuation
                    )
                }
            )
            guard let result else {
                self.clearUnstartedResumedQueue(queueID)
                let abandoned = PriceRefreshResult(didRun: false, targetBuildFailed: false)
                self.resumeQueueDrainWaitersIfReady(with: abandoned)
                return abandoned
            }
            self.resumeQueueDrainWaitersIfReady(with: result)
            return result
        }
        activeRefresh = task
        activeRefreshContainer = container
        activeRefreshContinuation = continuation
        Task { @MainActor [weak self] in
            _ = await task.value
            if let pending = self?.pendingFallbackWork {
                await self?.updateFallbackAvailability(pending: pending)
            }
        }
    }

    /// Waits for work queued while an exclusive writer held the migration gate.
    /// Callers must invoke this after releasing that gate, otherwise the queued
    /// pass could never reacquire it.
    func waitForQueuedRefreshesToFinish() async -> PriceRefreshResult? {
        if let completedQueuedRefreshResult {
            return completedQueuedRefreshResult
        }
        guard activeRefresh != nil || !pendingRefreshRequests.isEmpty || isSuspendedForWrite else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            queueDrainWaiters.append(continuation)
        }
    }

    private func resumeQueueDrainWaitersIfReady(with result: PriceRefreshResult) {
        guard activeRefresh == nil,
              pendingRefreshRequests.isEmpty,
              !isSuspendedForWrite else { return }
        if hasQueuedRefreshOutcomeToReport {
            completedQueuedRefreshResult = result
            hasQueuedRefreshOutcomeToReport = false
        }
        guard !queueDrainWaiters.isEmpty else { return }
        let waiters = queueDrainWaiters
        queueDrainWaiters.removeAll()
        waiters.forEach { $0.resume(returning: result) }
    }

    /// Stops the pass in progress. The only legitimate reason is that the work
    /// has genuinely been abandoned — never that its own writes changed the
    /// data some view is keyed on.
    func cancelRefresh() {
        activeRefresh?.cancel()
        pendingRefreshRequests.removeAll()
        if isSuspendedForWrite {
            statusBeforeWriteSuspension = nil
            suspendedContainer = nil
            suspendedContinuation = nil
            status = .idle
        }
        resumeQueueDrainWaitersIfReady(
            with: PriceRefreshResult(didRun: false, targetBuildFailed: false)
        )
    }

    /// Cancels the active queue only when it is still owned by the requested
    /// lifecycle. A foreground join promotes a background queue, so background
    /// task expiration can no longer cancel work the app now owns.
    @discardableResult
    func cancelRefresh(onlyIfOwnedBy owner: Owner) -> Bool {
        guard activeRefreshOwner == owner,
              let activeRefresh else { return false }
        if owner == .background, let activeRefreshQueueID {
            preemptedRefreshQueueIDs.insert(activeRefreshQueueID)
            pendingRefreshRequests.removeAll()
        }
        activeRefresh.cancel()
        return true
    }

    /// Foreground startup waits only for a background-owned pass to unwind.
    @discardableResult
    func preemptBackgroundPass() async -> Bool {
        guard activeRefreshOwner == .background,
              let activeRefresh,
              let activeRefreshQueueID else { return false }
        preemptedRefreshQueueIDs.insert(activeRefreshQueueID)
        pendingRefreshRequests.removeAll()
        activeRefresh.cancel()
        _ = await activeRefresh.value
        return true
    }

    private func clearUnstartedResumedQueue(_ queueID: UUID) {
        guard activeRefreshQueueID == queueID else { return }
        activeRefresh = nil
        activeRefreshOwner = nil
        activeRefreshQueueID = nil
        activeRefreshContainer = nil
        activeRefreshContinuation = nil
        activeQueueRequest = nil
        // A newer exclusive writer owns the suspended snapshot and pending
        // request now. This resumed task only owns the active markers it set;
        // clearing the shared suspension here drops the request permanently.
        if isSuspendedForWrite { return }
        if !(suspendedContinuation?() ?? true) {
            pendingRefreshRequests.removeAll()
        }
        suspendedContainer = nil
        suspendedContinuation = nil
        if case .refreshing(completed: 0, total: 0) = status { status = .idle }
        registeredCompletionSignal?.advance()
    }

    private func runRefreshQueue(
        queueID: UUID,
        startingWith initialRequest: PriceRefreshRequest,
        container: ModelContainer,
        shouldContinue: StorageGenerationContinuation?
    ) async -> PriceRefreshResult {
        var totalChecked = 0
        var totalPriced = 0
        var anyChangedPrices = false
        var totalFailed = 0
        func makeResult(didRun: Bool, targetBuildFailed: Bool) -> PriceRefreshResult {
            PriceRefreshResult(
                didRun: didRun,
                targetBuildFailed: targetBuildFailed,
                wasPreempted: preemptedRefreshQueueIDs.contains(queueID),
                checkedCount: totalChecked,
                pricedCount: totalPriced,
                changedPrices: anyChangedPrices,
                failedCount: totalFailed
            )
        }
        var didBeginPortfolioRefresh = false
        var requiresPortfolioReplay = false
        defer {
            if didBeginPortfolioRefresh {
                // The replay gate is settled for every terminal outcome,
                // including cancellation and target-build failure. It is tied
                // to the controller's queue, not the happy path.
                if shouldContinue?() ?? true {
                    registeredPortfolio?.endPriceRefresh(
                        context: container.mainContext,
                        requiresReplay: requiresPortfolioReplay
                    )
                } else {
                    pendingRefreshRequests.removeAll()
                    registeredPortfolio?.cancelPriceRefresh()
                }
            }
            activeRefresh = nil
            activeRefreshOwner = nil
            activeRefreshQueueID = nil
            activeRefreshContainer = nil
            activeRefreshContinuation = nil
            activeQueueRequest = nil
            registeredCompletionSignal?.advance()
            preemptedRefreshQueueIDs.remove(queueID)
            if !isSuspendedForWrite,
               case .refreshing(completed: 0, total: 0) = status {
                status = .idle
            }
        }
        // The active marker is cleared in the same actor turn as the final
        // empty-queue check. A late caller can therefore either join a live
        // queue or start a new one; it cannot enqueue work after this queue has
        // already decided there is nothing left to process.
        guard shouldContinue?() ?? true else {
            pendingRefreshRequests.removeAll()
            return makeResult(didRun: false, targetBuildFailed: false)
        }
        registeredPortfolio?.beginPriceRefresh()
        didBeginPortfolioRefresh = true
        activeQueueRequest = initialRequest
        let worker = await PriceRefreshModelActor.makeBackground(modelContainer: container)
        await worker.configureGamePricing(gamePricing)
        if let pokemonFetchOverrideForTesting {
            await worker.setPokemonFetchOverrideForTesting(pokemonFetchOverrideForTesting)
        }
        let relay = PriceRefreshProgressRelay { [weak self] value in
            guard shouldContinue?() ?? true else { return }
            self?.consume(value)
        }
        let progress: @Sendable (PriceRefreshProgress) async -> Void = { value in
            await relay.offer(value)
        }
        var request = initialRequest
        var didRun = false
        var targetBuildFailed = false
        var lastCompletedResult: PriceRefreshWorkResult?
        while true {
            let outcome = await worker.run(
                request,
                progress: progress,
                shouldContinue: shouldContinue
            )
            await relay.flushNow()
            switch outcome {
            case .noTargets:
                if request.markRecentlyCheckedIfEmpty {
                    markRecentlyChecked()
                }
            case .targetBuildFailed:
                targetBuildFailed = true
                status = .finished(
                    Summary(
                        checkedAt: .now,
                        priced: 0,
                        failed: 0,
                        latestSourceUpdate: nil,
                        checkedUnstampedProvider: false,
                        changedPrices: false,
                        foundNothingNewer: false,
                        targetBuildFailed: true
                    )
                )
            case let .cancelled(repairedFinishes, backfilledFinishes):
                requiresPortfolioReplay = true
                if shouldContinue?() ?? true {
                    if let fingerprint = await worker.priceValuesFingerprint() {
                        registeredRevisionStore?.expectPriceValuesFingerprint(fingerprint)
                    }
                }
                // Cancellation can happen after one or more durable
                // checkpoints. The live delta channel may have been partial;
                // finish with the same authoritative read used by success so
                // the snapshot cannot remain stale until an unrelated edit.
                if shouldContinue?() ?? true {
                    await registeredPriceSnapshotStore?.rebuild(container: container)
                }
                if repairedFinishes > 0 || backfilledFinishes > 0 {
                    status = .finished(
                        Summary(
                            checkedAt: .now,
                            priced: 0,
                            failed: 0,
                            latestSourceUpdate: nil,
                            checkedUnstampedProvider: false,
                            changedPrices: false,
                            foundNothingNewer: false,
                            repairedFinishes: repairedFinishes,
                            backfilledFinishes: backfilledFinishes,
                            wasCancelled: true
                        )
                    )
                } else {
                    if !isSuspendedForWrite { status = .idle }
                }
                return makeResult(didRun: didRun, targetBuildFailed: targetBuildFailed)
            case let .completed(result):
                requiresPortfolioReplay = true
                didRun = true
                totalChecked += result.checked
                totalPriced += result.priced
                anyChangedPrices = anyChangedPrices || result.changedPrices
                totalFailed += result.failed
                lastCompletedResult = result
                guard shouldContinue?() ?? true else {
                    status = cancelledFinishSummary(from: result).map(Status.finished) ?? .idle
                    return makeResult(didRun: didRun, targetBuildFailed: targetBuildFailed)
                }
                if let fingerprint = await worker.priceValuesFingerprint() {
                    registeredRevisionStore?.expectPriceValuesFingerprint(fingerprint)
                }
                if !result.priceDeltas.isEmpty {
                    consume(.prices(result.priceDeltas))
                }
                await registeredPriceSnapshotStore?.rebuild(container: container)
                apply(result)
            }

            guard !Task.isCancelled else {
                if shouldContinue?() ?? true {
                    if let fingerprint = await worker.priceValuesFingerprint() {
                        registeredRevisionStore?.expectPriceValuesFingerprint(fingerprint)
                    }
                    await registeredPriceSnapshotStore?.rebuild(container: container)
                }
                if let result = lastCompletedResult,
                   result.repairedFinishes == 0,
                   result.backfilledFinishes == 0 {
                    if !isSuspendedForWrite { status = .idle }
                }
                return makeResult(didRun: didRun, targetBuildFailed: targetBuildFailed)
            }
            guard shouldContinue?() ?? true else {
                if let result = lastCompletedResult,
                   let summary = cancelledFinishSummary(from: result) {
                    status = .finished(summary)
                } else {
                    if !isSuspendedForWrite { status = .idle }
                }
                return makeResult(didRun: didRun, targetBuildFailed: targetBuildFailed)
            }
            // A non-cancelling suspension lets the current request reach its
            // checkpoint, then leaves queued requests for resume under the
            // migration gate. It does not replay completed work.
            if isSuspendedForWrite { break }
            guard let pending = takePendingRefresh() else { break }
            request = pending.request
            if activeRefreshOwner != .foreground {
                activeRefreshOwner = pending.owner
            }
            activeQueueRequest = request
        }
        return makeResult(didRun: didRun, targetBuildFailed: targetBuildFailed)
    }

    private func enqueuePending(_ request: PriceRefreshRequest, owner: Owner) {
        if let index = pendingRefreshRequests.indices.last {
            let existing = pendingRefreshRequests[index].request
            pendingRefreshRequests[index].request = PriceRefreshRequest(
                usesPriceFallback: request.usesPriceFallback,
                includeImported: existing.includeImported || request.includeImported,
                forceUnsupportedRetry: existing.forceUnsupportedRetry || request.forceUnsupportedRetry,
                sortOldestFirst: existing.sortOldestFirst || request.sortOldestFirst,
                maximumTargetCount: mergedLimit(
                    existing.maximumTargetCount,
                    request.maximumTargetCount
                ),
                markRecentlyCheckedIfEmpty: existing.markRecentlyCheckedIfEmpty
                    || request.markRecentlyCheckedIfEmpty,
                gradedOnly: existing.gradedOnly && request.gradedOnly,
                intent: existing.intent == .manual || request.intent == .manual ? .manual : .automatic
            )
            if owner == .foreground {
                pendingRefreshRequests[index].owner = .foreground
            }
        } else {
            pendingRefreshRequests.append(PendingRefreshRequest(request: request, owner: owner))
        }
    }

    private func mergedLimit(_ left: Int?, _ right: Int?) -> Int? {
        switch (left, right) {
        case (nil, nil): return nil
        case (nil, _), (_, nil): return nil
        case let (left?, right?): return max(left, right)
        }
    }

    private func takePendingRefresh() -> PendingRefreshRequest? {
        guard !pendingRefreshRequests.isEmpty else { return nil }
        return pendingRefreshRequests.removeFirst()
    }

    /// Whether the catalog's answer leaves work for the fallback.
    ///
    /// Two cases, and the second is the one that is easy to miss: a Cardmarket
    /// euro price *is* a price, but not one the collection can total, so it is
    /// treated as unfinished rather than done.
    nonisolated static func needsFallback(
        _ lookup: PriceLookup,
        identifiedCatalogCard: Bool = false
    ) -> Bool {
        PriceFallbackQuoteResolver.needsFallback(
            lookup,
            identifiedCatalogCard: identifiedCatalogCard
        )
    }

    /// One card the catalog could not finish, captured with whatever identity
    /// was available at the moment it fell through.
    struct FallbackCandidate {
        let target: PriceTarget
        /// Present when the catalog identified the card but could not price it.
        /// Absent when the catalog could not identify it at all.
        let card: IdentifiedCard?

        /// A stored vendor card handle or provider-published TCGplayer id lets a
        /// card batch immediately, without paying for a name search. Pokémon
        /// fall-throughs normally have neither — they fell through precisely
        /// because TCGdex published no TCGplayer block — so those still need
        /// identity resolved once.
        ///
        /// This used to send the Scryfall id for every Magic card, on the
        /// assumption that Scryfall's id is one of the vendor's supported
        /// lookup keys. It is a documented *parameter*, but the vendor does not
        /// hold the mapping: a batch keyed on it comes back empty. Because an
        /// absent variant is deliberately left alone rather than cleared, that
        /// failed silently — the card was never priced and never had its
        /// identity resolved either, because it had gone down the batch path
        /// instead of the search path.
        ///
        /// For Magic, Scryfall's marketplace id belongs to the exact printing,
        /// including treated foil printings. Art cards and tokens — precisely
        /// the fall-through population — can still come back `null`; those have
        /// no keyed route and must resolve by search once, after which the stored
        /// variant handle makes every later refresh a batch.
        var externalLookups: [JustTCGBatchLookup] {
            if let card {
                let exact = PriceFallbackQuoteResolver.directLookups(card: card,
                    variant: target.variantID.map(PhysicalVariant.resolving), pokemonPrintRun: target.pokemonPrintRun)
                if !exact.isEmpty { return exact }
            }
            if let catalogID = card?.providerID ?? target.catalogPrintingID,
               let variant = target.variantID.map(PhysicalVariant.resolving) {
                let stamped = PriceFallbackQuoteResolver.verifiedLookups(catalogID: catalogID, variant: variant)
                if !stamped.isEmpty { return stamped }
            }
            guard permitsStoredHandles else { return [] }
            if let tcgplayerProductID = target.tcgplayerProductID,
               !tcgplayerProductID.isEmpty {
                return [.tcgplayerID(tcgplayerProductID)]
            }
            if let justTCGCardID = target.justTCGCardID,
               !justTCGCardID.isEmpty {
                return [.cardID(justTCGCardID)]
            }
            guard let card else { return [] }
            return PriceFallbackQuoteResolver.directLookups(
                card: card, variant: target.variantID.map(PhysicalVariant.resolving),
                pokemonPrintRun: target.pokemonPrintRun
            )
        }

        var exactPhysicalProductID: String? {
            let verified = (card.map { PriceFallbackQuoteResolver.directLookups(card: $0,
                variant: target.variantID.map(PhysicalVariant.resolving), pokemonPrintRun: target.pokemonPrintRun) })
                ?? PriceFallbackQuoteResolver.verifiedLookups(catalogID: target.catalogPrintingID ?? target.printingID,
                    variant: target.variantID.map(PhysicalVariant.resolving))
            let ids = Set(verified.compactMap { lookup -> String? in
                guard case let .tcgplayerID(id) = lookup else { return nil }
                return id
            })
            return ids.count == 1 ? ids.first : nil
        }

        /// D9: the Magic reconciliation ledger holds a product for this
        /// printing. Held products are never looked up, and a handle saved or
        /// cached for the printing may have been resolved through one.
        /// A merged row checks both the printing it merged into and its own
        /// saved printing, under which its handles were cached.
        var hasVendorHold: Bool {
            target.game == .magic && (MagicVendorHolds.hasHold(printingID: card?.providerID)
                || MagicVendorHolds.hasHold(printingID: target.catalogPrintingID ?? target.printingID))
        }

        var permitsStoredHandles: Bool {
            if hasVendorHold { return false }
            if let fresh = exactPhysicalProductID { return target.tcgplayerProductID == fresh }
            if target.game == .pokemon,
               let id = target.variantID,
               ProductFinish.printing(for: PhysicalVariant.resolving(id)) == nil { return false }
            if let id = target.variantID,
               PokemonVariantRules.requiresPhysicalReview(cardID: target.catalogPrintingID ?? target.printingID,
                   variant: PhysicalVariant.resolving(id)) { return false }
            // A fetched Pokémon catalog with no exact binding cannot validate a
            // persisted card-level handle for a different finish.
            return card == nil || target.game != .pokemon
        }

        func subject(vendorCardID: String?) -> ProductPriceSubject? {
            let identity = target.fallbackIdentity ?? target.importedIdentity
            let name = card?.name ?? identity?.name
            let setName = card?.setName ?? identity?.setName
            let number = card?.cardNumber ?? identity?.cardNumber
            guard let name, let setName, let number, !name.isEmpty, !number.isEmpty else {
                return nil
            }
            let catalogID = card?.providerID ?? target.catalogPrintingID
            return ProductPriceSubject(
                game: target.game,
                catalogID: catalogID,
                name: name,
                setName: setName,
                cardNumber: number,
                japaneseSetID: catalogID.flatMap(PriceFallbackQuoteResolver.japaneseSetID(forCatalogCardID:)),
                pokemonPrintRun: target.pokemonPrintRun,
                vendorCardID: vendorCardID,
                magicTreatmentIDsRaw: target.magicTreatmentIDsRaw
            )
        }
    }

    /// Collapses candidates that name the same priced thing, preserving the
    /// order the refresh queued them in so the user still sees what they are
    /// looking at priced first.
    nonisolated fileprivate static func collapsingDuplicates(
        _ candidates: [FallbackCandidate]
    ) -> [FallbackCandidate] {
        var byKey: [String: FallbackCandidate] = [:]
        var order: [String] = []
        for candidate in candidates {
            let key = ProductIdentity.key(
                game: candidate.target.game,
                printingID: candidate.target.printingID,
                variantID: candidate.target.variantID,
                treatmentIDs: candidate.target.magicTreatmentIDsRaw
            )
            guard let existing = byKey[key] else {
                byKey[key] = candidate
                order.append(key)
                continue
            }
            if existing.card == nil, candidate.card != nil {
                byKey[key] = candidate
            }
        }
        return order.compactMap { byKey[$0] }
    }

    /// Ask the vendor about everything the catalog left unfinished.
    ///
    /// Returns how many cards it durably priced. Anything it cannot answer is
    /// left exactly as the catalog left it — including a Cardmarket euro price,
    /// which stays as the last resort rather than being cleared.
    nonisolated fileprivate static func rowIdentities(
        in context: ModelContext, matching predicate: Predicate<CollectedCard>? = nil
    ) -> [RefreshRowIdentity] {
        let rows = (try? context.fetch(FetchDescriptor<CollectedCard>(predicate: predicate))) ?? []
        return rows.map {
            RefreshRowIdentity(
                collectionKey: $0.collectionKey,
                priceKey: $0.priceKey,
                providerID: $0.providerID,
                variantID: $0.variantID,
                marketVariantID: $0.justTCGVariantID,
                itemKind: $0.itemKind,
                pokemonPrintRun: $0.pokemonPrintRun,
                imageURLIsMissing: $0.imageURL == nil
            )
        }
    }

    nonisolated fileprivate static func rowIdentitiesByPriceKey(
        in context: ModelContext, matching predicate: Predicate<CollectedCard>? = nil
    ) -> [String: [RefreshRowIdentity]] {
        rowIdentities(in: context, matching: predicate).reduce(into: [:]) { result, row in
            result[row.priceKey, default: []].append(row)
        }
    }

    nonisolated fileprivate static func rowIdentitiesByProviderID(
        in context: ModelContext
    ) -> [String: [RefreshRowIdentity]] {
        rowIdentities(in: context).filter { $0.providerID.hasPrefix("csv:") }
            .reduce(into: [:]) { result, row in
                result[row.providerID, default: []].append(row)
            }
    }

    /// Re-fetches only the live rows named by value keys. Callers use this
    /// immediately before a read-only reconciliation decision; they never
    /// retain the returned SwiftData models across an await.
    nonisolated fileprivate static func liveRows(
        collectionKeys: [String],
        in context: ModelContext
    ) throws -> [CollectedCard] {
        guard !collectionKeys.isEmpty else { return [] }
        let keys = Array(Set(collectionKeys))
        return try context.fetch(
            FetchDescriptor<CollectedCard>(
                predicate: #Predicate { keys.contains($0.collectionKey) }
            )
        )
    }

    /// Applies product artwork independently of whether the returned variant
    /// has a market price. A completed response without a usable marketplace
    /// image is stamped at the current resolver version so an already-priced
    /// row does not spend one request per refresh learning the same fact.
    nonisolated static func recordSealedArtwork(
        from marketCard: JustTCGCard,
        for owners: [MarketPriceTarget],
        rowsByPriceKey: [String: [CollectedCard]],
        checkedAt: Date = .now
    ) {
        let artwork = JustTCGV1Client.productImageURL(tcgplayerID: marketCard.tcgplayerId)
        for owner in owners where owner.itemKind == .sealedProduct {
            for row in rowsByPriceKey[owner.priceKey] ?? []
            where row.itemKind == .sealedProduct && row.imageURL == nil {
                // Record the catalog-owned retry watermark before applying the
                // image; the helper intentionally requires artwork to be
                // missing so a completed row cannot be stamped accidentally.
                CollectionCatalogNormalizer.recordSealedArtworkCheck(
                    on: row,
                    at: checkedAt
                )
                if let artwork {
                    row.imageURL = artwork.absoluteString
                }
            }
        }
    }

    /// A full response that carried no listing for the exact variant asked
    /// about. The vendor was asked and published nothing, which is the terminal
    /// artwork fact — stamped so the row stops re-entering every refresh.
    ///
    /// Only ever called for a non-delta response, where absence is a real
    /// answer rather than "unchanged since the cutoff". No price is touched: a
    /// missing listing is not evidence that a stored amount is wrong.
    nonisolated static func recordSealedArtworkMiss(
        for owners: [MarketPriceTarget],
        rowsByPriceKey: [String: [CollectedCard]],
        checkedAt: Date = .now
    ) {
        for owner in owners where owner.itemKind == .sealedProduct {
            for row in rowsByPriceKey[owner.priceKey] ?? []
            where row.itemKind == .sealedProduct && row.imageURL == nil {
                CollectionCatalogNormalizer.recordSealedArtworkCheck(
                    on: row,
                    at: checkedAt
                )
            }
        }
    }

    /// One matched vendor response, applied in dependency order. Identity and
    /// artwork deliberately happen before the optional price so a null market
    /// amount cannot discard valid product metadata.
    nonisolated static func accumulateMarketRefreshReport(
        _ report: MarketRefreshReport,
        priced: inout Int,
        changedPrices: inout Bool
    ) {
        priced += report.pricesWritten
        changedPrices = changedPrices || report.pricesWritten > 0
    }

    @discardableResult
    nonisolated static func applyVendorBatchHit(
        card: JustTCGCard,
        variant: JustTCGVariant,
        owners: [MarketPriceTarget],
        store: PriceStore,
        identities: ProductIdentityStore,
        artworkRowsByPriceKey: [String: [CollectedCard]],
        identityRowsByPriceKey: [String: [CollectedCard]],
        identityIndex: ProductIdentityIndex? = nil,
        fetchedAt: Date = .now
    ) -> Bool {
        applyVendorBatchHitResult(
            card: card,
            variant: variant,
            owners: owners,
            store: store,
            identities: identities,
            artworkRowsByPriceKey: artworkRowsByPriceKey,
            identityRowsByPriceKey: identityRowsByPriceKey,
            identityIndex: identityIndex,
            fetchedAt: fetchedAt
        ).accepted
    }

    @discardableResult
    nonisolated static func applyVendorBatchHitResult(
        card: JustTCGCard,
        variant: JustTCGVariant,
        owners: [MarketPriceTarget],
        store: PriceStore,
        identities: ProductIdentityStore,
        artworkRowsByPriceKey: [String: [CollectedCard]],
        identityRowsByPriceKey: [String: [CollectedCard]],
        identityIndex: ProductIdentityIndex? = nil,
        fetchedAt: Date = .now
    ) -> MarketRefreshApplyResult {
        // This callback is a second line of defence after the coordinator's
        // treatment-aware owner grouping. A response without a direct product
        // handle must never be written to a treatment-qualified Magic key, even
        // if a future caller accidentally supplies a mixed owner array.
        guard owners.allSatisfy({ !$0.isTreatmentQualified || $0.hasDirectVendorHandle }) else {
            return .rejected
        }
        recordSealedArtwork(
            from: card,
            for: owners,
            rowsByPriceKey: artworkRowsByPriceKey,
            checkedAt: fetchedAt
        )
        for owner in owners {
            let identityStored = identities.recordBatchResolution(
                forKey: owner.priceKey,
                cardID: card.uuid ?? card.id,
                variantID: variant.variantId,
                treatmentIDs: owner.magicTreatmentIDsRaw,
                at: fetchedAt,
                using: identityIndex
            )
            guard identityStored else { return .rejected }
            // Marketplace identity is catalog metadata: once the vendor has
            // told us which TCGplayer product this printing is, that stays
            // local, so opening the marketplace never needs a live request.
            for row in identityRowsByPriceKey[owner.priceKey] ?? [] {
                applyVendorBinding(to: row, productID: card.tcgplayerId, sku: variant.tcgplayerSkuId,
                    exactProductID: owner.exactPhysicalProductID, cardID: card.uuid ?? card.id, variantID: variant.variantId)
            }
        }

        guard let amount = variant.marketPriceUSD else {
            return .accepted(metadataApplied: true, priceWritten: false)
        }
        let normalized = NormalizedPrice(
            unitMarketPriceUSD: amount,
            currencyCode: "USD",
            source: .justTCG,
            sourceVariantID: variant.variantId ?? "batch",
            sourceUpdatedAt: variant.updatedAt,
            fetchedAt: fetchedAt
        )
        var allStored = true
        for owner in owners {
            let stored = store.store(
                .price(normalized),
                game: owner.game,
                printingID: owner.printingID,
                variantID: owner.variantID,
                marketVariantID: variant.variantId,
                treatmentIDs: owner.magicTreatmentIDsRaw
            )
            allStored = allStored && stored
            store.updateRecordMetadata(forKey: owner.priceKey) { record in
                guard record.fetchedAt == fetchedAt else { return }
                if stored { record.justTCGFetchedAt = fetchedAt }
                record.marketVariantID = variant.variantId
                record.canonicalMarketID = card.uuid ?? card.id
                record.providerGameUpdatedAt = variant.updatedAt
                record.itemKindRaw = owner.itemKind.rawValue
                record.periodLow = variant.minPrice7d
                record.periodHigh = variant.maxPrice7d
                record.coefficientOfVariation = variant.covPrice7d
                record.periodChangeCount = variant.priceChangesCount7d
            }
        }
        return allStored
            ? .accepted(metadataApplied: true, priceWritten: true)
            : .rejected
    }

    nonisolated static func applyVendorBinding(
        to row: CollectedCard, productID: String?, sku: String?, exactProductID: String?,
        cardID: String?, variantID: String?
    ) {
        if let productID, productID == exactProductID, row.itemKind == .rawCard {
            row.tcgplayerProductID = productID
            row.tcgplayerURL = "https://www.tcgplayer.com/product/\(productID)"
            row.tcgplayerSKUID = sku
            row.justTCGCardID = cardID
            row.justTCGVariantID = variantID
            row.justTCGAPIVersion = "v1"
        } else {
            if row.tcgplayerProductID == nil { row.tcgplayerProductID = productID }
            if row.tcgplayerSKUID == nil { row.tcgplayerSKUID = sku }
        }
    }

    /// Compatibility overload for callers that already have one row index.
    /// Identity persistence is now intentionally broader than artwork
    /// backfill, but existing support/test callers should keep compiling while
    /// they migrate to the two-index form.
    @discardableResult
    nonisolated static func applyVendorBatchHit(
        card: JustTCGCard,
        variant: JustTCGVariant,
        owners: [MarketPriceTarget],
        store: PriceStore,
        identities: ProductIdentityStore,
        rowsByPriceKey: [String: [CollectedCard]],
        fetchedAt: Date = .now
    ) -> Bool {
        return applyVendorBatchHit(
            card: card,
            variant: variant,
            owners: owners,
            store: store,
            identities: identities,
            artworkRowsByPriceKey: rowsByPriceKey,
            identityRowsByPriceKey: rowsByPriceKey,
            fetchedAt: fetchedAt
        )
    }

    /// Checkpoint cadence is a durability budget, not a printing count.
    nonisolated fileprivate static let checkpointBudget: TimeInterval = 10
    /// Bound staged writes if a busy provider keeps the wall-clock budget open.
    nonisolated fileprivate static let stagedWriteCeiling = 500
    /// The relay publishes the newest count and price deltas once per second,
    /// with a final flush when the pass ends. Percentage boundaries never gate it.
    nonisolated fileprivate static let progressPublishInterval: TimeInterval = 1.0

    func registerPortfolio(_ portfolio: PortfolioEngine) {
        registeredPortfolio = portfolio
    }

    func registerPriceSnapshotStore(_ store: PriceSnapshotStore) {
        registeredPriceSnapshotStore = store
    }

    func registerRevisionStore(_ store: StoreRevisionStore) {
        registeredRevisionStore = store
    }

    func registerCompletionSignal(_ signal: PriceRefreshCompletionSignal) {
        registeredCompletionSignal = signal
    }

    func setPokemonFetchOverrideForTesting(_ override: PriceRefreshPokemonFetchOverride?) {
        pokemonFetchOverrideForTesting = `override`
    }

    func dismissSummary() {
        switch status {
        case .finished, .recentlyChecked:
            status = .idle
        case .idle, .refreshing, .reconciling:
            break
        }
    }

    /// Clears the ten-second "here's what that refresh did" feedback, and only
    /// that.
    ///
    /// A refresh that failed or could not reach the provider is not transient
    /// feedback — it is an unresolved condition, and the Portfolio attention
    /// indicator reads it. Letting a timer clear it meant the app noticed a
    /// problem, mentioned it for ten seconds, and then looked healthy again
    /// while nothing had been fixed. Only a later successful refresh resolves
    /// it.
    func dismissTransientSuccessSummary() {
        guard Self.isTransientSuccessStatus(status) else { return }
        status = .idle
    }

    /// Whether a status is merely "here's what that refresh did", as opposed to
    /// an unresolved condition someone still has to act on.
    ///
    /// Pure so the rule can be tested without driving a whole refresh.
    nonisolated static func isTransientSuccessStatus(_ status: Status) -> Bool {
        switch status {
        case let .finished(summary):
            return !summary.wasCancelled
                && !summary.targetBuildFailed
                && !summary.providerUnreachable
                && summary.failed == 0
                && !summary.persistenceFailed
                && summary.gradedLookupMisses == 0
                && summary.gradedTransportFailures == 0
                && summary.gradedIncompleteChecks == 0
                && summary.gradedUnresolvedIdentities == 0
                && summary.reconciledDuplicateRecords == 0
        case .recentlyChecked:
            return true
        case .idle, .refreshing, .reconciling:
            return false
        }
    }

    func markRecentlyChecked() {
        guard !isRefreshing else { return }
        if case .finished = status, !Self.isTransientSuccessStatus(status) { return }
        status = .recentlyChecked
    }

    /// Restores persisted budget/backoff state when the app becomes active,
    /// before the user spends a request discovering that today's allowance is
    /// gone.
    func updateFallbackAvailability(
        pending: Int,
        credentialPresence: @escaping @Sendable () -> Bool = { PriceVendorCredentials.hasKey }
    ) async {
        fallbackAvailabilityRevision &+= 1
        let revision = fallbackAvailabilityRevision
        guard !Task.isCancelled, !isRefreshing else { return }
        guard pending > 0 else {
            fallbackStatus = .idle
            return
        }
        guard usesPriceFallback else {
            fallbackStatus = .disabled(pending: pending)
            return
        }
        // On first access hasKey synchronously reads the Keychain. This check
        // runs shortly after portfolio startup, including in ProfileLocal.
        let hasCredentials = await Task.detached(priority: .utility) {
            PerformanceSignpost.measureLaunch("Launch.vendorCredentialPresence", credentialPresence)
        }.value
        guard !Task.isCancelled, revision == fallbackAvailabilityRevision,
              !isRefreshing, usesPriceFallback else { return }
        guard hasCredentials else {
            fallbackStatus = .unconfigured(pending: pending)
            return
        }

        let budget = await fallbackService.budgetSnapshot()
        guard !Task.isCancelled, revision == fallbackAvailabilityRevision,
              !isRefreshing, usesPriceFallback else { return }
        if let retryAt = budget.retryAt {
            fallbackStatus = .rateLimited(pending: pending, retryAt: retryAt)
        } else if budget.remainingToday == 0 {
            fallbackStatus = .budgetReached(pending: pending, resetAt: budget.resetAt)
        } else if case .finished = fallbackStatus {
            // Preserve the useful result of the most recent run.
        } else {
            fallbackStatus = .available(remainingToday: budget.remainingToday)
        }
    }

    private var pendingFallbackWork: Int? {
        switch fallbackStatus {
        case let .budgetReached(pending, _), let .rateLimited(pending, _):
            return pending
        case .idle, .disabled, .unconfigured, .available, .running, .finished:
            return nil
        }
    }

    /// Fill exact-ID Magic requests even when other games are interleaved in
    /// collection order. Each batch keeps the position of its first member;
    /// imported identities still resolve independently with full validation.
    nonisolated static func catalogRequestBatches(
        _ printings: [PriceTarget.Printing]
    ) -> [[PriceTarget.Printing]] {
        var batches: [[PriceTarget.Printing]] = []
        var magicBatchIndex: Int?
        for printing in printings {
            guard printing.game == .magic, printing.importedIdentity == nil else {
                batches.append([printing])
                continue
            }
            if let index = magicBatchIndex, batches[index].count < 75 {
                batches[index].append(printing)
            } else {
                magicBatchIndex = batches.count
                batches.append([printing])
            }
        }
        return batches
    }

    struct CatalogAvailability {
        private var consecutiveUnreachable: [CardGame: Int] = [:]
        /// Magic refresh sends up to 75 printings in one `/cards/collection`
        /// request, so a collection of 300 or fewer needs at most four requests
        /// and could never reach the per-request threshold. For Magic, a run in
        /// which no request reached Scryfall is reported as an outage.
        private var reachedBatchedGames: Set<CardGame> = []
        private var unreachableBatchedGames: Set<CardGame> = []
        private static let batchedGames: Set<CardGame> = [.magic]

        var hasUnavailableProvider: Bool {
            consecutiveUnreachable.values.contains { $0 >= PriceRefreshController.unreachableThreshold }
                || !unreachableBatchedGames.subtracting(reachedBatchedGames).isEmpty
        }

        func isUnavailable(_ game: CardGame) -> Bool {
            consecutiveUnreachable[game, default: 0] >= PriceRefreshController.unreachableThreshold
        }

        mutating func record(_ outcomes: [PriceFetchOutcome]) {
            for (game, results) in Dictionary(grouping: outcomes, by: { $0.printing.game }) {
                if results.contains(where: {
                    switch $0.result {
                    case .card, .failed: return true
                    case .unreachable, .cancelled: return false
                    }
                }) {
                    recordRequest(game: game, unreachable: false)
                } else if results.contains(where: {
                    if case .unreachable = $0.result { return true }
                    return false
                }) {
                    recordRequest(game: game, unreachable: true)
                }
            }
        }

        private mutating func recordRequest(game: CardGame, unreachable: Bool) {
            consecutiveUnreachable[game] = unreachable ? consecutiveUnreachable[game, default: 0] + 1 : 0
            if Self.batchedGames.contains(game) {
                if unreachable { unreachableBatchedGames.insert(game) } else { reachedBatchedGames.insert(game) }
            }
        }
    }

    nonisolated static func fetchBatch(
        _ printings: [PriceTarget.Printing],
        batchID: UUID,
        tcgdex: TCGdexService,
        scryfall: ScryfallService,
        importedResolver: ImportedCardResolver,
        pokemonFetchOverride: PriceRefreshPokemonFetchOverride? = nil,
        mergedPrintingIDs: (@Sendable ([String]) async -> [String: String])? = nil
    ) async -> [PriceFetchOutcome] {
        let batchState = PerformanceSignpost.beginInterval(
            "priceRefresh.fetchBatch",
            id: PerformanceSignpost.makeID(),
            "batch=\(batchID.uuidString),count=\(printings.count)"
        )
        var batchOutcome = "empty"
        defer {
            PerformanceSignpost.endInterval(
                "priceRefresh.fetchBatch",
                batchState,
                "batch=\(batchID.uuidString),outcome=\(batchOutcome)"
            )
        }
        guard !printings.isEmpty else { return [] }
        guard printings.count > 1,
              printings.allSatisfy({ $0.game == .magic && $0.importedIdentity == nil }) else {
            batchOutcome = "parallel"
            return await withTaskGroup(of: PriceFetchOutcome.self) { group in
                for printing in printings {
                    group.addTask {
                        await fetch(
                            printing,
                            batchID: batchID,
                            tcgdex: tcgdex,
                            scryfall: scryfall,
                            importedResolver: importedResolver,
                            pokemonFetchOverride: pokemonFetchOverride,
                            mergedPrintingIDs: mergedPrintingIDs
                        )
                    }
                }
                var outcomes: [PriceFetchOutcome] = []
                for await outcome in group { outcomes.append(outcome) }
                return outcomes
            }
        }

        do {
            batchOutcome = "magic-batch"
            let collection = try await scryfall.fetchCollection(
                identifiers: printings.map { ScryfallCardIdentifier(id: $0.printingID) }
            )
            let cardsByID = Dictionary(
                collection.cards.map { ($0.id.lowercased(), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let classifications = classifyMagicBatchResponse(
                requestedIDs: printings.map(\.printingID),
                returnedIDs: collection.cards.map(\.id),
                notFoundIDs: collection.notFoundIDs
            )
            if classifications.contains(.untrusted) {
                batchOutcome = "untrusted"
                return printings.map { PriceFetchOutcome(printing: $0, result: .unreachable) }
            }
            let outcomes = zip(printings, classifications).map { printing, classification in
                // Scryfall lists an ID it no longer has in `not_found`. That
                // is a provider data miss, never a network outage: it must be
                // `.failed` so it cannot trip the unreachable diversion
                // threshold, unless the catalog says where it merged to.
                guard classification == .matched,
                      let card = cardsByID[printing.printingID.lowercased()],
                      card.id.caseInsensitiveCompare(printing.printingID) == .orderedSame else {
                    return PriceFetchOutcome(printing: printing, result: .failed)
                }
                return PriceFetchOutcome(printing: printing, result: .card(.magic(card)))
            }
            let notFound = zip(printings, classifications).filter { $0.1 == .notFound }.map(\.0)
            guard !notFound.isEmpty, let mergedPrintingIDs else { return outcomes }
            return await followingMagicMerges(
                outcomes, notFound: notFound,
                merged: await mergedPrintingIDs(notFound.map(\.printingID)), scryfall: scryfall,
                fetched: cardsByID
            )
        } catch is CancellationError {
            batchOutcome = "cancelled"
            return printings.map { PriceFetchOutcome(printing: $0, result: .cancelled) }
        } catch let error as URLError where error.code == .cancelled {
            batchOutcome = "cancelled"
            return printings.map { PriceFetchOutcome(printing: $0, result: .cancelled) }
        } catch let error as URLError where PriceFetchOutcome.isUnreachable(error) {
            batchOutcome = "unreachable"
            return printings.map { PriceFetchOutcome(printing: $0, result: .unreachable) }
        } catch let error as ScryfallError {
            let result: PriceFetchOutcome.Result
            switch error {
            case .badResponse, .endpointNotFound, .providerUnavailable, .rateLimited:
                result = .unreachable
            default:
                result = .failed
            }
            batchOutcome = switch result {
            case .unreachable: "unreachable"
            default: "failed"
            }
            return printings.map { PriceFetchOutcome(printing: $0, result: result) }
        } catch {
            batchOutcome = "failed"
            return printings.map { PriceFetchOutcome(printing: $0, result: .failed) }
        }
    }

    /// Prices each not-found printing the catalog records as merged through
    /// the printing it merged into. A target already in `fetched` (the first
    /// batch's cards, by lowercased ID) is reused; the rest take one more
    /// `/cards/collection` request. The outcome keeps the saved printing, so
    /// the row keeps its stored ID and its price key. A merged-into card that
    /// cannot be matched is a plain failure; a failed request reads as it
    /// would for the first batch, an outage.
    nonisolated static func followingMagicMerges(
        _ outcomes: [PriceFetchOutcome],
        notFound: [PriceTarget.Printing],
        merged: [String: String],
        scryfall: ScryfallService,
        fetched: [String: ScryfallCard] = [:]
    ) async -> [PriceFetchOutcome] {
        let mergedByID = Dictionary(merged.map { ($0.key.lowercased(), $0.value.lowercased()) },
                                    uniquingKeysWith: { first, _ in first })
        let followed = notFound.compactMap { printing in
            mergedByID[printing.printingID.lowercased()].map { (printing, $0) }
        }
        guard !followed.isEmpty else { return outcomes }
        var targetIDs: [String] = []
        for (_, target) in followed where fetched[target] == nil && !targetIDs.contains(target) {
            targetIDs.append(target)
        }
        let requested = targetIDs.isEmpty ? [:] : await fetchMergeTargets(targetIDs, scryfall: scryfall)
        var results: [PriceTarget.Printing: PriceFetchOutcome.Result] = [:]
        for (printing, target) in followed {
            results[printing] = fetched[target].map { .card(.magic($0)) } ?? requested[target] ?? .failed
        }
        return outcomes.map { outcome in
            results[outcome.printing].map { PriceFetchOutcome(printing: outcome.printing, result: $0) } ?? outcome
        }
    }

    /// One `/cards/collection` request for merge targets, with each target's
    /// outcome: its card, a plain failure when unmatched, or for every target
    /// the outage reading of a failed or mismatched response.
    private nonisolated static func fetchMergeTargets(
        _ targetIDs: [String], scryfall: ScryfallService
    ) async -> [String: PriceFetchOutcome.Result] {
        do {
            let collection = try await scryfall.fetchCollection(identifiers: targetIDs.map { ScryfallCardIdentifier(id: $0) })
            let classifications = classifyMagicBatchResponse(
                requestedIDs: targetIDs, returnedIDs: collection.cards.map(\.id), notFoundIDs: collection.notFoundIDs)
            guard !classifications.contains(.untrusted) else {
                return Dictionary(uniqueKeysWithValues: targetIDs.map { ($0, .unreachable) })
            }
            let cardsByID = Dictionary(collection.cards.map { ($0.id.lowercased(), $0) },
                                       uniquingKeysWith: { first, _ in first })
            return Dictionary(uniqueKeysWithValues: zip(targetIDs, classifications).map { target, classification in
                guard classification == .matched, let card = cardsByID[target] else { return (target, .failed) }
                return (target, .card(.magic(card)))
            })
        } catch {
            let result = magicBatchFailure(error)
            return Dictionary(uniqueKeysWithValues: targetIDs.map { ($0, result) })
        }
    }

    /// How a failed `/cards/collection` request reads for each of its cards.
    nonisolated static func magicBatchFailure(_ error: Error) -> PriceFetchOutcome.Result {
        switch error {
        case is CancellationError: return .cancelled
        case let error as URLError where error.code == .cancelled: return .cancelled
        case let error as URLError where PriceFetchOutcome.isUnreachable(error): return .unreachable
        case let error as ScryfallError:
            switch error {
            case .badResponse, .endpointNotFound, .providerUnavailable, .rateLimited: return .unreachable
            default: return .failed
            }
        default: return .failed
        }
    }

    enum MagicBatchClassification: Equatable, Sendable {
        case matched
        case failed
        /// Scryfall listed the ID in `not_found`: it no longer has that card,
        /// which removed and merged printings handle, not an outage.
        case notFound
        /// The response cannot be matched to requests. Like an outage, it
        /// says nothing about any one card, so no card is stamped as failed.
        case untrusted
    }

    /// Matches a `/cards/collection` answer to its requests. Every requested
    /// ID must come back exactly once or be listed in `not_found`. A card
    /// nobody asked for, a card returned twice, a `not_found` entry nobody
    /// asked for, or an omitted card with no `not_found` list to account for
    /// it means the response does not match its requests, so no card in the
    /// batch is accepted.
    nonisolated static func classifyMagicBatchResponse(
        requestedIDs: [String],
        returnedIDs: [String],
        notFoundIDs: [String]? = nil
    ) -> [MagicBatchClassification] {
        let untrusted = requestedIDs.map { _ in MagicBatchClassification.untrusted }
        let returned = Set(returnedIDs.map { $0.lowercased() })
        let requested = Set(requestedIDs.map { $0.lowercased() })
        let notFound = Set((notFoundIDs ?? []).map { $0.lowercased() })
        guard returned.count == returnedIDs.count, returned.isSubset(of: requested),
              notFound.count == (notFoundIDs ?? []).count, notFound.isSubset(of: requested),
              notFound.isDisjoint(with: returned),
              notFoundIDs != nil || returned == requested,
              requested.isSubset(of: returned.union(notFound)) else { return untrusted }
        return requestedIDs.map { id in
            returned.contains(id.lowercased()) ? .matched : .notFound
        }
    }

    fileprivate nonisolated static func fetch(
        _ printing: PriceTarget.Printing,
        batchID: UUID,
        tcgdex: TCGdexService,
        scryfall: ScryfallService,
        importedResolver: ImportedCardResolver,
        pokemonFetchOverride: PriceRefreshPokemonFetchOverride? = nil,
        mergedPrintingIDs: (@Sendable ([String]) async -> [String: String])? = nil
    ) async -> PriceFetchOutcome {
        let fetchState = PerformanceSignpost.beginInterval(
            "priceRefresh.fetch",
            id: PerformanceSignpost.makeID(),
            "batch=\(batchID.uuidString),printing=\(printing.printingID)"
        )
        defer {
            PerformanceSignpost.endInterval(
                "priceRefresh.fetch",
                fetchState,
                "batch=\(batchID.uuidString),printing=\(printing.printingID)"
            )
        }
        do {
            if printing.game == .pokemon,
               printing.importedIdentity == nil,
               let pokemonFetchOverride {
                let card = try await pokemonFetchOverride(printing)
                guard card.game == .pokemon,
                      card.providerID.caseInsensitiveCompare(printing.printingID) == .orderedSame else {
                    return PriceFetchOutcome(printing: printing, result: .failed)
                }
                return PriceFetchOutcome(printing: printing, result: .card(card))
            }
            if let identity = printing.importedIdentity {
                let card = try await importedResolver.resolve(
                    game: printing.game,
                    identity: identity,
                    tcgdex: tcgdex,
                    scryfall: scryfall
                )
                return PriceFetchOutcome(printing: printing, result: .card(card))
            }

            switch printing.game {
            case .pokemon:
                let card = try await tcgdex.fetchCard(
                    id: printing.printingID,
                    // Japanese-exclusive printings are 404 on the English
                    // endpoint, and the Japanese one is where both their
                    // identity and their Cardmarket price live. Fetching the
                    // wrong edition turns a priceable card into an unreachable
                    // one.
                    locale: CatalogIdentityNormalization.locale(forCatalogCardID: printing.printingID),
                    ignoringCache: true,
                    recoversArtwork: false
                )
                // The direct provider id is the exact printing identity. Keep
                // this guard beside the fetch so a malformed or redirected
                // response cannot be used to value a different collection row.
                guard card.id.caseInsensitiveCompare(printing.printingID) == .orderedSame else {
                    return PriceFetchOutcome(printing: printing, result: .failed)
                }
                return PriceFetchOutcome(printing: printing, result: .card(.pokemon(card, setCode: printing.setCode)))
            case .magic:
                do {
                    let card = try await scryfall.fetchCard(id: printing.printingID, ignoringCache: true)
                    return PriceFetchOutcome(printing: printing, result: .card(.magic(card)))
                } catch ScryfallError.cardNotFound {
                    // As in a batch: a printing the catalog records as merged
                    // is priced through the printing it merged into.
                    guard printing.importedIdentity == nil, let mergedPrintingIDs,
                          let target = await mergedPrintingIDs([printing.printingID]).first?.value
                    else { throw ScryfallError.cardNotFound }
                    let card = try await scryfall.fetchCard(id: target, ignoringCache: true)
                    guard card.id.caseInsensitiveCompare(target) == .orderedSame else {
                        return PriceFetchOutcome(printing: printing, result: .failed)
                    }
                    return PriceFetchOutcome(printing: printing, result: .card(.magic(card)))
                }
            default:
                return PriceFetchOutcome(printing: printing, result: .failed)
            }
        } catch is CancellationError {
            return PriceFetchOutcome(printing: printing, result: .cancelled)
        } catch let error as URLError where error.code == .cancelled {
            return PriceFetchOutcome(printing: printing, result: .cancelled)
        } catch let error as URLError where PriceFetchOutcome.isUnreachable(error) {
            // The provider could not be reached at all. Distinct from a card the
            // provider does not have: one is about the network, the other about
            // the data, and treating them alike makes an outage look like four
            // hundred missing cards.
            return PriceFetchOutcome(printing: printing, result: .unreachable)
        } catch let error as TCGdexError {
            // TCGdex wraps HTTP failures in its own error type. Treat its
            // server response as an outage so the stale target reaches JustTCG.
            if case .badResponse = error, printing.game == .pokemon {
                return PriceFetchOutcome(printing: printing, result: .unreachable)
            }
            return PriceFetchOutcome(printing: printing, result: .failed)
        } catch let error as ScryfallError {
            if printing.game == .magic {
                switch error {
                case .badResponse, .endpointNotFound, .providerUnavailable, .rateLimited:
                    return PriceFetchOutcome(printing: printing, result: .unreachable)
                default:
                    break
                }
            }
            return PriceFetchOutcome(printing: printing, result: .failed)
        } catch {
            return PriceFetchOutcome(printing: printing, result: .failed)
        }
    }
}

/// Resolves a CSV identity only when the user explicitly refreshes prices.
/// Directory requests are shared across the whole refresh, while each card is
/// fetched once and supplies both the verified identity and its current price.
actor ImportedCardResolver {
    private var pokemonDirectoryTask: Task<[CatalogSetReference], Error>?
    private var magicDirectoryTask: Task<[CatalogSetReference], Error>?

    func resolve(
        game: CardGame,
        identity: ImportedPriceIdentity,
        tcgdex: TCGdexService,
        scryfall: ScryfallService
    ) async throws -> IdentifiedCard {
        let number = CatalogIdentityNormalization.localNumber(identity.cardNumber)
        guard !number.isEmpty else { throw TCGdexError.identityMismatch }

        switch game {
        case .pokemon:
            let sets = try await pokemonSets(using: tcgdex)
            let candidates = CatalogIdentityNormalization.matchingSets(
                named: identity.setName,
                cardName: identity.name,
                in: sets,
                game: game
            )
            for set in candidates {
                guard let card = try? await tcgdex.fetchCard(
                    setID: set.id,
                    localID: number,
                    ignoringCache: true,
                    recoversArtwork: false
                ),
                      CatalogIdentityNormalization.namesMatch(
                        imported: identity.name,
                        catalog: card.name
                      ) else {
                    continue
                }
                let printedCode = PokemonCatalogRegistry.bundledSeed.printedCode(forProviderSetID: set.id)
                    ?? set.id.uppercased()
                return .pokemon(card, setCode: printedCode)
            }
            throw TCGdexError.identityMismatch

        case .magic:
            let sets = try await magicSets(using: scryfall)
            let candidates = CatalogIdentityNormalization.matchingSets(
                named: identity.setName,
                cardName: identity.name,
                in: sets,
                game: game
            )
            for set in candidates {
                guard let card = try? await scryfall.fetchCard(
                    setCode: set.id,
                    collectorNumber: number,
                    language: "en",
                    ignoringCache: true,
                    requiresScannableCard: false
                ), CatalogIdentityNormalization.namesMatch(
                    imported: identity.name,
                    catalog: card.name
                ) else {
                    continue
                }
                return .magic(card)
            }
            throw ScryfallError.identityMismatch
        default: throw CardGameSupportError.unsupportedGame(game)
        }
    }

    private func pokemonSets(using service: TCGdexService) async throws -> [CatalogSetReference] {
        if let pokemonDirectoryTask { return try await pokemonDirectoryTask.value }
        let task = Task { try await service.fetchSetDirectory() }
        pokemonDirectoryTask = task
        do {
            return try await task.value
        } catch {
            pokemonDirectoryTask = nil
            throw error
        }
    }

    private func magicSets(using service: ScryfallService) async throws -> [CatalogSetReference] {
        if let magicDirectoryTask { return try await magicDirectoryTask.value }
        let task = Task { try await service.fetchSetDirectory() }
        magicDirectoryTask = task
        do {
            return try await task.value
        } catch {
            magicDirectoryTask = nil
            throw error
        }
    }

}
