import Foundation

/// Magic scan resolution. In local authority (PR 4.8) footers, printing
/// families and `historical-live` titles resolve from the local catalog, offline;
/// otherwise live Scryfall answers, with signed token/art child routing.
///
/// The generation stays `providerGeneration` in every mode. A printing keeps its
/// Scryfall ID across catalog revisions, and each step re-reads the current
/// catalog, so a scan that spans an activation still completes: a printing the
/// new revision dropped fails as an invalid choice, not as a stale catalog.
struct MagicCatalogAdapter: GameCatalogAdapter {
    let game = CardGame.magic
    static let providerGeneration = "magic-provider-v1"
    let generation = providerGeneration
    var source = ScryfallService()
    var coordinator: MagicCatalogCoordinator? = nil
    var historicalSnapshot: MagicHistoricalLocalSnapshot? = nil
    var historicalStore: MagicHistoricalLocalStore? = nil
    var historicalSourceContext: String? = nil
    /// Explicit local pilot injection; the production default remains off.
    var historicalEnabled = false
    var historicalNow: @Sendable () -> Date = { .now }
    var resolvedCache: ResolvedMagicCardCache? = nil
    private let historicalFamilies = MagicHistoricalFamilies()

    func prepareLookupIdentifier(_ identifier: ScanIdentifier) throws -> ScanIdentifier {
        guard identifier.game == game,
              identifier.catalogGeneration == nil || identifier.catalogGeneration == generation else { throw CatalogLookupError.staleCatalog }
        switch identifier.namespace {
        case "historical-live":
            _ = try MagicHistoricalLiveEvidence.decode(identifier)
        case "card":
            guard Set(identifier.fields.map(\.key)) == ["setCode", "collectorNumber", "language", "contentKind"],
                  case .magic = identifier.legacyIdentity else { throw CatalogLookupError.invalidAdapterOutcome }
        case "historical":
            let evidence = try MagicHistoricalScanEvidence.decode(identifier)
            guard let snapshot = historicalSnapshot,
                  evidence.profileGeneration == snapshot.generation,
                  evidence.indexGeneration == snapshot.index.generation else { throw CatalogLookupError.staleCatalog }
        default: throw CatalogLookupError.invalidAdapterOutcome
        }
        return try .init(game: identifier.game, namespace: identifier.namespace, fields: identifier.fields,
            displayIdentifier: identifier.displayIdentifier, suppressionIdentity: identifier.suppressionIdentity,
            catalogGeneration: generation)
    }

    func identifierForRetry(_ identifier: ScanIdentifier) throws -> ScanIdentifier {
        try prepareLookupIdentifier(identifier)
    }

    func cachesResolvedLookup(for identifier: ScanIdentifier) -> Bool {
        guard case let .magic(_, _, _, kind) = identifier.legacyIdentity else { return true }
        // Ordinary printings already have a shared, expiring cache. An outage
        // fallback must earn a fresh lookup when the provider comes back.
        return kind != .regular
    }

    func lookup(_ identifier: ScanIdentifier) async throws -> CatalogLookupOutcome {
        let prepared = try prepareLookupIdentifier(identifier)
        if prepared.namespace == "historical-live" { return try await liveHistoricalLookup(prepared) }
        if prepared.namespace == "historical" { return try await historicalLookup(prepared) }
        let local = await localCatalog()
        let localFamilies = await local?.printingFamilies
        if let family = try MagicPrintingFamily.matching(prepared, in: localFamilies) {
            return try await modernPrintingChoices(family, identifier: prepared, local: local)
        }
        guard case let .magic(setCode, collectorNumber, language, contentKind) = prepared.legacyIdentity else {
            throw CatalogLookupError.invalidAdapterOutcome
        }
        if let local {
            return .resolved(try await localResolution(local, setCode: setCode, collectorNumber: collectorNumber,
                language: language, contentKind: contentKind))
        }
        return .resolved(try await resolution(setCode: setCode, collectorNumber: collectorNumber,
            language: language, contentKind: contentKind))
    }

    /// The catalog scan answers from in local authority, or nil where live
    /// Scryfall answers as before: legacy-live, shadow, or a seed that failed to load.
    private func localCatalog() async -> MagicCatalogV2? {
        guard let coordinator, coordinator.usesLocalAuthority else { return nil }
        return await coordinator.localAuthorityCatalog()
    }

    func resolve(_ candidate: PhysicalPrintingCandidate, for identifier: ScanIdentifier) async throws -> CardCatalog.CatalogResolution {
        let prepared = try prepareLookupIdentifier(identifier)
        if identifier.namespace == "historical-live" {
            let evidence = try MagicHistoricalLiveEvidence.decode(prepared)
            guard evidence.englishConfirmed else { throw CatalogLookupError.invalidPrintingChoice }
            let family: [ScryfallCard]
            if let presented = await historicalFamilies.presented(for: evidence) {
                family = presented
            } else {
                family = try await liveHistoricalFamily(evidence)
            }
            guard let member = family.first(where: { $0.id == candidate.id }),
                  candidate == liveHistoricalCandidate(member, evidence: evidence) else { throw CatalogLookupError.invalidPrintingChoice }
            // The local row is the printing; its price comes from the price store.
            var card = member
            if await localCatalog() == nil { card = try await source.fetchCard(id: member.id, ignoringCache: true) }
            guard Self.validHistoricalCard(card, evidence: evidence, now: historicalNow()),
                  Self.sameHistoricalPrinting(card, member) else { throw ScryfallError.identityMismatch }
            try Task.checkCancellation()
            return .init(.init(legacy: .magic(card), canonicalCardID: card.oracleID))
        }
        let local = await localCatalog()
        let localFamilies = await local?.printingFamilies
        if let family = try MagicPrintingFamily.matching(prepared, in: localFamilies) {
            guard let member = family.members.first(where: { $0.id == candidate.id }),
                  candidate.game == .magic, candidate.language == "en", candidate.catalogGeneration == generation,
                  candidate.canonicalCardID == family.oracleID, candidate.printedIdentifier == member.collectorNumber,
                  candidate.distributionLabel == member.label else { throw CatalogLookupError.invalidPrintingChoice }
            let card: ScryfallCard
            if let local {
                guard let row = try await local.card(id: member.id, inSet: member.setCode) else {
                    throw CatalogLookupError.catalogIncomplete(nil)
                }
                card = row
            } else {
                card = try await source.fetchCard(id: member.id, ignoringCache: true)
            }
            try validate(card, as: member, in: family)
            try Task.checkCancellation()
            return .init(.init(legacy: .magic(card), canonicalCardID: family.oracleID))
        }
        guard identifier.namespace == "historical" else { throw CatalogLookupError.invalidPrintingChoice }
        let evidence = try MagicHistoricalScanEvidence.decode(prepared)
        let query = try await historicalQuery(prepared)
        guard evidence.permitsEnglishAcquisition,
              let record = query.eligiblePhaseOneRecords.first(where: { $0.printingID == candidate.id }),
              candidate == historicalCandidate(record, evidence: evidence),
              candidate.catalogGeneration == generation else { throw CatalogLookupError.invalidPrintingChoice }
        return try await hydrateHistorical(record, identifier: prepared, automatic: false)
    }

    private func modernPrintingChoices(_ family: MagicPrintingFamily, identifier: ScanIdentifier,
                                       local: MagicCatalogV2?) async throws -> CatalogLookupOutcome {
        var cards: [ScryfallCard] = []
        if let local {
            for member in family.members {
                if let card = try await local.card(id: member.id, inSet: member.setCode) { cards.append(card) }
            }
        } else {
            cards = try await source.fetchCards(identifiers: family.members.map { .init(id: $0.id) })
        }
        let byID = Dictionary(grouping: cards, by: \.id)
        guard cards.count == family.members.count, let name = cards.first?.name else {
            throw CatalogLookupError.catalogIncomplete(nil)
        }
        let candidates = try family.members.map { member in
            guard let matches = byID[member.id], matches.count == 1, let card = matches.first else {
                throw CatalogLookupError.catalogIncomplete(nil)
            }
            try validate(card, as: member, in: family)
            let reverseImage = member.useReverse == true && (card.cardFaces?.count ?? 0) > 1
                ? card.cardFaces?.last?.imageURIs : nil
            return PhysicalPrintingCandidate(id: card.id, game: .magic, canonicalCardID: family.oracleID,
                language: card.language, catalogGeneration: generation, name: card.name,
                printedIdentifier: card.collectorNumber, releaseLabel: card.setName,
                distributionLabel: member.label, releaseDate: card.releaseDate,
                thumbnailURL: reverseImage?.normal ?? reverseImage?.small ?? card.thumbnailImageURL,
                distinctionLabels: [card.setCode.uppercased(), card.collectorNumber])
        }
        try Task.checkCancellation()
        return .needsPrintingChoice(canonical: .init(id: family.oracleID, game: .magic, name: name,
            printedIdentifier: identifier.displayIdentifier, language: "en"), candidates: candidates)
    }

    private func validate(_ card: ScryfallCard, as member: MagicPrintingFamily.Member, in family: MagicPrintingFamily) throws {
        guard card.object == "card", card.id == member.id, card.oracleID == family.oracleID,
              card.setCode == member.setCode, card.collectorNumber == member.collectorNumber,
              card.language == "en", !card.digital, card.games?.contains("paper") == true,
              card.oversized == false, let finishes = card.finishes, !finishes.isEmpty,
              Set(finishes).count == finishes.count, Set(finishes).isSubset(of: ["nonfoil", "foil", "etched"]) else {
            throw ScryfallError.identityMismatch
        }
        try source.validateSupported(card)
    }

    func lookupPrintingChoices(_ identifier: ScanIdentifier) async throws -> CatalogLookupOutcome? {
        if identifier.namespace == "historical-live" { return try await liveHistoricalLookup(prepareLookupIdentifier(identifier)) }
        guard identifier.namespace == "historical" else { return nil }
        return try await historicalLookup(prepareLookupIdentifier(identifier), allowsAutomatic: false)
    }

    func acceptsCompletion(for identifier: ScanIdentifier, fromGeneration: String) -> Bool {
        guard fromGeneration == generation, (try? prepareLookupIdentifier(identifier)) != nil else { return false }
        return true
    }

    func validateLookupContext(_ identifier: ScanIdentifier) async throws {
        if identifier.namespace == "historical-live" { _ = try prepareLookupIdentifier(identifier); return }
        guard identifier.namespace == "historical" else { return }
        _ = try await historicalQuery(identifier)
    }

    func validateAcquisition(_ identifier: ScanIdentifier, printingID: String, automatic: Bool) async throws {
        if identifier.namespace == "historical-live" {
            _ = try await currentHistoricalPrinting(identifier, printingID: printingID, automatic: automatic)
            return
        }
        guard identifier.namespace == "historical" else { return }
        let evidence = try MagicHistoricalScanEvidence.decode(identifier)
        let query = try await historicalQuery(identifier)
        guard evidence.permitsEnglishAcquisition,
              query.eligiblePhaseOneRecords.contains(where: { $0.printingID == printingID }) else {
            throw CatalogLookupError.invalidPrintingChoice
        }
        if automatic {
            guard query.universeIsCurrent, query.matchingRecords.count == 1 else { throw CatalogLookupError.catalogIncomplete(nil) }
            guard try await source.hasCurrentHistoricalUniverse(title: evidence.title,
                collectorNumber: evidence.collectorNumber, expectedIDs: Set(query.matchingRecords.map(\.printingID))) else {
                throw CatalogLookupError.catalogIncomplete(nil)
            }
            // The bounded provider request may overlap expiry or activation.
            let rechecked = try await historicalQuery(identifier)
            guard rechecked.universeIsCurrent else { throw CatalogLookupError.catalogIncomplete(nil) }
        }
    }

    func validateAcquisition(_ identifier: ScanIdentifier, resolvedCard: IdentifiedCard, automatic: Bool) async throws {
        guard identifier.namespace == "historical-live" else {
            return try await validateAcquisition(identifier, printingID: resolvedCard.physicalPrintingID, automatic: automatic)
        }
        let current = try await currentHistoricalPrinting(identifier, printingID: resolvedCard.physicalPrintingID, automatic: automatic)
        guard case let .magic(selected) = resolvedCard.legacyIdentity,
              Self.sameHistoricalPrinting(current, selected) else { throw CatalogLookupError.invalidPrintingChoice }
    }

    private func currentHistoricalPrinting(_ identifier: ScanIdentifier, printingID: String, automatic: Bool) async throws -> ScryfallCard {
        let evidence = try MagicHistoricalLiveEvidence.decode(prepareLookupIdentifier(identifier))
        guard !automatic, evidence.englishConfirmed else { throw CatalogLookupError.invalidPrintingChoice }
        do {
            guard let member = try await liveHistoricalFamily(evidence).first(where: { $0.id == printingID }) else {
                throw CatalogLookupError.invalidPrintingChoice
            }
            return member
        } catch ScryfallError.cardNotFound {
            throw CatalogLookupError.invalidPrintingChoice
        }
    }

    private static func sameHistoricalPrinting(_ card: ScryfallCard, _ member: ScryfallCard) -> Bool {
        card.id == member.id && card.oracleID == member.oracleID && card.setID == member.setID
            && card.setCode == member.setCode && card.collectorNumber == member.collectorNumber
            && card.name == member.name && card.layout == member.layout && card.releasedAt == member.releasedAt
            && Set(card.finishes ?? []) == Set(member.finishes ?? [])
            && card.magicTreatmentEvidence == member.magicTreatmentEvidence
    }

    private func historicalQuery(_ identifier: ScanIdentifier) async throws -> MagicHistoricalIndexSnapshot.Query {
        _ = try prepareLookupIdentifier(identifier)
        guard historicalEnabled, let snapshot = historicalSnapshot else { throw CatalogLookupError.catalogIncomplete(nil) }
        if let historicalStore, !(await historicalStore.isCurrent(snapshot.generation)) { throw CatalogLookupError.staleCatalog }
        let evidence = try MagicHistoricalScanEvidence.decode(identifier)
        guard evidence.denominator == 143 else { throw CatalogLookupError.invalidAdapterOutcome }
        return try snapshot.index.query(title: evidence.title, collectorNumber: evidence.collectorNumber,
            profiles: snapshot.profiles, currentSourceContext: historicalSourceContext, now: historicalNow())
    }

    static let supportedHistoricalLayouts: Set<String> = ["normal", "split", "flip", "transform", "leveler"]
    /// `historical-live` covers printings released before this day, the start of the modern footer.
    static let historicalCutoff = "2014-07-18"

    static func validHistoricalCard(_ card: ScryfallCard, evidence: MagicHistoricalLiveEvidence, now: Date) -> Bool {
        let names = [card.name] + (card.cardFaces ?? []).compactMap(\.name)
        guard card.object == "card", UUID(uuidString: card.id) != nil,
              card.oracleID.flatMap(UUID.init(uuidString:)) != nil,
              card.setID.flatMap(UUID.init(uuidString:)) != nil, !card.setCode.isEmpty,
              card.language == "en", !card.digital, card.games?.contains("paper") == true, card.oversized == false,
              let layout = card.layout, supportedHistoricalLayouts.contains(layout),
              let day = card.releasedAt, day < historicalCutoff, let date = FlexibleDate.parse(day), date <= now,
              names.contains(where: { MagicHistoricalTitleVocabulary.normalizedTitle($0) == MagicHistoricalTitleVocabulary.normalizedTitle(evidence.title) }),
              let finishes = card.finishes, !finishes.isEmpty, Set(finishes).count == finishes.count,
              finishes.allSatisfy({ ["nonfoil", "foil", "etched"].contains($0) }) else { return false }
        return true
    }

    /// The live search's filters (`lang:en game:paper date<2014-07-18`) hold for
    /// the local catalog by construction, so the same checks below apply. Local
    /// authority has no search deadline or page and result caps.
    private func liveHistoricalFamily(_ evidence: MagicHistoricalLiveEvidence) async throws -> [ScryfallCard] {
        let all: [ScryfallCard]
        if let local = await localCatalog() {
            all = try await local.cards(named: evidence.title, releasedBefore: Self.historicalCutoff)
            // As the live search answers a title with no printing.
            guard !all.isEmpty else { throw ScryfallError.cardNotFound }
        } else {
            all = try await source.historicalPrintings(title: evidence.title)
        }
        var eligible: [ScryfallCard] = []
        for card in all {
            guard let layout = card.layout, let oversized = card.oversized else { throw CatalogLookupError.catalogIncomplete(nil) }
            // Explicitly unsupported objects can be omitted. Malformed ordinary
            // printings cannot silently disappear from a supposedly complete list.
            guard Self.supportedHistoricalLayouts.contains(layout), !oversized else { continue }
            guard Self.validHistoricalCard(card, evidence: evidence, now: historicalNow()) else {
                throw CatalogLookupError.catalogIncomplete(nil)
            }
            eligible.append(card)
        }
        guard !eligible.isEmpty else { throw CatalogLookupError.catalogIncomplete(nil) }
        return eligible.sorted {
            let a = $0.collectorNumber.lowercased() == evidence.collectorNumber?.lowercased()
            let b = $1.collectorNumber.lowercased() == evidence.collectorNumber?.lowercased()
            if a != b { return a }
            return ($0.releasedAt ?? "", $0.setCode, $0.collectorNumber, $0.id) < ($1.releasedAt ?? "", $1.setCode, $1.collectorNumber, $1.id)
        }
    }

    private func liveHistoricalLookup(_ identifier: ScanIdentifier) async throws -> CatalogLookupOutcome {
        let evidence = try MagicHistoricalLiveEvidence.decode(identifier)
        let family = try await liveHistoricalFamily(evidence)
        try Task.checkCancellation()
        await historicalFamilies.store(family, for: evidence)
        let groupID = Set(family.compactMap(\.oracleID)).count == 1 ? family[0].oracleID! : evidence.choiceGroupID
        return .needsPrintingChoice(canonical: .init(id: groupID, game: .magic,
            name: family[0].name, printedIdentifier: identifier.displayIdentifier, language: "en"),
            candidates: family.map { liveHistoricalCandidate($0, evidence: evidence) })
    }

    private func liveHistoricalCandidate(_ card: ScryfallCard, evidence: MagicHistoricalLiveEvidence) -> PhysicalPrintingCandidate {
        .init(id: card.id, game: .magic, canonicalCardID: card.oracleID!, language: card.language,
            catalogGeneration: generation, name: card.name, printedIdentifier: card.collectorNumber,
            releaseLabel: card.setName, releaseDate: card.releaseDate, thumbnailURL: card.thumbnailImageURL,
            artworkID: nil, distinctionLabels: [card.setCode.uppercased(), card.collectorNumber],
            recognitionGeneration: evidence.recognitionVersion)
    }

    private func historicalLookup(_ identifier: ScanIdentifier, allowsAutomatic: Bool = true) async throws -> CatalogLookupOutcome {
        let evidence = try MagicHistoricalScanEvidence.decode(identifier)
        let query = try await historicalQuery(identifier)
        guard evidence.language != .conflictingOrNonEnglish, query.universeIsCurrent,
              !query.eligiblePhaseOneRecords.isEmpty,
              query.eligiblePhaseOneRecords.count == query.matchingRecords.count,
              let oracleID = query.eligiblePhaseOneRecords.first?.oracleID,
              query.eligiblePhaseOneRecords.allSatisfy({ $0.oracleID == oracleID }) else { return .catalogIncomplete(nil) }
        let candidates = query.eligiblePhaseOneRecords.map { historicalCandidate($0, evidence: evidence) }
        if allowsAutomatic, candidates.count == 1, evidence.permitsEnglishAcquisition {
            return .resolved(try await hydrateHistorical(query.eligiblePhaseOneRecords[0], identifier: identifier, automatic: true))
        }
        return .needsPrintingChoice(canonical: .init(id: oracleID, game: .magic, name: evidence.title,
            printedIdentifier: identifier.displayIdentifier, language: "en"), candidates: candidates)
    }

    private func historicalCandidate(_ record: MagicHistoricalPrintingRecord, evidence: MagicHistoricalScanEvidence) -> PhysicalPrintingCandidate {
        .init(id: record.printingID, game: .magic, canonicalCardID: record.oracleID ?? "",
            language: record.language, catalogGeneration: generation, name: record.name,
            printedIdentifier: record.collectorNumber, releaseLabel: record.setName,
            releaseDate: record.releaseDate.flatMap(FlexibleDate.parse), thumbnailURL: record.thumbnailURL,
            artworkID: record.artworkID, distinctionLabels: [record.setCode.uppercased(), record.collectorNumber],
            recognitionGeneration: evidence.profileGeneration)
    }

    private func hydrateHistorical(_ record: MagicHistoricalPrintingRecord, identifier: ScanIdentifier,
                                   automatic: Bool) async throws -> CardCatalog.CatalogResolution {
        try await validateAcquisition(identifier, printingID: record.printingID, automatic: automatic)
        // Exact ID hydration has its own reviewed legacy contract. The modern
        // date/layout validator and the ordinary set-code path stay unchanged.
        let card = try await source.fetchCard(id: record.printingID)
        guard card.object == "card", card.id == record.printingID, card.oracleID == record.oracleID, card.setID == record.setID,
              card.setCode.lowercased() == record.setCode.lowercased(),
              card.collectorNumber == record.collectorNumber, card.language == "en", !card.digital,
              card.games?.contains("paper") == true, card.oversized == false,
              card.layout == record.layout, card.layout == "normal", card.releasedAt == record.releaseDate,
              Set(card.finishes ?? []) == Set(record.finishes),
              MagicHistoricalEvidenceKey.canonicalTitle(card.name) == MagicHistoricalEvidenceKey.canonicalTitle(record.name) else {
            throw ScryfallError.identityMismatch
        }
        try Task.checkCancellation()
        try await validateAcquisition(identifier, printingID: record.printingID, automatic: automatic)
        return .init(.init(legacy: .magic(card), canonicalCardID: record.oracleID))
    }

    private func resolution(setCode: String, collectorNumber: String, language: String,
                            contentKind: MagicContentKind) async throws -> CardCatalog.CatalogResolution {
        let scryfall = source
        let magicCatalogCoordinator = coordinator
        guard contentKind != .regular else {
            guard let url = ScryfallService.cardLookupURL(setCode: setCode,
                collectorNumber: collectorNumber, language: language) else { throw ScryfallError.invalidURL }
            let key = url.absoluteString
            if let cached = await resolvedCache?.entry(for: key),
               (try? scryfall.validate(cached.card, setCode: setCode,
                    collectorNumber: collectorNumber, language: language)) != nil {
                return .init(.magic(cached.card), retrievedAt: cached.retrievedAt, path: .cacheHit)
            }
            do {
                let card = try await scryfall.fetchCard(setCode: setCode,
                    collectorNumber: collectorNumber, language: language)
                let retrievedAt = Date.now
                await resolvedCache?.store(card, for: key, retrievedAt: retrievedAt)
                compareScanShadow(setCode: setCode, collectorNumber: collectorNumber, language: language, liveID: card.id)
                return .init(.magic(card), retrievedAt: retrievedAt)
            } catch ScryfallError.providerUnavailable {
                // Identity and finish evidence do not expire with a quote. An
                // outage may reuse a validated printing with its original price
                // date. Definitive missing-card and identity errors still fail.
                guard let cached = await resolvedCache?.entry(for: key, allowStale: true),
                      (try? scryfall.validate(cached.card, setCode: setCode,
                          collectorNumber: collectorNumber, language: language)) != nil else {
                    throw ScryfallError.providerUnavailable
                }
                try Task.checkCancellation()
                return .init(.magic(cached.card), retrievedAt: cached.retrievedAt, path: .cacheHit)
            }
        }

        // A token or art card prints its *parent's* code, so the printed
        // identity has to be mapped to the child set before anything is
        // fetched. In remote-authority mode this lookup never consults
        // Scryfall /sets; the signed registry is the only child-routing
        // authority.
        let childCode: String
        let childLayoutKinds: Set<String>
        if let magicCatalogCoordinator {
            await magicCatalogCoordinator.loadPersistedOrBundled()
        }
        if let magicCatalogCoordinator,
           await magicCatalogCoordinator.currentRolloutMode == .remoteAuthority {
            let registry = await magicCatalogCoordinator.registry
            guard let child = registry.child(for: contentKind, parentCode: setCode) else {
                throw ScryfallError.identityMismatch
            }
            childCode = child.code
            childLayoutKinds = contentKind.acceptedLayouts
        } else {
            let children = try await scryfall.fetchChildSets()
            guard let child = ScryfallService.childSet(
                for: contentKind,
                parentCode: setCode,
                in: children
            ) else {
                // No child set, or more than one with no way to choose.
                // Refusing is the point: reinterpreting an explicit marker
                // as an ordinary card is the bug this exists to prevent.
                throw ScryfallError.identityMismatch
            }
            childCode = child.code
            childLayoutKinds = contentKind.acceptedLayouts
            if let magicCatalogCoordinator,
               await magicCatalogCoordinator.currentRolloutMode == .remoteValidationOnly {
                let registry = await magicCatalogCoordinator.parityRegistry()
                let mismatches = registry.legacyParityMismatches(
                    scanner: [],
                    browse: [],
                    routing: children
                )
                await magicCatalogCoordinator.recordLegacyParity(
                    mismatches.filter { $0.surface == .routing },
                    comparing: [.routing]
                )
            }
        }

        let card = try await scryfall.fetchCard(
            setCode: childCode,
            collectorNumber: collectorNumber,
            language: language,
            requiresScannableCard: false
        )

        // Both directions are checked. The returned record must be from
        // the child set that was asked for, and its layout must match
        // the kind the marker claimed — otherwise a token could arrive
        // through an ordinary lookup, which is the same bug reversed.
        guard card.setCode.caseInsensitiveCompare(childCode) == .orderedSame,
              let layout = card.layout,
              childLayoutKinds.contains(layout) else {
            throw ScryfallError.identityMismatch
        }
        compareScanShadow(setCode: childCode, collectorNumber: collectorNumber, language: language, liveID: card.id)
        return CardCatalog.CatalogResolution(.magic(card))
    }

    /// Local authority: the local index answers a footer, under the identity,
    /// supported-printing and child-layout rules a live lookup applies. The
    /// local row has no price, so the price store supplies it (PR 4.6), and
    /// `ResolvedMagicCardCache` is not used.
    private func localResolution(_ local: MagicCatalogV2, setCode: String, collectorNumber: String,
                                 language: String, contentKind: MagicContentKind) async throws -> CardCatalog.CatalogResolution {
        let code: String
        if contentKind == .regular {
            code = setCode.lowercased()
        } else {
            // A token or art card prints its parent's code; the local registry routes it.
            guard let child = local.registry.child(for: contentKind, parentCode: setCode) else {
                throw ScryfallError.identityMismatch
            }
            code = child.code.lowercased()
        }
        let scryfall = source
        let matches = try await local.cards(inSet: code, collectorNumber: collectorNumber).filter {
            (try? scryfall.validate($0, setCode: code, collectorNumber: collectorNumber, language: language,
                                    requiresScannableCard: false)) != nil
        }
        guard let card = matches.first else { throw ScryfallError.cardNotFound }
        guard matches.count == 1 else { throw ScryfallError.identityMismatch }
        if contentKind == .regular {
            try scryfall.validateSupported(card)
        } else {
            guard let layout = card.layout, contentKind.acceptedLayouts.contains(layout) else {
                throw ScryfallError.identityMismatch
            }
        }
        return CardCatalog.CatalogResolution(.magic(card))
    }

    /// Shadow mode checks a live scan answer against the local catalog off the
    /// scan's path. Only English lookups are compared; the catalog is English-only.
    private func compareScanShadow(setCode: String, collectorNumber: String, language: String, liveID: String) {
        guard language.caseInsensitiveCompare("en") == .orderedSame,
              let coordinator, coordinator.isLocalShadowConfigured else { return }
        Task.detached(priority: .utility) {
            await coordinator.compareScanResolution(setCode: setCode, collectorNumber: collectorNumber, liveID: liveID)
        }
    }
}

/// The picker can reuse the exact pages it already presented. A new lookup
/// still refreshes them, and the collection write checks current membership.
private actor MagicHistoricalFamilies {
    private var entries = BoundedCache<MagicHistoricalLiveEvidence, [ScryfallCard]>(capacity: 8)

    func presented(for evidence: MagicHistoricalLiveEvidence) -> [ScryfallCard]? {
        entries[lookupEvidence(evidence)]
    }

    func store(_ family: [ScryfallCard], for evidence: MagicHistoricalLiveEvidence) {
        entries[lookupEvidence(evidence)] = family
    }

    private func lookupEvidence(_ evidence: MagicHistoricalLiveEvidence) -> MagicHistoricalLiveEvidence {
        var key = evidence
        key.englishConfirmed = false
        return key
    }
}

/// A bounded cache of exact modern printings, shared across scanner sessions.
/// Historical families and token/art child routing keep their live authority.
actor ResolvedMagicCardCache {
    static let shared = ResolvedMagicCardCache()
    static let maxAge: TimeInterval = 24 * 60 * 60
    private static let ioQueue = DispatchQueue(label: "TradingCardScanner.ResolvedMagicCards", qos: .utility)
    struct Entry: Codable, Sendable {
        let card: ScryfallCard
        let retrievedAt: Date
    }
    private struct File: Codable, Sendable {
        let generation: String
        let entries: [String: Entry]
    }
    private let fileURL: URL
    private let now: @Sendable () -> Date
    private var entries: [String: Entry] = [:]
    private var loadTask: Task<File?, Never>?
    private var didLoad = false

    init(root: URL? = nil, now: @escaping @Sendable () -> Date = { .now }) {
        let root = root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ResolvedMagicCards", isDirectory: true)
        fileURL = root.appendingPathComponent("modern-v1.json")
        self.now = now
    }

    func entry(for key: String, allowStale: Bool = false) async -> Entry? {
        await load()
        guard let entry = entries[key] else { return nil }
        let age = now().timeIntervalSince(entry.retrievedAt)
        guard age >= 0, Self.isComplete(entry.card) else { entries[key] = nil; return nil }
        guard allowStale || age <= Self.maxAge else { return nil }
        return entry
    }

    func store(_ card: ScryfallCard, for key: String, retrievedAt: Date) async {
        // Incomplete finish evidence must never shadow a later live response.
        guard Self.isComplete(card) else { return }
        await load()
        entries[key] = Entry(card: card, retrievedAt: retrievedAt)
        if entries.count > 512 {
            for key in entries.sorted(by: { $0.value.retrievedAt < $1.value.retrievedAt })
                .prefix(entries.count - 512).map(\.key) { entries[key] = nil }
        }
        let snapshot = File(generation: MagicCatalogAdapter.providerGeneration, entries: entries)
        let fileURL = fileURL
        // Writes are ordered, off the scan path, and best effort. Cache storage
        // failure never turns an otherwise valid scan into Needs attention.
        Self.ioQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            do {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: fileURL, options: .atomic)
            } catch {}
        }
    }

    private static func isComplete(_ card: ScryfallCard) -> Bool {
        guard UUID(uuidString: card.id) != nil, let finishes = card.finishes,
              !finishes.isEmpty, Set(finishes).count == finishes.count else { return false }
        return finishes.allSatisfy { ["nonfoil", "foil", "etched"].contains($0) }
    }

    private func load() async {
        guard !didLoad else { return }
        if loadTask == nil {
            let fileURL = fileURL
            loadTask = Task.detached(priority: .utility) {
                guard let data = try? Data(contentsOf: fileURL), data.count <= 16 * 1024 * 1024,
                      let file = try? JSONDecoder().decode(File.self, from: data), file.entries.count <= 512,
                      file.generation == MagicCatalogAdapter.providerGeneration else { return nil }
                return file
            }
        }
        let file = await loadTask?.value
        // Another waiter may already have installed the file and added cards.
        guard !didLoad else { return }
        entries = file?.entries ?? [:]
        didLoad = true
        loadTask = nil
    }

    func waitForPersistence() async {
        await withCheckedContinuation { continuation in
            Self.ioQueue.async { continuation.resume() }
        }
    }
}

extension GameCatalogAdapterRegistry {
    func installingLegacyDefaults(magicCoordinator: MagicCatalogCoordinator?) -> Self {
        guard adapter(for: .magic) == nil else { return self }
        return replacing(MagicCatalogAdapter(coordinator: magicCoordinator, resolvedCache: .shared))
    }
}
