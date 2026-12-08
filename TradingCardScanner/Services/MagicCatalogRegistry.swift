import Foundation
import MagicCatalogCore

/// The three runtime projections of one verified Magic release.
///
/// `scannerDefinitions`, `browseSets`, and `childSetsByParentCode` are built
/// together and are never independently refreshed. This is the app-side form
/// of the Magic authority invariant: one signed descriptor set feeds all three
/// consumers, while Scryfall remains a live card-level source.
struct MagicCatalogRegistry: Sendable {
    let revision: Int
    let descriptors: [MagicCatalogSetDescriptor]
    let scannerDefinitions: [MagicSetDefinition]
    let browseSets: [CatalogSet]
    let childSetsByParentCode: [String: [MagicCatalogSetDescriptor]]
    /// Separate local classification; schema-1 scanEnabled remains modern-only authority.
    let recognitionProfiles: MagicRecognitionProfileSnapshot

    private let byCode: [String: MagicCatalogSetDescriptor]

    init(release: MagicCatalogRelease) {
        self.revision = release.revision
        self.descriptors = release.sets
        do {
            self.recognitionProfiles = try MagicRecognitionProfileSnapshot(
                descriptors: release.sets, catalogRevision: release.revision
            )
        } catch {
            preconditionFailure("Verified Magic descriptors must form a valid local profile snapshot: \(error)")
        }

        var codeMap: [String: MagicCatalogSetDescriptor] = [:]
        var scanner: [MagicSetDefinition] = []
        var children: [String: [MagicCatalogSetDescriptor]] = [:]
        for descriptor in release.sets {
            let code = MagicCatalogCore.MagicCatalogReleaseValidator.normalizedCode(descriptor.code)
            codeMap[code] = descriptor
            if descriptor.scanEnabled {
                scanner.append(
                    MagicSetDefinition(code: descriptor.code.uppercased(), printedSize: descriptor.printedSize)
                )
            }
            if let routingKind = descriptor.routingKind,
               let parent = descriptor.parentSetCode {
                _ = routingKind
                children[MagicCatalogCore.MagicCatalogReleaseValidator.normalizedCode(parent), default: []]
                    .append(descriptor)
            }
        }

        self.byCode = codeMap
        self.scannerDefinitions = scanner.sorted { $0.code < $1.code }
        let visible = release.sets
            .filter(\.browseEnabled)
            .sorted { lhs, rhs in
                if lhs.releaseDate != rhs.releaseDate {
                    switch (lhs.releaseDate, rhs.releaseDate) {
                    case let (left?, right?): return left > right
                    case (.some, nil): return true
                    case (nil, .some): return false
                    default: break
                    }
                }
                return MagicCatalogCore.MagicCatalogReleaseValidator.normalizedCode(lhs.code)
                    < MagicCatalogCore.MagicCatalogReleaseValidator.normalizedCode(rhs.code)
            }
        self.browseSets = visible.enumerated().map { index, descriptor in
            CatalogSet(
                catalogID: CatalogSetID(
                    game: .magic,
                    providerID: descriptor.code.lowercased()
                ),
                name: descriptor.displayName,
                code: descriptor.code.uppercased(),
                logoURL: descriptor.iconSVGURL,
                symbolURL: descriptor.iconSVGURL,
                cardCount: descriptor.cardCount,
                releaseDate: descriptor.releaseDate.flatMap(MagicCatalogDate.parseDay),
                sortRank: visible.count - index
            )
        }
        self.childSetsByParentCode = children.mapValues { values in
            values.sorted { $0.code < $1.code }
        }
    }

    func descriptor(forCode code: String) -> MagicCatalogSetDescriptor? {
        byCode[MagicCatalogCore.MagicCatalogReleaseValidator.normalizedCode(code)]
    }

    func child(
        for kind: MagicContentKind,
        parentCode: String
    ) -> MagicCatalogSetDescriptor? {
        let candidates = (childSetsByParentCode[
            MagicCatalogCore.MagicCatalogReleaseValidator.normalizedCode(parentCode)
        ] ?? []).filter {
            switch (kind, $0.routingKind) {
            case (.token, .token), (.artCard, .artCard): return true
            default: return false
            }
        }
        guard candidates.count > 1 else { return candidates.first }
        return candidates.first {
            $0.code.caseInsensitiveCompare("T" + parentCode.uppercased()) == .orderedSame
        }
    }

    static let bundledSeed: MagicCatalogRegistry = {
        let bundles = [
            Bundle.main,
            Bundle(for: MagicCatalogResourceLocator.self)
        ]
        for bundle in bundles {
            guard let url = bundle.url(
                forResource: "catalog",
                withExtension: "json",
                subdirectory: "MagicCatalogSeed"
            ), let data = try? Data(contentsOf: url),
                  let release = try? MagicCatalogJSON.decode(MagicCatalogRelease.self, from: data),
                  (try? MagicCatalogCore.MagicCatalogReleaseValidator.validate(release)) != nil else {
                continue
            }
            return MagicCatalogRegistry(release: release)
        }
        fatalError("MagicCatalogSeed/catalog.json is missing or invalid")
    }()
}

private final class MagicCatalogResourceLocator: NSObject {}

/// Reviewed relationships between an English printed footer and exact Scryfall IDs.
/// The bundle supplies membership. Live lookups still supply finishes and prices.
struct MagicPrintingFamily: Decodable, Sendable {
    struct Member: Decodable, Sendable {
        let id: String
        let setCode: String
        let collectorNumber: String
        let label: String
        let useReverse: Bool?
    }

    let oracleID: String
    let members: [Member]

    private struct Artifact: Decodable, Sendable {
        let schemaVersion: Int
        let families: [String: MagicPrintingFamily]
    }

    private static let bundled: Artifact? = {
        let bundle = Bundle(for: MagicCatalogResourceLocator.self)
        guard let url = bundle.url(forResource: "printing-families", withExtension: "json", subdirectory: "MagicCatalogSeed"),
              let data = try? Data(contentsOf: url),
              let artifact = try? JSONDecoder().decode(Artifact.self, from: data),
              artifact.schemaVersion == 1, !artifact.families.isEmpty else { return nil }
        return artifact
    }()

    /// `families` is the local catalog's supplement in local authority (PR 4.8);
    /// otherwise the bundled artifact answers.
    static func matching(_ identifier: ScanIdentifier, in families: [String: MagicPrintingFamily]? = nil) throws -> Self? {
        guard case let .magic(set, number, language, kind) = identifier.legacyIdentity,
              kind == .regular, language.lowercased() == "en" else { return nil }
        // A damaged resource cannot authorize automatic acquisition as if the
        // identified footer had no competing printing.
        guard let families = families ?? bundled?.families else { throw CatalogLookupError.catalogIncomplete(nil) }
        let key = set.lowercased() + "/" + ScryfallService.canonicalScannedCollectorNumber(number)
        guard let family = families[key] else { return nil }
        guard UUID(uuidString: family.oracleID) != nil, (2...75).contains(family.members.count),
              Set(family.members.map(\.id)).count == family.members.count else {
            throw CatalogLookupError.catalogIncomplete(nil)
        }
        return family
    }
}
