import Foundation

/// Scanner intent is separate from physical identity: a family can narrow
/// the choices, but only a real catalog finish may leave the resolver.
enum VariantLock: Equatable, Hashable, Sendable, Identifiable {
    struct Family: Equatable, Hashable, Sendable {
        let id: String
        let label: String
        let game: CardGame
        let memberIDs: Set<String>
    }

    case exact(PhysicalVariant, treatment: MagicTreatment?)
    case family(Family)

    init(finish: PhysicalVariant, treatment: MagicTreatment? = nil) {
        self = .exact(finish, treatment: treatment)
    }

    var finish: PhysicalVariant? {
        if case let .exact(finish, _) = self { return finish }
        return nil
    }

    var treatment: MagicTreatment? {
        if case let .exact(_, treatment) = self { return treatment }
        return nil
    }

    var id: String {
        switch self {
        case let .exact(finish, treatment):
            guard let treatment else { return finish.id }
            return "\(finish.id)#treatment=\(treatment.id)"
        case let .family(family):
            return "family=\(family.id)"
        }
    }

    var label: String {
        switch self {
        case let .exact(finish, treatment): return treatment?.label ?? finish.label
        case let .family(family): return family.label
        }
    }

    /// Match only actual catalog options; never manufacture a physical finish.
    func matchingVariants(in possible: [PhysicalVariant], game: CardGame,
                          magicTreatments: [MagicTreatment]) -> [PhysicalVariant] {
        switch self {
        case let .family(family):
            guard game == family.game else { return [] }
            return possible.filter { family.memberIDs.contains($0.id) }
        case let .exact(finish, treatment):
            // One Piece finish IDs are exact ownership/price keys. Preserve
            // legacy games' fallback, and return the catalog's finish.
            let catalogFinish = possible.first(where: { $0.id == finish.id })
                ?? (game == .onePiece ? nil : possible.first(where: {
                    $0.id.caseInsensitiveCompare(finish.id) == .orderedSame
                }))
            guard let catalogFinish else { return [] }
            if let treatment {
                let treatmentAppliesToFinish = treatment.requiredFinishes.isEmpty
                    || treatment.requiredFinishes.contains(catalogFinish)
                guard game == .magic, magicTreatments.contains(treatment),
                      treatmentAppliesToFinish else { return [] }
            }
            return [catalogFinish]
        }
    }

    static func selectable(for game: CardGame, registry: CardGameRegistry = .standard) -> [VariantLock] {
        registry.variantPolicy(for: game)?.lockOptions ?? []
    }
}

/// Source compatibility for callers during the runtime migration. IDs, labels,
/// treatment qualification and lock applicability are unchanged.
typealias MagicFinishLock = VariantLock

/// Reviewed exact Pokémon finish lists bundled with the checklist snapshot.
enum PokemonFinishCoverage {
    struct CertifiedSet: Decodable {
        let tcgplayerGroupID: Int
        let reviewedAt: String
        let evidence: String
        let cards: [String: [String]]
        /// How a certificate differs from the bundled checklist slots, per card.
        /// Optional: certificates that match their slots omit it.
        let slotChanges: [String: SlotChange]?
    }

    /// Every difference is checked against the set's evidence report by
    /// `testCertifiedFinishCoverageIsCompleteAndConsistent`.
    struct SlotChange: Decodable, Equatable {
        /// Aggregate placeholders the checklist reader already removes.
        let aggregate: [String]?
        /// Finishes the market and audited evidence prove beyond the slots.
        let added: [String]?
        /// Slots a reviewed convention or Normal review excludes.
        let removed: [String]?
    }

    private struct Table: Decodable {
        let schemaVersion: Int
        let sets: [String: CertifiedSet]
    }

    private struct PrintRunTable: Decodable {
        let printRunSets: [String: [String: PrintRunCertificate]]
    }

    struct PrintRunCertificate: Decodable {
        let tcgplayerGroupID: Int
        let cards: [String: [String]]
    }

    static let standardVariantIDs: Set<String> = {
        guard let url = PokemonCatalogAssets.url("finish-coverage-variants.json"),
              let data = try? Data(contentsOf: url),
              let ids = try? JSONDecoder().decode([String].self, from: data),
              !ids.contains(PhysicalVariant.jumbo.id), !ids.contains(PhysicalVariant.firstEdition.id) else { return [] }
        return Set(ids)
    }()

    static let sets: [String: CertifiedSet] = {
        guard let url = PokemonCatalogAssets.url("finish-coverage.json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return decodeSets(from: data)
    }()

    private static let printRunSets: [String: [String: PrintRunCertificate]] = {
        guard let url = PokemonCatalogAssets.url("finish-coverage.json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return decodePrintRunSets(from: data)
    }()

    static func decodePrintRunSets(from data: Data) -> [String: [String: PrintRunCertificate]] {
        guard let table = try? JSONDecoder().decode(Table.self, from: data), table.schemaVersion == 1,
              let scoped = try? JSONDecoder().decode(PrintRunTable.self, from: data) else { return [:] }
        return scoped.printRunSets.filter { setID, runs in
            var expected: Set<String> = [PokemonPrintRun.firstEdition.rawValue, PokemonPrintRun.unlimited.rawValue]
            if setID == "base1" { expected.insert(PokemonPrintRun.shadowless.rawValue) }
            return !setID.isEmpty && table.sets[setID] == nil && Set(runs.keys) == expected
                && runs.values.allSatisfy { certificate in
                    certificate.tcgplayerGroupID > 0 && !certificate.cards.isEmpty
                        && certificate.cards.allSatisfy { cardID, variants in
                            // An empty list is a reviewed card this print run never printed (Shadowless Machamp).
                            let ids = Set(variants)
                            return cardID.hasPrefix(setID + "-") && ids.count == variants.count
                                && ids.isSubset(of: standardVariantIDs)
                        }
                }
        }
    }

    static func decodeSets(from data: Data) -> [String: CertifiedSet] {
        guard let table = try? JSONDecoder().decode(Table.self, from: data), table.schemaVersion == 1 else { return [:] }
        return table.sets.filter { setID, set in
            !setID.isEmpty && set.tcgplayerGroupID > 0 && !set.reviewedAt.isEmpty && !set.evidence.isEmpty
                && !set.cards.isEmpty && set.cards.allSatisfy { cardID, variants in
                    let ids = Set(variants)
                    return !cardID.isEmpty && !ids.isEmpty && ids.count == variants.count
                        && ids.isSubset(of: standardVariantIDs)
                }
        }
    }

    static let certified: [String: [PhysicalVariant]] = {
        var result: [String: [PhysicalVariant]] = [:]
        for set in sets.values {
            for (cardID, variants) in set.cards {
                guard result[cardID] == nil else { return [:] }
                result[cardID] = variants.map(PhysicalVariant.resolving)
            }
        }
        return result
    }()

    #if DEBUG
    @TaskLocal static var certifiedForTesting: [String: [PhysicalVariant]]?
    #endif

    static func variants(cardID: String) -> [PhysicalVariant]? {
        #if DEBUG
        if let certifiedForTesting { return certifiedForTesting[cardID] }
        #endif
        return certified[cardID]
    }

    static func variants(cardID: String, setID: CatalogSetID) -> [PhysicalVariant]? {
        guard let run = setID.pokemonPrintRun else { return variants(cardID: cardID) }
        guard setID.game == .pokemon else { return nil }
        return printRunSets[setID.providerID]?[run.rawValue]?.cards[cardID]?.map(PhysicalVariant.resolving)
    }

    /// Whether a card's finish list is a reviewed certificate or a projection
    /// from the checklist and minimum evidence.
    enum Status: Equatable, Sendable {
        case certified
        case projected
    }

    static let projectedNotice = "Finishes not yet confirmed"

    static func status(cardID: String) -> Status {
        variants(cardID: cardID) == nil ? .projected : .certified
    }

    /// A quiet card-detail note for a Pokémon card whose finishes are projected.
    /// Set-level badges deliberately stay off for Pokémon.
    static func detailNotice(game: CardGame, providerID: String, setID: CatalogSetID? = nil) -> String? {
        guard game == .pokemon else { return nil }
        let known = setID.map { variants(cardID: providerID, setID: $0) != nil }
            ?? (status(cardID: providerID) == .certified)
        return known ? nil : projectedNotice
    }
}

/// Exact, additive minimums from the retained 457-row source ledger. These are
/// membership evidence, never a claim of exhaustive product coverage or prices.
/// Regenerate with scripts/audit_pokemon_finish_repairs.py --write-table.
enum PokemonFinishMinimumCatalog {
    struct Entry: Decodable {
        let setID: String
        let number: String
        let minimum: [String]
        let normalNeedsReview: Bool
        let isUnnumbered: Bool?

        var variants: [PhysicalVariant] {
            minimum.compactMap { id in [.normal, .holo, .reverse].first { $0.id == id } }
        }
    }

    private struct ProjectionTable: Decodable {
        let schemaVersion: Int
        let cards: [String: Entry]
        let holoAggregates: [String: Set<String>]
        let reverseAggregates: [String: Set<String>]
        let aggregateChecklistSources: [String: String]?
    }

    private static let projection: ProjectionTable? = {
        guard let url = PokemonCatalogAssets.url("legacy-finish-evidence.json"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode(ProjectionTable.self, from: data),
              table.schemaVersion == 1 else { return nil }
        return table
    }()

    static let legacyEntries: [String: Entry] = {
        (projection?.cards ?? [:]).filter { id, entry in
            id == entry.setID + "-" + entry.number && entry.variants.count == entry.minimum.count
        }
    }()

    static let holoAggregates = projection?.holoAggregates ?? [:]
    static let reverseAggregates = projection?.reverseAggregates ?? [:]
    static let aggregateChecklistSources = projection?.aggregateChecklistSources ?? [:]
    static let ascendedHeroesReversePatterns: Set<String> = [
        "pokeBall", "duskBall", "friendBall", "quickBall", "loveBall", "team-rocket", "energy"
    ]

    static let entries: [String: Entry] = {
        let url = PokemonCatalogAssets.url("finish-minimums.json")
        let data = url.flatMap { try? Data(contentsOf: $0) }
        let retained = data.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        return retained.filter { id, entry in id == entry.setID + "-" + entry.number }
    }()

    static let setIDs = Set(entries.values.map(\.setID)).union(legacyEntries.values.map(\.setID))

    #if DEBUG
    /// A test's own minimum rows, in place of the bundled table, for that task only.
    @TaskLocal static var entriesForTesting: [String: Entry]?
    #endif

    private static func entry(cardID: String) -> Entry? {
        #if DEBUG
        if let entriesForTesting { return entriesForTesting[cardID] }
        #endif
        return entries[cardID]
    }

    static func isUnnumbered(cardID: String) -> Bool {
        legacyEntries[cardID]?.isUnnumbered == true || PokemonReviewedEnergyCatalog.isUnnumbered(providerID: cardID)
    }

    static func displayCollectorNumber(_ number: String, game: CardGame, providerID: String?) -> String {
        guard game == .pokemon, let providerID, isUnnumbered(cardID: providerID) else { return number }
        return "Unnumbered"
    }

    static func minimum(cardID: String) -> Entry? {
        guard PokemonFinishCoverage.variants(cardID: cardID) == nil else { return nil }
        return entry(cardID: cardID)
    }

    static func retainingMinimum(cardID: String, variants: [PhysicalVariant]) -> [PhysicalVariant] {
        ScanText.unique(variants + (minimum(cardID: cardID)?.variants ?? []))
    }

    static func supported(cardID: String, variants: [PhysicalVariant]) -> [PhysicalVariant] {
        retainingMinimum(cardID: cardID, variants: variants).filter {
            !($0 == .normal && minimum(cardID: cardID)?.normalNeedsReview == true)
        }
    }

    /// These checklists were populated with the same Normal placeholder for
    /// every card in the set. Retain positive finish evidence and withhold that
    /// placeholder unless the exact card has a corroborated Normal product.
    static func projectingLegacy(cardID: String, variants: [PhysicalVariant]) -> [PhysicalVariant] {
        guard let evidence = legacyEntries[cardID],
              PokemonFinishCoverage.variants(cardID: cardID) == nil else { return variants }
        let supported = variants.filter { $0 != .normal || !evidence.normalNeedsReview }
        return ScanText.unique(supported + evidence.variants)
    }

    static func normalNeedsReview(cardID: String) -> Bool {
        if PokemonFinishCoverage.variants(cardID: cardID)?.contains(.normal) == true { return false }
        return legacyEntries[cardID]?.normalNeedsReview == true || entry(cardID: cardID)?.normalNeedsReview == true
    }

}

/// Everything the resolver is allowed to reason from. Deliberately a plain value
/// rather than the catalog card itself: the resolver must be testable without a
/// network response, and it must be impossible for it to reach for a "confidence"
/// signal that does not belong in this decision.
struct VariantEvidence: Equatable, Sendable {
    let game: CardGame
    /// TCGdex set id for Pokémon, lowercase Scryfall set code for Magic.
    let setID: String
    let cardNumber: String
    /// What the catalog itself publishes. Empty means the catalog is silent —
    /// which is a fact, not a licence to guess.
    let catalogVariants: [PhysicalVariant]
    /// Exact Magic treatment evidence from the identified printing. Pokémon
    /// leaves this empty so the resolver remains game-neutral.
    let magicTreatments: [MagicTreatment]
    let physicalCoverageVerified: Bool
    /// Exact supported membership permits an explicit choice without claiming
    /// that the provider enumerates every physical edition.
    let explicitMembershipSupported: Bool

    init(
        game: CardGame,
        setID: String,
        cardNumber: String,
        catalogVariants: [PhysicalVariant],
        magicTreatments: [MagicTreatment] = [],
        physicalCoverageVerified: Bool = true,
        explicitMembershipSupported: Bool = false
    ) {
        self.game = game
        self.setID = setID
        self.cardNumber = cardNumber
        let minimum = game == .pokemon ? PokemonFinishMinimumCatalog.minimum(cardID: setID + "-" + cardNumber) : nil
        self.catalogVariants = minimum == nil ? catalogVariants
            : PokemonFinishMinimumCatalog.supported(cardID: setID + "-" + cardNumber, variants: catalogVariants)
        self.magicTreatments = magicTreatments
        // Keep other games and existing reviewed projections' contracts intact.
        // A bounded minimum cannot become exhaustive through a defaulted caller.
        self.physicalCoverageVerified = minimum == nil && physicalCoverageVerified
        self.explicitMembershipSupported = minimum != nil || explicitMembershipSupported
    }

    /// The same evidence with 1st Edition removed from the finish list.
    ///
    /// TCGdex publishes 1st Edition as a `variants` boolean beside normal, holo
    /// and reverse, so it arrives here looking like a finish. It is not one: it
    /// is the print run, and every surface that has already established the run
    /// — the virtual Browse set, or the scanner's print run question — would
    /// otherwise ask the identical question a second time under a different
    /// name. Removing it also keeps a 1st Edition Holo representable as both
    /// rather than collapsing the finish onto the edition.
    ///
    /// Only call this once the run is known; without it, 1st Edition is the
    /// only signal the catalog gives that the card had two runs at all.
    func excludingFirstEditionPseudoFinish() -> VariantEvidence {
        VariantEvidence(
            game: game,
            setID: setID,
            cardNumber: cardNumber,
            catalogVariants: catalogVariants.filter { $0.id != PhysicalVariant.firstEdition.id },
            magicTreatments: magicTreatments, physicalCoverageVerified: physicalCoverageVerified,
            explicitMembershipSupported: explicitMembershipSupported
        )
    }
}

enum VariantOutcome: Equatable {
    case resolved(ResolvedVariant)
    /// Two or more physically possible variants remain and the card carries no
    /// deterministic signal separating them. `lockDidNotApply` is set when the
    /// user's Finish Lock named a variant or treatment this printing does not
    /// exist in — the
    /// catalog stays authoritative about what is physically possible.
    case needsChoice(options: [PhysicalVariant], lockDidNotApply: VariantLock?)
}

/// Sits between identity and collection mutation.
///
/// The question is never "what does this shiny thing look like". It is "given the
/// exact printing we just identified, which physical variants actually exist, and
/// do we hold trusted evidence that picks one". Surface appearance is not on that
/// list and must never be added to it: an optical model may one day *rank* the
/// options under the user's thumb, but it may not answer for them.
enum VariantResolver {
    static func resolveAcquisition(_ evidence: VariantEvidence, printedEdition: PrintedEditionEvidence,
                                   finishLock: VariantLock? = nil, printedFinish: PhysicalVariant? = nil) -> VariantOutcome {
        gate(evidence, printedEdition: printedEdition)
            ?? resolve(evidence, finishLock: finishLock, printedFinish: printedFinish)
    }
    /// Empty options mean the existing Needs attention path, never an unknown
    /// persisted identity. Contradictory positives cannot be erased by a lock.
    static func gate(_ evidence: VariantEvidence, printedEdition: PrintedEditionEvidence) -> VariantOutcome? {
        guard evidence.physicalCoverageVerified || evidence.explicitMembershipSupported else { return .needsChoice(options: [], lockDidNotApply: nil) }
        if !evidence.physicalCoverageVerified && printedEdition == .absent && evidence.game != .pokemon {
            return .needsChoice(options: ordered(evidence.catalogVariants), lockDidNotApply: nil)
        }
        guard printedEdition != .absent else { return nil }
        let possible = ordered(evidence.catalogVariants)
        guard !printedEdition.isConflict else { return .needsChoice(options: [], lockDidNotApply: nil) }
        if let observed = printedEdition.observed.first {
            guard possible.contains(observed) else { return .needsChoice(options: [], lockDidNotApply: nil) }
            return .resolved(.init(variant: observed, resolution: .printedLabel))
        }
        return .needsChoice(options: possible, lockDidNotApply: nil)
    }

    static func resolve(
        _ evidence: VariantEvidence,
        finishLock: VariantLock? = nil,
        printedFinish: PhysicalVariant? = nil
    ) -> VariantOutcome {
        guard evidence.physicalCoverageVerified || (evidence.game == .pokemon && evidence.explicitMembershipSupported) else {
            return .needsChoice(options: evidence.explicitMembershipSupported ? ordered(evidence.catalogVariants) : [], lockDidNotApply: nil)
        }
        let resolutionID = PerformanceSignpost.makeID()
        let resolutionState = PerformanceSignpost.beginInterval(
            "variantResolution",
            id: resolutionID,
            "set=\(evidence.setID)"
        )
        defer {
            PerformanceSignpost.endInterval(
                "variantResolution",
                resolutionState,
                "set=\(evidence.setID)"
            )
        }

        let ruled = PokemonVariantRules.apply(to: evidence)
        let stamped = stampedVariants(for: evidence)
        let possible = ScanText.unique(ruled.variants + stamped)

        // The catalog knows nothing. Record "unknown" honestly rather than
        // offering a menu of finishes we have no reason to believe exist.
        guard !possible.isEmpty else {
            return .resolved(ResolvedVariant(variant: nil, resolution: .catalogSilent))
        }

        // Checklist/cache membership can supply a sole supported Pokémon
        // finish without certifying exhaustive physical coverage. That still
        // needs no tap; background reconciliation checks coverage separately.
        let legacyNeedsFinishChoice = evidence.game == .pokemon && !evidence.physicalCoverageVerified
            && PokemonFinishMinimumCatalog.legacyEntries[evidence.setID + "-" + evidence.cardNumber] != nil
        if possible.count == 1 && !legacyNeedsFinishChoice {
            return .resolved(
                ResolvedVariant(
                    variant: possible[0],
                    resolution: ruled.wasNarrowedByRule ? .deterministicSetRule : .uniqueInCatalog
                )
            )
        }

        // Finish Lock is contextual evidence the user supplied — a stack of
        // Master Ball parallels really is a fact about the cards on the table.
        // It is not an override: it applies only where the catalog agrees the
        // variant is physically possible.
        // An exact lock selects an exact physical variant, not a stamped
        // derivative. A family narrows only to reviewed members.
        if let finishLock {
            let matches = finishLock.matchingVariants(in: possible, game: evidence.game,
                                                     magicTreatments: evidence.magicTreatments)
            switch matches.count {
            case 0:
                return .needsChoice(options: ordered(possible), lockDidNotApply: finishLock)
            case 1:
                return .resolved(ResolvedVariant(variant: matches[0], resolution: .finishLock))
            default:
                return .needsChoice(options: ordered(matches), lockDidNotApply: nil)
            }
        }

        // A graded label is useful evidence only when the catalog agrees that
        // the asserted finish exists for this exact printing. It follows the
        // same authority rule as Finish Lock, but keeps its provenance distinct
        // so later audits can tell the two automatic paths apart. It must stay
        // below the unique-catalog tier and the user's Finish Lock, and it must
        // never answer a stamped-release question.
        let includesCatalogStampChoice = possible.contains(where: PokemonCatalogStampVariant.isStamped)
        if let printedFinish, stamped.isEmpty, !includesCatalogStampChoice {
            if possible.contains(printedFinish) {
                return .resolved(
                    ResolvedVariant(variant: printedFinish, resolution: .printedLabel)
                )
            }
            return .needsChoice(options: ordered(possible), lockDidNotApply: nil)
        }

        return .needsChoice(options: ordered(possible), lockDidNotApply: nil)
    }

    /// Compatibility entry point for callers that lock an ordinary physical
    /// variant. Treatment-aware scanner callers use the overload above.
    static func resolve(
        _ evidence: VariantEvidence,
        finishLock: PhysicalVariant,
        printedFinish: PhysicalVariant? = nil
    ) -> VariantOutcome {
        resolve(
            evidence,
            finishLock: VariantLock(finish: finishLock),
            printedFinish: printedFinish
        )
    }

    /// Options for correcting an already-recorded card, which is the same
    /// question asked after the fact.
    static func options(for evidence: VariantEvidence) -> [PhysicalVariant] {
        ordered(ScanText.unique(
            PokemonVariantRules.apply(to: evidence).variants + stampedVariants(for: evidence)
        ))
    }

    private static func stampedVariants(for evidence: VariantEvidence) -> [PhysicalVariant] {
        guard evidence.game == .pokemon else { return [] }
        let providerID = "\(evidence.setID)-\(evidence.cardNumber)"
        return PokemonStampedReleaseCatalog.entries(providerID: providerID).map(\.variant)
    }

    private static func ordered(_ variants: [PhysicalVariant]) -> [PhysicalVariant] {
        variants.sorted { left, right in
            left.choicePriority == right.choicePriority
                ? left.id < right.id
                : left.choicePriority < right.choicePriority
        }
    }
}

/// One claim about what a real set physically contains.
///
/// Each row is a statement about printed product, so each row has to be verified
/// against actual cards before it lands. Being wrong by *adding* a variant costs
/// the user one tap; being wrong by *omitting* one silently writes the wrong
/// finish into the collection, so an unverified set belongs here only when the
/// extra variant is more likely than not.
struct PokemonVariantRule: Equatable, Sendable {
    let id: String
    let setIDs: Set<String>
    /// The rule fires only when the catalog already agrees this printing has the
    /// base variant the special patterns are printed on top of. An ultra rare
    /// with no reverse-holo printing has no Poké Ball pattern either.
    let requiredCatalogVariant: PhysicalVariant
    let adds: [PhysicalVariant]
    let removes: [PhysicalVariant]
    /// Exact provider-backed eligibility. nil is reserved for genuinely set-wide rules.
    var cardNumbers: Set<Int>? = nil
}

/// Exact English Cosmos reprints missing from the provider's physical/product
/// metadata. Public product and catalog proof is retained in
/// PokemonCatalogCoverageAudit/reported-parallel-review.json. These are product
/// bindings, never a generic Cosmos-to-Holofoil alias or a saved collection edit.
enum PokemonReviewedParallelCatalog {
    struct Entry: Sendable {
        let catalogID, setID, setName, name, printedNumber: String
        let productID: Int

        func matches(name: String, setID: String, number: String) -> Bool {
            self.setID == setID
                && CatalogIdentityNormalization.canonicalText(self.name) == CatalogIdentityNormalization.canonicalText(name)
                && ProductCatalogIdentity.numbersMatch(printedNumber, number)
        }

        func matches(_ card: TCGdexCard) -> Bool {
            catalogID == card.id
                && matches(name: card.name, setID: card.set.id, number: card.localId)
                && Int(printedNumber.split(separator: "/").last ?? "") == card.set.cardCount.official
        }
    }

    static let variant = PhysicalVariant.pokemonFoilPattern("cosmos")
    static let entries: [Entry] = [
        Entry(catalogID: "me05-040", setID: "me05", setName: "Pitch Black", name: "Marshadow", printedNumber: "040/084", productID: 714065),
        Entry(catalogID: "me02.5-097", setID: "me02.5", setName: "Ascended Heroes", name: "Team Rocket's Mimikyu", printedNumber: "097/217", productID: 714066),
        Entry(catalogID: "me03-050", setID: "me03", setName: "Perfect Order", name: "Gengar", printedNumber: "050/088", productID: 709697),
        Entry(catalogID: "sv04.5-007", setID: "sv04.5", setName: "Paldean Fates", name: "Charmander", printedNumber: "007/091", productID: 641613),
        Entry(catalogID: "sv04.5-008", setID: "sv04.5", setName: "Paldean Fates", name: "Charmeleon", printedNumber: "008/091", productID: 641614)
    ]

    static func entry(cardID: String) -> Entry? { entries.first { $0.catalogID == cardID } }
}

/// Two reviewed cards whose distinct provider objects cannot share a finish
/// key. New selections retain all distinguishing axes. Ambiguous legacy keys
/// stay unchanged and are held by requiresPhysicalReview, never migrated.
enum PokemonReviewedPhysicalObjects {
    static func requiresReview(priceKey: String) -> Bool {
        // Only canonical keys for these two reviewed collisions are covered.
        // Imported aliases are checked with their card identity at read time.
        for id in ["swsh10.5-059", "sv03.5-004"] {
            let prefix = "pokemon:\(id)"
            guard priceKey.hasPrefix(prefix) else { continue }
            let tail = String(priceKey.dropFirst(prefix.count))
            guard tail.first == ":" || tail.first == "@",
                  let separator = tail.firstIndex(of: ":") else { continue }
            return PokemonVariantRules.requiresPhysicalReview(cardID: id,
                variantID: String(tail[tail.index(after: separator)...]))
        }
        return false
    }

    static func requiresReview(_ card: CollectedCard) -> Bool {
        guard card.cardGame == .pokemon,
              let id = card.underlyingPrintingID,
              ["swsh10.5-059", "sv03.5-004"].contains(id) else { return false }
        return PokemonVariantRules.requiresPhysicalReview(cardID: id, variantID: card.variantID)
    }

    static let plainReverse = PhysicalVariant(id: "pokemonObject|reverse||", label: "Reverse")
    static let peelableDitto = PhysicalVariant(id: "pokemonObject|reverse||peelable-ditto", label: "Reverse · Peelable Ditto")
    static let cosmosHolo = PhysicalVariant(id: "pokemonObject|holo|cosmos|", label: "Cosmos Holo")
    static let cosmosReverse = PhysicalVariant(id: "pokemonObject|reverse|cosmos|", label: "Cosmos Reverse")
    static let all = [plainReverse, peelableDitto, cosmosHolo, cosmosReverse]

    static func variants(cardID: String) -> [PhysicalVariant]? {
        switch cardID {
        case "swsh10.5-059": return [.normal, plainReverse, peelableDitto]
        // GameStop and EB Games stamped Charmander are both Reverse Holo (owner research 2026-12-18).
        // Each list matches publisher/pokemon-reviewed-physical-objects.json, which the certifier enforces.
        case "sv03.5-004": return [.normal, cosmosHolo, cosmosReverse] + [
            PokemonCatalogStampVariant.make(base: .reverse, stamps: ["eb-games"]),
            PokemonCatalogStampVariant.make(base: .reverse, stamps: ["gamestop"])
        ].compactMap { $0 } + [.reverse]
        default: return nil
        }
    }

    static func variant(for detail: TCGdexDetailedVariant, on card: TCGdexCard) -> PhysicalVariant? {
        guard detail.isStandardEnglish, !detail.isFirstEdition, detail.genericStamps.isEmpty else { return nil }
        let subtype = detail.subtype?.lowercased() ?? ""
        let pattern = detail.foil?.lowercased() ?? ""
        switch card.id {
        case "swsh10.5-059":
            guard card.set.id == "swsh10.5", CatalogIdentityNormalization.canonicalText(card.name) == "bidoof",
                  CatalogIdentityNormalization.localNumber(card.localId) == "59", card.set.cardCount.official == 78,
                  detail.type == "reverse", pattern.isEmpty else { return nil }
            if subtype.isEmpty || subtype == "unlimited" { return plainReverse }
            return subtype == "peelable-ditto" ? peelableDitto : nil
        case "sv03.5-004":
            guard card.set.id == "sv03.5", CatalogIdentityNormalization.canonicalText(card.name) == "charmander",
                  CatalogIdentityNormalization.localNumber(card.localId) == "4", card.set.cardCount.official == 165,
                  pattern == "cosmos", subtype.isEmpty || subtype == "unlimited" else { return nil }
            switch detail.type {
            case "holo": return cosmosHolo
            case "reverse": return cosmosReverse
            default: return nil
            }
        default: return nil
        }
    }
}

/// The small supplemental layer this app owns.
///
/// TCGdex models identity superbly and publishes normal/holo/reverse, but it does
/// not model the newer parallel patterns the way the resolver needs. Rather than
/// pretend the catalog can answer something it does not track, add the missing
/// physical facts here and keep the scanning architecture untouched:
///
///     TCGdex card + our set-specific variant metadata = possible physical variants
enum PokemonVariantRules {
    /// Reviewed public TCGdex objects (2026-10-20). Broad booleans do not
    /// establish a plain reverse or a promotional stamp on these identities.
    /// This is checklist evidence, not a claim that an unlisted object cannot exist.
    static func reviewedVariants(cardID: String) -> [PhysicalVariant]? {
        if let objects = PokemonReviewedPhysicalObjects.variants(cardID: cardID) { return objects }
        switch cardID {
        case "me02.5-155":
            return [.holo, .pokeBall, .pokemonFoilPattern("energy")] + [
                PokemonCatalogStampVariant.make(base: .normal, stamps: ["player-rewards-program"]),
                PokemonCatalogStampVariant.make(base: .pokemonFoilPattern("cosmos"), stamps: ["player-rewards-program"])
            ].compactMap { $0 }
        case "me02.5-178": return [.holo, .loveBall, .pokemonFoilPattern("energy")]
        // Whole Yellow A review: generated Normal flags omit the actual EX
        // Holofoil products and the trainers' separate Normal/Holofoil objects.
        case "xya-24a", "xya-28a", "xya-54a", "xya-55a": return [.holo]
        case "xya-92a", "xya-107a": return [.normal, .holo]
        default:
            // Hidden Fates Shiny Vault: TCGdex flags all 94 as Normal, while every
            // TCGplayer product (group 2594, checked 2026-11-01) is Holofoil only.
            guard cardID.hasPrefix("sma-SV"), let number = Int(cardID.dropFirst(6)),
                  (1...94).contains(number), cardID == "sma-SV\(number)" else { return nil }
            return [.holo]
        }
    }

    static func requiresPhysicalReview(cardID: String, variant: PhysicalVariant) -> Bool {
        (variant == .normal && PokemonFinishMinimumCatalog.normalNeedsReview(cardID: cardID))
            || (reviewedVariants(cardID: cardID).map { !$0.contains(variant) } ?? false)
    }

    /// A stored finish the reviewed list does not contain. Only a person
    /// holding the card can replace it; no automatic path may rekey it.
    static func requiresPhysicalReview(cardID: String, variantID: String?) -> Bool {
        guard let variantID else { return false }
        if variantID == "normal", PokemonFinishMinimumCatalog.normalNeedsReview(cardID: cardID) { return true }
        return reviewedVariants(cardID: cardID).map { reviewed in
            !reviewed.contains { $0.id == variantID }
        } ?? false
    }
    /// Exact rows from the retained provider-explicit eligibility table, pinned to
    /// tcgdex/cards-database 99c994747cf7519a3e51166cc932de79a88bd4b3.
    /// Trainers and ex cards cannot inherit both patterns merely by having reverse.
    static let all: [PokemonVariantRule] = [
        PokemonVariantRule(
            id: "pokemon.sv08.5.masterball",
            setIDs: ["sv08.5"], requiredCatalogVariant: .reverse,
            adds: [.masterBall], removes: [],
            cardNumbers: [
                1, 2, 3, 4, 5, 7, 8, 9, 10, 13, 15, 16, 18, 19, 20, 21,
                22, 24, 25, 29, 33, 35, 36, 37, 38, 39, 40, 42, 43, 44, 45, 46,
                47, 48, 49, 50, 52, 53, 54, 55, 57, 59, 61, 62, 63, 65, 66, 67,
                68, 69, 70, 71, 72, 74, 77, 78, 79, 80, 81, 83, 84, 85, 86, 87,
                88, 89, 90,
            ]
        ),
        PokemonVariantRule(
            id: "pokemon.sv08.5.pokeball",
            setIDs: ["sv08.5"], requiredCatalogVariant: .reverse,
            adds: [.pokeBall], removes: [],
            cardNumbers: [
                1, 2, 3, 4, 5, 7, 8, 9, 10, 13, 15, 16, 18, 19, 20, 21,
                22, 24, 25, 29, 33, 35, 36, 37, 38, 39, 40, 42, 43, 44, 45, 46,
                47, 48, 49, 50, 52, 53, 54, 55, 57, 59, 61, 62, 63, 65, 66, 67,
                68, 69, 70, 71, 72, 74, 77, 78, 79, 80, 81, 83, 84, 85, 86, 87,
                88, 89, 90, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102, 103, 104, 105,
                106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 118, 120, 121, 122, 123, 124,
                125, 126, 127, 130,
            ]
        ),
        PokemonVariantRule(
            id: "pokemon.sv10.5b.masterball",
            setIDs: ["sv10.5b"], requiredCatalogVariant: .reverse,
            adds: [.masterBall], removes: [],
            cardNumbers: [
                1, 2, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17,
                18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 29, 30, 31, 32, 33, 35,
                36, 37, 38, 39, 40, 41, 42, 43, 45, 47, 48, 49, 50, 51, 52, 53,
                54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 68, 69, 70,
                71, 72, 73, 74, 75, 76, 77, 78,
            ]
        ),
        PokemonVariantRule(
            id: "pokemon.sv10.5b.pokeball",
            setIDs: ["sv10.5b"], requiredCatalogVariant: .reverse,
            adds: [.pokeBall], removes: [],
            cardNumbers: [
                1, 2, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17,
                18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 29, 30, 31, 32, 33, 35,
                36, 37, 38, 39, 40, 41, 42, 43, 45, 47, 48, 49, 50, 51, 52, 53,
                54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 68, 69, 70,
                71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86,
            ]
        ),
        PokemonVariantRule(
            id: "pokemon.sv10.5w.masterball",
            setIDs: ["sv10.5w"], requiredCatalogVariant: .reverse,
            adds: [.masterBall], removes: [],
            cardNumbers: [
                1, 2, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17,
                18, 19, 21, 22, 23, 24, 25, 26, 27, 28, 29, 31, 32, 33, 34, 35,
                36, 37, 38, 39, 40, 41, 42, 43, 44, 46, 47, 48, 49, 50, 51, 52,
                53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 68, 69,
                70, 71, 72, 73, 74, 75, 76, 78,
            ]
        ),
        PokemonVariantRule(
            id: "pokemon.sv10.5w.pokeball",
            setIDs: ["sv10.5w"], requiredCatalogVariant: .reverse,
            adds: [.pokeBall], removes: [],
            cardNumbers: [
                1, 2, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17,
                18, 19, 21, 22, 23, 24, 25, 26, 27, 28, 29, 31, 32, 33, 34, 35,
                36, 37, 38, 39, 40, 41, 42, 43, 44, 46, 47, 48, 49, 50, 51, 52,
                53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 68, 69,
                70, 71, 72, 73, 74, 75, 76, 78, 79, 80, 81, 82, 83, 84, 85, 86,
            ]
        )
    ]

    struct Result: Equatable {
        let variants: [PhysicalVariant]
        /// True when a rule, rather than the catalog on its own, produced the
        /// final answer. Drives `VariantResolution.deterministicSetRule`.
        let wasNarrowedByRule: Bool
    }

    static func apply(to evidence: VariantEvidence, rules: [PokemonVariantRule] = all,
                      ignoringCertificate: Bool = false) -> Result {
        guard evidence.game == .pokemon, ignoringCertificate
                || PokemonFinishCoverage.variants(cardID: evidence.setID + "-" + evidence.cardNumber) == nil else {
            return Result(variants: evidence.catalogVariants, wasNarrowedByRule: false)
        }

        var variants = evidence.catalogVariants
        if let reviewed = reviewedVariants(cardID: evidence.setID + "-" + evidence.cardNumber) {
            variants = reviewed
        }
        var applied = false

        for rule in rules where rule.setIDs.contains(evidence.setID) {
            guard variants.contains(rule.requiredCatalogVariant) else { continue }
            if let numbers = rule.cardNumbers {
                guard evidence.cardNumber.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let number = Int(evidence.cardNumber), numbers.contains(number) else { continue }
            }
            applied = true
            variants.removeAll { rule.removes.contains($0) }
            for addition in rule.adds where !variants.contains(addition) {
                variants.append(addition)
            }
        }

        // Provenance is only interesting when the rule changed the answer. A rule
        // that widened the field still ends in a human tap, and that tap is what
        // gets recorded.
        return Result(
            variants: variants,
            wasNarrowedByRule: applied && variants.count == 1 && evidence.catalogVariants.count != 1
        )
    }
}

/// Re-evaluates only finishes whose stored provenance says the app chose them
/// automatically. A legacy row with no finish and no provenance is also safe to
/// revisit: there is no user choice to preserve. A legacy row with a finish but
/// no provenance remains protected because that finish may have been chosen by
/// the user before provenance was recorded.
enum PokemonFinishReconciliation {
    static func repair(
        storedVariantID: String?,
        storedResolution: VariantResolution?,
        itemKind: CollectionItemKind,
        printRun: PokemonPrintRun?,
        card: IdentifiedCard
    ) -> ResolvedVariant? {
        guard card.game == .pokemon,
              itemKind == .rawCard,
              printRun == nil || printRun == .unlimited else {
            return nil
        }

        if let storedResolution {
            guard storedResolution.isAutomatic else { return nil }
        } else {
            guard storedVariantID == nil else { return nil }
        }
        guard !PokemonVariantRules.requiresPhysicalReview(
            cardID: card.providerID,
            variantID: storedVariantID
        ) else { return nil }

        let evidence = card.variantEvidence
        let currentEvidence = printRun == nil
            ? evidence
            : evidence.excludingFirstEditionPseudoFinish()
        guard currentEvidence.physicalCoverageVerified,
              case let .resolved(resolved) = VariantResolver.resolve(currentEvidence),
              let variant = resolved.variant,
              variant.id != storedVariantID else {
            return nil
        }
        return resolved
    }
}
