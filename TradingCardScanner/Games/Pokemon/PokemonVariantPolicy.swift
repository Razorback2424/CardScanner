import Foundation

struct PokemonVariantPolicy: GameVariantPolicy {
    /// Scanner-only intent. Physical variant IDs remain unchanged, and
    /// stamped derivatives are not implicitly members of this family.
    static let ballPatternLock: VariantLock = .family(.init(
        id: "pokemon-ball-pattern", label: "Ball Pattern", game: .pokemon,
        memberIDs: Set([PhysicalVariant.pokeBall, .masterBall, .duskBall,
                        .friendBall, .quickBall, .loveBall].map(\.id))
    ))

    static func allowsAcquisition(of card: IdentifiedCard, finish: PhysicalVariant?, printRun: PokemonPrintRun?) -> Bool {
        guard card.game == .pokemon else { return true }
        if let printRun, !PokemonMasterSetDefinition.printRuns(for: card).contains(printRun) { return false }
        guard let finish else { return true }
        let evidence = printRun == nil ? card.variantEvidence : card.variantEvidence.excludingFirstEditionPseudoFinish()
        return VariantResolver.options(for: evidence).contains(finish)
    }

    func correctionOptions(for evidence: VariantEvidence) -> [PhysicalVariant] {
        VariantResolver.options(for: evidence.excludingFirstEditionPseudoFinish())
    }

    var selectableVariants: [PhysicalVariant] {
        [.normal, .holo, .reverse, .pokeBall, .masterBall, .duskBall,
         .friendBall, .quickBall, .loveBall, .jumbo, .firstEdition]
    }
}
