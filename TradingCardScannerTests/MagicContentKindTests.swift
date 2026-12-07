import XCTest
import Foundation
@testable import TradingCardScanner

/// The token/art identity fix.
///
/// The bug these protect against is silent: scanning a Clue token added
/// Invisible Woman, with no error and a plausible-looking result.
final class MagicContentKindTests: XCTestCase {
    func testBundledForgottenRealmsFamilyDistinguishesAllThreePromoProducts() throws {
        let identifier = ScanIdentifier.magic(setCode: "AFR", collectorNumber: "0100", language: "en")
        let family = try XCTUnwrap(MagicPrintingFamily.matching(identifier))
        let choices = Dictionary(uniqueKeysWithValues: family.members.map { ($0.collectorNumber, $0.label) })
        XCTAssertEqual(choices, ["100": "Original printing", "100a": "D&D ampersand foil",
                                 "100p": "Promo Pack stamp", "100s": "Prerelease date stamp"])
        XCTAssertNil(try MagicPrintingFamily.matching(.magic(setCode: "AFR", collectorNumber: "100", language: "fr")))
        XCTAssertNil(try MagicPrintingFamily.matching(.magic(setCode: "AFR", collectorNumber: "100", language: "en", contentKind: .token)))
    }

    func testBundledSerializedPrintingUsesTheSharedPrintedNumber() throws {
        let identifier = ScanIdentifier.magic(setCode: "MUL", collectorNumber: "0141", language: "en")
        let family = try XCTUnwrap(MagicPrintingFamily.matching(identifier))
        XCTAssertEqual(family.members.map(\.collectorNumber), ["141", "141z"])
        XCTAssertEqual(family.members.last?.label, "Numbered serial stamp")
        // The suffix on the serialized Traveling Chocobo is actually printed.
        XCTAssertNil(try MagicPrintingFamily.matching(.magic(setCode: "FIN", collectorNumber: "551f", language: "en")))
    }

    func testLateAlaraPrintingUsesOnlyItsReviewedModernFooter() {
        let adapter = MagicRecognitionAdapter(profile: .init(definitions: [.init(code: "DTK", printedSize: 264)]))
        let expected = GameRecognitionOutcome.identified(ScanSubject(identifier:
            .magic(setCode: "ALA", collectorNumber: "250", language: "en")))
        XCTAssertTrue(adapter.customWords.contains("ALA"))
        for texts in [["250 M", "ALA • EN"], ["250 M", "ALA", "EN"], ["025O M ALA EN"]] {
            XCTAssertEqual(adapter.identify(texts.map { .init(text: $0) }), expected)
        }
        for texts in [["249 M", "ALA EN"], ["250a M", "ALA EN"], ["T 250", "ALA EN"],
                      ["250/249 M", "ALA EN"], ["250 M EN", "ALA FR"],
                      ["250 M ALA EN", "ALA FR"], ["ALA EN"]] {
            guard case let .rejected(rejection) = adapter.identify(texts.map { .init(text: $0) }) else {
                XCTFail("An unreviewed ALA footer must not become a modern printing: \(texts)")
                continue
            }
            XCTAssertTrue(rejection.blocksFallbackRecognition)
        }
        XCTAssertEqual(adapter.identify([.init(text: "250 M"), .init(text: "ALA FR")]), .nothing)
        XCTAssertEqual(adapter.identify([.init(text: "173/249"), .init(text: "© 2008 Wizards of the Coast")]),
            .nothing, "Original ALA footers must remain eligible for the existing historical route")
        XCTAssertEqual(adapter.identify([.init(text: "250 M ALA EN"), .init(text: "135/264 DTK EN")]), .ambiguous)
        let detached = [RecognizedLine(text: "ALA EN", boundingBox: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.03)),
            RecognizedLine(text: "250 M", boundingBox: CGRect(x: 0.85, y: 0.1, width: 0.05, height: 0.03))]
        guard case let .rejected(rejection) = adapter.identify(detached) else {
            return XCTFail("The exact exception must still respect collector geometry")
        }
        XCTAssertTrue(rejection.blocksFallbackRecognition)
    }

    func testLateAlaraPrintingValidatesItsPrintingDateAndExactProviderIdentity() async throws {
        let recorder = MagicAdapterTestRecorder()
        MagicAdapterTestProtocol.recorder = recorder
        defer { MagicAdapterTestProtocol.recorder = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagicAdapterTestProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let adapter = MagicCatalogAdapter(source: ScryfallService(breaker: TCGdexCircuitBreaker(), session: session))
        let identity = ScanIdentifier.magic(setCode: "ALA", collectorNumber: "250", language: "en")
        recorder.setCardChanges(["id": "2e181878-d9fb-44d5-98ce-2899793ab2e7", "name": "Rafiq of the Many",
            "released_at": "2022-04-29", "frame_effects": ["showcase"], "finishes": ["nonfoil"]])
        guard case let .resolved(resolution) = try await adapter.lookup(identity) else {
            return XCTFail("A modern printing in an older set must resolve")
        }
        XCTAssertEqual(resolution.card.providerID, "2e181878-d9fb-44d5-98ce-2899793ab2e7")
        XCTAssertEqual(recorder.paths, ["/cards/ala/250/en"])
        recorder.setCardChanges(["released_at": "2008-10-03"])
        do { _ = try await adapter.lookup(identity); XCTFail("The exact exception cannot bypass the printing-date gate") }
        catch ScryfallError.unsupportedPrinting {}
        for change in [["collector_number": "249"], ["set": "plst"], ["lang": "fr"]] {
            recorder.setCardChanges(change)
            do { _ = try await adapter.lookup(identity); XCTFail("Provider identity still has to match: \(change)") }
            catch ScryfallError.identityMismatch {}
        }
    }

    func testShadowChecksALiveScanAnswerAgainstTheLocalCatalog() async throws {
        try XCTSkipIf(Bundle.main.url(forResource: MagicCatalogV2Bootstrap.testSeedDirectory, withExtension: nil) == nil
                      && Bundle.main.url(forResource: MagicCatalogV2Bootstrap.signedSeedDirectory, withExtension: nil) == nil,
                      "Needs a bundled Magic v2 seed")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MagicScanShadow-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root); MagicAdapterTestProtocol.recorder = nil }
        let bundled: MagicCatalogV2 = try XCTUnwrap(MagicCatalogV2Bootstrap.loadSeed(bundle: .main, keys: MagicCatalogV2Bootstrap.keys(MagicCatalogSignatureVerifier.pinnedKeys))).catalog
        let coordinator = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1")), keys: [],
            rolloutMode: .remoteValidationOnly,
            localCatalog: {
                MagicCatalogV2Coordinator(rootURL: root.appendingPathComponent("v2"), endpoint: nil, keys: [:],
                                          mode: .localShadow, bundled: bundled)
            })
        let recorder = MagicAdapterTestRecorder()
        MagicAdapterTestProtocol.recorder = recorder
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagicAdapterTestProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let adapter = MagicCatalogAdapter(source: ScryfallService(breaker: TCGdexCircuitBreaker(), session: session),
                                          coordinator: coordinator)
        // A live answer no local printing can match is recorded, off the scan's path.
        guard case .resolved = try await adapter.lookup(.magic(setCode: "FIN", collectorNumber: "568", language: "en")) else {
            return XCTFail("The live lookup still answers the scan")
        }
        // The comparison runs after the scan answers, so a loaded runner can take seconds to record it.
        var ledger = await coordinator.parityLedger
        for _ in 0..<3_000 {
            if ledger[.scanResolution].comparisons > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
            ledger = await coordinator.parityLedger
        }
        XCTAssertEqual(ledger[.scanResolution].comparisons, 1)
        XCTAssertEqual(ledger[.scanResolution].mismatches, 1)
        XCTAssertTrue(ledger[.scanResolution].recentExamples.first?.hasPrefix("fin #568: live fixture-fin-568, local ") == true,
                      "\(ledger[.scanResolution].recentExamples)")
        XCTAssertEqual(recorder.paths, ["/cards/fin/568/en"], "The comparison makes no live request")
    }

    // MARK: PR 4.8, scan on the local catalog

    private func localAuthority(_ root: URL, session: URLSession) throws -> MagicCatalogAdapter {
        try XCTSkipIf(Bundle.main.url(forResource: MagicCatalogV2Bootstrap.testSeedDirectory, withExtension: nil) == nil
                      && Bundle.main.url(forResource: MagicCatalogV2Bootstrap.signedSeedDirectory, withExtension: nil) == nil,
                      "Needs a bundled Magic v2 seed")
        let bundled: MagicCatalogV2 = try XCTUnwrap(MagicCatalogV2Bootstrap.loadSeed(bundle: .main, keys: MagicCatalogV2Bootstrap.keys(MagicCatalogSignatureVerifier.pinnedKeys))).catalog
        let coordinator = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1")), keys: [],
            rolloutMode: .remoteAuthority,
            localCatalog: {
                MagicCatalogV2Coordinator(rootURL: root.appendingPathComponent("v2"), endpoint: nil, keys: [:],
                                          mode: .localAuthority, bundled: bundled)
            })
        return MagicCatalogAdapter(source: ScryfallService(breaker: TCGdexCircuitBreaker(), session: session),
                                   coordinator: coordinator)
    }

    private static func historicalEvidence(_ title: String, englishConfirmed: Bool = false) -> MagicHistoricalLiveEvidence {
        var evidence = MagicHistoricalLiveEvidence(
            title: title, collectorNumber: nil, denominator: nil,
            titleBounds: CGRect(x: 0.1, y: 0.8, width: 0.6, height: 0.06), numberBounds: nil,
            encounterID: UUID(uuidString: "00000000-0000-4000-8000-000000000048")!,
            recognitionVersion: MagicHistoricalLiveEvidence.version)
        evidence.englishConfirmed = englishConfirmed
        return evidence
    }

    func testLocalAuthorityScansEveryKindOfMagicCardOffline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MagicLocalScan-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root); MagicAdapterTestProtocol.recorder = nil }
        let recorder = MagicAdapterTestRecorder()
        recorder.setFailure(.notConnectedToInternet)
        MagicAdapterTestProtocol.recorder = recorder
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagicAdapterTestProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let adapter = try localAuthority(root, session: session)

        func resolvedID(_ identifier: ScanIdentifier) async throws -> String? {
            guard case let .resolved(resolution) = try await adapter.lookup(identifier) else { return nil }
            if case let .magic(card) = resolution.card.legacyIdentity { XCTAssertNil(card.prices, "Prices come from the price store") }
            return resolution.card.providerID
        }
        // A modern footer, a token and an art card each route through the local index.
        let regular = try await resolvedID(.magic(setCode: "M15", collectorNumber: "189", language: "en"))
        XCTAssertEqual(regular, "01702401-9dfe-4e52-9d6d-cf594261b009")
        let token = try await resolvedID(.magic(setCode: "M15", collectorNumber: "11", language: "en", contentKind: .token))
        XCTAssertEqual(token, "2569593a-d2f2-414c-9e61-2c34e8a5832d")
        let art = try await resolvedID(.magic(setCode: "SNC", collectorNumber: "42", language: "en", contentKind: .artCard))
        XCTAssertEqual(art, "069992cc-143f-4dfd-a7fc-8c965530bb9e")

        // The live lookup's errors hold: a pre-modern footer, a missing number.
        do { _ = try await adapter.lookup(.magic(setCode: "LEA", collectorNumber: "232", language: "en")); XCTFail() }
        catch ScryfallError.unsupportedPrinting {}
        do { _ = try await adapter.lookup(.magic(setCode: "M15", collectorNumber: "9999", language: "en")); XCTFail() }
        catch ScryfallError.cardNotFound {}

        // An ambiguous footer offers its family from local shards, and the
        // choice resolves to the local row.
        let footer = ScanIdentifier.magic(setCode: "2X2", collectorNumber: "0106", language: "en")
        guard case let .needsPrintingChoice(_, candidates) = try await adapter.lookup(footer) else {
            return XCTFail("An ambiguous footer needs a choice")
        }
        XCTAssertEqual(candidates.map(\.id), ["bd35664f-b99d-46b6-988e-8f2814b0a854", "2b70ad8b-4d30-4f16-be8a-73ad9c6d2355"])
        let chosen = try await adapter.resolve(candidates[1], for: footer)
        XCTAssertEqual(chosen.card.providerID, candidates[1].id)

        // A pre-modern title offers its printings, and saving a choice checks
        // it against the local family, offline.
        let lookup = try Self.historicalEvidence("Black Lotus").identifier()
        guard case let .needsPrintingChoice(_, lotus) = try await adapter.lookup(lookup) else {
            return XCTFail("A historical title needs a choice")
        }
        let alpha = try XCTUnwrap(lotus.first { $0.id == "b0faa7f2-b547-42c4-a810-839da50dadfe" })
        let confirmed = try Self.historicalEvidence("Black Lotus", englishConfirmed: true).identifier()
        let resolution = try await adapter.resolve(alpha, for: confirmed)
        XCTAssertEqual(resolution.card.providerID, alpha.id)
        try await adapter.validateAcquisition(confirmed, resolvedCard: resolution.card, automatic: false)

        XCTAssertEqual(recorder.paths, [], "Local authority scans with no live request")
    }

    func testLocalHistoricalFamiliesMatchTheLiveSearch() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "historical-families", withExtension: "json", subdirectory: "TradingCards/MagicDelivery"))
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let titles = try XCTUnwrap(fixture["titles"] as? [String: [Any]])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MagicLocalHistorical-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root); MagicAdapterTestProtocol.recorder = nil }
        let recorder = MagicAdapterTestRecorder()
        MagicAdapterTestProtocol.recorder = recorder
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagicAdapterTestProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let local = try localAuthority(root, session: session)
        let live = MagicCatalogAdapter(source: ScryfallService(breaker: TCGdexCircuitBreaker(), session: session))
        // Split, flip, transform and leveler cards, a title with quotes, and
        // titles with many printings.
        XCTAssertEqual(titles.count, 8)
        for (title, cards) in titles.sorted(by: { $0.key < $1.key }) {
            recorder.setSearchCards(cards)
            let identifier = try Self.historicalEvidence(title).identifier()
            guard case let .needsPrintingChoice(liveGroup, liveCandidates) = try await live.lookup(identifier) else {
                XCTFail("Live answers \(title) with a choice"); continue
            }
            recorder.setSearchCards(nil)
            guard case let .needsPrintingChoice(localGroup, localCandidates) = try await local.lookup(identifier) else {
                XCTFail("Local answers \(title) with a choice"); continue
            }
            XCTAssertEqual(localGroup.id, liveGroup.id, title)
            XCTAssertEqual(localCandidates.map(\.id), liveCandidates.map(\.id), title)
            XCTAssertEqual(localCandidates.map(\.canonicalCardID), liveCandidates.map(\.canonicalCardID), title)
            XCTAssertEqual(localCandidates.map(\.printedIdentifier), liveCandidates.map(\.printedIdentifier), title)
        }
    }

    func testDragonfuryMarkerCannotFallThroughToAnOrdinaryPrinting() {
        let adapter = MagicRecognitionAdapter(profile: .init(definitions: [.init(code: "DTK", printedSize: 264)]))
        let rejected: [[String]] = [
            ["136/264 C Tarkir Dragonfury", "DTK EN"],
            ["135/265 C Tarkir Dragonfury", "DTK EN"],
            ["135/264 C Tarkir Dragonfury", "DTK FR"],
            ["Tarkir Dragonfury", "DTK EN"],
            ["136/264 C Tarkir", "Dragonfury", "DTK EN"],
            // Four observations exceed the reviewed three-observation window.
            // Keep the known promo unresolved instead of borrowing the base ID.
            ["135/264 C", "Tarkir", "Dragonfury", "DTK EN"]
        ]
        for texts in rejected {
            guard case let .rejected(rejection) = adapter.identify(texts.map { .init(text: $0) }) else {
                XCTFail("Incomplete or conflicting promo evidence must not identify a base card: \(texts)")
                continue
            }
            XCTAssertTrue(rejection.blocksFallbackRecognition)
        }
        XCTAssertEqual(adapter.identify([.init(text: "136/264 C"), .init(text: "DTK EN")]),
            .identified(ScanSubject(identifier: .magic(setCode: "DTK", collectorNumber: "136", language: "en"))))
    }

    func testReviewedPromoMappingsSurviveSplitReleaseLabels() {
        let adapter = MagicRecognitionAdapter(profile: .init(definitions: [.init(code: "DTK", printedSize: 264)]))
        for number in ["135", "138", "187", "248"] {
            for texts in [["\(number)/264 C Tarkir", "Dragonfury", "DTK EN"],
                          ["\(number)/264 C Tarkir\n  Dragonfury", "DTK EN"]] {
                XCTAssertEqual(adapter.identify(texts.map { .init(text: $0) }),
                    .identified(ScanSubject(identifier: .magic(setCode: "PTKDF", collectorNumber: number, language: "en"))))
            }
        }
        for (label, rarity, number) in [("Bring-a-Friend", "U", "1"), ("Welcome Back", "P", "2")] {
            let texts = ["001/001 \(rarity) \(label)", "PRM ★ EN © 2020 Wizards"]
            XCTAssertEqual(adapter.identify(texts.map { .init(text: $0) }),
                .identified(ScanSubject(identifier: .magic(setCode: "PLG20", collectorNumber: number, language: "en"))))
        }
    }

    func testReviewedPromosRejectConflictingLanguageAcrossFooterWindows() {
        let adapter = MagicRecognitionAdapter(profile: .init(definitions: [.init(code: "DTK", printedSize: 264)]))
        let rejected = [
            ["135/264 C Tarkir Dragonfury", "DTK FR", "EN"],
            ["135/264 C Tarkir Dragonfury", "DTK EN", "DTK FR"],
            ["135/264 C Tarkir Dragonfury DTK EN", "artist", "DTK", "FR"],
            ["135/264 C Tarkir", "Dragonfury DTK EN", "DTK FR"],
            ["001/001 U Bring-a-Friend PRM EN © 2020", "PRM FR"],
            ["001/001 P Welcome Back PRM EN © 2020", "PRM", "FR"],
            ["001/001 U Bring-a-Friend", "PRM FR © 2020", "EN"]
        ]
        for texts in rejected {
            guard case let .rejected(rejection) = adapter.identify(texts.map { .init(text: $0) }) else {
                XCTFail("English evidence cannot override a conflicting promo footer: \(texts)")
                continue
            }
            XCTAssertTrue(rejection.blocksFallbackRecognition)
        }
    }

    func testModernMagicDiskCacheAvoidsAnotherRequestAndPreservesPriceAge() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MagicResolved-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root); MagicAdapterTestProtocol.recorder = nil }
        let recorder = MagicAdapterTestRecorder()
        recorder.setCardChanges(["id": "00000000-0000-4000-8000-000000000021",
            "finishes": ["nonfoil", "foil"], "prices": ["usd": "2.50", "usd_foil": "4.00"],
            "frame_effects": ["showcase"], "image_uris": ["small": "https://example.com/front.jpg"]])
        MagicAdapterTestProtocol.recorder = recorder
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagicAdapterTestProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let source = ScryfallService(breaker: TCGdexCircuitBreaker(), session: session)
        let identity = ScanIdentifier.magic(setCode: "TRK", collectorNumber: "21", language: "en")
        let cache = ResolvedMagicCardCache(root: root)
        let firstCatalog = CardCatalog(gameCatalogAdapters: try .init(adapters: [MagicCatalogAdapter(source: source, resolvedCache: cache)]))
        let first = try await firstCatalog.resolution(for: identity)
        await cache.waitForPersistence()

        // A different cache and catalog represent returning to scan in a later session.
        let nextCatalog = CardCatalog(gameCatalogAdapters: try .init(adapters: [MagicCatalogAdapter(
            source: source, resolvedCache: ResolvedMagicCardCache(root: root))]))
        let next = try await nextCatalog.resolution(for: identity)
        XCTAssertEqual(recorder.paths, ["/cards/trk/21/en"])
        XCTAssertEqual(next.path, .cacheHit)
        XCTAssertEqual(next.retrievedAt.timeIntervalSince1970, first.retrievedAt.timeIntervalSince1970, accuracy: 0.001)
        guard case let .magic(card) = next.card.legacyIdentity else { return XCTFail("Magic payload") }
        XCTAssertEqual(card.finishes, ["nonfoil", "foil"])
        XCTAssertEqual(card.frameEffects, ["showcase"])
        XCTAssertEqual(card.prices?.usdFoil, "4.00")
        XCTAssertEqual(card.thumbnailImageURL?.absoluteString, "https://example.com/front.jpg")

        let expiredTime = first.retrievedAt.addingTimeInterval(ResolvedMagicCardCache.maxAge + 1)
        let expired = MagicCatalogAdapter(source: source,
            resolvedCache: ResolvedMagicCardCache(root: root, now: { expiredTime }))
        _ = try await expired.lookup(identity)
        XCTAssertEqual(recorder.paths.count, 2, "An expired disk entry must earn fresh provider evidence")
    }

    func testModernMagicDiskCacheCannotBypassIdentityValidationOrHideMissingFinishes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MagicCacheValidation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root); MagicAdapterTestProtocol.recorder = nil }
        let recorder = MagicAdapterTestRecorder()
        recorder.setCardChanges(["id": "00000000-0000-4000-8000-000000000022"])
        MagicAdapterTestProtocol.recorder = recorder
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagicAdapterTestProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let source = ScryfallService(breaker: TCGdexCircuitBreaker(), session: session)
        let cache = ResolvedMagicCardCache(root: root)
        let key = ScryfallService.cardLookupURL(setCode: "TRK", collectorNumber: "22", language: "en")!.absoluteString
        let other = try await source.fetchCard(setCode: "TRK", collectorNumber: "23", language: "en")
        await cache.store(other, for: key, retrievedAt: .now)
        let adapter = MagicCatalogAdapter(source: source, resolvedCache: cache)
        _ = try await adapter.lookup(.magic(setCode: "TRK", collectorNumber: "22", language: "en"))
        XCTAssertEqual(recorder.paths, ["/cards/trk/23/en", "/cards/trk/22/en"], "A wrong-number cache entry cannot resolve")
        recorder.setCardChanges(["id": "00000000-0000-4000-8000-000000000024", "finishes": []])
        let incomplete = ScanIdentifier.magic(setCode: "TRK", collectorNumber: "24", language: "en")
        _ = try await adapter.lookup(incomplete)
        _ = try await adapter.lookup(incomplete)
        XCTAssertEqual(recorder.paths.suffix(2), ["/cards/trk/24/en", "/cards/trk/24/en"])
        await cache.waitForPersistence()
    }

    func testModernMagicSharedCatalogRechecksAnExpiredPrintingAfterAnOutage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MagicCatalogExpiry-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root); MagicAdapterTestProtocol.recorder = nil }
        let recorder = MagicAdapterTestRecorder()
        let id = "00000000-0000-4000-8000-000000000025"
        recorder.setCardChanges(["id": id, "finishes": ["nonfoil", "foil"]])
        MagicAdapterTestProtocol.recorder = recorder
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagicAdapterTestProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let cache = ResolvedMagicCardCache(root: root)
        let source = ScryfallService(breaker: TCGdexCircuitBreaker(cooldown: 0), session: session)
        let catalog = CardCatalog(gameCatalogAdapters: try .init(adapters: [MagicCatalogAdapter(source: source, resolvedCache: cache)]))
        let identifier = ScanIdentifier.magic(setCode: "TRK", collectorNumber: "25", language: "en")
        let initial = try await catalog.resolution(for: identifier)
        let warm = try await catalog.resolution(for: identifier)
        XCTAssertEqual(warm.path, .cacheHit)
        XCTAssertEqual(recorder.paths.count, 1)

        let oldDate = Date.now.addingTimeInterval(-ResolvedMagicCardCache.maxAge - 1)
        let key = try XCTUnwrap(ScryfallService.cardLookupURL(setCode: "TRK", collectorNumber: "25", language: "en")).absoluteString
        guard case let .magic(oldCard) = initial.card.legacyIdentity else { return XCTFail("Magic payload") }
        await cache.store(oldCard, for: key, retrievedAt: oldDate)
        recorder.setFailure(.notConnectedToInternet)
        let offline = try await catalog.resolution(for: identifier)
        XCTAssertEqual(offline.retrievedAt, oldDate)
        XCTAssertEqual(offline.path, .cacheHit)

        recorder.setFailure(nil)
        recorder.setCardChanges(["id": id, "finishes": ["foil"]])
        let recovered = try await catalog.resolution(for: identifier)
        XCTAssertEqual(recovered.card.variantEvidence.catalogVariants, [.foil])
        XCTAssertEqual(recorder.paths.count, 3)
        await cache.waitForPersistence()
    }

    func testExpiredModernMagicCacheWorksOfflineWithoutRefreshingPriceAgeOrHidingRejection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MagicOffline-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root); MagicAdapterTestProtocol.recorder = nil }
        let recorder = MagicAdapterTestRecorder()
        recorder.setCardChanges(["id": "00000000-0000-4000-8000-000000000025", "finishes": ["nonfoil", "foil"]])
        MagicAdapterTestProtocol.recorder = recorder
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagicAdapterTestProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let source = ScryfallService(breaker: TCGdexCircuitBreaker(), session: session)
        let cache = ResolvedMagicCardCache(root: root)
        let identity = ScanIdentifier.magic(setCode: "TRK", collectorNumber: "25", language: "en")
        guard case let .resolved(first) = try await MagicCatalogAdapter(source: source, resolvedCache: cache).lookup(identity)
        else { return XCTFail("Initial lookup") }
        await cache.waitForPersistence()
        let later = first.retrievedAt.addingTimeInterval(90 * 24 * 60 * 60)
        let reopened = ResolvedMagicCardCache(root: root, now: { later })
        let adapter = MagicCatalogAdapter(source: source, resolvedCache: reopened)
        recorder.setFailure(.notConnectedToInternet)
        guard case let .resolved(offline) = try await adapter.lookup(identity) else { return XCTFail("Cached offline lookup") }
        XCTAssertEqual(offline.path, .cacheHit)
        XCTAssertEqual(offline.retrievedAt.timeIntervalSince1970, first.retrievedAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(offline.card.providerID, first.card.providerID)
        do {
            _ = try await adapter.lookup(.magic(setCode: "TRK", collectorNumber: "26", language: "en"))
            XCTFail("An unseen offline card must not acquire another printing's identity")
        } catch {}
        recorder.setFailure(nil)
        recorder.setCardChanges(["collector_number": "999", "id": "00000000-0000-4000-8000-000000000025"])
        let reconnected = MagicCatalogAdapter(
            source: ScryfallService(breaker: TCGdexCircuitBreaker(), session: session), resolvedCache: reopened)
        do { _ = try await reconnected.lookup(identity); XCTFail("Provider identity rejection must not fall back to old data") }
        catch ScryfallError.identityMismatch {}
    }

    func testModernMagicRejectsFutureOversizedAndIncompletePrintingMetadata() async throws {
        let recorder = MagicAdapterTestRecorder()
        MagicAdapterTestProtocol.recorder = recorder
        defer { MagicAdapterTestProtocol.recorder = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagicAdapterTestProtocol.self]
        let adapter = MagicCatalogAdapter(source: ScryfallService(breaker: TCGdexCircuitBreaker(), session: URLSession(configuration: config)))
        let identity = ScanIdentifier.magic(setCode: "TRK", collectorNumber: "20", language: "en")
        let changes: [[String: Any]] = [["released_at": "2999-01-01"], ["released_at": "2014-07-17"],
            ["released_at": "invalid"], ["released_at": NSNull()], ["oversized": true], ["layout": NSNull()], ["layout": "token"]]
        for change in changes {
            recorder.setCardChanges(change)
            do { _ = try await adapter.lookup(identity); XCTFail("unsupported printing: \(change)") }
            catch ScryfallError.unsupportedPrinting {}
        }
        for layout in ["normal", "split", "transform", "modal_dfc", "adventure", "saga", "meld", "leveler"] {
            recorder.setCardChanges(["layout": layout, "frame": "1993", "oversized": false])
            guard case .resolved = try await adapter.lookup(identity) else { return XCTFail("Modern footer layout \(layout)") }
        }
    }

    func testAdapterPinsLegacyIdentityAndRejectsStaleOrForeignPayloads() throws {
        let adapter = MagicCatalogAdapter()
        let original = ScanIdentifier.magic(setCode: "TRK", collectorNumber: "0017", language: "en", contentKind: .token)
        let prepared = try adapter.prepareLookupIdentifier(original)
        XCTAssertEqual(prepared.fields, original.fields)
        XCTAssertEqual(prepared.displayIdentifier, original.displayIdentifier)
        XCTAssertEqual(prepared.suppressionIdentity, original.suppressionIdentity)
        XCTAssertEqual(prepared.catalogGeneration, adapter.generation)
        let stale = try ScanIdentifier(game: .magic, namespace: original.namespace, fields: original.fields,
            displayIdentifier: original.displayIdentifier, suppressionIdentity: original.suppressionIdentity,
            catalogGeneration: "other-generation")
        XCTAssertThrowsError(try adapter.prepareLookupIdentifier(stale))
        let malformed = try ScanIdentifier(game: .magic, namespace: "card", fields: [],
            displayIdentifier: "TRK 17", suppressionIdentity: "invalid")
        XCTAssertThrowsError(try adapter.prepareLookupIdentifier(malformed))
        XCTAssertThrowsError(try adapter.prepareLookupIdentifier(.pokemonHistorical(.init(
            number: .init(localID: "17", denominator: 100, scheme: .officialSet), titleCandidates: []))))
    }

    func testAdapterSignedChildRoutingCoalescesAndRejectsWrongLayoutWithoutFallback() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MagicAdapter-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root); MagicAdapterTestProtocol.recorder = nil }
        let recorder = MagicAdapterTestRecorder()
        MagicAdapterTestProtocol.recorder = recorder
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MagicAdapterTestProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let coordinator = MagicCatalogCoordinator(store: MagicCatalogReleaseStore(root: root), rolloutMode: .remoteAuthority)
        let adapter = MagicCatalogAdapter(source: ScryfallService(breaker: TCGdexCircuitBreaker(), session: session), coordinator: coordinator)
        let catalog = CardCatalog(gameCatalogAdapters: try .init(adapters: [adapter]))
        let token = ScanIdentifier.magic(setCode: "TRK", collectorNumber: "17", language: "en", contentKind: .token)
        async let first = catalog.resolution(for: token)
        async let second = catalog.resolution(for: token)
        let results = try await [first, second]
        XCTAssertEqual(results[0].card.providerID, results[1].card.providerID)
        XCTAssertEqual(results[0].retrievedAt, results[1].retrievedAt)
        let cached = try await catalog.resolution(for: token)
        XCTAssertEqual(cached.retrievedAt, results[0].retrievedAt)
        XCTAssertEqual(recorder.paths, ["/cards/ttrk/17/en"])
        let art = try await catalog.resolution(for: .magic(setCode: "MSH", collectorNumber: "18", language: "en", contentKind: .artCard))
        XCTAssertEqual(art.card.setCode.lowercased(), "amsh")
        recorder.setWrongLayout(true)
        let rejected = ScanIdentifier.magic(setCode: "TRK", collectorNumber: "19", language: "en", contentKind: .token)
        do { _ = try await catalog.resolution(for: rejected); XCTFail("Token must reject an ordinary layout") }
        catch ScryfallError.identityMismatch {}
        recorder.setWrongLayout(false)
        _ = try await catalog.resolution(for: rejected)
        let regular = try await catalog.resolution(for: .magic(setCode: "TRK", collectorNumber: "20", language: "en"))
        XCTAssertEqual(regular.card.setCode.lowercased(), "trk")
        do {
            _ = try await catalog.resolution(for: .magic(setCode: "ZZZ", collectorNumber: "1", language: "en", contentKind: .token))
            XCTFail("Missing signed child must not use a live directory or ordinary card")
        } catch ScryfallError.identityMismatch {}
        XCTAssertEqual(recorder.paths, ["/cards/ttrk/17/en", "/cards/amsh/18/en", "/cards/ttrk/19/en", "/cards/ttrk/19/en", "/cards/trk/20/en"])
    }

    // MARK: - The marker is identity

    /// `MSH 17` is Invisible Woman and `TMSH 17` is a Clue token. If the two
    /// identifiers compare equal, rolling confirmation will let frames of one
    /// confirm the other, and the session cache will serve whichever arrived
    /// first.
    func testTokenAndRegularWithTheSameNumberAreDifferentIdentifiers() {
        let regular = ScanIdentifier.magic(
            setCode: "MSH", collectorNumber: "17", language: "en", contentKind: .regular
        )
        let token = ScanIdentifier.magic(
            setCode: "MSH", collectorNumber: "17", language: "en", contentKind: .token
        )

        XCTAssertNotEqual(regular, token)
        XCTAssertNotEqual(regular.hashValue, token.hashValue)
        XCTAssertEqual(Set([regular, token]).count, 2)
    }

    /// The printed identity is shown to the user, so a wrong resolution is
    /// visible rather than plausible.
    func testDisplayIdentifierKeepsThePrintedMarker() {
        XCTAssertEqual(
            ScanIdentifier.magic(
                setCode: "MSH", collectorNumber: "17", language: "en", contentKind: .token
            ).displayIdentifier,
            "T 17 MSH EN"
        )
        XCTAssertEqual(
            ScanIdentifier.magic(
                setCode: "MSH", collectorNumber: "17", language: "en"
            ).displayIdentifier,
            "MSH 17 EN",
            "an ordinary card reads exactly as it did before"
        )
    }

    /// The default keeps every existing construction site meaning what it meant.
    func testMagicIdentifiersDefaultToRegular() {
        let identifier = ScanIdentifier.magic(
            setCode: "MSH", collectorNumber: "17", language: "en"
        )

        XCTAssertEqual(identifier.magicContentKind, .regular)
    }

    // MARK: - Marker recognition

    /// Magic prints a rarity letter in the same position as the token marker.
    /// Only `T` may be read as a content marker; the rest must keep being
    /// ignored, or ordinary cards start resolving as tokens.
    func testOnlyTIsAContentMarker() {
        XCTAssertEqual(MagicPrintedMarker.marker(for: "T")?.contentKind, .token)
        XCTAssertEqual(MagicPrintedMarker.marker(for: "t")?.contentKind, .token)

        for rarity in ["C", "U", "R", "M", "S", "L", "P"] {
            XCTAssertNil(
                MagicPrintedMarker.marker(for: rarity),
                "\(rarity) is a rarity letter, not a content marker"
            )
        }

        // Deliberately not enabled: the printed syntax for art cards has not
        // been confirmed from a physical card, and guessing would misread
        // ordinary footers.
        XCTAssertNil(MagicPrintedMarker.marker(for: "A"))
    }

    // MARK: - Layout validation

    /// Validation runs both ways. Without the reverse check, dropping the old
    /// blanket layout filter would let a token arrive through an ordinary
    /// lookup — the same bug pointing the other way.
    func testEachKindAcceptsOnlyItsOwnLayouts() {
        XCTAssertTrue(MagicContentKind.token.acceptedLayouts.contains("token"))
        XCTAssertTrue(MagicContentKind.token.acceptedLayouts.contains("double_faced_token"))
        XCTAssertFalse(MagicContentKind.token.acceptedLayouts.contains("normal"))
        XCTAssertFalse(MagicContentKind.token.acceptedLayouts.contains("art_series"))

        XCTAssertEqual(MagicContentKind.artCard.acceptedLayouts, ["art_series"])
        XCTAssertFalse(MagicContentKind.artCard.acceptedLayouts.contains("token"))
    }

    /// `art_series` is a card layout, not a set type. Art series sets are
    /// `memorabilia`, which is why the old exclusion list's `"art_series"` entry
    /// has never matched a single set.
    func testArtSeriesSetsAreMemorabiliaNotArtSeries() {
        XCTAssertEqual(MagicContentKind.artCard.childSetType, "memorabilia")
        XCTAssertEqual(MagicContentKind.token.childSetType, "token")
        XCTAssertNil(MagicContentKind.regular.childSetType)
    }

    // MARK: - Child-set resolution

    private func directory() -> [String: [MagicChildSet]] {
        [
            "MSH": [
                MagicChildSet(code: "TMSH", name: "Marvel Super Heroes Tokens",
                              parentCode: "MSH", setType: "token", contentKind: .token),
                MagicChildSet(code: "AMSH", name: "Marvel Super Heroes Art Series",
                              parentCode: "MSH", setType: "memorabilia", contentKind: .artCard)
            ],
            // A real multi-child case: the main token set plus a 3-card Asia
            // WPN promo set.
            "FIN": [
                MagicChildSet(code: "TFIN", name: "Final Fantasy Tokens",
                              parentCode: "FIN", setType: "token", contentKind: .token),
                MagicChildSet(code: "WFIN", name: "FIN Asia WPN Promo Tokens",
                              parentCode: "FIN", setType: "token", contentKind: .token)
            ],
            "ZZZ": [
                MagicChildSet(code: "WZZZ", name: "ZZZ Japanese Promo Tokens",
                              parentCode: "ZZZ", setType: "token", contentKind: .token),
                MagicChildSet(code: "SZZZ", name: "ZZZ Substitute Cards",
                              parentCode: "ZZZ", setType: "token", contentKind: .token)
            ]
        ]
    }

    func testUniqueChildSetResolves() {
        XCTAssertEqual(
            ScryfallService.childSet(for: .token, parentCode: "MSH", in: directory())?.code,
            "TMSH"
        )
        XCTAssertEqual(
            ScryfallService.childSet(for: .artCard, parentCode: "MSH", in: directory())?.code,
            "AMSH"
        )
    }

    /// Where a parent has several token children, the main set wins. The
    /// alternatives are regional promos and substitute cards — different
    /// products a booster-pack scan is not.
    func testMainTokenSetIsPreferredOverPromoSiblings() {
        XCTAssertEqual(
            ScryfallService.childSet(for: .token, parentCode: "FIN", in: directory())?.code,
            "TFIN"
        )
    }

    /// When no candidate is the main set, nothing is returned. Guessing between
    /// a Japanese promo and a substitute-card set would add the wrong object.
    func testAmbiguityWithNoMainSetRefusesToGuess() {
        XCTAssertNil(
            ScryfallService.childSet(for: .token, parentCode: "ZZZ", in: directory())
        )
    }

    /// The mapping comes from the directory, never from a naming rule. `"T" +
    /// parent` is wrong for 18 of 206 token sets, and every one of those is a
    /// substitute or promo set a prefix rule would return instead.
    func testUnknownParentResolvesToNothingRatherThanAGuessedCode() {
        XCTAssertNil(
            ScryfallService.childSet(for: .token, parentCode: "QQQ", in: directory())
        )
        XCTAssertNil(
            ScryfallService.childSet(for: .artCard, parentCode: "FIN", in: directory()),
            "FIN has no art-series child in this directory, so nothing is returned"
        )
    }

    // MARK: - Parser end to end

    private var profile: MagicScanProfile {
        MagicScanProfile(definitions: [
            .init(code: "MSH", printedSize: nil),
            .init(code: "ECL", printedSize: 269)
        ])
    }

    /// The bug, from the footer as the camera actually sees it. Two lines: the
    /// marker and number on one, the set code and language on the next.
    func testTokenFooterParsesAsAToken() {
        let identifier = profile.parse(["T 0017", "MSH • EN", "© 2026 WIZARDS"])

        XCTAssertEqual(identifier?.magicContentKind, .token)
        XCTAssertEqual(identifier?.displayIdentifier, "T 17 MSH EN")
    }

    /// The same footer on a single OCR line, which is how it often comes back.
    func testTokenFooterOnOneLineParsesAsAToken() {
        XCTAssertEqual(
            profile.parse(["T 0017 MSH • EN"])?.magicContentKind,
            .token
        )
    }

    /// The other half of the collision: an ordinary MSH 17 must keep resolving
    /// as an ordinary card, and must not become a token.
    func testOrdinaryFooterIsUnaffected() {
        let identifier = profile.parse(["MSH • 0017 • EN"])

        XCTAssertEqual(identifier?.magicContentKind, .regular)
        XCTAssertEqual(identifier?.displayIdentifier, "MSH 17 EN")
    }

    /// The rarity letter sits where the marker sits. It must stay ignored.
    func testRarityLetterIsStillNotAMarker() {
        let identifier = profile.parse(["R 0218", "ECL • EN"])

        XCTAssertEqual(identifier?.magicContentKind, .regular)
        XCTAssertEqual(identifier?.displayIdentifier, "ECL 218 EN")
    }

    /// The two readings of the same number must not confirm each other across
    /// frames, which is what `Hashable` identity on the enum guarantees.
    func testTokenAndOrdinaryReadingsDoNotConfirmEachOther() {
        var window = CandidateConfirmationWindow(matchesRequired: 2, windowSize: 4)
        let token = profile.parse(["T 0017", "MSH • EN"])
        let regular = profile.parse(["MSH • 0017 • EN"])
        XCTAssertNotNil(token)
        XCTAssertNotNil(regular)
        let tokenSubject = token.map { ScanSubject(identifier: $0) }
        let regularSubject = regular.map { ScanSubject(identifier: $0) }

        XCTAssertNil(window.observeSubject(tokenSubject))
        XCTAssertNil(window.observeSubject(regularSubject), "a card must not confirm a token")
        XCTAssertEqual(window.observeSubject(tokenSubject), tokenSubject, "two token frames do confirm")
    }

    // MARK: - Item kind stays a separate axis

    /// A graded token is both graded and a token. Collapsing the two axes would
    /// make one of them unrepresentable.
    func testContentKindIsIndependentOfOwnershipKind() {
        XCTAssertEqual(MagicContentKind.allCases.count, 3)
        XCTAssertEqual(CollectionItemKind.allCases.count, 3)
        // Different types entirely — this is a compile-time guarantee, asserted
        // here so the intent survives a future refactor.
        XCTAssertEqual(MagicContentKind.token.label, "Token")
        XCTAssertEqual(CollectionItemKind.gradedCard.label, "Graded Cards")
    }
}

private final class MagicAdapterTestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var captured: [String] = []
    private var wrongLayout = false
    private var cardChanges: [String: Any] = [:]
    private var failure: URLError.Code?
    private var searchCards: [Any]?
    var paths: [String] { lock.lock(); defer { lock.unlock() }; return captured }
    /// Answers `/cards/search` with one complete page of these cards.
    func setSearchCards(_ value: [Any]?) { lock.lock(); defer { lock.unlock() }; searchCards = value }
    func setWrongLayout(_ value: Bool) { lock.lock(); defer { lock.unlock() }; wrongLayout = value }
    func setCardChanges(_ value: [String: Any]) { lock.lock(); defer { lock.unlock() }; cardChanges = value }
    func setFailure(_ value: URLError.Code?) { lock.lock(); defer { lock.unlock() }; failure = value }
    func data(for request: URLRequest) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        let path = request.url!.path
        captured.append(path)
        if let failure { throw URLError(failure) }
        if path == "/cards/search", let searchCards {
            return try JSONSerialization.data(withJSONObject: ["object": "list", "has_more": false,
                "total_cards": searchCards.count, "data": searchCards] as [String: Any])
        }
        let parts = path.split(separator: "/")
        guard parts.count == 4, parts[0] == "cards" else { throw ScryfallError.identityMismatch }
        let code = String(parts[1]), number = String(parts[2])
        let layout = wrongLayout ? "normal" : (code == "ttrk" ? "token" : (code == "amsh" ? "art_series" : "normal"))
        let card: [String: Any] = ["id": "fixture-\(code)-\(number)", "name": "Fixture card",
            "set": code, "set_name": "Fixture set", "collector_number": number, "lang": "en",
            "digital": false, "layout": layout, "released_at": "2025-01-01", "finishes": ["nonfoil"]]
        return try JSONSerialization.data(withJSONObject: card.merging(cardChanges) { _, new in new })
    }
}

private final class MagicAdapterTestProtocol: URLProtocol {
    nonisolated(unsafe) static var recorder: MagicAdapterTestRecorder?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let recorder = Self.recorder else { throw ScryfallError.providerUnavailable }
            let data = try recorder.data(for: request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200,
                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
