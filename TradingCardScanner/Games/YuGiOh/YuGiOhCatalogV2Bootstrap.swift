import CryptoKit
import Foundation
import OSLog

/// Coordinates Yu-Gi-Oh! Stage 3 sharded v2 releases via `CatalogReleaseChannel`.
/// Keeps shard decoding off the main actor, enforces semantic catalog transition
/// validation before disk slot commit, and gates conditional ETag advancement on
/// collection-authority acknowledgement.
actor YuGiOhCatalogV2Coordinator: GameCatalogActivationSource {
    nonisolated let game: CardGame = .yuGiOh

    private final class ChannelBridge: @unchecked Sendable {
        weak var coordinator: YuGiOhCatalogV2Coordinator?
    }

    let channel: CatalogReleaseChannel
    private let bundledFallback: YuGiOhCatalog
    private let legacyV1StoreRootURL: URL?
    private let legacyV1Keys: [String: Curve25519.Signing.PublicKey]
    private let legacyV1AnchorSHA256: String?
    private let baselineCatalogProvider: (@Sendable () async -> YuGiOhCatalog?)?

    private var activeCatalog: YuGiOhCatalog
    private var activeRevision: Int
    private var cachedSnapshot: GameCatalogSnapshot
    private var initialLoad: Task<Void, Never>?
    private var legacyLoad: Task<Void, Never>?
    private var legacyV1Catalog: YuGiOhCatalog?
    private var legacyV1Revision: Int?
    private var legacyV1SHA256: String?
    private var deferredLaunchRefreshUntilBind = false
    private var continuations: [UUID: AsyncStream<GameCatalogSnapshot>.Continuation] = [:]
    private weak var authorizationSource: CollectionAuthorizedActivationSource?

    init(
        rootURL: URL,
        endpoint: URL?,
        siteBaseURL: URL? = nil,
        keys: [String: Curve25519.Signing.PublicKey],
        requireProductionKey: Bool = true,
        rolloutMode: CatalogChannelRolloutMode = .remoteAuthority,
        bundledFallback: YuGiOhCatalog,
        bundledAnchorSHA256: String? = nil,
        legacyV1AnchorSHA256: String? = nil,
        legacyV1StoreRootURL: URL? = nil,
        baselineCatalogProvider: (@Sendable () async -> YuGiOhCatalog?)? = nil,
        cooldown: TimeInterval = 15 * 60,
        configuration: URLSessionConfiguration = .ephemeral,
        shardStore: CatalogShardStore? = nil,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.bundledFallback = bundledFallback
        self.legacyV1StoreRootURL = legacyV1StoreRootURL
        self.legacyV1Keys = keys
        self.legacyV1AnchorSHA256 = legacyV1AnchorSHA256
        self.baselineCatalogProvider = baselineCatalogProvider
        self.activeCatalog = bundledFallback
        self.activeRevision = bundledFallback.publicationRevision ?? 0

        let bridge = ChannelBridge()
        let fallbackSnapshot = Self.makeSnapshot(
            catalog: bundledFallback,
            revision: bundledFallback.publicationRevision ?? 0
        )
        self.cachedSnapshot = fallbackSnapshot

        self.channel = CatalogReleaseChannel(
            game: "yugioh",
            rootURL: rootURL,
            endpoint: endpoint,
            siteBaseURL: siteBaseURL,
            keys: keys,
            requireProductionKey: requireProductionKey,
            limits: CatalogV2Limits.forGame("yugioh"),
            rolloutMode: rolloutMode,
            bundledAnchorSHA256: bundledAnchorSHA256,
            legacyV1AnchorSHA256: legacyV1AnchorSHA256,
            bundledCapturedAt: bundledFallback.capturedAt,
            minimumBaselineRevision: { [bridge] in
                await bridge.coordinator?.legacyBaselineRevision()
            },
            additionalLegacyV1Anchors: { [bridge] in
                await bridge.coordinator?.legacyBaselineAnchors() ?? []
            },
            cooldown: cooldown,
            configuration: configuration,
            shardStore: shardStore,
            now: now,
            validateTransition: { [bridge] currentActivated, staged in
                let revision = staged.manifest.payload.revision
                let next = try Self.decodeCatalog(manifest: staged.manifest,
                    shardURLsByID: staged.shardURLsByID, publicationRevision: revision)
                let baseline = await bridge.coordinator?.effectiveBaseline() ?? (catalog: bundledFallback, revision: nil)
                try Self.validateApprovedTransition(from: baseline.catalog, revision: baseline.revision, to: next)
                if let currentActivated {
                    let priorRevision = currentActivated.pointer.payload.revision
                    let prior = try Self.decodeCatalog(manifest: currentActivated.manifest,
                        shardURLsByID: currentActivated.shardURLsByID, publicationRevision: priorRevision)
                    try Self.validateApprovedTransition(from: prior, revision: priorRevision, to: next)
                }
            },
            onActivate: { [bridge] activated in
                guard let coordinator = bridge.coordinator else { return false }
                return await coordinator.handleChannelActivation(activated)
            }
        )
        bridge.coordinator = self
    }

    func bindAuthorizedSource(_ source: CollectionAuthorizedActivationSource) async {
        self.authorizationSource = source
        if deferredLaunchRefreshUntilBind {
            deferredLaunchRefreshUntilBind = false
            Task { await self.refreshAtLaunch() }
        }
    }

    func setAuthorizationSource(_ source: CollectionAuthorizedActivationSource?) {
        self.authorizationSource = source
    }

    func catalog() async -> YuGiOhCatalog {
        await loadInitialActiveReleaseIfNeeded()
        return activeCatalog
    }

    func currentSnapshot() async -> GameCatalogSnapshot? {
        await loadInitialActiveReleaseIfNeeded()
        return cachedSnapshot
    }

    func activationSnapshots() -> AsyncStream<GameCatalogSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: GameCatalogSnapshot.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    func refreshAtLaunch() async {
        if channel.rolloutMode == .remoteAuthority, authorizationSource == nil {
            deferredLaunchRefreshUntilBind = true
            return
        }
        await loadLegacyV1FallbackIfNeeded()
        await loadInitialActiveReleaseIfNeeded()
        _ = await channel.refreshAtLaunch()
    }

    func refreshOnForeground() async {
        await loadLegacyV1FallbackIfNeeded()
        await loadInitialActiveReleaseIfNeeded()
        _ = await channel.refreshOnForeground()
    }

    @discardableResult
    func refresh(force: Bool = false) async -> CatalogChannelRefreshResult {
        await loadLegacyV1FallbackIfNeeded()
        await loadInitialActiveReleaseIfNeeded()
        return await channel.refresh(force: force)
    }

    @discardableResult
    func reconcilePendingActivation() async -> CatalogChannelRefreshResult {
        await loadLegacyV1FallbackIfNeeded()
        await loadInitialActiveReleaseIfNeeded()
        return await channel.reconcilePendingActivation()
    }

    func hasPendingActivation() async -> Bool {
        await channel.hasPendingActivation()
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    /// Hosted revisions below this are never installed: neither an older
    /// persisted v1 release nor a refreshed seed's own revision is undone.
    private func legacyBaselineRevision() async -> Int? {
        await loadLegacyV1FallbackIfNeeded()
        return [legacyV1Revision, bundledFallback.publicationRevision].compactMap { $0 }.max()
    }

    private func legacyBaselineAnchors() async -> Set<String> {
        await loadLegacyV1FallbackIfNeeded()
        var anchors = Set<String>()
        if let legacyV1SHA256 {
            anchors.insert(legacyV1SHA256)
        }
        return anchors
    }

    private func effectiveBaseline() async -> (catalog: YuGiOhCatalog, revision: Int?) {
        await loadLegacyV1FallbackIfNeeded()
        if let live = await baselineCatalogProvider?() {
            return (live, live.publicationRevision)
        }
        if let legacyV1Catalog {
            return (legacyV1Catalog, legacyV1Revision)
        }
        return (bundledFallback, nil)
    }

    private func loadLegacyV1FallbackIfNeeded() async {
        if let legacyLoad { return await legacyLoad.value }
        let task = Task { await self.loadLegacyV1Fallback() }
        legacyLoad = task
        await task.value
    }

    private func loadLegacyV1Fallback() async {
        guard let root = legacyV1StoreRootURL,
              let anchor = legacyV1AnchorSHA256,
              anchor.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            return
        }
        let fm = FileManager.default
        let currentFile = root.appendingPathComponent("yugioh-approved-current.json")
        let previousFile = root.appendingPathComponent("yugioh-approved-previous.json")
        guard fm.fileExists(atPath: currentFile.path) || fm.fileExists(atPath: previousFile.path) else {
            return
        }
        do {
            let store = try YuGiOhCandidateReleaseStore(
                root: root,
                keys: legacyV1Keys,
                bundled: bundledFallback,
                state: .approved,
                bundledSHA256: anchor
            )
            await store.load()
            guard let active = await store.activeRelease() else { return }
            legacyV1Catalog = active.registry.catalog
            legacyV1Revision = active.release.revision
            legacyV1SHA256 = active.release.sha256
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                .error("Yu-Gi-Oh! legacy v1 persisted catalog unreadable during v2 bootstrap: \(String(describing: error), privacy: .public)")
        }
    }

    private func loadInitialActiveReleaseIfNeeded() async {
        if let initialLoad { return await initialLoad.value }
        if channel.rolloutMode == .remoteAuthority, authorizationSource == nil { return }
        let task = Task { await self.loadInitialActiveRelease() }
        initialLoad = task
        await task.value
    }

    private func loadInitialActiveRelease() async {
        await loadLegacyV1FallbackIfNeeded()
        if let legacyV1Catalog,
           let legacyV1Revision,
           legacyV1Revision > activeRevision {
            let snapshot = Self.makeSnapshot(
                catalog: legacyV1Catalog,
                revision: legacyV1Revision
            )
            _ = snapshot.priceAuthority?.identityByPriceKey
            activeCatalog = legacyV1Catalog
            activeRevision = legacyV1Revision
            cachedSnapshot = snapshot
        }
        let decoded: (YuGiOhCatalog, Int, GameCatalogSnapshot)?
        do {
            let baselineCatalog = activeCatalog
            let baselineRevision = activeRevision
            decoded = try await channel.withLastAcknowledgedRelease { release -> (YuGiOhCatalog, Int, GameCatalogSnapshot)? in
                let revision = release.pointer.payload.revision
                // A refreshed seed supersedes the older release an earlier build installed.
                guard revision >= baselineRevision else { return nil }
                let catalog = try Self.decodeCatalog(
                    manifest: release.manifest,
                    shardURLsByID: release.shardURLsByID,
                    publicationRevision: revision
                )
                try Self.validateApprovedTransition(from: baselineCatalog, revision: baselineRevision, to: catalog)
                let snapshot = Self.makeSnapshot(
                    catalog: catalog,
                    revision: revision
                )
                _ = snapshot.priceAuthority?.identityByPriceKey
                return (catalog, revision, snapshot)
            } ?? nil
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                .error("Yu-Gi-Oh! v2 active sharded release failed decode on load: \(String(describing: error), privacy: .public)")
            return
        }
        if let (catalog, revision, snapshot) = decoded {
            activeCatalog = catalog
            activeRevision = revision
            cachedSnapshot = snapshot
        }
    }

    private static func validateApprovedTransition(from prior: YuGiOhCatalog, revision: Int?,
                                                   to next: YuGiOhCatalog) throws {
        guard let nextRevision = next.publicationRevision else { throw YuGiOhCandidateError.invalidTransition }
        if let revision {
            guard nextRevision >= revision,
                  nextRevision != revision || next.generation == prior.generation else {
                throw YuGiOhCandidateError.invalidTransition
            }
        }
        try YuGiOhCatalog.validateTransition(from: prior, to: next, reviewedSameSnapshot: true)
    }

    private func handleChannelActivation(_ activated: CatalogActivatedRelease) async -> Bool {
        await loadInitialActiveReleaseIfNeeded()
        let revision = activated.pointer.payload.revision
        let catalog: YuGiOhCatalog
        do {
            catalog = try Self.decodeCatalog(
                manifest: activated.manifest,
                shardURLsByID: activated.shardURLsByID,
                publicationRevision: revision
            )
            // Pending releases can outlive the catalog against which they were staged.
            try Self.validateApprovedTransition(from: activeCatalog, revision: activeRevision, to: catalog)
        } catch {
            return false
        }

        let snapshot = Self.makeSnapshot(
            catalog: catalog,
            revision: revision
        )
        _ = snapshot.priceAuthority?.identityByPriceKey

        guard let authorizationSource else { return false }
        let installed = await authorizationSource.installSnapshot(snapshot)
        guard installed else { return false }

        activeCatalog = catalog
        activeRevision = revision
        cachedSnapshot = snapshot
        for continuation in continuations.values {
            continuation.yield(snapshot)
        }
        return true
    }

    private static func decodeCatalog(
        manifest: VerifiedCatalogManifest,
        shardURLsByID: [String: URL],
        publicationRevision: Int?
    ) throws -> YuGiOhCatalog {
        try YuGiOhCatalog(
            shardedManifest: manifest,
            loadShard: { entry in
                guard let url = shardURLsByID[entry.id] else {
                    throw YuGiOhCatalog.LoadError.missingResource
                }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let actualSHA256 = CatalogChannelWire.sha256Hex(data)
                guard data.count == entry.bytes, actualSHA256 == entry.sha256 else {
                    throw CatalogShardStoreError.corruptArtifact(
                        path: url.path,
                        expectedSHA256: entry.sha256,
                        actualSHA256: actualSHA256
                    )
                }
                return data
            },
            publicationRevision: publicationRevision
        )
    }

    private static func makeSnapshot(
        catalog: YuGiOhCatalog,
        revision: Int
    ) -> GameCatalogSnapshot {
        GameCatalogSnapshot(
            revision: revision,
            catalog: YuGiOhCatalogAdapter(catalog: catalog),
            recognizer: YuGiOhRecognitionAdapter(catalog: catalog),
            variantPolicy: YuGiOhVariantPolicy(),
            browse: YuGiOhBrowseAdapter(catalog: catalog),
            importer: YuGiOhImportAdapter(catalog: catalog),
            priceAuthority: YuGiOhPriceAdapter.priceAuthority(catalog),
            capabilities: YuGiOhGameRuntime.capabilities(for: catalog)
        )
    }
}

/// Routes live authority to `primary` (for example v1 approved delivery) while
/// running Stage 3 v2 shadow validation alongside launch/foreground refreshes.
actor YuGiOhShadowValidatingActivationSource: GameCatalogActivationSource {
    nonisolated let game: CardGame = .yuGiOh
    private let primary: any GameCatalogActivationSource
    private let shadow: YuGiOhCatalogV2Coordinator

    init(primary: any GameCatalogActivationSource, shadow: YuGiOhCatalogV2Coordinator) {
        self.primary = primary
        self.shadow = shadow
    }

    func currentSnapshot() async -> GameCatalogSnapshot? {
        await primary.currentSnapshot()
    }

    func activationSnapshots() async -> AsyncStream<GameCatalogSnapshot> {
        await primary.activationSnapshots()
    }

    func bindAuthorizedSource(_ source: CollectionAuthorizedActivationSource) async {
        await primary.bindAuthorizedSource(source)
    }

    func refreshAtLaunch() async {
        async let primaryTask: Void = primary.refreshAtLaunch()
        async let shadowTask: Void = shadow.refreshAtLaunch()
        _ = await (primaryTask, shadowTask)
    }

    func refreshOnForeground() async {
        async let primaryTask: Void = primary.refreshOnForeground()
        async let shadowTask: Void = shadow.refreshOnForeground()
        _ = await (primaryTask, shadowTask)
    }
}

/// Opt-in bootstrap for Stage 3 sharded Yu-Gi-Oh! delivery (`YUGIOH_CATALOG_V2_ENABLED`).
/// Disabled by default so existing v1 and bundled delivery remain untouched.
enum YuGiOhCatalogV2Bootstrap {
    enum ConfigurationError: Error {
        case mode
        case seed
    }

    static func isEnabled(bundle: Bundle = .main) -> Bool {
        #if DEBUG && LOCAL_ONLY_SIGNING
        if YuGiOhAcceptanceLaunch.enabled { return false }
        #endif
        if let flag = bundle.object(forInfoDictionaryKey: "YUGIOH_CATALOG_V2_ENABLED") as? Bool {
            return flag
        }
        if let text = bundle.object(forInfoDictionaryKey: "YUGIOH_CATALOG_V2_ENABLED") as? String {
            return ["1", "true", "yes"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        return false
    }

    static func rolloutMode(bundle: Bundle = .main) throws -> CatalogChannelRolloutMode {
        let raw = (bundle.object(forInfoDictionaryKey: "YUGIOH_CATALOG_V2_ROLLOUT_MODE") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch raw {
        case "", "disabled":
            return .disabled
        case "shadowValidation":
            return .shadowValidation
        case "approved", "remoteAuthority":
            return .remoteAuthority
        default:
            throw ConfigurationError.mode
        }
    }

    static func originBase(_ raw: String?, allowsStaging: Bool) throws -> URL {
        if allowsStaging, let raw, let staging = URL(string: raw),
           staging.absoluteString == "https://catalog-staging.scan-stash.com"
            || staging.absoluteString == "https://catalog-staging.scan-stash.com/" {
            return staging
        }
        return try YuGiOhCatalogBootstrap.productionEndpoint(raw)
            .deletingLastPathComponent() // current.json -> yugioh/v1
            .deletingLastPathComponent() // v1 -> yugioh
            .deletingLastPathComponent() // yugioh -> site root
    }

    static func configuredRuntime(
        bundled: YuGiOhCatalog,
        bundle: Bundle = .main,
        applicationSupportURL: URL? = nil
    ) throws -> CardGameRuntime? {
        guard isEnabled(bundle: bundle) else { return nil }
        let mode = try rolloutMode(bundle: bundle)
        guard mode != .disabled else { return nil }

        let keys = try YuGiOhCatalogBootstrap.productionKeys(
            bundle.object(forInfoDictionaryKey: "YUGIOH_CATALOG_PINNED_KEYS") as? String
        )
        #if LOCAL_ONLY_SIGNING
        let allowsStaging = true
        #else
        let allowsStaging = false
        #endif
        let originBase = try Self.originBase(
            bundle.object(forInfoDictionaryKey: "YUGIOH_CATALOG_BASE_URL") as? String,
            allowsStaging: allowsStaging
        )
        let v2PointerURL = originBase.appendingPathComponent("yugioh/v2/current.json", isDirectory: false)

        let seedManifest = try YuGiOhBundledLaunch.verifiedSeedManifest(bundle: bundle)
        guard let legacyAnchorSHA256 = seedManifest.payload.legacyV1AnchorSHA256 else {
            throw ConfigurationError.seed
        }
        var bundled = bundled
        if let revision = YuGiOhBundledLaunch.seedRevision(seedManifest) {
            bundled.publicationRevision = revision
        }

        let rootBase = applicationSupportURL
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let rootURL = rootBase.appendingPathComponent("YuGiOhCatalogV2", isDirectory: true)
        let legacyV1RootURL = rootBase.appendingPathComponent("YuGiOhApprovedCatalog", isDirectory: true)

        if mode == .shadowValidation,
           YuGiOhCatalogBootstrap.requestsDelivery(bundle: bundle),
           let v1Coordinator = try YuGiOhCatalogBootstrap.configuredCoordinator(
               bundled: bundled,
               bundle: bundle,
               applicationSupportURL: rootBase
           ) {
            let v2Coordinator = YuGiOhCatalogV2Coordinator(
                rootURL: rootURL,
                endpoint: v2PointerURL,
                siteBaseURL: originBase,
                keys: keys,
                requireProductionKey: true,
                rolloutMode: .shadowValidation,
                bundledFallback: bundled,
                bundledAnchorSHA256: seedManifest.manifestEnvelopeSHA256,
                legacyV1AnchorSHA256: legacyAnchorSHA256,
                legacyV1StoreRootURL: legacyV1RootURL,
                baselineCatalogProvider: { await v1Coordinator.catalog() }
            )
            return YuGiOhGameRuntime(
                catalog: bundled,
                coordinator: v1Coordinator,
                activationSourceOverride: YuGiOhShadowValidatingActivationSource(
                    primary: v1Coordinator,
                    shadow: v2Coordinator
                )
            ).runtime
        }

        let coordinator = YuGiOhCatalogV2Coordinator(
            rootURL: rootURL,
            endpoint: v2PointerURL,
            siteBaseURL: originBase,
            keys: keys,
            requireProductionKey: true,
            rolloutMode: mode,
            bundledFallback: bundled,
            bundledAnchorSHA256: seedManifest.manifestEnvelopeSHA256,
            legacyV1AnchorSHA256: legacyAnchorSHA256,
            legacyV1StoreRootURL: legacyV1RootURL
        )
        return YuGiOhGameRuntime(
            catalog: bundled,
            activationSourceOverride: coordinator,
            catalogProvider: { await coordinator.catalog() }
        ).runtime
    }
}
