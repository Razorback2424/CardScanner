import Foundation
import Observation
import StoreKit
import Synchronization

/// Builds the marketplace destination for a card with a known product identity.
///
/// One place on purpose. TCGplayer's URL and query conventions are theirs to
/// change, and when they do this is the only function that needs to move.
///
/// The promise the button makes is deliberately narrow:
///
/// > Take me to this exact TCGplayer card and printing.
///
/// Not "take me to a listing matching the condition of my copy" — the
/// collection does not record condition, and a SKU is product plus language,
/// printing *and* condition. Claiming more than that would be the same class of
/// mistake as borrowing another finish's price.
enum TCGplayerLinkBuilder {
    private static let host = "www.tcgplayer.com"

    struct Destination: Equatable {
        let url: URL
        let isExactProduct: Bool
        var printingLabel: String? = nil
        var title: String { printingLabel.map { "View \($0) on TCGplayer" } ?? "View on TCGplayer" }
        var accessibilityLabel: String { printingLabel == nil ? "View this printing on TCGplayer" : title }
        /// The exact product this destination opens; its photo is that printing.
        var productID: String? { TCGplayerLinkBuilder.isProductPage(url) ? url.pathComponents[2] : nil }
    }

    /// Only show a marketplace action when the exact product is known.
    static func destination(for card: CollectedCard) -> Destination? {
        // An owned graded slab's TCGplayer product belongs to the underlying
        // raw printing. It cannot substantiate the displayed graded quote.
        guard card.itemKind != .gradedCard,
              let exact = url(for: card), isProductPage(exact) else { return nil }
        return .init(url: exact, isExactProduct: true)
    }

    /// Price Check must not offer a raw printing as evidence for a slab quote.
    /// Keep the ordinary raw-card destination unchanged.
    static func destination(for scan: ResolvedScan) -> Destination? {
        guard scan.request.subject.slab == nil else { return nil }
        return destination(for: scan.card, variant: scan.resolved.variant,
            pokemonPrintRun: scan.pokemonPrintRun)
    }

    static func destination(for card: IdentifiedCard, variant: PhysicalVariant?,
                            pokemonPrintRun: PokemonPrintRun? = nil) -> Destination? {
        if let exact = url(for: card, variant: variant, pokemonPrintRun: pokemonPrintRun), isProductPage(exact) {
            return .init(url: exact, isExactProduct: true)
        }
        return nil
    }

    static func destination(for card: IdentifiedCard, summary: CatalogCardSummary) -> Destination? {
        if var selected = destination(for: card, variant: summary.masterSetVariant, pokemonPrintRun: summary.pokemonPrintRun) {
            // A deck-exclusive finish slot keeps its label, so its link cannot
            // be mistaken for the original printing.
            if summary.masterSetVariant != nil, let deck = PokemonBattleDeckFinishCatalog.entry(for: summary) {
                selected.printingLabel = deck.variant.label
            }
            return selected
        }
        // Name search opens the card identity. Label the exact deck link with
        // its finish so it cannot be mistaken for the original printing.
        guard summary.masterSetVariant == nil, summary.pokemonPrintRun == nil,
              let deck = PokemonBattleDeckFinishCatalog.entry(for: summary),
              var selected = destination(for: card, variant: deck.variant) else { return nil }
        selected.printingLabel = deck.variant.label
        return selected
    }

    static func destinations(for card: IdentifiedCard, summary: CatalogCardSummary) -> [Destination] {
        if let exact = destination(for: card, summary: summary) { return [exact] }
        guard summary.masterSetVariant == nil, let reviewed = PokemonDeltaReignCatalog.card(for: summary) else { return [] }
        return reviewed.printings.compactMap { printing in
            guard var exact = destination(for: card, variant: printing.variant) else { return nil }
            exact.printingLabel = printing.variant.label
            return exact
        }
    }

    /// Persist the same exact product Browse can open, including its ambiguity
    /// and physical-review guards. A product handle never comes from a search.
    static func productID(for card: IdentifiedCard, variant: PhysicalVariant?,
                          pokemonPrintRun: PokemonPrintRun? = nil) -> String? {
        guard let url = url(for: card, variant: variant, pokemonPrintRun: pokemonPrintRun),
              isProductPage(url) else { return nil }
        return url.pathComponents[2]
    }

    private static func isProductPage(_ url: URL) -> Bool {
        let parts = url.pathComponents
        return parts.count > 2 && parts[1] == "product" && validProductID(parts[2])
    }

    private static func validProductID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) } && id.contains { $0 != "0" }
    }

    /// The destination for a card, or `nil` when the app has no marketplace
    /// identity it can stand behind.
    ///
    /// Resolution order:
    /// 1. A known TCGplayer product id, plus the printing when it maps exactly.
    /// 2. A provider-supplied URL for this exact printing.
    /// 3. Nothing.
    ///
    /// There is deliberately no name, set or collector-number search fallback.
    /// A button that occasionally opens the wrong reprint is worse than no
    /// button: it looks authoritative and is silently wrong, and the whole
    /// point of this link is letting someone check the price we showed them.
    static func url(for card: CollectedCard) -> URL? {
        if card.cardGame == .pokemon, let cardID = card.underlyingPrintingID {
            if let reviewed = PokemonReviewedMarketProduct.entry(cardID: cardID, variantID: card.variantID) {
                guard card.pokemonPrintRun == nil, reviewed.matches(name: card.name, number: card.cardNumber) else { return nil }
                return productURL(productID: String(reviewed.productID), variantID: card.variantID, game: .pokemon)
            }
            if PokemonReviewedMarketProduct.usesReviewedVariantsOnly(cardID: cardID) { return nil }
        }
        if let product = productURL(
            productID: card.tcgplayerProductID,
            variantID: card.variantID,
            game: card.cardGame
        ) {
            return product
        }
        return providerURL(card.tcgplayerURL)
    }

    /// Browse may have an exact catalog printing without an owned row. A
    /// Pokémon card with several marketplace products needs a selected finish
    /// before one of those products can be chosen safely.
    static func url(
        for card: IdentifiedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun? = nil
    ) -> URL? {
        switch card.legacyIdentity {
        case .none:
            guard pokemonPrintRun == nil else { return nil }
            let ids = card.marketProductIDsByVariant
            let productID: String?
            if let variant {
                guard card.variantEvidence.catalogVariants.contains(where: { $0.id == variant.id }) else { return nil }
                productID = ids[variant.id]
            } else {
                let distinct = Set(ids.values)
                let supported = Set(card.variantEvidence.catalogVariants.map(\.id))
                productID = !supported.isEmpty && Set(ids.keys) == supported && distinct.count == 1
                    ? distinct.first : nil
            }
            return productURL(productID: productID, variantID: variant?.id, game: card.game)
        case let .magic(magic):
            return productURL(
                productID: magic.tcgplayerProductID(for: variant).map(String.init),
                variantID: variant?.id,
                game: .magic
            ) ?? providerURL(magic.tcgplayerPurchaseURI(for: variant)?.absoluteString)
        case let .pokemon(pokemon, _):
            if let m26 = PokemonM26Catalog.entry(cardID: pokemon.id) {
                let selected = variant ?? m26.variant
                return CardPricing.tcgplayerProductID(for: card, variant: selected, printRun: pokemonPrintRun)
                    .flatMap { productURL(productID: String($0), variantID: selected.id, game: .pokemon) }
            }
            // TCGdex's ordinary product identity must not be used for a
            // Shadowless virtual set, whose marketplace identity is distinct.
            guard pokemonPrintRun != .shadowless else { return nil }
            if variant == .jumbo || (variant.map { selected in
                pokemon.authorizedAdditionalVariants.contains { $0.variantID == selected.id }
                    || (selected == .normal && pokemon.signedNormalNeedsReview)
            } ?? false) {
                return CardPricing.tcgplayerProductID(for: card, variant: variant, printRun: pokemonPrintRun)
                    .flatMap { productURL(productID: String($0), variantID: variant?.id, game: .pokemon) }
            }
            if variant == nil, pokemon.authorizedJumbo != nil
                || pokemon.authorizedAdditionalVariants.contains(where: { !$0.addsMembership }) { return nil }
            if pokemon.set.id == "xya", let variant,
               let id = CardPricing.tcgplayerProductID(for: card, variant: variant, printRun: pokemonPrintRun) {
                return productURL(productID: String(id), variantID: variant.id, game: .pokemon)
            }
            let selected = pokemonPrintRun == .firstEdition ? PhysicalVariant.firstEdition : variant
            let productID: String?
            if let selected {
                productID = CardPricing.tcgplayerProductID(for: card, variant: selected,
                    printRun: pokemonPrintRun ?? (selected == .firstEdition ? .firstEdition : nil)).map(String.init)
            } else {
                let variants = pokemon.catalogVariants
                let ids = variants.compactMap {
                    CardPricing.tcgplayerProductID(for: card, variant: $0, printRun: pokemonPrintRun)
                }
                productID = !variants.isEmpty && ids.count == variants.count && Set(ids).count == 1
                    ? ids.first.map(String.init) : nil
            }
            return productURL(productID: productID, variantID: selected?.id, game: .pokemon)
        }
    }

    /// A product page, with the printing preselected where the owned variant
    /// maps onto a TCGplayer printing without guessing.
    static func productURL(productID: String?, variantID: String?, game: CardGame) -> URL? {
        guard let id = productID?.trimmingCharacters(in: .whitespacesAndNewlines),
              validProductID(id) else { return nil }

        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/product/\(id)"

        // Only printings with an exact, known name. An unrecognised finish
        // drops the filter rather than inventing one — the product page is
        // still the right card, just unfiltered.
        let reviewedPrinting = game == .pokemon ? Int(id).flatMap {
            PokemonReviewedMarketProduct.printing(productID: $0, variantID: variantID)
        } : nil
        if let printing = reviewedPrinting ?? printingName(variantID: variantID, game: game) {
            components.queryItems = [URLQueryItem(name: "Printing", value: printing)]
        }
        return components.url
    }

    /// TCGplayer's own printing vocabulary, for the finishes this app models.
    ///
    /// Mirrors `CardPricing.tcgplayerListing(for:)`, which maps the same
    /// variants onto the pricing object's keys. Anything absent has no mapping
    /// on purpose.
    static func printingName(variantID: String?, game: CardGame) -> String? {
        guard let variantID else { return nil }
        switch game {
        case .pokemon:
            switch variantID {
            case PhysicalVariant.normal.id: return "Normal"
            case PhysicalVariant.holo.id: return "Holofoil"
            case PhysicalVariant.reverse.id: return "Reverse Holofoil"
            default: return nil
            }
        case .magic:
            switch variantID {
            case PhysicalVariant.nonfoil.id: return "Normal"
            case PhysicalVariant.foil.id: return "Foil"
            default: return nil
            }
        default: return nil
        }
    }

    /// A provider-supplied URL, accepted only when it is actually a TCGplayer
    /// destination. A stored value that has drifted to something else is not
    /// something to open on the user's behalf.
    static func providerURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased(),
              host == "tcgplayer.com" || host == "www.tcgplayer.com",
              isProductPage(url) else { return nil }
        return url
    }
}

/// Whether this install came from the App Store, as opposed to TestFlight,
/// sandbox or Xcode. Unknown until StoreKit answers, and unknown counts as
/// not production, so a tracked link is never shown speculatively.
final class AffiliateDistribution: Observable, @unchecked Sendable {
    enum Resolution: Equatable, Sendable {
        case resolved(Bool)
        case transientFailure
    }

    typealias Resolver = @Sendable () async -> Resolution

    static let shared = AffiliateDistribution()

    static var isAppStoreProduction: Bool {
        shared.isAppStoreProduction
    }

    private struct State {
        var resolved: Bool?
        var inFlight = false
        var attempted = false
        var generation = 0
        var currentTask: Task<Void, Never>?
    }

    private let _$observationRegistrar = ObservationRegistrar()
    private let state = Mutex<State>(State())
    private let resolver: Resolver

    init(resolver: @escaping Resolver = AffiliateDistribution.storeKitResolver) {
        self.resolver = resolver
    }

    var isAppStoreProduction: Bool {
        _$observationRegistrar.access(self, keyPath: \.isAppStoreProduction)
        let (resolved, generation) = state.withLock { value -> (Bool?, Int?) in
            guard value.resolved == nil, !value.inFlight, !value.attempted else {
                return (value.resolved, nil)
            }
            value.inFlight = true
            value.attempted = true
            value.generation += 1
            return (nil, value.generation)
        }
        if let generation {
            startResolution(generation: generation)
        }
        return resolved == true
    }

    /// Starts resolving if not already resolved or in flight. Retries after a
    /// transient StoreKit failure, and is a no-op once resolved.
    func prepare() {
        let generation = state.withLock { value -> Int? in
            guard value.resolved == nil, !value.inFlight else { return nil }
            value.inFlight = true
            value.attempted = true
            value.generation += 1
            return value.generation
        }
        if let generation {
            startResolution(generation: generation)
        }
    }

    /// Awaits any currently in-flight resolution task (used by tests).
    func waitForResolutionForTesting() async {
        let task = state.withLock { $0.currentTask }
        await task?.value
    }

    private func startResolution(generation: Int) {
        let resolver = self.resolver
        let task = Task.detached(priority: .utility) { [weak self] in
            let outcome = await resolver()
            guard let self else { return }
            switch outcome {
            case .resolved(let production):
                await MainActor.run {
                    let needsNotification = self.state.withLock { ($0.resolved == true) != production }
                    if needsNotification {
                        self._$observationRegistrar.withMutation(of: self, keyPath: \.isAppStoreProduction) {
                            self.state.withLock {
                                $0.resolved = production
                                $0.inFlight = false
                                if $0.generation == generation { $0.currentTask = nil }
                            }
                        }
                    } else {
                        self.state.withLock {
                            $0.resolved = production
                            $0.inFlight = false
                            if $0.generation == generation { $0.currentTask = nil }
                        }
                    }
                }
            case .transientFailure:
                self.state.withLock {
                    $0.inFlight = false
                    if $0.generation == generation { $0.currentTask = nil }
                }
            }
        }
        state.withLock {
            if $0.inFlight && $0.generation == generation {
                $0.currentTask = task
            }
        }
    }

    private static func storeKitResolver() async -> Resolution {
        do {
            switch try await AppTransaction.shared {
            case .verified(let transaction):
                return .resolved(transaction.environment == .production)
            case .unverified:
                return .resolved(false)
            }
        } catch {
            return .transientFailure
        }
    }
}

/// Resolves a link for a marketplace action. Its URL is scoped to navigation.
struct TCGplayerOutboundLink {
    let url: URL
    let isAffiliate: Bool

    // Opt in for public distribution only after confirming the API Link creative's
    // permitted destinations and ScanStash's iOS placement with TCGplayer/Impact.
    // TestFlight and sandbox installs never earn commissions.
    static var approvedTrackingURL: String? {
        #if TCGPLAYER_AFFILIATE_APPROVED && !DEBUG && !LOCAL_ONLY_SIGNING && !targetEnvironment(simulator)
        return AffiliateDistribution.isAppStoreProduction ? "https://partner.tcgplayer.com/c/8272760/1830156/21018" : nil
        #else
        return nil
        #endif
    }

    /// Starts resolving the App Store distribution environment ahead of the
    /// first marketplace link render. Compiled out unless affiliate tracking
    /// is approved for a production build.
    static func prepareDistribution() {
        #if TCGPLAYER_AFFILIATE_APPROVED && !DEBUG && !LOCAL_ONLY_SIGNING && !targetEnvironment(simulator)
        AffiliateDistribution.shared.prepare()
        #endif
    }

    /// The ordinary, untracked link to a destination the builder already produced.
    init(direct destination: URL) {
        url = destination
        isAffiliate = false
    }

    init?(destination: URL, trackingURL: String? = TCGplayerOutboundLink.approvedTrackingURL) {
        let destinationString = destination.absoluteString
        guard TCGplayerLinkBuilder.providerURL(destinationString) != nil else { return nil }
        let path = destination.path(percentEncoded: false).split(separator: "/")
        guard !path.contains("."), !path.contains("..") else { return nil }

        let redirect = trackingURL.flatMap { Self.redirect(base: $0, destination: destinationString) }
        url = redirect ?? destination
        isAffiliate = redirect != nil
    }

    private static func redirect(base: String, destination: String) -> URL? {
        guard var components = URLComponents(string: base),
              components.scheme == "https", components.host == "partner.tcgplayer.com",
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil else { return nil }

        let path = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 5, path[0].isEmpty, path[1] == "c",
              path.dropFirst(2).allSatisfy({ id in
                  !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) }
              }) else { return nil }

        // Impact decodes u once. Escape existing percent escapes and every
        // reserved character so the destination's original bytes survive.
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = destination.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        components.percentEncodedQuery = "u=\(encoded)"
        return components.url
    }
}

/// Recovers the marketplace product for a Pokémon card resolved from the
/// on-device checklist.
///
/// The checklist proves identity and finish but deliberately carries no market
/// handle, so a scan resolved from it had no TCGplayer link and — for provider
/// sets that publish no artwork, such as MEP promos — no picture either. The
/// price shown for that scan was read from the provider's live record for the
/// same exact card, so presentation may read the product from that record too.
///
/// Every guard of `TCGplayerLinkBuilder` still applies, the record must be the
/// same card (id, set, number and name), and the selected finish must already
/// be one the scanned identity supports. Identity, finish and price are never
/// changed, and there is still no search fallback.
actor PokemonMarketProductRecovery {
    typealias Fetch = @Sendable (_ setID: String, _ localID: String) async throws -> TCGdexCard

    static let shared = PokemonMarketProductRecovery()

    private let fetch: Fetch
    private var records = BoundedCache<String, Task<TCGdexCard?, Never>>(capacity: 64)

    init(fetch: @escaping Fetch = { setID, localID in
        try await TCGdexService().fetchCard(setID: setID, localID: localID, recoversArtwork: false)
    }) {
        self.fetch = fetch
    }

    /// True only for a Pokémon record with no market handle anywhere in it.
    nonisolated static func needsRecovery(_ card: IdentifiedCard) -> Bool {
        guard case let .pokemon(pokemon, _) = card.legacyIdentity else { return false }
        return pokemon.pricing == nil && (pokemon.variantsDetailed ?? []).allSatisfy {
            $0.thirdParty?.tcgplayer == nil && $0.pricing?.tcgplayer == nil
        }
    }

    func destination(for card: IdentifiedCard, variant: PhysicalVariant?,
                     pokemonPrintRun: PokemonPrintRun?) async -> TCGplayerLinkBuilder.Destination? {
        if let direct = TCGplayerLinkBuilder.destination(for: card, variant: variant,
                                                         pokemonPrintRun: pokemonPrintRun) {
            return direct
        }
        guard Self.needsRecovery(card), case let .pokemon(offline, setCode) = card.legacyIdentity else { return nil }
        if let variant, !offline.catalogVariants.contains(where: { $0.id == variant.id }) { return nil }
        guard let live = await record(setID: offline.set.id, localID: offline.localId),
              live.id == offline.id, live.set.id == offline.set.id, live.localId == offline.localId,
              CatalogIdentityNormalization.canonicalText(live.name)
                == CatalogIdentityNormalization.canonicalText(offline.name) else { return nil }
        var market = live
        market.reviewedAdditionalVariants = offline.reviewedAdditionalVariants
        market.acquisitionCatalog = offline.acquisitionCatalog
        return TCGplayerLinkBuilder.destination(for: .pokemon(market, setCode: setCode),
                                                variant: variant, pokemonPrintRun: pokemonPrintRun)
    }

    private func record(setID: String, localID: String) async -> TCGdexCard? {
        let key = setID + "-" + localID
        if let pending = records[key] { return await pending.value }
        let fetch = fetch
        let task = Task<TCGdexCard?, Never> { try? await fetch(setID, localID) }
        records[key] = task
        let result = await task.value
        // A miss or outage is not remembered; the next sheet may try again.
        if result == nil { records.removeValue(forKey: key) }
        return result
    }
}
