import CryptoKit
import Foundation
import OnePieceCatalogCore
import SwiftData
import XCTest
@testable import TradingCardScanner

private final class OnePieceV2URLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, [String: String], [Data]))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler else { return }
        let (status, headers, chunks) = handler(request)
        // Status 0 never answers, so the request times out.
        guard status != 0 else { return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
            httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private actor OnePieceV2Server {
    struct Release {
        let pointerBytes: Data
        let manifestBytes: Data
        let pointer: CatalogPointerPayload
        let manifest: CatalogManifestPayload
        let shardsByPath: [String: Data]
    }

    enum Failure { case none, pointer, manifest, shard(String), status(Int), silence }

    var current: Release?
    var failure = Failure.none

    func publish(_ release: Release) { current = release; failure = .none }
    func fail(_ failure: Failure) { self.failure = failure }

    func handle(_ request: URLRequest) -> (Int, [String: String], [Data]) {
        guard let url = request.url, let release = current else { return (404, [:], []) }
        switch failure {
        case let .status(code): return (code, [:], [])
        case .silence: return (0, [:], [])
        default: break
        }
        let path = String(url.path.dropFirst())
        if path == "one-piece/v2/current.json" {
            if case .pointer = failure { return (200, [:], [Data("{\"tampered\":1}".utf8)]) }
            return (200, ["ETag": "\"r\(release.pointer.revision)\""], [release.pointerBytes])
        }
        if path == release.pointer.manifestPath {
            if case .manifest = failure { return (200, [:], [Data("{\"tampered\":2}".utf8)]) }
            return (200, [:], [release.manifestBytes])
        }
        if let bytes = release.shardsByPath[path] {
            if case let .shard(corrupt) = failure, corrupt == path { return (200, [:], [Data("{\"tampered\":3}".utf8)]) }
            return (200, [:], [bytes])
        }
        return (404, [:], [])
    }
}

@MainActor
private final class OnePieceFlag { var value = true }

/// Hosted revisions built from the real bundled v2 seed and signed with a test key.
private enum OnePieceV2Fixture {
    static let keyID = "one-piece-production-v2-test"
    static let endpoint = URL(string: "https://catalog.invalid/one-piece/v2/current.json")!
    static let finalV1EnvelopeSHA256 = "5fe6bcd0a2e48110191849e81becf301a2cf1a4abd758e9cb18658d3a64a5809"

    static func keys() throws -> (priv: Curve25519.Signing.PrivateKey, pub: Curve25519.Signing.PublicKey) {
        let priv = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 9, count: 32))
        return (priv, priv.publicKey)
    }

    struct Seed {
        let manifest: VerifiedCatalogManifest
        let shardsByID: [String: Data]
        let registry: OnePieceCatalogRegistry
    }

    /// The production pin. The bundled seed is the signed revision 1 manifest,
    /// so it verifies only under this key.
    static var productionPin: String {
        Bundle.main.object(forInfoDictionaryKey: "ONE_PIECE_CATALOG_V2_PINNED_KEYS") as? String ?? ""
    }

    static func productionKeys() throws -> [String: Curve25519.Signing.PublicKey] {
        try OnePieceCatalogBootstrapConfiguration(mode: .remoteAuthority, pinnedKeys: productionPin,
                                                  baseURL: "https://catalog.scan-stash.com").keys
    }

    /// The unsigned seed the build generated before the signed revision 1 was
    /// bundled: the same payload with status `bundled`, no review ID and no
    /// checkpoint. Its hash is the anchor the signed revision names, so the
    /// drills below run against the exact baseline production migrated from.
    static let unsignedAnchorSHA256 = "b2c8f414879c16822dab7cef4e93d00d1a18c9d3c8b2936ad3f49019cc1e0ed1"

    static func unsignedSeedManifest(from signed: VerifiedCatalogManifest) throws -> VerifiedCatalogManifest {
        let p = signed.payload
        let payload = CatalogManifestPayload(schemaVersion: p.schemaVersion, game: p.game, revision: p.revision,
            status: CatalogChannelPublicationState.bundled.rawValue, generation: p.generation,
            policyVersion: p.policyVersion, capturedAt: p.capturedAt, totalShardBytes: p.totalShardBytes,
            summary: p.summary, shards: p.shards, reviewID: nil, parentRevision: p.parentRevision,
            parentManifestSHA256: p.parentManifestSHA256, checkpointBaseSHA256: nil,
            legacyV1AnchorSHA256: p.legacyV1AnchorSHA256, ancestors: p.ancestors)
        return try CatalogChannelWire.verifyUnsignedManifest(CatalogChannelWire.canonicalJSONData(payload),
                                                             expectedGame: OnePieceCatalogV2.game)
    }

    static let seed: Result<Seed, Error> = Result {
        let (signed, directory) = try OnePieceCatalogV2.bundledManifest(keys: productionKeys())
        let manifest = try unsignedSeedManifest(from: signed)
        var shards: [String: Data] = [:]
        for entry in manifest.payload.shards {
            let compressed = try Data(contentsOf: directory.appendingPathComponent(entry.path + ".deflate"))
            shards[entry.id] = try MagicCatalogV2Seed.inflateShard(compressed, expectedSize: entry.bytes)
        }
        let release = try OnePieceCatalogV2.release(manifest: manifest) { shards[$0.id]! }
        return Seed(manifest: manifest, shardsByID: shards,
                    registry: OnePieceCatalogV2.registry(release: release, manifest: manifest))
    }

    /// A hosted revision. Unchanged content is a valid later revision; a
    /// `nil` override drops that shard from the manifest.
    static func release(
        _ seed: Seed, revision: Int, privateKey: Curve25519.Signing.PrivateKey,
        replacing overrides: [String: Data?] = [:], anchored: Bool = true,
        parent: (revision: Int, sha256: String)? = nil
    ) throws -> OnePieceV2Server.Release {
        var entries: [CatalogShardEntry] = []
        var shardsByPath: [String: Data] = [:]
        for entry in seed.manifest.payload.shards {
            let bytes: Data
            if let override = overrides[entry.id] {
                guard let override else { continue }
                bytes = override
            } else { bytes = seed.shardsByID[entry.id]! }
            let sha = CatalogChannelWire.sha256Hex(bytes)
            let path = "one-piece/v2/shards/\(sha).json"
            entries.append(.init(id: entry.id, kind: entry.kind, path: path, sha256: sha, bytes: bytes.count,
                                 partitionKey: entry.partitionKey))
            shardsByPath[path] = bytes
        }
        entries.sort { ($0.kind.sortOrder, $0.id) < ($1.kind.sortOrder, $1.id) }
        let generation = "one-piece-drill-r\(revision)-\(shardsByPath.count)"
        let base = seed.manifest.payload
        // The meta shard binds generatedAt to the manifest's capture time.
        let payload = CatalogManifestPayload(schemaVersion: 2, game: "one-piece", revision: revision,
            status: CatalogChannelPublicationState.approved.rawValue, generation: generation,
            policyVersion: base.policyVersion, capturedAt: base.capturedAt,
            totalShardBytes: entries.reduce(0) { $0 + $1.bytes }, summary: base.summary, shards: entries,
            reviewID: "drill-\(revision)", parentRevision: parent?.revision, parentManifestSHA256: parent?.sha256,
            checkpointBaseSHA256: anchored ? seed.manifest.manifestEnvelopeSHA256 : nil,
            legacyV1AnchorSHA256: nil, ancestors: parent.map { [String($0.revision): $0.sha256] })
        let manifestBytes = try CatalogChannelWire.signEnvelope(payload: CatalogChannelWire.canonicalJSONData(payload),
                                                                keyID: keyID, privateKey: privateKey)
        let manifestSHA = CatalogChannelWire.sha256Hex(manifestBytes)
        let pointer = CatalogPointerPayload(schemaVersion: 2, game: "one-piece", revision: revision,
            status: CatalogChannelPublicationState.approved.rawValue, generation: generation,
            policyVersion: base.policyVersion, publishedAt: base.capturedAt,
            manifestPath: "one-piece/v2/manifests/\(manifestSHA).json",
            manifestSHA256: manifestSHA, manifestBytes: manifestBytes.count,
            parentRevision: parent?.revision, parentManifestSHA256: parent?.sha256, reviewID: "drill-\(revision)")
        let pointerBytes = try CatalogChannelWire.signEnvelope(payload: CatalogChannelWire.canonicalJSONData(pointer),
                                                               keyID: keyID, privateKey: privateKey)
        return .init(pointerBytes: pointerBytes, manifestBytes: manifestBytes, pointer: pointer,
                     manifest: payload, shardsByPath: shardsByPath)
    }
}

final class OnePieceCatalogV2Tests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("OnePieceV2-\(UUID())")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        OnePieceV2URLProtocol.handler = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func session(_ server: OnePieceV2Server, timeout: TimeInterval = 10) -> URLSessionConfiguration {
        OnePieceV2URLProtocol.handler = { request in
            let semaphore = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var reply: (Int, [String: String], [Data]) = (500, [:], [])
            Task { reply = await server.handle(request); semaphore.signal() }
            semaphore.wait()
            return reply
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OnePieceV2URLProtocol.self]
        configuration.timeoutIntervalForRequest = timeout
        return configuration
    }

    private static let capabilities: CardGameCapabilities = [.scan, .browse, .pricing, .sealed, .collectionWrite]

    private func coordinator(_ name: String, mode: CatalogChannelRolloutMode, configuration: URLSessionConfiguration,
                             shardStore: CatalogShardStore? = nil,
                             bundled: (manifest: VerifiedCatalogManifest, registry: OnePieceCatalogRegistry)? = nil)
        throws -> OnePieceCatalogV2Coordinator {
        let seed = try OnePieceV2Fixture.seed.get()
        return OnePieceCatalogV2Coordinator(root: root.appendingPathComponent(name), endpoint: OnePieceV2Fixture.endpoint,
            keys: [OnePieceV2Fixture.keyID: try OnePieceV2Fixture.keys().pub], mode: mode,
            bundledManifest: bundled?.manifest ?? seed.manifest, baseline: bundled?.registry ?? seed.registry,
            capabilities: Self.capabilities, configuration: configuration, cooldown: 0, shardStore: shardStore)
    }

    private static func runtime(_ registry: OnePieceCatalogRegistry, coordinator: OnePieceCatalogV2Coordinator)
        -> CardGameRuntime {
        let base = OnePieceGameRuntime(registry: registry, capabilities: capabilities).runtime
        return CardGameRuntime(descriptor: base.descriptor, variantPolicy: base.variantPolicy,
            pricing: OnePiecePriceAdapter(registry: registry, v2Coordinator: coordinator),
            recognizer: base.recognizer, catalog: base.catalog, browse: base.browse, importer: base.importer,
            priceAuthority: base.priceAuthority, activationSource: coordinator, requiresLaunchActivation: false)
    }

    @MainActor
    private func bind(_ coordinator: OnePieceCatalogV2Coordinator, container existing: ModelContainer? = nil,
                      isCurrent: @escaping @MainActor @Sendable () -> Bool = { true })
        async throws -> (ModelContainer, CardGameRuntimeContainer) {
        let container = try existing ?? ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, isStoredInMemoryOnly: true)])
        let seed = try OnePieceV2Fixture.seed.get()
        let runtimes = try CardGameRuntimeContainer(runtimes: [Self.runtime(seed.registry, coordinator: coordinator)])
        let deadline = ContinuousClock.now + .seconds(15)
        var bound = try await runtimes.bound(to: container, isCurrent: isCurrent)
        // The hosted app can hold the write serializer during its own startup.
        while bound.runtime(for: .onePiece) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            bound = try await runtimes.bound(to: container, isCurrent: isCurrent)
        }
        _ = try XCTUnwrap(bound.runtime(for: .onePiece))
        return (container, bound)
    }

    private func settle(_ coordinator: OnePieceCatalogV2Coordinator,
                        _ first: CatalogChannelRefreshResult) async throws -> CatalogChannelRefreshResult {
        var result = first
        let deadline = ContinuousClock.now + .seconds(15)
        while case .pendingActivation = result, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            result = await coordinator.reconcilePendingActivation()
        }
        return result
    }

    private func setShard(_ seed: OnePieceV2Fixture.Seed, _ code: String = "OP01") throws -> CatalogShardEntry {
        try XCTUnwrap(seed.manifest.payload.shards.first { $0.kind == .set && $0.partitionKey == code })
    }

    // MARK: - Seed and reader

    func testBundledSeedIsTheFinalSignedV1Revision9Baseline() throws {
        let seed = try OnePieceV2Fixture.seed.get()
        let payload = seed.manifest.payload
        XCTAssertEqual(payload.legacyV1AnchorSHA256, OnePieceV2Fixture.finalV1EnvelopeSHA256)
        XCTAssertEqual(payload.summary["v1Revision"], .int(9))
        XCTAssertEqual(payload.summary["printings"], .int(7_031))
        XCTAssertEqual(payload.summary["canonicalCards"], .int(2_969))
        XCTAssertEqual(payload.summary["sets"], .int(62))
        XCTAssertEqual(payload.shards.count, 67)
        XCTAssertEqual(seed.registry.release.revision, 9)
        XCTAssertEqual(seed.registry.printingByID.count, 7_031)
    }

    func testReaderRefusesCorruptMisplacedOrMissingShards() throws {
        let seed = try OnePieceV2Fixture.seed.get()
        let manifest = seed.manifest
        XCTAssertThrowsError(try OnePieceCatalogV2.release(manifest: manifest) { entry in
            entry.id == "cards" ? Data("{}".utf8) : seed.shardsByID[entry.id]!
        }) { XCTAssertEqual($0 as? OnePieceCatalogV2.LoadError, .invalidShard("cards")) }

        // OP02's printings served as OP01's shard: hashes are checked first.
        let op01 = try setShard(seed), op02 = try setShard(seed, "OP02")
        XCTAssertThrowsError(try OnePieceCatalogV2.release(manifest: manifest) { entry in
            entry.id == op01.id ? seed.shardsByID[op02.id]! : seed.shardsByID[entry.id]!
        }) { XCTAssertEqual($0 as? OnePieceCatalogV2.LoadError, .invalidShard(op01.id)) }

        // A manifest that omits a set no longer matches its own summary.
        let payload = manifest.payload
        let dropped = CatalogManifestPayload(schemaVersion: 2, game: "one-piece", revision: payload.revision,
            status: payload.status, generation: payload.generation, policyVersion: payload.policyVersion,
            capturedAt: payload.capturedAt, totalShardBytes: payload.totalShardBytes - op01.bytes,
            summary: payload.summary, shards: payload.shards.filter { $0.id != op01.id })
        let unbound = VerifiedCatalogManifest(envelope: nil, payload: dropped, rawBytes: Data(),
                                              manifestEnvelopeSHA256: String(repeating: "0", count: 64), keyID: nil)
        XCTAssertThrowsError(try OnePieceCatalogV2.release(manifest: unbound) { seed.shardsByID[$0.id]! }) {
            XCTAssertEqual($0 as? OnePieceCatalogV2.LoadError, .invalidManifest)
        }
    }

    // MARK: - Bootstrap and pins

    private func fakeBundle(_ info: [String: String], v1Seed: Bool = true) throws -> Bundle {
        let url = root.appendingPathComponent("Fake-\(UUID()).bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var plist = ["CFBundleIdentifier": "test.one-piece.v2", "CFBundlePackageType": "BNDL",
                     "ONE_PIECE_CATALOG_BASE_URL": "https://catalog.scan-stash.com"]
        plist.merge(info) { $1 }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Info.plist"))
        let seed = try XCTUnwrap(Bundle.main.url(forResource: OnePieceCatalogV2.seedDirectory, withExtension: nil))
        try FileManager.default.copyItem(at: seed, to: url.appendingPathComponent(OnePieceCatalogV2.seedDirectory))
        if v1Seed {
            let v1 = try XCTUnwrap(Bundle.main.url(forResource: "one-piece-catalog-release", withExtension: "json"))
            try FileManager.default.createSymbolicLink(at: url.appendingPathComponent(v1.lastPathComponent),
                                                       withDestinationURL: v1)
        }
        return try XCTUnwrap(Bundle(url: url))
    }

    private func pin(_ key: Curve25519.Signing.PublicKey, id: String = OnePieceV2Fixture.keyID) -> String {
        "\(id):\(key.rawRepresentation.base64EncodedString())"
    }

    func testProductionIsV2AuthorityOnTheBundledSignedRevision1() throws {
        let mode = Bundle.main.object(forInfoDictionaryKey: "ONE_PIECE_CATALOG_V2_ROLLOUT_MODE") as? String
        XCTAssertEqual(mode, "remoteAuthority")
        let runtime = try XCTUnwrap(OnePieceCatalogBootstrap.configuredRuntime(bundle: .main))
        XCTAssertTrue(runtime.activationSource is OnePieceCatalogV2Coordinator)
        let pins = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "ONE_PIECE_CATALOG_V2_PINNED_KEYS") as? String)
        XCTAssertTrue(pins.hasPrefix("one-piece-production-v2-2026-12-08-01:"))
        // The seed is exactly the signed revision 1 manifest that R2 serves.
        let (manifest, _) = try OnePieceCatalogV2.bundledManifest(keys: OnePieceV2Fixture.productionKeys())
        XCTAssertNotNil(manifest.envelope)
        XCTAssertThrowsError(try OnePieceCatalogV2.bundledManifest(), "The signed seed needs the pinned key")
        XCTAssertEqual(manifest.manifestEnvelopeSHA256,
                       "54fce00455693745f4e18e0b9c361db8f076c783811fdc1b0b03c2fdb65edbe9")
        XCTAssertEqual(manifest.payload.revision, 1)
        XCTAssertEqual(manifest.payload.checkpointBaseSHA256, OnePieceV2Fixture.unsignedAnchorSHA256)
        XCTAssertEqual(try OnePieceV2Fixture.seed.get().manifest.manifestEnvelopeSHA256,
                       OnePieceV2Fixture.unsignedAnchorSHA256, "The drills' baseline is the anchor production signed")
        let production = try XCTUnwrap(runtime.catalog as? OnePieceCatalogAdapter).registry
        XCTAssertEqual(production.printingByID.count, 7_031)
    }

    func testV2BootstrapRefusesEmptyReusedMisnamedOrUnsignedAuthority() throws {
        let legacy = try OnePieceCatalogBootstrapConfiguration.configured(bundle: .main)
        let v1Key = try XCTUnwrap(legacy.keys.values.first)
        let pub = try OnePieceV2Fixture.keys().pub
        func attempt(_ pins: String, _ mode: CatalogChannelRolloutMode = .remoteAuthority) throws -> CardGameRuntime {
            try OnePieceCatalogBootstrap.v2Runtime(bundle: fakeBundle(["ONE_PIECE_CATALOG_V2_PINNED_KEYS": pins]),
                legacy: legacy, mode: mode, root: root)
        }
        XCTAssertThrowsError(try attempt("")) {
            XCTAssertEqual($0 as? OnePieceCatalogBootstrapConfiguration.ConfigurationError, .missingKeys)
        }
        XCTAssertThrowsError(try attempt(pin(v1Key))) {
            XCTAssertEqual($0 as? OnePieceCatalogBootstrapConfiguration.ConfigurationError, .reusedKey,
                           "The v1 production key may never sign v2")
        }
        XCTAssertThrowsError(try attempt(pin(pub, id: "one-piece-production-2026-12-08-01"))) {
            XCTAssertEqual($0 as? OnePieceCatalogBootstrapConfiguration.ConfigurationError, .invalidOrigin)
        }
        // The bundled seed is signed by the production key, so a build pinning
        // any other key cannot start remote authority.
        XCTAssertThrowsError(try attempt(pin(pub))) {
            guard case .untrustedKeyID("one-piece-production-v2-2026-12-08-01")? = $0 as? CatalogChannelWireError else {
                return XCTFail("Expected the production key to be untrusted, got \($0)")
            }
        }
    }

    func testShadowLaunchDecodesOnlyV1AndAuthorityLaunchNeedsNoV1Seed() async throws {
        let legacy = try OnePieceCatalogBootstrapConfiguration.configured(bundle: .main)
        let (priv, pub) = try OnePieceV2Fixture.keys()
        let pins = ["ONE_PIECE_CATALOG_V2_PINNED_KEYS": pin(pub) + "," + OnePieceV2Fixture.productionPin]
        let shadow = try OnePieceCatalogBootstrap.v2Runtime(bundle: fakeBundle(pins), legacy: legacy,
                                                            mode: .shadowValidation, root: root)
        XCTAssertTrue(shadow.activationSource is OnePieceCatalogV2Coordinator)
        let v1URL = try XCTUnwrap(Bundle.main.url(forResource: "one-piece-catalog-release", withExtension: "json"))
        let v1 = try OnePieceCatalogBootstrap.runtime(configuration: legacy, seed: Data(contentsOf: v1URL),
                                                      root: root.appendingPathComponent("v1"))
        let v1Generation = try XCTUnwrap(v1?.catalog?.generation)
        XCTAssertEqual(shadow.catalog?.generation, v1Generation, "Shadow keeps the v1 catalog as authority")
        XCTAssertThrowsError(try OnePieceCatalogBootstrap.v2Runtime(bundle: fakeBundle(pins, v1Seed: false),
                                                                     legacy: legacy, mode: .shadowValidation, root: root))

        // A signed seed launches authority with no v1 seed in the bundle at all.
        let seed = try OnePieceV2Fixture.seed.get()
        let signed = try refreshedBundle(try OnePieceV2Fixture.release(seed, revision: 1, privateKey: priv),
                                         info: pins, v1Seed: false)
        let authority = try OnePieceCatalogBootstrap.v2Runtime(bundle: signed, legacy: legacy,
                                                               mode: .remoteAuthority, root: root)
        let coordinator = try XCTUnwrap(authority.activationSource as? OnePieceCatalogV2Coordinator)
        let snapshot = await coordinator.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 1)
        XCTAssertTrue(authority.pricing is OnePiecePriceAdapter)
        XCTAssertTrue(authority.descriptor.capabilities.contains(.collectionWrite))
    }

    // MARK: - Seed refresh

    /// A fake app bundle whose seed is the exact signed manifest of `release`.
    private func refreshedBundle(_ release: OnePieceV2Server.Release, info: [String: String] = [:],
                                 v1Seed: Bool = true) throws -> Bundle {
        let bundle = try fakeBundle(info, v1Seed: v1Seed)
        let seed = try XCTUnwrap(bundle.url(forResource: OnePieceCatalogV2.seedDirectory, withExtension: nil))
        try release.manifestBytes.write(to: seed.appendingPathComponent("manifest.json"))
        for (path, bytes) in release.shardsByPath {
            let url = seed.appendingPathComponent(path + ".deflate")
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // NSData's zlib is raw DEFLATE, the format the seed uses.
            try (bytes as NSData).compressed(using: .zlib).write(to: url)
        }
        return bundle
    }

    @MainActor
    func testSignedSeedBecomesTheBaselineAndKeepsAncestry() async throws {
        let seed = try OnePieceV2Fixture.seed.get()
        let (priv, pub) = try OnePieceV2Fixture.keys()
        let r1 = try OnePieceV2Fixture.release(seed, revision: 1, privateKey: priv)
        let r2 = try OnePieceV2Fixture.release(seed, revision: 2, privateKey: priv, parent: (1, r1.pointer.manifestSHA256))
        let r3 = try OnePieceV2Fixture.release(seed, revision: 3, privateKey: priv, parent: (2, r2.pointer.manifestSHA256))

        let bundle = try refreshedBundle(r2)
        XCTAssertThrowsError(try OnePieceCatalogV2.bundledRelease(bundle: bundle)) {
            XCTAssertEqual($0 as? CatalogChannelWireError, .untrustedKeyID(OnePieceV2Fixture.keyID))
        }
        XCTAssertThrowsError(try OnePieceCatalogV2.bundledRelease(bundle: bundle,
            keys: [OnePieceV2Fixture.keyID: Curve25519.Signing.PrivateKey().publicKey]))
        let refreshed = try OnePieceCatalogV2.bundledRelease(bundle: bundle, keys: [OnePieceV2Fixture.keyID: pub])
        XCTAssertEqual(refreshed.manifest.manifestEnvelopeSHA256, r2.pointer.manifestSHA256)
        XCTAssertEqual(refreshed.release, seed.registry.release)
        let refreshedRegistry = OnePieceCatalogV2.registry(release: refreshed.release, manifest: refreshed.manifest)

        // An install anchored to the generated seed activated revision 1.
        let server = OnePieceV2Server()
        let configuration = session(server)
        await server.publish(r1)
        do {
            let older = try coordinator("upgrade", mode: .remoteAuthority, configuration: configuration)
            let bound = try await bind(older)
            defer { _ = bound }
            let result = try await settle(older, await older.refresh(force: true))
            XCTAssertEqual(result, .activated(revision: 1, previousRevision: nil))
        }

        // The app update bundles revision 2: it supersedes stored revision 1.
        let upgraded = try coordinator("upgrade", mode: .remoteAuthority, configuration: configuration,
                                       bundled: (refreshed.manifest, refreshedRegistry))
        let bound = try await bind(upgraded)
        defer { _ = bound }
        var snapshot = await upgraded.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 2)
        await server.publish(r2)
        let current = await upgraded.refresh(force: true)
        XCTAssertEqual(current, .alreadyCurrent(revision: 2))
        await server.publish(r1)
        if case .rejected = await upgraded.refresh(force: true) {} else { XCTFail("Revision 1 must not replace the seed") }

        await server.publish(r3)
        let installed = try await settle(upgraded, await upgraded.refresh(force: true))
        guard case .activated(revision: 3, _) = installed else { return XCTFail("Revision 3 must install: \(installed)") }
        snapshot = await upgraded.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 3)

        let fresh = try coordinator("fresh", mode: .remoteAuthority, configuration: configuration,
                                    bundled: (refreshed.manifest, refreshedRegistry))
        let freshBound = try await bind(fresh)
        defer { _ = freshBound }
        let freshResult = try await settle(fresh, await fresh.refresh(force: true))
        XCTAssertEqual(freshResult, .activated(revision: 3, previousRevision: nil))
    }

    // MARK: - Shadow validation

    func testShadowValidationChecksHostedRevisionsWithoutInstallingThem() async throws {
        let seed = try OnePieceV2Fixture.seed.get()
        let (priv, _) = try OnePieceV2Fixture.keys()
        let server = OnePieceV2Server()
        let shadow = try coordinator("shadow", mode: .shadowValidation, configuration: session(server))
        await server.publish(try OnePieceV2Fixture.release(seed, revision: 1, privateKey: priv))
        let validated = await shadow.refresh(force: true)
        XCTAssertEqual(validated, .shadowValidated(revision: 1))
        let activeRevision = await shadow.channel.activeRevision()
        XCTAssertNil(activeRevision)
        let registry = await shadow.registry()
        XCTAssertEqual(registry.generation, seed.registry.generation)

        let dropped = try setShard(seed).id
        await server.publish(try OnePieceV2Fixture.release(seed, revision: 2, privateKey: priv, replacing: [dropped: nil]))
        if case .rejected = await shadow.refresh(force: true) {} else { XCTFail("Dropped printings must fail shadow validation") }
    }

    // MARK: - Authority, collection and drills

    @MainActor
    func testExistingCollectionSurvivesCutoverAndOfflineRelaunch() async throws {
        let seed = try OnePieceV2Fixture.seed.get()
        // Rows and quotes written under the shipping v1 runtime.
        let v1 = try XCTUnwrap(OnePieceCatalogBootstrap.configuredRuntime(bundle: .main)?.catalog as? OnePieceCatalogAdapter)
        let printing = try XCTUnwrap(v1.registry.printingByID.values.filter { printing in
            printing.status == .verified && printing.language == "en"
                && printing.marketMappings.contains { $0.status == .exact && $0.provider == "tcgplayer" }
        }.min { $0.id.uuidString < $1.id.uuidString })
        let mapping = try XCTUnwrap(printing.marketMappings.first { $0.status == .exact && $0.provider == "tcgplayer" })
        let finish: PhysicalVariant = mapping.variantID == "foil" ? .foil : .normal
        let card = try v1.resolution(forPrintingID: printing.id).card
        let key = card.collectionKey(variant: finish)
        let priceKey = PriceRecord.key(game: .onePiece, printingID: card.providerID, variantID: finish.id)
        let identity = OnePiecePriceAdapter.mappingIdentity(mapping)
        XCTAssertEqual(OnePiecePriceAdapter.priceAuthority(v1.registry).identityByPriceKey[priceKey], identity)
        let storeURL = root.appendingPathComponent("collection.store")
        func openCollection() throws -> ModelContainer {
            try ModelContainer(for: CollectionStorageModelSchema.full, configurations: [
                ModelConfiguration(schema: CollectionStorageModelSchema.full, url: storeURL, cloudKitDatabase: .none)
            ])
        }
        do {
            let store = try openCollection()
            let raw = CollectedCard(card: card, resolved: .init(variant: finish, resolution: .userConfirmed))
            raw.quantity = 2
            let graded = CollectedCard(card: card, resolved: .init(variant: finish, resolution: .userConfirmed))
            graded.gradingCompanyRaw = GradingCompany.psa.rawValue
            graded.gradeRaw = "10"
            store.mainContext.insert(raw)
            store.mainContext.insert(graded)
            let price = PriceRecord(key: priceKey, game: .onePiece, printingID: card.providerID, variantID: finish.id)
            XCTAssertTrue(price.apply(NormalizedPrice(unitMarketPriceUSD: 4, currencyCode: "USD", source: .tcgCSV,
                sourceVariantID: "tcgplayer:\(mapping.productID):\(mapping.providerVariantID ?? "")",
                sourceUpdatedAt: .now, fetchedAt: .now, catalogIdentity: identity)))
            store.mainContext.insert(price)
            try store.mainContext.save()
        }

        let (priv, _) = try OnePieceV2Fixture.keys()
        let server = OnePieceV2Server()
        let configuration = session(server)
        await server.publish(try OnePieceV2Fixture.release(seed, revision: 1, privateKey: priv))
        do {
            let authority = try coordinator("cutover", mode: .remoteAuthority, configuration: configuration)
            let bound = try await bind(authority, container: try openCollection())
            defer { _ = bound }
            let result = try await settle(authority, await authority.refresh(force: true))
            XCTAssertEqual(result, .activated(revision: 1, previousRevision: nil))
            let active = await authority.registry()
            let resolved = try OnePieceCatalogAdapter(registry: active).resolution(forPrintingID: printing.id).card
            XCTAssertEqual(resolved.collectionKey(variant: finish), key)
            XCTAssertEqual(resolved.providerID, card.providerID)
            XCTAssertEqual(OnePiecePriceAdapter.priceAuthority(active).identityByPriceKey[priceKey], identity)
        }

        // Offline relaunch restores the acknowledged revision.
        await server.fail(.status(503))
        let reopened = try coordinator("cutover", mode: .remoteAuthority, configuration: configuration)
        let collection = try openCollection()
        let bound = try await bind(reopened, container: collection)
        defer { _ = bound }
        let snapshot = await reopened.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 1)
        let rows = try collection.mainContext.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.collectionKey == key && $0.providerID == card.providerID })
        XCTAssertEqual(rows.map(\.quantity).sorted(), [1, 2])
        let graded = try XCTUnwrap(rows.first { $0.gradingCompanyRaw != nil })
        XCTAssertEqual(graded.gradingCompany, .psa)
        XCTAssertEqual(graded.gradeRaw, "10")
        let quote = try XCTUnwrap(collection.mainContext.fetch(FetchDescriptor<PriceRecord>()).first)
        XCTAssertEqual(quote.unitMarketPriceUSD, 4)
        XCTAssertNil(quote.invalidatedAt, "An unchanged mapping must keep its managed price")
    }

    @MainActor
    func testDrillsFreshOfflineInstallProviderFailuresCorruptionAndUntrustedAncestryFailClosed() async throws {
        let seed = try OnePieceV2Fixture.seed.get()
        let (priv, _) = try OnePieceV2Fixture.keys()
        let server = OnePieceV2Server()
        let authority = try coordinator("drills", mode: .remoteAuthority, configuration: session(server, timeout: 1))
        let bound = try await bind(authority)
        defer { _ = bound }

        // Fresh offline install: the bundled seed serves every printing.
        await server.fail(.status(503))
        if case .rejected = await authority.refresh(force: true) {} else { XCTFail("Offline refresh must reject") }
        var snapshot = await authority.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 0)
        let offline = await authority.registry()
        XCTAssertEqual(offline.printingByID.count, 7_031)

        let release = try OnePieceV2Fixture.release(seed, revision: 1, privateKey: priv)
        await server.publish(release)
        // Provider bandwidth outage (509) and a timeout.
        for failure in [OnePieceV2Server.Failure.status(509), .silence] {
            await server.fail(failure)
            if case .rejected = await authority.refresh(force: true) {} else { XCTFail("\(failure) must reject") }
        }
        let shard = try XCTUnwrap(release.manifest.shards.first { $0.kind == .set }).path
        for failure in [OnePieceV2Server.Failure.pointer, .manifest, .shard(shard)] {
            await server.fail(failure)
            if case .rejected = await authority.refresh(force: true) {} else { XCTFail("\(failure) must reject") }
        }
        await server.publish(try OnePieceV2Fixture.release(seed, revision: 1, privateKey: priv, anchored: false))
        if case .rejected = await authority.refresh(force: true) {} else { XCTFail("Unanchored revision must reject") }
        await server.publish(try OnePieceV2Fixture.release(seed, revision: 1, privateKey: Curve25519.Signing.PrivateKey()))
        if case .rejected = await authority.refresh(force: true) {} else { XCTFail("Unpinned key must reject") }
        snapshot = await authority.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 0, "No failure may change the installed catalog")
        let activeRevision = await authority.channel.activeRevision()
        XCTAssertNil(activeRevision)

        await server.publish(release)
        let installed = try await settle(authority, await authority.refresh(force: true))
        XCTAssertEqual(installed, .activated(revision: 1, previousRevision: nil))

        let dropped = try setShard(seed).id
        await server.publish(try OnePieceV2Fixture.release(seed, revision: 2, privateKey: priv,
            replacing: [dropped: nil], parent: (1, release.pointer.manifestSHA256)))
        if case .rejected = await authority.refresh(force: true) {} else { XCTFail("Dropped printings must reject") }
        snapshot = await authority.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 1)
    }

    @MainActor
    func testDrillsLowDiskAndInterruptedActivation() async throws {
        let seed = try OnePieceV2Fixture.seed.get()
        let (priv, _) = try OnePieceV2Fixture.keys()
        let server = OnePieceV2Server()
        let configuration = session(server)
        await server.publish(try OnePieceV2Fixture.release(seed, revision: 1, privateKey: priv))

        let lowDisk = try coordinator("lowdisk", mode: .remoteAuthority, configuration: configuration,
            shardStore: CatalogShardStore(rootURL: root.appendingPathComponent("lowdisk-shards"),
                safetyMarginBytes: 50 * 1_024 * 1_024, freeDiskSpaceBytes: { _ in 10 * 1_024 * 1_024 }))
        let lowDiskBound = try await bind(lowDisk)
        defer { _ = lowDiskBound }
        if case .rejected = await lowDisk.refresh(force: true) {} else { XCTFail("Low disk must reject") }
        let lowDiskRevision = await lowDisk.channel.activeRevision()
        XCTAssertNil(lowDiskRevision)

        let accepting = OnePieceFlag()
        let interrupted = try coordinator("interrupted", mode: .remoteAuthority, configuration: configuration)
        let interruptedBound = try await bind(interrupted, isCurrent: { accepting.value })
        defer { _ = interruptedBound }
        accepting.value = false
        let pending = await interrupted.refresh(force: true)
        XCTAssertEqual(pending, .pendingActivation(revision: 1))
        var snapshot = await interrupted.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 0)

        await server.fail(.status(503))
        accepting.value = true
        let relaunched = try coordinator("interrupted", mode: .remoteAuthority, configuration: configuration)
        let relaunchedBound = try await bind(relaunched)
        defer { _ = relaunchedBound }
        let reconciled = try await settle(relaunched, await relaunched.reconcilePendingActivation())
        XCTAssertEqual(reconciled, .activated(revision: 1, previousRevision: nil))
        snapshot = await relaunched.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 1)
    }
}

/// Opt-in measurements for the activation decision (simulator evidence only).
/// Run with `TEST_RUNNER_RUN_ONE_PIECE_V2_BENCHMARK=1`; results print as
/// `ONE_PIECE_V2_BENCHMARK` lines. Select one method per process for clean memory.
final class OnePieceCatalogV2BenchmarkTests: XCTestCase {
    private func skipUnlessRequested() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_ONE_PIECE_V2_BENCHMARK"] == "1",
                          "Set TEST_RUNNER_RUN_ONE_PIECE_V2_BENCHMARK=1 to measure")
    }

    private func footprint() -> (current: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return (UInt64(info.phys_footprint), UInt64(info.ledger_phys_footprint_peak))
    }

    private func measureDecode(_ label: String, _ decode: () throws -> OnePieceCatalogRegistry) throws {
        var durations: [Double] = []
        var retained: [OnePieceCatalogRegistry] = []
        let before = footprint()
        for _ in 0..<5 {
            let start = ContinuousClock.now
            let registry = try decode()
            let elapsed = start.duration(to: .now)
            durations.append(Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15)
            if retained.isEmpty { retained.append(registry) }
        }
        let after = footprint()
        durations.sort()
        print(String(format: "ONE_PIECE_V2_BENCHMARK %@ decode_ms median=%.1f min=%.1f max=%.1f "
                     + "retained_footprint_delta_mb=%.1f peak_mb=%.1f", label, durations[2], durations[0],
                     durations[4], (Double(after.current) - Double(before.current)) / 1_048_576,
                     Double(after.peak) / 1_048_576))
        XCTAssertEqual(retained.first?.printingByID.count, 7_031)
    }

    func testMeasureV1SeedDecode() throws {
        try skipUnlessRequested()
        let settings = try OnePieceCatalogBootstrapConfiguration.configured(bundle: .main)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "one-piece-catalog-release", withExtension: "json"))
        try measureDecode("v1seed") {
            let envelope = try JSONDecoder().decode(OnePieceCatalogReleaseEnvelope.self, from: Data(contentsOf: url))
            return OnePieceCatalogRegistry(verifiedRelease: try OnePieceCatalogSignature.verify(envelope,
                                                                                            trustedKeys: settings.keys))
        }
    }

    func testMeasureV2SeedDecode() throws {
        try skipUnlessRequested()
        try measureDecode("v2seed") {
            let bundled = try OnePieceCatalogV2.bundledRelease()
            return OnePieceCatalogV2.registry(release: bundled.release, manifest: bundled.manifest)
        }
    }

    /// Replaceable storage at its peak: an active revision plus a staged one
    /// in which every shard changed, waiting for the collection.
    @MainActor
    func testMeasureReplaceableStoragePeak() async throws {
        try skipUnlessRequested()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OnePieceV2Bench-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let seed = try OnePieceV2Fixture.seed.get()
        let (priv, pub) = try OnePieceV2Fixture.keys()
        let server = OnePieceV2Server()
        OnePieceV2URLProtocol.handler = { request in
            let semaphore = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var reply: (Int, [String: String], [Data]) = (500, [:], [])
            Task { reply = await server.handle(request); semaphore.signal() }
            semaphore.wait()
            return reply
        }
        defer { OnePieceV2URLProtocol.handler = nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OnePieceV2URLProtocol.self]
        let capabilities: CardGameCapabilities = [.scan, .browse, .pricing, .sealed, .collectionWrite]
        let coordinator = OnePieceCatalogV2Coordinator(root: root, endpoint: OnePieceV2Fixture.endpoint,
            keys: [OnePieceV2Fixture.keyID: pub], mode: .remoteAuthority, bundledManifest: seed.manifest,
            baseline: seed.registry, capabilities: capabilities, configuration: configuration, cooldown: 0)
        let base = OnePieceGameRuntime(registry: seed.registry, capabilities: capabilities).runtime
        let runtime = CardGameRuntime(descriptor: base.descriptor, variantPolicy: base.variantPolicy,
            catalog: base.catalog, priceAuthority: base.priceAuthority, activationSource: coordinator,
            requiresLaunchActivation: false)
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, isStoredInMemoryOnly: true)])
        let accepting = OnePieceFlag()
        let runtimes = try CardGameRuntimeContainer(runtimes: [runtime])
        var bound = try await runtimes.bound(to: container, isCurrent: { accepting.value })
        while bound.runtime(for: .onePiece) == nil {
            try await Task.sleep(for: .milliseconds(100))
            bound = try await runtimes.bound(to: container, isCurrent: { accepting.value })
        }
        defer { _ = bound }
        func bytes() throws -> Int {
            let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
            var total = 0
            for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys))! {
                let values = try url.resourceValues(forKeys: keys)
                if values.isRegularFile == true { total += values.totalFileAllocatedSize ?? 0 }
            }
            return total
        }
        let r1 = try OnePieceV2Fixture.release(seed, revision: 1, privateKey: priv)
        await server.publish(r1)
        var result = await coordinator.refresh(force: true)
        while case .pendingActivation = result {
            try await Task.sleep(for: .milliseconds(100))
            result = await coordinator.reconcilePendingActivation()
        }
        XCTAssertEqual(result, .activated(revision: 1, previousRevision: nil))
        let active = try bytes()
        accepting.value = false
        // Trailing whitespace keeps every JSON shard valid and changes each hash.
        var overrides: [String: Data?] = [:]
        for entry in seed.manifest.payload.shards { overrides[entry.id] = seed.shardsByID[entry.id]! + Data([0x20]) }
        await server.publish(try OnePieceV2Fixture.release(seed, revision: 2, privateKey: priv, replacing: overrides,
                                                           parent: (1, r1.pointer.manifestSHA256)))
        let pending = await coordinator.refresh(force: true)
        let peak = try bytes()
        print(String(format: "ONE_PIECE_V2_BENCHMARK storage active_mb=%.1f staged_peak_mb=%.1f result=%@",
                     Double(active) / 1_048_576, Double(peak) / 1_048_576, String(describing: pending)))
        XCTAssertLessThan(peak, 300 * 1_048_576)
    }
}
