import Foundation
import SwiftData

/// Builds the distinct printings whose prices can be refreshed.
///
/// The foreground path receives the already-observed SwiftData rows. The
/// headless path fetches the exact same inputs in display order, so a
/// background refresh never needs a SwiftUI view or a ledger instance.
enum PriceRefreshTargets {
    private static func make(
        cards: [CollectedCard],
        priceRecords: [PriceRecord],
        usesPriceFallback: Bool,
        includeImported: Bool
    ) -> [PriceTarget] {
        // CloudKit has no uniqueness constraint. Never let fetch order decide
        // which duplicate supplies the refresh metadata or its legacy-key
        // fallback; use the same deterministic reducer as every other price
        // read path.
        let recordsByKey = Dictionary(grouping: priceRecords, by: \.key)
            .compactMapValues(PriceStore.authoritativeRecord(in:))
        let keySelection = PriceRecordKeySelection(records: Array(recordsByKey.values))
        let projection = LogicalCollection.project(cards: cards) { card in
            keySelection.priceStorageKey(for: card)
        }
        let cardsByPriceKey = Dictionary(
            grouping: cards.filter { !$0.isUnverified && $0.quantity > 0 },
            by: \.priceKey
        )
        var seen = Set<String>()
        var result: [PriceTarget] = []

        for position in projection.positions {
            let card = position.representative
            // An unverified report has no catalog instrument to refresh.
            if card.isUnverified { continue }
            if card.providerID.hasPrefix("csv:"), !includeImported { continue }
            guard seen.insert(card.priceKey).inserted else { continue }
            let record = recordsByKey[position.priceStorageKey]
            var target = PriceTarget(
                game: card.cardGame,
                printingID: card.priceStorageID,
                catalogPrintingID: card.catalogProviderID ?? card.providerID,
                setCode: card.setCode,
                variantID: card.variantID,
                pokemonPrintRun: card.pokemonPrintRun,
                importedIdentity: card.providerID.hasPrefix("csv:") && card.catalogProviderID == nil
                    ? ImportedPriceIdentity(name: card.name, setName: card.setName, cardNumber: card.cardNumber)
                    : nil,
                catalogMetadataCheckedAt: card.catalogMetadataCheckedAt,
                lastFailureAt: record?.lastFailureAt,
                lastFailureReasonRaw: record?.lastFailureReasonRaw,
                hasPrice: card.cardGame == .pokemon
                    ? PriceRefreshController.hasFinishedPokemonPrice(
                        amount: record?.effectiveUnitMarketPriceUSD,
                        currencyCode: record?.currencyCode
                    )
                    : PriceRefreshController.hasFinishedPrice(
                        amount: record?.effectiveUnitMarketPriceUSD,
                        currencyCode: record?.currencyCode,
                        usesFallback: usesPriceFallback
                    ),
                lastCheckedAt: record?.lastCheckedAt,
                justTCGFetchedAt: record?.source == .justTCG
                    ? record?.justTCGFetchedAt
                    : nil,
                itemKind: card.itemKind,
                marketVariantID: card.justTCGVariantID ?? record?.marketVariantID,
                needsArtwork: ArtworkDiagnostics.shouldRetrySealedArtwork(for: card),
                gradedIdentity: card.itemKind == .gradedCard
                    ? GradedCardIdentity(
                        name: card.name,
                        setName: card.setName,
                        collectorNumber: card.cardNumber,
                        catalogID: card.catalogProviderID
                            ?? (card.providerID.hasPrefix("csv:") ? nil : card.providerID),
                        pokemonPrintRun: card.pokemonPrintRun,
                        finish: card.variant
                    )
                    : nil,
                gradingCompany: card.gradingCompany,
                grade: card.gradeRaw,
                gradeLabel: card.gradeLabel,
                gradingQualifier: card.gradingQualifier,
                magicTreatmentIDsRaw: card.priceTreatmentIDs
            )
            target.fallbackIdentity = ImportedPriceIdentity(
                name: card.name,
                setName: card.setName,
                cardNumber: card.cardNumber
            )
            target.justTCGCardID = card.justTCGCardID
            target.lastPriceSource = record?.source
            target.tcgplayerProductID = card.tcgplayerProductID
            if card.cardGame == .pokemon, card.itemKind == .rawCard, target.importedIdentity == nil {
                let rowsForTarget = cardsByPriceKey[card.priceKey] ?? [card]
                target.needsPokemonCatalogPass = !rowsForTarget.allSatisfy { row in
                    row.variantID != nil
                        && row.pendingCatalogFinishID == nil
                        && (row.variantResolution?.isAutomatic != true
                            || row.pokemonPrintRun == .firstEdition
                            || row.pokemonPrintRun == .shadowless)
                        && !(row.imageURL ?? "").isEmpty
                        && !(row.tcgplayerURL ?? "").isEmpty
                        && row.tcgplayerProductID != nil
                }
            }
            result.append(target)
        }
        return result
    }

    static func make(
        context: ModelContext,
        usesPriceFallback: Bool,
        includeImported: Bool
    ) throws -> [PriceTarget] {
        let cards = try context.fetch(
            FetchDescriptor<CollectedCard>(
                sortBy: [SortDescriptor(\CollectedCard.dateAdded, order: .reverse)]
            )
        )
        let priceRecords = try context.fetch(FetchDescriptor<PriceRecord>())
        return make(
            cards: cards,
            priceRecords: priceRecords,
            usesPriceFallback: usesPriceFallback,
            includeImported: includeImported
        )
    }
}

/// Keeps the settings-only fallback count off the main actor. The count is an
/// affordance, not portfolio truth, so a failed read preserves the existing
/// conservative empty-count behavior used by the foreground path.
@ModelActor
actor PriceRefreshTargetModelActor: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    func hasStaleTargets(usesPriceFallback: Bool, pricing: PriceQuoteService? = nil, now: Date = .now) -> Bool? {
        guard let targets = try? PriceRefreshTargets.make(
            context: modelContext, usesPriceFallback: usesPriceFallback, includeImported: true
        ) else { return nil }
        // Both checks describe what the next automatic pass would refresh,
        // so they use the same per-game cadence it does.
        return !PriceRefreshController.staleTargets(from: targets, now: now,
                                                  usesPriceFallback: usesPriceFallback, pricing: pricing,
                                                  usesGameRefreshIntervals: true).isEmpty
    }

    func pendingCount(
        usesPriceFallback: Bool,
        includeImported: Bool,
        pricing: PriceQuoteService? = nil
    ) -> Int {
        let targets = (try? PriceRefreshTargets.make(
            context: modelContext,
            usesPriceFallback: usesPriceFallback,
            includeImported: includeImported
        )) ?? []
        return PriceRefreshController.staleTargets(
            from: targets,
            usesPriceFallback: usesPriceFallback,
            pricing: pricing,
            usesGameRefreshIntervals: true
        ).filter { $0.itemKind != .gradedCard }.count
    }
}
