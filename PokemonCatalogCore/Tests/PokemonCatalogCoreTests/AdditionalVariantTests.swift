import CryptoKit
import XCTest
@testable import PokemonCatalogCore

final class AdditionalVariantTests: XCTestCase {
    private func input() throws -> PokemonCatalogHumanInput {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = try JSONDecoder().decode(PokemonCatalogHumanInputFile.self,
            from: Data(contentsOf: root.appendingPathComponent("publisher/catalog-input.json")))
        let input = try XCTUnwrap(file.sets.first { $0.providerSetID == "svp" })
        return .init(providerSetID: input.providerSetID, recognitionKind: input.recognitionKind,
            printedPrefix: input.printedPrefix, catalogLocalIDPrefix: input.catalogLocalIDPrefix,
            localIDPadWidth: input.localIDPadWidth,
            additionalVariants: input.additionalVariants?.filter { $0.providerCardID == "svp-196" })
    }

    private func fixture(type: String = "lenticular", size: String = "jumbo") -> PokemonCatalogProviderFixture {
        let count = PokemonCatalogProviderCardCount(total: 1, official: 1)
        return .init(directory: [.init(id: "svp", name: "SV Promos", cardCount: count)], sets: [
            .init(id: "svp", name: "SV Promos", cards: [.init(id: "svp-196", localID: "196", name: "Charizard ex")],
                  releaseDate: "2025-01-01", cardCount: count)
        ], cards: [.init(id: "svp-196", localID: "196", name: "Charizard ex", setID: "svp", variantsDetailed: [
            .init(type: type, subtype: nil, stamp: nil, foil: nil, size: size, variantID: nil, languages: ["en"])
        ])])
    }

    func testSignedSupplementSurvivesBuilderFingerprintAndRoundTripWithProtectedClassification() throws {
        let input = try input()
        let now = Date(timeIntervalSince1970: 1_793_664_000)
        let before = try PokemonCatalogBuilder().build(.init(fixture: fixture(), humanInputs: [
            .init(providerSetID: "svp", recognitionKind: .promo, printedPrefix: "SVP",
                  catalogLocalIDPrefix: "", localIDPadWidth: 3)
        ], revision: 1, generatedAt: now))
        let after = try PokemonCatalogBuilder().build(.init(fixture: fixture(), activeRelease: before.release,
            humanInputs: [input], revision: 2, generatedAt: now))
        try PokemonCatalogCandidateValidator.validate(after)
        XCTAssertEqual(after.release.sets.first?.additionalVariants, input.additionalVariants)
        XCTAssertEqual(after.release.sets.first?.providerFingerprint, before.release.sets.first?.providerFingerprint)
        XCTAssertEqual(after.report.changeClass, .authority)
        let key = Curve25519.Signing.PrivateKey()
        let envelope = try PokemonCatalogSignatureVerifier.sign(release: after.release, privateKey: key, keyID: "fixture")
        let verified = try PokemonCatalogSignatureVerifier.verify(envelope: envelope, now: now,
            keys: [.init(id: "fixture", publicKey: key.publicKey)])
        XCTAssertEqual(verified.sets.first?.additionalVariants, input.additionalVariants)
        let omitted = try PokemonCatalogBuilder().build(.init(fixture: fixture(), activeRelease: after.release,
            humanInputs: [], revision: 3, generatedAt: now))
        XCTAssertEqual(omitted.release.sets.first?.additionalVariants, input.additionalVariants)
        let removed = try PokemonCatalogBuilder().build(.init(fixture: fixture(), activeRelease: after.release,
            humanInputs: [.init(providerSetID: "svp", recognitionKind: .promo, additionalVariants: [])],
            revision: 3, generatedAt: now))
        XCTAssertEqual(removed.release.sets.first?.additionalVariants, [])
        XCTAssertEqual(removed.report.changeClass, .authority)
    }

    func testJumboRequiresExactProviderObjectAndTwoIndependentEvidenceHosts() throws {
        let input = try input()
        let now = Date(timeIntervalSince1970: 1_793_664_000)
        for fixture in [fixture(type: "holo"), fixture(size: "standard")] {
            XCTAssertThrowsError(try PokemonCatalogBuilder().build(.init(fixture: fixture,
                humanInputs: [input], revision: 1, generatedAt: now)))
        }
        let bad = PokemonCatalogAdditionalVariant(providerCardID: "svp-196", canonicalName: "Charizard ex",
            variantID: "jumbo", providerType: "lenticular", evidenceURLs: [
                "https://example.com/first", "https://example.com/second"
            ])
        XCTAssertThrowsError(try PokemonCatalogBuilder().build(.init(fixture: fixture(), humanInputs: [
            .init(providerSetID: "svp", recognitionKind: .promo, printedPrefix: "SVP", catalogLocalIDPrefix: "",
                  localIDPadWidth: 3, additionalVariants: [bad])
        ], revision: 1, generatedAt: now)))
    }

    func testProtectedStampAndReplacementMetadataSurviveEncodingWithoutWeakeningObjectMatching() throws {
        let reviewed = PokemonCatalogAdditionalVariant(providerCardID: "svp-072", canonicalName: "Great Tusk ex",
            variantID: "jumbo", providerType: "holo", tcgplayerProductID: 666593,
            evidenceURLs: ["https://api.tcgdex.net/v2/en/cards/svp-072",
                           "https://mp-search-api.tcgplayer.com/v1/product/666593/details"], providerStamps: ["set-logo"])
        XCTAssertEqual(try JSONDecoder().decode(PokemonCatalogAdditionalVariant.self, from: JSONEncoder().encode(reviewed)), reviewed)
        for (stamp, size, language, expected) in [
            (["set-logo"], "jumbo", "en", true), (["horizons"], "jumbo", "en", false),
            (["set-logo"], "standard", "en", false), (["set-logo"], "jumbo", "ja", false),
            ([], "jumbo", "en", false)
        ] {
            XCTAssertEqual(reviewed.matchesProviderDetail(type: "holo", size: size, foil: nil,
                stamp: stamp, subtype: nil, languages: [language]), expected)
        }
        let replacement = PokemonCatalogAdditionalVariant(providerCardID: "svp-162", canonicalName: "Houndstone ex",
            variantID: "jumbo", providerType: "holo", tcgplayerProductID: 596423,
            evidenceURLs: reviewed.evidenceURLs, replacesProviderProductIDs: [791832])
        XCTAssertEqual(try JSONDecoder().decode(PokemonCatalogAdditionalVariant.self,
            from: JSONEncoder().encode(replacement)).replacesProviderProductIDs, [791832])
    }

    func testOrdinaryMinimumAndExclusionRoundTripAsProtectedAuthorityWithoutChangingProviderIdentity() throws {
        let evidence = ["https://api.tcgdex.net/v2/en/cards/svp-196", "https://www.pokemon.com/product-proof"]
        let minimum = PokemonCatalogAdditionalVariant(providerCardID: "svp-196", canonicalName: "Charizard ex",
            variantID: "holo", providerType: "holo", tcgplayerProductID: 641610,
            evidenceURLs: evidence, normalNeedsReview: true)
        let exclusion = PokemonCatalogAdditionalVariant(providerCardID: "svp-196", canonicalName: "Charizard ex",
            variantID: "pokemonStamp|cosmos|player-rewards-program|", providerType: "reverse",
            evidenceURLs: evidence, providerStamps: ["player-rewards-program"],
            excludedTCGplayerProductIDs: [651037], providerFoil: "cosmos")
        XCTAssertTrue(minimum.addsMembership)
        XCTAssertFalse(exclusion.addsMembership)
        XCTAssertTrue(exclusion.matchesProviderDetail(type: "reverse", size: "standard", foil: "cosmos",
            stamp: ["player-rewards-program"], subtype: nil, languages: ["en"]))
        for (size, stamp, language) in [("jumbo", ["player-rewards-program"], "en"),
                                       ("standard", [], "en"), ("standard", ["player-rewards-program"], "ja")] {
            XCTAssertFalse(exclusion.matchesProviderDetail(type: "reverse", size: size, foil: "cosmos",
                stamp: stamp, subtype: nil, languages: [language]))
        }
        let now = Date(timeIntervalSince1970: 1_793_664_000)
        let baseInput = PokemonCatalogHumanInput(providerSetID: "svp", recognitionKind: .promo,
            printedPrefix: "SVP", catalogLocalIDPrefix: "", localIDPadWidth: 3)
        let before = try PokemonCatalogBuilder().build(.init(fixture: fixture(type: "normal", size: "standard"),
            humanInputs: [baseInput], revision: 1, generatedAt: now))
        let after = try PokemonCatalogBuilder().build(.init(fixture: fixture(type: "normal", size: "standard"),
            activeRelease: before.release, humanInputs: [.init(providerSetID: "svp", recognitionKind: .promo,
                additionalVariants: [minimum, exclusion])], revision: 2, generatedAt: now))
        try PokemonCatalogCandidateValidator.validate(after)
        XCTAssertEqual(after.report.changeClass, .authority)
        XCTAssertEqual(before.release.sets.first?.providerFingerprint, after.release.sets.first?.providerFingerprint)
        let key = Curve25519.Signing.PrivateKey()
        let envelope = try PokemonCatalogSignatureVerifier.sign(release: after.release, privateKey: key, keyID: "fixture")
        let verified = try PokemonCatalogSignatureVerifier.verify(envelope: envelope, now: now,
            keys: [.init(id: "fixture", publicKey: key.publicKey)])
        XCTAssertEqual(verified.sets.first?.additionalVariants, [minimum, exclusion])
    }

    func testExclusionCannotAuthorizeMembershipBindAReplacementOrMislabelItsAxes() throws {
        let good = PokemonCatalogAdditionalVariant(providerCardID: "svp-196", canonicalName: "Charizard ex",
            variantID: "pokemonStamp|cosmos|player-rewards-program|", providerType: "reverse",
            evidenceURLs: ["https://api.tcgdex.net/card", "https://www.tcgplayer.com/product/651037"],
            providerStamps: ["player-rewards-program"], excludedTCGplayerProductIDs: [651037], providerFoil: "cosmos")
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as? [String: Any])
        for change in [
            ["tcgplayerProductID": 123], ["variantID": "cosmos"],
            ["excludedTCGplayerProductIDs": [-1]], ["excludedTCGplayerProductIDs": [651037, 651037]],
            ["normalNeedsReview": true], ["providerStamps": ["player-rewards-program|staff"]]
        ] as [[String: Any]] {
            let object = original.merging(change) { _, new in new }
            let bad = try JSONDecoder().decode(PokemonCatalogAdditionalVariant.self,
                from: JSONSerialization.data(withJSONObject: object))
            XCTAssertThrowsError(try PokemonCatalogBuilder().build(.init(fixture: fixture(), humanInputs: [
                .init(providerSetID: "svp", recognitionKind: .promo, printedPrefix: "SVP",
                    catalogLocalIDPrefix: "", localIDPadWidth: 3, additionalVariants: [bad])
            ], revision: 1, generatedAt: Date(timeIntervalSince1970: 1_793_664_000))), "\(change)")
        }
    }

    func testMarketMappingsRoundTripPreservesSchema1AndBackwardCompatibility() throws {
        struct LegacyDescriptor: Decodable {
            let providerSetID: String
            let rulesVersion: Int
        }
        struct LegacyRelease: Decodable {
            let schemaVersion: Int
            let revision: Int
            let sets: [LegacyDescriptor]
        }
        struct LegacySnapshot: Decodable {
            let schemaVersion: Int
            let entries: [PokemonCatalogSnapshotEntry]
        }

        let count = PokemonCatalogProviderCardCount(total: 102, official: 102)
        let baseFixture = PokemonCatalogProviderFixture(
            directory: [.init(id: "base1", name: "Base Set", cardCount: count)],
            sets: [
                .init(id: "base1", name: "Base Set", cards: [.init(id: "base1-4", localID: "4", name: "Charizard")],
                      releaseDate: "1999-01-09", cardCount: count)
            ],
            cards: [
                .init(id: "base1-4", localID: "4", name: "Charizard", setID: "base1", variantsDetailed: [
                    .init(type: "holo", subtype: "1st-edition", stamp: nil, foil: nil, size: "standard", variantID: nil, languages: ["en"]),
                    .init(type: "holo", subtype: "shadowless", stamp: nil, foil: nil, size: "standard", variantID: nil, languages: ["en"]),
                    .init(type: "holo", subtype: "unlimited", stamp: nil, foil: nil, size: "standard", variantID: nil, languages: ["en"]),
                ])
            ]
        )
        let mappings = [
            PokemonCatalogMarketMapping(providerCardID: "base1-4", variantID: "holo", printRun: "firstEdition",
                                        tcgplayerGroupID: 604, tcgplayerProductID: 42382, lane: "1st Edition Holofoil"),
            PokemonCatalogMarketMapping(providerCardID: "base1-4", variantID: "holo", printRun: "shadowless",
                                        tcgplayerGroupID: 1663, tcgplayerProductID: 106999, lane: "Unlimited Holofoil"),
            PokemonCatalogMarketMapping(providerCardID: "base1-4", variantID: "holo", printRun: "unlimited",
                                        tcgplayerGroupID: 604, tcgplayerProductID: 42382, lane: "Unlimited Holofoil"),
        ]
        let now = Date(timeIntervalSince1970: 1_793_664_000)
        let baseInput = PokemonCatalogHumanInput(providerSetID: "base1", recognitionKind: .expansion,
                                                 printedCode: "BAS", claimedOfficialCount: 102)
        let before = try PokemonCatalogBuilder().build(.init(fixture: baseFixture, humanInputs: [baseInput],
                                                             revision: 1, generatedAt: now))
        XCTAssertNil(before.release.marketMappingsSHA256)
        XCTAssertNil(before.snapshot.marketMappings)
        XCTAssertEqual(try before.snapshot.verifiedMarketMappings(for: before.release), [])

        let after = try PokemonCatalogBuilder().build(.init(fixture: baseFixture, activeRelease: before.release,
            activeSnapshot: before.snapshot,
            humanInputs: [.init(providerSetID: "base1", recognitionKind: .expansion, marketMappings: mappings)],
            revision: 2, generatedAt: now))
        try PokemonCatalogCandidateValidator.validate(after, against: before.release)
        XCTAssertEqual(after.release.schemaVersion, 1)
        XCTAssertEqual(after.snapshot.schemaVersion, 1)
        XCTAssertEqual(after.report.changeClass, .authority)
        XCTAssertEqual(before.release.sets.first?.providerFingerprint, after.release.sets.first?.providerFingerprint)
        XCTAssertEqual(after.release.marketMappingsSHA256, try PokemonCatalogMarketMappings.digest(mappings))
        XCTAssertEqual(try after.snapshot.verifiedMarketMappings(for: after.release), mappings)

        let key = Curve25519.Signing.PrivateKey()
        let envelope = try PokemonCatalogSignatureVerifier.sign(release: after.release, privateKey: key, keyID: "fixture")
        let verified = try PokemonCatalogSignatureVerifier.verify(envelope: envelope, now: now,
                                                                  keys: [.init(id: "fixture", publicKey: key.publicKey)])
        XCTAssertEqual(verified.marketMappingsSHA256, after.release.marketMappingsSHA256)
        XCTAssertEqual(try after.snapshot.verifiedMarketMappings(for: verified), mappings)

        // Release payload stays compact regardless of mapping count (only SHA-256 digest travels in current.json).
        let beforeEnvelope = try PokemonCatalogSignatureVerifier.sign(release: before.release, privateKey: key, keyID: "fixture")
        let deltaBytes = try PokemonCatalogJSON.encode(envelope).count - PokemonCatalogJSON.encode(beforeEnvelope).count
        XCTAssertLessThan(abs(deltaBytes), 200)

        // Older installed schema-1 decoders (without marketMappingsSHA256 / marketMappings) decode cleanly.
        let payloadData = try XCTUnwrap(PokemonCatalogBase64URL.decode(envelope.payload))
        let legacyDecoded = try PokemonCatalogJSON.decode(LegacyRelease.self, from: payloadData)
        XCTAssertEqual(legacyDecoded.schemaVersion, 1)
        XCTAssertEqual(legacyDecoded.revision, 2)
        XCTAssertEqual(legacyDecoded.sets.first?.providerSetID, "base1")
        let legacySnapshot = try PokemonCatalogJSON.decode(LegacySnapshot.self,
                                                           from: PokemonCatalogJSON.encode(after.snapshot))
        XCTAssertEqual(legacySnapshot.schemaVersion, 1)
        XCTAssertEqual(legacySnapshot.entries.first?.providerSetID, "base1")

        // Omitting marketMappings preserves existing mappings via activeSnapshot (and classifies as .none); explicit [] deletes them.
        let preserved = try PokemonCatalogBuilder().build(.init(fixture: baseFixture, activeRelease: after.release,
                                                                activeSnapshot: after.snapshot,
                                                                humanInputs: [], revision: 3, generatedAt: now))
        XCTAssertEqual(try preserved.snapshot.verifiedMarketMappings(for: preserved.release), mappings)
        XCTAssertEqual(preserved.report.changeClass, .none)

        XCTAssertThrowsError(try PokemonCatalogBuilder().build(.init(fixture: baseFixture, activeRelease: after.release,
                                                                     humanInputs: [], revision: 3, generatedAt: now)),
                             "Must fail closed when activeRelease has mappings but activeSnapshot is omitted")

        let cleared = try PokemonCatalogBuilder().build(.init(fixture: baseFixture, activeRelease: after.release,
            activeSnapshot: after.snapshot,
            humanInputs: [.init(providerSetID: "base1", recognitionKind: .expansion, marketMappings: [])],
            revision: 3, generatedAt: now))
        XCTAssertNil(cleared.release.marketMappingsSHA256)
        XCTAssertNil(cleared.snapshot.marketMappings)
        XCTAssertEqual(cleared.report.changeClass, .authority)

        // Tampered digest, missing snapshot mappings, and stray snapshot mappings all fail closed.
        let tamperedRelease = PokemonCatalogRelease(
            schemaVersion: after.release.schemaVersion, catalogKind: after.release.catalogKind,
            revision: after.release.revision, generatedAt: after.release.generatedAt,
            sets: after.release.sets, englishExclusions: after.release.englishExclusions,
            checklistInputSHA256: after.release.checklistInputSHA256,
            cardRaritySHA256: after.release.cardRaritySHA256,
            marketMappingsSHA256: String(repeating: "0", count: 64)
        )
        do {
            _ = try after.snapshot.verifiedMarketMappings(for: tamperedRelease)
            XCTFail("Expected marketMappingsMismatch")
        } catch PokemonCatalogCandidateValidationError.marketMappingsMismatch {}
        XCTAssertThrowsError(try before.snapshot.verifiedMarketMappings(for: after.release))
        XCTAssertThrowsError(try after.snapshot.verifiedMarketMappings(for: before.release))

        let snapshotWithoutSignedInputs = PokemonCatalogSnapshot(
            generatedAt: now,
            directoryFingerprint: after.snapshot.directoryFingerprint,
            entries: after.snapshot.entries,
            checklists: after.snapshot.checklists,
            marketMappings: mappings
        )
        XCTAssertThrowsError(try snapshotWithoutSignedInputs.verifiedMarketMappings(for: after.release))
    }

    func testMarketMappingsCanonicalDigestDoesNotEscapeSlashesAndPreservesUTF8() throws {
        let mappings = [
            PokemonCatalogMarketMapping(
                providerCardID: "sv01-001",
                variantID: "finish/foil",
                tcgplayerGroupID: 22873,
                tcgplayerProductID: 487001,
                lane: "Holofoil"
            ),
            PokemonCatalogMarketMapping(
                providerCardID: "sv01-001",
                variantID: "poké/reverse—é",
                tcgplayerGroupID: 22873,
                tcgplayerProductID: 487002,
                lane: "Reverse Holofoil"
            ),
        ]
        let canonical = try XCTUnwrap(String(data: PokemonCatalogMarketMappings.encodeCanonical(mappings), encoding: .utf8))
        XCTAssertTrue(canonical.contains(#""variantID":"finish/foil""#), canonical)
        XCTAssertFalse(canonical.contains(#"\/"#), canonical)
        XCTAssertTrue(canonical.contains(#""variantID":"poké/reverse—é""#), canonical)
        let digest = try PokemonCatalogMarketMappings.digest(mappings)
        XCTAssertEqual(digest, "770012c95856488fdba8b1527066cfb2f5eb028ae45be81a8e4fcef7fa520b70")

        let decomposed = [
            PokemonCatalogMarketMapping(providerCardID: "sv01-001", variantID: "B",
                                        tcgplayerGroupID: 22873, tcgplayerProductID: 487002, lane: "Reverse Holofoil"),
            PokemonCatalogMarketMapping(providerCardID: "sv01-001", variantID: "A\u{030A}",
                                        tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Holofoil"),
        ]
        XCTAssertEqual(try PokemonCatalogMarketMappings.digest(decomposed),
                       "e78580fceb5146b64ef4e267e05b2cdadb2f9a0f1c6300f18fdfb33ed568f339")
    }

    func testMarketMappingsValidationRejectsInvalidLanesPrintRunsKeysAndMissingCards() throws {
        let count = PokemonCatalogProviderCardCount(total: 1, official: 1)
        let fixture = PokemonCatalogProviderFixture(
            directory: [.init(id: "sv01", name: "Scarlet & Violet", cardCount: count)],
            sets: [
                .init(id: "sv01", name: "Scarlet & Violet", cards: [.init(id: "sv01-001", localID: "001", name: "Sprigatito")],
                      releaseDate: "2023-03-31", cardCount: count)
            ],
            cards: [
                .init(id: "sv01-001", localID: "001", name: "Sprigatito", setID: "sv01", variantsDetailed: [
                    .init(type: "normal", subtype: nil, stamp: nil, foil: nil, size: "standard", variantID: nil, languages: ["en"])
                ])
            ]
        )
        let now = Date(timeIntervalSince1970: 1_793_664_000)
        let invalidCases: [[PokemonCatalogMarketMapping]] = [
            [.init(providerCardID: "sv01-001", variantID: "normal", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Cold Foil")],
            [.init(providerCardID: "sv01-001", variantID: "normal", printRun: "shadow", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Normal")],
            [.init(providerCardID: "sv01-001", variantID: "normal", tcgplayerGroupID: 0, tcgplayerProductID: 487001, lane: "Normal")],
            [.init(providerCardID: "sv01-001", variantID: "normal", tcgplayerGroupID: 22873, tcgplayerProductID: 0, lane: "Normal")],
            [.init(providerCardID: "svp-001", variantID: "normal", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Normal")],
            [.init(providerCardID: "sv01-001", variantID: " normal ", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Normal")],
            [.init(providerCardID: "sv01-999", variantID: "normal", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Normal")],
            [.init(providerCardID: "sv01-001", variantID: "normal", printRun: "firstEdition", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Unlimited Holofoil")],
            [.init(providerCardID: "sv01-001", variantID: "normal", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Holofoil")],
            [.init(providerCardID: "sv01-001", variantID: "holo", printRun: "shadowless", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "1st Edition Holofoil")],
            [.init(providerCardID: "sv01-001", variantID: "reverse", printRun: "firstEdition", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Reverse Holofoil")],
            [.init(providerCardID: "sv01-001", variantID: "pokemonStamp|normal|staff|", printRun: nil, tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Holofoil")],
            [
                .init(providerCardID: "sv01-001", variantID: "normal", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Normal"),
                .init(providerCardID: "sv01-001", variantID: "normal", tcgplayerGroupID: 22873, tcgplayerProductID: 487002, lane: "Normal"),
            ],
            [
                .init(providerCardID: "sv01-001", variantID: "normal", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Normal"),
                .init(providerCardID: "sv01-001", variantID: "holo", tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: "Normal"),
            ],
        ]
        for badMappings in invalidCases {
            XCTAssertThrowsError(try PokemonCatalogBuilder().build(.init(fixture: fixture, humanInputs: [
                .init(providerSetID: "sv01", recognitionKind: .expansion, printedCode: "SVI",
                      claimedOfficialCount: 1, marketMappings: badMappings)
            ], revision: 1, generatedAt: now)), "\(badMappings)")
        }
    }

    func testMarketMappingFinishVocabularyMatchesPhysicalVariants() {
        for (variant, lane, allowed) in [
            ("masterBall", "Reverse Holofoil", true),
            ("pokemonStamp|pokeBall|set-logo|unlimited", "Holofoil", true),
            ("pokemonObject|reverse|cosmos|", "Reverse Holofoil", true),
            ("masterBall", "Normal", false),
            ("nonfoil", "Holofoil", false),
            ("unknown-token", "Holofoil", false),
        ] {
            let mapping = PokemonCatalogMarketMapping(providerCardID: "sv01-001",
                variantID: variant, tcgplayerGroupID: 22873, tcgplayerProductID: 487001, lane: lane)
            XCTAssertEqual(mapping.hasCompatibleFinishAndEdition, allowed, variant)
        }
    }
}
