import Foundation
import os

struct PokemonCatalogRegistry: Sendable {
    let revision: Int
    let descriptors: [PokemonCatalogSetDescriptor]
    let checklistInputSHA256: String?

    private let byPrintedCode: [String: PokemonCatalogSetDescriptor]
    private let byPromoPrefix: [String: PokemonCatalogSetDescriptor]
    private let byProviderSetID: [String: PokemonCatalogSetDescriptor]

    /// A descriptor this binary can interpret. Kept in one place so `init` and
    /// `validate` cannot drift apart about which descriptors are in scope.
    static func isSupported(_ descriptor: PokemonCatalogSetDescriptor) -> Bool {
        descriptor.rulesVersion <= 2 && (descriptor.recognitionKind != .energy || descriptor.rulesVersion >= 2)
    }

    init(release: PokemonCatalogRelease, includingBundledReviewedSets: Bool = false) {
        self.revision = release.revision
        self.checklistInputSHA256 = release.checklistInputSHA256
        var supported = release.sets.filter(Self.isSupported)
        // The reviewed bundle covers M26 while the provider has no set to sign.
        // An explicit signed descriptor can take over its code or set ID.
        if includingBundledReviewedSets, let reviewed = PokemonM26Catalog.descriptor,
           !supported.contains(where: {
               $0.providerSetID.lowercased() == reviewed.providerSetID
                   || $0.printedCode?.uppercased() == PokemonM26Catalog.setCode
                   || $0.printedPrefix?.uppercased() == PokemonM26Catalog.setCode
           }) {
            supported.append(reviewed)
        }
        self.descriptors = supported
        var codes: [String: PokemonCatalogSetDescriptor] = [:]
        var promos: [String: PokemonCatalogSetDescriptor] = [:]
        var providers: [String: PokemonCatalogSetDescriptor] = [:]

        for descriptor in supported {
            providers[descriptor.providerSetID.lowercased()] = descriptor

            switch descriptor.recognitionKind {
            case .expansion:
                if let code = descriptor.printedCode {
                    codes[code.uppercased()] = descriptor
                }
            case .promo, .energy:
                if let prefix = descriptor.printedPrefix {
                    promos[prefix.uppercased()] = descriptor
                }
            case .notScannable:
                break
            }
        }

        self.byPrintedCode = codes
        self.byPromoPrefix = promos
        self.byProviderSetID = providers
    }

    // MARK: - Lookups

    func expansion(forPrintedCode code: String) -> PokemonCatalogSetDescriptor? {
        byPrintedCode[code.uppercased()]
    }

    func promo(forPrefix prefix: String) -> PokemonCatalogSetDescriptor? {
        byPromoPrefix[prefix.uppercased()].flatMap { $0.recognitionKind == .promo ? $0 : nil }
    }

    func descriptor(forProviderSetID id: String) -> PokemonCatalogSetDescriptor? {
        byProviderSetID[id.lowercased()]
    }

    func resolvedCardCacheFingerprint(forProviderSetID id: String) -> String? {
        guard let fingerprint = descriptor(forProviderSetID: id)?.providerFingerprint else { return nil }
        return checklistInputSHA256 ?? fingerprint
    }

    func membershipRecognition(forProviderSetID id: String) -> PokemonCatalogMembershipRecognition? {
        descriptor(forProviderSetID: id)?.membershipRecognition
    }

    var expansionCodes: [String] {
        byPrintedCode.keys.sorted()
    }

    var promoPrefixes: [String] {
        byPromoPrefix.filter { $0.value.recognitionKind == .promo }.keys.sorted()
    }

    // MARK: - Bridge to existing definition types

    func pokemonSetDefinition(forPrintedCode code: String) -> PokemonSetDefinition? {
        guard let d = expansion(forPrintedCode: code),
              let printed = d.printedCode,
              let count = d.officialCount,
              let order = d.releaseOrder else { return nil }
        return PokemonSetDefinition(
            printedCode: printed,
            tcgdexSetID: d.providerSetID,
            officialCount: count,
            releaseIndex: order
        )
    }

    func pokemonPromoSetDefinition(forPrefix prefix: String) -> PokemonPromoSetDefinition? {
        guard let d = promo(forPrefix: prefix),
              d.recognitionKind == .promo,
              let printedPfx = d.printedPrefix,
              let catalogPfx = d.catalogLocalIDPrefix,
              let padWidth = d.localIDPadWidth else { return nil }
        return PokemonPromoSetDefinition(
            printedPrefix: printedPfx,
            tcgdexSetID: d.providerSetID,
            catalogLocalIDPrefix: catalogPfx,
            localIDPadWidth: padWidth
        )
    }

    func printedCode(forProviderSetID id: String) -> String? {
        guard let d = descriptor(forProviderSetID: id) else { return nil }
        switch d.recognitionKind {
        case .expansion: return d.printedCode
        case .promo, .energy: return d.printedPrefix
        case .notScannable:
            let parent = d.parentProviderSetID.flatMap { descriptor(forProviderSetID: $0) }
            return d.printedCode ?? d.printedPrefix ?? parent?.printedCode ?? parent?.printedPrefix
        }
    }

    func releaseOrder(forProviderSetID id: String) -> Int? {
        descriptor(forProviderSetID: id).flatMap(\.releaseOrder)
    }

    func officialCount(forProviderSetID id: String) -> Int? {
        descriptor(forProviderSetID: id)?.officialCount
    }

    func isScanEnabled(forProviderSetID id: String) -> Bool {
        guard let d = descriptor(forProviderSetID: id) else { return false }
        return d.recognitionKind != .notScannable && d.scanEnabled
    }

    /// Returns true only for a set the active release explicitly withdrew from
    /// scanning. Historical Pokémon resolution predates the registry and still
    /// knows about older sets that are not represented by the modern printed-code
    /// seed, so an absent descriptor must not accidentally disable that path.
    func isScanDisabled(forProviderSetID id: String) -> Bool {
        guard let d = descriptor(forProviderSetID: id) else { return false }
        return d.recognitionKind == .notScannable || !d.scanEnabled
    }

    // MARK: - Validation

    struct CollisionError: Error, CustomStringConvertible {
        let field: String
        let value: String
        let first: String
        let second: String
        var description: String {
            "\(field) collision: '\(value)' claimed by '\(first)' and '\(second)'"
        }
    }

    /// Collisions are evaluated only among descriptors this binary will
    /// activate. A descriptor requiring a newer rules version is skipped by
    /// `init`, so letting it reject the release would strand every client on
    /// its old revision over a set it was never going to use — losing all the
    /// other new sets in the same release.
    static func validate(_ release: PokemonCatalogRelease) throws {
        var seenCodes: [String: String] = [:]
        var seenPrefixes: [String: String] = [:]
        var seenProviders: [String: String] = [:]

        for d in release.sets where isSupported(d) {
            let providerKey = d.providerSetID.lowercased()
            if let existing = seenProviders[providerKey] {
                throw CollisionError(field: "providerSetID", value: d.providerSetID,
                                     first: existing, second: d.providerSetID)
            }
            seenProviders[providerKey] = d.providerSetID

            switch d.recognitionKind {
            case .expansion:
                if let code = d.printedCode {
                    let key = code.uppercased()
                    if let existing = seenCodes[key] {
                        throw CollisionError(field: "printedCode", value: code,
                                             first: existing, second: d.providerSetID)
                    }
                    seenCodes[key] = d.providerSetID
                }
            case .promo, .energy:
                if let prefix = d.printedPrefix {
                    let key = prefix.uppercased()
                    if let existing = seenPrefixes[key] {
                        throw CollisionError(field: "printedPrefix", value: prefix,
                                             first: existing, second: d.providerSetID)
                    }
                    seenPrefixes[key] = d.providerSetID
                }
            case .notScannable:
                break
            }
        }

        for (code, codeProvider) in seenCodes {
            if let prefixProvider = seenPrefixes[code] {
                throw CollisionError(field: "cross-namespace", value: code,
                                     first: codeProvider, second: prefixProvider)
            }
        }
    }

    // MARK: - Bundled seed

    static let bundledSeed: PokemonCatalogRegistry = {
        let expansions: [PokemonCatalogSetDescriptor] = SetCodeMap.definitions.values
            .sorted { $0.releaseIndex < $1.releaseIndex }
            .map { def in
                PokemonCatalogSetDescriptor(
                    providerSetID: def.tcgdexSetID,
                    displayName: nil,
                    releaseDate: nil,
                    releaseOrder: def.releaseIndex,
                    recognitionKind: .expansion,
                    printedCode: def.printedCode,
                    officialCount: def.officialCount,
                    printedPrefix: nil,
                    catalogLocalIDPrefix: nil,
                    localIDPadWidth: nil,
                    scanEnabled: true,
                    logoURL: nil,
                    symbolURL: nil,
                    providerFingerprint: nil,
                    rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules
                )
            }

        let promos: [PokemonCatalogSetDescriptor] = PokemonPromoCodeMap.definitions.values
            .sorted { $0.printedPrefix < $1.printedPrefix }
            .map { def in
                PokemonCatalogSetDescriptor(
                    providerSetID: def.tcgdexSetID,
                    displayName: nil,
                    releaseDate: nil,
                    releaseOrder: nil,
                    recognitionKind: .promo,
                    printedCode: nil,
                    officialCount: nil,
                    printedPrefix: def.printedPrefix,
                    catalogLocalIDPrefix: def.catalogLocalIDPrefix,
                    localIDPadWidth: def.localIDPadWidth,
                    scanEnabled: true,
                    logoURL: nil,
                    symbolURL: nil,
                    providerFingerprint: nil,
                    rulesVersion: PokemonChecklistSnapshotVersion.masterSetRules
                )
            }

        // The bundled registry is the scanner's first-launch and offline
        // authority. Classic Collection cards reuse older printed numbers, so
        // omitting their membership here silently turns them into old printings
        // until a signed release has downloaded. A parity test checks these
        // rows against publisher/catalog-input.json. Resolving a chosen card
        // still requires its downloaded checklist or a live provider response.
        let classic = PokemonCatalogSetDescriptor(
            providerSetID: "30th-c",
            displayName: "30th Celebration Classic Collection",
            releaseDate: "2026-09-16",
            releaseOrder: 23,
            recognitionKind: .notScannable,
            printedCode: nil,
            officialCount: nil,
            printedPrefix: nil,
            catalogLocalIDPrefix: nil,
            localIDPadWidth: nil,
            scanEnabled: false,
            logoURL: nil,
            symbolURL: nil,
            parentProviderSetID: "30th",
            membershipRecognition: PokemonCatalogMembershipRecognition(
                members: classicMembers.map { member in
                    .init(
                        providerCardID: "30th-c-\(member.id)",
                        canonicalName: CatalogIdentityNormalization.canonicalText(member.name),
                        printedLocalID: member.number,
                        printedDenominator: member.denominator
                    )
                }
            )
        )

        let release = PokemonCatalogRelease(
            schemaVersion: PokemonCatalogRelease.currentSchemaVersion,
            revision: 0,
            generatedAt: Date(timeIntervalSince1970: 0),
            sets: expansions + promos + [classic, Self.energyDescriptor]
        )
        return PokemonCatalogRegistry(release: release, includingBundledReviewedSets: true)
    }()
}

extension PokemonCatalogRegistry {
    private typealias ReprintMember = (id: String, name: String, number: String, denominator: Int)

    private static let classicMembers: [ReprintMember] = [
        ("001", "Charizard", "4", 102),
        ("002", "Delcatty", "5", 109),
        ("003", "Metagross", "11", 113),
        ("004", "Genesect EX", "11", 101),
        ("005", "Misty", "18", 132),
        ("006", "Dark Tyranitar", "19", 109),
        ("007", "Sneasel", "25", 111),
        ("008", "Pikachu & Zekrom GX", "33", 181),
        ("009", "Greninja BREAK", "41", 122),
        ("010", "Uxie", "43", 146),
        ("011", "Crobat G", "47", 127),
        ("012", "Raikou", "50", 185),
        ("013", "Buzzwole GX", "57", 111),
        ("014", "Pikachu", "58", 102),
        ("015", "Erika's Jigglypuff", "69", 132),
        ("016", "Rayquaza EX", "85", 124),
        ("017", "Solgaleo GX", "89", 149),
        ("018", "Gengar", "94", 102),
        ("019", "Darkrai & Cresselia LEGEND", "99", 102),
        ("020", "Darkrai & Cresselia LEGEND", "100", 102),
        ("021", "N", "101", 101),
        ("022", "Palkia", "106", 106),
        ("023", "M Gardevoir EX", "106", 160),
        ("024", "Shining Celebi", "106", 105),
        ("025", "Scizor ex", "108", 115),
        ("026", "Mew VMAX", "114", 264),
        ("027", "Arceus VSTAR", "123", 172),
        ("028", "Zacian V", "138", 202),
        ("029", "Lugia", "149", 147),
        ("030", "Magikarp", "203", 193)
    ]

    private static let celebrationsMembers: [ReprintMember] = [
        ("CC001", "Blastoise", "2", 102),
        ("CC002", "Charizard", "4", 102),
        ("CC003", "Venusaur", "15", 102),
        ("CC004", "Imposter Professor Oak", "73", 102),
        ("CC005", "Dark Gyarados", "8", 82),
        ("CC006", "Here Comes Team Rocket!", "15", 82),
        ("CC007", "Rocket's Zapdos", "15", 132),
        ("CC009", "Cleffa", "20", 111),
        ("CC010", "Shining Magikarp", "66", 64),
        ("CC011", "Team Magma's Groudon", "9", 95),
        ("CC012", "Rocket's Admin.", "86", 109),
        ("CC013", "Mew ex", "88", 92),
        ("CC014", "Gardevoir ex", "93", 101),
        ("CC015", "Umbreon ☆", "17", 17),
        ("CC016", "Claydol", "15", 106),
        ("CC017", "Luxray GL LV.X", "109", 111),
        ("CC018", "Garchomp C LV.X", "145", 147),
        ("CC019", "Donphan", "107", 123),
        ("CC020", "Reshiram", "113", 114),
        ("CC021", "Zekrom", "114", 114),
        ("CC022", "Mewtwo EX", "54", 99),
        ("CC023", "Xerneas EX", "97", 146),
        ("CC024", "M Rayquaza EX", "76", 108),
        ("CC025", "Tapu Lele GX", "60", 145)
    ]

    /// Signed membership carries folded names for matching (`palkia`). This is
    /// the printed-style name to show for the same card, keyed by provider ID.
    private static let reprintDisplayNames = Dictionary(uniqueKeysWithValues:
        classicMembers.map { ("30th-c-\($0.id)", $0.name) }
            + celebrationsMembers.map { ("cel25cc-\($0.id.lowercased())", $0.name) })

    /// A signed name that disagrees with the reviewed one is shown as signed.
    static func reprintDisplayName(providerID: String, canonicalName: String) -> String {
        guard let name = reprintDisplayNames[providerID.lowercased()],
              CatalogIdentityNormalization.canonicalText(name)
                == CatalogIdentityNormalization.canonicalText(canonicalName) else { return canonicalName }
        return name
    }

    /// Historical reprint products that print each card's original number.
    /// Historical sets are outside the signed catalog's discovery scope, so
    /// these are read only by the historical identity resolver and are never
    /// registry descriptors: Browse, import, pricing and artwork treat the set
    /// exactly as before. A signed descriptor for the same set takes precedence.
    static let historicalMembershipDescriptors = [celebrationsClassicDescriptor]

    /// These 24 Celebrations Classic Collection cards print their original
    /// fractions (Charizard `4/102`), so without membership they resolve as the
    /// vintage originals. Published card images corroborate the reviewed
    /// fractions. Birthday Pikachu prints only `24`; its supplier's `24/53`
    /// field is not physical evidence and is deliberately excluded.
    static let celebrationsClassicDescriptor: PokemonCatalogSetDescriptor = {
        return PokemonCatalogSetDescriptor(
            providerSetID: "cel25cc",
            displayName: "Celebrations Classic Collection",
            releaseDate: "2021-10-08",
            releaseOrder: nil,
            recognitionKind: .notScannable,
            printedCode: "CEL",
            officialCount: nil,
            printedPrefix: nil,
            catalogLocalIDPrefix: nil,
            localIDPadWidth: nil,
            scanEnabled: false,
            logoURL: nil,
            symbolURL: nil,
            parentProviderSetID: "cel25",
            membershipRecognition: PokemonCatalogMembershipRecognition(
                members: celebrationsMembers.map { member in
                    .init(
                        providerCardID: "cel25cc-\(member.id)",
                        canonicalName: CatalogIdentityNormalization.canonicalText(member.name),
                        printedLocalID: member.number,
                        printedDenominator: member.denominator
                    )
                }
            )
        )
    }()

    /// Every enabled Celebrations fraction has a reviewed original with the
    /// same footer. A missing original in a provider response cannot establish
    /// that the reprint is unique; explicit printing selection remains valid.
    static func isReviewedCelebrationsReprint(providerID: String) -> Bool {
        celebrationsClassicDescriptor.membershipRecognition?.members.contains {
            $0.providerCardID.caseInsensitiveCompare(providerID) == .orderedSame
        } ?? false
    }

    /// Every descriptor whose membership the historical resolver consults.
    var membershipDescriptors: [PokemonCatalogSetDescriptor] {
        descriptors.filter { $0.membershipRecognition != nil }
            + Self.historicalMembershipDescriptors.filter {
                descriptor(forProviderSetID: $0.providerSetID) == nil
            }
    }

    /// Historical reprints keep the provider's own numbering (`CC016`), which
    /// Browse, pricing and artwork use. The printed original number is only
    /// scan evidence and is never written into the record.
    func usesProviderNumbering(forMembershipSetID id: String) -> Bool {
        descriptor(forProviderSetID: id) == nil
            && Self.historicalMembershipDescriptors.contains {
                $0.providerSetID.caseInsensitiveCompare(id) == .orderedSame
            }
    }

    /// The code shown for a membership card, including historical reprints.
    func membershipPrintedCode(forProviderSetID id: String) -> String? {
        printedCode(forProviderSetID: id)
            ?? Self.historicalMembershipDescriptors.first {
                $0.providerSetID.caseInsensitiveCompare(id) == .orderedSame
            }?.printedCode
    }
}

extension PokemonCatalogRegistry {
    static let energyDescriptor = PokemonCatalogSetDescriptor(
        providerSetID: "mee", displayName: "Mega Evolution Energy", releaseDate: "2025-09-25",
        releaseOrder: nil, recognitionKind: .energy, printedCode: nil, officialCount: nil,
        printedPrefix: "MEE", catalogLocalIDPrefix: "", localIDPadWidth: 3,
        scanEnabled: true, logoURL: nil, symbolURL: nil, rulesVersion: 2)

    func energyDefinition(forCode code: String) -> PokemonEnergySetDefinition? {
        guard let d = byPromoPrefix[code.uppercased()], d.recognitionKind == .energy,
              let code = d.printedPrefix, let width = d.localIDPadWidth else { return nil }
        return .init(printedCode: code, tcgdexSetID: d.providerSetID, localIDPadWidth: width)
    }
}

// MARK: - Diagnostic counters

enum PokemonCatalogDiagnostics {
    private static let logger = Logger(
        subsystem: "com.scan-stash.TradingCardScanner",
        category: "pokemonCatalog"
    )
    private static let lock = NSLock()
    private static var _displayCodeFallbackCounts: [String: Int] = [:]
    private static var _persistedPlaceholderCodeCounts: [String: Int] = [:]

    static var displayCodeFallbackCounts: [String: Int] {
        lock.withLock { _displayCodeFallbackCounts }
    }

    static var persistedPlaceholderCodeCounts: [String: Int] {
        lock.withLock { _persistedPlaceholderCodeCounts }
    }

    static func recordDisplayCodeFallbacks(providerSetIDs: [String]) {
        let newlyMissing = lock.withLock {
            var newlyMissing: [String] = []
            for id in providerSetIDs {
                let key = id.lowercased()
                if _displayCodeFallbackCounts[key] == nil { newlyMissing.append(key) }
                _displayCodeFallbackCounts[key, default: 0] += 1
            }
            return newlyMissing.sorted()
        }
        guard !newlyMissing.isEmpty else { return }
        // This is directory-building evidence, not a claim about visible or
        // persisted placeholders. Report each missing set once per process.
        logger.info("Set-directory display codes unavailable for \(newlyMissing.count) provider sets: \(newlyMissing.joined(separator: ", "), privacy: .public)")
    }

    static func recordPersistedPlaceholderCode(providerSetID: String) {
        logger.info("Persisted placeholder code for set: \(providerSetID, privacy: .public)")
        lock.withLock { _persistedPlaceholderCodeCounts[providerSetID, default: 0] += 1 }
    }

    #if DEBUG
    static func resetCounters() {
        lock.withLock {
            _displayCodeFallbackCounts.removeAll()
            _persistedPlaceholderCodeCounts.removeAll()
        }
    }
    #endif
}
