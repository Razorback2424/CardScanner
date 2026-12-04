import CryptoKit
import Foundation
import UIKit
import PokemonCatalogCore

/// Shared Pokémon name and printed-number matching for catalog and set search.
struct PokemonChecklistSearchQuery {
    private let normalized: String
    private let code: String
    private let scoped: Bool
    private let interpretations: [NumberInterpretation]

    init(normalized: String, setCode: String, officialCount: Int?) {
        self.normalized = normalized
        let code = CardNameSearch.normalize(setCode)
        let scoped = !code.isEmpty && normalized.hasPrefix(code + " ")
        self.code = code
        self.scoped = scoped
        let footer = scoped ? normalized.dropFirst(code.count + 1) : normalized[...]
        let parts = (scoped && footer.hasPrefix("en ") ? footer.dropFirst(3) : footer).split(separator: " ")
        interpretations = Self.numberInterpretations(parts, officialCount: officialCount)
    }

    static func canonicalNumber(_ number: String) -> String {
        PokemonHistoricalIdentityResolver.canonicalLocalID(number).lowercased()
    }

    func matches(
        name: String, number: String?, canonicalNumber: String?, providerID: String,
        allowsSingleCharacterNameSearch: Bool = false
    ) -> Bool {
        if normalized.isEmpty || normalized == providerID { return true }
        if normalized.count != 1 || allowsSingleCharacterNameSearch {
            if name.contains(normalized) { return true }
        } else if name == normalized {
            return true
        }
        guard let number else { return false }
        return interpretations.contains { interpretation in
            guard interpretation.collector == number || interpretation.canonical == canonicalNumber
                    || (scoped && interpretation.canonical == Self.promoNumber(number, code: code)) else { return false }
            return interpretation.name.map { name.contains($0) } ?? true
        }
    }

    /// One way to read a query as a collector number, optionally beside a name.
    private struct NumberInterpretation {
        let collector: String
        let canonical: String
        /// Normalized name text that must also match, or nil for a number alone.
        let name: String?
    }

    /// Reads the printed forms people type: `25`, `25/195`, the subset form
    /// `TG05/TG30`, and either of those before or after a name
    /// (`Gardevoir TG05`). A two-part main-set fraction must name this set's
    /// official count; a subset fraction only has to repeat the prefix, because
    /// subset totals exclude their secret cards and so cannot narrow the set.
    private static func numberInterpretations(_ parts: [Substring], officialCount: Int?) -> [NumberInterpretation] {
        func collector(_ tokens: ArraySlice<Substring>) -> String? {
            switch tokens.count {
            case 1:
                return String(tokens[tokens.startIndex])
            case 2:
                let number = tokens[tokens.startIndex], total = tokens[tokens.index(after: tokens.startIndex)]
                if let officialCount, Int(total) == officialCount { return String(number) }
                let prefix = number.prefix { $0.isLetter }
                guard !prefix.isEmpty, number.dropFirst(prefix.count).allSatisfy(\.isNumber),
                      number.count > prefix.count, total.hasPrefix(prefix),
                      let size = Int(total.dropFirst(prefix.count)), size > 0 else { return nil }
                return String(number)
            default:
                return nil
            }
        }
        func interpretation(_ collector: String, name: ArraySlice<Substring>?) -> NumberInterpretation {
            NumberInterpretation(collector: collector,
                canonical: canonicalNumber(collector),
                name: name.map { $0.joined(separator: " ") })
        }

        var result: [NumberInterpretation] = []
        let tokens = parts[...]
        if let whole = collector(tokens) { result.append(interpretation(whole, name: nil)) }
        // A name beside a number: the number must contain a digit, so a
        // two-word name such as `Mr Mime` is never read as a name plus number.
        for length in 1...2 where tokens.count > length {
            let tail = tokens.suffix(length), head = tokens.prefix(length)
            if tail.first?.contains(where: \.isNumber) == true, let number = collector(tail) {
                result.append(interpretation(number, name: tokens.dropLast(length)))
            }
            if head.first?.contains(where: \.isNumber) == true, let number = collector(head) {
                result.append(interpretation(number, name: tokens.dropFirst(length)))
            }
        }
        return result
    }

    private static func promoNumber(_ number: String, code: String) -> String? {
        guard number.hasPrefix(code), let value = Int(number.dropFirst(code.count)) else { return nil }
        return String(value)
    }
}

/// The on-device format for the Pokémon Browse snapshot. The manifest is kept
/// separate from the checklist files so a refresh can write every new file and
/// publish the manifest last. A reader therefore sees either the old complete
/// snapshot or the new complete snapshot, never a half-built set.
enum PokemonChecklistSnapshotVersion {
    static let schema = 1
    static let masterSetRules = 1
}

/// Reads the bundled finish vocabulary once, independently of Browse pagination.
enum PokemonBrowseFinishCatalog {
    private struct Slot: Decodable {
        let masterSetVariant: PhysicalVariant?
    }

    static let bundled = Task.detached(priority: .utility) {
        guard let root = Bundle.main.url(forResource: "PokemonChecklistSnapshot", withExtension: nil) else {
            return [PhysicalVariant]()
        }
        return finishes(in: root)
    }

    static func finishes(in root: URL) -> [PhysicalVariant] {
        guard let manifest = PokemonChecklistSnapshotManifest.load(from: root) else { return [] }

        let decoder = JSONDecoder()
        var finishes: [String: PhysicalVariant] = [:]
        for entry in manifest.entries {
            guard let data = try? Data(contentsOf: root.appendingPathComponent(entry.resource)) else { continue }
            let variants: [PhysicalVariant]
            if PokemonChecklistReviewedProjection.setIDs.contains(entry.providerID),
               let cards = try? decoder.decode([CatalogCardSummary].self, from: data) {
                variants = PokemonChecklistReviewedProjection.bundledCards(cards, entry: entry, bytes: data)
                    .compactMap(\.masterSetVariant)
            } else {
                variants = (try? decoder.decode([Slot].self, from: data))?.compactMap(\.masterSetVariant) ?? []
            }
            for finish in variants where finishes[finish.id] == nil {
                finishes[finish.id] = finish
            }
        }
        return finishes.values.sorted {
            let order = $0.label.localizedStandardCompare($1.label)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

/// Read-time repair of reviewed identities only. Source resources and provider
/// fingerprints remain untouched, including when an unchanged probe skips a crawl.
enum PokemonChecklistReviewedProjection {
    /// Signed supplements are a read-time projection. Keep them out of the raw
    /// provider snapshot so removing an authorization also removes its slot.
    static func addingAdditionalVariants(to cards: [CatalogCardSummary], registry: PokemonCatalogRegistry) -> [CatalogCardSummary] {
        let supplements = Dictionary(grouping: Set(cards.map(\.setID.providerID)).flatMap {
            registry.descriptor(forProviderSetID: $0)?.additionalVariants ?? []
        }.filter { $0.addsMembership && $0.variantID != "jumbo" }, by: \.providerCardID)
        guard !supplements.isEmpty else { return cards }
        let groups = Dictionary(grouping: cards) { [$0.setID.id, $0.providerID] }
        var emitted = Set<[String]>()
        return cards.flatMap { base -> [CatalogCardSummary] in
            let reviewed = supplements[base.providerID, default: []].filter {
                $0.matchesCard(setID: base.setID.providerID, cardID: base.providerID,
                    localID: base.collectorNumber, name: base.name)
            }
            guard !reviewed.isEmpty else { return [base] }
            let key = [base.setID.id, base.providerID]
            guard emitted.insert(key).inserted else { return [] }
            let withholdsNormal = reviewed.contains { $0.normalNeedsReview == true }
            let slots = groups[key, default: []]
            // A reviewed finish supplies the slot for an identity-only row.
            var projected = slots.filter {
                $0.masterSetVariant != nil && !(withholdsNormal && $0.masterSetVariant == .normal)
            }
            for supplement in reviewed where !projected.contains(where: { $0.masterSetVariant?.id == supplement.variantID }) {
                var added = base
                let variant = PhysicalVariant.resolving(supplement.variantID)
                added.masterSetVariant = variant
                added.isExpandedMasterSetVariant = !PokemonMasterSetDefinition.isPackVariant(
                    variant, setProviderID: base.setID.providerID)
                projected.append(added)
            }
            for index in projected.indices { projected[index].isSoleSlotForCard = projected.count == 1 }
            return projected
        }
    }

    static let setIDs: Set<String> = Set(["me02.5", "sma", "xya", "me05", "me03", "sv04.5", "swsh10.5", "sv03.5"])
        .union(PokemonFinishMinimumCatalog.setIDs)
        .union(PokemonFinishCoverage.sets.keys)
        .union(PokemonBattleDeckFinishCatalog.setIDs)
        .union(PokemonDeltaReignCatalog.setIDs)

    static func bundledCards(_ cards: [CatalogCardSummary], entry: PokemonChecklistSnapshotEntry, bytes: Data) -> [CatalogCardSummary] {
        let reviewed = removingBundledAggregates(from: cards, resource: entry.resource, bytes: bytes)
        return self.cards(reviewed, set: entry.set)
    }

    /// Only the bundle reader calls this with the original resource bytes.
    fileprivate static func removingBundledAggregates(
        from cards: [CatalogCardSummary], resource: String, bytes: Data
    ) -> [CatalogCardSummary] {
        guard let expected = PokemonFinishMinimumCatalog.aggregateChecklistSources[resource],
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == expected else { return cards }
        let variantsByCard = Dictionary(grouping: cards, by: \.providerID).mapValues { slots in
            Set(slots.compactMap { $0.masterSetVariant?.id })
        }
        return cards.filter { card in
            guard let variants = variantsByCard[card.providerID] else { return true }
            if card.masterSetVariant == .holo, let patterns = PokemonFinishMinimumCatalog.holoAggregates[card.providerID] {
                return patterns.isDisjoint(with: variants)
            }
            if card.masterSetVariant == .reverse, let patterns = PokemonFinishMinimumCatalog.reverseAggregates[card.providerID] {
                return !patterns.isSubset(of: variants)
            }
            return true
        }
    }

    static func cards(_ cards: [CatalogCardSummary], set: CatalogSet? = nil) -> [CatalogCardSummary] {
        guard cards.contains(where: needsProjection) else {
            return finishingChecklist(cards, set: set)
        }
        let cardsByProviderID = Dictionary(grouping: cards, by: \.providerID)
        var emitted = Set<String>()
        let reviewed = cards.flatMap { base -> [CatalogCardSummary] in
            guard needsProjection(base) else { return [base] }
            let cardSlots = cardsByProviderID[base.providerID, default: []].filter { $0.setID == base.setID }
            let variants: [PhysicalVariant]
            if let certified = PokemonFinishCoverage.variants(cardID: base.providerID) {
                variants = certified
            } else if base.pokemonPrintRun != nil {
                return [base]
            } else if let reviewed = PokemonVariantRules.reviewedVariants(cardID: base.providerID) {
                variants = reviewed
            } else if let parallel = PokemonReviewedParallelCatalog.entry(cardID: base.providerID),
                      parallel.matches(name: base.name, setID: base.setID.providerID, number: base.collectorNumber) {
                variants = ScanText.unique(cardSlots.compactMap(\.masterSetVariant) + [PokemonReviewedParallelCatalog.variant])
            } else if PokemonFinishMinimumCatalog.legacyEntries[base.providerID] != nil {
                variants = PokemonFinishMinimumCatalog.projectingLegacy(cardID: base.providerID,
                    variants: cardSlots.compactMap(\.masterSetVariant))
            } else if PokemonFinishMinimumCatalog.minimum(cardID: base.providerID) != nil {
                variants = PokemonFinishMinimumCatalog.retainingMinimum(cardID: base.providerID,
                    variants: cardSlots.compactMap(\.masterSetVariant))
            } else { return [base] }
            guard emitted.insert(base.providerID).inserted else { return [] }
            if variants.isEmpty {
                var identity = base
                identity.masterSetVariant = nil
                identity.isExpandedMasterSetVariant = false
                identity.isSoleSlotForCard = false
                return [identity]
            }
            return PokemonMasterSetDefinition.requiredSlots(for: variants, setProviderID: base.setID.providerID).map { slot in
                var value = cardSlots.first { $0.masterSetVariant == slot.variant } ?? base
                value.masterSetVariant = slot.variant
                value.isExpandedMasterSetVariant = slot.isExpanded
                value.isSoleSlotForCard = slot.isSole
                return value
            }
        }
        return finishingChecklist(reviewed, set: set)
    }

    private static func finishingChecklist(_ cards: [CatalogCardSummary], set: CatalogSet?) -> [CatalogCardSummary] {
        let reviewed = PokemonReviewedEnergyCatalog.projectingUnnumbered(PokemonReviewedArtworkCatalog.projecting(cards))
        let checklist = PokemonMasterSetDefinition.checklist(PokemonBattleDeckFinishCatalog.projecting(reviewed))
        return set.map { PokemonDeltaReignCatalog.projecting(checklist, set: $0) } ?? checklist
    }

    private static func needsProjection(_ card: CatalogCardSummary) -> Bool {
        card.game == .pokemon && (setIDs.contains(card.setID.providerID)
            || PokemonFinishCoverage.variants(cardID: card.providerID) != nil)
    }

    static func entry(_ entry: PokemonChecklistSnapshotEntry, cards: [CatalogCardSummary]) -> PokemonChecklistSnapshotEntry {
        let old = entry.set
        let set = CatalogSet(catalogID: old.catalogID, name: old.name, code: old.code,
            logoURL: old.logoURL, symbolURL: old.symbolURL, cardCount: cards.count,
            releaseDate: old.releaseDate, sortRank: old.sortRank,
            bundledArtworkSourceID: old.bundledArtworkSourceID,
            artworkFallbackURLs: old.artworkFallbackURLs,
            limitlessArtworkAuthorized: old.limitlessArtworkAuthorized,
            cardArtwork: old.cardArtwork, physicalPrintingIDs: old.physicalPrintingIDs)
        return PokemonChecklistSnapshotEntry(set: set, providerID: entry.providerID,
            providerFingerprint: entry.providerFingerprint, providerProbeFingerprint: entry.providerProbeFingerprint,
            officialCount: entry.officialCount,
            standardSlotCount: cards.filter { !$0.isExpandedMasterSetVariant }.count,
            expandedSlotCount: cards.count, resource: entry.resource)
    }
}

struct PokemonChecklistSnapshotManifest: Codable, Sendable, Equatable {
    static let bundled = Bundle.main.url(forResource: "PokemonChecklistSnapshot", withExtension: nil)
        .flatMap(Self.load(from:))

    static let bundledOfficialCounts = Dictionary((bundled?.entries ?? []).compactMap { entry in
        entry.officialCount.map { (entry.set.catalogID, $0) }
    }, uniquingKeysWith: { first, _ in first })

    static func load(from directory: URL) -> Self? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let manifest = try? decoder.decode(Self.self, from: data), manifest.isSupported else { return nil }
        return manifest
    }

    let schemaVersion: Int
    let rulesVersion: Int
    let generatedAt: Date
    let directoryFingerprint: String
    let entries: [PokemonChecklistSnapshotEntry]
    /// Integrity of projected local resources, written only for signed releases.
    var resourceSHA256: [String: String]? = nil

    var isSupported: Bool {
        schemaVersion == PokemonChecklistSnapshotVersion.schema
            && rulesVersion == PokemonChecklistSnapshotVersion.masterSetRules
    }
}

struct PokemonChecklistSnapshotEntry: Codable, Sendable, Equatable {
    let set: CatalogSet
    let providerID: String
    /// Canonical detailed fingerprint that can be compared with a signed
    /// descriptor. Nil is retained for manifests written before signed
    /// fingerprints existed.
    let providerFingerprint: String?
    /// Cheap set-endpoint fingerprint used only by the independent 24-hour
    /// provider sweep. It is never compared with `providerFingerprint`.
    let providerProbeFingerprint: String
    /// The provider's printed denominator. This is intentionally separate from
    /// `set.cardCount`, which is the expanded master-set count used by Browse.
    /// Older manifests omit it and historical matching falls back to the
    /// authoritative modern set map when one exists.
    let officialCount: Int?
    /// The exact slot totals used by the Browse directory and set screen. These
    /// are optional only for schema-1 manifests written before the parity fix.
    let standardSlotCount: Int?
    let expandedSlotCount: Int?
    /// Relative to the bundled snapshot directory or the protected overlay
    /// directory. Keeping this in the manifest makes resource names opaque to
    /// the provider and lets a future schema change use a new path safely.
    let resource: String

    init(
        set: CatalogSet,
        providerID: String,
        providerFingerprint: String? = nil,
        providerProbeFingerprint: String? = nil,
        officialCount: Int? = nil,
        standardSlotCount: Int? = nil,
        expandedSlotCount: Int? = nil,
        resource: String
    ) {
        self.set = set
        self.providerID = providerID
        self.providerFingerprint = providerFingerprint
        self.providerProbeFingerprint = providerProbeFingerprint ?? providerFingerprint ?? ""
        self.officialCount = officialCount
        self.standardSlotCount = standardSlotCount
        self.expandedSlotCount = expandedSlotCount
        self.resource = resource
    }

    private enum CodingKeys: String, CodingKey {
        case set, providerID, providerFingerprint, providerProbeFingerprint
        case officialCount, standardSlotCount, expandedSlotCount, resource
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        set = try values.decode(CatalogSet.self, forKey: .set)
        providerID = try values.decode(String.self, forKey: .providerID)
        let legacyOrCanonical = try values.decodeIfPresent(
            String.self,
            forKey: .providerFingerprint
        )
        if let probe = try values.decodeIfPresent(String.self, forKey: .providerProbeFingerprint) {
            providerFingerprint = legacyOrCanonical
            providerProbeFingerprint = probe
        } else {
            // Before the split, `providerFingerprint` was the cheap probe.
            // Preserve it under the new probe name and leave the canonical
            // signed-comparable field unknown.
            providerFingerprint = nil
            providerProbeFingerprint = legacyOrCanonical ?? ""
        }
        officialCount = try values.decodeIfPresent(Int.self, forKey: .officialCount)
        standardSlotCount = try values.decodeIfPresent(Int.self, forKey: .standardSlotCount)
        expandedSlotCount = try values.decodeIfPresent(Int.self, forKey: .expandedSlotCount)
        resource = try values.decode(String.self, forKey: .resource)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(set, forKey: .set)
        try values.encode(providerID, forKey: .providerID)
        try values.encodeIfPresent(providerFingerprint, forKey: .providerFingerprint)
        try values.encode(providerProbeFingerprint, forKey: .providerProbeFingerprint)
        try values.encodeIfPresent(officialCount, forKey: .officialCount)
        try values.encodeIfPresent(standardSlotCount, forKey: .standardSlotCount)
        try values.encodeIfPresent(expandedSlotCount, forKey: .expandedSlotCount)
        try values.encode(resource, forKey: .resource)
    }
}

struct PokemonChecklistSnapshot: Sendable, Equatable, Codable {
    let manifest: PokemonChecklistSnapshotManifest
    let checklists: [String: [CatalogCardSummary]]

    var sets: [CatalogSet] {
        manifest.entries.compactMap { checklists[$0.set.id] == nil ? nil : $0.set }
    }

    func entry(for setID: CatalogSetID) -> PokemonChecklistSnapshotEntry? {
        manifest.entries.first { $0.set.catalogID == setID }
    }

    func checklist(for setID: CatalogSetID) -> [CatalogCardSummary]? {
        checklists[setID.id]
    }

    func entry(forProviderID providerID: String) -> PokemonChecklistSnapshotEntry? {
        manifest.entries.first {
            $0.providerID.caseInsensitiveCompare(providerID) == .orderedSame
        }
    }

    /// Downloaded overlays are complete snapshots in their own store. The
    /// merge still accepts a partial overlay so old development builds can be
    /// upgraded without throwing away a valid bundled checklist.
    static func merged(
        bundled: PokemonChecklistSnapshot?,
        downloaded: PokemonChecklistSnapshot?
    ) -> PokemonChecklistSnapshot? {
        let sources = [bundled, downloaded].compactMap { $0 }
        guard let first = sources.first else { return nil }

        var entriesByID: [String: PokemonChecklistSnapshotEntry] = [:]
        var checklists: [String: [CatalogCardSummary]] = [:]
        var order: [String] = []
        for snapshot in sources {
            guard snapshot.manifest.isSupported else { continue }
            for entry in snapshot.manifest.entries {
                if entriesByID[entry.set.id] == nil { order.append(entry.set.id) }
                if let existing = entriesByID[entry.set.id] {
                    // An older downloaded overlay may omit the optional slot
                    // counts. Keep its checklist/resource precedence while
                    // borrowing metadata that only the bundled entry knows.
                    let mergedArtworkFallbackURLs = entry.set.artworkFallbackURLs
                        ?? existing.set.artworkFallbackURLs
                    let mergedCardArtwork = entry.set.cardArtwork
                        ?? existing.set.cardArtwork
                    let needsArtworkMerge = entry.set.artworkFallbackURLs == nil
                        && existing.set.artworkFallbackURLs != nil
                        || entry.set.cardArtwork == nil
                        && existing.set.cardArtwork != nil
                    let mergedSet: CatalogSet
                    if needsArtworkMerge {
                        mergedSet = CatalogSet(
                            catalogID: entry.set.catalogID,
                            name: entry.set.name,
                            code: entry.set.code,
                            logoURL: entry.set.logoURL,
                            symbolURL: entry.set.symbolURL,
                            cardCount: entry.set.cardCount,
                            releaseDate: entry.set.releaseDate,
                            sortRank: entry.set.sortRank,
                            bundledArtworkSourceID: entry.set.bundledArtworkSourceID
                                ?? existing.set.bundledArtworkSourceID,
                            artworkFallbackURLs: mergedArtworkFallbackURLs,
                            limitlessArtworkAuthorized: entry.set.limitlessArtworkAuthorized
                                ?? existing.set.limitlessArtworkAuthorized,
                            cardArtwork: mergedCardArtwork
                        )
                    } else {
                        mergedSet = entry.set
                    }
                    entriesByID[entry.set.id] = PokemonChecklistSnapshotEntry(
                        set: mergedSet,
                        providerID: entry.providerID,
                        providerFingerprint: entry.providerFingerprint,
                        providerProbeFingerprint: entry.providerProbeFingerprint,
                        officialCount: entry.officialCount ?? existing.officialCount,
                        standardSlotCount: entry.standardSlotCount
                            ?? existing.standardSlotCount,
                        expandedSlotCount: entry.expandedSlotCount
                            ?? existing.expandedSlotCount,
                        resource: entry.resource
                    )
                } else {
                    entriesByID[entry.set.id] = entry
                }
                if let cards = snapshot.checklists[entry.set.id] {
                    checklists[entry.set.id] = PokemonChecklistReviewedProjection.cards(cards, set: entry.set)
                }
            }
        }

        let entries = order.compactMap { entriesByID[$0] }.map { entry in
            checklists[entry.set.id].map { PokemonChecklistReviewedProjection.entry(entry, cards: $0) } ?? entry
        }
        guard !entries.isEmpty else { return nil }
        let manifest = PokemonChecklistSnapshotManifest(
            schemaVersion: first.manifest.schemaVersion,
            rulesVersion: first.manifest.rulesVersion,
            generatedAt: sources.last?.manifest.generatedAt ?? first.manifest.generatedAt,
            directoryFingerprint: sources.last?.manifest.directoryFingerprint
                ?? first.manifest.directoryFingerprint,
            entries: entries
        )
        return PokemonChecklistSnapshot(manifest: manifest, checklists: checklists)
    }

    static func from(
        builtSets: [PokemonMasterSetChecklistBuilder.BuiltSet],
        generatedAt: Date = .now
    ) -> PokemonChecklistSnapshot {
        let entries = builtSets.map { value in
            PokemonChecklistSnapshotEntry(
                set: value.set,
                providerID: value.set.providerID,
                providerFingerprint: value.providerFingerprint,
                providerProbeFingerprint: value.providerProbeFingerprint,
                officialCount: value.officialCount,
                standardSlotCount: value.standardSlotCount,
                expandedSlotCount: value.expandedSlotCount,
                resource: "sets/\(StableCatalogFingerprint.string(value.set.id + value.providerFingerprint)).json"
            )
        }
        let manifest = PokemonChecklistSnapshotManifest(
            schemaVersion: PokemonChecklistSnapshotVersion.schema,
            rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules,
            generatedAt: generatedAt,
            directoryFingerprint: PokemonMasterSetChecklistBuilder.directoryFingerprint(entries),
            entries: entries
        )
        return PokemonChecklistSnapshot(
            manifest: manifest,
            checklists: Dictionary(uniqueKeysWithValues: builtSets.map { ($0.set.id, $0.cards) })
        )
    }
}

/// Shared expansion logic for the live catalog and the release snapshot
/// generator. The provider set is fetched once, each provider card is fetched
/// once, and all virtual print runs are then projections of this same input.
enum PokemonMasterSetChecklistBuilder {
    struct BuiltSet: Sendable, Equatable {
        let set: CatalogSet
        let cards: [CatalogCardSummary]
        let providerFingerprint: String
        let providerProbeFingerprint: String
        let officialCount: Int?
        let standardSlotCount: Int
        let expandedSlotCount: Int
    }

    static func signedBaseSet(provider: TCGdexSetCatalog, descriptor: PokemonCatalogSetDescriptor) -> CatalogSet {
        let providerID = descriptor.providerSetID
        return CatalogSet(
            catalogID: .init(game: .pokemon, providerID: providerID),
            name: descriptor.displayName ?? provider.name,
            code: descriptor.printedCode ?? descriptor.printedPrefix ?? providerID.uppercased(),
            logoURL: descriptor.logoURL.flatMap(URL.init(string:)) ?? assetURL(provider.logo, suffix: ".png"),
            symbolURL: descriptor.symbolURL.flatMap(URL.init(string:)) ?? assetURL(provider.symbol, suffix: ".png"),
            cardCount: provider.cardCount.map {
                PokemonMasterSetDefinition.masterCount(cardCount: $0, setName: provider.name, printRun: nil)
            },
            releaseDate: descriptor.releaseDate.flatMap(FlexibleDate.parse),
            sortRank: descriptor.releaseOrder ?? 0,
            bundledArtworkSourceID: descriptor.bundledArtworkSourceID,
            artworkFallbackURLs: BrowseCatalogArtworkSelection.fallbackURLs(descriptor: descriptor, snapshotURLs: nil),
            limitlessArtworkAuthorized: LimitlessArtwork.authorizes(descriptor),
            cardArtwork: BrowseCatalogArtworkSelection.cardArtworkMap(descriptor: descriptor)
        )
    }

    static func buildSigned(
        _ inputs: [String: PokemonCatalogChecklistInput], registry: PokemonCatalogRegistry, generatedAt: Date
    ) throws -> PokemonChecklistSnapshot {
        var built: [BuiltSet] = []
        for setID in inputs.keys.sorted() {
            try Task.checkCancellation()
            guard let descriptor = registry.descriptor(forProviderSetID: setID),
                  let input = inputs[setID] else { continue }
            let source = input.providerSet
            let count = source.cardCount.map {
                TCGdexCardCount(total: $0.total, official: $0.official,
                                normal: $0.normal, reverse: $0.reverse, holo: $0.holo, firstEd: $0.firstEd)
            }
            let provider = TCGdexSetCatalog(id: source.id, name: source.name, cards: source.cards.map {
                TCGdexCardBrief(id: $0.id, localId: $0.localID, name: $0.name, image: $0.image)
            }, logo: source.logo, symbol: source.symbol, releaseDate: source.releaseDate, tcgOnline: source.tcgOnline,
                cardCount: count, serie: nil, abbreviation: nil)
            let brief = TCGdexSetBrief(id: setID, name: source.name,
                                      cardCount: count ?? .init(total: source.cards.count, official: 0))
            let cards = Dictionary(input.cards.map { card in
                let detail = TCGdexCard(id: card.id, localId: card.localID, name: card.name,
                    image: card.image, rarity: card.rarity, set: brief,
                    variants: card.variants.map {
                        .init(firstEdition: $0.firstEdition, holo: $0.holo, normal: $0.normal,
                              reverse: $0.reverse, wPromo: $0.wPromo)
                    }, pricing: nil, variantsDetailed: card.variantsDetailed?.map {
                        .init(type: $0.type, subtype: $0.subtype, stamp: $0.stamp, foil: $0.foil, size: $0.size,
                              variantId: $0.variantID, pricing: nil, languages: $0.languages, thirdParty: nil)
                    }, hasPlainHoloLane: card.hasPlainHoloLane, hasPlainReverseLane: card.hasPlainReverseLane)
                return (card.id, detail)
            }, uniquingKeysWith: { first, _ in first })
            let sets = try build(providerSet: provider, baseSet: signedBaseSet(provider: provider, descriptor: descriptor),
                                 cardDetails: cards)
            guard !sets.isEmpty, sets.allSatisfy({ $0.providerFingerprint == descriptor.providerFingerprint }) else {
                throw PokemonChecklistError.incompleteProviderSet(setID)
            }
            built.append(contentsOf: sets)
        }
        guard !built.isEmpty else { throw PokemonChecklistError.malformedSnapshot }
        return .from(builtSets: built, generatedAt: generatedAt)
    }

    static func baseSets(
        from rows: [TCGdexBrowseSet],
        registry: PokemonCatalogRegistry? = nil
    ) -> [CatalogSet] {
        let hasCompleteSignedOrder = rows.allSatisfy {
            registry?.releaseOrder(forProviderSetID: $0.id) != nil
        }
        var missingDisplayCodeSetIDs: [String] = []
        let baseSets = rows.enumerated().compactMap { pair -> CatalogSet? in
            let index = pair.offset
            let row = pair.element
            guard PokemonMasterSetDefinition.includesInSetDirectory(row) else {
                return nil
            }
            let descriptor = registry?.descriptor(forProviderSetID: row.id)
            let displayCode: String
            if let registryCode = descriptor.flatMap({ descriptor in
                switch descriptor.recognitionKind {
                case .expansion: return descriptor.printedCode
                case .promo, .energy: return descriptor.printedPrefix
                case .notScannable: return descriptor.printedCode ?? descriptor.printedPrefix
                }
            })?.uppercased() {
                displayCode = registryCode
            } else if let tcgOnline = row.tcgOnline?.uppercased() {
                displayCode = tcgOnline
            } else if let registryCode = PokemonCatalogRegistry.bundledSeed.printedCode(forProviderSetID: row.id) {
                displayCode = registryCode
            } else {
                missingDisplayCodeSetIDs.append(row.id)
                displayCode = "Code pending"
            }
            return CatalogSet(
                catalogID: CatalogSetID(game: .pokemon, providerID: row.id),
                name: descriptor?.displayName ?? row.name,
                code: displayCode,
                logoURL: descriptor?.logoURL.flatMap(URL.init(string:))
                    ?? assetURL(row.logo, suffix: ".png"),
                symbolURL: descriptor?.symbolURL.flatMap(URL.init(string:))
                    ?? assetURL(row.symbol, suffix: ".png"),
                cardCount: row.cardCount.map {
                    PokemonMasterSetDefinition.masterCount(
                        cardCount: $0,
                        setName: row.name,
                        printRun: nil
                    )
                },
                releaseDate: descriptor?.releaseDate.flatMap(FlexibleDate.parse),
                sortRank: hasCompleteSignedOrder ? descriptor?.releaseOrder ?? (rows.count - index) : (rows.count - index),
                bundledArtworkSourceID: descriptor?.bundledArtworkSourceID,
                limitlessArtworkAuthorized: descriptor.map(LimitlessArtwork.authorizes)
                    ?? LimitlessArtwork.supportedSetCodes.contains(displayCode.uppercased()),
                cardArtwork: descriptor.flatMap {
                    BrowseCatalogArtworkSelection.cardArtworkMap(descriptor: $0)
                }
            )
        }
        PokemonCatalogDiagnostics.recordDisplayCodeFallbacks(providerSetIDs: missingDisplayCodeSetIDs)
        return baseSets
    }

    static func build(
        providerSet: TCGdexSetCatalog,
        baseSet: CatalogSet,
        cardDetails: [String: TCGdexCard]
    ) throws -> [BuiltSet] {
        let enriched = enrichedSet(baseSet, providerSet: providerSet)
        let virtualSets = PokemonMasterSetDefinition.virtualSets(
            enriched,
            cardCount: providerSet.cardCount
        )

        let orderedCards = providerSet.cards
            .compactMap { brief -> (TCGdexCardBrief, TCGdexCard)? in
                guard let details = cardDetails[brief.id] else { return nil }
                return (brief, details)
            }
        guard orderedCards.count == providerSet.cards.count else {
            throw PokemonChecklistError.incompleteProviderSet(providerSet.id)
        }

        // The set endpoint's card list is a local-only probe. The canonical
        // signed-comparable fingerprint includes detailed variant evidence.
        let providerProbeFingerprint = providerProbeFingerprint(of: providerSet)
        guard let providerFingerprint = canonicalFingerprint(
            of: providerSet,
            cardDetails: cardDetails
        ) else {
            throw PokemonChecklistError.incompleteProviderSet(providerSet.id)
        }
        return virtualSets.map { set in
            let primarySummaries = orderedCards
                .filter {
                    !PokemonMasterSetDefinition.excludes(
                        localID: $0.0.localId,
                        setProviderID: set.providerID,
                        printRun: set.pokemonPrintRun
                    )
                }
                .flatMap { brief, card in
                    let rawSummary = summary(brief, set: set)
                    var base = BrowseCatalog.applyingSignedCardArtwork(
                        [rawSummary],
                        set: set
                    ).first ?? rawSummary
                    if base.imageURL == nil, let imageURL = card.highImageURL {
                        base = base.withArtwork(
                            thumbnailURL: card.lowImageURL,
                            imageURL: imageURL
                        )
                    }
                    // Display only: keeps rarity available offline.
                    base.rarity = card.rarity
                    let requirements = PokemonMasterSetDefinition.requiredVariants(for: card)
                    // Retain the identity when the provider is silent, with no
                    // affirmative finish slot. Silence must not create Normal.
                    guard !requirements.isEmpty else { return [base] }
                    return requirements.map {
                        requirement in
                        var value = base
                        value.masterSetVariant = requirement.variant
                        value.isExpandedMasterSetVariant = requirement.isExpanded
                        value.isSoleSlotForCard = requirement.isSole
                        return value
                    }
                }
            let summaries = PokemonMasterSetDefinition.checklist(
                PokemonReviewedEnergyCatalog.projectingUnnumbered(
                    PokemonReviewedEnergyCatalog.addingSummaries(primarySummaries, set: set)))
            return BuiltSet(
                set: withArtworkFallbacks(set, from: summaries),
                cards: summaries,
                providerFingerprint: providerFingerprint,
                providerProbeFingerprint: providerProbeFingerprint,
                officialCount: providerSet.cardCount?.official,
                standardSlotCount: summaries.filter { !$0.isExpandedMasterSetVariant }.count,
                expandedSlotCount: summaries.count
            )
        }
    }

    static func providerProbeFingerprint(of providerSet: TCGdexSetCatalog) -> String {
        var value = [
            providerSet.id,
            providerSet.name,
            providerSet.logo ?? "",
            providerSet.symbol ?? "",
            providerSet.releaseDate ?? ""
        ]
        if let count = providerSet.cardCount {
            value += [
                String(count.total), String(count.official), String(count.normal ?? -1),
                String(count.reverse ?? -1), String(count.holo ?? -1), String(count.firstEd ?? -1)
            ]
        }
        value += providerSet.cards
            .sorted { $0.id < $1.id }
            .flatMap { [$0.id, $0.localId, $0.name, $0.image ?? ""] }
        return StableCatalogFingerprint.string(value.joined(separator: "\u{1F}"))
    }

    /// Compatibility spelling for existing local-only callers. It remains a
    /// probe and must not be compared with a signed descriptor fingerprint.
    static func fingerprint(of providerSet: TCGdexSetCatalog) -> String {
        providerProbeFingerprint(of: providerSet)
    }

    static func canonicalFingerprint(
        of providerSet: TCGdexSetCatalog,
        cardDetails: [String: TCGdexCard]
    ) -> String? {
        let coreSet = PokemonCatalogProviderSet(
            id: providerSet.id,
            name: providerSet.name,
            cards: providerSet.cards.map {
                PokemonCatalogProviderCardBrief(
                    id: $0.id,
                    localID: $0.localId,
                    name: $0.name,
                    image: $0.image
                )
            },
            logo: providerSet.logo,
            symbol: providerSet.symbol,
            releaseDate: providerSet.releaseDate,
            cardCount: providerSet.cardCount.map {
                PokemonCatalogProviderCardCount(
                    total: $0.total,
                    official: $0.official,
                    normal: $0.normal,
                    reverse: $0.reverse,
                    holo: $0.holo,
                    firstEd: $0.firstEd
                )
            }
        )
        let coreDetails = Dictionary(
            cardDetails.map { key, card in
                (
                    key.lowercased(),
                    PokemonCatalogProviderCard(
                        id: card.id,
                        localID: card.localId,
                        name: card.name,
                        image: card.image,
                        setID: card.set.id,
                        variants: card.variants.map {
                            PokemonCatalogProviderVariants(
                                firstEdition: $0.firstEdition,
                                holo: $0.holo,
                                normal: $0.normal,
                                reverse: $0.reverse,
                                wPromo: $0.wPromo
                            )
                        },
                        variantsDetailed: card.variantsDetailed?.map {
                            PokemonCatalogProviderDetailedVariant(
                                type: $0.type,
                                subtype: $0.subtype,
                                stamp: $0.stamp,
                                foil: $0.foil,
                                size: $0.size,
                                variantID: $0.variantId,
                                languages: $0.languages
                            )
                        }
                    )
                )
            },
            uniquingKeysWith: { first, _ in first }
        )
        return PokemonCatalogProviderFingerprint.v1(
            providerSet: coreSet,
            cardDetails: coreDetails
        )
    }

    static func directoryFingerprint(_ entries: [PokemonChecklistSnapshotEntry]) -> String {
        StableCatalogFingerprint.string(
            entries
                .sorted { $0.set.id < $1.set.id }
                .map { "\($0.set.id)=\($0.providerFingerprint ?? "<legacy>")" }
                .joined(separator: "\u{1F}")
        )
    }

    static func enrichedSet(
        _ set: CatalogSet,
        providerSet: TCGdexSetCatalog
    ) -> CatalogSet {
        return CatalogSet(
            catalogID: set.catalogID,
            name: set.name,
            code: set.code,
            logoURL: set.logoURL
                ?? assetURL(providerSet.logo, suffix: ".png"),
            symbolURL: set.symbolURL
                ?? assetURL(providerSet.symbol, suffix: ".png"),
            cardCount: providerSet.cardCount.map {
                PokemonMasterSetDefinition.masterCount(
                    cardCount: $0,
                    setName: providerSet.name,
                    printRun: set.pokemonPrintRun
                ) + (providerSet.id == "mee" ? PokemonReviewedEnergyCatalog.entries.count : 0)
            } ?? set.cardCount,
            releaseDate: set.releaseDate
                ?? providerSet.releaseDate.flatMap(FlexibleDate.parse),
            sortRank: set.sortRank,
            bundledArtworkSourceID: set.bundledArtworkSourceID,
            artworkFallbackURLs: set.artworkFallbackURLs,
            limitlessArtworkAuthorized: set.limitlessArtworkAuthorized,
            cardArtwork: set.cardArtwork
        )
    }

    private static func withArtworkFallbacks(
        _ set: CatalogSet,
        from summaries: [CatalogCardSummary]
    ) -> CatalogSet {
        var seen = Set<URL>()
        let urls = summaries.compactMap(\.imageURL).filter { seen.insert($0).inserted }
        let limitedURLs = Array(urls.prefix(3))
        return CatalogSet(
            catalogID: set.catalogID,
            name: set.name,
            code: set.code,
            logoURL: set.logoURL,
            symbolURL: set.symbolURL,
            cardCount: set.cardCount,
            releaseDate: set.releaseDate,
            sortRank: set.sortRank,
            bundledArtworkSourceID: set.bundledArtworkSourceID,
            // A signed descriptor is publisher-approved and must remain ahead
            // of device-derived provider hints. The latter only fills the
            // legacy/offline gap when no signed fallback exists.
            artworkFallbackURLs: set.artworkFallbackURLs ?? (
                limitedURLs.isEmpty ? nil : limitedURLs
            ),
            limitlessArtworkAuthorized: set.limitlessArtworkAuthorized,
            cardArtwork: set.cardArtwork
        )
    }

    static func summary(
        _ card: TCGdexCardBrief,
        set: CatalogSet
    ) -> CatalogCardSummary {
        let base = card.image.flatMap { URL(string: $0) }
        return CatalogCardSummary(
            game: .pokemon,
            providerID: card.id,
            setID: set.catalogID,
            setName: set.name,
            setCode: set.code,
            name: card.name,
            collectorNumber: card.localId,
            thumbnailURL: base.flatMap { URL(string: $0.absoluteString + "/low.png") },
            imageURL: base.flatMap { URL(string: $0.absoluteString + "/high.png") },
            limitlessArtworkAuthorized: set.limitlessArtworkAuthorized
        )
    }

    private static func assetURL(_ value: String?, suffix: String) -> URL? {
        value.flatMap { URL(string: $0 + suffix) }
    }
}

enum PokemonChecklistError: LocalizedError, Sendable {
    case incompleteProviderSet(String)
    case missingModernSetCoverage([String])
    case malformedSnapshot

    var errorDescription: String? {
        switch self {
        case let .incompleteProviderSet(id):
            return "The Pokémon set \(id) did not contain all of its card details."
        case let .missingModernSetCoverage(ids):
            return "The Pokémon checklist is missing modern sets: \(ids.sorted().joined(separator: ", "))."
        case .malformedSnapshot:
            return "The bundled Pokémon checklist is unavailable."
        }
    }
}

enum StableCatalogFingerprint {
    static func string(_ value: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}

/// The network-facing seam used by BrowseCatalog and by the developer-only
/// snapshot generator. Tests can supply a fake without URL loading or sleeps.
protocol PokemonBrowseTransport: Sendable {
    func fetchSetDirectory() async throws -> [TCGdexBrowseSet]
    func fetchSet(id: String) async throws -> TCGdexSetCatalog
    func fetchCard(id: String) async throws -> TCGdexCard
    func fetchCard(id: String, ignoringCache: Bool) async throws -> TCGdexCard
}

extension PokemonBrowseTransport {
    func fetchCard(id: String, ignoringCache: Bool) async throws -> TCGdexCard {
        try await fetchCard(id: id)
    }
}

struct TCGdexBrowseTransport: PokemonBrowseTransport, Sendable {
    private let service = TCGdexService()

    func fetchSetDirectory() async throws -> [TCGdexBrowseSet] {
        guard let url = URL(string: "https://api.tcgdex.net/v2/en/sets?sort:field=releaseDate&sort:order=DESC") else {
            throw BrowseCatalogError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BrowseCatalogError.badResponse
        }
        return try JSONDecoder().decode([TCGdexBrowseSet].self, from: data)
    }

    func fetchSet(id: String) async throws -> TCGdexSetCatalog {
        try await service.fetchSet(id: id)
    }

    func fetchCard(id: String) async throws -> TCGdexCard {
        try await service.fetchCard(id: id)
    }

    func fetchCard(id: String, ignoringCache: Bool) async throws -> TCGdexCard {
        try await service.fetchCard(id: id, ignoringCache: ignoringCache)
    }
}

/// Protected checklist persistence. This is deliberately not part of the LRU
/// page cache: a user who opened many card pages must not lose offline set
/// readiness as a side effect.
struct PokemonChecklistReconciliationTarget: Codable, Equatable, Sendable {
    let providerSetID: String
    let desiredFingerprint: String
    let nextAttemptAt: Date?
    let attemptCount: Int
}

private struct PokemonChecklistRefreshState: Codable, Equatable, Sendable {
    /// The last crawl that reached the end of the directory with no failures.
    /// Governs the ordinary 24-hour cadence.
    let lastSuccessfulAt: Date?
    /// The last crawl that reached the end of the directory at all, clean or
    /// not. Kept separate from `lastSuccessfulAt` so an unfetchable set can
    /// never pin the resume cursor and freeze the whole catalog: once this is
    /// older than the refresh interval, the next crawl sweeps from the start
    /// regardless of what is still failing.
    let lastSweepAt: Date?
    /// The last crawl that ended in a state worth backing off from — a
    /// provider failure or an unreachable set directory. Deliberately *not*
    /// written by ordinary progress or by cancellation: a user switching apps
    /// mid-crawl has learned nothing about the provider and must not be made
    /// to wait out a failure backoff.
    let lastAttemptAt: Date?
    let resumeAfterProviderID: String?
    let failedProviderIDs: [String]
    let reconciliationTargets: [PokemonChecklistReconciliationTarget]

    init(
        lastSuccessfulAt: Date?,
        lastSweepAt: Date? = nil,
        lastAttemptAt: Date? = nil,
        resumeAfterProviderID: String?,
        failedProviderIDs: [String] = [],
        reconciliationTargets: [PokemonChecklistReconciliationTarget] = []
    ) {
        self.lastSuccessfulAt = lastSuccessfulAt
        self.lastSweepAt = lastSweepAt
        self.lastAttemptAt = lastAttemptAt
        self.resumeAfterProviderID = resumeAfterProviderID
        self.failedProviderIDs = failedProviderIDs
        self.reconciliationTargets = reconciliationTargets
    }

    private enum CodingKeys: String, CodingKey {
        case lastSuccessfulAt
        case lastSweepAt
        case lastAttemptAt
        case resumeAfterProviderID
        case failedProviderIDs
        case reconciliationTargets
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        lastSuccessfulAt = try values.decodeIfPresent(Date.self, forKey: .lastSuccessfulAt)
        // A state written before this field existed had no way to complete a
        // sweep other than cleanly, so the successful timestamp is the honest
        // migration value.
        lastSweepAt = try values.decodeIfPresent(Date.self, forKey: .lastSweepAt)
            ?? lastSuccessfulAt
        lastAttemptAt = try values.decodeIfPresent(Date.self, forKey: .lastAttemptAt)
        resumeAfterProviderID = try values.decodeIfPresent(
            String.self,
            forKey: .resumeAfterProviderID
        )
        failedProviderIDs = try values.decodeIfPresent(
            [String].self,
            forKey: .failedProviderIDs
        ) ?? []
        reconciliationTargets = try values.decodeIfPresent(
            [PokemonChecklistReconciliationTarget].self,
            forKey: .reconciliationTargets
        ) ?? []
    }
}

actor PokemonChecklistStore {
    enum ChecklistSource: Equatable, Sendable {
        case bundled
        case downloaded
        case signed
    }

    struct LoadedChecklist: Sendable {
        let entry: PokemonChecklistSnapshotEntry
        let source: ChecklistSource
        let cards: [CatalogCardSummary]
    }

    private enum ChecklistLoadOutcome {
        case loaded([CatalogCardSummary])
        case undecodable
        case unreadable
    }

    static let shared = PokemonChecklistStore()

    private let root: URL
    private let bundledRoot: URL?
    private let refreshStateURL: URL
    private var downloadedManifestCache: PokemonChecklistSnapshotManifest?
    private var didLoadDownloadedManifest = false
    private var downloadedValidEntriesCache: [PokemonChecklistSnapshotEntry]?
    private var bundledManifestCache: PokemonChecklistSnapshotManifest?
    private var didLoadBundledManifest = false
    private var bundledValidEntriesCache: [PokemonChecklistSnapshotEntry]?
    private var projectedEntryCache: [String: (source: PokemonChecklistSnapshotEntry, projected: PokemonChecklistSnapshotEntry)] = [:]
    private var signedDirectory: URL?
    private var signedEntries: [PokemonChecklistSnapshotEntry] = []
    private var signedMarketMappings: [PokemonCatalogMarketMapping] = []
    private var signedRevision: Int?
    private static let signedMarketMappingsFile = "market-mappings.json"

    // These caches are deliberately per set. The production catalog only needs
    // the set currently being displayed, while the legacy snapshot methods
    // remain available for release tooling and tests that explicitly request a
    // complete value-type snapshot.
    private var downloadedChecklistCache = BoundedCache<String, [CatalogCardSummary]>(capacity: 10)
    private var bundledChecklistCache = BoundedCache<String, [CatalogCardSummary]>(capacity: 10)
    private struct SearchRow {
        let card: CatalogCardSummary
        let name: String
        let number: String?
        let canonicalNumber: String?
        let providerID: String
    }
    private var searchRowsBySet: [String: [SearchRow]] = [:]
    private var searchGeneration = 0
    private var searchResetGeneration = 0
    private var searchPublicationBySet: [String: Int] = [:]
    private var unreadableChecklistIDs: Set<String> = []
    private var downloadedSnapshotCache: PokemonChecklistSnapshot?
    private var bundledSnapshotCache: PokemonChecklistSnapshot?
    private var memoryWarningObserver: NSObjectProtocol?

    nonisolated static let refreshInterval: TimeInterval = 24 * 60 * 60
    nonisolated static let failedRefreshBackoff: TimeInterval = 60 * 60
    nonisolated static let reconciliationInitialBackoff: TimeInterval = 5 * 60
    nonisolated static let reconciliationMaxBackoff: TimeInterval = 6 * 60 * 60

    init(root: URL? = nil, bundle: Bundle? = .main, bundledRoot: URL? = nil) {
        if let root {
            self.root = root
        } else {
            self.root = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first!
                .appendingPathComponent("BrowseCatalogCache/PokemonChecklists", isDirectory: true)
        }
        if let bundledRoot {
            self.bundledRoot = bundledRoot
        } else {
            self.bundledRoot = bundle?.url(
                forResource: "PokemonChecklistSnapshot",
                withExtension: nil
            )
        }
        self.refreshStateURL = self.root.appendingPathComponent("refresh-state.json")
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    func downloadedSnapshot() -> PokemonChecklistSnapshot? {
        installMemoryWarningObserverIfNeeded()
        guard downloadedSnapshotCache == nil else { return downloadedSnapshotCache }
        downloadedSnapshotCache = loadSnapshot(from: root, source: .downloaded)
        if let manifest = downloadedSnapshotCache?.manifest {
            downloadedManifestCache = manifest
            didLoadDownloadedManifest = true
        }
        return downloadedSnapshotCache
    }

    func bundledSnapshot() -> PokemonChecklistSnapshot? {
        installMemoryWarningObserverIfNeeded()
        guard bundledSnapshotCache == nil, let bundledRoot else {
            return bundledSnapshotCache
        }
        bundledSnapshotCache = loadSnapshot(from: bundledRoot, source: .bundled)
        if let manifest = bundledSnapshotCache?.manifest {
            bundledManifestCache = manifest
            didLoadBundledManifest = true
        }
        return bundledSnapshotCache
    }

    /// The scanner and Browse use the same precedence rule: a complete
    /// downloaded overlay wins for a set, while bundled data remains available
    /// for sets the overlay does not contain.
    func mergedSnapshot() -> PokemonChecklistSnapshot? {
        installMemoryWarningObserverIfNeeded()
        let local = PokemonChecklistSnapshot.merged(
            bundled: bundledSnapshot(),
            downloaded: downloadedSnapshot()
        )
        let signed = signedDirectory.flatMap { loadSnapshot(from: $0, source: .signed) }
        return PokemonChecklistSnapshot.merged(bundled: local, downloaded: signed)
    }

    /// Returns only manifest entries and verifies that the referenced resource
    /// exists. Old manifests need corrected tier counts once per entry revision;
    /// retain only that small metadata result, not the complete card corpus.
    func mergedEntries() -> [PokemonChecklistSnapshotEntry] {
        installMemoryWarningObserverIfNeeded()
        return mergeEntries(
            bundled: bundledValidEntries(),
            downloaded: mergeEntries(bundled: downloadedValidEntries(), downloaded: signedEntries)
        ).map { entry in
            guard PokemonChecklistReviewedProjection.setIDs.contains(entry.providerID)
                    || PokemonReviewedEnergyCatalog.unnumberedFamilies[entry.providerID] != nil
                    || PokemonFinishMinimumCatalog.aggregateChecklistSources[entry.resource] != nil
                    || entry.standardSlotCount != entry.expandedSlotCount else { return entry }
            if let cached = projectedEntryCache[entry.set.id], cached.source == entry { return cached.projected }
            guard let cards = mergedChecklist(for: entry.set.catalogID) else { return entry }
            let projected = PokemonChecklistReviewedProjection.entry(entry, cards: cards)
            projectedEntryCache[entry.set.id] = (entry, projected)
            return projected
        }
    }

    /// The full checklist's ranks remain independent of a scanner-only registry.
    func bundledSetRanks() -> [String: Int] {
        Dictionary(uniqueKeysWithValues: bundledValidEntries().map { ($0.set.id, $0.set.sortRank) })
    }

    /// Provider ids present in the shipped snapshot. A downloaded overlay may
    /// contain a set that a later signed release withdraws; Browse keeps the
    /// historical/bundled directory visible while hiding that remote-only set.
    func bundledProviderIDs() -> Set<String> {
        Set(bundledValidEntries().map { $0.providerID.lowercased() })
    }

    func signedProviderFingerprints() -> [String: String] {
        Dictionary(signedEntries.compactMap { entry in
            entry.providerFingerprint.map { (entry.providerID.lowercased(), $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Whether the checklist `mergedEntries()` names for this set is intact.
    ///
    /// Deliberately **not** `mergedChecklist(for:) != nil`. The refresh crawl
    /// compares provider fingerprints against the entry the merge serves, and
    /// the merge prefers the downloaded overlay. If a readable bundled copy
    /// were allowed to vouch for a corrupt overlay, the crawl would skip the
    /// set as healthy, the overlay would never be republished, and the app
    /// would quietly serve older bundled data for that set indefinitely.
    /// Only the owning tier's own resource may answer this question.
    func hasMergedChecklist(for setID: CatalogSetID) -> Bool {
        installMemoryWarningObserverIfNeeded()
        let key = setID.id
        guard !unreadableChecklistIDs.contains(key) else { return false }
        if let signedDirectory, let entry = signedEntry(for: key) {
            if case .loaded = cachedChecklist(for: entry, in: signedDirectory, source: .signed) { return true }
            return false
        }
        if let entry = downloadedEntry(for: key) {
            guard case .loaded = cachedChecklist(for: entry, in: root, source: .downloaded) else {
                return false
            }
            return true
        }
        guard let bundledRoot, let entry = bundledEntry(for: key) else { return false }
        guard case .loaded = cachedChecklist(
            for: entry,
            in: bundledRoot,
            source: .bundled
        ) else {
            return false
        }
        return true
    }

    /// Decodes one checklist on demand, for display.
    ///
    /// A downloaded set wins when it is readable; a corrupt overlay falls back
    /// to the bundled set rather than hiding a known-good offline resource. A
    /// reader wants the best data available — deciding whether the *overlay*
    /// needs repairing is `hasMergedChecklist(for:)`'s job, not this one's.
    func mergedChecklist(for setID: CatalogSetID) -> [CatalogCardSummary]? {
        loadedChecklist(for: setID)?.cards
    }

    func search(_ query: String, sets: [CatalogSet], offset: Int, limit: Int,
                yieldBetweenSets: @Sendable () async -> Void = { await Task.yield() }) async throws -> CatalogPage<CatalogCardSummary> {
        var generation = searchGeneration
        var matches: [CatalogCardSummary] = []
        var skipped = 0
        for set in sets {
            await yieldBetweenSets()
            try Task.checkCancellation()
            if generation != searchGeneration {
                // An earlier set in this scope may already have contributed
                // matches or counted toward the page offset.
                guard searchResetGeneration <= generation,
                      !sets.contains(where: { searchPublicationBySet[$0.id, default: 0] > generation })
                else { throw CatalogLookupError.staleCatalog }
                generation = searchGeneration
            }
            let officialCount = (signedEntry(for: set.id) ?? downloadedEntry(for: set.id) ?? bundledEntry(for: set.id))?.officialCount
            let parsed = PokemonChecklistSearchQuery(normalized: query, setCode: set.code, officialCount: officialCount)
            for row in searchRows(for: set.catalogID) {
                guard parsed.matches(name: row.name, number: row.number, canonicalNumber: row.canonicalNumber,
                                     providerID: row.providerID) else { continue }
                guard skipped >= offset else { skipped += 1; continue }
                if matches.count == limit {
                    return .init(items: matches, nextCursor: String(offset + limit))
                }
                matches.append(row.card)
            }
        }
        return .init(items: matches, nextCursor: nil)
    }

    private func searchRows(for setID: CatalogSetID) -> [SearchRow] {
        if let existing = searchRowsBySet[setID.id] { return existing }
        guard let cards = mergedChecklist(for: setID) else { return [] }
        var seen = Set<String>()
        let rows = cards.compactMap { source -> SearchRow? in
            guard seen.insert(source.providerID).inserted else { return nil }
            var identity = source
            identity.masterSetVariant = nil
            identity.isExpandedMasterSetVariant = false
            identity.isSoleSlotForCard = false
            let printedNumber = source.printedCollectorNumber
            return SearchRow(card: identity, name: CardNameSearch.normalize(source.displayName),
                number: printedNumber.map(CardNameSearch.normalize),
                canonicalNumber: printedNumber.map(PokemonChecklistSearchQuery.canonicalNumber),
                providerID: CardNameSearch.normalize(source.providerID))
        }
        searchRowsBySet[setID.id] = rows
        return rows
    }

    /// Pin the read to the registry captured by the caller. The store swaps
    /// its signed files before the coordinator can publish the new registry.
    /// Provider V1 fingerprints can match across different signed finish inputs.
    func loadedChecklist(for setID: CatalogSetID, registry: PokemonCatalogRegistry,
                         requiresExactFingerprint: Bool = false) throws -> LoadedChecklist? {
        let fingerprint = registry.descriptor(forProviderSetID: setID.providerID)?.providerFingerprint
        if signedEntry(for: setID.id) != nil || (registry.checklistInputSHA256 != nil && fingerprint != nil) {
            guard signedRevision == registry.revision,
                  signedDirectory == signedDirectory(revision: registry.revision, digest: registry.checklistInputSHA256)
            else { throw CatalogLookupError.staleCatalog }
        }
        return loadedChecklist(for: setID, providerFingerprint: fingerprint,
            requiresExactFingerprint: requiresExactFingerprint)
    }

    func loadedChecklist(
        for setID: CatalogSetID,
        providerFingerprint: String? = nil,
        requiresExactFingerprint: Bool = false
    ) -> LoadedChecklist? {
        installMemoryWarningObserverIfNeeded()
        let key = setID.id
        guard !unreadableChecklistIDs.contains(key) else { return nil }

        var sources: [(entry: PokemonChecklistSnapshotEntry, source: ChecklistSource, directory: URL)] = []
        if let signedDirectory, let entry = signedEntry(for: key) {
            sources.append((entry, .signed, signedDirectory))
        }
        if let entry = downloadedEntry(for: key) {
            sources.append((entry, .downloaded, root))
        }
        if let bundledRoot, let entry = bundledEntry(for: key) {
            sources.append((entry, .bundled, bundledRoot))
        }
        if let providerFingerprint {
            let exact = sources.filter { $0.entry.providerFingerprint == providerFingerprint }
            // A legacy download may be usable on a cold miss, but must not
            // shadow a bundle that matches the active signed fingerprint.
            let fallback = sources.filter {
                $0.entry.providerFingerprint != providerFingerprint
                    && ($0.source == .bundled || $0.entry.providerFingerprint == nil)
            }
            sources = requiresExactFingerprint ? exact : exact + fallback
        }

        var encounteredUndecodableResource = false
        var encounteredUnreadableResource = false
        for (entry, source, directory) in sources {
            switch cachedChecklist(for: entry, in: directory, source: source) {
            case let .loaded(cards):
                unreadableChecklistIDs.remove(key)
                return LoadedChecklist(entry: entry, source: source, cards: cards)
            case .undecodable:
                encounteredUndecodableResource = true
            case .unreadable:
                encounteredUnreadableResource = true
            }
        }

        // Only a deterministic decode failure, with no transient I/O error
        // anywhere in the lookup, is safe to remember as permanently bad.
        if providerFingerprint == nil, encounteredUndecodableResource, !encounteredUnreadableResource {
            unreadableChecklistIDs.insert(key)
        }
        return nil
    }

    private func downloadedEntry(for setID: String) -> PokemonChecklistSnapshotEntry? {
        downloadedValidEntries()
            .first { $0.set.id == setID }
    }

    private func signedEntry(for setID: String) -> PokemonChecklistSnapshotEntry? {
        signedEntries.first { $0.set.id == setID }
    }

    private func bundledEntry(for setID: String) -> PokemonChecklistSnapshotEntry? {
        bundledValidEntries()
            .first { $0.set.id == setID }
    }

    /// One tier's checklist, cached after applying the bundle's finish rules.
    /// A failed read remains retryable.
    private func cachedChecklist(
        for entry: PokemonChecklistSnapshotEntry,
        in directory: URL,
        source: ChecklistSource
    ) -> ChecklistLoadOutcome {
        #if DEBUG
        // A task-local certificate must neither reuse nor populate the LRU.
        if PokemonFinishCoverage.certifiedForTesting != nil {
            return loadChecklist(for: entry, in: directory, source: source)
        }
        #endif
        let key = source == .signed ? "signed|\(entry.set.id)" : entry.set.id
        let cached = source == .bundled ? bundledChecklistCache[key] : downloadedChecklistCache[key]
        if let cached { return .loaded(cached) }

        let outcome = loadChecklist(for: entry, in: directory, source: source)
        if case let .loaded(cards) = outcome {
            if source == .bundled {
                bundledChecklistCache[key] = cards
            } else {
                downloadedChecklistCache[key] = cards
            }
        }
        return outcome
    }

    /// The active-session refresh uses this timestamp to avoid re-crawling the
    /// provider set directory on every foreground transition. A missing or
    /// unreadable state is intentionally treated as stale.
    func shouldRefresh(
        now: Date = .now,
        interval: TimeInterval = PokemonChecklistStore.refreshInterval
    ) -> Bool {
        installMemoryWarningObserverIfNeeded()
        // A bundled checklist is a valid, complete starting point. Requiring a
        // downloaded manifest here would make an app that has only ever used
        // its shipped snapshot crawl the entire provider directory on every
        // foreground forever, because the refresh itself may legitimately find
        // no changed sets to publish.
        guard !mergedEntries().isEmpty,
              let state = loadRefreshState() else {
            return true
        }
        // A stored timestamp in the future means the device clock moved
        // backwards. That is evidence the state is untrustworthy, never
        // evidence that the catalog is fresh — treating it as fresh would
        // suppress every refresh until wall-clock time caught up.
        if Self.isWithin(interval, of: state.lastSuccessfulAt, at: now) { return false }
        if Self.isWithin(Self.failedRefreshBackoff, of: state.lastAttemptAt, at: now) {
            return false
        }
        return true
    }

    /// Whether the next crawl must start at the beginning of the directory
    /// rather than resuming from its cursor.
    ///
    /// The cursor exists so an interrupted or partly failed crawl does not
    /// restart from zero. It must not become permanent: a set that fails every
    /// time would otherwise hold the cursor at the end of the directory
    /// forever, and no other set would ever be re-checked for changes.
    func needsFullSweep(
        now: Date = .now,
        interval: TimeInterval = PokemonChecklistStore.refreshInterval
    ) -> Bool {
        guard let state = loadRefreshState() else { return true }
        return !Self.isWithin(interval, of: state.lastSweepAt, at: now)
    }

    /// True only when `date` exists, is not in the future, and is younger than
    /// `interval`. Absent and future timestamps are both treated as stale.
    private static func isWithin(
        _ interval: TimeInterval,
        of date: Date?,
        at now: Date
    ) -> Bool {
        guard let date else { return false }
        let age = now.timeIntervalSince(date)
        return age >= 0 && age < interval
    }

    func refreshResumeAfterProviderID() -> String? {
        loadRefreshState()?.resumeAfterProviderID
    }

    func refreshFailedProviderIDs() -> Set<String> {
        Set((loadRefreshState()?.failedProviderIDs ?? []).map { $0.lowercased() })
    }

    /// Progress is durable after each completed provider set. The cursor moves
    /// past failures so a bad provider set cannot force a full retry on every
    /// foreground; failed ids remain recorded for a retry when the crawl next
    /// encounters them.
    ///
    /// Ordinary progress deliberately does not arm the failure backoff. The
    /// crawl is cancelled by every `inactive` scene transition — the app
    /// switcher, Notification Center, an incoming call — and treating "two
    /// sets were fetched before the user swiped up" as a failed attempt would
    /// stall the directory for an hour each time.
    func recordRefreshProgress(
        after providerID: String,
        failed: Bool = false,
        advancesCursor: Bool = true,
        at date: Date = .now
    ) {
        let previous = loadRefreshState()
        var failedIDs = Set(previous?.failedProviderIDs ?? [])
        let normalizedID = providerID.lowercased()
        if failed {
            failedIDs.insert(normalizedID)
        } else {
            failedIDs.remove(normalizedID)
        }
        writeRefreshState(
            PokemonChecklistRefreshState(
                lastSuccessfulAt: previous?.lastSuccessfulAt,
                lastSweepAt: previous?.lastSweepAt,
                lastAttemptAt: failed ? date : previous?.lastAttemptAt,
                resumeAfterProviderID: advancesCursor
                    ? providerID
                    : previous?.resumeAfterProviderID,
                failedProviderIDs: failedIDs.sorted(),
                reconciliationTargets: previous?.reconciliationTargets ?? []
            )
        )
    }

    /// A crawl that reached the end of the directory with nothing outstanding.
    /// Clears the cursor and the failure backoff; the 24-hour interval alone
    /// governs the next crawl.
    func markRefreshSucceeded(at date: Date = .now) {
        writeRefreshState(
            PokemonChecklistRefreshState(
                lastSuccessfulAt: date,
                lastSweepAt: date,
                lastAttemptAt: nil,
                resumeAfterProviderID: nil,
                failedProviderIDs: [],
                reconciliationTargets: loadRefreshState()?.reconciliationTargets ?? []
            )
        )
    }

    /// A new registry revision was activated. The work list changed, so the
    /// cursor and failure set are stale. The 24-hour cadence timestamp is
    /// preserved — a registry activation is not evidence the provider has
    /// changed, and resetting it would trigger an immediate crawl.
    func clearCursorForRegistryActivation() {
        let previous = loadRefreshState()
        writeRefreshState(
            PokemonChecklistRefreshState(
                lastSuccessfulAt: previous?.lastSuccessfulAt,
                // Activation changes the signed desired set, not evidence that
                // the provider directory needs a full crawl.
                lastSweepAt: previous?.lastSweepAt,
                lastAttemptAt: nil,
                resumeAfterProviderID: nil,
                failedProviderIDs: [],
                reconciliationTargets: previous?.reconciliationTargets ?? []
            )
        )
    }

    /// A crawl that reached the end of the directory with sets still failing.
    ///
    /// The cursor and the failed ids are kept, so the next attempt retries only
    /// what is outstanding rather than re-crawling everything an hour later.
    /// `lastSweepAt` is what stops that from being permanent: once it ages past
    /// the refresh interval, `needsFullSweep` sends the crawl back to the start
    /// even though the failures are unresolved.
    func markRefreshSwept(at date: Date = .now) {
        let previous = loadRefreshState()
        writeRefreshState(
            PokemonChecklistRefreshState(
                lastSuccessfulAt: previous?.lastSuccessfulAt,
                lastSweepAt: date,
                lastAttemptAt: date,
                resumeAfterProviderID: previous?.resumeAfterProviderID,
                failedProviderIDs: previous?.failedProviderIDs ?? [],
                reconciliationTargets: previous?.reconciliationTargets ?? []
            )
        )
    }

    /// Records a crawl that could not start — an unreachable or unusable set
    /// directory. There is no per-set evidence to record, so this is the only
    /// thing standing between an outage and one crawl attempt per foreground.
    func markRefreshAttempted(at date: Date = .now) {
        let previous = loadRefreshState()
        writeRefreshState(
            PokemonChecklistRefreshState(
                lastSuccessfulAt: previous?.lastSuccessfulAt,
                lastSweepAt: previous?.lastSweepAt,
                lastAttemptAt: date,
                resumeAfterProviderID: previous?.resumeAfterProviderID,
                failedProviderIDs: previous?.failedProviderIDs ?? [],
                reconciliationTargets: previous?.reconciliationTargets ?? []
            )
        )
    }

    /// Reconciles persisted queue state from the signed desired values and the
    /// local manifest. This is the source of truth after launch, foreground,
    /// crashes, and activation events; an in-memory event is only a prompt.
    func synchronizeReconciliationTargets(
        desiredFingerprints: [String: String],
        at date: Date = .now
    ) -> [PokemonChecklistReconciliationTarget] {
        let previous = loadRefreshState()
        let oldTargets = Dictionary(
            (previous?.reconciliationTargets ?? []).map {
                ($0.providerSetID.lowercased(), $0)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let localEntries = desiredFingerprints.isEmpty ? [] : mergedEntries()
        var targets: [PokemonChecklistReconciliationTarget] = []

        for (rawID, desired) in desiredFingerprints {
            let id = rawID.lowercased()
            let entries = localEntries.filter {
                $0.providerID.caseInsensitiveCompare(id) == .orderedSame
            }
            let localMatches = !entries.isEmpty
                && entries.allSatisfy {
                    $0.providerFingerprint == desired
                        && hasMergedChecklist(for: $0.set.catalogID)
                }
            if localMatches {
                continue
            }

            let prior = oldTargets[id]
            let target: PokemonChecklistReconciliationTarget
            if let prior, prior.desiredFingerprint == desired {
                target = prior
            } else {
                target = PokemonChecklistReconciliationTarget(
                    providerSetID: id,
                    desiredFingerprint: desired,
                    nextAttemptAt: nil,
                    attemptCount: 0
                )
            }
            targets.append(target)
        }

        let sorted = targets.sorted { $0.providerSetID < $1.providerSetID }
        if sorted != (previous?.reconciliationTargets ?? []) {
            writeRefreshState(
                PokemonChecklistRefreshState(
                    lastSuccessfulAt: previous?.lastSuccessfulAt,
                    lastSweepAt: previous?.lastSweepAt,
                    lastAttemptAt: previous?.lastAttemptAt,
                    resumeAfterProviderID: previous?.resumeAfterProviderID,
                    failedProviderIDs: previous?.failedProviderIDs ?? [],
                    reconciliationTargets: sorted
                )
            )
        }
        _ = date // Kept in the API so foreground reconciliation has one clock.
        return sorted
    }

    func dueReconciliationTargets(
        now: Date = .now
    ) -> [PokemonChecklistReconciliationTarget] {
        (loadRefreshState()?.reconciliationTargets ?? [])
            .filter { target in
                guard let nextAttemptAt = target.nextAttemptAt else { return true }
                return nextAttemptAt <= now
            }
            .sorted { $0.providerSetID < $1.providerSetID }
    }

    func reconciliationProviderSetIDs() -> Set<String> {
        Set(
            (loadRefreshState()?.reconciliationTargets ?? [])
                .map { $0.providerSetID.lowercased() }
        )
    }

    func markReconciliationSucceeded(
        providerSetID: String,
        desiredFingerprint: String
    ) {
        let previous = loadRefreshState()
        let remaining = (previous?.reconciliationTargets ?? []).filter {
            !($0.providerSetID.caseInsensitiveCompare(providerSetID) == .orderedSame
                && $0.desiredFingerprint == desiredFingerprint)
        }
        writeRefreshState(
            PokemonChecklistRefreshState(
                lastSuccessfulAt: previous?.lastSuccessfulAt,
                lastSweepAt: previous?.lastSweepAt,
                lastAttemptAt: previous?.lastAttemptAt,
                resumeAfterProviderID: previous?.resumeAfterProviderID,
                failedProviderIDs: previous?.failedProviderIDs ?? [],
                reconciliationTargets: remaining
            )
        )
    }

    func markReconciliationFailure(
        providerSetID: String,
        desiredFingerprint: String,
        at date: Date = .now
    ) {
        let previous = loadRefreshState()
        var targets = previous?.reconciliationTargets ?? []
        let id = providerSetID.lowercased()
        guard let currentTarget = targets.first(where: {
            $0.providerSetID.caseInsensitiveCompare(id) == .orderedSame
        }) else {
            return
        }
        if currentTarget.desiredFingerprint != desiredFingerprint {
            // A newer signed release superseded the work that just failed.
            // Never reinsert an older target over the newer desired value.
            return
        }
        let previousTarget = targets.first {
            $0.providerSetID.caseInsensitiveCompare(id) == .orderedSame
                && $0.desiredFingerprint == desiredFingerprint
        }
        let attemptCount = (previousTarget?.attemptCount ?? 0) + 1
        let delay = min(
            Self.reconciliationMaxBackoff,
            Self.reconciliationInitialBackoff * pow(2, Double(max(attemptCount - 1, 0)))
        )
        let updated = PokemonChecklistReconciliationTarget(
            providerSetID: id,
            desiredFingerprint: desiredFingerprint,
            nextAttemptAt: date.addingTimeInterval(delay),
            attemptCount: attemptCount
        )
        targets.removeAll { $0.providerSetID.caseInsensitiveCompare(id) == .orderedSame }
        targets.append(updated)
        writeRefreshState(
            PokemonChecklistRefreshState(
                lastSuccessfulAt: previous?.lastSuccessfulAt,
                lastSweepAt: previous?.lastSweepAt,
                lastAttemptAt: previous?.lastAttemptAt,
                resumeAfterProviderID: previous?.resumeAfterProviderID,
                failedProviderIDs: previous?.failedProviderIDs ?? [],
                reconciliationTargets: targets.sorted { $0.providerSetID < $1.providerSetID }
            )
        )
    }

    /// Drop decoded checklist values under memory pressure while retaining the
    /// tiny manifests. The next set lookup simply decodes that set again.
    func discardDecodedChecklists() {
        searchRowsBySet.removeAll()
        downloadedChecklistCache = BoundedCache<String, [CatalogCardSummary]>(capacity: 10)
        bundledChecklistCache = BoundedCache<String, [CatalogCardSummary]>(capacity: 10)
        unreadableChecklistIDs.removeAll()
        downloadedSnapshotCache = nil
        bundledSnapshotCache = nil
    }

    private func installMemoryWarningObserverIfNeeded() {
        guard memoryWarningObserver == nil else { return }
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.discardDecodedChecklists() }
        }
    }

    /// Files are written using unique resource names and the manifest is the
    /// final write. A cancellation or malformed response cannot replace the
    /// last manifest because the caller only invokes this after full building.
    func publish(_ snapshot: PokemonChecklistSnapshot) throws {
        try publish(snapshot, mergingExisting: true, removingStaleResources: false)
    }

    /// Replaces a generated snapshot directory exactly. Release generation is
    /// not an incremental refresh: stale resources from an older partial run
    /// must not survive beside the new manifest.
    func replace(_ snapshot: PokemonChecklistSnapshot) throws {
        try publish(snapshot, mergingExisting: false, removingStaleResources: true)
    }

    private nonisolated var signedRoot: URL { root.appendingPathComponent("signed-checklists", isDirectory: true) }

    private nonisolated func signedDirectory(revision: Int, digest: String?) -> URL? {
        guard let digest, digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return signedRoot.appendingPathComponent("\(revision)-\(digest)", isDirectory: true)
    }

    private nonisolated func stagedSignedEntries(for release: PokemonCatalogRelease) -> [PokemonChecklistSnapshotEntry]? {
        guard let directory = signedDirectory(revision: release.revision, digest: release.checklistInputSHA256),
              let manifest = loadManifest(from: directory), !manifest.entries.isEmpty,
              let digests = manifest.resourceSHA256, digests.count == manifest.entries.count,
              Set(digests.keys) == Set(manifest.entries.map(\.resource)) else { return nil }
        let descriptors = Dictionary(release.sets.map { ($0.providerSetID, $0.providerFingerprint) },
                                     uniquingKeysWith: { first, _ in first })
        guard manifest.entries.allSatisfy({ entry in
            guard let fingerprint = descriptors[entry.providerID].flatMap({ $0 }),
                  fingerprint == entry.providerFingerprint,
                  let bytes = try? Data(contentsOf: directory.appendingPathComponent(entry.resource), options: .mappedIfSafe)
            else { return false }
            return digests[entry.resource] == Self.resourceDigest(bytes)
        }) else { return nil }
        return manifest.entries
    }

    nonisolated func stagedSignedMarketMappings(for release: PokemonCatalogRelease) -> [PokemonCatalogMarketMapping]? {
        guard let expectedDigest = release.marketMappingsSHA256 else { return [] }
        guard let directory = signedDirectory(revision: release.revision, digest: release.checklistInputSHA256),
              let data = try? Data(contentsOf: directory.appendingPathComponent(Self.signedMarketMappingsFile), options: .mappedIfSafe),
              let decoded = try? PokemonCatalogJSON.decode([PokemonCatalogMarketMapping].self, from: data),
              !decoded.isEmpty else { return nil }
        let validSetIDs = Set(release.sets.map { $0.providerSetID.lowercased() })
        guard (try? PokemonCatalogReleaseValidator.validateMarketMappings(decoded, validSetIDs: validSetIDs)) != nil,
              let canonical = try? PokemonCatalogMarketMappings.encodeCanonical(decoded),
              canonical == data,
              (try? PokemonCatalogMarketMappings.digest(decoded)) == expectedDigest else {
            return nil
        }
        return decoded
    }


    nonisolated func hasStagedSignedSnapshot(for release: PokemonCatalogRelease) -> Bool {
        stagedSignedEntries(for: release) != nil && stagedSignedMarketMappings(for: release) != nil
    }

    func stageSignedSnapshot(
        _ snapshot: PokemonChecklistSnapshot,
        marketMappings: [PokemonCatalogMarketMapping] = [],
        for release: PokemonCatalogRelease
    ) throws {
        guard let directory = signedDirectory(revision: release.revision, digest: release.checklistInputSHA256), snapshot.manifest.isSupported,
              !snapshot.manifest.entries.isEmpty else { throw PokemonChecklistError.malformedSnapshot }
        let canonicalMappings: Data?
        if let expectedDigest = release.marketMappingsSHA256 {
            guard !marketMappings.isEmpty else { throw PokemonChecklistError.malformedSnapshot }
            let validSetIDs = Set(release.sets.map { $0.providerSetID.lowercased() })
            try PokemonCatalogReleaseValidator.validateMarketMappings(marketMappings, validSetIDs: validSetIDs)
            let data = try PokemonCatalogMarketMappings.encodeCanonical(marketMappings)
            guard (try? PokemonCatalogMarketMappings.digest(marketMappings)) == expectedDigest else {
                throw PokemonChecklistError.malformedSnapshot
            }
            canonicalMappings = data
        } else {
            guard marketMappings.isEmpty else { throw PokemonChecklistError.malformedSnapshot }
            canonicalMappings = nil
        }
        if hasStagedSignedSnapshot(for: release) { return }
        try Task.checkCancellation()
        try writeResources(snapshot, to: directory, manifest: snapshot.manifest,
                           marketMappingsData: canonicalMappings, includeDigests: true)
    }

    func removeStagedRevisions(olderThan revision: Int) {
        let directories = (try? FileManager.default.contentsOfDirectory(at: signedRoot,
            includingPropertiesForKeys: nil)) ?? []
        for directory in directories {
            guard directory != signedDirectory,
                  let first = directory.lastPathComponent.split(separator: "-", maxSplits: 1).first,
                  let storedRevision = Int(first), storedRevision < revision else { continue }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    struct StagedActivation: Sendable {
        let revision: Int
        let directory: URL?
        let entries: [PokemonChecklistSnapshotEntry]
        let marketMappings: [PokemonCatalogMarketMapping]
    }

    nonisolated func prepareSignedActivation(for release: PokemonCatalogRelease) -> StagedActivation? {
        let entries: [PokemonChecklistSnapshotEntry]
        if release.checklistInputSHA256 != nil {
            guard let staged = stagedSignedEntries(for: release) else { return nil }
            entries = staged
        } else {
            entries = []
        }
        guard let mappings = stagedSignedMarketMappings(for: release) else { return nil }
        return StagedActivation(revision: release.revision,
            directory: signedDirectory(revision: release.revision, digest: release.checklistInputSHA256),
            entries: entries, marketMappings: mappings)
    }

    /// The release file is the durable pointer. Publish the resources that were
    /// verified before committing it without reopening their files at this boundary.
    func publishSignedActivation(_ activation: StagedActivation) {
        guard activation.revision >= (signedRevision ?? -1) else { return }
        if signedRevision == activation.revision, signedDirectory == activation.directory,
           signedMarketMappings == activation.marketMappings { return }
        signedDirectory = activation.directory
        signedEntries = activation.entries
        signedMarketMappings = activation.marketMappings
        signedRevision = activation.revision
        projectedEntryCache.removeAll()
        searchGeneration &+= 1
        searchResetGeneration = searchGeneration
        searchPublicationBySet.removeAll()
        discardDecodedChecklists()
    }

    func activateSignedSnapshot(for release: PokemonCatalogRelease) -> Bool {
        guard release.revision >= (signedRevision ?? -1),
              let activation = prepareSignedActivation(for: release) else { return false }
        publishSignedActivation(activation)
        return true
    }

    private nonisolated static func resourceDigest(_ bytes: Data) -> String {
        Data(SHA256.hash(data: bytes)).base64EncodedString()
    }

    private func writeResources(_ snapshot: PokemonChecklistSnapshot, to directory: URL,
                                manifest: PokemonChecklistSnapshotManifest,
                                marketMappingsData: Data? = nil,
                                includeDigests: Bool = false) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var storedManifest = manifest
        var digests: [String: String] = [:]
        for entry in snapshot.manifest.entries {
            guard let cards = snapshot.checklists[entry.set.id] else { throw PokemonChecklistError.malformedSnapshot }
            let file = directory.appendingPathComponent(entry.resource)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = try encoder.encode(cards)
            try bytes.write(to: file, options: .atomic)
            if includeDigests { digests[entry.resource] = Self.resourceDigest(bytes) }
        }
        if let marketMappingsData {
            let mappingsURL = directory.appendingPathComponent(Self.signedMarketMappingsFile)
            try FileManager.default.createDirectory(at: mappingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try marketMappingsData.write(to: mappingsURL, options: .atomic)
        }
        if includeDigests { storedManifest.resourceSHA256 = digests }
        try encoder.encode(storedManifest).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
    }

    private func publish(
        _ snapshot: PokemonChecklistSnapshot,
        mergingExisting: Bool,
        removingStaleResources: Bool
    ) throws {
        guard snapshot.manifest.isSupported,
              !snapshot.manifest.entries.isEmpty else {
            throw PokemonChecklistError.malformedSnapshot
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // A refresh is allowed to publish one set at a time. Always merge that
        // partial overlay with the last valid manifest before writing so a
        // later set failure can never erase earlier progress. The generator
        // opts out because its output must be an exact directory replacement.
        let merged: PokemonChecklistSnapshot?
        if mergingExisting {
            let existingEntries = downloadedValidEntries()
            let entries = mergeEntries(
                bundled: existingEntries,
                downloaded: snapshot.manifest.entries
            )
            merged = PokemonChecklistSnapshot(
                manifest: PokemonChecklistSnapshotManifest(
                    schemaVersion: snapshot.manifest.schemaVersion,
                    rulesVersion: snapshot.manifest.rulesVersion,
                    generatedAt: snapshot.manifest.generatedAt,
                    directoryFingerprint: PokemonMasterSetChecklistBuilder.directoryFingerprint(entries),
                    entries: entries
                ),
                checklists: snapshot.checklists
            )
        } else {
            merged = snapshot
        }
        guard let merged else {
            throw PokemonChecklistError.malformedSnapshot
        }
        let mergedManifest = PokemonChecklistSnapshotManifest(
            schemaVersion: merged.manifest.schemaVersion,
            rulesVersion: merged.manifest.rulesVersion,
            generatedAt: snapshot.manifest.generatedAt,
            directoryFingerprint: PokemonMasterSetChecklistBuilder.directoryFingerprint(
                merged.manifest.entries
            ),
            entries: merged.manifest.entries
        )
        let publishable = PokemonChecklistSnapshot(
            manifest: mergedManifest,
            checklists: merged.checklists
        )

        if removingStaleResources {
            let resourceDirectory = root.appendingPathComponent("sets", isDirectory: true)
            if FileManager.default.fileExists(atPath: resourceDirectory.path) {
                try FileManager.default.removeItem(at: resourceDirectory)
            }
        }

        // Only the incoming overlay needs new resource bytes. Existing
        // resources are already protected by the old manifest and remain in
        // place, which keeps a per-set refresh from rewriting the full catalog.
        try writeResources(snapshot, to: root, manifest: publishable.manifest)
        if !removingStaleResources {
            removeUnreferencedResources(keeping: Set(publishable.manifest.entries.map(\.resource)))
        }
        downloadedSnapshotCache = nil
        downloadedManifestCache = publishable.manifest
        projectedEntryCache.removeAll()
        didLoadDownloadedManifest = true
        downloadedValidEntriesCache = nil
        searchGeneration &+= 1
        if removingStaleResources {
            searchResetGeneration = searchGeneration
            searchPublicationBySet.removeAll()
            searchRowsBySet.removeAll()
        }
        for entry in snapshot.manifest.entries {
            searchPublicationBySet[entry.set.id] = searchGeneration
            downloadedChecklistCache[entry.set.id] = nil
            unreadableChecklistIDs.remove(entry.set.id)
            searchRowsBySet[entry.set.id] = nil
        }
    }

    /// Remove superseded set resources only after the new manifest is durable.
    /// A failed refresh therefore leaves the previous manifest and all of its
    /// files usable, while a successful refresh cannot grow the directory
    /// forever as provider fingerprints change.
    private func removeUnreferencedResources(keeping resources: Set<String>) {
        let resourceDirectory = root.appendingPathComponent("sets", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: resourceDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }

        for file in files where !resources.contains("sets/" + file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func loadSnapshot(from directory: URL, source: ChecklistSource) -> PokemonChecklistSnapshot? {
        guard let manifest = loadManifest(from: directory) else {
            return nil
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var validEntries: [PokemonChecklistSnapshotEntry] = []
        var checklists: [String: [CatalogCardSummary]] = [:]
        let entries = source == .bundled
            ? manifest.entries + reviewedBundleEntries(in: directory, existing: manifest.entries) : manifest.entries
        for entry in entries {
            guard case let .loaded(cards) = loadChecklist(
                for: entry,
                in: directory,
                source: source,
                decoder: decoder
            ) else {
                // One damaged or interrupted resource must not hide the rest of
                // an otherwise useful offline catalog.
                continue
            }
            validEntries.append(PokemonChecklistReviewedProjection.entry(entry, cards: cards))
            checklists[entry.set.id] = cards
        }
        guard !validEntries.isEmpty else { return nil }
        let validManifest = PokemonChecklistSnapshotManifest(
            schemaVersion: manifest.schemaVersion,
            rulesVersion: manifest.rulesVersion,
            generatedAt: manifest.generatedAt,
            directoryFingerprint: manifest.directoryFingerprint,
            entries: validEntries
        )
        return PokemonChecklistSnapshot(manifest: validManifest, checklists: checklists)
    }

    private func downloadedManifest() -> PokemonChecklistSnapshotManifest? {
        guard !didLoadDownloadedManifest else { return downloadedManifestCache }
        didLoadDownloadedManifest = true
        downloadedManifestCache = loadManifest(from: root)
        downloadedValidEntriesCache = nil
        return downloadedManifestCache
    }

    private func bundledManifest() -> PokemonChecklistSnapshotManifest? {
        guard !didLoadBundledManifest, let bundledRoot else {
            return bundledManifestCache
        }
        didLoadBundledManifest = true
        bundledManifestCache = loadManifest(from: bundledRoot)
        bundledValidEntriesCache = nil
        return bundledManifestCache
    }

    private func downloadedValidEntries() -> [PokemonChecklistSnapshotEntry] {
        if let downloadedValidEntriesCache { return downloadedValidEntriesCache }
        let entries = validEntries(from: downloadedManifest(), directory: root)
        downloadedValidEntriesCache = entries
        return entries
    }

    private func bundledValidEntries() -> [PokemonChecklistSnapshotEntry] {
        if let bundledValidEntriesCache { return bundledValidEntriesCache }
        let fileEntries = validEntries(from: bundledManifest(), directory: bundledRoot)
        let entries = fileEntries + (bundledRoot.map { reviewedBundleEntries(in: $0, existing: fileEntries) } ?? [])
        bundledValidEntriesCache = entries
        return entries
    }

    private func reviewedBundleEntries(in directory: URL, existing: [PokemonChecklistSnapshotEntry]) -> [PokemonChecklistSnapshotEntry] {
        let file = directory.appendingPathComponent(PokemonReviewedEnergyCatalog.unnumberedResource)
        var entries = FileManager.default.fileExists(atPath: file.path) ? PokemonReviewedEnergyCatalog.standaloneEntries : []
        if let m26 = PokemonM26Catalog.checklistEntry,
           FileManager.default.fileExists(atPath: directory.deletingLastPathComponent().appendingPathComponent(m26.resource).path) {
            entries.append(m26)
        }
        if let promos = PokemonDeltaReignCatalog.bundledPromoEntry,
           !existing.contains(where: { $0.set.catalogID == promos.set.catalogID }),
           FileManager.default.fileExists(atPath: directory.deletingLastPathComponent().appendingPathComponent(promos.resource).path) {
            entries.append(promos)
        }
        return entries
    }

    private nonisolated func validEntries(
        from manifest: PokemonChecklistSnapshotManifest?,
        directory: URL?
    ) -> [PokemonChecklistSnapshotEntry] {
        guard let manifest, let directory else { return [] }
        return manifest.entries.filter {
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent($0.resource).path
            )
        }
    }

    private func mergeEntries(
        bundled: [PokemonChecklistSnapshotEntry],
        downloaded: [PokemonChecklistSnapshotEntry]
    ) -> [PokemonChecklistSnapshotEntry] {
        var entriesByID: [String: PokemonChecklistSnapshotEntry] = [:]
        var order: [String] = []
        for entry in bundled + downloaded {
            if entriesByID[entry.set.id] == nil { order.append(entry.set.id) }
            entriesByID[entry.set.id] = entry
        }
        return order.compactMap { entriesByID[$0] }
    }

    private nonisolated func loadManifest(from directory: URL) -> PokemonChecklistSnapshotManifest? {
        PokemonChecklistSnapshotManifest.load(from: directory)
    }

    private func loadChecklist(
        for entry: PokemonChecklistSnapshotEntry,
        in directory: URL,
        source: ChecklistSource,
        decoder: JSONDecoder = JSONDecoder()
    ) -> ChecklistLoadOutcome {
        if source == .bundled {
            if entry == PokemonDeltaReignCatalog.bundledPromoEntry {
                return .loaded(PokemonDeltaReignCatalog.projecting([], set: entry.set))
            }
            if let reviewed = PokemonM26Catalog.checklist(for: entry)
                ?? PokemonReviewedEnergyCatalog.standaloneChecklist(for: entry) {
                return .loaded(reviewed)
            }
        }
        let file = directory.appendingPathComponent(entry.resource)
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            return .unreadable
        }
        do {
            let cards = try decoder.decode([CatalogCardSummary].self, from: data)
            if source == .bundled {
                return .loaded(PokemonChecklistReviewedProjection.bundledCards(cards, entry: entry, bytes: data))
            }
            return .loaded(PokemonChecklistReviewedProjection.cards(cards, set: entry.set))
        } catch {
            return .undecodable
        }
    }

    private func loadRefreshState() -> PokemonChecklistRefreshState? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: refreshStateURL) else { return nil }
        return try? decoder.decode(PokemonChecklistRefreshState.self, from: data)
    }

    private func writeRefreshState(_ state: PokemonChecklistRefreshState) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: refreshStateURL, options: .atomic)
    }
}

#if DEBUG
/// Release tooling calls this from a test so the generator uses exactly the
/// same builder as the app. It is excluded from production builds.
enum PokemonChecklistSnapshotGenerator {
    /// Rebuild only ledger-scoped resources through the normal atomic writer.
    /// Keep upstream canonical/probe fingerprints separate: reviewed evidence
    /// changes local slots, not the retained provider input or its signature.
    static func rebuildFinishMinimums(root: URL) async throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(PokemonChecklistSnapshotManifest.self,
            from: Data(contentsOf: root.appendingPathComponent("manifest.json")))
        var checklists: [String: [CatalogCardSummary]] = [:]
        let entries = try manifest.entries.filter { PokemonFinishMinimumCatalog.setIDs.contains($0.providerID) }.map { entry in
            let old = try decoder.decode([CatalogCardSummary].self,
                from: Data(contentsOf: root.appendingPathComponent(entry.resource)))
            let cards = PokemonChecklistReviewedProjection.cards(old)
            checklists[entry.set.id] = cards
            return PokemonChecklistReviewedProjection.entry(entry, cards: cards)
        }
        try await PokemonChecklistStore(root: root, bundle: nil).publish(.init(manifest: .init(
            schemaVersion: manifest.schemaVersion, rulesVersion: manifest.rulesVersion,
            generatedAt: manifest.generatedAt, directoryFingerprint: manifest.directoryFingerprint,
            entries: entries), checklists: checklists))
    }

    /// Offline, bounded regeneration for reviewed card evidence. Retains the
    /// original provider fingerprint (the upstream input has not been crawled)
    /// and republishes only affected set resources through the normal writer.
    static func rebuildReviewedCards(root: URL, cards: [TCGdexCard]) async throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(PokemonChecklistSnapshotManifest.self,
            from: Data(contentsOf: root.appendingPathComponent("manifest.json")))
        var built: [PokemonMasterSetChecklistBuilder.BuiltSet] = []
        for entry in manifest.entries where cards.contains(where: { $0.set.id == entry.providerID }) {
            let old = try decoder.decode([CatalogCardSummary].self,
                from: Data(contentsOf: root.appendingPathComponent(entry.resource)))
            var summaries = old
            for card in cards where card.set.id == entry.providerID {
                guard let base = old.first(where: { $0.providerID == card.id }) else { continue }
                summaries.removeAll { $0.providerID == card.id }
                summaries += PokemonMasterSetDefinition.requiredVariants(for: card).map { slot in
                    var summary = base
                    summary.masterSetVariant = slot.variant
                    summary.isExpandedMasterSetVariant = slot.isExpanded
                    summary.isSoleSlotForCard = slot.isSole
                    return summary
                }
            }
            summaries.sort {
                let order = CollectorNumber.compare($0.collectorNumber, $1.collectorNumber)
                return order == .orderedSame
                    ? ($0.masterSetVariant?.id ?? "") < ($1.masterSetVariant?.id ?? "")
                    : order == .orderedAscending
            }
            built.append(.init(set: entry.set, cards: summaries,
                providerFingerprint: entry.providerFingerprint ?? entry.providerProbeFingerprint,
                providerProbeFingerprint: entry.providerProbeFingerprint, officialCount: entry.officialCount,
                standardSlotCount: summaries.filter { !$0.isExpandedMasterSetVariant }.count,
                expandedSlotCount: summaries.count))
        }
        guard !built.isEmpty else { throw PokemonChecklistError.malformedSnapshot }
        try await PokemonChecklistStore(root: root, bundle: nil).publish(.from(builtSets: built))
    }

    static func generate(
        transport: any PokemonBrowseTransport,
        outputDirectory: URL,
        setIDs: Set<String>? = nil
    ) async throws {
        let rows = try await transport.fetchSetDirectory()
        let baseSets = PokemonMasterSetChecklistBuilder.baseSets(from: rows)
        let normalizedFilter = setIDs?.map { $0.lowercased() }
        let selectedSets = normalizedFilter.map { filter in
            baseSets.filter { filter.contains($0.providerID.lowercased()) }
        } ?? baseSets
        let built = try await buildAll(
            baseSets: selectedSets,
            transport: transport
        )
        let snapshot = PokemonChecklistSnapshot.from(builtSets: built)
        let requiredIDs = normalizedFilter ?? SetCodeMap.definitions.values.map {
            $0.tcgdexSetID.lowercased()
        }
        let builtIDs = Set(built.map { $0.set.providerID.lowercased() })
        let missing = Set(requiredIDs).subtracting(builtIDs)
        guard missing.isEmpty else {
            throw PokemonChecklistError.missingModernSetCoverage(Array(missing))
        }
        let store = PokemonChecklistStore(root: outputDirectory, bundle: nil)
        try await store.replace(snapshot)
    }

    private static func buildAll(
        baseSets: [CatalogSet],
        transport: any PokemonBrowseTransport
    ) async throws -> [PokemonMasterSetChecklistBuilder.BuiltSet] {
        var result: [PokemonMasterSetChecklistBuilder.BuiltSet] = []
        var iterator = baseSets.makeIterator()
        try await withThrowingTaskGroup(of: [PokemonMasterSetChecklistBuilder.BuiltSet].self) { group in
            for _ in 0..<min(3, baseSets.count) {
                guard let set = iterator.next() else { break }
                group.addTask { try await build(set: set, transport: transport) }
            }
            while let value = try await group.next() {
                result.append(contentsOf: value)
                if let set = iterator.next() {
                    group.addTask { try await build(set: set, transport: transport) }
                }
            }
        }
        return result.sorted { $0.set.id < $1.set.id }
    }

    private static func build(
        set: CatalogSet,
        transport: any PokemonBrowseTransport
    ) async throws -> [PokemonMasterSetChecklistBuilder.BuiltSet] {
        let provider = try await transport.fetchSet(id: set.providerID)
        var details: [String: TCGdexCard] = [:]
        var iterator = provider.cards.makeIterator()
        try await withThrowingTaskGroup(of: (String, TCGdexCard).self) { group in
            for _ in 0..<min(8, provider.cards.count) {
                guard let card = iterator.next() else { break }
                group.addTask { (card.id, try await transport.fetchCard(id: card.id)) }
            }
            while let value = try await group.next() {
                details[value.0] = value.1
                if let card = iterator.next() {
                    group.addTask { (card.id, try await transport.fetchCard(id: card.id)) }
                }
            }
        }
        return try PokemonMasterSetChecklistBuilder.build(
            providerSet: provider,
            baseSet: set,
            cardDetails: details
        )
    }

}
#endif
