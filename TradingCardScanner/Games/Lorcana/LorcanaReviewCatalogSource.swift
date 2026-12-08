import Foundation

#if DEBUG
/// The reviewed physical catalog for Debug review routes and tests. Production
/// Lorcana runs on the v2 channel (`LorcanaCatalogV2Coordinator`); this source
/// keeps only the in-memory activation semantics the review routes and the
/// collection-authority tests exercise. Nothing is fetched, signed or stored.
actor LorcanaReviewCatalogSource: GameCatalogActivationSource {
    enum Result: Sendable { case notModified, activated(GameCatalogSnapshot), rejected(Error) }
    enum ActivationError: Error, Equatable { case revisionRollback, revisionCollision }

    nonisolated let game: CardGame = .lorcana
    private var registry: LorcanaCatalogRegistry
    private var revision: Int
    private var snapshot: GameCatalogSnapshot
    private var continuations: [UUID: AsyncStream<GameCatalogSnapshot>.Continuation] = [:]

    init(manifest: LorcanaPhysicalCatalogManifest, revision: Int = 1) throws {
        let registry = try LorcanaCatalogRegistry(manifest: manifest)
        self.registry = registry; self.revision = revision
        snapshot = Self.snapshot(registry, revision: revision)
    }

    func currentSnapshot() async -> GameCatalogSnapshot? { snapshot }

    func activationSnapshots() -> AsyncStream<GameCatalogSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: GameCatalogSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in Task { await self?.removeContinuation(id) } }
        continuations[id] = continuation
        return stream
    }

    /// Activates a newer reviewed revision. An identical repeat is a no-op; a
    /// lower revision, a changed repeat, or a transition that reuses a UUID or
    /// drops finish evidence is rejected and the active revision stays.
    func activate(_ manifest: LorcanaPhysicalCatalogManifest, revision next: Int) -> Result {
        do {
            let candidate = try LorcanaCatalogRegistry(manifest: manifest)
            guard next >= revision else { throw ActivationError.revisionRollback }
            if next == revision {
                guard try Self.canonical(candidate) == Self.canonical(registry) else { throw ActivationError.revisionCollision }
                return .notModified
            }
            try candidate.physicalCatalog!.validateTransition(from: registry)
            registry = candidate; revision = next
            snapshot = Self.snapshot(candidate, revision: next)
            for continuation in continuations.values { continuation.yield(snapshot) }
            return .activated(snapshot)
        } catch { return .rejected(error) }
    }

    private static func canonical(_ registry: LorcanaCatalogRegistry) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(registry.normalizedPhysicalManifest)
    }

    private static func snapshot(_ registry: LorcanaCatalogRegistry, revision: Int) -> GameCatalogSnapshot {
        .init(revision: revision, catalog: LorcanaCatalogAdapter(registry: registry),
            recognizer: LorcanaRecognitionAdapter(registry: registry), variantPolicy: LorcanaVariantPolicy(registry: registry),
            browse: LorcanaBrowseAdapter(registry: registry), importer: LorcanaImportAdapter(registry: registry),
            priceAuthority: LorcanaPriceAdapter.priceAuthority(registry))
    }

    private func removeContinuation(_ id: UUID) { continuations.removeValue(forKey: id) }
}
#endif
