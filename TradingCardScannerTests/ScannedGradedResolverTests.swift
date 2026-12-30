import XCTest
import SwiftData
@testable import TradingCardScanner

final class ScannedGradedResolverTests: XCTestCase {
    @MainActor
    func testPriceCheckRequiresFinishBeforePublishingOrCachingGradedQuote() async throws {
        for finish: PhysicalVariant? in [nil, .normal] {
            let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let candidate = variant(id: "sole-normal", company: .psa, grade: .init(value: "10"))
            let resolver = ScannedGradedResolver(client: StubLookupClient(result: .matched([candidate])),
                credentialsAvailable: true)
            let coordinator = PriceCheckCoordinator(context: container.mainContext, gradedResolver: resolver)
            let scan = ResolvedScan(request: ScanRequest(subject: ScanSubject(
                identifier: .pokemon(setCode: "DRI", cardNumber: "085", printedTotal: 182,
                    setDefinition: .init(printedCode: "DRI", tcgdexSetID: "sv10", officialCount: 182, releaseIndex: 0)),
                slab: .init(company: .psa, grade: .init(value: "10"), certificationNumber: nil, labelCardText: [])),
                purpose: .priceCheck, generation: 0), card: card,
                resolved: .init(variant: finish, resolution: .userConfirmed), pokemonPrintRun: nil,
                options: [], gradedOutcome: nil)
            let outcome = await coordinator.refresh(coordinator.present(scan))
            await coordinator.flushReferenceWrites()
            if finish == nil {
                XCTAssertEqual(outcome, .failed(.gradedFinishUnresolved))
                XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<ReferenceQuote>()), 0)
            } else {
                guard case let .quote(.price(quote)) = outcome else { return XCTFail("Confirmed finish must price") }
                XCTAssertEqual(quote.unitMarketPriceUSD, 125)
                XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<ReferenceQuote>()), 1)
            }
            XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<CollectedCard>()), 0)
        }
    }

    @MainActor
    func testGradedPriceCheckUsesVendorDataDateToShowStaleQuote() throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let olderMarketTimestamp = Date.now.addingTimeInterval(-3 * 24 * 60 * 60)
        let exact = GradedVariant(id: "synthetic-psa-10", company: .psa,
            grade: .init(value: "10"), printing: "Normal",
            marketPriceUSD: 125, updatedAt: olderMarketTimestamp)
        let scan = ResolvedScan(request: ScanRequest(subject: ScanSubject(
            identifier: .pokemon(setCode: "DRI", cardNumber: "085", printedTotal: 182,
                setDefinition: .init(printedCode: "DRI", tcgdexSetID: "sv10", officialCount: 182, releaseIndex: 0)),
            slab: .init(company: .psa, grade: .init(value: "10"), certificationNumber: nil, labelCardText: [],
                printedFinish: .normal)),
            purpose: .priceCheck, generation: 0), card: card,
            resolved: .init(variant: .normal, resolution: .userConfirmed),
            pokemonPrintRun: nil, options: [], gradedOutcome: .bound(exact))
        let result = PriceCheckCoordinator(context: container.mainContext).present(scan)
        XCTAssertEqual(result.quoteState, .stale)
        XCTAssertEqual(result.successfulQuoteState, .stale)
        XCTAssertTrue(result.shouldAutoRefresh, "A stale slab quote should trigger an automatic check")
    }

    func testUnknownCatalogFinishCannotBindTheOnlyPublishedFinish() async {
        // sv10-085 is finish-certified; this covers a catalog that is silent on finish.
        await PokemonFinishCoverage.$certifiedForTesting.withValue([:]) {
            XCTAssertTrue(card.variantEvidence.catalogVariants.isEmpty)
            let candidate = variant(id: "sole-normal", company: .psa, grade: .init(value: "10"))
            let evidence = GradedSlabEvidence(company: .psa, grade: .init(value: "10"),
                certificationNumber: nil, labelCardText: [])
            XCTAssertNil(ScannedGradedResolver.matchingVariant(in: [candidate], for: evidence))
            let recorder = GradedIdentityRecorder()
            let result = await ScannedGradedResolver(
                client: StubLookupClient(result: .matched([candidate]), identityRecorder: recorder),
                credentialsAvailable: true
            ).resolve(card: card, slab: evidence, pokemonPrintRun: nil)
            XCTAssertEqual(result, .blocked(.unresolvedFinish))
            let identity = await recorder.lastIdentity
            XCTAssertNil(identity, "No vendor request can establish a missing physical finish")
        }
    }

    func testCatalogSingletonConstrainsThePublishedFinish() async throws {
        let source = try JSONDecoder().decode(TCGdexCard.self, from: Data(#"{"id":"base1-4","localId":"4","name":"Charizard","set":{"id":"base1","name":"Base Set","cardCount":{"total":102,"official":102}},"variants":{"normal":false,"holo":true,"reverse":false,"firstEdition":false}}"#.utf8))
        let card = IdentifiedCard.pokemon(source, setCode: "BS")
        XCTAssertEqual(card.variantEvidence.catalogVariants, [.holo])
        let evidence = GradedSlabEvidence(company: .psa, grade: .init(value: "10"),
            certificationNumber: nil, labelCardText: [])
        for printing in ["Normal", "Holofoil"] {
            let candidate = GradedVariant(id: "sole-listing", company: .psa, grade: evidence.grade,
                printing: printing, marketPriceUSD: 123, updatedAt: nil)
            let recorder = GradedIdentityRecorder()
            let outcome = await ScannedGradedResolver(
                client: StubLookupClient(result: .matched([candidate]), identityRecorder: recorder),
                credentialsAvailable: true
            ).resolve(card: card, slab: evidence, pokemonPrintRun: nil)
            if printing == "Holofoil" { XCTAssertEqual(outcome, .bound(candidate)) }
            else if case .bound = outcome { XCTFail("Catalog Holo must reject a Normal listing") }
            let identity = await recorder.lastIdentity
            XCTAssertEqual(identity?.finish, .holo)
        }
    }

    func testKnownAmbiguousFinishCannotBeInferredFromTheOnlyPublishedSlab() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "pokemon-yellow-a-product-proof", withExtension: "json",
            subdirectory: "TradingCards/SetPricingAudit"))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entries = try XCTUnwrap(document["cases"] as? [[String: Any]])
        let entry = try XCTUnwrap(entries.first { ($0["products"] as? [Any])?.count == 2 })
        let source = try JSONDecoder().decode(TCGdexCard.self,
            from: JSONSerialization.data(withJSONObject: XCTUnwrap(entry["source"])))
        let card = IdentifiedCard.pokemon(source, setCode: "")
        XCTAssertEqual(Set(card.variantEvidence.catalogVariants), [.normal, .holo])
        let candidate = GradedVariant(id: "only-published-holo", company: .psa,
            grade: .init(value: "10"), printing: "Holofoil", marketPriceUSD: 123, updatedAt: nil)
        let recorder = GradedIdentityRecorder()
        let resolver = ScannedGradedResolver(client: StubLookupClient(result: .matched([candidate]), identityRecorder: recorder),
            credentialsAvailable: true)
        let unknown = await resolver.resolve(card: card, slab: slab(company: .psa, value: "10", finish: nil), pokemonPrintRun: nil)
        XCTAssertEqual(unknown, .blocked(.unresolvedFinish))
        let before = await recorder.lastIdentity
        XCTAssertNil(before)
        let known = await resolver.resolve(card: card, slab: .init(company: .psa, grade: .init(value: "10"),
            certificationNumber: nil, labelCardText: [], printedFinish: .holo), pokemonPrintRun: nil)
        XCTAssertEqual(known, .bound(candidate))
    }

    func testLabelPrintRunIsUsedWithoutTreatingItsLegacyFlagAsAnotherFinish() async throws {
        let source = try JSONDecoder().decode(TCGdexCard.self, from: Data(#"{"id":"base1-4","localId":"4","name":"Charizard","set":{"id":"base1","name":"Base Set","cardCount":{"total":102,"official":102}},"variants":{"normal":false,"holo":true,"reverse":false,"firstEdition":true}}"#.utf8))
        let card = IdentifiedCard.pokemon(source, setCode: "BS")
        XCTAssertEqual(Set(card.variantEvidence.catalogVariants), [.holo, .firstEdition])
        let candidate = GradedVariant(id: "first-edition-holo", company: .psa,
            grade: .init(value: "10"), printing: "1st Edition Holofoil", marketPriceUSD: 123, updatedAt: nil)
        let recorder = GradedIdentityRecorder()
        let resolver = ScannedGradedResolver(client: StubLookupClient(result: .matched([candidate]), identityRecorder: recorder),
            credentialsAvailable: true)
        let evidence = GradedSlabEvidence(company: .psa, grade: .init(value: "10"),
            certificationNumber: nil, labelCardText: [], printedPrintRun: .firstEdition)
        let result = await resolver.resolve(card: card, slab: evidence, pokemonPrintRun: nil)
        XCTAssertEqual(result, .bound(candidate))
        let identity = await recorder.lastIdentity
        XCTAssertEqual(identity?.pokemonPrintRun, .firstEdition)
        let unlimited = GradedVariant(id: "unlimited", company: .psa, grade: .init(value: "10"),
            printing: "Unlimited Holofoil", marketPriceUSD: 5, updatedAt: nil)
        XCTAssertNil(ScannedGradedResolver.matchingVariant(in: [unlimited], for: evidence))
    }

    func testOwnedNormalCGC10RejectsReverseHoloAndMissingFinish() {
        let evidence = GradedSlabEvidence(company: .cgc,
            grade: CardGrade(value: "10", label: "Gem Mint"), certificationNumber: "SYNTHETIC-001",
            labelCardText: [], printedFinish: .normal)
        for printing: String? in ["Reverse Holofoil", nil] {
            let candidate = GradedVariant(id: "synthetic-reverse", company: .cgc,
                grade: evidence.grade, printing: printing, marketPriceUSD: 40, updatedAt: nil)
            XCTAssertNil(ScannedGradedResolver.matchingVariant(in: [candidate], for: evidence))
        }
    }

    func testDisabledGradedCapabilityStopsBeforeVendorLookup() async {
        let recorder = GradedIdentityRecorder()
        let resolver = ScannedGradedResolver(
            client: StubLookupClient(result: .matched([]), identityRecorder: recorder),
            credentialsAvailable: true, gameRegistry: CardGameRegistry(descriptors: [])
        )
        let outcome = await resolver.resolve(card: card, slab: slab(company: .psa, value: "10"),
                                             pokemonPrintRun: nil)
        XCTAssertEqual(outcome, .blocked(.unsupportedGame))
        let identity = await recorder.lastIdentity
        XCTAssertNil(identity)
    }

    func testResolverBindsSingleGradeWhenVendorLabelUsesDifferentVocabulary() async {
        let vendorVariant = variant(
            id: "vendor-gem-mt",
            company: .psa,
            grade: CardGrade(value: "10", label: "GEM MT")
        )
        let resolver = ScannedGradedResolver(
            client: StubLookupClient(result: .matched([vendorVariant])),
            timeout: .seconds(1),
            credentialsAvailable: true
        )

        let outcome = await resolver.resolve(
            card: card,
            slab: slab(company: .psa, value: "10", label: "Gem Mint"),
            pokemonPrintRun: nil
        )

        XCTAssertEqual(outcome, .bound(vendorVariant))
    }

    func testMatchingNormalizesGraderLabelSynonyms() {
        let aliases = [
            (vendor: "GEM MT", scanned: "Gem Mint"),
            (vendor: "NM-MT", scanned: "NM MT"),
            (vendor: "EX-MT", scanned: "EX MT"),
            (vendor: "VG-EXCELLENT", scanned: "VG EX"),
            (vendor: "MINT PLUS", scanned: "MINT+"),
            (vendor: "NM", scanned: "NEAR MINT"),
            (vendor: "EX-MT", scanned: "EX/NM"),
            (vendor: "Very Good", scanned: "VG"),
            (vendor: "Poor", scanned: "PR")
        ]

        for (index, labels) in aliases.enumerated() {
            let vendorVariant = variant(
                id: "label-alias-\(index)",
                company: .psa,
                grade: CardGrade(value: "9", label: labels.vendor)
            )
            XCTAssertEqual(
                ScannedGradedResolver.matchingVariant(
                    in: [vendorVariant],
                    for: slab(company: .psa, value: "9", label: labels.scanned)
                ),
                vendorVariant,
                "\(labels.vendor) should match \(labels.scanned)"
            )
        }
    }

    func testMatchingUsesLabelOnlyToBreakAStableGradeAxisTie() {
        let blackLabel = variant(
            id: "black-label",
            company: .bgs,
            grade: CardGrade(value: "10", label: "Black Label")
        )
        let gemMint = variant(
            id: "gem-mint",
            company: .bgs,
            grade: CardGrade(value: "10", label: "GEM MT")
        )

        let match = ScannedGradedResolver.matchingVariant(
            in: [gemMint, blackLabel],
            for: slab(company: .bgs, value: "10", label: "Black Label")
        )

        XCTAssertEqual(match, blackLabel)
    }

    func testMatchingNormalizesNumericGradeFormatting() {
        let vendorVariant = variant(
            id: "psa-10",
            company: .psa,
            grade: CardGrade(value: "10")
        )

        let match = ScannedGradedResolver.matchingVariant(
            in: [vendorVariant],
            for: slab(company: .psa, value: "10.0")
        )

        XCTAssertEqual(match, vendorVariant)
    }

    func testPremiumOrUnknownDesignationCannotUseAnUnlabeledOrdinaryQuote() {
        for (company, label) in [(GradingCompany.bgs, "Black Label"), (.cgc, "Pristine"), (.bgs, "Unreviewed designation")] {
            let ordinary = variant(id: "ordinary", company: company, grade: .init(value: "10"))
            let owned = slab(company: company, value: "10", label: label)
            XCTAssertNil(ScannedGradedResolver.matchingVariant(in: [ordinary], for: owned), label)
            let exact = variant(id: "premium", company: company, grade: owned.grade)
            XCTAssertEqual(ScannedGradedResolver.matchingVariant(in: [ordinary, exact], for: owned), exact)
        }
        let ordinary = variant(id: "ordinary", company: .cgc, grade: .init(value: "10"))
        XCTAssertEqual(ScannedGradedResolver.matchingVariant(in: [ordinary],
            for: slab(company: .cgc, value: "10", label: "Gem Mint")), ordinary)
        let describedOrdinary = variant(id: "ordinary-described", company: .cgc, grade: .init(value: "10", label: "Gem Mint"))
        XCTAssertEqual(ScannedGradedResolver.matchingVariant(in: [describedOrdinary],
            for: slab(company: .cgc, value: "10")), describedOrdinary)
    }

    @MainActor
    func testJapaneseV2LanguageIsCheckedAtBindingAndSurvivesSavedQuoteReload() throws {
        let container = try ProductionRowFixtures.makeContainer()
        let source = try JSONDecoder().decode(TCGdexCard.self, from: Data(#"{"id":"M2-001","localId":"001","name":"Pikachu","set":{"id":"M2","name":"M2","cardCount":{"official":100,"total":100}},"variants":{"normal":false,"holo":true,"reverse":false,"firstEdition":false}}"#.utf8))
        let key = try CollectionWriteSerializer.perform(container: container, timeout: .wait) { context in
            let store = CollectionStore(context: context)
            let mutation = try store.addScannedGraded(underlying: .pokemon(source, setCode: "M2"), company: .cgc,
                grade: .init(value: "10", label: "Gem Mint"), certificationNumber: "SYNTHETIC-JP-001",
                resolved: .init(variant: .holo, resolution: .userConfirmed))
            let row = try XCTUnwrap(store.card(forKey: mutation.collectionKey))
            let prices = PriceStore(context: context)
            for language in ["English", "Japanese"] {
                let variant = GradedVariant(id: "synthetic-ja-10", company: .cgc, grade: row.cardGrade!,
                    printing: "Holofoil", language: language, marketPriceUSD: 40, updatedAt: nil)
                let receipt = try GradedVariantBinding.apply(variant, to: row, store: prices, context: context,
                    variantID: row.variantID, treatmentIDs: [], at: .now)
                XCTAssertEqual(receipt.wasAccepted, language == "Japanese")
                if language == "English" { XCTAssertNil(row.justTCGVariantID) }
            }
            XCTAssertTrue(prices.save())
            return row.collectionKey
        }
        let reloaded = ModelContext(container)
        let row = try XCTUnwrap(CollectionStore(context: reloaded).card(forKey: key))
        let quote = try XCTUnwrap(PriceStore(context: reloaded).record(forKey: row.priceKey))
        XCTAssertEqual(row.quantity, 1)
        XCTAssertEqual(row.variant, .holo)
        XCTAssertEqual(quote.gradedPrinting, "Holofoil - Japanese")
        XCTAssertEqual(quote.effectiveUnitMarketPriceUSD, 40)
        XCTAssertTrue(GradedCardIdentity.matchesFinish(.holo, printing: quote.gradedPrinting, isJapanese: true))
        XCTAssertFalse(GradedCardIdentity.matchesFinish(.holo, printing: quote.gradedPrinting))
    }

    @MainActor
    func testReviewedCosmosBindingRejectsOtherProductsGradesQualifiersAndKeepsDurableProof() throws {
        let cosmos = PhysicalVariant.pokemonFoilPattern("cosmos")
        for proof in PokemonReviewedParallelCatalog.entries where ["me03", "me05", "me02.5"].contains(proof.setID) {
            let container = try ProductionRowFixtures.makeContainer()
            let source = try JSONDecoder().decode(TCGdexCard.self, from: JSONSerialization.data(withJSONObject: [
                "id": proof.catalogID, "localId": String(proof.printedNumber.split(separator: "/")[0]), "name": proof.name,
                "set": ["id": proof.setID, "name": proof.setName, "cardCount": ["official": Int(proof.printedNumber.split(separator: "/")[1])!, "total": 250]],
                "variants_detailed": [["type": "holo", "foil": "cosmos", "size": "standard"]]]))
            let key = try CollectionWriteSerializer.perform(container: container, timeout: .wait) { context in
                let store = CollectionStore(context: context)
                let mutation = try store.addScannedGraded(underlying: .pokemon(source, setCode: ""), company: .cgc,
                    grade: .init(value: "10", label: "Gem Mint"), certificationNumber: nil,
                    resolved: .init(variant: cosmos, resolution: .userConfirmed))
                let row = try XCTUnwrap(store.card(forKey: mutation.collectionKey))
                let prices = PriceStore(context: context)
                let wrong: [GradedVariant] = [
                    .init(id: "synthetic-cosmos", company: .cgc, grade: row.cardGrade!, printing: "Holofoil",
                        marketPriceUSD: 99, updatedAt: nil),
                    .init(id: "synthetic-cosmos", company: .cgc, grade: row.cardGrade!, printing: "Holofoil",
                        verifiedProductID: "685555", marketPriceUSD: 99, updatedAt: nil),
                    .init(id: "synthetic-cosmos", company: .cgc, grade: .init(value: "9"), printing: "Holofoil",
                        verifiedProductID: String(proof.productID), marketPriceUSD: 99, updatedAt: nil),
                    .init(id: "synthetic-cosmos", company: .cgc, grade: .init(value: "10", qualifier: "OC"), printing: "Holofoil",
                        verifiedProductID: String(proof.productID), marketPriceUSD: 99, updatedAt: nil),
                    .init(id: "synthetic-cosmos", company: .cgc, grade: row.cardGrade!, printing: "Reverse Holofoil",
                        verifiedProductID: String(proof.productID), marketPriceUSD: 99, updatedAt: nil)
                ]
                for candidate in wrong {
                    let receipt = try GradedVariantBinding.apply(candidate, to: row, store: prices, context: context,
                        variantID: row.variantID, treatmentIDs: [], at: .now)
                    XCTAssertFalse(receipt.wasAccepted)
                    XCTAssertNil(row.justTCGVariantID)
                    XCTAssertNil(prices.record(forKey: row.priceKey)?.effectiveUnitMarketPriceUSD)
                }
                let exact = GradedVariant(id: "synthetic-cosmos", company: .cgc, grade: row.cardGrade!,
                    printing: "Holofoil", language: "English", verifiedProductID: String(proof.productID),
                    marketPriceUSD: 40, updatedAt: nil)
                let receipt = try GradedVariantBinding.apply(exact, to: row, store: prices, context: context,
                    variantID: row.variantID, treatmentIDs: [], at: .now)
                XCTAssertTrue(receipt.wasAccepted)
                XCTAssertTrue(prices.save())
                return row.collectionKey
            }
            let context = ModelContext(container)
            let row = try XCTUnwrap(CollectionStore(context: context).card(forKey: key))
            let quote = try XCTUnwrap(PriceStore(context: context).record(forKey: row.priceKey))
            XCTAssertEqual(row.quantity, 1)
            XCTAssertEqual(row.variant, cosmos)
            XCTAssertEqual(row.tcgplayerProductID, String(proof.productID))
            XCTAssertEqual(quote.effectiveUnitMarketPriceUSD, 40)
            XCTAssertTrue(GradedCardIdentity.matchesFinish(cosmos, printing: quote.gradedPrinting,
                catalogID: proof.catalogID, verifiedProductID: row.tcgplayerProductID))
            XCTAssertFalse(GradedCardIdentity.matchesFinish(cosmos, printing: quote.gradedPrinting,
                catalogID: proof.catalogID, verifiedProductID: "685555"))
        }
    }

    func testFlattenedImportedQualifierCannotUseOrdinaryUnlabeledQuote() throws {
        let parsed = try XCTUnwrap(ImportedGradeParser.parse("PSA 8 OC"))
        let owned = GradedSlabEvidence(company: parsed.company, grade: parsed.grade,
            certificationNumber: nil, labelCardText: [], printedFinish: .normal)
        let ordinary = variant(id: "ordinary", company: .psa, grade: .init(value: "8"))
        XCTAssertNil(ScannedGradedResolver.matchingVariant(in: [ordinary], for: owned))
        let exact = variant(id: "qualified", company: .psa, grade: .init(value: "8", qualifier: "OC"))
        XCTAssertEqual(ScannedGradedResolver.matchingVariant(in: [ordinary, exact], for: owned), exact)
    }

    func testConflictingVendorLabelIsNotUsedAsAFallbackMatch() {
        let vendorVariant = variant(
            id: "psa-pristine",
            company: .psa,
            grade: CardGrade(value: "10", label: "Pristine")
        )

        XCTAssertNil(ScannedGradedResolver.matchingVariant(
            in: [vendorVariant],
            for: slab(company: .psa, value: "10", label: "Gem Mint")
        ))
    }

    func testBlackLabelCannotMatchAnUnlabeledOrDifferentLabelRead() {
        let blackLabel = variant(
            id: "bgs-black-label",
            company: .bgs,
            grade: CardGrade(value: "10", label: "Black Label")
        )

        XCTAssertNil(ScannedGradedResolver.matchingVariant(
            in: [blackLabel],
            for: slab(company: .bgs, value: "10", label: "Gem Mint")
        ))
        XCTAssertNil(ScannedGradedResolver.matchingVariant(
            in: [blackLabel],
            for: slab(company: .bgs, value: "10")
        ))
    }

    func testResolverMapsVendorOutcomesAndCredentialGate() async {
        let noListings = await resolve(.cardFoundWithoutGradedVariants)
        XCTAssertEqual(
            noListings,
            .noGradedListings(GradedMarketCoverage(status: .noGradedListings))
        )

        let unmatched = await resolve(.noProductMatch)
        XCTAssertEqual(unmatched, .cardNotTracked(GradedMarketCoverage(status: .cardNotTracked)))

        let noKey = await ScannedGradedResolver(
            client: StubLookupClient(result: .matched([])),
            credentialsAvailable: false
        ).resolve(card: card, slab: slab(company: .psa, value: "10"), pokemonPrintRun: nil)
        XCTAssertEqual(noKey, .blocked(.missingCredentials))
        let incomplete = await resolve(.incompleteSearch)
        let unresolved = await resolve(.localIdentityUnresolved)
        XCTAssertEqual(incomplete, .blocked(.incompleteSearch))
        XCTAssertEqual(unresolved, .blocked(.unresolvedIdentity))
    }

    func testMissingGradeRetainsOtherJustTCGGradesWithoutFilteringTheRequest() async throws {
        // Prices and grades below are from the Charizard graded response
        // summarized for this task. A CGC 10 must remain unpriced even though
        // nearby PSA and CGC grades are listed.
        let variants = [
            variant(id: "psa-8", company: .psa, grade: CardGrade(value: "8"), priceUSD: 1_479.99),
            variant(id: "psa-7", company: .psa, grade: CardGrade(value: "7"), priceUSD: 725),
            variant(id: "cgc-7", company: .cgc, grade: CardGrade(value: "7"), priceUSD: 650),
            variant(id: "cgc-6", company: .cgc, grade: CardGrade(value: "6"), priceUSD: 519.99),
            variant(id: "cgc-5", company: .cgc, grade: CardGrade(value: "5"), priceUSD: 500),
            variant(id: "psa-3", company: .psa, grade: CardGrade(value: "3"), priceUSD: 300),
            variant(id: "cgc-2_5", company: .cgc, grade: CardGrade(value: "2.5"), priceUSD: 270)
        ]
        let recorder = GradedLookupRequestRecorder()
        let resolver = ScannedGradedResolver(
            client: StubLookupClient(result: .matched(variants), requestRecorder: recorder),
            timeout: .seconds(1),
            credentialsAvailable: true
        )

        let outcome = await resolver.resolve(
            card: card,
            slab: slab(company: .cgc, value: "10", label: "Gem Mint"),
            pokemonPrintRun: nil
        )

        guard case let .gradeNotTracked(coverage) = outcome else {
            return XCTFail("Expected the missing CGC 10 to be classified as unlisted")
        }
        XCTAssertEqual(coverage.status, .gradeNotListed)
        XCTAssertEqual(coverage.listedGrades.count, 7)
        XCTAssertEqual(coverage.listedGrades.first?.displayName, "PSA 8")
        XCTAssertEqual(coverage.listedGrades.first?.marketPriceUSD, 1_479.99)
        let filters = await recorder.snapshot()
        XCTAssertTrue(filters.companies.isEmpty)
        XCTAssertTrue(filters.grades.isEmpty)
    }

    func testResolverTreatsTransportAndTimeoutAsUnavailable() async {
        let thrown = await ScannedGradedResolver(
            client: StubLookupClient(throwsError: true),
            timeout: .seconds(1),
            credentialsAvailable: true
        ).resolve(card: card, slab: slab(company: .psa, value: "10"), pokemonPrintRun: nil)
        XCTAssertEqual(thrown, .unavailable)

        let timedOut = await ScannedGradedResolver(
            client: StubLookupClient(
                result: .matched([]),
                delayNanoseconds: 200_000_000
            ),
            timeout: .milliseconds(10),
            credentialsAvailable: true
        ).resolve(card: card, slab: slab(company: .psa, value: "10"), pokemonPrintRun: nil)
        XCTAssertEqual(timedOut, .unavailable)
    }

    func testResolverPassesTheResolvedPrintRunIntoTheVendorIdentity() async {
        let recorder = GradedIdentityRecorder()
        let resolver = ScannedGradedResolver(
            client: StubLookupClient(
                result: .matched([]),
                identityRecorder: recorder
            ),
            timeout: .seconds(1),
            credentialsAvailable: true
        )

        _ = await resolver.resolve(
            card: card,
            slab: slab(company: .psa, value: "10"),
            pokemonPrintRun: .firstEdition
        )

        let identity = await recorder.lastIdentity
        XCTAssertEqual(identity?.pokemonPrintRun, .firstEdition)
    }

    func testResolvedPrintRunSelectsTheEditionSpecificVendorSetSlug() {
        let directory = ProductSetDirectory(sets: [
            (id: "base-set-pokemon", name: "Base Set"),
            (id: "base-set-shadowless-pokemon", name: "Base Set — Shadowless")
        ])
        let identity = GradedCardIdentity(
            name: "Charizard",
            setName: "Base Set",
            collectorNumber: "4",
            catalogID: "base1-4",
            pokemonPrintRun: .firstEdition
        )

        XCTAssertEqual(
            JustTCGV2GradedClient.resolvedSetSlug(
                identity: identity,
                game: .pokemon,
                directory: directory
            ),
            "base-set-shadowless-pokemon"
        )
    }

    private func resolve(_ result: GradedVariantLookupResult) async -> ScannedGradedOutcome {
        await ScannedGradedResolver(
            client: StubLookupClient(result: result),
            timeout: .seconds(1),
            credentialsAvailable: true
        ).resolve(card: card, slab: slab(company: .psa, value: "10"), pokemonPrintRun: nil)
    }

    private var card: IdentifiedCard {
        .pokemon(
            TCGdexCard(
                id: "sv10-085",
                localId: "085",
                name: "Example Pokémon",
                image: nil,
                rarity: nil,
                set: TCGdexSetBrief(
                    id: "sv10",
                    name: "Destined Rivals",
                    cardCount: TCGdexCardCount(total: 182, official: 182)
                ),
                variants: nil,
                pricing: nil,
                variantsDetailed: nil
            ),
            setCode: "DRI"
        )
    }

    private func slab(
        company: GradingCompany,
        value: String,
        label: String? = nil,
        qualifier: String? = nil,
        finish: PhysicalVariant? = .normal
    ) -> GradedSlabEvidence {
        GradedSlabEvidence(
            company: company,
            grade: CardGrade(value: value, label: label, qualifier: qualifier),
            certificationNumber: nil,
            labelCardText: [],
            printedFinish: finish
        )
    }

    private func variant(
        id: String,
        company: GradingCompany,
        grade: CardGrade,
        priceUSD: Double? = 125
    ) -> GradedVariant {
        GradedVariant(
            id: id,
            cardID: "vendor-card",
            company: company,
            grade: grade,
            printing: "Normal",
            marketPriceUSD: priceUSD,
            updatedAt: nil
        )
    }
}

private struct StubLookupClient: ScannedGradedLookupClient {
    enum StubError: Error, Sendable { case failed }

    let result: GradedVariantLookupResult
    let delayNanoseconds: UInt64
    let throwsError: Bool
    let identityRecorder: GradedIdentityRecorder?
    let requestRecorder: GradedLookupRequestRecorder?

    init(
        result: GradedVariantLookupResult = .matched([]),
        delayNanoseconds: UInt64 = 0,
        throwsError: Bool = false,
        identityRecorder: GradedIdentityRecorder? = nil,
        requestRecorder: GradedLookupRequestRecorder? = nil
    ) {
        self.result = result
        self.delayNanoseconds = delayNanoseconds
        self.throwsError = throwsError
        self.identityRecorder = identityRecorder
        self.requestRecorder = requestRecorder
    }

    func lookup(
        identity: GradedCardIdentity,
        game: CardGame,
        companies: Set<GradingCompany>,
        grades: Set<String>,
        lane: JustTCGRequestLane
    ) async throws -> GradedVariantLookupResult {
        await identityRecorder?.record(identity)
        await requestRecorder?.record(companies: companies, grades: grades)
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        if throwsError { throw StubError.failed }
        return result
    }
}

private actor GradedIdentityRecorder {
    private(set) var lastIdentity: GradedCardIdentity?

    func record(_ identity: GradedCardIdentity) {
        lastIdentity = identity
    }
}

private actor GradedLookupRequestRecorder {
    private(set) var companies = Set<GradingCompany>()
    private(set) var grades = Set<String>()

    func record(companies: Set<GradingCompany>, grades: Set<String>) {
        self.companies = companies
        self.grades = grades
    }

    func snapshot() -> (companies: Set<GradingCompany>, grades: Set<String>) {
        (companies, grades)
    }
}
