import CryptoKit
import Foundation

enum CatalogShardStoreError: Error, Equatable, Sendable {
    case insufficientDiskSpace(required: Int64, available: Int64)
    case diskSpaceUnavailable(required: Int64)
    case corruptArtifact(path: String, expectedSHA256: String, actualSHA256: String?)
    case missingArtifact(path: String)
    case invalidPath(String)
}

struct StagedCatalogRelease: Equatable, Sendable {
    let manifest: VerifiedCatalogManifest
    let manifestURL: URL
    let shardURLsByID: [String: URL]
    let reusedShardCount: Int
    let downloadedShardCount: Int
    let repairedShardCount: Int
    let handoffPinToken: UUID
}

struct CatalogShardGarbageCollectionReport: Equatable, Sendable {
    let removedManifestCount: Int
    let removedShardCount: Int
    let removedStagingDirectoryCount: Int
    let reclaimedBytes: Int64
}

/// Content-addressed immutable shard and manifest storage under Application Support.
/// Supports pre-staging disk-space checks, resumable downloads, atomic repair of
/// locally corrupted immutable manifests/shards, and active/reader/staging pin-safe GC.
actor CatalogShardStore {
    let rootURL: URL
    let manifestsDirectory: URL
    let shardsDirectory: URL
    let stagingDirectory: URL

    static let defaultSafetyMarginBytes: Int64 = 50 * 1_024 * 1_024
    private static let maximumConcurrentShardDownloads = 4

    private let safetyMarginBytes: Int64
    private let freeDiskSpaceBytes: @Sendable (URL) -> Int64?

    private var pinnedActiveReleases: [String: Set<String>] = [:]
    private var activeReaderPins: [UUID: (manifest: String, shards: Set<String>)] = [:]
    private var activeStagingPins: [UUID: (directoryName: String, manifest: String, shards: Set<String>)] = [:]
    private var handoffPins: [UUID: (manifest: String, shards: Set<String>)] = [:]

    static func defaultRoot(game: String, fileManager: FileManager = .default) -> URL {
        let base = (try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fileManager.temporaryDirectory
        return base.appendingPathComponent("CatalogChannels/\(game)-v2", isDirectory: true)
    }

    init(
        rootURL: URL,
        safetyMarginBytes: Int64 = CatalogShardStore.defaultSafetyMarginBytes,
        freeDiskSpaceBytes: (@Sendable (URL) -> Int64?)? = nil
    ) {
        self.rootURL = rootURL
        self.manifestsDirectory = rootURL.appendingPathComponent("manifests", isDirectory: true)
        self.shardsDirectory = rootURL.appendingPathComponent("shards", isDirectory: true)
        self.stagingDirectory = rootURL.appendingPathComponent("staging", isDirectory: true)
        self.safetyMarginBytes = safetyMarginBytes
        self.freeDiskSpaceBytes = freeDiskSpaceBytes ?? { url in
            let target = Self.existingVolumeProbeURL(startingAt: url)
            let keys: Set<URLResourceKey> = [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey,
            ]
            guard let values = try? target.resourceValues(forKeys: keys) else { return nil }
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            return values.volumeAvailableCapacity.map(Int64.init)
        }
    }

    func prepareDirectories() throws {
        let fm = FileManager.default
        for directory in [rootURL, manifestsDirectory, shardsDirectory, stagingDirectory] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            Self.excludeFromBackup(directory)
        }
    }

    func manifestFileURL(sha256: String) throws -> URL {
        try validateHex64(sha256)
        return manifestsDirectory.appendingPathComponent("\(sha256).json", isDirectory: false)
    }

    func shardFileURL(sha256: String) throws -> URL {
        try validateHex64(sha256)
        return shardsDirectory.appendingPathComponent("\(sha256).json", isDirectory: false)
    }

    /// Pins active release slots (e.g., current + previous/fallback) so GC never deletes them.
    func setPinnedActiveReleases(_ releases: [String: Set<String>]) {
        pinnedActiveReleases = releases
    }

    func acquireReaderPin(manifestSHA256: String, shardSHA256s: Set<String>) -> UUID {
        let token = UUID()
        activeReaderPins[token] = (manifestSHA256, shardSHA256s)
        return token
    }

    func releaseReaderPin(_ token: UUID) {
        activeReaderPins.removeValue(forKey: token)
    }

    func withReaderPin<T: Sendable>(
        manifestSHA256: String,
        shardSHA256s: Set<String>,
        _ body: () async throws -> T
    ) async rethrows -> T {
        let token = acquireReaderPin(manifestSHA256: manifestSHA256, shardSHA256s: shardSHA256s)
        defer { releaseReaderPin(token) }
        return try await body()
    }

    /// Atomically promotes active release pins and releases the staging handoff pin
    /// so GC has zero unprotected window during activation.
    func commitStagedRelease(_ staged: StagedCatalogRelease, activeReleases: [String: Set<String>]) {
        pinnedActiveReleases = activeReleases
        handoffPins.removeValue(forKey: staged.handoffPinToken)
    }

    func abandonStagedRelease(_ staged: StagedCatalogRelease) {
        handoffPins.removeValue(forKey: staged.handoffPinToken)
    }

    func releaseHandoffPin(_ token: UUID) {
        handoffPins.removeValue(forKey: token)
    }

    /// Stages a verified v2 manifest and all declared shards onto disk:
    /// - Reuses intact immutable manifests/shards (resumable staging).
    /// - Repairs locally corrupted immutable manifests or shards by removing the damaged
    ///   file and atomically installing a fresh verified copy.
    /// - Checks free disk space BEFORE downloading missing or repaired bytes.
    func stage(
        manifest: VerifiedCatalogManifest,
        fetcher: @escaping @Sendable (CatalogShardEntry, URL) async throws -> DownloadedCatalogFile
    ) async throws -> StagedCatalogRelease {
        try prepareDirectories()

        let shardDigests = Set(manifest.payload.shards.map(\.sha256))
        let stagingID = UUID()
        let runDirectoryName = "\(manifest.payload.revision)-\(stagingID.uuidString)"
        let runDirectory = stagingDirectory.appendingPathComponent(runDirectoryName, isDirectory: true)
        activeStagingPins[stagingID] = (runDirectoryName, manifest.manifestEnvelopeSHA256, shardDigests)
        defer {
            activeStagingPins.removeValue(forKey: stagingID)
            try? FileManager.default.removeItem(at: runDirectory)
        }

        try FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        Self.excludeFromBackup(runDirectory)

        let manifestTarget = try manifestFileURL(sha256: manifest.manifestEnvelopeSHA256)
        let manifestIntact = isIntactImmutableFile(
            at: manifestTarget,
            expectedSHA256: manifest.manifestEnvelopeSHA256,
            expectedBytes: manifest.rawBytes.count
        )

        var toDownload: [CatalogShardEntry] = []
        var reused: [CatalogShardEntry] = []
        var repairedShardCount = 0
        var shardURLsByID: [String: URL] = [:]

        for entry in manifest.payload.shards {
            let target = try shardFileURL(sha256: entry.sha256)
            shardURLsByID[entry.id] = target
            let fm = FileManager.default
            if fm.fileExists(atPath: target.path) {
                if isIntactImmutableFile(at: target, expectedSHA256: entry.sha256, expectedBytes: entry.bytes) {
                    reused.append(entry)
                    continue
                }
                // Safeguard #2: corrupt immutable local shard is repaired via verified redownload.
                repairedShardCount += 1
                toDownload.append(entry)
            } else {
                toDownload.append(entry)
            }
        }

        let neededManifestBytes = manifestIntact ? Int64(0) : Int64(manifest.rawBytes.count)
        let neededShardBytes = toDownload.reduce(Int64(0)) { $0 + Int64($1.bytes) }
        let missingDownloadBytes = neededManifestBytes + neededShardBytes

        if missingDownloadBytes > 0 {
            let (doubled, doubledOverflow) = missingDownloadBytes.multipliedReportingOverflow(by: 2)
            let (requiredTotal, sumOverflow) = doubled.addingReportingOverflow(safetyMarginBytes)
            let requiredBytes = (doubledOverflow || sumOverflow) ? Int64.max : requiredTotal
            guard let available = freeDiskSpaceBytes(rootURL) else {
                throw CatalogShardStoreError.diskSpaceUnavailable(required: requiredBytes)
            }
            guard available >= requiredBytes else {
                throw CatalogShardStoreError.insufficientDiskSpace(required: requiredBytes, available: available)
            }
        }

        if !manifestIntact {
            let computed = CatalogChannelWire.sha256Hex(manifest.rawBytes)
            guard computed == manifest.manifestEnvelopeSHA256 else {
                throw CatalogShardStoreError.corruptArtifact(
                    path: manifestTarget.path,
                    expectedSHA256: manifest.manifestEnvelopeSHA256,
                    actualSHA256: computed
                )
            }
            let stagedManifest = runDirectory.appendingPathComponent("manifest-\(manifest.manifestEnvelopeSHA256).json")
            try manifest.rawBytes.write(to: stagedManifest, options: .atomic)
            try installVerifiedImmutableFile(
                stagedURL: stagedManifest,
                destinationURL: manifestTarget,
                expectedSHA256: manifest.manifestEnvelopeSHA256,
                expectedBytes: manifest.rawBytes.count
            )
        }

        if !toDownload.isEmpty {
            try await downloadShards(toDownload, into: runDirectory, fetcher: fetcher)
            // Cached shards were verified before the downloads suspended staging.
            // New files were already checked on disk immediately before immutable installation.
            for entry in reused {
                let target = try shardFileURL(sha256: entry.sha256)
                guard isIntactImmutableFile(at: target, expectedSHA256: entry.sha256, expectedBytes: entry.bytes) else {
                    throw CatalogShardStoreError.corruptArtifact(
                        path: target.path,
                        expectedSHA256: entry.sha256,
                        actualSHA256: try? Self.streamingSHA256AndSize(of: target).sha256
                    )
                }
            }
        }
        try Task.checkCancellation()

        // Transfer continuous protection to a handoff pin before defer cleans up the staging pin.
        let handoffToken = UUID()
        handoffPins[handoffToken] = (manifest.manifestEnvelopeSHA256, shardDigests)

        return StagedCatalogRelease(
            manifest: manifest,
            manifestURL: manifestTarget,
            shardURLsByID: shardURLsByID,
            reusedShardCount: reused.count,
            downloadedShardCount: toDownload.count,
            repairedShardCount: repairedShardCount,
            handoffPinToken: handoffToken
        )
    }

    private func downloadShards(
        _ entries: [CatalogShardEntry], into runDirectory: URL,
        fetcher: @escaping @Sendable (CatalogShardEntry, URL) async throws -> DownloadedCatalogFile
    ) async throws {
        try await withThrowingTaskGroup(of: (CatalogShardEntry, URL, DownloadedCatalogFile).self) { group in
            var remaining = entries.enumerated().makeIterator()
            func enqueueNext() {
                guard let (index, entry) = remaining.next() else { return }
                // Multiple entries can share a content address. Each transfer owns its temporary file.
                let stagedShard = runDirectory.appendingPathComponent("shard-\(index).json")
                group.addTask {
                    try Task.checkCancellation()
                    return (entry, stagedShard, try await fetcher(entry, stagedShard))
                }
            }

            for _ in 0..<min(entries.count, Self.maximumConcurrentShardDownloads) {
                enqueueNext()
            }
            for try await (entry, stagedShard, fetched) in group {
                try Task.checkCancellation()
                let destination = try shardFileURL(sha256: entry.sha256)
                guard fetched.byteCount == entry.bytes, fetched.sha256 == entry.sha256 else {
                    throw CatalogShardStoreError.corruptArtifact(
                        path: destination.path,
                        expectedSHA256: entry.sha256,
                        actualSHA256: fetched.sha256
                    )
                }
                try installVerifiedImmutableFile(
                    stagedURL: stagedShard,
                    destinationURL: destination,
                    expectedSHA256: entry.sha256,
                    expectedBytes: entry.bytes
                )
                enqueueNext()
            }
        }
    }

    func stage(
        manifest: VerifiedCatalogManifest,
        baseURL: URL,
        configuration: URLSessionConfiguration = .ephemeral
    ) async throws -> StagedCatalogRelease {
        try await stage(manifest: manifest) { entry, stagedURL in
            var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
            let trimmedBase = baseURL.path.hasSuffix("/") ? String(baseURL.path.dropLast()) : baseURL.path
            components?.path = trimmedBase + "/" + entry.path
            guard let url = components?.url else {
                throw SignedCatalogUpdateError.invalidURL
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.cachePolicy = .reloadIgnoringLocalCacheData
            return try await BoundedCatalogDownloader.downloadToFile(
                request,
                destination: stagedURL,
                configuration: configuration,
                maximumBytes: entry.bytes,
                expectedSHA256: entry.sha256,
                expectedBytes: entry.bytes
            )
        }
    }

    func readVerifiedManifest(sha256: String, maximumBytes: Int) throws -> Data {
        let url = try manifestFileURL(sha256: sha256)
        return try Self.readVerifiedBytes(at: url, expectedSHA256: sha256, exactBytes: nil, maximumBytes: maximumBytes)
    }

    func readVerifiedShard(entry: CatalogShardEntry) throws -> Data {
        let url = try shardFileURL(sha256: entry.sha256)
        return try Self.readVerifiedBytes(
            at: url,
            expectedSHA256: entry.sha256,
            exactBytes: entry.bytes,
            maximumBytes: entry.bytes
        )
    }

    func verifyLocalArtifactsIntact(for manifest: VerifiedCatalogManifest) -> [String: URL]? {
        guard let manifestURL = try? manifestFileURL(sha256: manifest.manifestEnvelopeSHA256),
              isIntactImmutableFile(
                  at: manifestURL,
                  expectedSHA256: manifest.manifestEnvelopeSHA256,
                  expectedBytes: manifest.rawBytes.count
              ) else {
            return nil
        }
        var urls: [String: URL] = [:]
        urls.reserveCapacity(manifest.payload.shards.count)
        for entry in manifest.payload.shards {
            guard let url = try? shardFileURL(sha256: entry.sha256),
                  isIntactImmutableFile(at: url, expectedSHA256: entry.sha256, expectedBytes: entry.bytes) else {
                return nil
            }
            urls[entry.id] = url
        }
        return urls
    }

    static func readVerifiedManifestFile(in rootURL: URL, sha256: String, maximumBytes: Int) throws -> Data {
        guard sha256.utf8.count == 64,
              sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw CatalogShardStoreError.invalidPath(sha256)
        }
        let url = rootURL
            .appendingPathComponent("manifests", isDirectory: true)
            .appendingPathComponent("\(sha256).json", isDirectory: false)
        return try readVerifiedBytes(at: url, expectedSHA256: sha256, exactBytes: nil, maximumBytes: maximumBytes)
    }

    /// Removes unreferenced manifests, unreferenced shards, and abandoned staging directories
    /// while respecting all active release slots, live reader pins, and in-flight staging pins.
    @discardableResult
    func collectGarbage() -> CatalogShardGarbageCollectionReport {
        let fm = FileManager.default
        var protectedManifests = Set(pinnedActiveReleases.keys)
        var protectedShards = Set<String>()
        for shards in pinnedActiveReleases.values {
            protectedShards.formUnion(shards)
        }
        for pin in activeReaderPins.values {
            protectedManifests.insert(pin.manifest)
            protectedShards.formUnion(pin.shards)
        }
        for pin in handoffPins.values {
            protectedManifests.insert(pin.manifest)
            protectedShards.formUnion(pin.shards)
        }
        var protectedStagingDirs = Set<String>()
        for pin in activeStagingPins.values {
            protectedStagingDirs.insert(pin.directoryName)
            protectedManifests.insert(pin.manifest)
            protectedShards.formUnion(pin.shards)
        }

        var removedManifests = 0
        var removedShards = 0
        var removedStagingDirs = 0
        var reclaimedBytes: Int64 = 0

        if let urls = try? fm.contentsOfDirectory(
            at: manifestsDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in urls {
                let stem = url.deletingPathExtension().lastPathComponent
                let isProtected = url.pathExtension == "json" && protectedManifests.contains(stem)
                if !isProtected {
                    let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    if (try? fm.removeItem(at: url)) != nil {
                        removedManifests += 1
                        reclaimedBytes += size
                    }
                }
            }
        }

        if let urls = try? fm.contentsOfDirectory(
            at: shardsDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in urls {
                let stem = url.deletingPathExtension().lastPathComponent
                let isProtected = url.pathExtension == "json" && protectedShards.contains(stem)
                if !isProtected {
                    let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    if (try? fm.removeItem(at: url)) != nil {
                        removedShards += 1
                        reclaimedBytes += size
                    }
                }
            }
        }

        if let urls = try? fm.contentsOfDirectory(
            at: stagingDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for url in urls where !protectedStagingDirs.contains(url.lastPathComponent) {
                let size = Self.directoryAllocatedBytes(at: url)
                if (try? fm.removeItem(at: url)) != nil {
                    removedStagingDirs += 1
                    reclaimedBytes += size
                }
            }
        }

        return CatalogShardGarbageCollectionReport(
            removedManifestCount: removedManifests,
            removedShardCount: removedShards,
            removedStagingDirectoryCount: removedStagingDirs,
            reclaimedBytes: reclaimedBytes
        )
    }

    func diskUsageBytes() -> Int64 {
        Self.directoryAllocatedBytes(at: rootURL)
    }

    // MARK: - Private helpers

    private func validateHex64(_ value: String) throws {
        guard value.utf8.count == 64,
              value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw CatalogShardStoreError.invalidPath(value)
        }
    }

    private func isIntactImmutableFile(at url: URL, expectedSHA256: String, expectedBytes: Int) -> Bool {
        let fm = FileManager.default
        guard !Self.isSymbolicLink(url),
              fm.fileExists(atPath: url.path),
              let info = try? Self.streamingSHA256AndSize(of: url) else {
            return false
        }
        return info.bytes == expectedBytes && info.sha256 == expectedSHA256
    }

    private func installVerifiedImmutableFile(
        stagedURL: URL,
        destinationURL: URL,
        expectedSHA256: String,
        expectedBytes: Int
    ) throws {
        let info = try Self.streamingSHA256AndSize(of: stagedURL)
        guard info.bytes == expectedBytes, info.sha256 == expectedSHA256 else {
            throw CatalogShardStoreError.corruptArtifact(
                path: destinationURL.path,
                expectedSHA256: expectedSHA256,
                actualSHA256: info.sha256
            )
        }
        Self.excludeFromBackup(stagedURL)
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            if isIntactImmutableFile(at: destinationURL, expectedSHA256: expectedSHA256, expectedBytes: expectedBytes) {
                try? fm.removeItem(at: stagedURL)
                return
            }
            _ = try fm.replaceItemAt(
                destinationURL,
                withItemAt: stagedURL,
                backupItemName: nil,
                options: [.usingNewMetadataOnly]
            )
        } else {
            try fm.moveItem(at: stagedURL, to: destinationURL)
        }
        Self.excludeFromBackup(destinationURL)
    }

    private static func readVerifiedBytes(
        at url: URL,
        expectedSHA256: String,
        exactBytes: Int?,
        maximumBytes: Int
    ) throws -> Data {
        guard !isSymbolicLink(url),
              FileManager.default.fileExists(atPath: url.path) else {
            throw CatalogShardStoreError.missingArtifact(path: url.path)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = exactBytes ?? maximumBytes
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else {
            throw CatalogShardStoreError.corruptArtifact(
                path: url.path,
                expectedSHA256: expectedSHA256,
                actualSHA256: nil
            )
        }
        if let exactBytes, data.count != exactBytes {
            throw CatalogShardStoreError.corruptArtifact(
                path: url.path,
                expectedSHA256: expectedSHA256,
                actualSHA256: CatalogChannelWire.sha256Hex(data)
            )
        }
        let digest = CatalogChannelWire.sha256Hex(data)
        guard digest == expectedSHA256 else {
            throw CatalogShardStoreError.corruptArtifact(
                path: url.path,
                expectedSHA256: expectedSHA256,
                actualSHA256: digest
            )
        }
        return data
    }

    private static func streamingSHA256AndSize(of url: URL) throws -> (sha256: String, bytes: Int) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total = 0
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            total += chunk.count
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (hex, total)
    }

    private static func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    private static func existingVolumeProbeURL(startingAt url: URL) -> URL {
        var probe = url
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        return probe
    }

    private static func directoryAllocatedBytes(at root: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }
}
