import CryptoKit
import Foundation
import OnePieceCatalogCore
import SwiftData
import XCTest
@testable import TradingCardScanner

private final class CatalogTransportProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, [String: String], [Data]))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler else { return }
        let (status, headers, chunks) = handler(request)
        guard status != 0 else { return } // Fixture that leaves a transfer pending.
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
            httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class SignedCatalogUpdateClientTests: XCTestCase {
    private struct Envelope: Codable, Sendable { let revision: Int }
    private func client(limit: Int = 100) throws -> SignedCatalogUpdateClient<Envelope> {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogTransportProtocol.self]
        return try .init(endpoint: URL(string: "https://fixture.invalid/catalog.json")!,
                         configuration: configuration, maximumBytes: limit)
    }
    override func tearDown() { CatalogTransportProtocol.handler = nil; super.tearDown() }

    func testConditionalFetchAndExplicitReset() async throws {
        CatalogTransportProtocol.handler = { request in
            if request.value(forHTTPHeaderField: "If-None-Match") == "fixture-etag" { return (304, [:], []) }
            return (200, ["ETag": "fixture-etag"], [Data("{\"revision\":2}".utf8)])
        }
        let client = try client()
        guard case .fetched(let envelope) = try await client.fetch() else { return XCTFail() }
        XCTAssertEqual(envelope.revision, 2)
        guard case .notModified = try await client.fetch() else { return XCTFail() }
        await client.resetConditionalState()
        guard case .fetched = try await client.fetch() else { return XCTFail() }
    }

    func testAdvertisedAndStreamingPayloadLimitsRejectBeforeDecode() async throws {
        for headers in [["Content-Length": "101"], [:]] {
            CatalogTransportProtocol.handler = { _ in (200, headers, [Data(repeating: 32, count: 60), Data(repeating: 32, count: 41)]) }
            do { _ = try await client().fetch(); XCTFail() }
            catch SignedCatalogUpdateError.payloadTooLarge {}
        }
    }

    func testMalformedJSONAndUnsolicited304AreRejected() async throws {
        CatalogTransportProtocol.handler = { _ in (200, [:], [Data("bad JSON".utf8)]) }
        do { _ = try await client().fetch(); XCTFail() } catch is DecodingError {}
        CatalogTransportProtocol.handler = { _ in (304, [:], []) }
        do { _ = try await client().fetch(); XCTFail() }
        catch SignedCatalogUpdateError.unexpectedNotModified {}
    }

    func testUnsafeEndpointsAndRedirectResponseAreRejected() async throws {
        for value in ["http://fixture.invalid/catalog", "https://user:password@fixture.invalid/catalog",
                      "https://fixture.invalid:443/catalog", "https://fixture.invalid/catalog?redirect=elsewhere"] {
            XCTAssertThrowsError(try SignedCatalogUpdateClient<Envelope>(endpoint: URL(string: value)!))
        }
        CatalogTransportProtocol.handler = { _ in (302, ["Location": "https://elsewhere.invalid/catalog"], []) }
        do { _ = try await client().fetch(); XCTFail() }
        catch SignedCatalogUpdateError.badResponse(302) {}
    }

    func testCancelledTransferCompletesWithoutRetry() async throws {
        let started = expectation(description: "transfer started")
        CatalogTransportProtocol.handler = { _ in started.fulfill(); return (0, [:], []) }
        let client = try client()
        let task = Task { try await client.fetch() }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
    }
}

private final class CatalogWriteFault: @unchecked Sendable {
    enum Timing { case before, after }
    enum Failure: Error { case injected }
    private let lock = NSLock()
    private var fileName: String?
    private var timing = Timing.before
    func fail(_ fileName: String, timing: Timing = .before) {
        lock.lock(); self.fileName = fileName; self.timing = timing; lock.unlock()
    }
    func clear() { lock.lock(); fileName = nil; lock.unlock() }
    func write(_ bytes: Data, _ url: URL) throws {
        lock.lock(); let shouldFail = fileName == url.lastPathComponent; let timing = timing; lock.unlock()
        if shouldFail && timing == .before { throw Failure.injected }
        try bytes.write(to: url, options: .atomic)
        if shouldFail && timing == .after { throw Failure.injected }
    }
}

final class SignedCatalogReleaseStoreTests: XCTestCase {
    private struct Envelope: Codable, Equatable, Sendable { let revision: Int }
    private typealias Store = SignedCatalogReleaseStore<Envelope, Int, Int>
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("SignedCatalogStore-\(UUID())") }
    private func store(_ root: URL, policy: Store.RevisionPolicy = .activeRelease,
                       fault: CatalogWriteFault? = nil) -> Store {
        Store(root: root, currentName: "current.json", previousName: "previous.json", revisionPolicy: policy,
            revision: { $0 }, encode: { try JSONEncoder().encode($0) }, writeData: { data, url in
                if let fault { try fault.write(data, url) } else { try data.write(to: url, options: .atomic) }
            })
    }
    private func entry(_ revision: Int) -> Store.StoredRelease {
        .init(envelope: .init(revision: revision), release: revision, registry: revision)
    }
    private func load(_ store: Store) async {
        await store.load(decodeAndVerify: { bytes in
            let envelope = try JSONDecoder().decode(Envelope.self, from: bytes)
            return .init(envelope: envelope, release: envelope.revision, registry: envelope.revision)
        })
    }

    func testAtomicRotationKeepsExactVerifiedBytesAndReloadsCurrent() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = store(root)
        _ = try await store.activate(entry(1))
        let original = try Data(contentsOf: root.appendingPathComponent("current.json"))
        let result = try await store.activate(entry(2))
        XCTAssertEqual(result, .activated(revision: 2, previousRevision: 1))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("previous.json")), original)
        let fresh = self.store(root); await load(fresh)
        let revision = await fresh.activeRevision
        XCTAssertEqual(revision, 2)
        let size = await fresh.diskUsageBytes()
        XCTAssertGreaterThan(size, original.count)
    }

    func testFailedCurrentWriteRetainsMemoryCurrentAndRecoverableBackup() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let fault = CatalogWriteFault(), store = store(root, fault: fault)
        _ = try await store.activate(entry(1))
        fault.fail("current.json")
        do { _ = try await store.activate(entry(2)); XCTFail("Expected failure") } catch CatalogWriteFault.Failure.injected {}
        let revision = await store.activeRevision
        XCTAssertEqual(revision, 1)
        try Data("corrupt".utf8).write(to: root.appendingPathComponent("current.json"), options: .atomic)
        let fresh = self.store(root); await load(fresh)
        let recovered = await fresh.activeRevision
        XCTAssertEqual(recovered, 1)
    }

    func testFailedBackupWriteDoesNotReplaceCurrent() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let fault = CatalogWriteFault(), store = store(root, fault: fault)
        _ = try await store.activate(entry(1)); _ = try await store.activate(entry(2))
        let original = try Data(contentsOf: root.appendingPathComponent("current.json"))
        fault.fail("previous.json")
        do { _ = try await store.activate(entry(3)); XCTFail("Expected failure") } catch CatalogWriteFault.Failure.injected {}
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("current.json")), original)
        let revision = await store.activeRevision
        XCTAssertEqual(revision, 2)
    }

    func testWriterErrorAfterCommitIsConfirmedFromExactPersistedBytes() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let fault = CatalogWriteFault(), store = store(root, fault: fault)
        _ = try await store.activate(entry(1))
        fault.fail("current.json", timing: .after)
        let result = try await store.activate(entry(2))
        XCTAssertEqual(result, .activated(revision: 2, previousRevision: 1))
        let revision = await store.activeRevision
        XCTAssertEqual(revision, 2)
    }

    func testBackupUsesVerifiedMemoryBytesWhenDiskCurrentWasCorrupted() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = store(root)
        _ = try await store.activate(entry(1))
        let original = try Data(contentsOf: root.appendingPathComponent("current.json"))
        try Data("corrupt".utf8).write(to: root.appendingPathComponent("current.json"), options: .atomic)
        _ = try await store.activate(entry(2))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("previous.json")), original)
    }

    func testDomainRevisionPoliciesRemainDistinctAfterPreviousSlotRecovery() async throws {
        for policy in [Store.RevisionPolicy.currentSlot, .activeRelease] {
            let root = root(); defer { try? FileManager.default.removeItem(at: root) }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try JSONEncoder().encode(Envelope(revision: 7)).write(to: root.appendingPathComponent("previous.json"))
            try Data("corrupt".utf8).write(to: root.appendingPathComponent("current.json"))
            let store = store(root, policy: policy); await load(store)
            let result = try await store.activate(entry(6))
            if policy == .currentSlot { XCTAssertEqual(result, .activated(revision: 6, previousRevision: nil)) }
            else { XCTAssertEqual(result, .alreadyCurrent) }
        }
    }

    func testEncodingFailureDoesNotRotateSlots() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = Store(root: root, currentName: "current.json", previousName: "previous.json",
            revisionPolicy: .activeRelease, revision: { $0 }, encode: { envelope in
                if envelope.revision == 2 { throw CatalogWriteFault.Failure.injected }
                return try JSONEncoder().encode(envelope)
            })
        _ = try await store.activate(entry(1))
        let original = try Data(contentsOf: root.appendingPathComponent("current.json"))
        do { _ = try await store.activate(entry(2)); XCTFail("Expected failure") } catch CatalogWriteFault.Failure.injected {}
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("current.json")), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("previous.json").path))
    }

    func testConcurrentActivationsFinishAtHighestDurableRevision() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = store(root)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for revision in 1...40 {
                let entry = entry(revision)
                group.addTask { _ = try await store.activate(entry) }
            }
            try await group.waitForAll()
        }
        let revision = await store.activeRevision
        XCTAssertEqual(revision, 40)
        let fresh = self.store(root); await load(fresh)
        let durable = await fresh.activeRevision
        XCTAssertEqual(durable, revision)
    }
}

final class OnePieceCatalogActivationTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()
    private let keyID = "one-piece-activation-test"
    private var keys: [String: Curve25519.Signing.PublicKey] { [keyID: key.publicKey] }
    private let date = "2026-10-03T00:00:00Z"
    private var now: Date { ISO8601DateFormatter().date(from: date)! }
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("OnePieceActivation-\(UUID())") }
    private func uuid(_ value: Int) -> UUID { UUID(uuidString: String(format: "20000000-0000-4000-8000-%012x", value))! }
    private func envelope(_ revision: Int, printingIDs: [Int] = [1], name: String = "Fixture",
                          extraNumber: String? = nil) throws -> OnePieceCatalogReleaseEnvelope {
        let card = OnePieceCanonicalCard(printedNumber: "OP01-120", language: "en", name: name)
        let observation = OnePieceProviderNormalizer.observation(provider: .bandai, capture: .init(
            observationID: "fixture-discovery", sourceID: "fixture-row", sourceURL: URL(string: "https://fixture.invalid/card")!,
            observedAt: date, language: "en", payloadBytes: Data("fixture discovery".utf8), printedEvidence: ["number": "OP01-120"]))
        let cards = [card] + (extraNumber.map { [OnePieceCanonicalCard(printedNumber: $0, language: "en", name: "Future fixture")] } ?? [])
        let registry = OnePieceRegistryDocument(canonicalCards: cards,
            artworks: [.init(id: uuid(900), observationIDs: [observation.id])],
            printings: printingIDs.map { .init(id: uuid($0), canonicalCardID: card.id, artworkID: uuid(900), language: "en",
                supportedVariantIDs: ["normal"], status: .provisional) }, variants: [.init(id: "normal", label: "Normal")])
        let release = try OnePieceCatalogBuilder.build(registry: registry, observations: [observation],
            inventories: [.init(provider: "bandai", snapshotID: "fixture", paginationComplete: true, observationIDs: [observation.id])],
            revision: revision, generatedAt: date)
        return try OnePieceCatalogSignature.sign(release, keyID: keyID, privateKey: key)
    }

    func testColdLaunchETagIsUsedOnlyWithItsVerifiedEnvelope() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        defer { CatalogTransportProtocol.handler = nil }
        let seed = try envelope(1)
        let next = try envelope(2, name: "Updated")
        let seedBytes = try JSONEncoder().encode(seed)
        let nextBytes = try JSONEncoder().encode(next)
        let endpoint = try XCTUnwrap(URL(string: "https://fixture.invalid/one-piece/v1/current.json"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogTransportProtocol.self]
        func launch(seed: OnePieceCatalogReleaseEnvelope) throws -> OnePieceCatalogCoordinator {
            let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: seed, now: now)
            let client = try OnePieceCatalogUpdateClient(endpoint: endpoint, configuration: configuration,
                conditionalStateURL: store.conditionalStateURL)
            return OnePieceCatalogCoordinator(store: store, client: client, rolloutMode: .remoteAuthority)
        }

        CatalogTransportProtocol.handler = { request in
            guard request.value(forHTTPHeaderField: "If-None-Match") == nil else { return (400, [:], []) }
            return (200, ["ETag": "\"first\""], [seedBytes])
        }
        guard case .activation(.notModified) = try await launch(seed: seed).refresh(now: now) else {
            return XCTFail("The first unchanged body should verify against the bundled release")
        }
        CatalogTransportProtocol.handler = { request in
            guard request.value(forHTTPHeaderField: "If-None-Match") == "\"first\"" else { return (400, [:], []) }
            return (304, [:], [])
        }
        guard case .notModified = try await launch(seed: seed).refresh(now: now) else {
            return XCTFail("The next process should use the conditional validator for the same verified seed")
        }
        CatalogTransportProtocol.handler = { request in
            guard request.value(forHTTPHeaderField: "If-None-Match") == nil else { return (400, [:], []) }
            return (200, ["ETag": "\"second\""], [nextBytes])
        }
        guard case .activation(.notModified) = try await launch(seed: next).refresh(now: now) else {
            return XCTFail("A changed verified seed must discard the old validator")
        }
        let invalid = OnePieceCatalogReleaseEnvelope(keyID: keyID, payload: next.payload, signature: "invalid")
        let invalidBytes = try JSONEncoder().encode(invalid)
        CatalogTransportProtocol.handler = { _ in (200, ["ETag": "\"invalid\""], [invalidBytes]) }
        guard case .rejected = try await launch(seed: next).refresh(now: now) else {
            return XCTFail("Invalid signed bytes must not supply a persistent validator")
        }
        CatalogTransportProtocol.handler = { request in
            guard request.value(forHTTPHeaderField: "If-None-Match") == nil else { return (400, [:], []) }
            return (200, ["ETag": "\"second\""], [nextBytes])
        }
        guard case .activation(.notModified) = try await launch(seed: next).refresh(now: now) else {
            return XCTFail("A rejected response must allow an unconditional retry after relaunch")
        }

        let modified = "Thu, 12 Nov 2026 00:00:00 GMT"
        let sameProcess = try launch(seed: next)
        CatalogTransportProtocol.handler = { _ in (200, ["Last-Modified": modified], [nextBytes]) }
        guard case .activation(.notModified) = await sameProcess.refresh(now: now) else {
            return XCTFail("A verified response without an ETag can still supply Last-Modified")
        }
        CatalogTransportProtocol.handler = { request in
            guard request.value(forHTTPHeaderField: "If-None-Match") == nil,
                  request.value(forHTTPHeaderField: "If-Modified-Since") == modified else { return (400, [:], []) }
            return (304, [:], [])
        }
        guard case .notModified = await sameProcess.refresh(now: now) else {
            return XCTFail("Last-Modified should remain available for the verified envelope in this process")
        }
    }

    func testSignedCurrentPreviousRecoveryAndBundleFallback() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let seed = try envelope(1)
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: seed, now: now)
        _ = try await store.activate(envelope(2), now: now)
        _ = try await store.activate(envelope(3), now: now)
        try Data("corrupt".utf8).write(to: root.appendingPathComponent(OnePieceCatalogReleaseStore.Slot.current.rawValue))
        let recovered = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: seed, now: now)
        await recovered.load(now: now)
        let revision = await recovered.activeRevision
        XCTAssertEqual(revision, 2)
        try Data("corrupt".utf8).write(to: root.appendingPathComponent(OnePieceCatalogReleaseStore.Slot.previous.rawValue))
        let fallback = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: seed, now: now)
        await fallback.load(now: now)
        let fallbackRevision = await fallback.activeRevision
        XCTAssertEqual(fallbackRevision, 1)
    }

    private func aliasEnvelope(_ revision: Int, omitCorrection: Int? = nil) throws -> OnePieceCatalogReleaseEnvelope {
        let card = OnePieceCanonicalCard(printedNumber: "OP01-120", language: "en", name: "Alias fixture")
        let observation = OnePieceProviderNormalizer.observation(provider: .bandai, capture: .init(
            observationID: "alias-discovery", sourceID: "moving-alias", sourceURL: URL(string: "https://fixture.invalid/card")!,
            observedAt: date, language: "en", payloadBytes: Data("alias discovery".utf8), printedEvidence: ["number": "OP01-120"]))
        let review = OnePieceReview(reference: "alias-review", evidence: [
            .init(kind: .printedIdentity, observationID: observation.id, detail: "Reviewed alias correction")
        ])
        let corrections: [OnePieceRegistryCorrection] = (2..<max(2, revision + 1)).filter { $0 != omitCorrection }.map {
            .init(id: "move-\($0)", kind: .aliasReassignment, fromPrintingIDs: [uuid($0 - 1)],
                  toPrintingIDs: [uuid($0)], movedAliases: [observation.alias], review: review)
        }
        let registry = OnePieceRegistryDocument(canonicalCards: [card],
            artworks: [.init(id: uuid(900), observationIDs: [observation.id])],
            printings: (1...4).map {
                .init(id: uuid($0), canonicalCardID: card.id, artworkID: uuid(900), language: "en",
                      supportedVariantIDs: ["normal"], status: .provisional,
                      sourceAliases: $0 == revision ? [observation.alias] : [])
            }, variants: [.init(id: "normal", label: "Normal")], corrections: corrections)
        let release = try OnePieceCatalogBuilder.build(registry: registry, observations: [observation],
            inventories: [.init(provider: "bandai", snapshotID: "alias-fixture", paginationComplete: true, observationIDs: [observation.id])],
            revision: revision, generatedAt: date)
        return try OnePieceCatalogSignature.sign(release, keyID: keyID, privateKey: key)
    }

    func testFourSequentialAliasRevisionsSurviveReopeningAndCurrentCorruption() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let seed = try aliasEnvelope(1)
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: seed, now: now)
        do {
            _ = try await store.activate(aliasEnvelope(4), now: now)
            XCTFail("Live activation still requires a direct correction from the active alias owner")
        } catch let error as OnePieceCatalogValidationError {
            XCTAssertTrue(error.issues.contains { $0.code == "unreviewedAliasChange" })
        }
        for revision in 2...4 { _ = try await store.activate(aliasEnvelope(revision), now: now) }
        let reopened = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: seed, now: now)
        await reopened.load(now: now)
        let current = await reopened.activeRevision
        XCTAssertEqual(current, 4)
        try Data("corrupt".utf8).write(to: root.appendingPathComponent(OnePieceCatalogReleaseStore.Slot.current.rawValue))
        let recovered = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: seed, now: now)
        await recovered.load(now: now)
        let previous = await recovered.activeRevision
        XCTAssertEqual(previous, 3)
    }

    func testRecoveryRejectsAliasChainWithMissingReviewedEdge() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let incomplete = try aliasEnvelope(4, omitCorrection: 3)
        try JSONEncoder().encode(incomplete).write(to: root.appendingPathComponent(OnePieceCatalogReleaseStore.Slot.current.rawValue))
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: aliasEnvelope(1), now: now)
        await store.load(now: now)
        let revision = await store.activeRevision
        XCTAssertEqual(revision, 1)
    }

    func testNewerBundleCannotBeReplacedByOlderPersistedRelease() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let old = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: envelope(1), now: now)
        _ = try await old.activate(envelope(2), now: now)

        let upgraded = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: envelope(3), now: now)
        await upgraded.load(now: now)
        let revision = await upgraded.activeRevision
        XCTAssertEqual(revision, 3)
    }

    private actor UpdateFixture: OnePieceCatalogUpdateFetching {
        var envelopes: [OnePieceCatalogReleaseEnvelope]
        private(set) var fetches = 0
        private(set) var resets = 0
        init(_ envelopes: [OnePieceCatalogReleaseEnvelope]) { self.envelopes = envelopes }
        func fetch() async throws -> SignedCatalogFetchResult<OnePieceCatalogReleaseEnvelope> {
            fetches += 1
            try await Task.sleep(for: .milliseconds(20))
            return .fetched(envelopes.removeFirst())
        }
        func resetConditionalState() { resets += 1 }
    }

    func testRefreshCoalescesAndActivatesOnlyVerifiedDurableRelease() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: envelope(1), now: now)
        let client = UpdateFixture([try envelope(2)])
        let coordinator = OnePieceCatalogCoordinator(store: store, client: client, rolloutMode: .remoteAuthority)
        async let first = coordinator.refresh(now: now)
        async let second = coordinator.refresh(now: now)
        for result in await [first, second] {
            guard case .activation(.activated(let event)) = result else { return XCTFail() }
            XCTAssertEqual(event.revision, 2)
        }
        let fetches = await client.fetches
        XCTAssertEqual(fetches, 1)
        let revision = await coordinator.revision
        XCTAssertEqual(revision, 2)
    }

    func testRejectedUpdateClearsValidatorsAndRetainsCatalogUntilRetry() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let good = try envelope(2)
        let bad = OnePieceCatalogReleaseEnvelope(keyID: good.keyID, payload: good.payload, signature: "invalid")
        let client = UpdateFixture([bad, good])
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: envelope(1), now: now)
        let coordinator = OnePieceCatalogCoordinator(store: store, client: client, rolloutMode: .remoteAuthority)
        guard case .rejected = await coordinator.refresh(now: now) else { return XCTFail() }
        let retained = await coordinator.revision, resets = await client.resets
        XCTAssertEqual(retained, 1); XCTAssertEqual(resets, 1)
        guard case .activation(.activated) = await coordinator.refresh(now: now) else { return XCTFail() }
        let active = await coordinator.revision
        XCTAssertEqual(active, 2)
    }

    func testValidationOnlyAndDisabledRefreshNeverActivateRemoteRelease() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let client = UpdateFixture([try envelope(2)])
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: envelope(1), now: now)
        let disabled = OnePieceCatalogCoordinator(store: store, client: client)
        guard case .disabled = await disabled.refresh(now: now) else { return XCTFail() }
        let requests = await client.fetches
        XCTAssertEqual(requests, 0)
        let validation = OnePieceCatalogCoordinator(store: store, client: client, rolloutMode: .remoteValidationOnly)
        guard case .validated(2) = await validation.refresh(now: now) else { return XCTFail() }
        let retained = await validation.revision, diskBytes = await store.diskUsageBytes()
        XCTAssertEqual(retained, 1); XCTAssertEqual(diskBytes, 0)
        XCTAssertEqual(OnePieceCatalogRolloutMode.from(rawValue: "future-mode"), .disabled)
    }

    func testLaunchRefreshRunsOnceAcrossRepeatedLifecycleCalls() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let client = UpdateFixture([try envelope(2)])
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: envelope(1), now: now)
        let coordinator = OnePieceCatalogCoordinator(store: store, client: client, rolloutMode: .remoteAuthority)
        async let first: Void = coordinator.refreshAtLaunch()
        async let second: Void = coordinator.refreshAtLaunch()
        _ = await (first, second)
        await coordinator.refreshAtLaunch()
        let fetches = await client.fetches, revision = await coordinator.revision
        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(revision, 2)
    }

    func testRollbackAndSameRevisionDifferentPayloadAreRejected() async throws {
        let root = root()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let baseline = try envelope(2)
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: baseline, now: now)
        do { _ = try await store.activate(envelope(1), now: now); XCTFail("Rollback must fail") }
        catch SignedCatalogStoreError.revisionRollback {}
        do { _ = try await store.activate(envelope(2, name: "Different signed payload"), now: now); XCTFail("Revision collision must fail") }
        catch SignedCatalogStoreError.revisionCollision {}
        let same = try await store.activate(baseline, now: now)
        XCTAssertEqual(same, .alreadyCurrent)
    }

    func testRetainedIdentityPersistsExactSignedBytesAndPreservesEnvelopeEquality() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let seed = try envelope(1), next = try envelope(2), sibling = try envelope(2, name: "Different signed payload")
        let verified = try OnePieceCatalogSignature.verify(next, trustedKeys: keys, now: now)
        XCTAssertEqual(OnePieceCatalogSignature.payloadFingerprint(of: next), verified.payloadFingerprint)
        let expected = OnePieceCatalogEnvelopeIdentity(verified: next, release: verified)

        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: seed, now: now)
        _ = try await store.activate(next, now: now)
        let activeIdentity = await store.activeIdentity
        let identity = try XCTUnwrap(activeIdentity)
        XCTAssertEqual(identity, expected)
        XCTAssertTrue(identity.matches(.init(keyID: next.keyID, payload: next.payload, signature: next.signature)))
        XCTAssertFalse(identity.matches(sibling))
        XCTAssertFalse(identity.matches(.init(keyID: next.keyID, payload: next.payload, signature: sibling.signature)))
        // The current signature attached to different or non-canonical payload text is not this envelope.
        XCTAssertFalse(identity.matches(.init(keyID: next.keyID, payload: sibling.payload, signature: next.signature)))
        XCTAssertFalse(identity.matches(.init(keyID: next.keyID, payload: next.payload + "=", signature: next.signature)))
        let isActive = await store.isActive(next)
        XCTAssertTrue(isActive)
        let currentURL = root.appendingPathComponent(OnePieceCatalogReleaseStore.Slot.current.rawValue)
        let persisted = try JSONDecoder().decode(OnePieceCatalogReleaseEnvelope.self, from: Data(contentsOf: currentURL))
        XCTAssertEqual(persisted, next, "The durable slot must hold the full signed envelope, not identity metadata")
        let currentBytes = try Data(contentsOf: currentURL)

        // A later activation backs up exactly the verified bytes, even when
        // the on-disk current file was corrupted after it was written.
        try Data("corrupt".utf8).write(to: currentURL, options: .atomic)
        let third = try envelope(3)
        _ = try await store.activate(third, now: now)
        let previousURL = root.appendingPathComponent(OnePieceCatalogReleaseStore.Slot.previous.rawValue)
        XCTAssertEqual(try Data(contentsOf: previousURL), currentBytes)

        let reopened = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: seed, now: now)
        await reopened.load(now: now)
        let revision = await reopened.activeRevision
        XCTAssertEqual(revision, 3)
        do { _ = try await reopened.activate(envelope(3, name: "Different signed payload"), now: now); XCTFail("Revision collision must fail") }
        catch SignedCatalogStoreError.revisionCollision {}
        let same = try await reopened.activate(third, now: now)
        XCTAssertEqual(same, .alreadyCurrent)
    }

    func testTransitionRetainsPrintingIDsAddedByActualDurablePredecessor() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, now: now)
        _ = try await store.activate(envelope(1), now: now)
        _ = try await store.activate(envelope(3, printingIDs: [1, 2]), now: now)
        do { _ = try await store.activate(envelope(4, printingIDs: [1]), now: now); XCTFail("Must retain newest predecessor IDs") }
        catch let error as OnePieceCatalogValidationError {
            XCTAssertTrue(error.issues.contains { $0.code == "removedPermanentPrinting" })
        }
        let revision = await store.activeRevision
        XCTAssertEqual(revision, 3)
    }

    func testFailedPersistDoesNotPublishActivationOrChangeCoordinatorSnapshot() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let fault = CatalogWriteFault()
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: envelope(1), now: now,
            writeData: { try fault.write($0, $1) })
        let coordinator = OnePieceCatalogCoordinator(store: store)
        let events = await coordinator.activationEvents()
        var iterator = events.makeAsyncIterator()
        await coordinator.loadPersistedOrBundled(now: now)
        fault.fail(OnePieceCatalogReleaseStore.Slot.current.rawValue)
        let result = await coordinator.activateEnvelope(try envelope(2), now: now)
        guard case .rejected = result else { return XCTFail("Expected rejection") }
        let revision = await coordinator.revision
        XCTAssertEqual(revision, 1)
        let durable = await store.activeRevision
        XCTAssertEqual(durable, 1)
        fault.clear()
        let next = await coordinator.activateEnvelope(try envelope(3), now: now)
        guard case .activated = next else { return XCTFail("Expected successful retry") }
        let event = await iterator.next()
        XCTAssertEqual(event?.revision, 3, "Rejected revision must not have entered the activation stream")
    }

    func testMetadataActivationChangesGenerationWithoutVocabularyReset() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: envelope(1), now: now)
        let coordinator = OnePieceCatalogCoordinator(store: store)
        await coordinator.loadPersistedOrBundled(now: now)
        let old = await coordinator.registry
        let result = await coordinator.activateEnvelope(try envelope(2, name: "Updated fixture name"), now: now)
        guard case let .activated(event) = result else { return XCTFail("Expected activation") }
        XCTAssertFalse(event.recognitionVocabularyChanged)
        XCTAssertNotEqual(event.registry.generation, old?.generation)
        let future = await coordinator.activateEnvelope(try envelope(3, name: "Updated fixture name", extraNumber: "OP99-001"), now: now)
        guard case let .activated(next) = future else { return XCTFail("Expected new-prefix activation") }
        XCTAssertTrue(next.recognitionVocabularyChanged)
    }

    func testConcurrentInitialSnapshotsAllObserveLoadedCatalog() async throws {
        let root = root()
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: envelope(1), now: now)
        let coordinator = OnePieceCatalogCoordinator(store: store)
        let revisions = await withTaskGroup(of: Int?.self, returning: [Int?].self) { group in
            for _ in 0..<40 {
                group.addTask { await coordinator.currentSnapshot()?.revision }
            }
            var revisions: [Int?] = []
            for await revision in group { revisions.append(revision) }
            return revisions
        }
        XCTAssertEqual(revisions.count, 40)
        XCTAssertTrue(revisions.allSatisfy { $0 == 1 }, "Initial readers must await the same load")
    }

    func testSlowActivationSubscriberKeepsOnlyLatestDurableGeneration() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: envelope(1), now: now)
        let coordinator = OnePieceCatalogCoordinator(store: store)
        let events = await coordinator.activationEvents()
        for revision in 2...6 {
            guard case .activated = await coordinator.activateEnvelope(try envelope(revision), now: now) else {
                return XCTFail("Expected durable activation")
            }
        }
        var iterator = events.makeAsyncIterator()
        let event = await iterator.next()
        XCTAssertEqual(event?.revision, 6)
        let active = await coordinator.currentSnapshot()
        XCTAssertEqual(active?.revision, 6)
    }
}

/// Stage 3.6 H: One Piece static runtime adapters follow the generation that
/// collection authority accepted, and superseded decoded releases are released.
@MainActor
final class OnePieceActiveGenerationTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()
    private let keyID = "one-piece-active-generation-test"
    private var keys: [String: Curve25519.Signing.PublicKey] { [keyID: key.publicKey] }
    private let date = "2026-10-03T00:00:00Z"
    private var now: Date { ISO8601DateFormatter().date(from: date)! }
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("OnePieceActive-\(UUID())") }
    private func uuid(_ value: Int) -> UUID { UUID(uuidString: String(format: "30000000-0000-4000-8000-%012x", value))! }

    /// Revision 1 is the bundled seed. Later revisions add a printing, a new
    /// printed number and a renamed card, so a consumer reading the bundled
    /// generation returns observably different results.
    private func envelope(_ revision: Int) throws -> OnePieceCatalogReleaseEnvelope {
        let name = revision == 1 ? "Bundled fixture" : "Updated fixture r\(revision)"
        let card = OnePieceCanonicalCard(printedNumber: "OP01-120", language: "en", name: name)
        let extra = revision >= 2 ? [OnePieceCanonicalCard(printedNumber: "OP01-121", language: "en", name: "Added fixture")] : []
        let observation = OnePieceProviderNormalizer.observation(provider: .bandai, capture: .init(
            observationID: "fixture-discovery", sourceID: "fixture-row", sourceURL: URL(string: "https://fixture.invalid/card")!,
            observedAt: date, language: "en", payloadBytes: Data("fixture discovery".utf8), printedEvidence: ["number": "OP01-120"]))
        let printingIDs = revision >= 2 ? [1, 2] : [1]
        let registry = OnePieceRegistryDocument(canonicalCards: [card] + extra,
            artworks: [.init(id: uuid(900), observationIDs: [observation.id])],
            printings: printingIDs.map { .init(id: uuid($0), canonicalCardID: card.id, artworkID: uuid(900), language: "en",
                supportedVariantIDs: ["normal"], status: .provisional) }, variants: [.init(id: "normal", label: "Normal")])
        let release = try OnePieceCatalogBuilder.build(registry: registry, observations: [observation],
            inventories: [.init(provider: "bandai", snapshotID: "fixture", paginationComplete: true, observationIDs: [observation.id])],
            revision: revision, generatedAt: date)
        return try OnePieceCatalogSignature.sign(release, keyID: keyID, privateKey: key)
    }

    private struct Launch {
        let store: OnePieceCatalogReleaseStore
        let coordinator: OnePieceCatalogCoordinator
        let active: OnePieceActiveCatalog
        let runtimes: CardGameRuntimeContainer
    }

    /// Mirrors `OnePieceCatalogBootstrap.runtime`: the verified bundled seed
    /// seeds the static adapters; the persisted slots load in the coordinator.
    private func launch(_ root: URL, seed: OnePieceCatalogReleaseEnvelope? = nil,
                        writeData: (@Sendable (Data, URL) throws -> Void)? = nil) throws -> Launch {
        let seed = try seed ?? envelope(1)
        let store = try writeData.map {
            try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: seed, now: now, writeData: $0)
        } ?? OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: seed, now: now)
        let registry = try XCTUnwrap(store.bundledRegistry)
        let active = OnePieceActiveCatalog(seed: registry, snapshot: OnePieceCatalogCoordinator.makeSnapshot(registry))
        let coordinator = OnePieceCatalogCoordinator(store: store, active: active)
        let module = OnePieceGameRuntime(registry: registry, coordinator: coordinator,
                                         capabilities: [.scan, .browse, .pricing, .collectionWrite, .sealed])
        return .init(store: store, coordinator: coordinator, active: active,
                     runtimes: try CardGameRuntimeContainer(runtimes: [module.runtime]))
    }

    private func container() throws -> ModelContainer {
        let schema = Schema([CollectedCard.self, PriceRecord.self, CollectionActivity.self, InventoryEvent.self,
                             ReferenceQuote.self, PriceObservation.self, PriceCheckDay.self])
        return try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func waitForAccepted(_ active: OnePieceActiveCatalog, revision: Int) async -> Bool {
        for _ in 0..<300 {
            if active.current.snapshot.revision == revision { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private func staticCatalog(_ runtimes: CardGameRuntimeContainer) throws -> OnePieceCatalogAdapter {
        try XCTUnwrap(OnePieceCatalogAdapter.resolving(runtimes.runtime(for: .onePiece)?.catalog))
    }

    private func identify(_ recognizer: (any GameRecognitionAdapter)?, _ number: String) -> ScanIdentifier? {
        guard case let .identified(subject)? = recognizer?.identify([RecognizedLine(text: number)]) else { return nil }
        return subject.identifier
    }

    /// Every static consumer observes the generation in use.
    private func assertStaticConsumers(_ runtimes: CardGameRuntimeContainer, revision: Int,
                                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let runtime = try XCTUnwrap(runtimes.runtime(for: .onePiece), file: file, line: line)
        let catalog = try staticCatalog(runtimes)
        XCTAssertEqual(catalog.registry.verifiedRelease.release.revision, revision, file: file, line: line)
        XCTAssertEqual(runtime.catalog?.generation, catalog.generation, file: file, line: line)
        XCTAssertEqual(runtime.browse?.generation, catalog.generation, file: file, line: line)
        XCTAssertEqual(runtime.importer?.generation, catalog.generation, file: file, line: line)
        XCTAssertEqual(catalog.registry.printingByID[uuid(2)] != nil, revision >= 2, file: file, line: line)
        // Recognition stamps the active generation; the added printed number
        // is a catalog card only after revision 1.
        XCTAssertEqual(identify(runtime.recognizer, "OP01-120")?.catalogGeneration, catalog.generation, file: file, line: line)
        XCTAssertEqual(identify(runtime.recognizer, "OP01-121")?.catalogGeneration, catalog.generation, file: file, line: line)
        XCTAssertEqual(catalog.registry.canonicalByPrintedNumber["OP01-121"] != nil, revision >= 2, file: file, line: line)
        // Browse returns the active generation's card names.
        let browse = try XCTUnwrap(runtime.browse, file: file, line: line)
        let names = try await browse.sets().asyncFlatMap { try await browse.cards(in: $0, cursor: nil).items.map(\.name) }
        let expected = revision == 1 ? "Bundled fixture" : "Updated fixture r\(revision)"
        XCTAssertTrue(names.contains { $0.contains(expected) }, "\(names)", file: file, line: line)
        XCTAssertFalse(revision > 1 && names.contains { $0.contains("Bundled fixture") }, file: file, line: line)
        XCTAssertEqual(runtimes.registry.variantPolicy(for: .onePiece)?.selectableVariants.map(\.id), ["normal"],
                       file: file, line: line)
    }

    func testFreshOfflineInstallServesVerifiedBundledGenerationAndKeepsFallback() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let launch = try launch(root)
        let container = try container()
        let bound = try await launch.runtimes.bound(to: container)
        let accepted1 = await waitForAccepted(launch.active, revision: 1)
        XCTAssertTrue(accepted1)
        try await assertStaticConsumers(launch.runtimes, revision: 1)
        try await assertStaticConsumers(bound, revision: 1)
        // No newer verified release exists: the bundled generation is the
        // active one and must remain available.
        XCTAssertNotNil(launch.store.bundledRegistry)
        let active = await launch.store.activeRevision
        XCTAssertEqual(active, 1)
        XCTAssertEqual(CollectionStore.activeCatalogAdapter(for: .onePiece, in: container)?.generation,
                       try staticCatalog(launch.runtimes).generation)
    }

    func testStaticAdaptersMoveOnlyAfterCollectionAcceptanceAndReleaseBundledGeneration() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let launch = try launch(root)
        let bundledGeneration = try staticCatalog(launch.runtimes).generation
        // Durable activation alone does not move static consumers ahead of
        // collection authority, price withdrawal included.
        guard case .activated = await launch.coordinator.activateEnvelope(try envelope(2), now: now) else {
            return XCTFail("Revision 2 must activate")
        }
        XCTAssertEqual(try staticCatalog(launch.runtimes).generation, bundledGeneration)
        try await assertStaticConsumers(launch.runtimes, revision: 1)

        let container = try container()
        let bound = try await launch.runtimes.bound(to: container)
        let accepted2 = await waitForAccepted(launch.active, revision: 2)
        XCTAssertTrue(accepted2)
        try await assertStaticConsumers(launch.runtimes, revision: 2)
        try await assertStaticConsumers(bound, revision: 2)
        XCTAssertEqual(CollectionStore.activeCatalogAdapter(for: .onePiece, in: container)?.generation,
                       try staticCatalog(launch.runtimes).generation)
        // The store no longer keeps the superseded bundled generation decoded;
        // the seed stays verifiable from the bundle for the next launch.
        XCTAssertNil(launch.store.bundledRegistry)
        let revision = await launch.store.activeRevision
        XCTAssertEqual(revision, 2)
    }

    func testPersistedNewerReleaseIsActiveAfterRelaunchAndCollectionIdentityContinues() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let first = try launch(root)
        _ = try await first.store.activate(envelope(2), now: now)

        let relaunch = try launch(root)
        let container = try container()
        let bound = try await relaunch.runtimes.bound(to: container)
        let accepted3 = await waitForAccepted(relaunch.active, revision: 2)
        XCTAssertTrue(accepted3)
        try await assertStaticConsumers(bound, revision: 2)
        XCTAssertNil(relaunch.store.bundledRegistry)
        // Printing and canonical identity carried by the bundled seed continue.
        let catalog = try staticCatalog(bound)
        let printing = try XCTUnwrap(catalog.registry.printingByID[uuid(1)])
        let bundled = try XCTUnwrap(try OnePieceCatalogReleaseStore(root: self.root(), keys: keys,
            bundledEnvelope: envelope(1), now: now).bundledRegistry?.printingByID[uuid(1)])
        XCTAssertEqual(printing.id, bundled.id)
        XCTAssertEqual(printing.canonicalCardID, bundled.canonicalCardID)
        let bundledAdapter = OnePieceCatalogAdapter(registry: try XCTUnwrap(try OnePieceCatalogReleaseStore(root: self.root(),
            keys: keys, bundledEnvelope: envelope(1), now: now).bundledRegistry))
        XCTAssertEqual((try? catalog.resolution(forPrintingID: uuid(1)))?.card.providerID,
                       (try? bundledAdapter.resolution(forPrintingID: uuid(1)))?.card.providerID)
        XCTAssertEqual(CollectionStore.activeCatalogAdapter(for: .onePiece, in: container)?.generation, catalog.generation)
    }

    func testLiveUpdateMovesBoundConsumersAndReleasesPreviousInMemory() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let launch = try launch(root)
        _ = try await launch.store.activate(envelope(2), now: now)
        let relaunch = try self.launch(root)
        let container = try container()
        let bound = try await relaunch.runtimes.bound(to: container)
        let accepted4 = await waitForAccepted(relaunch.active, revision: 2)
        XCTAssertTrue(accepted4)
        let browse = bound.makeBrowseCatalog()
        _ = try await browse.sets(for: .onePiece)

        guard case .activated = await relaunch.coordinator.activateEnvelope(try envelope(3), now: now) else {
            return XCTFail("Revision 3 must activate")
        }
        let accepted5 = await waitForAccepted(relaunch.active, revision: 3)
        XCTAssertTrue(accepted5)
        try await assertStaticConsumers(bound, revision: 3)
        // Revision 2 stays durable as the previous slot for recovery.
        XCTAssertTrue(FileManager.default.fileExists(atPath: root
            .appendingPathComponent(OnePieceCatalogReleaseStore.Slot.previous.rawValue).path))
        let reopened = try OnePieceCatalogReleaseStore(root: root, keys: keys, bundledEnvelope: envelope(1), now: now)
        await reopened.load(now: now)
        let revision = await reopened.activeRevision
        XCTAssertEqual(revision, 3)
    }

    func testCorruptCurrentRecoversPreviousAndStaticAdaptersFollowRecoveredGeneration() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let setup = try launch(root)
        _ = try await setup.store.activate(envelope(2), now: now)
        _ = try await setup.store.activate(envelope(3), now: now)
        try Data("corrupt".utf8).write(to: root.appendingPathComponent(OnePieceCatalogReleaseStore.Slot.current.rawValue))

        let relaunch = try launch(root)
        let container = try container()
        let bound = try await relaunch.runtimes.bound(to: container)
        let accepted6 = await waitForAccepted(relaunch.active, revision: 2)
        XCTAssertTrue(accepted6)
        try await assertStaticConsumers(bound, revision: 2)
        // Without a verified current slot the bundled fallback stays decoded.
        XCTAssertNotNil(relaunch.store.bundledRegistry)
    }

    func testRejectedAndFailedActivationsLeaveAcceptedGenerationUnchanged() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let fault = CatalogWriteFault()
        let launch = try launch(root, writeData: { data, url in try fault.write(data, url) })
        let container = try container()
        let bound = try await launch.runtimes.bound(to: container)
        let accepted7 = await waitForAccepted(launch.active, revision: 1)
        XCTAssertTrue(accepted7)

        fault.fail(OnePieceCatalogReleaseStore.Slot.current.rawValue)
        guard case .rejected = await launch.coordinator.activateEnvelope(try envelope(2), now: now) else {
            return XCTFail("A failed durable write must not activate")
        }
        try? await Task.sleep(for: .milliseconds(100))
        try await assertStaticConsumers(bound, revision: 1)
        XCTAssertNotNil(launch.store.bundledRegistry)

        // A same-revision different payload is a collision, never a new generation.
        let collision = OnePieceCatalogReleaseEnvelope(keyID: keyID, payload: try envelope(2).payload, signature: try envelope(1).signature)
        guard case .rejected = await launch.coordinator.activateEnvelope(collision, now: now) else {
            return XCTFail("A mismatched signature must be rejected")
        }
        try await assertStaticConsumers(bound, revision: 1)
    }

    func testInFlightIdentifierFromOldGenerationFailsClosedAndConcurrentReadersStayConsistent() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let launch = try launch(root)
        let container = try container()
        let bound = try await launch.runtimes.bound(to: container)
        let accepted8 = await waitForAccepted(launch.active, revision: 1)
        XCTAssertTrue(accepted8)
        let runtime = try XCTUnwrap(bound.runtime(for: .onePiece))
        let oldIdentifier = try XCTUnwrap(identify(runtime.recognizer, "OP01-120"))
        let catalog = try XCTUnwrap(runtime.catalog)

        // Concurrent readers resolve one generation per call: its generation
        // and its contents always agree, before, during and after activation.
        let active = launch.active
        let readers = Task.detached { () -> Bool in
            var consistent = true
            for _ in 0..<2_000 {
                let adapter = OnePieceCatalogAdapter.resolving(OnePieceActiveCatalogAdapter(active: active))!
                let revision = adapter.registry.verifiedRelease.release.revision
                let hasAdded = adapter.registry.printingByID[UUID(uuidString: "30000000-0000-4000-8000-000000000002")!] != nil
                if hasAdded != (revision >= 2) { consistent = false }
            }
            return consistent
        }
        guard case .activated = await launch.coordinator.activateEnvelope(try envelope(2), now: now) else {
            return XCTFail("Revision 2 must activate")
        }
        let accepted9 = await waitForAccepted(launch.active, revision: 2)
        if !accepted9 {
            let coordinatorRevision = await launch.coordinator.revision
            let authorized = bound.runtime(for: .onePiece)?.activationSource as? CollectionAuthorizedActivationSource
            let probe = await authorized?.currentSnapshot()?.revision
            XCTFail("DIAG not accepted: coordinator=\(String(describing: coordinatorRevision)) active=\(launch.active.current.snapshot.revision) probe=\(String(describing: probe)) activeAfterProbe=\(launch.active.current.snapshot.revision)")
        }
        let consistent = await readers.value
        XCTAssertTrue(consistent)

        // Work started on revision 1 cannot complete against revision 2.
        do { _ = try await catalog.lookup(oldIdentifier); XCTFail("An old-generation identifier must fail closed") }
        catch CatalogLookupError.staleCatalog {}
        let rebased = try catalog.identifierForRetry(oldIdentifier)
        XCTAssertEqual(rebased.catalogGeneration, catalog.generation)
    }

    @MainActor private final class SessionFlag { var isCurrent = true }

    func testObsoleteStorageSessionCannotPublishAGenerationAfterRapidRebinding() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let launch = try launch(root)
        let first = SessionFlag(), second = SessionFlag()
        let containerA = try container(), containerB = try container()
        _ = try await launch.runtimes.bound(to: containerA, isCurrent: { first.isCurrent })
        let acceptedA = await waitForAccepted(launch.active, revision: 1)
        XCTAssertTrue(acceptedA)

        // Session A becomes obsolete before a delayed activation arrives: with
        // no current session, nothing collection authority accepted moves.
        first.isCurrent = false
        guard case .activated = await launch.coordinator.activateEnvelope(try envelope(2), now: now) else {
            return XCTFail("Revision 2 must activate")
        }
        try? await Task.sleep(for: .milliseconds(200))
        try await assertStaticConsumers(launch.runtimes, revision: 1)
        XCTAssertEqual(CollectionStore.activeCatalogAdapter(for: .onePiece, in: containerA)?
            .generation, try staticCatalog(launch.runtimes).generation)

        // Rapid rebinding: B binds, then is superseded by C before a further
        // activation. Only the current session's acceptance publishes.
        let containerC = try container()
        let boundB = try await launch.runtimes.bound(to: containerB, isCurrent: { second.isCurrent })
        let acceptedB = await waitForAccepted(launch.active, revision: 2)
        XCTAssertTrue(acceptedB)
        try await assertStaticConsumers(boundB, revision: 2)
        second.isCurrent = false
        let boundC = try await launch.runtimes.bound(to: containerC)
        guard case .activated = await launch.coordinator.activateEnvelope(try envelope(3), now: now) else {
            return XCTFail("Revision 3 must activate")
        }
        let acceptedC = await waitForAccepted(launch.active, revision: 3)
        XCTAssertTrue(acceptedC)
        try await assertStaticConsumers(boundC, revision: 3)
        XCTAssertEqual(CollectionStore.activeCatalogAdapter(for: .onePiece, in: containerC)?.generation,
                       try staticCatalog(launch.runtimes).generation)
        // Obsolete sessions never accepted the newer generation.
        let generationA = CollectionStore.activeCatalogAdapter(for: .onePiece, in: containerA)?.generation
        let generationB = CollectionStore.activeCatalogAdapter(for: .onePiece, in: containerB)?.generation
        XCTAssertNotEqual(generationA, try staticCatalog(launch.runtimes).generation)
        XCTAssertNotEqual(generationB, try staticCatalog(launch.runtimes).generation)
        XCTAssertNotEqual(generationA, generationB)
    }

    /// A collection authority's fixed view, for sessions whose accepted
    /// revision differs from the coordinator's current one.
    private actor FixedSnapshotSource: GameCatalogActivationSource {
        nonisolated let game = CardGame.onePiece
        let snapshot: GameCatalogSnapshot
        init(_ snapshot: GameCatalogSnapshot) { self.snapshot = snapshot }
        func currentSnapshot() async -> GameCatalogSnapshot? { snapshot }
        func activationSnapshots() async -> AsyncStream<GameCatalogSnapshot> { AsyncStream { _ in } }
    }

    func testRebindingToASessionWithAnOlderAcceptedRevisionAdoptsThatSessionsGeneration() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let launch = try launch(root)
        let revision1 = launch.active.current.snapshot
        let flagA = SessionFlag(), containerA = try container()
        let boundA = try await launch.runtimes.bound(to: containerA, isCurrent: { flagA.isCurrent })
        let sourceA = try XCTUnwrap(boundA.runtime(for: .onePiece)?.activationSource as? CollectionAuthorizedActivationSource)
        guard case .activated = await launch.coordinator.activateEnvelope(try envelope(2), now: now) else {
            return XCTFail("Revision 2 must activate")
        }
        let accepted2 = await waitForAccepted(launch.active, revision: 2)
        XCTAssertTrue(accepted2)

        // Session B's collection authority accepts only revision 1. Static
        // consumers follow B, not the higher revision session A left behind.
        flagA.isCurrent = false
        let containerB = try container()
        launch.runtimes.configureCollectionAuthority(for: containerB, configurePricing: false)
        let sourceB = CollectionAuthorizedActivationSource(source: FixedSnapshotSource(revision1), container: containerB)
        await launch.coordinator.bindAuthorizedSource(sourceB)
        let acceptedB = await sourceB.currentSnapshot()
        XCTAssertEqual(acceptedB?.revision, 1)
        XCTAssertEqual(launch.active.current.snapshot.revision, 1)
        try await assertStaticConsumers(launch.runtimes, revision: 1)
        XCTAssertEqual(CollectionStore.activeCatalogAdapter(for: .onePiece, in: containerB)?.generation,
                       try staticCatalog(launch.runtimes).generation)

        // The superseded session cannot move them again, even while it can
        // still accept for its own container.
        flagA.isCurrent = true
        guard case .activated = await launch.coordinator.activateEnvelope(try envelope(3), now: now) else {
            return XCTFail("Revision 3 must activate")
        }
        let acceptedA = await sourceA.currentSnapshot()
        XCTAssertEqual(acceptedA?.revision, 3)
        XCTAssertEqual(CollectionStore.activeCatalogAdapter(for: .onePiece, in: containerA)?.generation,
                       acceptedA?.catalog.generation)
        XCTAssertEqual(launch.active.current.snapshot.revision, 1)
        try await assertStaticConsumers(launch.runtimes, revision: 1)
    }

    /// Resolves with the stream's first element, or nil once `limit` passes.
    private func firstElement(_ stream: AsyncStream<GameCatalogSnapshot>, within limit: Duration = .seconds(3)) async -> Int? {
        await withTaskGroup(of: Int?.self) { group in
            group.addTask { var iterator = stream.makeAsyncIterator(); return await iterator.next()?.revision }
            group.addTask { try? await Task.sleep(for: limit); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    @MainActor
    func testStreamSubscriberRegisteredBeforeReturnReceivesAnImmediateAcceptanceWithoutARawEvent() async throws {
        let rootNow = self.root(), rootNext = self.root()
        defer { try? FileManager.default.removeItem(at: rootNow); try? FileManager.default.removeItem(at: rootNext) }
        let launch = try self.launch(rootNow)
        let revision2 = try self.launch(rootNext, seed: envelope(2)).active.current.snapshot
        let container = try container()
        launch.runtimes.configureCollectionAuthority(for: container, configurePricing: false)
        // The raw source never emits: only an explicit acceptance can notify.
        let authorized = CollectionAuthorizedActivationSource(source: FixedSnapshotSource(revision2), container: container)
        XCTAssertEqual(authorized.acceptanceObserverCountForTesting, 0)
        let stream = await authorized.activationSnapshots()
        XCTAssertEqual(authorized.acceptanceObserverCountForTesting, 1, "Registered before the stream is returned")
        // Same main-actor job as the return: no scheduling gap for a
        // registration task to win or lose.
        XCTAssertTrue(authorized.installSnapshot(revision2))
        let delivered = await firstElement(stream)
        XCTAssertEqual(delivered, 2)

        // Ending the subscription removes its observer.
        let second = await authorized.activationSnapshots()
        XCTAssertEqual(authorized.acceptanceObserverCountForTesting, 2)
        let consumer = Task { for await _ in second {} }
        consumer.cancel()
        _ = await consumer.value
        let firstConsumer = Task { for await _ in stream {} }
        firstConsumer.cancel()
        _ = await firstConsumer.value
        for _ in 0..<1_000 where authorized.acceptanceObserverCountForTesting > 0 { await Task.yield() }
        XCTAssertEqual(authorized.acceptanceObserverCountForTesting, 0)
    }

    /// Holds the first binding at its post-registration suspension point
    /// until released, so a newer binding can complete in between.
    private actor BindGate {
        private var calls = 0
        private var held: CheckedContinuation<Void, Never>?
        private var entered: CheckedContinuation<Void, Never>?
        private var didEnter = false
        func pass() async {
            calls += 1
            guard calls == 1 else { return }
            didEnter = true; entered?.resume(); entered = nil
            await withCheckedContinuation { held = $0 }
        }
        func waitUntilHeld() async {
            if didEnter { return }
            await withCheckedContinuation { entered = $0 }
        }
        func release() { held?.resume(); held = nil }
    }

    func testOverlappingBindingsLeaveTheNewestBindingOwningTheOnlyLiveListener() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let launch = try launch(root)
        let raw = try XCTUnwrap(launch.runtimes.runtime(for: .onePiece)?.activationSource)
        let containerA = try container(), containerB = try container(), containerC = try container()
        for container in [containerA, containerB, containerC] {
            launch.runtimes.configureCollectionAuthority(for: container, configurePricing: false)
        }
        let sourceA = await CollectionAuthorizedActivationSource(source: raw, container: containerA)
        let sourceB = await CollectionAuthorizedActivationSource(source: raw, container: containerB)
        let gate = BindGate()
        await launch.coordinator.setBindSuspensionForTesting { _ in await gate.pass() }

        // A suspends after registering; B begins and completes meanwhile.
        let bindA = Task { await launch.coordinator.bindAuthorizedSource(sourceA) }
        await gate.waitUntilHeld()
        await launch.coordinator.bindAuthorizedSource(sourceB)
        let listenerBValue = await launch.coordinator.acceptanceListenerForTesting
        let listenerB = try XCTUnwrap(listenerBValue)
        await gate.release()
        await bindA.value
        // A resumed after B: it neither replaced nor cancelled B's listener.
        let afterAValue = await launch.coordinator.acceptanceListenerForTesting
        let afterA = try XCTUnwrap(afterAValue)
        XCTAssertEqual(afterA.binding, listenerB.binding)
        XCTAssertFalse(listenerB.task.isCancelled)

        // B's listener alone carries a later activation, with no UI subscriber.
        guard case .activated = await launch.coordinator.activateEnvelope(try envelope(2), now: now) else {
            return XCTFail("Revision 2 must activate")
        }
        let accepted2 = await waitForAccepted(launch.active, revision: 2)
        XCTAssertTrue(accepted2)
        try await assertStaticConsumers(launch.runtimes, revision: 2)
        XCTAssertEqual(CollectionStore.activeCatalogAdapter(for: .onePiece, in: containerB)?.generation,
                       try staticCatalog(launch.runtimes).generation)
        // A's stale observer can still accept for A's own container but can
        // never move the static generation.
        let acceptedByA = await sourceA.currentSnapshot()
        XCTAssertEqual(acceptedByA?.revision, 2)
        XCTAssertEqual(launch.active.current.snapshot.catalog.generation,
                       CollectionStore.activeCatalogAdapter(for: .onePiece, in: containerB)?.generation)

        // The next binding cancels the listener it replaces.
        await launch.coordinator.setBindSuspensionForTesting(nil)
        let sourceC = await CollectionAuthorizedActivationSource(source: raw, container: containerC)
        await launch.coordinator.bindAuthorizedSource(sourceC)
        let listenerCValue = await launch.coordinator.acceptanceListenerForTesting
        let listenerC = try XCTUnwrap(listenerCValue)
        XCTAssertNotEqual(listenerC.binding, listenerB.binding)
        XCTAssertTrue(listenerB.task.isCancelled)
        XCTAssertFalse(listenerC.task.isCancelled)
        guard case .activated = await launch.coordinator.activateEnvelope(try envelope(3), now: now) else {
            return XCTFail("Revision 3 must activate")
        }
        let accepted3 = await waitForAccepted(launch.active, revision: 3)
        XCTAssertTrue(accepted3)
        XCTAssertEqual(CollectionStore.activeCatalogAdapter(for: .onePiece, in: containerC)?.generation,
                       try staticCatalog(launch.runtimes).generation)
    }

    /// A managed price no fixture authority vouches for, so every acceptance
    /// must withdraw it and save, which runs the injected pre-save fault.
    private func seedWithdrawablePrice(in container: ModelContainer) -> String {
        let store = PriceStore(context: container.mainContext)
        XCTAssertTrue(store.store(.price(NormalizedPrice(unitMarketPriceUSD: 5, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: "tcgplayer:1:Normal", sourceUpdatedAt: nil, fetchedAt: now, catalogIdentity: nil)),
            game: .onePiece, printingID: "legacy-removed", variantID: "normal", at: now))
        XCTAssertTrue(store.save())
        return PriceRecord.key(game: .onePiece, printingID: "legacy-removed", variantID: "normal")
    }

    private final class FaultCount: @unchecked Sendable { var value = 0 }

    func testFailedAcceptanceRetriedWithoutAnotherEventSwitchesEveryConsumer() async throws {
        enum SaveFault: Error { case injected }
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let launch = try launch(root)
        let container = try container()
        let bound = try await launch.runtimes.bound(to: container)
        let accepted1 = await waitForAccepted(launch.active, revision: 1)
        XCTAssertTrue(accepted1)
        let authorized = try XCTUnwrap(bound.runtime(for: .onePiece)?.activationSource as? CollectionAuthorizedActivationSource)
        // A stream subscriber stands in for the scanner and Browse observers.
        let stream = await authorized.activationSnapshots()
        let delivered = Task { () -> Int? in
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()?.revision
        }
        let browse = bound.makeBrowseCatalog()
        _ = try await browse.sets(for: .onePiece)

        let priceKey = seedWithdrawablePrice(in: container)
        let faults = FaultCount()
        authorized.setBeforeSaveForTesting { _ in faults.value += 1; throw SaveFault.injected }
        guard case .activated = await launch.coordinator.activateEnvelope(try envelope(2), now: now) else {
            return XCTFail("Revision 2 must activate")
        }
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertGreaterThan(faults.value, 0, "The injected save failure must execute")
        XCTAssertEqual(PriceStore(context: ModelContext(container)).record(forKey: priceKey)?.isInvalidated, false)
        try await assertStaticConsumers(bound, revision: 1)
        XCTAssertEqual(CollectionStore.activeCatalogAdapter(for: .onePiece, in: container)?.generation,
                       try staticCatalog(bound).generation)

        // No further activation event: a consumer's next current read retries
        // acceptance of the same revision, and every consumer switches with it.
        authorized.setBeforeSaveForTesting(nil)
        let retried = await authorized.currentSnapshot()
        XCTAssertEqual(retried?.revision, 2)
        XCTAssertEqual(PriceStore(context: ModelContext(container)).record(forKey: priceKey)?.isInvalidated, true)
        try await assertStaticConsumers(bound, revision: 2)
        try await assertStaticConsumers(launch.runtimes, revision: 2)
        XCTAssertEqual(CollectionStore.activeCatalogAdapter(for: .onePiece, in: container)?.generation,
                       try staticCatalog(bound).generation)
        let streamed = await delivered.value
        XCTAssertEqual(streamed, 2, "Stream subscribers receive the retried acceptance")
        let names = try await browse.searchCards(named: "fixture", game: .onePiece, setIDs: [], cursor: nil).items.map(\.name)
        XCTAssertTrue(names.contains { $0.contains("Updated fixture r2") }, "\(names)")
        XCTAssertFalse(names.contains { $0.contains("Bundled fixture") }, "\(names)")
    }
}

private extension Array {
    func asyncFlatMap<T>(_ transform: (Element) async throws -> [T]) async rethrows -> [T] {
        var values: [T] = []
        for element in self { values += try await transform(element) }
        return values
    }
}
