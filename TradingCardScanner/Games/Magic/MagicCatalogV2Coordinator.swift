import CryptoKit
import Foundation
import OSLog

/// Delivers signed Magic v2 revisions through the shared `CatalogReleaseChannel`
/// (Stage 4, PR 4.5).
///
/// The bundled seed is the signed, approved envelope of a published revision.
/// Its envelope digest is the only fresh-install anchor, so a hosted revision
/// installs only if its manifest names that digest as parent or ancestor.
///
/// Both modes activate hosted revisions locally; they differ in who
/// acknowledges. In local shadow, live Scryfall stays authoritative and the
/// local catalog only answers for comparison, so activation needs no
/// collection approval. In local authority, the collection must accept each
/// revision before the channel acknowledges it and advances its ETag.
///
/// Each mode keeps its own channel state under `rootURL`: a revision that
/// shadow acknowledged without collection approval must never restore as the
/// authority catalog.
actor MagicCatalogV2Coordinator {
    enum Mode: Sendable, Equatable {
        case localShadow
        case localAuthority
    }

    enum TransitionError: Error, Equatable {
        case revisionNotNewer
        case migrationHistoryDropped
    }

    private final class ChannelBridge: @unchecked Sendable {
        weak var coordinator: MagicCatalogV2Coordinator?
    }

    nonisolated let mode: Mode
    let channel: CatalogReleaseChannel
    private let legacyShadowRootURL: URL?
    private let bundled: MagicCatalogV2
    private var active: MagicCatalogV2
    private var initialLoad: Task<Void, Never>?
    private var deferredLaunchRefreshUntilBind = false
    private var acceptRevision: (@Sendable (MagicCatalogV2) async -> Bool)?
    private var continuations: [UUID: AsyncStream<MagicCatalogV2>.Continuation] = [:]

    init(
        rootURL: URL,
        endpoint: URL?,
        siteBaseURL: URL? = nil,
        keys: [String: Curve25519.Signing.PublicKey],
        requireProductionKey: Bool = true,
        mode: Mode,
        bundled: MagicCatalogV2,
        cooldown: TimeInterval = 15 * 60,
        configuration: URLSessionConfiguration = .ephemeral,
        shardStore: CatalogShardStore? = nil,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.mode = mode
        self.legacyShadowRootURL = mode == .localAuthority ? Self.channelRoot(rootURL, mode: .localShadow) : nil
        self.bundled = bundled
        self.active = bundled
        let bridge = ChannelBridge()
        let bundledManifest = bundled.manifest
        self.channel = CatalogReleaseChannel(
            game: "magic",
            rootURL: Self.channelRoot(rootURL, mode: mode),
            endpoint: endpoint,
            siteBaseURL: siteBaseURL,
            keys: keys,
            requireProductionKey: requireProductionKey,
            limits: CatalogV2Limits.forGame("magic"),
            // Shadow activates too: the local catalog must follow hosted
            // revisions to be compared with live answers.
            rolloutMode: .remoteAuthority,
            bundledAnchorSHA256: bundledManifest.manifestEnvelopeSHA256,
            bundledCapturedAt: CatalogChannelWire.parseISOUTC(bundledManifest.payload.capturedAt),
            // The shadow store must fetch and verify the hosted release it shadows.
            skipsDownloadOfBundledRelease: mode == .localAuthority,
            cooldown: cooldown,
            configuration: configuration,
            shardStore: shardStore,
            now: now,
            validateTransition: { [bridge] _, staged in
                let next = try Self.decode(manifest: staged.manifest, shardURLsByID: staged.shardURLsByID)
                let baseline = await bridge.coordinator?.currentCatalog() ?? bundled
                try Self.validateTransition(from: baseline, to: next)
            },
            onActivate: { [bridge] activated in
                guard let coordinator = bridge.coordinator else { return false }
                return await coordinator.handleActivation(activated)
            }
        )
        bridge.coordinator = self
    }

    /// Local authority installs nothing until the collection can accept it.
    func bind(acceptRevision: @escaping @Sendable (MagicCatalogV2) async -> Bool) {
        self.acceptRevision = acceptRevision
        if deferredLaunchRefreshUntilBind {
            deferredLaunchRefreshUntilBind = false
            Task { await self.refreshAtLaunch() }
        }
    }

    func catalog() async -> MagicCatalogV2 {
        await loadInitialActiveReleaseIfNeeded()
        return active
    }

    func activations() -> AsyncStream<MagicCatalogV2> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: MagicCatalogV2.self, bufferingPolicy: .bufferingNewest(1)
        )
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    @discardableResult
    func refreshAtLaunch() async -> CatalogChannelRefreshResult {
        if needsAcceptance {
            deferredLaunchRefreshUntilBind = true
            return .disabled
        }
        await loadInitialActiveReleaseIfNeeded()
        return await channel.refreshAtLaunch()
    }

    @discardableResult
    func refreshOnForeground() async -> CatalogChannelRefreshResult {
        guard !needsAcceptance else { return .disabled }
        await loadInitialActiveReleaseIfNeeded()
        return await channel.refreshOnForeground()
    }

    /// Local authority downloads nothing until `bind`, so a revision is never
    /// staged against a collection that cannot accept it yet.
    @discardableResult
    func refresh(force: Bool = false) async -> CatalogChannelRefreshResult {
        guard !needsAcceptance else { return .disabled }
        await loadInitialActiveReleaseIfNeeded()
        return await channel.refresh(force: force)
    }

    @discardableResult
    func reconcilePendingActivation() async -> CatalogChannelRefreshResult {
        guard !needsAcceptance else { return .disabled }
        await loadInitialActiveReleaseIfNeeded()
        return await channel.reconcilePendingActivation()
    }

    static func channelRoot(_ rootURL: URL, mode: Mode) -> URL {
        rootURL.appendingPathComponent(mode == .localShadow ? "local-shadow" : "local-authority", isDirectory: true)
    }

    private var needsAcceptance: Bool { mode == .localAuthority && acceptRevision == nil }

    private func currentCatalog() -> MagicCatalogV2 { active }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func loadInitialActiveReleaseIfNeeded() async {
        if let initialLoad { return await initialLoad.value }
        if needsAcceptance { return }
        let task = Task { await self.loadInitialActiveRelease() }
        initialLoad = task
        await task.value
    }

    /// Restores the last acknowledged revision, so a relaunch without a
    /// network keeps the catalog the collection already accepted.
    private func loadInitialActiveRelease() async {
        // At authority cutover, remove any superseded shadow-mode store so it
        // does not linger against the replaceable-storage budget (PR 4.5).
        if let legacyShadowRootURL, FileManager.default.fileExists(atPath: legacyShadowRootURL.path) {
            try? FileManager.default.removeItem(at: legacyShadowRootURL)
        }
        let baseline = active
        do {
            let restored = try await channel.withLastAcknowledgedRelease { release in
                let catalog = try Self.decode(manifest: release.manifest, shardURLsByID: release.shardURLsByID)
                try Self.validateTransition(from: baseline, to: catalog, allowingSameRevision: true)
                return catalog
            }
            if let restored {
                active = restored
                if restored.manifest.payload.revision > baseline.manifest.payload.revision {
                    for continuation in continuations.values { continuation.yield(restored) }
                }
            }
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                .error("Magic v2 acknowledged release failed to load: \(String(describing: error), privacy: .public)")
        }
    }

    private func handleActivation(_ activated: CatalogActivatedRelease) async -> Bool {
        await loadInitialActiveReleaseIfNeeded()
        let next: MagicCatalogV2
        do {
            next = try Self.decode(manifest: activated.manifest, shardURLsByID: activated.shardURLsByID)
            // A pending release can outlive the catalog it was staged against.
            try Self.validateTransition(from: active, to: next, allowingSameRevision: true)
        } catch {
            return false
        }
        if mode == .localAuthority {
            guard let acceptRevision, await acceptRevision(next) else { return false }
        }
        active = next
        for continuation in continuations.values { continuation.yield(next) }
        return true
    }

    /// Checks that need only the metadata, Oracle and supplement shards, which
    /// the reader verifies on load. Set shards are verified as they open.
    static func validateTransition(
        from prior: MagicCatalogV2, to next: MagicCatalogV2, allowingSameRevision: Bool = false
    ) throws {
        let priorRevision = prior.manifest.payload.revision
        let nextRevision = next.manifest.payload.revision
        let sameRelease = nextRevision == priorRevision
            && next.manifest.manifestEnvelopeSHA256 == prior.manifest.manifestEnvelopeSHA256
        guard nextRevision > priorRevision || (allowingSameRevision && sameRelease) else {
            throw TransitionError.revisionNotNewer
        }
        guard next.migratedPublishedIDs.isSuperset(of: prior.migratedPublishedIDs) else {
            throw TransitionError.migrationHistoryDropped
        }
    }

    private static func decode(manifest: VerifiedCatalogManifest, shardURLsByID: [String: URL]) throws -> MagicCatalogV2 {
        try MagicCatalogV2(manifest: manifest) { entry in
            guard let url = shardURLsByID[entry.id] else { throw MagicCatalogV2.LoadError.invalidShard(entry.id) }
            return try Data(contentsOf: url, options: .mappedIfSafe)
        }
    }
}
