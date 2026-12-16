import SwiftData
import XCTest
import UIKit
@testable import TradingCardScanner

private extension ScannerCollectionWriter {
    func completionExclusiveProbe(token: UUID) throws {
        try CollectionWriteSerializer.perform(container: modelContainer, timeout: .wait, exclusiveToken: token) { _ in
            XCTAssertFalse(Thread.isMainThread)
            try PriceIdentityRewritePermit.requireForSerializedOwnershipWrite()
        }
    }
}

private final class CatalogPricePhaseFence: @unchecked Sendable {
    private let lock = NSLock()
    private var checks = 0

    func permitsOwnershipOnly() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        checks += 1
        return checks == 1
    }
}

private extension CollectionActivityWriter {
    func historyAuthorizationProbe() throws {
        try CollectionWriteSerializer.perform(container: modelContainer, timeout: .wait) { _ in
            XCTAssertFalse(Thread.isMainThread)
            try PriceIdentityRewritePermit.requireForSerializedOwnershipWrite()
        }
    }
}

private extension CollectionDetailWriter {
    func detailExecutionProbe() throws -> Bool {
        try CollectionWriteSerializer.perform(container: modelContainer, timeout: .wait) { _ in Thread.isMainThread }
    }

    func detailAuthorizationProbe() throws {
        try CollectionWriteSerializer.perform(container: modelContainer, timeout: .wait) { _ in
            try PriceIdentityRewritePermit.requireForSerializedOwnershipWrite()
        }
    }
}

@MainActor
final class CollectionActivityHistoryTests: XCTestCase {
    private var container: ModelContainer?

    func testIdentityOnlyReaddPreservesKnownMarketplaceProduct() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let priced = try JSONDecoder().decode(TCGdexCard.self, from: Data(#"{"id":"svp-1","localId":"1","name":"Test","set":{"id":"svp","name":"Set","cardCount":{"total":2,"official":2}},"variants":{"firstEdition":false,"holo":true,"normal":false,"reverse":false},"pricing":{"tcgplayer":{"holofoil":{"marketPrice":12.5,"productId":123456}}}}"#.utf8))
        let resolved = ResolvedVariant(variant: .holo, resolution: .userConfirmed)
        let mutation = try store.add(.pokemon(priced, setCode: "SVP"), resolved: resolved)
        let original = try XCTUnwrap(store.card(forKey: mutation.collectionKey))
        XCTAssertEqual(original.tcgplayerProductID, "123456")
        let originalURL = original.tcgplayerURL
        let identityOnly = try JSONDecoder().decode(TCGdexCard.self, from: Data(#"{"id":"svp-1","localId":"1","name":"Test","set":{"id":"svp","name":"Set","cardCount":{"total":2,"official":2}},"variants":{"firstEdition":false,"holo":true,"normal":false,"reverse":false}}"#.utf8))
        _ = try store.add(.pokemon(identityOnly, setCode: "SVP"), resolved: resolved)
        let updated = try XCTUnwrap(store.card(forKey: mutation.collectionKey))
        XCTAssertEqual(updated.quantity, 2)
        XCTAssertEqual(updated.tcgplayerProductID, "123456")
        XCTAssertEqual(updated.tcgplayerURL, originalURL)
        XCTAssertEqual(TCGplayerLinkBuilder.destination(for: updated)?.url.path, "/product/123456")
    }

    func testHistoryReloadBuildsACompleteSnapshotFor1500OwnedCards() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = try makeContext(storeURL: directory.appendingPathComponent("activity-reload.sqlite"))
        for index in 0..<1500 {
            let card = makeCollectedCard()
            card.providerID = "activity-\(index)"
            card.collectionKey = "activity-\(index)#normal"
            context.insert(card)
            context.insert(CollectionActivity(card: card, source: .scan))
            context.insert(InventoryEvent(operationID: UUID(), leg: nil, kind: .recordExisting,
                source: .scan, collectionKey: card.collectionKey, priceStorageKey: card.priceKey,
                deltaQuantity: 1, occurredAt: .now, valuation: .unpriced))
        }
        try context.save()
        let reader = ModelContext(try XCTUnwrap(container))
        var state = CollectionActivityLogReadState()
        for pass in 0..<3 {
            let start = ContinuousClock.now
            state.reload(context: reader, kind: nil, limit: 200)
            let elapsed = start.duration(to: .now)
            print("Activity reload 1500 cards / 1500 events / pass \(pass): \(elapsed)")
            XCTAssertNil(state.errorMessage)
            XCTAssertEqual(state.snapshot?.activities.count, 200)
            XCTAssertEqual(state.snapshot?.index.quantitiesByCollectionKey.count, 200)
            XCTAssertEqual(state.snapshot?.index.eventsByCollectionKey.count, 200)
            XCTAssertTrue(state.snapshot?.hasMoreActivities ?? false)
        }
    }

    func testActivityReadScopeRetainsCrossPositionCorrectionLegsAndReversals() throws {
        let context = try makeContext()
        let visible = makeCollectedCard()
        let unrelated = makeCollectedCard()
        unrelated.collectionKey = "unrelated#normal"
        context.insert(visible)
        context.insert(unrelated)
        let operationID = UUID()
        let activity = CollectionActivity(card: visible, source: .scan)
        activity.ledgerOperationIDs = [operationID]
        let incoming = InventoryEvent(operationID: operationID, leg: .to, kind: .correction,
            source: .correction, collectionKey: visible.collectionKey, priceStorageKey: visible.priceKey,
            deltaQuantity: 1, occurredAt: .now, valuation: .unpriced)
        let outgoing = InventoryEvent(operationID: operationID, leg: .from, kind: .correction,
            source: .correction, collectionKey: "other-position", priceStorageKey: "other-price",
            deltaQuantity: -1, occurredAt: .now, valuation: .unpriced)
        let reversal = InventoryEvent(operationID: UUID(), leg: nil, kind: .correction,
            source: .correction, collectionKey: "other-position", priceStorageKey: "other-price",
            deltaQuantity: 1, occurredAt: .now, valuation: .unpriced, reversesEventID: outgoing.eventID)
        let reacquisition = InventoryEvent(operationID: UUID(), leg: nil, kind: .acquire,
            source: .scan, collectionKey: visible.collectionKey, priceStorageKey: visible.priceKey,
            deltaQuantity: 1, occurredAt: .now, valuation: .unpriced)
        let irrelevant = InventoryEvent(operationID: UUID(), leg: nil, kind: .acquire,
            source: .scan, collectionKey: unrelated.collectionKey, priceStorageKey: unrelated.priceKey,
            deltaQuantity: 1, occurredAt: .now, valuation: .unpriced)
        for event in [incoming, outgoing, reversal, reacquisition, irrelevant] { context.insert(event) }
        try context.save()
        let scope = CollectionActivityReadScope(activities: [activity])
        XCTAssertEqual(try scope.cards(in: context).map(\.collectionKey), [visible.collectionKey])
        let events = try scope.events(in: context)
        XCTAssertEqual(Set(events.map(\.eventID)), [incoming.eventID, outgoing.eventID, reversal.eventID, reacquisition.eventID])
        XCTAssertTrue(CollectionStore.LineageIndex(events: events).reversedEventIDs.contains(outgoing.eventID),
            "An off-page reversal must still disable the original claim")
        XCTAssertTrue(try CollectionActivityReadScope(activities: []).cards(in: context).isEmpty)
        XCTAssertTrue(try CollectionActivityReadScope(activities: []).events(in: context).isEmpty)
    }

    func testRawDetailFinishCorrectionSelectsLatestOutstandingAcquisitionOnly() throws {
        let context = try makeContext()
        let card = makeCollectedCard(quantity: 3)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let older = CollectionActivity(card: card, source: .scan, quantity: 2, occurredAt: start)
        let latest = CollectionActivity(card: card, source: .scan, quantity: 1,
            occurredAt: start.addingTimeInterval(1))
        card.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        let graded = CollectionActivity(card: card, source: .scan, occurredAt: start.addingTimeInterval(2))
        card.itemKindRaw = CollectionItemKind.rawCard.rawValue
        for activity in [older, latest, graded] { context.insert(activity) }
        try context.save()
        let descriptor = CollectionCardDetailView.rawAcquisitionDescriptor(for: card.collectionKey)
        XCTAssertEqual(try context.fetch(descriptor).map(\.id), [latest.id])
        latest.resolvedQuantity = latest.claimedQuantity
        try context.save()
        XCTAssertEqual(try context.fetch(descriptor).map(\.id), [older.id])
        older.resolvedQuantity = older.claimedQuantity
        try context.save()
        XCTAssertTrue(try context.fetch(descriptor).isEmpty)
    }

    func testHistoryMissingStorageTokenClearsLoading() async {
        let generation = CollectionStorageGeneration()
        XCTAssertNil(generation.currentToken())
        var loading = true // reload() sets this before the task starts.
        await CollectionActivityLogReadState.withHistoryLoading(
            requestID: [0, 1], currentRequestID: { [0, 1] },
            setLoading: { loading = $0 }, generation: generation
        ) { _ in XCTFail("Missing storage must exit before loading history") }
        XCTAssertFalse(loading)
    }

    func testObsoleteHistoryRequestDoesNotClearNewerLoading() async {
        let generation = CollectionStorageGeneration()
        generation.installReady(storeID: UUID())
        var requestID: [UInt] = [0, 1]
        var loading = false
        var resumeOld: CheckedContinuation<Void, Never>?
        let started = expectation(description: "Old history request started")
        let old = Task { @MainActor in
            await CollectionActivityLogReadState.withHistoryLoading(
                requestID: requestID, currentRequestID: { requestID },
                setLoading: { loading = $0 }, generation: generation
            ) { _ in
                await withCheckedContinuation { resumeOld = $0; started.fulfill() }
            }
        }
        await fulfillment(of: [started], timeout: 3)
        requestID = [0, 2]
        await CollectionActivityLogReadState.withHistoryLoading(
            requestID: requestID, currentRequestID: { requestID },
            setLoading: { loading = $0 }, generation: generation
        ) { _ in
            old.cancel()
            resumeOld?.resume()
            await old.value
            XCTAssertTrue(loading, "An obsolete request cannot clear the active request's flag")
        }
        XCTAssertFalse(loading, "The current request clears its own loading flag")
    }

    func testRemainingBackgroundOwnershipPathsKeepMainActorResponsive() async throws {
        for action in ["sealedAdd", "sealedUndo", "browseBackfill", "quantityRepair", "exclusiveEntry"] {
            let context = try makeDetailMetadataContext()
            let container = context.container
            let store = CollectionStore(context: context)
            let raw = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
            let product = remainingSealedProduct()
            var sealed: CollectionMutation?
            if action == "sealedUndo" { sealed = try store.addSealed(product, game: .pokemon) }
            if action == "quantityRepair" {
                let row = try XCTUnwrap(store.card(forKey: raw.collectionKey))
                row.quantity = 2
                try context.save()
            }
            let defects = [LedgerIntegrityDefect(reason: .quantityMismatch, collectionKey: raw.collectionKey, detail: "ledger 1, collection 2")]
            let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
            let locked = expectation(description: "Remaining background contention: \(action)")
            let heartbeat = DispatchSemaphore(value: 0)
            let holder = Task.detached {
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                    locked.fulfill()
                    return heartbeat.wait(timeout: .now() + 2) == .success
                }
            }
            await fulfillment(of: [locked], timeout: 3)
            DispatchQueue.main.async { heartbeat.signal() }
            switch action {
            case "sealedAdd": _ = try await writer.addSealedSelection(product, game: .pokemon, shouldContinue: { true })
            case "sealedUndo": try await writer.undoCatalog(XCTUnwrap(sealed), shouldContinue: { true })
            case "quantityRepair": try await writer.repairQuantities(defects, shouldContinue: { true })
            case "exclusiveEntry":
                let token = try await CollectionWriteSerializer.beginExclusiveInBackground { true }
                CollectionWriteSerializer.endExclusive(token)
            default:
                try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
                    try await writer.backfillPokemonReleaseOrder(remainingReleaseSets(), shouldContinue: { true })
                }
            }
            let heartbeatRanWhileLocked = try await holder.value
            XCTAssertTrue(heartbeatRanWhileLocked, action)
            let fresh = ModelContext(container)
            let rows = try fresh.fetch(FetchDescriptor<CollectedCard>())
            let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
            let activities = try fresh.fetch(FetchDescriptor<CollectionActivity>())
            let expectedQuantity = action == "sealedAdd" || action == "quantityRepair" ? 2 : 1
            XCTAssertEqual(rows.reduce(0) { $0 + $1.quantity }, expectedQuantity)
            XCTAssertEqual(events.reduce(0) { $0 + $1.deltaQuantity }, expectedQuantity)
            if action == "browseBackfill" { XCTAssertEqual(rows.first?.setReleaseOrder, 77) }
            if action == "sealedAdd" {
                let box = try XCTUnwrap(rows.first { $0.itemKind == .sealedProduct })
                XCTAssertEqual(box.justTCGVariantID, product.variantID)
                XCTAssertEqual(PriceStore(context: fresh).record(forKey: box.priceKey)?.effectiveUnitMarketPriceUSD, 25)
            }
            XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty, action)
        }
    }

    func testRemainingBackfillRetainsIdentityGatePriceAndOwnershipLineage() async throws {
        let context = try makeDetailMetadataContext()
        let added = try CollectionStore(context: context).add(identifiedCard(),
            resolved: .init(variant: .normal, resolution: .userConfirmed), pokemonPrintRun: .firstEdition)
        let row = try XCTUnwrap(CollectionStore(context: context).card(forKey: added.collectionKey))
        let oldPriceKey = row.priceKey
        let prices = PriceStore(context: context)
        XCTAssertTrue(prices.store(.price(NormalizedPrice(unitMarketPriceUSD: 9, currencyCode: "USD", source: .justTCG,
            sourceVariantID: "fixture", sourceUpdatedAt: nil, fetchedAt: .now)), game: .pokemon,
            printingID: row.priceStorageID, variantID: row.variantID))
        XCTAssertTrue(prices.save())
        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: context.container)
        let enforced = CollectionWriteSerializer.enforcesOwnershipRule
        CollectionWriteSerializer.enforcesOwnershipRule = true
        defer { CollectionWriteSerializer.enforcesOwnershipRule = enforced }
        try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
            try await writer.backfillPokemonReleaseOrder(remainingReleaseSets(), shouldContinue: { true })
        }
        let fresh = ModelContext(context.container)
        let saved = try XCTUnwrap(fresh.fetch(FetchDescriptor<CollectedCard>()).first)
        XCTAssertNil(saved.pokemonPrintRun)
        XCTAssertEqual(saved.setReleaseOrder, 77)
        XCTAssertEqual(saved.collectionKey, added.collectionKey)
        XCTAssertEqual(saved.quantity, 1)
        XCTAssertNotEqual(saved.priceKey, oldPriceKey)
        XCTAssertEqual(PriceStore(context: fresh).record(forKey: saved.priceKey)?.effectiveUnitMarketPriceUSD, 9)
        let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.priceStorageKey, saved.priceKey)
    }

    func testRemainingQuantityRepairRejectsMixedAndRepeatedDefects() async throws {
        let context = try makeDetailMetadataContext()
        let store = CollectionStore(context: context)
        let added = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
        let row = try XCTUnwrap(store.card(forKey: added.collectionKey))
        row.quantity = 2
        try context.save()
        let valid = LedgerIntegrityDefect(reason: .quantityMismatch, collectionKey: added.collectionKey, detail: "ledger 1, collection 2")
        let invalid = LedgerIntegrityDefect(reason: .unreadableStore, collectionKey: added.collectionKey, detail: "fixture")
        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: context.container)
        do { try await writer.repairQuantities([valid, invalid], shouldContinue: { true }); XCTFail("Mixed defect sets cannot be repaired") }
        catch { XCTAssertTrue(error is CollectionStoreError) }
        XCTAssertEqual(try ModelContext(context.container).fetchCount(FetchDescriptor<InventoryEvent>()), 1)
        try await writer.repairQuantities([valid], shouldContinue: { true })
        do { try await writer.repairQuantities([valid], shouldContinue: { true }); XCTFail("A stale repair must not append twice") }
        catch { XCTAssertTrue(error is CollectionStoreError) }
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [2])
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 2)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 2)
    }

    func testRemainingSealedPromotionKeepsTaskBoundAuthorizationAndExactUndo() async throws {
        let context = try makeDetailMetadataContext()
        let product = remainingSealedProduct()
        let first = try CollectionStore(context: context).addSealed(product, game: .pokemon)
        let row = try XCTUnwrap(CollectionStore(context: context).card(forKey: first.collectionKey))
        row.justTCGVariantID = nil
        try context.save()
        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: context.container)
        let enforced = CollectionWriteSerializer.enforcesOwnershipRule
        CollectionWriteSerializer.enforcesOwnershipRule = true
        defer { CollectionWriteSerializer.enforcesOwnershipRule = enforced }
        var attempts = 0
        let receipt = try await CollectionExclusiveWrites.retryingIfRequired {
            attempts += 1
            return try await writer.addSealedSelection(product, game: .pokemon, shouldContinue: { true })
        }
        XCTAssertEqual(attempts, 2)
        try await writer.undoCatalog(receipt, shouldContinue: { true })
        do { try await writer.undoCatalog(receipt, shouldContinue: { true }); XCTFail("Repeated sealed Undo must fail") }
        catch { XCTAssertTrue(error is CollectionStoreError) }
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 3)
    }

    func testRemainingExclusiveAcquisitionPreservesBarrierAndTaskPermit() async throws {
        let context = try makeDetailMetadataContext()
        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: context.container)
        let enforced = CollectionWriteSerializer.enforcesOwnershipRule
        CollectionWriteSerializer.enforcesOwnershipRule = true
        defer { CollectionWriteSerializer.enforcesOwnershipRule = enforced }
        try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
            let token = try await CollectionWriteSerializer.beginExclusiveInBackground { true }
            defer { CollectionWriteSerializer.endExclusive(token) }
            try await writer.completionExclusiveProbe(token: token)
            XCTAssertThrowsError(try CollectionWriteSerializer.perform(container: context.container, timeout: .wait) { _ in })
        }
    }

    func testRemainingQueuedWritesRejectCancellationAndRetiredStorageWithoutLeakingExclusiveToken() async throws {
        for action in ["sealedAdd", "sealedUndo", "browseBackfill", "quantityRepair", "exclusiveEntry"] {
            for cancel in [false, true] {
                let context = try makeDetailMetadataContext()
                let container = context.container
                let mutation = try CollectionStore(context: context).addSealed(remainingSealedProduct(), game: .pokemon)
                let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
                let generation = CollectionStorageGeneration()
                generation.installReady(storeID: UUID())
                let shouldContinue = generation.continuation(for: try XCTUnwrap(generation.currentToken()))
                let locked = expectation(description: "Invalidated remaining write: \(action)")
                let release = DispatchSemaphore(value: 0)
                let holder = Task.detached {
                    try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                        locked.fulfill()
                        return release.wait(timeout: .now() + 3) == .success
                    }
                }
                await fulfillment(of: [locked], timeout: 3)
                let product = remainingSealedProduct()
                let sets = remainingReleaseSets()
                let defects = [LedgerIntegrityDefect(reason: .quantityMismatch, collectionKey: mutation.collectionKey, detail: "fixture")]
                let write = Task {
                    switch action {
                    case "sealedAdd": _ = try await writer.addSealedSelection(product, game: .pokemon, shouldContinue: shouldContinue)
                    case "sealedUndo": try await writer.undoCatalog(mutation, shouldContinue: shouldContinue)
                    case "browseBackfill": try await writer.backfillPokemonReleaseOrder(sets, shouldContinue: shouldContinue)
                    case "quantityRepair": try await writer.repairQuantities(defects, shouldContinue: shouldContinue)
                    default:
                        let token = try await CollectionWriteSerializer.beginExclusiveInBackground(shouldContinue: shouldContinue)
                        CollectionWriteSerializer.endExclusive(token)
                    }
                }
                await Task.yield()
                if cancel { write.cancel() } else { generation.suspend() }
                release.signal()
                do { try await write.value; XCTFail("Invalidated \(action) must not commit") }
                catch is CancellationError { }
                let released = try await holder.value
                XCTAssertTrue(released)
                let nextToken = try await CollectionWriteSerializer.beginExclusiveInBackground { true }
                CollectionWriteSerializer.endExclusive(nextToken)
                let fresh = ModelContext(container)
                XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
                XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 1)
                XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 1)
            }
        }
    }

    private func remainingSealedProduct() -> SealedProductSummary {
        SealedProductSummary(id: "remaining-sealed", name: "Fixture box", setName: "Fixture",
            variantID: "remaining-sealed-market", marketPriceUSD: 25, updatedAt: nil, imageURL: nil)
    }

    private func remainingReleaseSets() -> [CatalogSet] {
        [CatalogSet(catalogID: .init(game: .pokemon, providerID: "sv08.5"), name: "Fixture",
            code: "PRE", logoURL: nil, symbolURL: nil, cardCount: nil, releaseDate: nil, sortRank: 77)]
    }

    func testRemainingSynchronousOwnershipPathsBlockMainActorUnderContention() async throws {
        for action in ["sealedAdd", "sealedUndo", "browseBackfill", "quantityRepair", "exclusiveEntry"] {
            let context = try makeDetailMetadataContext()
            let container = context.container
            let store = CollectionStore(context: context)
            let card = try identifiedCard()
            let added = try store.add(card, resolved: .init(variant: .normal, resolution: .userConfirmed))
            let product = SealedProductSummary(id: "remaining-sealed", name: "Fixture box", setName: "Fixture",
                variantID: "remaining-sealed-market", marketPriceUSD: 25, updatedAt: nil, imageURL: nil)
            var sealed: CollectionMutation?
            if action == "sealedUndo" { sealed = try store.addSealed(product, game: .pokemon) }
            if action == "quantityRepair" {
                let row = try XCTUnwrap(store.card(forKey: added.collectionKey))
                row.quantity = 2
                try context.save()
            }
            let defect = LedgerIntegrityDefect(reason: .quantityMismatch, collectionKey: added.collectionKey, detail: "ledger 1, collection 2")
            let locked = expectation(description: "Remaining ownership contention: \(action)")
            let beginWait = DispatchSemaphore(value: 0)
            let heartbeat = DispatchSemaphore(value: 0)
            let holder = Task.detached {
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                    locked.fulfill()
                    guard beginWait.wait(timeout: .now() + 3) == .success else { return false }
                    return heartbeat.wait(timeout: .now() + .milliseconds(500)) == .success
                }
            }
            await fulfillment(of: [locked], timeout: 3)
            DispatchQueue.main.async { heartbeat.signal() }
            beginWait.signal()
            let started = Date.now
            if action == "exclusiveEntry" {
                let token = try CollectionWriteSerializer.beginExclusive(timeout: .mainThread)
                CollectionWriteSerializer.endExclusive(token)
            } else {
                try CollectionWriteSerializer.perform(container: container, timeout: .mainThread) { fresh in
                    switch action {
                    case "sealedAdd": _ = try CollectionStore(context: fresh).addSealed(product, game: .pokemon)
                    case "sealedUndo": try CollectionStore(context: fresh).undo(XCTUnwrap(sealed))
                    case "quantityRepair": try CollectionStore.repairQuantityMismatches([defect], in: fresh)
                    default:
                        let rows = try fresh.fetch(FetchDescriptor<CollectedCard>())
                        for row in rows where row.cardGame == .pokemon { row.setReleaseOrder = 77 }
                        try fresh.save()
                    }
                    XCTAssertTrue(Thread.isMainThread)
                }
            }
            let heartbeatRanWhileLocked = try await holder.value
            XCTAssertFalse(heartbeatRanWhileLocked)
            print("M04 remaining \(action): heartbeatDuringLock=\(heartbeatRanWhileLocked), elapsedMs=\(Date.now.timeIntervalSince(started) * 1000)")
        }
    }

    func testBackgroundCatalogAcquisitionAddPriceAndUndoKeepMainActorResponsive() async throws {
        for action in ["add", "undo", "catalogPrice"] {
            let context = try makeDetailMetadataContext()
            let details = rawCatalogDetails(withPrice: true)
            let resolved = ResolvedVariant(variant: .holo, resolution: .userConfirmed)
            let container = context.container
            let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
            XCTAssertTrue(writer.modelExecutor is BackgroundSerialModelExecutor)
            var initial: CollectionMutation?
            if action != "add" {
                initial = try await writer.addCatalog(details, resolved: resolved, pokemonPrintRun: nil, shouldContinue: { true }).mutation
            }
            let locked = expectation(description: "Background catalog \(action)")
            let heartbeat = DispatchSemaphore(value: 0)
            let holder = Task.detached {
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                    locked.fulfill()
                    return heartbeat.wait(timeout: .now() + 2) == .success
                }
            }
            await fulfillment(of: [locked], timeout: 3)
            DispatchQueue.main.async { heartbeat.signal() }
            if action == "add" {
                let receipt = try await writer.addCatalog(details, resolved: resolved, pokemonPrintRun: nil, shouldContinue: { true })
                XCTAssertTrue(receipt.priceSaved)
                XCTAssertEqual(receipt.storageID, details.card.providerID)
            } else if action == "undo" {
                try await writer.undoCatalog(XCTUnwrap(initial), shouldContinue: { true })
            } else {
                let saved = try await writer.storeCatalogPrice(.price(NormalizedPrice(unitMarketPriceUSD: 20,
                    currencyCode: "USD", source: .justTCG, sourceVariantID: "fixture", sourceUpdatedAt: nil, fetchedAt: .now)),
                    game: .pokemon, printingID: details.card.providerID, variantID: PhysicalVariant.holo.id,
                    shouldContinue: { true })
                XCTAssertTrue(saved)
            }
            let heartbeatRanWhileLocked = try await holder.value
            XCTAssertTrue(heartbeatRanWhileLocked, action)
            let fresh = ModelContext(container)
            let rows = try fresh.fetch(FetchDescriptor<CollectedCard>())
            XCTAssertEqual(rows.map(\.quantity), action == "undo" ? [] : [1])
            if let row = rows.first {
                XCTAssertEqual(row.identityResolutionRaw, IdentityResolution.catalogSelected.rawValue)
                XCTAssertEqual(row.setReleaseOrder, details.set.releaseOrder)
                XCTAssertEqual(PriceStore(context: fresh).record(forKey: row.priceKey)?.effectiveUnitMarketPriceUSD,
                    action == "catalogPrice" ? 20 : 12.34)
            }
            let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
            XCTAssertEqual(events.count, action == "undo" ? 2 : 1)
            XCTAssertTrue(CollectionActivity.integrityDefects(
                activities: try fresh.fetch(FetchDescriptor<CollectionActivity>()), events: events).isEmpty)
        }
    }

    func testCatalogAcquisitionRollsBackFailedSaveAndUndoRemovesOnlyItsOwnCopy() async throws {
        let context = try makeDetailMetadataContext()
        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: context.container)
        let details = rawCatalogDetails()
        let resolved = ResolvedVariant(variant: .holo, resolution: .userConfirmed)
        enum SaveFailure: Error { case injected }
        await writer.setSaveOverrideForTesting { throw SaveFailure.injected }
        do {
            _ = try await writer.addCatalog(details, resolved: resolved, pokemonPrintRun: nil, shouldContinue: { true })
            XCTFail("A failed final save must not publish an acquisition")
        } catch SaveFailure.injected { }
        let failed = ModelContext(context.container)
        XCTAssertEqual(try failed.fetchCount(FetchDescriptor<CollectedCard>()), 0)
        XCTAssertEqual(try failed.fetchCount(FetchDescriptor<InventoryEvent>()), 0)
        XCTAssertEqual(try failed.fetchCount(FetchDescriptor<CollectionActivity>()), 0)
        let first = try await writer.addCatalog(details, resolved: resolved, pokemonPrintRun: nil, shouldContinue: { true })
        let second = try await writer.addCatalog(details, resolved: resolved, pokemonPrintRun: nil, shouldContinue: { true })
        XCTAssertNotEqual(first.mutation.activityID, second.mutation.activityID)
        try await writer.undoCatalog(first.mutation, shouldContinue: { true })
        do { try await writer.undoCatalog(first.mutation, shouldContinue: { true }); XCTFail("Repeated undo must be refused") }
        catch { XCTAssertTrue(error is CollectionStoreError) }
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 3)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 3)
    }

    func testCatalogAcquisitionRetainsEditionAndRejectsInvalidQuoteWithoutLosingCopy() async throws {
        let context = try makeDetailMetadataContext()
        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: context.container)
        // 1st Edition exists only for WotC-era sets; Base Set Alakazam is a real 1st Edition holo.
        let payload = """
        {"id":"base1-1","localId":"1","name":"Alakazam",
         "set":{"id":"base1","name":"Base Set","cardCount":{"total":102,"official":102}},
         "variants":{"normal":false,"holo":true,"reverse":false,"firstEdition":true}}
        """
        let details = CatalogCardDetails(
            card: .pokemon(try JSONDecoder().decode(TCGdexCard.self, from: Data(payload.utf8)), setCode: "BS"),
            set: CatalogSet(catalogID: .init(game: .pokemon, providerID: "base1"), name: "Base Set",
                code: "BS", logoURL: nil, symbolURL: nil, cardCount: nil, releaseDate: nil, sortRank: 1))
        let receipt = try await writer.addCatalog(details, resolved: .init(variant: .holo, resolution: .userConfirmed),
            pokemonPrintRun: .firstEdition, shouldContinue: { true })
        XCTAssertFalse(receipt.catalogLookup.hasObservation)
        XCTAssertTrue(receipt.priceSaved, "No observation is an honest unpriced acquisition")
        let rejected = try await writer.storeCatalogPrice(.price(NormalizedPrice(unitMarketPriceUSD: -1,
            currencyCode: "USD", source: .justTCG, sourceVariantID: "fixture", sourceUpdatedAt: nil, fetchedAt: .now)),
            game: .pokemon, printingID: receipt.storageID, variantID: PhysicalVariant.holo.id, shouldContinue: { true })
        XCTAssertFalse(rejected)
        let fresh = ModelContext(context.container)
        let row = try XCTUnwrap(fresh.fetch(FetchDescriptor<CollectedCard>()).first)
        XCTAssertEqual(row.pokemonPrintRun, .firstEdition)
        XCTAssertEqual(row.quantity, 1)
        XCTAssertEqual(row.collectionKey, receipt.mutation.collectionKey)
        XCTAssertEqual(row.priceStorageID, receipt.storageID)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PriceRecord>()), 0)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PriceObservation>()), 0)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 1)
    }

    func testCatalogAcquisitionUsesImportedAliasAndReturnsItsStoredPriceIdentity() async throws {
        let context = try makeDetailMetadataContext()
        let details = rawCatalogDetails(withPrice: true)
        let imported = makeCollectedCard()
        imported.collectionKey = "csv:catalog-fixture#holo"
        imported.providerID = "csv:catalog-fixture"
        imported.catalogProviderID = details.card.providerID
        imported.variantID = PhysicalVariant.holo.id
        imported.variantLabel = PhysicalVariant.holo.label
        context.insert(imported)
        try context.save()
        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: context.container)
        let receipt = try await CollectionExclusiveWrites.retryingIfRequired {
            try await writer.addCatalog(details, resolved: .init(variant: .holo, resolution: .userConfirmed),
                pokemonPrintRun: nil, shouldContinue: { true })
        }
        XCTAssertFalse(receipt.mutation.didInsert)
        XCTAssertEqual(receipt.mutation.collectionKey, imported.collectionKey)
        let fresh = ModelContext(context.container)
        let row = try XCTUnwrap(fresh.fetch(FetchDescriptor<CollectedCard>()).first)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectedCard>()), 1)
        XCTAssertEqual(row.quantity, 2)
        XCTAssertEqual(receipt.storageID, row.priceStorageID)
        XCTAssertEqual(PriceStore(context: fresh).record(forKey: row.priceKey)?.effectiveUnitMarketPriceUSD, 12.34)
        try await writer.undoCatalog(receipt.mutation, shouldContinue: { true })
        XCTAssertEqual(try ModelContext(context.container).fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
    }

    func testQueuedCatalogAcquisitionWritesRejectCancellationAndRetiredStorage() async throws {
        for action in ["add", "undo", "catalogPrice"] {
            for cancel in [false, true] {
                let context = try makeDetailMetadataContext()
                let details = rawCatalogDetails()
                let container = context.container
                let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
                let receipt = try await writer.addCatalog(details, resolved: .init(variant: .holo, resolution: .userConfirmed),
                    pokemonPrintRun: nil, shouldContinue: { true })
                let generation = CollectionStorageGeneration()
                generation.installReady(storeID: UUID())
                let shouldContinue = generation.continuation(for: try XCTUnwrap(generation.currentToken()))
                let locked = expectation(description: "Invalidated catalog \(action)")
                let release = DispatchSemaphore(value: 0)
                let holder = Task.detached {
                    try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                        locked.fulfill()
                        return release.wait(timeout: .now() + 3) == .success
                    }
                }
                await fulfillment(of: [locked], timeout: 3)
                let write = Task {
                    switch action {
                    case "add": _ = try await writer.addCatalog(details, resolved: .init(variant: .holo, resolution: .userConfirmed),
                        pokemonPrintRun: nil, shouldContinue: shouldContinue)
                    case "undo": try await writer.undoCatalog(receipt.mutation, shouldContinue: shouldContinue)
                    default: _ = try await writer.storeCatalogPrice(.price(NormalizedPrice(unitMarketPriceUSD: 20,
                        currencyCode: "USD", source: .justTCG, sourceVariantID: "fixture", sourceUpdatedAt: nil, fetchedAt: .now)),
                        game: .pokemon, printingID: receipt.storageID, variantID: PhysicalVariant.holo.id,
                        shouldContinue: shouldContinue)
                    }
                }
                await Task.yield()
                if cancel { write.cancel() } else { generation.suspend() }
                release.signal()
                do { try await write.value; XCTFail("Invalidated catalog \(action) must not commit") }
                catch is CancellationError { }
                let released = try await holder.value
                XCTAssertTrue(released)
                let fresh = ModelContext(container)
                XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
                XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 1)
                XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 1)
                XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PriceRecord>()), 0)
                XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PriceObservation>()), 0)
            }
        }
    }

    func testCatalogPriceFailureAfterCommitReturnsDurableReceiptWithoutRetry() async throws {
        let context = try makeDetailMetadataContext()
        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: context.container)
        let fence = CatalogPricePhaseFence()
        var attempts = 0
        let receipt = try await CollectionExclusiveWrites.retryingIfRequired {
            attempts += 1
            return try await writer.addCatalog(rawCatalogDetails(withPrice: true),
                resolved: .init(variant: .holo, resolution: .userConfirmed), pokemonPrintRun: nil,
                shouldContinue: { fence.permitsOwnershipOnly() })
        }
        XCTAssertEqual(attempts, 1)
        XCTAssertFalse(receipt.priceSaved)
        XCTAssertTrue(receipt.catalogLookup.hasObservation)
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 1)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 1)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PriceObservation>()), 0)
        try await writer.undoCatalog(receipt.mutation, shouldContinue: { true })
        XCTAssertEqual(try ModelContext(context.container).fetchCount(FetchDescriptor<CollectedCard>()), 0)
    }

    func testCatalogPricePersistenceKeepsNewerQuoteAndOriginalProvenance() async throws {
        let context = try makeDetailMetadataContext()
        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: context.container)
        let fetchedAt = Date.now.addingTimeInterval(-60)
        let oldFetchedAt = fetchedAt.addingTimeInterval(-7_200)
        let newer = NormalizedPrice(unitMarketPriceUSD: 20, currencyCode: "USD", source: .justTCG,
            sourceVariantID: "fixture", sourceUpdatedAt: nil, fetchedAt: fetchedAt)
        let older = NormalizedPrice(unitMarketPriceUSD: 10, currencyCode: "USD", source: .justTCG,
            sourceVariantID: "fixture", sourceUpdatedAt: nil, fetchedAt: oldFetchedAt)
        let newerSaved = try await writer.storeCatalogPrice(.price(newer), game: .pokemon, printingID: "fixture",
            variantID: PhysicalVariant.holo.id, at: fetchedAt, shouldContinue: { true })
        XCTAssertTrue(newerSaved)
        let olderSaved = try await writer.storeCatalogPrice(.price(older), game: .pokemon, printingID: "fixture",
            variantID: PhysicalVariant.holo.id, at: oldFetchedAt, shouldContinue: { true })
        XCTAssertTrue(olderSaved)
        let fresh = ModelContext(context.container)
        let key = PriceRecord.key(game: .pokemon, printingID: "fixture", variantID: PhysicalVariant.holo.id)
        let record = try XCTUnwrap(PriceStore(context: fresh).record(forKey: key))
        XCTAssertEqual(record.effectiveUnitMarketPriceUSD, 20)
        XCTAssertEqual(record.fetchedAt, fetchedAt)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PriceObservation>()), 1)
    }

    private func rawCatalogDetails(withPrice: Bool = false) -> CatalogCardDetails {
        CatalogCardDetails(card: celebrationCard(variant: .holo, withPrice: withPrice),
            set: CatalogSet(catalogID: .init(game: .pokemon, providerID: "30th"), name: "Fixture",
                code: "30TH", logoURL: nil, symbolURL: nil, cardCount: nil, releaseDate: nil, sortRank: 77))
    }

    func testSynchronousCatalogAcquisitionWritesBlockMainActorUnderContention() async throws {
        for action in ["add", "undo", "catalogPrice"] {
            let context = try makeDetailMetadataContext()
            let card = try identifiedCard()
            let resolved = ResolvedVariant(variant: .normal, resolution: .userConfirmed)
            var mutation: CollectionMutation?
            if action == "undo" { mutation = try CollectionStore(context: context).add(card, resolved: resolved) }
            let priceContext = ModelContext(context.container)
            let prices = PriceStore(context: priceContext, checkpointsInFreshContext: true)
            if action == "catalogPrice" {
                XCTAssertTrue(prices.store(.price(NormalizedPrice(unitMarketPriceUSD: 12, currencyCode: "USD",
                    source: .justTCG, sourceVariantID: "fixture", sourceUpdatedAt: nil, fetchedAt: .now)), game: card.game,
                    printingID: card.providerID, variantID: PhysicalVariant.normal.id))
            }
            let container = context.container
            let locked = expectation(description: "Catalog contention: \(action)")
            let beginWait = DispatchSemaphore(value: 0)
            let heartbeat = DispatchSemaphore(value: 0)
            let holder = Task.detached {
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                    locked.fulfill()
                    guard beginWait.wait(timeout: .now() + 3) == .success else { return false }
                    return heartbeat.wait(timeout: .now() + .milliseconds(500)) == .success
                }
            }
            await fulfillment(of: [locked], timeout: 3)
            DispatchQueue.main.async { heartbeat.signal() }
            beginWait.signal()
            let started = Date.now
            if action == "catalogPrice" {
                XCTAssertTrue(prices.save())
            } else {
                try CollectionWriteSerializer.perform(container: container, timeout: .mainThread) { fresh in
                    if let mutation { try CollectionStore(context: fresh).undo(mutation) }
                    else {
                        _ = try CollectionStore(context: fresh).add(card, resolved: resolved,
                            identityResolution: .catalogSelected, matchCatalogAliases: true)
                    }
                    XCTAssertTrue(Thread.isMainThread)
                }
            }
            let heartbeatRanWhileLocked = try await holder.value
            XCTAssertFalse(heartbeatRanWhileLocked)
            print("M04 catalog \(action): heartbeatDuringLock=\(heartbeatRanWhileLocked), elapsedMs=\(Date.now.timeIntervalSince(started) * 1000)")
        }
    }

    func testBackgroundDetailMetadataWritesKeepMainActorResponsive() async throws {
        for action in ["artwork", "catalogArtwork", "finish", "marketplace"] {
            let context = try makeDetailMetadataContext()
            let store = CollectionStore(context: context)
            let mutation = try store.addScannedGraded(underlying: identifiedCard(), company: .psa,
                grade: .init(value: "10"), certificationNumber: nil,
                resolved: .init(variant: .normal, resolution: .userConfirmed))
            let key = mutation.collectionKey
            let id = try XCTUnwrap(mutation.activityID)
            let imageData = try detailArtworkData()
            if action == "catalogArtwork" {
                let filename = try XCTUnwrap(CollectionArtworkStore.save(imageData))
                try CollectionArtworkStore.set(filename: filename, for: key, in: context)
                try context.save()
            }
            if action == "marketplace" {
                let row = makeCollectedCard()
                row.collectionKey = "magic:detail-metadata"
                row.game = CardGame.magic.rawValue
                context.insert(row)
                try context.save()
            }
            let container = context.container
            let writer = await CollectionDetailWriter.makeBackground(modelContainer: container)
            XCTAssertTrue(writer.modelExecutor is BackgroundSerialModelExecutor)
            let onMain = try await writer.detailExecutionProbe()
            XCTAssertFalse(onMain)
            let locked = expectation(description: "Background detail metadata: \(action)")
            let heartbeat = DispatchSemaphore(value: 0)
            let holder = Task.detached {
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                    locked.fulfill()
                    return heartbeat.wait(timeout: .now() + 2) == .success
                }
            }
            await fulfillment(of: [locked], timeout: 3)
            DispatchQueue.main.async { heartbeat.signal() }
            var savedFilename: String?
            switch action {
            case "artwork":
                savedFilename = try await writer.saveArtwork(data: imageData, collectionKey: key, shouldContinue: { true })
                XCTAssertNotNil(savedFilename)
            case "catalogArtwork":
                try await writer.removeArtwork(collectionKey: key, shouldContinue: { true })
            case "finish":
                try await CollectionExclusiveWrites.retryingIfRequired {
                    try await writer.correctFinish(collectionKey: key, treatments: [], activityID: id,
                        quantity: 1, variant: .reverse, shouldContinue: { true })
                }
            default:
                try await writer.updateMarketplaceLink("https://www.tcgplayer.com/product/1",
                    collectionKey: "magic:detail-metadata", game: .magic, providerID: "sv08.5-074",
                    treatments: [], shouldContinue: { true })
            }
            let heartbeatRanWhileLocked = try await holder.value
            XCTAssertTrue(heartbeatRanWhileLocked, action)
            let fresh = ModelContext(container)
            let row = try XCTUnwrap(CollectionStore(context: fresh).card(forKey: key))
            if action == "artwork" {
                XCTAssertEqual(CollectionArtworkStore.filename(for: key, legacyFilename: nil, in: fresh), savedFilename)
                XCTAssertNotNil(CollectionArtworkStore.image(filename: savedFilename))
                CollectionArtworkStore.remove(filename: savedFilename)
            } else if action == "catalogArtwork" {
                XCTAssertNil(CollectionArtworkStore.filename(for: key, legacyFilename: nil, in: fresh))
            } else if action == "finish" {
                XCTAssertEqual(row.variant, .reverse)
            } else {
                XCTAssertEqual(CollectionStore(context: fresh).card(forKey: "magic:detail-metadata")?.tcgplayerURL,
                    "https://www.tcgplayer.com/product/1")
            }
            XCTAssertEqual(row.quantity, 1)
            let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
            XCTAssertEqual(events.count, 1, "A graded finish correction preserves quantity events")
            XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectionActivity>()).filter { $0.kind == .corrected }.count,
                action == "finish" ? 1 : 0)
            XCTAssertTrue(CollectionActivity.integrityDefects(
                activities: try fresh.fetch(FetchDescriptor<CollectionActivity>()), events: events).isEmpty)
        }
    }

    func testDetailArtworkPreservesSharedFilesAndRetainedGameLegacySuppression() async throws {
        let context = try makeDetailMetadataContext()
        let row = makeCollectedCard()
        context.insert(row)
        let data = try detailArtworkData()
        let oldFilename = try XCTUnwrap(CollectionArtworkStore.save(data))
        defer { CollectionArtworkStore.remove(filename: oldFilename) }
        try CollectionArtworkStore.set(filename: oldFilename, for: row.collectionKey, in: context)
        try CollectionArtworkStore.set(filename: oldFilename, for: "sibling", in: context)
        try context.save()
        let writer = await CollectionDetailWriter.makeBackground(modelContainer: context.container)
        let prepared = try await writer.saveArtwork(data: data,
            collectionKey: row.collectionKey, shouldContinue: { true })
        let newFilename = try XCTUnwrap(prepared)
        defer { CollectionArtworkStore.remove(filename: newFilename) }
        XCTAssertNotNil(CollectionArtworkStore.image(filename: oldFilename), "A sibling still owns the old image")
        try await writer.removeArtwork(collectionKey: row.collectionKey, shouldContinue: { true })
        XCTAssertNil(CollectionArtworkStore.image(filename: newFilename), "The committed unreferenced image is removed")
        XCTAssertNotNil(CollectionArtworkStore.image(filename: oldFilename))

        let retainedContext = try makeDetailMetadataContext()
        let retained = makeCollectedCard()
        retained.game = "future-retained-game"
        retained.userArtworkFilename = oldFilename
        retainedContext.insert(retained)
        try retainedContext.save()
        let retainedWriter = await CollectionDetailWriter.makeBackground(modelContainer: retainedContext.container)
        try await retainedWriter.removeArtwork(collectionKey: retained.collectionKey, shouldContinue: { true })
        let fresh = ModelContext(retainedContext.container)
        let saved = try XCTUnwrap(fresh.fetch(FetchDescriptor<CollectedCard>()).first)
        XCTAssertEqual(saved.userArtworkFilename, oldFilename, "Retained-game synced metadata stays untouched")
        XCTAssertNil(CollectionArtworkStore.filename(for: retained.collectionKey, legacyFilename: saved.userArtworkFilename, in: fresh))
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<LocalArtworkOverride>()).map(\.filename), [""])
    }

    func testDetailMetadataRejectsStaleInputsAndFailedArtworkDoesNotLeakFiles() async throws {
        let context = try makeDetailMetadataContext()
        let row = makeCollectedCard()
        row.game = CardGame.magic.rawValue
        context.insert(row)
        try context.save()
        let writer = await CollectionDetailWriter.makeBackground(modelContainer: context.container)
        for (providerID, treatments) in [("stale-provider", [String]()), (row.providerID, ["treatment"])] {
            try await writer.updateMarketplaceLink("https://www.tcgplayer.com/product/1", collectionKey: row.collectionKey,
                game: .magic, providerID: providerID, treatments: treatments, shouldContinue: { true })
        }
        XCTAssertNil(try ModelContext(context.container).fetch(FetchDescriptor<CollectedCard>()).first?.tcgplayerURL)
        row.tcgplayerURL = "https://www.tcgplayer.com/product/2"
        try context.save()
        try await writer.updateMarketplaceLink("https://www.tcgplayer.com/product/1", collectionKey: row.collectionKey,
            game: .magic, providerID: row.providerID, treatments: [], shouldContinue: { true })
        XCTAssertEqual(try ModelContext(context.container).fetch(FetchDescriptor<CollectedCard>()).first?.tcgplayerURL,
            "https://www.tcgplayer.com/product/2")
        let before = CollectionArtworkStore.agedFilenames(olderThan: .distantFuture)
        let invalid = try await writer.saveArtwork(data: Data(), collectionKey: row.collectionKey, shouldContinue: { true })
        XCTAssertNil(invalid)
        do {
            _ = try await writer.saveArtwork(data: detailArtworkData(), collectionKey: "missing", shouldContinue: { true })
            XCTFail("Missing destination must not gain an artwork mapping")
        } catch { XCTAssertEqual(error as? CollectionStoreError, .missingDestinationRow("missing")) }
        XCTAssertEqual(CollectionArtworkStore.agedFilenames(olderThan: .distantFuture), before)
        XCTAssertEqual(try ModelContext(context.container).fetchCount(FetchDescriptor<LocalArtworkOverride>()), 0)
    }

    func testDetailFinishCorrectionKeepsTaskAuthorizationAndRejectsStaleClaim() async throws {
        let context = try makeDetailMetadataContext()
        let mutation = try CollectionStore(context: context).addScannedGraded(underlying: identifiedCard(),
            company: .psa, grade: .init(value: "10"), certificationNumber: nil,
            resolved: .init(variant: .normal, resolution: .userConfirmed))
        let id = try XCTUnwrap(mutation.activityID)
        let writer = await CollectionDetailWriter.makeBackground(modelContainer: context.container)
        do {
            try await writer.correctFinish(collectionKey: mutation.collectionKey, treatments: [], activityID: id,
                quantity: 2, variant: .reverse, shouldContinue: { true })
            XCTFail("A stale quantity claim cannot be corrected")
        } catch { XCTAssertEqual(error as? CollectionStoreError, .insufficientQuantity(mutation.collectionKey)) }
        XCTAssertEqual(try ModelContext(context.container).fetchCount(FetchDescriptor<InventoryEvent>()), 1)
        let enforced = CollectionWriteSerializer.enforcesOwnershipRule
        CollectionWriteSerializer.enforcesOwnershipRule = true
        defer { CollectionWriteSerializer.enforcesOwnershipRule = enforced }
        var attempts = 0
        try await CollectionExclusiveWrites.retryingIfRequired {
            attempts += 1
            try await writer.correctFinish(collectionKey: mutation.collectionKey, treatments: [], activityID: id,
                quantity: 1, variant: .reverse, shouldContinue: { true })
        }
        XCTAssertEqual(attempts, 2, "The real graded correction must retain task-bound authorization across the actor hop")
        try await writer.correctFinish(collectionKey: mutation.collectionKey, treatments: [], activityID: id,
            quantity: 1, variant: .reverse, shouldContinue: { true })
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).first?.variant, .reverse)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 1, "Repeating the same finish adds no quantity event")
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectionActivity>()).filter { $0.kind == .corrected }.count, 1)
    }

    func testQueuedDetailMetadataWritesRejectCancellationAndRetiredStorage() async throws {
        for action in ["artwork", "catalogArtwork", "finish", "marketplace"] {
            for cancel in [false, true] {
                let context = try makeDetailMetadataContext()
                let row = makeCollectedCard()
                row.game = CardGame.magic.rawValue
                row.userArtworkFilename = "legacy.png"
                context.insert(row)
                try context.save()
                let key = row.collectionKey
                let providerID = row.providerID
                let container = context.container
                let writer = await CollectionDetailWriter.makeBackground(modelContainer: container)
                let generation = CollectionStorageGeneration()
                generation.installReady(storeID: UUID())
                let shouldContinue = generation.continuation(for: try XCTUnwrap(generation.currentToken()))
                let locked = expectation(description: "Invalidated detail \(action)")
                let release = DispatchSemaphore(value: 0)
                let holder = Task.detached {
                    try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                        locked.fulfill()
                        return release.wait(timeout: .now() + 3) == .success
                    }
                }
                await fulfillment(of: [locked], timeout: 3)
                let data = try detailArtworkData()
                let filesBefore = CollectionArtworkStore.agedFilenames(olderThan: .distantFuture)
                let write = Task {
                    switch action {
                    case "artwork": _ = try await writer.saveArtwork(data: data, collectionKey: key, shouldContinue: shouldContinue)
                    case "catalogArtwork": try await writer.removeArtwork(collectionKey: key, shouldContinue: shouldContinue)
                    case "finish": try await writer.correctFinish(collectionKey: key, treatments: [], activityID: UUID(),
                        quantity: 1, variant: .reverse, shouldContinue: shouldContinue)
                    default: try await writer.updateMarketplaceLink("https://www.tcgplayer.com/product/1",
                        collectionKey: key, game: .magic, providerID: providerID, treatments: [], shouldContinue: shouldContinue)
                    }
                }
                await Task.yield()
                if cancel { write.cancel() } else { generation.suspend() }
                release.signal()
                do { try await write.value; XCTFail("Invalidated \(action) must not commit") }
                catch is CancellationError { }
                let released = try await holder.value
                XCTAssertTrue(released)
                let fresh = ModelContext(container)
                let saved = try XCTUnwrap(fresh.fetch(FetchDescriptor<CollectedCard>()).first)
                XCTAssertEqual(saved.userArtworkFilename, "legacy.png")
                XCTAssertNil(saved.tcgplayerURL)
                XCTAssertEqual(saved.variant, .normal)
                XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<LocalArtworkOverride>()), 0)
                XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 0)
                XCTAssertEqual(CollectionArtworkStore.agedFilenames(olderThan: .distantFuture), filesBefore)
            }
        }
    }

    private func makeDetailMetadataContext() throws -> ModelContext {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        self.container = container
        return container.mainContext
    }

    private func detailArtworkData() throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 100)).image { renderer in
            UIColor.systemBlue.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 80, height: 100))
        }
        return try XCTUnwrap(image.pngData())
    }

    func testSynchronousDetailMetadataWritesBlockMainActorUnderContention() async throws {
        for action in ["artwork", "catalogArtwork", "finish", "marketplace"] {
            let context = try makeContext()
            let mutation = try CollectionStore(context: context).add(identifiedCard(),
                resolved: .init(variant: .normal, resolution: .userConfirmed))
            let key = mutation.collectionKey
            let activityID = try XCTUnwrap(mutation.activityID)
            let container = context.container
            let locked = expectation(description: "Detail metadata contention: \(action)")
            let beginWait = DispatchSemaphore(value: 0)
            let heartbeat = DispatchSemaphore(value: 0)
            let holder = Task.detached {
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                    locked.fulfill()
                    guard beginWait.wait(timeout: .now() + 3) == .success else { return false }
                    return heartbeat.wait(timeout: .now() + .milliseconds(500)) == .success
                }
            }
            await fulfillment(of: [locked], timeout: 3)
            DispatchQueue.main.async { heartbeat.signal() }
            beginWait.signal()
            let started = Date.now
            let wroteOnMain = try CollectionWriteSerializer.perform(container: container, timeout: .mainThread) { fresh in
                let store = CollectionStore(context: fresh)
                if action == "finish" {
                    _ = try store.recordVariantCorrection(forCollectionKey: key,
                        to: .init(variant: .reverse, resolution: .userConfirmed), activityID: activityID, quantity: 1)
                } else {
                    let row = try XCTUnwrap(fresh.fetch(FetchDescriptor<CollectedCard>()).first)
                    if action == "marketplace" {
                        row.tcgplayerURL = "https://www.tcgplayer.com/product/1"
                    } else {
                        try CollectionArtworkStore.set(filename: action == "artwork" ? "fixture.png" : nil,
                            for: key, in: fresh)
                        if store.permitsSyncedMetadataWrite(for: row) { row.userArtworkFilename = nil }
                    }
                    try store.validatePendingGameWrites()
                    try fresh.save()
                }
                return Thread.isMainThread
            }
            let heartbeatRanWhileLocked = try await holder.value
            XCTAssertTrue(wroteOnMain)
            XCTAssertFalse(heartbeatRanWhileLocked)
            print("M04 detail \(action): mainThread=\(wroteOnMain), heartbeatDuringLock=\(heartbeatRanWhileLocked), elapsedMs=\(Date.now.timeIntervalSince(started) * 1000)")
        }
    }

    func testSynchronousUndoBannerRestoreBlocksMainActorUnderContention() async throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let mutation = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
        let snapshot = try store.remove(collectionKey: mutation.collectionKey)
        let container = context.container
        let locked = expectation(description: "Ownership lock ahead of banner undo")
        let beginWait = DispatchSemaphore(value: 0)
        let heartbeat = DispatchSemaphore(value: 0)
        let holder = Task.detached {
            try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                locked.fulfill()
                guard beginWait.wait(timeout: .now() + 3) == .success else { return false }
                return heartbeat.wait(timeout: .now() + .milliseconds(500)) == .success
            }
        }
        await fulfillment(of: [locked], timeout: 3)
        DispatchQueue.main.async { heartbeat.signal() }
        beginWait.signal()
        let started = Date.now
        let wroteOnMain = try CollectionWriteSerializer.perform(container: container, timeout: .mainThread) { fresh in
            try CollectionStore(context: fresh).restore(snapshot)
            return Thread.isMainThread
        }
        let heartbeatRanWhileLocked = try await holder.value
        XCTAssertTrue(wroteOnMain)
        XCTAssertFalse(heartbeatRanWhileLocked)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        print("M04 banner undo: mainThread=\(wroteOnMain), heartbeatDuringLock=\(heartbeatRanWhileLocked), elapsedMs=\(Date.now.timeIntervalSince(started) * 1000)")
    }

    func testBackgroundUndoBannerRestoreKeepsMainActorResponsiveAndUsesStoredSnapshot() async throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let mutation = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
        var snapshot = try store.remove(collectionKey: mutation.collectionKey)
        // The durable removal, rather than a stale UI copy, remains authoritative.
        snapshot.variant = .reverse
        let container = context.container
        let writer = await CollectionActivityWriter.makeBackground(modelContainer: container)
        let locked = expectation(description: "Contention ahead of background banner undo")
        let heartbeat = DispatchSemaphore(value: 0)
        let holder = Task.detached {
            try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                locked.fulfill()
                return heartbeat.wait(timeout: .now() + 2) == .success
            }
        }
        await fulfillment(of: [locked], timeout: 3)
        DispatchQueue.main.async { heartbeat.signal() }
        try await writer.restore(snapshot: snapshot, shouldContinue: { true })
        let heartbeatRanWhileLocked = try await holder.value
        XCTAssertTrue(heartbeatRanWhileLocked)
        do {
            try await writer.restore(snapshot: snapshot, shouldContinue: { true })
            XCTFail("The banner must not restore the same removal twice")
        } catch { XCTAssertTrue(error is CollectionStoreError) }
        let fresh = ModelContext(container)
        let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
        let activities = try fresh.fetch(FetchDescriptor<CollectionActivity>())
        let rows = try fresh.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(rows.map(\.quantity), [1])
        XCTAssertEqual(rows.first?.variant, .normal)
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(InventoryLedger.quantities(from: events)[mutation.collectionKey], 1)
        XCTAssertEqual(activities.filter { $0.kind == .restored }.count, 1)
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
    }

    func testBackgroundUndoBannerRestoreRejectsReacquiredAndExpiredRemovals() async throws {
        for expired in [false, true] {
            let context = try makeContext()
            let store = CollectionStore(context: context)
            let card = try identifiedCard()
            let mutation = try store.add(card, resolved: .init(variant: .normal, resolution: .userConfirmed))
            let snapshot = try store.remove(collectionKey: mutation.collectionKey)
            if expired {
                let removal = try XCTUnwrap(context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.kind == .removed })
                removal.occurredAt = Date(timeIntervalSinceNow: -CollectionActivity.restoreWindow - 1)
                try context.save()
            } else {
                _ = try store.add(card, resolved: .init(variant: .normal, resolution: .userConfirmed))
            }
            let writer = await CollectionActivityWriter.makeBackground(modelContainer: context.container)
            do {
                try await writer.restore(snapshot: snapshot, shouldContinue: { true })
                XCTFail("Stale banner restore must be refused")
            } catch {
                guard case .restoreConflict = error as? CollectionStoreError else {
                    return XCTFail("Unexpected restore refusal: \(error)")
                }
            }
            let fresh = ModelContext(context.container)
            XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), expired ? [] : [1])
            XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), expired ? 2 : 3)
            XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), expired ? 2 : 3)
        }
    }

    func testQueuedUndoBannerRestoreRejectsCancellationAndRetiredStorage() async throws {
        for cancel in [false, true] {
            let context = try makeContext()
            let store = CollectionStore(context: context)
            let mutation = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
            let snapshot = try store.remove(collectionKey: mutation.collectionKey)
            let container = context.container
            let writer = await CollectionActivityWriter.makeBackground(modelContainer: container)
            let generation = CollectionStorageGeneration()
            generation.installReady(storeID: UUID())
            let shouldContinue = generation.continuation(for: try XCTUnwrap(generation.currentToken()))
            let locked = expectation(description: "Ownership lock ahead of invalidated banner undo")
            let release = DispatchSemaphore(value: 0)
            let holder = Task.detached {
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                    locked.fulfill()
                    return release.wait(timeout: .now() + 3) == .success
                }
            }
            await fulfillment(of: [locked], timeout: 3)
            let write = Task { try await writer.restore(snapshot: snapshot, shouldContinue: shouldContinue) }
            await Task.yield()
            if cancel { write.cancel() } else { generation.suspend() }
            release.signal()
            do { try await write.value; XCTFail("Invalidated undo must not commit") }
            catch is CancellationError { }
            let released = try await holder.value
            XCTAssertTrue(released)
            let fresh = ModelContext(container)
            XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectedCard>()), 0)
            XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 2)
            XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 2)
        }
    }

    func testBackgroundHistoryWritesKeepMainActorResponsiveAndLedgerConsistent() async throws {
        for action in ["backfill", "remove", "restore", "correct"] {
            let context = try makeContext()
            let store = CollectionStore(context: context)
            let mutation = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
            let acquisitionID = try XCTUnwrap(mutation.activityID)
            var removalID: UUID?
            if action == "restore" {
                _ = try store.remove(activityID: acquisitionID)
                removalID = try context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.kind == .removed }?.id
            }
            let container = context.container
            let writer = await CollectionActivityWriter.makeBackground(modelContainer: container)
            XCTAssertTrue(writer.modelExecutor is BackgroundSerialModelExecutor)
            let locked = expectation(description: "Background history contention: \(action)")
            let heartbeat = DispatchSemaphore(value: 0)
            let holder = Task.detached {
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                    locked.fulfill()
                    return heartbeat.wait(timeout: .now() + 2) == .success
                }
            }
            await fulfillment(of: [locked], timeout: 3)
            DispatchQueue.main.async { heartbeat.signal() }
            var correctedPriceKey: String?
            switch action {
            case "backfill":
                try await writer.backfill(shouldContinue: { true })
                try await writer.backfill(shouldContinue: { true })
            case "remove":
                try await writer.remove(activityID: acquisitionID, quantity: 1, shouldContinue: { true })
            case "restore":
                try await writer.restore(activityID: XCTUnwrap(removalID), shouldContinue: { true })
            default:
                let result = try await writer.correct(collectionKey: mutation.collectionKey, treatments: [],
                    activityID: acquisitionID, quantity: 1, variant: .reverse,
                    catalogCard: identifiedCard(), shouldContinue: { true })
                let receipt = try XCTUnwrap(result)
                XCTAssertEqual(receipt.0.variant, .reverse)
                XCTAssertEqual(receipt.0.printingID, receipt.0.catalogID)
                XCTAssertEqual(receipt.input.game, .pokemon)
                XCTAssertEqual(receipt.collectionKey, try identifiedCard().collectionKey(variant: .reverse))
                correctedPriceKey = receipt.1
            }
            let heartbeatRanWhileLocked = try await holder.value
            XCTAssertTrue(heartbeatRanWhileLocked, action)
            let fresh = ModelContext(container)
            let rows = try fresh.fetch(FetchDescriptor<CollectedCard>())
            let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
            let activities = try fresh.fetch(FetchDescriptor<CollectionActivity>())
            XCTAssertEqual(events.count, action == "backfill" ? 1 : (action == "remove" ? 2 : 3), action)
            XCTAssertEqual(rows.reduce(0) { $0 + $1.quantity }, action == "remove" ? 0 : 1, action)
            XCTAssertEqual(events.reduce(0) { $0 + $1.deltaQuantity }, action == "remove" ? 0 : 1, action)
            XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty, action)
            if let correctedPriceKey { XCTAssertEqual(rows.first?.priceKey, correctedPriceKey) }
            if action == "backfill" { XCTAssertEqual(activities.count, 1) }
        }
    }

    func testBackgroundHistoryRejectsStaleRemovalAndRepeatedRestoreOrCorrection() async throws {
        let context = try makeContext()
        let mutation = try CollectionStore(context: context).add(identifiedCard(),
            resolved: .init(variant: .normal, resolution: .userConfirmed))
        let id = try XCTUnwrap(mutation.activityID)
        let writer = await CollectionActivityWriter.makeBackground(modelContainer: context.container)
        do {
            try await writer.remove(activityID: id, quantity: 2, shouldContinue: { true })
            XCTFail("A changed claim must be reviewed")
        } catch { XCTAssertEqual(error as? CollectionStoreError, .activityAlreadyResolved(id)) }
        try await writer.remove(activityID: id, quantity: 1, shouldContinue: { true })
        do {
            try await writer.remove(activityID: id, quantity: 1, shouldContinue: { true })
            XCTFail("A repeated removal must not commit")
        } catch { XCTAssertEqual(error as? CollectionStoreError, .activityAlreadyResolved(id)) }
        let fresh = ModelContext(context.container)
        let removalID = try XCTUnwrap(fresh.fetch(FetchDescriptor<CollectionActivity>()).first { $0.kind == .removed }?.id)
        try await writer.restore(activityID: removalID, shouldContinue: { true })
        do {
            try await writer.restore(activityID: removalID, shouldContinue: { true })
            XCTFail("A repeated restore must not commit")
        } catch {
            // The store can reject the resolved claim before or after its
            // existing-position preflight. Both refuse a second restoration.
            let failure = error as? CollectionStoreError
            XCTAssertTrue(failure == .activityAlreadyResolved(removalID)
                || failure == .restoreConflict("\(mutation.collectionKey) was acquired again"))
        }
        XCTAssertEqual(try ModelContext(context.container).fetchCount(FetchDescriptor<InventoryEvent>()), 3)
        let restored = ModelContext(context.container)
        let restoredClaim = try XCTUnwrap(restored.fetch(FetchDescriptor<CollectionActivity>()).first { $0.kind == .restored })
        let key = restoredClaim.collectionKey
        let corrected = try await writer.correct(collectionKey: key, treatments: [], activityID: restoredClaim.id,
            quantity: 1, variant: .reverse, catalogCard: identifiedCard(), shouldContinue: { true })
        XCTAssertNotNil(corrected)
        let before = try ModelContext(context.container).fetchCount(FetchDescriptor<InventoryEvent>())
        do {
            _ = try await writer.correct(collectionKey: key, treatments: [], activityID: restoredClaim.id,
                quantity: 1, variant: .reverse, catalogCard: identifiedCard(), shouldContinue: { true })
        } catch { /* Stale source identity is an honest failure, never another correction. */ }
        XCTAssertEqual(try ModelContext(context.container).fetchCount(FetchDescriptor<InventoryEvent>()), before)
    }

    func testBackgroundHistoryRejectsCanceledAndRetiredStorageWithoutMutation() async throws {
        let context = try makeContext()
        let mutation = try CollectionStore(context: context).add(identifiedCard(),
            resolved: .init(variant: .normal, resolution: .userConfirmed))
        let id = try XCTUnwrap(mutation.activityID)
        let writer = await CollectionActivityWriter.makeBackground(modelContainer: context.container)
        for action in ["backfill", "remove", "restore", "correct"] {
            do {
                switch action {
                case "backfill": try await writer.backfill(shouldContinue: { false })
                case "remove": try await writer.remove(activityID: id, quantity: 1, shouldContinue: { false })
                case "restore": try await writer.restore(activityID: id, shouldContinue: { false })
                default:
                    _ = try await writer.correct(collectionKey: mutation.collectionKey, treatments: [],
                        activityID: id, quantity: 1, variant: .reverse,
                        catalogCard: identifiedCard(), shouldContinue: { false })
                }
                XCTFail("Retired storage must reject \(action)")
            } catch is CancellationError { }
        }
        let canceled = Task { try await writer.backfill(shouldContinue: { true }) }
        canceled.cancel()
        do { try await canceled.value; XCTFail("Canceled work must not commit") }
        catch is CancellationError { }
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 1)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 1)
    }

    func testBackgroundHistoryKeepsTaskBoundAuthorizationAndLoadFailureState() async throws {
        let context = try makeContext()
        let writer = await CollectionActivityWriter.makeBackground(modelContainer: context.container)
        let enforced = CollectionWriteSerializer.enforcesOwnershipRule
        CollectionWriteSerializer.enforcesOwnershipRule = true
        defer { CollectionWriteSerializer.enforcesOwnershipRule = enforced }
        var attempts = 0
        try await CollectionExclusiveWrites.retryingIfRequired {
            attempts += 1
            try await writer.historyAuthorizationProbe()
        }
        XCTAssertEqual(attempts, 2)
        var state = CollectionActivityLogReadState()
        state.reload(activities: { [] }, cards: { [] }, inventoryEvents: { [] }, kind: nil, limit: 300)
        XCTAssertTrue(state.permitsActions)
        state.recordFailure(CollectionStoreError.collectionBusy)
        XCTAssertFalse(state.permitsActions)
        XCTAssertNotNil(state.snapshot)
        state.reload(activities: { [] }, cards: { [] }, inventoryEvents: { [] }, kind: nil, limit: 300)
        XCTAssertTrue(state.permitsActions)
    }

    func testQueuedHistoryWriteRechecksStorageGenerationAfterLockWait() async throws {
        let context = try makeContext()
        let mutation = try CollectionStore(context: context).add(identifiedCard(),
            resolved: .init(variant: .normal, resolution: .userConfirmed))
        let id = try XCTUnwrap(mutation.activityID)
        let container = context.container
        let writer = await CollectionActivityWriter.makeBackground(modelContainer: container)
        let generation = CollectionStorageGeneration()
        generation.installReady(storeID: UUID())
        let shouldContinue = generation.continuation(for: try XCTUnwrap(generation.currentToken()))
        let locked = expectation(description: "Ownership transaction ahead of retired history action")
        let release = DispatchSemaphore(value: 0)
        let holder = Task.detached {
            try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                locked.fulfill()
                return release.wait(timeout: .now() + 3) == .success
            }
        }
        await fulfillment(of: [locked], timeout: 3)
        let write = Task {
            try await writer.remove(activityID: id, quantity: 1, shouldContinue: shouldContinue)
        }
        await Task.yield()
        generation.suspend()
        release.signal()
        do { try await write.value; XCTFail("The queued write belongs to retired storage") }
        catch is CancellationError { }
        let released = try await holder.value
        XCTAssertTrue(released)
        let fresh = ModelContext(container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 1)
    }

    func testSynchronousHistoryWritesBlockMainActorUnderContention() async throws {
        for action in ["backfill", "remove", "restore", "correct"] {
            let context = try makeContext()
            let store = CollectionStore(context: context)
            let mutation = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
            let acquisitionID = try XCTUnwrap(mutation.activityID)
            var removalID: UUID?
            if action == "restore" {
                _ = try store.remove(activityID: acquisitionID)
                removalID = try context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.kind == .removed }?.id
            }
            let container = context.container
            let locked = expectation(description: "History contention: \(action)")
            let beginWait = DispatchSemaphore(value: 0)
            let heartbeat = DispatchSemaphore(value: 0)
            let holder = Task.detached {
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                    locked.fulfill()
                    guard beginWait.wait(timeout: .now() + 3) == .success else { return false }
                    return heartbeat.wait(timeout: .now() + .milliseconds(500)) == .success
                }
            }
            await fulfillment(of: [locked], timeout: 3)
            DispatchQueue.main.async { heartbeat.signal() }
            beginWait.signal()
            let started = Date.now
            let wroteOnMain = try CollectionWriteSerializer.perform(container: container, timeout: .mainThread) { fresh in
                let store = CollectionStore(context: fresh)
                switch action {
                case "backfill": try store.backfillExistingCollectionIfNeeded()
                case "remove": _ = try store.remove(activityID: acquisitionID)
                case "restore": try store.restore(activityID: XCTUnwrap(removalID))
                default:
                    _ = try store.recordVariantCorrection(forCollectionKey: mutation.collectionKey,
                        to: .init(variant: .reverse, resolution: .userConfirmed), activityID: acquisitionID, quantity: 1)
                }
                return Thread.isMainThread
            }
            let heartbeatRanWhileLocked = try await holder.value
            XCTAssertTrue(wroteOnMain)
            XCTAssertFalse(heartbeatRanWhileLocked)
            print("M04 history \(action): mainThread=\(wroteOnMain), heartbeatDuringLock=\(heartbeatRanWhileLocked), elapsedMs=\(Date.now.timeIntervalSince(started) * 1000)")
        }
    }

    func testSynchronousDetailQuantityWriteBlocksMainActorUnderContention() async throws {
        let context = try makeContext()
        let mutation = try CollectionStore(context: context).add(identifiedCard(),
            resolved: .init(variant: .normal, resolution: .userConfirmed))
        let container = context.container
        let locked = expectation(description: "Ownership lock held off-main")
        let beginWait = DispatchSemaphore(value: 0)
        let heartbeat = DispatchSemaphore(value: 0)
        let holder = Task.detached {
            try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                locked.fulfill()
                guard beginWait.wait(timeout: .now() + 3) == .success else { return false }
                return heartbeat.wait(timeout: .now() + .milliseconds(500)) == .success
            }
        }
        await fulfillment(of: [locked], timeout: 3)
        DispatchQueue.main.async { heartbeat.signal() }
        beginWait.signal()
        let started = Date.now
        // This is the synchronous serializer/store sequence used by detail's
        // persistQuantity before M04. An @MainActor Task cannot move it off-main.
        let wroteOnMain = try CollectionWriteSerializer.perform(container: container, timeout: .mainThread) {
            _ = try CollectionStore(context: $0).setQuantity(2,
                forCollectionKey: mutation.collectionKey, expectedCurrent: 1)
            return Thread.isMainThread
        }
        let heartbeatRanWhileLocked = try await holder.value
        XCTAssertTrue(wroteOnMain)
        XCTAssertFalse(heartbeatRanWhileLocked, "The queued main-actor heartbeat could not release the lock")
        print("M04 synchronous detail write: mainThread=\(wroteOnMain), heartbeatDuringLock=\(heartbeatRanWhileLocked), elapsedMs=\(Date.now.timeIntervalSince(started) * 1000)")
    }

    func testBackgroundDetailWritesKeepMainActorResponsiveAndPreserveRemovalUndo() async throws {
        for removing in [false, true] {
            let context = try makeContext()
            let mutation = try CollectionStore(context: context).add(identifiedCard(),
                resolved: .init(variant: .normal, resolution: .userConfirmed))
            let container = context.container
            let writer = await CollectionDetailWriter.makeBackground(modelContainer: container)
            XCTAssertTrue(writer.modelExecutor is BackgroundSerialModelExecutor)
            let isMain = try await writer.detailExecutionProbe()
            XCTAssertFalse(isMain)
            let locked = expectation(description: "Ownership lock held off-main")
            let heartbeat = DispatchSemaphore(value: 0)
            let holder = Task.detached {
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                    locked.fulfill()
                    return heartbeat.wait(timeout: .now() + 2) == .success
                }
            }
            await fulfillment(of: [locked], timeout: 3)
            DispatchQueue.main.async { heartbeat.signal() }
            var removed: RemovedCardSnapshot?
            if removing {
                removed = try await writer.remove(collectionKey: mutation.collectionKey, treatments: [],
                    expectedCurrent: 1, shouldContinue: { true })
            } else {
                let saved = try await writer.setQuantity(2, collectionKey: mutation.collectionKey,
                    treatments: [], expectedCurrent: 1, shouldContinue: { true })
                XCTAssertEqual(saved, 2)
            }
            let heartbeatRanWhileLocked = try await holder.value
            XCTAssertTrue(heartbeatRanWhileLocked, "Main-thread work must release contention while the write awaits")
            let fresh = ModelContext(container)
            let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
            XCTAssertEqual(events.count, 2, "Exactly one ownership mutation follows the acquisition")
            XCTAssertEqual(events.reduce(0) { $0 + $1.deltaQuantity }, removing ? 0 : 2)
            if let removed {
                XCTAssertTrue(try fresh.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) {
                    try CollectionStore(context: $0).restore(removed)
                }
                let restored = ModelContext(container)
                XCTAssertEqual(try restored.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
                XCTAssertEqual(try restored.fetch(FetchDescriptor<InventoryEvent>()).reduce(0) { $0 + $1.deltaQuantity }, 1)
            }
        }
    }

    func testBackgroundDetailWritesRejectStaleAndRepeatedActionsWithoutExtraEvents() async throws {
        let context = try makeContext()
        let mutation = try CollectionStore(context: context).add(identifiedCard(),
            resolved: .init(variant: .normal, resolution: .userConfirmed))
        let writer = await CollectionDetailWriter.makeBackground(modelContainer: context.container)
        _ = try await writer.setQuantity(2, collectionKey: mutation.collectionKey, treatments: [],
            expectedCurrent: 1, shouldContinue: { true })
        do {
            _ = try await writer.setQuantity(3, collectionKey: mutation.collectionKey, treatments: [],
                expectedCurrent: 1, shouldContinue: { true })
            XCTFail("A stale quantity intent must fail")
        } catch { XCTAssertEqual(error as? CollectionStoreError, .staleQuantity) }
        do {
            _ = try await writer.remove(collectionKey: mutation.collectionKey, treatments: [],
                expectedCurrent: 1, shouldContinue: { true })
            XCTFail("A queued removal must not delete newly added copies")
        } catch { XCTAssertEqual(error as? CollectionStoreError, .staleQuantity) }
        let removal = try await writer.remove(collectionKey: mutation.collectionKey, treatments: [],
            expectedCurrent: 2, shouldContinue: { true })
        XCTAssertEqual(removal.quantity, 2)
        do {
            _ = try await writer.remove(collectionKey: mutation.collectionKey, treatments: [],
                expectedCurrent: 2, shouldContinue: { true })
            XCTFail("A repeated removal must fail")
        } catch { XCTAssertEqual(error as? CollectionStoreError, .missingDestinationRow(mutation.collectionKey)) }
        let fresh = ModelContext(context.container)
        XCTAssertTrue(try fresh.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
        let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events.reduce(0) { $0 + $1.deltaQuantity }, 0)
    }

    func testBackgroundDetailWritesRejectCanceledOrRetiredStorageWork() async throws {
        let context = try makeContext()
        let mutation = try CollectionStore(context: context).add(identifiedCard(),
            resolved: .init(variant: .normal, resolution: .userConfirmed))
        let writer = await CollectionDetailWriter.makeBackground(modelContainer: context.container)
        for removing in [false, true] {
            do {
                if removing {
                    _ = try await writer.remove(collectionKey: mutation.collectionKey, treatments: [],
                        expectedCurrent: 1, shouldContinue: { false })
                } else {
                    _ = try await writer.setQuantity(2, collectionKey: mutation.collectionKey, treatments: [],
                        expectedCurrent: 1, shouldContinue: { false })
                }
                XCTFail("Retired storage must not receive queued work")
            } catch is CancellationError { }
        }
        let canceled = Task { @MainActor in
            try await writer.setQuantity(2, collectionKey: mutation.collectionKey, treatments: [],
                expectedCurrent: 1, shouldContinue: { true })
        }
        canceled.cancel()
        do { _ = try await canceled.value; XCTFail("Canceled write must not commit") }
        catch is CancellationError { }
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<InventoryEvent>()).count, 1)
    }

    func testBackgroundDetailWriterKeepsTaskBoundIdentityAuthorization() async throws {
        let context = try makeContext()
        let writer = await CollectionDetailWriter.makeBackground(modelContainer: context.container)
        let enforced = CollectionWriteSerializer.enforcesOwnershipRule
        CollectionWriteSerializer.enforcesOwnershipRule = true
        defer { CollectionWriteSerializer.enforcesOwnershipRule = enforced }
        var attempts = 0
        try await CollectionExclusiveWrites.retryingIfRequired {
            attempts += 1
            try await writer.detailAuthorizationProbe()
        }
        XCTAssertEqual(attempts, 2, "The actor hop must retain the retrying task's identity permit")
    }

    func testMissingReceiptRejectsStaleTapAndAbsoluteEditWithoutNegativeLedgerDelta() async throws {
        for target in [2, 9] { // plus and an absolute edit retain their original CAS intent
            let context = try makeContext()
            let mutation = try CollectionStore(context: context).add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
            let input = CollectionDetailQuantityState.Input(collectionKey: mutation.collectionKey,
                physicalQuantity: 1, logicalQuantity: 1, isLogicalConflict: false, treatments: [])
            var state = CollectionDetailQuantityState()
            let observed = state.expectedQuantity(for: input)
            XCTAssertNil(try state.validatedQuantity(for: input, observed: observed))
            // The initial read is pending while a sibling adds a separate row.
            await Task.yield()
            let sibling = ModelContext(context.container)
            let duplicate = makeCollectedCard(quantity: 4)
            sibling.insert(duplicate)
            let operation = UUID()
            _ = InventoryLedger(context: sibling).record(duplicate, kind: .acquire,
                source: .scan, deltaQuantity: 4, operationID: operation)
            _ = try CollectionStore(context: sibling).appendActivity(duplicate, source: .scan,
                kind: .added, deltaQuantity: 4, ledgerOperationIDs: [operation])
            try sibling.save()
            let reader = CollectionDetailQuantityReader(modelContainer: context.container)
            let value = try await reader.logicalQuantity(forAnyKey: mutation.collectionKey, magicTreatmentIDsRaw: [])
            let live = try XCTUnwrap(value)
            state.update(live, for: input)
            XCTAssertEqual(live, 5)
            XCTAssertThrowsError(try CollectionWriteSerializer.perform(container: context.container, timeout: .mainThread) {
                let validated = try state.validatedQuantity(for: input, observed: observed)
                let expected = try XCTUnwrap(validated)
                return try CollectionStore(context: $0).setQuantity(target,
                    forCollectionKey: mutation.collectionKey, expectedCurrent: expected)
            }) { error in
                guard case CollectionStoreError.staleQuantity = error else {
                    return XCTFail("Expected the newer read to reject the old intent, got \(error)")
                }
            }
            // Two subsequent taps use the refreshed receipt; the second write
            // races a stale absolute editor and must leave that editor rejected.
            for count in [6, 7] {
                let saved = try CollectionWriteSerializer.perform(container: context.container, timeout: .mainThread) {
                    let expected = try XCTUnwrap(state.validatedQuantity(for: input,
                        observed: state.expectedQuantity(for: input)))
                    return try CollectionStore(context: $0).setQuantity(count,
                        forCollectionKey: mutation.collectionKey, expectedCurrent: expected)
                }
                state.update(saved, for: input)
            }
            XCTAssertThrowsError(try CollectionWriteSerializer.perform(container: context.container, timeout: .mainThread) {
                try CollectionStore(context: $0).setQuantity(2, forCollectionKey: mutation.collectionKey, expectedCurrent: 5)
            })
            let verification = ModelContext(context.container)
            XCTAssertEqual(try verification.fetch(FetchDescriptor<CollectedCard>()).reduce(0) { $0 + $1.quantity }, 7)
            let events = try verification.fetch(FetchDescriptor<InventoryEvent>())
            XCTAssertEqual(InventoryLedger.quantities(from: events)[mutation.collectionKey], 7)
            XCTAssertFalse(events.contains { $0.deltaQuantity < 0 })
            let activities = try verification.fetch(FetchDescriptor<CollectionActivity>())
            XCTAssertEqual(activities.reduce(0) { $0 + $1.deltaQuantity }, 7)
        }
    }

    func testInitialQuantityReadAndWriteRaceRetainsStoreCAS() async throws {
        let context = try makeContext()
        let mutation = try CollectionStore(context: context).add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
        let reader = CollectionDetailQuantityReader(modelContainer: context.container)
        let value = try await reader.logicalQuantity(forAnyKey: mutation.collectionKey, magicTreatmentIDsRaw: [])
        let read = try XCTUnwrap(value)
        XCTAssertEqual(read, 1)
        _ = try CollectionWriteSerializer.perform(container: context.container, timeout: .mainThread) {
            try CollectionStore(context: $0).setQuantity(5, forCollectionKey: mutation.collectionKey, expectedCurrent: 1)
        }
        XCTAssertThrowsError(try CollectionWriteSerializer.perform(container: context.container, timeout: .mainThread) {
            try CollectionStore(context: $0).setQuantity(2, forCollectionKey: mutation.collectionKey, expectedCurrent: read)
        })
        let verification = ModelContext(context.container)
        XCTAssertEqual(try verification.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [5])
        XCTAssertEqual(try verification.fetch(FetchDescriptor<InventoryEvent>()).reduce(0) { $0 + $1.deltaQuantity }, 5)
        XCTAssertEqual(try verification.fetch(FetchDescriptor<CollectionActivity>()).reduce(0) { $0 + $1.deltaQuantity }, 5)
    }

    func testDetailQuantityInvalidatesWhenASiblingDuplicateArrivesAndCanStillBeEdited() async throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let mutation = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
        let original = try XCTUnwrap(store.card(forKey: mutation.collectionKey))
        let originalInput = CollectionDetailQuantityState.Input(collectionKey: original.collectionKey,
            physicalQuantity: 1, logicalQuantity: 1, isLogicalConflict: false, treatments: [])
        var state = CollectionDetailQuantityState()
        state.update(1, for: originalInput)
        let oldReadRevision = state.revision

        let siblingContext = ModelContext(context.container)
        let duplicate = makeCollectedCard(quantity: 2)
        duplicate.dateAdded = original.dateAdded.addingTimeInterval(1)
        siblingContext.insert(duplicate)
        let operationID = UUID()
        _ = InventoryLedger(context: siblingContext).record(duplicate, kind: .acquire,
            source: .scan, deltaQuantity: 2, operationID: operationID)
        _ = try CollectionStore(context: siblingContext).appendActivity(duplicate,
            source: .scan, kind: .added, deltaQuantity: 2, ledgerOperationIDs: [operationID])
        try siblingContext.save()

        let fresh = ModelContext(context.container)
        let projection = LogicalCollection.project(cards: try fresh.fetch(FetchDescriptor<CollectedCard>())) { $0.priceKey }
        let position = try XCTUnwrap(projection.byKey[mutation.collectionKey])
        XCTAssertEqual(position.representative.quantity, 1, "The original observed row did not change")
        let changedInput = CollectionDetailQuantityState.Input(collectionKey: mutation.collectionKey,
            physicalQuantity: position.representative.quantity, logicalQuantity: position.quantity,
            isLogicalConflict: position.physicalRowCount > 1, treatments: [])
        XCTAssertNotEqual(changedInput, originalInput, "Restart the detail task when only the logical total changes")
        XCTAssertEqual(state.displayedQuantity(for: changedInput), 3)
        XCTAssertNil(state.savedQuantity(for: changedInput), "Do not reuse the old compare-and-set value")

        let reader = CollectionDetailQuantityReader(modelContainer: context.container)
        let live = try await reader.logicalQuantity(forAnyKey: mutation.collectionKey, magicTreatmentIDsRaw: [])
        state.update(live, for: changedInput)
        XCTAssertFalse(state.update(1, for: originalInput, expectedRevision: oldReadRevision))
        let saved = try CollectionWriteSerializer.perform(container: context.container, timeout: .mainThread) {
            try CollectionStore(context: $0).setQuantity(4, forCollectionKey: mutation.collectionKey,
                expectedCurrent: XCTUnwrap(state.savedQuantity(for: changedInput)))
        }
        let beforeSaveReadRevision = state.revision
        state.update(saved, for: changedInput)
        XCTAssertFalse(state.update(3, for: changedInput, expectedRevision: beforeSaveReadRevision),
            "An older read must not overwrite the just-saved quantity")
        XCTAssertEqual(state.displayedQuantity(for: changedInput), 4)
        let verification = ModelContext(context.container)
        XCTAssertEqual(try verification.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [4])
        XCTAssertEqual(InventoryLedger.quantities(from: try verification.fetch(FetchDescriptor<InventoryEvent>()))[mutation.collectionKey], 4)
    }

    func testDetailQuantityInvalidatesWhenOnlyAnExistingDuplicateTotalChanges() {
        var state = CollectionDetailQuantityState()
        let first = CollectionDetailQuantityState.Input(collectionKey: "duplicate",
            physicalQuantity: 1, logicalQuantity: 3, isLogicalConflict: true, treatments: [])
        state.update(3, for: first)
        let changed = CollectionDetailQuantityState.Input(collectionKey: "duplicate",
            physicalQuantity: 1, logicalQuantity: 4, isLogicalConflict: true, treatments: [])
        XCTAssertNotEqual(first, changed)
        XCTAssertEqual(state.displayedQuantity(for: changed), 4)
        XCTAssertNil(state.savedQuantity(for: changed))
        let merged = CollectionDetailQuantityState.Input(collectionKey: "duplicate",
            physicalQuantity: 4, logicalQuantity: 4, isLogicalConflict: false, treatments: [])
        XCTAssertEqual(state.displayedQuantity(for: merged), 4)
        let merging = CollectionDetailQuantityState.Input(collectionKey: "duplicate",
            physicalQuantity: 4, logicalQuantity: 3, isLogicalConflict: true, treatments: [])
        XCTAssertEqual(state.displayedQuantity(for: merging), 4,
            "A lagging projection must not undo the merged row's saved count")
    }

    func testBlankLegacyActivityGameFallsBackWithoutChangingUnknownGames() {
        let activity = CollectionActivity(card: makeCollectedCard(quantity: 1), source: .scan)
        activity.gameRaw = ""
        XCTAssertEqual(activity.game, .pokemon)
        activity.gameRaw = "future-game"
        XCTAssertEqual(activity.game.rawValue, "future-game")
    }

    func testRemovedPokemonHistoryWithColonProviderIDRemainsWritable() throws {
        let context = try makeContext()
        let card = makeCollectedCard(quantity: 1)
        card.collectionKey = "csv:legacy-printing#normal"
        let activity = CollectionActivity(card: card, source: .csvImport)
        context.insert(activity)
        let event = InventoryEvent(operationID: UUID(), leg: nil, kind: .recordExisting,
            source: .csvImport, collectionKey: card.collectionKey, priceStorageKey: card.collectionKey,
            deltaQuantity: 1, occurredAt: .now, valuation: .unpriced)
        context.insert(event)
        XCTAssertNoThrow(try CollectionStore(context: context).validatePendingGameWrites())
        try context.save()
        activity.quantity = 2
        XCTAssertNoThrow(try CollectionStore(context: context).validatePendingGameWrites())
    }

    func testHistoryReadFailuresRetainOnlyCompleteSnapshotsAndDisableActionsUntilRetry() throws {
        enum ReadError: Error { case failed }
        let context = try makeContext()
        let card = makeCollectedCard(quantity: 3)
        let activity = CollectionActivity(card: card, source: .scan, quantity: 3)
        let later = CollectionActivity(card: card, source: .scan, quantity: 1)
        context.insert(activity)
        context.insert(later)
        try context.save()
        for failingRead in 0..<3 {
            for hasPrevious in [false, true] {
                var state = CollectionActivityLogReadState()
                if hasPrevious {
                    state.reload(activities: { [activity] }, cards: { [card] }, inventoryEvents: { [] }, kind: .added, limit: 1)
                    XCTAssertTrue(state.permitsActions)
                }
                state.reload(
                    activities: { if failingRead == 0 { throw ReadError.failed }; return [later, activity] },
                    cards: { if failingRead == 1 { throw ReadError.failed }; return [card] },
                    inventoryEvents: { if failingRead == 2 { throw ReadError.failed }; return [] },
                    kind: .removed, limit: 1
                )
                XCTAssertNotNil(state.errorMessage)
                XCTAssertFalse(state.permitsActions)
                XCTAssertEqual(state.snapshot?.activities.map(\.id), hasPrevious ? [activity.id] : nil)
                XCTAssertEqual(state.snapshot?.kind, hasPrevious ? .added : nil)
                state.reload(activities: { [later, activity] }, cards: { [card] }, inventoryEvents: { [] }, kind: nil, limit: 1)
                XCTAssertNil(state.errorMessage)
                XCTAssertTrue(state.permitsActions)
                XCTAssertEqual(state.snapshot?.activities.map(\.id), [later.id])
                XCTAssertEqual(state.snapshot?.hasMoreActivities, true)
                XCTAssertEqual(state.snapshot?.index.quantitiesByCollectionKey[card.collectionKey], 3)
            }
        }
    }

    func testGradedDetailSkipsResolvedNewestAcquisitionAndPreservesLegacyClaims() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            container = nil
            try? FileManager.default.removeItem(at: directory)
        }
        let context = try makeContext(storeURL: directory.appendingPathComponent("collection.sqlite"))
        let card = makeCollectedCard(quantity: 3)
        card.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let legacy = CollectionActivity(card: card, source: .scan, quantity: 3, occurredAt: start)
        legacy.deltaQuantity = 0
        legacy.resolvedQuantity = 2
        let newest = CollectionActivity(card: card, source: .scan, occurredAt: start.addingTimeInterval(2))
        newest.resolvedQuantity = newest.claimedQuantity
        let restored = CollectionActivity(card: card, source: .scan, quantity: 2,
                                          occurredAt: start.addingTimeInterval(1), kind: .restored)
        restored.resolvedQuantity = 1
        for activity in [legacy, newest, restored] { context.insert(activity) }
        try context.save()
        let descriptor = CollectionCardDetailView.gradedAcquisitionDescriptor(for: card.collectionKey)
        XCTAssertEqual(try context.fetch(descriptor).first?.id, restored.id)
        restored.resolvedQuantity = 2
        try context.save()
        XCTAssertEqual(try context.fetch(descriptor).first?.id, legacy.id)
        legacy.resolvedQuantity = 3
        try context.save()
        XCTAssertTrue(try context.fetch(descriptor).isEmpty)
        restored.deltaQuantity = 0
        restored.resolvedQuantity = 0
        try context.save()
        XCTAssertTrue(try context.fetch(descriptor).isEmpty, "zero-delta restored rows have no legacy claim")
    }

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    func testZeroQuantityRemovesLastCopyAndCanBeRestoredFromHistory() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let added = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
        XCTAssertEqual(try store.setQuantity(0, forCollectionKey: added.collectionKey, expectedCurrent: 1), 0)
        XCTAssertTrue(try context.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
        let removal = try XCTUnwrap(context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.kind == .removed })
        XCTAssertNil(removal.dispositionKind)
        XCTAssertEqual(removal.signedQuantity, -1)
        XCTAssertNotNil(removal.removalSnapshotData)
        try store.restore(activityID: removal.id)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(events.reduce(0) { $0 + $1.deltaQuantity }, 1)
        XCTAssertTrue(CollectionActivity.integrityDefects(
            activities: try context.fetch(FetchDescriptor<CollectionActivity>()), events: events).isEmpty)
    }

    func testZeroQuantityRejectsStaleAndNegativeIntents() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let added = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
        _ = try store.setQuantity(2, forCollectionKey: added.collectionKey, expectedCurrent: 1)
        XCTAssertThrowsError(try store.setQuantity(0, forCollectionKey: added.collectionKey, expectedCurrent: 1)) {
            XCTAssertEqual($0 as? CollectionStoreError, .staleQuantity)
        }
        XCTAssertThrowsError(try store.setQuantity(-1, forCollectionKey: added.collectionKey, expectedCurrent: 2))
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [2])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<InventoryEvent>()), 2)
    }

    func testDispositionPartialSaleAndFullTradePersistAfterLastCopyLeaves() async throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let added = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
        _ = try store.setQuantity(3, forCollectionKey: added.collectionKey, expectedCurrent: 1)
        let writer = await CollectionDetailWriter.makeBackground(modelContainer: context.container)
        let sale = try await writer.remove(collectionKey: added.collectionKey, treatments: [], expectedCurrent: 3,
            quantity: 2, disposition: .init(kind: .sold, saleTotal: Money(tenThousandths: 123_400), note: "  Card show  "),
            shouldContinue: { true })
        XCTAssertEqual(sale.quantity, 2)
        var fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        _ = try await writer.remove(collectionKey: added.collectionKey, treatments: [], expectedCurrent: 1,
            quantity: 1, disposition: .init(kind: .traded, note: "Received a foil Eevee"), shouldContinue: { true })
        fresh = ModelContext(context.container)
        XCTAssertTrue(try fresh.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
        let activities = try fresh.fetch(FetchDescriptor<CollectionActivity>())
        let sold = try XCTUnwrap(activities.first { $0.dispositionKind == .sold })
        XCTAssertEqual(sold.saleTotal?.tenThousandths, 123_400)
        XCTAssertEqual(sold.dispositionNote, "Card show")
        XCTAssertEqual(sold.signedQuantity, -2)
        XCTAssertEqual(sold.name, "Eevee")
        let traded = try XCTUnwrap(activities.first { $0.dispositionKind == .traded })
        XCTAssertNil(traded.saleTotal)
        XCTAssertEqual(traded.dispositionNote, "Received a foil Eevee")
        let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(events.reduce(0) { $0 + $1.deltaQuantity }, 0)
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PriceRecord>()), 0,
                       "Personal sale prices must never overwrite market prices")
    }

    func testDispositionRestoreRetainsSaleDetailsAndBalancesPartialRemoval() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let added = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
        _ = try store.setQuantity(3, forCollectionKey: added.collectionKey, expectedCurrent: 1)
        let snapshot = try store.remove(collectionKey: added.collectionKey, expectedCurrent: 3, quantity: 2,
            disposition: .init(kind: .sold, saleTotal: .zero, note: "Giveaway"))
        try store.restore(snapshot)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [3])
        let sale = try XCTUnwrap(context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.dispositionKind == .sold })
        XCTAssertTrue(sale.isResolved)
        XCTAssertEqual(sale.saleTotal, .zero)
        XCTAssertEqual(sale.dispositionNote, "Giveaway")
        XCTAssertThrowsError(try store.restore(snapshot))
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).reduce(0) { $0 + $1.deltaQuantity }, 3)
    }

    func testPartialSaleDoesNotOfferTheRemainingClaimAsCorrectableLineage() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let added = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .imported),
            source: .csvImport, quantity: 10)
        _ = try store.remove(collectionKey: added.collectionKey, quantity: 2,
            disposition: .init(kind: .sold, saleTotal: .zero))
        let acquisition = try XCTUnwrap(context.fetch(FetchDescriptor<CollectionActivity>())
            .first { $0.id == added.activityID })
        XCTAssertEqual(acquisition.claimedQuantity, 10)
        XCTAssertEqual(acquisition.remainingQuantity, 8)
        XCTAssertTrue(store.hasValidLineage(acquisition.ledgerOperationIDs,
            for: added.collectionKey, quantity: acquisition.claimedQuantity))
        XCTAssertFalse(store.hasValidLineage(acquisition.ledgerOperationIDs,
            for: added.collectionKey, quantity: acquisition.remainingQuantity))
        let row = try XCTUnwrap(store.card(forKey: added.collectionKey))
        XCTAssertThrowsError(try store.recordVariantCorrection(for: row,
            to: .init(variant: .reverse, resolution: .userConfirmed),
            activityID: acquisition.id, quantity: acquisition.remainingQuantity))
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [8])
        let activities = try fresh.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.count, 2)
        XCTAssertEqual(activities.first { $0.dispositionKind == .sold }?.saleTotal, .zero)
        let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
    }

    func testRemovalSnapshotSharesHistoryDeadlineAndOlderJSONStillRestores() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let added = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
        let snapshot = try store.remove(collectionKey: added.collectionKey)
        let removal = try XCTUnwrap(context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.kind == .removed })
        XCTAssertEqual(snapshot.removedAt, removal.occurredAt)
        XCTAssertEqual(snapshot.restoreExpiresAt, removal.occurredAt.addingTimeInterval(CollectionActivity.restoreWindow))
        let encoded = try JSONEncoder().encode(snapshot)
        let roundTrip = try JSONDecoder().decode(RemovedCardSnapshot.self, from: encoded)
        XCTAssertEqual(roundTrip.restoreExpiresAt, snapshot.restoreExpiresAt)

        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacyJSON.removeValue(forKey: "removedAt")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)
        let legacy = try JSONDecoder().decode(RemovedCardSnapshot.self, from: legacyData)
        XCTAssertNil(legacy.removedAt)
        removal.removalSnapshotData = legacyData
        try context.save()
        try store.restore(legacy)
        XCTAssertEqual(store.card(forKey: added.collectionKey)?.quantity, 1)
        XCTAssertTrue(CollectionActivity.integrityDefects(
            activities: try context.fetch(FetchDescriptor<CollectionActivity>()),
            events: try context.fetch(FetchDescriptor<InventoryEvent>())).isEmpty)
    }

    func testLegacyRemovalWithoutLedgerLinkCanStillRestoreAnAbsentRow() throws {
        let context = try makeContext()
        let card = makeCollectedCard()
        let snapshot = RemovedCardSnapshot(card: card)
        let acquisition = CollectionActivity(card: card, source: .scan)
        let removal = CollectionActivity(card: card, source: .correction, kind: .removed,
            deltaQuantity: -1, removalSnapshotData: try JSONEncoder().encode(snapshot))
        context.insert(acquisition)
        context.insert(removal)
        try context.save()
        let store = CollectionStore(context: context)
        try store.restore(removal)
        XCTAssertEqual(store.card(forKey: card.collectionKey)?.quantity, 1)
        XCTAssertTrue(CollectionActivity.integrityDefects(
            activities: try context.fetch(FetchDescriptor<CollectionActivity>()),
            events: try context.fetch(FetchDescriptor<InventoryEvent>())).isEmpty)
    }

    func testDispositionInvalidOrStaleRequestDoesNotRecordTransaction() async throws {
        let context = try makeContext()
        let added = try CollectionStore(context: context).add(identifiedCard(),
            resolved: .init(variant: .normal, resolution: .userConfirmed))
        let writer = await CollectionDetailWriter.makeBackground(modelContainer: context.container)
        for (expected, quantity, details) in [
            (2, 1, CollectionDisposition(kind: .sold)),
            (1, 2, CollectionDisposition(kind: .traded)),
            (1, 0, CollectionDisposition(kind: .sold)),
            (1, 1, CollectionDisposition(kind: .sold, saleTotal: Money(tenThousandths: -1))),
            (1, 1, CollectionDisposition(kind: .traded, saleTotal: .zero))
        ] {
            do {
                _ = try await writer.remove(collectionKey: added.collectionKey, treatments: [], expectedCurrent: expected,
                    quantity: quantity, disposition: details, shouldContinue: { true })
                XCTFail("Invalid request must fail")
            } catch { }
        }
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 1)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 1)
    }

    func testDispositionFailedSaveRollsBackQuantityLedgerAndPersonalRecord() throws {
        let context = try makeContext()
        let added = try CollectionStore(context: context).add(identifiedCard(),
            resolved: .init(variant: .normal, resolution: .userConfirmed))
        enum SaveFailure: Error { case injected }
        let store = CollectionStore(context: context, beforeSaveForTesting: { _ in throw SaveFailure.injected })
        XCTAssertThrowsError(try store.remove(collectionKey: added.collectionKey, expectedCurrent: 1,
            disposition: .init(kind: .sold, saleTotal: Money(tenThousandths: 50_000))))
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 1)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 1)
    }

    func testDispositionSurvivesDiskStoreReopenWithoutOwnedCard() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("collection.sqlite")
        do {
            let context = try makeContext(storeURL: url)
            let store = CollectionStore(context: context)
            let added = try store.add(identifiedCard(), resolved: .init(variant: .normal, resolution: .userConfirmed))
            _ = try store.remove(collectionKey: added.collectionKey, expectedCurrent: 1,
                disposition: .init(kind: .sold, saleTotal: Money(tenThousandths: 125_000), note: "Local sale"))
        }
        container = nil
        let reopened = try makeContext(storeURL: url)
        XCTAssertTrue(try reopened.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
        let sale = try XCTUnwrap(reopened.fetch(FetchDescriptor<CollectionActivity>()).first { $0.dispositionKind == .sold })
        XCTAssertEqual(sale.saleTotal?.tenThousandths, 125_000)
        XCTAssertEqual(sale.dispositionNote, "Local sale")
        XCTAssertEqual(sale.actionLabel, "Sold")
    }

    func testDispositionAmountParsingIsExactOptionalAndLocaleAware() throws {
        let us = Locale(identifier: "en_US")
        let de = Locale(identifier: "de_DE")
        XCTAssertNil(try CollectionDisposition.parseSaleTotal("  ", locale: us))
        XCTAssertEqual(try CollectionDisposition.parseSaleTotal("0", locale: us), .zero)
        XCTAssertEqual(try CollectionDisposition.parseSaleTotal("12.34", locale: us)?.tenThousandths, 123_400)
        XCTAssertEqual(try CollectionDisposition.parseSaleTotal("12,34", locale: de)?.tenThousandths, 123_400)
        XCTAssertEqual(try CollectionDisposition.parseSaleTotal(".50", locale: us)?.tenThousandths, 5_000)
        for identifier in ["ar_EG", "fa_IR", "bn_BD"] {
            let locale = Locale(identifier: identifier)
            let localized = 12.34.formatted(.number.precision(.fractionLength(2)).locale(locale))
            XCTAssertEqual(try CollectionDisposition.parseSaleTotal(localized, locale: locale)?.tenThousandths, 123_400, identifier)
            let excessPrecision = 12.345.formatted(.number.precision(.fractionLength(3)).locale(locale))
            XCTAssertThrowsError(try CollectionDisposition.parseSaleTotal(excessPrecision, locale: locale), identifier)
        }
        XCTAssertEqual(try CollectionDisposition.parseSaleTotal("١2.٣4", locale: us)?.tenThousandths, 123_400)
        for text in ["-1", "12abc", "NaN", "12.345", "1,000", ".", "1.2.3", "999999999999999999999", "²", "Ⅳ", "1e3"] {
            XCTAssertThrowsError(try CollectionDisposition.parseSaleTotal(text, locale: us), text)
        }
    }

    func testFilteredHistoryFindsEntriesBeyondTheUnfilteredPage() throws {
        let context = try makeContext()
        let card = makeCollectedCard()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for index in 0..<305 {
            context.insert(CollectionActivity(
                card: card, source: .scan,
                occurredAt: start.addingTimeInterval(Double(index + 1)), kind: .added
            ))
        }
        for index in 0..<3 {
            context.insert(CollectionActivity(
                card: card, source: .scan,
                occurredAt: start.addingTimeInterval(Double(-index)), kind: .removed
            ))
        }
        try context.save()
        let filtered = try context.fetch(
            CollectionActivityLogView.activityDescriptor(kind: .removed, limit: 2)
        )
        XCTAssertEqual(filtered.count, 2)
        XCTAssertTrue(filtered.allSatisfy { $0.kind == .removed })
        XCTAssertEqual(filtered.first?.occurredAt, start)
        XCTAssertEqual(try context.fetch(
            CollectionActivityLogView.activityDescriptor(kind: .removed, limit: 4)
        ).count, 3)
        XCTAssertEqual(try context.fetch(
            CollectionActivityLogView.activityDescriptor(kind: nil, limit: 300)
        ).count, 300)
    }

    func testAddRemoveRestoreKeepsCollectionLedgerAndHistoryInAgreement() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try identifiedCard()

        _ = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        let stored = try XCTUnwrap(store.card(forKey: card.collectionKey(variant: .normal)))
        let snapshot = try store.remove(stored)
        try store.restore(snapshot)

        let restored = try XCTUnwrap(store.card(forKey: snapshot.collectionKey))
        XCTAssertEqual(restored.quantity, snapshot.quantity)

        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.count, 3)
        XCTAssertEqual(activities.filter { $0.kind == .added }.count, 1)
        XCTAssertEqual(activities.filter { $0.kind == .removed }.count, 1)
        XCTAssertEqual(activities.filter { $0.kind == .restored }.count, 1)

        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(
            InventoryLedger.quantities(from: events),
            [snapshot.collectionKey: snapshot.quantity]
        )
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
    }

    func testReaddingResolvedPokemonFillsMissingArtworkOnExistingCollectionRow() throws {
        let context = try makeContext()
        let existing = makeCollectedCard()
        context.insert(existing)
        try context.save()

        _ = try CollectionStore(context: context).add(
            identifiedCard(),
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )

        XCTAssertEqual(existing.quantity, 2)
        XCTAssertEqual(existing.imageURL, "https://assets.tcgdex.net/en/sv/sv08.5/074")
        XCTAssertEqual(existing.thumbnailURL, "https://assets.tcgdex.net/en/sv/sv08.5/074/low.png")
    }

    func testLegacyAliasCacheIsSharedAndInvalidatedAfterCollectionMutation() throws {
        let context = try makeContext()
        let legacyStore = CollectionStore(context: context)
        let mutationStore = CollectionStore(context: context)
        let card = try magicIdentifiedCard()
        let canonicalKey = card.collectionKey(variant: .foil)
        let legacyKey = try XCTUnwrap(
            MagicTreatmentKeyCodec.legacyCollectionKeys(for: canonicalKey).first
        )

        XCTAssertNil(try legacyStore.card(forAnyKey: legacyKey))

        _ = try mutationStore.add(
            card,
            resolved: ResolvedVariant(variant: .foil, resolution: .userConfirmed),
            source: .scan
        )

        let resolved = try XCTUnwrap(try legacyStore.card(forAnyKey: legacyKey))
        XCTAssertEqual(resolved.collectionKey, canonicalKey)
        XCTAssertEqual(resolved.quantity, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectionActivity>()).count, 1)
    }

    func testLegacyAliasCacheInvalidatesAfterRemoteCanonicalRowDelivery() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try magicIdentifiedCard()
        let canonicalKey = card.collectionKey(variant: .foil)
        let legacyKey = try XCTUnwrap(
            MagicTreatmentKeyCodec.legacyCollectionKeys(for: canonicalKey).first
        )

        // The first lookup memoizes the absence a device sees before the
        // CloudKit batch arrives.
        XCTAssertNil(try store.card(forAnyKey: legacyKey))

        // Deliver the canonical row without using a CollectionStore mutation
        // path. This is the shape of a remote change that cannot invalidate
        // the cache through commit().
        context.insert(
            CollectedCard(
                card: card,
                resolved: ResolvedVariant(
                    variant: .foil,
                    resolution: .userConfirmed
                )
            )
        )
        try context.save()
        XCTAssertNil(
            try store.card(forAnyKey: legacyKey),
            "the negative memo must remain stale until the observer clears it"
        )

        // This is the settled PortfolioInputObserver path after the synced
        // row changes the @Query-backed input identity.
        CollectionStore(context: context).invalidateIdentityAliasCache()

        let resolved = try XCTUnwrap(try store.card(forAnyKey: legacyKey))
        XCTAssertEqual(resolved.collectionKey, canonicalKey)
        XCTAssertEqual(resolved.quantity, 1)
    }

    func testUndoLeavesOriginalActivityAndAppendsAnUndoneEntry() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let mutation = try store.add(
            identifiedCard(),
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )

        try store.undo(mutation)

        XCTAssertNil(store.card(forKey: mutation.collectionKey))
        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.count, 2)
        XCTAssertEqual(activities.filter { $0.kind == .added }.count, 1)
        XCTAssertEqual(activities.filter { $0.kind == .undone }.count, 1)
        XCTAssertEqual(
            activities.first { $0.id == mutation.activityID }?.resolvedQuantity,
            1
        )

        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertTrue(InventoryLedger.quantities(from: events).isEmpty)
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
    }

    func testCorrectingOneEntryLeavesSiblingEntriesUntouched() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try identifiedCard()
        let normalKey = card.collectionKey(variant: .normal)
        var mutations: [CollectionMutation] = []

        for _ in 0..<3 {
            mutations.append(
                try store.add(
                    card,
                    resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
                    source: .scan
                )
            )
        }

        let targetID = try XCTUnwrap(mutations[1].activityID)
        let target = try XCTUnwrap(
            try context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.id == targetID }
        )
        let normalRow = try XCTUnwrap(store.card(forKey: normalKey))
        normalRow.tcgplayerProductID = "111"
        normalRow.tcgplayerURL = "https://www.tcgplayer.com/product/111"
        normalRow.justTCGCardID = "outgoing-product"
        let correction = try XCTUnwrap(
            try store.recordVariantCorrection(
                for: normalRow,
                to: ResolvedVariant(variant: .reverse, resolution: .userConfirmed),
                activityID: target.id,
                quantity: 1
            )
        )

        let correctedKey = correction.collectionKey
        XCTAssertEqual(store.card(forKey: normalKey)?.quantity, 2)
        XCTAssertEqual(store.card(forKey: correctedKey)?.quantity, 1)
        XCTAssertNil(store.card(forKey: correctedKey)?.tcgplayerProductID)
        XCTAssertNil(store.card(forKey: correctedKey)?.tcgplayerURL)
        XCTAssertNil(store.card(forKey: correctedKey)?.justTCGCardID)
        XCTAssertEqual(store.card(forKey: normalKey)?.tcgplayerProductID, "111")

        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.count, 4)
        let siblingKeys = activities
            .filter { $0.kind == .added && $0.id != target.id }
            .map(\.collectionKey)
        XCTAssertEqual(siblingKeys.count, 2)
        XCTAssertEqual(Set(siblingKeys), Set([normalKey]))
        XCTAssertEqual(target.collectionKey, correctedKey)
        XCTAssertEqual(activities.filter { $0.kind == .corrected }.count, 1)

        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(
            InventoryLedger.quantities(from: events),
            [normalKey: 2, correctedKey: 1]
        )
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
    }

    func testFinishCorrectionRejectsEditionWithoutChangingIdentityOrLedger() throws {
        let printRuns: [PokemonPrintRun?] = [nil, .unlimited, .firstEdition]
        for printRun in printRuns {
            let context = try makeContext()
            let store = CollectionStore(context: context)
            let payload = """
            {"id":"base1-1","localId":"1","name":"Alakazam",
             "set":{"id":"base1","name":"Base Set","cardCount":{"total":102,"official":102}},
             "variants":{"normal":true,"holo":true,"reverse":false,"firstEdition":true}}
            """
            let vintage = IdentifiedCard.pokemon(try JSONDecoder().decode(TCGdexCard.self,
                from: Data(payload.utf8)), setCode: "BS")
            let added = try store.add(vintage,
                resolved: .init(variant: .normal, resolution: .userConfirmed),
                pokemonPrintRun: printRun)
            let row = try XCTUnwrap(store.card(forKey: added.collectionKey))
            XCTAssertEqual(row.pokemonPrintRun, printRun)
            let priceKey = row.priceKey
            for edition in [PhysicalVariant.firstEdition,
                            .init(id: PhysicalVariant.firstEdition.id, label: "Legacy edition label")] {
                XCTAssertThrowsError(try store.recordVariantCorrection(for: row,
                    to: .init(variant: edition, resolution: .userConfirmed),
                    activityID: XCTUnwrap(added.activityID), quantity: 1))
            }

            let saved = try XCTUnwrap(store.card(forKey: added.collectionKey))
            XCTAssertEqual(saved.variant, .normal)
            XCTAssertEqual(saved.pokemonPrintRun, printRun)
            XCTAssertEqual(saved.priceKey, priceKey)
            XCTAssertEqual(saved.quantity, 1)
            let events = try context.fetch(FetchDescriptor<InventoryEvent>())
            let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
            XCTAssertEqual(events.count, 1)
            XCTAssertEqual(activities.count, 1)
            XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
        }
    }

    func testNormalReverseCardCannotBeCorrectedToMasterBall() async throws {
        let context = try makeContext()
        let catalogCard = IdentifiedCard.pokemon(try JSONDecoder().decode(TCGdexCard.self, from: Data(#"""
            {"id":"sv02-007","localId":"007","name":"Tropius",
             "set":{"id":"sv02","name":"Paldea Evolved","cardCount":{"total":279,"official":193}},
             "variants":{"normal":true,"holo":false,"reverse":true,"firstEdition":false}}
            """#.utf8)), setCode: "PAL")
        let store = CollectionStore(context: context)
        let added = try store.add(catalogCard, resolved: .init(variant: .normal, resolution: .userConfirmed))
        let activityID = try XCTUnwrap(added.activityID)
        let row = try XCTUnwrap(store.card(forKey: added.collectionKey))
        XCTAssertEqual(Set(CollectionActivityEditor.correctionOptions(for: row, catalogCard: catalogCard)), Set([.normal, .reverse]))
        XCTAssertEqual(CollectionActivityEditor.correctionOptions(for: row, catalogCard: nil), [.normal])
        XCTAssertEqual(CollectionActivityEditor.correctionOptions(for: row, catalogCard: try identifiedCard()), [.normal])

        let writer = await CollectionActivityWriter.makeBackground(modelContainer: context.container)
        for evidence in [catalogCard, try identifiedCard()] {
            do {
                _ = try await writer.correct(collectionKey: added.collectionKey, treatments: [],
                    activityID: activityID, quantity: 1, variant: .masterBall,
                    catalogCard: evidence, shouldContinue: { true })
                XCTFail("An unsupported finish or another printing's evidence must not authorize a correction")
            } catch CatalogLookupError.invalidPrintingChoice {
            } catch {
                XCTFail("Unexpected correction error: \(error)")
            }
        }
        let fresh = ModelContext(context.container)
        let saved = try XCTUnwrap(fresh.fetch(FetchDescriptor<CollectedCard>()).first)
        XCTAssertEqual(saved.collectionKey, added.collectionKey)
        XCTAssertEqual(saved.variant, .normal)
        XCTAssertEqual(saved.quantity, 1)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectedCard>()), 1)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<InventoryEvent>()), 1)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 1)

        let corrected = try await writer.correct(collectionKey: added.collectionKey, treatments: [],
            activityID: activityID, quantity: 1, variant: .reverse,
            catalogCard: catalogCard, shouldContinue: { true })
        XCTAssertEqual(corrected?.0.variant, .reverse)

        // Existing bad/legacy data remains visible so the user can repair it.
        let legacy = makeCollectedCard()
        legacy.providerID = catalogCard.providerID
        legacy.variantID = PhysicalVariant.masterBall.id
        legacy.variantLabel = PhysicalVariant.masterBall.label
        XCTAssertEqual(Set(CollectionActivityEditor.correctionOptions(for: legacy, catalogCard: catalogCard)),
                       Set([.normal, .reverse, .masterBall]))
    }

    func testFinishCorrectionSummaryRetainsHyphenatedSetsAndImportedCatalogIdentity() {
        let row = makeCollectedCard()
        row.providerID = "30th-c-001"
        var summary = CollectionActivityEditor.correctionSummary(for: row)
        XCTAssertEqual(summary.setID.providerID, "30th-c")
        XCTAssertEqual(summary.providerID, "30th-c-001")

        row.providerID = "csv:legacy-import"
        row.catalogProviderID = "30th-c-001"
        summary = CollectionActivityEditor.correctionSummary(for: row, catalogGeneration: "test-generation")
        XCTAssertEqual(summary.setID.providerID, "30th-c")
        XCTAssertEqual(summary.providerID, "30th-c-001")
        XCTAssertEqual(summary.catalogGeneration, "test-generation")
    }

    func testCorrectionMergeKeepsIndependentlyBoundDestination() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try identifiedCard()
        let original = try store.add(card, resolved: .init(variant: .normal, resolution: .userConfirmed))
        let destination = try store.add(card, resolved: .init(variant: .reverse, resolution: .userConfirmed))
        let from = try XCTUnwrap(store.card(forKey: original.collectionKey))
        from.tcgplayerProductID = "111"
        from.justTCGCardID = "outgoing"
        let to = try XCTUnwrap(store.card(forKey: destination.collectionKey))
        to.tcgplayerProductID = "222"
        to.justTCGCardID = "verified-destination"
        to.justTCGVariantID = "verified-reverse"
        let date = to.dateAdded
        _ = try store.recordVariantCorrection(for: from, to: .init(variant: .reverse, resolution: .userConfirmed),
            activityID: XCTUnwrap(original.activityID), quantity: 1)
        let merged = try XCTUnwrap(store.card(forKey: destination.collectionKey))
        XCTAssertEqual(merged.quantity, 2)
        XCTAssertEqual(merged.tcgplayerProductID, "222")
        XCTAssertEqual(merged.justTCGCardID, "verified-destination")
        XCTAssertEqual(merged.justTCGVariantID, "verified-reverse")
        XCTAssertEqual(merged.dateAdded, date)
    }

    func testRepeatingCorrectionTapDoesNotAppendAnotherMutation() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try identifiedCard()
        let mutation = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        let activityID = try XCTUnwrap(mutation.activityID)
        let normalRow = try XCTUnwrap(store.card(forKey: mutation.collectionKey))
        let corrected = try XCTUnwrap(
            try store.recordVariantCorrection(
                for: normalRow,
                to: ResolvedVariant(variant: .reverse, resolution: .userConfirmed),
                activityID: activityID,
                quantity: 1
            )
        )
        let activityCount = try context.fetch(FetchDescriptor<CollectionActivity>()).count
        let eventCount = try context.fetch(FetchDescriptor<InventoryEvent>()).count
        let reverseRow = try XCTUnwrap(store.card(forKey: corrected.collectionKey))

        let repeated = try store.recordVariantCorrection(
            for: reverseRow,
            to: ResolvedVariant(variant: .reverse, resolution: .userConfirmed),
            activityID: activityID,
            quantity: 1
        )
        XCTAssertNil(repeated)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectionActivity>()).count, activityCount)
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).count, eventCount)
    }

    func testCatalogFinishRepairRekeysActivitiesWritesNewPriceAndIsIdempotent() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let staleCard = celebrationCard(variant: .normal)
        for _ in 0..<2 {
            _ = try store.add(
                staleCard,
                resolved: ResolvedVariant(variant: .normal, resolution: .uniqueInCatalog),
                source: .scan
            )
        }
        let staleRow = try XCTUnwrap(store.card(forKey: staleCard.collectionKey(variant: .normal)))
        let freshCard = celebrationCard(variant: .holo, withPrice: true, certified: true)
        let repair = try catalogRepair(for: staleRow, card: freshCard, in: context)
        let modelContainer = try XCTUnwrap(container)

        XCTAssertTrue(PokemonFinishReconciliation.apply(repair, card: freshCard, in: modelContainer))

        let verificationContext = ModelContext(modelContainer)
        let holoKey = freshCard.collectionKey(variant: .holo)
        let repairedRow = try XCTUnwrap(
            try verificationContext.fetch(FetchDescriptor<CollectedCard>())
                .first { $0.collectionKey == holoKey }
        )
        XCTAssertNil(CollectionStore(context: verificationContext).card(
            forKey: staleCard.collectionKey(variant: .normal)
        ))
        XCTAssertEqual(repairedRow.quantity, 2)
        XCTAssertEqual(repairedRow.variantID, PhysicalVariant.holo.id)
        XCTAssertEqual(repairedRow.variantResolution, .uniqueInCatalog)

        let activities = try verificationContext.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.filter { $0.kind == .added && $0.collectionKey == holoKey }.count, 2)
        XCTAssertEqual(
            activities.filter { $0.kind == .corrected && $0.source == .catalogUpdate }.count,
            2
        )
        XCTAssertTrue(
            activities.filter { $0.kind == .corrected }
                .allSatisfy { $0.collectionKey == holoKey && $0.deltaQuantity == 0 }
        )

        let events = try verificationContext.fetch(FetchDescriptor<InventoryEvent>())
        let correctionEvents = events.filter { $0.kind == .correction }
        XCTAssertEqual(correctionEvents.count, 4)
        XCTAssertTrue(correctionEvents.allSatisfy { $0.source == .catalogUpdate })
        XCTAssertEqual(
            InventoryLedger.quantities(from: events),
            [holoKey: 2]
        )
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)

        var repairedTarget = repair.target
        repairedTarget.variantID = repair.resolved.variant?.id
        let lookup = CardPricing.price(
            for: freshCard,
            variant: .holo,
            magicTreatments: [],
            pokemonPrintRun: nil
        )
        let priceStore = PriceStore(context: verificationContext)
        XCTAssertTrue(
            priceStore.store(
                lookup,
                game: repairedTarget.game,
                printingID: repairedTarget.printingID,
                variantID: repairedTarget.variantID
            )
        )
        XCTAssertTrue(priceStore.save())
        XCTAssertEqual(
            priceStore.record(forKey: repairedTarget.id)?.effectiveUnitMarketPriceUSD,
            12.34
        )
        XCTAssertNil(priceStore.record(forKey: repair.target.id))

        let currentTargets = try PriceRefreshTargets.make(
            context: verificationContext,
            usesPriceFallback: false,
            includeImported: true
        )
        let currentHoloTarget = try XCTUnwrap(currentTargets.first { $0.variantID == PhysicalVariant.holo.id })
        XCTAssertTrue(
            PokemonFinishReconciliation.candidates(
                targets: [currentHoloTarget],
                card: freshCard,
                rows: [repairedRow]
            ).isEmpty
        )
    }

    func testCatalogFinishRepairMergesIntoExistingDestinationRow() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let staleCard = celebrationCard(variant: .normal)
        let freshCard = celebrationCard(variant: .holo, withPrice: true, certified: true)
        _ = try store.add(
            staleCard,
            resolved: ResolvedVariant(variant: .normal, resolution: .uniqueInCatalog),
            source: .scan
        )
        _ = try store.add(
            freshCard,
            resolved: ResolvedVariant(variant: .holo, resolution: .userConfirmed),
            source: .scan
        )
        let destination = try XCTUnwrap(store.card(forKey: freshCard.collectionKey(variant: .holo)))
        let destinationDateAdded = Date(timeIntervalSince1970: 1_600_000_000)
        destination.dateAdded = destinationDateAdded
        try context.save()
        let staleRow = try XCTUnwrap(store.card(forKey: staleCard.collectionKey(variant: .normal)))
        let repair = try catalogRepair(for: staleRow, card: freshCard, in: context)
        let modelContainer = try XCTUnwrap(container)

        XCTAssertTrue(PokemonFinishReconciliation.apply(repair, card: freshCard, in: modelContainer))

        let verificationContext = ModelContext(modelContainer)
        let rows = try verificationContext.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.collectionKey, freshCard.collectionKey(variant: .holo))
        XCTAssertEqual(rows.first?.quantity, 2)
        XCTAssertEqual(rows.first?.variantResolution, .userConfirmed)
        XCTAssertEqual(rows.first?.dateAdded, destinationDateAdded)
        XCTAssertEqual(
            InventoryLedger.quantities(from: try verificationContext.fetch(FetchDescriptor<InventoryEvent>())),
            [freshCard.collectionKey(variant: .holo): 2]
        )
    }

    func testCatalogFinishBackfillIsQuietAndKeepsLedgerAppendOnly() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let unknownCard = celebrationCard(variant: .normal)
        let freshCard = celebrationCard(variant: .holo, certified: true)
        let unresolved = ResolvedVariant(variant: nil, resolution: .catalogSilent)
        for _ in 0..<2 {
            _ = try store.add(unknownCard, resolved: unresolved, source: .scan)
        }
        let row = try XCTUnwrap(store.card(forKey: unknownCard.collectionKey(variant: nil)))
        let dateAdded = Date(timeIntervalSince1970: 1_600_000_000)
        row.dateAdded = dateAdded
        row.justTCGVariantID = "unknown-finish-market-id"
        try context.save()

        let originalActivities = try context.fetch(FetchDescriptor<CollectionActivity>())
        let originalActivityState = Dictionary(uniqueKeysWithValues: originalActivities.map {
            ($0.id, [
                $0.sourceRaw,
                String($0.occurredAt.timeIntervalSince1970),
                String(describing: $0.correctedAt)
            ])
        })
        let originalEvents = try context.fetch(FetchDescriptor<InventoryEvent>())
        let originalEventState = originalEvents.map { ($0.eventID, $0.payload) }
        let originalEventIDs = Set(originalEvents.map(\.eventID))
        let targets = try PriceRefreshTargets.make(
            context: context,
            usesPriceFallback: true,
            includeImported: true
        )
        let target = try XCTUnwrap(targets.first { $0.id == row.priceKey })
        XCTAssertEqual(target.marketVariantID, "unknown-finish-market-id")
        let assessment = PokemonFinishReconciliation.assess(
            targets: [target],
            card: freshCard,
            rows: [row],
            refreshID: UUID(),
            at: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let repair = try XCTUnwrap(assessment.repairs.first)
        let modelContainer = try XCTUnwrap(container)
        XCTAssertEqual(repair.kind, .quietBackfill)
        XCTAssertTrue(PokemonFinishReconciliation.apply(
            repair,
            card: freshCard,
            in: modelContainer
        ))

        let verificationContext = ModelContext(modelContainer)
        let newKey = freshCard.collectionKey(variant: .holo)
        let backfilledRow = try XCTUnwrap(
            try verificationContext.fetch(FetchDescriptor<CollectedCard>())
                .first { $0.collectionKey == newKey }
        )
        XCTAssertEqual(backfilledRow.dateAdded, dateAdded)
        XCTAssertEqual(backfilledRow.variantResolution, .uniqueInCatalog)
        XCTAssertNil(backfilledRow.justTCGVariantID)

        let currentTargets = try PriceRefreshTargets.make(
            context: verificationContext,
            usesPriceFallback: true,
            includeImported: true
        )
        let backfilledTarget = try XCTUnwrap(currentTargets.first { $0.id == backfilledRow.priceKey })
        XCTAssertNil(backfilledTarget.marketVariantID)

        let activities = try verificationContext.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.count, 2)
        XCTAssertTrue(activities.allSatisfy { $0.kind == .added && $0.correctedAt == nil })
        let activityState = Dictionary(uniqueKeysWithValues: activities.map {
            ($0.id, [
                $0.sourceRaw,
                String($0.occurredAt.timeIntervalSince1970),
                String(describing: $0.correctedAt)
            ])
        })
        XCTAssertEqual(activityState, originalActivityState)
        XCTAssertTrue(activities.allSatisfy { $0.collectionKey == newKey })

        let events = try verificationContext.fetch(FetchDescriptor<InventoryEvent>())
        let retainedOriginals = events.filter { originalEventIDs.contains($0.eventID) }
        XCTAssertEqual(retainedOriginals.count, originalEvents.count)
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: retainedOriginals.map { ($0.eventID, $0.payload) }),
            Dictionary(uniqueKeysWithValues: originalEventState)
        )
        let corrections = events.filter { $0.kind == .correction }
        XCTAssertEqual(corrections.count, 4)
        XCTAssertTrue(corrections.allSatisfy { $0.source == .catalogBackfill })
        XCTAssertEqual(InventoryLedger.quantities(from: events), [newKey: 2])
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
    }

    func testAutomaticCatalogFinishNeedsMatchingSightingsAcrossRefreshesAndTime() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        // Use an ordinary provider change, not a reviewed immediate-repair ID.
        let card = celebrationCard(variant: .reverse, id: "finish-confirmation-001")
        _ = try store.add(
            card,
            resolved: ResolvedVariant(variant: .reverse, resolution: .uniqueInCatalog),
            source: .scan
        )
        let row = try XCTUnwrap(store.card(forKey: card.collectionKey(variant: .reverse)))
        let targets = try PriceRefreshTargets.make(
            context: context,
            usesPriceFallback: false,
            includeImported: true
        )
        let target = try XCTUnwrap(targets.first { $0.id == row.priceKey })
        let freshCard = celebrationCard(variant: .holo, id: "finish-confirmation-001", certified: true)
        let firstRefresh = UUID()
        let firstSeenAt = Date(timeIntervalSince1970: 1_700_000_000)

        let first = PokemonFinishReconciliation.assess(
            targets: [target], card: freshCard, rows: [row],
            refreshID: firstRefresh, at: firstSeenAt
        )
        XCTAssertTrue(first.repairs.isEmpty)
        XCTAssertEqual(first.changedPendingRows, 1)
        XCTAssertEqual(first.pendingPatches.count, 1)
        guard case let .pendingCatalogFinish(_, replacement) = try XCTUnwrap(
            first.pendingPatches.first
        ).change else {
            return XCTFail("expected a pending-finish patch")
        }
        row.pendingCatalogFinishID = replacement.id
        row.pendingCatalogFinishFirstSeenAt = replacement.firstSeenAt
        row.pendingCatalogFinishRefreshID = replacement.refreshID
        XCTAssertEqual(row.pendingCatalogFinishID, PhysicalVariant.holo.id)
        XCTAssertEqual(row.pendingCatalogFinishFirstSeenAt, firstSeenAt)

        let tooSoon = PokemonFinishReconciliation.assess(
            targets: [target], card: freshCard, rows: [row],
            refreshID: UUID(), at: firstSeenAt.addingTimeInterval(60 * 60)
        )
        XCTAssertTrue(tooSoon.repairs.isEmpty)
        XCTAssertEqual(tooSoon.changedPendingRows, 0)
        XCTAssertEqual(row.pendingCatalogFinishFirstSeenAt, firstSeenAt)

        let confirmed = PokemonFinishReconciliation.assess(
            targets: [target], card: freshCard, rows: [row],
            refreshID: UUID(), at: firstSeenAt.addingTimeInterval(25 * 60 * 60)
        )
        XCTAssertEqual(confirmed.repairs.count, 1)
        XCTAssertEqual(confirmed.repairs.first?.kind, .catalogCorrection)
        XCTAssertTrue(confirmed.repairs.first?.requiresConfirmation == true)
    }

    func testSoleSupportedScanFinishDoesNotAuthorizeBackgroundFinishChanges() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let stored = celebrationCard(variant: .normal, id: "incomplete-coverage-001")
        for resolved in [ResolvedVariant(variant: nil, resolution: .catalogSilent),
                         ResolvedVariant(variant: .reverse, resolution: .uniqueInCatalog)] {
            _ = try store.add(stored, resolved: resolved, source: .scan)
        }
        let freshCard = celebrationCard(variant: .holo, id: stored.providerID)
        XCTAssertFalse(freshCard.variantEvidence.physicalCoverageVerified)
        XCTAssertEqual(VariantResolver.resolveAcquisition(freshCard.variantEvidence, printedEdition: .absent),
            .resolved(.init(variant: .holo, resolution: .uniqueInCatalog)))

        let rows = try context.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(rows.count, 2)
        for row in rows {
            XCTAssertNil(PokemonFinishReconciliation.repair(
                storedVariantID: row.variantID, storedResolution: row.variantResolution,
                itemKind: row.itemKind, printRun: row.pokemonPrintRun, card: freshCard
            ), "A scan's sole supported option cannot backfill or rekey an existing holding")
        }
        let targets = try PriceRefreshTargets.make(context: context, usesPriceFallback: false, includeImported: true)
        XCTAssertEqual(targets.count, 2)
        let firstSeenAt = Date(timeIntervalSince1970: 1_700_000_000)
        for offset in [0, 25 * 60 * 60] as [TimeInterval] {
            let assessment = PokemonFinishReconciliation.assess(
                targets: targets, card: freshCard, rows: rows,
                refreshID: UUID(), at: firstSeenAt.addingTimeInterval(offset)
            )
            XCTAssertTrue(assessment.repairs.isEmpty)
            XCTAssertTrue(assessment.pendingPatches.isEmpty, "Incomplete coverage cannot stage an automatic correction")
        }
    }

    func testReviewedFinishNeverAutomaticallyRekeysAStoredFinishNeedingReview() async throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        // A Hidden Fates vault card saved as Normal before the reviewed
        // Holofoil finish existed, with automatic provenance and a fully
        // covering acquisition: exactly the row reconciliation could rewrite.
        let card = shinyVaultCard()
        _ = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .uniqueInCatalog),
            source: .scan
        )
        let normalKey = card.collectionKey(variant: .normal)
        let row = try XCTUnwrap(store.card(forKey: normalKey))
        XCTAssertTrue(PokemonVariantRules.requiresPhysicalReview(cardID: card.providerID, variantID: row.variantID))
        XCTAssertNil(PokemonFinishReconciliation.repair(
            storedVariantID: row.variantID, storedResolution: row.variantResolution,
            itemKind: row.itemKind, printRun: row.pokemonPrintRun, card: card
        ))

        let targets = try PriceRefreshTargets.make(context: context, usesPriceFallback: false, includeImported: true)
        let target = try XCTUnwrap(targets.first { $0.id == row.priceKey })
        let firstSeenAt = Date(timeIntervalSince1970: 1_700_000_000)
        for offset in [0, 25 * 60 * 60] as [TimeInterval] {
            let assessment = PokemonFinishReconciliation.assess(
                targets: [target], card: card, rows: [row],
                refreshID: UUID(), at: firstSeenAt.addingTimeInterval(offset)
            )
            XCTAssertTrue(assessment.repairs.isEmpty)
            XCTAssertTrue(assessment.pendingPatches.isEmpty, "No Holofoil sighting may be staged")
        }

        // A sighting staged before this rule cannot complete through the
        // refresh actor's persisted write path either.
        row.pendingCatalogFinishID = PhysicalVariant.holo.id
        row.pendingCatalogFinishFirstSeenAt = Date.now.addingTimeInterval(-25 * 60 * 60)
        row.pendingCatalogFinishRefreshID = UUID()
        try context.save()
        let modelContainer = try XCTUnwrap(container)
        let worker = PriceRefreshModelActor(modelContainer: modelContainer)
        await worker.setPokemonFetchOverrideForTesting { _ in card }
        for _ in 0..<2 {
            let outcome = await worker.run(
                PriceRefreshRequest(
                    usesPriceFallback: false,
                    includeImported: true,
                    forceUnsupportedRetry: true,
                    sortOldestFirst: false,
                    maximumTargetCount: nil,
                    markRecentlyCheckedIfEmpty: false
                ),
                progress: { _ in },
                shouldContinue: nil
            )
            guard case let .completed(result) = outcome else {
                return XCTFail("Expected the refresh actor to complete")
            }
            XCTAssertEqual(result.repairedFinishes, 0)
        }

        let rows = try ModelContext(modelContainer).fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(rows.map(\.collectionKey), [normalKey])
        XCTAssertEqual(rows.first?.variantID, PhysicalVariant.normal.id)
        XCTAssertEqual(rows.first?.variantResolution, .uniqueInCatalog)
        XCTAssertEqual(rows.first?.quantity, 1)
    }

    func testPriceRefreshActorPricesUnderTheConfirmedCatalogFinishKey() async throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let staleCard = celebrationCard(variant: .reverse)
        let freshCard = celebrationCard(variant: .holo, withPrice: true, certified: true)
        _ = try store.add(
            staleCard,
            resolved: ResolvedVariant(variant: .reverse, resolution: .uniqueInCatalog),
            source: .scan
        )
        let row = try XCTUnwrap(store.card(forKey: staleCard.collectionKey(variant: .reverse)))
        let priorRefreshID = UUID()
        row.pendingCatalogFinishID = PhysicalVariant.holo.id
        row.pendingCatalogFinishFirstSeenAt = Date.now.addingTimeInterval(-25 * 60 * 60)
        row.pendingCatalogFinishRefreshID = priorRefreshID
        row.justTCGVariantID = "reverse-finish-market-id"
        try context.save()

        let modelContainer = try XCTUnwrap(container)
        let worker = PriceRefreshModelActor(modelContainer: modelContainer)
        await worker.setPokemonFetchOverrideForTesting { _ in freshCard }
        let outcome = await worker.run(
            PriceRefreshRequest(
                usesPriceFallback: false,
                includeImported: true,
                forceUnsupportedRetry: false,
                sortOldestFirst: false,
                maximumTargetCount: nil,
                markRecentlyCheckedIfEmpty: false
            ),
            progress: { _ in },
            shouldContinue: nil
        )
        guard case let .completed(result) = outcome else {
            XCTFail("Expected the refresh actor to complete")
            return
        }
        XCTAssertEqual(result.repairedFinishes, 1)
        XCTAssertEqual(result.priced, 1)

        let verificationContext = ModelContext(modelContainer)
        let holoKey = freshCard.collectionKey(variant: .holo)
        let priceStore = PriceStore(context: verificationContext)
        let holoPriceKey = PriceRecord.key(
            game: .pokemon,
            printingID: staleCard.providerID,
            variantID: PhysicalVariant.holo.id
        )
        XCTAssertEqual(
            priceStore.record(forKey: holoPriceKey)?.effectiveUnitMarketPriceUSD,
            12.34
        )
        XCTAssertNil(priceStore.record(forKey: PriceRecord.key(
            game: .pokemon,
            printingID: staleCard.providerID,
            variantID: PhysicalVariant.reverse.id
        )))
        let repaired = try XCTUnwrap(
            try verificationContext.fetch(FetchDescriptor<CollectedCard>())
                .first { $0.collectionKey == holoKey }
        )
        XCTAssertNil(repaired.justTCGVariantID)
        XCTAssertEqual(repaired.variantResolution, .uniqueInCatalog)
    }

    func testDeleteAllRecordsOneRemovalEntryPerPosition() async throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try identifiedCard()

        // Seeded through the store rather than inserted directly: a position
        // with no acquisition behind it leaves the ledger permanently negative
        // once it is disposed of, which is a broken fixture rather than
        // anything `deleteAll` did.
        for _ in 0..<2 {
            _ = try store.add(
                card,
                resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
                source: .scan
            )
        }
        _ = try store.add(
            card,
            resolved: ResolvedVariant(variant: .reverse, resolution: .userConfirmed),
            source: .scan
        )

        let deletionActor = CollectionDeletionModelActor(modelContainer: context.container)
        let didDelete = try await deletionActor.deleteAll(shouldContinue: { true })
        XCTAssertTrue(didDelete)

        let verificationContext = ModelContext(context.container)
        XCTAssertTrue(try verificationContext.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
        let activities = try verificationContext.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.filter { $0.kind == .removed }.count, 2)
        XCTAssertEqual(
            activities.filter { $0.kind == .removed }.reduce(0) { $0 + $1.signedQuantity },
            -3
        )
        let events = try verificationContext.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(InventoryLedger.quantities(from: events), [:])
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
    }

    func testRestoreIsBlockedAfterThePositionIsReacquired() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try identifiedCard()
        _ = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        let original = try XCTUnwrap(store.card(forKey: card.collectionKey(variant: .normal)))
        let snapshot = try store.remove(original)
        _ = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        let removal = try XCTUnwrap(
            try context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.kind == .removed }
        )

        XCTAssertThrowsError(try store.restore(removal))
        XCTAssertEqual(store.card(forKey: snapshot.collectionKey)?.quantity, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectionActivity>()).count, 3)
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).count, 3)
    }

    func testCertifiedRestoreRejectsReacquisitionEvenAfterThatCopyWasRemoved() throws {
        for restoreNewestFirst in [false, true] {
            let context = try makeContext()
            let store = CollectionStore(context: context)
            let card = try identifiedCard()
            var removals: [RemovedCardSnapshot] = []
            for _ in 0..<2 {
                let added = try store.addScannedGraded(underlying: card, company: .psa,
                    grade: .init(value: "10"), certificationNumber: "RESTORE-CERT",
                    resolved: .init(variant: .normal, resolution: .userConfirmed))
                removals.append(try store.remove(XCTUnwrap(store.card(forKey: added.collectionKey))))
            }
            if restoreNewestFirst { try store.restore(removals[1]) }
            XCTAssertThrowsError(try store.restore(removals[0])) { error in
                guard case .restoreConflict = error as? CollectionStoreError else {
                    return XCTFail("Expected reacquisition rejection, got \(error)")
                }
            }
            if !restoreNewestFirst { try store.restore(removals[1]) }

            let fresh = ModelContext(context.container)
            let rows = try fresh.fetch(FetchDescriptor<CollectedCard>())
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.quantity, 1)
            XCTAssertEqual(rows.first?.certificationNumber, "RESTORE-CERT")
            let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
            let activities = try fresh.fetch(FetchDescriptor<CollectionActivity>())
            XCTAssertEqual(events.count, 5)
            XCTAssertEqual(InventoryLedger.quantities(from: events)[removals[0].collectionKey], 1)
            XCTAssertEqual(activities.filter { $0.kind == .restored }.count, 1)
            XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
        }
    }

    func testIndependentRemovalsCanBothBeRestored() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try identifiedCard()
        for _ in 0..<2 {
            _ = try store.add(card, resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed), source: .scan)
        }
        let additions = try context.fetch(FetchDescriptor<CollectionActivity>()).filter { $0.kind == .added }
        for addition in additions { _ = try store.remove(addition) }
        let removals = try context.fetch(FetchDescriptor<CollectionActivity>()).filter { $0.kind == .removed }
        XCTAssertEqual(removals.count, 2)
        for removal in removals { try store.restore(removal) }
        let key = card.collectionKey(variant: .normal)
        XCTAssertEqual(store.card(forKey: key)?.quantity, 2)
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(InventoryLedger.quantities(from: events)[key], 2)
        XCTAssertTrue(CollectionActivity.integrityDefects(
            activities: try context.fetch(FetchDescriptor<CollectionActivity>()), events: events).isEmpty)
    }

    func testRestoreMergesBackIntoSurvivingSiblingCopies() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try identifiedCard()
        let first = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        _ = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        let firstActivityID = try XCTUnwrap(first.activityID)
        let firstActivity = try XCTUnwrap(
            try context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.id == firstActivityID }
        )

        _ = try store.remove(firstActivity)
        let removal = try XCTUnwrap(
            try context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.kind == .removed }
        )
        try store.restore(removal)

        XCTAssertEqual(store.card(forKey: first.collectionKey)?.quantity, 2)
        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.filter { $0.kind == .restored }.count, 1)
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(InventoryLedger.quantities(from: events)[first.collectionKey], 2)
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
    }

    func testRestoreIsBlockedOutsideTheRecentRemovalWindow() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try identifiedCard()
        _ = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        let stored = try XCTUnwrap(store.card(forKey: card.collectionKey(variant: .normal)))
        _ = try store.remove(stored)
        let removal = try XCTUnwrap(
            try context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.kind == .removed }
        )
        removal.occurredAt = Date(timeIntervalSinceNow: -CollectionActivity.restoreWindow - 1)
        try context.save()

        XCTAssertThrowsError(try store.restore(removal))
        XCTAssertNil(store.card(forKey: removal.collectionKey))
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectionActivity>()).count, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).count, 2)
    }

    func testRepeatedUndoAndRemovalActionsDoNotAppendSecondMutations() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let mutation = try store.add(
            identifiedCard(),
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        try store.undo(mutation)
        XCTAssertThrowsError(try store.undo(mutation))
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectionActivity>()).count, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).count, 2)

        let secondMutation = try store.add(
            identifiedCard(),
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        _ = try XCTUnwrap(store.card(forKey: secondMutation.collectionKey))
        let source = try XCTUnwrap(
            try context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.id == secondMutation.activityID }
        )
        let snapshot = try store.remove(source)
        XCTAssertThrowsError(try store.remove(source))
        let removal = try XCTUnwrap(
            try context.fetch(FetchDescriptor<CollectionActivity>()).first { $0.kind == .removed && $0.removalSnapshotData != nil }
        )
        try store.restore(removal)
        XCTAssertThrowsError(try store.restore(removal))
        XCTAssertEqual(store.card(forKey: snapshot.collectionKey)?.quantity, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectionActivity>()).count, 5)
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).count, 5)
    }

    func testQuantityAdjustmentsAlsoAppearInTheActivityProjection() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let mutation = try store.add(
            identifiedCard(),
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        let row = try XCTUnwrap(store.card(forKey: mutation.collectionKey))

        try store.setQuantity(3, for: row)

        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.filter { $0.kind == .quantityAdjusted }.count, 1)
        XCTAssertEqual(activities.reduce(0) { $0 + $1.signedQuantity }, 3)
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(InventoryLedger.quantities(from: events)[mutation.collectionKey], 3)
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
    }

    func testQuantityLimitIsEnforcedByCollectionStore() throws {
        let context = try makeContext()
        let row = makeCollectedCard()
        context.insert(row)
        try context.save()
        let store = CollectionStore(context: context)

        try store.setQuantity(CollectionQuantityLimits.maximum, for: row)
        XCTAssertEqual(row.quantity, CollectionQuantityLimits.maximum)
        XCTAssertThrowsError(
            try store.setQuantity(CollectionQuantityLimits.maximum + 1, for: row)
        )
        XCTAssertEqual(row.quantity, CollectionQuantityLimits.maximum)
    }

    func testActivityCorrectionUsesCombinedCopiesAndRejectsInsufficientQuantity() throws {
        let context = try makeContext()
        let first = makeCollectedCard(quantity: 1)
        let second = makeCollectedCard(quantity: 2)
        context.insert(first)
        context.insert(second)
        try context.save()
        let claim = CollectionActivity(card: first, source: .scan, quantity: 3)
        XCTAssertTrue(CollectionActivityEditor.hasEnoughCopies(for: claim, in: context))
        second.quantity = 1
        XCTAssertFalse(CollectionActivityEditor.hasEnoughCopies(for: claim, in: context))
    }

    func testRetiredLaunchBackfillRollsBackActivitiesAndAnchors() throws {
        let context = try makeContext()
        context.insert(makeCollectedCard(quantity: 1))
        try context.save()
        XCTAssertThrowsError(try CollectionStore(context: context)
            .backfillExistingCollectionIfNeeded(shouldContinue: { false })) {
            XCTAssertTrue($0 is CancellationError)
        }
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 0)
        XCTAssertNil(try XCTUnwrap(fresh.fetch(FetchDescriptor<CollectedCard>()).first).activityBackfillAnchor)
    }

    func testLaunchBackfillRejectsInvalidationDuringCommit() throws {
        let context = try makeContext()
        context.insert(makeCollectedCard(quantity: 1))
        try context.save()
        var checks = 0
        XCTAssertThrowsError(try CollectionStore(context: context)
            .backfillExistingCollectionIfNeeded(shouldContinue: {
                checks += 1
                return checks == 1
            })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertGreaterThanOrEqual(checks, 2)
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectionActivity>()), 0)
        XCTAssertNil(try XCTUnwrap(fresh.fetch(FetchDescriptor<CollectedCard>()).first).activityBackfillAnchor)
    }

    func testDeleteAllRejectsInvalidationDuringCommit() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        _ = try store.add(
            celebrationCard(variant: .reverse, id: "delete-all-fence-1"),
            resolved: ResolvedVariant(variant: .reverse, resolution: .userConfirmed),
            source: .scan
        )
        var checks = 0
        let deleted = try store.deleteAll(shouldContinue: {
            checks += 1
            return checks < 4
        })
        XCTAssertFalse(deleted)
        XCTAssertGreaterThanOrEqual(checks, 4)
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CollectedCard>()), 1)
    }

    func testPokemonFinishReconciliationRejectsStaleStorageGeneration() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let original = celebrationCard(variant: .normal, id: "reconcile-fence-1")
        _ = try store.add(
            original,
            resolved: ResolvedVariant(variant: .normal, resolution: .uniqueInCatalog),
            source: .scan
        )
        let row = try XCTUnwrap(store.card(forKey: original.collectionKey(variant: .normal)))
        let originalKey = row.collectionKey
        let freshCard = celebrationCard(variant: .holo, withPrice: true, id: "reconcile-fence-1", certified: true)
        let repair = try catalogRepair(for: row, card: freshCard, in: context)
        let modelContainer = try XCTUnwrap(container)

        // 1. Invalidation right after acquiring lock aborts without mutating any table.
        XCTAssertFalse(PokemonFinishReconciliation.apply(
            repair,
            card: freshCard,
            in: modelContainer,
            shouldContinue: { false }
        ))
        // 2. Invalidation during final commit validation also aborts cleanly.
        var checks = 0
        XCTAssertFalse(PokemonFinishReconciliation.apply(
            repair,
            card: freshCard,
            in: modelContainer,
            shouldContinue: {
                checks += 1
                return checks == 1
            }
        ))
        XCTAssertGreaterThanOrEqual(checks, 2)

        let verification = ModelContext(modelContainer)
        let cards = try verification.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards.first?.collectionKey, originalKey)
        XCTAssertEqual(cards.first?.variantID, PhysicalVariant.normal.id)
        XCTAssertEqual(try verification.fetchCount(FetchDescriptor<CollectionActivity>()), 1)
        XCTAssertEqual(try verification.fetchCount(FetchDescriptor<InventoryEvent>()), 1)
    }

    func testExistingActivityRowsBackfillToAddedWithTheirLegacyQuantity() throws {
        let context = try makeContext()
        let card = makeCollectedCard(quantity: 4)
        context.insert(card)
        let activity = CollectionActivity(card: card, source: .scan, quantity: 4)
        activity.kindRaw = ""
        activity.deltaQuantity = 0
        context.insert(activity)
        try context.save()

        try CollectionStore(context: context).backfillExistingCollectionIfNeeded()

        let stored = try XCTUnwrap(try context.fetch(FetchDescriptor<CollectionActivity>()).first)
        XCTAssertEqual(stored.kind, .added)
        XCTAssertEqual(stored.signedQuantity, 4)
        XCTAssertEqual(stored.deltaQuantity, 4)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectionActivity>()).count, 1)
    }

    func testActivityProjectionMismatchIsDiagnosticOnly() throws {
        let context = try makeContext()
        let card = makeCollectedCard(quantity: 1)
        context.insert(card)
        let ledger = InventoryLedger(context: context)
        _ = ledger.record(
            card,
            kind: .acquire,
            source: .scan,
            deltaQuantity: 1,
            operationID: UUID()
        )
        let activity = CollectionActivity(card: card, source: .scan, quantity: 2)
        context.insert(activity)
        try context.save()

        let defects = CollectionActivity.integrityDefects(
            activities: [activity],
            events: try ledger.allEventsThrowing()
        )
        XCTAssertEqual(defects.count, 1)
        XCTAssertFalse(defects[0].canRepairQuantity)
    }

    func testMagicTreatmentIdentityFollowsActivityAndRemovalSnapshot() throws {
        let card = CollectedCard(
            collectionKey: "magic:printing#foil#treatment=surgefoil",
            game: .magic,
            providerID: "printing",
            name: "Fixture",
            setName: "Fixture Set",
            setCode: "FIC",
            cardNumber: "10",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: .foil,
            variantResolution: .userConfirmed,
            magicTreatments: [.surgeFoil]
        )
        let activity = CollectionActivity(card: card, source: .scan)
        let snapshot = RemovedCardSnapshot(card: card)
        let restored = try JSONDecoder().decode(
            RemovedCardSnapshot.self,
            from: JSONEncoder().encode(snapshot)
        )

        XCTAssertEqual(activity.magicTreatmentIDsRaw, ["surgefoil"])
        XCTAssertEqual(snapshot.magicTreatmentIDsRaw, ["surgefoil"])
        XCTAssertEqual(restored.magicTreatmentIDsRaw, ["surgefoil"])
        XCTAssertEqual(restored.collectionKey, card.collectionKey)
    }

    func testAddingTreatedPrintingRekeysLegacyCollectionHistoryWithoutDuplicate() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try magicIdentifiedCard()
        let canonicalKey = card.collectionKey(variant: .foil)
        let legacyKey = "magic:\(card.providerID)#foil"
        XCTAssertEqual(
            canonicalKey,
            "magic:\(card.providerID)#foil#treatment=surgefoil"
        )

        let legacyRow = CollectedCard(
            collectionKey: legacyKey,
            game: .magic,
            providerID: card.providerID,
            name: card.name,
            setName: card.setName,
            setCode: card.setCode,
            cardNumber: card.cardNumber,
            rarity: card.rarity,
            imageURL: card.displayImageURL?.absoluteString,
            thumbnailURL: card.thumbnailImageURL?.absoluteString,
            variant: .foil,
            variantResolution: .userConfirmed,
            quantity: 1
        )
        context.insert(legacyRow)

        let acquisitionOperationID = UUID()
        let ledger = InventoryLedger(context: context)
        guard case .appended = ledger.record(
            legacyRow,
            kind: .acquire,
            source: .scan,
            deltaQuantity: 1,
            operationID: acquisitionOperationID
        ) else {
            return XCTFail("Expected the legacy acquisition event to be appended")
        }
        context.insert(
            CollectionActivity(
                card: legacyRow,
                source: .scan,
                quantity: 1,
                ledgerOperationIDs: [acquisitionOperationID]
            )
        )

        let disposalOperationID = UUID()
        guard case .appended = ledger.record(
            legacyRow,
            kind: .dispose,
            source: .correction,
            deltaQuantity: -1,
            operationID: disposalOperationID
        ) else {
            return XCTFail("Expected the legacy disposal event to be appended")
        }
        var snapshot = RemovedCardSnapshot(card: legacyRow)
        snapshot.operationID = disposalOperationID
        context.insert(
            CollectionActivity(
                card: legacyRow,
                source: .correction,
                quantity: 1,
                kind: .removed,
                deltaQuantity: -1,
                ledgerOperationIDs: [disposalOperationID],
                removalSnapshotData: try JSONEncoder().encode(snapshot)
            )
        )
        try context.save()

        let mutation = try store.add(
            card,
            resolved: ResolvedVariant(variant: .foil, resolution: .userConfirmed),
            source: .scan
        )

        XCTAssertFalse(mutation.didInsert)
        XCTAssertEqual(mutation.collectionKey, canonicalKey)
        let cards = try context.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(cards.count, 1)
        let stored = try XCTUnwrap(cards.first)
        XCTAssertEqual(stored.collectionKey, canonicalKey)
        XCTAssertEqual(stored.quantity, 2)
        XCTAssertEqual(stored.magicTreatmentIDsRaw, ["surgefoil"])

        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.count, 3)
        XCTAssertTrue(activities.allSatisfy { $0.collectionKey == canonicalKey })
        let rewrittenSnapshotData = try XCTUnwrap(
            activities.first(where: { $0.kind == .removed })?.removalSnapshotData
        )
        let rewrittenSnapshot = try JSONDecoder().decode(
            RemovedCardSnapshot.self,
            from: rewrittenSnapshotData
        )
        XCTAssertEqual(rewrittenSnapshot.collectionKey, canonicalKey)
        XCTAssertEqual(rewrittenSnapshot.magicTreatmentIDsRaw, ["surgefoil"])

        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(events.count, 3)
        XCTAssertTrue(events.allSatisfy { $0.collectionKey == canonicalKey })
        let genericPriceKey = PriceRecord.key(
            game: .magic,
            printingID: card.providerID,
            variantID: PhysicalVariant.foil.id
        )
        let treatedPriceKey = PriceRecord.key(
            game: .magic,
            printingID: card.providerID,
            variantID: PhysicalVariant.foil.id,
            treatmentIDs: ["surgefoil"]
        )
        XCTAssertEqual(Set(events.map(\.priceStorageKey)), [genericPriceKey, treatedPriceKey])
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)
    }

    func testCollectionReadThroughMergesCanonicalAndLegacyCollision() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let providerID = "collision-printing"
        let legacyKey = "magic:\(providerID)#foil"
        let canonicalKey = "magic:\(providerID)#foil#treatment=surgefoil"

        func row(key: String) -> CollectedCard {
            CollectedCard(
                collectionKey: key,
                game: .magic,
                providerID: providerID,
                name: "Fixture",
                setName: "Fixture Set",
                setCode: "FIC",
                cardNumber: "10",
                rarity: nil,
                imageURL: nil,
                thumbnailURL: nil,
                variant: .foil,
                variantResolution: .userConfirmed
            )
        }

        context.insert(row(key: legacyKey))
        context.insert(row(key: canonicalKey))
        try context.save()

        let resolved = try XCTUnwrap(
            try store.card(
                forAnyKey: canonicalKey,
                magicTreatmentIDsRaw: ["surgefoil"]
            )
        )
        XCTAssertEqual(resolved.collectionKey, canonicalKey)
        XCTAssertEqual(resolved.quantity, 2)
        XCTAssertEqual(resolved.magicTreatmentIDsRaw, ["surgefoil"])
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<CollectedCard>()).map(\.collectionKey).sorted(),
            [canonicalKey]
        )
    }

    func testLegacyRowRepairsToARekeyedCanonicalLedgerBeforeWriting() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try magicIdentifiedCard()
        let legacyKey = "magic:\(card.providerID)#foil"
        let canonicalKey = card.collectionKey(variant: .foil)
        let legacyRow = CollectedCard(
            collectionKey: legacyKey,
            game: .magic,
            providerID: card.providerID,
            name: card.name,
            setName: card.setName,
            setCode: card.setCode,
            cardNumber: card.cardNumber,
            rarity: card.rarity,
            imageURL: card.displayImageURL?.absoluteString,
            thumbnailURL: card.thumbnailImageURL?.absoluteString,
            variant: .foil,
            variantResolution: .userConfirmed,
            quantity: 1
        )
        context.insert(legacyRow)
        let operationID = UUID()
        guard case .appended = InventoryLedger(context: context).record(
            legacyRow,
            kind: .acquire,
            source: .scan,
            deltaQuantity: 1,
            operationID: operationID
        ) else {
            return XCTFail("Expected the legacy acquisition event to be appended")
        }
        context.insert(
            CollectionActivity(
                card: legacyRow,
                source: .scan,
                quantity: 1,
                ledgerOperationIDs: [operationID]
            )
        )
        try context.save()

        let event = try XCTUnwrap(
            try context.fetch(FetchDescriptor<InventoryEvent>()).first
        )
        event.collectionKey = canonicalKey
        try context.save()

        let staleRow = try XCTUnwrap(store.card(forKey: legacyKey))
        try store.setQuantity(2, for: staleRow)

        let rows = try context.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.collectionKey, canonicalKey)
        XCTAssertEqual(rows.first?.quantity, 2)

        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(Set(events.map(\.collectionKey)), [canonicalKey])
        XCTAssertEqual(InventoryLedger.quantities(from: events), [canonicalKey: 2])
        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertTrue(activities.allSatisfy { $0.collectionKey == canonicalKey })
        XCTAssertTrue(CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty)

        // The point of adopting the canonical key: ledger and collection agree
        // on one identity, so the position reconciles instead of reporting a
        // quantity mismatch against both keys and pausing portfolio history.
        XCTAssertTrue(
            PortfolioEngine.reconcile(
                projection: LogicalCollection.project(
                    cards: rows,
                    ledger: InventoryLedger(context: context)
                ),
                events: events.map { PortfolioEngine.entry(from: $0) }
            ).isEmpty
        )
    }

    func testLegacyLookupFindsCanonicalRowWhenLegacyRowIsAbsent() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let card = try magicIdentifiedCard()
        let legacyKey = "magic:\(card.providerID)#foil"
        let canonicalKey = card.collectionKey(variant: .foil)
        let canonicalRow = CollectedCard(
            collectionKey: canonicalKey,
            game: .magic,
            providerID: card.providerID,
            name: card.name,
            setName: card.setName,
            setCode: card.setCode,
            cardNumber: card.cardNumber,
            rarity: card.rarity,
            imageURL: card.displayImageURL?.absoluteString,
            thumbnailURL: card.thumbnailImageURL?.absoluteString,
            variant: .foil,
            variantResolution: .userConfirmed,
            quantity: 2,
            magicTreatments: [.surgeFoil]
        )
        context.insert(canonicalRow)

        let operationID = UUID()
        guard case .appended = InventoryLedger(context: context).record(
            canonicalRow,
            kind: .acquire,
            source: .scan,
            deltaQuantity: 2,
            operationID: operationID
        ) else {
            return XCTFail("Expected the canonical acquisition event to be appended")
        }
        try context.save()

        // This is the mixed-version direction the old gate missed: the newer
        // canonical row and ledger are local, while the caller still presents
        // the treatment-free key.
        let resolved = try XCTUnwrap(try store.card(forAnyKey: legacyKey))
        XCTAssertEqual(resolved.collectionKey, canonicalKey)
        XCTAssertEqual(resolved.quantity, 2)
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<CollectedCard>()).map(\.collectionKey),
            [canonicalKey]
        )
        XCTAssertEqual(
            Set(try context.fetch(FetchDescriptor<InventoryEvent>()).map(\.collectionKey)),
            [canonicalKey]
        )
    }

    func testDuplicatePhysicalRowsAreMergedBeforeEveryOwnershipMutation() throws {
        func seed(
            in context: ModelContext,
            quantities: [Int]
        ) throws -> (
            key: String,
            rows: [CollectedCard],
            activities: [CollectionActivity],
            operationIDs: [UUID]
        ) {
            let key = "sv08.5-074#normal"
            let ledger = InventoryLedger(context: context)
            var rows: [CollectedCard] = []
            var activities: [CollectionActivity] = []
            var operationIDs: [UUID] = []

            for (index, quantity) in quantities.enumerated() {
                let row = makeCollectedCard(quantity: quantity)
                row.dateAdded = Date(timeIntervalSince1970: Double(index + 1))
                context.insert(row)
                let operationID = UUID()
                guard case .appended = ledger.record(
                    row,
                    kind: .acquire,
                    source: .scan,
                    deltaQuantity: quantity,
                    operationID: operationID,
                    occurredAt: row.dateAdded
                ) else {
                    throw CollectionStoreError.ledgerConflict("fixture event was not appended")
                }
                let activity = CollectionActivity(
                    card: row,
                    source: .scan,
                    quantity: quantity,
                    occurredAt: row.dateAdded,
                    kind: .added,
                    deltaQuantity: quantity,
                    ledgerOperationIDs: [operationID]
                )
                context.insert(activity)
                rows.append(row)
                activities.append(activity)
                operationIDs.append(operationID)
            }
            try context.save()
            return (key, rows, activities, operationIDs)
        }

        func assertLogicalPosition(
            in context: ModelContext,
            key: String,
            quantity: Int,
            file: StaticString = #filePath,
            line: UInt = #line
        ) throws {
            let rows = try context.fetch(FetchDescriptor<CollectedCard>())
            let projection = LogicalCollection.project(
                cards: rows,
                ledger: InventoryLedger(context: context)
            )
            XCTAssertEqual(rows.count, 1, file: file, line: line)
            XCTAssertEqual(projection.positions.count, 1, file: file, line: line)
            XCTAssertEqual(projection.byKey[key]?.quantity, quantity, file: file, line: line)
            let events = try context.fetch(FetchDescriptor<InventoryEvent>())
            XCTAssertEqual(
                InventoryLedger.quantities(from: events),
                [key: quantity],
                file: file,
                line: line
            )
        }

        do {
            let context = try makeContext()
            let seeded = try seed(in: context, quantities: [1, 2])
            let mutation = try CollectionStore(context: context).add(
                identifiedCard(),
                resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
                source: .scan
            )
            XCTAssertFalse(mutation.didInsert)
            try assertLogicalPosition(in: context, key: seeded.key, quantity: 4)
        }

        do {
            let context = try makeContext()
            let seeded = try seed(in: context, quantities: [1, 2])
            let store = CollectionStore(context: context)
            let representative = try XCTUnwrap(store.card(forKey: seeded.key))
            try store.setQuantity(7, for: representative)
            try assertLogicalPosition(in: context, key: seeded.key, quantity: 7)
        }

        do {
            let context = try makeContext()
            let seeded = try seed(in: context, quantities: [1, 2])
            let representative = try XCTUnwrap(
                CollectionStore(context: context).card(forKey: seeded.key)
            )
            _ = try CollectionStore(context: context).remove(representative)
            XCTAssertTrue(try context.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
            XCTAssertTrue(
                InventoryLedger.quantities(
                    from: try context.fetch(FetchDescriptor<InventoryEvent>())
                ).isEmpty
            )
        }

        do {
            let context = try makeContext()
            let seeded = try seed(in: context, quantities: [1, 2])
            let mutation = CollectionMutation(
                collectionKey: seeded.key,
                activityID: seeded.activities[0].id,
                didInsert: false,
                ledgerOperationIDs: [seeded.operationIDs[0]]
            )
            try CollectionStore(context: context).undo(mutation)
            try assertLogicalPosition(in: context, key: seeded.key, quantity: 2)
        }

        do {
            let context = try makeContext()
            let seeded = try seed(in: context, quantities: [1, 2])
            let removedRow = seeded.rows[0]
            removedRow.quantity = 0
            seeded.activities[0].resolvedQuantity = 1
            let removalOperationID = UUID()
            guard case .appended = InventoryLedger(context: context).record(
                removedRow,
                kind: .dispose,
                source: .correction,
                deltaQuantity: -1,
                operationID: removalOperationID
            ) else {
                throw CollectionStoreError.ledgerConflict("fixture removal was not appended")
            }
            var snapshot = RemovedCardSnapshot(card: removedRow, quantity: 1)
            snapshot.operationID = removalOperationID
            let removal = CollectionActivity(
                card: removedRow,
                source: .correction,
                quantity: 1,
                kind: .removed,
                deltaQuantity: -1,
                ledgerOperationIDs: [removalOperationID],
                removalSnapshotData: try JSONEncoder().encode(snapshot)
            )
            context.insert(removal)
            try context.save()

            try CollectionStore(context: context).restore(removal)
            try assertLogicalPosition(in: context, key: seeded.key, quantity: 3)
        }
    }

    private func makeContext(storeURL: URL? = nil) throws -> ModelContext {
        let schema = Schema([
            CollectedCard.self,
            PriceRecord.self,
            CollectionActivity.self,
            InventoryEvent.self,
            PriceObservation.self,
            PriceCheckDay.self,
            LocalArtworkOverride.self
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: storeURL.map { ModelConfiguration(url: $0) }
                ?? ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        return container.mainContext
    }

    private func makeCollectedCard(quantity: Int = 1) -> CollectedCard {
        CollectedCard(
            collectionKey: "sv08.5-074#normal",
            game: .pokemon,
            providerID: "sv08.5-074",
            name: "Eevee",
            setName: "Prismatic Evolutions",
            setCode: "PRE",
            cardNumber: "074",
            rarity: "Common",
            imageURL: nil,
            thumbnailURL: nil,
            variant: .normal,
            variantResolution: .userConfirmed,
            quantity: quantity
        )
    }

    private func identifiedCard() throws -> IdentifiedCard {
        let json = #"""
        {
          "id": "sv08.5-074", "localId": "074", "name": "Eevee",
          "image": "https://assets.tcgdex.net/en/sv/sv08.5/074", "rarity": "Common",
          "set": { "id": "sv08.5", "name": "Prismatic Evolutions", "cardCount": { "total": 180, "official": 131 } },
          "variants": { "firstEdition": false, "holo": false, "normal": true, "reverse": true }
        }
        """#
        let pokemon = try JSONDecoder().decode(TCGdexCard.self, from: Data(json.utf8))
        return .pokemon(pokemon, setCode: "PRE")
    }

    private func celebrationCard(
        variant: PhysicalVariant,
        withPrice: Bool = false,
        id: String = "30th-053",
        certified: Bool = false
    ) -> IdentifiedCard {
        let pricing = withPrice
            ? TCGdexPricing(
                tcgplayer: TCGPlayerPricing(
                    updated: "2026-09-21T12:00:00.000Z",
                    normal: nil,
                    holo: nil,
                    holofoil: TCGPlayerPricePoint(marketPrice: 12.34),
                    reverse: nil,
                    reverseHolofoil: nil
                ),
                cardmarket: nil
            )
            : nil
        let card = TCGdexCard(
            id: id,
            localId: "053",
            name: "Pikachu ex",
            image: "https://assets.tcgdex.net/en/30th/053",
            rarity: "Double Rare",
            set: TCGdexSetBrief(
                id: "30th",
                name: "30th Celebration",
                cardCount: TCGdexCardCount(total: 152, official: 152)
            ),
            variants: TCGdexVariants(
                firstEdition: false,
                holo: variant == .holo,
                normal: variant == .normal,
                reverse: variant == .reverse,
                wPromo: nil
            ),
            pricing: pricing,
            variantsDetailed: nil
        )
        if certified {
            return PokemonFinishCoverage.$certifiedForTesting.withValue([id: [variant]]) {
                .pokemon(card, setCode: "30TH")
            }
        }
        return .pokemon(card, setCode: "30TH")
    }

    /// TCGdex's upstream record: Normal, although every product is Holofoil.
    private func shinyVaultCard() -> IdentifiedCard {
        let card = TCGdexCard(
            id: "sma-SV49",
            localId: "SV49",
            name: "Charizard-GX",
            image: "https://assets.tcgdex.net/en/sm/sma/SV49",
            rarity: "Shiny rare",
            set: TCGdexSetBrief(
                id: "sma",
                name: "Hidden Fates Shiny Vault",
                cardCount: TCGdexCardCount(total: 94, official: 94)
            ),
            variants: TCGdexVariants(firstEdition: false, holo: false, normal: true, reverse: false, wPromo: nil),
            pricing: nil,
            variantsDetailed: nil
        )
        return .pokemon(card, setCode: "SMA")
    }

    private func catalogRepair(
        for row: CollectedCard,
        card: IdentifiedCard,
        in context: ModelContext
    ) throws -> PokemonFinishReconciliation.Repair {
        let targets = try PriceRefreshTargets.make(
            context: context,
            usesPriceFallback: false,
            includeImported: true
        )
        let target = try XCTUnwrap(targets.first { $0.id == row.priceKey })
        return try XCTUnwrap(
            PokemonFinishReconciliation.candidates(
                targets: [target],
                card: card,
                rows: [row]
            ).first
        )
    }

    private func magicIdentifiedCard() throws -> IdentifiedCard {
        let json = #"""
        {
          "id": "cb82d614-13d8-40ec-9213-8e6852d37c9c",
          "name": "Fixture",
          "set": "fic",
          "set_name": "Fixture Set",
          "collector_number": "10",
          "lang": "en",
          "digital": false,
          "layout": "normal",
          "finishes": ["foil"],
          "promo_types": ["surgefoil"]
        }
        """#
        let card = try JSONDecoder().decode(
            ScryfallCard.self,
            from: Data(json.utf8)
        )
        return .magic(card)
    }
}
