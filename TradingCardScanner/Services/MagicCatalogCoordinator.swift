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
        case rejected(Error)
    }

    private var activeRegistry: MagicCatalogRegistry
    private var activeRevision: Int?
    private var didPerformInitialLoad = false
    private var initialLoadTask: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<ActivationEvent>.Continuation] = [:]
    private let makeLocalCatalog: (@Sendable () -> MagicCatalogV2Coordinator?)?
    private var localCatalogTask: Task<MagicCatalogV2Coordinator?, Never>?
    private var collectionAcceptance: (@Sendable (MagicCatalogV2) async -> Bool)?
    private var didBindLocalCatalog = false
    private var pendingLaunchRefreshAfterBind = false
    private var localAuthorityEventTask: Task<Void, Never>?
    private var lastActivationEvent: ActivationEvent?

    deinit {
        localAuthorityEventTask?.cancel()
    }

    /// Magic answers from the signed v2 catalog (D3). Without one, for
    /// example when Magic v2 is off or its seed failed to load, the bundled
    /// set metadata stands in.
    init(localCatalog: (@Sendable () -> MagicCatalogV2Coordinator?)? = nil) {
        self.activeRegistry = .bundledSeed
        self.makeLocalCatalog = localCatalog
    }

    /// Whether Browse (PR 4.7) and scan (PR 4.8) answer from the local v2 catalog.
    nonisolated var usesLocalAuthority: Bool { makeLocalCatalog != nil }

    /// The catalog local authority answers from, or nil outside it or when its
    /// seed did not load. Until the collection binds, this is the bundled seed
    /// or the revision the collection last accepted.
    func localAuthorityCatalog() async -> MagicCatalogV2? {
        guard usesLocalAuthority, let local = await localCatalogCoordinator() else { return nil }
        return await local.catalog()
    }

    private func acceptsCollectionRevision(_ catalog: MagicCatalogV2) async -> Bool {
        guard let collectionAcceptance else { return false }
        return await collectionAcceptance(catalog)
    }

    private func startLocalAuthorityListener(stream: AsyncStream<MagicCatalogV2>) {
        localAuthorityEventTask?.cancel()
        localAuthorityEventTask = Task { [weak self] in
            for await catalog in stream {
                guard !Task.isCancelled else { return }
                await self?.applyLocalAuthorityCatalog(catalog)
            }
        }
    }

    private func applyLocalAuthorityCatalog(_ catalog: MagicCatalogV2) {
        guard usesLocalAuthority else { return }
        _ = publishActivatedRegistry(catalog.registry, revision: catalog.manifest.payload.revision)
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
            if let local, self.usesLocalAuthority {
                let stream = await local.activations()
                self.startLocalAuthorityListener(stream: stream)
                if self.collectionAcceptance != nil, !self.didBindLocalCatalog {
                    self.didBindLocalCatalog = true
                    await local.bind { [weak self] catalog in
                        await self?.acceptsCollectionRevision(catalog) ?? false
                    }
                }
            }
            return local
        }
        localCatalogTask = task
        return await task.value
    }

    /// Local authority activates a hosted revision only once the open
    /// collection accepts it. A revision never rewrites a collection row (see
    /// the plan's "Removed and merged printings"), and Magic installs no price
    /// authority (D9), so acceptance only needs the bound collection to still be
    /// the current one. Binding never builds the local catalog when not yet
    /// constructed, so launch does not inflate the seed.
    func bindCollection(isCurrent: @escaping @MainActor @Sendable () -> Bool,
                        storageIsCurrent: @escaping StorageGenerationContinuation = { true }) async {
        guard usesLocalAuthority, storageIsCurrent() else { return }
        collectionAcceptance = { _ in await isCurrent() }
        if let localCatalogTask, !didBindLocalCatalog, let local = await localCatalogTask.value {
            if !didBindLocalCatalog {
                didBindLocalCatalog = true
                await local.bind { [weak self] catalog in
                    await self?.acceptsCollectionRevision(catalog) ?? false
                }
            }
        }
        if pendingLaunchRefreshAfterBind {
            pendingLaunchRefreshAfterBind = false
            Task { await self.refreshAtLaunch() }
        }
    }

    var registry: MagicCatalogRegistry { activeRegistry }
    var revision: Int? { activeRevision }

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
        if let catalog = await localAuthorityCatalog() {
            let revision = catalog.manifest.payload.revision
            if activeRevision.map({ revision > $0 }) ?? true {
                activeRegistry = catalog.registry
                activeRevision = revision
            }
            Self.logger.info("Loaded Magic v2 catalog revision \(revision)")
        } else {
            activeRegistry = .bundledSeed
            activeRevision = nil
            Self.logger.info("Using bundled Magic set metadata fallback")
        }
    }

    func refresh() async -> RefreshResult {
        if usesLocalAuthority && collectionAcceptance == nil {
            pendingLaunchRefreshAfterBind = true
            return .notModified
        }
        await loadPersistedOrBundled()
        // A seed that failed to load was already logged. Authority downloads
        // nothing until the collection binds.
        guard let local = await localCatalogCoordinator() else { return .notModified }
        return await mapLocalRefreshResult(await local.refresh(), from: local)
    }

    func refreshAtLaunch() async {
        guard makeLocalCatalog != nil else { return }
        if usesLocalAuthority && collectionAcceptance == nil {
            pendingLaunchRefreshAfterBind = true
            return
        }
        await loadPersistedOrBundled()
        guard let local = await localCatalogCoordinator() else { return }
        _ = await mapLocalRefreshResult(await local.refreshAtLaunch(), from: local)
    }

    func refreshOnForeground() async {
        guard makeLocalCatalog != nil else { return }
        if usesLocalAuthority && collectionAcceptance == nil { return }
        await loadPersistedOrBundled()
        guard let local = await localCatalogCoordinator() else { return }
        _ = await mapLocalRefreshResult(await local.refreshOnForeground(), from: local)
    }

    @discardableResult
    func reconcilePendingActivation() async -> RefreshResult {
        guard makeLocalCatalog != nil else { return .notModified }
        if usesLocalAuthority && collectionAcceptance == nil { return .notModified }
        await loadPersistedOrBundled()
        guard let local = await localCatalogCoordinator() else { return .notModified }
        return await mapLocalRefreshResult(await local.reconcilePendingActivation(), from: local)
    }

    private func mapLocalRefreshResult(
        _ result: CatalogChannelRefreshResult,
        from local: MagicCatalogV2Coordinator
    ) async -> RefreshResult {
        switch result {
        case let .activated(revision, _):
            let catalog = await local.catalog()
            let catalogRevision = catalog.manifest.payload.revision
            if let event = publishActivatedRegistry(catalog.registry, revision: catalogRevision) {
                return .activated(event)
            }
            if let event = lastActivationEvent, event.revision == revision {
                return .activated(event)
            }
            return .validated(revision: revision)
        case let .alreadyCurrent(revision), let .shadowValidated(revision):
            return .validated(revision: revision)
        case let .rejected(reason):
            Self.logger.warning("Magic v2 refresh rejected: \(reason, privacy: .public)")
            return .rejected(LocalShadowError.rejected(reason))
        case .disabled, .throttled, .notModified, .pendingActivation:
            return .notModified
        }
    }

    private func publishActivatedRegistry(
        _ nextRegistry: MagicCatalogRegistry,
        revision: Int
    ) -> ActivationEvent? {
        guard activeRevision.map({ revision > $0 }) ?? true else { return nil }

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
        activeRevision = revision
        let event = ActivationEvent(
            revision: revision,
            previousRevision: previousRevision,
            registry: nextRegistry,
            scannerProjectionChanged: oldScanner != newScanner,
            browseProjectionChanged: oldBrowse != newBrowse,
            routingProjectionChanged: oldRouting != newRouting
        )
        lastActivationEvent = event
        for continuation in continuations.values { continuation.yield(event) }
        return event
    }

    #if DEBUG
    func overrideRegistry(_ registry: MagicCatalogRegistry, revision: Int?) {
        activeRegistry = registry
        activeRevision = revision
        didPerformInitialLoad = true
    }
    #endif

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
