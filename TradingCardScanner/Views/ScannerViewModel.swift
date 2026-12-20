import Combine
import Foundation
import OSLog
import SwiftData
import UIKit

extension ScanIdentifier {
    /// Modern and Magic receipts keep their existing catalog-formatted text.
    /// Historical subsets retain the denominator actually printed on the card,
    /// which cannot be reconstructed from the containing set's official count.
    func scannerDisplayIdentifier(for card: IdentifiedCard) -> String {
        if case .pokemonHistorical = self.legacyIdentity { return displayIdentifier }
        return card.identifier
    }
}

enum ScanPurpose: String, CaseIterable, Identifiable, Hashable, Sendable {
    case collection
    case priceCheck
    case tradeAnalyzer

    var id: String { rawValue }
    var title: String {
        switch self {
        case .collection: "Collection"
        case .priceCheck: "Price Check"
        case .tradeAnalyzer: "Trade Analyzer"
        }
    }
    /// What choosing this mode actually does. Shown where the choice is made
    /// rather than permanently on the camera: it is the thing you need at the
    /// moment of deciding, and noise once you are scanning.
    var statusText: String {
        switch self {
        case .collection: "Scans are added automatically"
        case .priceCheck: "Value only · Nothing is added"
        case .tradeAnalyzer: "Compare both sides of a trade"
        }
    }
    var symbolName: String {
        switch self {
        case .collection: "rectangle.stack.badge.plus"
        case .priceCheck: "tag"
        case .tradeAnalyzer: "arrow.left.arrow.right"
        }
    }
}

/// Recognition may run only while the scanner is actually visible and the
/// app can present its result. Keeping these conditions together prevents a
/// lifecycle callback from restarting OCR behind a sheet or while another tab
/// owns the foreground.
struct ScannerRecognitionEligibility: Equatable {
    var isSceneActive = true
    var isScannerVisible = false
    var isBlockedByPresentation = false
    var isCameraInterrupted = false

    var allowsRecognition: Bool {
        isSceneActive &&
        isScannerVisible &&
        !isBlockedByPresentation &&
        !isCameraInterrupted
    }
}

/// Lifecycle identity captured by `CardScanner` on the same serial queue as
/// the confirmation frame. Callbacks must match the active lifecycle and
/// draft, and carry the side selected at capture through later side changes.
struct ScannerConfirmationToken: Equatable, Sendable {
    let sessionID: UUID
    let generation: Int
    let purpose: ScanPurpose
    let subjectMode: ScanSubjectMode
    let visibilityEpoch: UUID
    var tradeDestination: TradeScanDestination? = nil

    func accepts(_ captured: Self) -> Bool {
        sessionID == captured.sessionID && generation == captured.generation
            && purpose == captured.purpose && subjectMode == captured.subjectMode
            && visibilityEpoch == captured.visibilityEpoch
            && tradeDestination?.draftID == captured.tradeDestination?.draftID
    }
}

/// A scanner-domain encounter. Its id is created by `CardScanner` at the exact
/// frame that produced a confirmed OCR observation; generation is only for
/// invalidating asynchronous identification work.
struct ScanEncounter: Identifiable, Equatable, Sendable {
    let encounterID: UUID
    let subject: ScanSubject
    let generation: Int
    let heldRepeatAuthorizationID: UUID?

    var id: UUID { encounterID }
    var identifier: ScanIdentifier { subject.identifier }
}

/// Immutable intent attached at confirmation time. A completion may route only
/// according to this captured value, never according to the picker later shown.
struct ScanRequest: Identifiable, Equatable {
    let id: UUID
    let subject: ScanSubject
    let purpose: ScanPurpose
    let generation: Int
    let encounterID: UUID
    let heldRepeatAuthorizationID: UUID?
    let unresolvedScanID: UUID?
    let catalogSelectionIdentifier: ScanIdentifier?
    let tradeDestination: TradeScanDestination?

    var identifier: ScanIdentifier { subject.identifier }
    var acquisitionIdentifier: ScanIdentifier { catalogSelectionIdentifier ?? identifier }

    func acquiring(_ identifier: ScanIdentifier) -> Self {
        .init(id: id, subject: subject, purpose: purpose, generation: generation, encounterID: encounterID,
            heldRepeatAuthorizationID: heldRepeatAuthorizationID, unresolvedScanID: unresolvedScanID,
            catalogSelectionIdentifier: identifier == self.identifier ? nil : identifier, tradeDestination: tradeDestination)
    }

    func confirmingPrintingEnglish() throws -> Self {
        let confirmed = try identifier.game == .onePiece
            ? identifier.confirmingOnePieceEnglish() : identifier.confirmingMagicEnglish()
        return .init(id: id, subject: .init(identifier: confirmed, slab: subject.slab,
              inferredNameReadings: subject.inferredNameReadings, printedEdition: subject.printedEdition), purpose: purpose, generation: generation,
              encounterID: encounterID, heldRepeatAuthorizationID: heldRepeatAuthorizationID, unresolvedScanID: unresolvedScanID,
              catalogSelectionIdentifier: catalogSelectionIdentifier, tradeDestination: tradeDestination)
    }

    init(
        id: UUID = UUID(),
        subject: ScanSubject,
        purpose: ScanPurpose,
        generation: Int,
        encounterID: UUID = UUID(),
        heldRepeatAuthorizationID: UUID? = nil,
        unresolvedScanID: UUID? = nil,
        catalogSelectionIdentifier: ScanIdentifier? = nil,
        tradeDestination: TradeScanDestination? = nil
    ) {
        self.id = id
        self.subject = subject
        self.purpose = purpose
        self.generation = generation
        self.encounterID = encounterID
        self.heldRepeatAuthorizationID = heldRepeatAuthorizationID
        self.unresolvedScanID = unresolvedScanID
        self.catalogSelectionIdentifier = catalogSelectionIdentifier
        self.tradeDestination = tradeDestination
    }

}

struct ResolvedScan {
    let request: ScanRequest
    let card: IdentifiedCard
    let resolved: ResolvedVariant
    let identityResolution: IdentityResolution
    let pokemonPrintRun: PokemonPrintRun?
    let options: [PhysicalVariant]
    let catalogRetrievedAt: Date
    var gradedOutcome: ScannedGradedOutcome?

    init(
        request: ScanRequest,
        card: IdentifiedCard,
        resolved: ResolvedVariant,
        identityResolution: IdentityResolution = .printedIdentifier,
        pokemonPrintRun: PokemonPrintRun?,
        options: [PhysicalVariant],
        catalogRetrievedAt: Date = .now,
        gradedOutcome: ScannedGradedOutcome? = nil
    ) {
        self.request = request
        self.card = card
        self.resolved = resolved
        self.identityResolution = identityResolution
        self.pokemonPrintRun = pokemonPrintRun
        self.options = options
        self.catalogRetrievedAt = catalogRetrievedAt
        self.gradedOutcome = gradedOutcome
    }
}

/// The fully resolved value that may be detached from generation-owned work.
/// Once constructed, collection routing and duplicate confirmation no longer
/// depend on an identification task or its generation.
struct CollectionCommitCandidate: Sendable {
    let requestID: UUID
    let unresolvedScanID: UUID?
    let subject: ScanSubject
    let acquisitionIdentifier: ScanIdentifier
    let card: IdentifiedCard
    let resolved: ResolvedVariant
    let identityResolution: IdentityResolution
    let pokemonPrintRun: PokemonPrintRun?
    let options: [PhysicalVariant]
    let price: PriceLookup
    let catalogRetrievedAt: Date
    let encounterID: UUID
    let heldRepeatAuthorizationID: UUID?
    let gradedOutcome: ScannedGradedOutcome?

    var identifier: ScanIdentifier { subject.identifier }

    init(resolvedScan: ResolvedScan) {
        requestID = resolvedScan.request.id
        unresolvedScanID = resolvedScan.request.unresolvedScanID
        subject = resolvedScan.request.subject
        acquisitionIdentifier = resolvedScan.request.acquisitionIdentifier
        card = resolvedScan.card
        resolved = resolvedScan.resolved
        identityResolution = resolvedScan.identityResolution
        pokemonPrintRun = resolvedScan.pokemonPrintRun
        options = resolvedScan.options
        if resolvedScan.request.subject.slab != nil {
            switch resolvedScan.gradedOutcome {
            case let .bound(variant):
                if let amount = variant.marketPriceUSD {
                    price = .price(
                        NormalizedPrice(
                            unitMarketPriceUSD: amount,
                            currencyCode: "USD",
                            source: .justTCG,
                            sourceVariantID: variant.id,
                            sourceUpdatedAt: variant.updatedAt,
                            fetchedAt: resolvedScan.catalogRetrievedAt
                        )
                    )
                } else {
                    price = .unavailable(.justTCG)
                }
            case .cardNotTracked, .noGradedListings, .gradeNotTracked,
                 .blocked, .unavailable, .none:
                price = .unavailable(.justTCG)
            }
        } else {
            price = CardPricing.price(
                for: resolvedScan.card,
                variant: resolvedScan.resolved.variant,
                magicTreatments: resolvedScan.card.magicTreatments(for: resolvedScan.resolved.variant),
                pokemonPrintRun: resolvedScan.pokemonPrintRun,
                at: resolvedScan.catalogRetrievedAt
            )
        }
        catalogRetrievedAt = resolvedScan.catalogRetrievedAt
        encounterID = resolvedScan.request.encounterID
        heldRepeatAuthorizationID = resolvedScan.request.heldRepeatAuthorizationID
        gradedOutcome = resolvedScan.gradedOutcome
    }

    var identity: ConsecutiveScanIdentity {
        ConsecutiveScanIdentity(card: card, subject: subject)
    }

    var duplicateDisplayLabel: String {
        if let slab = subject.slab {
            return slab.grade.display(company: slab.company)
        }
        return card.finishAndTreatmentDisplayLabel(for: resolved.variant)
    }

    var isGradedPricePending: Bool {
        guard subject.slab != nil else { return false }
        if case .bound = gradedOutcome { return false }
        return true
    }

    private init(
        requestID: UUID,
        unresolvedScanID: UUID? = nil,
        subject: ScanSubject,
        acquisitionIdentifier: ScanIdentifier? = nil,
        card: IdentifiedCard,
        resolved: ResolvedVariant,
        identityResolution: IdentityResolution,
        pokemonPrintRun: PokemonPrintRun?,
        options: [PhysicalVariant],
        price: PriceLookup,
        catalogRetrievedAt: Date,
        encounterID: UUID,
        heldRepeatAuthorizationID: UUID?,
        gradedOutcome: ScannedGradedOutcome?
    ) {
        self.requestID = requestID
        self.unresolvedScanID = unresolvedScanID
        self.subject = subject
        self.acquisitionIdentifier = acquisitionIdentifier ?? subject.identifier
        self.card = card
        self.resolved = resolved
        self.identityResolution = identityResolution
        self.pokemonPrintRun = pokemonPrintRun
        self.options = options
        self.price = price
        self.catalogRetrievedAt = catalogRetrievedAt
        self.encounterID = encounterID
        self.heldRepeatAuthorizationID = heldRepeatAuthorizationID
        self.gradedOutcome = gradedOutcome
    }
}

struct ConsecutiveScanIdentity: Equatable, Hashable, Sendable {
    /// `IdentifiedCard.id` intentionally excludes finish and Pokémon print-run
    /// selection. Those are physical variant details, while this key answers
    /// whether the resolved card printing is the same card encounter.
    let canonicalID: String
    /// Grading is a physical-object axis, not a catalog-card axis. Keep it in
    /// the consecutive-session identity so PSA 10 and PSA 9 are not treated as
    /// the same already-committed presentation.
    let slabSuppressionFragment: String?
    private let slabEvidence: GradedSlabEvidence?

    init(card: IdentifiedCard, subject: ScanSubject? = nil) {
        canonicalID = card.id
        slabSuppressionFragment = subject?.slab?.suppressionFragment
        slabEvidence = subject?.slab
    }

    init(canonicalID: String, slabSuppressionFragment: String? = nil) {
        self.canonicalID = canonicalID
        self.slabSuppressionFragment = slabSuppressionFragment
        slabEvidence = nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.canonicalID == rhs.canonicalID
            && lhs.slabSuppressionFragment == rhs.slabSuppressionFragment
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(canonicalID)
        hasher.combine(slabSuppressionFragment)
    }

    func matchesForDuplicateSuppression(_ other: Self) -> Bool {
        guard canonicalID == other.canonicalID else { return false }
        if self == other { return true }
        guard let slabEvidence, let otherSlab = other.slabEvidence else { return false }
        return slabEvidence.matchesKnownIdentity(of: otherSlab)
    }
}

enum DuplicateEvidence: Equatable, Sendable {
    /// A filed prompt remains a request for a fresh explicit ownership tap.
    case needsAttention(rowID: UUID)
    case spatialExit(SpatialResetProof)
}

enum CollectionCandidateRoutingDecision: Equatable {
    case automatic
    case duplicate(DuplicateEvidence)
    case suppress
}

/// Pure identity/evidence policy. Persistence and UI ownership stay in the
/// view model, while this rule can be exercised with a fake clock and values in
/// tests without a camera, catalog, or collection store.
enum CollectionCandidateRoutingPolicy {
    static func decision(
        for identity: ConsecutiveScanIdentity,
        previous: CommittedSessionScan?,
        history: [CommittedSessionScan] = [],
        proofs: [SpatialResetProof]
    ) -> CollectionCandidateRoutingDecision {
        // Guard consecutive reads of the same card. Once a different card has
        // committed, returning to an earlier identity is a normal additional
        // copy, even if spatial proof for that older presentation still exists.
        guard let previous = history.last ?? previous,
              previous.identity.matchesForDuplicateSuppression(identity) else {
            return .automatic
        }

        if let proof = proofs.first(where: { proof in
            if let presentationToken = proof.presentationToken {
                return presentationToken == previous.presentationToken
            }
            return proof.encounterID == previous.encounterID
        }) {
            return .duplicate(.spatialExit(proof))
        }

        return .suppress
    }
}

/// The held-card offer is allowed to name a committed presentation, but it may
/// not become actionable for an encounter that has not committed yet. This keeps
/// the prompt from racing the identification that makes it meaningful.
struct HeldDuplicatePublicationHistoryEntry: Equatable, Sendable {
    let committed: CommittedSessionScan
    let suppressionKey: ScanSuppressionKey
}

enum HeldDuplicateOfferPublicationDecision: Equatable {
    case deferUntilCommit
    case publish(previous: HeldDuplicatePublicationHistoryEntry)
    case suppress
}

/// Pure publication policy for the latch's nonblocking duplicate affordance.
/// Persistence acknowledgement is represented by an entry for the current
/// encounter; the caller still owns the UI offer and the actual commit.
enum HeldDuplicateOfferPublicationPolicy {
    static func decision(
        for suppressionKey: ScanSuppressionKey,
        encounterID: UUID,
        history: [HeldDuplicatePublicationHistoryEntry]
    ) -> HeldDuplicateOfferPublicationDecision {
        // A same-key historical commit is not enough to make the current
        // encounter actionable. The card that owns this latch signal must have
        // committed first; otherwise the prompt can race its own identification.
        guard let current = history.last(where: { $0.committed.encounterID == encounterID }) else {
            return .deferUntilCommit
        }
        if current.suppressionKey == suppressionKey {
            return .publish(previous: current)
        }
        return .suppress
    }
}

/// Session-only committed history. It is separate from `recent` because recent
/// is a display rail and can be edited or replaced during review.
struct CommittedSessionScan: Identifiable, Equatable, Sendable {
    let id: RecentScan.ID
    let identity: ConsecutiveScanIdentity
    let presentationToken: UUID
    let encounterID: UUID
}

struct HeldDuplicateOffer: Identifiable, Equatable, Sendable {
    let offerID: UUID
    let previousScanID: RecentScan.ID
    let previousPresentationToken: UUID
    let encounterID: UUID
    let identity: ConsecutiveScanIdentity
    let suppressionKey: ScanSuppressionKey
    let cardName: String
    let printedIdentifier: String

    var id: UUID { offerID }
}

/// A graded scan may commit before the label gives a catalog-supported finish.
/// This is intentionally a banner-sized value, not a pending scan choice: the
/// camera keeps recognizing while the user decides whether to correct it.
struct PendingGradedVariantCorrection: Identifiable, Equatable, Sendable {
    let scanID: RecentScan.ID
    let card: IdentifiedCard
    let cardName: String
    let options: [PhysicalVariant]

    var id: UUID { scanID }

    static func == (lhs: PendingGradedVariantCorrection, rhs: PendingGradedVariantCorrection) -> Bool {
        lhs.scanID == rhs.scanID
            && lhs.cardName == rhs.cardName
            && lhs.options == rhs.options
    }
}

/// A raw card was committed normally, then the bounded post-commit label watch
/// found a complete slab label from that same encounter.
struct PendingSlabConversionOffer: Identifiable, Equatable, Sendable {
    let scanID: RecentScan.ID
    let evidence: GradedSlabEvidence
    let cardName: String

    var id: UUID { scanID }
    var gradeDescription: String { evidence.grade.display(company: evidence.company) }

    static func == (lhs: PendingSlabConversionOffer, rhs: PendingSlabConversionOffer) -> Bool {
        lhs.scanID == rhs.scanID && lhs.evidence == rhs.evidence && lhs.cardName == rhs.cardName
    }
}

private struct HeldRepeatAuthorizationState: Equatable {
    let authorization: HeldRepeatAuthorization
    let offer: HeldDuplicateOffer
    let wasConsumedByEncounter: Bool

    init(
        authorization: HeldRepeatAuthorization,
        offer: HeldDuplicateOffer,
        wasConsumedByEncounter: Bool = false
    ) {
        self.authorization = authorization
        self.offer = offer
        self.wasConsumedByEncounter = wasConsumedByEncounter
    }
}

private struct DeferredHeldDuplicateOffer: Equatable {
    let id = UUID()
    let subject: ScanSubject
    let encounterID: UUID

    var identifier: ScanIdentifier { subject.identifier }
}

struct PendingDuplicateConfirmation: Identifiable, Equatable {
    let promptID: UUID
    let candidate: CollectionCommitCandidate
    let encounterID: UUID
    let evidence: DuplicateEvidence
    let previousScanID: RecentScan.ID
    let previousPresentationToken: UUID
    let previousFinishLabel: String?

    var id: UUID { promptID }

    init(
        promptID: UUID = UUID(),
        candidate: CollectionCommitCandidate,
        evidence: DuplicateEvidence,
        previousScanID: RecentScan.ID,
        previousPresentationToken: UUID,
        previousFinishLabel: String?
    ) {
        self.promptID = promptID
        self.candidate = candidate
        encounterID = candidate.encounterID
        self.evidence = evidence
        self.previousScanID = previousScanID
        self.previousPresentationToken = previousPresentationToken
        self.previousFinishLabel = previousFinishLabel
    }

    static func == (lhs: PendingDuplicateConfirmation, rhs: PendingDuplicateConfirmation) -> Bool {
        lhs.promptID == rhs.promptID
    }
}

/// Evidence already consumed to open a finish picker for a possible repeat.
/// Choosing a finish is the one tap that confirms and adds the new copy.
struct PendingDuplicateChoiceContext: Equatable, Sendable {
    let evidence: DuplicateEvidence
    let previousScanID: RecentScan.ID
    let previousPresentationToken: UUID
    let previousFinishLabel: String?
}

private enum FinishChoiceDuplicatePreflight {
    case ordinary
    case suppress
    case duplicate(PendingDuplicateChoiceContext)
}

enum PriceCheckRefreshFeedback: Equatable {
    case updated
    case noNewerData
    case failed
}

struct PriceCheckResult: Identifiable {
    let id = UUID()
    let resolvedScan: ResolvedScan
    var quote: PriceLookup
    var checkedAt: Date
    var quoteState: PriceCheckQuoteState = .checking
    /// Presentation state only. The coordinator never starts work by itself so
    /// this flag lets the view model start exactly one refresh for this result.
    var shouldAutoRefresh = true
    var refreshFailed = false
    var isRefreshing = false
    var refreshFeedback: PriceCheckRefreshFeedback?
    var ownedPriceRetentionReason: OwnedPriceRetentionReason?
    var lastSuccessfulCheckAt: Date?
    /// Legacy/replayed evidence has a known retrieval time, not a known successful check.
    var checkTimeIsRetrievalEvidence = false
    /// A display-only price from data already on the device (see
    /// `GamePriceAdapter.offlineQuote`), dated by the provider's capture.
    /// Shown only while `quote` has no usable amount. It never becomes
    /// `quote`, so no refresh, reference write or ownership reconcile can
    /// save it.
    private(set) var onDevicePrice: NormalizedPrice?

    /// True while the headline amount comes from the on-device price.
    var showsOnDevicePrice: Bool { !hasUsableAmount && onDevicePrice != nil }

    /// Attaches an on-device price for display. Refused when the result
    /// already has a usable quote, or when this result's own check recorded
    /// a confirmed miss after the price's capture.
    @discardableResult
    mutating func showOnDevicePrice(_ price: NormalizedPrice) -> Bool {
        guard price.isUsableUSD, !hasUsableAmount, resolvedScan.request.subject.slab == nil else { return false }
        if quoteState == .noExactPrice || quoteState == .lastKnown(.noExactPrice), checkedAt > price.fetchedAt {
            return false
        }
        onDevicePrice = price
        return true
    }

    /// A live confirmed miss newer than the on-device capture is the more
    /// recent authority for this exact instrument.
    mutating func recordConfirmedMiss(at date: Date) {
        if let onDevicePrice, date > onDevicePrice.fetchedAt { self.onDevicePrice = nil }
    }

    var successfulQuoteState: PriceCheckQuoteState {
        guard hasUsableAmount else { return .checking }
        if display.state() == .stale { return .stale }
        return .current
    }

    mutating func completeRefresh(_ refreshed: PriceLookup, issue: PriceCheckRefreshIssue? = nil, at date: Date = .now) {
        let unchanged: Bool
        if case let .price(previous) = quote, case let .price(next) = refreshed {
            unchanged = previous.source == next.source
                && previous.sourceUpdatedAt == next.sourceUpdatedAt
                && previous.unitMarketPriceUSD == next.unitMarketPriceUSD
        } else { unchanged = false }
        quote = refreshed
        checkedAt = date
        lastSuccessfulCheckAt = date
        checkTimeIsRetrievalEvidence = false
        isRefreshing = false
        refreshFailed = issue != nil
        // The primary check succeeded; any fallback issue stays visible in
        // quoteState rather than hiding this completed check's result.
        refreshFeedback = unchanged ? .noNewerData : .updated
        quoteState = issue.map { .lastKnown($0) } ?? successfulQuoteState
    }

    /// Takes another result's evidence for the same exact instrument without
    /// changing this result's identity or its pending-check state.
    mutating func adoptEvidence(from other: PriceCheckResult) {
        quote = other.quote
        checkedAt = other.checkedAt
        quoteState = other.quoteState
        refreshFailed = other.refreshFailed
        lastSuccessfulCheckAt = other.lastSuccessfulCheckAt
        checkTimeIsRetrievalEvidence = other.checkTimeIsRetrievalEvidence
        onDevicePrice = other.onDevicePrice
        isRefreshing = false
    }

    mutating func recordFailedCheck(at date: Date = .now) {
        if hasUsableAmount, !checkTimeIsRetrievalEvidence {
            lastSuccessfulCheckAt = lastSuccessfulCheckAt ?? checkedAt
        }
        checkedAt = date
        refreshFeedback = .failed
        isRefreshing = false
        refreshFailed = true
    }

    var card: IdentifiedCard { resolvedScan.card }
    var resolved: ResolvedVariant { resolvedScan.resolved }
    var pokemonPrintRun: PokemonPrintRun? { resolvedScan.pokemonPrintRun }

    var hasUsableAmount: Bool {
        guard case let .price(price) = quote else { return false }
        return PortfolioPriceEligibility.participatesInPortfolioValue(
            amount: price.unitMarketPriceUSD,
            currencyCode: price.currencyCode
        )
    }

    /// Settings can only resolve the two fallback availability states. Keep the
    /// last-known variants in the same family so returning from Settings can
    /// retry without requiring the user to discover Refresh Price first.
    var isBlockedOnFallbackSettings: Bool {
        switch quoteState {
        case .fallbackDisabled, .fallbackUnconfigured,
             .lastKnown(.fallbackDisabled), .lastKnown(.fallbackUnconfigured):
            return true
        default:
            return false
        }
    }

    var display: PriceDisplay {
        if showsOnDevicePrice, let onDevicePrice {
            // Dated by the provider's capture, so its age shows as it is.
            return PriceDisplay(onDevicePrice)
        }
        switch quote {
        case let .price(price):
            return PriceDisplay(
                amount: price.isUsableUSD ? price.unitMarketPriceUSD : nil,
                currencyCode: "USD",
                source: price.source,
                sourceUpdatedAt: price.sourceUpdatedAt,
                fetchedAt: price.fetchedAt,
                lastCheckedAt: checkedAt,
                refreshFailed: refreshFailed
            )
        case let .unavailable(source):
            return PriceDisplay(
                source: source,
                fetchedAt: checkedAt,
                lastCheckedAt: checkedAt,
                refreshFailed: refreshFailed
            )
        }
    }
}

/// One card that made it into the collection during this session.
struct RecentScan: Identifiable, Equatable {
    let id: UUID
    let subject: ScanSubject
    let card: IdentifiedCard
    let resolved: ResolvedVariant
    let pokemonPrintRun: PokemonPrintRun?
    let catalogRetrievedAt: Date
    /// Every variant this printing could physically have been, kept so the same
    /// question can be re-asked later without another catalog round trip.
    let options: [PhysicalVariant]
    /// The unit quote captured from the same catalog response as the resolved
    /// finish. Keeping it on the session projection prevents the receipt from
    /// silently looking up (or borrowing) another finish's value.
    let price: PriceLookup
    let mutation: CollectionMutation
    let isGradedPricePending: Bool
    /// True only while the post-commit raw-price task is active.
    let isPricePending: Bool
    /// True once the collector swapped this scan for a different card. The
    /// subject still records what the scanner read; `card` is what was saved.
    let isIdentityReplaced: Bool
    /// A display-only price from data already on the device (see
    /// `GamePriceAdapter.offlineQuote`), shown while `price` has no usable
    /// amount. Never written to the collection and never counted in the
    /// session's known value.
    var onDevicePrice: NormalizedPrice?

    var identifier: ScanIdentifier { subject.identifier }

    /// The on-device price when it is the amount to show.
    var displayedOnDevicePrice: NormalizedPrice? {
        guard subject.slab == nil, price.usablePrice == nil else { return nil }
        return onDevicePrice
    }

    private func keepingOnDevicePrice(_ scan: RecentScan) -> RecentScan {
        var scan = scan
        scan.onDevicePrice = onDevicePrice
        return scan
    }

    var duplicateDisplayLabel: String {
        if let slab = subject.slab {
            return slab.grade.display(company: slab.company)
        }
        return card.finishAndTreatmentDisplayLabel(for: resolved.variant)
    }

    init(
        id: UUID = UUID(),
        subject: ScanSubject,
        card: IdentifiedCard,
        resolved: ResolvedVariant,
        pokemonPrintRun: PokemonPrintRun? = nil,
        catalogRetrievedAt: Date = .now,
        options: [PhysicalVariant],
        mutation: CollectionMutation,
        price: PriceLookup = .unavailable(nil),
        isGradedPricePending: Bool = false,
        isPricePending: Bool = false,
        isIdentityReplaced: Bool = false
    ) {
        self.id = id
        self.subject = subject
        self.card = card
        self.resolved = resolved
        self.pokemonPrintRun = pokemonPrintRun
        self.catalogRetrievedAt = catalogRetrievedAt
        self.options = options
        self.price = price
        self.mutation = mutation
        self.isGradedPricePending = isGradedPricePending
        self.isPricePending = isPricePending
        self.isIdentityReplaced = isIdentityReplaced
    }

    /// The set and number shown for this scan. After a swap the scanner's
    /// reading belongs to the wrong card, so the saved card's own is shown.
    var displayIdentifier: String {
        isIdentityReplaced ? card.identifier : subject.identifier.scannerDisplayIdentifier(for: card)
    }

    func updating(price: PriceLookup, isPricePending: Bool = false) -> RecentScan {
        keepingOnDevicePrice(RecentScan(
            id: id,
            subject: subject,
            card: card,
            resolved: resolved,
            pokemonPrintRun: pokemonPrintRun,
            catalogRetrievedAt: catalogRetrievedAt,
            options: options,
            mutation: mutation,
            price: price,
            isGradedPricePending: false,
            isPricePending: isPricePending,
            isIdentityReplaced: isIdentityReplaced
        ))
    }

    func updating(price: PriceLookup, isGradedPricePending: Bool) -> RecentScan {
        keepingOnDevicePrice(RecentScan(
            id: id,
            subject: subject,
            card: card,
            resolved: resolved,
            pokemonPrintRun: pokemonPrintRun,
            catalogRetrievedAt: catalogRetrievedAt,
            options: options,
            mutation: mutation,
            price: price,
            isGradedPricePending: isGradedPricePending,
            isIdentityReplaced: isIdentityReplaced
        ))
    }

    func updating(subject: ScanSubject, mutation: CollectionMutation) -> RecentScan {
        keepingOnDevicePrice(RecentScan(
            id: id,
            subject: subject,
            card: card,
            resolved: resolved,
            pokemonPrintRun: pokemonPrintRun,
            catalogRetrievedAt: catalogRetrievedAt,
            options: options,
            mutation: mutation,
            price: price,
            isGradedPricePending: isGradedPricePending,
            isPricePending: isPricePending,
            isIdentityReplaced: isIdentityReplaced
        ))
    }

    func updating(subject: ScanSubject, mutation: CollectionMutation, price: PriceLookup) -> RecentScan {
        keepingOnDevicePrice(RecentScan(
            id: id,
            subject: subject,
            card: card,
            resolved: resolved,
            pokemonPrintRun: pokemonPrintRun,
            catalogRetrievedAt: catalogRetrievedAt,
            options: options,
            mutation: mutation,
            price: price,
            isGradedPricePending: isGradedPricePending,
            isIdentityReplaced: isIdentityReplaced
        ))
    }

    private var stampedRelease: PokemonStampedReleaseCatalog.Entry? {
        PokemonStampedReleaseCatalog.entry(
            providerID: card.providerID,
            variantID: resolved.variant?.id
        )
    }

    var thumbnailURL: URL? {
        stampedRelease.flatMap {
            JustTCGV1Client.productImageURL(tcgplayerID: $0.tcgplayerProductID)
        } ?? card.thumbnailImageURL
    }

    var displayImageURL: URL? {
        stampedRelease.flatMap {
            JustTCGV1Client.productImageURL(tcgplayerID: $0.tcgplayerProductID)
        } ?? card.displayImageURL
    }

    func artwork(prefersFullSize: Bool) -> CatalogCardArtworkSource {
        CatalogCardArtworkSource(identifiedCard: card, thumbnailURL: thumbnailURL,
                                 imageURL: displayImageURL, prefersFullSize: prefersFullSize)
    }
    var displaySetName: String {
        stampedRelease.map { "Trick or Trade \($0.year)" } ?? card.setName
    }

    static func == (lhs: RecentScan, rhs: RecentScan) -> Bool {
        lhs.id == rhs.id
            && lhs.subject == rhs.subject
            && lhs.resolved == rhs.resolved
            && lhs.price == rhs.price
            && lhs.isGradedPricePending == rhs.isGradedPricePending
            && lhs.isPricePending == rhs.isPricePending
            && lhs.mutation == rhs.mutation
            && lhs.onDevicePrice == rhs.onDevicePrice
    }
}

/// Small synchronous guard for actions whose work crosses an async boundary.
/// A repeated tap for the same stable ID is ignored until the first operation
/// has finished.
struct InFlightIDGuard<ID: Hashable> {
    private var activeIDs: Set<ID> = []

    mutating func begin(_ id: ID) -> Bool {
        activeIDs.insert(id).inserted
    }

    mutating func end(_ id: ID) {
        activeIDs.remove(id)
    }

    func contains(_ id: ID) -> Bool {
        activeIDs.contains(id)
    }
}

/// The inline fork. Shown over the live camera, answered with one tap that means
/// both "this variant" and "continue" — never a variant question followed by a
/// separate confirmation, because the first tap already expressed the intent.
struct PendingVariantChoice: Identifiable, Equatable {
    let id = UUID()
    let request: ScanRequest
    let card: IdentifiedCard
    let options: [PhysicalVariant]
    let pokemonPrintRun: PokemonPrintRun?
    let catalogRetrievedAt: Date
    let identityResolution: IdentityResolution
    let duplicateChoiceContext: PendingDuplicateChoiceContext?
    /// Set when Finish Lock named a variant this printing does not exist in. The
    /// lock is evidence, not an override, so the user is told rather than obeyed.
    let lockDidNotApply: VariantLock?

    init(
        request: ScanRequest,
        card: IdentifiedCard,
        options: [PhysicalVariant],
        pokemonPrintRun: PokemonPrintRun?,
        catalogRetrievedAt: Date,
        identityResolution: IdentityResolution = .printedIdentifier,
        lockDidNotApply: VariantLock?,
        duplicateChoiceContext: PendingDuplicateChoiceContext? = nil
    ) {
        self.request = request
        self.card = card
        self.options = options
        self.pokemonPrintRun = pokemonPrintRun
        self.catalogRetrievedAt = catalogRetrievedAt
        self.identityResolution = identityResolution
        self.duplicateChoiceContext = duplicateChoiceContext
        self.lockDidNotApply = lockDidNotApply
    }

    var identifier: ScanIdentifier { request.identifier }

    static func == (lhs: PendingVariantChoice, rhs: PendingVariantChoice) -> Bool { lhs.id == rhs.id }
}

/// Historical print run is independent of finish and is resolved before any
/// collection mutation. Only sets with documented separate runs create this
/// question.
struct PendingPrintRunChoice: Identifiable, Equatable {
    let id = UUID()
    let request: ScanRequest
    let card: IdentifiedCard
    let options: [PokemonPrintRun]
    let catalogRetrievedAt: Date
    let identityResolution: IdentityResolution

    init(
        request: ScanRequest,
        card: IdentifiedCard,
        options: [PokemonPrintRun],
        catalogRetrievedAt: Date,
        identityResolution: IdentityResolution = .printedIdentifier
    ) {
        self.request = request
        self.card = card
        self.options = options
        self.catalogRetrievedAt = catalogRetrievedAt
        self.identityResolution = identityResolution
    }

    var identifier: ScanIdentifier { request.identifier }

    static func == (lhs: PendingPrintRunChoice, rhs: PendingPrintRunChoice) -> Bool { lhs.id == rhs.id }
}

struct PendingPrintingChoice: Identifiable, Equatable {
    let id = UUID()
    let request: ScanRequest
    let evidence: PokemonHistoricalScanEvidence?
    /// Legacy resolver payloads stay private to the historical Pokémon bridge.
    let candidates: [PokemonCatalogCardIdentity]
    let printingCandidates: [PhysicalPrintingCandidate]

    init(request: ScanRequest, evidence: PokemonHistoricalScanEvidence,
         candidates: [PokemonCatalogCardIdentity]) {
        self.request = request
        self.evidence = evidence
        self.candidates = candidates
        self.printingCandidates = []
    }

    init(request: ScanRequest, candidates: [PhysicalPrintingCandidate]) {
        self.request = request
        self.evidence = nil
        self.candidates = []
        self.printingCandidates = candidates
    }

    var identifier: ScanIdentifier { request.identifier }

    /// Put older printings first when the catalog supplies release years. The
    /// ordering improves thumb reach and comprehension, but never participates
    /// in identity resolution.
    var displayCandidates: [PhysicalPrintingCandidate] {
        guard let evidence else { return printingCandidates }
        let sorted = candidates.sorted { left, right in
            switch (left.releaseYear, right.releaseYear) {
            case let (leftYear?, rightYear?) where leftYear != rightYear:
                return leftYear < rightYear
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            default:
                if left.setID != right.setID { return left.setID < right.setID }
                return left.providerID < right.providerID
            }
        }
        let matching = sorted.filter {
            PokemonNameMatcher.agrees(cardName: $0.name, readings: evidence.titleCandidates)
        }
        let matchingIDs = Set(matching.map(\.providerID))
        return (matching + sorted.filter { !matchingIDs.contains($0.providerID) }).map { candidate in
            PhysicalPrintingCandidate(
                id: candidate.providerID, game: .pokemon,
                canonicalCardID: request.identifier.suppressionIdentity,
                language: "en", catalogGeneration: "legacy-pokemon",
                name: candidate.name, printedIdentifier: request.identifier.displayIdentifier,
                releaseLabel: candidate.choiceLabel, treatmentLabel: nil,
                distributionLabel: nil, releaseDate: nil, thumbnailURL: candidate.thumbnailURL
            )
        }
    }

    static func == (lhs: PendingPrintingChoice, rhs: PendingPrintingChoice) -> Bool { lhs.id == rhs.id }
}

typealias PendingIdentityChoice = PendingPrintingChoice

enum UnresolvedReason: Equatable, Sendable {
    case interrupted
    case noCatalogEntry
    case noConfirmedMatch
    case lookupFailed
    case providerUnavailable
    case saveFailed(inMemoryCandidateID: UUID?)

    /// Only a completed lookup that found no confirmed catalog printing is
    /// evidence the catalog may lack this card. A failed, unavailable or
    /// interrupted lookup says nothing either way, and a failed save means the
    /// card was identified, so none of those may steer the collector to a
    /// missing-card report; their retry actions come first.
    var offersUnverifiedReport: Bool {
        switch self {
        case .noCatalogEntry, .noConfirmedMatch: return true
        case .interrupted, .lookupFailed, .providerUnavailable, .saveFailed: return false
        }
    }

    /// The catalog could not be consulted at all, so the screen explains why
    /// it offers no unverified report.
    var isCatalogLookupOutage: Bool {
        switch self {
        case .lookupFailed, .providerUnavailable: return true
        case .interrupted, .noCatalogEntry, .noConfirmedMatch, .saveFailed: return false
        }
    }

    var detail: String {
        switch self {
        case .interrupted:
            return "Scanning stopped before this card was identified."
        case .noCatalogEntry:
            return "The catalog does not have a confirmed printing for this identifier yet."
        case .noConfirmedMatch:
            return "The scan did not produce one confirmed catalog match."
        case .lookupFailed:
            return "The catalog request failed. You can retry it."
        case .providerUnavailable:
            return "The catalog provider is temporarily unavailable."
        case .saveFailed:
            return "The card was identified, but the collection save failed."
        }
    }

    nonisolated static func reason(for identifier: ScanIdentifier, error: Error) -> UnresolvedReason {
        if let lookupError = error as? CatalogLookupError,
           case .catalogIncomplete = lookupError {
            return .noCatalogEntry
        }
        switch CardCatalog.classify(error) {
        case .transient:
            return .lookupFailed
        case .providerUnavailable:
            return .providerUnavailable
        case .notInCatalog:
            guard CardCatalog.isProviderNotFound(error) else { return .noConfirmedMatch }
            switch identifier.legacyIdentity {
            case .opaque: return .noConfirmedMatch
            case .pokemon, .pokemonPromo, .pokemonEnergy, .magic:
                return .noCatalogEntry
            case .pokemonHistorical:
                return .noConfirmedMatch
            }
        }
    }
}

enum UnresolvedResolutionChoice {
    case printing(PhysicalPrintingCandidate)
    case englishPrinting(PhysicalPrintingCandidate)
    case retryLookup
    case retrySave
    case choose(PokemonCatalogCardIdentity)
    case catalog(CatalogCardDetails, printRun: PokemonPrintRun?, variant: PhysicalVariant?)
}

struct UnresolvedScanRequestEvidence: Equatable, Sendable {
    /// Identifier passed to CardCatalog for the failed request.
    let catalogIdentifier: String
    let titleReadings: [String]
}

struct UnresolvedCandidateHint: Codable, Equatable, Sendable {
    let providerID: String
    let name: String
}

struct UnresolvedScanMergeKey: Equatable {
    let suppressionKey: ScanSuppressionKey
    let sessionID: UUID?
}

/// A failed scan stored independently from the current scanner session. The
/// pending commit is intentionally memory-only; after relaunch a save failure
/// can use the retry-lookup action instead.
struct UnresolvedScan: Identifiable, Equatable, Sendable {
    let id: UUID
    let subject: ScanSubject
    var reason: UnresolvedReason
    var createdAt: Date
    var candidates: [PokemonCatalogCardIdentity]
    var printingCandidates: [PhysicalPrintingCandidate]
    var candidateHints: [UnresolvedCandidateHint]
    var requestEvidence: UnresolvedScanRequestEvidence
    var pendingCommit: CollectionCommitCandidate?
    var isAdditionalCopy: Bool
    var isReadOnly: Bool
    var storedDisplayIdentifier: String?
    var mergeSessionID: UUID?
    var resolvedProviderID: String?

    var identifier: ScanIdentifier { subject.identifier }
    var game: CardGame { subject.game }
    var displayIdentifier: String { storedDisplayIdentifier ?? subject.displayIdentifier }

    init(
        id: UUID = UUID(),
        subject: ScanSubject,
        reason: UnresolvedReason,
        createdAt: Date = .now,
        candidates: [PokemonCatalogCardIdentity] = [],
        printingCandidates: [PhysicalPrintingCandidate] = [],
        requestEvidence: UnresolvedScanRequestEvidence? = nil,
        pendingCommit: CollectionCommitCandidate? = nil,
        isAdditionalCopy: Bool = false,
        isReadOnly: Bool = false,
        storedDisplayIdentifier: String? = nil,
        candidateHints: [UnresolvedCandidateHint] = [],
        mergeSessionID: UUID? = nil,
        resolvedProviderID: String? = nil
    ) {
        self.id = id
        self.subject = subject
        self.reason = reason
        self.createdAt = createdAt
        self.candidates = candidates
        self.printingCandidates = printingCandidates
        self.candidateHints = Self.mergedHints(candidateHints, candidates: candidates)
        self.requestEvidence = requestEvidence ?? UnresolvedScanRequestEvidence(
            catalogIdentifier: subject.identifier.displayIdentifier,
            titleReadings: Self.readings(in: subject)
        )
        self.pendingCommit = pendingCommit
        self.isAdditionalCopy = isAdditionalCopy
        self.isReadOnly = isReadOnly
        self.storedDisplayIdentifier = storedDisplayIdentifier
        self.mergeSessionID = mergeSessionID
        self.resolvedProviderID = resolvedProviderID?.lowercased()
    }

    var titleCandidates: [String] {
        Self.readings(in: subject)
    }

    var pokemonNumber: PokemonPrintedNumberEvidence? {
        switch identifier.legacyIdentity {
        case let .pokemon(_, cardNumber, printedTotal, _):
            return PokemonPrintedNumberEvidence(
                localID: cardNumber,
                denominator: printedTotal,
                scheme: .officialSet
            )
        case let .pokemonHistorical(evidence):
            return evidence.number
        case .pokemonPromo, .pokemonEnergy, .magic, .opaque:
            return nil
        }
    }

    var pokemonSetProviderID: String? {
        switch identifier.legacyIdentity {
        case let .pokemon(_, _, _, definition): return definition.tcgdexSetID
        case let .pokemonPromo(_, _, definition): return definition.tcgdexSetID
        case let .pokemonEnergy(_, _, definition): return definition.tcgdexSetID
        case .pokemonHistorical, .magic, .opaque: return nil
        }
    }

    /// What makes two failures the same physical card.
    ///
    /// A historical identifier carries every title observation, and title OCR
    /// wobbles frame to frame — "nintend" and "nintendo" a frame apart — so one
    /// unreadable card produced two evidence values and two rows in the list.
    /// The printed number is the stable part, and within a scanning session it
    /// is what identifies the card in the user's hand.
    var mergeKey: UnresolvedScanMergeKey {
        UnresolvedScanMergeKey(
            suppressionKey: subject.suppressionKey,
            sessionID: needsSessionScopedMerge ? mergeSessionID : nil
        )
    }

    var needsSessionScopedMerge: Bool {
        if case .pokemonHistorical = identifier.legacyIdentity { return true }
        return false
    }

    static func mergeKey(
        for subject: ScanSubject,
        sessionID: UUID?
    ) -> UnresolvedScanMergeKey {
        let isHistorical: Bool
        if case .pokemonHistorical = subject.identifier.legacyIdentity { isHistorical = true }
        else { isHistorical = false }
        return UnresolvedScanMergeKey(
            suppressionKey: subject.suppressionKey,
            sessionID: isHistorical ? sessionID : nil
        )
    }

    private var ownsAcquisitionRecovery: Bool {
        if case .saveFailed = reason { return true }
        return pendingCommit != nil || isAdditionalCopy
    }

    /// Reuses an explicit recovery row or merges ordinary lookup evidence.
    /// Failed acquisitions retain distinct rows even for the same printing.
    static func merging(
        _ scans: [UnresolvedScan],
        with subject: ScanSubject,
        reason: UnresolvedReason,
        candidates: [PokemonCatalogCardIdentity] = [],
        requestEvidence: UnresolvedScanRequestEvidence? = nil,
        pendingCommit: CollectionCommitCandidate? = nil,
        isAdditionalCopy: Bool = false,
        sessionID: UUID? = nil,
        resolvedProviderID: String? = nil,
        matchingID: UUID? = nil,
        acquisitionID: UUID? = nil
    ) -> [UnresolvedScan] {
        let incoming = UnresolvedScan(
            id: matchingID ?? acquisitionID ?? pendingCommit?.encounterID ?? UUID(),
            subject: subject,
            reason: reason,
            candidates: candidates,
            requestEvidence: requestEvidence,
            pendingCommit: pendingCommit,
            isAdditionalCopy: isAdditionalCopy,
            mergeSessionID: sessionID,
            resolvedProviderID: resolvedProviderID ?? pendingCommit?.card.providerID
        )
        let matchingIndex = scans.firstIndex(where: { $0.id == incoming.id })
            ?? (incoming.ownsAcquisitionRecovery || acquisitionID != nil ? nil : scans.firstIndex {
                !$0.ownsAcquisitionRecovery && $0.mergeKey == incoming.mergeKey
            })
        guard let index = matchingIndex else {
            return scans + [incoming]
        }
        var merged = scans
        merged[index] = merged[index].absorbing(incoming)
        return merged
    }

    func absorbing(_ other: UnresolvedScan) -> UnresolvedScan {
        let mergedSubject = Self.mergedSubject(subject, other.subject)
        let mergedCandidates = Self.mergedCandidates(candidates + other.candidates)
        let mergedTitles = Array(Set(
            requestEvidence.titleReadings + other.requestEvidence.titleReadings
        )).sorted()
        return UnresolvedScan(
            id: id,
            subject: mergedSubject,
            reason: other.reason,
            createdAt: min(createdAt, other.createdAt),
            candidates: mergedCandidates,
            printingCandidates: other.printingCandidates.isEmpty ? printingCandidates : other.printingCandidates,
            requestEvidence: UnresolvedScanRequestEvidence(
                catalogIdentifier: other.requestEvidence.catalogIdentifier,
                titleReadings: mergedTitles
            ),
            pendingCommit: other.pendingCommit ?? pendingCommit,
            isAdditionalCopy: other.isAdditionalCopy,
            isReadOnly: isReadOnly && other.isReadOnly,
            storedDisplayIdentifier: (isReadOnly && other.isReadOnly)
                ? storedDisplayIdentifier ?? other.storedDisplayIdentifier
                : nil,
            candidateHints: Self.mergedHints(
                candidateHints + other.candidateHints,
                candidates: mergedCandidates
            ),
            mergeSessionID: mergeSessionID ?? other.mergeSessionID,
            resolvedProviderID: other.resolvedProviderID ?? resolvedProviderID
        )
    }

    func replacingCandidates(_ candidates: [PokemonCatalogCardIdentity]) -> UnresolvedScan {
        UnresolvedScan(
            id: id,
            subject: subject,
            reason: reason,
            createdAt: createdAt,
            candidates: candidates,
            printingCandidates: printingCandidates,
            requestEvidence: requestEvidence,
            pendingCommit: pendingCommit,
            isAdditionalCopy: isAdditionalCopy,
            isReadOnly: isReadOnly,
            storedDisplayIdentifier: storedDisplayIdentifier,
            candidateHints: candidateHints,
            mergeSessionID: mergeSessionID,
            resolvedProviderID: resolvedProviderID
        )
    }

    static func readings(in subject: ScanSubject) -> [String] {
        if let inferred = subject.inferredNameReadings { return inferred }
        if case let .pokemonHistorical(evidence) = subject.identifier.legacyIdentity {
            return evidence.titleCandidates
        }
        return []
    }

    private static func mergedSubject(_ lhs: ScanSubject, _ rhs: ScanSubject) -> ScanSubject {
        if case let .pokemonHistorical(leftEvidence) = lhs.identifier.legacyIdentity,
           case let .pokemonHistorical(rightEvidence) = rhs.identifier.legacyIdentity {
            return ScanSubject(
                identifier: .pokemonHistorical(
                    PokemonHistoricalScanEvidence(
                        number: leftEvidence.number,
                        titleCandidates: Array(Set(
                            leftEvidence.titleCandidates + rightEvidence.titleCandidates
                        )).sorted()
                    )
                ),
                slab: lhs.slab ?? rhs.slab, printedEdition: .merged([lhs.printedEdition, rhs.printedEdition])
            )
        }
        let readings = Array(Set(readings(in: lhs) + readings(in: rhs))).sorted()
        let hasDirectPokemonCodeRead = [lhs, rhs].contains { subject in
            guard subject.inferredNameReadings == nil else { return false }
            if case .pokemon = subject.identifier.legacyIdentity { return true }
            return false
        }
        return ScanSubject(
            identifier: rhs.identifier,
            slab: lhs.slab ?? rhs.slab,
            inferredNameReadings: hasDirectPokemonCodeRead || readings.isEmpty ? nil : readings,
            printedEdition: .merged([lhs.printedEdition, rhs.printedEdition])
        )
    }

    private static func mergedCandidates(
        _ candidates: [PokemonCatalogCardIdentity]
    ) -> [PokemonCatalogCardIdentity] {
        var seen: Set<String> = []
        return candidates.filter { seen.insert($0.providerID.lowercased()).inserted }
    }

    static func mergedHints(
        _ hints: [UnresolvedCandidateHint],
        candidates: [PokemonCatalogCardIdentity]
    ) -> [UnresolvedCandidateHint] {
        let combined = hints + candidates.map {
            UnresolvedCandidateHint(providerID: $0.providerID, name: $0.name)
        }
        var seen: Set<String> = []
        return combined.filter { seen.insert($0.providerID.lowercased()).inserted }
    }

    static func == (lhs: UnresolvedScan, rhs: UnresolvedScan) -> Bool {
        lhs.id == rhs.id
            && lhs.subject == rhs.subject
            && lhs.reason == rhs.reason
            && lhs.createdAt == rhs.createdAt
            && lhs.candidates == rhs.candidates
            && lhs.candidateHints == rhs.candidateHints
            && lhs.requestEvidence == rhs.requestEvidence
            && lhs.pendingCommit?.requestID == rhs.pendingCommit?.requestID
            && lhs.isReadOnly == rhs.isReadOnly
            && lhs.storedDisplayIdentifier == rhs.storedDisplayIdentifier
    }
}

/// The transparent receipt. Visible by default, interactive only if something is
/// wrong — it never asks the user to approve what already happened.
struct ScanReceipt: Identifiable, Equatable {
    let id: UUID
    let scanID: RecentScan.ID
    let name: String
    let identifier: String
    let variantLabel: String
    let treatmentDiagnostics: [MagicTreatmentDiagnostic]
    let thumbnailURL: URL?
    let price: PriceLookup
    let isGradedPricePending: Bool
    let isPricePending: Bool
    let isGraded: Bool
    let resolution: VariantResolution?
    /// Display only; see `RecentScan.onDevicePrice`.
    let onDevicePrice: NormalizedPrice?

    init(
        id: UUID = UUID(),
        scanID: RecentScan.ID,
        name: String,
        identifier: String,
        variantLabel: String,
        treatmentDiagnostics: [MagicTreatmentDiagnostic],
        thumbnailURL: URL?,
        price: PriceLookup = .unavailable(nil),
        isGradedPricePending: Bool = false,
        isPricePending: Bool = false,
        isGraded: Bool = false,
        resolution: VariantResolution? = nil,
        onDevicePrice: NormalizedPrice? = nil
    ) {
        self.id = id
        self.scanID = scanID
        self.name = name
        self.identifier = identifier
        self.variantLabel = variantLabel
        self.treatmentDiagnostics = treatmentDiagnostics
        self.thumbnailURL = thumbnailURL
        self.price = price
        self.isGradedPricePending = isGradedPricePending
        self.isPricePending = isPricePending
        self.isGraded = isGraded
        self.resolution = resolution
        self.onDevicePrice = onDevicePrice
    }

    /// The on-device price when it is the amount to show.
    var displayedOnDevicePrice: NormalizedPrice? {
        guard !isGraded, price.usablePrice == nil else { return nil }
        return onDevicePrice
    }

    func updating(price: PriceLookup, isPricePending: Bool = false) -> ScanReceipt {
        updating(price: price, isPricePending: isPricePending, onDevicePrice: onDevicePrice)
    }

    func updating(price: PriceLookup, isPricePending: Bool, onDevicePrice: NormalizedPrice?) -> ScanReceipt {
        ScanReceipt(
            id: id,
            scanID: scanID,
            name: name,
            identifier: identifier,
            variantLabel: variantLabel,
            treatmentDiagnostics: treatmentDiagnostics,
            thumbnailURL: thumbnailURL,
            price: price,
            isGradedPricePending: false,
            isPricePending: isPricePending,
            isGraded: isGraded,
            resolution: resolution,
            onDevicePrice: onDevicePrice
        )
    }

    func updating(for scan: RecentScan) -> ScanReceipt {
        ScanReceipt(scan: scan, id: id)
    }

    init(scan: RecentScan, id: UUID = UUID()) {
        self.init(
            id: id,
            scanID: scan.id,
            name: scan.card.name,
            identifier: scan.displayIdentifier,
            variantLabel: [
                scan.subject.slab.map { $0.grade.display(company: $0.company) },
                scan.pokemonPrintRun?.label,
                scan.subject.slab == nil
                    ? scan.card.finishAndTreatmentDisplayLabel(for: scan.resolved.variant)
                    : nil
            ].compactMap { $0 }.joined(separator: " · "),
            treatmentDiagnostics: scan.card.magicTreatmentDiagnostics,
            thumbnailURL: scan.thumbnailURL,
            price: scan.price,
            isGradedPricePending: scan.isGradedPricePending,
            isPricePending: scan.isPricePending,
            isGraded: scan.subject.slab != nil,
            resolution: scan.resolved.resolution,
            onDevicePrice: scan.onDevicePrice
        )
    }

    static func == (lhs: ScanReceipt, rhs: ScanReceipt) -> Bool { lhs.id == rhs.id }
}

/// Workflow-level scanner band state derived from `ScannerViewModel`.
enum ScannerBandWorkflowState: Equatable, Sendable {
    case idle
    case resolving
    case scanned
    case duplicateHeld
    case issue
}

/// A short, non-blocking note beside the scan band. Never a dialog: one awkward
/// card must not be able to derail a hundred-card session.
struct ScanNote: Identifiable, Equatable {
    enum Tone: Equatable { case info, problem }

    let id = UUID()
    let text: String
    let tone: Tone
    /// Lookup warnings belong to a particular read, unlike storage/session notes.
    let scanKey: ScanSuppressionKey?
    let isDuplicateSuppression: Bool

    init(
        text: String,
        tone: Tone,
        scanKey: ScanSuppressionKey? = nil,
        isDuplicateSuppression: Bool = false
    ) {
        self.text = text
        self.tone = tone
        self.scanKey = scanKey
        self.isDuplicateSuppression = isDuplicateSuppression
    }

    static func == (lhs: ScanNote, rhs: ScanNote) -> Bool { lhs.id == rhs.id }
}

/// Presentation acknowledgement for a confirmed collection scan. Recognition
/// and persistence are separate states: the first is emitted at the OCR
/// confirmation boundary, while the second is emitted only after the writer's
/// transaction succeeds.
enum ScanAcknowledgementPhase: Equatable, Sendable {
    case recognized
    case failed
}

struct ScanAcknowledgement: Identifiable, Equatable, Sendable {
    let id: UUID
    let encounterID: UUID
    let subject: ScanSubject
    let phase: ScanAcknowledgementPhase
    let message: String?
    let canRetryScan: Bool

    init(
        id: UUID = UUID(),
        encounterID: UUID,
        subject: ScanSubject,
        phase: ScanAcknowledgementPhase,
        message: String? = nil,
        canRetryScan: Bool = false
    ) {
        self.id = id
        self.encounterID = encounterID
        self.subject = subject
        self.phase = phase
        self.message = message
        self.canRetryScan = canRetryScan
    }
}

/// A value-only departure report. It intentionally contains no scanner model
/// reference so the global banner can observe one small app-level state change
/// without invalidating the tab hierarchy during a live scan.
struct ScanSessionSummary: Identifiable, Equatable, Sendable {
    let id: UUID
    let addedCount: Int
    let knownValue: Money
    let unpricedCount: Int
    let unresolvedCount: Int
    let createdAt: Date

    init(
        id: UUID = UUID(),
        addedCount: Int,
        knownValue: Money,
        unpricedCount: Int,
        unresolvedCount: Int,
        createdAt: Date = .now
    ) {
        self.id = id
        self.addedCount = addedCount
        self.knownValue = knownValue
        self.unpricedCount = unpricedCount
        self.unresolvedCount = unresolvedCount
        self.createdAt = createdAt
    }

    var message: String {
        var parts: [String] = []
        if addedCount > 0 {
            parts.append("\(addedCount) card\(addedCount == 1 ? "" : "s")")
            if knownValue.isZero, unpricedCount == addedCount {
                parts.append("value unavailable")
            } else if unpricedCount > 0 {
                // Keep the partial value explicit. The absence of the word
                // "added" here is intentional: the unpriced count is the
                // important qualification in the departure summary.
                parts.append("\(knownValue.formatted()) known value")
                parts.append("\(unpricedCount) unpriced")
            } else {
                parts.append("\(knownValue.formatted()) added")
            }
        }
        if unresolvedCount > 0 {
            parts.append("\(unresolvedCount) needs attention")
        }
        return parts.isEmpty ? "No cards added" : parts.joined(separator: " · ")
    }
}

@MainActor
final class ScanSessionSummaryStore: ObservableObject {
    @Published private(set) var summary: ScanSessionSummary?
    private var dismissTask: Task<Void, Never>?

    func publish(_ summary: ScanSessionSummary) {
        dismissTask?.cancel()
        self.summary = summary
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            guard self?.summary?.id == summary.id else { return }
            self?.summary = nil
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        summary = nil
    }
}

enum ScanCorrectionOutcome: Equatable {
    case saved
    case sourceMissing
    case failed

    var failureMessage: String? {
        switch self {
        case .saved:
            return nil
        case .sourceMissing:
            return "This scan is no longer in your collection"
        case .failed:
            return "Correction could not be saved"
        }
    }
}

@MainActor
final class ScannerViewModel: ObservableObject {
    @Published private(set) var purpose: ScanPurpose = .collection
    @Published private(set) var tradeDraft = TradeDraft()
    @Published private(set) var subjectMode: ScanSubjectMode = .raw
    @Published private(set) var pendingChoice: PendingVariantChoice?
    @Published private(set) var pendingPrintRunChoice: PendingPrintRunChoice?
    @Published private(set) var pendingIdentityChoice: PendingIdentityChoice?
    @Published private(set) var pendingDuplicateConfirmation: PendingDuplicateConfirmation?
    @Published private(set) var heldDuplicateOffer: HeldDuplicateOffer?
    @Published private(set) var pendingGradedVariantCorrection: PendingGradedVariantCorrection?
    @Published private(set) var pendingSlabConversionOffer: PendingSlabConversionOffer?
    @Published private(set) var receipt: ScanReceipt?
    @Published private(set) var gradedPriceUpdatedScanID: RecentScan.ID?
    /// The complete successful session projection, newest first. The inline
    /// rail, the session pill and Review session all read this one list.
    @Published private(set) var sessionScans: [RecentScan] = []
    /// The inline rail's cards. A read-only view of `sessionScans` so the rail
    /// can never drift from Review session.
    var recent: [RecentScan] { sessionScans }
    /// Authoritative consecutive-scan history. `recent` is only the visual rail;
    /// duplicate correctness never depends on its ordering or contents.
    private(set) var committedSessionHistory: [CommittedSessionScan] = []
    /// Certificate OCR can finish after the first graded collection write.
    /// Keep that refinement by encounter until its acquisition is visible.
    private var pendingGradedCertificationRefinements: [UUID: ScanSubject] = [:]
    private var gradedCertificationRefinementsInFlight: Set<UUID> = []
    private var pendingPostCommitSlabEvidence: [UUID: GradedSlabEvidence] = [:]
    private var pendingPostCommitSlabEvidenceOrder: [UUID] = []
    private var gradedBindingScanIDs: Set<RecentScan.ID> = []
    private var slabConversionOfferTask: Task<Void, Never>?
    @Published private(set) var note: ScanNote?
    @Published private(set) var scanAcknowledgement: ScanAcknowledgement?
    @Published var priceCheckResult: PriceCheckResult?
    /// Cards whose identity was read but which could not be resolved. Counted so
    /// the session can end with an honest total instead of a stream of alerts.
    @Published private(set) var unresolvedScans: [UnresolvedScan] = [] {
        didSet {
            if unresolvedReloadTask != nil {
                unresolvedRemovedDuringReload.formUnion(Set(oldValue.map(\.id)).subtracting(unresolvedScans.map(\.id)))
            }
            unresolvedPersistenceRevision &+= 1
            persistUnresolvedScans()
        }
    }
    var unresolvedCount: Int { unresolvedScans.count }
    /// True only once a lookup has been outstanding long enough to be worth
    /// mentioning. With the speculative fetch already in flight most lookups
    /// finish before this ever flips, and a spinner that blinks on every card
    /// would be noise rather than reassurance.
    @Published private(set) var isSlowIdentifying = false
    /// Increments on every successful add so the preview can show its green
    /// persistence acknowledgement.
    @Published private(set) var successCount = 0
    /// Increments at OCR confirmation so the preview can acknowledge that the
    /// card was consumed before catalog and persistence work finishes.
    @Published private(set) var recognitionCount = 0
    /// Briefly holds the band green after a scan succeeds without slowing down
    /// the next card confirmation.
    @Published private(set) var isShowingSuccessHold = false

    var bandWorkflowState: ScannerBandWorkflowState {
        if isShowingSuccessHold {
            return .scanned
        }
        if scanAcknowledgement?.phase == .failed || note?.tone == .problem {
            return .issue
        }
        if pendingDuplicateConfirmation != nil
            || heldDuplicateOffer != nil
            || note?.isDuplicateSuppression == true {
            return .duplicateHeld
        }
        if scanAcknowledgement?.phase == .recognized
            || isSlowIdentifying
            || isProcessingIdentification
            || pendingChoice != nil
            || pendingIdentityChoice != nil
            || pendingPrintRunChoice != nil {
            return .resolving
        }
        return .idle
    }
    /// One lock per game, because a Pokémon lock says nothing about a Magic card
    /// and the scanner no longer knows which is coming next. Only the lock for
    /// the game of the card just identified is ever consulted.
    @Published private(set) var finishLocks: [CardGame: VariantLock] = [:]

    let scanner: CardScanner
    @Published private(set) var gameRegistry: CardGameRegistry

    /// Keep bounded presentation history for held-copy authorization and
    /// spatial proofs. Automatic duplicate routing uses only the latest entry.
    private static let committedHistoryLimit = CardLatch.recentlyConsumedLimit

    private let catalog: CardCatalog
    private let unresolvedScanStore: UnresolvedScanStore
    private var unresolvedLoadID: UUID?
    private let feedback: ScanFeedback
    private let gradedResolver: ScannedGradedResolving
    private let scryfall = ScryfallService()
    private let magicCatalogCoordinator: MagicCatalogCoordinator?
    private var currentPokemonRegistry = PokemonCatalogRegistry.bundledSeed
    private var currentPokemonOfficialCounts: [String: Int] = [:]
    private var unresolvedPersistenceTask: Task<Void, Never>?
    private var unresolvedReloadTask: Task<Void, Never>?
    private var unresolvedReloadID: UUID?
    private var unresolvedRemovedDuringReload: Set<UUID> = []
    private var unresolvedPersistenceRevision: UInt64 = 0
    private var sessionUnresolvedIDs: Set<UUID> = []
    private var transientRetryCounts: [ScanSuppressionKey: Int] = [:]

    /// Starting the camera stays synchronous. Durable operations capture this
    /// session's preparation task and await it inside their tracked write, so
    /// ending a session still drains the first write even during preparation.
    private var collectionWriter: Task<ScannerCollectionWriter, Never>?
    /// Tests can hold or fail the add operation without replacing the concrete
    /// writer used by undo and correction flows.
    private let collectionAddOverride: (@Sendable (CollectionCommitCandidate) async throws -> CollectionMutation)?
    var collectionContainsOverrideForTesting: (@Sendable (CollectionCommitCandidate) async throws -> Bool)?
    private let certificationRefinementOverride: (@MainActor (RecentScan, GradedSlabEvidence) async throws -> CollectionMutation?)?
    private var modelContainer: ModelContainer?
    private weak var collectionProjection: CollectionProjectionStore?
    private var priceCheckCoordinator: PriceCheckCoordinator?
    private var tradeQuoteTask: Task<Void, Never>?
    private struct TradeRetryKey: Hashable {
        let draftID: UUID
        let refreshKey: PriceCheckCoordinator.TradeRefreshKey
    }
    private var tradeRetryChecks: [TradeRetryKey: TCGCSVMirrorBuildMarker.Recheck] = [:]
    private let priceCheckRefreshProvider: (any PriceCheckRefreshProvider)?
    private let priceQuoteService: PriceQuoteService
    private let fallbackQuoteOverride: ((IdentifiedCard, PhysicalVariant?, PokemonPrintRun?) async -> PriceFallbackQuoteResolution)?
    private var fallbackQuoteTasks: [String: Task<Void, Never>] = [:]
    /// One fallback response may serve copies in more than one scanner session
    /// while a departure is still draining. Keep the session fence beside the
    /// interested scan IDs so a late response can never recreate old state.
    private var fallbackQuoteScanIDs: [String: [UUID: Set<UUID>]] = [:]
    /// What the scanner was last given, so an unchanged directory costs a
    /// comparison rather than a regex compile. See `installMagicDefinitions`.
    private var installedMagicDefinitions: [MagicSetDefinition]?
    private var noteTask: Task<Void, Never>?
    private var receiptTask: Task<Void, Never>?
    private var successHoldTask: Task<Void, Never>?
    private static let successHoldDuration: Duration = .milliseconds(650)
    private var gradedPricePulseTask: Task<Void, Never>?
    private var magicDirectoryTask: Task<Void, Never>?
    /// The app-scoped coordinator pushes immutable catalog snapshots into the
    /// scanner and CardCatalog. The task is intentionally owned by the model so
    /// a Scanner tab revisit does not recreate or downgrade the active profile.
    private var pokemonCatalogTask: Task<Void, Never>?
    private var magicCatalogTask: Task<Void, Never>?
    private var gameCatalogTasks: [CardGame: Task<Void, Never>] = [:]
    private var gameCatalogRevisions: [CardGame: Int] = [:]
    /// The best directory available in this process. It begins with the bundled
    /// snapshot and is replaced after a successful live refresh. Keeping the
    /// actual definitions prevents a later view appearance from downgrading the
    /// scanner back to the snapshot.
    private var magicSetDefinitions = MagicSetSnapshot.definitions
    #if DEBUG
    var magicSetDefinitionsForTesting: [MagicSetDefinition] { magicSetDefinitions }
    #endif
    private var hasRefreshedMagicDirectory = false
    private var identificationsInFlight: Set<UUID> = []
    private var slowLookupTask: Task<Void, Never>?
    /// Confirmations are consumed in physical scan order. Catalog prefetching can
    /// still overlap the network work, but only one result is allowed to mutate
    /// session UI at a time so an unanswered finish choice cannot be overwritten
    /// by a later card whose request happened to finish first.
    private var identificationQueue: [ScanRequest] = []
    private var isProcessingIdentification = false {
        willSet {
            if isScannerSessionActive, purpose != .collection, newValue != isProcessingIdentification {
                objectWillChange.send()
            }
        }
        didSet { refreshCatalogReloadBlock() }
    }
    private var identificationTask: Task<Void, Never>?
    private var activeIdentificationRequestID: UUID?
    private var activeIdentificationRequest: ScanRequest?
    private var pendingResolutionRequests: [UUID: (request: ScanRequest, isAdditionalCopy: Bool)] = [:]
    @Published private var authorizedWriteRowIDs: [UUID: UUID] = [:]
    private var oneCardScanIntervals: [UUID: OSSignpostIntervalState] = [:]
    private let sessionMetricsLog: ScanSessionMetricsLog
    private let metricsDefaults: UserDefaults
    private var metricsSessionEnabled = false
    private var metricsTask: Task<Void, Never>?

    var sessionMetricsExport: ScanSessionMetricsExport {
        ScanSessionMetricsExport(log: sessionMetricsLog, pendingWrites: metricsTask)
    }

    /// Chain actor calls explicitly: separate unstructured tasks are not FIFO.
    /// Disk I/O stays off the recognition path and export waits for the chain.
    private func enqueueMetrics(
        _ operation: @escaping @Sendable (ScanSessionMetricsLog, UUID) async -> Void
    ) {
        guard metricsSessionEnabled else { return }
        let previous = metricsTask
        let log = sessionMetricsLog
        let sessionID = scannerSessionID
        metricsTask = Task {
            await previous?.value
            await operation(log, sessionID)
        }
    }

    private func recordInterruption(_ interruption: ScanSessionMetricsLog.Interruption, encounterID: UUID) {
        enqueueMetrics { log, sessionID in
            await log.interrupt(sessionID: sessionID, encounterID: encounterID, with: interruption)
        }
    }

    private func countMetric(_ counter: ScanSessionMetricsLog.Counter, by count: Int = 1) {
        enqueueMetrics { log, sessionID in
            await log.increment(sessionID: sessionID, counter: counter, by: count)
        }
    }
    private var quoteRefreshTask: Task<Void, Never>?
    /// Reads the display-only on-device price for the presented Price Check.
    private var onDevicePriceTask: Task<Void, Never>?
    /// Display-only on-device price reads for scans whose live price is pending.
    private var scanOnDevicePriceTasks: [UUID: Task<Void, Never>] = [:]
    private var activeQuoteRefreshID: UUID?
    /// SwiftUI clears a `.sheet(item:)` binding before invoking its dismissal
    /// callback. Retain the confirmed identity just long enough for that
    /// callback to arm the delayed re-check latch, including swipe dismissal.
    private var presentedPriceCheckSubject: ScanSubject?
    private var scanGeneration = 0
    private var recognitionEligibility = ScannerRecognitionEligibility()
    /// Mirrors whether the scanner screen is asking SwiftUI for one of its own
    /// sheets. A presentation block with no requested sheet lost its dismissal
    /// callback and is safe to clear.
    private var isScannerSheetRequested = false
    private var isApplicationActive: @MainActor () -> Bool = {
        UIApplication.shared.applicationState == .active
    }
    private static let logger = Logger(subsystem: "com.seankeller.CardScanner", category: "Scanner")
    /// Changes whenever the visible scanner surface crosses a lifecycle or
    /// presentation boundary. It prevents a callback queued before a sheet or
    /// tab transition from being accepted after that transition.
    private var visibilityEpoch = UUID()
    /// Proofs arrive independently of catalog resolution. A provisional proof
    /// is held by encounter id until its successful commit can associate it with
    /// a committed presentation.
    private var spatialResetProofs: [SpatialResetProof] = []
    private var undoingScanIDs = InFlightIDGuard<RecentScan.ID>()
    private var heldRepeatAuthorizationState: HeldRepeatAuthorizationState?
    private var deferredHeldDuplicateOffer: DeferredHeldDuplicateOffer?
    private var catalogMissSuppressionKey: ScanSuppressionKey? {
        didSet { scanner.updateCatalogMissSuppressionKey(catalogMissSuppressionKey) }
    }
    private weak var summaryStore: ScanSessionSummaryStore?
    private weak var writeCoordinator: DerivedStateWriteCoordinator?
    /// Keep the coordinator that actually opened the scanner interval. A tab
    /// revisit can supply a new environment object while finalization is still
    /// draining; ending through the current coordinator would strand the old
    /// one at depth one.
    private var activeScannerBulkWriteCoordinator: DerivedStateWriteCoordinator?
    private var scannerBulkWriteActive = false
    private var isScannerSessionActive = false {
        didSet { refreshCatalogReloadBlock() }
    }
    /// A completion from an ended session must never publish into the next one.
    /// This token remains stable while finalization drains, then changes before
    /// the old projections are cleared.
    private var scannerSessionID = UUID()
    private var sessionFinalizationTask: Task<Void, Never>? {
        didSet { refreshCatalogReloadBlock() }
    }
    private var finishSessionDrain: AsyncStream<Void>.Continuation?
    /// Counts are keyed by session because a timed-out old writer may finish
    /// after a new session has started; one session's defer must not decrement
    /// another session's in-flight count.
    private var pendingWriteCounts: [UUID: Int] = [:] {
        didSet { refreshCatalogReloadBlock() }
    }
    /// The only published projection of the bookkeeping above. It changes only
    /// when the answer flips, so identification and saves inside a session do
    /// not redraw every observer of this model.
    @Published private var hasCatalogReloadBlockingWork = false

    /// A catalog reload replaces consumers; never interrupt recognition,
    /// printing confirmation or an outstanding collection commit.
    var canReloadCatalogs: Bool {
        !hasCatalogReloadBlockingWork
            && pendingChoice == nil && pendingPrintRunChoice == nil && pendingIdentityChoice == nil
    }

    private func refreshCatalogReloadBlock() {
        let blocked = isScannerSessionActive || isProcessingIdentification || sessionFinalizationTask != nil
            || pendingWriteCounts.values.contains { $0 != 0 }
        if blocked != hasCatalogReloadBlockingWork { hasCatalogReloadBlockingWork = blocked }
    }
    private static let sessionFinalizationDrainTimeout: Duration = .seconds(2)
    /// A tab can be revisited while the previous session is waiting for its
    /// last writer operation. Hold the new appearance until that old session
    /// has published its summary and cleared its projections.
    private struct PendingSessionStart {
        let container: ModelContainer
        let startCamera: Bool
        let shouldRefreshMagicDirectory: Bool
        let summaryStore: ScanSessionSummaryStore?
        let writeCoordinator: DerivedStateWriteCoordinator?
        let storageGeneration: CollectionStorageGeneration?
        let collectionProjection: CollectionProjectionStore?
    }
    private var pendingSessionStart: PendingSessionStart?
    private var startsCameraForSession = false
    private var storageGeneration: CollectionStorageGeneration?
    private var storageGenerationToken: StorageGenerationToken?
#if DEBUG
    private var diagnosticEvents: [String] = []
#endif

    /// The receipt is an undo affordance, not a fleeting toast. A graded receipt
    /// stays visible through the bounded vendor lookup, then returns to the
    /// ordinary short lifetime once the result is known.
    private static let receiptLifetime: Duration = .seconds(5)
    private static let gradedPriceReceiptLifetime: Duration = .seconds(180)
    private static let gradedPricePulseLifetime: Duration = .seconds(2)
    private static let slowLookupThreshold: Duration = .milliseconds(400)
    private static let noteLifetime: Duration = .milliseconds(2600)

    init(
        scanner: CardScanner? = nil,
        gameRegistry: CardGameRegistry = .standard,
        priceQuoteService: PriceQuoteService = PriceQuoteService(),
        fallbackQuoteOverride: ((IdentifiedCard, PhysicalVariant?, PokemonPrintRun?) async -> PriceFallbackQuoteResolution)? = nil,
        catalog: CardCatalog = CardCatalog(),
        feedback: ScanFeedback? = nil,
        gradedResolver: ScannedGradedResolving = ScannedGradedResolver(),
        priceCheckRefreshProvider: (any PriceCheckRefreshProvider)? = nil,
        // Production injects the app-scoped coordinator. Nil is retained only
        // for isolated scanner tests that intentionally do not exercise live
        // catalog activation.
        catalogCoordinator: PokemonCatalogCoordinator? = nil,
        magicCatalogCoordinator: MagicCatalogCoordinator? = nil,
        unresolvedScanStore: UnresolvedScanStore = .shared,
        sessionMetricsLog: ScanSessionMetricsLog = .shared,
        metricsDefaults: UserDefaults = .standard,
        collectionAddOverride: (@Sendable (CollectionCommitCandidate) async throws -> CollectionMutation)? = nil,
        certificationRefinementOverride: (@MainActor (RecentScan, GradedSlabEvidence) async throws -> CollectionMutation?)? = nil
    ) {
        let scanner = scanner ?? CardScanner()
        self.scanner = scanner
        self.gameRegistry = gameRegistry
        self.priceQuoteService = priceQuoteService
        self.fallbackQuoteOverride = fallbackQuoteOverride
        self.catalog = catalog
        self.unresolvedScanStore = unresolvedScanStore
        self.sessionMetricsLog = sessionMetricsLog
        self.metricsDefaults = metricsDefaults
        self.feedback = feedback ?? ScanFeedback()
        self.gradedResolver = gradedResolver
        self.priceCheckRefreshProvider = priceCheckRefreshProvider
        self.magicCatalogCoordinator = magicCatalogCoordinator
        self.collectionAddOverride = collectionAddOverride
        self.certificationRefinementOverride = certificationRefinementOverride

        let catalog = self.catalog
        scanner.onSlabFooterRecognized = { [weak self] in
            self?.feedback.recognized()
        }
        scanner.onPlausibleCandidate = { subject in
            // Speculation only. Nothing downstream may act on this. The
            // scanner already filters the active catalog-miss identity on its
            // vision queue, so starting the actor request needs no main-actor
            // hop.
            Task {
                await catalog.prefetch(subject.identifier)
            }
        }

        let handleConfirmedCandidate: (ScannerConfirmationToken?, UUID, ScanSubject, UUID?) -> Void = { [weak self] token, encounterID, subject, authorizationID in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.isScannerSessionActive,
                      self.recognitionEligibility.allowsRecognition else {
                    self.diagnostic("staleConfirmationDropped")
                    return
                }
                if let token,
                   self.currentConfirmationToken?.accepts(token) != true {
                    self.diagnostic("staleConfirmationDropped")
                    return
                }
                if self.oneCardScanIntervals[encounterID] == nil {
                    let confirmedAt = Date.now
                    let uptime = ProcessInfo.processInfo.systemUptime
                    self.enqueueMetrics { log, sessionID in
                        await log.beginEncounter(sessionID: sessionID, encounterID: encounterID,
                                                 at: confirmedAt, uptime: uptime)
                    }
                    self.oneCardScanIntervals[encounterID] = PerformanceSignpost.beginInterval(
                        "oneCardScan",
                        id: PerformanceSignpost.makeID(),
                        "encounter=\(encounterID.uuidString)"
                    )
                }
                self.cancelSuccessHold()
                self.clearLookupNote()
                if self.purpose == .collection {
                    // Keep the recognition acknowledgement visible across the
                    // identity and persistence gap. The message is upgraded to
                    // "Saving..." only once a collection write is authorized.
                    self.dismissReceipt()
                    self.scanAcknowledgement = ScanAcknowledgement(
                        encounterID: encounterID,
                        subject: subject,
                        phase: .recognized
                    )
                    self.recognitionCount += 1
                    // Slab mode already gives this haptic when its footer
                    // identity becomes stable, while the label is still being
                    // read. Avoid a second "recognized" haptic after the
                    // label gate completes.
                    if subject.slab == nil {
                        self.feedback.recognized()
                    }
                    self.diagnostic("recognitionAcknowledgement")
                }
                if let state = self.heldRepeatAuthorizationState,
                   authorizationID == Optional(state.authorization.id) {
                    // The scanner has consumed the one-shot permit. Keep its
                    // identity attached through print-run/finish resolution;
                    // the scanner-owned deadline has already been detached.
                    self.heldRepeatAuthorizationState = HeldRepeatAuthorizationState(
                        authorization: state.authorization,
                        offer: state.offer,
                        wasConsumedByEncounter: true
                    )
                } else if self.heldRepeatAuthorizationState != nil {
                    // Another confirmed card dismisses the old offer and any
                    // still-pending tap. The scanner has already cancelled its
                    // permit before emitting this encounter.
                    self.clearHeldRepeatState()
                }
                if let offer = self.heldDuplicateOffer,
                   offer.encounterID != encounterID ||
                   offer.suppressionKey != subject.suppressionKey {
                    self.heldDuplicateOffer = nil
                    self.diagnostic("heldDuplicateOfferDismissedByDifferentCard")
                }
                if let deferred = self.deferredHeldDuplicateOffer,
                   deferred.encounterID != encounterID {
                    self.deferredHeldDuplicateOffer = nil
                }
                if self.catalogMissSuppressionKey != nil,
                   self.catalogMissSuppressionKey != subject.suppressionKey {
                    self.catalogMissSuppressionKey = nil
                }
                self.enqueueIdentification(
                    subject,
                    encounterID: encounterID,
                    heldRepeatAuthorizationID: authorizationID,
                    purpose: token?.purpose,
                    generation: token?.generation,
                    tradeDestination: token?.tradeDestination
                )
            }
        }
        scanner.onConfirmedSubjectCandidate = handleConfirmedCandidate

        scanner.onGradedSlabCertificationRefined = { [weak self] encounterID, previous, updated in
            Task { @MainActor in
                self?.receiveGradedSlabCertificationRefinement(
                    encounterID: encounterID,
                    previous: previous,
                    updated: updated
                )
            }
        }

        scanner.onPostCommitSlabEvidence = { [weak self] encounterID, evidence in
            Task { @MainActor in
                self?.receivePostCommitSlabEvidence(encounterID: encounterID, evidence: evidence)
            }
        }

        scanner.onHeldRepeatAuthorizationTerminated = { [weak self] authorizationID, outcome in
            Task { @MainActor in
                guard let self,
                      self.heldRepeatAuthorizationState?.authorization.id == authorizationID else { return }
                switch outcome {
                case .consumed:
                    guard let state = self.heldRepeatAuthorizationState else { return }
                    self.heldRepeatAuthorizationState = HeldRepeatAuthorizationState(
                        authorization: state.authorization,
                        offer: state.offer,
                        wasConsumedByEncounter: true
                    )
                case .expired, .rejected, .cancelled:
                    self.heldRepeatAuthorizationState = nil
                    self.heldDuplicateOffer = nil
                }
            }
        }

        scanner.onSpatialResetProof = { [weak self] proof in
            Task { @MainActor in
                self?.receiveSpatialResetProof(proof)
            }
        }

        scanner.onCameraInterruption = { [weak self] in
            Task { @MainActor in
                self?.cameraInterruptionStarted()
            }
        }
        scanner.onCameraInterruptionEnded = { [weak self] in
            Task { @MainActor in
                self?.recognitionEligibility.isCameraInterrupted = false
                self?.resumeRecognitionIfPossible()
            }
        }
        scanner.onRecognitionPausedWhileLive = { [weak self] in
            Task { @MainActor in
                self?.recoverRecognitionIfStalled()
            }
        }

        scanner.onLatchHolding = { [weak self] subject, encounterID in
            MainActor.assumeIsolated {
                self?.offerHeldDuplicate(for: subject, encounterID: encounterID)
            }
        }

        scanner.onLatchReleased = { [weak self] encounterID, suppressionKey in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let offer = self.heldDuplicateOffer,
                   offer.suppressionKey == suppressionKey,
                   encounterID == nil || offer.encounterID == encounterID {
                    self.heldDuplicateOffer = nil
                }
                if let deferred = self.deferredHeldDuplicateOffer,
                   deferred.subject.suppressionKey == suppressionKey,
                   encounterID == nil || deferred.encounterID == encounterID {
                    self.deferredHeldDuplicateOffer = nil
                }
                if self.catalogMissSuppressionKey == suppressionKey {
                    self.catalogMissSuppressionKey = nil
                }
            }
        }

        if let catalogCoordinator {
            let scanner = self.scanner
            let catalog = self.catalog
            pokemonCatalogTask = Task { @MainActor [weak self] in
                // Register before loading so an activation racing the initial
                // read cannot be lost between the bundled seed and the
                // persisted/current release.
                let events = await catalogCoordinator.activationEvents()
                await catalogCoordinator.loadPersistedOrBundled()
                let initialRegistry = await catalogCoordinator.registry
                let checklistEntries = await PokemonChecklistStore.shared.mergedEntries()
                let knownOfficialCounts = { (registry: PokemonCatalogRegistry) in
                    var counts = registry.descriptors.reduce(into: [String: Int]()) {
                        counts, descriptor in
                        guard let count = descriptor.officialCount else { return }
                        counts[descriptor.providerSetID.lowercased()] = count
                    }
                    for entry in checklistEntries {
                        let providerID = entry.providerID.lowercased()
                        if let count = entry.officialCount
                            ?? registry.officialCount(forProviderSetID: providerID) {
                            counts[providerID] = count
                        }
                    }
                    return counts
                }
                let initialOfficialCounts = knownOfficialCounts(initialRegistry)
                do {
                    guard let self, !Task.isCancelled else { return }
                    self.currentPokemonRegistry = initialRegistry
                    self.currentPokemonOfficialCounts = initialOfficialCounts
                    scanner.usePokemonRegistry(
                        initialRegistry,
                        knownOfficialCounts: initialOfficialCounts
                    )
                    await catalog.updateRegistry(initialRegistry)
                    await self.reloadUnresolvedScans(registry: initialRegistry)
                    await self.reconcileUnverifiedReports(registry: initialRegistry)
                }

                for await event in events {
                    guard let self, !Task.isCancelled else { return }
                    self.currentPokemonRegistry = event.registry
                    let officialCounts = knownOfficialCounts(event.registry)
                    self.currentPokemonOfficialCounts = officialCounts
                    scanner.usePokemonRegistry(
                        event.registry,
                        knownOfficialCounts: officialCounts
                    )
                    await catalog.updateRegistry(event.registry)
                    await self.reloadUnresolvedScans(registry: event.registry)
                    await self.reconcileUnverifiedReports(registry: event.registry)
                }
            }
        }

        if let magicCatalogCoordinator {
            magicCatalogTask = Task { @MainActor [weak self] in
                let events = await magicCatalogCoordinator.activationEvents()
                await magicCatalogCoordinator.loadPersistedOrBundled()
                let initialRegistry = await magicCatalogCoordinator.registry
                do {
                    guard let self, !Task.isCancelled else { return }
                    self.magicSetDefinitions = initialRegistry.scannerDefinitions
                    self.installMagicDefinitions(initialRegistry.scannerDefinitions)
                    await self.reloadUnresolvedScans(registry: self.currentPokemonRegistry)
                }

                for await event in events {
                    guard let self, !Task.isCancelled else { return }
                    guard event.scannerProjectionChanged else { continue }
                    self.magicSetDefinitions = event.registry.scannerDefinitions
                    self.installMagicDefinitions(event.registry.scannerDefinitions)
                    await self.reloadUnresolvedScans(registry: self.currentPokemonRegistry)
                }
            }
        }
    }

    deinit {
        pokemonCatalogTask?.cancel()
        magicCatalogTask?.cancel()
        tradeQuoteTask?.cancel()
        for task in gameCatalogTasks.values { task.cancel() }
    }

    func observeCatalogActivations(_ sources: [any GameCatalogActivationSource]) {
        for source in sources where gameRegistry.supports(source.game, .scan) {
            guard gameCatalogTasks[source.game] == nil else { continue }
            gameCatalogTasks[source.game] = Task { @MainActor [weak self] in
                let events = await source.activationSnapshots()
                if let initial = await source.currentSnapshot(), !Task.isCancelled {
                    await self?.installCatalogSnapshot(initial, for: source.game)
                }
                for await snapshot in events {
                    guard !Task.isCancelled else { return }
                    await self?.installCatalogSnapshot(snapshot, for: source.game)
                }
            }
        }
    }

    private func installCatalogSnapshot(_ snapshot: GameCatalogSnapshot, for game: CardGame) async {
        guard snapshot.catalog.game == game, snapshot.recognizer.game == game,
              snapshot.revision > (gameCatalogRevisions[game] ?? -1) else { return }
        gameCatalogRevisions[game] = snapshot.revision
        // Catalog first: frames already carrying old semantics fail safely.
        // The frame queue swaps the recognizer between observations.
        await catalog.install(snapshot.catalog)
        gameRegistry = gameRegistry.replacingVariantPolicy(snapshot.variantPolicy, for: game)
        if let lock = finishLocks[game], !snapshot.variantPolicy.lockOptions.contains(lock) {
            finishLocks.removeValue(forKey: game)
        }
        scanner.useRecognitionAdapter(snapshot.recognizer)
        await reloadUnresolvedScans(registry: currentPokemonRegistry)
    }

    private var currentConfirmationToken: ScannerConfirmationToken? {
        guard isScannerSessionActive,
              recognitionEligibility.allowsRecognition else { return nil }
        return ScannerConfirmationToken(
            sessionID: scannerSessionID,
            generation: scanGeneration,
            purpose: purpose,
            subjectMode: subjectMode,
            visibilityEpoch: visibilityEpoch,
            tradeDestination: purpose == .tradeAnalyzer ? tradeDraft.destination : nil
        )
    }

    private func updateScannerConfirmationContext() {
        scanner.updateConfirmationContext(currentConfirmationToken)
    }

    // MARK: - Session lifecycle

    func start(
        context: ModelContext,
        isSceneActive: Bool = true,
        startCamera: Bool = true,
        shouldRefreshMagicDirectory: Bool = true,
        summaryStore: ScanSessionSummaryStore? = nil,
        writeCoordinator: DerivedStateWriteCoordinator? = nil,
        storageGeneration: CollectionStorageGeneration? = nil,
        collectionProjection: CollectionProjectionStore? = nil
    ) {
        startsCameraForSession = startCamera
        self.summaryStore = summaryStore
        self.writeCoordinator = writeCoordinator ?? self.writeCoordinator
        if sessionFinalizationTask != nil {
            // `viewDisappeared()` has already stopped recognition, but its
            // finalizer may still be waiting for an in-flight durable write.
            // Starting the next session here would let the old completion
            // append into the new session's arrays.
            pendingSessionStart = PendingSessionStart(
                container: context.container,
                startCamera: startCamera,
                shouldRefreshMagicDirectory: shouldRefreshMagicDirectory,
                summaryStore: summaryStore,
                writeCoordinator: writeCoordinator ?? self.writeCoordinator,
                storageGeneration: storageGeneration,
                collectionProjection: collectionProjection
            )
            recognitionEligibility.isScannerVisible = true
            recognitionEligibility.isSceneActive = isSceneActive
            visibilityEpoch = UUID()
            updateScannerConfirmationContext()
            return
        }
        self.storageGeneration = storageGeneration
        self.collectionProjection = collectionProjection
        storageGenerationToken = storageGeneration?.currentToken()
        let beginsNewSession = !isScannerSessionActive
        CollectionStore.configureGames(gameRegistry, for: context.container)
        if !isScannerSessionActive || collectionWriter == nil {
            isScannerSessionActive = true
            modelContainer = context.container
            let container = context.container
            collectionWriter = Task {
                await ScannerCollectionWriter.makeBackground(modelContainer: container)
            }
        }
        if beginsNewSession {
            scannerSessionID = UUID()
            metricsSessionEnabled = metricsDefaults.bool(forKey: ScanSessionMetricsLog.enabledDefaultsKey)
            let startedAt = Date.now
            enqueueMetrics { log, sessionID in
                await log.beginSession(id: sessionID, enabled: true, at: startedAt)
            }
            visibilityEpoch = UUID()
            sessionUnresolvedIDs.removeAll()
            transientRetryCounts.removeAll()
            subjectMode = .raw
            scanner.setSubjectMode(.raw)
            successCount = 0
            recognitionCount = 0
        }
        beginScannerBulkWriteIfNeeded()
        recognitionEligibility.isScannerVisible = true
        recognitionEligibility.isSceneActive = isSceneActive
        // A fresh visible scanner owns a new camera-session opportunity. If a
        // platform interruption ended while the tab was away, its stale
        // callback must not keep the new session paused forever.
        recognitionEligibility.isCameraInterrupted = false
        updateScannerConfirmationContext()
        // Price Check is an independent, network-paced persistence flow. Keep
        // its quote/price context separate so QuoteCache.save cannot commit or
        // roll back an in-flight collection mutation.
        priceCheckCoordinator = PriceCheckCoordinator(
            context: ModelContext(context.container),
            refreshProvider: priceCheckRefreshProvider,
            quoteService: priceQuoteService,
            gradedResolver: gradedResolver,
            storageIsCurrent: writerContinuation
        )
        drainTradeQuotes()
        feedback.prepare()
        if pokemonCatalogTask == nil {
            scheduleUnresolvedReload(registry: currentPokemonRegistry)
        }
        // Decode the merged Pokémon checklist and resolved-card cache before
        // the first confirmed frame needs either one.
        Task { await catalog.prewarm() }
        if isSceneActive, startCamera {
            scanner.start()
        }

        // Magic's OCR vocabulary is its set directory, so the compiled-in
        // snapshot goes in before the first frame rather than after a network
        // round trip. The camera is useful immediately, and offline.
        installMagicDefinitions(magicSetDefinitions)
        resumeRecognitionIfPossible()
        if shouldRefreshMagicDirectory {
            refreshMagicDirectory()
        }
    }

    /// Leaving the Scan tab is the session boundary. Backgrounding the app is
    /// deliberately handled by `scenePhaseChanged` instead, so an OS lifecycle
    /// transition cannot publish a false departure report.
    /// `useMagicDefinitions` compiles the vocabulary regex on its dedicated
    /// background queue and only then hands it to the vision queue, which
    /// compares it against what is already installed. `start` runs on every
    /// Scan-tab appearance, so that comparison was being paid for with a
    /// compile. Answer the same question here, before the work.
    private func installMagicDefinitions(_ definitions: [MagicSetDefinition]) {
        guard installedMagicDefinitions != definitions else { return }
        installedMagicDefinitions = definitions
        scanner.useMagicDefinitions(definitions)
    }

    func viewDisappeared() {
        scanner.turnOffScanLight()
        let shouldFinalize = isScannerSessionActive && recognitionEligibility.isSceneActive
        recognitionEligibility.isScannerVisible = false
        visibilityEpoch = UUID()
        updateScannerConfirmationContext()
        guard shouldFinalize else {
            endScannerBulkWriteIfNeeded()
            scanner.stop()
            return
        }
        beginSessionFinalization()
    }

    private func beginSessionFinalization() {
        guard sessionFinalizationTask == nil else { return }

        // A write that has already reached the writer is allowed to finish. The
        // final report must describe durable state, not the state visible at the
        // instant the tab disappeared.
        let finalizingSessionID = scannerSessionID
        isScannerSessionActive = false
        invalidatePendingScan()
        scanner.endSession()

        let (drain, completion) = AsyncStream<Void>.makeStream()
        if pendingWriteCounts[finalizingSessionID, default: 0] > 0 {
            finishSessionDrain = completion
        } else {
            completion.finish()
        }
        sessionFinalizationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let timeout = Task {
                try? await Task.sleep(for: Self.sessionFinalizationDrainTimeout)
                if !Task.isCancelled { completion.finish() }
            }
            var iterator = drain.makeAsyncIterator()
            _ = await iterator.next()
            timeout.cancel()
            self.finishSessionDrain = nil

            if self.pendingWriteCounts[finalizingSessionID, default: 0] > 0 {
                // A wedged local write must not make every later Scan visit
                // wait forever. Its eventual completion is fenced by the
                // session token below, so it cannot append into fresh state.
                PerformanceSignpost.signposter.emitEvent("scannerFinalizationTimedOut")
            }

            if let summary = self.makeSessionSummary() {
                self.summaryStore?.publish(summary)
            }
            let endedAt = Date.now
            self.enqueueMetrics { log, sessionID in
                await log.endSession(id: sessionID, at: endedAt)
            }
            self.scannerSessionID = UUID()
            self.clearSessionState()
            let pendingStart = self.pendingSessionStart
            self.pendingSessionStart = nil
            self.sessionFinalizationTask = nil
            self.endScannerBulkWriteIfNeeded()
            guard let pendingStart,
                  self.recognitionEligibility.isScannerVisible else { return }
            self.start(
                context: ModelContext(pendingStart.container),
                isSceneActive: self.recognitionEligibility.isSceneActive,
                startCamera: pendingStart.startCamera,
                shouldRefreshMagicDirectory: pendingStart.shouldRefreshMagicDirectory,
                summaryStore: pendingStart.summaryStore,
                writeCoordinator: pendingStart.writeCoordinator,
                storageGeneration: pendingStart.storageGeneration,
                collectionProjection: pendingStart.collectionProjection
            )
        }
    }

    private func beginTrackedWrite(for sessionID: UUID) {
        pendingWriteCounts[sessionID, default: 0] += 1
    }

    private func endTrackedWrite(for sessionID: UUID) {
        guard let count = pendingWriteCounts[sessionID] else { return }
        if count <= 1 {
            pendingWriteCounts.removeValue(forKey: sessionID)
            if sessionID == scannerSessionID {
                finishSessionDrain?.finish()
            }
        } else {
            pendingWriteCounts[sessionID] = count - 1
        }
    }

    private func makeSessionSummary() -> ScanSessionSummary? {
        let addedCount = sessionScans.count
        let unresolvedCount = unresolvedScans.filter { sessionUnresolvedIDs.contains($0.id) }.count
        guard addedCount > 0 || unresolvedCount > 0 else { return nil }

        let value = sessionKnownValue
        return ScanSessionSummary(
            addedCount: addedCount,
            knownValue: value.total,
            unpricedCount: sessionScans.count - value.pricedCount,
            unresolvedCount: unresolvedCount
        )
    }

    /// The value of this visit's adds, from the same per-scan quotes the
    /// receipts showed. The live session pill and the departure summary share
    /// it so the number never disagrees between the two. A non-USD quote stays
    /// visible on its receipt but counts as unpriced, matching the portfolio.
    var sessionKnownValue: (total: Money, pricedCount: Int) {
        let prices = sessionScans.compactMap { scan -> Money? in
            guard case let .price(price) = scan.price else { return nil }
            return PortfolioPriceEligibility.eligibleUnitPrice(
                amount: price.unitMarketPriceUSD,
                currencyCode: price.currencyCode
            )
        }
        return (prices.sum(), prices.count)
    }

    private func persistUnresolvedScans() {
#if DEBUG
        guard !usesInMemoryScreenshotFixtures else { return }
#endif
        // A load must merge earlier disk records before acknowledging its
        // token. Keep new encounters in memory until the serialized reloads
        // settle; their final merge schedules the complete durable snapshot.
        guard unresolvedReloadTask == nil else { return }
        let store = unresolvedScanStore
        let scans = unresolvedScans
        let revision = unresolvedPersistenceRevision
        let completingLoadID = unresolvedLoadID
        let previous = unresolvedPersistenceTask
        unresolvedPersistenceTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, revision == self.unresolvedPersistenceRevision else { return }
            let didPersist = await store.save(scans, completingLoadID: completingLoadID)
            if didPersist, self.unresolvedLoadID == completingLoadID {
                self.unresolvedLoadID = nil
            }
            guard !didPersist,
                  revision == self.unresolvedPersistenceRevision else { return }
            self.show(ScanNote(
                text: "Needs attention could not be saved on this device.",
                tone: .problem
            ))
        }
    }

    private func reloadUnresolvedScans(registry: PokemonCatalogRegistry) async {
        await enqueueUnresolvedReload(registry: registry).value
    }

    private func enqueueUnresolvedReload(registry: PokemonCatalogRegistry) -> Task<Void, Never> {
        let previous = unresolvedReloadTask
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            let merged = await self.mergeUnresolvedScans(registry: registry)
            guard self.unresolvedReloadID == id else { return }
            self.unresolvedReloadTask = nil
            self.unresolvedReloadID = nil
            if merged { self.persistUnresolvedScans() }
            self.unresolvedRemovedDuringReload.removeAll()
        }
        unresolvedReloadID = id
        unresolvedReloadTask = task
        return task
    }

    private func mergeUnresolvedScans(registry: PokemonCatalogRegistry) async -> Bool {
        while true {
            let revision = unresolvedPersistenceRevision
            let pendingSave = unresolvedPersistenceTask
            await pendingSave?.value
            guard revision == unresolvedPersistenceRevision else { continue }

            let loaded = await unresolvedScanStore.loadResult(
                registry: registry,
                magicDefinitions: magicSetDefinitions,
                gameCatalogAdapters: await catalog.registeredGameCatalogAdapters
            )
            guard revision == unresolvedPersistenceRevision else { continue }
#if DEBUG
            guard !usesInMemoryScreenshotFixtures else { return false }
#endif

            let stored: [UnresolvedScan]
            let loadID: UUID?
            switch loaded {
            case .missing: stored = []; loadID = nil
            case let .loaded(scans, token): stored = scans; loadID = token
            case .failed:
                show(ScanNote(
                    text: "Earlier Needs attention work could not be loaded. New changes remain in memory until storage can be read.",
                    tone: .problem
                ))
                return false
            }

            var combined = stored.filter { !unresolvedRemovedDuringReload.contains($0.id) }
            for runtime in unresolvedScans {
                guard let index = combined.firstIndex(where: { $0.id == runtime.id }) else {
                    combined.append(runtime)
                    continue
                }
                let restored = combined[index]
                let hints = UnresolvedScan.mergedHints(
                    restored.candidateHints + runtime.candidateHints,
                    candidates: restored.candidates + runtime.candidates
                )
                var candidatesByID: [String: PokemonCatalogCardIdentity] = [:]
                for candidate in restored.candidates + runtime.candidates {
                    candidatesByID[candidate.providerID.lowercased()] = candidate
                }
                combined[index] = UnresolvedScan(
                    id: restored.id,
                    subject: ScanSubject(identifier: runtime.identifier, slab: runtime.subject.slab,
                        inferredNameReadings: runtime.subject.inferredNameReadings,
                        printedEdition: .merged([restored.subject.printedEdition, runtime.subject.printedEdition])),
                    reason: runtime.reason,
                    createdAt: min(restored.createdAt, runtime.createdAt),
                    candidates: Array(candidatesByID.values),
                    printingCandidates: runtime.printingCandidates.isEmpty
                        ? restored.printingCandidates : runtime.printingCandidates,
                    requestEvidence: UnresolvedScanRequestEvidence(
                        catalogIdentifier: runtime.requestEvidence.catalogIdentifier,
                        titleReadings: Array(Set(
                            restored.requestEvidence.titleReadings
                                + runtime.requestEvidence.titleReadings
                        )).sorted()
                    ),
                    pendingCommit: runtime.pendingCommit ?? restored.pendingCommit,
                    isAdditionalCopy: runtime.isAdditionalCopy,
                    isReadOnly: restored.isReadOnly,
                    storedDisplayIdentifier: restored.isReadOnly
                        ? restored.displayIdentifier
                        : nil,
                    candidateHints: hints,
                    mergeSessionID: restored.mergeSessionID ?? runtime.mergeSessionID,
                    resolvedProviderID: runtime.resolvedProviderID ?? restored.resolvedProviderID
                )
            }
            var seenIDs: Set<UUID> = []
            let deduplicated = combined.filter { seenIDs.insert($0.id).inserted }
            unresolvedLoadID = loadID
            unresolvedScans = deduplicated.sorted { $0.createdAt < $1.createdAt }
            return true
        }
    }

    private func scheduleUnresolvedReload(registry: PokemonCatalogRegistry) {
        _ = enqueueUnresolvedReload(registry: registry)
    }

    private func clearSessionState() {
        for encounterID in Array(oneCardScanIntervals.keys) {
            endOneCardScan(encounterID: encounterID, outcome: "session-ended")
        }
        pendingChoice = nil
        pendingPrintRunChoice = nil
        pendingIdentityChoice = nil
        pendingDuplicateConfirmation = nil
        heldDuplicateOffer = nil
        pendingGradedVariantCorrection = nil
        dismissSlabConversionOffer()
        pendingPostCommitSlabEvidence.removeAll()
        pendingPostCommitSlabEvidenceOrder.removeAll()
        gradedBindingScanIDs.removeAll()
        scanAcknowledgement = nil
        receipt = nil
        quoteRefreshTask?.cancel()
        quoteRefreshTask = nil
        activeQuoteRefreshID = nil
        priceCheckResult = nil
        presentedPriceCheckSubject = nil
        sessionScans.removeAll()
        committedSessionHistory.removeAll()
        pendingGradedCertificationRefinements.removeAll()
        gradedCertificationRefinementsInFlight.removeAll()
        spatialResetProofs.removeAll()
        deferredHeldDuplicateOffer = nil
        catalogMissSuppressionKey = nil
        heldRepeatAuthorizationState = nil
        cancelSuccessHold()
    }

    private func beginScannerBulkWriteIfNeeded() {
        guard !scannerBulkWriteActive, let coordinator = writeCoordinator else { return }
        coordinator.beginBulkWrite()
        activeScannerBulkWriteCoordinator = coordinator
        scannerBulkWriteActive = true
    }

    private func endScannerBulkWriteIfNeeded() {
        guard scannerBulkWriteActive else { return }
        scannerBulkWriteActive = false
        activeScannerBulkWriteCoordinator?.endBulkWrite()
        activeScannerBulkWriteCoordinator = nil
    }

    func scenePhaseChanged(isActive: Bool, isBackgrounded: Bool = true) {
        recognitionEligibility.isSceneActive = isActive
        visibilityEpoch = UUID()
        updateScannerConfirmationContext()
        if isActive {
            // Returning to the foreground is itself a valid recovery boundary;
            // recognition must not depend on AVCaptureSession delivering its
            // separate interruption-ended notification.
            recognitionEligibility.isCameraInterrupted = false
            updateScannerConfirmationContext()
            if recognitionEligibility.isScannerVisible {
                if startsCameraForSession { scanner.start() }
                // `start()` restores the capture session, but it deliberately
                // does not change the recognition pause state. The inactive
                // transition pauses recognition before returning to the
                // background, so foreground recovery must pass through the
                // same eligibility gate as every other resume path.
                resumeRecognitionIfPossible()
            }
            if let result = priceCheckResult,
               result.quoteState == .checking,
               !result.isRefreshing {
                refreshPriceCheckQuote()
            }
            return
        }
        // Control Center, a system alert or the app switcher covers the
        // viewfinder. Returning starts with the light off.
        scanner.turnOffScanLight()
        if isBackgrounded {
            invalidatePendingScan()
        } else {
            // System overlays pause recognition without discarding an already
            // identified card's pending decision or undo receipt.
            scanner.pauseRecognition()
        }
    }

    private func cameraInterruptionStarted() {
        recognitionEligibility.isCameraInterrupted = true
        visibilityEpoch = UUID()
        updateScannerConfirmationContext()
        // Capture may also report an interruption while a system overlay has
        // made the scene inactive. The scene's background transition owns the
        // invalidation in that case.
        guard recognitionEligibility.isSceneActive else {
            scanner.pauseRecognition()
            return
        }
        invalidatePendingScan()
        show(ScanNote(text: "Camera interrupted — scan again when it returns", tone: .info))
    }

    /// A sheet is the one place the scanner should stop looking: the user is
    /// deliberately elsewhere, and a card added behind a sheet would be a card
    /// nobody saw being added.
    func pauseForPresentation() {
        recognitionEligibility.isBlockedByPresentation = true
        visibilityEpoch = UUID()
        updateScannerConfirmationContext()
        cancelSuccessHold()
        dismissReceipt()
        scanner.pauseRecognition()
        scanner.turnOffScanLight()
    }

    /// Settings can start exclusive collection operations. Release the
    /// scanner's session-wide write interval while that sheet is presented so
    /// those operations are not rejected merely because Scan is visible.
    func pauseForSettingsPresentation() {
        pauseForPresentation()
        endScannerBulkWriteIfNeeded()
    }

    func resumeAfterPresentation() {
        recognitionEligibility.isBlockedByPresentation = false
        settingsDismissed()
    }

    func resumeAfterSettingsPresentation() {
        if recognitionEligibility.isScannerVisible,
           writeCoordinator?.activeExclusiveOperation == nil {
            beginScannerBulkWriteIfNeeded()
        }
        resumeAfterPresentation()
    }

    /// Settings may be opened from either the scanner chrome or a nested Price
    /// Check result sheet. Re-read the live preference and credential state
    /// when either path closes; `shouldAutoRefresh` is intentionally one-shot
    /// and cannot represent this later user action.
    func settingsDismissed() {
        recognitionEligibility.isBlockedByPresentation = false
        visibilityEpoch = UUID()
        updateScannerConfirmationContext()
        feedback.prepare()
        resumeRecognitionIfPossible()
        guard let result = priceCheckResult,
              !result.isRefreshing,
              result.isBlockedOnFallbackSettings,
              UserDefaults.standard.bool(forKey: "usesPriceFallback"),
              PriceVendorCredentials.hasKey else { return }
        refreshPriceCheckQuote()
    }

    func dismissPriceCheckResult() {
        recognitionEligibility.isBlockedByPresentation = false
        visibilityEpoch = UUID()
        updateScannerConfirmationContext()
        let dismissedSubject = priceCheckResult?.resolvedScan.request.subject
            ?? presentedPriceCheckSubject
        cancelPriceCheckRefresh()
        priceCheckResult = nil
        presentedPriceCheckSubject = nil
        if let dismissedSubject {
            scanner.allowRecheck(of: dismissedSubject)
        }
        feedback.prepare()
        resumeRecognitionIfPossible()
    }

    // MARK: - Controls

    func setPurpose(_ newPurpose: ScanPurpose) {
        guard newPurpose != purpose else { return }

        invalidatePendingScan()
        purpose = newPurpose
        visibilityEpoch = UUID()
        updateScannerConfirmationContext()
        resumeRecognitionIfPossible()
        feedback.choiceMade()
        UIAccessibility.post(notification: .announcement, argument: "\(newPurpose.title). \(newPurpose.statusText)")
    }

    func setTradeScanSide(_ side: TradeSide) {
        guard purpose == .tradeAnalyzer, tradeDraft.scanSide != side else { return }
        tradeDraft.scanSide = side
        updateScannerConfirmationContext()
        feedback.choiceMade()
        UIAccessibility.post(notification: .announcement, argument: "Scanning cards you \(side == .give ? "give" : "receive")")
    }

    var canOpenTradeReview: Bool {
        purpose == .tradeAnalyzer && !isProcessingIdentification && identificationQueue.isEmpty
            && pendingChoice == nil && pendingIdentityChoice == nil && pendingPrintRunChoice == nil
    }

    func undoLatestTradeScan() {
        guard let entry = tradeDraft.latest else { return }
        tradeDraft.undoLatestScan()
        feedback.undone()
        UIAccessibility.post(notification: .announcement, argument: "Undid scan of \(entry.result.card.name)")
    }

    func setTradeQuantity(_ quantity: Int, for id: TradeEntry.ID) {
        guard (1...CollectionQuantityLimits.maximum).contains(quantity),
              let index = tradeDraft.entries.firstIndex(where: { $0.id == id }) else { return }
        tradeDraft.entries[index].quantity = quantity
    }

    func moveTradeEntry(_ id: TradeEntry.ID) {
        guard let index = tradeDraft.entries.firstIndex(where: { $0.id == id }) else { return }
        tradeDraft.entries[index].side = tradeDraft.entries[index].side.opposite
    }

    func removeTradeEntry(_ id: TradeEntry.ID) { tradeDraft.remove(id) }

    func restoreTradeEntry() {
        tradeDraft.restore()
        drainTradeQuotes()
    }

    func forgetTradeRemoval() {
        guard tradeDraft.removedName != nil else { return }
        tradeDraft.forgetRemoval()
    }

    func setTradeCash(_ amount: Money, on side: TradeSide) {
        guard amount.isValid, amount >= .zero, amount.tenThousandths % 100 == 0 else { return }
        tradeDraft.cash[side] = amount
    }

    func balanceTrade() { tradeDraft.balance() }

    /// Nil, or 100, is market value; anything outside 1–99 is ignored.
    func setTradeVendorRate(_ percent: Int?) {
        guard let percent, percent != 100 else { tradeDraft.vendorRate = nil; return }
        guard TradeDraft.vendorRates.contains(percent) else { return }
        tradeDraft.vendorRate = percent
    }

    func clearTrade() {
        tradeQuoteTask?.cancel()
        tradeQuoteTask = nil
        tradeRetryChecks.removeAll()
        tradeDraft = TradeDraft()
        if purpose == .tradeAnalyzer {
            invalidatePendingScan()
            resumeRecognitionIfPossible()
        }
    }

    func setSubjectMode(_ newMode: ScanSubjectMode) {
        guard newMode != subjectMode else { return }

        invalidatePendingScan()
        subjectMode = newMode
        visibilityEpoch = UUID()
        updateScannerConfirmationContext()
        scanner.setSubjectMode(newMode)
        resumeRecognitionIfPossible()
        dismissSlabConversionOffer()
        pendingPostCommitSlabEvidence.removeAll()
        pendingPostCommitSlabEvidenceOrder.removeAll()
        feedback.choiceMade()
        UIAccessibility.post(
            notification: .announcement,
            argument: "Scanning mode: \(newMode.title)"
        )
    }

    private func invalidatePendingScan() {
        fileInterruptedWork()
        // Cancellation is an invalidation boundary, not a reinterpretation.
        // Existing completions are allowed to finish their network work but can
        // no longer affect any UI or destination.
        for encounterID in Array(oneCardScanIntervals.keys) {
            endOneCardScan(encounterID: encounterID, outcome: "invalidated")
        }
        scanGeneration += 1
        updateScannerConfirmationContext()
        cancelPriceCheckRefresh()
        identificationTask?.cancel()
        identificationTask = nil
        resetIdentificationProgress()
        activeIdentificationRequestID = nil
        activeIdentificationRequest = nil
        pendingResolutionRequests.removeAll()
        isProcessingIdentification = false
        identificationQueue.removeAll()
        pendingChoice = nil
        pendingPrintRunChoice = nil
        pendingIdentityChoice = nil
        pendingDuplicateConfirmation = nil
        pendingGradedVariantCorrection = nil
        spatialResetProofs.removeAll()
        deferredHeldDuplicateOffer = nil
        catalogMissSuppressionKey = nil
        clearHeldRepeatState()
        cancelSuccessHold()
        receiptTask?.cancel()
        receipt = nil
        noteTask?.cancel()
        note = nil
        scanAcknowledgement = nil
        scanner.invalidateSpatialContinuity()
        scanner.pauseRecognition()
    }

    private func fileInterruptedWork() {
        guard purpose == .collection else { return }
        var filed: Set<UUID> = []
        func file(_ request: ScanRequest, candidates: [PokemonCatalogCardIdentity] = [],
                  printingCandidates: [PhysicalPrintingCandidate] = [],
                  pendingCommit: CollectionCommitCandidate? = nil, isAdditionalCopy: Bool = false) {
            guard authorizedWriteRowIDs[request.id] == nil,
                  filed.insert(request.id).inserted else { return }
            // Until a write is authorized, an existing failed save still owns
            // its resolved candidate and duplicate-check recovery path.
            if let rowID = request.unresolvedScanID,
               let row = unresolvedScans.first(where: { $0.id == rowID }),
               case .saveFailed = row.reason, row.pendingCommit != nil {
                return
            }
            // A consumed held permit still represents an extra-copy intent
            // while lookup/choices are pending. Recovery must ask for that
            // confirmation again rather than reinterpret it as an ordinary scan.
            let heldCopyIntent = heldRepeatAuthorizationState.map { state in
                state.wasConsumedByEncounter
                    && request.heldRepeatAuthorizationID == state.authorization.id
                    && request.subject.suppressionKey == state.offer.suppressionKey
            } ?? false
            fileUnresolved(request: request, reason: .interrupted, candidates: candidates,
                           printingCandidates: printingCandidates,
                           pendingCommit: pendingCommit, isAdditionalCopy: isAdditionalCopy || heldCopyIntent)
        }
        // Choices hold richer identity evidence than the original request.
        if let pending = pendingChoice {
            file(pending.request, candidates: pokemonIdentity(for: pending.card).map { [$0] } ?? [])
        }
        if let pending = pendingPrintRunChoice {
            file(pending.request, candidates: pokemonIdentity(for: pending.card).map { [$0] } ?? [])
        }
        if let pending = pendingIdentityChoice {
            file(pending.request, candidates: pending.candidates, printingCandidates: pending.displayCandidates)
        }
        if let pending = pendingDuplicateConfirmation {
            file(scanRequest(for: pending.candidate),
                 candidates: pokemonIdentity(for: pending.candidate.card).map { [$0] } ?? [],
                 pendingCommit: pending.candidate, isAdditionalCopy: true)
        }
        for pending in pendingResolutionRequests.values {
            file(pending.request, isAdditionalCopy: pending.isAdditionalCopy)
        }
        if let request = activeIdentificationRequest { file(request) }
        for request in identificationQueue { file(request) }
    }

    private func receiveSpatialResetProof(_ proof: SpatialResetProof) {
        guard !spatialResetProofs.contains(where: { $0.id == proof.id }) else { return }

        // Spatial proof is the stronger, one-shot duplicate path. A held-card
        // offer cannot remain actionable once that proof takes over. Keep an
        // already-tapped authorization alive: the proof may have been queued
        // by the old tracker just before the tap, or may belong to the newly
        // authorized encounter while catalog choices are still pending.
        heldDuplicateOffer = nil

        // A tracker can exit while its catalog resolution is still in flight.
        // Once that resolution has committed, attach the already-observed proof
        // to the new presentation token instead of losing the evidence at the
        // generation boundary.
        if proof.presentationToken == nil,
           let committed = committedSessionHistory.first(where: {
               $0.encounterID == proof.encounterID
           }) {
            spatialResetProofs.append(
                SpatialResetProof(
                    id: proof.id,
                    encounterID: proof.encounterID,
                    presentationToken: committed.presentationToken
                )
            )
        } else {
            spatialResetProofs.append(proof)
        }
    }

    /// Keep only evidence that can still be tied to a committed presentation or
    /// a pending encounter. A provisional proof (nil presentation token) is
    /// valid only while its encounter is still awaiting a terminal outcome.
    private func pruneSpatialResetProofsToLiveHistory() {
        spatialResetProofs.removeAll { proof in
            if let presentationToken = proof.presentationToken {
                return !committedSessionHistory.contains {
                    $0.encounterID == proof.encounterID
                        && $0.presentationToken == presentationToken
                }
            }
            return oneCardScanIntervals[proof.encounterID] == nil
        }
    }

    private func takeDuplicateEvidence(_ evidence: DuplicateEvidence) -> DuplicateEvidence? {
        switch evidence {
        case .needsAttention:
            return nil // Recovery prompts never originate in camera routing.
        case let .spatialExit(proof):
            guard let index = spatialResetProofs.firstIndex(where: { $0.id == proof.id }) else {
                return nil
            }
            return .spatialExit(spatialResetProofs.remove(at: index))
        }
    }

    private func prepareFinishChoiceDuplicate(
        for identity: ConsecutiveScanIdentity
    ) -> FinishChoiceDuplicatePreflight {
        let decision = CollectionCandidateRoutingPolicy.decision(
            for: identity,
            previous: committedSessionHistory.last,
            history: committedSessionHistory,
            proofs: spatialResetProofs
        )
        switch decision {
        case .automatic:
            return .ordinary
        case .suppress:
            return .suppress
        case let .duplicate(evidence):
            guard let previous = committedSessionHistory.reversed().first(where: {
                $0.identity.matchesForDuplicateSuppression(identity)
            }),
            let consumedEvidence = takeDuplicateEvidence(evidence) else {
                return .suppress
            }
            let previousFinishLabel = sessionScans.first(where: {
                $0.id == previous.id
            }).map(\.duplicateDisplayLabel)
            return .duplicate(
                PendingDuplicateChoiceContext(
                    evidence: consumedEvidence,
                    previousScanID: previous.id,
                    previousPresentationToken: previous.presentationToken,
                    previousFinishLabel: previousFinishLabel
                )
            )
        }
    }

    private func isValidDuplicateChoiceContext(
        _ context: PendingDuplicateChoiceContext,
        for candidate: CollectionCommitCandidate
    ) -> Bool {
        isValidDuplicateEvidence(
            context.evidence,
            previousScanID: context.previousScanID,
            previousPresentationToken: context.previousPresentationToken,
            candidateIdentity: candidate.identity
        )
    }

    private func isValidDuplicateEvidence(
        _ evidence: DuplicateEvidence,
        previousScanID: RecentScan.ID,
        previousPresentationToken: UUID,
        candidateIdentity: ConsecutiveScanIdentity
    ) -> Bool {
        if case let .needsAttention(rowID) = evidence {
            guard let row = unresolvedScans.first(where: { $0.id == rowID }),
                  row.isAdditionalCopy else { return false }
            return row.pendingCommit.map { $0.identity == candidateIdentity } ?? false
        }
        guard let previousIndex = committedSessionHistory.firstIndex(where: {
            $0.id == previousScanID && $0.presentationToken == previousPresentationToken
        }),
        committedSessionHistory[previousIndex].identity.matchesForDuplicateSuppression(candidateIdentity) else {
            return false
        }
        let previous = committedSessionHistory[previousIndex]
        switch evidence {
        case .needsAttention:
            return false
        case let .spatialExit(proof):
            if let token = proof.presentationToken {
                return token == previous.presentationToken
            }
            return proof.encounterID == previous.encounterID
        }
    }

    /// Turns the latch's one-time held signal into a nonblocking offer only
    /// after the current encounter is acknowledged and the identification
    /// pipeline is idle. An older same-key presentation is never enough on its
    /// own because it could belong to an encounter still being resolved.
    /// The offer is a UI affordance; it does not itself change scanner state or
    /// collection quantity.
    private func offerHeldDuplicate(for subject: ScanSubject, encounterID: UUID?) {
        guard isScannerSessionActive, purpose == .collection,
              heldDuplicateOffer == nil,
              heldRepeatAuthorizationState == nil,
              let encounterID else { return }

        // Diagnostic only: this rebuilds a lookup from the whole session on
        // every latch-hold announcement. The metadata carries `sessionScans`'
        // size so an Instruments trace can show directly whether this
        // operation's cost grows with how long the current session has run,
        // rather than staying flat.
        let offerHeldDuplicateState = PerformanceSignpost.beginInterval(
            "offerHeldDuplicateRebuild",
            id: PerformanceSignpost.makeID(),
            "sessionScans=\(sessionScans.count)"
        )
        let recentByID = Dictionary(uniqueKeysWithValues: sessionScans.map { ($0.id, $0) })
        let history = committedSessionHistory.compactMap { committed -> HeldDuplicatePublicationHistoryEntry? in
            guard let scan = recentByID[committed.id] else { return nil }
            return HeldDuplicatePublicationHistoryEntry(
                committed: committed,
                suppressionKey: scan.subject.suppressionKey
            )
        }
        // The rebuild above is the O(sessionScans.count) part; everything after
        // this point is bounded by `committedSessionHistory`'s small cap, so the
        // interval closes here rather than at function exit.
        PerformanceSignpost.endInterval(
            "offerHeldDuplicateRebuild",
            offerHeldDuplicateState,
            "sessionScans=\(sessionScans.count)"
        )

        switch HeldDuplicateOfferPublicationPolicy.decision(
            for: subject.suppressionKey,
            encounterID: encounterID,
            history: history
        ) {
        case .deferUntilCommit, .publish:
            // Another card can still be resolving when the scanner re-engages
            // a committed encounter. Keep the signal until the pipeline is idle.
            deferredHeldDuplicateOffer = DeferredHeldDuplicateOffer(
                subject: subject,
                encounterID: encounterID
            )
            drainDeferredHeldDuplicateOfferIfPossible()
        case .suppress:
            return
        }
    }

    private var canPublishHeldDuplicateOffer: Bool {
        isScannerSessionActive && purpose == .collection
            && heldDuplicateOffer == nil && heldRepeatAuthorizationState == nil
            && pendingChoice == nil && pendingPrintRunChoice == nil
            && pendingIdentityChoice == nil && pendingDuplicateConfirmation == nil
            && identificationQueue.isEmpty && !isProcessingIdentification
    }

    private func publishHeldDuplicateOffer(
        for subject: ScanSubject,
        encounterID: UUID,
        previous: CommittedSessionScan,
        previousScan: RecentScan
    ) {
        heldDuplicateOffer = HeldDuplicateOffer(
            offerID: UUID(),
            previousScanID: previous.id,
            previousPresentationToken: previous.presentationToken,
            encounterID: encounterID,
            identity: previous.identity,
            suppressionKey: subject.suppressionKey,
            cardName: previousScan.card.name,
            printedIdentifier: previousScan.displayIdentifier
        )
        recordInterruption(.heldDuplicate, encounterID: encounterID)
        diagnostic("heldDuplicateOfferPublished")
    }

    private func clearHeldRepeatState() {
        heldRepeatAuthorizationState = nil
        heldDuplicateOffer = nil
        scanner.cancelHeldRepeatAuthorization()
    }

    /// The safe answer to the duplicate question. It never mutates the
    /// collection, and it only rebinds the candidate tracker if that tracker is
    /// still continuous at the moment the answer is made.
    func chooseSameCard() {
        guard let pending = pendingDuplicateConfirmation else { return }
        pendingDuplicateConfirmation = nil
        endOneCardScan(encounterID: pending.encounterID, outcome: "same-card")
        clearAcknowledgement(for: pending.encounterID)
        spatialResetProofs.removeAll { $0.encounterID == pending.encounterID }
        if case let .needsAttention(rowID) = pending.evidence {
            dismissUnresolved(id: rowID)
            resumeRecognitionIfPossible()
            processNextIdentificationIfPossible()
            return
        }

        guard let previous = committedSessionHistory.first(where: { $0.id == pending.previousScanID }),
              previous.id == pending.previousScanID,
              previous.presentationToken == pending.previousPresentationToken else {
            scanner.keepPresentationSuppressed(encounterID: pending.encounterID)
            resumeRecognitionIfPossible()
            processNextIdentificationIfPossible()
            return
        }

        scanner.rebindProvisionalPresentation(
            encounterID: pending.encounterID,
            presentationToken: previous.presentationToken
        )
        resumeRecognitionIfPossible()
        processNextIdentificationIfPossible()
    }

    /// Takes the pending value before writing, so repeated taps can observe it
    /// only once. This calls the authorized path directly and therefore cannot
    /// be intercepted by duplicate routing a second time.
    func addAnother() {
        guard let pending = pendingDuplicateConfirmation else { return }
        guard isValidDuplicateEvidence(
            pending.evidence,
            previousScanID: pending.previousScanID,
            previousPresentationToken: pending.previousPresentationToken,
            candidateIdentity: pending.candidate.identity
        ) else {
            pendingDuplicateConfirmation = nil
            scanner.keepPresentationSuppressed(encounterID: pending.encounterID)
            endOneCardScan(encounterID: pending.encounterID, outcome: "duplicate-evidence-stale")
            clearAcknowledgement(for: pending.encounterID)
            show(ScanNote(text: "This repeat can no longer be confirmed", tone: .info))
            resumeRecognitionIfPossible()
            processNextIdentificationIfPossible()
            return
        }
        let accepted = beginPendingResolution(request: scanRequest(for: pending.candidate), isAdditionalCopy: true) { [weak self] in
            guard let self else { return }
            let outcome = await self.commitAuthorizedCollectionCandidate(
                pending.candidate,
                authorization: .addAnother
            )
            guard outcome == .committed else {
                guard outcome == .failed else { return }
                self.pendingDuplicateConfirmation = pending
                self.scanner.pauseRecognition()
                return
            }

            self.pruneSpatialResetProofsToLiveHistory()
        }
        guard accepted else {
            reportPendingResolutionRejected()
            return
        }
        pendingDuplicateConfirmation = nil
    }

    /// Creates one short-lived, scanner-verified permit for the card that is
    /// still held. The offer is hidden immediately so a second tap cannot make
    /// another permit while the first verification is in flight.
    func addAnotherHeldCopy() {
        guard purpose == .collection,
              let offer = heldDuplicateOffer,
              heldRepeatAuthorizationState == nil,
              pendingChoice == nil,
              pendingPrintRunChoice == nil,
              pendingIdentityChoice == nil,
              pendingDuplicateConfirmation == nil else { return }

        let authorization = HeldRepeatAuthorization(
            expectedSuppressionKey: offer.suppressionKey,
            expiresAt: CFAbsoluteTimeGetCurrent() + 2.0
        )
        heldRepeatAuthorizationState = HeldRepeatAuthorizationState(
            authorization: authorization,
            offer: offer
        )
        heldDuplicateOffer = nil
        diagnostic("heldRepeatTapCreated")

        scanner.authorizeHeldRepeat(authorization) { [weak self] result in
            Task { @MainActor in
                guard let self,
                      self.heldRepeatAuthorizationState?.authorization.id == authorization.id else { return }
                switch result {
                case .accepted:
                    self.diagnostic("heldRepeatAuthorizationAccepted")
                case .rejected(.expired), .rejected(.recognitionPaused):
                    self.heldRepeatAuthorizationState = nil
                    self.heldDuplicateOffer = offer
                    self.show(ScanNote(text: "Card changed — try again", tone: .info))
                    self.feedback.problem()
                case .rejected(.cardChanged):
                    self.heldRepeatAuthorizationState = nil
                    self.heldDuplicateOffer = offer
                    self.show(ScanNote(text: "Card changed — try again", tone: .info))
                    self.feedback.problem()
                }
            }
        }
    }

    /// Explicitly ends the scanner session without publishing a departure
    /// banner. The tab lifecycle uses `viewDisappeared()` so it can publish the
    /// net result before clearing the same state.
    func endSession() {
        endScannerBulkWriteIfNeeded()
        invalidatePendingScan()
        scannerSessionID = UUID()
        visibilityEpoch = UUID()
        updateScannerConfirmationContext()
        clearSessionState()
        isScannerSessionActive = false
        scanner.endSession()
    }

    func setFinishLock(_ lock: VariantLock?, for game: CardGame) {
        if let lock {
            guard gameRegistry.supports(game, .scan),
                  gameRegistry.variantPolicy(for: game)?.lockOptions.contains(lock) == true else { return }
        }
        finishLocks[game] = lock
        feedback.choiceMade()

        // A lock set while a question is on screen answers that question's
        // premise, so re-run it rather than leaving a stale menu up.
        if let pending = pendingChoice,
           pending.identifier.game == game,
           let lock,
           let finish = lock.finish,
           let catalogFinish = pending.options.first(where: { $0.id == finish.id })
                ?? (game == .onePiece ? nil : pending.options.first(where: {
                    $0.id.caseInsensitiveCompare(finish.id) == .orderedSame
                })),
           lock.treatment.map({ pending.card.magicTreatments(for: catalogFinish).contains($0) }) ?? true {
            choose(catalogFinish)
        }
    }

    func clearFinishLocks() {
        guard !finishLocks.isEmpty else { return }
        finishLocks.removeAll()
        feedback.choiceMade()
    }

    // MARK: - The one tap

    func choose(_ variant: PhysicalVariant) {
        guard let pending = pendingChoice, pending.options.contains(variant) else { return }
        feedback.choiceMade()
        let resolved = ResolvedScan(
            request: pending.request,
            card: pending.card,
            resolved: ResolvedVariant(variant: variant, resolution: .userConfirmed),
            identityResolution: pending.identityResolution,
            pokemonPrintRun: pending.pokemonPrintRun,
            options: pending.options,
            catalogRetrievedAt: pending.catalogRetrievedAt
        )
        let accepted = beginPendingResolution(request: pending.request, isAdditionalCopy: pending.duplicateChoiceContext != nil) { [weak self] in
            guard let self else { return }
            await self.route(
                resolved,
                duplicateChoiceContext: pending.duplicateChoiceContext,
                retryVariantChoice: pending
            )
        }
        guard accepted else {
            reportPendingResolutionRejected()
            return
        }
        pendingChoice = nil
    }

    /// Walking away from a question writes nothing. The latch stays engaged, so
    /// the same card sitting in the band does not immediately ask again. The
    /// recognition acknowledgement belongs to this same encounter; remove it
    /// when the user cancels so a non-write cannot remain in the "Saving..."
    /// state indefinitely.
    func dismissChoice() {
        if let pending = pendingChoice {
            if pending.request.heldRepeatAuthorizationID != nil { clearHeldRepeatState() }
            endOneCardScan(encounterID: pending.request.encounterID, outcome: "choice-dismissed")
            clearAcknowledgement(for: pending.request.encounterID)
        }
        pendingChoice = nil
        resumeRecognitionIfPossible()
        processNextIdentificationIfPossible()
    }

    func choose(_ printRun: PokemonPrintRun) {
        guard let pending = pendingPrintRunChoice,
              pending.options.contains(printRun) else { return }
        feedback.choiceMade()
        let accepted = beginPendingResolution(request: pending.request) { [weak self] in
            guard let self else { return }
            await self.resolveVariant(
                for: pending.request,
                card: pending.card,
                pokemonPrintRun: printRun,
                catalogRetrievedAt: pending.catalogRetrievedAt,
                identityResolution: pending.identityResolution
            )
        }
        guard accepted else {
            reportPendingResolutionRejected()
            return
        }
        pendingPrintRunChoice = nil
    }

    func dismissPrintRunChoice() {
        if let pending = pendingPrintRunChoice {
            if pending.request.heldRepeatAuthorizationID != nil { clearHeldRepeatState() }
            endOneCardScan(encounterID: pending.request.encounterID, outcome: "print-run-dismissed")
            clearAcknowledgement(for: pending.request.encounterID)
        }
        pendingPrintRunChoice = nil
        resumeRecognitionIfPossible()
        processNextIdentificationIfPossible()
    }

    func choose(_ candidate: PokemonCatalogCardIdentity) {
        guard let pending = pendingIdentityChoice,
              pending.candidates.contains(candidate),
              let printing = pending.displayCandidates.first(where: { $0.id == candidate.providerID }) else { return }
        choose(printing)
    }

    func choose(_ candidate: PhysicalPrintingCandidate) {
        choose(candidate, confirmEnglish: false)
    }

    func chooseWithEnglishConfirmation(_ candidate: PhysicalPrintingCandidate) {
        choose(candidate, confirmEnglish: true)
    }

    private func choose(_ candidate: PhysicalPrintingCandidate, confirmEnglish: Bool) {
        guard let pending = pendingIdentityChoice,
              pending.displayCandidates.contains(candidate), candidate.acquisitionUnavailableReason == nil else { return }
        let request: ScanRequest
        do { request = confirmEnglish ? try pending.request.confirmingPrintingEnglish() : pending.request }
        catch { return }
        feedback.choiceMade()

        let accepted = beginPendingResolution(request: request) { [weak self] in
            guard let self else { return }
            self.beginIdentification(request.id)
            defer { self.endIdentification(request.id) }
            do {
                let resolution: CardCatalog.CatalogResolution
                if let evidence = pending.evidence,
                   let legacy = pending.candidates.first(where: { $0.providerID == candidate.id }) {
                    let card = try await self.catalog.card(for: legacy, matching: evidence,
                        recoverArtwork: request.purpose != .collection)
                    resolution = .init(card)
                } else {
                    resolution = try await self.catalog.resolvePrintingChoice(candidate, for: request.identifier)
                }
                guard !Task.isCancelled,
                      self.isCurrent(pending.request) else {
                    self.endOneCardScan(
                        encounterID: pending.request.encounterID,
                        outcome: "cancelled"
                    )
                    return
                }
                await self.resolvePrintRun(
                    for: request,
                    card: resolution.card,
                    catalogRetrievedAt: resolution.retrievedAt,
                    labelPrintRun: pending.request.subject.slab?.printedPrintRun,
                    identityResolution: .userSelectedPrinting
                )
            } catch {
                guard !Task.isCancelled, self.isCurrent(pending.request) else {
                    self.endOneCardScan(
                        encounterID: pending.request.encounterID,
                        outcome: "cancelled"
                    )
                    return
                }
                // Keep the full family available after catalog drift. Retry
                // revalidates against current authority; dismissal retains it
                // in Needs attention rather than losing the competing choices.
                if candidate.game == .yuGiOh {
                    self.pendingIdentityChoice = pending
                    self.failAcknowledgement(for: request.encounterID,
                        message: "This printing is no longer available. Retry with the current catalog or choose another supported printing.", canRetryScan: true)
                } else {
                    self.handleLookupFailure(request, error,
                        candidates: pending.candidates.filter { $0.providerID == candidate.id })
                }
            }
        }
        guard accepted else {
            reportPendingResolutionRejected()
            return
        }
        pendingIdentityChoice = nil
    }

    func dismissIdentityChoice() {
        if let pending = pendingIdentityChoice {
            if case .opaque = pending.request.identifier.legacyIdentity {
                fileUnresolved(request: pending.request, reason: .noConfirmedMatch,
                               candidates: pending.candidates, printingCandidates: pending.displayCandidates)
            }
            endOneCardScan(encounterID: pending.request.encounterID, outcome: "identity-dismissed")
            clearAcknowledgement(for: pending.request.encounterID)
        }
        pendingIdentityChoice = nil
        resumeRecognitionIfPossible()
        processNextIdentificationIfPossible()
    }

    /// One guarded undo path for the receipt, rail, and review sheet. The
    /// stable scan ID is resolved at tap time, so a corrected scan cannot undo
    /// an older value still held by a view.
    @discardableResult
    func undoScan(scanID: RecentScan.ID) async -> Bool {
        guard isStorageGenerationCurrent else { return false }
        guard undoingScanIDs.begin(scanID) else { return false }
        defer { undoingScanIDs.end(scanID) }

        guard let collectionWriter else {
            show(ScanNote(text: "Undo could not be saved", tone: .problem))
            feedback.problem()
            return false
        }
        guard let scan = sessionScans.first(where: { $0.id == scanID }) else {
            show(ScanNote(text: "Undo could not find that scan", tone: .problem))
            feedback.problem()
            return false
        }
        let removedHistoryEntry = committedSessionHistory.first { $0.id == scanID }
        let writeSessionID = scannerSessionID

        // The scan exists here only because appendCommittedScan ran after its
        // add awaited the writer. That UI projection is the ordering fence:
        // the actor itself does not promise FIFO for separately awaiting calls.
        beginTrackedWrite(for: writeSessionID)
        defer { endTrackedWrite(for: writeSessionID) }
        do {
            let collectionWriter = await collectionWriter.value
            try await collectionWriter.undo(scan.mutation)
        } catch {
            guard writeSessionID == scannerSessionID else { return false }
            // Keep the receipt/review state intact so the person can retry after
            // a transient save or synchronization failure.
            show(ScanNote(text: "Undo could not be saved", tone: .problem))
            feedback.problem()
            return false
        }
        guard writeSessionID == scannerSessionID,
              isStorageGenerationCurrent else { return false }

        sessionScans.removeAll { $0.id == scanID }
        removeCommittedHistory(for: scanID)
        spatialResetProofs.removeAll { $0.encounterID == removedHistoryEntry?.encounterID }

        if heldDuplicateOffer?.previousScanID == scanID ||
            heldRepeatAuthorizationState?.offer.previousScanID == scanID {
            clearHeldRepeatState()
        }
        if let pending = pendingDuplicateConfirmation,
           pending.previousScanID == scanID {
            endOneCardScan(encounterID: pending.encounterID, outcome: "duplicate-prompt-abandoned")
            clearAcknowledgement(for: pending.encounterID)
            pendingDuplicateConfirmation = nil
        }
        if receipt?.scanID == scanID {
            receipt = nil
            receiptTask?.cancel()
        }
        // Both banners act on this scan by id; once it is undone, a tap could
        // only fail silently against a copy that is no longer owned.
        if pendingGradedVariantCorrection?.scanID == scanID {
            pendingGradedVariantCorrection = nil
        }
        if pendingSlabConversionOffer?.scanID == scanID {
            dismissSlabConversionOffer()
        }
        if let removedHistoryEntry {
            clearAcknowledgement(for: removedHistoryEntry.encounterID)
        }
        if let removedHistoryEntry {
            scanner.restoreAcceptedPresentation(presentationToken: removedHistoryEntry.presentationToken)
        }
        cancelSuccessHold()
        feedback.undone()
        countMetric(.undo)
        resumeRecognitionIfPossible()
        return true
    }

    func deleteRecentScan(_ scan: RecentScan) {
        Task { @MainActor [weak self] in
            _ = await self?.undoScan(scanID: scan.id)
        }
    }

    private func removeCommittedHistory(for scanID: RecentScan.ID) {
        committedSessionHistory.removeAll { $0.id == scanID }
    }

    func isUnresolvedWriteInFlight(id: UUID) -> Bool {
        authorizedWriteRowIDs.values.contains(id)
    }

    var hasUnresolvedWritesInFlight: Bool {
        unresolvedScans.contains { isUnresolvedWriteInFlight(id: $0.id) }
    }

    func clearUnresolvedScans() {
        guard !hasUnresolvedWritesInFlight else { return }
        unresolvedScans.removeAll()
        sessionUnresolvedIDs.removeAll()
    }

    func dismissUnresolved(id: UUID) {
        guard !isUnresolvedWriteInFlight(id: id) else { return }
        unresolvedScans.removeAll { $0.id == id }
        sessionUnresolvedIDs.remove(id)
    }

    /// Rearms the camera for a deliberate fresh read after an identity failure.
    /// The unresolved record remains until a later verified collection commit.
    func retryFailedScan(encounterID: UUID) {
        guard let acknowledgement = scanAcknowledgement,
              acknowledgement.encounterID == encounterID,
              acknowledgement.phase == .failed,
              acknowledgement.canRetryScan else { return }

        clearAcknowledgement(for: encounterID)
        if catalogMissSuppressionKey == acknowledgement.subject.suppressionKey {
            catalogMissSuppressionKey = nil
        }
        scanner.retryFailedScan(for: acknowledgement.subject)
        show(ScanNote(
            text: "Ready for another read — adjust the card and hold steady.",
            tone: .info
        ))
        diagnostic("failedScanRetryRequested")
    }

    func unresolvedCandidates(for id: UUID) async -> [PokemonCatalogCardIdentity] {
        guard let row = unresolvedScans.first(where: { $0.id == id }),
              let number = row.pokemonNumber else { return [] }
        let discovered = await catalog.candidates(for: number)
#if DEBUG
        unresolvedCandidatesWritebackHookForTesting?()
        unresolvedCandidatesWritebackHookForTesting = nil
#endif
        guard let currentIndex = unresolvedScans.firstIndex(where: { $0.id == id }) else {
            return []
        }
        let currentRow = unresolvedScans[currentIndex]
        guard !currentRow.isReadOnly else { return [] }
        var byID: [String: PokemonCatalogCardIdentity] = [:]
        for candidate in currentRow.candidates + discovered {
            byID[candidate.providerID.lowercased()] = candidate
        }
        var candidates = Array(byID.values)
        let hintsByID = Dictionary(
            currentRow.candidateHints.map { ($0.providerID.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for index in candidates.indices {
            if let hint = hintsByID[candidates[index].providerID.lowercased()],
               candidates[index].name.isEmpty {
                candidates[index] = PokemonCatalogCardIdentity(
                    providerID: candidates[index].providerID,
                    setID: candidates[index].setID,
                    setName: candidates[index].setName,
                    localID: candidates[index].localID,
                    name: hint.name,
                    releaseYear: candidates[index].releaseYear,
                    thumbnailURL: candidates[index].thumbnailURL
                )
            }
        }
        candidates = orderedUnresolvedCandidates(
            candidates,
            readings: currentRow.requestEvidence.titleReadings
        )
        unresolvedScans[currentIndex] = currentRow.replacingCandidates(candidates)
        return candidates
    }

    private func orderedUnresolvedCandidates(
        _ candidates: [PokemonCatalogCardIdentity],
        readings: [String]
    ) -> [PokemonCatalogCardIdentity] {
        let sorted = candidates.sorted { left, right in
            switch (left.releaseYear, right.releaseYear) {
            case let (leftYear?, rightYear?) where leftYear != rightYear:
                return leftYear < rightYear
            case (.some, nil): return true
            case (nil, .some): return false
            default:
                if left.setID != right.setID { return left.setID < right.setID }
                return left.providerID < right.providerID
            }
        }
        let matching = sorted.filter {
            PokemonNameMatcher.agrees(cardName: $0.name, readings: readings)
        }
        let matchingIDs = Set(matching.map { $0.providerID.lowercased() })
        return matching + sorted.filter {
            !matchingIDs.contains($0.providerID.lowercased())
        }
    }

    @Published private(set) var unresolvedResolutionErrors: [UUID: String] = [:]

    /// Shared by presentation and direct actions. Optional saved availability
    /// is only a negative hint; absent metadata still needs catalog validation.
    func canResolveUnresolved(id: UUID, choice: UnresolvedResolutionChoice) -> Bool {
        guard !isUnresolvedWriteInFlight(id: id),
              let row = unresolvedScans.first(where: { $0.id == id }), !row.isReadOnly else { return false }
        switch choice {
        case let .printing(candidate), let .englishPrinting(candidate):
            guard candidate.game == row.game, row.printingCandidates.contains(candidate) else { return false }
            if let reason = candidate.acquisitionUnavailableReason {
                unresolvedResolutionErrors[id] = reason
                return false
            }
            if case .printing = choice,
               row.identifier.needsMagicEnglishConfirmation || row.identifier.needsOnePieceEnglishConfirmation { return false }
        default: break
        }
        return true
    }

    /// Validate against today's authority while the recovery sheet is still
    /// open. The actual action revalidates again across this async boundary.
    func prepareUnresolvedResolution(id: UUID, choice: UnresolvedResolutionChoice) async -> Bool {
        guard canResolveUnresolved(id: id, choice: choice),
              let row = unresolvedScans.first(where: { $0.id == id }) else { return false }
        switch choice {
        case let .printing(candidate), let .englishPrinting(candidate):
            do {
                let identifier: ScanIdentifier
                if case .englishPrinting = choice {
                    identifier = try ScanRequest(subject: row.subject, purpose: .collection,
                        generation: scanGeneration, unresolvedScanID: id).confirmingPrintingEnglish().identifier
                } else { identifier = row.identifier }
                _ = try await catalog.resolvePrintingChoice(candidate, for: identifier)
            } catch {
                unresolvedResolutionErrors[id] = "This printing is no longer available from the current catalog. Choose another printing or retry lookup."
                return false
            }
        default: break
        }
        guard !Task.isCancelled, canResolveUnresolved(id: id, choice: choice) else { return false }
        unresolvedResolutionErrors[id] = nil
        return true
    }

    func resolveUnresolved(id: UUID, choice: UnresolvedResolutionChoice) {
        guard canResolveUnresolved(id: id, choice: choice) else { return }
        guard let row = unresolvedScans.first(where: { $0.id == id }),
              !row.isReadOnly else { return }
        var pendingRetryRequest = ScanRequest(
            subject: row.subject,
            purpose: .collection,
            generation: scanGeneration,
            unresolvedScanID: row.id
        )

        if case .englishPrinting = choice {
            guard let confirmed = try? pendingRetryRequest.confirmingPrintingEnglish() else { return }
            pendingRetryRequest = confirmed
        }
        // Capture a stable value before starting asynchronous recovery work.
        let retryRequest = pendingRetryRequest
        let printingRequest = retryRequest
        switch choice {
        case let .printing(candidate), let .englishPrinting(candidate):
            guard row.printingCandidates.contains(candidate) else { return }
            let accepted = beginPendingResolution(request: retryRequest, isAdditionalCopy: row.isAdditionalCopy) { [weak self] in
                guard let self else { return }
                self.beginIdentification(retryRequest.id)
                defer { self.endIdentification(retryRequest.id) }
                do {
                    let resolution = try await self.catalog.resolvePrintingChoice(candidate, for: printingRequest.identifier)
                    guard !Task.isCancelled, self.isCurrent(retryRequest) else { return }
                    await self.resolvePrintRun(for: printingRequest, card: resolution.card,
                                               catalogRetrievedAt: resolution.retrievedAt,
                                               labelPrintRun: row.subject.slab?.printedPrintRun,
                                               identityResolution: .userSelectedPrinting)
                } catch {
                    guard !Task.isCancelled, self.isCurrent(retryRequest) else { return }
                    self.unresolvedResolutionErrors[id] = "This printing could not be resolved with the current catalog. Choose another printing or retry lookup."
                    self.handleLookupFailure(retryRequest, error)
                }
            }
            if !accepted { reportPendingResolutionRejected() }
        case .retryLookup:
            retryUnresolvedLookup(retryRequest)
        case .retrySave:
            unresolvedResolutionErrors[id] = nil
            guard let pending = row.pendingCommit else {
                // Relaunch discards the memory-only commit. Revalidate printed
                // evidence with the active catalog and ask for a printing again.
                retryUnresolvedLookup(retryRequest)
                return
            }
            let resolved = ResolvedScan(
                request: retryRequest.acquiring(pending.acquisitionIdentifier),
                card: pending.card,
                resolved: pending.resolved,
                identityResolution: pending.identityResolution,
                pokemonPrintRun: pending.pokemonPrintRun,
                options: pending.options,
                catalogRetrievedAt: pending.catalogRetrievedAt,
                gradedOutcome: pending.gradedOutcome
            )
            let retryCandidate = CollectionCommitCandidate(resolvedScan: resolved)
            let retrySessionID = scannerSessionID
            let accepted = beginPendingResolution(request: retryRequest, isAdditionalCopy: row.isAdditionalCopy) { [weak self] in
                guard let self else { return }
                guard !Task.isCancelled, self.isCurrent(retryRequest),
                      retrySessionID == self.scannerSessionID,
                      self.isStorageGenerationCurrent else { return }
                if Self.revalidatesBundledAcquisition(retryCandidate.identifier.game) {
                    do {
                        try await self.catalog.validateAcquisition(retryCandidate.acquisitionIdentifier,
                            printingID: retryCandidate.card.physicalPrintingID,
                            automatic: retryCandidate.identityResolution != .userSelectedPrinting)
                    } catch is CatalogLookupError {
                        guard !Task.isCancelled, self.isCurrent(retryRequest) else { return }
                        self.fileAcquisitionForLookup(retryCandidate, isAdditionalCopy: row.isAdditionalCopy)
                        return
                    } catch {
                        guard !Task.isCancelled, self.isCurrent(retryRequest) else { return }
                        self.handleLookupFailure(retryRequest, error)
                        return
                    }
                    guard !Task.isCancelled, self.isCurrent(retryRequest) else { return }
                }
                if row.isAdditionalCopy {
                    self.presentRecoveredDuplicate(retryCandidate, rowID: row.id)
                    return
                }
                if retryCandidate.subject.slab == nil,
                   let writer = self.collectionWriter {
                    do {
                        let writer = await writer.value
                        guard !Task.isCancelled, self.isCurrent(retryRequest),
                              retrySessionID == self.scannerSessionID,
                              self.isStorageGenerationCurrent else { return }
                        let exists = if let check = self.collectionContainsOverrideForTesting {
                            try await check(retryCandidate)
                        } else {
                            try await writer.containsCollectionEntry(for: retryCandidate)
                        }
                        guard !Task.isCancelled, self.isCurrent(retryRequest),
                              retrySessionID == self.scannerSessionID,
                              self.isStorageGenerationCurrent else { return }
                        if exists {
                            self.clearResolvedUnresolvedRows(
                                for: retryCandidate.card,
                                sourceRowID: row.id,
                                suppressionKey: retryCandidate.subject.suppressionKey
                            )
                            self.suppressCollectionCandidate(
                                encounterID: retryCandidate.encounterID,
                                subject: retryCandidate.subject,
                                card: retryCandidate.card,
                                alreadyInCollection: true
                            )
                            return
                        }
                    } catch {
                        guard !Task.isCancelled, self.isCurrent(retryRequest),
                              retrySessionID == self.scannerSessionID,
                              self.isStorageGenerationCurrent else { return }
                        if Self.revalidatesBundledAcquisition(retryCandidate.identifier.game) || retryCandidate.identifier.game == .pokemon,
                           error is CatalogLookupError {
                            guard !Task.isCancelled, self.isCurrent(retryRequest) else { return }
                            self.fileAcquisitionForLookup(retryCandidate, isAdditionalCopy: row.isAdditionalCopy)
                            return
                        }
                        self.fileUnresolved(
                            request: retryRequest,
                            reason: .saveFailed(inMemoryCandidateID: retryCandidate.requestID),
                            candidates: self.pokemonIdentity(for: retryCandidate.card)
                                .map { [$0] } ?? [],
                            pendingCommit: retryCandidate
                        )
                        self.show(ScanNote(
                            text: "Couldn't check whether this card is already in your collection. Saved to Needs attention to retry.",
                            tone: .problem
                        ))
                        self.feedback.problem()
                        return
                    }
                }
                guard !Task.isCancelled, self.isCurrent(retryRequest),
                      retrySessionID == self.scannerSessionID,
                      self.isStorageGenerationCurrent else { return }
                await self.routeCollectionCandidate(retryCandidate)
            }
            if !accepted { reportPendingResolutionRejected() }
        case let .catalog(details, selectedRun, selectedVariant):
            guard details.card.game == row.game else { return }
            if let reason = details.collectionWriteUnavailableReason {
                unresolvedResolutionErrors[id] = reason
                show(ScanNote(text: reason, tone: .problem))
                return
            }
            unresolvedResolutionErrors[id] = nil
            let accepted = beginPendingResolution(request: retryRequest, isAdditionalCopy: row.isAdditionalCopy) { [weak self] in
                guard let self, self.isCurrent(retryRequest) else { return }
                let card = details.card
                let request: ScanRequest
                do {
                    let identifier = try await self.catalog.identifierForCatalogSelection(card, original: retryRequest.identifier)
                    guard !Task.isCancelled, self.isCurrent(retryRequest) else { return }
                    request = retryRequest.acquiring(identifier)
                } catch {
                    guard !Task.isCancelled, self.isCurrent(retryRequest) else { return }
                    self.handleLookupFailure(retryRequest, error)
                    return
                }
                let printRuns = PokemonMasterSetDefinition.printRuns(for: card)
                let printRun = (selectedRun ?? row.subject.slab?.printedPrintRun)
                    .flatMap { printRuns.contains($0) ? $0 : nil }
                var evidence = card.variantEvidence
                if printRun != nil { evidence = evidence.excludingFirstEditionPseudoFinish() }
                let options = VariantResolver.options(for: evidence)
                // A cached Browse slot cannot bypass the current catalog or
                // the vintage edition question for a raw copy.
                if let selectedVariant, options.contains(selectedVariant),
                   printRuns.isEmpty || printRun != nil || row.subject.slab != nil {
                    await self.route(ResolvedScan(
                        request: request, card: card,
                        resolved: ResolvedVariant(variant: selectedVariant, resolution: .userConfirmed),
                        identityResolution: .userSelectedPrinting,
                        pokemonPrintRun: printRun,
                        options: options,
                        catalogRetrievedAt: details.retrievedAt
                    ))
                } else if let printRun {
                    await self.resolveVariant(for: request, card: card,
                                              pokemonPrintRun: printRun,
                                              catalogRetrievedAt: details.retrievedAt,
                                              identityResolution: .userSelectedPrinting)
                } else {
                    await self.resolvePrintRun(for: request, card: card,
                                               catalogRetrievedAt: details.retrievedAt,
                                               labelPrintRun: row.subject.slab?.printedPrintRun,
                                               identityResolution: .userSelectedPrinting)
                }
            }
            if !accepted { reportPendingResolutionRejected() }
        case let .choose(candidate):
            guard let number = row.pokemonNumber else { return }
            let canonicalName = CatalogIdentityNormalization.canonicalText(candidate.name)
            let evidence = PokemonHistoricalScanEvidence(
                number: number,
                titleCandidates: canonicalName.isEmpty ? [] : [canonicalName]
            )
            let subject = ScanSubject(
                identifier: .pokemonHistorical(evidence),
                slab: row.subject.slab, printedEdition: row.subject.printedEdition
            )
            let request = ScanRequest(
                subject: subject,
                purpose: .collection,
                generation: scanGeneration,
                unresolvedScanID: row.id
            )
            let accepted = beginPendingResolution(request: request, isAdditionalCopy: row.isAdditionalCopy) { [weak self] in
                guard let self else { return }
                self.beginIdentification(request.id)
                defer { self.endIdentification(request.id) }
                do {
                    let card = try await self.catalog.card(for: candidate, matching: evidence, recoverArtwork: false)
                    guard !Task.isCancelled, self.isCurrent(request) else {
                        self.endOneCardScan(encounterID: request.encounterID, outcome: "cancelled")
                        return
                    }
                    await self.resolvePrintRun(
                        for: request,
                        card: card,
                        catalogRetrievedAt: .now,
                        labelPrintRun: row.subject.slab?.printedPrintRun,
                        identityResolution: .userSelectedPrinting
                    )
                } catch {
                    guard !Task.isCancelled, self.isCurrent(request) else {
                        self.endOneCardScan(encounterID: request.encounterID, outcome: "cancelled")
                        return
                    }
                    self.diagnostic("unresolvedChoiceLookupFailed:\(String(describing: error))")
                    self.handleLookupFailure(request, error, candidates: [candidate])
                }
            }
            if !accepted { reportPendingResolutionRejected() }
        }
    }

    private func retryUnresolvedLookup(_ request: ScanRequest) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let identifier = try await self.catalog.identifierForRetry(request.identifier)
                guard !Task.isCancelled, self.isCurrent(request),
                      self.unresolvedScans.contains(where: { $0.id == request.unresolvedScanID && !$0.isReadOnly }) else { return }
                let subject = ScanSubject(identifier: identifier, slab: request.subject.slab,
                                          inferredNameReadings: request.subject.inferredNameReadings, printedEdition: request.subject.printedEdition)
                self.enqueueIdentification(subject, encounterID: request.encounterID,
                    purpose: .collection, generation: self.scanGeneration, unresolvedScanID: request.unresolvedScanID)
            } catch {
                guard !Task.isCancelled, self.isCurrent(request),
                      self.unresolvedScans.contains(where: { $0.id == request.unresolvedScanID && !$0.isReadOnly }) else { return }
                self.handleLookupFailure(request, error)
            }
        }
    }

    // MARK: - Unverified reports

    /// "Not listed": moves this scan's copy out of the verified row into an
    /// unverified report. Returns an error message, or `nil` when saved.
    func reportDifferentVariant(scanID: RecentScan.ID, report: UnverifiedReport) async -> String? {
        guard UnverifiedReportsFeature.isEnabled, isStorageGenerationCurrent,
              let collectionWriter,
              let scan = sessionScans.first(where: { $0.id == scanID }),
              scan.subject.slab == nil, scan.card.game == .pokemon,
              let activityID = scan.mutation.activityID else {
            return "This card can't be reported from here."
        }
        let writeSessionID = scannerSessionID
        beginTrackedWrite(for: writeSessionID)
        defer { endTrackedWrite(for: writeSessionID) }
        do {
            let writer = await collectionWriter.value
            _ = try await writer.moveAcquisitionToReport(activityID: activityID, report: report,
                                                         baseCard: scan.card, shouldContinue: writerContinuation)
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? "The report could not be saved."
        }
        guard writeSessionID == scannerSessionID, isStorageGenerationCurrent else { return nil }
        // The copy now lives in the report row. A receipt or banner still
        // pointing at the verified row could only fail against it.
        sessionScans.removeAll { $0.id == scanID }
        removeCommittedHistory(for: scanID)
        if receipt?.scanID == scanID {
            receipt = nil
            receiptTask?.cancel()
        }
        if pendingGradedVariantCorrection?.scanID == scanID { pendingGradedVariantCorrection = nil }
        if pendingSlabConversionOffer?.scanID == scanID { dismissSlabConversionOffer() }
        show(ScanNote(text: "Saved as unverified", tone: .info))
        return nil
    }

    /// Evaluates every unverified report against the active catalog, at
    /// launch and after each activation. Lookups that cannot name the exact
    /// printing return nothing, which leaves the report waiting.
    private func reconcileUnverifiedReports(registry: PokemonCatalogRegistry) async {
        guard UnverifiedReportsFeature.isEnabled, isStorageGenerationCurrent, let collectionWriter else { return }
        let writer = await collectionWriter.value
        _ = try? await UnverifiedReportReconciler.catalogBacked(writer: writer, registry: registry, catalog: catalog)
            .run(catalogRevision: registry.revision)
    }

    /// Manual entry for a card from a set the catalog does not have yet.
    func addUnverifiedCard(_ report: UnverifiedReport, quantity: Int) async -> String? {
        guard UnverifiedReportsFeature.isEnabled, isStorageGenerationCurrent, let collectionWriter else {
            return "This card can't be added right now."
        }
        let writeSessionID = scannerSessionID
        beginTrackedWrite(for: writeSessionID)
        defer { endTrackedWrite(for: writeSessionID) }
        do {
            let writer = await collectionWriter.value
            _ = try await writer.addUnverified(report: report, baseCard: nil, quantity: quantity,
                                               shouldContinue: writerContinuation)
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? "The card could not be saved."
        }
    }

    // MARK: - Corrections

    /// Re-answers the variant question for a card already in the collection,
    /// moving the copy from one row to the other.
    ///
    /// Takes an id rather than a value so a second correction in the same sitting
    /// moves the copy from where it actually is now, not from where it started.
    @discardableResult
    func correct(scanID: RecentScan.ID, to variant: PhysicalVariant) async -> ScanCorrectionOutcome {
        guard isStorageGenerationCurrent else { return .failed }
        guard let collectionWriter else {
            show(ScanNote(text: "Correction could not be saved", tone: .problem))
            feedback.problem()
            return .failed
        }
        guard let scan = sessionScans.first(where: { $0.id == scanID }),
              scan.resolved.variant != variant else { return .failed }

        let corrected = ResolvedVariant(variant: variant, resolution: .userConfirmed)
        let correctedLookup: PriceLookup
        if scan.subject.slab != nil {
            correctedLookup = .unavailable(.justTCG)
        } else {
            correctedLookup = CardPricing.price(
                for: scan.card,
                variant: variant,
                magicTreatments: scan.card.magicTreatments(for: variant),
                pokemonPrintRun: scan.pokemonPrintRun,
                at: scan.catalogRetrievedAt
            )
        }

        let writeSessionID = scannerSessionID
        beginTrackedWrite(for: writeSessionID)
        defer { endTrackedWrite(for: writeSessionID) }

        let correctionReceipt: ScannerCorrectionReceipt?
        do {
            let collectionWriter = await collectionWriter.value
            let correction = {
                try await collectionWriter.correct(
                    card: scan.card,
                    from: scan.resolved.variant,
                    to: corrected,
                    pokemonPrintRun: scan.pokemonPrintRun,
                    previousCollectionKey: scan.mutation.collectionKey,
                    previousLedgerOperationIDs: scan.mutation.ledgerOperationIDs,
                    activityID: scan.mutation.activityID,
                    quantity: 1,
                    price: correctedLookup,
                    isGraded: scan.subject.slab != nil
                )
            }
            let requiresIdentityGate: Bool
            if scan.subject.slab != nil {
                requiresIdentityGate = await collectionWriter.requiresGradedVariantIdentityRewrite(
                    forCollectionKey: scan.mutation.collectionKey,
                    toVariantID: variant.id
                )
            } else {
                requiresIdentityGate = false
            }
            if requiresIdentityGate {
                correctionReceipt = try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
                    try await correction()
                }
            } else {
                correctionReceipt = try await CollectionExclusiveWrites.retryingIfRequired {
                    try await correction()
                }
            }
        } catch {
            guard writeSessionID == scannerSessionID else { return .failed }
            show(ScanNote(text: "Correction could not be saved", tone: .problem))
            feedback.problem()
            return .failed
        }
        guard writeSessionID == scannerSessionID,
              isStorageGenerationCurrent else { return .failed }
        guard let correctionReceipt else {
            show(ScanNote(text: "This scan is no longer in your collection", tone: .problem))
            feedback.problem()
            return .sourceMissing
        }
        let mutation = correctionReceipt.mutation
        let needsGradedLookup = scan.subject.slab != nil && correctionReceipt.retainedGradedQuote == nil

        // Reuse the id so the rail thumbnail stays the same item rather than
        // animating out and back in for what the user experienced as an edit.
        let replacement = RecentScan(
            id: scan.id,
            subject: scan.subject,
            card: scan.card,
            resolved: corrected,
            pokemonPrintRun: scan.pokemonPrintRun,
            catalogRetrievedAt: scan.catalogRetrievedAt,
            options: scan.options,
            mutation: mutation,
            price: correctionReceipt.retainedGradedQuote ?? (scan.subject.slab == nil
                ? storedQuoteIfUnchecked(correctedLookup, for: scan.card, variant: variant,
                                         pokemonPrintRun: scan.pokemonPrintRun)
                : correctedLookup),
            isGradedPricePending: needsGradedLookup,
            isIdentityReplaced: scan.isIdentityReplaced
        )

        if let index = sessionScans.firstIndex(where: { $0.id == scan.id }) {
            sessionScans[index] = replacement
        }
        if scan.subject.slab == nil {
            queueFallbackPrice(
                for: scan.card,
                variant: variant,
                pokemonPrintRun: scan.pokemonPrintRun,
                catalogLookup: correctedLookup
            )
        } else if needsGradedLookup {
            queueGradedBinding(scanID: scanID)
        }
        if pendingGradedVariantCorrection?.scanID == scan.id {
            pendingGradedVariantCorrection = nil
        }
        feedback.choiceMade()
        countMetric(.finishCorrection)
        return .saved
    }

    /// Swaps a scan the scanner got wrong for the card the collector picked.
    /// Keeps the scan's id, date added and history, records a correction (not
    /// a sale), and leaves Undo meaning "remove this card". Slabs are not
    /// swapped: their cert, label and graded quote would have to move too.
    @discardableResult
    func replace(
        scanID: RecentScan.ID,
        with details: CatalogCardDetails,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun? = nil
    ) async -> ScanCorrectionOutcome {
        guard isStorageGenerationCurrent else { return .failed }
        guard let collectionWriter else {
            show(ScanNote(text: "Couldn't change card", tone: .problem))
            feedback.problem()
            return .failed
        }
        guard let scan = sessionScans.first(where: { $0.id == scanID }),
              scan.subject.slab == nil,
              details.card.game == scan.card.game else { return .failed }
        // Picking the card that is already saved is not a change.
        if details.card.providerID == scan.card.providerID,
           variant == scan.resolved.variant, pokemonPrintRun == scan.pokemonPrintRun {
            return .saved
        }

        let resolved = ResolvedVariant(variant: variant, resolution: .userConfirmed)
        let lookup = CardPricing.price(
            for: details.card,
            variant: variant,
            magicTreatments: details.card.magicTreatments(for: variant),
            pokemonPrintRun: pokemonPrintRun,
            at: details.retrievedAt
        )

        let writeSessionID = scannerSessionID
        beginTrackedWrite(for: writeSessionID)
        defer { endTrackedWrite(for: writeSessionID) }

        let mutation: CollectionMutation?
        do {
            let collectionWriter = await collectionWriter.value
            mutation = try await CollectionExclusiveWrites.retryingIfRequired {
                try await collectionWriter.replace(
                    card: scan.card,
                    variant: scan.resolved.variant,
                    printRun: scan.pokemonPrintRun,
                    previousCollectionKey: scan.mutation.collectionKey,
                    previousLedgerOperationIDs: scan.mutation.ledgerOperationIDs,
                    activityID: scan.mutation.activityID,
                    with: details,
                    resolved: resolved,
                    pokemonPrintRun: pokemonPrintRun,
                    price: lookup
                )
            }
        } catch {
            guard writeSessionID == scannerSessionID else { return .failed }
            show(ScanNote(text: "Couldn't change card", tone: .problem))
            feedback.problem()
            return .failed
        }
        guard writeSessionID == scannerSessionID,
              isStorageGenerationCurrent else { return .failed }
        guard let mutation else {
            show(ScanNote(text: "This scan is no longer in your collection", tone: .problem))
            feedback.problem()
            return .sourceMissing
        }

        var evidence = details.card.variantEvidence
        if pokemonPrintRun != nil { evidence = evidence.excludingFirstEditionPseudoFinish() }
        let replacement = RecentScan(
            id: scan.id,
            subject: scan.subject,
            card: details.card,
            resolved: resolved,
            pokemonPrintRun: pokemonPrintRun,
            catalogRetrievedAt: details.retrievedAt,
            options: VariantResolver.options(for: evidence),
            mutation: mutation,
            price: storedQuoteIfUnchecked(lookup, for: details.card, variant: variant,
                                          pokemonPrintRun: pokemonPrintRun),
            isIdentityReplaced: true
        )
        if let index = sessionScans.firstIndex(where: { $0.id == scan.id }) {
            sessionScans[index] = replacement
        }
        if let current = receipt, current.scanID == scan.id {
            receipt = current.updating(for: replacement)
        } else {
            showReceipt(ScanReceipt(scan: replacement))
        }
        // The offer was made for the card the scanner picked.
        if pendingSlabConversionOffer?.scanID == scan.id {
            dismissSlabConversionOffer()
        }
        queueFallbackPrice(
            for: details.card,
            variant: variant,
            pokemonPrintRun: pokemonPrintRun,
            catalogLookup: lookup
        )
        feedback.choiceMade()
        return .saved
    }

    /// Applies the one-tap correction from the non-blocking graded banner. The
    /// banner stays out of the recognition eligibility gates; only this write
    /// operation is serialized.
    func chooseGradedVariant(_ variant: PhysicalVariant) {
        guard let pending = pendingGradedVariantCorrection,
              pending.options.contains(variant) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.correct(scanID: pending.scanID, to: variant)
        }
    }

    func dismissGradedVariantCorrection() {
        pendingGradedVariantCorrection = nil
    }

    // MARK: - Identification

    private func enqueueIdentification(
        _ subject: ScanSubject,
        encounterID: UUID,
        heldRepeatAuthorizationID: UUID? = nil,
        purpose capturedPurpose: ScanPurpose? = nil,
        generation capturedGeneration: Int? = nil,
        tradeDestination: TradeScanDestination? = nil,
        unresolvedScanID: UUID? = nil
    ) {
        let requestPurpose = capturedPurpose ?? purpose
        let requestGeneration = capturedGeneration ?? scanGeneration
        let encounter = ScanEncounter(
            encounterID: encounterID,
            subject: subject,
            generation: requestGeneration,
            heldRepeatAuthorizationID: heldRepeatAuthorizationID
        )
        let request = ScanRequest(
            subject: encounter.subject,
            purpose: requestPurpose,
            generation: encounter.generation,
            encounterID: encounter.encounterID,
            heldRepeatAuthorizationID: encounter.heldRepeatAuthorizationID,
            unresolvedScanID: unresolvedScanID,
            tradeDestination: tradeDestination ?? (requestPurpose == .tradeAnalyzer ? tradeDraft.destination : nil)
        )
        // Price Check is intentionally a one-card transaction. The confidence
        // threshold is unchanged; only after that threshold do we stop feeding
        // another candidate into the pipeline.
        if request.purpose == .priceCheck {
            scanner.pauseRecognition()
        }
        identificationQueue.append(request)
        processNextIdentificationIfPossible()
    }

    private func processNextIdentificationIfPossible() {
        guard !isProcessingIdentification,
              pendingChoice == nil,
              pendingPrintRunChoice == nil,
              pendingIdentityChoice == nil,
              pendingDuplicateConfirmation == nil,
              !identificationQueue.isEmpty else { return }

        let request = identificationQueue.removeFirst()
        isProcessingIdentification = true
        activeIdentificationRequestID = request.id
        activeIdentificationRequest = request

        identificationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.identify(request)
            self.finishIdentificationRequest(request.id)
        }
    }

    /// User answers to a finish, print-run, or catalog-choice bar become part
    /// of the same ordered pipeline as automatic recognition. In particular, a
    /// later OCR confirmation cannot make a duplicate decision while this task
    /// is waiting for the writer's background transaction.
    @discardableResult
    private func beginPendingResolution(
        request: ScanRequest,
        isAdditionalCopy: Bool = false,
        operation: @escaping () async -> Void
    ) -> Bool {
        guard !isProcessingIdentification else { return false }
        let requestID = request.id
        isProcessingIdentification = true
        activeIdentificationRequestID = requestID
        // A tapped answer can still await catalog work before authorizing a
        // write. Retain it so interruption cannot lose the cleared prompt.
        pendingResolutionRequests[requestID] = (request, isAdditionalCopy)
        identificationTask = Task { @MainActor [weak self] in
            defer { self?.pendingResolutionRequests.removeValue(forKey: requestID) }
            guard !Task.isCancelled, self?.isCurrent(request) == true else { return }
            await operation()
            self?.finishIdentificationRequest(requestID)
        }
        return true
    }

    private func reportPendingResolutionRejected() {
        diagnostic("pendingResolutionRejected")
        show(ScanNote(
            text: "That answer is still processing — tap it again.",
            tone: .problem
        ))
        feedback.problem()
    }

#if DEBUG
    func transientRetryCountForTesting(for key: ScanSuppressionKey) -> Int {
        transientRetryCounts[key, default: 0]
    }

    func awaitOnDevicePriceForTesting() async {
        await onDevicePriceTask?.value
        for task in Array(scanOnDevicePriceTasks.values) { await task.value }
    }

    func deliverFallbackQuoteForTesting(_ quote: PriceLookup, requestedScan: RecentScan) {
        applyFallbackQuote(
            quote,
            priceKey: fallbackPriceKey(for: requestedScan),
            scanIDsBySession: [scannerSessionID: [requestedScan.id]]
        )
    }

    var unresolvedCandidatesWritebackHookForTesting: (() -> Void)?

    var diagnosticEventsForTesting: [String] {
        diagnosticEvents
    }

    func fileUnresolvedForTesting(
        _ subject: ScanSubject,
        reason: UnresolvedReason,
        candidates: [PokemonCatalogCardIdentity] = [],
        resolvedProviderID: String? = nil,
        isAdditionalCopy: Bool = false,
        matchingID: UUID? = nil,
        pendingCommit: CollectionCommitCandidate? = nil
    ) {
        let request = ScanRequest(
            subject: subject,
            purpose: .collection,
            generation: scanGeneration,
            unresolvedScanID: matchingID
        )
        fileUnresolved(
            request: request,
            reason: reason,
            candidates: candidates,
            pendingCommit: pendingCommit,
            isAdditionalCopy: isAdditionalCopy,
            resolvedProviderID: resolvedProviderID
        )
    }

    func handleHistoricalResolutionForTesting(_ error: PokemonHistoricalCatalogError, subject: ScanSubject) {
        handleHistoricalResolution(error, request: .init(subject: subject, purpose: .collection,
            generation: scanGeneration))
    }

    func reloadUnresolvedScansForTesting(registry: PokemonCatalogRegistry? = nil) async {
        await reloadUnresolvedScans(registry: registry ?? currentPokemonRegistry)
    }

    func waitForUnresolvedPersistenceForTesting() async {
        await unresolvedReloadTask?.value
        await unresolvedPersistenceTask?.value
    }

    func clearResolvedUnresolvedRowsForTesting(
        for card: IdentifiedCard,
        sourceRowID: UUID? = nil,
        suppressionKey: ScanSuppressionKey? = nil,
        officialCounts: [String: Int] = [:]
    ) {
        currentPokemonOfficialCounts = officialCounts
        clearResolvedUnresolvedRows(
            for: card,
            sourceRowID: sourceRowID,
            suppressionKey: suppressionKey
        )
    }

    var isIdentificationProcessingForTesting: Bool {
        isProcessingIdentification
    }

    var isScannerSessionActiveForTesting: Bool { isScannerSessionActive }
    var activeScanIntervalCountForTesting: Int { oneCardScanIntervals.count }
    var confirmationTokenForTesting: ScannerConfirmationToken? { currentConfirmationToken }

    /// Test hook for the suspected interleaving in F03. Production callers
    /// never set identification state directly; the normal queue owns it.
    func setIdentificationInFlightForTesting(_ isInFlight: Bool) {
        isProcessingIdentification = isInFlight
        activeIdentificationRequestID = isInFlight ? UUID() : nil
        if !isInFlight {
            identificationTask = nil
        }
    }

    func setApplicationActiveForTesting(_ isActive: Bool) {
        isApplicationActive = { isActive }
    }

    var allowsRecognitionForTesting: Bool { recognitionEligibility.allowsRecognition }
#endif

    private func finishIdentificationRequest(_ requestID: UUID) {
        guard activeIdentificationRequestID == requestID else { return }
        isProcessingIdentification = false
        identificationTask = nil
        activeIdentificationRequestID = nil
        activeIdentificationRequest = nil
        // A choice is cleared before its operation begins. If that operation
        // fails, there is no prompt left to keep the camera paused; resume at
        // the single pipeline boundary unless another terminal presentation
        // (Price Check or duplicate confirmation) still owns the screen.
        resumeRecognitionIfPossible()
        drainDeferredHeldDuplicateOfferIfPossible()
        processNextIdentificationIfPossible()
    }

    private func identify(_ request: ScanRequest) async {
        guard !Task.isCancelled, isCurrent(request) else { return }
        beginIdentification(request.id)
        defer { endIdentification(request.id) }
        let resolution: CardCatalog.CatalogResolution
        do {
            let catalogID = PerformanceSignpost.makeID()
            let catalogState = PerformanceSignpost.beginInterval(
                "catalogResolution",
                id: catalogID,
                "encounter=\(request.encounterID.uuidString)"
            )
            defer {
                PerformanceSignpost.endInterval(
                    "catalogResolution",
                    catalogState,
                    "encounter=\(request.encounterID.uuidString)"
                )
            }
            resolution = try await catalog.resolution(for: request.identifier,
                recoverArtwork: request.purpose != .collection)
        } catch let CatalogLookupError.printingChoiceRequired(canonical, candidates) {
            guard !Task.isCancelled, isCurrent(request) else {
                endOneCardScan(encounterID: request.encounterID, outcome: "cancelled")
                return
            }
            if candidates.allSatisfy({ $0.acquisitionUnavailableReason != nil }) {
                handleLookupFailure(request, CatalogLookupError.catalogIncomplete(canonical), printingCandidates: candidates)
                return
            }
            guard pendingChoice == nil, pendingPrintRunChoice == nil, pendingIdentityChoice == nil else {
                identificationQueue.insert(request, at: 0)
                return
            }
            receipt = nil
            receiptTask?.cancel()
            cancelSuccessHold()
            pendingIdentityChoice = PendingPrintingChoice(request: request, candidates: candidates)
            recordInterruption(.printing, encounterID: request.encounterID)
            scanner.pauseRecognition()
            feedback.needsChoice()
            return
        } catch let error as PokemonHistoricalCatalogError {
            guard !Task.isCancelled, isCurrent(request) else {
                endOneCardScan(encounterID: request.encounterID, outcome: "cancelled")
                return
            }
            handleHistoricalResolution(error, request: request)
            return
        } catch {
            guard !Task.isCancelled, isCurrent(request) else {
                endOneCardScan(encounterID: request.encounterID, outcome: "cancelled")
                return
            }
            handleLookupFailure(request, error)
            return
        }

        guard !Task.isCancelled, isCurrent(request) else {
            endOneCardScan(encounterID: request.encounterID, outcome: "cancelled")
            return
        }
        let card = resolution.card
        if resolution.path == .offlineFallback {
            handleLookupFailure(request, CatalogLookupError.catalogIncomplete(nil),
                candidates: pokemonIdentity(for: card).map { [$0] } ?? [])
            return
        }
        if let readings = request.subject.inferredNameReadings,
           card.game == .pokemon,
           !PokemonNameMatcher.agrees(cardName: card.name, readings: readings) {
            let candidates = pokemonIdentity(for: card).map { [$0] } ?? []
            let isCollectionScan = request.purpose == .collection
            if isCollectionScan {
                fileUnresolved(
                    request: request,
                    reason: .noConfirmedMatch,
                    candidates: candidates,
                    resolvedProviderID: card.providerID
                )
            }
            let message = isCollectionScan
                ? "Couldn't confirm which card this is. Saved to Needs attention."
                : "Couldn't confirm which card this is. Nothing was added."
            if !failAcknowledgement(
                for: request.encounterID,
                message: message,
                canRetryScan: isCollectionScan
            ) {
                show(ScanNote(text: message, tone: .problem))
            }
            feedback.problem()
            if request.purpose == .priceCheck {
                resumeRecognitionIfPossible()
            }
            return
        }
        if catalogMissSuppressionKey == request.subject.suppressionKey {
            catalogMissSuppressionKey = nil
        }
        // Undo can restore a finish question while this lookup is awaiting
        // the network. Put this already-cached result back at the front
        // instead of replacing the question the user is answering.
        guard pendingChoice == nil,
              pendingPrintRunChoice == nil,
              pendingIdentityChoice == nil else {
            identificationQueue.insert(request, at: 0)
            return
        }
        await resolvePrintRun(
            for: request,
            card: card,
            catalogRetrievedAt: resolution.retrievedAt,
            labelPrintRun: request.subject.slab?.printedPrintRun
        )
    }

    private func handleHistoricalResolution(
        _ error: PokemonHistoricalCatalogError,
        request: ScanRequest
    ) {
        switch error {
        case let .ambiguous(candidates):
            guard case let .pokemonHistorical(evidence) = request.identifier.legacyIdentity else {
                handleLookupFailure(request, error)
                return
            }
            receipt = nil
            receiptTask?.cancel()
            cancelSuccessHold()
            pendingIdentityChoice = PendingIdentityChoice(
                request: request,
                evidence: evidence,
                candidates: candidates
            )
            recordInterruption(.printing, encounterID: request.encounterID)
            scanner.pauseRecognition()
            feedback.needsChoice()
        case .unsupported:
            handleLookupFailure(request, error)
        }
    }

    private func beginIdentification(_ requestID: UUID) {
        guard !Task.isCancelled, activeIdentificationRequestID == requestID else { return }
        identificationsInFlight.insert(requestID)
        guard identificationsInFlight.count == 1 else { return }

        slowLookupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.slowLookupThreshold)
            guard !Task.isCancelled, let self, !self.identificationsInFlight.isEmpty else { return }
            self.isSlowIdentifying = true
        }
    }

    private func endIdentification(_ requestID: UUID) {
        guard identificationsInFlight.remove(requestID) != nil else {
            diagnostic("staleIdentificationProgressIgnored")
            return
        }
        guard identificationsInFlight.isEmpty else { return }
        resetIdentificationProgress()
    }

    private func resetIdentificationProgress() {
        identificationsInFlight.removeAll()
        slowLookupTask?.cancel()
        slowLookupTask = nil
        isSlowIdentifying = false
    }

    private func resolvePrintRun(
        for request: ScanRequest,
        card: IdentifiedCard,
        catalogRetrievedAt: Date,
        labelPrintRun: PokemonPrintRun? = nil,
        identityResolution: IdentityResolution = .printedIdentifier
    ) async {
        guard isCurrent(request) else {
            endOneCardScan(encounterID: request.encounterID, outcome: "cancelled")
            return
        }

        // Slab mode never pauses for a print-run or finish choice. Resolve the
        // card identity first, save it unbound, then run graded price matching
        // against the persisted collection row.
        let options = PokemonMasterSetDefinition.printRuns(for: card)
        if request.subject.slab != nil {
            let validatedPrintRun = labelPrintRun.flatMap { options.contains($0) ? $0 : nil }
            await resolveVariant(
                for: request,
                card: card,
                pokemonPrintRun: validatedPrintRun,
                catalogRetrievedAt: catalogRetrievedAt,
                identityResolution: identityResolution
            )
            return
        }

        guard !options.isEmpty else {
            await resolveVariant(
                for: request,
                card: card,
                pokemonPrintRun: nil,
                catalogRetrievedAt: catalogRetrievedAt,
                identityResolution: identityResolution
            )
            return
        }

        if suppressDuplicateBeforePrintRunChoice(for: request, card: card) {
            return
        }

        receipt = nil
        receiptTask?.cancel()
        cancelSuccessHold()
        pendingPrintRunChoice = PendingPrintRunChoice(
            request: request,
            card: card,
            options: options,
            catalogRetrievedAt: catalogRetrievedAt,
            identityResolution: identityResolution
        )
        recordInterruption(.printRun, encounterID: request.encounterID)
        scanner.pauseRecognition()
        feedback.needsChoice()
    }

    /// The card identity is already known before the print-run question. Reject
    /// an unsupported repeat now, but leave any valid one-shot spatial proof
    /// untouched so normal routing can consume it after the user chooses.
    private func suppressDuplicateBeforePrintRunChoice(
        for request: ScanRequest,
        card: IdentifiedCard
    ) -> Bool {
        guard request.purpose == .collection else { return false }
        if hasHeldRepeatAuthorization(for: request, card: card) { return false }
        let decision = CollectionCandidateRoutingPolicy.decision(
            for: ConsecutiveScanIdentity(card: card, subject: request.subject),
            previous: committedSessionHistory.last,
            history: committedSessionHistory,
            proofs: spatialResetProofs
        )
        guard case .suppress = decision else { return false }
        suppressCollectionCandidate(
            encounterID: request.encounterID,
            subject: request.subject,
            card: card
        )
        return true
    }

    private func resolveVariant(
        for request: ScanRequest,
        card: IdentifiedCard,
        pokemonPrintRun: PokemonPrintRun?,
        catalogRetrievedAt: Date,
        identityResolution: IdentityResolution = .printedIdentifier
    ) async {
        guard isCurrent(request) else {
            endOneCardScan(encounterID: request.encounterID, outcome: "cancelled")
            return
        }
        // The print run question was just answered, and TCGdex reports 1st
        // Edition as a finish as well as a run. Left in, it comes straight back
        // as a second bar naming the same edition the user already tapped.
        var evidence = card.variantEvidence
        if pokemonPrintRun != nil {
            evidence = evidence.excludingFirstEditionPseudoFinish()
        }

        let outcome = VariantResolver.resolveAcquisition(
            evidence,
            printedEdition: request.subject.slab == nil ? request.subject.printedEdition : .absent,
            finishLock: request.subject.slab == nil ? finishLocks[card.game] : nil,
            printedFinish: request.subject.slab?.printedFinish
        )
        switch outcome {
        case let .resolved(resolved):
            await route(
                ResolvedScan(
                    request: request,
                    card: card,
                    resolved: resolved,
                    identityResolution: identityResolution,
                    pokemonPrintRun: pokemonPrintRun,
                    options: VariantResolver.options(for: evidence),
                    catalogRetrievedAt: catalogRetrievedAt
                )
            )

        case let .needsChoice(options, lockDidNotApply):
            guard !options.isEmpty else {
                if request.purpose != .collection {
                    handleLookupFailure(request, CatalogLookupError.catalogIncomplete(nil))
                } else {
                    fileUnresolved(request: request, reason: .noConfirmedMatch)
                    failAcknowledgement(
                        for: request.encounterID,
                        message: request.subject.printedEdition.isConflict
                            ? "Conflicting edition evidence. Saved to Needs attention. Scan the card again."
                            : "Printing could not be verified. Saved to Needs attention. Scan the card again.",
                        canRetryScan: true
                    )
                }
                return
            }
            if request.subject.slab != nil {
                // The catalog and label could not agree on a unique finish. A
                // graded slab must still commit immediately; the banner offers
                // the same options later without pausing recognition.
                await route(
                    ResolvedScan(
                        request: request,
                        card: card,
                        resolved: ResolvedVariant(
                            variant: nil,
                            resolution: .catalogSilent
                        ),
                        identityResolution: identityResolution,
                        pokemonPrintRun: pokemonPrintRun,
                        options: options,
                        catalogRetrievedAt: catalogRetrievedAt
                    )
                )
                return
            }
            var duplicateChoiceContext: PendingDuplicateChoiceContext?
            if request.purpose == .collection, !hasHeldRepeatAuthorization(for: request, card: card) {
                switch prepareFinishChoiceDuplicate(
                    for: ConsecutiveScanIdentity(card: card, subject: request.subject)
                ) {
                case .ordinary:
                    break
                case .suppress:
                    suppressCollectionCandidate(
                        encounterID: request.encounterID,
                        subject: request.subject,
                        card: card
                    )
                    return
                case let .duplicate(context):
                    duplicateChoiceContext = context
                }
            }
            receipt = nil
            receiptTask?.cancel()
            cancelSuccessHold()
            pendingChoice = PendingVariantChoice(
                request: request,
                card: card,
                options: options,
                pokemonPrintRun: pokemonPrintRun,
                catalogRetrievedAt: catalogRetrievedAt,
                identityResolution: identityResolution,
                lockDidNotApply: lockDidNotApply,
                duplicateChoiceContext: duplicateChoiceContext
            )
            recordInterruption(.variant, encounterID: request.encounterID)
            scanner.pauseRecognition()
            if let lockDidNotApply {
                show(ScanNote(text: "No \(lockDidNotApply.label) printing of this card", tone: .info))
            }
            feedback.needsChoice()
        }
    }

    // MARK: - Resolved destinations

    private func route(
        _ resolvedScan: ResolvedScan,
        duplicateChoiceContext: PendingDuplicateChoiceContext? = nil,
        retryVariantChoice: PendingVariantChoice? = nil
    ) async {
        guard isCurrent(resolvedScan.request) else {
            endOneCardScan(
                encounterID: resolvedScan.request.encounterID,
                outcome: "cancelled"
            )
            return
        }
        switch resolvedScan.request.purpose {
        case .collection:
            let candidate = CollectionCommitCandidate(resolvedScan: resolvedScan)
            if let duplicateChoiceContext,
               isValidDuplicateChoiceContext(duplicateChoiceContext, for: candidate) {
                let outcome = await commitAuthorizedCollectionCandidate(
                    candidate,
                    authorization: .addAnother
                )
                guard outcome == .committed else {
                    if outcome == .failed, isCurrent(resolvedScan.request), let retryVariantChoice {
                        pendingChoice = retryVariantChoice
                        scanner.pauseRecognition()
                    }
                    return
                }
                pruneSpatialResetProofsToLiveHistory()
            } else {
                await routeCollectionCandidate(candidate)
            }
        case .priceCheck:
            presentPriceCheck(resolvedScan)
        case .tradeAnalyzer:
            appendTradeScan(resolvedScan)
        }
    }

    /// A successful collection add is the only operation that appends session
    /// history. The display rail is updated from that same mutation, but is not
    /// consulted for duplicate correctness.
    private func receiveGradedSlabCertificationRefinement(
        encounterID: UUID,
        previous: ScanSubject,
        updated: ScanSubject
    ) {
        guard isScannerSessionActive,
              previous.identifier == updated.identifier,
              let previousSlab = previous.slab,
              let updatedSlab = updated.slab,
              SlabEvidenceConfirmationWindow.isCertificateRefinement(
                from: previousSlab,
                to: updatedSlab
              ) else { return }
        pendingGradedCertificationRefinements[encounterID] = updated
        Task { @MainActor [weak self] in
            await self?.applyPendingGradedCertificationRefinement(for: encounterID)
        }
    }

    private func receivePostCommitSlabEvidence(
        encounterID: UUID,
        evidence: GradedSlabEvidence
    ) {
        guard isScannerSessionActive,
              isStorageGenerationCurrent,
              purpose == .collection,
              subjectMode == .raw else { return }
        if let committed = committedSessionHistory.first(where: {
            $0.encounterID == encounterID
        }), let scan = sessionScans.first(where: { $0.id == committed.id }) {
            publishSlabConversionOffer(for: scan, evidence: evidence)
            return
        }
        if pendingPostCommitSlabEvidence[encounterID] == nil {
            pendingPostCommitSlabEvidenceOrder.append(encounterID)
        }
        pendingPostCommitSlabEvidence[encounterID] = evidence
        while pendingPostCommitSlabEvidenceOrder.count > 8 {
            let oldest = pendingPostCommitSlabEvidenceOrder.removeFirst()
            pendingPostCommitSlabEvidence.removeValue(forKey: oldest)
        }
    }

    private func publishSlabConversionOffer(
        for scan: RecentScan,
        evidence: GradedSlabEvidence
    ) {
        guard purpose == .collection,
              subjectMode == .raw,
              scan.subject.slab == nil else { return }
        let offer = PendingSlabConversionOffer(
            scanID: scan.id,
            evidence: evidence,
            cardName: scan.card.name
        )
        slabConversionOfferTask?.cancel()
        pendingSlabConversionOffer = offer
        slabConversionOfferTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled,
                  self?.pendingSlabConversionOffer?.id == offer.id else { return }
            self?.pendingSlabConversionOffer = nil
            self?.slabConversionOfferTask = nil
        }
    }

    func dismissSlabConversionOffer() {
        slabConversionOfferTask?.cancel()
        slabConversionOfferTask = nil
        pendingSlabConversionOffer = nil
    }

    func convertRawScanToGraded(scanID: RecentScan.ID) async {
        guard let offer = pendingSlabConversionOffer,
              offer.scanID == scanID,
              purpose == .collection,
              subjectMode == .raw,
              isStorageGenerationCurrent,
              let scan = sessionScans.first(where: { $0.id == scanID }),
              scan.subject.slab == nil,
              !undoingScanIDs.contains(scanID),
              let collectionWriter else { return }
        let writeSessionID = scannerSessionID
        beginTrackedWrite(for: writeSessionID)
        defer { endTrackedWrite(for: writeSessionID) }

        do {
            let collectionWriter = await collectionWriter.value
            let conversion = {
                try await collectionWriter.convertRawScanToGraded(
                    scan,
                    evidence: offer.evidence
                )
            }
            let mutation: CollectionMutation
            if await collectionWriter.requiresPriceIdentityExclusivity(
                forRawConversion: scan,
                evidence: offer.evidence
            ) {
                mutation = try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
                    try await conversion()
                }
            } else {
                mutation = try await CollectionExclusiveWrites.retryingIfRequired {
                    try await conversion()
                }
            }
            guard writeSessionID == scannerSessionID,
                  isStorageGenerationCurrent else { return }
            dismissSlabConversionOffer()
            if let committed = committedSessionHistory.first(where: { $0.id == scanID }) {
                _ = takePendingPostCommitSlabEvidence(for: committed.encounterID)
            }

            if mutation.wasDuplicate {
                removeCommittedScanProjection(scanID)
                if receipt?.scanID == scanID { dismissReceipt() }
                show(ScanNote(text: "This certified card is already in your collection", tone: .info))
                return
            }

            let subject = ScanSubject(identifier: scan.subject.identifier, slab: offer.evidence,
                inferredNameReadings: scan.subject.inferredNameReadings, printedEdition: scan.subject.printedEdition)
            let pendingPrice = PriceLookup.unavailable(.justTCG)
            let converted = scan.updating(
                subject: subject,
                mutation: mutation
            ).updating(price: pendingPrice, isGradedPricePending: true)
            replaceCommittedScanProjection(converted)
            if let currentReceipt = receipt, currentReceipt.scanID == scanID {
                let updatedReceipt = currentReceipt.updating(for: converted)
                receipt = updatedReceipt
                scheduleReceiptDismissal(for: updatedReceipt)
            }
            show(ScanNote(text: "Saved as \(offer.gradeDescription) — checking graded price", tone: .info))
            queueGradedBinding(scanID: scanID)
        } catch {
            guard writeSessionID == scannerSessionID else { return }
            show(ScanNote(text: "This card could not be converted to a graded scan", tone: .problem))
            feedback.problem()
        }
    }

    private func removeCommittedScanProjection(_ scanID: RecentScan.ID) {
        sessionScans.removeAll { $0.id == scanID }
        removeCommittedHistory(for: scanID)
        successCount = max(0, successCount - 1)
    }

    private func replaceCommittedScanProjection(_ scan: RecentScan) {
        if let index = sessionScans.firstIndex(where: { $0.id == scan.id }) {
            sessionScans[index] = scan
        }
        if let index = committedSessionHistory.firstIndex(where: { $0.id == scan.id }) {
            let previous = committedSessionHistory[index]
            committedSessionHistory[index] = CommittedSessionScan(
                id: previous.id,
                identity: ConsecutiveScanIdentity(card: scan.card, subject: scan.subject),
                presentationToken: previous.presentationToken,
                encounterID: previous.encounterID
            )
        }
    }

    private func queueGradedBinding(scanID: RecentScan.ID) {
        guard let scan = sessionScans.first(where: { $0.id == scanID }),
              let slab = scan.subject.slab,
              let collectionWriter,
              gradedBindingScanIDs.insert(scanID).inserted else { return }
        let writeSessionID = scannerSessionID
        let shouldContinue = storageGenerationContinuation
        let expectedIdentity = GradedBindingIdentity(finishID: scan.resolved.variant?.id,
            printRun: scan.pokemonPrintRun)
        let encounterID = committedSessionHistory.first(where: { $0.id == scanID })?.encounterID.uuidString ?? "none"
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.gradedBindingScanIDs.remove(scanID)
                if let latest = self.sessionScans.first(where: { $0.id == scanID }),
                   writeSessionID == self.scannerSessionID,
                   (latest.resolved.variant != scan.resolved.variant || latest.pokemonPrintRun != scan.pokemonPrintRun) {
                    if latest.isGradedPricePending { self.queueGradedBinding(scanID: scanID) }
                } else {
                    self.clearGradedPricePending(scanID: scanID)
                }
            }
            let lookupID = PerformanceSignpost.makeID()
            let lookupState = PerformanceSignpost.beginInterval(
                "gradedPriceLookup",
                id: lookupID,
                "scan=\(scanID.uuidString) encounter=\(encounterID)"
            )
            PerformanceSignpost.emitEvent(
                "gradedPriceLookupStarted",
                "scan=\(scanID.uuidString) encounter=\(encounterID)"
            )
            let outcome = await self.gradedResolver.resolve(
                card: scan.card,
                slab: GradedSlabEvidence(company: slab.company, grade: slab.grade,
                    certificationNumber: slab.certificationNumber, labelCardText: slab.labelCardText,
                    printedFinish: scan.resolved.variant ?? slab.printedFinish,
                    printedPrintRun: scan.pokemonPrintRun ?? slab.printedPrintRun),
                pokemonPrintRun: scan.pokemonPrintRun
            )
            let lookupResult: String
            switch outcome {
            case .bound: lookupResult = "bound"
            case .cardNotTracked: lookupResult = "card-not-tracked"
            case .noGradedListings: lookupResult = "no-listings"
            case .gradeNotTracked: lookupResult = "grade-not-tracked"
            case let .blocked(reason): lookupResult = "blocked-\(reason)"
            case .unavailable: lookupResult = "unavailable"
            }
            PerformanceSignpost.endInterval(
                "gradedPriceLookup",
                lookupState,
                "scan=\(scanID.uuidString) encounter=\(encounterID) result=\(lookupResult)"
            )
            PerformanceSignpost.emitEvent(
                "gradedPriceLookupFinished",
                "scan=\(scanID.uuidString) encounter=\(encounterID) result=\(lookupResult)"
            )
            // A saved holding outlives the scanner presentation. Resolve its
            // latest key while the session exists; after departure the writer
            // follows durable aliases and rechecks the expected finish/run.
            let currentCollectionKey: @MainActor () -> String? = {
                guard !Task.isCancelled, shouldContinue?() ?? true,
                      self.isStorageGenerationCurrent,
                      !self.undoingScanIDs.contains(scanID) else { return nil }
                guard writeSessionID == self.scannerSessionID else {
                    return scan.mutation.collectionKey
                }
                guard let current = self.sessionScans.first(where: { $0.id == scanID }),
                      current.resolved.variant == scan.resolved.variant,
                      current.pokemonPrintRun == scan.pokemonPrintRun,
                      Self.isCompatibleGradedEvidence(current.subject.slab, with: slab) else { return nil }
                return current.mutation.collectionKey
            }
            guard currentCollectionKey() != nil else { return }
            guard case let .bound(variant) = outcome else {
                if writeSessionID == self.scannerSessionID {
                    self.updateGradedScanPrice(.unavailable(.justTCG), scanID: scanID)
                }
                if let coverage = outcome.marketCoverage {
                    do {
                        let collectionWriter = await collectionWriter.value
                        guard let collectionKey = currentCollectionKey() else { return }
                        let shouldTrackWrite = writeSessionID == self.scannerSessionID
                        if shouldTrackWrite { self.beginTrackedWrite(for: writeSessionID) }
                        defer { if shouldTrackWrite { self.endTrackedWrite(for: writeSessionID) } }
                        let saved = try await collectionWriter.recordGradedMarketCoverage(
                            collectionKey: collectionKey,
                            coverage: coverage,
                            expectedIdentity: expectedIdentity
                        )
                        if !saved, writeSessionID == self.scannerSessionID, currentCollectionKey() != nil {
                            self.show(ScanNote(text: "Graded price status could not be saved", tone: .info))
                        }
                    } catch {
                        guard writeSessionID == self.scannerSessionID, currentCollectionKey() != nil else { return }
                        self.show(ScanNote(text: "Graded price status could not be saved", tone: .info))
                    }
                }
                if writeSessionID == self.scannerSessionID, currentCollectionKey() != nil {
                    self.noteGradedBindingOutcome(outcome, slab: slab)
                }
                return
            }
            do {
                let collectionWriter = await collectionWriter.value
                // Once the vendor has supplied an exact graded variant, the
                // user-initiated identity promotion takes priority over the
                // background refresh. The existing suspension cancels and
                // retains interrupted refresh work for replay after the
                // structural write; it never skips the identity gate.
                // Only track the actual ownership write, not vendor lookup.
                let bindLatest: @MainActor () async throws -> GradedVariantBindingReceipt? = {
                    guard let collectionKey = currentCollectionKey() else { return nil }

                    let shouldTrackWrite = writeSessionID == self.scannerSessionID
                    if shouldTrackWrite { self.beginTrackedWrite(for: writeSessionID) }
                    defer {
                        if shouldTrackWrite { self.endTrackedWrite(for: writeSessionID) }
                    }
                    return try await collectionWriter.bindScannedGraded(
                        collectionKey: collectionKey,
                        variant: variant,
                        expectedIdentity: expectedIdentity
                    )
                }
                let bindingID = PerformanceSignpost.makeID()
                let bindingState = PerformanceSignpost.beginInterval(
                    "gradedPriceBindingCommit", id: bindingID,
                    "scan=\(scanID.uuidString) encounter=\(encounterID)"
                )
                defer {
                    PerformanceSignpost.endInterval(
                        "gradedPriceBindingCommit", bindingState,
                        "scan=\(scanID.uuidString) encounter=\(encounterID)"
                    )
                }
                let resolvedBinding: GradedVariantBindingReceipt?
                // This read is only an optimization. The serialized writer
                // rechecks the current row and throws if a promotion became
                // necessary after this preflight.
                let preflightKey = currentCollectionKey()
                if let preflightKey,
                   await collectionWriter.requiresGradedBindingPromotion(for: preflightKey) {
                    resolvedBinding = try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
                        try await bindLatest()
                    }
                } else {
                    resolvedBinding = try await CollectionExclusiveWrites.retryingIfRequired {
                        try await bindLatest()
                    }
                }
                guard let binding = resolvedBinding else {
                    guard writeSessionID == self.scannerSessionID,
                          self.isStorageGenerationCurrent,
                          !self.undoingScanIDs.contains(scanID),
                          let stillCurrent = self.sessionScans.first(where: { $0.id == scanID }),
                          stillCurrent.resolved.variant == scan.resolved.variant,
                          stillCurrent.pokemonPrintRun == scan.pokemonPrintRun,
                          Self.isCompatibleGradedEvidence(stillCurrent.subject.slab, with: slab) else {
                        return
                    }
                    self.updateGradedScanPrice(.unavailable(.justTCG), scanID: scanID)
                    return
                }
                guard writeSessionID == self.scannerSessionID,
                      self.isStorageGenerationCurrent,
                      !self.undoingScanIDs.contains(scanID),
                      let stillCurrent = self.sessionScans.first(where: { $0.id == scanID }),
                      stillCurrent.resolved.variant == scan.resolved.variant,
                      stillCurrent.pokemonPrintRun == scan.pokemonPrintRun,
                      Self.isCompatibleGradedEvidence(stillCurrent.subject.slab, with: slab) else { return }
                self.updateGradedScanPrice(binding.quote, scanID: scanID)
                if case .unavailable = binding.quote {
                    self.noteGradedBindingOutcome(.bound(variant), slab: slab)
                }
            } catch {
                guard writeSessionID == self.scannerSessionID,
                      self.isStorageGenerationCurrent,
                      let latest = self.sessionScans.first(where: { $0.id == scanID }),
                      latest.resolved.variant == scan.resolved.variant,
                      latest.pokemonPrintRun == scan.pokemonPrintRun else { return }
                self.updateGradedScanPrice(.unavailable(.justTCG), scanID: scanID)
                self.show(ScanNote(text: "Graded price could not be saved", tone: .info))
            }
        }
    }

    private static func isCompatibleGradedEvidence(
        _ current: GradedSlabEvidence?,
        with requested: GradedSlabEvidence
    ) -> Bool {
        guard let current else { return false }
        return current == requested
            || SlabEvidenceConfirmationWindow.isCertificateRefinement(
                from: requested,
                to: current
            )
    }

    private func noteGradedBindingOutcome(_ outcome: ScannedGradedOutcome, slab: GradedSlabEvidence) {
        let message: String?
        switch outcome {
        case .bound(let variant):
            message = variant.marketPriceUSD == nil
                ? "\(slab.grade.display(company: slab.company)) added — no graded price published"
                : nil
        case .cardNotTracked:
            message = "\(slab.grade.display(company: slab.company)) added — no matching graded card on JustTCG"
        case .noGradedListings:
            message = "\(slab.grade.display(company: slab.company)) added — no graded listings on JustTCG yet"
        case .gradeNotTracked:
            message = "\(slab.grade.display(company: slab.company)) added — this grade isn’t listed on JustTCG yet"
        case let .blocked(reason):
            let description: String
            switch reason {
            case .unsupportedGame:
                description = "graded pricing is unavailable for this game"
            case .missingCredentials:
                description = "add a JustTCG key in Pricing Settings for graded prices"
            case .unresolvedFinish:
                description = "confirm the printed finish in Collection to price this slab"
            case .incompleteSearch:
                description = "graded price search was incomplete; try again later"
            case .unresolvedIdentity:
                description = "graded market identity could not be verified"
            }
            message = "\(slab.grade.display(company: slab.company)) added — \(description)"
        case .unavailable:
            message = "\(slab.grade.display(company: slab.company)) added — graded price check failed; retry later"
        }
        if let message { show(ScanNote(text: message, tone: .info)) }
    }

    private func updateGradedScanPrice(_ quote: PriceLookup, scanID: RecentScan.ID) {
        guard let scan = sessionScans.first(where: { $0.id == scanID }) else { return }
        let finalQuote: PriceLookup
        if case .price = scan.price, case .unavailable = quote {
            finalQuote = scan.price
        } else {
            finalQuote = quote
        }
        let replacement = scan.updating(price: finalQuote, isGradedPricePending: false)
        if let index = sessionScans.firstIndex(where: { $0.id == scanID }) {
            sessionScans[index] = replacement
        }
        if receipt?.scanID == scanID {
            receipt = receipt?.updating(price: finalQuote)
            if let receipt { scheduleReceiptDismissal(for: receipt) }
        }
        if case .price = finalQuote {
            gradedPricePulseTask?.cancel()
            gradedPriceUpdatedScanID = scanID
            gradedPricePulseTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.gradedPricePulseLifetime)
                guard !Task.isCancelled, self?.gradedPriceUpdatedScanID == scanID else { return }
                self?.gradedPriceUpdatedScanID = nil
                self?.gradedPricePulseTask = nil
            }
        }
    }

    private func clearGradedPricePending(scanID: RecentScan.ID) {
        guard let scan = sessionScans.first(where: { $0.id == scanID }),
              scan.isGradedPricePending else { return }
        let replacement = scan.updating(price: scan.price, isGradedPricePending: false)
        replaceCommittedScanProjection(replacement)
        if let currentReceipt = receipt, currentReceipt.scanID == scanID {
            let updatedReceipt = currentReceipt.updating(for: replacement)
            receipt = updatedReceipt
            scheduleReceiptDismissal(for: updatedReceipt)
        }
    }

    private func applyPendingGradedCertificationRefinement(for encounterID: UUID) async {
        guard !gradedCertificationRefinementsInFlight.contains(encounterID),
              let updatedSubject = pendingGradedCertificationRefinements[encounterID],
              let committed = committedSessionHistory.last(where: {
                  $0.encounterID == encounterID
              }),
              let scan = sessionScans.first(where: { $0.id == committed.id }),
              scan.subject.slab?.certificationNumber == nil,
              let updatedSlab = updatedSubject.slab else { return }

        let sessionID = scannerSessionID
        gradedCertificationRefinementsInFlight.insert(encounterID)
        defer {
            if sessionID == scannerSessionID {
                gradedCertificationRefinementsInFlight.remove(encounterID)
            }
        }

        beginTrackedWrite(for: sessionID)
        defer { endTrackedWrite(for: sessionID) }
        guard let collectionWriter else {
            pendingGradedCertificationRefinements.removeValue(forKey: encounterID)
            show(ScanNote(text: "The slab certificate could not be saved", tone: .problem))
            feedback.problem()
            return
        }

        let mutation: CollectionMutation
        do {
            let collectionWriter = await collectionWriter.value
            let refinementOverride = certificationRefinementOverride
            let refine = {
                if let refinementOverride { return try await refinementOverride(scan, updatedSlab) }
                return try await collectionWriter.refineGradedCertification(
                    for: scan,
                    to: updatedSlab
                )
            }
            let refinedMutation: CollectionMutation?
            if await collectionWriter.requiresGradedBindingPromotion(
                for: scan.mutation.collectionKey
            ) {
                refinedMutation = try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
                    try await refine()
                }
            } else {
                refinedMutation = try await CollectionExclusiveWrites.retryingIfRequired {
                    try await refine()
                }
            }
            guard sessionID == scannerSessionID,
                  isStorageGenerationCurrent else { return }
            guard let refinedMutation else {
                pendingGradedCertificationRefinements.removeValue(forKey: encounterID)
                show(ScanNote(text: "The slab certificate could not be matched to the saved scan", tone: .problem))
                feedback.problem()
                return
            }
            if refinedMutation.wasDuplicate {
                sessionScans.removeAll { $0.id == scan.id }
                committedSessionHistory.removeAll { $0.id == scan.id }
                successCount = max(0, successCount - 1)
                if receipt?.scanID == scan.id {
                    dismissReceipt()
                }
                show(ScanNote(text: "This slab is already in your collection", tone: .info))
                pendingGradedCertificationRefinements.removeValue(forKey: encounterID)
                return
            }
            mutation = refinedMutation
        } catch {
            guard sessionID == scannerSessionID,
                  isStorageGenerationCurrent else { return }
            pendingGradedCertificationRefinements.removeValue(forKey: encounterID)
            show(ScanNote(text: "The slab certificate could not be saved", tone: .problem))
            feedback.problem()
            return
        }

        guard sessionID == scannerSessionID,
              isStorageGenerationCurrent else { return }
        let refinedScan = scan.updating(subject: updatedSubject, mutation: mutation)
        if let index = sessionScans.firstIndex(where: { $0.id == scan.id }) {
            sessionScans[index] = refinedScan
        }
        if let index = committedSessionHistory.firstIndex(where: { $0.id == scan.id }) {
            let previousCommit = committedSessionHistory[index]
            committedSessionHistory[index] = CommittedSessionScan(
                id: previousCommit.id,
                identity: ConsecutiveScanIdentity(
                    card: scan.card,
                    subject: updatedSubject
                ),
                presentationToken: previousCommit.presentationToken,
                encounterID: previousCommit.encounterID
            )
        }
        pendingGradedCertificationRefinements.removeValue(forKey: encounterID)
    }

    private func appendCommittedScan(
        _ candidate: CollectionCommitCandidate,
        mutation: CollectionMutation
    ) {
        dismissSlabConversionOffer()
        let shownPrice = candidate.subject.slab == nil
            ? storedQuoteIfUnchecked(candidate.price, for: candidate.card, variant: candidate.resolved.variant,
                                     pokemonPrintRun: candidate.pokemonPrintRun)
            : candidate.price
        let scan = RecentScan(
            subject: candidate.subject,
            card: candidate.card,
            resolved: candidate.resolved,
            pokemonPrintRun: candidate.pokemonPrintRun,
            catalogRetrievedAt: candidate.catalogRetrievedAt,
            options: candidate.options,
            mutation: mutation,
            price: shownPrice,
            isGradedPricePending: candidate.isGradedPricePending
        )
        let committed = CommittedSessionScan(
            id: scan.id,
            identity: candidate.identity,
            presentationToken: UUID(),
            encounterID: candidate.encounterID
        )

        // The session list is the projection of this successful store
        // mutation; review, accounting and the rail all read it.
        sessionScans.insert(scan, at: 0)
        committedSessionHistory.append(committed)
        if committedSessionHistory.count > Self.committedHistoryLimit {
            committedSessionHistory.removeFirst(
                committedSessionHistory.count - Self.committedHistoryLimit
            )
        }
        pruneSpatialResetProofsToLiveHistory()

        if candidate.subject.slab != nil,
           candidate.resolved.resolution == .catalogSilent,
           !candidate.options.isEmpty {
            pendingGradedVariantCorrection = PendingGradedVariantCorrection(
                scanID: scan.id,
                card: candidate.card,
                cardName: candidate.card.name,
                options: candidate.options
            )
        }

        // A provisional tracker may have exited while the catalog request was
        // still pending. Keep that positive evidence, but rebind it to the
        // committed presentation token created by this successful mutation.
        let candidateProofs = spatialResetProofs.filter {
            $0.encounterID == candidate.encounterID
        }
        spatialResetProofs.removeAll { $0.encounterID == candidate.encounterID }
        spatialResetProofs.append(contentsOf: candidateProofs.map { proof in
            SpatialResetProof(
                id: proof.id,
                encounterID: proof.encounterID,
                presentationToken: proof.presentationToken ?? committed.presentationToken
            )
        })
        pruneSpatialResetProofsToLiveHistory()
        // A newer OCR confirmation may already be waiting while this write is
        // finishing. Do not erase that newer acknowledgement when the older
        // card becomes durable.
        clearAcknowledgement(for: candidate.encounterID)
        clearLookupNote(for: candidate.subject.suppressionKey)
        transientRetryCounts[candidate.subject.suppressionKey] = nil
        scanner.acceptedPresentation(
            encounterID: candidate.encounterID,
            presentationToken: committed.presentationToken
        )
        clearResolvedUnresolvedRows(
            for: candidate.card,
            sourceRowID: candidate.unresolvedScanID,
            suppressionKey: candidate.subject.suppressionKey
        )
        if candidate.subject.slab == nil {
            scanner.armPostCommitLabelWatch(encounterID: candidate.encounterID)
        }
        successCount += 1
        triggerSuccessHold()
        PerformanceSignpost.emitEvent("successUIPublication", candidate.encounterID.uuidString)
        endOneCardScan(encounterID: candidate.encounterID, outcome: "success")

        // The append is the persistence acknowledgement. The actual offer is
        // drained once the identification state also becomes idle; an automatic
        // commit reaches this method while `isProcessingIdentification` is still
        // true, and the publication guard must remain effective there too.
        drainDeferredHeldDuplicateOfferIfPossible()

        showReceipt(
            ScanReceipt(
                scanID: scan.id,
                name: candidate.card.name,
                identifier: candidate.identifier.scannerDisplayIdentifier(for: candidate.card),
                variantLabel: [
                    candidate.subject.slab.map {
                        $0.grade.display(company: $0.company)
                    },
                    candidate.pokemonPrintRun?.label,
                    candidate.subject.slab == nil
                        ? candidate.card.finishAndTreatmentDisplayLabel(for: candidate.resolved.variant)
                        : nil
                ]
                    .compactMap { $0 }
                    .joined(separator: " · "),
                treatmentDiagnostics: candidate.card.magicTreatmentDiagnostics,
                thumbnailURL: scan.thumbnailURL,
                price: shownPrice,
                isGradedPricePending: candidate.isGradedPricePending,
                isGraded: candidate.subject.slab != nil,
                resolution: candidate.resolved.resolution
            )
        )
        feedback.added()
        if let evidence = takePendingPostCommitSlabEvidence(for: candidate.encounterID) {
            publishSlabConversionOffer(for: scan, evidence: evidence)
        }
    }

    private func clearResolvedUnresolvedRows(
        for card: IdentifiedCard,
        sourceRowID: UUID? = nil,
        suppressionKey: ScanSuppressionKey? = nil,
        sessionID: UUID? = nil
    ) {
        let originSessionID = sessionID ?? scannerSessionID
        let removed = unresolvedScans.filter { row in
            guard row.game == card.game else { return false }
            if row.id == sourceRowID { return true }
            // A printing is shared by physical acquisitions. Only an ordinary
            // equivalent recovery in this encounter's session may be coalesced;
            // a failed commit or explicit extra copy owns its own recovery.
            guard originSessionID == scannerSessionID,
                  card.legacyIdentity != nil,
                  !row.isAdditionalCopy,
                  row.pendingCommit == nil,
                  row.mergeSessionID == scannerSessionID else { return false }
            if let suppressionKey,
               row.subject.suppressionKey == suppressionKey,
               (!row.needsSessionScopedMerge || row.mergeSessionID == scannerSessionID) {
                return true
            }
            return false
        }
        guard !removed.isEmpty else { return }
        let removedIDs = Set(removed.map(\.id))
        if originSessionID == scannerSessionID {
            countMetric(.needsAttentionResolved, by: removedIDs.count)
        }
        unresolvedScans.removeAll { removedIDs.contains($0.id) }
        sessionUnresolvedIDs.subtract(removedIDs)
        for id in removedIDs { unresolvedResolutionErrors[id] = nil }
    }

    private func uniquePokemonSetOwner(for denominator: Int) -> String? {
        let owners = currentPokemonOfficialCounts.compactMap { providerID, count in
            count == denominator ? providerID.lowercased() : nil
        }
        let uniqueOwners = Set(owners)
        guard uniqueOwners.count == 1 else { return nil }
        return uniqueOwners.first
    }

    private func takePendingPostCommitSlabEvidence(for encounterID: UUID) -> GradedSlabEvidence? {
        pendingPostCommitSlabEvidenceOrder.removeAll { $0 == encounterID }
        return pendingPostCommitSlabEvidence.removeValue(forKey: encounterID)
    }

    private func drainDeferredHeldDuplicateOfferIfPossible() {
        guard canPublishHeldDuplicateOffer,
              let deferred = deferredHeldDuplicateOffer,
              committedSessionHistory.contains(where: {
                  $0.encounterID == deferred.encounterID
              }) else {
            return
        }

        scanner.checkHeldPresentation(
            encounterID: deferred.encounterID,
            suppressionKey: deferred.subject.suppressionKey
        ) { [weak self] isHeld in
            MainActor.assumeIsolated {
                guard let self, self.deferredHeldDuplicateOffer == deferred else { return }
                guard self.canPublishHeldDuplicateOffer else { return }
                self.deferredHeldDuplicateOffer = nil
                guard isHeld,
                      let committed = self.committedSessionHistory.last(where: { $0.encounterID == deferred.encounterID }),
                      let scan = self.sessionScans.first(where: { $0.id == committed.id }),
                      scan.subject.suppressionKey == deferred.subject.suppressionKey else { return }
                self.publishHeldDuplicateOffer(
                    for: deferred.subject,
                    encounterID: deferred.encounterID,
                    previous: committed,
                    previousScan: scan
                )
            }
        }
    }

    enum CollectionCommitAuthorization {
        case automatic
        case addAnother
        case heldRepeat
    }

    private enum CollectionCommitOutcome {
        case committed, failed, requiresLookup, stale
    }

    /// Consecutive matching identities require spatial evidence before asking
    /// about another copy. A return after a different committed card adds normally.
    private func routeCollectionCandidate(_ candidate: CollectionCommitCandidate) async {
        if let rowID = candidate.unresolvedScanID,
           unresolvedScans.contains(where: { $0.id == rowID && $0.isAdditionalCopy }) {
            presentRecoveredDuplicate(candidate, rowID: rowID)
            return
        }
        if let authorizationID = candidate.heldRepeatAuthorizationID {
            await routeHeldRepeatCandidate(candidate, authorizationID: authorizationID)
            return
        }

        let decision = CollectionCandidateRoutingPolicy.decision(
            for: candidate.identity,
            previous: committedSessionHistory.last,
            history: committedSessionHistory,
            proofs: spatialResetProofs
        )

        switch decision {
        case .automatic:
            diagnostic("routingAutomatic")
            guard await commitAuthorizedCollectionCandidate(candidate, authorization: .automatic) == .committed else { return }
            pruneSpatialResetProofsToLiveHistory()
        case .suppress:
            suppressCollectionCandidate(
                encounterID: candidate.encounterID,
                subject: candidate.subject,
                card: candidate.card
            )
        case let .duplicate(evidence):
            diagnostic("routingDuplicatePrompt")
            guard let previous = committedSessionHistory.reversed().first(where: { committed in
                      committed.identity.matchesForDuplicateSuppression(candidate.identity)
                  }),
                  let consumedEvidence = takeDuplicateEvidence(evidence) else {
                scanner.keepPresentationSuppressed(encounterID: candidate.encounterID)
                endOneCardScan(encounterID: candidate.encounterID, outcome: "duplicate-proof-missing")
                clearAcknowledgement(for: candidate.encounterID)
                return
            }

            // Spatial evidence is consumed here and revalidated against the
            // committed presentation before an Add another write.
            // The detached candidate owns this snapshot while the user decides.
            pendingChoice = nil
            pendingPrintRunChoice = nil
            pendingIdentityChoice = nil
            cancelSuccessHold()
            pendingDuplicateConfirmation = PendingDuplicateConfirmation(
                candidate: candidate,
                evidence: consumedEvidence,
                previousScanID: previous.id,
                previousPresentationToken: previous.presentationToken,
                previousFinishLabel: sessionScans.first(where: {
                    $0.id == previous.id
                }).map(\.duplicateDisplayLabel)
            )
            recordInterruption(.duplicate, encounterID: candidate.encounterID)
            invalidateResolutionForDuplicatePrompt()
            scanner.pauseRecognition()
            feedback.needsChoice()
        }
    }

    private func presentRecoveredDuplicate(_ candidate: CollectionCommitCandidate, rowID: UUID) {
        guard let index = unresolvedScans.firstIndex(where: { $0.id == rowID && $0.isAdditionalCopy }) else { return }
        unresolvedScans[index].pendingCommit = candidate
        pendingDuplicateConfirmation = PendingDuplicateConfirmation(
            candidate: candidate,
            evidence: .needsAttention(rowID: rowID),
            previousScanID: rowID,
            previousPresentationToken: rowID,
            previousFinishLabel: nil
        )
        recordInterruption(.duplicate, encounterID: candidate.encounterID)
        scanner.pauseRecognition()
        feedback.needsChoice()
    }

    private func suppressCollectionCandidate(
        encounterID: UUID,
        subject: ScanSubject,
        card: IdentifiedCard,
        alreadyInCollection: Bool = false
    ) {
        diagnostic("routingSuppressed")
        if deferredHeldDuplicateOffer?.encounterID == encounterID {
            deferredHeldDuplicateOffer = nil
        }
        cancelSuccessHold()
        let suppressedIdentity = ConsecutiveScanIdentity(card: card, subject: subject)
        let previous = !alreadyInCollection
            ? committedSessionHistory.last(where: { $0.identity.matchesForDuplicateSuppression(suppressedIdentity) })
            : nil
        let previousSuppressionKey = previous.flatMap { committed in
            sessionScans.first(where: { $0.id == committed.id })?.subject.suppressionKey
        }
        scanner.keepPresentationSuppressed(
            encounterID: encounterID,
            rebindLatchTo: previous?.encounterID,
            suppressionKey: previousSuppressionKey
        )
        endOneCardScan(encounterID: encounterID, outcome: "suppressed")
        clearAcknowledgement(for: encounterID)
        let printedIdentifier = subject.identifier.scannerDisplayIdentifier(for: card)
        let cardLabel = printedIdentifier.isEmpty ? card.name : printedIdentifier
        let message = alreadyInCollection
            ? "\(cardLabel) is already in your collection"
            : "\(cardLabel) was already added this session"
        show(ScanNote(text: message, tone: .info, isDuplicateSuppression: true))
        spatialResetProofs.removeAll { $0.encounterID == encounterID }
        pruneSpatialResetProofsToLiveHistory()
    }

    /// Held-repeat candidates bypass duplicate interception only after the
    /// detached authorization is matched to the exact previous committed
    /// presentation and the resolved canonical identity. This deliberately
    /// resolves by stable scan ID rather than `committedSessionHistory.last`:
    /// the detached permit owns its original presentation, while foreign
    /// confirmations still terminate the permit before this guard can authorize
    /// anything.
    private func hasHeldRepeatAuthorization(for request: ScanRequest, card: IdentifiedCard) -> Bool {
        guard let state = heldRepeatAuthorizationState,
              request.heldRepeatAuthorizationID == state.authorization.id,
              state.wasConsumedByEncounter,
              request.subject.suppressionKey == state.offer.suppressionKey,
              ConsecutiveScanIdentity(card: card, subject: request.subject) == state.offer.identity,
              let previous = committedSessionHistory.first(where: { $0.id == state.offer.previousScanID }) else { return false }
        return previous.presentationToken == state.offer.previousPresentationToken
    }

    private func routeHeldRepeatCandidate(
        _ candidate: CollectionCommitCandidate,
        authorizationID: UUID
    ) async {
        guard let state = heldRepeatAuthorizationState,
              state.authorization.id == authorizationID,
              state.wasConsumedByEncounter,
              candidate.subject.suppressionKey == state.offer.suppressionKey,
              let previous = committedSessionHistory.first(where: {
                  $0.id == state.offer.previousScanID
              }),
              previous.presentationToken == state.offer.previousPresentationToken else {
            clearHeldRepeatState()
            scanner.keepPresentationSuppressed(encounterID: candidate.encounterID)
            endOneCardScan(encounterID: candidate.encounterID, outcome: "held-repeat-rejected")
            clearAcknowledgement(for: candidate.encounterID)
            diagnostic("routingHeldRepeatRejected")
            return
        }

        guard candidate.identity == state.offer.identity else {
            // The user's permit was for a different resolved card. It cannot
            // authorize this candidate, but this candidate still follows the
            // ordinary identity-first rules.
            clearHeldRepeatState()
            scanner.keepPresentationSuppressed(encounterID: candidate.encounterID)
            endOneCardScan(encounterID: candidate.encounterID, outcome: "held-repeat-mismatch")
            clearAcknowledgement(for: candidate.encounterID)
            diagnostic("routingHeldRepeatIdentityMismatch")
            return
        }

        heldRepeatAuthorizationState = nil
        heldDuplicateOffer = nil

        let outcome = await commitAuthorizedCollectionCandidate(candidate, authorization: .heldRepeat)
        guard outcome == .committed else {
            guard outcome == .failed else { return }
            // The consumed permit is never restored. Publish a fresh offer and
            // make the next tap create a new scanner-owned authorization.
            clearRecognizedAcknowledgement(for: candidate.encounterID)
            heldDuplicateOffer = state.offer
            scanner.restoreHeldRepeatAfterFailure()
            diagnostic("routingHeldRepeatSaveFailed")
            return
        }
        diagnostic("routingHeldRepeatCommitted")
    }

    private var isStorageGenerationCurrent: Bool {
        guard let storageGeneration else { return true }
        guard let storageGenerationToken else { return false }
        return storageGeneration.isCurrent(storageGenerationToken)
    }

    private var storageGenerationContinuation: PriceCheckContinuationCheck? {
        guard let storageGeneration,
              let storageGenerationToken else { return nil }
        return storageGeneration.continuation(for: storageGenerationToken)
    }

    private var writerContinuation: StorageGenerationContinuation {
        guard let storageGeneration else { return { true } }
        guard let storageGenerationToken else { return { false } }
        return storageGeneration.continuation(for: storageGenerationToken)
    }

    /// Takes a detached pending value before persistence starts. The caller for
    /// Add another therefore cannot re-enter duplicate interception, including
    /// on a double tap.
    private func commitAuthorizedCollectionCandidate(
        _ candidate: CollectionCommitCandidate,
        authorization: CollectionCommitAuthorization
    ) async -> CollectionCommitOutcome {
        guard !Task.isCancelled else { return .stale }
        if let rowID = candidate.unresolvedScanID {
            guard unresolvedScans.contains(where: { $0.id == rowID }),
                  !isUnresolvedWriteInFlight(id: rowID) else { return .stale }
        }
        let isAdditionalCopy: Bool
        switch authorization {
        case .automatic: isAdditionalCopy = false
        case .addAnother, .heldRepeat: isAdditionalCopy = true
        }
        guard isStorageGenerationCurrent else {
            clearAcknowledgement(for: candidate.encounterID)
            endOneCardScan(encounterID: candidate.encounterID, outcome: "storage-generation-stale")
            return .stale
        }
        guard gameRegistry.supports(candidate.card.game, .collectionWrite) else {
            fileUnresolved(request: scanRequest(for: candidate), reason: .saveFailed(inMemoryCandidateID: candidate.requestID),
                           pendingCommit: candidate, resolvedProviderID: candidate.card.physicalPrintingID)
            clearAcknowledgement(for: candidate.encounterID)
            endOneCardScan(encounterID: candidate.encounterID, outcome: "collection-game-write-disabled")
            show(ScanNote(text: "Collection saving is not enabled for this game yet. Saved to Needs attention.", tone: .problem))
            feedback.problem()
            return .failed
        }
        guard collectionAddOverride != nil || collectionWriter != nil else {
            fileUnresolved(
                request: scanRequest(for: candidate),
                reason: .saveFailed(inMemoryCandidateID: candidate.requestID),
                candidates: pokemonIdentity(for: candidate.card).map { [$0] } ?? [],
                pendingCommit: candidate,
                isAdditionalCopy: isAdditionalCopy
            )
            let message = "Recognized, but saving failed. Saved to Needs attention to retry."
            if !failAcknowledgement(
                for: candidate.encounterID,
                message: message
            ) {
                show(ScanNote(text: message, tone: .problem))
            }
            return .failed
        }

        let writeSessionID = scannerSessionID
        // Capture the storage identity before suspension; start() may replace
        // the view model's current token while this authorized write drains.
        let writeStorageIsCurrent = writerContinuation
        authorizedWriteRowIDs[candidate.requestID] = candidate.unresolvedScanID ?? candidate.encounterID
        let writeGeneration = scanGeneration
        defer { authorizedWriteRowIDs.removeValue(forKey: candidate.requestID) }
        scanAcknowledgement = ScanAcknowledgement(
            encounterID: candidate.encounterID,
            subject: candidate.subject,
            phase: .recognized,
            message: "Saving to your collection…"
        )
        beginTrackedWrite(for: writeSessionID)
        defer { endTrackedWrite(for: writeSessionID) }

        let revalidatesAcquisition = Self.revalidatesBundledAcquisition(candidate.identifier.game)
            || (candidate.identifier.game == .magic && candidate.identifier.namespace.hasPrefix("historical"))
        do {
            let mutation: CollectionMutation
            let addOverride = collectionAddOverride
            let writer = await collectionWriter?.value
            if revalidatesAcquisition {
                try await catalog.validateAcquisition(candidate.acquisitionIdentifier,
                    printingID: candidate.card.physicalPrintingID,
                    automatic: candidate.identityResolution != .userSelectedPrinting,
                    resolvedCard: candidate.card)
            }
            let writeCandidate = {
                if revalidatesAcquisition {
                    try await self.catalog.validateAcquisitionContext(candidate.acquisitionIdentifier)
                }
                if let addOverride {
                    guard writeStorageIsCurrent() else { throw CollectionStoreError.collectionBusy }
                    return try await addOverride(candidate)
                }
                if let writer {
                    guard writeStorageIsCurrent() else { throw CollectionStoreError.collectionBusy }
                    return try await writer.add(candidate, shouldContinue: writeStorageIsCurrent)
                }
                throw CollectionStoreError.collectionBusy
            }
            let requiresIdentityGate: Bool
            if let writer {
                requiresIdentityGate = await writer.requiresPriceIdentityExclusivity(
                    for: candidate
                )
            } else {
                requiresIdentityGate = false
            }
            if requiresIdentityGate {
                mutation = try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
                    try await writeCandidate()
                }
            } else {
                mutation = try await CollectionExclusiveWrites.retryingIfRequired {
                    try await writeCandidate()
                }
            }
            guard writeStorageIsCurrent() else {
                clearAcknowledgement(for: candidate.encounterID)
                if writeSessionID == scannerSessionID {
                    endOneCardScan(encounterID: candidate.encounterID, outcome: "storage-generation-stale")
                }
                return .stale
            }
            guard writeSessionID == scannerSessionID else {
                clearResolvedUnresolvedRows(for: candidate.card,
                    sourceRowID: candidate.unresolvedScanID, sessionID: writeSessionID)
                clearAcknowledgement(for: candidate.encounterID)
                return .stale
            }

            if mutation.wasDuplicate {
                if let identity = mutation.gradedIdentityToResolve {
                    queueCertifiedRescanPrice(candidate, mutation: mutation, identity: identity)
                }
                clearResolvedUnresolvedRows(
                    for: candidate.card,
                    sourceRowID: candidate.unresolvedScanID,
                    suppressionKey: candidate.subject.suppressionKey
                )
                show(ScanNote(text: "This certified card is already in your collection", tone: .info))
                clearAcknowledgement(for: candidate.encounterID)
                if pendingChoice?.request.id == candidate.requestID {
                    pendingChoice = nil
                }
                resumeRecognitionIfPossible()
                endOneCardScan(encounterID: candidate.encounterID, outcome: "certified-duplicate")
                diagnostic("certifiedDuplicateNoOp")
                return .committed
            }

            if pendingChoice?.request.id == candidate.requestID {
                pendingChoice = nil
            }
            appendCommittedScan(candidate, mutation: mutation)
            await applyPendingGradedCertificationRefinement(for: candidate.encounterID)
            if candidate.isGradedPricePending {
                if let committed = committedSessionHistory.first(where: {
                    $0.encounterID == candidate.encounterID
                }) {
                    queueGradedBinding(scanID: committed.id)
                }
            } else if let slab = candidate.subject.slab,
                      case let .bound(variant) = candidate.gradedOutcome {
                noteGradedBindingOutcome(.bound(variant), slab: slab)
            }
            if candidate.subject.slab == nil {
                queueFallbackPrice(
                    for: candidate.card,
                    variant: candidate.resolved.variant,
                    pokemonPrintRun: candidate.pokemonPrintRun,
                    catalogLookup: candidate.price
                )
            }
            resumeRecognitionIfPossible()
            diagnostic(candidate.subject.slab == nil ? "collectionCommit" : "gradedCollectionCommit")
            return .committed
        } catch {
            guard writeStorageIsCurrent() else {
                clearAcknowledgement(for: candidate.encounterID)
                if writeSessionID == scannerSessionID {
                    endOneCardScan(encounterID: candidate.encounterID, outcome: "storage-generation-stale")
                }
                return .stale
            }
            let presentsFeedback = writeSessionID == scannerSessionID && writeGeneration == scanGeneration
            if revalidatesAcquisition || candidate.identifier.game == .pokemon,
               error is CatalogLookupError {
                fileAcquisitionForLookup(candidate, isAdditionalCopy: isAdditionalCopy,
                    sessionID: writeSessionID, presentsFeedback: presentsFeedback)
                return presentsFeedback ? .requiresLookup : .stale
            }
            fileUnresolved(
                request: scanRequest(for: candidate),
                reason: .saveFailed(inMemoryCandidateID: candidate.requestID),
                candidates: pokemonIdentity(for: candidate.card).map { [$0] } ?? [],
                pendingCommit: candidate,
                isAdditionalCopy: isAdditionalCopy,
                sessionID: writeSessionID
            )
            // A pick from Needs attention keeps its row; say so on that row,
            // which is where the person is looking.
            if let rowID = candidate.unresolvedScanID,
               unresolvedScans.contains(where: { $0.id == rowID }) {
                unresolvedResolutionErrors[rowID] = "Couldn't add card. Tap Retry save to try again."
            }
            // The authorized write owns its recovery record after a transition,
            // but its abandoned presentation must never return to the scanner.
            guard presentsFeedback else {
                clearAcknowledgement(for: candidate.encounterID)
                return .stale
            }
            let message = "Recognized, but saving failed. Saved to Needs attention to retry."
            if !failAcknowledgement(
                for: candidate.encounterID,
                message: message
            ) {
                show(ScanNote(text: message, tone: .problem))
            }
            feedback.problem()
            return .failed
        }
    }

    private func queueCertifiedRescanPrice(
        _ candidate: CollectionCommitCandidate,
        mutation: CollectionMutation,
        identity: GradedRescanPriceIdentity
    ) {
        guard let slab = candidate.subject.slab, let collectionWriter else { return }
        // A rescan has no acquisition or undo receipt. Resolve the durable row
        // directly instead of appending a second scan to ownership history.
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.gradedResolver.resolve(
                card: candidate.card,
                slab: GradedSlabEvidence(company: slab.company, grade: slab.grade,
                    certificationNumber: slab.certificationNumber, labelCardText: slab.labelCardText,
                    printedFinish: identity.finish, printedPrintRun: identity.printRun),
                pokemonPrintRun: identity.printRun
            )
            guard self.isStorageGenerationCurrent, case let .bound(variant) = outcome else { return }
            let writer = await collectionWriter.value
            do {
                // A certified rescan is also an interactive identity correction.
                // Preempt and replay refresh work rather than awaiting its full pass.
                _ = try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
                    guard self.isStorageGenerationCurrent else { return nil as GradedVariantBindingReceipt? }
                    return try await writer.bindScannedGraded(collectionKey: mutation.collectionKey,
                        variant: variant,
                        expectedIdentity: GradedBindingIdentity(finishID: identity.finish?.id, printRun: identity.printRun))
                }
            } catch {
                // Ownership is already durable; an unavailable price can be
                // retried through ordinary collection refresh.
            }
        }
    }

    private func fileAcquisitionForLookup(_ candidate: CollectionCommitCandidate,
        isAdditionalCopy: Bool, sessionID: UUID? = nil, presentsFeedback: Bool = true) {
        let request = scanRequest(for: candidate)
        fileUnresolved(request: request, reason: .noCatalogEntry, isAdditionalCopy: isAdditionalCopy,
            sessionID: sessionID, acquisitionID: candidate.encounterID)
        // Recovery merging normally retains an in-memory failed save. This
        // candidate instead needs new printing evidence, including on Retry.
        let rowID = request.unresolvedScanID ?? request.encounterID
        if let index = unresolvedScans.firstIndex(where: { $0.id == rowID }) {
            var row = unresolvedScans[index]
            row.pendingCommit = nil
            row.printingCandidates = []
            row.resolvedProviderID = nil
            unresolvedScans[index] = row
        }
        guard presentsFeedback else { return }
        clearAcknowledgement(for: candidate.encounterID)
        endOneCardScan(encounterID: candidate.encounterID, outcome: "catalog-acquisition-stale")
        show(ScanNote(text: "The catalog changed. Review this card again in Needs attention.", tone: .problem))
        feedback.problem()
    }

    /// A local Magic printing (Stage 4 local authority) carries no price, which
    /// reads as not checked. Show the dated quote the price store already holds
    /// for that printing, finish and treatment instead. This only reads: the
    /// collection write and the queued live check still use the catalog lookup.
    private func storedQuoteIfUnchecked(
        _ catalogLookup: PriceLookup,
        for card: IdentifiedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?
    ) -> PriceLookup {
        guard card.game == .magic, catalogLookup == .unavailable(nil),
              let priceCheckCoordinator else { return catalogLookup }
        let key = CatalogQuoteKey.make(game: card.game, providerID: card.providerID, printRun: pokemonPrintRun,
                                       variantID: variant?.id,
                                       treatmentIDs: card.magicTreatments(for: variant).map(\.id))
        return priceCheckCoordinator.savedOwnedQuote(for: key).usablePrice.map(PriceLookup.price) ?? catalogLookup
    }

    /// Price metadata is secondary to a successful collection mutation. This
    /// keeps the scanner responsive while fetching a quote for offline catalog
    /// matches and using the optional fallback for missing provider prices.
    private func queueFallbackPrice(
        for card: IdentifiedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?,
        catalogLookup: PriceLookup
    ) {
        guard isStorageGenerationCurrent,
              PriceFallbackQuoteResolver.needsFallback(
                  catalogLookup,
                  identifiedCatalogCard: true
              ),
              let modelContainer,
              let collectionWriter,
              (priceQuoteService.supportsPricing(for: card.game)
                  || PokemonTCGCSVMapping.byCardID[card.providerID] != nil
                  || PriceVendorCredentials.hasKey) else { return }

        let printingID = pokemonPrintRun.map { "\(card.providerID)@\($0.rawValue)" }
            ?? card.providerID
        let treatmentIDs = MagicTreatmentKeyCodec.storedIDs(
            from: card.magicTreatments(for: variant)
        )
        let key = PriceRecord.key(
            game: card.game,
            printingID: printingID,
            variantID: variant?.id,
            treatmentIDs: treatmentIDs
        )
        let queueFallbackPriceState = PerformanceSignpost.beginInterval(
            "queueFallbackPriceScan",
            id: PerformanceSignpost.makeID(),
            "sessionScans=\(sessionScans.count)"
        )
        defer {
            PerformanceSignpost.endInterval(
                "queueFallbackPriceScan",
                queueFallbackPriceState,
                "sessionScans=\(sessionScans.count)"
            )
        }
        let sessionID = scannerSessionID
        let interestedScanIDs = Set(
            sessionScans
                .filter { fallbackPriceKey(for: $0) == key }
                .map(\.id)
        )
        applyFallbackQuote(nil, priceKey: key,
            scanIDsBySession: [sessionID: interestedScanIDs], isPricePending: true)
        loadOnDevicePrice(for: card, variant: variant, pokemonPrintRun: pokemonPrintRun,
                          priceKey: key, sessionID: sessionID, scanIDs: interestedScanIDs)
        if fallbackQuoteTasks[key] != nil {
            fallbackQuoteScanIDs[key, default: [:]][sessionID, default: []]
                .formUnion(interestedScanIDs)
            return
        }
        fallbackQuoteScanIDs[key] = [sessionID: interestedScanIDs]

        // Price Check/fallback writes are independent of the scanner's main
        // context. The identity is a value snapshot, so no SwiftData model is
        // retained while the paced vendor request is in flight.
        let fallbackContext = ModelContext(modelContainer)
        let resolver = PriceFallbackQuoteResolver(context: fallbackContext, shouldContinue: writerContinuation)
        let fallbackQuoteOverride = self.fallbackQuoteOverride
        let resolveFallback = { @MainActor in
            if let fallbackQuoteOverride {
                return await fallbackQuoteOverride(card, variant, pokemonPrintRun)
            }
            return await resolver.resolve(card: card, variant: variant, pokemonPrintRun: pokemonPrintRun)
        }
        let shouldContinue = writerContinuation
        let task = Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.applyFallbackQuote(nil, priceKey: key,
                        scanIDsBySession: self.fallbackQuoteScanIDs[key] ?? [:])
                }
                self?.fallbackQuoteTasks[key] = nil
                self?.fallbackQuoteScanIDs[key] = nil
            }
            guard let self, !Task.isCancelled, self.isStorageGenerationCurrent else { return }

            let result: PriceFallbackQuoteResolution
            if self.priceQuoteService.supportsStoredPrintingRefresh(for: card.game)
                || catalogLookup == .unavailable(nil) {
                do {
                    let quote = try await self.priceQuoteService.refresh(
                        card: card, variant: variant, pokemonPrintRun: pokemonPrintRun)
                    guard !Task.isCancelled, self.isStorageGenerationCurrent else { return }
                    if PriceFallbackQuoteResolver.needsFallback(quote, identifiedCatalogCard: true),
                       self.priceQuoteService.allowsProviderFallback(for: card.game),
                       PriceVendorCredentials.hasKey {
                        let fallback = await resolveFallback()
                        if case .lookup = fallback { result = fallback }
                        else { result = .lookup(quote) }
                    } else {
                        result = .lookup(quote)
                    }
                } catch is CancellationError { return }
                catch let error as URLError where error.code == .cancelled { return }
                catch PriceQuoteError.pricingUnsupported { return }
                catch PriceQuoteError.identityMismatch { return }
                catch PriceQuoteError.mappingUnavailable { return }
                catch {
                    guard !Task.isCancelled, self.isStorageGenerationCurrent,
                          self.priceQuoteService.allowsProviderFallback(for: card.game),
                          PriceVendorCredentials.hasKey else { return }
                    result = await resolveFallback()
                }
            } else {
                result = await resolveFallback()
            }
            switch result {
            case let .lookup(quote):
                guard !Task.isCancelled, self.isStorageGenerationCurrent else { return }
                let identityKey = ProductIdentity.key(
                    game: card.game,
                    printingID: printingID,
                    variantID: variant?.id,
                    treatmentIDs: treatmentIDs
                )
                let marketVariantID = ProductIdentityStore(context: fallbackContext)
                    .cachedVariantID(forKey: identityKey)
                guard self.isStorageGenerationCurrent else { return }
                let writer = await collectionWriter.value
                guard (try? await writer.storeCatalogPrice(quote, game: card.game, printingID: printingID,
                    variantID: variant?.id, treatments: treatmentIDs, marketVariantID: marketVariantID,
                    shouldContinue: shouldContinue)) == true,
                      self.isStorageGenerationCurrent else { return }
                self.applyFallbackQuote(
                    quote,
                    priceKey: key,
                    scanIDsBySession: self.fallbackQuoteScanIDs[key] ?? [:]
                )
            case .failed:
                break
            }
        }
        fallbackQuoteTasks[key] = task
    }

    /// Shows an eligible on-device price on scans whose live price check is
    /// in flight. Display only: the live answer, never this price, is what
    /// `storeCatalogPrice` writes.
    private func loadOnDevicePrice(for card: IdentifiedCard, variant: PhysicalVariant?,
                                   pokemonPrintRun: PokemonPrintRun?, priceKey: String,
                                   sessionID: UUID, scanIDs: Set<UUID>) {
        guard !scanIDs.isEmpty, let priceCheckCoordinator else { return }
        let taskID = UUID()
        scanOnDevicePriceTasks[taskID] = Task { @MainActor [weak self] in
            defer { self?.scanOnDevicePriceTasks[taskID] = nil }
            guard let price = await priceCheckCoordinator.onDevicePrice(card: card, variant: variant,
                                                                        pokemonPrintRun: pokemonPrintRun),
                  let self, !Task.isCancelled, self.isStorageGenerationCurrent,
                  self.scannerSessionID == sessionID else { return }
            self.applyOnDevicePrice(price, priceKey: priceKey, scanIDs: scanIDs)
        }
    }

    private func applyOnDevicePrice(_ price: NormalizedPrice, priceKey: String, scanIDs: Set<UUID>) {
        var updatedScanIDs = Set<UUID>()
        for index in sessionScans.indices {
            var scan = sessionScans[index]
            // Only while the live check is in flight: once it answers, its
            // result (or its failure) is the newer evidence.
            guard scanIDs.contains(scan.id), scan.subject.slab == nil, scan.isPricePending,
                  scan.price.usablePrice == nil, fallbackPriceKey(for: scan) == priceKey else { continue }
            // A catalog answer of "no price" retrieved after the capture is
            // the more recent authority.
            if case .unavailable(_?) = scan.price, scan.catalogRetrievedAt > price.fetchedAt { continue }
            scan.onDevicePrice = price
            sessionScans[index] = scan
            updatedScanIDs.insert(scan.id)
        }
        if let currentReceipt = receipt, updatedScanIDs.contains(currentReceipt.scanID) {
            receipt = currentReceipt.updating(price: currentReceipt.price,
                isPricePending: currentReceipt.isPricePending, onDevicePrice: price)
        }
    }

    private func fallbackPriceKey(
        for card: IdentifiedCard,
        variant: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?
    ) -> String {
        let printingID = pokemonPrintRun.map { "\(card.providerID)@\($0.rawValue)" }
            ?? card.providerID
        let treatmentIDs = MagicTreatmentKeyCodec.storedIDs(
            from: card.magicTreatments(for: variant)
        )
        return PriceRecord.key(
            game: card.game,
            printingID: printingID,
            variantID: variant?.id,
            treatmentIDs: treatmentIDs
        )
    }

    private func fallbackPriceKey(for scan: RecentScan) -> String {
        fallbackPriceKey(
            for: scan.card,
            variant: scan.resolved.variant,
            pokemonPrintRun: scan.pokemonPrintRun
        )
    }

    private func applyFallbackQuote(
        _ quote: PriceLookup?,
        priceKey: String,
        scanIDsBySession: [UUID: Set<UUID>],
        isPricePending: Bool = false
    ) {
        guard isStorageGenerationCurrent else { return }
        let scanIDs = scanIDsBySession[scannerSessionID] ?? []
        guard !scanIDs.isEmpty else { return }

        // Diagnostic only: this loop scans every card added this session, and
        // fires once per JustTCG fallback price response — not a rare event.
        // The metadata carries `sessionScans`' size so an Instruments trace can
        // show whether this operation's cost grows with session length.
        let applyFallbackQuoteState = PerformanceSignpost.beginInterval(
            "applyFallbackQuoteScan",
            id: PerformanceSignpost.makeID(),
            "sessionScans=\(sessionScans.count)"
        )
        defer {
            PerformanceSignpost.endInterval(
                "applyFallbackQuoteScan",
                applyFallbackQuoteState,
                "sessionScans=\(sessionScans.count)"
            )
        }

        var updatedScanIDs = Set<UUID>()
        for index in sessionScans.indices {
            let scan = sessionScans[index]
            guard scanIDs.contains(scan.id),
                  scan.subject.slab == nil,
                  fallbackPriceKey(for: scan) == priceKey else { continue }

            var replacement = scan.updating(price: quote ?? scan.price, isPricePending: isPricePending)
            // An attributed live "no price" is newer than the on-device capture.
            if case .unavailable(_?)? = quote { replacement.onDevicePrice = nil }
            sessionScans[index] = replacement
            updatedScanIDs.insert(scan.id)
        }

        // A fallback answer is a projection correction, not a new scanner add.
        // Keep the existing receipt identity and timer, and never recreate a
        // scan that was undone while the request was in flight.
        if let currentReceipt = receipt,
           updatedScanIDs.contains(currentReceipt.scanID) {
            let confirmedMiss: Bool
            if case .unavailable(_?)? = quote { confirmedMiss = true } else { confirmedMiss = false }
            receipt = currentReceipt.updating(price: quote ?? currentReceipt.price, isPricePending: isPricePending,
                onDevicePrice: confirmedMiss ? nil : currentReceipt.onDevicePrice)
        }
    }

    private func invalidateResolutionForDuplicatePrompt() {
        // These accepted requests have not reached an ownership decision yet.
        for request in identificationQueue {
            fileUnresolved(request: request, reason: .interrupted)
        }
        scanGeneration += 1
        // Future camera confirmations must carry the new generation. Otherwise
        // every real scanner callback is rejected as stale after this prompt.
        updateScannerConfirmationContext()
        identificationTask?.cancel()
        identificationTask = nil
        resetIdentificationProgress()
        activeIdentificationRequestID = nil
        activeIdentificationRequest = nil
        isProcessingIdentification = false
        identificationQueue.removeAll()
    }

    private func appendTradeScan(_ scan: ResolvedScan) {
        guard isStorageGenerationCurrent, let coordinator = priceCheckCoordinator,
              let destination = scan.request.tradeDestination, destination.draftID == tradeDraft.id,
              !tradeDraft.entries.contains(where: { $0.id == scan.request.encounterID }) else {
            endOneCardScan(encounterID: scan.request.encounterID, outcome: "cancelled")
            return
        }
        let entry = TradeEntry(
            side: destination.side, result: coordinator.present(scan), refreshKey: coordinator.tradeRefreshKey(for: scan)
        )
        var draft = tradeDraft
        draft.entries.insert(entry, at: 0)
        draft.latestScanID = entry.id
        draft.alignQuotes(for: entry.refreshKey)
        tradeDraft = draft
        successCount += 1
        triggerSuccessHold()
        feedback.added()
        UIAccessibility.post(
            notification: .announcement, argument: "Added \(entry.result.card.name), \(entry.identityText), \(entry.side.title)"
        )
        endOneCardScan(encounterID: entry.id, outcome: "trade-added")
        drainTradeQuotes()
    }

    func retryTradeQuote(_ id: TradeEntry.ID) {
        guard let index = tradeDraft.entries.firstIndex(where: { $0.id == id }),
              !tradeDraft.entries[index].result.shouldAutoRefresh else { return }
        tradeRetryChecks[TradeRetryKey(draftID: tradeDraft.id, refreshKey: tradeDraft.entries[index].refreshKey)] = .init()
        tradeDraft.entries[index].result.shouldAutoRefresh = true
        drainTradeQuotes()
    }

    /// One request at a time. Repeated copies awaiting the same exact quote
    /// share its result, including copies scanned while the provider responds.
    private func drainTradeQuotes() {
        guard tradeQuoteTask == nil, let coordinator = priceCheckCoordinator,
              tradeDraft.entries.contains(where: { $0.result.shouldAutoRefresh }),
              isStorageGenerationCurrent else { return }
        let draftID = tradeDraft.id
        let storageIsCurrent = storageGenerationContinuation
        tradeQuoteTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.tradeDraft.id == draftID {
                    self.tradeQuoteTask = nil
                    // A storage switch ends this loop with copies still awaiting
                    // prices; `configure` could not restart it while it was live.
                    self.drainTradeQuotes()
                }
            }
            while !Task.isCancelled, storageIsCurrent?() ?? true,
                  let entry = self?.tradeDraft.entries.last(where: { $0.result.shouldAutoRefresh }),
                  self?.tradeDraft.id == draftID {
                let key = entry.refreshKey
                let recheck = self?.tradeRetryChecks.removeValue(
                    forKey: TradeRetryKey(draftID: draftID, refreshKey: key)
                )
                let canContinue: PriceCheckContinuationCheck = { [weak self] in
                    guard !Task.isCancelled, storageIsCurrent?() ?? true, let self,
                          self.tradeDraft.id == draftID else { return false }
                    return self.tradeDraft.entries.contains {
                        $0.refreshKey == key && $0.result.shouldAutoRefresh
                    }
                }
                let outcome = await TCGCSVPriceMirror.$explicitBuildRecheck.withValue(recheck) {
                    await coordinator.refresh(entry.result, shouldContinue: canContinue)
                }
                guard let self, canContinue() else { continue }
                var draft = self.tradeDraft
                for index in draft.entries.indices where draft.entries[index].refreshKey == key
                    && draft.entries[index].result.shouldAutoRefresh {
                    var result = draft.entries[index].result
                    result.shouldAutoRefresh = false
                    switch outcome {
                    case let .quote(quote):
                        result.completeRefresh(quote)
                    case let .lastKnown(quote, issue):
                        result.completeRefresh(quote, issue: issue)
                    case let .failed(issue):
                        result.recordFailedCheck()
                        result.quoteState = result.hasUsableAmount ? .lastKnown(issue) : Self.quoteState(for: issue)
                    case .cancelled:
                        result.quoteState = result.hasUsableAmount ? result.successfulQuoteState : .providerUnavailable
                    }
                    draft.entries[index].result = result
                }
                // A copy priced earlier takes this newer evidence too.
                draft.alignQuotes(for: key)
                self.tradeDraft = draft
            }
        }
    }

    /// The Price Check coordinator intentionally has no `CollectionStore`.
    private func presentPriceCheck(_ resolvedScan: ResolvedScan) {
        guard isStorageGenerationCurrent,
              let priceCheckCoordinator,
              isCurrent(resolvedScan.request) else {
            endOneCardScan(
                encounterID: resolvedScan.request.encounterID,
                outcome: "cancelled"
            )
            return
        }
        cancelPriceCheckRefresh()
        pendingChoice = nil
        pendingPrintRunChoice = nil
        pendingIdentityChoice = nil
        recognitionEligibility.isBlockedByPresentation = true
        scanner.pauseRecognition()
        scanner.turnOffScanLight()
        let key = priceCheckCoordinator.quoteKey(for: resolvedScan)
        let result = priceCheckCoordinator.present(resolvedScan, usesOwnedPrice: ownedPriceSlot(for: resolvedScan, key: key) != nil)
        presentedPriceCheckSubject = resolvedScan.request.subject
        priceCheckResult = result
        triggerSuccessHold()
        PerformanceSignpost.emitEvent("successUIPublication", "price-check \(resolvedScan.request.encounterID.uuidString)")
        endOneCardScan(encounterID: resolvedScan.request.encounterID, outcome: "price-check")
        loadOnDevicePrice(for: result, coordinator: priceCheckCoordinator)
        if result.shouldAutoRefresh {
            refreshPriceCheckQuote()
        }
    }

    /// Shows an eligible on-device price while the live check runs. Display
    /// only: it is attached beside the result's quote, never as it.
    private func loadOnDevicePrice(for result: PriceCheckResult, coordinator: PriceCheckCoordinator) {
        onDevicePriceTask?.cancel()
        onDevicePriceTask = nil
        guard !result.hasUsableAmount, result.resolvedScan.request.subject.slab == nil else { return }
        let resultID = result.id
        onDevicePriceTask = Task { @MainActor [weak self] in
            guard let price = await coordinator.onDevicePrice(for: result),
                  let self, !Task.isCancelled, self.isStorageGenerationCurrent,
                  var latest = self.priceCheckResult, latest.id == resultID,
                  latest.showOnDevicePrice(price) else { return }
            self.priceCheckResult = latest
        }
    }

    func refreshPriceCheckQuote(explicit: Bool = false) {
        guard isStorageGenerationCurrent,
              var result = priceCheckResult,
              !result.isRefreshing else { return }
        result.isRefreshing = true
        result.shouldAutoRefresh = false
        result.quoteState = .checking
        result.refreshFailed = false
        result.refreshFeedback = nil
        result.ownedPriceRetentionReason = nil
        priceCheckResult = result
        let resultID = result.id
        let refreshID = UUID()
        activeQuoteRefreshID = refreshID

        quoteRefreshTask?.cancel()
        quoteRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.activeQuoteRefreshID == refreshID {
                    self.quoteRefreshTask = nil
                }
            }
            guard let priceCheckCoordinator = self.priceCheckCoordinator else {
                guard self.activeQuoteRefreshID == refreshID,
                      var latest = self.priceCheckResult,
                      latest.id == resultID else { return }
                latest.recordFailedCheck()
                latest.quoteState = latest.hasUsableAmount
                    ? .lastKnown(.providerUnavailable)
                    : .providerUnavailable
                self.priceCheckResult = latest
                return
            }
            let shouldContinue = self.storageGenerationContinuation
            var primaryQuote: PriceLookup?
            var successfulCheckAt: Date?
            let recheck = explicit ? TCGCSVMirrorBuildMarker.Recheck() : nil
            let outcome = await TCGCSVPriceMirror.$explicitBuildRecheck.withValue(recheck) {
                await priceCheckCoordinator.refresh(
                    result,
                    shouldContinue: shouldContinue,
                    capturePrimaryQuote: { primaryQuote = $0 },
                    captureSuccessfulCheckAt: { successfulCheckAt = $0 }
                )
            }
            switch outcome {
            case let .quote(refreshed), let .lastKnown(refreshed, _):
                guard !Task.isCancelled,
                      self.isStorageGenerationCurrent,
                      self.activeQuoteRefreshID == refreshID,
                      self.priceCheckResult?.id == resultID else { return }
                let key = priceCheckCoordinator.quoteKey(for: result.resolvedScan)
                let reason: OwnedPriceRetentionReason?
                if let primaryQuote {
                    reason = await self.reconcilePriceCheckOwnership(primaryQuote, scan: result.resolvedScan,
                        key: key, resultID: resultID, refreshID: refreshID)
                } else { reason = nil }
                guard !Task.isCancelled, self.isStorageGenerationCurrent,
                      self.activeQuoteRefreshID == refreshID,
                      var latest = self.priceCheckResult, latest.id == resultID else { return }
                // A saved owned value is what Collection shows; an unpriced owner
                // keeps the checked quote, including an unsaved fallback.
                let saved = self.ownedPriceSlot(for: latest.resolvedScan, key: key) == nil
                    ? nil : priceCheckCoordinator.savedOwnedQuote(for: key).usablePrice
                let displayed = saved.map(PriceLookup.price) ?? refreshed
                // A primary request can succeed while its optional fallback fails.
                let issue: PriceCheckRefreshIssue?
                if case let .lastKnown(_, failure) = outcome { issue = failure } else { issue = nil }
                latest.completeRefresh(displayed, issue: issue, at: successfulCheckAt ?? .now)
                latest.ownedPriceRetentionReason = reason
                self.priceCheckResult = latest
            case let .failed(issue):
                guard !Task.isCancelled,
                      self.isStorageGenerationCurrent,
                      self.activeQuoteRefreshID == refreshID,
                      var latest = self.priceCheckResult,
                      latest.id == resultID else { return }
                // Raw checks retain attempts separately from successful checks.
                // This timestamp is not evidence of price absence.
                var attemptedAt = Date.now
                if latest.resolvedScan.request.subject.slab == nil || issue == .noExactPrice {
                    attemptedAt = priceCheckCoordinator.recordRefreshFailure(
                        for: latest,
                        shouldContinue: shouldContinue
                    ) ?? attemptedAt
                }
                latest.recordFailedCheck(at: attemptedAt)
                if issue == .noExactPrice { latest.recordConfirmedMiss(at: attemptedAt) }
                latest.refreshFailed = issue != .mappingUnavailable
                latest.quoteState = latest.hasUsableAmount
                    ? .lastKnown(issue)
                    : Self.quoteState(for: issue)
                self.priceCheckResult = latest
            case .cancelled:
                guard !Task.isCancelled,
                      self.isStorageGenerationCurrent,
                      self.activeQuoteRefreshID == refreshID,
                      var latest = self.priceCheckResult,
                      latest.id == resultID else { return }
                latest.isRefreshing = false
                latest.refreshFailed = false
                latest.quoteState = latest.successfulQuoteState
                self.priceCheckResult = latest
            }
        }
    }

    private func ownedPriceSlot(for scan: ResolvedScan, key: CatalogQuoteKey) -> CatalogFinishOwnership? {
        guard scan.request.subject.slab == nil, let variant = scan.resolved.variant,
              let projection = collectionProjection?.snapshot else { return nil }
        let slot = CatalogFinishOwnership(
            rows: projection.ownership.priceRows(game: scan.card.game, providerID: scan.card.providerID,
                pokemonPrintRun: scan.pokemonPrintRun),
            variant: variant, treatments: key.treatmentIDs,
            qualifiers: scan.card.magicTreatmentQualifiers(for: variant), name: scan.card.name, projection: projection)
        guard !slot.hasConflict, !slot.price.entriesDisagree, !slot.targets.isEmpty,
              slot.price.entries.allSatisfy({ $0.selectedPriceKey == key.rawValue }) else { return nil }
        return slot
    }

    private func reconcilePriceCheckOwnership(_ quote: PriceLookup, scan: ResolvedScan, key: CatalogQuoteKey,
                                             resultID: UUID, refreshID: UUID) async -> OwnedPriceRetentionReason? {
        func canWrite() -> Bool {
            !Task.isCancelled && isStorageGenerationCurrent && activeQuoteRefreshID == refreshID
                && priceCheckResult?.id == resultID && pendingWriteCounts.isEmpty
                && writeCoordinator?.activeExclusiveOperation == nil
        }
        guard canWrite(), let slot = ownedPriceSlot(for: scan, key: key),
              let collectionWriter, let collectionProjection, let modelContainer else { return nil }
        let writer = await collectionWriter.value
        let shouldContinue = writerContinuation
        var reason: OwnedPriceRetentionReason?
        var attemptedWrite = false
        for target in slot.targets {
            guard canWrite(), let rowCount = collectionProjection.snapshot?.physicalRowCountsByKey[target.collectionKey]
            else { break }
            attemptedWrite = true
            do {
                let result = try await CollectionExclusiveWrites.retryingIfRequired {
                    guard canWrite() else { throw CancellationError() }
                    return try await writer.reconcileOwnedPrice(quote, collectionKey: target.collectionKey,
                        expectedSelectedKey: key.rawValue, expectedRowCount: rowCount, shouldContinue: shouldContinue)
                }
                reason = reason ?? result.retainedReason
            } catch {
                // A changed owner or an intervening exclusive write can invalidate the projected target.
            }
        }
        if attemptedWrite, isStorageGenerationCurrent, !Task.isCancelled {
            await collectionProjection.rebuild(container: modelContainer)
        }
        return reason
    }

    private func cancelPriceCheckRefresh() {
        onDevicePriceTask?.cancel()
        onDevicePriceTask = nil
        quoteRefreshTask?.cancel()
        quoteRefreshTask = nil
        activeQuoteRefreshID = nil
        guard var result = priceCheckResult, result.isRefreshing else { return }
        result.isRefreshing = false
        result.refreshFailed = false
        result.quoteState = result.successfulQuoteState
        priceCheckResult = result
    }

    nonisolated static func quoteState(for issue: PriceCheckRefreshIssue) -> PriceCheckQuoteState {
        switch issue {
        case .mappingUnavailable: return .mappingUnavailable
        case .noExactPrice: return .noExactPrice
        case .notMatched: return .notMatched
        case .unsupportedFinish: return .unsupportedFinish
        case .unsupportedTreatment: return .unsupportedTreatment
        case .unsupportedGame: return .unsupportedGame
        case .gradedGradeNotPriced: return .gradedGradeNotPriced
        case .gradedProductNotMatched: return .gradedProductNotMatched
        case .gradedCardNotTracked: return .gradedCardNotTracked
        case .gradedCardHasNoPrices: return .gradedCardHasNoPrices
        case .gradedGradeNotTracked: return .gradedGradeNotTracked
        case .gradedFinishUnresolved: return .gradedFinishUnresolved
        case .gradedSearchIncomplete: return .gradedSearchIncomplete
        case .gradedIdentityUnresolved: return .gradedIdentityUnresolved
        case .providerUnavailable: return .providerUnavailable
        case .fallbackDisabled: return .fallbackDisabled
        case .fallbackUnconfigured: return .fallbackUnconfigured
        case let .rateLimited(retryAt): return .rateLimited(retryAt: retryAt)
        case let .budgetLimited(resetAt): return .budgetLimited(resetAt: resetAt)
        }
    }

    /// Settings and review sheets may be opened while a finish question is
    /// pending. Dismissing either sheet must not restart OCR behind that question.
    private func resumeRecognitionIfPossible() {
        guard recognitionEligibility.allowsRecognition,
              priceCheckResult == nil,
              writeCoordinator?.activeExclusiveOperation == nil else { return }
        // Recovery can bypass Settings' dismissal callback, which normally
        // restores this interval. Every resume must restore it before OCR runs.
        beginScannerBulkWriteIfNeeded()
        guard pendingChoice == nil,
              pendingPrintRunChoice == nil,
              pendingIdentityChoice == nil,
              pendingDuplicateConfirmation == nil else { return }
        scanner.resumeRecognition()
    }

    func setScannerSheetRequested(_ requested: Bool) {
        isScannerSheetRequested = requested
    }

    /// The scanner reports frames arriving while OCR stays paused. Every gate
    /// below is normally cleared by its own event (a sheet's dismissal, the
    /// camera's interruption-ended notice, a scene-phase change); if that event
    /// is lost, the camera keeps running but nothing is ever read again. Live
    /// frames in an active app prove the scene and camera gates are stale, and
    /// a presentation block with no requested sheet is stale too. A pause that
    /// a visible decision or an in-flight Price Check explains is left alone.
    private func recoverRecognitionIfStalled() {
        guard isScannerSessionActive,
              recognitionEligibility.isScannerVisible,
              isApplicationActive(),
              writeCoordinator?.activeExclusiveOperation == nil,
              priceCheckResult == nil,
              pendingChoice == nil,
              pendingPrintRunChoice == nil,
              pendingIdentityChoice == nil,
              pendingDuplicateConfirmation == nil,
              !(purpose == .priceCheck && (isProcessingIdentification || !identificationQueue.isEmpty)),
              !(recognitionEligibility.isBlockedByPresentation && isScannerSheetRequested) else { return }

        var staleGates: [String] = []
        if !recognitionEligibility.isSceneActive {
            recognitionEligibility.isSceneActive = true
            staleGates.append("sceneInactive")
        }
        if recognitionEligibility.isCameraInterrupted {
            recognitionEligibility.isCameraInterrupted = false
            staleGates.append("cameraInterrupted")
        }
        if recognitionEligibility.isBlockedByPresentation {
            recognitionEligibility.isBlockedByPresentation = false
            staleGates.append("presentation")
        }
        if staleGates.isEmpty {
            staleGates.append("scannerPause")
        } else {
            updateScannerConfirmationContext()
        }
        let gates = staleGates.joined(separator: ",")
        Self.logger.error("Scanner recognition recovered from a stalled pause: gates=\(gates, privacy: .public)")
        diagnostic("recognitionStallRecovered:\(gates)")
        resumeRecognitionIfPossible()
    }

    private func isCurrent(_ request: ScanRequest) -> Bool {
        request.generation == scanGeneration
            && (request.purpose != .tradeAnalyzer || request.tradeDestination?.draftID == tradeDraft.id)
    }

    nonisolated static func failureAcknowledgementMessage(
        for failure: CatalogFailure,
        unresolvedReason: UnresolvedReason,
        displayIdentifier: String,
        purpose: ScanPurpose = .collection,
        willRetry: Bool = true
    ) -> String {
        switch failure {
        case .transient:
            if willRetry {
                return "Couldn't reach the catalog — retrying. Keep the card in view."
            }
            return purpose == .collection
                ? "Couldn't reach the catalog. Saved to Needs attention; automatic retries stopped."
                : "Couldn't reach the catalog. Move the card out of view, then scan again."
        case .providerUnavailable:
            return purpose == .collection
                ? "Not added — card lookup is unavailable right now. Try again later."
                : "Card lookup is temporarily unavailable. \(purpose.title) couldn't continue."
        case .notInCatalog:
            switch unresolvedReason {
            case .noCatalogEntry:
                return "Read \(displayIdentifier), but the catalog could not resolve an exact printing. Nothing was added."
            case .interrupted, .noConfirmedMatch, .lookupFailed, .providerUnavailable:
                return purpose == .collection
                    ? "Couldn't confirm which card this is. Saved to Needs attention."
                    : "Couldn't confirm which card this is. \(purpose.title) couldn't continue."
            case .saveFailed:
                return "Recognized, but saving failed. Saved to Needs attention to retry."
            }
        }
    }

    /// A fresh camera read can change catalog matches and OCR disagreements,
    /// but it cannot repair request construction or an unsupported layout.
    nonisolated static func canRetryIdentityScan(failure: CatalogFailure, error: Error) -> Bool {
        guard failure == .notInCatalog else { return false }
        switch error {
        case TCGdexError.invalidURL,
             ScryfallError.invalidURL,
             ScryfallError.unsupportedPrinting:
            return false
        default:
            return true
        }
    }

    private func handleLookupFailure(
        _ request: ScanRequest,
        _ error: Error,
        candidates: [PokemonCatalogCardIdentity] = [],
        printingCandidates: [PhysicalPrintingCandidate] = []
    ) {
        let subject = request.subject
        let failure = CardCatalog.classify(error)
        let unresolvedReason = UnresolvedReason.reason(for: request.identifier, error: error)
        // Catalog work can finish after the camera has confirmed the next
        // card. Preserve the failed read for recovery without putting its
        // warning over that newer card's recognition or saving state.
        let shouldPresentFailure = request.purpose != .collection
            || scanAcknowledgement == nil
            || scanAcknowledgement?.encounterID == request.encounterID
        let retryCount = transientRetryCounts[subject.suppressionKey, default: 0]
        let willRetry: Bool
        if case .transient = failure {
            willRetry = retryCount < 2
        } else {
            willRetry = false
        }
        let message = printingCandidates.first?.acquisitionUnavailableReason ?? Self.failureAcknowledgementMessage(
            for: failure,
            unresolvedReason: unresolvedReason,
            displayIdentifier: subject.displayIdentifier,
            purpose: request.purpose,
            willRetry: willRetry
        )
        if request.purpose == .collection {
            fileUnresolved(
                request: request,
                reason: unresolvedReason,
                candidates: candidates,
                printingCandidates: printingCandidates
            )
            failAcknowledgement(
                for: request.encounterID,
                message: message,
                canRetryScan: printingCandidates.isEmpty && Self.canRetryIdentityScan(failure: failure, error: error)
            )
        } else {
            endOneCardScan(encounterID: request.encounterID,
                           outcome: request.purpose == .priceCheck ? "price-check-failure" : "trade-failure")
        }
        if shouldPresentFailure { feedback.problem() }

        switch failure {
        case .transient:
            if willRetry {
                transientRetryCounts[subject.suppressionKey] = retryCount + 1
                scanner.allowRetry(of: subject.suppressionKey)
            }

        case .providerUnavailable:
            break

        case .notInCatalog:
            if unresolvedReason == .noCatalogEntry {
                catalogMissSuppressionKey = subject.suppressionKey
            }
        }
        if shouldPresentFailure {
            show(ScanNote(text: message, tone: .problem, scanKey: subject.suppressionKey))
        }

        // Price Check paused at confirmation to enforce its one-card contract;
        // a failed lookup has no result to present, so rearm it for a fresh card.
        if request.purpose == .priceCheck {
            resumeRecognitionIfPossible()
        }
    }

    private static func revalidatesBundledAcquisition(_ game: CardGame) -> Bool {
        game == .lorcana || game == .yuGiOh || game == .onePiece
    }

    private func fileUnresolved(
        request: ScanRequest,
        reason: UnresolvedReason,
        candidates: [PokemonCatalogCardIdentity] = [],
        printingCandidates: [PhysicalPrintingCandidate] = [],
        pendingCommit: CollectionCommitCandidate? = nil,
        isAdditionalCopy: Bool = false,
        resolvedProviderID: String? = nil,
        sessionID: UUID? = nil,
        acquisitionID: UUID? = nil
    ) {
        guard request.purpose == .collection else { return }
        let originSessionID = sessionID ?? scannerSessionID
        let belongsToCurrentSession = originSessionID == scannerSessionID
        let previousRowCount = unresolvedScans.count
        defer {
            if belongsToCurrentSession {
                countMetric(.needsAttentionFiled, by: max(0, unresolvedScans.count - previousRowCount))
            }
        }
        if case .opaque = request.identifier.legacyIdentity {
            let rowID = request.unresolvedScanID ?? request.encounterID
            let previous = unresolvedScans.first { $0.id == rowID }
            let subject = ScanSubject(identifier: request.identifier, slab: request.subject.slab,
                inferredNameReadings: request.subject.inferredNameReadings,
                printedEdition: .merged([previous?.subject.printedEdition ?? .absent, request.subject.printedEdition]))
            let row = UnresolvedScan(
                id: rowID, subject: subject, reason: reason,
                createdAt: previous?.createdAt ?? .now,
                printingCandidates: printingCandidates.isEmpty ? previous?.printingCandidates ?? [] : printingCandidates,
                pendingCommit: pendingCommit ?? previous?.pendingCommit,
                isAdditionalCopy: isAdditionalCopy || previous?.isAdditionalCopy == true,
                mergeSessionID: previous?.mergeSessionID ?? originSessionID,
                resolvedProviderID: resolvedProviderID ?? previous?.resolvedProviderID
            )
            if let index = unresolvedScans.firstIndex(where: { $0.id == rowID }) {
                unresolvedScans[index] = row
            } else {
                unresolvedScans.append(row)
            }
            if belongsToCurrentSession { sessionUnresolvedIDs.insert(rowID) }
            return
        }
        let mergeKey = UnresolvedScan.mergeKey(
            for: request.subject,
            sessionID: originSessionID
        )
        let requiresCopyConfirmation = isAdditionalCopy || request.unresolvedScanID.map { id in
            unresolvedScans.contains { $0.id == id && $0.isAdditionalCopy }
        } == true
        unresolvedScans = UnresolvedScan.merging(
            unresolvedScans,
            with: request.subject,
            reason: reason,
            candidates: candidates,
            requestEvidence: UnresolvedScanRequestEvidence(
                catalogIdentifier: request.identifier.displayIdentifier,
                titleReadings: UnresolvedScan.readings(in: request.subject)
            ),
            pendingCommit: pendingCommit,
            isAdditionalCopy: requiresCopyConfirmation,
            sessionID: originSessionID,
            resolvedProviderID: resolvedProviderID,
            matchingID: request.unresolvedScanID,
            acquisitionID: acquisitionID
        )
        let row = (request.unresolvedScanID ?? acquisitionID ?? pendingCommit?.encounterID).flatMap { id in
            unresolvedScans.first(where: { $0.id == id })
        } ?? unresolvedScans.first(where: { $0.mergeKey == mergeKey })
        if belongsToCurrentSession, let row {
            sessionUnresolvedIDs.insert(row.id)
        }
    }

    private func pokemonIdentity(for card: IdentifiedCard) -> PokemonCatalogCardIdentity? {
        guard case let .pokemon(pokemonCard, _) = card.legacyIdentity else { return nil }
        return PokemonCatalogCardIdentity(
            providerID: pokemonCard.id,
            setID: pokemonCard.set.id,
            setName: pokemonCard.set.name,
            localID: pokemonCard.localId,
            name: pokemonCard.name,
            thumbnailURL: card.thumbnailImageURL
        )
    }

    private func scanRequest(for candidate: CollectionCommitCandidate) -> ScanRequest {
        ScanRequest(
            id: candidate.requestID,
            subject: candidate.subject,
            purpose: .collection,
            generation: scanGeneration,
            encounterID: candidate.encounterID,
            heldRepeatAuthorizationID: candidate.heldRepeatAuthorizationID,
            unresolvedScanID: candidate.unresolvedScanID,
            catalogSelectionIdentifier: candidate.acquisitionIdentifier == candidate.identifier ? nil : candidate.acquisitionIdentifier
        )
    }

    // MARK: - Transient UI

    private func clearAcknowledgement(for encounterID: UUID) {
        guard scanAcknowledgement?.encounterID == encounterID else { return }
        scanAcknowledgement = nil
    }

    private func clearRecognizedAcknowledgement(for encounterID: UUID) {
        guard scanAcknowledgement?.encounterID == encounterID,
              scanAcknowledgement?.phase == .recognized else { return }
        scanAcknowledgement = nil
    }

    private func endOneCardScan(encounterID: UUID, outcome: String) {
        guard let state = oneCardScanIntervals.removeValue(forKey: encounterID) else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        let metricOutcome = ScanSessionMetricsLog.Outcome(rawValue: outcome) ?? .other
        enqueueMetrics { log, sessionID in
            await log.endEncounter(sessionID: sessionID, encounterID: encounterID,
                                   outcome: metricOutcome, uptime: uptime)
        }
        // `sessionScans.count` here is this card's position in the current
        // session. Plotting this interval's duration against that count across
        // one long session is the decisive test for whether per-card scan cost
        // grows with how long the session has run.
        PerformanceSignpost.endInterval(
            "oneCardScan",
            state,
            "encounter=\(encounterID.uuidString) outcome=\(outcome) sessionScans=\(sessionScans.count)"
        )
    }

    @discardableResult
    private func failAcknowledgement(
        for encounterID: UUID,
        message: String,
        canRetryScan: Bool = false
    ) -> Bool {
        cancelSuccessHold()
        endOneCardScan(encounterID: encounterID, outcome: "failure")
        guard let acknowledgement = scanAcknowledgement,
              acknowledgement.encounterID == encounterID else { return false }
        scanAcknowledgement = ScanAcknowledgement(
            encounterID: encounterID,
            subject: acknowledgement.subject,
            phase: .failed,
            message: message,
            canRetryScan: canRetryScan
        )
        diagnostic("recognitionAcknowledgementFailed")
        return true
    }

    private func triggerSuccessHold() {
        successHoldTask?.cancel()
        isShowingSuccessHold = true
        let duration = Self.successHoldDuration
        successHoldTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.isShowingSuccessHold = false
            self?.successHoldTask = nil
        }
    }

    private func cancelSuccessHold() {
        successHoldTask?.cancel()
        successHoldTask = nil
        if isShowingSuccessHold {
            isShowingSuccessHold = false
        }
    }

    private func showReceipt(_ newReceipt: ScanReceipt) {
        receiptTask?.cancel()
        receipt = newReceipt
        scheduleReceiptDismissal(for: newReceipt)
    }

    private func scheduleReceiptDismissal(for scheduledReceipt: ScanReceipt) {
        receiptTask?.cancel()
        let lifetime = scheduledReceipt.isGradedPricePending
            ? Self.gradedPriceReceiptLifetime
            : Self.receiptLifetime
        receiptTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            if self?.receipt?.id == scheduledReceipt.id {
                self?.receipt = nil
            }
        }
    }

    private func dismissReceipt() {
        receiptTask?.cancel()
        receipt = nil
    }

    private func show(_ newNote: ScanNote) {
        if newNote.tone == .problem {
            cancelSuccessHold()
        }
        noteTask?.cancel()
        note = newNote

        noteTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.noteLifetime)
            guard !Task.isCancelled else { return }
            if self?.note?.id == newNote.id {
                self?.note = nil
            }
        }
    }

    private func clearLookupNote(for key: ScanSuppressionKey? = nil) {
        guard let noteKey = note?.scanKey, key == nil || noteKey == key else { return }
        noteTask?.cancel()
        note = nil
    }

#if DEBUG
    private var usesInMemoryScreenshotFixtures = false

    func seedTradeScreenshot(populated: Bool, partiallyPriced: Bool) {
        usesInMemoryScreenshotFixtures = true
        setPurpose(.tradeAnalyzer)
        guard populated else { return }
        let definition = PokemonSetDefinition(
            printedCode: "MEW", tcgdexSetID: "sv03.5", officialCount: 165, releaseIndex: 0
        )
        let set = TCGdexSetBrief(
            id: "sv03.5", name: "151", cardCount: TCGdexCardCount(total: 207, official: 165)
        )
        func entry(
            _ name: String, number: String, finish: PhysicalVariant, amount: Double, side: TradeSide, quantity: Int
        ) -> TradeEntry {
            let card = IdentifiedCard.pokemon(TCGdexCard(
                id: "sv03.5-\(number)", localId: number, name: name, image: nil,
                rarity: nil, set: set, variants: nil, pricing: nil, variantsDetailed: nil
            ), setCode: "MEW")
            let scan = ResolvedScan(
                request: ScanRequest(
                    subject: ScanSubject(identifier: .pokemon(
                        setCode: "MEW", cardNumber: number, printedTotal: 165, setDefinition: definition
                    )),
                    purpose: .tradeAnalyzer, generation: scanGeneration,
                    tradeDestination: .init(draftID: tradeDraft.id, side: side)
                ),
                card: card, resolved: ResolvedVariant(variant: finish, resolution: .userConfirmed),
                pokemonPrintRun: nil, options: [finish]
            )
            let price = NormalizedPrice(
                unitMarketPriceUSD: amount, currencyCode: "USD", source: .tcgplayer,
                sourceVariantID: finish.id, sourceUpdatedAt: .now, fetchedAt: .now
            )
            return TradeEntry(
                side: side, quantity: quantity,
                result: PriceCheckResult(
                    resolvedScan: scan, quote: .price(price), checkedAt: .now, quoteState: .current, shouldAutoRefresh: false
                ),
                refreshKey: .init(
                    quote: .init(game: .pokemon, printingID: card.providerID, variantID: finish.id, treatmentIDs: []),
                    slab: nil
                )
            )
        }
        var give = entry("Pikachu", number: "025", finish: .reverse, amount: 9.08, side: .give, quantity: 20)
        if partiallyPriced { give.result.quoteState = .lastKnown(.providerUnavailable) }
        tradeDraft.entries = [
            give,
            entry("Charizard ex", number: "199", finish: .holo, amount: 176, side: .receive, quantity: 1)
        ]
        if partiallyPriced {
            var checking = entry("Mew ex", number: "151", finish: .holo, amount: 0, side: .receive, quantity: 1)
            checking.result.quote = .unavailable(nil)
            checking.result.quoteState = .checking
            checking.result.shouldAutoRefresh = true
            var unavailable = entry("Snorlax", number: "143", finish: .holo, amount: 0, side: .give, quantity: 1)
            unavailable.result.quote = .unavailable(nil)
            unavailable.result.quoteState = .providerUnavailable
            tradeDraft.entries.append(contentsOf: [checking, unavailable])
        }
        tradeDraft.latestScanID = give.id
        tradeDraft.scanSide = .give
        if ProcessInfo.processInfo.arguments.contains("vendor-80") { tradeDraft.vendorRate = 80 }
    }

    func seedLongScannerToolbarForScreenshot() {
        for entry in gameRegistry.variantLockMenu {
            finishLocks[entry.game] = entry.options.max { $0.label.count < $1.label.count }
        }
        isSlowIdentifying = true
    }

    /// Seeds the deterministic `WholeCardScanner` route with a receipt so the
    /// bottom card can be captured without a camera. The values are the layout's
    /// hard case on purpose: a long name, a full identifier line, and a priced
    /// printing all competing for one row.
    func seedReceiptFixtureForScreenshot() {
        usesInMemoryScreenshotFixtures = true
        defer { seedLongSessionFixtureForScreenshot() }
        let isTrustReceipt = ProcessInfo.processInfo.arguments.contains("TrustScanReceipt")
        let isPricePending = ProcessInfo.processInfo.arguments.contains("price-pending")
        let resolution = isTrustReceipt ? PortfolioDebugFixtures.debugResolution() : nil
        let variantLabel: String
        switch resolution {
        case .catalogSilent?:
            variantLabel = "Unknown finish"
        case .finishLock?:
            variantLabel = "Reverse Holo"
        case .userConfirmed?, .linkedFromReport?:
            variantLabel = "Holofoil"
        case .uniqueInCatalog?, .deterministicSetRule?, .printedLabel?:
            variantLabel = "Holofoil"
        case .imported?:
            variantLabel = "Normal"
        case nil:
            variantLabel = "Foil Etched"
        }
        receipt = ScanReceipt(
            scanID: UUID(),
            name: "Ragavan, Nimble Pilferer",
            identifier: "MH2 · 138",
            variantLabel: variantLabel,
            treatmentDiagnostics: [],
            thumbnailURL: nil,
            price: isPricePending ? .unavailable(nil) : .price(
                NormalizedPrice(
                    unitMarketPriceUSD: 62.47,
                    currencyCode: "USD",
                    source: .tcgplayer,
                    sourceVariantID: "foil-etched",
                    sourceUpdatedAt: .now,
                    fetchedAt: .now
                )
            ),
            isPricePending: isPricePending,
            resolution: resolution
        )
    }

    /// Reproduce a sustained session without collection writes or the camera.
    private func seedLongSessionFixtureForScreenshot() {
        let showsSaving = ProcessInfo.processInfo.arguments.contains("recovery-saving")
        let showsAttention = showsSaving || ProcessInfo.processInfo.arguments.contains("attention-session")
        guard showsAttention || ProcessInfo.processInfo.arguments.contains("long-session") else { return }
        let pricedReceipt = receipt
        let card = IdentifiedCard.pokemon(
            TCGdexCard(
                id: "debug-set-035", localId: "035", name: "Duskull",
                image: nil, rarity: "Common",
                set: TCGdexSetBrief(
                    id: "debug-set", name: "Scanner Layout QA",
                    cardCount: TCGdexCardCount(total: 131, official: 131)
                ),
                variants: nil, pricing: nil, variantsDetailed: nil
            ),
            setCode: "PRE"
        )
        let subject = ScanSubject(identifier: .pokemon(
            setCode: "PRE", cardNumber: "035", printedTotal: 131,
            setDefinition: PokemonSetDefinition(
                printedCode: "PRE", tcgdexSetID: "debug-set",
                officialCount: 131, releaseIndex: 0
            )
        ))
        sessionScans = (0..<38).map { index in
            RecentScan(
                subject: subject, card: card,
                resolved: ResolvedVariant(variant: .normal, resolution: .finishLock),
                options: [.normal],
                mutation: CollectionMutation(
                    collectionKey: "scanner-layout-\(index)", activityID: nil, didInsert: true
                )
            )
        }
        receipt = ScanReceipt(
            scanID: sessionScans[0].id,
            name: showsAttention ? "Ragavan, Nimble Pilferer" : "Duskull",
            identifier: "PRE 035/131",
            variantLabel: "Normal", treatmentDiagnostics: [], thumbnailURL: nil,
            price: showsAttention ? (pricedReceipt?.price ?? .unavailable(nil)) : .unavailable(nil),
            resolution: .finishLock
        )
        if showsAttention {
            unresolvedScans = (0..<5).map { _ in
                UnresolvedScan(subject: subject, reason: .noConfirmedMatch)
            }
            if showsSaving, let row = unresolvedScans.first {
                authorizedWriteRowIDs[UUID()] = row.id
            }
        }
    }

    /// Replays the reported path for the deterministic UI harness: a card was
    /// recognized, a finish choice appeared, and the person cancelled it. The
    /// screenshot settles after `dismissChoice()` so the harness proves that a
    /// cancelled scan does not leave the collection-saving acknowledgement up.
    func seedVariantChoiceCancellationFixtureForScreenshot() {
        let encounterID = UUID()
        let identifier = ScanIdentifier.pokemon(
            setCode: "TST",
            cardNumber: "078",
            printedTotal: 109,
            setDefinition: PokemonSetDefinition(
                printedCode: "TST",
                tcgdexSetID: "debug-set",
                officialCount: 109,
                releaseIndex: 0
            )
        )
        let subject = ScanSubject(identifier: identifier)
        let card = IdentifiedCard.pokemon(
            TCGdexCard(
                id: "debug-set-078",
                localId: "078",
                name: "Debug Variant Card",
                image: nil,
                rarity: "Rare",
                set: TCGdexSetBrief(
                    id: "debug-set",
                    name: "Debug Set",
                    cardCount: TCGdexCardCount(total: 109, official: 109)
                ),
                variants: TCGdexVariants(
                    firstEdition: false,
                    holo: true,
                    normal: true,
                    reverse: false,
                    wPromo: nil
                ),
                pricing: nil,
                variantsDetailed: nil
            ),
            setCode: "TST"
        )
        let request = ScanRequest(
            subject: subject,
            purpose: .collection,
            generation: scanGeneration,
            encounterID: encounterID
        )
        pendingChoice = PendingVariantChoice(
            request: request,
            card: card,
            options: [.normal, .holo],
            pokemonPrintRun: nil,
            catalogRetrievedAt: .now,
            lockDidNotApply: nil
        )
        scanAcknowledgement = ScanAcknowledgement(
            encounterID: encounterID,
            subject: subject,
            phase: .recognized,
            message: "Saving to your collection…"
        )
        scanner.pauseRecognition()

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.dismissChoice()
        }
    }

#endif

    private func diagnostic(_ event: String) {
#if DEBUG
        diagnosticEvents.append(event)
        if diagnosticEvents.count > 64 {
            diagnosticEvents.removeFirst(diagnosticEvents.count - 64)
        }
#endif
    }

    // MARK: - Magic set directory

    /// Replaces the compiled-in snapshot with the live directory.
    ///
    /// Recognition is never paused for this. The snapshot already works, so the
    /// refresh only ever adds the sets released since it was generated, and a
    /// failure costs those sets rather than the feature — which is why it is
    /// silent. It retries on the next session if it did not succeed.
    private func refreshMagicDirectory() {
        guard !hasRefreshedMagicDirectory, magicDirectoryTask == nil else { return }

        magicDirectoryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.magicDirectoryTask = nil }

            if let coordinator = self.magicCatalogCoordinator {
                _ = await coordinator.refresh()
                self.hasRefreshedMagicDirectory = true
                return
            }

            guard let definitions = try? await self.scryfall.fetchSupportedSets(),
                  !definitions.isEmpty else { return }

            self.magicSetDefinitions = definitions
            self.hasRefreshedMagicDirectory = true
            self.installMagicDefinitions(definitions)
        }
    }
}
