import Foundation
import os

actor MagicCatalogCoordinator {
    private static let logger = Logger(
        subsystem: "com.scan-stash.TradingCardScanner",
        category: "magicCatalogCoordinator"
    )

    struct ActivationEvent: Sendable {
        let revision: Int
        let previousRevision: Int?
        let registry: MagicCatalogRegistry
        let scannerProjectionChanged: Bool
        let browseProjectionChanged: Bool
        let routingProjectionChanged: Bool
    }

    enum LocalShadowError: Error, Equatable {
        case rejected(String)
    }

    enum RefreshResult: Sendable {
        case activated(ActivationEvent)
        case validated(revision: Int)
        case notModified
        case skippedLegacyLive
        case rejected(Error)
    }

    private let store: MagicCatalogReleaseStore
    private let client: MagicCatalogUpdateClient
    private let keys: [MagicCatalogSignatureVerifier.PinnedKey]
    private let rolloutMode: MagicCatalogRolloutMode
    private var activeRegistry: MagicCatalogRegistry
    private var activeRevision: Int?
    private var didPerformInitialLoad = false
    private var initialLoadTask: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<ActivationEvent>.Continuation] = [:]
    private var parity = MagicCatalogParityLedger()
    private let makeLocalCatalog: (@Sendable () -> MagicCatalogV2Coordinator?)?
    private var localCatalogTask: Task<MagicCatalogV2Coordinator?, Never>?
    private var collectionAcceptance: (@Sendable (MagicCatalogV2) async -> Bool)?

    init(
        store: MagicCatalogReleaseStore = MagicCatalogReleaseStore(),
        client: MagicCatalogUpdateClient = MagicCatalogUpdateClient(),
        keys: [MagicCatalogSignatureVerifier.PinnedKey] = MagicCatalogSignatureVerifier.pinnedKeys,
        rolloutMode: MagicCatalogRolloutMode = .configured,
        localCatalog: (@Sendable () -> MagicCatalogV2Coordinator?)? = nil
    ) {
        self.store = store
        self.client = client
        self.keys = keys
        self.rolloutMode = rolloutMode
        self.activeRegistry = MagicCatalogRegistry.bundledSeed
        // Shadow compares with a local catalog and authority answers from one
        // (D8). Legacy live never builds one.
        self.makeLocalCatalog = rolloutMode == .legacyLive ? nil : localCatalog
    }

    /// Whether shadow mode runs with Magic v2 on, even if its seed failed to
    /// load. Shadow then never falls back to the unhosted v1 release.
    nonisolated var isLocalShadowConfigured: Bool { rolloutMode == .remoteValidationOnly && makeLocalCatalog != nil }

    /// Whether authority mode answers Browse from the local v2 catalog (PR 4.7).
    /// Scan keeps the v1 registry until PR 4.8.
    nonisolated var usesLocalAuthority: Bool { rolloutMode == .remoteAuthority && makeLocalCatalog != nil }

    /// The local v2 catalog that shadow mode compares with live Scryfall, or
    /// nil outside shadow or when its seed did not load.
    func localShadow() async -> MagicCatalogV2Coordinator? {
        guard isLocalShadowConfigured else { return nil }
        return await localCatalogCoordinator()
    }

    /// The catalog local authority answers from, or nil outside it or when its
    /// seed did not load. Until the collection binds, this is the bundled seed
    /// or the revision the collection last accepted.
    func localAuthorityCatalog() async -> MagicCatalogV2? {
        guard usesLocalAuthority, let local = await localCatalogCoordinator() else { return nil }
        return await local.catalog()
    }

    /// Built once, on first use, off this actor: inflating the seed must not
    /// hold up rollout-mode or registry reads from scan and Browse. Concurrent
    /// callers share one build.
    private func localCatalogCoordinator() async -> MagicCatalogV2Coordinator? {
        guard let makeLocalCatalog else { return nil }
        if let localCatalogTask { return await localCatalogTask.value }
        // Every caller waits for the same build, which is bound to the
        // collection (when one is) before anyone can refresh through it.
        let task = Task { () -> MagicCatalogV2Coordinator? in
            let local = await Task.detached(priority: .utility) { makeLocalCatalog() }.value
            if let local, let acceptance = self.collectionAcceptance { await local.bind(acceptRevision: acceptance) }
            return local
        }
        localCatalogTask = task
        return await task.value
    }

    /// Local authority activates a hosted revision only once the open
    /// collection accepts it. A revision never rewrites a collection row (see
    /// the plan's "Removed and merged printings"), and Magic installs no price
    /// authority (D9), so acceptance only needs the bound collection to still be
    /// the current one. Binding never builds the local catalog: it is handed
    /// over when the catalog is first built, so launch does not inflate the seed.
    func bindCollection(isCurrent: @escaping @MainActor @Sendable () -> Bool) {
        guard usesLocalAuthority else { return }
        let acceptance: @Sendable (MagicCatalogV2) async -> Bool = { _ in await isCurrent() }
        collectionAcceptance = acceptance
        guard let localCatalogTask else { return }
        Task { if let local = await localCatalogTask.value { await local.bind(acceptRevision: acceptance) } }
    }

    /// The projections shadow mode compares with live answers: the local v2
    /// catalog's when it runs, otherwise the active v1 registry.
    func parityRegistry() async -> MagicCatalogRegistry {
        if let shadow = await localShadow() { return await shadow.catalog().registry }
        return activeRegistry
    }

    var registry: MagicCatalogRegistry { activeRegistry }
    var revision: Int? { activeRevision }
    var currentRolloutMode: MagicCatalogRolloutMode { rolloutMode }
    var parityLedger: MagicCatalogParityLedger { parity }

    func activationEvents() -> AsyncStream<ActivationEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: ActivationEvent.self)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id: id) }
        }
        continuations[id] = continuation
        return stream
    }

    func loadPersistedOrBundled() async {
        if let initialLoadTask {
            await initialLoadTask.value
            return
        }
        guard !didPerformInitialLoad else { return }
        let task = Task { await self.performInitialLoad() }
        initialLoadTask = task
        await task.value
        initialLoadTask = nil
    }

    private func performInitialLoad() async {
        didPerformInitialLoad = true
        guard rolloutMode == .remoteAuthority else {
            activeRegistry = store.recoverFromBundledSeed()
            activeRevision = nil
            return
        }
        await store.load(keys: keys)
        if let stored = await store.activeRelease {
            guard activeRevision.map({ stored.release.revision > $0 }) ?? true else { return }
            activeRegistry = stored.registry
            activeRevision = stored.release.revision
            await client.useVerifiedETag(for: stored.envelope, from: store.pointerETagURL)
            Self.logger.info("Loaded persisted Magic catalog revision \(self.activeRevision ?? 0)")
        } else if activeRevision == nil {
            activeRegistry = store.recoverFromBundledSeed()
            activeRevision = nil
            Self.logger.info("Using bundled Magic catalog seed")
        }
    }

    func refresh() async -> RefreshResult {
        await loadPersistedOrBundled()
        guard rolloutMode != .legacyLive else { return .skippedLegacyLive }
        // With Magic v2 on, shadow and authority follow the v2 channel instead
        // of the v1 set release, which was never hosted. A seed that failed to
        // load was already logged; asking for v1 would only add a failing
        // request. Authority downloads nothing until the collection binds.
        if makeLocalCatalog != nil {
            guard let local = await localCatalogCoordinator() else { return .notModified }
            switch await local.refresh() {
            case let .activated(revision, _), let .alreadyCurrent(revision), let .shadowValidated(revision):
                return .validated(revision: revision)
            case let .rejected(reason):
                Self.logger.warning("Magic v2 refresh rejected: \(reason, privacy: .public)")
                return .rejected(LocalShadowError.rejected(reason))
            case .disabled, .throttled, .notModified, .pendingActivation:
                return .notModified
            }
        }
        let fetched: MagicCatalogUpdateClient.FetchResult
        do {
            fetched = try await client.fetch()
        } catch {
            Self.logger.warning("Magic catalog fetch failed: \(error)")
            return .rejected(error)
        }
        switch fetched {
        case .notModified:
            return .notModified
        case .fetched(let envelope):
            let result: RefreshResult
            if rolloutMode == .remoteValidationOnly {
                result = await validateAndDiscard(envelope)
            } else {
                result = await activateEnvelope(envelope)
            }
            if case .rejected = result {
                await client.resetConditionalState()
            } else if rolloutMode == .remoteAuthority, let stored = await store.activeRelease,
                      stored.release.revision == activeRevision, stored.envelope == envelope {
                await client.rememberVerifiedETag(for: envelope, at: store.pointerETagURL)
            }
            return result
        }
    }

    func activateEnvelope(_ envelope: MagicCatalogReleaseEnvelope) async -> RefreshResult {
        await loadPersistedOrBundled()
        let verified: MagicCatalogRelease
        do {
            verified = try MagicCatalogSignatureVerifier.verify(
                envelope: envelope,
                currentRevision: nil,
                keys: keys
            )
        } catch {
            Self.logger.warning("Magic catalog verification failed: \(error)")
            return .rejected(error)
        }

        if let currentRevision = activeRevision {
            if verified.revision < currentRevision {
                return .rejected(
                    MagicCatalogSignatureVerifier.VerificationError.revisionNotMonotonic(
                        received: verified.revision,
                        current: currentRevision
                    )
                )
            }
            if verified.revision == currentRevision {
                guard let stored = await store.activeRelease,
                      stored.envelope == envelope else {
                    return .rejected(
                        MagicCatalogSignatureVerifier.VerificationError.revisionNotMonotonic(
                            received: verified.revision,
                            current: currentRevision
                        )
                    )
                }
                return .notModified
            }
        }

        let nextRegistry = MagicCatalogRegistry(release: verified)

        let activation: MagicCatalogReleaseStore.ActivationResult
        do {
            activation = try await store.activate(
                envelope: envelope,
                release: verified,
                registry: nextRegistry
            )
        } catch {
            return .rejected(error)
        }

        guard case .activated = activation else { return .notModified }
        guard activeRevision.map({ verified.revision > $0 }) ?? true else { return .notModified }

        // Another activation may have completed while the store was awaited.
        // Compare the projections that are actually being replaced now.
        let oldScanner = Dictionary(
            activeRegistry.scannerDefinitions.map { ($0.code.lowercased(), $0.printedSize) },
            uniquingKeysWith: { first, _ in first }
        )
        let newScanner = Dictionary(
            nextRegistry.scannerDefinitions.map { ($0.code.lowercased(), $0.printedSize) },
            uniquingKeysWith: { first, _ in first }
        )
        let oldBrowse = Set(activeRegistry.browseSets)
        let newBrowse = Set(nextRegistry.browseSets)
        let oldRouting = routingProjection(activeRegistry)
        let newRouting = routingProjection(nextRegistry)
        let previousRevision = activeRevision
        activeRegistry = nextRegistry
        activeRevision = verified.revision
        let event = ActivationEvent(
            revision: verified.revision,
            previousRevision: previousRevision,
            registry: nextRegistry,
            scannerProjectionChanged: oldScanner != newScanner,
            browseProjectionChanged: oldBrowse != newBrowse,
            routingProjectionChanged: oldRouting != newRouting
        )
        for continuation in continuations.values { continuation.yield(event) }
        return .activated(event)
    }

    func recordLegacyParity(
        _ mismatches: [MagicCatalogParityMismatch],
        comparing surfaces: Set<MagicCatalogParitySurface> = [.scanner, .browse, .routing]
    ) {
        guard rolloutMode == .remoteValidationOnly else { return }
        parity.record(mismatches, comparing: surfaces)
        if !mismatches.isEmpty {
            Self.logger.warning("Magic legacy parity mismatches: \(mismatches.map(\.details).joined(separator: "; "))")
        }
    }

    /// Shadow mode: checks that printings a live answer already returned (a
    /// Browse card page or search results) are in the local catalog under the
    /// same set. Reads only the local catalog; never fetches.
    func compareLivePrintings(_ printings: [(id: String, setCode: String)], on surface: MagicCatalogParitySurface) async {
        guard !printings.isEmpty, let shadow = await localShadow() else { return }
        let catalog = await shadow.catalog()
        var missing: [String] = []
        for printing in printings {
            let setCode = printing.setCode.lowercased()
            do {
                if try await catalog.card(id: printing.id, inSet: setCode) == nil { missing.append("\(setCode)/\(printing.id)") }
            } catch {
                missing.append("\(setCode)/\(printing.id) unreadable")
            }
        }
        let details = "\(missing.count) of \(printings.count) live printings missing locally: "
            + missing.prefix(3).joined(separator: ", ")
        recordLegacyParity(missing.isEmpty ? [] : [.init(surface: surface, details: details)], comparing: [surface])
    }

    /// Shadow mode: checks that the local catalog resolves a scanned set and
    /// collector number to the printing live Scryfall returned, as local scan
    /// will (PR 4.8). Reads only the local catalog; never fetches.
    func compareScanResolution(setCode: String, collectorNumber: String, liveID: String) async {
        guard let shadow = await localShadow() else { return }
        let catalog = await shadow.catalog()
        let setCode = setCode.lowercased()
        let local: [String]
        do {
            local = try await catalog.cards(inSet: setCode, collectorNumber: collectorNumber).map { $0.id.lowercased() }
        } catch {
            local = ["unreadable"]
        }
        let matches = local.contains(liveID.lowercased())
        let details = "\(setCode) #\(collectorNumber): live \(liveID.lowercased()), local "
            + (local.isEmpty ? "none" : local.joined(separator: ", "))
        recordLegacyParity(matches ? [] : [.init(surface: .scanResolution, details: details)], comparing: [.scanResolution])
    }

    #if DEBUG
    func overrideRegistry(_ registry: MagicCatalogRegistry, revision: Int?) {
        activeRegistry = registry
        activeRevision = revision
        didPerformInitialLoad = true
    }
    #endif

    private func validateAndDiscard(_ envelope: MagicCatalogReleaseEnvelope) async -> RefreshResult {
        do {
            let release = try MagicCatalogSignatureVerifier.verify(
                envelope: envelope,
                currentRevision: nil,
                keys: keys
            )
            return .validated(revision: release.revision)
        } catch {
            return .rejected(error)
        }
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func routingProjection(_ registry: MagicCatalogRegistry) -> Set<String> {
        Set(registry.childSetsByParentCode.flatMap { parent, children in
            children.compactMap { child in
                guard let kind = child.routingKind else { return nil }
                return "\(parent)|\(child.code.lowercased())|\(kind.rawValue)"
            }
        })
    }
}
