import SwiftData
import XCTest
@testable import TradingCardScanner

/// The daily TCGCSV feed: a 36-hour freshness window for that source only,
/// and a confirmed unchanged publication counting as a successful check
/// without refreshing the capture or writing a price observation.
@MainActor
final class DailyMarketFeedFreshnessTests: XCTestCase {
    private let hour: TimeInterval = 3_600
    private let printingID = "op01-001"

    private func makeContext() throws -> (ModelContainer, ModelContext) {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                                           configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        return (container, container.mainContext)
    }

    private func quote(_ amount: Double, capturedAt: Date, retained: Bool? = nil) -> PriceLookup {
        .price(NormalizedPrice(unitMarketPriceUSD: amount, currencyCode: "USD", source: .tcgCSV,
                               sourceVariantID: "tcgplayer:1:normal", sourceUpdatedAt: nil,
                               fetchedAt: capturedAt, retainedAfterRefreshFailure: retained))
    }

    private var key: String { PriceRecord.key(game: .onePiece, printingID: printingID, variantID: "normal") }

    private func record(_ context: ModelContext) throws -> PriceRecord {
        try XCTUnwrap(PriceStore(context: context).record(forKey: key))
    }

    private func checkDays(_ context: ModelContext) throws -> [PriceCheckDay] {
        let key = key
        return try context.fetch(FetchDescriptor<PriceCheckDay>(predicate: #Predicate { $0.instrumentKey == key }))
    }

    private func observationCount(_ context: ModelContext) throws -> Int {
        let key = key
        return try context.fetchCount(FetchDescriptor<PriceObservation>(predicate: #Predicate { $0.instrumentKey == key }))
    }

    // MARK: Freshness policy

    func testDailyMarketFeedIsCurrentFor36HoursAndOtherSourcesFor24() {
        let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
        let at25 = now.addingTimeInterval(-25 * hour)
        let at37 = now.addingTimeInterval(-37 * hour)
        XCTAssertEqual(PriceDisplay.freshness(asOf: at25, source: .tcgCSV, now: now), .current)
        XCTAssertEqual(PriceDisplay.freshness(asOf: at37, source: .tcgCSV, now: now), .stale(days: 1))
        XCTAssertEqual(PriceDisplay.freshness(asOf: at25, source: .scryfall, now: now), .stale(days: 1))
        XCTAssertEqual(PriceDisplay.freshness(asOf: at25, source: .justTCG, now: now), .stale(days: 1))
        XCTAssertEqual(PriceDisplay.freshness(asOf: at25, now: now), .stale(days: 1), "No source keeps 24 h")
        XCTAssertEqual(PriceDisplay.freshness(asOf: now.addingTimeInterval(-31 * 24 * hour), source: .tcgCSV, now: now),
                       .historical, "Historical stays at 30 days for every source")
    }

    func testPriceDisplayAvailabilityUsesItsOwnSource() {
        let now = Date.now
        var display = PriceDisplay()
        display.amount = 1.25
        display.fetchedAt = now.addingTimeInterval(-30 * hour)
        display.lastCheckedAt = now
        display.source = .tcgCSV
        XCTAssertEqual(display.availability(now: now), .current)
        display.source = .scryfall
        XCTAssertEqual(display.availability(now: now), .stale)
    }

    func testNormalizedPriceAndSortHintUseTheCaptureWindow() throws {
        let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
        let captured = now.addingTimeInterval(-36 * hour)
        let price = try XCTUnwrap(quote(1.25, capturedAt: captured).usablePrice)
        let hint = SortPriceHint(price: 1.25, checkedAt: captured, source: .tcgCSV)

        XCTAssertFalse(price.isStale(now: now))
        XCTAssertTrue(hint.isFresh(now: now))
        XCTAssertTrue(price.isStale(now: now.addingTimeInterval(1)))
        XCTAssertFalse(hint.isFresh(now: now.addingTimeInterval(1)))
        XCTAssertFalse(SortPriceHint(price: 1.25, checkedAt: captured, source: .scryfall).isFresh(now: now))
    }

    func testCurrentCaptureFromTwoCalendarDaysAgoUsesItsDate() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let captured = try XCTUnwrap(calendar.date(from: .init(year: 2026, month: 12, day: 7, hour: 20)))
        let now = captured.addingTimeInterval(35 * hour)

        XCTAssertEqual(PriceDisplay.datedFreshnessLabel(asOf: captured, source: .tcgCSV, now: now, calendar: calendar),
                       "Updated \(captured.formatted(date: .abbreviated, time: .omitted))")
    }

    /// A few old prices on cheap cards must not qualify the whole total; a
    /// stale share that moves the number must.
    func testPortfolioBannerWeighsStalenessByValue() {
        let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
        func summary(_ holdings: [(hoursOld: Double, dollars: Double)]) -> PortfolioSummary {
            var summary = PortfolioSummary()
            summary.priceAges = holdings.map {
                let asOf = now.addingTimeInterval(-$0.hoursOld * hour)
                return PortfolioPriceAge(asOf: asOf, staleDeadline: asOf.addingTimeInterval(PriceDisplay.staleAfter),
                                         value: Money(rounding: $0.dollars)!)
            }
            summary.oldestPriceAsOf = summary.priceAges.map(\.asOf).min()
            summary.priceStaleDeadline = summary.priceAges.map(\.staleDeadline).min()
            return summary
        }
        // $3 of a $5,000 total is two days old: the total is current.
        XCTAssertEqual(summary([(2, 4_997), (48, 3)]).priceFreshness(now: now), .current)
        // $1,000 of it is: one fifth of the total rests on old prices.
        XCTAssertEqual(summary([(2, 4_000), (48, 1_000)]).priceFreshness(now: now), .stale(days: 2))
        // A 40-day-old cheap card alone is not a historical total either.
        XCTAssertEqual(summary([(2, 4_997), (40 * 24, 3)]).priceFreshness(now: now), .current)
        XCTAssertEqual(summary([(40 * 24, 5_000)]).priceFreshness(now: now), .historical)
    }

    func testPortfolioBannerJudgesEachHoldingByItsOwnSource() {
        let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
        func summary(_ quotes: [(Date, PriceSource)]) -> PortfolioSummary {
            var summary = PortfolioSummary()
            summary.oldestPriceAsOf = quotes.map(\.0).min()
            summary.priceStaleDeadline = quotes.map { $0.0.addingTimeInterval(PriceDisplay.staleAfter(for: $0.1)) }.min()
            return summary
        }
        // Yesterday's TCGCSV capture, 30 h old, next to a fresh Scryfall price.
        XCTAssertEqual(summary([(now.addingTimeInterval(-30 * hour), .tcgCSV),
                                (now.addingTimeInterval(-2 * hour), .scryfall)]).priceFreshness(now: now), .current)
        // A newer but out-of-window Scryfall price is stale even though the
        // older TCGCSV price is still inside its window.
        XCTAssertEqual(summary([(now.addingTimeInterval(-30 * hour), .tcgCSV),
                                (now.addingTimeInterval(-25 * hour), .scryfall)]).priceFreshness(now: now), .stale(days: 1))
        // A prolonged mirror outage: the TCGCSV capture passes 36 h.
        XCTAssertEqual(summary([(now.addingTimeInterval(-40 * hour), .tcgCSV)]).priceFreshness(now: now), .stale(days: 1))
        XCTAssertEqual(summary([(now.addingTimeInterval(-31 * 24 * hour), .tcgCSV)]).priceFreshness(now: now), .historical)
        XCTAssertNil(PortfolioSummary().priceFreshness(now: now))
    }

    // MARK: Unchanged-publication coverage

    func testConfirmedUnchangedPublicationCountsAsCheckedWithoutNewObservation() throws {
        let (container, context) = try makeContext(); _ = container
        let store = PriceStore(context: context)
        let captured = Date.now.addingTimeInterval(-26 * hour)
        XCTAssertTrue(store.store(quote(1.50, capturedAt: captured), game: .onePiece, printingID: printingID,
                                  variantID: "normal", at: captured, refreshCheckedAt: captured))
        let observationsBefore = try observationCount(context)
        let daysBefore = try checkDays(context).count

        let checkedAt = Date.now
        XCTAssertTrue(store.store(quote(1.50, capturedAt: captured), game: .onePiece, printingID: printingID,
                                  variantID: "normal", at: checkedAt, refreshCheckedAt: checkedAt))

        let record = try record(context)
        XCTAssertEqual(record.fetchedAt, captured, "The capture time is never advanced")
        XCTAssertEqual(record.lastSuccessfulCheckAt, checkedAt)
        XCTAssertEqual(record.lastCheckedAt, checkedAt)
        XCTAssertEqual(try observationCount(context), observationsBefore, "No price observation is manufactured")
        let days = try checkDays(context)
        XCTAssertEqual(days.count, daysBefore + 1)
        let today = PortfolioCalendar.day(containing: checkedAt, in: .current)
        XCTAssertEqual(days.filter { $0.portfolioDay == today }.count, 1)
        // Checked today, but the data is still as old as its capture.
        XCTAssertEqual(PriceDisplay.freshness(asOf: captured, source: .tcgCSV, now: checkedAt), .current)
        XCTAssertEqual(PriceDisplay.freshness(asOf: captured, source: .tcgCSV,
                                              now: checkedAt.addingTimeInterval(11 * hour)), .stale(days: 1))

        // Confirming again the same day neither duplicates the day nor adds observations.
        let later = checkedAt.addingTimeInterval(60)
        XCTAssertTrue(store.store(quote(1.50, capturedAt: captured), game: .onePiece, printingID: printingID,
                                  variantID: "normal", at: later, refreshCheckedAt: later))
        XCTAssertEqual(try checkDays(context).filter { $0.portfolioDay == today }.count, 1)
        XCTAssertEqual(try observationCount(context), observationsBefore)
    }

    func testQuoteRetainedAfterFailedRefreshIsNotASuccessfulCheck() throws {
        let (container, context) = try makeContext(); _ = container
        let store = PriceStore(context: context)
        let captured = Date.now.addingTimeInterval(-26 * hour)
        XCTAssertTrue(store.store(quote(1.50, capturedAt: captured), game: .onePiece, printingID: printingID,
                                  variantID: "normal", at: captured, refreshCheckedAt: captured))
        let daysBefore = try checkDays(context).count
        let checkedAt = Date.now
        _ = store.store(quote(1.50, capturedAt: captured, retained: true), game: .onePiece, printingID: printingID,
                        variantID: "normal", at: checkedAt, refreshCheckedAt: checkedAt)
        let record = try record(context)
        XCTAssertNotEqual(record.lastSuccessfulCheckAt, checkedAt)
        XCTAssertEqual(try checkDays(context).count, daysBefore)
    }

    func testRecordWithPriorFailureIsNotCountedByAConfirmation() throws {
        let (container, context) = try makeContext(); _ = container
        let store = PriceStore(context: context)
        let captured = Date.now.addingTimeInterval(-26 * hour)
        XCTAssertTrue(store.store(quote(1.50, capturedAt: captured), game: .onePiece, printingID: printingID,
                                  variantID: "normal", at: captured, refreshCheckedAt: captured))
        try record(context).recordFailure(at: Date.now.addingTimeInterval(-hour))
        let daysBefore = try checkDays(context).count
        let checkedAt = Date.now
        _ = store.store(quote(1.50, capturedAt: captured), game: .onePiece, printingID: printingID,
                        variantID: "normal", at: checkedAt, refreshCheckedAt: checkedAt)
        XCTAssertEqual(try checkDays(context).count, daysBefore)
    }

    func testNewerPublicationStillRecordsANewObservation() throws {
        let (container, context) = try makeContext(); _ = container
        let store = PriceStore(context: context)
        let captured = Date.now.addingTimeInterval(-26 * hour)
        XCTAssertTrue(store.store(quote(1.50, capturedAt: captured), game: .onePiece, printingID: printingID,
                                  variantID: "normal", at: captured, refreshCheckedAt: captured))
        let observationsBefore = try observationCount(context)
        let newCapture = Date.now
        XCTAssertTrue(store.store(quote(1.75, capturedAt: newCapture), game: .onePiece, printingID: printingID,
                                  variantID: "normal", at: newCapture, refreshCheckedAt: newCapture))
        let record = try record(context)
        XCTAssertEqual(record.fetchedAt, newCapture)
        XCTAssertEqual(record.unitMarketPriceUSD, 1.75)
        XCTAssertEqual(try observationCount(context), observationsBefore + 1, "A movement is still an observation")
    }
}
