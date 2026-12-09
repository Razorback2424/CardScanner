import Foundation
import os

/// The signed release packaged with the app and its published checklist.
/// Offline first launches start from it instead of the much older compiled
/// seed. It is installed through the same signature, checklist digest and
/// two-slot activation checks as a downloaded release.
struct PokemonBundledCatalogRelease: Sendable {
    let envelopeURL: URL
    /// Resolved when the release installs, so constructing it reads no catalog files.
    let checklist: @Sendable () -> URL?

    /// The signed v1 release the bundled seed anchors, with the snapshot from
    /// this launch's catalog files.
    static func packaged(in bundle: Bundle = .main) -> Self? {
        guard let envelope = PokemonCatalogV2.packagedLegacyRelease(bundle: bundle) else { return nil }
        return .init(envelopeURL: envelope, checklist: { PokemonCatalogAssets.url(PokemonCatalogAssets.snapshotFile) })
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
    private let v2: PokemonCatalogV2Delivery?
    private let v2Channel: CatalogReleaseChannel?

    // MARK: - State

    private nonisolated let registrySnapshot = OSAllocatedUnfairLock(initialState: PokemonCatalogRegistry.bundledSeed)
    private var activeRegistry: PokemonCatalogRegistry {
        get { registrySnapshot.withLock { $0 } }
        set { registrySnapshot.withLock { $0 = newValue } }
    }
    private var activeRevision: Int?
    private var continuations: [UUID: AsyncStream<ActivationEvent>.Continuation] = [:]
    private var didPerformInitialLoad = false
    private var initialLoadTask: Task<Void, Never>?
    private var automaticRefreshTask: Task<RefreshResult, Never>?
    private var automaticRefreshRetryAfter: Date?
    static let automaticRefreshFailureCooldown: TimeInterval = 5 * 60
    /// The last hosted v2 revision that passed validation, kept so activation
    /// does not reassemble the same shards twice.
    private var v2Validated: PokemonCatalogV2.Contents?
    private var v2InstalledManifestSHA256: String?
    private var v2ActiveChecklistFingerprint: String?
    private var v2ActiveRelease: PokemonCatalogRelease?
    private var v2MarketMappings: [String: PokemonCatalogV2.MarketMapping] = [:]
    /// A revision whose checklist files differ from this launch's, installed for the next launch.
    private var v2PendingManifestSHA256: String?
    private var v2LastEvent: ActivationEvent?

    private final class V2Bridge: @unchecked Sendable {
        weak var coordinator: PokemonCatalogCoordinator?
    }

    // MARK: - Init

    init(
        store: PokemonCatalogReleaseStore = PokemonCatalogReleaseStore(),
        checklistStore: PokemonChecklistStore = .shared,
        client: PokemonCatalogUpdateClient = PokemonCatalogUpdateClient(),
        keys: [PokemonCatalogSignatureVerifier.PinnedKey] = PokemonCatalogSignatureVerifier.pinnedKeys,
        rolloutMode: PokemonCatalogRolloutMode = .configured,
        diagnostics: PokemonCatalogRolloutDiagnostics = .shared,
        bundledRelease: PokemonBundledCatalogRelease? = nil,
        v2: PokemonCatalogV2Delivery? = nil,
        v2Configuration: URLSessionConfiguration = .ephemeral,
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
        let bridge = V2Bridge()
        if let v2, v2.mode != .disabled {
            let seed = v2.bundledManifest
            let seedRevision = seed.envelope.map { _ in seed.payload.revision }
            self.v2 = v2
            v2Channel = CatalogReleaseChannel(
                game: PokemonCatalogV2.game, rootURL: v2.channelRoot, endpoint: v2.endpoint, keys: v2.keys,
                requireProductionKey: v2.requireProductionKey, rolloutMode: v2.mode,
                bundledAnchorSHA256: seed.manifestEnvelopeSHA256,
                legacyV1AnchorSHA256: seed.payload.legacyV1AnchorSHA256,
                bundledCapturedAt: CatalogChannelWire.parseISOUTC(seed.payload.capturedAt),
                minimumBaselineRevision: seedRevision == nil ? nil : { seedRevision },
                cooldown: v2.cooldown, configuration: v2Configuration, shardStore: v2.shardStore, now: now,
                validateTransition: { [bridge] _, staged in
                    guard let coordinator = bridge.coordinator else { throw CancellationError() }
                    try await coordinator.validateV2(manifest: staged.manifest, files: staged.shardURLsByID)
                },
                onActivate: { [bridge] activated in
                    await bridge.coordinator?.acceptV2(activated) ?? false
                })
        } else {
            self.v2 = nil
            v2Channel = nil
        }
        bridge.coordinator = self
    }

    private var usesV2Authority: Bool { v2?.mode == .remoteAuthority }

    // MARK: - Public interface

    var registry: PokemonCatalogRegistry { activeRegistry }
    var activeCatalog: (registry: PokemonCatalogRegistry, revision: Int?) { (activeRegistry, activeRevision) }
    /// The active registry's revision, readable inside a serialized collection
    /// write. Unverified reports are stamped and re-checked against it.
    nonisolated var activeRevisionSnapshot: Int { registrySnapshot.withLock { $0.revision } }

    nonisolated func acceptsAcquisition(_ card: TCGdexCard, automaticIdentifier: ScanIdentifier?) -> Bool {
        guard let captured = card.acquisitionCatalog else { return false }
        return registrySnapshot.withLock { registry in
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

    func marketMapping(printingID: String, variantID: String?) async -> PokemonCatalogV2.MarketMapping? {
        guard usesV2Authority else { return nil }
        await loadPersistedOrBundled()
        return v2MarketMappings[PriceRecord.key(game: .pokemon, printingID: printingID, variantID: variantID)]
    }

    func marketPriceAuthority() async -> GameCatalogPriceAuthority? {
        guard usesV2Authority else { return nil }
        await loadPersistedOrBundled()
        guard !v2MarketMappings.isEmpty else { return nil }
        return GameCatalogPriceAuthority(game: .pokemon, managedSources: [.tcgCSV],
            identityByPriceKey: v2MarketMappings.mapValues(\.catalogIdentity),
            equivalentLegacyVariants: v2MarketMappings.compactMapValues(\.equivalentLegacyVariantID))
    }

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

        if usesV2Authority {
            let usedPersistedRelease = await loadV2Authority()
            await diagnostics.recordLaunchLoad(mode: rolloutMode, duration: Date().timeIntervalSince(start),
                usedPersistedRelease: usedPersistedRelease)
            return
        }

        // During the measured rollout the bundled seed is the authority. Do
        // not even load a previously persisted remote release in this mode;
        // an install that was previously used with staging must still have
        // deterministic production behavior.
        guard rolloutMode == .remoteAuthority else {
            activeRegistry = store.recoverFromBundledSeed()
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
            if stored.release.checklistInputSHA256 != nil,
               !(await checklistStore.activateSignedSnapshot(for: stored.release)) { continue }
            activeRegistry = stored.registry
            activeRevision = stored.release.revision
            usedPersistedRelease = true
            Self.logger.info("Loaded persisted registry revision \(self.activeRevision ?? 0)")
            break
        }
        if !usedPersistedRelease {
            activeRegistry = store.recoverFromBundledSeed()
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
            let checklistURL = bundledRelease.checklist()
            let result = await activate(envelope: envelope, verified: verified) { release in
                guard let checklistURL else { throw PokemonChecklistError.malformedSnapshot }
                return try PokemonCatalogUpdateClient.checklistInputs(from: Data(contentsOf: checklistURL), for: release)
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
        if usesV2Authority { return await refreshV2() }
        let result = await refreshV1()
        await refreshV2Shadow()
        return result
    }

    /// Shadow validation downloads and checks hosted v2 revisions while the
    /// v1 pointer stays authoritative. Nil when shadow validation is off.
    @discardableResult
    func refreshV2Shadow() async -> CatalogChannelRefreshResult? {
        guard let v2Channel, v2?.mode == .shadowValidation else { return nil }
        return await v2Channel.refresh()
    }

    private func refreshV1() async -> RefreshResult {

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
            try await client.fetchChecklistInputs(for: release)
        }
    }

    private func activate(
        envelope: PokemonCatalogReleaseEnvelope,
        verified: (release: PokemonCatalogRelease, registry: PokemonCatalogRegistry),
        checklistInputs: @Sendable (PokemonCatalogRelease) async throws -> [String: PokemonCatalogChecklistInput]
    ) async -> RefreshResult {
        let activationStart = Date()
        let release = verified.release
        let newRegistry = verified.registry

        if let currentRevision = activeRevision {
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
        }

        let result: PokemonCatalogReleaseStore.ActivationResult
        do {
            if release.checklistInputSHA256 != nil,
               !checklistStore.hasStagedSignedSnapshot(for: release) {
                let inputs = try await checklistInputs(release)
                let snapshot = try PokemonMasterSetChecklistBuilder.buildSigned(
                    inputs, registry: newRegistry, generatedAt: release.generatedAt)
                try await checklistStore.stageSignedSnapshot(snapshot, for: release)
            }
            try Task.checkCancellation()
            result = try await store.activate(
                envelope: envelope,
                release: release,
                registry: newRegistry,
                checklistStore: checklistStore
            )
        } catch {
            await diagnostics.recordRejection(error)
            Self.logger.error("Failed to persist catalog release: \(error)")
            return .rejected(error)
        }

        if case .alreadyCurrent = result {
            let persisted = await store.activeRelease
            if activeRevision == release.revision || persisted?.envelope != envelope {
                await diagnostics.recordNotModified()
                return .notModified
            }
        }

        do {
            // Actor reentrancy allows a newer activation to publish while the
            // store is awaited. Never reinstall an older registry afterward.
            let rev = release.revision
            guard activeRevision.map({ rev > $0 }) ?? true else { return .notModified }
            if release.checklistInputSHA256 != nil || activeRegistry.checklistInputSHA256 != nil {
                guard await checklistStore.activateSignedSnapshot(for: release) else {
                    if let activeRevision, activeRevision > rev { return .notModified }
                    return .rejected(PokemonChecklistError.malformedSnapshot)
                }
            }
            guard activeRevision.map({ rev > $0 }) ?? true else { return .notModified }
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
            activeRegistry = newRegistry
            activeRevision = rev
            let event = ActivationEvent(
                revision: rev,
                previousRevision: prev,
                registry: newRegistry,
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

    // MARK: - v2 authority

    /// Installs the last acknowledged revision while it is newer than the
    /// bundled seed, otherwise the seed, as One Piece does. The staged release
    /// is reused when it matches, so a normal launch decodes no shards.
    private func loadV2Authority() async -> Bool {
        guard let v2, let v2Channel else { return false }
        let bundledRevision = v2.bundledManifest.payload.revision
        let installed = v2.loadInstalled()
        let currentFingerprint = v2.activeAssets()?.fingerprint
        // `PokemonCatalogAssets.resolve` applies the same rule to this launch's files.
        let hosted = await v2Channel.withLastAcknowledgedRelease { release
            -> (sha: String, mappings: [String: PokemonCatalogV2.MarketMapping]?)? in
            guard release.manifest.payload.revision > bundledRevision else { return nil }
            let sha = release.manifest.manifestEnvelopeSHA256
            guard installed?.manifestEnvelopeSHA256 == sha, installed?.checklistFingerprint == currentFingerprint else {
                return (sha, nil)
            }
            // Reuse this pinned release to read the market shard while the channel holds its verified files.
            let mappings = try? PokemonCatalogV2.installedMarketMappings(manifest: release.manifest, files: release.shardURLsByID)
            return (sha, mappings)
        } ?? nil
        let acknowledged = hosted?.sha
        let wanted = acknowledged ?? v2.bundledManifest.manifestEnvelopeSHA256
        do {
            if let installed, installed.manifestEnvelopeSHA256 == wanted,
               installed.checklistFingerprint == currentFingerprint,
               (try? PokemonCatalogRegistry.validate(installed.release)) != nil,
               await installedChecklistIsActive(installed.release) {
                let mappings: [String: PokemonCatalogV2.MarketMapping]?
                if acknowledged != nil {
                    mappings = hosted?.mappings
                } else {
                    mappings = try v2.loadBundledMarketMappings?() ?? v2.loadBundled().marketMappings
                }
                if let mappings {
                    activeRegistry = PokemonCatalogRegistry(release: installed.release, includingBundledReviewedSets: true)
                    activeRevision = installed.release.revision
                    v2InstalledManifestSHA256 = wanted
                    v2ActiveRelease = installed.release
                    v2ActiveChecklistFingerprint = installed.checklistFingerprint
                    v2MarketMappings = mappings
                    return acknowledged != nil
                }
            }
            let contents: PokemonCatalogV2.Contents?
            if acknowledged != nil {
                contents = try await v2Channel.withLastAcknowledgedRelease {
                    try PokemonCatalogV2.contents(manifest: $0.manifest, files: $0.shardURLsByID)
                }
            } else {
                contents = try v2.loadBundled()
            }
            if let contents, try await installV2(contents, emitsEvent: false) {
                return acknowledged != nil
            }
        } catch {
            Self.logger.error("Pokémon v2 release failed to load: \(String(describing: error), privacy: .public)")
        }
        // A revision installed for the next launch already names its files.
        // Installing the seed now would rewrite that marker on every launch.
        if acknowledged != nil, v2PendingManifestSHA256 != wanted, let bundled = try? v2.loadBundled(),
           (try? await installV2(bundled, emitsEvent: false)) == true {
            return false
        }
        activeRegistry = store.recoverFromBundledSeed()
        activeRevision = nil
        Self.logger.error("Pokémon v2 seed unavailable; using the compiled seed registry")
        return false
    }

    private func installedChecklistIsActive(_ release: PokemonCatalogRelease) async -> Bool {
        guard release.checklistInputSHA256 != nil else { return true }
        return await checklistStore.activateSignedSnapshot(for: release)
    }

    private func refreshV2() async -> RefreshResult {
        guard let v2Channel else { return .notModified }
        defer { v2Validated = nil }
        v2LastEvent = nil
        switch await v2Channel.refresh() {
        case .activated:
            if let event = v2LastEvent { return .activated(event) }
            return .notModified
        case .rejected(let message):
            let error = PokemonCatalogV2TransitionError.rejected(message)
            await diagnostics.recordRejection(error)
            return .rejected(error)
        case .disabled, .throttled, .notModified, .alreadyCurrent, .shadowValidated, .pendingActivation:
            return .notModified
        }
    }

    /// Runs before the channel commits a hosted revision, in both modes.
    fileprivate func validateV2(manifest: VerifiedCatalogManifest, files: [String: URL]) async throws {
        if usesV2Authority { await loadPersistedOrBundled() }
        let contents = try PokemonCatalogV2.contents(manifest: manifest, files: files)
        try checkV2Transition(to: contents)
        if usesV2Authority { v2Validated = contents }
    }

    fileprivate func acceptV2(_ activated: CatalogActivatedRelease) async -> Bool {
        guard usesV2Authority else { return false }
        await loadPersistedOrBundled()
        let sha = activated.manifest.manifestEnvelopeSHA256
        if sha == v2InstalledManifestSHA256 || sha == v2PendingManifestSHA256 { return true }
        do {
            let contents: PokemonCatalogV2.Contents
            if let validated = v2Validated, validated.manifest.manifestEnvelopeSHA256 == sha {
                contents = validated
            } else {
                contents = try PokemonCatalogV2.contents(manifest: activated.manifest, files: activated.shardURLsByID)
            }
            v2Validated = nil
            return try await installV2(contents, emitsEvent: true)
        } catch {
            await diagnostics.recordRejection(error)
            Self.logger.warning("Pokémon v2 activation failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    private func checkV2Transition(to contents: PokemonCatalogV2.Contents) throws {
        let sha = contents.manifest.manifestEnvelopeSHA256
        if sha == v2InstalledManifestSHA256 { return }
        // In shadow mode `activeRevision` is the v1 authority's; the channel
        // already orders hosted revisions by pointer revision and ancestry.
        if usesV2Authority, let activeRevision, contents.release.revision <= activeRevision,
           !isV2MappingOnlyTransition(contents) {
            throw PokemonCatalogV2TransitionError.revisionNotNewer(received: contents.release.revision,
                                                                   current: activeRevision)
        }
    }

    private func isV2MappingOnlyTransition(_ contents: PokemonCatalogV2.Contents) -> Bool {
        contents.release == v2ActiveRelease && contents.checklistFingerprint == v2ActiveChecklistFingerprint
            && contents.marketMappings != v2MarketMappings
    }

    /// The v1 activation steps without the v1 release store: stage the signed
    /// checklist, switch to it, then publish the registry.
    private func installV2(_ contents: PokemonCatalogV2.Contents, emitsEvent: Bool) async throws -> Bool {
        guard let v2 else { return false }
        let sha = contents.manifest.manifestEnvelopeSHA256
        if sha == v2InstalledManifestSHA256 { return true }
        try checkV2Transition(to: contents)
        let activationStart = Date()
        let release = contents.release
        let newRegistry = contents.registry()
        try await stageV2Checklist(contents, registry: newRegistry)
        // Checklist files and finish certifications are read once per launch,
        // so a revision that changes them switches over at the next launch.
        if (emitsEvent && contents.marketMappings != v2MarketMappings)
            || v2.activeAssets().map({ v2PendingManifestSHA256 != nil || $0.fingerprint != contents.checklistFingerprint }) == true {
            try PokemonCatalogAssets.materialize(contents, base: v2.assetsBase)
            try v2.saveInstalled(.init(manifestEnvelopeSHA256: sha, release: release,
                                       checklistFingerprint: contents.checklistFingerprint))
            try PokemonCatalogAssets.markInstalled(sha, base: v2.assetsBase)
            v2PendingManifestSHA256 = sha
            Self.logger.info("Installed Pokémon v2 revision \(contents.revision) for the next launch")
            return emitsEvent
        }
        try Task.checkCancellation()
        // Actor reentrancy allows a newer activation to publish meanwhile.
        if let activeRevision, release.revision <= activeRevision, v2InstalledManifestSHA256 != nil,
           !isV2MappingOnlyTransition(contents) { return false }
        if release.checklistInputSHA256 != nil || activeRegistry.checklistInputSHA256 != nil {
            guard await checklistStore.activateSignedSnapshot(for: release) else {
                throw PokemonChecklistError.malformedSnapshot
            }
        }
        try v2.saveInstalled(.init(manifestEnvelopeSHA256: sha, release: release,
                                   checklistFingerprint: contents.checklistFingerprint))
        let previous = activeRevision
        let event = ActivationEvent(
            revision: release.revision, previousRevision: previous, registry: newRegistry,
            changedOfficialCountSetIDs: officialCountChanges(from: activeRegistry, to: newRegistry, release: release),
            contentChangedProviderSetIDs: providerContentChanges(from: activeRegistry, release: release))
        activeRegistry = newRegistry
        activeRevision = release.revision
        v2InstalledManifestSHA256 = sha
        v2ActiveRelease = release
        v2ActiveChecklistFingerprint = contents.checklistFingerprint
        v2MarketMappings = contents.marketMappings
        if release.checklistInputSHA256 != nil {
            await checklistStore.removeStagedRevisions(olderThan: previous ?? release.revision)
        }
        guard emitsEvent else { return true }
        v2LastEvent = event
        for continuation in continuations.values { continuation.yield(event) }
        Self.logger.info("Activated Pokémon v2 revision \(contents.revision) (release \(release.revision))")
        await diagnostics.recordActivation(
            revision: release.revision, diskBytes: await store.diskUsageBytes(),
            memoryFootprintBytes: PokemonCatalogRolloutDiagnostics.currentMemoryFootprintBytes(),
            duration: Date().timeIntervalSince(activationStart))
        return true
    }

    private func stageV2Checklist(_ contents: PokemonCatalogV2.Contents,
                                  registry: PokemonCatalogRegistry) async throws {
        let release = contents.release
        guard release.checklistInputSHA256 != nil, !checklistStore.hasStagedSignedSnapshot(for: release) else { return }
        let snapshot = try PokemonMasterSetChecklistBuilder.buildSigned(
            try contents.checklistInputs(), registry: registry, generatedAt: release.generatedAt)
        try await checklistStore.stageSignedSnapshot(snapshot, for: release)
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

    // MARK: - Testing

    #if DEBUG
    func overrideRegistry(_ registry: PokemonCatalogRegistry, revision: Int?) {
        activeRegistry = registry
        activeRevision = revision
        didPerformInitialLoad = true
    }
    #endif
}
