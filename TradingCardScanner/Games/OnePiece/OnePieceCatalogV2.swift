import CryptoKit
import Foundation
import OnePieceCatalogCore
import OSLog

/// Reassembles the shared channel's verified shards into the existing One Piece catalog contract.
enum OnePieceCatalogV2 {
    static let game = "one-piece"
    static let seedDirectory = "OnePieceCatalogV2Seed"

    enum LoadError: Error, Equatable {
        case invalidManifest
        case missingSeed
        case invalidShard(String)
        case missingShard(String)
    }

    static func validateTransition(from prior: OnePieceCatalogRegistry, to next: OnePieceCatalogRegistry) throws {
        guard prior.release != next.release else { return }
        try OnePieceCatalogCandidateValidator.validate(next.release, previous: prior.release)
    }

    static func registry(release: OnePieceCatalogRelease, manifest: VerifiedCatalogManifest) -> OnePieceCatalogRegistry {
        #if LOCAL_ONLY_SIGNING
        let includeRecordedArtwork = true
        #else
        let includeRecordedArtwork = false
        #endif
        return OnePieceCatalogRegistry(release: release, generation: manifest.payload.generation,
            retrievedAt: .now, includeRecordedArtwork: includeRecordedArtwork)
    }

    private protocol Shard: Decodable {
        var schemaVersion: Int { get }
    }

    private struct Meta: Shard {
        struct Header: Decodable {
            let catalogKind: String
            let generatedAt: String
            let revision: Int
            let rulesVersion: Int
            let schemaVersion: Int
        }
        struct Registry: Decodable {
            let schemaVersion: Int
            let products: [OnePieceProduct]
            let variants: [OnePieceVariantDescriptor]
            let appearances: [OnePieceProductAppearance]
            let corrections: [OnePieceRegistryCorrection]
        }
        let schemaVersion: Int
        let header: Header
        let registry: Registry
    }

    private struct Cards: Shard {
        let schemaVersion: Int
        let canonicalCards: [OnePieceCanonicalCard]
    }

    private struct Indexes: Shard {
        let schemaVersion: Int
        let indexes: OnePieceCatalogIndexes
    }

    private struct Inventories: Shard {
        let schemaVersion: Int
        let inventories: [OnePieceSourceInventory]
    }

    private struct Observations: Shard {
        let schemaVersion: Int
        let observations: [OnePieceSourceObservation]
    }

    private struct SetShard: Shard {
        let schemaVersion: Int
        let setCode: String
        let printings: [OnePiecePhysicalPrinting]
        let artworks: [OnePieceArtwork]
        let observations: [OnePieceSourceObservation]
    }

    /// Verifies only the bundled manifest. Shadow validation needs the seed's
    /// anchor but keeps the v1 catalog as authority, so it decodes no shards.
    static func bundledManifest(bundle: Bundle = .main, keys: [String: Curve25519.Signing.PublicKey] = [:]) throws
        -> (manifest: VerifiedCatalogManifest, root: URL) {
        guard let root = bundle.url(forResource: seedDirectory, withExtension: nil) else {
            throw LoadError.missingSeed
        }
        let manifestBytes = try read(root.appendingPathComponent("manifest.json"),
                                     limit: CatalogV2Limits.forGame(game).maximumManifestBytes)
        if manifestBytes.starts(with: Data(#"{"keyID":""#.utf8)) {
            return (try CatalogChannelWire.verifyManifestEnvelope(manifestBytes, expectedGame: game, keys: keys,
                                                                  now: .distantFuture), root)
        }
        return (try CatalogChannelWire.verifyUnsignedManifest(manifestBytes, expectedGame: game), root)
    }

    static func bundledRelease(bundle: Bundle = .main, keys: [String: Curve25519.Signing.PublicKey] = [:]) throws
        -> (manifest: VerifiedCatalogManifest, release: OnePieceCatalogRelease) {
        let (manifest, root) = try bundledManifest(bundle: bundle, keys: keys)
        let catalog = try release(manifest: manifest) { entry in
            let compressed = try read(root.appendingPathComponent(entry.path + ".deflate"),
                                      limit: entry.bytes + entry.bytes / 100 + 64)
            return try MagicCatalogV2Seed.inflateShard(compressed, expectedSize: entry.bytes)
        }
        return (manifest, catalog)
    }

    private static func read(_ url: URL, limit: Int) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let bytes = try file.read(upToCount: limit + 1), !bytes.isEmpty, bytes.count <= limit else {
            throw LoadError.missingSeed
        }
        return bytes
    }

    static func release(
        manifest: VerifiedCatalogManifest,
        loadShard: (CatalogShardEntry) throws -> Data
    ) throws -> OnePieceCatalogRelease {
        let payload = manifest.payload
        guard payload.game == game, payload.policyVersion == "one-piece-registry-1" else {
            throw LoadError.invalidManifest
        }
        var entries = Dictionary(uniqueKeysWithValues: payload.shards.map { ($0.id, $0) })
        let decoder = JSONDecoder()
        func decode<T: Shard>(_ type: T.Type, entry: CatalogShardEntry) throws -> T {
            let bytes = try loadShard(entry)
            guard bytes.count == entry.bytes, CatalogChannelWire.sha256Hex(bytes) == entry.sha256,
                  let shard = try? decoder.decode(type, from: bytes), shard.schemaVersion == 1 else {
                throw LoadError.invalidShard(entry.id)
            }
            return shard
        }
        func fixed<T: Shard>(_ type: T.Type, id: String, kind: CatalogShardKind) throws -> T {
            guard let entry = entries.removeValue(forKey: id) else { throw LoadError.missingShard(id) }
            guard entry.kind == kind, entry.partitionKey == nil else { throw LoadError.invalidShard(id) }
            return try decode(type, entry: entry)
        }
        let meta = try fixed(Meta.self, id: "meta", kind: .metadata)
        let cards = try fixed(Cards.self, id: "cards", kind: .cards).canonicalCards
        let indexes = try fixed(Indexes.self, id: "indexes", kind: .supplement).indexes
        let inventories = try fixed(Inventories.self, id: "inventories", kind: .supplement).inventories
        var observations = try fixed(Observations.self, id: "unnumbered-observations", kind: .supplement).observations
        guard observations.allSatisfy({ ($0.printedEvidence["number"] ?? "").isEmpty }) else {
            throw LoadError.invalidShard("unnumbered-observations")
        }
        var printings: [OnePiecePhysicalPrinting] = []
        var artworks: [OnePieceArtwork] = []
        for entry in entries.values {
            guard entry.kind == .set, let code = entry.partitionKey, !code.isEmpty, entry.id == "set:" + code else {
                throw LoadError.invalidShard(entry.id)
            }
            let set = try decode(SetShard.self, entry: entry)
            guard set.setCode == code,
                  set.printings.allSatisfy({ $0.canonicalCardID.split(separator: ":").last?.hasPrefix(code + "-") == true }),
                  set.observations.allSatisfy({ $0.printedEvidence["number"]?.hasPrefix(code + "-") == true }),
                  Set(set.printings.map(\.artworkID)) == Set(set.artworks.map(\.id)) else {
                throw LoadError.invalidShard(entry.id)
            }
            printings.append(contentsOf: set.printings)
            artworks.append(contentsOf: set.artworks)
            observations.append(contentsOf: set.observations)
        }
        let header = meta.header
        guard header.catalogKind == game, header.generatedAt == payload.capturedAt,
              payload.summary == ["canonicalCards": .int(cards.count), "printings": .int(printings.count),
                                  "sets": .int(entries.count), "v1Revision": .int(header.revision)] else {
            throw LoadError.invalidManifest
        }
        let registry = OnePieceRegistryDocument(schemaVersion: meta.registry.schemaVersion,
            canonicalCards: cards, artworks: artworks.sorted { $0.id.uuidString < $1.id.uuidString },
            printings: printings.sorted { $0.id.uuidString < $1.id.uuidString }, variants: meta.registry.variants,
            products: meta.registry.products, appearances: meta.registry.appearances, corrections: meta.registry.corrections)
        let release = OnePieceCatalogRelease(schemaVersion: header.schemaVersion, rulesVersion: header.rulesVersion,
            catalogKind: header.catalogKind, revision: header.revision, generatedAt: header.generatedAt,
            registry: registry, observations: observations.sorted { $0.id < $1.id },
            inventories: inventories, indexes: indexes)
        try OnePieceCatalogCandidateValidator.validate(release)
        return release
    }
}

/// Applies the same One Piece runtime adapters to a collection-authorized v2 snapshot.
actor OnePieceCatalogV2Coordinator: GameCatalogActivationSource {
    nonisolated let game: CardGame = .onePiece

    private final class Bridge: @unchecked Sendable {
        weak var coordinator: OnePieceCatalogV2Coordinator?
    }

    let channel: CatalogReleaseChannel
    private let capabilities: CardGameCapabilities
    private let legacySource: (any GameCatalogActivationSource)?
    private var active: OnePieceCatalogRegistry
    private var snapshot: GameCatalogSnapshot
    private var initialLoad: Task<Void, Never>?
    private var deferredLaunchRefresh = false
    private weak var authorization: CollectionAuthorizedActivationSource?
    private var continuations: [UUID: AsyncStream<GameCatalogSnapshot>.Continuation] = [:]

    init(root: URL, endpoint: URL, keys: [String: Curve25519.Signing.PublicKey],
         mode: CatalogChannelRolloutMode, bundledManifest: VerifiedCatalogManifest,
         baseline: OnePieceCatalogRegistry, capabilities: CardGameCapabilities,
         legacySource: (any GameCatalogActivationSource)? = nil,
         configuration: URLSessionConfiguration = .ephemeral, requireProductionKey: Bool = true,
         cooldown: TimeInterval = 15 * 60, shardStore: CatalogShardStore? = nil) {
        active = baseline
        self.capabilities = capabilities
        self.legacySource = legacySource
        let seedRevision = bundledManifest.envelope.map { _ in bundledManifest.payload.revision }
        snapshot = Self.makeSnapshot(baseline, revision: seedRevision ?? 0, capabilities: capabilities)
        let bridge = Bridge()
        channel = CatalogReleaseChannel(game: OnePieceCatalogV2.game, rootURL: root, endpoint: endpoint,
            keys: keys, requireProductionKey: requireProductionKey, rolloutMode: mode,
            bundledAnchorSHA256: bundledManifest.manifestEnvelopeSHA256,
            legacyV1AnchorSHA256: bundledManifest.payload.legacyV1AnchorSHA256,
            bundledCapturedAt: CatalogChannelWire.parseISOUTC(bundledManifest.payload.capturedAt),
            minimumBaselineRevision: seedRevision == nil ? nil : { seedRevision }, cooldown: cooldown,
            configuration: configuration, shardStore: shardStore,
            validateTransition: { [bridge] _, staged in
                let current = await bridge.coordinator?.unrestoredRegistry() ?? baseline
                try OnePieceCatalogV2.validateTransition(from: current,
                    to: Self.decode(manifest: staged.manifest, files: staged.shardURLsByID))
            }, onActivate: { [bridge] activated in
                await bridge.coordinator?.accept(activated) ?? false
            })
        bridge.coordinator = self
    }

    private var needsAuthorization: Bool { channel.rolloutMode == .remoteAuthority && authorization == nil }

    func bindAuthorizedSource(_ source: CollectionAuthorizedActivationSource) async {
        guard source.storageIsCurrent() else { return }
        authorization = source
        await legacySource?.bindAuthorizedSource(source)
        if deferredLaunchRefresh {
            deferredLaunchRefresh = false
            Task { await self.refreshAtLaunch() }
        }
    }

    func registry() async -> OnePieceCatalogRegistry {
        await restoreIfNeeded()
        return active
    }

    private func unrestoredRegistry() -> OnePieceCatalogRegistry { active }

    func currentSnapshot() async -> GameCatalogSnapshot? {
        if let legacySource { return await legacySource.currentSnapshot() }
        await restoreIfNeeded()
        return snapshot
    }

    func activationSnapshots() async -> AsyncStream<GameCatalogSnapshot> {
        if let legacySource { return await legacySource.activationSnapshots() }
        let id = UUID()
        let (events, continuation) = AsyncStream.makeStream(of: GameCatalogSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.removeContinuation(id) } }
        return events
    }

    func refreshAtLaunch() async {
        await legacySource?.refreshAtLaunch()
        if needsAuthorization {
            deferredLaunchRefresh = true
            return
        }
        await restoreIfNeeded()
        _ = await channel.refreshAtLaunch()
    }

    func refreshOnForeground() async {
        await legacySource?.refreshOnForeground()
        guard !needsAuthorization else { return }
        await restoreIfNeeded()
        _ = await channel.refreshOnForeground()
    }

    @discardableResult
    func refresh(force: Bool = false) async -> CatalogChannelRefreshResult {
        guard !needsAuthorization else { return .disabled }
        await restoreIfNeeded()
        return await channel.refresh(force: force)
    }

    @discardableResult
    func reconcilePendingActivation() async -> CatalogChannelRefreshResult {
        guard !needsAuthorization else { return .disabled }
        await restoreIfNeeded()
        return await channel.reconcilePendingActivation()
    }

    private func restoreIfNeeded() async {
        guard channel.rolloutMode == .remoteAuthority, !needsAuthorization else { return }
        if let initialLoad { return await initialLoad.value }
        let load = Task { await self.restore() }
        initialLoad = load
        await load.value
    }

    private func restore() async {
        let baseline = active
        let persisted: (OnePieceCatalogRegistry, Int)?
        do {
            persisted = try await channel.withLastAcknowledgedRelease({ activated in
                let registry = try Self.decode(manifest: activated.manifest, files: activated.shardURLsByID)
                try OnePieceCatalogV2.validateTransition(from: baseline, to: registry)
                return (registry, activated.pointer.payload.revision)
            })
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                .error("One Piece v2 acknowledged release failed to load: \(String(describing: error), privacy: .public)")
            return
        }
        guard let persisted, persisted.1 > snapshot.revision else { return }
        install(persisted.0, snapshot: Self.makeSnapshot(persisted.0, revision: persisted.1, capabilities: capabilities))
    }

    private func accept(_ activated: CatalogActivatedRelease) async -> Bool {
        await restoreIfNeeded()
        guard activated.pointer.payload.revision > snapshot.revision, let authorization,
              let next = try? Self.decode(manifest: activated.manifest, files: activated.shardURLsByID) else { return false }
        do {
            try OnePieceCatalogV2.validateTransition(from: active, to: next)
        } catch {
            return false
        }
        let candidate = Self.makeSnapshot(next, revision: activated.pointer.payload.revision, capabilities: capabilities)
        guard await authorization.installSnapshot(candidate) else { return false }
        install(next, snapshot: candidate)
        return true
    }

    private func install(_ next: OnePieceCatalogRegistry, snapshot: GameCatalogSnapshot) {
        active = next
        self.snapshot = snapshot
        for continuation in continuations.values { continuation.yield(snapshot) }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private static func decode(manifest: VerifiedCatalogManifest, files: [String: URL]) throws -> OnePieceCatalogRegistry {
        let release = try OnePieceCatalogV2.release(manifest: manifest) { entry in
            guard let url = files[entry.id] else { throw OnePieceCatalogV2.LoadError.missingShard(entry.id) }
            return try Data(contentsOf: url, options: .mappedIfSafe)
        }
        return OnePieceCatalogV2.registry(release: release, manifest: manifest)
    }

    private static func makeSnapshot(_ registry: OnePieceCatalogRegistry, revision: Int,
                                     capabilities: CardGameCapabilities) -> GameCatalogSnapshot {
        .init(revision: revision, catalog: OnePieceCatalogAdapter(registry: registry),
              recognizer: OnePieceRecognitionAdapter(profile: .init(registry: registry)),
              variantPolicy: OnePieceVariantPolicy(registry: registry), browse: OnePieceBrowseAdapter(registry: registry),
              importer: OnePieceImportAdapter(registry: registry),
              priceAuthority: OnePiecePriceAdapter.priceAuthority(registry), capabilities: capabilities)
    }
}
