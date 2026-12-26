import SwiftData
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import TradingCardScanner

/// The two trust rules that are easy to regress silently: never labelling one
/// period's accounting with another period's name, and never letting a timer
/// clear a problem nobody fixed.
final class PortfolioTrustPassTests: XCTestCase {

    // MARK: - A result belongs to exactly one range

    private func result(range: PortfolioHistoryRange) -> PortfolioHistoryResult {
        PortfolioHistoryResult(
            range: range,
            points: [],
            accounting: nil,
            performanceFactor: nil,
            performanceAvailable: true,
            coverage: PortfolioHistoryCoverage(),
            revisions: [],
            trackingBeganDate: nil,
            hasTwoPublishedPoints: false,
            accountingInterval: nil,
            contributions: [:],
            hasEligibleMarketMovement: false
        )
    }

    func testAResultOnlyMatchesItsOwnRange() {
        let oneMonth = result(range: .oneMonth)

        XCTAssertTrue(oneMonth.matches(range: .oneMonth))
        // Stale range: this is the 1M total that must never render under a 3M
        // heading while the replacement computes.
        XCTAssertFalse(oneMonth.matches(range: .threeMonths))
    }

    func testCardMovementStateKeepsRecordingAndNoMovementVisible() {
        let recording = result(range: .oneMonth)
        XCTAssertEqual(recording.cardMovement(for: "card"), .historyRecording)

        var settled = recording
        settled.hasTwoPublishedPoints = true
        settled.accountingInterval = PortfolioAccountingInterval(
            anchorDate: Date(timeIntervalSince1970: 1),
            includedClosedDays: [],
            includesLiveDay: true,
            liveDay: Date(timeIntervalSince1970: 2)
        )
        XCTAssertEqual(
            settled.cardMovement(for: "card"),
            .noRecordedMarketMovement
        )

        settled.movementDetails = [
            "card": PortfolioContributionDetail(
                totalImpact: Money(tenThousandths: -500),
                cumulativeUnitMovement: Money(tenThousandths: -500),
                affectedQuantities: [1]
            )
        ]
        if case .recorded(let detail) = settled.cardMovement(for: "card") {
            XCTAssertEqual(detail.totalImpact, Money(tenThousandths: -500))
        } else {
            XCTFail("Expected a recorded card movement")
        }
    }

    func testRecordedImpactKeepsItsSignAndHistoricalQuantity() {
        var daily = result(range: .oneDay)
        let changedQuantity = PortfolioContributionDetail(totalImpact: Money(tenThousandths: -9_800),
            cumulativeUnitMovement: Money(tenThousandths: -4_900), affectedQuantities: [1, 3])
        daily.movementDetails = ["card": changedQuantity]
        XCTAssertEqual(daily.cardMovement(for: "card"), .recorded(changedQuantity))
        XCTAssertEqual(daily.cardMovement(for: "other-card"), .historyRecording)
    }

    // MARK: - Unresolved failures outlive transient feedback

    private func summary(failed: Int, unreachable: Bool) -> PriceRefreshController.Summary {
        var summary = PriceRefreshController.Summary(
            checkedAt: Date(timeIntervalSince1970: 1_700_000_000),
            priced: 12,
            failed: failed,
            latestSourceUpdate: nil,
            checkedUnstampedProvider: false,
            changedPrices: true,
            foundNothingNewer: false
        )
        summary.providerUnreachable = unreachable
        return summary
    }

    func testAFailedRefreshIsNotTransientFeedback() {
        // The ten-second timer clears feedback. A refresh that failed is not
        // feedback — it is a condition, and the Portfolio attention indicator
        // reads it. Clearing it would make the app look healthy while nothing
        // had been fixed.
        XCTAssertFalse(
            PriceRefreshController.isTransientSuccessStatus(
                .finished(summary(failed: 3, unreachable: false))
            )
        )
        XCTAssertFalse(
            PriceRefreshController.isTransientSuccessStatus(
                .finished(summary(failed: 0, unreachable: true))
            )
        )
    }

    func testAGradedLookupMissIsNotTransientFeedback() {
        var result = summary(failed: 0, unreachable: false)
        result.gradedLookupMisses = 1

        XCTAssertFalse(
            PriceRefreshController.isTransientSuccessStatus(.finished(result))
        )
    }

    func testASuccessfulRefreshIsTransientFeedbackAndResolvesTheFailure() {
        // A clean retry is both dismissable and the thing that clears the
        // attention state, because the status it replaces is the state.
        XCTAssertTrue(
            PriceRefreshController.isTransientSuccessStatus(
                .finished(summary(failed: 0, unreachable: false))
            )
        )
        XCTAssertTrue(PriceRefreshController.isTransientSuccessStatus(.recentlyChecked))
    }

    func testInFlightAndIdleStatusesAreNeverDismissed() {
        XCTAssertFalse(PriceRefreshController.isTransientSuccessStatus(.idle))
        XCTAssertFalse(
            PriceRefreshController.isTransientSuccessStatus(.refreshing(completed: 2, total: 9))
        )
    }
}

final class PortfolioHoldingRankingTests: XCTestCase {
    private func money(_ dollars: Double) -> Money {
        guard let money = Money(rounding: dollars) else {
            fatalError("Test money must be representable")
        }
        return money
    }

    private func holding(
        key: String,
        unitPrice: Double?,
        quantity: Int
    ) -> PortfolioHoldingSnapshot {
        let unit = unitPrice.map(money)
        return PortfolioHoldingSnapshot(
            collectionKey: key,
            name: key,
            detail: "Test set",
            userArtworkFilename: nil,
            artworkURL: nil,
            artworkFallbackURL: nil,
            quantity: quantity,
            unitPrice: unit,
            holdingValue: unit?.multiplied(by: quantity),
            priceStorageKey: "price-\(key)"
        )
    }

    func testMostValuableCardsRankBySingleCardPrice() {
        let duplicate = holding(key: "duplicate", unitPrice: 20, quantity: 3)
        let higherSingle = holding(key: "higher-single", unitPrice: 25, quantity: 1)
        let lowerSingle = holding(key: "lower-single", unitPrice: 15, quantity: 1)

        let ranked = PortfolioHoldingSnapshot.rankedByUnitPrice([
            duplicate,
            lowerSingle,
            higherSingle
        ])

        XCTAssertEqual(ranked.map(\.collectionKey), [
            "higher-single",
            "duplicate",
            "lower-single"
        ])
        XCTAssertEqual(ranked[1].unitPrice, money(20))
        XCTAssertEqual(ranked[1].holdingValue, money(60))
    }

    func testEqualPricesUseStableKeyAndUnpricedHoldingsRemainLast() {
        let unpriced = holding(key: "unpriced", unitPrice: nil, quantity: 2)
        let tiedLater = holding(key: "z-tied", unitPrice: 10, quantity: 4)
        let tiedEarlier = holding(key: "a-tied", unitPrice: 10, quantity: 1)

        let ranked = PortfolioHoldingSnapshot.rankedByUnitPrice([
            unpriced,
            tiedLater,
            tiedEarlier
        ])

        XCTAssertEqual(ranked.map(\.collectionKey), ["a-tied", "z-tied", "unpriced"])
        XCTAssertNil(ranked.last?.unitPrice)
        XCTAssertNil(ranked.last?.holdingValue)
    }
}

private actor ContributorsPeriodProbe {
    private var shouldPauseNext = false
    private var started: CheckedContinuation<Void, Never>?
    private var releasePending: CheckedContinuation<Void, Never>?
    private var isPaused = false

    func pauseNextCalculation() {
        shouldPauseNext = true
    }

    func waitUntilPaused() async {
        guard !isPaused else { return }
        await withCheckedContinuation { started = $0 }
    }

    func release() {
        isPaused = false
        releasePending?.resume()
        releasePending = nil
    }

    func waitIfNeeded() async {
        guard shouldPauseNext else { return }
        shouldPauseNext = false
        isPaused = true
        await withCheckedContinuation { continuation in
            releasePending = continuation
            started?.resume()
            started = nil
        }
    }
}

final class PortfolioContributorsPeriodTests: XCTestCase {
    private func makeResult(
        range: PortfolioHistoryRange,
        market: Money,
        contributions: [String: Money] = [:],
        movementDetails: [String: PortfolioContributionDetail] = [:],
        hasEligibleMarketMovement: Bool = true,
        coverage: PortfolioHistoryCoverage = PortfolioHistoryCoverage()
    ) -> PortfolioHistoryResult {
        PortfolioHistoryResult(
            range: range,
            points: [],
            accounting: PortfolioHistoryAccounting(
                anchorValue: Money(tenThousandths: 1_000_000),
                endValue: Money(tenThousandths: 1_000_000) + market,
                market: market,
                added: .zero,
                removed: .zero,
                corrections: .zero,
                pricingAdjustments: .zero,
                unexplained: .zero
            ),
            performanceFactor: nil,
            performanceAvailable: true,
            coverage: coverage,
            revisions: [],
            trackingBeganDate: nil,
            hasTwoPublishedPoints: true,
            accountingInterval: PortfolioAccountingInterval(
                anchorDate: Date(timeIntervalSince1970: 1_700_000_000),
                includedClosedDays: [],
                includesLiveDay: true,
                liveDay: Date(timeIntervalSince1970: 1_700_086_400)
            ),
            contributions: contributions,
            movementDetails: movementDetails,
            hasEligibleMarketMovement: hasEligibleMarketMovement
        )
    }

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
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
        let container = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        container.mainContext.insert(
            PortfolioDailyClose(
                date: Date(timeIntervalSince1970: 1_700_000_000),
                revision: 1,
                timeZoneIdentifier: "UTC",
                closeValue: Money(tenThousandths: 1_000_000),
                market: .zero,
                flow: .zero,
                corrections: .zero,
                pricingAdjustment: .zero,
                carriedForwardValue: .zero,
                coverage: .complete,
                refreshedInstrumentCount: 1,
                carriedForwardInstrumentCount: 0,
                pricedPositionCount: 1,
                excludedCount: 0,
                inputsFingerprint: "contributors-period-test",
                revisionReason: nil
            )
        )
        try container.mainContext.save()
        return container
    }

    @MainActor
    private func recognizedText(
        in controller: UIHostingController<some View>,
        window: UIWindow
    ) throws -> String {
        controller.view.frame = window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            controller.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    func testContributorsContextResolvesLiveHistoryResultAndFallsBackWhenNil() throws {
        let fallbackTotal = try XCTUnwrap(Money(rounding: 8.99))
        let oneMonthTotal = try XCTUnwrap(Money(rounding: 42.50))
        let fallback = PortfolioContributorContext(
            id: "fallback-1d",
            title: "Contributors · 1D",
            total: fallbackTotal,
            contributions: ["a": fallbackTotal],
            movementDetails: [:],
            hasEligibleMarketMovement: true,
            coverageDescription: "Fallback coverage"
        )

        let resolvedNil = PortfolioContributorContext.resolve(
            historyResult: nil,
            fallback: fallback
        )
        XCTAssertEqual(resolvedNil, fallback)
        XCTAssertEqual(resolvedNil.title, "Contributors · 1D")
        XCTAssertEqual(resolvedNil.total, fallbackTotal)
        XCTAssertEqual(resolvedNil.contributions, ["a": fallbackTotal])
        XCTAssertEqual(resolvedNil.coverageDescription, "Fallback coverage")

        let detail = PortfolioContributionDetail(
            totalImpact: oneMonthTotal,
            cumulativeUnitMovement: oneMonthTotal,
            affectedQuantities: [1]
        )
        var coverage = PortfolioHistoryCoverage()
        coverage.completeDays = 28
        coverage.partialDays = 2
        coverage.unknownDays = 1
        let oneMonthResult = makeResult(
            range: .oneMonth,
            market: oneMonthTotal,
            contributions: ["b": oneMonthTotal],
            movementDetails: ["b": detail],
            hasEligibleMarketMovement: true,
            coverage: coverage
        )

        let resolvedLive = PortfolioContributorContext.resolve(
            historyResult: oneMonthResult,
            fallback: fallback
        )
        XCTAssertEqual(resolvedLive.title, "Contributors · 1M")
        XCTAssertEqual(resolvedLive.total, oneMonthTotal)
        XCTAssertEqual(resolvedLive.contributions, ["b": oneMonthTotal])
        XCTAssertEqual(resolvedLive.movementDetails, ["b": detail])
        XCTAssertTrue(resolvedLive.hasEligibleMarketMovement)
        XCTAssertEqual(
            resolvedLive.coverageDescription,
            PortfolioContributorContext.coverageDescription(for: coverage)
        )
    }

    @MainActor
    func testContributorsContextStaysMatchedToCompletedPeriodWhileNewRangeComputes() async throws {
        let previousRange = UserDefaults.standard.object(forKey: "portfolioHistoryRange")
        defer { UserDefaults.standard.set(previousRange, forKey: "portfolioHistoryRange") }

        let oneDayTotal = try XCTUnwrap(Money(rounding: 8.99))
        let oneMonthTotal = try XCTUnwrap(Money(rounding: 42.50))
        let container = try makeContainer()
        let probe = ContributorsPeriodProbe()
        let history = PortfolioHistoryStore { _, range in
            await probe.waitIfNeeded()
            let market = range == .oneDay ? oneDayTotal : oneMonthTotal
            return self.makeResult(
                range: range,
                market: market,
                contributions: ["card": market]
            )
        }
        history.range = .oneDay
        let fallback = PortfolioContributorContext(
            id: "fallback",
            title: "Fallback",
            total: .zero,
            contributions: [:],
            movementDetails: [:],
            hasEligibleMarketMovement: false,
            coverageDescription: nil
        )
        let summary = PortfolioSummary(currentValue: Money(tenThousandths: 1_000_000), isAuthoritative: true)
        history.recompute(
            context: container.mainContext,
            summary: summary,
            factors: .init(),
            contributions: .init(),
            now: Date(timeIntervalSince1970: 1_700_086_400)
        )
        await history.waitForPendingComputation()

        XCTAssertEqual(history.displayedRange, .oneDay)
        let initialContext = PortfolioContributorContext.resolve(
            historyResult: history.result,
            fallback: fallback
        )
        XCTAssertEqual(initialContext.title, "Contributors · 1D")
        XCTAssertEqual(initialContext.total, oneDayTotal)

        await probe.pauseNextCalculation()
        history.range = .oneMonth
        await probe.waitUntilPaused()

        XCTAssertEqual(history.range, .oneMonth)
        XCTAssertEqual(history.displayedRange, .oneDay)
        let midFlightContext = PortfolioContributorContext.resolve(
            historyResult: history.result,
            fallback: fallback
        )
        XCTAssertEqual(midFlightContext.title, "Contributors · 1D")
        XCTAssertEqual(midFlightContext.total, oneDayTotal)

        await probe.release()
        await history.waitForPendingComputation()

        XCTAssertEqual(history.displayedRange, .oneMonth)
        let completedContext = PortfolioContributorContext.resolve(
            historyResult: history.result,
            fallback: fallback
        )
        XCTAssertEqual(completedContext.title, "Contributors · 1M")
        XCTAssertEqual(completedContext.total, oneMonthTotal)
    }

    @MainActor
    func testContributorsViewDisplaysPeriodPickerAndUpdatesWhenRangeChanges() async throws {
        let previousRange = UserDefaults.standard.object(forKey: "portfolioHistoryRange")
        defer { UserDefaults.standard.set(previousRange, forKey: "portfolioHistoryRange") }

        let oneDayTotal = try XCTUnwrap(Money(rounding: 8.99))
        let oneMonthTotal = try XCTUnwrap(Money(rounding: 42.00))
        let container = try makeContainer()
        let history = PortfolioHistoryStore { _, range in
            let market = range == .oneDay ? oneDayTotal : oneMonthTotal
            return self.makeResult(
                range: range,
                market: market,
                contributions: ["former-card": market]
            )
        }
        history.range = .oneDay
        let summary = PortfolioSummary(currentValue: Money(tenThousandths: 1_000_000), isAuthoritative: true)
        history.recompute(
            context: container.mainContext,
            summary: summary,
            factors: .init(),
            contributions: .init(),
            now: Date(timeIntervalSince1970: 1_700_086_400)
        )
        await history.waitForPendingComputation()

        let fallback = PortfolioContributorContext.historical(from: try XCTUnwrap(history.result))
        let screen = NavigationStack {
            PortfolioContributorsView(
                fallbackContext: fallback,
                holdings: [],
                history: history,
                onRemoved: { _ in }
            )
        }
        .modelContainer(container)

        let controller = UIHostingController(rootView: screen)
        let window = UIWindow(frame: CGRect(origin: .zero, size: CGSize(width: 430, height: 932)))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let oneDayText = try recognizedText(in: controller, window: window)
        for token in ["Contributors", "ALL", "8.99"] {
            XCTAssertTrue(oneDayText.contains(token), "Expected '\(token)' in: \(oneDayText)")
        }

        history.range = .oneMonth
        await history.waitForPendingComputation()

        let oneMonthText = try recognizedText(in: controller, window: window)
        XCTAssertTrue(oneMonthText.contains("42.00"), "Expected '42.00' in: \(oneMonthText)")
        XCTAssertTrue(oneMonthText.contains("1M"), "Expected '1M' in: \(oneMonthText)")
        XCTAssertFalse(oneMonthText.contains("8.99"), "Expected stale '8.99' to be replaced in: \(oneMonthText)")
    }
}
