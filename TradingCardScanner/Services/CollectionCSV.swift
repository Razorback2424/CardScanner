import CryptoKit
import Foundation
import OSLog
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// One export's privacy-safe timing trail, shared by preparation and the Files
/// handoff. Never attach names, keys, destination paths, or error descriptions.
struct CSVExportTiming: Sendable {
    let operationID = UUID().uuidString
    let kind: String
    private static let logger = Logger(subsystem: "TradingCardScanner", category: "CSVExport")

    struct Span {
        let phase: StaticString
        let startedAt: TimeInterval
        let signpost: OSSignpostIntervalState
    }

    func begin(_ phase: StaticString) -> Span {
        let metadata = "id=\(operationID) kind=\(kind) main=\(Thread.isMainThread)"
        Self.logger.notice("id=\(operationID, privacy: .public) kind=\(kind, privacy: .public) phase=\(String(describing: phase), privacy: .public) event=begin main=\(Thread.isMainThread, privacy: .public)")
        return Span(phase: phase, startedAt: ProcessInfo.processInfo.systemUptime,
                    signpost: PerformanceSignpost.beginInterval(phase, id: PerformanceSignpost.makeID(), metadata))
    }

    func end(_ span: Span, _ metadata: String = "") {
        let milliseconds = (ProcessInfo.processInfo.systemUptime - span.startedAt) * 1_000
        PerformanceSignpost.endInterval(span.phase, span.signpost,
                                       "id=\(operationID) \(metadata)")
        Self.logger.notice("id=\(operationID, privacy: .public) kind=\(kind, privacy: .public) phase=\(String(describing: span.phase), privacy: .public) event=end elapsed_ms=\(milliseconds, privacy: .public) main=\(Thread.isMainThread, privacy: .public) \(metadata, privacy: .public)")
    }

    func measure<T>(_ phase: StaticString, _ body: () throws -> T) rethrows -> T {
        let span = begin(phase)
        defer { end(span) }
        return try body()
    }

    func event(_ name: StaticString, _ metadata: String = "") {
        PerformanceSignpost.emitEvent(name, "id=\(operationID) kind=\(kind) main=\(Thread.isMainThread) \(metadata)")
        Self.logger.notice("id=\(operationID, privacy: .public) kind=\(kind, privacy: .public) phase=\(String(describing: name), privacy: .public) main=\(Thread.isMainThread, privacy: .public) \(metadata, privacy: .public)")
    }
}

struct CollectionCSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }

    let text: String
    let exportTiming: CSVExportTiming?

    init(text: String, exportTiming: CSVExportTiming? = nil) {
        self.text = text
        self.exportTiming = exportTiming
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CollectionCSVError.unreadableFile
        }
        self.text = text
        self.exportTiming = nil
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data = exportTiming.map { timing in
            timing.measure("CSVExport.encodeUTF8") { Data(text.utf8) }
        } ?? Data(text.utf8)
        let wrapper = exportTiming.map { timing in
            timing.measure("CSVExport.fileWrapper") { FileWrapper(regularFileWithContents: data) }
        } ?? FileWrapper(regularFileWithContents: data)
        exportTiming?.event("CSVExport.serialized", "bytes=\(data.count)")
        return wrapper
    }
}

struct CollectionCSVImportPlan: Sendable {
    var entries: [CollectionCSVEntry]
    let skippedRows: Int
    let skippedCSVText: String?
    var fingerprint = ""
    var operationSalt = ""

    var totalQuantity: Int {
        entries.reduce(0) {
            CollectionQuantityLimits.saturatingAdd($0, $1.quantity)
        }
    }

    var effectiveFingerprint: String {
        fingerprint.isEmpty ? CollectionCSV.fingerprint(for: entries) : fingerprint
    }

    func operationID(for entry: CollectionCSVEntry) -> UUID {
        DeterministicUUID.make(
            namespace: "csv-import:",
            material: "\(effectiveFingerprint)|\(entry.collectionKey)|\(operationSalt)"
        )
    }

    func importingAgainAsAdditionalCopies() -> Self {
        var copy = self
        copy.operationSalt = CollectionCSV.importAgainSalt(for: effectiveFingerprint)
        return copy
    }

    func resumingAdditionalCopyRunIfNeeded() -> Self {
        var copy = self
        copy.operationSalt = CollectionCSV.pendingImportAgainSalt(for: effectiveFingerprint) ?? operationSalt
        return copy
    }
}

struct CollectionCSVImportResult: Sendable {
    let insertedEntries: Int
    let mergedEntries: Int
    /// Quantity whose ownership rows and ledger entries were committed. This
    /// can be lower than `totalQuantity` when a bad row is skipped.
    let importedQuantity: Int
    let totalQuantity: Int
    let skippedRows: Int
    let alreadyImportedEntries: Int
    let failedRows: [CollectionCSVImportFailure]

    /// Normalized entries whose row transaction rolled back. These are kept
    /// separate from `skippedRows`: skipped source rows were never importable,
    /// while failed entries are safe candidates for a selective retry.
    var failedEntries: [CollectionCSVEntry] {
        failedRows.map(\.entry)
    }
}

struct CollectionCSVImportFailure: Sendable, Equatable {
    let collectionKey: String
    let detail: String
    let entry: CollectionCSVEntry
}

final class CollectionCSVImportStopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopRequested = false

    var shouldContinue: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !stopRequested
    }

    func requestStop() {
        lock.lock()
        stopRequested = true
        lock.unlock()
    }
}

struct CollectionCSVEntry: Sendable, Equatable {
    var collectionKey: String
    let game: CardGame
    let providerID: String
    /// An exported unverified report, restored only through the report flow.
    var unverifiedReportJSON: String? = nil
    /// Keep the synthetic/local provider id separate from the catalog identity
    /// discovered later. Re-exporting one as the other can create a second
    /// price lineage on the next import.
    var catalogProviderID: String? = nil
    let name: String
    let setName: String
    let setCode: String
    let cardNumber: String
    let rarity: String?
    let imageURL: String?
    let thumbnailURL: String?
    let variant: PhysicalVariant?
    /// JSON in the CSV cell keeps the treatment axis lossless even when an
    /// unclassified future id contains punctuation or whitespace.
    var magicTreatmentIDsRaw: [String] = []
    /// Qualifiers are a separate axis from the treatment id. They remain
    /// optional so CSVs written before publisher-backed qualifiers existed
    /// continue to decode without inventing a value.
    var magicTreatmentQualifiers: [String: String] = [:]
    /// Preserve the raw content-kind value for forward-compatible imports.
    /// Known values are projected to `MagicContentKind` when a card is stored.
    var magicContentKindRaw: String = MagicContentKind.regular.rawValue
    let importedMarketPriceUSD: Double?
    let importedPriceAsOf: Date?
    var quantity: Int
    let dateAdded: Date
    /// Raw card, graded slab or sealed product. Defaulted so every existing
    /// construction site keeps meaning what it meant.
    var itemKind: CollectionItemKind = .rawCard
    /// Retain supplied evidence before legacy enum projection. New adapters must
    /// not accept an unknown future kind just because the parser displayed Raw.
    var sourceItemKindRaw: String? = nil
    var sourceLanguage: String? = nil
    var conflictingSourceIdentity = false
    var gradingCompany: GradingCompany?
    var grade: CardGrade?
    var pokemonPrintRun: PokemonPrintRun?
    var justTCGCardID: String?
    var justTCGVariantID: String?
    var justTCGAPIVersion: String?
    var certificationNumber: String?
    var marketRegionRaw: String?

    /// Legacy raw keys omitted finish or treatment. Accept those shapes only
    /// for this printing; an explicit key cannot override the row's identity.
    var hasCompatibleRawOwnershipKey: Bool {
        guard itemKind == .rawCard else { return true }
        let base = game == .pokemon ? providerID : "\(game.rawValue):\(providerID)"
        let finishKey = MagicTreatmentKeyCodec.finishQualifiedCollectionKey(
            base: base, game: game, finish: variant, rawTreatmentIDs: magicTreatmentIDsRaw
        )
        let suffix = pokemonPrintRun.map { "@\($0.rawValue)" } ?? ""
        var allowed = Set([finishKey + suffix, base + suffix])
        allowed.formUnion(MagicTreatmentKeyCodec.legacyCollectionKeys(for: finishKey + suffix))
        if game == .pokemon, pokemonPrintRun == .firstEdition, variant == nil {
            allowed.insert("\(base)#\(PhysicalVariant.firstEdition.id)")
        }
        return allowed.contains(collectionKey)
    }
}

enum CollectionCSVError: LocalizedError, Sendable {
    case unreadableFile
    case missingColumns
    case noCards
    case invalidTreatmentID(String)
    case quantityOutOfRange(String)
    case storageGenerationChanged
    case importInterrupted(completedEntries: Int, totalEntries: Int)
    case unverifiedReportImport

    var errorDescription: String? {
        switch self {
        case .unreadableFile:
            return "The CSV file could not be read."
        case .missingColumns:
            return "The CSV does not include enough card information."
        case .noCards:
            return "No importable cards were found in this CSV."
        case let .invalidTreatmentID(id):
            return "The CSV contains an unsupported Magic treatment id: \(id)."
        case let .quantityOutOfRange(detail):
            return "The CSV contains an unsupported quantity: \(detail)."
        case .storageGenerationChanged:
            return "The collection changed while this import was running."
        case let .importInterrupted(completedEntries, totalEntries):
            // The count includes entries a resumed import found already
            // imported and skipped, so it is not a count of additions.
            return "Stopped after processing \(completedEntries) of \(totalEntries) entries. Import the same file again to finish. Entries already added won’t be added twice."
        case .unverifiedReportImport:
            return "This unverified card report is incomplete or doesn't match its row, so it was left out rather than merged."
        }
    }
}

enum CollectionCSV {
    private static let importAgainSaltLock = NSLock()
    private static let importAgainSaltDefaultsKey = "collectionCSV.importAgainSalts"

    fileprivate static func pendingImportAgainSalt(for fingerprint: String) -> String? {
        importAgainSaltLock.lock()
        defer { importAgainSaltLock.unlock() }
        let salts = UserDefaults.standard.dictionary(forKey: importAgainSaltDefaultsKey) as? [String: String] ?? [:]
        return salts[fingerprint]
    }

    fileprivate static func importAgainSalt(for fingerprint: String) -> String {
        importAgainSaltLock.lock()
        defer { importAgainSaltLock.unlock() }
        var salts = UserDefaults.standard.dictionary(forKey: importAgainSaltDefaultsKey) as? [String: String] ?? [:]
        if let existing = salts[fingerprint] { return existing }
        let salt = UUID().uuidString.lowercased()
        salts[fingerprint] = salt
        UserDefaults.standard.set(salts, forKey: importAgainSaltDefaultsKey)
        return salt
    }

    static func finishImportAgainRun(_ plan: CollectionCSVImportPlan) {
        guard !plan.operationSalt.isEmpty else { return }
        importAgainSaltLock.lock()
        defer { importAgainSaltLock.unlock() }
        var salts = UserDefaults.standard.dictionary(forKey: importAgainSaltDefaultsKey) as? [String: String] ?? [:]
        salts.removeValue(forKey: plan.effectiveFingerprint)
        UserDefaults.standard.set(salts, forKey: importAgainSaltDefaultsKey)
    }

    /// Appended, never reordered. A file exported by an older build still
    /// imports, and a file exported by this one opens in anything that reads the
    /// original columns.
    private static let exportHeaders = [
        "game", "provider_id", "card_name", "set_name", "set_code",
        "card_number", "finish", "finish_name", "quantity", "rarity",
        "image_url", "thumbnail_url", "date_added",
        "item_kind", "justtcg_card_id", "justtcg_variant_id",
        "justtcg_api_version", "grading_company", "grade", "grade_label",
        "grading_qualifier", "certification_number", "market_region",
        "pokemon_print_run", "magic_treatment_ids", "magic_treatment_qualifiers",
        "magic_content_kind", "collection_key", "catalog_provider_id"
    ]

    static func fingerprint(for entries: [CollectionCSVEntry]) -> String {
        let rows = entries.sorted { $0.collectionKey < $1.collectionKey }.map { entry in
            "\(entry.collectionKey.utf8.count):\(entry.collectionKey)|\(entry.quantity)"
        }
        let digest = SHA256.hash(data: Data(rows.joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func alreadyImportedEntryCount(
        for plan: CollectionCSVImportPlan,
        in context: ModelContext
    ) throws -> Int {
        let descriptor = FetchDescriptor<InventoryEvent>(
            predicate: #Predicate {
                $0.sourceRaw == "csvImport" && $0.kindRaw == "recordExisting"
            }
        )
        let importedIDs = Set(try context.fetch(descriptor).map(\.operationID))
        return plan.entries.reduce(into: 0) { count, entry in
            if importedIDs.contains(plan.operationID(for: entry)) { count += 1 }
        }
    }

    /// Fetch and format on an actor created off main; model instances stay in
    /// that actor's context and only the CSV text crosses the isolation boundary.
    enum ExportKind: Sendable {
        case collection, portfolioHistory, unpriced, priceEvidence, missingArtwork
    }

    static func exportIsolated(
        from container: ModelContainer,
        kind: ExportKind = .collection,
        timing: CSVExportTiming? = nil
    ) async throws -> CollectionCSVDocument {
        let timing = timing ?? CSVExportTiming(kind: String(describing: kind))
        let preparation = timing.begin("CSVExport.prepare")
        var outcome = "failed"
        defer { timing.end(preparation, "outcome=\(outcome)") }
        let creation = timing.begin("CSVExport.createWorker")
        let exporter = await CollectionCSVExportActor.makeBackground(modelContainer: container)
        timing.end(creation)
        let work = timing.begin("CSVExport.workerRoundTrip")
        defer { timing.end(work) }
        let text = try await exporter.text(kind: kind, timing: timing)
        outcome = "ready"
        return CollectionCSVDocument(text: text, exportTiming: timing)
    }

    static func export(_ cards: [CollectedCard]) -> CollectionCSVDocument {
        let formatter = ISO8601DateFormatter()
        // Only a collection holding reports gains the column, so every other
        // export stays byte-identical to earlier builds.
        let includesReports = cards.contains { $0.hasReport || $0.unverifiedReportJSON != nil }
        let rows = cards.sorted { left, right in
            if left.game != right.game { return left.game < right.game }
            if left.setCode != right.setCode { return left.setCode < right.setCode }
            let byNumber = CollectorNumber.compare(left.cardNumber, right.cardNumber)
            if byNumber != .orderedSame { return byNumber == .orderedAscending }
            return (left.variantID ?? "") < (right.variantID ?? "")
        }.map { card in
            // A few pre-Slice-5 synthetic test/import rows used a literal
            // `source-(certificate)` provider id for every slab. Do not
            // persist that malformed collection key into the new explicit
            // column; letting the importer derive the key from the grader,
            // grade and certificate keeps those legacy rows distinct. Real
            // graded rows have catalog/market identity and keep their exact
            // canonical key for a byte-stable round trip.
            let exportedCollectionKey: String? = {
                guard card.itemKind == .gradedCard,
                      card.catalogProviderID == nil,
                      card.justTCGVariantID == nil else {
                    return card.collectionKey
                }
                return nil
            }()
            let row = [
                card.game,
                card.providerID,
                card.name,
                card.setName,
                card.setCode,
                card.cardNumber,
                card.variantID ?? "",
                card.variantLabel ?? "",
                String(card.quantity),
                card.rarity ?? "",
                card.imageURL ?? "",
                card.thumbnailURL ?? "",
                formatter.string(from: card.dateAdded),
                // Rows written before item kinds existed export as raw cards,
                // which is what they are.
                card.itemKind.rawValue,
                card.justTCGCardID ?? "",
                card.justTCGVariantID ?? "",
                card.justTCGAPIVersion ?? "",
                card.gradingCompanyRaw ?? "",
                card.gradeRaw ?? "",
                card.gradeLabel ?? "",
                card.gradingQualifier ?? "",
                card.certificationNumber ?? "",
                card.marketRegionRaw ?? "",
                card.pokemonPrintRun?.rawValue ?? "",
                encodedTreatmentIDs(card.magicTreatmentIDsRaw),
                MagicTreatmentKeyCodec.encodeQualifiers(card.magicTreatmentQualifiers) ?? "",
                card.magicContentKindRaw,
                exportedCollectionKey ?? "",
                card.catalogProviderID ?? ""
            ]
            // Keeps an unverified report in the file. Import does not yet
            // restore it; such rows are refused rather than merged.
            return includesReports ? row + [card.unverifiedReportJSON ?? ""] : row
        }

        let text = ([includesReports ? exportHeaders + ["unverified_report"] : exportHeaders] + rows)
            .map { $0.map(escape).joined(separator: ",") }
            .joined(separator: "\n") + "\n"
        return CollectionCSVDocument(text: text)
    }

    /// Re-exports only entries whose individual import transaction failed.
    /// The normalized rows are intentionally written in the same schema as a
    /// collection export, so the result can be selected for a focused retry
    /// without re-importing rows that already committed.
    static func exportFailedEntries(_ entries: [CollectionCSVEntry]) -> CollectionCSVDocument {
        let formatter = ISO8601DateFormatter()
        let includesReports = entries.contains {
            UnverifiedReportKey.hasReport($0.collectionKey) || $0.unverifiedReportJSON != nil
        }
        let rows = entries.map { entry in
            let row = [
                entry.game.rawValue,
                entry.providerID,
                entry.name,
                entry.setName,
                entry.setCode,
                entry.cardNumber,
                entry.variant?.id ?? "",
                entry.variant?.label ?? "",
                String(entry.quantity),
                entry.rarity ?? "",
                entry.imageURL ?? "",
                entry.thumbnailURL ?? "",
                formatter.string(from: entry.dateAdded),
                entry.sourceItemKindRaw ?? entry.itemKind.rawValue,
                entry.justTCGCardID ?? "",
                entry.justTCGVariantID ?? "",
                entry.justTCGAPIVersion ?? "",
                entry.gradingCompany?.rawValue ?? "",
                entry.grade?.value ?? "",
                entry.grade?.label ?? "",
                entry.grade?.qualifier ?? "",
                entry.certificationNumber ?? "",
                entry.marketRegionRaw ?? "",
                entry.pokemonPrintRun?.rawValue ?? "",
                encodedTreatmentIDs(entry.magicTreatmentIDsRaw),
                MagicTreatmentKeyCodec.encodeQualifiers(entry.magicTreatmentQualifiers) ?? "",
                entry.magicContentKindRaw,
                entry.collectionKey,
                entry.catalogProviderID ?? "",
                entry.sourceLanguage ?? "",
                entry.conflictingSourceIdentity ? "true" : ""
            ]
            return includesReports ? row + [entry.unverifiedReportJSON ?? ""] : row
        }
        let headers = exportHeaders + ["source_language", "source_identity_conflict"]
            + (includesReports ? ["unverified_report"] : [])
        return CollectionCSVDocument(text: csvText(headers: headers, rows: rows))
    }

    /// Daily closes, one row per revision.
    ///
    /// Phase 1 history is device-local, and an export is what keeps it from
    /// being trapped there. It is also the thing that actually retires writing
    /// the number into Notes every evening — which is the habit this whole
    /// feature exists to replace, and a habit nobody gives up for a number they
    /// cannot get back out.
    ///
    /// Every revision is exported, not just the latest, because the audit trail
    /// is the point: a close that changed and a close that never moved should
    /// not look the same in a spreadsheet.
    static func exportPortfolioHistory(_ closes: [PortfolioDailyClose]) -> CollectionCSVDocument {
        let headers = [
            "date",
            "revision",
            "time_zone",
            "close_value_usd",
            "market_contribution_usd",
            "flow_contribution_usd",
            "added_contribution_usd",
            "removed_contribution_usd",
            "correction_contribution_usd",
            "newly_added_value_usd",
            "pricing_adjustment_usd",
            "coverage",
            "instruments_refreshed",
            "instruments_carried_forward",
            "priced_positions",
            "excluded_positions",
            "revision_reason",
            "computed_at"
        ]
        let formatter = ISO8601DateFormatter()
        let rows = closes
            .sorted {
                $0.date == $1.date ? $0.revision < $1.revision : $0.date < $1.date
            }
            .map { close in
                [
                    dayString(close.date, timeZoneIdentifier: close.timeZoneIdentifier),
                    String(close.revision),
                    close.timeZoneIdentifier,
                    amount(close.closeValue),
                    amount(close.marketContribution),
                    amount(close.flowContribution),
                    amount(close.addedContribution),
                    amount(close.removedContribution),
                    amount(close.correctionContribution),
                    amount(close.newlyAddedValue),
                    amount(close.pricingAdjustment),
                    close.coverageState.rawValue,
                    String(close.refreshedInstrumentCount),
                    String(close.carriedForwardInstrumentCount),
                    String(close.pricedPositionCount),
                    String(close.excludedCount),
                    close.revisionReason?.rawValue ?? "",
                    formatter.string(from: close.computedAt)
                ]
            }
        return CollectionCSVDocument(text: csvText(headers: headers, rows: rows))
    }

    /// Four decimal places, so an exported figure round-trips exactly rather
    /// than arriving back rounded to the cent.
    private static func amount(_ money: Money) -> String {
        guard money.isValid else { return "" }
        return String(format: "%.4f", money.doubleValue)
    }

    /// Formatted in the zone the day was *measured* in. Rendering a boundary
    /// in the device's current zone is how a close would appear to land on the
    /// wrong date after a flight.
    private static func dayString(_ date: Date, timeZoneIdentifier: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .current
        return formatter.string(from: date)
    }

    /// A compact, support-oriented export of cards that still have no exact
    /// variant price after import/refresh. It includes resolution state rather
    /// than making someone infer the failure from a blank dollar column.
    static func exportUnpriced(
        _ cards: [CollectedCard],
        priceRecords: [PriceRecord],
        timing: CSVExportTiming? = nil
    ) -> CollectionCSVDocument {
        let indexSpan = timing?.begin("CSVExport.filterIndex")
        let recordsByKey = Dictionary(grouping: priceRecords, by: \.key)
            .compactMapValues(PriceStore.authoritativeRecord(in:))
        if let indexSpan { timing?.end(indexSpan, "records=\(priceRecords.count)") }
        let filterSpan = timing?.begin("CSVExport.filterUnpriced")
        let excluded = cards.filter { card in
            PokemonReviewedPhysicalObjects.requiresReview(card)
                || PriceStore.record(for: card, in: recordsByKey)?.effectiveUnitMarketPriceUSD == nil
        }
        if let filterSpan { timing?.end(filterSpan, "cards=\(cards.count) excluded=\(excluded.count)") }
        return diagnosticExport(
            excluded,
            priceRecords: priceRecords,
            timing: timing,
            diagnostic: { card, record in
                PricingDiagnostics.unpricedReason(for: card, record: record).rawValue
            }
        )
    }

    static func exportPriceEvidence(_ cards: [CollectedCard], priceRecords: [PriceRecord]) -> CollectionCSVDocument {
        diagnosticExport(cards, priceRecords: priceRecords) { card, record in
            PricingDiagnostics.valuationExclusionReason(for: card, record: record)?.rawValue ?? "valued"
        }
    }

    /// Entries whose stored model has no usable artwork URL. A remote image that
    /// is temporarily offline is deliberately not classified as missing data.
    static func exportMissingArtwork(
        _ cards: [CollectedCard],
        priceRecords: [PriceRecord],
        localArtworkKeys: Set<String> = []
    ) -> CollectionCSVDocument {
        diagnosticExport(
            cards.filter { $0.highImageURL == nil && !localArtworkKeys.contains($0.collectionKey) },
            priceRecords: priceRecords,
            diagnostic: { card, _ in
                ArtworkDiagnostics.reason(for: card)?.rawValue ?? "artwork_available"
            }
        )
    }

    private static func diagnosticExport(
        _ cards: [CollectedCard],
        priceRecords: [PriceRecord],
        timing: CSVExportTiming? = nil,
        diagnostic: (CollectedCard, PriceRecord?) -> String
    ) -> CollectionCSVDocument {
        let formatter = ISO8601DateFormatter()
        let indexSpan = timing?.begin("CSVExport.rowIndex")
        let recordsByKey = Dictionary(grouping: priceRecords, by: \.key)
            .compactMapValues(PriceStore.authoritativeRecord(in:))
        if let indexSpan { timing?.end(indexSpan) }
        let headers = [
            "game", "local_provider_id", "catalog_provider_id", "card_name",
            "set_name", "set_code", "card_number", "finish", "finish_name",
            "quantity", "diagnostic", "price_status", "price_usd", "price_source",
            "price_listing", "last_price_check", "price_refresh_failed",
            "image_url", "thumbnail_url", "catalog_metadata_checked_at",
            "magic_treatment_ids", "magic_treatment_qualifiers", "magic_content_kind",
            "valuation_exclusion_reason", "retained_native_amount", "retained_native_currency",
            "retained_quote_fetched_at", "retained_quote_updated_at", "latest_attempt_status",
            "latest_attempt_reason", "prior_graded_coverage", "tcgplayer_product_id", "justtcg_card_id",
            "selected_price_key"
        ]
        let sortSpan = timing?.begin("CSVExport.sort")
        let sortedCards = cards.sorted(by: diagnosticSort)
        if let sortSpan { timing?.end(sortSpan, "rows=\(cards.count)") }
        let rowsSpan = timing?.begin("CSVExport.formatRows")
        let rows = sortedCards.map { card -> [String] in
            let record = PriceStore.record(for: card, in: recordsByKey)
            return [
                card.game,
                card.providerID,
                card.catalogProviderID ?? "",
                card.name,
                card.setName,
                card.setCode,
                card.cardNumber,
                card.variantID ?? "",
                card.variantLabel ?? "",
                String(card.quantity),
                diagnostic(card, record),
                priceStatus(record),
                PokemonReviewedPhysicalObjects.requiresReview(card) ? "" : (record?.effectiveUnitMarketPriceUSD.map { String($0) } ?? ""),
                record?.source?.label ?? "",
                record?.sourceVariantID ?? "",
                record?.lastCheckedAt.map { formatter.string(from: $0) } ?? "",
                record?.lastFailureAt == nil ? "false" : "true",
                card.imageURL ?? "",
                card.thumbnailURL ?? "",
                card.catalogMetadataCheckedAt.map { formatter.string(from: $0) } ?? "",
                encodedTreatmentIDs(card.magicTreatmentIDsRaw),
                MagicTreatmentKeyCodec.encodeQualifiers(card.magicTreatmentQualifiers) ?? "",
                card.magicContentKindRaw,
                PricingDiagnostics.valuationExclusionReason(for: card, record: record)?.rawValue ?? "",
                record?.unitMarketPriceUSD.map(String.init(describing:)) ?? "",
                record?.unitMarketPriceUSD == nil ? "" : (record?.currencyCode ?? ""),
                record?.fetchedAt.map { formatter.string(from: $0) } ?? "",
                record?.sourceUpdatedAt.map { formatter.string(from: $0) } ?? "",
                priceStatus(record),
                record?.lastFailureAt != nil ? PricingDiagnosticReason.providerRequestFailed.rawValue : (record?.lastFailureReasonRaw ?? ""),
                record?.gradedMarketCoverage?.status.rawValue ?? "",
                card.tcgplayerProductID ?? "",
                card.justTCGCardID ?? "",
                record?.key ?? card.priceKey
            ]
        }
        if let rowsSpan { timing?.end(rowsSpan, "rows=\(rows.count)") }
        let assembleSpan = timing?.begin("CSVExport.assembleCSV")
        let text = ([headers] + rows)
            .map { $0.map(escape).joined(separator: ",") }
            .joined(separator: "\n") + "\n"
        if let assembleSpan { timing?.end(assembleSpan, "bytes=\(text.utf8.count)") }
        return CollectionCSVDocument(text: text)
    }

    private static func diagnosticSort(_ left: CollectedCard, _ right: CollectedCard) -> Bool {
        if left.game != right.game { return left.game < right.game }
        if left.setName != right.setName { return left.setName < right.setName }
        let byNumber = CollectorNumber.compare(left.cardNumber, right.cardNumber)
        if byNumber != .orderedSame { return byNumber == .orderedAscending }
        if left.name != right.name { return left.name < right.name }
        return (left.variantID ?? "") < (right.variantID ?? "")
    }

    private static func entrySort(_ left: CollectionCSVEntry, _ right: CollectionCSVEntry) -> Bool {
        if left.game != right.game { return left.game.rawValue < right.game.rawValue }
        if left.setCode != right.setCode { return left.setCode < right.setCode }
        let byNumber = CollectorNumber.compare(left.cardNumber, right.cardNumber)
        if byNumber != .orderedSame { return byNumber == .orderedAscending }
        if left.name != right.name { return left.name < right.name }
        return left.collectionKey < right.collectionKey
    }

    private static func priceStatus(_ record: PriceRecord?) -> String {
        guard let record, record.lastCheckedAt != nil else { return "never_checked" }
        if record.lastFailureAt != nil { return "refresh_failed" }
        if record.lastFailureReasonRaw == PricingDiagnosticReason.gradedSearchIncomplete.rawValue { return "incomplete_search" }
        if record.lastFailureReasonRaw == PricingDiagnosticReason.gradedIdentityUnresolved.rawValue { return "local_identity_unresolved" }
        return record.effectiveUnitMarketPriceUSD == nil ? "unavailable" : "priced"
    }

    static func parse(_ data: Data) throws -> CollectionCSVImportPlan {
        guard var text = String(data: data, encoding: .utf8) else {
            throw CollectionCSVError.unreadableFile
        }
        if text.first == "\u{feff}" { text.removeFirst() }
        text = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let delimiter = delimiter(in: text)
        let table = try parseRows(text, delimiter: delimiter)
        guard let rawHeaders = table.first, !rawHeaders.isEmpty else {
            throw CollectionCSVError.missingColumns
        }

        let headers = rawHeaders.map(normalizeHeader)
        let hasCompetingMarketPrices = headers.filter { $0.hasPrefix("market_price") }.count > 1
        let isPortfolioExport = headers.contains("category")
            && headers.contains("product_name")
            && headers.contains("card_number")
            && headers.contains("quantity")
        let hasProviderID = headers.contains("provider_id") || headers.contains("scryfall_uuid") || headers.contains("tcgdex_id")
        let hasIdentity = headers.contains("card_name") || headers.contains("name")
        guard (hasProviderID && hasIdentity) || isPortfolioExport else {
            throw CollectionCSVError.missingColumns
        }

        var entriesByKey: [String: CollectionCSVEntry] = [:]
        var skippedRows = 0
        var skippedValues: [[String]] = []

        for values in table.dropFirst() {
            var row: [String: String] = [:]
            for (index, header) in headers.enumerated() where row[header] == nil {
                // Include duplicate normalized headers in the ambiguity check;
                // the row dictionary otherwise silently keeps the first one.
                if hasCompetingMarketPrices, header.hasPrefix("market_price") {
                    row[header] = ""
                    continue
                }
                row[header] = index < values.count
                    ? values[index].trimmingCharacters(in: .whitespacesAndNewlines)
                    : ""
            }

            if let exportType = value(["export_type"], in: row),
               !exportType.isEmpty,
               exportType.lowercased() != "card" {
                skippedRows += 1
                skippedValues.append(values)
                continue
            }

            // Source evidence must survive every format parser, including the
            // Scryfall quantity split and portfolio early return. Otherwise an
            // alternate header can turn a rejected source row into a raw card.
            let parsed = entries(from: row, isPortfolioExport: isPortfolioExport).map { parsedEntry in
                var entry = parsedEntry
                entry.sourceItemKindRaw = nonempty(value(["item_kind"], in: row))
                entry.sourceLanguage = nonempty(value(["language", "lang", "source_language"], in: row))
                entry.conflictingSourceIdentity = entry.conflictingSourceIdentity
                    || value(["source_identity_conflict"], in: row)?.lowercased() == "true"
                    || conflictingSourceAliases(headers: headers, values: values)
                    || (entry.game != .pokemon && nonempty(row["pokemon_print_run"]) != nil)
                    || (entry.game == .onePiece && contradictoryOnePieceSourceMetadata(in: row))
                return entry
            }
            if parsed.isEmpty {
                skippedRows += 1
                skippedValues.append(values)
                continue
            }

            for entry in parsed {
                guard entry.quantity > 0,
                      entry.quantity <= CollectionQuantityLimits.maximum else {
                    throw CollectionCSVError.quantityOutOfRange(
                        "\(entry.quantity) for \(entry.collectionKey)"
                    )
                }
                if var existing = entriesByKey[entry.collectionKey] {
                    existing.conflictingSourceIdentity = existing.conflictingSourceIdentity || entry.conflictingSourceIdentity
                        || !sameImportIdentity(existing, entry)
                    if existing.sourceLanguage == nil { existing.sourceLanguage = entry.sourceLanguage }
                    if isCertified(entry) || isCertified(existing) {
                        // A certificate identifies one physical slab. Duplicate
                        // export rows must not turn that slab into a stack.
                        existing.quantity = 1
                    } else {
                        existing.quantity = try CollectionQuantityLimits.checkedAdd(
                            existing.quantity,
                            entry.quantity
                        )
                    }
                    entriesByKey[entry.collectionKey] = existing
                } else {
                    entriesByKey[entry.collectionKey] = entry
                }
            }
        }

        guard !entriesByKey.isEmpty else { throw CollectionCSVError.noCards }
        var plan = CollectionCSVImportPlan(
            entries: entriesByKey.values.sorted(by: entrySort),
            skippedRows: skippedRows,
            skippedCSVText: skippedValues.isEmpty
                ? nil
                : csvText(headers: rawHeaders, rows: skippedValues)
        )
        plan.fingerprint = fingerprint(for: plan.entries)
        return plan
    }

    /// Inspect every supplied alias, including repeated normalized headers,
    /// before first-value lookup can erase a contradictory source identity.
    private static func conflictingSourceAliases(headers: [String], values: [String]) -> Bool {
        for aliases in [["provider_id", "scryfall_uuid", "tcgdex_id"],
                        ["language", "lang", "source_language"]] {
            let readings = zip(headers, values).compactMap { header, raw -> String? in
                guard aliases.contains(header),
                      let supplied = nonempty(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
                if aliases.contains("language") {
                    let language = supplied.lowercased()
                    return ["en", "eng", "english"].contains(language) ? "en" : language
                }
                return UUID(uuidString: supplied)?.uuidString.lowercased() ?? supplied
            }
            if Set(readings).count > 1 { return true }
        }
        return false
    }

    /// One Piece currently accepts raw cards only. Check the source cells:
    /// enum decoding, finish filtering and qualifier pruning can otherwise
    /// discard evidence before the installed adapter validates the row.
    private static func contradictoryOnePieceSourceMetadata(in row: [String: String]) -> Bool {
        if ImportedGradeParser.isGraded(value(["grade"], in: row))
            || ["grading_company", "grade_label", "grading_qualifier", "certification_number"]
                .contains(where: { nonempty(row[$0]) != nil }) {
            return true
        }
        if let raw = nonempty(row["magic_treatment_ids"]),
           (try? JSONDecoder().decode([String].self, from: Data(raw.utf8)))?.isEmpty != true {
            return true
        }
        for key in ["magic_treatment_qualifiers", "treatment_qualifiers"] {
            if let raw = nonempty(row[key]),
               (try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8)))?.isEmpty != true {
                return true
            }
        }
        return false
    }

    /// A duplicate key cannot erase conflicting evidence before the installed
    /// adapter sees it. Display metadata/date differences may still merge.
    private static func sameImportIdentity(_ lhs: CollectionCSVEntry, _ rhs: CollectionCSVEntry) -> Bool {
        func language(_ value: String) -> String {
            let lower = value.lowercased()
            return ["en", "eng", "english"].contains(lower) ? "en" : lower
        }
        let languageMatches = lhs.sourceLanguage == nil || rhs.sourceLanguage == nil
            || language(lhs.sourceLanguage!) == language(rhs.sourceLanguage!)
        return lhs.game == rhs.game && lhs.providerID == rhs.providerID
            && (lhs.catalogProviderID ?? lhs.providerID) == (rhs.catalogProviderID ?? rhs.providerID)
            && lhs.cardNumber == rhs.cardNumber && lhs.variant?.id == rhs.variant?.id
            && lhs.itemKind == rhs.itemKind && (lhs.sourceItemKindRaw ?? lhs.itemKind.rawValue) == (rhs.sourceItemKindRaw ?? rhs.itemKind.rawValue)
            && languageMatches && lhs.pokemonPrintRun == rhs.pokemonPrintRun
            && lhs.magicTreatmentIDsRaw == rhs.magicTreatmentIDsRaw && lhs.magicTreatmentQualifiers == rhs.magicTreatmentQualifiers
            && lhs.magicContentKindRaw == rhs.magicContentKindRaw && lhs.gradingCompany == rhs.gradingCompany
            && lhs.grade == rhs.grade && lhs.certificationNumber == rhs.certificationNumber
            && lhs.justTCGCardID == rhs.justTCGCardID && lhs.justTCGVariantID == rhs.justTCGVariantID
            && lhs.justTCGAPIVersion == rhs.justTCGAPIVersion && lhs.marketRegionRaw == rhs.marketRegionRaw
    }

    private static func validateNonRawOwner(_ owner: CollectedCard, for entry: CollectionCSVEntry) throws {
        func agrees(_ stored: String?, _ imported: String?) -> Bool {
            stored == nil || imported == nil || stored == imported
        }
        let samePrinting = (owner.catalogProviderID ?? owner.providerID) == (entry.catalogProviderID ?? entry.providerID)
        let sameSealedProduct = entry.itemKind == .sealedProduct && owner.justTCGCardID != nil
            && owner.justTCGCardID == entry.justTCGCardID
        guard samePrinting || sameSealedProduct,
              owner.certificationNumber == entry.certificationNumber,
              owner.pokemonPrintRun == entry.pokemonPrintRun,
              agrees(owner.variantID, entry.variant?.id),
              agrees(owner.justTCGCardID, entry.justTCGCardID),
              agrees(owner.justTCGVariantID, entry.justTCGVariantID),
              agrees(owner.justTCGAPIVersion, entry.justTCGAPIVersion),
              agrees(owner.marketRegionRaw, entry.marketRegionRaw) else {
            throw GameImportValidationError.invalidOwnershipKey
        }
        if entry.itemKind == .gradedCard {
            guard owner.gradingCompany == entry.gradingCompany,
                  owner.gradeRaw == entry.grade?.value,
                  owner.gradeLabel == entry.grade?.label,
                  owner.gradingQualifier == entry.grade?.qualifier else {
                throw GameImportValidationError.invalidOwnershipKey
            }
        }
        let storedTreatments = Set(MagicTreatmentKeyCodec.canonicalIDs(from: owner.magicTreatmentIDsRaw))
        let importedTreatments = Set(MagicTreatmentKeyCodec.canonicalIDs(from: entry.magicTreatmentIDsRaw))
        guard storedTreatments.isEmpty || importedTreatments.isEmpty || storedTreatments == importedTreatments,
              owner.magicTreatmentQualifiers.allSatisfy({ key, value in
                  entry.magicTreatmentQualifiers[key].map { $0 == value } ?? true
              }) else { throw GameImportValidationError.invalidOwnershipKey }
    }

    static func apply(
        _ plan: CollectionCSVImportPlan,
        to context: ModelContext,
        batchSize: Int = 100,
        gameRegistry: CardGameRegistry = .standard,
        gameImportAdapters: GameImportAdapterRegistry = try! .init(adapters: []),
        progress: (@Sendable (Int, Int) -> Void)? = nil,
        shouldContinue: (@Sendable () -> Bool)? = nil
    ) throws -> CollectionCSVImportResult {
        do {
            guard shouldContinue?() ?? true else {
                throw CollectionCSVError.importInterrupted(
                    completedEntries: 0,
                    totalEntries: plan.entries.count
                )
            }
            let priceStore = PriceStore(context: context)
            let ledger = InventoryLedger(context: context)
            // The same store the scanner writes through. An import is an
            // ownership mutation like any other; it does not get its own rules
            // for identity, history or the ledger.
            let collectionStore = CollectionStore(context: context, gameRegistry: gameRegistry)
            let priceRecords = try context.fetch(FetchDescriptor<PriceRecord>())
            let priceObservations = try context.fetch(FetchDescriptor<PriceObservation>())
            let valuations = PortfolioReplaySnapshotBuilder.valuationIndex(
                observations: priceObservations,
                records: priceRecords
            )
            func loadCardsByKey() throws -> (
                cardsByKey: [String: CollectedCard],
                claimedKeys: Set<String>,
                canonicalKeysByLegacy: [String: Set<String>]
            ) {
                let storedCards = try context.fetch(FetchDescriptor<CollectedCard>())
                // `Dictionary(uniqueKeysWithValues:)` traps on a duplicate key,
                // and a duplicate `collectionKey` is a state CloudKit produces
                // on its own. The projection's deterministic representative is
                // the import target; its sibling rows remain in the context and
                // continue contributing their quantity to the next projection.
                let storedProjection = LogicalCollection.project(cards: storedCards) {
                    valuations.priceStorageKey(for: $0)
                }
                var cardsByKey = storedProjection
                    .byKey
                    .mapValues(\.representative)
                // Keep physical-key presence separate from the representative
                // lookup. An ambiguous legacy alias must not resolve to a row,
                // but it still proves that the identity is already claimed. If
                // it were removed from both maps, an import would insert a new
                // physical row under a key that already exists.
                var claimedKeys = Set(storedCards.map(\.collectionKey))
                var canonicalKeysByLegacy: [String: Set<String>] = [:]
                // A pre-Slice-5 export has only the finish-qualified key. If the
                // current store already knows the same printing under its newer
                // treatment-qualified key, make that legacy key an import alias
                // too. Keep the alias only while it is unambiguous; two canonical
                // treatments sharing one legacy identity must not be guessed into
                // one another.
                var ambiguousLegacyKeys = Set<String>()
                for position in storedProjection.positions where !UnverifiedReportKey.hasReport(position.collectionKey) {
                    for legacyKey in MagicTreatmentKeyCodec.legacyCollectionKeys(
                        for: position.collectionKey
                    ) {
                        claimedKeys.insert(legacyKey)
                        canonicalKeysByLegacy[legacyKey, default: []].insert(
                            position.collectionKey
                        )
                        guard !ambiguousLegacyKeys.contains(legacyKey) else { continue }
                        if let existing = cardsByKey[legacyKey],
                           existing.collectionKey != position.collectionKey {
                            cardsByKey.removeValue(forKey: legacyKey)
                            ambiguousLegacyKeys.insert(legacyKey)
                        } else {
                            cardsByKey[legacyKey] = position.representative
                        }
                    }
                }
                // A mixed-version device may have received the canonical
                // ledger lineage before the collection row was rekeyed. Treat
                // those event keys as identity evidence too, otherwise a CSV
                // entry using the legacy key would be written back under that
                // key and split the ledger a second time.
                for eventKey in Set(ledger.read().events.map(\.collectionKey))
                    where !UnverifiedReportKey.hasReport(eventKey) {
                    for legacyKey in MagicTreatmentKeyCodec.legacyCollectionKeys(
                        for: eventKey
                    ) {
                        claimedKeys.insert(legacyKey)
                        canonicalKeysByLegacy[legacyKey, default: []].insert(eventKey)
                        if canonicalKeysByLegacy[legacyKey]?.count ?? 0 > 1 {
                            cardsByKey.removeValue(forKey: legacyKey)
                            ambiguousLegacyKeys.insert(legacyKey)
                        }
                    }
                }
                return (cardsByKey, claimedKeys, canonicalKeysByLegacy)
            }

            let initialIndex = try loadCardsByKey()
            var cardsByKey = initialIndex.cardsByKey
            var claimedKeys = initialIndex.claimedKeys
            var canonicalKeysByLegacy = initialIndex.canonicalKeysByLegacy
            func indexCard(_ card: CollectedCard) {
                cardsByKey[card.collectionKey] = card
                claimedKeys.insert(card.collectionKey)
                for legacyKey in MagicTreatmentKeyCodec.legacyCollectionKeys(
                    for: card.collectionKey
                ) {
                    claimedKeys.insert(legacyKey)
                    canonicalKeysByLegacy[legacyKey, default: []].insert(card.collectionKey)
                    if canonicalKeysByLegacy[legacyKey]?.count == 1 {
                        cardsByKey[legacyKey] = card
                    } else {
                        cardsByKey.removeValue(forKey: legacyKey)
                    }
                }
            }
            // One instant for the whole import, so every row lands on the same side
            // of a day boundary no matter how long the import takes.
            let recordedAt = Date.now
            var inserted = 0
            var merged = 0
            var importedQuantity = 0
            var alreadyImportedEntries = 0
            var completedEntries = 0
            var failedRows: [CollectionCSVImportFailure] = []

            let safeBatchSize = max(1, batchSize)
            var batchStart = 0
            progress?(0, plan.entries.count)
            while batchStart < plan.entries.count {
                guard shouldContinue?() ?? true else {
                    throw CollectionCSVError.importInterrupted(
                        completedEntries: completedEntries,
                        totalEntries: plan.entries.count
                    )
                }
                let batchEnd = min(batchStart + safeBatchSize, plan.entries.count)
                for index in batchStart..<batchEnd {
                    var rowInserted = 0
                    var rowMerged = 0
                    var rowImportedQuantity = 0

                    do {
                        let entry = plan.entries[index]
                        guard gameRegistry.supports(entry.game, .collectionWrite) else {
                            throw CardGameSupportError.unsupportedGame(entry.game)
                        }
                        // A report row is restored only by the report flow,
                        // never merged into or enriched by an import.
                        if UnverifiedReportKey.hasReport(entry.collectionKey)
                            || entry.providerID.hasPrefix(UnverifiedReportKey.providerPrefix) {
                            let report = try validatedImportedReport(entry, adapters: gameImportAdapters)
                            let restored = try collectionStore.restoreImportedReport(
                                entry: entry, report: report, operationID: plan.operationID(for: entry),
                                recordedAt: recordedAt)
                            guard let restored else {
                                alreadyImportedEntries += 1
                                completedEntries += 1
                                context.rollback()
                                continue
                            }
                            guard shouldContinue?() ?? true else {
                                throw CollectionCSVError.importInterrupted(
                                    completedEntries: completedEntries, totalEntries: plan.entries.count)
                            }
                            try collectionStore.validatePendingGameWrites()
                            try context.save()
                            collectionStore.invalidateIdentityAliasCache()
                            claimedKeys.insert(restored.collectionKey)
                            inserted += 1
                            importedQuantity += entry.quantity
                            completedEntries += 1
                            continue
                        }
                        try gameImportAdapters.validate(entry)
                        let localMetadata = try gameImportAdapters.adapter(for: entry.game)?.localMetadata(for: entry)
                        let operationID = plan.operationID(for: entry)
                        let existingOperationEvents = try ledger.events(forOperationID: operationID)
                        guard entry.quantity > 0,
                              entry.quantity <= CollectionQuantityLimits.maximum else {
                            throw CollectionCSVError.quantityOutOfRange(
                                "\(entry.quantity) for \(entry.collectionKey)"
                            )
                        }
                        try validateImportedTreatmentIDs(entry.magicTreatmentIDsRaw)
                        let storedCard: CollectedCard
                        var deltaQuantity = 0
                            // A newer CSV can carry a treatment-qualified key while
                            // the destination store still has its treatment-free
                            // row — and CloudKit can have delivered two physical
                            // rows for one position. Both are ownership-identity
                            // repairs, so both go through the same store the
                            // scanner writes with rather than a second copy of it.
                            //
                            // The index accelerates the common case but is not
                            // treated as a complete identity oracle. Presence
                            // and resolution are separate: an ambiguous legacy
                            // alias still sends the row to the store, where it
                            // fails conservatively instead of being inserted.
                            let candidateKeys = [entry.collectionKey]
                                + MagicTreatmentKeyCodec.legacyCollectionKeys(for: entry.collectionKey)
                            let claimsThisEntry = candidateKeys.contains {
                                claimedKeys.contains($0)
                            }
                            if canonicalKeysByLegacy[entry.collectionKey]?.count ?? 0 > 1 {
                                throw CollectionStoreError.ledgerConflict(
                                    "CSV entry matches multiple treatment identities"
                                )
                            }
                            // A treatment-qualified CSV key carries the identity
                            // needed to rekey a legacy row. Do not replace it with
                            // the legacy alias just because that is the indexed
                            // representative: `CollectionStore` needs the
                            // canonical key to validate and persist the treatment
                            // axis. For a treatment-free entry, resolve an
                            // unambiguous canonical alias when one is present.
                            let entryHasTreatment = !MagicTreatmentKeyCodec
                                .collectionTreatmentIDs(from: entry.collectionKey)
                                .isEmpty
                            let lookupKey = entryHasTreatment
                                ? entry.collectionKey
                                : candidateKeys.compactMap { key in
                                    if let canonicalKeys = canonicalKeysByLegacy[key],
                                       canonicalKeys.count == 1 {
                                        return canonicalKeys.first
                                    }
                                    return cardsByKey[key]?.collectionKey
                                }.first ?? entry.collectionKey
                            var existing = claimsThisEntry
                                ? try collectionStore.card(
                                    forAnyKey: lookupKey,
                                    magicTreatmentIDsRaw: entry.magicTreatmentIDsRaw,
                                    // The import index already resolved the
                                    // legacy/canonical relationship for this
                                    // row. Do not repeat the three-table
                                    // prefix probe once per CSV entry.
                                    resolveLegacyIdentity: false
                                )
                                : nil
                            if claimsThisEntry, existing == nil {
                                throw CollectionStoreError.ledgerConflict(
                                    "CSV entry matches an ambiguous collection identity"
                                )
                            }
                            if let existing {
                                guard existing.cardGame == entry.game, existing.itemKind == entry.itemKind else {
                                    throw GameImportValidationError.invalidOwnershipKey
                                }
                            }
                            if isCertified(entry) {
                                let owner = try collectionStore.certifiedGradedCard(for: entry)
                                guard existing == nil || existing === owner else {
                                    throw CollectionStoreError.ledgerConflict(
                                        "CSV collection key belongs to a different certified object"
                                    )
                                }
                                if let owner, entry.game == .pokemon,
                                   owner.pokemonPrintRun != entry.pokemonPrintRun {
                                    throw GameImportValidationError.invalidOwnershipKey
                                }
                                existing = owner
                            }
                            if entry.itemKind == .rawCard, let existing {
                                guard existing.providerID == entry.providerID,
                                      existing.variant == nil || entry.variant == nil
                                        || existing.variant?.id == entry.variant?.id,
                                      existing.pokemonPrintRun == entry.pokemonPrintRun
                                else { throw GameImportValidationError.invalidOwnershipKey }
                                let storedTreatments = Set(MagicTreatmentKeyCodec.canonicalIDs(from: existing.magicTreatmentIDsRaw))
                                let incomingTreatments = Set(MagicTreatmentKeyCodec.canonicalIDs(from: entry.magicTreatmentIDsRaw))
                                guard storedTreatments.isEmpty || incomingTreatments.isEmpty
                                        || storedTreatments == incomingTreatments
                                else { throw GameImportValidationError.invalidOwnershipKey }
                            }
                            if entry.itemKind != .rawCard, let existing {
                                try validateNonRawOwner(existing, for: entry)
                            }
                            // A replay marker proves that quantity was already
                            // applied, not that conflicting identity is valid.
                            if !existingOperationEvents.isEmpty {
                                guard existingOperationEvents.allSatisfy({
                                    $0.sourceRaw == CollectionActivitySource.csvImport.rawValue
                                        && $0.kindRaw == InventoryEventKind.recordExisting.rawValue
                                }) else {
                                    throw CollectionStoreError.ledgerConflict(
                                        "CSV import operation already exists with different ownership data"
                                    )
                                }
                                alreadyImportedEntries += 1
                                completedEntries += 1
                                // Identity validation can stage read-through
                                // repairs. A replay has no acquisition to save.
                                context.rollback()
                                LocalArtworkOverrideRekeyer.discardPendingFilesAfterRollback(in: context)
                                continue
                            }
                            if let existing {
                                if !existing.allowsQuantityAggregation || isCertified(entry) {
                                    // A non-aggregating row is one physical object. A
                                    // repeated import is metadata refresh, never a second
                                    // ownership event and never a silent quantity repair.
                                } else {
                                    existing.quantity = try CollectionQuantityLimits.checkedAdd(
                                        existing.quantity,
                                        entry.quantity
                                    )
                                    deltaQuantity = entry.quantity
                                }
                                existing.dateAdded = max(existing.dateAdded, entry.dateAdded)
                                if existing.imageURL == nil { existing.imageURL = entry.imageURL }
                                if existing.thumbnailURL == nil { existing.thumbnailURL = entry.thumbnailURL }
                                if existing.magicTreatmentIDsRaw.isEmpty {
                                    existing.magicTreatmentIDsRaw = MagicTreatmentKeyCodec.storedIDs(
                                        from: entry.magicTreatmentIDsRaw
                                    )
                                }
                                if existing.itemKind != .rawCard,
                                   entry.itemKind != .rawCard,
                                   existing.justTCGVariantID == nil,
                                   let marketVariantID = entry.justTCGVariantID {
                                    let apiVersion = entry.justTCGAPIVersion
                                        ?? (entry.itemKind == .gradedCard ? "v2" : "v1")
                                    try PriceIdentityLineageMigration.promoteUnboundPriceIdentity(
                                        for: existing,
                                        toMarketVariantID: marketVariantID,
                                        apiVersion: apiVersion,
                                        in: context
                                    )
                                }
                                if existing.justTCGCardID == nil { existing.justTCGCardID = entry.justTCGCardID }
                                if existing.justTCGVariantID == nil { existing.justTCGVariantID = entry.justTCGVariantID }
                                if existing.justTCGAPIVersion == nil { existing.justTCGAPIVersion = entry.justTCGAPIVersion }
                                if existing.catalogProviderID == nil {
                                    existing.catalogProviderID = entry.catalogProviderID
                                }
                                if existing.magicTreatmentQualifiers.isEmpty,
                                   !entry.magicTreatmentQualifiers.isEmpty {
                                    existing.magicTreatmentQualifiers = entry.magicTreatmentQualifiers
                                }
                                if existing.magicContentKindRaw == MagicContentKind.regular.rawValue,
                                   entry.magicContentKindRaw != MagicContentKind.regular.rawValue {
                                    existing.magicContentKindRaw = entry.magicContentKindRaw
                                }
                                storedCard = existing
                                rowMerged += 1
                            } else {
                                let card = CollectedCard(
                                    collectionKey: entry.collectionKey,
                                    game: entry.game,
                                    providerID: entry.providerID,
                                    name: entry.name,
                                    setName: entry.setName,
                                    setCode: entry.setCode,
                                    cardNumber: entry.cardNumber,
                                    rarity: entry.rarity,
                                    imageURL: entry.imageURL,
                                    thumbnailURL: entry.thumbnailURL,
                                    variant: entry.variant,
                                    variantResolution: .imported,
                                    identityResolution: .imported,
                                    quantity: entry.quantity,
                                    dateAdded: entry.dateAdded,
                                    magicTreatments: entry.magicTreatmentIDsRaw.compactMap(MagicTreatment.init(id:)),
                                    magicTreatmentQualifiers: entry.magicTreatmentQualifiers,
                                    magicContentKind: MagicContentKind(rawValue: entry.magicContentKindRaw) ?? .regular
                                )
                                // What kind of object this is, and — for a slab — the grade the
                                // export stated. The vendor's variant UUID is not known from a
                                // CSV and is adopted later, when pricing resolves it.
                                card.itemKindRaw = entry.itemKind.rawValue
                                card.gradingCompanyRaw = entry.gradingCompany?.rawValue
                                card.gradeRaw = entry.grade?.value
                                card.gradeLabel = entry.grade?.label
                                card.gradingQualifier = entry.grade?.qualifier
                                card.pokemonPrintRunRaw = entry.pokemonPrintRun?.rawValue
                                card.justTCGCardID = entry.justTCGCardID
                                card.justTCGVariantID = entry.justTCGVariantID
                                card.justTCGAPIVersion = entry.justTCGAPIVersion
                                card.certificationNumber = entry.certificationNumber
                                card.marketRegionRaw = entry.marketRegionRaw
                                card.catalogProviderID = entry.catalogProviderID
                                // Preserve an unknown future content-kind string even
                                // though the current computed enum projects it to regular.
                                card.magicContentKindRaw = entry.magicContentKindRaw
                                context.insert(card)
                                storedCard = card
                                deltaQuantity = entry.quantity
                                rowInserted += 1
                            }

                            if let localMetadata {
                                storedCard.applyCatalogMetadata(localMetadata, fillMissingOnly: true)
                            }

                            if let amount = entry.importedMarketPriceUSD {
                                priceStore.storeImported(
                                    amount: amount,
                                    sourceUpdatedAt: entry.importedPriceAsOf,
                                    game: entry.game,
                                    printingID: storedCard.priceStorageID,
                                    variantID: storedCard.variantID,
                                    at: recordedAt,
                                    treatmentIDs: storedCard.priceTreatmentIDs
                                )
                            }

                            // After the price, so the event is stamped with the value the
                            // import just established rather than with nothing.
                            //
                            // `recordExisting`, not `initialBalance`: a CSV describes a
                            // collection the person already had, but it is new to the app
                            // today, so it belongs in today's reconciliation. Left out, a
                            // seven-thousand-dollar import would surface as Unexplained — a
                            // lie about what the system knows. The CSV's own acquisition date
                            // is kept as `acquiredAt`; recorded and acquired are not the same
                            // fact.
                            if deltaQuantity > 0 {
                                let outcome = ledger.record(
                                    storedCard,
                                    kind: .recordExisting,
                                    source: .csvImport,
                                    deltaQuantity: deltaQuantity,
                                    operationID: operationID,
                                    occurredAt: recordedAt,
                                    acquiredAt: entry.dateAdded
                                )
                                switch outcome {
                                case .appended:
                                    break
                                case .duplicate:
                                    throw CollectionStoreError.ledgerConflict("CSV import operation already exists")
                                case let .conflict(defect):
                                    throw CollectionStoreError.ledgerConflict(defect.detail)
                                case let .unreadableStore(defect):
                                    throw CollectionStoreError.ledgerConflict(defect.detail)
                                }
                                _ = try collectionStore.appendActivity(
                                    storedCard,
                                    source: .csvImport,
                                    kind: .added,
                                    deltaQuantity: deltaQuantity,
                                    ledgerOperationIDs: [operationID],
                                    occurredAt: recordedAt
                                )
                                rowImportedQuantity += deltaQuantity
                            }
                        // Commit each row. `ModelContext.rollback()` is context-wide,
                        // so a batch save cannot safely isolate a malformed row from
                        // its valid siblings. `batchSize` remains the progress and
                        // scheduling granularity, not the durability boundary.
                        guard shouldContinue?() ?? true else {
                            throw CollectionCSVError.importInterrupted(
                                completedEntries: completedEntries,
                                totalEntries: plan.entries.count
                            )
                        }
                        try collectionStore.validatePendingGameWrites()
                        try context.save()
                        collectionStore.invalidateIdentityAliasCache()
                        // Publish only durable row/alias changes. Keeping the
                        // indexes untouched until save avoids full-container
                        // copy-on-write snapshots and rollback restoration per row.
                        cardsByKey[entry.collectionKey] = storedCard
                        claimedKeys.insert(entry.collectionKey)
                        indexCard(storedCard)
                        inserted += rowInserted
                        merged += rowMerged
                        importedQuantity += rowImportedQuantity
                        completedEntries += 1
                    } catch {
                        if let csvError = error as? CollectionCSVError,
                           case .importInterrupted = csvError {
                            throw csvError
                        }
                        failedRows.append(
                            CollectionCSVImportFailure(
                                collectionKey: plan.entries[index].collectionKey,
                                detail: error.localizedDescription,
                                entry: plan.entries[index]
                            )
                        )
                        context.rollback()
                    }
                }
                progress?(batchEnd, plan.entries.count)
                batchStart = batchEnd
            }

            return CollectionCSVImportResult(
                insertedEntries: inserted,
                mergedEntries: merged,
                importedQuantity: importedQuantity,
                totalQuantity: plan.totalQuantity,
                skippedRows: plan.skippedRows,
                alreadyImportedEntries: alreadyImportedEntries,
                failedRows: failedRows
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    /// UI imports get their own model actor and context. The synchronous
    /// overload above remains useful for deterministic tests and callers that
    /// intentionally own a context; production import work must not share the
    /// main actor with scanner mutations or price refresh checkpoints.
    static func applyIsolated(
        _ plan: CollectionCSVImportPlan,
        to container: ModelContainer,
        batchSize: Int = 100,
        exclusiveToken: UUID,
        gameRegistry: CardGameRegistry = .standard,
        gameImportAdapters: GameImportAdapterRegistry = try! .init(adapters: []),
        progress: (@Sendable (Int, Int) -> Void)? = nil,
        shouldContinue: (@Sendable () -> Bool)? = nil
    ) async throws -> CollectionCSVImportResult {
        let importer = await CollectionCSVImportActor.makeBackground(modelContainer: container)
        return try await importer.apply(
            plan,
            exclusiveToken: exclusiveToken,
            batchSize: batchSize,
            gameRegistry: gameRegistry,
            gameImportAdapters: gameImportAdapters,
            progress: progress,
            shouldContinue: shouldContinue
        )
    }

    private static func entries(from row: [String: String], isPortfolioExport: Bool) -> [CollectionCSVEntry] {
        if isPortfolioExport {
            return portfolioEntries(from: row)
        }

        guard let providerID = value(["provider_id", "scryfall_uuid", "tcgdex_id"], in: row), !providerID.isEmpty,
              let name = value(["card_name", "name", "english_card_name"], in: row), !name.isEmpty else {
            return []
        }
        let catalogProviderID = nonempty(value(["catalog_provider_id"], in: row))
        let explicitCollectionKey = nonempty(value(["collection_key"], in: row))

        let isScryfallExport = !(row["scryfall_uuid"] ?? "").isEmpty
        let game: CardGame
        if let explicitGame = nonempty(row["game"]) {
            game = importedGame(explicitGame)
        } else {
            game = isScryfallExport ? .magic : .pokemon
        }
        guard isSupportedLanguage(value(["language", "lang", "source_language"], in: row)) else { return [] }
        let setName = value(["set_name"], in: row) ?? "Unknown Set"
        let setCode = value(["set_code", "set"], in: row) ?? ""
        let cardNumber = canonicalImportedCardNumber(
            value(["card_number", "collector_number", "local_id"], in: row) ?? "",
            game: game
        )
        let rarity = nonempty(value(["rarity"], in: row))
        let importedDate = value(["date_added"], in: row).flatMap { ISO8601DateFormatter().date(from: $0) } ?? .now
        let suppliedImage = nonempty(value(["image_url"], in: row))
        let suppliedThumbnail = nonempty(value(["thumbnail_url"], in: row))
        let imageURL = suppliedImage ?? scryfallImageURL(id: providerID, version: "normal", game: game)
        let thumbnailURL = suppliedThumbnail ?? scryfallImageURL(id: providerID, version: "small", game: game)
        let treatmentQualifiers = decodedTreatmentQualifiers(
            value(["magic_treatment_qualifiers", "treatment_qualifiers"], in: row)
        )
        let contentKindRaw = importedContentKindRaw(
            value(["magic_content_kind", "content_kind"], in: row)
        )

        let quantities: [(variant: PhysicalVariant?, quantity: Int)]
        if isScryfallExport {
            quantities = [
                (.nonfoil, positiveInt(value(["quantity"], in: row))),
                (.foil, positiveInt(value(["foil_quantity"], in: row)))
            ]
        } else {
            quantities = [(importedVariant(
                id: value(["finish", "variant_id"], in: row),
                label: value(["finish_name", "variant", "finish_label"], in: row)
            ), positiveInt(value(["quantity"], in: row)))]
        }
        let printRun = importedPrintRun(value(["pokemon_print_run", "edition"], in: row))
        let marketCardID = value(["justtcg_card_id"], in: row)
        let marketVariantID = value(["justtcg_variant_id"], in: row)
        let marketAPIVersion = value(["justtcg_api_version"], in: row)
        let certificationNumber = value(["certification_number"], in: row)
        let marketRegion = value(["market_region"], in: row)
        let treatmentIDs = decodedTreatmentIDs(value(["magic_treatment_ids"], in: row))
        let itemKind = CollectionItemKind(
            rawValue: value(["item_kind"], in: row) ?? ""
        ) ?? .rawCard
        let gradingCompany = value(["grading_company"], in: row).flatMap(GradingCompany.named)
        let grade = gradingCompany.map { _ in
            CardGrade(
                value: value(["grade"], in: row),
                label: value(["grade_label"], in: row),
                qualifier: value(["grading_qualifier"], in: row)
            )
        }
        // Both quantity formats use the same source metadata and key builder.
        // In particular, scryfall_uuid is an ID-column alias, not permission to
        // discard item-kind, grading, print-run, or marketplace evidence.
        return quantities.filter { $0.quantity > 0 }.map { value in
            makeEntry(
                game: game, providerID: providerID, catalogProviderID: catalogProviderID,
                explicitCollectionKey: explicitCollectionKey,
                name: name, setName: setName,
                setCode: setCode, cardNumber: cardNumber, rarity: rarity,
                imageURL: imageURL, thumbnailURL: thumbnailURL,
                variant: value.variant, quantity: value.quantity, dateAdded: importedDate,
                itemKind: itemKind,
                gradingCompany: gradingCompany,
                grade: grade,
                pokemonPrintRun: printRun,
                justTCGCardID: marketCardID,
                justTCGVariantID: marketVariantID,
                justTCGAPIVersion: marketAPIVersion,
                certificationNumber: certificationNumber,
                marketRegionRaw: marketRegion,
                magicTreatmentIDs: treatmentIDs,
                magicTreatmentQualifiers: treatmentQualifiers,
                magicContentKindRaw: contentKindRaw
            )
        }.map { entry in
            var entry = entry
            entry.unverifiedReportJSON = nonempty(value(["unverified_report"], in: row))
            return entry
        }
    }

    /// A report row must carry a readable report that names the same report
    /// as its key, in the state its key says it is in. A linked row's verified
    /// identity must also be a valid catalog printing and finish.
    static func validatedImportedReport(
        _ entry: CollectionCSVEntry, adapters: GameImportAdapterRegistry
    ) throws -> UnverifiedReport {
        guard entry.game == .pokemon, entry.itemKind == .rawCard,
              let json = entry.unverifiedReportJSON,
              let report = UnverifiedReport.decode(json), report.isUnderstood,
              UnverifiedReportKey.reportToken(in: entry.collectionKey) == report.reportID.uuidString.lowercased() else {
            throw CollectionCSVError.unverifiedReportImport
        }
        if UnverifiedReportKey.isUnverified(entry.collectionKey) {
            guard report.linkedAt == nil,
                  entry.collectionKey == CollectionStore.unverifiedCollectionKey(for: report.reportID),
                  entry.providerID == UnverifiedReportKey.providerID(reportID: report.reportID) else {
                throw CollectionCSVError.unverifiedReportImport
            }
        } else {
            guard report.linkedAt != nil, !entry.providerID.hasPrefix(UnverifiedReportKey.providerPrefix),
                  let marker = entry.collectionKey.range(of: UnverifiedReportKey.linkedMarker, options: .backwards) else {
                throw CollectionCSVError.unverifiedReportImport
            }
            var verified = entry
            verified.collectionKey = String(entry.collectionKey[..<marker.lowerBound])
            verified.unverifiedReportJSON = nil
            try adapters.validate(verified)
        }
        return report
    }

    private static func importedGame(_ value: String) -> CardGame {
        let game = CardGame(rawValue: value)
        if let descriptor = CardGameRegistry.standard.games(supporting: [])
            .compactMap({ CardGameRegistry.standard.descriptor(for: $0) })
            .first(where: { $0.displayName.caseInsensitiveCompare(game.rawValue) == .orderedSame }) {
            return descriptor.game
        }
        return game.rawValue == "magic: the gathering" ? .magic : game
    }

    private static func portfolioEntries(from row: [String: String]) -> [CollectionCSVEntry] {
        let category = value(["category"], in: row)?.lowercased()
        let game: CardGame
        if let explicitGame = nonempty(row["game"]) {
            game = importedGame(explicitGame)
        } else {
            guard let category else { return [] }
            switch importedGame(category) {
            case .pokemon: game = .pokemon
            case .magic: game = .magic
            default: return []
            }
        }

        guard positiveInt(value(["quantity"], in: row)) > 0,
              value(["watchlist"], in: row)?.lowercased() != "true" else {
            return []
        }

        // Graded slabs used to be dropped here. That was correct when the app
        // had no way to represent one — importing them would have produced raw
        // rows claiming to be something they are not — but it no longer is.
        let rawGrade = value(["grade"], in: row)
        let graded = ImportedGradeParser.isGraded(rawGrade)
            ? rawGrade.flatMap(ImportedGradeParser.parse)
            : nil
        // A grade string that cannot be read is still a graded card, and
        // importing it as a raw one would silently merge a slab into the raw
        // copy's quantity. Skipping keeps it visible in the skipped-rows export.
        if ImportedGradeParser.isGraded(rawGrade), graded == nil { return [] }

        guard let rawName = value(["product_name"], in: row),
              let setName = value(["set"], in: row) else {
            return []
        }
        guard !isUnsupportedPortfolioLanguage(
            game: game,
            setName: setName,
            productName: rawName
        ) else { return [] }
        let cardNumber = canonicalImportedCardNumber(
            value(["card_number"], in: row) ?? "",
            game: game
        )
        let isSealed = isSealedOrAccessory(rawName, cardNumber: cardNumber)

        let name = cleanedPortfolioName(rawName, cardNumber: cardNumber, game: game)
        let variant = portfolioVariant(
            value(["variance"], in: row),
            productName: rawName,
            game: game
        )
        let providerID = syntheticProviderID(
            game: game,
            setName: setName,
            cardNumber: cardNumber,
            name: name
        )
        let quantity = positiveInt(value(["quantity"], in: row))
        let importedPrice = portfolioMarketPrice(in: row)

        return [makeEntry(
            game: game,
            providerID: providerID,
            explicitCollectionKey: nonempty(value(["collection_key"], in: row)),
            name: name,
            setName: setName,
            setCode: setName,
            cardNumber: cardNumber,
            rarity: nil,
            imageURL: nil,
            thumbnailURL: nil,
            // A slab still has the underlying card's stated physical finish.
            // Empty/unknown evidence is never recovered from market listings.
            // Sealed products have no physical card finish.
            variant: isSealed ? nil : variant,
            importedMarketPriceUSD: importedPrice?.amount,
            importedPriceAsOf: importedPrice?.asOf,
            quantity: quantity,
            dateAdded: .now,
            itemKind: graded != nil ? .gradedCard : (isSealed ? .sealedProduct : .rawCard),
            gradingCompany: graded?.company,
            grade: graded?.grade
        )]
    }

    private static func makeEntry(
        game: CardGame,
        providerID: String,
        catalogProviderID: String? = nil,
        explicitCollectionKey: String? = nil,
        name: String,
        setName: String,
        setCode: String,
        cardNumber: String,
        rarity: String?,
        imageURL: String?,
        thumbnailURL: String?,
        variant: PhysicalVariant?,
        importedMarketPriceUSD: Double? = nil,
        importedPriceAsOf: Date? = nil,
        quantity: Int,
        dateAdded: Date,
        itemKind: CollectionItemKind = .rawCard,
        gradingCompany: GradingCompany? = nil,
        grade: CardGrade? = nil,
        pokemonPrintRun: PokemonPrintRun? = nil,
        justTCGCardID: String? = nil,
        justTCGVariantID: String? = nil,
        justTCGAPIVersion: String? = nil,
        certificationNumber: String? = nil,
        marketRegionRaw: String? = nil,
        magicTreatmentIDs: [String] = [],
        magicTreatmentQualifiers: [String: String] = [:],
        magicContentKindRaw: String = MagicContentKind.regular.rawValue
    ) -> CollectionCSVEntry {
        let canonicalCardNumber = canonicalImportedCardNumber(cardNumber, game: game)
        let resolvedPrintRun = pokemonPrintRun
            ?? (game == .pokemon && variant?.id == PhysicalVariant.firstEdition.id ? .firstEdition : nil)
        let resolvedVariant = game == .pokemon && variant?.id == PhysicalVariant.firstEdition.id ? nil : variant
        let resolvedTreatmentIDs: [String]
        switch itemKind {
        case .rawCard:
            resolvedTreatmentIDs = resolvedVariant.map {
                applicableTreatmentIDs(magicTreatmentIDs, for: $0)
            } ?? []
        case .gradedCard, .sealedProduct:
            resolvedTreatmentIDs = MagicTreatmentKeyCodec.storedIDs(from: magicTreatmentIDs)
        }
        let treatmentModels = resolvedTreatmentIDs.compactMap(MagicTreatment.init(id:))
        let resolvedTreatmentIDsSet = Set(
            MagicTreatmentKeyCodec.canonicalIDs(from: resolvedTreatmentIDs)
        )
        let resolvedTreatmentQualifiers = MagicTreatmentKeyCodec.storedQualifiers(
            from: magicTreatmentQualifiers
        ).filter { resolvedTreatmentIDsSet.contains($0.key) }
        let resolvedCertificationNumber = nonempty(certificationNumber)
        let resolvedQuantity = itemKind == .gradedCard && resolvedCertificationNumber != nil
            ? 1
            : quantity
        let baseKey = game == .pokemon ? providerID : "\(game.rawValue):\(providerID)"
        let alreadyNamespacedKey: String? =
            // A legacy row may carry a previously namespaced provider id and
            // a later export may also expose catalog metadata. Preserve the
            // provider id when the explicit collection_key column is absent;
            // it was already the canonical collection identity in that file.
            // A sealed row with marketplace ids is the exception: prefer
            // those production identities so import cannot preserve a stale
            // alias over the canonical sealed lineage.
            !(itemKind == .sealedProduct && justTCGCardID != nil)
            && (providerID.hasPrefix("graded:") || providerID.hasPrefix("sealed:"))
            ? providerID
            : nil
        func unboundGradedKey(includeFinish: Bool = true, includePrintRun: Bool = true) -> String {
            let fragment = gradingCompany.map { "\($0.rawValue)|\(grade?.identityFragment ?? "")" } ?? "unknown"
            var base = "graded:\(baseKey)#\(fragment)"
            if includeFinish, let resolvedVariant { base += ":finish:\(resolvedVariant.id)" }
            if includePrintRun, game == .pokemon, let resolvedPrintRun { base += ":run:\(resolvedPrintRun.rawValue)" }
            if let resolvedCertificationNumber { base += ":cert:\(resolvedCertificationNumber)" }
            return game == .magic
                ? MagicTreatmentKeyCodec.appendCollectionSuffix(to: base, treatments: treatmentModels)
                : base
        }
        let key: String
        switch itemKind {
        case .rawCard:
            // Unchanged. Every row imported before this existed keeps its key.
            let finishKey = MagicTreatmentKeyCodec.finishQualifiedCollectionKey(
                base: baseKey,
                game: game,
                finish: resolvedVariant,
                treatments: treatmentModels
            )
            key = resolvedPrintRun.map { "\(finishKey)@\($0.rawValue)" } ?? finishKey

        case .gradedCard:
            // A CSV has no vendor variant UUID, so the key is built from what
            // the export actually states: grader, grade, label and qualifier.
            // Enough to keep a PSA 10 apart from a PSA 10 OC and from the raw
            // copy — and the UUID is adopted later when pricing resolves it.
            if let alreadyNamespacedKey {
                key = alreadyNamespacedKey
            } else if let justTCGVariantID {
                key = CollectedCard.gradedCollectionKey(
                    game: game,
                    underlyingPrintingID: catalogProviderID ?? providerID,
                    variantUUID: justTCGVariantID,
                    certificationNumber: resolvedCertificationNumber,
                    pokemonPrintRun: resolvedPrintRun,
                    magicTreatments: treatmentModels
                )
            } else {
                key = unboundGradedKey()
            }

        case .sealedProduct:
            // No collector number to work with, so set plus product name is the
            // identity. The namespace is what stops a booster box from ever
            // sharing a row with a card of the same name.
            if let alreadyNamespacedKey {
                key = alreadyNamespacedKey
            } else if let justTCGCardID {
                key = CollectedCard.sealedCollectionKey(
                    game: game,
                    productUUID: justTCGCardID,
                    variantUUID: justTCGVariantID ?? justTCGCardID,
                    magicTreatments: treatmentModels
                )
            } else {
                let base = "sealed:\(baseKey)"
                key = game == .magic
                    ? MagicTreatmentKeyCodec.appendCollectionSuffix(
                        to: base,
                        treatments: treatmentModels
                    )
                    : base
            }
        }

        var entry = CollectionCSVEntry(
            collectionKey: explicitCollectionKey ?? key,
            game: game,
            providerID: providerID,
            catalogProviderID: catalogProviderID,
            name: name,
            setName: setName,
            setCode: setCode,
            cardNumber: canonicalCardNumber,
            rarity: rarity,
            imageURL: imageURL,
            thumbnailURL: thumbnailURL,
            variant: resolvedVariant,
            magicTreatmentIDsRaw: resolvedTreatmentIDs,
            magicTreatmentQualifiers: resolvedTreatmentQualifiers,
            magicContentKindRaw: magicContentKindRaw,
            importedMarketPriceUSD: importedMarketPriceUSD,
            importedPriceAsOf: importedPriceAsOf,
            quantity: resolvedQuantity,
            dateAdded: dateAdded,
            itemKind: itemKind,
            gradingCompany: gradingCompany,
            grade: grade,
            pokemonPrintRun: resolvedPrintRun,
            justTCGCardID: justTCGCardID,
            justTCGVariantID: justTCGVariantID,
            justTCGAPIVersion: justTCGAPIVersion,
            certificationNumber: resolvedCertificationNumber,
            marketRegionRaw: marketRegionRaw
        )
        if itemKind != .rawCard, let explicitCollectionKey {
            let prefix = itemKind == .gradedCard ? "graded:" : "sealed:"
            var allowed = Set([key])
            if providerID.hasPrefix(prefix) { allowed.insert(providerID) }
            if itemKind == .gradedCard {
                for includeFinish in [false, true] {
                    for includePrintRun in [false, true] {
                        allowed.insert(unboundGradedKey(includeFinish: includeFinish, includePrintRun: includePrintRun))
                    }
                }
                if let gradingCompany, let grade {
                    allowed.insert(CollectedCard.scannedGradedCollectionKey(game: game,
                        underlyingPrintingID: catalogProviderID ?? providerID, company: gradingCompany,
                        grade: grade, certificationNumber: resolvedCertificationNumber,
                        pokemonPrintRun: resolvedPrintRun, magicTreatments: treatmentModels))
                }
            } else {
                let base = "sealed:\(baseKey)"
                allowed.insert(game == .magic
                    ? MagicTreatmentKeyCodec.appendCollectionSuffix(to: base, treatments: treatmentModels) : base)
            }
            for candidate in Array(allowed) {
                allowed.formUnion(MagicTreatmentKeyCodec.legacyCollectionKeys(for: candidate))
            }
            // Certificates retain older opaque graded aliases. Their physical
            // owner is validated separately, including before replay detection.
            let certifiedAlias = itemKind == .gradedCard && resolvedCertificationNumber != nil
                && explicitCollectionKey.hasPrefix(prefix)
            entry.conflictingSourceIdentity = !allowed.contains(explicitCollectionKey) && !certifiedAlias
        }
        return entry
    }

    private static func importedVariant(id: String?, label: String?) -> PhysicalVariant? {
        let raw = nonempty(id) ?? nonempty(label)
        guard let raw else { return nil }
        let normalized = raw.lowercased().replacingOccurrences(of: " ", with: "")
        switch normalized {
        case "normal": return .normal
        case "nonfoil", "non-foil": return .nonfoil
        case "foil": return .foil
        case "holo", "holofoil": return .holo
        case "reverse", "reverseholo", "reverseholofoil": return .reverse
        case "etched", "etchedfoil": return .etched
        case "firstedition", "1stedition": return .firstEdition
        case "pokeball", "pokéball": return .pokeBall
        case "masterball": return .masterBall
        default:
            return PhysicalVariant(id: raw, label: nonempty(label) ?? raw.capitalized)
        }
    }

    private static func importedPrintRun(_ value: String?) -> PokemonPrintRun? {
        guard let value else { return nil }
        switch CatalogIdentityNormalization.canonicalText(value) {
        case "first edition", "1st edition": return .firstEdition
        case "shadowless": return .shadowless
        case "unlimited": return .unlimited
        default: return PokemonPrintRun(rawValue: value)
        }
    }

    private static func scryfallImageURL(id: String, version: String, game: CardGame) -> String? {
        guard game == .magic else { return nil }
        return "https://api.scryfall.com/cards/\(id)?format=image&version=\(version)"
    }

    private static func portfolioVariant(
        _ value: String?,
        productName: String,
        game: CardGame
    ) -> PhysicalVariant? {
        let lowerName = productName.lowercased()
        if lowerName.contains("master ball pattern") { return .masterBall }
        if lowerName.contains("master ball)") { return .masterBall }
        if lowerName.contains("poke ball pattern") || lowerName.contains("poke ball)") { return .pokeBall }
        if lowerName.contains("dusk ball)") { return PhysicalVariant(id: "duskBall", label: "Dusk Ball") }
        if lowerName.contains("friend ball)") { return PhysicalVariant(id: "friendBall", label: "Friend Ball") }
        if lowerName.contains("quick ball)") { return PhysicalVariant(id: "quickBall", label: "Quick Ball") }
        if lowerName.contains("love ball)") { return PhysicalVariant(id: "loveBall", label: "Love Ball") }

        let normalized = value?.lowercased().replacingOccurrences(of: " ", with: "") ?? ""
        switch (game, normalized) {
        case (.magic, "normal"): return .nonfoil
        case (.magic, "foil"): return .foil
        case (.magic, "etched"), (.magic, "etchedfoil"): return .etched
        case (.pokemon, "normal"): return .normal
        case (.pokemon, "holofoil"), (.pokemon, "foil"): return .holo
        case (.pokemon, "reverseholofoil"): return .reverse
        case (.pokemon, "pokeballreverseholo"): return .pokeBall
        case (.pokemon, "1stedition"): return .firstEdition
        default:
            return importedVariant(id: value, label: value)
        }
    }

    private static func cleanedPortfolioName(_ value: String, cardNumber: String, game: CardGame) -> String {
        guard game == .pokemon else { return value }
        // These treatments are promoted into first-class variants above. Leave
        // every other parenthetical exactly as the source supplied it.
        let name = [
            " (Poke Ball Pattern)", " (Master Ball Pattern)",
            " (Poke Ball)", " (Master Ball)", " (Dusk Ball)",
            " (Friend Ball)", " (Quick Ball)", " (Love Ball)"
        ]
            .reduce(value) { name, suffix in name.replacingOccurrences(of: suffix, with: "") }
        return strippingTrailingCardNumber(from: name, cardNumber: cardNumber)
    }

    /// The export repeats the collector number on the end of the product name,
    /// and the separator it uses is not fixed: `Pikachu - 25`, `Pikachu – 025`,
    /// `Pikachu #25`, `Pikachu 25`. Removing it by exact string match handled
    /// exactly one of those spellings and silently left the rest embedded in the
    /// name — and the name is what the synthetic identity, catalog matching and
    /// artwork lookup all key on, so a stray separator turned into a row that
    /// could never resolve and a search query for "Basic Lightning Energy4".
    ///
    /// Only a trailing token that *is* this row's collector number is removed.
    /// A name that genuinely ends in a number, like `Battle Academy 2024`, is
    /// left exactly as the source supplied it.
    private static let trailingCardNumberRegex = try! NSRegularExpression(
        pattern: #"\s*[-–—#]?\s*([A-Za-z]{0,2}[0-9]{1,4}[A-Za-z]?)\s*$"#,
        options: []
    )

    private static func strippingTrailingCardNumber(
        from name: String,
        cardNumber: String
    ) -> String {
        let target = CatalogIdentityNormalization.localNumber(cardNumber).lowercased()
        guard !target.isEmpty else {
            return name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        guard let match = trailingCardNumberRegex.firstMatch(in: name, options: [], range: range),
              let tokenRange = Range(match.range(at: 1), in: name),
              let matchRange = Range(match.range, in: name),
              CatalogIdentityNormalization
                .localNumber(String(name[tokenRange]))
                .lowercased() == target,
              matchRange.lowerBound != name.startIndex else {
            return name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(name[name.startIndex..<matchRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func syntheticProviderID(
        game: CardGame,
        setName: String,
        cardNumber: String,
        name: String
    ) -> String {
        let identity = [game.rawValue, setName.lowercased(), cardNumber.lowercased(), name.lowercased()]
            .joined(separator: "|")
        return "csv:\(Data(identity.utf8).base64EncodedString())"
    }

    private static func isSealedOrAccessory(_ name: String, cardNumber: String) -> Bool {
        guard cardNumber.isEmpty else { return false }
        let lower = name.lowercased()
        let productTerms = [
            "elite trainer box", "booster", "bundle", " collection",
            "battle deck", "mini tin", "token"
        ]
        return productTerms.contains { lower.contains($0) }
    }

    private static func isSupportedLanguage(_ value: String?) -> Bool {
        guard let value = nonempty(value)?.lowercased() else { return true }
        return ["en", "eng", "english"].contains(value)
    }

    private static func isUnsupportedPortfolioLanguage(
        game: CardGame,
        setName: String,
        productName: String
    ) -> Bool {
        let combined = "\(setName) \(productName)".lowercased()
        return combined.contains("japanese") || combined.contains("japan import")
    }

    // A list of Japanese-exclusive Pokémon sets used to be excluded here —
    // Inferno X, Terastal Festival ex, Mega Brave and the rest. That was right
    // while the app could not identify them: importing produced rows it could
    // never resolve or price.
    //
    // It is not right any more. Those are exactly the sets the catalog
    // normalizer now routes to TCGdex's `ja` edition, where they resolve to real
    // cards with artwork and numbering and carry Cardmarket prices. Excluding
    // them here meant the app supported a set it refused to let anyone import.

    private static func portfolioMarketPrice(
        in row: [String: String]
    ) -> (amount: Double, asOf: Date?)? {
        let fields = row.filter { $0.key.hasPrefix("market_price") }
        // The supported portfolio export has one USD Market Price column,
        // optionally labeled "Market Price (As of YYYY-MM-DD)". Other price
        // columns or explicit foreign currency must not establish a USD value.
        guard fields.count == 1, let field = fields.first,
              field.key.range(of: #"^market_price(?:_\(as_of_\d{4}_\d{2}_\d{2}\))?$"#,
                  options: .regularExpression) != nil,
              ["currency", "currency_code"].compactMap({ nonempty(row[$0]) })
                .allSatisfy({ $0.uppercased() == "USD" }),
              let amount = currencyAmount(field.value),
              amount.isFinite, amount >= 0 else {
            return nil
        }
        let asOf = dateEmbedded(in: field.key)
        guard field.key == "market_price" || asOf != nil else { return nil }
        return (amount, asOf)
    }

    private static func currencyAmount(_ value: String) -> Double? {
        // Validate before removing known formatting. Stripping arbitrary
        // characters turns decimal commas, currency and malformed text into
        // plausible but incorrect USD prices.
        guard value.range(of: #"^\$?(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.[0-9]+)?$"#,
            options: .regularExpression) != nil else { return nil }
        let cleaned = value.replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
        return Double(cleaned)
    }

    private static func dateEmbedded(in value: String) -> Date? {
        guard let match = value.range(
            of: #"\d{4}_\d{2}_\d{2}"#,
            options: .regularExpression
        ) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy_MM_dd"
        return formatter.date(from: String(value[match]))
    }

    private static func positiveInt(_ value: String?) -> Int {
        max(0, Int(value ?? "") ?? 0)
    }

    private static func isCertified(_ entry: CollectionCSVEntry) -> Bool {
        entry.itemKind == .gradedCard
            && !(entry.certificationNumber?.isEmpty ?? true)
    }

    private static func encodedTreatmentIDs(_ ids: [String]) -> String {
        let normalized = MagicTreatmentKeyCodec.storedIDs(from: ids)
        guard let data = try? JSONEncoder().encode(normalized) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodedTreatmentIDs(_ value: String?) -> [String] {
        guard let value = nonempty(value),
              let data = value.data(using: .utf8),
              let ids = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return MagicTreatmentKeyCodec.storedIDs(from: ids)
    }

    /// Catalog artifacts are the only forward-compatible import authority. An
    /// arbitrary spreadsheet string such as `surge foil` must not silently become
    /// a new identity, while a future id already present in the bundled artifact
    /// may pass through an older build as unclassified evidence.
    private static func validateImportedTreatmentIDs(_ ids: [String]) throws {
        guard !ids.isEmpty else { return }
        let bundledArtifactIDs = Set(
            MagicTreatmentCatalogStore.bundledDefault.artifact.entries
                .flatMap { $0.treatments }
                .map(normalizedTreatmentID)
                .filter { !$0.isEmpty }
        )
        for rawID in ids {
            let normalized = normalizedTreatmentID(rawID)
            guard let treatment = MagicTreatment(id: rawID) else {
                throw CollectionCSVError.invalidTreatmentID(rawID)
            }
            let isModeled = MagicTreatment.modelled.contains(treatment)
            guard isModeled || bundledArtifactIDs.contains(normalized) else {
                throw CollectionCSVError.invalidTreatmentID(rawID)
            }
        }
    }

    private static func normalizedTreatmentID(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Magic collector numbers may carry a letter suffix (`523b`, `525a`).
    /// Keep the suffix while removing only numeric padding, matching the
    /// completion/ownership canonicalizer so a CSV cannot create a second
    /// identity for `0523a`. Pokémon keeps its provider-local zero padding.
    private static func canonicalImportedCardNumber(
        _ value: String,
        game: CardGame
    ) -> String {
        guard game == .magic else { return value }
        return SetCompletionCalculator.canonicalNumber(value) ?? value
    }

    private static func decodedTreatmentQualifiers(_ value: String?) -> [String: String] {
        MagicTreatmentKeyCodec.decodeQualifiers(nonempty(value))
    }

    /// Known content kinds are canonicalized case-insensitively. Unknown raw
    /// values remain untouched so a newer export can make a lossless trip
    /// through an older app instead of being rewritten as a regular card.
    private static func importedContentKindRaw(_ value: String?) -> String {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return MagicContentKind.regular.rawValue }
        return MagicContentKind(rawValue: trimmed.lowercased())?.rawValue ?? trimmed
    }

    /// Applies the one shared finish relationship to ids carried by an import.
    /// A raw treatment cannot survive without a selected finish; graded and
    /// sealed callers intentionally use the unfiltered storage path because
    /// their vendor-native namespace has no raw finish selector.
    private static func applicableTreatmentIDs(
        _ ids: [String],
        for finish: PhysicalVariant
    ) -> [String] {
        let treatments = ids.compactMap(MagicTreatment.init(id:))
        return MagicTreatmentKeyCodec.storedIDs(
            from: MagicTreatmentEvidence(treatments: treatments)
                .applicableTreatments(for: finish)
        )
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func value(_ names: [String], in row: [String: String]) -> String? {
        for name in names {
            if let value = row[name], !value.isEmpty { return value }
        }
        return nil
    }

    private static func normalizeHeader(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
    }

    private static func delimiter(in text: String) -> Character {
        let candidates: [Character] = [";", ",", "\t"]
        var counts: [Character: Int] = [:]
        var inQuotes = false
        // Header labels may contain delimiters or newlines inside quotes.
        // Doubled quotes toggle twice and leave the enclosing quote state intact.
        for character in text {
            if character == "\"" {
                inQuotes.toggle()
            } else if !inQuotes {
                if character == "\n" || character == "\r" { break }
                if candidates.contains(character) { counts[character, default: 0] += 1 }
            }
        }
        return candidates.max { left, right in
            counts[left, default: 0] < counts[right, default: 0]
        } ?? ","
    }

    private static func parseRows(_ text: String, delimiter: Character) throws -> [[String]] {
        let characters = Array(text)
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if inQuotes {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(character)
                }
            } else if character == "\"" {
                inQuotes = true
            } else if character == delimiter {
                row.append(field)
                field = ""
            } else if character == "\n" {
                row.append(field)
                if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
                row = []
                field = ""
            } else if character != "\r" {
                field.append(character)
            }
            index += 1
        }

        // Never offer a partial import from a truncated quoted record.
        guard !inQuotes else { throw CollectionCSVError.unreadableFile }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
        }
        return rows
    }

    private static func escape(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else {
            return value
        }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private static func csvText(headers: [String], rows: [[String]]) -> String {
        ([headers] + rows)
            .map { $0.map(escape).joined(separator: ",") }
            .joined(separator: "\n") + "\n"
    }
}

/// Keeps export models in the context that fetched them.
@ModelActor
actor CollectionCSVExportActor: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    func text(kind: CollectionCSV.ExportKind, timing: CSVExportTiming? = nil) throws -> String {
        timing?.event("CSVExport.workerStarted")
        switch kind {
        case .collection:
            return CollectionCSV.export(try modelContext.fetch(FetchDescriptor<CollectedCard>())).text
        case .portfolioHistory:
            return CollectionCSV.exportPortfolioHistory(
                try modelContext.fetch(FetchDescriptor<PortfolioDailyClose>())
            ).text
        case .unpriced:
            let cardSpan = timing?.begin("CSVExport.fetchCards")
            let cards: [CollectedCard]
            do {
                defer { if let cardSpan { timing?.end(cardSpan) } }
                cards = try modelContext.fetch(FetchDescriptor<CollectedCard>())
            }
            let priceSpan = timing?.begin("CSVExport.fetchPrices")
            let prices: [PriceRecord]
            do {
                defer { if let priceSpan { timing?.end(priceSpan) } }
                prices = try modelContext.fetch(FetchDescriptor<PriceRecord>())
            }
            return CollectionCSV.exportUnpriced(
                cards, priceRecords: prices, timing: timing
            ).text
        case .priceEvidence:
            return CollectionCSV.exportPriceEvidence(
                try modelContext.fetch(FetchDescriptor<CollectedCard>()),
                priceRecords: try modelContext.fetch(FetchDescriptor<PriceRecord>())
            ).text
        case .missingArtwork:
            return CollectionCSV.exportMissingArtwork(
                try modelContext.fetch(FetchDescriptor<CollectedCard>()),
                priceRecords: try modelContext.fetch(FetchDescriptor<PriceRecord>()),
                localArtworkKeys: Set(try modelContext.fetch(FetchDescriptor<LocalArtworkOverride>()).map(\.collectionKey))
            ).text
        }
    }
}

/// Keeps imports off the main actor. The serializer supplies one fresh context
/// for the complete synchronous import operation, so no model reference or
/// ownership lock crosses an actor suspension point.
@ModelActor
actor CollectionCSVImportActor: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    func apply(
        _ plan: CollectionCSVImportPlan,
        exclusiveToken: UUID,
        batchSize: Int,
        gameRegistry: CardGameRegistry,
        gameImportAdapters: GameImportAdapterRegistry,
        progress: (@Sendable (Int, Int) -> Void)?,
        shouldContinue: (@Sendable () -> Bool)?
    ) throws -> CollectionCSVImportResult {
        try CollectionWriteSerializer.perform(
            container: modelContainer,
            timeout: .wait,
            exclusiveToken: exclusiveToken
        ) { freshContext in
            try CollectionCSV.apply(
                plan,
                to: freshContext,
                batchSize: batchSize,
                gameRegistry: gameRegistry,
                gameImportAdapters: gameImportAdapters,
                progress: progress,
                shouldContinue: shouldContinue
            )
        }
    }
}
