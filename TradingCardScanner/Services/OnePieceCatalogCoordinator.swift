import Foundation
import OnePieceCatalogCore

/// Catalog activation owns one immutable registry generation. A successful
/// durable transaction precedes every event; failed updates retain its snapshot.
actor OnePieceCatalogCoordinator {
    struct ActivationEvent: Sendable {
        let registry: OnePieceCatalogRegistry
        let revision: Int
        let previousRevision: Int?
        let recognitionVocabularyChanged: Bool
    }
    enum ActivationResult: Sendable {
        case activated(ActivationEvent)
        case notModified
        case rejected(Error)
    }
    enum RefreshResult: Sendable {
        case disabled, notModified, validated(Int)
        case activation(ActivationResult)
        case rejected(Error)
    }
    private let store: OnePieceCatalogReleaseStore
    private let client: (any OnePieceCatalogUpdateFetching)?
    private let rolloutMode: OnePieceCatalogRolloutMode
    private var refreshTask: Task<RefreshResult, Never>?
    private var didAttemptLaunchRefresh = false
    private var activeRegistry: OnePieceCatalogRegistry?
    // Shared by current-snapshot requests and activation-stream publication.
    private var cachedSnapshot: GameCatalogSnapshot?
    private var didLoad = false
    private var loadingTask: Task<OnePieceCatalogReleaseStore.StoredRelease?, Never>?
    private var continuations: [UUID: AsyncStream<ActivationEvent>.Continuation] = [:]
    /// Generation accepted by collection authority, read by static adapters.
    nonisolated let active: OnePieceActiveCatalog?
    private var acceptanceTask: Task<Void, Never>?
    private var acceptanceTaskBinding: UInt64 = 0

    init(store: OnePieceCatalogReleaseStore, client: (any OnePieceCatalogUpdateFetching)? = nil,
         rolloutMode: OnePieceCatalogRolloutMode = .disabled, active: OnePieceActiveCatalog? = nil) {
        self.store = store; self.client = client; self.rolloutMode = rolloutMode; self.active = active
    }

    static func makeSnapshot(_ registry: OnePieceCatalogRegistry) -> GameCatalogSnapshot {
        GameCatalogSnapshot(revision: registry.verifiedRelease.release.revision,
            catalog: OnePieceCatalogAdapter(registry: registry),
            recognizer: OnePieceRecognitionAdapter(profile: .init(registry: registry)),
            variantPolicy: OnePieceVariantPolicy(registry: registry), browse: OnePieceBrowseAdapter(registry: registry),
            importer: OnePieceImportAdapter(registry: registry),
            priceAuthority: OnePiecePriceAdapter.priceAuthority(registry))
    }

    /// Static adapters follow only snapshots this container's collection
    /// authority accepted, never a loaded or activated release ahead of it.
    func bindAuthorizedSource(_ source: CollectionAuthorizedActivationSource) async {
        guard let active else { return }
        acceptanceTask?.cancel()
        acceptanceTask = nil
        let binding = active.beginBinding()
        // Installation is part of acceptance itself, whichever path accepts:
        // the activation stream, a launch bind or a consumer's current read.
        await source.observeAcceptance(binding: binding) { _ = active.install($0, binding: binding) }
        #if DEBUG
        await bindSuspensionForTesting?(binding)
        #endif
        // A newer binding began while this one was suspended. It owns the
        // listener; this one must neither replace nor outlive it.
        guard active.isCurrentBinding(binding) else { return }
        // Keeps later activations flowing through acceptance even when no UI
        // consumer subscribes; each one installs as its acceptance commits.
        acceptanceTask = Task {
            let accepted = await source.activationSnapshots()
            _ = await source.currentSnapshot()
            for await _ in accepted { if Task.isCancelled { break } }
        }
        acceptanceTaskBinding = binding
    }

    #if DEBUG
    private var bindSuspensionForTesting: (@Sendable (UInt64) async -> Void)?
    func setBindSuspensionForTesting(_ hook: (@Sendable (UInt64) async -> Void)?) { bindSuspensionForTesting = hook }
    /// The binding whose listener the coordinator owns, and that listener.
    var acceptanceListenerForTesting: (binding: UInt64, task: Task<Void, Never>)? {
        acceptanceTask.map { (acceptanceTaskBinding, $0) }
    }
    #endif

    /// Obsolete decoded releases stay verified on disk for recovery.
    private func releaseSupersededReleases() async {
        await store.releaseSupersededReleases()
    }
    var registry: OnePieceCatalogRegistry? { activeRegistry }
    var revision: Int? { activeRegistry?.verifiedRelease.release.revision }

    func snapshot(_ registry: OnePieceCatalogRegistry) -> GameCatalogSnapshot {
        if let cachedSnapshot, cachedSnapshot.catalog.generation == registry.generation {
            return cachedSnapshot
        }
        // Reuse the seed's adapters when the bundled release stays active.
        let seeded = active?.current.snapshot
        let snapshot = seeded.flatMap { $0.catalog.generation == registry.generation ? $0 : nil }
            ?? Self.makeSnapshot(registry)
        // A buffered older event must not evict the current generation's cache.
        if cachedSnapshot.map({ snapshot.revision >= $0.revision }) ?? true {
            cachedSnapshot = snapshot
        }
        return snapshot
    }

    func refreshAtLaunch() async {
        guard !didAttemptLaunchRefresh else { return }
        didAttemptLaunchRefresh = true
        _ = await refresh()
    }

    func refresh(now: Date = .now) async -> RefreshResult {
        guard rolloutMode != .disabled, let client else { return .disabled }
        if let refreshTask { return await refreshTask.value }
        let task = Task { await self.fetchAndActivate(client, now: now) }
        refreshTask = task
        let result = await task.value
        refreshTask = nil
        return result
    }

    private func fetchAndActivate(_ client: any OnePieceCatalogUpdateFetching, now: Date) async -> RefreshResult {
        await loadPersistedOrBundled(now: now)
        if rolloutMode == .remoteAuthority {
            let current = await store.activeRelease
            await client.useVerifiedEnvelope(current.flatMap { now >= $0.release.verifiedAt ? $0.envelope : nil })
        }
        do {
            switch try await client.fetch() {
            case .notModified:
                guard rolloutMode == .remoteValidationOnly || activeRegistry != nil else {
                    throw SignedCatalogUpdateError.unexpectedNotModified
                }
                return .notModified
            case let .fetched(envelope):
                if rolloutMode == .remoteValidationOnly {
                    return .validated(try await store.validateEnvelope(envelope, now: now))
                }
                let result = await activateEnvelope(envelope, now: now)
                if case let .rejected(error) = result { throw error }
                if await store.isActive(envelope) {
                    await client.rememberVerifiedEnvelope(envelope)
                }
                return .activation(result)
            }
        } catch {
            await client.resetConditionalState()
            return .rejected(error)
        }
    }

    func activationEvents() -> AsyncStream<ActivationEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: ActivationEvent.self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        continuations[id] = continuation
        return stream
    }

    func loadPersistedOrBundled(now: Date = .now) async {
        guard !didLoad else { return }
        let task: Task<OnePieceCatalogReleaseStore.StoredRelease?, Never>
        if let loadingTask { task = loadingTask }
        else {
            task = Task { [store] in
                await store.load(now: now)
                return await store.activeRelease
            }
            loadingTask = task
        }
        if let stored = await task.value,
           revision.map({ stored.release.release.revision > $0 }) ?? true {
            activeRegistry = stored.registry
        }
        didLoad = true
        loadingTask = nil
        await releaseSupersededReleases()
    }

    func activateEnvelope(_ envelope: OnePieceCatalogReleaseEnvelope, now: Date = .now) async -> ActivationResult {
        await loadPersistedOrBundled(now: now)
        do {
            let activation = try await store.activate(envelope, now: now)
            guard case .activated = activation, let stored = await store.activeRelease else { return .notModified }
            // Install the actual durable head after the await. A concurrent
            // higher revision cannot be overwritten by this caller's candidate.
            let next = stored.registry
            guard revision.map({ next.verifiedRelease.release.revision > $0 }) ?? true else { return .notModified }
            let oldPrefixes = activeRegistry?.recognitionPrefixes ?? []
            let newPrefixes = next.recognitionPrefixes
            let event = ActivationEvent(registry: next, revision: next.verifiedRelease.release.revision,
                previousRevision: revision, recognitionVocabularyChanged: oldPrefixes != newPrefixes)
            activeRegistry = next
            await releaseSupersededReleases()
            for continuation in continuations.values { continuation.yield(event) }
            return .activated(event)
        } catch { return .rejected(error) }
    }

    private func removeContinuation(_ id: UUID) { continuations.removeValue(forKey: id) }
}
