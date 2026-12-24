import Combine
import XCTest
import SwiftData
@testable import TradingCardScanner

private final class CSVProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(Int, Int)] = []

    func append(_ completed: Int, _ total: Int) {
        lock.lock()
        recorded.append((completed, total))
        lock.unlock()
    }

    func values() -> [(Int, Int)] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

private actor PortfolioReadSequence {
    private var call = 0
    func shouldFail() -> Bool { call += 1; return call == 2 }
}

private actor PortfolioComputationGate {
    private var permits = 0
    private var waiting = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if permits > 0 {
            permits -= 1
            return
        }
        waiting += 1
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if let waiter = waiters.first {
            waiters.removeFirst()
            waiting -= 1
            waiter.resume()
        } else {
            permits += 1
        }
    }

    func waitingCount() -> Int {
        waiting
    }
}

@MainActor
final class PortfolioEligibilityIntegrationTests: XCTestCase {
    private let zone = TimeZone(secondsFromGMT: 0)!
    private var epoch: Date { PortfolioCalendar.day(containing: .now, in: zone).addingTimeInterval(-4 * 86400) }
    private func money(_ value: Double) -> Money { Money(rounding: value)! }

    private func open(_ url: URL) throws -> ModelContainer {
        try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(url: url)])
    }

    private func seed(_ container: ModelContainer, id: String = "expiry", variant: PhysicalVariant? = nil,
                      alias: Bool = false, syncedOnly: Bool = false, sourceStamped: Bool = true) throws -> String {
        let context = ModelContext(container)
        let row = CollectedCard(collectionKey: "eligibility-\(id)", game: .pokemon,
            providerID: alias ? "imported-\(id)" : id, name: "Eligibility fixture", setName: "Fixture",
            setCode: "FIX", cardNumber: "1", rarity: nil, imageURL: nil, thumbnailURL: nil,
            variant: variant, variantResolution: .imported, quantity: 1, dateAdded: epoch)
        if alias { row.catalogProviderID = id }
        if id == "expiry" {
            row.itemKindRaw = CollectionItemKind.gradedCard.rawValue
            row.justTCGVariantID = "eligibility-slab"
            row.justTCGAPIVersion = JustTCGV2GradedClient.apiVersion
            row.gradingCompanyRaw = GradingCompany.psa.rawValue
            row.gradeRaw = "10"
        }
        context.insert(row)
        let key = row.priceKey
        let record = PriceRecord(key: key, game: .pokemon, printingID: row.priceStorageID, variantID: row.variantID)
        _ = record.apply(.init(unitMarketPriceUSD: 50, currencyCode: "USD", source: .justTCG,
            sourceVariantID: "eligibility-slab", sourceUpdatedAt: sourceStamped ? epoch : nil, fetchedAt: epoch))
        record.marketVariantID = "eligibility-slab"
        if id == "expiry" {
            record.exactGradedQuoteEvidence = .init(variantID: "eligibility-slab",
                lifecycle: .init(status: "current", lastPrice: 50, lastSaleAt: epoch,
                    priceExpiresAt: epoch.addingTimeInterval(2 * 86400 + 3600)), checkedAt: epoch,
                sourceUpdatedAt: sourceStamped ? epoch : nil)
        }
        context.insert(record)
        if !syncedOnly {
            context.insert(PriceObservation(instrumentKey: key, kind: .marketUpdate, amount: money(50),
                source: .justTCG, sourceVariantID: "eligibility-slab", marketVariantID: "eligibility-slab",
                effectiveAt: epoch, receivedAt: epoch, isSourceStamped: true))
            if let evidence = record.exactGradedQuoteEvidence {
                PriceStore(context: context).recordExactGradedQuoteEvidence(evidence, forKey: key)
            }
        }
        let operation = UUID()
        context.insert(InventoryEvent(operationID: operation, leg: nil, kind: .initialBalance,
            source: .catalog, collectionKey: row.collectionKey, priceStorageKey: key, deltaQuantity: 1,
            occurredAt: epoch, valuation: syncedOnly ? .unpriced : .init(unitPrice: money(50), source: .justTCG,
                effectiveAt: epoch, receivedAt: epoch)))
        context.insert(CollectionActivity(card: row, source: .catalog, quantity: 1,
            occurredAt: epoch, ledgerOperationIDs: [operation]))
        try context.save()
        return key
    }

    private func recompute(_ container: ModelContainer, at date: Date = .now,
                           failSave: Bool = false) async -> PortfolioEngine {
        let defaults = UserDefaults.standard
        let oldEpoch = defaults.object(forKey: PortfolioEpoch.defaultsKey)
        let oldZone = defaults.object(forKey: PortfolioCalendar.defaultsKey)
        defaults.set(epoch.timeIntervalSince1970, forKey: PortfolioEpoch.defaultsKey)
        defaults.set(zone.identifier, forKey: PortfolioCalendar.defaultsKey)
        defer {
            defaults.set(oldEpoch, forKey: PortfolioEpoch.defaultsKey)
            defaults.set(oldZone, forKey: PortfolioCalendar.defaultsKey)
        }
        enum SaveFailure: Error { case injected }
        let save: (@Sendable () throws -> Void)?
        if failSave { save = { throw SaveFailure.injected } }
        else { save = nil }
        let engine = PortfolioEngine(computationProvider: { container, epoch, through, zone in
            await PortfolioComputationActor(modelContainer: container).compute(epoch: epoch,
                liveInstant: through, timeZoneIdentifier: zone,
                reconciliationSave: save)
        })
        await engine.recomputeAndWait(context: ModelContext(container), now: date)
        return engine
    }

    /// The remote check and this device's receipt are deliberately different.
    /// This uses the production reconciliation entry point because the live
    /// actor advances past instants to now; only historical fixtures own t1.
    private func learnSyncedQuote(_ container: ModelContainer, key: String, at receipt: Date,
                                  sourceStamped: Bool = true) throws {
        let context = ModelContext(container)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceObservation>()), 0)
        let result = PriceObservationLog(context: context).reconcileForComputation(learnedAt: receipt)
        XCTAssertTrue(result.succeeded)
        let observation = try XCTUnwrap(result.observations.first)
        XCTAssertEqual(result.observations.count, 1)
        XCTAssertEqual(observation.instrumentKey, key)
        XCTAssertEqual(observation.amount, money(50))
        XCTAssertEqual(observation.receivedAt, receipt)
        XCTAssertEqual(observation.effectiveAt, sourceStamped ? epoch : receipt)
        let record = try XCTUnwrap(PriceStore(context: context).record(forKey: key))
        XCTAssertEqual(record.fetchedAt, epoch)
        XCTAssertEqual(record.exactGradedQuoteEvidence?.checkedAt, epoch)
        XCTAssertLessThan(epoch, receipt)
        let beforeReceipt = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
            through: receipt.addingTimeInterval(-1), timeZone: zone)
        XCTAssertEqual(beforeReceipt.replay.live?.attribution.currentValue, .zero,
            "The remote check must not become earlier local price knowledge")
    }

    /// Launch recalculates the portfolio while a price check may be saving. A
    /// price saved between the two reads must wait for the next pass rather
    /// than value the collection with a change the history has not seen.
    func testPriceSavedWhileThePortfolioIsBeingReadIsNotAnUnexplainedChange() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mid-read-price-\(UUID()).store")
        let container = try open(url)
        let key = try seed(container, id: "mid-read")
        let setup = ModelContext(container)
        // A price without history makes the pass save, which is the point at
        // which this test lets a price check finish.
        let unowned = PriceRecord(key: "pokemon:mid-read:normal", game: .pokemon,
                                  printingID: "mid-read", variantID: "normal")
        _ = unowned.apply(.init(unitMarketPriceUSD: 1, currencyCode: "USD", source: .tcgplayer,
            sourceVariantID: "", sourceUpdatedAt: nil, fetchedAt: epoch))
        setup.insert(unowned)
        try setup.save()

        let checkedAt = epoch.addingTimeInterval(3 * 3600)
        let finishPriceCheck: @Sendable () throws -> Void = {
            let context = ModelContext(container)
            guard let record = try context.fetch(FetchDescriptor<PriceRecord>(
                predicate: #Predicate { $0.key == key })).first else { return }
            _ = record.apply(.init(unitMarketPriceUSD: 52, currencyCode: "USD", source: .justTCG,
                sourceVariantID: "eligibility-slab", sourceUpdatedAt: checkedAt, fetchedAt: checkedAt))
            context.insert(PriceObservation(instrumentKey: key, kind: .marketUpdate, amount: Money(rounding: 52),
                source: .justTCG, sourceVariantID: "eligibility-slab", marketVariantID: "eligibility-slab",
                effectiveAt: checkedAt, receivedAt: checkedAt, isSourceStamped: true))
            try context.save()
        }

        let during = await PortfolioComputationActor(modelContainer: container).compute(
            epoch: epoch, liveInstant: .now, timeZoneIdentifier: zone.identifier,
            reconciliationSave: finishPriceCheck)
        XCTAssertEqual(during.replay.live?.attribution.currentValue, during.valuation.value)
        XCTAssertEqual(during.valuation.value, money(50))

        let after = await PortfolioComputationActor(modelContainer: container).compute(
            epoch: epoch, liveInstant: .now, timeZoneIdentifier: zone.identifier)
        XCTAssertEqual(after.replay.live?.attribution.currentValue, after.valuation.value)
        XCTAssertEqual(after.valuation.value, money(52), "The next pass picks the new price up")
    }

    func testSyncedFutureDeadlineWithdrawsAfterLocalReceiptAndSurvivesRepeatedReopen() async throws {
        for sourceStamped in [true, false] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("synced-expiry-\(UUID()).store")
            var container: ModelContainer? = try open(url)
            let key = try seed(try XCTUnwrap(container), syncedOnly: true, sourceStamped: sourceStamped)
            let receipt = epoch.addingTimeInterval(86400 + 3600)
            let deadline = epoch.addingTimeInterval(2 * 86400 + 3600)
            try learnSyncedQuote(try XCTUnwrap(container), key: key, at: receipt, sourceStamped: sourceStamped)
            container = nil

            for _ in 0..<3 {
                let reopened = try open(url)
                let beforeReconciliation = ModelContext(reopened)
                XCTAssertNil(InventoryLedger.resolveValuation(
                    observation: PriceObservationLog(context: beforeReconciliation).newestObservation(instrumentKey: key),
                    record: PriceStore(context: beforeReconciliation).record(forKey: key), at: deadline).unitPrice,
                    "A synced receipt without a provider clock is still the same expired quote")
                let engine = await recompute(reopened)
                XCTAssertEqual(engine.summary?.currentValue, .zero)
                XCTAssertEqual(engine.summary?.isAuthoritative, true)
                XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
                let context = ModelContext(reopened)
                let observations = PriceObservationLog(context: context).observations(instrumentKey: key)
                XCTAssertEqual(observations.count, 2, "Repeated reconciliation must not create a recovery")
                let withdrawal = try XCTUnwrap(observations.first { $0.kind == .eligibilityExpiry })
                XCTAssertEqual(observations.filter { $0.kind == .eligibilityExpiry }.count, 1)
                XCTAssertEqual(withdrawal.receivedAt, deadline)
                XCTAssertEqual(withdrawal.effectiveAt, receipt, "This device learned the deadline at t1, not remote t0")
                let history = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
                    through: deadline.addingTimeInterval(1), timeZone: zone)
                XCTAssertEqual(history.valuation.value, .zero)
                XCTAssertEqual(history.replay.live?.attribution.currentValue, .zero)
                XCTAssertEqual(history.replay.live?.attribution.pricingAdjustment, money(-50))
                XCTAssertEqual(history.replay.live?.attribution.market, .zero)
                XCTAssertEqual(history.replay.live?.attribution.unexplained, .zero)
                let closes = try context.fetch(FetchDescriptor<PortfolioDailyClose>())
                let close = try XCTUnwrap(closes.first { $0.date == epoch.addingTimeInterval(2 * 86400) })
                XCTAssertEqual(close.closeValue, .zero)
                XCTAssertEqual(close.pricingAdjustment, money(-50))
                XCTAssertEqual(close.marketContribution, .zero)
                XCTAssertNotNil(close.publishedAt)
                XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
                XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).map(\.priceStorageKey), [key])
            }
        }
    }

    func testSyncedDeadlineIsPreservedBeforeRecoveryOverwritesEvidenceIncludingEqualTime() async throws {
        for equalTime in [false, true] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("synced-recovery-\(UUID()).store")
            var container: ModelContainer? = try open(url)
            let key = try seed(try XCTUnwrap(container), syncedOnly: true)
            let receipt = epoch.addingTimeInterval(86400 + 3600)
            let deadline = epoch.addingTimeInterval(2 * 86400 + 3600)
            let recovery = equalTime ? deadline : epoch.addingTimeInterval(3 * 86400 + 3600)
            try learnSyncedQuote(try XCTUnwrap(container), key: key, at: receipt)
            container = nil
            do {
                // There is no post-expiry reconciliation before the new quote.
                let reopened = try open(url)
                let context = ModelContext(reopened)
                let row = try XCTUnwrap(context.fetch(FetchDescriptor<CollectedCard>()).first)
                let result = GradedVariantBinding.storeVariantQuote(
                    .init(id: "eligibility-slab", company: .psa, grade: .init(value: "10"),
                        marketPriceUSD: 60, updatedAt: recovery,
                        quoteLifecycle: .init(status: "current", lastPrice: 60, lastSaleAt: recovery,
                            priceExpiresAt: recovery.addingTimeInterval(10 * 86400))),
                    game: row.cardGame, printingID: row.priceStorageID, variantID: row.variantID,
                    treatmentIDs: [], store: PriceStore(context: context), at: recovery)
                XCTAssertTrue(result.wasAccepted)
                try context.save()
            }

            for _ in 0..<3 {
                let reopened = try open(url)
                let engine = await recompute(reopened)
                XCTAssertEqual(engine.summary?.currentValue, money(60))
                XCTAssertEqual(engine.summary?.isAuthoritative, true)
                XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
                let context = ModelContext(reopened)
                let observations = PriceObservationLog(context: context).observations(instrumentKey: key)
                XCTAssertEqual(observations.count, 3)
                XCTAssertEqual(observations.filter { $0.kind == .eligibilityExpiry }.count, 1)
                XCTAssertEqual(observations.map(\.receivedAt), [receipt, deadline, recovery])
                XCTAssertEqual(observations.map(\.amount), [money(50), nil, money(60)])
                XCTAssertEqual(observations[1].effectiveAt, receipt)
                XCTAssertEqual(PriceObservationLog(context: context).newestObservation(instrumentKey: key)?.amount,
                    money(60), "A real recovery wins deterministic same-instant expiry ordering")
                if !equalTime {
                    let interval = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
                        through: recovery.addingTimeInterval(-1), timeZone: zone)
                    XCTAssertEqual(interval.valuation.value, .zero)
                    XCTAssertEqual(interval.replay.live?.attribution.currentValue, .zero)
                    XCTAssertEqual(interval.replay.days.last?.closeValue, .zero)
                }
                let history = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
                    through: recovery.addingTimeInterval(1), timeZone: zone)
                XCTAssertEqual(history.valuation.value, money(60))
                XCTAssertEqual(history.replay.live?.attribution.currentValue, money(60))
                XCTAssertEqual(history.replay.live?.attribution.pricingAdjustment, money(equalTime ? 10 : 60))
                XCTAssertEqual(history.replay.live?.attribution.market, .zero)
                XCTAssertEqual(history.replay.live?.attribution.unexplained, .zero)
                let day = PortfolioCalendar.day(containing: recovery, in: zone)
                let close = try XCTUnwrap(context.fetch(FetchDescriptor<PortfolioDailyClose>()).first { $0.date == day })
                XCTAssertEqual(close.closeValue, money(60))
                XCTAssertEqual(close.pricingAdjustment, money(equalTime ? 10 : 60))
                XCTAssertEqual(close.marketContribution, .zero)
            }
        }
    }

    func testSyncedQuoteFirstLearnedAlreadyExpiredDoesNotInventAnEarlierLocalInterval() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("synced-late-\(UUID()).store")
        var container: ModelContainer? = try open(url)
        let key = try seed(try XCTUnwrap(container), syncedOnly: true)
        let receipt = epoch.addingTimeInterval(3 * 86400 + 3600)
        do {
            let context = ModelContext(try XCTUnwrap(container))
            let result = PriceObservationLog(context: context).reconcileForComputation(learnedAt: receipt)
            XCTAssertTrue(result.succeeded)
            XCTAssertEqual(result.observations.count, 1)
            XCTAssertEqual(result.observations.first?.kind, .eligibilityExpiry)
            XCTAssertEqual(result.observations.first?.receivedAt, receipt)
            XCTAssertEqual(result.observations.first?.effectiveAt, receipt)
            XCTAssertNil(result.observations.first?.amount)
        }
        container = nil
        let reopened = try open(url)
        let engine = await recompute(reopened)
        XCTAssertEqual(engine.summary?.currentValue, .zero)
        XCTAssertEqual(engine.summary?.isAuthoritative, true)
        let context = ModelContext(reopened)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceObservation>()), 1)
        let history = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
            through: receipt.addingTimeInterval(-1), timeZone: zone)
        XCTAssertTrue(history.replay.days.allSatisfy { $0.closeValue == .zero && $0.pricingAdjustment == .zero })
        XCTAssertEqual(history.replay.live?.attribution.currentValue, .zero)
        XCTAssertEqual(PriceObservationLog(context: context).observations(instrumentKey: key).count, 1)
    }

    func testStaleSyncedDeadlineCannotWithdrawANewerExactObservation() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("synced-newer-\(UUID()).store")
        var container: ModelContainer? = try open(url)
        let key = try seed(try XCTUnwrap(container), syncedOnly: true)
        try learnSyncedQuote(try XCTUnwrap(container), key: key, at: epoch.addingTimeInterval(86400 + 3600))
        let newer = epoch.addingTimeInterval(3 * 86400 + 3600)
        do {
            let context = ModelContext(try XCTUnwrap(container))
            // A newer observation can precede its mutable synced record.
            let decision = PriceObservationLog(context: context).ingest(
                .price(.init(unitMarketPriceUSD: 75, currencyCode: "USD", source: .justTCG,
                    sourceVariantID: "eligibility-slab", sourceUpdatedAt: newer, fetchedAt: newer)),
                instrumentKey: key, marketVariantID: "eligibility-slab", at: newer)
            XCTAssertEqual(decision, .append(.marketUpdate))
            try context.save()
        }
        container = nil
        let reopened = try open(url)
        let engine = await recompute(reopened)
        XCTAssertEqual(engine.summary?.currentValue, money(75))
        XCTAssertEqual(engine.summary?.isAuthoritative, true)
        XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
        let context = ModelContext(reopened)
        let observations = PriceObservationLog(context: context).observations(instrumentKey: key)
        XCTAssertEqual(observations.count, 2)
        XCTAssertFalse(observations.contains { $0.kind == .eligibilityExpiry })
        let history = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch, through: .now, timeZone: zone)
        XCTAssertEqual(history.valuation.value, money(75))
        XCTAssertEqual(history.replay.live?.attribution.currentValue, money(75))
    }

    func testSyncedDeadlineDoesNotAdoptMismatchedObservationIdentityOrCurrency() async throws {
        for (sourceVariant, marketVariant, currency, source) in [
            ("wrong-source", "eligibility-slab", "USD", PriceSource.justTCG),
            ("eligibility-slab", "wrong-grade", "USD", PriceSource.justTCG),
            ("eligibility-slab", "eligibility-slab", "EUR", PriceSource.justTCG),
            ("eligibility-slab", "eligibility-slab", "USD", PriceSource.tcgplayer)
        ] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("synced-mismatch-\(UUID()).store")
            let container = try open(url)
            let key = try seed(container, syncedOnly: true)
            let receipt = epoch.addingTimeInterval(86400 + 3600)
            try learnSyncedQuote(container, key: key, at: receipt)
            let context = ModelContext(container)
            let observation = try XCTUnwrap(context.fetch(FetchDescriptor<PriceObservation>()).first)
            observation.sourceVariantID = sourceVariant
            observation.marketVariantID = marketVariant
            observation.currencyCode = currency
            observation.sourceRaw = source.rawValue
            try context.save()
            let reopened = try open(url)
            let engine = await recompute(reopened)
            XCTAssertEqual(engine.summary?.currentValue, .zero)
            let fresh = ModelContext(reopened)
            let observations = PriceObservationLog(context: fresh).observations(instrumentKey: key)
            XCTAssertEqual(observations.count, 1, "A stored receipt must remain bound to its exact quote")
            XCTAssertFalse(observations.contains { $0.kind == .eligibilityExpiry })
            if currency == "USD" {
                XCTAssertNotEqual(engine.summary?.isAuthoritative, true,
                    "Inconsistent identity evidence must still block close publication")
                XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PortfolioDailyClose>()), 0)
            }
        }
    }

    func testLegacySyncedQuoteWithoutDeadlineReceiptIsWithdrawnOnlyWhenReconciledLocally() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-synced-expiry-\(UUID()).store")
        var container: ModelContainer? = try open(url)
        let key = try seed(try XCTUnwrap(container), syncedOnly: true)
        let receipt = epoch.addingTimeInterval(86400 + 3600)
        let deadline = epoch.addingTimeInterval(2 * 86400 + 3600)
        do {
            let context = ModelContext(try XCTUnwrap(container))
            // Older builds saved the positive local observation but no local
            // receipt proving that its lifecycle was learned at the same time.
            context.insert(PriceObservation(instrumentKey: key, kind: .marketUpdate, amount: money(50),
                source: .justTCG, sourceVariantID: "eligibility-slab", marketVariantID: "eligibility-slab",
                effectiveAt: epoch, receivedAt: receipt, isSourceStamped: true))
            try context.save()
            let beforeRepair = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
                through: deadline.addingTimeInterval(1), timeZone: zone)
            XCTAssertEqual(beforeRepair.valuation.value, .zero)
            XCTAssertEqual(beforeRepair.replay.live?.attribution.currentValue, money(50))
        }
        container = nil
        let learnedAfter = Date.now
        var withdrawalAt: Date?
        for _ in 0..<3 {
            let reopened = try open(url)
            let engine = await recompute(reopened)
            XCTAssertEqual(engine.summary?.currentValue, .zero)
            XCTAssertEqual(engine.summary?.isAuthoritative, true)
            XCTAssertEqual(engine.summary?.attribution?.pricingAdjustment, money(-50))
            XCTAssertEqual(engine.summary?.attribution?.market, .zero)
            XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
            let context = ModelContext(reopened)
            let observations = PriceObservationLog(context: context).observations(instrumentKey: key)
            XCTAssertEqual(observations.count, 2)
            let withdrawal = try XCTUnwrap(observations.first { $0.kind == .eligibilityExpiry })
            XCTAssertGreaterThanOrEqual(withdrawal.receivedAt, learnedAfter)
            XCTAssertEqual(withdrawal.effectiveAt, withdrawal.receivedAt)
            if let withdrawalAt { XCTAssertEqual(withdrawal.receivedAt, withdrawalAt) }
            withdrawalAt = withdrawal.receivedAt
            let earlier = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
                through: deadline.addingTimeInterval(1), timeZone: zone)
            XCTAssertEqual(earlier.replay.live?.attribution.currentValue, money(50),
                "A legacy row cannot prove that this device knew the deadline before expiry")
        }
        let reopened = try open(url)
        _ = await recompute(reopened, at: try XCTUnwrap(withdrawalAt).addingTimeInterval(86400))
        let context = ModelContext(reopened)
        let day = PortfolioCalendar.day(containing: try XCTUnwrap(withdrawalAt), in: zone)
        let close = try XCTUnwrap(context.fetch(FetchDescriptor<PortfolioDailyClose>()).first { $0.date == day })
        XCTAssertEqual(close.closeValue, .zero)
        XCTAssertEqual(close.pricingAdjustment, money(-50))
        XCTAssertEqual(close.marketContribution, .zero)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceObservation>()), 2)
    }

    func testLegacySyncedExpiryRepairRejectsNewerOrMismatchedExactEvidence() async throws {
        for scenario in ["newer-update", "wrong-source-variant", "wrong-market-variant", "wrong-currency",
                         "wrong-provider", "different-amount", "unstamped"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-synced-control-\(UUID()).store")
            let container = try open(url)
            let key = try seed(container, syncedOnly: true)
            let context = ModelContext(container)
            let receipt = epoch.addingTimeInterval(86400 + 3600)
            let observation = PriceObservation(instrumentKey: key, kind: .marketUpdate,
                amount: money(scenario == "different-amount" ? 60 : 50),
                currencyCode: scenario == "wrong-currency" ? "EUR" : "USD",
                source: scenario == "wrong-provider" ? .tcgplayer : .justTCG,
                sourceVariantID: scenario == "wrong-source-variant" ? "other" : "eligibility-slab",
                marketVariantID: scenario == "wrong-market-variant" ? "other" : "eligibility-slab",
                effectiveAt: scenario == "newer-update" ? epoch.addingTimeInterval(1) : epoch,
                receivedAt: receipt, isSourceStamped: scenario != "unstamped")
            context.insert(observation)
            try context.save()
            let reopened = try open(url)
            let engine = await recompute(reopened)
            let fresh = ModelContext(reopened)
            let observations = PriceObservationLog(context: fresh).observations(instrumentKey: key)
            XCTAssertEqual(observations.count, 1, scenario)
            XCTAssertFalse(observations.contains { $0.kind == .eligibilityExpiry }, scenario)
            if scenario == "newer-update" || scenario == "unstamped" {
                XCTAssertEqual(engine.summary?.currentValue, money(50), scenario)
                XCTAssertEqual(engine.summary?.isAuthoritative, true, scenario)
            } else if scenario != "wrong-currency" {
                XCTAssertEqual(engine.summary?.currentValue, .zero, scenario)
                XCTAssertNotEqual(engine.summary?.isAuthoritative, true, scenario)
                XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PortfolioDailyClose>()), 0, scenario)
            }
        }
    }

    func testExpiredSyncedLifecycleFirstLearnedAfterAnOlderPositiveDoesNotBackdateKnowledge() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("late-synced-lifecycle-\(UUID()).store")
        let container = try open(url)
        let key = try seed(container, syncedOnly: true)
        let context = ModelContext(container)
        let originalReceipt = epoch.addingTimeInterval(3600)
        context.insert(PriceObservation(instrumentKey: key, kind: .marketUpdate, amount: money(50),
            source: .justTCG, sourceVariantID: "eligibility-slab", marketVariantID: "eligibility-slab",
            effectiveAt: epoch, receivedAt: originalReceipt, isSourceStamped: true))
        let record = try XCTUnwrap(PriceStore(context: context).record(forKey: key))
        let remoteCheck = epoch.addingTimeInterval(86400)
        record.fetchedAt = remoteCheck
        record.lastCheckedAt = remoteCheck
        record.lastSuccessfulCheckAt = remoteCheck
        record.exactGradedQuoteEvidence = .init(variantID: "eligibility-slab",
            lifecycle: .init(status: "current", lastPrice: 50, lastSaleAt: epoch,
                priceExpiresAt: epoch.addingTimeInterval(2 * 86400)), checkedAt: remoteCheck, sourceUpdatedAt: epoch)
        try context.save()
        let learnedAfter = Date.now
        let engine = await recompute(try open(url))
        XCTAssertEqual(engine.summary?.currentValue, .zero)
        XCTAssertEqual(engine.summary?.isAuthoritative, true)
        let fresh = ModelContext(try open(url))
        let withdrawal = try XCTUnwrap(PriceObservationLog(context: fresh).observations(instrumentKey: key)
            .first { $0.kind == .eligibilityExpiry })
        XCTAssertGreaterThanOrEqual(withdrawal.receivedAt, learnedAfter)
        XCTAssertEqual(withdrawal.effectiveAt, withdrawal.receivedAt)
        let past = PortfolioReplaySnapshotBuilder.compute(context: fresh, epoch: epoch,
            through: epoch.addingTimeInterval(3 * 86400), timeZone: zone)
        XCTAssertEqual(past.replay.live?.attribution.currentValue, money(50))
    }

    func testUnchangedSyncedQuoteLearnsRevisedDeadlineWithoutChangingPriceReceipt() async throws {
        for sourceStamped in [true, false] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("revised-synced-deadline-\(UUID()).store")
            var container: ModelContainer? = try open(url)
            let key = try seed(try XCTUnwrap(container), syncedOnly: true, sourceStamped: sourceStamped)
            let receipt = epoch.addingTimeInterval(86400 + 3600)
            let revisedReceipt = receipt.addingTimeInterval(3600)
            let revisedDeadline = epoch.addingTimeInterval(3 * 86400 + 3600)
            try learnSyncedQuote(try XCTUnwrap(container), key: key, at: receipt, sourceStamped: sourceStamped)
            do {
                let context = ModelContext(try XCTUnwrap(container))
                let record = try XCTUnwrap(PriceStore(context: context).record(forKey: key))
                let remoteRecheck = epoch.addingTimeInterval(3600)
                XCTAssertLessThan(remoteRecheck, receipt)
                _ = record.apply(.init(unitMarketPriceUSD: 50, currencyCode: "USD", source: .justTCG,
                    sourceVariantID: "eligibility-slab", sourceUpdatedAt: sourceStamped ? epoch.addingTimeInterval(1800) : nil,
                    fetchedAt: remoteRecheck))
                record.exactGradedQuoteEvidence = .init(variantID: "eligibility-slab",
                    lifecycle: .init(status: "current", lastPrice: 50, lastSaleAt: epoch, priceExpiresAt: revisedDeadline),
                    checkedAt: remoteRecheck, sourceUpdatedAt: record.sourceUpdatedAt)
                try context.save()
                let log = PriceObservationLog(context: context)
                XCTAssertEqual(log.backfillFromRecords(receivedAt: revisedReceipt), 0,
                    "An unchanged quote updates deadline knowledge without adding a price transition")
                XCTAssertEqual(log.backfillFromRecords(receivedAt: revisedReceipt.addingTimeInterval(1)), 0)
                let observations = log.observations(instrumentKey: key)
                XCTAssertEqual(observations.count, 1)
                XCTAssertEqual(observations.first?.receivedAt, receipt)
                XCTAssertEqual(observations.first?.effectiveAt, sourceStamped ? epoch : receipt)
            }
            container = nil
            let reopened = try open(url)
            let engine = await recompute(reopened)
            XCTAssertEqual(engine.summary?.currentValue, .zero)
            XCTAssertEqual(engine.summary?.isAuthoritative, true)
            XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
            let context = ModelContext(reopened)
            let observations = PriceObservationLog(context: context).observations(instrumentKey: key)
            XCTAssertEqual(observations.count, 2)
            let withdrawal = try XCTUnwrap(observations.first { $0.kind == .eligibilityExpiry })
            XCTAssertEqual(withdrawal.receivedAt, revisedDeadline)
            XCTAssertEqual(withdrawal.effectiveAt, revisedReceipt)
            let oldDeadline = epoch.addingTimeInterval(2 * 86400 + 3600)
            let history = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
                through: oldDeadline.addingTimeInterval(1), timeZone: zone)
            XCTAssertEqual(history.replay.live?.attribution.currentValue, money(50))
            XCTAssertEqual(history.valuation.value, money(50))
        }
    }

    func testSyncedReplacementPreservesKnownExpiryBeforeRecordingRecovery() async throws {
        for sourceStamped in [true, false] {
            for recoveryAmount in [50.0, 60.0] {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("synced-replacement-\(UUID()).store")
                var container: ModelContainer? = try open(url)
                let key = try seed(try XCTUnwrap(container), syncedOnly: true, sourceStamped: sourceStamped)
                let receipt = epoch.addingTimeInterval(86400 + 3600)
                let deadline = epoch.addingTimeInterval(2 * 86400 + 3600)
                let recovery = epoch.addingTimeInterval(3 * 86400 + 3600)
                try learnSyncedQuote(try XCTUnwrap(container), key: key, at: receipt, sourceStamped: sourceStamped)
                do {
                    let context = ModelContext(try XCTUnwrap(container))
                    let record = try XCTUnwrap(PriceStore(context: context).record(forKey: key))
                    // CloudKit replaces only the synced mutable record. The
                    // local receipt is all that remains of the known deadline.
                    let remoteRecheck = epoch.addingTimeInterval(3600)
                    _ = record.apply(.init(unitMarketPriceUSD: recoveryAmount, currencyCode: "USD", source: .justTCG,
                        sourceVariantID: "eligibility-slab", sourceUpdatedAt: sourceStamped ? epoch.addingTimeInterval(1800) : nil,
                        fetchedAt: remoteRecheck))
                    record.exactGradedQuoteEvidence = .init(variantID: "eligibility-slab",
                        lifecycle: .init(status: "current", lastPrice: recoveryAmount, lastSaleAt: epoch,
                            priceExpiresAt: epoch.addingTimeInterval(10 * 86400)),
                        checkedAt: remoteRecheck, sourceUpdatedAt: record.sourceUpdatedAt)
                    try context.save()
                    let result = PriceObservationLog(context: context).reconcileForComputation(learnedAt: recovery)
                    XCTAssertTrue(result.succeeded)
                }
                container = nil
                for _ in 0..<2 {
                    let reopened = try open(url)
                    let engine = await recompute(reopened)
                    XCTAssertEqual(engine.summary?.currentValue, money(recoveryAmount))
                    XCTAssertEqual(engine.summary?.isAuthoritative, true)
                    XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
                    let context = ModelContext(reopened)
                    let observations = PriceObservationLog(context: context).observations(instrumentKey: key)
                    XCTAssertEqual(observations.map(\.receivedAt), [receipt, deadline, recovery])
                    XCTAssertEqual(observations.map(\.amount), [money(50), nil, money(recoveryAmount)])
                    XCTAssertEqual(observations.first { $0.kind == .eligibilityExpiry }?.effectiveAt, receipt)
                    let interval = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
                        through: recovery.addingTimeInterval(-1), timeZone: zone)
                    XCTAssertEqual(interval.replay.live?.attribution.currentValue, .zero)
                    XCTAssertEqual(interval.valuation.value, .zero)
                    let close = try XCTUnwrap(context.fetch(FetchDescriptor<PortfolioDailyClose>())
                        .first { $0.date == epoch.addingTimeInterval(3 * 86400) })
                    XCTAssertEqual(close.pricingAdjustment, money(recoveryAmount))
                    XCTAssertEqual(close.marketContribution, .zero)
                }
            }
        }
    }

    func testSyncedCurrencyReplacementPreservesKnownExpiryAndItsLocalNativeCurrencyTransition() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("synced-currency-replacement-\(UUID()).store")
        let container = try open(url)
        let key = try seed(container, syncedOnly: true)
        let receipt = epoch.addingTimeInterval(86400 + 3600)
        let deadline = epoch.addingTimeInterval(2 * 86400 + 3600)
        let replacementReceipt = epoch.addingTimeInterval(3 * 86400 + 3600)
        try learnSyncedQuote(container, key: key, at: receipt)
        let context = ModelContext(container)
        let record = try XCTUnwrap(PriceStore(context: context).record(forKey: key))
        let remoteCheck = epoch.addingTimeInterval(3600)
        _ = record.apply(.init(unitMarketPriceUSD: 50, currencyCode: "EUR", source: .justTCG,
            sourceVariantID: "eligibility-slab", sourceUpdatedAt: epoch.addingTimeInterval(1800), fetchedAt: remoteCheck))
        record.exactGradedQuoteEvidence = .init(variantID: "eligibility-slab",
            lifecycle: .init(status: "current", lastPrice: 50, lastSaleAt: epoch,
                priceExpiresAt: epoch.addingTimeInterval(10 * 86400)), checkedAt: remoteCheck,
            sourceUpdatedAt: record.sourceUpdatedAt)
        try context.save()
        XCTAssertTrue(PriceObservationLog(context: context).reconcileForComputation(learnedAt: replacementReceipt).succeeded)
        let reopened = try open(url)
        let engine = await recompute(reopened)
        XCTAssertEqual(engine.summary?.currentValue, .zero)
        XCTAssertEqual(engine.summary?.isAuthoritative, true)
        XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
        let fresh = ModelContext(reopened)
        let observations = PriceObservationLog(context: fresh).observations(instrumentKey: key)
        XCTAssertEqual(observations.map(\.receivedAt), [receipt, deadline, replacementReceipt])
        XCTAssertEqual(observations.map(\.currencyCode), ["USD", "USD", "EUR"])
        XCTAssertEqual(observations.map(\.amount), [money(50), nil, money(50)])
        let interval = PortfolioReplaySnapshotBuilder.compute(context: fresh, epoch: epoch,
            through: replacementReceipt.addingTimeInterval(-1), timeZone: zone)
        XCTAssertEqual(interval.replay.live?.attribution.currentValue, .zero)
        XCTAssertEqual(interval.valuation.value, .zero)
        let close = try XCTUnwrap(fresh.fetch(FetchDescriptor<PortfolioDailyClose>())
            .first { $0.date == epoch.addingTimeInterval(2 * 86400) })
        XCTAssertEqual(close.pricingAdjustment, money(-50))
        XCTAssertEqual(close.marketContribution, .zero)
    }

    func testMissingSyncedLifecycleCannotRecoverTheSameExpiredProviderQuote() async throws {
        for hasNewerProviderUpdate in [false, true] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("missing-synced-lifecycle-\(UUID()).store")
            let container = try open(url)
            let key = try seed(container, syncedOnly: true)
            let receipt = epoch.addingTimeInterval(86400 + 3600)
            let deadline = epoch.addingTimeInterval(2 * 86400 + 3600)
            let recovery = epoch.addingTimeInterval(3 * 86400 + 3600)
            try learnSyncedQuote(container, key: key, at: receipt)
            let context = ModelContext(container)
            let record = try XCTUnwrap(PriceStore(context: context).record(forKey: key))
            _ = record.apply(.init(unitMarketPriceUSD: 50, currencyCode: "USD", source: .justTCG,
                sourceVariantID: "eligibility-slab",
                sourceUpdatedAt: hasNewerProviderUpdate ? epoch.addingTimeInterval(1800) : epoch,
                fetchedAt: recovery.addingTimeInterval(-1)))
            XCTAssertNil(record.exactGradedQuoteEvidence)
            try context.save()
            XCTAssertTrue(PriceObservationLog(context: context).reconcileForComputation(learnedAt: recovery).succeeded)
            for _ in 0..<2 {
                let reopened = try open(url)
                let engine = await recompute(reopened)
                XCTAssertEqual(engine.summary?.currentValue, hasNewerProviderUpdate ? money(50) : .zero)
                XCTAssertEqual(engine.summary?.isAuthoritative, true)
                XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
                let fresh = ModelContext(reopened)
                let observations = PriceObservationLog(context: fresh).observations(instrumentKey: key)
                XCTAssertEqual(observations.count, hasNewerProviderUpdate ? 3 : 2)
                XCTAssertEqual(observations.first { $0.kind == .eligibilityExpiry }?.receivedAt, deadline)
                let interval = PortfolioReplaySnapshotBuilder.compute(context: fresh, epoch: epoch,
                    through: recovery.addingTimeInterval(-1), timeZone: zone)
                XCTAssertEqual(interval.replay.live?.attribution.currentValue, .zero)
                XCTAssertEqual(interval.valuation.value, .zero)
            }
        }
    }

    func testFailedUnchangedDeadlineReceiptSaveDoesNotPublishEarlierKnowledge() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("synced-receipt-save-failure-\(UUID()).store")
        var container: ModelContainer? = try open(url)
        let key = try seed(try XCTUnwrap(container), syncedOnly: true)
        let receipt = epoch.addingTimeInterval(86400 + 3600)
        let failedReceipt = receipt.addingTimeInterval(3600)
        let savedReceipt = failedReceipt.addingTimeInterval(3600)
        let deadline = epoch.addingTimeInterval(3 * 86400 + 3600)
        try learnSyncedQuote(try XCTUnwrap(container), key: key, at: receipt)
        do {
            let context = ModelContext(try XCTUnwrap(container))
            let record = try XCTUnwrap(PriceStore(context: context).record(forKey: key))
            let remoteRecheck = epoch.addingTimeInterval(3600)
            record.fetchedAt = remoteRecheck
            record.lastCheckedAt = remoteRecheck
            record.lastSuccessfulCheckAt = remoteRecheck
            record.exactGradedQuoteEvidence = .init(variantID: "eligibility-slab",
                lifecycle: .init(status: "current", lastPrice: 50, lastSaleAt: epoch, priceExpiresAt: deadline),
                checkedAt: remoteRecheck, sourceUpdatedAt: epoch)
            try context.save()
            enum SaveFailure: Error { case injected }
            let failed = PriceObservationLog(context: context, reconciliationSave: { throw SaveFailure.injected })
                .reconcileForComputation(learnedAt: failedReceipt)
            XCTAssertFalse(failed.succeeded)
            XCTAssertTrue(failed.observations.isEmpty)
        }
        container = nil
        do {
            let reopened = try open(url)
            let result = PriceObservationLog(context: ModelContext(reopened)).reconcileForComputation(learnedAt: savedReceipt)
            XCTAssertTrue(result.succeeded)
            XCTAssertEqual(result.observations.count, 1)
        }
        let reopened = try open(url)
        let engine = await recompute(reopened)
        XCTAssertEqual(engine.summary?.isAuthoritative, true)
        let observations = PriceObservationLog(context: ModelContext(reopened)).observations(instrumentKey: key)
        XCTAssertEqual(observations.count, 2)
        XCTAssertEqual(observations.first { $0.kind == .eligibilityExpiry }?.receivedAt, deadline)
        XCTAssertEqual(observations.first { $0.kind == .eligibilityExpiry }?.effectiveAt, savedReceipt)
    }

    func testMalformedOrUnsupportedUnstampedReceiptCannotBecomeNewerExactEvidence() async throws {
        for malformed in [true, false] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("invalid-synced-receipt-\(UUID()).store")
            let container = try open(url)
            let key = try seed(container, syncedOnly: true, sourceStamped: false)
            try learnSyncedQuote(container, key: key, at: epoch.addingTimeInterval(86400 + 3600), sourceStamped: false)
            let context = ModelContext(container)
            let observation = try XCTUnwrap(context.fetch(FetchDescriptor<PriceObservation>()).first)
            if malformed {
                observation.syncedGradedQuoteEvidenceJSON = "{invalid"
            } else {
                let data = Data(try XCTUnwrap(observation.syncedGradedQuoteEvidenceJSON).utf8)
                var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                payload["version"] = 2
                observation.syncedGradedQuoteEvidenceJSON = String(data: try JSONSerialization.data(withJSONObject: payload),
                    encoding: .utf8)
            }
            try context.save()
            let reopened = try open(url)
            let engine = await recompute(reopened)
            XCTAssertEqual(engine.summary?.currentValue, .zero)
            XCTAssertNotEqual(engine.summary?.isAuthoritative, true)
            let fresh = ModelContext(reopened)
            XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PriceObservation>()), 1,
                "Damaged receipt metadata cannot fabricate a historical expiry either")
            XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PortfolioDailyClose>()), 0)
        }
    }

    func testSyncedReceiptsCompareRemoteChecksInsteadOfLocalReceiptTimes() async throws {
        for (sourceStamped, recordIsNewer, staleAfterReceipt) in [
            (false, true, false), (false, false, false), (true, false, false),
            (false, false, true), (true, false, true)
        ] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("synced-receipt-order-\(UUID()).store")
            let container = try open(url)
            let key = try seed(container, syncedOnly: true, sourceStamped: sourceStamped)
            let receipt = epoch.addingTimeInterval(86400 + 3600)
            try learnSyncedQuote(container, key: key, at: receipt, sourceStamped: sourceStamped)
            let context = ModelContext(container)
            let record = try XCTUnwrap(PriceStore(context: context).record(forKey: key))
            let oldEvidence = try XCTUnwrap(record.exactGradedQuoteEvidence)
            let remoteRecheck = staleAfterReceipt ? receipt.addingTimeInterval(3600) : epoch.addingTimeInterval(3600)
            _ = record.apply(.init(unitMarketPriceUSD: 50, currencyCode: "USD", source: .justTCG,
                sourceVariantID: "eligibility-slab", sourceUpdatedAt: sourceStamped ? epoch : nil, fetchedAt: remoteRecheck))
            record.exactGradedQuoteEvidence = .init(variantID: "eligibility-slab",
                lifecycle: .init(status: "current", lastPrice: 50, lastSaleAt: epoch,
                    priceExpiresAt: epoch.addingTimeInterval((recordIsNewer ? 2 : 10) * 86400 + 7200)),
                checkedAt: remoteRecheck, sourceUpdatedAt: sourceStamped ? epoch : nil)
            try context.save()
            if !recordIsNewer {
                let result = PriceObservationLog(context: context).reconcileForComputation(
                    learnedAt: receipt.addingTimeInterval(7200))
                XCTAssertTrue(result.succeeded)
                // A stale synced record arrives after this device durably
                // learned the newer current lifecycle, with no value change.
                let staleCheck = staleAfterReceipt ? receipt.addingTimeInterval(1800) : epoch
                _ = record.apply(.init(unitMarketPriceUSD: 50, currencyCode: "USD", source: .justTCG,
                    sourceVariantID: "eligibility-slab", sourceUpdatedAt: sourceStamped ? epoch : nil, fetchedAt: staleCheck))
                record.exactGradedQuoteEvidence = .init(variantID: oldEvidence.variantID, lifecycle: oldEvidence.lifecycle,
                    checkedAt: staleCheck, sourceUpdatedAt: oldEvidence.sourceUpdatedAt)
                try context.save()
                let stale = PriceObservationLog(context: context).reconcileForComputation(
                    learnedAt: receipt.addingTimeInterval(10800))
                XCTAssertTrue(stale.succeeded)
                XCTAssertEqual(stale.observations.count, 1, "An equal-price stale lifecycle cannot replace a newer receipt")
            }
            let reopened = try open(url)
            let beforeReconciliation = ModelContext(reopened)
            let live = InventoryLedger.resolveValuation(
                observation: PriceObservationLog(context: beforeReconciliation).newestObservation(instrumentKey: key),
                record: PriceStore(context: beforeReconciliation).record(forKey: key))
            XCTAssertEqual(live.unitPrice, recordIsNewer ? nil : money(50))
            let engine = await recompute(reopened)
            XCTAssertEqual(engine.summary?.currentValue, recordIsNewer ? .zero : money(50))
            XCTAssertEqual(engine.summary?.isAuthoritative, true)
            XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
            let observations = PriceObservationLog(context: ModelContext(reopened)).observations(instrumentKey: key)
            XCTAssertEqual(observations.count, recordIsNewer ? 2 : 1)
            if recordIsNewer {
                XCTAssertEqual(observations.last?.receivedAt, epoch.addingTimeInterval(2 * 86400 + 3600))
                XCTAssertEqual(observations.last?.effectiveAt, receipt)
            }
        }
    }

    func testPassiveExpiryPublishesAnExplainedCloseAndSurvivesReopen() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eligibility-\(UUID()).store")
        var container: ModelContainer? = try open(url)
        let key = try seed(try XCTUnwrap(container))
        let engine = await recompute(try XCTUnwrap(container))
        XCTAssertEqual(engine.summary?.currentValue, .zero)
        XCTAssertEqual(engine.summary?.isAuthoritative, true)
        XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
        container = nil
        let reopened = try open(url)
        _ = await recompute(reopened)
        _ = await recompute(reopened)
        let context = ModelContext(reopened)
        let rows = try context.fetch(FetchDescriptor<PriceObservation>())
        XCTAssertEqual(rows.filter { $0.kind == .eligibilityExpiry }.count, 1)
        XCTAssertEqual(rows.count, 2, "No unchanged-price recovery on reconciliation")
        XCTAssertEqual(rows.first { $0.kind == .eligibilityExpiry }?.receivedAt,
                       epoch.addingTimeInterval(2 * 86400 + 3600))
        let closes = try context.fetch(FetchDescriptor<PortfolioDailyClose>())
        let expiryClose = try XCTUnwrap(closes.first { $0.date == epoch.addingTimeInterval(2 * 86400) })
        XCTAssertEqual(expiryClose.closeValue, .zero)
        XCTAssertEqual(expiryClose.pricingAdjustment, money(-50))
        XCTAssertEqual(expiryClose.marketContribution, .zero)
        let past = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
            through: epoch.addingTimeInterval(86400), timeZone: zone)
        XCTAssertEqual(past.valuation.value, money(50))
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).map(\.priceStorageKey), [key])
    }

    func testInactiveExpiryIsWrittenBeforeRecoveryAndRemainsInHistoricalReplay() async throws {
        for equalTime in [false, true] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("recovery-\(UUID()).store")
            var container: ModelContainer? = try open(url)
            let key = try seed(try XCTUnwrap(container))
            let recovery = equalTime ? epoch.addingTimeInterval(2 * 86400 + 3600) : Date.now
            do {
                let context = ModelContext(try XCTUnwrap(container))
                let row = try XCTUnwrap(context.fetch(FetchDescriptor<CollectedCard>()).first)
                _ = GradedVariantBinding.storeVariantQuote(
                    .init(id: "eligibility-slab", company: .psa, grade: .init(value: "10"),
                        marketPriceUSD: 60, updatedAt: recovery,
                        quoteLifecycle: .init(status: "current", lastPrice: 60, lastSaleAt: recovery,
                            priceExpiresAt: recovery.addingTimeInterval(10 * 86400))),
                    game: row.cardGame, printingID: row.priceStorageID, variantID: row.variantID,
                    treatmentIDs: [], store: PriceStore(context: context), at: recovery)
                try context.save()
            }
            container = nil
            let reopened = try open(url)
            let engine = await recompute(reopened)
            XCTAssertEqual(engine.summary?.currentValue, money(60))
            XCTAssertEqual(engine.summary?.isAuthoritative, true)
            XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
            let context = ModelContext(reopened)
            let observations = PriceObservationLog(context: context).observations(instrumentKey: key)
            XCTAssertEqual(observations.filter { $0.kind == .eligibilityExpiry }.count, 1)
            XCTAssertEqual(observations.count, 3)
            if !equalTime {
                let interval = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
                    through: epoch.addingTimeInterval(3 * 86400), timeZone: zone)
                XCTAssertEqual(interval.valuation.value, .zero)
                XCTAssertEqual(interval.replay.days.last?.closeValue, .zero)
            }
            _ = await recompute(reopened)
            XCTAssertEqual(try ModelContext(reopened).fetchCount(FetchDescriptor<PriceObservation>()), 3)
        }
    }

    func testRealLegacyPhysicalRulesPreserveHistoryAndImportedIdentity() async throws {
        for (id, variant) in [("swsh10.5-059", PhysicalVariant.reverse),
                               ("sv03.5-004", PhysicalVariant.pokemonFoilPattern("cosmos"))] {
            for alias in [false, true] {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("review-\(UUID()).store")
                let container = try open(url)
                let key = try seed(container, id: id, variant: variant, alias: alias)
                let original = try ModelContext(container).fetch(FetchDescriptor<CollectedCard>()).map {
                    [$0.collectionKey, $0.providerID, $0.variantID ?? ""]
                }
                let engine = await recompute(container)
                XCTAssertEqual(engine.summary?.currentValue, .zero)
                XCTAssertEqual(engine.summary?.isAuthoritative, true)
                XCTAssertEqual(engine.summary?.attribution?.pricingAdjustment, money(-50))
                XCTAssertEqual(engine.summary?.attribution?.market, .zero)
                XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
                let reopened = try open(url)
                _ = await recompute(reopened)
                let context = ModelContext(reopened)
                let past = PortfolioReplaySnapshotBuilder.compute(context: context, epoch: epoch,
                    through: epoch.addingTimeInterval(86400), timeZone: zone)
                XCTAssertEqual(past.valuation.value, money(50))
                XCTAssertEqual(try context.fetch(FetchDescriptor<PriceObservation>()).filter { $0.kind == .physicalReview }.count, 1)
                XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).map {
                    [$0.collectionKey, $0.providerID, $0.variantID ?? ""]
                }, original)
                XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).map(\.priceStorageKey), [key])
                let learned = try XCTUnwrap(context.fetch(FetchDescriptor<PriceObservation>())
                    .first { $0.kind == .physicalReview }?.receivedAt)
                let later = await recompute(reopened, at: learned.addingTimeInterval(86400))
                XCTAssertEqual(later.summary?.isAuthoritative, true)
                let closeContext = ModelContext(reopened)
                let reviewDay = PortfolioCalendar.day(containing: learned, in: zone)
                let reviewClose = try XCTUnwrap(closeContext.fetch(FetchDescriptor<PortfolioDailyClose>())
                    .first { $0.date == reviewDay })
                XCTAssertEqual(reviewClose.closeValue, .zero)
                XCTAssertEqual(reviewClose.pricingAdjustment, money(-50))
                XCTAssertEqual(reviewClose.marketContribution, .zero)
            }
        }
    }

    func testFirstExpiredEvidenceUsesReceiptTimeAndStaleQueuedRecoveryCannotEraseIt() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("first-expired-\(UUID()).store")
        let container = try open(url)
        let key = try seed(container)
        let context = ModelContext(container)
        let row = try XCTUnwrap(context.fetch(FetchDescriptor<CollectedCard>()).first)
        let record = try XCTUnwrap(PriceStore(context: context).record(forKey: key))
        record.exactGradedQuoteEvidence = nil // This device had not learned a deadline.
        PriceObservationLog(context: context).newestObservation(instrumentKey: key)?.syncedGradedQuoteEvidenceJSON = nil
        try context.save()
        let received = Date.now
        let queuedContext = ModelContext(container)
        let queued = PriceStore(context: queuedContext, checkpointsInFreshContext: true)
        let stale = GradedVariant(id: "eligibility-slab", company: .psa, grade: .init(value: "10"),
            marketPriceUSD: 99, updatedAt: epoch,
            quoteLifecycle: .init(status: "current", lastPrice: 99, lastSaleAt: epoch,
                priceExpiresAt: received.addingTimeInterval(86400)))
        _ = GradedVariantBinding.storeVariantQuote(stale, game: row.cardGame, printingID: row.priceStorageID,
            variantID: row.variantID, treatmentIDs: [], store: queued, at: received.addingTimeInterval(1))
        let expired = GradedVariant(id: "eligibility-slab", company: .psa, grade: .init(value: "10"),
            marketPriceUSD: nil, updatedAt: epoch.addingTimeInterval(3600),
            quoteLifecycle: .init(status: "expired", lastPrice: 50, lastSaleAt: epoch,
                priceExpiresAt: epoch.addingTimeInterval(86400)))
        _ = GradedVariantBinding.storeVariantQuote(expired, game: row.cardGame, printingID: row.priceStorageID,
            variantID: row.variantID, treatmentIDs: [], store: PriceStore(context: context), at: received)
        try context.save()
        XCTAssertTrue(queued.save())
        let engine = await recompute(container, at: received.addingTimeInterval(2))
        XCTAssertEqual(engine.summary?.currentValue, .zero)
        XCTAssertEqual(engine.summary?.isAuthoritative, true)
        XCTAssertEqual(engine.summary?.attribution?.market, .zero)
        XCTAssertEqual(engine.summary?.attribution?.pricingAdjustment, money(-50))
        XCTAssertEqual(engine.summary?.attribution?.unexplained, .zero)
        let reopened = try open(url)
        let fresh = ModelContext(reopened)
        let observations = PriceObservationLog(context: fresh).observations(instrumentKey: key)
        XCTAssertEqual(observations.count, 2)
        XCTAssertEqual(observations.last?.kind, .explicitInvalidation)
        XCTAssertEqual(observations.last?.receivedAt, received)
        XCTAssertEqual(PriceStore(context: fresh).record(forKey: key)?.exactGradedQuoteEvidence?.lifecycle, expired.quoteLifecycle)
        let beforeReceipt = PortfolioReplaySnapshotBuilder.compute(context: fresh, epoch: epoch,
            through: epoch.addingTimeInterval(2 * 86400), timeZone: zone)
        XCTAssertEqual(beforeReceipt.valuation.value, money(50), "An unknown deadline cannot rewrite earlier knowledge")
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
    }

    func testFailedEligibilitySaveCannotPublishAuthoritativeCloses() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("save-failure-\(UUID()).store")
        let container = try open(url)
        _ = try seed(container)
        let engine = await recompute(container, failSave: true)
        XCTAssertNotEqual(engine.summary?.isAuthoritative, true)
        let context = ModelContext(container)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PortfolioDailyClose>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceObservation>()), 1)
        let row = try XCTUnwrap(context.fetch(FetchDescriptor<CollectedCard>()).first)
        let queued = PriceStore(context: context, checkpointsInFreshContext: true)
        _ = GradedVariantBinding.storeVariantQuote(.init(id: "eligibility-slab", company: .psa,
            grade: .init(value: "10"), marketPriceUSD: 60, updatedAt: .now,
            quoteLifecycle: .init(status: "current", lastPrice: 60, lastSaleAt: .now,
                priceExpiresAt: .now.addingTimeInterval(86400))), game: row.cardGame,
            printingID: row.priceStorageID, variantID: row.variantID, treatmentIDs: [], store: queued, at: .now)
        let token = try CollectionWriteSerializer.beginExclusive()
        let checkpointSaved = queued.save()
        CollectionWriteSerializer.endExclusive(token)
        XCTAssertFalse(checkpointSaved)
        let recovered = await recompute(container)
        XCTAssertEqual(recovered.summary?.isAuthoritative, true)
        XCTAssertEqual(recovered.summary?.currentValue, .zero)
        XCTAssertEqual(PriceStore(context: ModelContext(container)).record(forKey: row.priceKey)?.unitMarketPriceUSD, 50)
    }

    func testUnknownStoredObservationKindFailsClosedWithoutChangingOwnership() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("unknown-kind-\(UUID()).store")
        let container = try open(url)
        let key = try seed(container)
        let context = ModelContext(container)
        let unsupported = PriceObservation(instrumentKey: key, kind: .marketUpdate, amount: money(999),
            source: .justTCG, sourceVariantID: "eligibility-slab", marketVariantID: "eligibility-slab",
            effectiveAt: .now, receivedAt: .now, isSourceStamped: false)
        unsupported.kindRaw = "future-unsupported-semantics"
        context.insert(unsupported)
        try context.save()
        let reopened = try open(url)
        let engine = await recompute(reopened)
        XCTAssertNotEqual(engine.summary?.isAuthoritative, true)
        let fresh = ModelContext(reopened)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<PortfolioDailyClose>()), 0)
        XCTAssertNil(PriceObservationLog(context: fresh).newestObservation(instrumentKey: key)?.effectiveUSDAmount)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<CollectedCard>()).map(\.quantity), [1])
    }
}

/// Container-backed reconciliation cases: local knowledge time, missed close
/// publication, CloudKit-style duplicate rows, invalidation, and explicit undo
/// semantics. These are the contracts most likely to pass pure accounting tests
/// while failing in a real store.
@MainActor
final class PortfolioReconciliationTests: XCTestCase {
    private var container: ModelContainer?

    func testExactObservationComparesItsUpdateClockIndependentlyOfLastSaleClock() {
        func clock(_ value: TimeInterval) -> Date { Date(timeIntervalSince1970: value) }
        let record = PriceRecord(key: "pokemon:justtcg:v2:independent-clocks:normal", game: .pokemon,
            printingID: "justtcg:v2:independent-clocks", variantID: "normal")
        record.sourceRaw = PriceSource.justTCG.rawValue
        record.sourceUpdatedAt = clock(20)
        record.invalidatedAt = clock(40)
        record.exactGradedQuoteEvidence = .init(variantID: "independent-clocks",
            lifecycle: .init(status: "expired", lastPrice: 40, lastSaleAt: clock(30), priceExpiresAt: clock(40)),
            checkedAt: clock(40), sourceUpdatedAt: clock(20))
        func observed(update: TimeInterval) -> PriceObservation {
            PriceObservation(instrumentKey: record.key, kind: .marketUpdate, amount: money(60), source: .justTCG,
                sourceVariantID: "independent-clocks", marketVariantID: "independent-clocks",
                effectiveAt: clock(update), receivedAt: clock(50), isSourceStamped: true)
        }
        XCTAssertEqual(InventoryLedger.resolveValuation(observation: observed(update: 25), record: record,
            at: clock(50)).unitPrice, money(60), "Price update 25 follows update 20; sale clock 30 is a different field")
        for stale in [19.0, 20.0] {
            XCTAssertNil(InventoryLedger.resolveValuation(observation: observed(update: stale), record: record,
                at: clock(50)).unitPrice)
        }
    }

    func testGradedExpiryUsesReplayCutoffForQuoteAndAliasSelection() throws {
        let fetched = Date(timeIntervalSince1970: 1_700_000_000)
        let expires = fetched.addingTimeInterval(100)
        let owned = card(key: "legacy-clock")
        owned.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        owned.variantID = "normal"
        owned.justTCGVariantID = "synthetic-clock"
        owned.justTCGAPIVersion = "v2"
        let primary = PriceRecord(key: owned.priceKey, game: .pokemon,
            printingID: owned.priceStorageID, variantID: "normal")
        _ = primary.apply(.init(unitMarketPriceUSD: 50, currencyCode: "USD", source: .justTCG,
            sourceVariantID: "synthetic-clock", sourceUpdatedAt: fetched, fetchedAt: fetched))
        primary.marketVariantID = "synthetic-clock"
        primary.exactGradedQuoteEvidence = .init(variantID: "synthetic-clock",
            lifecycle: .init(status: "current", lastPrice: nil, lastSaleAt: fetched, priceExpiresAt: expires),
            checkedAt: fetched, sourceUpdatedAt: fetched)
        let legacyKey = try XCTUnwrap(owned.legacyPriceKeys.first)
        let legacy = PriceRecord(key: legacyKey, game: .pokemon, printingID: owned.providerID, variantID: "normal")
        _ = legacy.apply(.init(unitMarketPriceUSD: 999, currencyCode: "USD", source: .importedCSV,
            sourceVariantID: "synthetic-import", sourceUpdatedAt: fetched, fetchedAt: fetched))
        let observation = PriceObservation(instrumentKey: primary.key, kind: .marketUpdate,
            amount: money(50), source: .justTCG, sourceVariantID: "synthetic-clock", marketVariantID: "synthetic-clock",
            effectiveAt: fetched, receivedAt: fetched, isSourceStamped: true)
        for rows in [[], [observation]] {
            let before = PortfolioReplaySnapshotBuilder.valuationIndex(observations: rows,
                records: [primary, legacy], asOf: expires.addingTimeInterval(-1))
            XCTAssertEqual(before.priceStorageKey(for: owned), primary.key)
            XCTAssertEqual(before.valuation(for: primary.key).unitPrice, money(50))
            let after = PortfolioReplaySnapshotBuilder.valuationIndex(observations: rows,
                records: [primary, legacy], asOf: expires)
            XCTAssertEqual(after.priceStorageKey(for: owned), primary.key, "Expired canonical evidence must block legacy resurrection")
            XCTAssertNil(after.valuation(for: primary.key).unitPrice)
            let current = PortfolioReplaySnapshotBuilder.valuationIndex(observations: rows, records: [primary, legacy])
            XCTAssertEqual(current.priceStorageKey(for: owned), primary.key)
            XCTAssertNil(current.valuation(for: primary.key).unitPrice)
        }
        XCTAssertNil(primary.effectiveUnitMarketPriceUSD)
        XCTAssertEqual(primary.effectiveUnitMarketPriceUSD(at: expires.addingTimeInterval(-1)), 50)
        XCTAssertEqual(PriceStore.record(for: owned, in: [primary.key: primary, legacy.key: legacy])?.key, primary.key)
    }

    func testExplicitGradedWithdrawalDoesNotRewriteEarlierKnowledgeCutoff() throws {
        let fetched = Date(timeIntervalSince1970: 1_700_000_000)
        let withdrawn = fetched.addingTimeInterval(100)
        let record = PriceRecord(key: "pokemon:justtcg:v2:withdrawn:normal", game: .pokemon,
            printingID: "justtcg:v2:withdrawn", variantID: "normal")
        _ = record.apply(.init(unitMarketPriceUSD: 50, currencyCode: "USD", source: .justTCG,
            sourceVariantID: "withdrawn", sourceUpdatedAt: fetched, fetchedAt: fetched))
        _ = record.invalidate(at: withdrawn)
        record.exactGradedQuoteEvidence = .init(variantID: "withdrawn",
            lifecycle: .init(status: "expired", lastPrice: 50, lastSaleAt: fetched, priceExpiresAt: nil),
            checkedAt: withdrawn, sourceUpdatedAt: fetched)
        let price = PriceObservation(instrumentKey: record.key, kind: .marketUpdate, amount: money(50),
            source: .justTCG, sourceVariantID: "withdrawn", marketVariantID: "withdrawn",
            effectiveAt: fetched, receivedAt: fetched, isSourceStamped: true)
        let invalidation = PriceObservation(instrumentKey: record.key, kind: .explicitInvalidation, amount: nil,
            source: .justTCG, sourceVariantID: "withdrawn", marketVariantID: "withdrawn",
            effectiveAt: withdrawn, receivedAt: withdrawn, isSourceStamped: false)
        let before = PortfolioReplaySnapshotBuilder.valuationIndex(observations: [price, invalidation],
            records: [record], asOf: withdrawn.addingTimeInterval(-1))
        XCTAssertEqual(before.valuation(for: record.key).unitPrice, money(50))
        let after = PortfolioReplaySnapshotBuilder.valuationIndex(observations: [price, invalidation],
            records: [record], asOf: withdrawn)
        XCTAssertNil(after.valuation(for: record.key).unitPrice)
    }

    func testNewerExactSaleObservationCanSupersedeExpiredMutableQuoteOnlyForItsIdentity() throws {
        let fetched = Date(timeIntervalSince1970: 1_700_000_000)
        let withdrawn = fetched.addingTimeInterval(100)
        let newer = withdrawn.addingTimeInterval(100)
        let record = PriceRecord(key: "pokemon:justtcg:v2:observation-race:normal", game: .pokemon,
            printingID: "justtcg:v2:observation-race", variantID: "normal")
        record.marketVariantID = "observation-race"
        record.invalidatedAt = withdrawn
        record.exactGradedQuoteEvidence = .init(variantID: "observation-race",
            lifecycle: .init(status: "expired", lastPrice: 40, lastSaleAt: fetched, priceExpiresAt: withdrawn),
            checkedAt: withdrawn, sourceUpdatedAt: fetched)
        func observation(received: Date? = nil, effective: Date? = nil, variant: String? = "observation-race",
                         sourceVariant: String? = "observation-race", currency: String = "USD",
                         source: PriceSource = .justTCG) -> PriceObservation {
            PriceObservation(instrumentKey: record.key, kind: .marketUpdate, amount: money(60), currencyCode: currency,
                source: source, sourceVariantID: sourceVariant, marketVariantID: variant,
                effectiveAt: effective ?? newer, receivedAt: received ?? newer, isSourceStamped: true)
        }
        let valid = observation()
        let current = InventoryLedger.resolveValuation(observation: valid, record: record, at: newer)
        XCTAssertEqual(current.unitPrice, money(60))
        let bulk = PortfolioReplaySnapshotBuilder.valuationIndex(observations: [valid], records: [record], asOf: newer)
        XCTAssertEqual(bulk.valuation(for: record.key).unitPrice, money(60))
        for rejected in [observation(received: withdrawn), observation(effective: fetched.addingTimeInterval(-1)),
                         observation(effective: fetched), observation(variant: "wrong-grade"),
                         observation(sourceVariant: "wrong-stamp"), observation(variant: nil),
                         observation(currency: "EUR"), observation(source: .tcgplayer)] {
            XCTAssertNil(InventoryLedger.resolveValuation(observation: rejected, record: record,
                at: newer).unitPrice)
        }
        XCTAssertNil(InventoryLedger.resolveValuation(observation: valid, record: record,
            at: newer.addingTimeInterval(-1)).unitPrice, "Future observations cannot revive an earlier cutoff")
    }

    /// Epoch establishment resolves each position's price key through the bulk
    /// valuation index rather than `InventoryLedger`, which costs two predicate
    /// fetches per candidate key per card. The point of that change was speed,
    /// but the thing that could silently break is *correctness*: the two
    /// resolvers must choose the same instrument, or the baseline opens valuing
    /// positions through a different price than the collection grid shows.
    ///
    /// A timing assertion was tried here and deliberately rejected — against an
    /// in-memory store the two implementations measure 2.6s and 3.0s for 1,500
    /// positions, so any bound that is not flaky also does not detect the
    /// regression. This pins the equivalence instead, which is deterministic
    /// and is the property that actually matters.
    func testEpochResolvesTheSamePriceKeyAsTheLedgerResolver() throws {
        let context = try makeContext()

        // A first-edition raw card reads through a legacy price key, so the two
        // resolvers have a real choice to disagree about rather than a single
        // candidate. One position holds its value on the legacy key only, one
        // on the canonical key, and one has no price at all.
        let legacyOnly = card(key: "legacy-only")
        legacyOnly.variantID = PhysicalVariant.firstEdition.id
        legacyOnly.variantLabel = PhysicalVariant.firstEdition.label
        let canonical = card(key: "canonical")
        let unpriced = card(key: "unpriced")
        unpriced.variantID = PhysicalVariant.firstEdition.id
        unpriced.variantLabel = PhysicalVariant.firstEdition.label
        for row in [legacyOnly, canonical, unpriced] { context.insert(row) }

        for (row, key) in [
            (legacyOnly, legacyOnly.legacyPriceKeys.first),
            (canonical, canonical.priceKey)
        ] {
            guard let key else { continue }
            let record = PriceRecord(
                key: key,
                game: row.cardGame,
                printingID: row.priceStorageID,
                variantID: row.variantID
            )
            _ = record.apply(
                NormalizedPrice(
                    unitMarketPriceUSD: 4.25,
                    currencyCode: "USD",
                    source: .tcgplayer,
                    sourceVariantID: key,
                    sourceUpdatedAt: nil,
                    fetchedAt: Date(timeIntervalSince1970: 100)
                )
            )
            context.insert(record)
        }
        try context.save()

        let ledger = InventoryLedger(context: context)
        let cards = try context.fetch(FetchDescriptor<CollectedCard>())
        let valuations = PortfolioReplaySnapshotBuilder.valuationIndex(
            observations: try context.fetch(FetchDescriptor<PriceObservation>()),
            records: try context.fetch(FetchDescriptor<PriceRecord>())
        )

        // The equivalence the refactor rests on, asserted directly.
        for row in cards {
            XCTAssertEqual(
                valuations.priceStorageKey(for: row),
                ledger.priceStorageKey(for: row),
                "Bulk and scalar resolvers disagree for \(row.collectionKey)"
            )
        }
        // Not vacuous: the legacy read-through really is in play here.
        XCTAssertEqual(
            valuations.priceStorageKey(for: legacyOnly),
            legacyOnly.legacyPriceKeys.first
        )
        XCTAssertNotEqual(
            valuations.priceStorageKey(for: legacyOnly),
            legacyOnly.priceKey
        )

        let defaults = UserDefaults(suiteName: "PortfolioEpochTests.\(UUID().uuidString)")!
        defer { defaults.removePersistentDomain(forName: defaults.description) }
        try PortfolioEpoch.establishIfNeeded(
            context: context,
            defaults: defaults,
            isCloudSyncing: false
        )

        // And the baseline events carry that same instrument, so the books open
        // valuing each position through the price the collection displays.
        let events = ledger.allEvents()
        XCTAssertEqual(events.count, cards.count)
        for event in events {
            guard let row = cards.first(where: { $0.collectionKey == event.collectionKey }) else {
                XCTFail("Baseline event for an unknown position \(event.collectionKey)")
                continue
            }
            XCTAssertEqual(event.kind, .initialBalance)
            XCTAssertEqual(event.priceStorageKey, ledger.priceStorageKey(for: row))
        }
        XCTAssertEqual(
            events.first { $0.collectionKey == "unpriced" }?.unitPrice,
            nil
        )
    }

    /// Holding detail resolves a position's instrument the way the grid does,
    /// not the way the ledger does.
    ///
    /// `PortfolioOwnedCardDestination` used to project through
    /// `InventoryLedger.priceStorageKey(for:)`, which costs two to four
    /// predicate fetches per candidate key per position from inside `body`.
    /// Moving it to `PriceStore.priceStorageKey(for:in:)` was a performance
    /// change, but it is not a semantically neutral one: the ledger's rule can
    /// see an invalidation that exists only in the observation log, and the
    /// record-only rule cannot. This pins the choice that was made — detail and
    /// grid agree, and the price shown is the price of the instrument the
    /// position is attributed to — and pins it on the one input where the two
    /// rules genuinely disagree, so it cannot pass vacuously.
    func testHoldingDetailResolvesTheSameInstrumentAsTheGrid() throws {
        let context = try makeContext()

        // A first-edition raw card reads through a legacy price key, so there
        // is a real choice between two candidates.
        let row = card(key: "observation-invalidated")
        row.variantID = PhysicalVariant.firstEdition.id
        row.variantLabel = PhysicalVariant.firstEdition.label
        context.insert(row)

        let canonicalKey = row.priceKey
        guard let legacyKey = row.legacyPriceKeys.first else {
            return XCTFail("fixture needs a legacy read-through key")
        }

        // The canonical key holds a placeholder with no value; the legacy key
        // holds the only real price. Neither record is invalidated — the
        // withdrawal exists solely as an observation, which is the one shape
        // the two resolvers answer differently.
        for (key, priced) in [(canonicalKey, false), (legacyKey, true)] {
            let record = PriceRecord(
                key: key,
                game: row.cardGame,
                printingID: row.priceStorageID,
                variantID: row.variantID
            )
            if priced {
                _ = record.apply(
                    NormalizedPrice(
                        unitMarketPriceUSD: 4.25,
                        currencyCode: "USD",
                        source: .tcgplayer,
                        sourceVariantID: key,
                        sourceUpdatedAt: nil,
                        fetchedAt: Date(timeIntervalSince1970: 100)
                    )
                )
            }
            context.insert(record)
        }
        context.insert(
            PriceObservation(
                instrumentKey: canonicalKey,
                kind: .explicitInvalidation,
                amount: nil,
                source: .tcgplayer,
                sourceVariantID: nil,
                marketVariantID: nil,
                effectiveAt: Date(timeIntervalSince1970: 200),
                receivedAt: Date(timeIntervalSince1970: 200),
                isSourceStamped: false
            )
        )
        try context.save()

        let recordsByKey = Dictionary(
            try context.fetch(FetchDescriptor<PriceRecord>()).map { ($0.key, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Not vacuous: the ledger really does answer differently here.
        XCTAssertEqual(
            InventoryLedger(context: context).priceStorageKey(for: row),
            canonicalKey,
            "the ledger honours an observation-only invalidation"
        )
        XCTAssertEqual(
            PriceStore.priceStorageKey(for: row, in: recordsByKey),
            legacyKey,
            "the record-only rule cannot see it, and falls through to the priced key"
        )

        let valuations = PortfolioReplaySnapshotBuilder.valuationIndex(
            observations: try context.fetch(FetchDescriptor<PriceObservation>()),
            records: try context.fetch(FetchDescriptor<PriceRecord>())
        )
        XCTAssertEqual(
            valuations.priceStorageKey(for: row),
            legacyKey,
            "portfolio attribution must use the same record-backed instrument as the grid"
        )

        // The property the change rests on: the instrument holding detail
        // attributes the position to is the instrument whose price it shows,
        // and both match what the grid computes from the same records.
        let detailInstrument = LogicalCollection
            .project(cards: [row]) { PriceStore.priceStorageKey(for: $0, in: recordsByKey) }
            .byKey[row.collectionKey]?
            .priceStorageKey
        XCTAssertEqual(detailInstrument, legacyKey)
        XCTAssertEqual(PriceStore.record(for: row, in: recordsByKey)?.key, detailInstrument)
    }

    // MARK: - Coverage retention (R1)

    private func replayDay(
        _ day: Date,
        closeValue: Double,
        coverage: PortfolioCoverage,
        carriedForwardValue: Money = .zero
    ) -> PortfolioReplayDay {
        PortfolioReplayDay(
            displayDay: day,
            boundary: day.addingTimeInterval(86_400),
            closeValue: money(closeValue),
            market: .zero,
            added: .zero,
            removed: .zero,
            corrections: .zero,
            newlyAddedValue: .zero,
            pricingAdjustment: .zero,
            performanceFactor: nil,
            pricedPositionCount: 1,
            excludedQuantity: 0,
            coverage: coverage,
            carriedForwardValue: carriedForwardValue,
            contributions: [:],
            movementDetails: [:],
            hasEligibleMarketMovement: false
        )
    }

    /// Coverage for a day whose `PriceCheckDay` rows have been pruned comes
    /// from the close already published, not from a recompute that would see
    /// no checks and report the whole holding as carried forward.
    ///
    /// The contract this pins is the one the retention window trades away, so
    /// it is asserted in the two halves that matter separately: a pruned day
    /// must not be revised at all merely because its evidence is gone, and a
    /// pruned day that a late event genuinely does revise must keep its
    /// original coverage counts while its value changes.
    func testPrunedDaysKeepPublishedCoverage() throws {
        let context = try makeContext()
        let zone = TimeZone(identifier: "America/Chicago") ?? .current
        let old = PortfolioCalendar.day(
            containing: Date(timeIntervalSince1970: 1_700_000_000),
            in: zone
        )
        let recent = PortfolioCalendar.day(
            containing: old.addingTimeInterval(500 * 86_400),
            in: zone
        )
        let windowStart = PortfolioCalendar.day(
            containing: old.addingTimeInterval(400 * 86_400),
            in: zone
        )
        let measured = PortfolioCoverage(refreshed: 3, carriedForward: 1, state: .partial)
        // What a recompute produces once the rows behind it are gone.
        let pruned = PortfolioCoverage(refreshed: 0, carriedForward: 4, state: .unknown)

        // Published while the evidence still existed.
        _ = PortfolioEngine.publish(
            [
                replayDay(
                    old,
                    closeValue: 10,
                    coverage: measured,
                    carriedForwardValue: money(2)
                ),
                replayDay(recent, closeValue: 20, coverage: measured)
            ],
            timeZone: zone,
            context: context
        )
        try context.save()

        // The rows are pruned; the replay now derives nothing for the old day.
        _ = PortfolioEngine.publish(
            [
                replayDay(
                    old,
                    closeValue: 10,
                    coverage: pruned,
                    carriedForwardValue: money(9)
                ),
                replayDay(recent, closeValue: 20, coverage: measured)
            ],
            timeZone: zone,
            coverageWindowStart: windowStart,
            context: context
        )
        try context.save()

        let afterPrune = try PortfolioEngine.allCloses(in: context)
        XCTAssertEqual(afterPrune.count, 2, "a pruned day must not be revised for lost evidence")
        let oldClose = try XCTUnwrap(afterPrune.first { $0.date == old })
        XCTAssertEqual(oldClose.revision, 1)
        XCTAssertEqual(oldClose.refreshedInstrumentCount, 3)
        XCTAssertEqual(oldClose.carriedForwardInstrumentCount, 1)
        XCTAssertEqual(oldClose.coverageState, .partial)
        XCTAssertEqual(oldClose.carriedForwardValue, money(2))

        // A late inventory event genuinely revises the same pruned day.
        _ = PortfolioEngine.publish(
            [
                replayDay(
                    old,
                    closeValue: 12,
                    coverage: pruned,
                    carriedForwardValue: money(9)
                ),
                replayDay(recent, closeValue: 20, coverage: measured)
            ],
            timeZone: zone,
            coverageWindowStart: windowStart,
            context: context
        )
        try context.save()

        let revised = try XCTUnwrap(
            try PortfolioEngine.allCloses(in: context)
                .filter { $0.date == old }
                .max { $0.revision < $1.revision }
        )
        XCTAssertEqual(revised.revision, 2)
        XCTAssertEqual(revised.closeValue, money(12), "value still replays from events")
        XCTAssertEqual(revised.refreshedInstrumentCount, 3, "coverage is carried, not recomputed")
        XCTAssertEqual(revised.carriedForwardInstrumentCount, 1)
        XCTAssertEqual(revised.carriedForwardValue, money(2))

        // Inside the window nothing is carried: a real coverage change is a
        // real revision.
        _ = PortfolioEngine.publish(
            [
                replayDay(old, closeValue: 12, coverage: pruned),
                replayDay(
                    recent,
                    closeValue: 20,
                    coverage: PortfolioCoverage(refreshed: 4, carriedForward: 0, state: .complete)
                )
            ],
            timeZone: zone,
            coverageWindowStart: windowStart,
            context: context
        )
        try context.save()

        let recentClose = try XCTUnwrap(
            try PortfolioEngine.allCloses(in: context)
                .filter { $0.date == recent }
                .max { $0.revision < $1.revision }
        )
        XCTAssertEqual(recentClose.revision, 2)
        XCTAssertEqual(recentClose.refreshedInstrumentCount, 4)
        XCTAssertEqual(recentClose.coverageState, .complete)
    }

    /// The window bounds the read without changing what an unaged store sees.
    func testCoverageWindowOnlyConstrainsHistoryOlderThanTheWindow() throws {
        let context = try makeContext()
        let zone = TimeZone(identifier: "America/Chicago") ?? .current
        let today = PortfolioCalendar.day(containing: .now, in: zone)
        let youngEpoch = PortfolioCalendar.day(
            containing: today.addingTimeInterval(-30 * 86_400),
            in: zone
        )
        context.insert(
            PriceCheckDay(
                instrumentKey: "instrument",
                portfolioDay: youngEpoch,
                lastSuccessfulCheckAt: youngEpoch,
                source: .tcgplayer
            )
        )
        try context.save()

        let index = PortfolioReplaySnapshotBuilder.coverageIndex(
            context: context,
            from: youngEpoch,
            through: today,
            timeZone: zone
        )
        XCTAssertNil(
            index.windowStart,
            "a store younger than the window is answered in full, so nothing is carried"
        )
        XCTAssertTrue(index.covers(youngEpoch))
        XCTAssertEqual(index.checkedInstruments(on: youngEpoch), ["instrument"])
    }

    func testCoverageReadStartsNearNewestPublishedClose() throws {
        let context = try makeContext()
        let zone = TimeZone(secondsFromGMT: 0)!
        let today = PortfolioCalendar.day(containing: .now, in: zone)
        let epoch = today.addingTimeInterval(-60 * 86_400)
        for daysAgo in 0...60 {
            let day = today.addingTimeInterval(-Double(daysAgo) * 86_400)
            context.insert(PriceCheckDay(instrumentKey: "instrument", portfolioDay: day,
                lastSuccessfulCheckAt: day, source: .tcgplayer))
        }
        let yesterday = today.addingTimeInterval(-86_400)
        _ = PortfolioEngine.publish(
            [replayDay(yesterday, closeValue: 5,
                coverage: PortfolioCoverage(refreshed: 1, carriedForward: 0, state: .complete))],
            timeZone: zone,
            context: context
        )
        try context.save()

        let index = PortfolioReplaySnapshotBuilder.coverageIndex(
            context: context, from: epoch, through: .now, timeZone: zone
        )
        XCTAssertEqual(index.windowStart, yesterday.addingTimeInterval(-7 * 86_400))
        XCTAssertTrue(index.checkedInstruments(on: today.addingTimeInterval(-30 * 86_400)).isEmpty)
        XCTAssertEqual(index.checkedInstruments(on: today.addingTimeInterval(-2 * 86_400)), ["instrument"])
        XCTAssertEqual(index.checkedInstruments(on: today), ["instrument"])
    }

    func testBackdatedEditRecomputesCoverageForAlreadyPublishedDays() throws {
        let context = try makeContext()
        let now = Date.now
        let zone = TimeZone(secondsFromGMT: 0)!
        let today = PortfolioCalendar.day(containing: now, in: zone)
        let epoch = today.addingTimeInterval(-60 * 86_400)
        let row = card(key: "backdated")
        for daysAgo in 0...60 {
            let day = today.addingTimeInterval(-Double(daysAgo) * 86_400)
            context.insert(PriceCheckDay(instrumentKey: row.priceKey, portfolioDay: day,
                lastSuccessfulCheckAt: day, source: .tcgplayer))
        }
        _ = PortfolioEngine.publish(
            (1...60).map { daysAgo in
                replayDay(today.addingTimeInterval(-Double(daysAgo) * 86_400), closeValue: 0,
                    coverage: PortfolioCoverage(refreshed: 0, carriedForward: 0, state: .complete))
            },
            timeZone: zone,
            context: context
        )
        for close in try PortfolioEngine.allCloses(in: context) {
            close.computedAt = now.addingTimeInterval(-3_600)
        }
        try context.save()

        let editedDay = today.addingTimeInterval(-30 * 86_400)
        context.insert(row)
        context.insert(InventoryEvent(operationID: UUID(), leg: nil, kind: .acquire, source: .scan,
            collectionKey: row.collectionKey, priceStorageKey: row.priceKey, deltaQuantity: 1,
            occurredAt: editedDay, recordedAt: now, valuation: .unpriced))
        try context.save()

        let computation = PortfolioReplaySnapshotBuilder.compute(
            context: context, epoch: epoch, through: now, timeZone: zone
        )
        XCTAssertLessThanOrEqual(try XCTUnwrap(computation.coverage.windowStart), editedDay)
        XCTAssertEqual(computation.coverage.checkedInstruments(on: editedDay), [row.priceKey])
    }

    // MARK: - Slice 1 baseline

    /// Measures the two whole-table reads the remediation plan's gated slices
    /// depend on, against a store aged the way a real one ages.
    ///
    /// Opt-in. Seeding a year of check days takes longer than the entire rest
    /// of the suite, and a slow test in the default run is a test people learn
    /// to skip. Run it deliberately:
    ///
    ///     PERF_BASELINE=1 xcodebuild test \
    ///       -only-testing:TradingCardScannerTests/PortfolioReconciliationTests/testAgedStoreBaseline
    ///
    /// `PERF_INSTRUMENTS` and `PERF_DAYS` override the shape. This asserts
    /// almost nothing on purpose — a wall-clock bound that is not flaky is also
    /// not sensitive enough to catch the regression, which is the same
    /// conclusion `testEpochResolvesTheSamePriceKeyAsTheLedgerResolver` reached.
    /// It exists to produce numbers, and it fails only if a read that is
    /// supposed to be bounded turns out not to be.
    func testAgedStoreBaseline() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(
            environment["PERF_BASELINE"] != nil,
            "Opt-in baseline; set PERF_BASELINE=1 to run."
        )
        let instrumentCount = environment["PERF_INSTRUMENTS"].flatMap(Int.init) ?? 300
        let dayCount = environment["PERF_DAYS"].flatMap(Int.init) ?? 365

        let context = try makeContext()
        let timeZone = TimeZone(identifier: "America/Chicago") ?? .current
        let today = PortfolioCalendar.day(containing: .now, in: timeZone)
        let epochDay = PortfolioCalendar.day(
            containing: today.addingTimeInterval(-Double(dayCount) * 86_400),
            in: timeZone
        )

        let clock = ContinuousClock()
        let instrumentKeys = (0..<instrumentCount).map { "instrument-\($0)" }

        // One price record per instrument, as a live collection has.
        for key in instrumentKeys {
            let record = PriceRecord(key: key, game: .pokemon, printingID: key, variantID: nil)
            _ = record.apply(
                NormalizedPrice(
                    unitMarketPriceUSD: 4.25,
                    currencyCode: "USD",
                    source: .tcgplayer,
                    sourceVariantID: key,
                    sourceUpdatedAt: nil,
                    fetchedAt: .now
                )
            )
            context.insert(record)
        }

        // One check day per instrument per day: the growth `recordSuccessfulCheck`
        // actually produces, and the table nothing prunes.
        //
        // Observations are seeded on a fraction of days instead, because
        // `PriceObservationRules.decide` returns `.unchanged` for a same-value
        // re-check, so the log grows only when a price moves.
        var checkDays = 0
        var observations = 0
        for dayIndex in 0..<dayCount {
            let day = PortfolioCalendar.day(
                containing: epochDay.addingTimeInterval(Double(dayIndex) * 86_400 + 43_200),
                in: timeZone
            )
            for key in instrumentKeys {
                context.insert(
                    PriceCheckDay(
                        instrumentKey: key,
                        portfolioDay: day,
                        lastSuccessfulCheckAt: day.addingTimeInterval(3_600),
                        source: .tcgplayer
                    )
                )
                checkDays += 1
                if dayIndex % 20 == 0 {
                    context.insert(
                        PriceObservation(
                            instrumentKey: key,
                            kind: .marketUpdate,
                            amount: money(4.25 + Double(dayIndex) / 100),
                            source: .tcgplayer,
                            sourceVariantID: key,
                            marketVariantID: nil,
                            effectiveAt: day,
                            receivedAt: day,
                            isSourceStamped: false
                        )
                    )
                    observations += 1
                }
            }
            if dayIndex % 30 == 0 { try context.save() }
        }
        try context.save()

        var storedScanPrice = false
        let scanPriceWriteDuration = try clock.measure {
            storedScanPrice = PriceStore(context: context).store(.price(NormalizedPrice(
                unitMarketPriceUSD: 5, currencyCode: "USD", source: .tcgplayer,
                sourceVariantID: "instrument-0", sourceUpdatedAt: nil, fetchedAt: .now)),
                game: .pokemon, printingID: "instrument-0", variantID: nil)
            try context.save()
        }
        XCTAssertTrue(storedScanPrice)
        let coverageDuration = clock.measure {
            _ = PortfolioReplaySnapshotBuilder.coverageIndex(
                context: context,
                from: epochDay,
                through: today,
                timeZone: timeZone
            )
        }
        let indexDuration = clock.measure {
            _ = PriceRefreshDataIndex(context: context)
        }

        print("""

        ── slice 1 baseline (simulator; device numbers will differ) ──
        shape              \(instrumentCount) instruments × \(dayCount) days
        PriceCheckDay      \(checkDays) rows
        PriceObservation   \(observations) rows
        scan price write   \(scanPriceWriteDuration)
        coverageIndex      \(coverageDuration)
        PriceRefreshDataIndex.init  \(indexDuration)
        ─────────────────────────────────────────────────────────────

        """)

        let yesterday = PortfolioCalendar.day(
            containing: today.addingTimeInterval(-86_400), in: timeZone
        )
        _ = PortfolioEngine.publish(
            [replayDay(yesterday, closeValue: 0,
                coverage: PortfolioCoverage(refreshed: instrumentCount, carriedForward: 0, state: .complete))],
            timeZone: timeZone,
            context: context
        )
        try context.save()
        let recentCoverageDuration = clock.measure {
            _ = PortfolioReplaySnapshotBuilder.coverageIndex(
                context: context, from: epochDay, through: today, timeZone: timeZone
            )
        }
        print("coverageIndex (newest close present) \(recentCoverageDuration)")

        // The one thing worth asserting: the coverage read really is bounded by
        // the window it is given, so a narrower window in R1 can bound its cost.
        let narrow = PortfolioReplaySnapshotBuilder.coverageIndex(
            context: context,
            from: PortfolioCalendar.day(
                containing: today.addingTimeInterval(-7 * 86_400),
                in: timeZone
            ),
            through: today,
            timeZone: timeZone
        )
        let recentDay = PortfolioCalendar.day(
            containing: today.addingTimeInterval(-2 * 86_400),
            in: timeZone
        )
        XCTAssertFalse(
            narrow.checkedInstruments(on: recentDay).isEmpty,
            "a windowed read must still answer for days inside the window"
        )
        XCTAssertTrue(
            narrow.checkedInstruments(on: epochDay).isEmpty,
            "a windowed coverage read must not materialise the whole history"
        )
    }

    private func makeContext() throws -> ModelContext {
        let syncedSchema = Schema([
            CollectedCard.self,
            PriceRecord.self,
            ProductIdentity.self,
            CollectionActivity.self,
            InventoryEvent.self
        ])
        let localSchema = Schema([
            PriceObservation.self,
            PriceCheckDay.self,
            PortfolioDailyClose.self
        ])
        let fullSchema = Schema([
            CollectedCard.self,
            PriceRecord.self,
            ProductIdentity.self,
            CollectionActivity.self,
            InventoryEvent.self,
            PriceObservation.self,
            PriceCheckDay.self,
            PortfolioDailyClose.self
        ])
        let container = try ModelContainer(
            for: fullSchema,
            configurations: [
                ModelConfiguration(
                    "TestSynced",
                    schema: syncedSchema,
                    isStoredInMemoryOnly: true,
                    cloudKitDatabase: .none
                ),
                ModelConfiguration(
                    "TestPortfolioLocal",
                    schema: localSchema,
                    isStoredInMemoryOnly: true,
                    cloudKitDatabase: .none
                )
            ]
        )
        self.container = container
        return container.mainContext
    }

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    private func money(_ dollars: Double) -> Money { Money(rounding: dollars)! }

    private func entry(
        id: UUID = UUID(),
        operationID: UUID = UUID(),
        kind: InventoryEventKind,
        delta: Int,
        at date: Date,
        reversesEventID: UUID? = nil,
        priceReceivedAt: Date? = nil,
        position: String = "position",
        instrument: String = "instrument"
    ) -> LedgerEntry {
        LedgerEntry(
            eventID: id,
            operationID: operationID,
            leg: nil,
            kind: kind,
            occurredAt: date,
            recordedAt: date,
            reversesEventID: reversesEventID,
            collectionKey: position,
            priceStorageKey: instrument,
            deltaQuantity: delta,
            unitPrice: nil,
            priceReceivedAtEvent: priceReceivedAt
        )
    }

    private func observation(
        _ dollars: Double,
        at date: Date,
        instrument: String = "instrument"
    ) -> ObservationEntry {
        ObservationEntry(
            id: UUID(),
            instrumentKey: instrument,
            kind: .marketUpdate,
            amount: money(dollars),
            receivedAt: date
        )
    }

    private func card(
        key: String = "position",
        quantity: Int = 1,
        dateAdded: Date = .now
    ) -> CollectedCard {
        CollectedCard(
            collectionKey: key,
            game: .pokemon,
            providerID: key,
            name: "Portfolio Test Card",
            setName: "Test Set",
            setCode: "TST",
            cardNumber: "1",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: nil,
            variantResolution: .imported,
            quantity: quantity,
            dateAdded: dateAdded
        )
    }

    private func csvEntry(key: String, quantity: Int) -> CollectionCSVEntry {
        CollectionCSVEntry(
            collectionKey: key,
            game: .pokemon,
            providerID: key,
            name: "Portfolio Test Card",
            setName: "Test Set",
            setCode: "TST",
            cardNumber: "1",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: nil,
            importedMarketPriceUSD: nil,
            importedPriceAsOf: nil,
            quantity: quantity,
            dateAdded: Date(timeIntervalSince1970: 500)
        )
    }

    /// CSV import writes through `CollectionStore`, so it inherits every rule
    /// the scanner path enforces rather than carrying its own transcription of
    /// them. The graded guard is the one the second copy had already lost: a
    /// treatment-qualified graded key can describe a *different* slab, so a
    /// legacy/canonical pair must stay ambiguous instead of being merged.
    func testCSVImportInheritsTheStoresGradedMergeRefusal() throws {
        let context = try makeContext()
        let canonicalKey = "graded:magic:slab:variant#treatment=surgefoil"
        let legacyKey = "graded:magic:slab:variant"

        for key in [legacyKey, canonicalKey] {
            let slab = CollectedCard(
                collectionKey: key,
                game: .magic,
                providerID: key,
                name: "Slab",
                setName: "Fixture Set",
                setCode: "FIC",
                cardNumber: "10",
                rarity: nil,
                imageURL: nil,
                thumbnailURL: nil,
                variant: nil,
                variantResolution: .userConfirmed,
                quantity: 1
            )
            slab.itemKindRaw = CollectionItemKind.gradedCard.rawValue
            context.insert(slab)
        }
        try context.save()

        var entry = csvEntry(key: canonicalKey, quantity: 1)
        entry.itemKind = .gradedCard
        entry.magicTreatmentIDsRaw = ["surgefoil"]
        let result = try CollectionCSV.apply(
            CollectionCSVImportPlan(entries: [entry], skippedRows: 0, skippedCSVText: nil),
            to: context
        )

        // Refused, reported, and non-destructive: both slabs still exist and
        // neither absorbed the other's quantity.
        XCTAssertEqual(result.failedRows.map(\.collectionKey), [canonicalKey])
        XCTAssertEqual(result.failedEntries.map(\.collectionKey), [canonicalKey])
        // csvEntry uses its collection key as providerID, so the normalized
        // failed export must carry the canonical key that was refused.
        XCTAssertTrue(
            CollectionCSV.exportFailedEntries(result.failedEntries).text.contains(canonicalKey)
        )
        XCTAssertEqual(result.importedQuantity, 0)
        let rows = try context.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(Set(rows.map(\.collectionKey)), [legacyKey, canonicalKey])
        XCTAssertTrue(rows.allSatisfy { $0.quantity == 1 })
    }

    func testCSVImportMergesLegacyAndCanonicalRowsInsteadOfInsertingAThirdRow() throws {
        let context = try makeContext()
        let legacyKey = "magic:csv-ambiguous#foil"
        let canonicalKey = legacyKey + "#treatment=surgefoil"

        let legacy = CollectedCard(
            collectionKey: legacyKey,
            game: .magic,
            providerID: "csv-ambiguous",
            name: "CSV Magic Card",
            setName: "Fixture Set",
            setCode: "FIC",
            cardNumber: "1",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: .foil,
            variantResolution: .userConfirmed,
            quantity: 1
        )
        let canonical = CollectedCard(
            collectionKey: canonicalKey,
            game: .magic,
            providerID: "csv-ambiguous",
            name: "CSV Magic Card",
            setName: "Fixture Set",
            setCode: "FIC",
            cardNumber: "1",
            rarity: nil,
            imageURL: "https://example.com/card.png",
            thumbnailURL: "https://example.com/card-thumb.png",
            variant: .foil,
            variantResolution: .userConfirmed,
            quantity: 1,
            magicTreatments: [.surgeFoil]
        )
        context.insert(legacy)
        context.insert(canonical)
        try context.save()

        let entry = CollectionCSVEntry(
            collectionKey: legacyKey,
            game: .magic,
            providerID: "csv-ambiguous",
            name: "CSV Magic Card",
            setName: "Fixture Set",
            setCode: "FIC",
            cardNumber: "1",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: .foil,
            importedMarketPriceUSD: nil,
            importedPriceAsOf: nil,
            quantity: 1,
            dateAdded: Date(timeIntervalSince1970: 500)
        )
        let result = try CollectionCSV.apply(
            CollectionCSVImportPlan(entries: [entry], skippedRows: 0, skippedCSVText: nil),
            to: context
        )

        XCTAssertEqual(result.insertedEntries, 0)
        XCTAssertEqual(result.mergedEntries, 1)
        XCTAssertEqual(result.failedRows.count, 0)
        let rows = try context.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(rows.map(\.collectionKey), [canonicalKey])
        XCTAssertEqual(rows.first?.quantity, 3)
        XCTAssertEqual(rows.first?.imageURL, "https://example.com/card.png")
    }

    func testCSVImportCommitsAndReportsDurableBatches() throws {
        let context = try makeContext()
        let plan = CollectionCSVImportPlan(
            entries: [
                csvEntry(key: "batch-1", quantity: 1),
                csvEntry(key: "batch-2", quantity: 1),
                csvEntry(key: "batch-3", quantity: 1)
            ],
            skippedRows: 0,
            skippedCSVText: nil
        )
        let recorder = CSVProgressRecorder()

        let result = try CollectionCSV.apply(
            plan,
            to: context,
            batchSize: 2,
            progress: { completed, total in
                recorder.append(completed, total)
            }
        )

        XCTAssertEqual(result.insertedEntries, 3)
        XCTAssertEqual(recorder.values().map(\.0), [0, 2, 3])
        XCTAssertEqual(recorder.values().map(\.1), [3, 3, 3])
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).count, 3)
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).count, 3)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectionActivity>()).count, 3)
    }

    func testReimportingACertifiedSlabDoesNotChangeQuantityOrWriteAnEvent() throws {
        let context = try makeContext()
        let entry = CollectionCSVEntry(
            collectionKey: "graded:pokemon:printing:PSA|10:cert:ABC123",
            game: .pokemon,
            providerID: "printing",
            name: "Certified Test Card",
            setName: "Test Set",
            setCode: "TST",
            cardNumber: "1",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: nil,
            importedMarketPriceUSD: nil,
            importedPriceAsOf: nil,
            quantity: 1,
            dateAdded: Date(timeIntervalSince1970: 500),
            itemKind: .gradedCard,
            gradingCompany: .psa,
            grade: CardGrade(value: "10"),
            certificationNumber: "ABC123"
        )
        let plan = CollectionCSVImportPlan(
            entries: [entry],
            skippedRows: 0,
            skippedCSVText: nil
        )

        let first = try CollectionCSV.apply(plan, to: context)
        let second = try CollectionCSV.apply(plan, to: context)

        XCTAssertEqual(first.insertedEntries, 1)
        XCTAssertEqual(second.alreadyImportedEntries, 1)
        XCTAssertEqual(second.mergedEntries, 0)
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<CollectedCard>()).first?.quantity,
            1
        )
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<InventoryEvent>()).count,
            1,
            "a repeated certified import is metadata refresh, not ownership"
        )
    }

    func testImportLeavesAPreexistingOverQuantityCertifiedRowAlone() throws {
        let context = try makeContext()
        let key = "graded:pokemon:printing:PSA|10:cert:ABC123"
        let existing = card(key: key, quantity: 3)
        existing.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        existing.gradingCompanyRaw = GradingCompany.psa.rawValue
        existing.gradeRaw = "10"
        existing.certificationNumber = "ABC123"
        context.insert(existing)
        try context.save()

        let entry = CollectionCSVEntry(
            collectionKey: key,
            game: .pokemon,
            providerID: "printing",
            name: "Certified Test Card",
            setName: "Test Set",
            setCode: "TST",
            cardNumber: "1",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: nil,
            importedMarketPriceUSD: nil,
            importedPriceAsOf: nil,
            quantity: 1,
            dateAdded: Date(timeIntervalSince1970: 500),
            itemKind: .gradedCard,
            gradingCompany: .psa,
            grade: CardGrade(value: "10"),
            certificationNumber: "ABC123"
        )
        let plan = CollectionCSVImportPlan(
            entries: [entry],
            skippedRows: 0,
            skippedCSVText: nil
        )

        let beforeEvents = try context.fetch(FetchDescriptor<InventoryEvent>()).count
        _ = try CollectionCSV.apply(plan, to: context)

        XCTAssertEqual(existing.quantity, 3)
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<InventoryEvent>()).count,
            beforeEvents,
            "a pre-existing quantity defect is diagnostic, not silently repaired"
        )
    }

    func testImportDoesNotRewriteQuantityForARowWithAnEmptyCertificateString() throws {
        let context = try makeContext()
        let key = "graded:pokemon:printing:PSA|10"
        let existing = card(key: key, quantity: 3)
        existing.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        existing.gradingCompanyRaw = GradingCompany.psa.rawValue
        existing.gradeRaw = "10"
        existing.certificationNumber = ""
        context.insert(existing)
        try context.save()

        let entry = CollectionCSVEntry(
            collectionKey: key,
            game: .pokemon,
            providerID: "printing",
            name: "Unnumbered Slab",
            setName: "Test Set",
            setCode: "TST",
            cardNumber: "1",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: nil,
            importedMarketPriceUSD: nil,
            importedPriceAsOf: nil,
            quantity: 1,
            dateAdded: Date(timeIntervalSince1970: 500),
            itemKind: .gradedCard,
            gradingCompany: .psa,
            grade: CardGrade(value: "10"),
            certificationNumber: ""
        )

        _ = try CollectionCSV.apply(
            CollectionCSVImportPlan(entries: [entry], skippedRows: 0, skippedCSVText: nil),
            to: context
        )

        XCTAssertEqual(existing.quantity, 3)
        XCTAssertTrue(
            try context.fetch(FetchDescriptor<InventoryEvent>()).isEmpty,
            "an empty certificate is still a non-aggregating row and cannot create an un-evented quantity change"
        )
    }

    func testCSVRoundTripKeepsDistinctCertificatesApart() throws {
        func slab(certificationNumber: String) -> CollectedCard {
            let card = CollectedCard(
                collectionKey: "source-(certificationNumber)",
                game: .pokemon,
                providerID: "printing",
                name: "Certified Test Card",
                setName: "Test Set",
                setCode: "TST",
                cardNumber: "1",
                rarity: nil,
                imageURL: nil,
                thumbnailURL: nil,
                variant: nil,
                variantResolution: .imported
            )
            card.itemKindRaw = CollectionItemKind.gradedCard.rawValue
            card.gradingCompanyRaw = GradingCompany.psa.rawValue
            card.gradeRaw = "10"
            card.certificationNumber = certificationNumber
            return card
        }

        let exported = CollectionCSV.export([
            slab(certificationNumber: "ABC123"),
            slab(certificationNumber: "XYZ789")
        ])
        let plan = try CollectionCSV.parse(Data(exported.text.utf8))
        let context = try makeContext()

        let result = try CollectionCSV.apply(plan, to: context)
        let rows = try context.fetch(FetchDescriptor<CollectedCard>())

        XCTAssertEqual(result.insertedEntries, 2)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(Set(rows.compactMap(\.certificationNumber)), Set(["ABC123", "XYZ789"]))
        XCTAssertEqual(rows.map(\.quantity), [1, 1])
        XCTAssertEqual(Set(rows.map(\.collectionKey)).count, 2)
    }

    func testCSVExportAppendsCatalogProviderWithoutReorderingOriginalColumns() throws {
        let exportedCard = card(key: "stable-provider")
        exportedCard.catalogProviderID = "catalog-provider"
        let lines = CollectionCSV.export([exportedCard]).text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        let headers = lines[0].split(separator: ",", omittingEmptySubsequences: false)
            .map(String.init)
        let values = lines[1].split(separator: ",", omittingEmptySubsequences: false)
            .map(String.init)

        XCTAssertEqual(Array(headers.prefix(3)), ["game", "provider_id", "card_name"])
        XCTAssertEqual(headers.last, "catalog_provider_id")
        XCTAssertEqual(Array(values.prefix(3)), ["pokemon", "stable-provider", "Portfolio Test Card"])
        XCTAssertEqual(values.last, "catalog-provider")

        let plan = try CollectionCSV.parse(Data(CollectionCSV.export([exportedCard]).text.utf8))
        XCTAssertEqual(plan.entries.first?.providerID, "stable-provider")
        XCTAssertEqual(plan.entries.first?.catalogProviderID, "catalog-provider")
    }

    func testDuplicateGradedRowsMergeWhenOneHasTheBoundMarketVariant() throws {
        let context = try makeContext()
        let key = CollectedCard.gradedCollectionKey(
            game: .pokemon,
            underlyingPrintingID: "sv08.5-074",
            variantUUID: "slab"
        )
        let unbound = card(key: key, dateAdded: Date(timeIntervalSince1970: 100))
        unbound.providerID = "sv08.5-074"
        unbound.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        unbound.gradingCompanyRaw = GradingCompany.psa.rawValue
        unbound.gradeRaw = "10"
        unbound.gradeLabel = "Gem Mint"

        let bound = card(key: key, dateAdded: Date(timeIntervalSince1970: 200))
        bound.providerID = unbound.providerID
        bound.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        bound.gradingCompanyRaw = unbound.gradingCompanyRaw
        bound.gradeRaw = unbound.gradeRaw
        bound.gradeLabel = unbound.gradeLabel
        bound.justTCGCardID = "vendor-card"
        bound.justTCGVariantID = "vendor-variant"
        bound.justTCGAPIVersion = "v2"
        let unboundPriceKey = unbound.priceKey
        let boundPriceKey = bound.priceKey
        context.insert(unbound)
        context.insert(bound)
        try context.save()

        let merged = try XCTUnwrap(
            try CollectionStore(context: context).card(
                forAnyKey: key,
                resolveLegacyIdentity: false
            )
        )
        try context.save()

        XCTAssertEqual(merged.quantity, 2)
        XCTAssertEqual(merged.priceKey, boundPriceKey)
        XCTAssertTrue(merged.legacyPriceKeys.contains(unboundPriceKey))
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).count, 1)
    }

    func testUnboundPriceIdentityPromotionMovesCompleteLineage() throws {
        let context = try makeContext()
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        let card = CollectedCard(
            collectionKey: CollectedCard.scannedGradedCollectionKey(
                game: .pokemon,
                underlyingPrintingID: "sv08.5-074",
                company: .psa,
                grade: CardGrade(value: "10", label: "Gem Mint", qualifier: nil),
                certificationNumber: "CERT-1"
            ),
            game: .pokemon,
            providerID: "sv08.5-074",
            name: "Lineage Fixture",
            setName: "Fixture Set",
            setCode: "FIC",
            cardNumber: "074",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: nil,
            variantResolution: .imported
        )
        card.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        card.gradingCompanyRaw = GradingCompany.psa.rawValue
        card.gradeRaw = "10"
        card.gradeLabel = "Gem Mint"
        card.certificationNumber = "CERT-1"
        context.insert(card)

        let oldKey = card.priceKey
        let oldRecord = PriceRecord(
            key: oldKey,
            game: .pokemon,
            printingID: card.priceStorageID,
            variantID: card.variantID
        )
        _ = oldRecord.applyImported(
            amount: 12,
            sourceUpdatedAt: epoch,
            importedAt: epoch.addingTimeInterval(60)
        )
        context.insert(oldRecord)
        context.insert(
            PriceObservation(
                instrumentKey: oldKey,
                kind: .marketUpdate,
                amount: money(12),
                currencyCode: "USD",
                source: .importedCSV,
                sourceVariantID: oldKey,
                marketVariantID: nil,
                effectiveAt: epoch,
                receivedAt: epoch.addingTimeInterval(60),
                isSourceStamped: true
            )
        )
        context.insert(
            PriceCheckDay(
                instrumentKey: oldKey,
                portfolioDay: epoch,
                lastSuccessfulCheckAt: epoch.addingTimeInterval(60),
                source: .importedCSV
            )
        )
        let operationID = UUID()
        context.insert(
            InventoryEvent(
                operationID: operationID,
                leg: nil,
                kind: .recordExisting,
                source: .csvImport,
                collectionKey: card.collectionKey,
                priceStorageKey: oldKey,
                deltaQuantity: 1,
                occurredAt: epoch,
                valuation: .unpriced
            )
        )
        try context.save()

        try PriceIdentityLineageMigration.promoteUnboundPriceIdentity(
            for: card,
            toMarketVariantID: "graded-market-1",
            apiVersion: "v2",
            in: context
        )
        card.justTCGCardID = "graded-card-1"
        card.justTCGVariantID = "graded-market-1"
        card.justTCGAPIVersion = "v2"
        try context.save()

        let newKey = card.priceKey
        XCTAssertNotEqual(oldKey, newKey)
        XCTAssertNil(
            try context.fetch(
                FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.key == oldKey })
            ).first
        )
        XCTAssertEqual(
            try context.fetch(
                FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.key == newKey })
            ).count,
            1
        )
        XCTAssertFalse(
            try context.fetch(FetchDescriptor<PriceObservation>())
                .contains { $0.instrumentKey == oldKey }
        )
        XCTAssertTrue(
            try context.fetch(FetchDescriptor<PriceObservation>())
                .contains { $0.instrumentKey == newKey }
        )
        XCTAssertFalse(
            try context.fetch(FetchDescriptor<PriceCheckDay>())
                .contains { $0.instrumentKey == oldKey }
        )
        XCTAssertTrue(
            try context.fetch(FetchDescriptor<PriceCheckDay>())
                .contains { $0.instrumentKey == newKey }
        )
        XCTAssertTrue(
            try context.fetch(FetchDescriptor<InventoryEvent>())
                .allSatisfy { $0.priceStorageKey == newKey }
        )
    }

    func testDuplicateSealedRowsMergeWhenOneHasTheBoundMarketVariant() throws {
        let context = try makeContext()
        let key = CollectedCard.sealedCollectionKey(
            game: .pokemon,
            productUUID: "product-1",
            variantUUID: "variant-1"
        )
        let unbound = card(key: key, dateAdded: Date(timeIntervalSince1970: 100))
        unbound.providerID = "sealed-source"
        unbound.itemKindRaw = CollectionItemKind.sealedProduct.rawValue

        let bound = card(key: key, dateAdded: Date(timeIntervalSince1970: 200))
        bound.providerID = unbound.providerID
        bound.itemKindRaw = unbound.itemKindRaw
        bound.justTCGCardID = "vendor-product"
        bound.justTCGVariantID = "vendor-variant"
        bound.justTCGAPIVersion = "v1"
        let boundPriceKey = bound.priceKey
        context.insert(unbound)
        context.insert(bound)
        try context.save()

        let merged = try XCTUnwrap(
            try CollectionStore(context: context).card(
                forAnyKey: key,
                resolveLegacyIdentity: false
            )
        )
        try context.save()

        XCTAssertEqual(merged.quantity, 2)
        XCTAssertEqual(merged.priceKey, boundPriceKey)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).count, 1)
    }

    private func waitForRecomputeToFinish(
        _ engine: PortfolioEngine,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        // A yield count is not a completion deadline once close persistence
        // runs on another executor. Give that worker time without spinning.
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline {
            guard engine.isRecomputing else { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Portfolio recompute did not finish", file: file, line: line)
    }

    private func waitForComputationGate(
        _ gate: PortfolioComputationGate,
        count: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline {
            if await gate.waitingCount() == count { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected (count) computation(s) waiting at the gate", file: file, line: line)
    }

    // MARK: - Recompute presentation and coalescing

    func testLiveDeltaCannotRestoreTrustAfterUnreadableReplay() async throws {
        let context = try makeContext()
        let sequence = PortfolioReadSequence()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let engine = PortfolioEngine(computationProvider: { _, epoch, through, zone in
            let failed = await sequence.shouldFail()
            let replay = PortfolioReplayEngine.replay(PortfolioReplayInput(events: [], observations: [],
                epoch: epoch, through: through, timeZoneIdentifier: zone))
            return PortfolioReplaySnapshotBuilder.Computation(
                valuation: PortfolioEngine.CurrentValuation(value: .zero),
                defects: failed ? [LedgerIntegrityDefect(reason: .unreadableStore,
                    collectionKey: "store:test", detail: "Injected read failure", canRepairQuantity: false)] : [],
                isAuthoritative: !failed, replay: replay, coverage: PortfolioCoverageIndex(),
                holdings: [PortfolioHoldingSnapshot(collectionKey: "position", name: "Test", detail: "Test",
                    userArtworkFilename: nil, artworkURL: nil, artworkFallbackURL: nil, quantity: 1,
                    unitPrice: nil, holdingValue: nil, priceStorageKey: "instrument")])
        })
        await engine.recomputeAndWait(context: context, now: now)
        XCTAssertTrue(try XCTUnwrap(engine.summary).isAuthoritative)
        await engine.recomputeAndWait(context: context, now: now)
        XCTAssertFalse(try XCTUnwrap(engine.summary).isAuthoritative)
        engine.applyPriceDeltas([PriceDelta(key: "instrument", display: PriceDisplay(amount: 10))])
        XCTAssertEqual(engine.summary?.currentValue, money(10))
        XCTAssertFalse(try XCTUnwrap(engine.summary).isAuthoritative)
        XCTAssertEqual(engine.summary?.defects.first?.reason, .unreadableStore)
        XCTAssertFalse(try XCTUnwrap(engine.replaySummary).isAuthoritative)
        await engine.recomputeAndWait(context: context, now: now)
        XCTAssertTrue(try XCTUnwrap(engine.summary).isAuthoritative)
        XCTAssertTrue(try XCTUnwrap(engine.summary).defects.isEmpty)
    }

    func testRecomputeRetainsTheLastUsableSummaryWhileUpdating() async throws {
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        context.insert(card(dateAdded: date))
        try context.save()

        let engine = PortfolioEngine()
        await engine.recomputeAndWait(context: context, now: date)
        let retainedSummary = try XCTUnwrap(engine.summary)

        engine.recompute(context: context, now: date.addingTimeInterval(60))

        XCTAssertEqual(engine.summary, retainedSummary)
        XCTAssertTrue(engine.isRecomputing)
        await waitForRecomputeToFinish(engine)
        XCTAssertFalse(engine.isRecomputing)
    }

    func testColdStartStillLeavesSummaryUnavailableUntilItsFirstReplayFinishes() async throws {
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        context.insert(card(dateAdded: date))
        try context.save()

        let engine = PortfolioEngine()
        engine.recompute(context: context, now: date)

        XCTAssertNil(engine.summary)
        XCTAssertTrue(engine.isRecomputing)
        await waitForRecomputeToFinish(engine)
        XCTAssertNotNil(engine.summary)
        XCTAssertFalse(engine.isRecomputing)
    }

    func testRapidRecomputesCoalesceToOneTrailingReplay() async throws {
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        context.insert(card(dateAdded: date))
        try context.save()

        let engine = PortfolioEngine()
        await engine.recomputeAndWait(context: context, now: date)

        engine.recompute(context: context, now: date.addingTimeInterval(60))
        engine.recompute(context: context, now: date.addingTimeInterval(120))
        engine.recompute(context: context, now: date.addingTimeInterval(180))

        await waitForRecomputeToFinish(engine)

        // One initial replay established the retained value; the three rapid
        // requests above become the active pass plus one trailing pass.
        XCTAssertEqual(engine.inputRevision, 3)
    }

    func testCancelledComputationRunsTheNewestPendingReplay() async throws {
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        context.insert(card(dateAdded: date))
        try context.save()

        let gate = PortfolioComputationGate()
        let engine = PortfolioEngine(
            computationProvider: { container, epoch, through, timeZoneIdentifier in
                await gate.wait()
                let actor = PortfolioComputationActor(modelContainer: container)
                return await actor.compute(
                    epoch: epoch,
                    liveInstant: through,
                    timeZoneIdentifier: timeZoneIdentifier
                )
            }
        )

        engine.recompute(context: context, now: date)
        await waitForComputationGate(gate, count: 1)

        engine.recompute(context: context, now: date.addingTimeInterval(60))
        engine.cancelRecompute()
        await gate.release()
        await waitForComputationGate(gate, count: 1)
        await gate.release()

        await waitForRecomputeToFinish(engine)
        XCTAssertFalse(engine.isRecomputing)
        XCTAssertNotNil(engine.summary)
        XCTAssertEqual(engine.inputRevision, 1)
    }

    func testQueuedRecomputeRetainsItsContainerUntilCompletionOrCancellation() async throws {
        for cancelsCurrent in [false, true] {
            let context = try makeContext()
            let activeContainer = try XCTUnwrap(container)
            let date = Date(timeIntervalSince1970: 2_000_000_000)
            let gate = PortfolioComputationGate()
            let engine = PortfolioEngine(computationProvider: { container, epoch, through, zone in
                await gate.wait()
                return await PortfolioComputationActor(modelContainer: container).compute(
                    epoch: epoch, liveInstant: through, timeZoneIdentifier: zone)
            })
            engine.recompute(context: context, now: date)
            await waitForComputationGate(gate, count: 1)

            var queuedContext: ModelContext? = try makeContext()
            weak var queuedContainer = container
            engine.recompute(context: try XCTUnwrap(queuedContext), now: date.addingTimeInterval(60))
            queuedContext = nil
            container = nil
            let retainedWhileQueued = queuedContainer != nil
            XCTAssertTrue(retainedWhileQueued, "A queued context must keep its store alive after its caller releases it")
            if !retainedWhileQueued {
                // Replace the invalid request so the failing regression can clean up without trapping.
                engine.recompute(context: activeContainer.mainContext, now: date.addingTimeInterval(60))
            }
            if cancelsCurrent { engine.cancelRecompute() }
            await gate.release()
            await waitForComputationGate(gate, count: 1)
            if retainedWhileQueued {
                XCTAssertNotNil(queuedContainer, "Starting the trailing replay must retain the store too")
            }
            await gate.release()
            await waitForRecomputeToFinish(engine)
            for _ in 0..<10_000 where queuedContainer != nil { await Task.yield() }
            XCTAssertNil(queuedContainer, "A finished replay must release the store")
            XCTAssertNotNil(engine.summary)
            XCTAssertEqual(engine.inputRevision, cancelsCurrent ? 1 : 2)
            withExtendedLifetime(activeContainer) {}
        }
    }

    func testRecomputeAndWaitIncludesTheTrailingReplayItQueues() async throws {
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        context.insert(card(dateAdded: date))
        try context.save()

        let engine = PortfolioEngine()
        await engine.recomputeAndWait(context: context, now: date)

        engine.recompute(context: context, now: date.addingTimeInterval(60))
        await engine.recomputeAndWait(context: context, now: date.addingTimeInterval(120))

        XCTAssertFalse(engine.isRecomputing)
        // The initial result establishes the retained value. The direct call
        // starts pass two; recomputeAndWait queues and waits for pass three.
        XCTAssertEqual(engine.inputRevision, 3)
    }

    func testHoldingSnapshotPreservesLocalArtworkAndCatalogFallback() throws {
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        let ownedCard = card(dateAdded: date)
        ownedCard.userArtworkFilename = "custom-artwork.image"
        ownedCard.imageURL = "https://images.example.test/cards/portfolio-card"
        ownedCard.thumbnailURL = "https://images.example.test/cards/portfolio-card/low.png"
        context.insert(ownedCard)
        try context.save()

        let computation = PortfolioReplaySnapshotBuilder.compute(
            context: context,
            epoch: date,
            through: date,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        let holding = try XCTUnwrap(computation.holdings.first)

        XCTAssertEqual(holding.userArtworkFilename, "custom-artwork.image")
        XCTAssertEqual(holding.artworkURL, URL(string: "https://images.example.test/cards/portfolio-card/high.png"))
        XCTAssertEqual(holding.artworkFallbackURL, URL(string: "https://images.example.test/cards/portfolio-card/low.png"))
        XCTAssertEqual(holding.artworkProviderID, ownedCard.underlyingPrintingID)
    }

    func testImportedClassicHoldingRetainsExactArtworkIdentityWithoutPublishedURLs() throws {
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        let ownedCard = card(dateAdded: date)
        ownedCard.providerID = "csv:misty"
        ownedCard.catalogProviderID = "30th-c-005"
        ownedCard.imageURL = nil
        ownedCard.thumbnailURL = nil
        context.insert(ownedCard)
        try context.save()
        let computation = PortfolioReplaySnapshotBuilder.compute(
            context: context, epoch: date, through: date, timeZone: TimeZone(secondsFromGMT: 0)!)
        let holding = try XCTUnwrap(computation.holdings.first)
        XCTAssertEqual(holding.artworkProviderID, "30th-c-005")
        XCTAssertEqual(CatalogCardArtworkSource(portfolioHolding: holding, prefersFullSize: true)
            .primaryURL?.absoluteString, "https://tcgplayer-cdn.tcgplayer.com/product/716159_in_1000x1000.jpg")
    }

    func testHoldingSnapshotDoesNotRetryAnIdenticalDirectArtworkURL() throws {
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        let ownedCard = card(dateAdded: date)
        let directArtworkURL = "https://images.example.test/cards/portfolio-card.jpg"
        ownedCard.imageURL = directArtworkURL
        ownedCard.thumbnailURL = directArtworkURL
        context.insert(ownedCard)
        try context.save()

        let computation = PortfolioReplaySnapshotBuilder.compute(
            context: context,
            epoch: date,
            through: date,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        let holding = try XCTUnwrap(computation.holdings.first)

        XCTAssertEqual(holding.artworkURL, URL(string: directArtworkURL))
        XCTAssertNil(holding.artworkFallbackURL)
    }

    // MARK: - Duplicate physical rows for one logical position
    //
    // Two devices adding the same card offline each pass their own local
    // uniqueness check, so one `collectionKey` legitimately arrives as two
    // stored rows. Every part of the app that answers "how many do I own" has
    // to answer from the sum.

    func testDuplicatePhysicalRowsProjectToOneSummedPosition() throws {
        let context = try makeContext()
        context.insert(card(key: "dupe", quantity: 1, dateAdded: Date(timeIntervalSince1970: 100)))
        context.insert(card(key: "dupe", quantity: 2, dateAdded: Date(timeIntervalSince1970: 900)))
        try context.save()

        let ledger = InventoryLedger(context: context)
        let cards = try context.fetch(FetchDescriptor<CollectedCard>())
        let projection = LogicalCollection.project(cards: cards, ledger: ledger)

        XCTAssertEqual(projection.positions.count, 1)
        XCTAssertEqual(projection.byKey["dupe"]?.quantity, 3)
        XCTAssertEqual(projection.byKey["dupe"]?.physicalRowCount, 2)
        // The oldest acquisition represents the position; the newest is what
        // "recently added" should mean for it.
        XCTAssertEqual(
            projection.byKey["dupe"]?.representative.dateAdded,
            Date(timeIntervalSince1970: 100)
        )
        XCTAssertEqual(projection.byKey["dupe"]?.dateAdded, Date(timeIntervalSince1970: 900))
    }

    func testDuplicateRowsDoNotMoveTheValuedPortfolio() {
        let first = card(key: "dupe", quantity: 1)
        let second = card(key: "dupe", quantity: 2)
        let merged = LogicalCollection.project(cards: [first, second]) { _ in "instrument" }
        let single = LogicalCollection.project(cards: [card(key: "dupe", quantity: 3)]) { _ in "instrument" }
        let valuations = InstrumentValuationIndex(
            byInstrument: ["instrument": InventoryValuation(
                unitPrice: money(10), source: .justTCG, effectiveAt: nil,
                receivedAt: nil, observationID: nil
            )]
        )

        let mergedValue = PortfolioEngine.currentValuation(
            projection: merged,
            valuations: valuations,
            otherCurrencyInstruments: []
        )
        let singleValue = PortfolioEngine.currentValuation(
            projection: single,
            valuations: valuations,
            otherCurrencyInstruments: []
        )

        XCTAssertEqual(mergedValue.value, singleValue.value)
        XCTAssertEqual(mergedValue.value, money(30))
        XCTAssertEqual(mergedValue.unpricedCount, singleValue.unpricedCount)
        XCTAssertEqual(mergedValue.otherCurrencyCount, singleValue.otherCurrencyCount)
    }

    func testMigrationBaselinesDuplicateRowsAsOneEventWithTheSummedQuantity() throws {
        // The bug this exists to stop: iterating physical rows gave both rows
        // the same deterministic baseline id, so one was deduplicated away and
        // the ledger opened at 1 instead of 3 — or, with differing quantities,
        // collided as an idempotency conflict and opened at neither.
        let context = try makeContext()
        context.insert(card(key: "dupe", quantity: 1, dateAdded: Date(timeIntervalSince1970: 100)))
        context.insert(card(key: "dupe", quantity: 2, dateAdded: Date(timeIntervalSince1970: 900)))
        try context.save()

        let defaults = UserDefaults(suiteName: "PortfolioEpochTests.\(UUID().uuidString)")!
        defer { defaults.removePersistentDomain(forName: defaults.description) }
        try PortfolioEpoch.establishIfNeeded(
            context: context,
            defaults: defaults,
            isCloudSyncing: false
        )

        let ledger = InventoryLedger(context: context)
        let events = ledger.allEvents()

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.kind, .initialBalance)
        XCTAssertEqual(events.first?.deltaQuantity, 3)

        // And the ledger now agrees with the collection, which is the whole
        // point of the assertion this feature ships.
        let cards = try context.fetch(FetchDescriptor<CollectedCard>())
        let projection = LogicalCollection.project(cards: cards, ledger: ledger)
        let defects = PortfolioEngine.reconcile(
            projection: projection,
            events: events.map(PortfolioEngine.entry(from:))
        )
        XCTAssertEqual(defects, [])
    }

    func testCSVImportAgainstDuplicateRowsMergesOnceInsteadOfTrapping() throws {
        // `Dictionary(uniqueKeysWithValues:)` traps on a duplicate key, so this
        // previously crashed rather than importing.
        let context = try makeContext()
        context.insert(card(key: "dupe", quantity: 1, dateAdded: Date(timeIntervalSince1970: 100)))
        context.insert(card(key: "dupe", quantity: 2, dateAdded: Date(timeIntervalSince1970: 900)))
        try context.save()

        let plan = CollectionCSVImportPlan(
            entries: [csvEntry(key: "dupe", quantity: 4)],
            skippedRows: 0,
            skippedCSVText: nil
        )
        let result = try CollectionCSV.apply(plan, to: context)

        XCTAssertEqual(result.mergedEntries, 1)
        XCTAssertEqual(result.insertedEntries, 0)

        let cards = try context.fetch(FetchDescriptor<CollectedCard>())
        let projection = LogicalCollection.project(
            cards: cards,
            ledger: InventoryLedger(context: context)
        )
        // Three owned plus four imported, counted exactly once.
        XCTAssertEqual(projection.byKey["dupe"]?.quantity, 7)
        XCTAssertEqual(projection.positions.count, 1)
    }

    // MARK: - Undo semantics

    func testSamePeriodAddAndUndoCollapseForAttribution() {
        let boundary = Date(timeIntervalSince1970: 2_000_000_000)
        let originalID = UUID()
        let events = [
            entry(id: originalID, kind: .acquire, delta: 1, at: boundary.addingTimeInterval(60)),
            entry(kind: .acquire, delta: -1, at: boundary.addingTimeInterval(180), reversesEventID: originalID)
        ]
        let observations = [
            observation(100, at: boundary.addingTimeInterval(-60)),
            observation(120, at: boundary.addingTimeInterval(120))
        ]

        let result = PortfolioClose.attribute(
            events: events,
            observations: observations,
            boundary: boundary,
            now: boundary.addingTimeInterval(300),
            currentValue: .zero
        )

        XCTAssertEqual(result.added, .zero)
        XCTAssertEqual(result.market, .zero)
        XCTAssertEqual(result.corrections, .zero)
        XCTAssertEqual(result.unexplained, .zero)
    }

    func testSamePeriodRemoveAndUndoBehaveAsThoughTemporaryRemovalNeverHappened() {
        let boundary = Date(timeIntervalSince1970: 2_000_000_000)
        let removalID = UUID()
        let events = [
            entry(kind: .initialBalance, delta: 1, at: boundary.addingTimeInterval(-120)),
            entry(id: removalID, kind: .dispose, delta: -1, at: boundary.addingTimeInterval(60)),
            entry(kind: .dispose, delta: 1, at: boundary.addingTimeInterval(180), reversesEventID: removalID)
        ]
        let observations = [
            observation(100, at: boundary.addingTimeInterval(-60)),
            observation(120, at: boundary.addingTimeInterval(120))
        ]

        let result = PortfolioClose.attribute(
            events: events,
            observations: observations,
            boundary: boundary,
            now: boundary.addingTimeInterval(300),
            currentValue: money(120)
        )

        XCTAssertEqual(result.removed, .zero)
        XCTAssertEqual(result.corrections, .zero)
        XCTAssertEqual(result.market, money(20))
        XCTAssertEqual(result.unexplained, .zero)
    }

    func testReversingPublishedOperationIsCurrentPeriodCorrection() {
        let boundary = Date(timeIntervalSince1970: 2_000_000_000)
        let originalID = UUID()
        let events = [
            entry(id: originalID, kind: .acquire, delta: 1, at: boundary.addingTimeInterval(-120)),
            entry(kind: .acquire, delta: -1, at: boundary.addingTimeInterval(120), reversesEventID: originalID)
        ]
        let observations = [
            observation(100, at: boundary.addingTimeInterval(-60)),
            observation(120, at: boundary.addingTimeInterval(60))
        ]

        let result = PortfolioClose.attribute(
            events: events,
            observations: observations,
            boundary: boundary,
            now: boundary.addingTimeInterval(300),
            currentValue: .zero
        )

        XCTAssertEqual(result.added, .zero)
        XCTAssertEqual(result.market, money(20))
        XCTAssertEqual(result.corrections, money(-120))
        XCTAssertEqual(result.unexplained, .zero)
    }

    // MARK: - Ordering

    func testMixedSameTimestampUsesOldBasisThenObservationThenNewBasis() {
        let boundary = Date(timeIntervalSince1970: 2_000_000_000)
        let instant = boundary.addingTimeInterval(60)
        let old = entry(
            kind: .acquire, delta: 1, at: instant,
            priceReceivedAt: boundary.addingTimeInterval(-60),
            position: "old"
        )
        let new = entry(
            kind: .acquire, delta: 1, at: instant,
            priceReceivedAt: instant,
            position: "new"
        )
        let observations = [
            observation(10, at: boundary.addingTimeInterval(-60)),
            observation(20, at: instant)
        ]

        let result = PortfolioClose.attribute(
            events: [new, old],
            observations: observations,
            boundary: boundary,
            now: instant.addingTimeInterval(60),
            currentValue: money(40)
        )

        XCTAssertEqual(result.added, money(30))
        XCTAssertEqual(result.market, money(10))
        XCTAssertEqual(result.unexplained, .zero)
    }

    func testQuantityAdjustIsCorrectionNotAdded() {
        let boundary = Date(timeIntervalSince1970: 2_000_000_000)
        let result = PortfolioClose.attribute(
            events: [entry(kind: .quantityAdjust, delta: 2, at: boundary.addingTimeInterval(60))],
            observations: [observation(15, at: boundary.addingTimeInterval(-60))],
            boundary: boundary,
            now: boundary.addingTimeInterval(120),
            currentValue: money(30)
        )
        XCTAssertEqual(result.added, .zero)
        XCTAssertEqual(result.corrections, money(30))
        XCTAssertEqual(result.unexplained, .zero)
    }

    // MARK: - Local knowledge and publication

    func testFailedEpochSaveDoesNotMarkTrackingEstablishedAndRetries() throws {
        enum ExpectedFailure: Error { case save }

        let context = try makeContext()
        let defaultsName = #function
        let defaults = UserDefaults(suiteName: defaultsName)!
        defaults.removePersistentDomain(forName: defaultsName)
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        context.insert(card(dateAdded: now.addingTimeInterval(-86_400)))
        try context.save()

        XCTAssertThrowsError(
            try PortfolioEpoch.establishIfNeeded(
                context: context,
                defaults: defaults,
                at: now,
                isCloudSyncing: false,
                save: { _ in throw ExpectedFailure.save }
            )
        )
        XCTAssertNil(PortfolioEpoch.startedAt(defaults: defaults))
        XCTAssertTrue(InventoryLedger(context: context).allEvents().isEmpty)

        XCTAssertEqual(
            try PortfolioEpoch.establishIfNeeded(
                context: context,
                defaults: defaults,
                at: now,
                isCloudSyncing: false
            ),
            now
        )
        XCTAssertEqual(InventoryLedger(context: context).allEvents().count, 1)
    }

    func testBackfillUsesWhenThisDeviceLearnedSyncedPrice() throws {
        let context = try makeContext()
        let remoteFetch = Date(timeIntervalSince1970: 1_900_000_000)
        let localLearned = remoteFetch.addingTimeInterval(7 * 86_400)
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 42,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "v",
                sourceUpdatedAt: remoteFetch,
                fetchedAt: remoteFetch
            )
        )
        context.insert(record)
        try context.save()

        XCTAssertEqual(
            PriceObservationLog(context: context).backfillFromRecords(receivedAt: localLearned),
            1
        )
        XCTAssertEqual(
            PriceObservationLog(context: context).newestObservation(instrumentKey: "instrument")?.receivedAt,
            localLearned
        )
    }

    func testBackfillReusesSuppliedObservationsWithoutInsertingADuplicate() throws {
        let context = try makeContext()
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 42,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "v",
                sourceUpdatedAt: nil,
                fetchedAt: Date(timeIntervalSince1970: 100)
            )
        )
        context.insert(record)

        let supplied = PriceObservation(
            instrumentKey: "instrument",
            kind: .marketUpdate,
            amount: money(42),
            currencyCode: "USD",
            source: .justTCG,
            sourceVariantID: "v",
            marketVariantID: nil,
            effectiveAt: Date(timeIntervalSince1970: 100),
            receivedAt: Date(timeIntervalSince1970: 200),
            isSourceStamped: false
        )

        XCTAssertEqual(
            PriceObservationLog(context: context).backfillFromRecords(
                existingObservations: [supplied]
            ),
            0
        )
        XCTAssertTrue(
            try context.fetch(FetchDescriptor<PriceObservation>()).isEmpty,
            "the supplied snapshot is authoritative for this pass"
        )
    }

    func testBackfillDoesNotSeedWhenTheObservationLogCannotBeRead() throws {
        let context = try makeContext()
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 42,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "v",
                sourceUpdatedAt: nil,
                fetchedAt: Date(timeIntervalSince1970: 100)
            )
        )
        context.insert(record)

        enum ObservationReadError: Error { case unavailable }
        XCTAssertEqual(
            PriceObservationLog(context: context).backfillFromRecordsForTesting {
                throw ObservationReadError.unavailable
            },
            0
        )
        XCTAssertTrue(
            try context.fetch(FetchDescriptor<PriceObservation>()).isEmpty,
            "an unreadable observation table is not an empty baseline"
        )
    }

    func testSyncedPriceRecordChangeBecomesLocalKnowledgeAtReconciliationTime() throws {
        let context = try makeContext()
        let remoteFetch = Date(timeIntervalSince1970: 1_900_000_000)
        let localLearned = remoteFetch.addingTimeInterval(7 * 86_400)
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 20,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "remote-v2",
                sourceUpdatedAt: remoteFetch,
                fetchedAt: remoteFetch
            )
        )
        context.insert(record)
        context.insert(
            PriceObservation(
                instrumentKey: "instrument",
                kind: .marketUpdate,
                amount: money(10),
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "remote-v1",
                marketVariantID: nil,
                effectiveAt: remoteFetch.addingTimeInterval(-120),
                receivedAt: remoteFetch.addingTimeInterval(-60),
                isSourceStamped: true
            )
        )
        try context.save()

        let rows = PriceObservationLog(context: context)
            .reconcileSyncedRecordsAndReturnObservations(learnedAt: localLearned)
        let newest = try XCTUnwrap(
            rows.filter { $0.instrumentKey == "instrument" }
                .max(by: { $0.receivedAt < $1.receivedAt })
        )
        XCTAssertEqual(newest.amount, money(20))
        XCTAssertEqual(newest.receivedAt, localLearned)
        XCTAssertEqual(newest.effectiveAt, remoteFetch)
    }

    func testSyncedForeignCurrencyTransitionWithdrawsUSDValueFromReplay() throws {
        let context = try makeContext()
        let epoch = Date(timeIntervalSince1970: 1_900_000_000)
        let remoteFetch = epoch.addingTimeInterval(120)
        let learnedAt = epoch.addingTimeInterval(180)
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(NormalizedPrice(
            unitMarketPriceUSD: 20, currencyCode: "EUR", source: .cardmarket,
            sourceVariantID: "eur-listing", sourceUpdatedAt: remoteFetch, fetchedAt: remoteFetch
        ))
        context.insert(record)
        context.insert(PriceObservation(
            instrumentKey: "instrument", kind: .marketUpdate, amount: money(10),
            currencyCode: "USD", source: .justTCG, sourceVariantID: "usd-listing",
            marketVariantID: nil, effectiveAt: epoch, receivedAt: epoch, isSourceStamped: true
        ))
        try context.save()

        let log = PriceObservationLog(context: context)
        let rows = log.reconcileSyncedRecordsAndReturnObservations(learnedAt: learnedAt)
        let newest = try XCTUnwrap(rows.max { $0.receivedAt < $1.receivedAt })
        XCTAssertEqual(newest.currencyCode, "EUR")
        XCTAssertEqual(newest.amount, money(20))
        XCTAssertEqual(newest.receivedAt, learnedAt)

        let replay = PortfolioReplayEngine.replay(PortfolioReplayInput(
            events: [entry(kind: .initialBalance, delta: 1, at: epoch.addingTimeInterval(60), instrument: "instrument")],
            observations: rows.map(PortfolioEngine.observationEntry(from:)),
            epoch: epoch, through: learnedAt, timeZoneIdentifier: "UTC"
        ))
        XCTAssertEqual(replay.live?.attribution.currentValue, .zero)
        XCTAssertEqual(replay.live?.attribution.pricingAdjustment, money(-10))
        XCTAssertEqual(replay.live?.attribution.market, .zero)
        XCTAssertEqual(replay.live?.attribution.unexplained, .zero)
        XCTAssertEqual(log.reconcileSyncedRecordsAndReturnObservations(
            learnedAt: learnedAt.addingTimeInterval(1)
        ).count, 2)
    }

    func testOutOfOrderSyncedPriceDoesNotOverwriteNewerLocalKnowledge() throws {
        let context = try makeContext()
        let newerKnowledge = Date(timeIntervalSince1970: 2_000)
        let staleRemoteFetch = Date(timeIntervalSince1970: 1_000)
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 10,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "stale",
                sourceUpdatedAt: staleRemoteFetch,
                fetchedAt: staleRemoteFetch
            )
        )
        context.insert(record)
        let existing = PriceObservation(
            instrumentKey: "instrument",
            kind: .marketUpdate,
            amount: money(20),
            currencyCode: "USD",
            source: .justTCG,
            sourceVariantID: "newer",
            marketVariantID: nil,
            effectiveAt: newerKnowledge,
            receivedAt: newerKnowledge,
            isSourceStamped: true
        )
        context.insert(existing)
        try context.save()

        let rows = PriceObservationLog(context: context)
            .reconcileSyncedRecordsAndReturnObservations(
                learnedAt: newerKnowledge.addingTimeInterval(60)
            )
        XCTAssertEqual(rows.filter { $0.instrumentKey == "instrument" }.count, 1)
        XCTAssertEqual(rows.first?.amount, money(20))
    }

    func testNewerSourceClockIsAcceptedEvenWhenItsReceiptIsOlderThanLocalKnowledge() throws {
        let context = try makeContext()
        let previousSourceClock = Date(timeIntervalSince1970: 1_000)
        let localReceipt = Date(timeIntervalSince1970: 2_000)
        let newerSourceClock = Date(timeIntervalSince1970: 1_500)
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 30,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "newer",
                sourceUpdatedAt: newerSourceClock,
                fetchedAt: newerSourceClock
            )
        )
        context.insert(record)
        context.insert(
            PriceObservation(
                instrumentKey: "instrument",
                kind: .marketUpdate,
                amount: money(20),
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "older",
                marketVariantID: nil,
                effectiveAt: previousSourceClock,
                receivedAt: localReceipt,
                isSourceStamped: true
            )
        )
        try context.save()

        let rows = PriceObservationLog(context: context)
            .reconcileSyncedRecordsAndReturnObservations(
                learnedAt: localReceipt.addingTimeInterval(60)
            )
        let instrumentRows = rows.filter { $0.instrumentKey == "instrument" }
        XCTAssertEqual(instrumentRows.count, 2)
        XCTAssertEqual(instrumentRows.max(by: { $0.receivedAt < $1.receivedAt })?.amount, money(30))
    }

    func testEqualSourceClockAcceptsAChangedValueForDecisionRules() throws {
        let context = try makeContext()
        let sourceClock = Date(timeIntervalSince1970: 3_000)
        let learnedAt = Date(timeIntervalSince1970: 4_000)
        let record = PriceRecord(key: "equal-stamp", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 30,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "new",
                sourceUpdatedAt: sourceClock,
                fetchedAt: sourceClock
            )
        )
        context.insert(record)
        context.insert(
            PriceObservation(
                instrumentKey: "equal-stamp",
                kind: .marketUpdate,
                amount: money(20),
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "old",
                marketVariantID: nil,
                effectiveAt: sourceClock,
                receivedAt: sourceClock,
                isSourceStamped: true
            )
        )
        try context.save()

        let rows = PriceObservationLog(context: context)
            .reconcileSyncedRecordsAndReturnObservations(learnedAt: learnedAt)

        let instrumentRows = rows.filter { $0.instrumentKey == "equal-stamp" }
        XCTAssertEqual(instrumentRows.count, 2)
        XCTAssertEqual(
            instrumentRows.max(by: { $0.receivedAt < $1.receivedAt })?.amount,
            money(30)
        )
    }

    func testSyncedInvalidationCreatesLocalKnowledgeEvenWithoutPriorObservation() throws {
        let context = try makeContext()
        let remoteFetch = Date(timeIntervalSince1970: 1_900_000_000)
        let localLearned = remoteFetch.addingTimeInterval(7 * 86_400)
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 20,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "remote-v2",
                sourceUpdatedAt: remoteFetch,
                fetchedAt: remoteFetch
            )
        )
        _ = record.invalidate(at: remoteFetch.addingTimeInterval(60))
        context.insert(record)
        try context.save()

        let rows = PriceObservationLog(context: context)
            .reconcileSyncedRecordsAndReturnObservations(learnedAt: localLearned)
        let invalidation = try XCTUnwrap(rows.first)
        XCTAssertEqual(invalidation.kind, .explicitInvalidation)
        XCTAssertNil(invalidation.amount)
        XCTAssertEqual(invalidation.receivedAt, localLearned)
    }

    func testDuplicatePriceRecordsResolveByEvidenceAndConvergeOnWrite() throws {
        let context = try makeContext()
        let key = PriceRecord.key(game: .pokemon, printingID: "p", variantID: nil)
        let older = PriceRecord(key: key, game: .pokemon, printingID: "p", variantID: nil)
        older.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 10,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "older",
                sourceUpdatedAt: nil,
                fetchedAt: Date(timeIntervalSince1970: 100)
            )
        )
        let newer = PriceRecord(key: key, game: .pokemon, printingID: "p", variantID: nil)
        newer.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 20,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "newer",
                sourceUpdatedAt: nil,
                fetchedAt: Date(timeIntervalSince1970: 200)
            )
        )
        context.insert(older)
        context.insert(newer)
        try context.save()

        XCTAssertEqual(PriceStore(context: context).record(forKey: key)?.unitMarketPriceUSD, 20)
        XCTAssertTrue(
            PriceStore(context: context).store(
                .price(
                    NormalizedPrice(
                        unitMarketPriceUSD: 30,
                        currencyCode: "USD",
                        source: .justTCG,
                        sourceVariantID: "repaired",
                        sourceUpdatedAt: nil,
                        fetchedAt: Date(timeIntervalSince1970: 300)
                    )
                ),
                game: .pokemon,
                printingID: "p",
                variantID: nil,
                at: Date(timeIntervalSince1970: 300)
            )
        )
        XCTAssertTrue(PriceStore(context: context).save())
        let records = try context.fetch(
            FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.key == key })
        )
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.unitMarketPriceUSD, 30)
    }

    func testDuplicateInvalidationWinsOverAnOlderUsableRecord() throws {
        let context = try makeContext()
        let usable = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        usable.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 10,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "usable",
                sourceUpdatedAt: nil,
                fetchedAt: Date(timeIntervalSince1970: 100)
            )
        )
        let invalidated = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        invalidated.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 99,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "withdrawn",
                sourceUpdatedAt: nil,
                fetchedAt: Date(timeIntervalSince1970: 100)
            )
        )
        _ = invalidated.invalidate(at: Date(timeIntervalSince1970: 200))
        context.insert(usable)
        context.insert(invalidated)
        try context.save()

        let selected = try XCTUnwrap(PriceStore(context: context).record(forKey: "instrument"))
        XCTAssertTrue(selected.isInvalidated)
        XCTAssertNil(selected.effectiveUnitMarketPriceUSD)
    }

    func testSyncedOwnershipEpochDoesNotBackdateLocalKnowledgeEpoch() throws {
        let context = try makeContext()
        let defaults = UserDefaults(suiteName: #function)!
        defaults.removePersistentDomain(forName: #function)
        defer { defaults.removePersistentDomain(forName: #function) }
        let old = Date(timeIntervalSince1970: 1_900_000_000)
        let now = old.addingTimeInterval(20 * 86_400)
        context.insert(
            InventoryEvent(
                operationID: UUID(), leg: nil, kind: .initialBalance, source: .catalog,
                collectionKey: "position", priceStorageKey: "instrument", deltaQuantity: 1,
                occurredAt: old, valuation: .unpriced
            )
        )
        try context.save()

        XCTAssertNil(PortfolioEpoch.startedAt(defaults: defaults))
        XCTAssertEqual(
            try PortfolioEpoch.establishIfNeeded(
                context: context,
                defaults: defaults,
                at: now,
                isCloudSyncing: false
            ),
            now
        )
    }

    func testPublisherMaterializesEveryMissedDayWithHistoricalCoverage() throws {
        let context = try makeContext()
        let zone = TimeZone(secondsFromGMT: 0)!
        let calendar = PortfolioCalendar.calendar(in: zone)
        let epochDay = calendar.date(from: DateComponents(year: 2026, month: 8, day: 20))!
        let lastDay = calendar.date(from: DateComponents(year: 2026, month: 8, day: 26))!
        let event = entry(kind: .initialBalance, delta: 1, at: epochDay.addingTimeInterval(60))
        let price = observation(100, at: epochDay.addingTimeInterval(120))
        context.insert(
            PriceCheckDay(
                instrumentKey: "instrument",
                portfolioDay: epochDay,
                lastSuccessfulCheckAt: epochDay.addingTimeInterval(180),
                source: .justTCG
            )
        )

        try context.save()

        // Through the replay and the real storage adapter, so the bulk coverage
        // fetch is exercised rather than a hand-built index.
        let through = PortfolioCalendar.boundary(afterDay: lastDay, in: zone)
        let replay = PortfolioReplayEngine.replay(
            PortfolioReplayInput(
                events: [event],
                observations: [price],
                coverage: PortfolioReplaySnapshotBuilder.coverageIndex(
                    context: context, from: epochDay, through: through, timeZone: zone
                ),
                epoch: epochDay.addingTimeInterval(30),
                through: through,
                timeZoneIdentifier: zone.identifier
            )
        )
        _ = PortfolioEngine.publish(replay.days, timeZone: zone, context: context)

        let closes = try PortfolioEngine.allCloses(in: context)
        XCTAssertEqual(closes.count, 7)
        XCTAssertEqual(closes.first?.coverageState, .complete)
        XCTAssertEqual(closes.first?.carriedForwardValue, .zero)
        XCTAssertEqual(closes.last?.coverageState, .partial)
        XCTAssertEqual(closes.last?.carriedForwardValue, money(100))
    }

    // MARK: - Read-side idempotency and invalidation

    func testReadSideCanonicalizesCloudKitDuplicatesAndSurfacesConflicts() throws {
        let context = try makeContext()
        let operationID = UUID()
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        let first = InventoryEvent(
            operationID: operationID, leg: nil, kind: .acquire, source: .catalog,
            collectionKey: "position", priceStorageKey: "instrument", deltaQuantity: 1,
            occurredAt: date, valuation: .unpriced
        )
        first.eventID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let identical = InventoryEvent(
            operationID: operationID, leg: nil, kind: .acquire, source: .catalog,
            collectionKey: "position", priceStorageKey: "instrument", deltaQuantity: 1,
            occurredAt: date, valuation: .unpriced
        )
        identical.eventID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let conflict = InventoryEvent(
            operationID: operationID, leg: nil, kind: .acquire, source: .catalog,
            collectionKey: "position", priceStorageKey: "instrument", deltaQuantity: 2,
            occurredAt: date, valuation: .unpriced
        )
        conflict.eventID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        context.insert(first)
        context.insert(identical)
        context.insert(conflict)
        try context.save()

        let reading = InventoryLedger(context: context).read()

        // Two of the three rows are equivalent retries and collapse. The third
        // describes a different change under the same leg identity, so no row
        // from that group is counted — counting the lowest UUID would decide
        // the portfolio total by sort order.
        XCTAssertEqual(reading.events.count, 0)
        XCTAssertFalse(reading.isAuthoritative)
        XCTAssertEqual(reading.defects.map(\.reason), [.conflictingPayloadForIdempotencyKey])
    }

    func testConflictingLedgerRowsPauseHistoryWithoutHidingCurrentValue() async throws {
        let context = try makeContext()
        let operationID = UUID()
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        for (index, delta) in [1, 2].enumerated() {
            let event = InventoryEvent(
                operationID: operationID, leg: nil, kind: .acquire, source: .catalog,
                collectionKey: "position", priceStorageKey: "instrument", deltaQuantity: delta,
                occurredAt: date, valuation: .unpriced
            )
            event.eventID = UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index + 1)")!
            context.insert(event)
        }
        context.insert(card(key: "position", quantity: 1))
        try context.save()

        let engine = PortfolioEngine()
        await engine.recomputeAndWait(context: context, now: date.addingTimeInterval(86_400 * 2))

        guard let summary = engine.summary else { return XCTFail("no summary") }
        XCTAssertFalse(summary.isAuthoritative)
        XCTAssertTrue(summary.defects.contains { $0.reason == .conflictingPayloadForIdempotencyKey })
        // Paused, not published: no close may be written from a reading the
        // app already knows is untrustworthy.
        XCTAssertNil(summary.attribution)
        XCTAssertEqual(try PortfolioEngine.allCloses(in: context).count, 0)
    }

    func testLedgerProjectionMismatchAlsoPausesPublication() async throws {
        // The ledger says one copy, the collection holds three. Today already
        // surfaced this; now it also stops the app publishing a close it has
        // just proved it cannot support.
        let context = try makeContext()
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        context.insert(
            InventoryEvent(
                operationID: UUID(), leg: nil, kind: .acquire, source: .catalog,
                collectionKey: "position", priceStorageKey: "instrument", deltaQuantity: 1,
                occurredAt: date, valuation: .unpriced
            )
        )
        context.insert(card(key: "position", quantity: 3))
        try context.save()

        let engine = PortfolioEngine()
        await engine.recomputeAndWait(context: context, now: date.addingTimeInterval(86_400 * 2))

        guard let summary = engine.summary else { return XCTFail("no summary") }
        XCTAssertFalse(summary.isAuthoritative)
        XCTAssertTrue(
            summary.defects.contains {
                $0.reason == .quantityMismatch && $0.detail == "ledger 1, collection 3"
            }
        )
        XCTAssertNil(summary.attribution)
        XCTAssertEqual(try PortfolioEngine.allCloses(in: context).count, 0)
    }

    func testQuantityRepairAppendsOneAdjustmentPerMismatchedPosition() throws {
        let context = try makeContext()
        let first = card(key: "repair-one", quantity: 3)
        let second = card(key: "repair-two", quantity: 2)
        context.insert(first)
        context.insert(second)
        let ledger = InventoryLedger(context: context)
        let firstOperationID = UUID()
        _ = ledger.record(
            first,
            kind: .acquire,
            source: .scan,
            deltaQuantity: 1,
            operationID: firstOperationID
        )
        let secondOperationID = UUID()
        _ = ledger.record(
            second,
            kind: .acquire,
            source: .scan,
            deltaQuantity: 1,
            operationID: secondOperationID
        )
        context.insert(
            CollectionActivity(
                card: first,
                source: .scan,
                quantity: 1,
                ledgerOperationIDs: [firstOperationID]
            )
        )
        context.insert(
            CollectionActivity(
                card: second,
                source: .scan,
                quantity: 1,
                ledgerOperationIDs: [secondOperationID]
            )
        )
        try context.save()

        let defects = [first, second].map {
            LedgerIntegrityDefect(
                reason: .quantityMismatch,
                collectionKey: $0.collectionKey,
                detail: "ledger 1, collection \($0.quantity)"
            )
        }
        try CollectionStore.repairQuantityMismatches(defects, in: context)

        let events = try ledger.allEventsThrowing()
        let adjustments = events.filter { $0.kind == .quantityAdjust }
        XCTAssertEqual(adjustments.count, 2)
        XCTAssertEqual(Set(adjustments.map(\.operationID)).count, 2)
        XCTAssertEqual(InventoryLedger.quantities(from: events)[first.collectionKey], 3)
        XCTAssertEqual(InventoryLedger.quantities(from: events)[second.collectionKey], 2)
        XCTAssertEqual(first.quantity, 3)
        XCTAssertEqual(second.quantity, 2)
    }

    func testQuantityRepairRejectsMixedDefectsWithoutMutation() throws {
        let context = try makeContext()
        let owned = card(key: "repair-mixed", quantity: 2)
        context.insert(owned)
        let ledger = InventoryLedger(context: context)
        _ = ledger.record(
            owned,
            kind: .acquire,
            source: .scan,
            deltaQuantity: 1,
            operationID: UUID()
        )
        try context.save()
        let defects = [
            LedgerIntegrityDefect(
                reason: .quantityMismatch,
                collectionKey: owned.collectionKey,
                detail: "ledger 1, collection 2"
            ),
            LedgerIntegrityDefect(
                reason: .orphanedCorrectionLeg,
                collectionKey: owned.collectionKey,
                detail: "missing correction leg"
            )
        ]

        XCTAssertThrowsError(
            try CollectionStore.repairQuantityMismatches(defects, in: context)
        )
        XCTAssertEqual(try ledger.allEventsThrowing().count, 1)
        XCTAssertEqual(owned.quantity, 2)
    }

    func testEquivalentBaselineDuplicatesCanonicalizeToEarliestOwnershipTime() throws {
        let context = try makeContext()
        let operationID = PortfolioEpoch.baselineOperationID(collectionKey: "position")
        let earlier = Date(timeIntervalSince1970: 2_000_000_000)
        let later = earlier.addingTimeInterval(86_400)

        let firstKnown = InventoryEvent(
            operationID: operationID, leg: nil, kind: .initialBalance, source: .catalog,
            collectionKey: "position", priceStorageKey: "instrument", deltaQuantity: 1,
            occurredAt: earlier, valuation: .unpriced
        )
        firstKnown.eventID = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!

        let laterRandomWinner = InventoryEvent(
            operationID: operationID, leg: nil, kind: .initialBalance, source: .catalog,
            collectionKey: "position", priceStorageKey: "instrument", deltaQuantity: 1,
            occurredAt: later, valuation: .unpriced
        )
        laterRandomWinner.eventID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

        context.insert(firstKnown)
        context.insert(laterRandomWinner)
        try context.save()

        let events = InventoryLedger(context: context).allEvents()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.eventID, firstKnown.eventID)
        XCTAssertEqual(events.first?.occurredAt, earlier)
    }

    // MARK: - CSV integration

    func testCSVImportedPriceAttributesValueToAddedNotPricingAdjustment() throws {
        let context = try makeContext()
        let plan = CollectionCSVImportPlan(
            entries: [
                CollectionCSVEntry(
                    collectionKey: "csv-printing",
                    game: .pokemon,
                    providerID: "csv-printing",
                    name: "Imported Collection",
                    setName: "Imported Set",
                    setCode: "CSV",
                    cardNumber: "7",
                    rarity: nil,
                    imageURL: nil,
                    thumbnailURL: nil,
                    variant: nil,
                    importedMarketPriceUSD: 7_000,
                    importedPriceAsOf: Date(timeIntervalSince1970: 1_900_000_000),
                    quantity: 1,
                    dateAdded: Date(timeIntervalSince1970: 1_800_000_000)
                )
            ],
            skippedRows: 0,
            skippedCSVText: nil
        )

        let imported = try CollectionCSV.apply(plan, to: context)
        XCTAssertTrue(imported.failedRows.isEmpty)

        let events = InventoryLedger(context: context).allEvents().map(PortfolioEngine.entry(from:))
        let observations = try PortfolioEngine.observations(in: context)
        let eventTime = try XCTUnwrap(events.first?.occurredAt)
        XCTAssertEqual(observations.first?.receivedAt, eventTime)
        XCTAssertEqual(events.first?.priceReceivedAtEvent, eventTime)

        let attribution = PortfolioClose.attribute(
            events: events,
            observations: observations,
            boundary: eventTime.addingTimeInterval(-1),
            now: eventTime.addingTimeInterval(1),
            currentValue: money(7_000)
        )

        XCTAssertEqual(attribution.added, money(7_000))
        XCTAssertEqual(attribution.newlyAddedValue, .zero)
        XCTAssertEqual(attribution.pricingAdjustment, .zero)
        XCTAssertEqual(attribution.market, .zero)
        XCTAssertEqual(attribution.unexplained, .zero)
    }

    func testCSVImportedWithoutPriceThenRefreshedShowsNewPortfolioAddition() throws {
        let context = try makeContext()
        let plan = CollectionCSVImportPlan(
            entries: [
                CollectionCSVEntry(
                    collectionKey: "csv-printing",
                    game: .pokemon,
                    providerID: "csv-printing",
                    name: "Imported Without Price",
                    setName: "Imported Set",
                    setCode: "CSV",
                    cardNumber: "8",
                    rarity: nil,
                    imageURL: nil,
                    thumbnailURL: nil,
                    variant: nil,
                    importedMarketPriceUSD: nil,
                    importedPriceAsOf: nil,
                    quantity: 1,
                    dateAdded: Date(timeIntervalSince1970: 1_800_000_000)
                )
            ],
            skippedRows: 0,
            skippedCSVText: nil
        )

        let imported = try CollectionCSV.apply(plan, to: context)
        XCTAssertTrue(imported.failedRows.isEmpty)
        let events = InventoryLedger(context: context).allEvents().map(PortfolioEngine.entry(from:))
        let eventTime = try XCTUnwrap(events.first?.occurredAt)
        let card = try XCTUnwrap(try context.fetch(FetchDescriptor<CollectedCard>()).first)
        let refreshedAt = eventTime.addingTimeInterval(60)

        PriceStore(context: context).store(
            .price(
                NormalizedPrice(
                    unitMarketPriceUSD: 7_000,
                    currencyCode: "USD",
                    source: .justTCG,
                    sourceVariantID: "refreshed-variant",
                    sourceUpdatedAt: nil,
                    fetchedAt: refreshedAt
                )
            ),
            game: CardGame(rawValue: card.game) ?? .pokemon,
            printingID: card.priceStorageID,
            variantID: card.variantID,
            at: refreshedAt
        )

        let attribution = PortfolioClose.attribute(
            events: events,
            observations: try PortfolioEngine.observations(in: context),
            boundary: eventTime.addingTimeInterval(-1),
            now: refreshedAt.addingTimeInterval(1),
            currentValue: money(7_000)
        )

        XCTAssertEqual(events.first?.kind, .recordExisting)
        XCTAssertEqual(attribution.added, .zero)
        XCTAssertEqual(attribution.newlyAddedValue, money(7_000))
        XCTAssertEqual(attribution.pricingAdjustment, .zero)
        XCTAssertEqual(attribution.unexplained, .zero)
    }

    func testExplicitInvalidationCannotFallBackToMutablePriceRecord() throws {
        let context = try makeContext()
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 42,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "v",
                sourceUpdatedAt: nil,
                fetchedAt: Date(timeIntervalSince1970: 1_000)
            )
        )
        context.insert(record)
        let invalidatedAt = Date(timeIntervalSince1970: 2_000)
        _ = try XCTUnwrap(
            PriceObservationLog(context: context).recordInvalidation(
                instrumentKey: "instrument",
                source: .justTCG,
                at: invalidatedAt
            )
        )
        try context.save()

        XCTAssertNil(InventoryLedger(context: context).valuation(forPriceKey: "instrument").unitPrice)
        XCTAssertNil(record.unitMarketPriceUSD)
        XCTAssertEqual(record.invalidatedAt, invalidatedAt)
    }

    func testInvalidationMirrorsIntoCollectionReadPathAndBlocksLegacyFallback() throws {
        let context = try makeContext()
        let card = CollectedCard(
            collectionKey: "collection",
            game: .pokemon,
            providerID: "printing",
            name: "Test Card",
            setName: "Test Set",
            setCode: "TST",
            cardNumber: "1",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: .normal,
            variantResolution: .imported
        )
        card.itemKindRaw = CollectionItemKind.sealedProduct.rawValue
        card.justTCGVariantID = "market-variant"
        card.justTCGAPIVersion = "v1"
        let canonical = PriceRecord(
            key: card.priceKey,
            game: .pokemon,
            printingID: card.priceStorageID,
            variantID: card.variantID
        )
        canonical.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 42,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "wrong-listing",
                sourceUpdatedAt: nil,
                fetchedAt: Date(timeIntervalSince1970: 100)
            )
        )
        context.insert(card)
        context.insert(canonical)
        let legacyKey = try XCTUnwrap(card.legacyPriceKeys.first)
        let legacy = PriceRecord(
            key: legacyKey,
            game: .pokemon,
            printingID: card.providerID,
            variantID: card.variantID
        )
        legacy.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 99,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "legacy-listing",
                sourceUpdatedAt: nil,
                fetchedAt: Date(timeIntervalSince1970: 100)
            )
        )
        context.insert(legacy)
        try context.save()

        let invalidatedAt = Date(timeIntervalSince1970: 200)
        let invalidation = try XCTUnwrap(
            PriceObservationLog(context: context).recordInvalidation(
                instrumentKey: canonical.key,
                source: .justTCG,
                at: invalidatedAt
            )
        )
        try context.save()

        let visible = PriceStore.record(
            for: card,
            in: [canonical.key: canonical, legacy.key: legacy]
        )
        XCTAssertEqual(invalidation.kind, .explicitInvalidation)
        XCTAssertTrue(canonical.isInvalidated)
        XCTAssertTrue(legacy.effectiveUnitMarketPriceUSD != nil)
        XCTAssertTrue(visible === canonical)
        XCTAssertNil(visible?.unitMarketPriceUSD)
        XCTAssertNil(visible?.display.amount)
        XCTAssertEqual(canonical.invalidatedAt, invalidatedAt)

        XCTAssertEqual(
            InventoryLedger(context: context).priceStorageKey(for: card),
            canonical.key,
            "Scalar ledger attribution must retain the invalidated canonical key."
        )
        let bulk = PortfolioReplaySnapshotBuilder.valuationIndex(
            observations: try context.fetch(FetchDescriptor<PriceObservation>()),
            records: try context.fetch(FetchDescriptor<PriceRecord>())
        )
        XCTAssertEqual(
            bulk.priceStorageKey(for: card),
            canonical.key,
            "Bulk attribution must retain the invalidated canonical key."
        )
    }

    func testInvalidationStillWinsOverNewerUnusableObservationInScalarAndBulkReads() throws {
        let context = try makeContext()
        let recordDate = Date(timeIntervalSince1970: 100)
        let invalidatedAt = Date(timeIntervalSince1970: 200)
        let laterObservationAt = Date(timeIntervalSince1970: 300)
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 42,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "wrong-listing",
                sourceUpdatedAt: nil,
                fetchedAt: recordDate
            )
        )
        context.insert(record)
        context.insert(
            PriceObservation(
                instrumentKey: "instrument",
                kind: .marketUpdate,
                amount: money(42),
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "wrong-listing",
                marketVariantID: nil,
                effectiveAt: recordDate,
                receivedAt: recordDate,
                isSourceStamped: false
            )
        )
        try context.save()

        _ = try XCTUnwrap(
            PriceObservationLog(context: context).recordInvalidation(
                instrumentKey: "instrument",
                source: .justTCG,
                at: invalidatedAt
            )
        )
        context.insert(
            PriceObservation(
                instrumentKey: "instrument",
                kind: .marketUpdate,
                amount: money(99),
                currencyCode: "EUR",
                source: .cardmarket,
                sourceVariantID: "foreign-listing",
                marketVariantID: nil,
                effectiveAt: laterObservationAt,
                receivedAt: laterObservationAt,
                isSourceStamped: true
            )
        )
        try context.save()

        let scalar = InventoryLedger(context: context).valuation(forPriceKey: "instrument")
        let bulk = PortfolioReplaySnapshotBuilder.valuationIndex(
            observations: try context.fetch(FetchDescriptor<PriceObservation>()),
            records: try context.fetch(FetchDescriptor<PriceRecord>())
        )

        XCTAssertNil(scalar.unitPrice)
        XCTAssertNil(bulk.valuation(for: "instrument").unitPrice)
    }

    func testNewerUSDObservationCanArriveAfterInvalidationWatermark() throws {
        let context = try makeContext()
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 42,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "old-listing",
                sourceUpdatedAt: nil,
                fetchedAt: Date(timeIntervalSince1970: 100)
            )
        )
        _ = record.invalidate(at: Date(timeIntervalSince1970: 200))
        context.insert(record)
        context.insert(
            PriceObservation(
                instrumentKey: "instrument",
                kind: .marketUpdate,
                amount: money(99),
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "new-listing",
                marketVariantID: nil,
                effectiveAt: Date(timeIntervalSince1970: 300),
                receivedAt: Date(timeIntervalSince1970: 300),
                isSourceStamped: true
            )
        )
        try context.save()

        let scalar = InventoryLedger(context: context).valuation(forPriceKey: "instrument")
        let bulk = PortfolioReplaySnapshotBuilder.valuationIndex(
            observations: try context.fetch(FetchDescriptor<PriceObservation>()),
            records: try context.fetch(FetchDescriptor<PriceRecord>())
        )

        XCTAssertEqual(scalar.unitPrice, money(99))
        XCTAssertEqual(bulk.valuation(for: "instrument").unitPrice, money(99))
    }

    func testFreshPriceReplacesAnInvalidationButStalePriceCannot() throws {
        let context = try makeContext()
        let key = PriceRecord.key(game: .pokemon, printingID: "p", variantID: "normal")
        let initial = Date(timeIntervalSince1970: 100)
        let invalidatedAt = Date(timeIntervalSince1970: 200)
        let store = PriceStore(context: context)

        store.store(
            .price(
                NormalizedPrice(
                    unitMarketPriceUSD: 42,
                    currencyCode: "USD",
                    source: .justTCG,
                    sourceVariantID: "old-listing",
                    sourceUpdatedAt: nil,
                    fetchedAt: initial
                )
            ),
            game: .pokemon,
            printingID: "p",
            variantID: "normal",
            at: initial
        )
        let record = try XCTUnwrap(store.record(forKey: key))
        _ = try XCTUnwrap(
            PriceObservationLog(context: context).recordInvalidation(
                instrumentKey: key,
                source: .justTCG,
                at: invalidatedAt
            )
        )

        store.store(
            .price(
                NormalizedPrice(
                    unitMarketPriceUSD: 7,
                    currencyCode: "USD",
                    source: .justTCG,
                    sourceVariantID: "stale-listing",
                    sourceUpdatedAt: nil,
                    fetchedAt: initial
                )
            ),
            game: .pokemon,
            printingID: "p",
            variantID: "normal",
            at: initial
        )
        XCTAssertTrue(record.isInvalidated)
        XCTAssertNil(record.unitMarketPriceUSD)
        XCTAssertNil(InventoryLedger(context: context).valuation(forPriceKey: key).unitPrice)
        XCTAssertEqual(
            PriceObservationLog(context: context).observations(instrumentKey: key).count,
            2,
            "a response received before invalidation must not append stale value evidence"
        )

        let fresh = invalidatedAt.addingTimeInterval(1)
        store.store(
            .price(
                NormalizedPrice(
                    unitMarketPriceUSD: 9,
                    currencyCode: "USD",
                    source: .justTCG,
                    sourceVariantID: "new-listing",
                    sourceUpdatedAt: nil,
                    fetchedAt: fresh
                )
            ),
            game: .pokemon,
            printingID: "p",
            variantID: "normal",
            at: fresh
        )

        XCTAssertFalse(record.isInvalidated)
        XCTAssertEqual(record.unitMarketPriceUSD, 9)
        XCTAssertEqual(PriceObservationLog(context: context).observations(instrumentKey: key).count, 3)
        XCTAssertEqual(InventoryLedger(context: context).valuation(forPriceKey: key).unitPrice, money(9))
    }

    func testOlderInvalidationCannotWithdrawAFreshPrice() throws {
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        let fresh = Date(timeIntervalSince1970: 300)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 9,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "new-listing",
                sourceUpdatedAt: nil,
                fetchedAt: fresh
            )
        )

        XCTAssertFalse(record.invalidate(at: Date(timeIntervalSince1970: 200)))
        XCTAssertFalse(record.isInvalidated)
        XCTAssertEqual(record.unitMarketPriceUSD, 9)
    }

    func testScalarAndBulkValuationFallBackFromNewerNonUSDObservationToUSDRecord() throws {
        let context = try makeContext()
        let recordDate = Date(timeIntervalSince1970: 1_700_000_000)
        let observationDate = recordDate.addingTimeInterval(60)
        let record = PriceRecord(key: "instrument", game: .pokemon, printingID: "p", variantID: nil)
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 42,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "usd-listing",
                sourceUpdatedAt: recordDate,
                fetchedAt: recordDate
            )
        )
        context.insert(record)
        context.insert(
            PriceObservation(
                instrumentKey: "instrument",
                kind: .marketUpdate,
                amount: money(99),
                currencyCode: "EUR",
                source: .cardmarket,
                sourceVariantID: "eur-listing",
                marketVariantID: nil,
                effectiveAt: observationDate,
                receivedAt: observationDate,
                isSourceStamped: true
            )
        )
        try context.save()

        let scalar = InventoryLedger(context: context).valuation(forPriceKey: "instrument")
        let observations = try context.fetch(FetchDescriptor<PriceObservation>())
        let records = try context.fetch(FetchDescriptor<PriceRecord>())
        let bulk = PortfolioReplaySnapshotBuilder.valuationIndex(
            observations: observations,
            records: records
        )

        XCTAssertEqual(scalar.unitPrice, money(42))
        XCTAssertEqual(scalar.source, .justTCG)
        XCTAssertEqual(bulk.valuation(for: "instrument"), scalar)
    }

    func testAsOfBulkValuationMatchesReplayWhenRefreshEvidenceArrivesAfterCutoff() throws {
        let context = try makeContext()
        let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
        let before = cutoff.addingTimeInterval(-60)
        let after = cutoff.addingTimeInterval(60)

        let record = PriceRecord(
            key: "instrument",
            game: .pokemon,
            printingID: "p",
            variantID: nil
        )
        _ = record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 1.21,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "new-listing",
                sourceUpdatedAt: nil,
                fetchedAt: after
            )
        )
        context.insert(record)
        context.insert(
            PriceObservation(
                instrumentKey: "instrument",
                kind: .marketUpdate,
                amount: money(0.99),
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "old-listing",
                marketVariantID: nil,
                effectiveAt: before,
                receivedAt: before,
                isSourceStamped: false
            )
        )
        context.insert(
            PriceObservation(
                instrumentKey: "instrument",
                kind: .marketUpdate,
                amount: money(1.21),
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "new-listing",
                marketVariantID: nil,
                effectiveAt: after,
                receivedAt: after,
                isSourceStamped: false
            )
        )
        try context.save()

        let rows = try context.fetch(FetchDescriptor<PriceObservation>())
        let records = try context.fetch(FetchDescriptor<PriceRecord>())
        let asOf = PortfolioReplaySnapshotBuilder.valuationIndex(
            observations: rows,
            records: records,
            asOf: cutoff
        )
        XCTAssertEqual(asOf.valuation(for: "instrument").unitPrice, money(0.99))

        let replay = PortfolioReplayEngine.replay(
            PortfolioReplayInput(
                events: [entry(
                    kind: .initialBalance,
                    delta: 1,
                    at: before.addingTimeInterval(1),
                    instrument: "instrument"
                )],
                observations: rows.map(PortfolioEngine.observationEntry(from:)),
                epoch: before.addingTimeInterval(-1),
                through: cutoff,
                timeZoneIdentifier: "UTC"
            )
        )
        var attribution = try XCTUnwrap(replay.live?.attribution)
        attribution.currentValue = try XCTUnwrap(asOf.valuation(for: "instrument").unitPrice)
        XCTAssertEqual(attribution.unexplained, .zero)
    }

    func testLiveComputationUsesACutoffAfterSamePassReconciliationBackfill() async throws {
        let context = try makeContext()
        let through = Date.now.addingTimeInterval(-60)
        let epoch = through.addingTimeInterval(-3_600)
        let owned = card(key: "live-backfill", dateAdded: epoch)
        context.insert(owned)

        let record = PriceRecord(
            key: owned.priceKey,
            game: .pokemon,
            printingID: owned.providerID,
            variantID: owned.variantID
        )
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 42,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "backfill",
                sourceUpdatedAt: through.addingTimeInterval(-20),
                fetchedAt: through.addingTimeInterval(-20)
            )
        )
        context.insert(record)
        context.insert(
            InventoryEvent(
                operationID: UUID(),
                leg: nil,
                kind: .initialBalance,
                source: .catalog,
                collectionKey: owned.collectionKey,
                priceStorageKey: owned.priceKey,
                deltaQuantity: 1,
                occurredAt: epoch,
                valuation: .unpriced
            )
        )
        try context.save()

        let actor = PortfolioComputationActor(modelContainer: context.container)
        let computation = await actor.compute(
            epoch: epoch,
            liveInstant: through,
            timeZoneIdentifier: "UTC"
        )

        XCTAssertEqual(computation.valuation.value, money(42))
        XCTAssertEqual(computation.holdings.first?.unitPrice, money(42))
    }

    func testLivePriceDeltasExcludeUnsupportedCurrenciesAndHandleTransitions() async throws {
        let context = try makeContext()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let owned = card(key: "currency-transition", dateAdded: now)
        context.insert(owned)

        let record = PriceRecord(
            key: owned.priceKey,
            game: .pokemon,
            printingID: owned.providerID,
            variantID: owned.variantID
        )
        record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 10,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "usd",
                sourceUpdatedAt: now,
                fetchedAt: now
            )
        )
        context.insert(record)
        context.insert(
            InventoryEvent(
                operationID: UUID(),
                leg: nil,
                kind: .initialBalance,
                source: .catalog,
                collectionKey: owned.collectionKey,
                priceStorageKey: owned.priceKey,
                deltaQuantity: 1,
                occurredAt: now,
                valuation: .unpriced
            )
        )
        try context.save()

        let engine = PortfolioEngine()
        await engine.recomputeAndWait(context: context, now: now)
        XCTAssertEqual(engine.summary?.currentValue, money(10))
        let replayValue = engine.replaySummary?.currentValue

        engine.applyPriceDeltas([
            PriceDelta(
                key: owned.priceKey,
                display: PriceDisplay(amount: 25, currencyCode: "EUR")
            )
        ])
        XCTAssertEqual(engine.summary?.currentValue, .zero)
        XCTAssertNil(engine.holdings.first?.unitPrice)

        engine.applyPriceDeltas([
            PriceDelta(
                key: owned.priceKey,
                display: PriceDisplay(amount: 30, currencyCode: "USD")
            )
        ])
        XCTAssertEqual(engine.summary?.currentValue, money(30))
        XCTAssertEqual(engine.replaySummary?.currentValue, replayValue,
                       "History must keep the value that matches the replay attribution")
        XCTAssertEqual(engine.holdings.first?.unitPrice, money(30))

        engine.applyPriceDeltas([
            PriceDelta(
                key: owned.priceKey,
                display: PriceDisplay(amount: 5, currencyCode: "EUR")
            )
        ])
        XCTAssertEqual(engine.summary?.currentValue, .zero)
        XCTAssertNil(engine.holdings.first?.unitPrice)
    }

    func testHistoryRangeRecalculatesOffMainAndKeepsReplayAccountingDuringDeltas() async throws {
        let context = try makeContext()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let epoch = now.addingTimeInterval(-3 * 86_400)
        let defaults = UserDefaults.standard
        let previousEpoch = defaults.object(forKey: PortfolioEpoch.defaultsKey)
        let previousRange = defaults.object(forKey: "portfolioHistoryRange")
        defaults.set(epoch.timeIntervalSince1970, forKey: PortfolioEpoch.defaultsKey)
        defer {
            defaults.set(previousEpoch, forKey: PortfolioEpoch.defaultsKey)
            defaults.set(previousRange, forKey: "portfolioHistoryRange")
        }
        let owned = card(key: "history-delta", dateAdded: epoch)
        context.insert(owned)
        let operationID = UUID()
        let record = PriceRecord(key: owned.priceKey, game: .pokemon,
                                 printingID: owned.providerID, variantID: owned.variantID)
        record.apply(NormalizedPrice(unitMarketPriceUSD: 10, currencyCode: "USD", source: .tcgplayer,
                                     sourceVariantID: "normal", sourceUpdatedAt: epoch, fetchedAt: epoch))
        context.insert(record)
        context.insert(InventoryEvent(operationID: operationID, leg: nil, kind: .initialBalance, source: .catalog,
                                      collectionKey: owned.collectionKey, priceStorageKey: owned.priceKey,
                                      deltaQuantity: 1, occurredAt: epoch, valuation: .unpriced))
        context.insert(CollectionActivity(card: owned, source: .catalog, quantity: 1,
                                          occurredAt: epoch, ledgerOperationIDs: [operationID]))
        try context.save()
        let engine = PortfolioEngine()
        await engine.recomputeAndWait(context: context, now: now)
        engine.applyPriceDeltas([PriceDelta(key: owned.priceKey, display: PriceDisplay(amount: 25, currencyCode: "USD"))])
        let history = PortfolioHistoryStore()
        history.range = .oneMonth
        history.recompute(context: context, summary: engine.replaySummary, factors: engine.performanceFactors,
                          contributions: engine.contributionIndex, now: now)
        await history.waitForPendingComputation()
        XCTAssertFalse(try XCTUnwrap(history.activeResult).isEmpty)
        for range in PortfolioHistoryRange.allCases {
            history.range = range
            await history.waitForPendingComputation()
            let result = try XCTUnwrap(history.activeResult)
            XCTAssertEqual(result.range, range)
            XCTAssertEqual(result.accounting?.unexplained, .zero)
        }
        XCTAssertEqual(engine.summary?.currentValue, money(25))
        history.recompute(context: context, summary: nil, factors: engine.performanceFactors,
                          contributions: engine.contributionIndex, now: now)
        history.range = .all
        XCTAssertNil(history.activeResult, "Cleared inputs must not resurrect stale history")
    }

    func testHoldingsPublishBeforeEpochAndNoOpDeltasDoNotRepublish() async throws {
        let context = try makeContext()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let defaults = UserDefaults.standard
        let previousEpoch = defaults.object(forKey: PortfolioEpoch.defaultsKey)
        defaults.removeObject(forKey: PortfolioEpoch.defaultsKey)
        defer { defaults.set(previousEpoch, forKey: PortfolioEpoch.defaultsKey) }
        let owned = card(key: "no-epoch", dateAdded: now)
        context.insert(owned)
        try context.save()
        let engine = PortfolioEngine()
        await engine.recomputeAndWait(context: context, now: now)
        XCTAssertEqual(engine.holdings.first?.collectionKey, owned.collectionKey)
        var publications = 0
        let subscription = engine.$holdings.dropFirst().sink { _ in publications += 1 }
        defer { subscription.cancel() }
        engine.applyPriceDeltas([PriceDelta(key: "unowned", display: PriceDisplay(amount: 15, currencyCode: "USD"))])
        engine.applyPriceDeltas([PriceDelta(key: owned.priceKey, display: PriceDisplay(amount: nil, currencyCode: "USD"))])
        XCTAssertEqual(publications, 0)
        engine.applyPriceDeltas([PriceDelta(key: owned.priceKey, display: PriceDisplay(amount: 15, currencyCode: "USD"))])
        XCTAssertEqual(publications, 1)
    }

    func testOwnershipReplayCanBypassRefreshGateWhilePriceCheckpointsStayDeferred() async throws {
        let context = try makeContext()
        let gate = PortfolioComputationGate()
        let engine = PortfolioEngine(computationProvider: { container, epoch, now, timeZone in
            await gate.wait()
            return await PortfolioComputationActor(modelContainer: container)
                .compute(epoch: epoch, liveInstant: now, timeZoneIdentifier: timeZone)
        })
        engine.beginPriceRefresh()
        engine.recompute(context: context)
        XCTAssertFalse(engine.isRecomputing)
        engine.recompute(context: context, bypassPriceRefreshGate: true)
        await waitForComputationGate(gate, count: 1)
        await gate.release()
        await waitForRecomputeToFinish(engine)
        XCTAssertEqual(engine.inputRevision, 1)
        engine.endPriceRefresh(context: context, requiresReplay: false)
        await waitForComputationGate(gate, count: 1)
        await gate.release()
        await waitForRecomputeToFinish(engine)
        XCTAssertEqual(engine.inputRevision, 2, "The deferred checkpoint still receives its terminal replay")
    }

    func testFastAndAuthoritativeValuationAgreeAcrossCurrencyAndInvalidationTransitions() async throws {
        let context = try makeContext()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let usdCard = card(key: "mixed-usd", quantity: 2, dateAdded: now)
        let eurCard = card(key: "mixed-eur", quantity: 1, dateAdded: now)
        context.insert(usdCard)
        context.insert(eurCard)

        let usdRecord = PriceRecord(
            key: usdCard.priceKey,
            game: .pokemon,
            printingID: usdCard.providerID,
            variantID: usdCard.variantID
        )
        _ = usdRecord.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 10,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "usd-initial",
                sourceUpdatedAt: now,
                fetchedAt: now
            )
        )

        let eurRecord = PriceRecord(
            key: eurCard.priceKey,
            game: .pokemon,
            printingID: eurCard.providerID,
            variantID: eurCard.variantID
        )
        _ = eurRecord.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 20,
                currencyCode: "EUR",
                source: .cardmarket,
                sourceVariantID: "eur-initial",
                sourceUpdatedAt: now,
                fetchedAt: now
            )
        )
        context.insert(usdRecord)
        context.insert(eurRecord)

        for owned in [usdCard, eurCard] {
            context.insert(
                InventoryEvent(
                    operationID: UUID(),
                    leg: nil,
                    kind: .initialBalance,
                    source: .catalog,
                    collectionKey: owned.collectionKey,
                    priceStorageKey: owned.priceKey,
                    deltaQuantity: owned.quantity,
                    occurredAt: now,
                    valuation: .unpriced
                )
            )
        }
        try context.save()

        let engine = PortfolioEngine()

        func collectionValue() -> Money {
            CollectionValuation.shownValue(
                for: [usdCard, eurCard].map { owned in
                    let record = owned.collectionKey == usdCard.collectionKey ? usdRecord : eurRecord
                    return CollectionRow(
                        id: owned.collectionKey,
                        game: owned.cardGame,
                        name: owned.name,
                        setCode: owned.setCode,
                        setName: owned.setName,
                        setReleaseOrder: owned.setReleaseOrder,
                        cardNumber: owned.cardNumber,
                        variantID: owned.variantID,
                        variantLabel: owned.variantLabel,
                        quantity: owned.quantity,
                        dateAdded: owned.dateAdded,
                        price: record.display,
                        priceStorageKey: record.key
                    )
                }
            )
        }

        func assertAllValuationSurfaces(_ message: String) {
            XCTAssertEqual(engine.summary?.currentValue, collectionValue(), message)
            XCTAssertEqual(
                engine.summary?.currentValue,
                engine.holdings.reduce(Money.zero) { total, holding in
                    total + (holding.holdingValue ?? .zero)
                },
                "portfolio holdings disagree with its headline: \(message)"
            )
        }

        await engine.recomputeAndWait(context: context, now: now)
        XCTAssertEqual(engine.summary?.currentValue, money(20))
        XCTAssertEqual(eurRecord.unitMarketPriceUSD, 20)
        XCTAssertNil(eurRecord.effectiveUnitMarketPriceUSD)
        XCTAssertNil(eurRecord.display.amount)
        XCTAssertEqual(eurRecord.display.currencyCode, "USD")
        assertAllValuationSurfaces("initial mixed USD/EUR valuation")

        _ = usdRecord.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 15,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "usd-replacement",
                sourceUpdatedAt: now.addingTimeInterval(1),
                fetchedAt: now.addingTimeInterval(1)
            )
        )
        try context.save()
        engine.applyPriceDeltas([
            PriceDelta(
                key: usdRecord.key,
                display: usdRecord.display
            )
        ])
        XCTAssertEqual(engine.summary?.currentValue, money(30))
        XCTAssertEqual(engine.holdings.first(where: { $0.priceStorageKey == usdRecord.key })?.holdingValue, money(30))
        await engine.recomputeAndWait(context: context, now: now.addingTimeInterval(1))
        assertAllValuationSurfaces("plain USD replacement")

        // Both transitions arrive in one checkpoint. The fast path removes the
        // old USD position, adds the newly eligible one, and keeps the new EUR
        // observation out of the current USD display and portfolio total.
        _ = usdRecord.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 25,
                currencyCode: "EUR",
                source: .cardmarket,
                sourceVariantID: "usd-became-eur",
                sourceUpdatedAt: now.addingTimeInterval(2),
                fetchedAt: now.addingTimeInterval(2)
            )
        )
        _ = eurRecord.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 30,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "eur-became-usd",
                sourceUpdatedAt: now.addingTimeInterval(2),
                fetchedAt: now.addingTimeInterval(2)
            )
        )
        try context.save()
        engine.applyPriceDeltas([
            PriceDelta(key: usdRecord.key, display: usdRecord.display),
            PriceDelta(key: eurRecord.key, display: eurRecord.display)
        ])
        XCTAssertEqual(engine.summary?.currentValue, money(30))
        XCTAssertEqual(usdRecord.unitMarketPriceUSD, 25)
        XCTAssertNil(usdRecord.effectiveUnitMarketPriceUSD)
        XCTAssertNil(usdRecord.display.amount)
        XCTAssertEqual(usdRecord.display.currencyCode, "USD")
        XCTAssertNil(engine.holdings.first(where: { $0.priceStorageKey == usdRecord.key })?.unitPrice)
        XCTAssertNil(engine.holdings.first(where: { $0.priceStorageKey == usdRecord.key })?.holdingValue)
        XCTAssertEqual(engine.holdings.first(where: { $0.priceStorageKey == eurRecord.key })?.holdingValue, money(30))
        await engine.recomputeAndWait(context: context, now: now.addingTimeInterval(2))
        assertAllValuationSurfaces("simultaneous USD/EUR transitions")

        let invalidationDate = now.addingTimeInterval(3)
        XCTAssertTrue(eurRecord.invalidate(at: invalidationDate))
        try context.save()
        engine.applyPriceDeltas([
            PriceDelta(
                key: eurRecord.key,
                display: PriceDisplay(amount: nil, currencyCode: "USD")
            )
        ])
        XCTAssertEqual(engine.summary?.currentValue, .zero)
        XCTAssertNil(engine.holdings.first(where: { $0.priceStorageKey == eurRecord.key })?.unitPrice)
        XCTAssertNil(engine.holdings.first(where: { $0.priceStorageKey == eurRecord.key })?.holdingValue)
        await engine.recomputeAndWait(context: context, now: invalidationDate)
        assertAllValuationSurfaces("USD invalidation")
    }

    func testSourceLessUSDRecordIsBackfilledWithoutInventingProviderProvenance() throws {
        let context = try makeContext()
        let learnedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let record = PriceRecord(
            key: "legacy-instrument",
            game: .pokemon,
            printingID: "legacy-printing",
            variantID: nil
        )
        record.unitMarketPriceUSD = 1.21
        record.currencyCode = "USD"
        record.sourceRaw = nil
        record.fetchedAt = learnedAt.addingTimeInterval(-60)
        context.insert(record)
        try context.save()

        let observations = PriceObservationLog(context: context)
            .reconcileSyncedRecordsAndReturnObservations(learnedAt: learnedAt)
        let observation = try XCTUnwrap(
            observations.first { $0.instrumentKey == record.key }
        )

        // With no prior local row there is no provider transition to name. The
        // important contract is that the value is retained as evidence without
        // fabricating a provider identity; the replay still treats this first
        // value as pricing adjustment rather than market movement.
        XCTAssertEqual(observation.kind, .marketUpdate)
        XCTAssertEqual(observation.amount, money(1.21))
        XCTAssertNil(observation.source)
        XCTAssertEqual(observation.receivedAt, learnedAt)
    }

    func testSourceLessUSDRecordDoesNotLeaveAnUnattributedPortfolioResidual() throws {
        let context = try makeContext()
        let epoch = Date(timeIntervalSince1970: 1_700_000_000)
        let now = epoch.addingTimeInterval(3_600)
        let owned = card(key: "legacy-position")
        context.insert(owned)
        let instrument = owned.priceKey
        let record = PriceRecord(
            key: instrument,
            game: .pokemon,
            printingID: "legacy-printing",
            variantID: nil
        )
        record.unitMarketPriceUSD = 1.21
        record.currencyCode = "USD"
        record.sourceRaw = nil
        record.fetchedAt = epoch.addingTimeInterval(600)
        context.insert(record)
        context.insert(
            InventoryEvent(
                operationID: UUID(),
                leg: nil,
                kind: .initialBalance,
                source: .catalog,
                collectionKey: owned.collectionKey,
                priceStorageKey: instrument,
                deltaQuantity: 1,
                occurredAt: epoch.addingTimeInterval(60),
                valuation: .unpriced
            )
        )
        try context.save()

        let observations = PriceObservationLog(context: context)
            .reconcileSyncedRecordsAndReturnObservations(learnedAt: epoch.addingTimeInterval(900))
        let computation = PortfolioReplaySnapshotBuilder.compute(
            context: context,
            epoch: epoch,
            through: now,
            timeZone: TimeZone(secondsFromGMT: 0)!,
            existingObservations: observations
        )

        XCTAssertFalse(
            computation.defects.contains { $0.reason == .unattributedValueChange },
            "a current value inherited without provider provenance must still be explained by the backfilled transition"
        )
        XCTAssertEqual(computation.replay.live?.attribution.unexplained, .zero)
    }

    func testMigratedPriceAliasKeepsCanonicalRefreshInPortfolioReplay() throws {
        let context = try makeContext()
        let epoch = Date(timeIntervalSince1970: 1_700_000_000)
        let now = epoch.addingTimeInterval(3_600)
        let card = CollectedCard(
            collectionKey: "magic:alias-card#foil#treatment=surgefoil",
            game: .magic,
            providerID: "alias-card",
            name: "Alias Card",
            setName: "Fixture Set",
            setCode: "FIC",
            cardNumber: "1",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: .foil,
            variantResolution: .userConfirmed,
            magicTreatments: [.surgeFoil]
        )
        context.insert(card)

        let canonicalKey = card.priceKey
        let legacyKey = try XCTUnwrap(card.legacyPriceKeys.first)
        let record = PriceRecord(
            key: canonicalKey,
            game: .magic,
            printingID: card.priceStorageID,
            variantID: card.variantID,
            magicTreatmentIDs: card.priceTreatmentIDs
        )
        _ = record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 1.21,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "exact-treatment",
                sourceUpdatedAt: nil,
                fetchedAt: epoch.addingTimeInterval(300)
            )
        )
        context.insert(record)
        context.insert(
            PriceObservation(
                instrumentKey: canonicalKey,
                kind: .sourceTransition,
                amount: money(1.21),
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "exact-treatment",
                marketVariantID: nil,
                effectiveAt: epoch.addingTimeInterval(300),
                receivedAt: epoch.addingTimeInterval(300),
                isSourceStamped: false
            )
        )
        let operationID = UUID()
        context.insert(
            InventoryEvent(
                operationID: operationID,
                leg: nil,
                kind: .initialBalance,
                source: .catalog,
                collectionKey: card.collectionKey,
                priceStorageKey: legacyKey,
                deltaQuantity: 1,
                occurredAt: epoch.addingTimeInterval(60),
                valuation: .unpriced
            )
        )
        context.insert(
            CollectionActivity(
                card: card,
                source: .catalog,
                quantity: 1,
                occurredAt: epoch.addingTimeInterval(60),
                ledgerOperationIDs: [operationID]
            )
        )
        try context.save()

        let rows = try context.fetch(FetchDescriptor<PriceObservation>())
        let computation = PortfolioReplaySnapshotBuilder.compute(
            context: context,
            epoch: epoch,
            through: now,
            timeZone: TimeZone(secondsFromGMT: 0)!,
            existingObservations: rows
        )
        let attribution = try XCTUnwrap(computation.replay.live?.attribution)

        XCTAssertEqual(computation.valuation.value, money(1.21))
        XCTAssertEqual(attribution.currentValue, money(1.21))
        XCTAssertEqual(
            attribution.unexplained,
            .zero,
            "a canonical treatment refresh must reconcile with an older event that still names the legacy price key"
        )
        XCTAssertFalse(
            computation.defects.contains { $0.reason == .quantityMismatch },
            "unexpected quantity defect: \(computation.defects)"
        )
    }

    // MARK: - Initial-sync deferral

    private func epochDefaults(_ name: String) -> UserDefaults {
        let suite = "PortfolioEpochSync.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testReadabilityRuleMigrationAttributesAnExistingTreatmentPrice() throws {
        let context = try makeContext()
        let defaults = epochDefaults(#function)
        let epoch = Date(timeIntervalSince1970: 2_000_000_000)
        let learnedAt = epoch.addingTimeInterval(3_600)
        let key = PriceRecord.key(
            game: .magic,
            printingID: "neo-429",
            variantID: "foil",
            treatmentIDs: ["surgefoil"]
        )
        let record = PriceRecord(
            key: key,
            game: .magic,
            printingID: "neo-429",
            variantID: "foil",
            magicTreatmentIDs: ["surgefoil"]
        )
        _ = record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 605.66,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "surge-foil-listing",
                sourceUpdatedAt: nil,
                fetchedAt: learnedAt
            )
        )
        context.insert(record)
        try context.save()

        let log = PriceObservationLog(context: context)
        let learned = log.reconcileSyncedRecordsAndReturnObservations(
            learnedAt: learnedAt,
            defaults: defaults
        )
        let transition = try XCTUnwrap(learned.first { $0.instrumentKey == key })
        XCTAssertEqual(transition.kind, .sourceTransition)
        XCTAssertEqual(transition.amount, money(605.66))
        XCTAssertEqual(
            defaults.integer(forKey: PriceReadabilityRules.defaultsKey),
            PriceReadabilityRules.currentVersion
        )

        let replay = PortfolioReplayEngine.replay(
            PortfolioReplayInput(
                events: [entry(
                    kind: .initialBalance,
                    delta: 1,
                    at: epoch.addingTimeInterval(60),
                    instrument: key
                )],
                observations: learned.map(PortfolioEngine.observationEntry(from:)),
                epoch: epoch,
                through: learnedAt,
                timeZoneIdentifier: "UTC"
            )
        )

        XCTAssertEqual(replay.live?.attribution.pricingAdjustment, money(605.66))
        XCTAssertEqual(replay.live?.attribution.unexplained, .zero)
        XCTAssertEqual(
            log.reconcileSyncedRecordsAndReturnObservations(
                learnedAt: learnedAt.addingTimeInterval(1),
                defaults: defaults
            ).filter { $0.instrumentKey == key }.count,
            1,
            "the process-wide version gate must be idempotent"
        )
    }

    func testReadabilityRuleMigrationAttributesAReadThroughTreatmentPrice() throws {
        let context = try makeContext()
        let defaults = epochDefaults(#function)
        let epoch = Date(timeIntervalSince1970: 2_000_000_000)
        let learnedAt = epoch.addingTimeInterval(3_600)
        let card = CollectedCard(
            collectionKey: "magic:neo-429#foil#treatment=surgefoil",
            game: .magic,
            providerID: "neo-429",
            name: "Surge Foil Fixture",
            setName: "Kamigawa: Neon Dynasty",
            setCode: "NEO",
            cardNumber: "429",
            rarity: "Rare",
            imageURL: nil,
            thumbnailURL: nil,
            variant: .foil,
            variantResolution: .imported,
            magicTreatments: [.surgeFoil]
        )
        context.insert(card)

        let legacyKey = try XCTUnwrap(card.legacyPriceKeys.first)
        let record = PriceRecord(
            key: legacyKey,
            game: .magic,
            printingID: card.priceStorageID,
            variantID: card.variantID
        )
        _ = record.apply(
            NormalizedPrice(
                unitMarketPriceUSD: 12,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "generic-foil-listing",
                sourceUpdatedAt: nil,
                fetchedAt: learnedAt
            )
        )
        context.insert(record)
        try context.save()

        let learned = PriceObservationLog(context: context)
            .reconcileSyncedRecordsAndReturnObservations(
                learnedAt: learnedAt,
                defaults: defaults
            )
        let transition = try XCTUnwrap(learned.first { $0.instrumentKey == legacyKey })
        XCTAssertEqual(transition.kind, .sourceTransition)
        XCTAssertEqual(transition.amount, money(12))

        let replay = PortfolioReplayEngine.replay(
            PortfolioReplayInput(
                events: [entry(
                    kind: .initialBalance,
                    delta: 1,
                    at: epoch.addingTimeInterval(60),
                    position: card.collectionKey,
                    instrument: legacyKey
                )],
                observations: learned.map(PortfolioEngine.observationEntry(from:)),
                epoch: epoch,
                through: learnedAt,
                timeZoneIdentifier: "UTC"
            )
        )

        XCTAssertEqual(replay.live?.attribution.pricingAdjustment, money(12))
        XCTAssertEqual(replay.live?.attribution.unexplained, .zero)
    }

    func testPortfolioHistoryExportPreservesAddedAndRemovedContributions() async throws {
        let close = PortfolioDailyClose(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            revision: 1,
            timeZoneIdentifier: "UTC",
            closeValue: money(202),
            market: money(0),
            flow: money(2),
            corrections: .zero,
            pricingAdjustment: .zero,
            carriedForwardValue: .zero,
            coverage: .complete,
            refreshedInstrumentCount: 1,
            carriedForwardInstrumentCount: 0,
            pricedPositionCount: 1,
            excludedCount: 0,
            inputsFingerprint: "fixture",
            revisionReason: nil,
            added: money(5),
            removed: money(3)
        )

        let csv = CollectionCSV.exportPortfolioHistory([close]).text

        XCTAssertTrue(csv.contains("added_contribution_usd"))
        XCTAssertTrue(csv.contains("removed_contribution_usd"))
        XCTAssertTrue(csv.contains("5.0000"))
        XCTAssertTrue(csv.contains("3.0000"))

        let context = try makeContext()
        context.insert(close)
        try context.save()
        let isolated = try await CollectionCSV.exportIsolated(from: context.container, kind: .portfolioHistory)
        XCTAssertEqual(isolated.text, csv)
    }

    func testUnexplainedValueChangeBecomesAnIntegrityDefect() async throws {
        let context = try makeContext()
        let epoch = Date(timeIntervalSince1970: 2_000_000_000)
        let now = epoch.addingTimeInterval(2 * 86_400 + 3_600)
        let value = money(42)
        let defaults = UserDefaults.standard
        let previousEpoch = defaults.object(forKey: PortfolioEpoch.defaultsKey)
        defaults.set(epoch.timeIntervalSince1970, forKey: PortfolioEpoch.defaultsKey)
        defer {
            if let previousEpoch {
                defaults.set(previousEpoch, forKey: PortfolioEpoch.defaultsKey)
            } else {
                defaults.removeObject(forKey: PortfolioEpoch.defaultsKey)
            }
        }

        let provider: PortfolioComputationProvider = { _, _, _, _ in
            let replay = PortfolioReplayEngine.replay(
                PortfolioReplayInput(
                    events: [], observations: [], epoch: epoch, through: now,
                    timeZoneIdentifier: "UTC"
                )
            )
            return PortfolioReplaySnapshotBuilder.Computation(
                valuation: PortfolioEngine.CurrentValuation(value: value),
                defects: [],
                isAuthoritative: true,
                replay: replay,
                coverage: PortfolioCoverageIndex(),
                holdings: []
            )
        }
        let engine = PortfolioEngine(computationProvider: provider)

        await engine.recomputeAndWait(context: context, now: now)

        let summary = try XCTUnwrap(engine.summary)
        let defect = try XCTUnwrap(summary.defects.first)
        XCTAssertEqual(defect.reason, .unattributedValueChange)
        XCTAssertEqual(defect.amount, value)
        XCTAssertEqual(defect.periodEnd, now)
        XCTAssertFalse(summary.isAuthoritative)
        XCTAssertTrue(
            try context.fetch(FetchDescriptor<PortfolioDailyClose>()).isEmpty,
            "an unexplained value difference cannot publish authoritative replay closes"
        )
        XCTAssertEqual(engine.integrityDefects, summary.defects)
    }

    /// A local-only device cannot be waiting on anything, so a collection with
    /// no ledger is genuine pre-ledger history and must be baselined at once.
    /// This is the upgrade path for everyone who used the app before the ledger
    /// existed, and it must not be delayed.
    func testLocalOnlyCollectionIsBaselinedImmediately() throws {
        let context = try makeContext()
        let defaults = epochDefaults(#function)
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        context.insert(card(key: "local", quantity: 2, dateAdded: now))
        try context.save()

        try PortfolioEpoch.establishIfNeeded(
            context: context,
            defaults: defaults,
            at: now,
            isCloudSyncing: false
        )

        let events = InventoryLedger(context: context).allEvents()
        XCTAssertEqual(events.map(\.kind), [.initialBalance])
        XCTAssertEqual(events.first?.deltaQuantity, 2)
        XCTAssertNotNil(PortfolioEpoch.startedAt(defaults: defaults))
    }

    func testBackfillThenEpochDoesNotDoubleCountLegacyCollection() throws {
        let context = try makeContext()
        let defaults = epochDefaults(#function)
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        context.insert(card(key: "upgraded", quantity: 4, dateAdded: now))
        try context.save()

        try CollectionStore(context: context).backfillExistingCollectionIfNeeded(
            defaults: defaults
        )
        try PortfolioEpoch.establishIfNeeded(
            context: context,
            defaults: defaults,
            at: now,
            isCloudSyncing: false
        )

        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(activities.reduce(0) { $0 + $1.signedQuantity }, 4)
        XCTAssertEqual(activities.map(\.kind), [.added])
        XCTAssertEqual(events.map(\.deltaQuantity), [4])
        XCTAssertTrue(
            CollectionActivity.integrityDefects(activities: activities, events: events).isEmpty
        )
    }

    func testEpochClosesClaimsForActivityOnlyLegacyPositions() throws {
        let context = try makeContext()
        let defaults = epochDefaults(#function)
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let deletedCard = card(key: "deleted-legacy", quantity: 2, dateAdded: now)
        context.insert(
            CollectionActivity(
                card: deletedCard,
                source: .scan,
                quantity: 2,
                occurredAt: now,
                kind: .added,
                deltaQuantity: 2
            )
        )
        try context.save()

        try PortfolioEpoch.establishIfNeeded(
            context: context,
            defaults: defaults,
            at: now,
            isCloudSyncing: false
        )

        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        let claim = try XCTUnwrap(activities.first { $0.kind == .added })
        let adjustment = try XCTUnwrap(activities.first { $0.kind == .quantityAdjusted })
        XCTAssertEqual(claim.resolvedQuantity, claim.claimedQuantity)
        XCTAssertEqual(adjustment.source, .catalogBackfill)
        XCTAssertEqual(activities.reduce(0) { $0 + $1.signedQuantity }, 0)
        XCTAssertTrue(InventoryLedger(context: context).allEvents().isEmpty)
        XCTAssertTrue(
            CollectionActivity.integrityDefects(
                activities: activities,
                events: InventoryLedger(context: context).allEvents()
            ).isEmpty
        )
    }

    /// The race this exists to close: `CollectedCard` rows have arrived from
    /// another device but their `InventoryEvent`s have not. Baselining here
    /// would write an `initialBalance` beside an `acquire` that is still in
    /// flight — and the deterministic baseline id only dedupes against another
    /// baseline, never against a real acquisition, so the collection would be
    /// counted twice.
    func testSyncingDeviceDefersBaselineWhileTheLedgerIsStillEmpty() throws {
        let context = try makeContext()
        let defaults = epochDefaults(#function)
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        context.insert(card(key: "remote", quantity: 3, dateAdded: now))
        try context.save()

        XCTAssertThrowsError(
            try PortfolioEpoch.establishIfNeeded(
                context: context,
                defaults: defaults,
                at: now,
                isCloudSyncing: true
            )
        ) { error in
            guard case .awaitingInitialSync? = error as? PortfolioEpoch.EstablishmentError else {
                XCTFail("expected awaitingInitialSync, got \(error)")
                return
            }
        }

        XCTAssertTrue(
            InventoryLedger(context: context).allEvents().isEmpty,
            "nothing may be written while the ledger is still arriving"
        )
        XCTAssertNil(
            PortfolioEpoch.startedAt(defaults: defaults),
            "the epoch is the public claim that the books are open"
        )
    }

    /// The wait is bounded. A collection whose events are never coming — a
    /// pre-ledger install on a signed-in device — still opens its books.
    func testDeferralExpiresSoAPreLedgerCollectionStillOpens() throws {
        let context = try makeContext()
        let defaults = epochDefaults(#function)
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        context.insert(card(key: "legacy", quantity: 1, dateAdded: start))
        try context.save()

        XCTAssertThrowsError(
            try PortfolioEpoch.establishIfNeeded(
                context: context,
                defaults: defaults,
                at: start,
                isCloudSyncing: true
            )
        )

        let afterGrace = start.addingTimeInterval(PortfolioEpoch.initialSyncGrace + 1)
        try PortfolioEpoch.establishIfNeeded(
            context: context,
            defaults: defaults,
            at: afterGrace,
            isCloudSyncing: true
        )

        XCTAssertEqual(
            InventoryLedger(context: context).allEvents().map(\.kind),
            [.initialBalance]
        )
        XCTAssertEqual(PortfolioEpoch.startedAt(defaults: defaults), afterGrace)
    }

    /// If the bounded sync wait expires before an older ownership event arrives,
    /// the visible collection has already included that event's quantity. Replay
    /// must rebase the provisional initial balance instead of counting both.
    func testDelayedPreBaselineOwnershipEventIsRebasedDuringReplay() throws {
        let baselineDate = Date(timeIntervalSince1970: 2_000_000_000)
        let acquisitionDate = baselineDate.addingTimeInterval(-60)
        let baseline = entry(
            kind: .initialBalance,
            delta: 3,
            at: baselineDate
        )
        let delayedAcquisition = entry(
            kind: .acquire,
            delta: 3,
            at: acquisitionDate
        )

        let events = PortfolioReplaySnapshotBuilder.rebaseDelayedInitialBalances([
            baseline,
            delayedAcquisition
        ])
        XCTAssertEqual(events.first(where: { $0.kind == .initialBalance })?.deltaQuantity, 0)

        let replay = PortfolioReplayEngine.replay(
            PortfolioReplayInput(
                events: events,
                observations: [observation(10, at: acquisitionDate.addingTimeInterval(-1))],
                epoch: acquisitionDate.addingTimeInterval(-3_600),
                through: baselineDate.addingTimeInterval(1),
                timeZoneIdentifier: "UTC"
            )
        )

        let live = try XCTUnwrap(replay.live)
        XCTAssertEqual(live.attribution.added, money(30))
        XCTAssertEqual(live.attribution.currentValue, money(30))
    }

    /// The ordinary resolution, and the one that happens in practice: the
    /// events arrive, which is itself proof that no baseline is needed. It must
    /// not wait out the grace period to notice.
    func testArrivingLedgerEndsTheDeferralWithoutWriting() throws {
        let context = try makeContext()
        let defaults = epochDefaults(#function)
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let row = card(key: "remote", quantity: 1, dateAdded: now)
        context.insert(row)
        try context.save()

        XCTAssertThrowsError(
            try PortfolioEpoch.establishIfNeeded(
                context: context,
                defaults: defaults,
                at: now,
                isCloudSyncing: true
            )
        )

        // CloudKit delivers the acquisition that explains the row.
        _ = InventoryLedger(context: context).record(
            row,
            kind: .acquire,
            source: .scan,
            deltaQuantity: 1,
            occurredAt: now
        )
        try context.save()

        let opened = now.addingTimeInterval(1)
        try PortfolioEpoch.establishIfNeeded(
            context: context,
            defaults: defaults,
            at: opened,
            isCloudSyncing: true
        )

        let kinds = InventoryLedger(context: context).allEvents().map(\.kind)
        XCTAssertEqual(kinds, [.acquire], "no baseline may be added beside it")
        XCTAssertEqual(PortfolioEpoch.startedAt(defaults: defaults), opened)
    }

    /// A fresh install has nothing to protect and must not be delayed.
    func testEmptyCollectionOnASyncingDeviceOpensImmediately() throws {
        let context = try makeContext()
        let defaults = epochDefaults(#function)
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        try PortfolioEpoch.establishIfNeeded(
            context: context,
            defaults: defaults,
            at: now,
            isCloudSyncing: true
        )

        XCTAssertEqual(PortfolioEpoch.startedAt(defaults: defaults), now)
    }

    // RM-005: this counterpart must exercise an actual identity/quantity path,
    // not merely repeat the fixture-shape meta-test.
    func testREQ004ReconciliationCounterpartUsesProductionShapedCertifiedRow() throws {
        let sourceContainer = try ProductionRowFixtures.makeContainer()
        let sourceRow = try ProductionRowFixtures.gradedRow(
            in: sourceContainer.mainContext,
            certificationNumber: "RM005-CERT"
        )
        let expectedKey = sourceRow.collectionKey
        let expectedQuantity = sourceRow.quantity

        let plan = try CollectionCSV.parse(
            Data(CollectionCSV.export([sourceRow]).text.utf8)
        )
        let destinationContainer = try ProductionRowFixtures.makeContainer()
        let result = try CollectionCSV.apply(plan, to: destinationContainer.mainContext)
        let importedRows = try destinationContainer.mainContext.fetch(
            FetchDescriptor<CollectedCard>()
        )

        XCTAssertTrue(result.failedRows.isEmpty)
        XCTAssertEqual(importedRows.count, 1)
        XCTAssertEqual(importedRows.first?.collectionKey, expectedKey)
        XCTAssertEqual(importedRows.first?.quantity, expectedQuantity)
    }

    func testDeletingGradedCardAfterJustTCGKeyPromotionRemainsAuthoritative() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)

        // Acquire a scanned graded slab before a JustTCG market variant is bound.
        let now = Date.now
        let acquireAt = now.addingTimeInterval(-3_600)
        let promotedAt = now.addingTimeInterval(-1_800)
        let row = try ProductionRowFixtures.scannedGradedRow(
            in: context,
            certificationNumber: "PROMO-DELETE-1"
        )
        row.dateAdded = acquireAt
        let eventsAfterAcquire = try context.fetch(FetchDescriptor<InventoryEvent>())
        let acquireEvent = try XCTUnwrap(eventsAfterAcquire.first)
        acquireEvent.occurredAt = acquireAt
        acquireEvent.recordedAt = acquireAt
        let preBindPriceKey = acquireEvent.priceStorageKey

        // Promote the slab onto a JustTCG v2 variant and record a $150 market quote.
        row.justTCGCardID = "justtcg-card-promo-1"
        row.justTCGVariantID = "justtcg-variant-promo-1"
        row.justTCGAPIVersion = "v2"
        let promotedKey = row.priceKey
        XCTAssertNotEqual(preBindPriceKey, promotedKey)

        let record = PriceRecord(
            key: promotedKey,
            game: row.cardGame,
            printingID: row.priceStorageID,
            variantID: row.variantID
        )
        _ = record.apply(
            .init(
                unitMarketPriceUSD: 150,
                currencyCode: "USD",
                source: .justTCG,
                sourceVariantID: "justtcg-variant-promo-1",
                sourceUpdatedAt: promotedAt,
                fetchedAt: promotedAt
            )
        )
        context.insert(record)
        let observation = PriceObservation(
            instrumentKey: promotedKey,
            kind: .marketUpdate,
            amount: money(150),
            currencyCode: "USD",
            source: .justTCG,
            sourceVariantID: "justtcg-variant-promo-1",
            marketVariantID: "justtcg-variant-promo-1",
            effectiveAt: promotedAt,
            receivedAt: promotedAt,
            isSourceStamped: true
        )
        context.insert(observation)
        try context.save()

        // Delete the slab completely: InventoryEvent #2 disposes on `promotedKey`,
        // while `CollectedCard` is removed from `projection.positions`.
        _ = try store.remove(row)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CollectedCard>()), 0)

        let epochStart = acquireAt.addingTimeInterval(-86_400)
        let through = Date.now.addingTimeInterval(60)
        let computation = PortfolioReplaySnapshotBuilder.compute(
            context: context,
            epoch: epochStart,
            through: through,
            timeZone: TimeZone(identifier: "UTC")!
        )

        XCTAssertTrue(computation.isAuthoritative)
        XCTAssertTrue(computation.defects.isEmpty, "Unexpected defects: \(computation.defects.map(\.detail))")
        let live = try XCTUnwrap(computation.replay.live)
        XCTAssertEqual(live.attribution.unexplained, .zero)
        XCTAssertEqual(live.attribution.currentValue, .zero)
        XCTAssertEqual(live.attribution.removed, money(150))
        if let defect = PortfolioEngine.unattributedValueChangeDefect(
            attribution: live.attribution,
            periodStart: epochStart,
            periodEnd: through
        ) {
            XCTFail("Expected zero unexplained change, got \(defect.detail)")
        }
    }

    func testReacquiringAndRepromotingDisposedGradedSlabPreservesPublishedHistoricalCloses() throws {
        let context = try makeContext()
        let utc = TimeZone(identifier: "UTC")!
        let calendar = PortfolioCalendar.calendar(in: utc)
        let epochStart = calendar.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 0))!
        func day(_ n: Int, hour: Int = 12) -> Date {
            calendar.date(byAdding: .hour, value: (n - 1) * 24 + hour, to: epochStart)!
        }

        // Base raw card worth $10 held throughout so Day 26 is $10 + $50 = $60.
        let rawCard = IdentifiedCard.pokemon(
            TCGdexCard(
                id: "base-raw-1",
                localId: "1",
                name: "Base Raw",
                image: nil,
                rarity: "Common",
                set: TCGdexSetBrief(
                    id: "BASE",
                    name: "Base Set",
                    cardCount: TCGdexCardCount(total: 100, official: 100)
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
            ),
            setCode: "BASE"
        )
        let store = CollectionStore(context: context)
        let rawMutation = try store.add(rawCard, resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed))
        let rawRow = try XCTUnwrap(store.card(forKey: rawMutation.collectionKey))
        rawRow.dateAdded = day(1, hour: 8)
        let rawEvent = try XCTUnwrap(try context.fetch(FetchDescriptor<InventoryEvent>()).first { $0.collectionKey == rawRow.collectionKey })
        rawEvent.occurredAt = day(1, hour: 8)
        rawEvent.recordedAt = day(1, hour: 8)
        let rawObs = PriceObservation(
            instrumentKey: rawRow.priceKey,
            kind: .marketUpdate,
            amount: money(10),
            currencyCode: "USD",
            source: .tcgCSV,
            sourceVariantID: nil,
            marketVariantID: nil,
            effectiveAt: day(1, hour: 9),
            receivedAt: day(1, hour: 9),
            isSourceStamped: true
        )
        context.insert(rawObs)

        // Lifecycle 1: Acquire unbound slab ($50 on Day 1), promote to v1 ($150 on Day 15), dispose on Day 20.
        let slab1 = try ProductionRowFixtures.scannedGradedRow(in: context, certificationNumber: "MULTI-LIFE-1")
        slab1.dateAdded = day(1, hour: 10)
        let localPriceKey = slab1.priceKey
        let acquire1 = try XCTUnwrap(try context.fetch(FetchDescriptor<InventoryEvent>()).first { $0.collectionKey == slab1.collectionKey })
        acquire1.occurredAt = day(1, hour: 10)
        acquire1.recordedAt = day(1, hour: 10)
        context.insert(PriceObservation(
            instrumentKey: localPriceKey,
            kind: .marketUpdate,
            amount: money(50),
            currencyCode: "USD",
            source: .importedCSV,
            sourceVariantID: nil,
            marketVariantID: nil,
            effectiveAt: day(1, hour: 10),
            receivedAt: day(1, hour: 10),
            isSourceStamped: false
        ))

        slab1.justTCGCardID = "justtcg-card-ml-1"
        slab1.justTCGVariantID = "justtcg-variant-v1"
        slab1.justTCGAPIVersion = "v2"
        let v1PriceKey = slab1.priceKey
        context.insert(PriceObservation(
            instrumentKey: v1PriceKey,
            kind: .marketUpdate,
            amount: money(150),
            currencyCode: "USD",
            source: .justTCG,
            sourceVariantID: "justtcg-variant-v1",
            marketVariantID: "justtcg-variant-v1",
            effectiveAt: day(15, hour: 10),
            receivedAt: day(15, hour: 10),
            isSourceStamped: true
        ))
        try context.save()
        _ = try store.remove(slab1)
        let dispose1 = try XCTUnwrap(
            try context.fetch(FetchDescriptor<InventoryEvent>())
                .first { $0.collectionKey == acquire1.collectionKey && $0.kind == .dispose }
        )
        dispose1.occurredAt = day(20, hour: 10)
        dispose1.recordedAt = day(20, hour: 10)

        // Lifecycle 2: Re-acquire same cert unbound on Day 25 ($50). Publish closes on Day 27 -> Day 26 must be $60.
        let slab2 = try ProductionRowFixtures.scannedGradedRow(in: context, certificationNumber: "MULTI-LIFE-1")
        slab2.dateAdded = day(25, hour: 10)
        let acquire2 = try XCTUnwrap(
            try context.fetch(FetchDescriptor<InventoryEvent>())
                .filter { $0.collectionKey == slab2.collectionKey && $0.kind == .acquire }
                .max { $0.recordedAt < $1.recordedAt }
        )
        acquire2.occurredAt = day(25, hour: 10)
        acquire2.recordedAt = day(25, hour: 10)
        try context.save()

        let phase1Computation = PortfolioReplaySnapshotBuilder.compute(
            context: context,
            epoch: epochStart,
            through: day(27, hour: 12),
            timeZone: utc
        )
        XCTAssertTrue(phase1Computation.isAuthoritative)
        _ = PortfolioEngine.publish(phase1Computation.replay.days, timeZone: utc, context: context)
        let day26 = PortfolioCalendar.day(containing: day(26), in: utc)
        let day26ClosePhase1 = try XCTUnwrap(
            try context.fetch(FetchDescriptor<PortfolioDailyClose>()).first { $0.date == day26 }
        )
        XCTAssertEqual(day26ClosePhase1.closeValue, money(60))
        XCTAssertEqual(day26ClosePhase1.revision, 1)

        // Promote Lifecycle 2 to v2 ($175 on Day 35) and dispose on Day 40.
        slab2.justTCGCardID = "justtcg-card-ml-1"
        slab2.justTCGVariantID = "justtcg-variant-v2"
        slab2.justTCGAPIVersion = "v2"
        let v2PriceKey = slab2.priceKey
        context.insert(PriceObservation(
            instrumentKey: v2PriceKey,
            kind: .marketUpdate,
            amount: money(175),
            currencyCode: "USD",
            source: .justTCG,
            sourceVariantID: "justtcg-variant-v2",
            marketVariantID: "justtcg-variant-v2",
            effectiveAt: day(35, hour: 10),
            receivedAt: day(35, hour: 10),
            isSourceStamped: true
        ))
        try context.save()
        _ = try store.remove(slab2)
        let dispose2 = try XCTUnwrap(
            try context.fetch(FetchDescriptor<InventoryEvent>())
                .filter { $0.collectionKey == acquire1.collectionKey && $0.kind == .dispose }
                .max { $0.recordedAt < $1.recordedAt }
        )
        dispose2.occurredAt = day(40, hour: 10)
        dispose2.recordedAt = day(40, hour: 10)
        try context.save()

        let phase2Computation = PortfolioReplaySnapshotBuilder.compute(
            context: context,
            epoch: epochStart,
            through: day(42, hour: 12),
            timeZone: utc
        )
        XCTAssertTrue(phase2Computation.isAuthoritative)
        XCTAssertTrue(phase2Computation.defects.isEmpty)
        let replayDay26 = try XCTUnwrap(phase2Computation.replay.days.first { $0.displayDay == day26 })
        XCTAssertEqual(replayDay26.closeValue, money(60))
        let publishedClose = PortfolioEngine.publish(phase2Computation.replay.days, timeZone: utc, context: context)
        XCTAssertNil(publishedClose?.revisionNote)
        let day26ClosePhase2 = try XCTUnwrap(
            try context.fetch(FetchDescriptor<PortfolioDailyClose>()).first { $0.date == day26 }
        )
        XCTAssertEqual(day26ClosePhase2.closeValue, money(60))
        XCTAssertEqual(day26ClosePhase2.revision, 1)
        let live = try XCTUnwrap(phase2Computation.replay.live)
        XCTAssertEqual(live.attribution.unexplained, .zero)
    }

    func testProductionLineagePromotionAcrossTwoDisposedLifecyclesPreservesDay26Close() async throws {
        let context = try makeContext()
        let container = context.container
        let utc = TimeZone(identifier: "UTC")!
        let calendar = PortfolioCalendar.calendar(in: utc)
        let epochStart = calendar.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 0))!
        func day(_ n: Int, hour: Int = 12) -> Date {
            calendar.date(byAdding: .hour, value: (n - 1) * 24 + hour, to: epochStart)!
        }

        let rawCard = IdentifiedCard.pokemon(
            TCGdexCard(
                id: "base-raw-prod-1",
                localId: "2",
                name: "Base Raw Prod",
                image: nil,
                rarity: "Common",
                set: TCGdexSetBrief(
                    id: "BASE",
                    name: "Base Set",
                    cardCount: TCGdexCardCount(total: 100, official: 100)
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
            ),
            setCode: "BASE"
        )
        let store = CollectionStore(context: context)
        let rawMutation = try store.add(rawCard, resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed))
        let rawRow = try XCTUnwrap(store.card(forKey: rawMutation.collectionKey))
        rawRow.dateAdded = day(1, hour: 8)
        let rawEvent = try XCTUnwrap(try context.fetch(FetchDescriptor<InventoryEvent>()).first { $0.collectionKey == rawRow.collectionKey })
        rawEvent.occurredAt = day(1, hour: 8)
        rawEvent.recordedAt = day(1, hour: 8)
        context.insert(PriceObservation(
            instrumentKey: rawRow.priceKey,
            kind: .marketUpdate,
            amount: money(10),
            currencyCode: "USD",
            source: .tcgCSV,
            sourceVariantID: nil,
            marketVariantID: nil,
            effectiveAt: day(1, hour: 9),
            receivedAt: day(1, hour: 9),
            isSourceStamped: true
        ))

        let slab1 = try ProductionRowFixtures.scannedGradedRow(in: context, certificationNumber: "PROD-MULTI-1")
        slab1.dateAdded = day(1, hour: 10)
        let slabCollectionKey = slab1.collectionKey
        let localKey = slab1.priceKey
        let acquire1 = try XCTUnwrap(try context.fetch(FetchDescriptor<InventoryEvent>()).first { $0.collectionKey == slabCollectionKey })
        acquire1.occurredAt = day(1, hour: 10)
        acquire1.recordedAt = day(1, hour: 10)
        context.insert(PriceObservation(
            instrumentKey: localKey,
            kind: .marketUpdate,
            amount: money(50),
            currencyCode: "USD",
            source: .importedCSV,
            sourceVariantID: nil,
            marketVariantID: nil,
            effectiveAt: day(1, hour: 10),
            receivedAt: day(1, hour: 10),
            isSourceStamped: false
        ))
        try context.save()

        // Production promotion for Lifecycle 1 onto v1 ($150).
        try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
            try CollectionWriteSerializer.perform(container: container, timeout: .wait) { writeContext in
                let row = try XCTUnwrap(CollectionStore(context: writeContext).card(forKey: slabCollectionKey))
                try PriceIdentityLineageMigration.promoteUnboundPriceIdentity(
                    for: row,
                    toMarketVariantID: "prod-v1",
                    apiVersion: "v2",
                    in: writeContext
                )
                row.justTCGCardID = "prod-card"
                row.justTCGVariantID = "prod-v1"
                row.justTCGAPIVersion = "v2"
                _ = PriceStore(context: writeContext).store(
                    .price(NormalizedPrice(
                        unitMarketPriceUSD: 150,
                        currencyCode: "USD",
                        source: .justTCG,
                        sourceVariantID: "prod-v1",
                        sourceUpdatedAt: day(15, hour: 10),
                        fetchedAt: day(15, hour: 10)
                    )),
                    game: row.cardGame,
                    printingID: row.priceStorageID,
                    variantID: row.variantID,
                    marketVariantID: "prod-v1",
                    at: day(15, hour: 10),
                    treatmentIDs: row.priceTreatmentIDs
                )
                try writeContext.save()
            }
        }
        let fresh1 = ModelContext(container)
        let promotedRow1 = try XCTUnwrap(CollectionStore(context: fresh1).card(forKey: slabCollectionKey))
        _ = try CollectionStore(context: fresh1).remove(promotedRow1)
        let dispose1 = try XCTUnwrap(
            try fresh1.fetch(FetchDescriptor<InventoryEvent>())
                .first { $0.collectionKey == slabCollectionKey && $0.kind == .dispose }
        )
        dispose1.occurredAt = day(20, hour: 10)
        dispose1.recordedAt = day(20, hour: 10)
        try fresh1.save()

        // Lifecycle 2: Re-acquire unbound on Day 25 ($50).
        let fresh2 = ModelContext(container)
        let slab2 = try ProductionRowFixtures.scannedGradedRow(in: fresh2, certificationNumber: "PROD-MULTI-1")
        slab2.dateAdded = day(25, hour: 10)
        let acquire2 = try XCTUnwrap(
            try fresh2.fetch(FetchDescriptor<InventoryEvent>())
                .filter { $0.collectionKey == slabCollectionKey && $0.kind == .acquire }
                .max { $0.recordedAt < $1.recordedAt }
        )
        acquire2.occurredAt = day(25, hour: 10)
        acquire2.recordedAt = day(25, hour: 10)
        fresh2.insert(PriceObservation(
            instrumentKey: localKey,
            kind: .marketUpdate,
            amount: money(50),
            currencyCode: "USD",
            source: .importedCSV,
            sourceVariantID: nil,
            marketVariantID: nil,
            effectiveAt: day(25, hour: 10),
            receivedAt: day(25, hour: 10),
            isSourceStamped: false
        ))
        try fresh2.save()

        let phase1 = PortfolioReplaySnapshotBuilder.compute(
            context: ModelContext(container),
            epoch: epochStart,
            through: day(27, hour: 12),
            timeZone: utc
        )
        XCTAssertTrue(phase1.isAuthoritative)
        _ = PortfolioEngine.publish(phase1.replay.days, timeZone: utc, context: ModelContext(container))
        let day26 = PortfolioCalendar.day(containing: day(26), in: utc)
        XCTAssertEqual(
            try ModelContext(container).fetch(FetchDescriptor<PortfolioDailyClose>()).first { $0.date == day26 }?.closeValue,
            money(60)
        )

        // Production promotion for Lifecycle 2 onto v2 ($175) then dispose on Day 40.
        try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
            try CollectionWriteSerializer.perform(container: container, timeout: .wait) { writeContext in
                let row = try XCTUnwrap(CollectionStore(context: writeContext).card(forKey: slabCollectionKey))
                try PriceIdentityLineageMigration.promoteUnboundPriceIdentity(
                    for: row,
                    toMarketVariantID: "prod-v2",
                    apiVersion: "v2",
                    in: writeContext
                )
                row.justTCGCardID = "prod-card"
                row.justTCGVariantID = "prod-v2"
                row.justTCGAPIVersion = "v2"
                _ = PriceStore(context: writeContext).store(
                    .price(NormalizedPrice(
                        unitMarketPriceUSD: 175,
                        currencyCode: "USD",
                        source: .justTCG,
                        sourceVariantID: "prod-v2",
                        sourceUpdatedAt: day(35, hour: 10),
                        fetchedAt: day(35, hour: 10)
                    )),
                    game: row.cardGame,
                    printingID: row.priceStorageID,
                    variantID: row.variantID,
                    marketVariantID: "prod-v2",
                    at: day(35, hour: 10),
                    treatmentIDs: row.priceTreatmentIDs
                )
                try writeContext.save()
            }
        }
        let fresh3 = ModelContext(container)
        let promotedRow2 = try XCTUnwrap(CollectionStore(context: fresh3).card(forKey: slabCollectionKey))
        _ = try CollectionStore(context: fresh3).remove(promotedRow2)
        let dispose2 = try XCTUnwrap(
            try fresh3.fetch(FetchDescriptor<InventoryEvent>())
                .filter { $0.collectionKey == slabCollectionKey && $0.kind == .dispose }
                .max { $0.recordedAt < $1.recordedAt }
        )
        dispose2.occurredAt = day(40, hour: 10)
        dispose2.recordedAt = day(40, hour: 10)
        try fresh3.save()

        let phase2 = PortfolioReplaySnapshotBuilder.compute(
            context: ModelContext(container),
            epoch: epochStart,
            through: day(42, hour: 12),
            timeZone: utc
        )
        XCTAssertTrue(phase2.isAuthoritative)
        XCTAssertTrue(phase2.defects.isEmpty)
        XCTAssertEqual(phase2.replay.days.first { $0.displayDay == day26 }?.closeValue, money(60))
        let publishedPhase2 = PortfolioEngine.publish(phase2.replay.days, timeZone: utc, context: ModelContext(container))
        XCTAssertNil(publishedPhase2?.revisionNote)
        let day26ClosePhase2 = try XCTUnwrap(
            try ModelContext(container).fetch(FetchDescriptor<PortfolioDailyClose>()).first { $0.date == day26 }
        )
        XCTAssertEqual(day26ClosePhase2.closeValue, money(60))
        XCTAssertEqual(day26ClosePhase2.revision, 1)
        XCTAssertEqual(phase2.replay.live?.attribution.unexplained, .zero)
    }

    func testDisposedUnpromotedSecondLifecycleDoesNotInheritPriorLifecyclePromotion() throws {
        let context = try makeContext()
        let utc = TimeZone(identifier: "UTC")!
        let calendar = PortfolioCalendar.calendar(in: utc)
        let epochStart = calendar.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 0))!
        func day(_ n: Int, hour: Int = 12) -> Date {
            calendar.date(byAdding: .hour, value: (n - 1) * 24 + hour, to: epochStart)!
        }

        let store = CollectionStore(context: context)
        // Lifecycle 1: Acquire unbound ($50), promote to v1 ($150), dispose on Day 5.
        let slab1 = try ProductionRowFixtures.scannedGradedRow(in: context, certificationNumber: "MIXED-LIFE-1")
        slab1.dateAdded = day(1, hour: 10)
        let localKey = slab1.priceKey
        let acquire1 = try XCTUnwrap(try context.fetch(FetchDescriptor<InventoryEvent>()).first { $0.collectionKey == slab1.collectionKey })
        acquire1.occurredAt = day(1, hour: 10)
        acquire1.recordedAt = day(1, hour: 10)
        context.insert(PriceObservation(
            instrumentKey: localKey,
            kind: .marketUpdate,
            amount: money(50),
            currencyCode: "USD",
            source: .importedCSV,
            sourceVariantID: nil,
            marketVariantID: nil,
            effectiveAt: day(1, hour: 10),
            receivedAt: day(1, hour: 10),
            isSourceStamped: false
        ))
        slab1.justTCGCardID = "mixed-card"
        slab1.justTCGVariantID = "mixed-v1"
        slab1.justTCGAPIVersion = "v2"
        context.insert(PriceObservation(
            instrumentKey: slab1.priceKey,
            kind: .marketUpdate,
            amount: money(150),
            currencyCode: "USD",
            source: .justTCG,
            sourceVariantID: "mixed-v1",
            marketVariantID: "mixed-v1",
            effectiveAt: day(3, hour: 10),
            receivedAt: day(3, hour: 10),
            isSourceStamped: true
        ))
        try context.save()
        _ = try store.remove(slab1)
        let dispose1 = try XCTUnwrap(
            try context.fetch(FetchDescriptor<InventoryEvent>())
                .first { $0.collectionKey == acquire1.collectionKey && $0.kind == .dispose }
        )
        dispose1.occurredAt = day(5, hour: 10)
        dispose1.recordedAt = day(5, hour: 10)

        // Lifecycle 2: Re-acquire unbound ($50) on Day 8 and dispose unpromoted on Day 12.
        let slab2 = try ProductionRowFixtures.scannedGradedRow(in: context, certificationNumber: "MIXED-LIFE-1")
        slab2.dateAdded = day(8, hour: 10)
        let acquire2 = try XCTUnwrap(
            try context.fetch(FetchDescriptor<InventoryEvent>())
                .filter { $0.collectionKey == slab2.collectionKey && $0.kind == .acquire }
                .max { $0.recordedAt < $1.recordedAt }
        )
        acquire2.occurredAt = day(8, hour: 10)
        acquire2.recordedAt = day(8, hour: 10)
        try context.save()
        _ = try store.remove(slab2)
        let dispose2 = try XCTUnwrap(
            try context.fetch(FetchDescriptor<InventoryEvent>())
                .filter { $0.collectionKey == acquire1.collectionKey && $0.kind == .dispose }
                .max { $0.recordedAt < $1.recordedAt }
        )
        dispose2.occurredAt = day(12, hour: 10)
        dispose2.recordedAt = day(12, hour: 10)
        try context.save()

        let computation = PortfolioReplaySnapshotBuilder.compute(
            context: context,
            epoch: epochStart,
            through: day(14, hour: 12),
            timeZone: utc
        )
        XCTAssertTrue(computation.isAuthoritative)
        XCTAssertTrue(computation.defects.isEmpty)
        let day9 = PortfolioCalendar.day(containing: day(9), in: utc)
        XCTAssertEqual(computation.replay.days.first { $0.displayDay == day9 }?.closeValue, money(50))
        XCTAssertEqual(computation.replay.live?.attribution.unexplained, .zero)
    }
}
