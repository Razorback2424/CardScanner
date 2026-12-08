import CryptoKit
import Foundation
import MagicCatalogCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct MagicCatalogPublisherMain {
    static func main() async {
        do {
            try await run(arguments: Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("magic-catalog-publisher: \(error)\n".utf8))
            Foundation.exit(1)
        }
    }

    private static func run(arguments: [String]) async throws {
        guard let command = arguments.first else { throw CLIError.usage }
        let options = try CLIOptions(Array(arguments.dropFirst()))
        switch command {
        case "validate":
            let result = try await build(options: options)
            try writeReport(result.report, path: options.value("--report"))
            try writeCandidate(result, rootPath: options.value("--candidate-root"))
            printReport(result.report)
        case "describe-paper-sets":
            guard let path = options.value("--input"), let timestamp = options.value("--generated-at") else {
                throw CLIError.message("describe-paper-sets requires --input PATH --generated-at ISO8601")
            }
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let sets = try MagicCatalogProviderJSON.decodeDirectory(from: data)
            let result = try MagicCatalogBuilder().build(.init(
                fixture: .init(sets: sets), revision: 1, generatedAt: timestamp, includeAllPaperSets: true
            ))
            FileHandle.standardOutput.write(try MagicCatalogJSON.encode(result.release.sets))
        case "verify-release":
            guard let path = options.value("--path") else {
                throw CLIError.message("verify-release requires --path PATH")
            }
            let release = try loadSignedRelease(
                from: URL(fileURLWithPath: path),
                options: options
            )
            if let raw = options.value("--expected-revision"),
               Int(raw) != release.revision {
                throw CLIError.message("verified release revision does not match --expected-revision")
            }
            print(release.revision)
        case "publish":
            guard let environmentRaw = options.value("--environment"),
                  let environment = MagicCatalogPublicationEnvironment(rawValue: environmentRaw),
                  let siteRootRaw = options.value("--site-root"),
                  let candidateRootRaw = options.value("--candidate-root") else {
                throw CLIError.message(
                    "publish requires --environment production|staging --site-root PATH --candidate-root PATH"
                )
            }
            let requestedChangeClass = try parseChangeClass(options.value("--change-class"))
            guard let requestedChangeClass else {
                throw CLIError.message("--change-class is required for publish")
            }
            let activeRelease = try loadActiveRelease(options: options)
            let result = try loadCandidate(
                rootPath: candidateRootRaw,
                activeRelease: activeRelease
            )
            let expectedSurfaceDiff = MagicCatalogChangeClassifier.surfaceDiff(
                previousRelease: activeRelease,
                currentRelease: result.release
            )
            let expectedClassification = MagicCatalogChangeClassifier.classify(
                previousRelease: activeRelease,
                currentRelease: result.release,
                surfaceDiff: expectedSurfaceDiff
            )
            let recomputedChangeClass = try MagicCatalogCandidateValidator.bindPublicationClass(
                requestedChangeClass: requestedChangeClass,
                report: result.report,
                recomputedClassification: expectedClassification
            )
            guard recomputedChangeClass != .none else {
                throw CLIError.message("cannot publish a candidate with change class none")
            }
            let material = try MagicCatalogSigningKeyLoader.load(
                environment: environment,
                changeClass: recomputedChangeClass
            )
            let signed = try MagicCatalogSigner.sign(
                result,
                privateKey: material.privateKey,
                keyID: material.keyID
            )
            let publisher = MagicCatalogFilesystemPublisher(
                root: URL(fileURLWithPath: siteRootRaw, isDirectory: true),
                environment: environment
            )
            let receipt = try publisher.publish(signed, activeRelease: activeRelease)
            try writeReport(result.report, path: options.value("--report"))
            printReport(result.report)
            print("published \(receipt.immutableObjectPath); pointer \(receipt.currentPointerPath)")
        case "help", "--help", "-h":
            print(usage)
        default:
            throw CLIError.message("unknown command \(command)\n\n\(usage)")
        }
    }

    private static func build(options: CLIOptions) async throws -> MagicCatalogBuildResult {
        let activeRelease = try loadActiveRelease(options: options)
        let authorizedRemovalCodes = try parseRemovalCodes(
            options.value("--allow-removal-codes")
        )
        let generatedAt = options.value("--generated-at") ?? MagicCatalogDate.formatTimestamp(Date())
        guard MagicCatalogDate.parseTimestamp(generatedAt) != nil else {
            throw CLIError.message("--generated-at must be an ISO-8601 timestamp")
        }
        let fixture: MagicCatalogProviderFixture
        if try options.bool("--live") {
            fixture = try await MagicCatalogScryfallProviderClient().fetchDirectory()
        } else {
            let path = options.value("--input") ?? "magic-publisher/fixtures/recorded-provider.json"
            fixture = try read(MagicCatalogProviderFixture.self, from: URL(fileURLWithPath: path))
        }
        let revision: Int
        if let raw = options.value("--revision"), let value = Int(raw) {
            revision = value
        } else {
            revision = (activeRelease?.revision ?? 0) + 1
        }
        return try MagicCatalogBuilder().build(
            MagicCatalogBuildRequest(
                fixture: fixture,
                activeRelease: activeRelease,
                revision: revision,
                generatedAt: generatedAt,
                authorizedRemovalCodes: authorizedRemovalCodes
            )
        )
    }

    private static func loadActiveRelease(options: CLIOptions) throws -> MagicCatalogRelease? {
        guard let raw = options.value("--active-release") else { return nil }
        let url = URL(fileURLWithPath: raw)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try loadSignedRelease(from: url, options: options)
    }

    private static func loadSignedRelease(
        from url: URL,
        options: CLIOptions
    ) throws -> MagicCatalogRelease {
        let envelope = try read(MagicCatalogReleaseEnvelope.self, from: url)
        let keysPath = options.value("--trusted-keys-file")
        let keys = try loadPinnedKeys(path: keysPath)
        guard !keys.isEmpty else {
            throw CLIError.message("a trusted key file is required to verify a Magic release")
        }
        return try MagicCatalogSignatureVerifier.verify(envelope: envelope, keys: keys)
    }

    private static func parseChangeClass(
        _ raw: String?
    ) throws -> MagicCatalogChangeClass? {
        guard let raw else { return nil }
        guard let changeClass = MagicCatalogChangeClass(rawValue: raw) else {
            throw CLIError.message(
                "--change-class must be none, contentOnly, authority, newSet, or unknown"
            )
        }
        return changeClass
    }

    private static func loadPinnedKeys(path: String?) throws
        -> [MagicCatalogSignatureVerifier.PinnedKey] {
        guard let path else { return [] }
        let raw = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
        let assignment = raw
            .split(whereSeparator: \.isNewline)
            .map(String.init)
            .first { $0.contains("MAGIC_CATALOG_PINNED_KEYS") }
        let value = assignment?
            .split(separator: "=", maxSplits: 1)
            .dropFirst()
            .first
            .map(String.init)
            ?? raw
        let cleaned = value
            .replacingOccurrences(of: "//", with: "")
            .replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.split(separator: ";").compactMap { entry in
            let text = String(entry)
            guard let separator = text.firstIndex(of: ":") ?? text.firstIndex(of: "=") else {
                return nil
            }
            let id = String(text[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            let encoded = String(text[text.index(after: separator)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = MagicCatalogBase64URL.decode(encoded), data.count == 32,
                  let key = try? Curve25519.Signing.PublicKey(rawRepresentation: data) else {
                return nil
            }
            return MagicCatalogSignatureVerifier.PinnedKey(id: id, publicKey: key)
        }
    }

    private static func writeReport(_ report: MagicCatalogReviewReport, path: String?) throws {
        guard let path else { return }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try MagicCatalogJSON.encode(report).write(to: url, options: .atomic)
    }

    private static func writeCandidate(
        _ result: MagicCatalogBuildResult,
        rootPath: String?
    ) throws {
        guard let rootPath else { return }
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try MagicCatalogJSON.encode(result.release).write(
            to: root.appendingPathComponent("catalog-payload.json"),
            options: .atomic
        )
        try MagicCatalogJSON.encode(result.report).write(
            to: root.appendingPathComponent("review-report.json"),
            options: .atomic
        )
    }

    private static func loadCandidate(
        rootPath: String,
        activeRelease: MagicCatalogRelease?
    ) throws -> MagicCatalogBuildResult {
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        let result = MagicCatalogBuildResult(
            release: try read(
                MagicCatalogRelease.self,
                from: root.appendingPathComponent("catalog-payload.json")
            ),
            report: try read(
                MagicCatalogReviewReport.self,
                from: root.appendingPathComponent("review-report.json")
            )
        )
        try MagicCatalogCandidateValidator.validate(result, activeRelease: activeRelease)
        return result
    }

    private static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CLIError.message("missing input file: \(url.path)")
        }
        return try MagicCatalogJSON.decode(type, from: Data(contentsOf: url))
    }

    private static func printReport(_ report: MagicCatalogReviewReport) {
        print("Magic catalog revision \(report.revision)")
        print("descriptors: \(report.descriptorCount)")
        let added = report.addedCodes.isEmpty ? "none" : report.addedCodes.joined(separator: ", ")
        let changed = report.changedCodes.isEmpty ? "none" : report.changedCodes.joined(separator: ", ")
        let content = report.contentChangedCodes.isEmpty
            ? "none"
            : report.contentChangedCodes.joined(separator: ", ")
        let authority = report.authorityChangedCodes.isEmpty
            ? "none"
            : report.authorityChangedCodes.joined(separator: ", ")
        let removed = report.removedCodes.isEmpty ? "none" : report.removedCodes.joined(separator: ", ")
        let scanner = report.scannerProjectionChangedCodes.isEmpty
            ? "none"
            : report.scannerProjectionChangedCodes.joined(separator: ", ")
        let browse = report.browseProjectionChangedCodes.isEmpty
            ? "none"
            : report.browseProjectionChangedCodes.joined(separator: ", ")
        let routing = report.routingProjectionChangedCodes.isEmpty
            ? "none"
            : report.routingProjectionChangedCodes.joined(separator: ", ")
        print("change class: \(report.changeClass.rawValue)")
        print("added: \(added)")
        print("changed: \(changed)")
        print("content: \(content)")
        print("authority: \(authority)")
        print("removed: \(removed)")
        print("scanner projection changes: \(scanner)")
        print("browse projection changes: \(browse)")
        print("routing projection changes: \(routing)")
        print("warnings: \(report.warnings.count)")
        print("meaningful changes: \(report.hasMeaningfulChanges)")
    }

    private static let usage = """
    magic-catalog-publisher validate [--input PATH | --live true] [--active-release PATH]
        [--trusted-keys-file PATH] [--revision N] [--generated-at ISO8601]
        [--allow-removal-codes CODE1,CODE2,...]
        [--candidate-root PATH] [--report PATH]
    magic-catalog-publisher verify-release --path PATH --trusted-keys-file PATH
        [--expected-revision N]
    magic-catalog-publisher describe-paper-sets --input PATH --generated-at ISO8601
    magic-catalog-publisher publish --candidate-root PATH --site-root PATH
        --environment production|staging --change-class NAME [--active-release PATH]
    """
}

private struct CLIOptions {
    private var values: [String: String] = [:]

    static let known: Set<String> = [
        "--active-release",
        "--allow-removal-codes",
        "--candidate-root",
        "--change-class",
        "--environment",
        "--expected-revision",
        "--generated-at",
        "--input",
        "--live",
        "--path",
        "--report",
        "--revision",
        "--site-root",
        "--trusted-keys-file",
    ]


    init(_ arguments: [String]) throws {
        var index = 0
        while index < arguments.count {
            let key = arguments[index]
            guard key.hasPrefix("--"), index + 1 < arguments.count else {
                throw CLIError.message("option \(key) requires a value")
            }
            // D8: refuse misspelt and repeated options instead of ignoring them.
            guard Self.known.contains(key) else { throw CLIError.message("unknown option \(key)") }
            guard values[key] == nil else { throw CLIError.message("repeated option \(key)") }
            values[key] = arguments[index + 1]
            index += 2
        }
    }

    /// "true" or "false" only; anything else is an error, never a silent false.
    func bool(_ name: String) throws -> Bool {
        switch values[name] {
        case nil, "false": return false
        case "true": return true
        case let other?: throw CLIError.message("\(name) must be true or false, not \(other)")
        }
    }

    func value(_ key: String) -> String? { values[key] }
}

private func parseRemovalCodes(_ raw: String?) throws -> Set<String> {
    guard let raw else { return [] }
    guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return []
    }
    let values = raw
        .split(separator: ",", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    guard !values.contains(where: \.isEmpty) else {
        throw CLIError.message("--allow-removal-codes contains an empty code entry")
    }
    return Set(values.map(MagicCatalogPolicy.normalizedCode))
}

private enum CLIError: Error, CustomStringConvertible {
    case usage
    case message(String)

    var description: String {
        switch self {
        case .usage: return "missing command; run with --help"
        case .message(let message): return message
        }
    }
}
