import CryptoKit
import Foundation
import SwiftData
import XCTest
@testable import TradingCardScanner

private final class ReleaseChannelURLProtocol: URLProtocol {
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

private actor ChannelServer {
    struct ReleaseFixture {
        let revision: Int
        let pointerBytes: Data
        let manifestBytes: Data
        let pointer: CatalogPointerPayload
        let manifest: CatalogManifestPayload
        let shardsByPath: [String: Data]
    }

    var currentRelease: ReleaseFixture?
    var etag: String?
    var requests: [URLRequest] = []
    var corruptShardPath: String?

    func publish(_ release: ReleaseFixture, etag: String) {
        currentRelease = release
        self.etag = etag
    }

    func setCorruptShardPath(_ path: String?) {
        corruptShardPath = path
    }

    func requestCount(forPathSuffix suffix: String) -> Int {
        requests.filter { $0.url?.path.hasSuffix(suffix) == true }.count
    }

    func resetRequests() {
        requests.removeAll()
    }

    func response(for request: URLRequest) -> (Int, [String: String], [Data]) {
        requests.append(request)
        guard let url = request.url, let release = currentRelease else {
            return (404, [:], [])
        }
        if url.path == "/yugioh/v2/current.json" {
            if let etag, request.value(forHTTPHeaderField: "If-None-Match") == etag {
                return (304, ["ETag": etag], [])
            }
            let headers = etag.map { ["ETag": $0] } ?? [:]
            return (200, headers, [release.pointerBytes])
        }
        let trimmed = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        if trimmed == release.pointer.manifestPath {
            return (200, [:], [release.manifestBytes])
        }
        if let bytes = release.shardsByPath[trimmed] {
            if corruptShardPath == trimmed {
                return (200, [:], [Data("{\"tampered\":true}".utf8)])
            }
            return (200, [:], [bytes])
        }
        return (404, [:], [])
    }
}

private enum ReleaseChannelFixture {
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

    static func buildRelease(
        revision: Int,
        shards: [(id: String, kind: CatalogShardKind, partition: String?, body: Data)],
        privateKey: Curve25519.Signing.PrivateKey,
        keyID: String = "yugioh-production-k1",
        parentRevision: Int? = nil,
        parentManifestSHA256: String? = nil,
        checkpointBaseSHA256: String? = nil,
        legacyV1AnchorSHA256: String? = nil,
        ancestors: [String: String]? = nil,
        timestamp: String = "2026-10-20T00:00:00Z"
    ) throws -> ChannelServer.ReleaseFixture {
        var entries: [CatalogShardEntry] = []
        var shardsByPath: [String: Data] = [:]
        for item in shards {
            let sha = CatalogChannelWire.sha256Hex(item.body)
            let path = "yugioh/v2/shards/\(sha).json"
            entries.append(CatalogShardEntry(
                id: item.id,
                kind: item.kind,
                path: path,
                sha256: sha,
                bytes: item.body.count,
                partitionKey: item.partition
            ))
            shardsByPath[path] = item.body
        }
        entries.sort { ($0.kind.sortOrder, $0.id) < ($1.kind.sortOrder, $1.id) }
        let manifest = CatalogManifestPayload(
            schemaVersion: 2,
            game: "yugioh",
            revision: revision,
            status: CatalogChannelPublicationState.approved.rawValue,
            generation: "yugioh-en-channel-\(revision)",
            policyVersion: "yugioh-provider-membership-v1-2026-10-21",
            capturedAt: timestamp,
            totalShardBytes: entries.reduce(0) { $0 + $1.bytes },
            summary: ["sets": .int(1), "printings": .int(entries.count)],
            shards: entries,
            reviewID: "review-\(revision)",
            parentRevision: parentRevision,
            parentManifestSHA256: parentManifestSHA256,
            checkpointBaseSHA256: checkpointBaseSHA256,
            legacyV1AnchorSHA256: legacyV1AnchorSHA256,
            ancestors: ancestors
        )
        let manifestBytes = try CatalogChannelWire.signEnvelope(
            payload: try CatalogChannelWire.canonicalJSONData(manifest),
            keyID: keyID,
            privateKey: privateKey
        )
        let manifestSHA = CatalogChannelWire.sha256Hex(manifestBytes)
        let pointer = CatalogPointerPayload(
            schemaVersion: 2,
            game: "yugioh",
            revision: revision,
            status: CatalogChannelPublicationState.approved.rawValue,
            generation: manifest.generation,
            policyVersion: manifest.policyVersion,
            publishedAt: timestamp,
            manifestPath: "yugioh/v2/manifests/\(manifestSHA).json",
            manifestSHA256: manifestSHA,
            manifestBytes: manifestBytes.count,
            parentRevision: parentRevision,
            parentManifestSHA256: parentManifestSHA256,
            reviewID: manifest.reviewID
        )
        let pointerBytes = try CatalogChannelWire.signEnvelope(
            payload: try CatalogChannelWire.canonicalJSONData(pointer),
            keyID: keyID,
            privateKey: privateKey
        )
        return ChannelServer.ReleaseFixture(
            revision: revision,
            pointerBytes: pointerBytes,
            manifestBytes: manifestBytes,
            pointer: pointer,
            manifest: manifest,
            shardsByPath: shardsByPath
        )
    }
}

private final class ClockBox: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

private final class AckGate: @unchecked Sendable {
    private let lock = NSLock()
    var allowAck = false
    var calls: [Int] = []
    func record(_ rev: Int) -> Bool {
        lock.withLock {
            calls.append(rev)
            return allowAck
        }
    }
}

final class CatalogReleaseChannelTests: XCTestCase {
    private var root: URL!
    private let bundledAnchor = String(repeating: "a", count: 64)
    private let baseNow = ISO8601DateFormatter().date(from: "2026-10-20T01:00:00Z")!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ReleaseChannel-\(UUID())")
    }

    override func tearDown() {
        ReleaseChannelURLProtocol.handler = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeConfiguration(server: ChannelServer) -> URLSessionConfiguration {
        ReleaseChannelURLProtocol.handler = { request in
            let semaphore = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var result: (Int, [String: String], [Data]) = (500, [:], [])
            Task {
                result = await server.response(for: request)
                semaphore.signal()
            }
            semaphore.wait()
            return result
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ReleaseChannelURLProtocol.self]
        return cfg
    }

    func testActivationAckRequiredBeforeETagAdvancesAndSameRevisionRetriesReconcilePendingAck() async throws {
        let (priv, pub) = try ReleaseChannelFixture.keys()
        let meta = ("meta", CatalogShardKind.metadata, nil as String?, Data("{\"meta\":1}".utf8))
        let set1 = ("set:1", CatalogShardKind.set, "1" as String?, Data("{\"set\":1}".utf8))
        let rev1 = try ReleaseChannelFixture.buildRelease(
            revision: 1,
            shards: [meta, set1],
            privateKey: priv,
            checkpointBaseSHA256: bundledAnchor
        )

        let server = ChannelServer()
        await server.publish(rev1, etag: "\"etag-1\"")
        let cfg = makeConfiguration(server: server)
        let shardStore = CatalogShardStore(
            rootURL: root.appendingPathComponent("shards"),
            safetyMarginBytes: 1_024,
            freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
        )
        let gate = AckGate()
        let clock = ClockBox(baseNow)

        let channel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: root.appendingPathComponent("channel"),
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            cooldown: 600,
            configuration: cfg,
            shardStore: shardStore,
            now: { clock.now },
            onActivate: { release in gate.record(release.pointer.payload.revision) }
        )

        // 1st attempt: onActivate returns false -> staged, slot saved, NO ETag saved!
        let first = await channel.refresh()
        XCTAssertEqual(first, .pendingActivation(revision: 1))
        let pendingAfterFirst = await channel.hasPendingActivation()
        XCTAssertTrue(pendingAfterFirst)
        let ackAfterFirst = await channel.persistedActivationAck()
        XCTAssertNil(ackAfterFirst)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("channel/pointer-etag.json").path))

        // 2nd attempt (within cooldown, must NOT throttle because activation ack is pending!):
        // Does NOT send If-None-Match, reuses intact shards, acks activation, and saves ETag.
        gate.allowAck = true
        await server.resetRequests()
        let second = await channel.refresh()
        XCTAssertEqual(second, .activated(revision: 1, previousRevision: nil))
        let pendingAfterSecond = await channel.hasPendingActivation()
        XCTAssertFalse(pendingAfterSecond)
        let ackAfterSecond = await channel.persistedActivationAck()
        XCTAssertEqual(ackAfterSecond?.revision, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("channel/pointer-etag.json").path))
        let shardFetchesOnRetry = await server.requestCount(forPathSuffix: rev1.manifest.shards[0].path)
        XCTAssertEqual(shardFetchesOnRetry, 0, "Intact shards must be reused on same-revision retry")

        // 3rd attempt (forced after ack): sends If-None-Match and receives 304 .notModified.
        let third = await channel.refresh(force: true)
        XCTAssertEqual(third, .notModified)
        let recordedRequests = await server.requests
        XCTAssertEqual(recordedRequests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"etag-1\"")
    }

    func testRestartReconciliationRecoversUnacknowledgedActivationAndSameRevisionRepairsCorruptShard() async throws {
        let (priv, pub) = try ReleaseChannelFixture.keys()
        let meta = ("meta", CatalogShardKind.metadata, nil as String?, Data("{\"meta\":1}".utf8))
        let set1 = ("set:1", CatalogShardKind.set, "1" as String?, Data("{\"set\":1}".utf8))
        let rev1 = try ReleaseChannelFixture.buildRelease(
            revision: 1,
            shards: [meta, set1],
            privateKey: priv,
            checkpointBaseSHA256: bundledAnchor
        )

        let server = ChannelServer()
        await server.publish(rev1, etag: "\"etag-1\"")
        let cfg = makeConfiguration(server: server)
        let shardRoot = root.appendingPathComponent("shards")
        let channelRoot = root.appendingPathComponent("channel")
        let shardStore = CatalogShardStore(
            rootURL: shardRoot,
            safetyMarginBytes: 1_024,
            freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
        )
        let initialGate = AckGate() // Simulate crash before activation ack commits.
        let initialChannel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: channelRoot,
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            configuration: cfg,
            shardStore: shardStore,
            now: { self.baseNow },
            onActivate: { release in initialGate.record(release.pointer.payload.revision) }
        )
        let initialResult = await initialChannel.refresh()
        XCTAssertEqual(initialResult, .pendingActivation(revision: 1))

        // Corrupt one local shard before simulated app restart to test offline/restart guard + online repair.
        let set1Entry = rev1.manifest.shards.first { $0.id == "set:1" }!
        let set1URL = try await shardStore.shardFileURL(sha256: set1Entry.sha256)
        try Data("BROKEN".utf8).write(to: set1URL, options: .atomic)

        let restartedGate = AckGate()
        restartedGate.allowAck = true
        let restartedShardStore = CatalogShardStore(
            rootURL: shardRoot,
            safetyMarginBytes: 1_024,
            freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
        )
        let restartedChannel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: channelRoot,
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            configuration: cfg,
            shardStore: restartedShardStore,
            now: { self.baseNow },
            onActivate: { release in restartedGate.record(release.pointer.payload.revision) }
        )

        // Offline reconcile detects corrupt shard and stays pending rather than falsely acking.
        let corruptReconcile = await restartedChannel.reconcilePendingActivation()
        XCTAssertEqual(corruptReconcile, .pendingActivation(revision: 1))
        XCTAssertTrue(restartedGate.calls.isEmpty)

        // Online refresh fetches pointer without ETag, repairs corrupt set:1 shard, acks activation, and writes ETag!
        await server.resetRequests()
        let repaired = await restartedChannel.refresh()
        XCTAssertEqual(repaired, .activated(revision: 1, previousRevision: nil))
        XCTAssertEqual(restartedGate.calls, [1])
        XCTAssertEqual(try Data(contentsOf: set1URL), set1.3)
        let set1Fetches = await server.requestCount(forPathSuffix: set1Entry.path)
        XCTAssertEqual(set1Fetches, 1)
        let postRepair304 = await restartedChannel.refresh(force: true)
        XCTAssertEqual(postRepair304, .notModified)

        // Clean restart when ack was ONLY missing on intact shards reconciles offline immediately!
        try FileManager.default.removeItem(at: channelRoot.appendingPathComponent("activation-ack.json"))
        let thirdGate = AckGate()
        thirdGate.allowAck = true
        let offlineReconcileChannel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: channelRoot,
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }),
            now: { self.baseNow },
            onActivate: { release in thirdGate.record(release.pointer.payload.revision) }
        )
        let cleanReconcile = await offlineReconcileChannel.reconcilePendingActivation()
        XCTAssertEqual(cleanReconcile, .activated(revision: 1, previousRevision: nil))
        XCTAssertEqual(thirdGate.calls, [1])
        let cleanAck = await offlineReconcileChannel.persistedActivationAck()
        XCTAssertEqual(cleanAck?.revision, 1)
    }

    func testShadowValidationAntiRollbackUnanchoredRejectionAndInterruptedDownload() async throws {
        let (priv, pub) = try ReleaseChannelFixture.keys()
        let meta = ("meta", CatalogShardKind.metadata, nil as String?, Data("{\"meta\":1}".utf8))
        let set1 = ("set:1", CatalogShardKind.set, "1" as String?, Data("{\"set\":1}".utf8))
        let set2 = ("set:2", CatalogShardKind.set, "2" as String?, Data("{\"set\":2}".utf8))

        let rev1 = try ReleaseChannelFixture.buildRelease(
            revision: 1,
            shards: [meta, set1],
            privateKey: priv,
            checkpointBaseSHA256: bundledAnchor
        )
        let rev2 = try ReleaseChannelFixture.buildRelease(
            revision: 2,
            shards: [meta, set2],
            privateKey: priv,
            parentRevision: 1,
            parentManifestSHA256: rev1.pointer.manifestSHA256,
            checkpointBaseSHA256: bundledAnchor,
            ancestors: ["1": rev1.pointer.manifestSHA256]
        )
        let unanchoredRev3 = try ReleaseChannelFixture.buildRelease(
            revision: 3,
            shards: [meta, set2],
            privateKey: priv
        )

        let server = ChannelServer()
        await server.publish(rev1, etag: "\"etag-1\"")
        let cfg = makeConfiguration(server: server)

        // Shadow mode validates without mutating active state.
        let shadowChannel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: root.appendingPathComponent("shadow"),
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .shadowValidation,
            bundledAnchorSHA256: bundledAnchor,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: root.appendingPathComponent("shadow-shards"), safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }),
            now: { self.baseNow }
        )
        let shadowResult = await shadowChannel.refresh()
        XCTAssertEqual(shadowResult, .shadowValidated(revision: 1))
        let shadowActive = await shadowChannel.activeRevision()
        XCTAssertNil(shadowActive)

        // Rejects unanchored release.
        await server.publish(unanchoredRev3, etag: "\"etag-3\"")
        let shardStore = CatalogShardStore(
            rootURL: root.appendingPathComponent("shards"),
            safetyMarginBytes: 1_024,
            freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
        )
        let authChannel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: root.appendingPathComponent("auth"),
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            cooldown: 600,
            configuration: cfg,
            shardStore: shardStore,
            now: { self.baseNow }
        )
        if case .rejected = await authChannel.refresh() {} else { XCTFail("Expected unanchored release rejection") }

        // Activate rev2 via ancestry checkpoint, then reject rev1 rollback and corrupt rev3 staging.
        await server.publish(rev2, etag: "\"etag-2\"")
        let rev2Result = await authChannel.refresh()
        XCTAssertEqual(rev2Result, .activated(revision: 2, previousRevision: nil))

        await server.publish(rev1, etag: "\"etag-1\"")
        if case .rejected = await authChannel.refresh(force: true) {} else { XCTFail("Expected rollback rejection") }
        let revAfterRollback = await authChannel.activeRevision()
        XCTAssertEqual(revAfterRollback, 2)

        // Corrupt shard during rev 3 download preserves rev 2 active slot and leaves no leaked pins.
        let validRev3 = try ReleaseChannelFixture.buildRelease(
            revision: 3,
            shards: [meta, ("set:3", .set, "3", Data("{\"set\":3}".utf8))],
            privateKey: priv,
            parentRevision: 2,
            parentManifestSHA256: rev2.pointer.manifestSHA256,
            ancestors: ["2": rev2.pointer.manifestSHA256]
        )
        await server.publish(validRev3, etag: "\"etag-3\"")
        await server.setCorruptShardPath(validRev3.manifest.shards.first { $0.id == "set:3" }!.path)
        if case .rejected = await authChannel.refresh(force: true) {} else { XCTFail("Expected corrupt download rejection") }
        let revAfterCorrupt = await authChannel.activeRevision()
        XCTAssertEqual(revAfterCorrupt, 2)
    }

    @MainActor
    func testCollectionAuthorizedActivationSourceAckGatesETagWithRealSwiftDataContainer() async throws {
        let (priv, pub) = try ReleaseChannelFixture.keys()
        let meta = ("meta", CatalogShardKind.metadata, nil as String?, Data("{\"meta\":1}".utf8))
        let set1 = ("set:1", CatalogShardKind.set, "1" as String?, Data("{\"set\":1}".utf8))
        let rev1 = try ReleaseChannelFixture.buildRelease(
            revision: 1,
            shards: [meta, set1],
            privateKey: priv,
            checkpointBaseSHA256: bundledAnchor
        )

        let bundledCatalog = try YuGiOhCatalog.bundled.get()
        let container = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let source = GameCatalogActivationSourceRegistryStub(game: .yuGiOh)
        let authorizedSource = CollectionAuthorizedActivationSource(source: source, container: container)
        enum WriteInjectedError: Error { case simulatedSaveFailure }
        var shouldFailSave = true
        authorizedSource.setBeforeSaveForTesting { _ in
            if shouldFailSave { throw WriteInjectedError.simulatedSaveFailure }
        }

        let server = ChannelServer()
        await server.publish(rev1, etag: "\"etag-sd\"")
        let cfg = makeConfiguration(server: server)
        let channelRoot = root.appendingPathComponent("swiftdata-channel")
        let channel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: channelRoot,
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            configuration: cfg,
            shardStore: CatalogShardStore(
                rootURL: root.appendingPathComponent("swiftdata-shards"),
                safetyMarginBytes: 1_024,
                freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
            ),
            now: { self.baseNow },
            onActivate: { activated in
                let rev = activated.pointer.payload.revision
                let authority = GameCatalogPriceAuthority(
                    game: .yuGiOh,
                    managedSources: [.tcgCSV],
                    identityByPriceKey: ["yugioh:test:\(rev):unlimited": "map-\(rev)"]
                )
                let snapshot = GameCatalogSnapshot(
                    revision: rev,
                    catalog: YuGiOhCatalogAdapter(catalog: bundledCatalog),
                    recognizer: YuGiOhRecognitionAdapter(catalog: bundledCatalog),
                    variantPolicy: YuGiOhVariantPolicy(),
                    priceAuthority: authority
                )
                return await MainActor.run {
                    authorizedSource.installSnapshot(snapshot, timeout: .wait)
                }
            }
        )

        // Seed a managed price record so beforeSaveForTesting fires when withdrawing!
        let ctx = container.mainContext
        _ = PriceStore(context: ctx).store(
            .price(NormalizedPrice(
                unitMarketPriceUSD: 5,
                currencyCode: "USD",
                source: .tcgCSV,
                sourceVariantID: "tcgplayer:1:Unlimited",
                sourceUpdatedAt: nil,
                fetchedAt: baseNow
            )),
            game: .yuGiOh,
            printingID: "legacy-removed",
            variantID: "unlimited",
            at: baseNow
        )
        try ctx.save()

        // First attempt: CollectionAuthorizedActivationSource save fails -> pendingActivation, NO ETag!
        let failedInstall = await channel.refresh()
        XCTAssertEqual(failedInstall, .pendingActivation(revision: 1))
        let pendingAck = await channel.persistedActivationAck()
        XCTAssertNil(pendingAck)
        XCTAssertFalse(FileManager.default.fileExists(atPath: channelRoot.appendingPathComponent("pointer-etag.json").path))

        // Clear fault and retry -> installs collection authority, commits ack, saves ETag, and 304s cleanly.
        shouldFailSave = false
        let retriedInstall = await channel.refresh()
        XCTAssertEqual(retriedInstall, .activated(revision: 1, previousRevision: nil))
        let committedAck = await channel.persistedActivationAck()
        XCTAssertEqual(committedAck?.revision, 1)
        let afterAck304 = await channel.refresh(force: true)
        XCTAssertEqual(afterAck304, .notModified)
    }

    func testCooldownThrottlingAndConcurrentRefreshCoalescing() async throws {
        let (priv, pub) = try ReleaseChannelFixture.keys()
        let meta = ("meta", CatalogShardKind.metadata, nil as String?, Data("{\"meta\":1}".utf8))
        let rev1 = try ReleaseChannelFixture.buildRelease(
            revision: 1,
            shards: [meta],
            privateKey: priv,
            checkpointBaseSHA256: bundledAnchor
        )

        let server = ChannelServer()
        await server.publish(rev1, etag: "\"etag-c\"")
        let cfg = makeConfiguration(server: server)
        let clock = ClockBox(baseNow)
        let channel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: root.appendingPathComponent("coalesce"),
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            cooldown: 900,
            configuration: cfg,
            shardStore: CatalogShardStore(
                rootURL: root.appendingPathComponent("coalesce-shards"),
                safetyMarginBytes: 1_024,
                freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
            ),
            now: { clock.now }
        )

        async let first = channel.refreshAtLaunch()
        async let second = channel.refreshAtLaunch()
        let results = await [first, second]
        XCTAssertTrue(results.allSatisfy { $0 == .activated(revision: 1, previousRevision: nil) })
        let initialPointerCount = await server.requestCount(forPathSuffix: "/yugioh/v2/current.json")
        XCTAssertEqual(initialPointerCount, 1)

        // Foreground refresh within 900s cooldown is throttled cleanly without network traffic.
        clock.now = clock.now.addingTimeInterval(300)
        let throttledResult = await channel.refreshOnForeground()
        XCTAssertEqual(throttledResult, .throttled)
        let postThrottleCount = await server.requestCount(forPathSuffix: "/yugioh/v2/current.json")
        XCTAssertEqual(postThrottleCount, 1)

        // After cooldown elapses, foreground refresh checks with conditional ETag and returns .notModified.
        clock.now = clock.now.addingTimeInterval(700)
        let elapsedResult = await channel.refreshOnForeground()
        XCTAssertEqual(elapsedResult, .notModified)
        let postCooldownCount = await server.requestCount(forPathSuffix: "/yugioh/v2/current.json")
        XCTAssertEqual(postCooldownCount, 2)
    }
}

private actor GameCatalogActivationSourceRegistryStub: GameCatalogActivationSource {
    nonisolated let game: CardGame
    init(game: CardGame) { self.game = game }
    func currentSnapshot() async -> GameCatalogSnapshot? { nil }
    func activationSnapshots() async -> AsyncStream<GameCatalogSnapshot> { AsyncStream { $0.finish() } }
    func refreshAtLaunch() async {}
}
