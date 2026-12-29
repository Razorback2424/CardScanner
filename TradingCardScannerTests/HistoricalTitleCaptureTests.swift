import XCTest
@testable import TradingCardScanner

/// What happens between asking for the card name and the user getting there.
///
/// On device the prompt appears while the camera is still on the number band, so
/// the first frames of title capture read whatever is printed near it — the
/// copyright line, the illustrator credit, the resistance/weakness row. None of
/// that is a card name, and treating it as one both burns the prompt and files
/// an unresolved scan for a card the user never got to present.
final class HistoricalTitleCaptureTests: XCTestCase {
    private let number = PokemonPrintedNumberEvidence(
        localID: "90",
        denominator: 202,
        scheme: .officialSet
    )

    /// Verbatim from a device scan of 90/202.
    func testCardFurnitureIsNotACardName() {
        let furniture = [
            "2020 Pokémon / Nintendo / Creatures / GAME FREAK",
            "©2020 Pokémon",
            "Illus. Shin Nagasawa",
            "resistance",
            "weakness",
            "retreat",
            "d",
            "HP",
            "Stage 1",
            "Basic",
            "Evolves from Pidgey"
        ]

        for line in furniture {
            XCTAssertNil(
                PokemonHistoricalScanParser.parse(number: number, titleLines: [line]),
                "\(line.debugDescription) is printed on every card and can never be its name"
            )
        }
    }

    /// The filter must not eat real names, including Trainer cards that contain
    /// the word Pokémon and energy cards that begin with "Basic".
    func testRealCardNamesSurvive() {
        let names = [
            "Pidgeotto", "Blaine's Growlithe", "Charizard ex",
            "Pokémon Catcher", "Basic Lightning Energy", "Professor's Research"
        ]

        for name in names {
            XCTAssertNotNil(
                PokemonHistoricalScanParser.parse(number: number, titleLines: [name]),
                "\(name.debugDescription) is a real card name"
            )
        }
    }

    /// `N` and `AZ` are complete printed titles. The fragment threshold made
    /// every printing of them unscannable; other short fragments stay rejected.
    func testReviewedShortCardTitlesSurviveButFragmentsDoNot() {
        for (line, expected) in [("N", "n"), ("AZ", "az"), (" n ", "n")] {
            guard case let .pokemonHistorical(evidence)? = PokemonHistoricalScanParser.parse(
                number: number,
                titleLines: ["TRAINER", line, "Supporter"]
            )?.legacyIdentity else {
                return XCTFail("\(line.debugDescription) is a complete card name")
            }
            XCTAssertEqual(evidence.titleCandidates, [expected])
        }

        for fragment in ["d", "Z", "A", "HP", "ex", "Nn"] {
            XCTAssertNil(
                PokemonHistoricalScanParser.parse(number: number, titleLines: [fragment]),
                "\(fragment.debugDescription) is a fragment, not a card name"
            )
        }
    }

    /// "ENERGY" is an Energy card's whole printed title. In mixed case the word
    /// is a scrap of rules text.
    func testEnergyHeaderIsATitleOnlyInCapitals() {
        guard case let .pokemonHistorical(evidence)? = PokemonHistoricalScanParser.parse(
            number: number, titleLines: ["ENERGY"]
        )?.legacyIdentity else { return XCTFail("Energy cards print no other title") }
        XCTAssertEqual(evidence.titleCandidates, ["energy"])
        for line in ["Energy", "energy", "Energy."] {
            XCTAssertNil(PokemonHistoricalScanParser.parse(number: number, titleLines: [line]), line)
        }
    }

    /// A frame that is all furniture yields no evidence at all, so nothing
    /// confirms and the prompt stays up while the user moves the camera.
    func testAFrameOfPureFurnitureYieldsNoEvidence() {
        XCTAssertNil(
            PokemonHistoricalScanParser.parse(
                number: number,
                titleLines: [
                    "2020 pokemon nintendo", "d", "Illus. Shin Nagasawa",
                    "resistance", "weakness"
                ]
            )
        )
    }

    // MARK: - One card, one unresolved row

    /// Title OCR wobbles — "nintend" and "nintendo" a frame apart — so the same
    /// unreadable card produced two evidence values and two rows in the list.
    /// The printed number is what identifies the physical card here.
    func testUnresolvedScansAreOneRowPerPrintedNumber() {
        let first = ScanIdentifier.pokemonHistorical(
            PokemonHistoricalScanEvidence(number: number, titleCandidates: ["2020 pokemon nintend"])
        )
        let second = ScanIdentifier.pokemonHistorical(
            PokemonHistoricalScanEvidence(number: number, titleCandidates: ["2020 pokemon nintendo"])
        )

        var scans = UnresolvedScan.merging(
            [],
            with: ScanSubject(identifier: first),
            reason: .noConfirmedMatch
        )
        scans = UnresolvedScan.merging(
            scans,
            with: ScanSubject(identifier: second),
            reason: .noConfirmedMatch
        )

        XCTAssertEqual(scans.count, 1, "one card, one row")
        XCTAssertEqual(
            scans[0].titleCandidates.sorted(),
            ["2020 pokemon nintend", "2020 pokemon nintendo"],
            "both readings are kept so the user can see what it actually read"
        )
    }

    /// A genuinely different card still gets its own row.
    func testADifferentPrintedNumberIsADifferentRow() {
        let other = PokemonPrintedNumberEvidence(
            localID: "91", denominator: 202, scheme: .officialSet
        )
        var scans = UnresolvedScan.merging(
            [],
            with: ScanSubject(identifier: .pokemonHistorical(
                PokemonHistoricalScanEvidence(number: number, titleCandidates: ["a"])
            )),
            reason: .noConfirmedMatch
        )
        scans = UnresolvedScan.merging(
            scans,
            with: ScanSubject(identifier: .pokemonHistorical(
                PokemonHistoricalScanEvidence(number: other, titleCandidates: ["b"])
            )),
            reason: .noConfirmedMatch
        )

        XCTAssertEqual(scans.count, 2)
    }

    func testUnresolvedMergeUsesSuppressionKeyAcrossHistoricalTitleVariants() {
        let first = ScanIdentifier.pokemonHistorical(
            PokemonHistoricalScanEvidence(number: number, titleCandidates: ["one"])
        )
        let second = ScanIdentifier.pokemonHistorical(
            PokemonHistoricalScanEvidence(number: number, titleCandidates: ["two"])
        )

        var scans = UnresolvedScan.merging(
            [],
            with: ScanSubject(identifier: first),
            reason: .noConfirmedMatch
        )
        scans = UnresolvedScan.merging(
            scans,
            with: ScanSubject(identifier: second),
            reason: .noConfirmedMatch
        )

        XCTAssertEqual(scans.count, 1)
        XCTAssertEqual(scans[0].titleCandidates.sorted(), ["one", "two"])
    }

    func testUnresolvedReasonRequiresExactIdentifierAndExplicitProviderNotFound() throws {
        let promo = try XCTUnwrap(ScanParser.parsePokemon(["MEP 095"]))
        XCTAssertEqual(
            UnresolvedReason.reason(for: promo, error: TCGdexError.cardNotFound),
            .noCatalogEntry
        )
        XCTAssertEqual(
            UnresolvedReason.reason(for: promo, error: TCGdexError.identityMismatch),
            .noConfirmedMatch
        )

        let magic = ScanIdentifier.magic(
            setCode: "TST",
            collectorNumber: "001",
            language: "en"
        )
        XCTAssertEqual(
            UnresolvedReason.reason(for: magic, error: ScryfallError.cardNotFound),
            .noCatalogEntry
        )
        XCTAssertEqual(
            UnresolvedReason.reason(for: magic, error: ScryfallError.unsupportedPrinting),
            .noConfirmedMatch
        )

        let historical = ScanIdentifier.pokemonHistorical(
            PokemonHistoricalScanEvidence(number: number, titleCandidates: ["gengar"])
        )
        XCTAssertEqual(
            UnresolvedReason.reason(for: historical, error: PokemonHistoricalCatalogError.unsupported),
            .noConfirmedMatch
        )
    }

    func testUnresolvedMergeKeepsLatestFailureReasonAndEvidence() throws {
        let identifier = try XCTUnwrap(ScanParser.parsePokemon(["MEP 095"]))
        let subject = ScanSubject(identifier: identifier)
        var scans = UnresolvedScan.merging([], with: subject, reason: .noCatalogEntry)
        let existingRowID = try XCTUnwrap(scans.first?.id)
        scans = UnresolvedScan.merging(scans, with: subject, reason: .noConfirmedMatch)

        XCTAssertEqual(scans.count, 1)
        XCTAssertEqual(scans[0].id, existingRowID)
        XCTAssertEqual(scans[0].reason, .noConfirmedMatch)

        var reversed = UnresolvedScan.merging(
            [],
            with: subject,
            reason: .noConfirmedMatch
        )
        reversed = UnresolvedScan.merging(
            reversed,
            with: subject,
            reason: .saveFailed(inMemoryCandidateID: nil),
            matchingID: reversed.first?.id
        )
        XCTAssertEqual(reversed.count, 1, "A retry updates its exact recovery row")
        XCTAssertEqual(reversed.first?.reason, .saveFailed(inMemoryCandidateID: nil))
        let acquisitionID = UUID()
        reversed = UnresolvedScan.merging(reversed, with: subject,
            reason: .saveFailed(inMemoryCandidateID: nil), acquisitionID: acquisitionID)
        XCTAssertEqual(reversed.count, 2, "A different acquisition must retain its own failed save")
        XCTAssertEqual(reversed.last?.id, acquisitionID)
    }

    func testMergedDirectCodeReadKeepsInferenceGateDisabledAndRetainsTitleEvidence() throws {
        let identifier = try XCTUnwrap(ScanParser.parsePokemon("ASC 015/217"))
        var scans = UnresolvedScan.merging(
            [],
            with: ScanSubject(identifier: identifier),
            reason: .lookupFailed
        )
        scans = UnresolvedScan.merging(
            scans,
            with: ScanSubject(identifier: identifier, inferredNameReadings: ["dustox"]),
            reason: .lookupFailed
        )

        XCTAssertNil(scans[0].subject.inferredNameReadings)
        XCTAssertEqual(scans[0].requestEvidence.titleReadings, ["dustox"])
    }
}
