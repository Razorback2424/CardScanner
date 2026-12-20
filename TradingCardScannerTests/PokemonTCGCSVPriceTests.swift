import CryptoKit
import Foundation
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
            // Search returns the card's finish slots, as the set screen does;
            // each slot links its own product and together they cover both.
            XCTAssertEqual(Set(search.items.map(\.providerID)), ["mep-117"])
            var paths: [String] = []
            for summary in search.items {
                XCTAssertNotNil(summary.masterSetVariant)
                let details = try await browse.details(for: summary)
                paths += TCGplayerLinkBuilder.destinations(for: details.card, summary: summary).map(\.url.path)
            }
            XCTAssertEqual(Set(paths), ["/product/731799", "/product/732872"])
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
        let pinned = PokemonCatalogSignatureVerifier.PinnedKey(id: "m26-test", publicKey: key.publicKey)
        let releaseRoot = root.appendingPathComponent("releases")
        let coordinator = PokemonCatalogCoordinator(store: .init(root: releaseRoot),
            checklistStore: store, keys: [pinned], rolloutMode: .remoteAuthority)
        let mega = try XCTUnwrap(PokemonCatalogRegistry.bundledSeed.expansion(forPrintedCode: "MEG"))
        let envelope = try PokemonCatalogSignatureVerifier.sign(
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
                if entry.setID == "mee" {
                    XCTAssertEqual(entry.variant, PokemonBattleDeckFinishCatalog.reverse, entry.cardID)
                    XCTAssertEqual(entry.printing, .holo)
                    XCTAssertEqual(PokemonBattleDeckFinishCatalog.entry(cardID: entry.cardID,
                        variantID: PokemonBattleDeckFinishCatalog.holo.id)?.productID, entry.productID)
                }
            }
        }
        for entry in entries where [546428, 685652, 729923, 729924].contains(entry.productID) {
            let page = try await catalog.searchCards(named: entry.name, game: .pokemon,
                setIDs: [.init(game: .pokemon, providerID: entry.setID)], cursor: nil)
            let summary = try XCTUnwrap(page.items.first {
                $0.providerID == entry.cardID && $0.masterSetVariant == entry.variant
            }, entry.cardID)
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
                XCTAssertEqual(result.quote(cardID: "30th-c-014", variant: .holo, printRun: nil,
                    now: date.addingTimeInterval(30 * 3_600)), .unavailable(.tcgCSV))
                XCTAssertNil(result.quote(cardID: "30th-c-014", variant: .holo, printRun: nil,
                    now: date.addingTimeInterval(37 * 3_600)), "An old absence cannot disprove a quote")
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

    func testMarkerServerOutageIsAskedOnceThenBacksOffUntilAForcedCheckOrTheWindowEnds() async throws {
        // R3: a stale marker during an outage used to be re-requested for every
        // set; ordinary requests now reuse the failure for the backoff window.
        let build = "2026-09-29T20:05:57+0000"
        let server = TCGCSVTestServer(routes: ["/last-updated.txt": Data(build.utf8)], now: date)
        TCGCSVTestURLProtocol.server = server
        defer { TCGCSVTestURLProtocol.server = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let marker = TCGCSVMirrorBuildMarker(baseURL: URL(string: "https://pricing.example")!, session: session,
                                             now: { server.now })
        _ = try await marker.currentPublication()
        server.advance(TCGCSVPriceMirror.refreshAfter + 1)
        server.fail = true
        let before = server.requests.count
        for _ in 0..<5 {
            do { _ = try await marker.currentPublication(); XCTFail("An outage returned a publication") }
            catch { XCTAssertEqual(error as? PriceQuoteError, .providerUnavailable) }
        }
        XCTAssertEqual(server.requests.count - before, 1, "One request per outage window, not one per set")
        _ = try? await marker.currentPublication(forceRefresh: true)
        XCTAssertEqual(server.requests.count - before, 2, "An explicit retry still checks the host")
        server.advance(121)
        _ = try? await marker.currentPublication()
        XCTAssertEqual(server.requests.count - before, 3, "The 503 window without Retry-After is two minutes")
        server.fail = false
        server.advance(121)
        let recovered = try await marker.currentPublication()
        XCTAssertEqual(recovered.sourceBuild, build)
        XCTAssertEqual(TCGCSVMirrorBuildMarker.outageBackoff(for: URLError(.notConnectedToInternet)), 30)
        XCTAssertNil(TCGCSVMirrorBuildMarker.outageBackoff(for: URLError(.cancelled)))
        XCTAssertNil(TCGCSVMirrorBuildMarker.outageBackoff(for: CancellationError()))
        XCTAssertEqual(TCGCSVMirrorBuildMarker.outageBackoff(for: PriceQuoteError.providerUnavailable), 300)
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

    /// Gate L4: a signed mapping whose group the distributed feed does not
    /// publish must not reach the network. It fails as unavailable, which the
    /// Pokémon adapter answers with its existing TCGdex fallback.
    func testV2GroupOutsideThePublishedScopeNeverReachesTheNetwork() async throws {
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
        let fixture = try v2Fixture(server: server, sourceBuild: "2026-09-29T20:05:57+0000", amount: 4,
                                    capturedAt: server.now)
        // The scoped group still prices.
        guard case .price = try await source.quote(category: 71, group: 1, productID: 1, name: "Fixture",
                                                   number: nil, lane: "Normal", minimumFetchedAt: nil) else {
            return XCTFail("The published group must price")
        }
        let before = server.requests.count
        for _ in 0..<2 {
            do {
                _ = try await source.quote(category: 3, group: 22873, productID: 477051, name: "Sprigatito",
                                           number: "013/198", lane: "Normal", minimumFetchedAt: nil)
                XCTFail("An unpublished group must not price")
            } catch PriceQuoteError.providerUnavailable {}
        }
        let after = server.requests.dropFirst(before)
        XCTAssertFalse(after.contains { $0.url?.path.contains("/tcgplayer/3/") == true })
        XCTAssertFalse(after.contains { $0.url?.path.contains("/market-prices/v1/") == true })
        XCTAssertFalse(after.contains { $0.url?.path.contains(fixture.id) == true })
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("3-22873.json").path))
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
        server.advance(30 * 3_600)
        let currentMiss = try await source.quote(category: 71, group: 1, productID: 1,
            name: "Fixture", number: nil, lane: "Foil", minimumFetchedAt: nil)
        XCTAssertEqual(currentMiss, .unavailable(.tcgCSV))
        server.advance(18 * 3_600)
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

        let retired = PriceFallbackQuoteResolver(context: container.mainContext,
            tcgCSVSource: RecordedTCGCSV(snapshot: try snapshot("30th-c")), shouldContinue: { false })
        let stale = await retired.resolve(card: .pokemon(try Self.card("30th-c-014"), setCode: "30C"),
                                         variant: .holo, pokemonPrintRun: nil)
        guard case .failed(.cancelled) = stale else { return XCTFail("Retired session returned a quote") }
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
            let epoch = Date.now.addingTimeInterval(-120)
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
                epoch: epoch, through: .now, timeZone: TimeZone(secondsFromGMT: 0)!).replay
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
        let observations = try context.fetchCount(FetchDescriptor<PriceObservation>())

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
        // Confirming the unchanged publication is a successful check today
        // (owner decision 2026-12-09), but the capture and the observation
        // log are untouched.
        XCTAssertEqual(record.fetchedAt, snapshot.fetchedAt)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(record.lastSuccessfulCheckAt), started)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(record.lastCheckedAt), started)
        XCTAssertEqual(try read.fetchCount(FetchDescriptor<PriceObservation>()), observations)
        let key = row.priceKey
        let checkedDays = try read.fetch(FetchDescriptor<PriceCheckDay>(predicate: #Predicate { $0.instrumentKey == key }))
        XCTAssertEqual(checkedDays.filter { $0.lastSuccessfulCheckAt >= started }.count, 1)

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

/// Scripted answers for a prefetch run guard: conditions and measured bytes
/// by call number (from 1). Shared by both prefetchers' tests.
final class PrefetchGuardScript: @unchecked Sendable {
    private let lock = NSLock()
    private let conditionsAt: @Sendable (Int) -> OfflinePrefetchConditions
    private let bytesAt: @Sendable (Int) -> Int
    private var conditionCount = 0
    private var byteCount = 0
    static let wifi = OfflinePrefetchConditions(isNetworkSatisfied: true, isExpensive: false,
                                                isConstrained: false, isLowPowerMode: false)

    init(conditions: @escaping @Sendable (Int) -> OfflinePrefetchConditions = { _ in PrefetchGuardScript.wifi },
         bytes: @escaping @Sendable (Int) -> Int = { _ in 0 }) {
        conditionsAt = conditions
        bytesAt = bytes
    }

    var conditionsCalls: Int { lock.withLock { conditionCount } }
    var bytesCalls: Int { lock.withLock { byteCount } }

    func nextConditions() -> OfflinePrefetchConditions {
        let call = lock.withLock { conditionCount += 1; return conditionCount }
        return conditionsAt(call)
    }

    func nextBytes() -> Int {
        let call = lock.withLock { byteCount += 1; return byteCount }
        return bytesAt(call)
    }
}

private final class TCGCSVTestServer: @unchecked Sendable {
    private let lock = NSLock()
    private var routeData: [String: Data]
    private var clock: Date
    private var capturedAt: Date?
    private var recorded: [URLRequest] = []
    private var shouldFail = false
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
    private var pendingSwaps: [(pathSuffix: String, routes: [String: Data])] = []
    /// When the first request whose path ends with `pathSuffix` arrives,
    /// sets `routes` before answering it. For a publication that changes
    /// while a download is in flight.
    func setRoutes(_ routes: [String: Data], onRequestEndingWith pathSuffix: String) {
        lock.withLock { pendingSwaps.append((pathSuffix, routes)) }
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
            if let path = request.url?.path,
               let index = pendingSwaps.firstIndex(where: { path.hasSuffix($0.pathSuffix) }) {
                for (route, body) in pendingSwaps.remove(at: index).routes { routeData[route] = body }
            }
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
        let (status, data, headers) = server.response(request)
        if server.delay > 0 { Thread.sleep(forTimeInterval: server.delay) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                                                            httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Proactive offline caching: price-feed prefetch, run only against the local
/// fixture server (never a live feed).
@MainActor
final class OfflinePriceFeedPrefetchTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_790_740_800)
    private let build = "2026-09-29T20:05:57+0000"
    private let wifi = OfflinePrefetchConditions(isNetworkSatisfied: true, isExpensive: false,
                                                 isConstrained: false, isLowPowerMode: false)
    private var root: URL!
    private var session: URLSession!
    private var server: TCGCSVTestServer!
    private var source: TCGCSVProductPriceSource!

    override func setUp() async throws {
        server = TCGCSVTestServer(routes: [:], now: date)
        TCGCSVTestURLProtocol.server = server
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TCGCSVTestURLProtocol.self]
        session = URLSession(configuration: config)
        source = TCGCSVProductPriceSource(baseURL: URL(string: "https://price-fixture.example/market-prices/v2")!,
                                          session: session, cacheDirectory: root, now: { [server] in server!.now },
                                          spacing: 0)
    }

    override func tearDown() async throws {
        TCGCSVTestURLProtocol.server = nil
        session.invalidateAndCancel()
        try? FileManager.default.removeItem(at: root)
    }

    /// Publishes groups 71/1 and 71/2, each with one priced Normal product.
    private func publish() throws {
        for (path, body) in try publication(build: build, price: 4) { server.setRawRoute(path, body) }
    }

    /// The routes of one publication of groups 71/1 and 71/2, `latest.json`
    /// included.
    private func publication(build: String, price: Double) throws -> [String: Data] {
        var bodies: [String: Data] = ["index.json": Data("{}".utf8),
                                      "last-updated.txt": Data((build + "\n").utf8),
                                      "scopes/one-piece.json": Data("{}".utf8),
                                      "scopes/yugioh.json": Data("{}".utf8)]
        for group in [1, 2] {
            let products = Data(#"{"success":true,"errors":[],"results":[{"productId":\#(group),"categoryId":71,"groupId":\#(group),"name":"Fixture","extendedData":[]}]}"#.utf8)
            let prices = Data(#"{"success":true,"errors":[],"results":[{"productId":\#(group),"subTypeName":"Normal","marketPrice":\#(price)}]}"#.utf8)
            bodies["tcgplayer/71/\(group)/products"] = MarketMirrorFixture.stamped(products, capturedAt: date, build: build)
            bodies["tcgplayer/71/\(group)/prices"] = MarketMirrorFixture.stamped(prices, capturedAt: date, build: build)
        }
        let entries: [[String: Any]] = bodies.keys.sorted().map {
            ["path": $0, "sha256": TCGCSVPriceManifest.sha256(bodies[$0]!), "byteCount": bodies[$0]!.count]
        }
        var pointer: [String: Any] = ["schemaVersion": 2, "sourceBuild": build, "files": entries]
        var canonical = try JSONSerialization.data(withJSONObject: pointer, options: [.sortedKeys, .withoutEscapingSlashes])
        canonical.append(10)
        let id = TCGCSVPriceManifest.sha256(canonical)
        pointer["build"] = id
        var raw = try JSONSerialization.data(withJSONObject: pointer, options: [.sortedKeys, .withoutEscapingSlashes])
        raw.append(10)
        var routes: [String: Data] = ["/market-prices/v2/latest.json": raw]
        for (path, body) in bodies { routes["/market-prices/v2/builds/\(id)/\(path)"] = body }
        return routes
    }

    private func run(enabled: Bool = true, conditions: OfflinePrefetchConditions? = nil,
                     usedBytes: Int = 0, shouldContinue: @escaping () -> Bool = { true }) async -> OfflinePrefetchRunSummary {
        let conditions = conditions ?? wifi
        return await OfflinePriceFeedPrefetcher.run(source: source, isEnabled: enabled, conditions: { conditions },
                                                    replaceableBytes: { usedBytes }, shouldContinue: shouldContinue,
                                                    now: { [server] in server!.now })
    }

    private var files: TCGCSVSnapshotFiles { .init(directory: root, legacyDirectory: nil, byteLimit: .max) }
    private var groupRequests: Int { server.requests.filter { $0.url?.path.contains("/tcgplayer/") == true }.count }

    func testPrefetchStoresEveryGroupAsSpeculativeAndResumesWithoutRedownloading() async throws {
        try publish()
        let first = await run()
        XCTAssertEqual(first.stopReason, .finished)
        XCTAssertEqual(first.downloadedGroups, 2)
        XCTAssertEqual(files.retention(of: "71-1.json"), .speculative)
        XCTAssertEqual(files.retention(of: "71-2.json"), .speculative)
        XCTAssertEqual(groupRequests, 4)

        let second = await run()
        XCTAssertEqual(second.stopReason, .finished)
        XCTAssertEqual(second.downloadedGroups, 0)
        XCTAssertEqual(second.currentGroups, 2)
        XCTAssertEqual(groupRequests, 4, "A finished group is not downloaded again")
    }

    func testAPriceLookupReadsAPrefetchedGroupAndProtectsIt() async throws {
        try publish()
        _ = await run()
        let requestsBefore = groupRequests
        let lookup = try await source.quote(category: 71, group: 1, productID: 1, name: "Fixture", number: nil,
                                            lane: "Normal", minimumFetchedAt: nil)
        guard case let .price(price) = lookup else { return XCTFail("Expected the prefetched price") }
        XCTAssertEqual(price.unitMarketPriceUSD, 4)
        XCTAssertEqual(price.fetchedAt, date, "The provider's capture time is kept")
        XCTAssertEqual(groupRequests, requestsBefore, "The lookup used the prefetched group")
        XCTAssertEqual(files.retention(of: "71-1.json"), .protected)
        XCTAssertEqual(files.retention(of: "71-2.json"), .speculative)
    }

    func testDisabledWrongNetworkOrNoBudgetMakesNoRequests() async throws {
        try publish()
        let disabled = await run(enabled: false)
        XCTAssertEqual(disabled.stopReason, .disabled)
        var cellular = wifi
        cellular.isExpensive = true
        let onCellular = await run(conditions: cellular)
        XCTAssertEqual(onCellular.stopReason, .conditions)
        var lowPower = wifi
        lowPower.isLowPowerMode = true
        let inLowPower = await run(conditions: lowPower)
        XCTAssertEqual(inLowPower.stopReason, .conditions)
        let full = await run(usedBytes: OfflineAvailabilityReport.ReplaceableStorage.budgetBytes)
        XCTAssertEqual(full.stopReason, .storageBudget)
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testStopsAtTheStorageAllowance() async throws {
        try publish()
        let allowance = 1
        let summary = await run(usedBytes: OfflineAvailabilityReport.ReplaceableStorage.budgetBytes
                                - OfflinePriceFeedPrefetcher.budgetMarginBytes - allowance)
        XCTAssertEqual(summary.stopReason, .storageBudget)
        XCTAssertEqual(summary.downloadedGroups, 0)
        XCTAssertEqual(groupRequests, 0)
    }

    func testChargesEachGroupForItsDownloadOverhead() async throws {
        try publish()
        let manifest = try await source.prefetchManifest()
        let groups = manifest.completeGroups
        XCTAssertEqual(groups.count, 2)
        // Room for the first group at twice its raw size, not for the second.
        let allowance = groups[0].byteCount * OfflinePriceFeedPrefetcher.overheadFactor + groups[1].byteCount
        let summary = await run(usedBytes: OfflineAvailabilityReport.ReplaceableStorage.budgetBytes
                                - OfflinePriceFeedPrefetcher.budgetMarginBytes - allowance)
        XCTAssertEqual(summary.stopReason, .storageBudget)
        XCTAssertEqual(summary.downloadedGroups, 1)
    }

    func testYieldsWhenPreemptedAndStopsOnAnOutage() async throws {
        try publish()
        var calls = 0
        let preempted = await run(shouldContinue: { calls += 1; return calls < 3 })
        XCTAssertEqual(preempted.stopReason, .preempted)
        XCTAssertEqual(preempted.downloadedGroups, 1)

        try? FileManager.default.removeItem(at: root.appendingPathComponent("71-2.json"))
        server.fail = true
        let outage = await run()
        XCTAssertEqual(outage.stopReason, .feedUnavailable)
        XCTAssertEqual(files.retention(of: "71-1.json"), .speculative, "Groups already stored are kept")
    }

    // MARK: Activation requirements

    /// Requirement 1: conditions are rechecked before every group download.
    func testStopsWhenConditionsChangeBeforeAGroupAndResumesLater() async throws {
        try publish()
        var constrained = wifi
        constrained.isConstrained = true
        var lowPower = wifi
        lowPower.isLowPowerMode = true
        var cellular = wifi
        cellular.isExpensive = true
        for (label, changed) in [("constrained", constrained), ("Low Power Mode", lowPower), ("cellular", cellular)] {
            for group in [1, 2] { try? FileManager.default.removeItem(at: root.appendingPathComponent("71-\(group).json")) }
            // Start of run, then before group 1; the check before group 2 sees the change.
            let script = PrefetchGuardScript(conditions: { $0 <= 2 ? self.wifi : changed })
            let summary = await OfflinePriceFeedPrefetcher.run(
                source: source, isEnabled: true, conditions: { script.nextConditions() },
                replaceableBytes: { 0 }, shouldContinue: { true }, now: { [server] in server!.now })
            XCTAssertEqual(summary.stopReason, .conditions, label)
            XCTAssertEqual(summary.downloadedGroups, 1, label)
            XCTAssertEqual(files.retention(of: "71-1.json"), .speculative, "\(label): the stored group is kept")
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("71-2.json").path), label)
        }
        let requestsBefore = groupRequests
        let resumed = await run()
        XCTAssertEqual(resumed.stopReason, .finished)
        XCTAssertEqual(resumed.currentGroups, 1, "Back on Wi-Fi the run resumes where it stopped")
        XCTAssertEqual(resumed.downloadedGroups, 1)
        XCTAssertEqual(groupRequests, requestsBefore + 2)
    }

    /// Requirement 1: a satisfied, inexpensive, unconstrained cellular path is
    /// still not Wi-Fi, so neither prefetcher downloads on it.
    func testCellularThatIsNotExpensiveOrConstrainedIsRefused() async throws {
        try publish()
        var cellular = wifi
        cellular.usesWiFi = false
        XCTAssertTrue(cellular.isNetworkSatisfied && !cellular.isExpensive && !cellular.isConstrained)
        XCTAssertFalse(cellular.allowsPrefetch)
        XCTAssertTrue(wifi.allowsPrefetch)
        let refused = await run(conditions: cellular)
        XCTAssertEqual(refused.stopReason, .conditions)
        XCTAssertTrue(server.requests.isEmpty)

        // Mid-run: Wi-Fi for group 1, then cellular before group 2.
        let script = PrefetchGuardScript(conditions: { [wifi] in $0 <= 2 ? wifi : cellular })
        let summary = await OfflinePriceFeedPrefetcher.run(
            source: source, isEnabled: true, conditions: { script.nextConditions() },
            replaceableBytes: { 0 }, shouldContinue: { true }, now: { [server] in server!.now })
        XCTAssertEqual(summary.stopReason, .conditions)
        XCTAssertEqual(summary.downloadedGroups, 1)

        let directory = root.appendingPathComponent("magic-\(UUID().uuidString)")
        let feed = MagicBulkPriceFeed(metadata: { throw URLError(.notConnectedToInternet) },
                                      download: { _, _ in throw URLError(.notConnectedToInternet) })
        let magic = await MagicBulkPricePrefetcher.run(directory: directory, feed: feed, isEnabled: true,
                                                       conditions: { cellular }, replaceableBytes: { 0 },
                                                       shouldContinue: { true })
        XCTAssertEqual(magic.stopReason, .conditions, "The Magic prefetcher refuses cellular before asking Scryfall")
    }

    /// Requirement 2: storage is measured again during the run, so growth
    /// from other work counts against the allowance.
    func testRemeasuresStorageDuringTheRunAndStopsBeforeTheLimit() async throws {
        try publish()
        let manifest = try await source.prefetchManifest()
        let second = manifest.completeGroups[1].byteCount * OfflinePriceFeedPrefetcher.overheadFactor
        let limit = OfflineAvailabilityReport.ReplaceableStorage.budgetBytes - OfflinePriceFeedPrefetcher.budgetMarginBytes
        // Empty at the start and before group 1; then a catalog download
        // elsewhere leaves one byte too little for group 2.
        let script = PrefetchGuardScript(bytes: { $0 <= 2 ? 0 : limit - second + 1 })
        let summary = await OfflinePriceFeedPrefetcher.run(
            source: source, isEnabled: true, conditions: { [wifi] in wifi }, replaceableBytes: { script.nextBytes() },
            remeasureInterval: .zero, shouldContinue: { true }, now: { [server] in server!.now })
        XCTAssertEqual(summary.stopReason, .storageBudget)
        XCTAssertEqual(summary.downloadedGroups, 1)
        XCTAssertEqual(script.bytesCalls, 3, "Measured at the start and before each group")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("71-2.json").path))

        // Exactly enough room is allowed: the check is not stricter than the limit.
        try? FileManager.default.removeItem(at: root.appendingPathComponent("71-2.json"))
        let fits = PrefetchGuardScript(bytes: { _ in limit - second })
        let finished = await OfflinePriceFeedPrefetcher.run(
            source: source, isEnabled: true, conditions: { [wifi] in wifi }, replaceableBytes: { fits.nextBytes() },
            remeasureInterval: .zero, shouldContinue: { true }, now: { [server] in server!.now })
        XCTAssertEqual(finished.stopReason, .finished)
        XCTAssertEqual(finished.downloadedGroups, 1)
    }

    /// Requirement 3: a group downloaded while a newer build was published
    /// is discarded, not saved.
    func testDiscardsAGroupWhenANewerBuildIsPublishedDuringItsDownload() async throws {
        try publish()
        let newer = try publication(build: "2026-09-29T21:05:57+0000", price: 5)
        server.setRoutes(newer, onRequestEndingWith: "/tcgplayer/71/1/prices")
        let summary = await run()
        XCTAssertEqual(summary.stopReason, .superseded)
        XCTAssertEqual(summary.downloadedGroups, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("71-1.json").path),
                       "The superseded group is not saved")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("71-2.json").path))

        // The next run works from the newer build.
        let next = await run()
        XCTAssertEqual(next.stopReason, .finished)
        XCTAssertEqual(next.downloadedGroups, 2)
        let lookup = try await source.quote(category: 71, group: 1, productID: 1, name: "Fixture", number: nil,
                                            lane: "Normal", minimumFetchedAt: nil)
        guard case let .price(price) = lookup else { return XCTFail("Expected the newer build's price") }
        XCTAssertEqual(price.unitMarketPriceUSD, 5)
    }

    func testSupersededStopHasItsOwnLabelAndOlderSummariesStillDecode() throws {
        XCTAssertEqual(OfflinePrefetchRunSummary(finishedAt: date, stopReason: .superseded).label,
                       "Stopped: newer prices exist")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "OfflinePrefetchSummary-\(UUID().uuidString)"))
        OfflinePrefetchRunSummary(finishedAt: date, stopReason: .superseded).save(to: defaults)
        XCTAssertEqual(OfflinePrefetchRunSummary.load(from: defaults)?.stopReason, .superseded)
    }

    func testOnlyEnabledBuildsTurnASwitchOn() {
        XCTAssertFalse(OfflinePrefetchSource.priceFeedGroups.isEnabled(in: .main),
                       "No shipped configuration enables prefetch")
        for source in OfflinePrefetchSource.allCases { XCTAssertFalse(source.isEnabled(in: .main)) }
    }
}
