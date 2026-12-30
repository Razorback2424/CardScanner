import Foundation

enum GradedLookupBlocker: Equatable, Sendable {
    case unsupportedGame
    case missingCredentials
    case unresolvedFinish
    case incompleteSearch
    case unresolvedIdentity
}

enum ScannedGradedOutcome: Equatable, Sendable {
    case bound(GradedVariant)
    case cardNotTracked(GradedMarketCoverage)
    case noGradedListings(GradedMarketCoverage)
    case gradeNotTracked(GradedMarketCoverage)
    case blocked(GradedLookupBlocker)
    case unavailable

    var marketCoverage: GradedMarketCoverage? {
        switch self {
        case let .cardNotTracked(coverage),
             let .noGradedListings(coverage),
             let .gradeNotTracked(coverage):
            return coverage
        case .bound, .blocked, .unavailable:
            return nil
        }
    }
}

protocol ScannedGradedResolving: Sendable {
    func resolve(
        card: IdentifiedCard,
        slab: GradedSlabEvidence,
        pokemonPrintRun: PokemonPrintRun?
    ) async -> ScannedGradedOutcome
}

/// Keeps the resolver's credential gate, timeout, and response mapping
/// testable without keychain state or a live network transport.
protocol ScannedGradedLookupClient: Sendable {
    func lookup(
        identity: GradedCardIdentity,
        game: CardGame,
        companies: Set<GradingCompany>,
        grades: Set<String>,
        lane: JustTCGRequestLane
    ) async throws -> GradedVariantLookupResult
}

extension JustTCGV2GradedClient: ScannedGradedLookupClient {}

/// Bounded interactive lookup used by the camera surface. A slow or absent
/// vendor response degrades to an unbound slab; it never blocks the card from
/// being added and it never turns a raw quote into a graded quote.
struct ScannedGradedResolver: ScannedGradedResolving, Sendable {
    private struct TimeoutError: Error {}

    private let client: any ScannedGradedLookupClient
    private let timeout: Duration
    private let timeoutRetryCount: Int
    private let credentialsAvailable: Bool?
    private let gameRegistry: CardGameRegistry

    init(
        client: any ScannedGradedLookupClient = JustTCGV2GradedClient(transport: .shared,
            magicCardLoader: JustTCGV2GradedClient.loadMagicCard),
        timeout: Duration = .seconds(60),
        timeoutRetryCount: Int = 1,
        credentialsAvailable: Bool? = nil,
        gameRegistry: CardGameRegistry = .standard
    ) {
        self.client = client
        self.timeout = timeout
        self.timeoutRetryCount = max(0, timeoutRetryCount)
        self.credentialsAvailable = credentialsAvailable
        self.gameRegistry = gameRegistry
    }

    func resolve(
        card: IdentifiedCard,
        slab: GradedSlabEvidence,
        pokemonPrintRun: PokemonPrintRun?
    ) async -> ScannedGradedOutcome {
        guard gameRegistry.supports(card.game, .gradedPricing) else { return .blocked(.unsupportedGame) }
        guard let hasCredentials = credentialsAvailable ?? PriceVendorCredentials.keyPresence else { return .unavailable }
        guard hasCredentials else { return .blocked(.missingCredentials) }
        let knownRun = pokemonPrintRun ?? slab.printedPrintRun
        let physicalChoices = card.variantEvidence.catalogVariants.filter {
            !(card.game == .pokemon && knownRun != nil && $0 == .firstEdition)
        }
        let finishes = Set(physicalChoices)
        guard let finish = slab.printedFinish ?? (finishes.count == 1 ? finishes.first : nil) else {
            // Missing sales for another physical finish do not identify the
            // slab in front of the camera. Keep it unbound until confirmed.
            return .blocked(.unresolvedFinish)
        }

        // The timeout task is created here, after catalog/label resolution has
        // completed. This covers the cold set-directory request plus the card
        // request at the transport's 25-second timeout and the shared pacer's
        // spacing. The resolver runs after save, so this does not hold scanning.
        let identity = GradedCardIdentity(card, pokemonPrintRun: knownRun, finish: finish)
        for attempt in 0...timeoutRetryCount {
            do {
                let result = try await withThrowingTaskGroup(of: GradedVariantLookupResult.self) { group in
                    group.addTask {
                        try await client.lookup(
                            identity: identity,
                            game: card.game,
                            companies: [],
                            grades: [],
                            lane: .interactive
                        )
                    }
                    group.addTask {
                        try await Task.sleep(for: timeout)
                        throw TimeoutError()
                    }
                    defer { group.cancelAll() }
                    return try await group.next()!
                }

                switch result {
                case let .matched(variants):
                    guard let exact = Self.matchingVariant(in: variants, for: slab, finish: finish, printRun: knownRun,
                        isJapanese: identity.vendorGame(for: card.game) == .pokemonJapan, catalogID: identity.catalogID) else {
                        return .gradeNotTracked(GradedMarketCoverage(
                            status: .gradeNotListed,
                            variants: variants,
                            targetCompany: slab.company,
                            targetGrade: slab.grade
                        ))
                    }
                    return .bound(exact)
                case .cardFoundWithoutGradedVariants:
                    return .noGradedListings(GradedMarketCoverage(status: .noGradedListings))
                case .noProductMatch:
                    return .cardNotTracked(GradedMarketCoverage(status: .cardNotTracked))
                case .incompleteSearch:
                    return .blocked(.incompleteSearch)
                case .localIdentityUnresolved:
                    return .blocked(.unresolvedIdentity)
                }
            } catch is CancellationError {
                return .unavailable
            } catch is TimeoutError {
                guard attempt < timeoutRetryCount, !Task.isCancelled else { return .unavailable }
                // A retry gets a fresh place in the shared pacer. The caller
                // runs this resolver in a post-save task, so waiting here does
                // not delay scanner recognition or collection persistence.
                continue
            } catch let error as URLError where error.code == .timedOut {
                guard attempt < timeoutRetryCount, !Task.isCancelled else { return .unavailable }
                continue
            } catch {
                return .unavailable
            }
        }
        return .unavailable
    }

    /// Match the stable grader/grade/qualifier axis first, then require the
    /// vendor label to agree. A unique unlabeled vendor variant can cover an
    /// ordinary descriptive grade, never a premium or unknown designation.
    static func matchingVariant(
        in variants: [GradedVariant],
        for slab: GradedSlabEvidence,
        finish: PhysicalVariant? = nil,
        printRun: PokemonPrintRun? = nil,
        isJapanese: Bool = false,
        boundVariantID: String? = nil,
        catalogID: String? = nil
    ) -> GradedVariant? {
        let knownFinish = finish ?? slab.printedFinish
        // An existing exact listing handle can be refreshed. A unique market
        // lane cannot establish a new binding without physical finish evidence.
        guard knownFinish != nil || boundVariantID != nil else { return nil }
        let candidates = variants.filter { variant in
            (boundVariantID.map { $0 == variant.id } ?? true)
                && GradedCardIdentity.matchesLanguage(variant.language, isJapanese: isJapanese)
                && (knownFinish.map {
                    GradedCardIdentity.matchesFinish($0, printing: variant.printing, printRun: printRun ?? slab.printedPrintRun,
                        isJapanese: isJapanese, language: variant.language,
                        catalogID: catalogID, verifiedProductID: variant.verifiedProductID)
                } ?? (variant.printing != nil))
                && ((printRun ?? slab.printedPrintRun).map {
                    ProductEdition.from($0).admits(printing: variant.printing ?? "")
                } ?? true)
                && variant.company == slab.company
                && normalized(variant.grade.value) == normalized(slab.grade.value)
                && normalized(variant.grade.qualifier) == normalized(slab.grade.qualifier)
        }
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1,
           isBlackLabel(candidates[0].grade.label),
           !isBlackLabel(slab.grade.label) {
            return nil
        }

        let scannedLabel = normalizedLabel(slab.grade.label)
        let exactLabelMatches = candidates.filter {
            normalizedLabel($0.grade.label) == scannedLabel
        }
        if exactLabelMatches.count == 1 { return exactLabelMatches[0] }
        if exactLabelMatches.count > 1 { return nil }

        let ordinaryLabels: Set<String> = ["GEM MINT", "MINT", "MINT+", "NM MT", "NM", "EX MT", "EX", "VG EX", "VG", "GOOD", "FAIR", "POOR"]
        if scannedLabel == nil {
            let ordinary = candidates.filter { normalizedLabel($0.grade.label).map(ordinaryLabels.contains) ?? true }
            return ordinary.count == 1 ? ordinary[0] : nil
        }
        guard scannedLabel == nil || ordinaryLabels.contains(scannedLabel!) else { return nil }
        let unlabeled = candidates.filter { $0.grade.label == nil }
        guard unlabeled.count == 1 else { return nil }
        return unlabeled[0]
    }

    private static let spelledOutGrades = [
        "NEAR MINT": "NM", "EX NM": "EX MT", "EXCELLENT": "EX",
        "VERY GOOD": "VG", "FR": "FAIR", "PR": "POOR"
    ]

    private static func normalizedLabel(_ value: String?) -> String? {
        guard let value else { return nil }
        let tokens = value.uppercased()
            .split { !$0.isLetter && !$0.isNumber && $0 != "+" }
            .map(String.init)
        guard !tokens.isEmpty else { return nil }
        var label = tokens.joined(separator: " ")
        label = label.replacingOccurrences(of: "GEM MT", with: "GEM MINT")
        label = label.replacingOccurrences(of: "NM MINT", with: "NM MT")
        label = label.replacingOccurrences(of: "EX MINT", with: "EX MT")
        label = label.replacingOccurrences(of: "VG EXCELLENT", with: "VG EX")
        label = label.replacingOccurrences(of: "MINT PLUS", with: "MINT+")
        label = label.replacingOccurrences(of: "MINT +", with: "MINT+")
        return spelledOutGrades[label] ?? label
    }

    private static func isBlackLabel(_ value: String?) -> Bool {
        normalizedLabel(value) == "BLACK LABEL"
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let number = Double(trimmed), number.isFinite {
            if number == number.rounded(), let integer = Int(exactly: number) {
                return String(integer)
            }
            return String(number)
        }
        return trimmed.uppercased()
    }
}
