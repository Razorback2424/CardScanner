import CryptoKit
import struct PokemonCatalogCore.PokemonCatalogHumanInput
import struct PokemonCatalogCore.PokemonCatalogHumanInputFile
import XCTest
@testable import TradingCardScanner

private enum SliceCFixture {
    static let keyID = "slice-c-test-key"
    static let privateKey = Curve25519.Signing.PrivateKey()

    static var pinnedKey: PokemonCatalogSignatureVerifier.PinnedKey {
        .init(id: keyID, publicKey: privateKey.publicKey)
    }

    static func descriptor(
        providerSetID: String = "sv99",
        printedCode: String = "TST",
        officialCount: Int = 100,
        releaseOrder: Int = 99,
        displayName: String = "Test Set",
        scanEnabled: Bool = true
    ) -> PokemonCatalogSetDescriptor {
        PokemonCatalogSetDescriptor(
            providerSetID: providerSetID,
            displayName: displayName,
            releaseDate: "2026-01-01",
            releaseOrder: releaseOrder,
            recognitionKind: .expansion,
            printedCode: printedCode,
            officialCount: officialCount,
            printedPrefix: nil,
            catalogLocalIDPrefix: nil,
            localIDPadWidth: nil,
            scanEnabled: scanEnabled,
            logoURL: nil,
            symbolURL: nil,
            rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules
        )
    }

    static func registry(
        revision: Int = 1,
        descriptors: [PokemonCatalogSetDescriptor]? = nil
    ) -> PokemonCatalogRegistry {
        PokemonCatalogRegistry(
            release: PokemonCatalogRelease(
                schemaVersion: PokemonCatalogRelease.currentSchemaVersion,
                revision: revision,
                generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                sets: descriptors ?? [descriptor()]
            )
        )
    }

    static func signedEnvelope(
        registry: PokemonCatalogRegistry,
        revision: Int
    ) throws -> PokemonCatalogReleaseEnvelope {
        let release = PokemonCatalogRelease(
            schemaVersion: PokemonCatalogRelease.currentSchemaVersion,
            revision: revision,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            sets: registry.descriptors
        )
        return try PokemonCatalogSignatureVerifier.sign(
            release: release,
            privateKey: privateKey,
            keyID: keyID
        )
    }

    static func tempRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("SliceCTest-\(UUID().uuidString)", isDirectory: true)
    }

    static func historicalFixture() -> (
        snapshot: PokemonChecklistSnapshot,
        evidence: PokemonHistoricalScanEvidence,
        set: CatalogSet
    ) {
        let setID = CatalogSetID(game: .pokemon, providerID: "sv99")
        let set = CatalogSet(
            catalogID: setID,
            name: "Test Set",
            code: "TST",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 100,
            releaseDate: nil,
            sortRank: 99
        )
        let summary = CatalogCardSummary(
            game: .pokemon,
            providerID: "sv99-001",
            setID: setID,
            setName: set.name,
            setCode: set.code,
            name: "Test Card",
            collectorNumber: "001",
            thumbnailURL: nil,
            imageURL: nil
        )
        let entry = PokemonChecklistSnapshotEntry(
            set: set,
            providerID: "sv99",
            providerFingerprint: "slice-c-fixture",
            officialCount: 100,
            standardSlotCount: 100,
            expandedSlotCount: 100,
            resource: "sv99.json"
        )
        let manifest = PokemonChecklistSnapshotManifest(
            schemaVersion: PokemonChecklistSnapshotVersion.schema,
            rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            directoryFingerprint: "slice-c-fixture",
            entries: [entry]
        )
        let snapshot = PokemonChecklistSnapshot(
            manifest: manifest,
            checklists: [set.id: [summary]]
        )
        let evidence = PokemonHistoricalScanEvidence(
            number: PokemonPrintedNumberEvidence(
                localID: "001",
                denominator: 100,
                scheme: .officialSet
            ),
            titleCandidates: ["test card"]
        )
        return (snapshot, evidence, set)
    }
}

@MainActor
final class PokemonCatalogSliceCTests: XCTestCase {
    func testBundledDPPromosAndHGSSPromosMatchPublisherAuthority() throws {
        let input = try JSONDecoder().decode(PokemonCatalogHumanInputFile.self, from: Data(contentsOf:
            XCTUnwrap(Bundle(for: Self.self).url(forResource: "catalog-input", withExtension: "json"))))
        let registry = PokemonCatalogRegistry.bundledSeed
        for (setID, prefix) in [("dpp", "DP"), ("hgssp", "HGSS")] {
            let row = try XCTUnwrap(input.sets.first { $0.providerSetID == setID })
            let descriptor = try XCTUnwrap(registry.promo(forPrefix: prefix))
            XCTAssertEqual(descriptor.providerSetID, setID)
            XCTAssertEqual(row.recognitionKind, descriptor.recognitionKind)
            XCTAssertEqual(row.printedPrefix, descriptor.printedPrefix)
            XCTAssertEqual(row.catalogLocalIDPrefix, descriptor.catalogLocalIDPrefix)
            XCTAssertEqual(row.localIDPadWidth, descriptor.localIDPadWidth)
            XCTAssertEqual(row.scanEnabled, descriptor.scanEnabled)
            XCTAssertEqual(row.rulesVersion, descriptor.rulesVersion)
            XCTAssertNil(row.claimedOfficialCount)
        }
    }

    func testBundledAndRefreshedEnergyDescriptorsMatchExplicitPublisherAuthority() throws {
        let input = try JSONDecoder().decode(PokemonCatalogHumanInputFile.self, from: Data(contentsOf:
            XCTUnwrap(Bundle(for: Self.self).url(forResource: "catalog-input", withExtension: "json"))))
        let row = try XCTUnwrap(input.sets.first { $0.providerSetID == "mee" })
        let seed = PokemonCatalogRegistry.bundledSeed
        let descriptor = try XCTUnwrap(seed.descriptor(forProviderSetID: "mee"))
        XCTAssertEqual(row.recognitionKind, descriptor.recognitionKind)
        XCTAssertEqual(row.printedPrefix, descriptor.printedPrefix)
        XCTAssertEqual(row.localIDPadWidth, descriptor.localIDPadWidth)
        XCTAssertEqual(row.rulesVersion, descriptor.rulesVersion)
        XCTAssertNil(seed.promo(forPrefix: "MEE"))
        XCTAssertNil(seed.expansion(forPrintedCode: "MEE"))
        let release = PokemonCatalogRelease(schemaVersion: 1, revision: 99, generatedAt: .now, sets: seed.descriptors)
        try PokemonCatalogRegistry.validate(release)
        let refreshed = PokemonScanProfile(registry: PokemonCatalogRegistry(release: release))
        XCTAssertEqual(refreshed.parse("MEE EN 013"), ScanParser.parsePokemon("MEE EN 013"))
        XCTAssertEqual(refreshed.parse("MEP EN 013"), ScanParser.parsePokemon("MEP EN 013"))
    }
    func testPokemonAdapterRejectsUnknownLiveAndRecoveryIdentityFields() throws {
        let adapter = PokemonCatalogAdapter()
        let definition = try XCTUnwrap(SetCodeMap.definitions["SVI"])
        let promo = try XCTUnwrap(PokemonPromoCodeMap.definitions["SVP"])
        let identities: [ScanIdentifier] = [
            .pokemon(setCode: "SVI", cardNumber: "001", printedTotal: definition.officialCount, setDefinition: definition),
            .pokemonPromo(prefix: "SVP", localID: promo.catalogLocalID(number: 1), setDefinition: promo),
            .pokemonHistorical(.init(number: .init(localID: "4", denominator: 102, scheme: .officialSet), titleCandidates: ["Charizard"]))
        ]
        for identity in identities {
            XCTAssertNoThrow(try adapter.prepareLookupIdentifier(identity))
            let unknown = try ScanIdentifier(game: identity.game, namespace: identity.namespace,
                fields: identity.fields + [.init(key: "futureIdentityRule", value: "new")],
                displayIdentifier: identity.displayIdentifier, suppressionIdentity: identity.suppressionIdentity)
            XCTAssertThrowsError(try adapter.prepareLookupIdentifier(unknown))
            XCTAssertThrowsError(try adapter.identifierForRetry(unknown))
        }
    }

    func testBundled30thAuthorityMatchesPublisherInput() throws {
        struct Input: Decodable {
            let sets: [PokemonCatalogHumanInput]
        }
        let input = try JSONDecoder().decode(
            Input.self,
            from: Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "catalog-input", withExtension: "json")))
        )
        let registry = PokemonCatalogRegistry.bundledSeed
        let parentInput = try XCTUnwrap(input.sets.first { $0.providerSetID == "30th" })
        let parent = try XCTUnwrap(registry.descriptor(forProviderSetID: "30th"))
        XCTAssertEqual(parent.printedCode, parentInput.printedCode)
        XCTAssertEqual(parent.officialCount, parentInput.claimedOfficialCount)
        XCTAssertEqual(parent.releaseOrder, parentInput.releaseOrder)
        XCTAssertEqual(parent.recognitionKind, .expansion)
        XCTAssertTrue(parent.scanEnabled)
        XCTAssertEqual(registry.expansion(forPrintedCode: "30C")?.providerSetID, "30th")

        let classicInput = try XCTUnwrap(input.sets.first { $0.providerSetID == "30th-c" })
        let classic = try XCTUnwrap(registry.descriptor(forProviderSetID: "30th-c"))
        XCTAssertEqual(classic.parentProviderSetID, classicInput.parentProviderSetID)
        let bundledMembers = try XCTUnwrap(classic.membershipRecognition?.members)
        let publisherMembers = try XCTUnwrap(classicInput.membershipRecognition?.members)
        XCTAssertEqual(bundledMembers.count, 30)
        XCTAssertEqual(
            bundledMembers.sorted { $0.providerCardID < $1.providerCardID },
            publisherMembers.sorted { $0.providerCardID < $1.providerCardID }
        )
        XCTAssertEqual(registry.printedCode(forProviderSetID: "30th-c"), "30C")
        XCTAssertFalse(classic.scanEnabled)
    }

    func testReviewedCelebrationsMembershipStaysOutsideCompletePublisherContract() throws {
        let input = try JSONDecoder().decode(PokemonCatalogHumanInputFile.self, from: Data(contentsOf:
            XCTUnwrap(Bundle(for: Self.self).url(forResource: "catalog-input", withExtension: "json"))))
        let registry = PokemonCatalogRegistry.bundledSeed
        XCTAssertFalse(input.sets.contains { $0.providerSetID == "cel25cc" },
                       "A 24-of-25 scan alias list cannot enter the publisher's complete membership contract")
        XCTAssertNil(registry.descriptor(forProviderSetID: "cel25cc"))
        let bundled = try XCTUnwrap(registry.membershipDescriptors.first { $0.providerSetID == "cel25cc" })
        let members = try XCTUnwrap(bundled.membershipRecognition?.members)
        XCTAssertEqual(members.count, 24)
        XCTAssertEqual(Set(members.map(\.providerCardID)), Set((1...25).filter { $0 != 8 }.map {
            "cel25cc-CC" + String(format: "%03d", $0)
        }))
        XCTAssertEqual(bundled.recognitionKind, .notScannable)
        XCTAssertFalse(bundled.scanEnabled)
        XCTAssertTrue(registry.usesProviderNumbering(forMembershipSetID: "cel25cc"))
        XCTAssertNil(bundled.officialCount, "The reprints do not share one printed denominator")
    }

    func testEveryReviewedCelebrationsFractionPreservesIdentityAndRequiresTheOriginalCandidate() async throws {
        // Each printed fraction was checked on its exact product image, joined
        // to the official checklist and independently checked against the original.
        // Birthday Pikachu CC008 prints only 24 and is intentionally excluded.
        let reviewed: [(id: String, footer: String, original: String)] = [
            ("CC001", "2/102", "base1-2"), ("CC002", "4/102", "base1-4"),
            ("CC003", "15/102", "base1-15"), ("CC004", "73/102", "base1-73"),
            ("CC005", "8/82", "base5-8"), ("CC006", "15/82", "base5-15"),
            ("CC007", "15/132", "gym2-15"), ("CC009", "20/111", "neo1-20"),
            ("CC010", "66/64", "neo3-66"), ("CC011", "9/95", "ex4-9"),
            ("CC012", "86/109", "ex7-86"), ("CC013", "88/92", "ex12-88"),
            ("CC014", "93/101", "ex15-93"), ("CC015", "17/17", "pop5-17"),
            ("CC016", "15/106", "dp4-15"), ("CC017", "109/111", "pl2-109"),
            ("CC018", "145/147", "pl3-145"), ("CC019", "107/123", "hgss1-107"),
            ("CC020", "113/114", "bw1-113"), ("CC021", "114/114", "bw1-114"),
            ("CC022", "54/99", "bw4-54"), ("CC023", "97/146", "xy1-97"),
            ("CC024", "76/108", "xy6-76"), ("CC025", "60/145", "sm2-60")
        ]
        let store = PokemonChecklistStore()
        let loaded = await store.bundledSnapshot()
        let snapshot = try XCTUnwrap(loaded)
        let entry = try XCTUnwrap(snapshot.entry(forProviderID: "cel25cc"))
        let checklist = try XCTUnwrap(snapshot.checklist(for: entry.set.catalogID))
        XCTAssertEqual(checklist.count, 25, "The unsupported scan shape remains available in Browse")
        let registry = PokemonCatalogRegistry.bundledSeed
        for row in reviewed {
            let providerID = "cel25cc-" + row.id
            XCTAssertEqual(PokemonHistoricalIdentityResolver.reviewedOriginalProviderID(forReprintID: providerID), row.original)
            XCTAssertEqual(PokemonHistoricalIdentityResolver.reviewedOriginalProviderID(forReprintID: providerID.uppercased()), row.original)
            let summary = try XCTUnwrap(checklist.first { $0.providerID == providerID })
            let identifier = try XCTUnwrap(PokemonHistoricalScanParser.parse(
                numberLines: [row.footer], titleLines: [summary.name]))
            guard case let .pokemonHistorical(evidence) = identifier.legacyIdentity else {
                return XCTFail("Expected historical evidence for \(row.footer)")
            }
            let members = PokemonHistoricalIdentityResolver.membershipIdentities(for: evidence, in: registry)
                .filter { $0.setID == "cel25cc" }
            XCTAssertEqual(members.map(\.providerID), [providerID], row.footer)
            let candidate = try XCTUnwrap(members.first)
            XCTAssertEqual(candidate.choiceLabel, "Celebrations Classic · 2021")
            XCTAssertEqual(summary.collectorNumber, row.id, "The provider's synthetic identity stays unchanged")
            XCTAssertNil(PokemonOfflineCardFactory.historicalCard(in: snapshot, evidence: evidence, registry: registry),
                         "A shared footer cannot choose the reprint automatically: \(row.footer)")

            // Model an incomplete or unavailable original checklist separately
            // for every reviewed mapping, including pop5-17 which is absent today.
            let partial = PokemonChecklistSnapshot(manifest: snapshot.manifest,
                checklists: snapshot.checklists.mapValues { $0.filter { $0.providerID != row.original } })
            XCTAssertNil(PokemonOfflineCardFactory.historicalCard(in: partial, evidence: evidence, registry: registry),
                         "Missing \(row.original) must not make \(providerID) unique")
            let selected = try XCTUnwrap(PokemonOfflineCardFactory.card(in: partial, candidate: candidate,
                number: evidence.number, registry: registry))
            XCTAssertEqual(selected.providerID, providerID)
            guard case let .pokemon(card, _) = selected.legacyIdentity else { return XCTFail("Expected Pokémon") }
            XCTAssertEqual(card.id, providerID)
            XCTAssertEqual(card.localId, row.id, "Printed original fractions must not replace provider numbering")
            XCTAssertEqual(card.set.cardCount.official, 25)
            XCTAssertEqual(selected.variantEvidence.catalogVariants, [.holo])

            let wrongNumber = PokemonPrintedNumberEvidence(localID: evidence.number.localID,
                denominator: try XCTUnwrap(evidence.number.denominator) + 1, scheme: .officialSet)
            XCTAssertFalse(PokemonHistoricalIdentityResolver.membershipIdentities(for: wrongNumber, in: registry)
                .contains { $0.providerID == providerID }, row.footer)
        }
    }

    func testCelebrationsOriginalAndRemakeChoicesSurviveBothOakSpellings() async throws {
        let store = PokemonChecklistStore()
        let loaded = await store.bundledSnapshot()
        let snapshot = try XCTUnwrap(loaded)
        let registry = PokemonCatalogRegistry.bundledSeed
        for (number, names, expected) in [
            ("2", ["Blastoise"], Set(["base1-2", "cel25cc-CC001"])),
            ("73", ["Impostor Professor Oak", "Imposter Professor Oak"], Set(["base1-73", "cel25cc-CC004"]))
        ] {
            for name in names {
                let evidence = PokemonHistoricalScanEvidence(number: .init(localID: number, denominator: 102,
                    scheme: .officialSet), titleCandidates: [name])
                let candidates = PokemonOfflineCardFactory.candidates(in: snapshot, number: evidence.number, registry: registry)
                guard case let .ambiguous(matches) = PokemonHistoricalIdentityResolver.resolve(evidence,
                    candidateSetIDs: candidates.map(\.setID), in: candidates) else {
                    return XCTFail("Expected original and remake alternatives for \(name)")
                }
                XCTAssertEqual(Set(matches.map(\.providerID)), expected)
            }
        }
        XCTAssertEqual(PokemonNameMatcher.matches(
            ["Impostor Professor Oak's Revenge", "Imposter Professor Oak's Revenge"],
            readings: ["Imposter Professor Oak's Revenge"]), [1], "The alias applies only to the exact whole title")
    }

    /// N and AZ print nothing else in the title band. Their title evidence must
    /// reach the bundled checklist, and the 30th Classic N must stay a choice.
    func testShortSupporterTitlesResolveFromTheBundledChecklist() async throws {
        let store = PokemonChecklistStore()
        let loaded = await store.bundledSnapshot()
        let snapshot = try XCTUnwrap(loaded)
        let registry = PokemonCatalogRegistry.bundledSeed

        func resolution(_ localID: String, _ denominator: Int,
                        titles: [String]) -> PokemonHistoricalIdentityResolution {
            let number = PokemonPrintedNumberEvidence(localID: localID, denominator: denominator,
                                                      scheme: .officialSet)
            guard case let .pokemonHistorical(evidence)? = PokemonHistoricalScanParser.parse(
                number: number, titleLines: ["TRAINER"] + titles + ["Supporter"])?.legacyIdentity else {
                XCTFail("\(titles) \(localID)/\(denominator) produced no title evidence")
                return .unsupported
            }
            let candidates = PokemonOfflineCardFactory.candidates(in: snapshot, number: number, registry: registry)
            return PokemonHistoricalIdentityResolver.resolve(evidence,
                candidateSetIDs: candidates.map(\.setID), in: candidates)
        }

        for (localID, denominator, title, expected) in [
            ("92", 101, "N", "bw3-92"), ("96", 108, "N", "bw5-96"), ("105", 124, "N", "xy10-105"),
            ("91", 119, "AZ", "xy4-91"), ("117", 119, "AZ", "xy4-117")
        ] {
            guard case let .unique(card) = resolution(localID, denominator, titles: [title]) else {
                return XCTFail("Expected \(expected) for \(title) \(localID)/\(denominator)")
            }
            XCTAssertEqual(card.providerID, expected)
        }

        guard case let .ambiguous(classic) = resolution("101", 101, titles: ["N"]) else {
            return XCTFail("The original and 30th Classic N share 101/101")
        }
        XCTAssertEqual(Set(classic.map(\.providerID)), ["bw3-101", "30th-c-021"])

        // Stray "N" OCR beside a misread Steven's Advice must not choose N.
        guard case let .ambiguous(stray) = resolution("92", 101, titles: ["N", "Steven's Advicc"]) else {
            return XCTFail("A short exact reading cannot hide an approximate longer title")
        }
        XCTAssertEqual(Set(stray.map(\.providerID)), ["bw3-92", "ex5-92"])
    }

    /// Readings from a real scan of the 30th Classic Palkia LV.X. The original
    /// prints the same title and `106/106`, so the collector must be asked.
    func testPalkiaLevelXOffersTheOriginalAndThe30thClassicReprint() async throws {
        let loaded = await PokemonChecklistStore().bundledSnapshot()
        let snapshot = try XCTUnwrap(loaded)
        let number = PokemonPrintedNumberEvidence(localID: "106", denominator: 106, scheme: .officialSet)
        let parsed = PokemonHistoricalScanParser.parse(number: number, titleLines: [
            "hp 120", "hp 120 c", "hp 120 g", "hp120", "hp120 v", "level up", "palkia i x", "palkia iv z"
        ])
        guard case let .pokemonHistorical(evidence)? = parsed?.legacyIdentity else {
            return XCTFail("Expected historical Pokémon evidence")
        }
        let candidates = PokemonOfflineCardFactory.candidates(in: snapshot, number: number)
        XCTAssertGreaterThan(candidates.count, 2, "Unrelated cards also print 106/106")
        guard case let .ambiguous(matches) = PokemonHistoricalIdentityResolver.resolve(
            evidence, candidateSetIDs: candidates.map(\.setID), in: candidates) else {
            return XCTFail("Expected a choice between the two Palkia LV.X printings")
        }
        XCTAssertEqual(Set(matches.map(\.providerID)), ["dp4-106", "30th-c-022"])
        XCTAssertEqual(matches.map(\.name), ["Palkia", "Palkia"])
        XCTAssertTrue(matches.allSatisfy { $0.artworkURL != nil })
    }

    /// Needs attention lists these rows directly, so none may show the folded
    /// matching name, and every 30th Classic row has a reviewed picture.
    func testReprintCandidatesShowCatalogNamesAndArtwork() async throws {
        let loaded = await PokemonChecklistStore().bundledSnapshot()
        let snapshot = try XCTUnwrap(loaded)
        let celebrations = try XCTUnwrap(snapshot.entry(forProviderID: "cel25cc"))
        var catalogNames = Dictionary(
            try XCTUnwrap(snapshot.checklist(for: celebrations.set.catalogID)).map { ($0.providerID, $0.name) },
            uniquingKeysWith: { first, _ in first })
        catalogNames["30th-c-008"] = "Pikachu & Zekrom GX"
        catalogNames["30th-c-015"] = "Erika's Jigglypuff"
        catalogNames["30th-c-023"] = "M Gardevoir EX"

        var count = 0
        let registry = PokemonCatalogRegistry.bundledSeed
        for member in registry.membershipDescriptors.flatMap({ $0.membershipRecognition?.members ?? [] }) {
            let number = PokemonPrintedNumberEvidence(localID: member.printedLocalID,
                denominator: member.printedDenominator, scheme: .officialSet)
            let card = try XCTUnwrap(PokemonOfflineCardFactory.candidates(in: snapshot, number: number)
                .first { $0.providerID == member.providerCardID }, member.providerCardID)
            XCTAssertNotEqual(card.name, member.canonicalName, member.providerCardID)
            XCTAssertEqual(CatalogIdentityNormalization.canonicalText(card.name), member.canonicalName)
            if let expected = catalogNames[card.providerID] { XCTAssertEqual(card.name, expected) }
            if card.setID == "30th-c" { XCTAssertNotNil(card.artworkURL, card.providerID) }
            count += 1
        }
        XCTAssertEqual(count, 54)
        XCTAssertEqual(PokemonCatalogRegistry.reprintDisplayName(
            providerID: "30th-c-022", canonicalName: "dialga"), "dialga")
    }

    func testBirthdayPikachuDoesNotInventTheSupplierDenominator() throws {
        let registry = PokemonCatalogRegistry.bundledSeed
        XCTAssertNil(registry.membershipRecognition(forProviderSetID: "cel25cc"),
                     "Partial historical aliases must stay outside ordinary descriptors")
        let membership = try XCTUnwrap(registry.membershipDescriptors.first {
            $0.providerSetID == "cel25cc"
        }?.membershipRecognition)
        XCTAssertEqual(membership.members.count, 24)
        XCTAssertFalse(membership.members.contains { $0.providerCardID == "cel25cc-CC008" })
        XCTAssertNil(PokemonHistoricalScanParser.numberEvidence(in: ["24"]))
        let invented = PokemonPrintedNumberEvidence(localID: "24", denominator: 53, scheme: .officialSet)
        XCTAssertFalse(PokemonHistoricalIdentityResolver.membershipIdentities(for: invented, in: registry)
            .contains { $0.setID == "cel25cc" })
        let synthetic = PokemonPrintedNumberEvidence(localID: "CC008", denominator: 25, scheme: .officialSet)
        XCTAssertTrue(PokemonHistoricalIdentityResolver.membershipIdentities(for: synthetic, in: registry).isEmpty)
    }

    func testFirstLaunchClassicChoiceRequiresChecklistBeforeOfflineResolution() async throws {
        let root = SliceCFixture.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PokemonChecklistStore(root: root)
        let bundled = await store.bundledSnapshot()
        let snapshot = try XCTUnwrap(bundled)
        let registry = PokemonCatalogRegistry.bundledSeed
        let number = PokemonPrintedNumberEvidence(localID: "58", denominator: 102, scheme: .officialSet)
        let candidate = try XCTUnwrap(PokemonHistoricalIdentityResolver.membershipIdentities(
            for: number,
            in: registry
        ).first { $0.providerID == "30th-c-014" })
        XCTAssertFalse(snapshot.manifest.entries.contains { $0.providerID == "30th-c" })
        XCTAssertNil(PokemonOfflineCardFactory.card(
            in: snapshot,
            candidate: candidate,
            number: number,
            registry: registry
        ))
    }

    func testEnergyHeaderResolvesOneEnergyAndAsksWhenTheNumberIsShared() throws {
        func resolve(_ localID: String, _ total: Int, _ cards: [(String, String)]) -> PokemonHistoricalIdentityResolution {
            PokemonHistoricalIdentityResolver.resolve(
                .init(number: .init(localID: localID, denominator: total, scheme: .officialSet), titleCandidates: ["energy"]),
                candidateSetIDs: cards.map(\.0),
                in: cards.map { set, name in
                    PokemonCatalogCardIdentity(providerID: "\(set)-\(localID)", setID: set, setName: set,
                                               localID: localID, name: name, releaseYear: nil)
                }
            )
        }
        guard case let .unique(card) = resolve("106", 106, [
            ("ex9", "Fighting Energy"), ("dp4", "Palkia"), ("xy2", "Pokémon Fan Club")
        ]) else { return XCTFail("Only one Energy is numbered 106/106") }
        XCTAssertEqual(card.providerID, "ex9-106")
        guard case let .ambiguous(cards) = resolve("127", 132, [
            ("dp3", "Potion"), ("gym1", "Fighting Energy"), ("gym2", "Fighting Energy")
        ]) else { return XCTFail("Two sets share this Energy number") }
        XCTAssertEqual(cards.map(\.providerID), ["gym1-127", "gym2-127"])
    }

    func testBundledClassicPikachuKeepsBaseSetScanAmbiguousAndAvailableAsChoice() {
        let registry = PokemonCatalogRegistry.bundledSeed
        let number = PokemonPrintedNumberEvidence(
            localID: "58",
            denominator: 102,
            scheme: .officialSet
        )
        let evidence = PokemonHistoricalScanEvidence(
            number: number,
            titleCandidates: ["pikachu"]
        )
        let classic = PokemonHistoricalIdentityResolver.membershipIdentities(
            for: evidence,
            in: registry
        )
        XCTAssertEqual(
            registry.membershipRecognition(forProviderSetID: "30th-c")?.members.count,
            30
        )
        XCTAssertEqual(classic.map(\.providerID), ["30th-c-014"])
        XCTAssertEqual(classic.first?.choiceLabel, "30th Classic · 2026")

        let setID = CatalogSetID(game: .pokemon, providerID: "base1")
        let set = CatalogSet(
            catalogID: setID,
            name: "Base Set — Unlimited",
            code: "BS",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 102,
            releaseDate: nil,
            sortRank: 1
        )
        let summary = CatalogCardSummary(
            game: .pokemon,
            providerID: "base1-58",
            setID: setID,
            setName: set.name,
            setCode: set.code,
            name: "Pikachu",
            collectorNumber: "58",
            thumbnailURL: nil,
            imageURL: nil
        )
        let entry = PokemonChecklistSnapshotEntry(
            set: set,
            providerID: "base1",
            providerFingerprint: "base-fixture",
            officialCount: 102,
            standardSlotCount: 102,
            expandedSlotCount: 102,
            resource: "base1.json"
        )
        let snapshot = PokemonChecklistSnapshot(
            manifest: PokemonChecklistSnapshotManifest(
                schemaVersion: PokemonChecklistSnapshotVersion.schema,
                rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
                generatedAt: .now,
                directoryFingerprint: "base-fixture",
                entries: [entry]
            ),
            checklists: [set.id: [summary]]
        )

        XCTAssertNil(PokemonOfflineCardFactory.historicalCard(
            in: snapshot,
            evidence: evidence,
            registry: registry
        ))
        XCTAssertEqual(
            PokemonOfflineCardFactory.candidates(
                in: snapshot,
                number: number,
                registry: registry
            ).map(\.providerID),
            ["30th-c-014", "base1-58"]
        )
    }

    func testSelectedClassicPikachuResolvesFromOfflineChecklistUsingMembershipNumber() throws {
        let registry = PokemonCatalogRegistry.bundledSeed
        let number = PokemonPrintedNumberEvidence(
            localID: "58",
            denominator: 102,
            scheme: .officialSet
        )
        let candidate = try XCTUnwrap(PokemonHistoricalIdentityResolver.membershipIdentities(
            for: number,
            in: registry
        ).first { $0.providerID == "30th-c-014" })
        let setID = CatalogSetID(game: .pokemon, providerID: "30th-c")
        let set = CatalogSet(
            catalogID: setID,
            name: candidate.setName,
            code: "30C",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 30,
            releaseDate: nil,
            sortRank: 1
        )
        let summary = CatalogCardSummary(
            game: .pokemon,
            providerID: "30th-c-014",
            setID: setID,
            setName: set.name,
            setCode: set.code,
            name: "Pikachu",
            collectorNumber: "014",
            thumbnailURL: nil,
            imageURL: nil
        )
        let entry = PokemonChecklistSnapshotEntry(
            set: set,
            providerID: "30th-c",
            providerFingerprint: "classic-fixture",
            officialCount: 30,
            standardSlotCount: 30,
            expandedSlotCount: 30,
            resource: "30th-c.json"
        )
        let snapshot = PokemonChecklistSnapshot(
            manifest: PokemonChecklistSnapshotManifest(
                schemaVersion: PokemonChecklistSnapshotVersion.schema,
                rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
                generatedAt: .now,
                directoryFingerprint: "classic-fixture",
                entries: [entry]
            ),
            checklists: [set.id: [summary]]
        )

        guard case let .pokemon(card, setCode) = PokemonOfflineCardFactory.card(
            in: snapshot,
            candidate: candidate,
            number: number,
            registry: registry
        )?.legacyIdentity else {
            return XCTFail("Selected Classic Pikachu should resolve from its checklist row")
        }
        XCTAssertEqual(card.id, "30th-c-014")
        XCTAssertEqual(card.set.id, "30th-c")
        XCTAssertEqual(card.localId, "58")
        XCTAssertEqual(card.set.cardCount.official, 102)
        XCTAssertEqual(setCode, "30C")

        let wrongNumber = PokemonPrintedNumberEvidence(
            localID: "59",
            denominator: 102,
            scheme: .officialSet
        )
        XCTAssertNil(PokemonOfflineCardFactory.card(
            in: snapshot,
            candidate: candidate,
            number: wrongNumber,
            registry: registry
        ))
    }

    func test30thClassicCollectionSharesDisplayCodeWithoutClaimingScannerNamespace() {
        let expansion = SliceCFixture.descriptor(
            providerSetID: "30th",
            printedCode: "30C",
            officialCount: 128,
            releaseOrder: 22,
            displayName: "30th Celebration"
        )
        let classic = PokemonCatalogSetDescriptor(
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
        let registry = SliceCFixture.registry(descriptors: [expansion, classic])

        XCTAssertEqual(registry.expansionCodes, ["30C"])
        XCTAssertEqual(registry.expansion(forPrintedCode: "30C")?.providerSetID, "30th")
        XCTAssertEqual(registry.printedCode(forProviderSetID: "30th-c"), "30C")
        XCTAssertFalse(registry.isScanEnabled(forProviderSetID: "30th-c"))

        let scanner = CardScanner()
        scanner.usePokemonRegistry(registry)
        scanner.drainProfileQueuesForTesting()
        guard case let .identified(subject) = scanner.recognitionOutcomeForTesting(["30C 001/128"]),
              case let .pokemon(_, _, _, definition) = subject.identifier.legacyIdentity else {
            return XCTFail("30C should resolve to the scannable 30th expansion")
        }
        XCTAssertEqual(definition.tcgdexSetID, "30th")
    }

    func testSignedActivationInstallsFixtureCodeWithoutRestart() async throws {
        let root = SliceCFixture.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let coordinator = PokemonCatalogCoordinator(
            store: PokemonCatalogReleaseStore(root: root),
            client: PokemonCatalogUpdateClient(),
            keys: [SliceCFixture.pinnedKey]
        )
        await coordinator.loadPersistedOrBundled()

        let scanner = CardScanner()
        scanner.usePokemonRegistry(await coordinator.registry)
        scanner.drainProfileQueuesForTesting()
        XCTAssertEqual(scanner.recognitionOutcomeForTesting(["TST 001/100"]), .nothing)

        let events = await coordinator.activationEvents()
        let eventTask = Task { () -> PokemonCatalogCoordinator.ActivationEvent in
            for await event in events { return event }
            fatalError("Activation stream ended before the fixture event")
        }
        let release = SliceCFixture.registry(revision: 1)
        let envelope = try SliceCFixture.signedEnvelope(registry: release, revision: 1)
        let result = await coordinator.activateEnvelope(envelope)
        guard case .activated = result else {
            return XCTFail("Signed fixture release was not activated")
        }

        let event = await eventTask.value
        scanner.usePokemonRegistry(event.registry)
        scanner.drainProfileQueuesForTesting()

        guard case let .identified(subject) = scanner.recognitionOutcomeForTesting(["TST 001/100"]),
              case let .pokemon(code, localID, total, definition) = subject.identifier.legacyIdentity else {
            return XCTFail("Activated fixture code was not recognized")
        }
        XCTAssertEqual(code, "TST")
        XCTAssertEqual(localID, "001")
        XCTAssertEqual(total, 100)
        XCTAssertEqual(definition.tcgdexSetID, "sv99")
        XCTAssertTrue(scanner.customWordsForTesting.contains("TST"))
    }

    func testFixtureCodeIsRejectedBeforeActivationAndWhenDisabled() {
        let bundledProfile = PokemonScanProfile.bundledSeed
        XCTAssertNil(bundledProfile.parse(["TST 001/100"]))

        let scanner = CardScanner()
        scanner.usePokemonRegistry(SliceCFixture.registry())
        scanner.drainProfileQueuesForTesting()
        guard case .identified = scanner.recognitionOutcomeForTesting(["TST 001/100"]) else {
            return XCTFail("Enabled fixture should be recognized")
        }

        scanner.usePokemonRegistry(
            SliceCFixture.registry(
                revision: 2,
                descriptors: [SliceCFixture.descriptor(scanEnabled: false)]
            )
        )
        scanner.drainProfileQueuesForTesting()
        XCTAssertEqual(scanner.recognitionOutcomeForTesting(["TST 001/100"]), .nothing)
        XCTAssertFalse(scanner.customWordsForTesting.contains("TST"))
    }

    func testDisabledSetCannotMatchHistoricalDenominatorButRemainsBrowseVisible() {
        let fixture = SliceCFixture.historicalFixture()
        let enabled = SliceCFixture.registry()
        let disabled = SliceCFixture.registry(
            revision: 2,
            descriptors: [SliceCFixture.descriptor(scanEnabled: false)]
        )

        XCTAssertNotNil(
            PokemonOfflineCardFactory.historicalCard(
                in: fixture.snapshot,
                evidence: fixture.evidence,
                registry: enabled
            )
        )
        XCTAssertNil(
            PokemonOfflineCardFactory.historicalCard(
                in: fixture.snapshot,
                evidence: fixture.evidence,
                registry: disabled
            )
        )
        XCTAssertEqual(fixture.snapshot.sets.map(\.providerID), [fixture.set.providerID])
    }

    func testMetadataOnlyActivationPreservesConfirmationButVocabularyChangeResetsIt() {
        let v1 = SliceCFixture.registry(revision: 1)
        let v2 = SliceCFixture.registry(
            revision: 2,
            descriptors: [SliceCFixture.descriptor(displayName: "Renamed Test Set")]
        )
        let v3 = SliceCFixture.registry(
            revision: 3,
            descriptors: [
                SliceCFixture.descriptor(),
                SliceCFixture.descriptor(
                    providerSetID: "sv100",
                    printedCode: "NEW",
                    officialCount: 111,
                    releaseOrder: 100,
                    displayName: "New Test Set"
                )
            ]
        )

        let scanner = CardScanner()
        scanner.usePokemonRegistry(v1)
        scanner.drainProfileQueuesForTesting()
        XCTAssertNil(scanner.observeConfirmationForTesting(["TST 001/100"]))

        scanner.usePokemonRegistry(v2)
        scanner.drainProfileQueuesForTesting()
        XCTAssertNotNil(scanner.observeConfirmationForTesting(["TST 001/100"]))

        // Start a new partial window, then activate a materially different
        // vocabulary. The old observation must not combine with two readings
        // after the activation.
        scanner.usePokemonRegistry(v1)
        scanner.drainProfileQueuesForTesting()
        XCTAssertNil(scanner.observeConfirmationForTesting(["TST 001/100"]))
        scanner.usePokemonRegistry(v3)
        scanner.drainProfileQueuesForTesting()
        XCTAssertNil(scanner.observeConfirmationForTesting(["TST 001/100"]))
        XCTAssertNotNil(scanner.observeConfirmationForTesting(["TST 001/100"]))
    }

    func testPokemonAdapterRetainsModernEvidenceButRejectsStaleHistoricalMembership() throws {
        let firstRegistry = SliceCFixture.registry()
        // Even equal revisions must have different authority when membership changes.
        let laterRegistry = SliceCFixture.registry(descriptors: [SliceCFixture.descriptor(officialCount: 101)])
        let first = PokemonCatalogAdapter(registry: firstRegistry)
        let later = PokemonCatalogAdapter(registry: laterRegistry)
        XCTAssertNotEqual(first.generation, later.generation)
        let modern = try XCTUnwrap(PokemonScanProfile(registry: firstRegistry).parse("TST 001/100"))
        let dispatched = try first.prepareLookupIdentifier(modern)
        let prepared = try later.prepareLookupIdentifier(dispatched)
        XCTAssertEqual(prepared.fields, modern.fields)
        XCTAssertEqual(prepared.suppressionIdentity, modern.suppressionIdentity)
        XCTAssertEqual(prepared.catalogGeneration, later.generation)
        XCTAssertTrue(later.acceptsCompletion(for: dispatched, fromGeneration: first.generation))

        let historical = ScanIdentifier.pokemonHistorical(SliceCFixture.historicalFixture().evidence)
        let oldHistorical = try first.prepareLookupIdentifier(historical)
        XCTAssertFalse(later.acceptsCompletion(for: oldHistorical, fromGeneration: first.generation))
        XCTAssertThrowsError(try later.prepareLookupIdentifier(oldHistorical))
        let retry = try later.identifierForRetry(oldHistorical)
        XCTAssertEqual(retry.fields, historical.fields)
        XCTAssertEqual(retry.catalogGeneration, later.generation)
    }

    func testDispatchedIdentifierRetainsTheDefinitionThatParsedIt() {
        let first = PokemonScanProfile(
            registry: SliceCFixture.registry()
        )
        let later = PokemonScanProfile(
            registry: SliceCFixture.registry(
                revision: 2,
                descriptors: [SliceCFixture.descriptor(officialCount: 101)]
            )
        )

        guard case let .pokemon(_, _, firstTotal, firstDefinition)? = first.parse("TST 001/100")?.legacyIdentity,
              case let .pokemon(_, _, laterTotal, laterDefinition)? = later.parse("TST 001/101")?.legacyIdentity else {
            return XCTFail("Fixture profiles did not produce their own identifiers")
        }
        XCTAssertEqual(firstTotal, 100)
        XCTAssertEqual(firstDefinition.officialCount, 100)
        XCTAssertEqual(laterTotal, 101)
        XCTAssertEqual(laterDefinition.officialCount, 101)
        XCTAssertNotEqual(firstDefinition, laterDefinition)
    }
}
