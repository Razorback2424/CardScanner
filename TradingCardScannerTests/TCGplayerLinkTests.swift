import Observation
import Synchronization
import XCTest
@testable import TradingCardScanner

final class TCGplayerOutboundLinkTests: XCTestCase {
    private let trackingURL = "https://partner.tcgplayer.com/c/123/456/789"

    func testImpactEncodesTheEntireDestinationAsOneQueryValue() throws {
        let destination = try XCTUnwrap(URL(string:
            "https://www.tcgplayer.com/product/123/card?Printing=Reverse%20Holofoil&term=a+b%26c%3Dd#listings"))
        let outbound = try XCTUnwrap(TCGplayerOutboundLink(destination: destination, trackingURL: trackingURL))

        XCTAssertTrue(outbound.isAffiliate)
        XCTAssertEqual(outbound.url.absoluteString, trackingURL
            + "?u=https%3A%2F%2Fwww.tcgplayer.com%2Fproduct%2F123%2Fcard%3FPrinting%3DReverse%2520Holofoil"
            + "%26term%3Da%2Bb%2526c%253Dd%23listings")
        XCTAssertEqual(URLComponents(url: outbound.url, resolvingAgainstBaseURL: false)?.queryItems,
            [URLQueryItem(name: "u", value: destination.absoluteString)])
    }

    func testExactPrintingDestinationAndProductIdentityArePreserved() throws {
        let url = try XCTUnwrap(TCGplayerLinkBuilder.productURL(
            productID: "123456", variantID: PhysicalVariant.reverse.id, game: .pokemon))
        let destination = TCGplayerLinkBuilder.Destination(url: url, isExactProduct: true)
        let outbound = try XCTUnwrap(TCGplayerOutboundLink(destination: destination.url, trackingURL: trackingURL))
        let expected = "https://www.tcgplayer.com/product/123456?Printing=Reverse%20Holofoil"

        XCTAssertEqual(destination.productID, "123456")
        XCTAssertEqual(destination.url.absoluteString, expected)
        XCTAssertEqual(URLComponents(url: outbound.url, resolvingAgainstBaseURL: false)?.queryItems,
            [URLQueryItem(name: "u", value: expected)])
    }

    func testInvalidDestinationsCannotBeWrappedOrOpenedDirectly() throws {
        for raw in [
            "/product/123", "http://www.tcgplayer.com/product/123", "https://tcgplayer.com.example.com/product/123",
            "https://user@www.tcgplayer.com/product/123", "https://www.tcgplayer.com:443/product/123",
            "https://www.tcgplayer.com/search/pokemon?product=123", "https://www.tcgplayer.com/product/0",
            "https://www.tcgplayer.com/product/123/%2e%2e/%2e%2e/search",
            trackingURL
        ] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertNil(TCGplayerOutboundLink(destination: url, trackingURL: trackingURL), raw)
            XCTAssertNil(TCGplayerOutboundLink(destination: url, trackingURL: nil), raw)
        }
    }

    func testDisabledOrInvalidTrackingFallsBackToTheOriginalDestination() throws {
        let url = try XCTUnwrap(URL(string: "https://tcgplayer.com/product/123/card?Printing=Foil&Language=English"))
        for base in [nil, "", "http://partner.tcgplayer.com/c/123/456/789",
                     "https://example.com/c/123/456/789", "https://partner.tcgplayer.com/c/123/456",
                     "https://partner.tcgplayer.com/c/123/456/789?u=https://example.com"] {
            let outbound = try XCTUnwrap(TCGplayerOutboundLink(destination: url, trackingURL: base))
            XCTAssertEqual(outbound.url, url)
            XCTAssertFalse(outbound.isAffiliate)
        }
    }

    func testARefusedRedirectStillOpensTheOrdinaryLinkUntracked() throws {
        let url = try XCTUnwrap(URL(string: "https://www.tcgplayer.com/product/123/%2e%2e/%2e%2e/search"))
        XCTAssertNil(TCGplayerOutboundLink(destination: url, trackingURL: trackingURL))
        let direct = TCGplayerOutboundLink(direct: url)
        XCTAssertEqual(direct.url, url)
        XCTAssertFalse(direct.isAffiliate)
    }

    func testOneTradeSheetDisclosureCoversEveryLinkAndOnlyWhenTracking() {
        XCTAssertNotEqual(TCGplayerAffiliateDisclosure.pageMessage, TCGplayerAffiliateDisclosure.message)
        XCTAssertTrue(TCGplayerAffiliateDisclosure.pageMessage.contains("links on this page"))
        XCTAssertFalse(TradeReviewSheet.showsAffiliateDisclosure([], trackingURL: trackingURL))
        XCTAssertFalse(TradeReviewSheet.showsAffiliateDisclosure([], trackingURL: nil))
    }

    func testUnapprovedDevelopmentAndLocalBuildsUseDirectLinks() throws {
        #if !TCGPLAYER_AFFILIATE_APPROVED || DEBUG || LOCAL_ONLY_SIGNING || targetEnvironment(simulator)
        let url = try XCTUnwrap(URL(string: "https://www.tcgplayer.com/product/123?Printing=Foil"))
        let outbound = try XCTUnwrap(TCGplayerOutboundLink(destination: url))
        XCTAssertEqual(outbound.url, url)
        XCTAssertFalse(outbound.isAffiliate)
        #endif
    }

    func testAffiliateDistributionNotifiesObserversWhenProductionResolves() async {
        let callCount = Mutex(0)
        let started = AsyncStream<Void>.makeStream()
        let (gateStream, gateContinuation) = AsyncStream<AffiliateDistribution.Resolution>.makeStream()
        let distribution = AffiliateDistribution {
            callCount.withLock { $0 += 1 }
            started.continuation.yield()
            for await outcome in gateStream { return outcome }
            return .transientFailure
        }

        let changed = AsyncStream<Void>.makeStream()
        let initial = withObservationTracking {
            distribution.isAppStoreProduction
        } onChange: {
            changed.continuation.yield()
            changed.continuation.finish()
        }
        XCTAssertFalse(initial)

        for await _ in started.stream { break }
        gateContinuation.yield(.resolved(true))
        gateContinuation.finish()

        for await _ in changed.stream { break }
        await distribution.waitForResolutionForTesting()

        XCTAssertTrue(distribution.isAppStoreProduction)
        distribution.prepare()
        await distribution.waitForResolutionForTesting()
        XCTAssertEqual(callCount.withLock { $0 }, 1)
    }

    func testAffiliateDistributionStaysFalseForNonProductionAndCoalescesCalls() async {
        let callCount = Mutex(0)
        let started = AsyncStream<Void>.makeStream()
        let (gateStream, gateContinuation) = AsyncStream<AffiliateDistribution.Resolution>.makeStream()
        let distribution = AffiliateDistribution {
            callCount.withLock { $0 += 1 }
            started.continuation.yield()
            for await outcome in gateStream { return outcome }
            return .transientFailure
        }

        let didChange = Mutex(false)
        distribution.prepare()
        distribution.prepare()
        let initial = withObservationTracking {
            distribution.isAppStoreProduction
        } onChange: {
            didChange.withLock { $0 = true }
        }
        XCTAssertFalse(initial)

        for await _ in started.stream { break }
        XCTAssertFalse(distribution.isAppStoreProduction)
        gateContinuation.yield(.resolved(false))
        gateContinuation.finish()

        await distribution.waitForResolutionForTesting()
        XCTAssertFalse(distribution.isAppStoreProduction)
        XCTAssertFalse(didChange.withLock { $0 })

        distribution.prepare()
        await distribution.waitForResolutionForTesting()
        XCTAssertEqual(callCount.withLock { $0 }, 1)
    }

    func testAffiliateDistributionRetriesTransientFailureOnlyOnExplicitPrepare() async {
        let callCount = Mutex(0)
        let outcomes: [AffiliateDistribution.Resolution] = [.transientFailure, .resolved(true)]
        let distribution = AffiliateDistribution {
            let index = callCount.withLock { value -> Int in
                defer { value += 1 }
                return value
            }
            return outcomes[index]
        }

        let firstChanged = Mutex(false)
        let firstRead = withObservationTracking {
            distribution.isAppStoreProduction
        } onChange: {
            firstChanged.withLock { $0 = true }
        }
        XCTAssertFalse(firstRead)
        await distribution.waitForResolutionForTesting()

        XCTAssertFalse(distribution.isAppStoreProduction)
        XCTAssertFalse(distribution.isAppStoreProduction)
        XCTAssertFalse(firstChanged.withLock { $0 })
        XCTAssertEqual(callCount.withLock { $0 }, 1)

        let secondChanged = AsyncStream<Void>.makeStream()
        let beforeRetry = withObservationTracking {
            distribution.isAppStoreProduction
        } onChange: {
            secondChanged.continuation.yield()
            secondChanged.continuation.finish()
        }
        XCTAssertFalse(beforeRetry)

        distribution.prepare()
        for await _ in secondChanged.stream { break }
        await distribution.waitForResolutionForTesting()

        XCTAssertTrue(distribution.isAppStoreProduction)
        XCTAssertEqual(callCount.withLock { $0 }, 2)
    }
}

/// The marketplace link exists so someone can check the price we showed them.
/// A link that occasionally opens the wrong reprint would defeat that entirely,
/// so most of these tests are about what the builder refuses to do.
final class TCGplayerLinkTests: XCTestCase {
    func testOwnedPokemonRetainsTheSameExactPricedProductAsBrowse() throws {
        let identified = try pricedPokemon()
        let row = CollectedCard(card: identified, resolved: .init(variant: .holo, resolution: .userConfirmed))
        XCTAssertEqual(row.tcgplayerProductID, "123456")
        XCTAssertEqual(TCGplayerLinkBuilder.destination(for: row),
                       TCGplayerLinkBuilder.destination(for: identified, variant: .holo))
        row.tcgplayerProductID = nil
        row.tcgplayerURL = nil
        row.applyCatalogMetadata(from: identified)
        XCTAssertEqual(row.tcgplayerProductID, "123456", "Metadata refresh backfills existing holdings")
        row.pokemonPrintRunRaw = PokemonPrintRun.shadowless.rawValue
        row.applyCatalogMetadata(from: identified)
        XCTAssertNil(row.tcgplayerProductID)
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: row))
        row.pokemonPrintRunRaw = PokemonPrintRun.firstEdition.rawValue
        row.applyCatalogMetadata(from: identified)
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: row), "Unlimited product cannot price another print run")
    }

    func testGradedSlabCannotOfferRawMarketplaceProductAsEvidence() throws {
        let identified = try pricedPokemon()
        let raw = CollectedCard(card: identified,
            resolved: .init(variant: .holo, resolution: .userConfirmed))
        XCTAssertNotNil(TCGplayerLinkBuilder.destination(for: raw),
            "Ordinary raw collection product links must remain available")

        raw.itemKindRaw = CollectionItemKind.gradedCard.rawValue
        XCTAssertEqual(raw.tcgplayerProductID, "123456",
            "The underlying raw product is deliberately still stored")
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: raw),
            "Collection and movement details must not advertise a raw product as the graded market")

        let subject = ScanSubject(identifier: .pokemon(setCode: "SVP", cardNumber: "1",
            printedTotal: 2, setDefinition: .init(printedCode: "SVP", tcgdexSetID: "svp",
                officialCount: 2, releaseIndex: 0)))
        let rawScan = ResolvedScan(request: ScanRequest(subject: subject,
            purpose: .priceCheck, generation: 0), card: identified,
            resolved: .init(variant: .holo, resolution: .userConfirmed),
            pokemonPrintRun: nil, options: [])
        XCTAssertNotNil(TCGplayerLinkBuilder.destination(for: rawScan))
        let slabSubject = ScanSubject(identifier: subject.identifier,
            slab: GradedSlabEvidence(company: .psa, grade: CardGrade(value: "10"),
                certificationNumber: "synthetic-cert", labelCardText: [], printedFinish: .holo))
        let slabScan = ResolvedScan(request: ScanRequest(subject: slabSubject,
            purpose: .priceCheck, generation: 0), card: identified,
            resolved: .init(variant: .holo, resolution: .userConfirmed),
            pokemonPrintRun: nil, options: [])
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: slabScan),
            "Price Check must not link the underlying ungraded TCGplayer product")
    }

    func testAmbiguousPokemonMetadataWithdrawsAnOwnedProduct() throws {
        let identified = try pricedPokemon()
        let row = CollectedCard(card: identified, resolved: .init(variant: .holo, resolution: .userConfirmed))
        let conflicting = try JSONDecoder().decode(TCGdexCard.self, from: Data(#"{"id":"svp-1","localId":"1","name":"Test","set":{"id":"svp","name":"Set","cardCount":{"total":2,"official":2}},"variants_detailed":[{"type":"holo","languages":["en"],"thirdParty":{"tcgplayer":100}},{"type":"holo","languages":["en"],"thirdParty":{"tcgplayer":200}}]}"#.utf8))
        row.applyCatalogMetadata(from: .pokemon(conflicting, setCode: "SVP"))
        XCTAssertNil(row.tcgplayerProductID)
        XCTAssertNil(row.tcgplayerURL)
    }

    // MARK: - Checklist-only promo (MEP 105 Mew)

    /// The live TCGdex record: no artwork, official count 0, exact product.
    private static let liveMEPMew = #"{"id":"mep-105","localId":"105","name":"Mew","rarity":"Promo","set":{"id":"mep","name":"MEP Black Star Promos","cardCount":{"total":112,"official":0}},"variants":{"firstEdition":false,"holo":true,"normal":false,"reverse":false,"wPromo":false},"variants_detailed":[{"type":"holo","size":"standard","thirdParty":{"cardmarket":895621,"tcgplayer":713288},"variantId":"jr7oetx1mqug9","pricing":{"tcgplayer":{"unit":"USD","holofoil":{"productId":713288,"marketPrice":16.76}}}},{"type":"holo","size":"jumbo","variantId":"slwlv6rn87"}]}"#

    /// What the on-device checklist resolves: identity and finish only, and a
    /// checklist row count where a printed total would be.
    private func checklistMEPMew(name: String = "Mew") -> IdentifiedCard {
        .pokemon(TCGdexCard(id: "mep-105", localId: "105", name: name, image: nil, rarity: "Promo",
            set: .init(id: "mep", name: "MEP Black Star Promos", cardCount: .init(total: 149, official: 149)),
            variants: .init(firstEdition: false, holo: true, normal: false, reverse: false, wPromo: nil),
            pricing: nil, variantsDetailed: nil, projectedCatalogVariants: [.holo]), setCode: "MEP")
    }

    private func liveRecovery(_ json: String = TCGplayerLinkTests.liveMEPMew) -> PokemonMarketProductRecovery {
        PokemonMarketProductRecovery { _, _ in try JSONDecoder().decode(TCGdexCard.self, from: Data(json.utf8)) }
    }

    func testChecklistOnlyPromoRecoversTheExactPricedProduct() async throws {
        let offline = checklistMEPMew()
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: offline, variant: .holo),
                     "The checklist alone carries no market handle")
        XCTAssertTrue(PokemonMarketProductRecovery.needsRecovery(offline))
        let recovered = await liveRecovery().destination(for: offline, variant: .holo, pokemonPrintRun: nil)
        XCTAssertEqual(recovered?.url.absoluteString, "https://www.tcgplayer.com/product/713288?Printing=Holofoil")
        XCTAssertEqual(recovered?.productID, "713288")
    }

    func testProductRecoveryRefusesADifferentCardUnsupportedFinishOrOutage() async throws {
        let renamed = await liveRecovery().destination(for: checklistMEPMew(name: "Mewtwo"), variant: .holo,
                                                       pokemonPrintRun: nil)
        XCTAssertNil(renamed, "A record for another card is never borrowed")
        let reverse = await liveRecovery().destination(for: checklistMEPMew(), variant: .reverse, pokemonPrintRun: nil)
        XCTAssertNil(reverse, "Only a finish the scanned identity supports")
        let outage = PokemonMarketProductRecovery { _, _ in throw TCGdexError.providerUnavailable }
        let failed = await outage.destination(for: checklistMEPMew(), variant: .holo, pokemonPrintRun: nil)
        XCTAssertNil(failed)
        let live = try JSONDecoder().decode(TCGdexCard.self, from: Data(Self.liveMEPMew.utf8))
        XCTAssertFalse(PokemonMarketProductRecovery.needsRecovery(.pokemon(live, setCode: "MEP")))
    }

    func testPromoNumberNeverShowsAnInventedSetTotal() throws {
        XCTAssertEqual(checklistMEPMew().identifier, "MEP 105", "Checklist row count is not a printed total")
        let live = try JSONDecoder().decode(TCGdexCard.self, from: Data(Self.liveMEPMew.utf8))
        XCTAssertEqual(IdentifiedCard.pokemon(live, setCode: "MEP").identifier, "MEP 105", "Provider zero is not a total")
        let expansion = try JSONDecoder().decode(TCGdexCard.self, from: Data(#"{"id":"sv01-001","localId":"001","name":"Pineco","set":{"id":"sv01","name":"Scarlet & Violet","cardCount":{"total":258,"official":198}}}"#.utf8))
        XCTAssertEqual(IdentifiedCard.pokemon(expansion, setCode: "SVI").identifier, "SVI 001/198")
    }

    func testExactMarketProductPicturesAPrintingWithNoProviderArtwork() {
        let source = CatalogCardArtworkSource(identifiedCard: checklistMEPMew(), thumbnailURL: nil, imageURL: nil,
                                              prefersFullSize: true, marketProductID: "713288")
        let urls = [source.primaryURL].compactMap { $0 } + source.fallbacks
        XCTAssertTrue(urls.contains(URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/713288_in_1000x1000.jpg")!))
        XCTAssertNotNil(source.primaryURL)
        let provider = URL(string: "https://assets.tcgdex.net/en/me/mep/105/high.png")!
        let withProvider = CatalogCardArtworkSource(identifiedCard: checklistMEPMew(), thumbnailURL: nil,
            imageURL: provider, prefersFullSize: true, marketProductID: "713288")
        XCTAssertEqual(withProvider.primaryURL, provider, "Provider artwork stays first")
        let invalid = CatalogCardArtworkSource(identifiedCard: checklistMEPMew(), thumbnailURL: nil, imageURL: nil,
                                               prefersFullSize: true, marketProductID: "0")
        XCTAssertFalse(([invalid.primaryURL].compactMap { $0 } + invalid.fallbacks)
            .contains { $0.host == "tcgplayer-cdn.tcgplayer.com" })
    }

    private func pricedPokemon() throws -> IdentifiedCard {
        let pokemon = try JSONDecoder().decode(TCGdexCard.self, from: Data(#"{"id":"svp-1","localId":"1","name":"Test","set":{"id":"svp","name":"Set","cardCount":{"total":2,"official":2}},"variants":{"firstEdition":false,"holo":true,"normal":false,"reverse":false},"pricing":{"tcgplayer":{"holofoil":{"marketPrice":12.5,"productId":123456}}}}"#.utf8))
        return .pokemon(pokemon, setCode: "SVP")
    }

    func testMissingMarketplaceIdentityDoesNotOfferSearch() {
        for game: CardGame in [.pokemon, .magic, .yuGiOh, .lorcana, .onePiece, .init(rawValue: "future-game")] {
            let row = card(game: game, name: "Farfetch’d & Friends / \"Rare\"", variant: .jumbo)
            row.pokemonPrintRunRaw = "shadowless"
            XCTAssertNil(TCGplayerLinkBuilder.destination(for: row))
            XCTAssertNil(row.tcgplayerProductID)
            XCTAssertNil(TCGplayerLinkBuilder.url(for: row))
        }
    }

    func testExactDestinationRetainsVerifiedProductAndRejectsAProviderSearch() throws {
        let row = card(productID: "247241")
        let product = try XCTUnwrap(TCGplayerLinkBuilder.destination(for: row))
        XCTAssertTrue(product.isExactProduct)
        XCTAssertEqual(product.title, "View on TCGplayer")
        XCTAssertEqual(product.url, TCGplayerLinkBuilder.url(for: row))
        let unverified = card(providerURL: "https://www.tcgplayer.com/search/all/product?q=anything")
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: unverified))
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: card(providerURL: "https://evil.example/product/1")))
    }

    func testResolvedCatalogMappingOpensExactProductForSelectedFinish() throws {
        let card = try ResolvedCatalogCard(game: .onePiece, physicalPrintingID: "printing",
            canonicalCardID: "canonical", language: "en", name: "Test", setName: "Set",
            setCode: "OP", cardNumber: "1", printedIdentifier: "1",
            variantEvidence: .init(game: .onePiece, setID: "set", cardNumber: "1",
                catalogVariants: [.normal, .foil]),
            marketProductIDsByVariant: [PhysicalVariant.normal.id: "123", PhysicalVariant.foil.id: "456"])
        XCTAssertEqual(TCGplayerLinkBuilder.destination(for: card, variant: .foil)?.url.path, "/product/456")
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: card, variant: nil))
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: card, variant: .holo))
        let partial = try ResolvedCatalogCard(game: .onePiece, physicalPrintingID: "partial",
            canonicalCardID: "canonical", language: "en", name: "Test", setName: "Set",
            setCode: "OP", cardNumber: "1", printedIdentifier: "1",
            variantEvidence: .init(game: .onePiece, setID: "set", cardNumber: "1",
                catalogVariants: [.normal, .foil]),
            marketProductIDsByVariant: [PhysicalVariant.foil.id: "456"])
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: partial, variant: nil))
    }

    func testCatalogMappingsRequireSupportedFinishAndCompleteAgreementWithoutASelection() throws {
        let shared = try mappedCard([PhysicalVariant.normal.id: "123", PhysicalVariant.foil.id: "123"])
        XCTAssertEqual(TCGplayerLinkBuilder.url(for: shared, variant: nil)?.path, "/product/123")
        XCTAssertNil(TCGplayerLinkBuilder.url(for: shared, variant: .foil, pokemonPrintRun: .firstEdition))
        let unsupported = try mappedCard([PhysicalVariant.holo.id: "456"])
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: unsupported, variant: .holo))
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: try mappedCard([:]), variant: nil))
    }

    func testCatalogWithdrawalClearsStoredURLAndProductID() throws {
        let original = try mappedCard([PhysicalVariant.foil.id: "123"])
        let row = CollectedCard(card: original, resolved: .init(variant: .foil, resolution: .userConfirmed))
        row.tcgplayerProductID = "stale-product"
        row.applyCatalogMetadata(from: original)
        XCTAssertEqual(row.tcgplayerProductID, "123")
        XCTAssertEqual(TCGplayerLinkBuilder.destination(for: row)?.url.path, "/product/123")
        row.applyCatalogMetadata(from: try mappedCard([:]))
        XCTAssertNil(row.tcgplayerProductID)
        XCTAssertNil(row.tcgplayerURL)
        XCTAssertNil(TCGplayerLinkBuilder.destination(for: row))
    }

    func testPokemonConflictingOrIncompleteFinishEvidenceDoesNotChooseFirstProduct() throws {
        for records in [
            #"{"type":"holo","languages":["en"],"thirdParty":{"tcgplayer":100}},{"type":"holo","languages":["en"],"thirdParty":{"tcgplayer":200}}"#,
            #"{"type":"holo","languages":["en"],"thirdParty":{"tcgplayer":100}},{"type":"reverse","languages":["en"]}"#
        ] {
            let pokemon = try JSONDecoder().decode(TCGdexCard.self, from: Data("""
            {"id":"svp-1","localId":"1","name":"Test","set":{"id":"svp","name":"Set","cardCount":{"total":2,"official":2}},"variants_detailed":[\(records)]}
            """.utf8))
            let identified = IdentifiedCard.pokemon(pokemon, setCode: "SVP")
            XCTAssertNil(TCGplayerLinkBuilder.destination(for: identified, variant: nil))
            if records.contains("200") {
                XCTAssertNil(TCGplayerLinkBuilder.destination(for: identified, variant: .holo))
            }
        }
    }

    func testRefreshMetadataReplacesAndWithdrawsObsoleteStoredProductHandles() throws {
        let row = card(game: .onePiece, variant: .foil, productID: "111",
            providerURL: "https://www.tcgplayer.com/product/111")
        for id: String? in ["222", nil] {
            row.applyCatalogMetadata(ImportedCatalogMetadata(providerID: row.providerID,
                setCode: row.setCode, rarity: nil, imageURL: nil, thumbnailURL: nil,
                tcgplayerURL: id.map { "https://www.tcgplayer.com/product/\($0)" },
                setReleaseOrder: 0, tcgplayerProductID: id, updatesMarketplaceProductID: true))
            XCTAssertEqual(row.tcgplayerProductID, id)
            XCTAssertEqual(TCGplayerLinkBuilder.destination(for: row)?.url.path, id.map { "/product/\($0)" })
        }
    }

    private func mappedCard(_ mappings: [String: String]) throws -> ResolvedCatalogCard {
        try .init(game: .onePiece, physicalPrintingID: "printing", canonicalCardID: "canonical",
            language: "en", name: "Test", setName: "Set", setCode: "OP", cardNumber: "1", printedIdentifier: "1",
            variantEvidence: .init(game: .onePiece, setID: "set", cardNumber: "1", catalogVariants: [.normal, .foil]),
            marketProductIDsByVariant: mappings)
    }

    private func card(
        game: CardGame = .pokemon,
        name: String = "Umbreon VMAX",
        variant: PhysicalVariant? = .reverse,
        productID: String? = nil,
        skuID: String? = nil,
        providerURL: String? = nil,
        treatmentIDs: [String] = [],
        collectionKey: String = "key"
    ) -> CollectedCard {
        let card = CollectedCard(
            collectionKey: collectionKey,
            game: game,
            providerID: "provider",
            name: name,
            setName: "Evolving Skies",
            setCode: "EVS",
            cardNumber: "215",
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            variant: variant,
            variantResolution: .userConfirmed
        )
        card.tcgplayerProductID = productID
        card.tcgplayerSKUID = skuID
        card.tcgplayerURL = providerURL
        card.magicTreatmentIDsRaw = treatmentIDs
        return card
    }

    // MARK: - Exact identity wins

    func testProductIdentityBuildsAProductLinkWithThePrintingPreselected() {
        let url = TCGplayerLinkBuilder.url(for: card(variant: .reverse, productID: "247241"))

        XCTAssertEqual(
            url?.absoluteString,
            "https://www.tcgplayer.com/product/247241?Printing=Reverse%20Holofoil"
        )
    }

    func testMagicProviderURLOpensTheExactPrinting() {
        // Scryfall publishes a per-printing purchase URI, which is already an
        // exact destination; there is nothing to improve on it.
        let exact = "https://www.tcgplayer.com/product/1234567?page=1"
        let url = TCGplayerLinkBuilder.url(
            for: card(game: .magic, variant: .foil, providerURL: exact)
        )

        XCTAssertEqual(url?.absoluteString, exact)
    }

    func testProductIdentityIsPreferredOverTheProviderURL() {
        let url = TCGplayerLinkBuilder.url(
            for: card(
                game: .magic,
                variant: .foil,
                productID: "555",
                providerURL: "https://www.tcgplayer.com/product/999"
            )
        )

        XCTAssertEqual(url?.absoluteString, "https://www.tcgplayer.com/product/555?Printing=Foil")
    }

    func testTreatmentRowOpensItsExactMarketplaceProduct() {
        let exactCardURL = "https://www.tcgplayer.com/product/1234567?page=1"
        XCTAssertEqual(
            TCGplayerLinkBuilder.url(
                for: card(
                    game: .magic,
                    variant: .foil,
                    productID: "1234567",
                    providerURL: exactCardURL,
                    treatmentIDs: ["surgefoil"]
                )
            )?.absoluteString,
            "https://www.tcgplayer.com/product/1234567?Printing=Foil"
        )
    }

    func testTreatmentMarkerInCollectionKeyDoesNotSuppressExactMarketplaceProduct() {
        XCTAssertEqual(
            TCGplayerLinkBuilder.url(
                for: card(
                    game: .magic,
                    variant: .foil,
                    productID: "1234567",
                    collectionKey: "magic:printing#foil#treatment=surgefoil"
                )
            )?.absoluteString,
            "https://www.tcgplayer.com/product/1234567?Printing=Foil"
        )
    }

    func testKnownPrintingsMapToTCGplayersOwnVocabulary() {
        XCTAssertEqual(TCGplayerLinkBuilder.printingName(variantID: PhysicalVariant.normal.id, game: .pokemon), "Normal")
        XCTAssertEqual(TCGplayerLinkBuilder.printingName(variantID: PhysicalVariant.holo.id, game: .pokemon), "Holofoil")
        XCTAssertEqual(TCGplayerLinkBuilder.printingName(variantID: PhysicalVariant.reverse.id, game: .pokemon), "Reverse Holofoil")
        XCTAssertEqual(TCGplayerLinkBuilder.printingName(variantID: PhysicalVariant.nonfoil.id, game: .magic), "Normal")
        XCTAssertEqual(TCGplayerLinkBuilder.printingName(variantID: PhysicalVariant.foil.id, game: .magic), "Foil")
    }

    func testAnUnmappedFinishStillOpensTheRightProductWithoutInventingAPrinting() {
        // A Master Ball parallel has no printing name this app can be sure of.
        // Dropping the filter is right; guessing one is not.
        let masterBall = PhysicalVariant(id: "masterball", label: "Master Ball")
        let url = TCGplayerLinkBuilder.url(for: card(variant: masterBall, productID: "247241"))

        XCTAssertEqual(url?.absoluteString, "https://www.tcgplayer.com/product/247241")
    }

    // MARK: - What it refuses to do

    func testNoMarketplaceIdentityMeansNoLink() {
        // Case 5: the button is hidden rather than guessed at.
        XCTAssertNil(TCGplayerLinkBuilder.url(for: card()))
    }

    func testNameAndSetAreNeverUsedToBuildASearch() {
        // The card has a name, set, set code and collector number — everything
        // a search URL would need — and still produces nothing. A search can
        // land on the wrong reprint, which is worse than no button because it
        // looks authoritative.
        let searchable = card(name: "Charizard", variant: .holo)
        let url = TCGplayerLinkBuilder.url(for: searchable)

        XCTAssertNil(url)
        XCTAssertNil(TCGplayerLinkBuilder.productURL(productID: nil, variantID: PhysicalVariant.holo.id, game: .pokemon))
    }

    func testNonNumericOrEmptyProductIdentityIsRejected() {
        for identity in ["", "  ", "abc", "247241x", "247-241", "0", "000", "١٢٣", "１２３", "-1", "1/2"] {
            XCTAssertNil(
                TCGplayerLinkBuilder.url(for: card(productID: identity)),
                "accepted \(identity)"
            )
        }
    }

    func testProviderURLIsAcceptedOnlyWhenItIsActuallyTCGplayerOverHTTPS() {
        let rejected = [
            "http://www.tcgplayer.com/product/1",   // not https
            "https://tcgplayer.com.evil.example/x", // lookalike host
            "https://www.ebay.com/itm/1",
            "not a url at all",
            "https://www.tcgplayer.com/search/all/product?q=card",
            "https://www.tcgplayer.com/product/0",
            "https://www.tcgplayer.com/product/١٢٣",
            "https://www.tcgplayer.com/product/123abc",
            "https://user:password@www.tcgplayer.com/product/1",
            "https://www.tcgplayer.com:8443/product/1",
            "https://tcgplayer-cdn.tcgplayer.com/product/1",
            ""
        ]
        for raw in rejected {
            XCTAssertNil(TCGplayerLinkBuilder.providerURL(raw), "accepted \(raw)")
        }

        XCTAssertNotNil(TCGplayerLinkBuilder.providerURL("https://tcgplayer.com/product/1"))
        XCTAssertNotNil(TCGplayerLinkBuilder.providerURL("https://www.tcgplayer.com/product/1"))
    }

    func testTheSKUIsPersistedButNeverUsedAsTheDestination() {
        // A SKU is product plus language, printing *and* condition. The
        // collection does not record the condition of the copy owned, so the
        // link must not claim to.
        let owned = card(productID: "247241", skuID: "8675309")
        let url = TCGplayerLinkBuilder.url(for: owned)

        XCTAssertEqual(owned.tcgplayerSKUID, "8675309")
        XCTAssertFalse(url?.absoluteString.contains("8675309") ?? true)
    }

    func testBrowseMagicUsesExactScryfallProductOrPurchaseURL() throws {
        let withID = try browseMagic(tcgplayerID: "12345")
        XCTAssertEqual(
            TCGplayerLinkBuilder.url(for: withID, variant: nil)?.absoluteString,
            "https://www.tcgplayer.com/product/12345"
        )

        let withURL = try browseMagic(tcgplayerID: "null")
        XCTAssertEqual(
            TCGplayerLinkBuilder.url(for: withURL, variant: nil)?.absoluteString,
            "https://www.tcgplayer.com/product/67890"
        )
    }

    func testBrowsePokemonRequiresAnUnambiguousProductWithoutASelectedFinish() throws {
        let pokemon = try browsePokemon()
        let card = IdentifiedCard.pokemon(pokemon, setCode: "SVP")

        XCTAssertEqual(TCGplayerLinkBuilder.url(for: card, variant: .firstEdition)?.path, "/product/102")
        XCTAssertNil(TCGplayerLinkBuilder.url(for: card, variant: .firstEdition, pokemonPrintRun: .unlimited))

        XCTAssertNil(TCGplayerLinkBuilder.url(for: card, variant: nil))
        XCTAssertEqual(
            TCGplayerLinkBuilder.url(for: card, variant: .holo)?.absoluteString,
            "https://www.tcgplayer.com/product/100?Printing=Holofoil"
        )
        XCTAssertEqual(
            TCGplayerLinkBuilder.url(for: card, variant: .reverse)?.absoluteString,
            "https://www.tcgplayer.com/product/101?Printing=Reverse%20Holofoil"
        )
        XCTAssertNil(
            TCGplayerLinkBuilder.url(
                for: card, variant: .holo, pokemonPrintRun: .shadowless
            )
        )
        XCTAssertEqual(
            TCGplayerLinkBuilder.url(
                for: card, variant: .normal, pokemonPrintRun: .firstEdition
            )?.absoluteString,
            "https://www.tcgplayer.com/product/102"
        )
    }

    func testMagicSeparateEtchedProductNeverBorrowsOrdinaryProductOrPurchaseURI() throws {
        func source(_ fields: String) throws -> IdentifiedCard {
            .magic(try JSONDecoder().decode(ScryfallCard.self, from: Data("""
            {"id":"printing", "name":"Test", "set":"tst", "set_name":"Test", "collector_number":"1",
             "lang":"en", "digital":false, "purchase_uris":{"tcgplayer":"https://www.tcgplayer.com/product/100"},
             \(fields)}
            """.utf8)))
        }
        let separate = try source(#""finishes":["nonfoil","foil","etched"],"tcgplayer_id":100,"tcgplayer_etched_id":200"#)
        XCTAssertEqual(TCGplayerLinkBuilder.url(for: separate, variant: .normal)?.path, "/product/100")
        XCTAssertEqual(TCGplayerLinkBuilder.url(for: separate, variant: .etched)?.path, "/product/200")
        XCTAssertNil(TCGplayerLinkBuilder.url(for: separate, variant: nil))
        XCTAssertNil(TCGplayerLinkBuilder.url(for: separate, variant: .reverse))
        let onlyEtched = try source(#""finishes":["etched"],"tcgplayer_id":null,"tcgplayer_etched_id":200"#)
        XCTAssertEqual(TCGplayerLinkBuilder.url(for: onlyEtched, variant: nil)?.path, "/product/200")
        XCTAssertNil(TCGplayerLinkBuilder.url(for: onlyEtched, variant: .foil))
        let shared = try source(#""finishes":["foil","etched"],"tcgplayer_id":100"#)
        XCTAssertEqual(TCGplayerLinkBuilder.url(for: shared, variant: .etched)?.path, "/product/100")
        XCTAssertEqual(TCGplayerLinkBuilder.url(for: shared, variant: nil)?.path, "/product/100")
        let missingOrdinary = try source(#""finishes":["foil","etched"],"tcgplayer_id":null,"tcgplayer_etched_id":200"#)
        XCTAssertNil(TCGplayerLinkBuilder.url(for: missingOrdinary, variant: nil))
        XCTAssertEqual(TCGplayerLinkBuilder.url(for: missingOrdinary, variant: .foil)?.path, "/product/100")
    }

    private func browseMagic(tcgplayerID: String) throws -> IdentifiedCard {
        let json = """
        {
          "id": "printing", "name": "Test Card", "set": "tst",
          "set_name": "Test Set", "collector_number": "1", "lang": "en",
          "digital": false, "tcgplayer_id": \(tcgplayerID),
          "purchase_uris": { "tcgplayer": "https://www.tcgplayer.com/product/67890" }
        }
        """
        return .magic(try JSONDecoder().decode(ScryfallCard.self, from: Data(json.utf8)))
    }

    private func browsePokemon() throws -> TCGdexCard {
        let json = """
        {
          "id": "svp-1", "localId": "1", "name": "Test Card",
          "set": { "id": "svp", "name": "Test Set",
                   "cardCount": { "total": 2, "official": 2 } },
          "variants_detailed": [
            { "type": "holo", "languages": ["en"],
              "thirdParty": { "tcgplayer": 100 } },
            { "type": "reverse", "languages": ["en"],
              "thirdParty": { "tcgplayer": 101 } },
            { "type": "firstEdition", "languages": ["en"],
              "thirdParty": { "tcgplayer": 102 } }
          ]
        }
        """
        return try JSONDecoder().decode(TCGdexCard.self, from: Data(json.utf8))
    }
}
