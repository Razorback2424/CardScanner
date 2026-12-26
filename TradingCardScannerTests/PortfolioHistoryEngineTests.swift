import Combine
import SwiftData
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import TradingCardScanner

private actor HistoryCalculationProbe {
    private var ranges: [PortfolioHistoryRange] = []
    private var values: [Money] = []
    private var active = 0
    private var maximumActive = 0
    private var ranOnMain = false
    private var started: CheckedContinuation<Void, Never>?
    private var releaseFirst: CheckedContinuation<Void, Never>?
    private var shouldPause = true

    func calculate(_ input: PortfolioHistoryInput, range: PortfolioHistoryRange) async -> PortfolioHistoryResult {
        ranges.append(range)
        values.append(input.summary.currentValue)
        active += 1
        maximumActive = max(maximumActive, active)
        ranOnMain = ranOnMain || Thread.isMainThread
        if shouldPause {
            shouldPause = false
            await withCheckedContinuation { continuation in
                releaseFirst = continuation
                started?.resume()
                started = nil
            }
        }
        defer { active -= 1 }
        return PortfolioHistoryEngine.calculate(input: input, range: range)
    }

    func waitUntilStarted() async {
        guard releaseFirst == nil else { return }
        await withCheckedContinuation { started = $0 }
    }

    func pauseNextCalculation() { shouldPause = true }

    func release() { releaseFirst?.resume(); releaseFirst = nil }
    func snapshot() -> (ranges: [PortfolioHistoryRange], values: [Money], maximumActive: Int, ranOnMain: Bool) {
        (ranges, values, maximumActive, ranOnMain)
    }
}

final class PortfolioHistoryEngineTests: XCTestCase {
    func testDailyCardMovementMatchesPortfolioEvenWhenProviderHistoryIsFlat() throws {
        let oldPrice = try XCTUnwrap(Money(rounding: 1.16))
        let currentPrice = try XCTUnwrap(Money(rounding: 1.65))
        let unitMovement = try XCTUnwrap(Money(rounding: 0.49))
        let now = date(2, hour: 12)
        let providerPoints = [JustTCGHistoryPoint(p: 1.65, t: date(1, hour: 12).timeIntervalSince1970)]
        let chart = PriceHistoryChartModel.market(points: providerPoints, range: .oneDay,
            currentPrice: PriceDisplay(amount: 1.65, source: .scryfall, fetchedAt: now),
            now: now, timeZone: calendar.timeZone)
        XCTAssertEqual(chart.direction, .flat)

        for quantity in [1, 2, 16] {
            let acquisition = event(quantity: quantity, at: date(1, hour: 1))
            let replay = PortfolioReplayEngine.replay(.init(events: [acquisition], observations: [
                ObservationEntry(id: UUID(), instrumentKey: "card", kind: .marketUpdate,
                    amount: oldPrice, receivedAt: date(1)),
                ObservationEntry(id: UUID(), instrumentKey: "card", kind: .marketUpdate,
                    amount: currentPrice, receivedAt: date(2, hour: 10))
            ], epoch: date(1), through: now, timeZoneIdentifier: "UTC"))
            var anchor = close(1, value: 0)
            anchor.closeValue = oldPrice * quantity
            let impact = unitMovement * quantity
            let result = PortfolioHistoryEngine.calculate(input: PortfolioHistoryInput(
                closes: [anchor],
                summary: PortfolioSummary(currentValue: currentPrice * quantity, attribution: .init(market: impact)),
                epoch: date(1), timeZoneIdentifier: "UTC", now: now,
                contributions: replay.contributionIndex
            ), range: .oneDay)

            XCTAssertFalse(result.hasTwoPublishedPoints, "One anchor and the live day still prove a price change")
            XCTAssertEqual(result.accounting?.market, impact)
            XCTAssertEqual(result.contributions[acquisition.collectionKey], impact)
            guard case let .recorded(detail) = result.cardMovement(for: acquisition.collectionKey) else {
                XCTFail("The card detail must show the same movement as the portfolio row")
                continue
            }
            XCTAssertEqual(detail.totalImpact, impact)
            XCTAssertEqual(detail.cumulativeUnitMovement, unitMovement)
            XCTAssertEqual(detail.affectedQuantities, [quantity])
        }
    }

    @MainActor
    func testEmptyHoldingsKeepRecordedHistoryAndOnlyNewCollectionsShowOnboarding() async throws {
        let previousRange = UserDefaults.standard.object(forKey: "portfolioHistoryRange")
        defer { UserDefaults.standard.set(previousRange, forKey: "portfolioHistoryRange") }
        for hasHistory in [false, true] {
            let schema = Schema([CollectedCard.self, PriceRecord.self, ProductIdentity.self,
                CollectionActivity.self, InventoryEvent.self, ReferenceQuote.self,
                PriceObservation.self, PriceCheckDay.self, PortfolioDailyClose.self, LocalArtworkOverride.self])
            let container = try ModelContainer(for: schema,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let portfolio = PortfolioEngine(computationProvider: { _, _, through, zone in
                .init(valuation: PortfolioEngine.CurrentValuation(), defects: [], isAuthoritative: true,
                    replay: PortfolioReplayEngine.replay(.init(events: [], observations: [],
                        epoch: through, through: through, timeZoneIdentifier: zone)),
                    coverage: PortfolioCoverageIndex(), holdings: [])
            })
            await portfolio.recomputeAndWait(context: container.mainContext, now: date(30, hour: 12))
            let summary = try XCTUnwrap(portfolio.summary)
            XCTAssertTrue(summary.isAuthoritative)
            XCTAssertEqual(summary.copyCount, 0)
            if hasHistory {
                // The only prior close predates the selected one-day range.
                container.mainContext.insert(PortfolioDailyClose(
                    date: date(1), revision: 1, timeZoneIdentifier: "UTC",
                    closeValue: money(8), market: .zero, flow: .zero, corrections: .zero,
                    pricingAdjustment: .zero, carriedForwardValue: .zero, coverage: .complete,
                    refreshedInstrumentCount: 1, carriedForwardInstrumentCount: 0,
                    pricedPositionCount: 1, excludedCount: 0, inputsFingerprint: "emptied-collection",
                    revisionReason: nil))
                try container.mainContext.save()
            }
            let history = PortfolioHistoryStore()
            history.range = .oneDay
            history.recompute(context: container.mainContext, summary: summary, factors: .init(),
                contributions: .init(), now: date(30, hour: 12))
            await history.waitForPendingComputation()
            XCTAssertEqual(history.result?.isEmpty, !hasHistory)
            let screen = PortfolioView(portfolio: portfolio, refresh: PriceRefreshController(),
                history: history, onRefresh: { .idle }, onOpenCollectionSortedByPrice: {})
                .modelContainer(container)
            let controller = UIHostingController(rootView: screen)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 430, height: 1300))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            controller.view.frame = window.bounds
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                controller.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            XCTAssertEqual(text.contains("Scan your first card"), !hasHistory, text)
            if hasHistory { XCTAssertTrue(text.contains("ALL"), "History range controls must remain visible: \(text)") }
            let attachment = XCTAttachment(image: image)
            attachment.name = "empty-portfolio-\(hasHistory ? "recorded-history" : "first-launch")"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testOpenAdditionBreakdownReceivesFirstPriceLearnedAfterNavigation() throws {
        let acquisition = event(quantity: 1, at: date(2, hour: 9))
        let captured = PortfolioHistoryEngine.calculate(input: input(
            closes: [close(1, value: 0, market: 0)], events: [acquisition],
            currentValue: 0, now: date(2, hour: 10), attribution: .init()), range: .oneDay)
        let latest = PortfolioHistoryEngine.calculate(input: input(
            closes: [close(1, value: 0, market: 0)], events: [acquisition],
            observations: [observation(8, at: date(2, hour: 11))],
            currentValue: 8, now: date(2, hour: 12),
            attribution: .init(newlyAddedValue: money(8))), range: .oneDay)

        XCTAssertEqual(captured.additions[acquisition.collectionKey], .zero)
        let displayed = captured.updatedForSamePeriod(from: latest)
        XCTAssertEqual(displayed.additions[acquisition.collectionKey], money(8))
        XCTAssertEqual(displayed.addedQuantities[acquisition.collectionKey], 1)
        XCTAssertEqual(displayed.accounting?.newlyAddedValue, money(8))
        XCTAssertEqual(displayed, latest)
    }

    func testOpenPeriodRetainsItsSelectionWhenOtherHistoryResultsArrive() {
        let captured = PortfolioHistoryEngine.calculate(input: input(
            closes: [close(1, value: 0, market: 0)],
            currentValue: 0, now: date(2, hour: 10)), range: .oneDay)
        XCTAssertEqual(captured.updatedForSamePeriod(from: nil), captured)
        for change in 0..<4 {
            var unrelated = captured
            switch change {
            case 0: unrelated.range = .oneMonth
            case 1: unrelated.accountingInterval?.liveDay = date(3)
            case 2: unrelated.accountingInterval?.anchorDate = date(2)
            default: unrelated.points[unrelated.points.count - 1].instant = date(2, hour: 9)
            }
            XCTAssertEqual(captured.updatedForSamePeriod(from: unrelated), captured)
        }
    }

    @MainActor
    func testPeriodSwitchRetainsCompletedPresentationUntilLatestRangeIsReady() async throws {
        let previousRange = UserDefaults.standard.object(forKey: "portfolioHistoryRange")
        defer { UserDefaults.standard.set(previousRange, forKey: "portfolioHistoryRange") }
        let container = try ModelContainer(for: PortfolioDailyClose.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        container.mainContext.insert(PortfolioDailyClose(
            date: date(29), revision: 1, timeZoneIdentifier: "UTC",
            closeValue: money(8), market: .zero, flow: .zero, corrections: .zero,
            pricingAdjustment: .zero, carriedForwardValue: .zero, coverage: .complete,
            refreshedInstrumentCount: 1, carriedForwardInstrumentCount: 0,
            pricedPositionCount: 1, excludedCount: 0, inputsFingerprint: "period-switch",
            revisionReason: nil
        ))
        try container.mainContext.save()
        let probe = HistoryCalculationProbe()
        let store = PortfolioHistoryStore(calculate: { await probe.calculate($0, range: $1) })
        store.range = .oneMonth
        XCTAssertNil(store.result)
        XCTAssertEqual(store.displayedRange, .oneMonth)
        store.recompute(context: container.mainContext, summary: PortfolioSummary(currentValue: money(10)),
            factors: .init(), contributions: .init(), now: date(30, hour: 12))
        await probe.waitUntilStarted()
        await probe.release()
        await store.waitForPendingComputation()
        let completed = try XCTUnwrap(store.result)
        XCTAssertFalse(completed.isEmpty)

        await probe.pauseNextCalculation()
        store.range = .oneWeek
        await probe.waitUntilStarted()
        XCTAssertNil(store.activeResult, "Requested-period consumers must still reject old accounting")
        XCTAssertEqual(store.result, completed, "The chart must retain its completed points while calculating")
        XCTAssertEqual(store.displayedRange, completed.range, "The selected chip must match the visible totals")
        let chart = UIHostingController(rootView: PortfolioHistoryView(
            history: store, selection: .constant(PortfolioHistoryScrubSelection())
        ))
        XCTAssertGreaterThanOrEqual(
            chart.sizeThatFits(in: CGSize(width: 390, height: 1_000)).height, 196,
            "The pending period must render the chart rather than collapse to the empty-history message"
        )

        var publications: [PortfolioHistoryRange] = []
        let subscription = store.$result.compactMap { $0 }.sink { publications.append($0.range) }
        defer { subscription.cancel() }
        for range in [PortfolioHistoryRange.oneDay, .all, .threeMonths] { store.range = range }
        XCTAssertEqual(store.result, completed)
        XCTAssertEqual(store.displayedRange, .oneMonth)
        await probe.release()
        await store.waitForPendingComputation()

        XCTAssertEqual(publications, [.oneMonth, .threeMonths])
        XCTAssertEqual(store.displayedRange, .threeMonths)
        XCTAssertEqual(store.activeResult?.range, .threeMonths)
        XCTAssertEqual(store.result?.range, store.displayedRange)

        store.recompute(context: container.mainContext, summary: nil, factors: .init(), contributions: .init())
        XCTAssertNil(store.result, "Removing the portfolio must clear the retained chart")
        XCTAssertEqual(store.displayedRange, .threeMonths)
    }

    @MainActor
    func testHistoryCoalescesRangeAndInputChangesWithoutPublishingStaleResults() async throws {
        let previousRange = UserDefaults.standard.object(forKey: "portfolioHistoryRange")
        defer { UserDefaults.standard.set(previousRange, forKey: "portfolioHistoryRange") }
        let container = try ModelContainer(for: PortfolioDailyClose.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let probe = HistoryCalculationProbe()
        let store = PortfolioHistoryStore(calculate: { await probe.calculate($0, range: $1) })
        var publications: [PortfolioHistoryRange] = []
        let subscription = store.$result.compactMap { $0 }.sink { publications.append($0.range) }
        defer { subscription.cancel() }
        store.range = .oneDay
        store.recompute(context: container.mainContext, summary: PortfolioSummary(currentValue: money(10)),
            factors: .init(), contributions: .init())
        await probe.waitUntilStarted()
        for range in [PortfolioHistoryRange.oneWeek, .all, .threeMonths, .oneMonth] { store.range = range }
        store.recompute(context: container.mainContext, summary: PortfolioSummary(currentValue: money(25)),
            factors: .init(), contributions: .init())
        await probe.release()
        await store.waitForPendingComputation()

        let recorded = await probe.snapshot()
        XCTAssertEqual(recorded.ranges, [.oneDay, .oneMonth])
        XCTAssertEqual(recorded.values, [money(10), money(25)])
        XCTAssertEqual(recorded.maximumActive, 1, "Obsolete history work must drain before the latest request starts")
        XCTAssertFalse(recorded.ranOnMain)
        XCTAssertEqual(publications, [.oneMonth], "An old input/range must never replace the requested history")
        XCTAssertEqual(store.activeResult?.range, .oneMonth)
    }

    @MainActor
    func testClearedHistoryInputsCannotBeResurrectedByAnInFlightCalculation() async throws {
        let previousRange = UserDefaults.standard.object(forKey: "portfolioHistoryRange")
        defer { UserDefaults.standard.set(previousRange, forKey: "portfolioHistoryRange") }
        let container = try ModelContainer(for: PortfolioDailyClose.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let probe = HistoryCalculationProbe()
        let store = PortfolioHistoryStore(calculate: { await probe.calculate($0, range: $1) })
        store.recompute(context: container.mainContext, summary: PortfolioSummary(currentValue: money(10)),
            factors: .init(), contributions: .init())
        await probe.waitUntilStarted()
        store.recompute(context: container.mainContext, summary: nil, factors: .init(), contributions: .init())
        store.range = .all
        await probe.release()
        await store.waitForPendingComputation()

        XCTAssertNil(store.activeResult)
        XCTAssertNil(store.result)
        let recorded = await probe.snapshot()
        XCTAssertEqual(recorded.ranges.count, 1)
    }

    func testLongRangeDisclosesNewerAvailableAnchor() {
        let result = PortfolioHistoryEngine.calculate(input: input(
            closes: [close(28, value: 100), close(29, value: 110)],
            currentValue: 120, now: date(30, hour: 12)), range: .oneYear)
        XCTAssertEqual(result.trackingBeganDate, date(28))
        let exact = PortfolioHistoryEngine.calculate(input: input(closes: [close(29, value: 100)],
            currentValue: 120, now: date(30, hour: 12)), range: .oneDay)
        XCTAssertNil(exact.trackingBeganDate)
        let older = PortfolioHistoryEngine.calculate(input: input(closes: [close(28, value: 100)],
            currentValue: 120, now: date(30, hour: 12)), range: .oneDay)
        XCTAssertEqual(older.trackingBeganDate, date(28))
    }

    func testAdditionDisplayUsesPerCopyValueRatherThanExtendedTotal() {
        let multiple = PortfolioAdditionDisplay(total: money(30), quantity: 3)
        let single = PortfolioAdditionDisplay(total: money(20), quantity: 1)
        XCTAssertEqual(multiple.unitAmount, 10)
        XCTAssertEqual(single.unitAmount, 20)
        XCTAssertLessThan(multiple.unitAmount!, single.unitAmount!)
        XCTAssertTrue(multiple.subtitle.contains("3 ×"))
        XCTAssertTrue(multiple.accessibilitySummary.contains("3 copies added"))
        XCTAssertTrue(multiple.subtitle.contains(multiple.total.formatted()))
    }

    func testAdditionDisplayDoesNotInventUnitPriceForLaterFirstPrice() {
        let display = PortfolioAdditionDisplay(total: money(30), quantity: 0)
        XCTAssertNil(display.unitAmount)
        XCTAssertTrue(display.subtitle.contains("First priced"))
        XCTAssertTrue(display.subtitle.contains(display.total.formatted()))
    }

    func testHistoricalSoldAdditionHasExactCatalogDestinationWithoutCurrentHolding() throws {
        // Historical additions outlive their owned rows. The removal snapshot
        // retains the same exact printing and print run that Browse expects.
        var row = CollectionRow(
            id: "base1-4#holo", game: .pokemon, name: "Charizard",
            setCode: "base1", setName: "Base Set",
            setReleaseOrder: 0, cardNumber: "4",
            variantID: PhysicalVariant.holo.id, variantLabel: PhysicalVariant.holo.label,
            quantity: 1, dateAdded: .now, price: .unknown
        )
        row.catalogProviderID = "base1-4"
        row.pokemonPrintRun = .firstEdition

        let lookup = try XCTUnwrap(PortfolioCardCatalogRouting.lookup(for: row))
        XCTAssertEqual(lookup.game, .pokemon)
        XCTAssertEqual(lookup.providerID, "base1-4")
        XCTAssertEqual(lookup.printRun, .firstEdition)
        XCTAssertEqual(lookup.setCode, "base1")
    }

    func testHistoricalAdditionWithoutVerifiedCatalogIdentityDoesNotGuess() {
        var row = CollectionRow(
            id: "csv:pokemon:import-1", game: .pokemon, name: "Eevee",
            setCode: "sv08.5", setName: "Prismatic Evolutions",
            setReleaseOrder: 0, cardNumber: "074",
            variantID: nil, variantLabel: nil,
            quantity: 1, dateAdded: .now, price: .unknown
        )
        XCTAssertNil(PortfolioCardCatalogRouting.lookup(for: row))
        row.catalogProviderID = "csv:pokemon:import-1"
        XCTAssertNil(PortfolioCardCatalogRouting.lookup(for: row))
        row.catalogProviderID = "sv08.5-074"
        row.itemKind = .gradedCard
        XCTAssertNil(PortfolioCardCatalogRouting.lookup(for: row))
    }

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private func date(_ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2024, month: 1, day: day, hour: hour))!
    }

    private func money(_ dollars: Int64) -> Money {
        Money(tenThousandths: dollars * Money.scale)
    }

    private func event(
        _ kind: InventoryEventKind = .acquire,
        quantity: Int,
        at occurredAt: Date,
        priceReceivedAt: Date? = nil,
        operationID: UUID = UUID(),
        instrument: String = "card"
    ) -> LedgerEntry {
        LedgerEntry(
            eventID: UUID(), operationID: operationID, leg: nil, kind: kind,
            occurredAt: occurredAt, recordedAt: occurredAt, reversesEventID: nil,
            collectionKey: UUID().uuidString, priceStorageKey: instrument,
            deltaQuantity: quantity, unitPrice: nil, priceReceivedAtEvent: priceReceivedAt
        )
    }

    private func observation(
        _ amount: Int64,
        at receivedAt: Date,
        instrument: String = "card",
        kind: PriceObservationKind = .marketUpdate
    ) -> ObservationEntry {
        ObservationEntry(
            id: UUID(), instrumentKey: instrument, kind: kind,
            amount: money(amount), receivedAt: receivedAt
        )
    }

    private func invalidation(at receivedAt: Date, instrument: String = "card") -> ObservationEntry {
        ObservationEntry(
            id: UUID(), instrumentKey: instrument, kind: .explicitInvalidation,
            amount: nil, receivedAt: receivedAt
        )
    }

    private func close(
        _ day: Int,
        value: Int64,
        revision: Int = 1,
        market: Int64 = 0,
        flow: Int64 = 0,
        added: Int64? = nil,
        removed: Int64? = nil,
        newlyAddedValue: Int64 = 0,
        coverage: PortfolioCoverageState = .complete,
        reason: PortfolioRevisionReason? = nil
    ) -> PortfolioPublishedClose {
        PortfolioPublishedClose(
            date: date(day), revision: revision, timeZoneIdentifier: "UTC",
            closeValue: money(value), market: money(market), flow: money(flow),
            corrections: .zero, newlyAddedValue: money(newlyAddedValue),
            pricingAdjustment: .zero, carriedForwardValue: .zero,
            coverage: coverage, refreshedInstrumentCount: 1,
            carriedForwardInstrumentCount: coverage == .partial ? 1 : 0,
            pricedPositionCount: 1, excludedCount: 0, revisionReason: reason,
            added: added.map { money($0) }, removed: removed.map { money($0) }
        )
    }

    private func input(
        closes: [PortfolioPublishedClose],
        events: [LedgerEntry] = [],
        observations: [ObservationEntry] = [],
        currentValue: Int64,
        now: Date,
        attribution: PortfolioClose.Attribution? = nil
    ) -> PortfolioHistoryInput {
        // Performance factors come from the replay, the same way production
        // produces them — the history engine no longer walks history itself.
        let replay = PortfolioReplayEngine.replay(
            PortfolioReplayInput(
                events: events,
                observations: observations,
                epoch: closes.map(\.date).min() ?? now,
                through: now,
                timeZoneIdentifier: "UTC"
            )
        )
        return PortfolioHistoryInput(
            closes: closes,
            summary: PortfolioSummary(
                currentValue: money(currentValue), attribution: attribution,
                closeDate: closes.max { $0.date < $1.date }?.date,
                coverage: PortfolioCoverage(refreshed: 1, carriedForward: 0, state: .complete)
            ),
            epoch: closes.first?.date,
            timeZoneIdentifier: "UTC", now: now,
            factors: PortfolioPerformanceFactors(
                daily: Dictionary(
                    replay.days.compactMap { day in
                        day.performanceFactor.map { (day.displayDay, $0) }
                    },
                    uniquingKeysWith: { _, latest in latest }
                ),
                live: replay.live?.performanceFactor
            ),
            contributions: replay.contributionIndex
        )
    }

    func testContributionAggregationUsesTheAccountingIntervalNotTheAnchorDay() {
        let dayOne = date(1)
        let dayTwo = date(2)
        let result = PortfolioHistoryEngine.calculate(
            input: PortfolioHistoryInput(
                closes: [
                    close(1, value: 100, market: 100),
                    close(2, value: 130, market: 30)
                ],
                summary: PortfolioSummary(currentValue: money(130)),
                epoch: dayOne,
                timeZoneIdentifier: "UTC",
                now: date(3),
                contributions: PortfolioContributionIndex(
                    byDay: [dayOne: ["anchor": money(100)], dayTwo: ["card": money(30)]]
                )
            ),
            range: .all
        )

        XCTAssertEqual(result.accounting?.market, money(30))
        XCTAssertEqual(result.contributions, ["card": money(30)])
        XCTAssertEqual(result.accountingInterval?.includedClosedDays, [dayTwo])
    }

    func testAdditionBreakdownUsesOnlySelectedClosedDaysAndTheIncludedLiveDay() {
        var index = PortfolioContributionIndex()
        index.additionsByDay = [
            date(1): ["anchor": money(100)],
            date(2): ["added": money(20)],
            date(3): ["added": money(5), "newly-priced": money(7)]
        ]
        index.addedQuantitiesByDay = [
            date(1): ["anchor": 10], date(2): ["added": 2], date(3): ["added": 1]
        ]
        let source = PortfolioHistoryInput(
            closes: [close(1, value: 100), close(2, value: 120, added: 20)],
            summary: PortfolioSummary(
                currentValue: money(132),
                attribution: PortfolioClose.Attribution(added: money(5), newlyAddedValue: money(7))
            ),
            epoch: date(1), timeZoneIdentifier: "UTC", now: date(3, hour: 12),
            contributions: index
        )
        let result = PortfolioHistoryEngine.calculate(input: source, range: .all)
        XCTAssertEqual(result.additions, ["added": money(25), "newly-priced": money(7)])
        XCTAssertEqual(result.addedQuantities, ["added": 3])
        XCTAssertEqual(result.additions.values.reduce(.zero, +), money(32))

        let closedOnly = PortfolioAccountingInterval(
            anchorDate: date(1), includedClosedDays: [date(2)], includesLiveDay: false, liveDay: date(3)
        )
        XCTAssertEqual(index.additions(in: closedOnly), ["added": money(20)])
        XCTAssertEqual(index.addedQuantities(in: closedOnly), ["added": 2])
    }

    func testScrubHeadlineUsesActualSelectedValueWhenItDiffersFromPlottedMovement() throws {
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [
                    close(1, value: 100),
                    close(2, value: 130, market: 25),
                    close(3, value: 170, market: 30)
                ],
                currentValue: 170,
                now: date(3, hour: 23)
            ),
            range: .all
        )
        let point = try XCTUnwrap(result.points.last(where: { !$0.isLive }))
        let plottedMarketValue = try XCTUnwrap(result.accounting).anchorValue
            + point.cumulativeMarketMovement
        XCTAssertNotEqual(point.value, plottedMarketValue)

        var selection = PortfolioHistoryScrubSelection()
        selection.select(pointID: point.id)

        XCTAssertEqual(
            selection.headlineValue(in: result, currentValue: money(999)),
            point.value
        )
    }

    func testScrubSelectionClearsWhenGestureEndsOrHistoryRangeChanges() throws {
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [close(1, value: 100), close(2, value: 120)],
                currentValue: 120,
                now: date(2, hour: 23)
            ),
            range: .all
        )
        let pointID = try XCTUnwrap(result.points.last?.id)
        var selection = PortfolioHistoryScrubSelection()

        selection.select(pointID: pointID)
        selection.endScrub()
        XCTAssertNil(selection.selectedPoint(in: result))

        selection.select(pointID: pointID)
        selection.rangeChanged()
        XCTAssertNil(selection.selectedPoint(in: result))
    }

    func testScrubbingTodayUsesTheLatestLiveValueAndAccessibilityLabel() throws {
        let result = PortfolioHistoryEngine.calculate(
            input: input(closes: [close(1, value: 100)], currentValue: 100, now: date(2, hour: 12)),
            range: .all
        )
        let point = try XCTUnwrap(result.points.last)
        XCTAssertTrue(point.isLive)
        var selection = PortfolioHistoryScrubSelection()
        selection.select(pointID: point.id)
        XCTAssertEqual(selection.headlineValue(in: result, currentValue: money(125)), money(125))
        XCTAssertEqual(
            PortfolioHeadlineAccessibility.label(selectedPoint: point, currentValue: money(125), isRecomputing: false),
            "Collection value, \(money(125).formatted())"
        )
    }

    func testScrubSelectionResolvesPointAgainAfterHistoryRefresh() throws {
        func result(dayTwoValue: Int64) -> PortfolioHistoryResult {
            PortfolioHistoryEngine.calculate(
                input: input(
                    closes: [
                        close(1, value: 100),
                        close(2, value: dayTwoValue),
                        close(3, value: 170)
                    ],
                    currentValue: 170,
                    now: date(3, hour: 23)
                ),
                range: .all
            )
        }

        let firstResult = result(dayTwoValue: 120)
        let selectedID = try XCTUnwrap(firstResult.points[1].id)
        var selection = PortfolioHistoryScrubSelection()
        selection.select(pointID: selectedID)

        let refreshedResult = result(dayTwoValue: 145)
        XCTAssertEqual(refreshedResult.points[1].id, selectedID)
        XCTAssertEqual(
            selection.headlineValue(in: refreshedResult, currentValue: money(170)),
            money(145)
        )
    }

    func testScrubbedHeadlineAccessibilityAnnouncesDateAndActualValue() {
        let point = PortfolioHistoryPoint(
            displayDay: date(2),
            instant: date(3),
            value: money(145),
            cumulativeMarketMovement: money(25),
            performanceFactor: 1,
            isLive: false
        )
        let dateLabel = point.displayDay.formatted(PortfolioCalendar.dayFormat(date: .complete))

        XCTAssertEqual(
            PortfolioHeadlineAccessibility.label(
                selectedPoint: point,
                currentValue: money(170),
                isRecomputing: false
            ),
            "Collection value on \(dateLabel), \(money(145).formatted())"
        )
    }

    func testPerformanceFactorExcludesLargeInventoryFlow() {
        let initial = event(quantity: 1, at: date(1, hour: 1))
        let inflow = event(quantity: 500, at: date(2, hour: 1))
        let inflowResult = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [
                    close(1, value: 100),
                    close(2, value: 55_110, market: 5_010, flow: 50_000)
                ],
                events: [initial, inflow],
                observations: [
                    observation(100, at: date(1, hour: 2)),
                    observation(110, at: date(2, hour: 2))
                ],
                currentValue: 55_110,
                now: date(3, hour: 1)
            ),
            range: .all
        )

        XCTAssertEqual(inflowResult.accounting?.market, money(5_010))
        XCTAssertEqual(inflowResult.performanceFactor, Decimal(string: "1.1"))
    }

    func testHistoryAccountingSeparatesAddedAndRemovedValue() {
        var attribution = PortfolioClose.Attribution()
        attribution.added = money(500)
        attribution.removed = money(300)

        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [close(1, value: 100)],
                currentValue: 300,
                now: date(2, hour: 1),
                attribution: attribution
            ),
            range: .all
        )

        XCTAssertEqual(result.accounting?.added, money(500))
        XCTAssertEqual(result.accounting?.removed, money(300))
        XCTAssertEqual(result.accounting?.totalChange, money(200))
        XCTAssertEqual(result.accounting?.unexplained, .zero)
    }

    func testClosedClosePreservesAddedAndRemovedSides() throws {
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [
                    close(1, value: 100),
                    close(2, value: 300, flow: 200, added: 500, removed: 300)
                ],
                currentValue: 300,
                now: date(3, hour: 1)
            ),
            range: .all
        )
        let accounting = try XCTUnwrap(result.accounting)

        XCTAssertEqual(accounting.added, money(500))
        XCTAssertEqual(accounting.removed, money(300))
        XCTAssertEqual(accounting.totalChange, money(200))
        XCTAssertEqual(accounting.unexplained, .zero)
    }

    func testMarketMovementSeriesStartsAtZeroAndEndsAtAccountingMarket() {
        var attribution = PortfolioClose.Attribution()
        attribution.market = money(3)
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [
                    close(1, value: 100, market: 100),
                    close(2, value: 110, market: 10),
                    close(3, value: 108, market: -2)
                ],
                currentValue: 111,
                now: date(4, hour: 1),
                attribution: attribution
            ),
            range: .all
        )

        XCTAssertEqual(
            result.points.map(\.cumulativeMarketMovement),
            [money(0), money(10), money(8), money(11)]
        )
        XCTAssertEqual(result.points.first?.cumulativeMarketMovement, .zero)
        XCTAssertEqual(result.accounting?.market, money(11))
        XCTAssertEqual(result.points.last?.cumulativeMarketMovement, result.accounting?.market)
    }

    func testMarketMovementRangesUseTheSameIntervalLogicAndContributorTotal() {
        let timeZoneID = "UTC"
        let now = zonedDay(2025, 12, 31, timeZoneID: timeZoneID).addingTimeInterval(60 * 60)
        let calendar = PortfolioCalendar.calendar(in: TimeZone(identifier: timeZoneID)!)
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date {
            calendar.date(byAdding: .day, value: offset, to: today)!
        }

        let closes = [
            close(at: day(-400), value: 100, timeZoneID: timeZoneID, market: 100),
            close(at: day(-370), value: 101, timeZoneID: timeZoneID, market: 1),
            close(at: day(-200), value: 103, timeZoneID: timeZoneID, market: 2),
            close(at: day(-100), value: 106, timeZoneID: timeZoneID, market: 3),
            close(at: day(-40), value: 110, timeZoneID: timeZoneID, market: 4),
            close(at: day(-20), value: 115, timeZoneID: timeZoneID, market: 5),
            close(at: day(-6), value: 121, timeZoneID: timeZoneID, market: 6),
            close(at: day(-1), value: 128, timeZoneID: timeZoneID, market: 7)
        ]
        var attribution = PortfolioClose.Attribution()
        attribution.market = money(8)
        var contributionsByDay = Dictionary(uniqueKeysWithValues: closes.map { ($0.date, ["market": $0.market]) })
        contributionsByDay[today] = ["market": money(8)]
        let historyInput = PortfolioHistoryInput(
            closes: closes,
            summary: PortfolioSummary(currentValue: money(136), attribution: attribution),
            epoch: closes.first?.date,
            timeZoneIdentifier: timeZoneID,
            now: now,
            contributions: PortfolioContributionIndex(byDay: contributionsByDay)
        )

        let expectedMarkets: [(PortfolioHistoryRange, Int64)] = [
            (.oneDay, 8),
            (.oneWeek, 15),
            (.oneMonth, 21),
            (.threeMonths, 26),
            (.oneYear, 33),
            (.all, 36)
        ]

        for (range, expectedDollars) in expectedMarkets {
            let result = PortfolioHistoryEngine.calculate(
                input: historyInput,
                range: range
            )
            let expected = money(expectedDollars)

            XCTAssertEqual(result.accounting?.market, expected, "market total for \(range.rawValue)")
            XCTAssertEqual(result.points.first?.cumulativeMarketMovement, .zero)
            XCTAssertEqual(result.points.last?.cumulativeMarketMovement, expected)
            XCTAssertEqual(result.contributions["market"], expected, "contributors for \(range.rawValue)")
        }
    }

    func testInventoryActivityChangesPortfolioValueButNotMarketMovement() {
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [
                    close(1, value: 100),
                    close(2, value: 50_100, flow: 50_000)
                ],
                currentValue: 50_100,
                now: date(3)
            ),
            range: .all
        )

        guard let accounting = result.accounting else {
            XCTFail("Inventory activity scenario should produce accounting")
            return
        }
        XCTAssertEqual(accounting.totalChange, money(50_000))
        XCTAssertEqual(accounting.added, money(50_000))
        XCTAssertEqual(accounting.removed, .zero)
        XCTAssertEqual(accounting.market, .zero)
        XCTAssertEqual(
            PortfolioHistoryDisplay.percentChange(
                amount: accounting.market,
                anchor: accounting.anchorValue
            ),
            0
        )
        XCTAssertEqual(
            result.points.map { accounting.anchorValue + $0.cumulativeMarketMovement },
            [money(100), money(100)]
        )
        XCTAssertTrue(result.contributions.isEmpty)
    }

    func testMarketMovementPhraseNamesTheSelectedRange() {
        XCTAssertEqual(PortfolioHistoryRange.oneDay.pastPeriodPhrase, "today")
        XCTAssertEqual(PortfolioHistoryRange.oneDay.marketMovementPhrase, "market movement today")
        XCTAssertEqual(PortfolioHistoryRange.oneWeek.marketMovementPhrase, "market movement past week")
        XCTAssertEqual(PortfolioHistoryRange.all.marketMovementPhrase, "market movement, all time")
    }

    func testMidnightAnchoredOneDayDisplayCopy() throws {
        let midnightResult = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [close(29, value: 5_945)],
                currentValue: 5_944,
                now: date(30, hour: 6),
                attribution: .init(market: money(-1))
            ),
            range: .oneDay
        )
        XCTAssertTrue(PortfolioHistoryDisplay.isMidnightAnchoredOneDay(midnightResult))
        XCTAssertEqual(
            PortfolioHistoryDisplay.heroPeriodLabel(for: midnightResult),
            "since midnight (\(money(5_945).formatted()))"
        )
        XCTAssertEqual(PortfolioHistoryDisplay.moversHeading(for: midnightResult), "What changed today")
        XCTAssertEqual(
            PortfolioHistoryDisplay.startingValueLabel(for: midnightResult),
            "Midnight close (\(date(29).formatted(PortfolioCalendar.dayFormat(date: .abbreviated))))"
        )

        var midnightWithFlow = midnightResult
        midnightWithFlow.accounting?.added = money(10)
        XCTAssertEqual(PortfolioHistoryDisplay.heroPeriodLabel(for: midnightWithFlow), "market since midnight")

        let olderAnchorResult = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [close(28, value: 5_948)],
                currentValue: 5_944,
                now: date(30, hour: 6),
                attribution: .init(market: money(-4))
            ),
            range: .oneDay
        )
        let olderDateLabel = date(28).formatted(PortfolioCalendar.dayFormat(date: .abbreviated))
        XCTAssertFalse(PortfolioHistoryDisplay.isMidnightAnchoredOneDay(olderAnchorResult))
        XCTAssertEqual(PortfolioHistoryDisplay.heroPeriodLabel(for: olderAnchorResult), "since \(olderDateLabel) close")
        XCTAssertEqual(PortfolioHistoryDisplay.moversHeading(for: olderAnchorResult), "What changed since \(olderDateLabel)")
        XCTAssertEqual(
            PortfolioHistoryDisplay.startingValueLabel(for: olderAnchorResult),
            "Starting value (\(olderDateLabel) close)"
        )

        let oneWeekResult = PortfolioHistoryEngine.calculate(
            input: input(closes: [close(23, value: 100)], currentValue: 110, now: date(30, hour: 6)),
            range: .oneWeek
        )
        XCTAssertEqual(PortfolioHistoryDisplay.heroPeriodLabel(for: oneWeekResult), "past week")
        XCTAssertEqual(PortfolioHistoryDisplay.moversHeading(for: oneWeekResult), "What changed over the past week")
        XCTAssertEqual(
            PortfolioHistoryDisplay.startingValueLabel(for: oneWeekResult),
            "Starting value (\(date(23).formatted(PortfolioCalendar.dayFormat(date: .abbreviated))) close)"
        )

        let allResult = PortfolioHistoryEngine.calculate(
            input: input(closes: [close(1, value: 100)], currentValue: 110, now: date(30, hour: 6)),
            range: .all
        )
        XCTAssertEqual(PortfolioHistoryDisplay.heroPeriodLabel(for: allResult), "all time")
        XCTAssertEqual(PortfolioHistoryDisplay.moversHeading(for: allResult), "What changed over all time")
        XCTAssertEqual(
            PortfolioHistoryDisplay.startingValueLabel(for: allResult),
            "Starting value (\(date(1).formatted(PortfolioCalendar.dayFormat(date: .abbreviated))) close)"
        )

        let anchorPoint = try XCTUnwrap(midnightResult.points.first)
        XCTAssertEqual(
            PortfolioHeadlineAccessibility.label(
                selectedPoint: anchorPoint,
                currentValue: money(5_944),
                isRecomputing: false,
                isMidnightAnchor: true
            ),
            "Collection value at midnight, \(money(5_945).formatted())"
        )
    }

    func testAccountingAdjustmentsDoNotBecomeMarketContributors() {
        var adjustedClose = close(2, value: 110)
        adjustedClose.corrections = money(4)
        adjustedClose.newlyAddedValue = money(2)
        adjustedClose.pricingAdjustment = money(4)

        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [close(1, value: 100), adjustedClose],
                currentValue: 110,
                now: date(3)
            ),
            range: .all
        )

        XCTAssertEqual(result.accounting?.market, .zero)
        XCTAssertEqual(result.accounting?.corrections, money(4))
        XCTAssertEqual(result.accounting?.newlyAddedValue, money(2))
        XCTAssertEqual(result.accounting?.pricingAdjustments, money(4))
        XCTAssertEqual(result.accounting?.unexplained, .zero)
        XCTAssertTrue(result.contributions.isEmpty)
    }

    func testNewlyAddedValueFlowsThroughHistoryWithoutBecomingPricingAdjustment() {
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [
                    close(1, value: 0),
                    close(2, value: 100, newlyAddedValue: 100)
                ],
                currentValue: 100,
                now: date(3, hour: 1)
            ),
            range: .all
        )

        XCTAssertEqual(result.accounting?.newlyAddedValue, money(100))
        XCTAssertEqual(result.accounting?.pricingAdjustments, .zero)
        XCTAssertEqual(result.accounting?.unexplained, .zero)
    }

    func testPerformanceDollarsScaleFactorFromAnchorValue() {
        XCTAssertEqual(
            PortfolioHistoryDisplay.performanceDollars(
                factor: Decimal(string: "1.25"),
                anchorValue: money(100)
            ),
            25
        )
    }

    func testZeroAnchorOmitsPerformancePercentageAndDollarScaling() {
        XCTAssertNil(
            PortfolioHistoryDisplay.percentChange(amount: money(10), anchor: .zero)
        )
        XCTAssertNil(
            PortfolioHistoryDisplay.performanceDollars(
                factor: Decimal(string: "1.25"),
                anchorValue: .zero
            )
        )
    }

    func testBreakdownPolicyMatchesEveryDisclosureComponent() {
        let zero = PortfolioHistoryAccounting(
            anchorValue: money(100),
            endValue: money(100),
            market: .zero,
            added: .zero,
            removed: .zero,
            corrections: .zero,
            newlyAddedValue: .zero,
            pricingAdjustments: .zero,
            unexplained: .zero
        )
        XCTAssertFalse(PortfolioHistoryDisplay.hasBreakdown(zero))

        for component in [
            PortfolioHistoryAccounting(
                anchorValue: money(100), endValue: money(100), market: .zero,
                added: money(1), removed: .zero, corrections: .zero,
                newlyAddedValue: .zero,
                pricingAdjustments: .zero, unexplained: .zero
            ),
            PortfolioHistoryAccounting(
                anchorValue: money(100), endValue: money(100), market: .zero,
                added: .zero, removed: .zero, corrections: money(1),
                newlyAddedValue: .zero,
                pricingAdjustments: .zero, unexplained: .zero
            ),
            PortfolioHistoryAccounting(
                anchorValue: money(100), endValue: money(100), market: .zero,
                added: .zero, removed: .zero, corrections: .zero,
                newlyAddedValue: money(1),
                pricingAdjustments: .zero, unexplained: .zero
            ),
            PortfolioHistoryAccounting(
                anchorValue: money(100), endValue: money(100), market: .zero,
                added: .zero, removed: .zero, corrections: .zero,
                pricingAdjustments: money(1), unexplained: .zero
            ),
            PortfolioHistoryAccounting(
                anchorValue: money(100), endValue: money(100), market: .zero,
                added: .zero, removed: .zero, corrections: .zero,
                newlyAddedValue: .zero,
                pricingAdjustments: .zero, unexplained: money(1)
            )
        ] {
            XCTAssertTrue(PortfolioHistoryDisplay.hasBreakdown(component))
        }
    }

    func testSignedDisplayLeavesZeroUnsigned() {
        XCTAssertEqual(
            PortfolioHistoryDisplay.signedCurrency(.zero),
            Money.zero.formatted()
        )
        XCTAssertEqual(
            PortfolioHistoryDisplay.signedPercent(0),
            0.0.formatted(.percent.precision(.fractionLength(2)))
        )
    }

    private func zonedDay(_ year: Int, _ month: Int, _ day: Int, timeZoneID: String) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func close(
        at displayDay: Date,
        value: Int64,
        revision: Int = 1,
        timeZoneID: String,
        market: Int64 = 0,
        flow: Int64 = 0
    ) -> PortfolioPublishedClose {
        PortfolioPublishedClose(
            date: displayDay, revision: revision, timeZoneIdentifier: timeZoneID,
            closeValue: money(value), market: money(market), flow: money(flow),
            corrections: .zero, pricingAdjustment: .zero, carriedForwardValue: .zero,
            coverage: .complete, refreshedInstrumentCount: 1,
            carriedForwardInstrumentCount: 0, pricedPositionCount: 1,
            excludedCount: 0, revisionReason: nil
        )
    }

    func testClosedPeriodsExcludeEndingMidnightAndNextPeriodIncludesItOnce() {
        let midnightEvent = event(quantity: 1, at: date(2))
        let first = PortfolioClose.attribute(
            events: [midnightEvent], observations: [observation(10, at: date(1))],
            boundary: date(1), now: date(2), currentValue: .zero,
            includeEndpoint: false
        )
        let second = PortfolioClose.attribute(
            events: [midnightEvent], observations: [observation(10, at: date(1))],
            boundary: date(2), now: date(3), currentValue: money(10),
            includeEndpoint: false
        )

        XCTAssertEqual(first.added, .zero)
        XCTAssertEqual(second.added, money(10))
        XCTAssertEqual(
            PortfolioClose.state(events: [midnightEvent], observations: [], asOf: date(3)).quantities.values.reduce(0, +),
            1
        )
    }

    func testLargeInventoryFlowChangesValueButNotPerformance() {
        let events = [event(quantity: 500, at: date(2, hour: 1))]
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [close(1, value: 100), close(2, value: 50_100, flow: 50_000)],
                events: events, observations: [observation(100, at: date(1, hour: 1))],
                currentValue: 50_100, now: date(3, hour: 1)
            ),
            range: .all
        )

        XCTAssertEqual(result.points.last?.value, money(50_100))
        XCTAssertEqual(result.performanceFactor, Decimal(1))
        XCTAssertEqual(result.accounting?.added, money(50_000))
        XCTAssertEqual(result.accounting?.removed, .zero)
    }

    func testChainedMarketReturnsMultiply() {
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [close(1, value: 100), close(2, value: 110, market: 10), close(3, value: 121, market: 11)],
                events: [event(quantity: 1, at: date(1, hour: 1))],
                observations: [
                    observation(100, at: date(1)),
                    observation(110, at: date(2)),
                    observation(121, at: date(3))
                ],
                currentValue: 121, now: date(4, hour: 1)
            ),
            range: .all
        )

        XCTAssertEqual(result.performanceFactor, Decimal(string: "1.21"))
    }

    func testZeroDenominatorMakesPerformanceUnavailable() {
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [close(1, value: 0), close(2, value: 10, market: 10)],
                events: [event(quantity: 1, at: date(1, hour: 1))],
                observations: [observation(0, at: date(1)), observation(10, at: date(2))],
                currentValue: 10, now: date(3, hour: 1)
            ),
            range: .all
        )

        XCTAssertFalse(result.performanceAvailable)
        XCTAssertNil(result.performanceFactor)
    }

    func testLatestRevisionIsTheOnlyChartPointAndAuditRetainsOriginal() {
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [
                    close(1, value: 100),
                    close(2, value: 110, revision: 1),
                    close(2, value: 115, revision: 2, reason: .lateInventoryTruth),
                    close(3, value: 120)
                ],
                currentValue: 120, now: date(4)
            ),
            range: .all
        )

        XCTAssertEqual(result.points.filter { !$0.isLive }.map(\.value), [money(100), money(115), money(120)])
        XCTAssertEqual(result.revisions.count, 1)
        XCTAssertEqual(result.revisions.first?.original.closeValue, money(110))
        XCTAssertEqual(result.revisions.first?.latest.closeValue, money(115))
    }

    func testAnchorContributionsAreExcludedAndResidualIsVisible() {
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [close(1, value: 100, market: 100), close(2, value: 120, market: 20)],
                currentValue: 120, now: date(3)
            ),
            range: .all
        )

        XCTAssertEqual(result.accounting?.market, money(20))
        XCTAssertEqual(result.accounting?.totalChange, money(20))
        XCTAssertEqual(result.accounting?.unexplained, .zero)
    }

    func testNewlyAddedAssetParticipatesInSubsequentMarketReturns() {
        let assetA = event(quantity: 1, at: date(1, hour: 1), instrument: "a")
        let assetB = event(quantity: 1, at: date(2, hour: 1), instrument: "b")
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [close(1, value: 100), close(2, value: 160, market: 10, flow: 50)],
                events: [assetA, assetB],
                observations: [
                    observation(100, at: date(1, hour: 2), instrument: "a"),
                    observation(50, at: date(2, hour: 2), instrument: "b"),
                    observation(60, at: date(2, hour: 3), instrument: "b")
                ],
                currentValue: 160, now: date(3, hour: 1)
            ),
            range: .all
        )

        XCTAssertEqual(result.performanceFactor, Decimal(string: "1.0666666666666667"))
    }

    func testNonMarketObservationKindsDoNotCreatePerformanceLinks() {
        let ownership = event(quantity: 1, at: date(1, hour: 1))
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [close(1, value: 100), close(2, value: 100)],
                events: [ownership],
                observations: [
                    observation(100, at: date(1, hour: 2)),
                    observation(110, at: date(2, hour: 1), kind: .sourceRestatement),
                    observation(120, at: date(2, hour: 2), kind: .sourceTransition),
                    invalidation(at: date(2, hour: 3)),
                    observation(130, at: date(2, hour: 4))
                ],
                currentValue: 100, now: date(3, hour: 1)
            ),
            range: .all
        )

        XCTAssertTrue(result.performanceAvailable)
        XCTAssertEqual(result.performanceFactor, Decimal(1))
    }

    func testSamePeriodUndoCollapsesButLaterReversalIsCorrection() {
        let original = event(quantity: 1, at: date(2, hour: 1))
        var samePeriodUndo = event(quantity: -1, at: date(2, hour: 2), operationID: UUID())
        samePeriodUndo.reversesEventID = original.eventID
        let collapsed = PortfolioClose.attribute(
            events: [original, samePeriodUndo], observations: [observation(10, at: date(1, hour: 1))],
            boundary: date(2), now: date(3), currentValue: .zero, includeEndpoint: false
        )
        XCTAssertEqual(collapsed.added, .zero)
        XCTAssertEqual(collapsed.corrections, .zero)

        var laterReversal = event(quantity: -1, at: date(4, hour: 1), operationID: UUID())
        laterReversal.reversesEventID = original.eventID
        let firstPeriod = PortfolioClose.attribute(
            events: [original, laterReversal], observations: [observation(10, at: date(1, hour: 1))],
            boundary: date(2), now: date(3), currentValue: money(10), includeEndpoint: false
        )
        let laterPeriod = PortfolioClose.attribute(
            events: [original, laterReversal], observations: [observation(10, at: date(1, hour: 1))],
            boundary: date(4), now: date(5), currentValue: .zero, includeEndpoint: false
        )
        XCTAssertEqual(firstPeriod.added, money(10))
        XCTAssertEqual(laterPeriod.corrections, money(-10))
        XCTAssertEqual(laterPeriod.added, .zero)
        XCTAssertEqual(laterPeriod.removed, .zero)
    }

    func testCrossMidnightUndoBelongsToNextClosedPeriod() {
        let original = event(quantity: 1, at: date(1, hour: 23))
        var undo = event(quantity: -1, at: date(2), operationID: UUID())
        undo.reversesEventID = original.eventID
        let observations = [observation(10, at: date(1, hour: 1))]

        let first = PortfolioClose.attribute(
            events: [original, undo], observations: observations,
            boundary: date(1), now: date(2), currentValue: money(10), includeEndpoint: false
        )
        let second = PortfolioClose.attribute(
            events: [original, undo], observations: observations,
            boundary: date(2), now: date(3), currentValue: .zero, includeEndpoint: false
        )

        XCTAssertEqual(first.added, money(10))
        XCTAssertEqual(first.corrections, .zero)
        XCTAssertEqual(second.corrections, money(-10))
    }

    func testCalendarRangeAndCloseInstantRespectDST() {
        let zone = "America/Denver"
        let march9 = zonedDay(2024, 3, 9, timeZoneID: zone)
        let march10 = zonedDay(2024, 3, 10, timeZoneID: zone)
        let march11 = zonedDay(2024, 3, 11, timeZoneID: zone)
        let springClose = close(at: march9, value: 100, timeZoneID: zone)
        let nextClose = close(at: march10, value: 100, timeZoneID: zone)

        XCTAssertEqual(springClose.instant, march10)
        XCTAssertEqual(nextClose.instant, march11)
        XCTAssertEqual(nextClose.instant.timeIntervalSince(springClose.instant), 23 * 60 * 60)

        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [springClose, nextClose], currentValue: 100,
                now: zonedDay(2024, 4, 10, timeZoneID: zone)
            ),
            range: .oneMonth
        )
        XCTAssertEqual(result.points.first?.displayDay, march10)
    }

    func testLiveEndpointIsNotDuplicatedAtCloseBoundary() {
        let closeBoundary = PortfolioCalendar.boundary(afterDay: date(2), in: TimeZone(secondsFromGMT: 0)!)
        let atBoundary = PortfolioHistoryEngine.calculate(
            input: input(closes: [close(1, value: 100), close(2, value: 110)], currentValue: 110, now: closeBoundary),
            range: .all
        )
        let afterBoundary = PortfolioHistoryEngine.calculate(
            input: input(closes: [close(1, value: 100), close(2, value: 110)], currentValue: 110, now: date(3, hour: 1)),
            range: .all
        )

        XCTAssertEqual(atBoundary.points.count, 2)
        XCTAssertEqual(afterBoundary.points.count, 3)
        XCTAssertTrue(afterBoundary.points.last?.isLive == true)
    }

    func testHistoryEndsAtNowWhenStoredCloseIsAheadOfTheClock() {
        let now = date(3, hour: 1)
        let result = PortfolioHistoryEngine.calculate(
            input: input(
                closes: [
                    close(1, value: 100),
                    close(2, value: 110, market: 10),
                    close(3, value: 900, market: 790),
                    close(3, value: 901, revision: 2, market: 791, reason: .recomputed)
                ],
                currentValue: 115,
                now: now
            ),
            range: .all
        )

        XCTAssertEqual(result.points.map(\.value), [money(100), money(110), money(115)])
        XCTAssertEqual(result.points.last?.instant, now)
        XCTAssertTrue(result.points.last?.isLive == true)
        XCTAssertEqual(result.accounting?.market, money(10))
        XCTAssertEqual(result.accountingInterval?.includedClosedDays, [date(2)])
        XCTAssertTrue(result.revisions.isEmpty)
    }

    func testEmptyHistoryIsExplicitlyEmpty() {
        let empty = PortfolioHistoryEngine.calculate(
            input: input(closes: [], currentValue: 0, now: date(3)), range: .all
        )

        XCTAssertTrue(empty.isEmpty)
        XCTAssertFalse(empty.hasTwoPublishedPoints)
    }

    func testOneCloseAtItsOwnBoundaryPlotsExactlyOnePoint() {
        // `date(3)` *is* the economic instant of day 2's close. A live point
        // there would draw the same moment twice under two different labels.
        let atBoundary = PortfolioHistoryEngine.calculate(
            input: input(closes: [close(2, value: 100)], currentValue: 100, now: date(3)),
            range: .all
        )

        XCTAssertEqual(atBoundary.points.count, 1)
        XCTAssertEqual(atBoundary.points.first?.isLive, false)
        XCTAssertFalse(atBoundary.hasTwoPublishedPoints)
    }

    func testOneCloseGainsALivePointOnceTimeMovesPastTheBoundary() {
        // One hour later there is a genuinely distinct instant to plot, but
        // still only one *published* close — so the range picker stays
        // unavailable.
        let afterBoundary = PortfolioHistoryEngine.calculate(
            input: input(closes: [close(2, value: 100)], currentValue: 100, now: date(3, hour: 1)),
            range: .all
        )

        XCTAssertEqual(afterBoundary.points.count, 2)
        XCTAssertEqual(afterBoundary.points.last?.isLive, true)
        XCTAssertFalse(afterBoundary.hasTwoPublishedPoints)
    }

    func testContributionsAreScopedToTheSelectedHistoryRange() {
        let historyInput = PortfolioHistoryInput(
            closes: [
                close(1, value: 100),
                close(2, value: 112, market: 12),
                close(3, value: 112),
                close(4, value: 112)
            ],
            summary: PortfolioSummary(currentValue: money(112)),
            epoch: date(1),
            timeZoneIdentifier: "UTC",
            now: date(10),
            contributions: PortfolioContributionIndex(
                byDay: [date(2): ["card": money(12)]]
            )
        )
        let resultForThreeMonths = PortfolioHistoryEngine.calculate(
            input: historyInput,
            range: .threeMonths
        )
        let resultForOneWeek = PortfolioHistoryEngine.calculate(
            input: historyInput,
            range: .oneWeek
        )

        XCTAssertEqual(resultForThreeMonths.contributions, ["card": money(12)])
        XCTAssertTrue(resultForOneWeek.contributions.isEmpty)
        XCTAssertNotEqual(
            resultForThreeMonths.accountingInterval?.anchorDate,
            resultForOneWeek.accountingInterval?.anchorDate
        )
    }

    func testHistoryPointsUseTheSameLiveDayWindowAsAccounting() throws {
        let historyInput = PortfolioHistoryInput(
            closes: [
                close(1, value: 100),
                close(2, value: 100),
                close(3, value: 100),
                close(4, value: 100)
            ],
            summary: PortfolioSummary(currentValue: money(100)),
            epoch: date(1),
            timeZoneIdentifier: "UTC",
            now: date(10)
        )

        for range in PortfolioHistoryRange.allCases {
            let result = PortfolioHistoryEngine.calculate(
                input: historyInput,
                range: range
            )
            let interval = try XCTUnwrap(result.accountingInterval)
            let expectedDays = Set(
                interval.includedClosedDays
                    + (interval.includesLiveDay ? [interval.liveDay].compactMap { $0 } : [])
            )
            // The first point is the anchor close, not a contribution inside
            // the selected period. All later points must match the interval.
            let plottedDays = Set(result.points.dropFirst().map(\.displayDay))

            XCTAssertEqual(plottedDays, expectedDays, "range \(range.rawValue)")
            XCTAssertEqual(
                result.points.contains(where: \.isLive),
                interval.includesLiveDay,
                "range \(range.rawValue)"
            )
        }
    }

    func testOneDayRangeUsesPreviousDayAnchorAndLiveEndpoint() throws {
        let now = date(10, hour: 12)
        let result = PortfolioHistoryEngine.calculate(
            input: PortfolioHistoryInput(
                closes: [
                    close(8, value: 80),
                    close(9, value: 90)
                ],
                summary: PortfolioSummary(currentValue: money(100)),
                epoch: date(8),
                timeZoneIdentifier: "UTC",
                now: now
            ),
            range: .oneDay
        )

        XCTAssertEqual(result.accountingInterval?.anchorDate, date(9))
        XCTAssertEqual(result.accountingInterval?.includedClosedDays, [])
        XCTAssertEqual(result.accountingInterval?.liveDay, date(10))
        XCTAssertEqual(result.points.map(\.displayDay), [date(9), date(10)])
        XCTAssertTrue(try XCTUnwrap(result.points.last).isLive)
    }

    func testShuffledInputsProduceIdenticalHistory() {
        let first = event(quantity: 1, at: date(2, hour: 1), instrument: "a")
        let second = event(quantity: 1, at: date(2, hour: 1), instrument: "b")
        let observations = [
            observation(10, at: date(1, hour: 1), instrument: "a"),
            observation(20, at: date(1, hour: 1), instrument: "b"),
            observation(11, at: date(2, hour: 2), instrument: "a"),
            observation(22, at: date(2, hour: 2), instrument: "b")
        ]
        let closes = [close(1, value: 0), close(2, value: 33)]
        let baseline = PortfolioHistoryEngine.calculate(
            input: input(closes: closes, events: [first, second], observations: observations, currentValue: 33, now: date(3)),
            range: .all
        )
        let shuffled = PortfolioHistoryEngine.calculate(
            input: input(closes: closes.reversed(), events: [second, first], observations: observations.reversed(), currentValue: 33, now: date(3)),
            range: .all
        )

        XCTAssertEqual(baseline, shuffled)
    }

    @MainActor
    func testChartFillStaysBelowLineWhenSeriesCrossesPeriodStart() async throws {
        let previousRange = UserDefaults.standard.object(forKey: "portfolioHistoryRange")
        defer { UserDefaults.standard.set(previousRange, forKey: "portfolioHistoryRange") }

        let winningSeries = [
            close(1, value: 1000),
            close(2, value: 960, market: -40),
            close(3, value: 940, market: -20),
            close(4, value: 900, market: -40),
            close(5, value: 960, market: 60),
            close(6, value: 930, market: -30),
            close(7, value: 1050, market: 120)
        ]
        try await assertFillOnlyBelowLine(
            closes: winningSeries,
            currentValue: 1050,
            expectPositive: true
        )

        let losingSeries = [
            close(1, value: 1000),
            close(2, value: 1040, market: 40),
            close(3, value: 1060, market: 20),
            close(4, value: 1100, market: 40),
            close(5, value: 1040, market: -60),
            close(6, value: 1070, market: 30),
            close(7, value: 950, market: -120)
        ]
        try await assertFillOnlyBelowLine(
            closes: losingSeries,
            currentValue: 950,
            expectPositive: false
        )
    }

    @MainActor
    private func assertFillOnlyBelowLine(
        closes: [PortfolioPublishedClose],
        currentValue: Int64,
        expectPositive: Bool
    ) async throws {
        let result = PortfolioHistoryEngine.calculate(
            input: PortfolioHistoryInput(
                closes: closes,
                summary: PortfolioSummary(currentValue: money(currentValue)),
                epoch: date(1),
                timeZoneIdentifier: "UTC",
                now: date(8, hour: 12)
            ),
            range: .oneWeek
        )
        let market = try XCTUnwrap(result.accounting?.market)
        if expectPositive {
            XCTAssertGreaterThan(market, .zero)
        } else {
            XCTAssertLessThan(market, .zero)
        }

        let container = try ModelContainer(
            for: PortfolioDailyClose.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let store = PortfolioHistoryStore(calculate: { _, _ in result })
        store.range = .oneWeek
        store.recompute(
            context: container.mainContext,
            summary: PortfolioSummary(currentValue: money(currentValue)),
            factors: .init(),
            contributions: .init(),
            now: date(7, hour: 12)
        )
        await store.waitForPendingComputation()

        let view = PortfolioHistoryView(
            history: store,
            selection: .constant(PortfolioHistoryScrubSelection())
        )
        .frame(width: 390)
        .background(Color.black)
        .environment(\.colorScheme, .dark)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let cgImage = try XCTUnwrap(renderer.cgImage)
        let width = cgImage.width
        let height = cgImage.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Sample across the chart (both below and above the period-start
        // baseline) to verify the fill stays strictly below the line everywhere.
        let sampleXs = [width / 4, width / 2, (width * 3) / 4, (width * 9) / 10]
        var peakBelowChroma = 0
        for sampleX in sampleXs {
            func chroma(atY y: Int) -> Int {
                let offset = (y * width + sampleX) * 4
                let r = Int(rgba[offset])
                let g = Int(rgba[offset + 1])
                let b = Int(rgba[offset + 2])
                return expectPositive ? (g - max(r, b)) : (r - max(g, b))
            }

            let lineY = try XCTUnwrap((0..<height).max { chroma(atY: $0) < chroma(atY: $1) })
            XCTAssertGreaterThan(chroma(atY: lineY), 60, "Expected to locate the chart stroke at x=\(sampleX)")

            let maxAbove = (0..<max(0, lineY - 6)).map(chroma(atY:)).max() ?? 0
            let maxBelow = (min(height, lineY + 6)..<height).map(chroma(atY:)).max() ?? 0
            XCTAssertLessThanOrEqual(
                maxAbove, 2,
                "Chart fill must not appear above the line at x=\(sampleX) (lineY=\(lineY), maxAbove=\(maxAbove))"
            )
            XCTAssertGreaterThanOrEqual(
                maxBelow, 1,
                "Chart fill must appear below the line at x=\(sampleX) (lineY=\(lineY), maxBelow=\(maxBelow))"
            )
            peakBelowChroma = max(peakBelowChroma, maxBelow)
        }
        XCTAssertGreaterThan(peakBelowChroma, 10, "Expected visible area fill below the line")
    }
}
