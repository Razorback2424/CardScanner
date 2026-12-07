import CryptoKit
import Foundation
import OnePieceCatalogCore
import SwiftData
import XCTest
@testable import TradingCardScanner

/// A saved collection row is keyed by its printing ID. Any catalog change,
/// including a delivery-format migration, must keep every printing that a
/// collection could already hold resolvable, or that row is orphaned.
///
/// The baseline files list every holdable printing at the time they were
/// recorded. Additions are fine; a missing ID fails. To record a reviewed
/// baseline after an intended change, run this class with
/// `RECORD_COLLECTION_PRINTING_BASELINE=1` in the scheme's test environment,
/// and pair it with a `scripts/catalog_parity.py` approval.
@MainActor
final class CollectionPrintingBaselineTests: XCTestCase {
    private static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TestFixtures/CollectionPrintingBaseline", isDirectory: true)

    func testEveryYuGiOhPrintingACollectionCouldHoldStillResolves() throws {
        let catalog = YuGiOhCatalog.bundledHandle
        let adapter = YuGiOhCatalogAdapter(catalog: catalog)
        try check("yugioh", ids: catalog.printingByID.keys) { try adapter.resolution(forPrintingID: $0) }
    }

    func testEveryLorcanaPrintingACollectionCouldHoldStillResolves() throws {
        let registry = try LorcanaDiscoveryCatalog.bundledMarket.get().registry
        let physical = try XCTUnwrap(registry.physicalCatalog)
        let adapter = LorcanaCatalogAdapter(registry: registry)
        try check("lorcana", ids: physical.printingByID.keys) { try adapter.resolution(forPrintingID: $0) }
    }

    /// The generated v2 seed (Track C1) must hold every printing the plain seed holds.
    func testEveryLorcanaPrintingResolvesFromTheV2Seed() throws {
        let registry = try LorcanaCatalogV2Seed.load().catalog.registry
        let physical = try XCTUnwrap(registry.physicalCatalog)
        let adapter = LorcanaCatalogAdapter(registry: registry)
        try check("lorcana", ids: physical.printingByID.keys) { try adapter.resolution(forPrintingID: $0) }
    }

    func testEveryOnePiecePrintingACollectionCouldHoldStillResolves() throws {
        let configuration = try OnePieceCatalogBootstrapConfiguration.configured(bundle: .main)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "one-piece-catalog-release", withExtension: "json"))
        let envelope = try JSONDecoder().decode(OnePieceCatalogReleaseEnvelope.self, from: Data(contentsOf: url))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OnePieceBaseline-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try OnePieceCatalogReleaseStore(root: root, keys: configuration.keys, bundledEnvelope: envelope)
        let registry = try XCTUnwrap(store.bundledRegistry)
        let adapter = OnePieceCatalogAdapter(registry: registry)
        try check("one-piece", ids: registry.printingByID.keys) { try adapter.resolution(forPrintingID: $0) }
    }

    func testMagicV2PreservesPinnedPrintingIDsAndLiveCardBehavior() async throws {
        let fixture = try MagicFixture()
        let catalog = try fixture.catalog()
        XCTAssertTrue(Set(fixture.cards.map(\.id)).isSuperset(of: fixture.pinnedIDs))
        for live in fixture.cards {
            let lookup = try await catalog.card(id: live.id, inSet: live.setCode)
            let local = try XCTUnwrap(lookup, "Missing \(live.setCode)/\(live.collectorNumber): \(live.id)")
            XCTAssertEqual(local.id, live.id)
            XCTAssertEqual(local.oracleID, live.oracleID)
            XCTAssertEqual(local.setID, live.setID)
            XCTAssertEqual(local.name, live.name)
            XCTAssertEqual(local.setName, live.setName)
            XCTAssertEqual(local.setCode, live.setCode)
            XCTAssertEqual(local.catalogVariants, live.catalogVariants)
            XCTAssertEqual(local.magicTreatmentEvidence, live.magicTreatmentEvidence)
            XCTAssertEqual(local.magicTreatmentDisplayLabel, live.magicTreatmentDisplayLabel)
            XCTAssertEqual(local.tcgplayerID, live.tcgplayerID)
            XCTAssertEqual(local.tcgplayerEtchedID, live.tcgplayerEtchedID)
            XCTAssertEqual(local.displayImageURL, live.displayImageURL)
            XCTAssertEqual(local.imageURIs?.artCrop, live.imageURIs?.artCrop)
            XCTAssertEqual(local.imageURIs?.small, live.imageURIs?.small)
            XCTAssertEqual(local.cardFaces?.map { $0.name }, live.cardFaces?.map { $0.name })
            XCTAssertEqual(local.cardFaces?.map { $0.imageURIs?.normal }, live.cardFaces?.map { $0.imageURIs?.normal })
            XCTAssertEqual(local.cardFaces?.map { $0.imageURIs?.small }, live.cardFaces?.map { $0.imageURIs?.small })
            XCTAssertEqual(local.cardFaces?.map { $0.imageURIs?.artCrop }, live.cardFaces?.map { $0.imageURIs?.artCrop })
            XCTAssertNil(local.prices)
            XCTAssertNil(local.purchaseURIs)
            for variant in live.catalogVariants + [.normal] {
                XCTAssertEqual(TCGplayerLinkBuilder.productID(for: .magic(local), variant: variant),
                               TCGplayerLinkBuilder.productID(for: .magic(live), variant: variant))
            }
            let evidence = MagicHistoricalLiveEvidence(
                title: live.name, collectorNumber: nil, denominator: nil, titleBounds: .zero, numberBounds: nil,
                encounterID: UUID(), recognitionVersion: MagicHistoricalLiveEvidence.version
            )
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            XCTAssertEqual(MagicCatalogAdapter.validHistoricalCard(local, evidence: evidence, now: now),
                           MagicCatalogAdapter.validHistoricalCard(live, evidence: evidence, now: now))
        }
        let family = try MagicPrintingFamily.matching(.magic(setCode: "2X2", collectorNumber: "0106", language: "en"))
        let local = await catalog.printingFamily(setCode: "2X2", collectorNumber: "0106")
        XCTAssertNotNil(family)
        XCTAssertEqual(local?.members.map(\.id), family?.members.map(\.id))
        let oldCards = try await catalog.cards(named: "Black Lotus")
        XCTAssertTrue(oldCards.contains { $0.id == "b0faa7f2-b547-42c4-a810-839da50dadfe" })
        let art = await catalog.artwork(forSet: "2X2")
        XCTAssertFalse(art.isEmpty)
    }

    func testMagicSeedChecksSignatureAndInflatesShardsOnDemand() async throws {
        let fixture = try MagicFixture()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MagicV2-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Curve25519.Signing.PrivateKey()
        let keyID = "magic-production-fixture"
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture.manifest) as? [String: Any])
        payload["status"] = "approved"
        payload["reviewID"] = "fixture"
        payload["capturedAt"] = "2099-01-01T00:00:00Z"
        let raw = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let envelope = try JSONEncoder().encode(CatalogSignedEnvelope(
            keyID: keyID, payload: CatalogChannelWire.encodeURL(raw),
            signature: CatalogChannelWire.encodeURL(try key.signature(for: raw))
        ))
        let manifest = try CatalogChannelWire.verifyManifestEnvelope(
            envelope, expectedGame: "magic", keys: [keyID: key.publicKey], now: .distantFuture
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try envelope.write(to: directory.appendingPathComponent("manifest.json"))
        for entry in manifest.payload.shards {
            let url = directory.appendingPathComponent(entry.path + ".deflate")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let raw = try XCTUnwrap(fixture.shards[entry.id])
            try (raw as NSData).compressed(using: .zlib).write(to: url)
        }
        XCTAssertThrowsError(try MagicCatalogV2Seed.load(directory: directory, keys: [:]))
        let entry = try XCTUnwrap(manifest.payload.shards.first { $0.id == "set:lea" })
        let corruptible = directory.appendingPathComponent(entry.path + ".deflate")
        let compressed = try Data(contentsOf: corruptible)
        try (compressed + Data([0])).write(to: corruptible)
        let catalog = try MagicCatalogV2Seed.load(directory: directory, keys: [keyID: key.publicKey])
        XCTAssertEqual(catalog.manifest.manifestEnvelopeSHA256, CatalogChannelWire.sha256Hex(envelope))
        do {
            _ = try await catalog.cards(inSet: "lea")
            XCTFail("Trailing bytes must fail shard validation")
        } catch {
            XCTAssertEqual(error as? MagicCatalogV2.LoadError, .invalidSeed)
        }
        try compressed.write(to: corruptible)
        let cards = try await catalog.cards(inSet: "lea")
        XCTAssertTrue(cards.contains { $0.name == "Black Lotus" })
    }

    func testMagicCandidatePreservesExistingStoreRowsIncludingAbsentProviderID() async throws {
        let fixture = try MagicFixture()
        let legacyPrinting = try XCTUnwrap(fixture.cards.first { $0.setCode == "lea" && $0.name == "Black Lotus" })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MagicLegacyStore-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = CollectionStorageModelSchema.full
        let store = directory.appendingPathComponent("legacy.store")
        func container() throws -> ModelContainer {
            try ModelContainer(for: schema, configurations: [
                ModelConfiguration(schema: schema, url: store, cloudKitDatabase: .none)
            ])
        }
        let absentID = "00000000-0000-4000-8000-000000000789"
        let rows: [(CardGame, String, String, PhysicalVariant, [MagicTreatment])] = [
            (.magic, legacyPrinting.id, legacyPrinting.name, .normal, []),
            (.magic, absentID, "Legacy-only Magic printing", .foil, [.surgeFoil]),
            (.pokemon, "base1-4", "Pokémon legacy row", .normal, []),
            (.yuGiOh, "legacy-yugioh", "Yu-Gi-Oh! legacy row", .normal, []),
            (.lorcana, "legacy-lorcana", "Lorcana legacy row", .normal, []),
            (.onePiece, "legacy-one-piece", "One Piece legacy row", .normal, []),
        ]
        do {
            let legacy = try container()
            for (game, id, name, variant, treatments) in rows {
                legacy.mainContext.insert(CollectedCard(
                    collectionKey: "\(game.rawValue):\(id)#\(variant.id)", game: game, providerID: id,
                    name: name, setName: legacyPrinting.setName, setCode: legacyPrinting.setCode,
                    cardNumber: legacyPrinting.collectorNumber, rarity: nil, imageURL: "https://example.invalid/saved.jpg",
                    thumbnailURL: nil, variant: variant, variantResolution: .imported, quantity: 2,
                    magicTreatments: treatments
                ))
            }
            try legacy.mainContext.save()
        }
        let catalog = try fixture.catalog()
        let known = try await catalog.card(id: legacyPrinting.id, inSet: legacyPrinting.setCode)
        let absent = try await catalog.card(id: absentID, inSet: legacyPrinting.setCode)
        XCTAssertEqual(known?.id, legacyPrinting.id)
        XCTAssertNil(absent)
        let upgraded = try container()
        let saved = try upgraded.mainContext.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(saved.count, rows.count)
        for (game, id, name, variant, treatments) in rows {
            let row = try XCTUnwrap(saved.first { $0.providerID == id })
            XCTAssertEqual(row.collectionKey, "\(game.rawValue):\(id)#\(variant.id)")
            XCTAssertEqual(row.game, game.rawValue)
            XCTAssertEqual(row.name, name)
            XCTAssertEqual(row.variantID, variant.id)
            XCTAssertEqual(row.magicTreatmentIDsRaw, MagicTreatmentKeyCodec.storedIDs(from: treatments))
            XCTAssertEqual(row.imageURL, "https://example.invalid/saved.jpg")
            XCTAssertEqual(row.quantity, 2)
        }
    }

    private struct MagicFixture {
        let manifest: Data
        let shards: [String: Data]
        let cards: [ScryfallCard]
        let pinnedIDs: [String]

        init() throws {
            let url = try XCTUnwrap(Bundle(for: CollectionPrintingBaselineTests.self).url(
                forResource: "printing-baseline", withExtension: "json", subdirectory: "TradingCards/MagicDelivery"
            ))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            manifest = try JSONSerialization.data(withJSONObject: XCTUnwrap(json["manifest"]))
            shards = try XCTUnwrap(json["shards"] as? [String: String]).mapValues { Data($0.utf8) }
            cards = try JSONDecoder().decode([ScryfallCard].self,
                from: JSONSerialization.data(withJSONObject: XCTUnwrap(json["cards"])))
            pinnedIDs = try XCTUnwrap(json["pinnedIDs"] as? [String])
        }

        func catalog() throws -> MagicCatalogV2 {
            let manifest = try CatalogChannelWire.verifyUnsignedManifest(manifest, expectedGame: "magic")
            return try MagicCatalogV2(manifest: manifest) { [shards] entry in
                guard let data = shards[entry.id] else { throw MagicCatalogV2.LoadError.invalidShard(entry.id) }
                return data
            }
        }
    }

    /// Resolves through the same entry point stored-printing refresh and
    /// Browse/import use, so "holdable" means what the collection relies on.
    private func check(_ game: String, ids: some Collection<UUID>,
                       resolve: (UUID) throws -> CardCatalog.CatalogResolution) throws {
        let holdable = Set(ids.filter { (try? resolve($0)) != nil }.map { $0.uuidString.lowercased() })
        XCTAssertFalse(holdable.isEmpty, "\(game): no printing resolves")
        let file = Self.directory.appendingPathComponent("\(game).txt.zlib")
        if ProcessInfo.processInfo.environment["RECORD_COLLECTION_PRINTING_BASELINE"] == "1" {
            let text = Data((holdable.sorted().joined(separator: "\n") + "\n").utf8)
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try (text as NSData).compressed(using: .zlib).write(to: file, options: .atomic)
            return
        }
        let compressed = try Data(contentsOf: file)
        let text = try String(decoding: (compressed as NSData).decompressed(using: .zlib) as Data, as: UTF8.self)
        let baseline = Set(text.split(separator: "\n").map(String.init))
        XCTAssertFalse(baseline.isEmpty, "\(game): empty baseline")
        let orphaned = baseline.subtracting(holdable).sorted()
        XCTAssertTrue(orphaned.isEmpty, """
            \(game): \(orphaned.count) of \(baseline.count) previously holdable printings no longer resolve, \
            which would orphan saved collection rows. First: \(orphaned.prefix(10).joined(separator: ", "))
            """)
    }
}
