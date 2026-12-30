import XCTest
@testable import TradingCardScanner

final class ScanParserTests: XCTestCase {
    func testUnnumberedEnergyRequiresMatchingHeaderAndCopyrightInTheSameFrame() throws {
        let profile = RecognitionProfile.pokemonOnly
        let title = RecognizedLine(text: "ENERGY", boundingBox: .init(x: 0.04, y: 0.94, width: 0.30, height: 0.03))
        for (year, footer, fullFooter) in [
            (2013, "©2013 Pokémon", "©2013 Pokémon"),
            (2017, "C2017 Pokémon", "©2017 Pokémon"),
            (2019, "©2019 Pokémon", "©2019 Pokémon"),
            (2020, "©2020 Pokémon / Nintendo / Creatures / GAME FREAK", "©2020 Pokémon / Nintendo / Creatures / GAME FREAK"),
            (2022, "©2022 Pokémon / Nintendo / Creatures / GAME FREAK", "02022 Pokémon / Nintendo / Creatures / GAME FREAK")
        ] {
            let original = [RecognizedLine(text: footer)]
            let full = [title, .init(text: fullFooter, boundingBox: .init(x: 0.03, y: 0.01, width: 0.42, height: 0.015))]
            XCTAssertTrue(profile.needsFullCardText(afterFooterLines: original, outcome: profile.identify(original)))
            guard case let .identified(subject) = profile.identify(footerLines: original, fullCardLines: full) else {
                return XCTFail("Expected an explicit Energy choice for \(year)")
            }
            XCTAssertEqual(subject.identifier.fields, [.init(key: "year", value: String(year))])
            XCTAssertEqual(subject.identifier.displayIdentifier, "\(year) Energy")
            XCTAssertEqual(subject.identifier.catalogGeneration, PokemonCatalogAdapter.generation(for: .bundledSeed))
            XCTAssertEqual(profile.identify(footerLines: original, fullCardLines: full + [.init(text: "163/149")]), .fallbackBlocked)
            XCTAssertEqual(profile.identify(footerLines: original, fullCardLines: Array(full.dropFirst())), .fallbackBlocked)
        }
        let numbered = [RecognizedLine(text: "163/149"), .init(text: "©2017 Pokémon")]
        XCTAssertFalse(profile.needsFullCardText(afterFooterLines: numbered, outcome: profile.identify(numbered)))
        let modernFooter = RecognizedLine(text: "©2022 Pokémon / Nintendo / Creatures / GAME FREAK")
        let icon = RecognizedLine(text: "©", boundingBox: .init(x: 0.35, y: 0.41, width: 0.28, height: 0.19))
        guard case .identified = profile.identify(footerLines: [modernFooter], fullCardLines: [title, icon, modernFooter])
        else { return XCTFail("The Vision reading of the central Psychic icon does not change the footer") }
        XCTAssertEqual(profile.identify(footerLines: [modernFooter],
            fullCardLines: [title, icon, modernFooter, .init(text: "152/159")]), .fallbackBlocked)
        let league = [RecognizedLine(text: "©2009 Pokémon")]
        XCTAssertFalse(profile.needsFullCardText(afterFooterLines: league, outcome: .nothing))
        XCTAssertFalse(profile.needsFullCardText(afterFooterLines: [.init(text: "©2017 Pokémon / Nintendo / Creatures / GAME FREAK")], outcome: .nothing))
        let copyright = [RecognizedLine(text: "©2019 Pokémon")]
        XCTAssertEqual(profile.identify(footerLines: copyright,
            fullCardLines: [.init(text: "ENERGY", boundingBox: .init(x: 0.04, y: 0.45, width: 0.3, height: 0.03)), copyright[0]]), .fallbackBlocked)
        XCTAssertEqual(profile.identify(footerLines: copyright,
            fullCardLines: [title, .init(text: "©2017 Pokémon")]), .fallbackBlocked)
    }

    func testFooterGuideContainsTheReviewedSwordShieldEnergyCopyright() {
        let copyright = CardFramingRegion.cardRelativeRect(x: 0.29, y: 0.011, width: 0.42, height: 0.013)
        XCTAssertTrue(CardFramingRegion.visionRect.contains(copyright))
    }

    func testProductionSVEAuthorityRegistersAll24EnergyFootersWithoutChangingSeed() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "catalog-input", withExtension: "json"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let rows = try XCTUnwrap(object["sets"] as? [[String: Any]])
        let row = try XCTUnwrap(rows.first { $0["providerSetID"] as? String == "sve" })
        let descriptor = try JSONDecoder().decode(PokemonCatalogSetDescriptor.self,
            from: JSONSerialization.data(withJSONObject: row))
        XCTAssertEqual(descriptor.recognitionKind, .energy)
        XCTAssertEqual(descriptor.printedPrefix, "SVE")
        XCTAssertEqual(descriptor.localIDPadWidth, 3)
        XCTAssertNil(descriptor.officialCount, "An Energy footer has no expansion denominator")
        let release = PokemonCatalogRelease(revision: 1, generatedAt: .now,
            sets: PokemonCatalogRegistry.bundledSeed.descriptors + [descriptor])
        try PokemonCatalogRegistry.validate(release)
        let profile = PokemonScanProfile(registry: .init(release: release))
        var keys = Set<ScanSuppressionKey>()
        for number in 1...24 {
            let digits = String(format: "%03d", number)
            let identifier = try XCTUnwrap(profile.parse("SVE EN \(digits)"))
            XCTAssertEqual(identifier.namespace, "energy")
            XCTAssertEqual(identifier.displayIdentifier, "SVE \(digits)")
            guard case let .pokemonEnergy(code, localID, definition) = identifier.legacyIdentity else {
                return XCTFail("SVE must use the existing Energy lookup path")
            }
            XCTAssertEqual(code, "SVE")
            XCTAssertEqual(localID, digits)
            XCTAssertEqual(definition.tcgdexSetID, "sve")
            XCTAssertEqual(profile.parse(["SVE", "EN", digits]), identifier)
            XCTAssertEqual(try JSONDecoder().decode(ScanIdentifierSnapshot.self,
                from: JSONEncoder().encode(ScanIdentifierSnapshot(identifier: identifier))).identifier(), identifier)
            keys.insert(identifier.suppressionKey)
        }
        XCTAssertEqual(keys.count, 24)
        XCTAssertNotEqual(profile.parse("SVE EN 001"), profile.parse("MEE EN 001"))
        for invalid in ["SVE FR 001", "SVE 001/24", "SVE EN 2026", "001"] {
            XCTAssertNil(profile.parse(invalid), invalid)
        }
        XCTAssertNil(PokemonScanProfile.bundledSeed.parse("SVE EN 001"),
            "Only the signed update grants this new authority")
    }

    func testRegisteredEnergyFootersAndSafeNegativeEvidence() throws {
        let profile = PokemonScanProfile.bundledSeed
        for number in ["001", "005", "007", "008", "009", "013", "015", "016"] {
            for lines in [["MEE EN \(number)"], ["MEEEN \(number)"], ["MEE \(number)"],
                          ["MEE", "EN", number], ["MEEEN", number], ["MEE", number]] {
                let id = try XCTUnwrap(profile.parse(lines), lines.joined(separator: " | "))
                XCTAssertEqual(id.namespace, "energy")
                XCTAssertEqual(id.displayIdentifier, "MEE \(number)")
                XCTAssertEqual(try JSONDecoder().decode(ScanIdentifierSnapshot.self,
                    from: JSONEncoder().encode(ScanIdentifierSnapshot(identifier: id))).identifier(), id)
            }
        }
        XCTAssertEqual(profile.parse("MEE EN OI3"), profile.parse("MEE EN 013"))
        XCTAssertTrue(profile.customWords.contains("MEE"))
        for lines in [["XYZ EN 013"], ["013"], ["015"], ["MEE EN 2026"], ["MEE 013/8"],
                      ["MEE 013/16"], ["MEE 013/128"], ["MEE 013 / 8"], ["MEE FR 013"], ["MEEFR013"],
                      ["MEE", "FR", "013"], ["MEE", "unrelated card body", "013"],
                      ["MEE EN 013", "015"], ["MEE EN 013", "MEE EN 015"]] {
            XCTAssertNil(profile.parse(lines), lines.joined(separator: " | "))
        }
        XCTAssertNil(profile.parse("30C 013"))
        XCTAssertNil(profile.parse("30C 013/16"))
        XCTAssertNotNil(profile.parse("MEP EN 013"))
        XCTAssertNotNil(profile.parse("30C EN 013/128"))
        XCTAssertNil(profile.parse("MEP FR 013"))
        XCTAssertNil(profile.parse("MEP 013/128"))
        XCTAssertNil(profile.parse("SVE EN 013"), "Do not onboard unrelated Energy families")
        let ids = try ["MEE EN 013", "MEE EN 015", "MEP EN 013", "30C 013/128"].map {
            try XCTUnwrap(profile.parse($0))
        }
        XCTAssertEqual(Set(ids).count, 4)
        XCTAssertEqual(Set(ids.map(\.suppressionKey)).count, 4)
        var window = CandidateConfirmationWindow()
        XCTAssertNil(window.observeSubject(.init(identifier: ids[0])))
        XCTAssertEqual(window.observeSubject(.init(identifier: ids[0]))?.identifier, ids[0])
        XCTAssertNil(window.observeSubject(.init(identifier: ids[1])))
        XCTAssertEqual(window.observeSubject(.init(identifier: ids[1]))?.identifier, ids[1])
    }

    func testEnergySplitObservationsRequireNearbyGeometry() {
        let profile = PokemonScanProfile.bundledSeed
        func line(_ text: String, _ x: Double) -> RecognizedLine {
            .init(text: text, boundingBox: CGRect(x: x, y: 0.3, width: 0.1, height: 0.05))
        }
        guard case .identified = profile.parseOutcome([line("MEE", 0.1), line("EN", 0.22), line("013", 0.34)]) else {
            return XCTFail("Adjacent footer should resolve")
        }
        XCTAssertEqual(profile.parseOutcome([line("MEE", 0.05), line("EN", 0.2), line("013", 0.8)]), .nothing)
    }
    func testPokemonForeignFooterBlocksEnglishResolutionAndSecondaryFallback() throws {
        let profile = PokemonScanProfile.bundledSeed
        for text in ["SVI FR 001/198", "GSVIFR 001/198", "GSVIFR001/198", "SVI • DE 001/198",
                     "SVI ES 001/198", "SVP FR 001", "SVI PT 001/198"] {
            XCTAssertNil(profile.parse(text), text)
            XCTAssertEqual(profile.parseOutcome([text]), .rejected(.init(
                reason: "pokemon-non-english-footer", blocksFallbackRecognition: true)), text)
        }
        let split = ["G", "SVI", "FR", "001/198"]
        XCTAssertNil(profile.parse(split))
        let registry = try GameRecognitionRegistry(recognizers: [PokemonRecognitionAdapter(profile: profile)])
        XCTAssertEqual(registry.identify(split.map { .init(text: $0) }), .fallbackBlocked)
        XCTAssertNotNil(profile.parse("GSVIEN 001/198"))
        XCTAssertNotNil(profile.parse(["SVI", "EN", "001/198"]))
        XCTAssertNotNil(profile.parse("SVI 001/198"), "Earlier/missing language marks remain supported")
        XCTAssertNotNil(profile.parse(["SVI 001/198", "Illus. FR Artist"]), "Unrelated artist initials are not language evidence")
    }

    private struct FixedRecognizer: GameRecognitionAdapter {
        let game: CardGame
        let outcome: GameRecognitionOutcome
        var customWords: [String] { ["SHARED", game.rawValue] }
        func identify(_ lines: [RecognizedLine]) -> GameRecognitionOutcome { outcome }
    }

    func testConfirmationDoesNotMixCatalogGenerationsButSuppressionRemainsStable() throws {
        func subject(_ generation: String) throws -> ScanSubject {
            ScanSubject(identifier: try ScanIdentifier(game: .onePiece, namespace: "numbered-card",
                fields: [.init(key: "number", value: "OP01-120"), .init(key: "language", value: "en")],
                displayIdentifier: "OP01-120", suppressionIdentity: "OP01-120",
                catalogGeneration: generation))
        }
        let old = try subject("release-1")
        let current = try subject("release-2")
        XCTAssertNotEqual(old.identifier, current.identifier)
        XCTAssertEqual(old.suppressionKey, current.suppressionKey)
        var window = CandidateConfirmationWindow()
        XCTAssertNil(window.observeSubject(old))
        XCTAssertNil(window.observeSubject(current))
        XCTAssertEqual(window.observeSubject(current), current)
        let bytes = try JSONEncoder().encode(ScanIdentifierSnapshot(identifier: current.identifier))
        let restored = try JSONDecoder().decode(ScanIdentifierSnapshot.self, from: bytes).identifier()
        XCTAssertEqual(restored.catalogGeneration, "release-2")
        XCTAssertEqual(restored, current.identifier)
    }

    func testRegistryAggregatesZeroOneAndCompetingGameIdentities() throws {
        let pokemon = ScanSubject(identifier: ScanParser.parsePokemon("OBF 223/197")!)
        let magic = ScanSubject(identifier: .magic(setCode: "ECL", collectorNumber: "0218", language: "en"))
        let onePiece = ScanSubject(identifier: try ScanIdentifier(game: .onePiece, namespace: "numbered-card",
            fields: [.init(key: "number", value: "OP01-120"), .init(key: "language", value: "en")],
            displayIdentifier: "OP01-120", suppressionIdentity: "OP01-120"))
        XCTAssertEqual(try GameRecognitionRegistry(recognizers: []).identify([]), .nothing)
        for subject in [pokemon, magic, onePiece] {
            let registry = try GameRecognitionRegistry(recognizers: [
                FixedRecognizer(game: subject.game, outcome: .identified(subject))
            ])
            XCTAssertEqual(registry.identify([]), .identified(subject))
        }
        let competing: [any GameRecognitionAdapter] = [
            FixedRecognizer(game: .pokemon, outcome: .identified(pokemon)),
            FixedRecognizer(game: .onePiece, outcome: .identified(onePiece))
        ]
        XCTAssertEqual(try GameRecognitionRegistry(recognizers: competing).identify([]), .ambiguous)
        XCTAssertEqual(try GameRecognitionRegistry(recognizers: competing.reversed()).identify([]), .ambiguous)
    }

    func testHardAmbiguityBlocksValidPrimaryAndSoftRejectionDoesNot() throws {
        let subject = ScanSubject(identifier: ScanParser.parsePokemon("OBF 223/197")!)
        let primary = FixedRecognizer(game: .pokemon, outcome: .identified(subject))
        let ambiguous = FixedRecognizer(game: .onePiece, outcome: .ambiguous)
        let rejected = FixedRecognizer(game: .magic,
            outcome: .rejected(.init(reason: "Spatial evidence", blocksFallbackRecognition: true)))
        XCTAssertEqual(try GameRecognitionRegistry(recognizers: [primary, ambiguous]).identify([]), .ambiguous)
        XCTAssertEqual(try GameRecognitionRegistry(recognizers: [primary, rejected]).identify([]), .identified(subject))
        XCTAssertEqual(try GameRecognitionRegistry(recognizers: [rejected]).identify([]), .fallbackBlocked)
        let softMiss = FixedRecognizer(game: .magic,
            outcome: .rejected(.init(reason: "Unsupported marker", blocksFallbackRecognition: false)))
        XCTAssertEqual(try GameRecognitionRegistry(recognizers: [softMiss]).identify([]), .nothing)
    }

    func testDuplicateRecognizerRegistrationIsRejectedAndVocabularyIsDeterministic() throws {
        let pokemon = FixedRecognizer(game: .pokemon, outcome: .nothing)
        let magic = FixedRecognizer(game: .magic, outcome: .nothing)
        XCTAssertThrowsError(try GameRecognitionRegistry(recognizers: [pokemon, pokemon]))
        let registry = try GameRecognitionRegistry(recognizers: [pokemon, magic])
        XCTAssertEqual(registry.customWords, ["SHARED", "magic", "pokemon"])
    }

    func testPokemonInternalAmbiguityCannotBecomeAMagicIdentification() {
        let profile = RecognitionProfile(magic: MagicScanProfile(definitions: [.init(code: "ECL", printedSize: nil)]))
        XCTAssertEqual(profile.identify(["OBF 223/197", "OBF 224/197", "ECL 0218 EN"]), .ambiguous)
        XCTAssertEqual(profile.identify(["OBF 223/197 OBF 224/197"]), .ambiguous)
    }

    func testMagicInternalAmbiguityCannotBecomeAPokemonIdentification() {
        let profile = RecognitionProfile(magic: MagicScanProfile(definitions: [.init(code: "ECL", printedSize: nil)]))
        XCTAssertEqual(profile.identify(["OBF 223/197", "ECL 0218 EN", "ECL 0219 EN"]), .ambiguous)
    }

    func testStandardIdentifier() {
        XCTAssertEqual(ScanParser.parsePokemon("OBF 223/197")?.displayIdentifier, "OBF 223/197")
    }

    func testMergedSetCodeAndNumber() {
        XCTAssertEqual(ScanParser.parsePokemon("OBF223/197")?.displayIdentifier, "OBF 223/197")
    }

    func testMergedRegulationMarkAndNumber() {
        XCTAssertEqual(ScanParser.parsePokemon("OBF G223/197")?.displayIdentifier, "OBF 223/197")
    }

    func testCommonLetterOneConfusion() {
        XCTAssertEqual(ScanParser.parsePokemon("OBF 223/l97")?.displayIdentifier, "OBF 223/197")
    }

    func testLeadingZeroLocalID() {
        guard case let .pokemon(_, cardNumber, _, _)? = ScanParser.parsePokemon("MEW 006/165")?.legacyIdentity else {
            return XCTFail("Expected a Pokémon identifier")
        }
        XCTAssertEqual(cardNumber, "006")
    }

    func testModernPokemonCollectorSuffixIsPreserved() {
        guard case let .pokemon(_, cardNumber, _, _)? = ScanParser.parsePokemon("PBL 040a/084")?.legacyIdentity else {
            return XCTFail("Expected a suffix-bearing Pokémon identifier")
        }
        XCTAssertEqual(cardNumber, "040a")
        XCTAssertEqual(ScanParser.parsePokemon("PBL 040a/084")?.displayIdentifier, "PBL 40a/84")
        XCTAssertNotEqual(
            ScanParser.parsePokemon("PBL 040a/084"),
            ScanParser.parsePokemon("PBL 040/084")
        )
    }

    func testBlackStarPromoPrefixesResolveWithoutInventingADenominator() {
        let fixtures: [(text: String, setID: String, localID: String, display: String)] = [
            ("DP01", "dpp", "DP01", "DP 01"),
            ("HGSS 01", "hgssp", "HGSS01", "HGSS 01"),
            ("BW01", "bwp", "BW01", "BW 01"),
            ("XY 01", "xyp", "XY01", "XY 01"),
            ("SM01", "smp", "SM01", "SM 01"),
            ("SWSH001", "swshp", "SWSH001", "SWSH 001"),
            ("SVP EN 001", "svp", "001", "SVP 001"),
            ("MEP EN 083", "mep", "083", "MEP 083")
        ]

        for fixture in fixtures {
            guard case let .pokemonPromo(_, localID, definition)? = ScanParser.parsePokemon(fixture.text)?.legacyIdentity else {
                return XCTFail("Expected promo identifier for \(fixture.text)")
            }
            XCTAssertEqual(definition.tcgdexSetID, fixture.setID)
            XCTAssertEqual(localID, fixture.localID)
            XCTAssertEqual(ScanParser.parsePokemon(fixture.text)?.displayIdentifier, fixture.display)
        }
    }

    func testMEPPromoNumbersAreNotLocallyCapped() {
        for localID in ["095", "101"] {
            guard case let .pokemonPromo(prefix, parsedLocalID, definition)? =
                    ScanParser.parsePokemon(["MEP \(localID)"])?.legacyIdentity else {
                return XCTFail("Expected MEP promo identifier for MEP \(localID)")
            }
            XCTAssertEqual(prefix, "MEP")
            XCTAssertEqual(parsedLocalID, localID)
            XCTAssertEqual(definition.tcgdexSetID, "mep")
        }
    }

    func testDPPromosAndHGSSPromosPreserveEveryPublishedCollectorID() throws {
        // TCGdex English set inventories captured 2026-11-01 contain DP01–DP56
        // and HGSS01–HGSS25. The provider prefix is part of each local ID.
        for (prefix, setID, count) in [("DP", "dpp", 56), ("HGSS", "hgssp", 25)] {
            for number in 1...count {
                let localID = prefix + String(format: "%02d", number)
                for footer in [localID, "\(prefix) \(String(format: "%02d", number))"] {
                    let identifier = try XCTUnwrap(ScanParser.parsePokemon(footer), footer)
                    guard case let .pokemonPromo(parsedPrefix, parsedLocalID, definition) = identifier.legacyIdentity else {
                        return XCTFail("Expected exact promo identity for \(footer)")
                    }
                    XCTAssertEqual(parsedPrefix, prefix)
                    XCTAssertEqual(parsedLocalID, localID)
                    XCTAssertEqual(definition.tcgdexSetID, setID)
                }
            }
        }
        for footer in ["DP00", "HGSS00", "DP01a", "HGSS01a", "DP FR 01", "HGSS FR 01", "ADP01", "AHGSS01"] {
            XCTAssertNil(ScanParser.parsePokemon(footer), footer)
        }
    }

    func testLetteredPromosAndPromoMisreadsResolveToTheirOwnCard() throws {
        for (text, expected) in [("XY150a", "XY150a"), ("XY67A", "XY67a"), ("XY 200a", "XY200a"),
                                 ("\u{0425}\u{0423}198\u{0430}", "XY198a"), ("XY150", "XY150"),
                                 ("HGS503", "HGSS03"), ("SVP EN) 186", "186")] {
            guard case let .pokemonPromo(_, localID, _)? = ScanParser.parsePokemon([text])?.legacyIdentity else {
                XCTFail(text); continue
            }
            XCTAssertEqual(localID, expected, text)
        }
        // Only the letters that were really printed count.
        for text in ["XY150b", "XY151a", "SM150a", "XY150ab"] {
            XCTAssertNil(ScanParser.parsePokemon([text]), text)
        }
    }

    func testPromoPrefixesDoNotDiscardASeparatedDenominator() {
        for prefix in PokemonPromoCodeMap.codes {
            for footer in ["\(prefix) 001/198", "\(prefix) 001 /198", "\(prefix) 001 / 198"] {
                XCTAssertNil(ScanParser.parsePokemon(footer), footer)
            }
        }
    }

    func testPromoParserDoesNotReinterpretModernExpansionIdentifier() {
        XCTAssertEqual(ScanParser.parsePokemon("OBF 223/197")?.displayIdentifier, "OBF 223/197")
        XCTAssertNil(ScanParser.parsePokemon("MEP 083/084"))
    }

    func testCurrentMegaEvolutionSets() {
        guard case let .pokemon(_, _, _, megSet)? = ScanParser.parsePokemon("MEG001/132")?.legacyIdentity,
              case let .pokemon(_, _, _, ascSet)? = ScanParser.parsePokemon("ASC217/217")?.legacyIdentity else {
            return XCTFail("Expected current Pokémon set identifiers")
        }
        XCTAssertEqual(megSet.tcgdexSetID, "me01")
        XCTAssertEqual(ascSet.tcgdexSetID, "me02.5")
    }

    func testPokemonSetCodeFooterSpacingAndLanguageSuffixes() {
        for footer in [
            "I ASC EN 015/217",
            "IASC EN 015/217",
            "I ASCEN 015/217",
            "ASCEN015/217",
            "G PAL EN 015/193"
        ] {
            XCTAssertNotNil(ScanParser.parsePokemon(footer), footer)
        }
        XCTAssertEqual(
            ScanParser.parsePokemon("I ASC EN 015/217")?.displayIdentifier,
            "ASC 15/217"
        )
        XCTAssertEqual(
            ScanParser.parsePokemon("G PAL EN 015/193")?.displayIdentifier,
            "PAL 15/193"
        )
    }

    func testPokemonCodeRegexVocabularyHasNoRegulationOrLanguageCollisions() {
        let codes = PokemonScanProfile.bundledSeed.vocabulary.expansionCodes
        for code in codes {
            for otherCode in codes where code != otherCode {
                for mark in ["D", "E", "F", "G", "H", "I", "J"] {
                    XCTAssertNotEqual(code, mark + otherCode)
                }
                XCTAssertNotEqual(code, otherCode + "EN")
            }
        }
        XCTAssertEqual(ScanParser.parsePokemon("DRI 010/182")?.displayIdentifier, "DRI 10/182")
    }

    func testDenominatorInferenceRequiresOneKnownOwnerAndAnEnabledExpansion() throws {
        let registry = PokemonCatalogRegistry.bundledSeed
        var knownCounts = Dictionary(
            registry.descriptors.compactMap { descriptor in
                descriptor.officialCount.map { (descriptor.providerSetID, $0) }
            },
            uniquingKeysWith: { _, latest in latest }
        )
        knownCounts["legacy-svi-count"] = 198
        knownCounts["legacy-gym-count"] = 132
        knownCounts["legacy-black-white-count"] = 86
        let profile = PokemonScanProfile(
            registry: registry,
            knownOfficialCounts: knownCounts
        )

        let asc = try XCTUnwrap(profile.inferredIdentifier(from: officialNumber("15/217")))
        XCTAssertEqual(asc.displayIdentifier, "ASC 15/217")
        XCTAssertNil(profile.inferredIdentifier(from: officialNumber("198/198")))
        XCTAssertNil(profile.inferredIdentifier(from: officialNumber("132/132")))
        XCTAssertNil(profile.inferredIdentifier(from: officialNumber("86/86")))
        XCTAssertNil(PokemonScanProfile(registry: registry).inferredIdentifier(
            from: officialNumber("15/217")
        ))
    }

    func testPokemonNameMatcherUsesBoundedFuzzyAndSpacingAgreement() {
        XCTAssertTrue(PokemonNameMatcher.agrees(cardName: "Raboot", readings: ["reboot"]))
        XCTAssertTrue(PokemonNameMatcher.agrees(cardName: "Dustox", readings: ["dust ox"]))
        XCTAssertFalse(PokemonNameMatcher.agrees(cardName: "Mew", readings: ["New"]))
    }

    /// `N` may be read exactly, but as stray OCR it must not suppress a longer
    /// title from the same footer that OCR read only approximately.
    func testShortExactTitleCannotHideAnApproximateLongerTitle() {
        let names = ["N", "Steven's Advice"]
        XCTAssertEqual(PokemonNameMatcher.matches(names, readings: ["N"]), [0])
        XCTAssertEqual(PokemonNameMatcher.matches(names, readings: ["n", "Steven's Advicc"]), [0, 1])
        XCTAssertEqual(PokemonNameMatcher.matches(names, readings: ["Steven's Advice", "n"]), [0, 1])
        XCTAssertEqual(PokemonNameMatcher.matches(names, readings: ["Steven's Advice"]), [1])
        XCTAssertEqual(PokemonNameMatcher.matches(["AZ", "Azelf"], readings: ["az"]), [0])
        XCTAssertTrue(PokemonNameMatcher.matches(["Nidoking"], readings: ["n"]).isEmpty)
    }

    func testDeltaSpeciesTitleDoesNotEliminateItsClassicReprint() {
        for reading in ["Metagross", "Metagross δ", "Metagros δ"] {
            XCTAssertEqual(
                PokemonNameMatcher.matches(["Metagross δ", "Metagross"], readings: [reading]),
                [0, 1],
                reading
            )
        }
        XCTAssertFalse(PokemonNameMatcher.agrees(cardName: "Metang", readings: ["Metagross δ"]))
        XCTAssertFalse(PokemonNameMatcher.agrees(cardName: "Pikachu VMAX", readings: ["Pikachu"]))
    }

    /// Diamond & Pearl-era titles include a level that most catalog names omit.
    func testPrintedLevelIsNotPartOfAPokemonName() {
        for reading in ["Palkia LV.X", "palkia lvx", "palkia iv z", "palkia i x", "Palkia LV.42"] {
            XCTAssertTrue(PokemonNameMatcher.agrees(cardName: "Palkia", readings: [reading]), reading)
            XCTAssertFalse(PokemonNameMatcher.agrees(cardName: "Dialga", readings: [reading]), reading)
        }
        XCTAssertTrue(PokemonNameMatcher.agrees(cardName: "Luxray GL LV.X", readings: ["luxray gl iv x"]))
        // Suffixes that do name a different card are kept, and a level alone is not a name.
        XCTAssertFalse(PokemonNameMatcher.agrees(cardName: "Origin Forme Palkia", readings: ["Origin Forme Palkia VSTAR"]))
        XCTAssertFalse(PokemonNameMatcher.agrees(cardName: "Mewtwo", readings: ["Mewtwo EX"]))
        XCTAssertEqual(PokemonNameMatcher.matches(["Porygon", "Porygon-Z"], readings: ["Porygon-Z LV.X"]), [1])
        XCTAssertFalse(PokemonNameMatcher.agrees(cardName: "Palkia", readings: ["LV.X", "hp 120"]))
    }

    /// The professor is printed separately in small type OCR may miss.
    func testParenthesizedQualifierIsOptional() {
        let name = "Professor's Research (Professor Magnolia)"
        for reading in ["Professor's Research", "Professors Researeh", "Professor's Research Professor Magnolia"] {
            XCTAssertTrue(PokemonNameMatcher.agrees(cardName: name, readings: [reading]), reading)
        }
        XCTAssertTrue(PokemonNameMatcher.agrees(cardName: "Boss's Orders (Giovanni)", readings: ["Boss's Orders"]))
        XCTAssertFalse(PokemonNameMatcher.agrees(cardName: name, readings: ["Professor Magnolia"]))
        XCTAssertFalse(PokemonNameMatcher.agrees(cardName: name, readings: ["Boss's Orders"]))
    }

    /// Bottom halves wrap the title; top halves show it only in the sideways
    /// title and the sentence naming the other half. 101/102 prints "Dialga & Palkia".
    func testTwoPokemonLegendNeedsBothNamesInAnyOrder() {
        let name = "Palkia & Dialga LEGEND"
        for readings in [["Dialga &", "Palkia LEGEND"], ["Dialga &", "PalkiaLEGEND"],
                         ["with the other half of Dialga & Palkia LEGEND."]] {
            XCTAssertEqual(PokemonNameMatcher.matches(["Psychic Energy", name], readings: readings), [1])
        }
        for readings in [["Palkia LEGEND"], ["Dialga"], ["LEGEND"]] {
            XCTAssertFalse(PokemonNameMatcher.agrees(cardName: name, readings: readings))
        }
        XCTAssertFalse(PokemonNameMatcher.agrees(cardName: "Dialga & Palkia GX", readings: ["Dialga &", "Palkia"]))
    }

    /// The header fits every Energy sharing a number, never another card, and
    /// gives way to any name that was read.
    func testEnergyHeaderMatchesEveryEnergyOnlyWithoutAName() {
        let header = ["energy"]
        XCTAssertEqual(PokemonNameMatcher.matches(["Fighting Energy", "Palkia", "Pokémon Fan Club"], readings: header), [0])
        XCTAssertEqual(PokemonNameMatcher.matches(["Darkness Energy", "Aqua Energy", "Lanturn"], readings: header), [0, 1])
        XCTAssertEqual(PokemonNameMatcher.matches(["Fighting Energy", "Palkia"], readings: ["energy", "palkia"]), [1])
        for name in ["Holon Energy FF", "Blend Energy Grass Fire Psychic Darkness", "Rainbow Energy δ"] {
            XCTAssertTrue(PokemonNameMatcher.agrees(cardName: name, readings: header), name)
        }
        for name in ["Energy Switch", "Energy Removal 2", "Super Energy Removal", "Ancient Booster Energy Capsule",
                     "Team Galactic's Invention G-101 Energy Gain"] {
            XCTAssertFalse(PokemonNameMatcher.agrees(cardName: name, readings: header), name)
        }
    }

    func testDenominatorInferencePreservesClassicFooterCollisions() {
        let registry = PokemonCatalogRegistry.bundledSeed
        let profile = PokemonScanProfile(
            registry: registry,
            knownOfficialCounts: ["swsh8": 264, "swsh9": 172, "sv02": 193]
        )
        for footer in ["114/264", "123/172", "203/193"] {
            XCTAssertNil(profile.inferredIdentifier(from: officialNumber(footer)), footer)
        }
        XCTAssertNotNil(profile.inferredIdentifier(from: officialNumber("1/193")))
    }

    func testConfirmationWindowPrefersCodeReadAndMergesHistoricalReadings() throws {
        let code = try XCTUnwrap(ScanParser.parsePokemon("ASC 015/217"))
        let inferred = ScanSubject(
            identifier: code,
            inferredNameReadings: ["dustox"]
        )
        var codeWindow = CandidateConfirmationWindow()
        XCTAssertNil(codeWindow.observeSubject(inferred))
        XCTAssertEqual(
            codeWindow.observeSubject(ScanSubject(identifier: code)),
            ScanSubject(identifier: code)
        )

        let first = historicalIdentifier("15/217", titles: ["dustox"])
        let second = historicalIdentifier("15/217", titles: ["dust ox"])
        var historicalWindow = CandidateConfirmationWindow()
        XCTAssertNil(historicalWindow.observeSubject(ScanSubject(identifier: first)))
        let confirmed = try XCTUnwrap(
            historicalWindow.observeSubject(ScanSubject(identifier: second))
        )
        guard case let .pokemonHistorical(evidence) = confirmed.identifier.legacyIdentity else {
            return XCTFail("Expected merged historical evidence")
        }
        XCTAssertEqual(evidence.titleCandidates, ["dust ox", "dustox"])
    }

    func testSetCodeEmbeddedInIllustratorNameIsIgnored() {
        XCTAssertEqual(
            ScanParser.parsePokemon("ILLUS. MASCAGNI OBF 223/197")?.displayIdentifier,
            "OBF 223/197"
        )
    }

    func testLineStructureKeepsCodePairedWithItsNumber() {
        XCTAssertEqual(
            ScanParser.parsePokemon(["ILLUS. MASCAGNI", "OBF 223/197"])?.displayIdentifier,
            "OBF 223/197"
        )
    }

    func testTwoValidCardIdentifiersAreTreatedAsAmbiguous() {
        XCTAssertNil(ScanParser.parsePokemon(["SVI 198/198", "OBF 223/197"]))
        XCTAssertNil(ScanParser.parsePokemon("SVI 198/198 OBF 223/197"))
    }

    func testSplitIdentifierFallsBackToJoinedLines() {
        XCTAssertEqual(
            ScanParser.parsePokemon(["OBF", "223/197"])?.displayIdentifier,
            "OBF 223/197"
        )
    }

    func testZeroCardNumberIsRejected() {
        XCTAssertNil(ScanParser.parsePokemon("OBF OOO/197"))
        XCTAssertNil(ScanParser.parsePokemon("OBF 000/197"))
    }

    func testWrongDenominatorIsRejected() {
        XCTAssertNil(ScanParser.parsePokemon("OBF 223/191"))
    }

    func testUnknownSetIsRejected() {
        XCTAssertNil(ScanParser.parsePokemon("XYZ 223/197"))
    }

    // MARK: - Historical Pokémon evidence and strict resolution

    func testHistoricalFooterAndTitleCanBeCapturedInSeparateSteps() throws {
        let number = try XCTUnwrap(
            PokemonHistoricalScanParser.numberEvidence(in: ["066/196"])
        )
        let identifier = try XCTUnwrap(
            PokemonHistoricalScanParser.parse(number: number, titleLines: ["Gengar"])
        )

        guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
            return XCTFail("Expected historical evidence")
        }
        XCTAssertEqual(evidence.number.displayIdentifier, "66/196")
        XCTAssertEqual(evidence.titleCandidates, ["gengar"])
    }

    func testHistoricalNumberRequiresRepeatedObservationBeforeTitleCapture() throws {
        let number = try XCTUnwrap(
            PokemonHistoricalScanParser.numberEvidence(in: ["066/196"])
        )
        var window = HistoricalNumberConfirmationWindow(matchesRequired: 2, windowSize: 4)

        XCTAssertNil(window.observe(number))
        XCTAssertEqual(window.observe(number), number)
    }

    func testHistoricalParserKeepsHoloSubsetDenominatorSeparateFromSetCount() throws {
        let identifier = try XCTUnwrap(
            PokemonHistoricalScanParser.parse(
                numberLines: ["H11/H32"],
                titleLines: ["Houndoom"]
            )
        )
        guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
            return XCTFail("Expected historical Pokémon evidence")
        }
        XCTAssertEqual(evidence.number.localID, "H11")
        XCTAssertEqual(evidence.number.denominator, 32)
        XCTAssertEqual(evidence.number.scheme, .subset(prefix: "H"))
        XCTAssertEqual(identifier.displayIdentifier, "H11/H32")
        XCTAssertEqual(
            PokemonHistoricalIdentityResolver.candidateSetIDs(for: evidence, in: []),
            ["ecard2", "ecard3"]
        )
    }

    func testEveryBundledShinyVaultCardResolvesFromItsPrintedSubsetNumber() async throws {
        // Official checklists: sm115_web_cardlist_en.pdf and
        // swsh45_web_cardlist_en.pdf under assets.pokemon.com/assets/cms2/pdf/
        // trading-card-game/checklist/. SV is part of both printed numbers;
        // dropping it can select an unrelated ordinary expansion card.
        let store = PokemonChecklistStore()
        let loaded = await store.bundledSnapshot()
        let snapshot = try XCTUnwrap(loaded)
        for (setID, denominator, expectedCards) in [("sma", 94, 94), ("swsh4.5sv", 122, 122)] {
            let entry = try XCTUnwrap(snapshot.entry(forProviderID: setID))
            let cards = try XCTUnwrap(snapshot.checklist(for: entry.set.catalogID))
            XCTAssertEqual(Set(cards.map(\.providerID)).count, expectedCards)
            for card in cards {
                let footer = "\(card.collectorNumber)/SV\(denominator)"
                let identifier = try XCTUnwrap(PokemonHistoricalScanParser.parse(
                    numberLines: [footer], titleLines: [card.name]), footer)
                guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
                    return XCTFail("Expected Shiny Vault evidence for \(footer)")
                }
                XCTAssertEqual(evidence.number.scheme, .subset(prefix: "SV"))
                XCTAssertTrue(PokemonHistoricalIdentityResolver.canAttempt(evidence.number))
                XCTAssertEqual(PokemonHistoricalIdentityResolver.candidateSetIDs(
                    for: evidence, in: []), [setID])
                XCTAssertEqual(PokemonOfflineCardFactory.historicalCard(
                    in: snapshot, evidence: evidence)?.providerID, card.providerID, footer)
            }
        }
    }

    func testAllReviewedStandalonePokemonNumbersResolveAgainstTheBundledCatalog() async throws {
        let bundled = await PokemonChecklistStore().bundledSnapshot()
        let snapshot = try XCTUnwrap(bundled)
        let reviewed: [String: [String]] = [
            "pl4": (1...9).map { "AR\($0)" } + ["SH10", "SH11", "SH12"],
            "dp7": ["SH1", "SH2", "SH3"], "pl1": ["SH4", "SH5", "SH6"],
            "pl3": ["SH7", "SH8", "SH9"], "pl2": (1...6).map { "RT\($0)" },
            "col1": (1...11).map { "SL\($0)" },
            "hgss1": ["ONE"], "hgss2": ["TWO"], "hgss3": ["THREE"], "hgss4": ["FOUR"]
        ]
        XCTAssertEqual(reviewed.values.flatMap { $0 }.count, 42)
        for (setID, numbers) in reviewed {
            let entry = try XCTUnwrap(snapshot.entry(forProviderID: setID))
            let cards = try XCTUnwrap(snapshot.checklist(for: entry.set.catalogID))
            for number in numbers {
                let card = try XCTUnwrap(cards.first { $0.collectorNumber.uppercased() == number }, number)
                let identifier = try XCTUnwrap(PokemonHistoricalScanParser.parse(
                    numberLines: [number], titleLines: [card.name]), number)
                guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
                    return XCTFail("Expected standalone Pokémon identity for \(number)")
                }
                XCTAssertEqual(evidence.number.scheme, .standalone)
                XCTAssertNil(evidence.number.denominator)
                XCTAssertEqual(identifier.displayIdentifier, number)
                XCTAssertEqual(PokemonHistoricalIdentityResolver.candidateSetIDs(for: evidence, in: []), [setID])
                XCTAssertEqual(PokemonOfflineCardFactory.historicalCard(in: snapshot, evidence: evidence)?.providerID,
                               card.providerID, "\(setID) \(number)")
            }
        }
        for footer in ["AR10", "AR1/99", "© 2004", "ONE of four", "RT7", "SL12", "DP03-EN001"] {
            XCTAssertNil(PokemonHistoricalScanParser.numberEvidence(in: [footer]), footer)
        }
        XCTAssertEqual(PokemonHistoricalScanParser.numberEvidence(in: ["AR I"])?.localID, "AR1")
        XCTAssertNil(PokemonHistoricalScanParser.numberEvidence(in: ["AR1", "AR2"]))
        let wrongTitle = try XCTUnwrap(PokemonHistoricalScanParser.parse(numberLines: ["AR1"], titleLines: ["Pikachu"]))
        guard case let .pokemonHistorical(evidence) = wrongTitle.legacyIdentity else { return XCTFail("Expected historical evidence") }
        XCTAssertNil(PokemonOfflineCardFactory.historicalCard(in: snapshot, evidence: evidence))
    }

    func testShinyVaultSubsetEvidenceDoesNotAuthorizeOtherNumberingSchemes() throws {
        for footer in ["SV1/TG94", "SV1/GG94", "TG1/SV94", "SVP001/SV94", "SV0/SV94"] {
            XCTAssertNil(PokemonHistoricalScanParser.numberEvidence(in: [footer]), footer)
        }
        for footer in ["SV1/SV93", "SV1/SV95", "SV001/SV121", "SV001/SV123", "SV1/SV198"] {
            let number = try XCTUnwrap(PokemonHistoricalScanParser.numberEvidence(in: [footer]), footer)
            XCTAssertFalse(PokemonHistoricalIdentityResolver.canAttempt(number), footer)
            XCTAssertTrue(PokemonHistoricalIdentityResolver.candidateSetIDs(for: number, in: []).isEmpty, footer)
        }
        let ordinary = try XCTUnwrap(PokemonHistoricalScanParser.numberEvidence(in: ["1/94"]))
        XCTAssertEqual(ordinary.scheme, .officialSet)
        XCTAssertTrue(PokemonHistoricalIdentityResolver.candidateSetIDs(for: ordinary, in: []).isEmpty)
        XCTAssertNil(PokemonHistoricalScanParser.numberEvidence(in: ["SV001/SV122", "SV1/SV94"]),
            "Different Shiny Vault sets in one frame must remain ambiguous")
    }

    func testHistoricalParserTreatsOrdinaryNumberAsOfficialSetScheme() throws {
        let identifier = try XCTUnwrap(
            PokemonHistoricalScanParser.parse(
                numberLines: ["62/132"],
                titleLines: ["Blaine's Growlithe"]
            )
        )
        guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
            return XCTFail("Expected historical Pokémon evidence")
        }
        XCTAssertEqual(evidence.number.scheme, .officialSet)
        XCTAssertEqual(evidence.titleCandidates, ["blaine s growlithe"])
        let directory = try historicalDirectory([
            ("gym1", 132, 132),
            ("gym2", 132, 132),
            ("me01", 132, 132),
            ("different", 131, 132)
        ])
        XCTAssertEqual(
            PokemonHistoricalIdentityResolver.candidateSetIDs(for: evidence, in: directory),
            ["gym1", "gym2", "me01"]
        )
    }

    func testHistoricalCollectorSuffixIsIdentityNotDecoration() throws {
        let identifier = try XCTUnwrap(
            PokemonHistoricalScanParser.parse(
                numberLines: ["40a/70"],
                titleLines: ["Example"]
            )
        )
        guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
            return XCTFail("Expected historical evidence")
        }
        XCTAssertEqual(evidence.number.localID, "40a")

        let candidates = [
            historicalCard("set-40", set: "set", number: "40", name: "Example"),
            historicalCard("set-40a", set: "set", number: "40a", name: "Example")
        ]
        XCTAssertEqual(
            PokemonHistoricalIdentityResolver.resolve(
                evidence,
                candidateSetIDs: ["set"],
                in: candidates
            ),
            .unique(candidates[1])
        )
    }

    func testHistoricalParserRejectsMismatchedSubsetPrefixes() {
        XCTAssertNil(
            PokemonHistoricalScanParser.parse(
                numberLines: ["H11/TG32"],
                titleLines: ["Houndoom"]
            )
        )
    }

    func testGymNameNumberDenominatorCollisionIsAmbiguous() throws {
        let evidence = try historicalEvidence(number: "62/132", title: "Blaine's Growlithe")
        let cards = [
            historicalCard("gym1-62", set: "gym1", number: "62", name: "Blaine's Growlithe"),
            historicalCard("gym2-62", set: "gym2", number: "62", name: "Blaine's Growlithe")
        ]

        guard case let .ambiguous(matches) = PokemonHistoricalIdentityResolver.resolve(
            evidence,
            candidateSetIDs: ["gym1", "gym2"],
            in: cards
        ) else {
            return XCTFail("A real cross-set collision must never select the first candidate")
        }
        XCTAssertEqual(matches.map(\.providerID), ["gym1-62", "gym2-62"])
    }

    func testEveryKnownGymIdenticalNameAndNumberPairRemainsAmbiguous() throws {
        let collisions: [(String, String)] = [
            ("62", "Blaine's Growlithe"),
            ("127", "Fighting Energy"),
            ("128", "Fire Energy"),
            ("129", "Grass Energy"),
            ("130", "Lightning Energy"),
            ("131", "Psychic Energy"),
            ("132", "Water Energy")
        ]

        for (number, name) in collisions {
            let evidence = try historicalEvidence(number: "\(number)/132", title: name)
            let cards = [
                historicalCard("gym1-\(number)", set: "gym1", number: number, name: name),
                historicalCard("gym2-\(number)", set: "gym2", number: number, name: name)
            ]
            guard case .ambiguous = PokemonHistoricalIdentityResolver.resolve(
                evidence,
                candidateSetIDs: ["gym1", "gym2"],
                in: cards
            ) else {
                return XCTFail("\(name) \(number)/132 must remain ambiguous")
            }
        }
    }

    func testBothKnownECardHoloCollisionsRemainAmbiguous() throws {
        for (number, name) in [("H2", "Arcanine"), ("H11", "Houndoom")] {
            let evidence = try historicalEvidence(number: "\(number)/H32", title: name)
            let cards = [
                historicalCard("ecard2-\(number)", set: "ecard2", number: number, name: name),
                historicalCard("ecard3-\(number)", set: "ecard3", number: number, name: name)
            ]
            guard case .ambiguous = PokemonHistoricalIdentityResolver.resolve(
                evidence,
                candidateSetIDs: ["ecard2", "ecard3"],
                in: cards
            ) else {
                return XCTFail("\(name) \(number)/H32 must remain ambiguous")
            }
        }
    }

    func testUniqueHistoricalCandidateCanResolve() throws {
        let evidence = try historicalEvidence(number: "H1/H32", title: "Ampharos")
        let expected = historicalCard("ecard2-H01", set: "ecard2", number: "H01", name: "Ampharos")
        let cards = [
            expected,
            historicalCard("ecard3-H01", set: "ecard3", number: "H01", name: "Alakazam")
        ]

        XCTAssertEqual(
            PokemonHistoricalIdentityResolver.resolve(
                evidence,
                candidateSetIDs: ["ecard2", "ecard3"],
                in: cards
            ),
            .unique(expected)
        )
    }

    func testFuzzyHistoricalNameResolvesOnlyWhenProviderIdentityIsUnique() throws {
        let evidence = try historicalEvidence(number: "37/217", title: "Reboot")
        let raboot = historicalCard("asc-37", set: "asc", number: "37", name: "Raboot")
        XCTAssertEqual(
            PokemonHistoricalIdentityResolver.resolve(
                evidence,
                candidateSetIDs: ["asc"],
                in: [raboot]
            ),
            .unique(raboot)
        )

        let second = historicalCard("other-37", set: "other", number: "37", name: "Raboot")
        guard case let .ambiguous(matches) = PokemonHistoricalIdentityResolver.resolve(
            evidence,
            candidateSetIDs: ["asc", "other"],
            in: [raboot, second]
        ) else {
            return XCTFail("Fuzzy spelling must not select among multiple provider IDs")
        }
        XCTAssertEqual(Set(matches.map(\.providerID)), ["asc-37", "other-37"])
    }

    func testHistoricalScannerDoesNotUseRelaxedCSVNameMatching() throws {
        let evidence = try historicalEvidence(number: "1/102", title: "Mew")
        let misleading = historicalCard(
            "base1-1",
            set: "base1",
            number: "1",
            name: "Mew ex"
        )
        XCTAssertEqual(
            PokemonHistoricalIdentityResolver.resolve(
                evidence,
                candidateSetIDs: ["base1", "hgss4"],
                in: [misleading]
            ),
            .unsupported
        )
    }

    func testMembershipCandidatesMergeWithLiveHistoricalCandidatesBeforeUniqueness() throws {
        let membership = PokemonCatalogMembershipRecognition(members: [
            .init(
                providerCardID: "30th-c-011",
                canonicalName: "crobat g",
                printedLocalID: "47",
                printedDenominator: 127
            )
        ])
        let descriptor = PokemonCatalogSetDescriptor(
            providerSetID: "30th-c",
            displayName: "30th Celebration Classic Collection",
            releaseDate: "2026-09-16",
            releaseOrder: 23,
            recognitionKind: .notScannable,
            printedCode: nil,
            officialCount: nil,
            printedPrefix: nil,
            catalogLocalIDPrefix: nil,
            localIDPadWidth: nil,
            scanEnabled: false,
            logoURL: nil,
            symbolURL: nil,
            membershipRecognition: membership
        )
        let registry = PokemonCatalogRegistry(
            release: PokemonCatalogRelease(
                revision: 1,
                generatedAt: .now,
                sets: [descriptor]
            )
        )
        let evidence = try historicalEvidence(number: "47/127", title: "Crobat G")
        let directory = try historicalDirectory([("pl1", 127, 127)])
        let candidateSetIDs = PokemonHistoricalIdentityResolver.candidateSetIDs(
            for: evidence,
            in: directory,
            registry: registry
        )
        XCTAssertEqual(candidateSetIDs, ["30th-c", "pl1"])

        let live = historicalCard(
            "pl1-47",
            set: "pl1",
            number: "47",
            name: "Crobat G"
        )
        let membershipIdentity = try XCTUnwrap(
            PokemonHistoricalIdentityResolver.membershipIdentities(
                for: evidence,
                in: registry
            ).first
        )
        XCTAssertEqual(membershipIdentity.providerID, "30th-c-011")
        XCTAssertEqual(membershipIdentity.localID, "47")
        XCTAssertEqual(membershipIdentity.releaseYear, 2026)
        XCTAssertEqual(membershipIdentity.choiceLabel, "30th Classic · 2026")

        guard case let .ambiguous(matches) = PokemonHistoricalIdentityResolver.resolve(
            evidence,
            candidateSetIDs: candidateSetIDs,
            in: [live, membershipIdentity]
        ) else {
            return XCTFail("Classic and historical candidates must remain ambiguous until the user selects a printing")
        }
        XCTAssertEqual(matches.map(\.providerID), ["30th-c-011", "pl1-47"])
    }

    func testCelebrationsClassicReprintIsAChoiceBesideItsOriginal() throws {
        let evidence = try historicalEvidence(number: "15/106", title: "Claydol")
        let directory = try historicalDirectory([("dp4", 106, 106)])
        let candidateSetIDs = PokemonHistoricalIdentityResolver.candidateSetIDs(
            for: evidence,
            in: directory,
            registry: .bundledSeed
        )
        XCTAssertEqual(candidateSetIDs, ["cel25cc", "dp4"])

        let members = PokemonHistoricalIdentityResolver.membershipIdentities(for: evidence, in: .bundledSeed)
        let reprint = try XCTUnwrap(members.first)
        XCTAssertEqual(members.count, 1)
        XCTAssertEqual(reprint.providerID, "cel25cc-CC016")
        XCTAssertEqual(reprint.localID, "15")
        XCTAssertEqual(reprint.choiceLabel, "Celebrations Classic · 2021")

        let original = historicalCard("dp4-15", set: "dp4", number: "15", name: "Claydol")
        guard case let .ambiguous(matches) = PokemonHistoricalIdentityResolver.resolve(
            evidence,
            candidateSetIDs: candidateSetIDs,
            in: [original, reprint]
        ) else {
            return XCTFail("A Celebrations reprint must never resolve silently as its original")
        }
        XCTAssertEqual(matches.map(\.providerID), ["cel25cc-CC016", "dp4-15"])
    }

    func testImpostorAndImposterOakSpellingsBothOfferBothPrintings() throws {
        let original = historicalCard("base1-73", set: "base1", number: "73", name: "Impostor Professor Oak")
        for title in ["Impostor Professor Oak", "Imposter Professor Oak"] {
            let evidence = try historicalEvidence(number: "73/102", title: title)
            let reprints = PokemonHistoricalIdentityResolver.membershipIdentities(for: evidence, in: .bundledSeed)
            XCTAssertEqual(reprints.map(\.providerID), ["cel25cc-CC004"], title)
            guard case let .ambiguous(matches) = PokemonHistoricalIdentityResolver.resolve(
                evidence,
                candidateSetIDs: ["base1", "cel25cc"],
                in: [original] + reprints
            ) else {
                return XCTFail("\(title) must offer both printings")
            }
            XCTAssertEqual(matches.map(\.providerID), ["base1-73", "cel25cc-CC004"], title)
        }
        // The equivalence is exact; other Oak titles are unaffected.
        XCTAssertTrue(PokemonNameMatcher.matches(["Professor Oak"], readings: ["Imposter Professor Oak"]).isEmpty)
        XCTAssertEqual(
            PokemonNameMatcher.matches(["Professor Oak", "Impostor Professor Oak"], readings: ["Professor Oak"]),
            [0]
        )
    }

    func testCharizardFourOfOneHundredTwoOffersBothClassicReprints() throws {
        let evidence = try historicalEvidence(number: "4/102", title: "Charizard")
        XCTAssertEqual(
            PokemonHistoricalIdentityResolver.membershipIdentities(for: evidence, in: .bundledSeed)
                .map(\.providerID).sorted(),
            ["30th-c-001", "cel25cc-CC002"]
        )
        // Other 30th Classic numbers are unchanged by Celebrations membership.
        let pikachu = try historicalEvidence(number: "58/102", title: "Pikachu")
        XCTAssertEqual(
            PokemonHistoricalIdentityResolver.membershipIdentities(for: pikachu, in: .bundledSeed)
                .map(\.providerID),
            ["30th-c-014"]
        )
        // A `/25` Celebrations main-set number never selects a reprint.
        let celebrations = try historicalEvidence(number: "4/25", title: "Charizard")
        XCTAssertTrue(
            PokemonHistoricalIdentityResolver.membershipIdentities(for: celebrations, in: .bundledSeed).isEmpty
        )
    }

    func testCelebrationsClassicMembershipStaysOutOfRegistryDescriptors() {
        let registry = PokemonCatalogRegistry.bundledSeed
        // Browse, import, pricing and artwork read descriptors; they must keep
        // treating Celebrations Classic Collection exactly as before.
        XCTAssertNil(registry.descriptor(forProviderSetID: "cel25cc"))
        XCTAssertFalse(registry.isScanDisabled(forProviderSetID: "cel25cc"))
        XCTAssertNil(registry.printedCode(forProviderSetID: "cel25cc"))
        XCTAssertEqual(registry.membershipPrintedCode(forProviderSetID: "cel25cc"), "CEL")
        XCTAssertEqual(registry.membershipPrintedCode(forProviderSetID: "30th-c"), "30C")
        XCTAssertEqual(
            registry.membershipDescriptors.map(\.providerSetID).sorted(),
            ["30th-c", "cel25cc"]
        )
        let members = PokemonCatalogRegistry.celebrationsClassicDescriptor.membershipRecognition?.members ?? []
        XCTAssertEqual(members.count, 24)
        XCTAssertEqual(
            Set(members.map(\.providerCardID)),
            Set((1...25).filter { $0 != 8 }.map { "cel25cc-CC" + String(format: "%03d", $0) })
        )
        XCTAssertEqual(
            Set(members.map { "\($0.printedLocalID)/\($0.printedDenominator)" }).count,
            24,
            "Every enabled reprint prints a distinct original fraction"
        )
        for member in members {
            XCTAssertTrue(PokemonCatalogRegistry.isReviewedCelebrationsReprint(providerID: member.providerCardID))
            XCTAssertTrue(PokemonCatalogRegistry.isReviewedCelebrationsReprint(providerID: member.providerCardID.uppercased()))
        }
        XCTAssertFalse(PokemonCatalogRegistry.isReviewedCelebrationsReprint(providerID: "cel25cc-CC008"))
        XCTAssertFalse(PokemonCatalogRegistry.isReviewedCelebrationsReprint(providerID: "cel25cc-CC026"))
        XCTAssertFalse(PokemonCatalogRegistry.isReviewedCelebrationsReprint(providerID: "30th-c-001"))
    }

    func testCelebrationsBirthdayPikachuDoesNotInventAPrintedDenominator() throws {
        XCTAssertNil(PokemonHistoricalScanParser.parse(
            numberLines: ["24"], titleLines: ["_____'s Pikachu"]
        ))
        let evidence = try historicalEvidence(number: "24/53", title: "_____'s Pikachu")
        XCTAssertFalse(
            PokemonHistoricalIdentityResolver.membershipIdentities(for: evidence, in: .bundledSeed)
                .contains { $0.setID == "cel25cc" },
            "The supplier's 24/53 is not the card's standalone 24 footer"
        )
    }

    func testPrintingChoicesUseSetAndReleaseYearAndRecordTheirOwnProvenance() {
        let platinum = PokemonCatalogCardIdentity(
            providerID: "pl1-47",
            setID: "pl1",
            setName: "Platinum",
            localID: "47",
            name: "Crobat G",
            releaseYear: 2009
        )
        let classic = PokemonCatalogCardIdentity(
            providerID: "30th-c-011",
            setID: "30th-c",
            setName: "30th Celebration Classic Collection",
            localID: "47",
            name: "Crobat G",
            releaseYear: 2026
        )

        XCTAssertEqual(platinum.choiceLabel, "Platinum · 2009")
        XCTAssertEqual(classic.choiceLabel, "30th Classic · 2026")
        XCTAssertEqual(IdentityResolution.userSelectedPrinting.label, "You selected printing")
        XCTAssertNotEqual(IdentityResolution.userSelectedPrinting, .catalogSelected)
    }

    func testShinyVaultNumbersSelectOnlyTheirVaultSets() throws {
        let cases: [(printed: String, localID: String, denominator: Int, setID: String)] = [
            ("SV49/SV94", "SV49", 94, "sma"),
            ("SV107/SV122", "SV107", 122, "swsh4.5sv"),
            ("SV001/SV122", "SV1", 122, "swsh4.5sv")
        ]
        for value in cases {
            let evidence = try historicalEvidence(number: value.printed, title: "Charizard")
            XCTAssertEqual(evidence.number.scheme, .subset(prefix: "SV"), value.printed)
            XCTAssertEqual(evidence.number.localID, value.localID, value.printed)
            XCTAssertEqual(evidence.number.denominator, value.denominator, value.printed)
            XCTAssertTrue(PokemonHistoricalIdentityResolver.canAttempt(evidence.number), value.printed)
            XCTAssertEqual(
                PokemonHistoricalIdentityResolver.candidateSetIDs(for: evidence, in: []),
                [value.setID],
                value.printed
            )
        }
        // The modern code parser never reads a vault footer as a card.
        XCTAssertNil(ScanParser.parsePokemon("SV49/SV94"))
    }

    func testBareSVBeforeOrdinaryFractionKeepsOfficialSetReading() throws {
        // `SVI 049/198` with its last letter lost must stay recoverable by
        // denominator and title, not become an unsupported vault number.
        let degraded = try XCTUnwrap(PokemonHistoricalScanParser.numberEvidence(in: ["SV 049/198"]))
        XCTAssertEqual(degraded, officialNumber("49/198"))
        XCTAssertEqual(PokemonHistoricalScanParser.numberEvidence(in: ["SVI EN 049/198"]), degraded)
        XCTAssertNil(PokemonHistoricalScanParser.numberEvidence(in: ["49/SV94"]))
    }

    func testOfficialCount32DoesNotMasqueradeAsHoloSubset() throws {
        let ordinary = try historicalEvidence(number: "11/32", title: "Houndoom")
        let directory = try historicalDirectory([("ordinary32", 32, 32)])
        XCTAssertEqual(
            PokemonHistoricalIdentityResolver.candidateSetIDs(for: ordinary, in: directory),
            ["ordinary32"]
        )

        let subset = try historicalEvidence(number: "H11/H32", title: "Houndoom")
        XCTAssertEqual(
            PokemonHistoricalIdentityResolver.candidateSetIDs(for: subset, in: directory),
            ["ecard2", "ecard3"]
        )
    }

    func testSecretInclusiveTotalsAreNotAcceptedAsPrintedDenominators() throws {
        let neoRevelationTotal = try historicalEvidence(number: "1/66", title: "Ampharos")
        let neoDestinyTotal = try historicalEvidence(number: "1/113", title: "Dark Ampharos")
        let directory = try historicalDirectory([
            ("neo3", 64, 66),
            ("neo4", 105, 113)
        ])
        XCTAssertTrue(
            PokemonHistoricalIdentityResolver.candidateSetIDs(
                for: neoRevelationTotal,
                in: directory
            ).isEmpty
        )
        XCTAssertTrue(
            PokemonHistoricalIdentityResolver.candidateSetIDs(
                for: neoDestinyTotal,
                in: directory
            ).isEmpty
        )
    }

    func testBaseSetAndTriumphantDugtrioCollisionIsAmbiguous() throws {
        try assertDirectoryDerivedHistoricalCollision(
            number: "19/102",
            title: "Dugtrio",
            sets: ["base1", "hgss4"]
        )
    }

    func testSouthernIslandsAndDetectivePikachuLickitungCollisionIsAmbiguous() throws {
        try assertDirectoryDerivedHistoricalCollision(
            number: "16/18",
            title: "Lickitung",
            sets: ["det1", "si1"]
        )
    }

    func testConfirmationAllowsOneMissBetweenMatches() {
        let candidate = try! XCTUnwrap(ScanParser.parsePokemon("OBF223/197"))
        let subject = ScanSubject(identifier: candidate)
        var window = CandidateConfirmationWindow(matchesRequired: 2, windowSize: 4)

        XCTAssertNil(window.observeSubject(subject))
        XCTAssertNil(window.observeSubject(nil))
        XCTAssertEqual(window.observeSubject(subject), subject)
    }

    func testConfirmationDoesNotKeepStaleCandidateForever() {
        let candidate = try! XCTUnwrap(ScanParser.parsePokemon("OBF223/197"))
        let subject = ScanSubject(identifier: candidate)
        var window = CandidateConfirmationWindow(matchesRequired: 2, windowSize: 4)

        XCTAssertNil(window.observeSubject(subject))
        XCTAssertNil(window.observeSubject(nil))
        XCTAssertNil(window.observeSubject(nil))
        XCTAssertNil(window.observeSubject(nil))
        XCTAssertNil(window.observeSubject(subject))
    }

    private func historicalEvidence(
        number: String,
        title: String
    ) throws -> PokemonHistoricalScanEvidence {
        let identifier = try XCTUnwrap(
            PokemonHistoricalScanParser.parse(numberLines: [number], titleLines: [title])
        )
        guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
            throw NSError(domain: "ScanParserTests", code: 1)
        }
        return evidence
    }

    private func officialNumber(_ raw: String) -> PokemonPrintedNumberEvidence {
        let components = raw.split(separator: "/")
        return PokemonPrintedNumberEvidence(
            localID: String(components[0]),
            denominator: Int(components[1])!,
            scheme: .officialSet
        )
    }

    private func historicalIdentifier(_ raw: String, titles: [String]) -> ScanIdentifier {
        .pokemonHistorical(
            PokemonHistoricalScanEvidence(
                number: officialNumber(raw),
                titleCandidates: titles
            )
        )
    }

    private func historicalCard(
        _ providerID: String,
        set: String,
        number: String,
        name: String
    ) -> PokemonCatalogCardIdentity {
        PokemonCatalogCardIdentity(
            providerID: providerID,
            setID: set,
            setName: set,
            localID: number,
            name: name
        )
    }

    private func historicalDirectory(
        _ sets: [(id: String, official: Int, total: Int)]
    ) throws -> [CatalogSetReference] {
        try sets.map { set in
            let json = """
            {
              "id": "\(set.id)",
              "name": "\(set.id)",
              "cardCount": { "total": \(set.total), "official": \(set.official) }
            }
            """
            return try JSONDecoder().decode(
                CatalogSetReference.self,
                from: try XCTUnwrap(json.data(using: .utf8))
            )
        }
    }

    private func assertDirectoryDerivedHistoricalCollision(
        number: String,
        title: String,
        sets: [String]
    ) throws {
        let evidence = try historicalEvidence(number: number, title: title)
        let denominator = try XCTUnwrap(Int(number.split(separator: "/").last ?? ""))
        let localID = String(number.split(separator: "/")[0])
        let directory = try historicalDirectory(
            sets.map { ($0, denominator, denominator) }
        )
        let candidateSetIDs = PokemonHistoricalIdentityResolver.candidateSetIDs(
            for: evidence,
            in: directory
        )
        XCTAssertEqual(candidateSetIDs, sets.sorted())

        let cards = sets.map {
            historicalCard("\($0)-\(localID)", set: $0, number: localID, name: title)
        }
        guard case let .ambiguous(matches) = PokemonHistoricalIdentityResolver.resolve(
            evidence,
            candidateSetIDs: candidateSetIDs,
            in: cards
        ) else {
            return XCTFail("\(title) \(number) must remain ambiguous")
        }
        XCTAssertEqual(matches.map(\.setID), sets.sorted())
    }

    private var magicProfile: MagicScanProfile {
        MagicScanProfile(definitions: [
            .init(code: "ECL", printedSize: 269),
            .init(code: "MH3", printedSize: nil),
            .init(code: "PLST", printedSize: nil)
        ])
    }

    func testMagicFooterIdentifierOnOneLine() {
        XCTAssertEqual(
            magicProfile.parse(["ILLUS. REBECCA GUAY", "ECL • 0218 • EN", "© 2026 WIZARDS"])?.displayIdentifier,
            "ECL 218 EN"
        )
    }

    func testMagicPairsAdjacentStructuredCollectorNumberWithFooter() {
        XCTAssertEqual(
            magicProfile.parse(["ILLUS. REBECCA GUAY", "R 0218", "ECL • EN", "© 2026 WIZARDS"])?.displayIdentifier,
            "ECL 218 EN"
        )
    }

    func testMagicDoesNotTreatAdjacentCopyrightYearAsCollectorNumber() {
        XCTAssertNil(magicProfile.parse(["ECL • EN", "© 2026 WIZARDS"]))
    }

    func testMagicSecretLairYearShapedCollectorRequiresLeadingRarity() {
        let profile = MagicScanProfile(definitions: [.init(code: "SLD", printedSize: nil)])
        XCTAssertEqual(profile.parse(["R 2060", "SLD • EN"])?.displayIdentifier, "SLD 2060 EN")
        XCTAssertEqual(profile.parse(["R 2063 SLD • EN"])?.displayIdentifier, "SLD 2063 EN")
        XCTAssertEqual(profile.parse(["M 2O63", "SLD", "EN"])?.displayIdentifier, "SLD 2063 EN")
        for lines in [["2025", "SLD • EN"], ["© 2025 WIZARDS", "SLD • EN"],
                      ["C 2025", "SLD • EN"], ["R 2025 WIZARDS SLD • EN"]] {
            XCTAssertNil(profile.parse(lines), "Copyright text must not become a collector: \(lines)")
        }
    }

    func testMagicRejoinsASetCodeReadWithSpaces() {
        let profile = MagicScanProfile(definitions: ["M19", "MH1", "PMH1", "SOI", "C15"].map { .init(code: $0, printedSize: nil) })
        for (lines, expected) in [
            (["290/280 C", "M 19 • EN ZACK STELLA"], "M19 290 EN"), (["193/342 U", "C 15 * EN"], "C15 193 EN"),
            (["001 M", "M H1 • EN"], "MH1 1 EN"), (["270/297 R", "SO I ★ EN"], "SOI 270 EN"),
            (["0017 M 19 • EN"], "M19 17 EN"),
            // A rarity letter before a complete code is not part of the code.
            (["001 P MH1 • EN"], "MH1 1 EN")
        ] {
            XCTAssertEqual(profile.parse(lines)?.displayIdentifier, expected, "\(lines)")
        }
        for lines in [["290/280 C", "M 19 ZACK EN"], ["290/280 C", "M 19 • FR"], ["290/280 C", "M 18 • EN"]] {
            XCTAssertNil(profile.parse(lines), "\(lines)")
        }
    }

    func testMagicRequiresEnglishFooterMarker() {
        XCTAssertNil(magicProfile.parse(["R 0218", "ECL • FR"]))
    }

    func testMagicRejectsMismatchedKnownPrintedDenominator() {
        XCTAssertNil(magicProfile.parse(["ECL • 218/268 • EN"]))
    }

    func testMagicNormalizesLeadingZeroCollectorNumber() {
        XCTAssertEqual(magicProfile.parse(["MH3 • 001 • EN"])?.displayIdentifier, "MH3 1 EN")
    }

    func testMagicPreservesCollectorNumberLetterSuffixes() {
        let profile = MagicScanProfile(definitions: [
            .init(code: "FIN", printedSize: nil)
        ])

        for number in ["523B", "523b", "523 B"] {
            XCTAssertEqual(
                profile.parse([number, "FIN • EN"])?.displayIdentifier,
                "FIN 523b EN",
                "OCR spelling \(number) must not collapse to FIN 523"
            )
        }

        XCTAssertEqual(
            profile.parse(["FIN • 523 B • EN"])?.displayIdentifier,
            "FIN 523b EN"
        )
    }

    func testMagicDoesNotDropAnAmbiguousSeparatedCSuffix() {
        let profile = MagicScanProfile(definitions: [
            .init(code: "FIN", printedSize: nil)
        ])

        XCTAssertEqual(
            profile.parse(["0004 C", "FIN • EN"])?.displayIdentifier,
            "FIN 4c EN"
        )
    }

    func testMagicStillStripsUnambiguousSeparatedRarityLetters() {
        for rarity in ["U", "R", "M", "S", "L", "P"] {
            XCTAssertEqual(
                magicProfile.parse(["0218 \(rarity)", "ECL • EN"])?.displayIdentifier,
                "ECL 218 EN",
                "\(rarity) is a rarity marker, not a collector suffix"
            )
        }
    }

    func testMagicRejectsMixedCaseCopyrightTextAsACollectorCandidate() {
        XCTAssertNil(magicProfile.parse(["ECL • EN", "© 2026 Wizards of the Coast"]))
    }

    func testMagicIgnoresMixedCaseCopyrightTextBesideAValidFooter() {
        XCTAssertEqual(
            magicProfile.parse(["ECL • 0218 • EN", "© 2026 Wizards of the Coast"])?.displayIdentifier,
            "ECL 218 EN"
        )
    }

    func testMagicAcceptsAnExplicitStarCollectorNumber() {
        let profile = MagicScanProfile(definitions: [
            .init(code: "FIN", printedSize: nil)
        ])

        XCTAssertEqual(
            profile.parse(["★", "FIN", "EN"])?.displayIdentifier,
            "FIN ★ EN"
        )
    }

    func testMagicFoilSeparatorStarCannotCompeteWithTheCollectorNumber() {
        let profile = MagicScanProfile(definitions: [.init(code: "SPM", printedSize: nil)])
        for footer in ["SPM ★ EN", "SPM★EN", "spm ★ en"] {
            XCTAssertNil(profile.parse([footer]), "The finish separator alone is not a collector number")
            XCTAssertEqual(profile.parse(["L 0190", footer]),
                .magic(setCode: "SPM", collectorNumber: "190", language: "en"))
            XCTAssertEqual(profile.parse(["0190 " + footer]),
                .magic(setCode: "SPM", collectorNumber: "190", language: "en"))
        }
    }

    func testMagicFoilSeparatorWorksWhenVisionSplitsItsFooter() {
        let profile = MagicScanProfile(definitions: [.init(code: "SPM", printedSize: nil)])
        let footers = [["SPM", "★", "EN"], ["SPM ★", "EN"], ["SPM", "★ EN"],
            ["SPM★", "EN"], ["SPM", "★EN"]]
        for footer in footers {
            XCTAssertNil(profile.parse(footer), "A split finish separator is not a collector number: \(footer)")
            XCTAssertEqual(profile.parse(["L 0190"] + footer),
                .magic(setCode: "SPM", collectorNumber: "190", language: "en"), "\(footer)")
        }
    }

    func testMagicSplitFoilSeparatorPreservesCollectorGeometryAndRealStarNumbers() {
        let profile = MagicScanProfile(definitions: [.init(code: "SPM", printedSize: nil)])
        func line(_ text: String, x: Double, y: Double, width: Double) -> RecognizedLine {
            .init(text: text, boundingBox: CGRect(x: x, y: y, width: width, height: 0.03))
        }
        let footer = [line("SPM", x: 0.10, y: 0.3, width: 0.1),
            line("★", x: 0.23, y: 0.3, width: 0.03), line("EN", x: 0.30, y: 0.3, width: 0.06)]
        XCTAssertEqual(profile.parseOutcome([line("0190", x: 0.1, y: 0.5, width: 0.12)] + footer).identifier,
            .magic(setCode: "SPM", collectorNumber: "190", language: "en"))
        XCTAssertNil(profile.parseOutcome([line("0190", x: 0.85, y: 0.5, width: 0.05)] + footer).identifier,
            "Removing a separator cannot make a detached right-hand number eligible")
        let realStar = [footer[0], line("★", x: 0.10, y: 0.5, width: 0.03), footer[2]]
        XCTAssertEqual(profile.parseOutcome(realStar).identifier,
            .magic(setCode: "SPM", collectorNumber: "★", language: "en"),
            "A collector star on a different row must remain an identity")
        XCTAssertEqual(profile.parse(["0190★", "SPM", "★", "EN"]),
            .magic(setCode: "SPM", collectorNumber: "190★", language: "en"))
    }

    func testMagicRejectsAnAmbiguousStarCollectorNumberByGeometry() {
        let profile = MagicScanProfile(definitions: [
            .init(code: "FIN", printedSize: nil)
        ])
        let lines = [
            recognized("FIN • EN", x: 0.10, width: 0.20),
            recognized("★", x: 0.82, width: 0.08)
        ]

        XCTAssertEqual(profile.parseOutcome(lines), .spatiallyRejectedCollector)
        XCTAssertNil(profile.parseOutcome(lines).identifier)
    }

    func testScryfallCollectorNumberURLEncodesStarAsOnePathSegment() {
        let url = ScryfallService.cardLookupURL(
            setCode: "FIN",
            collectorNumber: "★",
            language: "EN"
        )

        XCTAssertNotNil(url)
        XCTAssertTrue(url?.absoluteString.contains("%E2%98%85") == true)
        XCTAssertEqual(url?.pathComponents.filter { $0 != "/" }, ["cards", "fin", "★", "en"])
    }

    func testScryfallIdentityCanonicalizationOnlyCorrectsOCROnTheScannedSide() {
        XCTAssertEqual(ScryfallService.canonicalScannedCollectorNumber("001L"), "11")
        XCTAssertEqual(ScryfallService.canonicalProviderCollectorNumber("001L"), "1l")
        XCTAssertNotEqual(
            ScryfallService.canonicalScannedCollectorNumber("001L"),
            ScryfallService.canonicalProviderCollectorNumber("001L")
        )
    }

    // MARK: - Vision splits the footer differently every frame

    func testMagicReadsAFullySplitFooter() {
        XCTAssertEqual(
            magicProfile.parse(["0218", "ECL", "EN"])?.displayIdentifier,
            "ECL 218 EN"
        )
    }

    func testMagicReadsTheRealTwoLineFooterShape() {
        XCTAssertEqual(
            magicProfile.parse(["0218/0269 U", "ECL • EN", "™ & © 2026 WIZARDS"])?.displayIdentifier,
            "ECL 218 EN"
        )
    }

    /// A bare four-digit number in a footer is a copyright year far more often
    /// than a collector number.
    func testMagicRejectsABareYearAsACollectorNumber() {
        XCTAssertNil(magicProfile.parse(["2026", "ECL", "EN"]))
    }

    func testMagicAcceptsALegitimateFourDigitCollectorNumber() {
        XCTAssertEqual(
            magicProfile.parse(["1234", "PLST", "EN"])?.displayIdentifier,
            "PLST 1234 EN"
        )
    }

    /// Footer association is bounded. Text four observations away is not footer.
    func testMagicDoesNotAssociateADistantNumberWithTheFooter() {
        XCTAssertNil(magicProfile.parse(["0218", "GRIZZLY BEARS", "CREATURE — BEAR", "ECL", "EN"]))
    }

    func testMagicSupportsFourCharacterPrintedCodes() {
        XCTAssertEqual(
            magicProfile.parse(["0042", "PLST", "EN"])?.displayIdentifier,
            "PLST 42 EN"
        )
    }

    func testMagicPromosResolveTheirPrintedFooterRatherThanProviderSetCode() {
        let adapter = MagicRecognitionAdapter(profile: magicProfile)
        for (label, rarity, number) in [("Bring-a-Friend", "U", "1"), ("Welcome Back", "P", "2")] {
            let lines = ["001/001 \(rarity) \(label)", "PRM ★ EN © 2020 Wizards"].map { RecognizedLine(text: $0) }
            XCTAssertEqual(adapter.identify(lines), .identified(ScanSubject(identifier:
                .magic(setCode: "PLG20", collectorNumber: number, language: "en"))))
        }
        for footer in ["001/001 U Bring-a-Friend PRM EN", "001/001 U Bring-a-Friend PRM EN © 2021",
                       "001/001 P Welcome Back PRM FR © 2020", "002/001 P Welcome Back PRM EN © 2020"] {
            guard case .rejected = adapter.identify([.init(text: footer)]) else {
                return XCTFail("Incomplete/conflicting promo evidence must not identify: \(footer)")
            }
        }
        let competing = ["001/001 U Bring-a-Friend", "001/001 P Welcome Back", "PRM EN © 2020"]
        XCTAssertEqual(adapter.identify(competing.map { .init(text: $0) }), .ambiguous)
    }

    func testDragonfuryLabelSelectsPromoInsteadOfSameNumberInBaseSet() {
        let adapter = MagicRecognitionAdapter(profile: MagicScanProfile(definitions: [.init(code: "DTK", printedSize: 264)]))
        for number in ["135", "138", "187", "248"] {
            XCTAssertEqual(adapter.identify([.init(text: "\(number)/264 C Tarkir Dragonfury"), .init(text: "DTK • EN © 2015 Wizards")]),
                .identified(ScanSubject(identifier: .magic(setCode: "PTKDF", collectorNumber: number, language: "en"))))
        }
        XCTAssertEqual(adapter.identify([.init(text: "135/264 C"), .init(text: "DTK • EN © 2015 Wizards")]),
            .identified(ScanSubject(identifier: .magic(setCode: "DTK", collectorNumber: "135", language: "en"))))
    }

    func testMagicStillRejectsTwoIdentitiesInOneFrame() {
        XCTAssertNil(magicProfile.parse(["ECL • 0218 • EN", "MH3 • 0044 • EN"]))
    }

    // MARK: - Magic footer geometry

    func testFarRightFractionIsRejectedFromMagicFooterRole() {
        let profile = MagicScanProfile(definitions: [
            .init(code: "FIN", printedSize: nil)
        ])
        let lines = [
            // Vision can merge the anchors with a long artist credit. Its width
            // must not become the allowed gap to the number.
            recognized("FIN • EN / TOSHIAKI TAKAYAMA", x: 0.10, width: 0.48),
            recognized("3/3", x: 0.82, width: 0.08)
        ]

        XCTAssertEqual(profile.parseOutcome(lines), .spatiallyRejectedCollector)
        XCTAssertNil(profile.parseOutcome(lines).identifier)
    }

    func testLeftCollectorNumberWinsWhileFarRightFractionIsIgnored() {
        let profile = MagicScanProfile(definitions: [
            .init(code: "FIN", printedSize: nil)
        ])
        let lines = [
            // Match the observed top-to-bottom Vision shape on FIN 36.
            recognized("3/3", x: 0.82, width: 0.08),
            recognized("0036 FFVII", x: 0.04, width: 0.18),
            recognized("FIN • EN / TOSHIAKI TAKAYAMA", x: 0.10, width: 0.48),
            // Mythic rarity corroborates that this is footer text. It is not a
            // set code or content-kind marker and must not change identity.
            recognized("M © 2025 WIZARDS", x: 0.58, width: 0.30)
        ]

        XCTAssertEqual(profile.parseOutcome(lines).identifier?.displayIdentifier, "FIN 36 EN")
    }

    func testRightSideHistoricalFractionRemainsEligibleWithoutMagicAnchors() {
        let lines = [recognized("3/3", x: 0.82, width: 0.08)]
        let profile = MagicScanProfile(definitions: [
            .init(code: "FIN", printedSize: nil)
        ])

        XCTAssertEqual(profile.parseOutcome(lines), .nothing)
        XCTAssertEqual(
            PokemonHistoricalScanParser.numberEvidence(in: lines.map(\.text))?.displayIdentifier,
            "3/3"
        )
    }

    func testSpatiallyRejectedMagicFractionSuppressesOnlyFallbackOutcome() {
        let profile = RecognitionProfile(
            magic: MagicScanProfile(definitions: [
                .init(code: "FIN", printedSize: nil)
            ])
        )
        let lines = [
            recognized("FIN", x: 0.10, width: 0.08),
            recognized("EN", x: 0.22, width: 0.06),
            recognized("3/3", x: 0.82, width: 0.08)
        ]

        XCTAssertEqual(profile.identify(lines), .fallbackBlocked)
    }

    private func recognized(
        _ text: String,
        x: CGFloat,
        width: CGFloat,
        y: CGFloat = 0.40,
        height: CGFloat = 0.12
    ) -> RecognizedLine {
        RecognizedLine(
            text: text,
            boundingBox: CGRect(x: x, y: y, width: width, height: height)
        )
    }

    // MARK: - Automatic game recognition

    private var combinedProfile: RecognitionProfile {
        RecognitionProfile(magic: magicProfile)
    }

    func testPokemonCardIsRecognisedWithoutBeingToldTheGame() {
        XCTAssertEqual(
            combinedProfile.identify(["ILLUS. MASCAGNI", "OBF 223/197"]),
            RecognitionOutcome.identified(ScanSubject(identifier: ScanParser.parsePokemon("OBF 223/197")!))
        )
    }

    func testMagicCardIsRecognisedWithoutBeingToldTheGame() {
        guard case let .identified(identifier) = combinedProfile.identify(["0218/0269 U", "ECL • EN"]) else {
            return XCTFail("Expected a Magic identification")
        }
        XCTAssertEqual(identifier.game, .magic)
        XCTAssertEqual(identifier.displayIdentifier, "ECL 218 EN")
    }

    /// One frame cannot be two different cards. Rejecting is what a later pass is
    /// for; ranking would be a guess.
    func testFrameClaimingBothGamesIsRejected() {
        XCTAssertEqual(
            combinedProfile.identify(["OBF 223/197", "ECL • 0218 • EN"]),
            .ambiguous
        )
    }

    func testFrameWithNothingReadableIsNotAnIdentification() {
        XCTAssertEqual(combinedProfile.identify(["ILLUS. MASCAGNI"]), .nothing)
    }

    /// The printed English marker is what separates the games even when a set
    /// code exists in both directories.
    func testCollidingSetCodeDoesNotMakeAPokemonCardAmbiguous() {
        let overlapping = RecognitionProfile(
            magic: MagicScanProfile(definitions: [.init(code: "OBF", printedSize: nil)])
        )

        guard case let .identified(identifier) = overlapping.identify(["OBF 223/197"]) else {
            return XCTFail("Expected a Pokémon identification")
        }
        XCTAssertEqual(identifier.game, .pokemon)
    }

    func testVisionVocabularyCarriesBothGamesWithoutDuplicates() {
        let words = RecognitionProfile(
            magic: MagicScanProfile(definitions: [.init(code: "OBF", printedSize: nil), .init(code: "ECL", printedSize: nil)])
        ).customWords

        XCTAssertTrue(words.contains("OBF"))
        XCTAssertTrue(words.contains("ECL"))
        XCTAssertTrue(words.contains("EN"))
        XCTAssertEqual(words.count, Set(words).count)
    }

    /// Without a Magic directory the scanner still reads Pokémon, which is what
    /// makes installing the directory a background concern.
    func testPokemonWorksBeforeTheMagicDirectoryIsInstalled() {
        guard case let .identified(identifier) = RecognitionProfile.pokemonOnly.identify(["OBF 223/197"]) else {
            return XCTFail("Expected a Pokémon identification")
        }
        XCTAssertEqual(identifier.game, .pokemon)
        XCTAssertEqual(RecognitionProfile.pokemonOnly.identify(["ECL • 0218 • EN"]), .nothing)
    }

    // MARK: - Bundled set directory

    func testBundledMagicSnapshotIsUsable() {
        let snapshot = MagicSetSnapshot.definitions
        XCTAssertGreaterThan(snapshot.count, 100)
        XCTAssertEqual(snapshot.count, Set(snapshot.map(\.code)).count, "codes must be unique")

        for definition in snapshot {
            XCTAssertEqual(definition.code, definition.code.uppercased())
            XCTAssertTrue((3...4).contains(definition.code.count), "\(definition.code) has an unusable length")
        }
    }

    /// `30C` is the only expansion code that prints a digit, and Vision reads
    /// its white-on-black zero as the letter O.
    func testThirtiethCelebrationCodeAcceptsLetterOForItsZero() {
        for lines in [["J 3OC EN 030/128 08/30"], ["3OCEN030/128"], ["J", "30C EN", "030/128", "08/30"]] {
            guard case let .identified(subject) = RecognitionProfile.pokemonOnly.identify(lines.map { RecognizedLine(text: $0) }) else {
                return XCTFail("Expected 30C 030/128 from \(lines)")
            }
            XCTAssertEqual(subject.identifier.fields.first { $0.key == "printedCode" }?.value, "30C")
            XCTAssertEqual(subject.identifier.fields.first { $0.key == "localID" }?.value, "030")
        }
        // Letter codes do not gain a digit reading, and other misreadings stay unread.
        XCTAssertEqual(ScanText.pokemonCanonicalSetCode("0BF", codes: ["OBF"]), nil)
        XCTAssertEqual(RecognitionProfile.pokemonOnly.identify(["J 300 EN 030/128"].map { RecognizedLine(text: $0) }), .nothing)
    }

    /// The Pikachu Rare badge (`08/30`) confirms `030/128` for the fallback
    /// rather than making the footer ambiguous, but only when they agree.
    func testThirtiethCelebrationPikachuBadgeDoesNotHideTheCardNumber() {
        let card = PokemonPrintedNumberEvidence(localID: "30", denominator: 128, scheme: .officialSet)
        XCTAssertEqual(PokemonHistoricalScanParser.numberEvidence(in: ["030/128", "08/30"]), card)
        XCTAssertEqual(PokemonHistoricalScanParser.numberEvidence(in: ["J 3OC EN 030/128 08/30"]), card)
        XCTAssertNil(PokemonHistoricalScanParser.numberEvidence(in: ["030/128", "09/30"]))
        XCTAssertNil(PokemonHistoricalScanParser.numberEvidence(in: ["060/128", "08/30"]))
        XCTAssertNil(PokemonHistoricalScanParser.numberEvidence(in: ["030/102", "08/30"]))
    }
}
