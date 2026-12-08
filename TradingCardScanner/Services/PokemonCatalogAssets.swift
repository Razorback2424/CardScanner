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
    }

    private struct Marker: Codable {
        let manifestSHA256: String
        let fingerprint: String
    }

    /// The signed v1 snapshot, kept beside the checklist directory it belongs to.
    static let snapshotFile = "pokemon-catalog-snapshot.json"
    private static let markerFile = ".pokemon-assets.json"
    private static let installedFile = "installed"
    private static let logger = Logger(subsystem: "com.scan-stash.TradingCardScanner", category: "pokemonCatalogAssets")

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
            logger.info("Pokémon catalog assets ready in \(Date().timeIntervalSince(start), format: .fixed(precision: 3)) s")
            return directory
        } catch {
            logger.fault("Pokémon catalog assets unavailable: \(String(describing: error), privacy: .public)")
            return nil
        }
    }()

    // MARK: - Resolution

    /// The installed revision's directory when `usesInstalled` and it is complete,
    /// otherwise the bundled seed's, written on first use.
    static func resolve(bundle: Bundle, base: URL, usesInstalled: Bool) throws -> Directory {
        let installed = usesInstalled ? installedManifestSHA256(base: base) : nil
        if let installed, let directory = existing(base: base, manifestSHA256: installed) {
            prune(base: base, keeping: [installed])
            return directory
        }
        let manifest = try PokemonCatalogV2.packagedManifest(bundle: bundle)
        let seed = manifest.manifestEnvelopeSHA256
        let directory: Directory
        if let existing = existing(base: base, manifestSHA256: seed) {
            directory = existing
        } else {
            directory = try materialize(PokemonCatalogV2.packagedContents(bundle: bundle), base: base)
        }
        prune(base: base, keeping: Set([seed, installedManifestSHA256(base: base)].compactMap { $0 }))
        return directory
    }

    /// Writes one revision's files. Reuses a complete directory for the same manifest.
    @discardableResult
    static func materialize(_ contents: PokemonCatalogV2.Contents, base: URL) throws -> Directory {
        let sha = contents.manifest.manifestEnvelopeSHA256
        if let existing = existing(base: base, manifestSHA256: sha) { return existing }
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
                                  root: base.appendingPathComponent(sha, isDirectory: true))
        // The marker is written last: a directory without it is never used.
        try JSONEncoder().encode(Marker(manifestSHA256: sha, fingerprint: directory.fingerprint))
            .write(to: scratch.appendingPathComponent(markerFile))
        let final = directory.root
        if fileManager.fileExists(atPath: final.path) { try fileManager.removeItem(at: final) }
        try fileManager.moveItem(at: scratch, to: final)
        return directory
    }

    /// Names the installed revision for the next launch under remote authority.
    static func markInstalled(_ manifestSHA256: String, base: URL) throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try Data(manifestSHA256.utf8).write(to: base.appendingPathComponent(installedFile), options: .atomic)
    }

    static func installedManifestSHA256(base: URL) -> String? {
        guard let data = try? Data(contentsOf: base.appendingPathComponent(installedFile)),
              let value = String(data: data, encoding: .utf8), isSHA256(value) else { return nil }
        return value
    }

    static func existing(base: URL, manifestSHA256: String) -> Directory? {
        guard isSHA256(manifestSHA256) else { return nil }
        let root = base.appendingPathComponent(manifestSHA256, isDirectory: true)
        guard let data = try? Data(contentsOf: root.appendingPathComponent(markerFile)),
              let marker = try? JSONDecoder().decode(Marker.self, from: data),
              marker.manifestSHA256 == manifestSHA256 else { return nil }
        return Directory(manifestSHA256: manifestSHA256, fingerprint: marker.fingerprint, root: root)
    }

    /// Removes directories of revisions neither in use nor installed, and abandoned scratch.
    private static func prune(base: URL, keeping: Set<String>) {
        guard let children = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
        else { return }
        for child in children where child.lastPathComponent != installedFile
            && !keeping.contains(child.lastPathComponent) {
            try? FileManager.default.removeItem(at: child)
        }
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}
