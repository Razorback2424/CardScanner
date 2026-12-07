import CryptoKit
import XCTest
@testable import TradingCardScanner

final class MagicCatalogActivationTests: XCTestCase {
    func testProductionOriginUsesCanonicalCatalogHostnameAndKeepsLegacyLiveMode() {
        XCTAssertEqual(
            MagicCatalogUpdateClient.productionBaseURL.absoluteString,
            "https://catalog.scan-stash.com"
        )
        XCTAssertEqual(
            MagicCatalogUpdateClient.defaultBaseURL.absoluteString,
            "https://catalog.scan-stash.com"
        )
        XCTAssertTrue(
            MagicCatalogUpdateClient.isAllowedOrigin(URL(string: "https://catalog.scan-stash.com")!)
        )
        for rejected in [
            "https://scanstash-catalog-prod.web.app",
            "https://catalog-staging.scan-stash.com",
            "http://catalog.scan-stash.com",
            "https://catalog.scan-stash.com/magic",
            "https://catalog.scan-stash.com?x=1",
        ] {
            XCTAssertFalse(
                MagicCatalogUpdateClient.isAllowedOrigin(URL(string: rejected)!),
                "Magic client must reject non-canonical origin \(rejected)"
            )
        }
        XCTAssertEqual(MagicCatalogRolloutMode.configured, .remoteAuthority)
        XCTAssertTrue(MagicCatalogV2Bootstrap.isEnabled())
    }

    func testShadowParityCountsEveryComparisonAndKeepsRecentDistinctExamples() async {
        var ledger = MagicCatalogParityLedger()
        let browse = MagicCatalogParityMismatch(surface: .browse, details: "Browse set directory differs")
        ledger.record([browse], comparing: [.scanner, .browse, .routing])
        ledger.record([browse, .init(surface: .search, details: "not compared")], comparing: [.browse])
        for index in 0..<10 {
            ledger.record([.init(surface: .scanResolution, details: "footer \(index)")], comparing: [.scanResolution])
        }
        XCTAssertEqual(ledger[.scanner], .init(comparisons: 1, mismatches: 0, recentExamples: []))
        XCTAssertEqual(ledger[.browse], .init(comparisons: 2, mismatches: 2, recentExamples: [browse.details]))
        XCTAssertEqual(ledger[.search], .init(), "A surface that was not compared records nothing")
        XCTAssertEqual(ledger[.scanResolution].mismatches, 10)
        XCTAssertEqual(ledger[.scanResolution].recentExamples, (2..<10).map { "footer \($0)" })
        XCTAssertEqual(ledger.totalMismatches, 12)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for mode in [MagicCatalogRolloutMode.remoteValidationOnly, .legacyLive] {
            let coordinator = MagicCatalogCoordinator(
                store: MagicCatalogReleaseStore(root: root), keys: [], rolloutMode: mode
            )
            await coordinator.recordLegacyParity([browse])
            await coordinator.recordLegacyParity([], comparing: [.scanner])
            let recorded = await coordinator.parityLedger
            XCTAssertEqual(recorded[.browse].mismatches, mode == .legacyLive ? 0 : 1)
            XCTAssertEqual(recorded[.scanner].comparisons, mode == .legacyLive ? 0 : 2)
        }
    }

    func testMagicV2PointerAllowsStagingOnlyInLocalSigningBuilds() {
        let staging = "https://catalog-staging.scan-stash.com"
        XCTAssertEqual(MagicCatalogV2Bootstrap.originBase(staging, allowsStaging: true).absoluteString, staging)
        XCTAssertEqual(MagicCatalogV2Bootstrap.originBase(staging + "/", allowsStaging: true).absoluteString, staging)
        for raw in [staging, "https://catalog-staging.scan-stash.com.example", "http://catalog.scan-stash.com",
                    "$(MAGIC_CATALOG_BASE_URL)", ""] {
            XCTAssertEqual(MagicCatalogV2Bootstrap.originBase(raw, allowsStaging: false),
                           MagicCatalogUpdateClient.productionBaseURL, raw)
        }
        XCTAssertEqual(MagicCatalogV2Bootstrap.originBase(nil, allowsStaging: true),
                       MagicCatalogUpdateClient.productionBaseURL)
        XCTAssertEqual(
            MagicCatalogV2Bootstrap.pointerURL(base: MagicCatalogV2Bootstrap.originBase(staging, allowsStaging: true))
                .absoluteString,
            "https://catalog-staging.scan-stash.com/magic/v2/current.json"
        )
    }

    func testShadowWithAFailedV2SeedNeverAsksForTheUnhostedV1Release() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MagicActivationURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); MagicActivationURLProtocol.handler = nil }
        var requests = 0
        MagicActivationURLProtocol.handler = { request in
            requests += 1
            return (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        let builds = BuildCount()
        let coordinator = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root),
            client: MagicCatalogUpdateClient(session: session),
            keys: [], rolloutMode: .remoteValidationOnly,
            localCatalog: { builds.increment(); return nil }
        )
        XCTAssertTrue(coordinator.isLocalShadowConfigured)
        async let first = coordinator.localShadow()
        async let second = coordinator.localShadow()
        let shadows = await [first, second]
        XCTAssertTrue(shadows.allSatisfy { $0 == nil })
        guard case .notModified = await coordinator.refresh() else { return XCTFail("A failed seed is not a v1 fetch") }
        XCTAssertEqual(requests, 0)
        XCTAssertEqual(builds.value, 1, "Concurrent and later callers share one seed build")
        _ = await coordinator.parityRegistry()
        XCTAssertEqual(builds.value, 1)

        let legacy = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root), keys: [], rolloutMode: .legacyLive,
            localCatalog: { builds.increment(); return nil }
        )
        XCTAssertFalse(legacy.isLocalShadowConfigured)
        XCTAssertFalse(legacy.usesLocalAuthority, "Legacy live never builds a local catalog")
        XCTAssertFalse(coordinator.usesLocalAuthority)

        let authority = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root), client: MagicCatalogUpdateClient(session: session),
            keys: [], rolloutMode: .remoteAuthority, localCatalog: { builds.increment(); return nil }
        )
        XCTAssertTrue(authority.usesLocalAuthority)
        XCTAssertFalse(authority.isLocalShadowConfigured)
        let shadowInAuthority = await authority.localShadow()
        XCTAssertNil(shadowInAuthority)
        let authorityCatalog = await authority.localAuthorityCatalog()
        XCTAssertNil(authorityCatalog)
        guard case .notModified = await authority.refresh() else { return XCTFail("A failed seed is not a v1 fetch") }
        XCTAssertEqual(requests, 0, "Authority with Magic v2 on never asks for the v1 release")
    }

    func testFailedActivationRefetchesWithoutValidators() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MagicActivationURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); MagicActivationURLProtocol.handler = nil }
        let data = try MagicCatalogJSON.encode(envelope(revision: 5))
        var conditionalHeaders: [String?] = []
        MagicActivationURLProtocol.handler = { request in
            conditionalHeaders.append(request.value(forHTTPHeaderField: "If-None-Match"))
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                    headerFields: ["ETag": "catalog-v5", "Last-Modified": "today"])!, data)
        }
        try Data("blocking file".utf8).write(to: root)
        let coordinator = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root),
            client: MagicCatalogUpdateClient(session: session),
            keys: [MagicCatalogSignatureVerifier.PinnedKey(id: keyID, publicKey: key.publicKey)],
            rolloutMode: .remoteAuthority
        )
        guard case .rejected = await coordinator.refresh() else { return XCTFail("blocked storage must reject activation") }
        try FileManager.default.removeItem(at: root)
        guard case .activated = await coordinator.refresh() else { return XCTFail("second refresh must activate") }
        XCTAssertEqual(conditionalHeaders.count, 2)
        XCTAssertTrue(conditionalHeaders.allSatisfy { $0 == nil })

        func reopen() -> MagicCatalogCoordinator {
            MagicCatalogCoordinator(store: MagicCatalogReleaseStore(root: root),
                client: MagicCatalogUpdateClient(session: session),
                keys: [.init(id: keyID, publicKey: key.publicKey)], rolloutMode: .remoteAuthority)
        }
        MagicActivationURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "catalog-v5")
            return (HTTPURLResponse(url: request.url!, statusCode: 304, httpVersion: nil, headerFields: nil)!, Data())
        }
        guard case .notModified = await reopen().refresh() else { return XCTFail("Expected the verified validator") }

        let receipt = MagicCatalogReleaseStore(root: root).pointerETagURL
        try Data("corrupt validator".utf8).write(to: receipt)
        MagicActivationURLProtocol.handler = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"))
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        guard case .notModified = await reopen().refresh() else { return XCTFail("Expected a full pointer check") }
    }

    private let key = Curve25519.Signing.PrivateKey()
    private let keyID = "activation-test"

    private func descriptor(
        code: String = "ABC",
        name: String = "Test Set",
        printedSize: Int? = 100,
        scanEnabled: Bool = true,
        browseEnabled: Bool = true,
        parentSetCode: String? = nil,
        routingKind: MagicCatalogRoutingKind? = nil
    ) -> MagicCatalogSetDescriptor {
        MagicCatalogSetDescriptor(
            scryfallSetID: "00000000-0000-4000-8000-000000000001",
            code: code,
            displayName: name,
            releaseDate: "2020-01-01",
            setType: routingKind == nil ? "expansion" : "token",
            printedSize: printedSize,
            cardCount: 100,
            iconSVGURL: nil,
            parentSetCode: parentSetCode,
            routingKind: routingKind,
            scanEnabled: scanEnabled,
            browseEnabled: browseEnabled
        )
    }

    private func envelope(
        revision: Int,
        name: String = "Test Set",
        scanEnabled: Bool = true
    ) throws -> MagicCatalogReleaseEnvelope {
        let release = MagicCatalogRelease(
            revision: revision,
            generatedAt: "2026-01-01T00:00:00.000Z",
            sets: [descriptor(name: name, scanEnabled: scanEnabled)]
        )
        return try MagicCatalogSignatureVerifier.sign(
            release: release,
            privateKey: key,
            keyID: keyID
        )
    }

    func testActivationIsIdempotentMonotonicAndProjectionAware() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("magic-catalog-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pinnedKey = MagicCatalogSignatureVerifier.PinnedKey(
            id: keyID,
            publicKey: key.publicKey
        )
        let coordinator = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root),
            keys: [pinnedKey],
            rolloutMode: .remoteAuthority
        )

        let first = try envelope(revision: 1)
        guard case .activated(let firstEvent) = await coordinator.activateEnvelope(first) else {
            return XCTFail("first signed release should activate")
        }
        XCTAssertTrue(firstEvent.scannerProjectionChanged)
        XCTAssertTrue(firstEvent.browseProjectionChanged)
        let firstRevision = await coordinator.revision
        XCTAssertEqual(firstRevision, 1)

        if case .notModified = await coordinator.activateEnvelope(first) {
            // Expected same-revision idempotence.
        } else {
            XCTFail("replaying the same signed revision should be idempotent")
        }

        let conflictingSameRevision = try envelope(revision: 1, name: "Different")
        if case .rejected = await coordinator.activateEnvelope(conflictingSameRevision) {
            // A revision cannot be reused for different bytes.
        } else {
            XCTFail("a conflicting same-revision envelope should be rejected")
        }

        let metadataOnly = try envelope(revision: 2, name: "Metadata Update")
        guard case .activated(let metadataEvent) = await coordinator.activateEnvelope(metadataOnly) else {
            return XCTFail("higher signed revision should activate")
        }
        XCTAssertFalse(metadataEvent.scannerProjectionChanged)
        XCTAssertTrue(metadataEvent.browseProjectionChanged)
        let metadataRevision = await coordinator.revision
        XCTAssertEqual(metadataRevision, 2)

        let scannerChange = try envelope(revision: 3, name: "Metadata Update", scanEnabled: false)
        guard case .activated(let scannerEvent) = await coordinator.activateEnvelope(scannerChange) else {
            return XCTFail("higher signed revision should activate")
        }
        XCTAssertTrue(scannerEvent.scannerProjectionChanged)

        let recovered = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root),
            keys: [pinnedKey],
            rolloutMode: .remoteAuthority
        )
        await recovered.loadPersistedOrBundled()
        let recoveredRevision = await recovered.revision
        let recoveredRegistry = await recovered.registry
        XCTAssertEqual(recoveredRevision, 3)
        XCTAssertEqual(recoveredRegistry.descriptor(forCode: "ABC")?.displayName, "Metadata Update")
    }

    func testConcurrentActivationsKeepMemoryAndDiskOnTheNewestRevision() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pinnedKey = MagicCatalogSignatureVerifier.PinnedKey(id: keyID, publicKey: key.publicKey)
        let store = MagicCatalogReleaseStore(root: root)
        let coordinator = MagicCatalogCoordinator(store: store, keys: [pinnedKey], rolloutMode: .remoteAuthority)
        let releases = try (1...12).map { try envelope(revision: $0, name: "Revision \($0)") }
        await withTaskGroup(of: Void.self) { group in
            for release in releases.reversed() {
                group.addTask { _ = await coordinator.activateEnvelope(release) }
            }
        }
        let revision = await coordinator.revision
        let registry = await coordinator.registry
        XCTAssertEqual(revision, 12)
        XCTAssertEqual(registry.descriptor(forCode: "ABC")?.displayName, "Revision 12")
        let recovered = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root), keys: [pinnedKey], rolloutMode: .remoteAuthority
        )
        await recovered.loadPersistedOrBundled()
        let recoveredRevision = await recovered.revision
        XCTAssertEqual(recoveredRevision, revision)
    }

    func testConcurrentInitialLoadsAllWaitForThePersistedRegistry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pinnedKey = MagicCatalogSignatureVerifier.PinnedKey(id: keyID, publicKey: key.publicKey)
        let writer = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root), keys: [pinnedKey], rolloutMode: .remoteAuthority
        )
        _ = await writer.activateEnvelope(try envelope(revision: 5))
        let reader = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root), keys: [pinnedKey], rolloutMode: .remoteAuthority
        )
        let revisions = await withTaskGroup(of: Int?.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    await reader.loadPersistedOrBundled()
                    return await reader.revision
                }
            }
            var revisions: [Int?] = []
            for await revision in group { revisions.append(revision) }
            return revisions
        }
        XCTAssertEqual(revisions, Array(repeating: Optional(5), count: 12))
    }

    func testConcurrentActivationEventsCompareAgainstTheirPublishedPredecessor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pinnedKey = MagicCatalogSignatureVerifier.PinnedKey(id: keyID, publicKey: key.publicKey)
        let coordinator = MagicCatalogCoordinator(
            store: MagicCatalogReleaseStore(root: root), keys: [pinnedKey], rolloutMode: .remoteAuthority
        )
        await coordinator.loadPersistedOrBundled()
        _ = await coordinator.activateEnvelope(try envelope(revision: 1, scanEnabled: false))
        let releases = try (2...12).map { try envelope(revision: $0, scanEnabled: $0.isMultiple(of: 2)) }
        let events = await withTaskGroup(of: MagicCatalogCoordinator.RefreshResult.self) { group in
            for release in releases { group.addTask { await coordinator.activateEnvelope(release) } }
            var events: [MagicCatalogCoordinator.ActivationEvent] = []
            for await result in group {
                if case let .activated(event) = result { events.append(event) }
            }
            return events.sorted { $0.revision < $1.revision }
        }
        XCTAssertFalse(events.isEmpty)
        var previousRevision = 1
        for event in events {
            XCTAssertEqual(event.previousRevision, previousRevision)
            XCTAssertEqual(event.scannerProjectionChanged,
                           event.revision.isMultiple(of: 2) != previousRevision.isMultiple(of: 2))
            previousRevision = event.revision
        }
        XCTAssertEqual(previousRevision, 12)
    }
}

private final class BuildCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private final class MagicActivationURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (response, data) = try Self.handler!(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
