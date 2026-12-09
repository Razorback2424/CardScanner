import SwiftData
import XCTest
@testable import TradingCardScanner

@MainActor
final class QuoteCacheTests: XCTestCase {
    func testPriceCheckPersistsQuoteAndFailureAfterSerializerContention() async throws {
        let context = try makeContext()
        let container = context.container
        let date = Date.now
        let price = quote(42, at: date)
        let coordinator = PriceCheckCoordinator(context: context,
            refreshProvider: StubPriceCheckProvider(outcome: .quote(price)), now: { date })
        let scan = priceCheckScan()
        let visible = coordinator.present(scan)
        let locked = expectation(description: "The background writer holds the serializer")
        let release = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            try? CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                locked.fulfill()
                _ = release.wait(timeout: .now() + 5)
            }
        }
        defer { release.signal() }
        await fulfillment(of: [locked], timeout: 2)
        let outcome = await coordinator.refresh(visible)
        XCTAssertEqual(outcome, .quote(price))
        XCTAssertEqual(coordinator.recordRefreshFailure(for: visible), date)
        let key = coordinator.quoteKey(for: scan)
        XCTAssertNil(QuoteCache(context: context).quote(game: key.game, printingID: key.printingID, variantID: key.variantID))
        release.signal()
        await coordinator.flushReferenceWrites()

        let row = QuoteCache(context: ModelContext(container))
            .quote(game: key.game, printingID: key.printingID, variantID: key.variantID)
        XCTAssertEqual(row?.normalizedPrice, price.usablePrice)
        XCTAssertEqual(row?.lastSuccessfulCheckAt, date)
        XCTAssertEqual(row?.lastFailureAt, date)
    }

    func testConfirmedMissSurvivesTransientSerializerContention() async throws {
        let context = try makeContext()
        let container = context.container
        let store = await ReferenceQuoteStore.makeBackground(modelContainer: container)
        let key = CatalogQuoteKey.make(game: .pokemon, providerID: "fixture",
            printRun: nil, variantID: "holo", treatmentIDs: [])
        let now = Date.now
        let original = NormalizedPrice(unitMarketPriceUSD: 42, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: now.addingTimeInterval(-60))
        await store.store([key: original], successfulCheckAt: original.fetchedAt)
        let seeded = await store.quotes(forKeys: [key.rawValue], now: now)
        XCTAssertEqual(seeded[key.rawValue]?.unitMarketPriceUSD, 42)

        let token = try CollectionWriteSerializer.beginExclusive(timeout: .mainThread)
        var completed = false
        let pending = Task {
            await store.recordConfirmedMisses([key: .init(source: .tcgCSV, checkedAt: now)])
            completed = true
        }
        // Allow the initial immediate write to encounter the deliberately
        // held serializer, then release it within the bounded retry budget.
        try? await Task.sleep(for: .milliseconds(160))
        XCTAssertFalse(completed, "A transient busy result must not drop confirmed absence")
        CollectionWriteSerializer.endExclusive(token)
        await pending.value

        let current = await store.quotes(forKeys: [key.rawValue], now: now, excludingConfirmedMisses: true)
        let lastKnown = await store.quotes(forKeys: [key.rawValue], now: now)
        XCTAssertNil(current[key.rawValue])
        XCTAssertEqual(lastKnown[key.rawValue]?.unitMarketPriceUSD, 42)
    }

    func testConfirmedMissRetriesARolledBackSave() async throws {
        let context = try makeContext()
        let store = await ReferenceQuoteStore.makeBackground(modelContainer: context.container)
        let key = CatalogQuoteKey.make(game: .pokemon, providerID: "fixture-save-retry",
            printRun: nil, variantID: "holo", treatmentIDs: [])
        let now = Date.now
        let original = NormalizedPrice(unitMarketPriceUSD: 42, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: now.addingTimeInterval(-60))
        await store.store([key: original], successfulCheckAt: original.fetchedAt)

        await store.failNextSaveForTesting()
        await store.recordPriceCheck(.unavailable(.tcgCSV), key: key, at: now, isReplay: false, successfulCheckAt: nil)

        let reopened = QuoteCache(context: ModelContext(context.container))
        let persisted = try XCTUnwrap(reopened.quote(game: key.game, printingID: key.printingID, variantID: key.variantID))
        XCTAssertEqual(persisted.lastConfirmedMissAt, now)
        XCTAssertEqual(persisted.normalizedPrice?.unitMarketPriceUSD, 42)
    }

    func testPriceCheckMissFromTheQuotesSourceRetiresItForBrowse() async throws {
        let context = try makeContext()
        let store = await ReferenceQuoteStore.makeBackground(modelContainer: context.container)
        let now = Date.now
        func seeded(_ id: String) async -> CatalogQuoteKey {
            let key = CatalogQuoteKey.make(game: .pokemon, providerID: id, printRun: nil, variantID: "holo", treatmentIDs: [])
            let price = NormalizedPrice(unitMarketPriceUSD: 42, currencyCode: "USD", source: .tcgCSV,
                sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: now.addingTimeInterval(-3600))
            await store.store([key: price], successfulCheckAt: price.fetchedAt)
            return key
        }
        let confirmed = await seeded("d6-confirmed")
        let unattributed = await seeded("d6-unattributed")
        let otherSource = await seeded("d6-other-source")
        let replayed = await seeded("d6-replay")

        await store.recordPriceCheck(.unavailable(.tcgCSV), key: confirmed, at: now, isReplay: false, successfulCheckAt: nil)
        await store.recordPriceCheck(.unavailable(nil), key: unattributed, at: now, isReplay: false, successfulCheckAt: nil)
        await store.recordPriceCheck(.unavailable(.tcgplayer), key: otherSource, at: now, isReplay: false, successfulCheckAt: nil)
        await store.recordPriceCheck(.unavailable(.tcgCSV), key: replayed, at: now, isReplay: true, successfulCheckAt: nil)

        let keys = [confirmed, unattributed, otherSource, replayed].map(\.rawValue)
        let current = await store.quotes(forKeys: keys, now: now, excludingConfirmedMisses: true)
        let lastKnown = await store.quotes(forKeys: keys, now: now)
        XCTAssertNil(current[confirmed.rawValue], "The quote's own source disproved it")
        XCTAssertEqual(lastKnown[confirmed.rawValue]?.unitMarketPriceUSD, 42, "The dated amount stays as last-known evidence")
        for key in [unattributed, otherSource, replayed] {
            XCTAssertEqual(current[key.rawValue]?.unitMarketPriceUSD, 42, "\(key.rawValue) was not a confirmed miss")
        }

        // A later price from the same source supersedes the miss.
        let newer = NormalizedPrice(unitMarketPriceUSD: 40, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: now.addingTimeInterval(60))
        await store.recordPriceCheck(.price(newer), key: confirmed, at: newer.fetchedAt, isReplay: false,
            successfulCheckAt: newer.fetchedAt)
        let restored = await store.quotes(forKeys: [confirmed.rawValue], now: newer.fetchedAt, excludingConfirmedMisses: true)
        XCTAssertEqual(restored[confirmed.rawValue]?.unitMarketPriceUSD, 40)
    }

    func testConfirmedMissSurvivesLongerSerializerContention() async throws {
        let context = try makeContext()
        let container = context.container
        let store = await ReferenceQuoteStore.makeBackground(modelContainer: container)
        let key = CatalogQuoteKey.make(game: .pokemon, providerID: "fixture-long",
            printRun: nil, variantID: "holo", treatmentIDs: [])
        let now = Date.now
        let original = NormalizedPrice(unitMarketPriceUSD: 42, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: now.addingTimeInterval(-3600))
        QuoteCache(context: context).store(.price(original), game: key.game, printingID: key.printingID,
            variantID: key.variantID, at: original.fetchedAt, successfulCheckAt: original.fetchedAt)

        // Hold the serializer past the old 800ms retry cap (~1.0s) to confirm
        // that confirmed withdrawals are not silently dropped under load.
        let token = try CollectionWriteSerializer.beginExclusive(timeout: .mainThread)
        let pending = Task {
            await store.recordConfirmedMisses([key: .init(source: .tcgCSV, checkedAt: now)])
        }
        try? await Task.sleep(for: .milliseconds(1_000))
        CollectionWriteSerializer.endExclusive(token)
        await pending.value

        let current = await store.quotes(forKeys: [key.rawValue], now: now, excludingConfirmedMisses: true)
        let lastKnown = await store.quotes(forKeys: [key.rawValue], now: now)
        XCTAssertNil(current[key.rawValue], "Confirmed miss must survive >800ms serializer contention")
        XCTAssertEqual(lastKnown[key.rawValue]?.unitMarketPriceUSD, 42)
    }

    func testPriceCheckDropsBusyWriteAndNextQuoteCanPersist() async throws {
        let context = try makeContext()
        let container = context.container
        let store = await ReferenceQuoteStore.makeBackground(modelContainer: container)
        let key = CatalogQuoteKey.make(game: .pokemon, providerID: "fixture",
            printRun: nil, variantID: "holo", treatmentIDs: [])
        let now = Date.now
        let completedWhileBusy = expectation(description: "Best-effort write stops retrying")
        let token = try CollectionWriteSerializer.beginExclusive(timeout: .mainThread)
        let pending = Task {
            await store.recordPriceCheckFailure(key: key, at: now)
            completedWhileBusy.fulfill()
        }
        await fulfillment(of: [completedWhileBusy], timeout: 3)
        CollectionWriteSerializer.endExclusive(token)
        await pending.value

        let cache = QuoteCache(context: context)
        XCTAssertNil(cache.quote(game: key.game, printingID: key.printingID, variantID: key.variantID))
        let lookup = quote(42, at: now)
        await store.recordPriceCheck(lookup, key: key, at: now, isReplay: false, successfulCheckAt: now)
        XCTAssertEqual(cache.quote(game: key.game, printingID: key.printingID, variantID: key.variantID)?.normalizedPrice,
                       lookup.usablePrice)
    }

    func testStoreIfNewerKeepsProviderDateReceiptAndWithdrawalGuards() throws {
        let context = try makeContext()
        let cache = QuoteCache(context: context)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func price(_ amount: Double, data: Double, receipt: Double) -> NormalizedPrice {
            .init(unitMarketPriceUSD: amount, currencyCode: "USD", source: .tcgplayer,
                sourceVariantID: "holo", sourceUpdatedAt: t0.addingTimeInterval(data),
                fetchedAt: t0.addingTimeInterval(receipt), catalogIdentity: "tested-mapping")
        }
        let key = CatalogQuoteKey.make(game: .pokemon, providerID: "fixture-card", printRun: nil,
            variantID: "holo", treatmentIDs: [])
        let saved = price(12, data: 10, receipt: 20)
        XCTAssertEqual(cache.storeIfNewer(saved, key: key, successfulCheckAt: t0.addingTimeInterval(20)), saved)
        let later = t0.addingTimeInterval(40)
        XCTAssertEqual(cache.storeIfNewer(price(99, data: 5, receipt: 30), key: key, successfulCheckAt: later), saved)
        XCTAssertEqual(cache.storeIfNewer(price(99, data: 11, receipt: 19), key: key, successfulCheckAt: later), saved)
        let record = try XCTUnwrap(cache.quote(game: .pokemon, printingID: key.printingID, variantID: "holo"))
        record.invalidatedAt = later
        try context.save()
        XCTAssertNil(cache.storeIfNewer(price(99, data: 29, receipt: 40), key: key, successfulCheckAt: later))
        let recovered = price(18, data: 41, receipt: 41)
        XCTAssertEqual(cache.storeIfNewer(recovered, key: key, successfulCheckAt: recovered.fetchedAt), recovered)
        XCTAssertEqual(record.catalogPriceIdentity, "tested-mapping")
    }

    func testCatalogQuoteKeysMatchScannerWithPrintRunsAndTreatments() throws {
        let coordinator = PriceCheckCoordinator(context: try makeContext())
        let pokemon = priceCheckScan(variant: .holo)
        let magicCard = try JSONDecoder().decode(ScryfallCard.self, from: Data(#"""
            {"id":"cb82d614-13d8-40ec-9213-8e6852d37c9c","name":"Fixture","set":"fic",
             "set_name":"Fixture Set","collector_number":"10","lang":"en","digital":false,
             "layout":"normal","finishes":["foil"],"promo_types":["surgefoil"]}
            """#.utf8))
        let magic = ResolvedScan(request: try rawScan(game: .magic).request, card: .magic(magicCard),
            resolved: .init(variant: .foil, resolution: .userConfirmed), pokemonPrintRun: nil, options: [.foil])
        XCTAssertEqual(magic.card.magicTreatments(for: .foil), [.surgeFoil])
        for (scan, run) in [(pokemon, nil), (pokemon, PokemonPrintRun.firstEdition), (magic, nil),
                            (try rawScan(game: .onePiece), nil)] {
            let resolved = ResolvedScan(request: scan.request, card: scan.card, resolved: scan.resolved,
                pokemonPrintRun: run, options: scan.options)
            let variant = resolved.resolved.variant
            let summary = CatalogCardSummary(game: scan.card.game, providerID: scan.card.providerID,
                setID: CatalogSetID(game: scan.card.game, providerID: "fixture", pokemonPrintRun: run),
                setName: "Fixture", setCode: "FIX", name: scan.card.name, collectorNumber: "1",
                thumbnailURL: nil, imageURL: nil,
                magicTreatmentIDsRaw: scan.card.magicTreatments(for: variant).map(\.id))
            let key = CatalogQuoteKey.make(for: summary, variant: variant)
            XCTAssertEqual(coordinator.quoteKey(for: resolved), key)
            XCTAssertEqual(key.rawValue, PriceRecord.key(game: scan.card.game,
                printingID: PriceFallbackQuoteResolver.printingID(for: scan.card, pokemonPrintRun: run),
                variantID: variant?.id, treatmentIDs: summary.magicTreatmentIDsRaw))
        }
    }

    func testSharedMirrorQuoteRetainsOriginalCaptureThroughFailedRefresh() async throws {
        let context = try makeContext()
        let capture = Date.now.addingTimeInterval(-2 * 86_400)
        let key = CatalogQuoteKey.make(game: .pokemon, providerID: "fixture", printRun: nil,
            variantID: "holo", treatmentIDs: [])
        let price = NormalizedPrice(unitMarketPriceUSD: 12, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "holo", sourceUpdatedAt: nil, fetchedAt: capture)
        let prices = PriceStore(context: context)
        XCTAssertTrue(prices.store(.price(price), game: key.game, printingID: key.printingID, variantID: key.variantID))
        XCTAssertTrue(prices.save())
        let store = await ReferenceQuoteStore.makeBackground(modelContainer: context.container)
        await store.store([key: price], successfulCheckAt: .now)
        let recent = await store.quotes(forKeys: [key.rawValue], now: capture.addingTimeInterval(2 * 86_400))
        let outage = capture.addingTimeInterval(31 * 86_400)
        await store.recordPriceCheckFailure(key: key, at: outage)
        let historical = await store.quotes(forKeys: [key.rawValue], now: outage)
        XCTAssertEqual(recent[key.rawValue], price)
        XCTAssertEqual(historical[key.rawValue], price)
        let reopened = QuoteCache(context: ModelContext(context.container))
            .quote(game: key.game, printingID: key.printingID, variantID: key.variantID)
        XCTAssertEqual(reopened?.lastFailureAt, outage)
        XCTAssertEqual(reopened?.retrievedAt, capture)
        XCTAssertEqual(prices.record(forKey: key.rawValue)?.display.amount, 12)
    }

    func testNonPokemonPriceChecksShowStaleEvidenceAndRetainNewerQuotes() async throws {
        for game in [CardGame.magic, .lorcana, .yuGiOh] {
            let context = try makeContext()
            let scan = try rawScan(game: game)
            let retained = quote(12, at: .now.addingTimeInterval(-2 * 86_400))
            let older = quote(7, at: .now.addingTimeInterval(-3 * 86_400))
            let cache = QuoteCache(context: context)
            cache.store(retained, game: game, printingID: scan.card.providerID, variantID: "normal")
            let coordinator = PriceCheckCoordinator(context: context,
                refreshProvider: StubPriceCheckProvider(outcome: .quote(older)))

            var result = coordinator.present(scan)
            XCTAssertEqual(result.quoteState, .stale, game.rawValue)
            XCTAssertEqual(result.successfulQuoteState, .stale, game.rawValue)
            let outcome = await coordinator.refresh(result)
            XCTAssertEqual(outcome, .quote(retained), game.rawValue)
            result.completeRefresh(retained)
            XCTAssertEqual(result.quoteState, .stale, game.rawValue)
            XCTAssertEqual(cache.quote(game: game, printingID: scan.card.providerID,
                variantID: "normal")?.effectiveAmount, 12)

            result.completeRefresh(quote(15, at: .now))
            XCTAssertEqual(result.quoteState, .current, game.rawValue)
        }
    }

    /// Initial refresh eligibility uses the same quote age the result shows.
    /// A recent receipt of an old provider snapshot is stale and refreshes.
    func testNonPokemonInitialRefreshUsesProviderDateNotReceipt() throws {
        let day: TimeInterval = 86_400
        for game in [CardGame.magic, .lorcana, .yuGiOh, .onePiece] {
            for (sourceAge, expectsRefresh) in [(7 * day, true), (0.5 * day, false), (nil, false)] as [(TimeInterval?, Bool)] {
                let context = try makeContext()
                let scan = try rawScan(game: game)
                let now = Date.now
                let price = PriceLookup.price(NormalizedPrice(unitMarketPriceUSD: 20, currencyCode: "USD",
                    source: .tcgplayer, sourceVariantID: "normal",
                    sourceUpdatedAt: sourceAge.map { now.addingTimeInterval(-$0) }, fetchedAt: now.addingTimeInterval(-60)))
                QuoteCache(context: context).store(price, game: game, printingID: scan.card.providerID, variantID: "normal")
                let coordinator = PriceCheckCoordinator(context: context,
                    refreshProvider: StubPriceCheckProvider(outcome: .quote(price)), now: { now })
                let result = coordinator.present(scan)
                let label = "\(game.rawValue) \(String(describing: sourceAge))"
                XCTAssertEqual(result.display.amount, 20, label)
                XCTAssertEqual(result.shouldAutoRefresh, expectsRefresh, label)
                XCTAssertEqual(result.quoteState, expectsRefresh ? .stale : .current, label)
                XCTAssertEqual(result.successfulQuoteState, result.quoteState, label)
            }
        }
    }

    func testPriceCheckCannotReportAnOfflineYuGiOhBundleAsASuccessfulCheck() async throws {
        let context = try makeContext()
        let date = Date.now.addingTimeInterval(-2 * 86_400)
        let timestamp = ISO8601DateFormatter().string(from: date)
        var object = YuGiOhFixture.object()
        object["capturedAt"] = timestamp
        var rows = try XCTUnwrap(object["printings"] as? [[String: Any]])
        rows[0]["m"] = [["e": "yugioh1stEdition", "t": "providerMarket", "q": 7,
                         "h": String(repeating: "a", count: 64), "s": timestamp, "st": "providerSnapshot"]]
        object["printings"] = rows
        let catalog = try YuGiOhCatalog(data: JSONSerialization.data(withJSONObject: object))
        let printing = try XCTUnwrap(catalog.printingByID.values.first)
        let card = try YuGiOhCatalogAdapter(catalog: catalog).resolution(forPrintingID: printing.id).card
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let adapter = YuGiOhPriceAdapter(catalog: catalog, source: YuGiOhDailyPriceSource(transport:
            .init(baseURL: nil, cacheDirectory: root)))
        let service = PriceQuoteService(registry: CardGameRegistry(descriptors: [
            .init(game: .yuGiOh, displayName: "Yu-Gi-Oh!", sortOrder: 0, capabilities: [.pricing])
        ]), adapters: try .init(adapters: [adapter]))
        let scan = ResolvedScan(request: .init(subject: try YuGiOhFixture.subject(catalog),
            purpose: .priceCheck, generation: 0), card: card,
            resolved: .init(variant: .yugiohFirstEdition, resolution: .userConfirmed),
            pokemonPrintRun: nil, options: [.yugiohFirstEdition])

        // Initial offline valuation still works, with its original evidence date.
        let historical = try await service.refresh(card: card, variant: .yugiohFirstEdition, pokemonPrintRun: nil)
        let cache = QuoteCache(context: context)
        cache.store(historical, game: .yuGiOh, printingID: card.providerID,
            variantID: PhysicalVariant.yugiohFirstEdition.id, at: date)
        let coordinator = PriceCheckCoordinator(context: context, quoteService: service)
        var result = coordinator.present(scan)
        XCTAssertEqual(result.quoteState, .stale)
        XCTAssertNil(result.lastSuccessfulCheckAt)

        let outcome = await coordinator.refresh(result)
        XCTAssertEqual(outcome, .failed(.providerUnavailable))
        result.recordFailedCheck(at: try XCTUnwrap(coordinator.recordRefreshFailure(for: result)))
        await coordinator.flushReferenceWrites()
        XCTAssertEqual(result.quote, historical)
        XCTAssertEqual(result.refreshFeedback, .failed)
        XCTAssertNil(result.lastSuccessfulCheckAt)
        let reopened = PriceCheckCoordinator(context: ModelContext(try XCTUnwrap(container)),
            quoteService: service).present(scan)
        XCTAssertEqual(reopened.display.amount, 7)
        XCTAssertEqual(reopened.display.sourceUpdatedAt, ISO8601DateFormatter().date(from: timestamp))
        XCTAssertEqual(reopened.refreshFeedback, .failed)
        XCTAssertNil(reopened.lastSuccessfulCheckAt)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceRecord>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceObservation>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceCheckDay>()).isEmpty)
    }

    func testForeignRefreshCannotOverwriteLastGoodUSDReferenceQuote() async throws {
        let context = try makeContext()
        let scan = priceCheckScan()
        let cache = QuoteCache(context: context)
        let prior = quote(42, at: .now.addingTimeInterval(-60))
        let key = scan.card.providerID
        cache.store(prior, game: .pokemon, printingID: key, variantID: scan.resolved.variant?.id)
        let foreign = PriceLookup.price(NormalizedPrice(unitMarketPriceUSD: 999, currencyCode: "EUR", source: .cardmarket,
            sourceVariantID: "foreign", sourceUpdatedAt: nil, fetchedAt: .now))
        let coordinator = PriceCheckCoordinator(context: context, refreshProvider: StubPriceCheckProvider(outcome: .quote(foreign)))
        let result = coordinator.present(scan)
        let outcome = await coordinator.refresh(result)
        XCTAssertEqual(outcome, .failed(.providerUnavailable))
        XCTAssertEqual(cache.quote(game: .pokemon, printingID: key, variantID: scan.resolved.variant?.id)?.effectiveAmount, 42)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceRecord>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceObservation>()).isEmpty)
    }

    func testNoProviderObservationDoesNotClaimAnAbsentMarketQuote() async throws {
        let context = try makeContext()
        let coordinator = PriceCheckCoordinator(context: context,
            refreshProvider: StubPriceCheckProvider(outcome: .quote(.unavailable(nil))))
        let result = coordinator.present(priceCheckScan())
        let outcome = await coordinator.refresh(result)
        XCTAssertEqual(outcome, .failed(.providerUnavailable))
        XCTAssertTrue(try context.fetch(FetchDescriptor<ReferenceQuote>()).isEmpty)
    }
    func testMissingPricingAdapterIsTerminalInLivePriceCheck() async throws {
        let context = try makeContext()
        let service = PriceQuoteService(registry: .standard,
                                       adapters: try GamePriceAdapterRegistry(adapters: []))
        let coordinator = PriceCheckCoordinator(context: context, quoteService: service)
        let result = coordinator.present(priceCheckScan())
        let outcome = await coordinator.refresh(result)
        XCTAssertEqual(outcome, .failed(.unsupportedGame))
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceRecord>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<ProductIdentity>()).isEmpty)
    }

    private var container: ModelContainer?

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: ReferenceQuote.self, PriceRecord.self, PriceObservation.self, PriceCheckDay.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        return container.mainContext
    }

    private func quote(_ amount: Double, at date: Date) -> PriceLookup {
        .price(
            NormalizedPrice(
                unitMarketPriceUSD: amount,
                currencyCode: "USD",
                source: .tcgplayer,
                sourceVariantID: "reverse-holofoil",
                sourceUpdatedAt: date,
                fetchedAt: date
            )
        )
    }

    func testQuoteCachingDoesNotCreateCollectionOrPortfolioEvidence() throws {
        let context = try makeContext()
        let cache = QuoteCache(context: context)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        cache.store(
            quote(48.12, at: now),
            game: .pokemon,
            printingID: "sv08.5-001",
            variantID: PhysicalVariant.reverse.id,
            at: now
        )

        XCTAssertEqual(try context.fetch(FetchDescriptor<ReferenceQuote>()).count, 1)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceRecord>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceObservation>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceCheckDay>()).isEmpty)
    }

    func testMagicTreatmentQuoteDoesNotReuseGenericFoilQuote() throws {
        let context = try makeContext()
        let cache = QuoteCache(context: context)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        cache.store(
            quote(48.12, at: now),
            game: .magic,
            printingID: "printing",
            variantID: PhysicalVariant.foil.id,
            at: now
        )

        XCTAssertNotNil(
            cache.quote(
                game: .magic,
                printingID: "printing",
                variantID: PhysicalVariant.foil.id
            )
        )
        XCTAssertNil(
            cache.quote(
                game: .magic,
                printingID: "printing",
                variantID: PhysicalVariant.foil.id,
                treatmentIDs: ["surgefoil"]
            )
        )

        cache.store(
            quote(72.50, at: now),
            game: .magic,
            printingID: "printing",
            variantID: PhysicalVariant.foil.id,
            at: now,
            treatmentIDs: ["surgefoil"]
        )

        XCTAssertEqual(
            cache.quote(
                game: .magic,
                printingID: "printing",
                variantID: PhysicalVariant.foil.id,
                treatmentIDs: ["surgefoil"]
            )?.amount,
            72.50
        )
    }

    func testPreviouslyStoredMagicTreatmentQuoteRemainsLocalEvidence() throws {
        let context = try makeContext()
        let quote = QuoteCache(context: context).store(
            .price(
                NormalizedPrice(
                    unitMarketPriceUSD: 48.12,
                    currencyCode: "USD",
                    source: .scryfall,
                    sourceVariantID: "usd_foil",
                    sourceUpdatedAt: nil,
                    fetchedAt: .now
                )
            ),
            game: .magic,
            printingID: "printing",
            variantID: PhysicalVariant.foil.id,
            treatmentIDs: ["surgefoil"]
        )

        XCTAssertEqual(quote.amount, 48.12)
        XCTAssertEqual(quote.effectiveAmount, 48.12)
        XCTAssertEqual(quote.display.amount, 48.12)
    }

    func testFailedRefreshKeepsLastKnownQuoteAndItsFreshness() throws {
        let context = try makeContext()
        let cache = QuoteCache(context: context)
        let retrieved = Date(timeIntervalSince1970: 1_700_000_000)
        let failed = retrieved.addingTimeInterval(60)

        cache.store(
            quote(48.12, at: retrieved),
            game: .pokemon,
            printingID: "sv08.5-001",
            variantID: PhysicalVariant.reverse.id,
            at: retrieved
        )
        let record = cache.recordFailure(
            game: .pokemon,
            printingID: "sv08.5-001",
            variantID: PhysicalVariant.reverse.id,
            at: failed
        )

        XCTAssertEqual(record.display.amount, 48.12)
        XCTAssertEqual(record.display.sourceUpdatedAt, retrieved)
        XCTAssertEqual(record.display.fetchedAt, retrieved)
        XCTAssertTrue(record.display.refreshFailed)
    }

    func testOlderQuoteCannotReplaceNewerCachedPrice() throws {
        let cache = QuoteCache(context: try makeContext())
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = older.addingTimeInterval(60)
        cache.store(quote(20, at: newer), game: .pokemon, printingID: "card", variantID: nil, at: newer)

        let record = cache.store(quote(10, at: older), game: .pokemon, printingID: "card",
                                 variantID: nil, at: newer.addingTimeInterval(60))

        XCTAssertEqual(record.amount, 20)
        XCTAssertEqual(record.retrievedAt, newer)
    }

    func testPresentingCachedQuotePreservesLaterRefreshFailure() throws {
        let context = try makeContext()
        let cache = QuoteCache(context: context)
        let retrieved = Date(timeIntervalSince1970: 1_700_000_000)
        let failed = retrieved.addingTimeInterval(60)
        cache.store(quote(20, at: retrieved), game: .pokemon, printingID: "sv10-085", variantID: nil, at: retrieved)
        let record = cache.recordFailure(game: .pokemon, printingID: "sv10-085", variantID: nil, at: failed)

        _ = PriceCheckCoordinator(context: context).present(priceCheckScan())

        XCTAssertEqual(record.lastCheckedAt, failed)
        XCTAssertEqual(record.lastFailureAt, failed)
        XCTAssertEqual(record.amount, 20)

        let recovered = failed.addingTimeInterval(60)
        cache.store(quote(30, at: recovered), game: .pokemon, printingID: "sv10-085", variantID: nil, at: recovered)
        XCTAssertEqual(record.lastCheckedAt, recovered)
        XCTAssertNil(record.lastFailureAt)
        XCTAssertEqual(record.amount, 30)
    }

    func testOlderFailureCannotMarkNewerQuoteAsFailed() throws {
        let cache = QuoteCache(context: try makeContext())
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = older.addingTimeInterval(60)
        cache.store(quote(20, at: newer), game: .pokemon, printingID: "card", variantID: nil, at: newer)

        let record = cache.recordFailure(game: .pokemon, printingID: "card", variantID: nil, at: older)

        XCTAssertEqual(record.lastCheckedAt, newer)
        XCTAssertNil(record.lastFailureAt)
    }

    func testNegativeQuoteCannotReplaceLastKnownPrice() throws {
        let cache = QuoteCache(context: try makeContext())
        let retrieved = Date(timeIntervalSince1970: 1_700_000_000)
        let failed = retrieved.addingTimeInterval(60)
        cache.store(quote(20, at: retrieved), game: .pokemon, printingID: "card", variantID: nil, at: retrieved)

        let invalid = quote(-1, at: failed)
        let record = cache.store(invalid, game: .pokemon, printingID: "card", variantID: nil, at: failed)

        XCTAssertEqual(record.amount, 20)
        XCTAssertEqual(record.retrievedAt, retrieved)
        XCTAssertEqual(record.lastFailureAt, failed)
        XCTAssertFalse(PriceCheckCoordinator.isUsableUSD(invalid))
    }

    func testScanRequestKeepsItsCapturedPurpose() {
        let identifier = ScanIdentifier.magic(
            setCode: "MKM",
            collectorNumber: "1",
            language: "en",
            contentKind: .regular
        )
        let request = ScanRequest(
            subject: ScanSubject(identifier: identifier),
            purpose: .priceCheck,
            generation: 4
        )

        XCTAssertEqual(request.purpose, .priceCheck)
        XCTAssertEqual(request.generation, 4)
    }

    func testPriceCheckUsesCachedQuoteImmediatelyAndKeepsItWhenRefreshFails() async throws {
        let context = try makeContext()
        let scan = priceCheckScan()
        let cached = quote(12.34, at: Date(timeIntervalSince1970: 1_700_000_000))
        QuoteCache(context: context).store(
            cached,
            game: .pokemon,
            printingID: "sv10-085",
            variantID: nil
        )
        let provider = StubPriceCheckProvider(outcome: .failed(.providerUnavailable))
        let coordinator = PriceCheckCoordinator(context: context, refreshProvider: provider)

        let result = coordinator.present(scan)
        XCTAssertEqual(result.display.amount, 12.34)
        XCTAssertEqual(result.quoteState, .stale)
        XCTAssertTrue(result.shouldAutoRefresh)
        XCTAssertNotNil(QuoteCache(context: context).quote(
            game: .pokemon,
            printingID: "sv10-085",
            variantID: nil
        ))

        let outcome = await coordinator.refresh(result)
        XCTAssertEqual(outcome, .failed(.providerUnavailable))
        // The coordinator never replaces a cached quote on a failed refresh.
        XCTAssertEqual(result.display.amount, 12.34)
    }

    func testPriceCheckKeepsQuoteDisprovedByBrowseAsLastKnownUntilNewEvidence() async throws {
        let context = try makeContext()
        let cache = QuoteCache(context: context)
        let scan = priceCheckScan()
        let checkedAt = Date.now
        let oldQuote = quote(12.34, at: checkedAt.addingTimeInterval(-120))
        let refreshed = quote(16.50, at: checkedAt)
        let coordinator = PriceCheckCoordinator(context: context,
            refreshProvider: StubPriceCheckProvider(outcome: .quote(oldQuote)))
        let key = coordinator.quoteKey(for: scan)
        cache.store(oldQuote, game: key.game, printingID: key.printingID, variantID: key.variantID)
        cache.recordConfirmedMiss(.init(source: .tcgplayer, checkedAt: checkedAt.addingTimeInterval(-60)), key: key)
        try context.save()

        let initial = coordinator.present(scan)
        XCTAssertEqual(initial.display.amount, 12.34)
        XCTAssertEqual(initial.quoteState, .lastKnown(.noExactPrice))
        XCTAssertTrue(initial.shouldAutoRefresh)
        let retry = await coordinator.refresh(initial)
        XCTAssertEqual(retry, .failed(.noExactPrice))

        let live = PriceCheckCoordinator(context: context,
            refreshProvider: StubPriceCheckProvider(outcome: .quote(refreshed)))
        let outcome = await live.refresh(initial)
        XCTAssertEqual(outcome, .quote(refreshed))
        await live.flushReferenceWrites()
        let reopened = PriceCheckCoordinator(context: ModelContext(context.container)).present(scan)
        XCTAssertEqual(reopened.display.amount, 16.50)
        XCTAssertEqual(reopened.quoteState, .current)
        XCTAssertFalse(reopened.shouldAutoRefresh)
    }

    func testPriceCheckDoesNotRefetchAQuoteAlreadyReturnedByCardResolution() throws {
        let context = try makeContext()
        let card = TCGdexPricing(
            tcgplayer: TCGPlayerPricing(
                updated: nil,
                normal: TCGPlayerPricePoint(marketPrice: 3.21),
                holo: nil,
                holofoil: nil,
                reverse: nil,
                reverseHolofoil: nil
            ),
            cardmarket: nil
        )
        let result = PriceCheckCoordinator(context: context).present(
            priceCheckScan(variant: .normal, pricing: card)
        )

        XCTAssertEqual(result.display.amount, 3.21)
        XCTAssertEqual(result.quoteState, .current)
        XCTAssertFalse(result.shouldAutoRefresh)
    }

    func testRecentlyFetchedOldProviderPriceStillAutoRefreshes() throws {
        let context = try makeContext()
        let old = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-14T22:55:12Z"))
        let fetched = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-26T00:00:00Z"))
        let pricing = TCGdexPricing(tcgplayer: TCGPlayerPricing(
            updated: ISO8601DateFormatter().string(from: old), normal: nil,
            holo: nil, holofoil: TCGPlayerPricePoint(marketPrice: 4.43), reverse: nil, reverseHolofoil: nil
        ), cardmarket: nil)
        let result = PriceCheckCoordinator(context: context).present(
            priceCheckScan(variant: .holo, pricing: pricing, catalogRetrievedAt: fetched, cardNumber: "195")
        )
        XCTAssertEqual(result.card.providerID, "sv10-195")
        XCTAssertEqual(result.card.name, "Clamperl")
        XCTAssertEqual(result.resolved.variant, .holo)
        XCTAssertTrue(result.shouldAutoRefresh)
        XCTAssertEqual(result.display.sourceUpdatedAt, old)
        XCTAssertEqual(result.display.state(), .stale)
        XCTAssertEqual(result.quoteState, .stale)
    }

    func testSuccessfulUnchangedCheckKeepsSourceDateAndReportsNoNewerData() throws {
        let scan = priceCheckScan(variant: .holo, cardNumber: "195")
        let old = Date.now.addingTimeInterval(-12 * 24 * 60 * 60)
        let primary = quote(4.43, at: old)
        var result = PriceCheckResult(resolvedScan: scan, quote: primary, checkedAt: old, quoteState: .stale)
        let checked = Date.now
        result.completeRefresh(.price(NormalizedPrice(unitMarketPriceUSD: 4.43, currencyCode: "USD",
            source: .tcgplayer, sourceVariantID: "reverse-holofoil", sourceUpdatedAt: old, fetchedAt: checked)), at: checked)
        XCTAssertEqual(result.quoteState, .stale)
        XCTAssertEqual(result.refreshFeedback, .noNewerData)
        XCTAssertEqual(result.lastSuccessfulCheckAt, checked)
        XCTAssertEqual(result.display.sourceUpdatedAt, old)
        XCTAssertEqual(result.display.amount, 4.43)
        XCTAssertFalse(result.isRefreshing)
        let retryAt = checked.addingTimeInterval(60)
        result.completeRefresh(result.quote, issue: .rateLimited(retryAt: retryAt), at: checked)
        XCTAssertEqual(result.refreshFeedback, .noNewerData)
        XCTAssertEqual(result.quoteState, .lastKnown(.rateLimited(retryAt: retryAt)))
        XCTAssertEqual(result.lastSuccessfulCheckAt, checked)
    }

    func testFailedCheckPreservesSuccessfulCheckAndQuoteProvenance() throws {
        let old = Date.now.addingTimeInterval(-12 * 24 * 60 * 60)
        var result = PriceCheckResult(resolvedScan: priceCheckScan(), quote: quote(4.43, at: old), checkedAt: old)
        let previous = result.quote
        let attempted = Date.now
        result.recordFailedCheck(at: attempted)
        XCTAssertEqual(result.quote, previous)
        XCTAssertEqual(result.lastSuccessfulCheckAt, old)
        XCTAssertEqual(result.checkedAt, attempted)
        XCTAssertEqual(result.refreshFeedback, .failed)
        XCTAssertTrue(result.refreshFailed)
    }

    func testNewerExactQuoteCompletesAsFreshAndUpdated() throws {
        let old = Date.now.addingTimeInterval(-12 * 24 * 60 * 60)
        var result = PriceCheckResult(resolvedScan: priceCheckScan(), quote: quote(4.43, at: old), checkedAt: old)
        let fresh = quote(4.03, at: .now)
        result.completeRefresh(fresh)
        XCTAssertEqual(result.quote, fresh)
        XCTAssertEqual(result.quoteState, .current)
        XCTAssertEqual(result.refreshFeedback, .updated)
    }

    func testLiveStalePrimaryTriesFallbackOnceAndKeepsSpecificFailures() async throws {
        let context = try makeContext()
        let old = quote(4.43, at: .now.addingTimeInterval(-12 * 24 * 60 * 60))
        let scan = priceCheckScan(variant: .holo, cardNumber: "195")
        for issue in [PriceCheckRefreshIssue.fallbackDisabled, .fallbackUnconfigured,
                      .rateLimited(retryAt: .now.addingTimeInterval(60)),
                      .budgetLimited(resetAt: .now.addingTimeInterval(60)),
                      .providerUnavailable, .noExactPrice] {
            var calls = 0
            let provider = LivePriceCheckRefreshProvider(
                quoteService: PriceQuoteService(catalogRefreshOverride: { _, _, _ in old }),
                fallbackResolver: PriceFallbackQuoteResolver(context: context),
                fallbackOverride: { card, variant, printRun in
                    calls += 1
                    XCTAssertEqual(card.providerID, scan.card.providerID)
                    XCTAssertEqual(variant, .holo)
                    XCTAssertNil(printRun)
                    return .failed(issue)
                })
            let outcome = await provider.refresh(card: scan.card, variant: .holo, pokemonPrintRun: nil)
            XCTAssertEqual(outcome, .lastKnown(old, issue))
            XCTAssertEqual(calls, 1)
        }
    }

    func testLiveFallbackRequiresDemonstrablyNewerDataAndFreshPrimarySkipsFallback() async throws {
        let context = try makeContext()
        let scan = priceCheckScan(variant: .holo, cardNumber: "195")
        let oldDate = Date.now.addingTimeInterval(-12 * 24 * 60 * 60)
        let old = quote(4.43, at: oldDate)
        let fresh = quote(4.03, at: .now)
        let unknownAge = PriceLookup.price(NormalizedPrice(unitMarketPriceUSD: 99, currencyCode: "USD",
            source: .justTCG, sourceVariantID: "exact", sourceUpdatedAt: nil, fetchedAt: .now))
        for (primary, alternate, expected, expectedCalls, origin) in [
            (old, fresh, fresh, 1, PriceCheckProviderResult.Origin.fallback),
            (old, quote(99, at: oldDate.addingTimeInterval(-60)), old, 1, .primary),
            (old, unknownAge, old, 1, .primary), (fresh, old, fresh, 0, .primary)
        ] {
            var calls = 0
            let provider = LivePriceCheckRefreshProvider(
                quoteService: PriceQuoteService(catalogRefreshOverride: { _, _, _ in primary }),
                fallbackResolver: PriceFallbackQuoteResolver(context: context),
                fallbackOverride: { _, _, _ in calls += 1; return .quote(alternate) })
            let outcome = await provider.refreshWithOrigin(card: scan.card, variant: .holo, pokemonPrintRun: nil)
            XCTAssertEqual(outcome.outcome, .quote(expected))
            XCTAssertEqual(outcome.origin, origin)
            XCTAssertEqual(calls, expectedCalls)
        }
    }

    func testStalePrimaryRespectsActualDisabledFallbackSetting() async throws {
        let previous = UserDefaults.standard.object(forKey: "usesPriceFallback")
        UserDefaults.standard.set(false, forKey: "usesPriceFallback")
        defer { UserDefaults.standard.set(previous, forKey: "usesPriceFallback") }
        let context = try makeContext()
        let old = quote(4.43, at: .now.addingTimeInterval(-12 * 24 * 60 * 60))
        let provider = LivePriceCheckRefreshProvider(
            quoteService: PriceQuoteService(catalogRefreshOverride: { _, _, _ in old }),
            fallbackResolver: PriceFallbackQuoteResolver(context: context))
        let scan = priceCheckScan(variant: .holo)
        let outcome = await provider.refresh(card: scan.card, variant: .holo, pokemonPrintRun: nil)
        XCTAssertEqual(outcome, .lastKnown(old, .fallbackDisabled))
    }

    func testNewDownloadOfOldProviderDataDoesNotReplaceNewerLocalQuote() throws {
        let context = try makeContext()
        let old = Date.now.addingTimeInterval(-12 * 24 * 60 * 60)
        let recent = Date.now.addingTimeInterval(-60)
        QuoteCache(context: context).store(quote(4.03, at: recent),
            game: .pokemon, printingID: "sv10-085", variantID: "normal")
        let pricing = TCGdexPricing(tcgplayer: TCGPlayerPricing(
            updated: ISO8601DateFormatter().string(from: old), normal: TCGPlayerPricePoint(marketPrice: 4.43),
            holo: nil, holofoil: nil, reverse: nil, reverseHolofoil: nil
        ), cardmarket: nil)
        let result = PriceCheckCoordinator(context: context).present(
            priceCheckScan(variant: .normal, pricing: pricing)
        )
        XCTAssertEqual(result.display.amount, 4.03)
        XCTAssertEqual(result.display.sourceUpdatedAt, recent)
        XCTAssertFalse(result.shouldAutoRefresh)
    }

    func testRefreshCannotRegressToOlderProviderData() async throws {
        let context = try makeContext()
        let recent = quote(4.03, at: .now.addingTimeInterval(-60))
        let old = quote(4.43, at: .now.addingTimeInterval(-12 * 24 * 60 * 60))
        QuoteCache(context: context).store(recent,
            game: .pokemon, printingID: "sv10-085", variantID: nil)
        let coordinator = PriceCheckCoordinator(context: context,
            refreshProvider: StubPriceCheckProvider(outcome: .quote(old)))
        let outcome = await coordinator.refresh(coordinator.present(priceCheckScan()))
        XCTAssertEqual(outcome, .quote(recent))
        XCTAssertEqual(QuoteCache(context: context).quote(
            game: .pokemon, printingID: "sv10-085", variantID: nil)?.effectiveAmount, 4.03)
    }

    func testRetainedQuoteSuccessfulCheckSurvivesFreshContextPresentation() async throws {
        try await assertRetainedQuoteCheckSurvivesPresentation(failureAfterSuccess: false)
    }

    func testRetainedQuoteSuccessAndLaterFailureSurviveFreshContextPresentation() async throws {
        try await assertRetainedQuoteCheckSurvivesPresentation(failureAfterSuccess: true)
    }

    private func assertRetainedQuoteCheckSurvivesPresentation(failureAfterSuccess: Bool) async throws {
        let context = try makeContext()
        let t1 = Date(timeIntervalSince1970: 1_793_001_600)
        let t2 = t1.addingTimeInterval(60)
        let t3 = t2.addingTimeInterval(60)
        let scan = priceCheckScan(variant: .holo, cardNumber: "195")
        let retained = PriceLookup.price(NormalizedPrice(unitMarketPriceUSD: 4.03, currencyCode: "USD",
            source: .tcgplayer, sourceVariantID: "holofoil", sourceUpdatedAt: t1, fetchedAt: t1))
        let olderResponse = PriceLookup.price(NormalizedPrice(unitMarketPriceUSD: 4.43, currencyCode: "USD",
            source: .tcgplayer, sourceVariantID: "holofoil", sourceUpdatedAt: t1.addingTimeInterval(-3600), fetchedAt: t2))
        let cache = QuoteCache(context: context)
        cache.store(retained, game: .pokemon, printingID: "sv10-195", variantID: "holo", at: t1)
        cache.store(quote(999, at: t1), game: .pokemon, printingID: "sv10-195", variantID: "reverse", at: t1)
        let coordinator = PriceCheckCoordinator(context: context,
            refreshProvider: StubPriceCheckProvider(outcome: .quote(olderResponse)), now: { t2 })
        var visible = coordinator.present(scan)
        XCTAssertFalse(visible.shouldAutoRefresh, "T1's exact quote is still fresh at T2")
        let outcome = await coordinator.refresh(visible)
        XCTAssertEqual(outcome, .quote(retained))
        await coordinator.flushReferenceWrites()
        visible.completeRefresh(retained, at: try XCTUnwrap(coordinator.lastSuccessfulCheckAt(for: visible)))
        XCTAssertEqual(visible.checkedAt, t2)
        XCTAssertEqual(visible.lastSuccessfulCheckAt, t2)
        if failureAfterSuccess {
            let failedCheck = PriceCheckCoordinator(context: context,
                refreshProvider: StubPriceCheckProvider(outcome: .failed(.providerUnavailable)), now: { t3 })
            let failure = await failedCheck.refresh(visible)
            XCTAssertEqual(failure, .failed(.providerUnavailable))
            visible.recordFailedCheck(at: try XCTUnwrap(failedCheck.recordRefreshFailure(for: visible)))
            await failedCheck.flushReferenceWrites()
        }
        try context.save()

        let freshContext = ModelContext(try XCTUnwrap(container))
        let reopened = PriceCheckCoordinator(context: freshContext, now: { t3 }).present(scan)
        XCTAssertEqual(reopened.lastSuccessfulCheckAt, t2)
        XCTAssertFalse(reopened.checkTimeIsRetrievalEvidence)
        XCTAssertEqual(reopened.checkedAt, failureAfterSuccess ? t3 : t2)
        XCTAssertEqual(reopened.refreshFailed, failureAfterSuccess)
        XCTAssertEqual(reopened.refreshFeedback, failureAfterSuccess ? .failed : nil)
        XCTAssertEqual(reopened.quote, retained)
        XCTAssertEqual(reopened.display.sourceUpdatedAt, t1)
        XCTAssertEqual(reopened.display.fetchedAt, t1)
        XCTAssertEqual(reopened.display.state(now: t3), .current)
        XCTAssertFalse(reopened.shouldAutoRefresh)
        XCTAssertEqual(reopened.card.providerID, "sv10-195")
        XCTAssertEqual(reopened.resolved.variant, .holo)
        let stored = try XCTUnwrap(QuoteCache(context: freshContext).quote(
            game: .pokemon, printingID: "sv10-195", variantID: "holo"))
        XCTAssertEqual(stored.lastCheckedAt, failureAfterSuccess ? t3 : t2)
        XCTAssertEqual(stored.lastFailureAt, failureAfterSuccess ? t3 : nil)
        XCTAssertEqual(stored.lastSuccessfulCheckAt, t2)
        XCTAssertEqual(stored.retrievedAt, t1)
        XCTAssertEqual(stored.effectiveAmount, 4.03)
        XCTAssertEqual(QuoteCache(context: freshContext).quote(
            game: .pokemon, printingID: "sv10-195", variantID: "reverse")?.effectiveAmount, 999)
    }

    func testLegacyReferenceQuoteStoreMigratesWithUnknownSuccessTime() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("legacy.store")
        let t1 = Date(timeIntervalSince1970: 1_793_001_600)
        let t3 = t1.addingTimeInterval(120)
        // Write the pre-follow-up schema, then reopen the same SQLite file with
        // the additive optional field. No CloudKit or collection schema changes.
        try autoreleasepool {
            let legacy = try ModelContainer(for: LegacyReferenceQuoteFixture.ReferenceQuote.self,
                PriceRecord.self, PriceObservation.self, PriceCheckDay.self,
                configurations: ModelConfiguration(url: url, cloudKitDatabase: .none))
            let row = LegacyReferenceQuoteFixture.ReferenceQuote()
            row.key = "pokemon:sv10-195:holo"
            row.game = "pokemon"
            row.printingID = "sv10-195"
            row.variantID = "holo"
            row.amount = 4.03
            row.sourceRaw = PriceSource.tcgplayer.rawValue
            row.sourceVariantID = "holofoil"
            row.sourceUpdatedAt = t1
            row.retrievedAt = t1
            row.lastCheckedAt = t3
            row.lastFailureAt = t3
            legacy.mainContext.insert(row)
            try legacy.mainContext.save()
        }
        let migrated = try ModelContainer(for: ReferenceQuote.self,
            PriceRecord.self, PriceObservation.self, PriceCheckDay.self,
            configurations: ModelConfiguration(url: url, cloudKitDatabase: .none))
        let row = try XCTUnwrap(QuoteCache(context: migrated.mainContext).quote(
            game: .pokemon, printingID: "sv10-195", variantID: "holo"))
        XCTAssertNil(row.lastSuccessfulCheckAt, "Legacy attempt timestamps cannot establish success")
        let scan = priceCheckScan(variant: .holo, cardNumber: "195")
        let result = PriceCheckCoordinator(context: migrated.mainContext, now: { t3 }).present(scan)
        XCTAssertNil(result.lastSuccessfulCheckAt)
        XCTAssertTrue(result.checkTimeIsRetrievalEvidence)
        XCTAssertTrue(result.refreshFailed)
        XCTAssertEqual(result.refreshFeedback, .failed)
        XCTAssertEqual(result.checkedAt, t3)
        XCTAssertEqual(result.display.fetchedAt, t1)
        XCTAssertEqual(result.display.sourceUpdatedAt, t1)
        XCTAssertEqual(result.display.amount, 4.03)
        XCTAssertEqual(row.lastCheckedAt, t3)
        XCTAssertEqual(row.lastFailureAt, t3)
        var failedAgain = result
        failedAgain.recordFailedCheck(at: t3.addingTimeInterval(60))
        XCTAssertNil(failedAgain.lastSuccessfulCheckAt, "A failure cannot promote retrieval evidence into success")
    }

    func testPriceCheckPrefersNewerLocalEvidenceOverCachedCatalogPrice() throws {
        let context = try makeContext()
        let cachedCatalogDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerLocalDate = cachedCatalogDate.addingTimeInterval(60 * 60)
        let scan = priceCheckScan(
            pricing: TCGdexPricing(
                tcgplayer: TCGPlayerPricing(
                    updated: nil,
                    normal: TCGPlayerPricePoint(marketPrice: 10),
                    holo: nil,
                    holofoil: nil,
                    reverse: nil,
                    reverseHolofoil: nil
                ),
                cardmarket: nil
            ),
            catalogRetrievedAt: cachedCatalogDate
        )
        PriceStore(context: context).store(
            quote(20, at: newerLocalDate),
            game: .pokemon,
            printingID: "sv10-085",
            variantID: nil,
            at: newerLocalDate
        )

        let result = PriceCheckCoordinator(context: context).present(scan)

        XCTAssertEqual(result.display.amount, 20)
        XCTAssertEqual(result.display.fetchedAt, newerLocalDate)
        XCTAssertNotEqual(result.display.amount, 10)
    }

    func testPriceCheckStartsWithoutUnavailableStateWhenNoQuoteExists() throws {
        let context = try makeContext()
        let coordinator = PriceCheckCoordinator(
            context: context,
            refreshProvider: StubPriceCheckProvider(outcome: .failed(.noExactPrice))
        )

        let result = coordinator.present(priceCheckScan())
        XCTAssertNil(result.display.amount)
        XCTAssertEqual(result.quoteState, .checking)
        XCTAssertTrue(result.shouldAutoRefresh)
    }

    func testSlabPriceCheckStartsInCheckingStateUntilGradedLookupCompletes() throws {
        let context = try makeContext()
        let scan = priceCheckScan(
            slab: GradedSlabEvidence(
                company: .psa,
                grade: CardGrade(value: "10", label: "Gem Mint"),
                certificationNumber: "12345678",
                labelCardText: []
            )
        )

        let result = PriceCheckCoordinator(context: context).present(scan)

        XCTAssertEqual(result.quoteState, .checking)
        XCTAssertNil(result.display.amount)
        XCTAssertTrue(result.shouldAutoRefresh)
    }

    func testPriceCheckSuccessfulRefreshIsCachedAsReferenceEvidence() async throws {
        let context = try makeContext()
        let refreshedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let refreshed = quote(4.56, at: refreshedAt)
        let provider = StubPriceCheckProvider(outcome: .quote(refreshed))
        let coordinator = PriceCheckCoordinator(context: context, refreshProvider: provider)
        let result = coordinator.present(priceCheckScan())

        let outcome = await coordinator.refresh(result)
        XCTAssertEqual(outcome, .quote(refreshed))
        await coordinator.flushReferenceWrites()
        let cached = QuoteCache(context: context).quote(
            game: .pokemon,
            printingID: "sv10-085",
            variantID: nil
        )
        XCTAssertEqual(cached?.amount, 4.56)
        XCTAssertEqual(cached?.retrievedAt, refreshedAt)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceRecord>()).isEmpty)
    }

    func testExpiredGradedQuoteCannotBePresentedOrCachedAsCurrent() async throws {
        let context = try makeContext()
        let now = Date.now
        let variant = GradedVariant(id: "expired-graded", company: .psa, grade: .init(value: "10"),
            marketPriceUSD: 50, updatedAt: now.addingTimeInterval(-120),
            quoteLifecycle: .init(status: "current", lastPrice: 45, lastSaleAt: now.addingTimeInterval(-120),
                priceExpiresAt: now.addingTimeInterval(-60)))
        let slab = GradedSlabEvidence(company: .psa, grade: variant.grade,
            certificationNumber: nil, labelCardText: [])
        let scan = priceCheckScan(variant: .normal, slab: slab, gradedOutcome: .bound(variant))
        let coordinator = PriceCheckCoordinator(context: context, gradedResolver: StubGradedResolver(outcome: .bound(variant)))

        let result = coordinator.present(scan)
        XCTAssertEqual(result.quoteState, .gradedGradeNotPriced)
        XCTAssertNil(result.display.amount)
        let outcome = await coordinator.refresh(result)
        XCTAssertEqual(outcome, .failed(.gradedGradeNotPriced))
        XCTAssertTrue(try context.fetch(FetchDescriptor<ReferenceQuote>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<PriceObservation>()).isEmpty)
    }

    func testGradedPriceCheckRefreshCachesTheVendorVariantKey() async throws {
        let context = try makeContext()
        let gradedVariant = GradedVariant(
            id: "graded-v2-10",
            cardID: "graded-card",
            company: .psa,
            grade: CardGrade(value: "10", label: "GEM MT"),
            marketPriceUSD: 125,
            updatedAt: nil
        )
        let coordinator = PriceCheckCoordinator(
            context: context,
            gradedResolver: StubGradedResolver(outcome: .bound(gradedVariant))
        )
        let result = coordinator.present(
            priceCheckScan(
                slab: GradedSlabEvidence(
                    company: .psa,
                    grade: CardGrade(value: "10", label: "Gem Mint"),
                    certificationNumber: "12345678",
                    labelCardText: []
                )
            )
        )

        XCTAssertTrue(result.shouldAutoRefresh)
        let refreshed = await coordinator.refresh(result)
        guard case let .quote(.price(quote)) = refreshed else {
            XCTFail("Expected a graded quote, got \(refreshed)")
            return
        }
        XCTAssertEqual(quote.unitMarketPriceUSD, 125)
        XCTAssertEqual(quote.sourceVariantID, gradedVariant.id)
        await coordinator.flushReferenceWrites()

        let cached = QuoteCache(context: context).quote(
            game: .pokemon,
            printingID: "justtcg:v2:\(gradedVariant.id)",
            variantID: nil
        )
        XCTAssertEqual(cached?.amount, 125)
    }

    func testGradedPriceCheckForwardsConfirmedFinishBeforeLabelOrMissingFinish() async throws {
        for labelFinish: PhysicalVariant? in [nil, .normal] {
            let recorder = GradedFinishRecorder()
            let coordinator = PriceCheckCoordinator(context: try makeContext(),
                gradedResolver: StubGradedResolver(outcome: .unavailable, finishRecorder: recorder))
            let result = coordinator.present(priceCheckScan(variant: .holo,
                slab: .init(company: .psa, grade: .init(value: "10"), certificationNumber: nil,
                    labelCardText: [], printedFinish: labelFinish)))
            _ = await coordinator.refresh(result)
            let snapshot = await recorder.snapshot()
            XCTAssertEqual(snapshot.finish, .holo)
            XCTAssertEqual(snapshot.calls, 1)
        }
    }

    func testReviewedYellowARejectsAnOldNormalReferenceWithoutDeletingTheCache() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "pokemon-yellow-a-product-proof", withExtension: "json",
            subdirectory: "TradingCards/SetPricingAudit"))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entry = try XCTUnwrap((document["cases"] as? [[String: Any]])?.first)
        let source = try JSONDecoder().decode(TCGdexCard.self,
            from: JSONSerialization.data(withJSONObject: XCTUnwrap(entry["source"])))
        let context = try makeContext()
        let cache = QuoteCache(context: context)
        _ = cache.store(quote(999, at: .now), game: .pokemon, printingID: source.id, variantID: PhysicalVariant.normal.id)
        let template = priceCheckScan(variant: .normal)
        let scan = ResolvedScan(request: template.request, card: .pokemon(source, setCode: ""), resolved: template.resolved,
            pokemonPrintRun: nil, options: [.holo], catalogRetrievedAt: .now, gradedOutcome: nil)
        let provider = StubPriceCheckProvider(outcome: .quote(quote(123, at: .now)))
        let coordinator = PriceCheckCoordinator(context: context, refreshProvider: provider)
        let result = coordinator.present(scan)
        XCTAssertEqual(result.quoteState, .unsupportedFinish)
        XCTAssertFalse(result.hasUsableAmount)
        XCTAssertFalse(result.shouldAutoRefresh)
        let refresh = await coordinator.refresh(result)
        XCTAssertEqual(refresh, .failed(.unsupportedFinish))
        XCTAssertEqual(provider.calls, 0)
        XCTAssertEqual(cache.quote(game: .pokemon, printingID: source.id, variantID: PhysicalVariant.normal.id)?.amount, 999)
    }

    func testUnboundGradedRefreshStillStoresVendorVariantQuoteWhenRowIsMissing() throws {
        let context = try makeContext()
        let variant = GradedVariant(
            id: "graded-v2-10",
            cardID: "graded-card",
            company: .psa,
            grade: CardGrade(value: "10", label: "GEM MT"),
            marketPriceUSD: 125,
            updatedAt: nil
        )
        let fetchedAt = Date(timeIntervalSince1970: 1_700_000_000)

        let receipt = GradedVariantBinding.storeUnboundVariantQuote(
            variant,
            game: .pokemon,
            variantID: nil,
            treatmentIDs: [],
            store: PriceStore(context: context),
            at: fetchedAt
        )

        XCTAssertTrue(receipt.wasAccepted)
        XCTAssertEqual(receipt.priceKey, PriceRecord.key(
            game: .pokemon,
            printingID: "justtcg:v2:graded-v2-10",
            variantID: nil,
            treatmentIDs: []
        ))
        let record = try XCTUnwrap(PriceStore(context: context).record(forKey: receipt.priceKey))
        XCTAssertEqual(record.effectiveUnitMarketPriceUSD, 125)
        XCTAssertEqual(record.marketVariantID, variant.id)
        XCTAssertEqual(record.itemKind, .gradedCard)
    }

    func testPriceCheckPassesTheResolvedVariantToItsRefreshProvider() async throws {
        let context = try makeContext()
        let provider = StubPriceCheckProvider(outcome: .failed(.noExactPrice))
        let coordinator = PriceCheckCoordinator(context: context, refreshProvider: provider)
        let result = coordinator.present(priceCheckScan(variant: .reverse))

        _ = await coordinator.refresh(result)

        XCTAssertEqual(provider.lastVariant, .reverse)
        XCTAssertEqual(provider.calls, 1)
    }

    func testPriceCheckPreservesMatcherAndFinishFailuresAsDistinctIssues() async throws {
        let context = try makeContext()
        let scan = priceCheckScan()

        let notMatchedCoordinator = PriceCheckCoordinator(
            context: context,
            refreshProvider: StubPriceCheckProvider(outcome: .failed(.notMatched))
        )
        let notMatched = await notMatchedCoordinator.refresh(notMatchedCoordinator.present(scan))
        XCTAssertEqual(notMatched, .failed(.notMatched))

        let unsupportedFinishCoordinator = PriceCheckCoordinator(
            context: context,
            refreshProvider: StubPriceCheckProvider(outcome: .failed(.unsupportedFinish))
        )
        let unsupportedFinish = await unsupportedFinishCoordinator.refresh(
            unsupportedFinishCoordinator.present(scan)
        )
        XCTAssertEqual(unsupportedFinish, .failed(.unsupportedFinish))
    }

    private func rawScan(game: CardGame) throws -> ResolvedScan {
        let card = try ResolvedCatalogCard(game: game, physicalPrintingID: "fixture-printing",
            canonicalCardID: "fixture-card", language: "en", name: "Fixture Card", setName: "Fixture Set",
            setCode: "FIX", cardNumber: "1", printedIdentifier: "FIX 1",
            variantEvidence: .init(game: game, setID: "fixture", cardNumber: "1", catalogVariants: [.normal]))
        let identifier = try ScanIdentifier(game: game, namespace: "fixture",
            fields: [.init(key: "number", value: "1")], displayIdentifier: "FIX 1", suppressionIdentity: "fixture")
        return ResolvedScan(request: .init(subject: .init(identifier: identifier), purpose: .priceCheck, generation: 0),
            card: card, resolved: .init(variant: .normal, resolution: .userConfirmed),
            pokemonPrintRun: nil, options: [.normal])
    }

    private func priceCheckScan(
        variant: PhysicalVariant? = nil,
        pricing: TCGdexPricing? = nil,
        catalogRetrievedAt: Date = .now,
        slab: GradedSlabEvidence? = nil,
        gradedOutcome: ScannedGradedOutcome? = nil,
        cardNumber: String = "085"
    ) -> ResolvedScan {
        let card = TCGdexCard(
            id: "sv10-\(cardNumber)",
            localId: cardNumber,
            name: cardNumber == "195" ? "Clamperl" : "Example Pokémon",
            image: nil,
            rarity: nil,
            set: TCGdexSetBrief(
                id: "sv10",
                name: "Destined Rivals",
                cardCount: TCGdexCardCount(total: 182, official: 182)
            ),
            variants: nil,
            pricing: pricing,
            variantsDetailed: nil
        )
        let identifier = ScanIdentifier.pokemon(
            setCode: "DRI",
            cardNumber: cardNumber,
            printedTotal: 182,
            setDefinition: PokemonSetDefinition(
                printedCode: "DRI",
                tcgdexSetID: "sv10",
                officialCount: 182,
                releaseIndex: 1
            )
        )
        return ResolvedScan(
            request: ScanRequest(
                subject: ScanSubject(identifier: identifier, slab: slab),
                purpose: .priceCheck,
                generation: 0
            ),
            card: .pokemon(card, setCode: "DRI"),
            resolved: ResolvedVariant(
                variant: variant,
                resolution: variant == nil ? .catalogSilent : .userConfirmed
            ),
            pokemonPrintRun: nil,
            options: variant.map { [$0] } ?? [],
            catalogRetrievedAt: catalogRetrievedAt,
            gradedOutcome: gradedOutcome
        )
    }
}

@MainActor
private final class StubPriceCheckProvider: PriceCheckRefreshProvider {
    let outcome: PriceCheckRefreshOutcome
    private(set) var calls = 0
    private(set) var lastVariant: PhysicalVariant?

    init(outcome: PriceCheckRefreshOutcome) {
        self.outcome = outcome
    }

    func refresh(
        card: IdentifiedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?
    ) async -> PriceCheckRefreshOutcome {
        calls += 1
        lastVariant = variant
        return outcome
    }
}

private struct StubGradedResolver: ScannedGradedResolving {
    let outcome: ScannedGradedOutcome
    var finishRecorder: GradedFinishRecorder? = nil

    func resolve(
        card: IdentifiedCard,
        slab: GradedSlabEvidence,
        pokemonPrintRun: PokemonPrintRun?
    ) async -> ScannedGradedOutcome {
        await finishRecorder?.record(slab.printedFinish)
        return outcome
    }
}

private actor GradedFinishRecorder {
    private var finish: PhysicalVariant?
    private var calls = 0
    func record(_ value: PhysicalVariant?) { finish = value; calls += 1 }
    func snapshot() -> (finish: PhysicalVariant?, calls: Int) { (finish, calls) }
}

/// The exact cache model before this follow-up, used only to verify the
/// automatic additive migration and unknown legacy success-time semantics.
private enum LegacyReferenceQuoteFixture {
    @Model final class ReferenceQuote {
        @Attribute var key: String = ""
        var game: String = ""
        var printingID: String = ""
        var variantID: String?
        var magicTreatmentIDsRaw: [String] = []
        var amount: Double?
        var currencyCode: String = "USD"
        var sourceRaw: String?
        var sourceVariantID: String?
        var sourceUpdatedAt: Date?
        var retrievedAt: Date?
        var lastCheckedAt: Date?
        var lastFailureAt: Date?
        var catalogPriceIdentity: String?
        var invalidatedAt: Date?
        init() {}
    }
}

/// Price Check shows an eligible Magic bulk-table price beside, never as, the
/// result's quote. The table is read only through `MagicPriceAdapter.offlineQuote`.
@MainActor
final class PriceCheckOnDevicePriceTests: XCTestCase {
    private let printingID = "cb82d614-13d8-40ec-9213-8e6852d37c9c"
    private let captured = Date.now.addingTimeInterval(-6 * 3_600)
    private var container: ModelContainer?
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        container = nil
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testOnDevicePriceShowsWhileCheckingAndNoPathSavesIt() async throws {
        let context = try makeContext()
        for outcome in [PriceCheckRefreshOutcome.failed(.providerUnavailable), .failed(.noExactPrice)] {
            let provider = StubPriceCheckProvider(outcome: outcome)
            let coordinator = PriceCheckCoordinator(context: context, refreshProvider: provider,
                                                    quoteService: try service(withTable: true))
            var result = coordinator.present(try scan())
            XCTAssertFalse(result.hasUsableAmount, "The offline catalog card carries no price")
            let read = await coordinator.onDevicePrice(for: result)
            let price = try XCTUnwrap(read)
            XCTAssertEqual(price.unitMarketPriceUSD, 9.00, "Exact printing and finish")
            XCTAssertEqual(price.sourceVariantID, "usd_foil")
            XCTAssertEqual(price.fetchedAt.timeIntervalSince1970, captured.timeIntervalSince1970, accuracy: 0.001,
                           "Dated by the provider's capture")
            XCTAssertTrue(result.showOnDevicePrice(price))
            XCTAssertTrue(result.showsOnDevicePrice)
            XCTAssertEqual(result.display.amount, 9.00)
            XCTAssertEqual(result.display.availability(), PriceDisplay(price).availability(),
                           "The freshness label is the capture's")
            XCTAssertFalse(result.hasUsableAmount, "Persistence decisions still see no usable quote")

            var captures: [PriceLookup] = []
            let refreshed = await coordinator.refresh(result, capturePrimaryQuote: { captures.append($0) })
            XCTAssertEqual(refreshed, outcome)
            XCTAssertTrue(captures.isEmpty, "Nothing reaches reconcileOwnedPrice")
            if outcome == .failed(.noExactPrice) {
                result.recordFailedCheck(at: .now)
                result.quoteState = .noExactPrice
                result.recordConfirmedMiss(at: .now)
                XCTAssertFalse(result.showsOnDevicePrice, "A newer confirmed miss wins")
                XCTAssertFalse(result.showOnDevicePrice(price), "and refuses a late arrival")
            }
            await coordinator.flushReferenceWrites()
            XCTAssertTrue(try context.fetch(FetchDescriptor<ReferenceQuote>()).isEmpty)
            XCTAssertTrue(try context.fetch(FetchDescriptor<PriceRecord>()).isEmpty)
            XCTAssertTrue(try context.fetch(FetchDescriptor<PriceObservation>()).isEmpty)
            XCTAssertTrue(try context.fetch(FetchDescriptor<PriceCheckDay>()).isEmpty)
        }
    }

    func testALiveQuoteReplacesTheOnDevicePriceAndOnlyItIsSaved() async throws {
        let context = try makeContext()
        let live = PriceLookup.price(NormalizedPrice(unitMarketPriceUSD: 11, currencyCode: "USD", source: .scryfall,
            sourceVariantID: "usd_foil", sourceUpdatedAt: nil, fetchedAt: .now))
        let coordinator = PriceCheckCoordinator(context: context,
            refreshProvider: StubPriceCheckProvider(outcome: .quote(live)), quoteService: try service(withTable: true))
        var result = coordinator.present(try scan())
        let read = await coordinator.onDevicePrice(for: result)
        result.showOnDevicePrice(try XCTUnwrap(read))
        let outcome = await coordinator.refresh(result)
        XCTAssertEqual(outcome, .quote(live))
        result.completeRefresh(live)
        XCTAssertFalse(result.showsOnDevicePrice)
        XCTAssertEqual(result.display.amount, 11)
        await coordinator.flushReferenceWrites()
        let key = coordinator.quoteKey(for: result.resolvedScan)
        let saved = QuoteCache(context: ModelContext(try XCTUnwrap(container)))
            .quote(game: key.game, printingID: key.printingID, variantID: key.variantID, treatmentIDs: key.treatmentIDs)
        XCTAssertEqual(saved?.normalizedPrice?.unitMarketPriceUSD, 11, "Only the live quote is saved")
    }

    func testOnDevicePriceNeverReplacesNewerEvidence() async throws {
        let context = try makeContext()
        let coordinator = PriceCheckCoordinator(context: context, quoteService: try service(withTable: true))
        let scan = try scan()
        let key = coordinator.quoteKey(for: scan)
        let newer = NormalizedPrice(unitMarketPriceUSD: 7, currencyCode: "USD", source: .scryfall,
            sourceVariantID: "usd_foil", sourceUpdatedAt: nil, fetchedAt: captured.addingTimeInterval(3_600))
        _ = QuoteCache(context: context).store(.price(newer), game: key.game, printingID: key.printingID,
            variantID: key.variantID, at: newer.fetchedAt, treatmentIDs: key.treatmentIDs)
        var presented = coordinator.present(scan)
        XCTAssertEqual(presented.display.amount, 7)
        let onUsable = await coordinator.onDevicePrice(for: presented)
        XCTAssertNil(onUsable)
        // Even a result without a usable quote refuses the older table price.
        let bare = PriceCheckResult(resolvedScan: scan, quote: .unavailable(.scryfall), checkedAt: .now)
        let onBare = await coordinator.onDevicePrice(for: bare)
        XCTAssertNil(onBare, "A newer valid price is never replaced")
        let older = NormalizedPrice(unitMarketPriceUSD: 1, currencyCode: "USD", source: .scryfall,
            sourceVariantID: "usd_foil", sourceUpdatedAt: nil, fetchedAt: captured)
        XCTAssertFalse(presented.showOnDevicePrice(older), "A usable quote is never covered")
        XCTAssertEqual(presented.display.amount, 7)
    }

    func testConfirmedMissOrderingAgainstTheCapture() async throws {
        for (missOffset, expectsPrice) in [(3_600.0, false), (-60.0, true)] {
            let context = try makeContext()
            let coordinator = PriceCheckCoordinator(context: context, quoteService: try service(withTable: true))
            let scan = try scan()
            let key = coordinator.quoteKey(for: scan)
            let cache = QuoteCache(context: context)
            let old = NormalizedPrice(unitMarketPriceUSD: 2, currencyCode: "USD", source: .scryfall,
                sourceVariantID: "usd_foil", sourceUpdatedAt: nil, fetchedAt: captured.addingTimeInterval(-7_200))
            _ = cache.store(.price(old), game: key.game, printingID: key.printingID, variantID: key.variantID,
                        at: old.fetchedAt, treatmentIDs: key.treatmentIDs)
            cache.recordConfirmedMiss(.init(source: .scryfall, checkedAt: captured.addingTimeInterval(missOffset)), key: key)
            try context.save()
            let bare = PriceCheckResult(resolvedScan: scan, quote: .unavailable(.scryfall), checkedAt: .now)
            let price = await coordinator.onDevicePrice(for: bare)
            XCTAssertEqual(price != nil, expectsPrice,
                           "A confirmed miss after the capture wins; an older one does not")
        }
        var result = PriceCheckResult(resolvedScan: try scan(), quote: .unavailable(.scryfall), checkedAt: .now,
                                      quoteState: .noExactPrice)
        let price = NormalizedPrice(unitMarketPriceUSD: 9, currencyCode: "USD", source: .scryfall,
            sourceVariantID: "usd_foil", sourceUpdatedAt: nil, fetchedAt: captured)
        XCTAssertFalse(result.showOnDevicePrice(price), "This result's own newer miss wins")
    }

    func testNoTableMeansNoOnDevicePrice() async throws {
        let context = try makeContext()
        for service in [try service(withTable: false), try service(tableAt: directory.appendingPathComponent("missing.bin"))] {
            let coordinator = PriceCheckCoordinator(context: context, quoteService: service)
            let result = coordinator.present(try scan())
            let price = await coordinator.onDevicePrice(for: result)
            XCTAssertNil(price)
            XCTAssertFalse(result.showsOnDevicePrice)
        }
    }

    func testGradedResultsNeverShowARawTablePrice() async throws {
        let context = try makeContext()
        let coordinator = PriceCheckCoordinator(context: context, quoteService: try service(withTable: true))
        let raw = try scan()
        let slab = GradedSlabEvidence(company: .psa, grade: .init(value: "10"), certificationNumber: nil,
                                      labelCardText: [])
        let graded = ResolvedScan(request: .init(subject: .init(identifier: raw.request.subject.identifier, slab: slab),
            purpose: .priceCheck, generation: 0), card: raw.card, resolved: raw.resolved,
            pokemonPrintRun: nil, options: raw.options)
        var result = PriceCheckResult(resolvedScan: graded, quote: .unavailable(nil), checkedAt: .now)
        let price = await coordinator.onDevicePrice(for: result)
        XCTAssertNil(price)
        XCTAssertFalse(result.showOnDevicePrice(NormalizedPrice(unitMarketPriceUSD: 9, currencyCode: "USD",
            source: .scryfall, sourceVariantID: "usd_foil", sourceUpdatedAt: nil, fetchedAt: captured)))
    }

    private func service(withTable: Bool) throws -> PriceQuoteService {
        guard withTable else {
            return PriceQuoteService(registry: .standard, adapters: try .init(adapters: [MagicPriceAdapter(offlineTable: nil)]))
        }
        let url = directory.appendingPathComponent("prices-v1.bin")
        try XCTUnwrap(MagicOfflinePriceTable.encoded([
            printingID: ScryfallPrices(usd: "4.50", usdFoil: "9.00", usdEtched: nil),
        ], updatedAt: captured)).write(to: url)
        return try service(tableAt: url)
    }

    private func service(tableAt url: URL) throws -> PriceQuoteService {
        PriceQuoteService(registry: .standard, adapters: try .init(adapters: [
            MagicPriceAdapter(offlineTable: MagicOfflinePriceTableStore(url: url))]))
    }

    private func scan() throws -> ResolvedScan {
        let card = try JSONDecoder().decode(ScryfallCard.self, from: Data("""
            {"id":"\(printingID)","name":"Fixture","set":"fic","set_name":"Fixture Set",
             "collector_number":"10","lang":"en","digital":false,"layout":"normal","finishes":["nonfoil","foil"]}
            """.utf8))
        let identifier = try ScanIdentifier(game: .magic, namespace: "fixture",
            fields: [.init(key: "number", value: "10")], displayIdentifier: "FIC 10", suppressionIdentity: "fixture")
        return ResolvedScan(request: .init(subject: .init(identifier: identifier), purpose: .priceCheck, generation: 0),
            card: .magic(card), resolved: .init(variant: .foil, resolution: .userConfirmed),
            pokemonPrintRun: nil, options: [.nonfoil, .foil])
    }

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: ReferenceQuote.self, PriceRecord.self, PriceObservation.self, PriceCheckDay.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        self.container = container
        return container.mainContext
    }
}
