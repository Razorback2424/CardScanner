import Foundation

enum CatalogFailurePresentation: Equatable {
    case connectivity
    case catalog
    case unavailable
    case accessUnavailable

    init(error: Error) {
        if let error = error as? JustTCGTransport.TransportError {
            switch error {
            case .missingCredentials, .badResponse(status: 401), .badResponse(status: 403):
                self = .accessUnavailable
                return
            default: break
            }
        }
        if error is CardGameSupportError { self = .unavailable }
        else if error is BrowseCatalogError || error is CatalogLookupError { self = .catalog }
        else { self = .connectivity }
    }

    var icon: String {
        switch self {
        case .connectivity: "wifi.exclamationmark"
        case .catalog: "rectangle.stack.badge.exclamationmark"
        case .unavailable: "shippingbox"
        case .accessUnavailable: "key"
        }
    }

    var message: String {
        switch self {
        case .connectivity: "We couldn’t reach the catalog. Check your connection and try again."
        case .catalog: "This listing needs updated catalog information. Refresh the catalog and try again."
        case .unavailable: "This feature isn’t available for this game in the current catalog."
        case .accessUnavailable:
            // The hosted pricing service has no user-supplied key to check.
            PricingProxy.isEnabled
                ? "This price source is unavailable right now. Try again later."
                : "Pricing access is unavailable. Check your API key and account access in Settings."
        }
    }

    var action: String? {
        switch self {
        case .connectivity: "Retry"
        case .catalog: "Refresh Catalog"
        case .unavailable, .accessUnavailable: nil
        }
    }
}

enum PokemonPrintRun: String, Hashable, Sendable, Codable {
    case firstEdition
    case shadowless
    case unlimited

    var label: String {
        switch self {
        case .firstEdition: return "1st Edition"
        case .shadowless: return "Shadowless"
        case .unlimited: return "Unlimited"
        }
    }
}

struct CatalogSetID: Hashable, Identifiable, Sendable, Codable {
    let game: CardGame
    let providerID: String
    var pokemonPrintRun: PokemonPrintRun? = nil

    var id: String {
        [game.rawValue, providerID.lowercased(), pokemonPrintRun?.rawValue]
            .compactMap { $0 }
            .joined(separator: ":")
    }
}

struct CatalogSet: Identifiable, Hashable, Sendable, Codable {
    let catalogID: CatalogSetID
    let name: String
    let code: String
    let logoURL: URL?
    let symbolURL: URL?
    let cardCount: Int?
    let releaseDate: Date?
    let sortRank: Int
    /// Signed catalog metadata authorizing the corresponding bundled artwork
    /// source. It is optional so legacy snapshots and non-Pokémon catalogs
    /// remain readable.
    var bundledArtworkSourceID: String? = nil
    /// Publisher-prepared card artwork hints used only after every real set-art
    /// candidate fails. Optional so old bundled/downloaded manifests decode.
    var artworkFallbackURLs: [URL]? = nil
    /// True only when the active signed catalog authorizes this expansion code
    /// for the bounded Limitless card-art fallback. Optional for legacy rows.
    var limitlessArtworkAuthorized: Bool? = nil
    /// Signed per-card artwork keyed by the primary provider's local ID. It is
    /// applied only when TCGdex supplies neither a thumbnail nor a full image.
    var cardArtwork: [String: CatalogCardArtwork]? = nil
    /// Exact physical membership for catalogs with many-to-many product appearances.
    var physicalPrintingIDs: Set<String>? = nil
    /// Catalog-owned availability copy, shown before entering an unavailable
    /// acquisition flow. Absent in older cached directories.
    var collectionAvailabilityNotice: String? = nil
    var officialCollectorCount: Int? = nil

    init(
        catalogID: CatalogSetID,
        name: String,
        code: String,
        logoURL: URL?,
        symbolURL: URL?,
        cardCount: Int?,
        releaseDate: Date?,
        sortRank: Int,
        bundledArtworkSourceID: String? = nil,
        artworkFallbackURLs: [URL]? = nil,
        limitlessArtworkAuthorized: Bool? = nil,
        cardArtwork: [String: CatalogCardArtwork]? = nil,
        physicalPrintingIDs: Set<String>? = nil,
        collectionAvailabilityNotice: String? = nil,
        officialCollectorCount: Int? = nil
    ) {
        self.catalogID = catalogID
        self.name = name
        self.code = code
        self.logoURL = logoURL
        self.symbolURL = symbolURL
        self.cardCount = cardCount
        self.releaseDate = releaseDate
        self.sortRank = sortRank
        self.bundledArtworkSourceID = bundledArtworkSourceID
        self.artworkFallbackURLs = artworkFallbackURLs
        self.limitlessArtworkAuthorized = limitlessArtworkAuthorized
        self.cardArtwork = cardArtwork
        self.physicalPrintingIDs = physicalPrintingIDs
        self.collectionAvailabilityNotice = collectionAvailabilityNotice
        self.officialCollectorCount = officialCollectorCount
    }

    /// Only virtual WotC set rows carry this. The provider set ID remains the
    /// same because print run is an independent physical attribute.
    var pokemonPrintRun: PokemonPrintRun? { catalogID.pokemonPrintRun }

    var id: String { catalogID.id }
    var game: CardGame { catalogID.game }
    var providerID: String { catalogID.providerID }
    var releaseOrder: Int {
        game == .pokemon
            ? sortRank
            : releaseDate.map { Int($0.timeIntervalSince1970 / 86_400) } ?? sortRank
    }

    func withSortRank(_ rank: Int) -> CatalogSet {
        CatalogSet(catalogID: catalogID, name: name, code: code, logoURL: logoURL, symbolURL: symbolURL,
            cardCount: cardCount, releaseDate: releaseDate, sortRank: rank,
            bundledArtworkSourceID: bundledArtworkSourceID, artworkFallbackURLs: artworkFallbackURLs,
            limitlessArtworkAuthorized: limitlessArtworkAuthorized, cardArtwork: cardArtwork,
            physicalPrintingIDs: physicalPrintingIDs, collectionAvailabilityNotice: collectionAvailabilityNotice,
            officialCollectorCount: officialCollectorCount)
    }
}

struct CatalogCardSummary: Identifiable, Hashable, Sendable, Codable {
    var printingReleaseDate: Date? = nil
    var catalogGeneration: String? = nil
    var collectionAvailabilityNotice: String? = nil
    var searchFields: CatalogCardSearchFields? = nil
    let game: CardGame
    let providerID: String
    let setID: CatalogSetID
    let setName: String
    let setCode: String
    let name: String
    let collectorNumber: String
    let thumbnailURL: URL?
    let imageURL: URL?
    /// Signed-registry authorization for the bounded Limitless card-art rung.
    /// It is optional so legacy checklist summaries remain readable.
    var limitlessArtworkAuthorized: Bool? = nil
    /// Magic treatments are part of the exact printing summary, not another
    /// finish choice. Raw strings keep a newer catalog value readable on an
    /// older build as `MagicTreatment.unclassified` instead of dropping the
    /// card from Browse or ownership matching.
    var magicTreatmentIDsRaw: [String] = []
    /// Reviewed treatment qualifiers (for example a Neon Ink color) travel with
    /// the summary so the Browse grid can describe the exact catalog evidence.
    var magicTreatmentQualifiers: [String: String] = [:]
    /// Finish membership belongs to the printing. Older cached summaries may lack it.
    var magicFinishIDs: [String]? = nil
    /// Adapter-verified finishes for a single printing. The details route
    /// still resolves authority independently of Browse metadata.
    var verifiedBrowseFinishes: [PhysicalVariant]? = nil
    /// Pokémon set pages and checklist search carry a slot for each supported
    /// finish. Printing-level summaries leave this nil.
    var masterSetVariant: PhysicalVariant? = nil
    var isExpandedMasterSetVariant = false
    /// True when the catalog publishes exactly one physical slot for this
    /// numbered card. A copy whose finish was never recorded — a CSV import, or
    /// a scan the resolver could not settle — can only be that slot, so it is
    /// counted rather than shown as missing next to a card the user owns.
    var isSoleSlotForCard = false
    /// The printed rarity where the offline catalog carries it (Pokémon).
    var rarity: String? = nil
    var illustratorCredits: [String]? = nil

    var illustrators: [String] {
        illustratorCredits ?? CatalogIllustrators.bundled(for: game)?
            .credits(providerID: providerID, setID: setID.providerID) ?? []
    }
    var pokemonPrintRun: PokemonPrintRun? { setID.pokemonPrintRun }
    var displayName: String {
        guard game == .pokemon else { return name }
        if let label = PokemonReviewedArtworkCatalog.printingLabel(for: providerID, setID: setID.providerID) {
            return "\(name) · \(label)"
        }
        if let year = PokemonReviewedEnergyCatalog.printingYear(providerID: providerID) {
            return "\(name) · \(year)"
        }
        return name
    }
    var printedCollectorNumber: String? {
        if game == .pokemon, PokemonFinishMinimumCatalog.isUnnumbered(cardID: providerID) { return nil }
        return collectorNumber
    }
    var setAndCollectorLabel: String { "\(setCode) \(printedCollectorNumber ?? "Unnumbered")" }

    init(
        game: CardGame,
        providerID: String,
        setID: CatalogSetID,
        setName: String,
        setCode: String,
        name: String,
        collectorNumber: String,
        thumbnailURL: URL?,
        imageURL: URL?,
        masterSetVariant: PhysicalVariant? = nil,
        isExpandedMasterSetVariant: Bool = false,
        isSoleSlotForCard: Bool = false,
        magicTreatmentIDsRaw: [String] = [],
        magicTreatmentQualifiers: [String: String] = [:],
        magicFinishIDs: [String]? = nil,
        limitlessArtworkAuthorized: Bool? = nil,
        catalogGeneration: String? = nil,
        collectionAvailabilityNotice: String? = nil,
        searchFields: CatalogCardSearchFields? = nil,
        verifiedBrowseFinishes: [PhysicalVariant]? = nil,
        printingReleaseDate: Date? = nil,
        illustratorCredits: [String]? = nil
    ) {
        self.game = game
        self.providerID = providerID
        self.setID = setID
        self.setName = setName
        self.setCode = setCode
        self.name = name
        self.collectorNumber = collectorNumber
        self.thumbnailURL = thumbnailURL
        self.imageURL = imageURL
        self.limitlessArtworkAuthorized = limitlessArtworkAuthorized
        self.catalogGeneration = catalogGeneration
        self.collectionAvailabilityNotice = collectionAvailabilityNotice
        self.searchFields = searchFields
        self.printingReleaseDate = printingReleaseDate
        self.illustratorCredits = illustratorCredits
        let storedTreatmentIDs = MagicTreatmentKeyCodec.storedIDs(from: magicTreatmentIDsRaw)
        self.magicTreatmentIDsRaw = storedTreatmentIDs
        let treatmentIDSet = Set(MagicTreatmentKeyCodec.canonicalIDs(from: storedTreatmentIDs))
        self.magicTreatmentQualifiers = MagicTreatmentKeyCodec.storedQualifiers(
            from: magicTreatmentQualifiers
        ).filter { treatmentIDSet.contains($0.key) }
        self.magicFinishIDs = magicFinishIDs
        self.verifiedBrowseFinishes = verifiedBrowseFinishes
        self.masterSetVariant = masterSetVariant
        self.isExpandedMasterSetVariant = isExpandedMasterSetVariant
        self.isSoleSlotForCard = isSoleSlotForCard
    }

    func withArtwork(thumbnailURL: URL?, imageURL: URL?) -> CatalogCardSummary {
        CatalogCardSummary(
            game: game,
            providerID: providerID,
            setID: setID,
            setName: setName,
            setCode: setCode,
            name: name,
            collectorNumber: collectorNumber,
            thumbnailURL: thumbnailURL,
            imageURL: imageURL,
            masterSetVariant: masterSetVariant,
            isExpandedMasterSetVariant: isExpandedMasterSetVariant,
            isSoleSlotForCard: isSoleSlotForCard,
            magicTreatmentIDsRaw: magicTreatmentIDsRaw,
            magicTreatmentQualifiers: magicTreatmentQualifiers,
            magicFinishIDs: magicFinishIDs,
            limitlessArtworkAuthorized: limitlessArtworkAuthorized,
            catalogGeneration: catalogGeneration,
            collectionAvailabilityNotice: collectionAvailabilityNotice,
            searchFields: searchFields,
            verifiedBrowseFinishes: verifiedBrowseFinishes,
            printingReleaseDate: printingReleaseDate,
            illustratorCredits: illustratorCredits
        ).withRarity(rarity)
    }

    func withRarity(_ rarity: String?) -> CatalogCardSummary {
        var value = self
        value.rarity = rarity
        return value
    }

    enum CodingKeys: String, CodingKey {
        case game, providerID, setID, setName, setCode, name, collectorNumber
        case thumbnailURL, imageURL
        case catalogGeneration
        case collectionAvailabilityNotice
        case searchFields
        case limitlessArtworkAuthorized
        case magicTreatmentIDsRaw, magicTreatmentQualifiers, magicFinishIDs
        case verifiedBrowseFinishes
        case masterSetVariant, isExpandedMasterSetVariant, isSoleSlotForCard
        case rarity, illustratorCredits
        case printingReleaseDate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        catalogGeneration = try container.decodeIfPresent(String.self, forKey: .catalogGeneration)
        collectionAvailabilityNotice = try container.decodeIfPresent(String.self, forKey: .collectionAvailabilityNotice)
        searchFields = try container.decodeIfPresent(CatalogCardSearchFields.self, forKey: .searchFields)
        printingReleaseDate = try container.decodeIfPresent(Date.self, forKey: .printingReleaseDate)
        game = try container.decode(CardGame.self, forKey: .game)
        providerID = try container.decode(String.self, forKey: .providerID)
        setID = try container.decode(CatalogSetID.self, forKey: .setID)
        setName = try container.decode(String.self, forKey: .setName)
        setCode = try container.decode(String.self, forKey: .setCode)
        name = try container.decode(String.self, forKey: .name)
        collectorNumber = try container.decode(String.self, forKey: .collectorNumber)
        thumbnailURL = try container.decodeIfPresent(URL.self, forKey: .thumbnailURL)
        imageURL = try container.decodeIfPresent(URL.self, forKey: .imageURL)
        limitlessArtworkAuthorized = try container.decodeIfPresent(
            Bool.self,
            forKey: .limitlessArtworkAuthorized
        )
        let storedTreatmentIDs = MagicTreatmentKeyCodec.storedIDs(
            from: try container.decodeIfPresent([String].self, forKey: .magicTreatmentIDsRaw) ?? []
        )
        magicTreatmentIDsRaw = storedTreatmentIDs
        let treatmentIDSet = Set(MagicTreatmentKeyCodec.canonicalIDs(from: storedTreatmentIDs))
        let rawQualifiers = try container.decodeIfPresent(
            [String: String].self,
            forKey: .magicTreatmentQualifiers
        ) ?? [:]
        magicTreatmentQualifiers = MagicTreatmentKeyCodec.storedQualifiers(
            from: rawQualifiers
        ).filter { treatmentIDSet.contains($0.key) }
        magicFinishIDs = try container.decodeIfPresent([String].self, forKey: .magicFinishIDs)
        verifiedBrowseFinishes = try container.decodeIfPresent([PhysicalVariant].self, forKey: .verifiedBrowseFinishes)
        masterSetVariant = try container.decodeIfPresent(
            PhysicalVariant.self,
            forKey: .masterSetVariant
        )
        isExpandedMasterSetVariant = try container.decodeIfPresent(
            Bool.self,
            forKey: .isExpandedMasterSetVariant
        ) ?? false
        isSoleSlotForCard = try container.decodeIfPresent(
            Bool.self,
            forKey: .isSoleSlotForCard
        ) ?? false
        rarity = try container.decodeIfPresent(String.self, forKey: .rarity)
        illustratorCredits = try container.decodeIfPresent([String].self, forKey: .illustratorCredits)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(catalogGeneration, forKey: .catalogGeneration)
        try container.encodeIfPresent(collectionAvailabilityNotice, forKey: .collectionAvailabilityNotice)
        try container.encodeIfPresent(searchFields, forKey: .searchFields)
        try container.encodeIfPresent(printingReleaseDate, forKey: .printingReleaseDate)
        try container.encodeIfPresent(illustratorCredits, forKey: .illustratorCredits)
        try container.encode(game, forKey: .game)
        try container.encode(providerID, forKey: .providerID)
        try container.encode(setID, forKey: .setID)
        try container.encode(setName, forKey: .setName)
        try container.encode(setCode, forKey: .setCode)
        try container.encode(name, forKey: .name)
        try container.encode(collectorNumber, forKey: .collectorNumber)
        try container.encodeIfPresent(thumbnailURL, forKey: .thumbnailURL)
        try container.encodeIfPresent(imageURL, forKey: .imageURL)
        try container.encodeIfPresent(
            limitlessArtworkAuthorized,
            forKey: .limitlessArtworkAuthorized
        )
        // Keep Pokémon checklist resources byte-compatible and sparse. The
        // absent keys decode as the empty Magic treatment axis above.
        if !magicTreatmentIDsRaw.isEmpty {
            try container.encode(magicTreatmentIDsRaw, forKey: .magicTreatmentIDsRaw)
        }
        if !magicTreatmentQualifiers.isEmpty {
            try container.encode(magicTreatmentQualifiers, forKey: .magicTreatmentQualifiers)
        }
        try container.encodeIfPresent(magicFinishIDs, forKey: .magicFinishIDs)
        try container.encodeIfPresent(verifiedBrowseFinishes, forKey: .verifiedBrowseFinishes)
        try container.encodeIfPresent(masterSetVariant, forKey: .masterSetVariant)
        try container.encode(isExpandedMasterSetVariant, forKey: .isExpandedMasterSetVariant)
        try container.encode(isSoleSlotForCard, forKey: .isSoleSlotForCard)
        try container.encodeIfPresent(rarity, forKey: .rarity)
    }

    var id: String {
        [setID.id, providerID, masterSetVariant?.id]
            .compactMap { $0 }
            .joined(separator: ":")
    }

    var masterSetVariantLabel: String? { masterSetVariant?.label }

    /// Adapters validate against the immutable printing they published. A UI
    /// finish selection may reuse that printing only for an advertised finish.
    var baseBrowseSelection: Self {
        guard let finish = masterSetVariant,
              verifiedBrowseFinishes?.contains(where: { $0.id == finish.id }) == true else { return self }
        var printing = self
        printing.masterSetVariant = nil
        return printing
    }

    var magicTreatments: [MagicTreatment] {
        magicTreatmentIDsRaw.compactMap(MagicTreatment.init(id:))
    }

    var magicTreatmentEvidence: MagicTreatmentEvidence {
        MagicTreatmentEvidence(
            treatments: magicTreatments,
            qualifiers: magicTreatmentQualifiers
        )
    }

    var magicTreatmentDisplayLabel: String? {
        magicTreatmentEvidence.displayLabel
    }
}

/// Presentation-only kind labels used by the unified Catalog search surface.
/// Card and sealed identities remain owned by their respective providers.
enum CatalogResultKind: String, Hashable, Sendable {
    case card
    case sealed
}

/// One result in the Catalog search stream. The stable id is deliberately
/// namespaced so a card and a sealed product can never collide in a `ForEach`.
enum CatalogSearchResult: Identifiable, Hashable, Sendable {
    case card(CatalogCardSummary)
    case sealed(game: CardGame, product: SealedProductSummary)

    var kind: CatalogResultKind {
        switch self {
        case .card: return .card
        case .sealed: return .sealed
        }
    }

    var game: CardGame {
        switch self {
        case let .card(summary): return summary.game
        case let .sealed(game, _): return game
        }
    }

    var name: String {
        switch self {
        case let .card(summary): return summary.displayName
        case let .sealed(_, product): return product.name
        }
    }

    var id: String {
        switch self {
        case let .card(summary):
            return "card:" + summary.id
        case let .sealed(game, product):
            return "sealed:" + [
                game.rawValue,
                product.id,
                product.variantID ?? ""
            ].joined(separator: ":")
        }
    }
}

/// A UI grouping key for one numbered card. It intentionally excludes the
/// Pokémon master-set finish axis while retaining the provider identity and the
/// set's print-run-qualified id.
struct CatalogCardDisplayIdentity: Hashable, Sendable {
    let game: CardGame
    let setID: CatalogSetID
    let providerID: String
    let collectorNumber: String

    var id: String {
        [game.rawValue, setID.id, providerID, collectorNumber].joined(separator: "|")
    }
}

struct CatalogCardDisplayGroup: Identifiable, Hashable, Sendable {
    let identity: CatalogCardDisplayIdentity
    let summaries: [CatalogCardSummary]

    init(identity: CatalogCardDisplayIdentity, summary: CatalogCardSummary) {
        self.identity = identity
        self.summaries = [summary]
    }

    init?(identity: CatalogCardDisplayIdentity, summaries: [CatalogCardSummary]) {
        guard !summaries.isEmpty else { return nil }
        self.identity = identity
        self.summaries = summaries
    }

    var id: String { identity.id }

    var showsPokemonPrintRuns: Bool {
        identity.setID.pokemonPrintRun == nil && summaries.contains { $0.pokemonPrintRun != nil }
    }

    /// Normal is the primary card surface. A nil variant is the ordinary
    /// printing used by search and Magic, so it is also preferred when present.
    var preferredSummary: CatalogCardSummary {
        return summaries.first(where: { $0.masterSetVariant?.id == PhysicalVariant.normal.id })
            ?? summaries.first(where: { $0.masterSetVariant == nil })
            ?? summaries[0]
    }
}

enum CatalogCardDisplayGrouping {
    /// The order is a presentation contract: common master-set variants are
    /// stable even if the provider changes the order of its detailed fields.
    static let variantOrder: [String] = [
        PhysicalVariant.normal.id,
        PhysicalVariant.reverse.id,
        PhysicalVariant.pokeBall.id,
        PhysicalVariant.masterBall.id,
        PhysicalVariant.duskBall.id,
        PhysicalVariant.friendBall.id,
        PhysicalVariant.quickBall.id,
        PhysicalVariant.loveBall.id
    ]

    static func groups(
        for summaries: [CatalogCardSummary],
        preparedIdentities: [CatalogCardDisplayIdentity]? = nil,
        groupPokemonPrintRuns: Bool = false
    ) -> [CatalogCardDisplayGroup] {
        var groups: [CatalogCardDisplayGroup] = []
        var indexByIdentity: [CatalogCardDisplayIdentity: Int] = [:]

        for (offset, summary) in summaries.enumerated() {
            var identity = preparedIdentities?[offset] ?? CatalogCardDisplayIdentity(
                game: summary.game,
                setID: summary.setID,
                providerID: summary.providerID,
                collectorNumber: SetCompletionCalculator.canonicalNumber(summary.collectorNumber)
                    ?? summary.collectorNumber.lowercased()
            )
            let number = identity.collectorNumber
            // Game-wide search presents the artwork once while retaining
            // each print run's exact summary for details, ownership and prices.
            if groupPokemonPrintRuns, identity.game == .pokemon, identity.setID.pokemonPrintRun != nil {
                identity = CatalogCardDisplayIdentity(
                    game: identity.game,
                    setID: CatalogSetID(game: identity.game, providerID: identity.setID.providerID),
                    providerID: identity.providerID,
                    collectorNumber: number
                )
            }

            // An unexpected duplicate unqualified Magic row is still a
            // separate tile. Explicit finish slots share their printing tile.
            if summary.game == .magic, summary.masterSetVariant == nil {
                if indexByIdentity[identity] != nil {
                    var collisionIndex = groups.count
                    repeat {
                        identity = CatalogCardDisplayIdentity(
                            game: summary.game,
                            setID: summary.setID,
                            providerID: summary.providerID,
                            collectorNumber: "\(number)#\(collisionIndex)"
                        )
                        collisionIndex += 1
                    } while indexByIdentity[identity] != nil
                }
                indexByIdentity[identity] = groups.count
                groups.append(
                    CatalogCardDisplayGroup(identity: identity, summary: summary)
                )
                continue
            }

            if let index = indexByIdentity[identity] {
                var updated = groups[index].summaries
                guard !updated.contains(where: { $0.id == summary.id }) else { continue }
                updated.append(summary)
                if let replacement = CatalogCardDisplayGroup(
                    identity: identity,
                    summaries: updated
                ) {
                    groups[index] = replacement
                }
            } else {
                indexByIdentity[identity] = groups.count
                groups.append(
                    CatalogCardDisplayGroup(identity: identity, summary: summary)
                )
            }
        }

        return groups.compactMap { group in
            CatalogCardDisplayGroup(
                identity: group.identity,
                summaries: group.summaries.sorted(by: variantPrecedes)
            )
        }
    }

    static func variantPrecedes(
        _ lhs: CatalogCardSummary,
        _ rhs: CatalogCardSummary
    ) -> Bool {
        let leftID = lhs.masterSetVariant?.id ?? PhysicalVariant.normal.id
        let rightID = rhs.masterSetVariant?.id ?? PhysicalVariant.normal.id
        let leftRank = variantOrder.firstIndex(of: leftID)
        let rightRank = variantOrder.firstIndex(of: rightID)
        switch (leftRank, rightRank) {
        case let (left?, right?) where left != right:
            return left < right
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        default:
            let leftLabel = lhs.masterSetVariantLabel ?? "Standard"
            let rightLabel = rhs.masterSetVariantLabel ?? "Standard"
            let comparison = leftLabel.localizedCaseInsensitiveCompare(rightLabel)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            return lhs.id < rhs.id
        }
    }
}

/// Result of the root's dated-first release-rail policy.
struct CatalogReleaseRail: Equatable, Sendable {
    let title: String
    let sets: [CatalogSet]
    let showsNewBadges: Bool
}

/// The small value summary used by the root game rows. The eligible collection
/// is filtered once, then the full quantity and three-row artwork fan are both
/// derived from it so the two displays cannot drift. The fan prefers the
/// newest Pokémon sets with bundled logo artwork, then fills any remaining
/// slots from the newest catalog rows so its offline fallback stays useful.
struct CatalogGameSummary: Equatable, Sendable {
    let game: CardGame
    let setCount: Int
    let ownedCardQuantity: Int
    let recentArtworkRows: [CollectionRow]
    let recentSetArtwork: [CatalogSet]

    init(game: CardGame, sets: [CatalogSet], rows: [CollectionRow]) {
        self.game = game
        setCount = sets.count
        let releaseOrderedSets = sets.sorted {
            if $0.releaseOrder != $1.releaseOrder {
                return $0.releaseOrder > $1.releaseOrder
            }
            return $0.id < $1.id
        }
        let bundledArtworkSets = releaseOrderedSets.filter {
            $0.game == .pokemon
                && PokemonArtworkFallbacks.localAssetName(
                    forProviderID: $0.providerID,
                    sourceID: $0.bundledArtworkSourceID,
                    kind: .logo
                ) != nil
        }
        var seenArtworkSetIDs = Set<String>()
        var artworkCandidates: [CatalogSet] = []
        for set in bundledArtworkSets + releaseOrderedSets
            where seenArtworkSetIDs.insert(set.id).inserted {
            artworkCandidates.append(set)
        }
        recentSetArtwork = Array(artworkCandidates.prefix(3))
        let eligibleRows = rows
            .filter {
                $0.game == game
                    && $0.quantity > 0
                    && $0.itemKind.countsTowardSetCompletion
            }
            .sorted {
                if $0.dateAdded != $1.dateAdded { return $0.dateAdded > $1.dateAdded }
                return $0.id < $1.id
            }
        ownedCardQuantity = eligibleRows.reduce(0) { $0 + $1.quantity }
        recentArtworkRows = Array(eligibleRows.prefix(3))
    }

    var subtitle: String {
        let setsCopy = countLabel(setCount, singular: "set", plural: "sets")
        let cardsCopy = ownedCardQuantity > 0
            ? countLabel(ownedCardQuantity, singular: "card owned", plural: "cards owned")
            : "No cards owned"
        return "\(setsCopy) · \(cardsCopy)"
    }
}

/// Grammar shared by the browse tiles, directories, and game summaries.
func countLabel(_ count: Int, singular: String, plural: String) -> String {
    "\(count) \(count == 1 ? singular : plural)"
}

struct CatalogSearchLaneStatus: Equatable, Sendable {
    let isRequested: Bool
    let isLoading: Bool
    let error: String?

    init(
        isRequested: Bool = true,
        isLoading: Bool = false,
        error: String? = nil
    ) {
        self.isRequested = isRequested
        self.isLoading = isLoading
        self.error = error
    }
}

enum CatalogSearchState: Equatable, Sendable {
    case idle
    case loading
    case results(hasFailures: Bool)
    case canContinue(hasFailures: Bool)
    case failed
    case empty(needsSealedSetup: Bool)

    static func reduce(
        resultCount: Int,
        lanes: [CatalogSearchLaneStatus],
        sealedWasSkippedForMissingCredentials: Bool,
        hasContinuation: Bool = false
    ) -> CatalogSearchState {
        if resultCount > 0 {
            return .results(hasFailures: lanes.contains { $0.isRequested && $0.error != nil })
        }

        let requested = lanes.filter(\.isRequested)
        if requested.contains(where: \.isLoading) {
            return .loading
        }
        let hasFailures = requested.contains { $0.error != nil }
        if hasContinuation {
            return .canContinue(hasFailures: hasFailures)
        }
        if hasFailures {
            return .failed
        }
        return .empty(needsSealedSetup: sealedWasSkippedForMissingCredentials)
    }
}

enum CatalogSearchResultRanking {
    private struct RankedResult {
        let bucket: Int
        let name: String
        let kind: String
        let game: String
        let id: String
        let result: CatalogSearchResult
    }

    static func sorted(
        _ results: [CatalogSearchResult],
        query: String
    ) -> [CatalogSearchResult] {
        let normalizedQuery = CardNameSearch.normalize(query)
        let ranked = results.map { result in
            RankedResult(
                bucket: relevance(
                    normalizedName: CardNameSearch.normalize(result.name),
                    normalizedQuery: normalizedQuery
                ),
                name: result.name,
                kind: result.kind.rawValue,
                game: result.game.rawValue,
                id: result.id,
                result: result
            )
        }
        return ranked.sorted { lhs, rhs in
            if lhs.bucket != rhs.bucket { return lhs.bucket < rhs.bucket }

            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            if lhs.kind != rhs.kind {
                return lhs.kind < rhs.kind
            }
            if lhs.game != rhs.game {
                return lhs.game < rhs.game
            }
            return lhs.id < rhs.id
        }.map(\.result)
    }

    static func relevance(of name: String, query: String) -> Int {
        let normalizedName = CardNameSearch.normalize(name)
        let normalizedQuery = CardNameSearch.normalize(query)
        return relevance(normalizedName: normalizedName, normalizedQuery: normalizedQuery)
    }

    private static func relevance(normalizedName: String, normalizedQuery: String) -> Int {
        guard !normalizedQuery.isEmpty else { return 4 }
        if normalizedName == normalizedQuery { return 0 }
        if normalizedName.hasPrefix(normalizedQuery) { return 1 }
        if normalizedName.split(separator: " ").contains(where: {
            $0.hasPrefix(normalizedQuery)
        }) {
            return 2
        }
        if normalizedName.contains(normalizedQuery) { return 3 }
        return 4
    }
}

struct CatalogCardDetails: Sendable {
    let card: IdentifiedCard
    let set: CatalogSet
    let retrievedAt: Date
    /// Per-printing authority can be narrower than a game's write capability.
    let collectionWriteUnavailableReason: String?
    let catalogNotice: String?

    init(card: IdentifiedCard, set: CatalogSet, retrievedAt: Date = .now,
         collectionWriteUnavailableReason: String? = nil, catalogNotice: String? = nil) {
        self.card = card
        self.set = set
        self.retrievedAt = retrievedAt
        self.collectionWriteUnavailableReason = collectionWriteUnavailableReason
        self.catalogNotice = catalogNotice
    }
}

struct CatalogPage<Element: Sendable>: Sendable {
    let items: [Element]
    let nextCursor: String?
}

extension CatalogCardSearchQuery {
    static func isEligible(_ normalized: String, for game: CardGame) -> Bool {
        normalized.count >= 2 || (game == .pokemon && !normalized.isEmpty)
    }
}

/// Prices returned by a set-wide price query. The raw key map stays Codable
/// so it can be kept in the local Browse cache without making provider data
/// part of the collection model.
///
/// The two providers do not share set ids or padding rules. Persisting a raw
/// secondary-provider id here therefore makes a successful bulk response look
/// like a complete pricing miss when Browse asks with a TCGdex id. Every key
/// is normalized to `<tcgdex-set-id>|<local-number>` at the boundary instead.
struct PokemonBulkPriceMap: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 2

    let schemaVersion: Int
    let valuesByCardID: [String: [String: Double]]
    let providerUpdatedAtByCardID: [String: Date]

    init(
        valuesByCardID: [String: [String: Double]],
        tcgdexSetID: String? = nil,
        providerUpdatedAtByCardID: [String: Date] = [:],
        schemaVersion: Int = Self.currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.valuesByCardID = Dictionary(
            valuesByCardID.map { key, values in
                (
                    Self.canonicalKey(for: key, tcgdexSetID: tcgdexSetID)
                        ?? key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                    Dictionary(
                        values.map { ($0.key.lowercased(), $0.value) },
                        uniquingKeysWith: { _, newest in newest }
                    )
                )
            },
            uniquingKeysWith: { _, newest in newest }
        )
        self.providerUpdatedAtByCardID = Dictionary(
            providerUpdatedAtByCardID.compactMap { key, date in
                guard let canonical = Self.canonicalKey(
                    for: key,
                    tcgdexSetID: tcgdexSetID
                ) else { return nil }
                return (canonical, date)
            },
            uniquingKeysWith: { _, newest in newest }
        )
    }

    init(
        valuesByCanonicalKey: [String: [String: Double]],
        providerUpdatedAtByCanonicalKey: [String: Date] = [:]
    ) {
        self.init(
            valuesByCardID: valuesByCanonicalKey,
            providerUpdatedAtByCardID: providerUpdatedAtByCanonicalKey
        )
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let raw = try? container.decode([String: [String: Double]].self) {
            self.init(valuesByCardID: raw, schemaVersion: 0)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            valuesByCardID: try container.decode(
                [String: [String: Double]].self,
                forKey: .valuesByCardID
            ),
            providerUpdatedAtByCardID: try container.decodeIfPresent(
                [String: Date].self,
                forKey: .providerUpdatedAtByCardID
            ) ?? [:],
            schemaVersion: try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(valuesByCardID, forKey: .valuesByCardID)
        try container.encode(providerUpdatedAtByCardID, forKey: .providerUpdatedAtByCardID)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, valuesByCardID, providerUpdatedAtByCardID
    }

    static func canonicalKey(tcgdexSetID: String, cardNumber: String) -> String {
        let setID = tcgdexSetID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let number = CatalogIdentityNormalization.localNumber(cardNumber).lowercased()
        return "\(setID)|\(number)"
    }

    private static func canonicalKey(
        for rawKey: String,
        tcgdexSetID: String?
    ) -> String? {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }

        if let separator = key.firstIndex(of: "|") {
            let setID = String(key[..<separator])
            let number = String(key[key.index(after: separator)...])
            guard !setID.isEmpty, !number.isEmpty else { return nil }
            return canonicalKey(tcgdexSetID: setID, cardNumber: number)
        }

        guard let separator = key.lastIndex(of: "-") else { return nil }
        let inferredSetID = tcgdexSetID ?? String(key[..<separator])
        let number = String(key[key.index(after: separator)...])
        guard !inferredSetID.isEmpty, !number.isEmpty else { return nil }
        return canonicalKey(tcgdexSetID: inferredSetID, cardNumber: number)
    }

    private func canonicalKey(for providerID: String) -> String? {
        Self.canonicalKey(for: providerID, tcgdexSetID: nil)
    }

    /// Distinguishes a card returned by the bulk endpoint from a card the
    /// endpoint did not return at all. An empty value map is still meaningful:
    /// it is a resolved USD-coverage gap and should not trigger a per-card
    /// request on every cold launch.
    func containsCard(_ providerID: String) -> Bool {
        guard let key = canonicalKey(for: providerID) else { return false }
        return valuesByCardID[key] != nil
    }

    var isStage4Compatible: Bool {
        schemaVersion == Self.currentSchemaVersion
    }

    func providerUpdatedAt(for providerID: String) -> Date? {
        guard let key = canonicalKey(for: providerID) else { return nil }
        return providerUpdatedAtByCardID[key]
    }

    func values(for providerID: String) -> [String: Double]? {
        guard let key = canonicalKey(for: providerID) else { return nil }
        return valuesByCardID[key]
    }

    /// Whether the bulk response knows how to answer this slot without
    /// borrowing another finish. Unknown parallel/stamped variants still go
    /// through the exact-card fallback because the bulk provider has no stable
    /// mapping for them.
    func covers(providerID: String, variant: PhysicalVariant?) -> Bool {
        guard containsCard(providerID) else { return false }
        guard let variant else { return true }
        return Self.listingKey(for: variant) != nil
    }

    /// Returns the price for the exact slot, or the highest published finish
    /// for an unqualified card summary. Parallel/stamped finishes have no
    /// matching vendor key and therefore never borrow a base finish's number.
    func price(for providerID: String, variant: PhysicalVariant?) -> Double? {
        guard let key = canonicalKey(for: providerID),
              let values = valuesByCardID[key] else { return nil }
        guard let variant else {
            // An unqualified Browse/search summary represents the ordinary
            // printing. A 1st-edition vendor key belongs to a separate virtual
            // print run and must not become its price by winning this max.
            return values.compactMap { key, value in
                switch key {
                case "normal", "holofoil", "reverseholofoil": return value
                default: return nil
                }
            }.max()
        }
        guard let listing = Self.listingKey(for: variant) else { return nil }
        return values[listing.lowercased()]
    }

    static func listingKey(for variant: PhysicalVariant) -> String? {
        switch variant.id {
        case PhysicalVariant.normal.id: return "normal"
        case PhysicalVariant.holo.id: return "holofoil"
        case PhysicalVariant.reverse.id: return "reverseHolofoil"
        case PhysicalVariant.firstEdition.id: return "1stEditionHolofoil"
        default: return nil
        }
    }
}

/// A cached result for the conservative TCGdex → secondary-provider set join. A
/// stored `nil` is intentional: ambiguous and unresolved sets must decline the
/// bulk path rather than invent a provider id.
struct PokemonBulkSetMatch: Codable, Equatable, Sendable {
    let secondarySetID: String?
}

/// A price result is cached separately from the summary page because a page
/// intentionally stores only presentation data. `nil` is retained explicitly
/// so a card whose exact Scryfall printing has no USD price is not retried on
/// every cold launch.
struct CatalogCachedPrice: Codable, Equatable, Sendable {
    static let currentHistoryMetadataVersion = 1

    let value: Double?
    let confirmsNoUSDQuote: Bool
    /// Scryfall bulk-dataset day associated with the pricing response. Older
    /// caches decode with nil and are refreshed before Stage 4A history use.
    let providerUpdatedAt: Date?
    /// Distinguishes a migrated cache whose provider stamp was unavailable from
    /// a pre-Stage-4A cache that has never attempted the metadata lookup.
    let historyMetadataVersion: Int

    init(
        value: Double?,
        confirmsNoUSDQuote: Bool = false,
        providerUpdatedAt: Date? = nil,
        historyMetadataVersion: Int = Self.currentHistoryMetadataVersion
    ) {
        self.value = value
        self.confirmsNoUSDQuote = confirmsNoUSDQuote
        self.providerUpdatedAt = providerUpdatedAt
        self.historyMetadataVersion = historyMetadataVersion
    }

    enum CodingKeys: String, CodingKey {
        case value, confirmsNoUSDQuote, providerUpdatedAt, historyMetadataVersion
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decodeIfPresent(Double.self, forKey: .value)
        confirmsNoUSDQuote = try container.decodeIfPresent(Bool.self, forKey: .confirmsNoUSDQuote) ?? false
        providerUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .providerUpdatedAt)
        historyMetadataVersion = try container.decodeIfPresent(
            Int.self,
            forKey: .historyMetadataVersion
        ) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(value, forKey: .value)
        try container.encode(confirmsNoUSDQuote, forKey: .confirmsNoUSDQuote)
        try container.encodeIfPresent(providerUpdatedAt, forKey: .providerUpdatedAt)
        try container.encode(historyMetadataVersion, forKey: .historyMetadataVersion)
    }
}

struct SortPriceHint: Codable, Equatable, Sendable {
    let price: Double
    let checkedAt: Date
    var source: PriceSource? = nil

    func isFresh(now: Date = .now) -> Bool {
        let age = now.timeIntervalSince(checkedAt)
        return age >= 0 && age <= PriceDisplay.staleAfter(for: source)
    }
}

/// A price stream reports coverage separately from the price dictionary. A
/// resolved card with no USD quote is a quiet coverage gap; an unresolved card
/// is an actionable request failure that can be retried.
struct CatalogPriceUpdate: Sendable, Equatable {
    let prices: [String: Double]
    let resolvedIDs: Set<String>
    let unresolvedIDs: Set<String>
    var missingMappingIDs: Set<String> = []
    var printingNeedsReviewIDs: Set<String> = []
    var quoteDates: [String: Date] = [:]
    var quoteSources: [String: PriceSource] = [:]
}

extension CatalogPage: Codable where Element: Codable {}

struct SetCompletion: Equatable, Sendable {
    let owned: Int
    let total: Int?
    var unit: String = "cards"

    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(Double(owned) / Double(total), 1)
    }

    var label: String {
        total.map { "\(owned)/\($0) \(unit)" } ?? "\(owned)/— \(unit)"
    }
}

/// Completion values prepared from the same checklist manifest used by the
/// set screen. The tier is part of the value so an old asynchronous rebuild
/// cannot be displayed for a newly selected master-set definition.
struct CatalogSetCompletionIndex: Equatable, Sendable {
    private let tier: PokemonMasterSetTier
    private let completions: [String: SetCompletion]

    init(
        completions: [String: SetCompletion],
        tier: PokemonMasterSetTier = .standard
    ) {
        self.tier = tier
        self.completions = completions
    }

    func completion(
        for set: CatalogSet,
        tier: PokemonMasterSetTier
    ) -> SetCompletion? {
        guard self.tier == tier else { return nil }
        return completions[set.id]
    }

    func merging(_ other: CatalogSetCompletionIndex) -> CatalogSetCompletionIndex {
        precondition(tier == other.tier)
        return .init(completions: completions.merging(other.completions) { _, new in new }, tier: tier)
    }
}

enum CatalogSetCompletionPresentation {
    static func progress(
        for set: CatalogSet,
        slots: [CatalogCardSummary],
        isFullyLoaded: Bool,
        ownership: CatalogOwnershipIndex,
        completions: CatalogSetCompletionIndex?,
        tier: PokemonMasterSetTier
    ) -> SetCompletion {
        if set.game == .pokemon, isFullyLoaded { return ownership.progress(for: slots) }
        return completions?.completion(for: set, tier: tier)
            ?? (set.game == .pokemon ? ownership.progress(for: slots) : ownership.directoryProgress(for: set))
    }
}

/// Only these inputs invalidate set-screen progress. Search, ordering and
/// incoming prices must not recount the owner's whole loaded checklist.
struct CatalogSetCompletionInputs: Equatable {
    let set: CatalogSet
    let slots: [CatalogCardSummary]
    let isFullyLoaded: Bool
    let ownershipRevision: UInt
    let completions: CatalogSetCompletionIndex?
    let tier: PokemonMasterSetTier

    func progress(ownership: CatalogOwnershipIndex) -> SetCompletion {
        CatalogSetCompletionPresentation.progress(
            for: set, slots: slots, isFullyLoaded: isFullyLoaded,
            ownership: ownership, completions: completions, tier: tier
        )
    }
}

/// Sorting options for the catalog's set directory. These are deliberately
/// separate from `CatalogSetSort`, which sorts cards inside one set.
enum CatalogSetListSort: String, CaseIterable, Identifiable, Sendable {
    case newestFirst
    case oldestFirst
    case nameAToZ
    case mostComplete

    var id: String { rawValue }

    var label: String {
        switch self {
        case .newestFirst: return "Newest first"
        case .oldestFirst: return "Oldest first"
        case .nameAToZ: return "Name A–Z"
        case .mostComplete: return "Most complete"
        }
    }
}

/// The set directory exposes only ownership state that the catalog can answer
/// locally. Era and series filters are intentionally deferred until both
/// providers publish a decoded, cached field for them.
enum CatalogSetListFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case started

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All sets"
        case .started: return "Started"
        }
    }
}

/// Shared normalization for printed collector numbers. Ownership and progress
/// matching live in CatalogOwnershipIndex.
enum SetCompletionCalculator {
    static func canonicalNumber(_ value: String) -> String? {
        let printed = value.split(separator: "/", maxSplits: 1).first.map(String.init) ?? value
        let trimmed = printed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // A suffixed collector number is still one numeric identity. Strip
        // padding from its numeric stem without turning `0523a` into a
        // different string from the catalog's `523a`.
        let numberEnd = trimmed.firstIndex(where: { !$0.isNumber }) ?? trimmed.endIndex
        if numberEnd > trimmed.startIndex,
           numberEnd < trimmed.endIndex {
            let numericPart = String(trimmed[..<numberEnd])
            let suffix = trimmed[numberEnd...]
            if suffix.allSatisfy({ $0.isLetter }),
               let number = Int(numericPart) {
                return "\(number)\(suffix.lowercased())"
            }
        }

        return Int(trimmed).map(String.init) ?? trimmed.lowercased()
    }
}

/// Ownership snapshots bucket collection rows by collector number and provider
/// ID, narrowing each catalog-slot answer to a handful of candidates.
struct CatalogOwnershipCardSnapshot: Equatable, Sendable, Identifiable {
    let collectionKey: String
    let game: CardGame
    let providerID: String
    let catalogProviderID: String?
    let setCode: String
    let setName: String
    let cardNumber: String
    let quantity: Int
    let itemKind: CollectionItemKind
    let variantID: String?
    let variantLabel: String?
    let gradedLabel: String?
    let variantResolution: VariantResolution?
    let pokemonPrintRunRaw: String?
    let magicTreatmentIDsRaw: [String]

    let selectedPriceKey: String
    let storedPriceKey: String
    let magicTreatmentQualifiers: [String: String]
    let selectedPrice: PriceDisplay

    var id: String { collectionKey }
    let sealedProductID: String?
    let sealedVariantID: String?

    init(_ card: CollectedCard) {
        self.init(card, selectedPriceKey: card.priceKey, selectedPrice: .unknown)
    }

    init(_ card: CollectedCard, selectedPriceKey: String, selectedPrice: PriceDisplay) {
        collectionKey = card.collectionKey
        game = card.cardGame
        providerID = card.providerID
        catalogProviderID = card.catalogProviderID
        setCode = card.setCode
        setName = card.setName
        cardNumber = card.cardNumber
        quantity = card.quantity
        itemKind = card.itemKind
        variantID = card.variantID
        variantLabel = card.variantLabel
        gradedLabel = card.itemKind == .gradedCard ? card.itemKindLabel : nil
        variantResolution = card.variantResolution
        pokemonPrintRunRaw = card.pokemonPrintRun?.rawValue
        magicTreatmentIDsRaw = card.magicTreatmentIDsRaw
        self.selectedPriceKey = selectedPriceKey
        storedPriceKey = card.priceKey
        magicTreatmentQualifiers = card.magicTreatmentQualifiers
        self.selectedPrice = selectedPrice
        sealedProductID = card.justTCGCardID
        sealedVariantID = card.justTCGVariantID
    }

    var pokemonPrintRun: PokemonPrintRun? {
        pokemonPrintRunRaw.flatMap(PokemonPrintRun.init(rawValue:))
    }

    var variant: PhysicalVariant? {
        guard let variantID else { return nil }
        return PhysicalVariant(id: variantID, label: variantLabel ?? variantID.capitalized)
    }

    var catalogFinishID: String? { Self.catalogFinishID(variantID, game: game) }

    /// Old Magic rows used the Pokémon-style spelling for nonfoil. Keep
    /// their stored ownership and price keys intact.
    static func catalogFinishID(_ id: String?, game: CardGame) -> String? {
        game == .magic && id == PhysicalVariant.normal.id ? PhysicalVariant.nonfoil.id : id
    }

    var ownedDisplayLabel: String {
        let treatments = MagicTreatmentEvidence(
            treatments: magicTreatmentIDsRaw.compactMap(MagicTreatment.init(id:)),
            qualifiers: magicTreatmentQualifiers
        )
        return [gradedLabel ?? variant?.label ?? "Unknown finish", treatments.displayLabel]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// Ownership answers are value data. The index can be built on a model actor
/// and passed to every browse route without retaining SwiftData model objects.
struct CatalogOwnershipIndex: Equatable, Sendable {
    private struct DirectoryKey: Hashable, Sendable {
        let game: CardGame
        let value: String
        let printRun: PokemonPrintRun?
        var setName: String? = nil
    }
    private var byNumber: [String: [CatalogOwnershipCardSnapshot]] = [:]
    private var byProviderID: [String: [CatalogOwnershipCardSnapshot]] = [:]
    private var bySealedProduct: [String: Int] = [:]
    private var ownedSetCodes: Set<String> = []
    private var ownedProviderIDs: Set<String> = []
    private var completionRows: [CatalogOwnershipCardSnapshot] = []
    private var directoryNumbersByCode: [DirectoryKey: Set<String>] = [:]
    private var directoryNumbersByProviderPrefix: [DirectoryKey: Set<String>] = [:]

    init(_ cards: [CollectedCard]) {
        self.init(rows: cards.map(CatalogOwnershipCardSnapshot.init))
    }

    init(rows: [CatalogOwnershipCardSnapshot]) {
        var seenCompletionRowKeys: Set<String> = []
        for card in rows where card.quantity > 0 {
            if card.itemKind == .sealedProduct,
               let productID = card.sealedProductID {
                bySealedProduct[Self.sealedKey(productID, card.sealedVariantID), default: 0] += card.quantity
                continue
            }
            guard card.itemKind.countsTowardSetCompletion else { continue }
            ownedSetCodes.insert(Self.normalizedKey(card.setCode))
            ownedProviderIDs.insert(Self.normalizedKey(card.providerID))
            if let catalogID = card.catalogProviderID {
                ownedProviderIDs.insert(Self.normalizedKey(catalogID))
            }
            if seenCompletionRowKeys.insert(card.collectionKey).inserted {
                completionRows.append(card)
            }
            if let number = SetCompletionCalculator.canonicalNumber(card.cardNumber) {
                byNumber[number, default: []].append(card)
                if !PokemonStampedReleaseCatalog.isStamped(variantID: card.variantID) {
                    let runs: [PokemonPrintRun?] = card.game == .pokemon
                        ? [nil, .firstEdition, .shadowless, .unlimited] : [nil]
                    for run in runs where Self.pokemonPrintRunMatches(card, required: run) {
                        let codeKey = DirectoryKey(game: card.game,
                            value: Self.normalized(card.setCode), printRun: run,
                            setName: card.game == .pokemon ? Self.pokemonSetName(card.setName, run: run) : nil)
                        // A display code can be shared by a parent and subset.
                        // Only unidentified legacy rows need the code/name fallback.
                        if card.game != .pokemon || Self.knownPokemonSetID(card) == nil {
                            directoryNumbersByCode[codeKey, default: []].insert(number)
                        }
                        if card.game == .pokemon {
                            let provider = (card.catalogProviderID ?? card.providerID).lowercased()
                            // The final separator bounds the local card ID;
                            // 30th-c-001 belongs to 30th-c, never to 30th.
                            if let end = provider.lastIndex(of: "-") {
                                let key = DirectoryKey(game: card.game,
                                    value: String(provider[..<end]), printRun: run)
                                directoryNumbersByProviderPrefix[key, default: []].insert(number)
                            }
                        }
                    }
                }
            }
            var providerIDs = [card.providerID.lowercased()]
            if let catalogID = card.catalogProviderID?.lowercased(),
               !providerIDs.contains(catalogID) {
                providerIDs.append(catalogID)
            }
            for id in providerIDs { byProviderID[id, default: []].append(card) }
        }
    }

    func owns(_ summary: CatalogCardSummary) -> Bool {
        guard SetCompletionCalculator.canonicalNumber(summary.collectorNumber) != nil else { return false }
        return candidates(for: summary).contains { Self.matches($0, summary: summary) }
    }

    func hasSameCardOwnership(as other: CatalogOwnershipIndex) -> Bool {
        guard completionRows.count == other.completionRows.count else { return false }
        return zip(completionRows, other.completionRows).allSatisfy { left, right in
            left.collectionKey == right.collectionKey && left.game == right.game
                && left.providerID == right.providerID && left.catalogProviderID == right.catalogProviderID
                && left.setCode == right.setCode && left.setName == right.setName && left.cardNumber == right.cardNumber
                && left.itemKind == right.itemKind && left.variantID == right.variantID
                && left.pokemonPrintRunRaw == right.pokemonPrintRunRaw && left.magicTreatmentIDsRaw == right.magicTreatmentIDsRaw
        }
    }

    func quantity(of summary: CatalogCardSummary) -> Int {
        candidates(for: summary)
            .filter { Self.matches($0, summary: summary) }
            .reduce(0) { $0 + $1.quantity }
    }

    func progress(for set: CatalogSet) -> SetCompletion {
        directoryProgress(for: set)
    }

    /// Collector-number fallback prepared with the ownership snapshot. Views,
    /// Started and Most Complete never walk the collection while an exact
    /// checklist index is loading. This is deliberately not variation progress.
    func directoryProgress(for set: CatalogSet) -> SetCompletion {
        if let ids = set.physicalPrintingIDs {
            guard !ids.isEmpty else { return .init(owned: 0, total: nil, unit: "reviewed printings") }
            let owned = ids.filter { id in
                (byProviderID[id.lowercased()] ?? []).contains {
                    $0.game == set.game && $0.quantity > 0 && $0.itemKind.countsTowardSetCompletion
                }
            }
            let unit = set.collectionAvailabilityNotice == nil ? "printings" : "reviewed printings"
            return .init(owned: owned.count, total: ids.count, unit: unit)
        }
        let codeKey = DirectoryKey(game: set.game, value: Self.normalized(set.code),
            printRun: set.game == .pokemon ? set.pokemonPrintRun : nil,
            setName: set.game == .pokemon ? Self.pokemonSetName(set.name, run: set.pokemonPrintRun) : nil)
        var ownedNumbers = directoryNumbersByCode[codeKey] ?? []
        if set.game == .pokemon {
            let providerKey = DirectoryKey(game: set.game, value: set.providerID.lowercased(), printRun: set.pokemonPrintRun)
            ownedNumbers.formUnion(directoryNumbersByProviderPrefix[providerKey] ?? [])
        }
        return SetCompletion(owned: ownedNumbers.count, total: set.cardCount, unit: "cards")
    }

    func progress(for slots: [CatalogCardSummary]) -> SetCompletion {
        SetCompletion(
            owned: slots.reduce(0) { $0 + (owns($1) ? 1 : 0) },
            total: slots.count,
            unit: "variations"
        )
    }

    /// Keys used to decide whether loading an on-disk Pokémon checklist can
    /// pay off. This deliberately exposes only normalized value data; the
    /// ownership buckets remain private to this index.
    func ownedSetKeys() -> (codes: Set<String>, providerIDs: Set<String>) {
        (ownedSetCodes, ownedProviderIDs)
    }

    /// Counts the positive collection rows belonging to each candidate set in
    /// one pass. The completion builder calls this before applying its forty
    /// set bound, so repeating a whole-collection scan once per candidate would
    /// defeat the bound on the directory's first-frame path.
    func ownedRowCounts(for sets: [CatalogSet]) -> [String: Int] {
        guard !sets.isEmpty, !completionRows.isEmpty else { return [:] }

        var setsByCode: [String: [CatalogSet]] = [:]
        var pokemonSetsByProviderPrefix: [String: [CatalogSet]] = [:]
        for set in sets {
            setsByCode[Self.normalizedKey(set.code), default: []].append(set)
            if set.game == .pokemon {
                pokemonSetsByProviderPrefix[Self.normalizedKey(set.providerID), default: []]
                    .append(set)
            }
        }

        var counts: [String: Int] = [:]
        for row in completionRows {
            guard row.quantity > 0,
                  !PokemonStampedReleaseCatalog.isStamped(variantID: row.variantID) else {
                continue
            }

            var matchingSetIDs: Set<String> = []
            for set in setsByCode[Self.normalizedKey(row.setCode)] ?? [] {
                guard row.game == set.game,
                      Self.pokemonPrintRunMatches(row, required: set.pokemonPrintRun),
                      row.game != .pokemon || (Self.knownPokemonSetID(row) == nil
                        && Self.pokemonSetName(row.setName, run: set.pokemonPrintRun)
                            == Self.pokemonSetName(set.name, run: set.pokemonPrintRun)) else {
                    continue
                }
                matchingSetIDs.insert(set.id)
            }

            if row.game == .pokemon {
                for providerID in [row.catalogProviderID ?? row.providerID] {
                    for prefix in Self.providerSetPrefixes(Self.normalizedKey(providerID)) {
                        for set in pokemonSetsByProviderPrefix[prefix] ?? [] {
                            guard Self.pokemonPrintRunMatches(row, required: set.pokemonPrintRun) else {
                                continue
                            }
                            matchingSetIDs.insert(set.id)
                        }
                    }
                }
            }

            for setID in matchingSetIDs {
                counts[setID, default: 0] += 1
            }
        }
        return counts
    }

    func sealedQuantity(productID: String, variantID: String?) -> Int {
        bySealedProduct[Self.sealedKey(productID, variantID)] ?? 0
    }

    func matchingRows(for summary: CatalogCardSummary) -> [CatalogOwnershipCardSnapshot] {
        candidates(for: summary).filter { Self.matches($0, summary: summary) }
    }

    /// Raw rows that can hold the scanned printing's price. Another Pokémon
    /// print run shares the provider ID but is a different instrument.
    func priceRows(game: CardGame, providerID: String, pokemonPrintRun: PokemonPrintRun?) -> [CatalogOwnershipCardSnapshot] {
        (byProviderID[providerID.lowercased()] ?? []).filter {
            $0.game == game && $0.itemKind == .rawCard && !UnverifiedReportKey.hasReport($0.collectionKey)
                && Self.pokemonPrintRunMatches($0, required: pokemonPrintRun)
        }
    }

    /// Detail needs physical identity. Set completion intentionally accepts
    /// some aliases and excludes stamped variants.
    func exactPrintingRows(for summary: CatalogCardSummary) -> [CatalogOwnershipCardSnapshot] {
        (byProviderID[summary.providerID.lowercased()] ?? []).filter {
            $0.game == summary.game
                && !UnverifiedReportKey.isUnverified($0.collectionKey)
                && ($0.catalogProviderID ?? $0.providerID).caseInsensitiveCompare(summary.providerID) == .orderedSame
                && Self.pokemonPrintRunMatches($0, required: summary.pokemonPrintRun)
        }
    }

    /// A match needs either the provider ID or the collector number, so nothing
    /// outside those two buckets can qualify.
    private func candidates(for summary: CatalogCardSummary) -> [CatalogOwnershipCardSnapshot] {
        var results = byProviderID[summary.providerID.lowercased()] ?? []
        if summary.catalogGeneration != nil { return results }
        guard let number = SetCompletionCalculator.canonicalNumber(summary.collectorNumber) else {
            return results
        }
        let seen = Set(results.map(\.collectionKey))
        results.append(contentsOf: (byNumber[number] ?? []).filter { !seen.contains($0.collectionKey) })
        return results
    }

    private static func matches(
        _ card: CatalogOwnershipCardSnapshot,
        summary: CatalogCardSummary
    ) -> Bool {
        guard card.itemKind.countsTowardSetCompletion,
              !PokemonStampedReleaseCatalog.isStamped(variantID: card.variantID),
              card.game == summary.game,
              card.quantity > 0,
              pokemonPrintRunMatches(card, required: summary.pokemonPrintRun) else { return false }
        let targetNumber = SetCompletionCalculator.canonicalNumber(summary.collectorNumber)
        if card.game == .pokemon, let setID = knownPokemonSetID(card),
           setID != summary.setID.providerID.lowercased() { return false }
        let exactIdentityMatches = card.providerID.caseInsensitiveCompare(summary.providerID) == .orderedSame
            || card.catalogProviderID?.caseInsensitiveCompare(summary.providerID) == .orderedSame
        let hasExactMagicIdentity = card.game == .magic
            && (UUID(uuidString: card.providerID) != nil || card.catalogProviderID.flatMap(UUID.init(uuidString:)) != nil)
        let identityMatches = exactIdentityMatches
            || (summary.catalogGeneration == nil && !hasExactMagicIdentity
                && SetCompletionCalculator.canonicalNumber(card.cardNumber) == targetNumber
                && (card.game == .pokemon
                    ? normalized(card.setCode) == normalized(summary.setCode)
                        && pokemonSetName(card.setName, run: summary.pokemonPrintRun)
                            == pokemonSetName(summary.setName, run: summary.pokemonPrintRun)
                    : normalized(card.setCode) == normalized(summary.setCode)
                        || normalized(card.setName) == normalized(summary.setName)))
        guard identityMatches else { return false }
        if let finishes = summary.verifiedBrowseFinishes, let requested = summary.masterSetVariant {
            return finishes.contains(where: { $0.id == requested.id }) && card.variantID == requested.id
        }
        if let finishes = summary.magicFinishIDs, let finishID = card.catalogFinishID {
            guard finishes.contains(where: { $0.caseInsensitiveCompare(finishID) == .orderedSame }),
                  summary.masterSetVariant.map({ $0.id.caseInsensitiveCompare(finishID) == .orderedSame }) ?? true else {
                return false
            }
            let treatments = summary.magicTreatmentEvidence.applicableTreatments(for: PhysicalVariant.resolving(finishID))
            let required = Set(treatments.map(\.id))
            return summary.magicTreatmentIDsRaw.isEmpty || treatmentIDs(for: card) == required
        }
        let required = Set(MagicTreatmentKeyCodec.canonicalIDs(from: summary.magicTreatmentIDsRaw))
        guard treatmentIDs(for: card) == required || required.isEmpty else { return false }
        guard let variant = summary.masterSetVariant else { return true }
        if card.variantID == nil && summary.isSoleSlotForCard { return true }
        if card.variantID == PhysicalVariant.reverse.id,
           PokemonMasterSetDefinition.isPackReversePattern(variant, setProviderID: summary.setID.providerID) { return true }
        if variant == .holo,
           PokemonMasterSetDefinition.rarityFinishAliasesHolo(card.variantID, cardID: summary.providerID) {
            return true
        }
        if ["sv03.5-004", "sv03.5-005"].contains(summary.providerID),
           variant.id == "cosmos", card.variantID == PhysicalVariant.holo.id { return true }
        return masterVariantID(card.variantID) == masterVariantID(variant.id)
    }

    private static func treatmentIDs(for card: CatalogOwnershipCardSnapshot) -> Set<String> {
        Set(MagicTreatmentKeyCodec.canonicalIDs(from: card.magicTreatmentIDsRaw))
    }

    private static func sealedKey(_ productID: String, _ variantID: String?) -> String {
        productID + "|" + (variantID ?? "")
    }

    private static func pokemonPrintRunMatches(
        _ card: CatalogOwnershipCardSnapshot,
        required: PokemonPrintRun?
    ) -> Bool {
        guard card.game == .pokemon else { return true }
        switch required {
        case .firstEdition: return card.pokemonPrintRun == .firstEdition
        case .shadowless: return card.pokemonPrintRun == .shadowless
        case .unlimited: return card.pokemonPrintRun == .unlimited || card.pokemonPrintRun == nil
        case nil: return card.pokemonPrintRun == nil
        }
    }

    private static func masterVariantID(_ variantID: String?) -> String {
        switch variantID {
        case PhysicalVariant.reverse.id: return PhysicalVariant.reverse.id
        case PhysicalVariant.pokeBall.id: return PhysicalVariant.pokeBall.id
        case PhysicalVariant.masterBall.id: return PhysicalVariant.masterBall.id
        case PhysicalVariant.duskBall.id: return PhysicalVariant.duskBall.id
        case PhysicalVariant.friendBall.id: return PhysicalVariant.friendBall.id
        case PhysicalVariant.quickBall.id: return PhysicalVariant.quickBall.id
        case PhysicalVariant.loveBall.id: return PhysicalVariant.loveBall.id
        case PhysicalVariant.normal.id, PhysicalVariant.firstEdition.id, nil:
            return PhysicalVariant.normal.id
        case let value?: return value
        }
    }

    private static func normalized(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
    }

    private static func normalizedKey(_ value: String) -> String {
        normalized(value)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func providerSetPrefixes(_ providerID: String) -> [String] {
        guard let end = providerID.lastIndex(of: "-") else { return [] }
        return [String(providerID[..<end])]
    }

    private static func pokemonSetName(_ name: String, run: PokemonPrintRun?) -> String {
        let value = normalized(name)
        guard let run else { return value }
        let suffix = normalized(" — " + run.label)
        return value.hasSuffix(suffix) ? String(value.dropLast(suffix.count)) : value
    }

    /// Prefer a reconciled catalog identity. Legacy/import IDs remain eligible
    /// for a code AND name match when their provider set is not recognized.
    private static func knownPokemonSetID(_ card: CatalogOwnershipCardSnapshot) -> String? {
        let providerID = (card.catalogProviderID ?? card.providerID).lowercased()
        guard let setID = providerSetPrefixes(providerID).first else { return nil }
        if card.catalogProviderID != nil
            || PokemonCatalogRegistry.bundledSeed.descriptor(forProviderSetID: setID) != nil {
            return setID
        }
        return nil
    }
}

enum CatalogSetSort: String, CaseIterable, Identifiable, Sendable {
    case priceHighToLow
    case priceLowToHigh
    case numberLowToHigh
    case numberHighToLow
    case releaseNewest, releaseOldest, nameAscending, nameDescending

    var id: String { rawValue }
    var label: String {
        switch self {
        case .priceHighToLow: return "Price: High to Low"
        case .priceLowToHigh: return "Price: Low to High"
        case .numberLowToHigh: return "Card Number: Low to High"
        case .numberHighToLow: return "Card Number: High to Low"
        case .releaseNewest, .releaseOldest, .nameAscending, .nameDescending: return browseSort.label
        }
    }
    var needsPrices: Bool { self == .priceHighToLow || self == .priceLowToHigh }

    var browseSort: CatalogBrowseSort {
        switch self {
        case .priceHighToLow: return .priceDescending
        case .priceLowToHigh: return .priceAscending
        case .releaseNewest: return .releaseDescending
        case .releaseOldest: return .releaseAscending
        case .nameAscending: return .nameAscending
        case .nameDescending: return .nameDescending
        case .numberLowToHigh, .numberHighToLow: return .recommended
        }
    }
}

enum CatalogOwnershipFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case owned
    case notOwned

    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "All"
        case .owned: return "Owned"
        case .notOwned: return "Missing"
        }
    }
}

enum PokemonMasterSetTier: String, CaseIterable, Identifiable, Sendable {
    // Persisted AppStorage values remain stable when the collector labels change.
    case standard
    case expanded

    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: return "Master"
        case .expanded: return "Grand Master"
        }
    }

    var explanation: String {
        switch self {
        case .standard:
            return "Every numbered card and secret rare, plus all catalog-confirmed booster-pack parallels, including Poké Ball and Master Ball finishes."
        case .expanded:
            return "Master plus cataloged stamps, promotional finishes, and product-exclusive variants. Only the English printings listed here count; separately numbered promos and other print runs are tracked separately."
        }
    }
}

struct CatalogSetCardSearch {
    private let query: CatalogCardSearchQuery
    private let pokemon: PokemonChecklistSearchQuery?

    init(query: CatalogCardSearchQuery, setID: CatalogSetID, setCode: String, officialCollectorCount: Int?) {
        self.query = query
        pokemon = setID.game == .pokemon ? PokemonChecklistSearchQuery(normalized: query.normalized,
            setCode: setCode, officialCount: officialCollectorCount ?? PokemonChecklistSnapshotManifest.bundledOfficialCounts[setID]) : nil
    }

    func matches(_ card: CatalogCardSummary) -> Bool {
        guard !query.normalized.isEmpty else { return true }
        let printed = card.printedCollectorNumber
        return matches(card, name: CardNameSearch.normalize(card.displayName),
            number: printed.map(CardNameSearch.normalize),
            canonicalPokemonNumber: pokemon == nil ? nil : printed.map(PokemonChecklistSearchQuery.canonicalNumber),
            normalizedProviderID: pokemon == nil ? "" : CardNameSearch.normalize(card.providerID))
    }

    func matches(
        _ card: CatalogCardSummary, name: String, number: String?, canonicalPokemonNumber: String?, normalizedProviderID: String
    ) -> Bool {
        if query.normalized.isEmpty { return true }
        if CatalogIllustrators.matches(query.normalized, credits: card.illustrators) { return true }
        if let pokemon {
            return pokemon.matches(name: name, number: number, canonicalNumber: canonicalPokemonNumber,
                                   providerID: normalizedProviderID, allowsSingleCharacterNameSearch: true)
        }
        if let fields = card.searchFields { return query.matches(fields) }
        return name.contains(query.normalized) || number?.contains(query.normalized) == true
    }
}

enum CatalogSetQuery {
    static func apply(
        _ cards: [CatalogCardSummary],
        search: String,
        sort: CatalogSetSort,
        ownership: CatalogOwnershipFilter,
        owned: CatalogOwnershipIndex,
        prices: [String: Double]
    ) -> [CatalogCardSummary] {
        guard let first = cards.first else { return [] }
        let query = CatalogSetCardSearch(query: CatalogCardSearchQuery(search), setID: first.setID,
                                         setCode: first.setCode, officialCollectorCount: nil)
        let filtered = cards.filter { card in
            guard query.matches(card) else { return false }
            guard ownership != .all else { return true }
            let isOwned = owned.owns(card)
            switch ownership {
            case .all: return true
            case .owned: return isOwned
            case .notOwned: return !isOwned
            }
        }

        return filtered.sorted { left, right in
            switch sort {
            case .numberLowToHigh:
                return compareNumber(left, right) == .orderedAscending
            case .numberHighToLow:
                return compareNumber(left, right) == .orderedDescending
            case .priceHighToLow, .priceLowToHigh:
                let leftPrice = prices[left.id]
                let rightPrice = prices[right.id]
                switch (leftPrice, rightPrice) {
                case let (left?, right?) where left != right:
                    return sort == .priceHighToLow ? left > right : left < right
                case (_?, nil): return true
                case (nil, _?): return false
                default: return compareNumber(left, right) == .orderedAscending
                }
            case .releaseNewest, .releaseOldest, .nameAscending, .nameDescending:
                return sort.browseSort.precedes(left, right, price: { _ in nil },
                    date: \.printingReleaseDate, name: \.name, tie: {
                        compareNumber($0, $1) == .orderedAscending
                    })
            }
        }
    }

    private static func compareNumber(_ left: CatalogCardSummary, _ right: CatalogCardSummary) -> ComparisonResult {
        let result = CollectorNumber.compare(left.collectorNumber, right.collectorNumber)
        if result != .orderedSame { return result }
        return left.id.compare(right.id)
    }
}

protocol BrowseCatalogProviding: Sendable {
    var gameRegistry: CardGameRegistry { get }
    func sets(for game: CardGame) async throws -> [CatalogSet]
    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary>
    /// A small, complete local set can be searched without loading provider pages.
    func completeLocalCards(in set: CatalogSet) async throws -> [CatalogCardSummary]?
    func illustratorNames(for game: CardGame, setIDs: Set<String>) async -> [String]
    /// Decorative artwork only; does not fetch prices or alter set membership.
    func artwork(for set: CatalogSet) async throws -> CatalogSetArtwork
    func searchCards(
        named query: String,
        game: CardGame,
        setIDs: Set<CatalogSetID>,
        cursor: String?
    ) async throws -> CatalogPage<CatalogCardSummary>
    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails
    func details(for summary: CatalogCardSummary, refreshingPrices: Bool) async throws -> CatalogCardDetails
    func lastForcedPriceRefresh(for summary: CatalogCardSummary) async -> Date?
    func referenceQuotes(for summary: CatalogCardSummary, variants: [PhysicalVariant]) async -> [String: NormalizedPrice]
    /// Immediately available card details backed by an installed checklist.
    func installedDetails(for summary: CatalogCardSummary) async -> CatalogCardDetails?
    /// A display-only price from data already on the device (see
    /// `GamePriceAdapter.offlineQuote`). Never stored as a collection price,
    /// a saved quote or portfolio history.
    func offlinePrice(for summary: CatalogCardSummary, card: IdentifiedCard, variant: PhysicalVariant) async -> PriceLookup?
    func price(for summary: CatalogCardSummary, variant: PhysicalVariant) async throws -> PriceLookup
    func price(for summary: CatalogCardSummary, variant: PhysicalVariant, refreshingPrices: Bool) async throws -> PriceLookup
    nonisolated func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]>
    nonisolated func sortPriceUpdates(for cards: [CatalogCardSummary]) -> AsyncStream<CatalogPriceUpdate>
    /// Prices already on the device, with no provider request.
    func cachedSortPriceUpdate(for cards: [CatalogCardSummary]) async -> CatalogPriceUpdate
    func resetPriceResolution(for ids: [String]) async
    /// Starts an opportunistic local-snapshot refresh. Existing test doubles
    /// and non-Pokémon catalog implementations do not need to participate.
    func prepareCatalog() async
    func refreshCatalogNow() async
    /// Emits when a signed catalog revision or a per-set checklist becomes
    /// visible. Existing test doubles may use the empty default stream.
    func catalogUpdates() async -> AsyncStream<BrowseCatalogUpdate>
    func catalogUpdates(after sequence: UInt64?) async
        -> (updates: AsyncStream<BrowseCatalogUpdate>, baseline: UInt64?)
}

extension BrowseCatalogProviding {
    var gameRegistry: CardGameRegistry { .standard }
    func completeLocalCards(in set: CatalogSet) async throws -> [CatalogCardSummary]? { nil }
    func illustratorNames(for game: CardGame, setIDs: Set<String>) async -> [String] {
        CatalogIllustrators.bundled(for: game)?.names(in: setIDs) ?? []
    }
    func installedDetails(for summary: CatalogCardSummary) async -> CatalogCardDetails? { nil }
    func cachedSortPriceUpdate(for cards: [CatalogCardSummary]) async -> CatalogPriceUpdate {
        CatalogPriceUpdate(prices: [:], resolvedIDs: [], unresolvedIDs: [])
    }
    func offlinePrice(for summary: CatalogCardSummary, card: IdentifiedCard, variant: PhysicalVariant) async -> PriceLookup? { nil }
    func lastForcedPriceRefresh(for summary: CatalogCardSummary) async -> Date? { nil }
    func referenceQuotes(for summary: CatalogCardSummary, variants: [PhysicalVariant]) async -> [String: NormalizedPrice] { [:] }
    func price(for summary: CatalogCardSummary, variant: PhysicalVariant, refreshingPrices: Bool) async throws -> PriceLookup {
        try await price(for: summary, variant: variant)
    }
    func refreshCatalogNow() async { await prepareCatalog() }

    func details(for summary: CatalogCardSummary, refreshingPrices: Bool) async throws -> CatalogCardDetails {
        try await details(for: summary)
    }

    func price(for summary: CatalogCardSummary, variant: PhysicalVariant) async throws -> PriceLookup {
        let details = try await details(for: summary)
        return CardPricing.price(for: details.card, variant: variant,
                                 magicTreatments: details.card.magicTreatments(for: variant),
                                 pokemonPrintRun: summary.pokemonPrintRun, at: details.retrievedAt)
    }

    func artwork(for set: CatalogSet) async throws -> CatalogSetArtwork {
        let urls = set.artworkFallbackURLs ?? []
        return .init(cardURLs: urls, illustrationURLs: urls)
    }

    /// A deliberate reload rebases the set definition. Pagination must continue
    /// using its pinned definition/cursor and fail if that catalog has changed.
    func currentSet(for set: CatalogSet) async throws -> CatalogSet {
        let available = try await sets(for: set.game)
        guard let current = available.first(where: { $0.catalogID == set.catalogID }) else {
            throw BrowseCatalogError.unknownSet
        }
        return current
    }

    nonisolated func sortPriceUpdates(
        for cards: [CatalogCardSummary]
    ) -> AsyncStream<CatalogPriceUpdate> {
        AsyncStream { continuation in
            let producer = Task {
                for await prices in sortPrices(for: cards) {
                    let pricedIDs = Set(prices.keys)
                    let cardIDs = Set(cards.map(\.id))
                    continuation.yield(
                        CatalogPriceUpdate(
                            prices: prices,
                            resolvedIDs: pricedIDs,
                            unresolvedIDs: cardIDs.subtracting(pricedIDs)
                        )
                    )
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in producer.cancel() }
        }
    }

    func resetPriceResolution(for ids: [String]) async {}

    func prepareCatalog() async {}

    func catalogUpdates() async -> AsyncStream<BrowseCatalogUpdate> {
        AsyncStream { continuation in continuation.finish() }
    }

    func catalogUpdates(after sequence: UInt64?) async
        -> (updates: AsyncStream<BrowseCatalogUpdate>, baseline: UInt64?) {
        (await catalogUpdates(), nil)
    }
}
