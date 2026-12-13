import CryptoKit
import Foundation
import XCTest
@testable import PokemonCatalogCore

final class PokemonCatalogCoreTests: XCTestCase {
    private let generatedAt = Date(timeIntervalSince1970: 1_768_000_000)

    /// Rarity is display data. It never changes a provider fingerprint, and it
    /// stays out of the signed checklist inputs: older apps re-encode those to
    /// check their digest and would reject a catalog that carried it there.
    func testProviderRarityTravelsInItsOwnSignedTable() throws {
        let json = Data(#"{"id":"sv3-125","localId":"125","name":"Charizard ex","rarity":"Double Rare","set":{"id":"sv3"}}"#.utf8)
        let card = try JSONDecoder().decode(PokemonCatalogProviderCard.self, from: json)
        XCTAssertEqual(card.rarity, "Double Rare")
        let blank = try JSONDecoder().decode(PokemonCatalogProviderCard.self,
            from: Data(#"{"id":"x-1","localId":"1","name":"X","rarity":"  "}"#.utf8))
        XCTAssertNil(blank.rarity)
        let placeholder = try JSONDecoder().decode(PokemonCatalogProviderCard.self,
            from: Data(#"{"id":"x-1","localId":"1","name":"X","rarity":"None"}"#.utf8))
        XCTAssertNil(placeholder.rarity)
        let plain = card.withRarity(nil)
        XCTAssertFalse(String(decoding: try PokemonCatalogJSON.encode(plain), as: UTF8.self).contains("rarity"))
        let set = PokemonCatalogProviderSet(id: "sv3", name: "Obsidian Flames",
            cards: [.init(id: "sv3-125", localID: "125", name: "Charizard ex")])
        let fingerprint = try XCTUnwrap(PokemonCatalogProviderFingerprint.v1(providerSet: set, cardDetails: [card.id: card]))
        XCTAssertEqual(fingerprint, PokemonCatalogProviderFingerprint.v1(providerSet: set, cardDetails: [plain.id: plain]))

        let withRarity = ["sv3": PokemonCatalogChecklistInput(providerSet: set, cards: [card])]
        let table = PokemonCatalogCardRarities.table(withRarity)
        XCTAssertEqual(table, ["sv3-125": "Double Rare"])
        let signedInputs = ["sv3": PokemonCatalogChecklistInput(providerSet: set, cards: [plain])]
        let descriptor = try JSONDecoder().decode(PokemonCatalogSetDescriptor.self, from: JSONSerialization.data(
            withJSONObject: ["providerSetID": "sv3", "displayName": "Obsidian Flames", "providerFingerprint": fingerprint,
                             "recognitionKind": "expansion", "rulesVersion": 1, "scanEnabled": false]))
        func release(rarityDigest: String?) throws -> PokemonCatalogRelease {
            PokemonCatalogRelease(revision: 1, generatedAt: generatedAt, sets: [descriptor],
                checklistInputSHA256: try PokemonCatalogChecklistInput.digest(signedInputs),
                cardRaritySHA256: rarityDigest)
        }
        func snapshot(_ rarities: [String: String]?) -> PokemonCatalogSnapshot {
            PokemonCatalogSnapshot(generatedAt: generatedAt, directoryFingerprint: "x",
                entries: [.init(providerSetID: "sv3", displayName: "Obsidian Flames", printedCode: nil, officialCount: nil,
                                releaseOrder: nil, providerFingerprint: fingerprint, cardCount: 1, resource: "sv3")],
                checklists: [:], checklistInputs: signedInputs, cardRarities: rarities)
        }
        let signed = try release(rarityDigest: try PokemonCatalogCardRarities.digest(table))
        let verified = try snapshot(table).verifiedChecklistInputsWithRarity(for: signed)
        XCTAssertEqual(verified["sv3"]?.cards.first?.rarity, "Double Rare")
        // An older app ignores the table and still finds its input digest intact.
        XCTAssertEqual(try snapshot(table).verifiedChecklistInputs(for: signed), signedInputs)
        // Tampered, missing, or unsigned tables are refused.
        XCTAssertThrowsError(try snapshot(["sv3-125": "Hyper Rare"]).verifiedChecklistInputsWithRarity(for: signed))
        XCTAssertThrowsError(try snapshot(nil).verifiedChecklistInputsWithRarity(for: signed))
        XCTAssertThrowsError(try snapshot(table).verifiedChecklistInputsWithRarity(for: try release(rarityDigest: nil)))
        XCTAssertEqual(try snapshot(nil).verifiedChecklistInputsWithRarity(for: try release(rarityDigest: nil)), signedInputs)
    }

    func testPublicationLagReportsReleasedUnsignedSetsPastTheDiscoveryWindow() {
        let day: TimeInterval = 24 * 60 * 60
        let boundary = generatedAt.addingTimeInterval(-30 * day)
        let policy = PokemonCatalogDiscoveryPolicy(automaticDiscoveryStartDate: "2025-11-10",
            ignoredHistoricalProviderSetIDs: ["INTENTIONAL-HOLD"])
        let dates = [
            "me06": generatedAt.addingTimeInterval(-4 * day),
            "exactly-due": generatedAt.addingTimeInterval(-2 * day),
            "recent": generatedAt.addingTimeInterval(-2 * day + 1),
            "future": generatedAt.addingTimeInterval(day),
            "served": generatedAt.addingTimeInterval(-6 * day),
            "intentional-hold": generatedAt.addingTimeInterval(-8 * day),
            "historical": boundary.addingTimeInterval(-1),
        ]
        XCTAssertEqual(policy.overduePublicationIDs(releaseDates: dates, publishedProviderSetIDs: ["SERVED"],
            discoveryBoundary: boundary, checkedAt: generatedAt), ["exactly-due", "me06"])
    }

    func testTCGdexPathComponentsEncodePercentExactlyOnce() throws {
        let base = try XCTUnwrap(URL(string: "https://api.tcgdex.net/v2/en"))

        let escapedQuestionMark = PokemonCatalogTCGdexProviderClient.makeURL(
            baseURL: base,
            pathComponents: ["cards", "exu-%3F"]
        )
        XCTAssertEqual(
            escapedQuestionMark.absoluteString,
            "https://api.tcgdex.net/v2/en/cards/exu-%253F"
        )

        let ordinaryID = PokemonCatalogTCGdexProviderClient.makeURL(
            baseURL: base,
            pathComponents: ["cards", "sv01-001"]
        )
        XCTAssertEqual(
            ordinaryID.absoluteString,
            "https://api.tcgdex.net/v2/en/cards/sv01-001"
        )
    }

    func testDetailedProviderSetDecodesSeriesAndOfficialAbbreviation() throws {
        let data = Data("""
        {
          "id": "30th",
          "name": "30th Celebration",
          "cards": [],
          "serie": {"id": "me", "name": "Mega Evolution"},
          "abbreviation": {"official": "30C"},
          "cardCount": {"total": 128, "official": 128}
        }
        """.utf8)

        let set = try PokemonCatalogJSON.decode(
            PokemonCatalogProviderSet.self,
            from: data
        )

        XCTAssertEqual(set.serie, .init(id: "me", name: "Mega Evolution"))
        XCTAssertEqual(set.abbreviation, .init(official: "30C"))
        XCTAssertEqual(set.cardCount?.official, 128)
    }

    func testRecordedProviderFixtureWithoutNewMetadataStillDecodes() throws {
        let fixture = try load(PokemonCatalogProviderFixture.self, named: "recorded-provider")
        XCTAssertNil(fixture.sets.first?.serie)
        XCTAssertNil(fixture.sets.first?.abbreviation)
    }

    func testOrdinaryExpansionDerivesProviderCodeCountAndArtworkFallbackHints() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "sv99",
                    name: "Recorded Test Set",
                    code: "TST",
                    releaseDate: "2026-09-18",
                    imageURLs: [
                        "https://assets.tcgdex.net/en/sv/sv99/001",
                        "https://assets.tcgdex.net/en/sv/sv99/002",
                        "https://assets.tcgdex.net/en/sv/sv99/003",
                        "https://assets.tcgdex.net/en/sv/sv99/004"
                    ]
                )
            ]
        )

        let result = try PokemonCatalogBuilder().build(
            .init(
                fixture: fixture,
                humanInputs: [],
                revision: 1,
                generatedAt: generatedAt
            )
        )

        let descriptor = try XCTUnwrap(result.release.sets.first)
        XCTAssertEqual(result.release.catalogKind, PokemonCatalogRelease.currentCatalogKind)
        XCTAssertEqual(descriptor.printedCode, "TST")
        XCTAssertEqual(descriptor.officialCount, 4)
        XCTAssertTrue(descriptor.scanEnabled)
        XCTAssertEqual(
            result.snapshot.entries.first?.artworkFallbackURLs,
            Array(fixture.cards.map(\.image).compactMap { $0 }.prefix(3))
        )
    }

    func testBuilderSignsDisplayMetadataOutsideTheChecklistInputs() throws {
        let base = providerFixture(sets: [.init(id: "sv99", name: "Recorded Test Set", code: "TST",
            releaseDate: "2026-09-18", imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"])])
        let fixture = PokemonCatalogProviderFixture(directory: base.directory, sets: base.sets,
            cards: base.cards.map { $0.withDisplayMetadata(rarity: "Illustration Rare", illustrator: "Fixture Artist") },
            secondary: base.secondary)
        let result = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: [], revision: 1, generatedAt: generatedAt))
        let inputs = try XCTUnwrap(result.snapshot.checklistInputs)
        XCTAssertTrue(inputs.values.flatMap(\.cards).allSatisfy { $0.rarity == nil && $0.illustrator == nil })
        XCTAssertEqual(Set(result.snapshot.cardRarities?.values.map { $0 } ?? []), ["Illustration Rare"])
        XCTAssertNotNil(result.release.cardRaritySHA256)
        XCTAssertEqual(Set(result.snapshot.cardIllustrators?.values.map { $0 } ?? []), ["Fixture Artist"])
        XCTAssertNotNil(result.release.cardIllustratorSHA256)
        let verified = try result.snapshot.verifiedChecklistInputsWithDisplayMetadata(for: result.release)
        XCTAssertTrue(verified.values.flatMap(\.cards).allSatisfy {
            $0.rarity == "Illustration Rare" && $0.illustrator == "Fixture Artist"
        })

        let unrated = try PokemonCatalogBuilder().build(
            .init(fixture: base, humanInputs: [], revision: 1, generatedAt: generatedAt))
        XCTAssertEqual(unrated.release.checklistInputSHA256, result.release.checklistInputSHA256)
        XCTAssertNil(unrated.release.cardRaritySHA256)
        XCTAssertNil(unrated.release.cardIllustratorSHA256)
        XCTAssertThrowsError(try unrated.snapshot.verifiedChecklistInputsWithDisplayMetadata(for: result.release))
        XCTAssertEqual(PokemonCatalogChangeClassifier.classify(previousRelease: unrated.release,
            currentRelease: result.release).changeClass, .contentOnly)
    }

    func testParentArtworkIsResolvedByPublisherAndProtectedByClassifier() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "sv-parent",
                    name: "Parent Set",
                    code: "PAR",
                    releaseDate: "2026-09-17",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv-parent/001"],
                    logo: "https://assets.tcgdex.net/en/sv/sv-parent/logo.png"
                ),
                .init(
                    id: "sv-child",
                    name: "Gallery Set",
                    code: "GAL",
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv-child/001"]
                )
            ]
        )
        let result = try PokemonCatalogBuilder().build(
            .init(
                fixture: fixture,
                humanInputs: [
                    .init(
                        providerSetID: "sv-child",
                        recognitionKind: .expansion,
                        printedCode: "GAL",
                        parentProviderSetID: "sv-parent"
                    )
                ],
                revision: 1,
                generatedAt: generatedAt
            )
        )

        let child = try XCTUnwrap(
            result.release.sets.first { $0.providerSetID == "sv-child" }
        )
        XCTAssertEqual(child.parentProviderSetID, "sv-parent")
        XCTAssertEqual(
            child.logoURL,
            "https://assets.tcgdex.net/en/sv/sv-parent/logo.png"
        )

        let changedParent = PokemonCatalogSetDescriptor(
            providerSetID: child.providerSetID,
            displayName: child.displayName,
            releaseDate: child.releaseDate,
            releaseOrder: child.releaseOrder,
            recognitionKind: child.recognitionKind,
            printedCode: child.printedCode,
            officialCount: child.officialCount,
            printedPrefix: child.printedPrefix,
            catalogLocalIDPrefix: child.catalogLocalIDPrefix,
            localIDPadWidth: child.localIDPadWidth,
            scanEnabled: child.scanEnabled,
            logoURL: child.logoURL,
            symbolURL: child.symbolURL,
            providerFingerprint: child.providerFingerprint,
            parentProviderSetID: "sv-other",
            rulesVersion: child.rulesVersion,
            membershipRecognition: child.membershipRecognition
        )
        XCTAssertEqual(
            PokemonCatalogChangeClassifier.classify(
                previous: child,
                current: changedParent
            ),
            .authority
        )
    }

    func testParentArtworkIsResolvedFromProviderSeriesIntoSignedDescriptor() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "30th",
                    name: "30th Celebration",
                    code: "30C",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/me/30th/001"],
                    logo: "https://assets.tcgdex.net/en/me/30th/logo.png",
                    seriesID: "me"
                ),
                .init(
                    id: "30th-c",
                    name: "30th Celebration Classic Collection",
                    code: nil,
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/me/30th-c/001"],
                    seriesID: "me"
                )
            ]
        )
        let input = PokemonCatalogHumanInput(
            providerSetID: "30th-c",
            recognitionKind: .notScannable,
            displayName: "30th Celebration Classic Collection",
            releaseDate: "2026-09-16",
            scanEnabled: false,
            parentProviderSetID: "30th",
            bundledArtworkSourceID: "30th-c"
        )

        let result = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: [input], revision: 1, generatedAt: generatedAt)
        )
        let descriptor = try XCTUnwrap(
            result.release.sets.first { $0.providerSetID == "30th-c" }
        )

        XCTAssertEqual(descriptor.parentProviderSetID, "30th")
        XCTAssertEqual(descriptor.bundledArtworkSourceID, "30th-c")
        XCTAssertEqual(
            descriptor.logoURL,
            "https://assets.tcgdex.net/en/me/30th/logo.png"
        )
    }

    func testDerivedParentResolvesArtworkWithoutEnteringSignedDescriptor() throws {
        let childSpec = ProviderSetSpec(
            id: "swsh12tg",
            name: "Gallery Collection",
            code: "GAL",
            releaseDate: "2026-09-16",
            imageURLs: ["https://assets.tcgdex.net/en/swsh/swsh12tg/001"],
            seriesID: "swsh"
        )
        let initial = try PokemonCatalogBuilder().build(
            .init(
                fixture: providerFixture(sets: [childSpec]),
                humanInputs: [],
                revision: 1,
                generatedAt: generatedAt
            )
        )
        let fullFixture = providerFixture(
            sets: [
                .init(
                    id: "swsh12",
                    name: "Sword & Shield",
                    code: "SWS",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/swsh/swsh12/001"],
                    logo: "https://assets.tcgdex.net/en/swsh/swsh12/logo.png",
                    seriesID: "swsh"
                ),
                childSpec
            ]
        )
        let current = try PokemonCatalogBuilder().build(
            .init(
                fixture: fullFixture,
                activeRelease: initial.release,
                humanInputs: [],
                revision: 2,
                generatedAt: generatedAt
            )
        )
        let child = try XCTUnwrap(
            current.release.sets.first { $0.providerSetID == "swsh12tg" }
        )
        let previousChild = try XCTUnwrap(
            initial.release.sets.first { $0.providerSetID == "swsh12tg" }
        )
        XCTAssertEqual(child.logoURL, "https://assets.tcgdex.net/en/swsh/swsh12/logo.png")
        XCTAssertNil(child.parentProviderSetID)
        XCTAssertEqual(
            PokemonCatalogChangeClassifier.classify(previous: previousChild, current: child),
            .contentOnly
        )
    }

    func testDerivedParentRejectsCrossSeriesAndDistantReleaseDates() throws {
        let child = PokemonCatalogProviderSet(
            id: "swsh12tg",
            name: "Gallery Collection",
            cards: [],
            releaseDate: "2026-09-16",
            cardCount: .init(total: 1, official: 1),
            serie: .init(id: "swsh"),
            abbreviation: .init(official: "GAL")
        )
        let crossSeries = PokemonCatalogProviderSet(
            id: "swsh12",
            name: "Sword & Shield",
            cards: [],
            logo: "https://assets.tcgdex.net/en/swsh/swsh12/logo.png",
            releaseDate: "2026-09-16",
            cardCount: .init(total: 1, official: 1),
            serie: .init(id: "me"),
            abbreviation: .init(official: "SWS")
        )
        XCTAssertNil(
            PokemonCatalogBuilder.derivedParentProviderSetID(
                childID: child.id,
                providerSets: [child.id: child, crossSeries.id: crossSeries],
                childReleaseDate: child.releaseDate,
                childSeriesID: child.serie?.id
            )
        )

        let distant = PokemonCatalogProviderSet(
            id: "swsh12",
            name: "Sword & Shield",
            cards: [],
            logo: "https://assets.tcgdex.net/en/swsh/swsh12/logo.png",
            releaseDate: "2026-10-01",
            cardCount: .init(total: 1, official: 1),
            serie: .init(id: "swsh"),
            abbreviation: .init(official: "SWS")
        )
        XCTAssertNil(
            PokemonCatalogBuilder.derivedParentProviderSetID(
                childID: child.id,
                providerSets: [child.id: child, distant.id: distant],
                childReleaseDate: child.releaseDate,
                childSeriesID: child.serie?.id
            )
        )
    }

    func testConfiguredParentAlwaysOutranksDerivedParent() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "swsh12",
                    name: "Derived Parent",
                    code: "SWS",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/swsh/swsh12/001"],
                    logo: "https://assets.tcgdex.net/en/swsh/swsh12/logo.png",
                    seriesID: "swsh"
                ),
                .init(
                    id: "configured",
                    name: "Configured Parent",
                    code: "CFG",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/swsh/configured/001"],
                    logo: "https://assets.tcgdex.net/en/swsh/configured/logo.png",
                    seriesID: "swsh"
                ),
                .init(
                    id: "swsh12tg",
                    name: "Gallery Collection",
                    code: "GAL",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/swsh/swsh12tg/001"],
                    seriesID: "swsh"
                )
            ]
        )
        let result = try PokemonCatalogBuilder().build(
            .init(
                fixture: fixture,
                humanInputs: [
                    .init(
                        providerSetID: "swsh12tg",
                        recognitionKind: .expansion,
                        printedCode: "GAL",
                        parentProviderSetID: "configured"
                    )
                ],
                revision: 1,
                generatedAt: generatedAt
            )
        )
        let child = try XCTUnwrap(result.release.sets.first { $0.providerSetID == "swsh12tg" })
        XCTAssertEqual(child.parentProviderSetID, "configured")
        XCTAssertEqual(child.logoURL, "https://assets.tcgdex.net/en/swsh/configured/logo.png")
    }

    func testMissingProviderAbbreviationUsesValidOperatorFallback() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "sv99",
                    name: "Recorded Test Set",
                    code: nil,
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"]
                )
            ]
        )
        let input = PokemonCatalogHumanInput(
            providerSetID: "sv99",
            recognitionKind: .expansion,
            printedCode: " tst ",
            claimedOfficialCount: nil
        )

        let result = try PokemonCatalogBuilder().build(
            .init(
                fixture: fixture,
                humanInputs: [input],
                revision: 1,
                generatedAt: generatedAt
            )
        )

        XCTAssertEqual(result.release.sets.first?.printedCode, "TST")
        XCTAssertEqual(result.release.sets.first?.officialCount, 1)
    }

    func testMalformedProviderAbbreviationFailsClosedWithoutOverride() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "sv99",
                    name: "Recorded Test Set",
                    code: "TOOLONG",
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"]
                )
            ]
        )

        XCTAssertThrowsError(
            try PokemonCatalogBuilder().build(
                .init(
                    fixture: fixture,
                    humanInputs: [],
                    revision: 1,
                    generatedAt: generatedAt
                )
            )
        ) { error in
            guard case let PokemonCatalogBuildError.invalidProviderPrintedCode(id, value) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(id, "sv99")
            XCTAssertEqual(value, "TOOLONG")
        }
    }

    func testValidProviderCodeCannotBeSilentlyOverriddenByOperatorInput() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "sv99",
                    name: "Recorded Test Set",
                    code: "TST",
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"]
                )
            ]
        )
        let input = PokemonCatalogHumanInput(
            providerSetID: "sv99",
            recognitionKind: .expansion,
            printedCode: "OLD",
            claimedOfficialCount: 1
        )

        XCTAssertThrowsError(
            try PokemonCatalogBuilder().build(
                .init(fixture: fixture, humanInputs: [input], revision: 1, generatedAt: generatedAt)
            )
        ) { error in
            guard case let PokemonCatalogBuildError.providerPrintedCodeConflict(id, human, provider) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(id, "sv99")
            XCTAssertEqual(human, "OLD")
            XCTAssertEqual(provider, "TST")
        }
    }

    func testActiveProviderCodeDriftFailsEvenWhenLegacyInputAgreesWithActiveCode() throws {
        let initialFixture = providerFixture(
            sets: [
                .init(
                    id: "sv99",
                    name: "Recorded Test Set",
                    code: "TST",
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"]
                )
            ]
        )
        let initial = try PokemonCatalogBuilder().build(
            .init(
                fixture: initialFixture,
                humanInputs: [],
                revision: 1,
                generatedAt: generatedAt
            )
        )
        let driftFixture = providerFixture(
            sets: [
                .init(
                    id: "sv99",
                    name: "Recorded Test Set",
                    code: "NEW",
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"]
                )
            ]
        )
        let legacyInput = PokemonCatalogHumanInput(
            providerSetID: "sv99",
            recognitionKind: .expansion,
            printedCode: "TST",
            claimedOfficialCount: 1
        )

        XCTAssertThrowsError(
            try PokemonCatalogBuilder().build(
                .init(
                    fixture: driftFixture,
                    activeRelease: initial.release,
                    humanInputs: [legacyInput],
                    revision: 2,
                    generatedAt: generatedAt
                )
            )
        ) { error in
            guard case let PokemonCatalogBuildError.providerPrintedCodeDrift(id, active, provider) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(id, "sv99")
            XCTAssertEqual(active, "TST")
            XCTAssertEqual(provider, "NEW")
        }
    }

    func testActiveDescriptorPreservesScannerAuthorityWhileRefreshingPresentationMetadata() throws {
        let initialFixture = providerFixture(
            sets: [
                .init(
                    id: "sv99",
                    name: "Recorded Test Set",
                    code: "TST",
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"]
                )
            ]
        )
        let initial = try PokemonCatalogBuilder().build(
            .init(fixture: initialFixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
        )
        let enrichedFixture = providerFixture(
            sets: [
                .init(
                    id: "sv99",
                    name: "Renamed Recorded Test Set",
                    code: "TST",
                    releaseDate: "2026-09-19",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"],
                    logo: "https://assets.tcgdex.net/en/sv/sv99/logo.png"
                )
            ]
        )

        let result = try PokemonCatalogBuilder().build(
            .init(
                fixture: enrichedFixture,
                activeRelease: initial.release,
                humanInputs: [],
                revision: 2,
                generatedAt: generatedAt
            )
        )
        let descriptor = try XCTUnwrap(result.release.sets.first)
        XCTAssertEqual(descriptor.printedCode, "TST")
        XCTAssertEqual(descriptor.officialCount, 1)
        XCTAssertTrue(descriptor.scanEnabled)
        XCTAssertEqual(descriptor.releaseOrder, initial.release.sets.first?.releaseOrder)
        XCTAssertEqual(descriptor.displayName, "Renamed Recorded Test Set")
        XCTAssertEqual(descriptor.releaseDate, "2026-09-19")
        XCTAssertEqual(descriptor.logoURL, "https://assets.tcgdex.net/en/sv/sv99/logo.png")
        XCTAssertEqual(result.report.changedProviderSetIDs, ["sv99"])
    }

    func testProviderContentFingerprintMakesContentChangesVisibleToReleaseDiff() throws {
        let initialFixture = providerFixture(
            sets: [
                .init(
                    id: "sv99",
                    name: "Recorded Test Set",
                    code: "TST",
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"]
                )
            ]
        )
        let initial = try PokemonCatalogBuilder().build(
            .init(fixture: initialFixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
        )
        let contentChangedFixture = providerFixture(
            sets: [
                .init(
                    id: "sv99",
                    name: "Recorded Test Set",
                    code: "TST",
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/002"]
                )
            ]
        )

        let result = try PokemonCatalogBuilder().build(
            .init(
                fixture: contentChangedFixture,
                activeRelease: initial.release,
                humanInputs: [],
                revision: 2,
                generatedAt: generatedAt
            )
        )

        let oldDescriptor = try XCTUnwrap(initial.release.sets.first)
        let newDescriptor = try XCTUnwrap(result.release.sets.first)
        XCTAssertEqual(newDescriptor.printedCode, oldDescriptor.printedCode)
        XCTAssertEqual(newDescriptor.officialCount, oldDescriptor.officialCount)
        XCTAssertEqual(newDescriptor.recognitionKind, oldDescriptor.recognitionKind)
        XCTAssertEqual(newDescriptor.scanEnabled, oldDescriptor.scanEnabled)
        XCTAssertEqual(newDescriptor.releaseOrder, oldDescriptor.releaseOrder)
        XCTAssertNotEqual(newDescriptor.providerFingerprint, oldDescriptor.providerFingerprint)
        XCTAssertNotNil(oldDescriptor.providerAcquisitionFingerprint)
        XCTAssertEqual(newDescriptor.providerAcquisitionFingerprint, oldDescriptor.providerAcquisitionFingerprint)
        XCTAssertEqual(result.report.changedProviderSetIDs, ["sv99"])
        XCTAssertEqual(result.report.changeClass, .contentOnly)
        XCTAssertEqual(result.report.contentChangedProviderSetIDs, ["sv99"])
    }

    func testProviderFinishEvidenceChangesRequirePublicationReview() throws {
        let fixture = try load(PokemonCatalogProviderFixture.self, named: "recorded-provider")
        let input = try load(PokemonCatalogHumanInputFile.self, named: "catalog-input")
        let builder = PokemonCatalogBuilder()
        let first = try builder.build(.init(fixture: fixture, humanInputs: input.sets, revision: 1, generatedAt: generatedAt))
        let card = try XCTUnwrap(fixture.cards.first)
        let changed = PokemonCatalogProviderCard(id: card.id, localID: card.localID, name: card.name,
            image: card.image, setID: card.setID, variants: card.variants, variantsDetailed: card.variantsDetailed,
            hasPlainHoloLane: !card.hasPlainHoloLane, hasPlainReverseLane: card.hasPlainReverseLane)
        let updated = PokemonCatalogProviderFixture(directory: fixture.directory, sets: fixture.sets,
            cards: fixture.cards.map { $0.id == card.id ? changed : $0 }, secondary: fixture.secondary)
        let next = try builder.build(.init(fixture: updated, activeRelease: first.release, humanInputs: input.sets,
            revision: 2, generatedAt: generatedAt))
        XCTAssertEqual(next.release.sets.first?.providerFingerprint, first.release.sets.first?.providerFingerprint)
        XCTAssertNotEqual(next.release.sets.first?.providerAcquisitionFingerprint, first.release.sets.first?.providerAcquisitionFingerprint)
        XCTAssertEqual(next.report.changeClass, .authority)
        XCTAssertEqual(next.report.authorityChangedProviderSetIDs, ["sv99"])
        XCTAssertNoThrow(try PokemonCatalogCandidateValidator.validate(next, against: first.release))
    }

    func testFirstFingerprintPopulationIsProtectedBaselineMigration() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "sv99",
                    name: "Recorded Test Set",
                    code: "TST",
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"]
                )
            ]
        )
        let legacyRelease = PokemonCatalogRelease(
            revision: 1,
            generatedAt: generatedAt,
            sets: [descriptor(providerID: "sv99", code: "TST", count: 1)]
        )
        let result = try PokemonCatalogBuilder().build(
            .init(
                fixture: fixture,
                activeRelease: legacyRelease,
                humanInputs: [],
                revision: 2,
                generatedAt: generatedAt
            )
        )

        XCTAssertEqual(result.report.changeClass, .baselineMigration)
        XCTAssertEqual(result.report.baselineFingerprintProviderSetIDs, ["sv99"])
        XCTAssertTrue(result.report.authorityChangedProviderSetIDs.isEmpty)
    }

    func testAuthorityChangesNeverUseAutomaticContentLane() {
        let old = descriptor(providerID: "sv99", code: "TST", count: 1)
        let changed = PokemonCatalogSetDescriptor(
            providerSetID: old.providerSetID,
            displayName: old.displayName,
            releaseDate: old.releaseDate,
            releaseOrder: old.releaseOrder,
            recognitionKind: old.recognitionKind,
            printedCode: old.printedCode,
            officialCount: 2,
            printedPrefix: old.printedPrefix,
            catalogLocalIDPrefix: old.catalogLocalIDPrefix,
            localIDPadWidth: old.localIDPadWidth,
            scanEnabled: old.scanEnabled,
            logoURL: old.logoURL,
            symbolURL: old.symbolURL,
            providerFingerprint: old.providerFingerprint,
            rulesVersion: old.rulesVersion,
            membershipRecognition: old.membershipRecognition
        )

        XCTAssertEqual(
            PokemonCatalogChangeClassifier.classify(previous: old, current: changed),
            .authority
        )
    }

    func testCanonicalProviderFingerprintIsOrderIndependentAndIncludesRelevantDetail() throws {
        let firstBrief = PokemonCatalogProviderCardBrief(
            id: "sv99-002", localID: "002", name: "Second", image: "https://img/002"
        )
        let secondBrief = PokemonCatalogProviderCardBrief(
            id: "sv99-001", localID: "001", name: "First", image: "https://img/001"
        )
        let count = PokemonCatalogProviderCardCount(
            total: 2, official: 2, normal: 2, reverse: 0, holo: 0, firstEd: 0
        )
        let variants = PokemonCatalogProviderVariants(
            firstEdition: false, holo: true, normal: true, reverse: false, wPromo: false
        )
        let detailed = PokemonCatalogProviderDetailedVariant(
            type: "reverse", subtype: "", stamp: ["staff", "set"], foil: "cosmos",
            size: "normal", variantID: "v2", languages: ["en", "ja"]
        )
        let details: [String: PokemonCatalogProviderCard] = [
            "sv99-001": .init(
                id: "sv99-001", localID: "001", name: "First", image: "detail-image",
                setID: "sv99", variants: variants, variantsDetailed: [detailed]
            ),
            "sv99-002": .init(
                id: "sv99-002", localID: "002", name: "Second", image: nil,
                setID: "sv99", variants: variants, variantsDetailed: [detailed]
            )
        ]
        let set = PokemonCatalogProviderSet(
            id: "sv99", name: "Set", cards: [firstBrief, secondBrief],
            logo: "https://img/logo.png",
            symbol: "https://img/symbol.png",
            releaseDate: "2026-09-20",
            tcgOnline: "irrelevant", cardCount: count
        )
        let shuffledSet = PokemonCatalogProviderSet(
            id: "sv99", name: "Set", cards: [secondBrief, firstBrief],
            logo: "https://img/logo.png",
            symbol: "https://img/symbol.png",
            releaseDate: "2026-09-20",
            tcgOnline: "changed-but-irrelevant", cardCount: count
        )

        let first = try XCTUnwrap(PokemonCatalogProviderFingerprint.v1(
            providerSet: set,
            cardDetails: details
        ))
        let shuffled = try XCTUnwrap(PokemonCatalogProviderFingerprint.v1(
            providerSet: shuffledSet,
            cardDetails: details
        ))
        XCTAssertEqual(first, shuffled)

        let changedMetadata = PokemonCatalogProviderSet(
            id: "sv99", name: "Set (corrected)", cards: [firstBrief, secondBrief],
            logo: "https://img/logo-corrected.png",
            symbol: "https://img/symbol-corrected.png",
            releaseDate: "2026-09-21",
            tcgOnline: "irrelevant", cardCount: count
        )
        XCTAssertNotEqual(
            first,
            try XCTUnwrap(PokemonCatalogProviderFingerprint.v1(
                providerSet: changedMetadata,
                cardDetails: details
            ))
        )

        let changedDetail = details.merging([
            "sv99-001": .init(
                id: "sv99-001", localID: "001", name: "First", image: "detail-image",
                setID: "sv99", variants: .init(
                    firstEdition: false, holo: true, normal: true, reverse: true, wPromo: false
                ), variantsDetailed: [detailed]
            )
        ]) { _, newest in newest }
        XCTAssertNotEqual(
            first,
            try XCTUnwrap(PokemonCatalogProviderFingerprint.v1(
                providerSet: set,
                cardDetails: changedDetail
            ))
        )

        let changedCount = PokemonCatalogProviderSet(
            id: "sv99", name: "Set", cards: [firstBrief, secondBrief],
            tcgOnline: "irrelevant",
            cardCount: .init(total: 3, official: 2, normal: 3, reverse: 0, holo: 0, firstEd: 0)
        )
        XCTAssertNotEqual(
            first,
            try XCTUnwrap(PokemonCatalogProviderFingerprint.v1(
                providerSet: changedCount,
                cardDetails: details
            ))
        )
    }

    func testAutomaticReleaseOrdersUseDateThenProviderIDWithoutRenumberingActiveSets() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "later",
                    name: "Later",
                    code: "LAT",
                    releaseDate: "2026-09-20",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/later/001"]
                ),
                .init(
                    id: "earlier",
                    name: "Earlier",
                    code: "EAR",
                    releaseDate: "2026-09-19",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/earlier/001"]
                )
            ]
        )
        let result = try PokemonCatalogBuilder().build(
            .init(
                fixture: fixture,
                humanInputs: [],
                revision: 1,
                generatedAt: generatedAt
            )
        )

        let orders = Dictionary(uniqueKeysWithValues: result.release.sets.map {
            ($0.providerSetID, $0.releaseOrder)
        })
        XCTAssertEqual(orders["earlier"], 0)
        XCTAssertEqual(orders["later"], 1)
    }

    func testWholeCandidateCollisionIsRejectedAfterAllDescriptorsAreBuilt() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "first",
                    name: "First",
                    code: "SAM",
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/first/001"]
                ),
                .init(
                    id: "second",
                    name: "Second",
                    code: "SAM",
                    releaseDate: "2026-09-19",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/second/001"]
                )
            ]
        )

        XCTAssertThrowsError(
            try PokemonCatalogBuilder().build(
                .init(
                    fixture: fixture,
                    humanInputs: [],
                    revision: 1,
                    generatedAt: generatedAt
                )
            )
        ) { error in
            guard case PokemonCatalogReleaseValidator.ValidationError.duplicatePrintedCode = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testNotScannableSameCodeCoexistsWithExpansionWithoutEnteringExpansionNamespace() throws {
        let release = PokemonCatalogRelease(
            revision: 1,
            generatedAt: generatedAt,
            sets: [
                descriptor(providerID: "30th", code: "30C", count: 128),
                PokemonCatalogSetDescriptor(
                    providerSetID: "30th-c",
                    displayName: "30th Classic Collection",
                    releaseDate: "2026-09-16",
                    releaseOrder: 23,
                    recognitionKind: .notScannable,
                    printedCode: "30C",
                    officialCount: nil,
                    printedPrefix: nil,
                    catalogLocalIDPrefix: nil,
                    localIDPadWidth: nil,
                    scanEnabled: false,
                    logoURL: nil,
                    symbolURL: nil
                )
            ]
        )

        XCTAssertNoThrow(try PokemonCatalogReleaseValidator.validate(release))
    }

    func testArtworkResolverAcceptsOnlyImageMIMEAndTriesEnglishThenUniversal() async throws {
        let resolver = PokemonCatalogTCGdexArtworkResolver { request in
            let url = try XCTUnwrap(request.url)
            let isUniversal = url.path.hasPrefix("/univ/")
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: url,
                    statusCode: isUniversal ? 200 : 200,
                    httpVersion: nil,
                    headerFields: [
                        "Content-Type": isUniversal ? "image/png" : "text/html"
                    ]
                )
            )
            return (Data([0]), response)
        }

        let result = await resolver.resolve(
            seriesID: "me",
            setID: "30th",
            kind: .logo
        )

        XCTAssertEqual(result, "https://assets.tcgdex.net/univ/me/30th/logo.png")
    }

    func testSecondaryMatcherDisambiguatesParentAndSubsetSharingCodeAndDate() {
        let parent = secondaryTestProviderSet(
            id: "30th",
            name: "30th Celebration",
            total: 161,
            official: 128
        )
        let subset = secondaryTestProviderSet(
            id: "30th-c",
            name: "30th Celebration Classic Collection",
            total: 30,
            official: 30
        )
        let candidates = [
            PokemonCatalogSecondarySet(
                id: "me55",
                name: "30th Celebration",
                ptcgoCode: "30C",
                releaseDate: "2026/09/16",
                printedTotal: 128,
                total: 161
            ),
            PokemonCatalogSecondarySet(
                id: "me55c",
                name: "30th Celebration Classic Collection",
                ptcgoCode: "30C",
                releaseDate: "2026/09/16",
                printedTotal: 30,
                total: 30
            )
        ]

        XCTAssertEqual(
            PokemonCatalogSecondarySetMatcher.match(
                tcgdex: parent,
                directoryRow: secondaryTestDirectoryRow(parent),
                candidates: candidates
            ),
            .matched(candidates[0])
        )
        XCTAssertEqual(
            PokemonCatalogSecondarySetMatcher.match(
                tcgdex: subset,
                directoryRow: secondaryTestDirectoryRow(subset),
                candidates: candidates
            ),
            .matched(candidates[1])
        )
    }

    func testSecondaryMatcherDiscardsAmbiguousCandidates() {
        let providerSet = secondaryTestProviderSet(
            id: "future",
            name: "Future Set",
            total: 30,
            official: 30
        )
        let candidates = [
            PokemonCatalogSecondarySet(
                id: "one",
                name: "Different One",
                ptcgoCode: "30C",
                releaseDate: "2026-09-16",
                total: 30
            ),
            PokemonCatalogSecondarySet(
                id: "two",
                name: "Different Two",
                ptcgoCode: "30C",
                releaseDate: "2026-09-16",
                total: 30
            )
        ]

        XCTAssertEqual(
            PokemonCatalogSecondarySetMatcher.match(
                tcgdex: providerSet,
                directoryRow: secondaryTestDirectoryRow(providerSet),
                candidates: candidates
            ),
            .ambiguous(["one", "two"])
        )
    }

    func testSecondaryMatcherIgnoresPrintedTotalWhenOfficialCountIsZero() {
        let providerSet = secondaryTestProviderSet(
            id: "future-c",
            name: "Future Classic Collection",
            total: 30,
            official: 0
        )
        let candidate = PokemonCatalogSecondarySet(
            id: "future",
            name: "Unrelated Name",
            ptcgoCode: "FTR",
            releaseDate: "2026-09-16",
            printedTotal: 0,
            total: nil
        )

        XCTAssertEqual(
            PokemonCatalogSecondarySetMatcher.match(
                tcgdex: providerSet,
                directoryRow: secondaryTestDirectoryRow(providerSet),
                candidates: [candidate]
            ),
            .none
        )
    }

    func testSecondaryCardMatcherResolvesLegendHalvesAndSuffixedReprints() {
        let tcgdexCards = [
            PokemonCatalogProviderCardBrief(
                id: "me55c-019",
                localID: "019",
                name: "Darkrai & Cresselia LEGEND"
            ),
            PokemonCatalogProviderCardBrief(
                id: "me55c-020",
                localID: "020",
                name: "Darkrai & Cresselia LEGEND"
            ),
            PokemonCatalogProviderCardBrief(
                id: "me55c-022",
                localID: "022",
                name: "Palkia"
            ),
            PokemonCatalogProviderCardBrief(
                id: "me55c-001",
                localID: "001",
                name: "Pikachu"
            )
        ]
        let secondaryCards = [
            PokemonCatalogSecondaryCard(number: "99", name: "Darkrai & Cresselia LEGEND"),
            PokemonCatalogSecondaryCard(number: "100", name: "Darkrai & Cresselia LEGEND"),
            PokemonCatalogSecondaryCard(number: "106m", name: "Palkia LV.X"),
            PokemonCatalogSecondaryCard(number: "4", name: "Pikachu")
        ]

        let matches = PokemonCatalogSecondaryCardMatcher.match(
            tcgdexCards: tcgdexCards,
            secondaryCards: secondaryCards
        )

        XCTAssertEqual(matches.count, 4)
        XCTAssertEqual(matches["me55c-019"]?.number, "99")
        XCTAssertEqual(matches["me55c-020"]?.number, "100")
        XCTAssertEqual(matches["me55c-022"]?.number, "106m")
        XCTAssertEqual(matches["me55c-001"]?.number, "4")
    }

    func testSecondaryCardMatcherReturnsEmptyOnCountMismatch() {
        let tcgdexCards = [
            PokemonCatalogProviderCardBrief(id: "set-001", localID: "001", name: "Alpha")
        ]
        let secondaryCards = [
            PokemonCatalogSecondaryCard(number: "1", name: "Alpha"),
            PokemonCatalogSecondaryCard(number: "2", name: "Beta")
        ]

        XCTAssertTrue(
            PokemonCatalogSecondaryCardMatcher.match(
                tcgdexCards: tcgdexCards,
                secondaryCards: secondaryCards
            ).isEmpty
        )
    }

    func testSecondaryCardMatcherDiscardsAmbiguousNameGroups() {
        let tcgdexCards = [
            PokemonCatalogProviderCardBrief(id: "set-001", localID: "001", name: "Twin"),
            PokemonCatalogProviderCardBrief(id: "set-002", localID: "002", name: "Twin"),
            PokemonCatalogProviderCardBrief(id: "set-003", localID: "003", name: "Unique")
        ]
        let secondaryCards = [
            PokemonCatalogSecondaryCard(number: "1", name: "Twin"),
            PokemonCatalogSecondaryCard(number: "2", name: "Unique"),
            PokemonCatalogSecondaryCard(number: "3", name: "Other")
        ]

        let matches = PokemonCatalogSecondaryCardMatcher.match(
            tcgdexCards: tcgdexCards,
            secondaryCards: secondaryCards
        )

        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches["set-003"]?.number, "2")
        XCTAssertNil(matches["set-001"])
        XCTAssertNil(matches["set-002"])
    }

    func testArtworkEnricherPublishesMatchedPerCardArtworkAfterSampleProbe() async throws {
        let resolver = PokemonCatalogTCGdexArtworkResolver { request in
            let url = try XCTUnwrap(request.url)
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: url,
                    statusCode: 404,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/png"]
                )
            )
            return (Data(), response)
        }
        let probe = PokemonCatalogArtworkProbe { request in
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/png"]
                )
            )
            return (Data([1]), response)
        }
        let providerSet = PokemonCatalogProviderSet(
            id: "future",
            name: "Future Set",
            cards: [
                .init(id: "future-001", localID: "001", name: "Pikachu"),
                .init(id: "future-002", localID: "002", name: "Palkia")
            ],
            releaseDate: "2026-09-16",
            cardCount: .init(total: 2, official: 2),
            serie: .init(id: "sv"),
            abbreviation: .init(official: "FTR")
        )
        let candidate = PokemonCatalogSecondarySet(
            id: "secondary-future",
            name: "Future Set",
            ptcgoCode: "FTR",
            releaseDate: "2026/09/16",
            printedTotal: 2,
            total: 2,
            logoURL: "https://images.scrydex.com/pokemon/future-logo/logo",
            symbolURL: "https://images.scrydex.com/pokemon/future-symbol/symbol"
        )
        let secondaryCards = [
            PokemonCatalogSecondaryCard(
                number: "4",
                name: "Pikachu",
                thumbnailURL: "https://images.scrydex.com/pokemon/future-4/small",
                imageURL: "https://images.scrydex.com/pokemon/future-4/large"
            ),
            PokemonCatalogSecondaryCard(
                number: "106m",
                name: "Palkia LV.X",
                thumbnailURL: "https://images.scrydex.com/pokemon/future-106m/small",
                imageURL: "https://images.scrydex.com/pokemon/future-106m/large"
            )
        ]

        let result = await PokemonCatalogArtworkEnricher(
            artworkResolver: resolver,
            secondaryArtworkProbe: probe,
            secondaryCandidates: [candidate],
            secondaryCardArtworkLoader: { _, _ in secondaryCards }
        ).enrich(
            providerSet,
            directoryRow: .init(
                id: "future",
                name: "Future Set",
                cardCount: .init(total: 2, official: 2),
                releaseDate: "2026-09-16"
            )
        )

        XCTAssertEqual(result.providerSet.resolvedCardArtworkByLocalID?.count, 2)
        XCTAssertEqual(
            result.providerSet.resolvedCardArtworkByLocalID?["002"]?.image,
            "https://images.scrydex.com/pokemon/future-106m/large"
        )
        XCTAssertEqual(
            result.providerSet.resolvedArtworkSource,
            "logo:secondary:secondary-future;symbol:secondary:secondary-future;cards:secondary:secondary-future:001,002"
        )
    }

    func testArtworkEnricherMatchesFullSetButPublishesOnlyMissingCards() async throws {
        let probe = PokemonCatalogArtworkProbe { request in
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/png"]
                )
            )
            return (Data([1]), response)
        }
        let briefs = (1...10).map { number in
            PokemonCatalogProviderCardBrief(
                id: String(format: "future-%03d", number),
                localID: String(format: "%03d", number),
                name: "Card \(number)",
                image: number < 10
                    ? "https://assets.tcgdex.net/en/future/future/\(number)"
                    : nil
            )
        }
        let providerSet = PokemonCatalogProviderSet(
            id: "future",
            name: "Future Set",
            cards: briefs,
            releaseDate: "2026-09-16",
            cardCount: .init(total: 10, official: 10),
            abbreviation: .init(official: "FTR")
        )
        let candidate = PokemonCatalogSecondarySet(
            id: "secondary-future",
            name: "Future Set",
            ptcgoCode: "FTR",
            releaseDate: "2026/09/16",
            total: 10
        )
        let secondaryCards = (1...10).map { number in
            PokemonCatalogSecondaryCard(
                number: String(number),
                name: "Card \(number)",
                thumbnailURL: "https://images.scrydex.com/pokemon/card-\(number)/small",
                imageURL: "https://images.scrydex.com/pokemon/card-\(number)/large"
            )
        }

        let result = await PokemonCatalogArtworkEnricher(
            secondaryArtworkProbe: probe,
            secondaryCandidates: [candidate],
            secondaryCardArtworkLoader: { _, _ in secondaryCards }
        ).enrich(
            providerSet,
            directoryRow: .init(
                id: "future",
                name: "Future Set",
                cardCount: .init(total: 10, official: 10),
                releaseDate: "2026-09-16"
            )
        )

        XCTAssertEqual(result.providerSet.resolvedCardArtworkByLocalID?.count, 1)
        XCTAssertEqual(
            result.providerSet.resolvedCardArtworkByLocalID?["010"]?.image,
            "https://images.scrydex.com/pokemon/card-10/large"
        )
        XCTAssertNil(result.providerSet.resolvedCardArtworkByLocalID?["001"])
        XCTAssertEqual(result.providerSet.resolvedArtworkSource,
                       "cards:secondary:secondary-future:010")
    }

    func testExactDetailArtworkPrecedesSecondaryArtwork() async throws {
        let providerSet = PokemonCatalogProviderSet(
            id: "future",
            name: "Future Set",
            cards: [.init(id: "future-001", localID: "001", name: "Pikachu")],
            releaseDate: "2026-09-16",
            cardCount: .init(total: 1, official: 1),
            abbreviation: .init(official: "FTR")
        )
        let detail = PokemonCatalogProviderCard(
            id: "future-001",
            localID: "001",
            name: "Pikachu",
            image: "https://assets.tcgdex.net/en/future/future/001",
            setID: "future"
        )
        let result = await PokemonCatalogArtworkEnricher(
            secondaryCandidates: [
                .init(
                    id: "secondary-future",
                    name: "Future Set",
                    ptcgoCode: "FTR",
                    releaseDate: "2026/09/16",
                    total: 1
                )
            ],
            secondaryCardArtworkLoader: { _, _ in
                XCTFail("Secondary artwork should not load when exact detail has an image")
                return []
            }
        ).enrich(
            providerSet,
            cardDetails: [detail.id: detail],
            directoryRow: .init(
                id: "future",
                name: "Future Set",
                cardCount: .init(total: 1, official: 1),
                releaseDate: "2026-09-16"
            )
        )

        XCTAssertEqual(
            result.providerSet.resolvedCardArtworkByLocalID?["001"]?.image,
            "https://assets.tcgdex.net/en/future/future/001/high.png"
        )
        XCTAssertEqual(
            result.providerSet.resolvedArtworkSource,
            "cards:tcgdexDetail:001"
        )
    }

    func testSetBriefArtworkIsPreservedWhenExactDetailDiffers() async {
        let briefImage = "https://assets.tcgdex.net/en/future/future/001"
        let providerSet = PokemonCatalogProviderSet(
            id: "future",
            name: "Future Set",
            cards: [.init(
                id: "future-001",
                localID: "001",
                name: "Pikachu",
                image: briefImage
            )],
            releaseDate: "2026-09-16",
            cardCount: .init(total: 1, official: 1),
            abbreviation: .init(official: "FTR")
        )
        let detail = PokemonCatalogProviderCard(
            id: "future-001",
            localID: "001",
            name: "Pikachu",
            image: "https://assets.tcgdex.net/en/future/future/alternate",
            setID: "future"
        )

        let result = await PokemonCatalogArtworkEnricher().enrich(
            providerSet,
            cardDetails: [detail.id: detail],
            directoryRow: .init(
                id: "future",
                name: "Future Set",
                cardCount: .init(total: 1, official: 1),
                releaseDate: "2026-09-16"
            )
        )

        XCTAssertEqual(result.providerSet.cards.first?.image, briefImage)
        XCTAssertNil(result.providerSet.resolvedCardArtworkByLocalID)
        XCTAssertNil(result.providerSet.resolvedArtworkSource)
    }

    func testBuilderPublishesAlreadyFetchedDetailArtworkWithItsProvenance() throws {
        let brief = PokemonCatalogProviderCardBrief(
            id: "future-001",
            localID: "001",
            name: "Toxel",
            image: nil
        )
        let detailImage = "https://assets.tcgdex.net/en/sv/future/001"
        let fixture = PokemonCatalogProviderFixture(
            directory: [
                .init(
                    id: "future",
                    name: "Future Set",
                    cardCount: .init(total: 1, official: 1),
                    releaseDate: "2026-09-16"
                )
            ],
            sets: [
                .init(
                    id: "future",
                    name: "Future Set",
                    cards: [brief],
                    releaseDate: "2026-09-16",
                    cardCount: .init(total: 1, official: 1),
                    serie: .init(id: "sv"),
                    abbreviation: .init(official: "FTR")
                )
            ],
            cards: [
                .init(
                    id: brief.id,
                    localID: brief.localID,
                    name: brief.name,
                    image: detailImage,
                    setID: "future"
                )
            ]
        )

        let result = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
        )
        let summary = try XCTUnwrap(result.snapshot.checklists["future"]?.first)
        let descriptor = try XCTUnwrap(result.release.sets.first { $0.providerSetID == "future" })
        let artwork = try XCTUnwrap(descriptor.cardArtwork?.first)

        XCTAssertEqual(summary.imageURL, detailImage)
        XCTAssertEqual(artwork.thumbnailURL, detailImage + "/low.png")
        XCTAssertEqual(artwork.imageURL, detailImage + "/high.png")
        XCTAssertEqual(
            result.report.sets.first?.artworkSource,
            "cards:tcgdexDetail:001"
        )
    }

    func testArtworkEnricherDoesNotPublishPerCardArtworkWhenSampleProbeFails() async throws {
        let probe = PokemonCatalogArtworkProbe { request in
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 404,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/png"]
                )
            )
            return (Data([1]), response)
        }
        let providerSet = PokemonCatalogProviderSet(
            id: "future",
            name: "Future Set",
            cards: [.init(id: "future-001", localID: "001", name: "Pikachu")],
            releaseDate: "2026-09-16",
            cardCount: .init(total: 1, official: 1),
            abbreviation: .init(official: "FTR")
        )
        let candidate = PokemonCatalogSecondarySet(
            id: "secondary-future",
            name: "Future Set",
            ptcgoCode: "FTR",
            releaseDate: "2026/09/16",
            total: 1
        )
        let result = await PokemonCatalogArtworkEnricher(
            secondaryArtworkProbe: probe,
            secondaryCandidates: [candidate],
            secondaryCardArtworkLoader: { _, _ in [
                PokemonCatalogSecondaryCard(
                    number: "4",
                    name: "Pikachu",
                    thumbnailURL: "https://images.scrydex.com/pokemon/future-4/small",
                    imageURL: "https://images.scrydex.com/pokemon/future-4/large"
                )
            ] }
        ).enrich(
            providerSet,
            directoryRow: .init(
                id: "future",
                name: "Future Set",
                cardCount: .init(total: 1, official: 1),
                releaseDate: "2026-09-16"
            )
        )

        XCTAssertNil(result.providerSet.resolvedCardArtworkByLocalID)
    }

    func testArtworkEnricherRecordsIndependentSourcesForLogoSymbolAndCardArt() async throws {
        let resolver = PokemonCatalogTCGdexArtworkResolver { request in
            let url = try XCTUnwrap(request.url)
            let isLogo = url.path.hasSuffix("/logo.png")
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: url,
                    statusCode: isLogo ? 200 : 404,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/png"]
                )
            )
            return (isLogo ? Data([1]) : Data(), response)
        }
        let probe = PokemonCatalogArtworkProbe { request in
            let url = try XCTUnwrap(request.url)
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/png"]
                )
            )
            return (Data([1]), response)
        }
        let providerSet = PokemonCatalogProviderSet(
            id: "future",
            name: "Future Set",
            cards: [
                .init(
                    id: "future-001",
                    localID: "001",
                    name: "Future Card",
                    image: nil
                )
            ],
            releaseDate: "2026-09-16",
            cardCount: .init(total: 1, official: 1),
            serie: .init(id: "sv"),
            abbreviation: .init(official: "FTR")
        )
        let candidate = PokemonCatalogSecondarySet(
            id: "secondary-future",
            name: "Future Set",
            ptcgoCode: "FTR",
            releaseDate: "2026/09/16",
            printedTotal: 1,
            total: 1,
            logoURL: "https://images.scrydex.com/pokemon/future-logo/logo",
            symbolURL: "https://images.scrydex.com/pokemon/future-symbol/symbol",
            cardArtworkURLs: ["https://images.scrydex.com/pokemon/future-card/large"]
        )
        let result = await PokemonCatalogArtworkEnricher(
            artworkResolver: resolver,
            secondaryArtworkProbe: probe,
            secondaryCandidates: [candidate]
        ).enrich(
            providerSet,
            directoryRow: .init(
                id: "future",
                name: "Future Set",
                cardCount: .init(total: 1, official: 1),
                releaseDate: "2026-09-16"
            )
        )

        XCTAssertEqual(
            result.providerSet.resolvedArtworkSource,
            "logo:tcgdexProbe;symbol:secondary:secondary-future;card:secondary:secondary-future"
        )
        XCTAssertEqual(result.providerSet.resolvedCardArtworkURLs, candidate.cardArtworkURLs)
    }

    func testArtworkProbeRejectsNonSuccessStatusEvenWithImageContentType() async throws {
        let probe = PokemonCatalogArtworkProbe { request in
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 404,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/png"]
                )
            )
            return (Data([0]), response)
        }

        let accepted = await probe.accepts(URL(string: "https://images.example/logo")!)
        XCTAssertFalse(accepted)
    }

    func testArtworkProbeRejectsEmptyBody() async throws {
        let probe = PokemonCatalogArtworkProbe { request in
            let response = try XCTUnwrap(
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "image/png"]
                )
            )
            return (Data(), response)
        }

        let accepted = await probe.accepts(URL(string: "https://images.example/logo")!)
        XCTAssertFalse(accepted)
    }

    func testZeroOfficialCountSubsetIsAdmittedAsNotScannableWithoutAbortingTheBuild() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "30th-c",
                    name: "30th Celebration Classic Collection",
                    code: "30C",
                    releaseDate: "2026-09-16",
                    imageURLs: [
                        "https://assets.tcgdex.net/en/me/30th-c/001",
                        "https://assets.tcgdex.net/en/me/30th-c/002",
                        "https://assets.tcgdex.net/en/me/30th-c/003"
                    ],
                    seriesID: "me",
                    officialCount: 0,
                    totalCount: 30
                ),
                .init(
                    id: "sv99",
                    name: "Ordinary Expansion",
                    code: "TST",
                    releaseDate: "2026-09-18",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"]
                )
            ]
        )

        let result = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
        )
        let subset = try XCTUnwrap(result.release.sets.first { $0.providerSetID == "30th-c" })
        XCTAssertEqual(subset.recognitionKind, .notScannable)
        XCTAssertFalse(subset.scanEnabled)
        XCTAssertNil(subset.printedCode)
        XCTAssertNil(subset.officialCount)
        XCTAssertEqual(result.release.sets.count, 2)
    }

    func testOperatorCanAddVerifiedMembershipToExistingClassicCollection() throws {
        let fixture = providerFixture(sets: [
            .init(
                id: "30th-c",
                name: "30th Celebration Classic Collection",
                code: "30C",
                releaseDate: "2026-09-16",
                imageURLs: ["https://assets.tcgdex.net/en/me/30th-c/001"],
                seriesID: "me",
                officialCount: 0,
                totalCount: 1
            )
        ])
        let initial = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
        )
        XCTAssertNil(initial.release.sets.first?.membershipRecognition)

        let membership = PokemonCatalogMembershipRecognition(members: [
            .init(
                providerCardID: "30th-c-001",
                canonicalName: "card 001",
                printedLocalID: "58",
                printedDenominator: 102
            )
        ])
        let input = PokemonCatalogHumanInput(
            providerSetID: "30th-c",
            recognitionKind: .notScannable,
            displayName: "30th Celebration Classic Collection",
            releaseDate: "2026-09-16",
            scanEnabled: false,
            membershipRecognition: membership
        )
        let updated = try PokemonCatalogBuilder().build(
            .init(
                fixture: fixture,
                activeRelease: initial.release,
                humanInputs: [input],
                revision: 2,
                generatedAt: generatedAt
            )
        )

        XCTAssertEqual(updated.release.sets.first?.membershipRecognition, membership)
        XCTAssertEqual(
            PokemonCatalogChangeClassifier.classify(
                previousRelease: initial.release,
                currentRelease: updated.release
            ).changeClass,
            .authority
        )
    }

    func testRevision11ExplicitMembershipCorrectionReplacesRevision10AndOmissionPreservesIt() throws {
        let fixture = providerFixture(sets: [
            .init(
                id: "30th-c", name: "30th Celebration Classic Collection", code: "30C",
                releaseDate: "2026-09-16",
                imageURLs: ["https://assets.tcgdex.net/en/me/30th-c/001"],
                seriesID: "me", officialCount: 0, totalCount: 1
            )
        ])
        func input(number: String) -> PokemonCatalogHumanInput {
            .init(
                providerSetID: "30th-c", recognitionKind: .notScannable, scanEnabled: false,
                membershipRecognition: .init(members: [
                    .init(
                        providerCardID: "30th-c-001", canonicalName: "card 001",
                        printedLocalID: number, printedDenominator: 102
                    )
                ])
            )
        }
        let builder = PokemonCatalogBuilder()
        let revision10 = try builder.build(.init(
            fixture: fixture, humanInputs: [input(number: "59")], revision: 10, generatedAt: generatedAt
        ))
        let omitted = try builder.build(.init(
            fixture: fixture, activeRelease: revision10.release, humanInputs: [],
            revision: 11, generatedAt: generatedAt
        ))
        XCTAssertEqual(
            omitted.release.sets.first?.membershipRecognition,
            revision10.release.sets.first?.membershipRecognition
        )
        let corrected = try builder.build(.init(
            fixture: fixture, activeRelease: revision10.release, humanInputs: [input(number: "58")],
            revision: 11, generatedAt: generatedAt
        ))
        XCTAssertEqual(corrected.release.sets.first?.membershipRecognition, input(number: "58").membershipRecognition)
        XCTAssertEqual(
            PokemonCatalogChangeClassifier.classify(
                previousRelease: revision10.release, currentRelease: corrected.release
            ).changeClass,
            .authority
        )
        try PokemonCatalogCandidateValidator.validate(corrected, activeRevision: 10)
    }

    func testGalleryAbbreviationIsAdmittedOnlyWhenSafeParentGatesPass() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "swsh12",
                    name: "Sword & Shield",
                    code: "SWS",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/swsh/swsh12/001"],
                    logo: "https://assets.tcgdex.net/en/swsh/swsh12/logo.png",
                    seriesID: "swsh"
                ),
                .init(
                    id: "swsh12tg",
                    name: "Sword & Shield Trainer Gallery",
                    code: "SIT:TG",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/swsh/swsh12tg/001"],
                    seriesID: "swsh",
                    officialCount: 30,
                    totalCount: 30
                )
            ]
        )

        let result = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
        )
        let gallery = try XCTUnwrap(result.release.sets.first { $0.providerSetID == "swsh12tg" })
        XCTAssertEqual(gallery.recognitionKind, .notScannable)
        XCTAssertFalse(gallery.scanEnabled)
        XCTAssertNil(gallery.printedCode)
        XCTAssertEqual(gallery.logoURL, "https://assets.tcgdex.net/en/swsh/swsh12/logo.png")
        XCTAssertEqual(
            result.report.sets.first { $0.providerSetID == "swsh12tg" }?.artworkSource,
            "logo:derivedParent:swsh12"
        )
    }

    func testGalleryAdmissionDoesNotDependOnParentArtworkAvailability() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "swsh12",
                    name: "Sword & Shield",
                    code: "SWS",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/swsh/swsh12/001"],
                    seriesID: "swsh"
                ),
                .init(
                    id: "swsh12tg",
                    name: "Sword & Shield Trainer Gallery",
                    code: "SIT:TG",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/swsh/swsh12tg/001"],
                    seriesID: "swsh",
                    officialCount: 30,
                    totalCount: 30
                )
            ]
        )

        let result = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
        )
        let gallery = try XCTUnwrap(result.release.sets.first { $0.providerSetID == "swsh12tg" })
        XCTAssertEqual(gallery.recognitionKind, .notScannable)
        XCTAssertNil(gallery.logoURL)
    }

    func testAutomaticallyDemotedSetPromotesWhenProviderCountBecomesPositive() throws {
        let initialFixture = providerFixture(
            sets: [
                .init(
                    id: "future-c",
                    name: "Future Gallery",
                    code: "FTR",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/future-c/001"],
                    officialCount: 0,
                    totalCount: 1
                )
            ]
        )
        let initial = try PokemonCatalogBuilder().build(
            .init(fixture: initialFixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
        )
        XCTAssertEqual(initial.release.sets.first?.recognitionKind, .notScannable)

        let correctedFixture = providerFixture(
            sets: [
                .init(
                    id: "future-c",
                    name: "Future Gallery",
                    code: "FTR",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/sv/future-c/001"],
                    officialCount: 1,
                    totalCount: 1
                )
            ]
        )
        let corrected = try PokemonCatalogBuilder().build(
            .init(
                fixture: correctedFixture,
                activeRelease: initial.release,
                humanInputs: [],
                revision: 2,
                generatedAt: generatedAt
            )
        )
        let descriptor = try XCTUnwrap(corrected.release.sets.first)
        XCTAssertEqual(descriptor.recognitionKind, .expansion)
        XCTAssertTrue(descriptor.scanEnabled)
        XCTAssertEqual(descriptor.printedCode, "FTR")
        XCTAssertEqual(descriptor.officialCount, 1)
    }

    func testAutomaticPromotionPreservesNewOperatorMembership() throws {
        let initialFixture = providerFixture(sets: [
            .init(
                id: "future-c",
                name: "Future Gallery",
                code: "FTR",
                releaseDate: "2026-09-16",
                imageURLs: ["https://assets.tcgdex.net/en/sv/future-c/001"],
                officialCount: 0,
                totalCount: 1
            )
        ])
        let initial = try PokemonCatalogBuilder().build(
            .init(fixture: initialFixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
        )
        let correctedFixture = providerFixture(sets: [
            .init(
                id: "future-c",
                name: "Future Gallery",
                code: "FTR",
                releaseDate: "2026-09-16",
                imageURLs: ["https://assets.tcgdex.net/en/sv/future-c/001"],
                officialCount: 1,
                totalCount: 1
            )
        ])
        let membership = PokemonCatalogMembershipRecognition(members: [
            .init(
                providerCardID: "future-c-001",
                canonicalName: "card 001",
                printedLocalID: "58",
                printedDenominator: 102
            )
        ])
        let input = PokemonCatalogHumanInput(
            providerSetID: "future-c",
            recognitionKind: .expansion,
            membershipRecognition: membership
        )
        let updated = try PokemonCatalogBuilder().build(
            .init(
                fixture: correctedFixture,
                activeRelease: initial.release,
                humanInputs: [input],
                revision: 2,
                generatedAt: generatedAt
            )
        )
        let descriptor = try XCTUnwrap(updated.release.sets.first)
        XCTAssertEqual(descriptor.recognitionKind, .notScannable)
        XCTAssertEqual(descriptor.membershipRecognition, membership)
    }

    func testAutomaticPromotionRefusesAnOccupiedExpansionCode() throws {
        let initialFixture = providerFixture(
            sets: [
                .init(
                    id: "30th",
                    name: "30th Celebration",
                    code: "30C",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/me/30th/001"],
                    seriesID: "me",
                    officialCount: 128,
                    totalCount: 128
                ),
                .init(
                    id: "30th-c",
                    name: "30th Celebration Classic Collection",
                    code: "30C",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/me/30th-c/001"],
                    seriesID: "me",
                    officialCount: 0,
                    totalCount: 30
                )
            ]
        )
        let initial = try PokemonCatalogBuilder().build(
            .init(fixture: initialFixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
        )

        let correctedFixture = providerFixture(
            sets: [
                .init(
                    id: "30th",
                    name: "30th Celebration",
                    code: "30C",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/me/30th/001"],
                    seriesID: "me",
                    officialCount: 128,
                    totalCount: 128
                ),
                .init(
                    id: "30th-c",
                    name: "30th Celebration Classic Collection",
                    code: "30C",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/me/30th-c/001"],
                    seriesID: "me",
                    officialCount: 30,
                    totalCount: 30
                )
            ]
        )
        let corrected = try PokemonCatalogBuilder().build(
            .init(
                fixture: correctedFixture,
                activeRelease: initial.release,
                humanInputs: [],
                revision: 2,
                generatedAt: generatedAt
            )
        )
        let child = try XCTUnwrap(corrected.release.sets.first { $0.providerSetID == "30th-c" })
        XCTAssertEqual(child.recognitionKind, .notScannable)
        XCTAssertFalse(child.scanEnabled)
    }

    func testArtworkSourceDoesNotReuseUnrelatedProviderComponentsForCardFallback() throws {
        let brief = PokemonCatalogProviderCardBrief(
            id: "future-001",
            localID: "001",
            name: "Future Card",
            image: nil
        )
        let providerSet = PokemonCatalogProviderSet(
            id: "future",
            name: "Future Set",
            cards: [brief],
            releaseDate: "2026-09-16",
            cardCount: .init(total: 1, official: 1),
            serie: .init(id: "sv"),
            abbreviation: .init(official: "FTR"),
            resolvedLogo: "https://assets.tcgdex.net/en/sv/future/logo.png",
            resolvedSymbol: "https://assets.tcgdex.net/en/sv/future/symbol.png",
            resolvedCardArtworkURLs: ["https://assets.tcgdex.net/en/sv/future/card.png"],
            resolvedArtworkSource: "logo:tcgdexProbe;symbol:tcgdexProbe"
        )
        let fixture = PokemonCatalogProviderFixture(
            directory: [
                .init(
                    id: "future",
                    name: "Future Set",
                    cardCount: .init(total: 1, official: 1),
                    releaseDate: "2026-09-16"
                )
            ],
            sets: [providerSet],
            cards: [
                .init(
                    id: brief.id,
                    localID: brief.localID,
                    name: brief.name,
                    image: nil,
                    setID: "future"
                )
            ]
        )

        let result = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
        )
        XCTAssertEqual(
            result.report.sets.first?.artworkSource,
            "logo:tcgdexProbe;symbol:tcgdexProbe"
        )
    }

    func testInvalidAbbreviationOnScannableExpansionStillFailsClosed() throws {
        let fixture = providerFixture(
            sets: [
                .init(
                    id: "future",
                    name: "Future Expansion",
                    code: "TOOLONG",
                    releaseDate: "2026-09-16",
                    imageURLs: ["https://assets.tcgdex.net/en/me/future/001"]
                )
            ]
        )

        XCTAssertThrowsError(
            try PokemonCatalogBuilder().build(
                .init(fixture: fixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
            )
        ) { error in
            guard case PokemonCatalogBuildError.invalidProviderPrintedCode = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testSnapshotEntryWithoutOptionalArtworkFieldRemainsReadable() throws {
        let oldJSON = Data("""
        {
          "providerSetID": "sv99",
          "displayName": "Recorded Test Set",
          "printedCode": "TST",
          "officialCount": 1,
          "releaseOrder": 0,
          "providerFingerprint": "fixture",
          "cardCount": 1,
          "resource": "sets/sv99.json"
        }
        """.utf8)

        let entry = try PokemonCatalogJSON.decode(
            PokemonCatalogSnapshotEntry.self,
            from: oldJSON
        )
        XCTAssertNil(entry.artworkFallbackURLs)
    }

    func testRecordedProviderFixtureProducesDeterministicReleaseAndSnapshot() throws {
        let fixture = try load(PokemonCatalogProviderFixture.self, named: "recorded-provider")
        let input = try load(PokemonCatalogHumanInputFile.self, named: "catalog-input")
        let request = PokemonCatalogBuildRequest(
            fixture: fixture,
            humanInputs: input.sets,
            revision: 1,
            generatedAt: generatedAt
        )

        let first = try PokemonCatalogBuilder().build(request)
        let second = try PokemonCatalogBuilder().build(request)

        XCTAssertEqual(try PokemonCatalogJSON.encode(first.release), try PokemonCatalogJSON.encode(second.release))
        XCTAssertEqual(try PokemonCatalogJSON.encode(first.snapshot), try PokemonCatalogJSON.encode(second.snapshot))
        XCTAssertEqual(first.report, second.report)
        XCTAssertEqual(first.release.sets.map(\.providerSetID), ["sv99"])
        XCTAssertEqual(first.snapshot.checklists["sv99"]?.map(\.localID), ["001", "002"])
        XCTAssertEqual(first.report.excludedProviderSetIDs, ["tcgp01"])
    }

    func testNewSetWithoutProviderCodeOrOperatorFallbackIsRejected() throws {

        let fixture = try load(PokemonCatalogProviderFixture.self, named: "recorded-provider")
        let request = PokemonCatalogBuildRequest(
            fixture: fixture,
            humanInputs: [],
            revision: 1,
            generatedAt: generatedAt
        )

        XCTAssertThrowsError(try PokemonCatalogBuilder().build(request)) { error in
            guard case let PokemonCatalogBuildError.humanPrintedCodeRequired(id) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(id, "sv99")
        }
    }

    func testCandidateValidatorRejectsDuplicateSnapshotEntriesWithoutTrapping() throws {
        let fixture = try load(PokemonCatalogProviderFixture.self, named: "recorded-provider")
        let input = try load(PokemonCatalogHumanInputFile.self, named: "catalog-input")
        let build = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: input.sets, revision: 1, generatedAt: generatedAt)
        )
        let entry = try XCTUnwrap(build.snapshot.entries.first)
        let snapshot = PokemonCatalogSnapshot(
            schemaVersion: build.snapshot.schemaVersion, rulesVersion: build.snapshot.rulesVersion,
            generatedAt: build.snapshot.generatedAt,
            directoryFingerprint: build.snapshot.directoryFingerprint,
            entries: build.snapshot.entries + [entry], checklists: build.snapshot.checklists
        )
        let duplicate = PokemonCatalogBuildResult(release: build.release, snapshot: snapshot, report: build.report)
        XCTAssertThrowsError(try PokemonCatalogCandidateValidator.validate(duplicate)) { error in
            guard case PokemonCatalogCandidateValidationError.snapshotEntriesDoNotMatchRelease = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertNoThrow(try PokemonCatalogCandidateValidator.validate(build))
    }

    func testCandidateValidatorBindsReleaseSnapshotAndReportAndEnforcesActiveRevision() throws {
        let fixture = try load(PokemonCatalogProviderFixture.self, named: "recorded-provider")
        let input = try load(PokemonCatalogHumanInputFile.self, named: "catalog-input")
        let build = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: input.sets, revision: 1, generatedAt: generatedAt)
        )

        XCTAssertNoThrow(try PokemonCatalogCandidateValidator.validate(build))
        XCTAssertNoThrow(try PokemonCatalogCandidateValidator.validate(build, against: nil))
        var alteredReport = try XCTUnwrap(JSONSerialization.jsonObject(with: PokemonCatalogJSON.encode(build.report)) as? [String: Any])
        alteredReport["changeClass"] = "contentOnly"
        let misclassified = PokemonCatalogBuildResult(release: build.release, snapshot: build.snapshot,
            report: try PokemonCatalogJSON.decode(PokemonCatalogReviewReport.self,
                from: JSONSerialization.data(withJSONObject: alteredReport)))
        XCTAssertThrowsError(try PokemonCatalogCandidateValidator.validate(misclassified, against: nil)) { error in
            guard case PokemonCatalogCandidateValidationError.mismatchedChangeClassification = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertThrowsError(
            try PokemonCatalogCandidateValidator.validate(build, activeRevision: 1)
        ) { error in
            guard case let PokemonCatalogCandidateValidationError.revisionNotMonotonic(
                received,
                current
            ) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(received, 1)
            XCTAssertEqual(current, 1)
        }

        let mismatchedReport = PokemonCatalogReviewReport(
            revision: 2,
            generatedAt: build.report.generatedAt,
            addedProviderSetIDs: build.report.addedProviderSetIDs,
            changedProviderSetIDs: build.report.changedProviderSetIDs,
            excludedProviderSetIDs: build.report.excludedProviderSetIDs,
            sets: build.report.sets
        )
        let tampered = PokemonCatalogBuildResult(
            release: build.release,
            snapshot: build.snapshot,
            report: mismatchedReport
        )
        XCTAssertThrowsError(try PokemonCatalogCandidateValidator.validate(tampered)) { error in
            guard case let PokemonCatalogCandidateValidationError.mismatchedRevision(
                component,
                expected,
                received
            ) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(component, "report")
            XCTAssertEqual(expected, 1)
            XCTAssertEqual(received, 2)
        }
    }

    func testNewSetCannotBePublishedWithoutHumanPrintedCodeInput() throws {
        let fixture = try load(PokemonCatalogProviderFixture.self, named: "recorded-provider")
        let request = PokemonCatalogBuildRequest(
            fixture: fixture,
            humanInputs: [],
            revision: 1,
            generatedAt: generatedAt
        )

        XCTAssertThrowsError(try PokemonCatalogBuilder().build(request)) { error in
            guard case let PokemonCatalogBuildError.humanPrintedCodeRequired(id) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(id, "sv99")
        }
    }

    func testHumanClaimedDenominatorMustMatchProvider() throws {
        let fixture = try load(PokemonCatalogProviderFixture.self, named: "recorded-provider")
        let input = try load(PokemonCatalogHumanInputFile.self, named: "catalog-input")
        let wrongInput = PokemonCatalogHumanInput(
            providerSetID: "sv99",
            recognitionKind: .expansion,
            printedCode: "TST",
            claimedOfficialCount: 3,
            displayName: "Recorded Test Set",
            releaseOrder: 100,
            logoURL: "https://assets.tcgdex.net/en/sv99/logo",
            symbolURL: "https://assets.tcgdex.net/en/sv99/symbol"
        )
        let request = PokemonCatalogBuildRequest(
            fixture: fixture,
            humanInputs: [wrongInput],
            revision: 1,
            generatedAt: generatedAt
        )

        XCTAssertThrowsError(try PokemonCatalogBuilder().build(request)) { error in
            guard case let PokemonCatalogBuildError.officialCountMismatch(id, expected, received) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(id, "sv99")
            XCTAssertEqual(expected, 3)
            XCTAssertEqual(received, 2)
        }
        XCTAssertEqual(input.sets.count, 1)
    }

    func testReleaseValidatorRejectsOCRConfusableSameDenominator() throws {
        let descriptors = [
            descriptor(providerID: "sv99", code: "AB0", count: 100),
            descriptor(providerID: "sv100", code: "ABO", count: 100)
        ]
        let release = PokemonCatalogRelease(
            revision: 1,
            generatedAt: generatedAt,
            sets: descriptors
        )

        XCTAssertThrowsError(try PokemonCatalogReleaseValidator.validate(release)) { error in
            guard case let PokemonCatalogReleaseValidator.ValidationError.OCRConfusableCodeCollision(
                first,
                second,
                denominator
            ) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(Set([first, second]), Set(["AB0", "ABO"]))
            XCTAssertEqual(denominator, 100)
        }
    }

    func testSignatureRoundTripUsesExactSortedPayloadBytes() throws {
        let release = PokemonCatalogRelease(
            revision: 1,
            generatedAt: generatedAt,
            sets: [descriptor(providerID: "sv99", code: "TST", count: 2)]
        )
        let privateKey = Curve25519.Signing.PrivateKey()
        let envelope = try PokemonCatalogSignatureVerifier.sign(
            release: release,
            privateKey: privateKey,
            keyID: "fixture"
        )
        let decoded = try PokemonCatalogSignatureVerifier.verify(
            envelope: envelope,
            now: generatedAt.addingTimeInterval(1),
            keys: [.init(id: "fixture", publicKey: privateKey.publicKey)]
        )

        XCTAssertEqual(decoded, release)
        XCTAssertEqual(envelope.payload, PokemonCatalogBase64URL.encode(try PokemonCatalogJSON.encode(release)))
    }

    func testSchemaOneFingerprintIsOptionalAndSchemaTwoRemainsRejected() throws {
        let release = PokemonCatalogRelease(
            schemaVersion: PokemonCatalogRelease.currentSchemaVersion,
            revision: 1,
            generatedAt: generatedAt,
            sets: [descriptor(providerID: "sv99", code: "TST", count: 2)]
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: try PokemonCatalogJSON.encode(release)
            ) as? [String: Any]
        )
        var sets = try XCTUnwrap(object["sets"] as? [[String: Any]])
        sets[0].removeValue(forKey: "providerFingerprint")
        object["sets"] = sets
        let payload = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let privateKey = Curve25519.Signing.PrivateKey()
        let envelope = PokemonCatalogReleaseEnvelope(
            keyID: "fixture",
            payload: PokemonCatalogBase64URL.encode(payload),
            signature: PokemonCatalogBase64URL.encode(try privateKey.signature(for: payload))
        )
        let keys = [PokemonCatalogSignatureVerifier.PinnedKey(
            id: "fixture",
            publicKey: privateKey.publicKey
        )]

        let decoded = try PokemonCatalogSignatureVerifier.verify(
            envelope: envelope,
            now: generatedAt.addingTimeInterval(1),
            keys: keys
        )
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertNil(decoded.sets.first?.providerFingerprint)

        var schemaTwoObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try PokemonCatalogJSON.encode(release))
                as? [String: Any]
        )
        schemaTwoObject["schemaVersion"] = 2
        let schemaTwoPayload = try JSONSerialization.data(
            withJSONObject: schemaTwoObject,
            options: [.sortedKeys]
        )
        let schemaTwoEnvelope = PokemonCatalogReleaseEnvelope(
            keyID: "fixture",
            payload: PokemonCatalogBase64URL.encode(schemaTwoPayload),
            signature: PokemonCatalogBase64URL.encode(
                try privateKey.signature(for: schemaTwoPayload)
            )
        )
        XCTAssertThrowsError(
            try PokemonCatalogSignatureVerifier.verify(
                envelope: schemaTwoEnvelope,
                now: generatedAt.addingTimeInterval(1),
                keys: keys
            )
        ) { error in
            guard case let PokemonCatalogSignatureError.unsupportedSchemaVersion(version) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(version, 2)
        }
    }

    func testOptionalCatalogKindRejectsWrongDomainButAllowsLegacyRelease() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let keys = [PokemonCatalogSignatureVerifier.PinnedKey(
            id: "fixture",
            publicKey: privateKey.publicKey
        )]
        let legacy = PokemonCatalogRelease(
            revision: 1,
            generatedAt: generatedAt,
            sets: [descriptor(providerID: "sv99", code: "TST", count: 2)]
        )
        let legacyEnvelope = try PokemonCatalogSignatureVerifier.sign(
            release: legacy,
            privateKey: privateKey,
            keyID: "fixture"
        )
        XCTAssertNoThrow(
            try PokemonCatalogSignatureVerifier.verify(
                envelope: legacyEnvelope,
                now: generatedAt.addingTimeInterval(1),
                keys: keys
            )
        )

        let wrongDomain = PokemonCatalogRelease(
            catalogKind: "magic",
            revision: 1,
            generatedAt: generatedAt,
            sets: legacy.sets
        )
        let wrongEnvelope = try PokemonCatalogSignatureVerifier.sign(
            release: wrongDomain,
            privateKey: privateKey,
            keyID: "fixture"
        )
        XCTAssertThrowsError(
            try PokemonCatalogSignatureVerifier.verify(
                envelope: wrongEnvelope,
                now: generatedAt.addingTimeInterval(1),
                keys: keys
            )
        ) { error in
            guard case PokemonCatalogSignatureError.wrongCatalogKind("magic") = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testFilesystemPublisherWritesImmutableObjectsBeforeCurrentPointerAndAllowsHigherRevisionRollback() throws {
        let fixture = try load(PokemonCatalogProviderFixture.self, named: "recorded-provider")
        let input = try load(PokemonCatalogHumanInputFile.self, named: "catalog-input")
        let builder = PokemonCatalogBuilder()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PokemonCatalogCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = Curve25519.Signing.PrivateKey()
        let material = PokemonCatalogSigningMaterial(keyID: "fixture", privateKey: key)

        let build1 = try builder.build(
            .init(fixture: fixture, humanInputs: input.sets, revision: 1, generatedAt: generatedAt)
        )
        let observedBeforePointer = root.appendingPathComponent("observed-before-pointer.txt")
        let currentURL = root.appendingPathComponent("v1/current.json")
        let publisher1 = PokemonCatalogFilesystemPublisher(
            root: root,
            environment: .production,
            beforePointerUpdate: {
                let state = FileManager.default.fileExists(atPath: currentURL.path) ? "present" : "absent"
                try Data(state.utf8).write(to: observedBeforePointer, options: .atomic)
            }
        )
        let receipt1 = try publisher1.publish(
            PokemonCatalogSigner.sign(build1, material: material)
        )
        XCTAssertEqual(receipt1.revision, 1)
        XCTAssertEqual(try String(contentsOf: observedBeforePointer), "absent")
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: root.appendingPathComponent("v1/releases/1/.complete").path
            )
        )
        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(
                at: root.appendingPathComponent("v1/releases/1"),
                includingPropertiesForKeys: nil
            ).map(\.lastPathComponent)),
            Set([
                "catalog-release.json",
                "catalog-payload.json",
                "pokemon-catalog-snapshot.json",
                "review-report.json",
                ".complete"
            ])
        )

        let build2 = try builder.build(
            .init(
                fixture: fixture,
                activeRelease: build1.release,
                humanInputs: input.sets,
                revision: 2,
                generatedAt: generatedAt
            )
        )
        let observedCurrentAtRevision2 = root.appendingPathComponent("observed-revision-2.json")
        let publisher2 = PokemonCatalogFilesystemPublisher(
            root: root,
            environment: .production,
            beforePointerUpdate: {
                try Data(contentsOf: currentURL).write(to: observedCurrentAtRevision2, options: .atomic)
            }
        )
        _ = try publisher2.publish(PokemonCatalogSigner.sign(build2, material: material))
        let observedEnvelope = try PokemonCatalogJSON.decode(
            PokemonCatalogReleaseEnvelope.self,
            from: Data(contentsOf: observedCurrentAtRevision2)
        )
        let observedPayload = try XCTUnwrap(PokemonCatalogBase64URL.decode(observedEnvelope.payload))
        let observedRelease = try PokemonCatalogJSON.decode(
            PokemonCatalogRelease.self,
            from: observedPayload
        )
        XCTAssertEqual(observedRelease.revision, 1)

        let conflictingBuild = try builder.build(
            .init(
                fixture: fixture,
                activeRelease: build1.release,
                humanInputs: input.sets,
                revision: 2,
                generatedAt: generatedAt.addingTimeInterval(1)
            )
        )
        XCTAssertThrowsError(
            try publisher2.publish(PokemonCatalogSigner.sign(conflictingBuild, material: material))
        ) { error in
            guard case let PokemonCatalogPublicationError.immutableRevisionConflict(revision) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(revision, 2)
        }
        let currentAfterConflict = try XCTUnwrap(try publisher2.currentEnvelope())
        let currentAfterConflictPayload = try XCTUnwrap(
            PokemonCatalogBase64URL.decode(currentAfterConflict.payload)
        )
        let currentAfterConflictRelease = try PokemonCatalogJSON.decode(
            PokemonCatalogRelease.self,
            from: currentAfterConflictPayload
        )
        XCTAssertEqual(currentAfterConflictRelease.revision, 2)

        let rollback = try builder.build(
            .init(
                fixture: fixture,
                activeRelease: build2.release,
                humanInputs: input.sets,
                revision: 3,
                generatedAt: generatedAt
            )
        )
        let publisher3 = PokemonCatalogFilesystemPublisher(root: root, environment: .production)
        _ = try publisher3.publish(PokemonCatalogSigner.sign(rollback, material: material))
        let currentAfterRollback = try XCTUnwrap(try publisher3.currentEnvelope())
        let rollbackPayload = try XCTUnwrap(
            PokemonCatalogBase64URL.decode(currentAfterRollback.payload)
        )
        let rollbackRelease = try PokemonCatalogJSON.decode(
            PokemonCatalogRelease.self,
            from: rollbackPayload
        )
        XCTAssertEqual(rollbackRelease.revision, 3)
        XCTAssertEqual(rollbackRelease.sets, build1.release.sets)
    }

    func testFilesystemPublisherRejectsUnreadableCurrentPointer() throws {
        let fixture = try load(PokemonCatalogProviderFixture.self, named: "recorded-provider")
        let input = try load(PokemonCatalogHumanInputFile.self, named: "catalog-input")
        let build = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: input.sets, revision: 1, generatedAt: generatedAt)
        )
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PokemonCatalogCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let currentURL = root.appendingPathComponent("v1/current.json")
        try FileManager.default.createDirectory(
            at: currentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not-json".utf8).write(to: currentURL)

        let key = Curve25519.Signing.PrivateKey()
        let signed = try PokemonCatalogSigner.sign(
            build,
            material: .init(keyID: "fixture", privateKey: key)
        )
        XCTAssertThrowsError(
            try PokemonCatalogFilesystemPublisher(
                root: root,
                environment: .production
            ).publish(signed)
        ) { error in
            guard case PokemonCatalogPublicationError.invalidCurrentPointer = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testSigningRequiresMatchingProtectedEnvironmentAndMainPublicationContext() throws {
        let key = Curve25519.Signing.PrivateKey()
        let validSecret = PokemonCatalogBase64URL.encode(key.rawRepresentation)
        let base: [String: String] = [
            "GITHUB_ACTIONS": "true",
            "GITHUB_EVENT_NAME": "workflow_dispatch",
            "GITHUB_REF": "refs/heads/main",
            "POKEMON_CATALOG_PUBLISH": "true",
            "POKEMON_CATALOG_SIGNING_KEY": validSecret,
            "POKEMON_CATALOG_KEY_ID": "fixture"
        ]

        for (label, encodedSecret) in [
            ("base64url", validSecret),
            ("base64", key.rawRepresentation.base64EncodedString()),
            ("hex", key.rawRepresentation.map { String(format: "%02x", $0) }.joined())
        ] {
            var staging = base
            staging["GITHUB_ENVIRONMENT"] = "pokemon-catalog-staging"
            staging["POKEMON_CATALOG_SIGNING_KEY"] = encodedSecret
            let stagingMaterial = try PokemonCatalogSigningKeyLoader.load(
                environment: .staging,
                variables: staging
            )
            XCTAssertEqual(stagingMaterial.keyID, "fixture", label)
            XCTAssertEqual(
                stagingMaterial.privateKey.publicKey.rawRepresentation,
                key.publicKey.rawRepresentation,
                label
            )
        }

        var pem = base
        pem["GITHUB_ENVIRONMENT"] = "pokemon-catalog-staging"
        pem["POKEMON_CATALOG_SIGNING_KEY"] = "-----BEGIN PRIVATE KEY-----\n\(validSecret)\n-----END PRIVATE KEY-----"
        XCTAssertThrowsError(
            try PokemonCatalogSigningKeyLoader.load(environment: .staging, variables: pem)
        )

        var production = base
        production["GITHUB_ENVIRONMENT"] = "pokemon-catalog-production"
        XCTAssertNoThrow(
            try PokemonCatalogSigningKeyLoader.load(
                environment: .production,
                variables: production
            )
        )

        var automaticProduction = base
        automaticProduction["GITHUB_ENVIRONMENT"] = "pokemon-catalog-production-auto"
        XCTAssertThrowsError(
            try PokemonCatalogSigningKeyLoader.load(
                environment: .production,
                variables: automaticProduction
            )
        )
        XCTAssertNoThrow(
            try PokemonCatalogSigningKeyLoader.load(
                environment: .production,
                variables: automaticProduction,
                changeClass: .contentOnly
            )
        )
        XCTAssertThrowsError(
            try PokemonCatalogSigningKeyLoader.load(
                environment: .production,
                variables: automaticProduction,
                changeClass: .authority
            )
        ) { error in
            guard case PokemonCatalogPublicationError.invalidSigningEnvironment = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        for (environment, environmentName) in [
            (PokemonCatalogPublicationEnvironment.production, "pokemon-catalog-staging"),
            (.staging, "pokemon-catalog-production")
        ] {
            var wrongEnvironment = base
            wrongEnvironment["GITHUB_ENVIRONMENT"] = environmentName
            XCTAssertThrowsError(
                try PokemonCatalogSigningKeyLoader.load(
                    environment: environment,
                    variables: wrongEnvironment
                )
            ) { error in
                guard case PokemonCatalogPublicationError.invalidSigningEnvironment = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
        }

        var local = base
        local.removeValue(forKey: "GITHUB_ACTIONS")
        XCTAssertThrowsError(
            try PokemonCatalogSigningKeyLoader.load(environment: .production, variables: local)
        ) { error in
            guard case PokemonCatalogPublicationError.invalidSigningEnvironment = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        var pullRequest = base
        pullRequest["GITHUB_ACTIONS"] = "true"
        pullRequest["GITHUB_EVENT_NAME"] = "pull_request"
        pullRequest["GITHUB_ENVIRONMENT"] = "pokemon-catalog-production"
        XCTAssertThrowsError(
            try PokemonCatalogSigningKeyLoader.load(environment: .production, variables: pullRequest)
        ) { error in
            guard case PokemonCatalogPublicationError.invalidSigningEnvironment = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        var nonMain = production
        nonMain["GITHUB_REF"] = "refs/heads/feature/catalog"
        XCTAssertThrowsError(
            try PokemonCatalogSigningKeyLoader.load(environment: .production, variables: nonMain)
        ) { error in
            guard case PokemonCatalogPublicationError.invalidSigningEnvironment = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        var unpublished = production
        unpublished["POKEMON_CATALOG_PUBLISH"] = "false"
        XCTAssertThrowsError(
            try PokemonCatalogSigningKeyLoader.load(environment: .production, variables: unpublished)
        ) { error in
            guard case PokemonCatalogPublicationError.invalidSigningEnvironment = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testPublicationEnvironmentPathsAreTheSingleNamespaceSource() {
        XCTAssertEqual(PokemonCatalogPublicationEnvironment.production.path, "v1")
        XCTAssertEqual(PokemonCatalogPublicationEnvironment.staging.path, "staging/v1")
    }

    func testMembershipRowsBindByProviderCardIDAndNotProviderLocalID() throws {
        let directory = [
            PokemonCatalogProviderDirectoryRow(
                id: "future-c",
                name: "Future Classic Collection",
                cardCount: .init(total: 2, official: 2)
            )
        ]
        let briefs = [
            PokemonCatalogProviderCardBrief(
                id: "future-c-001",
                localID: "011",
                name: "Crobat G"
            ),
            PokemonCatalogProviderCardBrief(
                id: "future-c-002",
                localID: "012",
                name: "Charizard"
            )
        ]
        let providerSet = PokemonCatalogProviderSet(
            id: "future-c",
            name: "Future Classic Collection",
            cards: briefs,
            cardCount: .init(total: 2, official: 2)
        )
        let details = briefs.map {
            PokemonCatalogProviderCard(
                id: $0.id,
                localID: $0.localID,
                name: $0.name,
                setID: "future-c"
            )
        }
        let membership = PokemonCatalogMembershipRecognition(members: [
            .init(
                providerCardID: "future-c-001",
                canonicalName: "crobat g",
                printedLocalID: "47",
                printedDenominator: 127
            ),
            .init(
                providerCardID: "future-c-002",
                canonicalName: "charizard",
                printedLocalID: "4",
                printedDenominator: 102
            )
        ])
        let input = PokemonCatalogHumanInput(
            providerSetID: "future-c",
            recognitionKind: .expansion,
            printedCode: "FTR",
            claimedOfficialCount: 2,
            displayName: "Future Classic Collection",
            membershipRecognition: membership
        )
        let fixture = PokemonCatalogProviderFixture(
            directory: directory,
            sets: [providerSet],
            cards: details
        )

        let result = try PokemonCatalogBuilder().build(
            .init(fixture: fixture, humanInputs: [input], revision: 1, generatedAt: generatedAt)
        )
        let descriptor = try XCTUnwrap(result.release.sets.first)
        XCTAssertEqual(descriptor.membershipRecognition?.members.count, 2)
        XCTAssertEqual(
            descriptor.membershipRecognition?.members.first?.providerCardID,
            "future-c-001"
        )
        XCTAssertEqual(
            descriptor.membershipRecognition?.members.first?.printedLocalID,
            "47"
        )
    }

    func testMembershipRowsRequireCompleteProviderChecklistCoverage() throws {
        let providerCard = PokemonCatalogProviderCard(
            id: "future-c-001",
            localID: "011",
            name: "Crobat G",
            setID: "future-c"
        )
        let fixture = PokemonCatalogProviderFixture(
            directory: [
                .init(
                    id: "future-c",
                    name: "Future Classic Collection",
                    cardCount: .init(total: 1, official: 1)
                )
            ],
            sets: [
                .init(
                    id: "future-c",
                    name: "Future Classic Collection",
                    cards: [
                        .init(id: providerCard.id, localID: providerCard.localID, name: providerCard.name)
                    ],
                    cardCount: .init(total: 1, official: 1)
                )
            ],
            cards: [providerCard]
        )
        let input = PokemonCatalogHumanInput(
            providerSetID: "future-c",
            recognitionKind: .notScannable,
            scanEnabled: false,
            membershipRecognition: .init(members: [
                .init(
                    providerCardID: "missing-card",
                    canonicalName: "Crobat G",
                    printedLocalID: "47",
                    printedDenominator: 127
                )
            ])
        )

        XCTAssertThrowsError(
            try PokemonCatalogBuilder().build(
                .init(fixture: fixture, humanInputs: [input], revision: 1, generatedAt: generatedAt)
            )
        ) { error in
            guard case let PokemonCatalogBuildError.membershipProviderCardMissing(setID, cardID) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(setID, "future-c")
            XCTAssertEqual(cardID, "missing-card")
        }
    }

    func testMembershipPhysicalIdentityPairsMustBeUnique() throws {
        let descriptor = PokemonCatalogSetDescriptor(
            providerSetID: "future-c",
            displayName: "Future Classic Collection",
            releaseDate: nil,
            releaseOrder: nil,
            recognitionKind: .notScannable,
            printedCode: nil,
            officialCount: nil,
            printedPrefix: nil,
            catalogLocalIDPrefix: nil,
            localIDPadWidth: nil,
            scanEnabled: false,
            logoURL: nil,
            symbolURL: nil,
            membershipRecognition: .init(members: [
                .init(
                    providerCardID: "future-c-001",
                    canonicalName: "crobat g",
                    printedLocalID: "47",
                    printedDenominator: 127
                ),
                .init(
                    providerCardID: "future-c-002",
                    canonicalName: "Crobat G",
                    printedLocalID: "047",
                    printedDenominator: 127
                )
            ])
        )
        let release = PokemonCatalogRelease(
            revision: 1,
            generatedAt: generatedAt,
            sets: [descriptor]
        )

        XCTAssertThrowsError(try PokemonCatalogReleaseValidator.validate(release)) { error in
            guard case let PokemonCatalogReleaseValidator.ValidationError.invalidDescriptor(reason) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(reason.contains("unique canonical name"))
        }
    }

    func testDescriptorPayloadDecodesWithoutMembershipRecognition() throws {
        let data = Data(
            """
            {
              "providerSetID":"sv99",
              "providerFingerprint":"fixture",
              "parentProviderSetID":"sv-parent",
              "displayName":"Recorded Test Set",
              "releaseDate":"2026-01-01",
              "releaseOrder":1,
              "recognitionKind":"expansion",
              "printedCode":"TST",
              "officialCount":2,
              "printedPrefix":null,
              "catalogLocalIDPrefix":null,
              "localIDPadWidth":null,
              "scanEnabled":true,
              "logoURL":null,
              "symbolURL":null,
              "rulesVersion":1,
              "futureOptionalField":"ignored-by-schema-one"
            }
            """.utf8
        )
        let descriptor = try PokemonCatalogJSON.decode(
            PokemonCatalogSetDescriptor.self,
            from: data
        )
        XCTAssertEqual(descriptor.providerFingerprint, "fixture")
        XCTAssertEqual(descriptor.parentProviderSetID, "sv-parent")
        XCTAssertNil(descriptor.membershipRecognition)
        XCTAssertNil(descriptor.bundledArtworkSourceID)
    }

    func testSignedArtworkFallbackURLsAreValidatedAgainstApprovedHosts() throws {
        let card = PokemonCatalogProviderCard(
            id: "future-001",
            localID: "001",
            name: "Future Card",
            image: nil,
            setID: "future"
        )
        let brief = PokemonCatalogProviderCardBrief(
            id: card.id,
            localID: card.localID,
            name: card.name,
            image: nil
        )
        let set = PokemonCatalogProviderSet(
            id: "future",
            name: "Future Set",
            cards: [brief],
            releaseDate: "2026-09-16",
            cardCount: .init(total: 1, official: 1),
            serie: .init(id: "sv"),
            abbreviation: .init(official: "FTR"),
            resolvedCardArtworkURLs: ["https://evil.example/card.png"],
            resolvedCardArtworkByLocalID: [
                "001": .init(
                    thumbnail: "https://evil.example/small.png",
                    image: "https://evil.example/large.png"
                )
            ]
        )
        let fixture = PokemonCatalogProviderFixture(
            directory: [
                .init(
                    id: "future",
                    name: "Future Set",
                    cardCount: .init(total: 1, official: 1),
                    releaseDate: "2026-09-16"
                )
            ],
            sets: [set],
            cards: [card]
        )

        XCTAssertThrowsError(
            try PokemonCatalogBuilder().build(
                .init(fixture: fixture, humanInputs: [], revision: 1, generatedAt: generatedAt)
            )
        ) { error in
            guard case let PokemonCatalogBuildError.unsupportedArtworkURL(url) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(url, "https://evil.example/card.png")
        }
    }

    func testArtworkFallbackURLChangeUsesAutomaticContentLane() {
        let old = descriptor(providerID: "sv99", code: "TST", count: 1)
        let current = old.withProviderFingerprint(
            old.providerFingerprint,
            artworkFallbackURLs: ["https://assets.tcgdex.net/en/sv/sv99/001"]
        )
        XCTAssertEqual(
            PokemonCatalogChangeClassifier.classify(previous: old, current: current),
            .contentOnly
        )
    }

    func testCardArtworkChangeUsesAutomaticContentLane() {
        let old = descriptor(providerID: "sv99", code: "TST", count: 1)
        let current = old.withProviderFingerprint(
            old.providerFingerprint,
            artworkFallbackURLs: old.artworkFallbackURLs,
            cardArtwork: [
                .init(
                    localID: "001",
                    thumbnailURL: "https://images.scrydex.com/pokemon/sv99-1/small",
                    imageURL: "https://images.scrydex.com/pokemon/sv99-1/large"
                )
            ]
        )
        XCTAssertEqual(
            PokemonCatalogChangeClassifier.classify(previous: old, current: current),
            .contentOnly
        )
    }

    func testDescriptorWithoutArtworkFallbackURLsStillDecodes() throws {
        let data = Data(
            """
            {
              "providerSetID":"sv99",
              "displayName":"Recorded Test Set",
              "recognitionKind":"expansion",
              "printedCode":"TST",
              "officialCount":2,
              "scanEnabled":true,
              "rulesVersion":1
            }
            """.utf8
        )
        let descriptor = try PokemonCatalogJSON.decode(
            PokemonCatalogSetDescriptor.self,
            from: data
        )
        XCTAssertNil(descriptor.artworkFallbackURLs)
        XCTAssertNil(descriptor.cardArtwork)
    }

    func testSchemaOneDescriptorWithFutureOptionalFieldStillDecodes() throws {
        let data = Data(
            """
            {
              "providerSetID":"sv99",
              "displayName":"Recorded Test Set",
              "recognitionKind":"expansion",
              "printedCode":"TST",
              "officialCount":2,
              "scanEnabled":true,
              "rulesVersion":1,
              "futureOptionalField":{"meaning":"unknown-to-this-client"}
            }
            """.utf8
        )
        let descriptor = try PokemonCatalogJSON.decode(
            PokemonCatalogSetDescriptor.self,
            from: data
        )
        XCTAssertNil(descriptor.providerFingerprint)
        XCTAssertEqual(descriptor.printedCode, "TST")
    }

    func testReleasePayloadStaysUnderTheClientSizeBudget() throws {
        let oversizedFallbacks = (0..<10_000).map { index in
            "https://assets.tcgdex.net/en/sv/sv99/card-\(index)-" + String(repeating: "x", count: 80)
        }
        let oversizedDescriptor = PokemonCatalogSetDescriptor(
            providerSetID: "sv99",
            displayName: "Recorded Test Set",
            releaseDate: "2026-01-01",
            releaseOrder: 1,
            recognitionKind: .notScannable,
            printedCode: nil,
            officialCount: nil,
            printedPrefix: nil,
            catalogLocalIDPrefix: nil,
            localIDPadWidth: nil,
            scanEnabled: false,
            logoURL: nil,
            symbolURL: nil,
            artworkFallbackURLs: oversizedFallbacks
        )
        let release = PokemonCatalogRelease(
            revision: 1,
            generatedAt: generatedAt,
            sets: [oversizedDescriptor]
        )
        let snapshot = PokemonCatalogSnapshot(
            generatedAt: generatedAt,
            directoryFingerprint: "fixture",
            entries: [],
            checklists: [:]
        )
        let report = PokemonCatalogReviewReport(
            revision: 1,
            generatedAt: generatedAt,
            addedProviderSetIDs: ["sv99"],
            changedProviderSetIDs: [],
            excludedProviderSetIDs: [],
            sets: []
        )
        let build = PokemonCatalogBuildResult(
            release: release,
            snapshot: snapshot,
            report: report
        )
        let signed = try PokemonCatalogSigner.sign(
            build,
            material: .init(keyID: "fixture", privateKey: .init())
        )
        let publisher = PokemonCatalogFilesystemPublisher(
            root: FileManager.default.temporaryDirectory
                .appendingPathComponent("PokemonCatalogPayloadBudget-(UUID().uuidString)"),
            environment: .production
        )
        XCTAssertThrowsError(try publisher.publish(signed)) { error in
            guard case let PokemonCatalogPublicationError.payloadTooLarge(bytes) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertGreaterThan(bytes, PokemonCatalogFilesystemPublisher.maxPayloadBytes)
        }
    }

    private func load<T: Decodable>(_ type: T.Type, named name: String) throws -> T {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json"))
        return try PokemonCatalogJSON.decode(type, from: Data(contentsOf: url))
    }

    private struct ProviderSetSpec {
        let id: String
        let name: String
        let code: String?
        let releaseDate: String
        let imageURLs: [String]
        let logo: String?
        let seriesID: String
        let officialCount: Int?
        let totalCount: Int?

        init(
            id: String,
            name: String,
            code: String?,
            releaseDate: String,
            imageURLs: [String],
            logo: String? = nil,
            seriesID: String = "sv",
            officialCount: Int? = nil,
            totalCount: Int? = nil
        ) {
            self.id = id
            self.name = name
            self.code = code
            self.releaseDate = releaseDate
            self.imageURLs = imageURLs
            self.logo = logo
            self.seriesID = seriesID
            self.officialCount = officialCount
            self.totalCount = totalCount
        }
    }

    private func providerFixture(
        sets specs: [ProviderSetSpec]
    ) -> PokemonCatalogProviderFixture {
        var rows: [PokemonCatalogProviderDirectoryRow] = []
        var providerSets: [PokemonCatalogProviderSet] = []
        var cards: [PokemonCatalogProviderCard] = []

        for spec in specs {
            let count = PokemonCatalogProviderCardCount(
                total: spec.totalCount ?? spec.imageURLs.count,
                official: spec.officialCount ?? spec.imageURLs.count,
                normal: spec.imageURLs.count,
                reverse: 0,
                holo: 0,
                firstEd: 0
            )
            let briefs = spec.imageURLs.enumerated().map { index, imageURL in
                let localID = String(format: "%03d", index + 1)
                let cardID = "\(spec.id)-\(localID)"
                return PokemonCatalogProviderCardBrief(
                    id: cardID,
                    localID: localID,
                    name: "Card \(localID)",
                    image: imageURL
                )
            }
            rows.append(
                PokemonCatalogProviderDirectoryRow(
                    id: spec.id,
                    name: spec.name,
                    cardCount: count,
                    releaseDate: spec.releaseDate
                )
            )
            providerSets.append(
                PokemonCatalogProviderSet(
                    id: spec.id,
                    name: spec.name,
                    cards: briefs,
                    logo: spec.logo,
                    releaseDate: spec.releaseDate,
                    cardCount: count,
                    serie: .init(id: spec.seriesID),
                    abbreviation: spec.code.map { .init(official: $0) }
                )
            )
            cards += briefs.map { brief in
                PokemonCatalogProviderCard(
                    id: brief.id,
                    localID: brief.localID,
                    name: brief.name,
                    image: brief.image,
                    setID: spec.id
                )
            }
        }

        return PokemonCatalogProviderFixture(
            directory: rows,
            sets: providerSets,
            cards: cards
        )
    }

    private func descriptor(
        providerID: String,
        code: String,
        count: Int
    ) -> PokemonCatalogSetDescriptor {
        PokemonCatalogSetDescriptor(
            providerSetID: providerID,
            displayName: providerID,
            releaseDate: "2026-01-01",
            releaseOrder: 1,
            recognitionKind: .expansion,
            printedCode: code,
            officialCount: count,
            printedPrefix: nil,
            catalogLocalIDPrefix: nil,
            localIDPadWidth: nil,
            scanEnabled: true,
            logoURL: nil,
            symbolURL: nil
        )
    }

    private func secondaryTestProviderSet(
        id: String,
        name: String,
        total: Int,
        official: Int
    ) -> PokemonCatalogProviderSet {
        PokemonCatalogProviderSet(
            id: id,
            name: name,
            cards: [],
            releaseDate: "2026-09-16",
            cardCount: .init(total: total, official: official),
            serie: .init(id: "me"),
            abbreviation: .init(official: "30C")
        )
    }

    private func secondaryTestDirectoryRow(
        _ providerSet: PokemonCatalogProviderSet
    ) -> PokemonCatalogProviderDirectoryRow {
        PokemonCatalogProviderDirectoryRow(
            id: providerSet.id,
            name: providerSet.name,
            cardCount: providerSet.cardCount,
            releaseDate: providerSet.releaseDate
        )
    }
}
