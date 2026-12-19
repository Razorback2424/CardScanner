import CryptoKit
import Foundation
import PokemonCatalogCore
import SwiftData
import XCTest
@testable import TradingCardScanner

private final class PokemonV2URLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler else { return }
        let (status, headers, body) = handler(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
            httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Serves one signed Pokémon v2 revision; every other path is a 404.
private actor PokemonV2Server {
    struct Release {
        let pointerBytes: Data
        let manifestBytes: Data
        let pointer: CatalogPointerPayload
        let shardsByPath: [String: Data]
    }

    var current: Release?
    func publish(_ release: Release?) { current = release }

    func handle(_ request: URLRequest) -> (Int, [String: String], Data) {
        guard let url = request.url, let release = current else { return (404, [:], Data()) }
        let path = String(url.path.dropFirst())
        if path == "pokemon/v2/current.json" {
            return (200, ["ETag": "\"r\(release.pointer.revision)\""], release.pointerBytes)
        }
        if path == release.pointer.manifestPath { return (200, [:], release.manifestBytes) }
        if let bytes = release.shardsByPath[path] { return (200, [:], bytes) }
        return (404, [:], Data())
    }
}

/// Hosted revisions built from the real bundled seed and signed with a test key.
private enum PokemonV2Fixture {
    static let keyID = "pokemon-production-v2-test"
    static let endpoint = URL(string: "https://catalog.invalid/pokemon/v2/current.json")!

    static func keys() throws -> (priv: Curve25519.Signing.PrivateKey, pub: Curve25519.Signing.PublicKey) {
        let priv = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 11, count: 32))
        return (priv, priv.publicKey)
    }

    struct Seed {
        let manifest: VerifiedCatalogManifest
        let shardsByID: [String: Data]
        let contents: PokemonCatalogV2.Contents
    }

    /// The original unsigned seed digest that production retains as a checkpoint.
    static let originalUnsignedAnchorSHA256 = "b2009131397ae771508f7ebff5112c8c121a3441011fa806a4d734fc501f162b"

    static var productionPin: String {
        Bundle.main.object(forInfoDictionaryKey: "POKEMON_CATALOG_V2_PINNED_KEYS") as? String ?? ""
    }

    static func productionKeys() throws -> [String: Curve25519.Signing.PublicKey] {
        try PokemonCatalogV2Bootstrap.keys(productionPin, forbidden: [])
    }

    /// An unsigned revision 1 for the drills, using the current bundled finish evidence
    /// and no market mappings or ancestry.
    static func unsignedSeedManifest(from signed: VerifiedCatalogManifest,
                                     shards: [CatalogShardEntry]) throws -> VerifiedCatalogManifest {
        let p = signed.payload
        let payload = CatalogManifestPayload(schemaVersion: p.schemaVersion, game: p.game, revision: 1,
            status: CatalogChannelPublicationState.bundled.rawValue, generation: p.generation,
            policyVersion: p.policyVersion, capturedAt: p.capturedAt,
            totalShardBytes: shards.reduce(0) { $0 + $1.bytes },
            summary: p.summary, shards: shards, reviewID: nil, parentRevision: nil,
            parentManifestSHA256: nil, checkpointBaseSHA256: nil,
            legacyV1AnchorSHA256: p.legacyV1AnchorSHA256, ancestors: nil)
        return try CatalogChannelWire.verifyUnsignedManifest(CatalogChannelWire.canonicalJSONData(payload),
                                                             expectedGame: PokemonCatalogV2.game)
    }

    /// Removes one top-level member from canonical (sorted, compact) JSON without
    /// re-encoding anything else, so the remaining bytes are exactly the generator's.
    static func withoutMember(_ key: String, in data: Data) -> Data? {
        let bytes = [UInt8](data), needle = [UInt8]("\"\(key)\":".utf8)
        guard let start = (0...(bytes.count - needle.count)).first(where: {
            Array(bytes[$0..<($0 + needle.count)]) == needle
        }) else { return nil }
        var index = start + needle.count, depth = 0, inString = false, escaped = false
        repeat {
            let byte = bytes[index]
            if inString {
                if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { inString = false }
            } else if byte == 0x22 { inString = true
            } else if byte == 0x5B || byte == 0x7B { depth += 1
            } else if byte == 0x5D || byte == 0x7D { depth -= 1 }
            index += 1
        } while depth > 0 && index < bytes.count
        // Drop the member and one adjacent comma.
        var lower = start, upper = index
        if upper < bytes.count, bytes[upper] == 0x2C { upper += 1 } else if lower > 0, bytes[lower - 1] == 0x2C { lower -= 1 }
        return Data(bytes[..<lower] + bytes[upper...])
    }

    static let seed: Result<Seed, Error> = Result {
        let (signed, directory) = try PokemonCatalogV2.bundledManifest(keys: productionKeys())
        var shards: [String: Data] = [:]
        var entries: [CatalogShardEntry] = []
        for entry in signed.payload.shards {
            let compressed = try Data(contentsOf: directory.appendingPathComponent(entry.path + ".deflate"))
            var bytes = try MagicCatalogV2Seed.inflateShard(compressed, expectedSize: entry.bytes)
            var shardEntry = entry
            if entry.id == "finish-evidence", let stripped = withoutMember("marketMappings", in: bytes) {
                bytes = stripped
                let sha = CatalogChannelWire.sha256Hex(bytes)
                shardEntry = .init(id: entry.id, kind: entry.kind, path: "pokemon/v2/shards/\(sha).json",
                                   sha256: sha, bytes: bytes.count, partitionKey: entry.partitionKey)
            }
            shards[entry.id] = bytes
            entries.append(shardEntry)
        }
        let manifest = try unsignedSeedManifest(from: signed, shards: entries)
        let contents = try PokemonCatalogV2.contents(manifest: manifest) { shards[$0.id]! }
        return Seed(manifest: manifest, shardsByID: shards, contents: contents)
    }

    /// Rewrites one shard's JSON document.
    static func edit(_ seed: Seed, _ id: String, _ change: (inout [String: Any]) -> Void) throws -> Data {
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(seed.shardsByID[id]))
            as? [String: Any])
        change(&document)
        return try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
    }

    /// A set shard that carries checklist rows.
    static func checklistSet(_ seed: Seed) throws -> CatalogShardEntry {
        try XCTUnwrap(seed.manifest.payload.shards.first { shard in
            guard shard.kind == .set, let data = seed.shardsByID[shard.id],
                  let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let files = document["checklistFiles"] as? [String: String] else { return false }
            return files.values.contains { (try? rows($0))?.isEmpty == false }
        })
    }

    static func rows(_ text: String) throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
    }

    /// Rewrites one exact-text file inside a shard document.
    static func editText(_ text: String, _ change: (inout Any) -> Void) -> String {
        var value = try! JSONSerialization.jsonObject(with: Data(text.utf8))
        change(&value)
        return String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    /// Renames the first row of the first non-empty checklist file in a set shard.
    static func renameFirstRow(_ document: inout [String: Any]) {
        var files = document["checklistFiles"] as! [String: String]
        let name = files.keys.sorted().first { (try? rows(files[$0]!))?.isEmpty == false }!
        files[name] = editText(files[name]!) { value in
            var list = value as! [[String: Any]]
            list[0]["name"] = "Renamed"
            value = list
        }
        document["checklistFiles"] = files
    }

    /// A renamed checklist row and one battle deck certification removed.
    static func checklistAndCertificationEdits(_ seed: Seed) throws -> [String: Data?] {
        let set = try checklistSet(seed)
        return [
            set.id: try edit(seed, set.id) { renameFirstRow(&$0) },
            "finish-evidence": try edit(seed, "finish-evidence") { document in
                var files = document["files"] as! [String: String]
                files["pokemon-battle-deck-finishes.json"] = editText(files["pokemon-battle-deck-finishes.json"]!) {
                    var deck = $0 as! [String: Any]
                    deck["entries"] = (deck["entries"] as! [Any]).dropLast().map { $0 }
                    $0 = deck
                }
                document["files"] = files
            },
        ]
    }

    /// The meta shard with a later inner release revision.
    static func meta(_ seed: Seed, releaseRevision: Int) throws -> Data {
        try edit(seed, "meta") { document in
            var release = document["release"] as! [String: Any]
            release["revision"] = releaseRevision
            document["release"] = release
        }
    }

    /// A signed hosted revision. A `nil` override drops that shard.
    static func release(
        _ seed: Seed, revision: Int, privateKey: Curve25519.Signing.PrivateKey,
        replacing overrides: [String: Data?] = [:], releaseRevision: Int? = nil,
        parent: (revision: Int, sha256: String)? = nil
    ) throws -> PokemonV2Server.Release {
        var entries: [CatalogShardEntry] = []
        var shardsByPath: [String: Data] = [:]
        for entry in seed.manifest.payload.shards {
            let bytes: Data
            if let override = overrides[entry.id] {
                guard let override else { continue }
                bytes = override
            } else { bytes = seed.shardsByID[entry.id]! }
            let sha = CatalogChannelWire.sha256Hex(bytes)
            let path = "pokemon/v2/shards/\(sha).json"
            entries.append(.init(id: entry.id, kind: entry.kind, path: path, sha256: sha, bytes: bytes.count,
                                 partitionKey: entry.partitionKey))
            shardsByPath[path] = bytes
        }
        entries.sort { ($0.kind.sortOrder, $0.id) < ($1.kind.sortOrder, $1.id) }
        let base = seed.manifest.payload
        var summary = base.summary
        if let releaseRevision { summary["v1Revision"] = .int(releaseRevision) }
        let generation = "pokemon-drill-r\(revision)-\(shardsByPath.count)"
        let payload = CatalogManifestPayload(schemaVersion: 2, game: "pokemon", revision: revision,
            status: CatalogChannelPublicationState.approved.rawValue, generation: generation,
            policyVersion: base.policyVersion, capturedAt: base.capturedAt,
            totalShardBytes: entries.reduce(0) { $0 + $1.bytes }, summary: summary, shards: entries,
            reviewID: "drill-\(revision)", parentRevision: parent?.revision, parentManifestSHA256: parent?.sha256,
            checkpointBaseSHA256: seed.manifest.manifestEnvelopeSHA256,
            legacyV1AnchorSHA256: base.legacyV1AnchorSHA256,
            ancestors: parent.map { [String($0.revision): $0.sha256] })
        let manifestBytes = try CatalogChannelWire.signEnvelope(payload: CatalogChannelWire.canonicalJSONData(payload),
                                                                keyID: keyID, privateKey: privateKey)
        let manifestSHA = CatalogChannelWire.sha256Hex(manifestBytes)
        let pointer = CatalogPointerPayload(schemaVersion: 2, game: "pokemon", revision: revision,
            status: CatalogChannelPublicationState.approved.rawValue, generation: generation,
            policyVersion: base.policyVersion, publishedAt: base.capturedAt,
            manifestPath: "pokemon/v2/manifests/\(manifestSHA).json",
            manifestSHA256: manifestSHA, manifestBytes: manifestBytes.count,
            parentRevision: parent?.revision, parentManifestSHA256: parent?.sha256, reviewID: "drill-\(revision)")
        let pointerBytes = try CatalogChannelWire.signEnvelope(payload: CatalogChannelWire.canonicalJSONData(pointer),
                                                               keyID: keyID, privateKey: privateKey)
        return .init(pointerBytes: pointerBytes, manifestBytes: manifestBytes, pointer: pointer,
                     shardsByPath: shardsByPath)
    }

    /// The signed revision as a verified seed manifest, as the app would bundle it.
    static func verified(_ release: PokemonV2Server.Release, pub: Curve25519.Signing.PublicKey) throws
        -> VerifiedCatalogManifest {
        try CatalogChannelWire.verifyManifestEnvelope(release.manifestBytes, expectedGame: "pokemon",
                                                       keys: [keyID: pub], now: .distantFuture)
    }
}

final class PokemonCatalogV2Tests: XCTestCase {
    private struct MirrorFixture: PokemonTCGCSVPriceSource {
        func snapshot(setID: String, retry: Bool) async throws -> PokemonTCGCSVSnapshot {
            .init(schemaVersion: 1, setID: setID, feedBuild: "fixture", fetchedAt: .now,
                  validatedAt: .now, valuesByCardID: ["30th-001": 2.50])
        }
    }
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PokemonV2-\(UUID())")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        PokemonV2URLProtocol.handler = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func session(_ server: PokemonV2Server) -> URLSessionConfiguration {
        PokemonV2URLProtocol.handler = { request in
            let semaphore = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var reply: (Int, [String: String], Data) = (500, [:], Data())
            Task { reply = await server.handle(request); semaphore.signal() }
            semaphore.wait()
            return reply
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PokemonV2URLProtocol.self]
        configuration.timeoutIntervalForRequest = 10
        return configuration
    }

    private var assetsBase: URL { root.appendingPathComponent("assets") }

    /// A coordinator whose bundled seed is `bundled` (the real unsigned seed by default).
    /// Each call is one launch: it resolves that launch's checklist files.
    /// `appBundlesSeed` makes `bundled` the app's packaged seed for the asset
    /// directory too, as in production, instead of the test bundle's seed.
    private func coordinator(
        mode: CatalogChannelRolloutMode, server: PokemonV2Server, bundled: PokemonV2Server.Release? = nil,
        appBundlesSeed: Bool = false
    ) throws -> PokemonCatalogCoordinator {
        let seed = try PokemonV2Fixture.seed.get()
        let (_, pub) = try PokemonV2Fixture.keys()
        let manifest = try bundled.map { try PokemonV2Fixture.verified($0, pub: pub) } ?? seed.manifest
        let shards = bundled.map { release in
            Dictionary(uniqueKeysWithValues: manifest.payload.shards.map { ($0.id, release.shardsByPath[$0.path]!) })
        } ?? seed.shardsByID
        let assets = appBundlesSeed
            ? try PokemonCatalogAssets.resolve(
                seed: manifest, loadSeed: { try PokemonCatalogV2.contents(manifest: manifest) { shards[$0.id]! } },
                base: assetsBase, usesInstalled: mode == .remoteAuthority)
            : try PokemonCatalogAssets.resolve(bundle: .main, base: assetsBase,
                                               usesInstalled: mode == .remoteAuthority)
        let delivery = PokemonCatalogV2Delivery(
            mode: mode, rootURL: root.appendingPathComponent("v2"), endpoint: PokemonV2Fixture.endpoint,
            keys: [PokemonV2Fixture.keyID: pub], requireProductionKey: true, bundledManifest: manifest,
            loadBundled: { try PokemonCatalogV2.contents(manifest: manifest) { shards[$0.id]! } },
            assetsBase: assetsBase, activeAssets: { assets }, cooldown: 0)
        let configuration = session(server)
        return PokemonCatalogCoordinator(
            store: PokemonCatalogReleaseStore(root: root.appendingPathComponent("v1")),
            checklistStore: PokemonChecklistStore(root: root.appendingPathComponent("checklists")),
            client: PokemonCatalogUpdateClient(session: URLSession(configuration: configuration)),
            bundledRelease: .packaged(), v2: delivery, v2Configuration: configuration)
    }

    // MARK: - Seed and reader

    func testBundledSeedReassemblesTheFinalSignedV1Inputs() throws {
        let seed = try PokemonV2Fixture.seed.get()
        let bundled = try XCTUnwrap(PokemonBundledCatalogRelease.packaged())
        let envelopeBytes = try Data(contentsOf: bundled.envelopeURL)
        let envelope = try JSONDecoder().decode(PokemonCatalogReleaseEnvelope.self, from: envelopeBytes)
        let v1 = try PokemonCatalogSignatureVerifier.verify(envelope: envelope, currentRevision: nil,
                                                            keys: PokemonCatalogSignatureVerifier.pinnedKeys)
        XCTAssertEqual(seed.contents.release, v1)
        XCTAssertEqual(seed.manifest.payload.legacyV1AnchorSHA256, CatalogChannelWire.sha256Hex(envelopeBytes))
        XCTAssertEqual(seed.manifest.payload.summary, ["checklistSets": .int(157), "printings": .int(32_428),
                                                       "signedSets": .int(78), "v1Revision": .int(26)])
        let snapshotURL = try XCTUnwrap(bundled.checklist())
        XCTAssertEqual(try seed.contents.checklistInputs(),
                       try PokemonCatalogUpdateClient.checklistInputs(from: Data(contentsOf: snapshotURL), for: v1))
        XCTAssertEqual(seed.contents.checklistFingerprint, PokemonCatalogAssets.current?.fingerprint)
        XCTAssertEqual(Set(seed.contents.checklistFiles.keys.filter { !$0.hasPrefix("sets/") }),
                       PokemonCatalogV2.finishFiles.union(["manifest.json"]))
    }

    func testReaderRefusesCorruptMisplacedOrMissingShards() throws {
        let seed = try PokemonV2Fixture.seed.get()
        let manifest = seed.manifest
        let set = try XCTUnwrap(manifest.payload.shards.first { $0.kind == .set })
        func load(_ change: (CatalogShardEntry) -> Data?) throws -> PokemonCatalogV2.Contents {
            try PokemonCatalogV2.contents(manifest: manifest) { entry in
                guard let bytes = change(entry) ?? seed.shardsByID[entry.id] else {
                    throw PokemonCatalogV2.LoadError.missingShard(entry.id)
                }
                return bytes
            }
        }
        XCTAssertThrowsError(try load { $0.id == set.id ? Data("{}".utf8) : nil }) {
            XCTAssertEqual($0 as? PokemonCatalogV2.LoadError, .invalidShard(set.id))
        }
        // Another set's bytes under this entry fail its digest.
        let other = try XCTUnwrap(manifest.payload.shards.last { $0.kind == .set && $0.id != set.id })
        XCTAssertThrowsError(try load { $0.id == set.id ? seed.shardsByID[other.id] : nil })

        func payload(_ shards: [CatalogShardEntry], policy: String? = nil) -> VerifiedCatalogManifest {
            let base = manifest.payload
            let edited = CatalogManifestPayload(schemaVersion: base.schemaVersion, game: base.game,
                revision: base.revision, status: base.status, generation: base.generation,
                policyVersion: policy ?? base.policyVersion, capturedAt: base.capturedAt,
                totalShardBytes: shards.reduce(0) { $0 + $1.bytes }, summary: base.summary, shards: shards)
            return VerifiedCatalogManifest(envelope: nil, payload: edited, rawBytes: Data(),
                                           manifestEnvelopeSHA256: "", keyID: nil)
        }
        let missing = payload(manifest.payload.shards.filter { $0.id != set.id })
        XCTAssertThrowsError(try PokemonCatalogV2.contents(manifest: missing) { seed.shardsByID[$0.id]! })
        let misplaced = payload(manifest.payload.shards.map { entry in
            var entry = entry
            if entry.id == set.id { entry.partitionKey = "elsewhere" }
            return entry
        })
        XCTAssertThrowsError(try PokemonCatalogV2.contents(manifest: misplaced) { seed.shardsByID[$0.id]! }) {
            XCTAssertEqual($0 as? PokemonCatalogV2.LoadError, .invalidShard(set.id))
        }
        XCTAssertThrowsError(try PokemonCatalogV2.contents(manifest: payload(manifest.payload.shards,
                                                                             policy: "pokemon-checklist-2")) {
            seed.shardsByID[$0.id]!
        }) { XCTAssertEqual($0 as? PokemonCatalogV2.LoadError, .invalidManifest) }
    }

    // MARK: - Bootstrap

    func testProductionIsV2AuthorityOnTheBundledSignedRevision4() throws {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "POKEMON_CATALOG_V2_ROLLOUT_MODE") as? String,
                       "remoteAuthority")
        let delivery = try XCTUnwrap(try PokemonCatalogV2Bootstrap.delivery(bundle: .main, rootURL: root))
        XCTAssertEqual(delivery.mode, .remoteAuthority)
        XCTAssertEqual(Array(try PokemonV2Fixture.productionKeys().keys), ["pokemon-production-v2-2026-12-08-01"])
        let (manifest, _) = try PokemonCatalogV2.bundledManifest(keys: PokemonV2Fixture.productionKeys())
        XCTAssertNotNil(manifest.envelope)
        XCTAssertEqual(manifest.manifestEnvelopeSHA256,
                       "7530de762251e0831ed7c6bce24b96f214aeb26e6c610ca2ddfed4bc5cc92abd")
        // Revision 4 is the finish certification (#247), signed as revision 3's successor.
        XCTAssertEqual(manifest.payload.revision, 4)
        XCTAssertEqual(manifest.payload.parentRevision, 3)
        XCTAssertEqual(manifest.payload.reviewID, "pokemon-finish-certification-20261218")
        let revision3 = "87be682d0887a4f364dad4c9ab14e45e48f584aa224351dbed28d6c2a3a88a95"
        XCTAssertEqual(manifest.payload.parentManifestSHA256, revision3)
        XCTAssertEqual(manifest.payload.ancestors, [
            "1": "0845f4b1dd5c0e64f7c8863ebe15bcab57c5782b2408374504345828bfa50f92",
            "2": "7114d5fb9bbe3b3bd7aae112e964d0a33c331d7ff5f1d406ab43f96bcc8a8768",
            "3": revision3,
        ])
        XCTAssertEqual(manifest.payload.checkpointBaseSHA256, PokemonV2Fixture.originalUnsignedAnchorSHA256)
        let mappings = try PokemonCatalogV2.bundledMarketMappings(bundle: .main, keys: PokemonV2Fixture.productionKeys())
        XCTAssertEqual(mappings.count, 301)
        XCTAssertThrowsError(try PokemonCatalogV2.bundledManifest(), "The signed seed needs the pinned key")
    }

    func testV2ModeAndDedicatedPinParsing() throws {
        XCTAssertEqual(PokemonCatalogV2Bootstrap.mode(nil), .disabled)
        XCTAssertEqual(PokemonCatalogV2Bootstrap.mode("$(POKEMON_CATALOG_V2_ROLLOUT_MODE)"), .disabled)
        XCTAssertEqual(PokemonCatalogV2Bootstrap.mode("remoteAuthority"), .remoteAuthority)

        let fresh = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let v1 = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        func pin(_ id: String, _ bytes: Data) -> String { "\(id):\(Base64URL.encode(bytes))" }
        XCTAssertEqual(Array(try PokemonCatalogV2Bootstrap.keys(pin("pokemon-production-v2-2026-12-08-01", fresh),
                                                                 forbidden: [v1]).keys),
                       ["pokemon-production-v2-2026-12-08-01"])
        let refused: [(String?, PokemonCatalogV2Bootstrap.ConfigurationError)] = [
            (nil, .missingKeys), ("", .missingKeys), ("$(POKEMON_CATALOG_V2_PINNED_KEYS)", .missingKeys),
            (pin("pokemon-production-v2-a", v1), .reusedKey),
            (pin("pokemon-catalog-production-2026-09-18-01", fresh), .invalidKeys),
            (pin("pokemon-production-v2-a", fresh.prefix(31)), .invalidKeys),
            (pin("pokemon-production-v2-a", fresh) + "," + pin("pokemon-production-v2-a", fresh), .invalidKeys),
        ]
        for (raw, error) in refused {
            XCTAssertThrowsError(try PokemonCatalogV2Bootstrap.keys(raw, forbidden: [v1])) {
                XCTAssertEqual($0 as? PokemonCatalogV2Bootstrap.ConfigurationError, error, raw ?? "nil")
            }
        }
        XCTAssertEqual(try PokemonCatalogV2Bootstrap.endpoint("https://catalog.scan-stash.com"),
                       URL(string: "https://catalog.scan-stash.com/pokemon/v2/current.json"))
        for origin in ["https://catalog-staging.scan-stash.com", "http://catalog.scan-stash.com",
                       "https://catalog.scan-stash.com/v1", nil] {
            XCTAssertThrowsError(try PokemonCatalogV2Bootstrap.endpoint(origin))
        }
    }

    func testAuthorityRefusesAnUnsignedSeed() throws {
        // Bundle caches each path's Info.plist, so each mode gets its own bundle.
        func bundle(_ name: String, mode: String) throws -> Bundle {
            let url = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let pin = "pokemon-production-v2-a:\(Base64URL.encode(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))"
            let plist = ["CFBundleIdentifier": "test.pokemon.v2.\(mode)", "CFBundlePackageType": "BNDL",
                         "POKEMON_CATALOG_BASE_URL": "https://catalog.scan-stash.com",
                         "POKEMON_CATALOG_V2_PINNED_KEYS": pin, "POKEMON_CATALOG_V2_ROLLOUT_MODE": mode]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: url.appendingPathComponent("Info.plist"))
            // The pre-signing seed: the bundled shards under the unsigned manifest.
            let seed = try XCTUnwrap(Bundle.main.url(forResource: PokemonCatalogV2.seedDirectory, withExtension: nil))
            let copy = url.appendingPathComponent(PokemonCatalogV2.seedDirectory)
            try FileManager.default.copyItem(at: seed, to: copy)
            try PokemonV2Fixture.seed.get().manifest.rawBytes.write(to: copy.appendingPathComponent("manifest.json"))
            return try XCTUnwrap(Bundle(url: url))
        }
        XCTAssertThrowsError(try PokemonCatalogV2Bootstrap.delivery(bundle: bundle("Authority.bundle",
                                                                                   mode: "remoteAuthority"),
                                                                    rootURL: root, v1Keys: [])) {
            XCTAssertEqual($0 as? PokemonCatalogV2Bootstrap.ConfigurationError, .unsignedSeed)
        }
        // Shadow validation only needs the seed's anchor.
        let shadow = try XCTUnwrap(try PokemonCatalogV2Bootstrap.delivery(
            bundle: bundle("Shadow.bundle", mode: "shadowValidation"), rootURL: root, v1Keys: []))
        XCTAssertEqual(shadow.mode, .shadowValidation)
        XCTAssertEqual(shadow.endpoint, URL(string: "https://catalog.scan-stash.com/pokemon/v2/current.json"))
    }

    // MARK: - Delivery

    func testShadowValidatesHostedRevisionsWithoutInstallingThem() async throws {
        let seed = try PokemonV2Fixture.seed.get()
        let (priv, _) = try PokemonV2Fixture.keys()
        let server = PokemonV2Server()
        await server.publish(try PokemonV2Fixture.release(seed, revision: 1, privateKey: priv))
        let coordinator = try coordinator(mode: .shadowValidation, server: server)
        await coordinator.loadPersistedOrBundled()
        let before = await coordinator.activeCatalog
        let result = await coordinator.refreshV2Shadow()
        XCTAssertEqual(result, .shadowValidated(revision: 1))
        let after = await coordinator.activeCatalog
        XCTAssertEqual(after.revision, before.revision)
        XCTAssertEqual(after.registry.revision, before.registry.revision)
    }

    func testShadowValidatesChangedChecklistsAndCertificationsWithoutInstallingThem() async throws {
        let seed = try PokemonV2Fixture.seed.get()
        let (priv, _) = try PokemonV2Fixture.keys()
        let server = PokemonV2Server()
        await server.publish(try PokemonV2Fixture.release(seed, revision: 1, privateKey: priv,
                                                          replacing: try PokemonV2Fixture.checklistAndCertificationEdits(seed)))
        let coordinator = try coordinator(mode: .shadowValidation, server: server)
        await coordinator.loadPersistedOrBundled()
        let before = await coordinator.activeCatalog
        let result = await coordinator.refreshV2Shadow()
        XCTAssertEqual(result, .shadowValidated(revision: 1))
        let after = await coordinator.activeCatalog
        XCTAssertEqual(after.revision, before.revision)
        XCTAssertNil(PokemonCatalogAssets.installedManifestSHA256(base: assetsBase))
    }

    func testAuthorityInstallsANewerReleaseAndRelaunchesOffline() async throws {
        let seed = try PokemonV2Fixture.seed.get()
        let (priv, _) = try PokemonV2Fixture.keys()
        let r1 = try PokemonV2Fixture.release(seed, revision: 1, privateKey: priv)
        let r2 = try PokemonV2Fixture.release(seed, revision: 2, privateKey: priv,
            replacing: ["meta": try PokemonV2Fixture.meta(seed, releaseRevision: 27)], releaseRevision: 27,
            parent: (1, r1.pointer.manifestSHA256))
        let server = PokemonV2Server()
        await server.publish(r1)

        let first = try coordinator(mode: .remoteAuthority, server: server, bundled: r1)
        await first.loadPersistedOrBundled()
        let launched = await first.activeCatalog
        XCTAssertEqual(launched.revision, 26)
        XCTAssertEqual(launched.registry.checklistInputSHA256, seed.contents.release.checklistInputSHA256)
        guard case .notModified = await first.refresh() else { return XCTFail("The bundled revision is current") }

        let events = await first.activationEvents()
        await server.publish(r2)
        guard case let .activated(event) = await first.refresh() else {
            return XCTFail("Revision 2 must activate")
        }
        XCTAssertEqual(event.revision, 27)
        XCTAssertEqual(event.previousRevision, 26)
        var iterator = events.makeAsyncIterator()
        let streamed = await iterator.next()
        XCTAssertEqual(streamed?.revision, 27)
        let installed = await first.activeCatalog
        XCTAssertEqual(installed.revision, 27)
        XCTAssertEqual(installed.registry.revision, 27)

        // Offline relaunch keeps the acknowledged revision.
        await server.publish(nil)
        let relaunched = try coordinator(mode: .remoteAuthority, server: server, bundled: r1)
        await relaunched.loadPersistedOrBundled()
        let restored = await relaunched.activeCatalog
        XCTAssertEqual(restored.revision, 27)
    }

    func testAuthorityRefusesAStaleRelease() async throws {
        let seed = try PokemonV2Fixture.seed.get()
        let (priv, _) = try PokemonV2Fixture.keys()
        let r1 = try PokemonV2Fixture.release(seed, revision: 1, privateKey: priv)
        let server = PokemonV2Server()
        // The same inner release revision under a new channel revision.
        let stale = try PokemonV2Fixture.release(seed, revision: 2, privateKey: priv,
            replacing: ["unassigned-rarities": try PokemonV2Fixture.edit(seed, "unassigned-rarities") { _ in }],
            parent: (1, r1.pointer.manifestSHA256))
        await server.publish(stale)
        let coordinator = try coordinator(mode: .remoteAuthority, server: server, bundled: r1)
        await coordinator.loadPersistedOrBundled()
        guard case .rejected = await coordinator.refresh() else { return XCTFail("A stale release must not install") }
        let afterStale = await coordinator.activeCatalog
        XCTAssertEqual(afterStale.revision, 26)
    }

    @MainActor
    func testMappingOnlySuccessorKeepsPrintingIdentityAndPricesFromTheMirrorAfterRelaunch() async throws {
        let seed = try PokemonV2Fixture.seed.get()
        let (priv, _) = try PokemonV2Fixture.keys()
        let r1 = try PokemonV2Fixture.release(seed, revision: 1, privateKey: priv)
        let market = try PokemonV2Fixture.edit(seed, "finish-evidence") {
            $0["marketMappings"] = [["cardID": "30th-001", "setID": "30th", "variantID": "holo",
                "groupID": 24722, "productID": 716435, "lane": "Holofoil", "number": "001/128",
                "marketName": "Exeggcute", "allowsMissingMarketNumber": false]]
        }
        let r2 = try PokemonV2Fixture.release(seed, revision: 2, privateKey: priv,
            replacing: ["finish-evidence": market], parent: (1, r1.pointer.manifestSHA256))
        let server = PokemonV2Server()
        let first = try coordinator(mode: .remoteAuthority, server: server, bundled: r1, appBundlesSeed: true)
        await first.loadPersistedOrBundled()
        await server.publish(r2)
        guard case .notModified = await first.refresh() else { return XCTFail("Mapping must wait for relaunch") }
        XCTAssertEqual(PokemonCatalogAssets.installedManifestSHA256(base: assetsBase), r2.pointer.manifestSHA256)
        let pending = await first.marketMapping(printingID: "30th-001", variantID: "holo")
        XCTAssertNil(pending)

        await server.publish(nil)
        let second = try coordinator(mode: .remoteAuthority, server: server, bundled: r1, appBundlesSeed: true)
        let mapping = await second.marketMapping(printingID: "30th-001", variantID: "holo")
        let innerRevision = await second.activeCatalog.revision
        let active = try XCTUnwrap(mapping)
        XCTAssertEqual(innerRevision, 26)
        let adapter = PokemonPriceAdapter(tcgCSVSource: MirrorFixture(), catalogCoordinator: second)
        let identity = GamePriceIdentity(game: .pokemon, printingID: "30th-001", setID: "30th",
                                         displaySetCode: "30TH", cardNumber: "001", language: "en")
        let quote = try await adapter.refresh(.init(identity: identity, variant: .holo, pokemonPrintRun: nil,
            catalogRefreshOverride: { XCTFail("The current mirror quote must precede the fallback"); return .unavailable(nil) }))
        XCTAssertEqual(quote.usablePrice?.unitMarketPriceUSD, 2.50)
        XCTAssertEqual(quote.usablePrice?.catalogIdentity, active.catalogIdentity)
        let legacyAuthority = await second.marketPriceAuthority()
        let authority = try XCTUnwrap(legacyAuthority)
        XCTAssertEqual(authority.identityByPriceKey[active.priceKey], active.catalogIdentity)

        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let record = PriceRecord(key: active.priceKey, game: .pokemon, printingID: active.cardID, variantID: active.variantID)
        record.sourceRaw = PriceSource.tcgCSV.rawValue
        record.sourceVariantID = "holofoil"
        record.unitMarketPriceUSD = 2.25
        let originalCapture = Date.now.addingTimeInterval(-3_600)
        record.fetchedAt = originalCapture
        context.insert(record)
        try context.save()
        try authority.install(in: container)
        let readContext = ModelContext(container)
        let stored = try XCTUnwrap(readContext.fetch(FetchDescriptor<PriceRecord>()).first)
        XCTAssertEqual(stored.unitMarketPriceUSD, 2.25)
        XCTAssertEqual(stored.fetchedAt, originalCapture)
        XCTAssertEqual(stored.catalogPriceIdentity, active.catalogIdentity)
        XCTAssertFalse(stored.isInvalidated)

        XCTAssertTrue(CollectionStore.installCatalogAdapter(PokemonCatalogAdapter(), revision: 2,
                                                             priceAuthority: authority, for: container))
        var stale = try XCTUnwrap(quote.usablePrice)
        stale.catalogIdentity = "earlier-review"
        XCTAssertFalse(CollectionStore.acceptsCatalogPrice(stale, game: .pokemon, key: active.priceKey, in: container))
        XCTAssertTrue(CollectionStore.acceptsCatalogPrice(try XCTUnwrap(quote.usablePrice), game: .pokemon,
                                                            key: active.priceKey, in: container))
    }

    // MARK: - Checklist files

    func testSeedChecklistFilesAreWrittenOnceAndReused() throws {
        let seed = try PokemonV2Fixture.seed.get()
        let first = try PokemonCatalogAssets.resolve(bundle: .main, base: assetsBase, usesInstalled: false)
        XCTAssertEqual(first.fingerprint, seed.contents.checklistFingerprint)
        for (name, data) in seed.contents.checklistFiles {
            XCTAssertEqual(try Data(contentsOf: first.root.appendingPathComponent(name)), data, name)
        }
        XCTAssertEqual(try Data(contentsOf: first.root.appendingPathComponent(PokemonCatalogAssets.snapshotFile)),
                       seed.contents.snapshot)
        for certification in ["pokemon-battle-deck-finishes.json", "pokemon-deck-exclusive-normals.json",
                              "pokemon-delta-reign-printings.json", "pokemon-mcdonalds-2026.json",
                              "pokemon-prize-pack-printings.json"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: first.root.appendingPathComponent(certification).path))
        }
        // Finish evidence applies its reviewed repairs only to these exact bytes.
        let evidence = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf:
            first.root.appendingPathComponent("legacy-finish-evidence.json"))) as? [String: Any])
        let pinned = try XCTUnwrap(evidence["aggregateChecklistSources"] as? [String: String])
        XCTAssertFalse(pinned.isEmpty)
        for (name, digest) in pinned {
            let bytes = try Data(contentsOf: first.root.appendingPathComponent(name))
            XCTAssertEqual(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), digest, name)
        }
        // A second launch reuses the files; a stale revision's directory is
        // removed and an installed pointer to a missing revision is ignored.
        let stale = assetsBase.appendingPathComponent(String(repeating: "a", count: 64))
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try PokemonCatalogAssets.markInstalled(String(repeating: "b", count: 64), base: assetsBase)
        let second = try PokemonCatalogAssets.resolve(bundle: .main, base: assetsBase, usesInstalled: true)
        XCTAssertEqual(second, first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    func testAnIncompleteAssetDirectoryIsRepairedFromTheVerifiedSeed() throws {
        let contents = try PokemonV2Fixture.seed.get().contents
        let directory = try PokemonCatalogAssets.materialize(contents, base: assetsBase)
        let relative = try XCTUnwrap(contents.checklistFiles.keys.first { $0.hasPrefix("sets/") })
        let file = directory.root.appendingPathComponent(relative)
        try FileManager.default.removeItem(at: file)
        XCTAssertNil(PokemonCatalogAssets.existing(base: assetsBase, manifestSHA256: directory.manifestSHA256))
        _ = try PokemonCatalogAssets.materialize(contents, base: assetsBase)
        XCTAssertEqual(try Data(contentsOf: file), contents.checklistFiles[relative])
    }

    func testAuthorityInstallsChangedChecklistsAndCertificationsAtTheNextLaunch() async throws {
        let seed = try PokemonV2Fixture.seed.get()
        let (priv, _) = try PokemonV2Fixture.keys()
        // The file resolver compares against the app's packaged seed, so the drill
        // starts at that revision and installs the next one.
        let packaged = try PokemonCatalogV2.packagedManifest(bundle: .main).payload.revision
        let r1 = try PokemonV2Fixture.release(seed, revision: packaged, privateKey: priv)
        var edits = try PokemonV2Fixture.checklistAndCertificationEdits(seed)
        edits["meta"] = try PokemonV2Fixture.meta(seed, releaseRevision: 27)
        let r2 = try PokemonV2Fixture.release(seed, revision: packaged + 1, privateKey: priv, replacing: edits,
                                              releaseRevision: 27, parent: (packaged, r1.pointer.manifestSHA256))
        let server = PokemonV2Server()
        await server.publish(r1)
        let first = try coordinator(mode: .remoteAuthority, server: server, bundled: r1)
        await first.loadPersistedOrBundled()
        // The seed's files are keyed by the bundled (signed) manifest, not the drills' unsigned baseline.
        let bundledSHA256 = try PokemonCatalogV2.packagedManifest(bundle: .main).manifestEnvelopeSHA256
        let seedAssets = try XCTUnwrap(PokemonCatalogAssets.existing(base: assetsBase, manifestSHA256: bundledSHA256))

        func rows(_ directory: PokemonCatalogAssets.Directory) throws -> [[String: Any]] {
            let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf:
                directory.root.appendingPathComponent("manifest.json"))) as? [String: Any])
            return try (manifest["entries"] as? [[String: Any]] ?? []).flatMap { entry in
                let name = try XCTUnwrap(entry["resource"] as? String)
                return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf:
                    directory.root.appendingPathComponent(name))) as? [[String: Any]])
            }
        }
        func identities(_ rows: [[String: Any]]) -> [String] {
            rows.map { "\($0["providerID"] ?? "")|\(($0["masterSetVariant"] as? [String: Any])?["id"] ?? "")" }
                .sorted()
        }
        func deckEntries(_ directory: PokemonCatalogAssets.Directory) throws -> Int {
            let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf:
                directory.root.appendingPathComponent("pokemon-battle-deck-finishes.json"))) as? [String: Any])
            return (file["entries"] as? [Any])?.count ?? 0
        }
        let before = try rows(seedAssets), seedDeckEntries = try deckEntries(seedAssets)

        // This launch keeps its catalog and files; the revision waits for the next launch.
        await server.publish(r2)
        guard case .notModified = await first.refresh() else { return XCTFail("Revision 2 must wait for relaunch") }
        let unchanged = await first.activeCatalog
        XCTAssertEqual(unchanged.revision, 26)
        XCTAssertEqual(PokemonCatalogAssets.installedManifestSHA256(base: assetsBase), r2.pointer.manifestSHA256)
        guard case .notModified = await first.refresh() else { return XCTFail("The pending revision is current") }

        // The next launch, offline, reads revision 2's catalog and files together.
        await server.publish(nil)
        let second = try coordinator(mode: .remoteAuthority, server: server, bundled: r1)
        await second.loadPersistedOrBundled()
        let relaunched = await second.activeCatalog
        XCTAssertEqual(relaunched.revision, 27)
        XCTAssertEqual(relaunched.registry.revision, 27)
        let assets = try XCTUnwrap(PokemonCatalogAssets.existing(base: assetsBase,
                                                                 manifestSHA256: r2.pointer.manifestSHA256))
        XCTAssertNotEqual(assets.fingerprint, seedAssets.fingerprint)

        let after = try rows(assets)
        XCTAssertEqual(identities(after), identities(before), "Printing identities must survive the update")
        XCTAssertEqual(after.filter { $0["name"] as? String == "Renamed" }.count, 1)
        XCTAssertEqual(try deckEntries(assets), seedDeckEntries - 1)

        // A later launch keeps revision 2 and drops the seed's files.
        let third = try coordinator(mode: .remoteAuthority, server: server, bundled: r1)
        await third.loadPersistedOrBundled()
        let kept = await third.activeCatalog
        XCTAssertEqual(kept.revision, 27)
        XCTAssertNil(PokemonCatalogAssets.existing(base: assetsBase, manifestSHA256: bundledSHA256))
    }

    // MARK: - Seed updates and recovery (audit D2)

    /// Launches with `bundled` as the app's seed until a launch is current:
    /// the first launch may install a revision for the next one.
    private func launch(_ server: PokemonV2Server, bundled: PokemonV2Server.Release) async throws -> Int? {
        let coordinator = try coordinator(mode: .remoteAuthority, server: server, bundled: bundled, appBundlesSeed: true)
        await coordinator.loadPersistedOrBundled()
        return await coordinator.activeCatalog.revision
    }

    /// Hosted revision 2 changes checklist files, so it installs at the next launch.
    private func installHostedRevision2() async throws
        -> (server: PokemonV2Server, r1: PokemonV2Server.Release, r2: PokemonV2Server.Release) {
        let seed = try PokemonV2Fixture.seed.get()
        let (priv, _) = try PokemonV2Fixture.keys()
        let r1 = try PokemonV2Fixture.release(seed, revision: 1, privateKey: priv)
        var edits = try PokemonV2Fixture.checklistAndCertificationEdits(seed)
        edits["meta"] = try PokemonV2Fixture.meta(seed, releaseRevision: 27)
        let r2 = try PokemonV2Fixture.release(seed, revision: 2, privateKey: priv, replacing: edits,
                                              releaseRevision: 27, parent: (1, r1.pointer.manifestSHA256))
        let server = PokemonV2Server()
        await server.publish(r1)
        let first = try coordinator(mode: .remoteAuthority, server: server, bundled: r1, appBundlesSeed: true)
        await first.loadPersistedOrBundled()
        await server.publish(r2)
        _ = await first.refresh()
        await server.publish(nil)
        let installed = try await launch(server, bundled: r1)
        XCTAssertEqual(installed, 27)
        return (server, r1, r2)
    }

    func testMissingInstalledFilesAreRestoredWithoutAlternatingMarkers() async throws {
        let (server, r1, r2) = try await installHostedRevision2()
        try FileManager.default.removeItem(at: assetsBase.appendingPathComponent(r2.pointer.manifestSHA256))

        // This launch rewrites revision 2's files for the next launch and must
        // not then name the seed's revision instead.
        _ = try await launch(server, bundled: r1)
        XCTAssertEqual(PokemonCatalogAssets.installedManifestSHA256(base: assetsBase), r2.pointer.manifestSHA256)
        for _ in 0..<2 {
            let revision = try await launch(server, bundled: r1)
            XCTAssertEqual(revision, 27)
            XCTAssertEqual(PokemonCatalogAssets.installedManifestSHA256(base: assetsBase), r2.pointer.manifestSHA256)
        }
    }

    func testANewerBundledSeedStaysActiveWhileTheHostStillServesTheOlderRevision() async throws {
        let (server, _, r2) = try await installHostedRevision2()
        let seed = try PokemonV2Fixture.seed.get()
        let (priv, _) = try PokemonV2Fixture.keys()
        let r3 = try PokemonV2Fixture.release(
            seed, revision: 3, privateKey: priv, replacing: ["meta": try PokemonV2Fixture.meta(seed, releaseRevision: 28)],
            releaseRevision: 28, parent: (2, r2.pointer.manifestSHA256))

        // The upgraded app launches on its bundled revision even while the host serves revision 2.
        await server.publish(r2)
        let upgraded = try coordinator(mode: .remoteAuthority, server: server, bundled: r3, appBundlesSeed: true)
        await upgraded.loadPersistedOrBundled()
        guard case let .rejected(error) = await upgraded.refresh() else {
            return XCTFail("The host's older revision must be rejected")
        }
        XCTAssertEqual(error as? PokemonCatalogV2TransitionError, .rejected("rollback blocked: 2 < baseline 3"))
        let active = await upgraded.activeCatalog
        XCTAssertEqual(active.revision, 28)
        XCTAssertNotNil(PokemonCatalogAssets.existing(base: assetsBase, manifestSHA256: r3.pointer.manifestSHA256))

        await server.publish(r3)
        guard case .notModified = await upgraded.refresh() else {
            return XCTFail("The host's matching revision must already be current")
        }
        await server.publish(nil)
        for _ in 0..<2 {
            let revision = try await launch(server, bundled: r3)
            XCTAssertEqual(revision, 28)
            XCTAssertNotNil(PokemonCatalogAssets.existing(base: assetsBase, manifestSHA256: r3.pointer.manifestSHA256))
        }
    }
}


/// Opt-in checks of the unsigned revision 3 mapping expansion (simulator evidence only).
/// Point `TEST_RUNNER_POKEMON_V2_CANDIDATE_ROOT` at the unsigned tree that
/// `pokemon_catalog_v2.py candidate` wrote. The candidate is re-signed here with
/// the fixture key only; the production key never signs anything in tests.
/// Benchmark lines print as `POKEMON_V2_CANDIDATE_BENCHMARK`; set
/// `TEST_RUNNER_POKEMON_V2_BENCHMARK_REVISION` to `2` or `3`, one per process.
final class PokemonCatalogV2CandidateTests: XCTestCase {
    private struct Candidate {
        let revision: Int
        let parentRevision: Int?
        let parentManifestSHA256: String?
        let shardSHA256ByID: [String: String]
        let finishEvidence: Data
    }

    private func candidate() throws -> Candidate {
        guard let root = ProcessInfo.processInfo.environment["POKEMON_V2_CANDIDATE_ROOT"], !root.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_POKEMON_V2_CANDIDATE_ROOT to an unsigned candidate tree")
        }
        let base = URL(fileURLWithPath: root)
        // An unsigned review candidate: read its payload as data. Its shards are
        // hash-checked here and again by the reader once re-signed below.
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: base.appendingPathComponent("manifest.json"))) as? [String: Any])
        XCTAssertEqual(payload["game"] as? String, PokemonCatalogV2.game)
        let shards = try XCTUnwrap(payload["shards"] as? [[String: Any]])
        let entry = try XCTUnwrap(shards.first { $0["id"] as? String == "finish-evidence" })
        let bytes = try Data(contentsOf: base.appendingPathComponent(try XCTUnwrap(entry["path"] as? String)))
        XCTAssertEqual(CatalogChannelWire.sha256Hex(bytes), entry["sha256"] as? String)
        return Candidate(revision: try XCTUnwrap(payload["revision"] as? Int),
            parentRevision: payload["parentRevision"] as? Int,
            parentManifestSHA256: payload["parentManifestSHA256"] as? String,
            shardSHA256ByID: Dictionary(uniqueKeysWithValues: shards.map { ($0["id"] as! String, $0["sha256"] as! String) }),
            finishEvidence: bytes)
    }

    /// The bundled corrective revision, which retains revision 2's reviewed mappings.
    private func bundledShards() throws -> (manifest: VerifiedCatalogManifest, shards: [String: Data]) {
        let (manifest, directory) = try PokemonCatalogV2.bundledManifest(keys: PokemonV2Fixture.productionKeys())
        var shards: [String: Data] = [:]
        for entry in manifest.payload.shards {
            let compressed = try Data(contentsOf: directory.appendingPathComponent(entry.path + ".deflate"))
            shards[entry.id] = try MagicCatalogV2Seed.inflateShard(compressed, expectedSize: entry.bytes)
        }
        return (manifest, shards)
    }

    func testUnsignedRevision3CandidateLoadsThroughTheReaderAndKeepsEveryRevision2Identity() throws {
        let candidate = try candidate()
        let (bundled, shards) = try bundledShards()
        XCTAssertEqual(candidate.revision, 3)
        XCTAssertEqual(candidate.parentRevision, 2)
        XCTAssertEqual(candidate.parentManifestSHA256, bundled.payload.ancestors?["2"])
        // Only the finish-evidence shard differs from the bundled catalog.
        let baseline = Dictionary(uniqueKeysWithValues: bundled.payload.shards.map { ($0.id, $0.sha256) })
        let changed = candidate.shardSHA256ByID.filter { baseline[$0.key] != $0.value }.map(\.key)
        XCTAssertEqual(changed, ["finish-evidence"])
        XCTAssertEqual(Set(baseline.keys), Set(candidate.shardSHA256ByID.keys))

        // Re-signed with the test key, served and installed by the real coordinator.
        let seed = try PokemonV2Fixture.seed.get()
        let (priv, pub) = try PokemonV2Fixture.keys()
        let r1 = try PokemonV2Fixture.release(seed, revision: 1, privateKey: priv)
        let r2 = try PokemonV2Fixture.release(seed, revision: 2, privateKey: priv,
            replacing: ["finish-evidence": shards["finish-evidence"]!], parent: (1, r1.pointer.manifestSHA256))
        let r3 = try PokemonV2Fixture.release(seed, revision: 3, privateKey: priv,
            replacing: ["finish-evidence": candidate.finishEvidence], parent: (2, r2.pointer.manifestSHA256))
        let verified = try PokemonV2Fixture.verified(r3, pub: pub)
        let contents = try PokemonCatalogV2.contents(manifest: verified) { entry in r3.shardsByPath[entry.path]! }
        XCTAssertEqual(contents.release.checklistInputSHA256, seed.contents.release.checklistInputSHA256)

        let installed = FileManager.default.temporaryDirectory.appendingPathComponent("PokemonV2Candidate-\(UUID())")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: installed) }
        var files: [String: URL] = [:]
        for entry in verified.payload.shards {
            let url = installed.appendingPathComponent(entry.sha256 + ".json")
            try r3.shardsByPath[entry.path]!.write(to: url)
            files[entry.id] = url
        }
        let rev3 = try PokemonCatalogV2.installedMarketMappings(manifest: verified, files: files)
        let rev2 = try PokemonCatalogV2.bundledMarketMappings(bundle: .main, keys: PokemonV2Fixture.productionKeys())
        XCTAssertEqual(rev2.count, 301)
        XCTAssertEqual(rev3.count, 23_917)
        // No collection price the live revision vouches for is withdrawn: every
        // revision 2 key keeps the exact same catalog price identity.
        for (key, mapping) in rev2 {
            XCTAssertEqual(rev3[key]?.catalogIdentity, mapping.catalogIdentity, key)
            XCTAssertEqual(rev3[key]?.equivalentLegacyVariantID, mapping.equivalentLegacyVariantID, key)
        }
        // The full reader and the launch-time mapping reader agree exactly.
        XCTAssertEqual(contents.marketMappings, rev3)
    }

    func testRevision3CandidateDecodeCost() throws {
        guard let selected = ProcessInfo.processInfo.environment["POKEMON_V2_BENCHMARK_REVISION"] else {
            throw XCTSkip("Set TEST_RUNNER_POKEMON_V2_BENCHMARK_REVISION to 2 or 3")
        }
        let seed = try PokemonV2Fixture.seed.get()
        let (priv, pub) = try PokemonV2Fixture.keys()
        let (_, shards) = try bundledShards()
        let finish = selected == "3" ? try candidate().finishEvidence : shards["finish-evidence"]!
        let release = try PokemonV2Fixture.release(seed, revision: 3, privateKey: priv,
                                                   replacing: ["finish-evidence": finish])
        let manifest = try PokemonV2Fixture.verified(release, pub: pub)
        let entry = try XCTUnwrap(manifest.payload.shards.first { $0.id == "finish-evidence" })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PokemonV2Bench-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("finish.json")
        try finish.write(to: url)

        func footprint() -> (current: UInt64, peak: UInt64) {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return (UInt64(info.phys_footprint), UInt64(info.ledger_phys_footprint_peak))
        }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

        // Mappings only: what the price path decodes at launch.
        let before = footprint()
        var mappingTimes: [Double] = []
        var retained: [[String: PokemonCatalogV2.MarketMapping]] = []
        for _ in 0..<7 {
            let start = ContinuousClock.now
            retained.append(try PokemonCatalogV2.installedMarketMappings(manifest: manifest,
                                                                         files: [entry.id: url]))
            mappingTimes.append((ContinuousClock.now - start) / .milliseconds(1))
        }
        let afterMappings = footprint()
        let perCopy = (Double(afterMappings.current) - Double(before.current)) / Double(retained.count)
        // Full reader, as an install validates a revision.
        var fullTimes: [Double] = []
        for _ in 0..<5 {
            let start = ContinuousClock.now
            _ = try PokemonCatalogV2.contents(manifest: manifest) { release.shardsByPath[$0.path]! }
            fullTimes.append((ContinuousClock.now - start) / .milliseconds(1))
        }
        let after = footprint()
        print(String(format: "POKEMON_V2_CANDIDATE_BENCHMARK revision=%@ mappings=%d finishBytes=%d "
            + "mappingsDecodeMedianMs=%.1f fullReaderMedianMs=%.1f retainedPerCopyMiB=%.2f peakMiB=%.1f",
            selected, retained[0].count, finish.count, median(mappingTimes), median(fullTimes),
            perCopy / 1_048_576, Double(after.peak) / 1_048_576))
    }
}
