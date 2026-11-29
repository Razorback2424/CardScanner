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

    private var activeCatalog: YuGiOhCatalog
    private var activeRevision: Int
    private var cachedSnapshot: GameCatalogSnapshot
    private var didSyncInitialActiveRelease = false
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
        cooldown: TimeInterval = 15 * 60,
        configuration: URLSessionConfiguration = .ephemeral,
        shardStore: CatalogShardStore? = nil,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.bundledFallback = bundledFallback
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
            cooldown: cooldown,
            configuration: configuration,
            shardStore: shardStore,
            now: now,
            validateTransition: { currentActivated, staged in
                let previousCatalog: YuGiOhCatalog
                let previousRevision: Int?
                if let currentActivated {
                    previousCatalog = try Self.decodeCatalog(
                        manifest: currentActivated.manifest,
                        shardURLsByID: currentActivated.shardURLsByID,
                        publicationRevision: currentActivated.pointer.payload.revision
                    )
                    previousRevision = currentActivated.pointer.payload.revision
                } else {
                    previousCatalog = bundledFallback
                    previousRevision = nil
                }

                let nextRevision = staged.manifest.payload.revision
                let nextCatalog = try Self.decodeCatalog(
                    manifest: staged.manifest,
                    shardURLsByID: staged.shardURLsByID,
                    publicationRevision: nextRevision
                )
                try YuGiOhCatalog.validateTransition(
                    from: previousCatalog,
                    to: nextCatalog,
                    reviewedSameSnapshot: previousRevision == nextRevision
                )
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
        await loadInitialActiveReleaseIfNeeded()
        _ = await channel.refreshAtLaunch()
    }

    func refreshOnForeground() async {
        await loadInitialActiveReleaseIfNeeded()
        _ = await channel.refreshOnForeground()
    }

    @discardableResult
    func refresh(force: Bool = false) async -> CatalogChannelRefreshResult {
        await loadInitialActiveReleaseIfNeeded()
        return await channel.refresh(force: force)
    }

    @discardableResult
    func reconcilePendingActivation() async -> CatalogChannelRefreshResult {
        await loadInitialActiveReleaseIfNeeded()
        return await channel.reconcilePendingActivation()
    }

    func hasPendingActivation() async -> Bool {
        await channel.hasPendingActivation()
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func loadInitialActiveReleaseIfNeeded() async {
        guard !didSyncInitialActiveRelease else { return }
        if channel.rolloutMode == .remoteAuthority {
            guard authorizationSource != nil else { return }
            guard !(await channel.hasPendingActivation()) else { return }
        }
        didSyncInitialActiveRelease = true
        guard let release = await channel.activeRelease() else { return }
        do {
            let revision = release.pointer.payload.revision
            let catalog = try Self.decodeCatalog(
                manifest: release.manifest,
                shardURLsByID: release.shardURLsByID,
                publicationRevision: revision
            )
            let snapshot = Self.makeSnapshot(
                catalog: catalog,
                revision: revision
            )
            _ = snapshot.priceAuthority?.identityByPriceKey
            activeCatalog = catalog
            activeRevision = revision
            cachedSnapshot = snapshot
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                .error("Yu-Gi-Oh! v2 active sharded release failed decode on load: \(String(describing: error), privacy: .public)")
        }
    }

    private func handleChannelActivation(_ activated: CatalogActivatedRelease) async -> Bool {
        let revision = activated.pointer.payload.revision
        let catalog: YuGiOhCatalog
        do {
            catalog = try Self.decodeCatalog(
                manifest: activated.manifest,
                shardURLsByID: activated.shardURLsByID,
                publicationRevision: revision
            )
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

        didSyncInitialActiveRelease = true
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
                return try Data(contentsOf: url, options: .mappedIfSafe)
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
        let baseEndpoint = try YuGiOhCatalogBootstrap.productionEndpoint(
            bundle.object(forInfoDictionaryKey: "YUGIOH_CATALOG_BASE_URL") as? String
        )
        let originBase = baseEndpoint
            .deletingLastPathComponent() // current.json -> yugioh/v1
            .deletingLastPathComponent() // v1 -> yugioh
            .deletingLastPathComponent() // yugioh -> site root
        let v2PointerURL = originBase.appendingPathComponent("yugioh/v2/current.json", isDirectory: false)

        guard let bundledSeedURL = YuGiOhBundledLaunch.seedURL(bundle: bundle) else {
            throw ConfigurationError.seed
        }
        let legacyAnchorBytes = try Data(contentsOf: bundledSeedURL, options: .mappedIfSafe)
        let legacyAnchorSHA256 = CatalogChannelWire.sha256Hex(legacyAnchorBytes)

        let rootBase = applicationSupportURL
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let rootURL = rootBase.appendingPathComponent("YuGiOhCatalogV2", isDirectory: true)

        let coordinator = YuGiOhCatalogV2Coordinator(
            rootURL: rootURL,
            endpoint: v2PointerURL,
            siteBaseURL: originBase,
            keys: keys,
            requireProductionKey: true,
            rolloutMode: mode,
            bundledFallback: bundled,
            legacyV1AnchorSHA256: legacyAnchorSHA256
        )
        return YuGiOhGameRuntime(
            catalog: bundled,
            activationSourceOverride: coordinator,
            catalogProvider: { await coordinator.catalog() }
        ).runtime
    }
}
