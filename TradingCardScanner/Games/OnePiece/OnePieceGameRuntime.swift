import Foundation

struct OnePieceVariantPolicy: GameVariantPolicy {
    let selectableVariants: [PhysicalVariant]
    init(registry: OnePieceCatalogRegistry) {
        selectableVariants = registry.variantsByID.values.sorted { $0.id < $1.id }.map {
            .init(id: $0.id, label: $0.label)
        }
    }
}

/// The One Piece generation a container has accepted, for the runtime's static
/// adapters. It starts at the verified bundled seed and moves only to a higher
/// revision that `CollectionAuthorizedActivationSource` accepted, after price
/// authority withdrawal and collection authority installation committed. So
/// static consumers never see a generation collection authority has not, and
/// an obsolete generation is released once no snapshot or in-flight call holds it.
final class OnePieceActiveCatalog: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: GameCatalogSnapshot
    private var registry: OnePieceCatalogRegistry

    init(seed registry: OnePieceCatalogRegistry, snapshot: GameCatalogSnapshot) {
        self.registry = registry; self.snapshot = snapshot
    }

    /// One consistent generation. A forwarding call resolves this once.
    var current: (snapshot: GameCatalogSnapshot, registry: OnePieceCatalogRegistry) {
        lock.withLock { (snapshot, registry) }
    }

    private var binding: UInt64 = 0
    private var installedBinding: UInt64 = 0

    /// Starts a storage-session binding. Acceptances reported for any earlier
    /// binding can no longer install, whatever order they arrive in.
    func beginBinding() -> UInt64 {
        lock.withLock { binding &+= 1; return binding }
    }

    func isCurrentBinding(_ token: UInt64) -> Bool { lock.withLock { token == binding } }

    /// Installs a snapshot the current binding's collection authority accepted.
    /// A new storage session adopts its own accepted generation, even an older
    /// one; within a session revisions only move forward.
    @discardableResult
    func install(_ next: GameCatalogSnapshot, binding token: UInt64) -> Bool {
        guard let catalog = next.catalog as? OnePieceCatalogAdapter, next.browse != nil, next.importer != nil else { return false }
        return lock.withLock {
            guard token == binding, installedBinding != token || next.revision > snapshot.revision else { return false }
            snapshot = next; registry = catalog.registry; installedBinding = token
            return true
        }
    }
}

/// Static runtime adapters resolve the accepted generation once per call, so a
/// call never mixes generations. Multi-step work keeps its own guarantee:
/// identifiers carry their catalog generation and an older one fails closed
/// as `staleCatalog`, exactly as after a snapshot swap.
struct OnePieceActiveCatalogAdapter: GameCatalogAdapter {
    let active: OnePieceActiveCatalog
    var currentAdapter: OnePieceCatalogAdapter { active.current.snapshot.catalog as! OnePieceCatalogAdapter }
    var game: CardGame { .onePiece }
    var generation: String { currentAdapter.generation }
    func prepareLookupIdentifier(_ identifier: ScanIdentifier) throws -> ScanIdentifier { try currentAdapter.prepareLookupIdentifier(identifier) }
    func acceptsCompletion(for identifier: ScanIdentifier, fromGeneration: String) -> Bool {
        currentAdapter.acceptsCompletion(for: identifier, fromGeneration: fromGeneration)
    }
    func prewarm() async { await currentAdapter.prewarm() }
    func identifierForRetry(_ identifier: ScanIdentifier) throws -> ScanIdentifier { try currentAdapter.identifierForRetry(identifier) }
    func identifierForCatalogSelection(printingID: String, original: ScanIdentifier) throws -> ScanIdentifier {
        try currentAdapter.identifierForCatalogSelection(printingID: printingID, original: original)
    }
    func lookup(_ identifier: ScanIdentifier) async throws -> CatalogLookupOutcome { try await currentAdapter.lookup(identifier) }
    func cachesResolvedLookup(for identifier: ScanIdentifier) -> Bool { currentAdapter.cachesResolvedLookup(for: identifier) }
    func lookupPrintingChoices(_ identifier: ScanIdentifier) async throws -> CatalogLookupOutcome? {
        try await currentAdapter.lookupPrintingChoices(identifier)
    }
    func resolve(_ candidate: PhysicalPrintingCandidate, for identifier: ScanIdentifier) async throws -> CardCatalog.CatalogResolution {
        try await currentAdapter.resolve(candidate, for: identifier)
    }
    func validateLookupContext(_ identifier: ScanIdentifier) async throws { try await currentAdapter.validateLookupContext(identifier) }
    func validateAcquisition(_ identifier: ScanIdentifier, printingID: String, automatic: Bool) async throws {
        try await currentAdapter.validateAcquisition(identifier, printingID: printingID, automatic: automatic)
    }
    func validateAcquisition(_ identifier: ScanIdentifier, resolvedCard: IdentifiedCard, automatic: Bool) async throws {
        try await currentAdapter.validateAcquisition(identifier, resolvedCard: resolvedCard, automatic: automatic)
    }
    func validateBrowseAcquisition(printingID: String, variantID: String?) throws {
        try currentAdapter.validateBrowseAcquisition(printingID: printingID, variantID: variantID)
    }
    func validateVariantCorrection(printingID: String, variantID: String?) throws {
        try currentAdapter.validateVariantCorrection(printingID: printingID, variantID: variantID)
    }
    func validateCollectionMutation(printingID: String, catalogProviderID: String?, variantID: String?,
                                    itemKindRaw: String, collectionKey: String) throws {
        try currentAdapter.validateCollectionMutation(printingID: printingID, catalogProviderID: catalogProviderID,
            variantID: variantID, itemKindRaw: itemKindRaw, collectionKey: collectionKey)
    }
    func correctedRarity(printingID: String, cardNumber: String, storedRarity: String) -> String? {
        currentAdapter.correctedRarity(printingID: printingID, cardNumber: cardNumber, storedRarity: storedRarity)
    }
}

struct OnePieceActiveRecognitionAdapter: GameRecognitionAdapter {
    let active: OnePieceActiveCatalog
    private var current: any GameRecognitionAdapter { active.current.snapshot.recognizer }
    var game: CardGame { .onePiece }
    var customWords: [String] { current.customWords }
    var supplementalRegion: SupplementalTextRegion? { current.supplementalRegion }
    func needsSupplementalText(afterFooterLines lines: [RecognizedLine]) -> Bool { current.needsSupplementalText(afterFooterLines: lines) }
    func identify(footerLines: [RecognizedLine], supplementalLines: [RecognizedLine]) -> GameRecognitionOutcome {
        current.identify(footerLines: footerLines, supplementalLines: supplementalLines)
    }
    func identify(_ lines: [RecognizedLine]) -> GameRecognitionOutcome { current.identify(lines) }
    func needsFullCardText(afterFooterLines lines: [RecognizedLine]) -> Bool { current.needsFullCardText(afterFooterLines: lines) }
    func identify(footerLines: [RecognizedLine], fullCardLines: [RecognizedLine]) -> GameRecognitionOutcome {
        current.identify(footerLines: footerLines, fullCardLines: fullCardLines)
    }
    func catalogSearchText(for identifier: ScanIdentifier) -> String? { current.catalogSearchText(for: identifier) }
}

struct OnePieceActiveBrowseAdapter: GameBrowseAdapter {
    let active: OnePieceActiveCatalog
    private var current: any GameBrowseAdapter { active.current.snapshot.browse! }
    var game: CardGame { .onePiece }
    var generation: String { current.generation }
    func sets() async throws -> [CatalogSet] { try await current.sets() }
    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        try await current.cards(in: set, cursor: cursor)
    }
    func completeLocalCards(in set: CatalogSet) async throws -> [CatalogCardSummary]? { try await current.completeLocalCards(in: set) }
    func search(query: String, setIDs: Set<CatalogSetID>, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        try await current.search(query: query, setIDs: setIDs, cursor: cursor)
    }
    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails { try await current.details(for: summary) }
    func price(for summary: CatalogCardSummary, variant: PhysicalVariant) async throws -> PriceLookup? {
        try await current.price(for: summary, variant: variant)
    }
}

struct OnePieceActiveImportAdapter: GameImportAdapter {
    let active: OnePieceActiveCatalog
    private var current: any GameImportAdapter { active.current.snapshot.importer! }
    var game: CardGame { .onePiece }
    var generation: String? { current.generation }
    func validate(_ entry: CollectionCSVEntry) throws { try current.validate(entry) }
    func localMetadata(for entry: CollectionCSVEntry) throws -> ImportedCatalogMetadata? { try current.localMetadata(for: entry) }
    func metadata(for requests: [GameImportRequest]) async -> [String: ImportedCatalogMetadata] { await current.metadata(for: requests) }
}

struct OnePieceActiveVariantPolicy: GameVariantPolicy {
    let active: OnePieceActiveCatalog
    private var current: any GameVariantPolicy { active.current.snapshot.variantPolicy }
    var selectableVariants: [PhysicalVariant] { current.selectableVariants }
    var lockOptions: [VariantLock] { current.lockOptions }
    func correctionOptions(for evidence: VariantEvidence) -> [PhysicalVariant] { current.correctionOptions(for: evidence) }
}

extension OnePieceCatalogAdapter {
    /// The concrete generation behind a registered One Piece catalog adapter.
    static func resolving(_ adapter: (any GameCatalogAdapter)?) -> OnePieceCatalogAdapter? {
        (adapter as? OnePieceCatalogAdapter) ?? (adapter as? OnePieceActiveCatalogAdapter)?.currentAdapter
    }
}

struct OnePieceGameRuntime: Sendable {
    let registry: OnePieceCatalogRegistry
    var coordinator: OnePieceCatalogCoordinator? = nil
    var capabilities: CardGameCapabilities = [.scan, .browse, .pricing, .sealed]
    var runtime: CardGameRuntime {
        if let active = coordinator?.active { return activeRuntime(active) }
        return .init(descriptor: .init(game: .onePiece, displayName: "One Piece", sortOrder: 2, capabilities: capabilities),
              variantPolicy: OnePieceVariantPolicy(registry: registry),
              pricing: capabilities.contains(.pricing) ? OnePiecePriceAdapter(registry: registry, coordinator: coordinator) : nil,
              recognizer: OnePieceRecognitionAdapter(profile: .init(registry: registry)),
              catalog: OnePieceCatalogAdapter(registry: registry), browse: OnePieceBrowseAdapter(registry: registry),
              importer: OnePieceImportAdapter(registry: registry),
              priceAuthority: OnePiecePriceAdapter.priceAuthority(registry),
              activationSource: coordinator, requiresLaunchActivation: false)
    }

    /// Coordinated runtimes register forwarding adapters over the accepted
    /// generation instead of pinning the bundled registry for the session.
    private func activeRuntime(_ active: OnePieceActiveCatalog) -> CardGameRuntime {
        .init(descriptor: .init(game: .onePiece, displayName: "One Piece", sortOrder: 2, capabilities: capabilities),
              variantPolicy: OnePieceActiveVariantPolicy(active: active),
              pricing: capabilities.contains(.pricing) ? OnePiecePriceAdapter(active: active, coordinator: coordinator) : nil,
              recognizer: OnePieceActiveRecognitionAdapter(active: active),
              catalog: OnePieceActiveCatalogAdapter(active: active), browse: OnePieceActiveBrowseAdapter(active: active),
              importer: OnePieceActiveImportAdapter(active: active),
              // Collection authority installs the accepted snapshot's own price
              // authority; a coordinated runtime never binds a static one.
              priceAuthority: nil,
              activationSource: coordinator, requiresLaunchActivation: false)
    }
}

extension OnePieceCatalogCoordinator: GameCatalogActivationSource {
    nonisolated var game: CardGame { .onePiece }

    func currentSnapshot() async -> GameCatalogSnapshot? {
        await loadPersistedOrBundled()
        return registry.map(snapshot)
    }

    func activationSnapshots() -> AsyncStream<GameCatalogSnapshot> {
        let events = activationEvents()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                for await event in events {
                    guard !Task.isCancelled else { break }
                    continuation.yield(self.snapshot(event.registry))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
