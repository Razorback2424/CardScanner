import CryptoKit
import Foundation
import PokemonCatalogCore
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

    static let seed: Result<Seed, Error> = Result {
        let (manifest, directory) = try PokemonCatalogV2.bundledManifest()
        var shards: [String: Data] = [:]
        for entry in manifest.payload.shards {
            let compressed = try Data(contentsOf: directory.appendingPathComponent(entry.path + ".deflate"))
            shards[entry.id] = try MagicCatalogV2Seed.inflateShard(compressed, expectedSize: entry.bytes)
        }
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
                  let rows = document["checklistRows"] as? [String: Any] else { return false }
            return rows.values.contains { ($0 as? [Any])?.isEmpty == false }
        })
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

    /// A coordinator whose bundled seed is `bundled` (the real unsigned seed by default).
    private func coordinator(
        mode: CatalogChannelRolloutMode, server: PokemonV2Server, bundled: PokemonV2Server.Release? = nil
    ) throws -> PokemonCatalogCoordinator {
        let seed = try PokemonV2Fixture.seed.get()
        let (_, pub) = try PokemonV2Fixture.keys()
        let manifest = try bundled.map { try PokemonV2Fixture.verified($0, pub: pub) } ?? seed.manifest
        let shards = bundled.map { release in
            Dictionary(uniqueKeysWithValues: manifest.payload.shards.map { ($0.id, release.shardsByPath[$0.path]!) })
        } ?? seed.shardsByID
        let delivery = PokemonCatalogV2Delivery(
            mode: mode, rootURL: root.appendingPathComponent("v2"), endpoint: PokemonV2Fixture.endpoint,
            keys: [PokemonV2Fixture.keyID: pub], requireProductionKey: true, bundledManifest: manifest,
            loadBundled: { try PokemonCatalogV2.contents(manifest: manifest) { shards[$0.id]! } },
            bundledChecklistFingerprint: { try PokemonCatalogV2.bundledChecklistFingerprint() },
            cooldown: 0)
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
        let snapshotURL = try XCTUnwrap(bundled.checklistURL)
        XCTAssertEqual(try seed.contents.checklistInputs(),
                       try PokemonCatalogUpdateClient.checklistInputs(from: Data(contentsOf: snapshotURL), for: v1))
        XCTAssertEqual(seed.contents.checklistFingerprint, try PokemonCatalogV2.bundledChecklistFingerprint())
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

    func testV2StaysOffUntilModeAndDedicatedPinAreSet() throws {
        XCTAssertNil(try PokemonCatalogV2Bootstrap.delivery(bundle: .main, rootURL: root))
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
            let seed = try XCTUnwrap(Bundle.main.url(forResource: PokemonCatalogV2.seedDirectory, withExtension: nil))
            try FileManager.default.createSymbolicLink(at: url.appendingPathComponent(PokemonCatalogV2.seedDirectory),
                                                       withDestinationURL: seed)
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

    func testShadowRejectsARevisionThatChangesTheChecklistDirectory() async throws {
        let seed = try PokemonV2Fixture.seed.get()
        let (priv, _) = try PokemonV2Fixture.keys()
        let set = try PokemonV2Fixture.checklistSet(seed)
        let edited = try PokemonV2Fixture.edit(seed, set.id) { document in
            var rows = document["checklistRows"] as! [String: Any]
            let name = rows.keys.sorted().first { !(rows[$0] as! [Any]).isEmpty }!
            var list = rows[name] as! [[String: Any]]
            list[0]["name"] = "Renamed"
            rows[name] = list
            document["checklistRows"] = rows
        }
        let server = PokemonV2Server()
        await server.publish(try PokemonV2Fixture.release(seed, revision: 1, privateKey: priv,
                                                          replacing: [set.id: edited]))
        let coordinator = try coordinator(mode: .shadowValidation, server: server)
        await coordinator.loadPersistedOrBundled()
        guard case .rejected = await coordinator.refreshV2Shadow() else {
            return XCTFail("A changed checklist directory must not validate")
        }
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

    func testAuthorityRefusesAStaleReleaseOrAChangedChecklist() async throws {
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

        let set = try PokemonV2Fixture.checklistSet(seed)
        let changed = try PokemonV2Fixture.release(seed, revision: 2, privateKey: priv,
            replacing: ["meta": try PokemonV2Fixture.meta(seed, releaseRevision: 27),
                        set.id: try PokemonV2Fixture.edit(seed, set.id) { document in
                            var rows = document["checklistRows"] as! [String: Any]
                            let name = rows.keys.sorted().first { !(rows[$0] as! [Any]).isEmpty }!
                            rows[name] = (rows[name] as! [Any]).dropLast().map { $0 }
                            document["checklistRows"] = rows
                        }],
            releaseRevision: 27, parent: (1, r1.pointer.manifestSHA256))
        await server.publish(changed)
        _ = await coordinator.refresh()
        let afterChanged = await coordinator.activeCatalog
        XCTAssertEqual(afterChanged.revision, 26)
    }
}
