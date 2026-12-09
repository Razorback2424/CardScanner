import CryptoKit
import Foundation
import XCTest
@testable import TradingCardScanner

private final class ChannelV2URLProtocol: URLProtocol {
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

private enum ChannelV2Fixture {
    static func rfc8032Keys() throws -> (privateKey: Curve25519.Signing.PrivateKey, publicKey: Curve25519.Signing.PublicKey) {
        let privHex = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
        let privData = hexData(privHex)
        let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: privData)
        return (privateKey, privateKey.publicKey)
    }

    static func hexData(_ hex: String) -> Data {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return Data(bytes)
    }

    static func makeShard(id: String, kind: CatalogShardKind, partitionKey: String? = nil, body: Data) -> (entry: CatalogShardEntry, bytes: Data) {
        let sha = CatalogChannelWire.sha256Hex(body)
        let entry = CatalogShardEntry(
            id: id,
            kind: kind,
            path: "yugioh/v2/shards/\(sha).json",
            sha256: sha,
            bytes: body.count,
            partitionKey: partitionKey
        )
        return (entry, body)
    }

    static func signedManifestAndPointer(
        revision: Int,
        shards: [CatalogShardEntry],
        keyID: String = "yugioh-production-k1",
        privateKey: Curve25519.Signing.PrivateKey,
        status: CatalogChannelPublicationState = .approved,
        reviewID: String? = "review-1",
        parentRevision: Int? = nil,
        parentManifestSHA256: String? = nil,
        checkpointBaseSHA256: String? = nil,
        legacyV1AnchorSHA256: String? = nil,
        ancestors: [String: String]? = nil,
        timestamp: String = "2026-10-20T00:00:00Z"
    ) throws -> (pointerBytes: Data, manifestBytes: Data, pointer: CatalogPointerPayload, manifest: CatalogManifestPayload) {
        let sortedShards = shards.sorted { ($0.kind.sortOrder, $0.id) < ($1.kind.sortOrder, $1.id) }
        let total = sortedShards.reduce(0) { $0 + $1.bytes }
        let manifest = CatalogManifestPayload(
            schemaVersion: 2,
            game: "yugioh",
            revision: revision,
            status: status.rawValue,
            generation: "yugioh-en-test-\(revision)",
            policyVersion: "yugioh-provider-membership-v1-2026-10-21",
            capturedAt: timestamp,
            totalShardBytes: total,
            summary: ["sets": .int(1), "printings": .int(sortedShards.count)],
            shards: sortedShards,
            reviewID: reviewID,
            parentRevision: parentRevision,
            parentManifestSHA256: parentManifestSHA256,
            checkpointBaseSHA256: checkpointBaseSHA256,
            legacyV1AnchorSHA256: legacyV1AnchorSHA256,
            ancestors: ancestors
        )
        let manifestCanonical = try CatalogChannelWire.canonicalJSONData(manifest)
        let manifestBytes = try CatalogChannelWire.signEnvelope(payload: manifestCanonical, keyID: keyID, privateKey: privateKey)
        let manifestDigest = CatalogChannelWire.sha256Hex(manifestBytes)
        let pointer = CatalogPointerPayload(
            schemaVersion: 2,
            game: "yugioh",
            revision: revision,
            status: status.rawValue,
            generation: manifest.generation,
            policyVersion: manifest.policyVersion,
            publishedAt: timestamp,
            manifestPath: "yugioh/v2/manifests/\(manifestDigest).json",
            manifestSHA256: manifestDigest,
            manifestBytes: manifestBytes.count,
            parentRevision: parentRevision,
            parentManifestSHA256: parentManifestSHA256,
            reviewID: reviewID
        )
        let pointerCanonical = try CatalogChannelWire.canonicalJSONData(pointer)
        let pointerBytes = try CatalogChannelWire.signEnvelope(payload: pointerCanonical, keyID: keyID, privateKey: privateKey)
        return (pointerBytes, manifestBytes, pointer, manifest)
    }
}

final class CatalogChannelWireTests: XCTestCase {
    private let referenceNow = ISO8601DateFormatter().date(from: "2026-10-20T01:00:00Z")!

    func testVerifySignedPointerAndManifestRoundTrip() throws {
        let (priv, pub) = try ChannelV2Fixture.rfc8032Keys()
        let meta = ChannelV2Fixture.makeShard(id: "meta", kind: .metadata, body: Data("{\"v\":1}".utf8))
        let set = ChannelV2Fixture.makeShard(id: "set:1", kind: .set, partitionKey: "1", body: Data("{\"rows\":[]}".utf8))
        let bundle = try ChannelV2Fixture.signedManifestAndPointer(
            revision: 1,
            shards: [set.entry, meta.entry],
            keyID: "yugioh-production-k1",
            privateKey: priv
        )
        let keys = ["yugioh-production-k1": pub]
        let verifiedPointer = try CatalogChannelWire.verifyPointerEnvelope(
            bundle.pointerBytes,
            expectedGame: "yugioh",
            keys: keys,
            requireProductionKey: true,
            now: referenceNow
        )
        let verifiedManifest = try CatalogChannelWire.verifyManifestEnvelope(
            bundle.manifestBytes,
            pointer: verifiedPointer.payload,
            expectedGame: "yugioh",
            keys: keys,
            requireProductionKey: true,
            now: referenceNow
        )
        XCTAssertEqual(verifiedManifest.payload.revision, 1)
        XCTAssertEqual(verifiedManifest.payload.shards.map(\.id), ["meta", "set:1"])
    }

    func testRejectsUnknownKeysNonCanonicalBase64URLAndUntrustedKeys() throws {
        let (priv, pub) = try ChannelV2Fixture.rfc8032Keys()
        let meta = ChannelV2Fixture.makeShard(id: "meta", kind: .metadata, body: Data("{\"v\":1}".utf8))
        let bundle = try ChannelV2Fixture.signedManifestAndPointer(
            revision: 1,
            shards: [meta.entry],
            keyID: "yugioh-fixture",
            privateKey: priv
        )
        // Production key enforcement rejects non-production fixture keyID.
        XCTAssertThrowsError(try CatalogChannelWire.verifyPointerEnvelope(
            bundle.pointerBytes,
            expectedGame: "yugioh",
            keys: ["yugioh-fixture": pub],
            requireProductionKey: true,
            now: referenceNow
        )) { error in
            XCTAssertEqual(error as? CatalogChannelWireError, .untrustedKeyID("yugioh-fixture"))
        }

        // Unknown key inside envelope fails closed.
        var envelopeObj = try JSONSerialization.jsonObject(with: bundle.pointerBytes) as! [String: Any]
        envelopeObj["extra"] = "surprise"
        let withExtraEnvelope = try JSONSerialization.data(withJSONObject: envelopeObj)
        XCTAssertThrowsError(try CatalogChannelWire.verifyPointerEnvelope(
            withExtraEnvelope,
            expectedGame: "yugioh",
            keys: ["yugioh-fixture": pub],
            requireProductionKey: false,
            now: referenceNow
        )) { error in
            XCTAssertEqual(error as? CatalogChannelWireError, .unsupportedKeys(["extra"]))
        }

        // Non-canonical base64url trailing bits are rejected.
        var badB64Obj = try JSONSerialization.jsonObject(with: bundle.pointerBytes) as! [String: Any]
        badB64Obj["payload"] = (badB64Obj["payload"] as! String) + "="
        let nonCanonicalBytes = try JSONSerialization.data(withJSONObject: badB64Obj)
        XCTAssertThrowsError(try CatalogChannelWire.verifyPointerEnvelope(
            nonCanonicalBytes,
            expectedGame: "yugioh",
            keys: ["yugioh-fixture": pub],
            requireProductionKey: false,
            now: referenceNow
        )) { error in
            XCTAssertEqual(error as? CatalogChannelWireError, .invalidBase64URL)
        }

        // Unknown key inside signed pointer payload fails closed.
        var ptrObj = try JSONSerialization.jsonObject(
            with: CatalogChannelWire.canonicalJSONData(bundle.pointer)
        ) as! [String: Any]
        ptrObj["injected"] = 1
        let badPayload = try JSONSerialization.data(withJSONObject: ptrObj, options: [.sortedKeys])
        let badPointerEnvelope = try CatalogChannelWire.signEnvelope(
            payload: badPayload,
            keyID: "yugioh-fixture",
            privateKey: priv
        )
        XCTAssertThrowsError(try CatalogChannelWire.verifyPointerEnvelope(
            badPointerEnvelope,
            expectedGame: "yugioh",
            keys: ["yugioh-fixture": pub],
            requireProductionKey: false,
            now: referenceNow
        )) { error in
            XCTAssertEqual(error as? CatalogChannelWireError, .unsupportedKeys(["injected"]))
        }
    }

    func testRejectsOversizedInputsBeforeDecodingAndValidatesAncestryAndPair() throws {
        let (priv, pub) = try ChannelV2Fixture.rfc8032Keys()
        let limits = CatalogV2Limits(
            maximumPointerBytes: 512,
            maximumManifestBytes: 4_096,
            maximumShardBytes: 1_024,
            maximumShardCount: 16,
            maximumTotalCatalogBytes: 8_192,
            maximumAncestors: 2
        )
        let meta = ChannelV2Fixture.makeShard(id: "meta", kind: .metadata, body: Data("{\"v\":1}".utf8))
        let oversized = Data("{\"not_even_valid_json\":".utf8) + Data(repeating: 0x20, count: 600)
        XCTAssertThrowsError(try CatalogChannelWire.verifyPointerEnvelope(
            oversized,
            expectedGame: "yugioh",
            keys: ["yugioh-production-k1": pub],
            limits: limits,
            now: referenceNow
        )) { error in
            guard case .oversized = error as? CatalogChannelWireError else {
                return XCTFail("Expected .oversized, got \(error)")
            }
        }

        // Bounded ancestors limit enforced.
        let bundleTooManyAncestors = try ChannelV2Fixture.signedManifestAndPointer(
            revision: 5,
            shards: [meta.entry],
            privateKey: priv,
            parentRevision: 4,
            parentManifestSHA256: String(repeating: "a", count: 64),
            ancestors: [
                "1": String(repeating: "1", count: 64),
                "2": String(repeating: "2", count: 64),
                "4": String(repeating: "a", count: 64),
            ]
        )
        XCTAssertThrowsError(try CatalogChannelWire.verifyManifestEnvelope(
            bundleTooManyAncestors.manifestBytes,
            expectedGame: "yugioh",
            keys: ["yugioh-production-k1": pub],
            limits: limits,
            now: referenceNow
        ))

        // Valid ancestry and checkpoint checks.
        let bundleRev1 = try ChannelV2Fixture.signedManifestAndPointer(revision: 1, shards: [meta.entry], privateKey: priv)
        let verifiedRev1 = try CatalogChannelWire.verifyManifestEnvelope(
            bundleRev1.manifestBytes,
            expectedGame: "yugioh",
            keys: ["yugioh-production-k1": pub],
            now: referenceNow
        )

        // Finding 1 regression: unanchored approved hosted release must NEVER be installed,
        // whether the client has a bundled anchor, legacy anchor, or no anchors at all.
        let unanchored = try ChannelV2Fixture.signedManifestAndPointer(revision: 2, shards: [meta.entry], privateKey: priv)
        let verifiedUnanchored = try CatalogChannelWire.verifyManifestEnvelope(
            unanchored.manifestBytes,
            expectedGame: "yugioh",
            keys: ["yugioh-production-k1": pub],
            now: referenceNow
        )
        XCTAssertFalse(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedUnanchored,
            activeRevision: nil,
            activeManifestSHA256: nil,
            bundledAnchorSHA256: verifiedRev1.manifestEnvelopeSHA256
        ))
        XCTAssertFalse(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedUnanchored,
            activeRevision: nil,
            activeManifestSHA256: nil,
            bundledAnchorSHA256: nil,
            legacyV1AnchorSHA256: String(repeating: "c", count: 64)
        ))
        XCTAssertFalse(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedUnanchored,
            activeRevision: nil,
            activeManifestSHA256: nil,
            bundledAnchorSHA256: nil,
            legacyV1AnchorSHA256: nil
        ))

        // Valid first install from bundled checkpoint and v1 -> v2 migration with legacy anchor.
        let bundleFirstFromBundled = try ChannelV2Fixture.signedManifestAndPointer(
            revision: 2,
            shards: [meta.entry],
            privateKey: priv,
            checkpointBaseSHA256: verifiedRev1.manifestEnvelopeSHA256
        )
        let verifiedFirstFromBundled = try CatalogChannelWire.verifyManifestEnvelope(
            bundleFirstFromBundled.manifestBytes,
            expectedGame: "yugioh",
            keys: ["yugioh-production-k1": pub],
            now: referenceNow
        )
        XCTAssertTrue(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedFirstFromBundled,
            activeRevision: nil,
            activeManifestSHA256: nil,
            bundledAnchorSHA256: verifiedRev1.manifestEnvelopeSHA256
        ))
        XCTAssertFalse(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedFirstFromBundled,
            activeRevision: nil,
            activeManifestSHA256: nil,
            bundledAnchorSHA256: String(repeating: "e", count: 64)
        ))

        let legacyAnchor = String(repeating: "d", count: 64)
        let bundleV1Migration = try ChannelV2Fixture.signedManifestAndPointer(
            revision: 2,
            shards: [meta.entry],
            privateKey: priv,
            legacyV1AnchorSHA256: legacyAnchor
        )
        let verifiedV1Migration = try CatalogChannelWire.verifyManifestEnvelope(
            bundleV1Migration.manifestBytes,
            expectedGame: "yugioh",
            keys: ["yugioh-production-k1": pub],
            now: referenceNow
        )
        XCTAssertTrue(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedV1Migration,
            activeRevision: nil,
            activeManifestSHA256: nil,
            bundledAnchorSHA256: nil,
            legacyV1AnchorSHA256: legacyAnchor
        ))
        XCTAssertFalse(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedV1Migration,
            activeRevision: nil,
            activeManifestSHA256: nil,
            bundledAnchorSHA256: nil,
            legacyV1AnchorSHA256: String(repeating: "0", count: 64)
        ))

        let bundleRev3 = try ChannelV2Fixture.signedManifestAndPointer(
            revision: 3,
            shards: [meta.entry],
            privateKey: priv,
            parentRevision: 2,
            parentManifestSHA256: String(repeating: "b", count: 64),
            checkpointBaseSHA256: verifiedRev1.manifestEnvelopeSHA256,
            ancestors: [
                "1": verifiedRev1.manifestEnvelopeSHA256,
                "2": String(repeating: "b", count: 64),
            ]
        )
        let verifiedRev3 = try CatalogChannelWire.verifyManifestEnvelope(
            bundleRev3.manifestBytes,
            expectedGame: "yugioh",
            keys: ["yugioh-production-k1": pub],
            now: referenceNow
        )
        XCTAssertTrue(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedRev3,
            activeRevision: 1,
            activeManifestSHA256: verifiedRev1.manifestEnvelopeSHA256,
            bundledAnchorSHA256: nil
        ))
        XCTAssertFalse(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedRev3,
            activeRevision: 1,
            activeManifestSHA256: String(repeating: "f", count: 64),
            bundledAnchorSHA256: nil
        ))
        XCTAssertTrue(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedRev3,
            activeRevision: nil,
            activeManifestSHA256: nil,
            bundledAnchorSHA256: verifiedRev1.manifestEnvelopeSHA256
        ))
        // Same-revision recovery requires matching active manifest hash.
        XCTAssertTrue(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedRev3,
            activeRevision: 3,
            activeManifestSHA256: verifiedRev3.manifestEnvelopeSHA256,
            bundledAnchorSHA256: nil
        ))
        XCTAssertFalse(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedRev3,
            activeRevision: 3,
            activeManifestSHA256: String(repeating: "9", count: 64),
            bundledAnchorSHA256: nil
        ))
        // Incomplete active metadata fails closed.
        XCTAssertFalse(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedRev3,
            activeRevision: 1,
            activeManifestSHA256: nil,
            bundledAnchorSHA256: verifiedRev1.manifestEnvelopeSHA256
        ))
        // Anti-rollback: cannot install rev1 when rev3 is active.
        XCTAssertFalse(CatalogChannelWire.canInstallFromAncestry(
            manifest: verifiedRev1,
            activeRevision: 3,
            activeManifestSHA256: verifiedRev3.manifestEnvelopeSHA256,
            bundledAnchorSHA256: nil
        ))
        // Pointer/manifest pair mismatch fails.
        XCTAssertThrowsError(try CatalogChannelWire.verifyManifestEnvelope(
            bundleRev1.manifestBytes,
            pointer: bundleRev3.pointer,
            expectedGame: "yugioh",
            keys: ["yugioh-production-k1": pub],
            now: referenceNow
        ))
    }
}

final class BoundedCatalogDownloaderTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("BoundedDownloader-\(UUID())")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        ChannelV2URLProtocol.handler = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func configuration() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ChannelV2URLProtocol.self]
        return cfg
    }

    func testDownloadToFileStreamsVerifiesSHA256AndCleansUpOnMismatch() async throws {
        let payload = Data("{\"shard\":\"verified-content\"}".utf8)
        let digest = CatalogChannelWire.sha256Hex(payload)
        let half = payload.count / 2
        ChannelV2URLProtocol.handler = { _ in
            (200, [:], [payload.prefix(half), payload.dropFirst(half)])
        }

        let destination = root.appendingPathComponent("shards/\(digest).json")
        let req = URLRequest(url: URL(string: "https://catalog.invalid/yugioh/v2/shards/\(digest).json")!)
        let result = try await BoundedCatalogDownloader.downloadToFile(
            req,
            destination: destination,
            configuration: configuration(),
            maximumBytes: 1_024,
            expectedSHA256: digest,
            expectedBytes: payload.count
        )
        XCTAssertEqual(result.byteCount, payload.count)
        XCTAssertEqual(result.sha256, digest)
        XCTAssertEqual(try Data(contentsOf: destination), payload)

        // Digest mismatch rejects and leaves no destination or temp files behind.
        let badDest = root.appendingPathComponent("shards/bad.json")
        do {
            _ = try await BoundedCatalogDownloader.downloadToFile(
                req,
                destination: badDest,
                configuration: configuration(),
                maximumBytes: 1_024,
                expectedSHA256: String(repeating: "0", count: 64),
                expectedBytes: payload.count
            )
            XCTFail("Expected digest mismatch")
        } catch let BoundedCatalogDownloaderError.digestMismatch(expected, actual) {
            XCTAssertEqual(expected, String(repeating: "0", count: 64))
            XCTAssertEqual(actual, digest)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: badDest.path))
        let leftovers = (try? FileManager.default.contentsOfDirectory(at: badDest.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        XCTAssertFalse(leftovers.contains { $0.lastPathComponent.hasPrefix(".download-") })
    }

    func testLegacySignedCatalogUpdateClientPreservesRetryAndConditionalStateBehavior() async throws {
        struct Envelope: Codable, Sendable { let revision: Int }
        var attempts = 0
        ChannelV2URLProtocol.handler = { req in
            attempts += 1
            if attempts == 1 { return (503, [:], []) }
            if req.value(forHTTPHeaderField: "If-None-Match") == "\"rev-3\"" {
                return (304, ["ETag": "\"rev-3\""], [])
            }
            return (200, ["ETag": "\"rev-3\""], [Data("{\"revision\":3}".utf8)])
        }
        let client = try SignedCatalogUpdateClient<Envelope>(
            endpoint: URL(string: "https://fixture.invalid/yugioh/v1/current.json")!,
            configuration: configuration(),
            maximumBytes: 1_024
        )
        // Retries transient 503 and stores ETag on 200.
        guard case .fetched(let env) = try await client.fetch() else { return XCTFail() }
        XCTAssertEqual(env.revision, 3)
        XCTAssertEqual(attempts, 2)
        let headers = await client.conditionalHeaders()
        XCTAssertEqual(headers.etag, "\"rev-3\"")

        // Sends If-None-Match and returns .notModified on 304.
        guard case .notModified = try await client.fetch() else { return XCTFail() }

        // 404 is rejected without corrupting prior ETag.
        ChannelV2URLProtocol.handler = { _ in (404, [:], []) }
        do { _ = try await client.fetch(); XCTFail() } catch SignedCatalogUpdateError.badResponse(404) {}
        let preserved = await client.conditionalHeaders()
        XCTAssertEqual(preserved.etag, "\"rev-3\"")
    }

    func testDownloadToFileReportsHTTPStatusBeforePayloadLimitForOversizedErrorPages() async throws {
        let req = URLRequest(url: URL(string: "https://catalog.invalid/yugioh/v2/shards/small.json")!)

        // Advertised Content-Length larger than expectedBytes on HTTP 404 -> badResponse(404), not payloadTooLarge.
        let dest404 = root.appendingPathComponent("shards/404.json")
        let errorPage = Data(repeating: 0x41, count: 2_048)
        ChannelV2URLProtocol.handler = { _ in
            (404, ["Content-Length": "\(errorPage.count)"], [errorPage])
        }
        do {
            _ = try await BoundedCatalogDownloader.downloadToFile(
                req,
                destination: dest404,
                configuration: configuration(),
                maximumBytes: 128,
                expectedSHA256: String(repeating: "a", count: 64),
                expectedBytes: 128
            )
            XCTFail("Expected badResponse(404)")
        } catch SignedCatalogUpdateError.badResponse(404) {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest404.path))

        // Chunked HTTP 503 without Content-Length exceeding expectedBytes -> badResponse(503).
        let dest503 = root.appendingPathComponent("shards/503.json")
        ChannelV2URLProtocol.handler = { _ in
            (503, [:], [Data(repeating: 0x42, count: 256), Data(repeating: 0x43, count: 256)])
        }
        do {
            _ = try await BoundedCatalogDownloader.downloadToFile(
                req,
                destination: dest503,
                configuration: configuration(),
                maximumBytes: 128,
                expectedSHA256: String(repeating: "b", count: 64),
                expectedBytes: 128
            )
            XCTFail("Expected badResponse(503)")
        } catch SignedCatalogUpdateError.badResponse(503) {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest503.path))

        let leftovers = (try? FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("shards"),
            includingPropertiesForKeys: nil
        )) ?? []
        XCTAssertFalse(leftovers.contains { $0.lastPathComponent.hasPrefix(".download-") })
    }
}

final class CatalogShardStoreTests: XCTestCase {
    private actor DownloadProbe {
        private(set) var ids: [String] = []
        private var active = 0
        private(set) var peak = 0

        func begin(_ id: String) {
            ids.append(id)
            active += 1
            peak = max(active, peak)
        }

        func end() { active -= 1 }
    }

    private var root: URL!
    private let referenceNow = ISO8601DateFormatter().date(from: "2026-10-20T01:00:00Z")!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ShardStore-\(UUID())")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func testBackupExclusionDiskSpaceCheckResumableStagingAndCorruptRepair() async throws {
        let (priv, pub) = try ChannelV2Fixture.rfc8032Keys()
        let meta = ChannelV2Fixture.makeShard(id: "meta", kind: .metadata, body: Data("{\"meta\":true}".utf8))
        let setA = ChannelV2Fixture.makeShard(id: "set:1", kind: .set, partitionKey: "1", body: Data("{\"set\":1}".utf8))
        let bundle = try ChannelV2Fixture.signedManifestAndPointer(revision: 1, shards: [meta.entry, setA.entry], privateKey: priv)
        let verifiedManifest = try CatalogChannelWire.verifyManifestEnvelope(
            bundle.manifestBytes,
            expectedGame: "yugioh",
            keys: ["yugioh-production-k1": pub],
            now: referenceNow
        )

        // Low disk space fails BEFORE downloading any shard.
        var fetchCalls = 0
        let lowSpaceStore = CatalogShardStore(
            rootURL: root.appendingPathComponent("low-disk"),
            safetyMarginBytes: 1_000,
            freeDiskSpaceBytes: { _ in 500 }
        )
        do {
            _ = try await lowSpaceStore.stage(manifest: verifiedManifest) { _, _ in
                fetchCalls += 1
                XCTFail("Fetcher must not be called when free disk space is insufficient")
                throw SignedCatalogUpdateError.invalidResponse
            }
            XCTFail("Expected insufficientDiskSpace")
        } catch CatalogShardStoreError.insufficientDiskSpace {}
        XCTAssertEqual(fetchCalls, 0)

        // Normal staging succeeds, sets isExcludedFromBackup, and resumes / repairs corrupt shards.
        let bytesByID: [String: Data] = ["meta": meta.bytes, "set:1": setA.bytes]
        let store = CatalogShardStore(
            rootURL: root,
            safetyMarginBytes: 1_024,
            freeDiskSpaceBytes: { _ in 100 * 1_024 * 1_024 }
        )
        let initialDownloads = DownloadProbe()
        let initial = try await store.stage(manifest: verifiedManifest) { entry, dest in
            await initialDownloads.begin(entry.id)
            let data = bytesByID[entry.id]!
            try data.write(to: dest, options: .atomic)
            return DownloadedCatalogFile(
                url: dest,
                byteCount: data.count,
                sha256: CatalogChannelWire.sha256Hex(data),
                response: HTTPURLResponse(url: URL(string: "https://catalog.invalid/\(entry.path)")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )
        }
        let downloadedIDs = await initialDownloads.ids
        XCTAssertEqual(Set(downloadedIDs), ["meta", "set:1"])
        XCTAssertEqual(initial.reusedShardCount, 0)
        XCTAssertEqual(initial.downloadedShardCount, 2)
        XCTAssertEqual(initial.repairedShardCount, 0)

        let rootBackupValues = try root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(rootBackupValues.isExcludedFromBackup, true)

        // Corrupt set:1 on disk while leaving meta intact -> stage reuses meta and repairs set:1.
        let corruptShardURL = try await store.shardFileURL(sha256: setA.entry.sha256)
        try Data("CORRUPT".utf8).write(to: corruptShardURL, options: .atomic)
        let corruptManifestURL = try await store.manifestFileURL(sha256: verifiedManifest.manifestEnvelopeSHA256)
        try Data("CORRUPT-MANIFEST".utf8).write(to: corruptManifestURL, options: .atomic)

        let repairedDownloads = DownloadProbe()
        let repaired = try await store.stage(manifest: verifiedManifest) { entry, dest in
            await repairedDownloads.begin(entry.id)
            let data = bytesByID[entry.id]!
            try data.write(to: dest, options: .atomic)
            return DownloadedCatalogFile(
                url: dest,
                byteCount: data.count,
                sha256: CatalogChannelWire.sha256Hex(data),
                response: HTTPURLResponse(url: URL(string: "https://catalog.invalid/\(entry.path)")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )
        }
        let repairedIDs = await repairedDownloads.ids
        XCTAssertEqual(repairedIDs, ["set:1"], "Only corrupted shard is redownloaded; intact meta shard is reused")
        XCTAssertEqual(repaired.reusedShardCount, 1)
        XCTAssertEqual(repaired.downloadedShardCount, 1)
        XCTAssertEqual(repaired.repairedShardCount, 1)
        let loadedShard = try await store.readVerifiedShard(entry: setA.entry)
        XCTAssertEqual(loadedShard, setA.bytes)
        let loadedManifest = try await store.readVerifiedManifest(
            sha256: verifiedManifest.manifestEnvelopeSHA256,
            maximumBytes: 1_024 * 1_024
        )
        XCTAssertEqual(loadedManifest, bundle.manifestBytes)
    }

    func testDownloadsOverlapWithBoundedConcurrency() async throws {
        let (priv, pub) = try ChannelV2Fixture.rfc8032Keys()
        let shards = (1...12).map { index in
            ChannelV2Fixture.makeShard(id: "set:\(index)", kind: .set, partitionKey: String(index),
                                       body: Data("{\"set\":\(index)}".utf8))
        }
        let bytesByID = Dictionary(uniqueKeysWithValues: shards.map { ($0.entry.id, $0.bytes) })
        let bundle = try ChannelV2Fixture.signedManifestAndPointer(revision: 1, shards: shards.map(\.entry), privateKey: priv)
        let manifest = try CatalogChannelWire.verifyManifestEnvelope(bundle.manifestBytes, expectedGame: "yugioh",
            keys: ["yugioh-production-k1": pub], now: referenceNow)
        let store = CatalogShardStore(rootURL: root, safetyMarginBytes: 0, freeDiskSpaceBytes: { _ in 1_000_000 })
        let probe = DownloadProbe()
        let started = ContinuousClock.now
        let staged = try await store.stage(manifest: manifest) { entry, destination in
            await probe.begin(entry.id)
            try await Task.sleep(for: .milliseconds(50))
            await probe.end()
            let data = try XCTUnwrap(bytesByID[entry.id])
            try data.write(to: destination)
            let response = try XCTUnwrap(HTTPURLResponse(url: URL(string: "https://catalog.invalid/\(entry.path)")!,
                statusCode: 200, httpVersion: nil, headerFields: nil))
            return DownloadedCatalogFile(url: destination, byteCount: data.count,
                sha256: CatalogChannelWire.sha256Hex(data), response: response)
        }
        let peak = await probe.peak
        print("Shard staging: \(staged.downloadedShardCount) shards, peak \(peak), elapsed \(started.duration(to: .now))")
        XCTAssertEqual(staged.downloadedShardCount, shards.count)
        XCTAssertGreaterThan(peak, 1)
        XCTAssertLessThanOrEqual(peak, 4)
    }

    func testGarbageCollectionProtectsActiveReaderAndStagingPins() async throws {
        let (priv, pub) = try ChannelV2Fixture.rfc8032Keys()
        let sharedMeta = ChannelV2Fixture.makeShard(id: "meta", kind: .metadata, body: Data("{\"shared\":1}".utf8))
        let oldShard = ChannelV2Fixture.makeShard(id: "set:old", kind: .set, partitionKey: "old", body: Data("{\"old\":1}".utf8))
        let activeShard = ChannelV2Fixture.makeShard(id: "set:cur", kind: .set, partitionKey: "cur", body: Data("{\"cur\":1}".utf8))
        let readerShard = ChannelV2Fixture.makeShard(id: "set:read", kind: .set, partitionKey: "read", body: Data("{\"read\":1}".utf8))

        let oldBundle = try ChannelV2Fixture.signedManifestAndPointer(revision: 1, shards: [sharedMeta.entry, oldShard.entry], privateKey: priv)
        let readerBundle = try ChannelV2Fixture.signedManifestAndPointer(revision: 2, shards: [sharedMeta.entry, readerShard.entry], privateKey: priv)
        let activeBundle = try ChannelV2Fixture.signedManifestAndPointer(revision: 3, shards: [sharedMeta.entry, activeShard.entry], privateKey: priv)

        let keys = ["yugioh-production-k1": pub]
        let m1 = try CatalogChannelWire.verifyManifestEnvelope(oldBundle.manifestBytes, expectedGame: "yugioh", keys: keys, now: referenceNow)
        let m2 = try CatalogChannelWire.verifyManifestEnvelope(readerBundle.manifestBytes, expectedGame: "yugioh", keys: keys, now: referenceNow)
        let m3 = try CatalogChannelWire.verifyManifestEnvelope(activeBundle.manifestBytes, expectedGame: "yugioh", keys: keys, now: referenceNow)

        let allData: [String: Data] = [
            "meta": sharedMeta.bytes,
            "set:old": oldShard.bytes,
            "set:cur": activeShard.bytes,
            "set:read": readerShard.bytes,
        ]
        let store = CatalogShardStore(rootURL: root, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        for manifest in [m1, m2, m3] {
            let staged = try await store.stage(manifest: manifest) { entry, dest in
                let data = allData[entry.id]!
                try data.write(to: dest, options: .atomic)
                return DownloadedCatalogFile(
                    url: dest,
                    byteCount: data.count,
                    sha256: CatalogChannelWire.sha256Hex(data),
                    response: HTTPURLResponse(url: URL(string: "https://catalog.invalid/\(entry.path)")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                )
            }
            await store.abandonStagedRelease(staged)
        }

        // Pin active slot (m3) + acquire reader pin for m2; leave m1 unpinned.
        await store.setPinnedActiveReleases([
            m3.manifestEnvelopeSHA256: Set(m3.payload.shards.map(\.sha256)),
        ])
        let readerToken = await store.acquireReaderPin(
            manifestSHA256: m2.manifestEnvelopeSHA256,
            shardSHA256s: Set(m2.payload.shards.map(\.sha256))
        )

        // Create an abandoned staging directory to confirm cleanup.
        let abandoned = await store.stagingDirectory.appendingPathComponent("99-abandoned", isDirectory: true)
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: abandoned.appendingPathComponent("partial.tmp"))

        let firstGC = await store.collectGarbage()
        XCTAssertEqual(firstGC.removedManifestCount, 1)
        XCTAssertEqual(firstGC.removedShardCount, 1)
        XCTAssertEqual(firstGC.removedStagingDirectoryCount, 1)

        // Old unpinned artifacts removed; active & reader-pinned artifacts preserved.
        let oldPath = try await store.shardFileURL(sha256: oldShard.entry.sha256).path
        let readerPath = try await store.shardFileURL(sha256: readerShard.entry.sha256).path
        let activePath = try await store.shardFileURL(sha256: activeShard.entry.sha256).path
        let metaPath = try await store.shardFileURL(sha256: sharedMeta.entry.sha256).path
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: readerPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: activePath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaPath))

        // Releasing reader pin allows GC to reclaim m2's unique manifest and shard while keeping sharedMeta & m3.
        await store.releaseReaderPin(readerToken)
        let secondGC = await store.collectGarbage()
        XCTAssertEqual(secondGC.removedManifestCount, 1)
        XCTAssertEqual(secondGC.removedShardCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: readerPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: activePath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaPath))
    }

    func testHandoffPinProtectsStagedReleaseFromGCUntilCommitOrAbandonment() async throws {
        let (priv, pub) = try ChannelV2Fixture.rfc8032Keys()
        let sharedMeta = ChannelV2Fixture.makeShard(id: "meta", kind: .metadata, body: Data("{\"shared\":1}".utf8))
        let rev1Shard = ChannelV2Fixture.makeShard(id: "set:1", kind: .set, partitionKey: "1", body: Data("{\"r\":1}".utf8))
        let rev2Shard = ChannelV2Fixture.makeShard(id: "set:2", kind: .set, partitionKey: "2", body: Data("{\"r\":2}".utf8))

        let bundle1 = try ChannelV2Fixture.signedManifestAndPointer(revision: 1, shards: [sharedMeta.entry, rev1Shard.entry], privateKey: priv)
        let bundle2 = try ChannelV2Fixture.signedManifestAndPointer(revision: 2, shards: [sharedMeta.entry, rev2Shard.entry], privateKey: priv)
        let keys = ["yugioh-production-k1": pub]
        let m1 = try CatalogChannelWire.verifyManifestEnvelope(bundle1.manifestBytes, expectedGame: "yugioh", keys: keys, now: referenceNow)
        let m2 = try CatalogChannelWire.verifyManifestEnvelope(bundle2.manifestBytes, expectedGame: "yugioh", keys: keys, now: referenceNow)

        let bytesByID: [String: Data] = ["meta": sharedMeta.bytes, "set:1": rev1Shard.bytes, "set:2": rev2Shard.bytes]
        let store = CatalogShardStore(rootURL: root, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 })
        let fetcher: @Sendable (CatalogShardEntry, URL) async throws -> DownloadedCatalogFile = { entry, dest in
            let data = bytesByID[entry.id]!
            try data.write(to: dest, options: .atomic)
            return DownloadedCatalogFile(
                url: dest,
                byteCount: data.count,
                sha256: CatalogChannelWire.sha256Hex(data),
                response: HTTPURLResponse(url: URL(string: "https://catalog.invalid/\(entry.path)")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )
        }

        let staged1 = try await store.stage(manifest: m1, fetcher: fetcher)
        await store.commitStagedRelease(staged1, activeReleases: [m1.manifestEnvelopeSHA256: Set(m1.payload.shards.map(\.sha256))])

        // Stage rev 2 while rev 1 is active, then invoke GC BEFORE activation commits.
        let staged2 = try await store.stage(manifest: m2, fetcher: fetcher)
        let gcBeforeCommit = await store.collectGarbage()
        XCTAssertEqual(gcBeforeCommit.removedManifestCount, 0)
        XCTAssertEqual(gcBeforeCommit.removedShardCount, 0)

        let rev2ShardPath = try await store.shardFileURL(sha256: rev2Shard.entry.sha256).path
        let rev2ManifestPath = try await store.manifestFileURL(sha256: m2.manifestEnvelopeSHA256).path
        XCTAssertTrue(FileManager.default.fileExists(atPath: rev2ShardPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: rev2ManifestPath))

        // Abandoning staged2 allows GC to reclaim rev 2 while rev 1 stays protected.
        await store.abandonStagedRelease(staged2)
        let gcAfterAbandon = await store.collectGarbage()
        XCTAssertEqual(gcAfterAbandon.removedManifestCount, 1)
        XCTAssertEqual(gcAfterAbandon.removedShardCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rev2ShardPath))

        // Failed / cancelled staging leaks no pin.
        enum TestFailure: Error { case boom }
        do {
            _ = try await store.stage(manifest: m2) { _, _ in throw TestFailure.boom }
            XCTFail("Expected failure")
        } catch TestFailure.boom {}
        let gcAfterFailedStage = await store.collectGarbage()
        XCTAssertEqual(gcAfterFailedStage.removedManifestCount, 1, "Failed manifest must not stay pinned")

        // Stage again and commit -> rev 2 stays protected and rev 1 is reclaimed.
        let staged2Retry = try await store.stage(manifest: m2, fetcher: fetcher)
        await store.commitStagedRelease(staged2Retry, activeReleases: [m2.manifestEnvelopeSHA256: Set(m2.payload.shards.map(\.sha256))])
        let gcAfterCommit = await store.collectGarbage()
        XCTAssertEqual(gcAfterCommit.removedManifestCount, 1)
        XCTAssertEqual(gcAfterCommit.removedShardCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rev2ShardPath))
        let rev1ShardPath = try await store.shardFileURL(sha256: rev1Shard.entry.sha256).path
        XCTAssertFalse(FileManager.default.fileExists(atPath: rev1ShardPath))
    }

    func testDiskSpaceSafeguardsRequireTwiceMissingBytesPlusFiftyMiBMarginAndFailClosedWhenUnknown() async throws {
        XCTAssertEqual(CatalogShardStore.defaultSafetyMarginBytes, 50 * 1_024 * 1_024)
        let (priv, pub) = try ChannelV2Fixture.rfc8032Keys()
        let meta = ChannelV2Fixture.makeShard(id: "meta", kind: .metadata, body: Data(repeating: 0x61, count: 1_000))
        let setA = ChannelV2Fixture.makeShard(id: "set:1", kind: .set, partitionKey: "1", body: Data(repeating: 0x62, count: 2_000))
        let bundle = try ChannelV2Fixture.signedManifestAndPointer(revision: 1, shards: [meta.entry, setA.entry], privateKey: priv)
        let m1 = try CatalogChannelWire.verifyManifestEnvelope(bundle.manifestBytes, expectedGame: "yugioh", keys: ["yugioh-production-k1": pub], now: referenceNow)

        let missingTotal = Int64(bundle.manifestBytes.count + meta.bytes.count + setA.bytes.count)
        let margin: Int64 = 1_000
        let requiredBytes = 2 * missingTotal + margin

        // 1 byte below 2 * missing + margin rejects BEFORE downloading.
        var fetches = 0
        let tightStore = CatalogShardStore(
            rootURL: root.appendingPathComponent("tight"),
            safetyMarginBytes: margin,
            freeDiskSpaceBytes: { _ in requiredBytes - 1 }
        )
        do {
            _ = try await tightStore.stage(manifest: m1) { _, _ in
                fetches += 1
                throw SignedCatalogUpdateError.invalidResponse
            }
            XCTFail("Expected insufficientDiskSpace")
        } catch let CatalogShardStoreError.insufficientDiskSpace(required, available) {
            XCTAssertEqual(required, requiredBytes)
            XCTAssertEqual(available, requiredBytes - 1)
        }
        XCTAssertEqual(fetches, 0)

        // Unknown free disk space fails closed with .diskSpaceUnavailable and leaves existing files intact.
        let bytesByID: [String: Data] = ["meta": meta.bytes, "set:1": setA.bytes]
        let unknownSpaceStore = CatalogShardStore(
            rootURL: root.appendingPathComponent("unknown-space"),
            safetyMarginBytes: margin,
            freeDiskSpaceBytes: { _ in nil }
        )
        do {
            _ = try await unknownSpaceStore.stage(manifest: m1) { _, _ in
                fetches += 1
                throw SignedCatalogUpdateError.invalidResponse
            }
            XCTFail("Expected diskSpaceUnavailable")
        } catch let CatalogShardStoreError.diskSpaceUnavailable(required) {
            XCTAssertEqual(required, requiredBytes)
        }
        XCTAssertEqual(fetches, 0)

        // Exact boundary succeeds.
        let exactStore = CatalogShardStore(
            rootURL: root.appendingPathComponent("exact"),
            safetyMarginBytes: margin,
            freeDiskSpaceBytes: { _ in requiredBytes }
        )
        let staged = try await exactStore.stage(manifest: m1) { entry, dest in
            let data = bytesByID[entry.id]!
            try data.write(to: dest, options: .atomic)
            return DownloadedCatalogFile(
                url: dest,
                byteCount: data.count,
                sha256: CatalogChannelWire.sha256Hex(data),
                response: HTTPURLResponse(url: URL(string: "https://catalog.invalid/\(entry.path)")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )
        }
        XCTAssertEqual(staged.downloadedShardCount, 2)

        // Unknown free space STILL fails if one shard needs repair without disturbing intact remaining files,
        // and succeeds when 0 bytes are missing.
        let zeroMissingUnknown = CatalogShardStore(
            rootURL: root.appendingPathComponent("exact"),
            safetyMarginBytes: margin,
            freeDiskSpaceBytes: { _ in nil }
        )
        let reused = try await zeroMissingUnknown.stage(manifest: m1) { _, _ in
            XCTFail("Should not download when all files are already intact")
            throw SignedCatalogUpdateError.invalidResponse
        }
        XCTAssertEqual(reused.reusedShardCount, 2)

        let metaURL = try await exactStore.shardFileURL(sha256: meta.entry.sha256)
        try Data("bad".utf8).write(to: metaURL, options: .atomic)
        do {
            _ = try await zeroMissingUnknown.stage(manifest: m1) { _, _ in
                throw SignedCatalogUpdateError.invalidResponse
            }
            XCTFail("Expected diskSpaceUnavailable when repair download is needed")
        } catch CatalogShardStoreError.diskSpaceUnavailable {}
        let preservedSet = try await zeroMissingUnknown.readVerifiedShard(entry: setA.entry)
        XCTAssertEqual(preservedSet, setA.bytes)
    }
}
