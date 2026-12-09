import Foundation
import os

/// Where the app reads Pokémon checklists, finish evidence and finish
/// certifications (completion plan C3).
///
/// Every file comes from a v2 revision: the bundled seed or, under remote
/// authority, the last installed revision. Each revision is written once to a
/// directory named by its manifest SHA-256, so launch reads plain files and
/// never decodes shards. The directory is chosen once per process, so every
/// reader sees one revision. An installed revision that changes these files
/// takes effect, with its registry, at the next launch.
enum PokemonCatalogAssets {
    struct Directory: Equatable, Sendable {
        let manifestSHA256: String
        /// `PokemonCatalogV2.Contents.checklistFingerprint` of the files inside.
        let fingerprint: String
        let root: URL
        /// The channel revision; nil for a directory written before it was recorded.
        var revision: Int? = nil
    }

    private struct Marker: Codable {
        let manifestSHA256: String
        let fingerprint: String
        let revision: Int?
    }

    private struct ChecklistFiles: Decodable {
        struct Entry: Decodable { let resource: String }
        let entries: [Entry]
    }

    /// The signed v1 snapshot, kept beside the checklist directory it belongs to.
    static let snapshotFile = "pokemon-catalog-snapshot.json"
    private static let markerFile = ".pokemon-assets.json"
    private static let installedFile = "installed"
    private static let logger = Logger(subsystem: "TradingCardScanner", category: "Startup")
    private static let assetLock = NSRecursiveLock()

    static var defaultBase: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PokemonCatalogAssets", isDirectory: true)
    }

    /// This launch's directory. Nil only when the bundled seed cannot be read.
    static var current: Directory? { resolvedForLaunch }

    /// A file in this launch's directory, if present.
    static func url(_ name: String) -> URL? {
        guard let root = current?.root else { return nil }
        let url = root.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Starts resolution off the caller's thread so the first reader rarely waits.
    static func prepare() {
        Task.detached(priority: .userInitiated) { _ = current }
    }

    private static let resolvedForLaunch: Directory? = {
        let start = Date()
        let mode = PokemonCatalogV2Bootstrap.mode(
            Bundle.main.object(forInfoDictionaryKey: "POKEMON_CATALOG_V2_ROLLOUT_MODE") as? String)
        do {
            let directory = try resolve(bundle: .main, base: defaultBase, usesInstalled: mode == .remoteAuthority)
            logger.notice("Pokémon catalog assets ready in \(Date().timeIntervalSince(start), format: .fixed(precision: 3)) s")
            return directory
        } catch {
            logger.fault("Pokémon catalog assets unavailable: \(String(describing: error), privacy: .public)")
            return nil
        }
    }()

    // MARK: - Resolution

    /// The installed revision's directory when `usesInstalled`, it is complete
    /// and it is newer than the bundled seed; otherwise the seed's, written on
    /// first use.
    static func resolve(bundle: Bundle, base: URL, usesInstalled: Bool) throws -> Directory {
        try resolve(seed: PokemonCatalogV2.packagedManifest(bundle: bundle),
                    loadSeed: { try PokemonCatalogV2.packagedContents(bundle: bundle) },
                    base: base, usesInstalled: usesInstalled)
    }

    /// The coordinator applies the same rule (`loadV2Authority`), so after an
    /// app update with a newer seed, or when an installed directory is
    /// missing, both pick one revision and neither rewrites the other's marker.
    static func resolve(seed manifest: VerifiedCatalogManifest, loadSeed: () throws -> PokemonCatalogV2.Contents,
                        base: URL, usesInstalled: Bool) throws -> Directory {
        assetLock.lock()
        defer { assetLock.unlock() }
        let seed = manifest.manifestEnvelopeSHA256
        let installed = usesInstalled ? installedManifestSHA256(base: base) : nil
        if let installed, let directory = existing(base: base, manifestSHA256: installed),
           installed == seed || (directory.revision ?? .min) > manifest.payload.revision {
            prune(base: base, keeping: [installed], upTo: directory.revision ?? manifest.payload.revision)
            return directory
        }
        let directory = try existing(base: base, manifestSHA256: seed) ?? materialize(loadSeed(), base: base)
        prune(base: base, keeping: Set([seed, installed].compactMap { $0 }), upTo: manifest.payload.revision)
        return directory
    }

    /// Writes one revision's files. Reuses a complete directory for the same manifest.
    @discardableResult
    static func materialize(_ contents: PokemonCatalogV2.Contents, base: URL) throws -> Directory {
        assetLock.lock()
        defer { assetLock.unlock() }
        let sha = contents.manifest.manifestEnvelopeSHA256
        if var existing = existing(base: base, manifestSHA256: sha), existing.fingerprint == contents.checklistFingerprint {
            if existing.revision == nil {
                // The content address is unchanged. Upgrade the old marker without replacing the files.
                existing.revision = contents.revision
                try JSONEncoder().encode(Marker(manifestSHA256: sha, fingerprint: existing.fingerprint,
                                                revision: contents.revision))
                    .write(to: existing.root.appendingPathComponent(markerFile), options: .atomic)
            }
            return existing
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: base, withIntermediateDirectories: true)
        var baseURL = base
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? baseURL.setResourceValues(values)

        let scratch = base.appendingPathComponent(".tmp-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: scratch) }
        for (name, data) in contents.checklistFiles {
            guard name == "manifest.json" || PokemonCatalogV2.finishFiles.contains(name)
                    || PokemonCatalogV2.isChecklistResource(name) else { throw PokemonCatalogV2.LoadError.invalidManifest }
            let url = scratch.appendingPathComponent(name)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try contents.snapshot.write(to: scratch.appendingPathComponent(snapshotFile))
        let directory = Directory(manifestSHA256: sha, fingerprint: contents.checklistFingerprint,
                                  root: base.appendingPathComponent(sha, isDirectory: true),
                                  revision: contents.revision)
        // The marker is written last: a directory without it is never used.
        try JSONEncoder().encode(Marker(manifestSHA256: sha, fingerprint: directory.fingerprint,
                                        revision: directory.revision))
            .write(to: scratch.appendingPathComponent(markerFile))
        let final = directory.root
        if fileManager.fileExists(atPath: final.path) {
            _ = try fileManager.replaceItemAt(final, withItemAt: scratch, options: [.usingNewMetadataOnly])
        } else {
            try fileManager.moveItem(at: scratch, to: final)
        }
        return directory
    }

    /// Names the installed revision for the next launch under remote authority.
    static func markInstalled(_ manifestSHA256: String, base: URL) throws {
        assetLock.lock()
        defer { assetLock.unlock() }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try Data(manifestSHA256.utf8).write(to: base.appendingPathComponent(installedFile), options: .atomic)
    }

    static func installedManifestSHA256(base: URL) -> String? {
        guard let data = try? Data(contentsOf: base.appendingPathComponent(installedFile)),
              let value = String(data: data, encoding: .utf8), isSHA256(value) else { return nil }
        return value
    }

    static func existing(base: URL, manifestSHA256: String) -> Directory? {
        assetLock.lock()
        defer { assetLock.unlock() }
        guard isSHA256(manifestSHA256) else { return nil }
        let root = base.appendingPathComponent(manifestSHA256, isDirectory: true)
        guard let data = try? Data(contentsOf: root.appendingPathComponent(markerFile)),
              let marker = try? JSONDecoder().decode(Marker.self, from: data),
              marker.manifestSHA256 == manifestSHA256,
              let checklist = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
              let files = try? JSONDecoder().decode(ChecklistFiles.self, from: checklist),
              files.entries.allSatisfy({ PokemonCatalogV2.isChecklistResource($0.resource) }) else { return nil }
        let required = [snapshotFile] + Array(PokemonCatalogV2.finishFiles) + files.entries.map(\.resource)
        guard required.allSatisfy({ FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }) else {
            return nil
        }
        return Directory(manifestSHA256: manifestSHA256, fingerprint: marker.fingerprint, root: root,
                         revision: marker.revision)
    }

    /// Removes directories of revisions neither in use nor installed, and abandoned scratch.
    private static func prune(base: URL, keeping: Set<String>, upTo revision: Int) {
        guard let children = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
        else { return }
        for child in children where child.lastPathComponent != installedFile
            && !keeping.contains(child.lastPathComponent) {
            // Staging writes the installed pointer separately. Keep any completed newer directory in that gap.
            if let newer = existing(base: base, manifestSHA256: child.lastPathComponent)?.revision, newer > revision {
                continue
            }
            try? FileManager.default.removeItem(at: child)
        }
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}
