import Foundation
import Combine
import SwiftData
import SwiftUI
import UIKit
import Vision
import XCTest
import zlib
import PokemonCatalogCore
@testable import TradingCardScanner

private actor DetailImageLoadGate {
    private var completions: [CheckedContinuation<UIImage, Error>] = []
    private var countWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    var count: Int { completions.count }

    func fetch(_ url: URL, size: Int?) async throws -> UIImage {
        try await withCheckedThrowingContinuation { continuation in
            completions.append(continuation)
            let ready = countWaiters.filter { $0.0 <= count }
            countWaiters.removeAll { $0.0 <= count }
            ready.forEach { $0.1.resume() }
        }
    }

    func waitForCount(_ count: Int) async {
        if self.count >= count { return }
        await withCheckedContinuation { countWaiters.append((count, $0)) }
    }

    func finish(_ index: Int, image: UIImage) { completions[index].resume(returning: image) }
    func fail(_ index: Int) { completions[index].resume(throwing: URLError(.cannotDecodeContentData)) }
}

final class BrowseLoadingRefinementTests: XCTestCase {
    @MainActor
    func testMagicChocoboSearchFiltersToTheChocoboTrackFoilPrinting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        BrowseRefinementURLProtocol.setHandler { loader in
            if loader.request.url?.path == "/sets" {
                loader.respond(Data(#"{"data":[{"code":"fin","name":"Final Fantasy","card_count":571,"digital":false,"set_type":"expansion"}]}"#.utf8))
                return
            }
            let items = loader.request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            XCTAssertEqual(items?.first { $0.name == "q" }?.value, #"(name:"chocobo" or artist:"chocobo") lang:en game:paper"#)
            XCTAssertEqual(items?.first { $0.name == "unique" }?.value, "prints")
            XCTAssertEqual(items?.first { $0.name == "include_variations" }?.value, "true")
            loader.respond(Data(#"""
                {"has_more":false,"data":[
                    {"id":"f58e882a-c59f-4f72-91b5-0291f8360a2c","name":"Traveling Chocobo","set":"fin","set_name":"Final Fantasy","collector_number":"568","lang":"en","digital":false,"finishes":["foil"],"promo_types":["chocobotrackfoil","universesbeyond","ffvii"],"released_at":"2025-06-13","prices":{"usd":null,"usd_foil":"19.75","usd_etched":null}},
                    {"id":"00000000-0000-4000-8000-000000000210","name":"Traveling Chocobo","set":"fin","set_name":"Final Fantasy","collector_number":"210","lang":"en","digital":false,"finishes":["nonfoil","foil"]}
                ]}
                """#.utf8))
        }
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root), magicSession: session)
        let treatment = try XCTUnwrap(CatalogBrowseFacets().treatmentOptions(for: .magic)
            .first { $0.label == "Chocobo Track Foil" })
        let filters = CatalogBrowseFilters(variantIDs: ["foil"], magicTreatmentIDs: [treatment.id])
        let result = await CatalogFilteredPager.fill(
            from: CatalogSearchPosition.start,
            filters: filters,
            loadPage: CatalogFilteredPager.searchLoader { cursor in
                try await catalog.searchCards(named: "chocobo", game: .magic, setIDs: filters.setIDs, cursor: cursor)
            },
            isOwned: { _ in false },
            resolvePrices: { _ in XCTFail("A treatment filter should not request prices"); return [:] },
            isCurrent: { true }
        )
        let fill = try XCTUnwrap(result)
        XCTAssertNil(fill.error)
        XCTAssertEqual(fill.scannedCount, 2)
        XCTAssertEqual(fill.matches.map(\.collectorNumber), ["568"])
        XCTAssertEqual(fill.matches.first?.magicTreatmentDisplayLabel, "Chocobo Track Foil")
        let printing = try XCTUnwrap(fill.matches.first)
        let foil = try XCTUnwrap(filters.matchingPrintings(for: printing, isOwned: { _ in false }).first)
        var prices = catalog.sortPriceUpdates(for: [foil]).makeAsyncIterator()
        let initialPrices = await prices.next()
        XCTAssertEqual(initialPrices?.prices[foil.id], 19.75)
        XCTAssertEqual(initialPrices?.quoteSources[foil.id], .scryfall)
        XCTAssertEqual(foil.printingReleaseDate, FlexibleDate.parse("2025-06-13"))
    }

    func testLiveMagicSetsReleasedTheSameDayOrderByCode() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); BrowseRefinementURLProtocol.setHandler(nil) }
        let session = session()
        defer { session.invalidateAndCancel() }
        let live = Data(#"{"data":[{"code":"zzz","name":"Later Code","digital":false,"set_type":"expansion","released_at":"2025-01-01"},{"code":"old","name":"Older","digital":false,"set_type":"expansion","released_at":"2024-01-01"},{"code":"aaa","name":"Earlier Code","digital":false,"set_type":"expansion","released_at":"2025-01-01"}]}"#.utf8)
        BrowseRefinementURLProtocol.setHandler { $0.respond(live) }
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root), magicSession: session)
        let sets = try await catalog.sets(for: .magic)
        XCTAssertEqual(sets.map(\.code), ["AAA", "ZZZ", "OLD"], "Scryfall's response order never decides a tie")
        XCTAssertEqual(sets.map(\.sortRank), [3, 2, 1])
    }

    /// Local authority over the bundled test seed, with every live request
    /// failing as if offline and counted.
    private func offlineLocalAuthorityBrowse(root: URL) throws
        -> (BrowseCatalog, MagicCatalogV2, BrowseRefinementRequestCount, URLSession) {
        try XCTSkipIf(Bundle.main.url(forResource: MagicCatalogV2Bootstrap.signedSeedDirectory, withExtension: nil) == nil
                      && Bundle.main.url(forResource: MagicCatalogV2Bootstrap.testSeedDirectory, withExtension: nil) == nil,
                      "Needs a bundled Magic v2 seed")
        let seed = try XCTUnwrap(MagicCatalogV2Bootstrap.loadSeed(bundle: .main, keys: MagicCatalogV2Bootstrap.keys(MagicCatalogSignatureVerifier.pinnedKeys)))
        let requests = BrowseRefinementRequestCount()
        BrowseRefinementURLProtocol.setHandler { loader in
            requests.increment()
            loader.client?.urlProtocol(loader, didFailWithError: URLError(.notConnectedToInternet))
        }
        let session = session()
        let bundled: MagicCatalogV2 = seed.catalog
        let channelRoot = root.appendingPathComponent("v2")
        let makeLocal: @Sendable () -> MagicCatalogV2Coordinator? = {
            MagicCatalogV2Coordinator(rootURL: channelRoot, endpoint: nil, keys: [:], mode: .localAuthority,
                                      bundled: bundled)
        }
        let coordinator = MagicCatalogCoordinator(localCatalog: makeLocal
        )
        XCTAssertTrue(coordinator.usesLocalAuthority)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
                                    magicCatalogCoordinator: coordinator, magicSession: session)
        return (catalog, bundled, requests, session)
    }

    func testMagicLocalAuthorityWithAFailedSeedKeepsTheV1SetDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); BrowseRefinementURLProtocol.setHandler(nil) }
        let requests = BrowseRefinementRequestCount()
        BrowseRefinementURLProtocol.setHandler { loader in
            requests.increment()
            loader.client?.urlProtocol(loader, didFailWithError: URLError(.notConnectedToInternet))
        }
        let session = session()
        defer { session.invalidateAndCancel() }
        let coordinator = MagicCatalogCoordinator(localCatalog: { nil }
        )
        XCTAssertTrue(coordinator.usesLocalAuthority)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
                                    magicCatalogCoordinator: coordinator, magicSession: session)

        let sets = try await catalog.sets(for: .magic)
        let registry = await coordinator.registry
        XCTAssertFalse(sets.isEmpty)
        XCTAssertEqual(sets, registry.browseSets, "A failed v2 seed keeps the v1 directory, as before PR 4.7")
        XCTAssertEqual(requests.value, 0, "The set list never falls through to live Scryfall")
    }

    func testMagicLocalAuthorityBrowsesSetsAndArtworkOfflineWithoutOpeningASetShard() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); BrowseRefinementURLProtocol.setHandler(nil) }
        let (catalog, local, requests, session) = try offlineLocalAuthorityBrowse(root: root)
        defer { session.invalidateAndCancel() }

        let sets = try await catalog.sets(for: .magic)
        XCTAssertEqual(sets.map(\.catalogID), local.registry.browseSets.map(\.catalogID))
        XCTAssertGreaterThan(sets.count, 600)
        XCTAssertGreaterThan(sets.filter { !($0.artworkFallbackURLs ?? []).isEmpty }.count, 600)
        for set in sets {
            let artwork = try await catalog.artwork(for: set)
            XCTAssertEqual(artwork.illustrationURLs, set.artworkFallbackURLs ?? [])
            XCTAssertTrue(artwork.illustrationURLs.allSatisfy { $0.host == "cards.scryfall.io" })
        }
        XCTAssertEqual(requests.value, 0, "The set grid never asks Scryfall for sets or artwork")
        let decoded = await local.decodedSetCount
        XCTAssertEqual(decoded, 0, "Scrolling the set grid opens no set shard")
    }

    func testMagicLocalAuthorityPagesASetInLocalOrderAndOpensItOffline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); BrowseRefinementURLProtocol.setHandler(nil) }
        let (catalog, _, requests, session) = try offlineLocalAuthorityBrowse(root: root)
        defer { session.invalidateAndCancel() }

        let sets = try await catalog.sets(for: .magic)
        let alpha = try XCTUnwrap(sets.first { $0.providerID == "lea" })
        var cursor: String?
        var pages: [[CatalogCardSummary]] = []
        repeat {
            let page = try await catalog.cards(in: alpha, cursor: cursor)
            XCTAssertLessThanOrEqual(page.items.count, MagicLocalBrowse.pageSize)
            pages.append(page.items)
            cursor = page.nextCursor
        } while cursor != nil
        let completeCards = try await catalog.completeLocalCards(in: alpha)
        let complete = try XCTUnwrap(completeCards)
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertEqual(pages.flatMap { $0 }, complete)
        XCTAssertEqual(Set(complete.map(\.providerID)).count, complete.count)
        let numbers = complete.map(\.collectorNumber)
        XCTAssertEqual(numbers, numbers.sorted { $0.compare($1, options: [.numeric]) == .orderedAscending })

        let lotus = try XCTUnwrap(complete.first { $0.name == "Black Lotus" })
        let installed = await catalog.installedDetails(for: lotus)
        let details = try XCTUnwrap(installed)
        XCTAssertEqual(details.card.name, "Black Lotus")
        XCTAssertEqual(details.set.catalogID, alpha.catalogID)
        XCTAssertEqual(details.retrievedAt, .distantPast, "A local detail is never fresh")
        guard case .magic(let card) = details.card.legacyIdentity else { return XCTFail("Not a Magic card") }
        XCTAssertNil(card.prices, "A local printing has no price until Scryfall is checked")
        XCTAssertEqual(requests.value, 0, "The local printing opens with no request")

        // The live detail still fails, so the price check offers Retry instead
        // of reading as unverified, and no paid fallback runs on an outage.
        // The attempt trips the shared Scryfall breaker; reopen it so later
        // tests reach their stubbed provider.
        do {
            _ = try await catalog.details(for: lotus)
            await TCGdexCircuitBreaker.scryfallShared.recordSuccess()
            XCTFail("A failed live detail is not replaced by the local printing")
        } catch {
            await TCGdexCircuitBreaker.scryfallShared.recordSuccess()
            XCTAssertFalse(error is CancellationError)
            XCTAssertTrue(CatalogDetailPriceCheck(error: error).canRetry, "Got \(error)")
        }
        XCTAssertEqual(requests.value, 1, "Only the live detail tried Scryfall")

        let firstAlphaPage = try await catalog.cards(in: alpha, cursor: nil)
        let alphaCursor = try XCTUnwrap(firstAlphaPage.nextCursor)
        let beta = try XCTUnwrap(sets.first { $0.providerID == "leb" })
        do {
            _ = try await catalog.cards(in: beta, cursor: alphaCursor)
            XCTFail("A cursor from another set is refused")
        } catch CatalogLookupError.staleCatalog {
        } catch {
            XCTFail("Expected a stale cursor, got \(error)")
        }
    }

    /// The IDs in a `/cards/collection` request body.
    private static func requestedCollectionIDs(_ loader: BrowseRefinementURLProtocol) -> [String] {
        guard let body = loader.bodyData,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let identifiers = object["identifiers"] as? [[String: Any]] else { return [] }
        return identifiers.compactMap { $0["id"] as? String }
    }

    /// A live Scryfall card for a local summary, priced at `usd`.
    private static func liveCardJSON(_ summary: CatalogCardSummary, usd: String) -> [String: Any] {
        ["id": summary.providerID, "name": summary.name, "set": summary.setID.providerID,
         "set_name": "Limited Edition Alpha", "collector_number": summary.collectorNumber, "lang": "en",
         "digital": false, "finishes": ["nonfoil"], "prices": ["usd": usd]]
    }

    private func finalSortUpdate(_ catalog: BrowseCatalog, _ cards: [CatalogCardSummary]) async -> CatalogPriceUpdate? {
        var last: CatalogPriceUpdate?
        for await update in catalog.sortPriceUpdates(for: cards) { last = update }
        return last
    }

    func testMagicLocalAuthoritySortPricesBatchThroughCardsCollection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); BrowseRefinementURLProtocol.setHandler(nil) }
        let (catalog, _, _, session) = try offlineLocalAuthorityBrowse(root: root)
        defer { session.invalidateAndCancel() }
        let directory = try await catalog.sets(for: .magic)
        let alpha = try XCTUnwrap(directory.first { $0.providerID == "lea" })
        let completeCards = try await catalog.completeLocalCards(in: alpha)
        let visible = Array(try XCTUnwrap(completeCards).prefix(160))
        let byID = Dictionary(visible.map { ($0.providerID.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let gone = visible[3].providerID.lowercased()
        let paths = BrowseRefinementPaths()
        let batchSizes = BrowseRefinementPaths()
        BrowseRefinementURLProtocol.setHandler { loader in
            paths.append(loader.request.url?.path ?? "")
            let ids = Self.requestedCollectionIDs(loader)
            batchSizes.append(String(ids.count))
            let found = ids.filter { $0.lowercased() != gone }.compactMap { byID[$0.lowercased()] }
            let body: [String: Any] = [
                "object": "list",
                "not_found": ids.filter { $0.lowercased() == gone }.map { ["id": $0] },
                "data": found.map { Self.liveCardJSON($0, usd: "\($0.collectorNumber).25") }
            ]
            loader.respond(try! JSONSerialization.data(withJSONObject: body))
        }

        let finalUpdate = await finalSortUpdate(catalog, visible)
        let update = try XCTUnwrap(finalUpdate)
        XCTAssertEqual(Set(paths.values), ["/cards/collection"], "No per-card detail request")
        XCTAssertEqual(paths.values.count, 3, "160 printings take ⌈160/75⌉ requests")
        XCTAssertTrue(batchSizes.values.allSatisfy { (Int($0) ?? 0) <= 75 })
        for card in visible where card.providerID.lowercased() != gone {
            XCTAssertEqual(update.prices[card.id], Double("\(card.collectorNumber).25"), card.name)
        }
        let missing = visible[3].id
        XCTAssertNil(update.prices[missing], "A card Scryfall no longer has is not priced")
        XCTAssertFalse(update.resolvedIDs.contains(missing), "Nor confirmed as unpriced")
    }

    func testMagicLocalAuthoritySortPricesRefuseAMismatchedOrFailedBatch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); BrowseRefinementURLProtocol.setHandler(nil) }
        let (catalog, _, _, session) = try offlineLocalAuthorityBrowse(root: root)
        defer { session.invalidateAndCancel() }
        let directory = try await catalog.sets(for: .magic)
        let alpha = try XCTUnwrap(directory.first { $0.providerID == "lea" })
        let completeCards = try await catalog.completeLocalCards(in: alpha)
        let visible = Array(try XCTUnwrap(completeCards).prefix(10))
        let byID = Dictionary(visible.map { ($0.providerID.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })

        // A card nobody asked for: no card in the batch is accepted.
        BrowseRefinementURLProtocol.setHandler { loader in
            let found = Self.requestedCollectionIDs(loader).compactMap { byID[$0.lowercased()] }
            var data = found.map { Self.liveCardJSON($0, usd: "1.00") }
            var stranger = data[0]
            stranger["id"] = "00000000-0000-4000-8000-0000000000ff"
            data.append(stranger)
            let body: [String: Any] = ["object": "list", "not_found": [], "data": data]
            loader.respond(try! JSONSerialization.data(withJSONObject: body))
        }
        let mismatchedUpdate = await finalSortUpdate(catalog, visible)
        let mismatched = try XCTUnwrap(mismatchedUpdate)
        XCTAssertTrue(mismatched.prices.isEmpty)
        XCTAssertTrue(mismatched.resolvedIDs.isEmpty, "A mismatched batch confirms nothing")

        // A response that omits a card with no `not_found` list to account
        // for it is refused too.
        BrowseRefinementURLProtocol.setHandler { loader in
            let found = Self.requestedCollectionIDs(loader).dropFirst().compactMap { byID[$0.lowercased()] }
            let body: [String: Any] = ["object": "list", "data": found.map { Self.liveCardJSON($0, usd: "1.00") }]
            loader.respond(try! JSONSerialization.data(withJSONObject: body))
        }
        let unaccountedUpdate = await finalSortUpdate(catalog, visible)
        let unaccounted = try XCTUnwrap(unaccountedUpdate)
        XCTAssertTrue(unaccounted.prices.isEmpty)
        XCTAssertTrue(unaccounted.resolvedIDs.isEmpty)

        // A server error leaves every printing unresolved, not unpriced.
        BrowseRefinementURLProtocol.setHandler { loader in loader.respond(Data("{}".utf8), statusCode: 500) }
        let failed = await finalSortUpdate(catalog, visible)
        await TCGdexCircuitBreaker.scryfallShared.recordSuccess()
        XCTAssertTrue(failed?.prices.isEmpty ?? true)
        XCTAssertTrue(failed?.resolvedIDs.isEmpty ?? true)
    }

    func testMagicLocalAuthoritySearchesCardAndFaceNamesOffline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); BrowseRefinementURLProtocol.setHandler(nil) }
        let (catalog, _, requests, session) = try offlineLocalAuthorityBrowse(root: root)
        defer { session.invalidateAndCancel() }
        let sets = try await catalog.sets(for: .magic)
        let alpha = try XCTUnwrap(sets.first { $0.providerID == "lea" })

        let lotus = try await catalog.searchCards(named: "Black Lotus", game: .magic, setIDs: [], cursor: nil)
        XCTAssertTrue(lotus.items.contains { $0.setID == alpha.catalogID && $0.name == "Black Lotus" })
        XCTAssertTrue(lotus.items.allSatisfy { CardNameSearch.normalize($0.name).contains("black lotus") })

        let inAlpha = try await catalog.searchCards(named: "lotus", game: .magic, setIDs: [alpha.catalogID], cursor: nil)
        XCTAssertEqual(inAlpha.items.map(\.name), ["Black Lotus"])

        for query in ["Gandalf, Goblin's Bane", "gandalf,goblin’s bane", "gandalf goblins bane"] {
            let gandalf = try await catalog.searchCards(named: query, game: .magic, setIDs: [], cursor: nil)
            XCTAssertFalse(gandalf.items.isEmpty, query)
            XCTAssertTrue(gandalf.items.allSatisfy { $0.name.hasPrefix("Gandalf, Goblins' Bane") }, query)
        }
        let joined = try await catalog.searchCards(named: "gandalfgoblins bane", game: .magic, setIDs: [], cursor: nil)
        XCTAssertTrue(joined.items.isEmpty)

        // A transforming card is found by its back face name.
        let back = try await catalog.searchCards(named: "Insectile Aberration", game: .magic, setIDs: [], cursor: nil)
        XCTAssertFalse(back.items.isEmpty)
        XCTAssertTrue(back.items.allSatisfy { $0.name.contains("Delver of Secrets") })

        // A common word pages through every match with no duplicates, and a
        // page never exceeds the page size, even inside one card's printings.
        var cursor: String?
        var seen: [String] = []
        repeat {
            let page = try await catalog.searchCards(named: "dragon", game: .magic, setIDs: [], cursor: cursor)
            XCTAssertLessThanOrEqual(page.items.count, MagicLocalBrowse.pageSize)
            seen += page.items.map(\.id)
            cursor = page.nextCursor
        } while cursor != nil && seen.count < 2_000
        XCTAssertGreaterThan(seen.count, MagicLocalBrowse.pageSize)
        XCTAssertEqual(Set(seen).count, seen.count)

        // Basic lands have many printings per set, so pages split inside one
        // card's printings and resume there.
        cursor = nil
        var islands: [String] = []
        repeat {
            let page = try await catalog.searchCards(named: "island", game: .magic, setIDs: [], cursor: cursor)
            XCTAssertLessThanOrEqual(page.items.count, MagicLocalBrowse.pageSize)
            islands += page.items.map(\.id)
            cursor = page.nextCursor
        } while cursor != nil && islands.count < 1_000
        XCTAssertGreaterThan(islands.count, MagicLocalBrowse.pageSize)
        XCTAssertEqual(Set(islands).count, islands.count)
        let alphaCards = try await catalog.completeLocalCards(in: alpha)
        let alphaIslands = try XCTUnwrap(alphaCards).filter { CardNameSearch.normalize($0.name).contains("island") }
        let alphaSearch = try await catalog.searchCards(named: "island", game: .magic, setIDs: [alpha.catalogID],
                                                        cursor: nil)
        XCTAssertFalse(alphaIslands.isEmpty)
        XCTAssertEqual(Set(alphaSearch.items.map(\.id)), Set(alphaIslands.map(\.id)))
        XCTAssertEqual(alphaSearch.items.count, alphaIslands.count)
        XCTAssertEqual(requests.value, 0, "Search never asks Scryfall")
    }

    func testMagicLocalAuthoritySearchesCollectorNumbersOffline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); BrowseRefinementURLProtocol.setHandler(nil) }
        let (catalog, local, requests, session) = try offlineLocalAuthorityBrowse(root: root)
        defer { session.invalidateAndCancel() }
        let sets = try await catalog.sets(for: .magic)
        let alpha = try XCTUnwrap(sets.first { $0.providerID == "lea" })

        // Explicit "<set> <number>", "<set>/<number>", and "<set> #<number>" open only that set shard.
        for query in ["lea 232", "LEA/232", "lea #232"] {
            let page = try await catalog.searchCards(named: query, game: .magic, setIDs: [], cursor: nil)
            XCTAssertTrue(page.items.contains { $0.name == "Black Lotus" && $0.setID == alpha.catalogID }, query)
        }
        let decodedAfterSetNumber = await local.decodedSetCount
        XCTAssertEqual(decodedAfterSetNumber, 1, "Set + collector-number search opens only the matching set shard")

        // Bare collector number works when filtered to a set.
        let filtered = try await catalog.searchCards(named: "232", game: .magic, setIDs: [alpha.catalogID], cursor: nil)
        XCTAssertTrue(filtered.items.contains { $0.name == "Black Lotus" && $0.setID == alpha.catalogID })

        // Bare collector number with no set filter never scans all 600+ set shards.
        _ = try await catalog.searchCards(named: "232", game: .magic, setIDs: [], cursor: nil)
        let decodedAfterBare = await local.decodedSetCount
        XCTAssertEqual(decodedAfterBare, 1, "Bare numeric query with no set filter never scans all set shards")
        XCTAssertEqual(requests.value, 0, "Collector-number search never asks Scryfall")
    }

    func testMagicLocalAuthoritySearchesIllustratorsAcrossPagesOffline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); BrowseRefinementURLProtocol.setHandler(nil) }
        let (catalog, _, requests, session) = try offlineLocalAuthorityBrowse(root: root)
        defer { session.invalidateAndCancel() }
        let first = try await catalog.searchCards(named: "Mark Poole", game: .magic, setIDs: [], cursor: nil)
        let cursor = try XCTUnwrap(first.nextCursor)
        let next = try await catalog.searchCards(named: "Mark Poole", game: .magic, setIDs: [], cursor: cursor)
        XCTAssertEqual(first.items.count, MagicLocalBrowse.pageSize)
        XCTAssertFalse(next.items.isEmpty)
        XCTAssertTrue(Set(first.items.map(\.id)).isDisjoint(with: Set(next.items.map(\.id))))
        XCTAssertTrue((first.items + next.items).allSatisfy { $0.illustrators.contains("Mark Poole") })
        XCTAssertEqual(requests.value, 0)
    }

    func testMagicBrowseCanFindCollectibleEditionBySetAndByName() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        BrowseRefinementURLProtocol.setHandler { loader in
            if loader.request.url?.path == "/sets" {
                loader.respond(Data(#"{"data":[{"code":"30a","name":"30th Anniversary Edition","card_count":594,"digital":false,"set_type":"memorabilia"},{"code":"oecl","name":"Art Series","card_count":20,"digital":false,"set_type":"memorabilia"}]}"#.utf8))
                return
            }
            let items = loader.request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            XCTAssertEqual(items?.first { $0.name == "include_variations" }?.value, "true")
            loader.respond(Data(#"{"has_more":false,"data":[{"id":"00000000-0000-4000-8000-000000000030","name":"Black Lotus","set":"30a","set_name":"30th Anniversary Edition","collector_number":"232","lang":"en","digital":false,"finishes":["nonfoil"]}]}"#.utf8))
        }
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root), magicSession: session)
        let directory = try await catalog.sets(for: .magic)
        XCTAssertEqual(directory.map(\.providerID), ["30a"])
        let page = try await catalog.cards(in: XCTUnwrap(directory.first), cursor: nil)
        let search = try await catalog.searchCards(named: "Black Lotus", game: .magic, setIDs: [], cursor: nil)
        XCTAssertEqual(page.items.map(\.id), search.items.map(\.id))
        XCTAssertEqual(search.items.first?.magicFinishIDs, ["nonfoil"])
    }

    func testMagicPageUpgradeReturnsCurrentCursorOnFirstLoad() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        let cache = CatalogCacheStore(root: root)
        let set = set()
        await storeLegacyMagicPage(for: set, in: cache)
        let nextCursor = "https://api.scryfall.com/cards/search?include_variations=true&page=2"
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: pageJSON) as? [String: Any])
        payload["has_more"] = true
        payload["next_page"] = nextCursor
        let firstPage = try JSONSerialization.data(withJSONObject: payload)
        let secondPage = Data(#"{"has_more":false,"data":[{"id":"3f0a1f52-0000-4000-8000-000000000002","name":"Elvish Mystic","set":"ecl","set_name":"Eclipse","collector_number":"219","lang":"en","digital":false,"finishes":["nonfoil"]}]}"#.utf8)
        let requests = BrowseRefinementRequestCount()
        BrowseRefinementURLProtocol.setHandler { loader in
            requests.increment()
            let query = loader.request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            XCTAssertEqual(query?.first { $0.name == "include_variations" }?.value, "true")
            if query?.contains(where: { $0.name == "page" }) == true {
                XCTAssertEqual(loader.request.url?.absoluteString, nextCursor)
                loader.respond(secondPage)
            } else {
                loader.respond(firstPage)
            }
        }
        let catalog = BrowseCatalog(cache: cache, magicSession: session)
        let current = try await catalog.cards(in: set, cursor: nil)
        XCTAssertEqual(current.items.map(\.name), ["Llanowar Elves"])
        XCTAssertEqual(current.items.first?.magicFinishIDs, ["nonfoil", "foil"])
        XCTAssertEqual(current.nextCursor, nextCursor)
        let next = try await catalog.cards(in: set, cursor: XCTUnwrap(current.nextCursor))
        XCTAssertEqual(next.items.map(\.name), ["Elvish Mystic"])
        XCTAssertNil(next.nextCursor)

        let cached = try await catalog.cards(in: set, cursor: nil)
        XCTAssertEqual(cached.nextCursor, nextCursor)
        XCTAssertEqual(requests.value, 2)
    }

    func testMagicPageUpgradeKeepsLegacyCardsOffline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        let cache = CatalogCacheStore(root: root)
        let set = set()
        await storeLegacyMagicPage(for: set, in: cache)
        BrowseRefinementURLProtocol.setHandler { loader in
            loader.client?.urlProtocol(loader, didFailWithError: URLError(.notConnectedToInternet))
        }
        let catalog = BrowseCatalog(cache: cache, magicSession: session)
        let fallback = try await catalog.cards(in: set, cursor: nil)
        XCTAssertEqual(fallback.items.map(\.name), ["Saved Card"])
        XCTAssertNil(fallback.nextCursor)
        let currentKey = CatalogCacheStore.cardPageKey(for: set, cursor: nil)
        let current = await cache.cardPage(for: currentKey)
        XCTAssertNil(current)
    }

    private func storeLegacyMagicPage(for set: CatalogSet, in cache: CatalogCacheStore) async {
        await cache.storeSets([set], for: .magic)
        let summary = CatalogCardSummary(game: .magic, providerID: "cached", setID: set.catalogID,
            setName: set.name, setCode: set.code, name: "Saved Card", collectorNumber: "1",
            thumbnailURL: nil, imageURL: nil)
        let legacyKey = CatalogCacheStore.legacyMagicInitialPageKey(for: set)
        await cache.storeCardPage(
            .init(items: [summary], nextCursor: "https://api.scryfall.com/cards/search?page=2"), for: legacyKey
        )
    }

    func testMagicSetDirectoryUpgradeCanReadLegacyRowsAndMarksThemStale() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CatalogCacheStore(root: root)
        let storedAt = Date.now
        await cache.storeSets([set()], for: .magic, at: storedAt)
        try FileManager.default.moveItem(at: root.appendingPathComponent("Sets-magic-v2.json"),
            to: root.appendingPathComponent("Sets-magic.json"))
        let legacy = await cache.sets(for: .magic, now: storedAt)
        XCTAssertEqual(legacy?.value.map(\.providerID), ["ecl"])
        XCTAssertEqual(legacy?.storedAt, storedAt)
        XCTAssertEqual(legacy?.isFresh, false)
    }

    func testMagicConfirmedPriceGapSurvivesDiskPageReplayWithoutDetailRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        let requests = BrowseRefinementRequestCount()
        let response = pageJSON
        BrowseRefinementURLProtocol.setHandler { loader in
            requests.increment()
            loader.respond(response)
        }
        let set = set()
        let summary = CatalogCardSummary(game: .magic, providerID: "cached-no-usd",
            setID: set.catalogID, setName: set.name, setCode: set.code, name: "Llanowar Elves",
            collectorNumber: "218", thumbnailURL: nil, imageURL: nil)
        let key = CatalogCacheStore.cardPageKey(for: set, cursor: nil)
        let writer = CatalogCacheStore(root: root)
        await writer.storeCardPage(CatalogPage(items: [summary], nextCursor: nil), for: key)
        await writer.storeMagicPrices([summary.id: .init(value: nil, confirmsNoUSDQuote: true)], for: key)
        let reopened = BrowseCatalog(cache: CatalogCacheStore(root: root), magicSession: session)
        let page = try await reopened.cards(in: set, cursor: nil)
        var last: CatalogPriceUpdate?
        for await update in reopened.sortPriceUpdates(for: page.items) { last = update }
        XCTAssertEqual(last?.resolvedIDs, [summary.id])
        XCTAssertTrue(last?.prices.isEmpty == true)
        XCTAssertTrue(last?.unresolvedIDs.isEmpty == true)
        XCTAssertEqual(requests.value, 0)

        // A later successful retry must supersede the older page's gap.
        await writer.storeSortPrices([summary.id: .init(price: 2.5, checkedAt: .now)], for: set.catalogID.id)
        let afterRetry = BrowseCatalog(cache: CatalogCacheStore(root: root), magicSession: session)
        let retriedPage = try await afterRetry.cards(in: set, cursor: nil)
        for await update in afterRetry.sortPriceUpdates(for: retriedPage.items) { last = update }
        XCTAssertEqual(last?.prices[summary.id], 2.5)
        XCTAssertEqual(requests.value, 0)
    }

    func testMagicPriceRetryFetchesAgainAfterCachedGap() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        let page = try XCTUnwrap(JSONSerialization.jsonObject(with: pageJSON) as? [String: Any])
        let cards = try XCTUnwrap(page["data"] as? [[String: Any]])
        var card = try XCTUnwrap(cards.first)
        card["prices"] = ["usd": NSNull(), "usd_foil": NSNull()]
        let missing = try JSONSerialization.data(withJSONObject: card)
        let priced = try JSONSerialization.data(withJSONObject: cards[0])
        let count = BrowseRefinementRequestCount()
        BrowseRefinementURLProtocol.setHandler { loader in
            count.increment()
            loader.respond(count.value == 1 ? missing : priced)
        }
        let cache = CatalogCacheStore(root: root)
        let set = set()
        await cache.storeSets([set], for: .magic)
        let catalog = BrowseCatalog(cache: cache, magicSession: session)
        let summary = CatalogCardSummary(game: .magic, providerID: cards[0]["id"] as! String,
            setID: set.catalogID, setName: set.name, setCode: set.code, name: "Llanowar Elves",
            collectorNumber: "218", thumbnailURL: nil, imageURL: nil)
        let missingQuote = try await catalog.price(for: summary, variant: .nonfoil)
        XCTAssertEqual(missingQuote, .unavailable(.scryfall))
        _ = try await catalog.price(for: summary, variant: .nonfoil)
        XCTAssertEqual(count.value, 1)
        await catalog.resetPriceResolution(for: [summary.id])
        let quote = try await catalog.price(for: summary, variant: .nonfoil)
        guard case let .price(price) = quote else { return XCTFail("Retry must recover a newly published price") }
        XCTAssertEqual(price.unitMarketPriceUSD, 1.25)
        XCTAssertEqual(count.value, 2)
    }

    func testMagicSortRetryBypassesFreshPersistedHint() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        let page = try XCTUnwrap(JSONSerialization.jsonObject(with: pageJSON) as? [String: Any])
        let card = try XCTUnwrap((page["data"] as? [[String: Any]])?.first)
        let response = try JSONSerialization.data(withJSONObject: card)
        let count = BrowseRefinementRequestCount()
        BrowseRefinementURLProtocol.setHandler { loader in
            count.increment()
            loader.respond(response)
        }
        let cache = CatalogCacheStore(root: root)
        let set = set()
        await cache.storeSets([set], for: .magic)
        let summary = CatalogCardSummary(game: .magic, providerID: try XCTUnwrap(card["id"] as? String),
            setID: set.catalogID, setName: set.name, setCode: set.code, name: "Llanowar Elves", collectorNumber: "218",
            thumbnailURL: nil, imageURL: nil, masterSetVariant: .nonfoil)
        await cache.storeSortPrices([summary.id: .init(price: 99, checkedAt: .now)], for: set.id)
        let catalog = BrowseCatalog(cache: cache, magicSession: session)
        var lastQuote: Double?
        for await prices in catalog.sortPrices(for: [summary]) { lastQuote = prices[summary.id] }
        XCTAssertEqual(lastQuote, 99)
        XCTAssertEqual(count.value, 0)
        await catalog.resetPriceResolution(for: [summary.id])
        for await prices in catalog.sortPrices(for: [summary]) { lastQuote = prices[summary.id] }
        XCTAssertEqual(lastQuote, 1.25)
        XCTAssertEqual(count.value, 1)
    }

    func testSortRetryOnlyInvalidatesTheRequestedSlotInAnActiveStream() async throws {
        for retriesActiveSlot in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let session = session()
            defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
            let page = try XCTUnwrap(JSONSerialization.jsonObject(with: pageJSON) as? [String: Any])
            let card = try XCTUnwrap((page["data"] as? [[String: Any]])?.first)
            let response = try JSONSerialization.data(withJSONObject: card)
            let started = expectation(description: "Price request reached the provider")
            let gate = BrowseDirectoryResponseGate(started: started)
            BrowseRefinementURLProtocol.setHandler { loader in Task { await gate.capture(loader) } }
            let cache = CatalogCacheStore(root: root)
            let set = set()
            await cache.storeSets([set], for: .magic)
            let summary = CatalogCardSummary(game: .magic, providerID: try XCTUnwrap(card["id"] as? String),
                setID: set.catalogID, setName: set.name, setCode: set.code, name: "Llanowar Elves", collectorNumber: "218",
                thumbnailURL: nil, imageURL: nil, masterSetVariant: .nonfoil)
            let catalog = BrowseCatalog(cache: cache, magicSession: session)
            let original = Task {
                var quote: Double?
                for await prices in catalog.sortPrices(for: [summary]) { quote = prices[summary.id] }
                return quote
            }
            await fulfillment(of: [started], timeout: 2)
            var foil = summary
            foil.masterSetVariant = .foil
            await catalog.resetPriceResolution(for: [retriesActiveSlot ? summary.id : foil.id])
            await gate.release(response)
            let result = await original.value
            XCTAssertEqual(result, retriesActiveSlot ? nil : 1.25)
        }
    }
    func testLiveMagicDirectoryRefreshesExpiredMemoryAndDiskOnceAndPublishesChanges() async throws {
        for warmsMemory in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let session = session()
            defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
            let clock = BrowseRefinementClock()
            let cache = CatalogCacheStore(root: root)
            await cache.storeSets([set()], for: .magic, at: clock.date)
            let catalog = BrowseCatalog(cache: cache, magicSession: session, now: { clock.date })
            if warmsMemory { _ = try await catalog.sets(for: .magic) }
            clock.advance(25 * 60 * 60)
            let started = expectation(description: "Directory refresh started")
            let changed = expectation(description: "Refreshed directory published")
            let gate = BrowseDirectoryResponseGate(started: started)
            let count = BrowseRefinementRequestCount()
            BrowseRefinementURLProtocol.setHandler { loader in
                count.increment()
                Task { await gate.capture(loader) }
            }
            let updates = await catalog.catalogUpdates()
            let observer = Task {
                for await _ in updates {
                    changed.fulfill()
                    return
                }
            }
            defer { observer.cancel() }
            for _ in 0..<5 {
                let stale = try await catalog.sets(for: .magic)
                XCTAssertEqual(stale.map(\.providerID), ["ecl"])
            }
            await fulfillment(of: [started], timeout: 2)
            XCTAssertEqual(count.value, 1)
            await gate.release(Data(#"{"data":[{"code":"new","name":"New Set","card_count":1,"digital":false,"set_type":"expansion","released_at":"2026-10-01"}]}"#.utf8))
            await fulfillment(of: [changed], timeout: 2)
            let fresh = try await catalog.sets(for: .magic)
            XCTAssertEqual(fresh.map(\.providerID), ["new"])
            XCTAssertEqual(count.value, 1)
            let saved = await cache.sets(for: .magic, now: clock.date)
            XCTAssertEqual(saved?.value.map(\.providerID), ["new"])
            XCTAssertEqual(saved?.isFresh, true)
        }
    }

    func testDirectMagicDetailsExpirePositiveAndMissingQuotesWithoutSortAndKeepFailedRefreshTimestamp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        let cache = CatalogCacheStore(root: root)
        let clock = BrowseRefinementClock()
        await cache.storeSets([set()], for: .magic, at: clock.date)
        let count = BrowseRefinementRequestCount()
        let page = pageJSON
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: page) as? [String: Any])
        var card = try XCTUnwrap((object["data"] as? [[String: Any]])?.first)
        let original = try JSONSerialization.data(withJSONObject: card)
        let directory = Data(#"{"data":[{"code":"ecl","name":"Eclipse","card_count":1,"digital":false,"set_type":"expansion"}]}"#.utf8)
        BrowseRefinementURLProtocol.setHandler { loader in
            if loader.request.url?.path == "/sets" { loader.respond(directory); return }
            if loader.request.url?.path == "/cards/search" { loader.respond(page) }
            else { count.increment(); loader.respond(original) }
        }
        let catalog = BrowseCatalog(cache: cache, magicSession: session, now: { clock.date })
        let summaries = try await catalog.searchCards(named: "Llanowar", game: .magic, setIDs: [], cursor: nil)
        let summary = try XCTUnwrap(summaries.items.first)
        let first = try await catalog.details(for: summary)
        clock.advance(23 * 60 * 60)
        let fresh = try await catalog.details(for: summary)
        XCTAssertEqual(fresh.retrievedAt, first.retrievedAt)
        XCTAssertEqual(count.value, 1)
        card["prices"] = [String: String]()
        let missing = try JSONSerialization.data(withJSONObject: card)
        BrowseRefinementURLProtocol.setHandler { loader in
            if loader.request.url?.path == "/sets" { loader.respond(directory); return }
            count.increment(); loader.respond(missing)
        }
        clock.advance(2 * 60 * 60)
        // This fixture advances quote age independently of the set directory.
        await cache.storeSets([set()], for: .magic, at: clock.date)
        await catalog.invalidateSetCache(for: .magic)
        let negative = try await catalog.details(for: summary)
        XCTAssertTrue(negative.card.marketPrices.allSatisfy(\.isGap))
        XCTAssertEqual(count.value, 2)
        clock.advance(5 * 60 * 60)
        _ = try await catalog.details(for: summary)
        XCTAssertEqual(count.value, 2)
        card["prices"] = ["usd": "2.50", "usd_foil": "7.00"]
        let updated = try JSONSerialization.data(withJSONObject: card)
        BrowseRefinementURLProtocol.setHandler { loader in
            if loader.request.url?.path == "/sets" { loader.respond(directory); return }
            count.increment(); loader.respond(updated)
        }
        clock.advance(60 * 60)
        async let left = catalog.details(for: summary)
        async let right = catalog.details(for: summary)
        let (newLeft, newRight) = try await (left, right)
        XCTAssertEqual(newLeft.retrievedAt, newRight.retrievedAt)
        XCTAssertTrue(newLeft.card.marketPrices.contains { $0.value == 2.50 })
        XCTAssertEqual(count.value, 3)
        clock.advance(25 * 60 * 60)
        await cache.storeSets([set()], for: .magic, at: clock.date)
        await catalog.invalidateSetCache(for: .magic)
        BrowseRefinementURLProtocol.setHandler { loader in
            if loader.request.url?.path == "/sets" { loader.respond(directory); return }
            count.increment(); loader.respond(Data("invalid provider response".utf8))
        }
        let retained = try await catalog.details(for: summary)
        XCTAssertEqual(retained.retrievedAt, newLeft.retrievedAt)
        XCTAssertEqual(retained.card.marketPrices, newLeft.card.marketPrices)
        XCTAssertEqual(count.value, 4)
    }
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BrowseRefinementURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func set() -> CatalogSet {
        CatalogSet(
            catalogID: CatalogSetID(game: .magic, providerID: "ecl"),
            name: "Eclipse", code: "ECL", logoURL: nil, symbolURL: nil,
            cardCount: 1, releaseDate: nil, sortRank: 0
        )
    }

    private var pageJSON: Data {
        Data(#"""
        {"has_more":false,"data":[{
          "id":"3f0a1f52-0000-4000-8000-000000000001","name":"Llanowar Elves",
          "set":"ecl","set_name":"Eclipse","collector_number":"218",
          "lang":"en","digital":false,"frame":"2015","released_at":"2026-02-06",
          "finishes":["nonfoil","foil"],"prices":{"usd":"1.25","usd_foil":"6.40"}
        }]}
        """#.utf8)
    }

    func testMagicCardsAndSortUseOnlyCardResponses() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        let response = pageJSON
        let requests = BrowseRefinementRequestCount()
        BrowseRefinementURLProtocol.setHandler { loader in
            requests.increment()
            XCTAssertEqual(loader.request.url?.path, "/cards/search")
            loader.respond(response)
        }
        let cache = CatalogCacheStore(root: root.appendingPathComponent("cache"))
        let set = set()
        await cache.storeSets([set], for: .magic)
        let catalog = BrowseCatalog(cache: cache, magicSession: session)
        let page = try await catalog.cards(in: set, cursor: nil)
        let summary = try XCTUnwrap(page.items.first)
        let firstDetails = try await catalog.details(for: summary)
        await catalog.resetPriceResolution(for: [summary.id])
        var prices: [String: Double] = [:]
        for await update in catalog.sortPriceUpdates(for: page.items) {
            prices.merge(update.prices) { _, new in new }
        }
        XCTAssertEqual(prices[summary.id], 6.40)
        let secondDetails = try await catalog.details(for: summary)
        XCTAssertEqual(firstDetails.retrievedAt, secondDetails.retrievedAt)
        XCTAssertEqual(requests.value, 1)
    }

    func testExpiredMagicPageReturnsImmediatelyAndCoalescesRevalidation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CatalogCacheStore(root: root)
        let set = set()
        await cache.storeSets([set], for: .magic)
        let cached = CatalogCardSummary(
            game: .magic, providerID: "cached-card", setID: set.catalogID,
            setName: set.name, setCode: set.code, name: "Cached Card",
            collectorNumber: "1", thumbnailURL: nil, imageURL: nil
        )
        let key = CatalogCacheStore.cardPageKey(for: set, cursor: nil)
        await cache.storeCardPage(CatalogPage(items: [cached], nextCursor: nil), for: key)
        for url in try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("CardPages"), includingPropertiesForKeys: nil
        ) {
            var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            envelope["storedAt"] = Date.now.addingTimeInterval(-90_000).timeIntervalSinceReferenceDate
            try JSONSerialization.data(withJSONObject: envelope).write(to: url)
        }
        let session = session()
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal(); session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        let requested = expectation(description: "One revalidation starts")
        let count = BrowseRefinementRequestCount()
        let response = pageJSON
        BrowseRefinementURLProtocol.setHandler { loader in
            count.increment()
            requested.fulfill()
            DispatchQueue.global().async {
                gate.wait()
                loader.respond(response)
            }
        }
        let catalog = BrowseCatalog(cache: cache, magicSession: session)
        let updates = await catalog.catalogUpdates()
        let refreshed = expectation(description: "Refreshed page published")
        let updateTask = Task {
            for await update in updates where update.providerSetID == set.providerID {
                refreshed.fulfill()
                return
            }
        }
        defer { updateTask.cancel() }
        let delivered = expectation(description: "Cached page delivered while request waits")
        let deliveryCount = BrowseRefinementRequestCount()
        let cachedTask = Task {
            let page = try await catalog.cards(in: set, cursor: nil)
            deliveryCount.increment()
            delivered.fulfill()
            return page
        }
        await fulfillment(of: [delivered, requested], timeout: 2)
        if deliveryCount.value == 0 { gate.signal() }
        let page = try await cachedTask.value
        XCTAssertEqual(page.items.first?.name, "Cached Card")
        let second = try await catalog.cards(in: set, cursor: nil)
        XCTAssertEqual(second.items.first?.name, "Cached Card")
        XCTAssertEqual(count.value, 1)
        gate.signal()
        await fulfillment(of: [refreshed], timeout: 2)
        let finalPage = try await catalog.cards(in: set, cursor: nil)
        XCTAssertEqual(finalPage.items.first?.name, "Llanowar Elves")
        XCTAssertEqual(count.value, 1)
    }

}

private actor BrowseDirectoryResponseGate {
    private let started: XCTestExpectation
    private var loader: BrowseRefinementURLProtocol?
    init(started: XCTestExpectation) { self.started = started }
    func capture(_ loader: BrowseRefinementURLProtocol) {
        self.loader = loader
        started.fulfill()
    }
    func release(_ data: Data) {
        loader?.respond(data)
        loader = nil
    }
}

private final class BrowseRefinementRequestCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); defer { lock.unlock() }; count += 1 }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

private final class BrowseRefinementPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ value: String) { lock.lock(); defer { lock.unlock() }; items.append(value) }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

private final class BrowseRefinementClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = Date.now
    var date: Date { lock.lock(); defer { lock.unlock() }; return instant }
    func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; instant.addTimeInterval(seconds) }
}

private final class BrowseRefinementURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: ((BrowseRefinementURLProtocol) -> Void)?

    static func setHandler(_ value: ((BrowseRefinementURLProtocol) -> Void)?) {
        lock.lock(); defer { lock.unlock() }; handler = value
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        Self.lock.unlock()
        if let handler { handler(self) }
        else { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)) }
    }
    override func stopLoading() {}

    /// The request body; URLSession hands a protocol a body stream.
    var bodyData: Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    func respond(_ data: Data, statusCode: Int = 200) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private actor FixedArtworkResponseDataLoader {
    private let data: Data
    private let delayNanoseconds: UInt64
    private var requestCount = 0

    init(data: Data, delayNanoseconds: UInt64 = 0) {
        self.data = data
        self.delayNanoseconds = delayNanoseconds
    }

    func load() async -> Data {
        requestCount += 1
        if delayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
        }
        return data
    }

    func count() -> Int {
        requestCount
    }
}

final class CatalogSetArtworkTests: XCTestCase {
    private func set() -> CatalogSet {
        CatalogSet(catalogID: .init(game: .magic, providerID: "fixture"), name: "Fixture",
                   code: "FIXTURE", logoURL: nil, symbolURL: nil, cardCount: 3,
                   releaseDate: nil, sortRank: 0)
    }

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BrowseRefinementURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    func testArtworkRequestsCoalesceAndReuseDiskWithoutFetchingPricesOrDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        let started = expectation(description: "Single artwork search")
        let gate = BrowseDirectoryResponseGate(started: started)
        let count = BrowseRefinementRequestCount()
        BrowseRefinementURLProtocol.setHandler { loader in
            count.increment()
            XCTAssertEqual(loader.request.url?.path, "/cards/search")
            XCTAssertEqual(URLComponents(url: loader.request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value, "e:fixture lang:en game:paper")
            Task { await gate.capture(loader) }
        }
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root), magicSession: session)
        let set = set()
        let first = Task { try await catalog.artwork(for: set) }
        let second = Task { try await catalog.artwork(for: set) }
        await fulfillment(of: [started], timeout: 2)
        await gate.release(Data(#"{"data":[{"id":"card","name":"Card","set":"fixture","set_name":"Fixture","collector_number":"1","lang":"en","digital":false,"card_faces":[{"image_uris":{"normal":"https://example.com/front.png","art_crop":"https://example.com/illustration.png"}}]}],"has_more":false}"#.utf8))
        let expected = [URL(string: "https://example.com/front.png")!]
        let firstURLs = try await first.value
        let secondURLs = try await second.value
        XCTAssertEqual(firstURLs.cardURLs, expected)
        XCTAssertEqual(secondURLs.cardURLs, expected)
        XCTAssertEqual(firstURLs.illustrationURLs, [URL(string: "https://example.com/illustration.png")!])
        let relaunched = BrowseCatalog(cache: CatalogCacheStore(root: root), magicSession: session)
        let reloaded = try await relaunched.artwork(for: set)
        XCTAssertEqual(reloaded.cardURLs, expected)
        XCTAssertEqual(reloaded.illustrationURLs, firstURLs.illustrationURLs)
        XCTAssertEqual(count.value, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("MagicPrices").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("CardPages").path))
    }

    func testArtworkReusesExistingCardPageAndCapsDistinctImages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        BrowseRefinementURLProtocol.setHandler { _ in XCTFail("Cached artwork must not make a request") }
        let set = set()
        let cards = (0..<6).map { index in
            CatalogCardSummary(game: .magic, providerID: "card-\(index)", setID: set.catalogID,
                setName: set.name, setCode: set.code, name: "Card", collectorNumber: "\(index)",
                thumbnailURL: nil, imageURL: URL(string: "https://example.com/\(index / 2).png"))
        }
        let cache = CatalogCacheStore(root: root)
        await cache.storeCardPage(.init(items: cards, nextCursor: nil),
                                  for: CatalogCacheStore.cardPageKey(for: set, cursor: nil))
        let catalog = BrowseCatalog(cache: cache, magicSession: session)
        let urls = try await catalog.artwork(for: set)
        XCTAssertEqual(urls.cardURLs, (0..<3).map { URL(string: "https://example.com/\($0).png")! })
    }

    func testPublishedMemberArtworkNeedsNoNetworkOrOwnership() async throws {
        var set = set()
        set.artworkFallbackURLs = [URL(string: "https://example.com/member.png")!]
        let catalog = BrowseCatalog()
        let urls = try await catalog.artwork(for: set)
        XCTAssertEqual(urls.cardURLs, set.artworkFallbackURLs)
    }

    func testUnavailableSetArtworkIsCachedWithoutRepeatedRequests() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        let count = BrowseRefinementRequestCount()
        BrowseRefinementURLProtocol.setHandler { loader in
            count.increment()
            loader.respond(Data("{}".utf8), statusCode: 404)
        }
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root), magicSession: session)
        for _ in 0..<3 {
            let artwork = try await catalog.artwork(for: set())
            XCTAssertTrue(artwork.cardURLs.isEmpty)
        }
        XCTAssertEqual(count.value, 1)
    }

    func testExpiredArtworkRemainsAvailableWhenProviderIsOffline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session()
        defer { session.invalidateAndCancel(); BrowseRefinementURLProtocol.setHandler(nil) }
        let urls = [URL(string: "https://example.com/retained.png")!]
        let cache = CatalogCacheStore(root: root)
        let set = set()
        await cache.storeSetArtwork(.init(cardURLs: urls, illustrationURLs: urls), for: set.catalogID)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("SetArtwork"), includingPropertiesForKeys: nil).first)
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        envelope["storedAt"] = Date.now.addingTimeInterval(-90_000).timeIntervalSinceReferenceDate
        try JSONSerialization.data(withJSONObject: envelope).write(to: file)
        BrowseRefinementURLProtocol.setHandler { loader in
            loader.client?.urlProtocol(loader, didFailWithError: URLError(.notConnectedToInternet))
        }
        let catalog = BrowseCatalog(cache: cache, magicSession: session)
        let artwork = try await catalog.artwork(for: set)
        XCTAssertEqual(artwork.cardURLs, urls)
        let retained = await cache.setArtwork(for: set.catalogID)
        XCTAssertEqual(retained?.isFresh, false, "Failure must not renew the cache timestamp")
    }
}

final class BrowseFeatureTests: XCTestCase {
    func testCollectionDetailLookupRequiresExactPrintingAndPrintRun() {
        let lookup = CatalogDetailLookup(game: .pokemon, providerID: "base1-4",
            printRun: .firstEdition, name: "Charizard", setCode: "BS")
        func summary(_ id: String, set: String, run: PokemonPrintRun?) -> CatalogCardSummary {
            .init(game: .pokemon, providerID: id, setID: .init(game: .pokemon, providerID: set, pokemonPrintRun: run),
                setName: "Base Set", setCode: "BS", name: "Charizard", collectorNumber: "4",
                thumbnailURL: nil, imageURL: nil)
        }
        let reprint = summary("base4-4", set: "base4", run: .firstEdition)
        let unlimited = summary("base1-4", set: "base1", run: .unlimited)
        let exact = summary("base1-4", set: "base1", run: .firstEdition)
        XCTAssertNil(lookup.exactSummary(in: [reprint, unlimited]))
        XCTAssertEqual(lookup.exactSummary(in: [reprint, unlimited, exact]), exact)
        XCTAssertNil(lookup.exactSummary(in: [exact, summary("base1-4", set: "other", run: .firstEdition)]))
    }

    @MainActor
    func testCatalogFinishOwnershipSeparatesFinishesAndDetectsSameKeyPriceConflicts() {
        func snapshot(key: String, variant: PhysicalVariant?, quantity: Int, priceKey: String) -> CatalogOwnershipCardSnapshot {
            let row = CollectedCard(collectionKey: key, game: .pokemon, providerID: "base1-4",
                name: "Charizard", setName: "Base Set", setCode: "BS", cardNumber: "4", rarity: nil,
                imageURL: nil, thumbnailURL: nil, variant: variant, variantResolution: .userConfirmed,
                quantity: quantity)
            return .init(row, selectedPriceKey: priceKey, selectedPrice: .init(amount: 10))
        }
        let holo = snapshot(key: "holo", variant: .holo, quantity: 1, priceKey: "price")
        let syncedHolo = snapshot(key: "holo", variant: .holo, quantity: 2, priceKey: "price")
        let reverse = snapshot(key: "reverse", variant: .reverse, quantity: 4, priceKey: "reverse-price")
        let unknown = snapshot(key: "unknown", variant: nil, quantity: 8, priceKey: "unknown-price")
        func slot(_ rows: [CatalogOwnershipCardSnapshot], finish: PhysicalVariant) -> CatalogFinishOwnership {
            .init(rows: rows, variant: finish, treatments: [], qualifiers: [:], name: "Charizard", projection: nil)
        }
        let rows = [holo, syncedHolo, reverse, unknown]
        XCTAssertEqual(slot(rows, finish: .holo).quantity, 3)
        XCTAssertFalse(slot(rows, finish: .holo).hasConflict)
        XCTAssertEqual(slot(rows, finish: .reverse).quantity, 4)
        XCTAssertEqual(slot(rows, finish: .normal).quantity, 0)

        let conflict = slot([holo, snapshot(key: "holo", variant: .holo, quantity: 2, priceKey: "other-price")],
            finish: .holo)
        XCTAssertEqual(conflict.quantity, 3)
        XCTAssertFalse(conflict.price.entriesDisagree, "Equal displayed quotes do not establish identity")
        XCTAssertTrue(conflict.hasConflict)
    }

    @MainActor
    func testLinkedReportsCountWithTheirVerifiedFinishAndKeepSeparateCopyDetails() async throws {
        let card = try ProductionRowFixtures.pokemonCard()
        let summary = catalogDetailSummary(card)
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let baseKey = card.collectionKey(variant: .reverse)
        let linkedKey = UnverifiedReportKey.linkedKey(base: baseKey, reportID: UUID())
        let unresolvedKey = UnverifiedReportKey.unverifiedKey(base: baseKey, reportID: UUID())
        for (key, resolution, quantity) in [(baseKey, VariantResolution.userConfirmed, 3),
            (linkedKey, .linkedFromReport, 3), (unresolvedKey, .userConfirmed, 9)] {
            let row = CollectedCard(collectionKey: key, game: .pokemon, providerID: card.providerID,
                name: card.name, setName: card.setName, setCode: card.setCode, cardNumber: card.cardNumber,
                rarity: nil, imageURL: nil, thumbnailURL: nil, variant: .reverse, variantResolution: resolution,
                quantity: quantity)
            container.mainContext.insert(row)
        }
        try container.mainContext.save()
        let projection = CollectionProjectionStore()
        await projection.rebuild(container: container)
        let snapshot = try XCTUnwrap(projection.snapshot)
        let slot = CatalogFinishOwnership(rows: snapshot.ownership.exactPrintingRows(for: summary),
            variant: .reverse, treatments: [], qualifiers: [:], name: card.name, projection: snapshot)

        XCTAssertEqual(slot.quantity, 6)
        XCTAssertEqual(Set(slot.copyKeys), Set([baseKey, linkedKey]))
        XCTAssertEqual(slot.targets.map(\.collectionKey), [baseKey])
        XCTAssertEqual(slot.targets.first?.quantity, 3)
        XCTAssertFalse(slot.hasConflict)
        XCTAssertEqual(Set(slot.price.entries.map(\.storedPriceKey)).count, 1)
    }

    /// Price Check promotes a quote only when every candidate holds the scanned
    /// instrument. Owning another print run of the same printing must not
    /// disable that, nor may it borrow the other run's price.
    @MainActor
    func testPriceCheckOwnedRowsNarrowToScannedPokemonPrintRun() {
        let providerID = "base1-4"
        func row(_ run: PokemonPrintRun?) -> CatalogOwnershipCardSnapshot {
            let stored = CollectedCard(collectionKey: "pokemon:\(providerID)@\(run?.rawValue ?? "legacy")#holo",
                game: .pokemon, providerID: providerID, name: "Charizard", setName: "Base", setCode: "BS",
                cardNumber: "4", rarity: nil, imageURL: nil, thumbnailURL: nil, variant: .holo,
                variantResolution: .userConfirmed, quantity: 1)
            stored.pokemonPrintRunRaw = run?.rawValue
            return .init(stored, selectedPriceKey: stored.priceKey, selectedPrice: .init(amount: run == .firstEdition ? 900 : 300))
        }
        func slot(_ index: CatalogOwnershipIndex, run: PokemonPrintRun) -> (CatalogFinishOwnership, CatalogQuoteKey) {
            let key = CatalogQuoteKey.make(game: .pokemon, providerID: providerID, printRun: run,
                variantID: PhysicalVariant.holo.id, treatmentIDs: [])
            return (CatalogFinishOwnership(rows: index.priceRows(game: .pokemon, providerID: providerID, pokemonPrintRun: run),
                variant: .holo, treatments: [], qualifiers: [:], name: "Charizard", projection: nil), key)
        }
        let both = CatalogOwnershipIndex(rows: [row(.firstEdition), row(.unlimited)])
        for run in [PokemonPrintRun.firstEdition, .unlimited] {
            let (owned, key) = slot(both, run: run)
            XCTAssertEqual(owned.quantity, 1, run.rawValue)
            XCTAssertFalse(owned.hasConflict, run.rawValue)
            XCTAssertFalse(owned.price.entriesDisagree, run.rawValue)
            XCTAssertTrue(owned.price.entries.allSatisfy { $0.selectedPriceKey == key.rawValue }, run.rawValue)
            XCTAssertEqual(owned.price.display.amount, run == .firstEdition ? 900 : 300, run.rawValue)
        }
        // A legacy row without run evidence is never promoted as Unlimited.
        let legacy = CatalogOwnershipIndex(rows: [row(.firstEdition), row(nil)])
        let (unlimited, key) = slot(legacy, run: .unlimited)
        XCTAssertFalse(unlimited.price.entries.isEmpty)
        XCTAssertFalse(unlimited.price.entries.allSatisfy { $0.selectedPriceKey == key.rawValue })
        let (first, firstKey) = slot(legacy, run: .firstEdition)
        XCTAssertTrue(first.price.entries.allSatisfy { $0.selectedPriceKey == firstKey.rawValue })
    }

    @MainActor
    func testCatalogFinishCountsLegacyMagicNonfoilWithoutGuessingTreatmentQualifiers() {
        func row(_ key: String, finish: PhysicalVariant, quantity: Int, qualifiers: [String: String] = [:]) -> CatalogOwnershipCardSnapshot {
            let stored = CollectedCard(collectionKey: key, game: .magic, providerID: "printing",
                name: "Magic Card", setName: "Test", setCode: "TST", cardNumber: "1",
                rarity: nil, imageURL: nil, thumbnailURL: nil, variant: finish, variantResolution: .imported,
                quantity: quantity, magicTreatments: finish == .foil ? [.neonInk] : [],
                magicTreatmentQualifiers: qualifiers)
            return .init(stored, selectedPriceKey: stored.priceKey, selectedPrice: .init(amount: 4))
        }
        let rows = [
            row("legacy-nonfoil", finish: .normal, quantity: 2),
            row("unspecified-ink", finish: .foil, quantity: 5),
            row("blue-ink", finish: .foil, quantity: 3, qualifiers: ["neonink": "blue"]),
            row("red-ink", finish: .foil, quantity: 1, qualifiers: ["neonink": "red"])
        ]
        let nonfoil = CatalogFinishOwnership(rows: rows, variant: .nonfoil, treatments: [],
            qualifiers: [:], name: "Magic Card", projection: nil)
        XCTAssertEqual(nonfoil.quantity, 2)
        XCTAssertEqual(nonfoil.copyKeys, ["legacy-nonfoil"])
        XCTAssertEqual(nonfoil.price.display.amount, 4)

        let red = CatalogFinishOwnership(rows: rows, variant: .foil, treatments: ["neonink"],
            qualifiers: ["neonink": "red"], name: "Magic Card", projection: nil)
        XCTAssertEqual(red.quantity, 1)
        XCTAssertEqual(red.copyKeys, ["red-ink"])
        XCTAssertTrue(red.hasUnverifiedQualifiers)
    }

    @MainActor
    func testCatalogAdditionKeepsDifferentAndUnqualifiedNeonInkCopiesSeparate() async throws {
        // The bundled catalog identifies this exact printing as Red Neon Ink.
        let card = IdentifiedCard.magic(try decode(ScryfallCard.self, from: """
        {"id":"4826991d-c3c3-45ff-9dfc-4246a84b40e0","name":"Hidetsugu, Devouring Chaos",
         "set":"neo","set_name":"Kamigawa: Neon Dynasty","collector_number":"429",
         "lang":"en","digital":false,"released_at":"2022-02-18","finishes":["foil"]}
        """))
        let red = ["neonink": "red"]
        XCTAssertEqual(card.magicTreatmentQualifiers(for: .foil), red)
        let canonicalKey = card.collectionKey(variant: .foil)
        let finish = ResolvedVariant(variant: .foil, resolution: .userConfirmed)
        let set = CatalogSet(catalogID: .init(game: .magic, providerID: card.setID),
            name: card.setName, code: card.setCode, logoURL: nil, symbolURL: nil,
            cardCount: 1, releaseDate: nil, sortRank: 0)
        let details = CatalogCardDetails(card: card, set: set)

        for exactKey in [nil, "magic:csv-red-neon", canonicalKey] {
            let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let context = container.mainContext
            func seed(_ key: String, qualifiers: [String: String]) {
                let row = CollectedCard(card: card, resolved: finish)
                row.collectionKey = key
                row.magicTreatmentQualifiers = qualifiers
                context.insert(row)
            }
            seed("magic:csv-unknown-neon", qualifiers: [:])
            seed("magic:csv-blue-neon", qualifiers: ["neonink": "blue"])
            if let exactKey { seed(exactKey, qualifiers: red) }
            try context.save()
            let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
            let receipt = try await writer.addCatalog(details, resolved: finish,
                pokemonPrintRun: nil, shouldContinue: { true })
            XCTAssertEqual(receipt.mutation.collectionKey, exactKey ?? canonicalKey)
            let rows = try ModelContext(container).fetch(FetchDescriptor<CollectedCard>())
            XCTAssertEqual(rows.count, 3)
            XCTAssertEqual(rows.first { $0.magicTreatmentQualifiers == red }?.quantity, exactKey == nil ? 1 : 2)
            XCTAssertEqual(rows.first { $0.collectionKey == "magic:csv-unknown-neon" }?.magicTreatmentQualifiers, [:])
            XCTAssertEqual(rows.first { $0.collectionKey == "magic:csv-unknown-neon" }?.quantity, 1)
            XCTAssertEqual(rows.first { $0.collectionKey == "magic:csv-blue-neon" }?.magicTreatmentQualifiers, ["neonink": "blue"])
            XCTAssertEqual(rows.first { $0.collectionKey == "magic:csv-blue-neon" }?.quantity, 1)
        }

        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let unknown = CollectedCard(card: card, resolved: finish)
        unknown.magicTreatmentQualifiers = [:]
        container.mainContext.insert(unknown)
        try container.mainContext.save()
        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
        do {
            _ = try await writer.addCatalog(details, resolved: finish, pokemonPrintRun: nil, shouldContinue: { true })
            XCTFail("A copy on the same key cannot be silently relabelled")
        } catch CollectionStoreError.ledgerConflict {
            let rows = try ModelContext(container).fetch(FetchDescriptor<CollectedCard>())
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.quantity, 1)
            XCTAssertEqual(rows.first?.magicTreatmentQualifiers, [:])
        }
    }

    @MainActor
    func testFirstEditionRowsRecoverOnlyAnEstablishedFinishOfTheSameRun() throws {
        let payload = try decode(TCGdexCard.self, from: """
        {"id":"base1-004","localId":"004","name":"Charizard",
         "set":{"id":"base1","name":"Base Set","cardCount":{"total":102,"official":102}},
         "variants":{"firstEdition":true,"normal":false,"holo":false,"reverse":false}}
        """)
        let card = IdentifiedCard.pokemon(payload, setCode: "BAS")
        let summary = catalogDetailSummary(card, run: .firstEdition)
        func row(_ variant: PhysicalVariant, run: PokemonPrintRun, resolution: VariantResolution) -> CatalogOwnershipCardSnapshot {
            let stored = CollectedCard(card: card, resolved: .init(variant: variant, resolution: resolution))
            stored.pokemonPrintRunRaw = run.rawValue
            return CatalogOwnershipCardSnapshot(stored)
        }
        let ambiguous = row(.normal, run: .firstEdition, resolution: .imported)
        let otherRun = row(.normal, run: .unlimited, resolution: .userConfirmed)
        let editionOnly = row(.firstEdition, run: .firstEdition, resolution: .userConfirmed)
        let confirmed = row(.holo, run: .firstEdition, resolution: .userConfirmed)
        let incomplete = [ambiguous, otherRun, editionOnly]
        XCTAssertEqual(CatalogCardDetailView.priceVariants(for: card, summary: summary, ownedRows: incomplete),
            [.firstEdition], "The edition context must not become a guessed physical finish")
        XCTAssertEqual(CatalogCardDetailView.priceVariants(for: card, summary: summary, ownedRows: incomplete + [confirmed]),
            [.holo])
    }

    private func catalogDetailSummary(_ card: IdentifiedCard, run: PokemonPrintRun? = nil) -> CatalogCardSummary {
        .init(game: card.game, providerID: card.providerID,
            setID: .init(game: card.game, providerID: card.setID, pokemonPrintRun: run),
            setName: card.setName, setCode: card.setCode, name: card.name, collectorNumber: card.cardNumber,
            thumbnailURL: nil, imageURL: nil)
    }

    @MainActor
    func testHostedCatalogDetailStaysOpenThroughLastCopyRemovalAndReacquisition() async throws {
        try await assertHostedCatalogDetailLifecycle(readOnly: false)
    }

    @MainActor
    func testHostedVerifiedCatalogDetailRendersWhenCollectionWritesAreUnavailable() async throws {
        try await assertHostedCatalogDetailLifecycle(readOnly: true)
    }

    @MainActor
    private func assertHostedCatalogDetailLifecycle(readOnly: Bool) async throws {
        let payload = try decode(TCGdexCard.self, from: """
        {"id":"test-set-001","localId":"001","name":"Eevee",
         "set":{"id":"test-set","name":"Test Set","cardCount":{"total":1,"official":1}},
         "variants":{"normal":true,"holo":false,"reverse":false,"firstEdition":false}}
        """)
        let card = IdentifiedCard.pokemon(payload, setCode: "TST")
        let summary = catalogDetailSummary(card)
        let set = CatalogSet(catalogID: summary.setID, name: card.setName, code: card.setCode,
            logoURL: nil, symbolURL: nil, cardCount: 1, releaseDate: nil, sortRank: 0)
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
        let writable = CatalogCardDetails(card: card, set: set)
        let finish = ResolvedVariant(variant: .normal, resolution: .userConfirmed)
        let opening = try await writer.addCatalog(writable, resolved: finish,
            pokemonPrintRun: nil, shouldContinue: { true })
        let key = opening.mutation.collectionKey
        let projection = CollectionProjectionStore()
        await projection.rebuild(container: container)
        let catalog = CatalogDetailRenderProvider(summary: summary,
            details: .init(card: card, set: set, collectionWriteUnavailableReason: readOnly ? "Collection writes unavailable" : nil))
        let lookup = CatalogDetailLookup(game: card.game, providerID: card.providerID,
            printRun: nil, name: card.name, setCode: card.setCode)
        let root = NavigationStack {
            CollectionCatalogDestination(lookup: lookup, openingFinishID: PhysicalVariant.normal.id, catalog: catalog) {
                Text("Saved record fallback")
            }
        }
        .modelContainer(container)
        .environmentObject(projection)
        .environment(\.dynamicTypeSize, .large)
        let controller = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.view.frame = window.bounds

        @MainActor func assertDetailVisible() async throws {
            var text = ""
            for _ in 0..<40 {
                try await Task.sleep(for: .milliseconds(50))
                controller.view.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    controller.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .fast
                try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
                text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                let expected = readOnly ? "Collection writes unavailable" : "Normal"
                if text.localizedCaseInsensitiveContains("Eevee"), text.localizedCaseInsensitiveContains(expected) { return }
            }
            XCTFail("Verified detail was not visible. Rendered text: \(text)")
        }

        XCTAssertEqual(projection.snapshot?.rowsByCollectionKey[key]?.quantity, 1)
        try await assertDetailVisible()
        guard !readOnly else { return }
        let remover = await CollectionDetailWriter.makeBackground(modelContainer: container)
        _ = try await remover.remove(collectionKey: key, treatments: [], expectedCurrent: 1, shouldContinue: { true })
        await projection.rebuild(container: container)
        XCTAssertNil(projection.snapshot?.rowsByCollectionKey[key])
        XCTAssertTrue(projection.snapshot?.ownership.exactPrintingRows(for: summary).isEmpty == true)
        try await assertDetailVisible()

        let readded = try await writer.addCatalog(writable, resolved: finish,
            pokemonPrintRun: nil, shouldContinue: { true })
        await projection.rebuild(container: container)
        XCTAssertEqual(readded.mutation.collectionKey, key)
        XCTAssertEqual(projection.snapshot?.rowsByCollectionKey[key]?.quantity, 1)
        try await assertDetailVisible()
    }

    func testFreshTCGCSVSortQuoteReplacesStaleDetailWithoutDisplacingFreshDetail() async throws {
        for (receiptAge, sourceAge) in [(172800.0, 172800.0), (0.0, 172800.0), (0.0, 0.0)] {
            let root = try makeTemporaryCacheDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = try priceConsistencyFixture(setID: "30th")
            let clock = BrowseRefinementClock()
            let checkedAt = clock.date
            let sourceDate = ISO8601DateFormatter().string(from: checkedAt.addingTimeInterval(-sourceAge))
            let card = try decode(TCGdexCard.self, from: """
            {"id":"30th-001","localId":"001","name":"Ordinary",
             "set":{"id":"30th","name":"Fixture","cardCount":{"total":1,"official":1}},
             "variants":{"firstEdition":false,"normal":false,"holo":true,"reverse":false},
             "pricing":{"tcgplayer":{"updated":"\(sourceDate)","holofoil":{"marketPrice":42}}}}
            """)
            var summary = fixture.summary
            summary.masterSetVariant = .holo
            let source = SavedSortTCGCSVSource(snapshot: .init(schemaVersion: 1, setID: "30th", feedBuild: "fresh",
                fetchedAt: checkedAt, validatedAt: checkedAt, valuesByCardID: [card.id: 99]))
            let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
            let catalog = BrowseCatalog(cache: cache,
                pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: card), tcgCSVSource: source,
                checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
                now: { clock.date })
            clock.advance(-receiptAge)
            _ = try await catalog.details(for: summary)
            clock.advance(receiptAge)

            for _ in 0..<2 {
                var last: CatalogPriceUpdate?
                for await update in catalog.sortPriceUpdates(for: [summary]) { last = update }
                let expected = sourceAge == 0 ? 42.0 : 99.0
                XCTAssertEqual(last?.prices[summary.id], expected)
                XCTAssertTrue(last?.resolvedIDs.contains(summary.id) == true)
                XCTAssertFalse(last?.unresolvedIDs.contains(summary.id) == true)
                let hints = await cache.sortPrices(for: summary.setID.id)
                XCTAssertEqual(hints?.value[summary.id]?.price, expected)
                XCTAssertEqual(hints?.value[summary.id]?.checkedAt, checkedAt)
            }
            let detail = try await catalog.price(for: summary, variant: .holo)
            XCTAssertEqual(detail.usablePrice?.unitMarketPriceUSD, sourceAge == 0 ? 42 : 99)
            XCTAssertEqual(detail.usablePrice?.source, sourceAge == 0 ? .tcgplayer : .tcgCSV)
        }
    }

    func testForcedPriceDetailsWaitForOrdinaryTaskThenBypassCacheAndOrdinaryJoinsForce() async throws {
        for forceFirst in [false, true] {
            let root = try makeTemporaryCacheDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = try priceConsistencyFixture()
            let transport = PriceConsistencyTransport(set: fixture.set, card: fixture.card, suspends: true)
            let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
                pokemonTransport: transport,
                checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))
            let first = Task { try await catalog.details(for: fixture.summary, refreshingPrices: forceFirst) }
            await transport.waitForRequests(1)
            let second = Task { try await catalog.details(for: fixture.summary, refreshingPrices: !forceFirst) }
            for _ in 0..<20 { await Task.yield() }
            let pendingFlags = await transport.flags
            XCTAssertEqual(pendingFlags.count, 1, "A forcing waiter must wait out the ordinary task")
            await transport.finish(0)
            if !forceFirst {
                await transport.waitForRequests(2)
                await transport.finish(1)
            }
            let firstResult = try await first.value
            let secondResult = try await second.value
            let flags = await transport.flags
            XCTAssertEqual(flags, forceFirst ? [true] : [false, true])
            XCTAssertEqual(firstResult.card.name, forceFirst ? "Forced" : "Ordinary")
            XCTAssertEqual(secondResult.card.name, "Forced")
        }
    }

    @MainActor
    func testScannerQuoteOverlaysOlderHintAndKeepsNewerHintAndOwnedValue() async throws {
        for (hintOffset, expected) in [(nil, 42.0), (-60.0, 42.0), (30.0, 73.0)] as [(TimeInterval?, Double)] {
            let root = try makeTemporaryCacheDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = try priceConsistencyFixture()
            let container = try ModelContainer(for: ReferenceQuote.self, PriceRecord.self, ProductIdentity.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
            let transport = PriceConsistencyTransport(set: fixture.set, card: fixture.card)
            let catalog = BrowseCatalog(cache: cache, pokemonTransport: transport,
                checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))
            let store = await ReferenceQuoteStore.makeBackground(modelContainer: container)
            let gate = AsyncStream<ReferenceQuoteStore>.makeStream()
            await catalog.setQuoteStoreProvider { _ in
                var iterator = gate.stream.makeAsyncIterator()
                return await iterator.next()
            }
            let receipt = Date.now.addingTimeInterval(-120)
            let card = IdentifiedCard.pokemon(fixture.card, setCode: fixture.summary.setCode)
            let identifier = ScanIdentifier.pokemon(setCode: "FIX", cardNumber: "001", printedTotal: 1,
                setDefinition: PokemonSetDefinition(printedCode: "FIX", tcgdexSetID: "fixture", officialCount: 1, releaseIndex: 1))
            let scan = ResolvedScan(request: .init(subject: .init(identifier: identifier), purpose: .priceCheck, generation: 0),
                card: card, resolved: .init(variant: .normal, resolution: .userConfirmed),
                pokemonPrintRun: nil, options: [.normal], catalogRetrievedAt: receipt)
            let coordinator = PriceCheckCoordinator(context: container.mainContext)
            let checked = coordinator.present(scan)
            XCTAssertEqual(checked.display.amount, 42)
            await coordinator.flushReferenceWrites()
            if let hintOffset {
                await cache.storeSortPrices([fixture.summary.id: .init(price: 73, checkedAt: receipt.addingTimeInterval(hintOffset))],
                    for: fixture.summary.setID.id)
            }
            let firstEmit = expectation(description: "Disk hints emit before the shared store is ready")
            let updates = Task {
                var values: [CatalogPriceUpdate] = []
                for await update in catalog.sortPriceUpdates(for: [fixture.summary]) {
                    if values.isEmpty { firstEmit.fulfill() }
                    values.append(update)
                }
                return values
            }
            await fulfillment(of: [firstEmit], timeout: 2)
            gate.continuation.yield(store)
            gate.continuation.finish()
            let values = await updates.value
            XCTAssertEqual(values.first?.prices[fixture.summary.id], hintOffset == nil ? nil : 73)
            if hintOffset != 30 { XCTAssertEqual(values.dropFirst().first?.prices[fixture.summary.id], 42) }
            let latest = values.last
            XCTAssertEqual(latest?.prices[fixture.summary.id], expected)
            XCTAssertTrue(latest?.resolvedIDs.contains(fixture.summary.id) == true)
            let calls = await transport.flags
            XCTAssertTrue(calls.isEmpty, "A current local quote resolves the slot before provider work")
            let detail = await catalog.referenceQuotes(for: fixture.summary, variants: [.normal])
            XCTAssertEqual(detail[PhysicalVariant.normal.id]?.unitMarketPriceUSD, 42)

            let owned = CollectedCard(card: card, resolved: scan.resolved)
            let ownership = CatalogOwnershipIndex(rows: [
                CatalogOwnershipCardSnapshot(owned, selectedPriceKey: owned.priceKey,
                    selectedPrice: PriceDisplay(amount: 6, source: .tcgplayer, fetchedAt: receipt))
            ])
            XCTAssertEqual(OwnedCatalogPrice.displayPrices(for: [fixture.summary], catalogPrices: latest?.prices ?? [:],
                ownership: ownership)[fixture.summary.id], 6)
        }
    }

    func testDefinitiveNoQuoteClearsSharedEvidenceUnlessItIsNewerAndCurrent() async throws {
        for (receiptOffset, sourceAge, expected) in [(-60.0, 120.0, nil), (60, 120, 42.0), (60, 172_800, nil)] as [(Double, Double, Double?)] {
            let root = try makeTemporaryCacheDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = try priceConsistencyFixture(setID: "30th")
            var summary = fixture.summary
            summary.masterSetVariant = .holo
            let date = Date.now
            let mirror = SavedSortTCGCSVSource(snapshot: .init(schemaVersion: 1, setID: "30th", feedBuild: "gap",
                fetchedAt: date, validatedAt: date, valuesByCardID: [:]))
            let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
                pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: fixture.card), tcgCSVSource: mirror,
                checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
                now: { date })
            let container = try ModelContainer(for: ReferenceQuote.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let store = await ReferenceQuoteStore.makeBackground(modelContainer: container)
            let key = CatalogQuoteKey.make(for: summary, variant: .holo)
            let quote = NormalizedPrice(unitMarketPriceUSD: 42, currencyCode: "USD", source: .tcgplayer,
                sourceVariantID: "holofoil", sourceUpdatedAt: date.addingTimeInterval(-sourceAge),
                fetchedAt: date.addingTimeInterval(receiptOffset))
            try seedReferenceQuote(quote, key: key, in: container, successfulCheckAt: date)
            await catalog.setQuoteStoreProvider { _ in store }
            await catalog.resetPriceResolution(for: [summary.id])
            var updates: [CatalogPriceUpdate] = []
            for await update in catalog.sortPriceUpdates(for: [summary]) { updates.append(update) }
            XCTAssertTrue(updates.contains { $0.prices[summary.id] == 42 })
            XCTAssertEqual(updates.last?.prices[summary.id], expected)
            XCTAssertTrue(updates.last?.resolvedIDs.contains(summary.id) == true)
        }
    }

    /// A confirmed same-source miss must survive a new Browse actor: the
    /// shared reference amount stays last-known evidence, not a current sort
    /// price. A failed check must not disprove it, and a newer positive wins.
    func testConfirmedSameSourceMissKeepsSharedQuoteOutOfColdBrowse() async throws {
        for checkFails in [false, true] {
            let root = try makeTemporaryCacheDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = try priceConsistencyFixture(setID: "30th")
            var summary = fixture.summary
            summary.masterSetVariant = .holo
            let date = Date.now
            let gap = PokemonTCGCSVSnapshot(schemaVersion: 1, setID: "30th", feedBuild: "gap",
                fetchedAt: date.addingTimeInterval(-600), validatedAt: date, valuesByCardID: [:])
            let mirror: any PokemonTCGCSVPriceSource = checkFails
                ? FailingSortTCGCSVSource() : SavedSortTCGCSVSource(snapshot: gap)
            let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
            let checklists = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil)
            func browse() -> BrowseCatalog {
                BrowseCatalog(cache: cache, pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: fixture.card),
                    tcgCSVSource: mirror, checklistStore: checklists, now: { date })
            }
            let container = try ModelContainer(for: ReferenceQuote.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let store = await ReferenceQuoteStore.makeBackground(modelContainer: container)
            let key = CatalogQuoteKey.make(for: summary, variant: .holo)
            try seedReferenceQuote(NormalizedPrice(unitMarketPriceUSD: 42, currencyCode: "USD", source: .tcgCSV,
                sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: date.addingTimeInterval(-3600)),
                key: key, in: container)
            let first = browse()
            await first.setQuoteStoreProvider { _ in store }
            await first.resetPriceResolution(for: [summary.id])
            for await _ in first.sortPriceUpdates(for: [summary]) {}

            let relaunched = browse()
            await relaunched.setQuoteStoreProvider { _ in store }
            let detailQuotes = await relaunched.referenceQuotes(for: summary, variants: [.holo])
            XCTAssertEqual(detailQuotes[PhysicalVariant.holo.id]?.unitMarketPriceUSD, checkFails ? 42 : nil)
            var updates: [CatalogPriceUpdate] = []
            for await update in relaunched.sortPriceUpdates(for: [summary]) { updates.append(update) }
            if checkFails {
                XCTAssertEqual(updates.last?.prices[summary.id], 42, "A failed check cannot disprove saved evidence")
            } else {
                XCTAssertFalse(updates.contains { $0.prices[summary.id] != nil },
                    "A disproved amount must not return to sorting or price filters")
                XCTAssertTrue(updates.last?.resolvedIDs.contains(summary.id) == true)
                let lastKnown = await store.quotes(forKeys: [key.rawValue], now: date)
                XCTAssertEqual(lastKnown[key.rawValue]?.unitMarketPriceUSD, 42, "Last-known evidence remains available")
            }

            try seedReferenceQuote(NormalizedPrice(unitMarketPriceUSD: 50, currencyCode: "USD", source: .tcgCSV,
                sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: date.addingTimeInterval(-60)),
                key: key, in: container)
            let restored = browse()
            await restored.setQuoteStoreProvider { _ in store }
            let restoredDetailQuotes = await restored.referenceQuotes(for: summary, variants: [.holo])
            XCTAssertEqual(restoredDetailQuotes[PhysicalVariant.holo.id]?.unitMarketPriceUSD, 50)
            var last: CatalogPriceUpdate?
            for await update in restored.sortPriceUpdates(for: [summary]) { last = update }
            XCTAssertEqual(last?.prices[summary.id], 50, "A newer positive restores the current price")
        }
    }

    /// Seed the test's private in-memory store before Browse reads it.
    private func seedReferenceQuote(_ price: NormalizedPrice, key: CatalogQuoteKey, in container: ModelContainer,
                                    successfulCheckAt: Date? = nil) throws {
        let context = ModelContext(container)
        QuoteCache(context: context).storeIfNewer(price, key: key, successfulCheckAt: successfulCheckAt ?? price.fetchedAt,
                                                 saveImmediately: false)
        try context.save()
    }

    func testStaleDetailFallbackKeepsSortEvidenceDateAndRetriesOnReopen() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try priceConsistencyFixture()
        let transport = PriceConsistencyTransport(set: fixture.set, card: fixture.card)
        let clock = BrowseRefinementClock()
        clock.advance(-172800)
        let date = clock.date
        let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
        let catalog = BrowseCatalog(cache: cache, pokemonTransport: transport,
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            now: { clock.date })
        _ = try await catalog.details(for: fixture.summary)
        clock.advance(172800)
        await transport.setFailure()
        for _ in 0..<2 {
            var last: CatalogPriceUpdate?
            for await update in catalog.sortPriceUpdates(for: [fixture.summary]) { last = update }
            XCTAssertEqual(last?.prices[fixture.summary.id], 42)
            XCTAssertTrue(last?.unresolvedIDs.contains(fixture.summary.id) == true)
            XCTAssertFalse(last?.resolvedIDs.contains(fixture.summary.id) == true)
            let hints = await cache.sortPrices(for: fixture.summary.setID.id)
            XCTAssertEqual(hints?.value[fixture.summary.id]?.checkedAt, date)
        }
        let flags = await transport.flags
        XCTAssertEqual(flags.count, 3)
    }

    func testFailedColdRefreshRetainsSortHintAndOriginalDate() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try priceConsistencyFixture()
        let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
        let date = Date.now.addingTimeInterval(-172800)
        await cache.storeSortPrices([fixture.summary.id: SortPriceHint(price: 42, checkedAt: date)], for: fixture.summary.setID.id)
        let transport = PriceConsistencyTransport(set: fixture.set, card: fixture.card)
        await transport.setFailure()
        for _ in 0..<2 {
            let catalog = BrowseCatalog(cache: cache, pokemonTransport: transport,
                checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))
            var last: CatalogPriceUpdate?
            for await update in catalog.sortPriceUpdates(for: [fixture.summary]) { last = update }
            XCTAssertEqual(last?.prices[fixture.summary.id], 42)
            XCTAssertTrue(last?.unresolvedIDs.contains(fixture.summary.id) == true)
            let hints = await cache.sortPrices(for: fixture.summary.setID.id)
            XCTAssertEqual(hints?.value[fixture.summary.id]?.checkedAt, date)
        }
        let flags = await transport.flags
        XCTAssertEqual(flags.count, 2)
    }

    func testStaleTCGCSVSortQuoteKeepsOriginalDateAcrossColdReopen() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try priceConsistencyFixture(setID: "30th")
        var summary = fixture.summary
        summary.masterSetVariant = .holo
        let date = Date.now.addingTimeInterval(-172800)
        let source = SavedSortTCGCSVSource(snapshot: .init(schemaVersion: 1, setID: "30th", feedBuild: "saved",
            fetchedAt: date, validatedAt: date, valuesByCardID: [summary.providerID: 42]))
        let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
        for _ in 0..<2 {
            let catalog = BrowseCatalog(cache: cache,
                pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: fixture.card), tcgCSVSource: source,
                checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))
            var last: CatalogPriceUpdate?
            for await update in catalog.sortPriceUpdates(for: [summary]) { last = update }
            XCTAssertEqual(last?.prices[summary.id], 42)
            XCTAssertTrue(last?.unresolvedIDs.contains(summary.id) == true)
            XCTAssertFalse(last?.resolvedIDs.contains(summary.id) == true)
            let hints = await cache.sortPrices(for: summary.setID.id)
            XCTAssertEqual(hints?.value[summary.id]?.checkedAt, date)
        }
        let calls = await source.calls
        XCTAssertEqual(calls, 2)
    }

    func testExactPokemonPriceBypassesSetFeedsThatCannotAnswer() async throws {
        for setID in ["fixture", "30th"] {
            let root = try makeTemporaryCacheDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = try priceConsistencyFixture(setID: setID)
            let bulk = FailingSortBulkSource()
            let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
                pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: fixture.card),
                pokemonPriceSource: bulk, tcgCSVSource: FailingSortTCGCSVSource(),
                checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))
            var last: CatalogPriceUpdate?
            for await update in catalog.sortPriceUpdates(for: [fixture.summary]) { last = update }
            XCTAssertEqual(last?.prices[fixture.summary.id], 42)
            XCTAssertTrue(last?.resolvedIDs.contains(fixture.summary.id) == true)
            let bulkCalls = await bulk.calls
            XCTAssertEqual(bulkCalls, 0)
        }
    }

    func testBulkSortQuoteIsDatedByProviderUpdateNotDownload() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try priceConsistencyFixture(hasExactPrice: false)
        let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
        // A list downloaded just now whose provider last updated weeks ago.
        let providerDate = Date(timeIntervalSinceReferenceDate: (Date.now.addingTimeInterval(-60 * 86_400)
            .timeIntervalSinceReferenceDate).rounded())
        await cache.storePokemonBulkPrices(.init(valuesByCardID: [fixture.card.id: ["normal": 42]],
            providerUpdatedAtByCardID: [fixture.card.id: providerDate]), for: "fixture")
        await cache.storePokemonBulkSetMatch(.init(secondarySetID: "secondary"), for: "fixture")
        let source = FailingSortBulkSource()
        let catalog = BrowseCatalog(cache: cache,
            pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: fixture.card), pokemonPriceSource: source,
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))
        var last: CatalogPriceUpdate?
        for await update in catalog.sortPriceUpdates(for: [fixture.summary]) { last = update }
        XCTAssertEqual(last?.prices[fixture.summary.id], 42)
        XCTAssertTrue(last?.unresolvedIDs.contains(fixture.summary.id) == true, "An old list price must not read as current")
        let hints = await cache.sortPrices(for: fixture.summary.setID.id)
        XCTAssertEqual(hints?.value[fixture.summary.id]?.checkedAt, providerDate)
        let calls = await source.calls
        XCTAssertEqual(calls, 0, "A freshly downloaded list is reused, not fetched again")
    }

    func testOlderBulkQuoteCannotReplaceNewerExactQuote() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try priceConsistencyFixture()
        let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
        let transport = PriceConsistencyTransport(set: fixture.set, card: fixture.card)
        let catalog = BrowseCatalog(cache: cache, pokemonTransport: transport, pokemonPriceSource: FailingSortBulkSource(),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))
        for await _ in catalog.sortPriceUpdates(for: [fixture.summary]) {}

        // The exact provider goes down; a list downloaded later holds a
        // weeks-old, lower price for the same card.
        await transport.setFailure()
        await catalog.resetPriceResolution(for: [fixture.summary.id])
        await cache.storePokemonBulkPrices(.init(valuesByCardID: [fixture.card.id: ["normal": 60]],
            providerUpdatedAtByCardID: [fixture.card.id: Date.now.addingTimeInterval(-42 * 86_400)]), for: "fixture")
        await cache.storePokemonBulkSetMatch(.init(secondarySetID: "secondary"), for: "fixture")
        var last: CatalogPriceUpdate?
        for await update in catalog.sortPriceUpdates(for: [fixture.summary]) { last = update }
        XCTAssertEqual(last?.prices[fixture.summary.id], 42, "A newer exact quote must outrank an older list price")
    }

    func testSetListFallbackKeepsExactConfirmedMiss() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var fixture = try priceConsistencyFixture(hasExactPrice: false)
        // The exact source answers for this card, but with no normal-finish price.
        fixture.card = try decode(TCGdexCard.self, from: """
        {"id":"fixture-001","localId":"001","name":"Ordinary","set":{"id":"fixture","name":"Fixture","cardCount":{"total":1,"official":1}},"variants":{"firstEdition":false,"normal":true,"holo":true,"reverse":false},"pricing":{"tcgplayer":{"holofoil":{"marketPrice":5}}}}
        """)
        let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
        let container = try ModelContainer(for: ReferenceQuote.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = await ReferenceQuoteStore.makeBackground(modelContainer: container)
        let key = CatalogQuoteKey.make(for: fixture.summary, variant: .normal)
        try seedReferenceQuote(NormalizedPrice(unitMarketPriceUSD: 42, currencyCode: "USD", source: .tcgplayer,
            sourceVariantID: "normal", sourceUpdatedAt: nil, fetchedAt: Date.now.addingTimeInterval(-3 * 86_400)),
            key: key, in: container)
        let checklists = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil)
        func browse() -> BrowseCatalog {
            BrowseCatalog(cache: cache, pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: fixture.card),
                pokemonPriceSource: FailingSortBulkSource(), checklistStore: checklists)
        }
        let first = browse()
        await first.setQuoteStoreProvider { _ in store }
        await first.resetPriceResolution(for: [fixture.summary.id])
        await cache.storePokemonBulkPrices(.init(valuesByCardID: [fixture.card.id: ["normal": 30]],
            providerUpdatedAtByCardID: [fixture.card.id: Date.now.addingTimeInterval(-86_400)]), for: "fixture")
        await cache.storePokemonBulkSetMatch(.init(secondarySetID: "secondary"), for: "fixture")
        var last: CatalogPriceUpdate?
        for await update in first.sortPriceUpdates(for: [fixture.summary]) { last = update }
        XCTAssertEqual(last?.prices[fixture.summary.id], 30)

        let relaunched = browse()
        await relaunched.setQuoteStoreProvider { _ in store }
        let detail = await relaunched.referenceQuotes(for: fixture.summary, variants: [.normal])
        XCTAssertNil(detail[PhysicalVariant.normal.id],
            "The exact provider's miss must survive the set-list fallback and keep the disproved quote out")
    }

    func testBulkPriceWithoutProviderDateIsNotPresented() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try priceConsistencyFixture(hasExactPrice: false)
        let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
        await cache.storePokemonBulkPrices(.init(valuesByCardID: [fixture.card.id: ["normal": 42]]), for: "fixture")
        await cache.storePokemonBulkSetMatch(.init(secondarySetID: "secondary"), for: "fixture")
        let catalog = BrowseCatalog(cache: cache,
            pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: fixture.card),
            pokemonPriceSource: FailingSortBulkSource(),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))
        var last: CatalogPriceUpdate?
        for await update in catalog.sortPriceUpdates(for: [fixture.summary]) { last = update }
        XCTAssertNil(last?.prices[fixture.summary.id],
            "A download time says nothing about how current a list price is")
    }

    func testCurrentExactQuoteSkipsSetListDownload() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try priceConsistencyFixture()
        let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
        await cache.storePokemonBulkSetMatch(.init(secondarySetID: "secondary"), for: "fixture")
        let source = FailingSortBulkSource()
        let catalog = BrowseCatalog(cache: cache,
            pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: fixture.card), pokemonPriceSource: source,
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))
        var last: CatalogPriceUpdate?
        for await update in catalog.sortPriceUpdates(for: [fixture.summary]) { last = update }
        XCTAssertEqual(last?.prices[fixture.summary.id], 42)
        let calls = await source.calls
        XCTAssertEqual(calls, 0, "A current exact quote needs no set-wide download")
    }

    func testCachedSortPriceUpdateMakesNoProviderRequest() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try priceConsistencyFixture()
        let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
        let checklists = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil)
        let warm = BrowseCatalog(cache: cache, pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: fixture.card),
            checklistStore: checklists)
        for await _ in warm.sortPriceUpdates(for: [fixture.summary]) {}

        let transport = PriceConsistencyTransport(set: fixture.set, card: fixture.card)
        let relaunched = BrowseCatalog(cache: cache, pokemonTransport: transport, checklistStore: checklists)
        let update = await relaunched.cachedSortPriceUpdate(for: [fixture.summary])
        XCTAssertEqual(update.prices[fixture.summary.id], 42, "A saved price shows as soon as its tile appears")
        let requests = await transport.flags
        XCTAssertTrue(requests.isEmpty, "Reading saved prices must not ask the provider")
    }

    func testThirtyHourTCGCSVHintStaysResolvedAfterLoadingFromDisk() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try priceConsistencyFixture()
        let cache = CatalogCacheStore(root: root.appendingPathComponent("pages"))
        let captured = Date.now.addingTimeInterval(-30 * 3_600)
        await cache.storeSortPrices([fixture.summary.id: .init(price: 18, checkedAt: captured, source: .tcgCSV)],
                                    for: fixture.summary.setID.id)
        let transport = PriceConsistencyTransport(set: fixture.set, card: fixture.card)
        let catalog = BrowseCatalog(cache: cache, pokemonTransport: transport,
                                    checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))

        let cached = await catalog.cachedSortPriceUpdate(for: [fixture.summary])
        XCTAssertEqual(cached.resolvedIDs, [fixture.summary.id])
        var last: CatalogPriceUpdate?
        for await update in catalog.sortPriceUpdates(for: [fixture.summary]) { last = update }
        XCTAssertEqual(last?.prices[fixture.summary.id], 18)
        XCTAssertEqual(last?.resolvedIDs, [fixture.summary.id])
        let requests = await transport.flags
        XCTAssertTrue(requests.isEmpty)
    }

    func testVisiblePriceQueueKeepsInterruptedChecksDue() {
        let cards = (1...3).map { index in
            CatalogCardSummary(game: .pokemon, providerID: "q-\(index)",
                setID: CatalogSetID(game: .pokemon, providerID: "q"), setName: "Q", setCode: "Q",
                name: "Card \(index)", collectorNumber: "\(index)", thumbnailURL: nil, imageURL: nil)
        }
        var queue = CatalogVisiblePriceQueue()
        XCTAssertTrue(queue.batch(from: nil).isEmpty, "A card never on screen is never requested")
        XCTAssertEqual(queue.batch(from: cards).map(\.id), cards.map(\.id),
                       "A price sort or filter still checks every candidate")

        XCTAssertTrue(queue.show([cards[0]]))
        XCTAssertTrue(queue.show([cards[1]]))
        XCTAssertEqual(queue.batch(from: nil).map(\.id), [cards[1].id, cards[0].id], "Newest tiles price first")

        // Leaving for card detail cancels the check before it finishes.
        XCTAssertTrue(queue.show([cards[1]]), "Returning tiles whose check never finished are still due")
        XCTAssertTrue(queue.hasPending(from: nil))

        queue.markChecked([cards[0].id, cards[1].id])
        XCTAssertFalse(queue.show([cards[1]]), "A finished check is not repeated")
        XCTAssertFalse(queue.hasPending(from: nil))
        queue.reopen([cards[0].id])
        XCTAssertEqual(queue.batch(from: nil).map(\.id), [cards[0].id], "Retry makes a card due again")

        XCTAssertEqual(queue.takeCacheReads(cards).count, 3)
        XCTAssertTrue(queue.takeCacheReads(cards).isEmpty, "Saved prices are read once per screen")
    }

    func testStaleBulkSortQuoteKeepsOriginalDateAcrossColdReopen() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try priceConsistencyFixture(hasExactPrice: false)
        let cacheRoot = root.appendingPathComponent("pages")
        let cache = CatalogCacheStore(root: cacheRoot)
        let date = Date(timeIntervalSinceReferenceDate: (Date.now.addingTimeInterval(-172800)
            .timeIntervalSinceReferenceDate).rounded())
        await cache.storePokemonBulkPrices(.init(valuesByCardID: [fixture.card.id: ["normal": 42]],
            providerUpdatedAtByCardID: [fixture.card.id: date]), for: "fixture")
        await cache.storePokemonBulkSetMatch(.init(secondarySetID: "secondary"), for: "fixture")
        let directory = cacheRoot.appendingPathComponent("PokemonBulkPrices")
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        envelope["storedAt"] = date.timeIntervalSinceReferenceDate
        try JSONSerialization.data(withJSONObject: envelope).write(to: file)
        let source = FailingSortBulkSource()
        for _ in 0..<2 {
            let catalog = BrowseCatalog(cache: cache,
                pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: fixture.card), pokemonPriceSource: source,
                checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))
            var last: CatalogPriceUpdate?
            for await update in catalog.sortPriceUpdates(for: [fixture.summary]) { last = update }
            XCTAssertEqual(last?.prices[fixture.summary.id], 42)
            XCTAssertTrue(last?.unresolvedIDs.contains(fixture.summary.id) == true)
            let hints = await cache.sortPrices(for: fixture.summary.setID.id)
            XCTAssertEqual(hints?.value[fixture.summary.id]?.checkedAt, date)
        }
        let calls = await source.calls
        XCTAssertEqual(calls, 2)
    }

    @MainActor
    func testOwnedPricesOverrideGridSortAndCounterInputsIncludingUnpricedEntries() throws {
        let fixture = try priceConsistencyFixture()
        let row = CollectedCard(card: .pokemon(fixture.card, setCode: "FIX"),
            resolved: .init(variant: .normal, resolution: .userConfirmed))
        let owned = CatalogOwnershipIndex(rows: [CatalogOwnershipCardSnapshot(row, selectedPriceKey: row.priceKey,
            selectedPrice: PriceDisplay(amount: 713, source: .justTCG, fetchedAt: .now))])
        let displayed = OwnedCatalogPrice.displayPrices(for: [fixture.summary],
            catalogPrices: [fixture.summary.id: 816], ownership: owned)
        XCTAssertEqual(displayed[fixture.summary.id], 713)
        XCTAssertEqual(displayed.count, 1)
        let other = CatalogCardSummary(game: .pokemon, providerID: "fixture-002", setID: fixture.summary.setID,
            setName: "Fixture", setCode: "FIX", name: "Other", collectorNumber: "002",
            thumbnailURL: nil, imageURL: nil, masterSetVariant: .normal)
        let sortPrices = OwnedCatalogPrice.displayPrices(for: [fixture.summary, other],
            catalogPrices: [fixture.summary.id: 816, other.id: 800], ownership: owned)
        let sorted = CatalogSetQuery.apply([fixture.summary, other], search: "", sort: .priceHighToLow,
            ownership: .all, owned: owned, prices: sortPrices)
        XCTAssertEqual(sorted.map(\.id), [other.id, fixture.summary.id])
        let unpriced = OwnedCatalogPrice.displayPrices(for: [fixture.summary],
            catalogPrices: [fixture.summary.id: 816], ownership: CatalogOwnershipIndex([row]))
        XCTAssertNil(unpriced[fixture.summary.id])
        XCTAssertEqual(unpriced.count, 0)
    }

    private func priceConsistencyFixture(setID: String = "fixture", hasExactPrice: Bool = true) throws -> (set: TCGdexSetCatalog, card: TCGdexCard, summary: CatalogCardSummary) {
        let set = try decode(TCGdexSetCatalog.self, from: """
        {"id":"\(setID)","name":"Fixture","cards":[{"id":"\(setID)-001","localId":"001","name":"Ordinary"}],"cardCount":{"total":1,"official":1}}
        """)
        let pricing = hasExactPrice ? #", "pricing":{"tcgplayer":{"normal":{"marketPrice":42}}}"# : ""
        let card = try decode(TCGdexCard.self, from: """
        {"id":"\(setID)-001","localId":"001","name":"Ordinary","set":{"id":"\(setID)","name":"Fixture","cardCount":{"total":1,"official":1}},"variants":{"firstEdition":false,"normal":true,"holo":false,"reverse":false}\(pricing)}
        """)
        let summary = CatalogCardSummary(game: .pokemon, providerID: card.id,
            setID: CatalogSetID(game: .pokemon, providerID: setID), setName: "Fixture", setCode: "FIX",
            name: card.name, collectorNumber: "001", thumbnailURL: nil, imageURL: nil, masterSetVariant: .normal,
            isSoleSlotForCard: true)
        return (set, card, summary)
    }

    @MainActor
    func testCompletedArtworkSurvivesDisappearAndReappear() async throws {
        let gate = DetailImageLoadGate()
        let loader = CatalogImageLoader { url, size in try await gate.fetch(url, size: size) }
        let url = URL(string: "https://example.com/reappear.png")!
        let artwork = UIImage()
        loader.load(url, targetPixelSize: 128)
        await gate.waitForCount(1)
        await gate.finish(0, image: artwork)
        await waitForImageLoader(loader)
        loader.cancel() // CatalogCachedImage.onDisappear
        XCTAssertTrue(loader.matchesSource(url, reloadToken: 0))
        XCTAssertTrue(loader.image === artwork)
        loader.load(url, targetPixelSize: 128)
        for _ in 0..<30 { await Task.yield() }
        XCTAssertTrue(loader.image === artwork)
        let count = await gate.count
        XCTAssertEqual(count, 1, "A completed derivative needs no replacement request on reappearance")
        if count > 1 { await gate.finish(1, image: artwork) }
        await waitForImageLoader(loader)
    }

    @MainActor
    func testInterruptedArtworkRestartsAndCancelledUpgradeRetainsDisplayedDerivative() async throws {
        let gate = DetailImageLoadGate()
        let loader = CatalogImageLoader { url, size in try await gate.fetch(url, size: size) }
        let url = URL(string: "https://example.com/interrupted.png")!
        let stale = UIImage(), artwork = UIImage(), upgraded = UIImage()
        loader.load(url, targetPixelSize: 128)
        await gate.waitForCount(1)
        loader.cancel()
        loader.load(url, targetPixelSize: 128)
        await gate.waitForCount(2)
        await gate.finish(1, image: artwork)
        await waitForImageLoader(loader)
        await gate.finish(0, image: stale)
        for _ in 0..<30 { await Task.yield() }
        XCTAssertTrue(loader.image === artwork)

        loader.load(url, targetPixelSize: 512)
        await gate.waitForCount(3)
        loader.cancel()
        XCTAssertTrue(loader.matchesSource(url, reloadToken: 0))
        loader.load(url, targetPixelSize: 512)
        await gate.waitForCount(4)
        XCTAssertTrue(loader.image === artwork, "An interrupted upgrade must keep the old derivative visible")
        await gate.finish(3, image: upgraded)
        await waitForImageLoader(loader)
        await gate.finish(2, image: stale)
        for _ in 0..<30 { await Task.yield() }
        XCTAssertTrue(loader.image === upgraded)
    }

    @MainActor
    func testArtworkResizeRetainsSourceAndRejectsSupersededCompletions() async throws {
        let gate = DetailImageLoadGate()
        let loader = CatalogImageLoader { url, size in try await gate.fetch(url, size: size) }
        let a = URL(string: "https://example.com/a.png")!
        let b = URL(string: "https://example.com/b.png")!
        let first = UIImage()
        let newer = UIImage()
        loader.load(a, targetPixelSize: 128)
        await gate.waitForCount(1)
        XCTAssertNil(loader.image)
        await gate.finish(0, image: first)
        await waitForImageLoader(loader)
        XCTAssertTrue(loader.image === first)

        loader.load(a, targetPixelSize: 512)
        await gate.waitForCount(2)
        XCTAssertTrue(loader.image === first, "A size upgrade retains the displayed source")
        XCTAssertFalse(loader.failed)
        loader.load(a, targetPixelSize: 512)
        let count = await gate.count
        XCTAssertEqual(count, 2, "Identical requests do not restart")
        await gate.fail(1)
        await waitForImageLoader(loader)
        XCTAssertTrue(loader.image === first)
        XCTAssertFalse(loader.failed, "Resize failure must not advance the source fallback")
        XCTAssertEqual(loader.phase, .loaded)

        loader.load(a, targetPixelSize: 1024)
        await gate.waitForCount(3)
        loader.load(b, targetPixelSize: 128)
        await gate.waitForCount(4)
        XCTAssertNil(loader.image, "Source changes must not show the old source")
        await gate.finish(3, image: newer)
        await waitForImageLoader(loader)
        await gate.finish(2, image: first)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(loader.image === newer)

        loader.load(b, targetPixelSize: 128, reloadToken: 1)
        await gate.waitForCount(5)
        XCTAssertNil(loader.image, "Explicit reload resets the source even at the same size")
        await gate.fail(4)
        await waitForImageLoader(loader)
        XCTAssertTrue(loader.failed, "Initial/source reload failure remains eligible for fallback")
        XCTAssertEqual(loader.phase, .failed)

        loader.load(a, targetPixelSize: 128)
        await gate.waitForCount(6)
        loader.cancel()
        await gate.finish(5, image: first)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNil(loader.image, "Cancelled work cannot publish its completion")
    }

    @MainActor
    func testHostedColdAndWarmArtworkSizeTransitions() async throws {
        let gate = DetailImageLoadGate()
        let loader = CatalogImageLoader { url, size in try await gate.fetch(url, size: size) }
        let url = URL(string: "https://example.com/hosted.png")!
        func view(size: Int) -> some View {
            CatalogCachedImage(candidates: [.remote(url)], targetPixelSize: size, imageLoader: loader)
                .frame(width: 180, height: 260)
        }
        let controller = UIHostingController(rootView: view(size: 128))
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        defer { window.isHidden = true; window.rootViewController = nil }
        await gate.waitForCount(1)
        XCTAssertNil(loader.image)
        let artwork = UIGraphicsImageRenderer(size: CGSize(width: 90, height: 130)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 90, height: 130))
        }
        await gate.finish(0, image: artwork)
        await waitForImageLoader(loader)
        controller.rootView = view(size: 512)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        await gate.waitForCount(2)
        XCTAssertTrue(loader.image === artwork)
        XCTAssertEqual(loader.phase, .loaded)
        await gate.fail(1)
        await waitForImageLoader(loader)
        XCTAssertTrue(loader.image === artwork)
        XCTAssertFalse(loader.failed)
    }

    @MainActor
    func testHostedCompletedArtworkSurvivesDisappearReappear() async throws {
        let gate = DetailImageLoadGate()
        let loader = CatalogImageLoader { url, size in try await gate.fetch(url, size: size) }
        let url = URL(string: "https://example.com/hosted-reappear.png")!
        var disappeared = false
        func view() -> AnyView {
            AnyView(CatalogCachedImage(candidates: [.remote(url)], targetPixelSize: 128,
                imageLoader: loader).frame(width: 90, height: 130)
                .onDisappear { disappeared = true })
        }
        let controller = UIHostingController(rootView: view())
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        await gate.waitForCount(1)
        let artwork = UIGraphicsImageRenderer(size: CGSize(width: 90, height: 130)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 90, height: 130))
        }
        await gate.finish(0, image: artwork)
        await waitForImageLoader(loader)
        controller.rootView = AnyView(Color.clear)
        for _ in 0..<40 where !disappeared { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(disappeared)
        XCTAssertTrue(loader.matchesSource(url, reloadToken: 0))
        controller.rootView = view()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(loader.image === artwork)
        let count = await gate.count
        XCTAssertEqual(count, 1)
        if count > 1 { await gate.finish(1, image: artwork) }
        await waitForImageLoader(loader)
    }

    @MainActor
    private func waitForImageLoader(_ loader: CatalogImageLoader) async {
        for _ in 0..<1000 where loader.isLoading { await Task.yield() }
        XCTAssertFalse(loader.isLoading)
    }

    @MainActor
    func testHostedInitialArtworkFailureAdvancesToBundledFallback() async throws {
        let gate = DetailImageLoadGate()
        let loader = CatalogImageLoader { url, size in try await gate.fetch(url, size: size) }
        let asset = "PokemonSetArtwork_sv08_5_logo"
        XCTAssertNotNil(UIImage(named: asset))
        var loadedPhases = 0
        let view = CatalogCachedImage(candidates: [
            .remote(URL(string: "https://example.com/failed.png")!), .bundled(asset)
        ], targetPixelSize: 128, onPhaseChange: { phase in
            if phase == .loaded { loadedPhases += 1 }
        }, imageLoader: loader).frame(width: 180, height: 100)
        let controller = UIHostingController(rootView: view)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        defer { window.isHidden = true; window.rootViewController = nil }
        await gate.waitForCount(1)
        let beforeFailure = loadedPhases
        await gate.fail(0)
        await waitForImageLoader(loader)
        for _ in 0..<40 where loadedPhases <= beforeFailure {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(loader.failed)
        XCTAssertNil(loader.image)
        XCTAssertGreaterThan(loadedPhases, beforeFailure, "The next candidate should load after genuine initial source failure")
    }

    func testPokemonDetailUsesBulkExactFinishWithoutBorrowing() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let row = try decode(TCGdexBrowseSet.self, from: #"{"id":"sv08.5","name":"Prismatic Evolutions","tcgOnline":"PRE","cardCount":{"total":1,"official":1}}"#)
        let set = try decode(TCGdexSetCatalog.self, from: #"{"id":"sv08.5","name":"Prismatic Evolutions","cards":[{"id":"sv08.5-001","localId":"001","name":"Eevee"}],"cardCount":{"total":1,"official":1}}"#)
        let card = try decode(TCGdexCard.self, from: #"{"id":"sv08.5-001","localId":"001","name":"Eevee","set":{"id":"sv08.5","name":"Prismatic Evolutions","cardCount":{"total":1,"official":1}},"variants":{"firstEdition":false,"holo":false,"normal":true,"reverse":true}}"#)
        let source = RecordingPokemonBulkPriceSource(map: .init(valuesByCardID: [
            "sv08.5-001": ["normal": 1.25, "reverseholofoil": 3.75]
        ]))
        let descriptor = try XCTUnwrap(PokemonCatalogRegistry.bundledSeed.descriptor(forProviderSetID: "sv08.5"))
        let secondary = RecordingPokemonSecondarySetSource(sets: [.init(id: "sv8pt5",
            name: descriptor.displayName ?? "Prismatic Evolutions", ptcgoCode: descriptor.printedCode,
            releaseDate: descriptor.releaseDate, printedTotal: descriptor.officialCount, total: descriptor.officialCount)])
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root),
            pokemonTransport: FakePokemonBrowseTransport(rows: [row], sets: ["sv08.5": set], cards: [card.id: card]),
            pokemonPriceSource: source, pokemonSecondarySetSource: secondary,
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil))
        let summary = CatalogCardSummary(game: .pokemon, providerID: card.id,
            setID: .init(game: .pokemon, providerID: "sv08.5"), setName: "Prismatic Evolutions", setCode: "PRE",
            name: "Eevee", collectorNumber: "001", thumbnailURL: nil, imageURL: nil, masterSetVariant: .normal)
        var gridPrices: [String: Double] = [:]
        for await update in catalog.sortPriceUpdates(for: [summary]) { gridPrices = update.prices }
        let normal = try await catalog.price(for: summary, variant: .normal)
        guard case let .price(price) = normal else { return XCTFail("Detail must reuse the bulk price") }
        XCTAssertEqual(price.unitMarketPriceUSD, gridPrices[summary.id])
        let reverse = try await catalog.price(for: summary, variant: .reverse)
        guard case let .price(reversePrice) = reverse else { return XCTFail("Reverse must use its own finish") }
        XCTAssertEqual(reversePrice.unitMarketPriceUSD, 3.75)
        let holo = try await catalog.price(for: summary, variant: .holo)
        XCTAssertEqual(holo, .unavailable(nil))
        let firstEdition = CatalogCardSummary(game: .pokemon, providerID: card.id,
            setID: .init(game: .pokemon, providerID: "sv08.5", pokemonPrintRun: .firstEdition),
            setName: "Prismatic Evolutions", setCode: "PRE", name: "Eevee", collectorNumber: "001",
            thumbnailURL: nil, imageURL: nil, masterSetVariant: .normal)
        let firstEditionQuote = try await catalog.price(for: firstEdition, variant: .normal)
        XCTAssertEqual(firstEditionQuote, .unavailable(nil))
        let pairs = await source.requestedPairs()
        XCTAssertEqual(pairs, ["sv08.5|sv8pt5"])
    }
    func testCatalogUpdatesKeepProviderSetIDsScopedToTheirGame() {
        let update = BrowseCatalogUpdate(game: .onePiece, revision: 7, providerSetID: "shared")
        XCTAssertTrue(update.affects(game: .onePiece, providerSetID: "SHARED"))
        XCTAssertFalse(update.affects(game: .pokemon, providerSetID: "shared"))
        XCTAssertFalse(update.affects(game: .magic, providerSetID: "shared"))
        XCTAssertFalse(update.affects(game: .onePiece, providerSetID: "other"))
        XCTAssertTrue(BrowseCatalogUpdate(revision: nil, providerSetID: nil).affects(game: .onePiece))
        XCTAssertTrue(BrowseCatalogUpdate(revision: nil, providerSetID: nil).affects(game: .pokemon))
    }

    func testCatalogUpdateSubscriptionReplaysMissedScopesInOrder() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root))
        let initial = await catalog.catalogUpdates(after: nil)
        let checkpoint = try XCTUnwrap(initial.baseline)

        await catalog.invalidateSetCache(for: .pokemon)
        await catalog.invalidateSetCache(for: .magic)
        await catalog.invalidateSetCache(for: .pokemon)
        let resumed = await catalog.catalogUpdates(after: checkpoint)
        let received = expectation(description: "Latest missed update for each game")
        let reader = Task {
            var updates = resumed.updates.makeAsyncIterator()
            let first = await updates.next()
            let second = await updates.next()
            XCTAssertEqual(first?.game, .magic)
            XCTAssertEqual(second?.game, .pokemon)
            XCTAssertEqual(second?.sequence, resumed.baseline)
            received.fulfill()
        }
        defer { reader.cancel() }
        await fulfillment(of: [received], timeout: 2)
    }

    @MainActor
    func testScopedCatalogUpdateRefreshesOnlyAffectedGameDirectory() async throws {
        let catalog = EmptyBrowseCatalog(gameRegistry: .init(descriptors: [
            .init(game: .pokemon, displayName: "Pokemon", sortOrder: 0, capabilities: [.browse]),
            .init(game: .onePiece, displayName: "One Piece", sortOrder: 1, capabilities: [.browse])
        ]))
        let model = BrowseViewModel(catalog: catalog, includesSealedProducts: false)
        await model.loadSets()
        let initialRevision = model.catalogRevision
        let task = Task { await model.observeCatalogUpdates() }
        defer { task.cancel() }
        await catalog.publishUpdate(game: .onePiece, revision: 2)
        let updated = await waitUntil { await catalog.directoryFetchCount(for: .onePiece) == 2 }
        XCTAssertTrue(updated)
        let unaffectedCount = await catalog.directoryFetchCount(for: .pokemon)
        XCTAssertEqual(unaffectedCount, 1)
        let revisionChanged = await waitUntil {
            await MainActor.run { model.catalogRevision > initialRevision }
        }
        XCTAssertTrue(revisionChanged, "An unchanged directory must still invalidate completion")
    }

    @MainActor
    func testRootPokemonSearchFindsNewMatchAfterSameDirectoryPublication() async {
        let set = CatalogSet(catalogID: .init(game: .pokemon, providerID: "fixture"),
            name: "Fixture", code: "FIC", logoURL: nil, symbolURL: nil, cardCount: 1, releaseDate: nil, sortRank: 0)
        let catalog = EmptyBrowseCatalog()
        await catalog.setDirectory([set], for: .pokemon)
        let model = BrowseViewModel(catalog: catalog, initialGame: .pokemon, includesSealedProducts: false)
        await model.loadSets()
        let observer = Task { await model.observeCatalogUpdates() }
        defer { observer.cancel() }

        model.searchText = "Pikachu"
        let emptySearchFinished = await waitUntil { !model.isLoadingSearchFirstPages }
        XCTAssertTrue(emptySearchFinished)
        XCTAssertEqual(model.searchState, .empty(needsSealedSetup: false))

        await catalog.setSearchResults([.init(game: .pokemon, providerID: "fixture-1", setID: set.catalogID,
            setName: set.name, setCode: set.code, name: "Pikachu", collectorNumber: "1",
            thumbnailURL: nil, imageURL: nil)])
        await catalog.publishUpdate(game: .pokemon, providerSetID: set.providerID)
        let matchPublished = await waitUntil { model.searchResults.map(\.name) == ["Pikachu"] }
        XCTAssertTrue(matchPublished)
    }

    @MainActor
    func testRootFullSortReadinessWaitsForLateFirstPageEvenWithKnownCursor() async {
        let registry = CardGameRegistry(descriptors: [
            .init(game: .pokemon, displayName: "Pokémon", sortOrder: 0, capabilities: [.browse]),
            .init(game: .magic, displayName: "Magic", sortOrder: 1, capabilities: [.browse])
        ])
        let catalog = HeldBrowseSearchProvider(gameRegistry: registry, hasNextPage: true)
        let model = BrowseViewModel(catalog: catalog, includesSealedProducts: false)
        model.searchText = "pi"
        let started = await waitUntil { await catalog.requestCount == 2 }
        XCTAssertTrue(started)
        await catalog.finish(query: "pi", game: .pokemon)
        let hasCursor = await waitUntil { model.hasSearchPagination }
        XCTAssertTrue(hasCursor)
        XCTAssertTrue(model.isLoadingSearchFirstPages)
        await catalog.finish(query: "pi", game: .magic)
        let ready = await waitUntil { !model.isLoadingSearchFirstPages }
        XCTAssertTrue(ready)
        XCTAssertNotNil(model.lanes[.magic]?.cursor)
    }

    @MainActor
    func testCatalogUpdateRetainsSelectionsAndRemovesOnlyWithdrawnSets() async throws {
        let catalog = EmptyBrowseCatalog()
        let set = CatalogSet(catalogID: CatalogSetID(game: .pokemon, providerID: "fixture"),
                             name: "Fixture", code: "FIC", logoURL: nil, symbolURL: nil,
                             cardCount: 1, releaseDate: nil, sortRank: 0)
        await catalog.setDirectory([set], for: .pokemon)
        let model = BrowseViewModel(catalog: catalog)
        await model.loadSets()
        model.selectedSets = [set.catalogID]
        let task = Task { await model.observeCatalogUpdates() }
        defer { task.cancel() }
        await catalog.publishUpdate()
        let updated = await waitUntil { await catalog.directoryFetchCount() >= 4 }
        XCTAssertTrue(updated)
        XCTAssertEqual(model.selectedSets, [set.catalogID])
        await catalog.failDirectory(for: .pokemon)
        await catalog.publishUpdate()
        let failed = await waitUntil { await MainActor.run { model.setErrors[.pokemon] != nil } }
        XCTAssertTrue(failed)
        XCTAssertEqual(model.sets[.pokemon]?.map(\.catalogID), [set.catalogID])
        XCTAssertEqual(model.selectedSets, [set.catalogID])
        await catalog.setDirectory([], for: .pokemon)
        await catalog.publishUpdate()
        let withdrawn = await waitUntil { await MainActor.run { model.selectedSets.isEmpty } }
        XCTAssertTrue(withdrawn)
    }

#if DEBUG
    func testBundledModernPokemonChecklistCoversBundledScannerSetsAndKeeps30thDownloadOnly() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PokemonChecklistStore(
            root: root,
            bundle: Bundle.main
        )
        let bundledSnapshot = await store.bundledSnapshot()
        let snapshot = try XCTUnwrap(bundledSnapshot)

        for definition in SetCodeMap.definitions.values {
            let entries = snapshot.manifest.entries.filter {
                $0.providerID.caseInsensitiveCompare(definition.tcgdexSetID) == .orderedSame
            }
            if definition.tcgdexSetID == "30th" {
                XCTAssertTrue(entries.isEmpty, "30th remains a downloaded checklist, independently of scanner authority")
                continue
            }
            XCTAssertFalse(entries.isEmpty, "Missing bundled set \(definition.tcgdexSetID)")
            XCTAssertTrue(
                entries.allSatisfy { !(snapshot.checklist(for: $0.set.catalogID)?.isEmpty ?? true) },
                "Bundled set \(definition.tcgdexSetID) has no checklist"
            )
            XCTAssertTrue(
                entries.allSatisfy { $0.officialCount != nil },
                "Bundled set \(definition.tcgdexSetID) is missing its printed denominator"
            )
        }
    }

#endif
#if DEBUG
    /// Developer-only release step. Set POKEMON_SNAPSHOT_OUTPUT to a checkout
    /// directory before running this test; normal unit-test runs are a no-op.
    func testGeneratePokemonChecklistSnapshotWhenRequested() async throws {
        let configuredPath = ProcessInfo.processInfo.environment["POKEMON_SNAPSHOT_OUTPUT"]
            ?? (Bundle(for: BrowseFeatureTests.self)
                .object(forInfoDictionaryKey: "POKEMON_SNAPSHOT_OUTPUT") as? String)
        guard let path = configuredPath,
              !path.isEmpty,
              !path.contains("$(") else { return }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try await PokemonChecklistSnapshotGenerator.generate(
            transport: TCGdexBrowseTransport(),
            outputDirectory: output
        )

        let store = PokemonChecklistStore(root: output, bundle: nil)
        let snapshot = await store.downloadedSnapshot()
        XCTAssertNotNil(snapshot)
        XCTAssertFalse(snapshot?.manifest.entries.isEmpty == true)
    }

    func testSnapshotGeneratorRejectsMissingModernSetCoverage() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        do {
            try await PokemonChecklistSnapshotGenerator.generate(
                transport: FakePokemonBrowseTransport(),
                outputDirectory: root
            )
            XCTFail("Expected the generator to reject incomplete modern coverage")
        } catch let error as PokemonChecklistError {
            guard case let .missingModernSetCoverage(ids) = error else {
                return XCTFail("Unexpected generator error: \(error)")
            }
            XCTAssertEqual(ids.count, SetCodeMap.definitions.count)
        }
    }
#endif

    func testCatalogIDsAreNamespacedByGame() {
        XCTAssertNotEqual(
            CatalogSetID(game: .pokemon, providerID: "abc").id,
            CatalogSetID(game: .magic, providerID: "abc").id
        )
    }

    @MainActor
    func testBrowseSearchDefaultsToAllResultKinds() {
        let model = BrowseViewModel(catalog: EmptyBrowseCatalog())

        XCTAssertEqual(model.searchGames, CardGameRegistry.standard.games(supporting: .browse))
        XCTAssertTrue(model.searchResults.isEmpty)
    }

    func testCatalogSearchResultIDsNamespaceKindsAndOptionalVariants() {
        let cardSummary = browseDisplaySummary(providerID: "card-1", number: "001")
        let card = CatalogSearchResult.card(cardSummary)
        let product = SealedProductSummary(
            id: "product-1",
            name: "Booster Box",
            setName: "Example Set",
            variantID: nil,
            marketPriceUSD: nil,
            updatedAt: nil,
            imageURL: nil
        )
        let sealed = CatalogSearchResult.sealed(game: .pokemon, product: product)

        XCTAssertEqual(card.id, "card:\(cardSummary.id)")
        XCTAssertEqual(sealed.id, "sealed:pokemon:product-1:")
        XCTAssertNotEqual(card.id, sealed.id)
    }

    func testCatalogSearchRankingUsesNameBucketsThenStableTieBreakers() {
        let values = [
            CatalogSearchResult.card(browseDisplaySummary(providerID: "exact", name: "Pikachu", number: "001")),
            CatalogSearchResult.card(browseDisplaySummary(providerID: "prefix", name: "Pika", number: "002")),
            CatalogSearchResult.card(browseDisplaySummary(providerID: "token", name: "Al Pikachu", number: "003")),
            CatalogSearchResult.card(browseDisplaySummary(providerID: "contains", name: "Spiky Pikachu", number: "004")),
            CatalogSearchResult.card(browseDisplaySummary(providerID: "other", name: "Other", number: "005"))
        ]

        let ranked = CatalogSearchResultRanking.sorted(values, query: " PIKA ")

        XCTAssertEqual(ranked.map(\.name), ["Pika", "Pikachu", "Al Pikachu", "Spiky Pikachu", "Other"])
    }

    func testCatalogSearchStateReductionKeepsTheSpecifiedPrecedence() {
        XCTAssertEqual(
            CatalogSearchState.reduce(
                resultCount: 1,
                lanes: [CatalogSearchLaneStatus(isLoading: true, error: "offline")],
                sealedWasSkippedForMissingCredentials: true
            ),
            .results(hasFailures: true)
        )
        XCTAssertEqual(
            CatalogSearchState.reduce(
                resultCount: 0,
                lanes: [CatalogSearchLaneStatus(isLoading: true)],
                sealedWasSkippedForMissingCredentials: false
            ),
            .loading
        )
        XCTAssertEqual(
            CatalogSearchState.reduce(
                resultCount: 0,
                lanes: [CatalogSearchLaneStatus(error: "offline")],
                sealedWasSkippedForMissingCredentials: false
            ),
            .failed
        )
        XCTAssertEqual(
            CatalogSearchState.reduce(
                resultCount: 0,
                lanes: [CatalogSearchLaneStatus()],
                sealedWasSkippedForMissingCredentials: true
            ),
            .empty(needsSealedSetup: true)
        )
        XCTAssertEqual(
            CatalogSearchState.reduce(
                resultCount: 0,
                lanes: [CatalogSearchLaneStatus()],
                sealedWasSkippedForMissingCredentials: false
            ),
            .empty(needsSealedSetup: false)
        )
    }

    func testCatalogCountCopyUsesSingularAndPluralForms() {
        XCTAssertEqual(countLabel(1, singular: "card", plural: "cards"), "1 card")
        XCTAssertEqual(countLabel(2, singular: "card", plural: "cards"), "2 cards")
        XCTAssertEqual(countLabel(1, singular: "set", plural: "sets"), "1 set")
        XCTAssertEqual(countLabel(2, singular: "set", plural: "sets"), "2 sets")
        XCTAssertEqual(
            countLabel(1, singular: "sealed product", plural: "sealed products"),
            "1 sealed product"
        )
        XCTAssertEqual(
            countLabel(2, singular: "sealed product", plural: "sealed products"),
            "2 sealed products"
        )
    }

    func testCatalogGameSummaryCountsEveryEligibleRowButKeepsOnlyThreeForArtwork() {
        let sets = [
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: "one"),
                name: "One",
                code: "ONE",
                logoURL: nil,
                symbolURL: nil,
                cardCount: 10,
                releaseDate: nil,
                sortRank: 1
            ),
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: "two"),
                name: "Two",
                code: "TWO",
                logoURL: nil,
                symbolURL: nil,
                cardCount: 10,
                releaseDate: nil,
                sortRank: 2
            )
        ]
        let now = Date(timeIntervalSince1970: 2_000)
        let rows = [
            browseDisplayRow(id: "old", quantity: 4, dateAdded: now.addingTimeInterval(-4)),
            browseDisplayRow(id: "newest", quantity: 1, dateAdded: now.addingTimeInterval(-1)),
            browseDisplayRow(id: "middle", quantity: 2, dateAdded: now.addingTimeInterval(-2)),
            browseDisplayRow(id: "third", quantity: 3, dateAdded: now.addingTimeInterval(-3)),
            browseDisplayRow(
                id: "sealed",
                quantity: 100,
                dateAdded: now,
                itemKind: .sealedProduct
            ),
            browseDisplayRow(id: "zero", quantity: 0, dateAdded: now)
        ]

        let summary = CatalogGameSummary(game: .pokemon, sets: sets, rows: rows)

        XCTAssertEqual(summary.setCount, 2)
        XCTAssertEqual(summary.ownedCardQuantity, 10)
        XCTAssertEqual(summary.recentArtworkRows.map(\.id), ["newest", "middle", "third"])
        XCTAssertEqual(summary.subtitle, "2 sets · 10 cards owned")
    }

    func testCatalogGameSummaryPrefersBundledArtworkBeforeStrictRecency() {
        let sets = [
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: "me05"),
                name: "Pitch Black",
                code: "PBL",
                logoURL: nil,
                symbolURL: nil,
                cardCount: 119,
                releaseDate: nil,
                sortRank: 218
            ),
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: "sv08.5"),
                name: "Prismatic Evolutions",
                code: "PRE",
                logoURL: nil,
                symbolURL: nil,
                cardCount: 180,
                releaseDate: nil,
                sortRank: 217
            ),
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: "me04"),
                name: "Chaos Rising",
                code: "CRI",
                logoURL: nil,
                symbolURL: nil,
                cardCount: 128,
                releaseDate: nil,
                sortRank: 216
            ),
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: "sv08"),
                name: "Surging Sparks",
                code: "SSP",
                logoURL: nil,
                symbolURL: nil,
                cardCount: 252,
                releaseDate: nil,
                sortRank: 215
            )
        ]

        let summary = CatalogGameSummary(game: .pokemon, sets: sets, rows: [])

        XCTAssertEqual(
            summary.recentSetArtwork.map(\.providerID),
            ["sv08.5", "sv08", "me05"]
        )
    }

    func testCatalogCardDisplayGroupingKeepsFinishAndPrintingBoundaries() {
        let set = CatalogSetID(game: .pokemon, providerID: "master")
        let normal = browseDisplaySummary(
            providerID: "master-001",
            setID: set,
            number: "001",
            variant: .normal
        )
        let reverse = browseDisplaySummary(
            providerID: "master-001",
            setID: set,
            number: "001",
            variant: .reverse
        )
        let otherNumber = browseDisplaySummary(
            providerID: "master-002",
            setID: set,
            number: "002",
            variant: .normal
        )
        let firstEdition = browseDisplaySummary(
            providerID: "master-001",
            setID: CatalogSetID(
                game: .pokemon,
                providerID: "base1",
                pokemonPrintRun: .firstEdition
            ),
            number: "001",
            variant: .normal
        )
        let unlimited = browseDisplaySummary(
            providerID: "master-001",
            setID: CatalogSetID(
                game: .pokemon,
                providerID: "base1",
                pokemonPrintRun: .unlimited
            ),
            number: "001",
            variant: .normal
        )

        let groups = CatalogCardDisplayGrouping.groups(
            for: [normal, reverse, otherNumber, firstEdition, unlimited]
        )

        XCTAssertEqual(groups.count, 4)
        XCTAssertEqual(groups[0].summaries.map(\.id), [normal.id, reverse.id])
        XCTAssertEqual(groups.map(\.id).count, Set(groups.map(\.id)).count)
    }

    func testCatalogCardDisplayGroupingKeepsMagicTreatmentsAsSingletons() {
        let foil = browseDisplaySummary(
            game: .magic,
            providerID: "printing-foil",
            number: "10"
        )
        let treated = browseDisplaySummary(
            game: .magic,
            providerID: "printing-surge",
            number: "10"
        )

        let groups = CatalogCardDisplayGrouping.groups(for: [foil, treated])

        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.allSatisfy { $0.summaries.count == 1 })
        XCTAssertEqual(Set(groups.map(\.id)).count, 2)
    }

    func testCatalogCardDisplayGroupingDisambiguatesDuplicateMagicIdentities() {
        let first = browseDisplaySummary(
            game: .magic,
            providerID: "duplicate-printing",
            number: "10"
        )
        let second = browseDisplaySummary(
            game: .magic,
            providerID: "duplicate-printing",
            number: "10"
        )

        let groups = CatalogCardDisplayGrouping.groups(for: [first, second])

        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(Set(groups.map(\.id)).count, 2)
    }

    func testCatalogCardDisplayGroupingKeepsNamedSoleFinishAndUnparseableNumbersVisible() {
        let named = browseDisplaySummary(
            providerID: "master-001",
            number: "001",
            variant: .reverse,
            isSoleSlotForCard: true
        )
        let punctuation = browseDisplaySummary(providerID: "punctuation", number: "?")
        let otherPunctuation = browseDisplaySummary(providerID: "punctuation-2", number: "!")

        let groups = CatalogCardDisplayGrouping.groups(for: [named, punctuation, otherPunctuation])

        XCTAssertEqual(groups[0].preferredSummary.masterSetVariantLabel, PhysicalVariant.reverse.label)
        XCTAssertEqual(groups.count, 3)
        XCTAssertNotEqual(groups[1].id, groups[2].id)
    }

    func testPokemonReleaseOrderComesFromTheBundledRegistry() {
        XCTAssertEqual(
            PokemonCatalogRegistry.bundledSeed.releaseOrder(forProviderSetID: "SV08.5"),
            SetCodeMap.definitions["PRE"]?.releaseIndex
        )
    }

    func testPokemonSearchURLCarriesNameAndPagination() throws {
        let url = try XCTUnwrap(BrowseRequestBuilder.pokemonSearchURL(query: "Ho-Oh", page: 3))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(values["name"], "Ho-Oh")
        XCTAssertEqual(values["pagination:page"], "3")
        XCTAssertEqual(values["pagination:itemsPerPage"], "60")
    }

    func testScryfallSearchRequestsExactPrintings() throws {
        let query = "name:\"Black Lotus\" lang:en game:paper (e:lea or e:2ed)"
        let url = try XCTUnwrap(BrowseRequestBuilder.scryfallSearchURL(query: query))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(values["q"], query)
        XCTAssertEqual(values["unique"], "prints")
        XCTAssertEqual(values["include_variations"], "true")
    }

    func testSetDirectoryCacheSurvivesANewStoreInstance() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "sv08.5"),
            name: "Prismatic Evolutions",
            code: "PRE",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 180,
            releaseDate: nil,
            sortRank: 1
        )

        let writer = CatalogCacheStore(root: root)
        await writer.storeSets([set], for: .pokemon)
        let reader = CatalogCacheStore(root: root)
        let saved = await reader.sets(for: .pokemon)

        XCTAssertEqual(saved?.value, [set])
        XCTAssertTrue(saved?.isFresh == true)
    }

    func testSortPriceCacheRoundTripsAndReportsStaleOrderingHints() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let date = Date.now
        let prices = ["card-1": SortPriceHint(price: 12.50, checkedAt: date),
                      "card-2": SortPriceHint(price: 1.25, checkedAt: date.addingTimeInterval(-172800))]

        let writer = CatalogCacheStore(root: root)
        await writer.storeSortPrices(prices, for: "sv08.5")

        let reader = CatalogCacheStore(root: root)
        let saved = await reader.sortPrices(for: "sv08.5")
        XCTAssertEqual(saved?.value, prices)
        XCTAssertTrue(saved?.isFresh == true)
        XCTAssertTrue(saved?.value["card-1"]?.isFresh() == true)
        XCTAssertFalse(saved?.value["card-2"]?.isFresh() == true)

        let directory = root.appendingPathComponent("SortPrices", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let file = try XCTUnwrap(files.first)
        var envelope = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        )
        envelope["storedAt"] = 0.0
        try JSONSerialization.data(withJSONObject: envelope).write(to: file, options: .atomic)

        let stale = await CatalogCacheStore(root: root).sortPrices(for: "sv08.5")
        XCTAssertEqual(stale?.value, prices)
        XCTAssertFalse(stale?.isFresh == true)
    }

    func testSortPriceCacheMergesDisjointBatchesAndRejectsOlderChanges() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CatalogCacheStore(root: root)
        let latest = Date.now
        let older = latest.addingTimeInterval(-60)
        let foil = SortPriceHint(price: 20, checkedAt: latest, source: .scryfall)
        let standard = SortPriceHint(price: 5, checkedAt: latest, source: .scryfall)
        await cache.mergeSortPrices(["foil": foil], withdrawing: [:], for: "set")
        await cache.mergeSortPrices(["standard": standard], withdrawing: ["foil": older], for: "set")
        await cache.mergeSortPrices(["standard": .init(price: 1, checkedAt: older)],
                                    withdrawing: [:], for: "set")
        let combined = await cache.sortPrices(for: "set")
        XCTAssertEqual(combined?.value, ["foil": foil, "standard": standard])
        await cache.mergeSortPrices([:], withdrawing: ["foil": latest], for: "set")
        let remaining = await cache.sortPrices(for: "set")
        XCTAssertEqual(remaining?.value, ["standard": standard])
    }

    func testMagicAndPokemonPriceCachesRetainExplicitCoverageGaps() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let map = PokemonBulkPriceMap(valuesByCardID: [
            "sv08.5-001": ["normal": 1.25],
            "sv08.5-002": [:]
        ])

        let writer = CatalogCacheStore(root: root)
        await writer.storeMagicPrices([
            "magic-1": CatalogCachedPrice(value: nil),
            "magic-2": CatalogCachedPrice(value: 4.50)
        ], for: "magic-page-1")
        await writer.storePokemonBulkPrices(map, for: "sv08.5")

        let reader = CatalogCacheStore(root: root)
        let magic = await reader.magicPrices(for: "magic-page-1")
        let pokemon = await reader.pokemonBulkPrices(for: "SV08.5")

        XCTAssertNotNil(magic?.value["magic-1"])
        XCTAssertNil(magic?.value["magic-1"]?.value)
        XCTAssertEqual(magic?.value["magic-2"]?.value, 4.50)
        XCTAssertEqual(pokemon?.value, map)
        XCTAssertTrue(pokemon?.value.containsCard("SV08.5-002") == true)
    }

    func testMissingSecondarySetMatchExpiresSoonerThanMatchedSet() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CatalogCacheStore(root: root)
        await cache.storePokemonBulkSetMatch(
            PokemonBulkSetMatch(secondarySetID: nil), for: "30th"
        )
        await cache.storePokemonBulkSetMatch(
            PokemonBulkSetMatch(secondarySetID: "me05"), for: "me05"
        )
        let directory = root.appendingPathComponent("PokemonBulkSetMatches", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        )
        for file in files {
            var envelope = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            )
            envelope["storedAt"] = Date.now.addingTimeInterval(-7 * 60 * 60)
                .timeIntervalSinceReferenceDate
            try JSONSerialization.data(withJSONObject: envelope).write(to: file, options: .atomic)
        }

        let reader = CatalogCacheStore(root: root)
        let missing = await reader.pokemonBulkSetMatch(for: "30th")
        let matched = await reader.pokemonBulkSetMatch(for: "me05")
        XCTAssertFalse(missing?.isFresh == true)
        XCTAssertTrue(matched?.isFresh == true)
    }

    func testRetryInvalidatesPokemonBulkAndSetDirectoryCaches() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CatalogCacheStore(root: root)
        await cache.storePokemonBulkPrices(
            PokemonBulkPriceMap(valuesByCardID: ["30th-001": [:]]), for: "30th"
        )
        await cache.storePokemonBulkSetMatch(
            PokemonBulkSetMatch(secondarySetID: nil), for: "30th"
        )
        await cache.storePokemonSecondarySets([])
        let catalog = BrowseCatalog(cache: cache)

        await catalog.resetPriceResolution(for: ["pokemon:30th:30th-001:holo"])

        let bulk = await cache.pokemonBulkPrices(for: "30th")
        let match = await cache.pokemonBulkSetMatch(for: "30th")
        let directory = await cache.pokemonSecondarySets()
        XCTAssertNil(bulk)
        XCTAssertNil(match)
        XCTAssertNil(directory)
    }

    func testUnmatchedNewSetDoesNotClaimItsCardsHaveNoUSDPrice() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let row = try decode(TCGdexBrowseSet.self, from: """
        {"id":"30th","name":"30th Celebration","tcgOnline":"30C",\
        "releaseDate":"2026-09-16","cardCount":{"total":128,"official":128}}
        """)
        let set = try decode(TCGdexSetCatalog.self, from: """
        {"id":"30th","name":"30th Celebration","cards":[],\
        "cardCount":{"total":128,"official":128}}
        """)
        let card = try decode(TCGdexCard.self, from: """
        {"id":"30th-001","localId":"001","name":"New Card",\
        "set":{"id":"30th","name":"30th Celebration",\
        "cardCount":{"total":128,"official":128}},\
        "variants":{"firstEdition":false,"holo":true,"normal":false,"reverse":false},\
        "pricing":{"tcgplayer":{}}}
        """)
        let transport = FakePokemonBrowseTransport(
            rows: [row], sets: ["30th": set], cards: ["30th-001": card]
        )
        let source = RecordingPokemonBulkPriceSource(
            map: PokemonBulkPriceMap(valuesByCardID: [:])
        )
        let secondary = RecordingPokemonSecondarySetSource(sets: [])
        let cache = CatalogCacheStore(root: root)
        let catalog = BrowseCatalog(
            cache: cache,
            pokemonTransport: transport,
            pokemonPriceSource: source,
            pokemonSecondarySetSource: secondary
        )
        let summary = CatalogCardSummary(
            game: .pokemon,
            providerID: "30th-001",
            setID: CatalogSetID(game: .pokemon, providerID: "30th"),
            setName: "30th Celebration",
            setCode: "30C",
            name: "New Card",
            collectorNumber: "001",
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: .holo,
            isSoleSlotForCard: true
        )
        await cache.storeSortPrices([summary.id: SortPriceHint(price: 42, checkedAt: .distantPast)], for: summary.setID.id)
        let sortPriceDirectory = root.appendingPathComponent("SortPrices", isDirectory: true)
        let sortPriceFile = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: sortPriceDirectory, includingPropertiesForKeys: nil
        ).first)
        var envelope = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: sortPriceFile)) as? [String: Any]
        )
        envelope["storedAt"] = 0.0
        try JSONSerialization.data(withJSONObject: envelope)
            .write(to: sortPriceFile, options: .atomic)

        var finalUpdate: CatalogPriceUpdate?
        for await update in catalog.sortPriceUpdates(for: [summary]) {
            finalUpdate = update
        }

        XCTAssertEqual(finalUpdate?.unresolvedIDs, Set([summary.id]))
        XCTAssertFalse(finalUpdate?.resolvedIDs.contains(summary.id) == true)
        let requestedPairs = await source.requestedPairs()
        XCTAssertTrue(requestedPairs.isEmpty)
        let persistedPrices = await cache.sortPrices(for: summary.setID.id)
        XCTAssertEqual(persistedPrices?.value[summary.id], SortPriceHint(price: 42, checkedAt: .distantPast))
    }

    func testPokemonBulkPriceMapNeverBorrowsAnotherFinish() {
        let map = PokemonBulkPriceMap(valuesByCardID: [
            "sv08.5-001": [
                "normal": 1.25,
                "holofoil": 4.50,
                "reverseHolofoil": 7.75,
                "1stEditionHolofoil": 99.00,
                "pokeBall": 42.00
            ]
        ])

        XCTAssertEqual(map.price(for: "SV08.5-001", variant: .normal), 1.25)
        XCTAssertEqual(map.price(for: "sv08.5-001", variant: .holo), 4.50)
        XCTAssertEqual(map.price(for: "sv08.5-001", variant: .reverse), 7.75)
        XCTAssertEqual(map.price(for: "sv08.5-001", variant: .firstEdition), 99.00)
        XCTAssertNil(map.price(for: "sv08.5-001", variant: .pokeBall))
        XCTAssertEqual(map.price(for: "sv08.5-001", variant: nil), 7.75)
    }

    func testPokemonBulkAPIJoinsSecondaryUnpaddedNumberToTCGdexID() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PokemonBulkPriceURLProtocol.self]
        let session = URLSession(configuration: configuration)
        var requestedURL: URL?
        PokemonBulkPriceURLProtocol.handler = { request in
            requestedURL = request.url
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            let body = Data("""
            {"data":[{"id":"sv8pt5-1","number":"1","tcgplayer":{"prices":{"normal":{"market":1.25},"holofoil":{"market":4.5}}}}],"totalCount":1}
            """.utf8)
            return (response, body)
        }
        defer { PokemonBulkPriceURLProtocol.handler = nil }

        let service = PokemonTCGAPIService(
            session: session,
            baseURL: URL(string: "https://pricing.example/v2")!
        )
        let map = try await service.fetchBulkPrices(
            tcgdexSetID: "sv08.5",
            secondarySetID: "sv8pt5"
        )

        XCTAssertEqual(map.price(for: "sv08.5-001", variant: .normal), 1.25)
        XCTAssertEqual(map.price(for: "sv08.5-001", variant: .holo), 4.5)
        XCTAssertTrue(map.containsCard("sv08.5-001"))
        let query = try XCTUnwrap(URLComponents(url: try XCTUnwrap(requestedURL), resolvingAgainstBaseURL: false))
            .queryItems
        XCTAssertEqual(
            query?.first(where: { $0.name == "q" })?.value,
            "set.id:sv8pt5"
        )
    }

    func testPokemonBulkAPIRetriesTransientServerFailure() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PokemonBulkPriceURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let responseBody = Data("""
        {"data":[{"id":"sv8pt5-1","number":"1","tcgplayer":{"prices":{"normal":{"market":1.25}}}}],"totalCount":1}
        """.utf8)
        var attempts = 0
        PokemonBulkPriceURLProtocol.handler = { request in
            attempts += 1
            let status = attempts == 1 ? 502 : 200
            return (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: status,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                responseBody
            )
        }
        defer { PokemonBulkPriceURLProtocol.handler = nil }

        let service = PokemonTCGAPIService(
            session: session,
            baseURL: URL(string: "https://pricing.example/v2")!
        )
        let map = try await service.fetchBulkPrices(
            tcgdexSetID: "sv08.5",
            secondarySetID: "sv8pt5"
        )

        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(map.price(for: "sv08.5-001", variant: .normal), 1.25)
    }

    func testSecondarySetMatcherDeclinesAmbiguousParentSubset() {
        let count = PokemonCatalogProviderCardCount(total: 25, official: 25)
        let tcgdex = PokemonCatalogProviderSet(
            id: "30th-c",
            name: "Celebrations Classic Collection",
            cards: [],
            releaseDate: "2021-10-08",
            tcgOnline: "CEL",
            cardCount: count,
            abbreviation: PokemonCatalogProviderAbbreviation(official: "CEL")
        )
        let row = PokemonCatalogProviderDirectoryRow(
            id: "30th-c",
            name: tcgdex.name,
            cardCount: count,
            releaseDate: tcgdex.releaseDate,
            tcgOnline: tcgdex.tcgOnline
        )
        let candidates = [
            PokemonCatalogSecondarySet(
                id: "30th",
                name: "Celebrations",
                ptcgoCode: "CEL",
                releaseDate: "2021-10-08",
                printedTotal: 25,
                total: 25
            ),
            PokemonCatalogSecondarySet(
                id: "30th-c",
                name: "Celebrations Classic Collection",
                ptcgoCode: "CEL",
                releaseDate: "2021-10-08",
                printedTotal: 25,
                total: 25
            )
        ]

        XCTAssertEqual(
            PokemonCatalogSecondarySetMatcher.match(
                tcgdex: tcgdex,
                directoryRow: row,
                candidates: candidates
            ),
            .ambiguous(["30th", "30th-c"])
        )
    }

    func testPokemonBulkResolutionUsesConservativeSecondarySetJoin() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let descriptor = try XCTUnwrap(
            PokemonCatalogRegistry.bundledSeed.descriptor(forProviderSetID: "sv08.5")
        )
        let secondarySet = PokemonCatalogSecondarySet(
            id: "sv8pt5",
            name: descriptor.displayName ?? "Prismatic Evolutions",
            ptcgoCode: descriptor.printedCode,
            releaseDate: descriptor.releaseDate,
            printedTotal: descriptor.officialCount,
            total: descriptor.officialCount
        )
        let source = RecordingPokemonBulkPriceSource(
            map: PokemonBulkPriceMap(valuesByCanonicalKey: [
                PokemonBulkPriceMap.canonicalKey(
                    tcgdexSetID: "sv08.5",
                    cardNumber: "1"
                ): ["normal": 1.25]
            ])
        )
        let secondarySource = RecordingPokemonSecondarySetSource(sets: [secondarySet])
        let fixture = try priceConsistencyFixture(setID: "sv08.5", hasExactPrice: false)
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root),
            pokemonTransport: PriceConsistencyTransport(set: fixture.set, card: fixture.card),
            pokemonPriceSource: source,
            pokemonSecondarySetSource: secondarySource
        )
        let summary = CatalogCardSummary(
            game: .pokemon,
            providerID: "sv08.5-001",
            setID: CatalogSetID(game: .pokemon, providerID: "sv08.5"),
            setName: descriptor.displayName ?? "Prismatic Evolutions",
            setCode: descriptor.printedCode ?? "PRE",
            name: "Eevee",
            collectorNumber: "001",
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: .normal,
            isSoleSlotForCard: true
        )

        var prices: [String: Double] = [:]
        for await update in catalog.sortPriceUpdates(for: [summary]) {
            prices = update.prices
        }

        XCTAssertEqual(prices[summary.id], 1.25)
        let requestedPairs = await source.requestedPairs()
        XCTAssertEqual(requestedPairs, ["sv08.5|sv8pt5"])
        let secondaryRequestCount = await secondarySource.requestCount()
        XCTAssertEqual(secondaryRequestCount, 1)
    }

    func testPokemonSortFallsBackForBulkGapsAndCoalescesColdVariantDetails() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let setID = CatalogSetID(game: .pokemon, providerID: "fixture")
        let source = RecordingPokemonBulkPriceSource(map: PokemonBulkPriceMap(valuesByCardID: [
            "fixture-001": ["normal": 1.25],
            "fixture-002": [:],
            "fixture-004": [:],
            "fixture-005": [:],
            "fixture-006": [:]
        ]))
        let row = try decode(
            TCGdexBrowseSet.self,
            from: #"{"id":"fixture","name":"Fixture Set","tcgOnline":"FIX","cardCount":{"total":6,"official":6}}"#
        )
        let provider = try decode(
            TCGdexSetCatalog.self,
            from: "{\"id\":\"fixture\",\"name\":\"Fixture Set\",\"cards\":[" + (1...6).map {
                let number = String(format: "%03d", $0)
                return "{\"id\":\"fixture-\(number)\",\"localId\":\"\(number)\",\"name\":\"Card\"}"
            }.joined(separator: ",") + "],\"cardCount\":{\"total\":6,\"official\":6}}"
        )

        func detail(
            number: String,
            name: String,
            variantsDetailed: String? = nil,
            pricing: String? = nil
        ) throws -> TCGdexCard {
            let details = variantsDetailed.map { ",\"variants_detailed\":\($0)" } ?? ""
            let cardPricing = pricing.map { ",\"pricing\":\($0)" } ?? ""
            return try decode(TCGdexCard.self, from: """
            {
              "id":"fixture-\(number)","localId":"\(number)","name":"\(name)","image":null,
              "set":{"id":"fixture","name":"Fixture Set","cardCount":{"total":6,"official":6}},
              "variants":{"firstEdition":false,"holo":false,"normal":true,"reverse":true,"wPromo":false}
              \(cardPricing)\(details)
            }
            """)
        }

        let cards = [
            "fixture-001": try detail(
                number: "001",
                name: "Partial Bulk",
                variantsDetailed: #"""
                [
                  {"type":"normal"},
                  {"type":"reverse","pricing":{"tcgplayer":{"reverse-holofoil":{"marketPrice":3.75}}}}
                ]
                """#
            ),
            "fixture-002": try detail(
                number: "002",
                name: "Empty Bulk",
                variantsDetailed: #"""
                [
                  {"type":"normal","pricing":{"tcgplayer":{"normal":{"marketPrice":0.55}}}},
                  {"type":"reverse","pricing":{"tcgplayer":{"reverse-holofoil":{"marketPrice":0.88}}}}
                ]
                """#
            ),
            "fixture-003": try detail(
                number: "003",
                name: "Missing Bulk",
                variantsDetailed: #"""
                [{"type":"normal","pricing":{"tcgplayer":{"normal":{"marketPrice":2.0}}}}]
                """#
            ),
            "fixture-004": try detail(
                number: "004",
                name: "Confirmed Gap",
                pricing: #"{"tcgplayer":{}}"#
            ),
            "fixture-005": try detail(number: "005", name: "Unknown Price"),
            "fixture-006": try detail(number: "006", name: "Failed Price")
        ]
        let transport = FakePokemonBrowseTransport(
            rows: [row],
            sets: ["fixture": provider],
            cards: cards,
            failingCardIDs: ["fixture-006"],
            cardDelayNanoseconds: 20_000_000
        )
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
            pokemonTransport: transport,
            pokemonPriceSource: source,
            checklistStore: PokemonChecklistStore(
                root: root.appendingPathComponent("checklists"),
                bundle: nil
            )
        )

        func summary(
            _ number: String,
            _ name: String,
            _ variant: PhysicalVariant
        ) -> CatalogCardSummary {
            CatalogCardSummary(
                game: .pokemon,
                providerID: "fixture-\(number)",
                setID: setID,
                setName: "Fixture Set",
                setCode: "FIX",
                name: name,
                collectorNumber: number,
                thumbnailURL: nil,
                imageURL: nil,
                masterSetVariant: variant,
                isSoleSlotForCard: false
            )
        }

        let summaries = [
            summary("001", "Partial Bulk", .normal),
            summary("001", "Partial Bulk", .reverse),
            summary("002", "Empty Bulk", .normal),
            summary("002", "Empty Bulk", .reverse),
            summary("003", "Missing Bulk", .normal),
            summary("004", "Confirmed Gap", .normal),
            summary("005", "Unknown Price", .normal),
            summary("006", "Failed Price", .normal)
        ]

        let pagesRoot = root.appendingPathComponent("pages")
        let priceCache = CatalogCacheStore(root: pagesRoot)
        await priceCache.storeSortPrices([
            summaries[5].id: SortPriceHint(price: 77, checkedAt: .distantPast),
            summaries[7].id: SortPriceHint(price: 88, checkedAt: .distantPast)
        ], for: setID.id)
        let sortPriceDirectory = pagesRoot.appendingPathComponent(
            "SortPrices",
            isDirectory: true
        )
        let cachedFiles = try FileManager.default.contentsOfDirectory(
            at: sortPriceDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let cachedFile = try XCTUnwrap(cachedFiles.first)
        var envelope = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: cachedFile)) as? [String: Any]
        )
        envelope["storedAt"] = 0.0
        try JSONSerialization.data(withJSONObject: envelope)
            .write(to: cachedFile, options: .atomic)

        var latest = CatalogPriceUpdate(prices: [:], resolvedIDs: [], unresolvedIDs: [])
        var showedExactQuoteBeforeBulk = false
        for await update in catalog.sortPriceUpdates(for: summaries) {
            if update.prices[summaries[1].id] == 3.75, update.prices[summaries[0].id] == nil {
                showedExactQuoteBeforeBulk = true
            }
            latest = update
        }

        XCTAssertTrue(showedExactQuoteBeforeBulk)
        XCTAssertEqual(latest.prices[summaries[0].id], 1.25)
        XCTAssertEqual(latest.prices[summaries[1].id], 3.75)
        XCTAssertEqual(latest.prices[summaries[2].id], 0.55)
        XCTAssertEqual(latest.prices[summaries[3].id], 0.88)
        XCTAssertEqual(latest.prices[summaries[4].id], 2.0)
        XCTAssertTrue(latest.resolvedIDs.contains(summaries[5].id))
        XCTAssertTrue(latest.unresolvedIDs.contains(summaries[6].id))
        XCTAssertTrue(latest.unresolvedIDs.contains(summaries[7].id))
        XCTAssertEqual(latest.resolvedIDs.count, 6)
        XCTAssertEqual(latest.unresolvedIDs.count, 2)
        XCTAssertNil(latest.prices[summaries[5].id])
        XCTAssertEqual(latest.prices[summaries[7].id], 88,
            "A failed check retains its stale ordering hint without resolving the slot")

        let requestedSetIDs = await source.requestedSetIDs()
        XCTAssertEqual(requestedSetIDs, ["fixture"])
        let requestCounts = await transport.requestCounts()
        XCTAssertEqual(requestCounts.card, 6)
    }

    func testSealedPageCacheRetainsSavedPageAndFreshness() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let product = SealedProductSummary(
            id: "sealed-1",
            name: "Booster Box",
            setName: "Example Set",
            variantID: "sealed",
            marketPriceUSD: 120,
            updatedAt: .now,
            imageURL: URL(string: "https://example.com/product.jpg"),
            tcgplayerProductID: "123"
        )
        let key = CatalogCacheStore.sealedPageKey(game: .pokemon, setID: "example", query: nil, offset: 0)
        let writer = CatalogCacheStore(root: root)
        await writer.storeSealedProductPage(
            CatalogPage(items: [product], nextCursor: "1"),
            for: key
        )

        let reader = CatalogCacheStore(root: root)
        let saved = await reader.sealedProductPage(for: key)

        XCTAssertEqual(saved?.value.items, [product])
        XCTAssertEqual(saved?.value.nextCursor, "1")
        XCTAssertTrue(saved?.isFresh == true)
    }

    func testCatalogSetOrderingIsNewestFirstByReleaseOrder() {
        let older = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "older"),
            name: "Older",
            code: "OLD",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 1,
            releaseDate: nil,
            sortRank: 10
        )
        let newer = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "newer"),
            name: "Newer",
            code: "NEW",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 1,
            releaseDate: nil,
            sortRank: 20
        )

        XCTAssertEqual(
            CatalogSetOrdering.newestFirst([older, newer]).map(\.id),
            [newer.id, older.id]
        )
    }

    func testCatalogSetOrderingIsOldestFirstThroughOrdered() {
        let older = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "older"),
            name: "Older",
            code: "OLD",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 1,
            releaseDate: nil,
            sortRank: 10
        )
        let newer = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "newer"),
            name: "Newer",
            code: "NEW",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 1,
            releaseDate: nil,
            sortRank: 20
        )

        XCTAssertEqual(
            CatalogSetOrdering.ordered(
                [newer, older],
                by: .oldestFirst,
                ownership: CatalogOwnershipIndex(rows: [])
            ).map(\.id),
            [older.id, newer.id]
        )
    }

    func testCatalogSetOrderingUsesDatesAcrossBundledAndScannerRankScales() throws {
        func set(_ id: String, date: String, rank: Int) throws -> CatalogSet {
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: id),
                name: id, code: id, logoURL: nil, symbolURL: nil, cardCount: 1,
                releaseDate: try XCTUnwrap(FlexibleDate.parse(date)), sortRank: rank
            )
        }
        let ascended = try set("me02.5", date: "2026-01-30", rank: 214)
        let celebration = try set("30th", date: "2026-09-16", rank: 22)
        let classic = try set("30th-c", date: "2026-09-16", rank: 23)
        let sets = [ascended, celebration, classic]

        let newest = CatalogSetOrdering.newestFirst(sets)
        XCTAssertEqual(newest.map(\.id), [classic.id, celebration.id, ascended.id])
        XCTAssertEqual(
            CatalogSetListGrouping.groups(for: newest, sort: .newestFirst).first?.sets.map(\.id),
            [classic.id, celebration.id, ascended.id]
        )
        XCTAssertEqual(
            CatalogSetOrdering.oldestFirst(sets).map(\.id),
            [ascended.id, celebration.id, classic.id]
        )
    }

    func testCatalogSetOrderingKeepsUndatedSetsTogetherAndUsesRankFallback() throws {
        func set(_ id: String, date: Date?, rank: Int) -> CatalogSet {
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: id),
                name: id, code: id, logoURL: nil, symbolURL: nil, cardCount: 1,
                releaseDate: date, sortRank: rank
            )
        }
        let dated = set("dated", date: try XCTUnwrap(FlexibleDate.parse("2026-09-16")), rank: 22)
        let earlier = set("earlier", date: nil, rank: 10)
        let later = set("later", date: nil, rank: 214)
        let sets = [later, dated, earlier]

        XCTAssertEqual(CatalogSetOrdering.newestFirst(sets).map(\.id), [dated.id, later.id, earlier.id])
        XCTAssertEqual(CatalogSetOrdering.oldestFirst(sets).map(\.id), [dated.id, earlier.id, later.id])
    }

    func testCatalogSetOrderingUsesStableIDForEqualReleaseRanks() {
        let beta = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "beta"),
            name: "Beta",
            code: "BET",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 1,
            releaseDate: nil,
            sortRank: 20
        )
        let alpha = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "alpha"),
            name: "Alpha",
            code: "ALP",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 1,
            releaseDate: nil,
            sortRank: 20
        )

        XCTAssertEqual(
            CatalogSetOrdering.newestFirst([beta, alpha]).map(\.id),
            [alpha.id, beta.id]
        )
    }

    func testCatalogSetOrderingReleaseRailUsesDatedSetsAndOneGameMayFillRail() {
        let now = Date(timeIntervalSince1970: 2_000 * 86_400)
        func set(
            game: CardGame,
            id: String,
            daysFromNow: Int,
            cardCount: Int? = 20,
            sortRank: Int = 0
        ) -> CatalogSet {
            CatalogSet(
                catalogID: CatalogSetID(game: game, providerID: id),
                name: id,
                code: id.prefix(3).uppercased(),
                logoURL: nil,
                symbolURL: nil,
                cardCount: cardCount,
                releaseDate: now.addingTimeInterval(TimeInterval(daysFromNow) * 86_400),
                sortRank: sortRank
            )
        }

        let pokemonNewest = set(game: .pokemon, id: "pokemon-newest", daysFromNow: -1)
        let pokemonSecond = set(game: .pokemon, id: "pokemon-second", daysFromNow: -2)
        let pokemonThird = set(game: .pokemon, id: "pokemon-third", daysFromNow: -3)
        let magicOlder = set(game: .magic, id: "magic-older", daysFromNow: -4)
        let tooSmall = set(game: .magic, id: "too-small", daysFromNow: -1, cardCount: 9)
        let future = set(game: .magic, id: "future", daysFromNow: 1)
        let outsideWindow = set(
            game: .magic,
            id: "outside-window",
            daysFromNow: -46
        )
        let exactWindowEdge = set(
            game: .magic,
            id: "exact-window-edge",
            daysFromNow: -45
        )

        let rail = CatalogSetOrdering.releaseRail(
            from: [
                .pokemon: [pokemonNewest, pokemonSecond, pokemonThird],
                .magic: [magicOlder, tooSmall, future, outsideWindow, exactWindowEdge]
            ],
            now: now
        )

        XCTAssertEqual(rail.title, "Just released")
        XCTAssertTrue(rail.showsNewBadges)
        XCTAssertEqual(
            rail.sets.map(\.id),
            [pokemonNewest.id, pokemonSecond.id, pokemonThird.id]
        )
        XCTAssertFalse(rail.sets.contains(tooSmall))
        XCTAssertFalse(rail.sets.contains(future))
        XCTAssertFalse(rail.sets.contains(outsideWindow))

        let edgeRail = CatalogSetOrdering.releaseRail(
            from: [.magic: [exactWindowEdge]],
            now: now
        )
        XCTAssertEqual(edgeRail.sets.map(\.id), [exactWindowEdge.id])

        let minimumRailCount = set(
            game: .magic,
            id: "minimum-rail-count",
            daysFromNow: -1,
            cardCount: CatalogSetOrdering.minimumRailCardCount
        )
        let minimumRail = CatalogSetOrdering.releaseRail(
            from: [.magic: [tooSmall, minimumRailCount]],
            now: now
        )
        XCTAssertEqual(minimumRail.sets.map(\.id), [minimumRailCount.id])

        let recoveredFromZeroBreakdown = set(
            game: .pokemon,
            id: "recovered-from-zero-breakdown",
            daysFromNow: -1,
            cardCount: 69
        )
        let recoveredRail = CatalogSetOrdering.releaseRail(
            from: [.pokemon: [recoveredFromZeroBreakdown]],
            now: now
        )
        XCTAssertEqual(recoveredRail.sets.map(\.id), [recoveredFromZeroBreakdown.id])
        XCTAssertEqual(magicOlder.game, .magic)
    }

    func testCatalogSetOrderingNewBadgeIsNilSafeAndUses45DayWindow() {
        let now = Date(timeIntervalSince1970: 2_000 * 86_400)
        func set(releasedAt: Date?) -> CatalogSet {
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: UUID().uuidString),
                name: "Fixture",
                code: "FIX",
                logoURL: nil,
                symbolURL: nil,
                cardCount: nil,
                releaseDate: releasedAt,
                sortRank: 1
            )
        }

        XCTAssertTrue(
            CatalogSetOrdering.isNew(
                set(releasedAt: now.addingTimeInterval(-45 * 86_400)),
                now: now
            )
        )
        XCTAssertTrue(
            CatalogSetOrdering.isNew(
                set(releasedAt: now.addingTimeInterval(-44 * 86_400)),
                now: now
            )
        )
        XCTAssertFalse(
            CatalogSetOrdering.isNew(
                set(releasedAt: now.addingTimeInterval(-45 * 86_400 - 1)),
                now: now
            )
        )
        XCTAssertFalse(
            CatalogSetOrdering.isNew(
                set(releasedAt: now.addingTimeInterval(1)),
                now: now
            )
        )
        XCTAssertFalse(CatalogSetOrdering.isNew(set(releasedAt: nil), now: now))
    }

    func testCatalogSetListMostCompleteSortLeavesUnknownTotalsLast() {
        let complete = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "complete"),
            name: "Complete",
            code: "CMP",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 1,
            releaseDate: nil,
            sortRank: 1
        )
        let unknown = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "unknown"),
            name: "Unknown",
            code: "UNK",
            logoURL: nil,
            symbolURL: nil,
            cardCount: nil,
            releaseDate: nil,
            sortRank: 500
        )
        let card = CollectedCard(
            collectionKey: "catalog-list-complete",
            game: .pokemon,
            providerID: "complete-001",
            name: "Card",
            setName: "Complete",
            setCode: "CMP",
            cardNumber: "001",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: .normal,
            variantResolution: .userConfirmed
        )
        let ownership = CatalogOwnershipIndex([card])

        XCTAssertEqual(
            CatalogSetOrdering.ordered(
                [unknown, complete],
                by: .mostComplete,
                ownership: ownership
            ).map(\.id),
            [complete.id, unknown.id]
        )
    }

    func testCatalogSetStartedFilterIncludesOwnedSetWithUnknownTotal() {
        let started = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "started"),
            name: "Started",
            code: "START",
            logoURL: nil,
            symbolURL: nil,
            cardCount: nil,
            releaseDate: nil,
            sortRank: 1
        )
        let unstarted = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "unstarted"),
            name: "Unstarted",
            code: "EMPTY",
            logoURL: nil,
            symbolURL: nil,
            cardCount: nil,
            releaseDate: nil,
            sortRank: 2
        )
        let card = CollectedCard(
            collectionKey: "catalog-list-started",
            game: .pokemon,
            providerID: "started-001",
            name: "Started card",
            setName: "Started",
            setCode: "START",
            cardNumber: "001",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: .normal,
            variantResolution: .userConfirmed
        )
        let ownership = CatalogOwnershipIndex([card])

        let visible = [started, unstarted].filter {
            CatalogSetListFilter.started.includes($0, ownership: ownership)
        }

        XCTAssertEqual(visible.map(\.id), [started.id])
        XCTAssertEqual(ownership.progress(for: started).owned, 1)
        XCTAssertNil(ownership.progress(for: started).fraction)
    }

    func testCatalogSetOrderingMostCompleteIsStrictlyDescendingAcrossKnownFractions() {
        func set(_ providerID: String, _ code: String, cardCount: Int?) -> CatalogSet {
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: providerID),
                name: providerID,
                code: code,
                logoURL: nil,
                symbolURL: nil,
                cardCount: cardCount,
                releaseDate: nil,
                sortRank: 1
            )
        }

        func card(_ index: Int, code: String, setName: String) -> CollectedCard {
            CollectedCard(
                collectionKey: "ordering-\(code)-\(index)",
                game: .pokemon,
                providerID: "\(code)-\(index)",
                name: "Card \(index)",
                setName: setName,
                setCode: code,
                cardNumber: String(format: "%03d", index),
                rarity: nil,
                imageURL: nil,
                thumbnailURL: nil,
                variant: .normal,
                variantResolution: .userConfirmed
            )
        }

        let complete = set("complete", "CMP", cardCount: 4)
        let half = set("half", "HAF", cardCount: 4)
        let quarter = set("quarter", "QTR", cardCount: 4)
        let unknown = set("unknown", "UNK", cardCount: nil)
        let ownership = CatalogOwnershipIndex([
            card(1, code: "CMP", setName: "complete"),
            card(2, code: "CMP", setName: "complete"),
            card(3, code: "CMP", setName: "complete"),
            card(4, code: "CMP", setName: "complete"),
            card(1, code: "HAF", setName: "half"),
            card(2, code: "HAF", setName: "half"),
            card(1, code: "QTR", setName: "quarter")
        ])

        let ordered = CatalogSetOrdering.ordered(
            [unknown, quarter, half, complete],
            by: .mostComplete,
            ownership: ownership
        )
        let fractions = ordered.map { ownership.progress(for: $0).fraction ?? -1 }

        XCTAssertEqual(ordered.map(\.id), [complete.id, half.id, quarter.id, unknown.id])
        XCTAssertTrue(zip(fractions, fractions.dropFirst()).allSatisfy { $0 > $1 })
    }

    func testMasterCountTreatsAllZeroVariationBreakdownAsUnpublished() throws {
        let zeroBreakdown = try decode(TCGdexCardCount.self, from: """
        {"total":200,"official":200,"normal":0,"holo":0,"reverse":0}
        """)
        XCTAssertEqual(
            PokemonMasterSetDefinition.masterCount(
                cardCount: zeroBreakdown,
                setName: "Black and White",
                printRun: nil
            ),
            200
        )

        let reverseOnly = try decode(TCGdexCardCount.self, from: """
        {"total":20,"official":20,"normal":0,"holo":0,"reverse":5}
        """)
        XCTAssertEqual(
            PokemonMasterSetDefinition.masterCount(
                cardCount: reverseOnly,
                setName: "Fixture",
                printRun: nil
            ),
            5
        )

        let publishedBreakdown = try decode(TCGdexCardCount.self, from: """
        {"total":24,"official":24,"normal":40,"holo":0,"reverse":72}
        """)
        XCTAssertEqual(
            PokemonMasterSetDefinition.masterCount(
                cardCount: publishedBreakdown,
                setName: "Prismatic Evolutions",
                printRun: nil
            ),
            112
        )

        let firstEdition = try decode(TCGdexCardCount.self, from: """
        {"total":69,"official":69,"normal":0,"holo":0,"reverse":0,"firstEd":42}
        """)
        XCTAssertEqual(
            PokemonMasterSetDefinition.masterCount(
                cardCount: firstEdition,
                setName: "Base Set",
                printRun: .firstEdition
            ),
            42
        )

        let baseUnlimited = try decode(TCGdexCardCount.self, from: """
        {"total":2,"official":2,"normal":0,"holo":0,"reverse":0}
        """)
        XCTAssertEqual(
            PokemonMasterSetDefinition.masterCount(
                cardCount: baseUnlimited,
                setName: "Base Set",
                printRun: .unlimited
            ),
            1
        )
    }

    func testSetDirectoryExcludesStandalonePromoRows() throws {
        for id in ["rc", "sp", "wp"] {
            let row = try decode(TCGdexBrowseSet.self, from: """
            {"id":"\(id)","name":"\(id.uppercased())","cardCount":{"total":1,"official":1}}
            """)
            XCTAssertFalse(PokemonMasterSetDefinition.includesInSetDirectory(row))
        }

        let normal = try decode(TCGdexBrowseSet.self, from: """
        {"id":"fixture","name":"A normal set","cardCount":null}
        """)
        XCTAssertTrue(PokemonMasterSetDefinition.includesInSetDirectory(normal))
    }

    func testCatalogSetOrderingMostCompleteUsesStableReleaseAndIDTies() {
        func set(_ providerID: String, sortRank: Int) -> CatalogSet {
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: providerID),
                name: providerID,
                code: providerID.uppercased(),
                logoURL: nil,
                symbolURL: nil,
                cardCount: 1,
                releaseDate: nil,
                sortRank: sortRank
            )
        }

        let older = set("older", sortRank: 10)
        let beta = set("beta", sortRank: 20)
        let alpha = set("alpha", sortRank: 20)
        let ownership = CatalogOwnershipIndex(rows: [])

        XCTAssertEqual(
            CatalogSetOrdering.ordered(
                [older, beta, alpha],
                by: .mostComplete,
                ownership: ownership
            ).map(\.id),
            [alpha.id, beta.id, older.id]
        )
    }

    func testCatalogSetOrderingMostCompleteUsesChecklistCompletionIndex() {
        func set(_ providerID: String) -> CatalogSet {
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: providerID),
                name: providerID,
                code: providerID.uppercased(),
                logoURL: nil,
                symbolURL: nil,
                cardCount: 99,
                releaseDate: nil,
                sortRank: 1
            )
        }

        let lower = set("lower")
        let higher = set("higher")
        let index = CatalogSetCompletionIndex(
            completions: [
                lower.id: SetCompletion(owned: 1, total: 2, unit: "variations"),
                higher.id: SetCompletion(owned: 2, total: 3, unit: "variations")
            ],
            tier: .standard
        )

        XCTAssertEqual(
            CatalogSetOrdering.ordered(
                [lower, higher],
                by: .mostComplete,
                ownership: CatalogOwnershipIndex(rows: []),
                completions: index,
                tier: .standard
            ).map(\.id),
            [higher.id, lower.id]
        )
    }

    func testCatalogSetOrderingNameAToZUsesNameThenStableID() {
        func set(_ providerID: String, name: String) -> CatalogSet {
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: providerID),
                name: name,
                code: providerID.uppercased(),
                logoURL: nil,
                symbolURL: nil,
                cardCount: 1,
                releaseDate: nil,
                sortRank: 1
            )
        }

        let beta = set("beta", name: "Alpha")
        let alpha = set("alpha", name: "Alpha")
        let zeta = set("zeta", name: "Zeta")

        XCTAssertEqual(
            CatalogSetOrdering.ordered(
                [zeta, beta, alpha],
                by: .nameAToZ,
                ownership: CatalogOwnershipIndex(rows: [])
            ).map(\.id),
            [alpha.id, beta.id, zeta.id]
        )
    }

    func testCatalogSetListGroupingLeavesNonChronologicalSortUnlabeled() {
        let sets = [
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: "dated"),
                name: "Dated",
                code: "DAT",
                logoURL: nil,
                symbolURL: nil,
                cardCount: 1,
                releaseDate: Date(timeIntervalSince1970: 1_700_000_000),
                sortRank: 1
            ),
            CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: "earlier"),
                name: "Earlier",
                code: "EAR",
                logoURL: nil,
                symbolURL: nil,
                cardCount: 1,
                releaseDate: nil,
                sortRank: 2
            )
        ]

        let groups = CatalogSetListGrouping.groups(for: sets, sort: .mostComplete)

        XCTAssertEqual(groups.count, 1)
        XCTAssertNil(groups[0].title)
        XCTAssertEqual(groups[0].sets.map(\.id), sets.map(\.id))
    }

    func testCatalogSetListGroupingPlacesUnknownReleaseDatesLast() {
        let dated = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "dated"),
            name: "Dated",
            code: "DAT",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 1,
            releaseDate: Date(timeIntervalSince1970: 1_700_000_000),
            sortRank: 1
        )
        let undated = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "undated"),
            name: "Undated",
            code: "UND",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 1,
            releaseDate: nil,
            sortRank: 2
        )

        let ordered = CatalogSetOrdering.oldestFirst([dated, undated])
        let groups = CatalogSetListGrouping.groups(for: ordered, sort: .oldestFirst)

        XCTAssertEqual(ordered.map(\.id), [dated.id, undated.id])
        XCTAssertEqual(groups.last?.title, "Release Date Unknown")
        XCTAssertEqual(groups.last?.sets.map(\.id), [undated.id])
    }

    func testCatalogSetOrderingReleaseRailFallsBackToCatalogOrderWithoutBadging() {
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "only"),
            name: "Only set",
            code: "ONLY",
            logoURL: nil,
            symbolURL: nil,
            cardCount: nil,
            releaseDate: nil,
            sortRank: 1
        )

        let rail = CatalogSetOrdering.releaseRail(from: [.pokemon: [set]])
        XCTAssertEqual(rail.title, "Recent sets")
        XCTAssertFalse(rail.showsNewBadges)
        XCTAssertEqual(rail.sets.map(\.id), [set.id])
        XCTAssertTrue(CatalogSetOrdering.releaseRail(from: [:]).sets.isEmpty)
    }

    @MainActor
    func testReleaseRailCacheIsReadByTheNextBrowseModel() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CatalogReleaseRailCache(url: root.appendingPathComponent("rail.json"))
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "fresh"),
            name: "Fresh set",
            code: "FRSH",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 120,
            releaseDate: .now.addingTimeInterval(-86_400),
            sortRank: 1
        )

        XCTAssertTrue(BrowseViewModel(catalog: EmptyBrowseCatalog(),
                                      releaseRailCache: cache).cachedReleaseRailSets.isEmpty)
        cache.store([set])
        let model = BrowseViewModel(catalog: EmptyBrowseCatalog(), releaseRailCache: cache)
        XCTAssertEqual(model.cachedReleaseRailSets, [set])

        // An unchanged live rail must not rewrite the file.
        try FileManager.default.removeItem(at: cache.url)
        XCTAssertNil(model.rememberReleaseRail([set]))
        XCTAssertNil(cache.load())

        let renamed = CatalogSet(
            catalogID: set.catalogID, name: "Renamed set", code: set.code, logoURL: nil, symbolURL: nil,
            cardCount: set.cardCount, releaseDate: set.releaseDate, sortRank: set.sortRank
        )
        let write = try XCTUnwrap(model.rememberReleaseRail([renamed]))
        XCTAssertEqual(model.cachedReleaseRailSets, [renamed])
        await write.value
        XCTAssertEqual(cache.load(), [renamed])
        XCTAssertEqual(BrowseViewModel(catalog: EmptyBrowseCatalog(),
                                      releaseRailCache: cache).cachedReleaseRailSets, [renamed])
    }

    @MainActor
    func testBrowseModelWithoutReleaseRailCacheStartsEmpty() {
        XCTAssertTrue(BrowseViewModel(catalog: EmptyBrowseCatalog()).cachedReleaseRailSets.isEmpty)
    }

    func testSealedSetOrderingUsesReleaseDateNewestFirst() {
        let older = SealedSetSummary(
            id: "older",
            name: "Older Set",
            sealedCount: 1,
            game: .pokemon,
            releaseDate: Date(timeIntervalSince1970: 100)
        )
        let newer = SealedSetSummary(
            id: "newer",
            name: "Newer Set",
            sealedCount: 1,
            game: .pokemon,
            releaseDate: Date(timeIntervalSince1970: 200)
        )
        let undated = SealedSetSummary(
            id: "undated",
            name: "Undated Set",
            sealedCount: 1,
            game: .pokemon,
            releaseDate: nil
        )

        XCTAssertEqual(
            SealedSetOrdering.newestFirst([older, undated, newer]).map(\.id),
            [newer.id, older.id, undated.id]
        )
    }

    @MainActor
    func testSealedSearchReadsCachedResultsWithoutCredentials() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let product = SealedProductSummary(
            id: "cached-sealed-1",
            name: "Cached Booster Box",
            setName: "Example Set",
            variantID: "sealed",
            marketPriceUSD: 100,
            updatedAt: .now,
            imageURL: nil,
            tcgplayerProductID: nil
        )
        let cache = CatalogCacheStore(root: root)
        let key = CatalogCacheStore.sealedPageKey(
            game: .pokemon,
            setID: nil,
            query: "box",
            offset: 0
        )
        await cache.storeSealedProductPage(
            CatalogPage(items: [product], nextCursor: nil),
            for: key
        )
        let client = RecordingJustTCGProviding()
        let model = SealedBrowseModel(
            client: client,
            cache: cache,
            isConfigured: { false }
        )

        await model.search(query: "box")

        XCTAssertEqual(model.searchLanes[.pokemon]?.products, [product])
        let requestCount = await client.sealedSearchCount()
        XCTAssertEqual(requestCount, 0)
    }

    @MainActor
    func testSealedSetupStateUsesRequestedGamesWhenOfflineLorcanaIsAvailable() async throws {
        let registry = CardGameRegistry(descriptors: ([CardGame.pokemon, .magic, .lorcana]).enumerated().map {
            .init(game: $0.element, displayName: $0.element.label, sortOrder: $0.offset, capabilities: [.browse, .sealed])
        })
        for game: CardGame? in [.pokemon, .magic, .lorcana, nil] {
            let root = try makeTemporaryCacheDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let client = RecordingJustTCGProviding()
            let sealed = SealedBrowseModel(client: client, gameRegistry: registry,
                cache: CatalogCacheStore(root: root), isConfigured: { false })
            let model = BrowseViewModel(catalog: EmptyBrowseCatalog(gameRegistry: registry),
                sealedModel: sealed, initialGame: game)
            model.searchText = "box"
            let settled = await waitUntil {
                model.lanes.count == model.searchGames.count
                    && model.lanes.values.allSatisfy { !$0.isLoading }
                    && sealed.searchLanes.values.allSatisfy { !$0.isLoading }
                    && model.searchState != .loading
            }
            XCTAssertTrue(settled)
            XCTAssertEqual(model.searchState, .empty(needsSealedSetup: game != .lorcana))
            let requested = await client.sealedSearchGames()
            XCTAssertTrue(requested.allSatisfy { $0 == .lorcana })
            model.suspendSearch()
        }
    }

    @MainActor
    func testSealedSearchPopulatesOneLanePerGameAndHonorsMinimumQueryLength() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pokemonProduct = SealedProductSummary(
            id: "pokemon-sealed-1",
            name: "Pokémon Booster Box",
            setName: "Example Pokémon Set",
            variantID: "sealed",
            marketPriceUSD: 120,
            updatedAt: nil,
            imageURL: nil,
            tcgplayerProductID: nil
        )
        let magicProduct = SealedProductSummary(
            id: "magic-sealed-1",
            name: "Magic Booster Box",
            setName: "Example Magic Set",
            variantID: "sealed",
            marketPriceUSD: 90,
            updatedAt: nil,
            imageURL: nil,
            tcgplayerProductID: nil
        )
        let client = RecordingJustTCGProviding(productsByGame: [
            .pokemon: [pokemonProduct],
            .magic: [magicProduct]
        ])
        let model = SealedBrowseModel(
            client: client,
            cache: CatalogCacheStore(root: root),
            isConfigured: { true }
        )

        await model.search(query: "b")
        XCTAssertTrue(model.searchLanes.isEmpty)
        let shortQueryRequestCount = await client.sealedSearchCount()
        XCTAssertEqual(shortQueryRequestCount, 0)

        await model.search(query: "box")

        XCTAssertEqual(model.searchLanes[.pokemon]?.products, [pokemonProduct])
        XCTAssertEqual(model.searchLanes[.magic]?.products, [magicProduct])
        let searchedGames = await client.sealedSearchGames()
        XCTAssertEqual(Set(searchedGames), Set(CardGameRegistry.standard.games(supporting: .browse)))
    }

    @MainActor
    func testSealedSearchCanLoadOnlyTheSelectedGame() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = RecordingJustTCGProviding()
        let model = SealedBrowseModel(
            client: client,
            cache: CatalogCacheStore(root: root),
            isConfigured: { true }
        )

        await model.search(query: "box", games: [.magic])

        XCTAssertEqual(Set(model.searchLanes.keys), Set([CardGame.magic]))
        let searchedGames = await client.sealedSearchGames()
        XCTAssertEqual(searchedGames, [.magic])
    }

    func testSealedProviderQueryFoldsApostrophesAndDropsStandalonePunctuation() {
        XCTAssertEqual(CardNameSearch.sealedProviderQuery("sam\u{2019}s club"), "sam's club")
        XCTAssertEqual(CardNameSearch.sealedProviderQuery("Sam's Club"), "sam's club")
        XCTAssertEqual(CardNameSearch.sealedProviderQuery("  N\u{2019}s   Plan "), "n's plan")
        XCTAssertEqual(CardNameSearch.sealedProviderQuery("Pikachu, Mini Tin"), "pikachu mini tin")
        XCTAssertEqual(CardNameSearch.sealedProviderQuery("sams"), "sams")
        XCTAssertEqual(CardNameSearch.sealedProviderQuery("'''"), "")
    }

    @MainActor
    func testSealedSearchPreservesApostrophesAndSkipsPunctuationOnlyQueries() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = RecordingJustTCGProviding()
        let model = SealedBrowseModel(
            client: client,
            cache: CatalogCacheStore(root: root),
            isConfigured: { true }
        )

        await model.search(query: "'''", games: [.pokemon])
        let emptyQueries = await client.sealedSearchQueries()
        XCTAssertTrue(emptyQueries.isEmpty)

        await model.search(query: "sam\u{2019}s club", games: [.pokemon])
        let queries = await client.sealedSearchQueries()
        XCTAssertEqual(queries, ["sam's club"])
    }

    @MainActor
    func testBrowseViewModelForwardsApostropheSealedQuery() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sealedClient = RecordingJustTCGProviding()
        let sealedModel = SealedBrowseModel(
            client: sealedClient,
            cache: CatalogCacheStore(root: root),
            isConfigured: { true }
        )
        let catalog = EmptyBrowseCatalog()
        let model = BrowseViewModel(catalog: catalog, sealedModel: sealedModel, initialGame: .pokemon)

        model.searchText = "sam\u{2019}s club"
        let started = await waitUntil {
            let count = await sealedClient.sealedSearchCount()
            return count == 1
        }
        XCTAssertTrue(started)
        let queries = await sealedClient.sealedSearchQueries()
        XCTAssertEqual(queries, ["sam's club"])
        model.suspendSearch()
    }

    @MainActor
    func testBrowseSearchDebouncesBeforeStartingBothSearchLanes() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sealedClient = RecordingJustTCGProviding()
        let sealedModel = SealedBrowseModel(
            client: sealedClient,
            cache: CatalogCacheStore(root: root),
            isConfigured: { true }
        )
        let catalog = EmptyBrowseCatalog()
        let model = BrowseViewModel(catalog: catalog, sealedModel: sealedModel)

        model.searchText = "box"
        try await Task.sleep(for: .milliseconds(150))
        let earlyCardSearchCount = await catalog.searchCount()
        let earlySealedSearchCount = await sealedClient.sealedSearchCount()
        XCTAssertEqual(earlyCardSearchCount, 0)
        XCTAssertEqual(earlySealedSearchCount, 0)

        let bothSearchesStarted = await waitUntil {
            let cardCount = await catalog.searchCount()
            let sealedCount = await sealedClient.sealedSearchCount()
            return cardCount == CardGameRegistry.standard.games(supporting: .browse).count
                && sealedCount == CardGameRegistry.standard.games(supporting: .browse).count
        }
        XCTAssertTrue(bothSearchesStarted)

        let cardSearchCount = await catalog.searchCount()
        let sealedSearchCount = await sealedClient.sealedSearchCount()
        XCTAssertEqual(cardSearchCount, CardGameRegistry.standard.games(supporting: .browse).count)
        XCTAssertEqual(sealedSearchCount, CardGameRegistry.standard.games(supporting: .browse).count)
    }

    @MainActor
    func testBrowseTwoCharacterSearchCompletesEveryLane() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = HeldBrowseSearchProvider()
        let sealed = SealedBrowseModel(client: provider, gameRegistry: provider.gameRegistry,
                                       cache: CatalogCacheStore(root: root),
                                       isConfigured: { true })
        let model = BrowseViewModel(catalog: provider, sealedModel: sealed)
        let games = model.searchGames

        model.searchText = "p"
        try await Task.sleep(for: .milliseconds(150))
        let singleCharacterRequests = await provider.requestCount
        XCTAssertEqual(singleCharacterRequests, 0)
        model.searchText = "pi"
        let started = await waitUntil { await provider.requestCount == games.count * 2 }
        XCTAssertTrue(started, "Both result kinds must start for every game after the second letter")

        // Complete the lanes in reverse order, including fast local results
        // while other providers are still suspended.
        for game in games.reversed() {
            await provider.finish(query: "pi", game: game)
            let published = await waitUntil {
                model.searchResults.filter { $0.game == game }.count == 2
            }
            XCTAssertTrue(published, "A fast lane must publish without waiting for another provider")
        }
        XCTAssertEqual(model.searchResults.count, games.count * 2)
        XCTAssertEqual(model.searchState, .results(hasFailures: false))
    }

    @MainActor
    func testBrowseSearchReplacementAndClearIgnoreLateProviderCompletions() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = HeldBrowseSearchProvider()
        let sealed = SealedBrowseModel(client: provider, gameRegistry: provider.gameRegistry,
                                       cache: CatalogCacheStore(root: root),
                                       isConfigured: { true })
        let model = BrowseViewModel(catalog: provider, sealedModel: sealed)
        let laneCount = model.searchGames.count * 2

        model.searchText = "pi"
        let firstStarted = await waitUntil { await provider.requestCount == laneCount }
        XCTAssertTrue(firstStarted)
        model.searchText = "pik"
        let replacementStarted = await waitUntil { await provider.requestCount == laneCount * 2 }
        XCTAssertTrue(replacementStarted, "Replacing a query must not wait for cancelled providers")
        await provider.finish(query: "pik")
        let replacementPublished = await waitUntil { model.searchResults.count == laneCount }
        XCTAssertTrue(replacementPublished)
        XCTAssertTrue(model.searchResults.allSatisfy { $0.name == "pik" })

        // These providers intentionally ignore cancellation until released.
        await provider.finish(query: "pi")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.searchResults.allSatisfy { $0.name == "pik" })

        model.searchText = "ch"
        let thirdStarted = await waitUntil { await provider.requestCount == laneCount * 3 }
        XCTAssertTrue(thirdStarted)
        model.searchText = ""
        await provider.finish(query: "ch")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.searchResults.isEmpty)
        XCTAssertTrue(model.lanes.isEmpty)
        XCTAssertTrue(sealed.searchLanes.isEmpty)
        XCTAssertEqual(model.searchState, .idle)
    }

    @MainActor
    func testCancelledBrowsePaginationDoesNotAppendLatePages() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = HeldBrowseSearchProvider(hasNextPage: true)
        let sealed = SealedBrowseModel(client: provider, gameRegistry: provider.gameRegistry,
                                       cache: CatalogCacheStore(root: root), isConfigured: { true })
        let model = BrowseViewModel(catalog: provider, sealedModel: sealed)
        let laneCount = model.searchGames.count * 2
        model.searchText = "pi"
        let started = await waitUntil { await provider.requestCount == laneCount }
        XCTAssertTrue(started)
        await provider.finish(query: "pi")
        let loaded = await waitUntil { model.searchResults.count == laneCount }
        XCTAssertTrue(loaded)

        let pagination = model.searchGames.flatMap { game in
            [Task { await model.loadMore(game) },
             Task { await model.loadMoreSealed(game) }]
        }
        let pagesStarted = await waitUntil { await provider.requestCount == laneCount * 2 }
        XCTAssertTrue(pagesStarted)
        for task in pagination { task.cancel() }
        let cancelled = await waitUntil { await provider.cancellationCount == laneCount }
        XCTAssertTrue(cancelled)
        await provider.finish(query: "pi", cursor: "next")
        await provider.finish(query: "pi", cursor: "1")
        for task in pagination { await task.value }

        XCTAssertEqual(model.searchResults.count, laneCount, "Cancelled pages must not change the visible results")
        XCTAssertTrue(model.lanes.values.allSatisfy { $0.cards.count == 1 && $0.cursor == "next" && !$0.isLoading })
        XCTAssertTrue(sealed.searchLanes.values.allSatisfy { $0.products.count == 1 && $0.nextOffset == 1 && !$0.isLoading })
        let cancellations = await provider.cancellationCount
        XCTAssertEqual(cancellations, laneCount)
    }

    @MainActor
    func testBrowseSingleCharacterRunsOnlyThePokemonCardSearch() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = HeldBrowseSearchProvider()
        let sealed = SealedBrowseModel(client: provider, gameRegistry: provider.gameRegistry,
                                       cache: CatalogCacheStore(root: root), isConfigured: { true })
        let model = BrowseViewModel(catalog: provider, sealedModel: sealed)
        model.searchText = "N"
        let started = await waitUntil { await provider.requestCount > 0 }
        XCTAssertTrue(started)
        let requests = await provider.pendingRequestDescriptions
        XCTAssertEqual(requests, ["pokemon:card:first"])
        await provider.finish(query: "N")
        let loaded = await waitUntil { model.searchResults.count == 1 }
        XCTAssertTrue(loaded)
    }

    @MainActor
    func testBrowseRapidTypingStartsOnlyTheFinalQuery() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = HeldBrowseSearchProvider()
        let sealed = SealedBrowseModel(client: provider, gameRegistry: provider.gameRegistry,
                                       cache: CatalogCacheStore(root: root), isConfigured: { true })
        let model = BrowseViewModel(catalog: provider, sealedModel: sealed)
        for query in ["c", "ch", "cha", "char", "chari", "chariz", "chariza", "charizard"] {
            model.searchText = query
            try await Task.sleep(for: .milliseconds(15))
        }
        let started = await waitUntil { await provider.requestCount == model.searchGames.count * 2 }
        XCTAssertTrue(started)
        let queries = await provider.requestedQueries
        XCTAssertEqual(queries, ["charizard"])
        await provider.finish(query: "charizard")
        let loaded = await waitUntil { model.searchResults.count == model.searchGames.count * 2 }
        XCTAssertTrue(loaded)
    }

    @MainActor
    func testBrowseScopeChangesIgnoreOlderSetAndGameResponses() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = HeldBrowseSearchProvider()
        let sealed = SealedBrowseModel(client: provider, gameRegistry: provider.gameRegistry,
                                       cache: CatalogCacheStore(root: root), isConfigured: { true })
        let model = BrowseViewModel(catalog: provider, sealedModel: sealed, initialGame: .pokemon)
        let old = CatalogSetID(game: .pokemon, providerID: "old")
        let current = CatalogSetID(game: .pokemon, providerID: "current")
        model.selectedSets = [old]
        model.searchText = "pi"
        let firstStarted = await waitUntil { await provider.requestCount == 2 }
        XCTAssertTrue(firstStarted)
        model.selectedSets = [current]
        let setStarted = await waitUntil { await provider.requestCount == 4 }
        XCTAssertTrue(setStarted)
        model.selectedGame = .magic
        let gameStarted = await waitUntil { await provider.requestCount == 6 }
        XCTAssertTrue(gameStarted)
        await provider.finish(query: "pi", game: .magic)
        let loaded = await waitUntil { model.searchResults.count == 2 }
        XCTAssertTrue(loaded)
        await provider.finish(query: "pi", game: .pokemon)
        try await Task.sleep(for: .milliseconds(100))
        let requestedSets = await provider.requestedCardSetIDs
        XCTAssertEqual(requestedSets, [[old], [current], []])
        XCTAssertEqual(Set(model.lanes.keys), [.magic])
        XCTAssertEqual(Set(sealed.searchLanes.keys), [.magic])
        XCTAssertTrue(model.searchResults.allSatisfy { $0.game == .magic })
    }

    @MainActor
    func testBrowsePartialFailureCanRetryWithoutLosingOtherGames() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = HeldBrowseSearchProvider()
        await provider.setFailedGames([.magic])
        let sealed = SealedBrowseModel(client: provider, gameRegistry: provider.gameRegistry,
                                       cache: CatalogCacheStore(root: root), isConfigured: { true })
        let model = BrowseViewModel(catalog: provider, sealedModel: sealed)
        let laneCount = model.searchGames.count * 2
        model.searchText = "pi"
        let started = await waitUntil { await provider.requestCount == laneCount }
        XCTAssertTrue(started)
        await provider.finish(query: "pi")
        let partial = await waitUntil {
            model.searchResults.count == laneCount - 2 && model.searchState == .results(hasFailures: true)
                && model.lanes[.magic]?.error != nil && sealed.searchLanes[.magic]?.error != nil
        }
        XCTAssertTrue(partial)
        XCTAssertEqual(model.searchResults.count, laneCount - 2)
        await provider.setFailedGames([])
        model.retrySearch()
        // Successful sealed pages are fresh in the cache; retry only needs
        // the five card lanes and the failed sealed lane.
        let retryStarted = await waitUntil {
            await provider.requestCount == laneCount + model.searchGames.count + 1
        }
        XCTAssertTrue(retryStarted)
        await provider.finish(query: "pi")
        let recovered = await waitUntil {
            model.searchResults.count == laneCount && model.searchState == .results(hasFailures: false)
        }
        XCTAssertTrue(recovered)
    }

    @MainActor
    func testBrowseReturningDuringPartialSearchKeepsFinishedLanes() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = HeldBrowseSearchProvider()
        let sealed = SealedBrowseModel(client: provider, gameRegistry: provider.gameRegistry,
                                       cache: CatalogCacheStore(root: root), isConfigured: { true })
        let model = BrowseViewModel(catalog: provider, sealedModel: sealed)
        let laneCount = model.searchGames.count * 2
        model.searchText = "pi"
        let started = await waitUntil { await provider.requestCount == laneCount }
        XCTAssertTrue(started)
        await provider.finish(query: "pi", game: .pokemon)
        let partial = await waitUntil { model.searchResults.count == 2 }
        XCTAssertTrue(partial)
        let visible = model.searchResults
        model.suspendSearch()
        // Exercise an immediate second departure before the resumed worker
        // gets its first turn on the main actor.
        model.resumeSearch()
        model.suspendSearch()
        model.resumeSearch()
        XCTAssertEqual(model.searchResults, visible)
        let resumed = await waitUntil { await provider.requestCount == laneCount * 2 - 2 }
        XCTAssertTrue(resumed, "Only unfinished games should request their first page again")
        XCTAssertEqual(model.searchResults, visible)
        await provider.finish(query: "pi")
        let loaded = await waitUntil { model.searchResults.count == laneCount }
        XCTAssertTrue(loaded)
    }

    @MainActor
    func testBrowseSuspendsPendingSearchAndPreservesCompletedResultsOnReturn() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = HeldBrowseSearchProvider()
        let sealed = SealedBrowseModel(client: provider, gameRegistry: provider.gameRegistry,
                                       cache: CatalogCacheStore(root: root), isConfigured: { true })
        let model = BrowseViewModel(catalog: provider, sealedModel: sealed)
        let laneCount = model.searchGames.count * 2
        model.searchText = "pi"
        let started = await waitUntil { await provider.requestCount == laneCount }
        XCTAssertTrue(started)
        model.suspendSearch()
        let cancelled = await waitUntil { await provider.cancellationCount == laneCount }
        XCTAssertTrue(cancelled)
        XCTAssertTrue(model.lanes.values.allSatisfy { !$0.isLoading })
        XCTAssertTrue(sealed.searchLanes.values.allSatisfy { !$0.isLoading })
        model.resumeSearch()
        let resumed = await waitUntil { await provider.requestCount == laneCount * 2 }
        XCTAssertTrue(resumed, "Returning must restart without waiting for old providers to finish")
        await provider.finish(query: "pi")
        let loaded = await waitUntil { model.searchResults.count == laneCount }
        XCTAssertTrue(loaded)
        try await Task.sleep(for: .milliseconds(100))
        let completed = model.searchResults
        model.suspendSearch()
        model.resumeSearch()
        try await Task.sleep(for: .milliseconds(450))
        let requests = await provider.requestCount
        XCTAssertEqual(requests, laneCount * 2, "Completed results should survive a detail push without refetching")
        XCTAssertEqual(model.searchResults, completed)
        XCTAssertEqual(model.searchText, "pi")
    }

    @MainActor
    func testRecoverySearchDoesNotRequestSealedProducts() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = RecordingJustTCGProviding()
        let sealed = SealedBrowseModel(client: client, cache: CatalogCacheStore(root: root), isConfigured: { true })
        let catalog = EmptyBrowseCatalog()
        let model = BrowseViewModel(catalog: catalog, sealedModel: sealed,
                                    initialGame: .pokemon, includesSealedProducts: false)
        model.searchText = "Fixture"
        let searched = await waitUntil { await catalog.searchCount() == 1 }
        XCTAssertTrue(searched)
        let sealedCount = await client.sealedSearchCount()
        XCTAssertEqual(sealedCount, 0)
        XCTAssertEqual(Set(model.lanes.keys), [.pokemon])
    }

    @MainActor
    func testBrowseSearchUsesSelectedGameForBothResultKinds() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sealedClient = RecordingJustTCGProviding()
        let sealedModel = SealedBrowseModel(
            client: sealedClient,
            cache: CatalogCacheStore(root: root),
            isConfigured: { true }
        )
        let catalog = EmptyBrowseCatalog()
        let model = BrowseViewModel(catalog: catalog, sealedModel: sealedModel)

        model.selectedGame = .magic
        model.searchText = "box"

        let searchesStarted = await waitUntil {
            let cardCount = await catalog.searchCount()
            let sealedCount = await sealedClient.sealedSearchCount()
            return cardCount == 1 && sealedCount == 1
        }

        XCTAssertTrue(searchesStarted)
        XCTAssertEqual(Set(model.lanes.keys), Set([.magic]))
        let searchedGames = await sealedClient.sealedSearchGames()
        XCTAssertEqual(searchedGames, [.magic])
    }

    @MainActor
    func testBrowseSearchPaginationAdvancesCardLaneWithoutRecordingError() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = browseDisplaySummary(
            providerID: "page-one",
            name: "Booster One",
            number: "001"
        )
        let second = browseDisplaySummary(
            providerID: "page-two",
            name: "Booster Two",
            number: "002"
        )
        let catalog = PagingBrowseCatalog(first: first, second: second)
        let sealedModel = SealedBrowseModel(
            client: RecordingJustTCGProviding(),
            cache: CatalogCacheStore(root: root),
            isConfigured: { false }
        )
        let model = BrowseViewModel(catalog: catalog, sealedModel: sealedModel)

        model.selectedGame = .pokemon
        model.searchText = "box"

        let firstPageLoaded = await waitUntil {
            model.lanes[.pokemon]?.cards.count == 1
                && model.lanes[.pokemon]?.cursor == "next"
        }
        XCTAssertTrue(firstPageLoaded)

        await model.loadMore(.pokemon)

        XCTAssertEqual(model.lanes[.pokemon]?.cards.map(\.id), [first.id, second.id])
        XCTAssertNil(model.lanes[.pokemon]?.cursor)
        XCTAssertNil(model.lanes[.pokemon]?.error)
        let requestedCursors = await catalog.requestedCursors()
        XCTAssertEqual(requestedCursors, [nil, "next"])
    }

    @MainActor
    func testRootSearchStopsAfterProviderRepeatsCursor() async throws {
        let first = browseDisplaySummary(providerID: "first", name: "Box One", number: "001")
        let second = browseDisplaySummary(providerID: "second", name: "Box Two", number: "002")
        let catalog = PagingBrowseCatalog(first: first, second: second, secondNextCursor: "next")
        let model = BrowseViewModel(catalog: catalog, initialGame: .pokemon, includesSealedProducts: false)
        model.searchText = "box"
        let loaded = await waitUntil { model.lanes[.pokemon]?.cursor == "next" && model.lanes[.pokemon]?.isLoading == false }
        XCTAssertTrue(loaded)

        await model.continueSearch()
        await model.continueSearch()
        XCTAssertEqual(model.lanes[.pokemon]?.cards.map(\.id), [first.id])
        XCTAssertNotNil(model.lanes[.pokemon]?.error)
        XCTAssertFalse(model.hasSearchPagination)
        let cursors = await catalog.requestedCursors()
        XCTAssertEqual(cursors, [nil, "next"])
    }

    @MainActor
    func testBrowseSearchCanContinueAnEmptyPageAndPreservesProviderPunctuation() async throws {
        let card = browseDisplaySummary(providerID: "farfetchd", name: "Farfetch'd", number: "001")
        let catalog = PagingBrowseCatalog(first: nil, second: card)
        let model = BrowseViewModel(catalog: catalog, initialGame: .pokemon, includesSealedProducts: false)
        model.searchText = "  Farfetch'd "

        let canContinue = await waitUntil { model.searchState == .canContinue(hasFailures: false) }
        XCTAssertTrue(canContinue)
        XCTAssertTrue(model.searchResults.isEmpty)

        await model.continueSearch()

        XCTAssertEqual(model.searchResults, [.card(card)])
        XCTAssertNil(model.lanes[.pokemon]?.cursor)
        let queries = await catalog.requestedQueries()
        XCTAssertEqual(queries, ["Farfetch'd", "Farfetch'd"])
    }

    @MainActor
    func testAllGamesSetFilterScopesOnlyCardLanesIncludingPagination() async throws {
        let pokemon = CatalogSetID(game: .pokemon, providerID: "selected-pokemon")
        let lorcana = CatalogSetID(game: .lorcana, providerID: "selected-lorcana")
        let yugioh = CatalogSetID(game: .yuGiOh, providerID: "selected-yugioh")
        let cases: [(CardGame?, Set<CatalogSetID>, [CardGame])] = [
            (nil, [pokemon], [.pokemon]),
            (nil, [lorcana, yugioh], [.lorcana, .yuGiOh]),
            (.magic, [pokemon], [.magic])
        ]
        for (selectedGame, selectedSets, expectedCards) in cases {
            let root = try makeTemporaryCacheDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let provider = HeldBrowseSearchProvider(hasNextPage: true)
            let sealed = SealedBrowseModel(client: provider, gameRegistry: provider.gameRegistry,
                cache: CatalogCacheStore(root: root), isConfigured: { true })
            let model = BrowseViewModel(catalog: provider, sealedModel: sealed)
            model.selectedGame = selectedGame
            model.selectedSets = selectedSets
            model.searchText = "fixture"
            XCTAssertEqual(model.cardSearchGames, expectedCards)
            let requestCount = expectedCards.count + model.searchGames.count
            let started = await waitUntil { await provider.requestCount == requestCount }
            XCTAssertTrue(started)
            await provider.finish(query: "fixture")
            let loaded = await waitUntil { model.searchResults.count == requestCount }
            XCTAssertTrue(loaded)
            XCTAssertEqual(Set(model.lanes.keys), Set(expectedCards))
            XCTAssertEqual(model.searchState, .results(hasFailures: false))
            XCTAssertEqual(Set(model.sealedModel.searchLanes.keys), Set(model.searchGames))

            let pagination = model.searchGames.flatMap { game in
                [Task { await model.loadMore(game) },
                 Task { await model.loadMoreSealed(game) }]
            }
            let nextStarted = await waitUntil { await provider.requestCount == requestCount * 2 }
            XCTAssertTrue(nextStarted)
            await provider.finish(query: "fixture", cursor: "next")
            await provider.finish(query: "fixture", cursor: "1")
            for task in pagination { await task.value }
            let appended = await waitUntil { model.searchResults.count == requestCount * 2 }
            XCTAssertTrue(appended)
            XCTAssertEqual(model.searchResults.count, requestCount * 2)
            XCTAssertFalse(model.hasSearchPagination)
            let cardFilters = await provider.requestedCardSetIDs
            for game in expectedCards {
                XCTAssertEqual(cardFilters.filter { $0 == Set(selectedSets.filter { $0.game == game }) }.count, 2)
            }
        }
    }

    @MainActor
    func testRootSearchMatchingSetsRespectsGameSetFilterAndResultKind() async {
        let registry = CardGameRegistry(descriptors: [
            .init(game: .pokemon, displayName: "Pokémon", sortOrder: 0, capabilities: [.browse]),
            .init(game: .magic, displayName: "Magic", sortOrder: 1, capabilities: [.browse])
        ])
        let catalog = EmptyBrowseCatalog(gameRegistry: registry)
        let older = CatalogSet(
            catalogID: .init(game: .pokemon, providerID: "xyk"),
            name: "XY Trainer Kit Pikachu",
            code: "XYK",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 30,
            releaseDate: Date(timeIntervalSince1970: 1_400_000_000),
            sortRank: 1
        )
        let newer = CatalogSet(
            catalogID: .init(game: .pokemon, providerID: "det1"),
            name: "Detective Pikachu",
            code: "DET",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 18,
            releaseDate: Date(timeIntervalSince1970: 1_550_000_000),
            sortRank: 2
        )
        let unrelated = CatalogSet(
            catalogID: .init(game: .pokemon, providerID: "ssp"),
            name: "Surging Sparks",
            code: "SSP",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 191,
            releaseDate: Date(timeIntervalSince1970: 1_730_000_000),
            sortRank: 3
        )
        let magicCodeMatch = CatalogSet(
            catalogID: .init(game: .magic, providerID: "pik"),
            name: "Starter Kit",
            code: "PIKA",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 50,
            releaseDate: Date(timeIntervalSince1970: 1_700_000_000),
            sortRank: 4
        )
        await catalog.setDirectory([older, newer, unrelated], for: .pokemon)
        await catalog.setDirectory([magicCodeMatch], for: .magic)

        let model = BrowseViewModel(catalog: catalog, includesSealedProducts: false)
        await model.loadSets()

        model.searchText = "pika"
        XCTAssertEqual(model.matchingSets.map(\.providerID), ["pik", "det1", "xyk"])

        model.selectedGame = .pokemon
        XCTAssertEqual(model.matchingSets.map(\.providerID), ["det1", "xyk"])

        model.selectedSets = [older.catalogID]
        XCTAssertEqual(model.matchingSets.map(\.providerID), ["xyk"])

        model.selectedResultKind = .sealed
        XCTAssertTrue(model.matchingSets.isEmpty)
    }

    @MainActor
    func testRootOrderedCardSearchSummariesPreservesCatalogOrder() async {
        let registry = CardGameRegistry(descriptors: [
            .init(game: .pokemon, displayName: "Pokémon", sortOrder: 0, capabilities: [.browse]),
            .init(game: .magic, displayName: "Magic", sortOrder: 1, capabilities: [.browse])
        ])
        let catalog = EmptyBrowseCatalog(gameRegistry: registry)
        let newest = browseDisplaySummary(
            game: .pokemon,
            providerID: "sv10-1",
            setID: CatalogSetID(game: .pokemon, providerID: "sv10"),
            name: "Pikachu",
            number: "001"
        )
        let olderPromo = browseDisplaySummary(
            game: .pokemon,
            providerID: "2023sv-6",
            setID: CatalogSetID(game: .pokemon, providerID: "2023sv"),
            name: "Pikachu",
            number: "006"
        )
        await catalog.setSearchResults([newest, olderPromo])

        let model = BrowseViewModel(catalog: catalog, includesSealedProducts: false)
        model.searchText = "pika"
        let singleLoaded = await waitUntil { !model.isLoadingSearchFirstPages && model.orderedCardSearchSummaries.count == 2 }
        XCTAssertTrue(singleLoaded)
        XCTAssertEqual(model.orderedCardSearchSummaries.map(\.providerID), ["sv10-1", "2023sv-6"])

        let pokeExact = browseDisplaySummary(
            game: .pokemon,
            providerID: "z-poke-exact",
            setID: CatalogSetID(game: .pokemon, providerID: "sv09"),
            name: "Pikachu",
            number: "003"
        )
        let pokePrefix = browseDisplaySummary(
            game: .pokemon,
            providerID: "z-poke-prefix",
            setID: CatalogSetID(game: .pokemon, providerID: "sv10"),
            name: "Pikachu V",
            number: "002"
        )
        let pokeSecondPrefix = browseDisplaySummary(
            game: .pokemon,
            providerID: "a-poke-prefix-older",
            setID: CatalogSetID(game: .pokemon, providerID: "2023sv"),
            name: "Pikachu ex",
            number: "004"
        )
        let magicExact = browseDisplaySummary(
            game: .magic,
            providerID: "a-magic-exact",
            setID: CatalogSetID(game: .magic, providerID: "fin"),
            name: "Pikachu",
            number: "010"
        )
        let magicContains = browseDisplaySummary(
            game: .magic,
            providerID: "b-magic-contains",
            setID: CatalogSetID(game: .magic, providerID: "fin"),
            name: "Spiky Pikachu",
            number: "011"
        )
        await catalog.setSearchResults([pokeExact, pokePrefix, pokeSecondPrefix, magicExact, magicContains])
        model.searchText = "pikachu"
        let multiLoaded = await waitUntil { !model.isLoadingSearchFirstPages && model.orderedCardSearchSummaries.count == 5 }
        XCTAssertTrue(multiLoaded)
        XCTAssertEqual(
            model.orderedCardSearchSummaries.map(\.providerID),
            ["z-poke-exact", "a-magic-exact", "z-poke-prefix", "a-poke-prefix-older", "b-magic-contains"]
        )
    }

    func testCatalogImageCacheRejectsHTMLMIMEBeforeImageDecode() async throws {
        let directory = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://assets.tcgdex.net/en/me/30th/logo.png")!
        let cache = CatalogImageCache(directory: directory, responseLoader: { request in
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "text/html; charset=utf-8"]
                )
            )
            return (Data("<html>guidance</html>".utf8), response)
        })

        do {
            _ = try await cache.image(for: url, targetPixelSize: 64)
            XCTFail("HTML artwork must be rejected before caching")
        } catch BrowseCatalogError.badResponse {
            // Expected.
        }
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(CatalogImageCache.cacheFilename(for: url)).path
            )
        )
    }

    func testCatalogImageCacheRejectsUndecodableImageMIMEBodyBeforePersisting() async throws {
        let directory = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://assets.tcgdex.net/en/me/30th/logo.png")!
        let cache = CatalogImageCache(directory: directory, responseLoader: { request in
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/png"]
                )
            )
            return (Data("not-a-png".utf8), response)
        })

        do {
            _ = try await cache.image(for: url, targetPixelSize: 64)
            XCTFail("Undecodable image bytes must be rejected")
        } catch BrowseCatalogError.badResponse {
            // Expected.
        }
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(CatalogImageCache.cacheFilename(for: url)).path
            )
        )
    }

    func testCatalogImageCacheEvictsUndecodableCachedHTTPBodyAndDoesNotPersistIt() async throws {
        let directory = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = URL(string: "https://assets.tcgdex.net/en/sv/sv01/logo")!
        let cacheFile = directory.appendingPathComponent(CatalogImageCache.cacheFilename(for: url))
        let htmlBody = Data("<html>image extension guidance</html>".utf8)
        try htmlBody.write(to: cacheFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheFile.path))

        let responseDataLoader = FixedArtworkResponseDataLoader(data: htmlBody)
        let cache = CatalogImageCache(directory: directory) { _ in
            await responseDataLoader.load()
        }

        for expectedRequestCount in 1...2 {
            do {
                _ = try await cache.image(for: url, targetPixelSize: 64)
                XCTFail("An HTML response must not decode as cached artwork")
            } catch BrowseCatalogError.badResponse {
                // The cache evicts the old body and rejects a fresh copy
                // without persisting the undecodable response.
            } catch {
                XCTFail("Unexpected image-cache error: \(error)")
            }

            XCTAssertFalse(
                FileManager.default.fileExists(atPath: cacheFile.path),
                "Undecodable response was persisted to the artwork cache"
            )
            let actualRequestCount = await responseDataLoader.count()
            XCTAssertEqual(actualRequestCount, expectedRequestCount)
        }
    }

    @MainActor
    func testCatalogImageCachePersistsDecodedResponseAndReloadsItFromDisk() async throws {
        let directory = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let size = CGSize(width: 2, height: 2)
        let imageData = try XCTUnwrap(
            UIGraphicsImageRenderer(size: size).image { context in
                context.cgContext.setFillColor(UIColor.systemBlue.cgColor)
                context.cgContext.fill(CGRect(origin: .zero, size: size))
            }.pngData()
        )
        let url = URL(string: "https://assets.tcgdex.net/en/sv/sv01/logo.webp")!
        let cacheFile = directory.appendingPathComponent(CatalogImageCache.cacheFilename(for: url))
        let responseDataLoader = FixedArtworkResponseDataLoader(
            data: imageData,
            delayNanoseconds: 50_000_000
        )

        let firstCache = CatalogImageCache(directory: directory) { _ in
            await responseDataLoader.load()
        }
        async let firstImageTask = firstCache.image(for: url, targetPixelSize: 64)
        async let coalescedImageTask = firstCache.image(for: url, targetPixelSize: 64)
        let (firstImage, coalescedImage) = try await (firstImageTask, coalescedImageTask)
        XCTAssertNotNil(firstImage.cgImage)
        XCTAssertNotNil(coalescedImage.cgImage)
        XCTAssertEqual(try Data(contentsOf: cacheFile), imageData)

        let reopenedCache = CatalogImageCache(directory: directory) { _ in
            await responseDataLoader.load()
        }
        let diskCachedImage = try await reopenedCache.image(for: url, targetPixelSize: 64)
        XCTAssertNotNil(diskCachedImage.cgImage)
        let actualRequestCount = await responseDataLoader.count()
        XCTAssertEqual(actualRequestCount, 1)
    }

    private func browseDisplaySummary(
        game: CardGame = .pokemon,
        providerID: String,
        setID: CatalogSetID? = nil,
        name: String = "Fixture",
        number: String,
        variant: PhysicalVariant? = nil,
        isSoleSlotForCard: Bool = false
    ) -> CatalogCardSummary {
        CatalogCardSummary(
            game: game,
            providerID: providerID,
            setID: setID ?? CatalogSetID(game: game, providerID: "display"),
            setName: "Display Set",
            setCode: "DSP",
            name: name,
            collectorNumber: number,
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: variant,
            isSoleSlotForCard: isSoleSlotForCard
        )
    }

    private func browseDisplayRow(
        id: String,
        quantity: Int,
        dateAdded: Date,
        itemKind: CollectionItemKind = .rawCard
    ) -> CollectionRow {
        CollectionRow(
            id: id,
            game: .pokemon,
            name: id,
            setCode: "DSP",
            setName: "Display Set",
            setReleaseOrder: 0,
            cardNumber: id,
            variantID: nil,
            variantLabel: nil,
            quantity: quantity,
            dateAdded: dateAdded,
            price: .unknown,
            itemKind: itemKind
        )
    }

    private func makeTemporaryCacheDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from string: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(string.utf8))
    }

    private func waitUntil(
        _ condition: @escaping () async -> Bool
    ) async -> Bool {
        for _ in 0..<300 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }
}

@MainActor
final class BrowseCollectionTests: XCTestCase {
    private var container: ModelContainer?

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    func testIsolatedCSVExportMatchesSavedCollection() async throws {
        let context = try makeContext()
        let empty = try await CollectionCSV.exportIsolated(from: context.container)
        XCTAssertEqual(empty.text, CollectionCSV.export([]).text)

        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        _ = try CollectionStore(context: context).add(
            card,
            resolved: ResolvedVariant(variant: .reverse, resolution: .userConfirmed)
        )
        let rows = try context.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(rows.count, 1)
        rows[0].name = "Eevee, \"CSV\"\nfixture"
        rows[0].quantity = 3
        try context.save()

        let exported = try await CollectionCSV.exportIsolated(from: context.container)
        XCTAssertEqual(exported.text, CollectionCSV.export(rows).text)
        let plan = try CollectionCSV.parse(Data(exported.text.utf8))
        XCTAssertEqual(plan.entries.first?.quantity, 3)
        XCTAssertEqual(plan.entries.first?.name, rows[0].name)
    }

    func testCSVExportQuotesEmbeddedCRLFAndRoundTripsAsSingleRecord() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        _ = try CollectionStore(context: context).add(
            card,
            resolved: ResolvedVariant(variant: .reverse, resolution: .userConfirmed)
        )
        let rows = try context.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(rows.count, 1)
        rows[0].name = "Line 1\r\nLine 2"
        try context.save()

        let exported = CollectionCSV.export(rows)
        XCTAssertTrue(exported.text.contains("\"Line 1\r\nLine 2\""))
        let plan = try CollectionCSV.parse(Data(exported.text.utf8))
        XCTAssertEqual(plan.entries.count, 1)
        XCTAssertEqual(plan.entries.first?.name, "Line 1\nLine 2")
    }

    func testCatalogSelectionIncrementsNormalizedImportAlias() throws {
        let context = try makeContext()
        let imported = CollectedCard(
            collectionKey: "csv:Prismatic Evolutions|074#reverse",
            game: .pokemon,
            providerID: "csv:Prismatic Evolutions|074",
            name: "Eevee",
            setName: "Prismatic Evolutions",
            setCode: "PRE",
            cardNumber: "074",
            rarity: "Common",
            imageURL: nil,
            thumbnailURL: nil,
            variant: .reverse,
            variantResolution: .imported,
            identityResolution: .imported,
            quantity: 1
        )
        imported.catalogProviderID = "sv08.5-074"
        context.insert(imported)
        try context.save()

        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        let mutation = try! CollectionStore(context: context).add(
            card,
            resolved: ResolvedVariant(variant: .reverse, resolution: .userConfirmed),
            identityResolution: .catalogSelected,
            matchCatalogAliases: true
        )

        XCTAssertFalse(mutation.didInsert)
        XCTAssertEqual(mutation.collectionKey, imported.collectionKey)
        XCTAssertEqual(imported.quantity, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).count, 1)
    }

    func testPreTreatmentCSVUsesCollectionReadThrough() throws {
        let context = try makeContext()
        let existing = CollectedCard(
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
        context.insert(existing)
        try context.save()

        // This is the shape exported before Slice 5 appended the treatment
        // column: the old finish key is the treatment-free alias.
        let csv = """
        game,provider_id,card_name,set_name,set_code,card_number,finish,finish_name,quantity
        magic,printing,Fixture,Fixture Set,FIC,10,foil,Foil,1
        """
        let plan = try CollectionCSV.parse(Data(csv.utf8))
        let result = try CollectionCSV.apply(plan, to: context)

        XCTAssertEqual(result.mergedEntries, 1)
        XCTAssertEqual(result.insertedEntries, 0)
        XCTAssertEqual(existing.quantity, 2)
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<CollectedCard>()).map(\.collectionKey),
            ["magic:printing#foil#treatment=surgefoil"]
        )
    }

    func testPostTreatmentCSVUsesCollectionReadThroughForLegacyRow() throws {
        let context = try makeContext()
        let existing = CollectedCard(
            collectionKey: "magic:printing#foil",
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
            variantResolution: .userConfirmed
        )
        context.insert(existing)
        try context.save()

        let source = CollectedCard(
            collectionKey: "magic:printing#foil#treatment=neonink",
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
            magicTreatments: [.neonInk],
            magicTreatmentQualifiers: ["neonink": "red"]
        )

        let plan = try CollectionCSV.parse(
            Data(CollectionCSV.export([source]).text.utf8)
        )
        let result = try CollectionCSV.apply(plan, to: context)

        XCTAssertEqual(result.mergedEntries, 1)
        XCTAssertEqual(result.insertedEntries, 0)
        XCTAssertEqual(existing.collectionKey, source.collectionKey)
        XCTAssertEqual(existing.magicTreatmentIDsRaw, ["neonink"])
        XCTAssertEqual(existing.magicTreatmentQualifiers, ["neonink": "red"])
        XCTAssertEqual(existing.quantity, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).count, 1)
    }

    func testCSVImportRejectsAnArbitraryTreatmentIDWithoutCreatingARow() throws {
        let context = try makeContext()
        let unknown = try XCTUnwrap(MagicTreatment(id: "surge foil"))
        let source = CollectedCard(
            collectionKey: MagicTreatmentKeyCodec.finishQualifiedCollectionKey(
                base: "magic:printing",
                game: .magic,
                finish: .foil,
                treatments: [unknown]
            ),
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
            magicTreatments: [unknown],
            magicTreatmentQualifiers: ["Future / Foil": "publisher stamp"]
        )
        source.magicContentKindRaw = "future-face"

        let plan = try CollectionCSV.parse(
            Data(CollectionCSV.export([source]).text.utf8)
        )
        let result = try CollectionCSV.apply(plan, to: context)

        XCTAssertEqual(result.failedRows.count, 1)
        XCTAssertEqual(result.failedEntries.first?.magicTreatmentIDsRaw, ["surge foil"])
        XCTAssertTrue(try context.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
    }

    func testNewCatalogSelectionStoresCatalogProvenanceAndUndoes() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        let store = CollectionStore(context: context)
        let mutation = try! store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            identityResolution: .catalogSelected,
            setReleaseOrder: 300,
            matchCatalogAliases: true
        )

        let inserted = try XCTUnwrap(store.card(forKey: mutation.collectionKey))
        XCTAssertEqual(inserted.identityResolution, .catalogSelected)
        XCTAssertEqual(inserted.setReleaseOrder, 300)

        try! store.undo(mutation)
        XCTAssertNil(store.card(forKey: mutation.collectionKey))
    }

    func testSetCompletionCountsCollectorNumbersNotVariantsOrQuantity() {
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "sv08.5"),
            name: "Prismatic Evolutions",
            code: "PRE",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 180,
            releaseDate: nil,
            sortRank: 1
        )
        let cards = [
            completionCard(number: "074", variant: .normal, quantity: 3),
            completionCard(number: "074/131", variant: .reverse),
            completionCard(number: "075", variant: .masterBall)
        ]

        XCTAssertEqual(
            CatalogOwnershipIndex(cards).progress(for: set),
            SetCompletion(owned: 2, total: 180, unit: "cards")
        )
    }

    func testLegacyFirstEditionPriceRemainsReadable() {
        let card = completionCard(number: "001", variant: .firstEdition)
        let oldKey = PriceRecord.key(
            game: .pokemon,
            printingID: card.providerID,
            variantID: PhysicalVariant.firstEdition.id
        )
        let oldRecord = PriceRecord(
            key: oldKey,
            game: .pokemon,
            printingID: card.providerID,
            variantID: PhysicalVariant.firstEdition.id
        )
        oldRecord.applyImported(amount: 125, sourceUpdatedAt: nil)

        XCTAssertNotEqual(card.priceKey, oldKey)
        XCTAssertEqual(
            PriceStore.record(for: card, in: [oldKey: oldRecord])?.unitMarketPriceUSD,
            125
        )
    }

    /// The instrument a position is attributed to and the record whose price is
    /// shown for it must be one decision. `CollectionView` projects the whole
    /// collection through this on every render, so it also has to answer without
    /// touching the store — the ledger's equivalent costs two predicate fetches
    /// per candidate key, which is what made the grid re-fetch thousands of rows
    /// per keystroke.
    func testPriceStorageKeyAgreesWithTheRecordThatSuppliesThePrice() {
        let card = completionCard(number: "001", variant: .firstEdition)
        let legacyKey = PriceRecord.key(
            game: .pokemon,
            printingID: card.providerID,
            variantID: PhysicalVariant.firstEdition.id
        )
        XCTAssertNotEqual(card.priceKey, legacyKey)

        // No records at all: the canonical key, never a legacy one.
        XCTAssertEqual(PriceStore.priceStorageKey(for: card, in: [:]), card.priceKey)

        // Only the legacy key holds a value, so that is the instrument in force
        // — matching the record `record(for:in:)` hands back for display.
        let legacyRecord = PriceRecord(
            key: legacyKey,
            game: .pokemon,
            printingID: card.providerID,
            variantID: PhysicalVariant.firstEdition.id
        )
        legacyRecord.applyImported(amount: 125, sourceUpdatedAt: nil)
        let legacyOnly = [legacyKey: legacyRecord]
        XCTAssertEqual(PriceStore.priceStorageKey(for: card, in: legacyOnly), legacyKey)
        XCTAssertEqual(
            PriceStore.record(for: card, in: legacyOnly)?.key,
            PriceStore.priceStorageKey(for: card, in: legacyOnly)
        )

        // Once the canonical key carries its own value it wins outright.
        let canonical = PriceRecord(
            key: card.priceKey,
            game: .pokemon,
            printingID: card.providerID,
            variantID: card.variantID
        )
        canonical.applyImported(amount: 200, sourceUpdatedAt: nil)
        let both = [legacyKey: legacyRecord, card.priceKey: canonical]
        XCTAssertEqual(PriceStore.priceStorageKey(for: card, in: both), card.priceKey)
        XCTAssertEqual(
            PriceStore.record(for: card, in: both)?.key,
            PriceStore.priceStorageKey(for: card, in: both)
        )

        // An invalidated canonical record is authoritative: the position must
        // not fall through to the legacy value the invalidation withdrew.
        canonical.invalidate(at: .now)
        XCTAssertEqual(PriceStore.priceStorageKey(for: card, in: both), card.priceKey)
        XCTAssertEqual(
            PriceStore.record(for: card, in: both)?.key,
            PriceStore.priceStorageKey(for: card, in: both)
        )
    }

    func testImportedPrintRunMetadataIndexUsesStableProviderID() throws {
        let context = try makeContext()
        let card = completionCard(number: "001", variant: .holo)
        card.providerID = "csv:base-set|001"
        card.pokemonPrintRunRaw = PokemonPrintRun.firstEdition.rawValue
        context.insert(card)
        try context.save()

        let indexed = PriceStore(context: context).importedCardsByProviderID()

        XCTAssertEqual(indexed[card.providerID]?.map(\.collectionKey), [card.collectionKey])
        XCTAssertNil(indexed[card.priceStorageID])
    }

    func testVariantCorrectionRetargetsTheScanActivity() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        let store = CollectionStore(context: context)
        _ = try! store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )

        let mutation = try XCTUnwrap(
            try! store.recordVariantCorrection(
                for: card,
                from: .normal,
                to: ResolvedVariant(variant: .reverse, resolution: .userConfirmed)
            )
        )
        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())

        XCTAssertEqual(activities.count, 2, "a correction is not another acquisition")
        let retargeted = try XCTUnwrap(activities.first { $0.kind == .added })
        let correction = try XCTUnwrap(activities.first { $0.kind == .corrected })
        XCTAssertEqual(retargeted.source, .scan)
        XCTAssertEqual(retargeted.collectionKey, mutation.collectionKey)
        XCTAssertEqual(retargeted.variantID, PhysicalVariant.reverse.id)
        XCTAssertNotNil(retargeted.correctedAt)
        XCTAssertEqual(correction.deltaQuantity, 0)
        XCTAssertEqual(correction.collectionKey, mutation.collectionKey)
    }

    func testOwnedLabelsDistinguishGradesWithoutChangingQuantityOrCompletion() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        let store = CollectionStore(context: context)
        _ = try store.add(card, resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed))
        for (grade, certificate) in [("10", "11111111"), ("10", "22222222"), ("9", "33333333")] {
            _ = try store.addScannedGraded(underlying: card, company: .psa,
                                         grade: CardGrade(value: grade), certificationNumber: certificate)
        }
        let rows = try context.fetch(FetchDescriptor<CollectedCard>())
        let index = CatalogOwnershipIndex(rows)
        let set = CatalogSet(catalogID: CatalogSetID(game: .pokemon, providerID: "sv08.5"),
                             name: "Prismatic Evolutions", code: "PRE", logoURL: nil, symbolURL: nil,
                             cardCount: 131, releaseDate: nil, sortRank: 0)
        let summary = CatalogCardSummary(game: .pokemon, providerID: card.providerID,
                                         setID: set.catalogID, setName: set.name, setCode: set.code,
                                         name: card.name, collectorNumber: "074", thumbnailURL: nil, imageURL: nil)
        let matching = index.matchingRows(for: summary)
        XCTAssertEqual(matching.count, 4)
        XCTAssertEqual(matching.map(\.ownedDisplayLabel).sorted(), ["Normal", "PSA 10", "PSA 10", "PSA 9"])
        XCTAssertEqual(index.quantity(of: summary), 4)
        XCTAssertEqual(index.progress(for: set).owned, 1)
    }

    func testGradedVariantCorrectionStaysOnTheCertificateRow() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        let store = CollectionStore(context: context)
        let acquired = try store.addScannedGraded(
            underlying: card,
            company: .psa,
            grade: CardGrade(value: "10", label: "Gem Mint"),
            certificationNumber: "12345678",
            resolved: ResolvedVariant(variant: .normal, resolution: .catalogSilent)
        )
        let row = try XCTUnwrap(store.card(forKey: acquired.collectionKey))
        let activityID = try XCTUnwrap(acquired.activityID)

        let corrected = try XCTUnwrap(
            try store.recordVariantCorrection(
                for: row,
                to: ResolvedVariant(variant: .holo, resolution: .userConfirmed),
                activityID: activityID,
                quantity: 1
            )
        )

        let updated = try XCTUnwrap(store.card(forKey: corrected.collectionKey))
        XCTAssertEqual(updated.collectionKey, row.collectionKey)
        XCTAssertEqual(updated.itemKind, .gradedCard)
        XCTAssertEqual(updated.variant, .holo)
        XCTAssertEqual(updated.variantResolution, .userConfirmed)
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).count, 1)
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<CollectionActivity>()).filter { $0.kind == .corrected }.count,
            1
        )
    }

    func testVariantCorrectionPreservesPokemonPrintRunIdentity() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "BASE1")
        let store = CollectionStore(context: context)
        _ = try! store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan,
            pokemonPrintRun: .firstEdition
        )

        let mutation = try XCTUnwrap(
            try! store.recordVariantCorrection(
                for: card,
                from: .normal,
                to: ResolvedVariant(variant: .reverse, resolution: .userConfirmed),
                pokemonPrintRun: .firstEdition
            )
        )
        let corrected = try XCTUnwrap(store.card(forKey: mutation.collectionKey))
        XCTAssertEqual(corrected.pokemonPrintRun, .firstEdition)
        XCTAssertTrue(corrected.collectionKey.hasSuffix("@firstEdition"))
    }

    func testVariantCorrectionWithMissingSourceDoesNotCreateAnUnbalancedPosition() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        let store = CollectionStore(context: context)

        let mutation = try store.recordVariantCorrection(
            for: card,
            from: .normal,
            to: ResolvedVariant(variant: .reverse, resolution: .userConfirmed)
        )

        XCTAssertNil(mutation)
        XCTAssertTrue(try context.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<InventoryEvent>()).isEmpty)
    }

    func testIncrementUndoRemovesExactlyOneCopyAndRecordsUndoActivity() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        let store = CollectionStore(context: context)
        _ = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        let second = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )

        try store.undo(second)

        XCTAssertEqual(store.card(forKey: second.collectionKey)?.quantity, 1)
        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.count, 3)
        let undone = try XCTUnwrap(activities.first { $0.kind == .undone })
        XCTAssertEqual(undone.deltaQuantity, -1)
        XCTAssertEqual(
            activities.filter { $0.kind == .added && $0.id == second.activityID }.first?.resolvedQuantity,
            1
        )
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(InventoryLedger.quantities(from: events)[second.collectionKey], 1)
    }

    func testMultipleCorrectionsUndoTheFullLineageToZero() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        let store = CollectionStore(context: context)
        let acquired = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        let firstCorrection = try XCTUnwrap(
            try store.recordVariantCorrection(
                for: card,
                from: .normal,
                to: ResolvedVariant(variant: .reverse, resolution: .userConfirmed),
                previousLedgerOperationIDs: acquired.ledgerOperationIDs
            )
        )
        let secondCorrection = try XCTUnwrap(
            try store.recordVariantCorrection(
                for: card,
                from: .reverse,
                to: ResolvedVariant(variant: .holo, resolution: .userConfirmed),
                previousCollectionKey: firstCorrection.collectionKey,
                previousLedgerOperationIDs: firstCorrection.ledgerOperationIDs
            )
        )

        XCTAssertEqual(secondCorrection.ledgerOperationIDs.count, 3)
        try store.undo(secondCorrection)

        XCTAssertTrue(try context.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.count, 4)
        XCTAssertEqual(activities.filter { $0.kind == .added }.count, 1)
        XCTAssertEqual(activities.filter { $0.kind == .corrected }.count, 2)
        XCTAssertEqual(activities.filter { $0.kind == .undone }.count, 1)
        XCTAssertEqual(activities.reduce(0) { $0 + $1.signedQuantity }, 0)
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertTrue(InventoryLedger.quantities(from: events).isEmpty)
    }

    func testCorrectionIntoExistingDestinationUndoPreservesOtherCopy() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        let store = CollectionStore(context: context)
        let original = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        _ = try store.add(
            card,
            resolved: ResolvedVariant(variant: .reverse, resolution: .userConfirmed),
            source: .scan
        )
        let corrected = try XCTUnwrap(
            try store.recordVariantCorrection(
                for: card,
                from: .normal,
                to: ResolvedVariant(variant: .reverse, resolution: .userConfirmed),
                previousLedgerOperationIDs: original.ledgerOperationIDs
            )
        )

        try store.undo(corrected)

        XCTAssertNil(store.card(forKey: original.collectionKey))
        XCTAssertEqual(store.card(forKey: corrected.collectionKey)?.quantity, 1)
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(InventoryLedger.quantities(from: events)[corrected.collectionKey], 1)
    }

    // MARK: Identity replacement (scan correction, step 1)

    private func scanEevee(_ store: CollectionStore) throws -> (IdentifiedCard, CollectionMutation) {
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        let mutation = try store.add(card, resolved: ResolvedVariant(variant: .normal, resolution: .uniqueInCatalog),
                                     source: .scan)
        return (card, mutation)
    }

    private func vaporeon() throws -> IdentifiedCard {
        let json = #"""
        {
          "id": "sv08.5-075", "localId": "075", "name": "Vaporeon",
          "image": "https://assets.tcgdex.net/en/sv/sv08.5/075", "rarity": "Common",
          "set": { "id": "sv08.5", "name": "Prismatic Evolutions", "cardCount": { "total": 180, "official": 131 } },
          "variants": { "firstEdition": false, "holo": false, "normal": true, "reverse": true }
        }
        """#
        return .pokemon(try JSONDecoder().decode(TCGdexCard.self, from: Data(json.utf8)), setCode: "PRE")
    }

    private func replace(_ store: CollectionStore, scanned: IdentifiedCard, variant: PhysicalVariant? = .normal,
                         from mutation: CollectionMutation, with card: IdentifiedCard,
                         to finish: PhysicalVariant? = .normal) throws -> CollectionMutation? {
        try store.replaceIdentity(
            of: scanned, variant: variant, printRun: nil,
            previousCollectionKey: mutation.collectionKey,
            previousLedgerOperationIDs: mutation.ledgerOperationIDs, activityID: mutation.activityID,
            with: card, resolved: ResolvedVariant(variant: finish, resolution: .userConfirmed),
            pokemonPrintRun: nil)
    }

    func testIdentityReplacementWithSameFinishMovesTheCopyAsACorrection() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let (eevee, scanned) = try scanEevee(store)
        let vaporeon = try vaporeon()

        let swapped = try XCTUnwrap(try replace(store, scanned: eevee, from: scanned, with: vaporeon))

        XCTAssertNil(store.card(forKey: scanned.collectionKey))
        XCTAssertEqual(store.card(forKey: swapped.collectionKey)?.name, "Vaporeon")
        XCTAssertEqual(store.card(forKey: swapped.collectionKey)?.quantity, 1)
        XCTAssertEqual(swapped.activityID, scanned.activityID)
        XCTAssertEqual(swapped.ledgerOperationIDs.count, 2)
        XCTAssertEqual(Array(swapped.ledgerOperationIDs.prefix(1)), scanned.ledgerOperationIDs)

        // The scan's own acquisition moves with the copy, keeping its date.
        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        let added = try XCTUnwrap(activities.first { $0.id == scanned.activityID })
        XCTAssertEqual(added.kind, .added)
        XCTAssertEqual(added.collectionKey, swapped.collectionKey)
        XCTAssertEqual(added.name, "Vaporeon")
        XCTAssertEqual(activities.filter { $0.kind == .corrected }.count, 1)
        XCTAssertEqual(activities.reduce(0) { $0 + $1.signedQuantity }, 1)

        // A correction, never a sale: no disposal leg anywhere.
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertFalse(events.contains { $0.kind == .dispose })
        XCTAssertEqual(events.filter { $0.kind == .acquire }.count, 1)
        XCTAssertEqual(Set(events.filter { $0.kind == .correction }.map(\.deltaQuantity)), [-1, 1])
        XCTAssertEqual(InventoryLedger.quantities(from: events), [swapped.collectionKey: 1])
    }

    func testIdentityReplacementToTheSavedCardChangesNothing() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let (eevee, scanned) = try scanEevee(store)
        let eventCount = try context.fetch(FetchDescriptor<InventoryEvent>()).count

        XCTAssertThrowsError(try replace(store, scanned: eevee, from: scanned, with: eevee)) { error in
            XCTAssertEqual(error as? CollectionStoreError, .identityUnchanged)
        }
        XCTAssertEqual(store.card(forKey: scanned.collectionKey)?.quantity, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).count, eventCount)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectionActivity>()).count, 1)
    }

    func testIdentityReplacementChecksTheFinishAgainstTheNewPrinting() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let (eevee, scanned) = try scanEevee(store)

        // Pokémon edition is a print run, never a finish, on any printing.
        XCTAssertThrowsError(try replace(store, scanned: eevee, from: scanned, with: try vaporeon(),
                                         to: .firstEdition))
        XCTAssertEqual(store.card(forKey: scanned.collectionKey)?.quantity, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).count, 1)
    }

    func testIdentityReplacementIsUnavailableForGradedCopies() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let (eevee, scanned) = try scanEevee(store)
        store.card(forKey: scanned.collectionKey)?.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        try context.save()

        XCTAssertThrowsError(try replace(store, scanned: eevee, from: scanned, with: try vaporeon())) { error in
            XCTAssertEqual(error as? CollectionStoreError, .identityReplacementUnavailable)
        }
        XCTAssertNotNil(store.card(forKey: scanned.collectionKey))
    }

    func testIdentityReplacementJoinsAnOwnedCardAndUndoRemovesOnlyTheSwappedCopy() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let vaporeon = try vaporeon()
        let owned = try store.add(vaporeon, resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
                                  source: .catalog)
        let (eevee, scanned) = try scanEevee(store)

        let swapped = try XCTUnwrap(try replace(store, scanned: eevee, from: scanned, with: vaporeon))
        XCTAssertEqual(swapped.collectionKey, owned.collectionKey)
        XCTAssertEqual(store.card(forKey: owned.collectionKey)?.quantity, 2)

        try store.undo(swapped)

        XCTAssertNil(store.card(forKey: scanned.collectionKey))
        XCTAssertEqual(store.card(forKey: owned.collectionKey)?.quantity, 1)
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(InventoryLedger.quantities(from: events), [owned.collectionKey: 1])
        XCTAssertFalse(events.contains { $0.kind == .dispose })
    }

    func testSwappingBackToTheScannedCardNetsTheLedgerAndUndoRemovesIt() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let (eevee, scanned) = try scanEevee(store)
        let vaporeon = try vaporeon()

        let swapped = try XCTUnwrap(try replace(store, scanned: eevee, from: scanned, with: vaporeon))
        let back = try XCTUnwrap(try replace(store, scanned: vaporeon, from: swapped, with: eevee))

        XCTAssertEqual(back.collectionKey, scanned.collectionKey)
        XCTAssertEqual(back.ledgerOperationIDs.count, 3)
        XCTAssertNil(store.card(forKey: swapped.collectionKey))
        XCTAssertEqual(store.card(forKey: scanned.collectionKey)?.quantity, 1)
        var events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(InventoryLedger.quantities(from: events), [scanned.collectionKey: 1])

        try store.undo(back)

        XCTAssertTrue(try context.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
        events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertTrue(InventoryLedger.quantities(from: events).isEmpty)
        XCTAssertFalse(events.contains { $0.kind == .dispose })
        let activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        XCTAssertEqual(activities.reduce(0) { $0 + $1.signedQuantity }, 0)
    }

    func testIdentityReplacementOfARemovedScanReturnsNilWithoutWriting() throws {
        let context = try makeContext()
        let store = CollectionStore(context: context)
        let (eevee, scanned) = try scanEevee(store)
        try store.undo(scanned)
        let eventCount = try context.fetch(FetchDescriptor<InventoryEvent>()).count

        XCTAssertNil(try replace(store, scanned: eevee, from: scanned, with: try vaporeon()))
        XCTAssertTrue(try context.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).count, eventCount)
    }

    func testFailedIdentityReplacementSaveLeavesTheScanUntouched() throws {
        let context = try makeContext()
        let (eevee, scanned) = try scanEevee(CollectionStore(context: context))
        let failing = CollectionStore(context: context) { _ in throw CocoaError(.fileWriteUnknown) }

        XCTAssertThrowsError(try replace(failing, scanned: eevee, from: scanned, with: try vaporeon()))

        let store = CollectionStore(context: context)
        XCTAssertEqual(store.card(forKey: scanned.collectionKey)?.quantity, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectedCard>()).count, 1)
        let activity = try XCTUnwrap(try context.fetch(FetchDescriptor<CollectionActivity>()).first)
        XCTAssertEqual(activity.collectionKey, scanned.collectionKey)
        XCTAssertEqual(activity.name, "Eevee")
        let events = try context.fetch(FetchDescriptor<InventoryEvent>())
        XCTAssertEqual(InventoryLedger.quantities(from: events), [scanned.collectionKey: 1])
    }

    func testUndoWithMissingLineageDoesNotPartiallyMutateCollection() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "PRE")
        let store = CollectionStore(context: context)
        let mutation = try store.add(
            card,
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            source: .scan
        )
        let badMutation = CollectionMutation(
            collectionKey: mutation.collectionKey,
            activityID: mutation.activityID,
            didInsert: mutation.didInsert,
            ledgerOperationIDs: [UUID()]
        )

        XCTAssertThrowsError(try store.undo(badMutation))
        XCTAssertEqual(store.card(forKey: mutation.collectionKey)?.quantity, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CollectionActivity>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<InventoryEvent>()).count, 1)
    }

    func testPrintRunScanAggregatesLegacyUnqualifiedRow() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodePokemon(), setCode: "BASE1")
        let resolved = ResolvedVariant(variant: .normal, resolution: .userConfirmed)
        let legacy = CollectedCard(card: card, resolved: resolved)
        legacy.pokemonPrintRunRaw = PokemonPrintRun.firstEdition.rawValue
        context.insert(legacy)
        try context.save()

        let mutation = try! CollectionStore(context: context).add(
            card,
            resolved: resolved,
            source: .scan,
            pokemonPrintRun: .firstEdition,
            matchCatalogAliases: true
        )

        XCTAssertFalse(mutation.didInsert)
        XCTAssertEqual(mutation.collectionKey, legacy.collectionKey)
        XCTAssertEqual(legacy.quantity, 2)
    }

    func testSetCompletionIncludesNormalizedImportAlias() {
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "sv08.5"),
            name: "Prismatic Evolutions",
            code: "PRE",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 180,
            releaseDate: nil,
            sortRank: 1
        )
        let imported = completionCard(number: "076", variant: .reverse)
        imported.setCode = "Prismatic Evolutions"
        imported.catalogProviderID = "sv08.5-076"

        XCTAssertEqual(CatalogOwnershipIndex([imported]).progress(for: set).owned, 1)
    }

    func testStampedReprintDoesNotCompleteItsSourceExpansionSlot() throws {
        let stamped = try XCTUnwrap(
            PokemonStampedReleaseCatalog.entries(providerID: "swsh11-066").first?.variant
        )
        let owned = completionCard(number: "066", variant: stamped)
        owned.providerID = "swsh11-066"
        owned.catalogProviderID = "swsh11-066"
        owned.setName = "Trick or Trade 2023"
        owned.setCode = "TOT23"
        let lostOrigin = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "swsh11"),
            name: "Lost Origin",
            code: "LOR",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 196,
            releaseDate: nil,
            sortRank: 1
        )
        let gengar = CatalogCardSummary(
            game: .pokemon,
            providerID: "swsh11-066",
            setID: lostOrigin.catalogID,
            setName: lostOrigin.name,
            setCode: lostOrigin.code,
            name: "Gengar",
            collectorNumber: "066",
            thumbnailURL: nil,
            imageURL: nil
        )

        XCTAssertEqual(CatalogOwnershipIndex([owned]).progress(for: lostOrigin).owned, 0)
        XCTAssertFalse(CatalogOwnershipIndex([owned]).owns(gengar))
    }

    func testAddingStampedGengarStoresStampedReleaseMetadataAndArtwork() throws {
        let context = try makeContext()
        let card = IdentifiedCard.pokemon(try decodeStampedGengar(), setCode: "LOR")
        let stamped = try XCTUnwrap(
            PokemonStampedReleaseCatalog.entries(providerID: "swsh11-066").first?.variant
        )

        let mutation = try! CollectionStore(context: context).add(
            card,
            resolved: ResolvedVariant(variant: stamped, resolution: .userConfirmed),
            identityResolution: .printedIdentifier
        )
        let stored = try XCTUnwrap(CollectionStore(context: context).card(forKey: mutation.collectionKey))

        XCTAssertEqual(stored.setName, "Trick or Trade 2023")
        XCTAssertEqual(stored.setCode, "TOT23")
        XCTAssertEqual(stored.variantID, "trickOrTrade2023Holofoil")
        XCTAssertEqual(
            stored.imageURL,
            "https://tcgplayer-cdn.tcgplayer.com/product/515661_400w.jpg"
        )
        XCTAssertEqual(stored.thumbnailURL, stored.imageURL)
    }

    func testSetScreenCompletionInvalidatesOnlyForProgressDependencies() {
        let slot = summary(id: "set-1", number: "1")
        let set = CatalogSet(
            catalogID: slot.setID, name: slot.setName, code: slot.setCode,
            logoURL: nil, symbolURL: nil, cardCount: 1, releaseDate: nil, sortRank: 1
        )
        let staleIndex = CatalogSetCompletionIndex(completions: [
            set.id: SetCompletion(owned: 9, total: 10, unit: "variations")
        ])
        func inputs(
            set: CatalogSet = set, slots: [CatalogCardSummary] = [slot],
            loaded: Bool = true, revision: UInt = 1,
            index: CatalogSetCompletionIndex? = staleIndex,
            tier: PokemonMasterSetTier = .standard
        ) -> CatalogSetCompletionInputs {
            CatalogSetCompletionInputs(
                set: set, slots: slots, isFullyLoaded: loaded,
                ownershipRevision: revision, completions: index, tier: tier
            )
        }
        let baseline = inputs()
        XCTAssertEqual(baseline, inputs(), "Unchanged progress inputs reuse the cached count")
        XCTAssertNotEqual(baseline, inputs(loaded: false))
        XCTAssertNotEqual(baseline, inputs(revision: 2))
        XCTAssertNotEqual(baseline, inputs(slots: []))
        XCTAssertNotEqual(baseline, inputs(index: nil))
        XCTAssertNotEqual(baseline, inputs(tier: .expanded))
        XCTAssertNotEqual(baseline, inputs(set: set.withSortRank(2)))
        let owned = CatalogOwnershipIndex(rows: [])
        XCTAssertEqual(baseline.progress(ownership: owned), owned.progress(for: [slot]),
                       "Fully loaded slots take precedence over a stale directory index")
        XCTAssertEqual(inputs(loaded: false).progress(ownership: owned),
                       staleIndex.completion(for: set, tier: .standard))
    }

    func testSetQuerySortsByNumberAndPriceWithUnknownPricesLast() {
        let cards = [
            summary(id: "set-10", number: "10"),
            summary(id: "set-2", number: "2"),
            summary(id: "set-1", number: "1"),
            summary(id: "set-3", number: "3")
        ]
        let prices = [cards[0].id: 4.50, cards[1].id: 12.00]

        XCTAssertEqual(query(cards, sort: .numberLowToHigh).map(\.collectorNumber), ["1", "2", "3", "10"])
        XCTAssertEqual(query(cards, sort: .numberHighToLow).map(\.collectorNumber), ["10", "3", "2", "1"])
        XCTAssertEqual(query(cards, sort: .priceHighToLow, prices: prices).map(\.collectorNumber), ["2", "10", "1", "3"])
        XCTAssertEqual(query(cards, sort: .priceLowToHigh, prices: prices).map(\.collectorNumber), ["10", "2", "1", "3"])
    }

    func testPriceRequestIdentityRejectsStaleContentRequestsAndCancellation() {
        let content = UUID()
        let request = UUID()
        let identity = CatalogPriceRequestIdentity(
            contentGeneration: content,
            requestID: request
        )

        XCTAssertTrue(
            identity.matches(
                contentGeneration: content,
                requestID: request,
                isCancelled: false
            )
        )
        XCTAssertFalse(
            identity.matches(
                contentGeneration: UUID(),
                requestID: request,
                isCancelled: false
            )
        )
        XCTAssertFalse(
            identity.matches(
                contentGeneration: content,
                requestID: UUID(),
                isCancelled: false
            )
        )
        XCTAssertFalse(
            identity.matches(
                contentGeneration: content,
                requestID: nil,
                isCancelled: false
            )
        )
        XCTAssertFalse(
            identity.matches(
                contentGeneration: content,
                requestID: request,
                isCancelled: true
            )
        )
    }

    func testPriceLoadStateRejectsLateCompletionAfterContentChanges() {
        var state = CatalogPriceLoadState()
        let oldRequest = UUID()
        state.begin(requestID: oldRequest)
        XCTAssertTrue(state.isLoading)
        XCTAssertFalse(state.hasLoadedPrices)

        state.invalidate()
        state.finish(requestID: oldRequest, loaded: true)
        XCTAssertNil(state.requestID)
        XCTAssertFalse(state.isLoading)
        XCTAssertFalse(state.hasLoadedPrices)

        let currentRequest = UUID()
        state.begin(requestID: currentRequest)
        state.finish(requestID: currentRequest, loaded: true)
        XCTAssertNil(state.requestID)
        XCTAssertFalse(state.isLoading)
        XCTAssertTrue(state.hasLoadedPrices)
    }

    func testCatalogSetQuerySortsCollectorNumberSuffixesNaturally() {
        let cards = [
            magicSummary(id: "suffix-b", number: "525b"),
            magicSummary(id: "bare", number: "525"),
            magicSummary(id: "suffix-a", number: "525a")
        ]

        XCTAssertEqual(
            query(cards).map(\.collectorNumber),
            ["525", "525a", "525b"]
        )
    }

    func testSetQueryFiltersOwnedAndNotOwnedIncludingCatalogAliases() {
        let ownedSummary = summary(id: "set-1", number: "1")
        let unownedSummary = summary(id: "set-2", number: "2")
        let alias = completionCard(number: "1", variant: .normal)
        alias.providerID = "csv:Set|1"
        alias.catalogProviderID = ownedSummary.providerID

        XCTAssertEqual(
            query([ownedSummary, unownedSummary], ownership: .owned, ownedCards: [alias]).map(\.id),
            [ownedSummary.id]
        )
        XCTAssertEqual(
            query([ownedSummary, unownedSummary], ownership: .notOwned, ownedCards: [alias]).map(\.id),
            [unownedSummary.id]
        )
    }

    func testCatalogSummaryCarriesTreatmentAndQualifierWithoutChangingItsSlotID() throws {
        let summary = magicSummary(
            id: "printing",
            number: "429",
            treatments: [MagicTreatment.neonInk.id],
            qualifiers: [MagicTreatment.neonInk.id: "red"]
        )
        let decoded = try JSONDecoder().decode(
            CatalogCardSummary.self,
            from: JSONEncoder().encode(summary)
        )

        XCTAssertEqual(decoded.magicTreatmentIDsRaw, ["neonink"])
        XCTAssertEqual(decoded.magicTreatmentDisplayLabel, "Neon Ink · Red")
        XCTAssertEqual(decoded.id, summary.id)
    }

    func testBrowseOwnershipRequiresTreatmentWhenTheSummarySpecifiesOne() {
        let summary = magicSummary(
            id: "fic-10",
            number: "10",
            treatments: [MagicTreatment.surgeFoil.id]
        )
        let genericFoil = magicCompletionCard(number: "10", variant: .foil)
        let treatedFoil = magicCompletionCard(
            number: "10",
            variant: .foil,
            treatments: [.surgeFoil]
        )
        let nonfoil = magicCompletionCard(number: "10", variant: .nonfoil)

        XCTAssertFalse(CatalogOwnershipIndex([genericFoil]).owns(summary))
        XCTAssertFalse(CatalogOwnershipIndex([nonfoil]).owns(summary))
        XCTAssertTrue(CatalogOwnershipIndex([treatedFoil]).owns(summary))
        XCTAssertEqual(
            CatalogOwnershipIndex([genericFoil, treatedFoil]).quantity(of: summary),
            1
        )
    }

    func testMagicBrowseCountsTheFinishThatWasActuallySaved() throws {
        let id = "019615fa-4bec-41e8-9c4c-2c6f91bdefb2"
        let summary = magicSummary(id: id, number: "98", treatments: ["surgefoil"], finishes: ["nonfoil", "foil"])
        let replayed = try JSONDecoder().decode(CatalogCardSummary.self, from: JSONEncoder().encode(summary))
        XCTAssertEqual(replayed.magicFinishIDs, ["nonfoil", "foil"])

        let nonfoil = magicCompletionCard(number: "98", variant: .nonfoil)
        nonfoil.providerID = id
        let surge = magicCompletionCard(number: "98", variant: .foil, treatments: [.surgeFoil])
        surge.providerID = id
        let otherPrinting = magicCompletionCard(number: "98", variant: .nonfoil)
        otherPrinting.providerID = "00000000-0000-4000-8000-000000000098"
        otherPrinting.collectionKey = "another-printing"
        let ownership = CatalogOwnershipIndex([nonfoil, surge, otherPrinting])
        XCTAssertTrue(CatalogOwnershipIndex([nonfoil]).owns(replayed))
        XCTAssertEqual(ownership.quantity(of: replayed), 2)
        XCTAssertFalse(CatalogOwnershipIndex([otherPrinting]).owns(replayed))

        var foil = replayed
        foil.masterSetVariant = .foil
        XCTAssertEqual(ownership.matchingRows(for: foil).map(\.variantID), ["foil"])
        let foilOnly = magicSummary(id: id, number: "98", treatments: ["surgefoil"], finishes: ["foil"])
        XCTAssertFalse(CatalogOwnershipIndex([nonfoil]).owns(foilOnly))
    }

    func testSetCompletionDoesNotCreateATreatmentSlotAndKeepsSuffixesDistinct() {
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .magic, providerID: "fic"),
            name: "Final Fantasy Commander",
            code: "FIC",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 2,
            releaseDate: nil,
            sortRank: 1
        )
        let owned = [
            magicCompletionCard(number: "523a", variant: .foil),
            magicCompletionCard(number: "523a", variant: .foil, treatments: [.surgeFoil]),
            magicCompletionCard(number: "523b", variant: .foil)
        ]

        XCTAssertEqual(
            CatalogOwnershipIndex(owned).progress(for: set),
            SetCompletion(owned: 2, total: 2, unit: "cards")
        )
    }

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: CollectedCard.self, PriceRecord.self, CollectionActivity.self, InventoryEvent.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        return container.mainContext
    }

    private func completionCard(
        number: String,
        variant: PhysicalVariant,
        quantity: Int = 1
    ) -> CollectedCard {
        CollectedCard(
            collectionKey: "test:\(number)#\(variant.id)",
            game: .pokemon,
            providerID: "sv08.5-\(number)",
            name: "Card \(number)",
            setName: "Prismatic Evolutions",
            setCode: "PRE",
            cardNumber: number,
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: variant,
            variantResolution: .userConfirmed,
            quantity: quantity
        )
    }

    private func summary(
        id: String,
        number: String,
        treatments: [String] = []
    ) -> CatalogCardSummary {
        CatalogCardSummary(
            game: .pokemon,
            providerID: id,
            setID: CatalogSetID(game: .pokemon, providerID: "set"),
            setName: "Set",
            setCode: "SET",
            name: "Card \(number)",
            collectorNumber: number,
            thumbnailURL: nil,
            imageURL: nil,
            magicTreatmentIDsRaw: treatments
        )
    }

    private func magicSummary(
        id: String,
        number: String,
        treatments: [String] = [],
        qualifiers: [String: String] = [:],
        finishes: [String]? = nil
    ) -> CatalogCardSummary {
        CatalogCardSummary(
            game: .magic,
            providerID: id,
            setID: CatalogSetID(game: .magic, providerID: "fic"),
            setName: "Final Fantasy Commander",
            setCode: "FIC",
            name: "Fixture",
            collectorNumber: number,
            thumbnailURL: nil,
            imageURL: nil,
            magicTreatmentIDsRaw: treatments,
            magicTreatmentQualifiers: qualifiers,
            magicFinishIDs: finishes
        )
    }

    private func magicCompletionCard(
        number: String,
        variant: PhysicalVariant,
        treatments: [MagicTreatment] = []
    ) -> CollectedCard {
        CollectedCard(
            collectionKey: "magic:fic-\(number)#\(variant.id)",
            game: .magic,
            providerID: "fic-\(number)",
            name: "Fixture",
            setName: "Final Fantasy Commander",
            setCode: "FIC",
            cardNumber: number,
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: variant,
            variantResolution: .userConfirmed,
            magicTreatments: treatments
        )
    }

    private func query(
        _ cards: [CatalogCardSummary],
        sort: CatalogSetSort = .numberLowToHigh,
        ownership: CatalogOwnershipFilter = .all,
        ownedCards: [CollectedCard] = [],
        prices: [String: Double] = [:]
    ) -> [CatalogCardSummary] {
        CatalogSetQuery.apply(
            cards,
            search: "",
            sort: sort,
            ownership: ownership,
            owned: CatalogOwnershipIndex(ownedCards),
            prices: prices
        )
    }

    private func decodePokemon() throws -> TCGdexCard {
        let json = #"""
        {
          "id": "sv08.5-074", "localId": "074", "name": "Eevee",
          "image": "https://assets.tcgdex.net/en/sv/sv08.5/074", "rarity": "Common",
          "set": { "id": "sv08.5", "name": "Prismatic Evolutions", "cardCount": { "total": 180, "official": 131 } },
          "variants": { "firstEdition": false, "holo": false, "normal": true, "reverse": true }
        }
        """#
        return try JSONDecoder().decode(TCGdexCard.self, from: Data(json.utf8))
    }

    private func decodeStampedGengar() throws -> TCGdexCard {
        let json = #"""
        {
          "id": "swsh11-066", "localId": "066", "name": "Gengar",
          "image": "https://assets.tcgdex.net/en/swsh/swsh11/066", "rarity": "Rare Holo",
          "set": { "id": "swsh11", "name": "Lost Origin", "cardCount": { "total": 217, "official": 196 } },
          "variants": { "firstEdition": false, "holo": true, "normal": false, "reverse": true }
        }
        """#
        return try JSONDecoder().decode(TCGdexCard.self, from: Data(json.utf8))
    }

    // MARK: - Which sets were really printed twice

    /// The e-card sets never had a 1st Edition run — TCGdex reports
    /// `cardCount.firstEd == 0` for Expedition, Aquapolis and Skyridge, against
    /// non-zero counts for every set from Base Set to Neo Destiny. Splitting
    /// them invented a "Skyridge — 1st Edition" master set that never existed
    /// and cut the real set's completion across two impossible halves.
    func testECardSetsAreNotSplitIntoPrintRuns() {
        for id in ["ecard1", "ecard2", "ecard3"] {
            let set = catalogSet(id: id, name: "Skyridge")
            let runs = PokemonMasterSetDefinition.virtualSets(set)
            XCTAssertEqual(runs.count, 1, "\(id) had one print run")
            XCTAssertNil(runs[0].pokemonPrintRun)
            XCTAssertEqual(runs[0].name, "Skyridge", "no qualifier against nothing")
        }
    }

    /// Base Set 2 and Legendary Collection are the other zero-firstEd sets of
    /// the era and must not be split either.
    func testSetsWithoutAFirstEditionRunAreNotSplit() {
        for id in ["base4", "lc"] {
            XCTAssertEqual(
                PokemonMasterSetDefinition.virtualSets(catalogSet(id: id, name: "Base Set 2")).count,
                1
            )
        }
    }

    /// Base Set alone had three runs; the other nine split sets had two.
    func testPrintedTwiceSetsStillSplit() {
        let base = PokemonMasterSetDefinition.virtualSets(catalogSet(id: "base1", name: "Base Set"))
        XCTAssertEqual(base.map(\.pokemonPrintRun), [.firstEdition, .shadowless, .unlimited])

        for id in ["base2", "base3", "base5", "gym1", "gym2", "neo1", "neo2", "neo3", "neo4"] {
            let runs = PokemonMasterSetDefinition.virtualSets(catalogSet(id: id, name: "Jungle"))
            XCTAssertEqual(
                runs.map(\.pokemonPrintRun), [.firstEdition, .unlimited], "\(id) split wrongly"
            )
        }
    }

    func testScannerPrintRunChoicesUseTheSameEligibilityAsBrowse() {
        XCTAssertEqual(
            PokemonMasterSetDefinition.printRuns(forSetProviderID: "base1"),
            [.firstEdition, .shadowless, .unlimited]
        )
        XCTAssertEqual(
            PokemonMasterSetDefinition.printRuns(forSetProviderID: "GYM2"),
            [.firstEdition, .unlimited]
        )
        XCTAssertTrue(PokemonMasterSetDefinition.printRuns(forSetProviderID: "ecard3").isEmpty)
        XCTAssertTrue(PokemonMasterSetDefinition.printRuns(forSetProviderID: "lc").isEmpty)
    }

    private func catalogSet(id: String, name: String) -> CatalogSet {
        CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: id),
            name: name,
            code: name.prefix(3).uppercased(),
            logoURL: nil,
            symbolURL: nil,
            cardCount: 100,
            releaseDate: nil,
            sortRank: 1
        )
    }
}

final class PokemonChecklistBrowseTests: XCTestCase {
    @MainActor
    func testRootBrowseReplaysChecklistChangesAfterObserverRestarts() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil)
        let set = sampleSet(id: "fixture", name: "Fixture")
        try await store.publish(checklistSnapshot([set: [sampleSummary(set: set, name: "Pikachu")]]))
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: FakePokemonBrowseTransport(rows: [], sets: [:], cards: [:]),
            checklistStore: store, gameRegistry: .init(descriptors: [
                .init(game: .pokemon, displayName: "Pokémon", sortOrder: 0, capabilities: [.browse])
            ]))
        let model = BrowseViewModel(catalog: catalog, includesSealedProducts: false)
        await model.loadSets()
        let observer = Task { await model.observeCatalogUpdates() }
        defer { observer.cancel() }
        for _ in 0..<30 where model.catalogRevision == 0 {
            await catalog.invalidateSetCache(for: .pokemon)
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThan(model.catalogRevision, 0)
        model.searchText = "Raichu"
        let finished = await waitUntil { !model.isLoadingSearchFirstPages }
        XCTAssertTrue(finished)
        XCTAssertEqual(model.searchState, .empty(needsSealedSetup: false))

        model.suspendSearch()
        observer.cancel()
        await observer.value
        try await store.publish(checklistSnapshot([set: [sampleSummary(set: set, name: "Raichu")]]))
        await catalog.invalidateSetCache(for: .pokemon)
        model.resumeSearch()
        let resumedObserver = Task { await model.observeCatalogUpdates() }
        defer { resumedObserver.cancel() }
        let refreshed = await waitUntil { model.searchResults.map(\.name) == ["Raichu"] }
        XCTAssertTrue(refreshed)
    }

    func testSearchOnlyInvalidatesWhenItsChecklistScopeChanges() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PokemonChecklistStore(root: root, bundle: nil)
        let selected = sampleSet(id: "selected", name: "Selected")
        let unrelated = sampleSet(id: "unrelated", name: "Unrelated")
        let match = sampleSummary(set: selected, name: "Pikachu")
        try await store.publish(checklistSnapshot([selected: [match]]))

        for published in [unrelated, selected] {
            let paused = expectation(description: "Search yielded before reading its checklist")
            let gate = ChecklistScanGate(started: paused)
            let search = Task {
                try await store.search("pikachu", sets: [selected], offset: 0, limit: 60) {
                    await gate.pause()
                }
            }
            await fulfillment(of: [paused], timeout: 2)
            do {
                try await store.publish(checklistSnapshot([published: [sampleSummary(set: published, name: "Raichu")]]))
            } catch {
                await gate.release()
                search.cancel()
                throw error
            }
            await gate.release()
            if published == unrelated {
                let page = try await search.value
                XCTAssertEqual(page.items.map(\.providerID), [match.providerID])
            } else {
                do {
                    _ = try await search.value
                    XCTFail("A changed checklist in the search scope must invalidate the page")
                } catch CatalogLookupError.staleCatalog {
                }
            }
        }
    }

    func testReviewedFinishReplacesIdentityOnlyChecklistRow() throws {
        let setID = CatalogSetID(game: .pokemon, providerID: "future")
        let identity = CatalogCardSummary(game: .pokemon, providerID: "future-001", setID: setID,
            setName: "Future Set", setCode: "FTR", name: "Pikachu", collectorNumber: "001",
            thumbnailURL: nil, imageURL: nil)
        let supplement = PokemonCatalogAdditionalVariant(
            providerCardID: identity.providerID, canonicalName: identity.name,
            variantID: "holo", providerType: "holo",
            evidenceURLs: ["https://example.com/card", "https://example.org/card"]
        )
        let descriptor = PokemonCatalogSetDescriptor(
            providerSetID: setID.providerID, displayName: identity.setName, releaseDate: nil, releaseOrder: nil,
            recognitionKind: .notScannable, printedCode: nil, officialCount: nil, printedPrefix: nil,
            catalogLocalIDPrefix: nil, localIDPadWidth: nil, scanEnabled: false, logoURL: nil, symbolURL: nil,
            additionalVariants: [supplement]
        )
        let registry = PokemonCatalogRegistry(release: .init(revision: 1, generatedAt: .now, sets: [descriptor]))
        let projected = PokemonChecklistReviewedProjection.addingAdditionalVariants(to: [identity], registry: registry)

        XCTAssertEqual(projected.count, 1)
        let slot = try XCTUnwrap(projected.first)
        XCTAssertEqual(slot.providerID, identity.providerID)
        XCTAssertEqual(slot.masterSetVariant, .holo)
        XCTAssertFalse(slot.isExpandedMasterSetVariant)
        XCTAssertTrue(slot.isSoleSlotForCard)

        let withdrawn = PokemonCatalogRegistry(release: .init(revision: 2, generatedAt: .now, sets: []))
        XCTAssertEqual(PokemonChecklistReviewedProjection.addingAdditionalVariants(to: [identity], registry: withdrawn), [identity])
    }

    func testInstalledBrowseSearchFindsExactShortNamesAndCollectorNumbersOffline() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = FakePokemonBrowseTransport()
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: transport, checklistStore: store)

        let names = try await catalog.searchCards(named: "N", game: .pokemon, setIDs: [], cursor: nil)
        XCTAssertEqual(Set(names.items.filter { $0.name == "N" }.map(\.providerID)),
                       ["bw3-101", "bw3-92", "bw5-96", "xy10-105", "xy10-105a"])
        XCTAssertEqual(names.items.filter { $0.name != "N" }.map(\.providerID), ["exu-N"])
        let punctuatedPlan = try await catalog.searchCards(named: "N’s Plan", game: .pokemon, setIDs: [], cursor: nil)
        let plainPlan = try await catalog.searchCards(named: "ns plan", game: .pokemon, setIDs: [], cursor: nil)
        XCTAssertFalse(plainPlan.items.isEmpty)
        XCTAssertEqual(plainPlan.items.map(\.id), punctuatedPlan.items.map(\.id))
        let scope = CatalogSetID(game: .pokemon, providerID: "pl4")
        let number = try await catalog.searchCards(named: "AR1", game: .pokemon, setIDs: [scope], cursor: nil)
        XCTAssertEqual(number.items.map(\.providerID), ["pl4-AR1"])
        let card = try XCTUnwrap(number.items.first)
        let installed = await catalog.installedDetails(for: card)
        XCTAssertEqual(installed?.card.providerID, card.providerID)
        XCTAssertEqual(installed?.set.catalogID, scope)
        XCTAssertNil(installed?.collectionWriteUnavailableReason)
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.set + counts.card, 0)
    }

    func testInstalledSearchAcceptsPrintedSubsetNumbersAndNamesBesideNumbers() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = FakePokemonBrowseTransport()
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: transport, checklistStore: store)
        _ = try await catalog.sets(for: .pokemon)
        func search(_ query: String) async throws -> Set<String> {
            Set(try await catalog.searchCards(named: query, game: .pokemon, setIDs: [], cursor: nil).items.map(\.providerID))
        }

        let trainerGallery: Set = ["swsh9tg-TG05", "swsh10tg-TG05", "swsh11tg-TG05", "swsh12tg-TG05"]
        let bare = try await search("TG05")
        XCTAssertEqual(bare, trainerGallery)
        // The subset total is printed as `TG30` but the set holds 32 TG cards,
        // so the printed form must read the same as the bare number.
        let printedSubset = try await search("TG05/TG30")
        XCTAssertEqual(printedSubset, trainerGallery)
        let scopedSubset = try await search("BRS TG05/TG30")
        XCTAssertEqual(scopedSubset, ["swsh9tg-TG05"])
        let galarianGallery = try await search("GG01/GG70")
        XCTAssertEqual(galarianGallery, ["swsh12.5gg-GG01"])
        let radiantCollection = try await search("RC5/RC32")
        XCTAssertTrue(radiantCollection.contains("g1-RC5"))

        // Astral Radiance and Silver Tempest both print Gardevoir as TG05.
        let nameThenNumber = try await search("Gardevoir TG05")
        XCTAssertEqual(nameThenNumber, ["swsh10tg-TG05", "swsh12tg-TG05"])
        let numberThenName = try await search("TG05 Pikachu")
        XCTAssertEqual(numberThenName, ["swsh11tg-TG05"])
        let nameThenPrinted = try await search("Zekrom TG05/TG30")
        XCTAssertEqual(nameThenPrinted, ["swsh9tg-TG05"])
        let nameThenSubset = try await search("Charizard RC5")
        XCTAssertEqual(nameThenSubset, ["g1-RC5"])

        // Existing forms keep their exact results.
        let fraction = try await search("163/149")
        XCTAssertEqual(fraction, ["sm1-163"])
        let scopedFraction = try await search("SUM 163/149")
        XCTAssertEqual(scopedFraction, ["sm1-163"])
        let wrongName = try await search("Charizard TG05")
        XCTAssertTrue(wrongName.isEmpty)

        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.set + counts.card, 0)
    }

    func testInstalledPokemonSearchFindsIllustratorAndShowsCreditOffline() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = FakePokemonBrowseTransport()
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: transport, checklistStore: store)
        let set = CatalogSetID(game: .pokemon, providerID: "base1", pokemonPrintRun: .unlimited)
        let page = try await catalog.searchCards(named: "Mitsuhiro Arita", game: .pokemon, setIDs: [set], cursor: nil)
        let charizard = try XCTUnwrap(page.items.first { $0.providerID == "base1-4" })
        XCTAssertEqual(charizard.illustrators, ["Mitsuhiro Arita"])
        let installed = await catalog.installedDetails(for: charizard)
        XCTAssertEqual(installed?.card.illustrators, ["Mitsuhiro Arita"])
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.set + counts.card, 0)
    }

    func testCardCorrectionSearchesFindTheCardFromWhatTheScannerRead() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = FakePokemonBrowseTransport()
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: transport, checklistStore: store)
        _ = try await catalog.sets(for: .pokemon)
        func search(_ query: String) async throws -> Set<String> {
            Set(try await catalog.searchCards(named: query, game: .pokemon, setIDs: [], cursor: nil).items.map(\.providerID))
        }

        // A Trainer Gallery reading pre-fills its printed subset number.
        let subset = ScanIdentifier.pokemonHistorical(.init(
            number: PokemonPrintedNumberEvidence(localID: "TG05", denominator: 30, scheme: .subset(prefix: "TG")),
            titleCandidates: ["gardevoir"]))
        let add = CardCorrectionRequest(game: .pokemon, mode: .add,
            searchText: PokemonRecognitionAdapter.catalogSearchText(for: subset), titleReadings: ["gardevoir"])
        XCTAssertEqual(add.initialQuery, "TG05/TG30")
        let prefilled = try await search(add.initialQuery)
        XCTAssertEqual(prefilled, ["swsh9tg-TG05", "swsh10tg-TG05", "swsh11tg-TG05", "swsh12tg-TG05"])

        // A modern reading pre-fills the fraction without the set code, so
        // the same number in another set with that count still shows.
        let svi = PokemonSetDefinition(printedCode: "SVI", tcgdexSetID: "sv01", officialCount: 198, releaseIndex: 0)
        let modern = ScanIdentifier.pokemon(setCode: "SVI", cardNumber: "025", printedTotal: 198, setDefinition: svi)
        XCTAssertEqual(PokemonRecognitionAdapter.catalogSearchText(for: modern), "25/198")
        let fraction = try await search("25/198")
        XCTAssertTrue(fraction.contains("sv01-025"))

        // The replaced card is found for the Current row, and its finishes are
        // the chips a person picks between.
        let current = CatalogDetailLookup(game: .pokemon, providerID: "g1-RC5", printRun: nil, name: "Charizard", setCode: "GEN")
        let found = try await current.summary(in: catalog)
        let summary = try XCTUnwrap(found)
        XCTAssertEqual(summary.providerID, "g1-RC5")
        let installed = await catalog.installedDetails(for: summary)
        let details = try XCTUnwrap(installed)
        XCTAssertFalse(CardCorrectionPicker.physicalChoices(for: details.card, summary: summary).isEmpty)
        XCTAssertFalse(CardCorrectionPicker.physicalChoices(for: details.card, summary: summary)
            .contains { $0.id == PhysicalVariant.firstEdition.id })

        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.set + counts.card, 0)
    }

    func testUnnumberedSunMoonEnergyUsesNamesAndKeepsWaveFoilDistinct() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = FakePokemonBrowseTransport()
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: transport, checklistStore: store)
        let setID = CatalogSetID(game: .pokemon, providerID: "sm1")
        let identities = Set((164...172).map { "sm1-\($0)" })
        let waveProducts = Dictionary(uniqueKeysWithValues: zip(164...172,
            [662712, 662711, 662714, 208685, 208684, 662710, 662708, 662713, 662709]))
        let page = try await catalog.searchCards(named: "Energy", game: .pokemon, setIDs: [setID], cursor: nil)
        let unnumbered = page.items.filter { identities.contains($0.providerID) }
        XCTAssertEqual(Set(unnumbered.map(\.providerID)), identities)
        for summary in unnumbered {
            XCTAssertNil(summary.printedCollectorNumber)
            XCTAssertTrue(summary.setAndCollectorLabel.hasSuffix(" Unnumbered"))
            let detail = await catalog.installedDetails(for: summary)
            let resolved = try XCTUnwrap(detail).card
            XCTAssertEqual(resolved.providerID, summary.providerID)
            XCTAssertEqual(resolved.cardNumber, summary.collectorNumber)
            XCTAssertEqual(resolved.displayCardNumber, "Unnumbered")
            XCTAssertEqual(Set(VariantResolver.options(for: resolved.variantEvidence)), [.normal, .reverse, .waveFoil])
            let wave = CardPricing.tcgplayerProductID(for: resolved, variant: .waveFoil, printRun: nil)
            let localID = try XCTUnwrap(Int(summary.collectorNumber))
            XCTAssertEqual(wave, try XCTUnwrap(waveProducts[localID]))
            XCTAssertNotEqual(wave, CardPricing.tcgplayerProductID(for: resolved, variant: .reverse, printRun: nil))
        }
        let numeric = try await catalog.searchCards(named: "164/149", game: .pokemon, setIDs: [setID], cursor: nil)
        XCTAssertTrue(numeric.items.isEmpty)
        let numbered = try await catalog.searchCards(named: "163/149", game: .pokemon, setIDs: [setID], cursor: nil)
        XCTAssertEqual(numbered.items.map(\.providerID), ["sm1-163"])

        let inputs = CatalogSetPresentationInputs(setID: setID, contentGeneration: UUID(), cards: page.items,
            search: "164", sort: .numberLowToHigh, ownership: .all, ownershipRevision: 0, tier: .standard, prices: [:])
        let setSearch = try await CatalogSetPresentationBuilder().groups(for: inputs, owned: CatalogOwnershipIndex(rows: []))
        XCTAssertTrue(setSearch.isEmpty)
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.set + counts.card, 0)
    }

    func testUnnumberedExpansionEnergyCanBeFoundAndOpenedOffline() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = FakePokemonBrowseTransport()
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: transport, checklistStore: store)
        let families = [("sm9", "2019", Array(184424...184432)),
                        ("swsh1", "2020", Array(208031...208038) + [209565]),
                        ("tcgplayer:2948:2022", "2022", Array(264247...264254))]
        for (providerSet, year, products) in families {
            let setID = CatalogSetID(game: .pokemon, providerID: providerSet)
            let page = try await catalog.searchCards(named: "Energy \(year)", game: .pokemon, setIDs: [setID], cursor: nil)
            XCTAssertEqual(Set(page.items.map(\.providerID)), Set(products.map { "tcgplayer:\($0)" }))
            for summary in page.items {
                XCTAssertNil(summary.printedCollectorNumber)
                XCTAssertTrue(summary.displayName.hasSuffix(year))
                let installed = await catalog.installedDetails(for: summary)
                let card = try XCTUnwrap(installed).card
                XCTAssertEqual(card.displayCardNumber, "Unnumbered")
                XCTAssertEqual(card.providerID, summary.providerID)
                XCTAssertEqual(Set(VariantResolver.options(for: card.variantEvidence)), [.normal, .reverse])
                let expectedProduct = try XCTUnwrap(Int(summary.providerID.dropFirst("tcgplayer:".count)))
                for variant in [PhysicalVariant.normal, .reverse] {
                    XCTAssertTrue(PokemonVariantPolicy.allowsAcquisition(of: card, finish: variant, printRun: nil))
                    XCTAssertEqual(CardPricing.tcgplayerProductID(for: card, variant: variant, printRun: nil), expectedProduct)
                }
                XCTAssertNil(CardPricing.tcgplayerProductID(for: card, variant: .waveFoil, printRun: nil))
            }
            let first = try XCTUnwrap(page.items.first)
            let coldDetails = try await catalog.details(for: first)
            XCTAssertEqual(coldDetails.card.providerID, first.providerID)
            let numeric = try await catalog.searchCards(named: first.collectorNumber, game: .pokemon, setIDs: [setID], cursor: nil)
            XCTAssertTrue(numeric.items.isEmpty)
        }
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.set + counts.card, 0)
        let brilliantStars = CatalogSetID(game: .pokemon, providerID: "swsh9")
        let brilliantStarsChecklist = await store.mergedChecklist(for: brilliantStars)
        XCTAssertFalse(try XCTUnwrap(brilliantStarsChecklist).contains { $0.providerID == "tcgplayer:264247" })
    }

    func testUnnumberedDeckExclusivesAppearAsTheirOwnOfflineBrowseSet() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = FakePokemonBrowseTransport()
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let coordinator = PokemonCatalogCoordinator(checklistStore: store, rolloutMode: .bundledValidationOnly)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: transport, checklistStore: store, catalogCoordinator: coordinator)
        let setID = CatalogSetID(game: .pokemon, providerID: "tcgplayer:1840:2013")
        let sets = try await catalog.sets(for: .pokemon)
        XCTAssertEqual(sets.first { $0.catalogID == setID }?.name, "2013 Basic Energy (Deck Exclusives)")
        let expected = [126301, 126302, 126303, 126304, 126305, 127167, 135027, 135028, 135029]
        let page = try await catalog.searchCards(named: "Energy 2013", game: .pokemon, setIDs: [setID], cursor: nil)
        XCTAssertEqual(Set(page.items.map(\.providerID)), Set(expected.map { "tcgplayer:\($0)" }))
        let checklist = await store.mergedChecklist(for: setID)
        XCTAssertEqual(checklist?.count, 18)
        for summary in page.items {
            XCTAssertNil(summary.printedCollectorNumber)
            let detail = try await catalog.details(for: summary)
            XCTAssertEqual(detail.card.displayCardNumber, "Unnumbered")
            XCTAssertEqual(detail.card.providerID, summary.providerID)
            XCTAssertEqual(Set(VariantResolver.options(for: detail.card.variantEvidence)), [.normal, .holo])
            XCTAssertEqual(CardPricing.tcgplayerProductID(for: detail.card, variant: .holo, printRun: nil), Int(summary.collectorNumber))
        }
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.set + counts.card, 0)
    }

    func testUnnumberedLeagueEnergyUsesItsOwnPrintingAndFinishOffline() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = FakePokemonBrowseTransport()
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let coordinator = PokemonCatalogCoordinator(checklistStore: store, rolloutMode: .bundledValidationOnly)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: transport, checklistStore: store, catalogCoordinator: coordinator)
        let sets = try await catalog.sets(for: .pokemon)
        let families: [(Int, Int, Int, PhysicalVariant)] = [
            (2005, 6, 178489, .normal), (2006, 6, 220260, .normal),
            (2009, 8, 153249, .holo), (2010, 8, 145559, .normal)
        ]
        for (year, count, grassProduct, finish) in families {
            let setID = CatalogSetID(game: .pokemon, providerID: "tcgplayer:1539:\(year)")
            let set = try XCTUnwrap(sets.first { $0.catalogID == setID })
            if year == 2009 { XCTAssertTrue(set.name.contains("Crosshatch")) }
            let page = try await catalog.searchCards(named: "Energy \(year)", game: .pokemon, setIDs: [setID], cursor: nil)
            XCTAssertEqual(page.items.count, count)
            let grass = try XCTUnwrap(page.items.first { $0.name == "Grass Energy" })
            XCTAssertNil(grass.printedCollectorNumber)
            XCTAssertNotNil(grass.imageURL)
            let detail = try await catalog.details(for: grass)
            XCTAssertEqual(detail.card.providerID, "tcgplayer:\(grassProduct)")
            XCTAssertEqual(detail.card.displayCardNumber, "Unnumbered")
            XCTAssertEqual(VariantResolver.options(for: detail.card.variantEvidence), [finish])
            XCTAssertEqual(CardPricing.tcgplayerProductID(for: detail.card, variant: finish, printRun: nil), grassProduct)
            XCTAssertNil(CardPricing.tcgplayerProductID(for: detail.card, variant: .reverse, printRun: nil))
        }
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.set + counts.card, 0)
    }

    func testVivillonArtworkPrintingsStaySeparateInBrowseAndHaveExactMarketHandles() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = FakePokemonBrowseTransport()
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: transport, checklistStore: store)
        let setID = CatalogSetID(game: .pokemon, providerID: "xy1")
        let page = try await catalog.searchCards(named: "XY 17/146", game: .pokemon, setIDs: [setID], cursor: nil)
        XCTAssertEqual(Set(page.items.map(\.providerID)), ["xy1-17", "tcgplayer:90395"])
        XCTAssertEqual(Set(page.items.map(\.displayName)), ["Vivillon · Meadow", "Vivillon · High Plains"])
        let meadowOnly = try await catalog.searchCards(named: "Vivillon Meadow", game: .pokemon, setIDs: [setID], cursor: nil)
        XCTAssertEqual(Set(meadowOnly.items.map(\.providerID)), ["xy1-17"])

        let checklist = await store.mergedChecklist(for: setID)
        let cards = try XCTUnwrap(checklist).filter { $0.name == "Vivillon" }
        let meadowSlots = cards.filter { $0.providerID == "xy1-17" }
        XCTAssertEqual(meadowOnly.items.map(\.masterSetVariant), meadowSlots.map(\.masterSetVariant))
        let groups = CatalogCardDisplayGrouping.groups(for: cards)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.reduce(0) { $0 + $1.summaries.count }, 5)
        XCTAssertEqual(cards.filter(\.isExpandedMasterSetVariant).compactMap(\.masterSetVariant), [.pokemonFoilPattern("cosmos")])
        let highPlains = try XCTUnwrap(page.items.first { $0.providerID == "tcgplayer:90395" })
        let loaded = try await catalog.details(for: highPlains)
        XCTAssertEqual(loaded.card.providerID, "tcgplayer:90395")
        let meadowDetails = await catalog.installedDetails(for: try XCTUnwrap(meadowOnly.items.first))
        let meadow = try XCTUnwrap(meadowDetails).card
        for variant in [PhysicalVariant.holo, .reverse] {
            XCTAssertEqual(CardPricing.tcgplayerProductID(for: meadow, variant: variant, printRun: nil), 91249)
            XCTAssertEqual(CardPricing.tcgplayerProductID(for: loaded.card, variant: variant, printRun: nil), 90395)
        }
        XCTAssertNil(CardPricing.tcgplayerProductID(for: meadow, variant: .pokemonFoilPattern("cosmos"), printRun: nil))
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.set + counts.card, 0)
    }

    /// The same bundled, offline workload is used before and after the repair.
    /// These timings describe projection work, not device frame/hang acceptance.
    func testDestinedRivalsEntryAndTypingWorkload() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PokemonChecklistStore(root: root, bundle: Bundle.main)
        let clock = ContinuousClock()
        let directoryStart = clock.now
        let entries = await store.mergedEntries()
        let directoryTime = directoryStart.duration(to: clock.now)
        let entry = try XCTUnwrap(entries.first { $0.set.name == "Destined Rivals" })
        let checklistStart = clock.now
        let loaded = await store.mergedChecklist(for: entry.set.catalogID)
        let cards = try XCTUnwrap(loaded).filter { !$0.isExpandedMasterSetVariant }
        let checklistTime = checklistStart.duration(to: clock.now)
        let owned = CatalogOwnershipIndex(rows: [])
        let completionStart = clock.now
        _ = await CatalogSetCompletionBuilder(checklistStore: store).build(
            sets: entries.map(\.set), ownership: owned, tier: .standard
        )
        let completionTime = completionStart.duration(to: clock.now)
        let queries = ["", "", "c", "cy", "cyn", "cynt", "cynth", "cynthia", "", "c", "", ""]
        let builder = CatalogSetPresentationBuilder()
        let generation = UUID()
        var times: [Duration] = []
        for search in queries {
            let start = clock.now
            let inputs = CatalogSetPresentationInputs(setID: entry.set.catalogID,
                contentGeneration: generation, cards: cards, search: search, sort: .numberLowToHigh,
                ownership: .all, ownershipRevision: 0, tier: .standard, prices: [:])
            let groups = try await builder.groups(for: inputs, owned: owned)
            times.append(start.duration(to: clock.now))
            XCTAssertFalse(groups.isEmpty)
        }
        print("BROWSE_WORKLOAD slots=\(cards.count) directory=\(directoryTime) checklist=\(checklistTime) completion=\(completionTime) projections=\(times)")
        let diagnostics = await builder.diagnostics
        XCTAssertEqual(diagnostics.preparations, 1)
        print("BROWSE_OPERATIONS preparations=\(diagnostics.preparations) priceSorts=\(diagnostics.priceSorts) projections=\(diagnostics.projections)")
    }

    func testVirtualEditionDetailsKeepRequestedContextWhileSharingPayload() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = CatalogSet(catalogID: .init(game: .pokemon, providerID: "virtual", pokemonPrintRun: .firstEdition),
            name: "Virtual — 1st Edition", code: "VIR", logoURL: nil, symbolURL: nil, cardCount: 1, releaseDate: nil, sortRank: 1)
        let unlimited = CatalogSet(catalogID: .init(game: .pokemon, providerID: "virtual", pokemonPrintRun: .unlimited),
            name: "Virtual — Unlimited", code: "VIR", logoURL: nil, symbolURL: nil, cardCount: 1, releaseDate: nil, sortRank: 1)
        let a = sampleSummary(set: first, name: "Card")
        let b = sampleSummary(set: unlimited, name: "Card")
        let bundled = root.appendingPathComponent("bundled")
        try await writeSnapshot([first: [a], unlimited: [b]], to: bundled)
        let provider = try decode(TCGdexSetCatalog.self, from: #"{"id":"virtual","name":"Virtual","cards":[{"id":"virtual-001","localId":"001","name":"Card"}],"cardCount":{"total":1,"official":1}}"#)
        let card = try decode(TCGdexCard.self, from: #"{"id":"virtual-001","localId":"001","name":"Card","set":{"id":"virtual","name":"Virtual","cardCount":{"total":1,"official":1}}}"#)
        let transport = FakePokemonBrowseTransport(sets: ["virtual": provider], cards: ["virtual-001": card], cardDelayNanoseconds: 100_000_000)
        let catalog = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")), pokemonTransport: transport,
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("downloaded"), bundle: nil, bundledRoot: bundled))
        async let firstDetail = catalog.details(for: a)
        async let unlimitedDetail = catalog.details(for: b)
        let (left, right) = try await (firstDetail, unlimitedDetail)
        XCTAssertEqual(left.set.catalogID, first.catalogID)
        XCTAssertEqual(right.set.catalogID, unlimited.catalogID)
        let cached = try await catalog.details(for: b)
        XCTAssertEqual(cached.set.pokemonPrintRun, .unlimited)
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.card, 1)
    }

    func testOfflineModernPokemonCardResolvesWithoutProviderRequests() async throws {
        // The fixture reuses a finish-certified card ID; this covers the uncertified path.
        try await PokemonFinishCoverage.$certifiedForTesting.withValue([:]) {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let set = CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: "sv10"),
                name: "Destined Rivals",
                code: "DRI",
                logoURL: nil,
                symbolURL: nil,
                cardCount: 182,
                releaseDate: nil,
                sortRank: 1
            )
            let summary = CatalogCardSummary(
                game: .pokemon,
                providerID: "sv10-085",
                setID: set.catalogID,
                setName: set.name,
                setCode: set.code,
                name: "Example Pokémon",
                collectorNumber: "085",
                thumbnailURL: URL(string: "https://example.com/card-small.png"),
                imageURL: URL(string: "https://example.com/card-large.png")
            )
            let snapshot = PokemonChecklistSnapshot(
                manifest: PokemonChecklistSnapshotManifest(
                    schemaVersion: PokemonChecklistSnapshotVersion.schema,
                    rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
                    generatedAt: .now,
                    directoryFingerprint: "fixture",
                    entries: [PokemonChecklistSnapshotEntry(
                        set: set,
                        providerID: "sv10",
                        providerFingerprint: "fixture",
                        resource: "sets/sv10.json"
                    )]
                ),
                checklists: [set.id: [summary]]
            )
            let store = PokemonChecklistStore(root: root, bundle: nil)
            try await store.publish(snapshot)
            let offline = PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: root, bundle: nil)
            )

            let offlineCard = await offline.card(
                providerSetID: "SV10",
                localID: "085",
                expectedOfficialCount: 182
            )
            let card = try XCTUnwrap(offlineCard)
            XCTAssertEqual(card.id, "sv10-085")
            XCTAssertEqual(card.name, "Example Pokémon")
            XCTAssertNil(card.pricing)
            XCTAssertNil(card.variants)
            XCTAssertEqual(card.highImageURL, URL(string: "https://example.com/card-large.png"))

            let identified = IdentifiedCard.pokemon(card, setCode: "DRI")
            XCTAssertEqual(
                VariantResolver.resolve(identified.variantEvidence),
                .needsChoice(options: [], lockDidNotApply: nil)
            )
        }
    }

    func testProvisionalBundledScanRechecksSameCatalogAfterExactChecklistInstalls() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await ChecklistScanFixture(root: root)

        let fallback = try await fixture.catalog.resolution(for: fixture.identifier)
        XCTAssertEqual(fallback.path, .offlineFallback)
        XCTAssertEqual(fallback.card.variantEvidence.catalogVariants, [.normal])
        let sessionCard = await fixture.catalog.cachedCard(for: fixture.identifier)
        XCTAssertNil(sessionCard)

        let adapters = await fixture.catalog.registeredGameCatalogAdapters
        let adapter = try XCTUnwrap(adapters.pokemonCatalog)
        let enriched = await adapter.recoveringArtwork(for: fallback,
            identifier: try adapter.prepareLookupIdentifier(fixture.identifier))
        XCTAssertNotNil(enriched.card.storedImageURL)
        XCTAssertEqual(enriched.path, .offlineFallback)
        let coldDisk = ResolvedPokemonCardCache(root: fixture.diskRoot, appVersion: "test")
        let cachedFallback = await coldDisk.card(for: fixture.key)
        XCTAssertNil(cachedFallback)

        try await fixture.store.publish(fixture.snapshot(.holo, fingerprint: fixture.currentFingerprint))
        let current = try await fixture.catalog.resolution(for: fixture.identifier)
        XCTAssertEqual(current.path, .cacheHit)
        XCTAssertEqual(current.card.variantEvidence.catalogVariants, [.holo])
        let counts = await fixture.source.requestCounts()
        XCTAssertEqual(counts.primary, 1)
        XCTAssertEqual(counts.fallback, 1)
    }

    func testExactBundledChecklistBeatsUnknownDownloadedChecklistAndDiskFingerprint() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await ChecklistScanFixture(root: root, exactBundle: true)
        try await fixture.store.publish(fixture.snapshot(.normal, fingerprint: nil))
        let old = try XCTUnwrap(PokemonOfflineCardFactory.card(in: fixture.snapshot(.normal, fingerprint: nil),
            providerSetID: fixture.set.providerID, localID: "001", expectedOfficialCount: 100))
        await fixture.disk.store(card: old, setCode: fixture.set.code, key: fixture.key)

        let selected = await fixture.store.loadedChecklist(for: fixture.set.catalogID,
            providerFingerprint: fixture.currentFingerprint)
        XCTAssertEqual(selected?.source, .bundled)
        XCTAssertEqual(selected?.entry.providerFingerprint, fixture.currentFingerprint)
        let current = try await fixture.catalog.resolution(for: fixture.identifier)
        XCTAssertEqual(current.path, .cacheHit)
        XCTAssertEqual(current.card.variantEvidence.catalogVariants, [.holo])
        let counts = await fixture.source.requestCounts()
        XCTAssertEqual(counts.primary + counts.fallback, 0)
        let reopened = ResolvedPokemonCardCache(root: fixture.diskRoot, appVersion: "test")
        let legacy = await reopened.card(for: fixture.key)
        XCTAssertNil(legacy?.catalogFingerprint)
        XCTAssertEqual(legacy?.card.catalogVariants, [.normal])
    }

    func testExactChecklistPublicationDuringProvisionalScanCannotLeaveStaleSessionHit() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await ChecklistScanFixture(root: root)
        let started = expectation(description: "The scan read the bundled checklist")
        let gate = ChecklistScanGate(started: started)
        let inFlight = Task {
            try await PokemonOfflineCatalog.$didReadChecklistForTesting.withValue({ fingerprint in
                if fingerprint == fixture.oldFingerprint { await gate.pause() }
            }) {
                try await fixture.catalog.resolution(for: fixture.identifier)
            }
        }
        await fulfillment(of: [started], timeout: 5)
        do {
            try await fixture.store.publish(fixture.snapshot(.holo, fingerprint: fixture.currentFingerprint))
        } catch {
            await gate.release()
            throw error
        }
        await gate.release()

        let first = try await inFlight.value
        XCTAssertEqual(first.path, .offlineFallback)
        XCTAssertEqual(first.card.variantEvidence.catalogVariants, [.normal])
        let stale = await fixture.catalog.cachedCard(for: fixture.identifier)
        XCTAssertNil(stale)

        let current = try await fixture.catalog.resolution(for: fixture.identifier)
        XCTAssertEqual(current.card.variantEvidence.catalogVariants, [.holo])
        let cached = await fixture.catalog.cachedCard(for: fixture.identifier)
        XCTAssertEqual(cached?.variantEvidence.catalogVariants, [.holo])
    }

    func testOfflinePokemonCardAllowsMasterCountDifferentFromPrintedDenominator() throws {
        let set = sampleSet(id: "sv10", name: "Destined Rivals")
        let summary = CatalogCardSummary(
            game: .pokemon,
            providerID: "sv10-085",
            setID: set.catalogID,
            setName: set.name,
            setCode: set.code,
            name: "Example Pokémon",
            collectorNumber: "085",
            thumbnailURL: nil,
            imageURL: nil
        )
        let snapshot = PokemonChecklistSnapshot(
            manifest: PokemonChecklistSnapshotManifest(
                schemaVersion: PokemonChecklistSnapshotVersion.schema,
                rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
                generatedAt: .now,
                directoryFingerprint: "fixture",
                entries: [PokemonChecklistSnapshotEntry(
                    set: set,
                    providerID: "sv10",
                    providerFingerprint: "fixture",
                    resource: "sets/sv10.json"
                )]
            ),
            checklists: [set.id: [summary]]
        )

        XCTAssertNotNil(
            PokemonOfflineCardFactory.card(
                in: snapshot,
                providerSetID: "sv10",
                localID: "085",
                expectedOfficialCount: 181
            )
        )
    }

    func testOfflineHistoricalMatchingRejectsWrongPrintedDenominator() throws {
        let set = sampleSet(id: "sv09", name: "Journey Together")
        let summary = CatalogCardSummary(
            game: .pokemon,
            providerID: "sv09-085",
            setID: set.catalogID,
            setName: set.name,
            setCode: set.code,
            name: "Example Pokémon",
            collectorNumber: "085",
            thumbnailURL: nil,
            imageURL: nil
        )
        let snapshot = PokemonChecklistSnapshot(
            manifest: PokemonChecklistSnapshotManifest(
                schemaVersion: PokemonChecklistSnapshotVersion.schema,
                rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
                generatedAt: .now,
                directoryFingerprint: "fixture",
                entries: [PokemonChecklistSnapshotEntry(
                    set: set,
                    providerID: "sv09",
                    providerFingerprint: "fixture",
                    officialCount: 159,
                    resource: "sets/sv09.json"
                )]
            ),
            checklists: [set.id: [summary]]
        )
        let identifier = try XCTUnwrap(
            PokemonHistoricalScanParser.parse(
                numberLines: ["085/182"],
                titleLines: ["Example Pokémon"]
            )
        )
        guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
            return XCTFail("Expected historical Pokémon evidence")
        }

        XCTAssertNil(
            PokemonOfflineCardFactory.historicalCard(in: snapshot, evidence: evidence),
            "A same-number/title match from a set with the wrong denominator must not identify the card."
        )
    }

    func testBundledShinyVaultCardsResolveOfflineAsHolofoil() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shiny-vault-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = await PokemonChecklistStore(root: root).bundledSnapshot()
        let snapshot = try XCTUnwrap(bundled)
        let cases = [
            (printed: "SV49/SV94", title: "Charizard-GX", providerID: "sma-SV49", certified: true),
            (printed: "SV107/SV122", title: "Charizard VMAX", providerID: "swsh4.5sv-SV107", certified: true)
        ]
        for (printed, title, providerID, certified) in cases {
            let identifier = try XCTUnwrap(
                PokemonHistoricalScanParser.parse(numberLines: [printed], titleLines: [title])
            )
            guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
                return XCTFail("Expected historical Pokémon evidence for \(printed)")
            }
            let identified = try XCTUnwrap(
                PokemonOfflineCardFactory.historicalCard(in: snapshot, evidence: evidence),
                printed
            )
            guard case let .pokemon(card, _) = identified.legacyIdentity else {
                return XCTFail("Expected a Pokémon record for \(printed)")
            }
            XCTAssertEqual(card.id, providerID)
            // Every vault product is Holofoil; TCGdex's Normal flag for Hidden
            // Fates must not become an automatic Normal finish.
            XCTAssertEqual(
                VariantResolver.resolve(identified.variantEvidence),
                .resolved(.init(variant: .holo, resolution: .uniqueInCatalog)),
                printed
            )
            XCTAssertEqual(identified.variantEvidence.physicalCoverageVerified, certified, printed)
            XCTAssertEqual(VariantResolver.resolve(identified.variantEvidence, finishLock: PhysicalVariant.holo),
                .resolved(.init(variant: .holo, resolution: .uniqueInCatalog)))
        }

        let entry = try XCTUnwrap(snapshot.entry(forProviderID: "sma"))
        let rows = try XCTUnwrap(snapshot.checklist(for: entry.set.catalogID))
        XCTAssertEqual(rows.count, 94)
        XCTAssertTrue(rows.allSatisfy { $0.masterSetVariant == .holo && $0.isSoleSlotForCard })
        XCTAssertEqual(PokemonVariantRules.reviewedVariants(cardID: "sma-SV94"), [.holo])
        XCTAssertNil(PokemonVariantRules.reviewedVariants(cardID: "sma-SV95"))
        XCTAssertNil(PokemonVariantRules.reviewedVariants(cardID: "sma-SV049"))
        XCTAssertTrue(PokemonVariantRules.requiresPhysicalReview(cardID: "sma-SV49", variant: .normal))
    }

    func testBundledCelebrationsClassicReprintsAreChoicesOffline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("celebrations-classic-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = await PokemonChecklistStore(root: root).bundledSnapshot()
        let snapshot = try XCTUnwrap(bundled)

        // Every enabled member names one bundled Classic Collection card
        // exactly; Birthday Pikachu stays in Browse without fraction membership.
        let entry = try XCTUnwrap(snapshot.entry(forProviderID: "cel25cc"))
        let rows = try XCTUnwrap(snapshot.checklist(for: entry.set.catalogID))
        let members = PokemonCatalogRegistry.celebrationsClassicDescriptor.membershipRecognition?.members ?? []
        XCTAssertEqual(members.count, 24)
        XCTAssertEqual(
            Set(rows.map(\.providerID)),
            Set(members.map(\.providerCardID)).union(["cel25cc-CC008"])
        )
        for member in members {
            let row = try XCTUnwrap(rows.first { $0.providerID == member.providerCardID }, member.providerCardID)
            XCTAssertEqual(
                CatalogIdentityNormalization.canonicalText(row.name),
                member.canonicalName,
                member.providerCardID
            )
        }

        // Claydol 15/106 used to resolve silently to Great Encounters offline.
        let identifier = try XCTUnwrap(
            PokemonHistoricalScanParser.parse(numberLines: ["15/106"], titleLines: ["Claydol"])
        )
        guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
            return XCTFail("Expected historical Pokémon evidence")
        }
        XCTAssertNil(
            PokemonOfflineCardFactory.historicalCard(in: snapshot, evidence: evidence),
            "The original and its Celebrations reprint must be a printing choice"
        )
        let candidates = PokemonOfflineCardFactory.candidates(in: snapshot, number: evidence.number)
        XCTAssertEqual(
            Set(candidates.filter { CatalogIdentityNormalization.canonicalText($0.name) == "claydol" }
                .map(\.providerID)),
            ["cel25cc-CC016", "dp4-15"]
        )
        let reprint = try XCTUnwrap(candidates.first { $0.providerID == "cel25cc-CC016" })
        let identified = try XCTUnwrap(
            PokemonOfflineCardFactory.card(
                in: snapshot,
                candidate: reprint,
                number: evidence.number,
                registry: .bundledSeed
            )
        )
        guard case let .pokemon(card, setCode) = identified.legacyIdentity else {
            return XCTFail("Expected a Pokémon record")
        }
        XCTAssertEqual(card.id, "cel25cc-CC016")
        XCTAssertEqual(card.set.id, "cel25cc")
        // Provider numbering, as Browse stores it; `15` is only scan evidence.
        XCTAssertEqual(card.localId, "CC016")
        XCTAssertEqual(card.set.cardCount.official, 25)
        XCTAssertEqual(setCode, "CEL")

        // The bundled checklist lacks POP Series 5, so the reprint is the only
        // offline Umbreon 17/17 match. That must not settle the identity.
        let umbreon = try XCTUnwrap(
            PokemonHistoricalScanParser.parse(numberLines: ["17/17"], titleLines: ["Umbreon ☆"])
        )
        guard case let .pokemonHistorical(umbreonEvidence) = umbreon.legacyIdentity else {
            return XCTFail("Expected historical Pokémon evidence")
        }
        XCTAssertEqual(
            PokemonOfflineCardFactory.candidates(in: snapshot, number: umbreonEvidence.number).map(\.providerID),
            ["cel25cc-CC015"]
        )
        XCTAssertNil(PokemonOfflineCardFactory.historicalCard(in: snapshot, evidence: umbreonEvidence))

        // Either Oak spelling offers both Base Set and the reprint.
        for title in ["Impostor Professor Oak", "Imposter Professor Oak"] {
            let oak = try XCTUnwrap(
                PokemonHistoricalScanParser.parse(numberLines: ["73/102"], titleLines: [title])
            )
            guard case let .pokemonHistorical(oakEvidence) = oak.legacyIdentity else {
                return XCTFail("Expected historical Pokémon evidence")
            }
            XCTAssertNil(PokemonOfflineCardFactory.historicalCard(in: snapshot, evidence: oakEvidence), title)
            let oaks = PokemonOfflineCardFactory.candidates(in: snapshot, number: oakEvidence.number)
                .filter { PokemonNameMatcher.agrees(cardName: $0.name, readings: [title]) }
            XCTAssertEqual(Set(oaks.map(\.providerID)), ["base1-73", "cel25cc-CC004"], title)
        }
    }

    func testOfflineHistoricalCardPreservesAllPublishedVariantRows() throws {
        // EX-era cards resolve through the historical path, which keyed its
        // summaries by provider id alone. The `normal` and `reverse` rows of
        // one printing then overwrote each other and the survivor became the
        // card's only published finish, so the resolver auto-recorded a
        // reverse holo instead of asking.
        let set = sampleSet(id: "ex7", name: "Team Rocket Returns")
        let variants: [PhysicalVariant] = [.normal, .reverse]
        let summaries = variants.map { variant in
            CatalogCardSummary(
                game: .pokemon,
                providerID: "ex7-78",
                setID: set.catalogID,
                setName: set.name,
                setCode: set.code,
                name: "Spinarak",
                collectorNumber: "78",
                thumbnailURL: nil,
                imageURL: nil,
                masterSetVariant: variant,
                isExpandedMasterSetVariant: false,
                isSoleSlotForCard: false
            )
        }
        let snapshot = PokemonChecklistSnapshot(
            manifest: PokemonChecklistSnapshotManifest(
                schemaVersion: PokemonChecklistSnapshotVersion.schema,
                rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
                generatedAt: .now,
                directoryFingerprint: "fixture",
                entries: [PokemonChecklistSnapshotEntry(
                    set: set,
                    providerID: "ex7",
                    providerFingerprint: "fixture",
                    officialCount: 109,
                    resource: "sets/ex7.json"
                )]
            ),
            checklists: [set.id: summaries]
        )
        let identifier = try XCTUnwrap(
            PokemonHistoricalScanParser.parse(
                numberLines: ["78/109"],
                titleLines: ["Spinarak"]
            )
        )
        guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
            return XCTFail("Expected historical Pokémon evidence")
        }

        let identified = try XCTUnwrap(
            PokemonOfflineCardFactory.historicalCard(in: snapshot, evidence: evidence)
        )
        guard case let .pokemon(card, _) = identified.legacyIdentity else {
            return XCTFail("Expected a Pokémon record")
        }
        XCTAssertEqual(Set(card.catalogVariants), Set(variants))
        switch VariantResolver.resolve(identified.variantEvidence) {
        case let .needsChoice(options, lockDidNotApply):
            XCTAssertNil(lockDidNotApply)
            XCTAssertEqual(Set(options), Set(variants))
        case let .resolved(resolved):
            XCTFail("Two published finishes must ask, not resolve to \(String(describing: resolved.variant))")
        }
    }

    func testOfflinePokemonCardPreservesAllPublishedVariantRows() throws {
        // The fixture reuses a finish-certified card ID; this covers the uncertified path.
        try PokemonFinishCoverage.$certifiedForTesting.withValue([:]) {
            let set = sampleSet(id: "sv04", name: "Paradox Rift")
            let variants: [PhysicalVariant] = [.normal, .holo, .reverse, PhysicalVariant(id: "energy", label: "Energy")]
            let summaries = variants.map { variant in
                CatalogCardSummary(
                    game: .pokemon,
                    providerID: "sv04-085",
                    setID: set.catalogID,
                    setName: set.name,
                    setCode: set.code,
                    name: "Example Pokémon",
                    collectorNumber: "085",
                    thumbnailURL: nil,
                    imageURL: nil,
                    masterSetVariant: variant,
                    isExpandedMasterSetVariant: variant.id == "energy",
                    isSoleSlotForCard: false
                )
            }
            let snapshot = PokemonChecklistSnapshot(
                manifest: PokemonChecklistSnapshotManifest(
                    schemaVersion: PokemonChecklistSnapshotVersion.schema,
                    rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
                    generatedAt: .now,
                    directoryFingerprint: "fixture",
                    entries: [PokemonChecklistSnapshotEntry(
                        set: set,
                        providerID: "sv04",
                        providerFingerprint: "fixture",
                        resource: "sets/sv04.json"
                    )]
                ),
                checklists: [set.id: summaries]
            )

            let card = try XCTUnwrap(
                PokemonOfflineCardFactory.card(
                    in: snapshot,
                    providerSetID: "sv04",
                    localID: "085",
                    expectedOfficialCount: 182
                )
            )
            XCTAssertNil(card.pricing)
            XCTAssertEqual(
                Set(card.catalogVariants),
                Set(variants)
            )
            switch VariantResolver.resolve(
                IdentifiedCard.pokemon(card, setCode: "PAR").variantEvidence
            ) {
            case let .needsChoice(options, lockDidNotApply):
                XCTAssertNil(lockDidNotApply)
                XCTAssertEqual(Set(options), Set(variants))
            case .resolved:
                XCTFail("Multiple offline variant rows must remain a user choice.")
            }
        }
    }

    func testOfflineModernScanUsesZeroProviderRequestsEvenWhenMasterCountDiffers() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "sv04"),
            name: "Paradox Rift",
            code: "PAR",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 250,
            releaseDate: nil,
            sortRank: 1
        )
        let summaries = ["085", "182"].map { number in
            CatalogCardSummary(
                game: .pokemon,
                providerID: "sv04-\(number)",
                setID: set.catalogID,
                setName: set.name,
                setCode: set.code,
                name: "Offline Card \(number)",
                collectorNumber: number,
                thumbnailURL: nil,
                imageURL: nil
            )
        }
        let snapshot = PokemonChecklistSnapshot(
            manifest: PokemonChecklistSnapshotManifest(
                schemaVersion: PokemonChecklistSnapshotVersion.schema,
                rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
                generatedAt: .now,
                directoryFingerprint: "fixture",
                entries: [PokemonChecklistSnapshotEntry(
                    set: set,
                    providerID: set.providerID,
                    providerFingerprint: "fixture",
                    resource: "sets/sv04.json"
                )]
            ),
            checklists: [set.id: summaries]
        )
        try await PokemonChecklistStore(root: root, bundle: nil).publish(snapshot)

        let source = CountingPokemonCardSource(
            primary: .failure(.badResponse),
            fallback: .failure(.badResponse)
        )
        let catalog = CardCatalog(
            source: source,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: root, bundle: nil)
            ),
            resolvedDiskCache: ResolvedPokemonCardCache(
                root: root.appendingPathComponent("resolved"),
                appVersion: "test"
            ),
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0)
        )
        let definition = try XCTUnwrap(SetCodeMap.definitions["PAR"])
        for number in ["085", "182"] {
            let card = try await catalog.card(for: .pokemon(
                setCode: "PAR",
                cardNumber: number,
                printedTotal: definition.officialCount,
                setDefinition: definition
            ))
            XCTAssertEqual(card.name, "Offline Card \(number)")
        }
        let counts = await source.requestCounts()
        XCTAssertEqual(counts.primary, 0)
        XCTAssertEqual(counts.fallback, 0)
    }

    func testPokemonFallbackUsesSecondaryProviderOnlyAfterRetryablePrimaryFailure() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = CountingPokemonCardSource(
            primary: .failure(.badResponse),
            fallback: .card(pokemonAPIResult(setID: "sv10", number: "85"))
        )
        let catalog = CardCatalog(
            source: source,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: root.appendingPathComponent("offline"), bundle: nil)
            ),
            resolvedDiskCache: ResolvedPokemonCardCache(
                root: root.appendingPathComponent("resolved"),
                appVersion: "test"
            ),
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0)
        )
        let definition = try XCTUnwrap(SetCodeMap.definitions["DRI"])
        let card = try await catalog.card(for: .pokemon(
            setCode: "DRI",
            cardNumber: "085",
            printedTotal: definition.officialCount,
            setDefinition: definition
        ))

        // The secondary provider returns `sv10-85`, but the resolved card must
        // remain addressable by TCGdex as `sv10-085` for later repricing.
        XCTAssertEqual(card.providerID, "sv10-085")
        let counts = await source.requestCounts()
        XCTAssertEqual(counts.primary, 1)
        XCTAssertEqual(counts.fallback, 1)
    }

    func testModernFallbackSuccessDoesNotClearTCGdexBreaker() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = CountingPokemonCardSource(
            primary: .failure(.badResponse),
            fallback: .card(pokemonAPIResult(setID: "sv10", number: "85"))
        )
        let breaker = TCGdexCircuitBreaker(cooldown: 60)
        let catalog = CardCatalog(
            source: source,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: root.appendingPathComponent("offline"), bundle: nil)
            ),
            resolvedDiskCache: ResolvedPokemonCardCache(
                root: root.appendingPathComponent("resolved"),
                appVersion: "test"
            ),
            tcgdexBreaker: breaker
        )
        let definition = try XCTUnwrap(SetCodeMap.definitions["DRI"])

        _ = try await catalog.card(for: .pokemon(
            setCode: "DRI",
            cardNumber: "085",
            printedTotal: definition.officialCount,
            setDefinition: definition
        ))

        let breakerPermitted = await breaker.permitsRequest(now: Date().addingTimeInterval(1))
        XCTAssertFalse(breakerPermitted)
    }

    func testPromoFallbackSuccessDoesNotClearTCGdexBreaker() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = CountingPokemonCardSource(
            primary: .failure(.badResponse),
            fallback: .card(pokemonAPIResult(setID: "svp", number: "001"))
        )
        let breaker = TCGdexCircuitBreaker(cooldown: 60)
        let catalog = CardCatalog(
            source: source,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: root.appendingPathComponent("offline"), bundle: nil)
            ),
            resolvedDiskCache: ResolvedPokemonCardCache(
                root: root.appendingPathComponent("resolved"),
                appVersion: "test"
            ),
            tcgdexBreaker: breaker
        )
        let definition = PokemonPromoSetDefinition(
            printedPrefix: "SVP",
            tcgdexSetID: "svp",
            catalogLocalIDPrefix: "",
            localIDPadWidth: 3
        )

        _ = try await catalog.card(for: .pokemonPromo(
            prefix: "SVP",
            localID: "001",
            setDefinition: definition
        ))

        let breakerPermitted = await breaker.permitsRequest(now: Date().addingTimeInterval(1))
        XCTAssertFalse(breakerPermitted)
    }

    func testNetworkPokemonLookupDoesNotRequireProviderDenominator() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = CountingPokemonCardSource(
            primary: .card(try makeTCGdexCard(setID: "sv10", localID: "085")),
            fallback: .failure(.badResponse)
        )
        let catalog = CardCatalog(
            source: source,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: root.appendingPathComponent("offline"), bundle: nil)
            ),
            resolvedDiskCache: ResolvedPokemonCardCache(
                root: root.appendingPathComponent("resolved"),
                appVersion: "test"
            ),
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0)
        )
        let definition = try XCTUnwrap(SetCodeMap.definitions["DRI"])
        let card = try await catalog.card(for: .pokemon(
            setCode: "DRI",
            cardNumber: "085",
            printedTotal: definition.officialCount,
            setDefinition: definition
        ))

        XCTAssertEqual(card.providerID, "sv10-085")
        let counts = await source.requestCounts()
        XCTAssertEqual(counts.primary, 1)
        XCTAssertEqual(counts.fallback, 0)
    }

    func testPokemonCardNotFoundDoesNotFallThroughToSecondaryProvider() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = CountingPokemonCardSource(
            primary: .failure(.cardNotFound),
            fallback: .card(pokemonAPIResult(setID: "sv10", number: "85"))
        )
        let catalog = CardCatalog(
            source: source,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: root.appendingPathComponent("offline"), bundle: nil)
            ),
            resolvedDiskCache: ResolvedPokemonCardCache(
                root: root.appendingPathComponent("resolved"),
                appVersion: "test"
            ),
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0)
        )
        let definition = try XCTUnwrap(SetCodeMap.definitions["DRI"])

        do {
            _ = try await catalog.card(for: .pokemon(
                setCode: "DRI",
                cardNumber: "085",
                printedTotal: definition.officialCount,
                setDefinition: definition
            ))
            XCTFail("Expected terminal card-not-found")
        } catch {
            XCTAssertEqual(CardCatalog.classify(error), .notInCatalog)
        }
        let counts = await source.requestCounts()
        XCTAssertEqual(counts.primary, 1)
        XCTAssertEqual(counts.fallback, 0)
    }

    func testVariantlessResolvedCacheFallsThroughToTheOfflineVariantChecklist() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("resolved")
        let offlineRoot = root.appendingPathComponent("offline")
        let definition = try XCTUnwrap(SetCodeMap.definitions["DRI"])
        let key = "pokemon|sv10|085|\(definition.officialCount)"

        // Simulate a cache entry with the right identity but no finish
        // evidence, exactly as an outage-time fallback used to save.
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let storedAt = ISO8601DateFormatter().string(from: .now)
        let staleFile = """
        {"appVersion":"test","schemaGeneration":3,"entries":[
          {"key":"\(key)","storedAt":"\(storedAt)","cardID":"sv10-085","localID":"085","name":"Stale cache card","image":null,"rarity":null,"setID":"sv10","setName":"Destined Rivals","officialCount":\(definition.officialCount),"setCode":"DRI","variants":[]}
        ]}
        """
        try Data(staleFile.utf8).write(to: cacheRoot.appendingPathComponent("ResolvedPokemonCards.json"))

        let set = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "sv10"),
            name: "Destined Rivals",
            code: "DRI",
            logoURL: nil,
            symbolURL: nil,
            cardCount: definition.officialCount,
            releaseDate: nil,
            sortRank: 1
        )
        let summaries: [CatalogCardSummary] = [.normal, .reverse].map { variant in
            CatalogCardSummary(
                game: .pokemon,
                providerID: "sv10-085",
                setID: set.catalogID,
                setName: set.name,
                setCode: set.code,
                name: "Checklist card",
                collectorNumber: "085",
                thumbnailURL: nil,
                imageURL: nil,
                masterSetVariant: variant,
                isExpandedMasterSetVariant: false,
                isSoleSlotForCard: false
            )
        }
        try await writeSnapshot([set: summaries], to: offlineRoot)

        let source = CountingPokemonCardSource(
            primary: .failure(.badResponse),
            fallback: .failure(.badResponse)
        )
        let cache = ResolvedPokemonCardCache(root: cacheRoot, appVersion: "test")
        let catalog = CardCatalog(
            source: source,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: offlineRoot, bundle: nil)
            ),
            resolvedDiskCache: cache,
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0)
        )
        let identifier = ScanIdentifier.pokemon(
            setCode: "DRI",
            cardNumber: "085",
            printedTotal: definition.officialCount,
            setDefinition: definition
        )

        let card = try await catalog.card(for: identifier)

        XCTAssertEqual(card.name, "Checklist card")
        XCTAssertEqual(Set(card.variantEvidence.catalogVariants), Set([.normal, .reverse]))
        switch VariantResolver.resolve(card.variantEvidence) {
        case let .needsChoice(options, _):
            XCTAssertEqual(Set(options), Set([.normal, .reverse]))
        case .resolved:
            XCTFail("A richer offline checklist must reopen the finish picker.")
        }
        let counts = await source.requestCounts()
        XCTAssertEqual(counts.primary, 0)
        XCTAssertEqual(counts.fallback, 0)
        let healedCacheEntry = await cache.card(for: key)
        XCTAssertNil(healedCacheEntry, "variant-less entries self-heal on the next scan")
    }

    func testPriorGenerationResolvedCacheIsIgnored() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("resolved")
        let definition = try XCTUnwrap(SetCodeMap.definitions["DRI"])
        let key = "pokemon|sv10|085|\(definition.officialCount)"

        // A complete entry from the prior format must not survive the schema
        // invalidation merely because it contains usable variant evidence.
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let storedAt = ISO8601DateFormatter().string(from: .now)
        let oldGenerationFile = """
        {"appVersion":"test","schemaGeneration":2,"entries":[
          {"key":"\(key)","storedAt":"\(storedAt)","cardID":"sv10-085","localID":"085","name":"Old generation card","image":null,"rarity":null,"setID":"sv10","setName":"Destined Rivals","officialCount":\(definition.officialCount),"setCode":"DRI","variants":[{"id":"normal","label":"Non-Holo"},{"id":"reverse","label":"Reverse Holo"}]}
        ]}
        """
        try Data(oldGenerationFile.utf8).write(
            to: cacheRoot.appendingPathComponent("ResolvedPokemonCards.json")
        )

        let cache = ResolvedPokemonCardCache(root: cacheRoot, appVersion: "test")
        let cachedEntry = await cache.card(for: key)

        XCTAssertNil(cachedEntry, "A prior cache generation must always be treated as a miss.")
    }

    func testResolvedCardSetInvalidationLoadsColdDiskEntriesBeforeRemovingThem() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("resolved")
        let key = "pokemon|sv10|085|182"
        let writer = ResolvedPokemonCardCache(root: cacheRoot, appVersion: "test")
        await writer.store(card: try makeTCGdexCard(setID: "sv10", localID: "085"),
                           setCode: "DRI", key: key)
        let originalEntry = await writer.card(for: key)
        XCTAssertNotNil(originalEntry)

        let coldCache = ResolvedPokemonCardCache(root: cacheRoot, appVersion: "test")
        await coldCache.invalidateEntries(forSetIDs: ["sv10"])
        let entry = await coldCache.card(for: key)
        XCTAssertNil(entry)

        let reopenedCache = ResolvedPokemonCardCache(root: cacheRoot, appVersion: "test")
        let persistedEntry = await reopenedCache.card(for: key)
        XCTAssertNil(persistedEntry, "Invalidation must survive the next cache instance")
    }

    func testVariantlessStorePreservesAnExistingResolvedCard() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let definition = try XCTUnwrap(SetCodeMap.definitions["DRI"])
        let key = "pokemon|sv10|085|\(definition.officialCount)"
        let cache = ResolvedPokemonCardCache(
            root: root.appendingPathComponent("resolved"),
            appVersion: "test"
        )
        let completeCard = try makeTCGdexCard(setID: "sv10", localID: "085")
        let incompleteCard = try decode(TCGdexCard.self, from: """
        {"id":"sv10-085","localId":"085","name":"Incomplete Card","image":null,
         "set":{"id":"sv10","name":"Destined Rivals","cardCount":{"total":\(definition.officialCount),"official":\(definition.officialCount)}}}
        """)

        await cache.store(
            card: completeCard,
            setCode: "DRI",
            key: key,
            officialCount: definition.officialCount
        )
        await cache.store(
            card: incompleteCard,
            setCode: "DRI",
            key: key,
            officialCount: definition.officialCount
        )
        let storedEntry = await cache.card(for: key)
        let cachedEntry = try XCTUnwrap(storedEntry)

        XCTAssertEqual(cachedEntry.card.name, "Resolved Card")
        XCTAssertEqual(
            Set(cachedEntry.card.catalogVariants),
            Set([.normal, .reverse]),
            "A variant-less response must not evict an existing complete cache entry."
        )
    }

    func testImageLessScanResolutionDoesNotRequestOptionalArtwork() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let definition = try XCTUnwrap(SetCodeMap.definitions["DRI"])
        let card = try decode(TCGdexCard.self, from: """
        {"id":"sv10-085","localId":"085","name":"Test Card","image":null,
         "variants":{"normal":true,"reverse":false,"holo":false,"firstEdition":false,"wPromo":false},
         "set":{"id":"sv10","name":"Destined Rivals","cardCount":{"total":\(definition.officialCount),"official":\(definition.officialCount)}}}
        """)
        let artwork = PokemonCatalogResolvedCardArtwork(
            thumbnail: "https://assets.tcgdex.net/en/sv/sv10/085/low.png",
            image: "https://assets.tcgdex.net/en/sv/sv10/085/high.png", source: .tcgdexCDNProbe)
        let source = CountingPokemonCardSource(primary: .card(card), fallback: .failure(.badResponse),
            recoveredArtwork: artwork)
        let catalog = CardCatalog(source: source,
            offline: PokemonOfflineCatalog(store: PokemonChecklistStore(root: root.appendingPathComponent("offline"), bundle: nil)),
            resolvedDiskCache: ResolvedPokemonCardCache(root: root.appendingPathComponent("resolved"), appVersion: "test"),
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0))
        let result = try await catalog.resolution(for: .pokemon(setCode: "DRI", cardNumber: "085",
            printedTotal: definition.officialCount, setDefinition: definition), recoverArtwork: false)
        XCTAssertEqual(result.card.providerID, card.id)
        XCTAssertEqual(result.path, .network)
        let recoveries = await source.artworkRecoveryCount()
        XCTAssertEqual(recoveries, 0, "Missing optional artwork must not gate identity resolution")
        let presentation = try await catalog.resolution(for: .pokemon(setCode: "DRI", cardNumber: "085",
            printedTotal: definition.officialCount, setDefinition: definition))
        XCTAssertEqual(presentation.card.displayImageURL?.absoluteString, artwork.image)
        let presentationRecoveries = await source.artworkRecoveryCount()
        XCTAssertEqual(presentationRecoveries, 1, "Read-only presentation retains exact artwork recovery")
        let cold = CardCatalog(source: source,
            resolvedDiskCache: ResolvedPokemonCardCache(root: root.appendingPathComponent("resolved"), appVersion: "test"),
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0))
        let cached = try await cold.resolution(for: .pokemon(setCode: "DRI", cardNumber: "085",
            printedTotal: definition.officialCount, setDefinition: definition))
        XCTAssertEqual(cached.path, .cacheHit)
        XCTAssertEqual(cached.card.displayImageURL?.absoluteString, artwork.image)
    }

    func testResolvedPokemonIdentitySurvivesAColdCatalogInstance() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("resolved")
        let definition = try XCTUnwrap(SetCodeMap.definitions["DRI"])
        let firstSource = CountingPokemonCardSource(
            primary: .card(try makeTCGdexCard(setID: "sv10", localID: "085")),
            fallback: .failure(.badResponse)
        )
        let first = CardCatalog(
            source: firstSource,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: root.appendingPathComponent("offline"), bundle: nil)
            ),
            resolvedDiskCache: ResolvedPokemonCardCache(root: cacheRoot, appVersion: "test"),
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0)
        )
        let identifier = ScanIdentifier.pokemon(
            setCode: "DRI",
            cardNumber: "085",
            printedTotal: definition.officialCount,
            setDefinition: definition
        )
        _ = try await first.card(for: identifier)

        let secondSource = CountingPokemonCardSource(
            primary: .failure(.badResponse),
            fallback: .failure(.badResponse)
        )
        let second = CardCatalog(
            source: secondSource,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: root.appendingPathComponent("offline"), bundle: nil)
            ),
            resolvedDiskCache: ResolvedPokemonCardCache(root: cacheRoot, appVersion: "test"),
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0)
        )
        let card = try await second.card(for: identifier)

        XCTAssertEqual(card.providerID, "sv10-085")
        let counts = await secondSource.requestCounts()
        XCTAssertEqual(counts.primary, 0)
        XCTAssertEqual(counts.fallback, 0)
    }

    func testSessionCatalogCachePreservesOriginalResolutionTime() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let definition = try XCTUnwrap(SetCodeMap.definitions["DRI"])
        let source = CountingPokemonCardSource(
            primary: .card(try makeTCGdexCard(setID: "sv10", localID: "085")),
            fallback: .failure(.badResponse)
        )
        let catalog = CardCatalog(
            source: source,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: root.appendingPathComponent("offline"), bundle: nil)
            ),
            resolvedDiskCache: ResolvedPokemonCardCache(
                root: root.appendingPathComponent("resolved"),
                appVersion: "test"
            ),
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0)
        )
        let identifier = ScanIdentifier.pokemon(
            setCode: "DRI",
            cardNumber: "085",
            printedTotal: definition.officialCount,
            setDefinition: definition
        )

        let first = try await catalog.resolution(for: identifier)
        let second = try await catalog.resolution(for: identifier)

        XCTAssertEqual(first.retrievedAt, second.retrievedAt)
        let counts = await source.requestCounts()
        XCTAssertEqual(counts.primary, 1)
    }

    func testFreshScanAppliesSignedPerCardArtworkToExactPrinting() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let definition = try XCTUnwrap(SetCodeMap.definitions["DRI"])
        let signed = CatalogCardArtwork(
            localID: "085",
            thumbnailURL: "https://images.scrydex.com/pokemon/future/085/low.png",
            imageURL: "https://images.scrydex.com/pokemon/future/085/high.png"
        )
        let descriptor = PokemonCatalogSetDescriptor(
            providerSetID: "sv10",
            displayName: "Destined Rivals",
            releaseDate: "2025-05-30",
            releaseOrder: 1,
            recognitionKind: .expansion,
            printedCode: "DRI",
            officialCount: definition.officialCount,
            printedPrefix: nil,
            catalogLocalIDPrefix: nil,
            localIDPadWidth: nil,
            scanEnabled: true,
            logoURL: nil,
            symbolURL: nil,
            cardArtwork: [signed]
        )
        let registry = PokemonCatalogRegistry(
            release: PokemonCatalogRelease(
                revision: 1,
                generatedAt: .now,
                sets: [descriptor]
            )
        )
        let source = CountingPokemonCardSource(
            primary: .card(try makeTCGdexCard(setID: "sv10", localID: "085")),
            fallback: .failure(.badResponse),
            responseDelayNanoseconds: 50_000_000
        )
        let catalog = CardCatalog(
            source: source,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(root: root.appendingPathComponent("offline"), bundle: nil),
                registry: registry
            ),
            resolvedDiskCache: ResolvedPokemonCardCache(
                root: root.appendingPathComponent("resolved"),
                appVersion: "test"
            ),
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0),
            registry: registry
        )
        let identifier = ScanIdentifier.pokemon(
            setCode: "DRI",
            cardNumber: "085",
            printedTotal: definition.officialCount,
            setDefinition: definition
        )

        async let firstCardTask = catalog.card(for: identifier)
        async let coalescedCardTask = catalog.card(for: identifier)
        let (card, coalescedCard) = try await (firstCardTask, coalescedCardTask)

        XCTAssertEqual(
            card.displayImageURL?.absoluteString,
            "https://images.scrydex.com/pokemon/future/085/high.png"
        )
        XCTAssertEqual(
            coalescedCard.displayImageURL?.absoluteString,
            "https://images.scrydex.com/pokemon/future/085/high.png"
        )
        XCTAssertEqual(
            card.thumbnailImageURL?.absoluteString,
            "https://images.scrydex.com/pokemon/future/085/low.png"
        )
        let requestCounts = await source.requestCounts()
        XCTAssertEqual(requestCounts.primary, 1)
        let artworkRecoveries = await source.artworkRecoveryCount()
        XCTAssertEqual(artworkRecoveries, 0, "Signed artwork must be applied before provider recovery")

        let providerImage = "https://assets.tcgdex.net/en/sv/sv10/085"
        let providerSource = CountingPokemonCardSource(
            primary: .card(try makeTCGdexCard(
                setID: "sv10",
                localID: "085",
                image: providerImage
            )),
            fallback: .failure(.badResponse)
        )
        let providerCatalog = CardCatalog(
            source: providerSource,
            offline: PokemonOfflineCatalog(
                store: PokemonChecklistStore(
                    root: root.appendingPathComponent("provider-offline"),
                    bundle: nil
                ),
                registry: registry
            ),
            resolvedDiskCache: ResolvedPokemonCardCache(
                root: root.appendingPathComponent("provider-resolved"),
                appVersion: "test"
            ),
            tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0),
            registry: registry
        )
        let providerCard = try await providerCatalog.card(for: identifier)
        XCTAssertEqual(
            providerCard.displayImageURL?.absoluteString,
            providerImage + "/high.png"
        )
    }

    private func makeTCGdexCard(
        setID: String,
        localID: String,
        image: String? = nil
    ) throws -> TCGdexCard {
        let imageJSON = image.map { "\"\($0)\"" } ?? "null"
        return try decode(TCGdexCard.self, from: """
        {"id":"\(setID)-\(localID)","localId":"\(localID)","name":"Resolved Card","image":\(imageJSON),
         "set":{"id":"\(setID)","name":"Resolved Set","cardCount":{"total":1,"official":1}},
         "variants":{"firstEdition":false,"holo":false,"normal":true,"reverse":true}}
        """)
    }

    private func pokemonAPIResult(setID: String, number: String) -> PokemonTCGAPICard {
        PokemonTCGAPICard(
            id: "\(setID)-\(CatalogIdentityNormalization.localNumber(number))",
            name: "Fallback Card",
            number: number,
            set: PokemonTCGAPISet(id: setID, name: "Fallback Set", printedTotal: nil),
            images: PokemonTCGAPIImages(
                small: URL(string: "https://example.com/small.png")!,
                large: URL(string: "https://example.com/large.png")!
            )
        )
    }

    func testTCGdexCircuitBreakerSuppressesRequestsDuringCooldown() async {
        let breaker = TCGdexCircuitBreaker(cooldown: 10)
        let now = Date(timeIntervalSince1970: 10_000)

        let initiallyPermitted = await breaker.permitsRequest(now: now)
        XCTAssertTrue(initiallyPermitted)
        await breaker.recordFailure(now: now)
        let blockedDuringCooldown = await breaker.permitsRequest(now: now.addingTimeInterval(1))
        XCTAssertFalse(blockedDuringCooldown)
        let permittedAfterCooldown = await breaker.permitsRequest(now: now.addingTimeInterval(11))
        XCTAssertTrue(permittedAfterCooldown)
    }

    func testBundledChecklistOpensOfflineWithoutCatalogRequests() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundledRoot = root.appendingPathComponent("bundled", isDirectory: true)
        let downloadedRoot = root.appendingPathComponent("downloaded", isDirectory: true)
        // Keep this fixture outside the bundled registry. The test verifies
        // offline snapshot access and transport silence; using a real bundled
        // provider ID would intentionally trigger registry metadata enrichment.
        let set = sampleSet(id: "sv99", name: "Prismatic Evolutions")
        let card = sampleSummary(set: set, name: "Eevee")
        try await writeSnapshot([set: [card]], to: bundledRoot)

        let transport = FakePokemonBrowseTransport()
        let store = PokemonChecklistStore(
            root: downloadedRoot,
            bundle: nil,
            bundledRoot: bundledRoot
        )
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
            pokemonTransport: transport,
            checklistStore: store
        )

        let sets = try await catalog.sets(for: .pokemon)
        let page = try await catalog.cards(in: try XCTUnwrap(sets.first), cursor: nil)

        XCTAssertEqual(sets, [set])
        XCTAssertEqual(page.items, [card])
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.directory, 0)
        XCTAssertEqual(counts.set, 0)
        XCTAssertEqual(counts.card, 0)
    }

    func testReadingTheBundledSnapshotFirstDoesNotDuplicateReviewedSetsInRanks() async throws {
        // The bundled snapshot's cached manifest already includes the reviewed
        // entries (M26, unnumbered energy). Set ranks read afterwards must not
        // add them again: a duplicate set ID crashed Browse preparation.
        let bundledRoot = try XCTUnwrap(PokemonCatalogAssets.current?.root)
        let downloaded = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: downloaded) }
        let store = PokemonChecklistStore(root: downloaded, bundle: nil, bundledRoot: bundledRoot)
        let loaded = await store.bundledSnapshot()
        let snapshot = try XCTUnwrap(loaded)
        let ranks = await store.bundledSetRanks()
        XCTAssertEqual(Set(snapshot.manifest.entries.map(\.set.id)), Set(ranks.keys))
        if let m26 = PokemonM26Catalog.checklistEntry {
            XCTAssertEqual(ranks[m26.set.id], m26.set.sortRank)
        }
    }

    func testDownloadedChecklistOverridesBundledAndSurvivesNewCatalogInstance() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundledRoot = root.appendingPathComponent("bundled", isDirectory: true)
        let downloadedRoot = root.appendingPathComponent("downloaded", isDirectory: true)
        let bundledSet = sampleSet(id: "sv08.5", name: "Bundled Name")
        let downloadedSet = sampleSet(id: "sv08.5", name: "Refreshed Name")
        try await writeSnapshot(
            [bundledSet: [sampleSummary(set: bundledSet, name: "Bundled Card")]],
            to: bundledRoot
        )
        try await writeSnapshot(
            [downloadedSet: [sampleSummary(set: downloadedSet, name: "Refreshed Card")]],
            to: downloadedRoot
        )

        let transport = FakePokemonBrowseTransport()
        let store = PokemonChecklistStore(root: downloadedRoot, bundle: nil, bundledRoot: bundledRoot)
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
            pokemonTransport: transport,
            checklistStore: store
        )
        let sets = try await catalog.sets(for: .pokemon)
        let page = try await catalog.cards(in: try XCTUnwrap(sets.first), cursor: nil)

        XCTAssertEqual(sets.first?.name, "Refreshed Name")
        XCTAssertEqual(page.items.first?.name, "Refreshed Card")
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.directory, 0)

        let secondStore = PokemonChecklistStore(root: downloadedRoot, bundle: nil, bundledRoot: bundledRoot)
        let secondCatalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages-2")),
            pokemonTransport: transport,
            checklistStore: secondStore
        )
        let secondSets = try await secondCatalog.sets(for: .pokemon)
        XCTAssertEqual(secondSets.first?.name, "Refreshed Name")
    }

    func testOneProviderCardFetchFeedsEveryVirtualPrintRun() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let row = try decode(TCGdexBrowseSet.self, from: """
        {"id":"base1","name":"Base Set","cardCount":{"total":1,"official":1}}
        """)
        let provider = try decode(TCGdexSetCatalog.self, from: """
        {"id":"base1","name":"Base Set","cards":[{"id":"base1-001","localId":"001","name":"Alakazam","image":null}],"cardCount":{"total":1,"official":1,"normal":1,"reverse":0,"holo":0,"firstEd":1}}
        """)
        let detail = try decode(TCGdexCard.self, from: """
        {"id":"base1-001","localId":"001","name":"Alakazam","image":null,"set":{"id":"base1","name":"Base Set","cardCount":{"total":1,"official":1}},"variants":{"firstEdition":true,"holo":true,"normal":false,"reverse":false,"wPromo":false}}
        """)
        let transport = FakePokemonBrowseTransport(
            rows: [row],
            sets: ["base1": provider],
            cards: ["base1-001": detail]
        )
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
            pokemonTransport: transport,
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil)
        )

        let sets = try await catalog.sets(for: .pokemon)
        XCTAssertEqual(sets.count, 3)
        for set in sets { _ = try await catalog.cards(in: set, cursor: nil) }

        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.set, 1)
        XCTAssertEqual(counts.card, 1)
    }

    func testCatalogDetailsCoalescesVariantRequestsAndPreservesVariantPrices() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let row = try decode(TCGdexBrowseSet.self, from: """
        {"id":"sv08.5","name":"Prismatic Evolutions","tcgOnline":"PRE","cardCount":{"total":1,"official":1}}
        """)
        let provider = try decode(TCGdexSetCatalog.self, from: """
        {"id":"sv08.5","name":"Prismatic Evolutions","cards":[{"id":"sv08.5-001","localId":"001","name":"Eevee"}],"cardCount":{"total":1,"official":1}}
        """)
        let detail = try decode(TCGdexCard.self, from: """
        {
          "id":"sv08.5-001","localId":"001","name":"Eevee","image":null,
          "set":{"id":"sv08.5","name":"Prismatic Evolutions","cardCount":{"total":1,"official":1}},
          "variants":{"firstEdition":false,"holo":false,"normal":true,"reverse":true,"wPromo":false},
          "variants_detailed":[
            {"type":"normal","size":"standard","languages":["en"],"pricing":{"tcgplayer":{"normal":{"marketPrice":1.25}}}},
            {"type":"reverse","size":"standard","languages":["en"],"pricing":{"tcgplayer":{"reverse-holofoil":{"marketPrice":7.5}}}}
          ]
        }
        """)
        let transport = FakePokemonBrowseTransport(
            rows: [row],
            sets: ["sv08.5": provider],
            cards: [detail.id: detail]
        )
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
            pokemonTransport: transport,
            checklistStore: PokemonChecklistStore(
                root: root.appendingPathComponent("checklists"),
                bundle: nil
            )
        )
        let loadedSets = try await catalog.sets(for: .pokemon)
        let set = try XCTUnwrap(loadedSets.first)
        let normal = CatalogCardSummary(
            game: .pokemon,
            providerID: detail.id,
            setID: set.catalogID,
            setName: set.name,
            setCode: set.code,
            name: detail.name,
            collectorNumber: detail.localId,
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: .normal,
            isSoleSlotForCard: false
        )
        let reverse = CatalogCardSummary(
            game: .pokemon,
            providerID: detail.id,
            setID: set.catalogID,
            setName: set.name,
            setCode: set.code,
            name: detail.name,
            collectorNumber: detail.localId,
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: .reverse,
            isSoleSlotForCard: false
        )

        async let normalDetails = catalog.details(for: normal)
        async let reverseDetails = catalog.details(for: reverse)
        _ = try await (normalDetails, reverseDetails)

        var lastPrices: [String: Double] = [:]
        for await prices in catalog.sortPrices(for: [normal, reverse]) {
            lastPrices = prices
        }

        XCTAssertEqual(lastPrices[normal.id], 1.25)
        XCTAssertEqual(lastPrices[reverse.id], 7.5)
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.card, 1)
    }

    /// The price prefetch runs on the first page, so a later request routinely
    /// covers fewer slots than the stored map. Writing that narrower map back
    /// would truncate a fully priced set to one page on every cold open, which
    /// is exactly the relaunch cost the sort-price cache exists to remove.
    func testNarrowerSortPriceRequestDoesNotTruncateTheStoredMap() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pagesRoot = root.appendingPathComponent("pages")
        let row = try decode(TCGdexBrowseSet.self, from: """
        {"id":"sv08.5","name":"Prismatic Evolutions","tcgOnline":"PRE","cardCount":{"total":2,"official":2}}
        """)
        let provider = try decode(TCGdexSetCatalog.self, from: """
        {"id":"sv08.5","name":"Prismatic Evolutions","cards":[{"id":"sv08.5-001","localId":"001","name":"Eevee"},{"id":"sv08.5-002","localId":"002","name":"Eevee"}],"cardCount":{"total":2,"official":2}}
        """)
        func card(id: String, localId: String, price: Double) throws -> TCGdexCard {
            try decode(TCGdexCard.self, from: """
            {
              "id":"\(id)","localId":"\(localId)","name":"Eevee","image":null,
              "set":{"id":"sv08.5","name":"Prismatic Evolutions","cardCount":{"total":2,"official":2}},
              "variants":{"firstEdition":false,"holo":false,"normal":true,"reverse":false,"wPromo":false},
              "variants_detailed":[
                {"type":"normal","size":"standard","languages":["en"],"pricing":{"tcgplayer":{"normal":{"marketPrice":\(price)}}}}
              ]
            }
            """)
        }
        let first = try card(id: "sv08.5-001", localId: "001", price: 1.25)
        let second = try card(id: "sv08.5-002", localId: "002", price: 9.0)
        let transport = FakePokemonBrowseTransport(
            rows: [row],
            sets: ["sv08.5": provider],
            cards: [first.id: first, second.id: second]
        )

        func makeCatalog() -> BrowseCatalog {
            BrowseCatalog(
                cache: CatalogCacheStore(root: pagesRoot),
                pokemonTransport: transport,
                checklistStore: PokemonChecklistStore(
                    root: root.appendingPathComponent("checklists"),
                    bundle: nil
                )
            )
        }

        let warmCatalog = makeCatalog()
        let loadedSets = try await warmCatalog.sets(for: .pokemon)
        let set = try XCTUnwrap(loadedSets.first)
        func summary(for detail: TCGdexCard) -> CatalogCardSummary {
            CatalogCardSummary(
                game: .pokemon,
                providerID: detail.id,
                setID: set.catalogID,
                setName: set.name,
                setCode: set.code,
                name: detail.name,
                collectorNumber: detail.localId,
                thumbnailURL: nil,
                imageURL: nil,
                masterSetVariant: .normal,
                isSoleSlotForCard: true
            )
        }
        let firstSlot = summary(for: first)
        let secondSlot = summary(for: second)

        for await _ in warmCatalog.sortPrices(for: [firstSlot, secondSlot]) {}
        let fullMap = await CatalogCacheStore(root: pagesRoot).sortPrices(for: set.catalogID.id)
        XCTAssertEqual(fullMap?.value[firstSlot.id]?.price, 1.25)
        XCTAssertEqual(fullMap?.value[secondSlot.id]?.price, 9.0)
        let warmCardRequests = await transport.requestCounts().card

        // A cold catalog sharing the same cache directory, asked for one slot.
        let coldCatalog = makeCatalog()
        for await _ in coldCatalog.sortPrices(for: [firstSlot]) {}

        let mergedMap = await CatalogCacheStore(root: pagesRoot).sortPrices(for: set.catalogID.id)
        XCTAssertEqual(mergedMap?.value[firstSlot.id]?.price, 1.25)
        XCTAssertEqual(
            mergedMap?.value[secondSlot.id]?.price,
            9.0,
            "The unrequested slot's ordering hint must survive a narrower request"
        )
        XCTAssertEqual(mergedMap?.value[secondSlot.id]?.checkedAt, fullMap?.value[secondSlot.id]?.checkedAt)
        let coldCardRequests = await transport.requestCounts().card
        XCTAssertEqual(
            coldCardRequests,
            warmCardRequests,
            "A fresh cached price must not be re-fetched"
        )
    }

    func testSortPriceStreamPublishesIncrementallyForSlowLargeFixture() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let row = try decode(TCGdexBrowseSet.self, from: """
        {"id":"fixture","name":"Slow Fixture","cardCount":{"total":60,"official":60}}
        """)
        let briefs = (1...60).map {
            let number = String(format: "%03d", $0)
            return "{\"id\":\"fixture-\(number)\",\"localId\":\"\(number)\",\"name\":\"Card\"}"
        }.joined(separator: ",")
        let provider = try decode(TCGdexSetCatalog.self, from: """
        {"id":"fixture","name":"Slow Fixture","cards":[\(briefs)],"cardCount":{"total":60,"official":60}}
        """)
        var cards: [String: TCGdexCard] = [:]
        var summaries: [CatalogCardSummary] = []
        for index in 0..<60 {
            let providerID = "fixture-\(String(format: "%03d", index + 1))"
            let detail = try decode(TCGdexCard.self, from: """
            {"id":"\(providerID)","localId":"\(String(format: "%03d", index + 1))","name":"Card \(index)","image":null,
             "set":{"id":"fixture","name":"Slow Fixture","cardCount":{"total":60,"official":60}},
             "variants":{"firstEdition":false,"holo":false,"normal":true,"reverse":false,"wPromo":false},
             "pricing":{"tcgplayer":{"normal":{"marketPrice":\(Double(index + 1))}}}}
            """)
            cards[providerID] = detail
            summaries.append(
                CatalogCardSummary(
                    game: .pokemon,
                    providerID: providerID,
                    setID: CatalogSetID(game: .pokemon, providerID: "fixture"),
                    setName: "Slow Fixture",
                    setCode: "FIX",
                    name: detail.name,
                    collectorNumber: detail.localId,
                    thumbnailURL: nil,
                    imageURL: nil,
                    masterSetVariant: .normal,
                    isSoleSlotForCard: true
                )
            )
        }

        let transport = FakePokemonBrowseTransport(
            rows: [row],
            sets: ["fixture": provider],
            cards: cards,
            cardDelayNanoseconds: 60_000_000
        )
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
            pokemonTransport: transport,
            checklistStore: PokemonChecklistStore(
                root: root.appendingPathComponent("checklists"),
                bundle: nil
            )
        )

        var emissions: [[String: Double]] = []
        for await prices in catalog.sortPrices(for: summaries) {
            emissions.append(prices)
        }

        XCTAssertGreaterThanOrEqual(emissions.count, 2)
        let expected = Dictionary(uniqueKeysWithValues: summaries.enumerated().map {
            ($0.element.id, Double($0.offset + 1))
        })
        XCTAssertEqual(emissions.last, expected)
    }

    func testCancellingSortPriceStreamCancelsInFlightProviderWork() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let row = try decode(TCGdexBrowseSet.self, from: """
        {"id":"fixture","name":"Slow Fixture","cardCount":{"total":1,"official":1}}
        """)
        let provider = try decode(TCGdexSetCatalog.self, from: """
        {"id":"fixture","name":"Slow Fixture","cards":[{"id":"fixture-001","localId":"001","name":"Card"}],"cardCount":{"total":1,"official":1}}
        """)
        let detail = try decode(TCGdexCard.self, from: """
        {"id":"fixture-001","localId":"001","name":"Card","image":null,
         "set":{"id":"fixture","name":"Slow Fixture","cardCount":{"total":1,"official":1}},
         "variants":{"firstEdition":false,"holo":false,"normal":true,"reverse":false,"wPromo":false},
         "pricing":{"tcgplayer":{"normal":{"marketPrice":1.0}}}}
        """)
        let transport = FakePokemonBrowseTransport(
            rows: [row],
            sets: ["fixture": provider],
            cards: [detail.id: detail],
            cardDelayNanoseconds: 5_000_000_000
        )
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
            pokemonTransport: transport,
            checklistStore: PokemonChecklistStore(
                root: root.appendingPathComponent("checklists"),
                bundle: nil
            )
        )
        let summary = CatalogCardSummary(
            game: .pokemon,
            providerID: detail.id,
            setID: CatalogSetID(game: .pokemon, providerID: "fixture"),
            setName: "Slow Fixture",
            setCode: "FIX",
            name: detail.name,
            collectorNumber: detail.localId,
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: .normal,
            isSoleSlotForCard: true
        )

        let consumer = Task {
            for await _ in catalog.sortPrices(for: [summary]) { }
        }
        var requestStarted = false
        for _ in 0..<100 {
            if await transport.requestCounts().card > 0 {
                requestStarted = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(requestStarted)
        consumer.cancel()
        await consumer.value

        var cancelled = 0
        for _ in 0..<200 {
            cancelled = await transport.cancelledCardRequestCount()
            if cancelled > 0 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThan(cancelled, 0)
    }

    func testCancellingOneSharedDetailWaiterDoesNotCancelTheOther() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let row = try decode(TCGdexBrowseSet.self, from: """
        {"id":"fixture","name":"Slow Fixture","cardCount":{"total":1,"official":1}}
        """)
        let provider = try decode(TCGdexSetCatalog.self, from: """
        {"id":"fixture","name":"Slow Fixture","cards":[{"id":"fixture-001","localId":"001","name":"Card"}],"cardCount":{"total":1,"official":1}}
        """)
        let detail = try decode(TCGdexCard.self, from: """
        {"id":"fixture-001","localId":"001","name":"Card","image":null,
         "set":{"id":"fixture","name":"Slow Fixture","cardCount":{"total":1,"official":1}},
         "variants":{"firstEdition":false,"holo":false,"normal":true,"reverse":false,"wPromo":false},
         "pricing":{"tcgplayer":{"normal":{"marketPrice":1.0}}}}
        """)
        let transport = FakePokemonBrowseTransport(
            rows: [row],
            sets: ["fixture": provider],
            cards: [detail.id: detail],
            cardDelayNanoseconds: 300_000_000
        )
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
            pokemonTransport: transport,
            checklistStore: PokemonChecklistStore(
                root: root.appendingPathComponent("checklists"),
                bundle: nil
            )
        )
        let summary = CatalogCardSummary(
            game: .pokemon,
            providerID: detail.id,
            setID: CatalogSetID(game: .pokemon, providerID: "fixture"),
            setName: "Slow Fixture",
            setCode: "FIX",
            name: detail.name,
            collectorNumber: detail.localId,
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: .normal,
            isSoleSlotForCard: true
        )

        let cancelledWaiter = Task { try await catalog.details(for: summary) }
        var requestStarted = false
        for _ in 0..<100 {
            if await transport.requestCounts().card > 0 {
                requestStarted = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(requestStarted)

        let survivingWaiter = Task { try await catalog.details(for: summary) }
        try await Task.sleep(nanoseconds: 20_000_000)
        cancelledWaiter.cancel()

        let cancelledResult = await cancelledWaiter.result
        guard case let .failure(error) = cancelledResult else {
            return XCTFail("The cancelled waiter should not receive a detail result")
        }
        XCTAssertTrue(error is CancellationError)

        let survivingResult = await survivingWaiter.result
        guard case .success = survivingResult else {
            return XCTFail("The remaining waiter should receive the shared detail result")
        }
        let cardRequestCount = await transport.requestCounts().card
        let cancelledCardRequestCount = await transport.cancelledCardRequestCount()
        XCTAssertEqual(cardRequestCount, 1)
        XCTAssertEqual(cancelledCardRequestCount, 0)
    }

    func testBuilderIncludesBoosterBallParallelsInMaster() throws {
        let provider = try decode(TCGdexSetCatalog.self, from: """
        {
          "id":"sv08.5","name":"Prismatic Evolutions",
          "cards":[{"id":"sv08.5-001","localId":"001","name":"Eevee","image":null}],
          "cardCount":{"total":1,"official":1,"normal":1,"reverse":1,"holo":0,"firstEd":0}
        }
        """)
        let detail = try decode(TCGdexCard.self, from: """
        {
          "id":"sv08.5-001","localId":"001","name":"Eevee","image":null,
          "set":{"id":"sv08.5","name":"Prismatic Evolutions","cardCount":{"total":1,"official":1}},
          "variants":{"firstEdition":false,"holo":false,"normal":true,"reverse":true,"wPromo":false},
          "variants_detailed":[
            {"type":"normal","size":"standard","languages":["en"]},
            {"type":"reverse","foil":"pokeball","size":"standard","languages":["en"]},
            {"type":"reverse","foil":"masterball","size":"standard","languages":["en"]}
          ]
        }
        """)

        let built = try XCTUnwrap(
            try PokemonMasterSetChecklistBuilder.build(
                providerSet: provider,
                baseSet: sampleSet(id: "sv08.5", name: "Prismatic Evolutions"),
                cardDetails: [detail.id: detail]
            ).first
        )

        XCTAssertEqual(built.cards.filter { !$0.isExpandedMasterSetVariant }.count, 4)
        XCTAssertEqual(built.cards.filter(\.isExpandedMasterSetVariant).count, 0)
        XCTAssertEqual(built.standardSlotCount, 4)
        XCTAssertEqual(built.expandedSlotCount, 4)
        XCTAssertEqual(Set(built.cards.compactMap { $0.masterSetVariant?.id }), Set([
            PhysicalVariant.normal.id,
            PhysicalVariant.reverse.id,
            PhysicalVariant.pokemonFoilPattern("pokeball").id,
            PhysicalVariant.pokemonFoilPattern("masterball").id
        ]))
    }

    func testCollectorTierLabelsPreserveSavedPreferences() {
        XCTAssertEqual(PokemonMasterSetTier(rawValue: "standard")?.label, "Master")
        XCTAssertEqual(PokemonMasterSetTier(rawValue: "expanded")?.label, "Grand Master")
    }

    func testBundledCollectorScopeExamplesIncludePackParallelsAndExcludePromos() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PokemonChecklistStore(root: root, bundle: .main)
        let entries = await store.mergedEntries()
        // These are the app's cataloged English scopes, not claims of exhaustive
        // Grand Master promo coverage. See the researched collector contract.
        let examples: [(String, Int, Int)] = [
            // GO removes Pikachu 027's aggregate Holo, in addition to the
            // existing gold/rainbow aliases and distinct Ditto adjustment.
            // Certified 2026-12-18: Lugia ex sv08.5-082 has no Normal print and
            // Rellor sv10-024 has no Cosmos Holo print.
            ("sv03.5", 360, 382), ("sv08.5", 447, 471), ("swsh10.5", 148, 153),
            ("cel25", 25, 25), ("cel25cc", 25, 25),
            ("sv10", 414, 436), ("swsh9", 310, 315)
        ]
        for (id, masterCount, grandCount) in examples {
            let entry = try XCTUnwrap(entries.first { $0.providerID == id })
            let loaded = await store.mergedChecklist(for: entry.set.catalogID)
            let cards = try XCTUnwrap(loaded)
            let master = cards.filter { !$0.isExpandedMasterSetVariant }
            XCTAssertEqual(master.count, masterCount, id)
            XCTAssertEqual(cards.count, grandCount, id)
            XCTAssertEqual(entry.standardSlotCount, masterCount, id)
            XCTAssertEqual(entry.expandedSlotCount, grandCount, id)
            XCTAssertEqual(PokemonChecklistReviewedProjection.cards(cards), cards, "Projection must be idempotent: \(id)")
            XCTAssertFalse(master.contains { $0.masterSetVariant.map(PokemonCatalogStampVariant.isStamped) == true }, id)
            if id == "sv08.5" {
                XCTAssertEqual(master.filter { $0.masterSetVariant == .pokeBall }.count, 100)
                XCTAssertEqual(master.filter { $0.masterSetVariant == .masterBall }.count, 67)
                XCTAssertFalse(master.contains { $0.providerID == "sv08.5-093" && $0.masterSetVariant == .masterBall },
                               "Trainer cards do not get an invented Master Ball parallel")
                XCTAssertFalse(cards.contains { $0.providerID == "sv08.5-082" && $0.masterSetVariant == .normal },
                               "Lugia ex has no English non-holo print")
                XCTAssertEqual(master.filter { $0.providerID == "sv08.5-180" }.count, 1, "A gold rare is one numbered pack card")
            }
            if id == "sv03.5" {
                XCTAssertTrue(master.contains { $0.collectorNumber == "207" }, "Secret rares remain in Master")
                XCTAssertFalse(cards.contains { ["sv03.5-004", "sv03.5-005"].contains($0.providerID) && $0.masterSetVariant == .holo })
                for finish in [PokemonReviewedPhysicalObjects.cosmosHolo, PokemonReviewedPhysicalObjects.cosmosReverse] {
                    XCTAssertTrue(cards.contains { $0.providerID == "sv03.5-004" && $0.masterSetVariant == finish && $0.isExpandedMasterSetVariant })
                }
                XCTAssertFalse(cards.contains { $0.providerID == "sv03.5-004" && $0.masterSetVariant?.id == "cosmos" })
                XCTAssertTrue(cards.contains { $0.providerID == "sv03.5-205" && $0.masterSetVariant?.id == "metal-card" && $0.isExpandedMasterSetVariant },
                              "The UPC metal Mew is distinct from the pack Mew")
            }
            if id == "swsh10.5" {
                let pikachu = cards.filter { $0.providerID == "swsh10.5-027" }
                XCTAssertFalse(pikachu.contains { $0.masterSetVariant == .holo })
                XCTAssertTrue(pikachu.contains { $0.masterSetVariant?.id == "cosmos" && $0.isExpandedMasterSetVariant })
                let bidoof = master.filter { $0.providerID == "swsh10.5-059" }
                XCTAssertEqual(Set(bidoof.compactMap(\.masterSetVariant)), [.normal,
                    PokemonReviewedPhysicalObjects.plainReverse, PokemonReviewedPhysicalObjects.peelableDitto])
                for finish in [PokemonReviewedPhysicalObjects.plainReverse, PokemonReviewedPhysicalObjects.peelableDitto] {
                    XCTAssertFalse(PokemonMasterSetDefinition.isPackVariant(finish))
                    XCTAssertFalse(PokemonMasterSetDefinition.isPackVariant(finish, setProviderID: "sv03.5"))
                }
            }
            if id == "sv10" {
                let rellor = cards.filter { $0.providerID == "sv10-024" }
                XCTAssertFalse(rellor.contains { $0.masterSetVariant == .holo })
                XCTAssertFalse(rellor.contains { $0.masterSetVariant?.id == "cosmos" })
            }
        }
        let again = await store.mergedEntries()
        XCTAssertEqual(again, entries, "Repeated directory reads retain the corrected counts")
    }

    func testReviewedNamedPackPatternsDoNotAdmitStampedOrUnknownVariants() {
        for setID in ["ex5", "ex6", "me02.5"] {
            XCTAssertTrue(PokemonMasterSetDefinition.isPackVariant(.pokemonFoilPattern("energy"), setProviderID: setID))
        }
        XCTAssertTrue(PokemonMasterSetDefinition.isPackVariant(.pokemonFoilPattern("team-rocket"), setProviderID: "me02.5"))
        XCTAssertTrue(PokemonMasterSetDefinition.isPackVariant(.pokemonFoilPattern("tinsel"), setProviderID: "sv10.5b"))
        XCTAssertFalse(PokemonMasterSetDefinition.isPackVariant(.pokemonFoilPattern("energy"), setProviderID: "unknown"))
        XCTAssertFalse(PokemonMasterSetDefinition.isPackVariant(.pokemonFoilPattern("cosmos"), setProviderID: "sv03.5"))
        let prizePack = PokemonCatalogStampVariant.make(base: .pokeBall, stamps: ["professor-program"])!
        XCTAssertFalse(PokemonMasterSetDefinition.isPackVariant(prizePack, setProviderID: "sv08.5"))
        let exReverse = PokemonCatalogStampVariant.make(base: .normal, stamps: ["set-logo"])!
        XCTAssertTrue(PokemonMasterSetDefinition.isPackVariant(exReverse, setProviderID: "ex12"),
                      "EX-era set-logo reverses are pack cards")
        XCTAssertFalse(PokemonMasterSetDefinition.isPackVariant(exReverse, setProviderID: "sv10"),
                       "A modern prerelease set-logo promo is not a pack card")
        let staff = PokemonCatalogStampVariant.make(base: .holo, stamps: ["set-logo", "staff"])!
        XCTAssertFalse(PokemonMasterSetDefinition.isPackVariant(staff, setProviderID: "ex12"))
    }

    func test30thReviewedHoloSlotsDoNotCreateTwoIdenticalTierOptions() throws {
        for id in ["30th", "30th-c"] {
            let cardID = id + "-001"
            let provider = try decode(TCGdexSetCatalog.self, from: """
            {"id":"\(id)","name":"30th Celebration","cards":[{"id":"\(cardID)","localId":"001","name":"Card"}],
             "cardCount":{"total":1,"official":1}}
            """)
            let detail = try decode(TCGdexCard.self, from: """
            {"id":"\(cardID)","localId":"001","name":"Card",
             "set":{"id":"\(id)","name":"30th Celebration","cardCount":{"total":1,"official":1}},
             "variants":{"firstEdition":false,"holo":false,"normal":true,"reverse":false,"wPromo":false}}
            """)
            let built = try XCTUnwrap(PokemonMasterSetChecklistBuilder.build(providerSet: provider,
                baseSet: sampleSet(id: id, name: "30th Celebration"), cardDetails: [cardID: detail]).first)
            XCTAssertEqual(built.cards.compactMap(\.masterSetVariant), [.holo])
            XCTAssertEqual(built.standardSlotCount, built.expandedSlotCount)
            XCTAssertFalse(built.cards.contains(where: \.isExpandedMasterSetVariant))
        }
    }

    func testRarityFinishAliasPreservesOwnershipWithoutCountingMetalAsPackHolo() {
        let set = sampleSet(id: "sv08.5", name: "Prismatic Evolutions")
        let summary = CatalogCardSummary(game: .pokemon, providerID: "sv08.5-176", setID: set.catalogID,
            setName: set.name, setCode: set.code, name: "Iron Leaves ex", collectorNumber: "176",
            thumbnailURL: nil, imageURL: nil, masterSetVariant: .holo)
        let gold = completionCard(number: "176", variant: .pokemonFoilPattern("gold"))
        gold.providerID = summary.providerID
        gold.setCode = set.code
        XCTAssertTrue(CatalogOwnershipIndex([gold]).owns(summary))
        var mew = CatalogCardSummary(game: .pokemon, providerID: "sv03.5-205", setID: .init(game: .pokemon, providerID: "sv03.5"),
            setName: "151", setCode: set.code, name: "Mew ex", collectorNumber: "205",
            thumbnailURL: nil, imageURL: nil, masterSetVariant: .holo)
        gold.providerID = mew.providerID
        gold.cardNumber = "205"
        XCTAssertFalse(CatalogOwnershipIndex([gold]).owns(mew), "Metal Mew cannot fill the pack holo slot")
        mew.masterSetVariant = .pokemonFoilPattern("gold")
        XCTAssertTrue(CatalogOwnershipIndex([gold]).owns(mew))
    }

    func testSnapshotEntryDecodesLegacyManifestWithoutSlotCounts() throws {
        let set = sampleSet(id: "legacy", name: "Legacy Set")
        let entry = PokemonChecklistSnapshotEntry(
            set: set,
            providerID: set.providerID,
            providerFingerprint: "fixture",
            officialCount: 12,
            standardSlotCount: 3,
            expandedSlotCount: 4,
            resource: "sets/legacy.json"
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(entry)
            ) as? [String: Any]
        )
        object.removeValue(forKey: "standardSlotCount")
        object.removeValue(forKey: "expandedSlotCount")
        if var legacySet = object["set"] as? [String: Any] {
            legacySet.removeValue(forKey: "artworkFallbackURLs")
            object["set"] = legacySet
        }
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(
            PokemonChecklistSnapshotEntry.self,
            from: legacyData
        )
        XCTAssertNil(decoded.standardSlotCount)
        XCTAssertNil(decoded.expandedSlotCount)
        XCTAssertTrue(
            PokemonChecklistSnapshotManifest(
                schemaVersion: PokemonChecklistSnapshotVersion.schema,
                rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
                generatedAt: .now,
                directoryFingerprint: "fixture",
                entries: [decoded]
            ).isSupported
        )
    }

    func testBundledChecklistManifestCarriesDirectoryDenominatorParity() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PokemonChecklistStore(root: root, bundle: Bundle.main)
        let optionalSnapshot = await store.bundledSnapshot()
        let snapshot = try XCTUnwrap(optionalSnapshot)
        XCTAssertEqual(snapshot.manifest.entries.filter { !$0.providerID.hasPrefix("tcgplayer:") }.count, 158)
        let deltaPromos = try XCTUnwrap(snapshot.manifest.entries.first { $0.providerID == "mep" })
        XCTAssertEqual(deltaPromos.standardSlotCount, 7)
        XCTAssertEqual(deltaPromos.expandedSlotCount, 12)
        XCTAssertEqual(
            Set(snapshot.manifest.entries.filter { $0.providerID.hasPrefix("tcgplayer:") }.map(\.providerID)),
            Set(PokemonReviewedEnergyCatalog.standaloneEntries.map(\.providerID)).union(["tcgplayer:24938"])
        )
        XCTAssertTrue(
            snapshot.manifest.entries.allSatisfy {
                $0.standardSlotCount != nil && $0.expandedSlotCount != nil
            }
        )

        let builder = CatalogSetCompletionBuilder(checklistStore: store)
        let sets = snapshot.manifest.entries.map(\.set)
        let standard = await builder.build(
            sets: sets,
            ownership: CatalogOwnershipIndex(rows: []),
            tier: .standard
        )
        let expanded = await builder.build(
            sets: sets,
            ownership: CatalogOwnershipIndex(rows: []),
            tier: .expanded
        )

        for entry in snapshot.manifest.entries {
            let optionalChecklist = await store.mergedChecklist(for: entry.set.catalogID)
            let checklist = try XCTUnwrap(optionalChecklist)
            let standardSlots = checklist.filter { !$0.isExpandedMasterSetVariant }
            let standardCompletion = try XCTUnwrap(
                standard.completion(for: entry.set, tier: .standard)
            )
            let expandedCompletion = try XCTUnwrap(
                expanded.completion(for: entry.set, tier: .expanded)
            )
            XCTAssertEqual(
                standardCompletion.total,
                standardSlots.count,
                "standard denominator drifted for \(entry.providerID)"
            )
            XCTAssertEqual(
                expandedCompletion.total,
                checklist.count,
                "expanded denominator drifted for \(entry.providerID)"
            )
        }
    }

    func testCatalogSetCompletionCapsExactChecklistReadsAndUsesExactLoadedProgressForOverflow() async throws {
        var sets: [CatalogSet] = []
        var entries: [PokemonChecklistSnapshotEntry] = []
        var checklists: [String: [CatalogCardSummary]] = [:]
        var ownedCards: [CollectedCard] = []

        for index in 0..<41 {
            let providerID = "fixture\(index)"
            let code = "F\(index)"
            let set = CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: providerID),
                name: "Fixture \(index)",
                code: code,
                logoURL: nil,
                symbolURL: nil,
                cardCount: 99,
                releaseDate: nil,
                sortRank: index
            )
            let slot = CatalogCardSummary(
                game: .pokemon,
                providerID: "\(providerID)-001",
                setID: set.catalogID,
                setName: set.name,
                setCode: set.code,
                name: "Card \(index)",
                collectorNumber: "001",
                thumbnailURL: nil,
                imageURL: nil,
                masterSetVariant: .normal,
                isSoleSlotForCard: false
            )
            var reverseSlot = slot
            reverseSlot.masterSetVariant = .reverse
            let entry = PokemonChecklistSnapshotEntry(
                set: set,
                providerID: providerID,
                providerFingerprint: "fixture",
                officialCount: 99,
                standardSlotCount: 2,
                expandedSlotCount: 2,
                resource: "sets/\(providerID).json"
            )
            let owned = completionCard(number: "001", variant: .normal)
            owned.collectionKey = "overflow-\(index)"
            owned.providerID = slot.providerID
            owned.setName = set.name
            owned.setCode = set.code

            sets.append(set)
            entries.append(entry)
            checklists[set.id] = [slot, reverseSlot]
            ownedCards.append(owned)
            let reverseOwned = completionCard(number: "001", variant: .reverse)
            reverseOwned.collectionKey = "overflow-reverse-\(index)"
            reverseOwned.providerID = slot.providerID
            reverseOwned.setName = set.name
            reverseOwned.setCode = set.code
            ownedCards.append(reverseOwned)

            if index == 40 {
                let secondOwned = completionCard(number: "002", variant: .normal)
                secondOwned.collectionKey = "priority-\(index)"
                secondOwned.providerID = "\(providerID)-002"
                secondOwned.setName = set.name
                secondOwned.setCode = set.code
                ownedCards.append(secondOwned)
            }
        }

        let checklistStore = CountingChecklistStore(
            entries: entries,
            checklists: checklists
        )
        let index = await CatalogSetCompletionBuilder(checklistStore: checklistStore).build(
            sets: sets,
            ownership: CatalogOwnershipIndex(ownedCards),
            tier: .standard
        )

        XCTAssertEqual(
            index.completion(for: sets[0], tier: .standard),
            SetCompletion(owned: 2, total: 2, unit: "variations")
        )
        XCTAssertEqual(
            index.completion(for: sets[40], tier: .standard),
            SetCompletion(owned: 2, total: 2, unit: "variations")
        )
        let overflowSets = sets.filter {
            index.completion(for: $0, tier: .standard)?.unit == "cards"
        }
        XCTAssertEqual(overflowSets.count, 1)
        XCTAssertNotEqual(overflowSets.first?.id, sets[40].id)
        let overflowSet = try XCTUnwrap(overflowSets.first)
        let overflow = try XCTUnwrap(index.completion(for: overflowSet, tier: .standard))
        XCTAssertEqual(overflow.owned, 1)
        XCTAssertNil(overflow.total, "Collector numbers must not divide by variation slots")
        XCTAssertNil(overflow.fraction)
        let slots = try XCTUnwrap(checklists[overflowSet.id])
        let ownership = CatalogOwnershipIndex(ownedCards)
        XCTAssertEqual(
            CatalogSetCompletionPresentation.progress(
                for: overflowSet, slots: slots, isFullyLoaded: true,
                ownership: ownership, completions: index, tier: .standard
            ),
            SetCompletion(owned: 2, total: 2, unit: "variations")
        )
        XCTAssertEqual(
            CatalogSetCompletionPresentation.progress(
                for: overflowSet, slots: slots, isFullyLoaded: false,
                ownership: ownership, completions: index, tier: .standard
            ), overflow
        )
        let updatedOwnership = CatalogOwnershipIndex(ownedCards.filter {
            $0.setCode != overflowSet.code || $0.variantID != PhysicalVariant.reverse.id
        })
        XCTAssertEqual(
            CatalogSetCompletionPresentation.progress(
                for: overflowSet, slots: slots, isFullyLoaded: true,
                ownership: updatedOwnership, completions: index, tier: .standard
            ).owned, 1, "Loaded progress must reflect collection edits before the index rebuilds"
        )
        let checklistRequests = await checklistStore.checklistRequestCount()
        XCTAssertEqual(checklistRequests, 40)
    }

    @MainActor
    func testDirectoriesAfterSlowGamePublishAndOlderLoadCannotOverwriteRetry() async throws {
        let registry = CardGameRegistry(descriptors: [
            .init(game: .magic, displayName: "Magic", sortOrder: 0, capabilities: [.browse]),
            .init(game: .pokemon, displayName: "Pokemon", sortOrder: 1, capabilities: [.browse]),
            .init(game: .lorcana, displayName: "Lorcana", sortOrder: 2, capabilities: [.browse])
        ])
        let catalog = EmptyBrowseCatalog(gameRegistry: registry)
        let old = CatalogSet(catalogID: .init(game: .magic, providerID: "old"),
            name: "Old", code: "OLD", logoURL: nil, symbolURL: nil, cardCount: 1, releaseDate: nil, sortRank: 0)
        let fresh = CatalogSet(catalogID: .init(game: .magic, providerID: "fresh"),
            name: "Fresh", code: "NEW", logoURL: nil, symbolURL: nil, cardCount: 1, releaseDate: nil, sortRank: 0)
        await catalog.pauseDirectory(.magic, returning: [old])
        let model = BrowseViewModel(catalog: catalog, includesSealedProducts: false)
        let initial = Task { await model.loadSets() }
        let ready = await waitUntil {
            let paused = await catalog.isDirectoryPaused()
            return model.sets[.pokemon] != nil && model.sets[.lorcana] != nil && paused
        }
        XCTAssertTrue(ready, "A stalled first game must not hold later local directories")
        XCTAssertNil(model.sets[.magic])
        await catalog.setDirectory([fresh], for: .magic)
        await model.retrySets(.magic)
        XCTAssertEqual(model.sets[.magic], [fresh])
        await catalog.resumeDirectory()
        await initial.value
        XCTAssertEqual(model.sets[.magic], [fresh])
    }

    @MainActor
    func testCancelledDirectoryLoadDoesNotPublishLateResult() async throws {
        let catalog = EmptyBrowseCatalog(gameRegistry: .init(descriptors: [
            .init(game: .magic, displayName: "Magic", sortOrder: 0, capabilities: [.browse])
        ]))
        await catalog.pauseDirectory(.magic)
        let model = BrowseViewModel(catalog: catalog, includesSealedProducts: false)
        let load = Task { await model.loadSets() }
        let paused = await waitUntil { await catalog.isDirectoryPaused() }
        XCTAssertTrue(paused)
        load.cancel()
        await catalog.resumeDirectory()
        await load.value
        XCTAssertNil(model.sets[.magic])
        XCTAssertNil(model.setErrors[.magic])
    }

    @MainActor
    func testPokemonCompletionIsReadyWhileUnrelatedDirectoryIsDelayedOrUnavailable() async throws {
        let set = sampleSet(id: "ready", name: "Ready Pokemon")
        let slot = sampleSummary(set: set, name: "Card")
        let ownedCard = completionCard(number: "001", variant: .normal)
        ownedCard.providerID = slot.providerID
        ownedCard.setCode = set.code
        let ownership = CatalogOwnershipIndex([ownedCard])
        let entry = PokemonChecklistSnapshotEntry(set: set, providerID: set.providerID,
            standardSlotCount: 1, expandedSlotCount: 1, resource: "fixture.json")
        let checklists = CountingChecklistStore(entries: [entry], checklists: [set.id: [slot]])
        let completion = CatalogSetCompletionStore(builder: .init(checklistStore: checklists))
        let catalog = EmptyBrowseCatalog(gameRegistry: .init(descriptors: [
            .init(game: .pokemon, displayName: "Pokemon", sortOrder: 0, capabilities: [.browse]),
            .init(game: .magic, displayName: "Magic", sortOrder: 1, capabilities: [.browse])
        ]))
        await catalog.setDirectory([set], for: .pokemon)
        await catalog.pauseDirectory(.magic)
        let model = BrowseViewModel(catalog: catalog, includesSealedProducts: false)
        let load = Task { await model.loadSets() }
        let paused = await waitUntil {
            let waiting = await catalog.isDirectoryPaused()
            return waiting && model.sets[.pokemon] != nil
        }
        XCTAssertTrue(paused)
        XCTAssertNil(model.sets[.magic])
        await completion.rebuild(sets: model.availableCompletionSets, ownership: ownership, tier: .standard)
        XCTAssertEqual(completion.index?.completion(for: set, tier: .standard),
            SetCompletion(owned: 1, total: 1, unit: "variations"))
        let unrelated = CatalogSet(catalogID: .init(game: .magic, providerID: "unrelated"),
            name: "Unrelated", code: "UNR", logoURL: nil, symbolURL: nil, cardCount: 1,
            releaseDate: nil, sortRank: 0)
        XCTAssertNil(completion.index?.completion(for: unrelated, tier: .standard),
            "A missing directory must not be treated as complete or empty")
        await catalog.failDirectory(for: .magic)
        await catalog.resumeDirectory()
        await load.value
        XCTAssertNotNil(model.setErrors[.magic])
        await completion.rebuild(sets: model.availableCompletionSets, ownership: ownership, tier: .standard)
        await catalog.setDirectory([unrelated], for: .magic)
        await model.retrySets(.magic)
        await completion.rebuild(sets: model.availableCompletionSets, ownership: ownership, tier: .standard)
        let requests = await checklists.checklistRequestCount()
        XCTAssertEqual(requests, 1, "An arriving unrelated game reuses Pokemon preparation")
        XCTAssertEqual(completion.index?.completion(for: set, tier: .standard)?.owned, 1)
        XCTAssertEqual(completion.index?.completion(for: unrelated, tier: .standard)?.total, 1)
    }

    @MainActor
    func testPendingCompletionInvalidatesOldOwnershipAndCatalogImmediately() async {
        let set = sampleSet(id: "fixture", name: "Fixture")
        let slot = sampleSummary(set: set, name: "Card")
        let entry = PokemonChecklistSnapshotEntry(set: set, providerID: set.providerID,
            standardSlotCount: 1, expandedSlotCount: 1, resource: "fixture.json")
        let checklists = CountingChecklistStore(entries: [entry], checklists: [set.id: [slot]])
        let store = CatalogSetCompletionStore(builder: .init(checklistStore: checklists))
        await store.rebuild(sets: [set], ownership: .init(rows: []), tier: .standard)
        XCTAssertNotNil(store.currentIndex(ownershipRevision: 0))
        XCTAssertNil(store.currentIndex(ownershipRevision: 1), "A newer collection never displays stale completion")
        let owned = completionCard(number: "001", variant: .normal)
        owned.providerID = slot.providerID
        owned.setCode = set.code
        await checklists.pauseNextChecklist()
        let pending = store.requestRebuild(sets: [set], ownership: .init([owned]), tier: .standard,
            ownershipRevision: 1)
        XCTAssertNil(store.index)
        let started = await waitUntil { await checklists.checklistRequestCount() == 1 }
        XCTAssertTrue(started)
        let newest = store.requestRebuild(sets: [set], ownership: .init(rows: []), tier: .expanded,
            invalidateCatalog: true, ownershipRevision: 2)
        await checklists.resumeChecklist()
        await pending.value
        await newest.value
        XCTAssertNil(store.currentIndex(ownershipRevision: 1))
        XCTAssertEqual(store.currentIndex(ownershipRevision: 2)?.completion(for: set, tier: .expanded)?.owned, 0)
        let refresh = store.requestRebuild(sets: [set], ownership: .init(rows: []), tier: .expanded,
            invalidateCatalog: true, ownershipRevision: 2)
        XCTAssertNil(store.index, "An in-flight catalog revision must not retain old completion")
        await refresh.value
    }

    @MainActor
    func testCatalogSetCompletionReusesInputsWithoutRepublishingAndRefreshesChangedManifest() async {
        let set = sampleSet(id: "fixture", name: "Fixture")
        let slot = sampleSummary(set: set, name: "Card")
        let card = completionCard(number: "001", variant: .normal)
        card.providerID = slot.providerID
        card.setCode = set.code
        let ownership = CatalogOwnershipIndex([card])
        func entry(fingerprint: String, count: Int) -> PokemonChecklistSnapshotEntry {
            .init(set: set, providerID: set.providerID, providerFingerprint: fingerprint,
                  standardSlotCount: count, expandedSlotCount: count, resource: "fixture.json")
        }
        let checklists = CountingChecklistStore(
            entries: [entry(fingerprint: "first", count: 1)], checklists: [set.id: [slot]]
        )
        let store = CatalogSetCompletionStore(builder: .init(checklistStore: checklists))
        var publications = 0
        let subscription = store.$index.dropFirst().compactMap { $0 }.sink { _ in publications += 1 }
        defer { subscription.cancel() }

        await store.rebuild(sets: [set], ownership: ownership, tier: .standard)
        await store.rebuild(sets: [set], ownership: ownership, tier: .standard)
        await store.rebuild(sets: [set], ownership: ownership, tier: .standard)
        var requests = await checklists.checklistRequestCount()
        XCTAssertEqual(requests, 1, "Reopening Browse must reuse the completed build")
        XCTAssertEqual(publications, 1)

        await store.rebuild(sets: [set], ownership: ownership, tier: .expanded)
        requests = await checklists.checklistRequestCount()
        XCTAssertEqual(requests, 2, "A tier change must rebuild")
        await store.rebuild(sets: [set], ownership: .init(rows: []), tier: .expanded)
        XCTAssertEqual(store.index?.completion(for: set, tier: .expanded)?.owned, 0)
        await store.rebuild(sets: [set], ownership: ownership, tier: .expanded)
        requests = await checklists.checklistRequestCount()
        XCTAssertEqual(requests, 3, "Collection changes must rebuild")

        var reverse = slot
        reverse.masterSetVariant = .reverse
        await checklists.replace(entries: [entry(fingerprint: "second", count: 2)],
                                 checklists: [set.id: [slot, reverse]])
        await store.rebuild(sets: [set], ownership: ownership, tier: .expanded)
        requests = await checklists.checklistRequestCount()
        XCTAssertEqual(requests, 4, "Changed checklist contents must invalidate identical directory inputs")
        XCTAssertEqual(store.index?.completion(for: set, tier: .expanded),
                       SetCompletion(owned: 1, total: 2, unit: "variations"))

        let changedSet = sampleSet(id: "fixture", name: "Renamed fixture")
        await store.rebuild(sets: [changedSet], ownership: ownership, tier: .expanded)
        requests = await checklists.checklistRequestCount()
        XCTAssertEqual(requests, 5, "Same-count directory changes must rebuild")
        XCTAssertEqual(publications, 6, "Changed definitions invalidate the pending index even when rebuilt values are equal")
    }

    @MainActor
    func testCatalogSetCompletionPublishesOnlyNewestCoalescedRequest() async {
        let set = sampleSet(id: "fixture", name: "Fixture")
        let slot = sampleSummary(set: set, name: "Card")
        let card = completionCard(number: "001", variant: .normal)
        card.providerID = slot.providerID
        card.setCode = set.code
        let entry = PokemonChecklistSnapshotEntry(set: set, providerID: set.providerID,
            standardSlotCount: 1, expandedSlotCount: 1, resource: "fixture.json")
        let checklists = CountingChecklistStore(entries: [entry], checklists: [set.id: [slot]])
        await checklists.pauseNextChecklist()
        let store = CatalogSetCompletionStore(builder: .init(checklistStore: checklists))
        var publications: [CatalogSetCompletionIndex?] = []
        let subscription = store.$index.dropFirst().sink { publications.append($0) }
        defer { subscription.cancel() }
        let first = Task { await store.rebuild(sets: [set], ownership: .init([card]), tier: .standard) }
        let started = await waitUntil { await checklists.checklistRequestCount() == 1 }
        XCTAssertTrue(started)
        var newestStarted = false
        let newest = Task {
            newestStarted = true
            await store.rebuild(sets: [set], ownership: .init(rows: []), tier: .expanded)
        }
        let queued = await waitUntil { await MainActor.run { newestStarted } }
        XCTAssertTrue(queued)
        await checklists.resumeChecklist()
        await first.value
        await newest.value
        XCTAssertEqual(publications.count, 1)
        XCTAssertEqual(store.index?.completion(for: set, tier: .expanded),
                       SetCompletion(owned: 0, total: 1, unit: "variations"))
        XCTAssertNil(store.index?.completion(for: set, tier: .standard))
    }

    func testCatalogSetCompletionRetriesUnavailableChecklistWithUnchangedManifest() async {
        let set = sampleSet(id: "fixture", name: "Fixture")
        let slot = sampleSummary(set: set, name: "Card")
        let card = completionCard(number: "001", variant: .normal)
        card.providerID = slot.providerID
        card.setCode = set.code
        let entry = PokemonChecklistSnapshotEntry(set: set, providerID: set.providerID,
            standardSlotCount: 1, expandedSlotCount: 1, resource: "fixture.json")
        let checklists = CountingChecklistStore(entries: [entry], checklists: [:])
        let builder = CatalogSetCompletionBuilder(checklistStore: checklists)
        let ownership = CatalogOwnershipIndex([card])
        let unavailable = await builder.build(sets: [set], ownership: ownership, tier: .standard)
        XCTAssertEqual(unavailable.completion(for: set, tier: .standard), SetCompletion(owned: 1, total: nil, unit: "cards"))
        XCTAssertTrue(CatalogSetListFilter.started.includes(set, ownership: ownership,
            completions: unavailable, tier: .standard))
        await checklists.replace(entries: [entry], checklists: [set.id: [slot]])
        let restored = await builder.build(sets: [set], ownership: ownership, tier: .standard)
        XCTAssertEqual(restored.completion(for: set, tier: .standard)?.owned, 1)
        let reads = await checklists.checklistRequestCount()
        XCTAssertEqual(reads, 2)
    }

    func testCatalogSetCompletionStartedFilterUsesSelectedTier() async {
        let set = sampleSet(id: "fixture", name: "Fixture")
        let normal = sampleSummary(set: set, name: "Card")
        var expandedSlot = normal
        expandedSlot.masterSetVariant = .masterBall
        expandedSlot.isExpandedMasterSetVariant = true
        let card = completionCard(number: "001", variant: .masterBall)
        card.providerID = normal.providerID
        card.setCode = set.code
        let ownership = CatalogOwnershipIndex([card])
        let entry = PokemonChecklistSnapshotEntry(set: set, providerID: set.providerID,
            standardSlotCount: 1, expandedSlotCount: 2, resource: "fixture.json")
        let builder = CatalogSetCompletionBuilder(checklistStore: CountingChecklistStore(
            entries: [entry], checklists: [set.id: [normal, expandedSlot]]
        ))
        let standard = await builder.build(sets: [set], ownership: ownership, tier: .standard)
        let expanded = await builder.build(sets: [set], ownership: ownership, tier: .expanded)
        XCTAssertTrue(CatalogSetListFilter.started.includes(set, ownership: ownership))
        XCTAssertFalse(CatalogSetListFilter.started.includes(
            set, ownership: ownership, completions: standard, tier: .standard
        ))
        XCTAssertTrue(CatalogSetListFilter.started.includes(
            set, ownership: ownership, completions: expanded, tier: .expanded
        ))
        XCTAssertTrue(CatalogSetListFilter.started.includes(
            set, ownership: ownership, completions: standard, tier: .expanded
        ), "A stale tier must fall back to ownership")
    }

    func testCatalogSetCompletionNonPokemonShortcutPreservesOwnershipAndPhysicalMembership() async {
        func set(_ game: CardGame, code: String, printingIDs: Set<String>? = nil) -> CatalogSet {
            .init(catalogID: .init(game: game, providerID: code), name: code, code: code,
                  logoURL: nil, symbolURL: nil, cardCount: 10, releaseDate: nil, sortRank: 1,
                  physicalPrintingIDs: printingIDs)
        }
        let card = CollectedCard(collectionKey: "magic-owned", game: .magic, providerID: "printing",
            name: "Card", setName: "Fixture", setCode: "FiX", cardNumber: "001",
            rarity: nil, imageURL: nil, thumbnailURL: nil, variant: .nonfoil,
            variantResolution: .userConfirmed)
        let sets = [set(.magic, code: "fix"), set(.magic, code: "unowned"),
                    set(.magic, code: " fix "), set(.onePiece, code: "FIX"),
                    set(.magic, code: "bundle", printingIDs: ["PRINTING"]),
                    set(.onePiece, code: "bundle", printingIDs: ["PRINTING"])]
        let ownership = CatalogOwnershipIndex([card])
        let checklists = CountingChecklistStore(entries: [], checklists: [:])
        let index = await CatalogSetCompletionBuilder(checklistStore: checklists).build(
            sets: sets, ownership: ownership, tier: .standard
        )
        for set in sets {
            XCTAssertEqual(index.completion(for: set, tier: .standard), ownership.progress(for: set))
        }
        let reads = await checklists.checklistRequestCount()
        XCTAssertEqual(reads, 0)
    }

    func testCatalogSetCompletionUsesManifestDenominatorAndSkipsUnownedChecklistReads() async {
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "sv08.5"),
            name: "Prismatic Evolutions",
            code: "PRE",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 99,
            releaseDate: nil,
            sortRank: 1
        )
        let normal = CatalogCardSummary(
            game: .pokemon,
            providerID: "sv08.5-001",
            setID: set.catalogID,
            setName: set.name,
            setCode: set.code,
            name: "Eevee",
            collectorNumber: "001",
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: .normal,
            isSoleSlotForCard: false
        )
        let masterBall = CatalogCardSummary(
            game: .pokemon,
            providerID: "sv08.5-001",
            setID: set.catalogID,
            setName: set.name,
            setCode: set.code,
            name: "Eevee",
            collectorNumber: "001",
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: .masterBall,
            isExpandedMasterSetVariant: true,
            isSoleSlotForCard: false
        )
        let entry = PokemonChecklistSnapshotEntry(
            set: set,
            providerID: set.providerID,
            providerFingerprint: "fixture",
            officialCount: 90,
            standardSlotCount: 1,
            expandedSlotCount: 2,
            resource: "sets/fixture.json"
        )
        let checklistStore = CountingChecklistStore(
            entries: [entry],
            checklists: [set.id: [normal, masterBall]]
        )
        let builder = CatalogSetCompletionBuilder(checklistStore: checklistStore)

        let empty = await builder.build(
            sets: [set],
            ownership: CatalogOwnershipIndex(rows: []),
            tier: .standard
        )
        XCTAssertEqual(
            empty.completion(for: set, tier: .standard),
            SetCompletion(owned: 0, total: 1, unit: "variations")
        )
        let emptyChecklistRequests = await checklistStore.checklistRequestCount()
        XCTAssertEqual(emptyChecklistRequests, 0)

        let ownedCard = completionCard(number: "001", variant: .normal)
        let owned = CatalogOwnershipIndex([ownedCard])
        let standard = await builder.build(sets: [set], ownership: owned, tier: .standard)
        XCTAssertEqual(
            standard.completion(for: set, tier: .standard),
            owned.progress(for: [normal])
        )

        let expanded = await builder.build(sets: [set], ownership: owned, tier: .expanded)
        XCTAssertEqual(
            expanded.completion(for: set, tier: .expanded),
            owned.progress(for: [normal, masterBall])
        )
        let loadedChecklistRequests = await checklistStore.checklistRequestCount()
        XCTAssertEqual(loadedChecklistRequests, 2)
    }

    func testCatalogSetCompletionIgnoresCaseDuplicateSetIDs() async {
        let upper = sampleSet(id: "FIXTURE", name: "Fixture")
        let lower = sampleSet(id: "fixture", name: "Fixture")
        let slot = sampleSummary(set: upper, name: "Card")
        let entry = PokemonChecklistSnapshotEntry(
            set: upper,
            providerID: upper.providerID,
            providerFingerprint: "fixture",
            officialCount: 1,
            standardSlotCount: 1,
            expandedSlotCount: 1,
            resource: "sets/fixture.json"
        )
        let checklistStore = CountingChecklistStore(
            entries: [entry],
            checklists: [upper.id: [slot]]
        )
        let ownedCard = completionCard(number: "001", variant: .normal)
        ownedCard.providerID = "fixture-001"
        ownedCard.setName = "Fixture"
        ownedCard.setCode = "FIX"

        let index = await CatalogSetCompletionBuilder(checklistStore: checklistStore).build(
            sets: [upper, lower],
            ownership: CatalogOwnershipIndex([ownedCard]),
            tier: .standard
        )

        let expected = SetCompletion(owned: 1, total: 1, unit: "variations")
        XCTAssertEqual(index.completion(for: upper, tier: .standard), expected)
        XCTAssertEqual(index.completion(for: lower, tier: .standard), expected)
        let checklistRequests = await checklistStore.checklistRequestCount()
        XCTAssertEqual(checklistRequests, 1)
    }

    func testSuccessfulRefreshPublishesCompleteChecklistBeforeBrowseUsesIt() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let row = try decode(TCGdexBrowseSet.self, from: """
        {"id":"base1","name":"Base Set","cardCount":{"total":1,"official":1}}
        """)
        let provider = try decode(TCGdexSetCatalog.self, from: """
        {"id":"base1","name":"Base Set","cards":[{"id":"base1-001","localId":"001","name":"Alakazam","image":null}],"cardCount":{"total":1,"official":1,"normal":1,"reverse":0,"holo":0,"firstEd":1}}
        """)
        let detail = try decode(TCGdexCard.self, from: """
        {"id":"base1-001","localId":"001","name":"Alakazam","image":null,"set":{"id":"base1","name":"Base Set","cardCount":{"total":1,"official":1}},"variants":{"firstEdition":true,"holo":true,"normal":false,"reverse":false,"wPromo":false}}
        """)
        let transport = FakePokemonBrowseTransport(
            rows: [row],
            sets: ["base1": provider],
            cards: ["base1-001": detail]
        )
        let checklistRoot = root.appendingPathComponent("checklists")
        let store = PokemonChecklistStore(root: checklistRoot, bundle: nil)
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
            pokemonTransport: transport,
            checklistStore: store
        )

        await catalog.refreshCatalogNow()
        let sets = try await catalog.sets(for: .pokemon)
        XCTAssertEqual(sets.count, 3)
        for set in sets {
            let page = try await catalog.cards(in: set, cursor: nil)
            XCTAssertFalse(page.items.isEmpty)
        }

        let downloaded = await store.downloadedSnapshot()
        XCTAssertEqual(downloaded?.manifest.entries.count, 3)
        let counts = await transport.requestCounts()
        XCTAssertEqual(counts.set, 1)
        XCTAssertEqual(counts.card, 1)
    }

    func testFailedRefreshLeavesLastCompleteChecklistVisible() async throws {
        // The fixture reuses a finish-certified card ID; this covers the uncertified path.
        try await PokemonFinishCoverage.$certifiedForTesting.withValue([:]) {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let bundledRoot = root.appendingPathComponent("bundled", isDirectory: true)
            let set = sampleSet(id: "sv08.5", name: "Prismatic Evolutions")
            let card = sampleSummary(set: set, name: "Eevee")
            try await writeSnapshot([set: [card]], to: bundledRoot)

            let row = try decode(TCGdexBrowseSet.self, from: """
            {"id":"sv08.5","name":"Prismatic Evolutions","cardCount":{"total":1,"official":1}}
            """)
            let transport = FakePokemonBrowseTransport(rows: [row], setError: TestError.failed)
            let store = PokemonChecklistStore(
                root: root.appendingPathComponent("downloaded"),
                bundle: nil,
                bundledRoot: bundledRoot
            )
            let catalog = BrowseCatalog(
                cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
                pokemonTransport: transport,
                checklistStore: store
            )

            await catalog.refreshCatalogNow()
            let page = try await catalog.cards(in: set, cursor: nil)
            XCTAssertEqual(page.items, [card])
            let sets = try await catalog.sets(for: .pokemon)
            XCTAssertEqual(sets.first?.name, "Prismatic Evolutions")
            let shouldRefreshImmediately = await store.shouldRefresh(now: .now)
            let shouldRefreshAfterBackoff = await store.shouldRefresh(
                now: .now.addingTimeInterval(PokemonChecklistStore.failedRefreshBackoff + 1)
            )
            XCTAssertFalse(shouldRefreshImmediately)
            XCTAssertTrue(shouldRefreshAfterBackoff)
        }
    }

    func testRefreshPublishesSuccessfulSetsWhenALaterSetFails() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let rows = try (1...5).map { index in
            try decode(TCGdexBrowseSet.self, from: """
            {"id":"fixture\(index)","name":"Fixture \(index)","cardCount":{"total":1,"official":1}}
            """)
        }
        var providers: [String: TCGdexSetCatalog] = [:]
        var cards: [String: TCGdexCard] = [:]
        for index in 1...5 {
            let providerID = "fixture\(index)"
            let cardID = "\(providerID)-001"
            providers[providerID] = try decode(TCGdexSetCatalog.self, from: """
            {"id":"\(providerID)","name":"Fixture \(index)","cards":[{"id":"\(cardID)","localId":"001","name":"Card \(index)","image":null}],"cardCount":{"total":1,"official":1}}
            """)
            cards[cardID] = try decode(TCGdexCard.self, from: """
            {"id":"\(cardID)","localId":"001","name":"Card \(index)","image":null,
             "set":{"id":"\(providerID)","name":"Fixture \(index)","cardCount":{"total":1,"official":1}}}
            """)
        }
        let transport = FakePokemonBrowseTransport(
            rows: rows,
            sets: providers,
            cards: cards,
            failingSetIDs: ["fixture3"]
        )
        let store = PokemonChecklistStore(
            root: root.appendingPathComponent("checklists"),
            bundle: nil
        )
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
            pokemonTransport: transport,
            checklistStore: store
        )

        await catalog.refreshCatalogNow()

        let downloaded = await store.downloadedSnapshot()
        let publishedIDs = Set(downloaded?.manifest.entries.map(\.providerID) ?? [])
        XCTAssertTrue(publishedIDs.contains("fixture1"))
        XCTAssertTrue(publishedIDs.contains("fixture2"))
        XCTAssertFalse(publishedIDs.contains("fixture3"))
        XCTAssertTrue(publishedIDs.contains("fixture4"))
        XCTAssertTrue(publishedIDs.contains("fixture5"))

        await catalog.refreshCatalogNow()
        let fixture1Requests = await transport.setRequestCount("fixture1")
        let fixture2Requests = await transport.setRequestCount("fixture2")
        let fixture3Requests = await transport.setRequestCount("fixture3")
        let fixture4Requests = await transport.setRequestCount("fixture4")
        let fixture5Requests = await transport.setRequestCount("fixture5")
        XCTAssertEqual(fixture1Requests, 1)
        XCTAssertEqual(fixture2Requests, 1)
        XCTAssertEqual(fixture3Requests, 2)
        XCTAssertEqual(fixture4Requests, 1)
        XCTAssertEqual(fixture5Requests, 1)
    }

    func testCorruptChecklistEntryDoesNotHideOtherValidEntries() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = sampleSet(id: "fixture1", name: "Fixture One")
        let second = sampleSet(id: "fixture2", name: "Fixture Two")
        let store = PokemonChecklistStore(root: root, bundle: nil)
        try await writeSnapshot(
            [
                first: [sampleSummary(set: first, name: "First")],
                second: [sampleSummary(set: second, name: "Second")]
            ],
            to: root
        )

        let firstResource = root.appendingPathComponent(
            "sets/\(StableCatalogFingerprint.string(first.id)).json"
        )
        try Data("not-json".utf8).write(to: firstResource, options: .atomic)

        let loaded = await store.downloadedSnapshot()
        XCTAssertEqual(
            Set(loaded?.manifest.entries.map(\.providerID) ?? []),
            Set(["fixture2"])
        )
        XCTAssertEqual(loaded?.checklist(for: second.catalogID)?.first?.name, "Second")
        let firstIsReadable = await store.hasMergedChecklist(for: first.catalogID)
        XCTAssertFalse(firstIsReadable)
    }

    /// The shipping configuration has *both* tiers: the bundle ships every set
    /// and the overlay holds whatever has been refreshed. A readable bundled
    /// copy must not mask a corrupt overlay, or the crawl skips the set as
    /// healthy and the app serves older bundled data for it forever.
    func testCorruptChecklistResourceIsRepublishedByTheNextRefresh() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let set = sampleSet(id: "fixture1", name: "Fixture One")
        let bundledRoot = root.appendingPathComponent("bundled")
        let checklistRoot = root.appendingPathComponent("checklists")
        try await writeSnapshot(
            [set: [sampleSummary(set: set, name: "Bundled Card")]],
            to: bundledRoot
        )
        try await writeSnapshot(
            [set: [sampleSummary(set: set, name: "Old Card")]],
            to: checklistRoot
        )
        let resource = checklistRoot.appendingPathComponent(
            "sets/\(StableCatalogFingerprint.string(set.id)).json"
        )
        try Data("not-json".utf8).write(to: resource, options: .atomic)

        let row = try decode(TCGdexBrowseSet.self, from: """
        {"id":"fixture1","name":"Fixture One","cardCount":{"total":1,"official":1}}
        """)
        let provider = try decode(TCGdexSetCatalog.self, from: """
        {"id":"fixture1","name":"Fixture One","cards":[{"id":"fixture1-001","localId":"001","name":"New Card","image":null}],"cardCount":{"total":1,"official":1}}
        """)
        let detail = try decode(TCGdexCard.self, from: """
        {"id":"fixture1-001","localId":"001","name":"New Card","image":null,
         "set":{"id":"fixture1","name":"Fixture One","cardCount":{"total":1,"official":1}}}
        """)
        let transport = FakePokemonBrowseTransport(
            rows: [row],
            sets: ["fixture1": provider],
            cards: [detail.id: detail]
        )
        let store = PokemonChecklistStore(
            root: checklistRoot,
            bundle: nil,
            bundledRoot: bundledRoot
        )
        let catalog = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("pages")),
            pokemonTransport: transport,
            checklistStore: store
        )

        // The overlay owns the merged entry, so its corruption is what decides
        // health — even though a reader can still be served bundled data.
        let isIntactBeforeRefresh = await store.hasMergedChecklist(for: set.catalogID)
        XCTAssertFalse(isIntactBeforeRefresh)
        let servedBeforeRefresh = await store.mergedChecklist(for: set.catalogID)?.first?.name
        XCTAssertEqual(servedBeforeRefresh, "Bundled Card")

        await catalog.refreshCatalogNow()

        let setRequests = await transport.setRequestCount("fixture1")
        let cardName = await store.mergedChecklist(for: set.catalogID)?.first?.name
        let isIntactAfterRefresh = await store.hasMergedChecklist(for: set.catalogID)
        XCTAssertEqual(setRequests, 1)
        XCTAssertEqual(cardName, "New Card")
        XCTAssertTrue(isIntactAfterRefresh)
    }

    func testATransientReadFailureDoesNotPermanentlyMarkASetUnreadable() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let set = sampleSet(id: "fixture1", name: "Fixture One")
        let card = sampleSummary(set: set, name: "Card")
        try await writeSnapshot([set: [card]], to: root)

        let resource = root.appendingPathComponent(
            "sets/\(StableCatalogFingerprint.string(set.id)).json"
        )
        // Keep the manifest entry present, but make the resource temporarily
        // unreadable in the same way an interrupted file operation can.
        try FileManager.default.removeItem(at: resource)
        try FileManager.default.createDirectory(at: resource, withIntermediateDirectories: false)

        let store = PokemonChecklistStore(root: root, bundle: nil)
        let unreadableChecklist = await store.mergedChecklist(for: set.catalogID)
        XCTAssertNil(unreadableChecklist)

        try FileManager.default.removeItem(at: resource)
        try JSONEncoder().encode([card]).write(to: resource, options: .atomic)

        let recoveredChecklist = await store.mergedChecklist(for: set.catalogID)
        XCTAssertEqual(
            recoveredChecklist?.first?.name,
            "Card",
            "a transient read failure must be retried without publishing the set"
        )
    }

    // MARK: - Refresh cadence

    /// A set that fails every crawl must not hold the resume cursor at the end
    /// of the directory forever. Within the interval the next crawl retries
    /// only what is outstanding; past it, the whole directory is swept again.
    func testASweepWithFailuresStillExpiresItsResumeCursor() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let set = sampleSet(id: "fixture1", name: "Fixture One")
        try await writeSnapshot([set: [sampleSummary(set: set, name: "Card")]], to: root)
        let store = PokemonChecklistStore(root: root, bundle: nil)

        await store.recordRefreshProgress(after: "fixture1", failed: true)
        await store.markRefreshSwept()

        let resumeCursor = await store.refreshResumeAfterProviderID()
        XCTAssertEqual(resumeCursor, "fixture1")
        let sweepsImmediately = await store.needsFullSweep(now: .now)
        XCTAssertFalse(sweepsImmediately)
        let sweepsAfterInterval = await store.needsFullSweep(
            now: .now.addingTimeInterval(PokemonChecklistStore.refreshInterval + 1)
        )
        XCTAssertTrue(sweepsAfterInterval)
        // The failure is still recorded, so the expired sweep retries it as
        // part of the ordinary pass rather than forgetting it happened.
        let failed = await store.refreshFailedProviderIDs()
        XCTAssertEqual(failed, Set(["fixture1"]))
    }

    /// Ordinary progress is not a failed attempt. The crawl is cancelled by
    /// every `inactive` scene transition, and a user who opened the app for two
    /// seconds must not be locked out of refreshing for an hour.
    func testProgressWithoutFailureDoesNotArmTheFailureBackoff() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let set = sampleSet(id: "fixture1", name: "Fixture One")
        try await writeSnapshot([set: [sampleSummary(set: set, name: "Card")]], to: root)
        let store = PokemonChecklistStore(root: root, bundle: nil)

        await store.recordRefreshProgress(after: "fixture1")
        let shouldRefreshAfterProgress = await store.shouldRefresh(now: .now)
        XCTAssertTrue(shouldRefreshAfterProgress)

        await store.recordRefreshProgress(after: "fixture2", failed: true)
        let shouldRefreshAfterFailure = await store.shouldRefresh(now: .now)
        XCTAssertFalse(shouldRefreshAfterFailure)
    }

    /// A timestamp in the future means the device clock moved backwards. That
    /// is a reason to distrust the state, never a reason to call the catalog
    /// fresh — the old polarity suppressed every refresh until wall-clock time
    /// caught up.
    func testAFutureTimestampDoesNotSuppressRefreshing() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let set = sampleSet(id: "fixture1", name: "Fixture One")
        try await writeSnapshot([set: [sampleSummary(set: set, name: "Card")]], to: root)
        let store = PokemonChecklistStore(root: root, bundle: nil)

        let future = Date.now.addingTimeInterval(60 * 60 * 24 * 30)
        await store.markRefreshSucceeded(at: future)

        let shouldRefresh = await store.shouldRefresh(now: .now)
        XCTAssertTrue(shouldRefresh)
        let needsFullSweep = await store.needsFullSweep(now: .now)
        XCTAssertTrue(needsFullSweep)
    }

    func testLimitlessArtworkNormalizesPrintedKeys() throws {
        let cases: [(code: String, number: String, key: String)] = [
            ("SLG", "1", "SLG_001"),
            ("BRS", "TG01", "BRS_TG1"),
            ("CRZ", "GG01", "CRZ_GG1"),
            ("SHF", "SV001", "SHF_SV1"),
            ("CEL", "CC001", "CEL_CC1"),
            ("PBL", "119", "PBL_119")
        ]

        for value in cases {
            let urls = LimitlessArtwork.urls(
                setCode: value.code,
                collectorNumber: value.number
            )
            XCTAssertNotNil(urls)
            XCTAssertEqual(
                urls?.small.absoluteString,
                "https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/\(value.code)/\(value.key)_R_EN_XS.png"
            )
            XCTAssertEqual(
                urls?.full.absoluteString,
                "https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/\(value.code)/\(value.key)_R_EN.png"
            )
        }

        XCTAssertNil(LimitlessArtwork.urls(setCode: "AQ", collectorNumber: "050a"))
        XCTAssertNil(LimitlessArtwork.urls(setCode: "PBL", collectorNumber: "050a"))

        let mee = try XCTUnwrap(
            LimitlessArtwork.urls(setCode: "MEE", collectorNumber: "001")
        )
        XCTAssertTrue(mee.small.absoluteString.hasSuffix("MEE/MEE_001_R_EN_XS.png"))
        XCTAssertTrue(mee.full.absoluteString.hasSuffix("MEE/MEE_001_R_EN.png"))

        XCTAssertNil(
            LimitlessArtwork.urls(
                setCode: "ZZZ",
                collectorNumber: "001",
                authorizedBySignedRegistry: false
            )
        )
        XCTAssertNotNil(
            LimitlessArtwork.urls(
                setCode: "ZZZ",
                collectorNumber: "001",
                authorizedBySignedRegistry: true
            )
        )
    }

    func testPokemonSetsPreferDescriptorPublishedArtworkFallbacksOverSnapshot() throws {
        let descriptor = PokemonCatalogSetDescriptor(
            providerSetID: "future",
            displayName: "Future Set",
            releaseDate: "2026-09-16",
            releaseOrder: 1,
            recognitionKind: .expansion,
            printedCode: "FTR",
            officialCount: 30,
            printedPrefix: nil,
            catalogLocalIDPrefix: nil,
            localIDPadWidth: nil,
            scanEnabled: true,
            logoURL: nil,
            symbolURL: nil,
            artworkFallbackURLs: ["https://images.scrydex.com/pokemon/future-001/large"]
        )
        let snapshot = [URL(string: "https://assets.tcgdex.net/en/future/001/high.png")!]

        XCTAssertEqual(
            BrowseCatalogArtworkSelection.fallbackURLs(
                descriptor: descriptor,
                snapshotURLs: snapshot
            ),
            [URL(string: "https://images.scrydex.com/pokemon/future-001/large")!]
        )
    }

    func testPokemonSetsFallBackToSnapshotWhenDescriptorOmitsArtworkFallbacks() throws {
        let descriptor = PokemonCatalogSetDescriptor(
            providerSetID: "future",
            displayName: "Future Set",
            releaseDate: "2026-09-16",
            releaseOrder: 1,
            recognitionKind: .expansion,
            printedCode: "FTR",
            officialCount: 30,
            printedPrefix: nil,
            catalogLocalIDPrefix: nil,
            localIDPadWidth: nil,
            scanEnabled: true,
            logoURL: nil,
            symbolURL: nil
        )
        let snapshot = [URL(string: "https://assets.tcgdex.net/en/future/001/high.png")!]

        XCTAssertEqual(
            BrowseCatalogArtworkSelection.fallbackURLs(
                descriptor: descriptor,
                snapshotURLs: snapshot
            ),
            snapshot
        )
    }

    func testSignedCardArtworkFillsSummariesWithNoProviderImage() throws {
        let cardArtwork = CatalogCardArtwork(
            localID: "001",
            thumbnailURL: "https://images.scrydex.com/pokemon/me55c-001/small",
            imageURL: "https://images.scrydex.com/pokemon/me55c-001/large"
        )
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "30th-c"),
            name: "30th Celebration Classic Collection",
            code: "Not scannable",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 30,
            releaseDate: nil,
            sortRank: 1,
            cardArtwork: ["001": cardArtwork]
        )
        let summary = sampleSummary(set: set, name: "Fixture")

        let enriched = BrowseCatalog.applyingSignedCardArtwork([summary], set: set)

        XCTAssertEqual(enriched.first?.thumbnailURL?.absoluteString, cardArtwork.thumbnailURL)
        XCTAssertEqual(enriched.first?.imageURL?.absoluteString, cardArtwork.imageURL)
    }

    func testSignedCardArtworkNeverOverridesAnExistingTCGdexImage() throws {
        let signed = CatalogCardArtwork(
            localID: "001",
            thumbnailURL: "https://images.scrydex.com/pokemon/me55c-001/small",
            imageURL: "https://images.scrydex.com/pokemon/me55c-001/large"
        )
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "30th-c"),
            name: "30th Celebration Classic Collection",
            code: "Not scannable",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 30,
            releaseDate: nil,
            sortRank: 1,
            cardArtwork: ["001": signed]
        )
        let providerThumbnail = URL(string: "https://assets.tcgdex.net/en/me/me55c/001/low.png")!
        let providerImage = URL(string: "https://assets.tcgdex.net/en/me/me55c/001/high.png")!
        let summary = sampleSummary(set: set, name: "Fixture")
            .withArtwork(thumbnailURL: providerThumbnail, imageURL: providerImage)

        let enriched = BrowseCatalog.applyingSignedCardArtwork([summary], set: set)

        XCTAssertEqual(enriched.first?.thumbnailURL, providerThumbnail)
        XCTAssertEqual(enriched.first?.imageURL, providerImage)
    }

    func testStoredChecklistWithNilImagesPicksUpSignedCardArtworkWithoutReconciliation() throws {
        let signed = CatalogCardArtwork(
            localID: "001",
            thumbnailURL: "https://images.scrydex.com/pokemon/me55c-001/small",
            imageURL: "https://images.scrydex.com/pokemon/me55c-001/large"
        )
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "30th-c"),
            name: "30th Celebration Classic Collection",
            code: "Not scannable",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 30,
            releaseDate: nil,
            sortRank: 1,
            cardArtwork: ["001": signed]
        )
        let storedSummary = sampleSummary(set: set, name: "Fixture")

        // This models the persisted checklist row after its original
        // reconciliation saw TCGdex image: nil. The signed map is read at the
        // Browse boundary, so no provider probe or reconciliation is needed.
        let displayed = BrowseCatalog.applyingSignedCardArtwork([storedSummary], set: set)

        XCTAssertEqual(displayed.first?.thumbnailURL?.absoluteString, signed.thumbnailURL)
        XCTAssertEqual(displayed.first?.imageURL?.absoluteString, signed.imageURL)
    }

    func testGalleryArtworkUsesSignedInheritedLogoAndKeepsProviderIdentity() throws {
        let provider = try decode(TCGdexSetCatalog.self, from: """
        {"id":"swsh10tg","name":"Lost Origin Trainer Gallery","cards":[],"cardCount":{"total":0,"official":0}}
        """)
        let base = sampleSet(
            id: "swsh10tg",
            name: "Lost Origin Trainer Gallery",
            logoURL: URL(string: "https://assets.tcgdex.net/en/swsh/swsh10/logo.png")
        )

        let enriched = PokemonMasterSetChecklistBuilder.enrichedSet(base, providerSet: provider)

        XCTAssertEqual(enriched.providerID, "swsh10tg")
        XCTAssertEqual(
            enriched.logoURL?.absoluteString,
            "https://assets.tcgdex.net/en/swsh/swsh10/logo.png"
        )
        XCTAssertNil(enriched.symbolURL)
    }

    func testTCGdexSetCatalogRetainsProviderEvidenceAndDecodesOlderRows() throws {
        let current = try decode(TCGdexSetCatalog.self, from: """
        {
          "id": "30th",
          "name": "30th Celebration",
          "cards": [],
          "serie": {"id": "me", "name": "Mega Evolution"},
          "abbreviation": {"official": "30C"},
          "cardCount": {"total": 128, "official": 128}
        }
        """)
        XCTAssertEqual(current.serie?.id, "me")
        XCTAssertEqual(current.serie?.name, "Mega Evolution")
        XCTAssertEqual(current.abbreviation?.official, "30C")
        XCTAssertEqual(current.cardCount?.official, 128)

        let older = try decode(TCGdexSetCatalog.self, from: """
        {"id":"sv99","name":"Recorded Set","cards":[],"cardCount":{"total":1,"official":1}}
        """)
        XCTAssertNil(older.serie)
        XCTAssertNil(older.abbreviation)
    }

    func testArtworkSourceOrdersProviderThenLimitlessFallbacks() {
        let thumbnail = URL(string: "https://example.com/thumbnail.png")!
        let full = URL(string: "https://example.com/full.png")!
        let source = CatalogCardArtworkSource(
            game: .pokemon,
            setCode: "BRS",
            collectorNumber: "TG01",
            thumbnailURL: thumbnail,
            imageURL: full,
            prefersFullSize: true
        )

        XCTAssertEqual(source.primaryURL, full)
        XCTAssertEqual(source.fallbacks.first, thumbnail)
        XCTAssertEqual(
            source.fallbacks.last?.absoluteString,
            "https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/BRS/BRS_TG1_R_EN.png"
        )

        let repeated = URL(string: "https://example.com/repeated.png")!
        let duplicateSource = CatalogCardArtworkSource(
            game: nil,
            setCode: nil,
            collectorNumber: nil,
            thumbnailURL: repeated,
            imageURL: repeated,
            prefersFullSize: true
        )
        XCTAssertEqual(duplicateSource.remoteCandidates, [.remote(repeated)])
    }

    func testClassicArtworkRecoversMissingAndForbiddenProviderImagesByExactProduct() {
        let forbidden = URL(string: "https://images.scrydex.com/pokemon/me55c-001/large")!
        let charizard = CatalogCardArtworkSource(
            game: .pokemon, setCode: "30TH-C", collectorNumber: "001",
            thumbnailURL: nil, imageURL: forbidden, prefersFullSize: false,
            limitlessArtworkAuthorized: false, providerID: "30th-c-001", providerSetID: "30th-c"
        )
        XCTAssertEqual(charizard.primaryURL, forbidden, "Keep published artwork first")
        XCTAssertEqual(charizard.fallbacks.map(\.absoluteString), [
            "https://tcgplayer-cdn.tcgplayer.com/product/714372_400w.jpg",
            "https://tcgplayer-cdn.tcgplayer.com/product/714372_in_1000x1000.jpg"
        ])
        let lugia = CatalogCardArtworkSource(
            game: .pokemon, setCode: "30TH-C", collectorNumber: "029",
            thumbnailURL: nil, imageURL: nil, prefersFullSize: true,
            providerID: "30th-c-029", providerSetID: "30th-c"
        )
        XCTAssertEqual(lugia.primaryURL?.absoluteString,
                       "https://tcgplayer-cdn.tcgplayer.com/product/714386_in_1000x1000.jpg")
        XCTAssertEqual(lugia.fallbacks.first?.absoluteString,
                       "https://tcgplayer-cdn.tcgplayer.com/product/714386_400w.jpg")
    }

    func testClassicArtworkCoversEveryReviewedCardWithoutDownloadedArtworkMap() {
        let entries = PokemonTCGCSVMapping.entries.filter { $0.setID == "30th-c" }
        XCTAssertEqual(entries.count, 30)
        var images = Set<URL>()
        for entry in entries {
            let source = CatalogCardArtworkSource(
                game: .pokemon, setCode: "30TH-C", collectorNumber: entry.printedNumber,
                thumbnailURL: nil, imageURL: nil, prefersFullSize: false,
                providerID: entry.cardID, providerSetID: "30th-c"
            )
            XCTAssertEqual(source.remoteCandidates.count, 2, entry.cardID)
            if let url = source.primaryURL { images.insert(url) }
        }
        XCTAssertEqual(images.count, 30, "Repeated printed numbers must retain distinct product images")
    }

    func testClassicArtworkDoesNotGuessAcrossGamesSetsOrUnreviewedIdentities() {
        let cases: [(CardGame?, String?, String?)] = [
            (.magic, "30th-c-001", "30th-c"),
            (.pokemon, "30th-c-001", "base1"),
            (.pokemon, "base1-4", "30th-c"),
            (.pokemon, "30th-001", "30th-c"),
            (.pokemon, "30th-c-999", "30th-c"),
            (.pokemon, nil, "30th-c"),
            (.pokemon, "30th-c-001", nil)
        ]
        for (game, providerID, setID) in cases {
            let source = CatalogCardArtworkSource(
                game: game, setCode: "30TH-C", collectorNumber: "001",
                thumbnailURL: nil, imageURL: nil, prefersFullSize: false,
                limitlessArtworkAuthorized: false, providerID: providerID, providerSetID: setID
            )
            XCTAssertTrue(source.remoteCandidates.isEmpty, "\(String(describing: providerID)) / \(String(describing: setID))")
        }
    }

    func testSetArtworkSourceUsesRequestedKindForKnownSnapshotGap() {
        let logoURL = URL(string: "https://assets.tcgdex.net/en/sv/sv08.5/logo.png")!
        let set = sampleSet(
            id: "sv08.5",
            name: "Prismatic Evolutions",
            logoURL: logoURL,
            symbolURL: nil
        )

        let logoSource = PokemonArtworkFallbacks.setSource(for: set, kind: .logo)
        XCTAssertEqual(logoSource.candidates.first, .remote(logoURL))
        XCTAssertEqual(
            logoSource.candidates.dropFirst().map { $0 },
            [
                .remote(URL(string: "https://assets.tcgdex.net/en/sv/sv08.5/logo")!),
                .remote(URL(string: "https://assets.tcgdex.net/en/sv/sv08.5/logo.webp")!),
                .bundled("PokemonSetArtwork_sv08_5_logo"),
                .bundled("PokemonSetArtwork_sv08_5_symbol")
            ]
        )

        let symbolSource = PokemonArtworkFallbacks.setSource(for: set, kind: .symbol)
        XCTAssertEqual(
            symbolSource.candidates,
            [
                .bundled("PokemonSetArtwork_sv08_5_symbol"),
                .remote(logoURL),
                .remote(URL(string: "https://assets.tcgdex.net/en/sv/sv08.5/logo")!),
                .remote(URL(string: "https://assets.tcgdex.net/en/sv/sv08.5/logo.webp")!),
                .bundled("PokemonSetArtwork_sv08_5_logo")
            ]
        )
    }

    func testSetArtworkSourceLeavesNonTCGdexHostsUntransformed() {
        let scrydex = URL(string: "https://images.scrydex.com/pokemon/me55c-logo/logo")!
        let set = sampleSet(
            id: "30th-c",
            name: "30th Celebration Classic Collection",
            logoURL: scrydex
        )

        XCTAssertEqual(
            PokemonArtworkFallbacks.setSource(for: set, kind: .logo).candidates,
            [.remote(scrydex)]
        )
    }

    func testSetArtworkSourcePreservesCallerRequestedOrdering() {
        let logoURL = URL(string: "https://example.com/logo.png")!
        let symbolURL = URL(string: "https://example.com/symbol.png")!
        let set = sampleSet(
            id: "sv08.5",
            name: "Prismatic Evolutions",
            logoURL: logoURL,
            symbolURL: symbolURL
        )

        let logoSource = PokemonArtworkFallbacks.setSource(for: set, kind: .logo)
        XCTAssertEqual(
            logoSource.candidates,
            [
                .remote(logoURL),
                .bundled("PokemonSetArtwork_sv08_5_logo"),
                .remote(symbolURL),
                .bundled("PokemonSetArtwork_sv08_5_symbol")
            ]
        )

        let symbolSource = PokemonArtworkFallbacks.setSource(for: set, kind: .symbol)
        XCTAssertEqual(
            symbolSource.candidates,
            [
                .remote(symbolURL),
                .bundled("PokemonSetArtwork_sv08_5_symbol"),
                .remote(logoURL),
                .bundled("PokemonSetArtwork_sv08_5_logo")
            ]
        )
    }

    func testSetArtworkSourcePrefersRequestedLogoRemoteWhenBothURLsExist() {
        let logoURL = URL(string: "https://example.com/logo.png")!
        let symbolURL = URL(string: "https://example.com/symbol.png")!
        let set = sampleSet(
            id: "fixture",
            name: "Fixture",
            logoURL: logoURL,
            symbolURL: symbolURL
        )

        XCTAssertEqual(
            PokemonArtworkFallbacks.setSource(for: set, kind: .logo).candidates,
            [.remote(logoURL), .remote(symbolURL)]
        )
    }

    func testSetArtworkSourceAddsExtensionlessAndWebPTCGdexCandidatesAfterPNGURL() {
        let cases: [(id: String, family: String)] = [
            ("sv01", "sv"),
            ("ecard1", "ecard"),
            ("xy10", "xy")
        ]

        for value in cases {
            let logoPNG = URL(string: "https://assets.tcgdex.net/en/\(value.family)/\(value.id)/logo.png")!
            let symbolPNG = URL(string: "https://assets.tcgdex.net/univ/\(value.family)/\(value.id)/symbol.png")!
            let set = sampleSet(
                id: value.id,
                name: value.id,
                logoURL: logoPNG,
                symbolURL: symbolPNG
            )

            XCTAssertEqual(
                PokemonArtworkFallbacks.setSource(for: set, kind: .logo).candidates,
                [
                    .remote(logoPNG),
                    .remote(URL(string: "https://assets.tcgdex.net/en/\(value.family)/\(value.id)/logo")!),
                    .remote(URL(string: "https://assets.tcgdex.net/en/\(value.family)/\(value.id)/logo.webp")!),
                    .remote(symbolPNG),
                    .remote(URL(string: "https://assets.tcgdex.net/univ/\(value.family)/\(value.id)/symbol")!),
                    .remote(URL(string: "https://assets.tcgdex.net/univ/\(value.family)/\(value.id)/symbol.webp")!),
                    .remote(URL(string: "https://assets.tcgdex.net/en/\(value.family)/\(value.id)/symbol.png")!),
                    .remote(URL(string: "https://assets.tcgdex.net/en/\(value.family)/\(value.id)/symbol")!),
                    .remote(URL(string: "https://assets.tcgdex.net/en/\(value.family)/\(value.id)/symbol.webp")!)
                ],
                "TCGdex fallback candidates missing for \(value.id)"
            )
        }
    }

    func testSetArtworkSourceNormalizesExtensionlessTCGdexProviderURL() {
        let logoStem = URL(string: "https://assets.tcgdex.net/en/me/30th/logo")!
        let set = sampleSet(
            id: "30th",
            name: "30th Celebration",
            logoURL: logoStem
        )

        XCTAssertEqual(
            PokemonArtworkFallbacks.setSource(for: set, kind: .logo).candidates,
            [
                .remote(URL(string: "https://assets.tcgdex.net/en/me/30th/logo.png")!),
                .remote(logoStem)
            ]
        )
    }

    func testTCGdexSymbolCandidatesTrySiblingPrefixWithoutReplacingStoredPath() {
        let cases: [(id: String, family: String, storedPrefix: String, siblingPrefix: String)] = [
            ("sv03", "sv", "univ", "en"),
            ("me05", "me", "en", "univ")
        ]

        for value in cases {
            let symbolURL = URL(
                string: "https://assets.tcgdex.net/\(value.storedPrefix)/\(value.family)/\(value.id)/symbol.png"
            )!
            let set = sampleSet(
                id: value.id,
                name: value.id,
                logoURL: nil,
                symbolURL: symbolURL
            )
            let storedStem = URL(
                string: "https://assets.tcgdex.net/\(value.storedPrefix)/\(value.family)/\(value.id)/symbol"
            )!
            let siblingPNG = URL(
                string: "https://assets.tcgdex.net/\(value.siblingPrefix)/\(value.family)/\(value.id)/symbol.png"
            )!
            let siblingStem = URL(
                string: "https://assets.tcgdex.net/\(value.siblingPrefix)/\(value.family)/\(value.id)/symbol"
            )!

            XCTAssertEqual(
                PokemonArtworkFallbacks.setSource(for: set, kind: .symbol).candidates,
                [
                    .remote(symbolURL),
                    .remote(storedStem),
                    .remote(URL(string: "\(storedStem.absoluteString).webp")!),
                    .remote(siblingPNG),
                    .remote(siblingStem),
                    .remote(URL(string: "\(siblingStem.absoluteString).webp")!)
                ],
                "The stored TCGdex symbol path must remain first for \(value.id)"
            )
        }
    }

    func testSetArtworkSourcePrefersBundledLogoBeforeRemoteSymbol() {
        let symbolURL = URL(string: "https://example.com/symbol.png")!
        let set = sampleSet(
            id: "sv08.5",
            name: "Prismatic Evolutions",
            logoURL: nil,
            symbolURL: symbolURL
        )

        let candidates = PokemonArtworkFallbacks.setSource(for: set, kind: .logo).candidates
        XCTAssertEqual(candidates.first, .bundled("PokemonSetArtwork_sv08_5_logo"))
        XCTAssertEqual(candidates.dropFirst().first, .remote(symbolURL))
    }

    func testSetArtworkSourceAppendsCardArtworkLastAndRemovesDuplicates() {
        let logoURL = URL(string: "https://example.com/logo.png")!
        let cardOne = URL(string: "https://assets.tcgdex.net/en/me/30th/card-1/high.png")!
        let cardTwo = URL(string: "https://assets.tcgdex.net/en/me/30th/card-2/high.png")!
        let set = sampleSet(
            id: "30th-c",
            name: "30th Classic Collection",
            logoURL: logoURL,
            artworkFallbackURLs: [cardOne, cardOne, cardTwo]
        )

        let candidates = PokemonArtworkFallbacks.setSource(for: set, kind: .logo).candidates
        XCTAssertEqual(candidates.dropLast(2), [.remote(logoURL)])
        XCTAssertEqual(candidates.suffix(2), [.remote(cardOne), .remote(cardTwo)])
    }

    func testSetArtworkSourceUsesSignedInheritedLogoWithoutClientParentRules() {
        let inheritedLogo = URL(string: "https://assets.tcgdex.net/en/me/30th/logo.png")!
        let set = sampleSet(
            id: "30th-c",
            name: "30th Celebration Classic Collection",
            logoURL: inheritedLogo
        )
        let candidates = PokemonArtworkFallbacks.setSource(for: set, kind: .logo).candidates

        XCTAssertEqual(candidates.first, .remote(inheritedLogo))
        XCTAssertFalse(candidates.contains { candidate in
            guard case let .remote(url) = candidate else { return false }
            return url.path.contains("/swsh/")
        })
    }

    func testCatalogCachedImageSkipsMissingBundledCandidate() {
        let remote = URL(string: "https://example.com/fallback.png")!
        let candidates: [PokemonArtworkFallbacks.Candidate] = [
            .bundled("PokemonSetArtwork_that_does_not_exist"),
            .remote(remote)
        ]

        XCTAssertEqual(
            CatalogCachedImage.candidatesSkippingMissingBundledAssets(candidates),
            [.remote(remote)]
        )
    }

    func testMagicSetArtworkSourceHasNoBundledOrParentCandidates() {
        let set = CatalogSet(
            catalogID: CatalogSetID(game: .magic, providerID: "me02"),
            name: "Magic fixture",
            code: "MEE",
            logoURL: URL(string: "https://example.com/logo.svg"),
            symbolURL: URL(string: "https://example.com/symbol.svg"),
            cardCount: 1,
            releaseDate: nil,
            sortRank: 1
        )

        let candidates = PokemonArtworkFallbacks.setSource(for: set, kind: .logo).candidates
        XCTAssertTrue(candidates.allSatisfy { if case .remote = $0 { return true }; return false })
        XCTAssertFalse(candidates.contains { if case .bundled = $0 { return true }; return false })
    }

    func testBundledSnapshotImageURLLessRowsHaveExplicitLimitlessCoverage() async throws {
        let root = try makeTemporaryCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PokemonChecklistStore(
            root: root,
            bundle: Bundle.main
        )
        let bundledSnapshot = await store.bundledSnapshot()
        let snapshot = try XCTUnwrap(bundledSnapshot)
        let imageURLLessCodes = snapshot.manifest.entries.compactMap { entry -> String? in
            guard snapshot.checklist(for: entry.set.catalogID)?.contains(where: {
                $0.imageURL == nil && $0.limitlessArtworkAuthorized != false
            }) == true
            else { return nil }
            return entry.set.code.uppercased()
        }

        for code in Set(imageURLLessCodes) {
            XCTAssertTrue(
                LimitlessArtwork.supportedSetCodes.contains(code)
                    || LimitlessArtwork.knownUncoveredSetCodes.contains(code),
                "Uncovered image-less code needs an explicit artwork decision: \(code)"
            )
        }
    }

    /// MEP and SVP promos publish no provider artwork for many cards. Their
    /// Limitless keys were verified card by card, so every surface (Browse,
    /// search, saved copies with no registry decision, and cached summaries
    /// that still carry the old expansion-only `false`) derives the same art.
    func testVerifiedPromoSeriesDeriveLimitlessArtworkOnEverySurface() throws {
        let mep106 = "https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/tpci/MEP/MEP_106_R_EN.png"
        for authorized in [nil, false, true] as [Bool?] {
            let urls = try XCTUnwrap(LimitlessArtwork.urls(setCode: "MEP", collectorNumber: "106",
                                                            authorizedBySignedRegistry: authorized))
            XCTAssertEqual(urls.full.absoluteString, mep106)
        }
        XCTAssertNotNil(LimitlessArtwork.urls(setCode: "SVP", collectorNumber: "102"))
        // Older promo series are not hosted under any verified key, and a
        // non-numeric promo is never turned into a guessed key.
        XCTAssertNil(LimitlessArtwork.urls(setCode: "SWSH", collectorNumber: "SWSH074"))
        XCTAssertNil(LimitlessArtwork.urls(setCode: "SM", collectorNumber: "SM125"))
        XCTAssertNil(LimitlessArtwork.urls(setCode: "MEP", collectorNumber: "Museum"))

        let registry = PokemonCatalogRegistry.bundledSeed
        XCTAssertTrue(LimitlessArtwork.authorizes(try XCTUnwrap(registry.descriptor(forProviderSetID: "mep"))))
        XCTAssertTrue(LimitlessArtwork.authorizes(try XCTUnwrap(registry.descriptor(forProviderSetID: "svp"))))
        XCTAssertFalse(LimitlessArtwork.authorizes(try XCTUnwrap(registry.descriptor(forProviderSetID: "swshp"))))

        // A saved copy or portfolio holding with no provider artwork.
        let saved = CatalogCardArtworkSource(game: .pokemon, setCode: "MEP", collectorNumber: "106",
                                             thumbnailURL: nil, imageURL: nil, prefersFullSize: true)
        XCTAssertEqual(saved.primaryURL?.absoluteString, mep106)
    }

    func testCatalogCardDisplayGroupRejectsEmptySummaries() {
        let identity = CatalogCardDisplayIdentity(
            game: .pokemon,
            setID: CatalogSetID(game: .pokemon, providerID: "sv08"),
            providerID: "card-1",
            collectorNumber: "001"
        )

        XCTAssertNil(CatalogCardDisplayGroup(identity: identity, summaries: []))
    }

    private func writeSnapshot(
        _ values: [CatalogSet: [CatalogCardSummary]],
        to root: URL
    ) async throws {
        try await PokemonChecklistStore(root: root, bundle: nil).publish(checklistSnapshot(values))
    }

    private func checklistSnapshot(_ values: [CatalogSet: [CatalogCardSummary]]) -> PokemonChecklistSnapshot {
        let entries = values.keys.sorted { $0.id < $1.id }.map { set in
            PokemonChecklistSnapshotEntry(
                set: set,
                providerID: set.providerID,
                providerFingerprint: "fixture-\(set.providerID)",
                resource: "sets/\(StableCatalogFingerprint.string(set.id)).json"
            )
        }
        let manifest = PokemonChecklistSnapshotManifest(
            schemaVersion: PokemonChecklistSnapshotVersion.schema,
            rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
            generatedAt: .now,
            directoryFingerprint: "fixture",
            entries: entries
        )
        return PokemonChecklistSnapshot(
            manifest: manifest,
            checklists: Dictionary(uniqueKeysWithValues: values.map { ($0.key.id, $0.value) })
        )
    }

    private func sampleSet(
        id: String,
        name: String,
        logoURL: URL? = nil,
        symbolURL: URL? = nil,
        artworkFallbackURLs: [URL]? = nil
    ) -> CatalogSet {
        CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: id),
            name: name,
            code: "FIX",
            logoURL: logoURL,
            symbolURL: symbolURL,
            cardCount: 1,
            releaseDate: nil,
            sortRank: 1,
            artworkFallbackURLs: artworkFallbackURLs
        )
    }

    private func sampleSummary(set: CatalogSet, name: String) -> CatalogCardSummary {
        CatalogCardSummary(
            game: .pokemon,
            providerID: "\(set.providerID)-001",
            setID: set.catalogID,
            setName: set.name,
            setCode: set.code,
            name: name,
            collectorNumber: "001",
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: .normal,
            isExpandedMasterSetVariant: false,
            isSoleSlotForCard: true
        )
    }

    private func makeTemporaryCacheDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func waitUntil(_ condition: @escaping () async -> Bool) async -> Bool {
        for _ in 0..<100 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private func completionCard(
        number: String,
        variant: PhysicalVariant,
        quantity: Int = 1
    ) -> CollectedCard {
        CollectedCard(
            collectionKey: "test:\(number)#\(variant.id)",
            game: .pokemon,
            providerID: "sv08.5-\(number)",
            name: "Card \(number)",
            setName: "Prismatic Evolutions",
            setCode: "PRE",
            cardNumber: number,
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: variant,
            variantResolution: .userConfirmed,
            quantity: quantity
        )
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from string: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(string.utf8))
    }

    private func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

private struct CatalogDetailRenderProvider: BrowseCatalogProviding {
    let summary: CatalogCardSummary
    let details: CatalogCardDetails
    let gameRegistry = CardGameRegistry(descriptors: [
        .init(game: .pokemon, displayName: "Pokémon", sortOrder: 0, capabilities: [.browse, .collectionWrite])
    ])

    func sets(for game: CardGame) async throws -> [CatalogSet] { [details.set] }
    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [summary], nextCursor: nil)
    }
    func searchCards(named query: String, game: CardGame, setIDs: Set<CatalogSetID>,
                     cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [summary], nextCursor: nil)
    }
    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails { details }
    func installedDetails(for summary: CatalogCardSummary) async -> CatalogCardDetails? { details }
    nonisolated func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]> {
        AsyncStream { $0.finish() }
    }
}

private struct ChecklistScanFixture: Sendable {
    let oldFingerprint = String(repeating: "a", count: 64)
    let currentFingerprint = String(repeating: "b", count: 64)
    let key = "pokemon|fixture|1|100"
    let set = CatalogSet(catalogID: .init(game: .pokemon, providerID: "fixture"),
        name: "Fixture", code: "TST", logoURL: nil, symbolURL: nil, cardCount: 1, releaseDate: nil, sortRank: 0)
    let diskRoot: URL
    let disk: ResolvedPokemonCardCache
    let store: PokemonChecklistStore
    let source: CountingPokemonCardSource
    let catalog: CardCatalog
    let identifier: ScanIdentifier

    init(root: URL, exactBundle: Bool = false) async throws {
        let registry = PokemonCatalogRegistry(release: .init(revision: 2, generatedAt: .now, sets: [
            .init(providerSetID: set.providerID, displayName: set.name, releaseDate: "2026-01-01", releaseOrder: 1,
                recognitionKind: .expansion, printedCode: set.code, officialCount: 100, printedPrefix: nil,
                catalogLocalIDPrefix: nil, localIDPadWidth: nil, scanEnabled: true, logoURL: nil, symbolURL: nil,
                providerFingerprint: currentFingerprint)
        ]))
        identifier = try XCTUnwrap(PokemonScanProfile(registry: registry).parse("TST EN 001/100"))
        let bundle = root.appendingPathComponent("bundled")
        store = PokemonChecklistStore(root: root.appendingPathComponent("downloaded"), bundle: nil, bundledRoot: bundle)
        diskRoot = root.appendingPathComponent("resolved")
        disk = ResolvedPokemonCardCache(root: diskRoot, appVersion: "test")
        source = CountingPokemonCardSource(primary: .failure(.badResponse), fallback: .failure(.badResponse),
            recoveredArtwork: .init(thumbnail: "https://example.com/low.png", image: "https://example.com/high.png",
                source: .tcgdexCDNProbe))
        catalog = CardCatalog(source: source, offline: PokemonOfflineCatalog(store: store, registry: registry),
            resolvedDiskCache: disk, tcgdexBreaker: TCGdexCircuitBreaker(cooldown: 0), registry: registry)
        try await PokemonChecklistStore(root: bundle, bundle: nil).publish(
            snapshot(exactBundle ? .holo : .normal, fingerprint: exactBundle ? currentFingerprint : oldFingerprint)
        )
    }

    func snapshot(_ variant: PhysicalVariant, fingerprint: String?) -> PokemonChecklistSnapshot {
        let summary = CatalogCardSummary(game: .pokemon, providerID: "fixture-001", setID: set.catalogID,
            setName: set.name, setCode: set.code, name: "Fixture Card", collectorNumber: "001",
            thumbnailURL: nil, imageURL: nil, masterSetVariant: variant)
        let entry = PokemonChecklistSnapshotEntry(set: set, providerID: set.providerID, providerFingerprint: fingerprint,
            officialCount: 100, standardSlotCount: 1, expandedSlotCount: 1, resource: "sets/fixture.json")
        return PokemonChecklistSnapshot(manifest: .init(schemaVersion: PokemonChecklistSnapshotVersion.schema,
            rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules, generatedAt: .now,
            directoryFingerprint: "fixture", entries: [entry]), checklists: [set.id: [summary]])
    }
}

private actor ChecklistScanGate {
    private let started: XCTestExpectation
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    init(started: XCTestExpectation) { self.started = started }

    func pause() async {
        guard !released else { return }
        await withCheckedContinuation {
            continuation = $0
            started.fulfill()
        }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

private actor RecordingPokemonBulkPriceSource: PokemonBulkPriceSource {
    private let map: PokemonBulkPriceMap
    private var pairs: [String] = []

    init(map: PokemonBulkPriceMap) {
        // The live list dates every card's price; Browse shows no list price
        // without one. Stamp a recent date where a fixture gives none.
        let recent = Date.now.addingTimeInterval(-3600)
        self.map = PokemonBulkPriceMap(valuesByCanonicalKey: map.valuesByCardID,
            providerUpdatedAtByCanonicalKey: map.valuesByCardID.keys.reduce(into: map.providerUpdatedAtByCardID) {
                if $0[$1] == nil { $0[$1] = recent }
            })
    }

    func fetchBulkPrices(
        tcgdexSetID: String,
        secondarySetID: String
    ) async throws -> PokemonBulkPriceMap {
        pairs.append("\(tcgdexSetID)|\(secondarySetID)")
        return map
    }

    func requestedSetIDs() -> [String] {
        pairs.map { $0.components(separatedBy: "|").first ?? $0 }
    }

    func requestedPairs() -> [String] {
        pairs
    }
}

private actor RecordingPokemonSecondarySetSource: PokemonSecondarySetSource {
    private let sets: [PokemonCatalogSecondarySet]
    private var requests = 0

    init(sets: [PokemonCatalogSecondarySet]) {
        self.sets = sets
    }

    func fetchSecondarySets() async throws -> [PokemonCatalogSecondarySet] {
        requests += 1
        return sets
    }

    func requestCount() -> Int {
        requests
    }
}

private final class PokemonBulkPriceURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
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

private enum TestError: Error { case failed }

private actor CountingChecklistStore: CatalogSetCompletionChecklistStore {
    private var entries: [PokemonChecklistSnapshotEntry]
    private var checklists: [String: [CatalogCardSummary]]
    private var checklistRequests = 0
    private var shouldPause = false
    private var paused: CheckedContinuation<Void, Never>?

    init(
        entries: [PokemonChecklistSnapshotEntry],
        checklists: [String: [CatalogCardSummary]]
    ) {
        self.entries = entries
        self.checklists = checklists
    }

    func mergedEntries() async -> [PokemonChecklistSnapshotEntry] {
        entries
    }

    func mergedChecklist(for setID: CatalogSetID) async -> [CatalogCardSummary]? {
        checklistRequests += 1
        if shouldPause {
            shouldPause = false
            await withCheckedContinuation { paused = $0 }
        }
        return checklists[setID.id]
    }

    func replace(entries: [PokemonChecklistSnapshotEntry], checklists: [String: [CatalogCardSummary]]) {
        self.entries = entries
        self.checklists = checklists
    }

    func pauseNextChecklist() { shouldPause = true }

    func resumeChecklist() {
        paused?.resume()
        paused = nil
    }

    func checklistRequestCount() -> Int {
        checklistRequests
    }
}

private actor RecordingJustTCGProviding: SealedBrowseProviding {
    private let productsByGame: [CardGame: [SealedProductSummary]]
    private var sealedSearches = 0
    private var searchedGames: [CardGame] = []
    private var searchedQueries: [String?] = []

    init(productsByGame: [CardGame: [SealedProductSummary]] = [:]) {
        self.productsByGame = productsByGame
    }

    func searchSealedProducts(
        game: CardGame,
        setID: String?,
        query: String?,
        offset: Int
    ) async throws -> MarketCatalogPage<SealedProductSummary> {
        sealedSearches += 1
        searchedGames.append(game)
        searchedQueries.append(query)
        let items = productsByGame[game] ?? []
        return MarketCatalogPage(
            items: items,
            total: items.count,
            offset: offset,
            limit: JustTCGQuota.maximumPageSize,
            hasMore: false
        )
    }

    func sealedSets(game: CardGame) async throws -> [SealedSetSummary] {
        throw TestError.failed
    }

    func sealedSearchCount() -> Int { sealedSearches }
    func sealedSearchGames() -> [CardGame] { searchedGames }
    func sealedSearchQueries() -> [String?] { searchedQueries }
}

/// Holds each provider independently and deliberately finishes even when its
/// caller was cancelled, like a local index or an already-completing request.
private actor HeldBrowseSearchProvider: BrowseCatalogProviding, SealedBrowseProviding {
    nonisolated let gameRegistry: CardGameRegistry
    private let hasNextPage: Bool
    private let returnsEmptyResults: Bool
    private let cardsPerPage: Int
    private struct Request {
        let query: String
        let game: CardGame
        let sealed: Bool
        let cursor: String?
        let setIDs: Set<CatalogSetID>
    }
    private var pending: [UUID: (Request, CheckedContinuation<Void, Never>)] = [:]
    private var cancellations: Set<UUID> = []
    private var failedGames: Set<CardGame> = []
    private(set) var requestCount = 0
    private(set) var requestedQueries: Set<String> = []
    private(set) var requestedCardSetIDs: [Set<CatalogSetID>] = []
    var cancellationCount: Int { cancellations.count }
    var pendingRequestDescriptions: [String] {
        pending.values.map { request, _ in
            "\(request.game.rawValue):\(request.sealed ? "sealed" : "card"):\(request.cursor ?? "first")"
        }.sorted()
    }

    init(gameRegistry: CardGameRegistry? = nil, hasNextPage: Bool = false,
         returnsEmptyResults: Bool = false, cardsPerPage: Int = 1) {
        self.gameRegistry = gameRegistry ?? CardGameRegistry(descriptors:
            ([.pokemon, .magic, .onePiece, .lorcana, .yuGiOh] as [CardGame]).enumerated().map {
                .init(game: $0.element, displayName: $0.element.label, sortOrder: $0.offset,
                      capabilities: [.browse, .sealed])
            })
        self.hasNextPage = hasNextPage
        self.returnsEmptyResults = returnsEmptyResults
        self.cardsPerPage = cardsPerPage
    }

    private func hold(query: String, game: CardGame, sealed: Bool, cursor: String?,
                      setIDs: Set<CatalogSetID> = []) async {
        let id = UUID()
        requestCount += 1
        requestedQueries.insert(query)
        await withTaskCancellationHandler {
            await withCheckedContinuation {
                pending[id] = (Request(query: query, game: game, sealed: sealed, cursor: cursor, setIDs: setIDs), $0)
            }
        } onCancel: {
            Task { await self.recordCancellation(id) }
        }
    }

    private func recordCancellation(_ id: UUID) { cancellations.insert(id) }
    func setFailedGames(_ games: Set<CardGame>) { failedGames = games }

    func finish(query: String, game: CardGame? = nil, cursor: String? = nil,
                setIDs: Set<CatalogSetID>? = nil) {
        for id in Array(pending.keys) {
            guard let (request, _) = pending[id], request.query == query, request.cursor == cursor,
                  game == nil || request.game == game,
                  setIDs == nil || request.setIDs == setIDs else { continue }
            pending.removeValue(forKey: id)?.1.resume()
        }
    }

    func searchCards(named query: String, game: CardGame, setIDs: Set<CatalogSetID>,
                     cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        requestedCardSetIDs.append(setIDs)
        await hold(query: query, game: game, sealed: false, cursor: cursor, setIDs: setIDs)
        if failedGames.contains(game) { throw TestError.failed }
        if returnsEmptyResults { return .init(items: [], nextCursor: nil) }
        let setID = setIDs.sorted { $0.id < $1.id }.first ?? .init(game: game, providerID: "search-regression")
        let items = (0..<cardsPerPage).map { index in
            CatalogCardSummary(game: game,
                providerID: "\(query)-\(cursor ?? "first")-\(setID.id)" + (cardsPerPage == 1 ? "" : "-\(index)"),
                setID: setID, setName: "Search Fixture", setCode: "TST", name: query,
                collectorNumber: String(index + 1), thumbnailURL: nil, imageURL: nil)
        }
        return .init(items: items,
            nextCursor: hasNextPage && cursor == nil ? "next" : nil)
    }

    func searchSealedProducts(game: CardGame, setID: String?, query: String?, offset: Int)
        async throws -> MarketCatalogPage<SealedProductSummary> {
        let query = query ?? ""
        await hold(query: query, game: game, sealed: true, cursor: offset == 0 ? nil : String(offset))
        if failedGames.contains(game) { throw TestError.failed }
        return .init(items: [.init(id: "\(query)-\(offset)", name: query, setName: "Search Fixture", variantID: nil,
            marketPriceUSD: nil, updatedAt: nil, imageURL: nil)], total: hasNextPage ? 2 : 1,
            offset: offset, limit: 1, hasMore: hasNextPage && offset == 0)
    }

    func sets(for game: CardGame) async throws -> [CatalogSet] { [] }
    func sealedSets(game: CardGame) async throws -> [SealedSetSummary] { [] }
    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [], nextCursor: nil)
    }
    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails { throw TestError.failed }
    nonisolated func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]> {
        AsyncStream { $0.finish() }
    }
}

private actor EmptyBrowseCatalog: BrowseCatalogProviding {
    nonisolated let gameRegistry: CardGameRegistry
    private var searches = 0
    private var searchResults: [CatalogCardSummary] = []
    private var directory: [CardGame: [CatalogSet]] = [:]
    private var failedGames: Set<CardGame> = []
    private var fetchCount = 0
    private var fetchCounts: [CardGame: Int] = [:]
    private let updates = AsyncStream<BrowseCatalogUpdate>.makeStream()
    private var delayedGame: CardGame?
    private var directoryGate: CheckedContinuation<Void, Never>?
    private var heldDirectory: [CatalogSet]?

    init(gameRegistry: CardGameRegistry = .standard) { self.gameRegistry = gameRegistry }

    func sets(for game: CardGame) async throws -> [CatalogSet] {
        fetchCount += 1
        fetchCounts[game, default: 0] += 1
        if delayedGame == game {
            delayedGame = nil
            let held = heldDirectory
            heldDirectory = nil
            await withCheckedContinuation { directoryGate = $0 }
            if let held { return held }
        }
        if failedGames.contains(game) { throw TestError.failed }
        return directory[game] ?? []
    }

    func setDirectory(_ sets: [CatalogSet], for game: CardGame) {
        directory[game] = sets
        failedGames.remove(game)
    }
    func failDirectory(for game: CardGame) { failedGames.insert(game) }
    func pauseDirectory(_ game: CardGame, returning directory: [CatalogSet]? = nil) {
        delayedGame = game
        heldDirectory = directory
    }
    func isDirectoryPaused() -> Bool { directoryGate != nil }
    func resumeDirectory() {
        delayedGame = nil
        directoryGate?.resume()
        directoryGate = nil
    }
    func directoryFetchCount() -> Int { fetchCount }
    func directoryFetchCount(for game: CardGame) -> Int { fetchCounts[game, default: 0] }
    func catalogUpdates() async -> AsyncStream<BrowseCatalogUpdate> { updates.stream }
    func publishUpdate(game: CardGame? = nil, revision: Int? = nil, providerSetID: String? = nil) {
        updates.continuation.yield(BrowseCatalogUpdate(game: game, revision: revision, providerSetID: providerSetID))
    }
    func setSearchResults(_ cards: [CatalogCardSummary]) { searchResults = cards }

    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        CatalogPage(items: [], nextCursor: nil)
    }

    func searchCards(
        named query: String,
        game: CardGame,
        setIDs: Set<CatalogSetID>,
        cursor: String?
    ) async throws -> CatalogPage<CatalogCardSummary> {
        searches += 1
        return CatalogPage(items: searchResults.filter { $0.game == game }, nextCursor: nil)
    }

    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails {
        throw TestError.failed
    }

    nonisolated func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]> {
        AsyncStream { continuation in continuation.finish() }
    }
    func prepareCatalog() async {}

    func searchCount() -> Int { searches }
}

@MainActor
final class BrowsePaginationRenderTests: XCTestCase {
    func testPriceFilterWithNoMatchingQuotesPausesAutomaticPagination() async throws {
        let set = fixtureSet("no-price-matches")
        let catalog = RenderPagingCatalog(sets: [set], cardsPerPage: 24, mockPrice: 10)
        let window = try host(CatalogGameCardsView(game: .magic, sets: [set], catalog: catalog,
            search: .constant("fixture"), filters: .init(price: .custom(min: 50, max: nil))))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(1, catalog: catalog)
        try await Task.sleep(for: .milliseconds(450))
        let requests = await catalog.requests
        XCTAssertEqual(requests, ["search:start"])
    }

    func testMissingSearchResultsRefreshAfterOwnershipChanges() async throws {
        let set = fixtureSet("ownership-change")
        let catalog = RenderPagingCatalog(sets: [set], pageCount: 1)
        let projection = CollectionProjectionStore()
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        await projection.rebuild(container: container)
        var batches: [[CatalogCardSummary]] = []
        let window = try host(CatalogGameCardsView(game: .magic, sets: [set], catalog: catalog,
            search: .constant("fixture"), filters: .init(ownership: .notOwned),
            onCardsLoaded: { batches.append($0) }).environmentObject(projection))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(1, catalog: catalog)
        let summary = try XCTUnwrap(batches.first?.first)
        let card = CollectedCard(collectionKey: "filter-owned-card", game: .magic,
            providerID: summary.providerID, name: summary.name, setName: summary.setName, setCode: summary.setCode,
            cardNumber: summary.collectorNumber, rarity: nil, imageURL: nil, thumbnailURL: nil,
            variant: .nonfoil, variantResolution: .userConfirmed)
        container.mainContext.insert(card)
        try container.mainContext.save()
        await projection.rebuild(container: container)
        XCTAssertTrue(projection.snapshot?.ownership.owns(summary) == true)
        try await waitForRequests(2, catalog: catalog)
        XCTAssertEqual(batches, [[summary], []])

        let previousOwnership = projection.cardOwnershipRevision
        let previousProjection = projection.revision
        let price = PriceRecord(key: card.priceKey, game: .magic, printingID: card.providerID, variantID: card.variantID)
        XCTAssertTrue(price.applyImported(amount: 2.5, sourceUpdatedAt: nil))
        container.mainContext.insert(price)
        try container.mainContext.save()
        await projection.rebuild(container: container)
        XCTAssertGreaterThan(projection.revision, previousProjection)
        XCTAssertEqual(projection.cardOwnershipRevision, previousOwnership)
        try await waitForRequests(2, catalog: catalog)
    }

    func testEmptyGameSearchFindsCardsAfterAnEligibleSetPublishes() async throws {
        let set = fixtureSet("new-search-match")
        let catalog = RenderPagingCatalog(sets: [set], pageCount: 1, startsWithEmptySearch: true)
        var batches: [[CatalogCardSummary]] = []
        let window = try host(CatalogGameCardsView(game: .magic, sets: [set], catalog: catalog,
            search: .constant("fixture"), onCardsLoaded: { batches.append($0) }))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(1, catalog: catalog)
        XCTAssertEqual(batches, [[]])
        await catalog.enableSearchResults(in: set)
        try await waitForRequests(2, catalog: catalog)
        XCTAssertEqual(batches.last?.map(\.name), ["Fixture 0"])
    }

    func testTopLevelBrowseEmptySearchCanBeClearedAndRetyped() async throws {
        let registry = CardGameRegistry(descriptors: [
            .init(game: .magic, displayName: "Magic", sortOrder: 0, capabilities: [.browse])
        ])
        let provider = HeldBrowseSearchProvider(gameRegistry: registry, returnsEmptyResults: true)
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let window = try host(BrowseView(catalog: provider).modelContainer(container), height: 800)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(100))
        let field = try XCTUnwrap(findTextField(in: window))
        XCTAssertTrue(field.becomeFirstResponder())
        for text in ["c", "ch"] {
            field.text = text
            field.sendActions(for: .editingChanged)
            try await Task.sleep(for: .milliseconds(30))
        }
        for _ in 0..<100 {
            if await provider.requestCount == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        await provider.finish(query: "ch")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(field.text, "ch")
        XCTAssertTrue(field.isFirstResponder, "Empty results must preserve keyboard focus")
        field.text = ""
        field.sendActions(for: .editingChanged)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(field.text, "")
        field.text = "pi"
        field.sendActions(for: .editingChanged)
        for _ in 0..<100 {
            if await provider.requestCount == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let requests = await provider.requestCount
        await provider.finish(query: "pi")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(field.text, "pi")
        XCTAssertTrue(field.isFirstResponder)
    }

    func testTopLevelBrowsePaginationKeepsSlowLaneAliveWhenFastLaneFinishes() async throws {
        let registry = CardGameRegistry(descriptors: [
            .init(game: .magic, displayName: "Magic", sortOrder: 0, capabilities: [.browse]),
            .init(game: .pokemon, displayName: "Pokémon", sortOrder: 1, capabilities: [.browse])
        ])
        let provider = HeldBrowseSearchProvider(gameRegistry: registry, hasNextPage: true)
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let window = try host(BrowseView(catalog: provider).modelContainer(container), height: 2400)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(100))
        let field = try XCTUnwrap(findTextField(in: window))
        field.text = "pi"
        field.sendActions(for: .editingChanged)
        for _ in 0..<100 {
            if await provider.requestCount == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        await provider.finish(query: "pi")
        for _ in 0..<100 {
            if await provider.requestCount == 4 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let requests = await provider.requestCount
        XCTAssertEqual(requests, 4, "Both games should have a next-page request in flight")
        await provider.finish(query: "pi", game: .magic, cursor: "next")
        try await Task.sleep(for: .milliseconds(250))
        let cancellations = await provider.cancellationCount
        await provider.finish(query: "pi", game: .pokemon, cursor: "next")
        XCTAssertEqual(cancellations, 0, "Publishing one page must not cancel another game's unfinished page")
    }

    func testTopLevelBrowsePaginationStartsLateLaneWhileAnotherPageIsHeld() async throws {
        for firstGame in [CardGame.magic, .pokemon] {
            let lateGame: CardGame = firstGame == .magic ? .pokemon : .magic
            let registry = CardGameRegistry(descriptors: [
                .init(game: .magic, displayName: "Magic", sortOrder: 0, capabilities: [.browse]),
                .init(game: .pokemon, displayName: "Pokémon", sortOrder: 1, capabilities: [.browse])
            ])
            let provider = HeldBrowseSearchProvider(gameRegistry: registry, hasNextPage: true)
            let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let window = try host(BrowseView(catalog: provider).modelContainer(container), height: 2400)
            defer { window.isHidden = true; window.rootViewController = nil }
            try await Task.sleep(for: .milliseconds(100))
            let field = try XCTUnwrap(findTextField(in: window))
            field.text = "pi"
            field.sendActions(for: .editingChanged)
            for _ in 0..<100 {
                if await provider.requestCount == 2 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let initialRequests = await provider.requestCount
            XCTAssertEqual(initialRequests, 2)

            // Start pagination before the other initial response is released.
            // The held next page must not block the newly ready lane.
            await provider.finish(query: "pi", game: firstGame)
            for _ in 0..<100 {
                if await provider.requestCount == 3 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let firstPageRequests = await provider.requestCount
            XCTAssertEqual(firstPageRequests, 3)
            await provider.finish(query: "pi", game: lateGame)
            for _ in 0..<100 {
                if await provider.requestCount == 4 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let requests = await provider.requestCount
            let pending = await provider.pendingRequestDescriptions
            XCTAssertEqual(requests, 4, "A late initial response must start its next page independently")
            XCTAssertEqual(pending, ["magic:card:next", "pokemon:card:next"])

            await provider.finish(query: "pi", game: firstGame, cursor: "next")
            try await Task.sleep(for: .milliseconds(250))
            let cancellations = await provider.cancellationCount
            let remaining = await provider.pendingRequestDescriptions
            await provider.finish(query: "pi", game: lateGame, cursor: "next")
            XCTAssertEqual(cancellations, 0, "Publishing the fast page must preserve the late lane's task")
            XCTAssertEqual(remaining, ["\(lateGame.rawValue):card:next"])
        }
    }

    func testTopLevelBrowsePaginationCancelsOnDepartureAndIgnoresLatePages() async throws {
        let registry = CardGameRegistry(descriptors: [
            .init(game: .magic, displayName: "Magic", sortOrder: 0, capabilities: [.browse]),
            .init(game: .pokemon, displayName: "Pokémon", sortOrder: 1, capabilities: [.browse])
        ])
        let provider = HeldBrowseSearchProvider(gameRegistry: registry, hasNextPage: true)
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let window = try host(BrowseView(catalog: provider).modelContainer(container), height: 2400)
        let controller = try XCTUnwrap(window.rootViewController)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(100))
        let field = try XCTUnwrap(findTextField(in: window))
        field.text = "pi"
        field.sendActions(for: .editingChanged)
        for _ in 0..<100 {
            if await provider.requestCount == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        await provider.finish(query: "pi")
        for _ in 0..<100 {
            if await provider.requestCount == 4 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let started = await provider.requestCount
        XCTAssertEqual(started, 4)

        window.isHidden = true
        window.rootViewController = nil
        for _ in 0..<100 {
            if await provider.cancellationCount == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let cancelled = await provider.cancellationCount
        XCTAssertEqual(cancelled, 2, "Leaving Browse must cancel every unfinished page")
        await provider.finish(query: "pi", cursor: "next")
        try await Task.sleep(for: .milliseconds(100))

        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        for _ in 0..<100 {
            if await provider.requestCount == 6 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let resumed = await provider.requestCount
        let pending = await provider.pendingRequestDescriptions
        await provider.finish(query: "pi", cursor: "next")
        XCTAssertEqual(resumed, 6, "Cancelled late pages must not consume the retained cursors")
        XCTAssertEqual(pending, ["magic:card:next", "pokemon:card:next"])
    }

    func testTopLevelBrowsePaginationResumesAfterFooterReappears() async throws {
        let registry = CardGameRegistry(descriptors: [
            .init(game: .magic, displayName: "Magic", sortOrder: 0, capabilities: [.browse])
        ])
        let provider = HeldBrowseSearchProvider(gameRegistry: registry, hasNextPage: true, cardsPerPage: 40)
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let window = try host(BrowseView(catalog: provider).modelContainer(container), height: 800)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(100))
        let field = try XCTUnwrap(findTextField(in: window))
        field.text = "pi"
        field.sendActions(for: .editingChanged)
        for _ in 0..<100 {
            if await provider.requestCount == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        await provider.finish(query: "pi")
        let scroll = try XCTUnwrap(findScrollView(in: window))
        for _ in 0..<100 {
            if scroll.contentSize.height > scroll.bounds.height * 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height * 2)
        for _ in 0..<100 {
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: false)
            if await provider.requestCount == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let started = await provider.requestCount
        XCTAssertEqual(started, 2)

        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        for _ in 0..<100 {
            if await provider.cancellationCount == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let cancelled = await provider.cancellationCount
        XCTAssertEqual(cancelled, 1)
        // Recreate the visible footer while its cancelled provider is still held.
        for _ in 0..<10 {
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: false)
            try await Task.sleep(for: .milliseconds(20))
        }
        await provider.finish(query: "pi", cursor: "next")
        for _ in 0..<100 {
            if await provider.requestCount == 3 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let resumed = await provider.requestCount
        let pending = await provider.pendingRequestDescriptions
        await provider.finish(query: "pi", cursor: "next")
        XCTAssertEqual(resumed, 3, "A visible footer must resume after the cancelled request settles")
        XCTAssertEqual(pending, ["magic:card:next"])
    }

    func testTopLevelBrowseTypingAndClosingCancelsSearch() async throws {
        let registry = CardGameRegistry(descriptors: [
            .init(game: .magic, displayName: "Magic", sortOrder: 0, capabilities: [.browse])
        ])
        let provider = HeldBrowseSearchProvider(gameRegistry: registry)
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let window = try host(BrowseView(catalog: provider).modelContainer(container), height: 800)
        defer { window.isHidden = true; window.rootViewController = nil }
        for _ in 0..<100 {
            if findTextField(in: window) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let field = try XCTUnwrap(findTextField(in: window))
        for text in ["p", "pi"] {
            field.text = text
            field.sendActions(for: .editingChanged)
            try await Task.sleep(for: .milliseconds(30))
        }
        for _ in 0..<100 {
            if await provider.requestCount == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let requests = await provider.requestCount
        XCTAssertEqual(requests, 1, "The real Browse field must start the search after the second letter")
        window.isHidden = true
        window.rootViewController = nil
        for _ in 0..<50 {
            if await provider.cancellationCount == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let cancellations = await provider.cancellationCount
        await provider.finish(query: "pi")
        XCTAssertEqual(cancellations, 1, "Leaving Browse must cancel its in-flight catalog search")
    }

    func testSetNavigationFromInitiallyInactivePhoneTabPreservesSafeArea() async throws {
        let set = fixtureSet("first")
        let catalog = RenderPagingCatalog(sets: [set], cardsPerPage: 40, pageCount: 1)
        let state = CatalogNavigationRenderState()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        window.frame = UIScreen.main.bounds
        window.rootViewController = UIHostingController(rootView:
            CatalogNavigationRenderHarness(state: state, set: set, catalog: catalog)
                .environment(\.horizontalSizeClass, .compact)
                .environmentObject(CollectionProjectionStore())
                .environmentObject(CatalogSetCompletionStore())
        )
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(150))
        state.tab = 1
        try await Task.sleep(for: .milliseconds(250))
        state.path = [1]
        try await Task.sleep(for: .milliseconds(250))
        state.path = [1, 2]
        try await waitForRequests(1, catalog: catalog)
        try await Task.sleep(for: .milliseconds(350))

        let search = try XCTUnwrap(findTextField(in: window))
        let searchFrame = search.convert(search.bounds, to: window)
        XCTAssertGreaterThanOrEqual(searchFrame.minY, window.safeAreaInsets.top + 44,
                                    "Search must be below both the status bar and navigation bar after switching tabs")
        let scroll = try XCTUnwrap(findScrollView(in: window))
        XCTAssertGreaterThanOrEqual(scroll.convert(CGPoint.zero, to: window).y, searchFrame.maxY)

        state.path = [1]
        try await Task.sleep(for: .milliseconds(350))
        state.path = [1, 2]
        try await waitForRequests(2, catalog: catalog)
        let reopenedSearch = try XCTUnwrap(findTextField(in: window))
        XCTAssertGreaterThanOrEqual(reopenedSearch.convert(reopenedSearch.bounds, to: window).minY,
                                    window.safeAreaInsets.top + 44)
    }

    func testSetViewRendersVisibleHeaderFullWidthArtworkAndCompactFinishRows() async throws {
        let set = CatalogSet(
            catalogID: .init(game: .magic, providerID: "hoc"),
            name: "The Hobbit Eternal",
            code: "HOC",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 158,
            releaseDate: nil,
            sortRank: 0
        )
        let ringSurge = CatalogCardSummary(
            game: .magic,
            providerID: "hoc-84",
            setID: set.catalogID,
            setName: set.name,
            setCode: set.code,
            name: "The One Ring",
            collectorNumber: "84",
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: nil,
            magicTreatmentIDsRaw: ["surgefoil"],
            magicFinishIDs: ["foil"]
        )
        let ringRegular = CatalogCardSummary(
            game: .magic,
            providerID: "hoc-44",
            setID: set.catalogID,
            setName: set.name,
            setCode: set.code,
            name: "The One Ring",
            collectorNumber: "44",
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: nil,
            magicFinishIDs: ["foil", "nonfoil"]
        )
        let cards = [ringSurge, ringRegular]
        let surgeSlot = try XCTUnwrap(CatalogBrowseFilters.explicitFinishes(of: ringSurge).first)
        let foilSlot = try XCTUnwrap(CatalogBrowseFilters.explicitFinishes(of: ringRegular).first { $0.masterSetVariant == .foil })
        let nonfoilSlot = try XCTUnwrap(CatalogBrowseFilters.explicitFinishes(of: ringRegular).first { $0.masterSetVariant == .nonfoil })
        let customPrices: [String: Double] = [
            surgeSlot.id: 381.83,
            foilSlot.id: 156.43,
            nonfoilSlot.id: 137.92
        ]
        let catalog = RenderPagingCatalog(
            sets: [set],
            cardsPerPage: cards.count,
            pageCount: 1,
            customCards: cards,
            customPrices: customPrices
        )

        let state = CatalogNavigationRenderState()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.overrideUserInterfaceStyle = .dark
        let controller = UIHostingController(rootView:
            CatalogNavigationRenderHarness(state: state, set: set, catalog: catalog)
                .environment(\.horizontalSizeClass, .compact)
                .environmentObject(CollectionProjectionStore())
                .environmentObject(CatalogSetCompletionStore())
        )
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        try await Task.sleep(for: .milliseconds(150))
        state.tab = 1
        try await Task.sleep(for: .milliseconds(250))
        state.path = [1]
        try await Task.sleep(for: .milliseconds(250))
        state.path = [1, 2]
        try await waitForRequests(1, catalog: catalog)

        var renderedImage: UIImage?
        var observations: [VNRecognizedTextObservation] = []
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(60))
            controller.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            renderedImage = image
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
            let results = request.results ?? []
            let joined = results.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            if joined.localizedCaseInsensitiveContains("The Hobbit Eternal"),
               joined.localizedCaseInsensitiveContains("Surge Foil"),
               joined.localizedCaseInsensitiveContains("156.43"),
               joined.localizedCaseInsensitiveContains("137.92") {
                observations = results
                break
            }
        }

        let image = try XCTUnwrap(renderedImage)
        if let snapshotPath = ProcessInfo.processInfo.environment["SET_VIEW_SNAPSHOT_PATH"],
           !snapshotPath.isEmpty,
           let data = image.pngData() {
            try data.write(to: URL(fileURLWithPath: snapshotPath))
        }

        func uiRect(for observation: VNRecognizedTextObservation) -> CGRect {
            let box = observation.boundingBox
            return CGRect(
                x: box.minX * window.bounds.width,
                y: (1 - box.maxY) * window.bounds.height,
                width: box.width * window.bounds.width,
                height: box.height * window.bounds.height
            )
        }

        func firstRect(containing query: String) -> CGRect? {
            observations.first {
                ($0.topCandidates(1).first?.string ?? "").localizedCaseInsensitiveContains(query)
            }.map(uiRect)
        }

        let search = try XCTUnwrap(findTextField(in: window))
        let searchFrame = search.convert(search.bounds, to: window)
        let titleRect = try XCTUnwrap(firstRect(containing: "The Hobbit Eternal"), "Set title must be visibly rendered")
        XCTAssertGreaterThanOrEqual(titleRect.minY, window.safeAreaInsets.top)
        XCTAssertLessThanOrEqual(titleRect.maxY, searchFrame.minY)

        let surgeRect = try XCTUnwrap(firstRect(containing: "Surge Foil"))
        let surgePriceRect = try XCTUnwrap(firstRect(containing: "381.83"))
        XCTAssertLessThan(abs(surgeRect.midY - surgePriceRect.midY), 10, "Surge Foil label and price must share one line")

        let foilPriceRect = try XCTUnwrap(firstRect(containing: "156.43"))
        let nonfoilPriceRect = try XCTUnwrap(firstRect(containing: "137.92"))
        let rowPitch = nonfoilPriceRect.midY - foilPriceRect.midY
        XCTAssertGreaterThan(rowPitch, 18)
        XCTAssertLessThan(rowPitch, 48, "Finish rows must remain compact, got vertical pitch \(rowPitch)")

        let cardTitleRects = observations.filter {
            ($0.topCandidates(1).first?.string ?? "").localizedCaseInsensitiveContains("The One Ring")
        }.map(uiRect)
        XCTAssertEqual(cardTitleRects.count, 2)
        // Below the Set Progress card, the card title must sit ~245pt below artwork top (not crushed to ~144pt).
        let scroll = try XCTUnwrap(findScrollView(in: window))
        XCTAssertGreaterThanOrEqual(scroll.convert(CGPoint.zero, to: window).y, searchFrame.maxY)
        for rect in cardTitleRects {
            XCTAssertGreaterThan(rect.minY - searchFrame.maxY, 260, "Tile artwork should fill tile width at 0.727 aspect ratio, title at \(rect)")
        }
    }

    func testGamePaginationWaitsUntilFooterIsScrolledIntoView() async throws {
        let set = fixtureSet("first")
        let catalog = RenderPagingCatalog(sets: [set], cardsPerPage: 40, heldSearchCursor: "1")
        defer { Task { await catalog.releaseFirstPage() } }
        var scrollProxy: ScrollViewProxy?
        let window = try host(CatalogGameCardsView(
            game: .magic, sets: [set], catalog: catalog, search: .constant("fixture")
        ), height: 800, onScrollReady: { scrollProxy = $0 })
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(1, catalog: catalog)
        try await Task.sleep(for: .milliseconds(250))
        let initial = await catalog.requests
        XCTAssertEqual(initial, ["search:start"])
        let scroll = try XCTUnwrap(findScrollView(in: window))
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        let proxy = try XCTUnwrap(scrollProxy)
        for count in 2...3 {
            // A lazy grid revises its estimated content height as rows render.
            for _ in 0..<60 {
                if await catalog.requests.count >= count { break }
                proxy.scrollTo("catalog-pagination-footer", anchor: .bottom)
                try await Task.sleep(for: .milliseconds(30))
            }
            try await waitForRequests(count, catalog: catalog)
            if count == 2 {
                // Hide the footer while page two is still in flight. Returning
                // to it should request page three, never page two again.
                scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
                try await Task.sleep(for: .milliseconds(150))
                await catalog.releaseFirstPage()
            }
        }
        let requests = await catalog.requests
        XCTAssertEqual(requests, ["search:start", "search:1", "search:2"])
    }

    func testGameSearchFooterLoadsThreePages() async throws {
        let catalog = RenderPagingCatalog(sets: [fixtureSet("first")])
        let window = try host(CatalogGameCardsView(
            game: .magic, sets: [], catalog: catalog, search: .constant("fixture")
        ))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(3, catalog: catalog)
        let requests = await catalog.requests
        XCTAssertEqual(requests, ["search:start", "search:1", "search:2"])
    }

    func testIllustratorFilterCanStartBrowseWithoutTypingASearch() async throws {
        let set = fixtureSet("illustrator")
        let catalog = RenderPagingCatalog(sets: [set], pageCount: 1)
        let window = try host(CatalogGameCardsView(game: .magic, sets: [set], catalog: catalog,
            search: .constant(""), filters: .init(illustrator: "Mark Poole")))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(1, catalog: catalog)
        let query = await catalog.lastSearchQuery
        XCTAssertEqual(query, "Mark Poole")
    }

    func testReplacingScrolledPokemonSearchReturnsToFirstIllustratorResults() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let browse = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: FakePokemonBrowseTransport(),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main))
        let sets = try await browse.sets(for: .pokemon).filter { $0.providerID == "neo2" }
        let page = try await browse.searchCards(named: "yuka morii", game: .pokemon,
            setIDs: Set(sets.map(\.catalogID)), cursor: nil)
        XCTAssertEqual(page.items.count, 8)
        let visibleCards = CatalogCardDisplayGrouping.groups(for: page.items, groupPokemonPrintRuns: true)
        XCTAssertEqual(Set(visibleCards.map { $0.preferredSummary.name }), ["Corsola", "Caterpie", "Kabuto", "Omanyte"])
        XCTAssertEqual(visibleCards.count, 4)
        XCTAssertTrue(visibleCards.allSatisfy { Set($0.summaries.compactMap(\.pokemonPrintRun)) == [.firstEdition, .unlimited] })

        let initialSet = try XCTUnwrap(sets.first)
        let initial = (1...40).map { number in
            CatalogCardSummary(game: .pokemon, providerID: "initial-\(number)", setID: initialSet.catalogID,
                setName: initialSet.name, setCode: "N2", name: "Previous result", collectorNumber: String(number),
                thumbnailURL: nil, imageURL: nil, masterSetVariant: .normal)
        }
        let catalog = RenderPagingCatalog(sets: sets, pageCount: 1, mockPrice: 2.50,
            searchFixtures: ["previous": [initial], "yuka morii": [page.items]])
        let state = CatalogIllustratorSearchRenderState()
        let window = try host(CatalogIllustratorSearchRenderHarness(state: state, sets: sets, catalog: catalog),
            height: 760, width: 402)
        window.overrideUserInterfaceStyle = .dark
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(1, catalog: catalog)
        let scroll = try XCTUnwrap(findScrollView(in: window))
        for _ in 0..<80 where scroll.contentSize.height < 2_000 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertGreaterThan(scroll.contentSize.height, 2_000)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: 1_800), animated: false)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertGreaterThan(scroll.contentOffset.y, 1_000)

        state.query = "yuka morii"
        try await waitForRequests(2, catalog: catalog)
        for _ in 0..<80 where scroll.contentSize.height > 1_500 || scroll.contentSize.height < 500 {
            try await Task.sleep(for: .milliseconds(25))
        }
        // The grid has 12 points of leading padding. SwiftUI may align either
        // that padding or the first tile with the top of the visible results.
        XCTAssertLessThanOrEqual(scroll.contentOffset.y + scroll.adjustedContentInset.top, 13,
                                 "The first row should be fully visible without scrolling")
        XCTAssertGreaterThan(scroll.contentSize.height, 500, "The result grid should be visible after the query changes")
        XCTAssertLessThan(scroll.contentSize.height, 1_500)

        try await Task.sleep(for: .milliseconds(750))
        let screenshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: screenshot)
        attachment.name = "Yuka Morii Browse results after scroll reset"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testOldestSearchSortLoadsBeyondTheFirstPageBeforeShowingResults() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let browse = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("cache")),
            pokemonTransport: FakePokemonBrowseTransport(),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main))
        let sets = try await browse.sets(for: .pokemon)
        let first = try await browse.searchCards(named: "yuka", game: .pokemon, setIDs: [], cursor: nil)
        let cardsBySet = Dictionary(grouping: first.items, by: \.setID)
        let cardCount = cardsBySet.values.reduce(0) { $0 + Set($1.map(\.providerID)).count }
        XCTAssertEqual(cardCount, 60)
        XCTAssertEqual(first.nextCursor, "60")
        XCTAssertFalse(first.items.contains { $0.providerID == "neo2-37" })
        let neoDiscovery = Set(sets.lazy.filter { $0.providerID == "neo2" }.map(\.catalogID))
        let old = try await browse.searchCards(named: "yuka", game: .pokemon, setIDs: neoDiscovery, cursor: nil)
        XCTAssertTrue(old.items.contains { $0.providerID == "neo2-37" })

        let catalog = RenderPagingCatalog(sets: sets, mockPrice: 2.50,
            searchFixtures: ["yuka": [first.items, old.items]], heldSearchCursor: "1")
        let state = CatalogIllustratorSearchRenderState()
        state.query = "yuka"
        state.sort = .recommended
        let window = try host(CatalogIllustratorSearchRenderHarness(state: state, sets: sets, catalog: catalog),
            height: 760, width: 402)
        window.overrideUserInterfaceStyle = .dark
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(1, catalog: catalog)
        let scroll = try XCTUnwrap(findScrollView(in: window))
        for _ in 0..<60 where scroll.contentSize.height < 2_000 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertGreaterThan(scroll.contentSize.height, 2_000)

        state.sort = .releaseAscending
        try await waitForRequests(2, catalog: catalog)
        defer { Task { await catalog.releaseFirstPage() } }
        var sorting = try renderedText(in: window)
        for _ in 0..<20 where !sorting.text.localizedCaseInsensitiveContains("Sorting all matches") {
            try await Task.sleep(for: .milliseconds(50))
            sorting = try renderedText(in: window)
        }
        XCTAssertTrue(sorting.text.localizedCaseInsensitiveContains("Sorting all matches"), sorting.text)
        XCTAssertFalse(sorting.text.localizedCaseInsensitiveContains("loaded matches"))
        XCTAssertLessThan(scroll.contentSize.height, 500, "The first page must not look like a complete sort")

        await catalog.releaseFirstPage()
        var result = sorting
        for _ in 0..<35 {
            try await Task.sleep(for: .milliseconds(60))
            result = try renderedText(in: window)
            if result.text.localizedCaseInsensitiveContains("Corsola"),
               result.text.localizedCaseInsensitiveContains("Caterpie") { break }
        }
        XCTAssertTrue(result.text.localizedCaseInsensitiveContains("Corsola"), result.text)
        XCTAssertTrue(result.text.localizedCaseInsensitiveContains("Caterpie"), result.text)
        XCTAssertFalse(result.text.localizedCaseInsensitiveContains("Sort All Results"))
        XCTAssertFalse(result.text.localizedCaseInsensitiveContains("Sorting all matches"))
        let requests = await catalog.requests
        XCTAssertEqual(requests, ["search:start", "search:1"])
        try await Task.sleep(for: .milliseconds(500))
        let final = try renderedText(in: window)
        let attachment = XCTAttachment(image: final.image)
        attachment.name = "Oldest Yuka Morii matches after automatic sort"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func renderedText(in window: UIWindow) throws -> (image: UIImage, text: String) {
        window.rootViewController?.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([request])
        let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
        return (image, text)
    }

    func testSetFooterLoadsThreePages() async throws {
        let set = fixtureSet("first")
        let catalog = RenderPagingCatalog(sets: [set])
        let window = try host(CatalogSetCardsView(set: set, catalog: catalog))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(3, catalog: catalog)
        let requests = await catalog.requests
        XCTAssertEqual(requests, ["first:start", "first:1", "first:2"])
    }

    func testSetLoadingKeepsScrollOriginBelowSearchAndReturnsToTop() async throws {
        let set = fixtureSet("first")
        let catalog = RenderPagingCatalog(
            sets: [set], holdsFirstPage: true, cardsPerPage: 40, pageCount: 1
        )
        let window = try host(CatalogSetCardsView(set: set, catalog: catalog), height: 800)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(1, catalog: catalog)
        await catalog.releaseFirstPage()
        for _ in 0..<100 {
            if let scroll = findScrollView(in: window),
               scroll.contentSize.height > scroll.bounds.height { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(150))
        let scroll = try XCTUnwrap(findScrollView(in: window))
        let search = try XCTUnwrap(findTextField(in: window))
        let searchFrame = search.convert(search.bounds, to: window)
        let contentTop = scroll.convert(
            CGPoint(x: 0, y: 0), to: window
        ).y
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        XCTAssertEqual(scroll.contentOffset.y, -scroll.adjustedContentInset.top, accuracy: 1)
        XCTAssertGreaterThanOrEqual(contentTop, searchFrame.maxY,
                                    "The first content must be below the search field without pulling down")

        scroll.setContentOffset(CGPoint(x: 0, y: 400), animated: false)
        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        try await Task.sleep(for: .milliseconds(150))
        let returnedSearchFrame = search.convert(search.bounds, to: window)
        XCTAssertEqual(scroll.contentOffset.y, -scroll.adjustedContentInset.top, accuracy: 1)
        XCTAssertGreaterThanOrEqual(
            scroll.convert(CGPoint.zero, to: window).y,
            returnedSearchFrame.maxY
        )
    }

    func testSetSearchKeepsInputWidthAndEndsFocusBeforeBackgroundSnapshot() async throws {
        let set = fixtureSet("first")
        let catalog = RenderPagingCatalog(sets: [set], pageCount: 1)
        let window = try host(CatalogSetCardsView(set: set, catalog: catalog), height: 800)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(1, catalog: catalog)
        let search = try XCTUnwrap(findTextField(in: window))
        XCTAssertTrue(search.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(150))
        let emptyWidth = search.bounds.width
        search.insertText("fixture")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(search.text, "fixture")
        XCTAssertEqual(search.bounds.width, emptyWidth, accuracy: 1,
                       "Showing the clear control must not resize the native input")
        XCTAssertTrue(search.isFirstResponder)

        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        for _ in 0..<30 where search.isFirstResponder {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(search.isFirstResponder,
                       "End search focus before UIKit starts background snapshot layout")
        XCTAssertEqual(search.text, "fixture", "Backgrounding must preserve the query")
    }

    func testSetPricesCancelAfterShowingCachedPricesAndResumeOnReturn() async throws {
        let set = fixtureSet("first")
        let catalog = RenderPagingCatalog(sets: [set], pageCount: 1, holdsPrices: true)
        let window = try host(CatalogSetCardsView(set: set, catalog: catalog))
        let controller = try XCTUnwrap(window.rootViewController)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForPriceRequests(started: 1, cancelled: 0, catalog: catalog)

        window.isHidden = true
        window.rootViewController = nil
        try await waitForPriceRequests(started: 1, cancelled: 1, catalog: catalog)

        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        try await waitForPriceRequests(started: 2, cancelled: 1, catalog: catalog)
    }

    private func waitForPriceRequests(started: Int, cancelled: Int, catalog: RenderPagingCatalog) async throws {
        for _ in 0..<100 {
            if await catalog.priceCounts() == [started, cancelled] { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        let counts = await catalog.priceCounts()
        XCTAssertEqual(counts, [started, cancelled])
    }

    func testGameCatalogUpdateDiscardsDelayedOldResponseAndCursor() async throws {
        let oldSet = fixtureSet("withdrawn")
        let replacement = fixtureSet("replacement")
        let catalog = RenderPagingCatalog(sets: [oldSet], holdsFirstPage: true)
        var receivedSetIDs: [CatalogSetID] = []
        let window = try host(CatalogGameCardsView(
            game: .magic, sets: [oldSet], catalog: catalog, search: .constant("fixture"),
            onCardsLoaded: { receivedSetIDs += $0.map(\.setID) }
        ))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(1, catalog: catalog)
        await catalog.publish(sets: [replacement])
        try await waitForRequests(4, catalog: catalog)
        await catalog.releaseFirstPage()
        try await Task.sleep(for: .milliseconds(150))
        let requests = await catalog.requests
        XCTAssertEqual(requests, ["search:start", "search:start", "search:1", "search:2"])
        XCTAssertEqual(receivedSetIDs, Array(repeating: replacement.catalogID, count: 3))
    }

    func testActiveGameSearchRestartsOnCatalogUpdate() async throws {
        let catalog = RenderPagingCatalog(sets: [fixtureSet("old")])
        let window = try host(CatalogGameCardsView(
            game: .magic, sets: [], catalog: catalog, search: .constant("fixture")
        ))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(3, catalog: catalog)
        await catalog.publish(sets: [fixtureSet("new")])
        try await waitForRequests(6, catalog: catalog)
        let requests = await catalog.requests
        XCTAssertEqual(requests, ["search:start", "search:1", "search:2", "search:start", "search:1", "search:2"])
    }

    func testGameSearchKeepsPagesWhenAnotherSetPublishes() async throws {
        let matching = fixtureSet("matching")
        let later = fixtureSet("later")
        let directory = [matching, later]
        let catalog = RenderPagingCatalog(sets: directory)
        let window = try host(CatalogGameCardsView(
            game: .magic, sets: directory, catalog: catalog, search: .constant("fixture")
        ))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(3, catalog: catalog)
        await catalog.publish(sets: directory, providerSetID: later.providerID)
        for _ in 0..<30 {
            if await catalog.directoryRequests > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let directoryRequests = await catalog.directoryRequests
        XCTAssertEqual(directoryRequests, 1)
        try await Task.sleep(for: .milliseconds(480))
        let preserved = await catalog.requests
        XCTAssertEqual(preserved, ["search:start", "search:1", "search:2"])

        await catalog.publish(sets: directory, providerSetID: matching.providerID)
        try await waitForRequests(6, catalog: catalog)
        let refreshed = await catalog.requests
        XCTAssertEqual(refreshed, preserved + preserved)
    }

    func testFilteredSearchIgnoresPublicationsOutsideItsSelectedSets() async throws {
        let selected = fixtureSet("selected"), unrelated = fixtureSet("other")
        let directory = [selected, unrelated]
        let catalog = RenderPagingCatalog(sets: directory, pageCount: 1)
        let window = try host(CatalogGameCardsView(game: .magic, sets: directory, catalog: catalog,
            search: .constant("fixture"), filters: .init(setIDs: [selected.catalogID])))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitForRequests(1, catalog: catalog)
        try await Task.sleep(for: .milliseconds(100))
        await catalog.publish(sets: directory, providerSetID: unrelated.providerID)
        try await Task.sleep(for: .milliseconds(250))
        let preserved = await catalog.requests
        XCTAssertEqual(preserved, ["search:start"])
        await catalog.publish(sets: directory, providerSetID: selected.providerID)
        try await waitForRequests(2, catalog: catalog)
        let reloaded = await catalog.requests
        XCTAssertEqual(reloaded, ["search:start", "search:start"])
    }

    private func fixtureSet(_ id: String, rank: Int = 0) -> CatalogSet {
        CatalogSet(catalogID: .init(game: .magic, providerID: id), name: id, code: id,
                   logoURL: nil, symbolURL: nil, cardCount: 3, releaseDate: nil, sortRank: rank)
    }

    private func findScrollView(in view: UIView) -> UIScrollView? {
        var candidates = view.subviews.compactMap { self.findScrollView(in: $0) }
        if let scroll = view as? UIScrollView { candidates.append(scroll) }
        return candidates.max { $0.contentSize.height < $1.contentSize.height }
    }

    private func findTextField(in view: UIView) -> UITextField? {
        if let field = view as? UITextField { return field }
        return view.subviews.lazy.compactMap { self.findTextField(in: $0) }.first
    }

    private func host<V: View>(_ view: V, height: CGFloat = 2400, width: CGFloat = 600,
                               onScrollReady: @escaping (ScrollViewProxy) -> Void = { _ in }) throws -> UIWindow {
        // Keep every small fixture page within the viewport: the footer must
        // continue while visible, without needing to recreate the screen.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let controller = UIHostingController(rootView: NavigationStack {
            ScrollViewReader { proxy in
                view.environmentObject(CollectionProjectionStore())
                    .environmentObject(CatalogSetCompletionStore())
                    .onAppear { onScrollReady(proxy) }
            }
        })
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        return window
    }

    private func waitForRequests(_ count: Int, catalog: RenderPagingCatalog) async throws {
        for _ in 0..<100 {
            if await catalog.requests.count >= count { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        // Also detect duplicate/eager requests after the final cursor.
        try await Task.sleep(for: .milliseconds(100))
        let actual = await catalog.requests.count
        XCTAssertEqual(actual, count)
    }
}

@MainActor
private final class CatalogIllustratorSearchRenderState: ObservableObject {
    @Published var query = "previous"
    @Published var sort = CatalogBrowseSort.releaseAscending
}

private struct CatalogIllustratorSearchRenderHarness: View {
    @ObservedObject var state: CatalogIllustratorSearchRenderState
    let sets: [CatalogSet]
    let catalog: any BrowseCatalogProviding

    var body: some View {
        CatalogGameCardsView(game: .pokemon, sets: sets, catalog: catalog,
            search: $state.query, sort: state.sort, onCancelSort: { state.sort = .recommended })
            .navigationTitle("Pokémon")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top) {
                TextField("Search Pokémon", text: $state.query)
                    .padding(12)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 16)
                    .background(.background)
            }
    }
}

@MainActor
private final class CatalogNavigationRenderState: ObservableObject {
    @Published var tab = 0
    @Published var path: [Int] = []
}

private struct CatalogNavigationRenderHarness: View {
    @ObservedObject var state: CatalogNavigationRenderState
    let set: CatalogSet
    let catalog: any BrowseCatalogProviding
    @State private var showsFilters = false

    var body: some View {
        TabView(selection: $state.tab) {
            NavigationStack { Text("Portfolio") }
                .tabItem { Label("Portfolio", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(0)
            NavigationStack(path: $state.path) {
                ScrollView { Text("Collection") }
                    .toolbar(.hidden, for: .navigationBar)
                    .safeAreaInset(edge: .top) { Text("Collection") }
                    .navigationDestination(for: Int.self) { route in
                        if route == 1 {
                            Text("Catalog")
                                .navigationTitle("Catalog")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar(.visible, for: .navigationBar)
                        } else {
                            CatalogSetCardsView(set: set, catalog: catalog)
                        }
                    }
            }
            .modifier(CollectionFilterPresentation(isPresented: $showsFilters, filters: Text("Filters")))
            .tabItem { Label("Collection", systemImage: "rectangle.stack") }
            .tag(1)
        }
    }
}

private actor RenderPagingCatalog: BrowseCatalogProviding {
    private var directory: [CatalogSet]
    private(set) var requests: [String] = []
    private(set) var lastSearchQuery: String?
    private(set) var directoryRequests = 0
    private var holdsFirstPage: Bool
    private let cardsPerPage: Int
    private let pageCount: Int
    private let holdsPrices: Bool
    private let mockPrice: Double?
    private let customCards: [CatalogCardSummary]?
    private let customPrices: [String: Double]?
    private let searchFixtures: [String: [[CatalogCardSummary]]]
    private var heldSearchCursor: String?
    private var priceStarts = 0
    private var priceCancellations = 0
    private var firstPageGate: CheckedContinuation<Void, Never>?
    private var updateContinuation: AsyncStream<BrowseCatalogUpdate>.Continuation?
    private var searchIsEmpty: Bool

    init(sets: [CatalogSet], holdsFirstPage: Bool = false, cardsPerPage: Int = 1,
         pageCount: Int = 3, holdsPrices: Bool = false, startsWithEmptySearch: Bool = false,
         mockPrice: Double? = nil, customCards: [CatalogCardSummary]? = nil,
         customPrices: [String: Double]? = nil, searchFixtures: [String: [[CatalogCardSummary]]] = [:],
         heldSearchCursor: String? = nil) {
        directory = sets
        self.holdsFirstPage = holdsFirstPage
        self.cardsPerPage = cardsPerPage
        self.pageCount = pageCount
        self.holdsPrices = holdsPrices
        self.mockPrice = mockPrice
        self.customCards = customCards
        self.customPrices = customPrices
        self.searchFixtures = searchFixtures
        self.heldSearchCursor = heldSearchCursor
        searchIsEmpty = startsWithEmptySearch
    }
    func catalogUpdates() async -> AsyncStream<BrowseCatalogUpdate> {
        let stream = AsyncStream<BrowseCatalogUpdate>.makeStream()
        updateContinuation = stream.continuation
        return stream.stream
    }
    func publish(sets: [CatalogSet], providerSetID: String? = nil) {
        directory = sets
        updateContinuation?.yield(.init(game: .magic, revision: 1, providerSetID: providerSetID))
    }
    func enableSearchResults(in set: CatalogSet) {
        searchIsEmpty = false
        publish(sets: directory, providerSetID: set.providerID)
    }
    func releaseFirstPage() {
        firstPageGate?.resume()
        firstPageGate = nil
    }
    func sets(for game: CardGame) async throws -> [CatalogSet] {
        directoryRequests += 1
        return directory
    }
    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        try await page(route: set.providerID, set: set, cursor: cursor)
    }
    func searchCards(named query: String, game: CardGame, setIDs: Set<CatalogSetID>, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        lastSearchQuery = query
        if let pages = searchFixtures[query] {
            requests.append("search:\(cursor ?? "start")")
            if let cursor, cursor == heldSearchCursor {
                heldSearchCursor = nil
                await withCheckedContinuation { firstPageGate = $0 }
            }
            let page = cursor.flatMap(Int.init) ?? 0
            return .init(items: pages[page], nextCursor: page + 1 < pages.count ? String(page + 1) : nil)
        }
        let empty = searchIsEmpty
        let result = try await page(route: "search", set: directory[0], cursor: cursor)
        return empty ? .init(items: [], nextCursor: result.nextCursor) : result
    }
    private func page(route: String, set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        requests.append("\(route):\(cursor ?? "start")")
        if holdsFirstPage || (route == "search" && cursor != nil && cursor == heldSearchCursor) {
            if cursor == heldSearchCursor { heldSearchCursor = nil }
            holdsFirstPage = false
            // Deliberately ignore cancellation to exercise application guards.
            await withCheckedContinuation { firstPageGate = $0 }
        }
        try? await Task.sleep(for: .milliseconds(20))
        let number = cursor.flatMap(Int.init) ?? 0
        let cards: [CatalogCardSummary]
        if let customCards, number == 0 {
            cards = customCards
        } else {
            cards = (0..<cardsPerPage).map { index in
                CatalogCardSummary(game: .magic, providerID: "\(route)-\(number)-\(index)", setID: set.catalogID,
                                          setName: set.name, setCode: set.code, name: "Fixture \(number)",
                                          collectorNumber: String(number * cardsPerPage + index), thumbnailURL: nil, imageURL: nil)
            }
        }
        return CatalogPage(items: cards, nextCursor: number + 1 < pageCount ? String(number + 1) : nil)
    }
    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails { throw TestError.failed }
    nonisolated func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]> {
        if let customPrices {
            return AsyncStream { continuation in
                var resolved: [String: Double] = [:]
                for card in cards {
                    if let price = customPrices[card.id] { resolved[card.id] = price }
                }
                continuation.yield(resolved)
                continuation.finish()
            }
        }
        if let mockPrice {
            return AsyncStream { continuation in
                continuation.yield(Dictionary(uniqueKeysWithValues: cards.map { ($0.id, mockPrice) }))
                continuation.finish()
            }
        }
        guard holdsPrices else { return AsyncStream { $0.finish() } }
        return AsyncStream { continuation in
            // A provider may emit cached ordering hints before it finishes a refresh.
            continuation.yield(Dictionary(uniqueKeysWithValues: cards.map { ($0.id, 3.5) }))
            Task { await self.recordPriceStart() }
            continuation.onTermination = { _ in Task { await self.recordPriceCancellation() } }
        }
    }
    private func recordPriceStart() { priceStarts += 1 }
    private func recordPriceCancellation() { priceCancellations += 1 }
    func priceCounts() -> [Int] { [priceStarts, priceCancellations] }
}

private actor PagingBrowseCatalog: BrowseCatalogProviding {
    private let first: CatalogCardSummary?
    private let second: CatalogCardSummary
    private let secondNextCursor: String?
    private var cursors: [String?] = []
    private var queries: [String] = []

    init(first: CatalogCardSummary?, second: CatalogCardSummary, secondNextCursor: String? = nil) {
        self.first = first
        self.second = second
        self.secondNextCursor = secondNextCursor
    }

    func sets(for game: CardGame) async throws -> [CatalogSet] { [] }

    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        CatalogPage(items: [], nextCursor: nil)
    }

    func searchCards(
        named query: String,
        game: CardGame,
        setIDs: Set<CatalogSetID>,
        cursor: String?
    ) async throws -> CatalogPage<CatalogCardSummary> {
        cursors.append(cursor)
        queries.append(query)
        if cursor == nil {
            return CatalogPage(items: first.map { [$0] } ?? [], nextCursor: "next")
        }
        return CatalogPage(items: [second], nextCursor: secondNextCursor)
    }

    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails {
        throw TestError.failed
    }

    nonisolated func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]> {
        AsyncStream { continuation in continuation.finish() }
    }
    func prepareCatalog() async {}

    func requestedCursors() -> [String?] { cursors }
    func requestedQueries() -> [String] { queries }
}

private actor SavedSortTCGCSVSource: PokemonTCGCSVPriceSource {
    let saved: PokemonTCGCSVSnapshot
    private(set) var calls = 0
    init(snapshot: PokemonTCGCSVSnapshot) { saved = snapshot }
    func snapshot(setID: String, retry: Bool) async throws -> PokemonTCGCSVSnapshot {
        calls += 1
        return saved
    }
}

private actor FailingSortTCGCSVSource: PokemonTCGCSVPriceSource {
    func snapshot(setID: String, retry: Bool) async throws -> PokemonTCGCSVSnapshot {
        throw URLError(.timedOut)
    }
}

private actor FailingSortBulkSource: PokemonBulkPriceSource {
    private(set) var calls = 0
    func fetchBulkPrices(tcgdexSetID: String, secondarySetID: String) async throws -> PokemonBulkPriceMap {
        calls += 1
        throw URLError(.notConnectedToInternet)
    }
}

private actor PriceConsistencyTransport: PokemonBrowseTransport {
    let set: TCGdexSetCatalog
    let card: TCGdexCard
    let suspends: Bool
    private var fails = false
    private(set) var flags: [Bool] = []
    private var pending: [Int: CheckedContinuation<TCGdexCard, Error>] = [:]
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    init(set: TCGdexSetCatalog, card: TCGdexCard, suspends: Bool = false) {
        self.set = set
        self.card = card
        self.suspends = suspends
    }
    func fetchSetDirectory() async throws -> [TCGdexBrowseSet] { [] }
    func fetchSet(id: String) async throws -> TCGdexSetCatalog { set }
    func fetchCard(id: String) async throws -> TCGdexCard { try await fetchCard(id: id, ignoringCache: false) }
    func fetchCard(id: String, ignoringCache: Bool) async throws -> TCGdexCard {
        let index = flags.count
        flags.append(ignoringCache)
        if !suspends {
            if fails { throw URLError(.notConnectedToInternet) }
            return card
        }
        return try await withCheckedThrowingContinuation { continuation in
            pending[index] = continuation
            let ready = waiters.filter { $0.0 <= flags.count }
            waiters.removeAll { $0.0 <= flags.count }
            for (_, waiter) in ready { waiter.resume() }
        }
    }
    func waitForRequests(_ count: Int) async {
        if flags.count >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
    func finish(_ index: Int) {
        guard let continuation = pending.removeValue(forKey: index) else { return }
        let value = TCGdexCard(id: card.id, localId: card.localId, name: flags[index] ? "Forced" : "Ordinary",
            image: nil, rarity: nil, set: card.set, variants: card.variants, pricing: card.pricing, variantsDetailed: nil)
        continuation.resume(returning: value)
    }
    func setFailure() { fails = true }
}

private actor FakePokemonBrowseTransport: PokemonBrowseTransport {
    private let rows: [TCGdexBrowseSet]
    private let setValues: [String: TCGdexSetCatalog]
    private let cardValues: [String: TCGdexCard]
    private let setError: Error?
    private let failingSetIDs: Set<String>
    private let failingCardIDs: Set<String>
    private let cardDelayNanoseconds: UInt64
    private var directoryRequests = 0
    private var setRequests = 0
    private var cardRequests = 0
    private var cancelledCardRequests = 0
    private var setRequestIDs: [String: Int] = [:]

    init(
        rows: [TCGdexBrowseSet] = [],
        sets: [String: TCGdexSetCatalog] = [:],
        cards: [String: TCGdexCard] = [:],
        setError: Error? = nil,
        failingSetIDs: Set<String> = [],
        failingCardIDs: Set<String> = [],
        cardDelayNanoseconds: UInt64 = 0
    ) {
        self.rows = rows
        self.setValues = sets
        self.cardValues = cards
        self.setError = setError
        self.failingSetIDs = Set(failingSetIDs.map { $0.lowercased() })
        self.failingCardIDs = Set(failingCardIDs.map { $0.lowercased() })
        self.cardDelayNanoseconds = cardDelayNanoseconds
    }

    func fetchSetDirectory() async throws -> [TCGdexBrowseSet] {
        directoryRequests += 1
        return rows
    }

    func fetchSet(id: String) async throws -> TCGdexSetCatalog {
        setRequests += 1
        let key = id.lowercased()
        setRequestIDs[key, default: 0] += 1
        if let setError { throw setError }
        if failingSetIDs.contains(key) { throw TestError.failed }
        return try XCTUnwrap(setValues[key])
    }

    func fetchCard(id: String) async throws -> TCGdexCard {
        cardRequests += 1
        if cardDelayNanoseconds > 0 {
            do {
                try await Task.sleep(nanoseconds: cardDelayNanoseconds)
            } catch {
                cancelledCardRequests += 1
                throw error
            }
        }
        if failingCardIDs.contains(id.lowercased()) { throw TestError.failed }
        return try XCTUnwrap(cardValues[id])
    }

    func requestCounts() -> (directory: Int, set: Int, card: Int) {
        (directoryRequests, setRequests, cardRequests)
    }

    func setRequestCount(_ id: String) -> Int {
        setRequestIDs[id.lowercased(), default: 0]
    }

    func cancelledCardRequestCount() -> Int {
        cancelledCardRequests
    }
}

private actor CountingPokemonCardSource: PokemonCardSource {
    enum PrimaryResponse: Sendable {
        case card(TCGdexCard)
        case failure(TCGdexError)
    }

    enum FallbackResponse: Sendable {
        case card(PokemonTCGAPICard)
        case failure(TCGdexError)
        case empty
    }

    private let primaryResponse: PrimaryResponse
    private let fallbackResponse: FallbackResponse
    private let responseDelayNanoseconds: UInt64
    private let recoveredArtwork: PokemonCatalogResolvedCardArtwork?
    private var primaryRequests = 0
    private var fallbackRequests = 0
    private var artworkRequests = 0

    init(
        primary: PrimaryResponse,
        fallback: FallbackResponse,
        responseDelayNanoseconds: UInt64 = 0,
        recoveredArtwork: PokemonCatalogResolvedCardArtwork? = nil
    ) {
        self.primaryResponse = primary
        self.fallbackResponse = fallback
        self.responseDelayNanoseconds = responseDelayNanoseconds
        self.recoveredArtwork = recoveredArtwork
    }

    func fetchTCGdexCard(setID: String, localID: String) async throws -> TCGdexCard {
        primaryRequests += 1
        if responseDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: responseDelayNanoseconds)
        }
        switch primaryResponse {
        case let .card(card): return card
        case let .failure(error): throw error
        }
    }

    func fetchPokemonTCGCard(setID: String, cardNumber: String) async throws -> PokemonTCGAPICard? {
        fallbackRequests += 1
        switch fallbackResponse {
        case let .card(card): return card
        case let .failure(error): throw error
        case .empty: return nil
        }
    }

    func requestCounts() -> (primary: Int, fallback: Int) {
        (primaryRequests, fallbackRequests)
    }

    func recoveringArtwork(for card: TCGdexCard) async -> TCGdexCard {
        artworkRequests += 1
        var result = card
        result.recoveredArtwork = recoveredArtwork
        return result
    }

    func artworkRecoveryCount() -> Int { artworkRequests }
}


final class ActiveCatalogHealthExportTests: XCTestCase {
    private func sample(_ notice: String? = nil) -> CatalogCardSummary {
        CatalogCardSummary(
            game: .onePiece, providerID: "discovery:eb05-001",
            setID: CatalogSetID(game: .onePiece, providerID: "eb05-release"),
            setName: "EB05", setCode: "EB05", name: "Example",
            collectorNumber: "EB05-001", thumbnailURL: nil, imageURL: nil,
            collectionAvailabilityNotice: notice
        )
    }

    func testDiscoveryNeedsReviewWithoutInventingPrintingID() {
        let summary = sample("Printing needs review")
        let evidence = ActiveCatalogHealthCSV.printingEvidence(for: summary, catalog: nil)
        XCTAssertEqual(evidence.count, 1)
        XCTAssertEqual(evidence.first?.verification, "needs_review")
        XCTAssertTrue(evidence[0].issues.contains("PRINTING_NEEDS_REVIEW"))
        let set = CatalogSet(catalogID: summary.setID, name: "EB05", code: "EB05",
                             logoURL: nil, symbolURL: nil, cardCount: 1,
                             releaseDate: nil, sortRank: 0)
        let csv = ActiveCatalogHealthCSV.row(
            kind: "card", exported: "2026-11-15T00:00:00Z", build: "1", game: .onePiece,
            set: set, card: summary, evidence: evidence[0]
        )
        XCTAssertTrue(csv.contains("\"discovery:eb05-001\",\"\","))
    }

    func testMissingQuoteIsDistinctFromUnavailableProviderAndMissingMapping() {
        let now = Date.now
        var evidence = ActiveCatalogHealthCSV.Evidence()
        XCTAssertEqual(ActiveCatalogHealthCSV.priceStatus(.unavailable(.scryfall), checkedAt: now, evidence: &evidence).status, "no_usd_quote")
        XCTAssertEqual(evidence.issues, ["NO_USD_QUOTE"])

        evidence = .init()
        XCTAssertEqual(ActiveCatalogHealthCSV.priceStatus(.unavailable(nil), checkedAt: now, evidence: &evidence).status, "not_checked")
        XCTAssertEqual(evidence.issues, ["PRICE_CHECK_NOT_COMPLETED"])

        evidence = .init()
        _ = ActiveCatalogHealthCSV.recordPriceError(PriceQuoteError.providerUnavailable, evidence: &evidence)
        XCTAssertEqual(evidence.issues, ["PRICE_PROVIDER_UNAVAILABLE"])
        XCTAssertTrue(evidence.details.first?.contains("PriceQuoteError") == true)
        XCTAssertTrue(evidence.details.first?.contains("code \((PriceQuoteError.providerUnavailable as NSError).code)") == true)

        evidence = .init()
        _ = ActiveCatalogHealthCSV.recordPriceError(PriceQuoteError.mappingUnavailable, evidence: &evidence)
        XCTAssertEqual(evidence.issues, ["PRICE_MAPPING_MISSING"])
    }

    func testStaleQuoteRetainsOriginalObservationTime() {
        let now = Date.now
        let earlier = now.addingTimeInterval(-PriceDisplay.staleAfter - 1)
        let quote = NormalizedPrice(unitMarketPriceUSD: 2, currencyCode: "USD", source: .scryfall,
                                    sourceVariantID: "usd_etched", sourceUpdatedAt: nil, fetchedAt: earlier)
        var evidence = ActiveCatalogHealthCSV.Evidence()
        XCTAssertEqual(ActiveCatalogHealthCSV.priceStatus(.price(quote), checkedAt: now, evidence: &evidence).status, "stale")
        XCTAssertEqual(evidence.fetchedAt, earlier)
        XCTAssertEqual(evidence.issues, ["PRICE_EVIDENCE_STALE"])
    }

    func testCSVProtectsSpreadsheetFormulasAndEscapesQuotedValues() {
        XCTAssertEqual(ActiveCatalogHealthCSV.escaped("=HYPERLINK(1)"), "\"'=HYPERLINK(1)\"")
        XCTAssertEqual(ActiveCatalogHealthCSV.escaped("  -5"), "\"'  -5\"")
        XCTAssertEqual(ActiveCatalogHealthCSV.escaped("\ttext"), "\"'\ttext\"")
        XCTAssertEqual(ActiveCatalogHealthCSV.escaped("Card, \"Rare\""), "\"Card, \"\"Rare\"\"\"")
        XCTAssertEqual(ActiveCatalogHealthCSV.headers.first, "record_type")
        XCTAssertTrue(ActiveCatalogHealthCSV.headers.contains("active_release_revision"))
        XCTAssertTrue(ActiveCatalogHealthCSV.headers.contains("market_product_id"))
    }

    func testOnlyIssuesAreExportedAndMagicFinishesAreSeparate() {
        let card = CatalogCardSummary(game: .magic, providerID: UUID().uuidString,
            setID: CatalogSetID(game: .magic, providerID: "set"), setName: "Set", setCode: "SET",
            name: "Card", collectorNumber: "1", thumbnailURL: nil, imageURL: nil,
            magicFinishIDs: ["foil", "nonfoil"])
        let evidence = ActiveCatalogHealthCSV.printingEvidence(for: card, catalog: nil)
        XCTAssertEqual(evidence.map(\.finish), ["foil", "nonfoil"])
        XCTAssertFalse(ActiveCatalogHealthCSV.shouldExport(evidence[0]))
        var issue = evidence[0]
        issue.issue("PRICE_CHECK_UNRESOLVED", "Provider unavailable", "Retry")
        XCTAssertTrue(ActiveCatalogHealthCSV.shouldExport(issue))
    }

    func testProductionLorcanaDiscoveryRuntimeExposesPhysicalEvidence() async throws {
        let catalog = try LorcanaDiscoveryCatalog.bundledMarket.get()
        let sets = try await catalog.sets()
        for set in sets {
            let cards = try await catalog.completeLocalCards(in: set) ?? []
            guard let card = cards.first(where: { UUID(uuidString: $0.providerID) != nil }) else { continue }
            let evidence = ActiveCatalogHealthCSV.printingEvidence(for: card, catalog: catalog)
            XCTAssertFalse(evidence.isEmpty)
            XCTAssertNotEqual(evidence[0].verification, "not_evaluated")
            XCTAssertFalse(evidence[0].finish.isEmpty)
            return
        }
        XCTFail("Production Lorcana catalog contains no browsable physical printing")
    }

    @MainActor
    func testExportReportsOnlyEtchedWhenOtherFinishesArePriced() async throws {
        let browse = HealthExportFixture()
        var progressMessages: [String] = []
        let report = try await ActiveCatalogHealthCSV.makeDocument(
            runtimes: CardGameRuntimeContainer(runtimes: []), browse: browse,
            checkPrices: true, loadMagicSet: { set in
                let page = try await browse.cards(in: set, cursor: nil)
                let card = try XCTUnwrap(page.items.first)
                return [(card, try await browse.details(for: card))]
            }, progress: { progressMessages.append($0) })
        let cards = report.text.components(separatedBy: "\r\n").filter { $0.hasPrefix("\"card\"") }
        XCTAssertEqual(cards.count, 1)
        let row = try XCTUnwrap(cards.first)
        XCTAssertTrue(row.contains("\"etched\""))
        XCTAssertTrue(row.contains("\"202\""))
        XCTAssertTrue(row.contains("NO_USD_QUOTE"))
        XCTAssertTrue(row.contains("Scryfall usd_etched has no usable value"))
        XCTAssertTrue(progressMessages.contains("\(CardGame.magic.label): checking Fixture finishes…"))
        XCTAssertTrue(report.text.contains("\"set_coverage\""))
        XCTAssertTrue(report.text.contains("\"3\",\"3\",\"1\",\"0\""))
        let loads = await browse.detailLoads
        XCTAssertEqual(loads, 1)
    }

    func testScryfallRateLimitHonorsRetryAfterAcrossCalls() async throws {
        let replies = HealthScryfallReplies([429, 200], retryAfter: "120")
        let transport = CatalogHealthScryfallTransport(pacer: ScryfallRequestPacer(),
                                                       pause: { _ in XCTFail("429 must not be retried") })
        for expected in ["HTTP 429; Retry-After 120", "cooldown is still active"] {
            do {
                _ = try await transport.load { await replies.next() }
                XCTFail("Expected Scryfall deferral")
            } catch let error as CatalogHealthScryfallFailure {
                XCTAssertTrue(error.defersProvider)
                XCTAssertTrue(error.reason.contains(expected))
            }
        }
        let calls = await replies.calls
        XCTAssertEqual(calls, 1)
    }

    func testScryfallSearchRequestsStayUnderPublishedTwoPerSecondLimit() async throws {
        XCTAssertGreaterThan(ScryfallRequestPacer.searchSpacing, .milliseconds(500))
        XCTAssertGreaterThan(ScryfallRequestPacer.generalSpacing, .milliseconds(100))
        let replies = HealthScryfallReplies([200, 200, 200])
        let transport = CatalogHealthScryfallTransport(pacer: ScryfallRequestPacer())
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<3 { _ = try await transport.load { await replies.next() } }
        XCTAssertGreaterThanOrEqual(clock.now - start, ScryfallRequestPacer.searchSpacing * 2)
    }

    func testPacerSeparatesSearchAndGeneralBucketsAndIgnoresFileOrigins() throws {
        let search = try XCTUnwrap(URL(string: "https://api.scryfall.com/cards/search?q=e%3Aneo"))
        XCTAssertEqual(ScryfallRequestPacer.bucket(for: search), .search)
        for path in ["/cards/named", "/cards/random", "/cards/collection"] {
            XCTAssertEqual(ScryfallRequestPacer.bucket(for: try XCTUnwrap(URL(string: "https://api.scryfall.com" + path))), .search)
        }
        XCTAssertEqual(ScryfallRequestPacer.bucket(for: try XCTUnwrap(URL(string: "https://api.scryfall.com/sets"))), .general)
        XCTAssertEqual(ScryfallRequestPacer.bucket(for: try XCTUnwrap(URL(string: "https://api.scryfall.com/cards/neo/1/en"))), .general)
        XCTAssertNil(ScryfallRequestPacer.bucket(for: try XCTUnwrap(URL(string: "https://data.scryfall.io/default-cards/x.jsonl.gz"))))
        XCTAssertNil(ScryfallRequestPacer.bucket(for: try XCTUnwrap(URL(string: "https://cards.scryfall.io/large/front/a.jpg"))))
    }

    func testPacerLockoutAfter429BlocksEveryCallerForAtLeastThirtySeconds() async throws {
        final class Clock: @unchecked Sendable { var date = Date(timeIntervalSince1970: 1_000) }
        let clock = Clock()
        let pacer = ScryfallRequestPacer(searchSpacing: .zero, generalSpacing: .zero, now: { clock.date })
        let search = try XCTUnwrap(URL(string: "https://api.scryfall.com/cards/search"))
        let sets = try XCTUnwrap(URL(string: "https://api.scryfall.com/sets"))
        let limited = try XCTUnwrap(HTTPURLResponse(url: search, statusCode: 429, httpVersion: nil,
                                                    headerFields: ["Retry-After": "2"]))
        await pacer.record(limited)
        for url in [search, sets] {
            do {
                try await pacer.acquire(for: url)
                XCTFail("A 429 must quiet every Scryfall caller")
            } catch let ScryfallError.rateLimited(retryAfter) {
                XCTAssertEqual(try XCTUnwrap(retryAfter), 30, accuracy: 0.001)
            }
        }
        // File origins are never paced or locked out.
        try await pacer.acquire(for: try XCTUnwrap(URL(string: "https://data.scryfall.io/file.jsonl.gz")))
        clock.date = clock.date.addingTimeInterval(30)
        try await pacer.acquire(for: sets)
        await pacer.recordRateLimit(retryAfter: 90)
        let remaining = await pacer.lockoutRemaining
        XCTAssertEqual(try XCTUnwrap(remaining), 90, accuracy: 0.001)
    }

    func testScryfallRetryAfterBoundsHugeDelaysAndFormatsWithoutTrapping() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let parsedNumeric = ScryfallService.retryAfter(from: "1e30", now: now)
        XCTAssertEqual(parsedNumeric, ScryfallService.maxRetryAfter)
        let parsedFarDate = ScryfallService.retryAfter(from: "Fri, 01 Jan 9999 00:00:00 GMT", now: now)
        XCTAssertEqual(parsedFarDate, ScryfallService.maxRetryAfter)
        XCTAssertEqual(ScryfallService.retryAfter(from: "12.5", now: now), 12.5)
        XCTAssertEqual(ScryfallError.rateLimited(retryAfter: 2.2).errorDescription,
                       "Scryfall asked us to wait 3 seconds.")
        for unsafe: TimeInterval in [1e30, .infinity, .nan, -5] {
            XCTAssertEqual(ScryfallError.rateLimited(retryAfter: unsafe).errorDescription,
                           "Scryfall asked us to wait before trying again.")
        }
    }

    func testCancelledWaiterDoesNotDelayLaterSearch() async throws {
        let pacer = ScryfallRequestPacer(searchSpacing: .milliseconds(400))
        let search = try XCTUnwrap(URL(string: "https://api.scryfall.com/cards/search"))
        try await pacer.acquire(for: search)
        let waiter = Task { try await pacer.acquire(for: search) }
        waiter.cancel()
        _ = try? await waiter.value
        let clock = ContinuousClock()
        let start = clock.now
        try await pacer.acquire(for: search)
        // The cancelled waiter claimed nothing, so this waits one spacing, not two.
        XCTAssertLessThan(clock.now - start, .milliseconds(750))
    }

    func testScryfallTemporaryFailureRecoversAndPersistentFailureStopsAfterOneRetry() async throws {
        for results in [[503, 200], [503, 503, 200]] {
            let replies = HealthScryfallReplies(results)
            let transport = CatalogHealthScryfallTransport(pacer: ScryfallRequestPacer(),
                                                           pause: { XCTAssertEqual($0, .seconds(1)) })
            do {
                _ = try await transport.load { await replies.next() }
                XCTAssertEqual(results[1], 200)
            } catch let error as CatalogHealthScryfallFailure {
                XCTAssertEqual(results[1], 503)
                XCTAssertTrue(error.defersProvider)
                XCTAssertEqual(error.reason, "HTTP 503 after one retry")
            }
            let calls = await replies.calls
            XCTAssertEqual(calls, 2)
        }
    }

    func testScryfallPaginationRequiresContinuationAndMatchingTotal() async throws {
        let set = HealthExportFixture.fixtureSet()
        let first = try XCTUnwrap(URL(string: "https://api.scryfall.com/cards/search?page=1"))
        let second = try XCTUnwrap(URL(string: "https://api.scryfall.com/cards/search?page=2"))
        func page(_ id: String, total: Int?, more: Bool, next: URL?) throws -> Data {
            var value: [String: Any] = ["data": [
                ["id": id, "name": "Fixture", "set": "fixture", "set_name": "Fixture", "collector_number": id,
                 "lang": "en", "games": ["paper"], "digital": false, "finishes": ["nonfoil"]]
            ], "has_more": more]
            value["total_cards"] = total
            value["next_page"] = next?.absoluteString
            return try JSONSerialization.data(withJSONObject: value)
        }
        let result = try await BrowseCatalog.enumerateCatalogHealthMagicSet(set, firstURL: first) { url in
            if url == first { return try page("a", total: 2, more: true, next: second) }
            XCTAssertEqual(url, second)
            return try page("b", total: nil, more: false, next: nil)
        }
        XCTAssertEqual(result.map { $0.0.providerID }, ["a", "b"])
        for hasMore in [true, false] {
            do {
                _ = try await BrowseCatalog.enumerateCatalogHealthMagicSet(set, firstURL: first) { _ in
                    try page("a", total: 2, more: hasMore, next: nil)
                }
                XCTFail("A partial set must not complete")
            } catch let error as CatalogHealthScryfallFailure {
                XCTAssertEqual(error.observed, 1)
                XCTAssertFalse(error.defersProvider)
                XCTAssertTrue(error.reason.contains("incomplete pagination"))
            }
        }
    }

    @MainActor
    func testProviderDeferralKeepsCompletedSetAndSkipsRemainingSets() async throws {
        let browse = HealthExportFixture(setCount: 4)
        var attempted: [String] = []
        let report = try await ActiveCatalogHealthCSV.makeDocument(
            runtimes: CardGameRuntimeContainer(runtimes: []), browse: browse, checkPrices: false,
            loadMagicSet: { set in
                attempted.append(set.providerID)
                if attempted.count == 1 {
                    let page = try await browse.cards(in: set, cursor: nil)
                    let card = try XCTUnwrap(page.items.first)
                    return [(card, try await browse.details(for: card))]
                }
                throw CatalogHealthScryfallFailure(reason: "HTTP 429; no retry", defersProvider: true)
            }, progress: { _ in })
        let rows = report.text.components(separatedBy: "\r\n")
        XCTAssertEqual(attempted, ["fixture", "fixture1"])
        XCTAssertEqual(rows.filter { $0.hasPrefix("\"set_coverage\"") }.count, 1)
        XCTAssertEqual(rows.filter { $0.hasPrefix("\"set_error\"") }.count, 1)
        XCTAssertEqual(rows.filter { $0.hasPrefix("\"set_deferred\"") }.count, 2)
        XCTAssertTrue(rows.allSatisfy { !$0.contains("no_usd_quote") })
        XCTAssertTrue(report.text.contains("\"3\",\"0\",\"0\",\"3\",\"0\",\"1\",\"0\",\"0\""))
    }

    func testSharedFamilyDoesNotHideActionablePrintingIssues() {
        var families = ActiveCatalogHealthCSV.FamilyCoverage()
        var warning = ActiveCatalogHealthCSV.Evidence()
        warning.issue("PRINTING_FAMILY_INCOMPLETE", "Shared family", "Review family")
        var mapping = warning
        mapping.issue("PRICE_MAPPING_MISSING", "Missing product", "Research exact product")
        families.collect(from: &warning, printedCode: "SET-001")
        families.collect(from: &mapping, printedCode: "SET-001")
        XCTAssertEqual(families.affectedRecords, 2)
        XCTAssertEqual(families.codes, ["SET-001"])
        XCTAssertFalse(ActiveCatalogHealthCSV.shouldExport(warning))
        XCTAssertEqual(mapping.issues, ["PRICE_MAPPING_MISSING"])
        XCTAssertEqual(mapping.details, ["Missing product"])
    }

    func testCancellationDuringPaginationDiscardsResult() async throws {
        let set = HealthExportFixture.fixtureSet()
        let url = try XCTUnwrap(URL(string: "https://api.scryfall.com/cards/search"))
        let task = Task {
            try await BrowseCatalog.enumerateCatalogHealthMagicSet(set, firstURL: url) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return Data()
            }
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    @MainActor
    func testActivationDuringExportRejectsMixedRevision() async throws {
        let registry = try LorcanaDiscoveryCatalog.bundledMarket.get().registry
        let activation = HealthExportActivation(registry: registry)
        let runtime = CardGameRuntime(descriptor: LorcanaGameRuntime(registry: registry).runtime.descriptor,
            variantPolicy: LorcanaVariantPolicy(registry: registry), activationSource: activation)
        let runtimes = try CardGameRuntimeContainer(runtimes: [runtime])
        do {
            _ = try await ActiveCatalogHealthCSV.makeDocument(
                runtimes: runtimes, browse: HealthExportFixture(), checkPrices: false, progress: { _ in })
            XCTFail("A changing catalog must invalidate the report")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("catalog update activated"))
        }
    }
}

private actor HealthExportActivation: GameCatalogActivationSource {
    nonisolated let game = CardGame.lorcana
    let registry: LorcanaCatalogRegistry
    private var revision = 0

    init(registry: LorcanaCatalogRegistry) { self.registry = registry }

    func currentSnapshot() async -> GameCatalogSnapshot? {
        revision += 1
        return .init(revision: revision, catalog: LorcanaCatalogAdapter(registry: registry),
                     recognizer: LorcanaRecognitionAdapter(registry: registry),
                     variantPolicy: LorcanaVariantPolicy(registry: registry))
    }

    func activationSnapshots() async -> AsyncStream<GameCatalogSnapshot> {
        AsyncStream { $0.finish() }
    }
}

private actor HealthScryfallReplies {
    private var statuses: [Int]
    private let retryAfter: String?
    private(set) var calls = 0

    init(_ statuses: [Int], retryAfter: String? = nil) {
        self.statuses = statuses
        self.retryAfter = retryAfter
    }

    func next() -> (Data, URLResponse) {
        let status = statuses.removeFirst()
        calls += 1
        let headers = retryAfter.map { ["Retry-After": $0] }
        let url = URL(string: "https://api.scryfall.com/cards/search")!
        return (Data(), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

private actor HealthExportFixture: BrowseCatalogProviding {
    private let printingID = "c3c12b8c-0a0f-472d-923b-62e34135142b"
    private(set) var detailLoads = 0
    private let setCount: Int
    init(setCount: Int = 1) { self.setCount = setCount }
    static func fixtureSet(_ id: String = "fixture") -> CatalogSet {
        CatalogSet(catalogID: .init(game: .magic, providerID: id), name: "Fixture",
                   code: "TST", logoURL: nil, symbolURL: nil, cardCount: 1, releaseDate: nil, sortRank: 0)
    }
    func sets(for game: CardGame) async throws -> [CatalogSet] {
        game == .magic ? (0..<setCount).map { Self.fixtureSet($0 == 0 ? "fixture" : "fixture\($0)") } : []
    }
    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [.init(game: .magic, providerID: printingID, setID: set.catalogID,
            setName: set.name, setCode: set.code, name: "Fixture Card", collectorNumber: "1",
            thumbnailURL: nil, imageURL: nil, magicFinishIDs: ["nonfoil", "foil", "etched"])], nextCursor: nil)
    }
    func searchCards(named query: String, game: CardGame, setIDs: Set<CatalogSetID>, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [], nextCursor: nil)
    }
    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails {
        detailLoads += 1
        let json = """
        {"object":"card","id":"\(printingID)","name":"Fixture Card","set":"tst","set_name":"Fixture",
         "collector_number":"1","lang":"en","digital":false,"finishes":["nonfoil","foil","etched"],
         "prices":{"usd":"2.15","usd_foil":"5.80","usd_etched":null},
         "tcgplayer_id":101,"tcgplayer_etched_id":202}
        """
        let card = try JSONDecoder().decode(ScryfallCard.self, from: Data(json.utf8))
        return .init(card: .magic(card), set: Self.fixtureSet())
    }
    nonisolated func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]> {
        AsyncStream { $0.finish() }
    }
}

// MARK: - Scryfall bulk data for Catalog Health

final class ScryfallBulkCatalogHealthTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScryfallBulkTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        ScryfallBulkTestProtocol.reset()
        try? FileManager.default.removeItem(at: directory)
    }

    private func archive(_ lines: [String], name: String = "bulk.jsonl.gz") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try BulkFixture.gzip(Data(lines.joined(separator: "\n").utf8)).write(to: url)
        return url
    }

    func testIndexKeepsEnglishPaperPrintingsGroupedBySetInCollectorOrder() throws {
        let updated = Date(timeIntervalSince1970: 1_800_000_000)
        let file = try archive([
            BulkFixture.card("a", set: "neo", number: "10"),
            BulkFixture.card("b", set: "neo", number: "2"),
            BulkFixture.card("c", set: "neo", number: "3", lang: "ja"),
            BulkFixture.card("d", set: "neo", number: "4", digital: true),
            BulkFixture.card("e", set: "neo", number: "5", games: ["arena"]),
            BulkFixture.card("f", set: "DMU", number: "1"),
        ])
        let indexDirectory = directory.appendingPathComponent("index")
        var index: ScryfallBulkCardIndex? = try ScryfallBulkCardIndex.build(
            gzipFile: file, updatedAt: updated, directory: indexDirectory)
        XCTAssertEqual(index?.printingCount, 3)
        XCTAssertEqual(index?.setCodes, ["neo", "dmu"])
        XCTAssertEqual(try index?.cards(inSet: "NEO").map(\.id), ["b", "a"])
        XCTAssertEqual(try index?.cards(inSet: "dmu").first?.prices?.usd, "1.25")
        XCTAssertEqual(try index?.cards(inSet: "missing").count, 0)
        XCTAssertEqual(index?.updatedAt, updated)
        index = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: indexDirectory.path),
                       "The spool must be removed with the index")
    }

    func testIndexRejectsTruncatedRepeatedAndUnreadableArchives() throws {
        let good = try BulkFixture.gzip(Data([BulkFixture.card("a", set: "neo", number: "1"),
                                               BulkFixture.card("b", set: "neo", number: "2")]
            .joined(separator: "\n").utf8))
        let truncated = directory.appendingPathComponent("truncated.gz")
        try good.dropLast(12).write(to: truncated)
        let cases: [(String, URL)] = [
            ("truncated", truncated),
            ("repeated", try archive([BulkFixture.card("a", set: "neo", number: "1"),
                                      BulkFixture.card("A", set: "neo", number: "1")], name: "dup.gz")),
            ("unreadable", try archive([BulkFixture.card("a", set: "neo", number: "1"), "{not json"], name: "bad.gz")),
        ]
        for (label, file) in cases {
            let target = directory.appendingPathComponent("index-\(label)")
            XCTAssertThrowsError(try ScryfallBulkCardIndex.build(gzipFile: file, updatedAt: .now, directory: target),
                                 label) { error in
                guard case ScryfallBulkDataError.corrupt = error else {
                    return XCTFail("\(label): unexpected \(error)")
                }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "\(label) left a partial spool")
        }
    }

    func testLineReaderHandlesTinyChunksConcatenatedMembersAndCRLF() throws {
        let text = "first line\r\nsecond \u{00E9}\n\nthird"
        let bytes = Data(text.utf8)
        let split = bytes.count / 2
        let file = directory.appendingPathComponent("members.gz")
        try (BulkFixture.gzip(bytes.prefix(split)) + BulkFixture.gzip(bytes.suffix(from: split))).write(to: file)
        var lines: [String] = []
        try GzipLineReader.forEachLine(in: file, chunkSize: 3) { lines.append(String(decoding: $0, as: UTF8.self)) }
        XCTAssertEqual(lines, ["first line", "second \u{00E9}", "third"])
    }

    func testMetadataRejectsForeignHostsWrongTypeAndImplausibleSizes() throws {
        let good = ScryfallBulkDataMetadata(type: "default_cards", updatedAt: .now,
            downloadURL: URL(string: "https://data.scryfall.io/default-cards/x.jsonl.gz")!, compressedSize: 10)
        XCTAssertNoThrow(try good.validated(expectedType: "default_cards"))
        let rejects = [
            ScryfallBulkDataMetadata(type: "all_cards", updatedAt: .now, downloadURL: good.downloadURL, compressedSize: 10),
            ScryfallBulkDataMetadata(type: "default_cards", updatedAt: .now,
                                     downloadURL: URL(string: "https://evil.example/x.gz")!, compressedSize: 10),
            ScryfallBulkDataMetadata(type: "default_cards", updatedAt: .now,
                                     downloadURL: URL(string: "http://data.scryfall.io/x.gz")!, compressedSize: 10),
            ScryfallBulkDataMetadata(type: "default_cards", updatedAt: .now, downloadURL: good.downloadURL, compressedSize: 0),
        ]
        for metadata in rejects {
            XCTAssertThrowsError(try metadata.validated(expectedType: "default_cards"))
        }
        XCTAssertNotNil(ScryfallBulkDataMetadata.parseTimestamp("2026-11-16T22:06:20.476+00:00"))
        XCTAssertNotNil(ScryfallBulkDataMetadata.parseTimestamp("2026-11-16T22:06:20+00:00"))
    }

    private func source(pacer: ScryfallRequestPacer = ScryfallRequestPacer(searchSpacing: .zero, generalSpacing: .zero))
        -> CatalogHealthMagicBulkSource {
        CatalogHealthMagicBulkSource(session: ScryfallBulkTestProtocol.session(), pacer: pacer,
                                     cachesDirectory: directory, progress: { _ in },
                                     summarize: { BrowseCatalog.magicSummary($0, in: $1) })
    }

    private func set(_ code: String) -> CatalogSet {
        CatalogSet(catalogID: .init(game: .magic, providerID: code), name: code.uppercased(), code: code.uppercased(),
                   logoURL: nil, symbolURL: nil, cardCount: nil, releaseDate: nil, sortRank: 0)
    }

    func testBulkSourceDownloadsOnceAndServesEverySetFromTheFile() async throws {
        let gz = try BulkFixture.gzip(Data([BulkFixture.card("a", set: "neo", number: "2"),
                                             BulkFixture.card("b", set: "neo", number: "1"),
                                             BulkFixture.card("c", set: "dmu", number: "7")].joined(separator: "\n").utf8))
        ScryfallBulkTestProtocol.stub(metadataSize: gz.count, archive: gz)
        let source = source()
        let neo = try await source.entries(for: set("neo"))
        XCTAssertEqual(neo.map { $0.0.providerID }, ["b", "a"])
        let expected = try XCTUnwrap(ScryfallBulkDataMetadata.parseTimestamp(BulkFixture.updatedAt))
        XCTAssertTrue(neo.allSatisfy { $0.1.retrievedAt == expected },
                      "Bulk prices are observed when Scryfall built the file, not when the app read it")
        let dmu = try await source.entries(for: set("dmu"))
        XCTAssertEqual(dmu.count, 1)
        do {
            _ = try await source.entries(for: set("zzz"))
            XCTFail("A set with no printings must not look complete")
        } catch let failure as CatalogHealthScryfallFailure {
            XCTAssertTrue(failure.setScoped)
            XCTAssertFalse(failure.defersProvider)
        }
        XCTAssertEqual(ScryfallBulkTestProtocol.requests(), [CatalogHealthMagicBulkSource.metadataURL.absoluteString,
                                                            BulkFixture.downloadURL])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("ScryfallBulk-") }
        XCTAssertTrue(leftovers.isEmpty, "The download work directory is removed once the index is cached")
        let generations = try FileManager.default.contentsOfDirectory(
            atPath: directory.appendingPathComponent(CatalogHealthMagicBulkSource.cacheDirectoryName).path)
        XCTAssertEqual(generations.count, 1)
    }

    func testLaterExportReusesCachedIndexUntilScryfallPublishesANewerFile() async throws {
        let gz = try BulkFixture.gzip(Data([BulkFixture.card("a", set: "neo", number: "1"),
                                             BulkFixture.card("b", set: "dmu", number: "1")].joined(separator: "\n").utf8))
        ScryfallBulkTestProtocol.stub(metadataSize: gz.count, archive: gz)
        _ = try await source().entries(for: set("neo"))
        ScryfallBulkTestProtocol.reset()
        ScryfallBulkTestProtocol.stub(metadataSize: gz.count, archive: gz)
        let reused = try await source().entries(for: set("dmu"))
        XCTAssertEqual(reused.map { $0.0.providerID }, ["b"])
        XCTAssertEqual(ScryfallBulkTestProtocol.requests(), [CatalogHealthMagicBulkSource.metadataURL.absoluteString],
                       "An unchanged file must not be downloaded again")

        let cacheRoot = directory.appendingPathComponent(CatalogHealthMagicBulkSource.cacheDirectoryName)
        let firstGeneration = try FileManager.default.contentsOfDirectory(atPath: cacheRoot.path)
        let newer = "2026-11-17T22:06:20.476+00:00"
        ScryfallBulkTestProtocol.reset()
        ScryfallBulkTestProtocol.stub(metadataSize: gz.count, archive: gz, updatedAt: newer)
        let refreshed = try await source().entries(for: set("neo"))
        XCTAssertEqual(refreshed.first?.1.retrievedAt, ScryfallBulkDataMetadata.parseTimestamp(newer))
        XCTAssertEqual(ScryfallBulkTestProtocol.requests().count, 2, "A newer file is downloaded")
        let secondGeneration = try FileManager.default.contentsOfDirectory(atPath: cacheRoot.path)
        XCTAssertEqual(secondGeneration.count, 1, "Only the newest generation is kept")
        XCTAssertNotEqual(secondGeneration, firstGeneration)
    }

    func testDamagedCacheIsRebuiltInsteadOfTrusted() async throws {
        let gz = try BulkFixture.gzip(Data(BulkFixture.card("a", set: "neo", number: "1").utf8))
        ScryfallBulkTestProtocol.stub(metadataSize: gz.count, archive: gz)
        _ = try await source().entries(for: set("neo"))
        let cacheRoot = directory.appendingPathComponent(CatalogHealthMagicBulkSource.cacheDirectoryName)
        let generation = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: cacheRoot.path).first)
        let spool = cacheRoot.appendingPathComponent(generation).appendingPathComponent("printings.jsonl")
        try Data("{}".utf8).write(to: spool)
        ScryfallBulkTestProtocol.reset()
        ScryfallBulkTestProtocol.stub(metadataSize: gz.count, archive: gz)
        let rebuilt = try await source().entries(for: set("neo"))
        XCTAssertEqual(rebuilt.map { $0.0.providerID }, ["a"])
        XCTAssertEqual(ScryfallBulkTestProtocol.requests().count, 2, "A damaged cache triggers a fresh download")
    }

    func testIncompleteDownloadDefersOnceWithoutRetrying() async throws {
        let gz = try BulkFixture.gzip(Data(BulkFixture.card("a", set: "neo", number: "1").utf8))
        ScryfallBulkTestProtocol.stub(metadataSize: gz.count + 5, archive: gz)
        let source = source()
        for _ in 0..<2 {
            do {
                _ = try await source.entries(for: set("neo"))
                XCTFail("A short download must not produce a report")
            } catch let failure as CatalogHealthScryfallFailure {
                XCTAssertTrue(failure.defersProvider)
                XCTAssertTrue(failure.reason.contains("incomplete"), failure.reason)
            }
        }
        XCTAssertEqual(ScryfallBulkTestProtocol.requests().count, 2, "The failure is remembered, not retried per set")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("ScryfallBulk-") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testMetadataRateLimitLocksTheSharedPacer() async throws {
        ScryfallBulkTestProtocol.stubRateLimit(retryAfter: "5")
        let pacer = ScryfallRequestPacer(searchSpacing: .zero, generalSpacing: .zero)
        do {
            _ = try await source(pacer: pacer).entries(for: set("neo"))
            XCTFail("Expected deferral")
        } catch let failure as CatalogHealthScryfallFailure {
            XCTAssertTrue(failure.defersProvider)
            XCTAssertEqual(failure.httpStatus, 429)
        }
        let remaining = await pacer.lockoutRemaining
        XCTAssertGreaterThan(try XCTUnwrap(remaining), 29)
    }
}

/// The on-device Magic price table: built from local fixtures only.
final class MagicOfflinePriceTableTests: XCTestCase {
    private var directory: URL!
    private let updatedAt = Date(timeIntervalSince1970: 1_796_000_000.123)
    private let ids = (0..<6).map { _ in UUID().uuidString.lowercased() }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MagicPriceTableTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func card(_ id: String, usd: Any = NSNull(), foil: Any = NSNull(), etched: Any = NSNull(),
                      lang: String = "en", digital: Bool = false, games: [String] = ["paper"]) -> String {
        let object: [String: Any] = [
            "object": "card", "id": id, "name": "Card \(id)", "set": "neo", "set_name": "NEO",
            "collector_number": "1", "lang": lang, "digital": digital, "games": games,
            "finishes": ["nonfoil", "foil", "etched"],
            "prices": ["usd": usd, "usd_foil": foil, "usd_etched": etched, "eur": "9.99", "tix": "0.02"],
            "oracle_text": "Fields pricing does not need are skipped.",
        ]
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private func archive(_ lines: [String], name: String = "bulk.jsonl.gz") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try BulkFixture.gzip(Data(lines.joined(separator: "\n").utf8)).write(to: url)
        return url
    }

    private var fixtureLines: [String] {
        [
            card(ids[0], usd: "1.25", foil: "3.50"),
            card(ids[1], usd: "1234.56", etched: "0.10"),
            card(ids[2]),                                      // no USD price: no row
            card(ids[3], usd: "2.00", lang: "ja"),             // not English
            card(ids[4], usd: "2.00", digital: true),          // digital
            card(ids[5], usd: "2.00", games: ["arena"]),       // not paper
        ]
    }

    func testTableKeepsEnglishPaperPricesAndReadsBackExactAmounts() throws {
        let destination = directory.appendingPathComponent("table/prices-v1.bin")
        let result = try MagicOfflinePriceTable.build(gzipFile: archive(fixtureLines), updatedAt: updatedAt,
                                                      destination: destination)
        XCTAssertEqual(result, .init(printingCount: 3, pricedCount: 2,
                                     byteCount: MagicOfflinePriceTable.headerSize + 2 * MagicOfflinePriceTable.rowSize))
        let table = try XCTUnwrap(MagicOfflinePriceTable(contentsOf: destination))
        XCTAssertEqual(table.rowCount, 2)
        XCTAssertEqual(table.updatedAt.timeIntervalSince1970, 1_796_000_000.123, accuracy: 0.0005)
        let first = try XCTUnwrap(table.prices(for: ids[0].uppercased()))
        XCTAssertEqual(first.usd, "1.25")
        XCTAssertEqual(first.usdFoil, "3.50")
        XCTAssertNil(first.usdEtched, "A missing amount stays missing, never zero")
        let second = try XCTUnwrap(table.prices(for: ids[1]))
        XCTAssertEqual(second.usd, "1234.56")
        XCTAssertNil(second.usdFoil)
        XCTAssertEqual(second.usdEtched, "0.10")
        for excluded in ids[2...] { XCTAssertNil(table.prices(for: excluded)) }
        XCTAssertNil(table.prices(for: "not-a-uuid"))
    }

    func testManyRowsAreFoundByBinarySearch() throws {
        let many = (0..<5_000).map { index in (UUID().uuidString.lowercased(), index) }
        let lines = many.map { card($0.0, usd: MagicOfflinePriceTable.format(cents: UInt32($0.1 + 1))) }
        let destination = directory.appendingPathComponent("prices-v1.bin")
        _ = try MagicOfflinePriceTable.build(gzipFile: archive(lines), updatedAt: updatedAt, destination: destination)
        let table = try XCTUnwrap(MagicOfflinePriceTable(contentsOf: destination))
        for (id, index) in many {
            XCTAssertEqual(table.prices(for: id)?.usd, MagicOfflinePriceTable.format(cents: UInt32(index + 1)))
        }
    }

    func testCentsRejectUnreadableNegativeAndOversizedAmounts() {
        XCTAssertEqual(MagicOfflinePriceTable.cents("0.01"), 1)
        XCTAssertEqual(MagicOfflinePriceTable.cents("12"), 1_200)
        XCTAssertEqual(MagicOfflinePriceTable.cents("1.005"), 101)
        for bad in [nil, "", "abc", "-1.00", "99999999999.00"] {
            XCTAssertEqual(MagicOfflinePriceTable.cents(bad), MagicOfflinePriceTable.noPrice, String(describing: bad))
        }
        XCTAssertEqual(MagicOfflinePriceTable.format(cents: 5), "0.05")
    }

    func testFailedOrInterruptedBuildKeepsTheEarlierTable() throws {
        let destination = directory.appendingPathComponent("prices-v1.bin")
        _ = try MagicOfflinePriceTable.build(gzipFile: archive(fixtureLines), updatedAt: updatedAt,
                                             destination: destination)
        let good = try BulkFixture.gzip(Data(fixtureLines.joined(separator: "\n").utf8))
        let truncated = directory.appendingPathComponent("truncated.gz")
        try good.dropLast(12).write(to: truncated)
        XCTAssertThrowsError(try MagicOfflinePriceTable.build(gzipFile: truncated, updatedAt: .now,
                                                              destination: destination))
        let repeated = try archive([card(ids[0], usd: "1"), card(ids[0].uppercased(), usd: "1")], name: "dup.gz")
        XCTAssertThrowsError(try MagicOfflinePriceTable.build(gzipFile: repeated, updatedAt: .now,
                                                              destination: destination))
        XCTAssertThrowsError(try MagicOfflinePriceTable.build(gzipFile: archive(fixtureLines, name: "again.gz"),
                                                              updatedAt: .now, destination: destination,
                                                              shouldContinue: { false })) { error in
            XCTAssertTrue(error is CancellationError)
        }
        let table = try XCTUnwrap(MagicOfflinePriceTable(contentsOf: destination))
        XCTAssertEqual(table.updatedAt.timeIntervalSince1970, updatedAt.timeIntervalSince1970, accuracy: 0.0005)
        XCTAssertEqual(table.prices(for: ids[0])?.usd, "1.25")
    }

    // MARK: Background step

    private let wifi = OfflinePrefetchConditions(isNetworkSatisfied: true, isExpensive: false,
                                                 isConstrained: false, isLowPowerMode: false)

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var _downloads: [Data?] = []
        private var _continues = true
        private var _checksAllowed: Int?
        var downloads: [Data?] { lock.withLock { _downloads } }
        var continues: Bool {
            get { lock.withLock { _continues } }
            set { lock.withLock { _continues = newValue } }
        }
        /// After this many `shouldContinue` checks, every check answers false.
        var checksAllowed: Int? {
            get { lock.withLock { _checksAllowed } }
            set { lock.withLock { _checksAllowed = newValue } }
        }
        func recordDownload(_ resume: Data?) { lock.withLock { _downloads.append(resume) } }
        func check() -> Bool {
            lock.withLock {
                guard let remaining = _checksAllowed else { return _continues }
                _checksAllowed = remaining - 1
                return remaining > 0 && _continues
            }
        }
    }

    private func feed(archive gz: Data, host: String = "data.scryfall.io", calls: Calls,
                      updatedAt: Date? = nil, servedBytes: Data? = nil,
                      download: (@Sendable (Data?) throws -> Void)? = nil) -> MagicBulkPriceFeed {
        let metadata = ScryfallBulkDataMetadata(
            type: "default_cards", updatedAt: updatedAt ?? self.updatedAt,
            downloadURL: URL(string: "https://\(host)/default-cards/test.jsonl.gz")!, compressedSize: gz.count)
        let scratch = directory!
        return MagicBulkPriceFeed(metadata: { metadata }, download: { _, resume in
            calls.recordDownload(resume)
            try download?(resume)
            // Stands in for the system's temporary download folder.
            let file = scratch.appendingPathComponent("system-tmp/download-\(UUID().uuidString).gz")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try (servedBytes ?? gz).write(to: file)
            return file
        })
    }

    @MainActor
    private func run(_ feed: MagicBulkPriceFeed, calls: Calls, enabled: Bool = true,
                     conditions: OfflinePrefetchConditions? = nil, usedBytes: Int = 0,
                     tableReserveBytes: Int = MagicBulkPricePrefetcher.tableReserveBytes) async -> OfflinePrefetchRunSummary {
        let conditions = conditions ?? wifi
        return await MagicBulkPricePrefetcher.run(
            directory: directory.appendingPathComponent("MagicOfflinePrices"), feed: feed, isEnabled: enabled,
            conditions: { conditions }, replaceableBytes: { usedBytes }, tableReserveBytes: tableReserveBytes,
            shouldContinue: { calls.check() })
    }

    private var tableURL: URL {
        directory.appendingPathComponent("MagicOfflinePrices/\(MagicOfflinePriceTable.fileName)")
    }
    private var workURL: URL { directory.appendingPathComponent("MagicOfflinePrices/download") }

    @MainActor
    func testRunBuildsTheTableDeletesTheBulkFileAndSkipsACurrentTable() async throws {
        let gz = try BulkFixture.gzip(Data(fixtureLines.joined(separator: "\n").utf8))
        let calls = Calls()
        let summary = await run(feed(archive: gz, calls: calls), calls: calls)
        XCTAssertEqual(summary.stopReason, .finished)
        XCTAssertEqual(summary.downloadedBytes, gz.count)
        XCTAssertEqual(summary.tablePrintings, 2)
        XCTAssertEqual(summary.tableCapturedAt, updatedAt)
        XCTAssertNotNil(MagicOfflinePriceTable(contentsOf: tableURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: workURL.path), "The bulk file must not be kept")

        let before = try FileManager.default.attributesOfItem(atPath: tableURL.path)
        let again = await run(feed(archive: gz, calls: calls), calls: calls)
        XCTAssertEqual(again.stopReason, .finished)
        XCTAssertEqual(again.currentGroups, 1)
        XCTAssertEqual(again.downloadedGroups, 0)
        XCTAssertEqual(again.downloadedBytes, 0)
        XCTAssertEqual(calls.downloads.count, 1, "A table for the same updated_at is not downloaded again")
        let after = try FileManager.default.attributesOfItem(atPath: tableURL.path)
        XCTAssertEqual(after[.systemFileNumber] as? Int, before[.systemFileNumber] as? Int,
                       "An unchanged snapshot is not ingested again")
        XCTAssertEqual(after[.modificationDate] as? Date, before[.modificationDate] as? Date)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workURL.path))
    }

    private func largeFixture(_ count: Int) throws -> Data {
        try BulkFixture.gzip(Data((0..<count).map { index in
            card(UUID().uuidString.lowercased(), usd: MagicOfflinePriceTable.format(cents: UInt32(index + 1)),
                 foil: MagicOfflinePriceTable.format(cents: UInt32(index + 7)))
        }.joined(separator: "\n").utf8))
    }

    /// Footprint the update adds above the measured start: the work folder,
    /// the table folder and the stand-in for the system's download folder.
    private static func footprint(_ directory: URL) -> Int {
        OfflineAvailabilityReport.allocatedBytes(at: directory.appendingPathComponent("MagicOfflinePrices"))
            + OfflineAvailabilityReport.allocatedBytes(at: directory.appendingPathComponent("system-tmp"))
    }

    private final class PeakSampler: @unchecked Sendable {
        private let lock = NSLock()
        private var peak = 0
        private var running = true
        private var done = false
        var value: Int { lock.withLock { peak } }
        var finished: Bool { lock.withLock { done } }
        func start(measuring measure: @escaping @Sendable () -> Int) {
            Thread {
                while self.lock.withLock({ self.running }) {
                    let now = measure()
                    self.lock.withLock { self.peak = max(self.peak, now) }
                }
                self.lock.withLock { self.done = true }
            }.start()
        }
        func stop() { lock.withLock { running = false } }
    }

    @MainActor
    func testPeakStorageOfAReplacementStaysInsideTheCharge() async throws {
        let calls = Calls()
        let first = try largeFixture(3_000)
        let initial = await run(feed(archive: first, calls: calls), calls: calls)
        XCTAssertEqual(initial.stopReason, .finished)
        let tableBytes = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: tableURL.path)[.size] as? Int)

        // A newer snapshot replaces the table. The reserve is cut to twice
        // the table so the bulk file dominates the charge.
        let second = try largeFixture(3_000)
        let reserve = 2 * tableBytes + 64 * 1_024
        let charge = second.count * MagicBulkPricePrefetcher.overheadFactor + reserve
        let root = directory!
        let baseline = Self.footprint(root)
        let used = OfflineAvailabilityReport.ReplaceableStorage.budgetBytes
            - MagicBulkPricePrefetcher.budgetMarginBytes - charge
        let peak = PeakSampler()
        peak.start { Self.footprint(root) }
        let summary = await run(feed(archive: second, calls: calls, updatedAt: updatedAt.addingTimeInterval(86_400)),
                                calls: calls, usedBytes: used, tableReserveBytes: reserve)
        peak.stop()
        while !peak.finished { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(summary.stopReason, .finished, "A charge that exactly fits must be allowed")
        XCTAssertGreaterThan(peak.value - baseline, second.count / 2, "The sampler saw the bulk file")
        XCTAssertLessThanOrEqual(peak.value - baseline, charge, "Peak use stays inside what was charged")
        XCTAssertLessThan(Self.footprint(root) - baseline, 64 * 1_024, "Only the replaced table remains afterwards")
        // One byte less room than the next update's charge is refused.
        let third = try largeFixture(10)
        let thirdUsed = OfflineAvailabilityReport.ReplaceableStorage.budgetBytes
            - MagicBulkPricePrefetcher.budgetMarginBytes
            - (third.count * MagicBulkPricePrefetcher.overheadFactor + reserve) + 1
        let short = await run(feed(archive: third, calls: calls, updatedAt: updatedAt.addingTimeInterval(2 * 86_400)),
                              calls: calls, usedBytes: thirdUsed, tableReserveBytes: reserve)
        XCTAssertEqual(short.stopReason, .storageBudget)
    }

    @MainActor
    func testFailedOrInterruptedUpdatesKeepThePreviousTable() async throws {
        let calls = Calls()
        let original = try BulkFixture.gzip(Data(fixtureLines.joined(separator: "\n").utf8))
        _ = await run(feed(archive: original, calls: calls), calls: calls)
        func assertOriginalTable(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            let table = MagicOfflinePriceTable(contentsOf: tableURL)
            XCTAssertEqual(table?.rowCount, 2, label, file: file, line: line)
            XCTAssertEqual(table?.prices(for: ids[0])?.usdFoil, "3.50", label, file: file, line: line)
            XCTAssertEqual(table.map { $0.updatedAt.timeIntervalSince1970 } ?? 0, updatedAt.timeIntervalSince1970,
                           accuracy: 0.0005, label, file: file, line: line)
        }
        let newer = updatedAt.addingTimeInterval(86_400)
        let update = try largeFixture(2_500)

        let offline = await run(feed(archive: update, calls: calls, updatedAt: newer) { _ in
            throw URLError(.notConnectedToInternet)
        }, calls: calls)
        XCTAssertEqual(offline.stopReason, .feedUnavailable)
        assertOriginalTable("download failed")

        let short = await run(feed(archive: update, calls: calls, updatedAt: newer,
                                   servedBytes: update.dropLast(100)), calls: calls)
        XCTAssertEqual(short.stopReason, .feedUnavailable)
        assertOriginalTable("short download")

        var damaged = update
        damaged.replaceSubrange(200..<260, with: Data(repeating: 0x41, count: 60))
        let corrupt = await run(feed(archive: damaged, calls: calls, updatedAt: newer), calls: calls)
        XCTAssertEqual(corrupt.stopReason, .feedUnavailable)
        assertOriginalTable("damaged archive")
        XCTAssertFalse(FileManager.default.fileExists(atPath: workURL.path), "A damaged file is not kept")

        // Download completes, then the app comes forward mid-ingestion.
        calls.continues = true
        let downloaded = await run(feed(archive: update, calls: calls, updatedAt: newer) { _ in
            calls.continues = false
        }, calls: calls)
        XCTAssertEqual(downloaded.stopReason, .preempted)
        calls.continues = true
        calls.checksAllowed = 2 // start of run and before ingestion; the 2,000th record stops it
        let interrupted = await run(feed(archive: update, calls: calls, updatedAt: newer), calls: calls)
        XCTAssertEqual(interrupted.stopReason, .preempted)
        assertOriginalTable("interrupted ingestion")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: workURL.path).count, 1,
                       "The downloaded file waits for the next run")

        calls.checksAllowed = nil
        let downloadsBefore = calls.downloads.count
        let resumed = await run(feed(archive: update, calls: calls, updatedAt: newer), calls: calls)
        XCTAssertEqual(resumed.stopReason, .finished)
        XCTAssertEqual(calls.downloads.count, downloadsBefore, "Resumed from the downloaded file")
        XCTAssertEqual(MagicOfflinePriceTable(contentsOf: tableURL)?.rowCount, 2_500)
    }

    @MainActor
    func testRunStopsForSwitchNetworkBudgetAndForeignHost() async throws {
        let gz = try BulkFixture.gzip(Data(fixtureLines.joined(separator: "\n").utf8))
        let calls = Calls()
        let off = await run(feed(archive: gz, calls: calls), calls: calls, enabled: false)
        XCTAssertEqual(off.stopReason, .disabled)
        var cellular = wifi
        cellular.isExpensive = true
        let onCellular = await run(feed(archive: gz, calls: calls), calls: calls, conditions: cellular)
        XCTAssertEqual(onCellular.stopReason, .conditions)
        var lowPower = wifi
        lowPower.isLowPowerMode = true
        let inLowPower = await run(feed(archive: gz, calls: calls), calls: calls, conditions: lowPower)
        XCTAssertEqual(inLowPower.stopReason, .conditions)
        // Exactly one byte short of the download charge plus table room.
        let needed = gz.count * MagicBulkPricePrefetcher.overheadFactor + MagicBulkPricePrefetcher.tableReserveBytes
        let used = OfflineAvailabilityReport.ReplaceableStorage.budgetBytes - MagicBulkPricePrefetcher.budgetMarginBytes
            - needed + 1
        let full = await run(feed(archive: gz, calls: calls), calls: calls, usedBytes: used)
        XCTAssertEqual(full.stopReason, .storageBudget)
        let foreign = await run(feed(archive: gz, host: "example.com", calls: calls), calls: calls)
        XCTAssertEqual(foreign.stopReason, .feedUnavailable)
        XCTAssertTrue(calls.downloads.isEmpty)
        XCTAssertNil(MagicOfflinePriceTable(contentsOf: tableURL))
    }

    // MARK: Activation requirements

    private var limit: Int {
        OfflineAvailabilityReport.ReplaceableStorage.budgetBytes - MagicBulkPricePrefetcher.budgetMarginBytes
    }

    private func generationFile(_ suffix: String, updatedAt date: Date? = nil) -> URL {
        workURL.appendingPathComponent("\(MagicOfflinePriceTable.milliseconds(date ?? updatedAt)).\(suffix)")
    }

    /// A download that runs until it is cancelled, then hands back resume data.
    private func waitingFeed(archive gz: Data, calls: Calls, resumeData: Data) -> MagicBulkPriceFeed {
        let metadata = ScryfallBulkDataMetadata(
            type: "default_cards", updatedAt: updatedAt,
            downloadURL: URL(string: "https://data.scryfall.io/default-cards/test.jsonl.gz")!, compressedSize: gz.count)
        return MagicBulkPriceFeed(metadata: { metadata }, download: { _, resume in
            calls.recordDownload(resume)
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            throw URLError(.cancelled, userInfo: [NSURLSessionDownloadTaskResumeData: resumeData])
        })
    }

    /// Requirements 1 and 2 during the download: a change of network or
    /// power, or storage growth elsewhere, stops the download cleanly and
    /// keeps its resume data.
    @MainActor
    func testConditionsOrStorageChangeDuringTheDownloadStopsAndKeepsResumeData() async throws {
        let gz = try BulkFixture.gzip(Data(fixtureLines.joined(separator: "\n").utf8))
        let resumeData = Data("resume-here".utf8)
        var lowPower = wifi
        lowPower.isLowPowerMode = true
        let limit = self.limit
        let cases: [(String, PrefetchGuardScript, OfflinePrefetchRunSummary.StopReason)] = [
            // Start of run and the download check pass; the first watch check sees Low Power Mode.
            ("Low Power Mode", PrefetchGuardScript(conditions: { [wifi] in $0 <= 2 ? wifi : lowPower }), .conditions),
            // The download check passes; then other work fills the budget.
            ("storage", PrefetchGuardScript(bytes: { $0 <= 1 ? 0 : limit }), .storageBudget),
        ]
        for (label, script, reason) in cases {
            try? FileManager.default.removeItem(at: workURL)
            let calls = Calls()
            let summary = await MagicBulkPricePrefetcher.run(
                directory: directory.appendingPathComponent("MagicOfflinePrices"),
                feed: waitingFeed(archive: gz, calls: calls, resumeData: resumeData), isEnabled: true,
                conditions: { script.nextConditions() }, replaceableBytes: { script.nextBytes() },
                guardInterval: .milliseconds(20), shouldContinue: { calls.check() })
            XCTAssertEqual(summary.stopReason, reason, label)
            XCTAssertEqual(try? Data(contentsOf: generationFile("resume")), resumeData, "\(label): resume data is kept")
            XCTAssertNil(MagicOfflinePriceTable(contentsOf: tableURL), label)
        }

        let calls = Calls()
        let resumed = await run(feed(archive: gz, calls: calls), calls: calls)
        XCTAssertEqual(resumed.stopReason, .finished)
        XCTAssertEqual(calls.downloads, [resumeData], "The next run resumes the interrupted download")
    }

    private final class IngestionTrip: @unchecked Sendable {
        private let lock = NSLock()
        private var tripped = false
        private var checksAfterTrip = 0
        private var blocked = false
        var isTripped: Bool { lock.withLock { tripped } }
        func noteCheck() { lock.withLock { if tripped { checksAfterTrip += 1 } } }
        /// Called off the main thread from ingestion: trips once, then waits
        /// until the run's watcher has checked again.
        func tripAndWait() {
            let first = lock.withLock { () -> Bool in
                guard !blocked else { return false }
                blocked = true
                tripped = true
                return true
            }
            guard first else { return }
            let deadline = Date.now.addingTimeInterval(5)
            while lock.withLock({ checksAfterTrip }) < 1, Date.now < deadline { Thread.sleep(forTimeInterval: 0.005) }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// Requirements 1 and 2 during ingestion: the watcher's periodic check
    /// stops the build; the downloaded file stays for the next run.
    @MainActor
    func testConditionsOrStorageChangeDuringIngestionStopsAndKeepsTheDownload() async throws {
        let update = try largeFixture(2_500)
        var cellular = wifi
        cellular.isExpensive = true
        let limit = self.limit
        for reason in [OfflinePrefetchRunSummary.StopReason.conditions, .storageBudget] {
            try? FileManager.default.removeItem(at: workURL)
            let trip = IngestionTrip()
            let calls = Calls()
            let wifi = self.wifi
            let summary = await MagicBulkPricePrefetcher.run(
                directory: directory.appendingPathComponent("MagicOfflinePrices"),
                feed: feed(archive: update, calls: calls), isEnabled: true,
                conditions: {
                    trip.noteCheck()
                    return reason == .conditions && trip.isTripped ? cellular : wifi
                },
                replaceableBytes: { reason == .storageBudget && trip.isTripped ? limit : 0 },
                guardInterval: .milliseconds(5),
                shouldContinue: {
                    if !Thread.isMainThread { trip.tripAndWait() }
                    return true
                })
            XCTAssertEqual(summary.stopReason, reason)
            XCTAssertNil(MagicOfflinePriceTable(contentsOf: tableURL), "\(reason): no table from a stopped build")
            XCTAssertEqual(fileSize(generationFile("jsonl.gz")), update.count, "\(reason): the download is kept")
        }

        let calls = Calls()
        let resumed = await run(feed(archive: update, calls: calls), calls: calls)
        XCTAssertEqual(resumed.stopReason, .finished)
        XCTAssertTrue(calls.downloads.isEmpty, "Ingested from the kept file without downloading again")
        XCTAssertEqual(MagicOfflinePriceTable(contentsOf: tableURL)?.rowCount, 2_500)
    }

    private func fileSize(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
    }

    /// Requirement 2 at the replace: storage is measured once more, counting
    /// the new table's temporary copy and the replaced one.
    @MainActor
    func testStorageIsRemeasuredBeforeTheTableIsReplaced() async throws {
        let gz = try BulkFixture.gzip(Data(fixtureLines.joined(separator: "\n").utf8))
        let tableBytes = MagicOfflinePriceTable.headerSize + 2 * MagicOfflinePriceTable.rowSize
        let limit = self.limit
        // Download check, then the ingestion check pass; the replace check is one byte short.
        let script = PrefetchGuardScript(bytes: { $0 <= 2 ? 0 : limit - 2 * tableBytes + 1 })
        let calls = Calls()
        let summary = await MagicBulkPricePrefetcher.run(
            directory: directory.appendingPathComponent("MagicOfflinePrices"), feed: feed(archive: gz, calls: calls),
            isEnabled: true, conditions: { script.nextConditions() }, replaceableBytes: { script.nextBytes() },
            shouldContinue: { calls.check() })
        XCTAssertEqual(summary.stopReason, .storageBudget)
        XCTAssertEqual(script.bytesCalls, 3)
        XCTAssertNil(MagicOfflinePriceTable(contentsOf: tableURL))
        XCTAssertEqual(fileSize(generationFile("jsonl.gz")), gz.count, "The download is kept")

        let fits = PrefetchGuardScript(bytes: { $0 <= 2 ? 0 : limit - 2 * tableBytes })
        let next = await MagicBulkPricePrefetcher.run(
            directory: directory.appendingPathComponent("MagicOfflinePrices"), feed: feed(archive: gz, calls: calls),
            isEnabled: true, conditions: { fits.nextConditions() }, replaceableBytes: { fits.nextBytes() },
            shouldContinue: { calls.check() })
        XCTAssertEqual(next.stopReason, .finished, "Exactly enough room is allowed")
        XCTAssertEqual(calls.downloads.count, 1)
    }

    /// Requirement 3: an older Scryfall snapshot never replaces a newer table.
    @MainActor
    func testAnOlderSnapshotNeverReplacesANewerTable() async throws {
        let gz = try BulkFixture.gzip(Data(fixtureLines.joined(separator: "\n").utf8))
        let calls = Calls()
        _ = await run(feed(archive: gz, calls: calls), calls: calls)
        let older = await run(feed(archive: try largeFixture(10), calls: calls,
                                   updatedAt: updatedAt.addingTimeInterval(-86_400)), calls: calls)
        XCTAssertEqual(older.stopReason, .superseded)
        XCTAssertEqual(calls.downloads.count, 1, "An older snapshot is not downloaded")
        XCTAssertEqual(MagicOfflinePriceTable(contentsOf: tableURL)?.rowCount, 2)

        // A newer table lands while this run downloads; the replace keeps it.
        let newest = updatedAt.addingTimeInterval(2 * 86_400)
        let newestTable = try XCTUnwrap(MagicOfflinePriceTable.encoded([ids[0]: ScryfallPrices(usd: "9.99", usdFoil: nil, usdEtched: nil)],
                                                                       updatedAt: newest))
        let tableURL = self.tableURL
        let raced = await run(feed(archive: try largeFixture(20), calls: calls,
                                   updatedAt: updatedAt.addingTimeInterval(86_400)) { _ in
            try newestTable.write(to: tableURL, options: .atomic)
        }, calls: calls)
        XCTAssertEqual(raced.stopReason, .superseded)
        let kept = try XCTUnwrap(MagicOfflinePriceTable(contentsOf: tableURL))
        XCTAssertEqual(MagicOfflinePriceTable.milliseconds(kept.updatedAt), MagicOfflinePriceTable.milliseconds(newest))
        XCTAssertEqual(kept.prices(for: ids[0])?.usd, "9.99")
        XCTAssertEqual(raced.tableCapturedAt, kept.updatedAt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workURL.path), "The older download is not kept")
    }

    func testBuildRefusesToReplaceANewerTableButAcceptsTheSameSnapshot() throws {
        let destination = directory.appendingPathComponent("prices-v1.bin")
        _ = try MagicOfflinePriceTable.build(gzipFile: archive(fixtureLines), updatedAt: updatedAt,
                                             destination: destination)
        let older = updatedAt.addingTimeInterval(-1)
        XCTAssertThrowsError(try MagicOfflinePriceTable.build(
            gzipFile: archive([card(ids[0], usd: "7.00")], name: "older.gz"), updatedAt: older,
            destination: destination)) { error in
            XCTAssertTrue(error is MagicOfflinePriceTable.NewerTableError)
        }
        XCTAssertEqual(MagicOfflinePriceTable(contentsOf: destination)?.prices(for: ids[0])?.usd, "1.25")
        // The same snapshot, read back at millisecond precision, is not "newer".
        _ = try MagicOfflinePriceTable.build(gzipFile: archive([card(ids[0], usd: "7.00")], name: "same.gz"),
                                             updatedAt: updatedAt, destination: destination)
        XCTAssertEqual(MagicOfflinePriceTable(contentsOf: destination)?.prices(for: ids[0])?.usd, "7.00")
    }

    @MainActor
    func testInterruptedDownloadResumesFromItsResumeData() async throws {
        let gz = try BulkFixture.gzip(Data(fixtureLines.joined(separator: "\n").utf8))
        let calls = Calls()
        let resumeData = Data("resume-here".utf8)
        let interrupted = feed(archive: gz, calls: calls) { _ in
            calls.continues = false
            throw URLError(.cancelled, userInfo: [NSURLSessionDownloadTaskResumeData: resumeData])
        }
        let first = await run(interrupted, calls: calls)
        XCTAssertEqual(first.stopReason, .preempted)
        XCTAssertNil(MagicOfflinePriceTable(contentsOf: tableURL))

        calls.continues = true
        let second = await run(feed(archive: gz, calls: calls), calls: calls)
        XCTAssertEqual(second.stopReason, .finished)
        XCTAssertEqual(calls.downloads, [nil, resumeData])
        XCTAssertFalse(FileManager.default.fileExists(atPath: workURL.path))
    }

    @MainActor
    func testFileDownloadedBeforeAnInterruptionIsIngestedWithoutDownloadingAgain() async throws {
        let gz = try BulkFixture.gzip(Data(fixtureLines.joined(separator: "\n").utf8))
        let calls = Calls()
        let first = await run(feed(archive: gz, calls: calls) { _ in calls.continues = false }, calls: calls)
        XCTAssertEqual(first.stopReason, .preempted)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: workURL.path).count, 1,
                       "The finished download waits for the next run")

        calls.continues = true
        // Only the table room is charged once the file is already measured.
        let used = OfflineAvailabilityReport.ReplaceableStorage.budgetBytes - MagicBulkPricePrefetcher.budgetMarginBytes
            - MagicBulkPricePrefetcher.tableReserveBytes
        let second = await run(feed(archive: gz, calls: calls), calls: calls, usedBytes: used)
        XCTAssertEqual(second.stopReason, .finished)
        XCTAssertEqual(calls.downloads.count, 1)
        XCTAssertEqual(MagicOfflinePriceTable(contentsOf: tableURL)?.rowCount, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workURL.path))
    }

    func testRunSummarySavedBeforeTableFieldsStillDecodes() throws {
        let old = #"{"finishedAt":0,"stopReason":"finished","downloadedGroups":1,"downloadedBytes":2,"currentGroups":3,"skippedInUse":0,"failedGroups":0}"#
        let summary = try JSONDecoder().decode(OfflinePrefetchRunSummary.self, from: Data(old.utf8))
        XCTAssertNil(summary.tablePrintings)
        XCTAssertNil(summary.tableCapturedAt)
        XCTAssertTrue(OfflineAvailabilityReport.replaceableLocations
            .contains { $0.path == "Application Support/\(MagicOfflinePriceTable.directoryName)" })
        XCTAssertFalse(OfflinePrefetchSource.magicBulkPrices.isEnabled(in: .main))
    }

    // MARK: Adapter

    private func magicCard(_ id: String) throws -> IdentifiedCard {
        .magic(try JSONDecoder().decode(ScryfallCard.self, from: Data(card(id, usd: "99.00").utf8)))
    }

    func testAdapterPricesTheFinishFromTheTableDatedByTheBulkFile() async throws {
        let destination = directory.appendingPathComponent("prices-v1.bin")
        _ = try MagicOfflinePriceTable.build(gzipFile: archive(fixtureLines), updatedAt: updatedAt,
                                             destination: destination)
        let adapter = MagicPriceAdapter(offlineTable: MagicOfflinePriceTableStore(url: destination))
        let foil = await adapter.offlineQuote(for: try magicCard(ids[0]), variant: .foil)
        guard case let .price(price)? = foil else { return XCTFail("Expected a table price") }
        XCTAssertEqual(price.unitMarketPriceUSD, 3.5)
        XCTAssertEqual(price.source, .scryfall)
        XCTAssertEqual(price.sourceVariantID, "usd_foil")
        XCTAssertEqual(price.fetchedAt.timeIntervalSince1970, updatedAt.timeIntervalSince1970, accuracy: 0.0005,
                       "Age is measured from the bulk file, not from when the table was read")
        let nonfoil = await adapter.offlineQuote(for: try magicCard(ids[0]), variant: .nonfoil)
        XCTAssertEqual(nonfoil?.usablePrice?.unitMarketPriceUSD, 1.25,
                       "The table amount replaces whatever the card object carried")
        let missingFinish = await adapter.offlineQuote(for: try magicCard(ids[0]), variant: .etched)
        XCTAssertNil(missingFinish, "No amount is not evidence that no market price exists")
        let unknown = await adapter.offlineQuote(for: try magicCard(UUID().uuidString), variant: .nonfoil)
        XCTAssertNil(unknown)
        let switchedOff = await MagicPriceAdapter(offlineTable: nil)
            .offlineQuote(for: try magicCard(ids[0]), variant: .foil)
        XCTAssertNil(switchedOff)
    }

    func testEachFinishReadsOnlyItsOwnPriceIncludingTreatedPrintings() async throws {
        let surge = UUID().uuidString.lowercased()
        let etchedOnly = UUID().uuidString.lowercased()
        let destination = directory.appendingPathComponent("prices-v1.bin")
        _ = try MagicOfflinePriceTable.build(gzipFile: archive([
            card(surge, usd: "1.00", foil: "7.25", etched: "3.10"),
            card(etchedOnly, etched: "12.00"),
        ]), updatedAt: updatedAt, destination: destination)
        let adapter = MagicPriceAdapter(offlineTable: MagicOfflinePriceTableStore(url: destination))
        let treated = IdentifiedCard.magic(try JSONDecoder().decode(ScryfallCard.self, from: Data("""
            {"id":"\(surge)","name":"Treated","set":"neo","set_name":"NEO","collector_number":"400",\
            "lang":"en","digital":false,"finishes":["nonfoil","foil","etched"],"promo_types":["surgefoil"],\
            "frame_effects":["showcase"],"prices":{"usd":"50.00","usd_foil":"50.00"}}
            """.utf8)))
        let expected: [(PhysicalVariant, Double, String)] = [
            (.nonfoil, 1.00, "usd"), (.foil, 7.25, "usd_foil"), (.etched, 3.10, "usd_etched"),
        ]
        for (variant, amount, field) in expected {
            let quote = await adapter.offlineQuote(for: treated, variant: variant)
            XCTAssertEqual(quote?.usablePrice?.unitMarketPriceUSD, amount, variant.id)
            XCTAssertEqual(quote?.usablePrice?.sourceVariantID, field, variant.id)
        }
        let etched = try magicCard(etchedOnly)
        let etchedQuote = await adapter.offlineQuote(for: etched, variant: .etched)
        XCTAssertEqual(etchedQuote?.usablePrice?.unitMarketPriceUSD, 12.00)
        for variant in [PhysicalVariant.nonfoil, .foil] {
            let borrowed = await adapter.offlineQuote(for: etched, variant: variant)
            XCTAssertNil(borrowed, "\(variant.id) must not borrow the etched price")
        }
        let noFinish = await adapter.offlineQuote(for: etched, variant: nil)
        XCTAssertNil(noFinish, "No finish chosen means no price field to read")
    }

    /// Measures the table for the real catalog. Runs only when
    /// TEST_RUNNER_MAGIC_BULK_FILE names a downloaded Default Cards file;
    /// TEST_RUNNER_MAGIC_TABLE_OUTPUT also keeps a copy of the table.
    func testMeasureRealCatalogTable() throws {
        guard let path = ProcessInfo.processInfo.environment["MAGIC_BULK_FILE"] else {
            throw XCTSkip("Set TEST_RUNNER_MAGIC_BULK_FILE to measure the real catalog")
        }
        let updated = ProcessInfo.processInfo.environment["MAGIC_BULK_UPDATED_AT"]
            .flatMap(ScryfallBulkDataMetadata.parseTimestamp) ?? .now
        let destination = directory.appendingPathComponent("prices-v1.bin")
        let started = Date()
        let result = try MagicOfflinePriceTable.build(gzipFile: URL(fileURLWithPath: path), updatedAt: updated,
                                                      destination: destination)
        let seconds = Date().timeIntervalSince(started)
        let allocated = OfflineAvailabilityReport.allocatedBytes(at: directory)
        let table = try XCTUnwrap(MagicOfflinePriceTable(contentsOf: destination))
        if let output = ProcessInfo.processInfo.environment["MAGIC_TABLE_OUTPUT"] {
            let target = URL(fileURLWithPath: output)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: destination, to: target)
        }
        print("MAGIC_TABLE_MEASURE printings=\(result.printingCount) rows=\(result.pricedCount) bytes=\(result.byteCount) allocated=\(allocated) seconds=\(String(format: "%.1f", seconds)) updatedAt=\(table.updatedAt.ISO8601Format())")
    }
}

private enum BulkFixture {
    static let updatedAt = "2026-11-16T22:06:20.476+00:00"
    static let downloadURL = "https://data.scryfall.io/default-cards/default-cards-20261116.jsonl.gz"

    static func card(_ id: String, set: String, number: String, lang: String = "en",
                     digital: Bool = false, games: [String] = ["paper"]) -> String {
        let object: [String: Any] = [
            "object": "card", "id": id, "name": "Card \(id)", "set": set, "set_name": set.uppercased(),
            "collector_number": number, "lang": lang, "digital": digital, "games": games,
            "finishes": ["nonfoil", "foil"], "prices": ["usd": "1.25", "usd_foil": NSNull()],
            "oracle_text": "Fields the app does not model are ignored.", "legalities": ["standard": "legal"],
        ]
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    static func gzip(_ input: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw ScryfallBulkDataError.corrupt("test deflate init")
        }
        defer { deflateEnd(&stream) }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1_024)
        var bytes = [UInt8](input)
        var status = Z_OK
        try bytes.withUnsafeMutableBufferPointer { inBuffer in
            stream.next_in = inBuffer.baseAddress
            stream.avail_in = uInt(inBuffer.count)
            repeat {
                let produced = buffer.withUnsafeMutableBufferPointer { out -> Int in
                    stream.next_out = out.baseAddress
                    stream.avail_out = uInt(out.count)
                    status = deflate(&stream, Z_FINISH)
                    return out.count - Int(stream.avail_out)
                }
                output.append(contentsOf: buffer[0..<produced])
            } while status == Z_OK
            guard status == Z_STREAM_END else { throw ScryfallBulkDataError.corrupt("test deflate \(status)") }
        }
        return output
    }
}

private final class ScryfallBulkTestProtocol: URLProtocol {
    private struct Reply { let status: Int; let headers: [String: String]; let body: Data }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]
    nonisolated(unsafe) private static var log: [String] = []

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScryfallBulkTestProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func reset() { lock.withLock { replies = [:]; log = [] } }
    static func requests() -> [String] { lock.withLock { log } }

    static func stub(metadataSize: Int, archive: Data, updatedAt: String = BulkFixture.updatedAt) {
        let metadata: [String: Any] = [
            "object": "bulk_data", "type": "default_cards", "updated_at": updatedAt,
            "jsonl_download_uri": BulkFixture.downloadURL, "compressed_size": metadataSize,
        ]
        let body = try! JSONSerialization.data(withJSONObject: metadata)
        lock.withLock {
            replies[CatalogHealthMagicBulkSource.metadataURL.absoluteString] =
                Reply(status: 200, headers: ["Content-Type": "application/json"], body: body)
            replies[BulkFixture.downloadURL] = Reply(status: 200, headers: ["Content-Type": "application/gzip"], body: archive)
        }
    }

    static func stubRateLimit(retryAfter: String) {
        lock.withLock {
            replies[CatalogHealthMagicBulkSource.metadataURL.absoluteString] =
                Reply(status: 429, headers: ["Retry-After": retryAfter], body: Data())
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.url?.absoluteString ?? ""
        let reply = Self.lock.withLock { () -> Reply? in
            Self.log.append(key)
            return Self.replies[key]
        } ?? Reply(status: 404, headers: [:], body: Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

// MARK: - Targeted price audit

final class CatalogPriceAuditTests: XCTestCase {
    @MainActor
    func testMagicAuditExaminesOnlyTheChosenSetAndListsOnlyPricingFailures() async throws {
        let browse = PriceAuditMagicFixture()
        var attempted: [String] = []
        let chosen = PriceAuditMagicFixture.set("second")
        let report = try await ActiveCatalogHealthCSV.makeDocument(
            runtimes: CardGameRuntimeContainer(runtimes: []), browse: browse,
            scope: .priceAudit(game: .magic, setID: chosen.catalogID),
            loadMagicSet: { set in
                attempted.append(set.providerID)
                let page = try await browse.cards(in: set, cursor: nil)
                let card = try XCTUnwrap(page.items.first)
                return [(card, try await browse.details(for: card))]
            }, progress: { _ in })
        XCTAssertEqual(attempted, ["second"])
        let rows = report.text.components(separatedBy: "\r\n").dropFirst().filter { !$0.isEmpty }
        XCTAssertTrue(rows.allSatisfy { $0.contains(",\"magic\",") }, "An audit examines one game")
        XCTAssertEqual(rows.filter { $0.hasPrefix("\"audit_scope\"") }.count, 1)
        XCTAssertFalse(rows.contains { $0.hasPrefix("\"card\"") })
        let failures = rows.filter { $0.hasPrefix("\"price_failure\"") }
        XCTAssertEqual(failures.count, 1)
        let failure = try XCTUnwrap(failures.first)
        XCTAssertTrue(failure.contains("\"etched\""))
        XCTAssertTrue(failure.contains("NO_USD_QUOTE"))
        XCTAssertFalse(failure.contains("MARKET_PRODUCT_ID_MISSING"),
                       "Marketplace identity evidence belongs to the full report")
        XCTAssertTrue(failure.contains("CATALOG_NOTICE") == false)
        XCTAssertEqual(ActiveCatalogHealthCSV.auditFilename(for: .priceAudit(game: .magic, setID: chosen.catalogID), set: chosen),
                       "ScanStash Price Audit - \(CardGame.magic.label) - SECOND")
        XCTAssertEqual(ActiveCatalogHealthCSV.auditFilename(for: .fullCatalog(checkPrices: false), set: nil),
                       "ScanStash Active Catalog Health")
    }

    @MainActor
    func testAuditForAnInactiveSetReportsItInsteadOfAnEmptySuccess() async throws {
        let report = try await ActiveCatalogHealthCSV.makeDocument(
            runtimes: CardGameRuntimeContainer(runtimes: []), browse: PriceAuditMagicFixture(),
            scope: .priceAudit(game: .magic, setID: .init(game: .magic, providerID: "retired")),
            loadMagicSet: { _ in XCTFail("No set should be enumerated"); return [] }, progress: { _ in })
        XCTAssertTrue(report.text.contains("AUDIT_SET_NOT_ACTIVE"))
    }

    @MainActor
    func testAuditStopsAfterRepeatedProviderFailuresOrOneThrottleAndDefersTheRest() async throws {
        let reviewed = Array(PokemonM26Catalog.entries.prefix(5))
        XCTAssertEqual(reviewed.count, 5, "Bundled M26 reviewed products are required for this fixture")
        for (error, expectedCalls) in [(PriceQuoteError.providerUnavailable as Error, 3),
                                       (PokemonTCGCSVError.retryLater as Error, 1)] {
            let browse = PriceAuditPokemonFixture(reviewed: reviewed, priceError: error)
            let report = try await ActiveCatalogHealthCSV.makeDocument(
                runtimes: CardGameRuntimeContainer(runtimes: []), browse: browse,
                scope: .priceAudit(game: .pokemon, setID: nil), progress: { _ in })
            let calls = await browse.priceCalls
            XCTAssertEqual(calls.count, expectedCalls, "\(error)")
            XCTAssertFalse(calls.contains("unmapped"), "An unmapped card is never priced")
            XCTAssertFalse(calls.contains(PriceAuditPokemonFixture.productOnlyID),
                           "A product-level mapping without an approved finish lane is never priced")
            let rows = report.text.components(separatedBy: "\r\n")
            XCTAssertEqual(rows.filter { $0.hasPrefix("\"price_failure\"") }.count, expectedCalls)
            XCTAssertEqual(rows.filter { $0.hasPrefix("\"set_deferred\"") && $0.contains("PRICE_AUDIT_STOPPED") }.count, 1)
            let coverage = try XCTUnwrap(rows.first { $0.hasPrefix("\"set_coverage\"") })
            // 5 reviewed finishes: the unpriced remainder stays visible as unevaluated,
            // and the unmapped and product-only cards are counted as excluded.
            XCTAssertTrue(coverage.contains("\"5\",\"0\",\"\(expectedCalls)\",\"5\""), coverage)
            XCTAssertTrue(coverage.hasSuffix("\"2\""), coverage)
        }
    }

    @MainActor
    func testReviewedCardWhoseDetailsFailIsReportedNotExcluded() async throws {
        let entry = try XCTUnwrap(PokemonM26Catalog.entries.first)
        let browse = PriceAuditPokemonFixture(reviewed: [entry], priceError: PriceQuoteError.providerUnavailable,
                                              knowsFinish: false, includesUnmapped: false)
        let report = try await ActiveCatalogHealthCSV.makeDocument(
            runtimes: CardGameRuntimeContainer(runtimes: []), browse: browse,
            scope: .priceAudit(game: .pokemon, setID: PokemonM26Catalog.catalogSetID), progress: { _ in })
        let detailLoads = await browse.detailLoads
        XCTAssertEqual(detailLoads, 1)
        let rows = report.text.components(separatedBy: "\r\n")
        let failure = try XCTUnwrap(rows.first { $0.hasPrefix("\"price_failure\"") },
                                    "A failed lookup for an eligible card must be visible")
        XCTAssertTrue(failure.contains("PRICE_PROVIDER_UNAVAILABLE"), failure)
        let coverage = try XCTUnwrap(rows.first { $0.hasPrefix("\"set_coverage\"") })
        XCTAssertTrue(coverage.hasSuffix("\"0\""), "Nothing was excluded: \(coverage)")
    }

    func testPokemonScopeRequiresAReviewedFinishLane() throws {
        let entry = try XCTUnwrap(PokemonM26Catalog.entries.first)
        let summary = PriceAuditPokemonFixture.summary(for: entry, knowsFinish: true)
        var approved = ActiveCatalogHealthCSV.Evidence()
        approved.finish = entry.variant.id
        XCTAssertTrue(ActiveCatalogHealthCSV.isInPriceAuditScope(approved, summary: summary))
        var otherFinish = approved
        otherFinish.finish = entry.variant.id == "holo" ? "reverse" : "holo"
        XCTAssertFalse(ActiveCatalogHealthCSV.isInPriceAuditScope(otherFinish, summary: summary))
        // A product-level TCGCSV mapping names no finish lane, so its finishes stay
        // out of scope unless a reviewed product also approves that exact finish.
        let productOnly = try XCTUnwrap(PokemonTCGCSVMapping.entries.first { entry in
            let summary = CatalogCardSummary(game: .pokemon, providerID: entry.cardID,
                setID: .init(game: .pokemon, providerID: entry.setID), setName: "Set", setCode: "SET",
                name: entry.productName, collectorNumber: entry.printedNumber,
                thumbnailURL: nil, imageURL: nil, masterSetVariant: .holo)
            return PokemonReviewedMarketProduct.entry(for: summary, variantID: "holo") == nil
        })
        let productSummary = CatalogCardSummary(game: .pokemon, providerID: productOnly.cardID,
            setID: .init(game: .pokemon, providerID: productOnly.setID), setName: "Set", setCode: "SET",
            name: productOnly.productName, collectorNumber: productOnly.printedNumber,
            thumbnailURL: nil, imageURL: nil, masterSetVariant: .holo)
        var productFinish = ActiveCatalogHealthCSV.printingEvidence(for: productSummary, catalog: nil)[0]
        XCTAssertEqual(productFinish.mapping, "reviewed_product_finish_not_evaluated")
        productFinish.finish = "holo"
        XCTAssertFalse(ActiveCatalogHealthCSV.isInPriceAuditScope(productFinish, summary: productSummary))
        // An unreviewed card is never a candidate, even in a set with reviewed
        // products, so an audit never loads its provider details.
        let unreviewedInReviewedSet = CatalogCardSummary(game: .pokemon, providerID: "unreviewed",
            setID: PokemonM26Catalog.catalogSetID, setName: "M26", setCode: "M26",
            name: "Unreviewed", collectorNumber: "999", thumbnailURL: nil, imageURL: nil)
        XCTAssertFalse(ActiveCatalogHealthCSV.isPriceAuditCandidate(unreviewedInReviewedSet, findings: []))
        XCTAssertTrue(ActiveCatalogHealthCSV.isPriceAuditCandidate(
            PriceAuditPokemonFixture.summary(for: entry, knowsFinish: false), findings: []))
        // A set without reviewed products never loads provider details during an audit.
        let ordinary = CatalogCardSummary(game: .pokemon, providerID: "sv1-1",
            setID: .init(game: .pokemon, providerID: "sv1"), setName: "Scarlet & Violet", setCode: "SVI",
            name: "Pineco", collectorNumber: "1", thumbnailURL: nil, imageURL: nil)
        XCTAssertFalse(ActiveCatalogHealthCSV.isPriceAuditCandidate(ordinary, findings: []))
    }
}

private actor PriceAuditMagicFixture: BrowseCatalogProviding {
    static func set(_ id: String) -> CatalogSet {
        CatalogSet(catalogID: .init(game: .magic, providerID: id), name: id.capitalized, code: id.uppercased(),
                   logoURL: nil, symbolURL: nil, cardCount: 1, releaseDate: nil, sortRank: 0)
    }
    func sets(for game: CardGame) async throws -> [CatalogSet] {
        game == .magic ? [Self.set("first"), Self.set("second")] : []
    }
    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [.init(game: .magic, providerID: "printing-\(set.providerID)", setID: set.catalogID,
            setName: set.name, setCode: set.code, name: "Fixture Card", collectorNumber: "1",
            thumbnailURL: nil, imageURL: nil, magicFinishIDs: ["nonfoil", "foil", "etched"],
            collectionAvailabilityNotice: "Reprint")], nextCursor: nil)
    }
    func searchCards(named query: String, game: CardGame, setIDs: Set<CatalogSetID>, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [], nextCursor: nil)
    }
    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails {
        // No marketplace IDs: a full report flags MARKET_PRODUCT_ID_MISSING; an audit does not.
        let json = """
        {"object":"card","id":"\(summary.providerID)","name":"Fixture Card","set":"tst","set_name":"Fixture",
         "collector_number":"1","lang":"en","digital":false,"finishes":["nonfoil","foil","etched"],
         "prices":{"usd":"2.15","usd_foil":"5.80","usd_etched":null}}
        """
        let card = try JSONDecoder().decode(ScryfallCard.self, from: Data(json.utf8))
        return .init(card: .magic(card), set: Self.set(summary.setID.providerID))
    }
    nonisolated func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]> {
        AsyncStream { $0.finish() }
    }
}

private actor PriceAuditPokemonFixture: BrowseCatalogProviding {
    static let productOnlyID = PokemonTCGCSVMapping.entries.first?.cardID ?? "product-only"
    let reviewed: [PokemonM26Catalog.Entry]
    let priceError: Error
    let knowsFinish: Bool
    let includesUnmapped: Bool
    private(set) var priceCalls: [String] = []
    private(set) var detailLoads = 0

    init(reviewed: [PokemonM26Catalog.Entry], priceError: Error, knowsFinish: Bool = true,
         includesUnmapped: Bool = true) {
        self.reviewed = reviewed
        self.priceError = priceError
        self.knowsFinish = knowsFinish
        self.includesUnmapped = includesUnmapped
    }

    static func summary(for entry: PokemonM26Catalog.Entry, knowsFinish: Bool) -> CatalogCardSummary {
        CatalogCardSummary(game: .pokemon, providerID: entry.cardID, setID: PokemonM26Catalog.catalogSetID,
                           setName: "M26", setCode: "M26", name: entry.name, collectorNumber: entry.number,
                           thumbnailURL: nil, imageURL: nil, masterSetVariant: knowsFinish ? entry.variant : nil)
    }

    private static let otherSet = CatalogSet(catalogID: .init(game: .pokemon, providerID: "audit-b"), name: "audit-b",
        code: "AUDIT-B", logoURL: nil, symbolURL: nil, cardCount: nil, releaseDate: nil, sortRank: 1)

    func sets(for game: CardGame) async throws -> [CatalogSet] {
        guard game == .pokemon else { return [] }
        let m26 = CatalogSet(catalogID: PokemonM26Catalog.catalogSetID, name: "M26", code: "M26",
                             logoURL: nil, symbolURL: nil, cardCount: nil, releaseDate: nil, sortRank: 0)
        return [m26, Self.otherSet]
    }
    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        let mapped = reviewed.map { Self.summary(for: $0, knowsFinish: knowsFinish) }
        guard includesUnmapped else { return .init(items: mapped, nextCursor: nil) }
        let unmapped = CatalogCardSummary(game: .pokemon, providerID: "unmapped", setID: set.catalogID,
                                          setName: set.name, setCode: set.code, name: "Unmapped", collectorNumber: "999",
                                          thumbnailURL: nil, imageURL: nil, masterSetVariant: .normal)
        let productOnly = CatalogCardSummary(game: .pokemon, providerID: Self.productOnlyID, setID: set.catalogID,
                                             setName: set.name, setCode: set.code, name: "Product Only",
                                             collectorNumber: "998", thumbnailURL: nil, imageURL: nil,
                                             masterSetVariant: .holo)
        return .init(items: [unmapped, productOnly] + mapped, nextCursor: nil)
    }
    func searchCards(named query: String, game: CardGame, setIDs: Set<CatalogSetID>, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [], nextCursor: nil)
    }
    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails {
        detailLoads += 1
        throw PriceQuoteError.providerUnavailable
    }
    func price(for summary: CatalogCardSummary, variant: PhysicalVariant) async throws -> PriceLookup {
        priceCalls.append(summary.providerID)
        throw priceError
    }
    nonisolated func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]> {
        AsyncStream { $0.finish() }
    }
}

final class CardCorrectionRequestTests: XCTestCase {
    func testAddPrefillsTheNumberAndReplaceStartsEmpty() {
        let add = CardCorrectionRequest(game: .lorcana, mode: .add, searchText: "5/204",
                                        titleReadings: ["Elsa", " elsa ", "", "Anna"])
        XCTAssertEqual(add.initialQuery, "5/204")
        XCTAssertEqual(add.likelyQueries, ["5/204", "Elsa", "Anna"])

        let lookup = CatalogDetailLookup(game: .lorcana, providerID: "x", printRun: nil, name: "Elsa", setCode: "1")
        let replace = CardCorrectionRequest(game: .lorcana, mode: .replace(current: lookup, variant: nil),
                                            searchText: "5/204", titleReadings: ["Elsa"])
        XCTAssertEqual(replace.initialQuery, "")
        XCTAssertEqual(replace.likelyQueries, ["5/204", "Elsa"])
    }

    func testWithoutASearchableNumberTheTitleIsUsed() {
        let add = CardCorrectionRequest(game: .magic, mode: .add, searchText: nil, titleReadings: ["Lightning Bolt"])
        XCTAssertEqual(add.initialQuery, "Lightning Bolt")
        XCTAssertEqual(add.likelyQueries, ["Lightning Bolt"])
        let empty = CardCorrectionRequest(game: .magic, mode: .add, searchText: "  ", titleReadings: [])
        XCTAssertEqual(empty.initialQuery, "")
        XCTAssertTrue(empty.likelyQueries.isEmpty)
    }

    func testEachGameSearchesWithTheFormItsSearchAccepts() throws {
        let lorcana = try LorcanaRecognitionAdapter.identifier(
            .init(collectorNumber: "5", denominator: "204", language: "en", printedSetMarker: "1"), generation: "test")
        XCTAssertEqual(LorcanaRecognitionAdapter.catalogSearchText(for: lorcana), "5/204")

        let onePiece = try ScanIdentifier(game: .onePiece, namespace: "numbered-card",
            fields: [.init(key: "number", value: "OP01-001")], displayIdentifier: "OP01-001",
            suppressionIdentity: "number:OP01-001", catalogGeneration: "test")
        XCTAssertEqual(OnePieceRecognitionAdapter.catalogSearchText(for: onePiece), "OP01-001")

        let yuGiOh = try YuGiOhRecognitionAdapter.identifier(code: "LOB-EN001", generation: "test")
        XCTAssertEqual(YuGiOhRecognitionAdapter.catalogSearchText(for: yuGiOh), "LOB-EN001")

        // Magic searches by name only, and each adapter ignores other games.
        let magic = ScanIdentifier.magic(setCode: "MH3", collectorNumber: "123", language: "en")
        XCTAssertNil(PokemonRecognitionAdapter.catalogSearchText(for: magic))
        XCTAssertNil(YuGiOhRecognitionAdapter.catalogSearchText(for: lorcana))
        XCTAssertNil(OnePieceRecognitionAdapter.catalogSearchText(for: yuGiOh))
        XCTAssertNil(LorcanaRecognitionAdapter.catalogSearchText(for: onePiece))
    }
}
