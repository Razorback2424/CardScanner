import XCTest
@testable import TradingCardScanner

/// Step 1 of the proactive offline caching plan: one place for price states,
/// and group eviction that protects groups in real use from speculative ones.
final class PriceAvailabilityStateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    func testNeverCheckedIsUnchecked() {
        XCTAssertEqual(PriceDisplay().availability(now: now), .unchecked)
        XCTAssertEqual(PriceDisplay().state(now: now), .unknown)
    }

    func testFailedCheckWithoutAPriceIsStillUnchecked() {
        let display = PriceDisplay(lastCheckedAt: now, refreshFailed: true)
        XCTAssertEqual(display.availability(now: now), .unchecked)
        XCTAssertEqual(display.state(now: now), .unknown)
    }

    func testCompletedCheckWithoutAPriceIsConfirmedUnavailable() {
        let display = PriceDisplay(lastCheckedAt: now)
        XCTAssertEqual(display.availability(now: now), .confirmedUnavailable)
        XCTAssertEqual(display.state(now: now), .unavailable)
    }

    func testAgeComesFromTheProviderCaptureNotTheLatestCheck() {
        func display(capturedDaysAgo days: Double) -> PriceDisplay {
            PriceDisplay(amount: 1.25, source: .tcgCSV, sourceUpdatedAt: now.addingTimeInterval(-days * day),
                         fetchedAt: now, lastCheckedAt: now)
        }
        XCTAssertEqual(display(capturedDaysAgo: 0.5).availability(now: now), .current)
        XCTAssertEqual(display(capturedDaysAgo: 2).availability(now: now), .stale)
        XCTAssertEqual(display(capturedDaysAgo: 31).availability(now: now), .historical)
        // The coarser state keeps its existing meaning.
        XCTAssertEqual(display(capturedDaysAgo: 0.5).state(now: now), .current)
        XCTAssertEqual(display(capturedDaysAgo: 2).state(now: now), .stale)
        XCTAssertEqual(display(capturedDaysAgo: 31).state(now: now), .stale)
    }

    func testSavedQuoteDisprovedByItsSourceIsConfirmedUnavailable() {
        let quote = ReferenceQuote(key: "fixture", game: .onePiece, printingID: "OP01-001", variantID: "normal")
        quote.amount = 3
        quote.sourceRaw = PriceSource.tcgCSV.rawValue
        quote.sourceVariantID = "tcgplayer:1:Normal"
        quote.retrievedAt = now.addingTimeInterval(-2 * day)
        XCTAssertEqual(OfflineAvailabilityReport.availability(of: quote, now: now), .stale)
        quote.lastConfirmedMissAt = now
        XCTAssertEqual(OfflineAvailabilityReport.availability(of: quote, now: now), .confirmedUnavailable)
    }

    func testSavedQuoteWithoutAPriceIsUnchecked() {
        let quote = ReferenceQuote(key: "fixture", game: .lorcana, printingID: "1-1", variantID: "normal")
        quote.lastFailureAt = now
        XCTAssertEqual(OfflineAvailabilityReport.availability(of: quote, now: now), .unchecked)
    }
}

final class PriceGroupRetentionTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PriceGroupRetentionTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func files(limit: Int = 250) -> TCGCSVSnapshotFiles {
        TCGCSVSnapshotFiles(directory: directory, legacyDirectory: nil, byteLimit: limit)
    }

    private func payload() -> Data { Data(repeating: 0x20, count: 100) }

    private func age(_ name: String, minutes: Double) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(-minutes * 60)],
            ofItemAtPath: directory.appendingPathComponent(name).path)
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
    }

    func testSpeculativeGroupsAreEvictedBeforeOlderProtectedGroups() throws {
        let store = files()
        XCTAssertTrue(store.save(payload(), as: "2-1.json"))
        try age("2-1.json", minutes: 60)
        XCTAssertTrue(store.save(payload(), as: "2-2.json", retention: .speculative))
        XCTAssertTrue(store.save(payload(), as: "2-3.json"))

        XCTAssertTrue(exists("2-1.json"), "The older protected group stays")
        XCTAssertFalse(exists("2-2.json"), "The speculative group goes first")
        XCTAssertTrue(exists("2-3.json"))
    }

    func testSpeculativeWriteNeverEvictsAProtectedGroup() throws {
        let store = files()
        XCTAssertTrue(store.save(payload(), as: "68-1.json"))
        XCTAssertTrue(store.save(payload(), as: "68-2.json"))

        XCTAssertFalse(store.save(payload(), as: "68-3.json", retention: .speculative))
        XCTAssertTrue(exists("68-1.json"))
        XCTAssertTrue(exists("68-2.json"))
        XCTAssertFalse(exists("68-3.json"), "The speculative group gives way instead")
    }

    func testSpeculativeWriteDoesNotEvictOtherSpeculativeGroups() throws {
        let store = files()
        XCTAssertTrue(store.save(payload(), as: "2-1.json", retention: .speculative))
        XCTAssertTrue(store.save(payload(), as: "2-2.json", retention: .speculative))

        XCTAssertFalse(store.save(payload(), as: "2-3.json", retention: .speculative))
        XCTAssertTrue(exists("2-1.json"))
        XCTAssertTrue(exists("2-2.json"))
        XCTAssertFalse(exists("2-3.json"))
    }

    func testSpeculativeRefreshOfAGroupInUseThatNoLongerFitsLeavesEverythingInPlace() throws {
        let store = files()
        XCTAssertTrue(store.save(payload(), as: "68-1.json"))
        XCTAssertTrue(store.save(payload(), as: "68-2.json"))
        let grown = Data(repeating: 0x21, count: 200)

        XCTAssertFalse(store.save(grown, as: "68-1.json", retention: .speculative))
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("68-1.json")), payload(),
                       "The group in use keeps its current contents")
        XCTAssertEqual(store.retention(of: "68-1.json"), .protected)
        XCTAssertTrue(exists("68-2.json"), "No other group in use is displaced")
    }

    func testProtectedWriteStillEvictsTheLeastRecentlyUsedProtectedGroup() throws {
        let store = files()
        XCTAssertTrue(store.save(payload(), as: "71-1.json"))
        try age("71-1.json", minutes: 60)
        XCTAssertTrue(store.save(payload(), as: "71-2.json"))
        XCTAssertTrue(store.save(payload(), as: "71-3.json"))

        XCTAssertFalse(exists("71-1.json"))
        XCTAssertTrue(exists("71-2.json"))
        XCTAssertTrue(exists("71-3.json"))
    }

    func testOrdinaryReadProtectsASpeculativeGroup() throws {
        let store = files(limit: .max)
        XCTAssertTrue(store.save(payload(), as: "3-1.json", retention: .speculative))
        XCTAssertEqual(store.retention(of: "3-1.json"), .speculative)

        store.touch("3-1.json")
        XCTAssertEqual(store.retention(of: "3-1.json"), .protected)
    }

    func testSpeculativeRefreshKeepsAGroupAlreadyInUseProtected() throws {
        let store = files(limit: .max)
        XCTAssertTrue(store.save(payload(), as: "2-9.json"))
        XCTAssertTrue(store.save(payload(), as: "2-9.json", retention: .speculative))
        XCTAssertEqual(store.retention(of: "2-9.json"), .protected)

        XCTAssertTrue(store.save(payload(), as: "2-10.json", retention: .speculative))
        XCTAssertTrue(store.save(payload(), as: "2-10.json", retention: .speculative))
        XCTAssertEqual(store.retention(of: "2-10.json"), .speculative)
    }

    func testUsageReportsSpeculativeGroupsSeparatelyWithoutCopies() throws {
        let store = files(limit: .max)
        XCTAssertTrue(store.save(payload(), as: "2-1.json"))
        XCTAssertTrue(store.save(payload(), as: "2-2.json", retention: .speculative))

        XCTAssertEqual(store.usage(), .init(groupCount: 2, byteCount: 200,
                                            speculativeGroupCount: 1, speculativeByteCount: 100))
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(Set(names), ["2-1.json", "2-2.json"], "Retention is stored on the group file itself")
    }
}
