import CryptoKit
import Foundation

/// An injected, approved-only integration. App defaults intentionally retain
/// the bundle until owner trust configuration and activation acceptance exist.
actor YuGiOhCatalogCoordinator: GameCatalogActivationSource {
    nonisolated var game: CardGame { .yuGiOh }
    enum RefreshResult: Sendable { case disabled, notModified, activated(Int), rejected }
    private let store: YuGiOhCandidateReleaseStore
    private let client: SignedCatalogUpdateClient<YuGiOhCandidateEnvelope>?
    private let endpoint: URL?
    private let configuration: URLSessionConfiguration
    private let keys: [String: Curve25519.Signing.PublicKey]
    private let bundledSHA256: String
    private var task: Task<RefreshResult, Never>?
    private var taskID: UUID?
    private var launched = false
    private var cached: GameCatalogSnapshot?
    private var continuations: [UUID: AsyncStream<GameCatalogSnapshot>.Continuation] = [:]
    #if DEBUG
    private var didCoalesceForTesting: (@Sendable () -> Void)?
    func setCoalescingObserverForTesting(_ observer: @escaping @Sendable () -> Void) {
        didCoalesceForTesting = observer
    }
    #endif

    init(root: URL, keys: [String: Curve25519.Signing.PublicKey], bundledBytes: Data,
         endpoint: URL? = nil, configuration: URLSessionConfiguration = .ephemeral,
         bundledCatalog: YuGiOhCatalog? = nil) throws {
        let bundle = try bundledCatalog ?? YuGiOhCatalog(data: bundledBytes)
        try self.init(root: root, keys: keys, bundledSHA256: YuGiOhReleaseWire.hash(bundledBytes),
            endpoint: endpoint, configuration: configuration, bundledCatalog: bundle)
    }

    init(root: URL, keys: [String: Curve25519.Signing.PublicKey], bundledSHA256: String,
         endpoint: URL? = nil, configuration: URLSessionConfiguration = .ephemeral,
         bundledCatalog: YuGiOhCatalog) throws {
        self.endpoint = endpoint
        self.configuration = configuration.copy() as! URLSessionConfiguration
        self.keys = keys
        self.bundledSHA256 = bundledSHA256
        store = try .init(root: root, keys: keys, bundled: bundledCatalog, state: .approved,
            bundledSHA256: bundledSHA256)
        client = try endpoint.map { try .init(endpoint: $0, configuration: configuration,
            maximumBytes: YuGiOhReleaseWire.maximumEnvelopeBytes) }
    }

    func catalog() async -> YuGiOhCatalog { await store.snapshot().catalog }

    func currentSnapshot() async -> GameCatalogSnapshot? {
        let value = await store.snapshot()
        let revision = value.catalog.publicationRevision ?? 0
        if let cached, cached.revision >= revision { return cached }
        let catalog = value.catalog
        // Delivery snapshots are installed under the ownership lock on the
        // main actor. Build this revision's mappings on the coordinator first.
        _ = value.priceAuthority.identityByPriceKey
        let snapshot = GameCatalogSnapshot(revision: revision, catalog: YuGiOhCatalogAdapter(catalog: catalog),
            recognizer: YuGiOhRecognitionAdapter(catalog: catalog), variantPolicy: YuGiOhVariantPolicy(),
            browse: YuGiOhBrowseAdapter(catalog: catalog), importer: YuGiOhImportAdapter(catalog: catalog),
            priceAuthority: value.priceAuthority, capabilities: YuGiOhGameRuntime.capabilities(for: catalog))
        cached = snapshot
        return snapshot
    }

    func activationSnapshots() -> AsyncStream<GameCatalogSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: GameCatalogSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.remove(id) } }
        return stream
    }
    private func remove(_ id: UUID) { continuations.removeValue(forKey: id) }

    func refreshAtLaunch() async {
        guard !launched else { return }
        launched = true
        _ = await refresh()
    }

    func refresh() async -> RefreshResult {
        guard let client, !Task.isCancelled else { return .disabled }
        let shared: Task<RefreshResult, Never>
        let id: UUID
        if let task, let taskID {
            shared = task; id = taskID
            #if DEBUG
            didCoalesceForTesting?()
            #endif
        }
        else {
            let next = Task { await self.fetch(client) }
            task = next
            id = UUID(); taskID = id
            shared = next
        }
        let result = await withTaskCancellationHandler { await shared.value } onCancel: { shared.cancel() }
        if taskID == id { task = nil; taskID = nil }
        return result
    }

    private func fetch(_ client: SignedCatalogUpdateClient<YuGiOhCandidateEnvelope>) async -> RefreshResult {
        do {
            switch try await client.fetch() {
            case .notModified: return .notModified
            case let .fetched(envelope):
                try Task.checkCancellation()
                return try await catchUp(envelope)
            }
        } catch {
            await client.resetConditionalState()
            return .rejected
        }
    }

    /// Follow only signed revision locators at the configured origin. Retained
    /// envelopes are bounded by both count and aggregate catalog bytes. Nothing
    /// is staged until the entire missing chain has been fetched and verified.
    private func catchUp(_ head: YuGiOhCandidateEnvelope) async throws -> RefreshResult {
        _ = await store.snapshot()
        let active = await store.activeRelease()
        let anchor = active?.release.sha256 ?? bundledSHA256
        var manifest = try YuGiOhReleaseWire.verify(head, keys: keys, state: .approved, now: .now)
        if manifest.revision <= (active?.release.revision ?? 0) { return try await activate(head) }
        if manifest.canInstallCheckpoint(after: active?.release, bundleSHA256: bundledSHA256) {
            return try await activate(head)
        }
        var chain = [head]
        var total = head.catalog.count
        while manifest.parentSHA256 != anchor || (manifest.parentRevision ?? 0) > (active?.release.revision ?? 0) {
            try Task.checkCancellation()
            guard chain.count < 32, let revision = manifest.parentRevision,
                  revision > (active?.release.revision ?? 0), let endpoint else {
                throw YuGiOhCandidateError.invalidTransition
            }
            let url = endpoint.deletingLastPathComponent()
                .appendingPathComponent("releases/\(revision)/catalog-release.json")
            let ancestorClient = try SignedCatalogUpdateClient<YuGiOhCandidateEnvelope>(endpoint: url,
                configuration: configuration, maximumBytes: YuGiOhReleaseWire.maximumEnvelopeBytes)
            guard case let .fetched(parent) = try await ancestorClient.fetch() else {
                throw YuGiOhCandidateError.invalidTransition
            }
            let parentManifest = try YuGiOhReleaseWire.verify(parent, keys: keys, state: .approved, now: .now)
            guard parentManifest.revision == revision, parentManifest.sha256 == manifest.parentSHA256,
                  total <= 128 * 1_024 * 1_024 - parent.catalog.count else {
                throw YuGiOhCandidateError.invalidTransition
            }
            total += parent.catalog.count
            chain.append(parent)
            manifest = parentManifest
        }
        // Every activation retains the existing parent, revision, immutable
        // identity and timestamp checks and commits a resumable durable slot.
        var result: RefreshResult = .notModified
        for release in chain.reversed() {
            try Task.checkCancellation()
            result = try await activate(release)
        }
        return result
    }

    /// Actor-isolated parsing and signature checks keep the full corpus off the
    /// UI executor. Container-bound consumers still cross the existing atomic
    /// collection/price authority boundary before seeing this snapshot.
    func activate(_ envelope: YuGiOhCandidateEnvelope, now: Date = .now) async throws -> RefreshResult {
        try Task.checkCancellation()
        let result = try await store.stage(envelope, now: now)
        guard case .activated = result, let snapshot = await currentSnapshot() else { return .notModified }
        for continuation in continuations.values { continuation.yield(snapshot) }
        return .activated(snapshot.revision)
    }
}

enum YuGiOhCatalogBootstrap {
    enum ConfigurationError: Error { case mode, keys, origin, seed }

    /// No endpoint or key is supplied by default. Production must explicitly
    /// provide dedicated owner pins and opt into approved authority. Acceptance
    /// launches retain the bundle even in a configured debug build.
    /// Whether `configuredRuntime` would build an approved-delivery runtime or
    /// reject its configuration, as opposed to returning nil. Delivery binds
    /// the decoded bundled seed, so launch keeps the eager path for it.
    static func requestsDelivery(bundle: Bundle = .main) -> Bool {
        #if DEBUG && LOCAL_ONLY_SIGNING
        if YuGiOhAcceptanceLaunch.enabled { return false }
        #endif
        guard let mode = bundle.object(forInfoDictionaryKey: "YUGIOH_CATALOG_ROLLOUT_MODE") as? String else { return false }
        return !mode.isEmpty && mode != "disabled"
    }

    static func configuredCoordinator(
        bundled: YuGiOhCatalog,
        bundle: Bundle = .main,
        applicationSupportURL: URL? = nil
    ) throws -> YuGiOhCatalogCoordinator? {
        #if DEBUG && LOCAL_ONLY_SIGNING
        if YuGiOhAcceptanceLaunch.enabled { return nil }
        #endif
        guard let mode = bundle.object(forInfoDictionaryKey: "YUGIOH_CATALOG_ROLLOUT_MODE") as? String,
              !mode.isEmpty, mode != "disabled" else { return nil }
        guard mode == "approved" else { throw ConfigurationError.mode }
        let keys = try productionKeys(bundle.object(forInfoDictionaryKey: "YUGIOH_CATALOG_PINNED_KEYS") as? String)
        let endpoint = try productionEndpoint(bundle.object(forInfoDictionaryKey: "YUGIOH_CATALOG_BASE_URL") as? String)
        let manifest = try YuGiOhBundledLaunch.verifiedSeedManifest(bundle: bundle)
        guard let bundledSHA256 = manifest.payload.legacyV1AnchorSHA256 else { throw ConfigurationError.seed }
        let rootBase = applicationSupportURL
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = rootBase.appendingPathComponent("YuGiOhApprovedCatalog")
        return try YuGiOhCatalogCoordinator(root: root, keys: keys, bundledSHA256: bundledSHA256,
            endpoint: endpoint, bundledCatalog: bundled)
    }

    static func configuredRuntime(bundled: YuGiOhCatalog, bundle: Bundle = .main) throws -> CardGameRuntime? {
        guard let coordinator = try configuredCoordinator(bundled: bundled, bundle: bundle) else { return nil }
        return YuGiOhGameRuntime(catalog: bundled, coordinator: coordinator).runtime
    }

    static func productionKeys(_ text: String?) throws -> [String: Curve25519.Signing.PublicKey] {
        guard let text, !text.isEmpty else { throw ConfigurationError.keys }
        var result: [String: Curve25519.Signing.PublicKey] = [:]
        let publicTestVector = Data([0xd7,0x5a,0x98,0x01,0x82,0xb1,0x0a,0xb7,0xd5,0x4b,0xfe,0xd3,0xc9,0x64,0x07,0x3a,
                                    0x0e,0xe1,0x72,0xf3,0xda,0xa6,0x23,0x25,0xaf,0x02,0x1a,0x68,0xf7,0x07,0x51,0x1a])
        for entry in text.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = entry.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw ConfigurationError.keys }
            let id = String(parts[0])
            guard id.range(of: "^yugioh-production-[a-z0-9][a-z0-9-]{0,40}$", options: .regularExpression) != nil,
                  result[id] == nil, let bytes = Data(base64Encoded: String(parts[1])), bytes.count == 32,
                  bytes != publicTestVector else { throw ConfigurationError.keys }
            result[id] = try .init(rawRepresentation: bytes)
        }
        guard Set(result.values.map(\.rawRepresentation)).count == result.count else { throw ConfigurationError.keys }
        return result
    }
    static func productionEndpoint(_ text: String?) throws -> URL {
        guard let text, let base = URL(string: text), base.scheme == "https",
              ["scanstash-catalog-prod.web.app", "catalog.scan-stash.com"].contains(base.host ?? ""),
              base.port == nil, base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              base.path.isEmpty || base.path == "/" else { throw ConfigurationError.origin }
        return base.appendingPathComponent("yugioh/v1/current.json")
    }
}
