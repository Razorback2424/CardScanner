import Combine
import SwiftData
import XCTest
@testable import TradingCardScanner

private actor PriceRefreshTestGate {
    private var didStart = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private var released = false

    func pauseUntilReleased() async {
        didStart = true
        startWaiter?.resume()
        startWaiter = nil
        if released { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func pauseUntilCancelled(for duration: Duration = .seconds(30)) async throws {
        didStart = true
        startWaiter?.resume()
        startWaiter = nil
        try await Task.sleep(for: duration)
    }

    func waitUntilStarted() async {
        guard !didStart else { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private actor PriceRefreshAttemptCounter {
    private var attempts = 0

    func next() -> Int {
        attempts += 1
        return attempts
    }

    func value() -> Int { attempts }
}

@MainActor
final class PriceRefreshLifecycleTests: XCTestCase {
    func testStartupCredentialCheckLeavesMainThreadAndCannotReplaceNewerAvailability() async {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "usesPriceFallback")
        defer { defaults.set(original, forKey: "usesPriceFallback") }
        defaults.set(true, forKey: "usesPriceFallback")
        let controller = PriceRefreshController()
        let entered = expectation(description: "Credential read started")
        let release = DispatchSemaphore(value: 0)
        let check = Task {
            await controller.updateFallbackAvailability(pending: 3, credentialPresence: {
                XCTAssertFalse(Thread.isMainThread, "A cold Keychain read must not block startup")
                entered.fulfill()
                _ = release.wait(timeout: .now() + 2)
                return false
            })
        }
        await fulfillment(of: [entered], timeout: 3)
        await controller.updateFallbackAvailability(pending: 0, credentialPresence: {
            XCTFail("An empty queue must not read credentials")
            return false
        })
        release.signal()
        await check.value
        XCTAssertEqual(controller.fallbackStatus, .idle, "An older credential result must not overwrite the empty queue")
    }

    func testDisabledFallbackDoesNotReadCredentials() async {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "usesPriceFallback")
        defer { defaults.set(original, forKey: "usesPriceFallback") }
        defaults.set(false, forKey: "usesPriceFallback")
        let controller = PriceRefreshController()
        await controller.updateFallbackAvailability(pending: 3, credentialPresence: {
            XCTFail("Opted-out startup must not read credentials")
            return false
        })
        XCTAssertEqual(controller.fallbackStatus, .disabled(pending: 3))
    }

    func testCompletedRefreshSupersedesPendingStartupCredentialCheck() async throws {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "usesPriceFallback")
        defer { defaults.set(original, forKey: "usesPriceFallback") }
        defaults.set(true, forKey: "usesPriceFallback")
        let controller = PriceRefreshController()
        let container = try makeContainer(withCard: false)
        let entered = expectation(description: "Credential read started")
        let release = DispatchSemaphore(value: 0)
        let check = Task {
            await controller.updateFallbackAvailability(pending: 3, credentialPresence: {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 3)
                return false
            })
        }
        await fulfillment(of: [entered], timeout: 3)
        _ = await controller.refresh(Self.request, container: container)
        let statusAfterRefresh = controller.fallbackStatus
        release.signal()
        await check.value
        XCTAssertEqual(controller.fallbackStatus, statusAfterRefresh,
                       "A completed refresh must retain its status after an older credential read returns")
    }

    func testCancelledStartupCredentialCheckDoesNotPublishAvailability() async {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "usesPriceFallback")
        defer { defaults.set(original, forKey: "usesPriceFallback") }
        defaults.set(true, forKey: "usesPriceFallback")
        let controller = PriceRefreshController()
        let entered = expectation(description: "Credential read started")
        let release = DispatchSemaphore(value: 0)
        let check = Task {
            await controller.updateFallbackAvailability(pending: 3, credentialPresence: {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 2)
                return false
            })
        }
        await fulfillment(of: [entered], timeout: 3)
        check.cancel()
        release.signal()
        await check.value
        XCTAssertEqual(controller.fallbackStatus, .idle)
    }

    func testUnboundCertlessScanPreflightPreservesActiveRefreshAndOwnership() async throws {
        try await assertCertlessPreflightPreservesRefresh(convertingRaw: false)
    }

    func testCertlessRawConversionPreflightPreservesActiveRefreshAndOwnership() async throws {
        try await assertCertlessPreflightPreservesRefresh(convertingRaw: true)
    }

    private func assertCertlessPreflightPreservesRefresh(convertingRaw: Bool) async throws {
        let wasEnforced = CollectionWriteSerializer.enforcesOwnershipRule
        CollectionWriteSerializer.enforcesOwnershipRule = true
        let controller = PriceRefreshController.shared
        defer {
            controller.setPokemonFetchOverrideForTesting(nil)
            controller.dismissSummary()
            CollectionWriteSerializer.enforcesOwnershipRule = wasEnforced
        }
        for storedFinish: PhysicalVariant? in [nil, .normal] {
            let container = try makeContainer(withCard: false)
            let refreshContainer = try makeContainer(withCard: false)
            try CollectionWriteSerializer.perform(container: refreshContainer, timeout: .wait) { context in
                _ = try CollectionStore(context: context).add(
                    .pokemon(Self.card(id: "lifecycle-card"), setCode: "LIF"),
                    resolved: .init(variant: .normal, resolution: .userConfirmed))
            }
            let card = try ProductionRowFixtures.pokemonCard()
            let resolved = ResolvedVariant(variant: .reverse, resolution: .userConfirmed)
            let slab = GradedSlabEvidence(company: .psa, grade: .init(value: "10"),
                certificationNumber: nil, labelCardText: [])
            let identifier = ScanIdentifier.pokemon(setCode: "PRE", cardNumber: "074", printedTotal: 131,
                setDefinition: PokemonSetDefinition(printedCode: "PRE", tcgdexSetID: "sv08.5",
                    officialCount: 131, releaseIndex: 0))
            let (seed, rawMutation) = try CollectionWriteSerializer.perform(container: container, timeout: .wait) { context in
                let store = CollectionStore(context: context)
                let seed = try store.addScannedGraded(
                    underlying: card, company: slab.company, grade: slab.grade, certificationNumber: nil,
                    resolved: .init(variant: storedFinish, resolution: .userConfirmed))
                let raw = convertingRaw ? try store.add(card, resolved: resolved) : nil
                return (seed, raw)
            }
            let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
            let gate = PriceRefreshTestGate()
            let attempts = PriceRefreshAttemptCounter()
            controller.setPokemonFetchOverrideForTesting { printing in
                _ = await attempts.next()
                await withTaskCancellationHandler {
                    await gate.pauseUntilReleased()
                } onCancel: {
                    Task { await gate.release() }
                }
                try Task.checkCancellation()
                return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
            }
            let active = Task { await controller.refresh(Self.request, container: refreshContainer) }
            await gate.waitUntilStarted()
            var writeAttempts = 0
            let mutation: CollectionMutation
            do {
                if let rawMutation {
                    let scan = RecentScan(subject: ScanSubject(identifier: identifier), card: card,
                        resolved: resolved, options: [.normal, .reverse], mutation: rawMutation)
                    let requiresGate = await writer.requiresPriceIdentityExclusivity(forRawConversion: scan, evidence: slab)
                    XCTAssertFalse(requiresGate)
                    mutation = try await CollectionExclusiveWrites.retryingIfRequired {
                        writeAttempts += 1
                        return try await writer.convertRawScanToGraded(scan, evidence: slab)
                    }
                } else {
                    let candidate = CollectionCommitCandidate(resolvedScan: ResolvedScan(
                        request: ScanRequest(subject: ScanSubject(identifier: identifier, slab: slab),
                            purpose: .collection, generation: 0), card: card, resolved: resolved,
                        pokemonPrintRun: nil, options: [.normal, .reverse], gradedOutcome: .unavailable))
                    let requiresGate = await writer.requiresPriceIdentityExclusivity(for: candidate)
                    XCTAssertFalse(requiresGate)
                    mutation = try await CollectionExclusiveWrites.retryingIfRequired {
                        writeAttempts += 1
                        return try await writer.add(candidate)
                    }
                }
            } catch {
                await gate.release()
                _ = await active.value
                throw error
            }
            XCTAssertEqual(writeAttempts, 1, "Ordinary acquisitions must not retry under the identity gate")
            XCTAssertTrue(controller.isPassInFlight, "The paused refresh remains active through the write")
            let attemptsBeforeRelease = await attempts.value()
            XCTAssertEqual(attemptsBeforeRelease, 1)
            await gate.release()
            let refreshResult = await active.value
            XCTAssertTrue(refreshResult.didRun)
            XCTAssertFalse(refreshResult.wasPreempted)
            let finalAttempts = await attempts.value()
            XCTAssertEqual(finalAttempts, 1, "The active provider request must not be cancelled and replayed")

            let fresh = ModelContext(container)
            let rows = try fresh.fetch(FetchDescriptor<CollectedCard>())
            let slabs = rows.filter { $0.itemKind == .gradedCard }
            XCTAssertEqual(slabs.count, 2)
            XCTAssertNotEqual(seed.collectionKey, mutation.collectionKey)
            XCTAssertEqual(slabs.first { $0.collectionKey == seed.collectionKey }?.variant, storedFinish)
            XCTAssertEqual(slabs.first { $0.collectionKey == seed.collectionKey }?.quantity, 1)
            XCTAssertEqual(slabs.first { $0.collectionKey == mutation.collectionKey }?.variant, .reverse)
            XCTAssertEqual(slabs.first { $0.collectionKey == mutation.collectionKey }?.quantity, 1)
            XCTAssertTrue(slabs.allSatisfy { $0.justTCGVariantID == nil && $0.certificationNumber == nil })
            XCTAssertEqual(rows.count, 2)
            XCTAssertEqual(rows.reduce(0) { $0 + $1.quantity }, 2)
            let events = try fresh.fetch(FetchDescriptor<InventoryEvent>())
            let quantities = InventoryLedger.quantities(from: events)
            XCTAssertEqual(quantities[seed.collectionKey], 1)
            XCTAssertEqual(quantities[mutation.collectionKey], 1)
            if let rawMutation { XCTAssertEqual(quantities[rawMutation.collectionKey, default: 0], 0) }
            XCTAssertTrue(CollectionActivity.integrityDefects(
                activities: try fresh.fetch(FetchDescriptor<CollectionActivity>()), events: events).isEmpty)
        }
    }

    func testManualRefreshQueuedBehindAutomaticPassSkipsRecentlyCheckedRows() async throws {
        let container = try makeContainer(withCard: true)
        try insertRecentlyPricedRawCard(in: container)
        let controller = PriceRefreshController()
        let gate = PriceRefreshTestGate()
        let attempts = PriceRefreshAttemptCounter()
        controller.setPokemonFetchOverrideForTesting { printing in
            let attempt = await attempts.next()
            if attempt == 1 { await gate.pauseUntilReleased() }
            return .pokemon(try Self.pricedCard(id: printing.printingID), setCode: "LIF")
        }
        let automatic = Task { await controller.refresh(Self.request, container: container, owner: .background) }
        await gate.waitUntilStarted()
        let manual = Task { await controller.refresh(Self.manualRequest, container: container) }
        for _ in 0..<20 { await Task.yield() }
        let anotherAutomatic = Task { await controller.refresh(Self.request, container: container) }
        for _ in 0..<20 { await Task.yield() }
        await gate.release()
        let results = [await automatic.value, await manual.value, await anotherAutomatic.value]
        XCTAssertTrue(results.allSatisfy { $0.didRun && !$0.targetBuildFailed })
        let count = await attempts.value()
        XCTAssertEqual(count, 1, "The trailing manual pass must reuse the automatic pass's checks")
        XCTAssertEqual(controller.status, .recentlyChecked)
        try assertOldQuoteRemainsStale(in: container)
    }

    func testSuspendedManualRefreshReportsRecentlyCheckedWhenResumed() async throws {
        let container = try makeContainer(withCard: false)
        try insertRecentlyPricedRawCard(in: container)
        let controller = PriceRefreshController()
        let attempts = PriceRefreshAttemptCounter()
        controller.setPokemonFetchOverrideForTesting { printing in
            _ = await attempts.next()
            return .pokemon(try Self.pricedCard(id: printing.printingID), setCode: "LIF")
        }
        let automatic = await controller.refresh(Self.request, container: container)
        XCTAssertFalse(automatic.didRun)
        let suspension = await controller.suspendPasses()
        let queued = await controller.refresh(Self.manualRequest, container: container)
        XCTAssertTrue(queued.wasQueuedDuringSuspension)
        _ = await controller.refresh(Self.request, container: container)
        controller.resume(suspension)
        let drained = await controller.waitForQueuedRefreshesToFinish()
        XCTAssertEqual(drained?.didRun, false)
        let count = await attempts.value()
        XCTAssertEqual(count, 0)
        XCTAssertEqual(controller.status, .recentlyChecked)
        try assertOldQuoteRemainsStale(in: container)
    }

    func testSecondManualRefreshSkipsProviderAfterSuccessfulCheck() async throws {
        let container = try makeContainer(withCard: true)
        try insertRecentlyPricedRawCard(in: container)
        let controller = PriceRefreshController()
        let attempts = PriceRefreshAttemptCounter()
        controller.setPokemonFetchOverrideForTesting { printing in
            _ = await attempts.next()
            return .pokemon(try Self.pricedCard(id: printing.printingID), setCode: "LIF")
        }
        let first = await controller.refresh(Self.manualRequest, container: container)
        XCTAssertTrue(first.didRun)
        let second = await controller.refresh(Self.manualRequest, container: container)
        XCTAssertFalse(second.didRun)
        let providerCalls = await attempts.value()
        XCTAssertEqual(providerCalls, 1)
        XCTAssertEqual(controller.status, .recentlyChecked)
    }

    private func insertRecentlyPricedRawCard(in container: ModelContainer) throws {
        let context = container.mainContext
        let row = CollectedCard(collectionKey: "lifecycle-recent#normal", game: .pokemon,
            providerID: "lifecycle-recent", name: "Lifecycle Card", setName: "Lifecycle Set",
            setCode: "LIF", cardNumber: "1", rarity: "Common",
            imageURL: "https://example.com/card.png", thumbnailURL: "https://example.com/thumb.png",
            variant: .normal, variantResolution: .userConfirmed)
        context.insert(row)
        try context.save()
        let store = PriceStore(context: context)
        XCTAssertTrue(store.store(.price(NormalizedPrice(unitMarketPriceUSD: 5, currencyCode: "USD",
            source: .tcgplayer, sourceVariantID: "normal", sourceUpdatedAt: Self.oldSourceDate,
            fetchedAt: .now)), game: .pokemon, printingID: row.priceStorageID, variantID: row.variantID))
        XCTAssertTrue(store.save())
    }

    private func assertOldQuoteRemainsStale(in container: ModelContainer) throws {
        let context = ModelContext(container)
        let row = try XCTUnwrap(context.fetch(FetchDescriptor<CollectedCard>()).first { $0.providerID == "lifecycle-recent" })
        let record = try XCTUnwrap(PriceStore(context: context).record(forKey: row.priceKey))
        XCTAssertEqual(record.sourceUpdatedAt, Self.oldSourceDate)
        XCTAssertEqual(record.effectiveUnitMarketPriceUSD, 5)
        XCTAssertEqual(record.display.state(), .stale)
        XCTAssertNotNil(record.display.lastCheckedAt)
    }

    private static let oldSourceDate = Date(timeIntervalSince1970: 946684800)
    private static let manualRequest = PriceRefreshRequest(usesPriceFallback: false,
        includeImported: true, forceUnsupportedRetry: false, sortOldestFirst: true,
        maximumTargetCount: nil, markRecentlyCheckedIfEmpty: true, intent: .manual)

    nonisolated private static func pricedCard(id: String) throws -> TCGdexCard {
        let json = """
        {"id":"\(id)","localId":"1","name":"Lifecycle Card","image":"https://example.com/card",
         "set":{"id":"LIF","name":"Lifecycle Set","cardCount":{"total":1,"official":1}},
         "variants":{"normal":true,"holo":false,"reverse":false,"firstEdition":false},
         "pricing":{"tcgplayer":{"updated":"2000-01-01T00:00:00Z","unit":"USD","normal":{"marketPrice":5}}}}
        """
        return try JSONDecoder().decode(TCGdexCard.self, from: Data(json.utf8))
    }

    func testCatalogOutageCountsRequestsAndIsolatesProviders() {
        func outcomes(_ game: CardGame, count: Int, result: PriceFetchOutcome.Result) -> [PriceFetchOutcome] {
            (0..<count).map {
                .init(printing: .init(game: game, printingID: "card-\($0)", setCode: "TST", importedIdentity: nil), result: result)
            }
        }
        var availability = PriceRefreshController.CatalogAvailability()
        // One failed 75-card HTTP request cannot exhaust the retry budget.
        availability.record(outcomes(.magic, count: 75, result: .unreachable))
        XCTAssertFalse(availability.isUnavailable(.magic))
        XCTAssertFalse(availability.isUnavailable(.pokemon))
        for _ in 0..<3 {
            availability.record(outcomes(.pokemon, count: 1, result: .failed))
            availability.record(outcomes(.magic, count: 75, result: .unreachable))
        }
        XCTAssertTrue(availability.isUnavailable(.magic))
        XCTAssertFalse(availability.isUnavailable(.pokemon), "Magic outages must not skip pending Pokémon requests")
        availability.record(outcomes(.magic, count: 1, result: .failed))
        XCTAssertFalse(availability.isUnavailable(.magic), "A completed in-flight response clears that provider's cutoff")
        availability.record(outcomes(.pokemon, count: 1, result: .unreachable))
        availability.record(outcomes(.pokemon, count: 1, result: .cancelled))
        XCTAssertFalse(availability.isUnavailable(.pokemon))
    }

    func testMagicRefreshPricesAMergedPrintingThroughItsNewID() async throws {
        let old = "00000000-0000-4000-8000-000000000b01"
        let alsoOld = "00000000-0000-4000-8000-000000000b02"
        let deleted = "00000000-0000-4000-8000-000000000b03"
        let kept = "00000000-0000-4000-8000-000000000b04"
        let target = "00000000-0000-4000-8000-000000000b09"
        func printing(_ id: String) -> PriceTarget.Printing {
            .init(game: .magic, printingID: id, setCode: "TST", importedIdentity: nil)
        }
        let keptCard = try JSONDecoder().decode(ScryfallCard.self, from: Self.magicCardJSON(id: kept, usd: "1.00"))
        let outcomes = [
            PriceFetchOutcome(printing: printing(kept), result: .card(.magic(keptCard))),
            PriceFetchOutcome(printing: printing(old), result: .failed),
            PriceFetchOutcome(printing: printing(alsoOld), result: .failed),
            PriceFetchOutcome(printing: printing(deleted), result: .failed),
        ]
        let notFound = [printing(old), printing(alsoOld), printing(deleted)]
        let merged = [old: target, alsoOld: target.uppercased()]
        let requests = MergeStubURLProtocol.Requests()
        let session = MergeStubURLProtocol.session()
        defer { session.invalidateAndCancel(); MergeStubURLProtocol.setHandler(nil) }
        let scryfall = ScryfallService(breaker: TCGdexCircuitBreaker(), session: session)

        MergeStubURLProtocol.setHandler { request, body in
            requests.append(body)
            return (200, Data(#"{"object":"list","not_found":[],"data":["# .utf8)
                + Self.magicCardJSON(id: target, usd: "4.50") + Data("]}".utf8))
        }
        let followed = await PriceRefreshController.followingMagicMerges(
            outcomes, notFound: notFound, merged: merged, scryfall: scryfall)
        XCTAssertEqual(requests.values, [[target]], "Both merged rows share one request for the new printing")
        XCTAssertEqual(followed.map(\.printing), outcomes.map(\.printing), "Rows keep their stored IDs")
        for index in [1, 2] {
            guard case let .card(card) = followed[index].result else { return XCTFail("Merged row not priced") }
            XCTAssertEqual(card.providerID, target)
            XCTAssertEqual(CardPricing.price(for: card, variant: .nonfoil, magicTreatments: card.magicTreatments(for: .nonfoil), pokemonPrintRun: nil,
                                             at: .now).usablePrice?.unitMarketPriceUSD, 4.50)
        }
        guard case .card = followed[0].result else { return XCTFail("A found card is unchanged") }
        guard case .failed = followed[3].result else { return XCTFail("A deletion stays a data miss") }

        // The new printing gone too: a plain miss. A server error: an outage.
        MergeStubURLProtocol.setHandler { _, _ in
            (200, Data(#"{"object":"list","not_found":[{"id":"\#(target)"}],"data":[]}"#.utf8))
        }
        let missing = await PriceRefreshController.followingMagicMerges(
            outcomes, notFound: notFound, merged: merged, scryfall: scryfall)
        guard case .failed = missing[1].result else { return XCTFail("Expected a data miss") }
        MergeStubURLProtocol.setHandler { _, _ in (500, Data()) }
        let outage = await PriceRefreshController.followingMagicMerges(
            outcomes, notFound: notFound, merged: merged, scryfall: scryfall)
        guard case .unreachable = outage[1].result, case .unreachable = outage[2].result else {
            return XCTFail("A failed follow-up request is not a miss for these cards")
        }
        guard case .failed = outage[3].result else { return XCTFail("Unrelated rows are untouched") }
    }

    func testMagicRefreshFollowsAMergeForOneCardAndReusesABatchTarget() async throws {
        let old = "00000000-0000-4000-8000-000000000c01"
        let target = "00000000-0000-4000-8000-000000000c09"
        func printing(_ id: String) -> PriceTarget.Printing {
            .init(game: .magic, printingID: id, setCode: "TST", importedIdentity: nil)
        }
        let requests = MergeStubURLProtocol.Requests()
        let session = MergeStubURLProtocol.session()
        defer { session.invalidateAndCancel(); MergeStubURLProtocol.setHandler(nil) }
        let scryfall = ScryfallService(breaker: TCGdexCircuitBreaker(), session: session)
        let merges: @Sendable ([String]) async -> [String: String] = { ids in
            ids.contains(old) ? [old: target] : [:]
        }

        // One stale card takes the single-card path, which follows too.
        MergeStubURLProtocol.setHandler { request, ids in
            let path = request.url?.path ?? ""
            requests.append([path])
            return path == "/cards/\(target)" ? (200, Self.magicCardJSON(id: target, usd: "4.50")) : (404, Data())
        }
        let single = await PriceRefreshController.fetchBatch(
            [printing(old)], batchID: UUID(), tcgdex: TCGdexService(), scryfall: scryfall,
            importedResolver: ImportedCardResolver(), mergedPrintingIDs: merges)
        XCTAssertEqual(requests.values, [["/cards/\(old)"], ["/cards/\(target)"]])
        XCTAssertEqual(single.map(\.printing), [printing(old)])
        guard case let .card(card)? = single.first?.result else { return XCTFail("A merged card is priced") }
        XCTAssertEqual(card.providerID, target)

        // Without the catalog, a missing card stays a plain miss.
        let unfollowed = await PriceRefreshController.fetchBatch(
            [printing(old)], batchID: UUID(), tcgdex: TCGdexService(), scryfall: scryfall,
            importedResolver: ImportedCardResolver())
        guard case .failed? = unfollowed.first?.result else { return XCTFail("Expected a data miss") }

        // The merged-into card already in the batch is reused: one request.
        let batchRequests = MergeStubURLProtocol.Requests()
        MergeStubURLProtocol.setHandler { _, ids in
            batchRequests.append(ids)
            return (200, Data(#"{"object":"list","not_found":[{"id":"\#(old)"}],"data":["# .utf8)
                + Self.magicCardJSON(id: target, usd: "4.50") + Data("]}".utf8))
        }
        let batch = await PriceRefreshController.fetchBatch(
            [printing(old), printing(target)], batchID: UUID(), tcgdex: TCGdexService(), scryfall: scryfall,
            importedResolver: ImportedCardResolver(), mergedPrintingIDs: merges)
        XCTAssertEqual(batchRequests.values, [[old, target]])
        for outcome in batch {
            guard case let .card(card) = outcome.result else { return XCTFail("\(outcome.printing.printingID) not priced") }
            XCTAssertEqual(card.providerID, target)
        }
    }

    /// Stage 4, PR 4.6 outage drill: a full manual refresh of Magic rows
    /// through `/cards/collection` while Scryfall answers 429, 500, 503 or
    /// times out. Dated prices and their dates stay, no row is marked failed,
    /// and a 429 (or a 503 with Retry-After) locks the shared pacer so the
    /// next run sends nothing. Recovery then prices normally.
    func testMagicRefreshOutageDrillKeepsDatedPricesAndLocksThePacer() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let store = CollectionStore(context: context)
        let ids = ["00000000-0000-4000-8000-000000000f01", "00000000-0000-4000-8000-000000000f02"]
        @Sendable func cardJSON(_ id: String, usd: String) -> String {
            """
            {"id":"\(id)","name":"Drill \(id.suffix(1))","set":"tst","set_name":"Test","collector_number":"\(id.suffix(1))",\
            "lang":"en","digital":false,"finishes":["nonfoil"],"prices":{"usd":"\(usd)"},\
            "image_uris":{"small":"https://cards.scryfall.io/small/front/\(id).jpg",\
            "normal":"https://cards.scryfall.io/normal/front/\(id).jpg"}}
            """
        }
        func card(_ id: String, usd: String) throws -> ScryfallCard {
            try JSONDecoder().decode(ScryfallCard.self, from: Data(cardJSON(id, usd: usd).utf8))
        }
        let dated = Date.now.addingTimeInterval(-3 * 86_400)
        var keys: [String] = []
        for id in ids {
            let live = IdentifiedCard.magic(try card(id, usd: "2.00"))
            let key = try store.add(live, resolved: .init(variant: .nonfoil, resolution: .userConfirmed)).collectionKey
            let quote = CardPricing.price(for: live, variant: .nonfoil, magicTreatments: [], at: dated)
            XCTAssertTrue(PriceStore(context: context).storeOwnedPrice(quote, collectionKey: key, at: dated,
                                                                       refreshCheckedAt: dated))
            keys.append(key)
        }
        try context.save()
        func prices() throws -> [(Double?, Date?, Date?)] {
            let fresh = PriceStore(context: ModelContext(container))
            return try keys.map { key in
                let row = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<CollectedCard>(
                    predicate: #Predicate { $0.collectionKey == key })).first)
                let record = try XCTUnwrap(fresh.record(forKey: row.priceKey))
                return (record.effectiveUnitMarketPriceUSD, record.fetchedAt, record.lastFailureAt)
            }
        }
        let before = try prices()
        XCTAssertEqual(before.map(\.0), [2.0, 2.0])

        let worker = PriceRefreshModelActor(modelContainer: container)
        let requests = MergeStubURLProtocol.Requests()
        let session = MergeStubURLProtocol.session()
        defer {
            session.invalidateAndCancel()
            MergeStubURLProtocol.setHandler(nil)
            MergeStubURLProtocol.setResponseHeaders([:])
            MergeStubURLProtocol.setTransportError(nil)
        }
        func run(_ pacer: ScryfallRequestPacer) async throws -> PriceRefreshWorkResult {
            await worker.setScryfallServiceForTesting(ScryfallService(breaker: TCGdexCircuitBreaker(), session: session,
                                                                      pacer: pacer))
            let outcome = await worker.run(.init(usesPriceFallback: false, includeImported: true,
                forceUnsupportedRetry: true, sortOldestFirst: false, maximumTargetCount: nil,
                markRecentlyCheckedIfEmpty: false, intent: .manual), progress: { _ in }, shouldContinue: nil)
            guard case let .completed(result) = outcome else {
                XCTFail("Refresh did not complete: \(outcome)")
                throw CancellationError()
            }
            return result
        }

        struct Scenario { let name: String; let status: Int; let headers: [String: String]; let error: URLError?
                          let lockout: ClosedRange<TimeInterval>? }
        let scenarios = [
            Scenario(name: "429", status: 429, headers: [:], error: nil, lockout: 20...30),
            Scenario(name: "500", status: 500, headers: [:], error: nil, lockout: nil),
            Scenario(name: "503 with Retry-After", status: 503, headers: ["Retry-After": "120"], error: nil,
                     lockout: 110...120),
            Scenario(name: "timeout", status: 200, headers: [:], error: URLError(.timedOut), lockout: nil),
        ]
        for scenario in scenarios {
            let pacer = ScryfallRequestPacer(searchSpacing: .zero, generalSpacing: .zero)
            let count = requests.values.count
            MergeStubURLProtocol.setResponseHeaders(scenario.headers)
            MergeStubURLProtocol.setTransportError(scenario.error)
            MergeStubURLProtocol.setHandler { request, ids in
                requests.append([request.url?.path ?? ""] + ids)
                return (scenario.status, Data(#"{"object":"error"}"#.utf8))
            }
            let result = try await run(pacer)
            XCTAssertEqual(result.priced, 0, scenario.name)
            XCTAssertEqual(result.failed, 0, "\(scenario.name) blames no card")
            XCTAssertFalse(result.changedPrices, scenario.name)
            XCTAssertTrue(result.providerUnreachable, "\(scenario.name) reads as an outage")
            XCTAssertEqual(requests.values.count - count, 1, "\(scenario.name): one batch request for both rows")
            XCTAssertEqual(requests.values.last?.first, "/cards/collection")
            let after = try prices()
            XCTAssertEqual(after.map(\.0), before.map(\.0), "\(scenario.name) keeps dated prices")
            XCTAssertEqual(after.map(\.1), before.map(\.1), "\(scenario.name) keeps price dates")
            XCTAssertEqual(after.map(\.2), [nil, nil], "\(scenario.name) records no failure")
            let remaining = await pacer.lockoutRemaining
            if let lockout = scenario.lockout {
                let seconds = try XCTUnwrap(remaining, "\(scenario.name) locks the pacer")
                XCTAssertTrue(lockout.contains(seconds), "\(scenario.name) lockout \(seconds)")
                // While locked, the next refresh sends nothing and still keeps prices.
                let locked = requests.values.count
                let lockedRun = try await run(pacer)
                XCTAssertEqual(requests.values.count, locked, "\(scenario.name): no request during the lockout")
                XCTAssertTrue(lockedRun.providerUnreachable, "\(scenario.name): the lockout reads as an outage")
                XCTAssertEqual(try prices().map(\.0), before.map(\.0))
            } else {
                XCTAssertNil(remaining, "\(scenario.name) does not lock the pacer")
            }
        }

        // A single price check surfaces the outage instead of "no price", so
        // the caller keeps its dated quote.
        let lockedPacer = ScryfallRequestPacer(searchSpacing: .zero, generalSpacing: .zero)
        await lockedPacer.recordRateLimit(retryAfter: nil)
        let request = GamePriceRequest(
            identity: .init(game: .magic, printingID: ids[0], setID: "tst", displaySetCode: "TST", cardNumber: "1",
                            language: "en"),
            variant: .nonfoil, pokemonPrintRun: nil, catalogRefreshOverride: nil)
        do {
            _ = try await MagicPriceAdapter(scryfall: ScryfallService(breaker: TCGdexCircuitBreaker(), session: session,
                                                                      pacer: lockedPacer)).refresh(request)
            XCTFail("A locked-out price check must throw")
        } catch ScryfallError.rateLimited {}

        // Recovery: the next refresh prices both rows normally.
        MergeStubURLProtocol.setResponseHeaders([:])
        MergeStubURLProtocol.setTransportError(nil)
        MergeStubURLProtocol.setHandler { request, requested in
            requests.append([request.url?.path ?? ""] + requested)
            let cards = requested.map { cardJSON($0, usd: "3.50") }.joined(separator: ",")
            return (200, Data(#"{"object":"list","not_found":[],"data":["#.utf8) + Data(cards.utf8) + Data("]}".utf8))
        }
        let recovered = try await run(ScryfallRequestPacer(searchSpacing: .zero, generalSpacing: .zero))
        XCTAssertEqual(recovered.priced, 2)
        XCTAssertEqual(try prices().map(\.0), [3.5, 3.5])
    }

    private static func magicCardJSON(id: String, usd: String) -> Data {
        Data(#"{"id":"\#(id)","name":"Merged","set":"tst","set_name":"Test","collector_number":"1","lang":"en","digital":false,"finishes":["nonfoil"],"prices":{"usd":"\#(usd)"}}"#.utf8)
    }

    func testMixedCollectionKeepsExactMagicIDsInFullBatches() {
        let magic = (0..<151).map {
            PriceTarget.Printing(game: .magic, printingID: "magic-\($0)", setCode: "TST", importedIdentity: nil)
        }
        let pokemon = (0..<151).map {
            PriceTarget.Printing(game: .pokemon, printingID: "pokemon-\($0)", setCode: "TST", importedIdentity: nil)
        }
        let imported = PriceTarget.Printing(game: .magic, printingID: "csv:imported", setCode: "TST",
            importedIdentity: .init(name: "Imported", setName: "Test", cardNumber: "1"))
        let interleaved = zip(magic, pokemon).flatMap { [$0, $1] } + [imported]

        let batches = PriceRefreshController.catalogRequestBatches(interleaved)
        let magicBatches = batches.filter { $0.first?.game == .magic && $0.first?.importedIdentity == nil }

        XCTAssertEqual(magicBatches.map(\.count), [75, 75, 1])
        XCTAssertEqual(magicBatches.flatMap { $0 }, magic, "Every exact ID stays in order within Magic batches")
        XCTAssertEqual(batches.filter { $0.first?.game == .pokemon }.flatMap { $0 }, pokemon)
        XCTAssertEqual(batches.last, [imported], "Imports still require individual identity resolution")
        XCTAssertEqual(batches.count, 155, "An interleaved collection must not cost 303 requests")
        XCTAssertEqual(Set(batches.flatMap { $0 }), Set(interleaved))
        XCTAssertEqual(batches.flatMap { $0 }.count, interleaved.count)
        XCTAssertTrue(PriceRefreshController.catalogRequestBatches([]).isEmpty)
    }

    func testProgressRelayPublishesTrailingCountWhileProviderIsIdle() async {
        let published = expectation(description: "Trailing count publishes without another provider answer")
        var counts: [Int] = []
        let relay = PriceRefreshProgressRelay { value in
            guard case let .catalog(completed, _) = value else { return }
            counts.append(completed)
            published.fulfill()
        }
        await relay.offer(.catalog(completed: 116, total: 826))
        await relay.offer(.catalog(completed: 117, total: 826))

        await fulfillment(of: [published], timeout: 3)
        XCTAssertEqual(counts, [117], "The timer delivers the latest count without waiting for 15 percent")
        await relay.flushNow()
    }

    func testProgressRelayKeepsCountsWithinOnePercentAndLatestPricePerKey() async {
        var counts: [Int] = []
        var receivedPrices: [String: PriceDisplay] = [:]
        let relay = PriceRefreshProgressRelay { value in
            switch value {
            case let .catalog(completed, _): counts.append(completed)
            case let .prices(deltas):
                for delta in deltas { receivedPrices[delta.key] = delta.display }
            default: break
            }
        }
        let old = PriceDisplay(amount: 10, source: .tcgplayer)
        let latest = PriceDisplay(amount: 12, source: .tcgplayer)
        await relay.offer(.catalog(completed: 116, total: 826))
        await relay.flushNow()
        await relay.offer(.prices([PriceDelta(key: "one", display: old), PriceDelta(key: "two", display: old)]))
        await relay.offer(.catalog(completed: 117, total: 826))
        await relay.offer(.prices([PriceDelta(key: "one", display: latest)]))
        await relay.offer(.catalog(completed: 118, total: 826))
        await relay.flushNow()

        XCTAssertEqual(counts, [116, 118], "A trailing count must publish even within the same percentage")
        XCTAssertEqual(receivedPrices, ["one": latest, "two": old], "Progress coalescing must not lose price changes")
    }

    func testCappedRefreshSkipsDisabledSealedRowsBeforeSelectingRawWork() async throws {
        let container = try makeContainer(withCard: true)
        let context = container.mainContext
        let raw = try XCTUnwrap(context.fetch(FetchDescriptor<CollectedCard>()).first)
        XCTAssertTrue(PriceStore(context: context).recordFailure(game: raw.cardGame,
            printingID: raw.priceStorageID, variantID: raw.variantID,
            at: .now.addingTimeInterval(-9 * 60 * 60)))
        for index in 0..<3 {
            let row = CollectedCard(collectionKey: "sealed-\(index)", game: .pokemon,
                providerID: "sealed-\(index)", name: "Sealed Box \(index)", setName: "Lifecycle Set",
                setCode: "LIF", cardNumber: "", rarity: nil,
                imageURL: "https://example.com/box.png", thumbnailURL: nil,
                variant: nil, variantResolution: .imported)
            row.itemKindRaw = CollectionItemKind.sealedProduct.rawValue
            row.justTCGVariantID = "sealed-market-\(index)"
            context.insert(row)
        }
        try context.save()
        let controller = PriceRefreshController()
        let attempts = PriceRefreshAttemptCounter()
        controller.setPokemonFetchOverrideForTesting { printing in
            _ = await attempts.next()
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }
        let request = PriceRefreshRequest(usesPriceFallback: false, includeImported: true,
            forceUnsupportedRetry: false, sortOldestFirst: true,
            maximumTargetCount: 3, markRecentlyCheckedIfEmpty: false)

        // No catalog price is supplied, so this raw target stays eligible for
        // the second pass. The sealed entries must not monopolize either pass.
        for _ in 0..<2 {
            let result = await controller.refresh(request, container: container, owner: .background)
            XCTAssertTrue(result.didRun)
            XCTAssertFalse(result.targetBuildFailed)
        }
        let count = await attempts.value()
        XCTAssertEqual(count, 2)
        let fresh = ModelContext(container)
        let sealed = try fresh.fetch(FetchDescriptor<CollectedCard>()).filter { $0.itemKind == .sealedProduct }
        XCTAssertEqual(sealed.count, 3)
        for row in sealed {
            XCTAssertNil(PriceStore(context: fresh).record(forKey: row.priceKey),
                "Skipping unavailable work must not fabricate a provider check")
        }
    }

    func testBoundedRefreshEligibilityPreservesVendorArtworkAndCredentialRecovery() throws {
        let container = try makeContainer(withCard: true)
        var target = try XCTUnwrap(PriceRefreshTargets.make(context: container.mainContext,
            usesPriceFallback: false, includeImported: true).first)
        let pricing = PriceQuoteService()
        func eligible(fallback: Bool, credentials: Bool) -> Bool {
            PriceRefreshController.canAttemptRefresh(target, usesPriceFallback: fallback,
                hasVendorCredentials: credentials, pricing: pricing)
        }
        XCTAssertTrue(eligible(fallback: false, credentials: false), "Raw catalog work needs no vendor key")
        target.itemKind = .sealedProduct
        XCTAssertFalse(eligible(fallback: false, credentials: true))
        XCTAssertFalse(eligible(fallback: true, credentials: false))
        XCTAssertTrue(eligible(fallback: true, credentials: true))
        target.needsArtwork = true
        XCTAssertTrue(eligible(fallback: false, credentials: true), "Sealed artwork has its own vendor exception")
        XCTAssertFalse(eligible(fallback: false, credentials: false))
        target.itemKind = .gradedCard
        target.marketVariantID = "bound-slab"
        XCTAssertFalse(eligible(fallback: true, credentials: false))
        XCTAssertTrue(eligible(fallback: false, credentials: true), "Graded pricing is independent of raw fallback")
        target.marketVariantID = nil
        XCTAssertTrue(eligible(fallback: false, credentials: false), "Incomplete slabs still receive their local capability stamp")
        target.gradedIdentity = .init(name: "Lifecycle Card", setName: "Lifecycle Set",
            collectorNumber: "1", catalogID: "lifecycle-card", pokemonPrintRun: nil)
        target.gradingCompany = .psa
        target.grade = "10"
        XCTAssertFalse(eligible(fallback: false, credentials: false))
        XCTAssertTrue(eligible(fallback: false, credentials: true))
    }

    func testAutomaticRefreshWaitsADayForMagicButKeepsEightHoursForOtherGamesAndManualRefresh() {
        let pricing = PriceQuoteService()
        let tenHoursAgo = Date.now.addingTimeInterval(-10 * 60 * 60)
        func target(
            _ game: CardGame, checkedAt: Date, hasPrice: Bool = true, imported: ImportedPriceIdentity? = nil
        ) -> PriceTarget {
            PriceTarget(
                game: game, printingID: "\(game.rawValue)-printing", catalogPrintingID: nil, setCode: "SET",
                variantID: PhysicalVariant.normal.id, importedIdentity: imported,
                catalogMetadataCheckedAt: imported == nil ? nil : checkedAt,
                lastFailureAt: nil, lastFailureReasonRaw: nil, hasPrice: hasPrice, lastCheckedAt: checkedAt
            )
        }
        func selected(_ target: PriceTarget, automatic: Bool) -> Bool {
            !PriceRefreshController.staleTargets(
                from: [target], pricing: pricing, usesGameRefreshIntervals: automatic
            ).isEmpty
        }
        XCTAssertEqual(pricing.automaticRefreshInterval(for: .magic), 24 * 60 * 60)
        XCTAssertEqual(pricing.automaticRefreshInterval(for: .pokemon), PriceRefreshController.automaticRefreshInterval)
        XCTAssertFalse(selected(target(.magic, checkedAt: tenHoursAgo), automatic: true))
        XCTAssertTrue(selected(target(.magic, checkedAt: tenHoursAgo), automatic: false))
        XCTAssertTrue(selected(target(.magic, checkedAt: .now.addingTimeInterval(-25 * 60 * 60)), automatic: true))
        XCTAssertTrue(selected(target(.pokemon, checkedAt: tenHoursAgo), automatic: true))

        // An unpriced row and an imported row's metadata make the same request.
        let unpriced = target(.magic, checkedAt: tenHoursAgo, hasPrice: false)
        XCTAssertFalse(selected(unpriced, automatic: true))
        XCTAssertTrue(selected(unpriced, automatic: false))
        let imported = target(.magic, checkedAt: tenHoursAgo,
                              imported: .init(name: "Imported", setName: "Test", cardNumber: "1"))
        XCTAssertFalse(selected(imported, automatic: true))
        XCTAssertTrue(selected(imported, automatic: false))
    }

    func testUnboundGradedFinishMustBeConfirmedBeforeLookupAndSettingsRetryOverridesRecentMiss() {
        var target = PriceTarget(
            game: .pokemon, printingID: "graded:review-psa10", catalogPrintingID: "sv10-085",
            setCode: "DRI", variantID: nil, importedIdentity: nil,
            catalogMetadataCheckedAt: nil, lastFailureAt: nil,
            lastFailureReasonRaw: PricingDiagnosticReason.gradedFinishUnresolved.rawValue,
            hasPrice: false, lastCheckedAt: .now
        )
        target.itemKind = .gradedCard
        target.gradedIdentity = .init(name: "Example Pokémon", setName: "Destined Rivals",
            collectorNumber: "085", catalogID: "sv10-085")
        target.gradingCompany = .psa
        target.grade = "10"

        XCTAssertFalse(target.canResolveGradedVariant)
        XCTAssertTrue(PriceRefreshController.staleTargets(from: [target], forceUnsupportedRetry: true).isEmpty)

        target.variantID = PhysicalVariant.normal.id
        XCTAssertTrue(target.canResolveGradedVariant)
        XCTAssertEqual(PriceRefreshController.staleTargets(from: [target]).count, 1,
            "Correcting the physical finish must unblock a previously unresolved slab")

        target.lastFailureReasonRaw = PricingDiagnosticReason.gradedGradeNotTracked.rawValue
        XCTAssertTrue(PriceRefreshController.staleTargets(from: [target]).isEmpty,
            "Automatic graded coverage retries remain weekly")
        XCTAssertEqual(PriceRefreshController.staleTargets(from: [target], forceUnsupportedRetry: true).count, 1,
            "Updating vendor credentials can retry without waiting a week")
    }

    func testEmptyAutomaticPassNotifiesObserversWhenQueueEndsWithoutStatusChange() async throws {
        let container = try makeContainer(withCard: false)
        let controller = PriceRefreshController()
        var observedBusyStates: [Bool] = []
        let observation = controller.objectWillChange.sink {
            observedBusyStates.append(controller.isPassInFlight)
        }
        defer { observation.cancel() }

        let result = await controller.refresh(Self.request, container: container)

        XCTAssertFalse(result.didRun)
        XCTAssertFalse(controller.isPassInFlight)
        if case .idle = controller.status {} else { XCTFail("An empty automatic pass stays idle") }
        XCTAssertTrue(observedBusyStates.contains(true),
                      "The UI must receive the terminal notification while queue ownership clears")
    }

    func testForegroundJoinPromotesQueueAndBackgroundCancelIsScoped() async throws {
        let container = try makeContainer(withCard: true)
        let controller = PriceRefreshController()
        let gate = PriceRefreshTestGate()
        controller.setPokemonFetchOverrideForTesting { printing in
            await gate.pauseUntilReleased()
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }

        let backgroundPass = Task {
            await controller.refresh(
                Self.request,
                container: container,
                owner: .background
            )
        }
        await gate.waitUntilStarted()

        let foregroundJoin = Task {
            await controller.refresh(
                Self.request,
                container: container,
                owner: .foreground
            )
        }
        for _ in 0..<20 where controller.activeRefreshOwner != .foreground {
            await Task.yield()
        }
        XCTAssertEqual(controller.activeRefreshOwner, .foreground)
        XCTAssertFalse(controller.cancelRefresh(onlyIfOwnedBy: .background))

        await gate.release()
        let foregroundResult = await foregroundJoin.value
        let backgroundResult = await backgroundPass.value
        XCTAssertFalse(foregroundResult.wasPreempted)
        XCTAssertFalse(backgroundResult.wasPreempted)
    }

    func testForegroundStartupPreemptsBackgroundQueueAndSignalsCompletion() async throws {
        let container = try makeContainer(withCard: true)
        let controller = PriceRefreshController()
        let signal = PriceRefreshCompletionSignal()
        controller.registerCompletionSignal(signal)
        let gate = PriceRefreshTestGate()
        controller.setPokemonFetchOverrideForTesting { printing in
            try await gate.pauseUntilCancelled()
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }

        let backgroundPass = Task {
            await controller.refresh(
                Self.request,
                container: container,
                owner: .background
            )
        }
        await gate.waitUntilStarted()

        let preempted = await controller.preemptBackgroundPass()
        XCTAssertTrue(preempted)
        let result = await backgroundPass.value
        XCTAssertTrue(result.wasPreempted)
        XCTAssertEqual(signal.generation, 1)
    }

    func testForegroundPreemptionStopsTheUnstructuredBackgroundQueueBeforeJoiningRun() async throws {
        let container = try makeContainer(withCard: true)
        let controller = PriceRefreshController()
        let gate = PriceRefreshTestGate()
        controller.setPokemonFetchOverrideForTesting { printing in
            try await gate.pauseUntilCancelled()
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }

        let backgroundRun = Task {
            let result = await controller.refresh(
                Self.request,
                container: container,
                owner: .background
            )
            return result.wasPreempted
        }
        await gate.waitUntilStarted()

        let overlappingRun = Task {
            try? await Task.sleep(for: .seconds(2))
            return Task.isCancelled
        }
        await BackgroundPriceRefresh.preemptBackgroundRunsForForeground(
            tasks: [backgroundRun, overlappingRun],
            refreshController: controller
        )

        let overlappingWasCancelled = await overlappingRun.value
        XCTAssertTrue(overlappingWasCancelled)
        let wasPreempted = await backgroundRun.value
        XCTAssertTrue(wasPreempted)
        XCTAssertFalse(controller.isPassInFlight)
    }

    func testBackgroundExpirationCancelsOnlyMatchingRunID() async throws {
        let container = try makeContainer(withCard: true)
        let controller = PriceRefreshController()
        let runA = UUID()
        let runB = UUID()

        let gate1 = PriceRefreshTestGate()
        controller.setPokemonFetchOverrideForTesting { printing in
            try await gate1.pauseUntilCancelled()
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }
        let pass1 = Task {
            await controller.refresh(
                Self.request,
                container: container,
                owner: .background,
                ownerRunID: runA
            )
        }
        await gate1.waitUntilStarted()
        XCTAssertEqual(controller.activeRefreshRunID, runA)
        XCTAssertFalse(controller.cancelRefresh(onlyIfOwnedBy: .background, runID: runB))
        await gate1.release()
        let result1 = await pass1.value
        XCTAssertFalse(result1.wasPreempted)

        let gate2 = PriceRefreshTestGate()
        controller.setPokemonFetchOverrideForTesting { printing in
            try await gate2.pauseUntilCancelled()
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }
        let pass2 = Task {
            await controller.refresh(
                Self.request,
                container: container,
                owner: .background,
                ownerRunID: runA
            )
        }
        await gate2.waitUntilStarted()
        XCTAssertTrue(controller.cancelRefresh(onlyIfOwnedBy: .background, runID: runA))
        let result2 = await pass2.value
        XCTAssertTrue(result2.wasPreempted)

        let gate3 = PriceRefreshTestGate()
        controller.setPokemonFetchOverrideForTesting { printing in
            try await gate3.pauseUntilCancelled()
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }
        let pass3 = Task {
            await controller.refresh(
                Self.request,
                container: container,
                owner: .background,
                ownerRunID: runA
            )
        }
        await gate3.waitUntilStarted()
        let foregroundJoin = Task {
            await controller.refresh(
                Self.request,
                container: container,
                owner: .foreground
            )
        }
        for _ in 0..<20 where controller.activeRefreshOwner != .foreground {
            await Task.yield()
        }
        XCTAssertEqual(controller.activeRefreshOwner, .foreground)
        XCTAssertNil(controller.activeRefreshRunID)
        XCTAssertFalse(controller.cancelRefresh(onlyIfOwnedBy: .background, runID: runA))
        await gate3.release()
        _ = await foregroundJoin.value
        let result3 = await pass3.value
        XCTAssertFalse(result3.wasPreempted)
    }

    func testBackgroundPreemptionUnwindsRegisteredActiveRun() async throws {
        let runID = UUID()
        let gate = PriceRefreshTestGate()
        let registeredTask = Task<Bool, Never> {
            try? await gate.pauseUntilCancelled()
            return Task.isCancelled
        }
        BackgroundPriceRefresh.registerActiveRunForTesting(id: runID, task: registeredTask)
        defer { BackgroundPriceRefresh.clearActiveRunForTesting(id: runID) }

        await gate.waitUntilStarted()
        let preempted = await BackgroundPriceRefresh.preemptActiveRunForForeground()
        XCTAssertTrue(preempted)
        XCTAssertFalse(BackgroundPriceRefresh.hasActiveRunForTesting(id: runID))
        let wasCancelled = await registeredTask.value
        XCTAssertTrue(wasCancelled)
    }

    func testDirectCatalogAndOwnedWritesEnforcePriceAuthorityAndSaveContinuation() async throws {
        let container = try makeContainer(withCard: true)
        let cardKey = "lifecycle-card#normal"
        let priceKey = PriceRecord.key(game: .pokemon, printingID: "lifecycle-card", variantID: "normal")
        let authority = GameCatalogPriceAuthority(
            game: .pokemon,
            managedSources: [.tcgCSV],
            identityByPriceKey: [priceKey: "expected-identity"]
        )
        CollectionStore.configureCatalogAdapters(
            try GameCatalogAdapterRegistry(adapters: []),
            legacyCorrectionGames: [],
            staticPriceAuthorities: [authority],
            for: container
        )

        let mismatchedLookup = PriceLookup.price(NormalizedPrice(
            unitMarketPriceUSD: 14.50,
            currencyCode: "USD",
            source: .tcgCSV,
            sourceVariantID: "tcgcsv-1",
            sourceUpdatedAt: .now,
            fetchedAt: .now,
            catalogIdentity: "stale-identity"
        ))
        let matchingLookup = PriceLookup.price(NormalizedPrice(
            unitMarketPriceUSD: 19.75,
            currencyCode: "USD",
            source: .tcgCSV,
            sourceVariantID: "tcgcsv-1",
            sourceUpdatedAt: .now,
            fetchedAt: .now,
            catalogIdentity: "expected-identity"
        ))

        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
        let rejectedCatalog = try await writer.storeCatalogPrice(
            mismatchedLookup,
            game: .pokemon,
            printingID: "lifecycle-card",
            variantID: "normal",
            shouldContinue: { true }
        )
        XCTAssertFalse(rejectedCatalog)
        let rejectedOwned = try await writer.storeCatalogPrice(
            mismatchedLookup,
            game: .pokemon,
            printingID: "lifecycle-card",
            variantID: "normal",
            collectionKey: cardKey,
            shouldContinue: { true }
        )
        XCTAssertFalse(rejectedOwned)

        let verifyAfterReject = ModelContext(container)
        XCTAssertNil(PriceStore(context: verifyAfterReject).record(forKey: priceKey))
        XCTAssertEqual(try verifyAfterReject.fetchCount(FetchDescriptor<PriceObservation>()), 0)

        // Checkpointed batch with one stale-authority card and one valid sibling card.
        let validSibling = CollectedCard(
            collectionKey: "lifecycle-sibling#normal",
            game: .pokemon,
            providerID: "lifecycle-sibling",
            name: "Sibling Card",
            setName: "Lifecycle Set",
            setCode: "LIF",
            cardNumber: "2",
            rarity: "Common",
            imageURL: nil,
            thumbnailURL: nil,
            variant: .normal,
            variantResolution: .uniqueInCatalog
        )
        verifyAfterReject.insert(validSibling)
        try verifyAfterReject.save()
        let siblingPriceKey = validSibling.priceKey
        let batchAuthority = GameCatalogPriceAuthority(
            game: .pokemon,
            managedSources: [.tcgCSV],
            identityByPriceKey: [
                priceKey: "expected-identity",
                siblingPriceKey: "expected-sibling-identity"
            ]
        )
        CollectionStore.configureCatalogAdapters(
            try GameCatalogAdapterRegistry(adapters: []),
            legacyCorrectionGames: [],
            staticPriceAuthorities: [batchAuthority],
            for: container
        )
        let siblingLookup = PriceLookup.price(NormalizedPrice(
            unitMarketPriceUSD: 8.25,
            currencyCode: "USD",
            source: .tcgCSV,
            sourceVariantID: "tcgcsv-2",
            sourceUpdatedAt: .now,
            fetchedAt: .now,
            catalogIdentity: "expected-sibling-identity"
        ))
        let checkpoint = PriceStore(context: ModelContext(container), checkpointsInFreshContext: true)
        XCTAssertTrue(checkpoint.storeOwnedPrice(mismatchedLookup, collectionKey: cardKey))
        XCTAssertTrue(checkpoint.storeOwnedPrice(siblingLookup, collectionKey: validSibling.collectionKey))
        XCTAssertTrue(checkpoint.save())

        let verifyAfterBatch = ModelContext(container)
        XCTAssertNil(PriceStore(context: verifyAfterBatch).record(forKey: priceKey))
        XCTAssertEqual(PriceStore(context: verifyAfterBatch).record(forKey: siblingPriceKey)?.effectiveUnitMarketPriceUSD, 8.25)

        // Final-save generation invalidation on storeCatalogPrice and reconcileOwnedPrice.
        var saveFenceChecks = 0
        let blockedSave = try await writer.storeCatalogPrice(
            matchingLookup,
            game: .pokemon,
            printingID: "lifecycle-card",
            variantID: "normal",
            collectionKey: cardKey,
            shouldContinue: {
                saveFenceChecks += 1
                return saveFenceChecks == 1
            }
        )
        XCTAssertFalse(blockedSave)
        XCTAssertGreaterThanOrEqual(saveFenceChecks, 2)
        XCTAssertNil(PriceStore(context: ModelContext(container)).record(forKey: priceKey))

        var reconcileChecks = 0
        do {
            _ = try await writer.reconcileOwnedPrice(
                matchingLookup,
                collectionKey: cardKey,
                shouldContinue: {
                    reconcileChecks += 1
                    return reconcileChecks == 1
                }
            )
            XCTFail("Expected CancellationError when invalidated before final save")
        } catch is CancellationError {
            XCTAssertGreaterThanOrEqual(reconcileChecks, 2)
        }
        XCTAssertNil(PriceStore(context: ModelContext(container)).record(forKey: priceKey))

        // Positive control commits cleanly.
        let accepted = try await writer.storeCatalogPrice(
            matchingLookup,
            game: .pokemon,
            printingID: "lifecycle-card",
            variantID: "normal",
            collectionKey: cardKey,
            shouldContinue: { true }
        )
        XCTAssertTrue(accepted)
        XCTAssertEqual(PriceStore(context: ModelContext(container)).record(forKey: priceKey)?.effectiveUnitMarketPriceUSD, 19.75)
    }

    func testRetiredSessionDoesNotPublishIntoReplacementSessionDuringFingerprintAwait() async throws {
        let containerA = try makeContainer(withCard: true)
        let containerB = try makeContainer(withCard: false)
        let controller = PriceRefreshController()

        let portfolioA = PortfolioEngine()
        let snapshotA = PriceSnapshotStore()
        let revisionA = StoreRevisionStore()
        let signalA = PriceRefreshCompletionSignal()
        controller.registerPortfolio(portfolioA)
        controller.registerPriceSnapshotStore(snapshotA)
        controller.registerRevisionStore(revisionA)
        controller.registerCompletionSignal(signalA)

        controller.setPokemonFetchOverrideForTesting { printing in
            let card = TCGdexCard(
                id: printing.printingID,
                localId: "1",
                name: "Lifecycle Card",
                image: nil,
                rarity: "Common",
                set: TCGdexSetBrief(
                    id: "LIF",
                    name: "Lifecycle Set",
                    cardCount: TCGdexCardCount(total: 1, official: 1)
                ),
                variants: TCGdexVariants(
                    firstEdition: false,
                    holo: false,
                    normal: true,
                    reverse: false,
                    wPromo: false
                ),
                pricing: TCGdexPricing(
                    tcgplayer: TCGPlayerPricing(
                        updated: "2026-12-15T12:00:00.000Z",
                        normal: TCGPlayerPricePoint(marketPrice: 25.00),
                        holo: nil,
                        holofoil: nil,
                        reverse: nil,
                        reverseHolofoil: nil
                    ),
                    cardmarket: nil
                ),
                variantsDetailed: nil
            )
            return .pokemon(card, setCode: "LIF")
        }

        let fingerprintGate = PriceRefreshTestGate()
        controller.setBeforePriceValuesFingerprintForTesting {
            await fingerprintGate.pauseUntilReleased()
        }

        var sessionACurrent = true
        let sessionATask = Task {
            await controller.refresh(
                Self.request,
                container: containerA,
                shouldContinue: { sessionACurrent },
                owner: .foreground
            )
        }

        await fingerprintGate.waitUntilStarted()
        sessionACurrent = false

        let portfolioB = PortfolioEngine()
        let snapshotB = PriceSnapshotStore()
        let revisionB = StoreRevisionStore()
        let signalB = PriceRefreshCompletionSignal()
        controller.registerPortfolio(portfolioB)
        controller.registerPriceSnapshotStore(snapshotB)
        controller.registerRevisionStore(revisionB)
        controller.registerCompletionSignal(signalB)
        portfolioB.beginPriceRefresh()
        _ = containerB

        await fingerprintGate.release()
        _ = await sessionATask.value

        let containerARecords = try ModelContext(containerA).fetch(FetchDescriptor<PriceRecord>())
        let containerAFingerprint = StoreRevisionFingerprinting.priceValues(containerARecords)

        XCTAssertTrue(snapshotB.prices.isEmpty)
        XCTAssertEqual(signalB.generation, 0)
        XCTAssertFalse(revisionB.consumeExpectedPriceValues(containerAFingerprint))
        XCTAssertFalse(portfolioA.isPriceRefreshInFlightForTesting)
        XCTAssertTrue(portfolioB.isPriceRefreshInFlightForTesting)
    }

    func testRefreshArrivingDuringSuspensionQueuesWithoutWaitingForResume() async throws {
        let container = try makeContainer(withCard: true)
        let controller = PriceRefreshController()
        controller.setPokemonFetchOverrideForTesting { printing in
            .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }
        let suspension = await controller.suspendPasses()

        let queued = await controller.refresh(Self.request, container: container)
        XCTAssertFalse(queued.didRun)
        XCTAssertTrue(controller.isPassInFlight == false)

        controller.resume(suspension)
        let completed = await controller.waitForQueuedRefreshesToFinish()
        XCTAssertEqual(completed?.didRun, true)
        XCTAssertFalse(controller.isPassInFlight)
    }

    func testQueuedRefreshReleasesMigrationGateForWaitingIdentityWriter() async throws {
        let container = try makeContainer(withCard: false)
        let controller = PriceRefreshController()
        let migration = MagicTreatmentMigrationCoordinator.shared
        let operationBarrier = PriceRefreshTestGate()

        let refreshInsideGate = Task {
            let token = await migration.acquireExclusive()
            await operationBarrier.pauseUntilReleased()
            let result = await controller.refresh(Self.request, container: container)
            migration.releaseExclusive(token)
            return result
        }
        await operationBarrier.waitUntilStarted()

        let suspension = await controller.suspendPasses()
        let identityWriter = Task { await migration.acquireExclusive() }
        // Give the writer task a turn to wait for the migration gate before
        // the gate-owning refresh reaches the paused controller.
        for _ in 0..<10 { await Task.yield() }
        await operationBarrier.release()

        let queuedResult = await refreshInsideGate.value
        let writerToken = await identityWriter.value
        migration.releaseExclusive(writerToken)
        controller.cancelRefresh()
        controller.resume(suspension)

        XCTAssertFalse(queuedResult.didRun)
        XCTAssertEqual(controller.status, .idle)
    }

    func testNewSuspensionKeepsResumedRequestWhenGateWaitIsCancelled() async throws {
        let container = try makeContainer(withCard: true)
        let controller = PriceRefreshController()
        let counter = PriceRefreshAttemptCounter()
        controller.setPokemonFetchOverrideForTesting { printing in
            _ = await counter.next()
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }

        // Hold the migration gate while a queued request is resumed. Its
        // withPriceRefresh call will wait on this gate before it can start.
        let migration = MagicTreatmentMigrationCoordinator.shared
        let migrationToken = await migration.acquireExclusive()
        let initialSuspension = await controller.suspendPasses()
        let queued = await controller.refresh(Self.request, container: container)
        XCTAssertFalse(queued.didRun)
        controller.resume(initialSuspension)
        for _ in 0..<100 where !controller.isPassInFlight {
            await Task.yield()
        }
        XCTAssertTrue(controller.isPassInFlight)

        // A second writer cancels the resumed task while it is waiting for the
        // gate. Releasing the first writer must not clear this newer request.
        let nextSuspension = Task { await controller.suspendPasses() }
        for _ in 0..<100 where !controller.isSuspendedForWrite {
            await Task.yield()
        }
        XCTAssertTrue(controller.isSuspendedForWrite)
        migration.releaseExclusive(migrationToken)
        let nextToken = await nextSuspension.value
        controller.resume(nextToken)

        for _ in 0..<300 where controller.isPassInFlight {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(controller.isPassInFlight)
        let attempts = await counter.value()
        XCTAssertEqual(attempts, 1, "The retained request must run after the later suspension resumes.")
    }

    @MainActor
    func testInteractiveGradedIdentityGatePreemptsAndReplaysSlowBackgroundRefresh() async throws {
        let container = try makeContainer(withCard: true)
        let controller = PriceRefreshController.shared
        controller.dismissSummary()
        let gate = PriceRefreshTestGate()
        let attempts = PriceRefreshAttemptCounter()
        controller.setPokemonFetchOverrideForTesting { printing in
            if await attempts.next() == 1 {
                // If an interactive binding waits for the whole pass, this
                // blocks it for ten seconds. Cancellation ends immediately.
                try await gate.pauseUntilCancelled(for: .seconds(10))
            }
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }
        defer {
            controller.setPokemonFetchOverrideForTesting(nil)
            controller.dismissSummary()
        }

        let active = Task {
            await controller.refresh(Self.request, container: container, owner: .background)
        }
        await gate.waitUntilStarted()

        let startedAt = Date.now
        var didCommit = false
        await CollectionExclusiveWrites.withPriceIdentityExclusivity {
            didCommit = true
        }
        XCTAssertTrue(didCommit, "The interactive binding acquires the same identity gate")
        XCTAssertLessThan(Date.now.timeIntervalSince(startedAt), 5,
            "The graded identity write must not wait for the full vendor pass")

        _ = await active.value
        for _ in 0..<300 {
            let count = await attempts.value()
            if count >= 2 && !controller.isPassInFlight { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(controller.isPassInFlight)
        let count = await attempts.value()
        XCTAssertEqual(count, 2, "Background work interrupted for the slab must replay exactly once")
    }

    func testCancellingSuspensionUpgradesAnExistingNonCancellingWait() async throws {
        let container = try makeContainer(withCard: true)
        let controller = PriceRefreshController()
        let gate = PriceRefreshTestGate()
        let counter = PriceRefreshAttemptCounter()
        controller.setPokemonFetchOverrideForTesting { printing in
            if await counter.next() == 1 {
                try await gate.pauseUntilCancelled(for: .seconds(2))
            }
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }

        let active = Task {
            await controller.refresh(Self.request, container: container)
        }
        await gate.waitUntilStarted()

        // A binding starts a non-cancelling suspension and waits for the
        // provider. A structural writer arriving afterward must be able to
        // upgrade that wait and cancel the request.
        let nonCancellingSuspension = Task {
            await controller.suspendPasses(cancelActivePass: false)
        }
        for _ in 0..<100 where !controller.isSuspendedForWrite {
            await Task.yield()
        }
        XCTAssertTrue(controller.isSuspendedForWrite)

        let cancellingToken = await controller.suspendPasses()
        controller.resume(cancellingToken)
        let nonCancellingToken = await nonCancellingSuspension.value
        controller.resume(nonCancellingToken)
        _ = await active.value

        for _ in 0..<300 where controller.isPassInFlight {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(controller.isPassInFlight)
        let attempts = await counter.value()
        XCTAssertEqual(attempts, 2, "The cancelled request should be retained and replayed once.")
    }

    func testQueuedRefreshCanBeAwaitedAfterTheWriterReleasesTheGate() async throws {
        let container = try makeContainer(withCard: true)
        let controller = PriceRefreshController()
        let counter = PriceRefreshAttemptCounter()
        controller.setPokemonFetchOverrideForTesting { printing in
            _ = await counter.next()
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }

        let suspension = await controller.suspendPasses(cancelActivePass: false)
        let queued = await controller.refresh(Self.request, container: container)
        XCTAssertFalse(queued.didRun)
        XCTAssertTrue(queued.wasQueuedDuringSuspension)

        let waiter = Task {
            await controller.waitForQueuedRefreshesToFinish()
        }
        await Task.yield()
        controller.resume(suspension)

        let completed = await waiter.value
        let attempts = await counter.value()
        XCTAssertEqual(completed?.didRun, true)
        XCTAssertEqual(attempts, 1)
    }

    func testStaleIdentityPreflightRetriesOnceInsideAuthorizedGate() async throws {
        let wasEnforced = CollectionWriteSerializer.enforcesOwnershipRule
        CollectionWriteSerializer.enforcesOwnershipRule = true
        defer { CollectionWriteSerializer.enforcesOwnershipRule = wasEnforced }

        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let seedContext = ModelContext(container)
        let row = CollectedCard(
            collectionKey: "graded:permit-card#psa-10",
            game: .pokemon,
            providerID: "permit-card",
            name: "Permit Card",
            setName: "Permit Set",
            setCode: "PRM",
            cardNumber: "1",
            rarity: "Rare",
            imageURL: nil,
            thumbnailURL: nil,
            variant: nil,
            variantResolution: .userConfirmed
        )
        row.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        row.gradingCompanyRaw = GradingCompany.psa.rawValue
        row.gradeRaw = "10"
        seedContext.insert(row)
        try seedContext.save()

        var attempts = 0
        var successfulSaves = 0
        try await CollectionExclusiveWrites.retryingIfRequired {
            attempts += 1
            if attempts == 2 {
                let childWasRejected = await Task { @MainActor in
                    do {
                        try CollectionWriteSerializer.perform(
                            container: container,
                            timeout: .mainThread
                        ) { context in
                            let key = "graded:permit-card#psa-10"
                            var descriptor = FetchDescriptor<CollectedCard>(
                                predicate: #Predicate { $0.collectionKey == key }
                            )
                            descriptor.fetchLimit = 1
                            let current = try XCTUnwrap(context.fetch(descriptor).first)
                            try PriceIdentityLineageMigration.promoteUnboundPriceIdentity(
                                for: current,
                                toMarketVariantID: "child-task-variant",
                                apiVersion: "v2",
                                in: context
                            )
                            throw CancellationError()
                        }
                        return false
                    } catch CollectionStoreError.priceIdentityExclusivityRequired {
                        return true
                    } catch {
                        return false
                    }
                }.value
                XCTAssertTrue(
                    childWasRejected,
                    "An unstructured child task must not inherit the parent's rewrite permit."
                )
            }
            try CollectionWriteSerializer.perform(
                container: container,
                timeout: .mainThread
            ) { context in
                let key = "graded:permit-card#psa-10"
                var descriptor = FetchDescriptor<CollectedCard>(
                    predicate: #Predicate { $0.collectionKey == key }
                )
                descriptor.fetchLimit = 1
                let current = try XCTUnwrap(context.fetch(descriptor).first)
                try PriceIdentityLineageMigration.promoteUnboundPriceIdentity(
                    for: current,
                    toMarketVariantID: "permit-market-variant",
                    apiVersion: "v2",
                    in: context
                )
                current.justTCGCardID = "permit-market-card"
                current.justTCGVariantID = "permit-market-variant"
                current.justTCGAPIVersion = "v2"
                try context.save()
                successfulSaves += 1
            }
        }

        XCTAssertEqual(attempts, 2, "The first unguarded attempt must be retried once under the gate.")
        XCTAssertEqual(successfulSaves, 1, "The ownership write must commit exactly once.")
        let verify = ModelContext(container)
        let saved = try XCTUnwrap(verify.fetch(FetchDescriptor<CollectedCard>()).first)
        XCTAssertEqual(saved.justTCGVariantID, "permit-market-variant")
    }

    func testRewritePermitCanBeBoundExplicitlyAndExpiresWithItsGate() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let enforced = CollectionWriteSerializer.enforcesOwnershipRule
        CollectionWriteSerializer.enforcesOwnershipRule = true
        defer { CollectionWriteSerializer.enforcesOwnershipRule = enforced }

        func requirePermit() throws {
            try CollectionWriteSerializer.perform(container: container, timeout: .mainThread) { _ in
                try PriceIdentityRewritePermit.requireForSerializedOwnershipWrite()
            }
        }

        let expiredPermit = try await PriceIdentityRewriteAuthorization.withAuthorization { permit in
            try await Task { @MainActor in
                try await PriceIdentityRewriteAuthorization.withAuthorizedTask(permit) {
                    try requirePermit()
                }
            }.value
            try await PriceIdentityRewriteAuthorization.withAuthorizedTask(permit) {
                try requirePermit()
            }
            try requirePermit()
            return permit
        }
        try await PriceIdentityRewriteAuthorization.withAuthorizedTask(expiredPermit) {
            XCTAssertThrowsError(try requirePermit()) { error in
                guard case CollectionStoreError.priceIdentityExclusivityRequired = error else {
                    return XCTFail("Unexpected error \(error)")
                }
            }
        }
    }

    func testAddGradedUsesPermitForUnboundSlabIdentityRewrite() async throws {
        let container = try makeContainer(withCard: false)
        let card = try ProductionRowFixtures.pokemonCard()
        let grade = CardGrade(value: "10", label: "Gem Mint")
        let certificationNumber = "permit-add-graded"
        _ = try CollectionWriteSerializer.perform(
            container: container,
            timeout: .wait
        ) { context in
            try CollectionStore(context: context).addScannedGraded(
                underlying: card,
                company: .psa,
                grade: grade,
                certificationNumber: certificationNumber
            )
        }
        let variant = GradedVariant(
            id: "permit-add-graded-variant",
            cardID: "permit-add-graded-card",
            company: .psa,
            grade: grade,
            marketPriceUSD: nil,
            updatedAt: nil
        )

        try await assertIdentityRewriteRequiresPermit(container: container) { context in
            _ = try CollectionStore(context: context).addGraded(
                underlying: card,
                variant: variant,
                certificationNumber: certificationNumber,
                resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed)
            )
        }
    }

    func testAddScannedGradedUsesPermitForVariantIdentityRewrite() async throws {
        let container = try makeContainer(withCard: false)
        let card = try ProductionRowFixtures.pokemonCard()
        let grade = CardGrade(value: "9", label: "Mint")
        let certificationNumber = "permit-add-scanned-graded"
        _ = try CollectionWriteSerializer.perform(
            container: container,
            timeout: .wait
        ) { context in
            try CollectionStore(context: context).addScannedGraded(
                underlying: card,
                company: .psa,
                grade: grade,
                certificationNumber: certificationNumber
            )
        }

        try await assertIdentityRewriteRequiresPermit(container: container) { context in
            _ = try CollectionStore(context: context).addScannedGraded(
                underlying: card,
                company: .psa,
                grade: grade,
                certificationNumber: certificationNumber,
                resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed)
            )
        }
    }

    func testAddSealedUsesPermitForUnboundIdentityPromotion() async throws {
        let container = try makeContainer(withCard: false)
        let product = SealedProductSummary(
            id: "permit-sealed-product",
            name: "Permit Test Box",
            setName: "Permit Set",
            variantID: "permit-sealed-variant",
            marketPriceUSD: nil,
            updatedAt: nil,
            imageURL: nil
        )
        let seed = try CollectionWriteSerializer.perform(
            container: container,
            timeout: .wait
        ) { context in
            try CollectionStore(context: context).addSealed(product, game: .pokemon)
        }
        try CollectionWriteSerializer.perform(
            container: container,
            timeout: .wait
        ) { context in
            let key = seed.collectionKey
            let row = try XCTUnwrap(
                context.fetch(
                    FetchDescriptor<CollectedCard>(
                        predicate: #Predicate { $0.collectionKey == key }
                    )
                ).first
            )
            row.justTCGVariantID = nil
            try context.save()
        }

        try await assertIdentityRewriteRequiresPermit(container: container) { context in
            _ = try CollectionStore(context: context).addSealed(product, game: .pokemon)
        }
    }

    func testRecordVariantCorrectionUsesPermitForGradedIdentityRewrite() async throws {
        let container = try makeContainer(withCard: false)
        let card = try ProductionRowFixtures.pokemonCard()
        let grade = CardGrade(value: "10", label: "Gem Mint")
        let seed = try CollectionWriteSerializer.perform(
            container: container,
            timeout: .wait
        ) { context in
            try CollectionStore(context: context).addScannedGraded(
                underlying: card,
                company: .psa,
                grade: grade,
                certificationNumber: "permit-record-correction"
            )
        }
        let activityID = try XCTUnwrap(seed.activityID)

        try await assertIdentityRewriteRequiresPermit(container: container) { context in
            _ = try CollectionStore(context: context).recordVariantCorrection(
                forCollectionKey: seed.collectionKey,
                to: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
                activityID: activityID,
                quantity: 1
            )
        }
    }

    func testResumeAfterQueueIsCancelledDuringSuspensionReturnsToIdle() async throws {
        let container = try makeContainer(withCard: true)
        let controller = PriceRefreshController()
        let gate = PriceRefreshTestGate()
        controller.setPokemonFetchOverrideForTesting { printing in
            try await gate.pauseUntilCancelled()
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }

        let active = Task {
            await controller.refresh(Self.request, container: container)
        }
        await gate.waitUntilStarted()
        let suspension = await controller.suspendPasses()
        _ = await active.value
        controller.cancelRefresh()
        controller.resume(suspension)

        XCTAssertEqual(controller.status, .idle)
        XCTAssertFalse(controller.isPassInFlight)
    }

    func testForegroundCancellationOnBackgroundingClearsToIdleWithoutUnreachableError() async throws {
        let container = try makeContainer(withCard: true)
        let controller = PriceRefreshController()
        let gate = PriceRefreshTestGate()
        controller.setPokemonFetchOverrideForTesting { printing in
            try await gate.pauseUntilCancelled()
            return .pokemon(Self.card(id: printing.printingID), setCode: "LIF")
        }

        let active = Task {
            await controller.refresh(Self.request, container: container, owner: .foreground)
        }
        await gate.waitUntilStarted()
        XCTAssertTrue(controller.cancelRefresh(onlyIfOwnedBy: .foreground))
        let result = await active.value

        XCTAssertFalse(result.didRun)
        XCTAssertEqual(controller.status, .idle)
        XCTAssertFalse(controller.isPassInFlight)
    }

    func testTCGdexFetchRetriesTransientServerErrorsAndDoesNotRetryNotFound() async throws {
        final class RetryStubURLProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                Self.lock.lock()
                let handler = Self.handler
                Self.lock.unlock()
                do {
                    guard let handler else { throw URLError(.badServerResponse) }
                    let (response, data) = try handler(request)
                    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: data)
                    client?.urlProtocolDidFinishLoading(self)
                } catch {
                    client?.urlProtocol(self, didFailWithError: error)
                }
            }

            override func stopLoading() {}
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RetryStubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            RetryStubURLProtocol.handler = nil
        }

        var transientAttempts = 0
        let cardJSON = Data(
            #"{"id":"sv01-001","localId":"001","name":"Sprigatito","set":{"id":"sv01","name":"Scarlet & Violet","cardCount":{"total":198,"official":198}}}"#.utf8
        )
        RetryStubURLProtocol.handler = { request in
            transientAttempts += 1
            let status = transientAttempts <= 2 ? 503 : 200
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, status == 200 ? cardJSON : Data())
        }

        let service = TCGdexService(session: session)
        let fetched = try await service.fetchCard(id: "sv01-001", ignoringCache: true, recoversArtwork: false)
        XCTAssertEqual(fetched.id, "sv01-001")
        XCTAssertEqual(transientAttempts, 3, "Transient 503 responses should retry before failing")

        var notFoundAttempts = 0
        RetryStubURLProtocol.handler = { request in
            notFoundAttempts += 1
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 404,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data())
        }

        do {
            _ = try await service.fetchCard(id: "sv01-missing", ignoringCache: true, recoversArtwork: false)
            XCTFail("Expected cardNotFound")
        } catch TCGdexError.cardNotFound {
            XCTAssertEqual(notFoundAttempts, 1, "404 must not be retried")
        }
    }

    private static let request = PriceRefreshRequest(
        usesPriceFallback: false,
        includeImported: true,
        forceUnsupportedRetry: false,
        sortOldestFirst: true,
        maximumTargetCount: nil,
        markRecentlyCheckedIfEmpty: false
    )

    private func makeContainer(withCard: Bool) throws -> ModelContainer {
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        if withCard {
            let context = container.mainContext
            context.insert(
                CollectedCard(
                    collectionKey: "lifecycle-card#normal",
                    game: .pokemon,
                    providerID: "lifecycle-card",
                    name: "Lifecycle Card",
                    setName: "Lifecycle Set",
                    setCode: "LIF",
                    cardNumber: "1",
                    rarity: "Common",
                    imageURL: nil,
                    thumbnailURL: nil,
                    variant: .normal,
                    variantResolution: .uniqueInCatalog
                )
            )
            try context.save()
        }
        return container
    }

    private func assertIdentityRewriteRequiresPermit(
        container: ModelContainer,
        operation: (ModelContext) throws -> Void
    ) async throws {
        let wasEnforced = CollectionWriteSerializer.enforcesOwnershipRule
        CollectionWriteSerializer.enforcesOwnershipRule = true
        defer { CollectionWriteSerializer.enforcesOwnershipRule = wasEnforced }

        do {
            try CollectionWriteSerializer.perform(
                container: container,
                timeout: .wait,
                operation
            )
            XCTFail("The ownership write should require the identity gate.")
        } catch CollectionStoreError.priceIdentityExclusivityRequired {
            // Expected: the first transaction has no gate permit.
        }

        try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
            try CollectionWriteSerializer.perform(
                container: container,
                timeout: .wait,
                operation
            )
        }
    }

    nonisolated private static func card(id: String) -> TCGdexCard {
        TCGdexCard(
            id: id,
            localId: "1",
            name: "Lifecycle Card",
            image: nil,
            rarity: "Common",
            set: TCGdexSetBrief(
                id: "LIF",
                name: "Lifecycle Set",
                cardCount: TCGdexCardCount(total: 1, official: 1)
            ),
            variants: TCGdexVariants(
                firstEdition: false,
                holo: false,
                normal: true,
                reverse: false,
                wPromo: false
            ),
            pricing: nil,
            variantsDetailed: nil
        )
    }
}


/// A Scryfall stub that hands each handler the `/cards/collection` IDs.
private final class MergeStubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: ((URLRequest, [String]) -> (Int, Data))?
    /// Extra response headers, such as Retry-After, for every response.
    nonisolated(unsafe) private static var headers: [String: String] = [:]
    /// When set, every request fails in transport with this error instead.
    nonisolated(unsafe) private static var transportError: URLError?

    static func setResponseHeaders(_ value: [String: String]) { lock.withLock { headers = value } }
    static func setTransportError(_ value: URLError?) { lock.withLock { transportError = value } }

    final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [[String]] = []
        func append(_ ids: [String]) { lock.withLock { items.append(ids) } }
        var values: [[String]] { lock.withLock { items } }
    }

    static func setHandler(_ value: ((URLRequest, [String]) -> (Int, Data))?) {
        lock.withLock { handler = value }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MergeStubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let handler = Self.lock.withLock({ Self.handler }), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let identifiers = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["identifiers"]
        let ids = (identifiers as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        let (status, data) = handler(request, ids)
        if let error = Self.lock.withLock({ Self.transportError }) {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let extra = Self.lock.withLock { Self.headers }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: extra.merging(["Content-Type": "application/json"]) { $1 })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
