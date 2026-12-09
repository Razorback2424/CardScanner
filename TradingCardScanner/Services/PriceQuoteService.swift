import Foundation

enum PriceQuoteError: Error {
    case identityMismatch
    case providerUnavailable
    /// The catalog has no approved product/finish association. No provider
    /// request failed, and no market-quote absence has been established.
    case mappingUnavailable
    /// Capability absence is terminal: callers must not try another provider.
    case pricingUnsupported
}

/// Dispatches exact physical identity to a registered game pricing adapter.
struct PriceQuoteService: Sendable {
    private let registry: CardGameRegistry
    private let adapters: GamePriceAdapterRegistry
    private let catalogRefreshOverride: (@Sendable (IdentifiedCard, PhysicalVariant?, PokemonPrintRun?) async throws -> PriceLookup)?
    private let pokemonCatalogCoordinator: PokemonCatalogCoordinator?

    init(
        tcgCSVSource: any PokemonTCGCSVPriceSource = PokemonTCGCSVPriceService.shared,
        catalogRefreshOverride: (@Sendable (IdentifiedCard, PhysicalVariant?, PokemonPrintRun?) async throws -> PriceLookup)? = nil
    ) {
        registry = .standard
        adapters = try! GamePriceAdapterRegistry(adapters: [PokemonPriceAdapter(tcgCSVSource: tcgCSVSource), MagicPriceAdapter()])
        self.catalogRefreshOverride = catalogRefreshOverride
        pokemonCatalogCoordinator = nil
    }

    init(registry: CardGameRegistry, adapters: GamePriceAdapterRegistry,
         pokemonCatalogCoordinator: PokemonCatalogCoordinator? = nil) {
        self.registry = registry
        self.adapters = adapters
        catalogRefreshOverride = nil
        self.pokemonCatalogCoordinator = pokemonCatalogCoordinator
    }

    func applyingCatalogSupplements(to card: IdentifiedCard) async -> IdentifiedCard {
        guard let pokemonCatalogCoordinator,
              case let .pokemon(pokemon, code) = card.legacyIdentity else { return card }
        return .pokemon(pokemon.applyingAdditionalVariants(from: await pokemonCatalogCoordinator.registry), setCode: code)
    }

    func supportsPricing(for game: CardGame) -> Bool {
        registry.supports(game, .pricing) && adapters.adapter(for: game) != nil
    }

    func supportsGradedPricing(for game: CardGame) -> Bool {
        supportsPricing(for: game) && registry.supports(game, .gradedPricing)
    }

    func supportsSealedPricing(for game: CardGame) -> Bool {
        registry.supports(game, [.sealed, .pricing])
    }

    func automaticRefreshInterval(for game: CardGame) -> TimeInterval {
        max(PriceRefreshController.automaticRefreshInterval,
            adapters.adapter(for: game)?.automaticRefreshInterval ?? 0)
    }

    func allowsProviderFallback(for game: CardGame) -> Bool {
        adapters.adapter(for: game)?.allowsProviderFallback == true
    }

    func mergedPrintingIDs(game: CardGame, _ printingIDs: [String]) async -> [String: String] {
        guard supportsPricing(for: game), let adapter = adapters.adapter(for: game) else { return [:] }
        return await adapter.mergedPrintingIDs(printingIDs)
    }

    /// Display only; see `GamePriceAdapter.offlineQuote`.
    func offlineQuote(card: IdentifiedCard, variant: PhysicalVariant?) async -> PriceLookup? {
        guard supportsPricing(for: card.game), let adapter = adapters.adapter(for: card.game),
              let quote = await adapter.offlineQuote(for: card, variant: variant),
              case let .price(price) = quote, price.isUsableUSD else { return nil }
        return quote
    }

    func supportsStoredPrintingRefresh(for game: CardGame) -> Bool {
        supportsPricing(for: game) && adapters.adapter(for: game)?.supportsStoredPrintingRefresh == true
    }

    func refreshStoredPrinting(game: CardGame, printingID: String, variant: PhysicalVariant?) async throws -> PriceLookup {
        guard supportsStoredPrintingRefresh(for: game), let adapter = adapters.adapter(for: game) else {
            throw PriceQuoteError.pricingUnsupported
        }
        return try Self.validated(await adapter.refreshStoredPrinting(printingID, variant: variant),
                                  requiresMapping: true)
    }

    func refresh(card: IdentifiedCard, variant: PhysicalVariant?,
                 pokemonPrintRun: PokemonPrintRun?,
                 allowsHistoricalFallback: Bool = true) async throws -> PriceLookup {
        let override: (@Sendable () async throws -> PriceLookup)?
        if let catalogRefreshOverride {
            override = { try await catalogRefreshOverride(card, variant, pokemonPrintRun) }
        } else { override = nil }
        return try await refresh(.init(identity: .legacy(card), variant: variant,
                                       pokemonPrintRun: pokemonPrintRun,
                                       catalogRefreshOverride: override,
                                       allowsHistoricalFallback: allowsHistoricalFallback))
    }

    func refresh(_ request: GamePriceRequest) async throws -> PriceLookup {
        guard supportsPricing(for: request.identity.game),
              let adapter = adapters.adapter(for: request.identity.game) else {
            throw PriceQuoteError.pricingUnsupported
        }
        return try Self.validated(await adapter.refresh(request), requiresMapping: adapter.supportsStoredPrintingRefresh)
    }

    func hasSignedPokemonMapping(_ identity: GamePriceIdentity, variant: PhysicalVariant?) async -> Bool {
        guard identity.game == .pokemon else { return false }
        return await pokemonCatalogCoordinator?.marketMapping(printingID: identity.printingID, variantID: variant?.id) != nil
    }

    func signedPokemonMirrorQuote(_ request: GamePriceRequest) async throws -> PriceLookup? {
        guard request.identity.game == .pokemon, let pokemonCatalogCoordinator else { return nil }
        return try await PokemonPriceAdapter(catalogCoordinator: pokemonCatalogCoordinator).signedMirrorQuote(request)
    }

    func storedPokemonMirrorIdentity(for target: PriceTarget) async -> GamePriceIdentity? {
        guard target.game == .pokemon, let number = target.fallbackIdentity?.cardNumber else { return nil }
        let id = target.catalogPrintingID ?? target.printingID
        guard let mapping = await pokemonCatalogCoordinator?.marketMapping(printingID: id, variantID: target.variantID)
        else { return nil }
        return GamePriceIdentity(game: .pokemon, printingID: id, setID: mapping.setID, displaySetCode: target.setCode,
                                 cardNumber: number, language: "en")
    }

    private static func validated(_ lookup: PriceLookup, requiresMapping: Bool) throws -> PriceLookup {
        if requiresMapping, lookup == .unavailable(nil) { throw PriceQuoteError.mappingUnavailable }
        if case let .price(price) = lookup, !price.isUsableUSD {
            throw PriceQuoteError.providerUnavailable
        }
        return lookup
    }

    static func failureKind(for error: Error) -> TCGdexCircuitBreaker.Failure {
        PokemonPriceAdapter.failureKind(for: error)
    }

    static func shouldRecordCircuitFailure(for error: Error) -> Bool {
        PokemonPriceAdapter.shouldRecordCircuitFailure(for: error)
    }
}
