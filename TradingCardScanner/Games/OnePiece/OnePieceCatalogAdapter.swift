import Foundation
import OnePieceCatalogCore

struct OnePieceCatalogAdapter: GameCatalogAdapter {
    let registry: OnePieceCatalogRegistry
    var game: CardGame { .onePiece }
    var generation: String { registry.generation }

    private static let printedRarities: [String: String] = {
        guard let url = Bundle.main.url(forResource: "one-piece-printing-rarities", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let rarities = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return rarities
    }()

    func printingLabels(for id: UUID) -> (rarity: String?, artworkTreatment: String?) {
        guard let printing = registry.printingByID[id] else { return (nil, nil) }
        let code = Self.printedRarities[id.uuidString.lowercased()]
        let rarity: String?
        switch code {
        case "C": rarity = "Common"
        case "UC": rarity = "Uncommon"
        case "R": rarity = "Rare"
        case "SR": rarity = "Super Rare"
        case "SEC": rarity = "Secret Rare"
        case "L": rarity = "Leader"
        case "P": rarity = "Promo"
        case "SP CARD": rarity = "Special Card"
        case "TR": rarity = "Treasure Rare"
        default: rarity = code
        }
        let treatment = Self.displayTreatment(for: printing)
        let artworkTreatment: String?
        switch treatment {
        case "Standard artwork": artworkTreatment = nil
        case "Alternate artwork": artworkTreatment = "Alt Art"
        default: artworkTreatment = printing.canonicalCardID == "one-piece:en:OP18-093"
            || treatment?.localizedCaseInsensitiveContains("artwork") == true ? treatment : nil
        }
        return (rarity, artworkTreatment)
    }

    static func displayTreatment(for printing: OnePiecePhysicalPrinting) -> String? {
        // Use the artwork label in selection while retaining the published printing identity.
        if printing.canonicalCardID == "one-piece:en:OP18-093",
           printing.sourceAliases.contains(where: { $0.provider == "tcgplayer" && $0.sourceID == "733000" }) {
            return "Terrifies the Children"
        }
        return printing.treatment
    }

    func resolution(forPrintingID id: UUID) throws -> CardCatalog.CatalogResolution {
        guard let printing = registry.printingByID[id], printing.status == .verified,
              printing.language == "en",
              let canonical = registry.canonicalByID[printing.canonicalCardID] else {
            throw CatalogLookupError.invalidPrintingChoice
        }
        return try resolution(for: printing, canonical: canonical)
    }

    func browseDetails(forPrintingID id: UUID, set: CatalogSet) throws -> CatalogCardDetails {
        guard let printing = registry.printingByID[id], printing.isBrowsableInEnglish,
              let canonical = registry.canonicalByID[printing.canonicalCardID] else {
            throw CatalogLookupError.invalidPrintingChoice
        }
        let resolved = try resolution(for: printing, canonical: canonical)
        return .init(card: resolved.card, set: set, retrievedAt: resolved.retrievedAt,
            collectionWriteUnavailableReason: printing.status == .verified ? nil
                : registry.knownUnpricedPrintingIDs.contains(printing.id)
                    ? "TCGplayer hasn't recorded a sale of this printing, so its finish isn't confirmed yet. You can add it once it is."
                    : registry.knownNoPhotoPrintingIDs.contains(printing.id)
                        ? "TCGplayer lists this printing without a photo, so its art isn't confirmed yet. You can add it once it is."
                        : "This printing needs review before it can be added.")
    }

    func validateVariantCorrection(printingID: String, variantID: String?) throws {
        guard let id = UUID(uuidString: printingID), id.uuidString.lowercased() == printingID else {
            throw CatalogLookupError.invalidPrintingChoice
        }
        let resolved = try resolution(forPrintingID: id)
        guard let variantID,
              resolved.card.variantEvidence.catalogVariants.contains(where: { $0.id == variantID }) else {
            throw CatalogLookupError.invalidPrintingChoice
        }
    }

    func validateBrowseAcquisition(printingID: String, variantID: String?) throws {
        try validateVariantCorrection(printingID: printingID, variantID: variantID)
    }

    func identifierForRetry(_ identifier: ScanIdentifier) throws -> ScanIdentifier {
        _ = try validatedFields(for: identifier)
        return try .init(game: game, namespace: identifier.namespace, fields: identifier.fields,
            displayIdentifier: identifier.displayIdentifier, suppressionIdentity: identifier.suppressionIdentity,
            catalogGeneration: generation)
    }

    /// The same payload contract applies to live evidence and persisted retries.
    /// Rebasing only changes the generation; it cannot reinterpret future fields
    /// or repair an inconsistent language/suppression identity silently.
    private func validatedFields(for identifier: ScanIdentifier) throws -> [String: String] {
        let fields = Dictionary(uniqueKeysWithValues: identifier.fields.map { ($0.key, $0.value) })
        guard identifier.game == game, identifier.namespace == "numbered-card",
              Set(fields.keys).isSubset(of: ["number", "language", "languageConfirmation"]),
              let number = fields["number"], OnePieceTextNormalization.printedNumber(number) == number,
              fields["language"] == nil || fields["language"] == "unknown" || fields["language"] == "en",
              fields["languageConfirmation"] == nil || fields["languageConfirmation"] == "unconfirmed"
                || fields["languageConfirmation"] == "user-confirmed",
              fields["languageConfirmation"] != "user-confirmed" || fields["language"] == "en",
              identifier.suppressionIdentity == "number:\(number)" else {
            throw CatalogLookupError.invalidAdapterOutcome
        }
        return fields
    }

    func lookup(_ identifier: ScanIdentifier) async throws -> CatalogLookupOutcome {
        try lookupCurrent(identifier)
    }

    private func lookupCurrent(_ identifier: ScanIdentifier) throws -> CatalogLookupOutcome {
        let card = try canonical(for: identifier)
        guard let card else { return .catalogIncomplete(nil) }
        let summary = CanonicalCardSummary(id: card.id, game: game, name: card.name,
            printedIdentifier: card.printedNumber, language: card.language)
        let all = registry.printingsByCanonicalID[card.id] ?? []
        let eligible = all.filter { $0.status == .verified }
        guard !eligible.isEmpty else { return .catalogIncomplete(summary) }
        // A known provisional/conflicted sibling still makes number-only input
        // ambiguous. Filtering it out must not automatically select another
        // presentation (for example, P-001 winner versus participant).
        // Explicit selection remains available for the verified printing only.
        // Owner policy (2026-10-05): a sole certified printing resolves within
        // the English catalog like Pokémon/Magic, without a language tap.
        let automatic = registry.release.indexes.automaticCandidateIDsByCanonicalID[card.id]
        if eligible.count == 1, automatic == [eligible[0].id] {
            return .resolved(try resolution(for: eligible[0], canonical: card))
        }
        return .needsPrintingChoice(canonical: summary, candidates: eligible.map { candidate($0, canonical: card) })
    }

    func resolve(_ candidate: PhysicalPrintingCandidate, for identifier: ScanIdentifier) async throws -> CardCatalog.CatalogResolution {
        guard let card = try canonical(for: identifier), !identifier.needsOnePieceEnglishConfirmation,
              candidate.catalogGeneration == generation,
              let printingID = UUID(uuidString: candidate.id), let printing = registry.printingByID[printingID],
              printing.status == .verified, printing.canonicalCardID == card.id,
              candidate == self.candidate(printing, canonical: card,
                includeAdditionalDetails: candidate.artworkID != nil || candidate.distinctionLabels != nil) else {
            throw CatalogLookupError.invalidPrintingChoice
        }
        return try resolution(for: printing, canonical: card)
    }

    func validateAcquisition(_ identifier: ScanIdentifier, printingID: String, automatic: Bool) async throws {
        try validateCurrentAcquisition(identifier, printingID: printingID, automatic: automatic)
    }

    /// Called synchronously while the collection serializer also excludes
    /// catalog authority publication. Rebase evidence, never a printing guess.
    func validateAcquisition(_ candidate: CollectionCommitCandidate) throws {
        try Task.checkCancellation()
        let identifier = try identifierForRetry(candidate.acquisitionIdentifier)
        try validateCurrentAcquisition(identifier, printingID: candidate.card.physicalPrintingID,
            automatic: candidate.identityResolution != .userSelectedPrinting)
        guard let id = UUID(uuidString: candidate.card.physicalPrintingID) else {
            throw CatalogLookupError.invalidPrintingChoice
        }
        let current = try resolution(forPrintingID: id).card
        guard candidate.card.game == game, candidate.subject.slab == nil,
              current.canonicalCardID == candidate.card.canonicalCardID,
              let selected = candidate.resolved.variant,
              current.variantEvidence.catalogVariants.contains(where: { $0.id == selected.id }) else {
            throw CatalogLookupError.invalidPrintingChoice
        }
    }

    private func validateCurrentAcquisition(_ identifier: ScanIdentifier, printingID: String, automatic: Bool) throws {
        // Only an explicit picker choice carries the English confirmation; an
        // automatic save is authorized by the lookup recheck below instead.
        guard let canonical = try canonical(for: identifier),
              automatic || !identifier.needsOnePieceEnglishConfirmation,
              let id = UUID(uuidString: printingID), id.uuidString.lowercased() == printingID,
              let printing = registry.printingByID[id], printing.canonicalCardID == canonical.id,
              printing.language == "en", printing.status == .verified else {
            throw CatalogLookupError.invalidPrintingChoice
        }
        // Recheck the same decision used by lookup. An automatic save cannot
        // bypass a family picker, including after additive catalog activation.
        if automatic {
            guard case let .resolved(resolution) = try lookupCurrent(identifier),
                  resolution.card.providerID == printingID else {
                throw CatalogLookupError.invalidPrintingChoice
            }
        }
    }

    private func canonical(for identifier: ScanIdentifier) throws -> OnePieceCanonicalCard? {
        guard identifier.catalogGeneration == generation else {
            throw CatalogLookupError.staleCatalog
        }
        let fields = try validatedFields(for: identifier)
        return fields["number"].flatMap { registry.canonicalByPrintedNumber[$0] }
    }

    private func candidate(_ printing: OnePiecePhysicalPrinting, canonical: OnePieceCanonicalCard,
                           includeAdditionalDetails: Bool = true) -> PhysicalPrintingCandidate {
        let product = printing.releaseID.flatMap { registry.productsByID[$0] }
        return .init(id: printing.id.uuidString.lowercased(), game: game, canonicalCardID: canonical.id,
            language: printing.language, catalogGeneration: generation, name: canonical.name,
            printedIdentifier: canonical.printedNumber,
            releaseLabel: ["English", product?.label].compactMap { $0 }.joined(separator: " · "),
            treatmentLabel: Self.displayTreatment(for: printing), distributionLabel: [printing.distributionLabel, printing.stamp].compactMap { $0 }.joined(separator: " · "),
            releaseDate: product?.releaseDate.flatMap(OnePieceTextNormalization.releaseDate),
            thumbnailURL: registry.artworkURLByID[printing.artworkID],
            artworkID: includeAdditionalDetails ? printing.artworkID.uuidString.lowercased() : nil,
            distinctionLabels: includeAdditionalDetails ? [
                printing.region.map { "Region: \($0)" },
                printing.blockText.map { "Block: \($0)" },
                printing.copyrightText.map { "Copyright: \($0)" }
            ].compactMap { $0 } : nil)
    }

    private func resolution(for printing: OnePiecePhysicalPrinting, canonical: OnePieceCanonicalCard) throws -> CardCatalog.CatalogResolution {
        let product = printing.releaseID.flatMap { registry.productsByID[$0] }
        let image = registry.artworkURLByID[printing.artworkID]
        let verified = printing.status == .verified
        let labels = printingLabels(for: printing.id)
        let card = try ResolvedCatalogCard(game: game, physicalPrintingID: printing.id.uuidString.lowercased(),
            canonicalCardID: canonical.id, language: printing.language, name: canonical.name,
            setName: product?.label ?? printing.distributionLabel ?? "One Piece", setCode: OnePieceTextNormalization.prefix(of: canonical.printedNumber) ?? "",
            cardNumber: canonical.printedNumber, printedIdentifier: canonical.printedNumber,
            rarity: labels.rarity, artworkTreatment: labels.artworkTreatment,
            displayImageURL: image, thumbnailImageURL: image,
            setReleaseOrder: product?.releaseDate.flatMap(OnePieceTextNormalization.releaseDate)
                .map { Int($0.timeIntervalSince1970 / 86_400) } ?? 0,
            variantEvidence: .init(game: game, setID: printing.releaseID ?? "one-piece-distribution",
                cardNumber: canonical.printedNumber, catalogVariants: verified ? printing.supportedVariantIDs.compactMap { id in
                    registry.variantsByID[id].map { PhysicalVariant(id: $0.id, label: $0.label) }
                } : [], physicalCoverageVerified: verified),
            marketProductIDsByVariant: Dictionary(uniqueKeysWithValues: Dictionary(grouping: printing.marketMappings
                .filter { verified && $0.status == .exact && $0.provider == "tcgplayer" && $0.market == "us"
                    && $0.currency == "USD" && $0.condition == "aggregate"
                    && Int($0.productID).map({ $0 > 0 }) == true
                    && printing.supportedVariantIDs.contains($0.variantID) }, by: \.variantID)
                .compactMap { variant, mappings in
                    mappings.count == 1 ? (variant, mappings[0].productID) : nil
                }))
        return .init(card, retrievedAt: registry.retrievedAt, path: .cacheHit)
    }

}
