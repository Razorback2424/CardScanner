import Foundation

extension ResolvedCatalogCard {
    static func magic(_ card: ScryfallCard) -> Self { .init(legacy: .magic(card)) }
}

struct MagicGameRuntime: Sendable {
    let coordinator: MagicCatalogCoordinator
    static let descriptor = CardGameDescriptor(
        game: .magic, displayName: "Magic", sortOrder: 1,
        capabilities: [.scan, .browse, .pricing, .sealed, .collectionWrite, .gradedPricing]
    )

    init(coordinator: MagicCatalogCoordinator = MagicCatalogV2Bootstrap.configuredCoordinator()) {
        self.coordinator = coordinator
    }

    var runtime: CardGameRuntime {
        .init(descriptor: Self.descriptor, variantPolicy: MagicVariantPolicy(),
              pricing: MagicPriceAdapter(catalogCoordinator: coordinator),
              catalog: MagicCatalogAdapter(coordinator: coordinator, resolvedCache: .shared),
              legacyCatalogBindings: .init(magic: coordinator))
    }
}
