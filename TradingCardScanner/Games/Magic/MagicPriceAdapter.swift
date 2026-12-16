import Foundation

struct MagicPriceAdapter: GamePriceAdapter {
    let game = CardGame.magic
    /// Scryfall updates prices once a day.
    let automaticRefreshInterval: TimeInterval = 24 * 60 * 60
    private let scryfall: ScryfallService
    /// The catalog whose Scryfall migrations say where a merged printing went.
    /// Only local authority answers; other modes follow no merge.
    private let catalogCoordinator: MagicCatalogCoordinator?
    /// The on-device bulk price table, read only while its switch is on.
    private let offlineTable: MagicOfflinePriceTableStore?

    init(catalogCoordinator: MagicCatalogCoordinator? = nil, scryfall: ScryfallService = ScryfallService(),
         offlineTable: MagicOfflinePriceTableStore? = OfflinePrefetchSource.magicBulkPrices.isEnabled()
            ? .shared : nil) {
        self.catalogCoordinator = catalogCoordinator
        self.scryfall = scryfall
        self.offlineTable = offlineTable
    }

    /// The printing's price from the on-device bulk table, dated by the bulk
    /// file's `updated_at` so its displayed age is the provider's capture.
    ///
    /// Follows the same rules as a live refresh: a printing the local
    /// authority catalog records as merged is priced through the printing it
    /// merged into, and the finish chooses the Scryfall price field exactly as
    /// `CardPricing` does for a live card, treatments included. A finish the
    /// table has no amount for returns nil, not "unavailable": the table is
    /// not evidence that no market price exists.
    func offlineQuote(for card: IdentifiedCard, variant: PhysicalVariant?) async -> PriceLookup? {
        guard card.game == game, case let .magic(magic) = card.legacyIdentity,
              let table = await offlineTable?.table() else { return nil }
        var prices = table.prices(for: magic.id)
        if prices == nil, let target = await mergedPrintingIDs([magic.id])[magic.id] {
            prices = table.prices(for: target)
        }
        guard let prices else { return nil }
        let priced = IdentifiedCard.magic(magic.replacingPrices(prices))
        let lookup = CardPricing.price(for: priced, variant: variant,
                                       magicTreatments: priced.magicTreatments(for: variant),
                                       pokemonPrintRun: nil, at: table.updatedAt)
        guard case .price = lookup else { return nil }
        return lookup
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

/// TCGplayer products derived for printings Scryfall publishes no product for.
/// The generator records Art Series products and double-sided token pairs.
/// Only Art Series products can supply a nonfoil quote. A token pair needs
/// an ownership identity for the whole card before it can supply a quote.
///
/// Scryfall's own product always wins: a derived product is used only while
/// the printing has neither an ordinary nor an etched Scryfall product.
enum MagicDerivedProducts {
    /// Lets a test supply derived products without touching the generated table.
    @TaskLocal static var overrideForTesting: [String: Int]?

    static func nonfoilProductID(printingID: String) -> Int? {
        (overrideForTesting ?? nonfoilProductByPrinting)[printingID.lowercased()]
    }
}

/// Stage 4, D9: the Scryfall printing and TCGplayer product pairs the Magic
/// reconciliation ledger marks as disagreeing (`marketplaceProductDisagrees`).
/// The table is generated from the newest checked-in ledger by
/// `scripts/write_magic_vendor_holds.py`.
///
/// The paid vendor fallback never looks a held product up for its printing,
/// and ignores vendor handles cached for a printing with a hold, because they
/// may have been resolved through that product. The identity-validated search
/// still runs. Scryfall prices, purchase links and the product ID saved on a
/// row are unchanged, and every other printing is untouched.
enum MagicVendorHolds {
    /// Lets a test supply holds without touching the generated table.
    @TaskLocal static var overrideForTesting: [String: Set<String>]?

    private static var table: [String: Set<String>] { overrideForTesting ?? ledgerProductsByPrinting }

    static func isHeld(printingID: String?, productID: String?) -> Bool {
        guard let printingID, let productID else { return false }
        return table[printingID.lowercased()]?
            .contains(productID.trimmingCharacters(in: .whitespacesAndNewlines)) == true
    }

    static func hasHold(printingID: String?) -> Bool {
        guard let printingID else { return false }
        return table[printingID.lowercased()]?.isEmpty == false
    }

    /// Drops held product lookups. Lookups of other kinds stay as they are.
    static func filtering(_ lookups: [JustTCGBatchLookup], printingID: String?) -> [JustTCGBatchLookup] {
        guard hasHold(printingID: printingID) else { return lookups }
        return lookups.filter { lookup in
            guard case let .tcgplayerID(id) = lookup else { return true }
            return !isHeld(printingID: printingID, productID: id)
        }
    }
}
