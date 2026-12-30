import Foundation

/// One Vision text observation, kept with the geometry Vision reported for it.
/// Bounds are normalized to the active request ROI. String-only parser callers
/// intentionally use `nil`, preserving their established text-only behavior.
struct RecognizedLine: Equatable, Sendable {
    let text: String
    let boundingBox: CGRect?
    /// Vision's normalized confidence for the selected candidate. Parser rules
    /// deliberately do not use this as identity evidence.
    let confidence: Float?
    /// Lower-ranked readings retained for diagnostics and future conservative
    /// character-confusion handling.
    let alternatives: [String]
    /// The observation bounds mapped into the oriented source image in pixels.
    let sourcePixelRect: CGRect?

    init(
        text: String,
        boundingBox: CGRect? = nil,
        confidence: Float? = nil,
        alternatives: [String] = [],
        sourcePixelRect: CGRect? = nil
    ) {
        self.text = ScanText.latinized(text)
        self.boundingBox = boundingBox
        self.confidence = confidence
        self.alternatives = alternatives
        self.sourcePixelRect = sourcePixelRect
    }
}

/// The sole output of game-specific parsing. Modern cards carry a printed
/// identifier; historical Pokémon cards carry a stable, conservative evidence
/// key that must still earn a unique catalog identity (or ask the user).
///
/// `Hashable` because the session catalog caches resolved cards by identifier,
/// which is what lets a second copy of an already-scanned printing skip the
/// network entirely.
/// Transitional typed projection for the existing game adapters. New games use
/// the generic fields directly; they do not add cases to this projection.
struct ScanIdentityField: Hashable, Codable, Sendable {
    let key: String
    let value: String
}

enum ScanIdentityError: Error {
    case invalidNamespace
    case duplicateOrEmptyField
}

struct ScanIdentifier: Hashable, Sendable {
    let game: CardGame
    let namespace: String
    let fields: [ScanIdentityField]
    let displayIdentifier: String
    let suppressionIdentity: String
    /// Pins semantic catalog context independently from OCR vocabulary. A game
    /// module supplies this when catalog membership can change under a number.
    let catalogGeneration: String?

    init(game: CardGame, namespace: String, fields: [ScanIdentityField],
         displayIdentifier: String, suppressionIdentity: String,
         catalogGeneration: String? = nil) throws {
        guard !namespace.isEmpty else { throw ScanIdentityError.invalidNamespace }
        guard fields.allSatisfy({ !$0.key.isEmpty }),
              Set(fields.map(\.key)).count == fields.count else {
            throw ScanIdentityError.duplicateOrEmptyField
        }
        self.game = game
        self.namespace = namespace
        self.fields = fields.sorted { $0.key < $1.key }
        self.displayIdentifier = displayIdentifier
        self.suppressionIdentity = suppressionIdentity
        self.catalogGeneration = catalogGeneration
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.game == rhs.game && lhs.namespace == rhs.namespace && lhs.fields == rhs.fields
            && lhs.catalogGeneration == rhs.catalogGeneration
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(game)
        hasher.combine(namespace)
        hasher.combine(fields)
        hasher.combine(catalogGeneration)
    }

    private init(_ legacy: LegacyScanIdentifier) {
        let namespace: String
        var values: [String: String]
        var suppressionValues: [String: String]?
        switch legacy {
        case let .pokemon(code, number, total, definition):
            namespace = "modern"
            values = ["printedCode": code, "localID": number, "denominator": String(total),
                      "providerSetID": definition.tcgdexSetID,
                      "officialCount": String(definition.officialCount),
                      "releaseIndex": String(definition.releaseIndex)]
        case let .pokemonPromo(prefix, localID, definition):
            namespace = "promo"
            values = ["prefix": prefix, "localID": localID, "providerSetID": definition.tcgdexSetID,
                      "catalogLocalIDPrefix": definition.catalogLocalIDPrefix,
                      "localIDPadWidth": String(definition.localIDPadWidth)]
        case let .pokemonEnergy(code, localID, definition):
            namespace = "energy"
            values = ["printedCode": code, "localID": localID,
                      "providerSetID": definition.tcgdexSetID,
                      "localIDPadWidth": String(definition.localIDPadWidth)]
        case let .pokemonHistorical(evidence):
            namespace = "historical"
            let prefix: String
            switch evidence.number.scheme {
            case .officialSet, .standalone: prefix = ""
            case let .subset(value): prefix = value
            }
            values = ["localID": evidence.number.localID,
                      "denominator": evidence.number.denominator.map(String.init) ?? "", "subsetPrefix": prefix]
            suppressionValues = values
            let titleBytes = try! JSONEncoder().encode(evidence.titleCandidates)
            values["titleReadings"] = String(decoding: titleBytes, as: UTF8.self)
        case let .magic(code, number, language, kind):
            namespace = "card"
            values = ["setCode": code, "collectorNumber": number,
                      "language": language, "contentKind": kind.rawValue]
        case .opaque:
            preconditionFailure("Opaque identities must use the generic initializer")
        }
        let suppression = Self.stableKey(namespace: namespace, values: suppressionValues ?? values)
        try! self.init(game: legacy.game, namespace: namespace,
                       fields: values.map { .init(key: $0.key, value: $0.value) },
                       displayIdentifier: legacy.displayIdentifier, suppressionIdentity: suppression)
    }

    /// Length framing avoids collisions when values contain separator characters.
    private static func stableKey(namespace: String, values: [String: String]) -> String {
        ([namespace] + values.keys.sorted().flatMap { [$0, values[$0]!] })
            .map { "\($0.utf8.count):\($0)" }.joined()
    }

    static func pokemon(setCode: String, cardNumber: String, printedTotal: Int,
                        setDefinition: PokemonSetDefinition) -> Self {
        Self(.pokemon(setCode: setCode, cardNumber: cardNumber,
                      printedTotal: printedTotal, setDefinition: setDefinition))
    }
    static func pokemonPromo(prefix: String, localID: String,
                             setDefinition: PokemonPromoSetDefinition) -> Self {
        Self(.pokemonPromo(prefix: prefix, localID: localID, setDefinition: setDefinition))
    }
    static func pokemonHistorical(_ evidence: PokemonHistoricalScanEvidence) -> Self {
        Self(.pokemonHistorical(evidence))
    }
    static func pokemonEnergy(code: String, localID: String, setDefinition: PokemonEnergySetDefinition) -> Self {
        Self(.pokemonEnergy(code: code, localID: localID, setDefinition: setDefinition))
    }
    static func magic(setCode: String, collectorNumber: String, language: String,
                      contentKind: MagicContentKind = .regular) -> Self {
        Self(.magic(setCode: setCode, collectorNumber: collectorNumber,
                    language: language, contentKind: contentKind))
    }

    /// Adapter bridge retains the original immutable definition context. It will
    /// move with the Pokémon/Magic adapters when their service seams are extracted.
    var legacyIdentity: LegacyScanIdentifier {
        let values = Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0.value) })
        if game == .pokemon, namespace == "energy",
           let code = values["printedCode"], let number = values["localID"],
           let provider = values["providerSetID"], let width = values["localIDPadWidth"].flatMap(Int.init) {
            return .pokemonEnergy(code: code, localID: number,
                setDefinition: .init(printedCode: code, tcgdexSetID: provider, localIDPadWidth: width))
        }
        if game == .pokemon, namespace == "modern",
           let code = values["printedCode"], let number = values["localID"],
           let total = values["denominator"].flatMap(Int.init),
           let provider = values["providerSetID"],
           let count = values["officialCount"].flatMap(Int.init),
           let index = values["releaseIndex"].flatMap(Int.init) {
            return .pokemon(setCode: code, cardNumber: number, printedTotal: total,
                            setDefinition: .init(printedCode: code, tcgdexSetID: provider,
                                                 officialCount: count, releaseIndex: index))
        }
        if game == .pokemon, namespace == "promo",
           let prefix = values["prefix"], let localID = values["localID"],
           let provider = values["providerSetID"], let catalogPrefix = values["catalogLocalIDPrefix"],
           let width = values["localIDPadWidth"].flatMap(Int.init) {
            return .pokemonPromo(prefix: prefix, localID: localID,
                                 setDefinition: .init(printedPrefix: prefix, tcgdexSetID: provider,
                                                      catalogLocalIDPrefix: catalogPrefix, localIDPadWidth: width))
        }
        if game == .pokemon, namespace == "historical",
           let localID = values["localID"], let total = values["denominator"],
           let prefix = values["subsetPrefix"],
           total.isEmpty || Int(total) != nil,
           let number = PokemonPrintedNumberEvidence(
               localID: localID, storedDenominator: Int(total), subsetPrefix: prefix.isEmpty ? nil : prefix),
           let titleText = values["titleReadings"],
           let titles = try? JSONDecoder().decode([String].self, from: Data(titleText.utf8)) {
            return .pokemonHistorical(.init(number: number, titleCandidates: titles))
        }
        if game == .magic, namespace == "card",
           let code = values["setCode"], let number = values["collectorNumber"],
           let language = values["language"],
           let kind = values["contentKind"].flatMap(MagicContentKind.init(rawValue:)) {
            return .magic(setCode: code, collectorNumber: number, language: language, contentKind: kind)
        }
        return .opaque(game: game, display: displayIdentifier)
    }

    var magicContentKind: MagicContentKind { legacyIdentity.magicContentKind }
}

struct ScanIdentifierSnapshot: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let game: CardGame
    let namespace: String
    let fields: [ScanIdentityField]
    let displayIdentifier: String
    let suppressionIdentity: String
    let catalogGeneration: String?

    init(identifier: ScanIdentifier) {
        schemaVersion = 1
        game = identifier.game
        namespace = identifier.namespace
        fields = identifier.fields
        displayIdentifier = identifier.displayIdentifier
        suppressionIdentity = identifier.suppressionIdentity
        catalogGeneration = identifier.catalogGeneration
    }

    func identifier() throws -> ScanIdentifier {
        try ScanIdentifier(game: game, namespace: namespace, fields: fields,
                           displayIdentifier: displayIdentifier, suppressionIdentity: suppressionIdentity,
                           catalogGeneration: catalogGeneration)
    }
}

enum LegacyScanIdentifier: Equatable, Hashable, Sendable {
    case opaque(game: CardGame, display: String)
    case pokemon(setCode: String, cardNumber: String, printedTotal: Int, setDefinition: PokemonSetDefinition)
    /// A Black Star Promo whose printed prefix is the set identity. It is kept
    /// separate from modern expansions because promo cards have no `/total`.
    case pokemonPromo(prefix: String, localID: String, setDefinition: PokemonPromoSetDefinition)
    case pokemonEnergy(code: String, localID: String, setDefinition: PokemonEnergySetDefinition)
    /// A pre-Scarlet & Violet Pokémon card whose printed number is useful
    /// evidence but does not carry a textual expansion code. The evidence stays
    /// separate from catalog identity: it may resolve to exactly one provider
    /// card, several candidates, or none, and only the first case may auto-add.
    case pokemonHistorical(PokemonHistoricalScanEvidence)
    /// - Parameter contentKind: what the printed marker says this is. Part of
    ///   identity, not decoration: `MSH 17` and `T 0017 MSH` are different cards
    ///   — Invisible Woman and a Clue token — and they must never confirm each
    ///   other across frames or share a cache entry.
    case magic(
        setCode: String,
        collectorNumber: String,
        language: String,
        contentKind: MagicContentKind = .regular
    )

    var game: CardGame {
        switch self {
        case .pokemon, .pokemonPromo, .pokemonEnergy, .pokemonHistorical: return .pokemon
        case .magic: return .magic
        case let .opaque(game, _): return game
        }
    }

    var magicContentKind: MagicContentKind {
        switch self {
        case .pokemon, .pokemonPromo, .pokemonEnergy, .pokemonHistorical: return .regular
        case let .magic(_, _, _, contentKind): return contentKind
        case .opaque: return .regular
        }
    }

    /// What the app read off the card, in the card's own terms.
    ///
    /// Shown beside the resolved name so a wrong resolution is visible: seeing
    /// `Token · T 0017 MSH EN` above "Clue" is how the user knows the scanner
    /// understood the marker rather than silently ignoring it.
    var displayIdentifier: String {
        switch self {
        case let .opaque(_, display): return display
        case let .pokemon(setCode, cardNumber, printedTotal, _):
            let unpadded = ScanText.unpaddedPokemonLocalID(cardNumber)
            return "\(setCode) \(unpadded)/\(printedTotal)"
        case let .pokemonPromo(prefix, localID, _):
            let visibleNumber = localID.uppercased().hasPrefix(prefix)
                ? String(localID.dropFirst(prefix.count))
                : localID
            return "\(prefix) \(visibleNumber)"
        case let .pokemonEnergy(code, localID, _): return "\(code) \(localID)"
        case let .pokemonHistorical(evidence):
            return evidence.number.displayIdentifier
        case let .magic(setCode, collectorNumber, _, contentKind):
            switch contentKind {
            case .regular:
                return "\(setCode) \(collectorNumber) EN"
            case .token:
                return "T \(collectorNumber) \(setCode) EN"
            case .artCard:
                return "A \(collectorNumber) \(setCode) EN"
            }
        }
    }
}

/// Keeps confirmation tolerant of an occasional missed OCR frame without allowing
/// an old one-off reading to remain valid indefinitely.
/// What the duplicate latch treats as "the same piece of cardboard".
///
/// Deliberately coarser than `ScanIdentifier` for historical Pokémon, whose
/// identity carries every title observation: one card produces a new identifier
/// the moment OCR picks up one more line of its name, and suppression keyed on
/// that would stop suppressing exactly when the reading gets noisy — which is
/// when duplicates happen. The printed number is the part that does not drift.
///
/// Two different historical cards printed with the same number therefore share a
/// key, and the second has to wait for the first to leave the band. That is the
/// same trade the latch already makes for two identical copies back to back, and
/// it errs the same way: a missed card costs one more pass, a phantom duplicate
/// quietly corrupts a collection.
indirect enum ScanSuppressionKey: Hashable, Sendable {
    case identifier(game: CardGame, key: String)
    case gradedSlab(base: ScanSuppressionKey, slab: String)
}

extension ScanIdentifier {
    var suppressionKey: ScanSuppressionKey {
        .identifier(game: game, key: suppressionIdentity)
    }
}

/// What the camera is looking at: the printed card identity plus the slab
/// label evidence, when the label has earned its own confirmation.
///
/// The catalog still resolves only `identifier`. The slab belongs to the
/// physical-object path that follows resolution, where it affects duplicate
/// suppression, pricing, and collection identity.
/// Positive observations are retained independently from illegibility. Merging
/// is associative, commutative and idempotent, including after persistence.
/// A new encounter starts with absent evidence; retry never clears a conflict.
struct PrintedEditionEvidence: Equatable, Hashable, Sendable, Codable {
    let observed: Set<PhysicalVariant>
    let illegible: Bool
    static let absent = Self(observed: [], illegible: false)
    static let unreadable = Self(observed: [], illegible: true)
    static func observed(_ variant: PhysicalVariant) -> Self { .init(observed: [variant], illegible: false) }
    var isConflict: Bool { observed.count > 1 }
    static func merged(_ values: [Self]) -> Self {
        .init(observed: values.reduce(into: []) { $0.formUnion($1.observed) },
              illegible: values.contains(where: \.illegible))
    }
    private enum CodingKeys: String, CodingKey { case kind, variants, illegible }
    init(observed: Set<PhysicalVariant>, illegible: Bool) { self.observed = observed; self.illegible = illegible }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        let ids = try container.decodeIfPresent([String].self, forKey: .variants) ?? []
        let known = ids.compactMap(PhysicalVariant.named)
        observed = Set(known)
        illegible = (try container.decodeIfPresent(Bool.self, forKey: .illegible) ?? false)
            || ids.count != known.count || !["absent", "evidence"].contains(kind)
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self == .absent ? "absent" : "evidence", forKey: .kind)
        try container.encode(observed.map(\.id).sorted(), forKey: .variants)
        try container.encode(illegible, forKey: .illegible)
    }
}

struct ScanSubject: Equatable, Hashable, Sendable {
    let identifier: ScanIdentifier
    let slab: GradedSlabEvidence?
    /// Title OCR carried by a Pokémon number whose set was inferred from its
    /// denominator. A printed-code read has already supplied stronger set
    /// evidence and leaves this nil.
    let inferredNameReadings: [String]?
    let printedEdition: PrintedEditionEvidence

    init(
        identifier: ScanIdentifier,
        slab: GradedSlabEvidence? = nil,
        inferredNameReadings: [String]? = nil,
        printedEdition: PrintedEditionEvidence = .absent
    ) {
        self.identifier = identifier
        self.slab = slab
        self.inferredNameReadings = inferredNameReadings
        self.printedEdition = printedEdition
    }

    var suppressionKey: ScanSuppressionKey {
        guard let slab else { return identifier.suppressionKey }
        return .gradedSlab(
            base: identifier.suppressionKey,
            slab: slab.suppressionFragment
        )
    }

    func matchesKnownSlabIdentity(of other: ScanSubject) -> Bool {
        guard identifier.suppressionKey == other.identifier.suppressionKey,
              let slab, let otherSlab = other.slab else { return false }
        return slab.matchesKnownIdentity(of: otherSlab)
    }

    var game: CardGame { identifier.game }

    var displayIdentifier: String {
        guard let slab else { return identifier.displayIdentifier }
        return "\(slab.grade.display(company: slab.company)) · \(identifier.displayIdentifier)"
    }
}

struct CandidateConfirmationWindow {
    let matchesRequired: Int
    let windowSize: Int

    private var observations: [ScanSubject?] = []
    private var editionByKey: [ScanSuppressionKey: PrintedEditionEvidence] = [:]

    init(matchesRequired: Int = 2, windowSize: Int = 4) {
        self.matchesRequired = matchesRequired
        self.windowSize = max(windowSize, matchesRequired)
    }

    mutating func observeSubject(_ candidate: ScanSubject?) -> ScanSubject? {
        if let candidate, candidate.printedEdition != .absent {
            editionByKey[candidate.suppressionKey] = .merged([editionByKey[candidate.suppressionKey] ?? .absent, candidate.printedEdition])
        }
        observations.append(candidate)
        if observations.count > windowSize {
            observations.removeFirst(observations.count - windowSize)
        }

        guard let candidate else { return nil }

        let matching = observations.compactMap { $0 }.filter {
            Self.matches($0, candidate)
        }
        guard matching.count >= matchesRequired else { return nil }

        let merged = Self.mergedSubject(candidate, observations: matching)
        let edition = PrintedEditionEvidence.merged([merged.printedEdition, editionByKey[candidate.suppressionKey] ?? .absent])
        reset()
        return ScanSubject(identifier: merged.identifier, slab: merged.slab,
            inferredNameReadings: merged.inferredNameReadings, printedEdition: edition)
    }

    private static func matches(_ lhs: ScanSubject, _ rhs: ScanSubject) -> Bool {
        guard lhs.identifier.catalogGeneration == rhs.identifier.catalogGeneration else { return false }
        if lhs.slab != nil || rhs.slab != nil {
            return lhs.identifier == rhs.identifier && lhs.slab == rhs.slab
                && lhs.inferredNameReadings == rhs.inferredNameReadings
        }
        return lhs.suppressionKey == rhs.suppressionKey
    }

    private static func mergedSubject(
        _ candidate: ScanSubject,
        observations: [ScanSubject]
    ) -> ScanSubject {
        let edition = PrintedEditionEvidence.merged(observations.map(\.printedEdition))
        if let codeRead = observations.first(where: { subject in
            guard subject.inferredNameReadings == nil else { return false }
            if case .pokemon = subject.identifier.legacyIdentity { return true }
            return false
        }) {
            return ScanSubject(identifier: codeRead.identifier, slab: codeRead.slab,
                inferredNameReadings: codeRead.inferredNameReadings, printedEdition: edition)
        }

        var readings: [String] = []
        for subject in observations {
            if let inferred = subject.inferredNameReadings {
                readings.append(contentsOf: inferred)
            }
            if case let .pokemonHistorical(evidence) = subject.identifier.legacyIdentity {
                readings.append(contentsOf: evidence.titleCandidates)
            }
        }
        readings = Array(Set(readings)).sorted()

        switch candidate.identifier.legacyIdentity {
        case let .pokemonHistorical(evidence):
            return ScanSubject(
                identifier: .pokemonHistorical(
                    PokemonHistoricalScanEvidence(
                        number: evidence.number,
                        titleCandidates: readings
                    )
                ),
                slab: candidate.slab, printedEdition: edition
            )
        case .pokemon where candidate.inferredNameReadings != nil:
            return ScanSubject(
                identifier: candidate.identifier,
                slab: candidate.slab,
                inferredNameReadings: readings, printedEdition: edition
            )
        default:
            return ScanSubject(identifier: candidate.identifier, slab: candidate.slab,
                inferredNameReadings: candidate.inferredNameReadings, printedEdition: edition)
        }
    }

    mutating func reset(preservingPrintedEdition: Bool = false) {
        observations.removeAll(keepingCapacity: true)
        if !preservingPrintedEdition { editionByKey.removeAll(keepingCapacity: true) }
    }

    /// Removes only progress for a presentation being deliberately retried.
    /// A retry for an older card must not throw away a different card's partial
    /// confirmation window.
    mutating func discardObservations(matching key: ScanSuppressionKey) {
        observations.removeAll { $0?.suppressionKey == key }
    }
}

/// Historical footer evidence is confirmed before the scanner asks the user to
/// reposition the card. It intentionally cannot produce a `ScanIdentifier`:
/// collector number alone is never identity.
struct HistoricalNumberConfirmationWindow {
    let matchesRequired: Int
    let windowSize: Int

    private var observations: [PokemonPrintedNumberEvidence?] = []

    init(matchesRequired: Int = 2, windowSize: Int = 4) {
        self.matchesRequired = matchesRequired
        self.windowSize = max(windowSize, matchesRequired)
    }

    mutating func observe(
        _ candidate: PokemonPrintedNumberEvidence?
    ) -> PokemonPrintedNumberEvidence? {
        observations.append(candidate)
        if observations.count > windowSize {
            observations.removeFirst(observations.count - windowSize)
        }
        guard let candidate else { return nil }
        guard observations.compactMap({ $0 }).filter({ $0 == candidate }).count >= matchesRequired else {
            return nil
        }
        reset()
        return candidate
    }

    mutating func reset() {
        observations.removeAll(keepingCapacity: true)
    }
}

/// Small pieces both game parsers need. Every one of these runs inside the OCR
/// loop, so nothing here may compile a regular expression per call.
enum ScanText {
    /// Vision sometimes returns a Cyrillic letter that is drawn exactly like a
    /// Latin one (`ОР16`, `ХУ198`). Cards here are English, so read it as Latin.
    static func latinized(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) else { return text }
        return String(text.map { cyrillicLookAlikes[$0] ?? $0 })
    }

    private static let cyrillicLookAlikes = Dictionary(uniqueKeysWithValues: zip(
        "\u{0410}\u{0412}\u{0415}\u{041A}\u{041C}\u{041D}\u{041E}\u{0420}\u{0421}\u{0422}\u{0423}\u{0425}\u{0406}\u{0408}\u{0405}"
            + "\u{0430}\u{0435}\u{043E}\u{0440}\u{0441}\u{0443}\u{0445}\u{0456}\u{0458}\u{0455}",
        "ABEKMHOPCTYXIJS" + "aeopcyxijs"
    ))

    /// Vision confuses O/0 and I/L/1 in the tiny numeric strip. Nothing else.
    static func normalizedInteger(_ text: String) -> Int? {
        Int(text
            .replacingOccurrences(of: "O", with: "0")
            .replacingOccurrences(of: "I", with: "1")
            .replacingOccurrences(of: "L", with: "1"))
    }

    /// One spelling for a printed code whichever way its look-alike glyphs were
    /// read. Two codes with the same shape cannot be told apart, so a caller
    /// may repair a misread only when exactly one known code has that shape.
    static func codeShape(_ text: String) -> String {
        String(text.map { character in
            switch character {
            case "O": return "0"
            case "I", "L": return "1"
            case "S": return "5"
            case "B": return "8"
            case "Z": return "2"
            default: return character
            }
        })
    }

    static func pokemonLocalID(digits: String, suffix: String, minimumDigits: Int = 0) -> String? {
        guard let number = normalizedInteger(digits), number > 0 else { return nil }
        let numeric = minimumDigits > 0
            ? String(format: "%0*d", minimumDigits, number)
            : String(number)
        return numeric + suffix.lowercased()
    }

    static func unpaddedPokemonLocalID(_ localID: String) -> String {
        let digits = localID.prefix { $0.isNumber }
        let suffix = localID.dropFirst(digits.count)
        guard let number = Int(digits) else { return localID }
        return String(number) + suffix
    }

    /// Builds one alternation over a set-code vocabulary instead of running a
    /// separate regular expression per known code. Magic's vocabulary is the
    /// whole modern Scryfall directory, so per-code matching would mean hundreds
    /// of regex passes per OCR line, four times a second.
    static func setCodeRegex(codes: some Collection<String>, boundary: String) -> NSRegularExpression {
        let alternatives = codes
            .sorted()
            .map(NSRegularExpression.escapedPattern(for:))
            .joined(separator: "|")
        guard !alternatives.isEmpty else {
            return try! NSRegularExpression(pattern: "(?!)", options: [])
        }
        return try! NSRegularExpression(
            pattern: "(?<![\(boundary)])(?:\(alternatives))(?![\(boundary)])",
            options: []
        )
    }

    /// Pokémon regulation marks (D–J) and the English language mark can be
    /// glued directly to the printed expansion code. Keep the actual code in
    /// capture group 1 so a mark is never mistaken for part of the set code.
    ///
    /// A digit zero inside a code (`30C`) also matches the letter `O`: Vision
    /// reads the small white-on-black code box as `3OC`. Callers canonicalize
    /// the capture with `pokemonCanonicalSetCode`.
    static func pokemonSetCodeRegex(codes: some Collection<String>) -> NSRegularExpression {
        let alternatives = codes
            .sorted { $0.count == $1.count ? $0 < $1 : $0.count > $1.count }
            .map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: "0", with: "[0O]") }
            .joined(separator: "|")
        guard !alternatives.isEmpty else {
            return try! NSRegularExpression(pattern: "(?!)", options: [])
        }
        return try! NSRegularExpression(
            pattern: "(?<![A-Z])[D-J]?(\(alternatives))(?:EN)?(?![A-Z])",
            options: []
        )
    }

    /// Maps a code captured by `pokemonSetCodeRegex` back to its printed form.
    /// Only a code that prints a digit zero accepts `O` in that position.
    static func pokemonCanonicalSetCode(_ read: String, codes: some Collection<String>) -> String? {
        if codes.contains(read) { return read }
        return codes.first { code in
            code.contains("0") && code.count == read.count
                && zip(code, read).allSatisfy { $0 == $1 || ($0 == "0" && $1 == "O") }
        }
    }

    static func matchedSubstrings(_ regex: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    static func matchedCaptureSubstrings(
        _ regex: NSRegularExpression,
        in text: String,
        group: Int
    ) -> [String] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            guard match.numberOfRanges > group,
                  let captureRange = Range(match.range(at: group), in: text) else { return nil }
            return String(text[captureRange])
        }
    }

    /// Order-preserving de-duplication. The collections here hold two or three
    /// items, so a linear scan beats building a `Set`.
    static func unique<Element: Equatable>(_ values: [Element]) -> [Element] {
        var result: [Element] = []
        for value in values where !result.contains(value) {
            result.append(value)
        }
        return result
    }
}

/// The numbering rule printed on a Pokémon card.
///
/// Ordinary cards use the set's official denominator. Named subsets instead
/// print their own prefix and size (`H11/H32`, `TG01/TG30`, `GG01/GG70`,
/// `RC01/RC25`, `SV1/SV94`), so their denominator must never be compared with a set count.
enum PokemonPrintedNumberScheme: Equatable, Hashable, Sendable {
    case officialSet
    case subset(prefix: String)
    case standalone
}

struct PokemonPrintedNumberEvidence: Equatable, Hashable, Sendable {
    let localID: String
    let denominator: Int?
    let scheme: PokemonPrintedNumberScheme

    init(localID: String, denominator: Int?, scheme: PokemonPrintedNumberScheme) {
        self.localID = localID
        self.denominator = denominator
        self.scheme = scheme
    }

    init?(localID: String, storedDenominator: Int?, subsetPrefix: String?) {
        if let storedDenominator {
            self.init(localID: localID, denominator: storedDenominator,
                scheme: subsetPrefix.map(PokemonPrintedNumberScheme.subset(prefix:)) ?? .officialSet)
        } else {
            guard subsetPrefix == nil, PokemonHistoricalIdentityResolver.standaloneSetID(for: localID) != nil else { return nil }
            self.init(localID: localID, denominator: nil, scheme: .standalone)
        }
    }

    var displayIdentifier: String {
        guard let denominator else { return localID }
        switch scheme {
        case .officialSet:
            return "\(localID)/\(denominator)"
        case let .subset(prefix):
            return "\(localID)/\(prefix)\(denominator)"
        case .standalone:
            return localID
        }
    }
}

/// OCR evidence only. It is deliberately not a catalog identity.
struct PokemonHistoricalScanEvidence: Equatable, Hashable, Sendable {
    let number: PokemonPrintedNumberEvidence
    /// Canonicalized, sorted observations from the title region. Keeping every
    /// observation makes equality conservative across frames: unstable OCR does
    /// not confirm and therefore cannot mutate the collection.
    let titleCandidates: [String]
}

/// Parses the two deliberately separate historical OCR regions: the existing
/// collector-number band and a title-only band above it. No set is selected
/// here; this layer only describes what was printed.
enum PokemonHistoricalScanParser {
    private static let numberRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Z0-9])((?:TG|GG|RC|SV|H)?)\s*([0-9OIL]{1,3})([AB]?)\s*/\s*((?:TG|GG|RC|SV|H)?)\s*([0-9OIL]{1,3})(?![A-Z0-9])"#,
        options: []
    )
    private static let standaloneNumberRegex = try! NSRegularExpression(
        pattern: #"^(AR|SH|RT|SL)\s*([0-9OIL]{1,2})$"#
    )

    static func parse(numberLines: [String], titleLines: [String]) -> ScanIdentifier? {
        guard let number = numberEvidence(in: numberLines) else { return nil }

        return parse(number: number, titleLines: titleLines)
    }

    /// Builds historical evidence after the footer and title have been captured
    /// in two deliberate presentations of the same scan band.
    static func parse(
        number: PokemonPrintedNumberEvidence,
        titleLines: [String],
        excludingFooter footerSignature: Set<String> = []
    ) -> ScanIdentifier? {

        let titles = Array(
            Set(
                titleLines
                    .compactMap(canonicalTitle)
                    .filter { !footerSignature.contains(confusionFold($0)) }
            )
        ).sorted()
        guard !titles.isEmpty else { return nil }
        return .pokemonHistorical(
            PokemonHistoricalScanEvidence(number: number, titleCandidates: titles)
        )
    }

    static func numberEvidence(in lines: [String]) -> PokemonPrintedNumberEvidence? {
        var readings = ScanText.unique(lines.flatMap(numberReadings))
        if readings.count == 2,
           let card = readings.first(where: { celebrationPikachuStamp(of: $0).map(readings.contains) == true }) {
            readings = [card]
        }
        if !readings.isEmpty { return readings.count == 1 ? readings[0] : nil }
        let standalone = ScanText.unique(lines.compactMap(standaloneNumber))
        return standalone.count == 1 ? standalone[0] : nil
    }

    /// 30th Celebration Pikachu Rares (`023/128`–`052/128`) also print their
    /// position in that 30-card run beside the number (`030/128` beside
    /// `08/30`). The badge confirms the card number rather than competing
    /// with it, but only when the two agree exactly.
    private static func celebrationPikachuStamp(of card: PokemonPrintedNumberEvidence) -> PokemonPrintedNumberEvidence? {
        guard card.scheme == .officialSet, card.denominator == 128,
              let number = Int(card.localID), (23...52).contains(number) else { return nil }
        return PokemonPrintedNumberEvidence(localID: String(number - 22), denominator: 30, scheme: .officialSet)
    }

    private static func standaloneNumber(in raw: String) -> PokemonPrintedNumberEvidence? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var localID = text
        if let match = standaloneNumberRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let prefix = Range(match.range(at: 1), in: text), let digits = Range(match.range(at: 2), in: text),
           let number = ScanText.normalizedInteger(String(text[digits])) {
            localID = String(text[prefix]) + String(number)
        }
        return .init(localID: localID, storedDenominator: nil, subsetPrefix: nil)
    }

    private static func numberReadings(in raw: String) -> [PokemonPrintedNumberEvidence] {
        let text = raw.uppercased().replacingOccurrences(of: "\n", with: " ")
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return numberRegex.matches(in: text, options: [], range: range).compactMap { match in
            guard let cardPrefixRange = Range(match.range(at: 1), in: text),
                  let cardRange = Range(match.range(at: 2), in: text),
                  let suffixRange = Range(match.range(at: 3), in: text),
                  let totalPrefixRange = Range(match.range(at: 4), in: text),
                  let totalRange = Range(match.range(at: 5), in: text),
                  let card = ScanText.normalizedInteger(String(text[cardRange])),
                  let total = ScanText.normalizedInteger(String(text[totalRange])),
                  card > 0, total > 0 else { return nil }

            let cardPrefix = String(text[cardPrefixRange])
            let suffix = String(text[suffixRange])
            let totalPrefix = String(text[totalPrefixRange])
            guard totalPrefix.isEmpty || totalPrefix == cardPrefix else { return nil }

            // Shiny Vault prints its prefix on both sides (`SV49/SV94`). A bare
            // `SV` before an ordinary fraction is a modern `SVI` code with its
            // last letter lost, so it keeps the official-set reading it had.
            if cardPrefix.isEmpty || (cardPrefix == "SV" && totalPrefix != "SV") {
                return PokemonPrintedNumberEvidence(
                    localID: String(card) + suffix.lowercased(),
                    denominator: total,
                    scheme: .officialSet
                )
            }
            guard suffix.isEmpty else { return nil }
            return PokemonPrintedNumberEvidence(
                localID: "\(cardPrefix)\(card)",
                denominator: total,
                scheme: .subset(prefix: cardPrefix)
            )
        }
    }

    /// Text that is printed on every card and is therefore never its name.
    ///
    /// The prompt for a card name appears while the camera is still on the
    /// number band, so the first frames of title capture read the furniture
    /// around it: the copyright line, the illustrator credit, the
    /// resistance/weakness row. Accepting those as a name spent the prompt
    /// before the user could move the camera, and filed an unresolved scan for a
    /// card that was never actually presented.
    ///
    /// Matched exactly rather than by containment, because real card names use
    /// these words too — `Basic Lightning Energy` begins with "basic", and
    /// `Pokémon Catcher` contains "pokemon".
    private static let furniture: Set<String> = [
        "resistance", "weakness", "retreat", "retreat cost", "hp", "basic",
        "stage 1", "stage 2", "ability", "pokemon power", "poke power",
        "poke body", "trainer", "supporter", "stadium", "item", "energy"
    ]

    /// Rights holders, which appear only on the copyright line.
    /// `pokemon` is included: the rule needs a year *and* a rights holder, and a
    /// Trainer card named `Pokémon Catcher` carries no year.
    private static let rightsHolders = [
        "nintendo", "creatures", "game freak", "wizards", "pokemon"
    ]

    /// What was already read from the number band, so title capture can tell
    /// that it is still looking at it.
    ///
    /// The prompt for a card name appears while the camera is on the footer, and
    /// EX-era cards print a code there — `GKD-3F0-0SG` sits directly beside
    /// `78/109` on Spinarak. Read as a name it produced three unresolved scans
    /// for a card the user never got to present. Nothing that was just read off
    /// the footer can be the card's name.
    static func footerSignature(from lines: [String]) -> Set<String> {
        Set(lines.compactMap(canonicalTitle).map(confusionFold))
    }

    /// Folds the character pairs Vision confuses in small print, so one reading
    /// of the footer recognises another. The three device readings of that print
    /// code — `gkd 3fo 0sg`, `gkd 3fo osg`, `GKD 3F0 OSG` — differ only here, so
    /// matching the exact string would have rejected one and let two through.
    private static func confusionFold(_ value: String) -> String {
        String(value.lowercased().map { character in
            switch character {
            case "o": return "0"
            case "i", "l": return "1"
            case "s": return "5"
            case "b": return "8"
            default: return character
            }
        })
    }

    /// Complete printed titles shorter than the fragment threshold. The
    /// Supporter `N` (bw3-92, bw3-101, bw5-96, xy10-105, xy10-105a and the
    /// 30th Classic reprint 30th-c-021) and `AZ` (xy4-91, xy4-117) print
    /// nothing else in the title band, so rejecting them as fragments made
    /// those cards impossible to scan. Only these exact whole-observation
    /// readings are retained. `PokemonNameMatcher` still refuses to let one
    /// hide a longer title that OCR read approximately.
    static let reviewedShortTitles: Set<String> = ["n", "az"]

    private static func canonicalTitle(_ raw: String) -> String? {
        let title = CatalogIdentityNormalization.canonicalText(raw)
        guard !title.isEmpty,
              title.count <= 60,
              title.rangeOfCharacter(from: .letters) != nil else { return nil }
        // Two letters is not a name; it is a fragment of one — unless it is
        // one of the reviewed complete titles above.
        guard title.count >= 3 || reviewedShortTitles.contains(title) else { return nil }
        // Energy cards print "ENERGY" in capitals as their whole title; the
        // same word in mixed case is a scrap of rules text.
        let isEnergyHeader = title == PokemonNameMatcher.energyHeader && !raw.contains(where: \.isLowercase)
        guard isEnergyHeader || !furniture.contains(title) else { return nil }
        guard !title.hasPrefix("illus") else { return nil }
        guard !title.hasPrefix("evolves from") else { return nil }
        // The copyright line: a year beside a rights holder. Either alone is not
        // enough — a card may legitimately be named after one.
        let hasYear = title.range(
            of: #"(19|20)\d{2}"#,
            options: .regularExpression
        ) != nil
        if hasYear, rightsHolders.contains(where: title.contains) { return nil }
        return title
    }
}

/// The immutable Pokémon recognition half of a scanner profile.
///
/// A profile owns both the registry snapshot used to build identifiers and the
/// regular expressions used to find those identifiers. The snapshot is carried
/// into every `PokemonSetDefinition` embedded in a `ScanIdentifier`, so a
/// catalog update cannot change the meaning of a candidate that was already
/// dispatched for resolution.
struct PokemonScanProfile: Sendable {
    struct Vocabulary: Equatable, Sendable {
        let expansionCodes: [String]
        let promoPrefixes: [String]
    }

    let registry: PokemonCatalogRegistry
    let vocabulary: Vocabulary

    private let numberRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9])([0-9OIL]{1,3})([AB]?)\s*/\s*([0-9OIL]{1,3})(?![A-Z0-9])"#,
        options: []
    )
    private let setCodeRegex: NSRegularExpression
    private let promoRegex: NSRegularExpression
    private let energyRegex: NSRegularExpression
    private let energyTokenRegex: NSRegularExpression
    private static let energyNumberRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Z0-9/])[0-9OIL]{3}(?![A-Z0-9/])"#)
    private let foreignLanguageRegex: NSRegularExpression
    let inferableDefinitions: [Int: PokemonSetDefinition]

    init(registry: PokemonCatalogRegistry) {
        self.init(registry: registry, knownOfficialCounts: [:])
    }

    init(registry: PokemonCatalogRegistry, knownOfficialCounts: [String: Int]) {
        let expansionCodes = registry.descriptors
            .filter { $0.recognitionKind == .expansion && $0.scanEnabled }
            .compactMap { $0.printedCode?.uppercased() }
            .sorted()
        let promoPrefixes = registry.descriptors
            .filter { $0.recognitionKind == .promo && $0.scanEnabled }
            .compactMap { $0.printedPrefix?.uppercased() }
            .sorted()

        self.registry = registry
        self.vocabulary = Vocabulary(
            expansionCodes: ScanText.unique(expansionCodes),
            promoPrefixes: ScanText.unique(promoPrefixes)
        )
        self.setCodeRegex = ScanText.pokemonSetCodeRegex(codes: expansionCodes)

        let countsByProviderID = Dictionary(
            knownOfficialCounts.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        let ownersByDenominator = Dictionary(
            grouping: countsByProviderID.keys.compactMap { providerID in
                countsByProviderID[providerID].map { (providerID, $0) }
            },
            by: { $0.1 }
        )
        var inferable: [Int: PokemonSetDefinition] = [:]
        for (denominator, owners) in ownersByDenominator where owners.count == 1 {
            guard let descriptor = registry.descriptor(forProviderSetID: owners[0].0),
                  descriptor.recognitionKind == .expansion,
                  descriptor.providerSetID != PokemonM26Catalog.setID,
                  descriptor.scanEnabled,
                  let printedCode = descriptor.printedCode,
                  let definition = registry.pokemonSetDefinition(forPrintedCode: printedCode),
                  definition.officialCount == denominator else { continue }
            inferable[denominator] = definition
        }
        self.inferableDefinitions = inferable

        let promoAlternation = promoPrefixes
            .sorted { $0.count > $1.count }
            // Vision can read the tiny S as 5 (`HGS503`).
            .map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: "S", with: "[S5]") }
            .joined(separator: "|")
        self.promoRegex = try! NSRegularExpression(
            pattern: promoAlternation.isEmpty
                ? "(?!)"
                : #"(?<![A-Z0-9])("# + promoAlternation + #")\s*(?:EN\)?\s*)?([0-9OIL]{2,3})([A-Z]?)(?![A-Z0-9]|\s*/)"#,
            options: []
        )
        let energyCodes = registry.descriptors.filter { $0.recognitionKind == .energy && $0.scanEnabled }
            .compactMap(\.printedPrefix).sorted()
        let energyAlternation = energyCodes.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        self.energyRegex = try! NSRegularExpression(pattern: energyCodes.isEmpty ? "(?!)" :
            #"(?<![A-Z0-9])("# + energyAlternation + #")\s*(?:EN\s*)?([0-9OIL]{3})(?![A-Z0-9]|\s*/)"#)
        self.energyTokenRegex = try! NSRegularExpression(pattern: energyCodes.isEmpty ? "(?!)" :
            #"^(?:(?:"# + energyAlternation + #")(?:\s*EN)?|EN|[0-9OIL]{3})$"#)
        let languagePrefixes = ScanText.unique(expansionCodes + promoPrefixes + energyCodes)
            .sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        self.foreignLanguageRegex = try! NSRegularExpression(pattern: languagePrefixes.isEmpty ? "(?!)" :
            "(?<![A-Z0-9])[D-J]?(?:" + languagePrefixes + ")[\\t ]*[•·]?[\\t ]*(?:FR|DE|ES|IT|PT|JA|JP|KO|KR|ZH|ZHS|ZHT)(?![A-Z])")
    }

    static let bundledSeed = PokemonScanProfile(
        registry: .bundledSeed,
        knownOfficialCounts: [:]
    )

    func inferredIdentifier(from number: PokemonPrintedNumberEvidence) -> ScanIdentifier? {
        guard case .officialSet = number.scheme,
              let denominator = number.denominator,
              PokemonHistoricalIdentityResolver.membershipIdentities(for: number, in: registry).isEmpty,
              let definition = inferableDefinitions[denominator] else { return nil }
        let digits = String(number.localID.prefix { $0.isNumber })
        let suffix = String(number.localID.dropFirst(digits.count))
        guard let localID = ScanText.pokemonLocalID(
            digits: digits,
            suffix: suffix,
            minimumDigits: 3
        ) else { return nil }
        return .pokemon(
            setCode: definition.printedCode,
            cardNumber: localID,
            printedTotal: definition.officialCount,
            setDefinition: definition
        )
    }

    var customWords: [String] {
        ScanText.unique(vocabulary.expansionCodes + vocabulary.promoPrefixes + registry.descriptors
            .filter { $0.recognitionKind == .energy && $0.scanEnabled }.compactMap(\.printedPrefix))
    }

    /// Prefer Vision's individual observations so a code stays paired with the
    /// collector number on the same line. Only fall back to joined text when no
    /// individual line resolves, which handles split observations like "OBF" +
    /// "223/197" without making two visible card identifiers ambiguous.
    func parse(_ recognizedLines: [String]) -> ScanIdentifier? {
        guard case let .identified(subject) = parseOutcome(recognizedLines) else { return nil }
        return subject.identifier
    }

    func parseOutcome(_ recognizedLines: [String]) -> GameRecognitionOutcome {
        parseOutcome(recognizedLines.map { RecognizedLine(text: $0) })
    }

    func parseOutcome(_ lines: [RecognizedLine]) -> GameRecognitionOutcome {
        let recognizedLines = lines.map(\.text)
        if hasForeignLanguageFooter(recognizedLines.joined(separator: " ")) {
            return .rejected(.init(reason: "pokemon-non-english-footer", blocksFallbackRecognition: true))
        }
        let energy = energyCandidates(lines)
        if energy.conflicting { return .ambiguous }
        // Energy observations are never fed to the unrestricted joined-text
        // fallback. Split footers must consist of adjacent, bounded tokens.
        let lineCandidates = recognizedLines.flatMap { candidates(in: $0) } + energy.identifiers
        if !lineCandidates.isEmpty { return .identities(lineCandidates) }
        return .identities(candidates(in: recognizedLines.joined(separator: " ")))
    }

    func parse(_ recognizedText: String) -> ScanIdentifier? {
        uniqueCandidate(in: recognizedText)
    }

    private func uniqueCandidate(in recognizedText: String) -> ScanIdentifier? {
        parse([recognizedText])
    }

    private func energyCandidates(_ lines: [RecognizedLine]) -> (identifiers: [ScanIdentifier], conflicting: Bool) {
        var candidates: [ScanIdentifier] = []
        for start in lines.indices {
            for count in 1...min(3, lines.count - start) {
                let group = Array(lines[start..<(start + count)])
                if count > 1 {
                    guard group.allSatisfy({ line in
                        let text = line.text.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
                        return energyTokenRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                    }) else { continue }
                    let boxes = group.compactMap(\.boundingBox)
                    if !boxes.isEmpty {
                        guard boxes.count == group.count else { continue }
                        let union = boxes.dropFirst().reduce(boxes[0]) { $0.union($1) }
                        guard union.width <= 0.75, union.height <= 0.25 else { continue }
                        guard zip(boxes, boxes.dropFirst()).allSatisfy({ a, b in
                            let gapX = max(0, max(a.minX - b.maxX, b.minX - a.maxX))
                            let gapY = max(0, max(a.minY - b.maxY, b.minY - a.maxY))
                            let height = max(a.height, b.height)
                            return gapX <= height * 3 && gapY <= height * 2
                        }) else { continue }
                    }
                }
                let text = group.map { $0.text.uppercased() }.joined(separator: " ")
                let matches = energyRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
                for match in matches {
                    guard let codeRange = Range(match.range(at: 1), in: text),
                          let numberRange = Range(match.range(at: 2), in: text),
                          let definition = registry.energyDefinition(forCode: String(text[codeRange])),
                          let number = ScanText.pokemonLocalID(digits: String(text[numberRange]), suffix: "", minimumDigits: definition.localIDPadWidth) else { continue }
                    candidates.append(.pokemonEnergy(code: definition.printedCode, localID: number, setDefinition: definition))
                }
            }
        }
        // Additional isolated collector numbers are conflicting evidence, even
        // when one line already contains a complete footer.
        guard !candidates.isEmpty else { return ([], false) }
        let numbers = Set(lines.flatMap { line -> [String] in
            let text = line.text.uppercased()
            return ScanText.matchedSubstrings(Self.energyNumberRegex, in: text).compactMap {
                ScanText.pokemonLocalID(digits: $0, suffix: "", minimumDigits: 3)
            }
        })
        return (ScanText.unique(candidates), !candidates.isEmpty && numbers.count > 1)
    }

    private func candidates(in recognizedText: String) -> [ScanIdentifier] {
        guard !hasForeignLanguageFooter(recognizedText) else { return [] }
        let normalized = recognizedText
            .uppercased()
            .replacingOccurrences(of: "\n", with: " ")

        let promoCandidates = promoMatches(in: normalized)
        let codes = ScanText.unique(ScanText.matchedCaptureSubstrings(setCodeRegex, in: normalized, group: 1)
            .compactMap { ScanText.pokemonCanonicalSetCode($0, codes: vocabulary.expansionCodes) })
        let numbers = numberMatches(in: normalized)

        var candidates: [ScanIdentifier] = promoCandidates

        for code in codes {
            guard let definition = registry.pokemonSetDefinition(forPrintedCode: code),
                  registry.isScanEnabled(forProviderSetID: definition.tcgdexSetID) else { continue }

            for number in numbers where number.total == definition.officialCount {
                if definition.tcgdexSetID == PokemonM26Catalog.setID,
                   PokemonM26Catalog.entry(localID: number.localID) == nil { continue }
                // Collector number zero is never valid. Avoid an unnecessary /000
                // network lookup, but do not impose an arbitrary upper multiplier:
                // some legitimate Pokémon sets have unusually large secret ranges.
                candidates.append(
                    .pokemon(
                        setCode: code,
                        cardNumber: number.localID,
                        printedTotal: number.total,
                        setDefinition: definition
                    )
                )
            }
        }

        return ScanText.unique(candidates)
    }

    private func hasForeignLanguageFooter(_ text: String) -> Bool {
        let normalized = text.uppercased().replacingOccurrences(of: "\n", with: " ")
        return foreignLanguageRegex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) != nil
    }

    private func numberMatches(in text: String) -> [(localID: String, total: Int)] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return numberRegex.matches(in: text, options: [], range: range).compactMap { match in
            guard let cardRange = Range(match.range(at: 1), in: text),
                  let suffixRange = Range(match.range(at: 2), in: text),
                  let totalRange = Range(match.range(at: 3), in: text),
                  let localID = ScanText.pokemonLocalID(
                    digits: String(text[cardRange]),
                    suffix: String(text[suffixRange]),
                    minimumDigits: 3
                  ),
                  let total = ScanText.normalizedInteger(String(text[totalRange])) else {
                return nil
            }
            return (localID, total)
        }
    }

    private func promoMatches(in text: String) -> [ScanIdentifier] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return promoRegex.matches(in: text, options: [], range: range).compactMap { match in
            guard let prefixRange = Range(match.range(at: 1), in: text),
                  let numberRange = Range(match.range(at: 2), in: text),
                  let letterRange = Range(match.range(at: 3), in: text) else { return nil }
            let prefix = text[prefixRange].replacingOccurrences(of: "5", with: "S")
            guard let definition = registry.pokemonPromoSetDefinition(forPrefix: prefix),
                  registry.isScanEnabled(forProviderSetID: definition.tcgdexSetID),
                  let number = ScanText.normalizedInteger(String(text[numberRange])),
                  number > 0 else { return nil }
            let letter = text[letterRange].lowercased()
            let localID = definition.catalogLocalID(number: number) + letter
            guard letter.isEmpty || PokemonPromoCodeMap.letteredLocalIDs.contains(localID) else { return nil }
            return .pokemonPromo(
                prefix: prefix,
                localID: localID,
                setDefinition: definition
            )
        }
    }
}

enum ScanParser {
    /// Compatibility shim for the existing parser tests and non-profile callers.
    /// Production recognition goes through `RecognitionProfile`, which installs
    /// a profile built from the active coordinator registry.
    private static let bundledProfile = PokemonScanProfile.bundledSeed

    static func parsePokemon(_ recognizedLines: [String]) -> ScanIdentifier? {
        bundledProfile.parse(recognizedLines)
    }

    static func parsePokemon(_ recognizedText: String) -> ScanIdentifier? {
        bundledProfile.parse(recognizedText)
    }
}

/// Magic footer parsing.
///
/// The printed footer is one logical thing — collector number, rarity, set code,
/// language — but Vision routinely returns it as two or three separate
/// observations, and which pieces land together varies frame to frame:
///
///     "0218/0269 U"  +  "ECL • EN"
///     "0218"  +  "ECL"  +  "EN"
///     "ECL • 0218 • EN"
///
/// So a footer is read as a *bounded group* of adjacent observations rather than
/// a single line. The group still has to earn the identification: exactly one
/// known set code, an English marker, and a collector number that either sits on
/// a line already carrying the code or the marker, or occupies a line entirely by
/// itself. That last rule is what keeps a copyright year from becoming a card
/// number.
struct MagicScanProfile: Sendable {
    let definitions: [String: MagicSetDefinition]

    /// How many consecutive observations may be treated as one footer. Three
    /// covers every split seen in practice; more would start pulling in unrelated
    /// text from the card body.
    private static let footerWindow = 3

    /// A standalone number in this range is much more likely to be the copyright
    /// year than the collector number. Do not reject every four-digit value:
    /// products such as Secret Lair legitimately use collector numbers above 999.
    /// A number printed with a denominator is exempt because that shape is already
    /// unambiguous.
    private static let plausibleCopyrightYears = 1993...2100

    /// Built once per profile. These used to be compiled inside the per-line
    /// loop, which put two `NSRegularExpression` compiles on every OCR line of
    /// every frame.
    private let setCodeRegex: NSRegularExpression
    private let foilSeparatorRegex: NSRegularExpression
    private static let collectorNumberRegex = try! NSRegularExpression(
        // Keep a one-letter collector suffix attached to the numeric stem. The
        // optional whitespace is intentional: Vision sometimes separates the
        // suffix (`523 B`) even though it is printed as one token (`523b`).
        // The boundary after the suffix prevents this from stealing the first
        // letter of an annotation such as `FFVII`.
        pattern: #"(?<![A-Za-z0-9])([0-9OIL]{1,4}(?:\s*[A-Za-z★])?|★)(?:\s*/\s*([0-9OIL]{1,4}))?(?![A-Za-z0-9])"#,
        options: []
    )
    /// A collector-number line, allowing the rarity letter Magic prints on
    /// either side and an unrelated short print annotation after the number.
    /// Final Fantasy cards, for example, can print `0036 FFVII` above `FIN • EN`.
    /// The parser deliberately discards `FFVII`; only the known set-code match
    /// (`FIN`) participates in identity. A one-letter suffix attached to the
    /// number is retained, including when OCR inserts a space before it.
    /// Group 1 is the leading letter, now **captured** rather than skipped.
    ///
    /// It used to be `(?:[A-Z]\s+)?` — matched and thrown away — which is what
    /// made `T 0017` and `0017` indistinguishable, and why scanning a Clue token
    /// silently added Invisible Woman instead. The letter is either a content
    /// marker (`T`) or a rarity letter, and only the parser can tell which.
    /// This whole-line pattern intentionally remains uppercase-oriented because
    /// `parseOutcome` uppercases OCR text before examination. The inline pattern
    /// is mixed-case defensive because it scans substrings directly; both paths
    /// still canonicalize their captured value to the same provider form.
    private static let strictCollectorNumberRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:([A-Z])\s+)?([0-9OIL]{1,4}(?:\s*[A-Z★])?|★)(?:\s*/\s*([0-9OIL]{1,4}))?(?:\s+[A-Z0-9]{2,6})?(?:\s+[A-Z])?\s*$"#,
        options: []
    )
    /// The same marker when it leads a full footer line, e.g. `T 0017 MSH EN`.
    private static let markerPrefixRegex = try! NSRegularExpression(
        pattern: #"^\s*([A-Z])\s+(?=[0-9OIL★])"#,
        options: []
    )
    private static let splitSetCodeRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Z0-9])((?:[A-Z0-9]{1,4} ){1,3}[A-Z0-9]{1,4})(?=\s*[•·*★]\s*EN(?![A-Z]))"#,
        options: []
    )
    private static let englishMarkerRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Z])EN(?![A-Z])"#,
        options: []
    )
    /// Single-letter rarity markers that may follow a numeric collector number
    /// as a separate OCR token. Other letters are treated as collector-number
    /// suffixes, so `523 B` cannot silently become `523`.
    /// `C` is deliberately absent. In a spaced token it is ambiguous between
    /// common rarity and a real `c` collector suffix (notably art cards), so
    /// retaining it is safer than collapsing it to the numeric prefix.
    private static let unambiguousSeparatedRarityMarkers: Set<Character> = [
        "U", "R", "M", "S", "L", "P"
    ]
    private static let yearShapedSecretLairCollector = try! NSRegularExpression(
        pattern: #"^[URMSLP]\s+[0-9OIL]{4}(?=\s*(?:$|SLD\b))"#
    )

    init(definitions: [MagicSetDefinition]) {
        let keyed = Dictionary(
            definitions.map { ($0.code.uppercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.definitions = keyed
        // Magic codes are alphanumeric (MH3, 40K), so digits are a word boundary
        // here in a way they are not for Pokémon's always-alphabetic codes.
        let setCodeRegex = ScanText.setCodeRegex(codes: keyed.keys, boundary: "A-Z0-9")
        self.setCodeRegex = setCodeRegex
        self.foilSeparatorRegex = try! NSRegularExpression(
            pattern: setCodeRegex.pattern + #"\s*(★)\s*EN(?![A-Z])"#)
    }

    var customWords: [String] {
        definitions.keys.sorted() + ["EN"]
    }

    func parse(_ recognizedLines: [String]) -> ScanIdentifier? {
        parseOutcome(recognizedLines.map { RecognizedLine(text: $0) }).identifier
    }

    /// A readable modern set/language line still establishes the era when
    /// glare hides the collector number. It must not become a title-only
    /// historical lookup for a reprinted name such as Island.
    func hasModernFooterEvidence(_ lines: [RecognizedLine]) -> Bool {
        // These observations are already from the footer ROI. Their bounds
        // are relative to that crop, not the whole card: EN can be near its top.
        let footer = lines.map { joiningSplitSetCode(in: $0.text.uppercased()) }.joined(separator: " ")
        return containsEnglishMarker(in: footer)
            && !ScanText.matchedSubstrings(setCodeRegex, in: footer).isEmpty
    }

    /// Geometry-aware production result. A spatial rejection is kept distinct
    /// from `nothing` so a Magic P/T fraction cannot immediately become a
    /// historical-Pokemon trigger in the same frame.
    func parseOutcome(_ recognizedLines: [RecognizedLine]) -> MagicParseOutcome {
        let normalizedLines = recognizedLines
            .map {
                RecognizedLine(
                    text: joiningSplitSetCode(in: $0.text
                        .uppercased()
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)),
                    boundingBox: $0.boundingBox
                )
            }
            .filter { !$0.text.isEmpty }
        let lines = removingFoilSeparators(from: normalizedLines)
        guard !lines.isEmpty else { return .nothing }

        // Every line is examined once, then windows just combine the results.
        // Re-running the regexes per window would multiply the per-frame cost by
        // the window size for no new information.
        let examined = lines.map(examine)

        var candidates: [ScanIdentifier] = []
        var rejectedCollectorInMagicFooter = false
        for start in examined.indices {
            let limit = min(start + Self.footerWindow, examined.count)
            for stop in (start + 1)...limit {
                let result = identities(in: examined[start..<stop])
                candidates.append(contentsOf: result.identifiers)
                rejectedCollectorInMagicFooter = rejectedCollectorInMagicFooter
                    || result.rejectedCollectorSpatially
            }
        }

        let unique = ScanText.unique(candidates)
        if unique.count == 1 {
            return .identified(unique[0])
        }
        if unique.count > 1 { return .ambiguous }
        return rejectedCollectorInMagicFooter ? .spatiallyRejectedCollector : .nothing
    }

    /// Vision can put a space inside a set code (`M 19 • EN`). The code always
    /// sits directly before the separator and language, so only those pieces
    /// are joined, and only when together they spell a known code.
    private func joiningSplitSetCode(in text: String) -> String {
        guard let match = Self.splitSetCodeRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return text }
        let pieces = text[range].split(separator: " ")
        for count in 1...pieces.count where definitions[pieces.suffix(count).joined()] != nil {
            return text.replacingCharacters(in: range,
                with: (pieces.dropLast(count).map(String.init) + [pieces.suffix(count).joined()]).joined(separator: " "))
        }
        return text
    }

    /// Vision may split `SPM ★ EN` into three observations. Strip only that
    /// separator, before applying the three-observation footer window, so the
    /// actual collector number still fits. Keep every surviving line's bounds.
    private func removingFoilSeparators(from lines: [RecognizedLine]) -> [RecognizedLine] {
        guard lines.contains(where: { $0.text.contains("★") }) else { return lines }
        let text = lines.map(\.text).joined(separator: "\n")
        var offset = 0
        let ranges = lines.map { line -> NSRange in
            let range = NSRange(location: offset, length: line.text.utf16.count)
            offset += range.length + 1
            return range
        }
        var removals: [Int: [NSRange]] = [:]
        for match in foilSeparatorRegex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let indexes = lines.indices.filter { NSIntersectionRange(ranges[$0], match.range).length > 0 }
            let bounds = indexes.compactMap { lines[$0].boundingBox }
            if bounds.count == indexes.count, bounds.count > 1 {
                let height = bounds.map(\.height).max() ?? 0
                let verticalSpread = (bounds.map(\.midY).max() ?? 0) - (bounds.map(\.midY).min() ?? 0)
                // A real collector star above the set/language row is not a
                // finish separator, even if OCR returned it between those lines.
                guard verticalSpread <= height * 0.75,
                      zip(bounds, bounds.dropFirst()).allSatisfy({ $0.minX <= $1.minX }) else { continue }
            }
            let star = match.range(at: 1)
            guard let index = indexes.first(where: { NSIntersectionRange(ranges[$0], star).length > 0 }) else { continue }
            removals[index, default: []].append(NSRange(location: star.location - ranges[index].location, length: star.length))
        }
        return lines.enumerated().compactMap { index, line in
            guard let ranges = removals[index] else { return line }
            let result = NSMutableString(string: line.text)
            for range in ranges.sorted(by: { $0.location > $1.location }) {
                result.replaceCharacters(in: range, with: " ")
            }
            let text = (result as String).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : RecognizedLine(text: text, boundingBox: line.boundingBox)
        }
    }

    /// What one observation contributes to a footer, worked out once.
    private struct ExaminedLine {
        let boundingBox: CGRect?
        let hasEnglishMarker: Bool
        let codes: [String]
        /// Numbers embedded anywhere in the line. Only trusted when the line is
        /// part of the footer proper.
        let inlineNumbers: [CollectorNumberReading]
        /// Set when the whole line is a collector number and nothing else.
        let standaloneNumber: CollectorNumberReading?

        /// A line carrying the set code or the language marker is footer text, so
        /// numbers inside it belong to the footer.
        var isFooterText: Bool { hasEnglishMarker || !codes.isEmpty }
    }

    private struct CollectorNumberReading: Equatable {
        /// Canonical provider-facing collector number. Numeric stems are
        /// unpadded, OCR `O/I/L` confusion is corrected, and a real suffix is
        /// retained (`523b`, `1c`, `★`).
        let collectorNumber: String
        /// Numeric stem used only for denominator and copyright validation.
        /// A standalone star has no numeric stem and is valid only as the
        /// explicitly recognized collector token.
        let numericCard: Int?
        let denominator: Int?
        let hasYearShapedCollectorPrefix: Bool
        /// The printed content marker, when one led the number.
        var marker: MagicPrintedMarker?
        /// Observation-level geometry. If Vision merges several textual pieces,
        /// this is deliberately conservative rather than pretending to be the
        /// exact substring bounds.
        let sourceBounds: CGRect?

        /// Marker included: a token and an ordinary card that happen to share a
        /// number are different readings, and deduplication must not merge them.
        var contentKind: MagicContentKind { marker?.contentKind ?? .regular }
    }

    private func examine(_ line: RecognizedLine) -> ExaminedLine {
        ExaminedLine(
            boundingBox: line.boundingBox,
            hasEnglishMarker: containsEnglishMarker(in: line.text),
            codes: ScanText.matchedSubstrings(setCodeRegex, in: line.text),
            inlineNumbers: collectorNumbers(in: line.text, sourceBounds: line.boundingBox),
            standaloneNumber: strictCollectorNumber(in: line.text, sourceBounds: line.boundingBox)
        )
    }

    private struct WindowResult {
        let identifiers: [ScanIdentifier]
        let rejectedCollectorSpatially: Bool
    }

    private func identities(in window: ArraySlice<ExaminedLine>) -> WindowResult {
        guard window.contains(where: \.hasEnglishMarker) else {
            return WindowResult(identifiers: [], rejectedCollectorSpatially: false)
        }

        // More than one known code in view is two cards, or a coincidence. Either
        // way it is not an identification.
        let codes = ScanText.unique(window.flatMap(\.codes))
        guard codes.count == 1, let definition = definitions[codes[0]] else {
            return WindowResult(identifiers: [], rejectedCollectorSpatially: false)
        }

        // Anchor geometry is deliberately window-local. Frame-wide anchors could
        // associate a number from one visible card with the footer of another.
        let anchors = window.compactMap { line in
            line.isFooterText ? line.boundingBox : nil
        }

        var numbers: [CollectorNumberReading] = []
        for line in window {
            if line.isFooterText {
                numbers.append(contentsOf: line.inlineNumbers)
            } else if let standalone = line.standaloneNumber {
                numbers.append(standalone)
            }
        }

        var rejectedCollectorSpatially = false
        let identifiers: [ScanIdentifier] = ScanText.unique(numbers)
            .filter { number in
                guard isValid(number, for: definition) else { return false }
                guard isSpatiallyAssociated(number, with: anchors) else {
                    rejectedCollectorSpatially = true
                    return false
                }
                return true
            }
            .map {
                ScanIdentifier.magic(
                    setCode: codes[0],
                    collectorNumber: $0.collectorNumber,
                    language: "en",
                    contentKind: $0.contentKind
                )
            }
        return WindowResult(
            identifiers: identifiers,
            rejectedCollectorSpatially: rejectedCollectorSpatially
        )
    }

    /// Reject only substantial rightward detachment. Collector numbers to the
    /// left of, above, or overlapping the footer cluster retain existing behavior.
    /// The allowance scales with the number glyphs rather than a potentially
    /// merged footer/artist observation or the camera ROI.
    private func isSpatiallyAssociated(
        _ number: CollectorNumberReading,
        with anchors: [CGRect]
    ) -> Bool {
        guard let numberBounds = number.sourceBounds, !anchors.isEmpty else {
            return true
        }
        let anchorUnion = anchors.dropFirst().reduce(anchors[0]) { $0.union($1) }
        // Do not scale this allowance with the anchor width. Vision often merges
        // `FIN • EN` with the entire artist credit, producing a very wide anchor
        // box that reaches toward P/T and defeats the separation check.
        let allowedRightwardGap = numberBounds.width * 1.5
        return numberBounds.minX <= anchorUnion.maxX + allowedRightwardGap
    }

    private func containsEnglishMarker(in text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return Self.englishMarkerRegex.firstMatch(in: text, options: [], range: range) != nil
    }

    private func collectorNumbers(in text: String, sourceBounds: CGRect?) -> [CollectorNumberReading] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        // A marker leads the whole line — `T 0017 MSH EN` — so it is read once
        // and applied to the first number found. Later numbers on the same line
        // are not covered by it.
        let lineMarker = Self.markerPrefixRegex
            .firstMatch(in: text, options: [], range: range)
            .flatMap { Range($0.range(at: 1), in: text) }
            .flatMap { MagicPrintedMarker.marker(for: String(text[$0])) }

        return Self.collectorNumberRegex.matches(in: text, options: [], range: range)
            .enumerated()
            .compactMap { index, match in
                return reading(
                    from: match,
                    in: text,
                    sourceBounds: sourceBounds,
                    fallbackMarker: index == 0 ? lineMarker : nil
                )
            }
    }

    private func strictCollectorNumber(in text: String, sourceBounds: CGRect?) -> CollectorNumberReading? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = Self.strictCollectorNumberRegex.firstMatch(in: text, options: [], range: range) else {
            return nil
        }
        return reading(
            from: match,
            in: text,
            sourceBounds: sourceBounds,
            numberGroup: 2,
            markerGroup: 1,
            denominatorGroup: 3
        )
    }

    /// - Parameter numberGroup: which capture group holds the collector number.
    ///   The strict pattern captures the marker first, so its number is group 2;
    ///   the inline pattern has no marker group and keeps the number at 1.
    /// - Parameter denominatorGroup: which capture group holds the denominator.
    private func reading(
        from match: NSTextCheckingResult,
        in text: String,
        sourceBounds: CGRect?,
        numberGroup: Int = 1,
        markerGroup: Int? = nil,
        denominatorGroup: Int = 2,
        fallbackMarker: MagicPrintedMarker? = nil
    ) -> CollectorNumberReading? {
        guard let cardRange = Range(match.range(at: numberGroup), in: text),
              let (collectorNumber, numericCard) = Self.canonicalCollectorNumber(
                String(text[cardRange])
              ) else { return nil }
        var marker = fallbackMarker
        if let markerGroup,
           let range = Range(match.range(at: markerGroup), in: text) {
            // A leading letter that is not a known marker is a rarity letter and
            // is ignored, exactly as before.
            marker = MagicPrintedMarker.marker(for: String(text[range])) ?? marker
        }
        let denominator = Range(match.range(at: denominatorGroup), in: text)
            .flatMap { ScanText.normalizedInteger(String(text[$0])) }
        let hasYearShapedCollectorPrefix = numericCard.map { Self.plausibleCopyrightYears.contains($0) } == true
            && Self.yearShapedSecretLairCollector.firstMatch(in: text,
                range: NSRange(text.startIndex..., in: text))?.range.upperBound == match.range(at: numberGroup).upperBound
        return CollectorNumberReading(
            collectorNumber: collectorNumber,
            numericCard: numericCard,
            denominator: denominator,
            hasYearShapedCollectorPrefix: hasYearShapedCollectorPrefix,
            marker: marker,
            sourceBounds: sourceBounds
        )
    }

    private func isValid(_ number: CollectorNumberReading, for definition: MagicSetDefinition) -> Bool {
        guard let card = number.numericCard else {
            // A star is a real Scryfall collector-number value. It is accepted
            // only as the complete token; a star plus a denominator is not a
            // shape this parser can identify safely.
            return number.collectorNumber == "★" && number.denominator == nil
        }
        guard card > 0 else { return false }

        if let denominator = number.denominator {
            // A denominator is useful independent evidence, but only where
            // Scryfall explicitly supplies a printed size. Do not invent a set
            // size for cards whose physical print run does not expose one.
            if let printedSize = definition.printedSize {
                return denominator == printedSize
            }
            return true
        }

        // A four-digit number with a collector suffix is an identity, not a
        // bare copyright year.
        return !Self.plausibleCopyrightYears.contains(card)
            || number.collectorNumber != String(card)
            || (definition.code == "SLD" && number.hasYearShapedCollectorPrefix)
    }

    private static func canonicalCollectorNumber(_ token: String) -> (String, Int?)? {
        let compact = token.filter { !$0.isWhitespace }
        guard !compact.isEmpty else { return nil }
        if compact == "★" { return ("★", nil) }

        let numericCharacters = Set("0123456789OIL")
        let parts = token.split(whereSeparator: { $0.isWhitespace })
        var numericText: String
        var rawSuffix: String
        var suffixWasSeparated = false

        // Split the whitespace before normalising O/I/L. Otherwise a printed
        // rarity such as `0218 L` is indistinguishable from the OCR reading
        // `0218L`, and L is converted to numeric 1 before the rarity decision.
        if parts.count == 2,
           parts[0].allSatisfy({ numericCharacters.contains($0) }),
           parts[1].count == 1,
           let character = parts[1].first,
           character.isLetter || character == "★" {
            numericText = String(parts[0])
            rawSuffix = String(parts[1])
            suffixWasSeparated = true
        } else {
            numericText = ""
            for character in compact {
                guard numericCharacters.contains(character) else { break }
                numericText.append(character)
            }
            rawSuffix = String(compact.dropFirst(numericText.count))
        }
        guard !numericText.isEmpty,
              let numericCard = ScanText.normalizedInteger(numericText) else {
            return nil
        }

        guard rawSuffix.isEmpty || rawSuffix.count == 1,
              rawSuffix.allSatisfy({ $0.isLetter || $0 == "★" }) else {
            return nil
        }

        // `0218 U` is the established rarity shape. A different separated
        // letter is a collector suffix (`523 B`), and must not be discarded.
        let suffix: String
        if suffixWasSeparated,
           rawSuffix.count == 1,
           let character = rawSuffix.first,
           unambiguousSeparatedRarityMarkers.contains(character) {
            suffix = ""
        } else {
            suffix = rawSuffix.lowercased()
        }
        return (String(numericCard) + suffix, numericCard)
    }
}

enum MagicParseOutcome: Equatable {
    case ambiguous
    case identified(ScanIdentifier)
    /// A known-code + EN footer window contained a textually valid collector
    /// reading that was rejected only because it was substantially to the right.
    case spatiallyRejectedCollector
    case nothing

    var identifier: ScanIdentifier? {
        guard case let .identified(identifier) = self else { return nil }
        return identifier
    }
}
