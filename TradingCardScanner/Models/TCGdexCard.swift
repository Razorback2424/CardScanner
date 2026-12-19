import Foundation
import PokemonCatalogCore

extension PokemonCatalogAdditionalVariant {
    func matchesCard(setID: String, cardID: String, localID: String, name: String) -> Bool {
        providerCardID == cardID && cardID == setID + "-" + localID
            && CatalogIdentityNormalization.canonicalText(canonicalName)
                == CatalogIdentityNormalization.canonicalText(name)
    }
}

struct TCGdexCard: Decodable, Identifiable, Sendable {
    let id: String
    let localId: String
    let name: String
    let image: String?
    let rarity: String?
    var illustrator: String?
    let set: TCGdexSetBrief
    /// Optional on purpose. A record that omits variants is a catalog that has
    /// nothing to say about finish — which the resolver records honestly. Making
    /// it required turned a missing field into a failed identification.
    let variants: TCGdexVariants?
    let pricing: TCGdexPricing?
    /// Per-object pricing. Preferred over `pricing` whenever present, because it
    /// is the only representation that can tell two parallels of one printing
    /// apart. Optional because older responses and many sets omit it.
    let variantsDetailed: [TCGdexDetailedVariant]?
    /// Physical slots reconstructed from a checklist or resolved cache.
    /// Provider responses derive their slots from the original detail and prices.
    var projectedCatalogVariants: [PhysicalVariant]?
    /// Device-local supplemental pricing; never decoded as TCGdex evidence.
    var supplementalTCGCSV: PokemonTCGCSVSnapshot? = nil
    /// Validated CDN evidence, kept out of the raw provider fingerprint.
    var recoveredArtwork: PokemonCatalogResolvedCardArtwork? = nil
    /// Installed by the catalog adapter from its verified registry, never
    /// decoded from a provider response or trusted from a disk cache.
    var reviewedAdditionalVariants: [PokemonCatalogAdditionalVariant] = []
    /// Runtime authority for this card. Provider and resolved-cache bytes never supply it.
    var acquisitionCatalog: PokemonCatalogRegistry?
    private var hasPlainHoloLane = false
    private var hasPlainReverseLane = false

    func applyingAdditionalVariants(from registry: PokemonCatalogRegistry) -> Self {
        var card = self
        card.acquisitionCatalog = registry
        card.reviewedAdditionalVariants = registry.descriptor(forProviderSetID: set.id)?
            .additionalVariants?.filter { $0.providerCardID == id } ?? []
        return card
    }

    private var providerArtworkURL: String? {
        guard let image,
              let url = URL(string: image), url.scheme?.lowercased() == "https",
              url.host != nil, !url.path.isEmpty else { return nil }
        return image
    }
    var storedArtworkURL: String? {
        PokemonReviewedArtworkCatalog.printing(for: self)?.imageURL?.absoluteString
            ?? providerArtworkURL ?? recoveredArtwork?.imageURL
    }

    enum CodingKeys: String, CodingKey {
        case id, localId, name, image, rarity, illustrator, set, variants, pricing
        case variantsDetailed = "variants_detailed"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        image = try container.decodeIfPresent(String.self, forKey: .image)
        rarity = try container.decodeIfPresent(String.self, forKey: .rarity)
        illustrator = try? container.decodeIfPresent(String.self, forKey: .illustrator)
        set = try container.decode(TCGdexSetBrief.self, forKey: .set)
        variants = try container.decodeIfPresent(TCGdexVariants.self, forKey: .variants)
        pricing = try container.decodeIfPresent(TCGdexPricing.self, forKey: .pricing)
        variantsDetailed = try container.decodeIfPresent(
            [TCGdexDetailedVariant].self,
            forKey: .variantsDetailed
        )
        projectedCatalogVariants = nil

        if let stringValue = try? container.decode(String.self, forKey: .localId) {
            localId = stringValue
        } else {
            let intValue = try container.decode(Int.self, forKey: .localId)
            localId = String(intValue)
        }
    }

    /// Creates the smallest honest card record that can be built from an
    /// offline checklist or a secondary catalog. It intentionally has no
    /// pricing and no inferred finish information. Those facts must come from
    /// a provider response or a later user choice.
    init(
        id: String,
        localId: String,
        name: String,
        image: String?,
        rarity: String?,
        set: TCGdexSetBrief,
        variants: TCGdexVariants?,
        pricing: TCGdexPricing?,
        variantsDetailed: [TCGdexDetailedVariant]?,
        projectedCatalogVariants: [PhysicalVariant]? = nil,
        hasPlainHoloLane: Bool = false,
        hasPlainReverseLane: Bool = false,
        illustrator: String? = nil
    ) {
        self.id = id
        self.localId = localId
        self.name = name
        self.image = image
        self.rarity = rarity
        self.illustrator = illustrator
        self.set = set
        self.variants = variants
        self.pricing = pricing
        self.variantsDetailed = variantsDetailed
        self.projectedCatalogVariants = projectedCatalogVariants
        self.hasPlainHoloLane = hasPlainHoloLane
        self.hasPlainReverseLane = hasPlainReverseLane
    }

    var illustrators: [String] {
        let credits = CatalogIllustrators.cleaned([illustrator])
        return credits.isEmpty
            ? CatalogIllustrators.bundled(for: .pokemon)?.credits(providerID: id, setID: set.id) ?? []
            : credits
    }

    var highImageURL: URL? {
        guard let image = storedArtworkURL else { return nil }
        guard let url = URL(string: image) else { return nil }
        return url.pathExtension.isEmpty ? URL(string: image + "/high.png") : url
    }

    var lowImageURL: URL? {
        if let printing = PokemonReviewedArtworkCatalog.printing(for: self) { return printing.thumbnailURL }
        if providerArtworkURL == nil, let recoveredArtwork {
            return URL(string: recoveredArtwork.thumbnailURL)
        }
        guard let image = providerArtworkURL, let url = URL(string: image) else { return nil }
        return url.pathExtension.isEmpty ? URL(string: image + "/low.png") : url
    }

    var catalogVariants: [PhysicalVariant] {
        if let reviewed = PokemonDeltaReignCatalog.card(for: self), reviewed.isPromo {
            return reviewed.printings.map(\.variant)
        }
        let variants: [PhysicalVariant]
        if let certified = PokemonFinishCoverage.variants(cardID: id) {
            variants = addingReviewedVariants(to: certified)
        } else {
            variants = PokemonFinishMinimumCatalog.projectingLegacy(cardID: id, variants: catalogVariantsWithoutCertification)
        }
        var additions = PokemonBattleDeckFinishCatalog.entries(for: self).map(\.variant)
        additions += PokemonReviewedMarketProduct.prizePackVariants(for: self)
        if PokemonDeltaReignCatalog.card(for: self) != nil { additions.append(.normal) }
        return additions.isEmpty ? variants : ScanText.unique(variants + additions)
    }

    /// Merge the provider's broad flags with its individual objects. A broad
    /// flag can summarize a detailed foil pattern already in the result.
    ///
    /// The supplemental rules layer may still widen this for sets whose parallel
    /// patterns TCGdex does not model at all; no *rule* is applied here.
    var catalogVariantsWithoutCertification: [PhysicalVariant] {
        if let printing = PokemonReviewedArtworkCatalog.printing(for: self) {
            return addingReviewedVariants(to: printing.variants)
        }
        if let printing = PokemonReviewedEnergyCatalog.unnumberedPrinting(for: self) {
            return addingReviewedVariants(to: printing.variants)
        }
        if let reviewed = PokemonVariantRules.reviewedVariants(cardID: id) { return addingReviewedVariants(to: reviewed) }
        // Reviewed exact products in both 30th sets are Holofoil. The upstream
        // generated Normal flag is incorrect; unrelated/unknown cards keep it.
        if PokemonTCGCSVMapping.byCardID[id]?.setID == set.id { return addingReviewedVariants(to: [.holo]) }
        if let projectedCatalogVariants {
            return addingReviewedVariants(to: PokemonFinishMinimumCatalog.retainingMinimum(
                cardID: id, variants: projectedCatalogVariants))
        }
        var result: [PhysicalVariant] = []
        if let variants {
            if variants.normal { result.append(.normal) }
            if variants.holo { result.append(.holo) }
            if variants.reverse { result.append(.reverse) }
            if variants.firstEdition { result.append(.firstEdition) }
        }
        let stampChoices = discriminatingStampVariants
        let replacedBaseIDs = Set(stampChoices.map(\.baseID))
        result.removeAll { replacedBaseIDs.contains($0.id) }

        // `variants_detailed` is the only place parallel patterns appear. Each
        // entry is TCGdex stating that this physical object exists, which is the
        // same class of fact as the booleans above — so it belongs here, and a
        // pattern the boolean set cannot express stops being invisible.
        for detailed in variantsDetailed ?? [] {
            guard detailed.isStandardEnglish,
                  let variant = detailed.physicalVariant,
                  !replacedBaseIDs.contains(variant.id),
                  !result.contains(variant) else { continue }
            result.append(variant)
        }
        for choice in stampChoices where !result.contains(choice.variant) {
            result.append(choice.variant)
        }
        if PokemonReviewedParallelCatalog.entry(cardID: id)?.matches(self) == true,
           !result.contains(PokemonReviewedParallelCatalog.variant) {
            result.append(PokemonReviewedParallelCatalog.variant)
        }
        let prices = pricing?.tcgplayer
        if variants?.holo == true, !hasPlainHoloLane, prices?.holo == nil, prices?.holofoil == nil {
            let holoDetails = standardEnglishDetails(type: "holo")
            if !holoDetails.isEmpty, holoDetails.allSatisfy({ $0.foil?.lowercased() == "cosmos" }) {
                result.removeAll { $0 == .holo }
            }
        }
        if set.id == "me02.5", variants?.reverse == true, !hasPlainReverseLane,
           prices?.reverse == nil, prices?.reverseHolofoil == nil {
            let patterns = Set(standardEnglishDetails(type: "reverse").map { $0.physicalVariant?.id ?? "" })
            if patterns.count == 2, patterns.contains("energy"),
               patterns.isSubset(of: PokemonFinishMinimumCatalog.ascendedHeroesReversePatterns) {
                result.removeAll { $0 == .reverse }
            }
        }
        let retained = PokemonFinishMinimumCatalog.retainingMinimum(cardID: id, variants: result)
        return addingReviewedVariants(to: retained)
    }

    private func standardEnglishDetails(type: String) -> [TCGdexDetailedVariant] {
        (variantsDetailed ?? []).filter {
            $0.type == type && $0.isStandardEnglish && ($0.size ?? "standard").lowercased() == "standard"
        }
    }

    var authorizedJumbo: PokemonCatalogAdditionalVariant? {
        authorizedAdditionalVariants.first { $0.variantID == "jumbo" }
    }

    var authorizedAdditionalVariants: [PokemonCatalogAdditionalVariant] {
        reviewedAdditionalVariants.filter {
            $0.matchesCard(setID: set.id, cardID: id, localID: localId, name: name)
        }
    }

    private func addingReviewedVariants(to variants: [PhysicalVariant]) -> [PhysicalVariant] {
        var result = variants
        for reviewed in authorizedAdditionalVariants where reviewed.addsMembership {
            let variant: PhysicalVariant = reviewed.variantID == "jumbo" ? .jumbo
                : .pokemonFoilPattern(reviewed.variantID)
            if !result.contains(where: { $0.id == variant.id }) { result.append(variant) }
        }
        return result
    }

    var signedNormalNeedsReview: Bool {
        authorizedAdditionalVariants.contains { $0.normalNeedsReview == true }
    }

    var jumboDetailedVariants: [TCGdexDetailedVariant] {
        additionalDetailedVariants(for: "jumbo")
    }

    func additionalDetailedVariants(for variantID: String) -> [TCGdexDetailedVariant] {
        guard let reviewed = authorizedAdditionalVariants.first(where: { $0.variantID == variantID }) else { return [] }
        return (variantsDetailed ?? []).filter {
            reviewed.matchesProviderDetail(type: $0.type, size: $0.size, foil: $0.foil,
                stamp: $0.stamp, subtype: $0.subtype, languages: $0.languages)
        }
    }

    /// The `variants_detailed` entry describing one physical object, if TCGdex
    /// published one for it.
    func detailedVariant(for variant: PhysicalVariant) -> TCGdexDetailedVariant? {
        if variant == .jumbo {
            return jumboDetailedVariants.count == 1 ? jumboDetailedVariants.first : nil
        }
        guard !PokemonVariantRules.requiresPhysicalReview(cardID: id, variant: variant) else { return nil }
        if PokemonReviewedPhysicalObjects.all.contains(variant) {
            return variantsDetailed?.first { PokemonReviewedPhysicalObjects.variant(for: $0, on: self) == variant }
        }
        if PokemonCatalogStampVariant.decode(variant.id) != nil {
            return variantsDetailed?.first { $0.isStandardEnglish && $0.stampedPhysicalVariant?.id == variant.id }
        }
        return variantsDetailed?.first {
            $0.isStandardEnglish && $0.physicalVariant == variant && $0.genericStamps.isEmpty
        } ?? variantsDetailed?.first { $0.isStandardEnglish && $0.physicalVariant == variant }
    }

    /// Exact stamp choices are exposed only when TCGdex publishes more than one
    /// standard English physical object for the same base finish and a stamp is
    /// one of the discriminators. A lone stamped record (common in the current
    /// data) is not evidence that an unstamped counterpart exists.
    private var discriminatingStampVariants: [(baseID: String, variant: PhysicalVariant)] {
        let eligible = (variantsDetailed ?? []).filter { $0.isStandardEnglish }
        let groups = Dictionary(grouping: eligible) { $0.physicalVariant?.id ?? "" }
        return groups.values.flatMap { group -> [(baseID: String, variant: PhysicalVariant)] in
            guard group.count > 1,
                  group.contains(where: { !$0.genericStamps.isEmpty }) else { return [] }
            let descriptors = Set(group.map { $0.stampDescriptor })
            guard descriptors.count > 1 else { return [] }
            return group.compactMap { detailed in
                guard let base = detailed.physicalVariant else { return nil }
                if detailed.genericStamps.isEmpty {
                    return (baseID: base.id, variant: base)
                }
                guard let stamped = detailed.stampedPhysicalVariant else { return nil }
                return (baseID: base.id, variant: stamped)
            }
        }
    }
}

/// One row of the "what does this printing cost" panel.
///
/// Every row is USD or it is explicitly nothing. There is no currency field
/// because there is no second currency: a foreign-marketplace figure is not a
/// weaker price this app is willing to show, it is a different question, and
/// rendering it beside dollars invites exactly the comparison it cannot
/// support. A finish the catalog says exists but nobody publishes a dollar
/// price for is still listed — as a stated gap, so it can be chased down
/// rather than silently disappearing.
struct CardMarketPrice: Identifiable, Equatable, Sendable {
    enum Availability: Equatable, Sendable {
        /// A USD market price, in dollars.
        case published(Double)
        /// The named source was consulted and publishes no USD figure for this
        /// exact physical variant. `nil` means no source could be consulted at
        /// all, which is a different fact from a source that answered "none".
        case noUSDQuote(PriceSource?)
    }

    /// Which `PhysicalVariant` this row belongs to, when the catalog says so.
    let variantID: String?
    let label: String
    let availability: Availability

    var id: String { label }

    /// The dollar amount, or `nil` for a stated gap.
    var value: Double? {
        guard case let .published(amount) = availability else { return nil }
        return amount
    }

    var isGap: Bool { value == nil }
}

struct TCGdexSetBrief: Decodable, Sendable {
    let id: String
    let name: String
    let cardCount: TCGdexCardCount
}

struct TCGdexCardCount: Decodable, Sendable {
    let total: Int
    let official: Int
    let normal: Int?
    let reverse: Int?
    let holo: Int?
    let firstEd: Int?

    init(
        total: Int,
        official: Int,
        normal: Int? = nil,
        reverse: Int? = nil,
        holo: Int? = nil,
        firstEd: Int? = nil
    ) {
        self.total = total
        self.official = official
        self.normal = normal
        self.reverse = reverse
        self.holo = holo
        self.firstEd = firstEd
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        total = try container.decode(Int.self, forKey: .total)
        official = try container.decode(Int.self, forKey: .official)
        normal = try container.decodeIfPresent(Int.self, forKey: .normal)
        reverse = try container.decodeIfPresent(Int.self, forKey: .reverse)
        holo = try container.decodeIfPresent(Int.self, forKey: .holo)
        firstEd = try container.decodeIfPresent(Int.self, forKey: .firstEd)
    }

    private enum CodingKeys: String, CodingKey {
        case total, official, normal, reverse, holo, firstEd
    }
}

struct TCGdexSetSeries: Decodable, Sendable {
    let id: String
    let name: String?
}

struct TCGdexSetAbbreviation: Decodable, Sendable {
    let official: String?
}

struct TCGdexSetCatalog: Decodable, Sendable {
    let id: String
    let name: String
    let cards: [TCGdexCardBrief]
    let logo: String?
    let symbol: String?
    let releaseDate: String?
    let tcgOnline: String?
    let cardCount: TCGdexCardCount?
    /// Retained for provider evidence and artwork derivation parity. The app
    /// never turns this value into scanner authority directly.
    let serie: TCGdexSetSeries?
    let abbreviation: TCGdexSetAbbreviation?

    enum CodingKeys: String, CodingKey {
        case id, name, cards, logo, symbol, releaseDate, tcgOnline, cardCount
        case serie, abbreviation
    }
}

struct TCGdexCardBrief: Decodable, Sendable {
    let id: String
    let localId: String
    let name: String
    let image: String?

    enum CodingKeys: String, CodingKey {
        case id, localId, name, image
    }

    init(id: String, localId: String, name: String, image: String?) {
        self.id = id
        self.localId = localId
        self.name = name
        self.image = image
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        image = try container.decodeIfPresent(String.self, forKey: .image)
        if let stringValue = try? container.decode(String.self, forKey: .localId) {
            localId = stringValue
        } else {
            localId = String(try container.decode(Int.self, forKey: .localId))
        }
    }
}

/// Minimal Pokémon TCG API representation used as a bounded secondary source
/// when TCGdex is unavailable, and as an artwork fallback for imports. Scanner
/// callers still validate set and number before accepting the result.
struct PokemonTCGAPIResponse: Decodable, Sendable {
    let data: [PokemonTCGAPICard]
}

/// The smaller response shape used by the set-wide price query. Keeping this
/// separate from the scanner's artwork/card model means `select=id,number,
/// tcgplayer` can remain genuinely small and does not acquire fake required
/// fields just to satisfy the exact-card fallback model.
struct PokemonTCGBulkPriceResponse: Decodable, Sendable {
    let data: [PokemonTCGBulkPriceCard]
    let totalCount: Int?

    enum CodingKeys: String, CodingKey {
        case data
        case totalCount = "totalCount"
    }
}

struct PokemonTCGBulkPriceCard: Decodable, Sendable {
    let id: String
    let number: String?
    let tcgplayer: PokemonTCGBulkTCGPlayer?
}

struct PokemonTCGBulkTCGPlayer: Decodable, Sendable {
    let prices: [String: PokemonTCGBulkPricePoint]?
    /// Provider date for the price block, not the time this device fetched it.
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case prices
        case updatedAt = "updatedAt"
    }
}

struct PokemonTCGBulkPricePoint: Decodable, Sendable {
    let market: Double?
}

struct PokemonTCGAPISingleResponse: Decodable, Sendable {
    let data: PokemonTCGAPICard
}

struct PokemonTCGAPICard: Decodable, Sendable {
    let id: String
    let name: String
    let number: String
    let set: PokemonTCGAPISet
    let images: PokemonTCGAPIImages
    var rarity: String? = nil
    var artist: String? = nil
}

struct PokemonTCGAPISet: Decodable, Sendable {
    let id: String?
    let name: String
    let printedTotal: Int?
}

struct PokemonTCGAPIImages: Decodable, Sendable {
    let small: URL
    let large: URL
}

struct TCGdexVariants: Decodable, Sendable {
    let firstEdition: Bool
    let holo: Bool
    let normal: Bool
    let reverse: Bool
    let wPromo: Bool?
}

struct TCGdexPricing: Decodable, Sendable {
    let tcgplayer: TCGPlayerPricing?
    /// Cardmarket is the only source TCGdex populates for a good deal of the
    /// promo catalogue, where the TCGplayer block is present but null. It is a
    /// different marketplace in a different currency, never a USD substitute.
    let cardmarket: CardmarketPricing?
}

/// One entry of TCGdex's `variants_detailed` array: a single physically distinct
/// printing, with pricing scoped to *that* object rather than to the card.
///
/// This is what makes parallel patterns priceable. TCGdex types every parallel
/// as `reverse` and distinguishes them only by `foil` and by the marketplace
/// product id carried inside `pricing`, so the flat per-card pricing object
/// cannot represent them — a Poké Ball and a Master Ball copy collapse onto one
/// another there.
struct TCGdexDetailedVariant: Decodable, Sendable {
    /// `normal`, `holo`, `reverse`, `firstEdition`.
    let type: String?
    let subtype: String?
    /// TCGdex intentionally models this as an array: a prerelease Staff card can
    /// carry both the set-logo and Staff marks.
    let stamp: [String]?
    /// The parallel pattern, when this is one: `pokeball`, `masterball`,
    /// `duskball`, `energy`, `cosmos`… Absent for the plain printing.
    let foil: String?
    let size: String?
    let variantId: String?
    let pricing: TCGdexPricing?
    let languages: [String]?
    let thirdParty: TCGdexVariantThirdParty?

    var isFirstEdition: Bool {
        type == "firstEdition" || (stamp ?? []).contains {
            $0.caseInsensitiveCompare("1st-edition") == .orderedSame
        }
    }

    /// The physical object this entry describes.
    ///
    /// A named pattern always wins over `type`, because that is precisely the
    /// distinction `type` throws away. A pattern this build has never heard of
    /// is carried through under its own name rather than being folded into plain
    /// reverse — an unrecognised parallel is still a distinct object, and
    /// letting it answer to `.reverse` would hand a reverse holo the price of a
    /// scarcer parallel.
    var physicalVariant: PhysicalVariant? {
        if let foil, !foil.trimmingCharacters(in: .whitespaces).isEmpty {
            // Offline checklist rows can carry an already-serialized named
            // variant, including stamped releases. Resolve those ids first so
            // the persisted identity keeps its human-readable label. Unknown
            // foil patterns still pass through unchanged below.
            return PhysicalVariant.named(foil) ?? PhysicalVariant.pokemonFoilPattern(foil)
        }
        switch type {
        case "normal": return .normal
        case "holo": return .holo
        case "reverse": return .reverse
        case "firstEdition": return .firstEdition
        default: return nil
        }
    }

    /// 1st Edition remains in the app's established print-run flow. Feeding it
    /// into the generic stamp picker would ask twice and could change existing
    /// Base Set pricing, so only other stamps participate here.
    var genericStamps: [String] {
        (stamp ?? []).filter { $0.caseInsensitiveCompare("1st-edition") != .orderedSame }
    }

    var stampedPhysicalVariant: PhysicalVariant? {
        guard let base = physicalVariant else { return nil }
        return PokemonCatalogStampVariant.make(
            base: base,
            stamps: genericStamps,
            subtype: subtype
        )
    }

    var stampDescriptor: String {
        let stamps = genericStamps.map { $0.lowercased() }.sorted().joined(separator: ",")
        return "\(stamps)|\(subtype?.lowercased() ?? "")"
    }

    var isEnglish: Bool {
        languages == nil || languages?.contains(where: {
                $0.caseInsensitiveCompare("en") == .orderedSame
            }) == true
    }

    var isStandardEnglish: Bool {
        size?.caseInsensitiveCompare("jumbo") != .orderedSame && isEnglish
    }

    /// The marketplace listing key this entry's `type` would normally be read
    /// from. Used as a preference, not a requirement — see `marketPrice`.
    var preferredListing: String? {
        switch type {
        case "normal": return "normal"
        case "holo": return "holofoil"
        case "reverse": return "reverse-holofoil"
        default: return nil
        }
    }
}

struct TCGdexVariantThirdParty: Decodable, Sendable {
    let tcgplayer: Int?
    let cardmarket: Int?
    let cardtrader: Int?
}

/// Cardmarket's aggregate figures, in euros. Field names are Cardmarket's own.
struct CardmarketPricing: Decodable, Sendable {
    let updated: String?
    let unit: String?
    /// 30-day average, which is the steadiest of the published figures and the
    /// one least distorted by a single outlying sale.
    let avg30: Double?
    let avg7: Double?
    let trend: Double?
    let avg: Double?

    enum CodingKeys: String, CodingKey {
        case updated, unit, avg30, avg7, trend, avg
    }

    var updatedAt: Date? {
        updated.flatMap(FlexibleDate.parse)
    }

    var currencyCode: String {
        (unit?.uppercased()).flatMap { $0 == "EUR" || $0 == "\u{20AC}" ? "EUR" : $0 } ?? "EUR"
    }

    /// Preference order runs steadiest-first. `trend` is Cardmarket's own
    /// smoothed current figure and is the closest analogue to a market price;
    /// the averages back it up when it is absent.
    var marketPrice: Double? {
        trend ?? avg30 ?? avg7 ?? avg
    }
}

struct TCGPlayerPricing: Decodable, Sendable {
    /// When TCGplayer's data is current through, per TCGdex. This is not the same
    /// fact as when this app fetched it, and the two must never be presented as
    /// one — a price checked at 3:20pm whose market data is from 1:07pm is
    /// current *as of 1:07pm*.
    let updated: String?
    let normal: TCGPlayerPricePoint?
    let holo: TCGPlayerPricePoint?
    let holofoil: TCGPlayerPricePoint?
    let reverse: TCGPlayerPricePoint?
    let reverseHolofoil: TCGPlayerPricePoint?
    var unit: String? = nil
    /// WotC split sets (Jungle, Fossil, Team Rocket, Gym, Neo) keep both runs
    /// under one product and qualify each listing by run instead.
    var unlimited: TCGPlayerPricePoint? = nil
    var unlimitedHolofoil: TCGPlayerPricePoint? = nil
    var firstEdition: TCGPlayerPricePoint? = nil
    var firstEditionHolofoil: TCGPlayerPricePoint? = nil

    enum CodingKeys: String, CodingKey {
        case updated, unit
        case normal
        case holo
        case holofoil
        case reverse
        case reverseHolofoil = "reverse-holofoil"
        case unlimited
        case unlimitedHolofoil = "unlimited-holofoil"
        case firstEdition = "1st-edition"
        case firstEditionHolofoil = "1st-edition-holofoil"
    }

    var updatedAt: Date? {
        updated.flatMap(FlexibleDate.parse)
    }
}

/// Provider timestamp formats vary and change. Parsing leniently and returning
/// `nil` on anything unrecognised keeps a format change from turning into a
/// false freshness claim.
enum FlexibleDate {
    private static let isoWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let dayOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let dayAndTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static func parse(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return isoWithFraction.date(from: trimmed)
            ?? iso.date(from: trimmed)
            ?? dayAndTime.date(from: trimmed)
            ?? dayOnly.date(from: trimmed)
    }
}

struct TCGPlayerPricePoint: Decodable, Sendable {
    let marketPrice: Double?
    var productID: Int? = nil

    enum CodingKeys: String, CodingKey {
        case marketPrice
        case productID = "productId"
    }
}

/// The exact Scryfall printing returned by the direct set/number/language lookup.
struct ScryfallCard: Codable, Identifiable, Sendable {
    let object: String?
    let id: String
    let oracleID: String?
    let setID: String?
    let games: [String]?
    let oversized: Bool?
    let name: String
    let setCode: String
    let setName: String
    let collectorNumber: String
    let language: String
    let digital: Bool
    /// Kept for diagnostics only. Frame is a cosmetic fact and deliberately does
    /// not decide whether a printing is supported.
    let frame: String?
    /// Whether this is a single scannable card at all, as opposed to a token,
    /// emblem or art-series print.
    let layout: String?
    let rarity: String?
    /// Scryfall's machine-readable treatment signals. They are evidence about
    /// the printed face, not alternate finish values, so they stay beside
    /// `finishes` rather than being folded into `PhysicalVariant`.
    let promoTypes: [String]?
    let frameEffects: [String]?
    /// Variations are retained as provider evidence. A variation is not itself
    /// a treatment: it can describe a same-number printing relationship that
    /// needs separate identity work later.
    let variation: Bool?
    let variationOf: String?
    /// Scryfall publishes exactly which finishes a printing exists in
    /// (`nonfoil`, `foil`, `etched`). That is authoritative physical-variant
    /// data, so `PhysicalVariant` ids for Magic are these strings verbatim —
    /// there is no translation table to fall out of date.
    let finishes: [String]?
    /// Printing release date. Scryfall publishes it per card, which is what lets
    /// Magic sets be grouped in release order without a local set directory.
    let releasedAt: String?
    /// Scryfall publishes prices as strings and does not stamp them with its own
    /// "current through" time, so this app may only report when *it* checked.
    let prices: ScryfallPrices?
    let imageURIs: ScryfallImageURIs?
    let cardFaces: [ScryfallCardFace]?
    /// Scryfall supplies marketplace URLs for this exact printing. These are
    /// safer than constructing a marketplace search from a card name.
    let purchaseURIs: ScryfallPurchaseURIs?
    /// The marketplace product id, where Scryfall has one.
    ///
    /// Absent for some of the printings that need the price fallback most: art
    /// cards and tokens commonly come back `null`. When present, it belongs to
    /// the exact Scryfall printing, including a treated foil printing.
    let tcgplayerID: Int?
    /// Some etched printings have a separate marketplace product from the
    /// same collector-number card's ordinary foil/nonfoil product.
    let tcgplayerEtchedID: Int?
    var artist: String? = nil
    var artistIDs: [String]? = nil
    var catalogIllustratorCredits: [String]? = nil

    enum CodingKeys: String, CodingKey {
        case object, id, name, digital, frame, layout, rarity, finishes, prices, artist
        case games, oversized
        case oracleID = "oracle_id"
        case setID = "set_id"
        case promoTypes = "promo_types"
        case frameEffects = "frame_effects"
        case variation
        case variationOf = "variation_of"
        case setCode = "set"
        case setName = "set_name"
        case collectorNumber = "collector_number"
        case language = "lang"
        case releasedAt = "released_at"
        case imageURIs = "image_uris"
        case cardFaces = "card_faces"
        case purchaseURIs = "purchase_uris"
        case tcgplayerID = "tcgplayer_id"
        case tcgplayerEtchedID = "tcgplayer_etched_id"
        case artistIDs = "artist_ids"
        case catalogIllustratorCredits = "illustratorCredits"
    }

    var releaseDate: Date? {
        releasedAt.flatMap(FlexibleDate.parse)
    }

    var illustrators: [String] {
        if let catalogIllustratorCredits, !catalogIllustratorCredits.isEmpty { return catalogIllustratorCredits }
        let faceCredits = CatalogIllustrators.cleaned(cardFaces?.flatMap {
            CatalogIllustrators.scryfallNames($0.artist, artistIDs: $0.artistIDs).map(Optional.some)
        } ?? [])
        if !faceCredits.isEmpty { return faceCredits }
        let credits = CatalogIllustrators.scryfallNames(artist, artistIDs: artistIDs)
        return credits.isEmpty
            ? CatalogIllustrators.bundled(for: .magic)?.credits(providerID: id, setID: setCode) ?? []
            : credits
    }

    func matchesCatalogName(_ normalizedQuery: String) -> Bool {
        ([name] + (cardFaces?.compactMap(\.name) ?? [])).contains {
            CardNameSearch.normalize($0).contains(normalizedQuery)
        }
    }

    var catalogVariants: [PhysicalVariant] {
        (finishes ?? []).map(PhysicalVariant.resolving)
    }

    /// An etched product may be distinct from the ordinary foil/nonfoil card.
    /// An absent finish can choose a product only when every possible finish
    /// has the same published handle.
    func tcgplayerProductID(for finish: PhysicalVariant?) -> Int? {
        guard let scope = tcgplayerFinishScope(for: finish) else { return nil }
        if tcgplayerID == nil, tcgplayerEtchedID == nil {
            // Scryfall publishes no product: a derived one prices the nonfoil card only.
            guard scope == [PhysicalVariant.nonfoil.id] else { return nil }
            return MagicDerivedProducts.nonfoilProductID(printingID: id)
        }
        let ordinary = tcgplayerID.flatMap { $0 > 0 ? $0 : nil }
        let etched = tcgplayerEtchedID.flatMap { $0 > 0 ? $0 : nil } ?? ordinary
        let products = scope.compactMap { $0 == "etched" ? etched : ordinary }
        guard products.count == scope.count, Set(products).count == 1 else { return nil }
        return products.first
    }

    /// Scryfall's general purchase URI cannot substitute for a separate etched
    /// handle. Other finishes can still use it when no numeric ID is published.
    func tcgplayerPurchaseURI(for finish: PhysicalVariant?) -> URL? {
        guard let scope = tcgplayerFinishScope(for: finish) else { return nil }
        if let etched = tcgplayerEtchedID, etched > 0, etched != tcgplayerID,
           scope.contains("etched") { return nil }
        return purchaseURIs?.tcgplayer
    }

    private func tcgplayerFinishScope(for finish: PhysicalVariant?) -> [String]? {
        let supported: Set<String> = ["nonfoil", "foil", "etched"]
        if let finish {
            let id = finish == .normal ? PhysicalVariant.nonfoil.id : finish.id
            guard supported.contains(id), finishes?.contains(id) ?? true else { return nil }
            return [id]
        }
        if let finishes {
            guard !finishes.isEmpty, finishes.allSatisfy(supported.contains) else { return nil }
            return finishes
        }
        // Older catalog payloads may omit finishes. Preserve an ordinary
        // handle only when no separate etched product creates ambiguity.
        if let etched = tcgplayerEtchedID, etched > 0, etched != tcgplayerID { return nil }
        return ["nonfoil", "foil"]
    }

    /// Treatment evidence is resolved from the exact Scryfall printing. The
    /// provider's fields identify known treatments for new cards, while the
    /// compact catalog contributes reviewed historical qualifiers such as NEO's
    /// Neon Ink colors.
    var magicTreatmentEvidence: MagicTreatmentEvidence {
        MagicTreatmentCatalogStore.bundledDefault.evidence(for: self)
    }

    func magicTreatmentEvidence(using catalog: MagicTreatmentCatalog) -> MagicTreatmentEvidence {
        catalog.evidence(for: self)
    }

    /// Browse detail has no selected physical finish. Keep the treatment visible
    /// without silently choosing foil; finish-aware surfaces use
    /// `MagicTreatmentEvidence.displayLabel(with:)` after resolution.
    var magicTreatmentDisplayLabel: String? {
        magicTreatmentEvidence.displayLabel
    }

    func magicTreatmentDisplayLabel(using catalog: MagicTreatmentCatalog) -> String? {
        catalog.evidence(for: self).displayLabel
    }

    var magicTreatmentDiagnostics: [MagicTreatmentDiagnostic] {
        MagicTreatmentCatalogStore.bundledDefault.diagnostics(for: self)
    }

    func magicTreatmentDiagnostics(using catalog: MagicTreatmentCatalog) -> [MagicTreatmentDiagnostic] {
        catalog.diagnostics(for: self)
    }

    /// DFCs put images on faces rather than the card root. The front is enough
    /// for MVP and does not need a special scanning path.
    var displayImageURL: URL? {
        imageURIs?.normal ?? cardFaces?.first?.imageURIs?.normal
    }

    var thumbnailImageURL: URL? {
        imageURIs?.small ?? cardFaces?.first?.imageURIs?.small ?? displayImageURL
    }
}

struct ScryfallPurchaseURIs: Codable, Sendable {
    let tcgplayer: URL?
}

struct ScryfallPrices: Codable, Sendable {
    let usd: String?
    let usdFoil: String?
    let usdEtched: String?

    enum CodingKeys: String, CodingKey {
        case usd
        case usdFoil = "usd_foil"
        case usdEtched = "usd_etched"
    }

    func value(forKey key: String) -> Double? {
        switch key {
        case "usd": return usd.flatMap(Double.init)
        case "usd_foil": return usdFoil.flatMap(Double.init)
        case "usd_etched": return usdEtched.flatMap(Double.init)
        default: return nil
        }
    }
}

struct ScryfallCardFace: Codable, Sendable {
    let name: String?
    let imageURIs: ScryfallImageURIs?
    var artist: String? = nil
    var artistIDs: [String]? = nil
    enum CodingKeys: String, CodingKey {
        case name, artist
        case imageURIs = "image_uris"
        case artistIDs = "artist_ids"
    }
}

struct ScryfallImageURIs: Codable, Sendable {
    let small: URL?
    let normal: URL?
    let artCrop: URL?

    enum CodingKeys: String, CodingKey {
        case small, normal
        case artCrop = "art_crop"
    }
}
