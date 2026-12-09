import CryptoKit
import Foundation
import OSLog

/// Lorcana on the shared signed v2 channel (Stage 3.8, Track C1).
///
/// `scripts/lorcana_catalog_v2.py` shards the reviewed seed: a metadata shard,
/// a canonical-card shard, the exact `discovery.json` bytes as a supplement,
/// and one set shard per provider set code. This reader rebuilds the same
/// records and hands them to `LorcanaDiscoveryCatalog`, so every Lorcana rule
/// (footer families, physical universes, finishes, market mappings) is the one
/// the plain bundled catalog already uses.
enum LorcanaCatalogV2 {
    static let game = "lorcana"
    /// The generated bundled seed: the unsigned bundled manifest plus raw
    /// DEFLATE shards, written by the "Generate Lorcana v2 Seed" build phase.
    static let seedDirectory = "LorcanaCatalogV2Seed"
    static let shardSchemaVersion = 1

    enum LoadError: Error, Equatable {
        case missingSeed
        case unexpectedShard(String)
        case missingShard(String)
        case invalidShard(String)
        case discoveryBindingMismatch
    }

    private struct Meta: Decodable {
        let schemaVersion: Int
        let reviewedAt: Date
        let discoverySHA256: String
        let corrections: [LorcanaPhysicalCorrection]
    }

    private struct Cards: Decodable {
        let schemaVersion: Int
        let canonicalCards: [LorcanaCanonicalCard]
    }

    private struct SetShard: Decodable {
        let schemaVersion: Int
        let providerSetCode: String
        let printFamilies: [LorcanaPrintFamily]
        let physicalPrintings: [LorcanaPhysicalPrinting]
        let universes: [LorcanaPhysicalUniverse]
    }

    /// The discovery bytes and physical manifest a verified v2 manifest names.
    /// `loadShard` must return bytes already checked against the entry's hash.
    static func records(
        manifest: VerifiedCatalogManifest,
        loadShard: (CatalogShardEntry) throws -> Data
    ) throws -> (discovery: Data, physical: LorcanaPhysicalCatalogManifest) {
        guard manifest.payload.game == game else { throw LoadError.unexpectedShard("game") }
        var meta: Meta?, cards: Cards?, discovery: Data?
        var families: [LorcanaPrintFamily] = [], printings: [LorcanaPhysicalPrinting] = []
        var universes: [LorcanaPhysicalUniverse] = []
        var setCodes = Set<String>()
        let decoder = JSONDecoder()
        for entry in manifest.payload.shards {
            let data = try loadShard(entry)
            guard data.count == entry.bytes, CatalogChannelWire.sha256Hex(data) == entry.sha256 else {
                throw LoadError.invalidShard(entry.id)
            }
            do {
                switch (entry.kind, entry.id) {
                case (.metadata, "meta") where meta == nil:
                    meta = try decoder.decode(Meta.self, from: data)
                case (.cards, "cards") where cards == nil:
                    cards = try decoder.decode(Cards.self, from: data)
                case (.supplement, "discovery") where discovery == nil:
                    discovery = data
                case (.set, let id) where id.hasPrefix("set:"):
                    let shard = try decoder.decode(SetShard.self, from: data)
                    guard shard.schemaVersion == shardSchemaVersion, id == "set:" + shard.providerSetCode,
                          entry.partitionKey == shard.providerSetCode, setCodes.insert(shard.providerSetCode).inserted,
                          !shard.printFamilies.isEmpty,
                          shard.printFamilies.allSatisfy({ $0.providerSetCode == shard.providerSetCode }),
                          shard.physicalPrintings.allSatisfy({ $0.providerSetCode == shard.providerSetCode }) else {
                        throw LoadError.invalidShard(id)
                    }
                    families += shard.printFamilies
                    printings += shard.physicalPrintings
                    universes += shard.universes
                default:
                    throw LoadError.unexpectedShard(entry.id)
                }
            } catch let error as LoadError {
                throw error
            } catch {
                throw LoadError.invalidShard(entry.id)
            }
        }
        guard let meta, meta.schemaVersion == shardSchemaVersion else { throw LoadError.missingShard("meta") }
        guard let cards, cards.schemaVersion == shardSchemaVersion else { throw LoadError.missingShard("cards") }
        guard let discovery else { throw LoadError.missingShard("discovery") }
        guard !setCodes.isEmpty else { throw LoadError.missingShard("set") }
        // The same binding `LorcanaDiscoveryCatalog.loadBundledMarket` checks.
        guard CatalogChannelWire.sha256Hex(discovery) == meta.discoverySHA256 else {
            throw LoadError.discoveryBindingMismatch
        }
        return (discovery, LorcanaPhysicalCatalogManifest(schemaVersion: 2, reviewedAt: meta.reviewedAt,
            printFamilies: families, canonicalCards: cards.canonicalCards, physicalPrintings: printings,
            universes: universes, corrections: meta.corrections))
    }

    static func catalog(
        manifest: VerifiedCatalogManifest,
        asOf: Date = .now,
        loadShard: (CatalogShardEntry) throws -> Data
    ) throws -> LorcanaDiscoveryCatalog {
        let records = try records(manifest: manifest, loadShard: loadShard)
        return try LorcanaDiscoveryCatalog(data: records.discovery, asOf: asOf, reviewedManifest: records.physical)
    }

    /// A hosted revision may add and correct records, never drop or re-identify
    /// one: the rules the signed v1 Lorcana store already applied.
    static func validateTransition(from prior: LorcanaDiscoveryCatalog, to next: LorcanaDiscoveryCatalog) throws {
        guard let physical = next.registry.physicalCatalog, prior.registry.physicalCatalog != nil else {
            throw LorcanaPhysicalCatalog.ValidationError.invalidTransition
        }
        try physical.validateTransition(from: prior.registry)
        guard physical.manifest.reviewedAt >= prior.registry.physicalCatalog!.manifest.reviewedAt else {
            throw LorcanaPhysicalCatalog.ValidationError.invalidTransition
        }
    }

    static func snapshot(_ catalog: LorcanaDiscoveryCatalog, revision: Int) -> GameCatalogSnapshot {
        let runtime = catalog.runtime
        return GameCatalogSnapshot(revision: revision, catalog: catalog, recognizer: runtime.recognizer!,
            variantPolicy: runtime.variantPolicy, browse: runtime.browse, importer: runtime.importer,
            priceAuthority: runtime.priceAuthority, capabilities: runtime.descriptor.capabilities)
    }
}

/// The bundled v2 seed. A generated seed is unsigned; its manifest digest is
/// the anchor the first hosted revision names as `checkpointBaseSHA256`. A
/// refreshed seed bundles the exact signed manifest of an approved hosted
/// revision, verified against the production pin, and becomes the baseline:
/// later revisions chain to it through `ancestors`.
enum LorcanaCatalogV2Seed {
    typealias Keys = () throws -> [String: Curve25519.Signing.PublicKey]

    static func manifest(bundle: Bundle = .main, keys: Keys = { try LorcanaCatalogV2Keys.productionKeys() }) throws
        -> (manifest: VerifiedCatalogManifest, directory: URL) {
        guard let directory = bundle.url(forResource: LorcanaCatalogV2.seedDirectory, withExtension: nil) else {
            throw LorcanaCatalogV2.LoadError.missingSeed
        }
        let limit = CatalogV2Limits.forGame(LorcanaCatalogV2.game).maximumManifestBytes
        let data = try read(directory.appendingPathComponent("manifest.json"), limit: limit)
        guard isSignedEnvelope(data) else {
            return (try CatalogChannelWire.verifyUnsignedManifest(data, expectedGame: LorcanaCatalogV2.game), directory)
        }
        // A bundled signature never expires: the build verified it was published.
        return (try CatalogChannelWire.verifyManifestEnvelope(data, expectedGame: LorcanaCatalogV2.game, keys: keys(),
                                                              now: .distantFuture), directory)
    }

    /// The hosted revision a refreshed seed carries, or nil for a generated seed.
    static func revision(_ manifest: VerifiedCatalogManifest) -> Int? {
        manifest.envelope == nil ? nil : manifest.payload.revision
    }

    /// Published envelopes are canonical JSON, so they start with their first
    /// sorted key. This only picks the verifier; a wrong guess fails closed.
    static func isSignedEnvelope(_ data: Data) -> Bool {
        data.starts(with: Data(#"{"keyID":""#.utf8))
    }

    static func load(bundle: Bundle = .main, asOf: Date = .now,
                     keys: Keys = { try LorcanaCatalogV2Keys.productionKeys() }) throws
        -> (manifest: VerifiedCatalogManifest, catalog: LorcanaDiscoveryCatalog) {
        let (manifest, directory) = try manifest(bundle: bundle, keys: keys)
        let catalog = try LorcanaCatalogV2.catalog(manifest: manifest, asOf: asOf) { entry in
            let compressed = try read(directory.appendingPathComponent(entry.path + ".deflate"),
                                      limit: entry.bytes + entry.bytes / 100 + 64)
            // Lorcana and Magic share the 16 MiB shard cap the inflater enforces.
            return try MagicCatalogV2Seed.inflateShard(compressed, expectedSize: entry.bytes)
        }
        return (manifest, catalog)
    }

    /// The app bundle's seed, decoded once. Remote authority launches from it
    /// instead of the plain bundled catalog, which then is never decoded.
    static let main: Result<(manifest: VerifiedCatalogManifest, catalog: LorcanaDiscoveryCatalog), Error> =
        Result { try load() }

    private static func read(_ url: URL, limit: Int) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let bytes = try file.read(upToCount: limit + 1), !bytes.isEmpty, bytes.count <= limit else {
            throw LorcanaCatalogV2.LoadError.missingSeed
        }
        return bytes
    }
}

/// The production signing pin slot for the Lorcana v2 channel.
///
/// Owner item O4: the dedicated production key is generated when the first
/// Lorcana publication is ready, and only its public half is committed here.
/// Until then the slot is empty and production use is refused: no channel is
/// built, so no hosted pointer can be trusted.
enum LorcanaCatalogV2Keys {
    enum PinError: Error, Equatable {
        case productionKeyNotProvisioned
        case invalidPin(String)
    }

    /// Key ID (`lorcana-production-<date>-<nn>`) to its raw Ed25519 public key in
    /// base64url. Rollout is controlled independently by the bootstrap configuration.
    static let productionPins: [String: String] = [
        "lorcana-production-2026-12-07-01": "nZSopgyB1adDP6jpoBod6JVuOAYLC7jY4J2QwB-bfwo",
    ]

    static func productionKeys(pins: [String: String] = productionPins) throws -> [String: Curve25519.Signing.PublicKey] {
        guard !pins.isEmpty else { throw PinError.productionKeyNotProvisioned }
        var keys: [String: Curve25519.Signing.PublicKey] = [:]
        for (id, encoded) in pins {
            guard id.range(of: "^lorcana-production-[a-z0-9][a-z0-9-]{1,40}$", options: .regularExpression) != nil,
                  let raw = CatalogChannelWire.decodeURL(encoded), raw.count == 32,
                  let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else {
                throw PinError.invalidPin(id)
            }
            keys[id] = key
        }
        return keys
    }
}

/// Delivers signed Lorcana v2 revisions through `CatalogReleaseChannel`.
///
/// Shadow validation downloads and checks each hosted revision against the
/// bundled catalog and never installs it; the bundled catalog stays the
/// authority. Remote authority installs a revision only after the collection
/// accepts its snapshot, and restores the last acknowledged revision offline.
actor LorcanaCatalogV2Coordinator: GameCatalogActivationSource {
    nonisolated let game: CardGame = .lorcana

    private final class ChannelBridge: @unchecked Sendable {
        weak var coordinator: LorcanaCatalogV2Coordinator?
    }

    let channel: CatalogReleaseChannel
    private let bundled: LorcanaDiscoveryCatalog
    private var active: LorcanaDiscoveryCatalog
    private var activeRevision = 0
    private var cachedSnapshot: GameCatalogSnapshot
    private var initialLoad: Task<Void, Never>?
    private var deferredLaunchRefreshUntilBind = false
    private var continuations: [UUID: AsyncStream<GameCatalogSnapshot>.Continuation] = [:]
    private weak var authorizationSource: CollectionAuthorizedActivationSource?

    init(
        rootURL: URL,
        endpoint: URL?,
        siteBaseURL: URL? = nil,
        keys: [String: Curve25519.Signing.PublicKey],
        requireProductionKey: Bool = true,
        rolloutMode: CatalogChannelRolloutMode,
        bundled: LorcanaDiscoveryCatalog,
        bundledManifest: VerifiedCatalogManifest,
        cooldown: TimeInterval = 15 * 60,
        configuration: URLSessionConfiguration = .ephemeral,
        shardStore: CatalogShardStore? = nil,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        // A refreshed seed is a hosted revision: nothing older may replace it.
        let seedRevision = LorcanaCatalogV2Seed.revision(bundledManifest)
        self.bundled = bundled
        self.active = bundled
        self.activeRevision = seedRevision ?? 0
        self.cachedSnapshot = LorcanaCatalogV2.snapshot(bundled, revision: seedRevision ?? 0)
        let bridge = ChannelBridge()
        channel = CatalogReleaseChannel(
            game: LorcanaCatalogV2.game,
            rootURL: rootURL,
            endpoint: endpoint,
            siteBaseURL: siteBaseURL,
            keys: keys,
            requireProductionKey: requireProductionKey,
            limits: CatalogV2Limits.forGame(LorcanaCatalogV2.game),
            rolloutMode: rolloutMode,
            bundledAnchorSHA256: bundledManifest.manifestEnvelopeSHA256,
            bundledCapturedAt: CatalogChannelWire.parseISOUTC(bundledManifest.payload.capturedAt),
            minimumBaselineRevision: seedRevision == nil ? nil : { seedRevision },
            cooldown: cooldown,
            configuration: configuration,
            shardStore: shardStore,
            now: now,
            validateTransition: { [bridge] _, staged in
                let next = try Self.decode(manifest: staged.manifest, shardURLsByID: staged.shardURLsByID)
                let baseline = await bridge.coordinator?.currentCatalog() ?? bundled
                try LorcanaCatalogV2.validateTransition(from: baseline, to: next)
            },
            onActivate: { [bridge] activated in
                guard let coordinator = bridge.coordinator else { return false }
                return await coordinator.handleActivation(activated)
            }
        )
        bridge.coordinator = self
    }

    var rolloutMode: CatalogChannelRolloutMode { channel.rolloutMode }

    func bindAuthorizedSource(_ source: CollectionAuthorizedActivationSource) async {
        guard source.storageIsCurrent() else { return }
        authorizationSource = source
        if deferredLaunchRefreshUntilBind {
            deferredLaunchRefreshUntilBind = false
            Task { await self.refreshAtLaunch() }
        }
    }

    func catalog() async -> LorcanaDiscoveryCatalog {
        await loadInitialActiveReleaseIfNeeded()
        return active
    }

    func currentSnapshot() async -> GameCatalogSnapshot? {
        await loadInitialActiveReleaseIfNeeded()
        return cachedSnapshot
    }

    func activationSnapshots() -> AsyncStream<GameCatalogSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: GameCatalogSnapshot.self,
                                                             bufferingPolicy: .bufferingNewest(1))
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.removeContinuation(id) } }
        return stream
    }

    func refreshAtLaunch() async {
        if needsAcceptance {
            deferredLaunchRefreshUntilBind = true
            return
        }
        await loadInitialActiveReleaseIfNeeded()
        _ = await channel.refreshAtLaunch()
    }

    func refreshOnForeground() async {
        guard !needsAcceptance else { return }
        await loadInitialActiveReleaseIfNeeded()
        _ = await channel.refreshOnForeground()
    }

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

    /// Remote authority downloads nothing until the collection can accept it.
    private var needsAcceptance: Bool { channel.rolloutMode == .remoteAuthority && authorizationSource == nil }

    private func currentCatalog() -> LorcanaDiscoveryCatalog { active }

    private func removeContinuation(_ id: UUID) { continuations.removeValue(forKey: id) }

    private func loadInitialActiveReleaseIfNeeded() async {
        if let initialLoad { return await initialLoad.value }
        // Shadow validation never acknowledges a revision, so nothing restores.
        guard channel.rolloutMode == .remoteAuthority, authorizationSource != nil else { return }
        let task = Task { await self.loadInitialActiveRelease() }
        initialLoad = task
        await task.value
    }

    /// Restores the last acknowledged revision, so an offline relaunch keeps the
    /// catalog the collection already accepted.
    private func loadInitialActiveRelease() async {
        let baseline = active
        do {
            let restored = try await channel.withLastAcknowledgedRelease { release -> (LorcanaDiscoveryCatalog, Int) in
                let catalog = try Self.decode(manifest: release.manifest, shardURLsByID: release.shardURLsByID)
                try LorcanaCatalogV2.validateTransition(from: baseline, to: catalog)
                return (catalog, release.pointer.payload.revision)
            }
            if let (catalog, revision) = restored, revision > activeRevision {
                install(catalog, revision: revision)
            }
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                .error("Lorcana v2 acknowledged release failed to load: \(String(describing: error), privacy: .public)")
        }
    }

    private func handleActivation(_ activated: CatalogActivatedRelease) async -> Bool {
        await loadInitialActiveReleaseIfNeeded()
        let revision = activated.pointer.payload.revision
        let next: LorcanaDiscoveryCatalog
        do {
            next = try Self.decode(manifest: activated.manifest, shardURLsByID: activated.shardURLsByID)
            // A pending release can outlive the catalog it was staged against.
            guard revision > activeRevision else { throw LorcanaPhysicalCatalog.ValidationError.invalidTransition }
            try LorcanaCatalogV2.validateTransition(from: active, to: next)
        } catch {
            return false
        }
        let snapshot = LorcanaCatalogV2.snapshot(next, revision: revision)
        guard let authorizationSource, await authorizationSource.installSnapshot(snapshot) else { return false }
        install(next, revision: revision, snapshot: snapshot)
        return true
    }

    private func install(_ catalog: LorcanaDiscoveryCatalog, revision: Int, snapshot: GameCatalogSnapshot? = nil) {
        let snapshot = snapshot ?? LorcanaCatalogV2.snapshot(catalog, revision: revision)
        active = catalog
        activeRevision = revision
        cachedSnapshot = snapshot
        for continuation in continuations.values { continuation.yield(snapshot) }
    }

    private static func decode(manifest: VerifiedCatalogManifest, shardURLsByID: [String: URL]) throws
        -> LorcanaDiscoveryCatalog {
        try LorcanaCatalogV2.catalog(manifest: manifest) { entry in
            guard let url = shardURLsByID[entry.id] else { throw LorcanaCatalogV2.LoadError.missingShard(entry.id) }
            return try Data(contentsOf: url, options: .mappedIfSafe)
        }
    }
}

/// Opt-in bootstrap (`LORCANA_CATALOG_V2_ENABLED`, `LORCANA_CATALOG_V2_ROLLOUT_MODE`).
/// Off by default: the plain bundled catalog stays the only Lorcana authority.
enum LorcanaCatalogV2Bootstrap {
    static let productionBaseURL = URL(string: "https://catalog.scan-stash.com")!
    static let stagingBaseURL = URL(string: "https://catalog-staging.scan-stash.com")!

    enum ConfigurationError: Error, Equatable { case mode }

    static func isEnabled(bundle: Bundle = .main) -> Bool {
        if let flag = bundle.object(forInfoDictionaryKey: "LORCANA_CATALOG_V2_ENABLED") as? Bool { return flag }
        guard let text = bundle.object(forInfoDictionaryKey: "LORCANA_CATALOG_V2_ENABLED") as? String else { return false }
        return ["1", "true", "yes"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func rolloutMode(_ raw: String?) throws -> CatalogChannelRolloutMode {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" {
        case "", "disabled": return .disabled
        case "shadowValidation": return .shadowValidation
        case "remoteAuthority": return .remoteAuthority
        default: throw ConfigurationError.mode
        }
    }

    /// Local-signing builds may read staging; every other value means production.
    static func originBase(_ raw: String?, allowsStaging: Bool) -> URL {
        if allowsStaging, let raw, [stagingBaseURL.absoluteString, stagingBaseURL.absoluteString + "/"].contains(raw) {
            return stagingBaseURL
        }
        return productionBaseURL
    }

    static func pointerURL(base: URL) -> URL {
        base.appendingPathComponent("lorcana/v2/current.json", isDirectory: false)
    }

    /// Whether launch registers the v2 seed rather than the plain bundled
    /// catalog, so the launch prewarm decodes only the one it will use.
    static func launchesFromSeed(
        bundle: Bundle = .main,
        keys: () throws -> [String: Curve25519.Signing.PublicKey] = { try LorcanaCatalogV2Keys.productionKeys() }
    ) -> Bool {
        guard isEnabled(bundle: bundle),
              (try? rolloutMode(bundle.object(forInfoDictionaryKey: "LORCANA_CATALOG_V2_ROLLOUT_MODE") as? String))
                == .remoteAuthority else { return false }
        return (try? keys()) != nil
    }

    /// The runtime the app registers, or nil to keep the plain bundled catalog.
    /// Every v2 failure, including the empty production pin, falls back to it.
    static func configuredRuntime(
        bundled: () throws -> LorcanaDiscoveryCatalog = { try LorcanaDiscoveryCatalog.bundledMarket.get() },
        bundle: Bundle = .main,
        applicationSupportURL: URL? = nil,
        keys: () throws -> [String: Curve25519.Signing.PublicKey] = { try LorcanaCatalogV2Keys.productionKeys() },
        requireProductionKey: Bool = true
    ) -> CardGameRuntime? {
        guard isEnabled(bundle: bundle) else { return nil }
        do {
            let mode = try rolloutMode(bundle.object(forInfoDictionaryKey: "LORCANA_CATALOG_V2_ROLLOUT_MODE") as? String)
            guard mode != .disabled else { return nil }
            let keys = try keys()
            #if LOCAL_ONLY_SIGNING
            let allowsStaging = true
            #else
            let allowsStaging = false
            #endif
            let base = originBase(bundle.object(forInfoDictionaryKey: "LORCANA_CATALOG_BASE_URL") as? String,
                                  allowsStaging: allowsStaging)
            // Shadow keeps the plain bundled catalog as authority and needs only the
            // seed's anchor. Remote authority runs on the seed itself and never
            // decodes the plain catalog.
            let manifest: VerifiedCatalogManifest, baseline: LorcanaDiscoveryCatalog
            if mode == .shadowValidation {
                manifest = try LorcanaCatalogV2Seed.manifest(bundle: bundle, keys: { keys }).manifest
                baseline = try bundled()
            } else if bundle == .main {
                (manifest, baseline) = try LorcanaCatalogV2Seed.main.get()
            } else {
                (manifest, baseline) = try LorcanaCatalogV2Seed.load(bundle: bundle, keys: { keys })
            }
            let root = (applicationSupportURL ?? FileManager.default.urls(for: .applicationSupportDirectory,
                in: .userDomainMask)[0]).appendingPathComponent("LorcanaCatalogV2", isDirectory: true)
                .appendingPathComponent(mode == .shadowValidation ? "shadow" : "authority", isDirectory: true)
            let coordinator = LorcanaCatalogV2Coordinator(rootURL: root, endpoint: pointerURL(base: base),
                siteBaseURL: base, keys: keys, requireProductionKey: requireProductionKey, rolloutMode: mode,
                bundled: baseline, bundledManifest: manifest)
            return runtime(baseline, coordinator: coordinator)
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                .error("Lorcana v2 not started; the bundled catalog stays in use: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    static func runtime(_ catalog: LorcanaDiscoveryCatalog, coordinator: LorcanaCatalogV2Coordinator) -> CardGameRuntime {
        let base = catalog.runtime
        var pricing = base.pricing as? LorcanaPriceAdapter
        pricing?.activationSource = coordinator
        return CardGameRuntime(descriptor: base.descriptor, variantPolicy: base.variantPolicy,
            pricing: pricing ?? base.pricing, recognizer: base.recognizer, catalog: base.catalog, browse: base.browse,
            importer: base.importer, priceAuthority: base.priceAuthority, activationSource: coordinator,
            requiresLaunchActivation: false)
    }
}
