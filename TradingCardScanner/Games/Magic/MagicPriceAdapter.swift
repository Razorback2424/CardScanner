import Foundation

struct MagicPriceAdapter: GamePriceAdapter {
    let game = CardGame.magic
    /// Scryfall updates prices once a day.
    let automaticRefreshInterval: TimeInterval = 24 * 60 * 60
    private let scryfall: ScryfallService
    /// The catalog whose Scryfall migrations say where a merged printing went.
    /// Only local authority answers; other modes follow no merge.
    private let catalogCoordinator: MagicCatalogCoordinator?

    init(catalogCoordinator: MagicCatalogCoordinator? = nil, scryfall: ScryfallService = ScryfallService()) {
        self.catalogCoordinator = catalogCoordinator
        self.scryfall = scryfall
    }

    func mergedPrintingIDs(_ printingIDs: [String]) async -> [String: String] {
        guard !printingIDs.isEmpty, let catalog = await catalogCoordinator?.localAuthorityCatalog() else { return [:] }
        var merged: [String: String] = [:]
        for id in printingIDs {
            // A deletion, an unmigrated ID or an unreadable chain follows nothing.
            guard let target = try? catalog.migratedID(for: id), target != id.lowercased() else { continue }
            merged[id] = target
        }
        return merged
    }

    func refresh(_ request: GamePriceRequest) async throws -> PriceLookup {
        guard request.identity.game == game else { throw PriceQuoteError.identityMismatch }
        if let override = request.catalogRefreshOverride { return try await override() }
        let refreshed = try await refreshedCard(for: request.identity)
        return CardPricing.price(for: refreshed, variant: request.variant,
                                 magicTreatments: refreshed.magicTreatments(for: request.variant),
                                 pokemonPrintRun: nil, at: .now)
    }

    private func refreshedCard(for identity: GamePriceIdentity) async throws -> IdentifiedCard {
        do {
            let refreshed = IdentifiedCard.magic(try await scryfall.fetchCard(id: identity.printingID, ignoringCache: true))
            guard identity.matches(.legacy(refreshed)) else { throw PriceQuoteError.identityMismatch }
            return refreshed
        } catch ScryfallError.cardNotFound {
            // A saved printing the catalog records as merged is priced through
            // the printing it merged into; that card's own ID must come back.
            guard let target = await mergedPrintingIDs([identity.printingID]).first?.value
            else { throw ScryfallError.cardNotFound }
            let returned = try await scryfall.fetchCard(id: target, ignoringCache: true)
            guard returned.id.caseInsensitiveCompare(target) == .orderedSame else { throw PriceQuoteError.identityMismatch }
            return .magic(returned)
        }
    }
}
