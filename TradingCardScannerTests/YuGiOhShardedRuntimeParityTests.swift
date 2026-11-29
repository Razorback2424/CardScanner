import CryptoKit
import Foundation
import SwiftData
import XCTest
@testable import TradingCardScanner

private final class ShardedV2MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, [String: String], [Data]))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler else { return }
        let (status, headers, chunks) = handler(request)
        guard status != 0 else { return }
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!,
            cacheStoragePolicy: .notAllowed
        )
        for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private actor ShardedV2MockServer {
    struct HostedRelease {
        let pointerBytes: Data
        let manifestBytes: Data
        let manifestPath: String
        let shardsByPath: [String: Data]
    }

    var current: HostedRelease?
    var etag: String?
    var pointerRequestCount = 0

    func publish(_ release: HostedRelease, etag: String) {
        current = release
        self.etag = etag
    }

    func handle(_ request: URLRequest) -> (Int, [String: String], [Data]) {
        guard let url = request.url, let release = current else { return (404, [:], []) }
        if url.path == "/yugioh/v2/current.json" {
            pointerRequestCount += 1
            if let etag, request.value(forHTTPHeaderField: "If-None-Match") == etag {
                return (304, ["ETag": etag], [])
            }
            let headers = etag.map { ["ETag": $0] } ?? [:]
            return (200, headers, [release.pointerBytes])
        }
        let path = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        if path == release.manifestPath {
            return (200, [:], [release.manifestBytes])
        }
        if let bytes = release.shardsByPath[path] {
            return (200, [:], [bytes])
        }
        return (404, [:], [])
    }
}

private enum ShardedV2TestFixture {
    static let endpoint = URL(string: "https://catalog.invalid/yugioh/v2/current.json")!

    static func keys() throws -> (privateKey: Curve25519.Signing.PrivateKey, publicKey: Curve25519.Signing.PublicKey) {
        let hex = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
        var bytes: [UInt8] = []
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            bytes.append(UInt8(hex[idx..<next], radix: 16)!)
            idx = next
        }
        let priv = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(bytes))
        return (priv, priv.publicKey)
    }

    /// Converts a v1 `YuGiOhCatalogSeed` JSON payload into signed v2 shards and manifest/pointer envelopes.
    static func shardV1Seed(
        _ v1Data: Data,
        revision: Int = 1,
        privateKey: Curve25519.Signing.PrivateKey,
        keyID: String = "yugioh-production-k1",
        status: CatalogChannelPublicationState = .approved,
        legacyV1AnchorSHA256: String? = nil,
        parentRevision: Int? = nil,
        parentManifestSHA256: String? = nil
    ) throws -> (
        manifest: VerifiedCatalogManifest,
        shardsByID: [String: Data],
        hosted: ShardedV2MockServer.HostedRelease
    ) {
        let rootObj = try XCTUnwrap(JSONSerialization.jsonObject(with: v1Data) as? [String: Any])
        let generation = try XCTUnwrap(rootObj["generation"] as? String)
        let capturedAt = try XCTUnwrap(rootObj["capturedAt"] as? String)
        let policyVersion = (rootObj["policyVersion"] as? String) ?? "yugioh-provider-membership-v1-2026-10-21"
        let sets = try XCTUnwrap(rootObj["sets"] as? [[String: Any]])
        let cards = try XCTUnwrap(rootObj["cards"] as? [[String: Any]])
        let printings = try XCTUnwrap(rootObj["printings"] as? [[String: Any]])
        let refPrintings = (rootObj["referencePrintings"] as? [[String: Any]]) ?? []
        let incompleteCodes = try XCTUnwrap(rootObj["incompleteCodes"] as? [String])
        let autoEligibleCodes = try XCTUnwrap(rootObj["autoEligibleCodes"] as? [String])

        var cardUUIDsByIndex: [String] = []
        cardUUIDsByIndex.reserveCapacity(cards.count)
        for card in cards {
            cardUUIDsByIndex.append(try XCTUnwrap(card["id"] as? String).lowercased())
        }

        var setsByG: [Int: [String: Any]] = [:]
        for set in sets {
            setsByG[try XCTUnwrap(set["g"] as? Int)] = set
        }

        var normalByG: [Int: [[String: Any]]] = [:]
        for row in printings {
            var copy = row
            let k = try XCTUnwrap(copy.removeValue(forKey: "k") as? Int)
            copy["cid"] = cardUUIDsByIndex[k]
            let g = try XCTUnwrap(copy["g"] as? Int)
            normalByG[g, default: []].append(copy)
        }
        var refByG: [Int: [[String: Any]]] = [:]
        for row in refPrintings {
            var copy = row
            let k = try XCTUnwrap(copy.removeValue(forKey: "k") as? Int)
            copy["cid"] = cardUUIDsByIndex[k]
            let g = try XCTUnwrap(copy["g"] as? Int)
            refByG[g, default: []].append(copy)
        }

        let metaDoc: [String: Any] = [
            "schemaVersion": 2,
            "policyVersion": policyVersion,
            "sets": sets,
            "incompleteCodes": incompleteCodes,
            "autoEligibleCodes": autoEligibleCodes,
        ]
        let cardsDoc: [String: Any] = [
            "schemaVersion": 2,
            "cards": cards,
        ]

        var shardEntries: [CatalogShardEntry] = []
        var shardsByID: [String: Data] = [:]
        var shardsByPath: [String: Data] = [:]

        func appendShard(id: String, kind: CatalogShardKind, partition: String?, obj: [String: Any]) throws {
            let bytes = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
            let sha = CatalogChannelWire.sha256Hex(bytes)
            let path = "yugioh/v2/shards/\(sha).json"
            shardEntries.append(CatalogShardEntry(
                id: id,
                kind: kind,
                path: path,
                sha256: sha,
                bytes: bytes.count,
                partitionKey: partition
            ))
            shardsByID[id] = bytes
            shardsByPath[path] = bytes
        }

        try appendShard(id: "meta", kind: .metadata, partition: nil, obj: metaDoc)
        try appendShard(id: "cards", kind: .cards, partition: nil, obj: cardsDoc)

        for gid in setsByG.keys.sorted() {
            let norm = normalByG[gid] ?? []
            let refs = refByG[gid] ?? []
            if norm.isEmpty && refs.isEmpty { continue }
            let refSlug = setsByG[gid]?["ref"] as? String
            let shardID = refSlug.map { "ref:\($0)" } ?? "set:\(gid)"
            var doc: [String: Any] = [
                "schemaVersion": 2,
                "g": gid,
                "printings": norm,
            ]
            if let refSlug { doc["ref"] = refSlug }
            if !refs.isEmpty { doc["referencePrintings"] = refs }
            try appendShard(id: shardID, kind: .set, partition: String(gid), obj: doc)
        }

        shardEntries.sort { ($0.kind.sortOrder, $0.id) < ($1.kind.sortOrder, $1.id) }
        let manifestPayload = CatalogManifestPayload(
            schemaVersion: 2,
            game: "yugioh",
            revision: revision,
            status: status.rawValue,
            generation: generation,
            policyVersion: policyVersion,
            capturedAt: capturedAt,
            totalShardBytes: shardEntries.reduce(0) { $0 + $1.bytes },
            summary: [
                "setCount": .int(sets.count),
                "cardCount": .int(cards.count),
                "printingCount": .int(printings.count),
                "referencePrintingCount": .int(refPrintings.count),
            ],
            shards: shardEntries,
            reviewID: "review-\(revision)",
            parentRevision: parentRevision,
            parentManifestSHA256: parentManifestSHA256,
            legacyV1AnchorSHA256: legacyV1AnchorSHA256
        )
        let manifestBytes = try CatalogChannelWire.signEnvelope(
            payload: try CatalogChannelWire.canonicalJSONData(manifestPayload),
            keyID: keyID,
            privateKey: privateKey
        )
        let manifestSHA = CatalogChannelWire.sha256Hex(manifestBytes)
        let manifestPath = "yugioh/v2/manifests/\(manifestSHA).json"
        let pointerPayload = CatalogPointerPayload(
            schemaVersion: 2,
            game: "yugioh",
            revision: revision,
            status: status.rawValue,
            generation: generation,
            policyVersion: policyVersion,
            publishedAt: capturedAt,
            manifestPath: manifestPath,
            manifestSHA256: manifestSHA,
            manifestBytes: manifestBytes.count,
            parentRevision: parentRevision,
            parentManifestSHA256: parentManifestSHA256,
            reviewID: "review-\(revision)"
        )
        let pointerBytes = try CatalogChannelWire.signEnvelope(
            payload: try CatalogChannelWire.canonicalJSONData(pointerPayload),
            keyID: keyID,
            privateKey: privateKey
        )
        let verifiedManifest = try CatalogChannelWire.verifyManifestEnvelope(
            manifestBytes,
            pointer: pointerPayload,
            expectedGame: "yugioh",
            keys: [keyID: privateKey.publicKey],
            expectedState: status,
            requireProductionKey: false,
            limits: CatalogV2Limits(
                maximumPointerBytes: 64 * 1024,
                maximumManifestBytes: 4 * 1024 * 1024,
                maximumShardBytes: 32 * 1024 * 1024,
                maximumShardCount: 4096,
                maximumTotalCatalogBytes: 128 * 1024 * 1024
            ),
            now: .now
        )
        return (
            verifiedManifest,
            shardsByID,
            ShardedV2MockServer.HostedRelease(
                pointerBytes: pointerBytes,
                manifestBytes: manifestBytes,
                manifestPath: manifestPath,
                shardsByPath: shardsByPath
            )
        )
    }
}

final class YuGiOhShardedRuntimeParityTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("YGOShardedParity-\(UUID())")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        ShardedV2MockURLProtocol.handler = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func testBundledSeedShardedRuntimeMatchesMonolithicV1AcrossAdaptersAndQuotes() async throws {
        let v1Bytes = try YuGiOhFixture.publisherSeedBytes()
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        XCTAssertNil(Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "YuGiOhCatalogSeed"))
        XCTAssertEqual(
            try YuGiOhBundledLaunch.verifiedSeedManifest().payload.legacyV1AnchorSHA256,
            CatalogChannelWire.sha256Hex(v1Bytes)
        )
        let v2Catalog = try YuGiOhCatalog.bundled.get()

        XCTAssertEqual(v2Catalog.generation, v1Catalog.generation)
        XCTAssertEqual(v2Catalog.capturedAt, v1Catalog.capturedAt)
        XCTAssertEqual(v2Catalog.setsByGroupID, v1Catalog.setsByGroupID)
        XCTAssertEqual(v2Catalog.incompleteCodes, v1Catalog.incompleteCodes)
        XCTAssertEqual(v2Catalog.autoEligibleCodes, v1Catalog.autoEligibleCodes)
        XCTAssertEqual(v2Catalog.printingByID, v1Catalog.printingByID)
        // Image URLs are derived on access from the one retained image string;
        // they must equal the publisher seed's raw strings for every printing.
        var rawImages: [String] = []
        func collect(_ value: Any) {
            if let object = value as? [String: Any] {
                if object["c"] is String, let image = object["img"] as? String { rawImages.append(image) }
                object.values.forEach(collect)
            } else if let array = value as? [Any] { array.forEach(collect) }
        }
        collect(try JSONSerialization.jsonObject(with: v1Bytes))
        let thumbnails = v2Catalog.printingByID.values.compactMap { $0.thumbnailURL?.absoluteString }
        XCTAssertEqual(thumbnails.count, rawImages.count)
        XCTAssertEqual(Set(thumbnails), Set(rawImages))
        for printing in v2Catalog.printingByID.values {
            XCTAssertEqual(printing.imageURL?.absoluteString,
                           printing.thumbnailURL?.absoluteString.replacingOccurrences(of: "_200w", with: "_in_1000x1000"))
        }
        // A Printing is an immutable shared handle, not a second inline
        // copy of all its fields in the printed-code index.
        XCTAssertEqual(MemoryLayout<YuGiOhCatalog.Printing>.stride,
                       MemoryLayout<UnsafeRawPointer>.stride)
        let sampleID = try XCTUnwrap(v1Catalog.printingByID.keys.first)
        let v1Printing = try XCTUnwrap(v1Catalog.printingByID[sampleID])
        let v2Printing = try XCTUnwrap(v2Catalog.printingByID[sampleID])
        XCTAssertEqual(Set([v1Printing, v2Printing]).count, 1,
                       "Separately decoded equal printings must hash by value")
        XCTAssertEqual(v2Catalog.printingsByCode.keys, v1Catalog.printingsByCode.keys)
        for (code, v1Family) in v1Catalog.printingsByCode {
            XCTAssertEqual(v2Catalog.printingsByCode[code], v1Family, "Code order mismatch for \(code)")
        }

        // Price authority identity parity across all 47k+ printings.
        XCTAssertEqual(
            YuGiOhPriceAdapter.priceAuthority(v2Catalog).identityByPriceKey,
            YuGiOhPriceAdapter.priceAuthority(v1Catalog).identityByPriceKey
        )

        // Recognition + Lookup adapter parity across representative card codes.
        let v1Recognizer = YuGiOhRecognitionAdapter(catalog: v1Catalog)
        let v2Recognizer = YuGiOhRecognitionAdapter(catalog: v2Catalog)
        let v1Adapter = YuGiOhCatalogAdapter(catalog: v1Catalog)
        let v2Adapter = YuGiOhCatalogAdapter(catalog: v2Catalog)
        for sampleCode in ["LOB-001", "MP24-EN372", "RA02-EN001", "IOC-SE1", "MRL-E104"] {
            let line = [RecognizedLine(text: sampleCode)]
            let r1 = v1Recognizer.identify(line)
            let r2 = v2Recognizer.identify(line)
            XCTAssertEqual(r2, r1)
            if case let .identified(subject1) = r1, case let .identified(subject2) = r2 {
                let l1 = try await v1Adapter.lookup(subject1.identifier)
                let l2 = try await v2Adapter.lookup(subject2.identifier)
                switch (l1, l2) {
                case let (.resolved(a), .resolved(b)):
                    XCTAssertEqual(a.card.id, b.card.id)
                    XCTAssertEqual(a.card.providerID, b.card.providerID)
                    XCTAssertEqual(a.card.canonicalCardID, b.card.canonicalCardID)
                    XCTAssertEqual(a.card.name, b.card.name)
                    XCTAssertEqual(a.card.marketProductIDsByVariant, b.card.marketProductIDsByVariant)
                    XCTAssertEqual(a.card.variantEvidence, b.card.variantEvidence)
                    XCTAssertEqual(a.isPersistable, b.isPersistable)
                    XCTAssertEqual(a.path, b.path)
                case let (.needsPrintingChoice(ca, candsA), .needsPrintingChoice(cb, candsB)):
                    XCTAssertEqual(ca, cb)
                    XCTAssertEqual(candsA, candsB)
                case let (.catalogIncomplete(ca), .catalogIncomplete(cb)):
                    XCTAssertEqual(ca, cb)
                default:
                    XCTFail("Lookup outcome mismatch for \(sampleCode)")
                }
            }
        }

        // Browse adapter parity.
        let v1Browse = YuGiOhBrowseAdapter(catalog: v1Catalog)
        let v2Browse = YuGiOhBrowseAdapter(catalog: v2Catalog)
        let v1Sets = try await v1Browse.sets()
        let v2Sets = try await v2Browse.sets()
        XCTAssertEqual(v2Sets, v1Sets)
        if let firstSet = v1Sets.first {
            let c1 = try await v1Browse.completeLocalCards(in: firstSet)
            let c2 = try await v2Browse.completeLocalCards(in: firstSet)
            XCTAssertEqual(c2, c1)
        }
    }

    func testShardedValidatorRejectsMissingShardsDuplicateIDsDanglingCardsAndMovedPrintingSet() throws {
        var obj = YuGiOhFixture.providerSupportedObject()
        obj["capturedAt"] = "2026-10-20T21:00:00Z"
        let sets = try XCTUnwrap(obj["sets"] as? [[String: Any]])
        var secondSet = sets[0]
        secondSet["g"] = 999999
        secondSet["a"] = "ALT"
        secondSet["n"] = "Second Set"
        obj["sets"] = sets + [secondSet]

        let printings = try XCTUnwrap(obj["printings"] as? [[String: Any]])
        var secondPrinting = printings[0]
        let movedPrintingID = UUID().uuidString.lowercased()
        secondPrinting["id"] = movedPrintingID
        secondPrinting["c"] = "ALT-EN001"
        secondPrinting["g"] = 999999
        secondPrinting["p"] = 7777777
        obj["printings"] = printings + [secondPrinting]
        let v1Bytes = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])

        let (priv, pub) = try ShardedV2TestFixture.keys()
        let valid = try ShardedV2TestFixture.shardV1Seed(v1Bytes, privateKey: priv)

        // Missing cards shard throws.
        XCTAssertThrowsError(try YuGiOhCatalog(shardedManifest: valid.manifest) { entry in
            if entry.id == "cards" { throw YuGiOhCatalog.LoadError.missingResource }
            return valid.shardsByID[entry.id]!
        })

        // Dangling card UUID inside set shard throws.
        var tamperedSet = try XCTUnwrap(JSONSerialization.jsonObject(with: valid.shardsByID["set:999999"]!) as? [String: Any])
        var rows = try XCTUnwrap(tamperedSet["printings"] as? [[String: Any]])
        rows[0]["cid"] = UUID().uuidString.lowercased()
        tamperedSet["printings"] = rows
        let tamperedSetBytes = try JSONSerialization.data(withJSONObject: tamperedSet, options: [.sortedKeys])
        XCTAssertThrowsError(try YuGiOhCatalog(shardedManifest: valid.manifest) { entry in
            entry.id == "set:999999" ? tamperedSetBytes : valid.shardsByID[entry.id]!
        })

        // Duplicate productID across two set shards throws.
        var dupProductSet = try XCTUnwrap(JSONSerialization.jsonObject(with: valid.shardsByID["set:999999"]!) as? [String: Any])
        var dupRows = try XCTUnwrap(dupProductSet["printings"] as? [[String: Any]])
        dupRows[0]["p"] = printings[0]["p"]
        dupProductSet["printings"] = dupRows
        let dupProductBytes = try JSONSerialization.data(withJSONObject: dupProductSet, options: [.sortedKeys])
        XCTAssertThrowsError(try YuGiOhCatalog(shardedManifest: valid.manifest) { entry in
            entry.id == "set:999999" ? dupProductBytes : valid.shardsByID[entry.id]!
        })

        // Duplicate printing UUID across two set shards throws.
        var dupUUIDSet = try XCTUnwrap(JSONSerialization.jsonObject(with: valid.shardsByID["set:999999"]!) as? [String: Any])
        var dupUUIDRows = try XCTUnwrap(dupUUIDSet["printings"] as? [[String: Any]])
        dupUUIDRows[0]["id"] = printings[0]["id"]
        dupUUIDSet["printings"] = dupUUIDRows
        let dupUUIDBytes = try JSONSerialization.data(withJSONObject: dupUUIDSet, options: [.sortedKeys])
        XCTAssertThrowsError(try YuGiOhCatalog(shardedManifest: valid.manifest) { entry in
            entry.id == "set:999999" ? dupUUIDBytes : valid.shardsByID[entry.id]!
        })

        // Negative summary mismatch test.
        var badSummary = valid.manifest.payload.summary
        badSummary["printingCount"] = .int(999)
        let basePayload = valid.manifest.payload
        let badSummaryPayload = CatalogManifestPayload(
            schemaVersion: basePayload.schemaVersion,
            game: basePayload.game,
            revision: basePayload.revision,
            status: basePayload.status,
            generation: basePayload.generation,
            policyVersion: basePayload.policyVersion,
            capturedAt: basePayload.capturedAt,
            totalShardBytes: basePayload.totalShardBytes,
            summary: badSummary,
            shards: basePayload.shards,
            reviewID: basePayload.reviewID,
            parentRevision: basePayload.parentRevision,
            parentManifestSHA256: basePayload.parentManifestSHA256,
            checkpointBaseSHA256: basePayload.checkpointBaseSHA256,
            legacyV1AnchorSHA256: basePayload.legacyV1AnchorSHA256,
            ancestors: basePayload.ancestors
        )
        let badManifestBytes = try CatalogChannelWire.signEnvelope(
            payload: try CatalogChannelWire.canonicalJSONData(badSummaryPayload),
            keyID: "yugioh-production-k1",
            privateKey: priv
        )
        let badManifestSHA = CatalogChannelWire.sha256Hex(badManifestBytes)
        let badPointer = CatalogPointerPayload(
            schemaVersion: 2,
            game: "yugioh",
            revision: 1,
            status: CatalogChannelPublicationState.approved.rawValue,
            generation: badSummaryPayload.generation,
            policyVersion: badSummaryPayload.policyVersion,
            publishedAt: badSummaryPayload.capturedAt,
            manifestPath: "yugioh/v2/manifests/\(badManifestSHA).json",
            manifestSHA256: badManifestSHA,
            manifestBytes: badManifestBytes.count,
            reviewID: "review-1"
        )
        let verifiedBad = try CatalogChannelWire.verifyManifestEnvelope(
            badManifestBytes,
            pointer: badPointer,
            expectedGame: "yugioh",
            keys: ["yugioh-production-k1": pub],
            expectedState: .approved,
            requireProductionKey: false,
            now: .now
        )
        XCTAssertThrowsError(try YuGiOhCatalog(shardedManifest: verifiedBad) { entry in
            valid.shardsByID[entry.id]!
        })

        // Negative test: preservesIdentity(of:) & validateTransition reject moving a printing between real sets.
        let baseCatalog = try YuGiOhCatalog(data: v1Bytes)
        var movedObj = obj
        movedObj["capturedAt"] = "2026-10-21T21:00:00Z"
        movedObj["generation"] = "yugioh-en-moved-set"
        var movedPrintings = try XCTUnwrap(movedObj["printings"] as? [[String: Any]])
        movedPrintings[1]["g"] = (sets[0]["g"] as! Int) // Moved from 999999 to sets[0]!
        movedObj["printings"] = movedPrintings
        let movedCatalog = try YuGiOhCatalog(data: try JSONSerialization.data(withJSONObject: movedObj, options: [.sortedKeys]))
        let oldPrinting = try XCTUnwrap(baseCatalog.printingByID[UUID(uuidString: movedPrintingID)!])
        let newPrinting = try XCTUnwrap(movedCatalog.printingByID[UUID(uuidString: movedPrintingID)!])
        XCTAssertFalse(newPrinting.preservesIdentity(of: oldPrinting))
        XCTAssertThrowsError(try YuGiOhCatalog.validateTransition(from: baseCatalog, to: movedCatalog, reviewedSameSnapshot: false))
    }

    @MainActor
    func testPersistentSwiftDataV1ToV2UpgradePreservesOwnedCardsAndPrices() async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1AnchorSHA = CatalogChannelWire.sha256Hex(v1Bytes)

        let storeURL = root.appendingPathComponent("collection.sqlite")
        let modelConfig = ModelConfiguration(schema: CollectionStorageModelSchema.full, url: storeURL)
        let ownedPrinting = try XCTUnwrap(v1Catalog.printingByID.values.first)

        // Phase A: Persist v1 ownership + tcgCSV managed price + manual user price, then tear down container.
        do {
            let v1Container = try ModelContainer(for: CollectionStorageModelSchema.full, configurations: [modelConfig])
            let v1Runtimes = try await CardGameRuntimeContainer(runtimes: [v1Catalog.runtime]).bound(to: v1Container)
            CollectionStore.configureGames(v1Runtimes.registry, for: v1Container)

            let card = try YuGiOhCatalogAdapter(catalog: v1Catalog).resolution(forPrintingID: ownedPrinting.id).card
            let store = CollectionStore(context: v1Container.mainContext)
            _ = try store.add(card, resolved: .init(variant: .yugiohFirstEdition, resolution: .userConfirmed))

            let priceStore = PriceStore(context: v1Container.mainContext)
            XCTAssertTrue(priceStore.store(
                .price(NormalizedPrice(
                    unitMarketPriceUSD: 14.50,
                    currencyCode: "USD",
                    source: .tcgCSV,
                    sourceVariantID: "tcgplayer:\(ownedPrinting.productID ?? 1):1st Edition",
                    sourceUpdatedAt: v1Catalog.capturedAt,
                    fetchedAt: v1Catalog.capturedAt,
                    catalogIdentity: YuGiOhPriceAdapter.mappingIdentity(ownedPrinting, .first)
                )),
                game: .yuGiOh,
                printingID: ownedPrinting.idString,
                variantID: YuGiOhEdition.first.rawValue,
                at: v1Catalog.capturedAt
            ))
            XCTAssertTrue(priceStore.store(
                .price(NormalizedPrice(
                    unitMarketPriceUSD: 19.99,
                    currencyCode: "USD",
                    source: .importedCSV,
                    sourceVariantID: "user-csv-import",
                    sourceUpdatedAt: v1Catalog.capturedAt,
                    fetchedAt: v1Catalog.capturedAt,
                    catalogIdentity: nil
                )),
                game: .yuGiOh,
                printingID: ownedPrinting.idString,
                variantID: YuGiOhEdition.unlimited.rawValue,
                at: v1Catalog.capturedAt
            ))
            XCTAssertTrue(priceStore.save())
        }

        // Phase B: Prepare signed v2 release adding a new set/card while preserving all v1 printings.
        var v2Obj = v1Obj
        v2Obj["capturedAt"] = "2026-10-22T21:00:00Z"
        v2Obj["generation"] = "yugioh-en-v2-upgraded"
        var sets = try XCTUnwrap(v2Obj["sets"] as? [[String: Any]])
        var extraSet = sets[0]
        extraSet["g"] = 888888
        extraSet["n"] = "Added V2 Expansion"
        extraSet["a"] = "ADV2"
        sets.append(extraSet)
        v2Obj["sets"] = sets
        var printings = try XCTUnwrap(v2Obj["printings"] as? [[String: Any]])
        var extraPrinting = printings[0]
        extraPrinting["id"] = UUID().uuidString.lowercased()
        extraPrinting["c"] = "ADV2-EN001"
        extraPrinting["g"] = 888888
        extraPrinting["p"] = 8888881
        printings.append(extraPrinting)
        v2Obj["printings"] = printings
        let v2SourceBytes = try JSONSerialization.data(withJSONObject: v2Obj, options: [.sortedKeys])

        let (priv, pub) = try ShardedV2TestFixture.keys()
        let v2Sharded = try ShardedV2TestFixture.shardV1Seed(
            v2SourceBytes,
            revision: 2,
            privateKey: priv,
            legacyV1AnchorSHA256: v1AnchorSHA
        )
        let server = ShardedV2MockServer()
        await server.publish(v2Sharded.hosted, etag: "\"v2-rev-2\"")
        ShardedV2MockURLProtocol.handler = { request in
            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var response: (Int, [String: String], [Data]) = (500, [:], [])
            Task {
                response = await server.handle(request)
                sem.signal()
            }
            sem.wait()
            return response
        }

        let sessionCfg = URLSessionConfiguration.ephemeral
        sessionCfg.protocolClasses = [ShardedV2MockURLProtocol.self]

        let coordinator = YuGiOhCatalogV2Coordinator(
            rootURL: root.appendingPathComponent("v2-channel"),
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1AnchorSHA,
            configuration: sessionCfg,
            shardStore: CatalogShardStore(
                rootURL: root.appendingPathComponent("v2-shards"),
                safetyMarginBytes: 1_024,
                freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
            )
        )

        // Phase C: Reopen SwiftData store, bind runtime container, and upgrade from v1 -> sharded v2.
        do {
            let reopened = try ModelContainer(for: CollectionStorageModelSchema.full, configurations: [modelConfig])
            let v2Runtime = YuGiOhGameRuntime(
                catalog: v1Catalog,
                activationSourceOverride: coordinator,
                catalogProvider: { await coordinator.catalog() }
            ).runtime
            _ = try await CardGameRuntimeContainer(runtimes: [v2Runtime]).bound(to: reopened)

            let result = await coordinator.refresh(force: true)
            XCTAssertEqual(result, .activated(revision: 2, previousRevision: nil))
            let hasPending = await coordinator.hasPendingActivation()
            XCTAssertFalse(hasPending)
            let activeCatalog = await coordinator.catalog()
            XCTAssertEqual(activeCatalog.generation, "yugioh-en-v2-upgraded")
            XCTAssertNotNil(activeCatalog.printingByID[ownedPrinting.id])

            // 0 lost rows, 0 orphaned IDs, 0 unintended price withdrawals.
            let cards = try reopened.mainContext.fetch(FetchDescriptor<CollectedCard>())
            XCTAssertEqual(cards.count, 1)
            XCTAssertEqual(cards.first?.providerID, ownedPrinting.idString)
            _ = try YuGiOhCatalogAdapter(catalog: activeCatalog).resolution(forPrintingID: ownedPrinting.id)

            let priceStore = PriceStore(context: reopened.mainContext)
            let tcgKey = PriceRecord.key(game: .yuGiOh, printingID: ownedPrinting.idString, variantID: YuGiOhEdition.first.rawValue)
            let manualKey = PriceRecord.key(game: .yuGiOh, printingID: ownedPrinting.idString, variantID: YuGiOhEdition.unlimited.rawValue)
            XCTAssertEqual(try XCTUnwrap(priceStore.record(forKey: tcgKey)).isInvalidated, false)
            XCTAssertEqual(try XCTUnwrap(priceStore.record(forKey: manualKey)).isInvalidated, false)
        }
    }

    @MainActor
    func testYuGiOhCatalogV2BootstrapIsDisabledByDefaultAndForegroundHookIsSafe() async {
        XCTAssertFalse(YuGiOhCatalogV2Bootstrap.isEnabled())
        let container = try? CardGameRuntimeContainer(runtimes: [])
        await container?.refreshCatalogsOnForeground()
    }

    @MainActor
    func testPriceAdapterHonorsCatalogProviderAcrossOrdinaryAndStoredRefreshesAfterV2Update() async throws {
        struct RecordingPriceSource: YuGiOhMarketPriceSource {
            final class Box: @unchecked Sendable {
                var calls: [(stored: Bool, generation: String, printingID: UUID)] = []
            }
            let box = Box()
            let capturedAt: Date

            func quote(printing: YuGiOhCatalog.Printing, edition: YuGiOhEdition, generation: String,
                       minimumFetchedAt: Date?, allowsHistoricalFallback: Bool) async throws -> PriceLookup {
                box.calls.append((false, generation, printing.id))
                return .price(NormalizedPrice(
                    unitMarketPriceUSD: 12.34,
                    currencyCode: "USD",
                    source: .tcgCSV,
                    sourceVariantID: "tcgplayer:\(printing.productID ?? 1):1st Edition",
                    sourceUpdatedAt: capturedAt,
                    fetchedAt: capturedAt,
                    catalogIdentity: YuGiOhPriceAdapter.mappingIdentity(printing, edition)
                ))
            }

            func quoteForStoredPrinting(printing: YuGiOhCatalog.Printing, edition: YuGiOhEdition, generation: String,
                                        minimumFetchedAt: Date?) async throws -> PriceLookup {
                box.calls.append((true, generation, printing.id))
                return .price(NormalizedPrice(
                    unitMarketPriceUSD: 12.34,
                    currencyCode: "USD",
                    source: .tcgCSV,
                    sourceVariantID: "tcgplayer:\(printing.productID ?? 1):1st Edition",
                    sourceUpdatedAt: capturedAt,
                    fetchedAt: capturedAt,
                    catalogIdentity: YuGiOhPriceAdapter.mappingIdentity(printing, edition)
                ))
            }
        }

        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1AnchorSHA = CatalogChannelWire.sha256Hex(v1Bytes)

        var v2Obj = v1Obj
        v2Obj["capturedAt"] = "2026-10-22T21:00:00Z"
        v2Obj["generation"] = "yugioh-en-price-v2"
        var sets = try XCTUnwrap(v2Obj["sets"] as? [[String: Any]])
        var extraSet = sets[0]
        extraSet["g"] = 901234
        extraSet["n"] = "Price Route V2 Expansion"
        extraSet["a"] = "PRV2"
        sets.append(extraSet)
        v2Obj["sets"] = sets

        let addedPrintingUUID = UUID()
        var printings = try XCTUnwrap(v2Obj["printings"] as? [[String: Any]])
        var addedRow = printings[0]
        addedRow["id"] = addedPrintingUUID.uuidString.lowercased()
        addedRow["c"] = "PRV2-EN001"
        addedRow["g"] = 901234
        addedRow["p"] = 9012341
        printings.append(addedRow)
        v2Obj["printings"] = printings
        let v2SourceBytes = try JSONSerialization.data(withJSONObject: v2Obj, options: [.sortedKeys])

        let (priv, pub) = try ShardedV2TestFixture.keys()
        let v2Sharded = try ShardedV2TestFixture.shardV1Seed(
            v2SourceBytes,
            revision: 1,
            privateKey: priv,
            legacyV1AnchorSHA256: v1AnchorSHA
        )
        let server = ShardedV2MockServer()
        await server.publish(v2Sharded.hosted, etag: "\"price-v2\"")
        ShardedV2MockURLProtocol.handler = { request in
            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var response: (Int, [String: String], [Data]) = (500, [:], [])
            Task {
                response = await server.handle(request)
                sem.signal()
            }
            sem.wait()
            return response
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ShardedV2MockURLProtocol.self]
        let coordinator = YuGiOhCatalogV2Coordinator(
            rootURL: root.appendingPathComponent("price-route-ch"),
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1AnchorSHA,
            configuration: cfg,
            shardStore: CatalogShardStore(
                rootURL: root.appendingPathComponent("price-route-shards"),
                safetyMarginBytes: 1_024,
                freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
            )
        )

        do {
            let dbURL = root.appendingPathComponent("price-route.sqlite")
            let container = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, url: dbURL)]
            )
            let runtime = YuGiOhGameRuntime(
                catalog: v1Catalog,
                activationSourceOverride: coordinator,
                catalogProvider: { await coordinator.catalog() }
            ).runtime
            _ = try await CardGameRuntimeContainer(runtimes: [runtime]).bound(to: container)

            let activated = await coordinator.refresh(force: true)
            XCTAssertEqual(activated, .activated(revision: 1, previousRevision: nil))

            let activeCatalog = await coordinator.catalog()
            XCTAssertNil(v1Catalog.printingByID[addedPrintingUUID])
            XCTAssertNotNil(activeCatalog.printingByID[addedPrintingUUID])

            let resolvedV2Card = try YuGiOhCatalogAdapter(catalog: activeCatalog)
                .resolution(forPrintingID: addedPrintingUUID).card

            let source = RecordingPriceSource(capturedAt: activeCatalog.capturedAt)
            let adapter = YuGiOhPriceAdapter(
                catalog: v1Catalog,
                source: source,
                catalogProvider: { await coordinator.catalog() }
            )

            // Ordinary price refresh must consult active v2 catalog via catalogProvider.
            let ordinaryLookup = try await adapter.refresh(GamePriceRequest(
                identity: .legacy(resolvedV2Card),
                variant: .yugiohFirstEdition,
                pokemonPrintRun: nil,
                catalogRefreshOverride: nil
            ))
            guard case let .price(ordinaryPrice) = ordinaryLookup else {
                return XCTFail("Expected price from ordinary refresh, got \(ordinaryLookup)")
            }
            XCTAssertEqual(ordinaryPrice.unitMarketPriceUSD, 12.34)

            // Stored-printing price refresh must also consult active v2 catalog via catalogProvider.
            let storedLookup = try await adapter.refreshStoredPrinting(
                addedPrintingUUID.uuidString.lowercased(),
                variant: .yugiohFirstEdition
            )
            guard case let .price(storedPrice) = storedLookup else {
                return XCTFail("Expected price from stored refresh, got \(storedLookup)")
            }
            XCTAssertEqual(storedPrice.unitMarketPriceUSD, 12.34)

            XCTAssertEqual(source.box.calls.count, 2)
            XCTAssertEqual(source.box.calls[0].stored, false)
            XCTAssertEqual(source.box.calls[0].generation, "yugioh-en-price-v2")
            XCTAssertEqual(source.box.calls[0].printingID, addedPrintingUUID)
            XCTAssertEqual(source.box.calls[1].stored, true)
            XCTAssertEqual(source.box.calls[1].generation, "yugioh-en-price-v2")
            XCTAssertEqual(source.box.calls[1].printingID, addedPrintingUUID)
        }
    }

    @MainActor
    func testRemoteAuthorityActivationAndRestartReconciliationRequireBoundCollectionAuthority() async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1AnchorSHA = CatalogChannelWire.sha256Hex(v1Bytes)

        var v2Obj = v1Obj
        v2Obj["capturedAt"] = "2026-10-22T21:00:00Z"
        v2Obj["generation"] = "yugioh-en-auth-boundary"
        let v2SourceBytes = try JSONSerialization.data(withJSONObject: v2Obj, options: [.sortedKeys])

        let (priv, pub) = try ShardedV2TestFixture.keys()
        let v2Sharded = try ShardedV2TestFixture.shardV1Seed(
            v2SourceBytes,
            revision: 1,
            privateKey: priv,
            legacyV1AnchorSHA256: v1AnchorSHA
        )
        let server = ShardedV2MockServer()
        await server.publish(v2Sharded.hosted, etag: "\"auth-v2\"")
        ShardedV2MockURLProtocol.handler = { request in
            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var response: (Int, [String: String], [Data]) = (500, [:], [])
            Task {
                response = await server.handle(request)
                sem.signal()
            }
            sem.wait()
            return response
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ShardedV2MockURLProtocol.self]
        let channelRoot = root.appendingPathComponent("auth-boundary-ch")
        let shardsRoot = root.appendingPathComponent("auth-boundary-shards")

        func makeCoordinator() -> YuGiOhCatalogV2Coordinator {
            YuGiOhCatalogV2Coordinator(
                rootURL: channelRoot,
                endpoint: ShardedV2TestFixture.endpoint,
                keys: ["yugioh-production-k1": pub],
                requireProductionKey: false,
                rolloutMode: .remoteAuthority,
                bundledFallback: v1Catalog,
                legacyV1AnchorSHA256: v1AnchorSHA,
                cooldown: 0,
                configuration: cfg,
                shardStore: CatalogShardStore(
                    rootURL: shardsRoot,
                    safetyMarginBytes: 1_024,
                    freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
                )
            )
        }

        // 1. Unbound coordinator MUST NOT acknowledge activation; active catalog & snapshot stay on bundled fallback.
        let unboundFirst = makeCoordinator()
        let firstResult = await unboundFirst.refresh(force: true)
        XCTAssertEqual(firstResult, .pendingActivation(revision: 1))
        let pendingAfterUnbound = await unboundFirst.hasPendingActivation()
        XCTAssertTrue(pendingAfterUnbound)
        let ackAfterUnbound = await unboundFirst.channel.persistedActivationAck()
        XCTAssertNil(ackAfterUnbound)
        XCTAssertFalse(FileManager.default.fileExists(atPath: channelRoot.appendingPathComponent("pointer-etag.json").path))
        let unboundCatalog = await unboundFirst.catalog()
        XCTAssertEqual(unboundCatalog.generation, v1Catalog.generation)

        // 2. Restarted unbound coordinator keeps bundled fallback on startup AND refuses offline reconcile while unbound.
        let unboundRestarted = makeCoordinator()
        let restartedCatalog = await unboundRestarted.catalog()
        XCTAssertEqual(restartedCatalog.generation, v1Catalog.generation)
        let restartedSnapshot = await unboundRestarted.currentSnapshot()
        XCTAssertEqual(restartedSnapshot?.revision, 0)
        let unboundReconcile = await unboundRestarted.reconcilePendingActivation()
        XCTAssertEqual(unboundReconcile, .pendingActivation(revision: 1))

        // 3. Binding real SwiftData container with failing save preserves pending boundary; clearing fault activates & acks.
        enum SaveFault: Error { case injected }
        do {
            let dbURL = root.appendingPathComponent("auth-boundary.sqlite")
            let container = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, url: dbURL)]
            )

            let runtime = YuGiOhGameRuntime(
                catalog: v1Catalog,
                activationSourceOverride: unboundRestarted,
                catalogProvider: { await unboundRestarted.catalog() }
            ).runtime
            let boundContainer = try await CardGameRuntimeContainer(runtimes: [runtime]).bound(to: container)
            let authSource = try XCTUnwrap(boundContainer.runtime(for: .yuGiOh)?.activationSource as? CollectionAuthorizedActivationSource)

            // Seed a managed price record after initial bind so rev 1 withdrawal triggers SwiftData context.save().
            let priceStore = PriceStore(context: container.mainContext)
            XCTAssertTrue(priceStore.store(
                .price(NormalizedPrice(
                    unitMarketPriceUSD: 5,
                    currencyCode: "USD",
                    source: .tcgCSV,
                    sourceVariantID: "tcgplayer:1:1st Edition",
                    sourceUpdatedAt: v1Catalog.capturedAt,
                    fetchedAt: v1Catalog.capturedAt,
                    catalogIdentity: nil
                )),
                game: .yuGiOh,
                printingID: "legacy-removed",
                variantID: YuGiOhEdition.first.rawValue,
                at: v1Catalog.capturedAt
            ))
            XCTAssertTrue(priceStore.save())

            authSource.setBeforeSaveForTesting { _ in throw SaveFault.injected }
            let failedBoundReconcile = await unboundRestarted.reconcilePendingActivation()
            XCTAssertEqual(failedBoundReconcile, .pendingActivation(revision: 1))
            let catalogAfterSaveFailure = await unboundRestarted.catalog()
            XCTAssertEqual(catalogAfterSaveFailure.generation, v1Catalog.generation)
            let ackAfterSaveFailure = await unboundRestarted.channel.persistedActivationAck()
            XCTAssertNil(ackAfterSaveFailure)

            authSource.setBeforeSaveForTesting(nil)
            let succeededReconcile = await unboundRestarted.reconcilePendingActivation()
            XCTAssertEqual(succeededReconcile, .activated(revision: 1, previousRevision: nil))
            let ackAfterSuccess = await unboundRestarted.channel.persistedActivationAck()
            XCTAssertEqual(ackAfterSuccess?.revision, 1)
            let activeAfterSuccess = await unboundRestarted.catalog()
            XCTAssertEqual(activeAfterSuccess.generation, "yugioh-en-auth-boundary")
        }

        // 4. Restart after acknowledgement keeps unbound coordinator at bundled until CardGameRuntimeContainer binds authority.
        let postAckRestarted = makeCoordinator()
        let beforeBindCatalog = await postAckRestarted.catalog()
        XCTAssertEqual(beforeBindCatalog.generation, v1Catalog.generation)
        do {
            let dbURL = root.appendingPathComponent("auth-boundary-reopened.sqlite")
            let reopenedContainer = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, url: dbURL)]
            )
            let runtime = YuGiOhGameRuntime(
                catalog: v1Catalog,
                activationSourceOverride: postAckRestarted,
                catalogProvider: { await postAckRestarted.catalog() }
            ).runtime
            _ = try await CardGameRuntimeContainer(runtimes: [runtime]).bound(to: reopenedContainer)

            let boundPostRestartCatalog = await postAckRestarted.catalog()
            XCTAssertEqual(boundPostRestartCatalog.generation, "yugioh-en-auth-boundary")
            let boundSnapshot = await postAckRestarted.currentSnapshot()
            XCTAssertEqual(boundSnapshot?.revision, 1)
        }
    }
}
