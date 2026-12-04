import Foundation
import SwiftData
import os

/// The signed release packaged with the app and its published checklist.
/// Offline first launches start from it instead of the much older compiled
/// seed. It is installed through the same signature, checklist digest and
/// two-slot activation checks as a downloaded release.
struct PokemonBundledCatalogRelease: Sendable {
    let envelopeURL: URL
    let checklistURL: URL?

    static func packaged(in bundle: Bundle = .main) -> Self? {
        guard let envelope = bundle.url(forResource: "catalog-release", withExtension: "json",
                                        subdirectory: "PokemonCatalogRelease") else { return nil }
        return .init(envelopeURL: envelope,
                     checklistURL: bundle.url(forResource: "pokemon-catalog-snapshot", withExtension: "json",
                                              subdirectory: "PokemonCatalogRelease"))
    }
}

actor PokemonCatalogCoordinator {
    private static let logger = Logger(
        subsystem: "com.scan-stash.TradingCardScanner",
        category: "pokemonCatalogCoordinator"
    )

    // MARK: - Activation event

    struct ActivationEvent: Sendable {
        let revision: Int
        let previousRevision: Int?
        let registry: PokemonCatalogRegistry
        let marketMappings: PokemonMarketMappingTable
        let marketMappingsChanged: Bool
        let changedOfficialCountSetIDs: Set<String>
        let contentChangedProviderSetIDs: Set<String>
    }

    // MARK: - Dependencies

    private let store: PokemonCatalogReleaseStore
    private let checklistStore: PokemonChecklistStore
    private let client: PokemonCatalogUpdateClient
    private let keys: [PokemonCatalogSignatureVerifier.PinnedKey]
    private let rolloutMode: PokemonCatalogRolloutMode
    private let diagnostics: PokemonCatalogRolloutDiagnostics
    private let bundledRelease: PokemonBundledCatalogRelease?
    private let now: @Sendable () -> Date

    // MARK: - State

    private struct CatalogSnapshotState: Sendable {
        var registry: PokemonCatalogRegistry
        var marketMappings: PokemonMarketMappingTable
    }

    private final class AuthorityBinding: @unchecked Sendable {
        weak var container: ModelContainer?
        let isCurrent: @Sendable () -> Bool

        init(container: ModelContainer, isCurrent: @escaping @Sendable () -> Bool) {
            self.container = container
            self.isCurrent = isCurrent
        }
    }

    private nonisolated let registrySnapshot = OSAllocatedUnfairLock(
        initialState: CatalogSnapshotState(registry: .bundledSeed, marketMappings: .empty)
    )
    private var activeRegistry: PokemonCatalogRegistry {
        registrySnapshot.withLock { $0.registry }
    }
    nonisolated var marketMappingsSnapshot: PokemonMarketMappingTable {
        registrySnapshot.withLock { $0.marketMappings }
    }
    private var authorityBinding: AuthorityBinding?
    private var isPublishing = false
    private var publicationWaiters: [CheckedContinuation<Void, Never>] = []
    private var activeRevision: Int?
    private var continuations: [UUID: AsyncStream<ActivationEvent>.Continuation] = [:]
    private var didPerformInitialLoad = false
    private var initialLoadTask: Task<Void, Never>?
    private var automaticRefreshTask: Task<RefreshResult, Never>?
    private var automaticRefreshRetryAfter: Date?
    static let automaticRefreshFailureCooldown: TimeInterval = 5 * 60

    // MARK: - Init

    init(
        store: PokemonCatalogReleaseStore = PokemonCatalogReleaseStore(),
        checklistStore: PokemonChecklistStore = .shared,
        client: PokemonCatalogUpdateClient = PokemonCatalogUpdateClient(),
        keys: [PokemonCatalogSignatureVerifier.PinnedKey] = PokemonCatalogSignatureVerifier.pinnedKeys,
        rolloutMode: PokemonCatalogRolloutMode = .configured,
        diagnostics: PokemonCatalogRolloutDiagnostics = .shared,
        bundledRelease: PokemonBundledCatalogRelease? = nil,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.store = store
        self.checklistStore = checklistStore
        self.client = client
        self.keys = keys
        self.rolloutMode = rolloutMode
        self.diagnostics = diagnostics
        self.bundledRelease = bundledRelease
        self.now = now
        self.activeRevision = nil
    }

    // MARK: - Public interface

    var registry: PokemonCatalogRegistry { activeRegistry }
    var marketMappings: PokemonMarketMappingTable { marketMappingsSnapshot }
    var activeCatalog: (registry: PokemonCatalogRegistry, revision: Int?, marketMappings: PokemonMarketMappingTable) {
        (activeRegistry, activeRevision, marketMappingsSnapshot)
    }
    /// The active registry's revision, readable inside a serialized collection
    /// write. Unverified reports are stamped and re-checked against it.
    nonisolated var activeRevisionSnapshot: Int { registrySnapshot.withLock { $0.registry.revision } }

    private func setActiveSnapshot(registry: PokemonCatalogRegistry, marketMappings: PokemonMarketMappingTable) {
        registrySnapshot.withLock {
            $0 = CatalogSnapshotState(registry: registry, marketMappings: marketMappings)
        }
    }

    @discardableResult
    func bindPriceAuthority(
        to container: ModelContainer,
        installImmediately: Bool = true,
        isCurrent: @escaping @Sendable () -> Bool = { true }
    ) async -> GameCatalogPriceAuthority {
        await loadPersistedOrBundled()
        await beginPublication()
        defer { endPublication() }
        let authority = Self.buildPriceAuthority(for: marketMappingsSnapshot)
        if isCurrent() {
            authorityBinding = AuthorityBinding(container: container, isCurrent: isCurrent)
            CollectionStore.installPriceAuthority(authority, for: .pokemon, in: container)
            if installImmediately {
                do {
                    try Self.installPriceAuthority(authority, on: container, isCurrent: isCurrent)
                } catch {
                    Self.logger.error("Failed to install Pokémon price authority on bind: \(error)")
                }
            }
        }
        return authority
    }

    private func beginPublication() async {
        while isPublishing {
            await withCheckedContinuation { publicationWaiters.append($0) }
        }
        isPublishing = true
    }

    private func endPublication() {
        isPublishing = false
        let waiters = publicationWaiters
        publicationWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    nonisolated static func buildPriceAuthority(
        for signedMappings: PokemonMarketMappingTable
    ) -> GameCatalogPriceAuthority {
        PokemonPriceAdapter.priceAuthority(signedMappings: signedMappings)
    }

    nonisolated func acceptsAcquisition(_ card: TCGdexCard, automaticIdentifier: ScanIdentifier?) -> Bool {
        guard let captured = card.acquisitionCatalog else { return false }
        return registrySnapshot.withLock { snapshot in
            let registry = snapshot.registry
            let descriptor = registry.descriptor(forProviderSetID: card.set.id)
            guard descriptor == captured.descriptor(forProviderSetID: card.set.id),
                  registry.resolvedCardCacheFingerprint(forProviderSetID: card.set.id)
                    == captured.resolvedCardCacheFingerprint(forProviderSetID: card.set.id) else { return false }
            guard let automaticIdentifier else { return true }
            // The header and year only identify a family. Saving one Energy
            // type requires the user's explicit printing selection.
            guard automaticIdentifier.namespace != PokemonUnnumberedEnergyEvidence.namespace else { return false }
            switch automaticIdentifier.legacyIdentity {
            case let .pokemon(code, _, total, definition):
                return descriptor?.scanEnabled == true && descriptor?.recognitionKind == .expansion
                    && descriptor?.printedCode == code && descriptor?.officialCount == total
                    && descriptor?.providerSetID == definition.tcgdexSetID
            case let .pokemonPromo(prefix, _, definition):
                return descriptor?.scanEnabled == true && registry.pokemonPromoSetDefinition(forPrefix: prefix) == definition
            case let .pokemonEnergy(code, _, definition):
                return descriptor?.scanEnabled == true && registry.energyDefinition(forCode: code) == definition
            default:
                return true
            }
        }
    }

    var revision: Int? { activeRevision }

    var currentRolloutMode: PokemonCatalogRolloutMode { rolloutMode }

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

        let start = Date()
        let loadState = PerformanceSignpost.beginInterval(
            "pokemonCatalogLaunchLoad",
            id: PerformanceSignpost.makeID(),
            "mode=\(rolloutMode.rawValue)"
        )
        defer {
            PerformanceSignpost.endInterval(
                "pokemonCatalogLaunchLoad",
                loadState,
                "mode=\(rolloutMode.rawValue)"
            )
        }

        // During the measured rollout the bundled seed is the authority. Do
        // not even load a previously persisted remote release in this mode;
        // an install that was previously used with staging must still have
        // deterministic production behavior.
        guard rolloutMode == .remoteAuthority else {
            setActiveSnapshot(registry: store.recoverFromBundledSeed(), marketMappings: .empty)
            activeRevision = nil
            await diagnostics.recordLaunchLoad(
                mode: rolloutMode,
                duration: Date().timeIntervalSince(start),
                usedPersistedRelease: false
            )
            Self.logger.info("Using bundled seed registry in validation-only rollout mode")
            return
        }

        await store.load(keys: keys)
        let current = await store.activeRelease
        let previous = await store.previousRelease
        var usedPersistedRelease = false
        for stored in [current, previous].compactMap({ $0 }) {
            guard let staged = checklistStore.prepareSignedActivation(for: stored.release) else { continue }
            await checklistStore.publishSignedActivation(staged)
            let loadedMappings = PokemonMarketMappingTable(
                revision: stored.release.revision,
                digest: stored.release.marketMappingsSHA256,
                entries: staged.marketMappings
            )
            setActiveSnapshot(registry: stored.registry, marketMappings: loadedMappings)
            activeRevision = stored.release.revision
            usedPersistedRelease = true
            Self.logger.info("Loaded persisted registry revision \(self.activeRevision ?? 0)")
            break
        }
        if !usedPersistedRelease {
            setActiveSnapshot(registry: store.recoverFromBundledSeed(), marketMappings: .empty)
            activeRevision = nil
            Self.logger.info("Using bundled seed registry")
        }
        await installBundledReleaseIfNewer()
        if let stored = await store.activeRelease, stored.release.revision == activeRevision {
            await client.useVerifiedETag(for: stored.envelope, from: store.pointerETagURL)
        }
        await diagnostics.recordLaunchLoad(mode: rolloutMode, duration: Date().timeIntervalSince(start),
            usedPersistedRelease: usedPersistedRelease)
    }

    /// Activates the packaged signed release when nothing newer is persisted.
    /// A failure leaves the persisted release or compiled seed in place.
    private func installBundledReleaseIfNewer() async {
        guard let bundledRelease, !keys.isEmpty else { return }
        do {
            let data = try Data(contentsOf: bundledRelease.envelopeURL)
            let envelope = try JSONDecoder().decode(PokemonCatalogReleaseEnvelope.self, from: data)
            let verified = try verifyAndBuildRegistry(envelope)
            guard activeRevision.map({ verified.release.revision > $0 }) ?? true else { return }
            let checklistURL = bundledRelease.checklistURL
            let result = await activate(envelope: envelope, verified: verified) { release in
                guard let checklistURL else { throw PokemonChecklistError.malformedSnapshot }
                return try PokemonCatalogUpdateClient.snapshotPayload(from: Data(contentsOf: checklistURL), for: release)
            }
            if case .rejected(let error) = result {
                Self.logger.warning("Bundled catalog release was not installed: \(error)")
            }
        } catch {
            Self.logger.warning("Bundled catalog release was rejected: \(error)")
        }
    }

    enum RefreshResult: Sendable {
        case activated(ActivationEvent)
        case validated(PokemonCatalogRolloutValidation)
        case notModified
        case rejected(Error)
    }

    /// Share automatic checks across callers and wait five minutes after a
    /// failure. Direct `refresh()` calls remain available for an explicit retry.
    func refreshAutomatically() async -> RefreshResult? {
        if let automaticRefreshTask { return await automaticRefreshTask.value }
        if let automaticRefreshRetryAfter, now() < automaticRefreshRetryAfter { return nil }

        let task = Task { await self.refresh() }
        automaticRefreshTask = task
        let result = await task.value
        if case .rejected(let error) = result, !(error is CancellationError), !task.isCancelled {
            automaticRefreshRetryAfter = now().addingTimeInterval(Self.automaticRefreshFailureCooldown)
        } else {
            automaticRefreshRetryAfter = nil
        }
        automaticRefreshTask = nil
        return result
    }

    func refresh() async -> RefreshResult {
        await loadPersistedOrBundled()
        await diagnostics.recordRefreshStarted(mode: rolloutMode)

        guard !keys.isEmpty else {
            let error = PokemonCatalogSignatureVerifier.VerificationError.noPinnedKeysConfigured
            await diagnostics.recordRejection(error)
            Self.logger.error(
                "POKEMON_CATALOG_PINNED_KEYS is empty in mode \(self.rolloutMode.rawValue, privacy: .public); no release can be verified. Check the configuration's xcconfig."
            )
            return .rejected(error)
        }

        let fetchResult: PokemonCatalogUpdateClient.FetchResult
        do {
            fetchResult = try await client.fetch()
        } catch {
            if Task.isCancelled {
                await diagnostics.recordCancellation()
            } else {
                await diagnostics.recordRejection(error)
            }
            Self.logger.warning("Catalog fetch failed: \(error)")
            return .rejected(error)
        }

        switch fetchResult {
        case .notModified:
            return .notModified

        case .fetched(let envelope):
            let result: RefreshResult
            if rolloutMode == .remoteAuthority {
                result = await activateEnvelope(envelope)
            } else {
                result = await validateAndDiscard(envelope)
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

    func activateEnvelope(_ envelope: PokemonCatalogReleaseEnvelope) async -> RefreshResult {
        // Keep direct callers (including diagnostics and tests) on the same
        // persisted-state path as refresh(). Without this, activeRevision can
        // still be nil when the monotonicity check runs.
        await loadPersistedOrBundled()
        let activationState = PerformanceSignpost.beginInterval(
            "pokemonCatalogActivation",
            id: PerformanceSignpost.makeID(),
            "mode=\(rolloutMode.rawValue)"
        )
        defer {
            PerformanceSignpost.endInterval(
                "pokemonCatalogActivation",
                activationState,
                "mode=\(rolloutMode.rawValue)"
            )
        }
        let verified: (release: PokemonCatalogRelease, registry: PokemonCatalogRegistry)
        do {
            verified = try verifyAndBuildRegistry(envelope)
        } catch {
            await diagnostics.recordRejection(error)
            Self.logger.warning("Catalog verification failed: \(error)")
            return .rejected(error)
        }
        let client = client
        return await activate(envelope: envelope, verified: verified) { release in
            try await client.fetchSnapshotPayload(for: release)
        }
    }

    private func checkRevisionMonotonicity(
        envelope: PokemonCatalogReleaseEnvelope,
        release: PokemonCatalogRelease
    ) async -> RefreshResult? {
        guard let currentRevision = activeRevision else { return nil }
        if release.revision < currentRevision {
            let error = PokemonCatalogSignatureVerifier.VerificationError
                .revisionNotMonotonic(
                    received: release.revision,
                    current: currentRevision
                )
            await diagnostics.recordRejection(error)
            Self.logger.warning("Catalog verification failed: \(error)")
            return .rejected(error)
        }
        if release.revision == currentRevision {
            guard let stored = await store.activeRelease,
                  stored.envelope == envelope else {
                let error = PokemonCatalogSignatureVerifier.VerificationError
                    .revisionNotMonotonic(
                        received: release.revision,
                        current: currentRevision
                    )
                await diagnostics.recordRejection(error)
                Self.logger.warning(
                    "Catalog revision \(release.revision) conflicts with the persisted current revision"
                )
                return .rejected(error)
            }

            await diagnostics.recordNotModified()
            Self.logger.info("Catalog revision \(release.revision) is already current")
            return .notModified
        }
        return nil
    }

    private func activate(
        envelope: PokemonCatalogReleaseEnvelope,
        verified: (release: PokemonCatalogRelease, registry: PokemonCatalogRegistry),
        snapshotPayload: @Sendable (PokemonCatalogRelease) async throws -> PokemonCatalogUpdateClient.PokemonVerifiedSnapshotPayload
    ) async -> RefreshResult {
        let activationStart = Date()
        let release = verified.release
        let newRegistry = verified.registry
        if let early = await checkRevisionMonotonicity(envelope: envelope, release: release) {
            return early
        }

        do {
            if release.checklistInputSHA256 != nil {
                if !checklistStore.hasStagedSignedSnapshot(for: release) {
                    let payload = try await snapshotPayload(release)
                    let snapshot = try PokemonMasterSetChecklistBuilder.buildSigned(
                        payload.checklistInputs, registry: newRegistry, generatedAt: release.generatedAt)
                    try await checklistStore.stageSignedSnapshot(
                        snapshot,
                        marketMappings: payload.marketMappings,
                        for: release
                    )
                }
            } else if release.marketMappingsSHA256 != nil {
                throw PokemonChecklistError.malformedSnapshot
            }
            try Task.checkCancellation()
        } catch {
            await diagnostics.recordRejection(error)
            Self.logger.error("Failed to stage catalog snapshot for revision \(release.revision): \(error)")
            return .rejected(error)
        }

        await beginPublication()
        defer { endPublication() }

        if let raced = await checkRevisionMonotonicity(envelope: envelope, release: release) {
            return raced
        }

        guard let staged = checklistStore.prepareSignedActivation(for: release) else {
            let error = PokemonChecklistError.malformedSnapshot
            await diagnostics.recordRejection(error)
            Self.logger.error("Missing staged snapshot resources for revision \(release.revision)")
            return .rejected(error)
        }
        if Task.isCancelled {
            let error = CancellationError()
            await diagnostics.recordRejection(error)
            return .rejected(error)
        }

        let rev = release.revision
        let previousMappings = marketMappingsSnapshot
        let nextMappings = PokemonMarketMappingTable(
            revision: rev,
            digest: release.marketMappingsSHA256,
            entries: staged.marketMappings
        )
        let nextAuthority = Self.buildPriceAuthority(for: nextMappings)
        let binding = authorityBinding
        let result: PokemonCatalogReleaseStore.ActivationResult
        do {
            result = try await store.activate(
                envelope: envelope,
                release: release,
                registry: newRegistry,
                checklistStore: checklistStore
            ) { persist in
                try Task.checkCancellation()
                if let binding, let container = binding.container, binding.isCurrent() {
                    try Self.installPriceAuthority(nextAuthority, on: container,
                        isCurrent: binding.isCurrent, persist: persist)
                } else {
                    try persist()
                }
            }
        } catch {
            await diagnostics.recordRejection(error)
            Self.logger.error("Failed to commit catalog release and price authority: \(error)")
            return .rejected(error)
        }

        if case .alreadyCurrent = result {
            guard await store.activeRelease?.envelope == envelope else {
                await diagnostics.recordNotModified()
                return .notModified
            }
            // Launch may have fallen back while this release's resources were missing.
            do {
                if let binding, let container = binding.container, binding.isCurrent() {
                    try Self.installPriceAuthority(nextAuthority, on: container, isCurrent: binding.isCurrent)
                }
            } catch {
                await diagnostics.recordRejection(error)
                return .rejected(error)
            }
        }

        do {
            await checklistStore.publishSignedActivation(staged)
            let prev = activeRevision
            let changedCounts = officialCountChanges(
                from: activeRegistry,
                to: newRegistry,
                release: release
            )
            let changedContent = providerContentChanges(
                from: activeRegistry,
                release: release
            )
            let mappingsChanged = previousMappings.digest != nextMappings.digest
                || previousMappings.entries != nextMappings.entries
            setActiveSnapshot(registry: newRegistry, marketMappings: nextMappings)
            activeRevision = rev
            let event = ActivationEvent(
                revision: rev,
                previousRevision: prev,
                registry: newRegistry,
                marketMappings: nextMappings,
                marketMappingsChanged: mappingsChanged,
                changedOfficialCountSetIDs: changedCounts,
                contentChangedProviderSetIDs: changedContent
            )
            for (_, continuation) in continuations {
                continuation.yield(event)
            }
            if release.checklistInputSHA256 != nil {
                let previous = await store.previousRelease
                await checklistStore.removeStagedRevisions(olderThan: previous?.release.revision ?? rev)
            }
            Self.logger.info(
                "Activated catalog revision \(rev) (previous: \(prev.map(String.init) ?? "none"), changed counts: \(changedCounts.count), changed content: \(changedContent.count))"
            )
            await diagnostics.recordActivation(
                revision: rev,
                diskBytes: await store.diskUsageBytes(),
                memoryFootprintBytes: PokemonCatalogRolloutDiagnostics.currentMemoryFootprintBytes(),
                duration: Date().timeIntervalSince(activationStart)
            )
            return .activated(event)
        }
    }

    // MARK: - Consumer invalidation

    func invalidateConsumers(
        event: ActivationEvent,
        offline: PokemonOfflineCatalog,
        resolvedCache: ResolvedPokemonCardCache,
        browseCatalog: BrowseCatalog,
        checklistStore: PokemonChecklistStore
    ) async {
        await offline.updateRegistry(event.registry)
        await offline.invalidate()
        await resolvedCache.invalidateEntries(
            forSetIDs: event.changedOfficialCountSetIDs.union(
                event.contentChangedProviderSetIDs
            )
        )
        await browseCatalog.invalidateSetCache(for: .pokemon)
        await checklistStore.clearCursorForRegistryActivation()
    }

    // MARK: - Private

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func validateAndDiscard(
        _ envelope: PokemonCatalogReleaseEnvelope
    ) async -> RefreshResult {
        let validationStart = Date()
        let validationState = PerformanceSignpost.beginInterval(
            "pokemonCatalogValidation",
            id: PerformanceSignpost.makeID(),
            "mode=\(rolloutMode.rawValue)"
        )
        defer {
            PerformanceSignpost.endInterval(
                "pokemonCatalogValidation",
                validationState,
                "mode=\(rolloutMode.rawValue)"
            )
        }
        do {
            let verified = try verifyAndBuildRegistry(envelope)
            let validation = PokemonCatalogRolloutValidation(
                revision: verified.release.revision,
                descriptorCount: verified.release.sets.count,
                supportedDescriptorCount: verified.release.sets.filter(PokemonCatalogRegistry.isSupported).count,
                payloadBytes: Base64URL.decode(envelope.payload)?.count
            )
            await diagnostics.recordValidation(
                validation,
                diskBytes: await store.diskUsageBytes(),
                memoryFootprintBytes: PokemonCatalogRolloutDiagnostics.currentMemoryFootprintBytes(),
                duration: Date().timeIntervalSince(validationStart)
            )
            Self.logger.info(
                "Validated catalog revision \(validation.revision) without activation (bundled authority)"
            )
            return .validated(validation)
        } catch {
            await diagnostics.recordRejection(error)
            Self.logger.warning("Catalog validation failed: \(error)")
            return .rejected(error)
        }
    }

    private func verifyAndBuildRegistry(
        _ envelope: PokemonCatalogReleaseEnvelope
    ) throws -> (release: PokemonCatalogRelease, registry: PokemonCatalogRegistry) {
        let release = try PokemonCatalogSignatureVerifier.verify(
            envelope: envelope,
            currentRevision: nil,
            keys: keys
        )
        try PokemonCatalogRegistry.validate(release)
        return (release, PokemonCatalogRegistry(release: release, includingBundledReviewedSets: true))
    }

    private func officialCountChanges(
        from old: PokemonCatalogRegistry,
        to new: PokemonCatalogRegistry,
        release: PokemonCatalogRelease
    ) -> Set<String> {
        var changed = Set<String>()
        for descriptor in release.sets {
            let id = descriptor.providerSetID
            let oldCount = old.officialCount(forProviderSetID: id)
            let newCount = new.officialCount(forProviderSetID: id)
            if oldCount != newCount {
                changed.insert(id.lowercased())
            }
        }
        return changed
    }

    private func providerContentChanges(
        from old: PokemonCatalogRegistry,
        release: PokemonCatalogRelease
    ) -> Set<String> {
        var changed = Set<String>()
        for descriptor in release.sets {
            guard let oldDescriptor = old.descriptor(
                forProviderSetID: descriptor.providerSetID
            ),
            (oldDescriptor.providerFingerprint != descriptor.providerFingerprint
                && descriptor.providerFingerprint != nil)
                || oldDescriptor.additionalVariants != descriptor.additionalVariants else { continue }
            changed.insert(descriptor.providerSetID.lowercased())
        }
        return changed
    }

    private nonisolated static func installPriceAuthority(
        _ authority: GameCatalogPriceAuthority,
        on container: ModelContainer,
        isCurrent: @Sendable () -> Bool,
        persist: () throws -> Void = {}
    ) throws {
        try CollectionWriteSerializer.perform(container: container, timeout: .wait) { context in
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            try authority.withdraw(in: context, at: .now)
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            // File failure rolls back these staged withdrawals. If the database
            // save fails after the file commit, the release store restores its head.
            try persist()
            if context.hasChanges { try context.save() }
            CollectionStore.installPriceAuthority(authority, for: .pokemon, in: container)
        }
    }

    // MARK: - Testing

    #if DEBUG
    func overrideRegistry(
        _ registry: PokemonCatalogRegistry,
        marketMappings: PokemonMarketMappingTable = .empty,
        revision: Int?
    ) {
        setActiveSnapshot(registry: registry, marketMappings: marketMappings)
        activeRevision = revision
        didPerformInitialLoad = true
    }

    func installMarketMappingsForTesting(
        _ entries: [PokemonCatalogMarketMapping],
        digest: String? = nil,
        revision: Int
    ) async throws {
        await beginPublication()
        defer { endPublication() }
        let nextMappings = PokemonMarketMappingTable(revision: revision, digest: digest, entries: entries)
        let authority = Self.buildPriceAuthority(for: nextMappings)
        if let binding = authorityBinding, let container = binding.container, binding.isCurrent() {
            try Self.installPriceAuthority(authority, on: container, isCurrent: binding.isCurrent)
        }
        let previousMappings = marketMappingsSnapshot
        let prev = activeRevision
        setActiveSnapshot(registry: activeRegistry, marketMappings: nextMappings)
        activeRevision = revision
        didPerformInitialLoad = true
        let event = ActivationEvent(
            revision: revision,
            previousRevision: prev,
            registry: activeRegistry,
            marketMappings: nextMappings,
            marketMappingsChanged: previousMappings != nextMappings,
            changedOfficialCountSetIDs: [],
            contentChangedProviderSetIDs: []
        )
        for (_, continuation) in continuations {
            continuation.yield(event)
        }
    }
    #endif
}
