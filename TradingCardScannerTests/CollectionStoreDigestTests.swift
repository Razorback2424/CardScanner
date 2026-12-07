import SwiftData
import XCTest
@testable import TradingCardScanner

@MainActor
final class CollectionStoreDigestTests: XCTestCase {
    func testPriceEvidenceIncludesValuedAndStaleValuedSelectedRecords() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        try seed(context, reversed: false)
        let cards = try context.fetch(FetchDescriptor<CollectedCard>())
        let records = try context.fetch(FetchDescriptor<PriceRecord>())
        let date = Date.now.addingTimeInterval(-172800)
        for record in records {
            record.sourceUpdatedAt = record.game == CardGame.magic.rawValue ? .now : date
            record.fetchedAt = record.sourceUpdatedAt
            record.lastCheckedAt = .now
        }
        try context.save()
        let text = try await CollectionCSV.exportIsolated(from: container, kind: .priceEvidence).text
        XCTAssertEqual(text, CollectionCSV.exportPriceEvidence(cards, priceRecords: records).text)
        XCTAssertTrue(text.contains("selected_price_key"))
        XCTAssertTrue(text.contains("retained_quote_fetched_at"))
        XCTAssertTrue(text.contains("retained_quote_updated_at"))
        for card in cards {
            XCTAssertTrue(text.contains(card.name))
            XCTAssertTrue(text.contains(card.priceKey))
        }
        XCTAssertTrue(text.contains(ISO8601DateFormatter().string(from: date)))
        let original = try XCTUnwrap(cards.first { $0.cardGame == .pokemon })
        let imported = CollectedCard(collectionKey: "pokemon:csv:evidence:normal", game: .pokemon,
            providerID: "csv:evidence", name: "Imported evidence", setName: original.setName,
            setCode: original.setCode, cardNumber: original.cardNumber, rarity: nil, imageURL: nil,
            thumbnailURL: nil, variant: .normal, variantResolution: .userConfirmed)
        imported.catalogProviderID = original.providerID
        context.insert(imported)
        try context.save()
        let aliases = CollectionCSV.exportPriceEvidence([imported], priceRecords: records).text
        XCTAssertTrue(aliases.split(separator: "\n").last?.hasSuffix(original.priceKey) == true)
        XCTAssertFalse(aliases.contains(imported.priceKey))
    }

    func testYuGiOhRollbackCheckCountsOwnedPrintingsOutsideTheBundledSeed() async throws {
        let seedIDs = try YuGiOhBundledLaunch.seedPrintingIDs()
        XCTAssertGreaterThan(seedIDs.count, 40_000)
        let inSeed = try XCTUnwrap(seedIDs.first).uuidString.lowercased()
        let addedLater = "0f0f0f0f-0000-4000-8000-000000000001"
        XCTAssertFalse(seedIDs.contains(try XCTUnwrap(UUID(uuidString: addedLater))))

        let container = try makeContainer()
        let context = container.mainContext
        func row(_ id: String, variant: String) -> CollectedCard {
            CollectedCard(collectionKey: "\(CardGame.yuGiOh.rawValue):\(id)#\(variant)", game: .yuGiOh,
                providerID: id, name: "Fixture", setName: "Fixture", setCode: "FIX", cardNumber: "FIX-EN001",
                rarity: "Common", imageURL: nil, thumbnailURL: nil, variant: .normal, variantResolution: .userConfirmed)
        }
        context.insert(row(inSeed, variant: "unlimited"))
        context.insert(row(inSeed, variant: "first"))
        try context.save()

        let safe = try await YuGiOhRollbackCompatibility.evaluate(container: container)
        XCTAssertEqual(safe, YuGiOhRollbackCompatibility(ownedPrintingIDs: [inSeed], seedPrintingIDs: seedIDs))
        XCTAssertEqual(safe.ownedPrintingCount, 1)
        XCTAssertTrue(safe.revertIsSafe)

        context.insert(row(addedLater, variant: "unlimited"))
        try context.save()
        let unsafe = try await YuGiOhRollbackCompatibility.evaluate(container: container)
        XCTAssertEqual(unsafe.ownedPrintingCount, 2)
        XCTAssertEqual(unsafe.outsideBundledSeedCount, 1)
        XCTAssertFalse(unsafe.revertIsSafe)

        let json = String(decoding: try JSONEncoder().encode(unsafe), as: UTF8.self)
        XCTAssertFalse(json.contains(addedLater), "Counts only; printing IDs stay on the device")
    }

    func testYuGiOhRollbackCheckCountsGradedCardsByTheirUnderlyingPrinting() async throws {
        let seedIDs = try YuGiOhBundledLaunch.seedPrintingIDs()
        let inSeed = try XCTUnwrap(seedIDs.first).uuidString.lowercased()
        let addedLater = "0f0f0f0f-0000-4000-8000-000000000002"
        let container = try makeContainer()
        let context = container.mainContext
        func graded(_ key: String, printing: String?) -> CollectedCard {
            let card = CollectedCard(collectionKey: key, game: .yuGiOh, providerID: key, name: "Fixture",
                setName: "Fixture", setCode: "FIX", cardNumber: "FIX-EN001", rarity: "Common",
                imageURL: nil, thumbnailURL: nil, variant: .normal, variantResolution: .userConfirmed)
            card.itemKindRaw = CollectionItemKind.gradedCard.rawValue
            card.catalogProviderID = printing
            return card
        }

        context.insert(graded("graded:yugioh:\(inSeed):g:psa-10", printing: inSeed))
        try context.save()
        let safe = try await YuGiOhRollbackCompatibility.evaluate(container: container)
        XCTAssertEqual(safe.ownedPrintingCount, 1)
        XCTAssertEqual(safe.unverifiableRowCount, 0)
        XCTAssertEqual(safe.revertIsSafe, true)

        context.insert(graded("graded:yugioh:\(addedLater):g:cgc-9", printing: addedLater))
        try context.save()
        let outside = try await YuGiOhRollbackCompatibility.evaluate(container: container)
        XCTAssertEqual(outside.outsideBundledSeedCount, 1)
        XCTAssertEqual(outside.revertIsSafe, false)

        // A graded row with no underlying printing cannot be checked, so the revert is not safe.
        let legacy = try makeContainer()
        legacy.mainContext.insert(graded("graded:yugioh:legacy:g:bgs-9.5", printing: nil))
        try legacy.mainContext.save()
        let unknown = try await YuGiOhRollbackCompatibility.evaluate(container: legacy)
        XCTAssertEqual(unknown.ownedPrintingCount, 0)
        XCTAssertEqual(unknown.unverifiableRowCount, 1)
        XCTAssertEqual(unknown.revertIsSafe, false)

        // A raw row whose ID is not a printing UUID is unverifiable too.
        XCTAssertFalse(YuGiOhRollbackCompatibility(ownedPrintingIDs: ["not-a-uuid"], seedPrintingIDs: seedIDs).revertIsSafe)
    }

    private let storeID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    private let fixedDate = Date(timeIntervalSinceReferenceDate: 1234)

    private func makeContainer() throws -> ModelContainer {
        try ProductionRowFixtures.makeContainer()
    }

    private func seed(_ context: ModelContext, reversed: Bool) throws {
        let cardA = CollectedCard(
            collectionKey: "pokemon:sv08.5:074:normal",
            game: .pokemon,
            providerID: "sv08.5-074",
            name: "Eevee",
            setName: "Prismatic Evolutions",
            setCode: "PRE",
            cardNumber: "074",
            rarity: "Illustration Rare",
            imageURL: "https://example.invalid/eevee",
            thumbnailURL: nil,
            variant: .normal,
            variantResolution: .uniqueInCatalog,
            quantity: 2,
            dateAdded: fixedDate
        )
        cardA.catalogProviderID = "sv08.5-074"
        cardA.tcgplayerSKUID = "sku-private"
        cardA.certificationNumber = "cert-private"

        let cardB = CollectedCard(
            collectionKey: "magic:neo:001:foil",
            game: .magic,
            providerID: "neo-001",
            name: "Forest",
            setName: "Kamigawa",
            setCode: "NEO",
            cardNumber: "001",
            rarity: "Common",
            imageURL: nil,
            thumbnailURL: nil,
            variant: .foil,
            variantResolution: .userConfirmed,
            quantity: 1,
            dateAdded: fixedDate
        )

        let priceA = PriceRecord(
            key: "pokemon:sv08.5-074:normal",
            game: .pokemon,
            printingID: "sv08.5-074",
            variantID: PhysicalVariant.normal.id
        )
        priceA.unitMarketPriceUSD = 12.34
        priceA.fetchedAt = fixedDate
        priceA.currencyCode = "USD"

        let priceB = PriceRecord(
            key: "magic:neo-001:foil",
            game: .magic,
            printingID: "neo-001",
            variantID: PhysicalVariant.foil.id
        )
        priceB.unitMarketPriceUSD = 3.21
        priceB.fetchedAt = fixedDate

        let product = ProductIdentity(
            key: priceA.key,
            vendor: .justTCG,
            vendorCardID: "vendor-card",
            vendorVariantID: "vendor-variant",
            resolvedAt: fixedDate
        )

        let activity = CollectionActivity(
            card: cardA,
            source: .scan,
            quantity: 2,
            occurredAt: fixedDate,
            ledgerOperationIDs: [UUID(uuidString: "22222222-2222-2222-2222-222222222222")!]
        )
        activity.id = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        activity.backfillAnchorCard = cardA

        let event = InventoryEvent(
            operationID: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            leg: nil,
            kind: .acquire,
            source: .scan,
            collectionKey: cardA.collectionKey,
            priceStorageKey: priceA.key,
            deltaQuantity: 2,
            occurredAt: fixedDate,
            recordedAt: fixedDate,
            valuation: .unpriced
        )
        event.eventID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!

        let rows: [any PersistentModel] = reversed
            ? [event, activity, product, priceB, priceA, cardB, cardA]
            : [cardA, cardB, priceA, priceB, product, activity, event]
        for row in rows { context.insert(row) }
        try context.save()
    }

    func testLogicalRowsInsertedInDifferentOrdersHaveTheSameDigest() throws {
        let first = try makeContainer()
        try seed(first.mainContext, reversed: false)
        let second = try makeContainer()
        try seed(second.mainContext, reversed: true)

        XCTAssertEqual(
            try CollectionStoreDigester.make(in: first.mainContext, storeID: storeID),
            try CollectionStoreDigester.make(in: second.mainContext, storeID: storeID)
        )
    }

    func testIsolatedDigestMatchesSavedMaterialRows() async throws {
        let container = try makeContainer()
        try seed(container.mainContext, reversed: true)
        let expected = try CollectionStoreDigester.make(in: container.mainContext, storeID: storeID)
        let actual = try await CollectionStoreDigester.makeIsolated(from: container, storeID: storeID)
        XCTAssertEqual(actual, expected)
    }

    func testPersonalTransactionEvidenceChangesDigestWithoutChangingOwnership() throws {
        let container = try makeContainer()
        let context = container.mainContext
        try seed(context, reversed: false)
        let activity = try XCTUnwrap(context.fetch(FetchDescriptor<CollectionActivity>()).first)
        var previous = try CollectionStoreDigester.make(in: context, storeID: storeID)
        for update in [
            { activity.dispositionKindRaw = CollectionDispositionKind.sold.rawValue },
            { activity.saleTotalUSDTenThousandths = 123_400 },
            { activity.dispositionNote = "Synthetic sale note" }
        ] {
            update()
            try context.save()
            let next = try CollectionStoreDigester.make(in: context, storeID: storeID)
            XCTAssertNotEqual(next, previous)
            XCTAssertEqual(next.totalQuantity, previous.totalQuantity)
            previous = next
        }
    }

    func testNonfiniteMaterialValueRejectsDigest() throws {
        let container = try makeContainer()
        try seed(container.mainContext, reversed: false)
        let record = try XCTUnwrap(container.mainContext.fetch(FetchDescriptor<PriceRecord>()).first)
        record.unitMarketPriceUSD = .infinity
        XCTAssertThrowsError(try CollectionStoreDigester.make(in: container.mainContext, storeID: storeID)) {
            XCTAssertEqual($0 as? CollectionStoreDigestError, .encodingFailed)
        }
    }

    func testIsolatedDiagnosticCSVExportsMatchSavedRowsAndArtworkOverrides() async throws {
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let context = container.mainContext
        try seed(context, reversed: true)
        let cards = try context.fetch(FetchDescriptor<CollectedCard>())
        let records = try context.fetch(FetchDescriptor<PriceRecord>())
        let missingArtworkCard = try XCTUnwrap(cards.first { $0.imageURL == nil })
        context.insert(LocalArtworkOverride(collectionKey: missingArtworkCard.collectionKey, filename: "fixture.jpg"))
        // Exercise an unpriced row as well as a priced row.
        try XCTUnwrap(records.first).unitMarketPriceUSD = nil
        try context.save()

        let timing = CSVExportTiming(kind: "unpriced")
        let unpriced = try await CollectionCSV.exportIsolated(from: container, kind: .unpriced, timing: timing)
        XCTAssertEqual(unpriced.exportTiming?.operationID, timing.operationID)
        XCTAssertEqual(unpriced.text, CollectionCSV.exportUnpriced(cards, priceRecords: records).text)
        let artwork = try await CollectionCSV.exportIsolated(from: container, kind: .missingArtwork)
        XCTAssertEqual(artwork.text, CollectionCSV.exportMissingArtwork(
            cards, priceRecords: records, localArtworkKeys: [missingArtworkCard.collectionKey]
        ).text)
        XCTAssertFalse(artwork.text.contains(missingArtworkCard.name))
    }

    func testEveryMaterialCategoryChangesTheDigest() throws {
        let container = try makeContainer()
        try seed(container.mainContext, reversed: false)
        let baseline = try CollectionStoreDigester.make(in: container.mainContext, storeID: storeID)

        let card = try XCTUnwrap(
            container.mainContext.fetch(FetchDescriptor<CollectedCard>()).first
        )
        card.quantity += 1
        try container.mainContext.save()
        let quantityChanged = try CollectionStoreDigester.make(in: container.mainContext, storeID: storeID)
        XCTAssertNotEqual(quantityChanged.materialSHA256, baseline.materialSHA256)

        card.quantity -= 1
        card.variantLabel = "different"
        try container.mainContext.save()
        let identityChanged = try CollectionStoreDigester.make(in: container.mainContext, storeID: storeID)
        XCTAssertNotEqual(identityChanged.materialSHA256, baseline.materialSHA256)

        let event = try XCTUnwrap(
            container.mainContext.fetch(FetchDescriptor<InventoryEvent>()).first
        )
        event.deltaQuantity = 7
        try container.mainContext.save()
        let ledgerChanged = try CollectionStoreDigester.make(in: container.mainContext, storeID: storeID)
        XCTAssertNotEqual(ledgerChanged.materialSHA256, baseline.materialSHA256)
    }

    func testDuplicateLogicalIdentitiesRemainVisibleInCountsAndDigest() throws {
        let container = try makeContainer()
        let first = CollectedCard(
            collectionKey: "duplicate",
            game: .pokemon,
            providerID: "same",
            name: "Same",
            setName: "Set",
            setCode: "SET",
            cardNumber: "1",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: .normal,
            variantResolution: .uniqueInCatalog,
            quantity: 1,
            dateAdded: fixedDate
        )
        let second = CollectedCard(
            collectionKey: "duplicate",
            game: .pokemon,
            providerID: "same",
            name: "Same",
            setName: "Set",
            setCode: "SET",
            cardNumber: "1",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: .normal,
            variantResolution: .uniqueInCatalog,
            quantity: 2,
            dateAdded: fixedDate
        )
        container.mainContext.insert(first)
        container.mainContext.insert(second)
        try container.mainContext.save()

        let digest = try CollectionStoreDigester.make(in: container.mainContext, storeID: storeID)
        XCTAssertEqual(digest.collectedCardCount, 2)
        XCTAssertEqual(digest.totalQuantity, 3)
    }

    func testDiagnosticJSONContainsOnlyRedactedFacts() throws {
        let digest = CollectionStoreDigest(
            formatVersion: 1,
            storeIDSuffix: "eeeeeeee",
            collectedCardCount: 1,
            totalQuantity: 2,
            priceRecordCount: 1,
            productIdentityCount: 1,
            collectionActivityCount: 1,
            inventoryEventCount: 1,
            materialSHA256: String(repeating: "a", count: 64)
        )
        let snapshot = CloudSyncDiagnosticsSnapshot(
            schemaVersion: 1,
            appVersion: "1.0",
            buildNumber: "1",
            osVersion: "test",
            deviceClass: "iPhone",
            storageModeRaw: "cloudKit",
            cloudAccountStatusRaw: "available",
            attachmentStateRaw: "attached",
            storeIDSuffix: "eeeeeeee",
            digest: digest,
            lastBootstrapErrorCategory: nil,
            generatedAt: fixedDate
        )
        let json = String(data: try CollectionStoreDigester.redactedJSON(for: snapshot), encoding: .utf8)!
        XCTAssertFalse(json.contains("Eevee"))
        XCTAssertFalse(json.contains("cert-private"))
        XCTAssertFalse(json.contains("store-file.identity"))
        XCTAssertFalse(json.contains("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))
        XCTAssertTrue(json.contains("materialSHA256"))
        XCTAssertTrue(json.contains("eeeeeeee"))
    }
}
