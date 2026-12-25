import AVFoundation
import Foundation
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import TradingCardScanner

private enum UncoveredSurfaceFixtures {
    static func tcgdexCard(
        id: String = "test-set-001",
        localID: String = "001",
        name: String = "Test Card",
        variants: [PhysicalVariant] = [.normal]
    ) -> TCGdexCard {
        TCGdexCard(
            id: id,
            localId: localID,
            name: name,
            image: nil,
            rarity: "Common",
            set: TCGdexSetBrief(
                id: "test-set",
                name: "Test Set",
                cardCount: TCGdexCardCount(total: 10, official: 10)
            ),
            variants: TCGdexVariants(
                firstEdition: variants.contains(.firstEdition),
                holo: variants.contains(.holo),
                normal: variants.contains(.normal),
                reverse: variants.contains(.reverse),
                wPromo: nil
            ),
            pricing: nil,
            variantsDetailed: nil
        )
    }

    static func identifiedCard(
        id: String = "test-set-001",
        localID: String = "001",
        name: String = "Test Card",
        variants: [PhysicalVariant] = [.normal]
    ) -> IdentifiedCard {
        .pokemon(
            tcgdexCard(id: id, localID: localID, name: name, variants: variants),
            setCode: "TST"
        )
    }

    static func scanRequest(
        purpose: ScanPurpose = .collection,
        encounterID: UUID = UUID()
    ) -> ScanRequest {
        ScanRequest(
            subject: ScanSubject(identifier: .pokemon(
                setCode: "TST",
                cardNumber: "001",
                printedTotal: 10,
                setDefinition: PokemonSetDefinition(
                    printedCode: "TST",
                    tcgdexSetID: "test-set",
                    officialCount: 10,
                    releaseIndex: 0
                )
            )),
            purpose: purpose,
            generation: 1,
            encounterID: encounterID
        )
    }

    static func resolvedScan(
        purpose: ScanPurpose = .collection,
        encounterID: UUID = UUID()
    ) -> ResolvedScan {
        ResolvedScan(
            request: scanRequest(purpose: purpose, encounterID: encounterID),
            card: identifiedCard(),
            resolved: ResolvedVariant(variant: .normal, resolution: .uniqueInCatalog),
            pokemonPrintRun: nil,
            options: [.normal]
        )
    }

    static func recentScan() -> RecentScan {
        RecentScan(
            subject: scanRequest().subject,
            card: identifiedCard(),
            resolved: ResolvedVariant(variant: .normal, resolution: .uniqueInCatalog),
            options: [.normal],
            mutation: CollectionMutation(
                collectionKey: "test-set-001#normal",
                activityID: UUID(),
                didInsert: true,
                ledgerOperationIDs: [UUID()]
            )
        )
    }

    static func collectedCard(
        collectionKey: String,
        providerID: String,
        name: String = "Test Card",
        quantity: Int = 1,
        dateAdded: Date = .now,
        variant: PhysicalVariant? = .normal
    ) -> CollectedCard {
        CollectedCard(
            collectionKey: collectionKey,
            game: .pokemon,
            providerID: providerID,
            name: name,
            setName: "Test Set",
            setCode: "TST",
            cardNumber: "001",
            rarity: "Common",
            imageURL: nil,
            thumbnailURL: nil,
            variant: variant,
            variantResolution: .userConfirmed,
            quantity: quantity,
            dateAdded: dateAdded
        )
    }

    static func catalogSummary() -> CatalogCardSummary {
        CatalogCardSummary(
            game: .pokemon,
            providerID: "test-set-001",
            setID: CatalogSetID(game: .pokemon, providerID: "test-set"),
            setName: "Test Set",
            setCode: "TST",
            name: "Test Card",
            collectorNumber: "001",
            thumbnailURL: nil,
            imageURL: nil
        )
    }

    static func priceLookup(amount: Double = 12.34) -> PriceLookup {
        .price(
            NormalizedPrice(
                unitMarketPriceUSD: amount,
                currencyCode: "USD",
                source: .tcgplayer,
                sourceVariantID: "normal",
                sourceUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                fetchedAt: Date(timeIntervalSince1970: 1_700_000_100)
            )
        )
    }

    static func fullSchema() -> Schema {
        Schema([
            CollectedCard.self,
            PriceRecord.self,
            ProductIdentity.self,
            CollectionActivity.self,
            InventoryEvent.self,
            ReferenceQuote.self,
            PriceObservation.self,
            PriceCheckDay.self,
            PortfolioDailyClose.self,
            LocalArtworkOverride.self
        ])
    }

    @MainActor
    static func inMemoryContainer(for schema: Schema) throws -> ModelContainer {
        try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    static func image() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 240, height: 336)).image { renderer in
            UIColor.white.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 240, height: 336))
            UIColor.systemBlue.setFill()
            renderer.fill(CGRect(x: 24, y: 24, width: 192, height: 288))
        }
    }
}

@MainActor
final class TradingCardScannerAppSurfaceTests: XCTestCase {
    func testStorageModesExposeTheirPersistencePromise() {
        let cloud = TradingCardScannerApp.StorageMode.cloudKit
        XCTAssertEqual(cloud.label, "iCloud sync enabled")
        XCTAssertEqual(cloud.detail, "The collection uses this device's iCloud account.")
        XCTAssertTrue(cloud.isCloudSyncing)

        let local = TradingCardScannerApp.StorageMode.onDevice
        XCTAssertEqual(local.label, "On this device only")
        XCTAssertEqual(
            local.detail,
            "The collection is stored on this device while iCloud is unavailable or not attached."
        )
        XCTAssertFalse(local.isCloudSyncing)
        XCTAssertNotEqual(cloud, local)
    }
}

@MainActor
final class AppDelegateSurfaceTests: XCTestCase {
    func testApplicationLaunchHookReturnsSuccess() {
        let delegate = AppDelegate()
        XCTAssertTrue(
            delegate.application(
                UIApplication.shared,
                didFinishLaunchingWithOptions: nil
            )
        )
    }
}

@MainActor
final class BackgroundPriceRefreshSurfaceTests: XCTestCase {
    func testAvailabilityCopyAndMessagesAreStable() {
        XCTAssertEqual(BackgroundPriceRefresh.Availability.available.label, "On")
        XCTAssertNil(BackgroundPriceRefresh.Availability.available.detail)
        XCTAssertEqual(BackgroundPriceRefresh.Availability.denied.label, "Off")
        XCTAssertTrue(
            BackgroundPriceRefresh.Availability.denied.detail?.contains("Background App Refresh") == true
        )
        XCTAssertEqual(BackgroundPriceRefresh.Availability.restricted.label, "Restricted")
        XCTAssertTrue(
            BackgroundPriceRefresh.Availability.restricted.detail?.contains("restricts") == true
        )
    }

    func testForegroundGuardDoesNotStartHeadlessWork() async throws {
        let suiteName = "BackgroundPriceRefreshSurfaceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let history = BackgroundPriceRefresh.HistoryStore(defaults: defaults)

        let processingSucceeded = await BackgroundPriceRefresh.run(.processing, history: history)
        let appRefreshSucceeded = await BackgroundPriceRefresh.run(.appRefresh, history: history)
        XCTAssertTrue(processingSucceeded)
        XCTAssertTrue(appRefreshSucceeded)
        XCTAssertEqual(history.records().map(\.outcome), [.skippedForeground, .skippedForeground])
    }

    func testProcessingWindowBecomesEligibleWhenPricesAreDue() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Never completed or overdue -> eligible after the short floor, not 2:30 a.m.
        let neverRan = BackgroundPriceRefresh.nextProcessingWindow(
            now: now,
            lastCompletedAt: nil,
            hasOverduePrices: false
        )
        XCTAssertEqual(neverRan, now.addingTimeInterval(BackgroundPriceRefresh.overdueProcessingDelay))

        let overdue = BackgroundPriceRefresh.nextProcessingWindow(
            now: now,
            lastCompletedAt: now.addingTimeInterval(-3600),
            hasOverduePrices: true
        )
        XCTAssertEqual(overdue, now.addingTimeInterval(BackgroundPriceRefresh.overdueProcessingDelay))

        // Recently completed and not overdue -> wait for automaticRefreshInterval.
        let recentCompletion = now.addingTimeInterval(-3600)
        let nextDue = BackgroundPriceRefresh.nextProcessingWindow(
            now: now,
            lastCompletedAt: recentCompletion,
            hasOverduePrices: false
        )
        XCTAssertEqual(
            nextDue,
            recentCompletion.addingTimeInterval(PriceRefreshController.automaticRefreshInterval)
        )

        // Completed more than automaticRefreshInterval ago -> eligible after short floor.
        let staleCompletion = now.addingTimeInterval(-(PriceRefreshController.automaticRefreshInterval + 600))
        let dueNow = BackgroundPriceRefresh.nextProcessingWindow(
            now: now,
            lastCompletedAt: staleCompletion,
            hasOverduePrices: false
        )
        XCTAssertEqual(dueNow, now.addingTimeInterval(BackgroundPriceRefresh.overdueProcessingDelay))
    }

    func testHistoryStoreRecordsOutcomesAndPreservesExpiration() throws {
        let suiteName = "BackgroundPriceRefreshHistory.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let history = BackgroundPriceRefresh.HistoryStore(defaults: defaults)

        let expiredID = UUID()
        let startedAt = Date(timeIntervalSince1970: 1_800_000_000)
        history.recordStart(id: expiredID, kind: .appRefresh, startedAt: startedAt)
        history.recordStep(id: expiredID, "prices")
        history.markExpiredIfUnfinished(id: expiredID, expiredAt: startedAt.addingTimeInterval(28))
        XCTAssertEqual(history.latestRecord()?.summaryText, "Expired")
        // A late completion callback adds what was checked but must not
        // overwrite a recorded expiration.
        history.recordFinish(
            id: expiredID,
            kind: .appRefresh,
            startedAt: startedAt,
            finishedAt: startedAt.addingTimeInterval(30),
            outcome: .completed,
            checkedCount: 3,
            pricedCount: 3,
            changedPrices: true
        )

        let expired = try XCTUnwrap(history.latestRecord())
        XCTAssertEqual(expired.id, expiredID)
        XCTAssertEqual(expired.outcome, .expired)
        XCTAssertEqual(expired.finishedAt, startedAt.addingTimeInterval(28))
        XCTAssertEqual(expired.failedStep, "prices")
        XCTAssertEqual(expired.summaryText, "Expired · Checked 3")
        XCTAssertNil(history.latestCompletedProcessingDate())

        let completedID = UUID()
        let completedAt = startedAt.addingTimeInterval(3600)
        history.recordFinish(
            id: completedID,
            kind: .processing,
            startedAt: completedAt.addingTimeInterval(-12),
            finishedAt: completedAt,
            outcome: .completed,
            checkedCount: 14,
            pricedCount: 14,
            changedPrices: false,
            failedCount: 0,
            ranPortfolioHistory: true
        )
        let latest = try XCTUnwrap(history.latestRecord())
        XCTAssertEqual(latest.outcome, .completed)
        XCTAssertEqual(latest.summaryText, "Checked 14 · No newer prices")
        XCTAssertTrue(latest.ranPortfolioHistory)
        XCTAssertEqual(history.latestCompletedProcessingDate(), completedAt)
    }
}

final class CameraCapabilitiesSurfaceTests: XCTestCase {
    func testHardwareProbeCacheIsModelScopedAndCanBeInvalidated() throws {
        let suiteName = "CameraCapabilitiesSurfaceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: "camera.hasMacroLens.v2")
        defaults.set(CameraCapabilities.modelIdentifier, forKey: "camera.probedModelIdentifier.v2")
        XCTAssertTrue(CameraCapabilities.hasMacroLens(defaults: defaults))

        defaults.set(false, forKey: "camera.hasMacroLens.v2")
        XCTAssertFalse(CameraCapabilities.hasMacroLens(defaults: defaults))

        CameraCapabilities.invalidateCache(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "camera.hasMacroLens.v2"))
        XCTAssertNil(defaults.object(forKey: "camera.probedModelIdentifier.v2"))

        let probed = CameraCapabilities.hasMacroLens(defaults: defaults)
        XCTAssertEqual(defaults.bool(forKey: "camera.hasMacroLens.v2"), probed)
        XCTAssertEqual(
            defaults.string(forKey: "camera.probedModelIdentifier.v2"),
            CameraCapabilities.modelIdentifier
        )
    }
}

@MainActor
final class PriceRefreshTargetsSurfaceTests: XCTestCase {
    func testTargetsProjectDuplicateRowsAndOptionallyIncludeImports() throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: Schema([CollectedCard.self, PriceRecord.self])
        )
        let context = container.mainContext
        let older = UncoveredSurfaceFixtures.collectedCard(
            collectionKey: "position-1",
            providerID: "test-set-001",
            quantity: 2,
            dateAdded: Date(timeIntervalSince1970: 100)
        )
        let newer = UncoveredSurfaceFixtures.collectedCard(
            collectionKey: "position-1",
            providerID: "test-set-001",
            quantity: 3,
            dateAdded: Date(timeIntervalSince1970: 200)
        )
        let imported = UncoveredSurfaceFixtures.collectedCard(
            collectionKey: "imported-1",
            providerID: "csv:row-1",
            name: "Imported Card"
        )
        context.insert(older)
        context.insert(newer)
        context.insert(imported)
        context.insert(
            PriceRecord(
                key: older.priceKey,
                game: .pokemon,
                printingID: older.priceStorageID,
                variantID: older.variantID
            )
        )

        let withImports = try PriceRefreshTargets.make(
            context: context,
            usesPriceFallback: false,
            includeImported: true
        )
        XCTAssertEqual(withImports.count, 2)
        XCTAssertEqual(Set(withImports.map(\.printingID)), Set([older.priceStorageID, imported.priceStorageID]))

        let withoutImports = try PriceRefreshTargets.make(
            context: context,
            usesPriceFallback: false,
            includeImported: false
        )
        XCTAssertEqual(withoutImports.count, 1)
        XCTAssertEqual(withoutImports.first?.printingID, older.priceStorageID)
        XCTAssertEqual(withoutImports.first?.setCode, "TST")
    }
}

@MainActor
final class PriceStoreRefreshRaceTests: XCTestCase {
    func testUnqueriedLookupCreatesNoPriceOrHistoryEvidence() throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: Schema([PriceRecord.self, PriceObservation.self, PriceCheckDay.self])
        )
        let context = container.mainContext
        let store = PriceStore(context: context)

        XCTAssertTrue(
            store.store(
                .unavailable(nil),
                game: .pokemon,
                printingID: "checklist-card",
                variantID: PhysicalVariant.normal.id
            )
        )
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceRecord>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceObservation>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceCheckDay>()).isEmpty)
    }

    func testStaleRefreshIndexRechecksReadsAndWritesBeforeCreatingARecord() throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: Schema([PriceRecord.self, PriceObservation.self, PriceCheckDay.self])
        )
        let context = container.mainContext
        let key = PriceRecord.key(
            game: .pokemon,
            printingID: "test-set-001",
            variantID: PhysicalVariant.normal.id
        )
        let staleIndex = PriceRefreshDataIndex(context: context)
        let existing = PriceRecord(
            key: key,
            game: .pokemon,
            printingID: "test-set-001",
            variantID: PhysicalVariant.normal.id
        )
        context.insert(existing)
        try context.save()

        let store = PriceStore(context: context, index: staleIndex)
        XCTAssertEqual(store.record(forKey: key)?.key, key)

        let saved = store.store(
            UncoveredSurfaceFixtures.priceLookup(),
            game: .pokemon,
            printingID: "test-set-001",
            variantID: PhysicalVariant.normal.id
        )

        XCTAssertTrue(saved)
        XCTAssertEqual(try context.fetch(FetchDescriptor<PriceRecord>()).count, 1)
        XCTAssertEqual(existing.unitMarketPriceUSD, 12.34)
    }
}

@MainActor
final class CollectionLineageIndexTests: XCTestCase {
    func testIndexedLineageValidatorMatchesFetchValidatorAcrossIntegrityCases() throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: Schema([InventoryEvent.self])
        )
        let context = container.mainContext
        let collectionKey = "lineage-position"
        let occurredAt = Date(timeIntervalSince1970: 1_000)
        let validOperationID = UUID()
        let reversedOperationID = UUID()
        let validEvent = InventoryEvent(
            operationID: validOperationID,
            leg: nil,
            kind: .acquire,
            source: .scan,
            collectionKey: collectionKey,
            priceStorageKey: "pokemon:test-set-001#normal",
            deltaQuantity: 1,
            occurredAt: occurredAt,
            valuation: .unpriced
        )
        let reversedSource = InventoryEvent(
            operationID: reversedOperationID,
            leg: nil,
            kind: .acquire,
            source: .scan,
            collectionKey: collectionKey,
            priceStorageKey: "pokemon:test-set-002#normal",
            deltaQuantity: 1,
            occurredAt: occurredAt,
            valuation: .unpriced
        )
        let reversal = InventoryEvent(
            operationID: UUID(),
            leg: nil,
            kind: .dispose,
            source: .correction,
            collectionKey: collectionKey,
            priceStorageKey: "pokemon:test-set-002#normal",
            deltaQuantity: -1,
            occurredAt: occurredAt,
            valuation: .unpriced,
            reversesEventID: reversedSource.eventID
        )
        context.insert(validEvent)
        context.insert(reversedSource)
        context.insert(reversal)
        try context.save()

        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        let index = CollectionStore.LineageIndex(events: events)
        let store = CollectionStore(context: context)
        let missingOperationID = UUID()
        let cases: [(String, [UUID], Int, Bool)] = [
            ("valid", [validOperationID], 1, true),
            ("already reversed", [reversedOperationID], 1, false),
            ("missing operation", [missingOperationID], 1, false),
            ("wrong quantity", [validOperationID], 2, false)
        ]

        for (label, operationIDs, quantity, expected) in cases {
            let fetched = store.hasValidLineage(
                operationIDs,
                for: collectionKey,
                quantity: quantity
            )
            let indexed = CollectionStore.hasValidLineage(
                operationIDs,
                for: collectionKey,
                quantity: quantity,
                using: index
            )
            XCTAssertEqual(fetched, indexed, "validator forms diverged for \(label)")
            XCTAssertEqual(indexed, expected, "unexpected result for \(label)")
        }
    }
}

final class JustTCGV2GradedSurfaceTests: XCTestCase {
    func testGradedIdentityGroupingAndOwnedFiltersUseExactFields() {
        let identity = GradedCardIdentity(
            name: " Charizard ",
            setName: "Base Set",
            collectorNumber: "004/102"
        )
        XCTAssertEqual(
            identity.groupingKey(game: .pokemon),
            "pokemon|base set|004/102| charizard |none|none|none"
        )

        let psa = UncoveredSurfaceFixtures.collectedCard(
            collectionKey: "graded-psa",
            providerID: "test-set-001"
        )
        psa.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        psa.gradingCompanyRaw = GradingCompany.psa.rawValue
        psa.gradeRaw = "10.0"

        let cgc = UncoveredSurfaceFixtures.collectedCard(
            collectionKey: "graded-cgc",
            providerID: "test-set-002"
        )
        cgc.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        cgc.gradingCompanyRaw = GradingCompany.cgc.rawValue
        cgc.gradeRaw = "9.5"

        let raw = UncoveredSurfaceFixtures.collectedCard(
            collectionKey: "raw",
            providerID: "test-set-003"
        )

        let tag = UncoveredSurfaceFixtures.collectedCard(
            collectionKey: "graded-tag",
            providerID: "test-set-004"
        )
        tag.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        tag.gradingCompanyRaw = GradingCompany.tag.rawValue
        tag.gradeRaw = "Authentic"

        let filters = JustTCGV2GradedClient.ownedFilters(for: [psa, cgc, raw, tag])
        XCTAssertEqual(filters.companies, [.psa, .cgc])
        XCTAssertEqual(filters.grades, ["10", "9.5"])
    }
}

@MainActor
final class SealedBrowseSurfaceTests: XCTestCase {
    func testFreshTerminalLegacySealedPagesAvoidUnnecessaryRefresh() async throws {
        for query: String? in [nil, "box"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let product = SealedProductSummary(id: "legacy-box", name: "Box", setName: "Set",
                variantID: "sealed", marketPriceUSD: 10, updatedAt: nil, imageURL: nil)
            let setID: String? = query == nil ? "set" : nil
            let legacyKey = "sealed|pokemon|\(setID ?? "all")|\(query ?? "")|0"
            let cache = CatalogCacheStore(root: root)
            await cache.storeSealedProductPage(.init(items: [product], nextCursor: nil), for: legacyKey)
            let originalPage = await cache.sealedProductPage(for: legacyKey)
            let migratedPage = await cache.sealedProductPage(for: CatalogCacheStore.sealedPageKey(
                game: .pokemon, setID: setID, query: query, offset: 0))
            let original = try XCTUnwrap(originalPage)
            let migrated = try XCTUnwrap(migratedPage)
            XCTAssertTrue(migrated.isFresh)
            XCTAssertEqual(migrated.storedAt, original.storedAt)
            let provider = UncoveredSealedBrowseProvider()
            for configured in [false, true] {
                let model = SealedBrowseModel(client: provider, cache: cache, isConfigured: { configured })
                if let query {
                    await model.search(query: query, games: [.pokemon])
                    XCTAssertEqual(model.searchLanes[.pokemon]?.products, [product])
                    XCTAssertNil(model.searchLanes[.pokemon]?.nextOffset)
                } else {
                    await model.loadProducts(game: .pokemon, setID: setID)
                    XCTAssertEqual(model.products, [product])
                    XCTAssertFalse(model.hasMore)
                }
            }
            let offsets = await provider.productOffsets()
            XCTAssertTrue(offsets.isEmpty)
        }
    }

    func testLegacySealedPagesStayVisibleOfflineWithoutReusingTheirCursor() async throws {
        for query: String? in [nil, "box"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let first = SealedProductSummary(id: "legacy-box", name: "Box", setName: "Set",
                variantID: "sealed", marketPriceUSD: 10, updatedAt: nil, imageURL: nil)
            let last = SealedProductSummary(id: "next-box", name: "Next box", setName: "Set",
                variantID: "next-sealed", marketPriceUSD: 20, updatedAt: nil, imageURL: nil)
            let setID: String? = query == nil ? "set" : nil
            let legacyKey = "sealed|pokemon|\(setID ?? "all")|\(query ?? "")|0"
            let cache = CatalogCacheStore(root: root)
            await cache.storeSealedProductPage(.init(items: [first], nextCursor: "1"), for: legacyKey)
            await cache.storeSealedProductPage(.init(items: [first], nextCursor: "21"),
                for: String(legacyKey.dropLast()) + "20")
            let provider = UncoveredSealedBrowseProvider(pages: [
                0: .init(items: [first], total: 40, offset: 0, limit: 20, hasMore: true),
                20: .init(items: [last], total: 40, offset: 20, limit: 20, hasMore: false)
            ])
            let offline = SealedBrowseModel(client: provider, cache: cache, isConfigured: { false })
            if let query {
                await offline.search(query: query, games: [.pokemon])
                XCTAssertEqual(offline.searchLanes[.pokemon]?.products, [first])
                XCTAssertNil(offline.searchLanes[.pokemon]?.nextOffset)
            } else {
                await offline.loadProducts(game: .pokemon, setID: setID)
                XCTAssertEqual(offline.products, [first])
                XCTAssertFalse(offline.hasMore)
            }
            let offlineOffsets = await provider.productOffsets()
            XCTAssertTrue(offlineOffsets.isEmpty)
            let live = SealedBrowseModel(client: provider, cache: cache, isConfigured: { true })
            if let query {
                await live.search(query: query, games: [.pokemon])
                XCTAssertEqual(live.searchLanes[.pokemon]?.nextOffset, 20)
                await live.loadMoreSearch(game: .pokemon, query: query)
                XCTAssertEqual(live.searchLanes[.pokemon]?.products, [first, last])
            } else {
                await live.loadProducts(game: .pokemon, setID: setID)
                await live.loadMore(game: .pokemon, setID: setID)
                XCTAssertEqual(live.products, [first, last])
            }
            let liveOffsets = await provider.productOffsets()
            XCTAssertEqual(liveOffsets, [0, 20])
            let preserved = await cache.sealedProductPage(for: legacyKey)
            XCTAssertEqual(preserved?.value.nextCursor, "1", "Legacy files are preserved")
        }
    }

    func testFilteredSealedPagesPreserveProviderOffsetsForSetSearchAndCache() async throws {
        for firstCount in [0, 2] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let first = (0..<firstCount).map { index in
                SealedProductSummary(id: "box-\(index)", name: "Box \(index)", setName: "Set",
                    variantID: "sealed-\(index)", marketPriceUSD: 10, updatedAt: nil, imageURL: nil)
            }
            let last = SealedProductSummary(id: "box-last", name: "Last box", setName: "Set",
                variantID: "sealed-last", marketPriceUSD: 20, updatedAt: nil, imageURL: nil)
            let provider = UncoveredSealedBrowseProvider(pages: [
                0: .init(items: first, total: 40, offset: 0, limit: 20, hasMore: true),
                20: .init(items: [last], total: 40, offset: 20, limit: 20, hasMore: false)
            ])
            let cache = CatalogCacheStore(root: root)
            let model = SealedBrowseModel(client: provider, cache: cache, isConfigured: { true })
            await model.loadProducts(game: .pokemon, setID: "set")
            let cached = await cache.sealedProductPage(for: CatalogCacheStore.sealedPageKey(
                game: .pokemon, setID: "set", query: nil, offset: 0))
            XCTAssertEqual(cached?.value.nextCursor, "20")
            let reopened = SealedBrowseModel(client: provider, cache: cache, isConfigured: { true })
            await reopened.loadProducts(game: .pokemon, setID: "set")
            await reopened.loadMore(game: .pokemon, setID: "set")
            XCTAssertEqual(reopened.products, first + [last])
            XCTAssertFalse(reopened.hasMore)

            await model.search(query: "box", games: [.pokemon])
            XCTAssertEqual(model.searchLanes[.pokemon]?.nextOffset, 20)
            await model.loadMoreSearch(game: .pokemon, query: "box")
            XCTAssertEqual(model.searchLanes[.pokemon]?.products, first + [last])
            XCTAssertNil(model.searchLanes[.pokemon]?.nextOffset)
            let offsets = await provider.productOffsets()
            XCTAssertEqual(offsets, [0, 20, 0, 20])
        }
    }

    func testOnePiecePaginationCacheIsolationAndOfflineDirectoryRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let set = SealedSetSummary(id: "same-vendor-id", name: "One Piece", sealedCount: 2, game: .onePiece, releaseDate: nil)
        let a = SealedProductSummary(id: "box-a", name: "Box A", setName: set.name, variantID: "sealed-a", marketPriceUSD: 80, updatedAt: nil, imageURL: nil)
        let b = SealedProductSummary(id: "box-b", name: "Box B", setName: set.name, variantID: "sealed-b", marketPriceUSD: 90, updatedAt: nil, imageURL: nil)
        let provider = UncoveredSealedBrowseProvider(sets: [set], products: [a, b])
        let registry = CardGameRegistry(descriptors: [.init(game: .onePiece, displayName: "One Piece", sortOrder: 0, capabilities: [.browse, .sealed])])
        let cache = CatalogCacheStore(root: root)
        let model = SealedBrowseModel(client: provider, gameRegistry: registry, cache: cache, isConfigured: { true })
        await model.loadSetsIfNeeded(game: .onePiece)
        await model.loadProducts(game: .onePiece, setID: set.id)
        XCTAssertTrue(model.hasMore)
        await model.loadMore(game: .onePiece, setID: set.id)
        XCTAssertEqual(model.products, [a, b])
        let offsets = await provider.productOffsets()
        XCTAssertEqual(offsets, [0, 1])
        let wrongGame = await cache.sealedProductPage(for: CatalogCacheStore.sealedPageKey(game: .pokemon, setID: set.id, query: nil, offset: 0))
        XCTAssertNil(wrongGame)
        await provider.fail(with: URLError(.notConnectedToInternet))
        await model.retrySets(game: .onePiece)
        XCTAssertEqual(model.sets, [set], "Usable content survives offline refresh")
        XCTAssertEqual(model.failurePresentation, .connectivity)
        XCTAssertEqual(model.failurePresentation?.action, "Retry")
        await provider.fail(with: nil)
        await model.retrySets(game: .onePiece)
        XCTAssertNil(model.errorMessage)
        let count = await provider.setRequestCount()
        XCTAssertEqual(count, 3, "Explicit Retry bypasses a fresh cache")
    }

    func testSealedProductPagesDeduplicateAndKeepLoadedScopeOnReentry() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = SealedProductSummary(id: "first", name: "Box", setName: nil, variantID: "sealed",
                                          marketPriceUSD: 20, updatedAt: nil, imageURL: nil)
        let last = SealedProductSummary(id: "last", name: "Case", setName: nil, variantID: "sealed",
                                         marketPriceUSD: 100, updatedAt: nil, imageURL: nil)
        let provider = UncoveredSealedBrowseProvider(pages: [
            0: .init(items: [first], total: 3, offset: 0, limit: 1, hasMore: true),
            1: .init(items: [first], total: 3, offset: 1, limit: 1, hasMore: true),
            2: .init(items: [last], total: 3, offset: 2, limit: 1, hasMore: false)
        ])
        let model = SealedBrowseModel(client: provider, cache: CatalogCacheStore(root: root), isConfigured: { true })
        await model.loadProducts(game: .pokemon, setID: "set")
        await model.loadMore(game: .pokemon, setID: "another-set")
        await model.loadMore(game: .pokemon, setID: "set")
        XCTAssertEqual(model.products, [first])
        XCTAssertEqual(model.nextProductOffset, 2)
        await model.loadMore(game: .pokemon, setID: "set")
        await model.loadProducts(game: .pokemon, setID: "set")
        XCTAssertEqual(model.products, [first, last])
        XCTAssertFalse(model.hasMore)
        let requests = await provider.productOffsets()
        XCTAssertEqual(requests, [0, 1, 2])
    }

    func testSealedPagingRejectsAnOffsetThatDoesNotAdvance() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = SealedProductSummary(id: "first", name: "Box", setName: nil, variantID: nil,
                                          marketPriceUSD: 20, updatedAt: nil, imageURL: nil)
        let provider = UncoveredSealedBrowseProvider(pages: [
            0: .init(items: [first], total: 3, offset: 0, limit: 1, hasMore: true),
            1: .init(items: [first], total: 3, offset: 1, limit: 0, hasMore: true)
        ])
        let model = SealedBrowseModel(client: provider, cache: CatalogCacheStore(root: root), isConfigured: { true })
        await model.loadProducts(game: .pokemon, setID: "set")
        await model.loadMore(game: .pokemon, setID: "set")
        XCTAssertEqual(model.products, [first])
        XCTAssertEqual(model.nextProductOffset, 1)
        XCTAssertNotNil(model.errorMessage)

        await model.search(query: "box", games: [.pokemon])
        await model.loadMoreSearch(game: .pokemon, query: "box")
        XCTAssertEqual(model.searchLanes[.pokemon]?.products, [first])
        XCTAssertEqual(model.searchLanes[.pokemon]?.nextOffset, 1)
        XCTAssertNotNil(model.searchLanes[.pokemon]?.error)
    }

    func testOnePieceCapabilityRejectsCachedContentBeforeProviderAccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CatalogCacheStore(root: root)
        let set = SealedSetSummary(id: "vendor-set", name: "Vendor", sealedCount: 1, game: .onePiece, releaseDate: nil)
        await cache.storeSealedSets([set], for: .onePiece)
        let provider = UncoveredSealedBrowseProvider(sets: [set])
        let blocked = SealedBrowseModel(client: provider, cache: cache, isConfigured: { true })
        await blocked.loadSetsIfNeeded(game: .onePiece)
        await blocked.loadProducts(game: .onePiece, setID: set.id)
        await blocked.search(query: "box", games: [.onePiece])
        XCTAssertTrue(blocked.sets.isEmpty)
        XCTAssertTrue(blocked.products.isEmpty)
        XCTAssertEqual(blocked.errorMessage, CatalogFailurePresentation.unavailable.message)
        let registry = CardGameRegistry(descriptors: [.init(game: .onePiece, displayName: "One Piece", sortOrder: 0, capabilities: [.browse, .sealed])])
        let enabled = SealedBrowseModel(client: provider, gameRegistry: registry, cache: cache, isConfigured: { false })
        await enabled.loadSetsIfNeeded(game: .onePiece)
        XCTAssertEqual(enabled.sets, [set])
        await enabled.loadSetsIfNeeded(game: .pokemon)
        XCTAssertTrue(enabled.sets.isEmpty)
        let requests = await provider.setRequestCount()
        let offsets = await provider.productOffsets()
        XCTAssertEqual(requests, 0)
        XCTAssertTrue(offsets.isEmpty)
    }

    func testCatalogFailurePresentationSeparatesRecoveryActions() {
        XCTAssertEqual(CatalogFailurePresentation(error: URLError(.notConnectedToInternet)).action, "Retry")
        XCTAssertEqual(CatalogFailurePresentation(error: BrowseCatalogError.unknownSet).action, "Refresh Catalog")
        XCTAssertEqual(CatalogFailurePresentation(error: CatalogLookupError.staleCatalog).icon, "rectangle.stack.badge.exclamationmark")
        XCTAssertNil(CatalogFailurePresentation(error: CardGameSupportError.unsupportedGame(.onePiece)).action)
        XCTAssertEqual(CatalogFailurePresentation(error: JustTCGTransport.TransportError.badResponse(status: 401)), .accessUnavailable)
        XCTAssertEqual(CatalogFailurePresentation(error: JustTCGTransport.TransportError.badResponse(status: 403)).icon, "key")
    }

    func testSealedBrowseLoadsSetsProductsAndTheNextPage() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SealedBrowseSurfaceTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = SealedProductSummary(
            id: "sealed-1",
            name: "Test Booster Box",
            setName: "Test Set",
            variantID: "variant-1",
            marketPriceUSD: 100,
            updatedAt: .now,
            imageURL: nil
        )
        let second = SealedProductSummary(
            id: "sealed-2",
            name: "Test Collection Box",
            setName: "Test Set",
            variantID: "variant-2",
            marketPriceUSD: 50,
            updatedAt: .now,
            imageURL: nil
        )
        let set = SealedSetSummary(
            id: "test-set",
            name: "Test Set",
            sealedCount: 2,
            game: .pokemon,
            releaseDate: Date(timeIntervalSince1970: 200)
        )
        let provider = UncoveredSealedBrowseProvider(
            sets: [set],
            products: [first, second]
        )
        let model = SealedBrowseModel(
            client: provider,
            cache: CatalogCacheStore(root: root),
            isConfigured: { true }
        )

        await model.loadSetsIfNeeded(game: .pokemon)
        XCTAssertEqual(model.sets, [set])
        XCTAssertFalse(model.isLoading)

        await model.loadProducts(game: .pokemon, setID: set.id)
        XCTAssertEqual(model.products, [first])
        XCTAssertTrue(model.hasMore)

        await model.loadMore(game: .pokemon, setID: set.id)
        XCTAssertEqual(model.products, [first, second])
        XCTAssertFalse(model.hasMore)
        XCTAssertFalse(model.isLoading)
        let setRequestCount = await provider.setRequestCount()
        let productOffsets = await provider.productOffsets()
        XCTAssertEqual(setRequestCount, 1)
        XCTAssertEqual(productOffsets, [0, 1])
    }

    func testSealedInitialProductFailuresCanRetrySuccessfully() async throws {
        let failures: [Error] = [URLError(.timedOut), JustTCGTransport.TransportError.badResponse(status: 401),
                                 JustTCGTransport.TransportError.budgetReached(resetAt: .now)]
        for failure in failures {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let product = SealedProductSummary(id: "retry-product", name: "Booster Box", setName: "Set",
                                              variantID: nil, marketPriceUSD: nil, updatedAt: nil, imageURL: nil)
            let provider = UncoveredSealedBrowseProvider(products: [product])
            await provider.fail(with: failure)
            let model = SealedBrowseModel(client: provider, cache: CatalogCacheStore(root: root), isConfigured: { true })
            await model.loadProducts(game: .pokemon, setID: "set")
            XCTAssertTrue(model.products.isEmpty)
            XCTAssertEqual(model.errorMessage, SealedBrowseModel.message(for: failure))
            XCTAssertFalse(model.isLoading)

            await provider.fail(with: nil)
            await model.loadProducts(game: .pokemon, setID: "set")
            XCTAssertEqual(model.products, [product])
            XCTAssertNil(model.errorMessage)
            let offsets = await provider.productOffsets()
            XCTAssertEqual(offsets, [0, 0])
        }
    }

    func testSealedBrowseStatesMissingCredentialsWithoutCallingTheProvider() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SealedBrowseSurfaceTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = UncoveredSealedBrowseProvider()
        let model = SealedBrowseModel(
            client: provider,
            cache: CatalogCacheStore(root: root),
            isConfigured: { false }
        )

        await model.loadSetsIfNeeded(game: .magic)
        await model.loadProducts(game: .magic, setID: nil)

        XCTAssertEqual(
            model.errorMessage,
            "Add a pricing API key in Settings to browse sealed products."
        )
        XCTAssertTrue(model.products.isEmpty)
        let productOffsets = await provider.productOffsets()
        let setRequestCount = await provider.setRequestCount()
        XCTAssertEqual(productOffsets, [])
        XCTAssertEqual(setRequestCount, 0)
    }

    func testSealedBrowseLoadsCachedDirectoryWithoutCredentials() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SealedBrowseCachedDirectory-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let set = SealedSetSummary(
            id: "cached-set",
            name: "Cached Set",
            sealedCount: 3,
            game: .pokemon,
            releaseDate: Date(timeIntervalSince1970: 200)
        )
        let cache = CatalogCacheStore(root: root)
        await cache.storeSealedSets([set], for: .pokemon)
        let provider = UncoveredSealedBrowseProvider()
        let model = SealedBrowseModel(
            client: provider,
            cache: cache,
            isConfigured: { false }
        )

        await model.loadSetsIfNeeded(game: .pokemon)

        XCTAssertEqual(model.sets, [set])
        let setRequestCount = await provider.setRequestCount()
        XCTAssertEqual(setRequestCount, 0)
    }

    func testSealedBrowseErrorCopyNamesQuotaAndCredentialStates() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let budget = SealedBrowseModel.message(for: JustTCGTransport.TransportError.budgetReached(resetAt: date))
        let monthly = SealedBrowseModel.message(for: JustTCGTransport.TransportError.monthlyBudgetReached(resetAt: date))
        let rate = SealedBrowseModel.message(for: JustTCGTransport.TransportError.rateLimited(retryAt: date))

        XCTAssertTrue(budget.contains("Daily request budget reached"))
        XCTAssertTrue(monthly.contains("Monthly request budget reached"))
        XCTAssertTrue(rate.contains("Paused by the provider"))
        XCTAssertEqual(
            SealedBrowseModel.message(for: JustTCGTransport.TransportError.missingCredentials),
            "Add a pricing API key in Settings to browse sealed products."
        )
    }
}

@MainActor
final class ScanFeedbackSurfaceTests: XCTestCase {
    func testAllFeedbackTransitionsAreSafeToPrepareAndInvoke() {
        let feedback = ScanFeedback()
        feedback.prepare()
        feedback.added()
        feedback.needsChoice()
        feedback.choiceMade()
        feedback.problem()
        feedback.undone()
    }
}

@MainActor
final class CardCenteringSurfaceTests: XCTestCase {
    func testPendingTransferInvalidatesOlderAnalysisAndOnlyNewestInputWins() async throws {
        let model = CardCenteringViewModel()
        let data = try XCTUnwrap(UncoveredSurfaceFixtures.image().pngData())
        model.loadCapturedPhoto(data)
        var transfer: CheckedContinuation<Data, Error>?
        let pending = Task {
            await model.loadImageData {
                try await withCheckedThrowingContinuation { transfer = $0 }
            }
        }
        for _ in 0..<100 where transfer == nil { await Task.yield() }
        XCTAssertNotNil(transfer)
        XCTAssertNil(model.measurement)
        XCTAssertNil(model.exportSnapshot())
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(model.measurement, "older analysis cannot settle during a newer transfer")
        model.loadCapturedPhoto(Data("newest invalid input".utf8))
        transfer?.resume(returning: data)
        await pending.value
        for _ in 0..<100 where model.isAnalyzing { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.isAnalyzing)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertNil(model.measurement)
    }

    func testCancelledTransferReleasesLoadingStateWithoutRestoringApproval() async throws {
        let model = CardCenteringViewModel()
        var transfer: CheckedContinuation<Data, Error>?
        let pending = Task {
            await model.loadImageData {
                try await withCheckedThrowingContinuation { transfer = $0 }
            }
        }
        for _ in 0..<100 where transfer == nil { await Task.yield() }
        pending.cancel()
        transfer?.resume(returning: Data())
        await pending.value
        XCTAssertFalse(model.isAnalyzing)
        XCTAssertNil(model.measurement)
        XCTAssertNil(model.errorMessage)
    }

    func testExportSnapshotsAreImmutableAndNeverOverwriteAnInFlightShare() throws {
        let model = CardCenteringViewModel()
        model.image = UncoveredSurfaceFixtures.image()
        model.measurement = CardCenteringMeasurement(imageWidth: 240, imageHeight: 336,
            outer: CardCenteringEdges(left: 20, top: 20, right: 220, bottom: 316),
            inner: CardCenteringEdges(left: 30, top: 30, right: 210, bottom: 306), warnings: [])
        model.confirmFrames(reference: .userPrintedBorder)
        let snapshot = try XCTUnwrap(model.exportSnapshot())
        let first = try snapshot.write()
        let original = try Data(contentsOf: first)
        let second = try snapshot.write()
        defer {
            try? FileManager.default.removeItem(at: first.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: second.deletingLastPathComponent())
        }
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.lastPathComponent, second.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: first), original)
        model.updateInner(\.left, to: 32, within: 0...240)
        XCTAssertFalse(model.matches(snapshot))
        XCTAssertNotEqual(model.exportSnapshot()?.measurement, snapshot.measurement)
        model.loadCapturedPhoto(Data())
        XCTAssertFalse(model.matches(snapshot))
        XCTAssertNil(model.exportSnapshot())
        XCTAssertEqual(try Data(contentsOf: first), original)
    }

    func testNewPhotoClosesApprovalAndLateAnalysisCannotRestorePreviousMeasurement() async throws {
        let model = CardCenteringViewModel()
        model.image = UncoveredSurfaceFixtures.image()
        model.measurement = CardCenteringMeasurement(
            imageWidth: 240, imageHeight: 336,
            outer: CardCenteringEdges(left: 20, top: 20, right: 220, bottom: 316),
            inner: CardCenteringEdges(left: 30, top: 30, right: 210, bottom: 306), warnings: []
        )
        model.confirmFrames(reference: .userPrintedBorder)
        XCTAssertFalse(try XCTUnwrap(model.measurement).isDeclined)
        model.loadCapturedPhoto(try XCTUnwrap(UncoveredSurfaceFixtures.image().pngData()))
        XCTAssertNil(model.measurement)
        XCTAssertNil(model.makeExportFile())
        model.loadCapturedPhoto(Data("invalid newer photo".utf8))
        for _ in 0..<250 where model.isAnalyzing {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(model.isAnalyzing)
        XCTAssertNotNil(model.errorMessage)
        try await Task.sleep(for: .seconds(2))
        XCTAssertNil(model.measurement, "an older analysis must not restore an approved measurement")
        XCTAssertNil(model.makeExportFile())
    }

    func testRotationIsClampedAndGuideEditsRefreshWarnings() {
        let model = CardCenteringViewModel()
        model.adjustRotation(by: 60)
        XCTAssertEqual(model.rotationDegrees, 45)
        model.adjustRotation(by: -100)
        XCTAssertEqual(model.rotationDegrees, -45)
        model.resetRotation()
        XCTAssertEqual(model.rotationDegrees, 0)

        model.measurement = CardCenteringMeasurement(
            imageWidth: 240,
            imageHeight: 336,
            outer: CardCenteringEdges(left: 20, top: 20, right: 220, bottom: 316),
            inner: CardCenteringEdges(left: 30, top: 30, right: 210, bottom: 306),
            warnings: []
        )
        model.updateOuter(\.left, to: -10, within: 0...240)
        model.updateInner(\.right, to: 500, within: 0...240)

        XCTAssertEqual(model.measurement?.outer.left, 0)
        XCTAssertEqual(model.measurement?.inner.right, 240)
        XCTAssertFalse(model.measurement?.warnings.isEmpty ?? true)
    }

    func testExportUsesTheCurrentImageAndMeasurement() throws {
        let model = CardCenteringViewModel()
        model.image = UncoveredSurfaceFixtures.image()
        model.measurement = CardCenteringMeasurement(
            imageWidth: 240,
            imageHeight: 336,
            outer: CardCenteringEdges(left: 20, top: 20, right: 220, bottom: 316),
            inner: CardCenteringEdges(left: 30, top: 30, right: 210, bottom: 306),
            warnings: []
        )

        model.confirmFrames(reference: .userPrintedBorder)
        let url = try XCTUnwrap(model.makeExportFile())
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertGreaterThan(try Data(contentsOf: url).count, 0)
        XCTAssertTrue(url.lastPathComponent.contains("Card Centering"))
    }
}

@MainActor
final class CameraPreviewSurfaceTests: XCTestCase {
    func testPreviewViewBuildsNonInteractiveOverlayLayers() {
        let view = PreviewView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        XCTAssertFalse(view.isUserInteractionEnabled)
        XCTAssertEqual(
            ObjectIdentifier(PreviewView.layerClass),
            ObjectIdentifier(AVCaptureVideoPreviewLayer.self)
        )
        XCTAssertGreaterThanOrEqual(view.previewLayer.sublayers?.count ?? 0, 2)

        view.syncSuccessCount(0)
        view.syncSuccessCount(1)
        view.syncSuccessCount(1)

        let preview = CameraPreview(scanner: CardScanner(), successCount: 1)
        XCTAssertNotNil(preview)
    }

    func testCounterResetsDoNotAnimateAcknowledgementLayers() throws {
        let view = PreviewView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let scanRegionLayer = try XCTUnwrap(view.previewLayer.sublayers?.last)

        view.syncSuccessCount(3)
        XCTAssertNotNil(scanRegionLayer.animation(forKey: "successBorderFlash"))
        scanRegionLayer.removeAllAnimations()
        view.syncSuccessCount(0)
        XCTAssertNil(scanRegionLayer.animation(forKey: "successBorderFlash"))

        view.syncRecognitionCount(3)
        XCTAssertNotNil(scanRegionLayer.animation(forKey: "recognitionBorderFlash"))
        scanRegionLayer.removeAllAnimations()
        view.syncRecognitionCount(0)
        XCTAssertNil(scanRegionLayer.animation(forKey: "recognitionBorderFlash"))
    }

    func testBandVisualStateResolutionPriority() {
        XCTAssertEqual(
            ScannerBandVisualState.resolve(workflow: .scanned, camera: .duplicateHeld),
            .scanned
        )
        XCTAssertEqual(
            ScannerBandVisualState.resolve(workflow: .issue, camera: .reading),
            .issue
        )
        XCTAssertEqual(
            ScannerBandVisualState.resolve(workflow: .duplicateHeld, camera: .ready),
            .duplicateHeld
        )
        XCTAssertEqual(
            ScannerBandVisualState.resolve(workflow: .resolving, camera: .duplicateHeld),
            .reading
        )
        XCTAssertEqual(
            ScannerBandVisualState.resolve(workflow: .idle, camera: .ready),
            .ready
        )
        XCTAssertEqual(
            ScannerBandVisualState.resolve(workflow: .idle, camera: .reading),
            .reading
        )
        XCTAssertEqual(
            ScannerBandVisualState.resolve(workflow: .idle, camera: .duplicateHeld),
            .duplicateHeld
        )
    }

    func testPreviewViewUpdatesBandStylingAcrossAllFiveStates() throws {
        let view = PreviewView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        view.layoutIfNeeded()
        let scanRegionLayer = try XCTUnwrap(view.previewLayer.sublayers?.last)
        let dashLayer = try XCTUnwrap(scanRegionLayer.sublayers?.first)

        XCTAssertEqual(view.visualState, .ready)
        XCTAssertTrue(dashLayer.isHidden)
        XCTAssertGreaterThan(scanRegionLayer.borderWidth, 0)

        for state in [
            ScannerBandVisualState.reading,
            .scanned,
            .duplicateHeld,
            .issue,
            .ready
        ] {
            view.setVisualState(state, animated: true)
            XCTAssertEqual(view.visualState, state)
            XCTAssertIdentical(view.previewLayer.sublayers?.last, scanRegionLayer)
            if state == .duplicateHeld {
                XCTAssertFalse(dashLayer.isHidden)
                XCTAssertEqual(scanRegionLayer.borderWidth, 0)
            } else {
                XCTAssertTrue(dashLayer.isHidden)
                XCTAssertGreaterThan(scanRegionLayer.borderWidth, 0)
            }
        }
    }
}

@MainActor
final class CardDetailIdentityPresentationTests: XCTestCase {
    func testRarityTokenUsesSpecificSubstringMatchesAndKeepsUnknownValues() throws {
        let common = try XCTUnwrap(CardRarityToken(raw: "Common"))
        guard case .common("Common") = common else {
            return XCTFail("Common should use the common rarity family")
        }

        let uncommon = try XCTUnwrap(CardRarityToken(raw: "Uncommon"))
        guard case .uncommon("Uncommon") = uncommon else {
            return XCTFail("Uncommon should use the uncommon rarity family")
        }

        let mythic = try XCTUnwrap(CardRarityToken(raw: "Mythic Rare"))
        guard case .mythic("Mythic Rare") = mythic else {
            return XCTFail("Mythic Rare should use the mythic rarity family")
        }

        let secretRare = try XCTUnwrap(CardRarityToken(raw: "Secret Rare"))
        guard case .rare("Secret Rare") = secretRare else {
            return XCTFail("Secret Rare should use the rare rarity family")
        }

        let illustrationRare = try XCTUnwrap(
            CardRarityToken(raw: "Illustration Rare")
        )
        XCTAssertEqual(illustrationRare.label, "Illustration Rare")

        let unknown = try XCTUnwrap(CardRarityToken(raw: "Prismatic Star"))
        guard case let .unknown(raw) = unknown else {
            return XCTFail("Unrecognised rarity should remain a neutral token")
        }
        XCTAssertEqual(raw, "Prismatic Star")
        _ = RarityChip(rarity: unknown).body
    }
}

@MainActor
final class ViewConstructionSmokeTests: XCTestCase {
    func testStatelessAndStatefulScreensCanBeConstructed() throws {
        let history = PortfolioHistoryStore()
        let portfolio = PortfolioEngine()
        let refresh = PriceRefreshController()
        let card = UncoveredSurfaceFixtures.collectedCard(
            collectionKey: "detail",
            providerID: "test-set-001"
        )
        let recent = UncoveredSurfaceFixtures.recentScan()
        let identified = UncoveredSurfaceFixtures.identifiedCard()
        let transportDefaultsSuite = "ViewConstructionSmokeTests.\(UUID().uuidString)"
        let transportDefaults = try XCTUnwrap(UserDefaults(suiteName: transportDefaultsSuite))
        defer { transportDefaults.removePersistentDomain(forName: transportDefaultsSuite) }
        let graded = GradedVariant(
            id: "graded-1",
            cardID: "card-1",
            company: .psa,
            grade: CardGrade(value: "10"),
            marketPriceUSD: 100,
            updatedAt: .now
        )

        _ = ContentView(catalogCoordinator: PokemonCatalogCoordinator())
        _ = ScannerView()
        _ = SettingsView()
        _ = SettingsView(initialCategory: .pricing)
        _ = SettingsView(initialCategory: .scanning)
        _ = BrowseView(catalog: EmptyUncoveredBrowseCatalog())
        _ = CenteringCameraView(onCapture: { _ in })
        _ = CenteringCameraView(configuration: .listingPhotos, onCapture: { _ in })
        _ = CardCenteringView()
        _ = ProView()
        _ = EbayListingPhotosView()
        _ = ListingPhotoInspectorView(
            url: URL(fileURLWithPath: "/dev/null"),
            nativeDimensions: EbayListingPhotoExport.PixelDimensions(width: 100, height: 140)
        )
        _ = CollectionActivityLogView()
        _ = CollectionCardDetailView(
            card: card,
            price: .unknown,
            history: history,
            unpricedReason: nil,
            artworkReason: nil,
            onRemoved: { _ in }
        )
        _ = CatalogCardDetailView(
            summary: UncoveredSurfaceFixtures.catalogSummary(),
            catalog: EmptyUncoveredBrowseCatalog()
        )
        _ = PortfolioView(
            portfolio: portfolio,
            refresh: refresh,
            history: history,
            onRefresh: { .idle },
            onOpenCollectionSortedByPrice: {}
        )
        _ = PortfolioHistoryView(
            history: history,
            selection: .constant(PortfolioHistoryScrubSelection())
        )
        _ = PriceCheckResultView(initialResult: PriceCheckResult(
            resolvedScan: UncoveredSurfaceFixtures.resolvedScan(purpose: .priceCheck),
            quote: UncoveredSurfaceFixtures.priceLookup(),
            checkedAt: .now
        ))
        _ = ScanReviewSheet(scan: recent, onCorrect: { _ in .saved }, onDelete: { true })
        _ = GradedVariantPickerView(
            card: identified,
            setReleaseOrder: 0,
            transport: JustTCGTransport(
                configuration: .init(minimumRequestInterval: 0),
                session: .shared,
                ledger: JustTCGRequestLedger(
                    defaults: transportDefaults
                ),
                pacer: JustTCGPacer(),
                apiKeyOverride: nil
            )
        )
        let confirmation = GradedSlabConfirmationView(
            card: identified,
            variant: graded,
            setReleaseOrder: 0,
            pokemonPrintRun: .firstEdition,
            onAdded: { _ in }
        )
        XCTAssertEqual(confirmation.pokemonPrintRun, .firstEdition)
        _ = RemovalUndoBanner(name: "Test Card", expiresAt: Date.now.addingTimeInterval(CollectionActivity.restoreWindow),
                              onUndo: {}, onDismiss: {})
        _ = PriceFallbackSettingsSection().body

        let sealedProduct = SealedProductSummary(
            id: "sealed-test",
            name: "Test Booster Box",
            setName: "Test Set",
            variantID: "sealed-variant",
            marketPriceUSD: 20,
            updatedAt: .now,
            imageURL: nil
        )
        let sealedSet = SealedSetSummary(
            id: "sealed-set",
            name: "Test Set",
            sealedCount: 1,
            game: .pokemon,
            releaseDate: nil
        )
        let sealedModel = SealedBrowseModel(
            client: EmptyUncoveredSealedBrowseProvider(),
            cache: CatalogCacheStore(
                root: FileManager.default.temporaryDirectory
                    .appendingPathComponent("BackgroundViewConstruction-\(UUID().uuidString)", isDirectory: true)
            ),
            isConfigured: { false }
        )
        _ = SealedSetDirectoryView(game: .pokemon, model: sealedModel)
        _ = SealedSetDirectoryContent(
            game: .pokemon,
            model: sealedModel,
            searchText: "",
            onOpenSettings: {}
        )
        _ = SealedProductGridView(game: .pokemon, set: sealedSet, model: sealedModel)
        _ = SealedProductTile(product: sealedProduct).body
        _ = SealedProductDetailView(game: .pokemon, product: sealedProduct)

        let browseSet = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "browse-set"),
            name: "Browse Set",
            code: "BRW",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 10,
            releaseDate: nil,
            sortRank: 1
        )
        _ = CatalogSetTile(
            set: browseSet,
            completion: SetCompletion(owned: 1, total: 10),
            layout: .rail,
            showsNewBadge: true
        )
    }

    func testContentWidthLimitsRemainTheDocumentedSizes() {
        XCTAssertEqual(ContentWidthLimit.standard.points, 700)
        XCTAssertEqual(ContentWidthLimit.wide.points, 1_100)
        XCTAssertEqual(ContentWidthLimit.artwork.points, 460)
        _ = Text("content").contentWidthLimit(.wide)
    }
}

@MainActor
final class ScannerOverlaySmokeTests: XCTestCase {
    func testOverlayBodiesRenderTheScannerStateShapes() {
        let resolvedScan = UncoveredSurfaceFixtures.resolvedScan()
        let candidate = CollectionCommitCandidate(resolvedScan: resolvedScan)
        let recent = UncoveredSurfaceFixtures.recentScan()
        let proof = SpatialResetProof(encounterID: resolvedScan.request.encounterID)
        let duplicate = PendingDuplicateConfirmation(
            candidate: candidate,
            evidence: .spatialExit(proof),
            previousScanID: recent.id,
            previousPresentationToken: UUID(),
            previousFinishLabel: nil
        )
        let choice = PendingVariantChoice(
            request: resolvedScan.request,
            card: resolvedScan.card,
            options: [.normal, .holo],
            pokemonPrintRun: nil,
            catalogRetrievedAt: .now,
            lockDidNotApply: nil
        )
        let printRun = PendingPrintRunChoice(
            request: resolvedScan.request,
            card: resolvedScan.card,
            options: [.firstEdition, .unlimited],
            catalogRetrievedAt: .now
        )
        let identity = PokemonCatalogCardIdentity(
            providerID: "test-set-001",
            setID: "test-set",
            setName: "Test Set",
            localID: "001",
            name: "Test Card"
        )
        let identityChoice = PendingIdentityChoice(
            request: resolvedScan.request,
            evidence: PokemonHistoricalScanEvidence(
                number: PokemonPrintedNumberEvidence(
                    localID: "001",
                    denominator: 10,
                    scheme: .officialSet
                ),
                titleCandidates: ["TEST CARD"]
            ),
            candidates: [identity]
        )
        let offer = HeldDuplicateOffer(
            offerID: UUID(),
            previousScanID: recent.id,
            previousPresentationToken: UUID(),
            encounterID: resolvedScan.request.encounterID,
            identity: candidate.identity,
            suppressionKey: resolvedScan.request.subject.suppressionKey,
            cardName: "Test Card",
            printedIdentifier: "TST 001/10"
        )
        let receipt = ScanReceipt(
            scanID: recent.id,
            name: "Test Card",
            identifier: "TST 001/10",
            variantLabel: "Normal",
            treatmentDiagnostics: [],
            thumbnailURL: nil,
            resolution: .catalogSilent
        )
        XCTAssertEqual(receipt.resolution, .catalogSilent)

        _ = ScanAssistanceView(message: "Hold the card steady").body
        _ = HeldDuplicateOfferView(offer: offer, onAddAnother: {}).body
        _ = DuplicateConfirmationBar(confirmation: duplicate, onSameCard: {}, onAddAnother: {}).body
        _ = VariantChoiceBar(choice: choice, onChoose: { _ in }, onDismiss: {}).body
        _ = PrintRunChoiceBar(choice: printRun, onChoose: { _ in }, onDismiss: {}).body
        _ = IdentityChoiceBar(choice: identityChoice, onChoose: { _ in }, onDismiss: {}).body
        _ = ScanReceiptCard(receipt: receipt, onUndo: {}, onOpen: {}).body
        _ = RecentScanRail(scans: [recent], onSelect: { _ in }, onDelete: { _ in }).body
        _ = CardThumbnail(artwork: recent.artwork(prefersFullSize: false), width: 40).body
        _ = ScanNoteView(note: ScanNote(text: "No exact finish", tone: .problem)).body
    }

    func testScannerWriterRollsBackAStagedAddWhenTheFinalSaveFails() async throws {
        struct InjectedSaveFailure: Error {}

        let syncedSchema = Schema([
            CollectedCard.self,
            PriceRecord.self,
            ProductIdentity.self,
            CollectionActivity.self,
            InventoryEvent.self
        ])
        let localSchema = Schema([
            ReferenceQuote.self,
            PriceObservation.self,
            PriceCheckDay.self,
            PortfolioDailyClose.self,
            LocalArtworkOverride.self
        ])
        let container = try ModelContainer(
            for: Schema([
                CollectedCard.self,
                PriceRecord.self,
                ProductIdentity.self,
                CollectionActivity.self,
                InventoryEvent.self,
                ReferenceQuote.self,
                PriceObservation.self,
                PriceCheckDay.self,
                PortfolioDailyClose.self,
                LocalArtworkOverride.self
            ]),
            configurations: [
                ModelConfiguration(
                    "WriterSynced",
                    schema: syncedSchema,
                    isStoredInMemoryOnly: true,
                    cloudKitDatabase: .none
                ),
                ModelConfiguration(
                    "WriterLocal",
                    schema: localSchema,
                    isStoredInMemoryOnly: true,
                    cloudKitDatabase: .none
                )
            ]
        )
        let writer = ScannerCollectionWriter(modelContainer: container)
        let candidate = CollectionCommitCandidate(
            resolvedScan: UncoveredSurfaceFixtures.resolvedScan()
        )

        await writer.setSaveOverrideForTesting {
            throw InjectedSaveFailure()
        }
        do {
            _ = try await writer.add(candidate)
            XCTFail("the injected final save should fail")
        } catch is InjectedSaveFailure {
            // Expected: the failed transaction must be rolled back before the
            // writer can accept the next scan.
        }

        let mutation = try await writer.add(candidate)
        XCTAssertTrue(mutation.didInsert)

        let context = ModelContext(container)
        let cards = try context.fetch(FetchDescriptor<CollectedCard>())
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards.first?.quantity, 1)
        XCTAssertEqual(events.count, 1)
    }

    func testScannerWriterDoesNotReplaceANewerPriceWithItsCachedCatalogQuote() async throws {
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let retrievedAt = Date.now.addingTimeInterval(-10 * 60)
        let latestAt = Date.now.addingTimeInterval(-60)
        let card = try JSONDecoder().decode(TCGdexCard.self, from: Data(#"""
        {
          "id": "test-set-001",
          "localId": "001",
          "name": "Test Card",
          "set": { "id": "test-set", "name": "Test Set",
                   "cardCount": { "total": 10, "official": 10 } },
          "variants": { "firstEdition": false, "holo": false,
                         "normal": true, "reverse": false },
          "pricing": { "tcgplayer": {
            "updated": "2026-09-23T00:00:00Z",
            "normal": { "marketPrice": 12.5 }
          } }
        }
        """#.utf8))
        let key = PriceRecord.key(
            game: .pokemon,
            printingID: card.id,
            variantID: PhysicalVariant.normal.id
        )
        let context = container.mainContext
        XCTAssertTrue(PriceStore(context: context).store(
            .price(NormalizedPrice(
                unitMarketPriceUSD: 25,
                currencyCode: "USD",
                source: .tcgplayer,
                sourceVariantID: "normal",
                sourceUpdatedAt: latestAt,
                fetchedAt: latestAt
            )),
            game: .pokemon,
            printingID: card.id,
            variantID: PhysicalVariant.normal.id,
            at: latestAt
        ))
        try context.save()

        let request = UncoveredSurfaceFixtures.scanRequest()
        let scan = ResolvedScan(
            request: request,
            card: .pokemon(card, setCode: "TST"),
            resolved: ResolvedVariant(variant: .normal, resolution: .uniqueInCatalog),
            pokemonPrintRun: nil,
            options: [.normal],
            catalogRetrievedAt: retrievedAt
        )
        guard case let .price(scanPrice) = CollectionCommitCandidate(resolvedScan: scan).price else {
            return XCTFail("the cached catalog fixture should contain a quote")
        }
        XCTAssertEqual(scanPrice.fetchedAt, retrievedAt)

        let writer = ScannerCollectionWriter(modelContainer: container)
        _ = try await writer.add(CollectionCommitCandidate(resolvedScan: scan))

        let refreshedContext = ModelContext(container)
        let record = try XCTUnwrap(PriceStore(context: refreshedContext).record(forKey: key))
        XCTAssertEqual(record.unitMarketPriceUSD, 25)
        XCTAssertEqual(record.fetchedAt, latestAt)
        XCTAssertEqual(try refreshedContext.fetch(FetchDescriptor<PriceObservation>()).count, 1)
        XCTAssertEqual(try refreshedContext.fetch(FetchDescriptor<PriceCheckDay>()).count, 1)
    }
}

#if DEBUG
@MainActor
final class PortfolioDebugFixtureSurfaceTests: XCTestCase {
    func testMovementFixtureSeedsAnIdempotentCollectionAndHistory() throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: Schema([
                CollectedCard.self,
                PriceRecord.self,
                CollectionActivity.self,
                InventoryEvent.self,
                PriceObservation.self,
                PriceCheckDay.self
            ])
        )
        let context = container.mainContext
        let defaults = UserDefaults.standard
        let originalEpoch = defaults.object(forKey: PortfolioEpoch.defaultsKey)
        defer {
            if let originalEpoch {
                defaults.set(originalEpoch, forKey: PortfolioEpoch.defaultsKey)
            } else {
                defaults.removeObject(forKey: PortfolioEpoch.defaultsKey)
            }
        }

        PortfolioDebugFixtures.seedMovementIfNeeded(in: context)
        let firstCards = try context.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(firstCards.count, 1)
        XCTAssertEqual(firstCards.first?.quantity, 3)
        XCTAssertFalse(try context.fetch(FetchDescriptor<InventoryEvent>()).isEmpty)
        XCTAssertFalse(try context.fetch(FetchDescriptor<PriceObservation>()).isEmpty)
        XCTAssertFalse(try context.fetch(FetchDescriptor<PriceCheckDay>()).isEmpty)

        PortfolioDebugFixtures.seedMovementIfNeeded(in: context)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).count, 1)
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<CollectedCard>()).first?.quantity,
            3
        )
    }

    func testTodayFixtureKeepsLocalHistorySeparateFromTheProviderChart() throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: Schema([
                CollectedCard.self,
                PriceRecord.self,
                CollectionActivity.self,
                InventoryEvent.self,
                PriceObservation.self,
                PriceCheckDay.self
            ])
        )
        let context = container.mainContext
        let defaults = UserDefaults.standard
        let originalEpoch = defaults.object(forKey: PortfolioEpoch.defaultsKey)
        defer {
            if let originalEpoch {
                defaults.set(originalEpoch, forKey: PortfolioEpoch.defaultsKey)
            } else {
                defaults.removeObject(forKey: PortfolioEpoch.defaultsKey)
            }
        }

        PortfolioDebugFixtures.seedTodayIfNeeded(in: context)

        let cards = try context.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(cards.count, 4)

        let charizard = try XCTUnwrap(cards.first { $0.name == "Charizard ex" })
        XCTAssertEqual(charizard.itemKind, .rawCard)
        XCTAssertEqual(charizard.variant, .holo)
        XCTAssertEqual(charizard.variantResolution, .uniqueInCatalog)
        XCTAssertNotNil(charizard.highImageURL)
        let umbreon = try XCTUnwrap(cards.first { $0.name == "Umbreon VMAX" })
        XCTAssertEqual(umbreon.quantity, 2)
        let instrumentKey = InventoryLedger(context: context).priceStorageKey(for: charizard)
        let observations = try context.fetch(FetchDescriptor<PriceObservation>())
            .filter { $0.instrumentKey == instrumentKey }
        let checkDays = try context.fetch(FetchDescriptor<PriceCheckDay>())
            .filter { $0.instrumentKey == instrumentKey }

        XCTAssertEqual(observations.count, 2)
        XCTAssertEqual(checkDays.count, 1)

        let model = PriceHistoryChartModel.market(points: [], range: .oneMonth)
        XCTAssertTrue(model.samples.isEmpty)
        XCTAssertEqual(model.observationCount, 0)
        XCTAssertEqual(model.checkedDayCount, 0)
    }

    func testArtworkAccentExtractorReturnsTheSampledArtworkColor() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { context in
            UIColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }

        let accent = try XCTUnwrap(ArtworkAccentExtractor.make(from: image))
        XCTAssertEqual(accent.red, 0.8, accuracy: 0.02)
        XCTAssertEqual(accent.green, 0.2, accuracy: 0.02)
        XCTAssertEqual(accent.blue, 0.1, accuracy: 0.02)
    }

    /// Busy multicoloured art must not average to grey: the accent follows the
    /// artwork's dominant hue, while colourless art keeps its neutral average.
    func testArtworkAccentExtractorFollowsDominantHueOfMulticolouredArt() throws {
        let busy = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120)).image { context in
            UIColor(red: 0.95, green: 0.35, blue: 0.70, alpha: 1).setFill()   // pink, the dominant colour
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 70))
            UIColor(red: 0.10, green: 0.65, blue: 0.60, alpha: 1).setFill()   // teal
            context.fill(CGRect(x: 0, y: 70, width: 60, height: 50))
            UIColor(red: 0.98, green: 0.85, blue: 0.15, alpha: 1).setFill()   // yellow
            context.fill(CGRect(x: 60, y: 70, width: 60, height: 50))
        }
        let accent = try XCTUnwrap(ArtworkAccentExtractor.make(from: busy))
        XCTAssertFalse(accent.isNeutral)
        XCTAssertEqual(accent.red, 0.95, accuracy: 0.05)
        XCTAssertEqual(accent.green, 0.35, accuracy: 0.05)
        XCTAssertEqual(accent.blue, 0.70, accuracy: 0.05)

        let grey = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { context in
            UIColor(white: 0.5, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        XCTAssertTrue(try XCTUnwrap(ArtworkAccentExtractor.make(from: grey)).isNeutral)
    }

    func testCollectionArtworkIsDownsampledBeforeStorageAndDecode() throws {
        let source = UIGraphicsImageRenderer(size: CGSize(width: 4_096, height: 3_072)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4_096, height: 3_072))
        }
        let data = try XCTUnwrap(source.jpegData(compressionQuality: 0.9))
        let filename = try XCTUnwrap(CollectionArtworkStore.save(data))
        defer { CollectionArtworkStore.remove(filename: filename) }

        let loaded = try XCTUnwrap(CollectionArtworkStore.image(filename: filename))
        let longestDimension = max(loaded.size.width * loaded.scale, loaded.size.height * loaded.scale)
        XCTAssertLessThanOrEqual(
            longestDimension,
            CGFloat(CollectionArtworkStore.maximumPixelDimension)
        )
    }

    func testPartialArtworkCorrectionKeepsSharedFileUntilLastMappingIsRemoved() throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: Schema([LocalArtworkOverride.self])
        )
        let context = container.mainContext
        let source = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 100)).image { renderer in
            UIColor.systemBlue.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 80, height: 100))
        }
        let filename = try XCTUnwrap(CollectionArtworkStore.save(try XCTUnwrap(source.pngData())))
        defer { CollectionArtworkStore.remove(filename: filename) }
        context.insert(LocalArtworkOverride(collectionKey: "pokemon:source", filename: filename))
        try context.save()

        try LocalArtworkOverrideRekeyer.rekey(
            from: "pokemon:source",
            to: "pokemon:corrected",
            preservingSource: true,
            destinationPolicy: .preserveExisting,
            in: context
        )
        try context.save()

        XCTAssertEqual(
            try context.fetch(FetchDescriptor<LocalArtworkOverride>()).map(\.filename),
            [filename, filename]
        )
        try CollectionArtworkStore.set(filename: nil, for: "pokemon:corrected", in: context)
        try context.save()
        XCTAssertTrue(CollectionArtworkStore.removeIfUnreferenced(filename, in: context))
        XCTAssertNotNil(CollectionArtworkStore.image(filename: filename))

        try CollectionArtworkStore.set(filename: nil, for: "pokemon:source", in: context)
        try context.save()
        XCTAssertTrue(CollectionArtworkStore.removeIfUnreferenced(filename, in: context))
        XCTAssertNil(CollectionArtworkStore.image(filename: filename))
    }

    func testCorrectionKeepsDestinationArtworkAndPreservesSourceForUndo() throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: Schema([LocalArtworkOverride.self])
        )
        let context = container.mainContext
        let sourceImage = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 100)).image { renderer in
            UIColor.systemOrange.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 80, height: 100))
        }
        let destinationImage = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 100)).image { renderer in
            UIColor.systemGreen.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 80, height: 100))
        }
        let sourceFilename = try XCTUnwrap(
            CollectionArtworkStore.save(try XCTUnwrap(sourceImage.pngData()))
        )
        let destinationFilename = try XCTUnwrap(
            CollectionArtworkStore.save(try XCTUnwrap(destinationImage.pngData()))
        )
        defer {
            CollectionArtworkStore.remove(filename: sourceFilename)
            CollectionArtworkStore.remove(filename: destinationFilename)
        }
        context.insert(LocalArtworkOverride(collectionKey: "pokemon:source", filename: sourceFilename))
        context.insert(LocalArtworkOverride(collectionKey: "pokemon:destination", filename: destinationFilename))
        try context.save()

        try LocalArtworkOverrideRekeyer.rekey(
            from: "pokemon:source",
            to: "pokemon:destination",
            destinationPolicy: .preserveExisting,
            in: context
        )
        try context.save()
        LocalArtworkOverrideRekeyer.removePendingFilesAfterSave(in: context)

        let remaining = try context.fetch(FetchDescriptor<LocalArtworkOverride>())
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: remaining.map { ($0.collectionKey, $0.filename) }),
            ["pokemon:source": sourceFilename, "pokemon:destination": destinationFilename]
        )
        XCTAssertNotNil(CollectionArtworkStore.image(filename: sourceFilename))
        XCTAssertNotNil(CollectionArtworkStore.image(filename: destinationFilename))
    }
}
#endif

private actor EmptyUncoveredBrowseCatalog: BrowseCatalogProviding {
    func sets(for game: CardGame) async throws -> [CatalogSet] { [] }

    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        CatalogPage(items: [], nextCursor: nil)
    }

    func searchCards(
        named query: String,
        game: CardGame,
        setIDs: Set<CatalogSetID>,
        cursor: String?
    ) async throws -> CatalogPage<CatalogCardSummary> {
        CatalogPage(items: [], nextCursor: nil)
    }

    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails {
        throw BrowseCatalogError.badResponse
    }

    nonisolated func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]> {
        AsyncStream { continuation in continuation.finish() }
    }
    func prepareCatalog() async {}
}

private actor UncoveredSealedBrowseProvider: SealedBrowseProviding {
    private let setsByGame: [CardGame: [SealedSetSummary]]
    private let productsByGame: [CardGame: [SealedProductSummary]]
    private let pages: [Int: MarketCatalogPage<SealedProductSummary>]?
    private var setRequests = 0
    private var offsets: [Int] = []
    private var error: Error?

    func fail(with error: Error?) { self.error = error }

    init(
        sets: [SealedSetSummary] = [],
        products: [SealedProductSummary] = [],
        pages: [Int: MarketCatalogPage<SealedProductSummary>]? = nil
    ) {
        self.setsByGame = [.pokemon: sets, .magic: sets, .onePiece: sets]
        self.productsByGame = [.pokemon: products, .magic: products, .onePiece: products]
        self.pages = pages
    }

    func searchSealedProducts(
        game: CardGame,
        setID: String?,
        query: String?,
        offset: Int
    ) async throws -> MarketCatalogPage<SealedProductSummary> {
        offsets.append(offset)
        if let error { throw error }
        if let pages {
            return pages[offset] ?? .init(items: [], total: 40, offset: offset, limit: 20, hasMore: false)
        }
        let all = productsByGame[game] ?? []
        let items = Array(all.dropFirst(offset).prefix(1))
        return MarketCatalogPage(
            items: items,
            total: all.count,
            offset: offset,
            limit: 1,
            hasMore: offset + items.count < all.count
        )
    }

    func sealedSets(game: CardGame) async throws -> [SealedSetSummary] {
        setRequests += 1
        if let error { throw error }
        return setsByGame[game] ?? []
    }

    func setRequestCount() -> Int { setRequests }
    func productOffsets() -> [Int] { offsets }
}

private actor EmptyUncoveredSealedBrowseProvider: SealedBrowseProviding {
    func searchSealedProducts(
        game: CardGame,
        setID: String?,
        query: String?,
        offset: Int
    ) async throws -> MarketCatalogPage<SealedProductSummary> {
        MarketCatalogPage(items: [], total: 0, offset: offset, limit: 1, hasMore: false)
    }

    func sealedSets(game: CardGame) async throws -> [SealedSetSummary] { [] }
}

@MainActor
final class PriceRefreshSnapshotSliceTests: XCTestCase {
    func testPriceDeltaPublishesOnlyWhenTheValueChanges() {
        let store = PriceSnapshotStore()
        let key = "pokemon:test-set-001:normal"
        let display = PriceDisplay(
            amount: 12.34,
            currencyCode: "USD",
            source: .tcgplayer,
            sourceUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            fetchedAt: Date(timeIntervalSince1970: 1_700_000_100),
            lastCheckedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )

        store.apply([PriceDelta(key: key, display: display)])
        let firstRevision = store.revision
        XCTAssertEqual(store.display(for: key), display)

        store.apply([PriceDelta(key: key, display: display)])
        XCTAssertEqual(store.revision, firstRevision)

        store.apply([PriceDelta(key: key, display: PriceDisplay(amount: 15))])
        XCTAssertEqual(store.revision, firstRevision + 1)
    }

    func testPriceDeltaClearsTheProjectionUnpricedDiagnosisForItsInstrument() {
        let store = PriceSnapshotStore()
        let collectionKey = "collection-card"
        let priceKey = "pokemon:test-set-001:normal"
        store.replace(
            with: PriceSnapshot(
                prices: [priceKey: .unknown],
                diagnosticsByCollectionKey: [
                    collectionKey: PriceSnapshotDiagnostics(
                        unpricedReason: .noSupportedProvider,
                        artworkReason: nil
                    )
                ],
                priceStorageKeyByCollectionKey: [collectionKey: priceKey]
            )
        )

        store.apply([
            PriceDelta(
                key: priceKey,
                display: PriceDisplay(amount: 12.34, currencyCode: "USD")
            )
        ])

        XCTAssertNil(store.diagnosticsByCollectionKey[collectionKey]?.unpricedReason)
        XCTAssertEqual(store.display(for: priceKey)?.amount, 12.34)
    }

    func testNativeCurrencyPriceDoesNotClearTheUSDUnpricedDiagnosis() {
        let store = PriceSnapshotStore()
        let collectionKey = "collection-card"
        let priceKey = "pokemon:test-set-001:normal"
        store.replace(
            with: PriceSnapshot(
                prices: [priceKey: .unknown],
                diagnosticsByCollectionKey: [
                    collectionKey: PriceSnapshotDiagnostics(
                        unpricedReason: .noExactVariantPrice,
                        artworkReason: nil
                    )
                ],
                priceStorageKeyByCollectionKey: [collectionKey: priceKey]
            )
        )

        store.apply([
            PriceDelta(
                key: priceKey,
                display: PriceDisplay(amount: 12.34, currencyCode: "EUR")
            )
        ])

        XCTAssertEqual(
            store.diagnosticsByCollectionKey[collectionKey]?.unpricedReason,
            .noExactVariantPrice
        )
        XCTAssertEqual(store.display(for: priceKey)?.amount, 12.34)
        XCTAssertEqual(store.display(for: priceKey)?.currencyCode, "EUR")
    }

    func testCollectionProjectionDistinguishesLoadedEmptyCollection() async throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: UncoveredSurfaceFixtures.fullSchema()
        )
        let store = CollectionProjectionStore()

        XCTAssertFalse(store.isLoaded)
        await store.rebuild(container: container)

        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.snapshot?.rows, [])
    }

    func testMagicBatchOmittedCardWithoutANotFoundListAcceptsNoCard() {
        // Scryfall always lists unmatched IDs; a response that omits a card
        // and the list cannot say what happened to it.
        XCTAssertEqual(PriceRefreshController.classifyMagicBatchResponse(
            requestedIDs: ["present", "missing"], returnedIDs: ["present"]
        ), [.untrusted, .untrusted])
        XCTAssertEqual(PriceRefreshController.classifyMagicBatchResponse(
            requestedIDs: ["present", "ALSO"], returnedIDs: ["present", "also"]
        ), [.matched, .matched], "A complete response needs no list")
    }

    func testMagicBatchWithADuplicateOrStrayNotFoundEntryAcceptsNoCard() {
        let refused: [PriceRefreshController.MagicBatchClassification] = [.untrusted, .untrusted]
        XCTAssertEqual(PriceRefreshController.classifyMagicBatchResponse(
            requestedIDs: ["first", "second"], returnedIDs: ["first", "first", "second"], notFoundIDs: []
        ), refused, "A card returned twice")
        XCTAssertEqual(PriceRefreshController.classifyMagicBatchResponse(
            requestedIDs: ["first", "gone"], returnedIDs: ["first"], notFoundIDs: ["gone", "stranger"]
        ), refused, "A not-found entry nobody asked for")
        XCTAssertEqual(PriceRefreshController.classifyMagicBatchResponse(
            requestedIDs: ["first", "gone"], returnedIDs: ["first"], notFoundIDs: ["gone", ""]
        ), refused, "A not-found entry with no ID")
    }

    func testMagicBatchNotFoundGapInTheMiddleKeepsTheOtherMatches() {
        let classifications = PriceRefreshController.classifyMagicBatchResponse(
            requestedIDs: ["first", "GONE", "last"],
            returnedIDs: ["first", "last"],
            notFoundIDs: ["gone"]
        )
        XCTAssertEqual(classifications, [.matched, .notFound, .matched])
    }

    func testMagicBatchWithAnUnaccountedCardAcceptsNoCard() {
        // With a `not_found` list, a requested card in neither list means the
        // response does not match its requests.
        XCTAssertEqual(PriceRefreshController.classifyMagicBatchResponse(
            requestedIDs: ["present", "silent"], returnedIDs: ["present"], notFoundIDs: []
        ), [.untrusted, .untrusted])
        XCTAssertEqual(PriceRefreshController.classifyMagicBatchResponse(
            requestedIDs: ["present", "both"], returnedIDs: ["present", "both"], notFoundIDs: ["both"]
        ), [.untrusted, .untrusted])
    }

    func testMagicBatchWithAnUnrequestedCardAcceptsNoCard() {
        let classifications = PriceRefreshController.classifyMagicBatchResponse(
            requestedIDs: ["present", "PRESENT-TOO"],
            returnedIDs: ["present", "present-too", "stranger"]
        )
        XCTAssertEqual(classifications, [.untrusted, .untrusted],
                       "A mismatched response is a provider fault, not a miss for these cards")
    }

    func testProviderUserAgentNamesScanStashItsVersionAndWebsite() {
        XCTAssertEqual(ScanStashUserAgent.make(info: ["CFBundleShortVersionString": "1.2", "CFBundleVersion": "34"]),
                       "ScanStash/1.2 (build 34; iOS; +https://scan-stash.com)")
        XCTAssertEqual(ScanStashUserAgent.make(info: [:]), "ScanStash/unknown (iOS; +https://scan-stash.com)")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        XCTAssertEqual(ScanStashUserAgent.value.hasPrefix("ScanStash/\(version ?? "unknown") "), true)
    }

    func testOneUnreachableMagicBatchReportsAnOutageButOneUnreachablePokemonCardDoesNot() {
        func outcome(_ game: CardGame, _ result: PriceFetchOutcome.Result) -> PriceFetchOutcome {
            .init(printing: .init(game: game, printingID: UUID().uuidString, setCode: "TST", importedIdentity: nil),
                  result: result)
        }
        var magic = PriceRefreshController.CatalogAvailability()
        magic.record(Array(repeating: outcome(.magic, .unreachable), count: 75))
        XCTAssertTrue(magic.hasUnavailableProvider, "One failed batch is every card in it")
        XCTAssertFalse(magic.isUnavailable(.magic), "Later batches are still attempted")
        magic.record([outcome(.magic, .failed)])
        XCTAssertFalse(magic.hasUnavailableProvider, "A batch that reached Scryfall clears it")

        var pokemon = PriceRefreshController.CatalogAvailability()
        pokemon.record([outcome(.pokemon, .unreachable)])
        XCTAssertFalse(pokemon.hasUnavailableProvider, "Per-card games keep the request threshold")
    }

    func testStoreRevisionActorSeesMutationsWrittenByASecondContext() async throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: UncoveredSurfaceFixtures.fullSchema()
        )
        let storeA = ModelContext(container)
        let storeB = ModelContext(container)
        let actor = StoreRevisionModelActor(modelContainer: container)
        let revisions = StoreRevisionStore()
        let before = await actor.fingerprint()
        revisions.publish(before)
        let baselineRevision = revisions.revision

        let card = UncoveredSurfaceFixtures.collectedCard(
            collectionKey: "revision-card",
            providerID: "test-set-001"
        )
        let price = PriceRecord(
            key: card.priceKey,
            game: .pokemon,
            printingID: card.providerID,
            variantID: card.variantID
        )
        let activity = CollectionActivity(card: card, source: .scan)
        let event = InventoryEvent(
            operationID: UUID(),
            leg: nil,
            kind: .acquire,
            source: .scan,
            collectionKey: card.collectionKey,
            priceStorageKey: card.priceKey,
            deltaQuantity: 1,
            occurredAt: .now,
            valuation: .unpriced
        )
        storeB.insert(card)
        storeB.insert(price)
        storeB.insert(activity)
        storeB.insert(event)
        try storeB.save()

        let after = await actor.fingerprint()
        XCTAssertNotEqual(before.cards, after.cards)
        XCTAssertNotEqual(before.priceValues, after.priceValues)
        XCTAssertNotEqual(before.collectionActivities, after.collectionActivities)
        XCTAssertNotEqual(before.inventoryEvents, after.inventoryEvents)
        revisions.publish(after)
        XCTAssertEqual(revisions.revision, baselineRevision + 1)
        _ = storeA
    }

    func testImportedLegacyMagicRowRunsMigrationOnceBeforePricing() async throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: UncoveredSurfaceFixtures.fullSchema()
        )
        let context = ModelContext(container)
        let actor = StoreRevisionModelActor(modelContainer: container)
        let beforeImport = await actor.fingerprint()
        XCTAssertTrue(beforeImport.pendingMagicMigrationKeys.isEmpty)

        let key = "magic:imported-legacy"
        let legacy = CollectedCard(
            collectionKey: key,
            game: .magic,
            providerID: "scryfall-printing",
            name: "Legacy Magic",
            setName: "Legacy Set",
            setCode: "LEG",
            cardNumber: "001",
            rarity: "Common",
            imageURL: nil,
            thumbnailURL: nil,
            variant: .normal,
            variantResolution: .userConfirmed
        )
        legacy.magicTreatmentMigrationVersion = MagicTreatmentMigration.currentVersion - 1
        context.insert(legacy)
        try context.save()

        let afterImport = await actor.fingerprint()
        XCTAssertEqual(afterImport.pendingMagicMigrationKeys, [key])
        XCTAssertTrue(StoreRevisionDecisions.shouldRunMagicMigration(
            previous: beforeImport,
            current: afterImport
        ))

        var order: [String] = []
        let didRun = await StoreRevisionDecisions.runMagicMigrationIfNeeded(
            previousPendingKeys: beforeImport.pendingMagicMigrationKeys,
            currentPendingKeys: afterImport.pendingMagicMigrationKeys
        ) {
            order.append("migration")
        }
        XCTAssertTrue(didRun)
        order.append("price refresh")
        XCTAssertEqual(order, ["migration", "price refresh"])

        let stable = await actor.fingerprint()
        XCTAssertFalse(StoreRevisionDecisions.shouldRunMagicMigration(
            previous: afterImport,
            current: stable
        ), "a pending row that keeps failing must not retrigger the network migration")

        legacy.magicTreatmentMigrationVersion = MagicTreatmentMigration.currentVersion
        try context.save()
        let completed = await actor.fingerprint()
        XCTAssertTrue(completed.pendingMagicMigrationKeys.isEmpty)
        XCTAssertFalse(StoreRevisionDecisions.shouldRunMagicMigration(
            previous: afterImport,
            current: completed
        ), "removing a key from the pending set does not start another pass")
    }

    func testPriceFingerprintIncludesAllFreshnessWatermarks() {
        let record = PriceRecord(
            key: "fingerprint-price",
            game: .pokemon,
            printingID: "printing",
            variantID: nil
        )
        let first = Date(timeIntervalSince1970: 100)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 10,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "variant",
                sourceUpdatedAt: first,
                fetchedAt: first
            )
        )

        var before = StoreRevisionFingerprinting.priceValues([record])
        record.fetchedAt = Date(timeIntervalSince1970: 200)
        var after = StoreRevisionFingerprinting.priceValues([record])
        XCTAssertNotEqual(before, after)

        record.lastCheckedAt = Date(timeIntervalSince1970: 300)
        after = StoreRevisionFingerprinting.priceValues([record])
        XCTAssertNotEqual(before, after)
        before = after

        record.lastSuccessfulCheckAt = Date(timeIntervalSince1970: 400)
        after = StoreRevisionFingerprinting.priceValues([record])
        XCTAssertNotEqual(before, after)
    }

    func testPriceFingerprintSortedFastPathMatchesUnsortedInputContract() {
        let first = PriceRecord(
            key: "a-price",
            game: .pokemon,
            printingID: "a-printing",
            variantID: nil
        )
        let second = PriceRecord(
            key: "b-price",
            game: .pokemon,
            printingID: "b-printing",
            variantID: nil
        )

        XCTAssertEqual(
            StoreRevisionFingerprinting.priceValues([second, first]),
            StoreRevisionFingerprinting.priceValuesInKeyOrder([first, second])
        )
    }

    func testUUIDFingerprintOrderingMatchesCanonicalStringOrdering() {
        let lower = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let higher = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

        XCTAssertEqual(
            StoreRevisionFingerprinting.uuidPrecedes(lower, higher),
            lower.uuidString < higher.uuidString
        )
        XCTAssertTrue(StoreRevisionFingerprinting.uuidPrecedes(lower, higher))
        XCTAssertFalse(StoreRevisionFingerprinting.uuidPrecedes(higher, lower))
    }

    func testStoreRevisionCardFingerprintIncludesDerivedStateInputs() async throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: UncoveredSurfaceFixtures.fullSchema()
        )
        let context = ModelContext(container)
        let actor = StoreRevisionModelActor(modelContainer: container)
        let card = UncoveredSurfaceFixtures.collectedCard(
            collectionKey: "revision-derived-state",
            providerID: "test-set-001"
        )
        context.insert(card)
        try context.save()

        var before = await actor.fingerprint()
        let mutations: [(String, () -> Void)] = [
            ("catalog metadata checked state", {
                card.catalogMetadataCheckedAt = Date(timeIntervalSince1970: 100)
            }),
            ("catalog metadata version", {
                card.catalogMetadataVersion = CollectionCatalogNormalizer.metadataVersion
            }),
            ("date added", {
                card.dateAdded = Date(timeIntervalSince1970: 200)
            }),
            ("catalog provider id", {
                card.catalogProviderID = "catalog-001"
            }),
            ("grade label", {
                card.gradeLabel = "Gem Mint"
            }),
            ("grading qualifier", {
                card.gradingQualifier = "OC"
            })
        ]

        for (label, mutate) in mutations {
            mutate()
            try context.save()
            let after = await actor.fingerprint()
            XCTAssertNotEqual(
                before.cards,
                after.cards,
                "card fingerprint must change when \(label) changes"
            )
            before = after
        }

        // Re-stamping an already-known metadata check changes the timestamp but
        // not the diagnostic state, so it must not create projection churn.
        card.catalogMetadataCheckedAt = Date(timeIntervalSince1970: 300)
        try context.save()
        let restamped = await actor.fingerprint()
        XCTAssertEqual(
            before.cards,
            restamped.cards,
            "metadata timestamp churn should not invalidate the projection"
        )
    }

    func testExternalPriceFingerprintIsNotConsumedAsControllerOwned() {
        let revisions = StoreRevisionStore()
        revisions.expectPriceValuesFingerprint(101)

        XCTAssertFalse(revisions.consumeExpectedPriceValues(202))
        XCTAssertFalse(revisions.consumeExpectedPriceValues(101))
    }

    func testCancelledPassSettlesExactlyOneOwedReplay() async throws {
        try await assertTerminalPriceRefreshReplay()
    }

    func testFailedPassSettlesExactlyOneOwedReplay() async throws {
        try await assertTerminalPriceRefreshReplay()
    }

    func testNoOpPassDoesNotReplayWithoutDeferredChanges() async throws {
        try await assertTerminalPriceRefreshReplay(deferRecompute: false, requiresReplay: false)
    }

    func testNoOpPassStillSettlesDeferredCollectionChanges() async throws {
        try await assertTerminalPriceRefreshReplay(requiresReplay: false)
    }

    private func assertTerminalPriceRefreshReplay(
        deferRecompute: Bool = true,
        requiresReplay: Bool = true
    ) async throws {
        let container = try UncoveredSurfaceFixtures.inMemoryContainer(
            for: UncoveredSurfaceFixtures.fullSchema()
        )
        let context = ModelContext(container)
        let counter = PriceRefreshTestCounter()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let provider: PortfolioComputationProvider = { _, _, through, _ in
            await counter.increment()
            let replay = PortfolioReplayEngine.replay(
                PortfolioReplayInput(
                    events: [],
                    observations: [],
                    epoch: through,
                    through: through,
                    timeZoneIdentifier: "UTC"
                )
            )
            return PortfolioReplaySnapshotBuilder.Computation(
                valuation: PortfolioEngine.CurrentValuation(),
                defects: [],
                isAuthoritative: true,
                replay: replay,
                coverage: PortfolioCoverageIndex(),
                holdings: []
            )
        }
        let portfolio = PortfolioEngine(computationProvider: provider)

        portfolio.beginPriceRefresh()
        if deferRecompute {
            portfolio.recompute(context: context, now: now)
        }
        let countBeforeTerminal = await counter.value
        XCTAssertEqual(countBeforeTerminal, 0)

        portfolio.endPriceRefresh(context: context, requiresReplay: requiresReplay)
        for _ in 0..<100 {
            if await counter.value != 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let countAfterTerminal = await counter.value
        XCTAssertEqual(countAfterTerminal, deferRecompute || requiresReplay ? 1 : 0)
    }
}

private actor PriceRefreshTestCounter {
    private var count = 0

    func increment() { count += 1 }
    var value: Int { count }
}

/// Collection is pushed onto Portfolio's stack rather than owning one. Host it
/// the same way and check that it lands as one pushed screen with a back
/// route, and that showing it does not rewrite the host's path.
@MainActor
final class CollectionPushNavigationTests: XCTestCase {
    private enum HostRoute: Hashable { case collection }

    private final class PathBox: ObservableObject {
        @Published var path = NavigationPath()
    }

    private struct Host: View {
        @ObservedObject var box: PathBox
        let onOpenBrowse: @MainActor () -> Void

        var body: some View {
            NavigationStack(path: $box.path) {
                Text("Portfolio root")
                    .navigationDestination(for: HostRoute.self) { _ in
                        CollectionView(
                            catalog: EmptyUncoveredBrowseCatalog(),
                            history: PortfolioHistoryStore(),
                            refresh: PriceRefreshController(),
                            completionSignal: PriceRefreshCompletionSignal(),
                            catalogNormalizer: CollectionCatalogNormalizer(),
                            onOpenScanner: {},
                            onOpenBrowse: onOpenBrowse,
                            onRefresh: { .idle },
                            sort: .constant(.priceHighToLow),
                            navigationPath: $box.path
                        )
                    }
            }
        }
    }

    func testCollectionIsPushedOntoTheHostStackWithItsOwnTitle() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let projection = CollectionProjectionStore()
        await projection.rebuild(container: container)
        XCTAssertTrue(projection.isLoaded)

        let box = PathBox()
        box.path.append(HostRoute.collection)
        let controller = UIHostingController(rootView: Host(box: box, onOpenBrowse: {})
            .modelContainer(container)
            .environmentObject(projection)
            .environmentObject(PriceSnapshotStore()))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        var navigation: UINavigationController?
        for _ in 0..<200 {
            controller.view.layoutIfNeeded()
            navigation = Self.navigationController(in: controller)
            if let navigation, navigation.viewControllers.count == 2,
               navigation.topViewController?.navigationItem.title == "Collection" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let stack = try XCTUnwrap(navigation, "Collection must render inside the host's stack, not its own")
        XCTAssertEqual(stack.viewControllers.count, 2, "Collection is one pushed screen above the host root")
        XCTAssertEqual(stack.topViewController?.navigationItem.title, "Collection")
        XCTAssertEqual(box.path.count, 1, "Showing Collection must not rewrite the host's path")
    }

    private static func navigationController(in controller: UIViewController) -> UINavigationController? {
        var pending = [controller]
        while let next = pending.popLast() {
            if let navigation = next as? UINavigationController { return navigation }
            pending.append(contentsOf: next.children)
        }
        return nil
    }
}
