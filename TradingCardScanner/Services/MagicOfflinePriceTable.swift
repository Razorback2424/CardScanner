import Foundation

/// Scryfall USD prices for every English paper Magic printing, built on the
/// device from one Default Cards bulk file and kept as a small sorted table.
///
/// Holds only what pricing needs: the Scryfall printing ID and its `usd`,
/// `usd_foil` and `usd_etched` amounts, plus the bulk file's `updated_at`,
/// which is the capture time of every amount in it. A printing with none of
/// the three prices has no row.
///
/// Read only through `MagicPriceAdapter.offlineQuote`. The table never writes
/// collection prices, saved quotes or portfolio history.
///
/// File layout (little-endian): a 32-byte header — "SSMP", format version,
/// `updated_at` in milliseconds, row count — then 28-byte rows sorted by
/// printing ID: 16 UUID bytes and three amounts in cents, where
/// `UInt32.max` means no price.
struct MagicOfflinePriceTable: Sendable {
    static let formatVersion: UInt32 = 1
    static let headerSize = 32
    static let rowSize = 28
    static let noPrice = UInt32.max
    private static let magic = Data("SSMP".utf8)

    /// Replaceable data: listed in `OfflineAvailabilityReport.replaceableLocations`.
    static let directoryName = "MagicOfflinePrices"
    static let fileName = "prices-v1.bin"

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    /// When Scryfall built the bulk file. No amount in the table is newer.
    let updatedAt: Date
    let rowCount: Int
    private let data: Data

    init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        self.init(data: data)
    }

    init?(data: Data) {
        guard data.count >= Self.headerSize, data.prefix(4) == Self.magic,
              Self.readUInt32(data, at: 4) == Self.formatVersion else { return nil }
        let milliseconds = Int64(bitPattern: Self.readUInt64(data, at: 8))
        let count = Int(Self.readUInt32(data, at: 16))
        guard count > 0, data.count == Self.headerSize + count * Self.rowSize else { return nil }
        self.data = data
        rowCount = count
        updatedAt = Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1_000)
    }

    /// The printing's amounts as Scryfall published them, or nil when the
    /// table has no row for it.
    func prices(for printingID: String) -> ScryfallPrices? {
        guard let key = UUID(uuidString: printingID).map(Self.bytes) else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> ScryfallPrices? in
            var low = 0
            var high = rowCount - 1
            while low <= high {
                let middle = (low + high) / 2
                let offset = Self.headerSize + middle * Self.rowSize
                let row = UnsafeRawBufferPointer(rebasing: raw[offset..<(offset + 16)])
                let order = Self.compare(row, key)
                if order == 0 {
                    func amount(_ index: Int) -> String? {
                        let cents = raw.loadUnaligned(fromByteOffset: offset + 16 + index * 4, as: UInt32.self)
                        let value = UInt32(littleEndian: cents)
                        return value == Self.noPrice ? nil : Self.format(cents: value)
                    }
                    return ScryfallPrices(usd: amount(0), usdFoil: amount(1), usdEtched: amount(2))
                }
                if order < 0 { low = middle + 1 } else { high = middle - 1 }
            }
            return nil
        }
    }

    // MARK: Building

    struct BuildResult: Sendable, Equatable {
        /// English paper printings in the bulk file.
        let printingCount: Int
        /// Printings with at least one USD amount: the table's rows.
        let pricedCount: Int
        let byteCount: Int
    }

    /// The fields of one bulk record that pricing needs. Everything else in
    /// the record is skipped by the decoder.
    private struct Record: Decodable {
        let id: String
        let lang: String
        let digital: Bool
        let games: [String]?
        let prices: ScryfallPrices?
    }

    /// Streams a gzipped Default Cards file into a new table at `destination`,
    /// replacing any earlier table only when the whole file was read. Any
    /// undecodable record, repeated printing or truncated archive fails the
    /// build, exactly as `ScryfallBulkCardIndex.build` does, so a partial file
    /// can never stand in for the full catalog.
    ///
    /// Checks `shouldContinue` every 2,000 records and throws
    /// `CancellationError` when it turns false; the earlier table stays.
    /// Throws `NewerTableError` and keeps the earlier table when that table
    /// was built from a newer bulk file than `updatedAt`.
    static func build(gzipFile: URL, updatedAt: Date, destination: URL,
                      shouldContinue: @Sendable () -> Bool = { true }) throws -> BuildResult {
        let built = try ingest(gzipFile: gzipFile, updatedAt: updatedAt, shouldContinue: shouldContinue)
        try install(built.data, updatedAt: updatedAt, at: destination)
        return built.result
    }

    /// A table built in memory and not written yet.
    struct Ingested: Sendable {
        let data: Data
        let result: BuildResult
    }

    /// The table was built from an older bulk file than the one on disk.
    struct NewerTableError: Error, Equatable {
        let existingUpdatedAt: Date
        let refusedUpdatedAt: Date
    }

    /// Reads the whole bulk file into an encoded table without touching disk
    /// beyond the read. See `build` for the failure rules.
    static func ingest(gzipFile: URL, updatedAt: Date,
                       shouldContinue: @Sendable () -> Bool = { true }) throws -> Ingested {
        let decoder = JSONDecoder()
        var rows: [Row] = []
        rows.reserveCapacity(120_000)
        var seen = Set<UUID>()
        var printings = 0
        var record = 0
        try GzipLineReader.forEachLine(in: gzipFile) { line in
            record += 1
            if record.isMultiple(of: 2_000) {
                guard shouldContinue(), !Task.isCancelled else { throw CancellationError() }
            }
            let card: Record
            do {
                card = try decoder.decode(Record.self, from: line)
            } catch {
                throw ScryfallBulkDataError.corrupt("record \(record) is not a card object")
            }
            // The same English paper filter as ScryfallBulkCardIndex.
            guard card.lang == "en", !card.digital, card.games?.contains("paper") == true else { return }
            guard let id = UUID(uuidString: card.id) else {
                throw ScryfallBulkDataError.corrupt("record \(record) has an unreadable printing ID")
            }
            guard seen.insert(id).inserted else {
                throw ScryfallBulkDataError.corrupt("printing \(card.id) appears more than once")
            }
            printings += 1
            let amounts = (cents(card.prices?.usd), cents(card.prices?.usdFoil), cents(card.prices?.usdEtched))
            guard amounts != (noPrice, noPrice, noPrice) else { return }
            rows.append((id.uuid, amounts))
        }
        guard shouldContinue(), !Task.isCancelled else { throw CancellationError() }
        guard printings > 0 else { throw ScryfallBulkDataError.corrupt("no English paper printings") }
        guard !rows.isEmpty else { throw ScryfallBulkDataError.corrupt("no printing has a USD price") }
        let output = encode(rows, updatedAt: updatedAt)
        guard MagicOfflinePriceTable(data: output) != nil else {
            throw ScryfallBulkDataError.corrupt("the built table could not be read back")
        }
        return Ingested(data: output, result: BuildResult(printingCount: printings, pricedCount: rows.count,
                                                          byteCount: output.count))
    }

    /// Atomically replaces the table at `destination` with `data`, unless the
    /// table already there was built from a newer bulk file, which is kept
    /// (`NewerTableError`). An unreadable existing table is replaced.
    static func install(_ data: Data, updatedAt: Date, at destination: URL) throws {
        if let existing = MagicOfflinePriceTable(contentsOf: destination),
           milliseconds(existing.updatedAt) > milliseconds(updatedAt) {
            throw NewerTableError(existingUpdatedAt: existing.updatedAt, refusedUpdatedAt: updatedAt)
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        // Atomic: readers see the old table or the new one, never a mix.
        try data.write(to: destination, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = destination
        try? excluded.setResourceValues(values)
    }

    private typealias Row = (key: uuid_t, amounts: (UInt32, UInt32, UInt32))

    /// The precision the table stores `updated_at` in. Compare bulk files at
    /// this precision so a round trip through the file never looks newer.
    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }

    private static func encode(_ unsorted: [Row], updatedAt: Date) -> Data {
        let rows = unsorted.sorted { compare($0.key, $1.key) < 0 }
        var output = Data(capacity: headerSize + rows.count * rowSize)
        output.append(magic)
        append(formatVersion, to: &output)
        append(UInt64(bitPattern: milliseconds(updatedAt)), to: &output)
        append(UInt32(rows.count), to: &output)
        output.append(Data(count: headerSize - output.count))
        for row in rows {
            withUnsafeBytes(of: row.key) { output.append(contentsOf: $0) }
            append(row.amounts.0, to: &output)
            append(row.amounts.1, to: &output)
            append(row.amounts.2, to: &output)
        }
        return output
    }

    /// The encoded table for the given printings, through the same encoder
    /// as `build`. For tests and fixtures; nil if an ID is not a UUID.
    static func encoded(_ prices: [String: ScryfallPrices], updatedAt: Date) -> Data? {
        var rows: [Row] = []
        for (id, price) in prices {
            guard let uuid = UUID(uuidString: id) else { return nil }
            rows.append((uuid.uuid, (cents(price.usd), cents(price.usdFoil), cents(price.usdEtched))))
        }
        return encode(rows, updatedAt: updatedAt)
    }

    /// Whole cents from Scryfall's decimal string. A missing, unreadable,
    /// negative or out-of-range amount is no price, never zero.
    static func cents(_ amount: String?) -> UInt32 {
        guard let amount, let value = Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")),
              value >= 0 else { return noPrice }
        var scaled = value * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        let number = NSDecimalNumber(decimal: rounded)
        guard number.compare(NSDecimalNumber(value: noPrice - 1)) != .orderedDescending else { return noPrice }
        return number.uint32Value
    }

    static func format(cents: UInt32) -> String {
        String(format: "%u.%02u", cents / 100, cents % 100)
    }

    // MARK: Bytes

    private static func bytes(_ id: UUID) -> uuid_t { id.uuid }

    private static func compare(_ lhs: uuid_t, _ rhs: uuid_t) -> Int {
        withUnsafeBytes(of: lhs) { left in withUnsafeBytes(of: rhs) { right in compare(left, right) } }
    }

    private static func compare(_ lhs: UnsafeRawBufferPointer, _ rhs: uuid_t) -> Int {
        withUnsafeBytes(of: rhs) { compare(lhs, $0) }
    }

    private static func compare(_ lhs: UnsafeRawBufferPointer, _ rhs: UnsafeRawBufferPointer) -> Int {
        for index in 0..<16 where lhs[index] != rhs[index] {
            return lhs[index] < rhs[index] ? -1 : 1
        }
        return 0
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    private static func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
    }
}

/// Opens the table once and reopens it only when the file changes, so a
/// lookup costs a file-status check and a binary search.
actor MagicOfflinePriceTableStore {
    static let shared = MagicOfflinePriceTableStore(
        url: MagicOfflinePriceTable.defaultDirectory.appendingPathComponent(MagicOfflinePriceTable.fileName))

    let url: URL
    private var loaded: (stamp: Date, table: MagicOfflinePriceTable?)?

    init(url: URL) { self.url = url }

    func table() -> MagicOfflinePriceTable? {
        guard let stamp = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        else {
            loaded = nil
            return nil
        }
        if let loaded, loaded.stamp == stamp { return loaded.table }
        let table = MagicOfflinePriceTable(contentsOf: url)
        loaded = (stamp, table)
        return table
    }
}

/// The Scryfall bulk-data requests the table builder makes. Tests replace them.
struct MagicBulkPriceFeed: Sendable {
    /// The current Default Cards description, already validated.
    var metadata: @Sendable () async throws -> ScryfallBulkDataMetadata
    /// Downloads the bulk file, resuming from `resumeData` when given, and
    /// returns a temporary file the caller then owns.
    var download: @Sendable (ScryfallBulkDataMetadata, _ resumeData: Data?) async throws -> URL

    static let metadataURL = URL(string: "https://api.scryfall.com/bulk-data/default-cards")!

    static let live = MagicBulkPriceFeed(
        metadata: {
            var request = URLRequest(url: MagicBulkPriceFeed.metadataURL)
            request.timeoutInterval = 12
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.allowsExpensiveNetworkAccess = false
            request.allowsConstrainedNetworkAccess = false
            request.setValue(ScanStashUserAgent.value, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            let (data, response) = try await ScryfallRequestPacer.shared.data(for: request, session: .shared)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw ScryfallBulkDataError.invalidMetadata("bulk data directory did not answer")
            }
            do {
                return try JSONDecoder().decode(ScryfallBulkDataMetadata.self, from: data)
                    .validated(expectedType: "default_cards")
            } catch let error as ScryfallBulkDataError {
                throw error
            } catch {
                throw ScryfallBulkDataError.invalidMetadata("response could not be decoded")
            }
        },
        download: { metadata, resumeData in
            let session = URLSession.shared
            let (file, response): (URL, URLResponse)
            if let resumeData {
                (file, response) = try await session.download(resumeFrom: resumeData)
            } else {
                var request = URLRequest(url: metadata.downloadURL)
                request.timeoutInterval = 60
                // Wi-Fi only even if the network changes mid-download.
                request.allowsExpensiveNetworkAccess = false
                request.allowsConstrainedNetworkAccess = false
                request.setValue(ScanStashUserAgent.value, forHTTPHeaderField: "User-Agent")
                (file, response) = try await session.download(for: request)
            }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                try? FileManager.default.removeItem(at: file)
                throw ScryfallBulkDataError.invalidMetadata("bulk data download did not succeed")
            }
            return file
        }
    )
}

/// Builds the Magic price table as a step of the background price-feed
/// prefetch phase. Same rules as `OfflinePriceFeedPrefetcher`:
///
/// - Off unless the build sets `OFFLINE_PREFETCH_MAGIC_BULK`; no
///   configuration does. Engineering approval is not provider permission
///   (release gate L3 in docs/plans/release_followups.md).
/// - Wi-Fi for the whole run: no expensive or constrained network and no Low
///   Power Mode. Checked at the start, every `guardInterval` during the
///   download and the ingestion (`OfflinePrefetchRunGuard`), and before
///   ingestion starts. A failed check stops the run with `.conditions`. The
///   processing task it runs in already requires external power, and the
///   download request itself refuses expensive and constrained networks.
/// - Yields whenever `shouldContinue` turns false, during the download and
///   during ingestion.
/// - Resumes: an interrupted download keeps its resume data; a downloaded
///   file that was not ingested yet is ingested on the next run without
///   downloading again. Both belong to one bulk `updated_at`; a newer file
///   discards them. Stops for conditions or storage keep both too.
/// - Budget: replaceable storage is measured on disk at the start and again
///   every `guardInterval` during the download and ingestion, and once more
///   before the table is replaced, so growth from other work counts. Each
///   check reserves what the step may still add above what is measured:
///   - download: twice the bulk file C (the system's in-progress download
///     file is outside measured storage) plus the table reserve;
///   - ingestion: the table reserve (the bulk file is now in the measured
///     work folder);
///   - replacement: twice the new table (its atomic write's temporary copy,
///     then the replaced table while a reader still maps it).
///   Peak use above the measured start is at most C + 2T, inside the 2C +
///   reserve charge (reserve 8 MB, T 2.8 MB for the real catalog).
/// - Never replaces a newer table: a snapshot older than the table on disk is
///   not downloaded, and the replace itself refuses one (`.superseded`).
/// - The bulk file is deleted as soon as the table is built.
/// - Never writes collection prices, saved quotes or portfolio history.
enum MagicBulkPricePrefetcher {
    static let budgetMarginBytes = OfflinePriceFeedPrefetcher.budgetMarginBytes
    static let overheadFactor = 2
    /// Room for the new table beside the old one. The real catalog's table
    /// measured 2.8 MB (101,215 rows) on 2026-12-09.
    static let tableReserveBytes = 8 * 1_000 * 1_000
    /// How often conditions and storage are checked during the download and
    /// ingestion.
    static let guardInterval: Duration = .seconds(5)
    private static let workDirectoryName = "download"

    @MainActor
    static func run(
        directory: URL = MagicOfflinePriceTable.defaultDirectory,
        feed: MagicBulkPriceFeed = .live,
        isEnabled: Bool = OfflinePrefetchSource.magicBulkPrices.isEnabled(),
        conditions: @escaping () async -> OfflinePrefetchConditions = { await .current() },
        replaceableBytes: @escaping () async -> Int = OfflinePrefetchStorage.measureReplaceableBytes,
        budgetBytes: Int = OfflineAvailabilityReport.ReplaceableStorage.budgetBytes,
        tableReserveBytes: Int = MagicBulkPricePrefetcher.tableReserveBytes,
        guardInterval: Duration = MagicBulkPricePrefetcher.guardInterval,
        shouldContinue: @escaping StorageGenerationContinuation,
        now: () -> Date = { .now }
    ) async -> OfflinePrefetchRunSummary {
        var summary = OfflinePrefetchRunSummary(finishedAt: now(), stopReason: .finished)
        func stop(_ reason: OfflinePrefetchRunSummary.StopReason) -> OfflinePrefetchRunSummary {
            summary.stopReason = reason
            summary.finishedAt = now()
            return summary
        }
        guard isEnabled else { return stop(.disabled) }
        let runGuard = OfflinePrefetchRunGuard(conditions: conditions, replaceableBytes: replaceableBytes,
                                               budgetBytes: budgetBytes, marginBytes: budgetMarginBytes,
                                               remeasureInterval: guardInterval)
        if let reason = await runGuard.check(reserving: nil) { return stop(reason) }
        guard shouldContinue(), !Task.isCancelled else { return stop(.preempted) }

        let manager = FileManager.default
        let tableURL = directory.appendingPathComponent(MagicOfflinePriceTable.fileName)
        let existing = MagicOfflinePriceTable(contentsOf: tableURL)
        summary.tableCapturedAt = existing?.updatedAt
        summary.tablePrintings = existing?.rowCount

        let metadata: ScryfallBulkDataMetadata
        do {
            metadata = try await feed.metadata().validated(expectedType: "default_cards")
        } catch {
            return stop(Task.isCancelled ? .preempted : .feedUnavailable)
        }
        let work = directory.appendingPathComponent(workDirectoryName, isDirectory: true)
        let generation = String(MagicOfflinePriceTable.milliseconds(metadata.updatedAt))
        let archive = work.appendingPathComponent("\(generation).jsonl.gz")
        let resume = work.appendingPathComponent("\(generation).resume")
        if let existing {
            let held = MagicOfflinePriceTable.milliseconds(existing.updatedAt)
            let offered = MagicOfflinePriceTable.milliseconds(metadata.updatedAt)
            if held == offered {
                try? manager.removeItem(at: work)
                summary.currentGroups = 1
                return stop(.finished)
            }
            if held > offered {
                // An older snapshot than the table (a lagging mirror, say):
                // nothing to download, and nothing older to keep.
                try? manager.removeItem(at: work)
                return stop(.superseded)
            }
        }
        // Work left for an older bulk file is never resumed.
        for name in (try? manager.contentsOfDirectory(atPath: work.path)) ?? [] where !name.hasPrefix(generation + ".") {
            try? manager.removeItem(at: work.appendingPathComponent(name))
        }
        let hasArchive = fileSize(archive) == metadata.compressedSize
        let downloadCharge = (hasArchive ? 0 : metadata.compressedSize * overheadFactor) + tableReserveBytes
        if let reason = await runGuard.check(reserving: downloadCharge, remeasure: true) { return stop(reason) }

        if !hasArchive {
            try? manager.removeItem(at: archive)
            let resumeData = try? Data(contentsOf: resume)
            let download = Task.detached(priority: .utility) { try await feed.download(metadata, resumeData) }
            let watcher = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    if !shouldContinue() { download.cancel(); return }
                }
            }
            let guarded = runGuard.watch(every: guardInterval, reserving: { downloadCharge },
                                         onStop: { download.cancel() })
            let result = await download.result
            watcher.cancel()
            guarded.cancel()
            switch result {
            case let .success(file):
                try? manager.removeItem(at: resume)
                do {
                    try manager.createDirectory(at: work, withIntermediateDirectories: true)
                    try manager.moveItem(at: file, to: archive)
                } catch {
                    try? manager.removeItem(at: file)
                    return stop(.feedUnavailable)
                }
                let received = fileSize(archive) ?? -1
                guard received == metadata.compressedSize else {
                    try? manager.removeItem(at: archive)
                    return stop(.feedUnavailable)
                }
                summary.downloadedBytes = received
            case let .failure(error):
                let preempted = !shouldContinue() || Task.isCancelled
                if let data = (error as? URLError)?.downloadTaskResumeData {
                    try? manager.createDirectory(at: work, withIntermediateDirectories: true)
                    try? data.write(to: resume, options: .atomic)
                } else if resumeData != nil {
                    // Resume data the system can no longer use starts over next time.
                    try? manager.removeItem(at: resume)
                }
                return stop(runGuard.stopReason ?? (preempted ? .preempted : .feedUnavailable))
            }
        }
        guard shouldContinue(), !Task.isCancelled else { return stop(.preempted) }
        // The bulk file is in the measured work folder now; only the table remains.
        if let reason = await runGuard.check(reserving: tableReserveBytes, remeasure: true) { return stop(reason) }

        let updatedAt = metadata.updatedAt
        let stopFlag = runGuard.stopFlag
        let ingest = Task.detached(priority: .utility) {
            try MagicOfflinePriceTable.ingest(gzipFile: archive, updatedAt: updatedAt,
                                              shouldContinue: { shouldContinue() && !stopFlag.isRaised })
        }
        let guarded = runGuard.watch(every: guardInterval, reserving: { tableReserveBytes },
                                     onStop: { ingest.cancel() })
        let built: MagicOfflinePriceTable.Ingested
        do {
            built = try await withTaskCancellationHandler {
                try await ingest.value
            } onCancel: {
                ingest.cancel()
            }
            guarded.cancel()
        } catch is CancellationError {
            guarded.cancel()
            // The downloaded file stays for the next run.
            return stop(runGuard.stopReason ?? .preempted)
        } catch {
            guarded.cancel()
            // A damaged file is not worth keeping; the next run downloads again.
            try? manager.removeItem(at: work)
            return stop(.feedUnavailable)
        }
        guard shouldContinue(), !Task.isCancelled else { return stop(.preempted) }
        // Local work from here: storage only. The new table's temporary copy
        // and the replaced table a reader may still map.
        if let reason = await runGuard.check(reserving: built.data.count * 2, conditions: false, remeasure: true) {
            return stop(reason)
        }
        let data = built.data
        do {
            try await Task.detached(priority: .utility) {
                try MagicOfflinePriceTable.install(data, updatedAt: updatedAt, at: tableURL)
            }.value
        } catch is MagicOfflinePriceTable.NewerTableError {
            // Another run installed a newer snapshot meanwhile; keep it.
            try? manager.removeItem(at: work)
            let kept = MagicOfflinePriceTable(contentsOf: tableURL)
            summary.tableCapturedAt = kept?.updatedAt
            summary.tablePrintings = kept?.rowCount
            return stop(.superseded)
        } catch {
            // The download is still good; the next run tries the write again.
            return stop(.feedUnavailable)
        }
        try? manager.removeItem(at: work)
        summary.downloadedGroups = 1
        summary.tableCapturedAt = updatedAt
        summary.tablePrintings = built.result.pricedCount
        return stop(.finished)
    }

    private static func fileSize(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
    }
}

extension ScryfallCard {
    /// The same printing with other price fields. Every identity, finish and
    /// treatment field is unchanged.
    func replacingPrices(_ prices: ScryfallPrices?) -> ScryfallCard {
        ScryfallCard(
            object: object, id: id, oracleID: oracleID, setID: setID, games: games, oversized: oversized,
            name: name, setCode: setCode, setName: setName, collectorNumber: collectorNumber,
            language: language, digital: digital, frame: frame, layout: layout, rarity: rarity,
            promoTypes: promoTypes, frameEffects: frameEffects, variation: variation, variationOf: variationOf,
            finishes: finishes, releasedAt: releasedAt, prices: prices, imageURIs: imageURIs,
            cardFaces: cardFaces, purchaseURIs: purchaseURIs, tcgplayerID: tcgplayerID,
            tcgplayerEtchedID: tcgplayerEtchedID
        )
    }
}
