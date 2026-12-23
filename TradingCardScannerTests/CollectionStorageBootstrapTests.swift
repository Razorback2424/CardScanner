import CloudKit
import SwiftData
import XCTest
@testable import TradingCardScanner

private enum BootstrapTestError: Error {
    case containerConstruction
}

@MainActor
private final class RecordingReadinessProbe: CloudRestorationProbe {
    let result: CloudRestorationReadiness
    private var cancelled = false

    init(result: CloudRestorationReadiness) {
        self.result = result
    }

    func awaitReadiness(container: ModelContainer) async -> CloudRestorationReadiness {
        cancelled ? .failed(category: "recording-probe-cancelled") : result
    }

    func cancel() {
        cancelled = true
    }
}

@MainActor
private final class RecordingReadinessSource: @unchecked Sendable, CloudRestorationReadinessSource {
    let result: CloudRestorationReadiness
    private(set) var requests: [CloudRestorationRequest] = []
    var armCall: (() -> Void)?

    var isProven: Bool { true }

    init(result: CloudRestorationReadiness) {
        self.result = result
    }

    func arm(_ request: CloudRestorationRequest) -> any CloudRestorationProbe {
        requests.append(request)
        armCall?()
        return RecordingReadinessProbe(result: result)
    }
}

@MainActor
private final class ScriptedReadinessProbe: CloudRestorationProbe {
    private var results: [CloudRestorationReadiness]
    private var cancelled = false
    private(set) var awaitCount = 0

    init(results: [CloudRestorationReadiness]) {
        self.results = results
    }

    func awaitReadiness(container: ModelContainer) async -> CloudRestorationReadiness {
        awaitCount += 1
        guard !cancelled else {
            return .failed(category: "scripted-probe-cancelled")
        }
        guard !results.isEmpty else {
            return .failed(category: "scripted-probe-exhausted")
        }
        return results.removeFirst()
    }

    func cancel() {
        cancelled = true
    }
}

@MainActor
private final class ScriptedReadinessSource: @unchecked Sendable, CloudRestorationReadinessSource {
    private let results: [CloudRestorationReadiness]
    private(set) var probe: ScriptedReadinessProbe?

    var isProven: Bool { true }

    init(results: [CloudRestorationReadiness]) {
        self.results = results
    }

    func arm(_ request: CloudRestorationRequest) -> any CloudRestorationProbe {
        let probe = ScriptedReadinessProbe(results: results)
        self.probe = probe
        return probe
    }
}

@MainActor
final class CollectionStorageBootstrapTests: XCTestCase {
    private let localID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    private let remoteID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func makeDependencies(
        account: @escaping @MainActor () async -> CloudAccountAvailability,
        anchor: @escaping @MainActor () async -> CloudCollectionAnchorState = { .missing },
        claim: @escaping @MainActor (UUID) async -> CloudCollectionAnchorClaimResult = { storeID in
            .claimed(CloudCollectionAnchor(
                storeID: storeID,
                formatVersion: CloudCollectionAnchorSchema.currentFormatVersion,
                remoteGeneration: "test-generation"
            ))
        },
        readiness: any CloudRestorationReadinessSource = FixedCloudRestorationReadinessSource(
            result: .readyEmpty
        ),
        makeContainer: (@MainActor (CollectionStorageMode) async throws -> ModelContainer)? = nil,
        structuredStoreFilePresent: Bool = false,
        structuredStoreBaseFilePresent: Bool? = nil,
        structuredStorePresence: (@MainActor () -> Bool)? = nil,
        storeFileIdentityValue: String? = nil,
        sidecarPresent: Bool? = nil,
        directorySuffix: String = UUID().uuidString
    ) throws -> CollectionStorageBootstrapDependencies {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CardScannerBootstrapTests-\(directorySuffix)", isDirectory: true)
        let paths = CollectionStoragePaths(
            applicationSupportURL: directory,
            collectionStorageDirectoryURL: directory.appendingPathComponent("CollectionStorage", isDirectory: true),
            structuredStoreURL: directory.appendingPathComponent("CollectionStorage/CardScannerCollection.store"),
            portfolioStoreURL: directory.appendingPathComponent("CollectionStorage/PortfolioLocal.store")
        )
        let manifestStore = CollectionStoreManifestStore(
            directoryURL: paths.collectionStorageDirectoryURL
        )
        let factory = makeContainer ?? { _ in
            try ModelContainer(
                for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
        }
        return CollectionStorageBootstrapDependencies(
            paths: paths,
            manifestStore: manifestStore,
            accountAvailability: account,
            anchorState: anchor,
            claimAnchor: claim,
            makeContainer: factory,
            readinessSource: readiness,
            structuredStoreFilePresent: {
                structuredStorePresence?() ?? structuredStoreFilePresent
            },
            structuredStoreBaseFilePresent: {
                structuredStorePresence?()
                    ?? (structuredStoreBaseFilePresent ?? structuredStoreFilePresent)
            },
            localHasUserData: { false },
            storeFileIdentity: {
                let identity = "test-store-file-identity"
                try manifestStore.writeStoreFileIdentity(identity)
                return identity
            },
            readStoreFileIdentity: {
                if let sidecarPresent {
                    guard sidecarPresent else { return nil }
                    return storeFileIdentityValue ?? "test-store-file-identity"
                }
                if let storeFileIdentityValue { return storeFileIdentityValue }
                if let persisted = try manifestStore.readStoreFileIdentity() {
                    return persisted
                }
                return structuredStoreFilePresent ? "test-store-file-identity" : nil
            },
            adoptLegacyStore: { nil }
        )
    }

    func testSupersededContainerOpenCannotReplaceNewerReadySessionOrReportItsFailure() async throws {
        for failsFirstOpen in [false, true] {
            let started = expectation(description: "First container open suspended")
            var pending: CheckedContinuation<ModelContainer, Error>?
            var opens = 0
            let newerContainer = try ModelContainer(for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let dependencies = try makeDependencies(account: { .noAccount }, makeContainer: { _ in
                opens += 1
                if opens == 1 {
                    return try await withCheckedThrowingContinuation { continuation in
                        pending = continuation
                        started.fulfill()
                    }
                }
                return newerContainer
            })
            let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)
            let older = Task { await bootstrap.start() }
            await fulfillment(of: [started], timeout: 3)
            await bootstrap.start()
            guard case let .ready(session) = bootstrap.state else {
                pending?.resume(throwing: CollectionStorageBootstrapError.storageSessionUnavailable)
                await older.value
                return XCTFail("The newer launch must become ready")
            }
            XCTAssertTrue(session.container === newerContainer)
            if failsFirstOpen {
                pending?.resume(throwing: CollectionStorageBootstrapError.storageSessionUnavailable)
            } else {
                let olderContainer = try ModelContainer(for: CollectionStorageModelSchema.full,
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                pending?.resume(returning: olderContainer)
            }
            await older.value
            guard case let .ready(retained) = bootstrap.state else {
                return XCTFail("An obsolete open must not replace readiness with recovery")
            }
            XCTAssertTrue(retained.container === newerContainer)
            XCTAssertNil(bootstrap.lastErrorCategory)
        }
    }

    func testSupersededAnchorClaimCannotReplaceNewerReadyState() async throws {
        for existingStore in [false, true] {
            weak var retryTarget: CollectionStorageBootstrap?
            var claimCount = 0
            var dependencies = try makeDependencies(
                account: { .available(fingerprint: "account-a") },
                claim: { storeID in
                    claimCount += 1
                    if claimCount == 1 {
                        // A newer retry finishes while the first claim is in flight.
                        await retryTarget?.retry()
                        return .temporarilyUnavailable
                    }
                    return .claimed(CloudCollectionAnchor(
                        storeID: storeID,
                        formatVersion: CloudCollectionAnchorSchema.currentFormatVersion,
                        remoteGeneration: "test-generation"
                    ))
                },
                structuredStoreFilePresent: existingStore
            )
            dependencies.storageGeneration = CollectionStorageGeneration()
            if existingStore {
                try dependencies.manifestStore.save(CollectionStoreManifest(
                    storeID: localID,
                    lastAttachedAccountFingerprint: "account-a",
                    attachmentState: .attached,
                    storeFileIdentity: "test-store-file-identity"
                ))
            }
            let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)
            retryTarget = bootstrap
            await bootstrap.start()

            XCTAssertEqual(claimCount, 2)
            guard case .ready = bootstrap.state else {
                return XCTFail("A superseded claim replaced the newer ready session")
            }
            XCTAssertNotNil(dependencies.storageGeneration.currentToken())
        }
    }

    func testProductionPathsPreserveThePreBootstrapStoreLocations() {
        let paths = CollectionStoragePaths.production()
        XCTAssertEqual(paths.structuredStoreURL.lastPathComponent, "default.store")
        XCTAssertEqual(paths.portfolioStoreURL.lastPathComponent, "PortfolioLocal.store")
        XCTAssertEqual(
            paths.collectionStorageDirectoryURL.lastPathComponent,
            "CollectionStorage"
        )
    }

    func testStorageManifestAndIdentityMetadataAreReadableAfterFirstUnlock() throws {
#if targetEnvironment(simulator)
        throw XCTSkip("The iOS Simulator filesystem does not expose data-protection attributes; verify these paths on a locked physical device.")
#else
        let dependencies = try makeDependencies(account: { .noAccount })
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            attachmentState: .neverAttached,
            storeFileIdentity: "identity-token"
        ))
        try dependencies.manifestStore.writeStoreFileIdentity("identity-token")

        for url in [
            dependencies.paths.collectionStorageDirectoryURL,
            dependencies.manifestStore.manifestURL,
            dependencies.manifestStore.storeFileIdentityURL
        ] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual(
                attributes[.protectionKey] as? FileProtectionType,
                .completeUntilFirstUserAuthentication,
                "\(url.lastPathComponent) must be readable by an eligible locked background task after first unlock"
            )
        }
#endif
    }

#if NO_CLOUDKIT
    func testLocalOnlyBuildRejectsCloudKitConfigurationForEntitlementReason() async throws {
        let dependencies = CollectionStorageBootstrapDependencies.production()
        do {
            _ = try await dependencies.makeContainer(.cloudKit)
            XCTFail("Local-only builds must reject a CloudKit configuration")
        } catch {
            XCTAssertEqual(
                error as? CollectionStorageBootstrapError,
                .cloudKitUnavailableInLocalOnlyBuild
            )
        }
    }
    #endif

#if !NO_CLOUDKIT
    func testProductionDependencyGraphRequiresExplicitEntitledIntegrationOptIn() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["TCS_ENTITLED_INTEGRATION"] == "1",
            "Production dependency wiring is reserved for explicitly entitled integration tests."
        )
        let dependencies = CollectionStorageBootstrapDependencies.production()
        XCTAssertTrue(dependencies.usesProductionDependencies)
    }
#endif

#if DEBUG
    func testDebugProductionStorageSuiteUsesInjectedAccountAvailability() throws {
        let dependencies = try makeDependencies(account: { .noAccount })
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)
        XCTAssertFalse(
            bootstrap.usesProductionDependencies,
            "Storage tests must construct the bootstrap with injected dependencies."
        )
    }
#endif

    func testStorageGenerationFencesCompletionsFromAnOlderSession() throws {
        let generation = CollectionStorageGeneration()
        generation.installReady(storeID: localID)
        let token = try XCTUnwrap(generation.currentToken())
        let continuation = generation.continuation(for: token)
        XCTAssertTrue(generation.isCurrent(token))
        XCTAssertTrue(continuation())

        generation.suspend()
        XCTAssertFalse(generation.isCurrent(token))
        XCTAssertFalse(continuation())

        generation.installReady(storeID: remoteID)
        XCTAssertFalse(generation.isCurrent(token))
        XCTAssertTrue(
            generation.isCurrent(
                try XCTUnwrap(generation.currentToken())
            )
        )
    }

    func testArtworkSweepWaitsForWriterAndRechecksStorageAfterAcquiringIt() async throws {
        for retireStorage in [false, true] {
            let container = try ModelContainer(for: CollectionStorageModelSchema.full,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            container.mainContext.insert(LocalArtworkOverride(
                collectionKey: "missing-owner", filename: UUID().uuidString,
                updatedAt: .now.addingTimeInterval(-30 * 24 * 60 * 60)
            ))
            try container.mainContext.save()
            let generation = CollectionStorageGeneration()
            generation.installReady(storeID: localID)
            let shouldContinue = generation.continuation(for: try XCTUnwrap(generation.currentToken()))
            let locked = expectation(description: "Writer holds the ownership lock")
            let release = DispatchSemaphore(value: 0)
            let writer = Task.detached {
                try CollectionWriteSerializer.perform(container: container, timeout: .wait) { _ in
                    locked.fulfill()
                    return release.wait(timeout: .now() + 5) == .success
                }
            }
            await fulfillment(of: [locked], timeout: 3)

            let sweep = Task {
                try await CollectionStorageBootstrap.runArtworkOrphanSweep(
                    container: container, shouldContinue: shouldContinue
                )
            }
            // Exceed the former UI deadline while the sweep waits for the lock.
            try? await Task.sleep(for: .milliseconds(1700))
            if retireStorage { generation.suspend() }
            release.signal()
            let writerReleased = try await writer.value
            XCTAssertTrue(writerReleased)
            if retireStorage {
                do {
                    try await sweep.value
                    XCTFail("A retired storage session cannot run the sweep")
                } catch is CancellationError {}
            } else {
                try await sweep.value
            }
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<LocalArtworkOverride>()),
                retireStorage ? 1 : 0)
        }
    }

    func testFreshNoAccountOpensOneProvenLocalSession() async throws {
        let dependencies = try makeDependencies(account: { .noAccount })
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        guard case let .ready(session) = bootstrap.state else {
            return XCTFail("expected a ready local session")
        }
        XCTAssertNotEqual(
            session.storeID,
            UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        )
        XCTAssertEqual(session.mode, .onDevice)
        let manifest = try XCTUnwrap(try dependencies.manifestStore.load())
        XCTAssertEqual(manifest.storeID, session.storeID)
        XCTAssertEqual(manifest.attachmentState, .neverAttached)
        XCTAssertNil(manifest.lastAttachedAccountFingerprint)
        XCTAssertEqual(TradingCardScannerApp.activeCloudAccountStatusRaw, "noAccount")
        XCTAssertEqual(TradingCardScannerApp.activeAttachmentStateRaw, "neverAttached")
    }

    func testFirstContainerFailureRetriesSamePendingStoreIdentity() async throws {
        var makeCount = 0
        let dependencies = try makeDependencies(
            account: { .noAccount },
            makeContainer: { _ in
                makeCount += 1
                if makeCount == 1 { throw BootstrapTestError.containerConstruction }
                return try ModelContainer(
                    for: CollectionStorageModelSchema.full,
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                )
            }
        )
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()
        let failedManifest = try XCTUnwrap(try dependencies.manifestStore.load())
        XCTAssertTrue(failedManifest.replicaCreationPending)
        XCTAssertEqual(makeCount, 1)

        await bootstrap.retry()

        guard case let .ready(session) = bootstrap.state else {
            return XCTFail("a failed first open should be retryable with the saved identity")
        }
        let completedManifest = try XCTUnwrap(try dependencies.manifestStore.load())
        XCTAssertEqual(session.storeID, failedManifest.storeID)
        XCTAssertFalse(completedManifest.replicaCreationPending)
        XCTAssertEqual(makeCount, 2)
    }

    func testPendingManifestWithoutReplicaOpensWithSameIdentityAndQuarantinesArtifacts() async throws {
        let directorySuffix = UUID().uuidString
        var dependencies = try makeDependencies(
            account: { .noAccount },
            structuredStoreFilePresent: true,
            structuredStoreBaseFilePresent: false,
            directorySuffix: directorySuffix
        )
        dependencies.storageGeneration = CollectionStorageGeneration()
        let storeID = localID
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: storeID,
            attachmentState: .neverAttached,
            storeFileIdentity: "test-store-file-identity",
            replicaCreationPending: true
        ))
        try dependencies.manifestStore.writeStoreFileIdentity("test-store-file-identity")

        let legacyJournal = dependencies.paths.applicationSupportURL.appendingPathComponent("default.store-wal")
        let portfolioJournal = dependencies.paths.applicationSupportURL.appendingPathComponent("PortfolioLocal.store-wal")
        try FileManager.default.createDirectory(
            at: dependencies.paths.applicationSupportURL,
            withIntermediateDirectories: true
        )
        try Data("journal".utf8).write(to: legacyJournal)
        try Data("journal".utf8).write(to: portfolioJournal)

        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)
        await bootstrap.start()

        guard case let .ready(session) = bootstrap.state else {
            return XCTFail("a pending manifest with only orphaned journal files should reopen locally")
        }
        XCTAssertEqual(session.storeID, storeID)
        XCTAssertFalse(try XCTUnwrap(try dependencies.manifestStore.load()).replicaCreationPending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyJournal.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: portfolioJournal.path))
        let quarantine = dependencies.paths.collectionStorageDirectoryURL
            .appendingPathComponent("Quarantine", isDirectory: true)
        let quarantinedFiles = try FileManager.default.subpathsOfDirectory(atPath: quarantine.path)
        XCTAssertTrue(quarantinedFiles.contains { $0.hasSuffix("/default.store-wal") || $0 == "default.store-wal" })
        XCTAssertTrue(quarantinedFiles.contains { $0.hasSuffix("/PortfolioLocal.store-wal") || $0 == "PortfolioLocal.store-wal" })
    }

    func testUnprovenLocalBootstrapSkipsAccountProbeAndIgnoresAccountChange() async throws {
        var accountProbeCount = 0
        var dependencies = try makeDependencies(
            account: {
                accountProbeCount += 1
                return .available(fingerprint: "account-a")
            },
            readiness: UnprovenCloudRestorationReadinessSource()
        )
        dependencies.storageGeneration = CollectionStorageGeneration()
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        guard case let .ready(session) = bootstrap.state else {
            return XCTFail("unproven readiness should still open a genuinely fresh local store")
        }
        XCTAssertEqual(session.mode, .onDevice)
        XCTAssertEqual(accountProbeCount, 0)
        let token = try XCTUnwrap(dependencies.storageGeneration.currentToken())

        NotificationCenter.default.post(name: .CKAccountChanged, object: nil)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(dependencies.storageGeneration.isCurrent(token))
        XCTAssertEqual(accountProbeCount, 0)
        guard case .ready = bootstrap.state else {
            return XCTFail("an account change cannot suspend local-only storage")
        }
    }

    func testBootstrapReusesAnActiveLocalContainerWithoutInvalidatingItsToken() async throws {
        var accountProbeCount = 0
        var containerCreationCount = 0
        var dependencies = try makeDependencies(
            account: {
                accountProbeCount += 1
                return .available(fingerprint: "account-a")
            },
            readiness: UnprovenCloudRestorationReadinessSource(),
            makeContainer: { _ in
                containerCreationCount += 1
                return try ModelContainer(
                    for: CollectionStorageModelSchema.full,
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                )
            },
            structuredStoreFilePresent: true
        )
        dependencies.storageGeneration = CollectionStorageGeneration()
        dependencies.storageGeneration.suspend()
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: nil,
            attachmentState: .neverAttached,
            storeFileIdentity: "test-store-file-identity"
        ))
        let existingContainer = try ModelContainer(
            for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        dependencies.storageGeneration.installReady(session: CollectionStorageSession(
            container: existingContainer,
            storeID: localID,
            mode: .onDevice
        ))
        let originalToken = try XCTUnwrap(dependencies.storageGeneration.currentToken())
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        XCTAssertTrue(dependencies.storageGeneration.isCurrent(originalToken))
        XCTAssertEqual(containerCreationCount, 0)
        XCTAssertEqual(accountProbeCount, 0)
        guard case let .ready(session) = bootstrap.state else {
            return XCTFail("bootstrap should publish the active local session as ready")
        }
        XCTAssertTrue(session.container === existingContainer)
    }

    func testFreshAvailableAccountClaimsAndOpensCloudOnlyAfterReadinessProof() async throws {
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-a") },
            readiness: FixedCloudRestorationReadinessSource(
                result: .readyPopulated
            )
        )
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        guard case let .ready(session) = bootstrap.state else {
            return XCTFail("expected a ready cloud session")
        }
        XCTAssertEqual(session.mode, .cloudKit)
        let manifest = try XCTUnwrap(try dependencies.manifestStore.load())
        XCTAssertTrue(
            CollectionStoragePolicy.acceptsRestoreCheckpoint(
                manifest.cloudRestoreCheckpoint,
                storeID: session.storeID,
                accountFingerprint: "account-a",
                storeFileIdentity: "test-store-file-identity",
                mechanismVersion: CloudRestorationReadinessContract.currentMechanismVersion,
                currentRemoteGeneration: "test-generation"
            )
        )
    }

    func testUnprovenProductionReadinessUsesSafeLocalFallback() async throws {
        var requestedModes: [CollectionStorageMode] = []
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-a") },
            readiness: UnprovenCloudRestorationReadinessSource(),
            makeContainer: { mode in
                requestedModes.append(mode)
                return try ModelContainer(
                    for: CollectionStorageModelSchema.full,
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                )
            }
        )
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        guard case let .ready(session) = bootstrap.state else {
            return XCTFail("an unproven production readiness source must fall back locally")
        }
        XCTAssertEqual(session.mode, .onDevice)
        XCTAssertEqual(requestedModes, [.onDevice])
        XCTAssertEqual(
            try dependencies.manifestStore.load()?.attachmentState,
            .neverAttached
        )
    }

    func testReadinessIsArmedBeforeContainerAndNoSessionExistsBeforeProof() async throws {
        var callOrder: [String] = []
        let generation = CollectionStorageGeneration()
        let readiness = RecordingReadinessSource(result: .readyPopulated)
        readiness.armCall = { callOrder.append("arm") }
        var dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-a") },
            anchor: {
                .found(CloudCollectionAnchor(
                    storeID: self.localID,
                    formatVersion: CloudCollectionAnchorSchema.currentFormatVersion,
                    remoteGeneration: "test-generation"
                ))
            },
            readiness: readiness,
            makeContainer: { _ in
                callOrder.append("makeContainer")
                XCTAssertNil(generation.activeSession())
                XCTAssertFalse(TradingCardScannerApp.storageIsReady)
                return try ModelContainer(
                    for: CollectionStorageModelSchema.full,
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                )
            },
            structuredStoreFilePresent: true
        )
        dependencies.storageGeneration = generation
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: "account-a",
            attachmentState: .attached,
            storeFileIdentity: "test-store-file-identity"
        ))
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        XCTAssertEqual(callOrder, ["arm", "makeContainer"])
        XCTAssertEqual(readiness.requests.count, 1)
        XCTAssertEqual(readiness.requests[0].expectedAnchorGeneration, "test-generation")
        guard case .ready = bootstrap.state else {
            return XCTFail("expected readiness proof to install the cloud session")
        }
    }

    func testOpenCloudReevaluatesReadinessUntilTheProbeReachesReady() async throws {
        let readiness = ScriptedReadinessSource(results: [
            .checkingRemoteCollection,
            .importingRemoteCollection,
            .readyPopulated
        ])
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-a") },
            anchor: {
                .found(CloudCollectionAnchor(
                    storeID: self.localID,
                    formatVersion: CloudCollectionAnchorSchema.currentFormatVersion,
                    remoteGeneration: "test-generation"
                ))
            },
            readiness: readiness,
            structuredStoreFilePresent: true
        )
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: "account-a",
            attachmentState: .attached,
            storeFileIdentity: "test-store-file-identity"
        ))
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        XCTAssertEqual(readiness.probe?.awaitCount, 3)
        guard case .ready = bootstrap.state else {
            return XCTFail("expected the scripted readiness progression to reach ready")
        }
    }

    func testThrowingContainerConstructionCancelsAllArmedObservers() async throws {
        let notificationCenter = NotificationCenter()
        let readiness = CloudKitEventReadinessSource(notificationCenter: notificationCenter)
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-a") },
            anchor: {
                .found(CloudCollectionAnchor(
                    storeID: self.localID,
                    formatVersion: CloudCollectionAnchorSchema.currentFormatVersion,
                    remoteGeneration: "test-generation"
                ))
            },
            readiness: readiness,
            makeContainer: { _ in
                throw BootstrapTestError.containerConstruction
            },
            structuredStoreFilePresent: true
        )
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: "account-a",
            attachmentState: .attached,
            storeFileIdentity: "test-store-file-identity"
        ))
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        XCTAssertEqual(readiness.activeProbeForTesting?.registeredObserverCount, 0)
        guard case .recoveryRequired = bootstrap.state else {
            return XCTFail("expected the throwing container to enter recovery")
        }
    }

    func testExistingCollectionWithNewAccountStopsAtConfirmation() async throws {
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-b") },
            structuredStoreFilePresent: true
        )
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: "account-a",
            attachmentState: .attached,
            storeFileIdentity: "test-store-file-identity"
        ))
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        guard case let .confirmationRequired(request) = bootstrap.state else {
            return XCTFail("expected attachment confirmation")
        }
        XCTAssertEqual(request.storeID, localID)
        XCTAssertEqual(request.newAccountFingerprint, "account-b")
    }

    func testCancelConfirmationKeepsIdentityAndOpensLocal() async throws {
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-b") },
            structuredStoreFilePresent: true
        )
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: "account-a",
            attachmentState: .attached,
            storeFileIdentity: "test-store-file-identity"
        ))
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()
        await bootstrap.keepOnDevice()

        guard case let .ready(session) = bootstrap.state else {
            return XCTFail("expected local session after cancellation")
        }
        XCTAssertEqual(session.storeID, localID)
        XCTAssertEqual(session.mode, .onDevice)
        XCTAssertEqual(try dependencies.manifestStore.load()?.attachmentState, .suspended)
        XCTAssertEqual(TradingCardScannerApp.activeCloudAccountStatusRaw, "attachmentSuspended")
        XCTAssertEqual(TradingCardScannerApp.activeAttachmentStateRaw, "suspended")
    }

    func testDifferentRemoteCollectionNeverOpensEitherCollection() async throws {
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-a") },
            anchor: {
                .found(CloudCollectionAnchor(
                    storeID: self.remoteID,
                    formatVersion: CloudCollectionAnchorSchema.currentFormatVersion,
                    remoteGeneration: "test-generation"
                ))
            },
            structuredStoreFilePresent: true
        )
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: "account-a",
            attachmentState: .attached,
            storeFileIdentity: "test-store-file-identity"
        ))
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        guard case let .accountConflict(summary) = bootstrap.state else {
            return XCTFail("expected account conflict")
        }
        XCTAssertEqual(summary.localStoreIDSuffix, CollectionStorageBootstrap.idSuffix(localID))
        XCTAssertEqual(summary.remoteStoreIDSuffix, CollectionStorageBootstrap.idSuffix(remoteID))
    }

    func testTemporaryAccountFailureDoesNotCreateAContainerOrNewIdentity() async throws {
        var makeCount = 0
        let dependencies = try makeDependencies(
            account: { .temporarilyUnavailable },
            makeContainer: { _ in
                makeCount += 1
                return try ModelContainer(
                    for: CollectionStorageModelSchema.full,
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                )
            }
        )
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        guard case .temporarilyUnavailable = bootstrap.state else {
            return XCTFail("expected temporary unavailability")
        }
        XCTAssertEqual(makeCount, 0)
        XCTAssertNil(try dependencies.manifestStore.load())
    }

    func testTemporaryAccountAvailabilityOpensLocallyWithoutChangingAttachedFingerprint() async throws {
        let dependencies = try makeDependencies(
            account: { .temporarilyUnavailable },
            structuredStoreFilePresent: true
        )
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: "account-a",
            attachmentState: .attached,
            storeFileIdentity: "test-store-file-identity"
        ))
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        guard case let .ready(session) = bootstrap.state else {
            return XCTFail("expected the existing store to open locally during a transient outage")
        }
        XCTAssertEqual(session.mode, .onDevice)
        let manifest = try XCTUnwrap(try dependencies.manifestStore.load())
        XCTAssertEqual(manifest.lastAttachedAccountFingerprint, "account-a")
        XCTAssertEqual(manifest.attachmentState, .attached)
        XCTAssertEqual(
            TradingCardScannerApp.activeCloudAccountStatusRaw,
            LocalStorageReason.temporarilyUnavailable.rawValue
        )
        XCTAssertEqual(TradingCardScannerApp.activeAttachmentStateRaw, CloudAttachmentState.attached.rawValue)
    }

    func testRestrictedAndUnknownAccountAvailabilityOpenExistingStoreLocally() async throws {
        let accountStates: [CloudAccountAvailability] = [
            .noAccount,
            .restricted,
            .couldNotDetermine
        ]
        for (index, accountState) in accountStates.enumerated() {
            let dependencies = try makeDependencies(
                account: { accountState },
                structuredStoreFilePresent: true,
                directorySuffix: "local-availability-\(index)"
            )
            try dependencies.manifestStore.save(CollectionStoreManifest(
                storeID: localID,
                lastAttachedAccountFingerprint: "account-a",
                attachmentState: .attached,
                storeFileIdentity: "test-store-file-identity"
            ))
            let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

            await bootstrap.start()

            guard case let .ready(session) = bootstrap.state else {
                return XCTFail("expected local readiness for account state \(accountState)")
            }
            XCTAssertEqual(session.mode, .onDevice)
            XCTAssertEqual(
                try dependencies.manifestStore.load()?.lastAttachedAccountFingerprint,
                "account-a"
            )
        }
    }

    func testCorruptReplicaStatesNeverOpenACloudContainer() async throws {
        for (basePresent, filePresent, sidecar) in [
            (true, true, Optional<String>.none),
            (true, true, Optional("different-file-identity")),
            (false, true, Optional("test-store-file-identity"))
        ] {
            var makeCount = 0
            let dependencies = try makeDependencies(
                account: { .available(fingerprint: "account-a") },
                anchor: {
                    .found(CloudCollectionAnchor(
                        storeID: self.localID,
                        formatVersion: CloudCollectionAnchorSchema.currentFormatVersion,
                        remoteGeneration: "test-generation"
                    ))
                },
                makeContainer: { _ in
                    makeCount += 1
                    return try ModelContainer(
                        for: CollectionStorageModelSchema.full,
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                    )
                },
                structuredStoreFilePresent: filePresent,
                structuredStoreBaseFilePresent: basePresent,
                storeFileIdentityValue: sidecar,
                sidecarPresent: sidecar != nil
            )
            try dependencies.manifestStore.save(CollectionStoreManifest(
                storeID: localID,
                lastAttachedAccountFingerprint: "account-a",
                attachmentState: .attached,
                storeFileIdentity: "test-store-file-identity"
            ))

            let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)
            await bootstrap.start()

            guard case .recoveryRequired = bootstrap.state else {
                return XCTFail("expected recovery for corrupt replica state")
            }
            XCTAssertEqual(makeCount, 0)
        }
    }

    func testCloudRestorationFailureDoesNotRenderReadyEmptyCollection() async throws {
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-a") },
            readiness: FixedCloudRestorationReadinessSource(result: .failed(category: "test-proof-missing"))
        )
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        guard case let .restoringFromCloud(.failed(category)) = bootstrap.state else {
            return XCTFail("expected fail-closed restoration state")
        }
        XCTAssertEqual(category, "test-proof-missing")

        let failedManifest = try XCTUnwrap(try dependencies.manifestStore.load())
        XCTAssertEqual(
            failedManifest.attachmentState,
            .neverAttached,
            "a failed readiness attempt must not claim CloudKit attachment"
        )

        await bootstrap.keepOnDevice()

        guard case let .ready(session) = bootstrap.state else {
            return XCTFail("failed restoration should offer a local recovery path")
        }
        XCTAssertEqual(session.mode, .onDevice)
        XCTAssertEqual(
            try dependencies.manifestStore.load()?.attachmentState,
            .neverAttached
        )
    }

    func testFailedRemoteAdoptionRetainsIdentityAndRetriesRestorationOnRelaunch() async throws {
        var replicaPresent = false
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-a") },
            anchor: {
                .found(CloudCollectionAnchor(
                    storeID: self.localID,
                    formatVersion: CloudCollectionAnchorSchema.currentFormatVersion,
                    remoteGeneration: "test-generation"
                ))
            },
            readiness: FixedCloudRestorationReadinessSource(
                result: .failed(category: "test-proof-missing")
            ),
            makeContainer: { _ in
                replicaPresent = true
                return try ModelContainer(
                    for: CollectionStorageModelSchema.full,
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                )
            },
            structuredStoreFilePresent: false,
            structuredStoreBaseFilePresent: false,
            structuredStorePresence: { replicaPresent }
        )
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        guard case let .restoringFromCloud(.failed(category)) = bootstrap.state else {
            return XCTFail("expected the first launch to remain in restoration")
        }
        XCTAssertEqual(category, "test-proof-missing")
        XCTAssertTrue(replicaPresent)
        let firstManifest = try XCTUnwrap(try dependencies.manifestStore.load())
        let firstIdentity = try XCTUnwrap(
            try dependencies.manifestStore.readStoreFileIdentity()
        )
        XCTAssertEqual(firstManifest.storeFileIdentity, firstIdentity)
        XCTAssertNil(firstManifest.cloudRestoreCheckpoint)

        await bootstrap.start()

        guard case let .restoringFromCloud(.failed(category)) = bootstrap.state else {
            return XCTFail("expected relaunch to retry restoration, not require support")
        }
        XCTAssertEqual(category, "test-proof-missing")
        let retryManifest = try XCTUnwrap(try dependencies.manifestStore.load())
        let retryIdentity = try XCTUnwrap(
            try dependencies.manifestStore.readStoreFileIdentity()
        )
        XCTAssertEqual(retryManifest.storeFileIdentity, firstIdentity)
        XCTAssertEqual(retryIdentity, firstIdentity)
    }

    func testSuccessfulMissingReplicaRestorationRotatesStoreFileIdentity() async throws {
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-a") },
            anchor: {
                .found(CloudCollectionAnchor(
                    storeID: self.localID,
                    formatVersion: CloudCollectionAnchorSchema.currentFormatVersion,
                    remoteGeneration: "test-generation"
                ))
            },
            readiness: FixedCloudRestorationReadinessSource(
                result: .readyPopulated
            ),
            structuredStoreFilePresent: false,
            structuredStoreBaseFilePresent: false,
            storeFileIdentityValue: nil
        )
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: "account-a",
            attachmentState: .attached,
            storeFileIdentity: "old-file-identity"
        ))

        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)
        await bootstrap.start()

        guard case .ready = bootstrap.state else {
            return XCTFail("expected restored cloud session")
        }
        let manifest = try XCTUnwrap(try dependencies.manifestStore.load())
        let activeIdentity = try XCTUnwrap(try dependencies.manifestStore.readStoreFileIdentity())
        XCTAssertEqual(manifest.storeFileIdentity, activeIdentity)
        XCTAssertNotEqual(activeIdentity, "old-file-identity")
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: dependencies.manifestStore.directoryURL
                    .appendingPathComponent("store-file.identity.previous")
                    .path
            )
        )
    }

    func testConfirmedNewAccountClaimsBeforeConstructingCloudContainer() async throws {
        var claimCount = 0
        var makeCount = 0
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-b") },
            claim: { storeID in
                claimCount += 1
                return .claimed(CloudCollectionAnchor(
                    storeID: storeID,
                    formatVersion: CloudCollectionAnchorSchema.currentFormatVersion,
                    remoteGeneration: "test-generation"
                ))
            },
            makeContainer: { _ in
                makeCount += 1
                return try ModelContainer(
                    for: CollectionStorageModelSchema.full,
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                )
            },
            structuredStoreFilePresent: true
        )
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: "account-a",
            attachmentState: .attached,
            storeFileIdentity: "test-store-file-identity"
        ))
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()
        await bootstrap.confirmAttachment()

        XCTAssertEqual(claimCount, 1)
        XCTAssertEqual(makeCount, 1)
        guard case .ready = bootstrap.state else {
            return XCTFail("expected the claimed account to reach ready after readiness proof")
        }
    }

    func testRacingDifferentClaimProducesConflictWithoutConstructingContainer() async throws {
        var makeCount = 0
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-b") },
            claim: { _ in
                .alreadyClaimed(CloudCollectionAnchor(
                    storeID: self.remoteID,
                    formatVersion: CloudCollectionAnchorSchema.currentFormatVersion,
                    remoteGeneration: "test-generation"
                ))
            },
            makeContainer: { _ in
                makeCount += 1
                return try ModelContainer(
                    for: CollectionStorageModelSchema.full,
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                )
            },
            structuredStoreFilePresent: true
        )
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: "account-a",
            attachmentState: .attached,
            storeFileIdentity: "test-store-file-identity"
        ))
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()
        await bootstrap.confirmAttachment()

        guard case .accountConflict = bootstrap.state else {
            return XCTFail("expected a racing remote identity conflict")
        }
        XCTAssertEqual(makeCount, 0)
    }

    func testTemporaryClaimFailureLeavesOriginalAttachmentMetadata() async throws {
        var makeCount = 0
        let dependencies = try makeDependencies(
            account: { .available(fingerprint: "account-b") },
            claim: { _ in .temporarilyUnavailable },
            makeContainer: { _ in
                makeCount += 1
                return try ModelContainer(
                    for: CollectionStorageModelSchema.full,
                    configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
                )
            },
            structuredStoreFilePresent: true
        )
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID,
            lastAttachedAccountFingerprint: "account-a",
            attachmentState: .attached,
            storeFileIdentity: "test-store-file-identity"
        ))
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()
        await bootstrap.confirmAttachment()

        guard case .temporarilyUnavailable = bootstrap.state else {
            return XCTFail("expected a retryable claim failure")
        }
        let manifest = try XCTUnwrap(try dependencies.manifestStore.load())
        XCTAssertEqual(manifest.lastAttachedAccountFingerprint, "account-a")
        XCTAssertEqual(manifest.attachmentState, .attached)
        XCTAssertEqual(makeCount, 0)
    }

    func testCorruptManifestUsesRecoveryAndLeavesStoreUntouched() async throws {
        let dependencies = try makeDependencies(account: { .noAccount })
        try FileManager.default.createDirectory(
            at: dependencies.manifestStore.directoryURL,
            withIntermediateDirectories: true
        )
        try Data("not-json".utf8).write(to: dependencies.manifestStore.manifestURL)
        let bootstrap = CollectionStorageBootstrap(dependencies: dependencies)

        await bootstrap.start()

        guard case .recoveryRequired = bootstrap.state else {
            return XCTFail("expected recovery state")
        }
        XCTAssertEqual(
            try String(contentsOf: dependencies.manifestStore.manifestURL),
            "not-json"
        )
    }

    func testManifestSaveNeverOverwritesCorruptMetadata() throws {
        let dependencies = try makeDependencies(account: { .noAccount })
        try FileManager.default.createDirectory(
            at: dependencies.manifestStore.directoryURL,
            withIntermediateDirectories: true
        )
        try Data("not-json".utf8).write(to: dependencies.manifestStore.manifestURL)

        XCTAssertThrowsError(
            try dependencies.manifestStore.save(CollectionStoreManifest(storeID: localID))
        )
        XCTAssertEqual(
            try String(contentsOf: dependencies.manifestStore.manifestURL),
            "not-json"
        )
    }

    /// Writes a real two-file collection with one card, then hands back a cold
    /// copy so no open connection can touch the files a test damages.
    private func makeStoredCollection(damaging: [KeyPath<CollectionStoragePaths, URL>]) throws -> CollectionStoragePaths {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        func paths(_ name: String) -> CollectionStoragePaths {
            .production(resolvedApplicationSupportURL: root.appendingPathComponent(name, isDirectory: true))
        }
        let source = paths("source")
        try fileManager.createDirectory(at: source.applicationSupportURL, withIntermediateDirectories: true)
        try autoreleasepool {
            let container = try CollectionStorageBootstrapDependencies.makeContainer(paths: source, mode: .onDevice)
            let card = try ProductionRowFixtures.pokemonCard()
            _ = try CollectionWriteSerializer.perform(container: container, timeout: .wait) { context in
                try CollectionStore(context: context).add(
                    card, resolved: ResolvedVariant(variant: .normal, resolution: .userConfirmed), source: .scan
                )
            }
        }
        let copy = paths("copy")
        try fileManager.copyItem(at: source.applicationSupportURL, to: copy.applicationSupportURL)
        for path in damaging {
            let url = copy[keyPath: path]
            for suffix in ["-wal", "-shm"] { try? fileManager.removeItem(atPath: url.path + suffix) }
            try Data(repeating: 0x5A, count: 8192).write(to: url)
        }
        return copy
    }

    private func dependencies(for paths: CollectionStoragePaths) throws -> CollectionStorageBootstrapDependencies {
        var dependencies = try makeDependencies(
            account: { .noAccount },
            makeContainer: { try CollectionStorageBootstrapDependencies.makeContainer(paths: paths, mode: $0) },
            structuredStoreFilePresent: true
        )
        dependencies.paths = paths
        dependencies.setAsideDamagedPortfolioStore = {
            try CollectionStorageBootstrapDependencies.setAsideDamagedPortfolioStore(paths: paths)
        }
        try dependencies.manifestStore.save(CollectionStoreManifest(
            storeID: localID, attachmentState: .neverAttached, storeFileIdentity: "test-store-file-identity"
        ))
        return dependencies
    }

    func testDamagedPriceHistoryIsSetAsideAndTheCollectionStillOpens() async throws {
        let paths = try makeStoredCollection(damaging: [\.portfolioStoreURL])
        let damaged = try Data(contentsOf: paths.portfolioStoreURL)
        UserDefaults.standard.removeObject(forKey: PortfolioStoreRecovery.noticePendingKey)
        defer { UserDefaults.standard.removeObject(forKey: PortfolioStoreRecovery.noticePendingKey) }
        XCTAssertThrowsError(try CollectionStorageBootstrapDependencies.makeContainer(paths: paths, mode: .onDevice))

        let bootstrap = CollectionStorageBootstrap(dependencies: try dependencies(for: paths))
        await bootstrap.start()

        guard case let .ready(session) = bootstrap.state else {
            return XCTFail("An intact collection must open, got \(bootstrap.state)")
        }
        let context = ModelContext(session.container)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CollectedCard>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PriceObservation>()), 0)
        XCTAssertTrue(PortfolioStoreRecovery.hasSetAsideStore(for: paths))
        let root = PortfolioStoreRecovery.setAsideRoot(for: paths)
        let folder = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(paths.portfolioStoreURL.lastPathComponent)), damaged)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: PortfolioStoreRecovery.noticePendingKey))
        XCTAssertFalse(try PortfolioStoreRecovery.setAsideIfDamaged(paths: paths), "The new store is healthy")
    }

    func testRecoveryRefusesHealthyStoresAndADamagedCollection() async throws {
        let healthy = try makeStoredCollection(damaging: [])
        XCTAssertFalse(try PortfolioStoreRecovery.setAsideIfDamaged(paths: healthy))
        XCTAssertFalse(PortfolioStoreRecovery.hasSetAsideStore(for: healthy))
        XCTAssertNoThrow(try CollectionStorageBootstrapDependencies.makeContainer(paths: healthy, mode: .onDevice))

        for damage in [[\CollectionStoragePaths.structuredStoreURL], [\.structuredStoreURL, \.portfolioStoreURL]] {
            let paths = try makeStoredCollection(damaging: damage)
            let before = try [paths.structuredStoreURL, paths.portfolioStoreURL].map { try Data(contentsOf: $0) }
            let bootstrap = CollectionStorageBootstrap(dependencies: try dependencies(for: paths))
            await bootstrap.start()
            guard case .recoveryRequired = bootstrap.state else {
                return XCTFail("A damaged collection must not open, got \(bootstrap.state)")
            }
            XCTAssertFalse(PortfolioStoreRecovery.hasSetAsideStore(for: paths))
            let after = try [paths.structuredStoreURL, paths.portfolioStoreURL].map { try Data(contentsOf: $0) }
            XCTAssertEqual(before, after)
        }
    }

    func testArtworkSweepKeepsUnlinkedPhotosAfterRecovery() async throws {
        let container = try ModelContainer(for: CollectionStorageModelSchema.full,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) }
        let filename = try XCTUnwrap(CollectionArtworkStore.save(try XCTUnwrap(image.pngData())))
        defer { CollectionArtworkStore.remove(filename: filename) }
        let support = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(-3 * 24 * 60 * 60)],
            ofItemAtPath: support.appendingPathComponent("CollectionArtwork/\(filename)").path)
        XCTAssertTrue(CollectionArtworkStore.agedFilenames(olderThan: .now.addingTimeInterval(-24 * 60 * 60)).contains(filename))

        try await CollectionStorageBootstrap.runArtworkOrphanSweep(
            container: container, preservesFiles: true, shouldContinue: { true })
        XCTAssertNotNil(CollectionArtworkStore.image(filename: filename))
    }
}
