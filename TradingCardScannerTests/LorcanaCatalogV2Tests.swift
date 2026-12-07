import CryptoKit
import Foundation
import SwiftData
import XCTest
@testable import TradingCardScanner

private final class LorcanaV2URLProtocol: URLProtocol {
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

private actor LorcanaV2Server {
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
        if path == "lorcana/v2/current.json" {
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
private final class Flag { var value = true }

/// Hosted revisions built from the real bundled v2 seed and signed with a test key.
private enum LorcanaV2Fixture {
    static let keyID = "lorcana-production-k1"
    static let endpoint = URL(string: "https://catalog.invalid/lorcana/v2/current.json")!

    static func keys() throws -> (priv: Curve25519.Signing.PrivateKey, pub: Curve25519.Signing.PublicKey) {
        let priv = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 7, count: 32))
        return (priv, priv.publicKey)
    }

    struct Seed {
        let manifest: VerifiedCatalogManifest
        let shardsByID: [String: Data]
        let catalog: LorcanaDiscoveryCatalog
    }

    static let seed: Result<Seed, Error> = Result {
        let (manifest, directory) = try LorcanaCatalogV2Seed.manifest()
        var shards: [String: Data] = [:]
        for entry in manifest.payload.shards {
            let compressed = try Data(contentsOf: directory.appendingPathComponent(entry.path + ".deflate"))
            shards[entry.id] = try MagicCatalogV2Seed.inflateShard(compressed, expectedSize: entry.bytes)
        }
        return Seed(manifest: manifest, shardsByID: shards, catalog: try LorcanaCatalogV2Seed.load().catalog)
    }

    /// The seed's meta shard with a later review time: a valid content change.
    static func laterMeta(_ seed: Seed, days: Double) throws -> Data {
        var meta = try XCTUnwrap(JSONSerialization.jsonObject(with: seed.shardsByID["meta"]!) as? [String: Any])
        meta["reviewedAt"] = try XCTUnwrap(meta["reviewedAt"] as? Double) + days * 86_400
        return try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func release(
        _ seed: Seed, revision: Int, privateKey: Curve25519.Signing.PrivateKey,
        replacing overrides: [String: Data?] = [:], anchored: Bool = true,
        parent: (revision: Int, sha256: String)? = nil, capturedAt: String = "2026-12-01T00:00:00Z"
    ) throws -> LorcanaV2Server.Release {
        var entries: [CatalogShardEntry] = []
        var shardsByPath: [String: Data] = [:]
        for entry in seed.manifest.payload.shards {
            let bytes: Data
            if let override = overrides[entry.id] {
                guard let override else { continue }
                bytes = override
            } else { bytes = seed.shardsByID[entry.id]! }
            let sha = CatalogChannelWire.sha256Hex(bytes)
            let path = "lorcana/v2/shards/\(sha).json"
            entries.append(.init(id: entry.id, kind: entry.kind, path: path, sha256: sha, bytes: bytes.count,
                                 partitionKey: entry.partitionKey))
            shardsByPath[path] = bytes
        }
        entries.sort { ($0.kind.sortOrder, $0.id) < ($1.kind.sortOrder, $1.id) }
        let generation = "lorcana-en-drill-r\(revision)-\(shardsByPath.count)"
        let policy = seed.manifest.payload.policyVersion
        let payload = CatalogManifestPayload(schemaVersion: 2, game: "lorcana", revision: revision,
            status: CatalogChannelPublicationState.approved.rawValue, generation: generation, policyVersion: policy,
            capturedAt: capturedAt, totalShardBytes: entries.reduce(0) { $0 + $1.bytes },
            summary: seed.manifest.payload.summary, shards: entries, reviewID: "drill-\(revision)",
            parentRevision: parent?.revision, parentManifestSHA256: parent?.sha256,
            checkpointBaseSHA256: anchored ? seed.manifest.manifestEnvelopeSHA256 : nil,
            legacyV1AnchorSHA256: nil, ancestors: parent.map { [String($0.revision): $0.sha256] })
        let manifestBytes = try CatalogChannelWire.signEnvelope(payload: CatalogChannelWire.canonicalJSONData(payload),
                                                                keyID: keyID, privateKey: privateKey)
        let manifestSHA = CatalogChannelWire.sha256Hex(manifestBytes)
        let pointer = CatalogPointerPayload(schemaVersion: 2, game: "lorcana", revision: revision,
            status: CatalogChannelPublicationState.approved.rawValue, generation: generation, policyVersion: policy,
            publishedAt: capturedAt, manifestPath: "lorcana/v2/manifests/\(manifestSHA).json",
            manifestSHA256: manifestSHA, manifestBytes: manifestBytes.count,
            parentRevision: parent?.revision, parentManifestSHA256: parent?.sha256, reviewID: "drill-\(revision)")
        let pointerBytes = try CatalogChannelWire.signEnvelope(payload: CatalogChannelWire.canonicalJSONData(pointer),
                                                               keyID: keyID, privateKey: privateKey)
        return .init(pointerBytes: pointerBytes, manifestBytes: manifestBytes, pointer: pointer,
                     manifest: payload, shardsByPath: shardsByPath)
    }
}

final class LorcanaCatalogV2Tests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LorcanaV2-\(UUID())")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        LorcanaV2URLProtocol.handler = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func session(_ server: LorcanaV2Server, timeout: TimeInterval = 10) -> URLSessionConfiguration {
        LorcanaV2URLProtocol.handler = { request in
            let semaphore = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var reply: (Int, [String: String], [Data]) = (500, [:], [])
            Task { reply = await server.handle(request); semaphore.signal() }
            semaphore.wait()
            return reply
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LorcanaV2URLProtocol.self]
        configuration.timeoutIntervalForRequest = timeout
        return configuration
    }

    private func coordinator(_ name: String, mode: CatalogChannelRolloutMode, configuration: URLSessionConfiguration,
                             shardStore: CatalogShardStore? = nil,
                             bundled: (manifest: VerifiedCatalogManifest, catalog: LorcanaDiscoveryCatalog)? = nil)
        throws -> LorcanaCatalogV2Coordinator {
        let seed = try LorcanaV2Fixture.seed.get()
        return LorcanaCatalogV2Coordinator(rootURL: root.appendingPathComponent(name),
            endpoint: LorcanaV2Fixture.endpoint, keys: [LorcanaV2Fixture.keyID: try LorcanaV2Fixture.keys().pub],
            requireProductionKey: true, rolloutMode: mode, bundled: bundled?.catalog ?? seed.catalog,
            bundledManifest: bundled?.manifest ?? seed.manifest,
            cooldown: 0, configuration: configuration, shardStore: shardStore)
    }

    @MainActor
    private func bind(_ coordinator: LorcanaCatalogV2Coordinator, container existing: ModelContainer? = nil,
                      isCurrent: @escaping @MainActor @Sendable () -> Bool = { true })
        async throws -> (ModelContainer, CardGameRuntimeContainer) {
        let container = try existing ?? ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, isStoredInMemoryOnly: true)])
        let seed = try LorcanaV2Fixture.seed.get()
        let runtimes = try CardGameRuntimeContainer(runtimes: [LorcanaCatalogV2Bootstrap.runtime(seed.catalog,
                                                                                                 coordinator: coordinator)])
        let deadline = ContinuousClock.now + .seconds(15)
        var bound = try await runtimes.bound(to: container, isCurrent: isCurrent)
        // The hosted app can hold the write serializer during its own startup.
        while bound.runtime(for: .lorcana) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            bound = try await runtimes.bound(to: container, isCurrent: isCurrent)
        }
        _ = try XCTUnwrap(bound.runtime(for: .lorcana))
        return (container, bound)
    }

    private func settle(_ coordinator: LorcanaCatalogV2Coordinator,
                        _ first: CatalogChannelRefreshResult) async throws -> CatalogChannelRefreshResult {
        var result = first
        let deadline = ContinuousClock.now + .seconds(15)
        while case .pendingActivation = result, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            result = await coordinator.reconcilePendingActivation()
        }
        return result
    }

    // MARK: - Seed, reader and pin

    func testBundledV2SeedRebuildsThePlainBundledCatalogExactly() throws {
        let seed = try LorcanaV2Fixture.seed.get()
        let plain = try LorcanaDiscoveryCatalog.bundledMarket.get()
        XCTAssertEqual(seed.manifest.payload.status, CatalogChannelPublicationState.bundled.rawValue)
        XCTAssertNil(seed.manifest.envelope)
        // Same discovery bytes and the same physical registry, so the same generations.
        XCTAssertEqual(seed.catalog.generation, plain.generation)
        XCTAssertEqual(seed.catalog.registry.generation, plain.registry.generation)
        let physical = try XCTUnwrap(seed.catalog.registry.physicalCatalog)
        XCTAssertEqual(physical.printingByID.count, 3_576)
        XCTAssertEqual(Set(physical.printingByID.keys), Set(try XCTUnwrap(plain.registry.physicalCatalog).printingByID.keys))
        XCTAssertEqual(seed.manifest.payload.summary["printingCount"], .int(3_576))
    }

    func testReaderRefusesMissingCorruptOrUnboundShards() throws {
        let seed = try LorcanaV2Fixture.seed.get()
        let manifest = seed.manifest
        XCTAssertThrowsError(try LorcanaCatalogV2.records(manifest: manifest) { entry in
            entry.id == "cards" ? Data("{}".utf8) : seed.shardsByID[entry.id]!
        }) { XCTAssertEqual($0 as? LorcanaCatalogV2.LoadError, .invalidShard("cards")) }
        // A discovery supplement that hashes correctly but is not the bound one.
        let other = Data("{\"schemaVersion\":1}\n".utf8)
        var shards = manifest.payload.shards
        let index = try XCTUnwrap(shards.firstIndex { $0.id == "discovery" })
        shards[index] = .init(id: "discovery", kind: .supplement, path: shards[index].path,
                              sha256: CatalogChannelWire.sha256Hex(other), bytes: other.count)
        var payload = manifest.payload
        payload = CatalogManifestPayload(schemaVersion: 2, game: "lorcana", revision: 1, status: payload.status,
            generation: payload.generation, policyVersion: payload.policyVersion, capturedAt: payload.capturedAt,
            totalShardBytes: payload.totalShardBytes, summary: payload.summary, shards: shards)
        let unbound = VerifiedCatalogManifest(envelope: nil, payload: payload, rawBytes: Data(),
                                              manifestEnvelopeSHA256: String(repeating: "0", count: 64), keyID: nil)
        XCTAssertThrowsError(try LorcanaCatalogV2.records(manifest: unbound) { entry in
            entry.id == "discovery" ? other : seed.shardsByID[entry.id]!
        }) { XCTAssertEqual($0 as? LorcanaCatalogV2.LoadError, .discoveryBindingMismatch) }
    }

    func testProductionPinParsesAndRejectsInvalidPins() throws {
        let keyID = "lorcana-production-2026-12-07-01"
        let keys = try LorcanaCatalogV2Keys.productionKeys()
        XCTAssertEqual(Set(keys.keys), [keyID])
        XCTAssertEqual(CatalogChannelWire.encodeURL(try XCTUnwrap(keys[keyID]).rawRepresentation),
                       "nZSopgyB1adDP6jpoBod6JVuOAYLC7jY4J2QwB-bfwo")
        XCTAssertThrowsError(try LorcanaCatalogV2Keys.productionKeys(pins: [:])) {
            XCTAssertEqual($0 as? LorcanaCatalogV2Keys.PinError, .productionKeyNotProvisioned)
        }
        let pub = try LorcanaV2Fixture.keys().pub.rawRepresentation
        let pin = CatalogChannelWire.encodeURL(pub)
        XCTAssertEqual(try LorcanaCatalogV2Keys.productionKeys(pins: ["lorcana-production-test-01": pin]).count, 1)
        XCTAssertThrowsError(try LorcanaCatalogV2Keys.productionKeys(pins: ["lorcana-staging-01": pin]))
        XCTAssertThrowsError(try LorcanaCatalogV2Keys.productionKeys(pins: ["lorcana-production-test-01": "AAAA"]))
    }

    private func fakeBundle(_ info: [String: String]) throws -> Bundle {
        let url = root.appendingPathComponent("Fake-\(UUID()).bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var plist: [String: String] = ["CFBundleIdentifier": "test.lorcana.v2", "CFBundlePackageType": "BNDL"]
        plist.merge(info) { $1 }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Info.plist"))
        let seed = try XCTUnwrap(Bundle.main.url(forResource: LorcanaCatalogV2.seedDirectory, withExtension: nil))
        try FileManager.default.copyItem(at: seed, to: url.appendingPathComponent(LorcanaCatalogV2.seedDirectory))
        return try XCTUnwrap(Bundle(url: url))
    }

    func testProductionBootstrapUsesAuthorityAndRefusesWithoutAProductionPin() throws {
        XCTAssertTrue(LorcanaCatalogV2Bootstrap.isEnabled())
        XCTAssertEqual(try LorcanaCatalogV2Bootstrap.rolloutMode(
            Bundle.main.object(forInfoDictionaryKey: "LORCANA_CATALOG_V2_ROLLOUT_MODE") as? String
        ), .remoteAuthority)
        XCTAssertNil(LorcanaCatalogV2Bootstrap.configuredRuntime(bundle: try fakeBundle([:])))
        let enabled = try fakeBundle(["LORCANA_CATALOG_V2_ENABLED": "YES",
                                      "LORCANA_CATALOG_V2_ROLLOUT_MODE": "remoteAuthority"])
        XCTAssertNil(LorcanaCatalogV2Bootstrap.configuredRuntime(bundle: enabled, applicationSupportURL: root,
            keys: { try LorcanaCatalogV2Keys.productionKeys(pins: [:]) }),
                     "The empty production pin must refuse production use")
        let pub = try LorcanaV2Fixture.keys().pub
        let runtime = try XCTUnwrap(LorcanaCatalogV2Bootstrap.configuredRuntime(bundle: enabled,
            applicationSupportURL: root, keys: { [LorcanaV2Fixture.keyID: pub] }))
        XCTAssertTrue(runtime.activationSource is LorcanaCatalogV2Coordinator)
        XCTAssertFalse(runtime.requiresLaunchActivation)
        let invalid = try fakeBundle(["LORCANA_CATALOG_V2_ENABLED": "YES", "LORCANA_CATALOG_V2_ROLLOUT_MODE": "approved"])
        XCTAssertNil(LorcanaCatalogV2Bootstrap.configuredRuntime(bundle: invalid, applicationSupportURL: root,
                                                                 keys: { [LorcanaV2Fixture.keyID: pub] }))
        XCTAssertEqual(LorcanaCatalogV2Bootstrap.originBase("https://catalog-staging.scan-stash.com", allowsStaging: false),
                       LorcanaCatalogV2Bootstrap.productionBaseURL)
    }

    func testRemoteAuthorityLaunchesFromTheSeedWithoutDecodingThePlainCatalog() throws {
        let pub = try LorcanaV2Fixture.keys().pub
        let keys = { [LorcanaV2Fixture.keyID: pub] }
        XCTAssertTrue(LorcanaCatalogV2Bootstrap.launchesFromSeed())
        let authority = try fakeBundle(["LORCANA_CATALOG_V2_ENABLED": "YES",
                                        "LORCANA_CATALOG_V2_ROLLOUT_MODE": "remoteAuthority"])
        let shadow = try fakeBundle(["LORCANA_CATALOG_V2_ENABLED": "YES",
                                     "LORCANA_CATALOG_V2_ROLLOUT_MODE": "shadowValidation"])
        XCTAssertTrue(LorcanaCatalogV2Bootstrap.launchesFromSeed(bundle: authority, keys: keys))
        XCTAssertFalse(LorcanaCatalogV2Bootstrap.launchesFromSeed(bundle: authority,
            keys: { try LorcanaCatalogV2Keys.productionKeys(pins: [:]) }),
                       "Without a production pin launch falls back to the plain catalog, so prewarm that")
        XCTAssertFalse(LorcanaCatalogV2Bootstrap.launchesFromSeed(bundle: shadow, keys: keys))
        var decodedPlain = false
        let runtime = LorcanaCatalogV2Bootstrap.configuredRuntime(bundled: {
            decodedPlain = true
            return try LorcanaDiscoveryCatalog.bundledMarket.get()
        }, bundle: authority, applicationSupportURL: root, keys: keys)
        XCTAssertNotNil(runtime)
        XCTAssertFalse(decodedPlain, "Remote authority must not decode the plain catalog as well as the seed")
        XCTAssertNotNil(LorcanaCatalogV2Bootstrap.configuredRuntime(bundled: {
            decodedPlain = true
            return try LorcanaDiscoveryCatalog.bundledMarket.get()
        }, bundle: shadow, applicationSupportURL: root, keys: keys))
        XCTAssertTrue(decodedPlain, "Shadow validation keeps the plain catalog as authority")
    }

    // MARK: - Seed refresh

    /// A fake app bundle whose seed is the exact signed manifest of `release`.
    private func refreshedBundle(_ release: LorcanaV2Server.Release) throws -> Bundle {
        let bundle = try fakeBundle(["LORCANA_CATALOG_V2_ENABLED": "YES",
                                     "LORCANA_CATALOG_V2_ROLLOUT_MODE": "remoteAuthority"])
        let seed = try XCTUnwrap(bundle.url(forResource: LorcanaCatalogV2.seedDirectory, withExtension: nil))
        try release.manifestBytes.write(to: seed.appendingPathComponent("manifest.json"))
        for (path, bytes) in release.shardsByPath {
            let url = seed.appendingPathComponent(path + ".deflate")
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            // NSData's zlib is raw DEFLATE, the format the seed uses.
            try (bytes as NSData).compressed(using: .zlib).write(to: url)
        }
        return bundle
    }

    @MainActor
    func testRefreshedSeedIsPinnedBecomesTheBaselineAndKeepsAncestry() async throws {
        let seed = try LorcanaV2Fixture.seed.get()
        let (priv, pub) = try LorcanaV2Fixture.keys()
        let keys = { [LorcanaV2Fixture.keyID: pub] }
        let r1 = try LorcanaV2Fixture.release(seed, revision: 1, privateKey: priv,
            replacing: ["meta": try LorcanaV2Fixture.laterMeta(seed, days: 1)])
        let r2 = try LorcanaV2Fixture.release(seed, revision: 2, privateKey: priv,
            replacing: ["meta": try LorcanaV2Fixture.laterMeta(seed, days: 2)],
            parent: (1, r1.pointer.manifestSHA256))
        let r3 = try LorcanaV2Fixture.release(seed, revision: 3, privateKey: priv,
            replacing: ["meta": try LorcanaV2Fixture.laterMeta(seed, days: 3)],
            parent: (2, r2.pointer.manifestSHA256))

        // The bundled signature must verify against the production pin.
        let bundle = try refreshedBundle(r2)
        XCTAssertThrowsError(try LorcanaCatalogV2Seed.manifest(bundle: bundle)) {
            XCTAssertEqual($0 as? CatalogChannelWireError, .untrustedKeyID(LorcanaV2Fixture.keyID))
        }
        let stranger = Curve25519.Signing.PrivateKey().publicKey
        XCTAssertThrowsError(try LorcanaCatalogV2Seed.manifest(bundle: bundle,
                                                               keys: { [LorcanaV2Fixture.keyID: stranger] }))
        let refreshed = try LorcanaCatalogV2Seed.load(bundle: bundle, keys: keys)
        XCTAssertEqual(LorcanaCatalogV2Seed.revision(refreshed.manifest), 2)
        XCTAssertEqual(refreshed.manifest.manifestEnvelopeSHA256, r2.pointer.manifestSHA256)
        XCTAssertNil(LorcanaCatalogV2Seed.revision(seed.manifest))
        XCTAssertEqual(refreshed.catalog.registry.physicalCatalog?.printingByID.count, 3_576)

        // An install anchored to the generated seed activated revision 1.
        let server = LorcanaV2Server()
        let configuration = session(server)
        await server.publish(r1)
        do {
            let older = try coordinator("upgrade", mode: .remoteAuthority, configuration: configuration)
            let bound = try await bind(older)
            defer { _ = bound }
            let result = try await settle(older, await older.refresh(force: true))
            XCTAssertEqual(result, .activated(revision: 1, previousRevision: nil))
        }

        // The app update bundles revision 2: it supersedes the stored revision 1
        // and the same hosted revision downloads nothing.
        let upgraded = try coordinator("upgrade", mode: .remoteAuthority, configuration: configuration,
                                       bundled: refreshed)
        let bound = try await bind(upgraded)
        defer { _ = bound }
        var snapshot = await upgraded.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 2)
        XCTAssertEqual(snapshot?.catalog.generation, refreshed.catalog.generation)
        await server.publish(r2)
        let current = await upgraded.refresh(force: true)
        XCTAssertEqual(current, .alreadyCurrent(revision: 2))
        // Nothing older than the bundled revision may install.
        await server.publish(r1)
        if case .rejected = await upgraded.refresh(force: true) {} else { XCTFail("Revision 1 must not replace the seed") }

        // Revision 3 chains to the refreshed seed through its ancestors.
        await server.publish(r3)
        let installed = try await settle(upgraded, await upgraded.refresh(force: true))
        guard case .activated(revision: 3, _) = installed else { return XCTFail("Revision 3 must install: \(installed)") }
        snapshot = await upgraded.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 3)

        // A fresh install of the refreshed app accepts revision 3 with no stored state.
        let fresh = try coordinator("fresh", mode: .remoteAuthority, configuration: configuration, bundled: refreshed)
        let freshBound = try await bind(fresh)
        defer { _ = freshBound }
        let freshResult = try await settle(fresh, await fresh.refresh(force: true))
        XCTAssertEqual(freshResult, .activated(revision: 3, previousRevision: nil))
    }

    // MARK: - Shadow validation

    func testShadowValidationChecksHostedRevisionsWithoutInstallingThem() async throws {
        let seed = try LorcanaV2Fixture.seed.get()
        let (priv, _) = try LorcanaV2Fixture.keys()
        let server = LorcanaV2Server()
        let shadow = try coordinator("shadow", mode: .shadowValidation, configuration: session(server))
        let valid = try LorcanaV2Fixture.release(seed, revision: 1, privateKey: priv,
                                                 replacing: ["meta": try LorcanaV2Fixture.laterMeta(seed, days: 1)])
        await server.publish(valid)
        let validated = await shadow.refresh(force: true)
        XCTAssertEqual(validated, .shadowValidated(revision: 1))
        let activeRevision = await shadow.channel.activeRevision()
        XCTAssertNil(activeRevision)
        let snapshot = await shadow.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 0)
        XCTAssertEqual(snapshot?.catalog.generation, seed.catalog.generation)

        // A revision that drops a set's printings fails shadow validation.
        let dropped = try XCTUnwrap(seed.manifest.payload.shards.first { $0.kind == .set }?.id)
        await server.publish(try LorcanaV2Fixture.release(seed, revision: 2, privateKey: priv, replacing: [dropped: nil]))
        if case .rejected = await shadow.refresh(force: true) {} else { XCTFail("Dropped printings must fail shadow validation") }
    }

    // MARK: - Authority, upgrade and drills

    @MainActor
    func testExistingCollectionSurvivesCutoverAndOfflineRelaunch() async throws {
        let seed = try LorcanaV2Fixture.seed.get()
        let plain = try LorcanaDiscoveryCatalog.bundledMarket.get()
        let physical = try XCTUnwrap(plain.registry.physicalCatalog)
        let printing = try XCTUnwrap(physical.printingByID.values
            .filter { $0.status == .verified && !($0.marketMappings ?? []).isEmpty }
            .min { $0.id.uuidString < $1.id.uuidString })
        let mapping = try XCTUnwrap(printing.marketMappings?.first)
        let finish = mapping.finish.variant
        let card = try LorcanaCatalogAdapter(registry: plain.registry).resolution(forPrintingID: printing.id).card
        let key = card.collectionKey(variant: finish)
        let storeURL = root.appendingPathComponent("collection.store")
        func openCollection() throws -> ModelContainer {
            try ModelContainer(for: CollectionStorageModelSchema.full, configurations: [
                ModelConfiguration(schema: CollectionStorageModelSchema.full, url: storeURL, cloudKitDatabase: .none)
            ])
        }
        do {
            let store = try openCollection()
            store.mainContext.insert(CollectedCard(collectionKey: key, game: .lorcana, providerID: card.providerID,
                name: card.name, setName: card.setName, setCode: card.setCode, cardNumber: card.cardNumber,
                rarity: card.rarity, imageURL: card.storedImageURL, thumbnailURL: card.thumbnailImageURL?.absoluteString,
                variant: finish, variantResolution: .imported, quantity: 2))
            let price = PriceRecord(key: PriceRecord.key(game: .lorcana, printingID: card.providerID, variantID: finish.id),
                                    game: .lorcana, printingID: card.providerID, variantID: finish.id)
            XCTAssertTrue(price.apply(NormalizedPrice(unitMarketPriceUSD: 4, currencyCode: "USD", source: .tcgCSV,
                sourceVariantID: "tcgplayer:\(mapping.productID):\(mapping.providerVariantID)",
                sourceUpdatedAt: physical.manifest.reviewedAt, fetchedAt: physical.manifest.reviewedAt,
                catalogIdentity: LorcanaPriceAdapter.mappingIdentity(mapping))))
            store.mainContext.insert(price)
            try store.mainContext.save()
        }

        let (priv, _) = try LorcanaV2Fixture.keys()
        let server = LorcanaV2Server()
        let configuration = session(server)
        await server.publish(try LorcanaV2Fixture.release(seed, revision: 1, privateKey: priv,
            replacing: ["meta": try LorcanaV2Fixture.laterMeta(seed, days: 1)]))
        do {
            let authority = try coordinator("cutover", mode: .remoteAuthority, configuration: configuration)
            let bound = try await bind(authority, container: try openCollection())
            defer { _ = bound }
            let result = try await settle(authority, await authority.refresh(force: true))
            XCTAssertEqual(result, .activated(revision: 1, previousRevision: nil))
            let active = await authority.catalog()
            let resolved = try LorcanaCatalogAdapter(registry: active.registry).resolution(forPrintingID: printing.id).card
            XCTAssertEqual(resolved.collectionKey(variant: finish), key)
            XCTAssertEqual(resolved.marketProductIDsByVariant[finish.id], String(mapping.productID))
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
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.collectionKey, key)
        XCTAssertEqual(rows.first?.providerID, card.providerID)
        XCTAssertEqual(rows.first?.quantity, 2)
        let quote = try XCTUnwrap(collection.mainContext.fetch(FetchDescriptor<PriceRecord>()).first)
        XCTAssertEqual(quote.unitMarketPriceUSD, 4)
        XCTAssertNil(quote.invalidatedAt, "An unchanged mapping must keep its managed price")
    }

    @MainActor
    func testDrillsFreshOfflineInstallProviderFailuresCorruptionAndUntrustedAncestryFailClosed() async throws {
        let seed = try LorcanaV2Fixture.seed.get()
        let (priv, _) = try LorcanaV2Fixture.keys()
        let server = LorcanaV2Server()
        let authority = try coordinator("drills", mode: .remoteAuthority, configuration: session(server, timeout: 1))
        let bound = try await bind(authority)
        defer { _ = bound }

        // Fresh offline install: nothing hosted is reachable; the bundled seed serves.
        await server.fail(.status(503))
        if case .rejected = await authority.refresh(force: true) {} else { XCTFail("Offline refresh must reject") }
        var snapshot = await authority.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 0)
        XCTAssertNotNil(try (snapshot?.catalog as? LorcanaDiscoveryCatalog)?.registry.physicalCatalog?.printingByID.first
            .map { try LorcanaCatalogAdapter(registry: seed.catalog.registry).resolution(forPrintingID: $0.key) })

        let release = try LorcanaV2Fixture.release(seed, revision: 1, privateKey: priv,
            replacing: ["meta": try LorcanaV2Fixture.laterMeta(seed, days: 1)])
        await server.publish(release)
        // Provider bandwidth outage (509) and a timeout.
        for failure in [LorcanaV2Server.Failure.status(509), .silence] {
            await server.fail(failure)
            if case .rejected = await authority.refresh(force: true) {} else { XCTFail("\(failure) must reject") }
        }
        // Corrupt pointer, manifest and shard.
        let shard = try XCTUnwrap(release.manifest.shards.first { $0.kind == .set }).path
        for failure in [LorcanaV2Server.Failure.pointer, .manifest, .shard(shard)] {
            await server.fail(failure)
            if case .rejected = await authority.refresh(force: true) {} else { XCTFail("\(failure) must reject") }
        }
        // A correctly signed revision that names no trusted anchor.
        await server.publish(try LorcanaV2Fixture.release(seed, revision: 1, privateKey: priv,
            replacing: ["meta": try LorcanaV2Fixture.laterMeta(seed, days: 1)], anchored: false))
        if case .rejected = await authority.refresh(force: true) {} else { XCTFail("Unanchored revision must reject") }
        // A key outside the pin.
        let stranger = Curve25519.Signing.PrivateKey()
        await server.publish(try LorcanaV2Fixture.release(seed, revision: 1, privateKey: stranger))
        if case .rejected = await authority.refresh(force: true) {} else { XCTFail("Unpinned key must reject") }
        snapshot = await authority.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 0, "No failure may change the installed catalog")
        let activeRevision = await authority.channel.activeRevision()
        XCTAssertNil(activeRevision)

        // After every failure, the real revision still installs.
        await server.publish(release)
        let installed = try await settle(authority, await authority.refresh(force: true))
        XCTAssertEqual(installed, .activated(revision: 1, previousRevision: nil))

        // Revision 2 may not drop printings.
        let parent = (1, release.pointer.manifestSHA256)
        let dropped = try XCTUnwrap(seed.manifest.payload.shards.first { $0.kind == .set }?.id)
        await server.publish(try LorcanaV2Fixture.release(seed, revision: 2, privateKey: priv,
            replacing: ["meta": try LorcanaV2Fixture.laterMeta(seed, days: 2), dropped: nil], parent: parent))
        if case .rejected = await authority.refresh(force: true) {} else { XCTFail("Dropped printings must reject") }
        snapshot = await authority.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 1)
    }

    @MainActor
    func testDrillsLowDiskAndInterruptedActivation() async throws {
        let seed = try LorcanaV2Fixture.seed.get()
        let (priv, _) = try LorcanaV2Fixture.keys()
        let server = LorcanaV2Server()
        let configuration = session(server)
        let release = try LorcanaV2Fixture.release(seed, revision: 1, privateKey: priv,
            replacing: ["meta": try LorcanaV2Fixture.laterMeta(seed, days: 1)])
        await server.publish(release)

        // Low disk fails closed before anything is staged.
        let lowDisk = try coordinator("lowdisk", mode: .remoteAuthority, configuration: configuration,
            shardStore: CatalogShardStore(rootURL: root.appendingPathComponent("lowdisk-shards"),
                safetyMarginBytes: 50 * 1_024 * 1_024, freeDiskSpaceBytes: { _ in 10 * 1_024 * 1_024 }))
        let lowDiskBound = try await bind(lowDisk)
        defer { _ = lowDiskBound }
        if case .rejected = await lowDisk.refresh(force: true) {} else { XCTFail("Low disk must reject") }
        let lowDiskRevision = await lowDisk.channel.activeRevision()
        XCTAssertNil(lowDiskRevision)

        // Interrupted activation: the collection cannot accept the staged revision.
        let accepting = Flag()
        let interrupted = try coordinator("interrupted", mode: .remoteAuthority, configuration: configuration)
        let interruptedBound = try await bind(interrupted, isCurrent: { accepting.value })
        defer { _ = interruptedBound }
        accepting.value = false
        let pending = await interrupted.refresh(force: true)
        XCTAssertEqual(pending, .pendingActivation(revision: 1))
        var snapshot = await interrupted.currentSnapshot()
        XCTAssertEqual(snapshot?.revision, 0)

        // A relaunch reconciles the pending revision once the collection accepts it.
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
/// Run with `TEST_RUNNER_RUN_LORCANA_V2_BENCHMARK=1`; results print as
/// `LORCANA_V2_BENCHMARK` lines. Each launch decodes one catalog, so each
/// method measures one in a fresh process when selected alone.
final class LorcanaCatalogV2BenchmarkTests: XCTestCase {
    private func skipUnlessRequested() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_LORCANA_V2_BENCHMARK"] == "1",
                          "Set TEST_RUNNER_RUN_LORCANA_V2_BENCHMARK=1 to measure")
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

    private func measureDecode(_ label: String, _ decode: () throws -> LorcanaDiscoveryCatalog) throws {
        var durations: [Double] = []
        var retained: [LorcanaDiscoveryCatalog] = []
        let before = footprint()
        for _ in 0..<5 {
            let start = ContinuousClock.now
            let catalog = try decode()
            durations.append(Double(start.duration(to: .now).components.attoseconds) / 1e15
                + Double(start.duration(to: .now).components.seconds) * 1_000)
            if retained.isEmpty { retained.append(catalog) }
        }
        let after = footprint()
        durations.sort()
        print(String(format: "LORCANA_V2_BENCHMARK %@ decode_ms median=%.1f min=%.1f max=%.1f "
                     + "retained_footprint_delta_mb=%.1f peak_mb=%.1f", label, durations[2], durations[0],
                     durations[4], (Double(after.current) - Double(before.current)) / 1_048_576,
                     Double(after.peak) / 1_048_576))
        XCTAssertEqual(retained.first?.registry.physicalCatalog?.printingByID.count, 3_576)
    }

    func testMeasurePlainBundledDecode() throws {
        try skipUnlessRequested()
        try measureDecode("plain") { try LorcanaDiscoveryCatalog.loadBundledMarket(from: .main) }
    }

    func testMeasureV2SeedDecode() throws {
        try skipUnlessRequested()
        try measureDecode("v2seed") { try LorcanaCatalogV2Seed.load().catalog }
    }

    /// Replaceable storage at its peak: an active revision plus a staged one
    /// waiting for the collection, which is the most an update keeps on disk.
    @MainActor
    func testMeasureReplaceableStoragePeak() async throws {
        try skipUnlessRequested()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LorcanaV2Bench-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let seed = try LorcanaV2Fixture.seed.get()
        let (priv, pub) = try LorcanaV2Fixture.keys()
        let server = LorcanaV2Server()
        LorcanaV2URLProtocol.handler = { request in
            let semaphore = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var reply: (Int, [String: String], [Data]) = (500, [:], [])
            Task { reply = await server.handle(request); semaphore.signal() }
            semaphore.wait()
            return reply
        }
        defer { LorcanaV2URLProtocol.handler = nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LorcanaV2URLProtocol.self]
        let coordinator = LorcanaCatalogV2Coordinator(rootURL: root, endpoint: LorcanaV2Fixture.endpoint,
            keys: [LorcanaV2Fixture.keyID: pub], rolloutMode: .remoteAuthority, bundled: seed.catalog,
            bundledManifest: seed.manifest, cooldown: 0, configuration: configuration)
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, isStoredInMemoryOnly: true)])
        let accepting = Flag()
        let runtimes = try CardGameRuntimeContainer(runtimes: [LorcanaCatalogV2Bootstrap.runtime(seed.catalog,
                                                                                                 coordinator: coordinator)])
        var bound = try await runtimes.bound(to: container, isCurrent: { accepting.value })
        while bound.runtime(for: .lorcana) == nil {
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
        // Every shard changes, so nothing is shared between the two revisions.
        // Trailing whitespace keeps each JSON shard valid; meta rebinds the changed discovery bytes.
        func everyShardChanged(_ days: Double) throws -> [String: Data?] {
            var overrides: [String: Data?] = [:]
            for entry in seed.manifest.payload.shards where entry.id != "meta" {
                overrides[entry.id] = seed.shardsByID[entry.id]! + Data(repeating: 0x20, count: Int(days))
            }
            var meta = try XCTUnwrap(JSONSerialization.jsonObject(with: LorcanaV2Fixture.laterMeta(seed, days: days))
                as? [String: Any])
            meta["discoverySHA256"] = CatalogChannelWire.sha256Hex(try XCTUnwrap(overrides["discovery"] ?? nil))
            overrides["meta"] = try JSONSerialization.data(withJSONObject: meta,
                                                           options: [.sortedKeys, .withoutEscapingSlashes])
            return overrides
        }
        let r1 = try LorcanaV2Fixture.release(seed, revision: 1, privateKey: priv,
                                              replacing: ["meta": try LorcanaV2Fixture.laterMeta(seed, days: 1)])
        await server.publish(r1)
        var result = await coordinator.refresh(force: true)
        while case .pendingActivation = result {
            try await Task.sleep(for: .milliseconds(100))
            result = await coordinator.reconcilePendingActivation()
        }
        XCTAssertEqual(result, .activated(revision: 1, previousRevision: nil))
        let active = try bytes()
        accepting.value = false
        let r2 = try LorcanaV2Fixture.release(seed, revision: 2, privateKey: priv, replacing: try everyShardChanged(2),
                                              parent: (1, r1.pointer.manifestSHA256))
        await server.publish(r2)
        let pending = await coordinator.refresh(force: true)
        let peak = try bytes()
        print(String(format: "LORCANA_V2_BENCHMARK storage active_mb=%.1f staged_peak_mb=%.1f result=%@",
                     Double(active) / 1_048_576, Double(peak) / 1_048_576, String(describing: pending)))
        XCTAssertLessThan(peak, 300 * 1_048_576)
    }
}
