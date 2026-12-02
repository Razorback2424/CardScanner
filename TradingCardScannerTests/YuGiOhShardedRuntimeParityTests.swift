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

    @MainActor
    func testLaunchOrderingDefersRefreshUntilBoundAndReconcilesOfflinePendingActivation() async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1AnchorSHA = CatalogChannelWire.sha256Hex(v1Bytes)

        var r1Obj = v1Obj
        r1Obj["capturedAt"] = "2026-10-21T21:00:00Z"
        r1Obj["generation"] = "yugioh-en-launch-r1"
        let r1Bytes = try JSONSerialization.data(withJSONObject: r1Obj, options: [.sortedKeys])

        let (priv, pub) = try ShardedV2TestFixture.keys()
        let r1Sharded = try ShardedV2TestFixture.shardV1Seed(
            r1Bytes,
            revision: 1,
            privateKey: priv,
            legacyV1AnchorSHA256: v1AnchorSHA
        )
        let server = ShardedV2MockServer()
        await server.publish(r1Sharded.hosted, etag: "\"launch-r1\"")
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
        let channelRoot = root.appendingPathComponent("launch-order-ch")
        let shardsRoot = root.appendingPathComponent("launch-order-shards")

        let coordinator = YuGiOhCatalogV2Coordinator(
            rootURL: channelRoot,
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1AnchorSHA,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardsRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        )

        // Calling refreshAtLaunch before binding defers instead of stranding in pendingActivation.
        await coordinator.refreshAtLaunch()
        let pointerCallsBeforeBind = await server.pointerRequestCount
        XCTAssertEqual(pointerCallsBeforeBind, 0)
        let preBindGen = await coordinator.catalog().generation
        XCTAssertEqual(preBindGen, v1Catalog.generation)

        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, isStoredInMemoryOnly: true)]
        )
        let runtime = YuGiOhGameRuntime(
            catalog: v1Catalog,
            activationSourceOverride: coordinator,
            catalogProvider: { await coordinator.catalog() }
        ).runtime
        let bound = try await CardGameRuntimeContainer(runtimes: [runtime]).bound(to: container)

        let deadline = ContinuousClock.now + .seconds(5)
        while await coordinator.catalog().publicationRevision != 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let activeAfterBind = await coordinator.catalog()
        XCTAssertEqual(activeAfterBind.generation, "yugioh-en-launch-r1")
        XCTAssertEqual(activeAfterBind.publicationRevision, 1)
        let pendingAfterBind = await coordinator.hasPendingActivation()
        XCTAssertFalse(pendingAfterBind)

        // Restart offline with an unacknowledged rev 2 slot; bound(to:) -> refreshCatalogsAtLaunch reconciles it.
        var r2Obj = r1Obj
        r2Obj["capturedAt"] = "2026-10-22T21:00:00Z"
        r2Obj["generation"] = "yugioh-en-launch-r2"
        let r2Bytes = try JSONSerialization.data(withJSONObject: r2Obj, options: [.sortedKeys])
        let r2Sharded = try ShardedV2TestFixture.shardV1Seed(
            r2Bytes,
            revision: 2,
            privateKey: priv,
            parentRevision: 1,
            parentManifestSHA256: r1Sharded.manifest.manifestEnvelopeSHA256
        )
        await server.publish(r2Sharded.hosted, etag: "\"launch-r2\"")
        let unackedStagingCoord = YuGiOhCatalogV2Coordinator(
            rootURL: channelRoot,
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1AnchorSHA,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardsRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        )
        let stagedPending = await unackedStagingCoord.refresh(force: true)
        XCTAssertEqual(stagedPending, .pendingActivation(revision: 2))

        ShardedV2MockURLProtocol.handler = { _ in (503, [:], []) }
        let offlineRestartCoord = YuGiOhCatalogV2Coordinator(
            rootURL: channelRoot,
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1AnchorSHA,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardsRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        )
        let offlineRuntime = YuGiOhGameRuntime(
            catalog: v1Catalog,
            activationSourceOverride: offlineRestartCoord,
            catalogProvider: { await offlineRestartCoord.catalog() }
        ).runtime
        let offlineBound = try await CardGameRuntimeContainer(runtimes: [offlineRuntime]).bound(to: container)
        await offlineBound.refreshCatalogsAtLaunch()
        let activeAfterOfflineLaunch = await offlineRestartCoord.catalog()
        XCTAssertEqual(activeAfterOfflineLaunch.generation, "yugioh-en-launch-r2")
        XCTAssertEqual(activeAfterOfflineLaunch.publicationRevision, 2)
        let pendingAfterOfflineLaunch = await offlineRestartCoord.hasPendingActivation()
        XCTAssertFalse(pendingAfterOfflineLaunch)
        _ = bound
    }

    @MainActor
    func testPendingNewerRevisionOnRestartRetainsLastAcknowledgedRevisionAndManagedPrices() async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1AnchorSHA = CatalogChannelWire.sha256Hex(v1Bytes)

        let p1UUID = UUID()
        var r1Obj = v1Obj
        r1Obj["capturedAt"] = "2026-10-21T21:00:00Z"
        r1Obj["generation"] = "yugioh-en-acked-r1"
        var sets = try XCTUnwrap(r1Obj["sets"] as? [[String: Any]])
        var set1 = sets[0]
        set1["g"] = 555001
        set1["n"] = "Rev 1 Set"
        set1["a"] = "REV1"
        sets.append(set1)
        r1Obj["sets"] = sets
        var printings = try XCTUnwrap(r1Obj["printings"] as? [[String: Any]])
        var p1Row = printings[0]
        p1Row["id"] = p1UUID.uuidString.lowercased()
        p1Row["c"] = "REV1-EN001"
        p1Row["g"] = 555001
        p1Row["p"] = 5550011
        printings.append(p1Row)
        r1Obj["printings"] = printings
        let r1Bytes = try JSONSerialization.data(withJSONObject: r1Obj, options: [.sortedKeys])

        let p2UUID = UUID()
        var r2Obj = r1Obj
        r2Obj["capturedAt"] = "2026-10-22T21:00:00Z"
        r2Obj["generation"] = "yugioh-en-pending-r2"
        var p2Row = printings[0]
        p2Row["id"] = p2UUID.uuidString.lowercased()
        p2Row["c"] = "REV1-EN002"
        p2Row["g"] = 555001
        p2Row["p"] = 5550012
        r2Obj["printings"] = printings + [p2Row]
        let r2Bytes = try JSONSerialization.data(withJSONObject: r2Obj, options: [.sortedKeys])

        let (priv, pub) = try ShardedV2TestFixture.keys()
        let r1Sharded = try ShardedV2TestFixture.shardV1Seed(
            r1Bytes,
            revision: 1,
            privateKey: priv,
            legacyV1AnchorSHA256: v1AnchorSHA
        )
        let r2Sharded = try ShardedV2TestFixture.shardV1Seed(
            r2Bytes,
            revision: 2,
            privateKey: priv,
            parentRevision: 1,
            parentManifestSHA256: r1Sharded.manifest.manifestEnvelopeSHA256
        )

        let server = ShardedV2MockServer()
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
        let channelRoot = root.appendingPathComponent("pending-fallback-ch")
        let shardsRoot = root.appendingPathComponent("pending-fallback-shards")
        let dbURL = root.appendingPathComponent("pending-fallback.sqlite")

        // Step 1: Activate & acknowledge rev 1, and record managed PriceRecord for P1 (only in rev 1+, NOT in rev 0).
        await server.publish(r1Sharded.hosted, etag: "\"r1\"")
        do {
            let container = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, url: dbURL)]
            )
            let coord1 = YuGiOhCatalogV2Coordinator(
                rootURL: channelRoot,
                endpoint: ShardedV2TestFixture.endpoint,
                keys: ["yugioh-production-k1": pub],
                requireProductionKey: false,
                rolloutMode: .remoteAuthority,
                bundledFallback: v1Catalog,
                legacyV1AnchorSHA256: v1AnchorSHA,
                cooldown: 0,
                configuration: cfg,
                shardStore: CatalogShardStore(rootURL: shardsRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
            )
            let runtime = YuGiOhGameRuntime(
                catalog: v1Catalog,
                activationSourceOverride: coord1,
                catalogProvider: { await coord1.catalog() }
            ).runtime
            _ = try await CardGameRuntimeContainer(runtimes: [runtime]).bound(to: container)
            let res1 = await coord1.refresh(force: true)
            XCTAssertEqual(res1, .activated(revision: 1, previousRevision: nil))

            let r1Catalog = await coord1.catalog()
            let p1 = try XCTUnwrap(r1Catalog.printingByID[p1UUID])
            let priceStore = PriceStore(context: container.mainContext)
            XCTAssertTrue(priceStore.store(
                .price(NormalizedPrice(
                    unitMarketPriceUSD: 8.25,
                    currencyCode: "USD",
                    source: .tcgCSV,
                    sourceVariantID: "tcgplayer:5550011:1st Edition",
                    sourceUpdatedAt: r1Catalog.capturedAt,
                    fetchedAt: r1Catalog.capturedAt,
                    catalogIdentity: YuGiOhPriceAdapter.mappingIdentity(p1, .first)
                )),
                game: .yuGiOh,
                printingID: p1.idString,
                variantID: YuGiOhEdition.first.rawValue,
                at: r1Catalog.capturedAt
            ))
            XCTAssertTrue(priceStore.save())
        }

        // Step 2: Write rev 2 to slots/current.json with unacked activation (simulating crash/failure before ack).
        await server.publish(r2Sharded.hosted, etag: "\"r2\"")
        let unackedCoord = YuGiOhCatalogV2Coordinator(
            rootURL: channelRoot,
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1AnchorSHA,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardsRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        )
        let pendingRes = await unackedCoord.refresh(force: true)
        XCTAssertEqual(pendingRes, .pendingActivation(revision: 2))

        // Step 3: Relaunch offline, bind container, verify rev 1 stays active and P1's managed price is NOT withdrawn!
        ShardedV2MockURLProtocol.handler = { _ in (503, [:], []) }
        do {
            let reopened = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, url: dbURL)]
            )
            let coord3 = YuGiOhCatalogV2Coordinator(
                rootURL: channelRoot,
                endpoint: ShardedV2TestFixture.endpoint,
                keys: ["yugioh-production-k1": pub],
                requireProductionKey: false,
                rolloutMode: .remoteAuthority,
                bundledFallback: v1Catalog,
                legacyV1AnchorSHA256: v1AnchorSHA,
                cooldown: 0,
                configuration: cfg,
                shardStore: CatalogShardStore(rootURL: shardsRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
            )
            let runtime = YuGiOhGameRuntime(
                catalog: v1Catalog,
                activationSourceOverride: coord3,
                catalogProvider: { await coord3.catalog() }
            ).runtime
            let bound = try await CardGameRuntimeContainer(runtimes: [runtime]).bound(to: reopened)

            let snapshotBeforeLaunchRefresh = await coord3.currentSnapshot()
            XCTAssertEqual(snapshotBeforeLaunchRefresh?.revision, 1)
            let catalogBeforeLaunchRefresh = await coord3.catalog()
            XCTAssertEqual(catalogBeforeLaunchRefresh.generation, "yugioh-en-acked-r1")
            XCTAssertNotNil(catalogBeforeLaunchRefresh.printingByID[p1UUID])

            let p1Key = PriceRecord.key(game: .yuGiOh, printingID: p1UUID.uuidString.lowercased(), variantID: YuGiOhEdition.first.rawValue)
            XCTAssertEqual(try XCTUnwrap(PriceStore(context: reopened.mainContext).record(forKey: p1Key)).isInvalidated, false)

            // Launch refresh reconciles pending rev 2 offline cleanly.
            await bound.refreshCatalogsAtLaunch()
            let catalogAfterReconcile = await coord3.catalog()
            XCTAssertEqual(catalogAfterReconcile.generation, "yugioh-en-pending-r2")
            XCTAssertEqual(catalogAfterReconcile.publicationRevision, 2)
            XCTAssertNotNil(catalogAfterReconcile.printingByID[p2UUID])
            XCTAssertEqual(try XCTUnwrap(PriceStore(context: reopened.mainContext).record(forKey: p1Key)).isInvalidated, false)
        }
    }

    @MainActor
    func testShadowValidatingActivationSourceKeepsV1AuthoritativeWhileShadowValidatingV2() async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        v1Obj["policyVersion"] = YuGiOhReleaseWire.policy
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1AnchorSHA = CatalogChannelWire.sha256Hex(v1Bytes)

        var v1RemoteObj = v1Obj
        v1RemoteObj["capturedAt"] = "2026-10-21T21:00:00Z"
        v1RemoteObj["generation"] = "yugioh-en-v1-live"
        let v1RemoteBytes = try JSONSerialization.data(withJSONObject: v1RemoteObj, options: [.sortedKeys])

        let (priv, pub) = try ShardedV2TestFixture.keys()
        let v1Manifest = YuGiOhCandidateManifest(
            schemaVersion: 2,
            revision: 1,
            generation: "yugioh-en-v1-live",
            policyVersion: YuGiOhReleaseWire.policy,
            path: "yugioh/v1/releases/1/catalog.json",
            sha256: CatalogChannelWire.sha256Hex(v1RemoteBytes),
            bytes: v1RemoteBytes.count,
            status: YuGiOhPublicationState.approved.rawValue,
            capturedAt: "2026-10-21T21:00:00Z",
            parentSHA256: v1AnchorSHA,
            reviewID: "v1-review-1",
            parentRevision: nil,
            checkpointSHA256: v1AnchorSHA,
            ancestors: nil
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let v1Payload = try encoder.encode(v1Manifest)
        let v1EnvelopeBytes = try encoder.encode(YuGiOhCandidateEnvelope(
            keyID: "yugioh-production-k1",
            payload: YuGiOhReleaseWire.encodeURL(v1Payload),
            signature: YuGiOhReleaseWire.encodeURL(try priv.signature(for: v1Payload)),
            catalog: v1RemoteBytes
        ))

        var v2ShadowObj = v1Obj
        v2ShadowObj["capturedAt"] = "2026-10-22T21:00:00Z"
        v2ShadowObj["generation"] = "yugioh-en-v2-shadow"
        let v2ShadowBytes = try JSONSerialization.data(withJSONObject: v2ShadowObj, options: [.sortedKeys])
        let v2Sharded = try ShardedV2TestFixture.shardV1Seed(
            v2ShadowBytes,
            revision: 1,
            privateKey: priv,
            legacyV1AnchorSHA256: v1AnchorSHA
        )

        nonisolated(unsafe) var v2PointerRequests = 0
        ShardedV2MockURLProtocol.handler = { request in
            guard let path = request.url?.path else { return (404, [:], []) }
            if path == "/yugioh/v1/current.json" {
                return (200, ["ETag": "\"v1-r1\""], [v1EnvelopeBytes])
            }
            if path == "/yugioh/v2/current.json" {
                v2PointerRequests += 1
                return (200, ["ETag": "\"v2-r1\""], [v2Sharded.hosted.pointerBytes])
            }
            let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
            if trimmed == v2Sharded.hosted.manifestPath {
                return (200, [:], [v2Sharded.hosted.manifestBytes])
            }
            if let shard = v2Sharded.hosted.shardsByPath[trimmed] {
                return (200, [:], [shard])
            }
            return (404, [:], [])
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ShardedV2MockURLProtocol.self]
        let v1Coord = try YuGiOhCatalogCoordinator(
            root: root.appendingPathComponent("shadow-v1-root"),
            keys: ["yugioh-production-k1": pub],
            bundledBytes: v1Bytes,
            endpoint: URL(string: "https://catalog.invalid/yugioh/v1/current.json")!,
            configuration: cfg,
            bundledCatalog: v1Catalog
        )
        let v2Coord = YuGiOhCatalogV2Coordinator(
            rootURL: root.appendingPathComponent("shadow-v2-ch"),
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .shadowValidation,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1AnchorSHA,
            baselineCatalogProvider: { await v1Coord.catalog() },
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: root.appendingPathComponent("shadow-v2-shards"), safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        )
        let shadowSource = YuGiOhShadowValidatingActivationSource(primary: v1Coord, shadow: v2Coord)
        let runtime = YuGiOhGameRuntime(
            catalog: v1Catalog,
            coordinator: v1Coord,
            activationSourceOverride: shadowSource
        ).runtime

        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, isStoredInMemoryOnly: true)]
        )
        let bound = try await CardGameRuntimeContainer(runtimes: [runtime]).bound(to: container)
        await bound.refreshCatalogsAtLaunch()

        let activeV1 = await v1Coord.catalog()
        XCTAssertEqual(activeV1.generation, "yugioh-en-v1-live")
        XCTAssertEqual(activeV1.publicationRevision, 1)
        let liveSnapshot = await shadowSource.currentSnapshot()
        XCTAssertEqual(liveSnapshot?.revision, 1)
        XCTAssertEqual(v2PointerRequests, 1)
        let v2Active = await v2Coord.catalog()
        XCTAssertEqual(v2Active.generation, v1Catalog.generation)
        let v2ChannelRev = await v2Coord.channel.activeRevision()
        XCTAssertNil(v2ChannelRev)
    }

    @MainActor
    func testV1ToV2UpgradePreservesPersistedV1OfflineEnforcesBaselineRevisionAndValidatesTransition() async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        v1Obj["policyVersion"] = YuGiOhReleaseWire.policy
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1AnchorSHA = CatalogChannelWire.sha256Hex(v1Bytes)

        // Build persisted v1 approved rev 5 adding P5.
        let p5UUID = UUID()
        var r5Obj = v1Obj
        r5Obj["capturedAt"] = "2026-10-25T21:00:00Z"
        r5Obj["generation"] = "yugioh-en-persisted-v1-r5"
        var sets = try XCTUnwrap(r5Obj["sets"] as? [[String: Any]])
        var set5 = sets[0]
        set5["g"] = 444005
        set5["n"] = "V1 Rev 5 Set"
        set5["a"] = "V1R5"
        sets.append(set5)
        r5Obj["sets"] = sets
        var printings = try XCTUnwrap(r5Obj["printings"] as? [[String: Any]])
        var p5Row = printings[0]
        p5Row["id"] = p5UUID.uuidString.lowercased()
        p5Row["c"] = "V1R5-EN001"
        p5Row["g"] = 444005
        p5Row["p"] = 4440051
        printings.append(p5Row)
        r5Obj["printings"] = printings
        let r5Bytes = try JSONSerialization.data(withJSONObject: r5Obj, options: [.sortedKeys])
        let r5Catalog = try YuGiOhCatalog(data: r5Bytes)
        let r5SHA = CatalogChannelWire.sha256Hex(r5Bytes)

        let (priv, pub) = try ShardedV2TestFixture.keys()
        let v1Root = root.appendingPathComponent("YuGiOhApprovedCatalog")
        let v1Manifest = YuGiOhCandidateManifest(
            schemaVersion: 2,
            revision: 5,
            generation: "yugioh-en-persisted-v1-r5",
            policyVersion: YuGiOhReleaseWire.policy,
            path: "yugioh/v1/releases/5/catalog.json",
            sha256: r5SHA,
            bytes: r5Bytes.count,
            status: YuGiOhPublicationState.approved.rawValue,
            capturedAt: "2026-10-25T21:00:00Z",
            parentSHA256: v1AnchorSHA,
            reviewID: "v1-r5",
            parentRevision: nil,
            checkpointSHA256: v1AnchorSHA,
            ancestors: nil
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let v1Payload = try encoder.encode(v1Manifest)
        let v1Envelope = YuGiOhCandidateEnvelope(
            keyID: "yugioh-production-k1",
            payload: YuGiOhReleaseWire.encodeURL(v1Payload),
            signature: YuGiOhReleaseWire.encodeURL(try priv.signature(for: v1Payload)),
            catalog: r5Bytes
        )
        let v1Store = try YuGiOhCandidateReleaseStore(
            root: v1Root,
            keys: ["yugioh-production-k1": pub],
            bundled: v1Catalog,
            state: .approved,
            bundledSHA256: v1AnchorSHA
        )
        let stagedV1 = try await v1Store.stage(v1Envelope)
        XCTAssertEqual(stagedV1, .activated(revision: 5, previousRevision: nil))

        // Seed SwiftData PriceRecord for P5 from the v1 installation.
        let dbURL = root.appendingPathComponent("v1-to-v2-offline.sqlite")
        let p5 = try XCTUnwrap(r5Catalog.printingByID[p5UUID])
        do {
            let v1Container = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, url: dbURL)]
            )
            let priceStore = PriceStore(context: v1Container.mainContext)
            XCTAssertTrue(priceStore.store(
                .price(NormalizedPrice(
                    unitMarketPriceUSD: 21.00,
                    currencyCode: "USD",
                    source: .tcgCSV,
                    sourceVariantID: "tcgplayer:4440051:1st Edition",
                    sourceUpdatedAt: r5Catalog.capturedAt,
                    fetchedAt: r5Catalog.capturedAt,
                    catalogIdentity: YuGiOhPriceAdapter.mappingIdentity(p5, .first)
                )),
                game: .yuGiOh,
                printingID: p5.idString,
                variantID: YuGiOhEdition.first.rawValue,
                at: r5Catalog.capturedAt
            ))
            XCTAssertTrue(priceStore.save())
        }

        // Offline launch after upgrade to v2 must load persisted v1 rev 5 and keep P5 + its price alive.
        let server = ShardedV2MockServer()
        ShardedV2MockURLProtocol.handler = { request in
            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var response: (Int, [String: String], [Data]) = (503, [:], [])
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
            rootURL: root.appendingPathComponent("v1-to-v2-ch"),
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1AnchorSHA,
            legacyV1StoreRootURL: v1Root,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: root.appendingPathComponent("v1-to-v2-shards"), safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        )
        let reopened = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, url: dbURL)]
        )
        let runtime = YuGiOhGameRuntime(
            catalog: v1Catalog,
            activationSourceOverride: coordinator,
            catalogProvider: { await coordinator.catalog() }
        ).runtime
        _ = try await CardGameRuntimeContainer(runtimes: [runtime]).bound(to: reopened)

        let offlineSnap = await coordinator.currentSnapshot()
        XCTAssertEqual(offlineSnap?.revision, 5)
        let offlineCat = await coordinator.catalog()
        XCTAssertEqual(offlineCat.generation, "yugioh-en-persisted-v1-r5")
        XCTAssertNotNil(offlineCat.printingByID[p5UUID])
        let p5Key = PriceRecord.key(game: .yuGiOh, printingID: p5.idString, variantID: YuGiOhEdition.first.rawValue)
        XCTAssertEqual(try XCTUnwrap(PriceStore(context: reopened.mainContext).record(forKey: p5Key)).isInvalidated, false)

        // Online: lower revision (rev 4) is rejected against persisted v1 rev 5 baseline.
        var r4Obj = v1Obj
        r4Obj["capturedAt"] = "2026-10-24T21:00:00Z"
        r4Obj["generation"] = "yugioh-en-rollback-r4"
        let r4Sharded = try ShardedV2TestFixture.shardV1Seed(
            try JSONSerialization.data(withJSONObject: r4Obj, options: [.sortedKeys]),
            revision: 4,
            privateKey: priv,
            legacyV1AnchorSHA256: r5SHA
        )
        await server.publish(r4Sharded.hosted, etag: "\"r4\"")
        let rollbackRes = await coordinator.refresh(force: true)
        if case .rejected = rollbackRes {} else { XCTFail("Expected rev 4 rollback rejection, got \(rollbackRes)") }

        // Online: rev 6 anchored to rev 5 that drops P5 is rejected by semantic transition validation.
        var badR6Obj = v1Obj
        badR6Obj["capturedAt"] = "2026-10-26T21:00:00Z"
        badR6Obj["generation"] = "yugioh-en-bad-r6"
        let badR6Sharded = try ShardedV2TestFixture.shardV1Seed(
            try JSONSerialization.data(withJSONObject: badR6Obj, options: [.sortedKeys]),
            revision: 6,
            privateKey: priv,
            legacyV1AnchorSHA256: r5SHA
        )
        await server.publish(badR6Sharded.hosted, etag: "\"bad-r6\"")
        let dropRes = await coordinator.refresh(force: true)
        if case .rejected = dropRes {} else { XCTFail("Expected transition rejection when dropping rev 5 printing, got \(dropRes)") }

        // Online: valid rev 6 anchored to rev 5 preserving P5 and adding P6 activates cleanly.
        let p6UUID = UUID()
        var goodR6Obj = r5Obj
        goodR6Obj["capturedAt"] = "2026-10-26T21:00:00Z"
        goodR6Obj["generation"] = "yugioh-en-good-r6"
        var p6Row = printings[0]
        p6Row["id"] = p6UUID.uuidString.lowercased()
        p6Row["c"] = "V1R5-EN002"
        p6Row["g"] = 444005
        p6Row["p"] = 4440052
        goodR6Obj["printings"] = printings + [p6Row]
        let goodR6Sharded = try ShardedV2TestFixture.shardV1Seed(
            try JSONSerialization.data(withJSONObject: goodR6Obj, options: [.sortedKeys]),
            revision: 6,
            privateKey: priv,
            legacyV1AnchorSHA256: r5SHA
        )
        await server.publish(goodR6Sharded.hosted, etag: "\"good-r6\"")
        let goodRes = await coordinator.refresh(force: true)
        XCTAssertEqual(goodRes, .activated(revision: 6, previousRevision: nil))
        let postR6 = await coordinator.catalog()
        XCTAssertNotNil(postR6.printingByID[p5UUID])
        XCTAssertNotNil(postR6.printingByID[p6UUID])
        XCTAssertEqual(try XCTUnwrap(PriceStore(context: reopened.mainContext).record(forKey: p5Key)).isInvalidated, false)
    }

    @MainActor
    func testNewerBundledSeedSupersedesPersistedV2SlotOffline() async throws {
        var oldBundledObj = YuGiOhFixture.providerSupportedObject()
        oldBundledObj["capturedAt"] = "2026-10-20T21:00:00Z"
        oldBundledObj["generation"] = "yugioh-en-bundled-old"
        let oldBundledBytes = try JSONSerialization.data(withJSONObject: oldBundledObj, options: [.sortedKeys])
        let oldBundled = try YuGiOhCatalog(data: oldBundledBytes)
        let oldAnchor = CatalogChannelWire.sha256Hex(oldBundledBytes)

        var rev1Obj = oldBundledObj
        rev1Obj["capturedAt"] = "2026-10-21T21:00:00Z"
        rev1Obj["generation"] = "yugioh-en-persisted-r1"
        let rev1Bytes = try JSONSerialization.data(withJSONObject: rev1Obj, options: [.sortedKeys])

        let (priv, pub) = try ShardedV2TestFixture.keys()
        let rev1Sharded = try ShardedV2TestFixture.shardV1Seed(
            rev1Bytes,
            revision: 1,
            privateKey: priv,
            legacyV1AnchorSHA256: oldAnchor
        )
        let server = ShardedV2MockServer()
        await server.publish(rev1Sharded.hosted, etag: "\"r1\"")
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
        let channelRoot = root.appendingPathComponent("bundled-supersede-ch")
        let shardsRoot = root.appendingPathComponent("bundled-supersede-shards")
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, isStoredInMemoryOnly: true)]
        )

        let coord1 = YuGiOhCatalogV2Coordinator(
            rootURL: channelRoot,
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: oldBundled,
            legacyV1AnchorSHA256: oldAnchor,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardsRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        )
        let runtime1 = YuGiOhGameRuntime(catalog: oldBundled, activationSourceOverride: coord1).runtime
        _ = try await CardGameRuntimeContainer(runtimes: [runtime1]).bound(to: container)
        let firstAct = await coord1.refresh(force: true)
        XCTAssertEqual(firstAct, .activated(revision: 1, previousRevision: nil))

        // App upgrades to newer bundled seed (2026-11-01) and launches offline -> older persisted rev 1 is superseded.
        var newBundledObj = oldBundledObj
        newBundledObj["capturedAt"] = "2026-11-01T00:00:00Z"
        newBundledObj["generation"] = "yugioh-en-bundled-new"
        let newBundledBytes = try JSONSerialization.data(withJSONObject: newBundledObj, options: [.sortedKeys])
        let newBundled = try YuGiOhCatalog(data: newBundledBytes)
        let newAnchor = CatalogChannelWire.sha256Hex(newBundledBytes)

        ShardedV2MockURLProtocol.handler = { _ in (503, [:], []) }
        let coord2 = YuGiOhCatalogV2Coordinator(
            rootURL: channelRoot,
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: newBundled,
            legacyV1AnchorSHA256: newAnchor,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardsRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        )
        let runtime2 = YuGiOhGameRuntime(catalog: newBundled, activationSourceOverride: coord2).runtime
        _ = try await CardGameRuntimeContainer(runtimes: [runtime2]).bound(to: container)
        let activeAfterUpgrade = await coord2.catalog()
        XCTAssertEqual(activeAfterUpgrade.generation, "yugioh-en-bundled-new")
        XCTAssertNil(activeAfterUpgrade.publicationRevision)
        let pending = await coord2.hasPendingActivation()
        XCTAssertFalse(pending)
    }

    func testV2ShardedDecodeRejectsInvalidPolicyVersionAndFutureMembershipTimestamp() throws {
        var baseObj = YuGiOhFixture.providerSupportedObject()
        baseObj["capturedAt"] = "2026-10-20T21:00:00Z"
        let (priv, _) = try ShardedV2TestFixture.keys()

        // 1. Non-canonical policyVersion in both meta shard and manifest is rejected.
        var badPolicyObj = baseObj
        badPolicyObj["policyVersion"] = "yugioh-untrusted-policy-v99"
        let badPolicyBytes = try JSONSerialization.data(withJSONObject: badPolicyObj, options: [.sortedKeys])
        let badPolicySharded = try ShardedV2TestFixture.shardV1Seed(badPolicyBytes, privateKey: priv)
        XCTAssertThrowsError(try YuGiOhCatalog(shardedManifest: badPolicySharded.manifest) { entry in
            badPolicySharded.shardsByID[entry.id]!
        })

        // 2. Membership source timestamp m.s > manifest.capturedAt is rejected on v2 decode.
        var futureStampObj = baseObj
        var rows = try XCTUnwrap(futureStampObj["printings"] as? [[String: Any]])
        var members = try XCTUnwrap(rows[0]["m"] as? [[String: Any]])
        members[0]["s"] = "2026-10-20T22:00:00Z"
        rows[0]["m"] = members
        futureStampObj["printings"] = rows
        let futureStampBytes = try JSONSerialization.data(withJSONObject: futureStampObj, options: [.sortedKeys])
        let futureStampSharded = try ShardedV2TestFixture.shardV1Seed(futureStampBytes, privateKey: priv)
        XCTAssertThrowsError(try YuGiOhCatalog(shardedManifest: futureStampSharded.manifest) { entry in
            futureStampSharded.shardsByID[entry.id]!
        })
    }

    @MainActor
    func testStaleV2CacheCannotBypassLiveV1RevisionValidationOrInvalidateV1Prices() async throws {
        try await exerciseV1BaselineWithCachedV2(pendingOffline: false)
    }

    @MainActor
    func testOfflinePendingV2CannotWithdrawPricesIntroducedByV1() async throws {
        try await exerciseV1BaselineWithCachedV2(pendingOffline: true)
    }

    @MainActor
    private func exerciseV1BaselineWithCachedV2(pendingOffline: Bool) async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        v1Obj["policyVersion"] = YuGiOhReleaseWire.policy
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1AnchorSHA = CatalogChannelWire.sha256Hex(v1Bytes)

        let (priv, pub) = try ShardedV2TestFixture.keys()
        let server = ShardedV2MockServer()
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

        let channelRoot = root.appendingPathComponent("stale-v2-ch")
        let shardsRoot = root.appendingPathComponent("stale-v2-shards")
        let dbURL = root.appendingPathComponent("stale-v2-live-v1.sqlite")

        // Both cached catalogs predate the installation of the v1-only printing.
        let cachedRevision = pendingOffline ? 6 : 2
        var r2Obj = v1Obj
        r2Obj["capturedAt"] = pendingOffline ? "2026-10-26T21:00:00Z" : "2026-10-22T21:00:00Z"
        r2Obj["generation"] = "yugioh-en-cached-\(cachedRevision)"
        let r2Sharded = try ShardedV2TestFixture.shardV1Seed(
            try JSONSerialization.data(withJSONObject: r2Obj, options: [.sortedKeys]),
            revision: cachedRevision,
            privateKey: priv,
            legacyV1AnchorSHA256: v1AnchorSHA
        )
        await server.publish(r2Sharded.hosted, etag: "\"v2-r2\"")
        do {
            let initContainer = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, url: dbURL)]
            )
            let initCoord = YuGiOhCatalogV2Coordinator(
                rootURL: channelRoot,
                endpoint: ShardedV2TestFixture.endpoint,
                keys: ["yugioh-production-k1": pub],
                requireProductionKey: false,
                rolloutMode: .remoteAuthority,
                bundledFallback: v1Catalog,
                legacyV1AnchorSHA256: v1AnchorSHA,
                cooldown: 0,
                configuration: cfg,
                shardStore: CatalogShardStore(rootURL: shardsRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
            )
            let runtime = YuGiOhGameRuntime(catalog: v1Catalog, activationSourceOverride: initCoord).runtime
            _ = try await CardGameRuntimeContainer(runtimes: [runtime]).bound(to: initContainer)
            if pendingOffline { await initCoord.setAuthorizationSource(nil) }
            let result = await initCoord.refresh(force: true)
            XCTAssertEqual(result, pendingOffline ? .pendingActivation(revision: 6) : .activated(revision: 2, previousRevision: nil))
        }

        // Phase B: Separately persist v1 rev 5 in YuGiOhApprovedCatalog introducing P5, plus P5's managed PriceRecord.
        let p5UUID = UUID()
        var r5Obj = v1Obj
        r5Obj["capturedAt"] = "2026-10-25T21:00:00Z"
        r5Obj["generation"] = "yugioh-en-live-v1-r5"
        var sets = try XCTUnwrap(r5Obj["sets"] as? [[String: Any]])
        var set5 = sets[0]
        set5["g"] = 445005
        set5["n"] = "V1 Rev 5 Set"
        set5["a"] = "V5ST"
        sets.append(set5)
        r5Obj["sets"] = sets
        var printings = try XCTUnwrap(r5Obj["printings"] as? [[String: Any]])
        var p5Row = printings[0]
        p5Row["id"] = p5UUID.uuidString.lowercased()
        p5Row["c"] = "V5ST-EN001"
        p5Row["g"] = 445005
        p5Row["p"] = 4450051
        printings.append(p5Row)
        r5Obj["printings"] = printings
        let r5Bytes = try JSONSerialization.data(withJSONObject: r5Obj, options: [.sortedKeys])
        let r5Catalog = try YuGiOhCatalog(data: r5Bytes)
        let r5SHA = CatalogChannelWire.sha256Hex(r5Bytes)

        let v1Root = root.appendingPathComponent("YuGiOhApprovedCatalog-StaleV2")
        let v1Manifest = YuGiOhCandidateManifest(
            schemaVersion: 2,
            revision: 5,
            generation: "yugioh-en-live-v1-r5",
            policyVersion: YuGiOhReleaseWire.policy,
            path: "yugioh/v1/releases/5/catalog.json",
            sha256: r5SHA,
            bytes: r5Bytes.count,
            status: YuGiOhPublicationState.approved.rawValue,
            capturedAt: "2026-10-25T21:00:00Z",
            parentSHA256: v1AnchorSHA,
            reviewID: "v1-r5",
            parentRevision: nil,
            checkpointSHA256: v1AnchorSHA,
            ancestors: nil
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let v1Payload = try encoder.encode(v1Manifest)
        let v1Envelope = YuGiOhCandidateEnvelope(
            keyID: "yugioh-production-k1",
            payload: YuGiOhReleaseWire.encodeURL(v1Payload),
            signature: YuGiOhReleaseWire.encodeURL(try priv.signature(for: v1Payload)),
            catalog: r5Bytes
        )
        let v1Store = try YuGiOhCandidateReleaseStore(
            root: v1Root,
            keys: ["yugioh-production-k1": pub],
            bundled: v1Catalog,
            state: .approved,
            bundledSHA256: v1AnchorSHA
        )
        let stagedV1 = try await v1Store.stage(v1Envelope)
        XCTAssertEqual(stagedV1, .activated(revision: 5, previousRevision: nil))

        let p5 = try XCTUnwrap(r5Catalog.printingByID[p5UUID])
        let p5Key = PriceRecord.key(game: .yuGiOh, printingID: p5.idString, variantID: YuGiOhEdition.first.rawValue)
        do {
            let v1Container = try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, url: dbURL)]
            )
            let priceStore = PriceStore(context: v1Container.mainContext)
            XCTAssertTrue(priceStore.store(
                .price(NormalizedPrice(
                    unitMarketPriceUSD: 33.00,
                    currencyCode: "USD",
                    source: .tcgCSV,
                    sourceVariantID: "tcgplayer:4450051:1st Edition",
                    sourceUpdatedAt: r5Catalog.capturedAt,
                    fetchedAt: r5Catalog.capturedAt,
                    catalogIdentity: YuGiOhPriceAdapter.mappingIdentity(p5, .first)
                )),
                game: .yuGiOh,
                printingID: p5.idString,
                variantID: YuGiOhEdition.first.rawValue,
                at: r5Catalog.capturedAt
            ))
            XCTAssertTrue(priceStore.save())
        }

        // Phase C: Reopen with BOTH stale v2 rev 2 on disk and v1 rev 5 on disk.
        let reopened = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, url: dbURL)]
        )
        let coord = YuGiOhCatalogV2Coordinator(
            rootURL: channelRoot,
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1AnchorSHA,
            legacyV1StoreRootURL: v1Root,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardsRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        )
        let runtime = YuGiOhGameRuntime(
            catalog: v1Catalog,
            activationSourceOverride: coord,
            catalogProvider: { await coord.catalog() }
        ).runtime
        let bound = try await CardGameRuntimeContainer(runtimes: [runtime]).bound(to: reopened)

        // Stale v2 rev 2 was superseded; v1 rev 5 is active and P5's price is intact.
        let activeRevBeforeRefresh = await coord.catalog().publicationRevision
        XCTAssertEqual(activeRevBeforeRefresh, 5)
        XCTAssertEqual(try XCTUnwrap(PriceStore(context: reopened.mainContext).record(forKey: p5Key)).isInvalidated, false)

        if pendingOffline {
            ShardedV2MockURLProtocol.handler = { _ in (503, [:], []) }
            await bound.refreshCatalogsAtLaunch()
            let result = await coord.reconcilePendingActivation()
            XCTAssertEqual(result, .pendingActivation(revision: 6))
            let live = await coord.catalog()
            XCTAssertEqual(live.publicationRevision, 5)
            XCTAssertNotNil(live.printingByID[p5UUID])
            let stored = try XCTUnwrap(PriceStore(context: ModelContext(reopened)).record(forKey: p5Key))
            XCTAssertFalse(stored.isInvalidated)
            return
        }

        // A newly fetched rev 6 must pass the same v1 identity checks.
        var badR6Obj = r2Obj
        badR6Obj["capturedAt"] = "2026-10-26T21:00:00Z"
        badR6Obj["generation"] = "yugioh-en-bad-r6-drops-p5"
        let badR6Sharded = try ShardedV2TestFixture.shardV1Seed(
            try JSONSerialization.data(withJSONObject: badR6Obj, options: [.sortedKeys]),
            revision: 6,
            privateKey: priv,
            legacyV1AnchorSHA256: v1AnchorSHA,
            parentRevision: 2,
            parentManifestSHA256: r2Sharded.manifest.manifestEnvelopeSHA256
        )
        await server.publish(badR6Sharded.hosted, etag: "\"bad-r6\"")
        let badRes = await coord.refresh(force: true)
        if case .rejected = badRes {} else { XCTFail("Expected rejection of rev 6 dropping v1 rev 5 printing, got \(badRes)") }
        let activeAfterBadR6 = await coord.catalog()
        XCTAssertEqual(activeAfterBadR6.publicationRevision, 5)
        XCTAssertNotNil(activeAfterBadR6.printingByID[p5UUID])
        XCTAssertEqual(try XCTUnwrap(PriceStore(context: reopened.mainContext).record(forKey: p5Key)).isInvalidated, false)

        // Valid v2 rev 6 anchored to v1 rev 5 preserving P5 activates cleanly and preserves P5's price.
        let p6UUID = UUID()
        var goodR6Obj = r5Obj
        goodR6Obj["capturedAt"] = "2026-10-26T21:00:00Z"
        goodR6Obj["generation"] = "yugioh-en-good-r6-from-v1"
        var p6Row = printings[0]
        p6Row["id"] = p6UUID.uuidString.lowercased()
        p6Row["c"] = "V5ST-EN002"
        p6Row["g"] = 445005
        p6Row["p"] = 4450052
        goodR6Obj["printings"] = printings + [p6Row]
        let goodR6Sharded = try ShardedV2TestFixture.shardV1Seed(
            try JSONSerialization.data(withJSONObject: goodR6Obj, options: [.sortedKeys]),
            revision: 6,
            privateKey: priv,
            legacyV1AnchorSHA256: r5SHA
        )
        await server.publish(goodR6Sharded.hosted, etag: "\"good-r6\"")
        let goodRes = await coord.refresh(force: true)
        XCTAssertEqual(goodRes, .activated(revision: 6, previousRevision: nil))
        let activeAfterGoodR6 = await coord.catalog()
        XCTAssertNotNil(activeAfterGoodR6.printingByID[p5UUID])
        XCTAssertNotNil(activeAfterGoodR6.printingByID[p6UUID])
        XCTAssertEqual(try XCTUnwrap(PriceStore(context: reopened.mainContext).record(forKey: p5Key)).isInvalidated, false)
    }

    @MainActor
    func testApprovedSameSnapshotCorrectionWithChangedGenerationActivatesInV2() async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        v1Obj["policyVersion"] = YuGiOhReleaseWire.policy
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1AnchorSHA = CatalogChannelWire.sha256Hex(v1Bytes)

        var r1Obj = v1Obj
        r1Obj["capturedAt"] = "2026-10-21T21:00:00Z"
        r1Obj["generation"] = "yugioh-en-same-snap-1"
        let (priv, pub) = try ShardedV2TestFixture.keys()
        let r1Sharded = try ShardedV2TestFixture.shardV1Seed(
            try JSONSerialization.data(withJSONObject: r1Obj, options: [.sortedKeys]),
            revision: 1,
            privateKey: priv,
            legacyV1AnchorSHA256: v1AnchorSHA
        )

        // Same capturedAt as rev 1, new generation & added printing -> approved same-snapshot correction!
        var r2Obj = r1Obj
        r2Obj["generation"] = "yugioh-en-same-snap-2"
        var sets = try XCTUnwrap(r2Obj["sets"] as? [[String: Any]])
        var set2 = sets[0]
        set2["g"] = 665002
        set2["n"] = "Same Snapshot Set"
        set2["a"] = "SMS2"
        sets.append(set2)
        r2Obj["sets"] = sets
        var printings = try XCTUnwrap(r2Obj["printings"] as? [[String: Any]])
        var extraRow = printings[0]
        extraRow["id"] = UUID().uuidString.lowercased()
        extraRow["c"] = "SMS2-EN001"
        extraRow["g"] = 665002
        extraRow["p"] = 6650021
        r2Obj["printings"] = printings + [extraRow]
        let r2Sharded = try ShardedV2TestFixture.shardV1Seed(
            try JSONSerialization.data(withJSONObject: r2Obj, options: [.sortedKeys]),
            revision: 2,
            privateKey: priv,
            legacyV1AnchorSHA256: v1AnchorSHA,
            parentRevision: 1,
            parentManifestSHA256: r1Sharded.manifest.manifestEnvelopeSHA256
        )

        let server = ShardedV2MockServer()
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

        let coord = YuGiOhCatalogV2Coordinator(
            rootURL: root.appendingPathComponent("same-snap-ch"),
            endpoint: ShardedV2TestFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1AnchorSHA,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: root.appendingPathComponent("same-snap-shards"), safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        )
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, isStoredInMemoryOnly: true)]
        )
        let runtime = YuGiOhGameRuntime(catalog: v1Catalog, activationSourceOverride: coord).runtime
        _ = try await CardGameRuntimeContainer(runtimes: [runtime]).bound(to: container)

        await server.publish(r1Sharded.hosted, etag: "\"r1\"")
        let act1 = await coord.refresh(force: true)
        XCTAssertEqual(act1, .activated(revision: 1, previousRevision: nil))

        await server.publish(r2Sharded.hosted, etag: "\"r2\"")
        let act2 = await coord.refresh(force: true)
        XCTAssertEqual(act2, .activated(revision: 2, previousRevision: 1))
        let postR2 = await coord.catalog()
        XCTAssertEqual(postR2.generation, "yugioh-en-same-snap-2")
        XCTAssertNotNil(postR2.setsByGroupID[665002])
    }
}
