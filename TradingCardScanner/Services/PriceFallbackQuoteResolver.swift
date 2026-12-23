import Foundation
import SwiftData

/// A single-card answer from the collection's USD fallback path.
///
/// A failed request is intentionally not represented as `.unavailable`: only
/// the vendor confirming that the exact product lacks the requested listing is
/// evidence that a price is unavailable.
enum PriceFallbackQuoteResolution: Equatable {
    case lookup(PriceLookup)
    case failed(Failure)

    enum Failure: Equatable {
        case unsupportedGame
        case noExactPrice
        /// The vendor search did not identify this card as a product. This is
        /// a matching outcome, not proof that a matched product lacks a price.
        case notMatched
        /// The app has no safe mapping for this finish, so no vendor request
        /// was made and no price claim can be drawn from the result.
        case unsupportedFinish
        /// The app has no direct vendor identity for this treatment, so a
        /// name/set search was not made and the result must not become a cached
        /// product miss.
        case unsupportedTreatment
        case disabled
        case missingCredentials
        case budgetReached(resetAt: Date)
        case rateLimited(retryAt: Date)
        case requestFailed
        case cancelled
    }
}

/// A value snapshot of the collection identity needed by the fallback lookup.
/// SwiftData model objects are context-bound and must not be retained across
/// the paced network await. Callers capture this before starting the task, then
/// the resolver can safely use a context owned by that task.
struct PriceFallbackCardInput: Sendable {
    let game: CardGame
    let printingID: String
    let catalogID: String?
    let name: String
    let setName: String
    let cardNumber: String
    let variant: PhysicalVariant?
    let pokemonPrintRun: PokemonPrintRun?
    let treatmentIDs: [String]
    let marketVariantID: String?
    let lookupCandidates: [JustTCGBatchLookup]
    let exactPhysicalProductID: String?

    /// Read the model only on the executor that owns its context.
    init(
        card: CollectedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?
    ) {
        game = card.cardGame
        printingID = card.priceStorageID
        catalogID = card.catalogProviderID ?? (card.providerID.hasPrefix("csv:") ? nil : card.providerID)
        name = card.name
        setName = card.setName
        cardNumber = card.cardNumber
        self.variant = variant
        self.pokemonPrintRun = pokemonPrintRun
        treatmentIDs = card.magicTreatmentIDs(for: variant)
        // A vendor handle saved for a printing with a ledger hold may have
        // been resolved through the held product (D9).
        let held = game == .magic && MagicVendorHolds.hasHold(printingID: catalogID ?? printingID)
        marketVariantID = variant?.id == card.variantID && !held
            ? card.justTCGVariantID
            : nil

        let verified = PriceFallbackQuoteResolver.verifiedLookups(catalogID: catalogID ?? printingID, variant: variant)
        exactPhysicalProductID = verified.compactMap { lookup -> String? in
            guard case let .tcgplayerID(id) = lookup else { return nil }
            return id
        }.first
        let canUseStored = variant?.id == card.variantID
            && !(game == .pokemon && ProductFinish.printing(for: variant) == nil)
            && !PokemonVariantRules.requiresPhysicalReview(cardID: catalogID ?? printingID,
                variant: variant ?? PhysicalVariant(id: "unknown", label: "Unknown"))
        var candidates = verified
        if candidates.isEmpty, canUseStored, let tcgplayerProductID = card.tcgplayerProductID,
           !tcgplayerProductID.isEmpty,
           !MagicVendorHolds.isHeld(printingID: catalogID ?? printingID, productID: tcgplayerProductID) {
            candidates.append(.tcgplayerID(tcgplayerProductID))
        }
        if candidates.isEmpty, canUseStored, !held, let justTCGCardID = card.justTCGCardID,
           !justTCGCardID.isEmpty {
            candidates.append(.cardID(justTCGCardID))
        }
        lookupCandidates = candidates
    }
}

/// Reuses collection fallback matching for an individual quote without giving
/// Price Check ownership of collection valuation records.
///
/// The priority is deliberately fixed: a resolved marketplace variant is
/// exact by definition, then a verified stamped-product mapping, then the
/// identity-validated product search. This is the same order collection
/// refresh uses, expressed here without its batching and portfolio writes.
@MainActor
final class PriceFallbackQuoteResolver {
    private let context: ModelContext
    private let productService: ProductPriceService
    private let transport: JustTCGTransport
    private let marketPrices: PokemonMarketPriceResolver
    private let gameRegistry: CardGameRegistry
    private let shouldContinue: StorageGenerationContinuation

    init(
        context: ModelContext,
        productService: ProductPriceService = ProductPriceService.shared,
        transport: JustTCGTransport = JustTCGTransport.shared,
        tcgCSVSource: any PokemonTCGCSVPriceSource = PokemonTCGCSVPriceService.shared,
        gameRegistry: CardGameRegistry = .standard,
        shouldContinue: @escaping StorageGenerationContinuation = { true }
    ) {
        self.context = context
        self.productService = productService
        self.transport = transport
        self.marketPrices = PokemonMarketPriceResolver(source: tcgCSVSource)
        self.gameRegistry = gameRegistry
        self.shouldContinue = shouldContinue
    }

    /// Whether a catalog answer leaves work for the USD fallback. A non-USD
    /// catalog result remains displayable, but cannot finish a USD quote.
    nonisolated static func needsFallback(
        _ lookup: PriceLookup,
        identifiedCatalogCard: Bool = false
    ) -> Bool {
        switch lookup {
        case let .unavailable(source):
            // `unavailable(nil)` is deliberately not a persistable provider
            // observation, but an identified catalog card with no pricing
            // payload may still be quoted by the configured fallback vendor.
            return source != nil || identifiedCatalogCard
        case let .price(price):
            return !price.isUsableUSD
        }
    }

    func resolve(
        card: IdentifiedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?
    ) async -> PriceFallbackQuoteResolution {
        let treatmentIDs = MagicTreatmentKeyCodec.storedIDs(
            from: card.magicTreatments(for: variant)
        )
        return await resolve(
            game: card.game,
            printingID: Self.printingID(for: card, pokemonPrintRun: pokemonPrintRun),
            catalogID: card.providerID,
            name: card.name,
            setName: card.setName,
            cardNumber: card.cardNumber,
            variant: variant,
            pokemonPrintRun: pokemonPrintRun,
            treatmentIDs: treatmentIDs,
            lookupCandidates: Self.directLookups(card: card, variant: variant, pokemonPrintRun: pokemonPrintRun),
            exactPhysicalProductID: CardPricing.tcgplayerProductID(for: card, variant: variant, printRun: pokemonPrintRun).map(String.init)
        )
    }

    /// Resolves a stored collection identity without requiring a live catalog
    /// object. This is used by history corrections, where the collection row is
    /// the only identity available after the correction transaction completes.
    func resolve(
        card: CollectedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?
    ) async -> PriceFallbackQuoteResolution {
        let input = PriceFallbackCardInput(
            card: card,
            variant: variant,
            pokemonPrintRun: pokemonPrintRun
        )
        return await resolve(input)
    }

    func resolve(_ input: PriceFallbackCardInput) async -> PriceFallbackQuoteResolution {
        if input.game == .pokemon, input.exactPhysicalProductID == nil,
           ProductFinish.printing(for: input.variant) == nil, let catalogID = input.catalogID {
            do {
                let provider = try await TCGdexService().fetchCard(id: catalogID, recoversArtwork: false)
                guard !Task.isCancelled, shouldContinue() else { return .failed(.cancelled) }
                guard provider.id == catalogID else { return .failed(.notMatched) }
                let card = IdentifiedCard.pokemon(provider, setCode: "")
                let quote = CardPricing.price(for: card, variant: input.variant, magicTreatments: [],
                    pokemonPrintRun: input.pokemonPrintRun)
                if case .price = quote { return .lookup(quote) }
                let exact = CardPricing.tcgplayerProductID(for: card, variant: input.variant,
                    printRun: input.pokemonPrintRun).map(String.init)
                guard exact != nil else { return .failed(.unsupportedFinish) }
                return await resolve(game: input.game, printingID: input.printingID, catalogID: catalogID,
                    name: input.name, setName: input.setName, cardNumber: input.cardNumber, variant: input.variant,
                    pokemonPrintRun: input.pokemonPrintRun, treatmentIDs: input.treatmentIDs,
                    lookupCandidates: Self.directLookups(card: card, variant: input.variant, pokemonPrintRun: input.pokemonPrintRun),
                    exactPhysicalProductID: exact)
            } catch {
                return .failed(Task.isCancelled ? .cancelled : .requestFailed)
            }
        }
        return await resolve(
            game: input.game,
            printingID: input.printingID,
            catalogID: input.catalogID,
            name: input.name,
            setName: input.setName,
            cardNumber: input.cardNumber,
            variant: input.variant,
            pokemonPrintRun: input.pokemonPrintRun,
            treatmentIDs: input.treatmentIDs,
            marketVariantID: input.marketVariantID,
            lookupCandidates: input.lookupCandidates,
            exactPhysicalProductID: input.exactPhysicalProductID
        )
    }

    private func resolve(
        game: CardGame,
        printingID: String,
        catalogID: String?,
        name: String,
        setName: String,
        cardNumber: String,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?,
        treatmentIDs: [String] = [],
        marketVariantID: String? = nil,
        lookupCandidates: [JustTCGBatchLookup] = [],
        exactPhysicalProductID: String? = nil
    ) async -> PriceFallbackQuoteResolution {
        // This free exact-product path is independent of the paid vendor setting/key.
        guard gameRegistry.supports(game, .pricing) else { return .failed(.unsupportedGame) }
        let cardID = catalogID ?? printingID
        // D9: a held Magic product is never looked up for its printing, and a
        // handle cached for that printing may have come from it.
        let vendorHold = game == .magic && MagicVendorHolds.hasHold(printingID: cardID)
        let lookupCandidates = vendorHold
            ? MagicVendorHolds.filtering(lookupCandidates, printingID: cardID) : lookupCandidates
        let exactPhysicalProductID = vendorHold
            && MagicVendorHolds.isHeld(printingID: cardID, productID: exactPhysicalProductID)
            ? nil : exactPhysicalProductID
        let marketVariantID = vendorHold ? nil : marketVariantID
        if game == .pokemon, PokemonReviewedMarketProduct.usesReviewedVariantsOnly(cardID: cardID)
            || (variant == .normal
                && PokemonReviewedMarketProduct.entry(cardID: cardID, variantID: variant?.id) != nil) {
            guard pokemonPrintRun == nil,
                  let product = PokemonReviewedMarketProduct.entry(cardID: cardID, variantID: variant?.id),
                  product.matches(name: name, number: cardNumber), exactPhysicalProductID == String(product.productID)
            else { return .failed(.notMatched) }
        }
        if game == .pokemon, let variant {
            guard !PokemonVariantRules.requiresPhysicalReview(cardID: catalogID ?? printingID, variant: variant),
                  ProductFinish.printing(for: variant) != nil || exactPhysicalProductID != nil else {
                return .failed(.unsupportedFinish)
            }
        }
        let bulkQuote: PriceLookup?
        var bulkFailed = false
        do {
            bulkQuote = try await marketPrices.fallback(
                cardID: catalogID ?? printingID, game: game, variant: variant,
                printRun: pokemonPrintRun
            )
        } catch {
            if error is CancellationError || Task.isCancelled { return .failed(.cancelled) }
            bulkQuote = nil
            bulkFailed = true
        }
        guard !Task.isCancelled, shouldContinue() else { return .failed(.cancelled) }
        if let bulkQuote, case .price = bulkQuote { return .lookup(bulkQuote) }
        guard UserDefaults.standard.bool(forKey: "usesPriceFallback") else {
            if let bulkQuote { return .lookup(bulkQuote) }
            if bulkFailed { return .failed(.requestFailed) }
            return .failed(.disabled)
        }
        let key = ProductIdentity.key(
            game: game,
            printingID: printingID,
            variantID: variant?.id,
            treatmentIDs: treatmentIDs
        )
        let identities = ProductIdentityStore(context: context)
        let recordedVariantID = vendorHold ? nil : PriceStore(context: context)
            .record(forKey: PriceRecord.key(
                game: game,
                printingID: printingID,
                variantID: variant?.id,
                treatmentIDs: treatmentIDs
            ))?
            .marketVariantID
        let cachedCardID = vendorHold ? nil : identities.cachedCardID(forKey: key)
        let hasDirectVendorHandle = marketVariantID != nil
            || recordedVariantID != nil
            || cachedCardID?.isEmpty == false
            || lookupCandidates.contains { !$0.value.isEmpty }
        guard !(game == .magic && !treatmentIDs.isEmpty && !hasDirectVendorHandle) else {
            // The only unsafe case is a treatment row with no exact vendor
            // handle. Do not record `.noProductMatch`: that would suppress this
            // row for 30 days and turn a capability gap into vendor evidence.
            return .failed(.unsupportedTreatment)
        }
        guard PriceVendorCredentials.hasKey else {
            if let bulkQuote { return .lookup(bulkQuote) }
            if bulkFailed { return .failed(.requestFailed) }
            return .failed(.missingCredentials)
        }
        let target = MarketPriceTarget(
            priceKey: key,
            game: game,
            printingID: printingID,
            variantID: variant?.id,
            itemKind: .rawCard,
            // A collection record's resolved variant is the same exact
            // printing-and-finish identity as ProductIdentity's cache. Either
            // one takes precedence over a stamped mapping or a text search.
            marketVariantID: exactPhysicalProductID != nil || vendorHold ? nil : (marketVariantID
                ?? recordedVariantID
                ?? identities.cachedVariantID(forKey: key)),
            lookupCandidates: lookupCandidates,
            currentAmount: nil,
            lastCheckedAt: nil,
            magicTreatmentIDsRaw: treatmentIDs,
            exactPhysicalProductID: exactPhysicalProductID,
            pokemonPrintRun: pokemonPrintRun,
            isJapanese: ProductCatalogIdentity.game(for: game, catalogID: catalogID ?? printingID) == .pokemonJapan
        )

        if let lookup = target.lookup {
            // An unresolved cached vendor id is not evidence that this exact
            // listing is absent. `directQuote` returns a failure in that case,
            // so Price Check preserves a prior quote.
            return await directQuote(
                for: target,
                lookup: lookup,
                identities: identities,
                identityKey: key
            )
        }

        guard let subject = Self.subject(
            game: game,
            catalogID: catalogID,
            name: name,
            setName: setName,
            cardNumber: cardNumber,
            pokemonPrintRun: pokemonPrintRun,
            vendorCardID: cachedCardID,
            magicTreatmentIDsRaw: treatmentIDs
        ) else {
            return .failed(.requestFailed)
        }

        let outcome = await productService.quote(
            for: subject,
            variant: variant,
            lane: .interactive
        )
        guard !Task.isCancelled, shouldContinue() else { return .failed(.cancelled) }
        // The expensive search is also the mapping resolution. Persist it
        // before returning the quote so the next Price Check or collection
        // refresh can use a keyed batch request instead of searching again.
        guard identities.record(outcome, forKey: key, treatmentIDs: treatmentIDs),
              identities.save() else {
            return .failed(.requestFailed)
        }
        switch outcome {
        case let .price(price, _, _):
            return .lookup(.price(price))
        case .noListingForVariant:
            return .lookup(.unavailable(.justTCG))
        case .noProductMatch:
            return .failed(.notMatched)
        case .unsupportedFinish:
            return .failed(.unsupportedFinish)
        case .unsupportedTreatment:
            return .failed(.unsupportedTreatment)
        case .requestFailed:
            return .failed(.requestFailed)
        case let .budgetReached(resetAt):
            return .failed(.budgetReached(resetAt: resetAt))
        case let .rateLimited(retryAt):
            return .failed(.rateLimited(retryAt: retryAt))
        }
    }

    /// The verified marketplace product used for stamped Pokémon releases.
    /// These mappings are intentionally consulted before name/set matching.
    nonisolated static func verifiedLookups(
        card: IdentifiedCard,
        variant: PhysicalVariant?
    ) -> [JustTCGBatchLookup] {
        if PokemonReviewedMarketProduct.entry(cardID: card.providerID, variantID: variant?.id) != nil {
            guard case let .pokemon(payload, _) = card.legacyIdentity,
                  let product = PokemonReviewedMarketProduct.entry(for: payload, variantID: variant?.id) else { return [] }
            return [.tcgplayerID(String(product.productID))]
        }
        if PokemonReviewedMarketProduct.usesReviewedVariantsOnly(cardID: card.providerID) { return [] }
        return verifiedLookups(catalogID: card.providerID, variant: variant)
    }

    /// Direct provider identifiers avoid a paid name/set search. Stamped
    /// Pokémon releases have an app-maintained mapping; Magic cards can carry
    /// the same TCGplayer product id in Scryfall's purchase metadata.
    nonisolated static func directLookups(
        card: IdentifiedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun? = nil
    ) -> [JustTCGBatchLookup] {
        if pokemonPrintRun != nil,
           PokemonReviewedMarketProduct.entry(cardID: card.providerID, variantID: variant?.id) != nil { return [] }
        var lookups = verifiedLookups(card: card, variant: variant)
        if let productID = CardPricing.tcgplayerProductID(for: card, variant: variant, printRun: pokemonPrintRun) {
            lookups.append(.tcgplayerID(String(productID)))
        }
        let products = Set(lookups.compactMap { lookup -> String? in
            guard case let .tcgplayerID(id) = lookup else { return nil }
            return id
        })
        var seen = Set<JustTCGBatchLookup>()
        return products.count > 1 ? [] : lookups.filter { seen.insert($0).inserted }
    }

    nonisolated static func verifiedLookups(
        catalogID: String,
        variant: PhysicalVariant?
    ) -> [JustTCGBatchLookup] {
        if let product = PokemonReviewedMarketProduct.entry(cardID: catalogID, variantID: variant?.id) {
            return [.tcgplayerID(String(product.productID))]
        }
        guard let variant,
              let stamped = PokemonStampedReleaseCatalog.entries(providerID: catalogID)
                .first(where: { $0.variant.id == variant.id }) else {
            return []
        }
        return [.tcgplayerID(stamped.tcgplayerProductID)]
    }

    nonisolated static func subject(
        for card: IdentifiedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?,
        vendorCardID: String?
    ) -> ProductPriceSubject? {
        let treatmentIDs = MagicTreatmentKeyCodec.storedIDs(
            from: card.magicTreatments(for: variant)
        )
        return subject(
            game: card.game,
            catalogID: card.providerID,
            name: card.name,
            setName: card.setName,
            cardNumber: card.cardNumber,
            pokemonPrintRun: pokemonPrintRun,
            vendorCardID: vendorCardID,
            magicTreatmentIDsRaw: treatmentIDs
        )
    }

    nonisolated static func subject(
        game: CardGame,
        catalogID: String?,
        name: String,
        setName: String,
        cardNumber: String,
        pokemonPrintRun: PokemonPrintRun?,
        vendorCardID: String?,
        magicTreatmentIDsRaw: [String]
    ) -> ProductPriceSubject? {
        guard !name.isEmpty, !cardNumber.isEmpty else { return nil }
        return ProductPriceSubject(
            game: game,
            catalogID: catalogID,
            name: name,
            setName: setName,
            cardNumber: cardNumber,
            japaneseSetID: catalogID.flatMap(japaneseSetID(forCatalogCardID:)),
            pokemonPrintRun: pokemonPrintRun,
            vendorCardID: vendorCardID,
            magicTreatmentIDsRaw: magicTreatmentIDsRaw
        )
    }

    nonisolated static func printingID(
        for card: IdentifiedCard,
        pokemonPrintRun: PokemonPrintRun?
    ) -> String {
        printingID(for: card.providerID, pokemonPrintRun: pokemonPrintRun)
    }

    nonisolated static func printingID(for providerID: String, pokemonPrintRun: PokemonPrintRun?) -> String {
        pokemonPrintRun.map { "\(providerID)@\($0.rawValue)" } ?? providerID
    }

    /// The `ja` set id embedded in a Japanese catalog card id — `M2-001` is
    /// set `M2`. This keeps Japanese matching aligned with collection refresh.
    nonisolated static func japaneseSetID(forCatalogCardID id: String) -> String? {
        guard CatalogIdentityNormalization.locale(forCatalogCardID: id) == .ja,
              let separator = id.lastIndex(of: "-") else { return nil }
        return String(id[id.startIndex..<separator])
    }

    private func directQuote(
        for target: MarketPriceTarget,
        lookup: JustTCGBatchLookup,
        identities: ProductIdentityStore,
        identityKey: String
    ) async -> PriceFallbackQuoteResolution {
        guard !target.isTreatmentQualified || target.hasDirectVendorHandle else {
            // A handle-less treatment would fall back to name/set matching here,
            // which can select a different printing. Direct per-printing ids
            // are safe; this guard protects only the unresolved search path.
            return .failed(.unsupportedTreatment)
        }
        do {
            let client = JustTCGV1Client(transport: transport)
            let response = try await client.batchCards(
                [lookup],
                updatedAfter: nil,
                includePriceHistory: false,
                lane: .interactive
            )
            guard !Task.isCancelled, shouldContinue() else { return .failed(.cancelled) }

            switch JustTCGRefreshCoordinator.exactListing(
                lookup: lookup,
                owners: [target],
                response: response
            ) {
            case let .matched(card, variant):
                guard identities.recordBatchResolution(
                    forKey: identityKey,
                    cardID: card.uuid ?? card.id,
                    variantID: variant.variantId,
                    treatmentIDs: target.magicTreatmentIDsRaw,
                    at: .now
                ), identities.save() else {
                    return .failed(.requestFailed)
                }
                // A returned exact listing without a usable amount is not an
                // exact-listing miss. Match collection refresh by preserving a
                // prior quote instead of converting missing market data into a
                // definitive unavailable answer.
                guard let amount = variant.marketPriceUSD, Money(rounding: amount) != nil else {
                    return .failed(.requestFailed)
                }
                return .lookup(
                    .price(
                        NormalizedPrice(
                            unitMarketPriceUSD: amount,
                            currencyCode: "USD",
                            source: .justTCG,
                            sourceVariantID: variant.variantId ?? lookup.value,
                            sourceUpdatedAt: variant.updatedAt,
                            fetchedAt: variant.staleAsOf ?? .now
                        )
                    )
                )
            case .noExactListing:
                if let card = Self.card(for: lookup, in: response) {
                    guard identities.record(
                        .noListingForVariant(vendorCardID: card.uuid ?? card.id),
                        forKey: identityKey,
                        treatmentIDs: target.magicTreatmentIDsRaw
                    ), identities.save() else {
                        return .failed(.requestFailed)
                    }
                }
                return .lookup(.unavailable(.justTCG))
            case .unresolved:
                return .failed(.requestFailed)
            }
        } catch is CancellationError {
            return .failed(.cancelled)
        } catch let error as JustTCGTransport.TransportError {
            switch error {
            case let .budgetReached(resetAt), let .monthlyBudgetReached(resetAt):
                return .failed(.budgetReached(resetAt: resetAt))
            case let .rateLimited(retryAt):
                return .failed(.rateLimited(retryAt: retryAt))
            case .missingCredentials:
                return .failed(.missingCredentials)
            case .invalidURL, .badResponse:
                return .failed(.requestFailed)
            }
        } catch {
            return .failed(.requestFailed)
        }
    }

    private static func card(
        for lookup: JustTCGBatchLookup,
        in response: JustTCGBatchResponse
    ) -> JustTCGCard? {
        switch lookup {
        case let .cardID(id):
            return response.data.first { $0.uuid == id || $0.id == id }
        case let .tcgplayerID(id):
            return response.data.first { $0.tcgplayerId == id }
        case let .tcgplayerSKUID(id):
            return response.data.first { card in
                card.variants?.contains { $0.tcgplayerSkuId == id } == true
            }
        case let .scryfallID(id):
            return response.data.first { $0.scryfallId == id }
        case let .mtgjsonID(id):
            return response.data.first { $0.mtgjsonId == id }
        case .variantID:
            return nil
        }
    }
}
