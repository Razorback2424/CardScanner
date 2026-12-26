import SwiftData
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import TradingCardScanner

private actor FinishCorrectionRenderCatalog: BrowseCatalogProviding {
    let card: IdentifiedCard
    let fails: Bool
    let didLoad: XCTestExpectation

    init(card: IdentifiedCard, fails: Bool, didLoad: XCTestExpectation) {
        self.card = card; self.fails = fails; self.didLoad = didLoad
    }

    func sets(for game: CardGame) async throws -> [CatalogSet] { [] }
    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [], nextCursor: nil)
    }
    func searchCards(named query: String, game: CardGame, setIDs: Set<CatalogSetID>,
                     cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [], nextCursor: nil)
    }
    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails {
        defer { didLoad.fulfill() }
        if fails { throw URLError(.notConnectedToInternet) }
        let set = CatalogSet(catalogID: summary.setID, name: card.setName, code: card.setCode,
            logoURL: nil, symbolURL: nil, cardCount: 193, releaseDate: nil, sortRank: 0)
        return CatalogCardDetails(card: card, set: set)
    }
    nonisolated func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]> {
        AsyncStream { $0.finish() }
    }
}

@MainActor
final class DetailDeletionRenderTests: XCTestCase {
    func testFinishEditorRendersRetainedLegacyValueAndLoadFailureAtAccessibleSizes() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let card = IdentifiedCard.pokemon(try JSONDecoder().decode(TCGdexCard.self, from: Data(#"""
            {"id":"sv02-007","localId":"007","name":"Tropius",
             "set":{"id":"sv02","name":"Paldea Evolved","cardCount":{"total":279,"official":193}},
             "variants":{"normal":true,"holo":false,"reverse":true,"firstEdition":false}}
            """#.utf8)), setCode: "PAL")
        let mutation = try CollectionStore(context: container.mainContext).add(card,
            resolved: .init(variant: .masterBall, resolution: .userConfirmed))
        let activity = try XCTUnwrap(container.mainContext.fetch(FetchDescriptor<CollectionActivity>())
            .first { $0.id == mutation.activityID })
        for fails in [false, true] {
            for size in [DynamicTypeSize.large, .accessibility5] {
                let loaded = expectation(description: "Exact finish load \(fails) \(size)")
                let catalog = FinishCorrectionRenderCatalog(card: card, fails: fails, didLoad: loaded)
                let controller = UIHostingController(rootView: NavigationStack {
                    CollectionActivityEditor(activity: activity, catalog: catalog)
                }.modelContainer(container)
                    .environment(\.cardGameRuntimes, nil).environment(\.dynamicTypeSize, size)
                    .preferredColorScheme(.dark))
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
                window.rootViewController = controller
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil }
                await fulfillment(of: [loaded], timeout: 5)
                await Task.yield()
                controller.view.frame = window.bounds
                controller.view.setNeedsLayout()
                controller.view.layoutIfNeeded()
                var form: UICollectionView?
                for _ in 0..<100 {
                    controller.view.layoutIfNeeded()
                    var pendingViews = [controller.view!]
                    while let view = pendingViews.popLast() {
                        if let collection = view as? UICollectionView { form = collection; break }
                        pendingViews.append(contentsOf: view.subviews)
                    }
                    if let form, form.numberOfSections >= 2 { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                let collection = try XCTUnwrap(form)
                let section = collection.numberOfSections - 1
                if section >= 0, collection.numberOfItems(inSection: section) > 0 {
                    collection.scrollToItem(at: IndexPath(item: 0, section: section), at: .top, animated: false)
                }
                controller.view.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    controller.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                XCTAssertTrue(text.localizedCaseInsensitiveContains("Master Ball"), text)
                if fails {
                    XCTAssertTrue(text.localizedCaseInsensitiveContains("Retry"), text)
                    XCTAssertTrue(text.localizedCaseInsensitiveContains("finishes"), text)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "finish-editor-\(fails ? "failed" : "loaded")-\(size)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    /// Owned partway through the range: the chart marks the day the card was
    /// added and the holder's own result sits in its own row. Not owned: the
    /// same market line with no ownership UI at all.
    func testMarketMovementAndOwnershipRenderSeparately() throws {
        let now = Date.now
        let day: TimeInterval = 86_400
        let points = (0..<30).map { index in
            JustTCGHistoryPoint(p: 524.17 + Double(index) * 1.6 + sin(Double(index) / 2) * 4,
                                t: now.addingTimeInterval(Double(index - 30) * day).timeIntervalSince1970)
        }
        let quote = PriceDisplay(amount: 572.27, source: .tcgplayer, sourceUpdatedAt: now, fetchedAt: now,
                                 lastCheckedAt: now)
        let model = PriceHistoryChartModel.market(points: points, range: .oneMonth, currentPrice: quote, now: now)
        let addedAt = now.addingTimeInterval(-12 * day)
        let impact = PortfolioContributionDetail(totalImpact: try XCTUnwrap(Money(rounding: 21.40)),
            cumulativeUnitMovement: try XCTUnwrap(Money(rounding: 21.40)), affectedQuantities: [1])
        XCTAssertEqual(model.ownershipMarkerDate(for: addedAt), addedAt)
        XCTAssertNil(model.ownershipMarkerDate(for: now), "A card added today has no owned stretch to mark.")
        XCTAssertNil(model.ownershipMarkerDate(for: now.addingTimeInterval(-60 * day)),
                     "Ownership before the range covers the whole line.")

        for owned in [true, false] {
            let state: PortfolioCardMovementState = .recorded(impact)
            let content = VStack(alignment: .leading, spacing: 16) {
                CardDetailMarketChange(model: model, range: .oneMonth)
                MarketHistoryChartContent(model: model, hasHistory: true, isLoading: false, error: nil,
                    direction: model.direction, range: .constant(.oneMonth), selection: PriceHistorySelection(),
                    ownership: owned ? PriceHistoryOwnership(since: addedAt, tint: state.ownedTint) : nil,
                    retry: {})
                if owned {
                    CardDetailPortfolioImpactView(state: state, range: .oneMonth,
                                                  ownedSince: model.ownershipMarkerDate(for: addedAt))
                }
            }
            .padding(16).frame(width: 390).background(Color.black)
            .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            XCTAssertTrue(text.localizedCaseInsensitiveContains("past month"), text)
            XCTAssertEqual(text.localizedCaseInsensitiveContains("Added"), owned, text)
            XCTAssertEqual(text.localizedCaseInsensitiveContains("Your copy"), owned, text)
            XCTAssertEqual(text.contains("21.40"), owned, text)
            XCTAssertFalse(text.contains("$0.00"), text)
            let attachment = XCTAttachment(image: image)
            attachment.name = owned ? "market-vs-ownership-owned" : "market-vs-ownership-not-owned"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testPortfolioImpactRemainsVisibleAboveFlatOrUnavailableMarketHistory() throws {
        let now = Date.now
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        let quote = PriceDisplay(amount: 1.65, source: .scryfall, fetchedAt: now)
        let impact = PortfolioContributionDetail(totalImpact: try XCTUnwrap(Money(rounding: 0.49)),
            cumulativeUnitMovement: try XCTUnwrap(Money(rounding: 0.49)), affectedQuantities: [1])
        for hasHistory in [true, false] {
            let model = PriceHistoryChartModel.market(
                points: hasHistory ? [.init(p: 1.65, t: yesterday.timeIntervalSince1970)] : [],
                range: .oneDay, currentPrice: quote, now: now)
            for size in [DynamicTypeSize.large, .accessibility5] {
                let content = VStack(spacing: 16) {
                    CardDetailPortfolioImpactView(state: .recorded(impact), range: .oneDay)
                    MarketHistoryChartContent(model: model, hasHistory: hasHistory, isLoading: false,
                        error: nil, direction: model.direction, range: .constant(.oneDay),
                        selection: PriceHistorySelection(), retry: {})
                }
                .padding(16).frame(width: 350).background(Color.black)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                XCTAssertTrue(text.localizedCaseInsensitiveContains("Your copy"), text)
                XCTAssertTrue(text.localizedCaseInsensitiveContains("past day"), text)
                XCTAssertTrue(text.contains("0.49"), text)
                XCTAssertFalse(text.localizedCaseInsensitiveContains("No net movement"), text)
                let attachment = XCTAttachment(image: image)
                attachment.name = "portfolio-impact-\(hasHistory ? "flat-history" : "unavailable-history")-\(size)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testMissingFinishPriceRemainsReadableOnNarrowAndAccessibleTiles() throws {
        let row = CollectionRow(id: "missing-price-tropius", game: .pokemon, name: "Tropius",
            setCode: "PAL", setName: "Paldea Evolved", setReleaseOrder: 1, cardNumber: "007",
            variantID: PhysicalVariant.normal.id, variantLabel: PhysicalVariant.normal.label,
            quantity: 2, dateAdded: .now, price: .unknown)
        for (size, width) in [(DynamicTypeSize.large, CGFloat(165)), (.accessibility5, CGFloat(350))] {
            let content = CollectionCardTile(row: row, unpricedReason: .noExactVariantPrice,
                artworkReason: nil).padding(12).frame(width: width + 24)
                .background(Color.black).environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            // Vision can interleave the adjacent quantity between wrapped lines.
            XCTAssertTrue(text.localizedCaseInsensitiveContains("No price for"), text)
            XCTAssertTrue(text.localizedCaseInsensitiveContains("this finish"), text)
            let attachment = XCTAttachment(image: image)
            attachment.name = "missing-price-tile-\(size)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testCurrentQuoteDoesNotRenderADuplicatePriceOrOnePointChart() throws {
        let now = Date.now
        let quote = PriceDisplay(amount: 651.85, source: .tcgplayer, fetchedAt: now)
        let model = PriceHistoryChartModel.market(points: [], range: .oneWeek, currentPrice: quote, now: now)
        for size in [DynamicTypeSize.large, .accessibility5] {
            let content = MarketHistoryChartContent(model: model, hasHistory: false, isLoading: false,
                error: nil, direction: .flat, range: .constant(.oneWeek), selection: PriceHistorySelection(), retry: {})
                .padding(16).frame(width: 350).background(Color.black)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            XCTAssertTrue(text.localizedCaseInsensitiveContains("Price history"), text)
            XCTAssertFalse(text.contains("651.85"), "Today's quote already has its own price block: \(text)")
            let attachment = XCTAttachment(image: image)
            attachment.name = "current-only-history-\(size)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testMarketplaceLinkLabelsRemainReadableAtAccessibleSizes() throws {
        let exact = TCGplayerLinkBuilder.Destination(url: try XCTUnwrap(URL(string: "https://www.tcgplayer.com/product/641615")),
            isExactProduct: true)
        for destination in [exact] {
            let content = CardDetailMarketplaceButton(destination: destination)
                .padding(20).background(Color.black).environment(\.dynamicTypeSize, .accessibility3)
            let renderer = ImageRenderer(content: content.frame(width: 320))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertGreaterThanOrEqual(image.size.height, 90)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            XCTAssertTrue(text.localizedCaseInsensitiveContains("TCGplayer"), text)
            XCTAssertTrue(text.localizedCaseInsensitiveContains("View on"), text)
            let attachment = XCTAttachment(image: image)
            attachment.name = "tcgplayer-exact-accessibility3"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testScanResultsWithoutArtworkRenderAnUnavailableStateAtAccessibleTextSizes() throws {
        let card = try IdentifiedCard(game: .magic, physicalPrintingID: "missing-artwork-fixture",
            canonicalCardID: "missing-artwork-fixture", language: "en", name: "Artwork Fixture",
            setName: "Fixture Set", setCode: "TST", cardNumber: "1", printedIdentifier: "TST 1",
            variantEvidence: .init(game: .magic, setID: "fixture", cardNumber: "1", catalogVariants: [.nonfoil]))
        let subject = ScanSubject(identifier: try .init(game: .magic, namespace: "fixture", fields: [],
            displayIdentifier: "TST 1", suppressionIdentity: "fixture"))
        let variant = ResolvedVariant(variant: .nonfoil, resolution: .userConfirmed)
        let quote = PriceLookup.price(.init(unitMarketPriceUSD: 1, currencyCode: "USD", source: .scryfall,
            sourceVariantID: "usd", sourceUpdatedAt: nil, fetchedAt: .now))
        let scan = RecentScan(subject: subject, card: card, resolved: variant, options: [.nonfoil],
            mutation: .init(collectionKey: card.collectionKey(variant: .nonfoil), activityID: nil,
                didInsert: false), price: quote)
        let result = PriceCheckResult(resolvedScan: .init(
            request: .init(subject: subject, purpose: .priceCheck, generation: 0), card: card,
            resolved: variant, pokemonPrintRun: nil, options: [.nonfoil]),
            quote: quote, checkedAt: .now, quoteState: .current, shouldAutoRefresh: false)
        let model = ScannerViewModel()
        let screens = [
            AnyView(PriceCheckResultView(initialResult: result).environmentObject(model)),
            AnyView(ScanReviewSheet(scan: scan, onCorrect: { _ in .saved }, onDelete: { true })
                .environmentObject(model))
        ]
        for (index, screen) in screens.enumerated() {
            for size in [DynamicTypeSize.large, .accessibility3] {
                let controller = UIHostingController(rootView: screen.environment(\.dynamicTypeSize, size))
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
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
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: " ").lowercased()
                XCTAssertTrue(text.contains("image unavailable"), "Missing artwork must finish loading: \(text)")
                let attachment = XCTAttachment(image: image)
                attachment.name = "missing-artwork-\(index)-\(size)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testHistoryLoadingAndFailuresKeepSavedDataAndDistinguishEmptyPeriods() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let points = [JustTCGHistoryPoint(p: 20, t: now.addingTimeInterval(-30 * 86_400).timeIntervalSince1970)]
        let all = PriceHistoryChartModel.market(points: points, range: .all, now: now)
        let week = PriceHistoryChartModel.market(points: points, range: .oneWeek, now: now)
        let empty = PriceHistoryChartModel.market(points: [], range: .oneWeek, now: now)

        XCTAssertEqual(MarketHistoryPresentation(model: empty, hasHistory: false, isLoading: true, error: nil), .loading)
        XCTAssertEqual(MarketHistoryPresentation(model: empty, hasHistory: false, isLoading: false, error: nil), .unavailable)
        XCTAssertEqual(MarketHistoryPresentation(model: empty, hasHistory: false, isLoading: false,
            error: "missing credentials", requiresAPIKey: true), .configurationRequired)
        XCTAssertEqual(MarketHistoryPresentation(model: all, hasHistory: true, isLoading: false,
            error: nil, requiresAPIKey: true), .singlePrice, "Removing a key keeps saved history usable")
        XCTAssertEqual(MarketHistoryPresentation(model: empty, hasHistory: false, isLoading: false, error: "offline"), .failed)
        XCTAssertEqual(MarketHistoryPresentation(model: all, hasHistory: true, isLoading: true, error: nil), .singlePrice)
        XCTAssertEqual(MarketHistoryPresentation(model: all, hasHistory: true, isLoading: false, error: "offline"), .singlePrice)
        XCTAssertEqual(MarketHistoryPresentation(model: week, hasHistory: true, isLoading: true, error: nil), .outsideRange)
        XCTAssertEqual(MarketHistoryPresentation(model: week, hasHistory: true, isLoading: false, error: "offline"), .outsideRange)
        XCTAssertFalse(all.samples.isEmpty, "Switching to all history must recover the saved samples")

        var range = PortfolioHistoryRange.oneWeek
        let selection = PriceHistorySelection()
        selection.select(at: all.plotRangeStart, in: all)
        let content = MarketHistoryChartContent(model: week, hasHistory: true, isLoading: false,
            error: nil, direction: .flat,
            range: Binding(get: { range }, set: { range = $0 }), selection: selection, retry: {})
        let controller = UIHostingController(rootView: content)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 400))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.view.layoutIfNeeded()

        content.showAllHistory()
        XCTAssertEqual(range, .all, "The recovery action must select all history")
        controller.rootView = content
        for _ in 0..<40 where selection.date != nil {
            controller.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNil(selection.date, "The current quote must not retain an out-of-range scrub selection")
        XCTAssertNil(selection.sample)
        XCTAssertEqual(PriceHistoryChartModel.market(points: points, range: range, now: now).samples.count, 1)
    }

    func testLoadingHistoryUsesCompactLayoutAtStandardAndAccessibleTextSizes() {
        let model = PriceHistoryChartModel.market(points: [], range: .oneWeek)
        for size in [DynamicTypeSize.large, .accessibility3] {
            let content = MarketHistoryChartContent(model: model, hasHistory: false, isLoading: true,
                error: nil, direction: .flat, range: .constant(.oneWeek), selection: PriceHistorySelection(), retry: {})
                .environment(\.dynamicTypeSize, size)
            let controller = UIHostingController(rootView: content)
            let measured = controller.sizeThatFits(in: CGSize(width: 350, height: 1000))
            XCTAssertGreaterThanOrEqual(measured.height, 44)
            XCTAssertLessThan(measured.height, 160, "Loading should stay compact and leave ownership controls reachable")
        }
    }

    func testSharedCurrentChartPriceRenders65185WithItsOwnSourceAtAccessibleSizes() throws {
        let now = Date.now
        let price = PriceDisplay(amount: 651.85, source: .tcgplayer, sourceUpdatedAt: now, fetchedAt: now)
        let history = [JustTCGHistoryPoint(p: 635, t: now.timeIntervalSince1970)]
        let model = PriceHistoryChartModel.market(points: history, range: .oneWeek, currentPrice: price, now: now)
        for size in [DynamicTypeSize.large, .accessibility3] {
            let content = PriceHistoryChartView(model: model, currencyCode: "USD", direction: .flat,
                selection: PriceHistorySelection())
                .padding(16).frame(width: 350).background(Color.black)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            XCTAssertTrue(text.contains("651.85"), text)
            XCTAssertTrue(text.localizedCaseInsensitiveContains("TCGplayer"), text)
            XCTAssertFalse(text.contains("635"), text)
            let attachment = XCTAttachment(image: image)
            attachment.name = "shared-current-chart-price-\(size)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testHostedDenseChartLayoutAndSnapshot() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let points = (0..<1000).map { index in
            JustTCGHistoryPoint(p: Double(index % 100 + 1) / 100,
                t: now.addingTimeInterval(Double(index - 1000) * 60).timeIntervalSince1970)
        }
        let model = PriceHistoryChartModel.market(points: points, range: .all, now: now)
        var times: [Double] = []
        for _ in 0..<3 {
            let start = CACurrentMediaTime()
            let chart = PriceHistoryChartView(model: model, currencyCode: "USD", direction: .flat,
                selection: PriceHistorySelection()).frame(width: 360, height: 240)
            let controller = UIHostingController(rootView: chart)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 400))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.view.frame = window.bounds
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            let snapshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                controller.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            times.append((CACurrentMediaTime() - start) * 1000)
            XCTAssertNotNil(snapshot.cgImage)
            window.isHidden = true
            window.rootViewController = nil
        }
        print("Dense chart hosted layout/snapshot milliseconds (1000 points): \(times)")
        XCTAssertEqual(model.samples.count, 1000)
    }

    func testArtworkOverrideValueRules() {
        typealias Source = CollectionDetailArtworkSource<Text>
        XCTAssertEqual(Source.effectiveFilename(override: "new.png", legacy: "legacy.png"), "new.png")
        XCTAssertNil(Source.effectiveFilename(override: "", legacy: "legacy.png"))
        XCTAssertEqual(Source.effectiveFilename(override: nil, legacy: "legacy.png"), "legacy.png")
        XCTAssertNil(Source.effectiveFilename(override: nil, legacy: ""))
        XCTAssertNil(Source.effectiveFilename(override: nil, legacy: nil))
    }

    func testHostedArtworkQueryTracksSiblingReplacementRemovalAndKeyChanges() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        context.insert(LocalArtworkOverride(collectionKey: "a", filename: "older.png", updatedAt: Date(timeIntervalSince1970: 1)))
        context.insert(LocalArtworkOverride(collectionKey: "a", filename: "newest.png", updatedAt: Date(timeIntervalSince1970: 2)))
        context.insert(LocalArtworkOverride(collectionKey: "b", filename: "b.png"))
        try context.save()
        let state = ArtworkQueryHostState()
        var seen: String?
        let controller = UIHostingController(rootView: ArtworkQueryHost(state: state) { seen = $0 }.modelContainer(container))
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForArtwork { seen == "newest.png" }

        let sibling = ModelContext(container)
        let rows = try sibling.fetch(FetchDescriptor<LocalArtworkOverride>())
        let newest = try XCTUnwrap(rows.first { $0.filename == "newest.png" })
        newest.filename = "replacement.png"
        try sibling.save()
        try await waitForArtwork { seen == "replacement.png" }

        newest.filename = ""
        try sibling.save()
        try await waitForArtwork { seen == nil }
        for row in rows where row.collectionKey == "a" { sibling.delete(row) }
        try sibling.save()
        try await waitForArtwork { seen == "legacy.png" }
        state.legacy = "changed-legacy.png"
        try await waitForArtwork { seen == "changed-legacy.png" }
        state.key = "b"
        try await waitForArtwork { seen == "b.png" }
        state.key = "missing"
        try await waitForArtwork { seen == "changed-legacy.png" }
    }

    private func waitForArtwork(_ condition: () -> Bool) async throws {
        for _ in 0..<40 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(condition(), "The hosted query should publish the current key's newest override")
    }

    func testDestinationSurvivesPriceFilterChangeAndDisappearsOnlyAfterRemoval() throws {
        var row = CollectionRow(id: "stable", game: .pokemon, name: "Test Card", setCode: "TST",
                                setName: "Test Set", setReleaseOrder: 0, cardNumber: "1",
                                variantID: nil, variantLabel: nil, quantity: 1, dateAdded: .now,
                                price: .unknown)
        let diagnostics = CollectionRowDiagnostics(unpricedReason: .notChecked, artworkReason: .lookupPending)
        func snapshot(all: [CollectionRow], entries: [CollectionView.Snapshot.Entry]) -> CollectionView.Snapshot {
            CollectionView.Snapshot(all: all, entries: entries, collectionValue: .zero,
                                    footer: .make(visibleRows: entries.map(\.row), collectionRows: all, isNarrowed: true))
        }
        let visible = CollectionView.Snapshot.Entry(row: row, unpricedReason: .notChecked,
                                                    artworkReason: .lookupPending, isLogicalConflict: true)
        XCTAssertNotNil(CollectionView.entry(for: row.id, in: snapshot(all: [row], entries: [visible])))
        row.price = PriceDisplay(amount: 10, currencyCode: "USD")
        let hiddenByUnpricedFilter = snapshot(all: [row], entries: [])
        let entry = try XCTUnwrap(CollectionView.entry(for: row.id, in: hiddenByUnpricedFilter,
                                                      projectedDiagnostics: [row.id: diagnostics],
                                                      physicalRowCounts: [row.id: 2]))
        XCTAssertEqual(entry.row.price.amount, 10)
        XCTAssertNil(entry.unpricedReason)
        XCTAssertEqual(entry.artworkReason, .lookupPending)
        XCTAssertTrue(entry.isLogicalConflict)
        XCTAssertNil(CollectionView.entry(for: row.id, in: snapshot(all: [], entries: [])))
    }

    func testHostedCollectionDetailShowsRemovedPlaceholderAfterSiblingDelete() async throws {
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let collectionKey = "detail-deletion-render"
        let card = CollectedCard(
            collectionKey: collectionKey,
            game: .pokemon,
            providerID: "test-set-001",
            name: "Test Card",
            setName: "Test Set",
            setCode: "TST",
            cardNumber: "001",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: .normal,
            variantResolution: .userConfirmed
        )
        container.mainContext.insert(card)
        try container.mainContext.save()

        let row = CollectionRow(
            id: collectionKey,
            game: .pokemon,
            name: "Test Card",
            setCode: "TST",
            setName: "Test Set",
            setReleaseOrder: 0,
            cardNumber: "001",
            variantID: PhysicalVariant.normal.id,
            variantLabel: PhysicalVariant.normal.label,
            quantity: 1,
            dateAdded: .now,
            price: .unknown
        )
        var placeholderAppeared = false
        let hosted = CollectionCardDestination(
            row: row,
            unpricedReason: nil,
            artworkReason: nil,
            isLogicalConflict: false,
            history: PortfolioHistoryStore(),
            onRemoved: { _ in },
            onMissingPlaceholderAppeared: { placeholderAppeared = true }
        )
        let controller = UIHostingController(rootView: hosted.modelContainer(container))
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await pumpMainRunLoop()

        let siblingContext = ModelContext(container)
        let siblingRow = try XCTUnwrap(try siblingContext.fetch(FetchDescriptor<CollectedCard>()).first)
        siblingContext.delete(siblingRow)
        try siblingContext.save()

        for _ in 0..<20 {
            if placeholderAppeared { break }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(placeholderAppeared, "The removed-card placeholder should render after the sibling delete.")
    }

    func testMarketChartRangesExcludeOneDayWhilePortfolioKeepsIt() {
        XCTAssertEqual(PortfolioHistoryRange.allCases.first, .oneDay)
        XCTAssertFalse(PortfolioHistoryRange.marketChartRanges.contains(.oneDay))
        XCTAssertEqual(
            PortfolioHistoryRange.marketChartRanges,
            [.oneWeek, .oneMonth, .threeMonths, .oneYear, .all]
        )
    }

    func testPortfolioImpactRowClarifiesPortfolioSourceAndPerCopyMath() throws {
        let impact = PortfolioContributionDetail(
            totalImpact: try XCTUnwrap(Money(rounding: 7.42)),
            cumulativeUnitMovement: try XCTUnwrap(Money(rounding: 3.71)),
            affectedQuantities: [2]
        )
        let added = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 23))!

        for size in [DynamicTypeSize.large, .accessibility5] {
            let content = CardDetailPortfolioImpactView(
                state: .recorded(impact),
                range: .oneDay,
                showsDisclosure: true
            )
            .padding(16).frame(width: 390).background(Color.black)
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
            let text = try recognizeText(in: content)
            XCTAssertTrue(text.localizedCaseInsensitiveContains("Your 2 copies"), text)
            XCTAssertTrue(text.localizedCaseInsensitiveContains("Portfolio"), text)
            XCTAssertTrue(text.localizedCaseInsensitiveContains("past day"), text)
            XCTAssertTrue(text.contains("3.71"), text)
            XCTAssertTrue(text.contains("7.42"), text)
        }

        let sinceContent = CardDetailPortfolioImpactView(
            state: .recorded(impact),
            range: .oneWeek,
            ownedSince: added,
            showsDisclosure: true
        )
        .padding(16).frame(width: 390).background(Color.black)
        .environment(\.colorScheme, .dark)
        let sinceText = try recognizeText(in: sinceContent)
        XCTAssertTrue(sinceText.localizedCaseInsensitiveContains("Portfolio"), sinceText)
        XCTAssertTrue(sinceText.localizedCaseInsensitiveContains("since"), sinceText)
        XCTAssertTrue(sinceText.localizedCaseInsensitiveContains("each"), sinceText)
        XCTAssertTrue(sinceText.contains("3.71"), sinceText)
    }

    func testMarketChangeLabelsMarketSourceForOneWeek() throws {
        let now = Date.now
        let day: TimeInterval = 86_400
        let points = (0..<8).map { index in
            JustTCGHistoryPoint(p: 100.0 + Double(index), t: now.addingTimeInterval(Double(index - 8) * day).timeIntervalSince1970)
        }
        let quote = PriceDisplay(amount: 113.50, source: .tcgplayer, sourceUpdatedAt: now, fetchedAt: now,
                                 lastCheckedAt: now)
        let model = PriceHistoryChartModel.market(points: points, range: .oneWeek, currentPrice: quote, now: now)
        let content = CardDetailMarketChange(model: model, range: .oneWeek)
            .padding(16).frame(width: 390).background(Color.black)
            .environment(\.colorScheme, .dark)
        let text = try recognizeText(in: content)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("market"), text)
        XCTAssertTrue(text.localizedCaseInsensitiveContains("past week"), text)
    }

    func testMovementDetailsValueInitializerRendersHoldingBreakdown() throws {
        let previousRange = UserDefaults.standard.object(forKey: "portfolioHistoryRange")
        defer {
            if let previousRange {
                UserDefaults.standard.set(previousRange, forKey: "portfolioHistoryRange")
            } else {
                UserDefaults.standard.removeObject(forKey: "portfolioHistoryRange")
            }
        }
        UserDefaults.standard.set(PortfolioHistoryRange.oneDay.rawValue, forKey: "portfolioHistoryRange")

        let now = Date.now
        let key = "test-holding-key"
        let detail = PortfolioContributionDetail(
            totalImpact: try XCTUnwrap(Money(rounding: 7.42)),
            cumulativeUnitMovement: try XCTUnwrap(Money(rounding: 3.71)),
            affectedQuantities: [2]
        )
        let result = PortfolioHistoryResult(
            range: .oneDay,
            points: [PortfolioHistoryPoint(displayDay: now, instant: now, value: try XCTUnwrap(Money(rounding: 227.00)), performanceFactor: 1, isLive: true)],
            accounting: nil,
            performanceFactor: 1,
            performanceAvailable: true,
            coverage: PortfolioHistoryCoverage(),
            revisions: [],
            trackingBeganDate: nil,
            hasTwoPublishedPoints: false,
            accountingInterval: nil,
            contributions: [key: detail.totalImpact],
            movementDetails: [key: detail],
            hasEligibleMarketMovement: true
        )
        let history = PortfolioHistoryStore(launchResult: result)
        let price = PriceDisplay(amount: 113.50, source: .tcgplayer, sourceUpdatedAt: now, fetchedAt: now, lastCheckedAt: now)
        let content = MovementDetailsView(
            collectionKey: key,
            cardName: "Umbreon VMAX",
            price: price,
            history: history,
            quantity: 2
        )
        .frame(width: 390, height: 640)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        let controller = UIHostingController(rootView: content)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 640))
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.backgroundColor = .black
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            controller.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let text = try recognizeText(in: image)
        XCTAssertTrue(text.contains("Umbreon VMAX"), text)
        XCTAssertTrue(text.contains("227.00"), text)
        XCTAssertTrue(text.contains("3.71"), text)
        XCTAssertTrue(text.contains("7.42"), text)
    }

    private func recognizeText<V: View>(in view: V) throws -> String {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return try recognizeText(in: try XCTUnwrap(renderer.uiImage))
    }

    private func recognizeText(in image: UIImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func pumpMainRunLoop() async throws {
        for _ in 0..<4 {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}

@MainActor
private final class ArtworkQueryHostState: ObservableObject {
    @Published var key = "a"
    @Published var legacy: String? = "legacy.png"
}

private struct ArtworkQueryHost: View {
    @ObservedObject var state: ArtworkQueryHostState
    let rendered: (String?) -> Void

    var body: some View {
        CollectionDetailArtworkSource(collectionKey: state.key, legacyFilename: state.legacy) { filename in
            Text(filename ?? "none")
                .onChange(of: filename, initial: true) { _, value in rendered(value) }
        }
    }
}
