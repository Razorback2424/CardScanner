import CryptoKit
import Foundation
import MagicCatalogCore
import SwiftData
import XCTest
@testable import TradingCardScanner

private final class MagicDrillURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler else { return }
        let (status, headers, body) = handler(request)
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!,
            cacheStoragePolicy: .notAllowed
        )
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Serves one hosted Magic revision and counts requests.
private final class MagicDrillServer: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var etag = "\"0\""
    private var corruptPath: String?
    private(set) var requestCount = 0
    private var requestsByPath: [String: Int] = [:]
    var offline = false

    func requests(for path: String) -> Int { lock.withLock { requestsByPath[path, default: 0] } }

    func publish(_ release: MagicDrillRelease) {
        lock.withLock {
            files = release.files
            etag = "\"\(release.revision)\""
            corruptPath = nil
        }
    }

    func corrupt(_ path: String) { lock.withLock { corruptPath = path } }

    func handle(_ request: URLRequest) -> (Int, [String: String], Data) {
        lock.withLock {
            requestCount += 1
            guard !offline, let url = request.url else { return (503, [:], Data()) }
            let path = String(url.path.dropFirst())
            requestsByPath[path, default: 0] += 1
            if path == "magic/v2/current.json", request.value(forHTTPHeaderField: "If-None-Match") == etag {
                return (304, ["ETag": etag], Data())
            }
            guard let bytes = files[path] else { return (404, [:], Data()) }
            if path == corruptPath { return (200, [:], Data("{\"tampered\":true}".utf8)) }
            return (200, path.hasSuffix("current.json") ? ["ETag": etag] : [:], bytes)
        }
    }
}

private struct MagicDrillRelease {
    let revision: Int
    let manifestBytes: Data
    let manifest: VerifiedCatalogManifest
    let shards: [String: Data]
    let files: [String: Data]

    var manifestSHA256: String { CatalogChannelWire.sha256Hex(manifestBytes) }

    func catalog() throws -> MagicCatalogV2 {
        try MagicCatalogV2(manifest: manifest) { [shards] entry in
            guard let data = shards[entry.id] else { throw MagicCatalogV2.LoadError.invalidShard(entry.id) }
            return data
        }
    }
}

private enum MagicDrillFixture {
    static let keyID = "magic-production-drill"
    static let key = Curve25519.Signing.PrivateKey()
    static let endpoint = URL(string: "https://catalog.invalid/magic/v2/current.json")!

    static func base() throws -> (CatalogManifestPayload, [String: Data]) {
        let url = try XCTUnwrap(Bundle(for: Stage4MagicDeliveryDrillTests.self).url(
            forResource: "printing-baseline", withExtension: "json", subdirectory: "TradingCards/MagicDelivery"
        ))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let manifest = try JSONDecoder().decode(CatalogManifestPayload.self,
            from: JSONSerialization.data(withJSONObject: XCTUnwrap(json["manifest"])))
        let shards = try XCTUnwrap(json["shards"] as? [String: String]).mapValues { Data($0.utf8) }
        return (manifest, shards)
    }

    /// Signs the fixture tree as an approved revision. `replacing` swaps whole
    /// shards, which rebuilds their digests and paths.
    static func release(
        revision: Int,
        parent: MagicDrillRelease? = nil,
        ancestors: [String: String]? = nil,
        parentRevision: Int? = nil,
        parentManifestSHA256: String? = nil,
        replacing: [String: Data] = [:]
    ) throws -> MagicDrillRelease {
        let parentRevision = parentRevision ?? parent?.revision
        let parentManifestSHA256 = parentManifestSHA256 ?? parent?.manifestSHA256
        let (base, baseShards) = try base()
        var shards = baseShards
        for (id, bytes) in replacing { shards[id] = bytes }
        let entries = try base.shards.map { entry -> CatalogShardEntry in
            let bytes = try XCTUnwrap(shards[entry.id])
            let sha = CatalogChannelWire.sha256Hex(bytes)
            return CatalogShardEntry(id: entry.id, kind: entry.kind, path: "magic/v2/shards/\(sha).json",
                                     sha256: sha, bytes: bytes.count, partitionKey: entry.partitionKey)
        }
        let payload = CatalogManifestPayload(
            schemaVersion: base.schemaVersion, game: "magic", revision: revision,
            status: CatalogChannelPublicationState.approved.rawValue, generation: "magic-v2-\(revision)",
            policyVersion: base.policyVersion, capturedAt: base.capturedAt,
            totalShardBytes: entries.reduce(0) { $0 + $1.bytes }, summary: base.summary, shards: entries,
            reviewID: "drill-\(revision)", parentRevision: parentRevision,
            parentManifestSHA256: parentManifestSHA256, ancestors: ancestors
        )
        let manifestBytes = try CatalogChannelWire.signEnvelope(
            payload: CatalogChannelWire.canonicalJSONData(payload), keyID: keyID, privateKey: key
        )
        let manifestSHA = CatalogChannelWire.sha256Hex(manifestBytes)
        let manifestPath = "magic/v2/manifests/\(manifestSHA).json"
        let pointer = CatalogPointerPayload(
            schemaVersion: 2, game: "magic", revision: revision,
            status: CatalogChannelPublicationState.approved.rawValue, generation: payload.generation,
            policyVersion: payload.policyVersion, publishedAt: base.capturedAt, manifestPath: manifestPath,
            manifestSHA256: manifestSHA, manifestBytes: manifestBytes.count,
            parentRevision: parentRevision, parentManifestSHA256: parentManifestSHA256,
            reviewID: payload.reviewID
        )
        let pointerBytes = try CatalogChannelWire.signEnvelope(
            payload: CatalogChannelWire.canonicalJSONData(pointer), keyID: keyID, privateKey: key
        )
        var files = [manifestPath: manifestBytes, "magic/v2/current.json": pointerBytes]
        for entry in entries { files[entry.path] = shards[entry.id] }
        let verified = try CatalogChannelWire.verifyManifestEnvelope(
            manifestBytes, expectedGame: "magic", keys: [keyID: key.publicKey], now: .distantFuture
        )
        return MagicDrillRelease(revision: revision, manifestBytes: manifestBytes, manifest: verified,
                                 shards: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, shards[$0.id]!) }),
                                 files: files)
    }
}

final class Stage4MagicDeliveryDrillTests: XCTestCase {
    private var root: URL!
    private var server: MagicDrillServer!
    private var bundled: MagicDrillRelease!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Stage4MagicDrills-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        server = MagicDrillServer()
        let server = server!
        MagicDrillURLProtocol.handler = { server.handle($0) }
        bundled = try MagicDrillFixture.release(revision: 1)
    }

    override func tearDown() {
        MagicDrillURLProtocol.handler = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func coordinator(
        _ mode: MagicCatalogV2Coordinator.Mode, freeDiskBytes: Int64? = nil
    ) throws -> MagicCatalogV2Coordinator {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MagicDrillURLProtocol.self]
        let shardStore = freeDiskBytes.map { free in
            CatalogShardStore(
                rootURL: MagicCatalogV2Coordinator.channelRoot(root.appendingPathComponent("channel"), mode: mode),
                safetyMarginBytes: 1_024 * 1_024, freeDiskSpaceBytes: { _ in free }
            )
        }
        return MagicCatalogV2Coordinator(
            rootURL: root.appendingPathComponent("channel"), endpoint: MagicDrillFixture.endpoint,
            keys: [MagicDrillFixture.keyID: MagicDrillFixture.key.publicKey], mode: mode,
            bundled: try bundled.catalog(), cooldown: 0, configuration: configuration, shardStore: shardStore
        )
    }

    /// Hosted revisions name the bundled envelope in `ancestors`: the shared
    /// ancestry rule counts a parent digest only when `parentRevision` is nil.
    private func hosted(_ revision: Int, parent: MagicDrillRelease? = nil) throws -> MagicDrillRelease {
        let parent = parent ?? bundled!
        var ancestors = ["1": bundled.manifestSHA256]
        ancestors[String(parent.revision)] = parent.manifestSHA256
        return try MagicDrillFixture.release(revision: revision, parent: parent, ancestors: ancestors)
    }

    private func revision(_ coordinator: MagicCatalogV2Coordinator) async -> Int {
        await coordinator.catalog().manifest.payload.revision
    }

    func testFreshInstallFollowsAHostedRevisionChainedToTheBundledEnvelope() async throws {
        let source = try coordinator(.localShadow)
        server.publish(try hosted(2))
        let result = await source.refresh(force: true)
        guard case .activated(revision: 2, _) = result else { return XCTFail("\(result)") }
        let cards = try await source.catalog().cards(inSet: "lea")
        let revision1 = await revision(source)
        XCTAssertEqual(revision1, 2)
        XCTAssertTrue(cards.contains { $0.name == "Black Lotus" })
    }

    func testAHostedRevisionThatIsTheBundledSeedDownloadsNothing() async throws {
        let source = try coordinator(.localAuthority)
        await source.bind(acceptRevision: { _ in true })
        server.publish(bundled)
        let result = await source.refresh(force: true)
        XCTAssertEqual(result, .alreadyCurrent(revision: 1))
        XCTAssertEqual(server.requests(for: "magic/v2/current.json"), 1)
        XCTAssertEqual(server.requestCount, 1, "Only the pointer is read; no manifest or shard downloads")
        let current = await revision(source)
        XCTAssertEqual(current, 1)

        server.publish(try hosted(2))
        guard case .activated(revision: 2, _) = await source.refresh(force: true) else {
            return XCTFail("The next hosted revision still installs")
        }
    }

    func testTheShadowStoreStillDownloadsTheHostedReleaseItShadows() async throws {
        let shadow = try coordinator(.localShadow)
        server.publish(bundled)
        let result = await shadow.refresh(force: true)
        XCTAssertNotEqual(result, .alreadyCurrent(revision: 1), "Shadow mode never takes the bundled-seed shortcut")
        XCTAssertGreaterThan(server.requestCount, 1, "The manifest and shards are downloaded and verified")
        let current = await revision(shadow)
        XCTAssertEqual(current, 1)
    }

    func testAHostedRevisionThatDoesNotListTheBundledEnvelopeAsAncestorIsRejected() async throws {
        let unrelated = try MagicDrillFixture.release(revision: 1, replacing: [
            "supplement:printing-families": Data(#"{"families":{}}"#.utf8),
        ])
        for candidate in [
            try MagicDrillFixture.release(revision: 2, parent: unrelated, ancestors: ["1": unrelated.manifestSHA256]),
            // Naming the bundled envelope only as parent does not anchor a fresh install.
            try MagicDrillFixture.release(revision: 2, parent: bundled),
        ] {
            let source = try coordinator(.localShadow)
            server.publish(candidate)
            let result = await source.refresh(force: true)
            guard case .rejected = result else { return XCTFail("\(result)") }
            let revision2 = await revision(source)
            XCTAssertEqual(revision2, 1)
        }
    }

    func testLocalAuthorityWaitsForTheCollectionBeforeActivating() async throws {
        let source = try coordinator(.localAuthority)
        server.publish(try hosted(2))
        await source.refreshAtLaunch()
        let early = await source.refresh(force: true)
        let earlyReconcile = await source.reconcilePendingActivation()
        XCTAssertEqual(early, .disabled)
        XCTAssertEqual(earlyReconcile, .disabled)
        XCTAssertEqual(server.requestCount, 0, "No download before the collection can accept a revision")

        await source.bind { _ in false }
        var result = await source.refresh(force: true)
        XCTAssertEqual(result, .pendingActivation(revision: 2))
        let revision3 = await revision(source)
        XCTAssertEqual(revision3, 1)

        let accepted = Locked<[Int]>([])
        await source.bind { catalog in
            accepted.mutate { $0.append(catalog.manifest.payload.revision) }
            return true
        }
        result = await source.reconcilePendingActivation()
        guard case .activated(revision: 2, _) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(accepted.value, [2])
        let revision4 = await revision(source)
        XCTAssertEqual(revision4, 2)
    }

    /// The app binds the collection through `MagicCatalogCoordinator` at
    /// launch. Binding builds nothing; a revision then activates only while the
    /// bound collection is current, as after a storage switch it is not.
    func testTheCollectionBindingGatesAuthorityActivationWithoutBuildingTheCatalog() async throws {
        let source = try coordinator(.localAuthority)
        let builds = Locked(0)
        let magic = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1")), keys: [],
            rolloutMode: .remoteAuthority, localCatalog: { builds.mutate { $0 += 1 }; return source })
        server.publish(try hosted(2))
        let current = Locked(false)
        await magic.bindCollection(isCurrent: { current.value })
        XCTAssertEqual(builds.value, 0, "Binding at launch does not inflate the seed")
        XCTAssertEqual(server.requestCount, 0)

        guard case .notModified = await magic.refresh() else { return XCTFail("A stale collection accepts nothing") }
        XCTAssertEqual(builds.value, 1)
        var revision = await magic.localAuthorityCatalog()?.manifest.payload.revision
        XCTAssertEqual(revision, 1)

        current.mutate { $0 = true }
        let result = await magic.refresh()
        guard case let .activated(event) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(event.revision, 2)
        revision = await magic.localAuthorityCatalog()?.manifest.payload.revision
        XCTAssertEqual(revision, 2)
        XCTAssertEqual(builds.value, 1)
    }

    func testARevisionShadowActivatedIsNeverRestoredAsTheAuthorityCatalog() async throws {
        do {
            let shadow = try coordinator(.localShadow)
            server.publish(try hosted(2))
            let result = await shadow.refresh(force: true)
            guard case .activated(revision: 2, _) = result else { return XCTFail("\(result)") }
        }
        server.offline = true
        let authority = try coordinator(.localAuthority)
        let accepted = Locked<[Int]>([])
        await authority.bind { catalog in
            accepted.mutate { $0.append(catalog.manifest.payload.revision) }
            return true
        }
        let restored = await revision(authority)
        XCTAssertEqual(restored, 1, "Authority starts from the bundled seed, not the shadow acknowledgement")
        let shadowDir = MagicCatalogV2Coordinator.channelRoot(root.appendingPathComponent("channel"), mode: .localShadow)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shadowDir.path),
                       "Authority load removes the superseded local-shadow directory")

        server.offline = false
        let result = await authority.refresh(force: true)
        guard case .activated(revision: 2, _) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(accepted.value, [2], "The collection accepts the revision itself")
    }

    func testRelaunchOfflineKeepsTheAcknowledgedRevisionAndRefusesRollback() async throws {
        let second = try hosted(2)
        let third = try hosted(3, parent: second)
        do {
            let source = try coordinator(.localShadow)
            server.publish(third)
            let result = await source.refresh(force: true)
            guard case .activated(revision: 3, _) = result else { return XCTFail("\(result)") }
        }
        server.offline = true
        let relaunched = try coordinator(.localShadow)
        let revision5 = await revision(relaunched)
        XCTAssertEqual(revision5, 3)
        let cards = try await relaunched.catalog().cards(inSet: "lea")
        XCTAssertFalse(cards.isEmpty, "Activated shards stay readable offline")

        server.offline = false
        server.publish(second)
        _ = await relaunched.refresh(force: true)
        let revision6 = await revision(relaunched)
        XCTAssertEqual(revision6, 3)
    }

    func testACorruptHostedShardIsNeverActivated() async throws {
        let source = try coordinator(.localShadow)
        let next = try hosted(2)
        server.publish(next)
        let entry = try XCTUnwrap(next.manifest.payload.shards.first { $0.id == "set:lea" })
        server.corrupt(entry.path)
        let result = await source.refresh(force: true)
        guard case .rejected = result else { return XCTFail("\(result)") }
        let revision7 = await revision(source)
        XCTAssertEqual(revision7, 1)
    }

    func testAnInstallSkipsRevisionsItNeverSaw() async throws {
        let source = try coordinator(.localShadow)
        let second = try hosted(2)
        server.publish(second)
        _ = await source.refresh(force: true)
        // Revisions 3 and 4 were published while this device was away.
        let missed = String(repeating: "a", count: 64)
        let fifth = try MagicDrillFixture.release(
            revision: 5, parent: nil, ancestors: ["1": bundled.manifestSHA256, "2": second.manifestSHA256, "4": missed],
            parentRevision: 4, parentManifestSHA256: missed
        )
        server.publish(fifth)
        let result = await source.refresh(force: true)
        XCTAssertEqual(result, .activated(revision: 5, previousRevision: 2))
        let revision = await revision(source)
        XCTAssertEqual(revision, 5)
    }

    func testAnInterruptedUpdateReusesShardsItAlreadyHas() async throws {
        let source = try coordinator(.localShadow)
        let second = try hosted(2)
        server.publish(second)
        _ = await source.refresh(force: true)

        let third = try MagicDrillFixture.release(
            revision: 3, parent: second, ancestors: ["1": bundled.manifestSHA256, "2": second.manifestSHA256],
            replacing: ["supplement:printing-families": Data(#"{"families":{}}"#.utf8)]
        )
        server.publish(third)
        let changed = try XCTUnwrap(third.manifest.payload.shards.first { $0.id == "supplement:printing-families" })
        server.corrupt(changed.path)
        let interrupted = await source.refresh(force: true)
        guard case .rejected = interrupted else { return XCTFail("\(interrupted)") }
        let kept = await revision(source)
        XCTAssertEqual(kept, 2)

        let lea = try XCTUnwrap(third.manifest.payload.shards.first { $0.id == "set:lea" })
        let fetchedBefore = server.requests(for: lea.path)
        server.publish(third)
        let resumed = await source.refresh(force: true)
        XCTAssertEqual(resumed, .activated(revision: 3, previousRevision: 2))
        XCTAssertEqual(server.requests(for: lea.path), fetchedBefore, "An installed shard is not downloaded again")
    }

    func testLowDiskSpaceRefusesAnUpdateBeforeChangingTheCatalog() async throws {
        let source = try coordinator(.localShadow, freeDiskBytes: 1_024)
        server.publish(try hosted(2))
        let result = await source.refresh(force: true)
        guard case .rejected = result else { return XCTFail("\(result)") }
        let revision = await revision(source)
        XCTAssertEqual(revision, 1)
        let cards = try await source.catalog().cards(inSet: "lea")
        XCTAssertFalse(cards.isEmpty, "The bundled catalog still answers")
    }

    func testTheBundledSignedSeedIsTheApprovedGenesisRevisionUnderThePinnedKey() async throws {
        let pinned = MagicCatalogV2Bootstrap.keys(MagicCatalogSignatureVerifier.pinnedKeys)
        XCTAssertEqual(Set(pinned.keys), ["magic-production-2026-12-05-01"])
        let seed = try XCTUnwrap(MagicCatalogV2Bootstrap.loadSeed(bundle: .main, keys: pinned))
        XCTAssertTrue(seed.isSigned)
        let payload = seed.catalog.manifest.payload
        XCTAssertEqual(payload.status, CatalogChannelPublicationState.approved.rawValue)
        XCTAssertEqual(payload.revision, 1)
        XCTAssertNil(payload.parentRevision)
        XCTAssertEqual(payload.reviewID, "magic-genesis-2026-12-05")
        XCTAssertGreaterThan(seed.catalog.registry.browseSets.count, 600)
        let alpha = try await seed.catalog.cards(inSet: "lea")
        XCTAssertTrue(alpha.contains { $0.name == "Black Lotus" })
        // Without the pinned key the signed seed must not load.
        XCTAssertThrowsError(try MagicCatalogV2Bootstrap.loadSeed(bundle: .main, keys: [:]))
    }

    func testTheBundledTestSeedLoadsTheFullCatalogWithoutANetworkAnchor() async throws {
        try XCTSkipIf(Bundle.main.url(forResource: MagicCatalogV2Bootstrap.signedSeedDirectory, withExtension: nil) != nil
                      || Bundle.main.url(forResource: MagicCatalogV2Bootstrap.testSeedDirectory, withExtension: nil) == nil,
                      "Runs only while the unsigned test seed is the bundled Magic v2 seed")
        let seed = try XCTUnwrap(MagicCatalogV2Bootstrap.loadSeed(bundle: .main, keys: [:]))
        XCTAssertFalse(seed.isSigned)
        XCTAssertEqual(seed.catalog.manifest.payload.status, CatalogChannelPublicationState.bundled.rawValue)
        XCTAssertGreaterThan(seed.catalog.registry.browseSets.count, 600)
        let alpha = try await seed.catalog.cards(inSet: "lea")
        XCTAssertTrue(alpha.contains { $0.name == "Black Lotus" })
        let shadow = MagicCatalogV2Bootstrap.localCatalog(
            rolloutMode: .remoteValidationOnly, applicationSupportURL: root
        )
        XCTAssertNil(shadow, "The flag is off unless a build sets MAGIC_CATALOG_V2_ENABLED")
    }

    func testAScanThatSpansACatalogActivationCompletesOnTheNewRevision() async throws {
        let source = try coordinator(.localAuthority)
        let magic = MagicCatalogCoordinator(store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1")),
                                            keys: [], rolloutMode: .remoteAuthority, localCatalog: { source })
        await magic.bindCollection(isCurrent: { true })
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MagicOfflineScryfallProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        MagicOfflineScryfallProtocol.requests.mutate { $0 = 0 }
        let adapter = MagicCatalogAdapter(source: ScryfallService(breaker: TCGdexCircuitBreaker(), session: session),
                                          coordinator: magic)

        let footer = ScanIdentifier.magic(setCode: "CMR", collectorNumber: "566", language: "en")
        guard case let .resolved(before) = try await adapter.lookup(footer) else { return XCTFail("A footer resolves") }
        XCTAssertEqual(before.card.providerID, "006d1cf4-bdf2-4ed3-8583-38309807ce93")
        let family = ScanIdentifier.magic(setCode: "2X2", collectorNumber: "106", language: "en")
        guard case let .needsPrintingChoice(_, members) = try await adapter.lookup(family) else {
            return XCTFail("An ambiguous footer offers its family")
        }
        XCTAssertEqual(members.map(\.id), ["bd35664f-b99d-46b6-988e-8f2814b0a854", "2b70ad8b-4d30-4f16-be8a-73ad9c6d2355"])

        let lotus = try await bundled.catalog().card(id: "b0faa7f2-b547-42c4-a810-839da50dadfe", inSet: "lea")
        let title = try XCTUnwrap(lotus).name
        func evidence(_ confirmed: Bool) throws -> ScanIdentifier {
            var value = MagicHistoricalLiveEvidence(
                title: title, collectorNumber: nil, denominator: nil,
                titleBounds: CGRect(x: 0.1, y: 0.8, width: 0.6, height: 0.06), numberBounds: nil,
                encounterID: UUID(uuidString: "00000000-0000-4000-8000-000000000048")!,
                recognitionVersion: MagicHistoricalLiveEvidence.version)
            value.englishConfirmed = confirmed
            return try value.identifier()
        }
        guard case let .needsPrintingChoice(_, candidates) = try await adapter.lookup(evidence(false)),
              let alpha = candidates.first(where: { $0.id == "b0faa7f2-b547-42c4-a810-839da50dadfe" }) else {
            return XCTFail("A historical title offers its printings")
        }

        // The collection accepts revision 2 while the choice is on screen.
        // Revision 2's family names a printing the catalog does not hold.
        let families = Data(#"""
            {"families":{"2x2/106":{"oracleID":"17917b7a-2b2b-4a96-a21e-10cd91375660","members":[
            {"id":"bd35664f-b99d-46b6-988e-8f2814b0a854","setCode":"2x2","collectorNumber":"106","label":"Original printing"},
            {"id":"00000000-0000-4000-8000-000000000b01","setCode":"2x2","collectorNumber":"106","label":"Missing"}]}}}
            """#.utf8)
        server.publish(try MagicDrillFixture.release(revision: 2, parent: bundled, ancestors: ["1": bundled.manifestSHA256],
                                                     replacing: ["supplement:printing-families": families]))
        let refreshed = await magic.refresh()
        guard case let .activated(event) = refreshed else { return XCTFail("\(refreshed)") }
        XCTAssertEqual(event.revision, 2)
        let revision = await magic.localAuthorityCatalog()?.manifest.payload.revision
        XCTAssertEqual(revision, 2)

        // The identifiers and candidate stamped on revision 1 complete on revision 2.
        let resolution = try await adapter.resolve(alpha, for: evidence(true))
        XCTAssertEqual(resolution.card.providerID, alpha.id)
        try await adapter.validateAcquisition(evidence(true), resolvedCard: resolution.card, automatic: false)
        guard case let .resolved(after) = try await adapter.lookup(footer) else { return XCTFail("A footer resolves") }
        XCTAssertEqual(after.card.providerID, before.card.providerID)
        // A family with a member the catalog lacks never offers a partial choice.
        do { _ = try await adapter.lookup(family); XCTFail("A partial family is refused") }
        catch CatalogLookupError.catalogIncomplete {}
        XCTAssertEqual(MagicOfflineScryfallProtocol.requests.value, 0, "Local authority scans with no live request")
    }

    func testShadowChecksLiveAnswersAgainstTheLocalCatalogOnly() async throws {
        let catalog = try MagicDrillFixture.release(revision: 1).catalog()
        let root = self.root!
        func coordinator(_ mode: MagicCatalogRolloutMode) -> MagicCatalogCoordinator {
            MagicCatalogCoordinator(
                store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1-\(mode.rawValue)")),
                keys: [], rolloutMode: mode,
                localCatalog: {
                    MagicCatalogV2Coordinator(rootURL: root.appendingPathComponent("v2-\(mode.rawValue)"), endpoint: nil,
                                              keys: [:], mode: mode == .remoteAuthority ? .localAuthority : .localShadow,
                                              bundled: catalog)
                })
        }
        let alpha = "b0faa7f2-b547-42c4-a810-839da50dadfe"
        let unknown = "00000000-0000-4000-8000-0000000000ff"
        let alphaCard = try await catalog.card(id: alpha, inSet: "lea")
        let number = try XCTUnwrap(alphaCard).collectorNumber

        let shadow = coordinator(.remoteValidationOnly)
        await shadow.compareLivePrintings([(id: alpha.uppercased(), setCode: "LEA")], on: .cardPages)
        await shadow.compareLivePrintings([(id: alpha, setCode: "lea"), (id: unknown, setCode: "lea"),
                                           (id: alpha, setCode: "2x2")], on: .search)
        await shadow.compareScanResolution(setCode: "LEA", collectorNumber: number, liveID: alpha.uppercased())
        await shadow.compareScanResolution(setCode: "lea", collectorNumber: number, liveID: unknown)
        let ledger = await shadow.parityLedger
        XCTAssertEqual(ledger[.cardPages], .init(comparisons: 1, mismatches: 0, recentExamples: []))
        XCTAssertEqual(ledger[.search], .init(comparisons: 1, mismatches: 1, recentExamples: [
            "2 of 3 live printings missing locally: lea/\(unknown), 2x2/\(alpha)"
        ]), "A printing listed under another set is missing too")
        XCTAssertEqual(ledger[.scanResolution], .init(comparisons: 2, mismatches: 1, recentExamples: [
            "lea #\(number): live \(unknown), local \(alpha)"
        ]))
        XCTAssertEqual(ledger[.browse].comparisons, 0)

        for mode in [MagicCatalogRolloutMode.remoteAuthority, .legacyLive] {
            let other = coordinator(mode)
            await other.compareLivePrintings([(id: unknown, setCode: "lea")], on: .search)
            await other.compareScanResolution(setCode: "lea", collectorNumber: number, liveID: unknown)
            let recorded = await other.parityLedger
            XCTAssertTrue(recorded.surfaces.isEmpty, "Only shadow compares: \(mode)")
        }
    }

    func testThePriceAdapterFollowsMergesOnlyInLocalAuthority() async throws {
        let old = "00000000-0000-4000-8000-000000000a01"
        let middle = "00000000-0000-4000-8000-000000000a02"
        let target = "00000000-0000-4000-8000-000000000a03"
        let deleted = "00000000-0000-4000-8000-000000000a04"
        let migration = Data("""
        {"migrations":{"\(old)":{"strategy":"merge","target":"\(middle)"},\
        "\(middle)":{"strategy":"merge","target":"\(target)"},"\(deleted)":{"strategy":"delete"}}}
        """.utf8)
        let release = try MagicDrillFixture.release(revision: 2, parent: bundled,
                                                    replacing: ["supplement:migrations": migration])
        let catalog = try release.catalog()
        XCTAssertEqual(try catalog.migratedID(for: old.uppercased()), target, "A merge chain ends at its last printing")
        XCTAssertNil(try catalog.migratedID(for: deleted))
        let unmigrated = "00000000-0000-4000-8000-000000000a05"
        XCTAssertEqual(try catalog.migratedID(for: unmigrated), unmigrated)

        let root = self.root!
        func coordinator(_ mode: MagicCatalogRolloutMode) -> MagicCatalogCoordinator {
            MagicCatalogCoordinator(
                store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1-\(mode.rawValue)")),
                keys: [], rolloutMode: mode,
                localCatalog: {
                    MagicCatalogV2Coordinator(rootURL: root.appendingPathComponent("v2-\(mode.rawValue)"), endpoint: nil,
                                              keys: [:], mode: mode == .remoteAuthority ? .localAuthority : .localShadow,
                                              bundled: catalog)
                })
        }
        func adapter(_ mode: MagicCatalogRolloutMode) -> MagicPriceAdapter {
            MagicPriceAdapter(catalogCoordinator: coordinator(mode))
        }
        let authority = await adapter(.remoteAuthority).mergedPrintingIDs([old, deleted, unmigrated])
        XCTAssertEqual(authority, [old: target], "Only a merge is followed; a deletion keeps its own row")
        let shadow = await adapter(.remoteValidationOnly).mergedPrintingIDs([old])
        XCTAssertTrue(shadow.isEmpty, "Shadow keeps live Scryfall authoritative")
        let legacy = await MagicPriceAdapter().mergedPrintingIDs([old])
        XCTAssertTrue(legacy.isEmpty)

        // A single price check of the saved printing is priced through the
        // printing it merged into.
        MagicDrillURLProtocol.handler = { request in
            guard request.url?.path == "/cards/\(target)" else { return (404, [:], Data()) }
            return (200, ["Content-Type": "application/json"], Data("""
            {"id":"\(target)","name":"Merged","set":"tst","set_name":"Test","collector_number":"1",\
            "lang":"en","digital":false,"finishes":["nonfoil"],"prices":{"usd":"4.50"}}
            """.utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MagicDrillURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let scryfall = ScryfallService(breaker: TCGdexCircuitBreaker(), session: session)
        let request = GamePriceRequest(
            identity: .init(game: .magic, printingID: old, setID: "tst", displaySetCode: "TST", cardNumber: "1",
                            language: "en"),
            variant: .nonfoil, pokemonPrintRun: nil, catalogRefreshOverride: nil)
        let priced = try await MagicPriceAdapter(catalogCoordinator: coordinator(.remoteAuthority),
                                                 scryfall: scryfall).refresh(request)
        XCTAssertEqual(priced.usablePrice?.unitMarketPriceUSD, 4.50)
        do {
            _ = try await MagicPriceAdapter(scryfall: scryfall).refresh(request)
            XCTFail("Without the local catalog a missing card is not found")
        } catch ScryfallError.cardNotFound {}
    }

    /// Stage 4, PR 4.6: owned copies saved from local printings keep their
    /// collection key, price key, Browse quote key, stored quote and portfolio
    /// value when the collection accepts a newer revision in local authority.
    /// A refresh that finds the same Scryfall prices then changes nothing.
    @MainActor
    func testPortfolioCarriesAcrossAnAcceptedRevisionWithNoPriceChange() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let source = try coordinator(.localAuthority)
        let accepted = Locked<[Int]>([])
        await source.bind { catalog in
            accepted.mutate { $0.append(catalog.manifest.payload.revision) }
            return true
        }
        // Four owned copies across sets, finishes and treatments: Alpha
        // nonfoil, a foil reprint, an etched Commander Legends card with frame
        // effects, and a showcase nonfoil.
        let picks: [(set: String, id: String, finish: PhysicalVariant, usd: String)] = [
            ("lea", "b0faa7f2-b547-42c4-a810-839da50dadfe", .nonfoil, "2.00"),
            ("2x2", "bd35664f-b99d-46b6-988e-8f2814b0a854", .foil, "15.25"),
            ("cmr", "006d1cf4-bdf2-4ed3-8583-38309807ce93", .etched, "40.50"),
            ("soa", "009bad41-5e96-4bb3-9f5e-66500fb8af29", .nonfoil, "0.35"),
        ]
        let revision1 = await source.catalog()
        var owned: [ScryfallCard] = []
        for pick in picks {
            let found = try await revision1.card(id: pick.id, inSet: pick.set)
            owned.append(try XCTUnwrap(found, pick.id))
        }
        @Sendable func liveJSON(_ card: ScryfallCard, _ finish: PhysicalVariant, _ usd: String) -> String {
            func list(_ values: [String]?) -> String {
                "[" + (values ?? []).map { "\"\($0)\"" }.joined(separator: ",") + "]"
            }
            let priceField = finish == .etched ? "usd_etched" : finish == .foil ? "usd_foil" : "usd"
            return """
            {"id":"\(card.id)","name":"\(card.name)","set":"\(card.setCode.lowercased())",\
            "set_name":"\(card.setName)","collector_number":"\(card.collectorNumber)","lang":"en",\
            "digital":false,"finishes":\(list(card.finishes)),"frame_effects":\(list(card.frameEffects)),\
            "promo_types":\(list(card.promoTypes)),"prices":{"\(priceField)":"\(usd)"}}
            """
        }

        // Save each copy from its local printing, as Browse does in authority,
        // and give it a dated Scryfall quote.
        let store = CollectionStore(context: context)
        let dated = Date.now.addingTimeInterval(-2 * 86_400)
        var rows: [(collectionKey: String, priceKey: String)] = []
        for (card, pick) in zip(owned, picks) {
            let key = try store.add(.magic(card), resolved: .init(variant: pick.finish, resolution: .userConfirmed))
                .collectionKey
            let row = try XCTUnwrap(context.fetch(FetchDescriptor<CollectedCard>(
                predicate: #Predicate { $0.collectionKey == key })).first)
            let live = IdentifiedCard.magic(try JSONDecoder().decode(ScryfallCard.self,
                from: Data(liveJSON(card, pick.finish, pick.usd).utf8)))
            XCTAssertTrue(PriceStore(context: context).storeOwnedPrice(
                CardPricing.price(for: live, variant: pick.finish,
                                  magicTreatments: live.magicTreatments(for: pick.finish), at: dated),
                collectionKey: row.collectionKey, at: dated, refreshCheckedAt: dated), pick.id)
            rows.append((row.collectionKey, row.priceKey))
        }
        try context.save()
        let epoch = dated.addingTimeInterval(-86_400)
        func portfolio() -> (Money, Int) {
            let computed = PortfolioReplaySnapshotBuilder.compute(context: ModelContext(container), epoch: epoch,
                                                                  through: .now, timeZone: .current)
            return (computed.valuation.value, computed.valuation.unpricedCount)
        }
        func quotes() throws -> [Double?] {
            let prices = PriceStore(context: ModelContext(container))
            return try rows.map { try XCTUnwrap(prices.record(forKey: $0.priceKey)).effectiveUnitMarketPriceUSD }
        }
        let valueBefore = portfolio()
        XCTAssertEqual(valueBefore.0, try XCTUnwrap(Money(rounding: 58.10)))
        XCTAssertEqual(valueBefore.1, 0)
        XCTAssertEqual(try quotes(), [2.0, 15.25, 40.5, 0.35])

        // Revision 2 changes the catalog: an unowned printing merges into the
        // first owned one. The collection accepts it.
        let unowned = "00000000-0000-4000-8000-000000000b01"
        server.publish(try MagicDrillFixture.release(
            revision: 2, parent: bundled, ancestors: ["1": bundled.manifestSHA256],
            replacing: ["supplement:migrations": Data("""
            {"migrations":{"\(unowned)":{"strategy":"merge","target":"\(owned[0].id)"}}}
            """.utf8)]))
        let result = await source.refresh(force: true)
        guard case .activated(revision: 2, _) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(accepted.value, [2])
        let revision2 = await source.catalog()
        XCTAssertEqual(try revision2.migratedID(for: unowned), owned[0].id)

        for ((card, pick), row) in zip(zip(owned, picks), rows) {
            XCTAssertEqual(try revision2.migratedID(for: card.id), card.id, "An owned printing is not migrated")
            let found = try await revision2.card(id: card.id, inSet: pick.set)
            let current = try XCTUnwrap(found, pick.id)
            XCTAssertEqual(IdentifiedCard.magic(current).collectionKey(variant: pick.finish), row.collectionKey)
            let set = CatalogSet(catalogID: .init(game: .magic, providerID: pick.set), name: current.setName,
                                 code: current.setCode, logoURL: nil, symbolURL: nil, cardCount: nil,
                                 releaseDate: nil, sortRank: 0)
            XCTAssertEqual(CatalogQuoteKey.make(for: BrowseCatalog.magicSummary(current, in: set),
                                                variant: pick.finish).rawValue, row.priceKey, pick.id)
        }
        XCTAssertEqual(try quotes(), [2.0, 15.25, 40.5, 0.35], "Accepting a revision moves no stored quote")
        XCTAssertEqual(portfolio().0, valueBefore.0)

        // A full refresh through the authority catalog finds the same prices.
        let collectionRequests = Locked(0)
        let ownedCards = owned
        MagicDrillURLProtocol.handler = { request in
            guard request.url?.path == "/cards/collection" else { return (404, [:], Data()) }
            collectionRequests.mutate { $0 += 1 }
            let cards = zip(ownedCards, picks).map { liveJSON($0, $1.finish, $1.usd) }.joined(separator: ",")
            return (200, ["Content-Type": "application/json"],
                    Data(#"{"object":"list","not_found":[],"data":["# .utf8) + Data(cards.utf8) + Data("]}".utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MagicDrillURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let scryfall = ScryfallService(breaker: TCGdexCircuitBreaker(), session: session,
                                       pacer: ScryfallRequestPacer(searchSpacing: .zero, generalSpacing: .zero))
        let root = self.root!
        let magic = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1")), keys: [],
            rolloutMode: .remoteAuthority, localCatalog: { source })
        let worker = PriceRefreshModelActor(modelContainer: container)
        await worker.configureGamePricing(PriceQuoteService(registry: .standard, adapters: try GamePriceAdapterRegistry(
            adapters: [MagicPriceAdapter(catalogCoordinator: magic, scryfall: scryfall)])))
        await worker.setScryfallServiceForTesting(scryfall)
        let outcome = await worker.run(.init(usesPriceFallback: false, includeImported: true,
            forceUnsupportedRetry: true, sortOldestFirst: false, maximumTargetCount: nil,
            markRecentlyCheckedIfEmpty: false, intent: .manual), progress: { _ in }, shouldContinue: nil)
        guard case let .completed(refresh) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(collectionRequests.value, 1, "One batch prices every owned copy")
        XCTAssertEqual(refresh.priced, 4)
        XCTAssertEqual(refresh.failed, 0)
        XCTAssertFalse(refresh.changedPrices, "The same prices are no change")
        XCTAssertFalse(refresh.providerUnreachable)
        XCTAssertEqual(try quotes(), [2.0, 15.25, 40.5, 0.35])
        let valueAfter = portfolio()
        XCTAssertEqual(valueAfter.0, valueBefore.0)
        XCTAssertEqual(valueAfter.1, 0)
        let keys = try ModelContext(container).fetch(FetchDescriptor<CollectedCard>()).map(\.collectionKey)
        XCTAssertEqual(Set(keys), Set(rows.map(\.collectionKey)), "No row is added, removed or rekeyed")
    }

    func testARevisionMustKeepPublishedMigrationHistory() throws {
        let migration = Data(#"{"migrations":{"00000000-0000-4000-8000-000000000999":{"strategy":"delete"}}}"#.utf8)
        let withHistory = try MagicDrillFixture.release(revision: 2, parent: bundled,
                                                        replacing: ["supplement:migrations": migration])
        let dropped = try MagicDrillFixture.release(revision: 3, parent: withHistory)
        XCTAssertNoThrow(try MagicCatalogV2Coordinator.validateTransition(
            from: bundled.catalog(), to: withHistory.catalog()))
        XCTAssertThrowsError(try MagicCatalogV2Coordinator.validateTransition(
            from: withHistory.catalog(), to: dropped.catalog())) {
            XCTAssertEqual($0 as? MagicCatalogV2Coordinator.TransitionError, .migrationHistoryDropped)
        }
        XCTAssertThrowsError(try MagicCatalogV2Coordinator.validateTransition(
            from: withHistory.catalog(), to: bundled.catalog())) {
            XCTAssertEqual($0 as? MagicCatalogV2Coordinator.TransitionError, .revisionNotNewer)
        }
    }

    @MainActor
    func testLocalAuthorityInstallsV2RegistryAndPropagatesActivationsToScanner() async throws {
        let source = try coordinator(.localAuthority)
        let magic = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1")),
            keys: [], rolloutMode: .remoteAuthority, localCatalog: { source }
        )
        await magic.bindCollection(isCurrent: { true })

        let model = ScannerViewModel(
            scanner: CardScanner(),
            priceQuoteService: PriceQuoteService(catalogRefreshOverride: { _, _, _ in .unavailable(nil) }),
            catalog: CardCatalog(magicCatalogCoordinator: magic),
            feedback: ScanFeedback(),
            magicCatalogCoordinator: magic,
            unresolvedScanStore: UnresolvedScanStore(fileURL: root.appendingPathComponent("unresolved.json")),
            sessionMetricsLog: ScanSessionMetricsLog(fileURL: root.appendingPathComponent("metrics.json"))
        )
        let expectedInitial = Set(try bundled.catalog().registry.scannerDefinitions.map { $0.code.uppercased() })
        XCTAssertLessThan(expectedInitial.count, MagicCatalogRegistry.bundledSeed.scannerDefinitions.count)
        let loadedInitial = await waitUntil {
            Set(model.magicSetDefinitionsForTesting.map { $0.code.uppercased() }) == expectedInitial
        }
        XCTAssertTrue(loadedInitial, "ScannerViewModel must load the v2 seed registry instead of the v1 bundled seed")
        let initialRevision = await magic.revision
        XCTAssertEqual(initialRevision, 1)

        // Publish revision 2 adding a new scan-enabled set descriptor to meta.
        let (_, baseShards) = try MagicDrillFixture.base()
        var meta = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(baseShards["meta"])) as? [String: Any])
        var sets = try XCTUnwrap(meta["sets"] as? [[String: Any]])
        sets.append([
            "scryfallSetID": "00000000-0000-4000-8000-000000000998",
            "code": "TST2",
            "displayName": "Test Set Two",
            "releaseDate": "2026-12-05",
            "setType": "expansion",
            "printedSize": 250,
            "cardCount": 250,
            "scanEnabled": true,
            "browseEnabled": true,
            "tileArtwork": [],
        ])
        meta["sets"] = sets
        let metaBytes = try JSONSerialization.data(withJSONObject: meta)
        let rev2 = try MagicDrillFixture.release(
            revision: 2, parent: bundled, ancestors: ["1": bundled.manifestSHA256],
            replacing: ["meta": metaBytes]
        )
        server.publish(rev2)

        let events = await magic.activationEvents()
        let eventTask = Task { () -> MagicCatalogCoordinator.ActivationEvent? in
            for await event in events { return event }
            return nil
        }

        let refreshed = await magic.refresh()
        guard case let .activated(event) = refreshed else { return XCTFail("\(refreshed)") }
        XCTAssertEqual(event.revision, 2)
        XCTAssertEqual(event.previousRevision, 1)
        XCTAssertTrue(event.scannerProjectionChanged)
        XCTAssertNotNil(event.registry.descriptor(forCode: "TST2"))
        let delivered = await eventTask.value
        XCTAssertEqual(delivered?.revision, 2)
        let activeRevision = await magic.revision
        XCTAssertEqual(activeRevision, 2)

        let updatedScanner = await waitUntil {
            model.magicSetDefinitionsForTesting.contains { $0.code.caseInsensitiveCompare("TST2") == .orderedSame }
        }
        XCTAssertTrue(updatedScanner, "ScannerViewModel must receive new Magic v2 set definitions on activation")
    }

    func testBindCollectionHandlesPostBuildAndStorageSwitchOrdering() async throws {
        let source = try coordinator(.localAuthority)
        let magic = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1")),
            keys: [], rolloutMode: .remoteAuthority, localCatalog: { source }
        )
        // Build the local catalog before binding.
        _ = await magic.localAuthorityCatalog()

        // Bind false, then rapidly switch to true; the latest binding must win.
        await magic.bindCollection(isCurrent: { false })
        await magic.bindCollection(isCurrent: { true })

        let rev2 = try hosted(2)
        server.publish(rev2)
        guard case let .activated(rev2Event) = await magic.refresh() else {
            return XCTFail("Latest true binding should authorize activation")
        }
        XCTAssertEqual(rev2Event.revision, 2)

        // Simulate a storage switch where the earlier bound session is no longer current.
        await magic.bindCollection(isCurrent: { false })
        server.publish(try hosted(3, parent: rev2))
        guard case .notModified = await magic.refresh() else {
            return XCTFail("Switching to a non-current binding must block later activations")
        }
        let activeRev = await magic.localAuthorityCatalog()?.manifest.payload.revision
        XCTAssertEqual(activeRev, 2)
    }

    func testRuntimeLifecycleWiresLaunchForegroundAndDeferredBindRefresh() async throws {
        let source = try coordinator(.localAuthority)
        let builds = Locked(0)
        let magic = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1")),
            keys: [], rolloutMode: .remoteAuthority, localCatalog: { builds.mutate { $0 += 1 }; return source }
        )
        let runtimes = try CardGameRuntimeContainer(runtimes: [MagicGameRuntime(coordinator: magic).runtime])

        let rev2 = try hosted(2)
        server.publish(rev2)
        // Refreshing at launch before binding must defer without inflating or fetching.
        await runtimes.refreshCatalogsAtLaunch()
        XCTAssertEqual(builds.value, 0)
        XCTAssertEqual(server.requestCount, 0)

        let current = Locked(true)
        await magic.bindCollection(isCurrent: { current.value })
        let activatedRev2 = await waitUntil { await magic.revision == 2 }
        XCTAssertTrue(activatedRev2, "Binding after an early launch refresh must trigger the deferred refresh")

        // Stage rev 3 while the collection is not current, then come back online-less
        // on foreground once the collection is current: rev 3 activates from pending slot.
        current.mutate { $0 = false }
        server.publish(try hosted(3, parent: rev2))
        await runtimes.refreshCatalogsOnForeground()
        let stuckAt2 = await magic.revision
        XCTAssertEqual(stuckAt2, 2)

        current.mutate { $0 = true }
        server.offline = true
        await runtimes.refreshCatalogsOnForeground()
        let activeRev3 = await magic.revision
        XCTAssertEqual(activeRev3, 3)
        let catalogRev3 = await magic.localAuthorityCatalog()?.manifest.payload.revision
        XCTAssertEqual(catalogRev3, 3)
    }

    func testLocalAuthorityCoordinatorDeallocatesWithoutRetainCycle() async throws {
        let source = try coordinator(.localAuthority)
        var magic: MagicCatalogCoordinator? = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1")),
            keys: [], rolloutMode: .remoteAuthority, localCatalog: { source }
        )
        weak let weakMagic = magic
        await magic?.bindCollection(isCurrent: { true })
        server.publish(try hosted(2))
        await magic?.refreshAtLaunch()
        let activeRev = await magic?.revision
        XCTAssertEqual(activeRev, 2)

        magic = nil
        let released = await waitUntil { weakMagic == nil }
        XCTAssertTrue(released, "MagicCatalogCoordinator listener task must not retain self")
    }

    func testShadowDiagnosticsExportIncludesRedactedPerSurfaceCounts() async throws {
        let shadow = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1-shadow")),
            keys: [], rolloutMode: .remoteValidationOnly,
            localCatalog: { try? self.coordinator(.localShadow) }
        )
        await shadow.recordLegacyParity(
            [.init(surface: .scanResolution, details: "lea #232: live a, local none")],
            comparing: [.browse, .scanResolution]
        )
        let exported = await shadow.shadowDiagnostics()
        let diagnostics = try XCTUnwrap(exported)
        XCTAssertEqual(diagnostics.rolloutMode, MagicCatalogRolloutMode.remoteValidationOnly.rawValue)
        XCTAssertTrue(diagnostics.localShadowConfigured)
        XCTAssertEqual(diagnostics.totalMismatches, 1)
        XCTAssertEqual(diagnostics.surfaces["browse"], .init(comparisons: 1, mismatches: 0, recentExamples: []))
        XCTAssertEqual(diagnostics.surfaces["scan-resolution"], .init(
            comparisons: 1, mismatches: 1, recentExamples: ["lea #232: live a, local none"]
        ))
        XCTAssertEqual(diagnostics.surfaces["search"]?.comparisons, 0)

        let snapshot = CloudSyncDiagnosticsSnapshot(
            schemaVersion: 1, appVersion: "1.0", buildNumber: "1", osVersion: "27.0", deviceClass: "iPhone",
            storageModeRaw: "local", cloudAccountStatusRaw: "available", attachmentStateRaw: "local",
            storeIDSuffix: "test",
            digest: CollectionStoreDigest(
                formatVersion: CollectionStoreDigest.currentFormatVersion,
                storeIDSuffix: "test", collectedCardCount: 0, totalQuantity: 0,
                priceRecordCount: 0, productIdentityCount: 0,
                collectionActivityCount: 0, inventoryEventCount: 0, materialSHA256: "abc"
            ),
            lastBootstrapErrorCategory: nil, generatedAt: .now, magicShadowParity: diagnostics
        )
        let data = try CollectionStoreDigester.redactedJSON(for: snapshot)
        let decoded = try JSONDecoder.diagnostics.decode(CloudSyncDiagnosticsSnapshot.self, from: data)
        XCTAssertEqual(decoded.magicShadowParity, diagnostics)

        let legacy = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root.appendingPathComponent("v1-legacy")),
            keys: [], rolloutMode: .legacyLive
        )
        let legacyDiagnostics = await legacy.shadowDiagnostics()
        XCTAssertNil(legacyDiagnostics, "Legacy live with no comparisons omits shadow diagnostics")
    }

    /// PR 4.10 automated shadow comparison: exercises the real Swift local
    /// reader (`MagicCatalogV2`, `MagicLocalBrowse`, `MagicCatalogRegistry`)
    /// against `legacy-live` Swift rules (`MagicCatalogPolicy`,
    /// `ScryfallService.validate`, `BrowseCatalog.magicSummary`) across every
    /// set and every printing in the bundled signed genesis seed.
    func testAutomatedShadowParityComparesLocalReaderAgainstLegacyLiveRules() async throws {
        let keys = MagicCatalogV2Bootstrap.keys(MagicCatalogSignatureVerifier.pinnedKeys)
        let seed = try XCTUnwrap(MagicCatalogV2Bootstrap.loadSeed(bundle: .main, keys: keys))
        XCTAssertTrue(seed.isSigned)

        let catalog = seed.catalog
        let localBrowse = MagicLocalBrowse(catalog: catalog)
        let scryfall = ScryfallService()

        // 1. Set directory parity: Browse, scanner, and routing descriptors.
        let browseSets = await localBrowse.sets()
        let browseByCode = Dictionary(uniqueKeysWithValues: browseSets.map { ($0.providerID.lowercased(), $0) })
        XCTAssertGreaterThan(browseSets.count, 600)
        var legacyChildrenByParent: [String: [MagicChildSet]] = [:]
        for descriptor in catalog.registry.descriptors {
            if let routingKind = descriptor.routingKind, let parent = descriptor.parentSetCode?.uppercased() {
                let contentKind: MagicContentKind = routingKind == .token ? .token : .artCard
                legacyChildrenByParent[parent, default: []].append(
                    MagicChildSet(code: descriptor.code.uppercased(), name: descriptor.displayName,
                                  parentCode: parent, setType: descriptor.setType, contentKind: contentKind)
                )
            }
        }
        for descriptor in catalog.registry.descriptors {
            let providerSet = MagicCatalogProviderSet(
                id: descriptor.scryfallSetID,
                code: descriptor.code.lowercased(),
                name: descriptor.displayName,
                releasedAt: descriptor.releaseDate,
                setType: descriptor.setType,
                cardCount: descriptor.cardCount,
                printedSize: descriptor.printedSize,
                iconSVGURL: descriptor.iconSVGURL,
                parentSetCode: descriptor.parentSetCode?.lowercased(),
                digital: false
            )
            if descriptor.browseEnabled {
                XCTAssertTrue(
                    MagicCatalogPolicy.isBrowseEligible(providerSet),
                    "Browse-enabled set \(descriptor.code) must satisfy legacy-live Browse policy"
                )
                XCTAssertNotNil(browseByCode[descriptor.code.lowercased()], descriptor.code)
            }
            if descriptor.scanEnabled {
                XCTAssertTrue(
                    MagicCatalogPolicy.isScannerEligible(providerSet),
                    "Scan-enabled set \(descriptor.code) must satisfy legacy-live scanner policy"
                )
            }
            if let routingKind = descriptor.routingKind {
                let parent = try XCTUnwrap(descriptor.parentSetCode, "Routed child \(descriptor.code) needs parent").lowercased()
                let contentKind: MagicContentKind = routingKind == .token ? .token : .artCard
                let localChild = catalog.registry.child(for: contentKind, parentCode: parent)?.code.lowercased()
                let legacyChild = ScryfallService.childSet(
                    for: contentKind, parentCode: parent, in: legacyChildrenByParent
                )?.code.lowercased()
                XCTAssertEqual(localChild, legacyChild,
                               "Local routing for \(parent) (\(contentKind)) must match legacy-live childSet")
            }
        }

        // 2. Full-catalog printing parity across every set shard.
        var browseChecked = 0
        var scanChecked = 0
        var routedChecked = 0
        for descriptor in catalog.registry.descriptors {
            let code = descriptor.code.lowercased()
            let cards = try await catalog.cards(inSet: code)
            if cards.isEmpty { continue }

            if descriptor.browseEnabled, let browseSet = browseByCode[code] {
                for card in cards {
                    let summary = BrowseCatalog.magicSummary(card, in: browseSet)
                    XCTAssertEqual(summary.providerID, card.id)
                    XCTAssertEqual(summary.setID, browseSet.catalogID)
                    XCTAssertEqual(summary.collectorNumber, card.collectorNumber)
                    XCTAssertFalse(IdentifiedCard.magic(card).variantEvidence.catalogVariants.isEmpty, card.id)
                    browseChecked += 1
                }
            }

            if descriptor.scanEnabled {
                for card in cards {
                    let matches = try await catalog.cards(inSet: code, collectorNumber: card.collectorNumber)
                    XCTAssertTrue(matches.contains { $0.id == card.id },
                                  "Local scan lookup missed \(code) #\(card.collectorNumber) (\(card.id))")
                    let localAccepted = matches.filter {
                        (try? scryfall.validate($0, setCode: code, collectorNumber: card.collectorNumber,
                                                language: "en", requiresScannableCard: false)) != nil
                    }
                    let legacyAccepted = (try? scryfall.validate(
                        card, setCode: code, collectorNumber: card.collectorNumber,
                        language: "en", requiresScannableCard: false
                    )) != nil
                    XCTAssertEqual(
                        localAccepted.contains { $0.id == card.id },
                        legacyAccepted,
                        "Local vs legacy-live scan validation disagreed on \(code) #\(card.collectorNumber) (\(card.id))"
                    )
                    if legacyAccepted {
                        scanChecked += 1
                    }
                }
            }

            if descriptor.routingKind != nil {
                for card in cards {
                    let matches = try await catalog.cards(inSet: code, collectorNumber: card.collectorNumber)
                    XCTAssertTrue(matches.contains { $0.id == card.id },
                                  "Routed child lookup missed \(code) #\(card.collectorNumber) (\(card.id))")
                    routedChecked += 1
                }
            }
        }

        XCTAssertGreaterThan(browseChecked, 90_000)
        XCTAssertGreaterThan(scanChecked, 60_000)
        XCTAssertGreaterThan(routedChecked, 5_000)
    }
}

private extension JSONDecoder {
    static var diagnostics: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

@MainActor
private func waitUntil(timeout: Duration = .seconds(3), condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}

/// Scryfall offline: every request fails and is counted.
private final class MagicOfflineScryfallProtocol: URLProtocol {
    static let requests = Locked(0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.mutate { $0 += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
