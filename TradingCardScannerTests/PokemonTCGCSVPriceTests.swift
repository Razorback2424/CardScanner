import CryptoKit
import Foundation
import PokemonCatalogCore
import SwiftData
import XCTest
@testable import TradingCardScanner

final class PokemonTCGCSVPriceTests: XCTestCase {
    @MainActor
    func testDeltaReignPrintingsUseTheirOwnScanBrowseChoicesAndMarketProducts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); TCGCSVTestURLProtocol.server = nil }
        let prerelease = try XCTUnwrap(PokemonCatalogStampVariant.make(base: .holo, stamps: ["set-logo"]))
        let staff = try XCTUnwrap(PokemonCatalogStampVariant.make(base: .holo, stamps: ["set-logo", "staff"]))
        let center = try XCTUnwrap(PokemonCatalogStampVariant.make(base: .holo, stamps: ["pokemon-center"]))
        let cosmos = PhysicalVariant.pokemonFoilPattern("cosmos")
        let expected: [(id: String, name: String, number: String, choices: [(PhysicalVariant, Int?, String?)])] = [
            ("me06-021", "Magmortar", "021/103", [(.normal, 732417, "Magmortar - 021/103")]),
            ("me06-075", "Kommo-o", "075/103", [(.normal, 732418, "Kommo-o")]),
            ("mep-111", "Masquerain", "111", [(prerelease, 730455, "Masquerain - 111"), (staff, 730456, "Masquerain - 111 [Staff]")]),
            ("mep-112", "Magmortar", "112", [(prerelease, 730453, "Magmortar - 112"), (staff, 730454, "Magmortar - 112 [Staff]")]),
            ("mep-113", "Enamorus", "113", [(prerelease, 730451, "Enamorus - 113"), (staff, 730452, "Enamorus - 113 [Staff]")]),
            ("mep-114", "Kommo-o", "114", [(prerelease, 730130, "Kommo-o - 114"), (staff, nil, nil)]),
            ("mep-115", "Spritzee", "115", [(cosmos, 732591, "Spritzee - 115 (Cosmos Holo)")]),
            ("mep-116", "Seel", "116", [(cosmos, 731807, "Seel - 116 (Cosmos Holo)")]),
            ("mep-117", "Kyogre", "117", [(.holo, 731799, "Kyogre - 117"), (center, 732872, "Kyogre - 117 (Pokemon Center Exclusive)")]),
        ]
        let now = Date()
        let build = ISO8601DateFormatter().string(from: now.addingTimeInterval(-60))
        var routes = ["/last-updated.txt": Data(build.utf8)]
        for (prefix, group, lane) in [("me06-", 1840, "Normal"), ("mep-", 24451, "Holofoil")] {
            var products: [[String: Any]] = []
            var prices: [[String: Any]] = []
            for card in expected where card.id.hasPrefix(prefix) {
                for (_, productID, marketName) in card.choices {
                    guard let productID, let marketName else { continue }
                    let fields = productID == 732872 ? [] : [["name": "Number", "value": card.number]]
                    products.append(["productId": productID, "categoryId": 3, "groupId": group, "name": marketName,
                                     "extendedData": fields])
                    if productID != 732872 {
                        prices.append(["productId": productID, "subTypeName": lane, "marketPrice": Double(productID) / 1000])
                    }
                    prices.append(["productId": productID, "subTypeName": "Reverse Holofoil", "marketPrice": 999])
                }
            }
            for (resource, rows) in [("products", products), ("prices", prices)] {
                routes["/tcgplayer/3/\(group)/\(resource)"] = try JSONSerialization.data(withJSONObject:
                    ["success": true, "errors": [], "results": rows])
            }
        }
        TCGCSVTestURLProtocol.server = TCGCSVTestServer(routes: routes, now: now)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let prices = TCGCSVProductPriceSource(baseURL: URL(string: "https://price-fixture.example"), session: session,
            cacheDirectory: root.appendingPathComponent("prices"))
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let delta = CatalogSet(catalogID: .init(game: .pokemon, providerID: "me06"), name: "Delta Reign", code: "DLR",
            logoURL: nil, symbolURL: nil, cardCount: 103, releaseDate: nil, sortRank: 29)
        let promo = try XCTUnwrap(PokemonCatalogRegistry.bundledSeed.promo(forPrefix: "MEP"))
        let descriptor = PokemonCatalogSetDescriptor(providerSetID: "me06", displayName: "Delta Reign", releaseDate: nil,
            releaseOrder: 29, recognitionKind: .expansion, printedCode: "DLR", officialCount: 103,
            printedPrefix: nil, catalogLocalIDPrefix: nil, localIDPadWidth: nil, scanEnabled: true, logoURL: nil, symbolURL: nil)
        let registry = PokemonCatalogRegistry(release: .init(revision: 1, generatedAt: now, sets: [descriptor, promo]))
        let baseRows: [CatalogCardSummary] = expected.prefix(2).flatMap { card -> [CatalogCardSummary] in
            [PhysicalVariant.holo, .reverse].map { finish in
                CatalogCardSummary(game: .pokemon, providerID: card.id, setID: delta.catalogID,
                    setName: delta.name, setCode: delta.code, name: card.name, collectorNumber: String(card.number.prefix(3)),
                    thumbnailURL: nil, imageURL: nil, masterSetVariant: finish)
            }
        }
        try await store.replace(.init(manifest: .init(schemaVersion: 1, rulesVersion: 1, generatedAt: now,
            directoryFingerprint: "delta-reign-test", entries: [
                .init(set: delta, providerID: "me06", officialCount: 103, standardSlotCount: 4,
                    expandedSlotCount: 4, resource: "sets/me06.json"),
            ]), checklists: [delta.id: baseRows]))
        let transport = UnavailablePokemonTransport()
        let scanner = CardCatalog(source: transport, offline: .init(store: store, registry: registry),
            resolvedDiskCache: .init(root: root.appendingPathComponent("scan")), registry: registry)
        let browse = BrowseCatalog(cache: .init(root: root.appendingPathComponent("browse")), pokemonTransport: transport,
            pokemonProductPriceSource: prices, checklistStore: store)
        let directory = try await browse.sets(for: .pokemon)
        let promoSet = try XCTUnwrap(directory.first { $0.providerID == "mep" })
        let profile = PokemonScanProfile(registry: registry)
        let adapter = PokemonPriceAdapter(productPriceSource: prices)

        for card in expected {
            let isDeck = card.id.hasPrefix("me06-")
            let set = isDeck ? delta : promoSet
            let input = try XCTUnwrap(profile.parse("\(set.code) EN \(card.number)"), card.id)
            let scanned = try await scanner.card(for: input)
            let page = try await browse.cards(in: set, cursor: nil)
            let slots = page.items.filter { $0.providerID == card.id }
            var finishes = Set(card.choices.map(\.0))
            if isDeck { finishes.formUnion([.holo, .reverse]) }
            XCTAssertEqual(scanned.providerID, card.id)
            XCTAssertEqual(scanned.displayCardNumber, card.number)
            XCTAssertEqual(Set(VariantResolver.options(for: scanned.variantEvidence)), finishes)
            XCTAssertEqual(Set(slots.compactMap(\.masterSetVariant)), finishes)
            XCTAssertEqual(slots.count, finishes.count)
            for (variant, productID, _) in card.choices {
                let summary = try XCTUnwrap(slots.first { $0.masterSetVariant == variant }, card.id)
                if isDeck { XCTAssertTrue(summary.isExpandedMasterSetVariant) }
                let installed = await browse.installedDetails(for: summary)
                let detailed = try XCTUnwrap(installed?.card, card.id)
                XCTAssertTrue(PokemonVariantPolicy.allowsAcquisition(of: scanned, finish: variant, printRun: nil))
                XCTAssertEqual(CardPricing.tcgplayerProductID(for: scanned, variant: variant, printRun: nil), productID)
                let collected = CollectedCard(card: scanned, resolved: .init(variant: variant, resolution: .userConfirmed))
                XCTAssertEqual(collected.tcgplayerProductID, productID.map(String.init))
                let quote = try await browse.price(for: summary, variant: variant)
                let refreshed = try await adapter.refresh(.init(identity: .legacy(scanned), variant: variant,
                    pokemonPrintRun: nil, catalogRefreshOverride: { throw PriceQuoteError.identityMismatch }))
                XCTAssertEqual(refreshed, quote)
                if let productID {
                    let lane = isDeck ? "Normal" : "Holofoil"
                    let url = "https://www.tcgplayer.com/product/\(productID)?Printing=\(lane)"
                    XCTAssertEqual(TCGplayerLinkBuilder.destination(for: detailed, summary: summary)?.url.absoluteString, url)
                    XCTAssertEqual(CardMarketHistoryRequest(card: collected).providerPrinting, lane)
                    if productID == 732872 { XCTAssertEqual(quote, .unavailable(.tcgCSV)) }
                    else {
                        guard case let .price(amount) = quote else { return XCTFail("Missing exact quote \(productID)") }
                        XCTAssertEqual(amount.sourceVariantID, "tcgplayer:\(productID):\(lane)")
                        XCTAssertEqual(amount.unitMarketPriceUSD, Double(productID) / 1000)
                    }
                } else {
                    XCTAssertEqual(quote, .unavailable(nil))
                    XCTAssertNil(summary.imageURL)
                    XCTAssertEqual(summary.limitlessArtworkAuthorized, false)
                    XCTAssertNil(TCGplayerLinkBuilder.destination(for: detailed, summary: summary))
                    collected.tcgplayerProductID = "730130"
                    XCTAssertNil(TCGplayerLinkBuilder.destination(for: collected))
                }
            }
        }
        for query in ["MEP EN 117", "Kyogre"] {
            let search = try await browse.searchCards(named: query, game: .pokemon, setIDs: [promoSet.catalogID], cursor: nil)
            XCTAssertEqual(search.items.map(\.providerID), ["mep-117"])
            let summary = try XCTUnwrap(search.items.first)
            let details = try await browse.details(for: summary)
            XCTAssertNil(summary.masterSetVariant)
            XCTAssertEqual(TCGplayerLinkBuilder.destinations(for: details.card, summary: summary).map(\.url.path),
                ["/product/731799", "/product/732872"])
        }
    }

    @MainActor
    func testM26ScanBrowseAndMarketUseTheSameVerifiedPrintings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); TCGCSVTestURLProtocol.server = nil }
        let productIDs = [730416, 730417, 730418, 730419, 730420, 730421, 730422, 730423,
                          730424, 730426, 730427, 730429, 730430, 730431, 730432]
        let names = ["Decidueye", "Chandelure", "Palafin", "Pikachu", "Mimikyu", "Lucario", "Hawlucha", "Tyranitar",
                     "Absol", "Zoroark", "Metagross", "Jirachi", "Eevee", "Snorlax", "Wooloo"]
        let holos: Set<Int> = [2, 3, 4, 5, 6, 8, 12]
        var products: [[String: Any]] = []
        var prices: [[String: Any]] = []
        for (index, productID) in productIDs.enumerated() {
            let number = index + 1
            products.append(["productId": productID, "categoryId": 3, "groupId": 24938, "name": names[index],
                "extendedData": [["name": "Number", "value": String(format: "%03d/015", number)]]])
            prices.append(["productId": productID, "subTypeName": holos.contains(number) ? "Holofoil" : "Normal",
                "marketPrice": Double(number)])
            prices.append(["productId": productID, "subTypeName": holos.contains(number) ? "Normal" : "Holofoil",
                "marketPrice": 999])
        }
        let now = Date()
        let build = ISO8601DateFormatter().string(from: now.addingTimeInterval(-60))
        let server = TCGCSVTestServer(routes: [
            "/last-updated.txt": Data(build.utf8),
            "/tcgplayer/3/24938/products": try JSONSerialization.data(withJSONObject: ["success": true, "errors": [], "results": products]),
            "/tcgplayer/3/24938/prices": try JSONSerialization.data(withJSONObject: ["success": true, "errors": [], "results": prices])
        ], now: now)
        TCGCSVTestURLProtocol.server = server
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let priceSource = TCGCSVProductPriceSource(baseURL: URL(string: "https://price-fixture.example"), session: session,
            cacheDirectory: root.appendingPathComponent("prices"))
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let transport = UnavailablePokemonTransport()
        let key = Curve25519.Signing.PrivateKey()
        let pinned = TradingCardScanner.PokemonCatalogSignatureVerifier.PinnedKey(id: "m26-test", publicKey: key.publicKey)
        let releaseRoot = root.appendingPathComponent("releases")
        let coordinator = PokemonCatalogCoordinator(store: .init(root: releaseRoot),
            checklistStore: store, keys: [pinned], rolloutMode: .remoteAuthority)
        let mega = try XCTUnwrap(PokemonCatalogRegistry.bundledSeed.expansion(forPrintedCode: "MEG"))
        let envelope = try TradingCardScanner.PokemonCatalogSignatureVerifier.sign(
            release: .init(revision: 24, generatedAt: .now, sets: [mega]), privateKey: key, keyID: pinned.id)
        guard case let .activated(event) = await coordinator.activateEnvelope(envelope) else {
            return XCTFail("Expected the signed catalog to activate")
        }
        XCTAssertEqual(event.registry.printedCode(forProviderSetID: "tcgplayer:24938"), "M26")
        let reopened = PokemonCatalogCoordinator(store: .init(root: releaseRoot),
            checklistStore: store, keys: [pinned], rolloutMode: .remoteAuthority)
        await reopened.loadPersistedOrBundled()
        let registry = await reopened.registry
        XCTAssertEqual(registry.revision, 24)
        let profile = PokemonScanProfile(registry: registry, knownOfficialCounts: ["tcgplayer:24938": 15])
        XCTAssertNil(profile.parse("M26 FR 004/015"))
        XCTAssertNil(profile.parse("M26 EN 004/016"))
        XCTAssertNil(profile.parse("M26 EN 016/015"))
        XCTAssertNil(profile.inferredIdentifier(from: .init(localID: "004", denominator: 15, scheme: .officialSet)))
        let scanner = CardCatalog(source: transport, offline: .init(store: store, registry: registry),
            resolvedDiskCache: .init(root: root.appendingPathComponent("scanner")), registry: registry)
        let browse = BrowseCatalog(cache: .init(root: root.appendingPathComponent("browse")), pokemonTransport: transport,
            pokemonProductPriceSource: priceSource, checklistStore: store, catalogCoordinator: reopened)
        let sets = try await browse.sets(for: .pokemon)
        let set = try XCTUnwrap(sets.first { $0.code == "M26" })
        let page = try await browse.cards(in: set, cursor: nil)
        XCTAssertEqual(page.items.count, 15)
        XCTAssertEqual(set.cardCount, 15)
        let priceAdapter = PokemonPriceAdapter(productPriceSource: priceSource)
        for (index, productID) in productIDs.enumerated() {
            let name = names[index]
            let number = String(format: "%03d", index + 1)
            let finish: PhysicalVariant = holos.contains(index + 1) ? .holo : .normal
            let printing = finish == .holo ? "Holofoil" : "Normal"
            let wrong: PhysicalVariant = finish == .holo ? .normal : .holo
            let identifier = try XCTUnwrap(profile.parse("M26 EN \(number)/015"))
            let scanned = try await scanner.card(for: identifier)
            let summary = try XCTUnwrap(page.items.first { $0.collectorNumber == number })
            XCTAssertEqual(summary.masterSetVariant, finish, name)
            XCTAssertTrue(summary.isSoleSlotForCard, name)
            let details = try await browse.details(for: summary)
            for card in [scanned, details.card] {
                XCTAssertEqual(card.providerID, "tcgplayer:\(productID)")
                XCTAssertEqual(card.name, name)
                XCTAssertEqual(card.displayCardNumber, "\(number)/015")
                XCTAssertEqual(VariantResolver.options(for: card.variantEvidence), [finish])
                XCTAssertTrue(PokemonVariantPolicy.allowsAcquisition(of: card, finish: finish, printRun: nil))
                XCTAssertNil(TCGplayerLinkBuilder.destination(for: card, variant: wrong))
            }
            let url = "https://www.tcgplayer.com/product/\(productID)?Printing=\(printing)"
            XCTAssertEqual(TCGplayerLinkBuilder.destination(for: details.card, summary: summary)?.url.absoluteString, url)
            let saved = CollectedCard(card: scanned, resolved: .init(variant: finish, resolution: .uniqueInCatalog))
            XCTAssertEqual(saved.tcgplayerProductID, String(productID))
            XCTAssertEqual(TCGplayerLinkBuilder.destination(for: saved)?.url.absoluteString, url)
            let quoted = try await browse.price(for: summary, variant: finish)
            guard case let .price(quote) = quoted else { return XCTFail("Missing exact price for \(name)") }
            XCTAssertEqual(quote.sourceVariantID, "tcgplayer:\(productID):\(printing)")
            XCTAssertEqual(quote.unitMarketPriceUSD, Double(index + 1))
            let refreshed = try await priceAdapter.refresh(.init(identity: .legacy(scanned), variant: finish,
                pokemonPrintRun: nil, catalogRefreshOverride: { throw PriceQuoteError.identityMismatch }))
            XCTAssertEqual(refreshed, quoted)
        }
        for query in ["Pikachu", "M26 EN 004/015"] {
            let found = try await browse.searchCards(named: query, game: .pokemon, setIDs: [set.catalogID], cursor: nil)
            let summary = try XCTUnwrap(found.items.first)
            XCTAssertEqual(found.items.map(\.providerID), ["tcgplayer:730419"])
            let details = try await browse.details(for: summary)
            XCTAssertEqual(TCGplayerLinkBuilder.destination(for: details.card, summary: summary)?.url.absoluteString,
                "https://www.tcgplayer.com/product/730419?Printing=Holofoil")
            do {
                _ = try await browse.price(for: summary, variant: .normal)
                XCTFail("Pikachu has no Normal printing in M26")
            } catch PriceQuoteError.identityMismatch {}
        }
        XCTAssertEqual(Set(server.requests.compactMap { $0.url?.path }),
            ["/last-updated.txt", "/tcgplayer/3/24938/products", "/tcgplayer/3/24938/prices"])
        XCTAssertEqual(server.requests.count, 3)
    }

    @MainActor
    func testDeckExclusiveChoicesAndLinksCoverEveryReviewedPrinting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let entries = PokemonBattleDeckFinishCatalog.entries + PokemonBattleDeckFinishCatalog.normalEntries
        XCTAssertEqual(entries.filter { $0.printing == .normal }.count, 41)
        XCTAssertEqual(entries.filter { $0.printing == .reverse }.count, 30)
        XCTAssertEqual(entries.filter { $0.printing == .holo }.count, 4)
        let mainSet = CatalogSet(catalogID: .init(game: .pokemon, providerID: "30th"),
            name: "30th Celebration", code: "30C", logoURL: nil, symbolURL: nil, cardCount: 7,
            releaseDate: nil, sortRank: 1)
        let rawRows = entries.filter { $0.setID == mainSet.providerID }.map { entry in
            CatalogCardSummary(game: .pokemon, providerID: entry.cardID, setID: mainSet.catalogID,
                setName: mainSet.name, setCode: mainSet.code, name: entry.name, collectorNumber: entry.localID,
                thumbnailURL: nil, imageURL: nil, masterSetVariant: .normal, isSoleSlotForCard: true)
        }
        XCTAssertEqual(rawRows.count, 7)
        try await store.replace(.init(manifest: .init(schemaVersion: 1, rulesVersion: 1, generatedAt: .now,
            directoryFingerprint: "battle-deck-test", entries: [
                .init(set: mainSet, providerID: mainSet.providerID, officialCount: 128,
                    standardSlotCount: rawRows.count, expandedSlotCount: rawRows.count, resource: "sets/30th.json")
            ]), checklists: [mainSet.id: rawRows]))
        let catalog = BrowseCatalog(cache: .init(root: root.appendingPathComponent("browse")),
            pokemonTransport: UnavailablePokemonTransport(), checklistStore: store)
        let sets = await store.mergedEntries()
        for group in Dictionary(grouping: entries, by: \.setID).values {
            let set = try XCTUnwrap(sets.first { $0.providerID == group[0].setID }?.set)
            let page = try await catalog.cards(in: set, cursor: nil)
            for entry in group {
                let slots = page.items.filter { $0.providerID == entry.cardID }
                let summary = try XCTUnwrap(slots.first { $0.masterSetVariant?.id == entry.variant.id }, entry.cardID)
                XCTAssertEqual(slots.filter { $0.masterSetVariant?.id == entry.variant.id }.count, 1, entry.cardID)
                XCTAssertTrue(summary.isExpandedMasterSetVariant)
                XCTAssertFalse(summary.isSoleSlotForCard)
                if entry.setID == "30th" {
                    XCTAssertEqual(Set(slots.compactMap(\.masterSetVariant)), [.holo, entry.variant])
                }
                if entry.printing == .normal {
                    XCTAssertTrue(slots.contains { $0.masterSetVariant == .holo && !$0.isExpandedMasterSetVariant }, entry.cardID)
                }
                let installed = await catalog.installedDetails(for: summary)
                let card = try XCTUnwrap(installed?.card, entry.cardID)
                XCTAssertTrue(VariantResolver.options(for: card.variantEvidence).contains(entry.variant), entry.cardID)
                XCTAssertTrue(PokemonVariantPolicy.allowsAcquisition(of: card, finish: entry.variant, printRun: nil))
                XCTAssertEqual(CardPricing.tcgplayerProductID(for: card, variant: entry.variant, printRun: nil), entry.productID)
                XCTAssertNotEqual(CardPricing.tcgplayerProductID(for: card, variant: entry.printing == .holo ? .holo : .reverse,
                    printRun: nil), entry.productID)
                let expectedURL = "https://www.tcgplayer.com/product/\(entry.productID)?Printing="
                    + entry.printing.rawValue.replacingOccurrences(of: " ", with: "%20")
                XCTAssertEqual(TCGplayerLinkBuilder.destination(for: card, summary: summary)?.url.absoluteString, expectedURL)
                let saved = CollectedCard(card: card, resolved: .init(variant: entry.variant, resolution: .userConfirmed))
                XCTAssertEqual(saved.tcgplayerProductID, String(entry.productID))
                saved.tcgplayerProductID = "654458"
                XCTAssertEqual(TCGplayerLinkBuilder.destination(for: saved)?.url.absoluteString, expectedURL)
                let history = CardMarketHistoryRequest(card: saved)
                XCTAssertEqual(history.lookups, [.tcgplayerID(String(entry.productID))])
                XCTAssertEqual(history.providerPrinting, entry.printing.rawValue)
            }
        }
        for entry in entries where [546428, 685652, 729923, 729924].contains(entry.productID) {
            let page = try await catalog.searchCards(named: entry.name, game: .pokemon,
                setIDs: [.init(game: .pokemon, providerID: entry.setID)], cursor: nil)
            let summary = try XCTUnwrap(page.items.first { $0.providerID == entry.cardID }, entry.cardID)
            XCTAssertNil(summary.masterSetVariant)
            let details = await catalog.installedDetails(for: summary)
            let card = try XCTUnwrap(details?.card)
            XCTAssertTrue(CatalogCardDetailView.priceVariants(for: card, summary: summary).contains(entry.variant))
            let destination = try XCTUnwrap(TCGplayerLinkBuilder.destination(for: card, summary: summary))
            XCTAssertEqual(destination.url.path, "/product/\(entry.productID)")
            XCTAssertTrue(destination.title.contains(entry.variant.label))
        }
    }

    func testDeckExclusivePricesUseTheExactGroupProductAndFinish() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); TCGCSVTestURLProtocol.server = nil }
        let now = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        let build = ISO8601DateFormatter().string(from: now.addingTimeInterval(-60))
        let entries = PokemonBattleDeckFinishCatalog.entries + PokemonBattleDeckFinishCatalog.normalEntries
        XCTAssertEqual(entries.count, 75)
        let unpriced: Set<Int> = [725079, 725081, 725082, 725084, 725085]
        var routes = ["/last-updated.txt": Data(build.utf8)]
        for (groupID, group) in Dictionary(grouping: entries, by: \.groupID) {
            let products: [[String: Any]] = group.map { entry in
                ["productId": entry.productID, "categoryId": 3, "groupId": groupID, "name": entry.marketName,
                 "extendedData": [["name": "Number", "value": entry.printedNumber]]]
            }
            let prices: [[String: Any]] = group.flatMap { entry -> [[String: Any]] in
                let otherLane = entry.printing == .normal ? "Holofoil" : "Normal"
                let wrongPrice: [String: Any] = ["productId": entry.productID, "subTypeName": otherLane, "marketPrice": 500]
                guard !unpriced.contains(entry.productID) else { return [wrongPrice] }
                return [["productId": entry.productID, "subTypeName": entry.printing.rawValue,
                         "marketPrice": Double(entry.productID % 1_000) / 100], wrongPrice]
            }
            routes["/tcgplayer/3/\(groupID)/products"] = try JSONSerialization.data(
                withJSONObject: ["success": true, "errors": [], "results": products])
            routes["/tcgplayer/3/\(groupID)/prices"] = try JSONSerialization.data(
                withJSONObject: ["success": true, "errors": [], "results": prices])
        }
        let server = TCGCSVTestServer(routes: routes, now: now)
        TCGCSVTestURLProtocol.server = server
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let source = TCGCSVProductPriceSource(baseURL: URL(string: "https://price-fixture.example"), session: session,
            cacheDirectory: root.appendingPathComponent("prices"))
        let market = PokemonMarketPriceResolver(productSource: source)
        for entry in entries {
            let lookup = try await market.fallback(cardID: entry.cardID, game: .pokemon, variant: entry.variant, printRun: nil)
            if unpriced.contains(entry.productID) {
                XCTAssertEqual(lookup, .unavailable(.tcgCSV), entry.cardID)
                continue
            }
            guard case let .price(quote) = lookup else { return XCTFail("Missing \(entry.cardID)") }
            XCTAssertEqual(quote.source, .tcgCSV)
            XCTAssertEqual(quote.sourceVariantID, "tcgplayer:\(entry.productID):\(entry.printing.rawValue)")
            XCTAssertEqual(quote.unitMarketPriceUSD, Double(entry.productID % 1_000) / 100)
        }
        let lilli = try XCTUnwrap(entries.first { $0.cardID == "me01-119" })
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let catalog = BrowseCatalog(cache: .init(root: root.appendingPathComponent("browse")),
            pokemonTransport: UnavailablePokemonTransport(), pokemonProductPriceSource: source, checklistStore: store)
        let setID = CatalogSetID(game: .pokemon, providerID: lilli.setID)
        let cards = await store.mergedChecklist(for: setID)
        let summary = try XCTUnwrap(cards?.first { $0.providerID == lilli.cardID && $0.masterSetVariant == lilli.variant })
        let lookup = try await catalog.price(for: summary, variant: lilli.variant)
        guard case let .price(browseQuote) = lookup else { return XCTFail("Browse did not use the exact mirror") }
        XCTAssertEqual(browseQuote.sourceVariantID, "tcgplayer:729924:Reverse Holofoil")
        let adapter = PokemonPriceAdapter(productPriceSource: source)
        let refreshed = try await adapter.refresh(.init(identity: .init(game: .pokemon, printingID: lilli.cardID,
            setID: lilli.setID, displaySetCode: "MEG", cardNumber: lilli.localID, language: "en"),
            variant: lilli.variant, pokemonPrintRun: nil, catalogRefreshOverride: { throw PriceQuoteError.identityMismatch }))
        XCTAssertEqual(refreshed, lookup)
        XCTAssertEqual(Set(server.requests.compactMap { $0.url?.path }), [
            "/last-updated.txt",
            "/tcgplayer/3/1840/products", "/tcgplayer/3/1840/prices",
            "/tcgplayer/3/24461/products", "/tcgplayer/3/24461/prices"
        ])
        XCTAssertEqual(server.requests.count, 5)
    }

    func testReviewedArtworkCoversAnniversarySetsAndEnergyWithoutNumberGuessing() {
        XCTAssertEqual(PokemonTCGCSVMapping.entries.count, 196)
        for entry in PokemonTCGCSVMapping.entries {
            let source = CatalogCardArtworkSource(game: .pokemon, setCode: entry.setID,
                collectorNumber: "unrelated display number", thumbnailURL: nil, imageURL: nil,
                prefersFullSize: true, limitlessArtworkAuthorized: false,
                providerID: entry.cardID, providerSetID: entry.setID)
            XCTAssertEqual(source.primaryURL?.absoluteString,
                "https://tcgplayer-cdn.tcgplayer.com/product/\(entry.productID)_in_1000x1000.jpg", entry.cardID)
            XCTAssertEqual(source.fallbacks.count, 1)
            let conflicting = CatalogCardArtworkSource(game: .pokemon, setCode: entry.setID,
                collectorNumber: entry.printedNumber, thumbnailURL: nil, imageURL: nil,
                prefersFullSize: true, limitlessArtworkAuthorized: false,
                providerID: entry.cardID, providerSetID: "unrelated-set")
            XCTAssertNil(conflicting.primaryURL)
        }
    }

    @MainActor
    func testStampedHistoryUsesReviewedFinishInsteadOfStoredOriginalProduct() {
        for entry in PokemonStampedReleaseCatalog.entries {
            let card = CollectedCard(collectionKey: "\(entry.providerID)#\(entry.variant.id)", game: .pokemon,
                providerID: entry.providerID, name: "Stamped card", setName: "Original expansion",
                setCode: "", cardNumber: "1", rarity: nil, imageURL: nil, thumbnailURL: nil,
                variant: entry.variant, variantResolution: .userConfirmed)
            card.tcgplayerProductID = "original-expansion-product"
            card.justTCGVariantID = "original-expansion-listing"
            card.pokemonPrintRunRaw = PokemonPrintRun.unlimited.rawValue
            let request = CardMarketHistoryRequest(card: card)
            XCTAssertEqual(request.exactProductID, entry.tcgplayerProductID)
            XCTAssertEqual(request.lookups, [.tcgplayerID(entry.tcgplayerProductID)])
            XCTAssertEqual(request.providerPrinting, entry.printing)
            XCTAssertNil(request.marketVariantID)
            XCTAssertEqual(card.tcgplayerProductID, "original-expansion-product", "History never rewrites ownership")
        }
    }

    @MainActor
    func testSavedClassicArtworkSurvivesProjectionAndImportedOwnershipKeys() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let entries = PokemonTCGCSVMapping.entries.filter { $0.setID == "30th-c" }
        for entry in entries {
            let card = CollectedCard(collectionKey: "csv:\(entry.cardID)#holo", game: .pokemon,
                providerID: "csv:\(entry.cardID)", name: entry.productName,
                setName: "30th Classic Collection", setCode: "30C", cardNumber: entry.printedNumber,
                rarity: nil, imageURL: nil, thumbnailURL: nil, variant: .holo,
                variantResolution: .userConfirmed)
            card.catalogProviderID = entry.cardID
            context.insert(card)
            let detail = CatalogCardArtworkSource(collectedCard: card, prefersFullSize: true)
            XCTAssertEqual(detail.primaryURL?.absoluteString,
                "https://tcgplayer-cdn.tcgplayer.com/product/\(entry.productID)_in_1000x1000.jpg")
        }
        try context.save()
        let actor = await CollectionProjectionActor.makeBackground(modelContainer: container)
        let snapshot = await actor.snapshot()
        XCTAssertEqual(snapshot.rows.count, 30)
        for entry in entries {
            let row = try XCTUnwrap(snapshot.rowsByCollectionKey["csv:\(entry.cardID)#holo"])
            XCTAssertEqual(row.catalogProviderID, entry.cardID)
            let grid = CatalogCardArtworkSource(collectionRow: row, prefersFullSize: true)
            XCTAssertEqual(grid.primaryURL?.absoluteString,
                "https://tcgplayer-cdn.tcgplayer.com/product/\(entry.productID)_in_1000x1000.jpg")
        }
        let saved = try XCTUnwrap(context.fetch(FetchDescriptor<CollectedCard>()).first)
        saved.catalogProviderID = nil
        saved.providerID = "30th-c-005"
        XCTAssertTrue(CatalogCardArtworkSource(collectedCard: saved, prefersFullSize: true)
            .primaryURL?.absoluteString.contains("716159") == true, "Direct scans need no metadata migration")
        saved.game = CardGame.magic.rawValue
        XCTAssertNil(CatalogCardArtworkSource(collectedCard: saved, prefersFullSize: true).primaryURL)
    }

    /// Scanner thumbnails and the Price Check hero used one provider URL. They
    /// now take the saved row's source, including the reviewed product art
    /// that recovers cards whose provider artwork is missing.
    @MainActor
    func testScannedArtworkMatchesTheSavedRowIncludingReviewedFallbacks() throws {
        for entry in PokemonTCGCSVMapping.entries where entry.setID == "30th-c" {
            let identified: IdentifiedCard = .pokemon(try Self.card(entry.cardID), setCode: "30C")
            let saved = CollectedCard(card: identified, resolved: .init(variant: .holo, resolution: .userConfirmed))
            for prefersFullSize in [false, true] {
                let scan = CatalogCardArtworkSource(identifiedCard: identified,
                    thumbnailURL: identified.thumbnailImageURL, imageURL: identified.displayImageURL,
                    prefersFullSize: prefersFullSize)
                XCTAssertEqual(scan, CatalogCardArtworkSource(collectedCard: saved, prefersFullSize: prefersFullSize),
                               entry.cardID)
                XCTAssertEqual(scan.primaryURL?.absoluteString, prefersFullSize
                    ? "https://tcgplayer-cdn.tcgplayer.com/product/\(entry.productID)_in_1000x1000.jpg"
                    : "https://tcgplayer-cdn.tcgplayer.com/product/\(entry.productID)_400w.jpg", entry.cardID)
            }
        }
    }

    @MainActor
    func testAnniversaryHistoryUsesReviewedProductForSavedAndBrowseCards() throws {
        for entry in PokemonTCGCSVMapping.entries where entry.setID != "mee" {
            let card = CollectedCard(collectionKey: "csv:\(entry.cardID)#holo", game: .pokemon,
                providerID: "csv:\(entry.cardID)", name: entry.productName, setName: "30th Classic Collection",
                setCode: "30C", cardNumber: entry.printedNumber, rarity: nil, imageURL: nil,
                thumbnailURL: nil, variant: .holo, variantResolution: .userConfirmed)
            card.catalogProviderID = entry.cardID
            card.tcgplayerProductID = "wrong-old-product"
            card.justTCGVariantID = "stale-old-listing"
            let saved = CardMarketHistoryRequest(card: card)
            let browse = CardMarketHistoryRequest(card: .pokemon(try Self.card(entry.cardID), setCode: "30C"),
                variant: .holo, printRun: nil)
            for request in [saved, browse] {
                XCTAssertEqual(request.lookups, [.tcgplayerID(String(entry.productID))], entry.cardID)
                XCTAssertEqual(request.exactProductID, String(entry.productID))
                XCTAssertEqual(request.providerPrinting, "Holofoil")
                XCTAssertNil(request.marketVariantID)
            }
            card.pokemonPrintRunRaw = PokemonPrintRun.firstEdition.rawValue
            XCTAssertNil(CardMarketHistoryRequest(card: card).providerPrinting)
            card.pokemonPrintRunRaw = nil
            card.variantID = PhysicalVariant.reverse.id
            XCTAssertNil(CardMarketHistoryRequest(card: card).providerPrinting)
            card.variantID = PhysicalVariant.holo.id
            card.game = CardGame.magic.rawValue
            XCTAssertNil(CardMarketHistoryRequest(card: card).providerPrinting)
        }
    }

    func testMirrorProvenancePreservesCaptureTimeAndRejectsMissingMixedStaleOrFutureMetadata() throws {
        let now = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        let captured = now.addingTimeInterval(-3_600)
        let raw = Data(#"{"success":true,"errors":[],"results":[]}"#.utf8)
        let stamped = MarketMirrorFixture.stamped(raw, capturedAt: captured)
        let resolved = try TCGCSVPriceMirror.captureDate(products: stamped, prices: stamped, now: now)
        XCTAssertEqual(resolved.timeIntervalSince1970, captured.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertThrowsError(try TCGCSVPriceMirror.captureDate(products: raw, prices: stamped, now: now))
        let mixed = MarketMirrorFixture.stamped(raw, capturedAt: captured, build: "2026-02-01T00:00:00Z")
        XCTAssertThrowsError(try TCGCSVPriceMirror.captureDate(products: mixed, prices: stamped, now: now))
        XCTAssertThrowsError(try TCGCSVPriceMirror.captureDate(products: stamped, prices: stamped,
            expectedBuild: "2026-02-01T00:00:00Z", now: now))
        let oldCapture = now.addingTimeInterval(-2 * 86_400)
        let old = MarketMirrorFixture.stamped(raw, capturedAt: oldCapture)
        XCTAssertEqual(try TCGCSVPriceMirror.captureDate(products: old, prices: old, now: now), oldCapture)
        for date in [now.addingTimeInterval(60), now.addingTimeInterval(-7 * 86_400)] {
            let invalid = MarketMirrorFixture.stamped(raw, capturedAt: date)
            XCTAssertThrowsError(try TCGCSVPriceMirror.captureDate(products: invalid, prices: invalid, now: now))
        }
    }

    func testUpstreamAndUnconfiguredEndpointsNeverReachTheNetwork() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); TCGCSVTestURLProtocol.server = nil }
        let server = TCGCSVTestServer(routes: [:], now: .now)
        TCGCSVTestURLProtocol.server = server
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for base in [nil, URL(string: "https://tcgcsv.com"), URL(string: "https://www.tcgcsv.com")] as [URL?] {
            let source = TCGCSVProductPriceSource(baseURL: base, session: session, cacheDirectory: root)
            do {
                _ = try await source.quote(category: 71, group: 1, productID: 1, name: "Fixture", number: "1",
                    lane: "Normal", minimumFetchedAt: nil)
                XCTFail("Invalid mirror reached pricing")
            } catch {}
            let pokemon = PokemonTCGCSVPriceService(session: session, baseURL: base, cacheDirectory: root)
            do { _ = try await pokemon.snapshot(setID: "30th"); XCTFail("Invalid mirror reached Pokemon pricing") }
            catch {}
        }
        XCTAssertTrue(server.requests.isEmpty)
    }

    private func sourceData(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json")))
    }

    func testReviewedEnergyProductsAndChecklistRegenerationPreserveOldRows() async throws {
        let decoder = JSONDecoder()
        let data = try sourceData("mee-primary")
        struct Primary: Decodable { let set: TCGdexSetCatalog; let cards: [TCGdexCard] }
        let fixture = try decoder.decode(Primary.self, from: data)
        let store = PokemonChecklistStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let loaded = await store.bundledSnapshot()
        let snapshot = try XCTUnwrap(loaded)
        let oldEntry = try XCTUnwrap(snapshot.entry(forProviderID: "mee"))
        let old = try XCTUnwrap(snapshot.checklist(for: oldEntry.set.catalogID))
        let built = try XCTUnwrap(PokemonMasterSetChecklistBuilder.build(providerSet: fixture.set,
            baseSet: oldEntry.set, cardDetails: Dictionary(uniqueKeysWithValues: fixture.cards.map { ($0.id, $0) })).first)
        XCTAssertEqual(built.standardSlotCount, 24)
        XCTAssertEqual(built.cards.count, 28)
        XCTAssertEqual(built.expandedSlotCount, 28)
        XCTAssertEqual(built.set.cardCount, 24)
        let original = old.filter { $0.providerID.hasPrefix("mee-") }.sorted { $0.id < $1.id }
        let rebuilt = built.cards.filter { $0.providerID.hasPrefix("mee-") }.sorted { $0.id < $1.id }
        // Rows keep their identity; rarity is display data the bundled
        // snapshot may predate.
        XCTAssertEqual(rebuilt.map { $0.withRarity(nil) }, original.map { $0.withRarity(nil) })
        XCTAssertTrue(rebuilt.allSatisfy { $0.rarity != nil })
        XCTAssertEqual(Set(built.cards.map(\.collectorNumber)).count, 16)
        XCTAssertEqual(built.officialCount, 8, "Provider count is not a printed denominator on Energy")
        let energySnapshot = PokemonChecklistSnapshot.from(builtSets: [built])
        for number in ["005", "013", "015"] {
            XCTAssertTrue(PokemonOfflineCardFactory.candidates(in: energySnapshot,
                number: .init(localID: number, denominator: 8, scheme: .officialSet)).isEmpty,
                "An Energy provider count must never become a printed fraction")
        }
        XCTAssertEqual(PokemonReviewedEnergyCatalog.addingSummaries(built.cards, set: built.set), built.cards)
        let oldPayload = try XCTUnwrap(fixture.cards.first { $0.id == "mee-005" })
        guard case .needsChoice = VariantResolver.resolve(IdentifiedCard.pokemon(oldPayload, setCode: "MEE").variantEvidence) else {
            return XCTFail("Existing Energy Normal/Reverse uncertainty must still ask")
        }

        let records = try XCTUnwrap(JSONSerialization.jsonObject(with: sourceData("mee-reviewed-products")) as? [String: Any])
        let products = try JSONSerialization.data(withJSONObject: records["products"]!)
        let finishes = try XCTUnwrap(records["finishes"] as? [[String: Any]])
        let prices = try JSONSerialization.data(withJSONObject: ["success": true, "errors": [], "results": finishes])
        let quoted = try PokemonTCGCSVPriceService.decodeSnapshot(products: products, prices: prices,
            setID: "mee", feedBuild: "reviewed-fixture", fetchedAt: date)
        XCTAssertTrue(quoted.valuesByCardID.isEmpty, "Recorded finishes contain no prices")
        for entry in PokemonReviewedEnergyCatalog.entries {
            XCTAssertEqual(quoted.quote(cardID: entry.cardID, variant: .holo, printRun: nil, now: date), .unavailable(.tcgCSV))
            XCTAssertNil(quoted.quote(cardID: entry.cardID, variant: .normal, printRun: nil))
            XCTAssertEqual(finishes.filter { $0["productId"] as? Int == entry.productID }.map { $0["subTypeName"] as? String }, ["Holofoil"])
        }

        // Opt-in bounded regeneration through the same checklist builder and
        // atomic publisher used for downloaded sets. No other set is fetched.
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("MEE-GeneratedChecklist")
        let generated = PokemonChecklistSnapshot.from(builtSets: [built], generatedAt: Date(timeIntervalSince1970: 1_792_368_000))
        let target = PokemonChecklistStore(root: output, bundle: nil)
        try await target.publish(generated)
        let reread = await target.downloadedSnapshot()
        XCTAssertEqual(reread?.checklists[built.set.id], built.cards)
        print("MEE_GENERATED_CHECKLIST=\(output.path)")
    }

    @MainActor
    func testEnergyResolutionAndCollectionExportKeepExactPhysicalIdentity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let adapter = PokemonCatalogAdapter(resolvedDiskCache: ResolvedPokemonCardCache(root: root))
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        struct PrimaryCards: Decodable { let cards: [TCGdexCard] }
        let oldPayload = try XCTUnwrap(JSONDecoder().decode(PrimaryCards.self,
            from: sourceData("mee-primary")).cards.first { $0.id == "mee-005" })
        let oldCard = IdentifiedCard.pokemon(oldPayload, setCode: "MEE")
        _ = try CollectionStore(context: context).add(oldCard,
            resolved: .init(variant: .normal, resolution: .userConfirmed), source: .scan)
        let oldKey = oldCard.collectionKey(variant: .normal)
        var keys = Set<String>()
        for (number, product, name) in [("013", 713252, "Basic Psychic Energy"), ("015", 713254, "Basic Darkness Energy")] {
            let identifier = try XCTUnwrap(ScanParser.parsePokemon("MEE EN \(number)"))
            guard case let .resolved(result) = try await adapter.lookup(identifier) else { return XCTFail("Expected exact Energy resolution") }
            let card = result.card
            XCTAssertEqual(card.providerID, "tcgplayer:\(product)")
            XCTAssertEqual(card.name, name)
            XCTAssertEqual(card.cardNumber, number)
            XCTAssertEqual(card.displayCardNumber, number)
            XCTAssertEqual(card.identifier, "MEE \(number)")
            XCTAssertEqual(card.providerPurchaseURL, "https://www.tcgplayer.com/product/\(product)")
            guard case let .resolved(variant) = VariantResolver.resolve(card.variantEvidence) else { return XCTFail("Unique reviewed finish should resolve") }
            XCTAssertEqual(variant.variant, .holo)
            guard case let .pokemon(payload, code) = card.legacyIdentity else { return XCTFail("Expected Pokemon") }
            XCTAssertEqual(code, "MEE")
            XCTAssertEqual(payload.catalogVariants, [.holo])
            XCTAssertEqual(payload.variantsDetailed?.first?.stamp, ["30th-anniversary"])
            XCTAssertTrue(payload.highImageURL?.absoluteString.contains("\(product)_200w.jpg") == true)
            XCTAssertNil(payload.pricing)
            let browseSet = CatalogSet(catalogID: .init(game: .pokemon, providerID: "mee"),
                name: payload.set.name, code: "MEE", logoURL: nil, symbolURL: nil,
                cardCount: 24, releaseDate: nil, sortRank: 0)
            let summary = try XCTUnwrap(PokemonReviewedEnergyCatalog.addingSummaries([], set: browseSet)
                .first { $0.providerID == card.providerID })
            let emptyQuote = PokemonTCGCSVSnapshot(schemaVersion: 1, setID: "mee", feedBuild: "missing",
                fetchedAt: date, validatedAt: date, valuesByCardID: [:])
            let browse = BrowseCatalog(cache: CatalogCacheStore(root: root.appendingPathComponent("browse-\(number)")),
                pokemonTransport: UnavailablePokemonTransport(), tcgCSVSource: RecordedTCGCSV(snapshot: emptyQuote),
                checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists-\(number)")))
            let detail = try await browse.details(for: summary)
            XCTAssertEqual(detail.card.providerID, card.providerID)
            XCTAssertEqual(detail.card.displayImageURL, card.displayImageURL)
            XCTAssertEqual(detail.card.variantEvidence.catalogVariants, [.holo])
            let holding = CollectedCard(card: card, resolved: .init(variant: .holo, resolution: .uniqueInCatalog))
            _ = try CollectionStore(context: context).add(card,
                resolved: .init(variant: .holo, resolution: .uniqueInCatalog), source: .scan)
            keys.insert(holding.collectionKey)
            let plan = try CollectionCSV.parse(Data(CollectionCSV.export([holding]).text.utf8))
            let entry = try XCTUnwrap(plan.entries.first)
            XCTAssertEqual(entry.collectionKey, holding.collectionKey)
            XCTAssertEqual(entry.variant, .holo)
            let refreshed = try await TCGdexService().fetchCard(id: "tcgplayer:\(product)")
            XCTAssertEqual(refreshed.id, card.providerID)
            let nextSession = PokemonCatalogAdapter(resolvedDiskCache: ResolvedPokemonCardCache(root: root))
            guard case let .resolved(repeated) = try await nextSession.lookup(identifier) else { return XCTFail("Expected repeat resolution") }
            XCTAssertEqual(repeated.card.collectionKey(variant: .holo), holding.collectionKey)
        }
        XCTAssertEqual(keys.count, 2)
        let sourceRows = try context.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(sourceRows.count, 3)
        XCTAssertTrue(sourceRows.contains { $0.collectionKey == oldKey && $0.providerID == "mee-005" })
        let importContainer = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let roundTrip = try CollectionCSV.parse(Data(CollectionCSV.export(sourceRows).text.utf8))
        _ = try CollectionCSV.apply(roundTrip, to: importContainer.mainContext)
        let importedRows = try importContainer.mainContext.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(Set(importedRows.map(\.collectionKey)), Set(sourceRows.map(\.collectionKey)))
        XCTAssertNil(PokemonReviewedEnergyCatalog.card(setID: "mee", localID: "005"))
        XCTAssertNil(PokemonReviewedEnergyCatalog.card(setID: "30th", localID: "013"))
        XCTAssertNil(PokemonReviewedEnergyCatalog.card(setID: "mee", localID: "999"))
    }
    private let date = Date(timeIntervalSince1970: 1_790_740_800)

    private func fixtures() throws -> [String: [String: Any]] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "TCGCSV30th", withExtension: "json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [String: Any]])
    }

    private func snapshot(_ setID: String, fetchedAt: Date? = nil) throws -> PokemonTCGCSVSnapshot {
        let fixture = try XCTUnwrap(fixtures()[setID])
        return try PokemonTCGCSVPriceService.decodeSnapshot(
            products: JSONSerialization.data(withJSONObject: fixture["products"]!),
            prices: JSONSerialization.data(withJSONObject: fixture["prices"]!),
            setID: setID, feedBuild: "2026-09-29T20:05:57+0000", fetchedAt: fetchedAt ?? date
        )
    }

    func testBrowseDetailsRetainSupplementalQuoteAndProvenanceWhenOffline() async throws {
        // Exercise both the fresh cache path and the expired-detail fallback.
        for elapsed in [60 * 60, 25 * 60 * 60] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let cache = CatalogCacheStore(root: root)
            let summary = Self.summary("30th-c-014")
            await cache.storeSets([CatalogSet(catalogID: summary.setID,
                name: "Test Set", code: "30C", logoURL: nil, symbolURL: nil,
                cardCount: 30, releaseDate: nil, sortRank: 1)], for: .pokemon)
            let state = BrowseSupplementState(snapshot: try snapshot("30th-c"))
            let catalog = BrowseCatalog(cache: cache,
                pokemonTransport: BrowseSupplementTransport(card: try Self.card(summary.providerID), state: state),
                tcgCSVSource: BrowseSupplementSource(state: state), now: { state.now })
            _ = try await catalog.details(for: summary)
            _ = try await catalog.details(for: summary)
            XCTAssertEqual(state.snapshotRequests, 0, "Content and cached content must not wait for pricing")
            let originalQuote = try await catalog.price(for: summary, variant: .holo)
            guard case .price = originalQuote else { return XCTFail("Expected a supplemental quote") }
            let first = try await catalog.details(for: summary)

            state.goOffline(after: TimeInterval(elapsed))
            let retained = try await catalog.details(for: summary)
            XCTAssertEqual(retained.retrievedAt, first.retrievedAt)
            XCTAssertEqual(retained.card.marketPrices, first.card.marketPrices)
            XCTAssertEqual(CardPricing.price(for: retained.card, variant: .holo, magicTreatments: [], now: state.now), originalQuote)

            // A successful missing quote must replace the old positive result.
            let empty = PokemonTCGCSVSnapshot(schemaVersion: 1, setID: "30th-c", feedBuild: "empty",
                fetchedAt: state.now, validatedAt: state.now, valuesByCardID: [:])
            state.recover(with: empty)
            let updatedQuote = try await catalog.price(for: summary, variant: .holo, refreshingPrices: true)
            XCTAssertEqual(updatedQuote, .unavailable(.tcgCSV))
            XCTAssertTrue(state.lastRequestWasRetry)
            let updated = try await catalog.details(for: summary)
            XCTAssertTrue(updated.card.marketPrices.allSatisfy(\.isGap))
        }
    }

    func testAll188MappingsJoinExactProductsAndHolofoilPrices() throws {
        XCTAssertEqual(PokemonTCGCSVMapping.entries.count, 196)
        XCTAssertEqual(Set(PokemonTCGCSVMapping.entries.map(\.cardID)).count, 196)
        XCTAssertEqual(Set(PokemonTCGCSVMapping.entries.map(\.productID)).count, 196)
        for (setID, count) in [("30th", 158), ("30th-c", 30)] {
            let value = try snapshot(setID)
            XCTAssertEqual(value.valuesByCardID.count, count)
            XCTAssertTrue(value.valuesByCardID.keys.allSatisfy { PokemonTCGCSVMapping.byCardID[$0]?.setID == setID })
        }
    }

    func testClassicSnapshotAcceptsReviewedNSupporterTitle() throws {
        let fixture = try XCTUnwrap(fixtures()["30th-c"])
        var products = fixture["products"] as! [String: Any]
        var rows = products["results"] as! [[String: Any]]
        let n = try XCTUnwrap(rows.firstIndex { $0["productId"] as? Int == 716202 })
        rows[n]["name"] = "N (Supporter)"
        products["results"] = rows
        let prices = try JSONSerialization.data(withJSONObject: fixture["prices"]!)

        let snapshot = try PokemonTCGCSVPriceService.decodeSnapshot(
            products: JSONSerialization.data(withJSONObject: products),
            prices: prices, setID: "30th-c", feedBuild: "build", fetchedAt: date
        )
        XCTAssertEqual(snapshot.valuesByCardID.count, 30)
        XCTAssertNotNil(snapshot.valuesByCardID["30th-c-021"])

        rows[n]["extendedData"] = [["name": "Number", "value": "101/102"]]
        products["results"] = rows
        XCTAssertThrowsError(try PokemonTCGCSVPriceService.decodeSnapshot(
            products: JSONSerialization.data(withJSONObject: products),
            prices: prices, setID: "30th-c", feedBuild: "build", fetchedAt: date
        ))
    }

    func testClassicRepeatedNumeratorsKeepDifferentProductIdentities() throws {
        let value = try snapshot("30th-c")
        for id in ["30th-c-003", "30th-c-004", "30th-c-022", "30th-c-023", "30th-c-024"] {
            XCTAssertNotNil(value.valuesByCardID[id])
        }
        XCTAssertEqual(PokemonTCGCSVMapping.byCardID["30th-c-014"]?.productID, 716194)
        XCTAssertEqual(PokemonTCGCSVMapping.byCardID["30th-c-022"]?.printedNumber, "106/106")
        XCTAssertEqual(PokemonTCGCSVMapping.byCardID["30th-c-023"]?.printedNumber, "106/160")
    }

    func testQuoteNeverBorrowsHoloPriceForAnotherFinishOrPrinting() throws {
        let value = try snapshot("30th-c")
        for variant in [PhysicalVariant.normal, .reverse, .firstEdition, .masterBall] {
            XCTAssertNil(value.quote(cardID: "30th-c-014", variant: variant, printRun: nil))
        }
        XCTAssertNil(value.quote(cardID: "base1-58", variant: .holo, printRun: nil))
        XCTAssertNil(value.quote(cardID: "30th-c-014", variant: .holo, printRun: .shadowless))
        guard case let .price(price)? = value.quote(cardID: "30th-c-014", variant: .holo, printRun: nil) else {
            return XCTFail("Expected the exact Classic Holofoil quote")
        }
        XCTAssertEqual(price.source, .tcgCSV)
        XCTAssertNil(price.sourceUpdatedAt)
        XCTAssertEqual(price.fetchedAt, date)
        XCTAssertFalse(price.source.publishesSourceTimestamp)
    }

    func testPerEntryLanesProjectAndQuoteExactFinishAndPrintRun() throws {
        let entries = [
            PokemonTCGCSVMapping.Entry(cardID: "30th-c-norm", groupID: 24837, productID: 900001,
                                       printedNumber: "001/100", productName: "Bulbasaur", lane: "Normal"),
            PokemonTCGCSVMapping.Entry(cardID: "30th-c-rev", groupID: 24837, productID: 900002,
                                       printedNumber: "002/100", productName: "Ivysaur", lane: "Reverse Holofoil"),
            PokemonTCGCSVMapping.Entry(cardID: "30th-c-1ed", groupID: 24837, productID: 900003,
                                       printedNumber: "003/100", productName: "Venusaur", lane: "1st Edition Holofoil"),
        ]
        let products = entries.map {
            TCGCSVProductPriceSource.Product(
                productId: $0.productID,
                categoryId: 3,
                groupId: $0.groupID,
                name: $0.productName,
                extendedData: [.init(name: "Number", value: $0.printedNumber)]
            )
        }
        let prices: [TCGCSVProductPriceSource.Price] = [
            // Decoy Holofoil / Unlimited lanes must never bleed into Normal, Reverse, or 1st Edition.
            .init(productId: 900001, subTypeName: "Holofoil", marketPrice: 99.0),
            .init(productId: 900001, subTypeName: "Normal", marketPrice: 1.25),
            .init(productId: 900002, subTypeName: "Holofoil", marketPrice: 88.0),
            .init(productId: 900002, subTypeName: "Reverse Holofoil", marketPrice: 2.50),
            .init(productId: 900003, subTypeName: "Unlimited Holofoil", marketPrice: 40.0),
            .init(productId: 900003, subTypeName: "1st Edition Holofoil", marketPrice: 150.0),
        ]

        let snapshot = try PokemonTCGCSVPriceService.project(
            products: products,
            prices: prices,
            entries: entries,
            setID: "30th-c",
            groupID: 24837,
            feedBuild: "test-build",
            fetchedAt: date
        )
        XCTAssertEqual(snapshot.valuesByCardID["30th-c-norm"], 1.25)
        XCTAssertEqual(snapshot.valuesByCardID["30th-c-rev"], 2.50)
        XCTAssertEqual(snapshot.valuesByCardID["30th-c-1ed"], 150.0)

        guard case let .price(normalPrice)? = snapshot.quote(for: entries[0], variant: .normal, printRun: nil, now: date),
              case let .price(reversePrice)? = snapshot.quote(for: entries[1], variant: .reverse, printRun: nil, now: date),
              case let .price(firstEdPrice)? = snapshot.quote(for: entries[2], variant: .holo, printRun: .firstEdition, now: date) else {
            return XCTFail("Expected exact quotes for Normal, Reverse Holofoil, and 1st Edition Holofoil")
        }
        XCTAssertEqual(normalPrice.unitMarketPriceUSD, 1.25)
        XCTAssertEqual(normalPrice.sourceVariantID, "normal")
        XCTAssertEqual(reversePrice.unitMarketPriceUSD, 2.50)
        XCTAssertEqual(reversePrice.sourceVariantID, "reverse-holofoil")
        XCTAssertEqual(firstEdPrice.unitMarketPriceUSD, 150.0)
        XCTAssertEqual(firstEdPrice.sourceVariantID, "1st-edition-holofoil")

        // Mismatched finishes or print runs must never cross-quote.
        XCTAssertNil(snapshot.quote(for: entries[0], variant: .holo, printRun: nil, now: date))
        XCTAssertNil(snapshot.quote(for: entries[0], variant: .normal, printRun: .firstEdition, now: date))
        XCTAssertNil(snapshot.quote(for: entries[1], variant: .holo, printRun: nil, now: date))
        XCTAssertNil(snapshot.quote(for: entries[2], variant: .holo, printRun: .unlimited, now: date))
        XCTAssertNil(snapshot.quote(for: entries[2], variant: .holo, printRun: .shadowless, now: date))
        XCTAssertNil(snapshot.quote(for: entries[2], variant: .normal, printRun: .firstEdition, now: date))

        // Multi-lane entries sharing the same cardID and productID keep distinct prices and unavailability.
        let sharedNormal = PokemonTCGCSVMapping.Entry(cardID: "30th-c-shared", groupID: 24837, productID: 900010,
                                                      printedNumber: "010/100", productName: "Charmander", lane: "Normal")
        let sharedReverse = PokemonTCGCSVMapping.Entry(cardID: "30th-c-shared", groupID: 24837, productID: 900010,
                                                       printedNumber: "010/100", productName: "Charmander", lane: "Reverse Holofoil")
        let sharedHolo = PokemonTCGCSVMapping.Entry(cardID: "30th-c-shared", groupID: 24837, productID: 900010,
                                                    printedNumber: "010/100", productName: "Charmander", lane: "Holofoil")
        let multiLaneProduct = TCGCSVProductPriceSource.Product(
            productId: 900010, categoryId: 3, groupId: 24837, name: "Charmander",
            extendedData: [.init(name: "Number", value: "010/100")]
        )
        let multiLaneSnapshot = try PokemonTCGCSVPriceService.project(
            products: [multiLaneProduct],
            prices: [
                .init(productId: 900010, subTypeName: "Normal", marketPrice: 1.25),
                .init(productId: 900010, subTypeName: "Reverse Holofoil", marketPrice: 4.75),
                .init(productId: 900010, subTypeName: "Holofoil", marketPrice: 12.00),
            ],
            entries: [sharedNormal, sharedReverse, sharedHolo],
            setID: "30th-c",
            groupID: 24837,
            feedBuild: "test-build",
            fetchedAt: date
        )
        guard case let .price(sharedNormalPrice)? = multiLaneSnapshot.quote(for: sharedNormal, variant: .normal, printRun: nil, now: date),
              case let .price(sharedReversePrice)? = multiLaneSnapshot.quote(for: sharedReverse, variant: .reverse, printRun: nil, now: date),
              case let .price(sharedHoloPrice)? = multiLaneSnapshot.quote(for: sharedHolo, variant: .holo, printRun: nil, now: date) else {
            return XCTFail("Expected distinct quotes for all lanes of shared cardID")
        }
        XCTAssertEqual(sharedNormalPrice.unitMarketPriceUSD, 1.25)
        XCTAssertEqual(sharedReversePrice.unitMarketPriceUSD, 4.75)
        XCTAssertEqual(sharedHoloPrice.unitMarketPriceUSD, 12.00)

        let partialMissingSnapshot = try PokemonTCGCSVPriceService.project(
            products: [multiLaneProduct],
            prices: [
                .init(productId: 900010, subTypeName: "Normal", marketPrice: 1.25),
                .init(productId: 900010, subTypeName: "Reverse Holofoil", marketPrice: nil),
            ],
            entries: [sharedNormal, sharedReverse],
            setID: "30th-c",
            groupID: 24837,
            feedBuild: "test-build",
            fetchedAt: date
        )
        XCTAssertEqual(partialMissingSnapshot.quote(for: sharedNormal, variant: .normal, printRun: nil, now: date)?.usablePrice?.unitMarketPriceUSD, 1.25)
        XCTAssertEqual(partialMissingSnapshot.quote(for: sharedReverse, variant: .reverse, printRun: nil, now: date), .unavailable(.tcgCSV))

        // Legacy v1 snapshots (without valuesByProductLane) must only serve Holofoil entries.
        let legacySnapshot = PokemonTCGCSVSnapshot(
            schemaVersion: 1, setID: "30th-c", feedBuild: "legacy-build",
            fetchedAt: date, validatedAt: date,
            valuesByCardID: ["30th-c-shared": 9.99]
        )
        XCTAssertNil(legacySnapshot.quote(for: sharedNormal, variant: .normal, printRun: nil, now: date))
        XCTAssertNil(legacySnapshot.quote(for: sharedReverse, variant: .reverse, printRun: nil, now: date))
        XCTAssertEqual(legacySnapshot.quote(for: sharedHolo, variant: .holo, printRun: nil, now: date)?.usablePrice?.unitMarketPriceUSD, 9.99)
    }

    func testWrongGroupNumberNameOrDuplicateProductFailsClosed() throws {
        let fixture = try XCTUnwrap(fixtures()["30th-c"])
        for change in 0..<4 {
            var products = fixture["products"] as! [String: Any]
            var rows = products["results"] as! [[String: Any]]
            switch change {
            case 0: rows[0]["groupId"] = 24722
            case 1: rows[0]["extendedData"] = [["name": "Number", "value": "4/103"]]
            case 2: rows[0]["name"] = "Unrelated Charizard"
            default: rows.append(rows[0])
            }
            products["results"] = rows
            XCTAssertThrowsError(try PokemonTCGCSVPriceService.decodeSnapshot(
                products: JSONSerialization.data(withJSONObject: products),
                prices: JSONSerialization.data(withJSONObject: fixture["prices"]!),
                setID: "30th-c", feedBuild: "build", fetchedAt: date
            ))
        }
    }

    func testNullMissingDuplicateAndNegativeMarkets() throws {
        let fixture = try XCTUnwrap(fixtures()["30th-c"])
        let products = try JSONSerialization.data(withJSONObject: fixture["products"]!)
        for change in 0..<4 {
            var prices = fixture["prices"] as! [String: Any]
            var rows = prices["results"] as! [[String: Any]]
            let index = try XCTUnwrap(rows.firstIndex { $0["productId"] as? Int == 716194 })
            switch change {
            case 0: rows[index]["marketPrice"] = NSNull()
            case 1: rows.remove(at: index)
            case 2: rows.append(rows[index])
            default: rows[index]["marketPrice"] = -1
            }
            prices["results"] = rows
            let data = try JSONSerialization.data(withJSONObject: prices)
            if change < 2 {
                let result = try PokemonTCGCSVPriceService.decodeSnapshot(
                    products: products, prices: data, setID: "30th-c", feedBuild: "build", fetchedAt: date
                )
                XCTAssertEqual(result.quote(cardID: "30th-c-014", variant: .holo, printRun: nil, now: date), .unavailable(.tcgCSV))
                XCTAssertNil(result.quote(cardID: "30th-c-014", variant: .holo, printRun: nil,
                    now: date.addingTimeInterval(2 * 86_400)), "An old absence cannot disprove a quote")
                XCTAssertEqual(result.valuesByCardID.count, 29)
            } else {
                XCTAssertThrowsError(try PokemonTCGCSVPriceService.decodeSnapshot(
                    products: products, prices: data, setID: "30th-c", feedBuild: "build", fetchedAt: date
                ))
            }
        }
    }

    func testPriceResponseRejectsDeclaredRowCountMismatches() throws {
        let fixture = try XCTUnwrap(fixtures()["30th-c"])
        let products = try JSONSerialization.data(withJSONObject: fixture["products"]!)
        let originalRows = (fixture["prices"] as! [String: Any])["results"] as! [[String: Any]]
        for declaredCount in [originalRows.count, originalRows.count - 2] {
            var prices = fixture["prices"] as! [String: Any]
            prices["results"] = originalRows.filter { $0["productId"] as? Int != 716194 }
            prices["totalItems"] = declaredCount

            XCTAssertThrowsError(try PokemonTCGCSVPriceService.decodeSnapshot(
                products: products, prices: JSONSerialization.data(withJSONObject: prices),
                setID: "30th-c", feedBuild: "build", fetchedAt: date
            )) { error in
                guard case PokemonTCGCSVError.invalidResponse = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
        }
    }

    func testCompletePriceResponseWithDeclaredRowCountIsAccepted() throws {
        let fixture = try XCTUnwrap(fixtures()["30th-c"])
        var prices = fixture["prices"] as! [String: Any]
        prices["totalItems"] = (prices["results"] as! [[String: Any]]).count
        let result = try PokemonTCGCSVPriceService.decodeSnapshot(
            products: JSONSerialization.data(withJSONObject: fixture["products"]!),
            prices: JSONSerialization.data(withJSONObject: prices),
            setID: "30th-c", feedBuild: "build", fetchedAt: date
        )

        XCTAssertEqual(result.valuesByCardID.count, 30)
        XCTAssertNotNil(result.valuesByCardID["30th-c-014"])
    }

    func testPartialPriceFeedIsNotCachedAndExplicitRetryCanRecover() async throws {
        let validServer = try server()
        var routes = validServer.routes
        let pricePath = "/tcgplayer/3/24837/prices"
        var prices = try XCTUnwrap(JSONSerialization.jsonObject(with: routes[pricePath]!) as? [String: Any])
        let rows = prices["results"] as! [[String: Any]]
        prices["totalItems"] = rows.count
        prices["results"] = rows.filter { $0["productId"] as? Int != 716194 }
        routes[pricePath] = try JSONSerialization.data(withJSONObject: prices)
        let partialServer = TCGCSVTestServer(routes: routes, now: date)
        TCGCSVTestURLProtocol.server = partialServer
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: partialServer, root: root)

        do {
            _ = try await service.snapshot(setID: "30th-c", retry: false)
            XCTFail("A partial feed must fail instead of confirming a missing price")
        } catch {
            guard case PriceQuoteError.providerUnavailable = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("3-24837.json").path))

        TCGCSVTestURLProtocol.server = validServer
        let recovered = try await service.snapshot(setID: "30th-c", retry: true)
        XCTAssertEqual(recovered.valuesByCardID.count, 30)
        XCTAssertNotNil(recovered.valuesByCardID["30th-c-014"])
    }

    func testReviewedFinishEvidenceCorrectsGeneratedNormalOnlyForMappedCards() throws {
        for id in ["30th-053", "30th-c-014"] {
            let card = try Self.card(id)
            XCTAssertEqual(card.catalogVariants, [.holo])
            XCTAssertEqual(VariantResolver.resolve(IdentifiedCard.pokemon(card, setCode: "30C").variantEvidence),
                           .resolved(ResolvedVariant(variant: .holo, resolution: .uniqueInCatalog)))
        }
        XCTAssertEqual(try Self.card("other-053").catalogVariants, [.normal])
    }

    func testSupplementalPricesAppearInPureCardPricingAndPublishedPricePanel() throws {
        var card = try Self.card("30th-c-014")
        let now = Date.now
        card.supplementalTCGCSV = try snapshot("30th-c", fetchedAt: now)
        let identified = IdentifiedCard.pokemon(card, setCode: "30C")
        guard case .price = CardPricing.price(for: identified, variant: .holo, magicTreatments: [], now: now) else {
            return XCTFail("Expected the supplemental card detail price")
        }
        XCTAssertEqual(CardPricing.publishedPrices(for: identified).count, 1)
        XCTAssertFalse(CardPricing.publishedPrices(for: identified)[0].isGap)
        let historical = CardPricing.price(for: identified, variant: .holo, magicTreatments: [],
            now: now.addingTimeInterval(31 * 86_400)).usablePrice
        XCTAssertEqual(historical?.fetchedAt, now)
        XCTAssertEqual(CardPricing.price(for: identified, variant: .normal, magicTreatments: []), .unavailable(.tcgplayer))
    }

    func testExistingUSDQuoteWinsOverSupplementalQuote() throws {
        var card = try Self.card("30th-c-014", priced: true)
        card.supplementalTCGCSV = try snapshot("30th-c")
        let lookup = CardPricing.price(for: .pokemon(card, setCode: "30C"), variant: .holo, magicTreatments: [])
        guard case let .price(price) = lookup else { return XCTFail("Expected catalog quote") }
        XCTAssertEqual(price.unitMarketPriceUSD, 123)
        XCTAssertEqual(price.source, .tcgplayer)
    }

    @MainActor
    func testCachedQuoteFillsLaterCatalogMissWithoutRestampingRetrievalOrHistory() throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                                          configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let store = PriceStore(context: context)
        let cached = try snapshot("30th-c")
        let quote = try XCTUnwrap(cached.quote(cardID: "30th-c-014", variant: .holo, printRun: nil))
        let missAt = cached.fetchedAt.addingTimeInterval(60)
        XCTAssertTrue(store.store(.unavailable(.tcgplayer), game: .pokemon,
                                  printingID: "30th-c-014", variantID: "holo", at: missAt))
        XCTAssertTrue(store.save())
        XCTAssertTrue(store.store(quote, game: .pokemon, printingID: "30th-c-014",
                                  variantID: "holo", at: missAt.addingTimeInterval(1)))
        XCTAssertTrue(store.save())
        let record = try XCTUnwrap(store.record(forKey: "pokemon:30th-c-014:holo"))
        XCTAssertEqual(record.effectiveUnitMarketPriceUSD, cached.valuesByCardID["30th-c-014"])
        XCTAssertEqual(record.source, .tcgCSV)
        XCTAssertEqual(record.fetchedAt, cached.fetchedAt)
        XCTAssertNil(record.sourceUpdatedAt)
        let observations = try context.fetch(FetchDescriptor<PriceObservation>())
        XCTAssertEqual(observations.count, 1)
        XCTAssertEqual(observations.first?.receivedAt, cached.fetchedAt)
    }

    @MainActor
    func testCachedQuoteCannotReplaceNewerAmountOrReviveInvalidatedValue() throws {
        for invalidate in [false, true] {
            let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                                              configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let context = container.mainContext
            let store = PriceStore(context: context)
            let cached = try snapshot("30th-c")
            let quote = try XCTUnwrap(cached.quote(cardID: "30th-c-014", variant: .holo, printRun: nil))
            let newerAt = cached.fetchedAt.addingTimeInterval(60)
            let key = PriceRecord.key(game: .pokemon, printingID: "30th-c-014", variantID: "holo")
            XCTAssertTrue(store.store(.price(NormalizedPrice(
                unitMarketPriceUSD: 123, currencyCode: "USD", source: .tcgplayer,
                sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: newerAt
            )), game: .pokemon, printingID: "30th-c-014", variantID: "holo", at: newerAt))
            if invalidate {
                XCTAssertNotNil(PriceObservationLog(context: context).recordInvalidation(
                    instrumentKey: key, source: .tcgplayer, at: newerAt.addingTimeInterval(1)
                ))
            }
            XCTAssertTrue(store.save())
            let observationCount = try context.fetch(FetchDescriptor<PriceObservation>()).count
            let accepted = store.store(quote, game: .pokemon, printingID: "30th-c-014",
                                       variantID: "holo", at: newerAt.addingTimeInterval(2))
            XCTAssertEqual(accepted, !invalidate)
            let record = try XCTUnwrap(store.record(forKey: key))
            XCTAssertEqual(record.effectiveUnitMarketPriceUSD, invalidate ? nil : 123)
            XCTAssertEqual(record.isInvalidated, invalidate)
            XCTAssertEqual(record.fetchedAt, newerAt)
            XCTAssertEqual(try context.fetch(FetchDescriptor<PriceObservation>()).count, observationCount)
        }
    }

    func testDailyCacheCoalescesCallersAndSurvivesServiceRecreation() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        async let first = service.snapshot(setID: "30th-c", retry: false)
        async let second = service.snapshot(setID: "30th-c", retry: false)
        let values = try await (first, second)
        XCTAssertEqual(values.0.valuesByCardID, values.1.valuesByCardID)
        XCTAssertEqual(server.requests.count, 3)
        _ = try await makeService(server: server, root: root).snapshot(setID: "30th-c", retry: false)
        XCTAssertEqual(server.requests.count, 3)
        XCTAssertTrue(server.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent")?.contains("ScanStash") == true })
    }

    func testUnchangedBuildCannotRenewAnOldServerCapture() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        let original = try await service.snapshot(setID: "30th", retry: false)
        server.captureDate = original.fetchedAt
        let file = root.appendingPathComponent("3-24722.json")
        server.advance(25 * 60 * 60)
        let stale = try await service.snapshot(setID: "30th", retry: false)
        XCTAssertEqual(stale.fetchedAt, original.fetchedAt)
        let revalidated = try await service.snapshot(setID: "30th", retry: true)
        XCTAssertEqual(revalidated.fetchedAt, original.fetchedAt)
        XCTAssertEqual(revalidated.validatedAt, server.now)
        let savedBytes = try Data(contentsOf: file)
        server.advance(8 * 86_400)
        do { _ = try await service.snapshot(setID: "30th", retry: true); XCTFail("Old capture was renewed") }
        catch PriceQuoteError.providerUnavailable {}
        XCTAssertEqual(server.requests.filter { $0.url?.path.hasPrefix("/tcgplayer/") == true }.count, 4)
        XCTAssertEqual(try Data(contentsOf: file), savedBytes)
        let reopened = try await makeService(server: server, root: root).snapshot(setID: "30th")
        XCTAssertEqual(reopened.fetchedAt, original.fetchedAt)
        server.captureDate = server.now
        let recaptured = try await service.snapshot(setID: "30th", retry: true)
        XCTAssertEqual(recaptured.feedBuild, original.feedBuild)
        XCTAssertEqual(recaptured.fetchedAt, server.now)
    }

    func testPublicationRolloverRefreshesCachedMarkerForAnUncachedSet() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        _ = try await service.snapshot(setID: "30th-c", retry: false)
        server.advance(2 * 60 * 60)
        let nextBuild = "2026-09-30T00:00:00Z"
        server.publish(build: nextBuild)
        let result = try await service.snapshot(setID: "30th", retry: false)
        XCTAssertEqual(result.feedBuild, nextBuild)
        XCTAssertFalse(result.valuesByCardID.isEmpty)
        XCTAssertEqual(server.requests.filter { $0.url?.lastPathComponent == "last-updated.txt" }.count, 2)
        let revisited = try await service.snapshot(setID: "30th-c", retry: false)
        XCTAssertEqual(revisited.feedBuild, nextBuild, "A known publication invalidates older cached sets")
    }

    func testManualRetryChecksPublicationEvenWithAFreshCachedSnapshot() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        _ = try await service.snapshot(setID: "30th-c", retry: false)
        server.advance(2 * 60 * 60)
        let nextBuild = "2026-09-30T00:00:00Z"
        server.publish(build: nextBuild)
        let refreshed = try await service.snapshot(setID: "30th-c", retry: true)
        XCTAssertEqual(refreshed.feedBuild, nextBuild)
        XCTAssertEqual(server.requests.count, 6)
        let checked = try await service.snapshot(setID: "30th-c", retry: true)
        XCTAssertEqual(checked.fetchedAt, refreshed.fetchedAt, "An unchanged build never restamps its quote")
        XCTAssertEqual(server.requests.count, 7, "Retry checks the marker without redownloading unchanged files")
    }

    func testExplicitRetryRefreshesMarkerAfterAPublicationFailure() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        _ = try await service.snapshot(setID: "30th-c", retry: false)
        server.advance(2 * 60 * 60)
        let nextBuild = "2026-09-30T00:00:00Z"
        server.publish(build: nextBuild)
        server.fail = true
        do { _ = try await service.snapshot(setID: "30th", retry: false); XCTFail("Expected outage") } catch {}
        server.fail = false
        let result = try await service.snapshot(setID: "30th", retry: true)
        XCTAssertEqual(result.feedBuild, nextBuild)
        XCTAssertFalse(result.valuesByCardID.isEmpty)
    }

    func testRolloverRecoveryStillRejectsTornFilesAndBoundsRequests() async throws {
        let valid = try server()
        var routes = valid.routes
        let path = "/tcgplayer/3/24837/products"
        routes[path] = MarketMirrorFixture.stamped(try XCTUnwrap(routes[path]), capturedAt: date,
            build: "2026-09-29T20:05:57+0000")
        let server = TCGCSVTestServer(routes: routes, now: date)
        server.publish(build: "2026-09-30T00:00:00Z")
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        for retry in [false, true] {
            do {
                _ = try await service.snapshot(setID: "30th-c", retry: retry)
                XCTFail("Mixed daily files must never become a quote")
            } catch PriceQuoteError.providerUnavailable {
            } catch { XCTFail("Unexpected error: \(error)") }
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("3-24837.json").path))
        }
        XCTAssertEqual(server.requests.count, 8, "Each attempt stops after files and one marker recheck")
    }

    func testCancellingOneWaiterDoesNotCancelSharedDownload() async throws {
        let server = try server()
        server.delay = 0.15
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        let first = Task { try await service.snapshot(setID: "30th-c", retry: false) }
        for _ in 0..<100 where server.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let second = Task { try await service.snapshot(setID: "30th-c", retry: false) }
        first.cancel()
        do { _ = try await first.value; XCTFail("Expected cancellation") } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        let result = try await second.value
        XCTAssertEqual(result.valuesByCardID.count, 30)
        XCTAssertEqual(server.requests.count, 3)
    }

    func testFailureBackoffAndExplicitRetryPreservePriorSnapshot() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        let first = try await service.snapshot(setID: "30th-c", retry: false)
        server.advance(25 * 60 * 60)
        server.fail = true
        let stale = try await service.snapshot(setID: "30th-c", retry: false)
        XCTAssertEqual(stale.fetchedAt, first.fetchedAt)
        do { _ = try await service.snapshot(setID: "30th-c", retry: true); XCTFail("Expected explicit retry failure") } catch {}
        let requestCount = server.requests.count
        let coolingDown = try await service.snapshot(setID: "30th-c", retry: false)
        XCTAssertEqual(coolingDown.fetchedAt, first.fetchedAt)
        XCTAssertEqual(server.requests.count, requestCount)
        server.fail = false
        server.publish(build: ISO8601DateFormatter().string(from: server.now.addingTimeInterval(-60)))
        let restored = try await service.snapshot(setID: "30th-c", retry: true)
        XCTAssertEqual(restored.valuesByCardID, first.valuesByCardID)
        XCTAssertGreaterThan(restored.fetchedAt, first.fetchedAt)
    }

    func testNewBuildOutageKeepsFreshSnapshotThroughBackoffRetryAndRecovery() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        let saved = try await service.snapshot(setID: "30th-c", retry: false)
        let cacheURL = root.appendingPathComponent("3-24837.json")
        let savedBytes = try Data(contentsOf: cacheURL)
        server.advance(2 * 60 * 60)
        let nextBuild = "2026-09-30T00:00:00Z"
        server.publish(build: nextBuild)
        _ = try await service.snapshot(setID: "30th", retry: false)
        server.fail = true
        let requestsBefore = server.requests.count
        for (retry, expectedRequests) in [(false, 1), (false, 1), (true, 2), (false, 2)] {
            if retry {
                do { _ = try await service.snapshot(setID: "30th-c", retry: true); XCTFail("Manual failure returned a cached success") }
                catch {}
            } else {
                let result = try await service.snapshot(setID: "30th-c", retry: false)
                XCTAssertEqual(result.valuesByCardID, saved.valuesByCardID)
                XCTAssertEqual(result.feedBuild, saved.feedBuild)
                XCTAssertEqual(result.fetchedAt, saved.fetchedAt)
                XCTAssertEqual(result.validatedAt, saved.validatedAt)
            }
            XCTAssertEqual(try Data(contentsOf: cacheURL), savedBytes)
            XCTAssertEqual(server.requests.count - requestsBefore, expectedRequests,
                "Ordinary requests respect backoff; manual retry can attempt recovery")
        }
        server.fail = false
        let recovered = try await service.snapshot(setID: "30th-c", retry: true)
        XCTAssertEqual(recovered.feedBuild, nextBuild)
        XCTAssertGreaterThan(recovered.fetchedAt, saved.fetchedAt)
        XCTAssertGreaterThan(recovered.validatedAt, saved.validatedAt)
        XCTAssertNotEqual(try Data(contentsOf: cacheURL), savedBytes)
    }

    func testManualRetryReportsMarkerOutageAndKeepsTheSavedSnapshot() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        let saved = try await service.snapshot(setID: "30th-c", retry: false)
        server.advance(2 * 60 * 60)
        server.publish(build: "2026-09-30T00:00:00Z")
        server.fail = true
        do { _ = try await service.snapshot(setID: "30th-c", retry: true); XCTFail("Manual failure returned a cached success") }
        catch {}
        let result = try await service.snapshot(setID: "30th-c", retry: false)
        XCTAssertEqual(result.fetchedAt, saved.fetchedAt)
        XCTAssertEqual(result.validatedAt, saved.validatedAt)
        XCTAssertEqual(server.requests.count, 4, "Only the publication check failed")
    }

    func testManualRetryCannotInheritAnOrdinaryRequestsCachedFailureFallback() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        let saved = try await service.snapshot(setID: "30th-c")
        server.advance(7_200)
        server.publish(build: "2026-09-30T00:00:00Z")
        _ = try await service.snapshot(setID: "30th")
        server.fail = true
        server.delay = 0.1
        let count = server.requests.count
        let automatic = Task { try await service.snapshot(setID: "30th-c", retry: false) }
        for _ in 0..<200 where server.requests.count == count {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertGreaterThan(server.requests.count, count)
        do { _ = try await service.snapshot(setID: "30th-c", retry: true); XCTFail("Manual request inherited the saved fallback") }
        catch {}
        let ordinary = try await automatic.value
        XCTAssertEqual(ordinary.fetchedAt, saved.fetchedAt)
        XCTAssertEqual(server.requests.count, count + 2, "The manual check retries after the ordinary fallback")
    }

    func testLaggingPublicationFilesKeepFreshSnapshotWithoutAcceptingTheNewBuild() async throws {
        let valid = try server()
        var routes = valid.routes
        let path = "/tcgplayer/3/24837/products"
        routes[path] = MarketMirrorFixture.stamped(try XCTUnwrap(routes[path]), capturedAt: date,
            build: "2026-09-29T20:05:57+0000")
        let server = TCGCSVTestServer(routes: routes, now: date)
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        let saved = try await service.snapshot(setID: "30th-c", retry: false)
        let cacheURL = root.appendingPathComponent("3-24837.json")
        let savedBytes = try Data(contentsOf: cacheURL)
        server.advance(2 * 60 * 60)
        server.publish(build: "2026-09-30T00:00:00Z")
        _ = try await service.snapshot(setID: "30th", retry: false)
        let requestsBefore = server.requests.count
        let result = try await service.snapshot(setID: "30th-c", retry: false)
        XCTAssertEqual(result.feedBuild, saved.feedBuild, "Mixed new files must never replace saved evidence")
        XCTAssertEqual(result.valuesByCardID, saved.valuesByCardID)
        XCTAssertEqual(result.fetchedAt, saved.fetchedAt)
        XCTAssertEqual(result.validatedAt, saved.validatedAt)
        XCTAssertEqual(try Data(contentsOf: cacheURL), savedBytes)
        XCTAssertEqual(server.requests.count - requestsBefore, 3, "Only one marker recheck is allowed")
    }

    func testManualFailureKeepsTheDatedSnapshotForOfflinePresentation() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        let original = try await service.snapshot(setID: "30th-c", retry: false)
        server.advance(7 * 86_400 - 1)
        server.fail = true
        server.advanceOnNextResponse(2)
        do {
            _ = try await service.snapshot(setID: "30th-c", retry: true)
            XCTFail("A manual check must report the provider failure")
        } catch PriceQuoteError.providerUnavailable {}
        let requestCount = server.requests.count
        let saved = try await service.snapshot(setID: "30th-c", retry: false)
        XCTAssertEqual(saved.fetchedAt, original.fetchedAt)
        XCTAssertEqual(saved.valuesByCardID, original.valuesByCardID)
        XCTAssertEqual(server.requests.count, requestCount)
    }

    func testStaleSnapshotReturnsWhileBackgroundPublicationUpdatesDiskAndMemory() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        let original = try await service.snapshot(setID: "30th-c")
        let file = root.appendingPathComponent("3-24837.json")
        server.advance(7 * 3600)
        server.delay = 0.1
        server.publish(build: ISO8601DateFormatter().string(from: server.now.addingTimeInterval(-60)))
        let stale = try await service.snapshot(setID: "30th-c")
        XCTAssertEqual(stale.fetchedAt, original.fetchedAt)
        for _ in 0..<200 {
            let saved = try JSONDecoder().decode(TCGCSVProductPriceSource.Snapshot.self, from: Data(contentsOf: file))
            if saved.fetchedAt > original.fetchedAt { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let updated = try await service.snapshot(setID: "30th-c")
        XCTAssertGreaterThan(updated.fetchedAt, original.fetchedAt)
        XCTAssertEqual(server.requests.count, 6)
    }

    func testUnchangedPublicationRevalidatesWithETagAcrossMarkerRecreation() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let base = MarketMirrorFixture.baseURL
        let defaultsKey = "MirrorMarkerTest.\(UUID())"
        defer {
            TCGCSVTestURLProtocol.server = nil
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removeObject(forKey: "\(defaultsKey)|\(base.absoluteString)")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        func marker() -> TCGCSVMirrorBuildMarker {
            TCGCSVMirrorBuildMarker(baseURL: base, session: session, now: { server.now },
                                    defaultsKey: defaultsKey, storageDirectory: root)
        }
        let initial = PokemonTCGCSVPriceService(session: session, baseURL: base, cacheDirectory: root,
            now: { server.now }, spacing: 0, marker: marker())
        let saved = try await initial.snapshot(setID: "30th")
        let reopenedMarker = marker()
        let build = try await reopenedMarker.currentBuild()
        XCTAssertEqual(build, saved.feedBuild)
        XCTAssertEqual(server.requests.count, 3, "A cold launch reuses the persisted marker check")
        server.advance(7 * 3600)
        let reopened = PokemonTCGCSVPriceService(session: session, baseURL: base, cacheDirectory: root,
            now: { server.now }, spacing: 0, marker: reopenedMarker)
        let unchanged = try await reopened.snapshot(setID: "30th", retry: true)
        XCTAssertEqual(unchanged.fetchedAt, saved.fetchedAt)
        XCTAssertEqual(unchanged.validatedAt, server.now)
        XCTAssertEqual(server.requests.count, 4)
        XCTAssertEqual(server.requests.last?.url?.lastPathComponent, "last-updated.txt")
        XCTAssertEqual(server.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"\(build)\"")
    }

    private func v2Fixture(server: TCGCSVTestServer, sourceBuild: String, amount: Double,
                           capturedAt: Date, install: Bool = true) throws -> (id: String, pointer: Data) {
        let products = Data(#"{"success":true,"errors":[],"results":[{"productId":1,"categoryId":71,"groupId":1,"name":"Fixture","extendedData":[]}]}"#.utf8)
        let prices = try JSONSerialization.data(withJSONObject: ["success": true, "errors": [],
            "results": [["productId": 1, "subTypeName": "Normal", "marketPrice": amount]]])
        let bodies = [
            "index.json": Data("{}".utf8), "last-updated.txt": Data((sourceBuild + "\n").utf8),
            "scopes/one-piece.json": Data("{}".utf8), "scopes/yugioh.json": Data("{}".utf8),
            "tcgplayer/71/1/products": MarketMirrorFixture.stamped(products, capturedAt: capturedAt, build: sourceBuild),
            "tcgplayer/71/1/prices": MarketMirrorFixture.stamped(prices, capturedAt: capturedAt, build: sourceBuild)
        ]
        let entries: [[String: Any]] = bodies.keys.sorted().map { path in
            let raw = bodies[path]!
            return ["path": path, "sha256": SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined(),
                    "byteCount": raw.count]
        }
        var pointer: [String: Any] = ["schemaVersion": 2, "sourceBuild": sourceBuild, "files": entries]
        var canonical = try JSONSerialization.data(withJSONObject: pointer, options: [.sortedKeys, .withoutEscapingSlashes])
        canonical.append(10)
        let buildID = SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
        pointer["build"] = buildID
        var raw = try JSONSerialization.data(withJSONObject: pointer, options: [.sortedKeys, .withoutEscapingSlashes])
        raw.append(10)
        if install {
            for (path, body) in bodies { server.setRawRoute("/market-prices/v2/builds/\(buildID)/\(path)", body) }
            server.setRawRoute("/market-prices/v2/latest.json", raw)
        }
        return (buildID, raw)
    }

    func testV2CorrectedSameDayBuildRefetchesExactImmutablePairAndRetainsOnOutage() async throws {
        let server = TCGCSVTestServer(routes: [:], now: date)
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let base = URL(string: "https://price-fixture.example/market-prices/v2")!
        let source = TCGCSVProductPriceSource(baseURL: base, session: session, cacheDirectory: root,
                                             now: { server.now }, spacing: 0)
        let build = "2026-09-29T20:05:57+0000"
        let capture = server.now
        let first = try v2Fixture(server: server, sourceBuild: build, amount: 4, capturedAt: capture)
        func quote() async throws -> NormalizedPrice {
            let lookup = try await source.quote(category: 71, group: 1, productID: 1, name: "Fixture",
                number: nil, lane: "Normal", minimumFetchedAt: nil)
            guard case let .price(value) = lookup else { throw PriceQuoteError.providerUnavailable }
            return value
        }
        let original = try await quote()
        XCTAssertEqual(original.unitMarketPriceUSD, 4)
        XCTAssertEqual(original.fetchedAt, capture)
        XCTAssertTrue(server.requests.contains { $0.url?.path.contains(first.id) == true })
        let corrected = try v2Fixture(server: server, sourceBuild: build, amount: 9, capturedAt: capture)
        XCTAssertNotEqual(first.id, corrected.id)
        let updated = try await TCGCSVPriceMirror.$explicitBuildRecheck.withValue(.init()) { try await quote() }
        XCTAssertEqual(updated.unitMarketPriceUSD, 9)
        XCTAssertEqual(updated.fetchedAt, capture)
        let correctedRequests = server.requests.filter { $0.url?.path.contains(corrected.id) == true }
        XCTAssertEqual(correctedRequests.count, 2)
        server.advance(8 * 3600)
        server.fail = true
        let fallback = try await TCGCSVPriceMirror.$awaitsRevalidation.withValue(true) {
            try await TCGCSVPriceMirror.$explicitBuildRecheck.withValue(.init()) { try await quote() }
        }
        XCTAssertEqual(fallback.unitMarketPriceUSD, 9)
        XCTAssertEqual(fallback.fetchedAt, capture)
        XCTAssertEqual(fallback.retainedAfterRefreshFailure, true)
    }

    func testV2RejectsTamperedBytesAndDoesNotDowngradeAfterAcceptance() async throws {
        let server = TCGCSVTestServer(routes: [:], now: date)
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let base = URL(string: "https://price-fixture.example/market-prices/v2")!
        let source = TCGCSVProductPriceSource(baseURL: base, session: session, cacheDirectory: root,
                                             now: { server.now }, spacing: 0)
        let build = "2026-09-29T20:05:57+0000"
        let fixture = try v2Fixture(server: server, sourceBuild: build, amount: 4, capturedAt: server.now)
        server.setRawRoute("/market-prices/v2/builds/\(fixture.id)/tcgplayer/71/1/prices", Data("wrong".utf8))
        func quote() async throws -> PriceLookup {
            try await source.quote(category: 71, group: 1, productID: 1, name: "Fixture",
                number: nil, lane: "Normal", minimumFetchedAt: nil, allowsStaleFallback: false)
        }
        do { _ = try await quote(); XCTFail("Accepted tampered immutable bytes") }
        catch PriceQuoteError.providerUnavailable {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("71-1.json").path))
        server.setRawRoute("/market-prices/v2/latest.json", nil)
        do {
            _ = try await TCGCSVPriceMirror.$explicitBuildRecheck.withValue(.init()) { try await quote() }
            XCTFail("Downgraded after accepting v2")
        } catch PriceQuoteError.providerUnavailable {}
        XCTAssertFalse(server.requests.contains { $0.url?.path.hasPrefix("/market-prices/v1/") == true })
    }

    func testV2BootstrapsLegacyOnlyOnMissingPointerAndValidatesManifestIdentity() async throws {
        let build = "2026-09-29T20:05:57+0000"
        let server = TCGCSVTestServer(routes: ["/last-updated.txt": Data(build.utf8)], now: date)
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let base = URL(string: "https://price-fixture.example/market-prices/v2")!
        let marker = TCGCSVMirrorBuildMarker(baseURL: base, session: session, now: { server.now })
        let fallback = try await marker.currentPublication()
        XCTAssertNil(fallback.manifest)
        XCTAssertEqual(fallback.sourceBuild, build)
        XCTAssertEqual(server.requests.map { $0.url?.path }, ["/market-prices/v2/latest.json", "/market-prices/v1/last-updated.txt"])
        let fixture = try v2Fixture(server: server, sourceBuild: build, amount: 4, capturedAt: server.now)
        let accepted = try await marker.currentPublication(forceRefresh: true)
        XCTAssertEqual(accepted.manifest?.build, fixture.id)
        let unchanged = try await marker.currentPublication(forceRefresh: true)
        XCTAssertEqual(unchanged.manifest?.build, fixture.id)
        XCTAssertNotNil(server.requests.last?.value(forHTTPHeaderField: "If-None-Match"))
        var bad = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture.pointer) as? [String: Any])
        bad["build"] = String(repeating: "a", count: 64)
        server.setRawRoute("/market-prices/v2/latest.json", try JSONSerialization.data(withJSONObject: bad))
        do { _ = try await marker.currentPublication(forceRefresh: true); XCTFail("Accepted a false build identity") }
        catch PriceQuoteError.providerUnavailable {}
    }

    func testV1ToV2UpgradePreservesCachedPricesOfflineAndRetainsBuildIDWhenOnline() async throws {
        let build = "2026-09-29T20:05:57+0000"
        let capture = date
        let server = TCGCSVTestServer(routes: [
            "/last-updated.txt": Data(build.utf8),
            "/tcgplayer/71/1/products": Data(#"{"success":true,"errors":[],"results":[{"productId":1,"categoryId":71,"groupId":1,"name":"Fixture","extendedData":[]}]}"#.utf8),
            "/tcgplayer/71/1/prices": Data(#"{"success":true,"errors":[],"results":[{"productId":1,"subTypeName":"Normal","marketPrice":4}]}"#.utf8),
        ], now: capture)
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        // Populate existing v1 disk cache before upgrading.
        let v1Base = URL(string: "https://catalog.scan-stash.com/market-prices/v1")!
        let v1Source = TCGCSVProductPriceSource(baseURL: v1Base, session: session, cacheDirectory: root,
                                                now: { server.now }, spacing: 0)
        guard case let .price(v1Price) = try await v1Source.quote(
            category: 71, group: 1, productID: 1, name: "Fixture", number: nil, lane: "Normal", minimumFetchedAt: nil
        ) else { return XCTFail("Expected v1 price before upgrade") }
        XCTAssertEqual(v1Price.unitMarketPriceUSD, 4)

        // Upgrade to v2 while offline: existing cached v1 price remains immediately available without restamping.
        server.advance(2 * 3600)
        server.fail = true
        let v2Base = URL(string: "https://catalog.scan-stash.com/market-prices/v2")!
        let offlineUpgraded = TCGCSVProductPriceSource(baseURL: v2Base, session: session, cacheDirectory: root,
                                                       now: { server.now }, spacing: 0)
        let offlineLookup = try await TCGCSVPriceMirror.$awaitsRevalidation.withValue(true) {
            try await offlineUpgraded.quote(
                category: 71, group: 1, productID: 1, name: "Fixture", number: nil, lane: "Normal", minimumFetchedAt: nil
            )
        }
        guard case let .price(offlinePrice) = offlineLookup else {
            return XCTFail("Expected dated cached price during offline upgrade")
        }
        XCTAssertEqual(offlinePrice.unitMarketPriceUSD, 4)
        XCTAssertEqual(offlinePrice.fetchedAt, v1Price.fetchedAt)
        XCTAssertEqual(offlinePrice.retainedAfterRefreshFailure, true)

        // Connectivity returns: an immediate read still serves the cached v1 quote without blocking,
        // and a revalidating refresh fetches the verified immutable v2 build, preserves its original
        // capture date, and records verifiedBuildID in the existing group cache.
        server.fail = false
        let v2Capture = server.now.addingTimeInterval(-60)
        let v2Build = "2026-09-29T22:00:00+0000"
        let fixture = try v2Fixture(server: server, sourceBuild: v2Build, amount: 7.5, capturedAt: v2Capture)
        let onlineUpgraded = TCGCSVProductPriceSource(baseURL: v2Base, session: session, cacheDirectory: root,
                                                      now: { server.now }, spacing: 0)
        let v2Lookup = try await TCGCSVPriceMirror.$awaitsRevalidation.withValue(true) {
            try await TCGCSVPriceMirror.$explicitBuildRecheck.withValue(.init()) {
                try await onlineUpgraded.quote(
                    category: 71, group: 1, productID: 1, name: "Fixture", number: nil, lane: "Normal", minimumFetchedAt: nil
                )
            }
        }
        guard case let .price(v2Price) = v2Lookup else {
            return XCTFail("Expected verified v2 price after connectivity returns")
        }
        XCTAssertEqual(v2Price.unitMarketPriceUSD, 7.5)
        XCTAssertEqual(v2Price.fetchedAt, v2Capture)
        XCTAssertNil(v2Price.retainedAfterRefreshFailure)

        let diskData = try Data(contentsOf: root.appendingPathComponent("71-1.json"))
        let saved = try JSONDecoder().decode(TCGCSVProductPriceSource.Snapshot.self, from: diskData)
        XCTAssertEqual(saved.verifiedBuildID, fixture.id)
        XCTAssertEqual(saved.sourceBuild, v2Build)
    }

    func testV2NoDowngradePersistsAcrossRelaunchAndRejectsErrorsAndOlderBuilds() async throws {
        let server = TCGCSVTestServer(routes: ["/last-updated.txt": Data("2026-09-29T20:05:57+0000".utf8)], now: date)
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaultsKey = "TCGCSVTestMarker.\(UUID().uuidString)"
        let v2Base = URL(string: "https://catalog.scan-stash.com/market-prices/v2")!
        let persistedKey = "\(defaultsKey)|\(v2Base.absoluteString)"
        defer {
            TCGCSVTestURLProtocol.server = nil
            UserDefaults.standard.removeObject(forKey: persistedKey)
            try? FileManager.default.removeItem(at: root)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        // Before accepting v2, server outage (500/fail) or invalid manifest must NOT downgrade to v1.
        server.fail = true
        let initialMarker = TCGCSVMirrorBuildMarker(baseURL: v2Base, session: session, now: { server.now },
                                                    defaultsKey: defaultsKey, storageDirectory: root)
        do { _ = try await initialMarker.currentPublication(); XCTFail("Outage must not downgrade to v1") }
        catch PriceQuoteError.providerUnavailable {}
        XCTAssertFalse(server.requests.contains { $0.url?.path.hasPrefix("/market-prices/v1/") == true })

        server.fail = false
        server.setRawRoute("/market-prices/v2/latest.json", Data("{invalid".utf8))
        do { _ = try await initialMarker.currentPublication(forceRefresh: true); XCTFail("Invalid manifest must not downgrade to v1") }
        catch PriceQuoteError.providerUnavailable {}
        XCTAssertFalse(server.requests.contains { $0.url?.path.hasPrefix("/market-prices/v1/") == true })

        // Accept a valid v2 publication and verify persistence across relaunch (new marker with same defaultsKey).
        let newerBuild = "2026-09-29T20:05:57+0000"
        let acceptedFixture = try v2Fixture(server: server, sourceBuild: newerBuild, amount: 5, capturedAt: server.now)
        let accepted = try await initialMarker.currentPublication(forceRefresh: true)
        XCTAssertEqual(accepted.manifest?.build, acceptedFixture.id)
        XCTAssertNil(UserDefaults.standard.object(forKey: persistedKey),
                     "v2 manifest persistence must use file storage, not UserDefaults")

        let relaunchedMarker = TCGCSVMirrorBuildMarker(baseURL: v2Base, session: session, now: { server.now },
                                                       defaultsKey: defaultsKey, storageDirectory: root)
        let persisted = await relaunchedMarker.lastKnownPublication()
        XCTAssertEqual(persisted?.manifest?.build, acceptedFixture.id)

        // After relaunch, a missing v2 pointer (404) must NOT downgrade to v1.
        server.setRawRoute("/market-prices/v2/latest.json", nil)
        do { _ = try await relaunchedMarker.currentPublication(forceRefresh: true); XCTFail("Relaunched v2 client must not downgrade on 404") }
        catch PriceQuoteError.providerUnavailable {}
        XCTAssertFalse(server.requests.contains { $0.url?.path.hasPrefix("/market-prices/v1/") == true })

        // Older sourceBuild returned by the server must be rejected.
        _ = try v2Fixture(server: server, sourceBuild: "2026-09-28T20:05:57+0000", amount: 3, capturedAt: server.now.addingTimeInterval(-86_400))
        do { _ = try await relaunchedMarker.currentPublication(forceRefresh: true); XCTFail("Older v2 sourceBuild must be rejected") }
        catch PriceQuoteError.providerUnavailable {}

        // Missing immutable group file must fail closed without caching.
        let validFixture = try v2Fixture(server: server, sourceBuild: newerBuild, amount: 6, capturedAt: server.now)
        server.setRawRoute("/market-prices/v2/builds/\(validFixture.id)/tcgplayer/71/1/prices", nil)
        let source = TCGCSVProductPriceSource(baseURL: v2Base, session: session, cacheDirectory: root,
                                              now: { server.now }, marker: relaunchedMarker, spacing: 0)
        do {
            _ = try await TCGCSVPriceMirror.$explicitBuildRecheck.withValue(.init()) {
                try await source.quote(category: 71, group: 1, productID: 1, name: "Fixture",
                                       number: nil, lane: "Normal", minimumFetchedAt: nil, allowsStaleFallback: false)
            }
            XCTFail("Missing immutable group file must fail closed")
        } catch PriceQuoteError.providerUnavailable {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("71-1.json").path))
    }

    func testV1AndV2ReturnIdenticalFourGamePricesAndTimestampsForSameBuild() async throws {
        let build = "2026-09-29T20:05:57+0000"
        let capture = date
        struct Case { let category: Int; let group: Int; let productID: Int; let name: String; let lane: String; let amount: Double }
        let cases = [
            Case(category: 3, group: 10, productID: 101, name: "Pikachu", lane: "Holofoil", amount: 12.25),
            Case(category: 68, group: 20, productID: 201, name: "Monkey.D.Luffy", lane: "Foil", amount: 8.50),
            Case(category: 71, group: 30, productID: 301, name: "Elsa", lane: "Cold Foil", amount: 44.00),
            Case(category: 2, group: 40, productID: 401, name: "Blue-Eyes White Dragon", lane: "1st Edition", amount: 19.75),
        ]

        var v1Routes: [String: Data] = ["/last-updated.txt": Data((build + "\n").utf8)]
        var v2Bodies: [String: Data] = [
            "index.json": Data("{}".utf8),
            "last-updated.txt": Data((build + "\n").utf8),
            "scopes/one-piece.json": Data("{}".utf8),
            "scopes/yugioh.json": Data("{}".utf8),
        ]
        for item in cases {
            let productsRaw = try JSONSerialization.data(withJSONObject: [
                "success": true, "errors": [],
                "results": [["productId": item.productID, "categoryId": item.category, "groupId": item.group,
                             "name": item.name, "extendedData": []]],
            ])
            let pricesRaw = try JSONSerialization.data(withJSONObject: [
                "success": true, "errors": [],
                "results": [
                    ["productId": item.productID, "subTypeName": item.lane, "marketPrice": item.amount],
                    ["productId": item.productID, "subTypeName": "Normal", "marketPrice": NSNull()],
                ],
            ])
            let prodPath = "tcgplayer/\(item.category)/\(item.group)/products"
            let pricePath = "tcgplayer/\(item.category)/\(item.group)/prices"
            v1Routes["/" + prodPath] = productsRaw
            v1Routes["/" + pricePath] = pricesRaw
            v2Bodies[prodPath] = MarketMirrorFixture.stamped(productsRaw, capturedAt: capture, build: build)
            v2Bodies[pricePath] = MarketMirrorFixture.stamped(pricesRaw, capturedAt: capture, build: build)
        }
        let server = TCGCSVTestServer(routes: v1Routes, now: capture)
        let entries: [[String: Any]] = v2Bodies.keys.sorted().map { path in
            let raw = v2Bodies[path]!
            return ["path": path, "sha256": SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined(), "byteCount": raw.count]
        }
        var pointer: [String: Any] = ["schemaVersion": 2, "sourceBuild": build, "files": entries]
        var canonical = try JSONSerialization.data(withJSONObject: pointer, options: [.sortedKeys, .withoutEscapingSlashes])
        canonical.append(10)
        let buildID = SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
        pointer["build"] = buildID
        var pointerRaw = try JSONSerialization.data(withJSONObject: pointer, options: [.sortedKeys, .withoutEscapingSlashes])
        pointerRaw.append(10)
        for (path, body) in v2Bodies { server.setRawRoute("/market-prices/v2/builds/\(buildID)/\(path)", body) }
        server.setRawRoute("/market-prices/v2/latest.json", pointerRaw)

        TCGCSVTestURLProtocol.server = server
        let rootV1 = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let rootV2 = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            TCGCSVTestURLProtocol.server = nil
            try? FileManager.default.removeItem(at: rootV1)
            try? FileManager.default.removeItem(at: rootV2)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let sourceV1 = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
            session: session, cacheDirectory: rootV1, now: { server.now }, spacing: 0
        )
        let sourceV2 = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v2")!,
            session: session, cacheDirectory: rootV2, now: { server.now }, spacing: 0
        )

        for item in cases {
            let q1 = try await sourceV1.quote(category: item.category, group: item.group, productID: item.productID,
                                              name: item.name, number: nil, lane: item.lane, minimumFetchedAt: nil)
            let q2 = try await sourceV2.quote(category: item.category, group: item.group, productID: item.productID,
                                              name: item.name, number: nil, lane: item.lane, minimumFetchedAt: nil)
            XCTAssertEqual(q1, q2, "v1 and v2 quotes must match for category \(item.category)")
            guard case let .price(p2) = q2 else { return XCTFail("Expected price for category \(item.category)") }
            XCTAssertEqual(p2.unitMarketPriceUSD, item.amount)
            XCTAssertEqual(p2.fetchedAt, capture)

            let missing1 = try await sourceV1.quote(category: item.category, group: item.group, productID: item.productID,
                                                    name: item.name, number: nil, lane: "Normal", minimumFetchedAt: nil)
            let missing2 = try await sourceV2.quote(category: item.category, group: item.group, productID: item.productID,
                                                    name: item.name, number: nil, lane: "Normal", minimumFetchedAt: nil)
            XCTAssertEqual(missing1, .unavailable(.tcgCSV))
            XCTAssertEqual(missing2, .unavailable(.tcgCSV))
        }
    }

    func testV2ManifestMatchesPythonGeneratedParityFixture() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "TCGCSVPriceV2ManifestParity", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let manifest = try JSONDecoder().decode(TCGCSVPriceManifest.self, from: data)
        let expectedBuildID = "cc512246f9c9cc6ba430eb79dc898c7df19e0d5b9b233cdd785986c8ab7c0aee"
        XCTAssertEqual(manifest.build, expectedBuildID)
        XCTAssertEqual(manifest.sourceBuild, "2026-11-27T20:05:57+0000")
        let checkTime = try XCTUnwrap(TCGCSVPriceMirror.timestamp("2026-11-27T21:00:00Z"))
        try manifest.validate(now: checkTime)

        // Mutating any manifest entry invalidates the Python-generated build ID.
        var tamperedFiles = manifest.files
        tamperedFiles[0] = TCGCSVPriceManifest.File(
            path: tamperedFiles[0].path,
            sha256: String(repeating: "0", count: 64),
            byteCount: tamperedFiles[0].byteCount
        )
        let tampered = TCGCSVPriceManifest(
            schemaVersion: manifest.schemaVersion,
            sourceBuild: manifest.sourceBuild,
            build: manifest.build,
            files: tamperedFiles
        )
        XCTAssertThrowsError(try tampered.validate(now: checkTime))
    }

    func testV2ManifestAcceptsUnknownCategoriesFutureScopesAndOver1804Files() async throws {
        let sourceBuild = "2026-09-29T20:05:57+0000"
        let dummyHash = String(repeating: "a", count: 64)

        func makeSignedManifest(files: [TCGCSVPriceManifest.File]) throws -> (manifest: TCGCSVPriceManifest, raw: Data) {
            let sorted = files.sorted { $0.path < $1.path }
            let entries: [[String: Any]] = sorted.map {
                ["path": $0.path, "sha256": $0.sha256, "byteCount": $0.byteCount]
            }
            var doc: [String: Any] = ["schemaVersion": 2, "sourceBuild": sourceBuild, "files": entries]
            var canonical = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes])
            canonical.append(10)
            let buildID = TCGCSVPriceManifest.sha256(canonical)
            doc["build"] = buildID
            var raw = try JSONSerialization.data(withJSONObject: doc, options: [.sortedKeys, .withoutEscapingSlashes])
            raw.append(10)
            let manifest = try JSONDecoder().decode(TCGCSVPriceManifest.self, from: raw)
            return (manifest, raw)
        }

        // 1. Unknown/future TCGPlayer category IDs (e.g. 1, 999) and future scope files (scopes/magic.json)
        //    must be accepted without rejecting the manifest, while known groups remain readable.
        let products = MarketMirrorFixture.stamped(
            Data(#"{"success":true,"errors":[],"results":[{"productId":1,"categoryId":71,"groupId":1,"name":"Fixture","extendedData":[]}]}"#.utf8),
            capturedAt: date, build: sourceBuild
        )
        let prices = MarketMirrorFixture.stamped(
            Data(#"{"success":true,"errors":[],"results":[{"productId":1,"subTypeName":"Normal","marketPrice":11.25}]}"#.utf8),
            capturedAt: date, build: sourceBuild
        )
        let futureEntries: [TCGCSVPriceManifest.File] = [
            .init(path: "index.json", sha256: dummyHash, byteCount: 64),
            .init(path: "last-updated.txt", sha256: dummyHash, byteCount: 25),
            .init(path: "scopes/magic.json", sha256: dummyHash, byteCount: 64),
            .init(path: "scopes/one-piece.json", sha256: dummyHash, byteCount: 64),
            .init(path: "scopes/yugioh.json", sha256: dummyHash, byteCount: 64),
            .init(path: "tcgplayer/1/500/products", sha256: dummyHash, byteCount: 128),
            .init(path: "tcgplayer/1/500/prices", sha256: dummyHash, byteCount: 128),
            .init(path: "tcgplayer/71/1/products", sha256: TCGCSVPriceManifest.sha256(products), byteCount: products.count),
            .init(path: "tcgplayer/71/1/prices", sha256: TCGCSVPriceManifest.sha256(prices), byteCount: prices.count),
            .init(path: "tcgplayer/999/42/products", sha256: dummyHash, byteCount: 128),
            .init(path: "tcgplayer/999/42/prices", sha256: dummyHash, byteCount: 128),
        ]
        let futureManifest = try makeSignedManifest(files: futureEntries)
        try futureManifest.manifest.validate(now: date)

        let server = TCGCSVTestServer(routes: [:], now: date)
        server.setRawRoute("/market-prices/v2/latest.json", futureManifest.raw)
        server.setRawRoute("/market-prices/v2/builds/\(futureManifest.manifest.build)/tcgplayer/71/1/products", products)
        server.setRawRoute("/market-prices/v2/builds/\(futureManifest.manifest.build)/tcgplayer/71/1/prices", prices)
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let source = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v2")!,
            session: session, cacheDirectory: root, now: { server.now }, spacing: 0
        )
        guard case let .price(quoted) = try await source.quote(
            category: 71, group: 1, productID: 1, name: "Fixture", number: nil, lane: "Normal", minimumFetchedAt: nil
        ) else { return XCTFail("Expected quote from known category alongside unknown future categories") }
        XCTAssertEqual(quoted.unitMarketPriceUSD, 11.25)

        // 2. Manifests exceeding the old 1,804-file cap (e.g. 2,004 files = 1,000 groups + 4 metadata files)
        //    must be accepted cleanly.
        var largeEntries: [TCGCSVPriceManifest.File] = [
            .init(path: "index.json", sha256: dummyHash, byteCount: 64),
            .init(path: "last-updated.txt", sha256: dummyHash, byteCount: 25),
            .init(path: "scopes/one-piece.json", sha256: dummyHash, byteCount: 64),
            .init(path: "scopes/yugioh.json", sha256: dummyHash, byteCount: 64),
        ]
        for groupID in 1...1_000 {
            largeEntries.append(.init(path: "tcgplayer/3/\(groupID)/products", sha256: dummyHash, byteCount: 256))
            largeEntries.append(.init(path: "tcgplayer/3/\(groupID)/prices", sha256: dummyHash, byteCount: 256))
        }
        XCTAssertEqual(largeEntries.count, 2_004)
        let largeManifest = try makeSignedManifest(files: largeEntries)
        try largeManifest.manifest.validate(now: date)

        // 3. Unsafe paths, zero category IDs, and unpaired products/prices still fail closed.
        for badPath in [
            "tcgplayer/0/1/products",
            "tcgplayer/abc/1/products",
            "tcgplayer/3/1/../prices",
            "scopes/BadUpper.json",
        ] {
            var badEntries = futureEntries
            badEntries.append(.init(path: badPath, sha256: dummyHash, byteCount: 64))
            let badManifest = try makeSignedManifest(files: badEntries)
            XCTAssertThrowsError(try badManifest.manifest.validate(now: date), "Must reject path \(badPath)")
        }
        let unpaired = futureEntries.filter { $0.path != "tcgplayer/999/42/prices" }
        XCTAssertThrowsError(try makeSignedManifest(files: unpaired).manifest.validate(now: date))
    }

    func testV2MarkerPersistsManifestToFileStorageNotUserDefaultsAndMigratesLegacy() async throws {
        let build = "2026-09-29T20:05:57+0000"
        let server = TCGCSVTestServer(routes: [:], now: date)
        let fixture = try v2Fixture(server: server, sourceBuild: build, amount: 8.5, capturedAt: server.now)
        TCGCSVTestURLProtocol.server = server
        let storageDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaultsKey = "TCGCSVFileStorageTest.\(UUID().uuidString)"
        let v2Base = URL(string: "https://catalog.scan-stash.com/market-prices/v2")!
        let legacyScopedKey = "\(defaultsKey)|\(v2Base.absoluteString)"
        defer {
            TCGCSVTestURLProtocol.server = nil
            UserDefaults.standard.removeObject(forKey: legacyScopedKey)
            try? FileManager.default.removeItem(at: storageDir)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        // 1. Fresh v2 marker writes to storageDirectory file, NOT UserDefaults, and survives relaunch.
        let marker = TCGCSVMirrorBuildMarker(baseURL: v2Base, session: session, now: { server.now },
                                             defaultsKey: defaultsKey, storageDirectory: storageDir)
        let accepted = try await marker.currentPublication(forceRefresh: true)
        XCTAssertEqual(accepted.manifest?.build, fixture.id)
        XCTAssertNil(UserDefaults.standard.object(forKey: legacyScopedKey))
        let storedFiles = try FileManager.default.contentsOfDirectory(at: storageDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(storedFiles.count, 1)

        let relaunched = TCGCSVMirrorBuildMarker(baseURL: v2Base, session: session, now: { server.now },
                                                 defaultsKey: defaultsKey, storageDirectory: storageDir)
        let restored = await relaunched.lastKnownPublication()
        XCTAssertEqual(restored?.manifest?.build, fixture.id)

        // 2. Legacy UserDefaults blob is migrated to file storage and deleted from UserDefaults on init.
        let legacyBytes = try Data(contentsOf: storedFiles[0])
        try FileManager.default.removeItem(at: storedFiles[0])
        UserDefaults.standard.set(legacyBytes, forKey: legacyScopedKey)
        XCTAssertNotNil(UserDefaults.standard.data(forKey: legacyScopedKey))

        let migrated = TCGCSVMirrorBuildMarker(baseURL: v2Base, session: session, now: { server.now },
                                               defaultsKey: defaultsKey, storageDirectory: storageDir)
        let migratedPub = await migrated.lastKnownPublication()
        XCTAssertEqual(migratedPub?.manifest?.build, fixture.id)
        XCTAssertNil(UserDefaults.standard.object(forKey: legacyScopedKey),
                     "Legacy UserDefaults manifest blob must be removed after migrating to file storage")
        let migratedFiles = try FileManager.default.contentsOfDirectory(at: storageDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(migratedFiles.count, 1)
    }

    func testProductMirrorKeepsDatedOutageFallbackAndEnforcesWatermark() async throws {
        let server = TCGCSVTestServer(routes: [
            "/last-updated.txt": Data("2026-09-29T20:05:57+0000".utf8),
            "/tcgplayer/71/1/products": Data(#"{"success":true,"errors":[],"results":[{"productId":1,"categoryId":71,"groupId":1,"name":"Fixture","extendedData":[]}]}"#.utf8),
            "/tcgplayer/71/1/prices": Data(#"{"success":true,"errors":[],"results":[{"productId":1,"subTypeName":"Normal","marketPrice":4}]}"#.utf8),
        ], now: date)
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TCGCSVTestURLProtocol.self]
        let source = TCGCSVProductPriceSource(baseURL: MarketMirrorFixture.baseURL,
            session: URLSession(configuration: configuration), cacheDirectory: root, now: { server.now })
        func quote(_ watermark: Date? = nil, allowsStaleFallback: Bool = true) async throws -> PriceLookup {
            try await source.quote(category: 71, group: 1, productID: 1, name: "Fixture", number: nil,
                lane: "Normal", minimumFetchedAt: watermark,
                allowsStaleFallback: allowsStaleFallback)
        }
        guard case let .price(original) = try await quote() else { return XCTFail("Expected a saved quote") }
        let count = server.requests.count
        let fresh = try await quote()
        XCTAssertEqual(fresh, .price(original))
        XCTAssertEqual(server.requests.count, count)
        server.advance(2 * 86_400)
        server.fail = true
        let stale = try await quote()
        XCTAssertEqual(stale, .price(original))
        do {
            _ = try await quote(allowsStaleFallback: false)
            XCTFail("A current check cannot report a saved quote after the provider fails")
        } catch PriceQuoteError.providerUnavailable {}
        do {
            _ = try await quote(original.fetchedAt)
            XCTFail("A snapshot at the watermark must be rejected")
        } catch PriceQuoteError.providerUnavailable {}
        server.advance(29 * 86_400)
        let historical = try await quote()
        XCTAssertEqual(historical, .price(original))
        XCTAssertEqual(PriceDisplay.freshness(asOf: original.fetchedAt, now: server.now), .historical)
    }

    /// A cached group days old must not be shown as a stale price while the
    /// healthy mirror's newer build is one request away. It stands in only
    /// when that check fails (see the outage test above).
    func testBrowseQuoteWaitsForNewerBuildWhenCachedCaptureIsNoLongerCurrent() async throws {
        let products = Data(#"{"success":true,"errors":[],"results":[{"productId":1,"categoryId":71,"groupId":1,"name":"Fixture","extendedData":[]}]}"#.utf8)
        let server = TCGCSVTestServer(routes: [
            "/last-updated.txt": Data("2026-09-29T20:05:57+0000".utf8),
            "/tcgplayer/71/1/products": products,
            "/tcgplayer/71/1/prices": Data(#"{"success":true,"errors":[],"results":[{"productId":1,"subTypeName":"Normal","marketPrice":4}]}"#.utf8),
        ], now: date)
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TCGCSVTestURLProtocol.self]
        let source = TCGCSVProductPriceSource(baseURL: MarketMirrorFixture.baseURL,
            session: URLSession(configuration: configuration), cacheDirectory: root, now: { server.now })
        func quote() async throws -> PriceLookup {
            try await source.quote(category: 71, group: 1, productID: 1, name: "Fixture", number: nil,
                lane: "Normal", minimumFetchedAt: nil)
        }
        guard case let .price(original) = try await quote() else { return XCTFail("Expected a quote") }

        server.advance(10 * 86_400)
        server.publish(build: ISO8601DateFormatter().string(from: server.now.addingTimeInterval(-60)))
        server.setRawRoute("/tcgplayer/71/1/prices",
            Data(#"{"success":true,"errors":[],"results":[{"productId":1,"subTypeName":"Normal","marketPrice":5}]}"#.utf8))
        guard case let .price(updated) = try await quote() else { return XCTFail("Expected a quote") }
        XCTAssertEqual(updated.unitMarketPriceUSD, 5)
        XCTAssertGreaterThan(updated.fetchedAt, original.fetchedAt)
        XCTAssertEqual(PriceDisplay.freshness(asOf: updated.fetchedAt, now: server.now), .current)
    }

    func testCollectionRefreshWaitsForNewerBuildAndFallsBackOnlyAfterFailure() async throws {
        let server = TCGCSVTestServer(routes: [
            "/last-updated.txt": Data("2026-09-29T20:05:57+0000".utf8),
            "/tcgplayer/71/1/products": Data(#"{"success":true,"errors":[],"results":[{"productId":1,"categoryId":71,"groupId":1,"name":"Fixture","extendedData":[]}]}"#.utf8),
            "/tcgplayer/71/1/prices": Data(#"{"success":true,"errors":[],"results":[{"productId":1,"subTypeName":"Normal","marketPrice":4}]}"#.utf8),
        ], now: date)
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TCGCSVTestURLProtocol.self]
        let source = TCGCSVProductPriceSource(baseURL: MarketMirrorFixture.baseURL,
            session: URLSession(configuration: configuration), cacheDirectory: root, now: { server.now })
        func collectionQuote() async throws -> PriceLookup {
            try await TCGCSVPriceMirror.$awaitsRevalidation.withValue(true) {
                try await source.quote(category: 71, group: 1, productID: 1, name: "Fixture", number: nil,
                    lane: "Normal", minimumFetchedAt: nil, allowsStaleFallback: true)
            }
        }
        guard case let .price(original) = try await collectionQuote() else { return XCTFail("Expected a quote") }
        server.advance(7 * 3600)
        server.publish(build: ISO8601DateFormatter().string(from: server.now.addingTimeInterval(-60)))
        server.delay = 0.05
        guard case let .price(updated) = try await collectionQuote() else { return XCTFail("Expected a quote") }
        XCTAssertGreaterThan(updated.fetchedAt, original.fetchedAt,
            "A collection refresh must wait for the newer build, not return the cached group")
        server.delay = 0
        server.advance(7 * 3600)
        server.publish(build: ISO8601DateFormatter().string(from: server.now.addingTimeInterval(-60)))
        server.fail = true
        guard case let .price(afterFailure) = try await collectionQuote() else { return XCTFail("Expected the kept quote") }
        XCTAssertEqual(afterFailure.unitMarketPriceUSD, updated.unitMarketPriceUSD, "After a failed check the dated quote is kept")
        XCTAssertEqual(afterFailure.fetchedAt, updated.fetchedAt, "Keeping it does not restamp its capture date")
        XCTAssertEqual(afterFailure.retainedAfterRefreshFailure, true, "The refresh is still reported as failed")
    }

    func testExplicitProductRetryChecksWarmMarkerOnceAndRetainsDatedCollectionQuoteOnFailure() async throws {
        var routes = ["/last-updated.txt": Data("2026-09-29T20:05:57+0000".utf8)]
        for group in 1...2 {
            routes["/tcgplayer/71/\(group)/products"] = Data(#"{"success":true,"errors":[],"results":[{"productId":1,"categoryId":71,"groupId":\#(group),"name":"Fixture","extendedData":[]}]}"#.utf8)
            routes["/tcgplayer/71/\(group)/prices"] = Data(#"{"success":true,"errors":[],"results":[{"productId":1,"subTypeName":"Normal","marketPrice":4}]}"#.utf8)
        }
        let server = TCGCSVTestServer(routes: routes, now: date)
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TCGCSVTestURLProtocol.self]
        let source = TCGCSVProductPriceSource(baseURL: MarketMirrorFixture.baseURL,
            session: URLSession(configuration: configuration), cacheDirectory: root, now: { server.now }, spacing: 0)

        func quote(_ group: Int) async throws -> NormalizedPrice {
            let lookup = try await source.quote(category: 71, group: group, productID: 1, name: "Fixture",
                number: nil, lane: "Normal", minimumFetchedAt: nil)
            return try XCTUnwrap(lookup.usablePrice)
        }
        func markerCount() -> Int { server.requests.filter { $0.url?.lastPathComponent == "last-updated.txt" }.count }

        let original = try await quote(1)
        _ = try await quote(2)
        server.advance(60 * 60)
        server.publish(build: ISO8601DateFormatter().string(from: server.now.addingTimeInterval(-60)))
        let cached = try await quote(1)
        XCTAssertEqual(cached, original)
        XCTAssertEqual(markerCount(), 1)

        let updated = try await TCGCSVPriceMirror.$explicitBuildRecheck.withValue(.init()) {
            let first = try await quote(1)
            let second = try await quote(2)
            XCTAssertEqual(first.fetchedAt, second.fetchedAt)
            return first
        }
        XCTAssertGreaterThan(updated.fetchedAt, original.fetchedAt)
        XCTAssertEqual(markerCount(), 2)

        server.fail = true
        do {
            _ = try await TCGCSVPriceMirror.$explicitBuildRecheck.withValue(.init()) { try await quote(1) }
            XCTFail("A Browse retry must surface the failed check")
        } catch PriceQuoteError.providerUnavailable {}

        let retained = try await TCGCSVPriceMirror.$explicitBuildRecheck.withValue(.init()) {
            try await TCGCSVPriceMirror.$awaitsRevalidation.withValue(true) { try await quote(1) }
        }
        XCTAssertEqual(retained.fetchedAt, updated.fetchedAt)
        XCTAssertEqual(retained.unitMarketPriceUSD, updated.unitMarketPriceUSD)
        XCTAssertEqual(retained.retainedAfterRefreshFailure, true)
        XCTAssertEqual(markerCount(), 4, "Each explicit action checks the marker even during cache backoff")
    }

    @MainActor
    func testBrowseCatalogPriceRefreshBypassesSixHourMarkerCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let start = date
        let build1 = ISO8601DateFormatter().string(from: start.addingTimeInterval(-60))
        let server = TCGCSVTestServer(routes: [
            "/last-updated.txt": Data(build1.utf8),
            "/tcgplayer/3/1840/products": try JSONSerialization.data(withJSONObject: [
                "success": true, "errors": [],
                "results": [[
                    "productId": 732417, "categoryId": 3, "groupId": 1840,
                    "name": "Magmortar - 021/103",
                    "extendedData": [["name": "Number", "value": "021/103"]],
                ]],
            ]),
            "/tcgplayer/3/1840/prices": try JSONSerialization.data(withJSONObject: [
                "success": true, "errors": [],
                "results": [["productId": 732417, "subTypeName": "Normal", "marketPrice": 1.25]],
            ]),
        ], now: start)
        TCGCSVTestURLProtocol.server = server
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let prices = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://price-fixture.example"),
            session: session,
            cacheDirectory: root.appendingPathComponent("prices"),
            now: { server.now },
            spacing: 0
        )
        let store = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: .main)
        let delta = CatalogSet(
            catalogID: .init(game: .pokemon, providerID: "me06"),
            name: "Delta Reign",
            code: "DLR",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 103,
            releaseDate: nil,
            sortRank: 29
        )
        let summary = CatalogCardSummary(
            game: .pokemon,
            providerID: "me06-021",
            setID: delta.catalogID,
            setName: delta.name,
            setCode: delta.code,
            name: "Magmortar",
            collectorNumber: "021",
            thumbnailURL: nil,
            imageURL: nil,
            masterSetVariant: .normal
        )
        try await store.replace(.init(
            manifest: .init(
                schemaVersion: 1,
                rulesVersion: 1,
                generatedAt: start,
                directoryFingerprint: "delta-reign-retry-test",
                entries: [.init(set: delta, providerID: "me06", officialCount: 103,
                                 standardSlotCount: 1, expandedSlotCount: 1, resource: "sets/me06.json")]
            ),
            checklists: [delta.id: [summary]]
        ))
        let browse = BrowseCatalog(
            cache: .init(root: root.appendingPathComponent("browse")),
            pokemonTransport: UnavailablePokemonTransport(),
            pokemonProductPriceSource: prices,
            checklistStore: store,
            now: { server.now }
        )
        func markerCount() -> Int { server.requests.filter { $0.url?.lastPathComponent == "last-updated.txt" }.count }

        let initial = try await browse.price(for: summary, variant: .normal, refreshingPrices: false)
        XCTAssertEqual(initial.usablePrice?.unitMarketPriceUSD, 1.25)
        XCTAssertEqual(markerCount(), 1)

        server.advance(60 * 60)
        try server.setPrice(productID: 732417, groupID: 1840, amount: 4.75)
        server.publish(build: ISO8601DateFormatter().string(from: server.now.addingTimeInterval(-30)))

        let autoCached = try await browse.price(for: summary, variant: .normal, refreshingPrices: false)
        XCTAssertEqual(autoCached.usablePrice?.unitMarketPriceUSD, 1.25)
        XCTAssertEqual(markerCount(), 1)

        let retried = try await browse.price(for: summary, variant: .normal, refreshingPrices: true)
        XCTAssertEqual(retried.usablePrice?.unitMarketPriceUSD, 4.75)
        XCTAssertEqual(markerCount(), 2)
    }

    func testPriceStillServesWhenTheSnapshotCannotBeSavedToDisk() async throws {
        let server = TCGCSVTestServer(routes: [
            "/last-updated.txt": Data("2026-09-29T20:05:57+0000".utf8),
            "/tcgplayer/71/1/products": Data(#"{"success":true,"errors":[],"results":[{"productId":1,"categoryId":71,"groupId":1,"name":"Fixture","extendedData":[]}]}"#.utf8),
            "/tcgplayer/71/1/prices": Data(#"{"success":true,"errors":[],"results":[{"productId":1,"subTypeName":"Normal","marketPrice":4}]}"#.utf8),
        ], now: date)
        TCGCSVTestURLProtocol.server = server
        // A regular file where the cache directory should be makes every write fail,
        // the same outcome as a full disk.
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("not a directory".utf8).write(to: blocker)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: blocker) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TCGCSVTestURLProtocol.self]
        let source = TCGCSVProductPriceSource(baseURL: MarketMirrorFixture.baseURL,
            session: URLSession(configuration: configuration),
            cacheDirectory: blocker.appendingPathComponent("prices"), now: { server.now })
        func quote() async throws -> PriceLookup {
            try await source.quote(category: 71, group: 1, productID: 1, name: "Fixture", number: nil,
                lane: "Normal", minimumFetchedAt: nil)
        }
        guard case let .price(first) = try await quote() else { return XCTFail("Expected a quote without disk") }
        XCTAssertEqual(first.unitMarketPriceUSD, 4)
        server.fail = true
        let duringOutage = try await quote()
        XCTAssertEqual(duringOutage, .price(first), "The in-memory snapshot still serves during an outage")
    }

    func testInMemoryGroupsStayBoundedAndEvictedGroupsReloadFromDisk() async throws {
        var routes = ["/last-updated.txt": Data("2026-09-29T20:05:57+0000".utf8)]
        for group in 1...40 {
            routes["/tcgplayer/71/\(group)/products"] = Data(#"{"success":true,"errors":[],"results":[{"productId":1,"categoryId":71,"groupId":\#(group),"name":"Fixture","extendedData":[]}]}"#.utf8)
            routes["/tcgplayer/71/\(group)/prices"] = Data(#"{"success":true,"errors":[],"results":[{"productId":1,"subTypeName":"Normal","marketPrice":4}]}"#.utf8)
        }
        let server = TCGCSVTestServer(routes: routes, now: date)
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TCGCSVTestURLProtocol.self]
        let source = TCGCSVProductPriceSource(baseURL: MarketMirrorFixture.baseURL,
            session: URLSession(configuration: configuration), cacheDirectory: root, now: { server.now },
            spacing: 0, memoryGroupLimit: 8)
        func quote(_ group: Int) async throws -> PriceLookup {
            try await source.quote(category: 71, group: group, productID: 1, name: "Fixture", number: nil,
                lane: "Normal", minimumFetchedAt: nil)
        }
        for group in 1...40 {
            guard case .price = try await quote(group) else { return XCTFail("Expected a quote for group \(group)") }
            let resident = await source.residentGroupCount
            XCTAssertLessThanOrEqual(resident, 8)
        }
        let requests = server.requests.count
        guard case .price = try await quote(1) else { return XCTFail("An evicted group must still quote") }
        XCTAssertEqual(server.requests.count, requests, "An evicted group reloads from disk, not the network")
    }

    func testCompleteSnapshotOutranksLegacyImportWhateverItsTimestamp() {
        let build = "2026-09-29T20:05:57+0000"
        let legacy = TCGCSVProductPriceSource.Snapshot(products: [], prices: [],
            fetchedAt: date.addingTimeInterval(86_400), sourceBuild: build, legacyPositiveOnly: true)
        let complete = TCGCSVProductPriceSource.Snapshot(products: [], prices: [], fetchedAt: date, sourceBuild: build)
        XCTAssertTrue(complete.isNewer(than: legacy))
        XCTAssertFalse(legacy.isNewer(than: complete))
    }

    func testSetProjectionDownloadsInsteadOfServingCacheWithoutFeedBuild() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let saved = try await makeService(server: server, root: root).snapshot(setID: "30th")
        let file = root.appendingPathComponent("3-24722.json")
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        old.removeValue(forKey: "sourceBuild")
        try JSONSerialization.data(withJSONObject: old).write(to: file)
        let upgraded = try await makeService(server: server, root: root).snapshot(setID: "30th")
        XCTAssertEqual(upgraded.feedBuild, saved.feedBuild)
        XCTAssertEqual(upgraded.valuesByCardID, saved.valuesByCardID)
    }

    func testMirrorStorageMigratesVerifiedFilesAndEvictsLeastRecentlyReadGroup() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let legacy = root.appendingPathComponent("Caches")
        let support = root.appendingPathComponent("Support")
        try manager.createDirectory(at: legacy, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode("fixture")
        let files = TCGCSVSnapshotFiles(directory: support, legacyDirectory: legacy, byteLimit: 2 * data.count)
        let first = legacy.appendingPathComponent("first.json")
        try data.write(to: first)
        let invalid: String? = files.read("first.json", maxBytes: data.count) { _ in false }
        XCTAssertNil(invalid)
        XCTAssertTrue(manager.fileExists(atPath: first.path))
        XCTAssertFalse(manager.fileExists(atPath: support.path))
        let migrated: String? = files.read("first.json", maxBytes: data.count) { $0 == "fixture" }
        XCTAssertEqual(migrated, "fixture")
        XCTAssertFalse(manager.fileExists(atPath: first.path))
        XCTAssertEqual(try support.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        files.save(data, as: "second.json")
        let firstInSupport = support.appendingPathComponent("first.json")
        let second = support.appendingPathComponent("second.json")
        try manager.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: firstInSupport.path)
        try manager.setAttributes([.modificationDate: Date.now.addingTimeInterval(-3_600)], ofItemAtPath: second.path)
        let accessed: String? = files.read("first.json", maxBytes: data.count) { _ in true }
        XCTAssertEqual(accessed, migrated)
        files.save(data, as: "third.json")
        XCTAssertTrue(manager.fileExists(atPath: firstInSupport.path))
        XCTAssertFalse(manager.fileExists(atPath: second.path))
    }

    func testProductMirrorRefetchesLegacySnapshotAndThenChecksOnlyMarker() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { TCGCSVTestURLProtocol.server = nil; try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let marker = TCGCSVMirrorBuildMarker(baseURL: MarketMirrorFixture.baseURL, session: session, now: { server.now })
        func productSource() -> TCGCSVProductPriceSource {
            TCGCSVProductPriceSource(baseURL: MarketMirrorFixture.baseURL, session: session,
                cacheDirectory: root, now: { server.now }, marker: marker)
        }
        let shared = productSource()
        let pokemon = PokemonTCGCSVPriceService(transport: shared)
        let saved = try await pokemon.snapshot(setID: "30th")
        let mapping = try XCTUnwrap(PokemonTCGCSVMapping.entries.first { $0.setID == "30th" })
        func quote(_ source: TCGCSVProductPriceSource) async throws -> PriceLookup {
            try await source.quote(category: 3, group: 24722, productID: mapping.productID,
                name: mapping.productName, number: mapping.printedNumber,
                lane: "Holofoil", minimumFetchedAt: saved.fetchedAt.addingTimeInterval(-1))
        }
        let original = try await quote(shared)
        XCTAssertEqual(server.requests.count, 3, "Set and product prices share the same group download")
        let file = root.appendingPathComponent("3-24722.json")
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        legacy.removeValue(forKey: "sourceBuild")
        try JSONSerialization.data(withJSONObject: legacy).write(to: file)
        let reopened = productSource()
        let recovered = try await quote(reopened)
        XCTAssertEqual(recovered, original)
        XCTAssertEqual(server.requests.count, 5)
        server.advance(7 * 3600)
        let unchanged = try await quote(reopened)
        XCTAssertEqual(unchanged, original)
        XCTAssertEqual(server.requests.count, 6)
        XCTAssertEqual(server.requests.last?.url?.lastPathComponent, "last-updated.txt")
        server.advance(7 * 3600)
        server.publish(build: ISO8601DateFormatter().string(from: server.now.addingTimeInterval(-60)))
        let updated = try await quote(reopened)
        guard case let .price(price) = updated else { return XCTFail("Expected a new build quote") }
        XCTAssertGreaterThan(price.fetchedAt, saved.fetchedAt)
        XCTAssertEqual(server.requests.count, 9)
    }

    func testCanceledRolloverWaiterDoesNotReceiveCachedFallbackOrCancelOtherWaiters() async throws {
        let server = try server()
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        let saved = try await service.snapshot(setID: "30th-c", retry: false)
        server.advance(2 * 60 * 60)
        server.publish(build: "2026-09-30T00:00:00Z")
        _ = try await service.snapshot(setID: "30th", retry: false)
        server.fail = true
        server.delay = 0.15
        let requestsBefore = server.requests.count
        let first = Task { try await service.snapshot(setID: "30th-c", retry: false) }
        for _ in 0..<100 where server.requests.count == requestsBefore {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertGreaterThan(server.requests.count, requestsBefore)
        let second = Task { try await service.snapshot(setID: "30th-c", retry: false) }
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancellation must not return cached prices") }
        catch is CancellationError {}
        let result = try await second.value
        XCTAssertEqual(result.valuesByCardID, saved.valuesByCardID)
        XCTAssertEqual(result.fetchedAt, saved.fetchedAt)
        XCTAssertEqual(result.validatedAt, saved.validatedAt)
        XCTAssertEqual(server.requests.count - requestsBefore, 1, "Waiters must share one failed download")
    }

    @MainActor
    func testInteractiveFallbackWorksWithPaidFallbackDisabled() async throws {
        let old = UserDefaults.standard.object(forKey: "usesPriceFallback")
        UserDefaults.standard.set(false, forKey: "usesPriceFallback")
        defer { UserDefaults.standard.set(old, forKey: "usesPriceFallback") }
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                                          configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let resolver = PriceFallbackQuoteResolver(context: container.mainContext,
                                                  tcgCSVSource: RecordedTCGCSV(snapshot: try snapshot("30th-c")))
        let result = await resolver.resolve(card: .pokemon(try Self.card("30th-c-014"), setCode: "30C"),
                                            variant: .holo, pokemonPrintRun: nil)
        guard case let .lookup(.price(price)) = result else { return XCTFail("Expected free exact-product quote") }
        XCTAssertEqual(price.source, .tcgCSV)
    }

    func testQuoteRefreshStillPricesKnownIdentityDuringCatalogOutage() async throws {
        let service = PriceQuoteService(tcgCSVSource: RecordedTCGCSV(snapshot: try snapshot("30th-c")),
                                       catalogRefreshOverride: { _, _, _ in throw URLError(.notConnectedToInternet) })
        let result = try await service.refresh(card: .pokemon(try Self.card("30th-c-014"), setCode: "30C"),
                                               variant: .holo, pokemonPrintRun: nil)
        guard case let .price(price) = result else { return XCTFail("Expected exact fallback quote") }
        XCTAssertEqual(price.source, .tcgCSV)
    }

    func testQuoteRefreshPropagatesCancellationAndIdentityMismatch() async throws {
        for error in [PriceQuoteError.identityMismatch, .providerUnavailable] {
            let service = PriceQuoteService(tcgCSVSource: RecordedTCGCSV(snapshot: try snapshot("30th-c")),
                                           catalogRefreshOverride: { _, _, _ in
                if case .identityMismatch = error { throw error }
                throw CancellationError()
            })
            do {
                _ = try await service.refresh(card: .pokemon(try Self.card("30th-c-014"), setCode: "30C"),
                                              variant: .holo, pokemonPrintRun: nil)
                XCTFail("Expected failure")
            } catch {}
        }
    }

    func testReviewedFinishRepairPreservesUserConfirmedChoices() throws {
        let raw = try Self.card("30th-c-014")
        let uncertified = PokemonFinishCoverage.$certifiedForTesting.withValue([:]) {
            IdentifiedCard.pokemon(raw, setCode: "30C")
        }
        XCTAssertNil(PokemonFinishReconciliation.repair(
            storedVariantID: "normal", storedResolution: .uniqueInCatalog,
            itemKind: .rawCard, printRun: nil, card: uncertified
        ))
        let card = PokemonFinishCoverage.$certifiedForTesting.withValue([raw.id: [.holo]]) {
            IdentifiedCard.pokemon(raw, setCode: "30C")
        }
        XCTAssertEqual(PokemonFinishReconciliation.repair(
            storedVariantID: "normal", storedResolution: .uniqueInCatalog,
            itemKind: .rawCard, printRun: nil, card: card
        )?.variant, .holo)
        XCTAssertNil(PokemonFinishReconciliation.repair(
            storedVariantID: "normal", storedResolution: .userConfirmed,
            itemKind: .rawCard, printRun: nil, card: card
        ))
    }

    func testRecentLegacyMissDoesNotDelayNewSourceButTCGCSVMissKeepsNormalRetryInterval() {
        var target = PriceTarget(
            game: .pokemon, printingID: "30th-c-014", catalogPrintingID: "30th-c-014",
            setCode: "30C", variantID: "holo", importedIdentity: nil,
            catalogMetadataCheckedAt: nil, lastFailureAt: nil, hasPrice: false, lastCheckedAt: .now
        )
        target.lastPriceSource = .tcgplayer
        XCTAssertEqual(PriceRefreshController.staleTargets(from: [target], usesPriceFallback: false).count, 1)
        target.lastPriceSource = .tcgCSV
        XCTAssertTrue(PriceRefreshController.staleTargets(from: [target], usesPriceFallback: false).isEmpty)
    }

    func testBrowseBulkPricingDoesNotNeedCatalogOrLegacySetMatch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CatalogCacheStore(root: root)
        await cache.storePokemonBulkSetMatch(PokemonBulkSetMatch(secondarySetID: nil), for: "30th-c")
        let snapshot = try snapshot("30th-c")
        let catalog = BrowseCatalog(cache: cache, pokemonTransport: UnavailablePokemonTransport(),
            tcgCSVSource: RecordedTCGCSV(snapshot: snapshot), now: { snapshot.fetchedAt.addingTimeInterval(2 * 86_400) })
        let summary = Self.summary("30th-c-014")
        var last: CatalogPriceUpdate?
        for await update in catalog.sortPriceUpdates(for: [summary]) { last = update }
        XCTAssertNotNil(last?.prices[summary.id])
        XCTAssertFalse(last?.resolvedIDs.contains(summary.id) == true)
        XCTAssertTrue(last?.unresolvedIDs.contains(summary.id) == true,
            "The saved fixture's original retrieval date must not become fresh on load")
    }

    func testLegacyChecklistNormalSlotBecomesHoloWithoutChangingIdentity() {
        var summary = Self.summary("30th-c-014")
        summary.masterSetVariant = .normal
        let set = CatalogSet(catalogID: summary.setID, name: summary.setName, code: "30C",
                             logoURL: nil, symbolURL: nil, cardCount: 30, releaseDate: nil, sortRank: 1)
        let corrected = BrowseCatalog.applyingSignedCardArtwork([summary], set: set)
        XCTAssertEqual(corrected.count, 1)
        XCTAssertEqual(corrected[0].providerID, summary.providerID)
        XCTAssertEqual(corrected[0].masterSetVariant, .holo)
    }

    @MainActor
    func testSavedGenesectReadsFallbackQuoteStoredUnderItsResolvedCatalogIdentity() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let startedAt = Date.now.addingTimeInterval(-60)
        // A normalized import keeps its local ownership/price identity. A
        // subsequent scanner fallback currently saves by the resolved card ID.
        let row = CollectedCard(collectionKey: "csv:genesect#holo", game: .pokemon,
            providerID: "csv:genesect", name: "Genesect EX", setName: "30th Classic Collection",
            setCode: "30TH-C", cardNumber: "11", rarity: nil, imageURL: nil, thumbnailURL: nil,
            variant: .holo, variantResolution: .userConfirmed)
        row.catalogProviderID = "30th-c-004"
        context.insert(row)
        _ = InventoryLedger(context: context).record(row, kind: .acquire,
            source: .scan, deltaQuantity: 1)
        let prices = PriceStore(context: context)
        XCTAssertTrue(prices.store(.unavailable(.tcgplayer), game: .pokemon,
            printingID: row.priceStorageID, variantID: "holo"))
        XCTAssertTrue(prices.save())
        let projectionActor = await CollectionProjectionActor.makeBackground(modelContainer: container)
        let initialProjection = await projectionActor.snapshot()
        let cachedRow = try XCTUnwrap(initialProjection.rowsByCollectionKey[row.collectionKey])
        XCTAssertEqual(cachedRow.priceStorageKey, row.priceKey)
        let quote = PriceLookup.price(NormalizedPrice(unitMarketPriceUSD: 8.06, currencyCode: "USD",
            source: .tcgCSV, sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: .now))
        XCTAssertTrue(prices.store(quote, game: .pokemon, printingID: "30th-c-004", variantID: "holo"))
        XCTAssertTrue(prices.save())

        let records = Dictionary(uniqueKeysWithValues: prices.allRecords().map { ($0.key, $0) })
        XCTAssertEqual(PriceStore.record(for: row, in: records)?.effectiveUnitMarketPriceUSD, 8.06)
        let reader = await PriceSnapshotModelActor.makeBackground(modelContainer: container)
        let snapshot = await reader.snapshot()
        let displayKey = try XCTUnwrap(snapshot.priceStorageKeyByCollectionKey[row.collectionKey])
        XCTAssertEqual(snapshot.prices[displayKey]?.amount, 8.06)
        XCTAssertNil(snapshot.diagnosticsByCollectionKey[row.collectionKey]?.unpricedReason)
        let channel = PriceSnapshotStore()
        channel.replace(with: snapshot)
        let displayedRow = channel.applying(to: cachedRow)
        XCTAssertEqual(displayedRow.priceStorageKey, displayKey)
        XCTAssertEqual(displayedRow.price.amount, 8.06)
        channel.replace(with: PriceSnapshot(prices: [:], diagnosticsByCollectionKey: [:],
            priceStorageKeyByCollectionKey: [row.collectionKey: row.priceKey]))
        XCTAssertNil(channel.applying(to: displayedRow).price.amount,
            "An empty selected instrument must not retain a cached alias quote")
        let replay = PortfolioReplaySnapshotBuilder.compute(context: ModelContext(container),
            epoch: startedAt, through: .now, timeZone: TimeZone(secondsFromGMT: 0)!).replay
        XCTAssertEqual(replay.live?.attribution.currentValue, Money(rounding: 8.06))
        XCTAssertEqual(replay.live?.additions[row.collectionKey], Money(rounding: 8.06))
        XCTAssertEqual(row.providerID, "csv:genesect")
        XCTAssertEqual(row.quantity, 1)

        // A later explicit withdrawal on the owned identity still wins over
        // the shared catalog quote; read-through must never revive it.
        let local = try XCTUnwrap(prices.record(forKey: row.priceKey))
        local.invalidate(at: .now)
        XCTAssertTrue(prices.save())
        XCTAssertEqual(PriceStore.priceStorageKey(for: row, in: records), row.priceKey)
        XCTAssertNil(PriceStore.record(for: row, in: records)?.effectiveUnitMarketPriceUSD)
    }

    @MainActor
    func testSharedCatalogQuotesCannotOverrideOwnedPriceOrReviveItsWithdrawal() throws {
        for withdraw in [false, true] {
            let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let context = container.mainContext
            // Fixed window inside one past UTC day: replaying through `.now`
            // flaked when the window straddled midnight UTC.
            let zone = TimeZone(secondsFromGMT: 0)!
            let epoch = PortfolioCalendar.day(containing: .now, in: zone).addingTimeInterval(-86_400 + 3_600)
            let through = epoch.addingTimeInterval(120)
            let row = CollectedCard(collectionKey: "csv:genesect#holo", game: .pokemon,
                providerID: "csv:genesect", name: "Genesect EX", setName: "30th Classic Collection",
                setCode: "30TH-C", cardNumber: "11", rarity: nil, imageURL: nil, thumbnailURL: nil,
                variant: .holo, variantResolution: .userConfirmed)
            row.catalogProviderID = "30th-c-004"
            context.insert(row)
            let prices = PriceStore(context: context)
            func store(_ amount: Double, id: String, seconds: TimeInterval) {
                let fetchedAt = epoch.addingTimeInterval(seconds)
                XCTAssertTrue(prices.store(.price(NormalizedPrice(unitMarketPriceUSD: amount,
                    currencyCode: "USD", source: .tcgCSV, sourceVariantID: "holofoil",
                    sourceUpdatedAt: nil, fetchedAt: fetchedAt)), game: .pokemon,
                    printingID: id, variantID: "holo", at: fetchedAt))
            }
            store(8, id: "30th-c-004", seconds: 10)
            _ = InventoryLedger(context: context).record(row, kind: .acquire, source: .scan,
                deltaQuantity: 1, occurredAt: epoch.addingTimeInterval(20))
            store(10, id: row.priceStorageID, seconds: 30)
            if withdraw {
                XCTAssertNotNil(PriceObservationLog(context: context).recordInvalidation(
                    instrumentKey: row.priceKey, source: .tcgCSV, at: epoch.addingTimeInterval(40)))
            }
            store(9, id: "30th-c-004", seconds: 50)
            XCTAssertTrue(prices.save())
            let records = Dictionary(uniqueKeysWithValues: prices.allRecords().map { ($0.key, $0) })
            XCTAssertEqual(PriceStore.record(for: row, in: records)?.effectiveUnitMarketPriceUSD, withdraw ? nil : 10)
            let replay = PortfolioReplaySnapshotBuilder.compute(context: ModelContext(container),
                epoch: epoch, through: through, timeZone: zone).replay
            XCTAssertEqual(replay.live?.attribution.currentValue, Money(rounding: withdraw ? 0 : 10))
            XCTAssertEqual(replay.live?.additions[row.collectionKey], Money(rounding: 8))
        }
    }

    @MainActor
    func testSharedCatalogQuoteAfterOwnedPriceStaysOutOfHistoryAfterRefresh() throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let zone = TimeZone(secondsFromGMT: 0)!
        let epoch = PortfolioCalendar.day(containing: .now, in: zone).addingTimeInterval(-5 * 86_400)
        let row = CollectedCard(collectionKey: "csv:genesect#holo", game: .pokemon,
            providerID: "csv:genesect", name: "Genesect EX", setName: "30th Classic Collection",
            setCode: "30TH-C", cardNumber: "11", rarity: nil, imageURL: nil, thumbnailURL: nil,
            variant: .holo, variantResolution: .userConfirmed)
        row.catalogProviderID = "30th-c-004"
        context.insert(row)
        let prices = PriceStore(context: context)
        func store(_ amount: Double, id: String, day: Int) {
            let fetchedAt = epoch.addingTimeInterval(Double(day) * 86_400 + 3_600)
            XCTAssertTrue(prices.store(.price(NormalizedPrice(unitMarketPriceUSD: amount,
                currencyCode: "USD", source: .tcgCSV, sourceVariantID: "holofoil",
                sourceUpdatedAt: nil, fetchedAt: fetchedAt)), game: .pokemon,
                printingID: id, variantID: "holo", at: fetchedAt))
        }
        store(8, id: "30th-c-004", day: 0)
        _ = InventoryLedger(context: context).record(row, kind: .acquire, source: .scan,
            deltaQuantity: 1, occurredAt: epoch.addingTimeInterval(7_200))
        store(10, id: row.priceStorageID, day: 1)
        store(9, id: "30th-c-004", day: 2)
        store(10, id: row.priceStorageID, day: 4)
        XCTAssertTrue(prices.save())

        let replay = PortfolioReplaySnapshotBuilder.compute(context: ModelContext(container),
            epoch: epoch, through: epoch.addingTimeInterval(5 * 86_400), timeZone: zone).replay
        let ownedDays = replay.days.filter { $0.displayDay >= epoch.addingTimeInterval(86_400) }
        XCTAssertEqual(ownedDays.count, 4)
        for day in ownedDays {
            XCTAssertEqual(day.closeValue, Money(rounding: 10))
        }
        XCTAssertEqual(replay.days.first?.additions[row.collectionKey], Money(rounding: 8))
    }

    @MainActor
    func testCatalogPriceReadThroughNeverCrossesFinishPrintRunOrItemKind() {
        let row = CollectedCard(collectionKey: "csv:genesect#holo", game: .pokemon,
            providerID: "csv:genesect", name: "Genesect EX", setName: "30th Classic Collection",
            setCode: "30TH-C", cardNumber: "11", rarity: nil, imageURL: nil, thumbnailURL: nil,
            variant: .holo, variantResolution: .userConfirmed)
        row.catalogProviderID = "30th-c-004"
        let key = PriceRecord.key(game: .pokemon, printingID: "30th-c-004", variantID: "holo")
        let price = PriceRecord(key: key, game: .pokemon, printingID: "30th-c-004", variantID: "holo")
        price.applyImported(amount: 8.06, sourceUpdatedAt: nil)
        let records = [key: price]
        XCTAssertEqual(PriceStore.record(for: row, in: records)?.effectiveUnitMarketPriceUSD, 8.06)
        for variant in [PhysicalVariant.reverse, .normal, nil] {
            row.variantID = variant?.id
            XCTAssertNil(PriceStore.record(for: row, in: records))
        }
        row.variantID = "holo"
        row.pokemonPrintRunRaw = PokemonPrintRun.firstEdition.rawValue
        XCTAssertNil(PriceStore.record(for: row, in: records))
        row.pokemonPrintRunRaw = nil
        for kind in [CollectionItemKind.gradedCard, .sealedProduct] {
            row.itemKindRaw = kind.rawValue
            XCTAssertNil(PriceStore.record(for: row, in: records))
        }
    }

    @MainActor
    func testScannedGenesectRefreshPricesPortfolioAndCardsAddedUsingExactBrowseIdentity() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let startedAt = Date.now.addingTimeInterval(-60)
        // Scanning preserves the reprinted 11/101 while Browse uses slot 004.
        let card = TCGdexCard(id: "30th-c-004", localId: "11", name: "Genesect EX",
            image: nil, rarity: nil,
            set: TCGdexSetBrief(id: "30th-c", name: "30th Classic Collection",
                cardCount: TCGdexCardCount(total: 101, official: 101)),
            variants: nil, pricing: nil, variantsDetailed: nil)
        let identified = IdentifiedCard.pokemon(card, setCode: "30TH-C")
        _ = try CollectionStore(context: context).add(identified,
            resolved: .init(variant: .holo, resolution: .userConfirmed), source: .scan)
        let snapshot = PokemonTCGCSVSnapshot(schemaVersion: 1, setID: "30th-c", feedBuild: "genesect",
            fetchedAt: .now, validatedAt: .now, valuesByCardID: ["30th-c-004": 8.06])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let browse = BrowseCatalog(cache: CatalogCacheStore(root: root),
            pokemonTransport: UnavailablePokemonTransport(), tcgCSVSource: RecordedTCGCSV(snapshot: snapshot))
        let summary = CatalogCardSummary(game: .pokemon, providerID: card.id,
            setID: .init(game: .pokemon, providerID: card.set.id), setName: card.set.name,
            setCode: "30TH-C", name: card.name, collectorNumber: "004", thumbnailURL: nil,
            imageURL: nil, masterSetVariant: .holo)
        var browsePrice: Double?
        for await update in browse.sortPriceUpdates(for: [summary]) {
            browsePrice = update.prices[summary.id] ?? browsePrice
        }
        XCTAssertEqual(browsePrice, 8.06)
        let actor = PriceRefreshModelActor(modelContainer: container)
        await actor.setPokemonFetchOverrideForTesting { _ in throw URLError(.notConnectedToInternet) }
        await actor.setTCGCSVSourceForTesting(RecordedTCGCSV(snapshot: snapshot))
        let result = await actor.run(PriceRefreshRequest(
            usesPriceFallback: false, includeImported: true, forceUnsupportedRetry: false,
            sortOldestFirst: false, maximumTargetCount: nil, markRecentlyCheckedIfEmpty: false
        ), progress: { _ in }, shouldContinue: nil)
        guard case let .completed(report) = result else { return XCTFail("Expected completed refresh") }
        XCTAssertEqual(report.priced, 1)
        let readContext = ModelContext(container)
        let key = identified.collectionKey(variant: .holo)
        let row = try XCTUnwrap(readContext.fetch(FetchDescriptor<CollectedCard>()).first)
        XCTAssertEqual(row.collectionKey, key)
        XCTAssertEqual(row.cardNumber, "11")
        XCTAssertEqual(row.quantity, 1)
        XCTAssertEqual(PriceStore(context: readContext).record(forKey: row.priceKey)?.effectiveUnitMarketPriceUSD, browsePrice)
        let computation = PortfolioReplaySnapshotBuilder.compute(context: readContext,
            epoch: startedAt, through: .now, timeZone: TimeZone(secondsFromGMT: 0)!)
        let live = try XCTUnwrap(computation.replay.live)
        XCTAssertEqual(live.attribution.currentValue, Money(rounding: 8.06))
        XCTAssertEqual(live.additions[key], Money(rounding: 8.06))
        XCTAssertEqual(live.addedQuantities[key], 1)
    }

    @MainActor
    func testLivePublishedMistyRefresh() async throws {
        // A short-lived receipt in the simulator test sandbox opts into real
        // provider acceptance; ordinary regressions remain deterministic.
        struct Acceptance: Decodable { let expiresAt: Date; let build: String; let amount: Double }
        let receipt = FileManager.default.temporaryDirectory.appendingPathComponent("price-feed-live-acceptance.json")
        guard let data = try? Data(contentsOf: receipt),
              let acceptance = try? JSONDecoder().decode(Acceptance.self, from: data),
              acceptance.expiresAt > .now, acceptance.expiresAt.timeIntervalSinceNow < 3_600 else {
            throw XCTSkip("Live feed acceptance requires an unexpired local receipt")
        }
        XCTAssertNotNil(TCGCSVPriceMirror.baseURL, "The built app must configure the published mirror")
        let source = PokemonTCGCSVPriceService()
        let snapshot = try await source.snapshot(setID: "30th-c", retry: true)
        XCTAssertEqual(snapshot.feedBuild, acceptance.build)
        XCTAssertLessThan(Date.now.timeIntervalSince(snapshot.fetchedAt), 86_400)
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let row = CollectedCard(collectionKey: "30th-c-005#holo", game: .pokemon, providerID: "30th-c-005",
            name: "Misty", setName: "30th Classic Collection", setCode: "30C", cardNumber: "005",
            rarity: nil, imageURL: nil, thumbnailURL: nil, variant: .holo, variantResolution: .userConfirmed)
        context.insert(row)
        let oldDate = Date.now.addingTimeInterval(-4 * 86_400)
        XCTAssertTrue(PriceStore(context: context).store(.price(.init(unitMarketPriceUSD: 6.85,
            currencyCode: "USD", source: .tcgCSV, sourceVariantID: "holofoil", sourceUpdatedAt: nil,
            fetchedAt: oldDate)), game: .pokemon, printingID: row.priceStorageID, variantID: "holo", at: oldDate))
        try context.save()
        let actor = PriceRefreshModelActor(modelContainer: container)
        await actor.setPokemonFetchOverrideForTesting { printing in
            .pokemon(try Self.card(printing.printingID), setCode: "30C")
        }
        await actor.setTCGCSVSourceForTesting(source)
        let result = await actor.run(PriceRefreshRequest(usesPriceFallback: false, includeImported: true,
            forceUnsupportedRetry: true, sortOldestFirst: false, maximumTargetCount: nil,
            markRecentlyCheckedIfEmpty: false, intent: .manual), progress: { _ in }, shouldContinue: nil)
        guard case let .completed(report) = result else { return XCTFail("Expected completed live refresh") }
        XCTAssertEqual(report.priced, 1)
        XCTAssertEqual(report.failed, 0)
        XCTAssertFalse(report.persistenceFailed)
        let record = try XCTUnwrap(PriceStore(context: ModelContext(container)).record(forKey: row.priceKey))
        XCTAssertEqual(record.effectiveUnitMarketPriceUSD, acceptance.amount)
        XCTAssertEqual(record.source, .tcgCSV)
        XCTAssertEqual(record.fetchedAt, snapshot.fetchedAt)
        XCTAssertEqual(record.display.state(), .current)
        print("LIVE_MISTY_PRICE=\(acceptance.amount); build=\(snapshot.feedBuild); capture=\(snapshot.fetchedAt)")
    }

    @MainActor
    func testManualCollectionRefreshReplacesMistyQuoteAndChecksEachSetOnlyOnce() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let prices = PriceStore(context: context)
        let oldDate = Date.now.addingTimeInterval(-4 * 86_400)
        for id in ["30th-c-005", "30th-c-014"] {
            let row = CollectedCard(collectionKey: "\(id)#holo", game: .pokemon, providerID: id,
                name: id == "30th-c-005" ? "Misty" : "Pikachu", setName: "30th Classic Collection",
                setCode: "30C", cardNumber: String(id.suffix(3)), rarity: nil, imageURL: nil,
                thumbnailURL: nil, variant: .holo, variantResolution: .userConfirmed)
            context.insert(row)
            XCTAssertTrue(prices.store(.price(.init(unitMarketPriceUSD: 6.85, currencyCode: "USD",
                source: .tcgCSV, sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: oldDate)),
                game: .pokemon, printingID: id, variantID: "holo", at: oldDate))
        }
        try context.save()
        let fixtures = try server().routes
        let server = TCGCSVTestServer(routes: fixtures,
            now: Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970) - 7_200))
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        _ = try await service.snapshot(setID: "30th-c")
        server.advance(7_200)
        server.publish(build: ISO8601DateFormatter().string(from: server.now.addingTimeInterval(-60)))
        try server.setPrice(productID: 716159, groupID: 24837, amount: 5.97)
        let actor = PriceRefreshModelActor(modelContainer: container)
        await actor.setPokemonFetchOverrideForTesting { printing in
            .pokemon(try Self.card(printing.printingID), setCode: "30C")
        }
        await actor.setTCGCSVSourceForTesting(service)
        let result = await actor.run(PriceRefreshRequest(
            usesPriceFallback: false, includeImported: true, forceUnsupportedRetry: true,
            sortOldestFirst: false, maximumTargetCount: nil, markRecentlyCheckedIfEmpty: false,
            intent: .manual
        ), progress: { _ in }, shouldContinue: nil)
        guard case let .completed(report) = result else { return XCTFail("Expected completed refresh") }
        XCTAssertEqual(report.priced, 2)
        XCTAssertEqual(report.failed, 0)
        XCTAssertTrue(report.changedPrices)
        let read = PriceStore(context: ModelContext(container))
        let record = try XCTUnwrap(read.record(forKey: PriceRecord.key(game: .pokemon,
            printingID: "30th-c-005", variantID: "holo")))
        XCTAssertEqual(record.effectiveUnitMarketPriceUSD, 5.97)
        XCTAssertEqual(record.fetchedAt, server.now)
        XCTAssertEqual(record.display.state(), .current)
        XCTAssertEqual(server.requests.count, 6, "Two cards share one new marker/products/prices request set")
    }

    @MainActor
    func testAutomaticCollectionRefreshRevalidatesOlderMirrorWithoutRewritingCapture() async throws {
        let fixtures = try server().routes
        let server = TCGCSVTestServer(routes: fixtures,
            now: Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970) - 9 * 3_600))
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        let snapshot = try await service.snapshot(setID: "30th-c")
        let id = "30th-c-005"
        let quote = try XCTUnwrap(snapshot.quote(cardID: id, variant: .holo, printRun: nil))
        server.advance(9 * 3_600)

        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let row = CollectedCard(collectionKey: "\(id)#holo", game: .pokemon, providerID: id,
            name: "Misty", setName: "30th Classic Collection", setCode: "30C", cardNumber: "005",
            rarity: nil, imageURL: nil, thumbnailURL: nil, variant: .holo, variantResolution: .userConfirmed)
        context.insert(row)
        XCTAssertTrue(PriceStore(context: context).store(quote, game: .pokemon,
            printingID: id, variantID: "holo", at: snapshot.fetchedAt))
        try context.save()
        let coverage = try context.fetchCount(FetchDescriptor<PriceCheckDay>())

        let worker = PriceRefreshModelActor(modelContainer: container)
        await worker.setPokemonFetchOverrideForTesting { printing in
            .pokemon(try Self.card(printing.printingID, priced: true, updated: "2000-01-01T00:00:00Z"), setCode: "30C")
        }
        await worker.setTCGCSVSourceForTesting(service)
        let automatic = PriceRefreshRequest(usesPriceFallback: false, includeImported: true,
            forceUnsupportedRetry: false, sortOldestFirst: true, maximumTargetCount: nil,
            markRecentlyCheckedIfEmpty: false)
        let started = Date.now
        let first = await worker.run(automatic, progress: { _ in }, shouldContinue: nil)
        guard case let .completed(report) = first else { return XCTFail("Expected the overdue check to run") }
        XCTAssertEqual(report.failed, 0)
        XCTAssertEqual(report.priced, 1)
        XCTAssertEqual(server.requests.count, 4, "Revalidation needs only the publication marker")
        let read = ModelContext(container)
        let record = try XCTUnwrap(PriceStore(context: read).record(forKey: row.priceKey))
        XCTAssertEqual(record.effectiveUnitMarketPriceUSD, quote.usablePrice?.unitMarketPriceUSD)
        XCTAssertEqual(record.fetchedAt, snapshot.fetchedAt)
        XCTAssertEqual(record.lastSuccessfulCheckAt, snapshot.fetchedAt)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(record.lastCheckedAt), started)
        XCTAssertEqual(try read.fetchCount(FetchDescriptor<PriceCheckDay>()), coverage)

        let manual = PriceRefreshRequest(usesPriceFallback: false, includeImported: true,
            forceUnsupportedRetry: false, sortOldestFirst: false, maximumTargetCount: nil,
            markRecentlyCheckedIfEmpty: true, intent: .manual)
        let second = await worker.run(manual, progress: { _ in }, shouldContinue: nil)
        guard case .noTargets = second else { return XCTFail("The same capture was just revalidated") }
        XCTAssertEqual(server.requests.count, 4)
    }

    @MainActor
    func testManualCollectionFeedFailurePreservesPriceAndRecordsFailedCheck() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let row = CollectedCard(collectionKey: "30th-c-005#holo", game: .pokemon, providerID: "30th-c-005",
            name: "Misty", setName: "30th Classic Collection", setCode: "30C", cardNumber: "005",
            rarity: nil, imageURL: nil, thumbnailURL: nil, variant: .holo, variantResolution: .userConfirmed)
        context.insert(row)
        let oldDate = Date.now.addingTimeInterval(-4 * 86_400)
        let prices = PriceStore(context: context)
        XCTAssertTrue(prices.store(.price(.init(unitMarketPriceUSD: 6.85, currencyCode: "USD",
            source: .tcgCSV, sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: oldDate)),
            game: .pokemon, printingID: row.priceStorageID, variantID: "holo", at: oldDate))
        try context.save()
        let routes = try server().routes
        let server = TCGCSVTestServer(routes: routes,
            now: Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970) - 3_600))
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = makeService(server: server, root: root)
        _ = try await service.snapshot(setID: "30th-c")
        server.fail = true
        let actor = PriceRefreshModelActor(modelContainer: container)
        await actor.setPokemonFetchOverrideForTesting { printing in
            .pokemon(try Self.card(printing.printingID), setCode: "30C")
        }
        await actor.setTCGCSVSourceForTesting(service)
        let started = Date.now
        let result = await actor.run(PriceRefreshRequest(
            usesPriceFallback: false, includeImported: true, forceUnsupportedRetry: true,
            sortOldestFirst: false, maximumTargetCount: nil, markRecentlyCheckedIfEmpty: false,
            intent: .manual
        ), progress: { _ in }, shouldContinue: nil)
        guard case let .completed(report) = result else { return XCTFail("Expected completed refresh") }
        XCTAssertEqual(report.priced, 0)
        XCTAssertEqual(report.failed, 1)
        XCTAssertFalse(report.persistenceFailed)
        let record = try XCTUnwrap(PriceStore(context: ModelContext(container)).record(forKey: row.priceKey))
        XCTAssertEqual(record.effectiveUnitMarketPriceUSD, 6.85)
        XCTAssertEqual(record.fetchedAt, oldDate)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(record.lastCheckedAt), started)
        XCTAssertNotNil(record.lastFailureAt)
        XCTAssertEqual(record.display.state(), .stale)
        XCTAssertEqual(server.requests.count, 4, "Fallback does not retry the same failed set within a pass")
    }

    @MainActor
    func testCollectionRefreshUsesBulkWhenCatalogIsDownAndPaidFallbackDisabled() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                                          configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let row = CollectedCard(collectionKey: "30th-c-014#holo", game: .pokemon, providerID: "30th-c-014",
                                name: "Pikachu", setName: "30th Celebration Classic Collection", setCode: "30C",
                                cardNumber: "014", rarity: nil, imageURL: nil, thumbnailURL: nil,
                                variant: .holo, variantResolution: .userConfirmed)
        context.insert(row)
        try context.save()
        let cached = try snapshot("30th-c")
        let prices = PriceStore(context: context)
        XCTAssertTrue(prices.store(.unavailable(.tcgplayer), game: .pokemon,
                                   printingID: row.priceStorageID, variantID: "holo",
                                   at: cached.fetchedAt.addingTimeInterval(60)))
        XCTAssertTrue(prices.save())
        let actor = PriceRefreshModelActor(modelContainer: container)
        await actor.setPokemonFetchOverrideForTesting { _ in throw URLError(.notConnectedToInternet) }
        await actor.setTCGCSVSourceForTesting(RecordedTCGCSV(snapshot: cached))
        let result = await actor.run(PriceRefreshRequest(
            usesPriceFallback: false, includeImported: true, forceUnsupportedRetry: false,
            sortOldestFirst: false, maximumTargetCount: nil, markRecentlyCheckedIfEmpty: false
        ), progress: { _ in }, shouldContinue: nil)
        guard case let .completed(report) = result else { return XCTFail("Expected completed refresh") }
        XCTAssertEqual(report.priced, 1, "Refresh report: \(report)")
        let record = PriceStore(context: ModelContext(container)).record(forKey: row.priceKey)
        XCTAssertEqual(record?.sourceRaw, PriceSource.tcgCSV.rawValue)
        XCTAssertNotNil(record?.effectiveUnitMarketPriceUSD)
        XCTAssertEqual(record?.fetchedAt, cached.fetchedAt)
    }

    @MainActor
    func testCollectionMissingPriceRecordsCooldownInSyntheticAndCatalogOutageLanes() async throws {
        for hasPriorPrice in [false, true] {
            let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                                              configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let context = container.mainContext
            let row = CollectedCard(collectionKey: "30th-c-014#holo", game: .pokemon, providerID: "30th-c-014",
                                    name: "Pikachu", setName: "30th Celebration Classic Collection", setCode: "30C",
                                    cardNumber: "014", rarity: nil, imageURL: nil, thumbnailURL: nil,
                                    variant: .holo, variantResolution: .userConfirmed)
            context.insert(row)
            let prices = PriceStore(context: context)
            let previousAt = Date.now.addingTimeInterval(-PriceRefreshController.automaticRefreshInterval - 60)
            if hasPriorPrice {
                XCTAssertTrue(prices.store(.price(NormalizedPrice(
                    unitMarketPriceUSD: 123, currencyCode: "USD", source: .tcgCSV,
                    sourceVariantID: "holofoil", sourceUpdatedAt: nil, fetchedAt: previousAt
                )), game: .pokemon, printingID: row.priceStorageID, variantID: "holo", at: previousAt))
            }
            try context.save()
            let startedAt = Date.now
            let missing = PokemonTCGCSVSnapshot(schemaVersion: 1, setID: "30th-c", feedBuild: "test",
                                                fetchedAt: startedAt, validatedAt: startedAt, valuesByCardID: [:])
            let actor = PriceRefreshModelActor(modelContainer: container)
            await actor.setPokemonFetchOverrideForTesting { _ in throw URLError(.notConnectedToInternet) }
            await actor.setTCGCSVSourceForTesting(RecordedTCGCSV(snapshot: missing))
            let result = await actor.run(PriceRefreshRequest(
                usesPriceFallback: false, includeImported: true, forceUnsupportedRetry: false,
                sortOldestFirst: true, maximumTargetCount: 3, markRecentlyCheckedIfEmpty: false
            ), progress: { _ in }, shouldContinue: nil)
            guard case let .completed(report) = result else { return XCTFail("Expected completed refresh") }
            XCTAssertEqual(report.priced, 0)
            XCTAssertFalse(report.persistenceFailed)
            let readContext = ModelContext(container)
            let record = try XCTUnwrap(PriceStore(context: readContext).record(forKey: row.priceKey))
            XCTAssertEqual(record.source, .tcgCSV)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(record.lastCheckedAt), startedAt)
            XCTAssertEqual(record.effectiveUnitMarketPriceUSD, hasPriorPrice ? 123 : nil)
            if hasPriorPrice { XCTAssertEqual(record.fetchedAt, previousAt) }
            XCTAssertEqual(try readContext.fetch(FetchDescriptor<PriceObservation>()).count, hasPriorPrice ? 1 : 0)
            let targets = try PriceRefreshTargets.make(context: readContext, usesPriceFallback: false, includeImported: true)
            XCTAssertTrue(PriceRefreshController.staleTargets(from: targets, usesPriceFallback: false).isEmpty)
            XCTAssertEqual(PriceRefreshController.staleTargets(
                from: targets, now: startedAt.addingTimeInterval(PriceRefreshController.automaticRefreshInterval + 60),
                usesPriceFallback: false
            ).count, 1)
        }
    }

    @MainActor
    func testCatalogFinishRefreshPreservesUnlistedNormalAndRepairsAutomaticReverse() async throws {
        for storedVariant in [PhysicalVariant.normal, .reverse] {
            let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                                              configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let context = container.mainContext
            _ = try CollectionStore(context: context).add(
                .pokemon(try Self.card("30th-c-014"), setCode: "30C"),
                resolved: ResolvedVariant(variant: storedVariant, resolution: .uniqueInCatalog), source: .scan
            )
            let actor = PriceRefreshModelActor(modelContainer: container)
            await actor.setPokemonFetchOverrideForTesting { _ in throw URLError(.notConnectedToInternet) }
            await actor.setTCGCSVSourceForTesting(RecordedTCGCSV(snapshot: try snapshot("30th-c")))
            let result = await PokemonFinishCoverage.$certifiedForTesting.withValue(["30th-c-014": [.holo]]) {
                await actor.run(PriceRefreshRequest(
                    usesPriceFallback: false, includeImported: true, forceUnsupportedRetry: false,
                    sortOldestFirst: false, maximumTargetCount: nil, markRecentlyCheckedIfEmpty: false
                ), progress: { _ in }, shouldContinue: nil)
            }
            guard case let .completed(report) = result else { return XCTFail("Expected completed refresh") }
            // Unlisted Normal needs physical review; a certified mapping can
            // still repair another automatically inferred finish and price it.
            let expectsRepair = storedVariant == .reverse
            XCTAssertEqual(report.repairedFinishes, expectsRepair ? 1 : 0)
            XCTAssertEqual(report.priced, expectsRepair ? 1 : 0)
            let readContext = ModelContext(container)
            let rows = try readContext.fetch(FetchDescriptor<CollectedCard>()).filter { $0.quantity > 0 }
            XCTAssertEqual(rows.count, 1)
            let row = try XCTUnwrap(rows.first)
            XCTAssertEqual(row.variant, expectsRepair ? .holo : .normal)
            let price = PriceStore(context: readContext).record(forKey: row.priceKey)
            if expectsRepair {
                XCTAssertEqual(price?.source, .tcgCSV)
            } else {
                XCTAssertNil(price?.effectiveUnitMarketPriceUSD, "Normal must not borrow the Holo quote")
            }
        }
    }

    private func server() throws -> TCGCSVTestServer {
        let fixtures = try fixtures()
        var routes = ["/last-updated.txt": Data("2026-09-29T20:05:57+0000".utf8)]
        for (id, group) in [("30th", 24722), ("30th-c", 24837)] {
            for suffix in ["products", "prices"] {
                routes["/tcgplayer/3/\(group)/\(suffix)"] = try JSONSerialization.data(withJSONObject: fixtures[id]![suffix]!)
            }
        }
        return TCGCSVTestServer(routes: routes, now: date)
    }

    private func makeService(server: TCGCSVTestServer, root: URL) -> PokemonTCGCSVPriceService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TCGCSVTestURLProtocol.self]
        return PokemonTCGCSVPriceService(session: URLSession(configuration: configuration),
                                        baseURL: URL(string: "https://pricing.example")!,
                                        cacheDirectory: root, now: { server.now }, spacing: 0)
    }

    private static func card(_ id: String, priced: Bool = false, updated: String? = nil) throws -> TCGdexCard {
        let setID = id.hasPrefix("30th-c-") ? "30th-c" : String(id.split(separator: "-").dropLast().joined(separator: "-"))
        let date = updated.map { "\"updated\":\"\($0)\"," } ?? ""
        let pricing = priced ? #", "pricing":{"tcgplayer":{\#(date)"holofoil":{"marketPrice":123}}}"# : #", "pricing":{"cardmarket":null,"tcgplayer":null}"#
        return try JSONDecoder().decode(TCGdexCard.self, from: Data("""
        {"id":"\(id)","localId":"\(id.suffix(3))","name":"Pikachu", "set":{"id":"\(setID)","name":"Test Set","cardCount":{"total":30,"official":0}},
        "variants":{"normal":true,"holo":false,"reverse":false,"firstEdition":false},"variants_detailed":[{"type":"normal","variantId":"generated"}]\(pricing)}
        """.utf8))
    }

    private static func summary(_ id: String) -> CatalogCardSummary {
        CatalogCardSummary(game: .pokemon, providerID: id, setID: CatalogSetID(game: .pokemon, providerID: "30th-c"),
                           setName: "30th Celebration Classic Collection", setCode: "30C", name: "Pikachu",
                           collectorNumber: "014", thumbnailURL: nil, imageURL: nil, masterSetVariant: .holo)
    }
}

private struct RecordedTCGCSV: PokemonTCGCSVPriceSource {
    let snapshot: PokemonTCGCSVSnapshot
    func snapshot(setID: String, retry: Bool) async throws -> PokemonTCGCSVSnapshot { snapshot }
}

private final class BrowseSupplementState: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Date
    private var offline = false
    private var value: PokemonTCGCSVSnapshot
    private var requests = 0
    private var lastRetry = false

    init(snapshot: PokemonTCGCSVSnapshot) {
        value = snapshot
        instant = snapshot.fetchedAt
    }
    var now: Date { lock.withLock { instant } }
    var isOffline: Bool { lock.withLock { offline } }
    var snapshotRequests: Int { lock.withLock { requests } }
    var lastRequestWasRetry: Bool { lock.withLock { lastRetry } }
    func goOffline(after elapsed: TimeInterval) {
        lock.withLock { instant.addTimeInterval(elapsed); offline = true }
    }
    func recover(with snapshot: PokemonTCGCSVSnapshot) {
        lock.withLock { value = snapshot; offline = false }
    }
    func snapshot(retry: Bool) throws -> PokemonTCGCSVSnapshot {
        try lock.withLock {
            requests += 1
            lastRetry = retry
            if offline { throw URLError(.notConnectedToInternet) }
            return value
        }
    }
}

private struct BrowseSupplementTransport: PokemonBrowseTransport {
    let card: TCGdexCard
    let state: BrowseSupplementState

    func fetchSetDirectory() async throws -> [TCGdexBrowseSet] { [] }
    func fetchSet(id: String) async throws -> TCGdexSetCatalog {
        try JSONDecoder().decode(TCGdexSetCatalog.self,
            from: JSONSerialization.data(withJSONObject: [
                "id": card.set.id, "name": "Test Set",
                "cards": [["id": card.id, "localId": card.localId, "name": card.name]]
            ]))
    }
    func fetchCard(id: String) async throws -> TCGdexCard {
        if state.isOffline { throw URLError(.notConnectedToInternet) }
        return card
    }
}

private struct BrowseSupplementSource: PokemonTCGCSVPriceSource {
    let state: BrowseSupplementState
    func snapshot(setID: String, retry: Bool) async throws -> PokemonTCGCSVSnapshot {
        try state.snapshot(retry: retry)
    }
}

private struct UnavailablePokemonTransport: PokemonBrowseTransport, PokemonCardSource {
    func fetchSetDirectory() async throws -> [TCGdexBrowseSet] { throw URLError(.notConnectedToInternet) }
    func fetchSet(id: String) async throws -> TCGdexSetCatalog { throw URLError(.notConnectedToInternet) }
    func fetchCard(id: String) async throws -> TCGdexCard { throw URLError(.notConnectedToInternet) }
    func fetchTCGdexCard(setID: String, localID: String) async throws -> TCGdexCard { throw URLError(.notConnectedToInternet) }
    func fetchPokemonTCGCard(setID: String, cardNumber: String) async throws -> PokemonTCGAPICard? { throw URLError(.notConnectedToInternet) }
}

extension PokemonTCGCSVPriceTests {
    private static func makeStep3Clock(_ date: Date) -> Step3TestClock { Step3TestClock(date) }

    private static func buildStep3V2ManifestAndBodies(
        build: String,
        capture: Date,
        groupPayloads: [(category: Int, group: Int, products: [[String: Any]], prices: [[String: Any]])]
    ) throws -> (pointerRaw: Data, buildID: String, routes: [String: Data], v1Routes: [String: Data]) {
        var v1Routes: [String: Data] = ["/last-updated.txt": Data((build + "\n").utf8)]
        var v2Bodies: [String: Data] = [
            "index.json": Data("{}".utf8),
            "last-updated.txt": Data((build + "\n").utf8),
            "scopes/one-piece.json": Data("{}".utf8),
            "scopes/yugioh.json": Data("{}".utf8),
        ]
        for group in groupPayloads {
            let productsRaw = try JSONSerialization.data(withJSONObject: [
                "success": true, "errors": [], "results": group.products,
            ])
            let pricesRaw = try JSONSerialization.data(withJSONObject: [
                "success": true, "errors": [], "results": group.prices,
            ])
            let prodPath = "tcgplayer/\(group.category)/\(group.group)/products"
            let pricePath = "tcgplayer/\(group.category)/\(group.group)/prices"
            v1Routes["/" + prodPath] = productsRaw
            v1Routes["/" + pricePath] = pricesRaw
            v2Bodies[prodPath] = MarketMirrorFixture.stamped(productsRaw, capturedAt: capture, build: build)
            v2Bodies[pricePath] = MarketMirrorFixture.stamped(pricesRaw, capturedAt: capture, build: build)
        }
        let entries: [[String: Any]] = v2Bodies.keys.sorted().map { path in
            let raw = v2Bodies[path]!
            return [
                "path": path,
                "sha256": SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined(),
                "byteCount": raw.count,
            ]
        }
        var pointer: [String: Any] = ["schemaVersion": 2, "sourceBuild": build, "files": entries]
        var canonical = try JSONSerialization.data(withJSONObject: pointer, options: [.sortedKeys, .withoutEscapingSlashes])
        canonical.append(10)
        let buildID = SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
        pointer["build"] = buildID
        var pointerRaw = try JSONSerialization.data(withJSONObject: pointer, options: [.sortedKeys, .withoutEscapingSlashes])
        pointerRaw.append(10)
        var routes: [String: Data] = ["/market-prices/v2/latest.json": pointerRaw]
        for (path, body) in v2Bodies {
            routes["/market-prices/v2/builds/\(buildID)/\(path)"] = body
        }
        return (pointerRaw, buildID, routes, v1Routes)
    }

    @MainActor
    func testStep3SignedSnapshotActivationAndTamperedMarketMappingsRejected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3Signed-\(UUID().uuidString)")
        defer { if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) } }

        let keyID = "step3-test-key"
        let privateKey = Curve25519.Signing.PrivateKey()
        let pinnedKey = TradingCardScanner.PokemonCatalogSignatureVerifier.PinnedKey(id: keyID, publicKey: privateKey.publicKey)

        let cards: [PokemonCatalogProviderCard] = [
            .init(id: "me06-001", localID: "001", name: "Heracross", setID: "me06",
                  variants: .init(firstEdition: false, holo: false, normal: true, reverse: true))
        ]
        let providerSet = PokemonCatalogProviderSet(
            id: "me06",
            name: "Delta Reign",
            cards: [.init(id: "me06-001", localID: "001", name: "Heracross")],
            cardCount: .init(total: 1, official: 103)
        )
        let fingerprint = try XCTUnwrap(PokemonCatalogProviderFingerprint.v1(
            providerSet: providerSet,
            cardDetails: Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        ))
        let inputs = ["me06": PokemonCatalogChecklistInput(providerSet: providerSet, cards: cards)]
        let mapping = PokemonCatalogMarketMapping(
            providerCardID: "me06-001",
            variantID: "normal",
            printRun: nil,
            tcgplayerGroupID: 24325,
            tcgplayerProductID: 610001,
            lane: "Normal"
        )
        let mappings = [mapping]
        let generatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let rev10Release = PokemonCatalogCore.PokemonCatalogRelease(
            schemaVersion: PokemonCatalogCore.PokemonCatalogRelease.currentSchemaVersion,
            revision: 10,
            generatedAt: generatedAt,
            sets: [
                PokemonCatalogCore.PokemonCatalogSetDescriptor(
                    providerSetID: "me06", displayName: "Delta Reign", releaseDate: "2026-01-01",
                    releaseOrder: 99, recognitionKind: .expansion, printedCode: "DLR",
                    officialCount: 103, printedPrefix: nil, catalogLocalIDPrefix: nil,
                    localIDPadWidth: nil, scanEnabled: true, logoURL: nil, symbolURL: nil,
                    providerFingerprint: fingerprint, rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules
                ),
            ],
            checklistInputSHA256: try PokemonCatalogChecklistInput.digest(inputs),
            marketMappingsSHA256: try PokemonCatalogCore.PokemonCatalogMarketMappings.digest(mappings)
        )
        let entry = PokemonCatalogSnapshotEntry(
            providerSetID: "me06", displayName: "Delta Reign", printedCode: "DLR",
            officialCount: 103, releaseOrder: 99, providerFingerprint: fingerprint, cardCount: 1,
            resource: "sets/me06-\(fingerprint).json"
        )
        let snapshotData = try PokemonCatalogJSON.encode(PokemonCatalogCore.PokemonCatalogSnapshot(
            generatedAt: generatedAt,
            directoryFingerprint: "step3-fixture",
            entries: [entry],
            checklists: ["me06": [PokemonCatalogCardSummary(providerCardID: "me06-001", localID: "001", name: "Heracross", imageURL: nil)]],
            checklistInputs: inputs,
            marketMappings: mappings
        ))

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Step3CatalogMockURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); Step3CatalogMockURLProtocol.handler = nil }

        let client = PokemonCatalogUpdateClient(session: session)
        let releaseRoot = root.appendingPathComponent("releases")
        let checklistRoot = root.appendingPathComponent("checklists")
        let store = PokemonChecklistStore(root: checklistRoot, bundle: nil)
        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: releaseRoot),
            checklistStore: store,
            client: client,
            keys: [pinnedKey],
            rolloutMode: .remoteAuthority
        )

        let baselineRelease = PokemonCatalogCore.PokemonCatalogRelease(
            schemaVersion: PokemonCatalogCore.PokemonCatalogRelease.currentSchemaVersion,
            revision: 9,
            generatedAt: generatedAt,
            sets: rev10Release.sets
        )
        let baselineEnvelope = try PokemonCatalogCore.PokemonCatalogSignatureVerifier.sign(
            release: baselineRelease, privateKey: privateKey, keyID: keyID
        )
        guard case .activated = await coordinator.activateEnvelope(baselineEnvelope) else {
            return XCTFail("Expected baseline rev 9 activation")
        }
        // Without marketMappingsSHA256, signed table is empty and bundled mappings remain valid.
        XCTAssertTrue(coordinator.marketMappingsSnapshot.entries.isEmpty)
        let bundledAuthority = PokemonPriceAdapter.priceAuthority(signedMappings: coordinator.marketMappingsSnapshot)
        XCTAssertNotNil(bundledAuthority.identityByPriceKey["pokemon:30th-c-014:holo"])

        let rev10Envelope = try PokemonCatalogCore.PokemonCatalogSignatureVerifier.sign(
            release: rev10Release, privateKey: privateKey, keyID: keyID
        )
        Step3CatalogMockURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/v1/releases/10/pokemon-catalog-snapshot.json")
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, snapshotData)
        }
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        _ = await coordinator.bindPriceAuthority(to: container)
        let oldMapping = PokemonCatalogMarketMapping(providerCardID: "me06-001", variantID: "normal",
            tcgplayerGroupID: 24325, tcgplayerProductID: 610000, lane: "Normal")
        try await coordinator.installMarketMappingsForTesting([oldMapping], revision: 9)
        let oldIdentity = PokemonResolvedMarketMapping.signed(oldMapping).catalogIdentity
        let oldPrice = NormalizedPrice(unitMarketPriceUSD: 12, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "tcgplayer:610000:Normal", sourceUpdatedAt: nil, fetchedAt: .now,
            catalogIdentity: oldIdentity)
        let prices = PriceStore(context: container.mainContext)
        XCTAssertTrue(prices.store(.price(oldPrice), game: .pokemon, printingID: "me06-001", variantID: "normal"))
        try container.mainContext.save()
        let instrumentKey = PriceRecord.key(game: .pokemon, printingID: "me06-001", variantID: "normal")
        let currentFile = releaseRoot.appendingPathComponent(PokemonCatalogReleaseStore.Slot.current.rawValue)
        let priorBytes = try Data(contentsOf: currentFile)
        try FileManager.default.removeItem(at: currentFile)
        try FileManager.default.createDirectory(at: currentFile, withIntermediateDirectories: false)
        try Data([1]).write(to: currentFile.appendingPathComponent("occupied"))
        guard case .rejected = await coordinator.activateEnvelope(rev10Envelope) else {
            return XCTFail("Expected the release file write to fail")
        }
        let freshContext = ModelContext(container)
        XCTAssertEqual(PriceStore(context: freshContext).record(forKey: instrumentKey)?.effectiveUnitMarketPriceUSD, 12)
        XCTAssertEqual(PriceObservationLog(context: freshContext).observations(instrumentKey: instrumentKey).count, 1)
        XCTAssertTrue(CollectionStore.acceptsCatalogPrice(oldPrice, game: .pokemon, key: instrumentKey, in: container))
        XCTAssertEqual(coordinator.marketMappingsSnapshot.entries, [oldMapping])
        try FileManager.default.removeItem(at: currentFile)
        try priorBytes.write(to: currentFile, options: .atomic)

        guard case .activated(let event) = await coordinator.activateEnvelope(rev10Envelope) else {
            return XCTFail("Expected rev 10 activation")
        }
        XCTAssertTrue(event.marketMappingsChanged)
        XCTAssertEqual(coordinator.marketMappingsSnapshot.entries, mappings)

        // Corrupt persisted market-mappings.json; relaunch must reject rev 10 and fall back to rev 9.
        let digest = try XCTUnwrap(rev10Release.checklistInputSHA256)
        let mappingsFile = checklistRoot.appendingPathComponent("signed-checklists/10-\(digest)/market-mappings.json")
        let tampered = PokemonCatalogMarketMapping(
            providerCardID: "me06-001", variantID: "normal", printRun: nil,
            tcgplayerGroupID: 24325, tcgplayerProductID: 999999, lane: "Normal"
        )
        try PokemonCatalogCore.PokemonCatalogMarketMappings.encodeCanonical([tampered]).write(to: mappingsFile, options: .atomic)
        let reopenedStore = PokemonChecklistStore(root: checklistRoot, bundle: nil)
        let reopenedCoordinator = PokemonCatalogCoordinator(
            store: .init(root: releaseRoot),
            checklistStore: reopenedStore,
            client: client,
            keys: [pinnedKey],
            rolloutMode: .remoteAuthority
        )
        await reopenedCoordinator.loadPersistedOrBundled()
        let reopenedRevision = await reopenedCoordinator.revision
        XCTAssertEqual(reopenedRevision, 9)
        XCTAssertTrue(reopenedCoordinator.marketMappingsSnapshot.entries.isEmpty)
    }

    @MainActor
    func testStep3RemapBetweenLookupAndCommitRejectsAllWritePathsAndBackfillsLegacy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3Remap-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let context = container.mainContext
        let oldTime = Date(timeIntervalSince1970: 1_750_000_000)

        // Pre-Step-3 legacy .tcgCSV PriceRecord & ReferenceQuote (matching sourceVariantID "holofoil", nil catalogIdentity)
        // plus a mismatched legacy PriceRecord ("Reverse Holofoil" for holo slot) that must be withdrawn.
        let legacyValid = PriceRecord(key: "pokemon:30th-c-014:holo", game: .pokemon, printingID: "30th-c-014", variantID: "holo")
        legacyValid.unitMarketPriceUSD = 11.25
        legacyValid.sourceRaw = PriceSource.tcgCSV.rawValue
        legacyValid.sourceVariantID = "holofoil"
        legacyValid.fetchedAt = oldTime
        legacyValid.lastCheckedAt = oldTime
        legacyValid.lastSuccessfulCheckAt = oldTime
        context.insert(legacyValid)

        let legacyRef = ReferenceQuote(key: "pokemon:30th-c-014:holo", game: .pokemon, printingID: "30th-c-014", variantID: "holo")
        legacyRef.amount = 11.25
        legacyRef.sourceRaw = PriceSource.tcgCSV.rawValue
        legacyRef.sourceVariantID = "holofoil"
        legacyRef.retrievedAt = oldTime
        context.insert(legacyRef)

        let legacyMismatch = PriceRecord(key: "pokemon:30th-c-005:holo", game: .pokemon, printingID: "30th-c-005", variantID: "holo")
        legacyMismatch.unitMarketPriceUSD = 99.0
        legacyMismatch.sourceRaw = PriceSource.tcgCSV.rawValue
        legacyMismatch.sourceVariantID = "Reverse Holofoil"
        legacyMismatch.fetchedAt = oldTime
        legacyMismatch.lastCheckedAt = oldTime
        legacyMismatch.lastSuccessfulCheckAt = oldTime
        context.insert(legacyMismatch)

        let rev1Mapping = PokemonCatalogMarketMapping(
            providerCardID: "me06-001", variantID: "normal", printRun: nil,
            tcgplayerGroupID: 24325, tcgplayerProductID: 610001, lane: "Normal"
        )
        let rev1FirstEd = PokemonCatalogMarketMapping(
            providerCardID: "base1-4", variantID: "holo", printRun: "firstEdition",
            tcgplayerGroupID: 604, tcgplayerProductID: 42382, lane: "1st Edition Holofoil"
        )
        let rev1Shadowless = PokemonCatalogMarketMapping(
            providerCardID: "base1-4", variantID: "holo", printRun: "shadowless",
            tcgplayerGroupID: 1663, tcgplayerProductID: 106999, lane: "Holofoil"
        )

        let ownedCard = CollectedCard(
            collectionKey: "me06-001#normal", game: .pokemon, providerID: "me06-001",
            name: "Heracross", setName: "Delta Reign", setCode: "DLR", cardNumber: "001",
            rarity: nil, imageURL: "https://img.example/1.jpg", thumbnailURL: "https://img.example/1t.jpg",
            variant: .normal, variantResolution: .userConfirmed
        )
        let csvCard = CollectedCard(
            collectionKey: "csv:row-1#normal", game: .pokemon, providerID: "csv:row-1",
            name: "Heracross", setName: "Delta Reign", setCode: "DLR", cardNumber: "001",
            rarity: nil, imageURL: nil, thumbnailURL: nil,
            variant: .normal, variantResolution: .userConfirmed
        )
        csvCard.catalogProviderID = "me06-001"
        let firstEdCard = CollectedCard(
            collectionKey: "base1-4@firstEdition#holo", game: .pokemon, providerID: "base1-4",
            name: "Charizard", setName: "Base Set", setCode: "BS", cardNumber: "4",
            rarity: nil, imageURL: nil, thumbnailURL: nil,
            variant: .holo, variantResolution: .userConfirmed
        )
        firstEdCard.pokemonPrintRunRaw = PokemonPrintRun.firstEdition.rawValue
        let shadowlessCard = CollectedCard(
            collectionKey: "base1-4@shadowless#holo", game: .pokemon, providerID: "base1-4",
            name: "Charizard", setName: "Base Set", setCode: "BS", cardNumber: "4",
            rarity: nil, imageURL: nil, thumbnailURL: nil,
            variant: .holo, variantResolution: .userConfirmed
        )
        shadowlessCard.pokemonPrintRunRaw = PokemonPrintRun.shadowless.rawValue
        for row in [ownedCard, csvCard, firstEdCard, shadowlessCard] { context.insert(row) }
        try context.save()

        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            rolloutMode: .bundledValidationOnly
        )
        _ = await coordinator.bindPriceAuthority(to: container)
        try await coordinator.installMarketMappingsForTesting([rev1Mapping, rev1FirstEd, rev1Shadowless], revision: 1)

        // Legacy 30th-c-014 backfilled in place without invalidation; mismatched 30th-c-005 withdrawn.
        let checkContext = ModelContext(container)
        let checkStore = PriceStore(context: checkContext)
        let validRec = try XCTUnwrap(checkStore.record(forKey: "pokemon:30th-c-014:holo"))
        XCTAssertFalse(validRec.isInvalidated)
        XCTAssertEqual(validRec.effectiveUnitMarketPriceUSD, 11.25)
        XCTAssertNotNil(validRec.catalogPriceIdentity)
        let validQuote = try XCTUnwrap(QuoteCache(context: checkContext).quote(
            game: .pokemon, printingID: "30th-c-014", variantID: "holo"))
        XCTAssertNil(validQuote.invalidatedAt)
        XCTAssertEqual(validQuote.catalogPriceIdentity, validRec.catalogPriceIdentity)
        let mismatchRec = try XCTUnwrap(checkStore.record(forKey: "pokemon:30th-c-005:holo"))
        XCTAssertTrue(mismatchRec.isInvalidated)
        XCTAssertNil(mismatchRec.effectiveUnitMarketPriceUSD)

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let v1 = try Self.buildStep3V2ManifestAndBodies(
            build: ISO8601DateFormatter().string(from: now),
            capture: now,
            groupPayloads: [
                (category: 3, group: 24325,
                 products: [
                    ["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Heracross A", "extendedData": []],
                    ["productId": 610002, "categoryId": 3, "groupId": 24325, "name": "Heracross B", "extendedData": []],
                 ],
                 prices: [
                    ["productId": 610001, "subTypeName": "Normal", "marketPrice": 20.0],
                    ["productId": 610002, "subTypeName": "Normal", "marketPrice": 35.0],
                 ]),
                (category: 3, group: 604,
                 products: [["productId": 42382, "categoryId": 3, "groupId": 604, "name": "Charizard 1st", "extendedData": []]],
                 prices: [["productId": 42382, "subTypeName": "1st Edition Holofoil", "marketPrice": 5000.0]]),
                (category: 3, group: 1663,
                 products: [["productId": 106999, "categoryId": 3, "groupId": 1663, "name": "Charizard Shadowless", "extendedData": []]],
                 prices: [["productId": 106999, "subTypeName": "Holofoil", "marketPrice": 950.0]]),
            ]
        )
        let server = TCGCSVTestServer(routes: v1.v1Routes, now: now)
        TCGCSVTestURLProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        let productSource = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
            session: session, cacheDirectory: root.appendingPathComponent("prices"), now: { server.now }, spacing: 0
        )
        let resolver = PokemonMarketPriceResolver(productSource: productSource, catalogCoordinator: coordinator)

        // Fetch Rev 1 quotes while Rev 1 is active, then store them on owned + normalized CSV + reference quotes.
        let fetchedRev1 = try await resolver.fallback(cardID: "me06-001", game: .pokemon, variant: .normal, printRun: nil)
        let rev1Quote = try XCTUnwrap(fetchedRev1)
        let fetchedRev1FirstEd = try await resolver.fallback(cardID: "base1-4", game: .pokemon, variant: .holo, printRun: .firstEdition)
        let rev1FirstEdQuote = try XCTUnwrap(fetchedRev1FirstEd)
        let fetchedRev1Shadow = try await resolver.fallback(cardID: "base1-4", game: .pokemon, variant: .holo, printRun: .shadowless)
        let rev1ShadowQuote = try XCTUnwrap(fetchedRev1Shadow)
        let writer = ScannerCollectionWriter(modelContainer: container)
        _ = try await writer.reconcileOwnedPrice(rev1Quote, collectionKey: ownedCard.collectionKey, at: now, shouldContinue: { true })
        _ = try await writer.reconcileOwnedPrice(rev1Quote, collectionKey: csvCard.collectionKey, at: now, shouldContinue: { true })
        _ = try await writer.reconcileOwnedPrice(rev1FirstEdQuote, collectionKey: firstEdCard.collectionKey, at: now, shouldContinue: { true })
        _ = try await writer.reconcileOwnedPrice(rev1ShadowQuote, collectionKey: shadowlessCard.collectionKey, at: now, shouldContinue: { true })
        QuoteCache(context: ModelContext(container)).store(rev1Quote, game: .pokemon, printingID: "me06-001", variantID: "normal", at: now)

        // Rev 2: remap me06-001 to 610002, withdraw base1-4@firstEdition, keep base1-4@shadowless.
        let rev2Mapping = PokemonCatalogMarketMapping(
            providerCardID: "me06-001", variantID: "normal", printRun: nil,
            tcgplayerGroupID: 24325, tcgplayerProductID: 610002, lane: "Normal"
        )
        try await coordinator.installMarketMappingsForTesting([rev2Mapping, rev1Shadowless], revision: 2)

        let postContext = ModelContext(container)
        let postStore = PriceStore(context: postContext)
        XCTAssertTrue(try XCTUnwrap(postStore.record(forKey: ownedCard.priceKey)).isInvalidated)
        XCTAssertTrue(try XCTUnwrap(postStore.record(forKey: csvCard.priceKey)).isInvalidated)
        XCTAssertTrue(try XCTUnwrap(postStore.record(forKey: firstEdCard.priceKey)).isInvalidated)
        XCTAssertFalse(try XCTUnwrap(postStore.record(forKey: shadowlessCard.priceKey)).isInvalidated,
                       "Print-run isolation must keep Shadowless quote valid")
        XCTAssertNotNil(try XCTUnwrap(QuoteCache(context: postContext).quote(
            game: .pokemon, printingID: "me06-001", variantID: "normal")).invalidatedAt)
        let log = PriceObservationLog(context: postContext)
        XCTAssertEqual(log.newestObservation(instrumentKey: ownedCard.priceKey)?.kind, .explicitInvalidation)
        XCTAssertEqual(log.newestObservation(instrumentKey: csvCard.priceKey)?.kind, .explicitInvalidation)

        // All three commit paths MUST reject stale Rev 1 quotes after Rev 2 activation:
        let afterRev2 = Date().addingTimeInterval(10)
        XCTAssertFalse(postStore.store(rev1Quote, game: .pokemon, printingID: "me06-001", variantID: "normal", at: afterRev2, refreshCheckedAt: afterRev2))
        XCTAssertFalse(postStore.storeOwnedPrice(rev1Quote, collectionKey: ownedCard.collectionKey, at: afterRev2, refreshCheckedAt: afterRev2))
        XCTAssertFalse(postStore.storeOwnedPrice(rev1Quote, collectionKey: csvCard.collectionKey, at: afterRev2, refreshCheckedAt: afterRev2))
        do {
            _ = try await writer.reconcileOwnedPrice(rev1Quote, collectionKey: ownedCard.collectionKey, at: afterRev2, shouldContinue: { true })
            XCTFail("Expected reconcileOwnedPrice to reject stale Rev 1 quote on native card")
        } catch PriceQuoteError.identityMismatch {}
        do {
            _ = try await writer.reconcileOwnedPrice(rev1Quote, collectionKey: csvCard.collectionKey, at: afterRev2, shouldContinue: { true })
            XCTFail("Expected reconcileOwnedPrice to reject stale Rev 1 quote on normalized CSV card")
        } catch PriceQuoteError.identityMismatch {}

        // Rev 2 quote commits cleanly for both owned and CSV cards, even when fetched from today's earlier mirror build.
        let fetchedRev2 = try await resolver.fallback(cardID: "me06-001", game: .pokemon, variant: .normal, printRun: nil)
        let rev2Quote = try XCTUnwrap(fetchedRev2)
        let recRev2 = try await writer.reconcileOwnedPrice(rev2Quote, collectionKey: ownedCard.collectionKey, at: afterRev2.addingTimeInterval(10), shouldContinue: { true })
        XCTAssertEqual(recRev2.display.amount, 35.0)
        let csvRev2 = try await writer.reconcileOwnedPrice(rev2Quote, collectionKey: csvCard.collectionKey, at: afterRev2.addingTimeInterval(10), shouldContinue: { true })
        XCTAssertEqual(csvRev2.display.amount, 35.0)
    }

    @MainActor
    func testStep3MissingLaneVsNullRowAndMissingGroupAcrossV1AndV2AndEditionLanes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3Lanes-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let build = ISO8601DateFormatter().string(from: now)
        let manifests = try Self.buildStep3V2ManifestAndBodies(
            build: build,
            capture: now,
            groupPayloads: [
                (category: 3, group: 604,
                 products: [
                    ["productId": 42382, "categoryId": 3, "groupId": 604, "name": "Charizard", "extendedData": []],
                 ],
                 prices: [
                    ["productId": 42382, "subTypeName": "1st Edition Holofoil", "marketPrice": 4200.0],
                    ["productId": 42382, "subTypeName": "Unlimited Holofoil", "marketPrice": 350.0],
                    ["productId": 42382, "subTypeName": "Reverse Holofoil", "marketPrice": NSNull()],
                    // Notice: "Normal" lane is intentionally OMITTED (catalog-ahead-of-price lag).
                 ]),
                (category: 3, group: 1663,
                 products: [
                    ["productId": 106999, "categoryId": 3, "groupId": 1663, "name": "Charizard Shadowless", "extendedData": []],
                 ],
                 prices: [
                    ["productId": 106999, "subTypeName": "Holofoil", "marketPrice": NSNull()],
                 ]),
            ]
        )
        let server = TCGCSVTestServer(routes: manifests.v1Routes, now: now)
        for (path, body) in manifests.routes { server.setRawRoute(path, body) }
        TCGCSVTestURLProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            rolloutMode: .bundledValidationOnly
        )
        try await coordinator.installMarketMappingsForTesting([
            PokemonCatalogMarketMapping(providerCardID: "base1-4", variantID: "holo", printRun: "firstEdition",
                tcgplayerGroupID: 604, tcgplayerProductID: 42382, lane: "1st Edition Holofoil"),
            PokemonCatalogMarketMapping(providerCardID: "base1-4", variantID: "holo", printRun: "unlimited",
                tcgplayerGroupID: 604, tcgplayerProductID: 42382, lane: "Unlimited Holofoil"),
            PokemonCatalogMarketMapping(providerCardID: "base1-4", variantID: "normal", printRun: nil,
                tcgplayerGroupID: 604, tcgplayerProductID: 42382, lane: "Normal"),
            PokemonCatalogMarketMapping(providerCardID: "base1-4", variantID: "reverse", printRun: nil,
                tcgplayerGroupID: 604, tcgplayerProductID: 42382, lane: "Reverse Holofoil"),
            PokemonCatalogMarketMapping(providerCardID: "base1-4", variantID: "holo", printRun: "shadowless",
                tcgplayerGroupID: 1663, tcgplayerProductID: 106999, lane: "Holofoil"),
            // Group 999999 is missing from both v1 (HTTP 404) and v2 (omitted from manifest).
            PokemonCatalogMarketMapping(providerCardID: "sv08-001", variantID: "holo", printRun: nil,
                tcgplayerGroupID: 999999, tcgplayerProductID: 777001, lane: "Holofoil"),
        ], revision: 1)

        for (label, baseURL) in [
            ("v1", URL(string: "https://catalog.scan-stash.com/market-prices/v1")!),
            ("v2", URL(string: "https://catalog.scan-stash.com/market-prices/v2")!),
        ] {
            let source = TCGCSVProductPriceSource(
                baseURL: baseURL, session: session,
                cacheDirectory: root.appendingPathComponent("cache-\(label)"),
                now: { server.now }, spacing: 0
            )
            // 1. Both 1st Edition Holofoil and Unlimited Holofoil quote cleanly.
            let adapter = PokemonPriceAdapter(productPriceSource: source, catalogCoordinator: coordinator)
            let identity = GamePriceIdentity(game: .pokemon, printingID: "base1-4", setID: "base1",
                                             displaySetCode: "BS", cardNumber: "4", language: "en")
            let firstEd = try await adapter.refresh(.init(
                identity: identity, variant: .holo, pokemonPrintRun: .firstEdition,
                catalogRefreshOverride: { XCTFail("Live mirror should skip TCGdex"); return .unavailable(nil) }
            ))
            XCTAssertEqual(firstEd.usablePrice?.unitMarketPriceUSD, 4200.0, label)
            XCTAssertEqual(firstEd.usablePrice?.sourceVariantID, "tcgplayer:42382:1st Edition Holofoil", label)

            let unlimited = try await adapter.refresh(.init(
                identity: identity, variant: .holo, pokemonPrintRun: .unlimited,
                catalogRefreshOverride: { XCTFail("Live mirror should skip TCGdex"); return .unavailable(nil) }
            ))
            XCTAssertEqual(unlimited.usablePrice?.unitMarketPriceUSD, 350.0, label)

            // 2. Omitted lane row ("Normal") throws providerUnavailable in quoteReviewedProduct and falls back to TCGdex.
            do {
                _ = try await source.quoteReviewedProduct(category: 3, group: 604, productID: 42382,
                    lane: "Normal", minimumFetchedAt: nil)
                XCTFail("Missing lane row must not return confirmed null quote on \(label)")
            } catch PriceQuoteError.providerUnavailable {}

            let tcgdexFallback = NormalizedPrice(unitMarketPriceUSD: 14.5, currencyCode: "USD",
                source: .tcgplayer, sourceVariantID: "normal", sourceUpdatedAt: now, fetchedAt: now)
            let missingLaneResult = try await adapter.refresh(.init(
                identity: identity, variant: .normal, pokemonPrintRun: nil,
                catalogRefreshOverride: { .price(tcgdexFallback) }
            ))
            XCTAssertEqual(missingLaneResult.usablePrice?.unitMarketPriceUSD, 14.5, label)
            XCTAssertEqual(missingLaneResult.usablePrice?.source, .tcgplayer, label)

            // 3. Explicit null row ("Reverse Holofoil") returns .unavailable(.tcgCSV) directly, and falls back to TCGdex for ordinary finish.
            let directNull = try await source.quoteReviewedProduct(category: 3, group: 604, productID: 42382,
                lane: "Reverse Holofoil", minimumFetchedAt: nil)
            XCTAssertEqual(directNull, .unavailable(.tcgCSV), label)

            // 4. Shadowless explicit null row does NOT fall back to TCGdex Unlimited!
            let shadowlessResult = try await adapter.refresh(.init(
                identity: identity, variant: .holo, pokemonPrintRun: .shadowless,
                catalogRefreshOverride: {
                    XCTFail("Shadowless must never fall back to TCGdex Unlimited on \(label)")
                    return .price(tcgdexFallback)
                }
            ))
            XCTAssertEqual(shadowlessResult, .unavailable(.tcgCSV), label)
            XCTAssertNotNil(shadowlessResult.catalogIdentity, label)

            // 5. Missing group (404 on v1, absent from manifest on v2) throws .providerUnavailable and falls back to TCGdex.
            let missingGroupIdentity = GamePriceIdentity(game: .pokemon, printingID: "sv08-001", setID: "sv08",
                                                         displaySetCode: "SSP", cardNumber: "001", language: "en")
            let missingGroupResult = try await adapter.refresh(.init(
                identity: missingGroupIdentity, variant: .holo, pokemonPrintRun: nil,
                catalogRefreshOverride: { .price(tcgdexFallback) }
            ))
            XCTAssertEqual(missingGroupResult.usablePrice?.unitMarketPriceUSD, 14.5, label)
        }
    }

    @MainActor
    func testStep3SourceAdoptionThroughBothCollectionRefreshAndPriceCheck() async throws {
        let calendar = Calendar(identifier: .gregorian)
        let baseDay = calendar.startOfDay(for: Date())
        let at08 = baseDay.addingTimeInterval(8 * 3600)
        let at09 = baseDay.addingTimeInterval(9 * 3600)
        let at10 = baseDay.addingTimeInterval(10 * 3600)
        let at11 = baseDay.addingTimeInterval(11 * 3600)
        let at12 = baseDay.addingTimeInterval(12 * 3600)
        let at13 = baseDay.addingTimeInterval(13 * 3600)
        let at14 = baseDay.addingTimeInterval(14 * 3600)

        let clock = Self.makeStep3Clock(at12)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3Adopt-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        let v1_08 = try Self.buildStep3V2ManifestAndBodies(
            build: ISO8601DateFormatter().string(from: at08),
            capture: at08,
            groupPayloads: [(category: 3, group: 24325,
                products: [["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Heracross", "extendedData": []]],
                prices: [["productId": 610001, "subTypeName": "Normal", "marketPrice": 12.0]])]
        )
        let server = TCGCSVTestServer(routes: v1_08.v1Routes, now: at08)
        server.captureDate = at08
        TCGCSVTestURLProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            rolloutMode: .bundledValidationOnly
        )
        let mapping = PokemonCatalogMarketMapping(
            providerCardID: "me06-001", variantID: "normal", printRun: nil,
            tcgplayerGroupID: 24325, tcgplayerProductID: 610001, lane: "Normal"
        )
        try await coordinator.installMarketMappingsForTesting([mapping], revision: 1)

        // Part A: Price Check path (10:00 TCGdex $10 -> 12:00 PriceCheck refresh gets 08:00 mirror $12 -> reconcileOwnedPrice at 12:00)
        do {
            let container = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
            _ = await coordinator.bindPriceAuthority(to: container)
            let context = container.mainContext
            let owned = CollectedCard(
                collectionKey: "me06-001#normal", game: .pokemon, providerID: "me06-001",
                name: "Heracross", setName: "Delta Reign", setCode: "DLR", cardNumber: "001",
                rarity: nil, imageURL: "https://img.example/1.jpg", thumbnailURL: "https://img.example/1t.jpg",
                variant: .normal, variantResolution: .userConfirmed
            )
            context.insert(owned)
            XCTAssertTrue(PriceStore(context: context).store(.price(NormalizedPrice(
                unitMarketPriceUSD: 10.0, currencyCode: "USD", source: .tcgplayer,
                sourceVariantID: "normal", sourceUpdatedAt: at10, fetchedAt: at10
            )), game: .pokemon, printingID: owned.priceStorageID, variantID: "normal", at: at10))
            try context.save()

            let productSource = TCGCSVProductPriceSource(
                baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
                session: session, cacheDirectory: root.appendingPathComponent("pc-cache"),
                now: { clock.date }, spacing: 0
            )
            let quoteService = PriceQuoteService(productPriceSource: productSource, pokemonCatalogCoordinator: coordinator)
            let priceCheck = PriceCheckCoordinator(context: context, quoteService: quoteService, now: { clock.date })
            let card = try JSONDecoder().decode(TCGdexCard.self, from: Data("""
            {"id":"me06-001","localId":"001","name":"Heracross",
             "set":{"id":"me06","name":"Delta Reign","cardCount":{"total":103,"official":103}},
             "variants":{"firstEdition":false,"normal":true,"holo":false,"reverse":true}}
            """.utf8))
            let setDef = PokemonSetDefinition(printedCode: "DLR", tcgdexSetID: "me06", officialCount: 103, releaseIndex: 99)
            let resolvedScan = ResolvedScan(
                request: ScanRequest(
                    subject: ScanSubject(identifier: .pokemon(setCode: "DLR", cardNumber: "001", printedTotal: 103, setDefinition: setDef)),
                    purpose: .priceCheck,
                    generation: 1
                ),
                card: .pokemon(card, setCode: "DLR"),
                resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
                pokemonPrintRun: nil,
                options: [.normal, .reverse],
                catalogRetrievedAt: at10
            )
            let initial = priceCheck.present(resolvedScan, usesOwnedPrice: true)
            let refreshOutcome = await priceCheck.refresh(initial)
            guard case let .quote(newLookup) = refreshOutcome,
                  case let .price(newQuote) = newLookup else {
                return XCTFail("Expected Price Check to adopt 08:00 mirror over 10:00 TCGdex, got \(refreshOutcome)")
            }
            XCTAssertEqual(newQuote.source, .tcgCSV)
            XCTAssertEqual(newQuote.unitMarketPriceUSD, 12.0)
            XCTAssertEqual(newQuote.fetchedAt, at08)

            let writer = ScannerCollectionWriter(modelContainer: container)
            let reconciled = try await writer.reconcileOwnedPrice(
                newLookup, collectionKey: owned.collectionKey,
                expectedSelectedKey: owned.priceKey, expectedRowCount: 1,
                at: at12, shouldContinue: { true }
            )
            XCTAssertNil(reconciled.retainedReason)
            XCTAssertEqual(reconciled.display.amount, 12.0)
            XCTAssertEqual(reconciled.display.source, .tcgCSV)
            XCTAssertEqual(reconciled.display.fetchedAt, at08)

            let verifyContext = ModelContext(container)
            let rec = try XCTUnwrap(PriceStore(context: verifyContext).record(forKey: owned.priceKey))
            XCTAssertEqual(rec.lastCheckedAt, at12)
            XCTAssertEqual(rec.lastSuccessfulCheckAt, at12)
            let observations = PriceObservationLog(context: verifyContext).observations(instrumentKey: owned.priceKey)
            XCTAssertEqual(observations.count, 2)
            XCTAssertEqual(observations.last?.kind, .sourceTransition)
            XCTAssertEqual(observations.last?.receivedAt, at12)
            XCTAssertEqual(observations.last?.effectiveAt, at12)
            XCTAssertEqual(observations.last?.amount, Money(rounding: 12.0))
        }

        // Part B: Direct PriceStore / Collection Refresh adoption (08:00 mirror / 10:00 TCGdex / 12:00 adopt / 13:00 idempotent / 14:00 09:00 build + 11:00 invalidation guard)
        do {
            let container = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
            _ = await coordinator.bindPriceAuthority(to: container)
            let context = container.mainContext
            let owned = CollectedCard(
                collectionKey: "me06-001#normal", game: .pokemon, providerID: "me06-001",
                name: "Heracross", setName: "Delta Reign", setCode: "DLR", cardNumber: "001",
                rarity: nil, imageURL: "https://img.example/1.jpg", thumbnailURL: "https://img.example/1t.jpg",
                variant: .normal, variantResolution: .userConfirmed
            )
            context.insert(owned)
            let store = PriceStore(context: context)
            XCTAssertTrue(store.store(.price(NormalizedPrice(
                unitMarketPriceUSD: 10.0, currencyCode: "USD", source: .tcgplayer,
                sourceVariantID: "normal", sourceUpdatedAt: at10, fetchedAt: at10
            )), game: .pokemon, printingID: owned.priceStorageID, variantID: "normal", at: at10))
            try context.save()

            let mirrorResolver = PokemonMarketPriceResolver(
                productSource: TCGCSVProductPriceSource(
                    baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
                    session: session, cacheDirectory: root.appendingPathComponent("col-cache"),
                    now: { at12 }, spacing: 0
                ),
                catalogCoordinator: coordinator
            )
            let fetchedMirror08 = try await mirrorResolver.fallback(cardID: "me06-001", game: .pokemon, variant: .normal, printRun: nil)
            let mirror08 = try XCTUnwrap(fetchedMirror08)
            // 12:00 check adopts 08:00 mirror.
            XCTAssertTrue(store.storeOwnedPrice(mirror08, collectionKey: owned.collectionKey, at: at12, refreshCheckedAt: at12))
            XCTAssertTrue(store.save())
            var rec = try XCTUnwrap(store.record(forKey: owned.priceKey))
            XCTAssertEqual(rec.source, .tcgCSV)
            XCTAssertEqual(rec.effectiveUnitMarketPriceUSD, 12.0)
            XCTAssertEqual(rec.fetchedAt, at08)
            XCTAssertEqual(rec.lastCheckedAt, at12)

            // 13:00 repeat with same 08:00 mirror advances lastCheckedAt without appending an observation.
            XCTAssertTrue(store.storeOwnedPrice(mirror08, collectionKey: owned.collectionKey, at: at13, refreshCheckedAt: at13))
            XCTAssertTrue(store.save())
            rec = try XCTUnwrap(store.record(forKey: owned.priceKey))
            XCTAssertEqual(rec.fetchedAt, at08)
            XCTAssertEqual(rec.lastCheckedAt, at13)
            var obs = PriceObservationLog(context: context).observations(instrumentKey: owned.priceKey)
            XCTAssertEqual(obs.count, 2)
            XCTAssertEqual(obs[1].kind, .sourceTransition)
            XCTAssertEqual(obs[1].receivedAt, at12)
            XCTAssertEqual(obs[1].effectiveAt, at12)

            // 14:00 newer 09:00 mirror capture ($15) updates monotonically at receivedAt=14:00, effectiveAt=14:00, and fetchedAt=09:00.
            let v1_09 = try Self.buildStep3V2ManifestAndBodies(
                build: ISO8601DateFormatter().string(from: at09),
                capture: at09,
                groupPayloads: [(category: 3, group: 24325,
                    products: [["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Heracross", "extendedData": []]],
                    prices: [["productId": 610001, "subTypeName": "Normal", "marketPrice": 15.0]])]
            )
            let server09 = TCGCSVTestServer(routes: v1_09.v1Routes, now: at09)
            server09.captureDate = at09
            TCGCSVTestURLProtocol.server = server09
            let resolver09 = PokemonMarketPriceResolver(
                productSource: TCGCSVProductPriceSource(
                    baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
                    session: session, cacheDirectory: root.appendingPathComponent("col-cache-09"),
                    now: { at14 }, spacing: 0
                ),
                catalogCoordinator: coordinator
            )
            let fetchedMirror09 = try await resolver09.fallback(cardID: "me06-001", game: .pokemon, variant: .normal, printRun: nil)
            let mirror09 = try XCTUnwrap(fetchedMirror09)
            XCTAssertTrue(store.storeOwnedPrice(mirror09, collectionKey: owned.collectionKey, at: at14, refreshCheckedAt: at14))
            XCTAssertTrue(store.save())
            XCTAssertEqual(store.record(forKey: owned.priceKey)?.fetchedAt, at09)
            obs = PriceObservationLog(context: context).observations(instrumentKey: owned.priceKey)
            XCTAssertEqual(obs.count, 3)
            XCTAssertEqual(obs[2].kind, .marketUpdate)
            XCTAssertEqual(obs[2].receivedAt, at14)
            XCTAssertEqual(obs[2].effectiveAt, at14)
            XCTAssertEqual(obs[2].amount, Money(rounding: 15.0))

            // Verify PortfolioReplay keeps the 10:00 -> 12:00 jump as a pricingAdjustment (sourceTransition), not market gain.
            let ledgerOutcome = InventoryLedger(context: context).record(
                owned,
                kind: .acquire,
                source: .scan,
                deltaQuantity: 1,
                occurredAt: baseDay.addingTimeInterval(6 * 3600)
            )
            XCTAssertNotNil(ledgerOutcome.event)
            try context.save()
            let replay = PortfolioReplayEngine.replay(
                PortfolioReplayInput(
                    events: try context.fetch(FetchDescriptor<InventoryEvent>()).map(PortfolioEngine.entry(from:)),
                    observations: obs.map(PortfolioEngine.observationEntry(from:)),
                    coverage: PortfolioCoverageIndex(),
                    epoch: baseDay,
                    through: at14.addingTimeInterval(3600),
                    timeZoneIdentifier: calendar.timeZone.identifier
                )
            )
            let live = try XCTUnwrap(replay.live)
            XCTAssertEqual(live.attribution.currentValue, Money(rounding: 15.0))
            XCTAssertEqual(live.attribution.pricingAdjustment, Money(rounding: 2.0),
                           "The $10 -> $12 switch from TCGdex to mirror must attribute +$2 to pricing adjustment, not market gain")
            XCTAssertEqual(live.attribution.market, Money(rounding: 3.0),
                           "Only the $12 -> $15 same-source move counts as market change")

            // 11:00 explicit invalidation MUST still block an 08:00 mirror capture at 12:00.
            let invContainer = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
            _ = await coordinator.bindPriceAuthority(to: invContainer)
            let invCtx = invContainer.mainContext
            let invCard = CollectedCard(
                collectionKey: "me06-001#normal", game: .pokemon, providerID: "me06-001",
                name: "Heracross", setName: "Delta Reign", setCode: "DLR", cardNumber: "001",
                rarity: nil, imageURL: nil, thumbnailURL: nil, variant: .normal, variantResolution: .userConfirmed
            )
            invCtx.insert(invCard)
            let invStore = PriceStore(context: invCtx)
            XCTAssertTrue(invStore.store(.price(NormalizedPrice(
                unitMarketPriceUSD: 10.0, currencyCode: "USD", source: .tcgplayer,
                sourceVariantID: "normal", sourceUpdatedAt: at10, fetchedAt: at10
            )), game: .pokemon, printingID: invCard.priceStorageID, variantID: "normal", at: at10))
            XCTAssertNotNil(PriceObservationLog(context: invCtx).recordInvalidation(
                instrumentKey: invCard.priceKey, source: .tcgplayer, at: at11
            ))
            try invCtx.save()
            XCTAssertEqual(PriceStore.ownedPriceRetentionReason(
                existing: invStore.record(forKey: invCard.priceKey),
                incoming: mirror08, now: at12, checkedAt: at12
            ), .invalidated)
            XCTAssertFalse(invStore.store(mirror08, game: .pokemon, printingID: invCard.priceStorageID,
                                          variantID: "normal", at: at12, refreshCheckedAt: at12))
            XCTAssertTrue(try XCTUnwrap(invStore.record(forKey: invCard.priceKey)).isInvalidated)
        }
    }

    @MainActor
    func testStep3RevalidatedStaleMirrorAndRetainedFailureLoseToLiveTCGdex() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3StaleMirror-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let threeDaysAgo = now.addingTimeInterval(-3 * 86_400)
        let staleBuild = ISO8601DateFormatter().string(from: threeDaysAgo)
        let staleV1 = try Self.buildStep3V2ManifestAndBodies(
            build: staleBuild,
            capture: threeDaysAgo,
            groupPayloads: [(category: 3, group: 24325,
                products: [["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Exeggcute", "extendedData": []]],
                prices: [["productId": 610001, "subTypeName": "Normal", "marketPrice": 11.0]])]
        )
        let server = TCGCSVTestServer(routes: staleV1.v1Routes, now: now)
        server.captureDate = threeDaysAgo
        TCGCSVTestURLProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            rolloutMode: .bundledValidationOnly
        )
        let mapping = PokemonCatalogMarketMapping(
            providerCardID: "sv08-001", variantID: "normal", printRun: nil,
            tcgplayerGroupID: 24325, tcgplayerProductID: 610001, lane: "Normal"
        )
        try await coordinator.installMarketMappingsForTesting([mapping], revision: 1)

        let productSource = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
            session: session, cacheDirectory: root.appendingPathComponent("prices"),
            now: { now }, spacing: 0
        )
        let liveTCGdexPrice = NormalizedPrice(
            unitMarketPriceUSD: 18.0, currencyCode: "USD", source: .tcgplayer,
            sourceVariantID: "normal", sourceUpdatedAt: now, fetchedAt: now
        )
        // Warm cache, then revalidate cleanly (returns stale 3-day-old quote with retainedAfterRefreshFailure == nil).
        let adapter = PokemonPriceAdapter(productPriceSource: productSource, catalogCoordinator: coordinator)
        let identity = GamePriceIdentity(game: .pokemon, printingID: "sv08-001", setID: "sv08",
                                         displaySetCode: "SSP", cardNumber: "001", language: "en")
        let adapterResult = try await adapter.refresh(.init(
            identity: identity, variant: .normal, pokemonPrintRun: nil,
            catalogRefreshOverride: { .price(liveTCGdexPrice) }
        ))
        XCTAssertEqual(adapterResult.usablePrice?.unitMarketPriceUSD, 18.0,
                       "Current live TCGdex quote must beat a successfully revalidated 3-day-old mirror build")
        XCTAssertEqual(adapterResult.usablePrice?.source, .tcgplayer)

        // BrowseCatalog also prefers current live TCGdex over a revalidated 3-day-old mirror build.
        let isoNow = ISO8601DateFormatter().string(from: now)
        let card = try JSONDecoder().decode(TCGdexCard.self, from: Data("""
        {"id":"sv08-001","localId":"001","name":"Exeggcute",
         "set":{"id":"sv08","name":"Surging Sparks","cardCount":{"total":191,"official":191}},
         "variants":{"firstEdition":false,"normal":true,"holo":false,"reverse":true},
         "pricing":{"tcgplayer":{"updated":"\(isoNow)","normal":{"marketPrice":18.0}}}}
        """.utf8))
        let setCatalog = try JSONDecoder().decode(TCGdexSetCatalog.self, from: Data("""
        {"id":"sv08","name":"Surging Sparks","cards":[{"id":"sv08-001","localId":"001","name":"Exeggcute"}],
         "cardCount":{"total":191,"official":191}}
        """.utf8))
        let summary = CatalogCardSummary(
            game: .pokemon, providerID: "sv08-001",
            setID: CatalogSetID(game: .pokemon, providerID: "sv08"),
            setName: "Surging Sparks", setCode: "SSP", name: "Exeggcute",
            collectorNumber: "001", thumbnailURL: nil, imageURL: nil
        )
        let browse = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("browse")),
            pokemonTransport: Step3BrowseTransport(set: setCatalog, card: card),
            pokemonProductPriceSource: productSource,
            catalogCoordinator: coordinator,
            now: { now }
        )
        let browseResult = try await browse.price(for: summary, variant: .normal)
        XCTAssertEqual(browseResult.usablePrice?.unitMarketPriceUSD, 18.0)
        XCTAssertEqual(browseResult.usablePrice?.source, .tcgplayer)

        // Retained-after-failure mirror quote MUST lose to live TCGdex!
        let retainedQuote = NormalizedPrice(
            unitMarketPriceUSD: 11.0, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "tcgplayer:610001:Normal", sourceUpdatedAt: nil,
            fetchedAt: now, retainedAfterRefreshFailure: true
        )
        let selection = PokemonLivePriceSelection.select(
            mirror: PokemonLivePriceSelection.classifyMirror(.price(retainedQuote), now: now),
            tcgdex: .success(.price(liveTCGdexPrice)),
            now: now
        )
        guard case let .resolved(winning) = selection else { return XCTFail("Expected TCGdex to beat retained mirror") }
        XCTAssertEqual(winning.usablePrice?.source, .tcgplayer)
        XCTAssertEqual(winning.usablePrice?.unitMarketPriceUSD, 18.0)
    }

    @MainActor
    func testStep3CollectionMirrorFirstAndCaseBArtworkOutageAndBrowseCacheInvalidation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3Collection-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let v1 = try Self.buildStep3V2ManifestAndBodies(
            build: ISO8601DateFormatter().string(from: now),
            capture: now,
            groupPayloads: [(category: 3, group: 24325,
                products: [
                    ["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Settled Card", "extendedData": []],
                    ["productId": 610002, "categoryId": 3, "groupId": 24325, "name": "MissingArt Card", "extendedData": []],
                ],
                prices: [
                    ["productId": 610001, "subTypeName": "Normal", "marketPrice": 22.5],
                    ["productId": 610002, "subTypeName": "Normal", "marketPrice": 44.0],
                    ["productId": 610002, "subTypeName": "Holofoil", "marketPrice": 44.0],
                ])]
        )
        let server = TCGCSVTestServer(routes: v1.v1Routes, now: now)
        server.captureDate = now
        TCGCSVTestURLProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let productSource = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
            session: session, cacheDirectory: root.appendingPathComponent("prices"),
            now: { server.now }, spacing: 0
        )
        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            rolloutMode: .bundledValidationOnly
        )
        try await coordinator.installMarketMappingsForTesting([
            PokemonCatalogMarketMapping(providerCardID: "me06-001", variantID: "normal", printRun: nil,
                tcgplayerGroupID: 24325, tcgplayerProductID: 610001, lane: "Normal"),
            PokemonCatalogMarketMapping(providerCardID: "me06-002", variantID: "holo", printRun: nil,
                tcgplayerGroupID: 24325, tcgplayerProductID: 610002, lane: "Holofoil"),
        ], revision: 1)

        // Subtest 1: Case A settled explicit finish -> 0 TCGdex fetches!
        do {
            let container = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
            _ = await coordinator.bindPriceAuthority(to: container)
            let context = container.mainContext
            let settled = CollectedCard(
                collectionKey: "me06-001#normal", game: .pokemon, providerID: "me06-001",
                name: "Heracross", setName: "Delta Reign", setCode: "DLR", cardNumber: "001",
                rarity: nil, imageURL: "https://img.example/1.jpg", thumbnailURL: "https://img.example/1t.jpg",
                variant: .normal, variantResolution: .userConfirmed
            )
            settled.tcgplayerURL = "https://www.tcgplayer.com/product/610001"
            settled.tcgplayerProductID = "610001"
            context.insert(settled)
            try context.save()

            let targets = try PriceRefreshTargets.make(context: context, usesPriceFallback: false, includeImported: true)
            XCTAssertEqual(targets.count, 1)
            XCTAssertFalse(targets[0].needsPokemonCatalogPass)

            let actor = PriceRefreshModelActor(modelContainer: container)
            await actor.setPokemonFetchOverrideForTesting { _ in
                XCTFail("Case A settled card must not call TCGdex")
                throw URLError(.badURL)
            }
            await actor.setProductPriceSourceForTesting(productSource, catalogCoordinator: coordinator)
            let result = await actor.run(PriceRefreshRequest(
                usesPriceFallback: false, includeImported: true, forceUnsupportedRetry: false,
                sortOldestFirst: false, maximumTargetCount: nil, markRecentlyCheckedIfEmpty: false
            ), progress: { _ in }, shouldContinue: nil)
            guard case let .completed(report) = result else { return XCTFail("Expected completed") }
            XCTAssertEqual(report.priced, 1)
            XCTAssertEqual(report.failed, 0)
            let rec = try XCTUnwrap(PriceStore(context: ModelContext(container)).record(forKey: settled.priceKey))
            XCTAssertEqual(rec.effectiveUnitMarketPriceUSD, 22.5)
            XCTAssertEqual(rec.source, .tcgCSV)
        }

        // Subtest 2: Case B missing artwork + TCGdex outage -> consumes saved live mirror quote, 0 price failure, imageURL stays nil.
        do {
            let container = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
            _ = await coordinator.bindPriceAuthority(to: container)
            let context = container.mainContext
            let missingArt = CollectedCard(
                collectionKey: "me06-002#holo", game: .pokemon, providerID: "me06-002",
                name: "MissingArt", setName: "Delta Reign", setCode: "DLR", cardNumber: "002",
                rarity: nil, imageURL: nil, thumbnailURL: nil,
                variant: .holo, variantResolution: .userConfirmed
            )
            context.insert(missingArt)
            try context.save()

            let targets = try PriceRefreshTargets.make(context: context, usesPriceFallback: false, includeImported: true)
            XCTAssertEqual(targets.count, 1)
            XCTAssertTrue(targets[0].needsPokemonCatalogPass)

            let actor = PriceRefreshModelActor(modelContainer: container)
            let counter = Step3AttemptCounter()
            await actor.setPokemonFetchOverrideForTesting { _ in
                await counter.increment()
                throw URLError(.notConnectedToInternet)
            }
            await actor.setProductPriceSourceForTesting(productSource, catalogCoordinator: coordinator)
            let result = await actor.run(PriceRefreshRequest(
                usesPriceFallback: false, includeImported: true, forceUnsupportedRetry: false,
                sortOldestFirst: false, maximumTargetCount: nil, markRecentlyCheckedIfEmpty: false
            ), progress: { _ in }, shouldContinue: nil)
            guard case let .completed(report) = result else { return XCTFail("Expected completed") }
            let fetches = await counter.value
            XCTAssertEqual(fetches, 1, "Case B should still attempt TCGdex for artwork backfill")
            XCTAssertEqual(report.priced, 1)
            XCTAssertEqual(report.failed, 0)
            let readCtx = ModelContext(container)
            let rec = try XCTUnwrap(PriceStore(context: readCtx).record(forKey: missingArt.priceKey))
            XCTAssertEqual(rec.effectiveUnitMarketPriceUSD, 44.0)
            XCTAssertEqual(rec.source, .tcgCSV)
            XCTAssertNil(rec.lastFailureAt)
            let reloadedCard = try XCTUnwrap(readCtx.fetch(FetchDescriptor<CollectedCard>()).first)
            XCTAssertNil(reloadedCard.imageURL, "Artwork stays nil for the next successful catalog check")
        }

        // Subtest 3: Unpriced legacy 30th-c card during mirror outage MUST reach TCGdex (not blocked by synthetic shortcut).
        do {
            let container = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
            let context = container.mainContext
            let legacy = CollectedCard(
                collectionKey: "30th-c-014#holo", game: .pokemon, providerID: "30th-c-014",
                name: "Pikachu", setName: "30th Classic Collection", setCode: "30C", cardNumber: "58/102",
                rarity: nil, imageURL: nil, thumbnailURL: nil,
                variant: .holo, variantResolution: .userConfirmed
            )
            context.insert(legacy)
            try context.save()

            let counter = Step3AttemptCounter()
            let actor = PriceRefreshModelActor(modelContainer: container)
            await actor.setPokemonFetchOverrideForTesting { printing in
                await counter.increment()
                let isoNow = ISO8601DateFormatter().string(from: now)
                let card = try JSONDecoder().decode(TCGdexCard.self, from: Data("""
                {"id":"\(printing.printingID)","localId":"014","name":"Pikachu",
                 "set":{"id":"30th-c","name":"30th Classic Collection","cardCount":{"total":30,"official":30}},
                 "variants":{"firstEdition":false,"normal":false,"holo":true,"reverse":false},
                 "pricing":{"tcgplayer":{"updated":"\(isoNow)","holofoil":{"marketPrice":6.25}}}}
                """.utf8))
                return .pokemon(card, setCode: "30C")
            }
            let failingServer = TCGCSVTestServer(routes: v1.v1Routes, now: now)
            failingServer.fail = true
            TCGCSVTestURLProtocol.server = failingServer
            let failingService = makeService(server: failingServer, root: root.appendingPathComponent("failing-legacy"))
            await actor.setTCGCSVSourceForTesting(failingService)

            let result = await actor.run(PriceRefreshRequest(
                usesPriceFallback: false, includeImported: true, forceUnsupportedRetry: true,
                sortOldestFirst: false, maximumTargetCount: nil, markRecentlyCheckedIfEmpty: false, intent: .manual
            ), progress: { _ in }, shouldContinue: nil)
            guard case let .completed(report) = result else { return XCTFail("Expected completed") }
            let tcgdexCalls = await counter.value
            XCTAssertEqual(tcgdexCalls, 1, "Unpriced 30th-c card during mirror outage must fall through to live TCGdex")
            XCTAssertEqual(report.priced, 1)
            let rec = try XCTUnwrap(PriceStore(context: ModelContext(container)).record(forKey: legacy.priceKey))
            XCTAssertEqual(rec.effectiveUnitMarketPriceUSD, 6.25)
            XCTAssertEqual(rec.source, .tcgplayer)
        }

        // Subtest 4: BrowseCatalog uses signed mirror first (0 TCGdex detail fetches) and invalidates when mappings change.
        do {
            TCGCSVTestURLProtocol.server = server
            let browse = BrowseCatalog(
                cache: CatalogCacheStore(root: root.appendingPathComponent("browse-signed")),
                pokemonTransport: UnavailablePokemonTransport(),
                pokemonProductPriceSource: productSource,
                catalogCoordinator: coordinator,
                now: { now }
            )
            let summary = CatalogCardSummary(
                game: .pokemon, providerID: "me06-001",
                setID: CatalogSetID(game: .pokemon, providerID: "me06"),
                setName: "Delta Reign", setCode: "DLR", name: "Heracross",
                collectorNumber: "001", thumbnailURL: nil, imageURL: nil
            )
            let first = try await browse.price(for: summary, variant: .normal)
            XCTAssertEqual(first.usablePrice?.unitMarketPriceUSD, 22.5)
            XCTAssertEqual(first.usablePrice?.source, .tcgCSV)

            // Remap me06-001 to 610002 ($44 on Normal / new product) -> Browse receives update and serves new price.
            var updates = await browse.catalogUpdates().makeAsyncIterator()
            try await coordinator.installMarketMappingsForTesting([
                PokemonCatalogMarketMapping(providerCardID: "me06-001", variantID: "normal", printRun: nil,
                    tcgplayerGroupID: 24325, tcgplayerProductID: 610002, lane: "Normal"),
            ], revision: 2)
            _ = updates
            let updated = try await browse.price(for: summary, variant: .normal, refreshingPrices: true)
            XCTAssertEqual(updated.usablePrice?.unitMarketPriceUSD, 44.0)
        }
    }

    // MARK: - Review Findings 1-9 Regression Tests

    @MainActor
    func testStep3ReviewFinding1And2ContradictoryMappingAndSignedRemapOverBundledProduct() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3Rev12-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        // Finding 1: contradictory table entries are filtered out and fail runtime validation.
        let badMapping = PokemonCatalogMarketMapping(
            providerCardID: "me06-001", variantID: "normal", printRun: "firstEdition",
            tcgplayerGroupID: 24325, tcgplayerProductID: 610001, lane: "Unlimited Holofoil"
        )
        let filteredTable = PokemonMarketMappingTable(revision: 1, digest: nil, entries: [badMapping])
        XCTAssertTrue(filteredTable.entries.isEmpty)
        XCTAssertNil(filteredTable.mapping(cardID: "me06-001", variantID: "normal", printRun: .firstEdition))

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let v1 = try Self.buildStep3V2ManifestAndBodies(
            build: ISO8601DateFormatter().string(from: now),
            capture: now,
            groupPayloads: [
                // Bundled group 1840 has old product 732417 ($5.0), new group 99925 has remapped product 888021 ($19.75).
                (category: 3, group: 1840,
                 products: [["productId": 732417, "categoryId": 3, "groupId": 1840, "name": "Magmortar - 021/103",
                             "extendedData": [["name": "Number", "value": "021/103"]]]],
                 prices: [["productId": 732417, "subTypeName": "Normal", "marketPrice": 5.0]]),
                (category: 3, group: 99925,
                 products: [["productId": 888021, "categoryId": 3, "groupId": 99925, "name": "Magmortar Remapped", "extendedData": []]],
                 prices: [["productId": 888021, "subTypeName": "Normal", "marketPrice": 19.75]]),
            ]
        )
        let server = TCGCSVTestServer(routes: v1.v1Routes, now: now)
        server.captureDate = now
        TCGCSVTestURLProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let productSource = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
            session: session, cacheDirectory: root.appendingPathComponent("prices"),
            now: { server.now }, spacing: 0
        )
        let checklistStore = PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil)
        let delta = CatalogSet(catalogID: .init(game: .pokemon, providerID: "me06"), name: "Delta Reign", code: "DLR",
                               logoURL: nil, symbolURL: nil, cardCount: 103, releaseDate: nil, sortRank: 29)
        let descriptor = PokemonCatalogSetDescriptor(
            providerSetID: "me06", displayName: "Delta Reign", releaseDate: nil,
            releaseOrder: 29, recognitionKind: .expansion, printedCode: "DLR", officialCount: 103,
            printedPrefix: nil, catalogLocalIDPrefix: nil, localIDPadWidth: nil, scanEnabled: true,
            logoURL: nil, symbolURL: nil
        )
        let registry = PokemonCatalogRegistry(release: .init(revision: 1, generatedAt: now, sets: [descriptor]))
        let summary = CatalogCardSummary(
            game: .pokemon, providerID: "me06-021",
            setID: delta.catalogID,
            setName: delta.name, setCode: delta.code, name: "Magmortar",
            collectorNumber: "021", thumbnailURL: nil, imageURL: nil
        )
        try await checklistStore.replace(.init(
            manifest: .init(schemaVersion: 1, rulesVersion: 1, generatedAt: now,
                            directoryFingerprint: "delta-reign-test", entries: [
                                .init(set: delta, providerID: "me06", officialCount: 103, standardSlotCount: 1,
                                      expandedSlotCount: 1, resource: "sets/me06.json")
                            ]),
            checklists: [delta.id: [summary]]
        ))
        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: checklistStore,
            rolloutMode: .bundledValidationOnly
        )
        await coordinator.overrideRegistry(registry, revision: 1)
        // Finding 2a: signed remap changes product + group on bundled reviewed product me06-021.
        let remapped = PokemonCatalogMarketMapping(
            providerCardID: "me06-021", variantID: "normal", printRun: nil,
            tcgplayerGroupID: 99925, tcgplayerProductID: 888021, lane: "Normal"
        )
        try await coordinator.installMarketMappingsForTesting([remapped], revision: 1)

        let adapter = PokemonPriceAdapter(productPriceSource: productSource, catalogCoordinator: coordinator)
        let identity = GamePriceIdentity(game: .pokemon, printingID: "me06-021", setID: "me06",
                                         displaySetCode: "DLR", cardNumber: "021/103", language: "en")
        let adapterQuote = try await adapter.refresh(.init(
            identity: identity,
            variant: .normal,
            pokemonPrintRun: nil,
            catalogRefreshOverride: nil
        ))
        XCTAssertEqual(adapterQuote.usablePrice?.unitMarketPriceUSD, 19.75)

        let browse = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("browse")),
            pokemonTransport: UnavailablePokemonTransport(),
            pokemonProductPriceSource: productSource,
            checklistStore: checklistStore,
            catalogCoordinator: coordinator,
            now: { now }
        )
        let browseQuote = try await browse.price(for: summary, variant: .normal)
        XCTAssertEqual(browseQuote.usablePrice?.unitMarketPriceUSD, 19.75)

        // Finding 2b: group-only remap on direct resolver.quote(for: bundledProduct) rejects old group instead of restamping it.
        let groupOnlyRemap = PokemonCatalogMarketMapping(
            providerCardID: "me06-021", variantID: "normal", printRun: nil,
            tcgplayerGroupID: 99925, tcgplayerProductID: 732417, lane: "Normal"
        )
        try await coordinator.installMarketMappingsForTesting([groupOnlyRemap], revision: 2)
        let bundled = try XCTUnwrap(PokemonReviewedMarketProduct.entry(for: summary, variantID: PhysicalVariant.normal.id))
        let resolver = PokemonMarketPriceResolver(productSource: productSource, catalogCoordinator: coordinator)
        do {
            _ = try await resolver.quote(for: bundled, cardID: "me06-021")
            XCTFail("Expected group-only remap to reject bundled product quote")
        } catch PriceQuoteError.identityMismatch {}
    }

    @MainActor
    func testStep3ReviewFinding3ActivationBusyDoesNotPersistNewReleaseOnDisk() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3Rev3-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
        }
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let keyID = "step3-f3-key"
        let privateKey = Curve25519.Signing.PrivateKey()
        let pinnedKey = TradingCardScanner.PokemonCatalogSignatureVerifier.PinnedKey(id: keyID, publicKey: privateKey.publicKey)
        let releaseRoot = root.appendingPathComponent("releases")
        let checklistRoot = root.appendingPathComponent("checklists")
        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: releaseRoot),
            checklistStore: PokemonChecklistStore(root: checklistRoot, bundle: nil),
            keys: [pinnedKey],
            rolloutMode: .remoteAuthority
        )
        _ = await coordinator.bindPriceAuthority(to: container)

        let sv08 = try XCTUnwrap(PokemonCatalogRegistry.bundledSeed.descriptor(forProviderSetID: "sv08"))
        let env9 = try TradingCardScanner.PokemonCatalogSignatureVerifier.sign(
            release: PokemonCatalogCore.PokemonCatalogRelease(revision: 9, generatedAt: Date(timeIntervalSince1970: 1_700_000_000), sets: [sv08]),
            privateKey: privateKey, keyID: keyID
        )
        guard case .activated = await coordinator.activateEnvelope(env9) else {
            return XCTFail("Expected rev 9 to activate")
        }

        let env10 = try TradingCardScanner.PokemonCatalogSignatureVerifier.sign(
            release: PokemonCatalogCore.PokemonCatalogRelease(revision: 10, generatedAt: Date(timeIntervalSince1970: 1_700_001_000), sets: [sv08]),
            privateKey: privateKey, keyID: keyID
        )
        let token = try CollectionWriteSerializer.beginExclusive(timeout: .mainThread)
        let rejected = await coordinator.activateEnvelope(env10)
        CollectionWriteSerializer.endExclusive(token)
        guard case let .rejected(error) = rejected else {
            return XCTFail("Expected busy exclusive lock to reject rev 10 activation")
        }
        XCTAssertEqual(error as? CollectionStoreError, .collectionBusy)
        let activeRev = await coordinator.revision
        XCTAssertEqual(activeRev, 9)

        // Restarting a fresh coordinator from disk MUST reload rev 9, never partial rev 10.
        let reloaded = PokemonCatalogCoordinator(
            store: .init(root: releaseRoot),
            checklistStore: PokemonChecklistStore(root: checklistRoot, bundle: nil),
            keys: [pinnedKey],
            rolloutMode: .remoteAuthority
        )
        await reloaded.loadPersistedOrBundled()
        let reloadedRev = await reloaded.revision
        XCTAssertEqual(reloadedRev, 9)
    }

    @MainActor
    func testStep3ReviewFinding4DeferredLaunchCleanupRechecksLiveAuthority() async throws {
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let context = container.mainContext
        let owned = CollectedCard(
            collectionKey: "me06-001#normal", game: .pokemon, providerID: "me06-001",
            name: "Heracross", setName: "Delta Reign", setCode: "DLR", cardNumber: "001",
            rarity: nil, imageURL: nil, thumbnailURL: nil, variant: .normal, variantResolution: .userConfirmed
        )
        context.insert(owned)
        try context.save()

        let rev1Authority = GameCatalogPriceAuthority(
            game: .pokemon,
            managedSources: [.tcgCSV],
            identityByPriceKey: ["pokemon:me06-001:normal": "id-rev1"],
            legacySourceVariantIDsByPriceKey: [:]
        )
        let rev2Authority = GameCatalogPriceAuthority(
            game: .pokemon,
            managedSources: [.tcgCSV],
            identityByPriceKey: ["pokemon:me06-001:normal": "id-rev2"],
            legacySourceVariantIDsByPriceKey: [:]
        )
        CollectionStore.installPriceAuthority(rev2Authority, for: .pokemon, in: container)
        let now = Date()
        XCTAssertTrue(PriceStore(context: context).store(.price(NormalizedPrice(
            unitMarketPriceUSD: 25.0, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "tcgplayer:610002:Normal", sourceUpdatedAt: nil, fetchedAt: now, catalogIdentity: "id-rev2"
        )), game: .pokemon, printingID: "me06-001", variantID: "normal", at: now))
        try context.save()

        let installer = await CatalogPriceAuthorityInstaller.makeBackground(modelContainer: container)
        _ = try await installer.install([rev1Authority], shouldContinue: { true })

        let rec = try XCTUnwrap(PriceStore(context: ModelContext(container)).record(forKey: owned.priceKey))
        XCTAssertFalse(rec.isInvalidated, "Deferred launch cleanup must use live rev2 authority, not stale rev1")
        XCTAssertEqual(rec.effectiveUnitMarketPriceUSD, 25.0)
    }

    @MainActor
    func testStep3ReviewFinding5And6ReferenceQuoteMissAndUnavailableCatalogIdentityGuards() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3Rev56-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
        }
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            rolloutMode: .bundledValidationOnly
        )
        _ = await coordinator.bindPriceAuthority(to: container)
        let rev1 = PokemonCatalogMarketMapping(
            providerCardID: "me06-001", variantID: "normal", printRun: nil,
            tcgplayerGroupID: 24325, tcgplayerProductID: 610001, lane: "Normal"
        )
        try await coordinator.installMarketMappingsForTesting([rev1], revision: 1)
        let rev1Identity = PokemonResolvedMarketMapping.signed(rev1).catalogIdentity

        let morning = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 3600)
        let midday = Date()
        let missTime = morning.addingTimeInterval(600)

        // Finding 5: ReferenceQuote retains Rev 1 miss/invalidation against Rev 1, but accepts same-day Rev 2 replacement.
        let refContext = container.mainContext
        let refCache = QuoteCache(context: refContext)
        let quoteKey = CatalogQuoteKey.make(game: .pokemon, providerID: "me06-001",
                                            printRun: nil, variantID: "normal", treatmentIDs: [])
        _ = refCache.store(.price(NormalizedPrice(
            unitMarketPriceUSD: 12.0, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "tcgplayer:610001:Normal", sourceUpdatedAt: nil, fetchedAt: morning, catalogIdentity: rev1Identity
        )), game: .pokemon, printingID: "me06-001", variantID: "normal", at: morning, successfulCheckAt: morning)
        refCache.recordConfirmedMiss(.init(source: .tcgCSV, checkedAt: missTime, catalogIdentity: rev1Identity), key: quoteKey)
        try refContext.save()

        let rev2 = PokemonCatalogMarketMapping(
            providerCardID: "me06-001", variantID: "normal", printRun: nil,
            tcgplayerGroupID: 24325, tcgplayerProductID: 610002, lane: "Normal"
        )
        try await coordinator.installMarketMappingsForTesting([rev2], revision: 2)
        let rev2Identity = PokemonResolvedMarketMapping.signed(rev2).catalogIdentity

        let afterWithdrawal = Date().addingTimeInterval(5)
        let rev2Quote = NormalizedPrice(
            unitMarketPriceUSD: 35.0, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "tcgplayer:610002:Normal", sourceUpdatedAt: nil, fetchedAt: morning, catalogIdentity: rev2Identity
        )
        let refRow = try XCTUnwrap(QuoteCache(context: ModelContext(container)).quote(
            game: .pokemon, printingID: "me06-001", variantID: "normal"))
        XCTAssertTrue(refRow.hasConfirmedMiss(for: NormalizedPrice(
            unitMarketPriceUSD: 12.0, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "tcgplayer:610001:Normal", sourceUpdatedAt: nil, fetchedAt: morning, catalogIdentity: rev1Identity)))
        XCTAssertFalse(refRow.hasConfirmedMiss(for: rev2Quote))
        refRow.apply(.price(rev2Quote), at: afterWithdrawal)
        XCTAssertEqual(refRow.effectiveAmount, 35.0)
        XCTAssertNil(refRow.lastConfirmedMissAt)

        // Finding 6: in-flight .unavailable(.tcgCSV, catalogIdentity: rev1Identity) is rejected after Rev 2 on all boundaries.
        let card = CollectedCard(
            collectionKey: "me06-001#normal", game: .pokemon, providerID: "me06-001",
            name: "Heracross", setName: "Delta Reign", setCode: "DLR", cardNumber: "001",
            rarity: nil, imageURL: nil, thumbnailURL: nil, variant: .normal, variantResolution: .userConfirmed
        )
        container.mainContext.insert(card)
        try container.mainContext.save()
        let staleNull = PriceLookup.unavailable(.tcgCSV, catalogIdentity: rev1Identity)
        let pStore = PriceStore(context: container.mainContext)
        XCTAssertFalse(pStore.store(staleNull, game: .pokemon, printingID: "me06-001", variantID: "normal",
                                    at: afterWithdrawal, refreshCheckedAt: afterWithdrawal))
        XCTAssertFalse(pStore.storeOwnedPrice(staleNull, collectionKey: card.collectionKey,
                                              at: afterWithdrawal, refreshCheckedAt: afterWithdrawal))
        XCTAssertTrue(PriceObservationLog(context: container.mainContext).observations(instrumentKey: card.priceKey).isEmpty)
        let writer = ScannerCollectionWriter(modelContainer: container)
        do {
            _ = try await writer.reconcileOwnedPrice(staleNull, collectionKey: card.collectionKey, at: afterWithdrawal, shouldContinue: { true })
            XCTFail("Expected superseded null lookup to throw identityMismatch")
        } catch PriceQuoteError.identityMismatch {}
        let quoteService = PriceQuoteService(catalogRefreshOverride: { _, _, _ in staleNull },
                                             pokemonCatalogCoordinator: coordinator)
        let checkCoordinator = PriceCheckCoordinator(
            context: container.mainContext,
            refreshProvider: Step3FixedRefreshProvider(outcome: .quote(staleNull)),
            quoteService: quoteService,
            now: { midday }
        )
        let tcgdexCard = try JSONDecoder().decode(TCGdexCard.self, from: Data("""
        {"id":"me06-001","localId":"001","name":"Heracross",
         "set":{"id":"me06","name":"Delta Reign","cardCount":{"total":103,"official":103}},
         "variants":{"firstEdition":false,"normal":true,"holo":false,"reverse":true}}
        """.utf8))
        let setDef = PokemonSetDefinition(printedCode: "DLR", tcgdexSetID: "me06", officialCount: 103, releaseIndex: 99)
        let scan = ResolvedScan(
            request: ScanRequest(subject: ScanSubject(identifier: .pokemon(setCode: "DLR", cardNumber: "001", printedTotal: 103, setDefinition: setDef)),
                                 purpose: .priceCheck, generation: 1),
            card: .pokemon(tcgdexCard, setCode: "DLR"),
            resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed),
            pokemonPrintRun: nil, options: [.normal], catalogRetrievedAt: midday
        )
        let outcome = await checkCoordinator.refresh(checkCoordinator.present(scan, usesOwnedPrice: true))
        XCTAssertEqual(outcome, .failed(.providerUnavailable))
    }

    @MainActor
    func testStep3ReviewFinding7BrowseSortingConsultsSignedMappingsForVirtualPrintRuns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3Rev7-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let v1 = try Self.buildStep3V2ManifestAndBodies(
            build: ISO8601DateFormatter().string(from: now),
            capture: now,
            groupPayloads: [
                (category: 3, group: 604,
                 products: [["productId": 42382, "categoryId": 3, "groupId": 604, "name": "Charizard", "extendedData": []]],
                 prices: [["productId": 42382, "subTypeName": "1st Edition Holofoil", "marketPrice": 4200.0]]),
                (category: 3, group: 1663,
                 products: [["productId": 106999, "categoryId": 3, "groupId": 1663, "name": "Charizard Shadowless", "extendedData": []]],
                 prices: [["productId": 106999, "subTypeName": "Holofoil", "marketPrice": 950.0]]),
                (category: 3, group: 24325,
                 products: [
                    ["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Heracross", "extendedData": []],
                    ["productId": 610002, "categoryId": 3, "groupId": 24325, "name": "Heracross Corrected", "extendedData": []],
                 ],
                 prices: [
                    ["productId": 610001, "subTypeName": "Normal", "marketPrice": 2.0],
                    ["productId": 610002, "subTypeName": "Normal", "marketPrice": 45.0],
                 ]),
            ]
        )
        let server = TCGCSVTestServer(routes: v1.v1Routes, now: now)
        server.captureDate = now
        TCGCSVTestURLProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let productSource = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
            session: session, cacheDirectory: root.appendingPathComponent("prices"),
            now: { server.now }, spacing: 0
        )
        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            rolloutMode: .bundledValidationOnly
        )
        try await coordinator.installMarketMappingsForTesting([
            PokemonCatalogMarketMapping(providerCardID: "base1-4", variantID: "holo", printRun: "firstEdition",
                tcgplayerGroupID: 604, tcgplayerProductID: 42382, lane: "1st Edition Holofoil"),
            PokemonCatalogMarketMapping(providerCardID: "base1-4", variantID: "holo", printRun: "shadowless",
                tcgplayerGroupID: 1663, tcgplayerProductID: 106999, lane: "Holofoil"),
            PokemonCatalogMarketMapping(providerCardID: "me06-001", variantID: "normal",
                tcgplayerGroupID: 24325, tcgplayerProductID: 610001, lane: "Normal"),
        ], revision: 1)

        let browseCache = CatalogCacheStore(root: root.appendingPathComponent("browse"))
        let browse = BrowseCatalog(
            cache: browseCache,
            pokemonTransport: UnavailablePokemonTransport(),
            pokemonPriceSource: Step3SortBulkSource(),
            pokemonProductPriceSource: productSource,
            catalogCoordinator: coordinator,
            now: { now }
        )
        let firstEd = CatalogCardSummary(
            game: .pokemon, providerID: "base1-4",
            setID: CatalogSetID(game: .pokemon, providerID: "base1", pokemonPrintRun: .firstEdition),
            setName: "Base Set", setCode: "BS", name: "Charizard",
            collectorNumber: "4", thumbnailURL: nil, imageURL: nil,
            masterSetVariant: .holo
        )
        let shadowless = CatalogCardSummary(
            game: .pokemon, providerID: "base1-4",
            setID: CatalogSetID(game: .pokemon, providerID: "base1", pokemonPrintRun: .shadowless),
            setName: "Base Set", setCode: "BS", name: "Charizard",
            collectorNumber: "4", thumbnailURL: nil, imageURL: nil,
            masterSetVariant: .holo
        )
        await browseCache.storeSortPrices([firstEd.id: .init(price: 1, checkedAt: now, source: .tcgCSV)],
            for: firstEd.setID.id)
        let aggregate = CatalogCardSummary(
            game: .pokemon, providerID: "me06-001",
            setID: CatalogSetID(game: .pokemon, providerID: "me06"),
            setName: "Delta Reign", setCode: "DLR", name: "Heracross",
            collectorNumber: "001", thumbnailURL: nil, imageURL: nil
        )
        var prices: [String: Double] = [:]
        for await batch in browse.sortPrices(for: [firstEd, shadowless, aggregate]) {
            prices = batch
        }
        XCTAssertEqual(prices[firstEd.id], 4200.0)
        XCTAssertEqual(prices[shadowless.id], 950.0)
        XCTAssertEqual(prices[aggregate.id], 30.0, "The unsigned Reverse slot can outrank the signed Normal")

        try await coordinator.installMarketMappingsForTesting([
            PokemonCatalogMarketMapping(providerCardID: "me06-001", variantID: "normal",
                tcgplayerGroupID: 24325, tcgplayerProductID: 610002, lane: "Normal"),
        ], revision: 2)
        for await batch in browse.sortPrices(for: [aggregate]) {
            XCTAssertNotEqual(batch[aggregate.id], 30.0, "An earlier mapping's sort result must not be shown")
            prices = batch
        }
        XCTAssertEqual(prices[aggregate.id], 45.0)
    }

    @MainActor
    func testStep3ReviewFinding8V1RefetchesWhenProductOrLaneWasAddedUnderSameMarker() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3Rev8-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let build = ISO8601DateFormatter().string(from: now)
        let initial = try Self.buildStep3V2ManifestAndBodies(
            build: build, capture: now,
            groupPayloads: [(category: 3, group: 24325,
                products: [["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Card 1", "extendedData": []]],
                prices: [["productId": 610001, "subTypeName": "Normal", "marketPrice": 10.0]])]
        )
        let server = TCGCSVTestServer(routes: initial.v1Routes, now: now)
        server.captureDate = now
        TCGCSVTestURLProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let source = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
            session: session, cacheDirectory: root.appendingPathComponent("prices"),
            now: { server.now }, spacing: 0
        )
        let first = try await source.quoteReviewedProduct(category: 3, group: 24325, productID: 610001, lane: "Normal", minimumFetchedAt: nil)
        XCTAssertEqual(first.usablePrice?.unitMarketPriceUSD, 10.0)

        // Publisher expands group 24325 to include Reverse Holofoil under the SAME last-updated.txt marker.
        let expanded = try Self.buildStep3V2ManifestAndBodies(
            build: build, capture: now,
            groupPayloads: [(category: 3, group: 24325,
                products: [["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Card 1", "extendedData": []]],
                prices: [
                    ["productId": 610001, "subTypeName": "Normal", "marketPrice": 10.0],
                    ["productId": 610001, "subTypeName": "Reverse Holofoil", "marketPrice": 14.25],
                ])]
        )
        for (path, body) in expanded.v1Routes {
            server.setRawRoute(path, body)
        }
        let newlyPublishedLane = try await source.quoteReviewedProduct(
            category: 3, group: 24325, productID: 610001, lane: "Reverse Holofoil", minimumFetchedAt: nil
        )
        XCTAssertEqual(newlyPublishedLane.usablePrice?.unitMarketPriceUSD, 14.25)

        let requestsBeforeMisses = server.requests.count
        for lane in ["Holofoil", "Unlimited", "Holofoil"] {
            do {
                _ = try await source.quoteReviewedProduct(
                    category: 3, group: 24325, productID: 610001, lane: lane, minimumFetchedAt: nil
                )
                XCTFail("Expected a missing lane")
            } catch PriceQuoteError.providerUnavailable {}
        }
        XCTAssertEqual(server.requests.count, requestsBeforeMisses, "The same group was already refetched")
    }

    @MainActor
    func testStep3ReviewFinding9LegacyRevalidationFailureMarksRetainedQuoteOnOutage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Step3Rev9-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        let routes = try server().routes
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 7 * 3600)
        let server = TCGCSVTestServer(routes: routes, now: now)
        server.captureDate = now
        TCGCSVTestURLProtocol.server = server
        let service = makeService(server: server, root: root.appendingPathComponent("prices"))
        _ = try await service.snapshot(setID: "30th-c")

        // Advance past 6h refresh threshold (still < 24h) and fail revalidation while awaitsRevalidation == true.
        server.advance(7 * 3600)
        server.fail = true
        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            rolloutMode: .bundledValidationOnly
        )
        let adapter = PokemonPriceAdapter(tcgCSVSource: service, catalogCoordinator: coordinator)
        let liveTCGdex = NormalizedPrice(unitMarketPriceUSD: 8.5, currencyCode: "USD", source: .tcgplayer,
                                         sourceVariantID: "holofoil", sourceUpdatedAt: server.now, fetchedAt: server.now)
        let identity = GamePriceIdentity(game: .pokemon, printingID: "30th-c-014", setID: "30th-c",
                                         displaySetCode: "30C", cardNumber: "014", language: "en")
        let result = try await adapter.refresh(.init(
            identity: identity, variant: .holo, pokemonPrintRun: nil,
            catalogRefreshOverride: { .price(liveTCGdex) }
        ))
        XCTAssertEqual(result.usablePrice?.source, .tcgplayer)
        XCTAssertEqual(result.usablePrice?.unitMarketPriceUSD, 8.5)
    }

    @MainActor
    func testReview2Fix1LegacySnapshotQuoteStampsCatalogIdentityAndPassesAuthority() throws {
        let pricedEntry = try XCTUnwrap(PokemonTCGCSVMapping.byCardID["30th-c-005"])
        let unpricedEntry = try XCTUnwrap(PokemonTCGCSVMapping.byCardID["30th-c-014"])
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let snapshot = PokemonTCGCSVSnapshot(
            schemaVersion: 1,
            setID: "30th-c",
            feedBuild: "2026-09-29",
            fetchedAt: now,
            validatedAt: now,
            valuesByCardID: [:],
            valuesByProductLane: [
                PokemonTCGCSVSnapshot.productLaneKey(productID: pricedEntry.productID, lane: pricedEntry.lane): 42.5,
            ]
        )
        let pricedLookup = try XCTUnwrap(snapshot.quote(for: pricedEntry, variant: .holo, printRun: nil, now: now))
        let unpricedLookup = try XCTUnwrap(snapshot.quote(for: unpricedEntry, variant: .holo, printRun: nil, now: now))

        let expectedPricedID = PokemonResolvedMarketMapping.legacySet(pricedEntry).catalogIdentity
        let expectedUnpricedID = PokemonResolvedMarketMapping.legacySet(unpricedEntry).catalogIdentity
        XCTAssertEqual(pricedLookup.catalogIdentity, expectedPricedID)
        XCTAssertEqual(unpricedLookup, .unavailable(.tcgCSV))
        XCTAssertEqual(unpricedLookup.catalogIdentity, expectedUnpricedID)

        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let authority = PokemonPriceAdapter.priceAuthority(signedMappings: .empty)
        CollectionStore.installPriceAuthority(authority, for: .pokemon, in: container)

        let pricedKey = PriceRecord.key(game: .pokemon, printingID: pricedEntry.cardID, variantID: PhysicalVariant.holo.id)
        let unpricedKey = PriceRecord.key(game: .pokemon, printingID: unpricedEntry.cardID, variantID: PhysicalVariant.holo.id)
        XCTAssertTrue(CollectionStore.acceptsCatalogLookup(pricedLookup, game: .pokemon, key: pricedKey, in: container))
        XCTAssertTrue(CollectionStore.acceptsCatalogLookup(unpricedLookup, game: .pokemon, key: unpricedKey, in: container))
        XCTAssertTrue(PriceStore(context: container.mainContext).store(
            unpricedLookup, game: .pokemon, printingID: unpricedEntry.cardID,
            variantID: PhysicalVariant.holo.id, at: now, refreshCheckedAt: now
        ))
    }

    @MainActor
    func testReview2Fix2CoordinatorBindPriceAuthorityDoesNotBlockDuringSnapshotDownload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Rev2Bind-\(UUID().uuidString)")
        defer { if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) } }

        let keyID = "rev2-bind-key"
        let privateKey = Curve25519.Signing.PrivateKey()
        let pinnedKey = TradingCardScanner.PokemonCatalogSignatureVerifier.PinnedKey(id: keyID, publicKey: privateKey.publicKey)

        let cards: [PokemonCatalogProviderCard] = [
            .init(id: "me06-001", localID: "001", name: "Heracross", setID: "me06",
                  variants: .init(firstEdition: false, holo: false, normal: true, reverse: true))
        ]
        let providerSet = PokemonCatalogProviderSet(
            id: "me06",
            name: "Delta Reign",
            cards: [.init(id: "me06-001", localID: "001", name: "Heracross")],
            cardCount: .init(total: 1, official: 103)
        )
        let fingerprint = try XCTUnwrap(PokemonCatalogProviderFingerprint.v1(
            providerSet: providerSet,
            cardDetails: Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        ))
        let inputs = ["me06": PokemonCatalogChecklistInput(providerSet: providerSet, cards: cards)]
        let mapping = PokemonCatalogMarketMapping(
            providerCardID: "me06-001",
            variantID: "normal",
            printRun: nil,
            tcgplayerGroupID: 24325,
            tcgplayerProductID: 610001,
            lane: "Normal"
        )
        let generatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let rev10Release = PokemonCatalogCore.PokemonCatalogRelease(
            schemaVersion: PokemonCatalogCore.PokemonCatalogRelease.currentSchemaVersion,
            revision: 10,
            generatedAt: generatedAt,
            sets: [
                PokemonCatalogCore.PokemonCatalogSetDescriptor(
                    providerSetID: "me06", displayName: "Delta Reign", releaseDate: "2026-01-01",
                    releaseOrder: 99, recognitionKind: .expansion, printedCode: "DLR",
                    officialCount: 103, printedPrefix: nil, catalogLocalIDPrefix: nil,
                    localIDPadWidth: nil, scanEnabled: true, logoURL: nil, symbolURL: nil,
                    providerFingerprint: fingerprint, rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules
                ),
            ],
            checklistInputSHA256: try PokemonCatalogChecklistInput.digest(inputs),
            marketMappingsSHA256: try PokemonCatalogCore.PokemonCatalogMarketMappings.digest([mapping])
        )
        let entry = PokemonCatalogSnapshotEntry(
            providerSetID: "me06", displayName: "Delta Reign", printedCode: "DLR",
            officialCount: 103, releaseOrder: 99, providerFingerprint: fingerprint, cardCount: 1,
            resource: "sets/me06-\(fingerprint).json"
        )
        let snapshotData = try PokemonCatalogJSON.encode(PokemonCatalogCore.PokemonCatalogSnapshot(
            generatedAt: generatedAt,
            directoryFingerprint: "rev2-bind-fixture",
            entries: [entry],
            checklists: ["me06": [PokemonCatalogCardSummary(providerCardID: "me06-001", localID: "001", name: "Heracross", imageURL: nil)]],
            checklistInputs: inputs,
            marketMappings: [mapping]
        ))

        let requestStarted = Review2AsyncSignal()
        let allowResponse = Review2AsyncSignal()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Step3CatalogMockURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            Step3CatalogMockURLProtocol.asyncHandler = nil
        }
        Step3CatalogMockURLProtocol.asyncHandler = { request in
            let url = try XCTUnwrap(request.url)
            await requestStarted.signal()
            await allowResponse.wait()
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, snapshotData)
        }

        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            client: PokemonCatalogUpdateClient(session: session),
            keys: [pinnedKey],
            rolloutMode: .remoteAuthority
        )
        let envelope = try PokemonCatalogCore.PokemonCatalogSignatureVerifier.sign(
            release: rev10Release, privateKey: privateKey, keyID: keyID
        )
        let activationTask = Task { await coordinator.activateEnvelope(envelope) }
        await requestStarted.wait()

        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        // Must complete without waiting for the snapshot download to unblock.
        _ = await coordinator.bindPriceAuthority(to: container)
        await allowResponse.signal()

        guard case .activated = await activationTask.value else {
            return XCTFail("Expected deferred activation to succeed after bind")
        }
        let instrumentKey = PriceRecord.key(game: .pokemon, printingID: "me06-001", variantID: "normal")
        let liveAuthority = try XCTUnwrap(CollectionStore.currentPriceAuthority(for: .pokemon, in: container))
        XCTAssertEqual(liveAuthority.identityByPriceKey[instrumentKey],
                       PokemonResolvedMarketMapping.signed(mapping).catalogIdentity)
    }

    @MainActor
    func testReview2Fix3ActivatedGamePriceAdapterRejectsSupersededManagedUnavailable() async throws {
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let key = PriceRecord.key(game: .onePiece, printingID: "op01-001", variantID: PhysicalVariant.normal.id)
        let authority = GameCatalogPriceAuthority(
            game: .onePiece,
            managedSources: [.tcgCSV],
            identityByPriceKey: [key: "current"]
        )
        let snapshot = GameCatalogSnapshot(
            revision: 1,
            catalog: PokemonCatalogAdapter(),
            recognizer: PokemonRecognitionAdapter(profile: .bundledSeed),
            variantPolicy: PokemonVariantPolicy(),
            priceAuthority: authority
        )
        let source = Review2ActivationSourceStub(game: .onePiece, snapshot: snapshot)
        let identity = GamePriceIdentity(
            game: .onePiece, printingID: "op01-001", setID: "op01",
            displaySetCode: "OP01", cardNumber: "001", language: "en"
        )

        let superseded = ActivatedGamePriceAdapter(
            adapter: Review2FixedAdapterStub(
                game: .onePiece,
                lookup: .unavailable(.tcgCSV, catalogIdentity: "old")
            ),
            source: source,
            container: container
        )
        do {
            _ = try await superseded.refresh(.init(
                identity: identity, variant: .normal, pokemonPrintRun: nil, catalogRefreshOverride: nil
            ))
            XCTFail("Expected superseded .unavailable(.tcgCSV) to fail identity validation")
        } catch PriceQuoteError.identityMismatch {}

        let matching = ActivatedGamePriceAdapter(
            adapter: Review2FixedAdapterStub(
                game: .onePiece,
                lookup: .unavailable(.tcgCSV, catalogIdentity: "current")
            ),
            source: source,
            container: container
        )
        let validMiss = try await matching.refresh(.init(
            identity: identity, variant: .normal, pokemonPrintRun: nil, catalogRefreshOverride: nil
        ))
        XCTAssertEqual(validMiss, .unavailable(.tcgCSV))
        XCTAssertEqual(validMiss.catalogIdentity, "current")
    }

    @MainActor
    func testReview2Fix4V1CooldownDoesNotStickOnTransientDownloadFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Rev2Cooldown-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let build = ISO8601DateFormatter().string(from: now)
        let initial = try Self.buildStep3V2ManifestAndBodies(
            build: build, capture: now,
            groupPayloads: [(category: 3, group: 24325,
                products: [["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Card 1", "extendedData": []]],
                prices: [["productId": 610001, "subTypeName": "Normal", "marketPrice": 10.0]])]
        )
        let server = TCGCSVTestServer(routes: initial.v1Routes, now: now)
        server.captureDate = now
        TCGCSVTestURLProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let source = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
            session: session, cacheDirectory: root.appendingPathComponent("prices"),
            now: { server.now }, spacing: 0
        )
        _ = try await source.quoteReviewedProduct(category: 3, group: 24325, productID: 610001, lane: "Normal", minimumFetchedAt: nil)

        // Expand the group under the same v1 build marker, but inject a transient URLError on the forced download.
        let expanded = try Self.buildStep3V2ManifestAndBodies(
            build: build, capture: now,
            groupPayloads: [(category: 3, group: 24325,
                products: [["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Card 1", "extendedData": []]],
                prices: [
                    ["productId": 610001, "subTypeName": "Normal", "marketPrice": 10.0],
                    ["productId": 610001, "subTypeName": "Reverse Holofoil", "marketPrice": 14.25],
                ])]
        )
        for (path, body) in expanded.v1Routes { server.setRawRoute(path, body) }
        server.queueTransportError(URLError(.timedOut))

        do {
            _ = try await source.quoteReviewedProduct(
                category: 3, group: 24325, productID: 610001, lane: "Reverse Holofoil", minimumFetchedAt: nil
            )
            XCTFail("Expected injected transient URLError")
        } catch is URLError {}

        // Immediate retry (within 15m) must refetch instead of being suppressed by cooldown.
        let recovered = try await source.quoteReviewedProduct(
            category: 3, group: 24325, productID: 610001, lane: "Reverse Holofoil", minimumFetchedAt: nil
        )
        XCTAssertEqual(recovered.usablePrice?.unitMarketPriceUSD, 14.25)
    }

    @MainActor
    func testReview2Fix6BrowseSortMappedPrintingOfflineDiscoveryRemainsUnresolved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Rev2Browse-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let v1 = try Self.buildStep3V2ManifestAndBodies(
            build: ISO8601DateFormatter().string(from: now),
            capture: now,
            groupPayloads: [(category: 3, group: 24325,
                products: [["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Heracross", "extendedData": []]],
                prices: [["productId": 610001, "subTypeName": "Normal", "marketPrice": NSNull()]])]
        )
        let server = TCGCSVTestServer(routes: v1.v1Routes, now: now)
        server.captureDate = now
        TCGCSVTestURLProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let productSource = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
            session: session, cacheDirectory: root.appendingPathComponent("prices"),
            now: { server.now }, spacing: 0
        )
        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            rolloutMode: .bundledValidationOnly
        )
        try await coordinator.installMarketMappingsForTesting([
            PokemonCatalogMarketMapping(providerCardID: "me06-001", variantID: "normal",
                tcgplayerGroupID: 24325, tcgplayerProductID: 610001, lane: "Normal"),
        ], revision: 1)

        let browse = BrowseCatalog(
            cache: CatalogCacheStore(root: root.appendingPathComponent("browse")),
            pokemonTransport: UnavailablePokemonTransport(),
            pokemonProductPriceSource: productSource,
            catalogCoordinator: coordinator,
            now: { now }
        )
        let summary = CatalogCardSummary(
            game: .pokemon, providerID: "me06-001",
            setID: CatalogSetID(game: .pokemon, providerID: "me06"),
            setName: "Delta Reign", setCode: "DLR", name: "Heracross",
            collectorNumber: "001", thumbnailURL: nil, imageURL: nil
        )
        var lastUpdate: CatalogPriceUpdate?
        for await update in browse.sortPriceUpdates(for: [summary]) {
            lastUpdate = update
        }
        let update = try XCTUnwrap(lastUpdate)
        XCTAssertTrue(update.unresolvedIDs.contains(summary.id),
                      "Signed miss with offline ordinary-finish discovery must stay unresolved")
    }

    @MainActor
    func testReview3Fix1AuthorityRejectedQuoteDoesNotFlagPersistenceFailedInRefresh() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Rev3AuthReject-\(UUID().uuidString)")
        defer {
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
            TCGCSVTestURLProtocol.server = nil
        }

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let v1 = try Self.buildStep3V2ManifestAndBodies(
            build: ISO8601DateFormatter().string(from: now),
            capture: now,
            groupPayloads: [(category: 3, group: 24325,
                products: [["productId": 610001, "categoryId": 3, "groupId": 24325, "name": "Heracross", "extendedData": []]],
                prices: [["productId": 610001, "subTypeName": "Normal", "marketPrice": 12.0]])]
        )
        let server = TCGCSVTestServer(routes: v1.v1Routes, now: now)
        server.captureDate = now
        TCGCSVTestURLProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        let productSource = TCGCSVProductPriceSource(
            baseURL: URL(string: "https://catalog.scan-stash.com/market-prices/v1")!,
            session: session, cacheDirectory: root.appendingPathComponent("prices"),
            now: { server.now }, spacing: 0
        )

        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let context = container.mainContext
        let row = CollectedCard(
            collectionKey: "me06-001#normal", game: .pokemon, providerID: "me06-001",
            name: "Heracross", setName: "Delta Reign", setCode: "DLR", cardNumber: "001",
            rarity: nil, imageURL: "https://img.example/1.jpg", thumbnailURL: "https://img.example/1t.jpg",
            variant: .normal, variantResolution: .userConfirmed
        )
        row.tcgplayerURL = "https://www.tcgplayer.com/product/610002"
        row.tcgplayerProductID = "610002"
        context.insert(row)
        try context.save()

        let rev1Mapping = PokemonCatalogMarketMapping(
            providerCardID: "me06-001", variantID: "normal",
            tcgplayerGroupID: 24325, tcgplayerProductID: 610001, lane: "Normal"
        )
        let rev2Mapping = PokemonCatalogMarketMapping(
            providerCardID: "me06-001", variantID: "normal",
            tcgplayerGroupID: 24325, tcgplayerProductID: 610002, lane: "Normal"
        )
        let coordinator = PokemonCatalogCoordinator(
            store: .init(root: root.appendingPathComponent("releases")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists"), bundle: nil),
            rolloutMode: .bundledValidationOnly
        )
        // Simulate mid-refresh race: container authority already moved to rev2 while coordinator snapshot still holds rev1.
        try await coordinator.installMarketMappingsForTesting([rev1Mapping], revision: 1)
        CollectionStore.installPriceAuthority(
            PokemonPriceAdapter.priceAuthority(signedMappings: .init(revision: 2, digest: nil, entries: [rev2Mapping])),
            for: .pokemon,
            in: container
        )

        let worker = PriceRefreshModelActor(modelContainer: container)
        await worker.setProductPriceSourceForTesting(productSource, catalogCoordinator: coordinator)

        let result = await worker.run(PriceRefreshRequest(
            usesPriceFallback: false, includeImported: true, forceUnsupportedRetry: true,
            sortOldestFirst: false, maximumTargetCount: nil, markRecentlyCheckedIfEmpty: false, intent: .manual
        ), progress: { _ in }, shouldContinue: nil)
        guard case let .completed(report) = result else { return XCTFail("Expected completed") }
        XCTAssertFalse(report.persistenceFailed, "Authority-rejected quote must not show save failure banner")
        XCTAssertEqual(report.priced, 0)
        XCTAssertNil(PriceStore(context: ModelContext(container)).record(forKey: row.priceKey))
    }

    func testReview3Fix2PokemonTCGCSVMappingEntryMatchesVariantAndPrintRunSafely() {
        let first = PokemonTCGCSVMapping.entries.first!
        XCTAssertNotNil(PokemonTCGCSVMapping.byCardID[first.cardID])
        XCTAssertEqual(
            PokemonTCGCSVMapping.entry(cardID: first.cardID, variant: PhysicalVariant.resolving(first.variantID!),
                                       printRun: first.acceptedPrintRuns.first ?? nil),
            first
        )
        XCTAssertNil(PokemonTCGCSVMapping.entry(cardID: first.cardID, variant: .reverse, printRun: .firstEdition))
    }

    @MainActor
    func testReview3Fix5PreMigrationWithdrawnRecordAcceptsSameDayReplacement() throws {
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let context = container.mainContext
        let morning = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 3600)
        let invalidatedAt = morning.addingTimeInterval(1800)
        let checkedAt = invalidatedAt.addingTimeInterval(60)
        let mapping = PokemonCatalogMarketMapping(
            providerCardID: "me06-001", variantID: "normal",
            tcgplayerGroupID: 24325, tcgplayerProductID: 610002, lane: "Normal"
        )
        CollectionStore.installPriceAuthority(
            PokemonPriceAdapter.priceAuthority(signedMappings: .init(revision: 2, digest: nil, entries: [mapping])),
            for: .pokemon,
            in: container
        )

        // Legacy PriceRecord & ReferenceQuote with nil catalogPriceIdentity and invalidatedAt after morning mirror capture.
        let record = PriceRecord(key: "pokemon:me06-001:normal", game: .pokemon, printingID: "me06-001", variantID: "normal")
        record.unitMarketPriceUSD = 10.0
        record.currencyCode = "USD"
        record.sourceRaw = PriceSource.tcgCSV.rawValue
        record.fetchedAt = morning
        record.invalidatedAt = invalidatedAt
        context.insert(record)

        let quote = ReferenceQuote(key: "pokemon:me06-001:normal", game: .pokemon, printingID: "me06-001", variantID: "normal")
        quote.amount = 10.0
        quote.currencyCode = "USD"
        quote.sourceRaw = PriceSource.tcgCSV.rawValue
        quote.retrievedAt = morning
        quote.invalidatedAt = invalidatedAt
        context.insert(quote)
        try context.save()

        let replacement = NormalizedPrice(
            unitMarketPriceUSD: 28.0, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "tcgplayer:610002:Normal", sourceUpdatedAt: nil,
            fetchedAt: morning, catalogIdentity: PokemonResolvedMarketMapping.signed(mapping).catalogIdentity
        )
        XCTAssertTrue(PriceStore(context: context).store(
            .price(replacement), game: .pokemon, printingID: "me06-001",
            variantID: "normal", at: checkedAt, refreshCheckedAt: checkedAt
        ))
        XCTAssertEqual(record.effectiveUnitMarketPriceUSD, 28.0)

        quote.apply(.price(replacement), at: checkedAt)
        XCTAssertEqual(quote.effectiveAmount, 28.0)
    }

    func testReview3Fix6StaleTCGdexDoesNotOverrideVerifiedUnavailableOrNewerRetainedMirror() {
        let now = Date()
        let oldTCGdex = NormalizedPrice(
            unitMarketPriceUSD: 15.0, currencyCode: "USD", source: .tcgplayer,
            sourceVariantID: "normal", sourceUpdatedAt: now.addingTimeInterval(-36 * 3600),
            fetchedAt: now.addingTimeInterval(-36 * 3600)
        )
        let freshTCGdex = NormalizedPrice(
            unitMarketPriceUSD: 16.0, currencyCode: "USD", source: .tcgplayer,
            sourceVariantID: "normal", sourceUpdatedAt: now.addingTimeInterval(-1 * 3600),
            fetchedAt: now.addingTimeInterval(-1 * 3600)
        )
        let miss = PriceLookup.unavailable(.tcgCSV, catalogIdentity: "id")
        if case let .resolved(lookup) = PokemonLivePriceSelection.select(
            mirror: .verifiedUnavailable(miss), tcgdex: .success(.price(oldTCGdex)), now: now
        ) {
            XCTAssertEqual(lookup, miss)
        } else {
            XCTFail("Stale TCGdex must not override verified mirror miss")
        }
        if case let .resolved(.price(price)) = PokemonLivePriceSelection.select(
            mirror: .verifiedUnavailable(miss), tcgdex: .success(.price(freshTCGdex)), now: now
        ) {
            XCTAssertEqual(price.unitMarketPriceUSD, 16.0)
        } else {
            XCTFail("Fresh TCGdex should override verified mirror miss")
        }

        let newerRetained = NormalizedPrice(
            unitMarketPriceUSD: 20.0, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "tcgplayer:1:Normal", sourceUpdatedAt: nil,
            fetchedAt: now.addingTimeInterval(-26 * 3600), retainedAfterRefreshFailure: true
        )
        if case .failed = PokemonLivePriceSelection.select(
            mirror: .retainedAfterFailure(newerRetained), tcgdex: .success(.price(oldTCGdex)), now: now
        ) {} else {
            XCTFail("Older stale TCGdex must not override newer retained mirror")
        }
        if case let .resolved(.price(selected)) = PokemonLivePriceSelection.select(
            mirror: .retainedAfterFailure(newerRetained), tcgdex: .success(.price(freshTCGdex)), now: now
        ) {
            XCTAssertEqual(selected.unitMarketPriceUSD, 16.0)
        } else {
            XCTFail("Fresh TCGdex should resolve over retained mirror")
        }
    }
}

private final class Step3TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ initial: Date) { self.current = initial }
    var date: Date { lock.withLock { current } }
    func set(_ next: Date) { lock.withLock { current = next } }
}

private actor Step3AttemptCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private final class Step3BrowseTransport: PokemonBrowseTransport, @unchecked Sendable {
    let set: TCGdexSetCatalog
    let card: TCGdexCard
    init(set: TCGdexSetCatalog, card: TCGdexCard) {
        self.set = set
        self.card = card
    }
    func fetchSetDirectory() async throws -> [TCGdexBrowseSet] { [] }
    func fetchSet(id: String) async throws -> TCGdexSetCatalog { set }
    func fetchCard(id: String) async throws -> TCGdexCard { card }
    func fetchCard(id: String, ignoringCache: Bool) async throws -> TCGdexCard { card }
}

private final class Step3CatalogMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var asyncHandler: (@Sendable (URLRequest) async throws -> (HTTPURLResponse, Data))?
    private var asyncTask: Task<Void, Never>?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if let asyncHandler = Self.asyncHandler {
            let request = self.request
            asyncTask = Task {
                do {
                    let (response, data) = try await asyncHandler(request)
                    guard !Task.isCancelled else { return }
                    self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    self.client?.urlProtocol(self, didLoad: data)
                    self.client?.urlProtocolDidFinishLoading(self)
                } catch {
                    guard !Task.isCancelled else { return }
                    self.client?.urlProtocol(self, didFailWithError: error)
                }
            }
            return
        }
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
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
    override func stopLoading() {
        asyncTask?.cancel()
    }
}

private actor Review2AsyncSignal {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func signal() {
        signaled = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
    func wait() async {
        guard !signaled else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

private actor Review2ActivationSourceStub: GameCatalogActivationSource {
    nonisolated let game: CardGame
    private let snapshot: GameCatalogSnapshot?
    init(game: CardGame, snapshot: GameCatalogSnapshot?) {
        self.game = game
        self.snapshot = snapshot
    }
    func currentSnapshot() async -> GameCatalogSnapshot? { snapshot }
    func activationSnapshots() async -> AsyncStream<GameCatalogSnapshot> {
        AsyncStream { $0.finish() }
    }
}

private struct Review2FixedAdapterStub: GamePriceAdapter {
    let game: CardGame
    let lookup: PriceLookup
    var allowsProviderFallback: Bool { false }
    var supportsStoredPrintingRefresh: Bool { true }
    func refresh(_ request: GamePriceRequest) async throws -> PriceLookup { lookup }
}

private struct Step3SortBulkSource: PokemonBulkPriceSource {
    func fetchBulkPrices(tcgdexSetID: String, secondarySetID: String) async throws -> PokemonBulkPriceMap {
        .init(valuesByCardID: ["me06-001": ["normal": 100, "reverseHolofoil": 30]])
    }
}

private final class TCGCSVTestServer: @unchecked Sendable {
    private let lock = NSLock()
    private var routeData: [String: Data]
    private var clock: Date
    private var capturedAt: Date?
    private var recorded: [URLRequest] = []
    private var shouldFail = false
    private var queuedTransportError: Error?
    private var requestDelay: TimeInterval = 0
    private var nextResponseAdvance: TimeInterval = 0
    init(routes: [String: Data], now: Date) { routeData = routes; clock = now }
    var routes: [String: Data] { lock.withLock { routeData } }
    var now: Date { lock.withLock { clock } }
    var captureDate: Date? {
        get { lock.withLock { capturedAt } }
        set { lock.withLock { capturedAt = newValue } }
    }
    var requests: [URLRequest] { lock.withLock { recorded } }
    var fail: Bool {
        get { lock.withLock { shouldFail } }
        set { lock.withLock { shouldFail = newValue } }
    }
    var delay: TimeInterval {
        get { lock.withLock { requestDelay } }
        set { lock.withLock { requestDelay = newValue } }
    }
    func queueTransportError(_ error: Error) { lock.withLock { queuedTransportError = error } }
    func consumeTransportError() -> Error? {
        lock.withLock {
            let err = queuedTransportError
            queuedTransportError = nil
            return err
        }
    }
    func advance(_ seconds: TimeInterval) { lock.withLock { clock.addTimeInterval(seconds) } }
    func advanceOnNextResponse(_ seconds: TimeInterval) {
        lock.withLock { nextResponseAdvance = seconds }
    }
    func publish(build: String) {
        lock.withLock { routeData["/last-updated.txt"] = Data(build.utf8) }
    }
    func setRawRoute(_ path: String, _ body: Data?) {
        lock.withLock { routeData[path] = body }
    }
    func setPrice(productID: Int, groupID: Int, amount: Double) throws {
        try lock.withLock {
            let path = "/tcgplayer/3/\(groupID)/prices"
            var document = try JSONSerialization.jsonObject(with: routeData[path]!) as! [String: Any]
            var rows = document["results"] as! [[String: Any]]
            let index = try XCTUnwrap(rows.firstIndex { $0["productId"] as? Int == productID })
            rows[index]["marketPrice"] = amount
            document["results"] = rows
            routeData[path] = try JSONSerialization.data(withJSONObject: document)
        }
    }
    func response(_ request: URLRequest) -> (Int, Data, [String: String]) {
        lock.withLock {
            recorded.append(request)
            clock.addTimeInterval(nextResponseAdvance)
            nextResponseAdvance = 0
            let build = routeData["/last-updated.txt"].flatMap { String(data: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if shouldFail { return (503, Data(), [:]) }
            if let path = request.url?.path, path.hasPrefix("/market-prices/") {
                if path.hasPrefix("/market-prices/v2/") {
                    guard let body = routeData[path] else { return (404, Data(), [:]) }
                    if path.hasSuffix("/latest.json") {
                        let etag = "\"\(TCGCSVPriceManifest.sha256(body))\""
                        if request.value(forHTTPHeaderField: "If-None-Match") == etag { return (304, Data(), ["ETag": etag]) }
                        return (200, body, ["ETag": etag])
                    }
                    return (200, body, [:])
                }
                // Legacy production-shaped paths, for bootstrap tests.
                let legacy = String(path.dropFirst("/market-prices/v1".count))
                guard let body = routeData[legacy] else { return (404, Data(), [:]) }
                if legacy == "/last-updated.txt" { return (200, body, [:]) }
                return (200, MarketMirrorFixture.stamped(body, capturedAt: capturedAt ?? clock, build: build), [:])
            }
            let body = routeData[request.url!.path] ?? Data()
            if request.url?.lastPathComponent == "last-updated.txt" {
                let etag = "\"\(build)\""
                let headers = ["ETag": etag]
                if request.value(forHTTPHeaderField: "If-None-Match") == etag { return (304, Data(), headers) }
                return (200, body, headers)
            }
            return (200, MarketMirrorFixture.stamped(body, capturedAt: capturedAt ?? clock, build: build), [:])
        }
    }
}

private final class TCGCSVTestURLProtocol: URLProtocol, @unchecked Sendable {
    static var server: TCGCSVTestServer?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let server = Self.server else { return client!.urlProtocol(self, didFailWithError: URLError(.badServerResponse)) }
        if let err = server.consumeTransportError() {
            client?.urlProtocol(self, didFailWithError: err)
            return
        }
        let (status, data, headers) = server.response(request)
        if server.delay > 0 { Thread.sleep(forTimeInterval: server.delay) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                                                            httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
private struct Step3FixedRefreshProvider: PriceCheckRefreshProvider {
    let outcome: PriceCheckRefreshOutcome
    func refresh(
        card: IdentifiedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?
    ) async -> PriceCheckRefreshOutcome {
        outcome
    }
}
