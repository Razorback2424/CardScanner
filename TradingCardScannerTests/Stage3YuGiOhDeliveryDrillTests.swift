import CryptoKit
import Foundation
import SwiftData
import XCTest
@testable import TradingCardScanner

private final class DrillURLProtocol: URLProtocol {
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

private actor DrillServer {
    struct Release {
        let revision: Int
        let pointerBytes: Data
        let manifestBytes: Data
        let pointer: CatalogPointerPayload
        let manifest: CatalogManifestPayload
        let shardsByPath: [String: Data]
    }

    var current: Release?
    var etag: String?
    var corruptPointer = false
    var corruptManifest = false
    var corruptShardPath: String?
    var requests: [URLRequest] = []
    var suspendSecondShardPath: String?
    var suspendCallback: (@Sendable () -> Void)?

    func publish(_ release: Release, etag: String) {
        current = release
        self.etag = etag
    }

    func setCorrupt(pointer: Bool = false, manifest: Bool = false, shardPath: String? = nil) {
        corruptPointer = pointer
        corruptManifest = manifest
        corruptShardPath = shardPath
    }

    func requestCount(pathSuffix: String) -> Int {
        requests.filter { $0.url?.path.hasSuffix(pathSuffix) == true }.count
    }

    func handle(_ request: URLRequest) -> (Int, [String: String], [Data]) {
        requests.append(request)
        guard let url = request.url, let release = current else { return (404, [:], []) }
        if url.path == "/yugioh/v2/current.json" {
            if corruptPointer { return (200, [:], [Data("{\"tampered\":1}".utf8)]) }
            if let etag, request.value(forHTTPHeaderField: "If-None-Match") == etag {
                return (304, ["ETag": etag], [])
            }
            return (200, etag.map { ["ETag": $0] } ?? [:], [release.pointerBytes])
        }
        let path = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        if path == release.pointer.manifestPath {
            if corruptManifest { return (200, [:], [Data("{\"tampered\":2}".utf8)]) }
            return (200, [:], [release.manifestBytes])
        }
        if let bytes = release.shardsByPath[path] {
            if corruptShardPath == path {
                return (200, [:], [Data("{\"tampered\":3}".utf8)])
            }
            return (200, [:], [bytes])
        }
        return (404, [:], [])
    }
}

private enum DrillFixture {
    static let endpoint = URL(string: "https://catalog.invalid/yugioh/v2/current.json")!
    static let keyID = "yugioh-production-k1"

    static func keys() throws -> (priv: Curve25519.Signing.PrivateKey, pub: Curve25519.Signing.PublicKey) {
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

    static func buildYuGiOhV2(
        baseObject: [String: Any],
        revision: Int,
        privateKey: Curve25519.Signing.PrivateKey,
        legacyV1AnchorSHA256: String? = nil,
        parentRevision: Int? = nil,
        parentManifestSHA256: String? = nil,
        checkpointBaseSHA256: String? = nil,
        ancestors: [String: String]? = nil
    ) throws -> DrillServer.Release {
        let generation = try XCTUnwrap(baseObject["generation"] as? String)
        let capturedAt = try XCTUnwrap(baseObject["capturedAt"] as? String)
        let policyVersion = (baseObject["policyVersion"] as? String) ?? "yugioh-provider-membership-v1-2026-10-21"
        let sets = try XCTUnwrap(baseObject["sets"] as? [[String: Any]])
        let cards = try XCTUnwrap(baseObject["cards"] as? [[String: Any]])
        let printings = try XCTUnwrap(baseObject["printings"] as? [[String: Any]])
        let incompleteCodes = try XCTUnwrap(baseObject["incompleteCodes"] as? [String])
        let autoEligibleCodes = try XCTUnwrap(baseObject["autoEligibleCodes"] as? [String])

        let cardUUIDs = try cards.map { try XCTUnwrap($0["id"] as? String).lowercased() }
        var printingsByG: [Int: [[String: Any]]] = [:]
        for row in printings {
            var copy = row
            let k = try XCTUnwrap(copy.removeValue(forKey: "k") as? Int)
            copy["cid"] = cardUUIDs[k]
            let g = try XCTUnwrap(copy["g"] as? Int)
            printingsByG[g, default: []].append(copy)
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

        var entries: [CatalogShardEntry] = []
        var shardsByPath: [String: Data] = [:]

        func appendShard(id: String, kind: CatalogShardKind, partition: String?, obj: [String: Any]) throws {
            let bytes = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
            let sha = CatalogChannelWire.sha256Hex(bytes)
            let path = "yugioh/v2/shards/\(sha).json"
            entries.append(CatalogShardEntry(
                id: id,
                kind: kind,
                path: path,
                sha256: sha,
                bytes: bytes.count,
                partitionKey: partition
            ))
            shardsByPath[path] = bytes
        }

        try appendShard(id: "meta", kind: .metadata, partition: nil, obj: metaDoc)
        try appendShard(id: "cards", kind: .cards, partition: nil, obj: cardsDoc)
        for gid in printingsByG.keys.sorted() {
            let doc: [String: Any] = [
                "schemaVersion": 2,
                "g": gid,
                "printings": printingsByG[gid] ?? [],
            ]
            try appendShard(id: "set:\(gid)", kind: .set, partition: String(gid), obj: doc)
        }
        entries.sort { ($0.kind.sortOrder, $0.id) < ($1.kind.sortOrder, $1.id) }

        let manifestPayload = CatalogManifestPayload(
            schemaVersion: 2,
            game: "yugioh",
            revision: revision,
            status: CatalogChannelPublicationState.approved.rawValue,
            generation: generation,
            policyVersion: policyVersion,
            capturedAt: capturedAt,
            totalShardBytes: entries.reduce(0) { $0 + $1.bytes },
            summary: [
                "setCount": .int(sets.count),
                "cardCount": .int(cards.count),
                "printingCount": .int(printings.count),
                "referencePrintingCount": .int(0),
            ],
            shards: entries,
            reviewID: "drill-\(revision)",
            parentRevision: parentRevision,
            parentManifestSHA256: parentManifestSHA256,
            checkpointBaseSHA256: checkpointBaseSHA256,
            legacyV1AnchorSHA256: legacyV1AnchorSHA256,
            ancestors: ancestors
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
            status: CatalogChannelPublicationState.approved.rawValue,
            generation: generation,
            policyVersion: policyVersion,
            publishedAt: capturedAt,
            manifestPath: manifestPath,
            manifestSHA256: manifestSHA,
            manifestBytes: manifestBytes.count,
            parentRevision: parentRevision,
            parentManifestSHA256: parentManifestSHA256,
            reviewID: "drill-\(revision)"
        )
        let pointerBytes = try CatalogChannelWire.signEnvelope(
            payload: try CatalogChannelWire.canonicalJSONData(pointerPayload),
            keyID: keyID,
            privateKey: privateKey
        )
        return DrillServer.Release(
            revision: revision,
            pointerBytes: pointerBytes,
            manifestBytes: manifestBytes,
            pointer: pointerPayload,
            manifest: manifestPayload,
            shardsByPath: shardsByPath
        )
    }

    static func shaHex(_ data: Data) -> String {
        CatalogChannelWire.sha256Hex(data)
    }
}

final class Stage3YuGiOhDeliveryDrillTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Stage3Drills-\(UUID())")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        DrillURLProtocol.handler = nil
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeSessionConfig(server: DrillServer) -> URLSessionConfiguration {
        DrillURLProtocol.handler = { request in
            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var reply: (Int, [String: String], [Data]) = (500, [:], [])
            Task {
                reply = await server.handle(request)
                sem.signal()
            }
            sem.wait()
            return reply
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [DrillURLProtocol.self]
        return cfg
    }

    func testStagingOriginRequiresLocalConfiguration() throws {
        let staging = "https://catalog-staging.scan-stash.com"
        XCTAssertEqual(try YuGiOhCatalogV2Bootstrap.originBase(staging, allowsStaging: true).absoluteString, staging)
        XCTAssertThrowsError(try YuGiOhCatalogV2Bootstrap.originBase(staging, allowsStaging: false))
        XCTAssertThrowsError(try YuGiOhCatalogV2Bootstrap.originBase(staging + "/surprise", allowsStaging: true))
        XCTAssertEqual(try YuGiOhCatalogV2Bootstrap.originBase("https://catalog.scan-stash.com", allowsStaging: false).host,
                       "catalog.scan-stash.com")
    }

    @MainActor
    private func bindAuthority(
        coordinator: YuGiOhCatalogV2Coordinator,
        bundled: YuGiOhCatalog,
        existingContainer: ModelContainer? = nil
    ) async throws -> (ModelContainer, CardGameRuntimeContainer) {
        let container = try existingContainer ?? ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(schema: CollectionStorageModelSchema.full, isStoredInMemoryOnly: true)]
        )
        let runtime = YuGiOhGameRuntime(
            catalog: bundled,
            activationSourceOverride: coordinator,
            catalogProvider: { await coordinator.catalog() }
        ).runtime
        let runtimes = try CardGameRuntimeContainer(runtimes: [runtime])
        let deadline = ContinuousClock.now + .seconds(15)
        var bound = try await runtimes.bound(to: container)
        // The hosted test app can still own the process-wide write serializer
        // during startup. Wait for the fixture authority before testing delivery.
        while bound.runtime(for: .yuGiOh) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            bound = try await runtimes.bound(to: container)
        }
        _ = try XCTUnwrap(bound.runtime(for: .yuGiOh))
        return (container, bound)
    }

    @MainActor
    func testExistingCollectionSurvivesAuthorityCutoverAndOfflineRelaunch() async throws {
        var legacyObject = YuGiOhFixture.providerSupportedObject()
        legacyObject["capturedAt"] = "2026-10-20T21:00:00Z"
        let legacyBytes = try JSONSerialization.data(withJSONObject: legacyObject, options: [.sortedKeys])
        let legacyCatalog = try YuGiOhCatalog(data: legacyBytes)
        let printingID = try XCTUnwrap(legacyCatalog.printingByID.keys.first)
        let oldPrinting = try YuGiOhCatalogAdapter(catalog: legacyCatalog).resolutionForExistingHolding(printingID).card
        let physical = try XCTUnwrap(legacyCatalog.printingByID[printingID])
        let finish = PhysicalVariant.yugiohFirstEdition
        let oldKey = oldPrinting.collectionKey(variant: finish)
        let oldPriceHandle = try XCTUnwrap(oldPrinting.marketProductIDsByVariant[finish.id])
        let storeURL = root.appendingPathComponent("collection.store")
        let schema = CollectionStorageModelSchema.full
        func openCollection() throws -> ModelContainer {
            try ModelContainer(for: schema, configurations: [
                ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
            ])
        }
        do {
            let legacyStore = try openCollection()
            legacyStore.mainContext.insert(CollectedCard(
                collectionKey: oldKey, game: .yuGiOh, providerID: oldPrinting.providerID,
                name: oldPrinting.name, setName: oldPrinting.setName, setCode: oldPrinting.setCode,
                cardNumber: oldPrinting.cardNumber, rarity: oldPrinting.rarity,
                imageURL: oldPrinting.storedImageURL, thumbnailURL: oldPrinting.thumbnailImageURL?.absoluteString,
                variant: finish, variantResolution: .imported, quantity: 3
            ))
            let managedPrice = PriceRecord(
                key: PriceRecord.key(game: .yuGiOh, printingID: oldPrinting.providerID, variantID: finish.id),
                game: .yuGiOh, printingID: oldPrinting.providerID, variantID: finish.id
            )
            XCTAssertTrue(managedPrice.apply(NormalizedPrice(
                unitMarketPriceUSD: 5, currencyCode: "USD", source: .tcgCSV,
                sourceVariantID: "tcgplayer:\(oldPriceHandle):1st Edition",
                sourceUpdatedAt: legacyCatalog.capturedAt, fetchedAt: legacyCatalog.capturedAt,
                catalogIdentity: YuGiOhPriceAdapter.mappingIdentity(physical, .first)
            )))
            legacyStore.mainContext.insert(managedPrice)
            try legacyStore.mainContext.save()
        }

        let anchor = DrillFixture.shaHex(legacyBytes)
        let (priv, pub) = try DrillFixture.keys()
        var nextObject = legacyObject
        nextObject["generation"] = "yugioh-en-cutover"
        nextObject["capturedAt"] = "2026-10-21T21:00:00Z"
        let release = try DrillFixture.buildYuGiOhV2(
            baseObject: nextObject, revision: 1, privateKey: priv, legacyV1AnchorSHA256: anchor
        )
        let server = DrillServer()
        let configuration = makeSessionConfig(server: server)
        let channel = root.appendingPathComponent("cutover")
        func coordinator(_ configuration: URLSessionConfiguration) -> YuGiOhCatalogV2Coordinator {
            YuGiOhCatalogV2Coordinator(rootURL: channel, endpoint: DrillFixture.endpoint,
                keys: [DrillFixture.keyID: pub], rolloutMode: .remoteAuthority, bundledFallback: legacyCatalog,
                legacyV1AnchorSHA256: anchor, configuration: configuration)
        }
        await server.publish(release, etag: "\"cutover\"")
        do {
            let source = coordinator(configuration)
            let collection = try openCollection()
            let bound = try await bindAuthority(coordinator: source, bundled: legacyCatalog, existingContainer: collection)
            defer { _ = bound }
            var result = await source.refresh(force: true)
            let deadline = ContinuousClock.now + .seconds(15)
            while result == .pendingActivation(revision: 1), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                result = await source.reconcilePendingActivation()
            }
            XCTAssertEqual(result, .activated(revision: 1, previousRevision: nil))
            let active = await source.catalog()
            let resolved = try YuGiOhCatalogAdapter(catalog: active).resolutionForExistingHolding(printingID).card
            XCTAssertEqual(resolved.collectionKey(variant: finish), oldKey)
            XCTAssertEqual(resolved.marketProductIDsByVariant[finish.id], oldPriceHandle)
        }

        DrillURLProtocol.handler = { _ in (503, [:], []) }
        let reopened = coordinator(configuration)
        let collection = try openCollection()
        let bound = try await bindAuthority(coordinator: reopened, bundled: legacyCatalog, existingContainer: collection)
        defer { _ = bound }
        let current = await reopened.catalog()
        XCTAssertEqual(current.generation, "yugioh-en-cutover")
        XCTAssertEqual(current.publicationRevision, 1)
        let rows = try collection.mainContext.fetch(FetchDescriptor<CollectedCard>())
        XCTAssertEqual(rows.count, 1)
        let original = try XCTUnwrap(rows.first)
        XCTAssertEqual(original.collectionKey, oldKey)
        XCTAssertEqual(original.providerID, oldPrinting.providerID)
        XCTAssertEqual(original.variantID, finish.id)
        XCTAssertEqual(original.quantity, 3)
        let quote = try XCTUnwrap(collection.mainContext.fetch(FetchDescriptor<PriceRecord>()).first)
        XCTAssertEqual(quote.unitMarketPriceUSD, 5)
        XCTAssertNil(quote.invalidatedAt)
    }

    func testDrill1And2FreshOfflineInstallAndSkippedRevisionCheckpointUpgrade() async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1Anchor = DrillFixture.shaHex(v1Bytes)

        let (priv, pub) = try DrillFixture.keys()
        let failingConfig = URLSessionConfiguration.ephemeral
        failingConfig.protocolClasses = [DrillURLProtocol.self]
        DrillURLProtocol.handler = { _ in (503, [:], []) }

        // Drill 1: Fresh offline install keeps bundled fallback functional with 0 network.
        let offlineCoord = YuGiOhCatalogV2Coordinator(
            rootURL: root.appendingPathComponent("drill1-channel"),
            endpoint: DrillFixture.endpoint,
            keys: [DrillFixture.keyID: pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1Anchor,
            configuration: failingConfig
        )
        let failedOfflineRefresh = await offlineCoord.refresh(force: true)
        if case .rejected = failedOfflineRefresh {} else { XCTFail("Expected offline rejection, got \(failedOfflineRefresh)") }
        let offlineCatalog = await offlineCoord.catalog()
        XCTAssertEqual(offlineCatalog.generation, v1Catalog.generation)
        XCTAssertNil(offlineCatalog.publicationRevision)

        // Drill 2: Skipped revision catch-up from bundled anchor -> rev 1 -> rev 4 via checkpoint + ancestors.
        var r1Obj = v1Obj
        r1Obj["generation"] = "yugioh-en-drill-r1"
        r1Obj["capturedAt"] = "2026-10-21T21:00:00Z"
        let rel1 = try DrillFixture.buildYuGiOhV2(baseObject: r1Obj, revision: 1, privateKey: priv, legacyV1AnchorSHA256: v1Anchor)
        let rel1SHA = DrillFixture.shaHex(rel1.manifestBytes)

        var r4Obj = v1Obj
        r4Obj["generation"] = "yugioh-en-drill-r4"
        r4Obj["capturedAt"] = "2026-10-24T21:00:00Z"
        var sets = try XCTUnwrap(r4Obj["sets"] as? [[String: Any]])
        var extraSet = sets[0]
        extraSet["g"] = 777004
        extraSet["a"] = "DRL4"
        extraSet["n"] = "Drill Set 4"
        sets.append(extraSet)
        r4Obj["sets"] = sets
        var printings = try XCTUnwrap(r4Obj["printings"] as? [[String: Any]])
        var extraRow = printings[0]
        extraRow["id"] = UUID().uuidString.lowercased()
        extraRow["c"] = "DRL4-EN001"
        extraRow["g"] = 777004
        extraRow["p"] = 7770041
        printings.append(extraRow)
        r4Obj["printings"] = printings
        let rel4 = try DrillFixture.buildYuGiOhV2(
            baseObject: r4Obj,
            revision: 4,
            privateKey: priv,
            parentRevision: 3,
            parentManifestSHA256: String(repeating: "a", count: 64),
            checkpointBaseSHA256: rel1SHA,
            ancestors: ["1": rel1SHA, "3": String(repeating: "a", count: 64)]
        )

        let server = DrillServer()
        let cfg = makeSessionConfig(server: server)
        let upgradeCoord = YuGiOhCatalogV2Coordinator(
            rootURL: root.appendingPathComponent("drill2-channel"),
            endpoint: DrillFixture.endpoint,
            keys: [DrillFixture.keyID: pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1Anchor,
            configuration: cfg,
            shardStore: CatalogShardStore(
                rootURL: root.appendingPathComponent("drill2-shards"),
                safetyMarginBytes: 1_024,
                freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
            )
        )

        await server.publish(rel1, etag: "\"r1\"")
        let upgradeAuthority = try await bindAuthority(coordinator: upgradeCoord, bundled: v1Catalog)
        defer { _ = upgradeAuthority }
        var rev1Result = await upgradeCoord.refresh(force: true)
        let activationDeadline = ContinuousClock.now + .seconds(15)
        // A staged revision can legitimately wait for the hosted app's writer.
        // Exercise the production acknowledgement retry before advancing.
        while rev1Result == .pendingActivation(revision: 1), ContinuousClock.now < activationDeadline {
            try await Task.sleep(for: .milliseconds(100))
            rev1Result = await upgradeCoord.reconcilePendingActivation()
        }
        XCTAssertEqual(rev1Result, .activated(revision: 1, previousRevision: nil))

        // Client jumps straight from rev 1 to rev 4 via checkpoint/ancestors without downloading rev 2 or rev 3!
        await server.publish(rel4, etag: "\"r4\"")
        let rev4Result = await upgradeCoord.refresh(force: true)
        XCTAssertEqual(rev4Result, .activated(revision: 4, previousRevision: 1))
        let postJumpCatalog = await upgradeCoord.catalog()
        XCTAssertEqual(postJumpCatalog.generation, "yugioh-en-drill-r4")
        XCTAssertEqual(postJumpCatalog.publicationRevision, 4)
        XCTAssertNotNil(postJumpCatalog.setsByGroupID[777004])
        XCTAssertNotNil(upgradeAuthority.1.runtime(for: .yuGiOh))
    }

    func testDrill3And4CorruptDownloadsInterruptedReuseAndDiskSpaceFailClosed() async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1Anchor = DrillFixture.shaHex(v1Bytes)
        let (priv, pub) = try DrillFixture.keys()

        var r1Obj = v1Obj
        r1Obj["generation"] = "yugioh-en-drill-r1"
        r1Obj["capturedAt"] = "2026-10-20T22:00:00Z"
        let rel1 = try DrillFixture.buildYuGiOhV2(baseObject: r1Obj, revision: 1, privateKey: priv, legacyV1AnchorSHA256: v1Anchor)
        let rel1SHA = DrillFixture.shaHex(rel1.manifestBytes)

        var r2Obj = v1Obj
        r2Obj["generation"] = "yugioh-en-drill-r2"
        r2Obj["capturedAt"] = "2026-10-21T21:00:00Z"
        var sets = try XCTUnwrap(r2Obj["sets"] as? [[String: Any]])
        var extraSet = sets[0]
        extraSet["g"] = 666002
        extraSet["a"] = "DRL2"
        extraSet["n"] = "Drill Set 2"
        sets.append(extraSet)
        r2Obj["sets"] = sets
        var printings = try XCTUnwrap(r2Obj["printings"] as? [[String: Any]])
        var extraRow = printings[0]
        extraRow["id"] = UUID().uuidString.lowercased()
        extraRow["c"] = "DRL2-EN001"
        extraRow["g"] = 666002
        extraRow["p"] = 6660021
        printings.append(extraRow)
        r2Obj["printings"] = printings
        let rel2 = try DrillFixture.buildYuGiOhV2(
            baseObject: r2Obj,
            revision: 2,
            privateKey: priv,
            parentRevision: 1,
            parentManifestSHA256: rel1SHA
        )

        let server = DrillServer()
        let cfg = makeSessionConfig(server: server)

        // Low disk space fails closed before mutating active state.
        let lowDiskChannel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: root.appendingPathComponent("lowdisk-ch"),
            endpoint: DrillFixture.endpoint,
            keys: [DrillFixture.keyID: pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            legacyV1AnchorSHA256: v1Anchor,
            configuration: cfg,
            shardStore: CatalogShardStore(
                rootURL: root.appendingPathComponent("lowdisk-shards"),
                safetyMarginBytes: 50 * 1_024 * 1_024,
                freeDiskSpaceBytes: { _ in 10 * 1_024 * 1_024 }
            )
        )
        await server.publish(rel1, etag: "\"r1\"")
        if case .rejected = await lowDiskChannel.refresh(force: true) {} else { XCTFail("Expected low disk rejection") }
        let lowDiskRev = await lowDiskChannel.activeRevision()
        XCTAssertNil(lowDiskRev)

        // Normal channel installs rev 1, then rejects corrupted pointer, corrupted manifest, and corrupted shard on rev 2.
        let shardStore = CatalogShardStore(
            rootURL: root.appendingPathComponent("corrupt-shards"),
            safetyMarginBytes: 1_024,
            freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
        )
        let coord = YuGiOhCatalogV2Coordinator(
            rootURL: root.appendingPathComponent("corrupt-ch"),
            endpoint: DrillFixture.endpoint,
            keys: [DrillFixture.keyID: pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1Anchor,
            configuration: cfg,
            shardStore: shardStore
        )
        let corruptAuthority = try await bindAuthority(coordinator: coord, bundled: v1Catalog)
        defer { _ = corruptAuthority }
        let initialAct = await coord.refresh(force: true)
        XCTAssertEqual(initialAct, .activated(revision: 1, previousRevision: nil))

        await server.publish(rel2, etag: "\"r2\"")
        await server.setCorrupt(pointer: true)
        if case .rejected = await coord.refresh(force: true) {} else { XCTFail("Corrupt pointer must reject") }

        await server.setCorrupt(manifest: true)
        if case .rejected = await coord.refresh(force: true) {} else { XCTFail("Corrupt manifest must reject") }

        let newShard = try XCTUnwrap(rel2.manifest.shards.first { $0.id == "set:666002" })
        await server.setCorrupt(shardPath: newShard.path)
        if case .rejected = await coord.refresh(force: true) {} else { XCTFail("Corrupt shard must reject") }
        let currentCat = await coord.catalog()
        XCTAssertEqual(currentCat.publicationRevision, 1)

        // Interrupted download resume: cards shard unchanged between rev1 and rev2 is already intact locally (0 fetches on retry!).
        await server.setCorrupt()
        let priorCardRequests = await server.requestCount(pathSuffix: rel2.manifest.shards.first { $0.id == "cards" }!.path)
        let resumedAct = await coord.refresh(force: true)
        XCTAssertEqual(resumedAct, .activated(revision: 2, previousRevision: 1))
        let postCardRequests = await server.requestCount(pathSuffix: rel2.manifest.shards.first { $0.id == "cards" }!.path)
        XCTAssertEqual(postCardRequests, priorCardRequests, "Shared immutable cards shard must be reused across incremental upgrade")
        XCTAssertNotNil(corruptAuthority.1.runtime(for: .yuGiOh))
    }

    func testDrill5ShadowValidationExercisesRealShardsAndSemanticParityWithoutMutatingActiveState() async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        let sets = try XCTUnwrap(v1Obj["sets"] as? [[String: Any]])
        var secondSet = sets[0]
        secondSet["g"] = 999001
        secondSet["a"] = "SHW1"
        secondSet["n"] = "Shadow Base Set"
        v1Obj["sets"] = sets + [secondSet]
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1Anchor = DrillFixture.shaHex(v1Bytes)
        let (priv, pub) = try DrillFixture.keys()

        // Valid v2 shadow release.
        var validObj = v1Obj
        validObj["generation"] = "yugioh-en-shadow-valid"
        validObj["capturedAt"] = "2026-10-21T21:00:00Z"
        let validRel = try DrillFixture.buildYuGiOhV2(baseObject: validObj, revision: 1, privateKey: priv, legacyV1AnchorSHA256: v1Anchor)

        // Semantically broken shadow release (moves existing printing into another real set, violating preservesIdentity!).
        var invalidObj = v1Obj
        invalidObj["generation"] = "yugioh-en-shadow-bad-identity"
        invalidObj["capturedAt"] = "2026-10-22T21:00:00Z"
        var badPrintings = try XCTUnwrap(invalidObj["printings"] as? [[String: Any]])
        badPrintings[0]["g"] = 999001
        invalidObj["printings"] = badPrintings
        let invalidRel = try DrillFixture.buildYuGiOhV2(baseObject: invalidObj, revision: 2, privateKey: priv, legacyV1AnchorSHA256: v1Anchor)

        let server = DrillServer()
        let cfg = makeSessionConfig(server: server)
        let shadowRoot = root.appendingPathComponent("drill5-shadow-ch")
        let shadowShards = root.appendingPathComponent("drill5-shadow-shards")
        let shardStore = CatalogShardStore(
            rootURL: shadowShards,
            safetyMarginBytes: 1_024,
            freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
        )

        let coord = YuGiOhCatalogV2Coordinator(
            rootURL: shadowRoot,
            endpoint: DrillFixture.endpoint,
            keys: [DrillFixture.keyID: pub],
            requireProductionKey: false,
            rolloutMode: .shadowValidation,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1Anchor,
            cooldown: 0,
            configuration: cfg,
            shardStore: shardStore
        )

        // 1. Corrupt shard fails shadow validation rather than falsely reporting .shadowValidated!
        await server.publish(validRel, etag: "\"s1\"")
        await server.setCorrupt(shardPath: validRel.manifest.shards.first { $0.id == "cards" }!.path)
        let corruptShadow = await coord.refresh(force: true)
        if case .rejected = corruptShadow {} else { XCTFail("Corrupt shard must fail shadow validation, got \(corruptShadow)") }

        // 2. Valid release passes full shard download + semantic decode + transition parity, and cleans up shards/slots/ETag!
        await server.setCorrupt()
        let okShadow = await coord.refresh(force: true)
        XCTAssertEqual(okShadow, .shadowValidated(revision: 1))
        let activeRev = await coord.channel.activeRevision()
        XCTAssertNil(activeRev)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shadowRoot.appendingPathComponent("pointer-etag.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: shadowRoot.appendingPathComponent("activation-ack.json").path))
        let cardsShardOnDisk = try await shardStore.shardFileURL(sha256: validRel.manifest.shards.first { $0.id == "cards" }!.sha256)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cardsShardOnDisk.path), "Shadow mode must GC unpinned staged shards")
        let stillBundled = await coord.catalog()
        XCTAssertEqual(stillBundled.generation, v1Catalog.generation)

        // 3. Semantically invalid shadow release (preservesIdentity violation) is rejected!
        await server.publish(invalidRel, etag: "\"s2\"")
        let badIdentityShadow = await coord.refresh(force: true)
        if case .rejected = badIdentityShadow {} else { XCTFail("Semantic identity regression must fail shadow validation, got \(badIdentityShadow)") }
    }

    func testDrill6ConcurrentCoalescingAndReaderPinsSurviveGarbageCollection() async throws {
        var v1Obj = YuGiOhFixture.providerSupportedObject()
        v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
        let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
        let v1Catalog = try YuGiOhCatalog(data: v1Bytes)
        let v1Anchor = DrillFixture.shaHex(v1Bytes)
        let (priv, pub) = try DrillFixture.keys()

        v1Obj["generation"] = "yugioh-en-drill-concurrent"
        v1Obj["capturedAt"] = "2026-10-21T21:00:00Z"
        let rel1 = try DrillFixture.buildYuGiOhV2(baseObject: v1Obj, revision: 1, privateKey: priv, legacyV1AnchorSHA256: v1Anchor)
        let server = DrillServer()
        await server.publish(rel1, etag: "\"c1\"")
        let cfg = makeSessionConfig(server: server)

        let shardStore = CatalogShardStore(
            rootURL: root.appendingPathComponent("drill6-shards"),
            safetyMarginBytes: 1_024,
            freeDiskSpaceBytes: { _ in 50 * 1_024 * 1_024 }
        )
        let coord = YuGiOhCatalogV2Coordinator(
            rootURL: root.appendingPathComponent("drill6-ch"),
            endpoint: DrillFixture.endpoint,
            keys: [DrillFixture.keyID: pub],
            requireProductionKey: false,
            rolloutMode: .remoteAuthority,
            bundledFallback: v1Catalog,
            legacyV1AnchorSHA256: v1Anchor,
            configuration: cfg,
            shardStore: shardStore
        )

        let concurrentAuthority = try await bindAuthority(coordinator: coord, bundled: v1Catalog)
        defer { _ = concurrentAuthority }

        async let first = coord.refresh(force: false)
        async let second = coord.refresh(force: false)
        let results = await [first, second]
        XCTAssertEqual(results, [.activated(revision: 1, previousRevision: nil), .activated(revision: 1, previousRevision: nil)])
        let pointerCalls = await server.requestCount(pathSuffix: "/yugioh/v2/current.json")
        XCTAssertEqual(pointerCalls, 1)

        // Acquire active reader pin for rev 1, run GC, verify all shard files remain readable.
        let cardDigest = try XCTUnwrap(rel1.manifest.shards.first { $0.id == "cards" }?.sha256)
        let readerToken = await shardStore.acquireReaderPin(
            manifestSHA256: DrillFixture.shaHex(rel1.manifestBytes),
            shardSHA256s: [cardDigest]
        )
        await shardStore.collectGarbage()
        let cardURL = try await shardStore.shardFileURL(sha256: cardDigest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cardURL.path))
        await shardStore.releaseReaderPin(readerToken)
        XCTAssertNotNil(concurrentAuthority.1.runtime(for: .yuGiOh))
    }

    // MARK: B2, refreshed bundled seed

    /// A seed refreshed to hosted revision 3, decoded exactly as a build that bundles its signed manifest.
    private struct RefreshedSeedFixture {
        let v1Catalog: YuGiOhCatalog
        let v1Anchor: String
        let rel1: DrillServer.Release
        let rel2: DrillServer.Release
        let rel3: DrillServer.Release
        let rel4: DrillServer.Release
        let seed: YuGiOhCatalog
        let pub: Curve25519.Signing.PublicKey

        var rel3SHA: String { DrillFixture.shaHex(rel3.manifestBytes) }

        init() throws {
            var v1Obj = YuGiOhFixture.providerSupportedObject()
            v1Obj["capturedAt"] = "2026-10-20T21:00:00Z"
            let v1Bytes = try JSONSerialization.data(withJSONObject: v1Obj, options: [.sortedKeys])
            v1Catalog = try YuGiOhCatalog(data: v1Bytes)
            v1Anchor = DrillFixture.shaHex(v1Bytes)
            let (priv, pub) = try DrillFixture.keys()
            self.pub = pub
            func object(_ revision: Int) -> [String: Any] {
                var copy = v1Obj
                copy["generation"] = "yugioh-en-seed-r\(revision)"
                copy["capturedAt"] = "2026-10-2\(revision)T21:00:00Z"
                return copy
            }
            rel1 = try DrillFixture.buildYuGiOhV2(baseObject: object(1), revision: 1, privateKey: priv,
                                                  legacyV1AnchorSHA256: v1Anchor)
            let sha1 = DrillFixture.shaHex(rel1.manifestBytes)
            rel2 = try DrillFixture.buildYuGiOhV2(baseObject: object(2), revision: 2, privateKey: priv,
                                                  legacyV1AnchorSHA256: v1Anchor, parentRevision: 1,
                                                  parentManifestSHA256: sha1, ancestors: ["1": sha1])
            let sha2 = DrillFixture.shaHex(rel2.manifestBytes)
            rel3 = try DrillFixture.buildYuGiOhV2(baseObject: object(3), revision: 3, privateKey: priv,
                                                  legacyV1AnchorSHA256: v1Anchor, parentRevision: 2,
                                                  parentManifestSHA256: sha2, ancestors: ["1": sha1, "2": sha2])
            let sha3 = DrillFixture.shaHex(rel3.manifestBytes)
            rel4 = try DrillFixture.buildYuGiOhV2(baseObject: object(4), revision: 4, privateKey: priv,
                                                  legacyV1AnchorSHA256: v1Anchor, parentRevision: 3,
                                                  parentManifestSHA256: sha3, ancestors: ["1": sha1, "2": sha2, "3": sha3])
            let manifest = try CatalogChannelWire.verifyManifestEnvelope(
                rel3.manifestBytes, expectedGame: "yugioh", keys: [DrillFixture.keyID: pub],
                requireProductionKey: false, now: .distantFuture
            )
            XCTAssertEqual(YuGiOhBundledLaunch.seedRevision(manifest), 3)
            let shards = rel3.shardsByPath
            seed = try YuGiOhCatalog(shardedManifest: manifest,
                                     loadShard: { entry in try XCTUnwrap(shards[entry.path]) },
                                     publicationRevision: YuGiOhBundledLaunch.seedRevision(manifest))
        }

        func coordinator(root: URL, configuration: URLSessionConfiguration,
                         rolloutMode: CatalogChannelRolloutMode = .remoteAuthority) -> YuGiOhCatalogV2Coordinator {
            YuGiOhCatalogV2Coordinator(rootURL: root, endpoint: DrillFixture.endpoint,
                keys: [DrillFixture.keyID: pub], requireProductionKey: false, rolloutMode: rolloutMode,
                bundledFallback: seed, bundledAnchorSHA256: rel3SHA, legacyV1AnchorSHA256: v1Anchor,
                configuration: configuration)
        }
    }

    private func activate(_ coordinator: YuGiOhCatalogV2Coordinator) async throws -> CatalogChannelRefreshResult {
        var result = await coordinator.refresh(force: true)
        let deadline = ContinuousClock.now + .seconds(15)
        while case .pendingActivation = result, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            result = await coordinator.reconcilePendingActivation()
        }
        return result
    }

    func testRefreshedSeedLaunchesOfflineAndFollowsOnlyHostedRevisionsFromItsOwnOnward() async throws {
        let fixture = try RefreshedSeedFixture()
        DrillURLProtocol.handler = { _ in (503, [:], []) }
        let offlineConfig = URLSessionConfiguration.ephemeral
        offlineConfig.protocolClasses = [DrillURLProtocol.self]
        let offline = fixture.coordinator(root: root.appendingPathComponent("seed-offline"), configuration: offlineConfig)
        if case .rejected = await offline.refresh(force: true) {} else { XCTFail("Expected the offline refresh to fail") }
        let launched = await offline.catalog()
        XCTAssertEqual(launched.generation, "yugioh-en-seed-r3")
        XCTAssertEqual(launched.publicationRevision, 3)

        let server = DrillServer()
        let config = makeSessionConfig(server: server)
        let below = fixture.coordinator(root: root.appendingPathComponent("seed-below"), configuration: config)
        let belowAuthority = try await bindAuthority(coordinator: below, bundled: fixture.seed)
        defer { _ = belowAuthority }
        await server.publish(fixture.rel2, etag: "\"r2\"")
        guard case .rejected(let reason) = await below.refresh(force: true) else {
            return XCTFail("A hosted revision below the seed must not install")
        }
        XCTAssertTrue(reason.contains("rollback blocked"), reason)
        let kept = await below.catalog()
        XCTAssertEqual(kept.publicationRevision, 3)

        await server.publish(fixture.rel3, etag: "\"r3\"")
        let manifestRequestsBefore = await server.requestCount(pathSuffix: fixture.rel3SHA + ".json")
        let same = try await activate(below)
        XCTAssertEqual(same, .alreadyCurrent(revision: 3), "The seed is this release, so nothing downloads")
        let manifestRequestsAfter = await server.requestCount(pathSuffix: fixture.rel3SHA + ".json")
        XCTAssertEqual(manifestRequestsAfter, manifestRequestsBefore)
        let atSeed = await below.catalog()
        XCTAssertEqual(atSeed.generation, "yugioh-en-seed-r3")

        await server.publish(fixture.rel4, etag: "\"r4\"")
        let fresh = fixture.coordinator(root: root.appendingPathComponent("seed-above"), configuration: config)
        let freshAuthority = try await bindAuthority(coordinator: fresh, bundled: fixture.seed)
        defer { _ = freshAuthority }
        guard case .activated(revision: 4, _) = try await activate(fresh) else {
            return XCTFail("A fresh install from the seed must follow the next hosted revision")
        }
        let next = await fresh.catalog()
        XCTAssertEqual(next.generation, "yugioh-en-seed-r4")
        XCTAssertEqual(next.publicationRevision, 4)
    }

    func testShadowValidationStillDownloadsAndChecksTheReleaseTheSeedBundles() async throws {
        let fixture = try RefreshedSeedFixture()
        let server = DrillServer()
        let config = makeSessionConfig(server: server)
        let shadow = fixture.coordinator(root: root.appendingPathComponent("seed-shadow"), configuration: config,
                                         rolloutMode: .shadowValidation)
        await server.publish(fixture.rel3, etag: "\"r3\"")
        let before = await server.requestCount(pathSuffix: fixture.rel3SHA + ".json")
        let result = await shadow.refresh(force: true)
        XCTAssertEqual(result, .shadowValidated(revision: 3), "Shadow mode must not take the bundled-seed shortcut")
        let after = await server.requestCount(pathSuffix: fixture.rel3SHA + ".json")
        XCTAssertEqual(after, before + 1, "The hosted manifest is downloaded and verified")
    }

    func testInstallsOnRevisionsOneAndTwoUpgradeToTheRefreshedSeedAndOnward() async throws {
        let fixture = try RefreshedSeedFixture()
        let server = DrillServer()
        let offlineConfig = URLSessionConfiguration.ephemeral
        offlineConfig.protocolClasses = [DrillURLProtocol.self]
        for installedRevision in [1, 2] {
            let channel = root.appendingPathComponent("seed-upgrade-r\(installedRevision)")
            do {
                let earlier = YuGiOhCatalogV2Coordinator(rootURL: channel, endpoint: DrillFixture.endpoint,
                    keys: [DrillFixture.keyID: fixture.pub], requireProductionKey: false, rolloutMode: .remoteAuthority,
                    bundledFallback: fixture.v1Catalog, legacyV1AnchorSHA256: fixture.v1Anchor,
                    configuration: makeSessionConfig(server: server))
                let authority = try await bindAuthority(coordinator: earlier, bundled: fixture.v1Catalog)
                defer { _ = authority }
                await server.publish(fixture.rel1, etag: "\"r1\"")
                let first = try await activate(earlier)
                XCTAssertEqual(first, .activated(revision: 1, previousRevision: nil))
                if installedRevision == 2 {
                    await server.publish(fixture.rel2, etag: "\"r2\"")
                    let second = try await activate(earlier)
                    XCTAssertEqual(second, .activated(revision: 2, previousRevision: 1))
                }
            }

            DrillURLProtocol.handler = { _ in (503, [:], []) }
            let relaunched = fixture.coordinator(root: channel, configuration: offlineConfig)
            let relaunchedAuthority = try await bindAuthority(coordinator: relaunched, bundled: fixture.seed)
            defer { _ = relaunchedAuthority }
            let launched = await relaunched.catalog()
            XCTAssertEqual(launched.generation, "yugioh-en-seed-r3")
            XCTAssertEqual(launched.publicationRevision, 3)

            let online = fixture.coordinator(root: channel, configuration: makeSessionConfig(server: server))
            let onlineAuthority = try await bindAuthority(coordinator: online, bundled: fixture.seed)
            defer { _ = onlineAuthority }
            await server.publish(fixture.rel4, etag: "\"r4\"")
            guard case .activated(revision: 4, _) = try await activate(online) else {
                return XCTFail("The upgraded install must follow the next hosted revision")
            }
            let next = await online.catalog()
            XCTAssertEqual(next.generation, "yugioh-en-seed-r4")
            XCTAssertEqual(next.publicationRevision, 4)
        }
    }

    func testBundledSeedManifestMustBeSignedByThePinnedKeyWhenItIsAnEnvelope() throws {
        let fixture = try RefreshedSeedFixture()
        let unsigned = try CatalogChannelWire.canonicalJSONData(fixture.rel2.manifest)
        XCTAssertTrue(YuGiOhBundledLaunch.isSignedEnvelope(fixture.rel2.manifestBytes))
        XCTAssertFalse(YuGiOhBundledLaunch.isSignedEnvelope(unsigned))

        let production = Curve25519.Signing.PrivateKey()
        let keyID = "yugioh-production-seed-test"
        let signed = try CatalogChannelWire.signEnvelope(payload: unsigned, keyID: keyID, privateKey: production)
        func bundle(manifest: Data, pins: String) throws -> Bundle {
            let directory = root.appendingPathComponent("SeedBundle-\(UUID()).bundle")
            let seed = directory.appendingPathComponent("YuGiOhCatalogSeed")
            for (path, bytes) in fixture.rel2.shardsByPath {
                let file = seed.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: file)
            }
            try manifest.write(to: seed.appendingPathComponent("manifest.json"))
            let info = try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": "test.yugioh.seed.\(UUID().uuidString)",
                "YUGIOH_CATALOG_PINNED_KEYS": pins,
            ], format: .xml, options: 0)
            try info.write(to: directory.appendingPathComponent("Info.plist"))
            return try XCTUnwrap(Bundle(url: directory))
        }
        let pin = "\(keyID):\(production.publicKey.rawRepresentation.base64EncodedString())"
        let trusted = try bundle(manifest: signed, pins: pin)
        let manifest = try YuGiOhBundledLaunch.verifiedSeedManifest(bundle: trusted)
        XCTAssertEqual(manifest.manifestEnvelopeSHA256, DrillFixture.shaHex(signed))
        XCTAssertEqual(YuGiOhBundledLaunch.seedRevision(manifest), 2)
        XCTAssertEqual(try YuGiOhBundledLaunch.loadSeed(bundle: trusted).generation, "yugioh-en-seed-r2")
        XCTAssertFalse(try YuGiOhBundledLaunch.seedPrintingIDs(bundle: trusted).isEmpty)

        let otherKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        XCTAssertThrowsError(try YuGiOhBundledLaunch.verifiedSeedManifest(
            bundle: bundle(manifest: signed, pins: "\(keyID):\(otherKey)")))
        // The drill key is a published test vector, never a production pin.
        XCTAssertThrowsError(try YuGiOhBundledLaunch.verifiedSeedManifest(
            bundle: bundle(manifest: fixture.rel2.manifestBytes,
                           pins: "\(DrillFixture.keyID):\(fixture.pub.rawRepresentation.base64EncodedString())")))
    }
}
