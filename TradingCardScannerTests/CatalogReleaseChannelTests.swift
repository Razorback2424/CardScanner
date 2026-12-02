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
    var missingShardPath: String?
    var pointerStatusOverride: Int?
    var allShardsByPath: [String: Data] = [:]

    func publish(_ release: ReleaseFixture, etag: String) {
        currentRelease = release
        self.etag = etag
        for (path, data) in release.shardsByPath {
            allShardsByPath[path] = data
        }
    }

    func setCorruptShardPath(_ path: String?) {
        corruptShardPath = path
    }

    func setMissingShardPath(_ path: String?) {
        missingShardPath = path
    }

    func setPointerStatusOverride(_ status: Int?) {
        pointerStatusOverride = status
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
            if let override = pointerStatusOverride {
                return (override, [:], [])
            }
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
        if missingShardPath == trimmed {
            return (404, [:], [])
        }
        if let bytes = release.shardsByPath[trimmed] ?? allShardsByPath[trimmed] {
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
        var saveAttempts = 0
        authorizedSource.setBeforeSaveForTesting { _ in
            saveAttempts += 1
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

        let priceKey = PriceRecord.key(game: .yuGiOh, printingID: "legacy-removed", variantID: "unlimited")
        // Read persisted state in a fresh context, not the writer's cached model.
        func persistedPrice() throws -> (invalidated: Bool, amount: Double?) {
            let reader = ModelContext(container)
            let record = try XCTUnwrap(try reader.fetch(FetchDescriptor<PriceRecord>()).first { $0.key == priceKey })
            return (record.isInvalidated, record.unitMarketPriceUSD)
        }
        let originalPrice = try persistedPrice()
        XCTAssertFalse(originalPrice.invalidated)
        XCTAssertEqual(originalPrice.amount, 5)
        XCTAssertEqual(saveAttempts, 0)

        // First attempt: CollectionAuthorizedActivationSource save fails -> pendingActivation, NO ETag!
        let failedInstall = await channel.refresh()
        XCTAssertEqual(failedInstall, .pendingActivation(revision: 1))
        XCTAssertGreaterThan(saveAttempts, 0, "The injected save failure must actually execute")
        let failedPrice = try persistedPrice()
        XCTAssertFalse(failedPrice.invalidated, "Failed acceptance must not persist a withdrawal")
        XCTAssertEqual(failedPrice.amount, originalPrice.amount)
        let failedSaveAttempts = saveAttempts
        let pendingAck = await channel.persistedActivationAck()
        XCTAssertNil(pendingAck)
        XCTAssertFalse(FileManager.default.fileExists(atPath: channelRoot.appendingPathComponent("pointer-etag.json").path))

        // Clear fault and retry -> installs collection authority, commits ack, saves ETag, and 304s cleanly.
        shouldFailSave = false
        let retriedInstall = await channel.refresh()
        XCTAssertEqual(retriedInstall, .activated(revision: 1, previousRevision: nil))
        XCTAssertGreaterThan(saveAttempts, failedSaveAttempts, "Retry must commit the previously failed withdrawal")
        let retriedPrice = try persistedPrice()
        XCTAssertTrue(retriedPrice.invalidated)
        XCTAssertNil(retriedPrice.amount)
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

    func testCorruptedActiveShardCannotBypassTransitionValidationWhenUpgradingToNewerRevision() async throws {
        let (priv, pub) = try ReleaseChannelFixture.keys()
        let meta = ("meta", CatalogShardKind.metadata, nil as String?, Data("{\"meta\":1}".utf8))
        let rev1Set = ("set:1", CatalogShardKind.set, "1" as String?, Data("{\"set\":1}".utf8))
        let rev2Set = ("set:1", CatalogShardKind.set, "1" as String?, Data("{\"set\":2}".utf8))
        let rev1 = try ReleaseChannelFixture.buildRelease(
            revision: 1,
            shards: [meta, rev1Set],
            privateKey: priv,
            checkpointBaseSHA256: bundledAnchor
        )
        let rev2 = try ReleaseChannelFixture.buildRelease(
            revision: 2,
            shards: [meta, rev2Set],
            privateKey: priv,
            parentRevision: 1,
            parentManifestSHA256: CatalogChannelWire.sha256Hex(rev1.manifestBytes)
        )

        final class TransitionRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var observedPreviousRevisions: [Int?] = []
            var rejectNext = false
            func record(_ previous: Int?) throws {
                let shouldReject: Bool = lock.withLock {
                    observedPreviousRevisions.append(previous)
                    return rejectNext
                }
                if shouldReject {
                    throw NSError(domain: "TransitionTest", code: 42)
                }
            }
        }

        let server = ChannelServer()
        await server.publish(rev1, etag: "\"etag-1\"")
        let cfg = makeConfiguration(server: server)
        let shardsRoot = root.appendingPathComponent("corrupt-upgrade-shards")
        let shardStore = CatalogShardStore(
            rootURL: shardsRoot,
            safetyMarginBytes: 1_024,
            freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
        )
        let recorder = TransitionRecorder()

        let channel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: root.appendingPathComponent("corrupt-upgrade-channel"),
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            cooldown: 0,
            configuration: cfg,
            shardStore: shardStore,
            now: { self.baseNow },
            validateTransition: { previous, _ in
                try recorder.record(previous?.pointer.payload.revision)
            }
        )

        let activatedRev1 = await channel.refresh(force: true)
        XCTAssertEqual(activatedRev1, .activated(revision: 1, previousRevision: nil))
        XCTAssertEqual(recorder.observedPreviousRevisions, [nil])

        // Corrupt rev 1's local set shard on disk and publish rev 2.
        let corruptEntry = try XCTUnwrap(rev1.manifest.shards.first { $0.id == "set:1" })
        let localShardURL = try await shardStore.shardFileURL(sha256: corruptEntry.sha256)
        try Data("{\"corrupt\":0}".utf8).write(to: localShardURL, options: .atomic)
        await server.publish(rev2, etag: "\"etag-2\"")

        // While rev 1's immutable shard is unreachable (404), upgrade MUST fail closed without calling validateTransition(nil, ...).
        await server.setMissingShardPath(corruptEntry.path)
        let blockedWhenUnrepairable = await channel.refresh(force: true)
        if case .rejected = blockedWhenUnrepairable {
        } else {
            XCTFail("Expected rejection when active release cannot be verified or repaired, got \(blockedWhenUnrepairable)")
        }
        XCTAssertEqual(recorder.observedPreviousRevisions, [nil])
        let activeRevAfterBlock = await channel.activeRevision()
        XCTAssertEqual(activeRevAfterBlock, 1)

        // Restore rev 1's immutable shard on origin, inject an identity violation: repair succeeds, non-nil rev 1 is passed, and rejection holds.
        await server.setMissingShardPath(nil)
        recorder.rejectNext = true
        let rejectedByIdentityCheck = await channel.refresh(force: true)
        if case .rejected = rejectedByIdentityCheck {
        } else {
            XCTFail("Expected transition identity rejection, got \(rejectedByIdentityCheck)")
        }
        XCTAssertEqual(recorder.observedPreviousRevisions, [nil, 1])
        let activeRevAfterIdentityReject = await channel.activeRevision()
        XCTAssertEqual(activeRevAfterIdentityReject, 1)

        // Clear the transition failure -> rev 2 now validates against repaired rev 1 and activates.
        recorder.rejectNext = false
        let upgraded = await channel.refresh(force: true)
        XCTAssertEqual(upgraded, .activated(revision: 2, previousRevision: 1))
        XCTAssertEqual(recorder.observedPreviousRevisions, [nil, 1, 1])
        let activeRevAfterSuccess = await channel.activeRevision()
        XCTAssertEqual(activeRevAfterSuccess, 2)
    }

    func testPendingActivationReconcilesLocallyDuringHTTP5xxAnd429Outages() async throws {
        let (priv, pub) = try ReleaseChannelFixture.keys()
        let meta = ("meta", CatalogShardKind.metadata, nil as String?, Data("{\"meta\":1}".utf8))
        let set1 = ("set:1", CatalogShardKind.set, "1" as String?, Data("{\"set\":1}".utf8))
        let rev1 = try ReleaseChannelFixture.buildRelease(
            revision: 1,
            shards: [meta, set1],
            privateKey: priv,
            checkpointBaseSHA256: bundledAnchor
        )

        func makeChannel(server: ChannelServer, cfg: URLSessionConfiguration, gate: AckGate, suffix: String) -> CatalogReleaseChannel {
            CatalogReleaseChannel(
                game: "yugioh",
                rootURL: root.appendingPathComponent("outage-channel-\(suffix)"),
                endpoint: ReleaseChannelFixture.endpoint,
                keys: ["yugioh-production-k1": pub],
                rolloutMode: .remoteAuthority,
                bundledAnchorSHA256: bundledAnchor,
                cooldown: 600,
                configuration: cfg,
                shardStore: CatalogShardStore(
                    rootURL: root.appendingPathComponent("outage-shards-\(suffix)"),
                    safetyMarginBytes: 1_024,
                    freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
                ),
                now: { self.baseNow },
                onActivate: { release in gate.record(release.pointer.payload.revision) }
            )
        }

        // Case 1: HTTP 503 outage reconciles pending activation locally without advancing ETag.
        let server503 = ChannelServer()
        await server503.publish(rev1, etag: "\"etag-outage\"")
        let cfg503 = makeConfiguration(server: server503)
        let gate503 = AckGate()
        let channel503 = makeChannel(server: server503, cfg: cfg503, gate: gate503, suffix: "503")
        let initial503 = await channel503.refresh()
        XCTAssertEqual(initial503, .pendingActivation(revision: 1))
        gate503.allowAck = true
        await server503.setPointerStatusOverride(503)
        let reconciled503 = await channel503.refresh()
        XCTAssertEqual(reconciled503, .activated(revision: 1, previousRevision: nil))
        let ack503 = await channel503.persistedActivationAck()
        XCTAssertEqual(ack503?.revision, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("outage-channel-503/pointer-etag.json").path))

        // Case 2: HTTP 429 rate-limit outage reconciles pending activation locally.
        let server429 = ChannelServer()
        await server429.publish(rev1, etag: "\"etag-outage\"")
        let cfg429 = makeConfiguration(server: server429)
        let gate429 = AckGate()
        let channel429 = makeChannel(server: server429, cfg: cfg429, gate: gate429, suffix: "429")
        let initial429 = await channel429.refresh()
        XCTAssertEqual(initial429, .pendingActivation(revision: 1))
        gate429.allowAck = true
        await server429.setPointerStatusOverride(429)
        let reconciled429 = await channel429.refresh()
        XCTAssertEqual(reconciled429, .activated(revision: 1, previousRevision: nil))
        let ack429 = await channel429.persistedActivationAck()
        XCTAssertEqual(ack429?.revision, 1)

        // Case 3: Non-outage HTTP 404 still rejects rather than masking permanent configuration/path errors.
        let server404 = ChannelServer()
        await server404.publish(rev1, etag: "\"etag-outage\"")
        let cfg404 = makeConfiguration(server: server404)
        let gate404 = AckGate()
        let channel404 = makeChannel(server: server404, cfg: cfg404, gate: gate404, suffix: "404")
        let initial404 = await channel404.refresh()
        XCTAssertEqual(initial404, .pendingActivation(revision: 1))
        gate404.allowAck = true
        await server404.setPointerStatusOverride(404)
        let rejected404 = await channel404.refresh()
        XCTAssertEqual(rejected404, .rejected("pointer HTTP 404"))
        let pendingStillTrue = await channel404.hasPendingActivation()
        XCTAssertTrue(pendingStillTrue)
    }

    func testInterruptedNewerRevisionPreservesLastAcknowledgedPreviousRevisionAcrossRestartsAndRepeatedFailures() async throws {
        let (priv, pub) = try ReleaseChannelFixture.keys()
        let meta = ("meta", CatalogShardKind.metadata, nil as String?, Data("{\"meta\":1}".utf8))
        let set1 = ("set:1", CatalogShardKind.set, "1" as String?, Data("{\"set\":1}".utf8))
        let set2 = ("set:2", CatalogShardKind.set, "2" as String?, Data("{\"set\":2}".utf8))
        let set3 = ("set:3", CatalogShardKind.set, "3" as String?, Data("{\"set\":3}".utf8))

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
        let rev3 = try ReleaseChannelFixture.buildRelease(
            revision: 3,
            shards: [meta, set3],
            privateKey: priv,
            parentRevision: 2,
            parentManifestSHA256: rev2.pointer.manifestSHA256
        )

        let server = ChannelServer()
        let cfg = makeConfiguration(server: server)
        let channelRoot = root.appendingPathComponent("ack-fallback-channel")
        let shardRoot = root.appendingPathComponent("ack-fallback-shards")

        let gate1 = AckGate()
        gate1.allowAck = true
        let channel1 = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: channelRoot,
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }),
            now: { self.baseNow },
            onActivate: { gate1.record($0.pointer.payload.revision) }
        )

        await server.publish(rev1, etag: "\"r1\"")
        let act1 = await channel1.refresh(force: true)
        XCTAssertEqual(act1, .activated(revision: 1, previousRevision: nil))

        // Rev 2 fails ack -> rev 1 ack stays intact in activation-ack.json and slots/previous.json.
        gate1.allowAck = false
        await server.publish(rev2, etag: "\"r2\"")
        let act2 = await channel1.refresh(force: true)
        XCTAssertEqual(act2, .pendingActivation(revision: 2))
        let ackAfterRev2 = await channel1.persistedActivationAck()
        XCTAssertEqual(ackAfterRev2?.revision, 1)

        // Simulate the ack format from versions that only recorded pointer identity.
        let ackURL = channelRoot.appendingPathComponent("activation-ack.json")
        var legacyAck = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: ackURL)) as? [String: Any])
        legacyAck.removeValue(forKey: "signedPointer")
        try JSONSerialization.data(withJSONObject: legacyAck).write(to: ackURL, options: .atomic)

        // Rev 3's signed parent is rev 2. Rev 1 must survive outside both ancestry slots.
        await server.publish(rev3, etag: "\"r3\"")
        let act3 = await channel1.refresh(force: true)
        XCTAssertEqual(act3, .pendingActivation(revision: 3))
        await channel1.shardStore.collectGarbage()
        let rev1SetDigest = try XCTUnwrap(rev1.manifest.shards.first { $0.id == "set:1" }?.sha256)
        let rev1SetURL = try await channel1.shardStore.shardFileURL(sha256: rev1SetDigest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rev1SetURL.path))
        let fallbackBeforeRestart = await channel1.lastAcknowledgedRelease()
        XCTAssertEqual(fallbackBeforeRestart?.pointer.payload.revision, 1)
        let ackAfterRev3 = await channel1.persistedActivationAck()
        XCTAssertEqual(ackAfterRev3?.revision, 1)

        // Restart offline -> lastAcknowledgedRelease serves rev 1, and reconcile activates rev 3 (previousRevision: 1).
        await server.setPointerStatusOverride(503)
        let gate2 = AckGate()
        gate2.allowAck = true
        let restarted = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: channelRoot,
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }),
            now: { self.baseNow },
            onActivate: { gate2.record($0.pointer.payload.revision) }
        )
        let lastAcked = await restarted.lastAcknowledgedRelease()
        XCTAssertEqual(lastAcked?.pointer.payload.revision, 1)
        let pending = await restarted.hasPendingActivation()
        XCTAssertTrue(pending)
        let reconciled = await restarted.reconcilePendingActivation()
        XCTAssertEqual(reconciled, .activated(revision: 3, previousRevision: 1))
        let finalAck = await restarted.persistedActivationAck()
        XCTAssertEqual(finalAck?.revision, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rev1SetURL.path))

        // Second offline restart recovers rev 3 cleanly with no pending activation.
        let restartedAgain = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: channelRoot,
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }),
            now: { self.baseNow }
        )
        let activeAfterSecondRestart = await restartedAgain.activeRelease()
        XCTAssertEqual(activeAfterSecondRestart?.pointer.payload.revision, 3)
        let ackedAfterSecondRestart = await restartedAgain.lastAcknowledgedRelease()
        XCTAssertEqual(ackedAfterSecondRestart?.pointer.payload.revision, 3)
        let pendingAfterSecondRestart = await restartedAgain.hasPendingActivation()
        XCTAssertFalse(pendingAfterSecondRestart)
    }

    func testWithActiveReleaseReaderPinProtectsShardsAcrossSubsequentActivationsAndGC() async throws {
        let (priv, pub) = try ReleaseChannelFixture.keys()
        let meta = ("meta", CatalogShardKind.metadata, nil as String?, Data("{\"meta\":1}".utf8))
        let set1Body = Data("{\"set\":1}".utf8)
        let set1 = ("set:1", CatalogShardKind.set, "1" as String?, set1Body)
        let set2 = ("set:2", CatalogShardKind.set, "2" as String?, Data("{\"set\":2}".utf8))
        let set3 = ("set:3", CatalogShardKind.set, "3" as String?, Data("{\"set\":3}".utf8))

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
            ancestors: ["1": rev1.pointer.manifestSHA256]
        )
        let rev3 = try ReleaseChannelFixture.buildRelease(
            revision: 3,
            shards: [meta, set3],
            privateKey: priv,
            parentRevision: 2,
            parentManifestSHA256: rev2.pointer.manifestSHA256,
            ancestors: ["1": rev1.pointer.manifestSHA256, "2": rev2.pointer.manifestSHA256]
        )

        let server = ChannelServer()
        let cfg = makeConfiguration(server: server)
        let shardStore = CatalogShardStore(
            rootURL: root.appendingPathComponent("pin-shards"),
            safetyMarginBytes: 1_024,
            freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
        )
        let channel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: root.appendingPathComponent("pin-channel"),
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            cooldown: 0,
            configuration: cfg,
            shardStore: shardStore,
            now: { self.baseNow }
        )

        await server.publish(rev1, etag: "\"r1\"")
        let act1 = await channel.refresh(force: true)
        XCTAssertEqual(act1, .activated(revision: 1, previousRevision: nil))

        let rev1SetDigest = try XCTUnwrap(rev1.manifest.shards.first { $0.id == "set:1" }?.sha256)
        let rev1SetURL = try await shardStore.shardFileURL(sha256: rev1SetDigest)

        actor CoordinatorGate {
            private var enteredContinuation: CheckedContinuation<Void, Never>?
            private var releaseContinuation: CheckedContinuation<Void, Never>?
            private var entered = false
            private var released = false

            func markEnteredAndWaitForRelease() async {
                entered = true
                enteredContinuation?.resume()
                enteredContinuation = nil
                if !released {
                    await withCheckedContinuation { releaseContinuation = $0 }
                }
            }

            func waitUntilEntered() async {
                if !entered {
                    await withCheckedContinuation { enteredContinuation = $0 }
                }
            }

            func releaseReader() {
                released = true
                releaseContinuation?.resume()
                releaseContinuation = nil
            }
        }

        let gate = CoordinatorGate()
        let readerTask = Task {
            try await channel.withActiveRelease { release -> Data in
                XCTAssertEqual(release.pointer.payload.revision, 1)
                await gate.markEnteredAndWaitForRelease()
                let url = try XCTUnwrap(release.shardURLsByID["set:1"])
                return try Data(contentsOf: url)
            }
        }

        await gate.waitUntilEntered()
        // Advance rev 2 and rev 3 (both call collectGarbage), evicting rev 1 from current/previous slots.
        await server.publish(rev2, etag: "\"r2\"")
        let act2 = await channel.refresh(force: true)
        XCTAssertEqual(act2, .activated(revision: 2, previousRevision: 1))
        await server.publish(rev3, etag: "\"r3\"")
        let act3 = await channel.refresh(force: true)
        XCTAssertEqual(act3, .activated(revision: 3, previousRevision: 2))

        // While reader holds pin, rev 1's unique shard is STILL present on disk!
        XCTAssertTrue(FileManager.default.fileExists(atPath: rev1SetURL.path))
        await gate.releaseReader()
        let readBytes = try await readerTask.value
        XCTAssertEqual(readBytes, set1Body)

        // Once reader pin is released, GC reclaims rev 1's unpinned shard.
        let gc = await shardStore.collectGarbage()
        XCTAssertEqual(gc.removedShardCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rev1SetURL.path))
    }

    func testNewerBundledCapturedAtSupersedesOlderPersistedSlotAndRejectsOlderRemote() async throws {
        let (priv, pub) = try ReleaseChannelFixture.keys()
        let meta = ("meta", CatalogShardKind.metadata, nil as String?, Data("{\"meta\":1}".utf8))
        let set1 = ("set:1", CatalogShardKind.set, "1" as String?, Data("{\"set\":1}".utf8))
        let set2 = ("set:2", CatalogShardKind.set, "2" as String?, Data("{\"set\":2}".utf8))

        let rev1 = try ReleaseChannelFixture.buildRelease(
            revision: 1,
            shards: [meta, set1],
            privateKey: priv,
            checkpointBaseSHA256: bundledAnchor,
            timestamp: "2026-10-15T00:00:00Z"
        )
        let rev2 = try ReleaseChannelFixture.buildRelease(
            revision: 2,
            shards: [meta, set2],
            privateKey: priv,
            checkpointBaseSHA256: bundledAnchor,
            timestamp: "2026-11-10T00:00:00Z"
        )

        let server = ChannelServer()
        await server.publish(rev1, etag: "\"r1\"")
        let cfg = makeConfiguration(server: server)
        let channelRoot = root.appendingPathComponent("seed-supersede-ch")
        let shardRoot = root.appendingPathComponent("seed-supersede-shards")
        let oldBundledDate = ISO8601DateFormatter().date(from: "2026-10-01T00:00:00Z")!
        let newBundledDate = ISO8601DateFormatter().date(from: "2026-11-01T00:00:00Z")!
        let novNow = ISO8601DateFormatter().date(from: "2026-11-11T00:00:00Z")!

        let oldAppChannel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: channelRoot,
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            bundledCapturedAt: oldBundledDate,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }),
            now: { novNow }
        )
        let act1 = await oldAppChannel.refresh(force: true)
        XCTAssertEqual(act1, .activated(revision: 1, previousRevision: nil))

        // App upgrades to newer bundled seed (2026-11-01) -> persisted rev 1 (2026-10-15) is superseded.
        let upgradedChannel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: channelRoot,
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            bundledCapturedAt: newBundledDate,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }),
            now: { novNow }
        )
        let activeAfterUpgrade = await upgradedChannel.activeRelease()
        XCTAssertNil(activeAfterUpgrade)
        let pendingAfterUpgrade = await upgradedChannel.hasPendingActivation()
        XCTAssertFalse(pendingAfterUpgrade)

        // Older remote rev 1 is rejected; newer remote rev 2 is accepted.
        let rejectedOlder = await upgradedChannel.refresh(force: true)
        if case .rejected = rejectedOlder {} else { XCTFail("Expected older remote release rejection, got \(rejectedOlder)") }
        await server.publish(rev2, etag: "\"r2\"")
        let act2 = await upgradedChannel.refresh(force: true)
        XCTAssertEqual(act2, .activated(revision: 2, previousRevision: nil))
    }

    func testDirectParentRev3OverPendingRev2RecoversAcknowledgedRev3AfterOfflineRestart() async throws {
        let (priv, pub) = try ReleaseChannelFixture.keys()
        let meta = ("meta", CatalogShardKind.metadata, nil as String?, Data("{\"meta\":1}".utf8))
        let set1 = ("set:1", CatalogShardKind.set, "1" as String?, Data("{\"set\":1}".utf8))
        let set2 = ("set:2", CatalogShardKind.set, "2" as String?, Data("{\"set\":2}".utf8))
        let set3 = ("set:3", CatalogShardKind.set, "3" as String?, Data("{\"set\":3}".utf8))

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
            parentManifestSHA256: rev1.pointer.manifestSHA256
        )
        // Rev 3 links ONLY to rev 2 (no rev 1 in ancestors, no checkpointBaseSHA256).
        let rev3 = try ReleaseChannelFixture.buildRelease(
            revision: 3,
            shards: [meta, set3],
            privateKey: priv,
            parentRevision: 2,
            parentManifestSHA256: rev2.pointer.manifestSHA256
        )

        let server = ChannelServer()
        let cfg = makeConfiguration(server: server)
        let channelRoot = root.appendingPathComponent("direct-parent-ch")
        let shardRoot = root.appendingPathComponent("direct-parent-shards")

        let gate1 = AckGate()
        gate1.allowAck = true
        let channel1 = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: channelRoot,
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }),
            now: { self.baseNow },
            onActivate: { gate1.record($0.pointer.payload.revision) }
        )

        await server.publish(rev1, etag: "\"r1\"")
        let act1 = await channel1.refresh(force: true)
        XCTAssertEqual(act1, .activated(revision: 1, previousRevision: nil))

        // Rev 2 fails ack -> slots/current = rev 2 (unacked), slots/previous = rev 1 (acked).
        gate1.allowAck = false
        await server.publish(rev2, etag: "\"r2\"")
        let act2 = await channel1.refresh(force: true)
        XCTAssertEqual(act2, .pendingActivation(revision: 2))

        // Rev 3 links only to rev 2 and succeeds -> slots/previous must rotate to rev 2 so rev 3 recovers cleanly!
        gate1.allowAck = true
        await server.publish(rev3, etag: "\"r3\"")
        let act3 = await channel1.refresh(force: true)
        XCTAssertEqual(act3, .activated(revision: 3, previousRevision: 2))
        let ack3 = await channel1.persistedActivationAck()
        XCTAssertEqual(ack3?.revision, 3)

        // Offline restart must recover rev 3 (both activeRelease and lastAcknowledgedRelease) with no pending ack.
        await server.setPointerStatusOverride(503)
        let restarted = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: channelRoot,
            endpoint: ReleaseChannelFixture.endpoint,
            keys: ["yugioh-production-k1": pub],
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledAnchor,
            cooldown: 0,
            configuration: cfg,
            shardStore: CatalogShardStore(rootURL: shardRoot, safetyMarginBytes: 1_024, freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }),
            now: { self.baseNow }
        )
        let activeOnRestart = await restarted.activeRelease()
        XCTAssertEqual(activeOnRestart?.pointer.payload.revision, 3)
        let ackedOnRestart = await restarted.lastAcknowledgedRelease()
        XCTAssertEqual(ackedOnRestart?.pointer.payload.revision, 3)
        let pendingOnRestart = await restarted.hasPendingActivation()
        XCTAssertFalse(pendingOnRestart)
    }
}

private actor GameCatalogActivationSourceRegistryStub: GameCatalogActivationSource {
    nonisolated let game: CardGame
    init(game: CardGame) { self.game = game }
    func currentSnapshot() async -> GameCatalogSnapshot? { nil }
    func activationSnapshots() async -> AsyncStream<GameCatalogSnapshot> { AsyncStream { $0.finish() } }
    func refreshAtLaunch() async {}
}
