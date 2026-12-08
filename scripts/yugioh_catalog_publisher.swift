// Build with scripts/build_yugioh_publisher.sh.
// Local files only. This executable has no deployment or credential provisioning.
import CryptoKit
import Foundation

@main
enum YuGiOhCatalogPublisher {
    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("Yu-Gi-Oh publication rejected: \(error)\n".utf8))
            exit(1)
        }
    }
    static func run() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first, args.count % 2 == 1 else { throw Failure.arguments }
        // D8: an unknown or misspelt option must fail, never be ignored.
        let known: Set<String> = [
            "--bundle", "--bundled-anchor", "--bundled-manifest", "--catalog", "--expected-game",
            "--expected-revision", "--genesis", "--input", "--key-id", "--keys", "--legacy-v1-anchor", "--manifest",
            "--output", "--parent-release", "--pointer", "--private-key-file", "--published-at",
            "--require-production-key", "--review-id", "--revision", "--site-root", "--status",
        ]
        var options: [String: String] = [:]
        for index in stride(from: 1, to: args.count, by: 2) {
            guard known.contains(args[index]), options[args[index]] == nil else { throw Failure.arguments }
            options[args[index]] = args[index + 1]
        }
        for name in ["--genesis", "--require-production-key"] {
            guard options[name].map({ $0 == "true" || $0 == "false" }) ?? true else { throw Failure.arguments }
        }
        // Booleans accept only "true" or "false". Production-key enforcement
        // defaults to on, so an omitted flag fails closed.
        func flag(_ name: String, default defaultValue: Bool) throws -> Bool {
            switch options["--" + name] {
            case nil: return defaultValue
            case "true": return true
            case "false": return false
            default: throw Failure.arguments
            }
        }
        func required(_ name: String) throws -> String {
            guard let value = options["--" + name], !value.isEmpty else { throw Failure.arguments }
            return value
        }
        func file(_ name: String) throws -> URL { URL(fileURLWithPath: try required(name)) }
        let keyData = try read(file("keys"), limit: 32_768)
        let encodedKeys = try JSONDecoder().decode([String: String].self, from: keyData)
        let keys = try encodedKeys.mapValues { encoded in
            guard let raw = Data(base64Encoded: encoded) else { throw Failure.keys }
            return try Curve25519.Signing.PublicKey(rawRepresentation: raw)
        }
        guard !keys.isEmpty, Set(keys.values.map(\.rawRepresentation)).count == keys.count else { throw Failure.keys }
        func verified(_ url: URL) throws -> (Data, YuGiOhCandidateEnvelope, YuGiOhCandidateManifest) {
            let bytes = try read(url, limit: YuGiOhReleaseWire.maximumEnvelopeBytes)
            let envelope = try JSONDecoder().decode(YuGiOhCandidateEnvelope.self, from: bytes)
            let manifest = try YuGiOhReleaseWire.verify(envelope, keys: keys, state: .approved, now: .now)
            try validateCatalog(envelope.catalog, manifest: manifest)
            return (bytes, envelope, manifest)
        }
        switch command {
        case "verify", "export-parent":
            let (_, envelope, manifest) = try verified(file("input"))
            if let expected = options["--expected-revision"], Int(expected) != manifest.revision { throw Failure.revision }
            if command == "export-parent" { try envelope.catalog.write(to: file("output"), options: .atomic) }
            print(manifest.revision)
        case "approve":
            let bytes = try read(file("catalog"), limit: YuGiOhReleaseWire.maximumCatalogBytes)
            let catalog = try object(bytes)
            guard let revision = Int(try required("revision")), revision > 0,
                  let generation = catalog["generation"] as? String,
                  let captured = catalog["capturedAt"] as? String else { throw Failure.revision }
            let parentBytes: Data
            let parentRevision: Int
            let checkpointSHA256: String?
            let ancestors: [Int: String]?
            if let parent = options["--parent-release"] {
                let (_, envelope, manifest) = try verified(URL(fileURLWithPath: parent))
                parentBytes = envelope.catalog; parentRevision = manifest.revision
                checkpointSHA256 = manifest.checkpointBaseSHA256
                ancestors = manifest.ancestryIncludingSelf
            } else {
                parentBytes = try read(file("bundle"), limit: YuGiOhReleaseWire.maximumCatalogBytes)
                parentRevision = 0
                checkpointSHA256 = YuGiOhReleaseWire.hash(parentBytes)
                ancestors = nil
            }
            guard revision > parentRevision else { throw Failure.revision }
            try transition(from: parentBytes, to: bytes)
            let keyID = try required("key-id")
            let keyBytes = try read(file("private-key-file"), limit: 128)
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: keyBytes)
            guard keys[keyID]?.rawRepresentation == key.publicKey.rawRepresentation else { throw Failure.keys }
            let manifest = YuGiOhCandidateManifest(schemaVersion: 2, revision: revision, generation: generation,
                policyVersion: YuGiOhReleaseWire.policy, path: "yugioh/v1/releases/\(revision)/catalog.json",
                sha256: YuGiOhReleaseWire.hash(bytes), bytes: bytes.count, status: YuGiOhPublicationState.approved.rawValue,
                capturedAt: captured, parentSHA256: YuGiOhReleaseWire.hash(parentBytes), reviewID: try required("review-id"),
                parentRevision: parentRevision > 0 ? parentRevision : nil, checkpointSHA256: checkpointSHA256,
                ancestors: ancestors)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let payload = try encoder.encode(manifest)
            let envelope = YuGiOhCandidateEnvelope(keyID: keyID, payload: YuGiOhReleaseWire.encodeURL(payload),
                signature: YuGiOhReleaseWire.encodeURL(try key.signature(for: payload)), catalog: bytes)
            _ = try YuGiOhReleaseWire.verify(envelope, keys: keys, state: .approved, now: .now)
            try validateCatalog(bytes, manifest: manifest)
            let signedBytes = try encoder.encode(envelope)
            guard signedBytes.count <= YuGiOhReleaseWire.maximumEnvelopeBytes else { throw YuGiOhCandidateError.oversized }
            try immutable(signedBytes, at: file("output"))
            print(revision)
        case "promote":
            let (bytes, envelope, manifest) = try verified(file("input"))
            let root = try file("site-root").appendingPathComponent("yugioh/v1")
            let pointer = root.appendingPathComponent("current.json")
            let parentBytes: Data
            let parentRevision: Int
            if FileManager.default.fileExists(atPath: pointer.path) {
                let (previousBytes, previous, previousManifest) = try verified(pointer)
                if previousManifest.revision == manifest.revision {
                    guard previousBytes == bytes else { throw Failure.immutable }
                    print(manifest.revision); return
                }
                guard manifest.revision > previousManifest.revision else { throw Failure.revision }
                if let ancestors = manifest.ancestors {
                    guard ancestors == previousManifest.ancestryIncludingSelf,
                          manifest.checkpointSHA256 == previousManifest.checkpointBaseSHA256 else { throw Failure.parent }
                }
                parentBytes = previous.catalog
                parentRevision = previousManifest.revision
            } else {
                parentBytes = try read(file("bundle"), limit: YuGiOhReleaseWire.maximumCatalogBytes)
                parentRevision = 0
            }
            guard manifest.parentSHA256 == YuGiOhReleaseWire.hash(parentBytes) else { throw Failure.parent }
            guard manifest.parentRevision == (parentRevision > 0 ? parentRevision : nil) else { throw Failure.parent }
            try transition(from: parentBytes, to: envelope.catalog)
            let release = root.appendingPathComponent("releases/\(manifest.revision)")
            try immutable(envelope.catalog, at: release.appendingPathComponent("catalog.json"))
            try immutable(bytes, at: release.appendingPathComponent("catalog-release.json"))
            // Re-read and verify before advancing any pointer. An interrupted
            // immutable upload leaves the old approved parent in place.
            _ = try verified(release.appendingPathComponent("catalog-release.json"))
            guard try read(release.appendingPathComponent("catalog.json"), limit: YuGiOhReleaseWire.maximumCatalogBytes) == envelope.catalog else { throw Failure.immutable }
            if FileManager.default.fileExists(atPath: pointer.path) {
                try read(pointer, limit: YuGiOhReleaseWire.maximumEnvelopeBytes).write(to: root.appendingPathComponent("previous.json"), options: .atomic)
            }
            try bytes.write(to: pointer, options: .atomic)
            print(manifest.revision)
        case "sign-v2":
            let game = options["--expected-game"] ?? "yugioh"
            let expectedState = try publicationState(options["--status"] ?? CatalogChannelPublicationState.approved.rawValue)
            let requireProductionKey = try flag("require-production-key", default: true)
            let limits = CatalogV2Limits.forGame(game)
            let manifestRaw = try read(file("manifest"), limit: limits.maximumManifestBytes)
            let unsignedManifest = try CatalogChannelWire.verifyUnsignedManifest(
                manifestRaw,
                expectedGame: game,
                expectedState: expectedState,
                limits: limits
            )
            let keyID = try required("key-id")
            let keyBytes = try read(file("private-key-file"), limit: 128)
            let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: keyBytes)
            guard keys[keyID]?.rawRepresentation == privateKey.publicKey.rawRepresentation else { throw Failure.keys }
            let manifestCanonical = try CatalogChannelWire.canonicalJSONData(unsignedManifest.payload)
            let signedManifestBytes = try CatalogChannelWire.signEnvelope(
                payload: manifestCanonical,
                keyID: keyID,
                privateKey: privateKey
            )
            let now = Date.now
            let verifiedManifest = try CatalogChannelWire.verifyManifestEnvelope(
                signedManifestBytes,
                expectedGame: game,
                keys: keys,
                expectedState: expectedState,
                requireProductionKey: requireProductionKey,
                limits: limits,
                now: now
            )
            let publishedAt: String
            if let explicitPublished = options["--published-at"] {
                publishedAt = explicitPublished
            } else {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime]
                publishedAt = formatter.string(from: now)
            }
            let manifestDigest = verifiedManifest.manifestEnvelopeSHA256
            let pointerPayload = CatalogPointerPayload(
                schemaVersion: 2,
                game: verifiedManifest.payload.game,
                revision: verifiedManifest.payload.revision,
                status: verifiedManifest.payload.status,
                generation: verifiedManifest.payload.generation,
                policyVersion: verifiedManifest.payload.policyVersion,
                publishedAt: publishedAt,
                manifestPath: "\(verifiedManifest.payload.game)/v2/manifests/\(manifestDigest).json",
                manifestSHA256: manifestDigest,
                manifestBytes: signedManifestBytes.count,
                parentRevision: verifiedManifest.payload.parentRevision,
                parentManifestSHA256: verifiedManifest.payload.parentManifestSHA256,
                reviewID: verifiedManifest.payload.reviewID
            )
            let pointerCanonical = try CatalogChannelWire.canonicalJSONData(pointerPayload)
            let signedPointerBytes = try CatalogChannelWire.signEnvelope(
                payload: pointerCanonical,
                keyID: keyID,
                privateKey: privateKey
            )
            let verifiedPointer = try CatalogChannelWire.verifyPointerEnvelope(
                signedPointerBytes,
                expectedGame: game,
                keys: keys,
                expectedState: expectedState,
                requireProductionKey: requireProductionKey,
                limits: limits,
                now: now
            )
            try CatalogChannelWire.verifyPointerManifestPair(
                pointer: verifiedPointer.payload,
                manifest: verifiedManifest.payload,
                manifestEnvelopeBytes: signedManifestBytes,
                limits: limits
            )
            let siteRoot = try file("site-root")
            let nextCatalog = try verifyShards(for: verifiedManifest, in: siteRoot, validateYuGiOh: game == "yugioh")
            let manifestDestination = siteRoot.appendingPathComponent(verifiedPointer.payload.manifestPath)
            let pointerDestination = siteRoot.appendingPathComponent("\(verifiedPointer.payload.game)/v2/current.json")
            try verifyFreshInstallAncestry(
                manifest: verifiedManifest, expectedState: expectedState, options: options,
                limits: limits, game: game, nextCatalog: nextCatalog
            )
            let previousPointerBytes: Data?
            if FileManager.default.fileExists(atPath: pointerDestination.path) {
                let existingPointerBytes = try read(pointerDestination, limit: limits.maximumPointerBytes)
                let existingPointer = try CatalogChannelWire.verifyPointerEnvelope(
                    existingPointerBytes,
                    expectedGame: game,
                    keys: keys,
                    expectedState: expectedState,
                    requireProductionKey: requireProductionKey,
                    limits: limits,
                    now: now
                )
                let existingManifestURL = siteRoot.appendingPathComponent(existingPointer.payload.manifestPath)
                let existingManifestBytes = try read(existingManifestURL, limit: limits.maximumManifestBytes)
                let existingManifest = try CatalogChannelWire.verifyManifestEnvelope(
                    existingManifestBytes,
                    pointer: existingPointer.payload,
                    expectedGame: game,
                    keys: keys,
                    expectedState: expectedState,
                    requireProductionKey: requireProductionKey,
                    limits: limits,
                    now: now
                )
                if verifiedManifest.payload.revision == existingManifest.payload.revision {
                    guard verifiedManifest.payload == existingManifest.payload else {
                        throw Failure.immutable
                    }
                    print(existingManifest.payload.revision)
                    return
                }
                guard verifiedManifest.payload.revision > existingManifest.payload.revision else {
                    throw Failure.revision
                }
                guard CatalogChannelWire.canInstallFromAncestry(
                    manifest: verifiedManifest,
                    activeRevision: existingPointer.payload.revision,
                    activeManifestSHA256: existingManifest.manifestEnvelopeSHA256,
                    bundledAnchorSHA256: nil,
                    legacyV1AnchorSHA256: nil
                ) else {
                    throw Failure.parent
                }
                if game == "yugioh", let nextCatalog {
                    let previousCatalog = try verifyShards(for: existingManifest, in: siteRoot, validateYuGiOh: true)!
                    try YuGiOhCatalog.validateTransition(
                        from: previousCatalog,
                        to: nextCatalog,
                        reviewedSameSnapshot: expectedState == .approved
                    )
                }
                previousPointerBytes = existingPointerBytes
            } else {
                previousPointerBytes = nil
            }
            try immutable(signedManifestBytes, at: manifestDestination, limit: limits.maximumManifestBytes)
            let persistedManifestBytes = try read(manifestDestination, limit: limits.maximumManifestBytes)
            guard persistedManifestBytes == signedManifestBytes else { throw Failure.immutable }
            _ = try CatalogChannelWire.verifyManifestEnvelope(
                persistedManifestBytes,
                pointer: verifiedPointer.payload,
                expectedGame: game,
                keys: keys,
                expectedState: expectedState,
                requireProductionKey: requireProductionKey,
                limits: limits,
                now: now
            )
            try FileManager.default.createDirectory(at: pointerDestination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let previousPointerBytes {
                let previousDestination = siteRoot.appendingPathComponent("\(verifiedPointer.payload.game)/v2/previous.json")
                try previousPointerBytes.write(to: previousDestination, options: .atomic)
            }
            try signedPointerBytes.write(to: pointerDestination, options: .atomic)
            print(verifiedManifest.payload.revision)
        case "verify-v2":
            let game = options["--expected-game"] ?? "yugioh"
            let expectedState = try publicationState(options["--status"] ?? CatalogChannelPublicationState.approved.rawValue)
            let requireProductionKey = try flag("require-production-key", default: true)
            let limits = CatalogV2Limits.forGame(game)
            let siteRoot = try file("site-root")
            let pointerURL = options["--pointer"].map { URL(fileURLWithPath: $0) }
                ?? siteRoot.appendingPathComponent("\(game)/v2/current.json")
            let pointerBytes = try read(pointerURL, limit: limits.maximumPointerBytes)
            let verifiedPointer = try CatalogChannelWire.verifyPointerEnvelope(
                pointerBytes,
                expectedGame: game,
                keys: keys,
                expectedState: expectedState,
                requireProductionKey: requireProductionKey,
                limits: limits
            )
            if let expected = options["--expected-revision"], Int(expected) != verifiedPointer.payload.revision {
                throw Failure.revision
            }
            let manifestURL = siteRoot.appendingPathComponent(verifiedPointer.payload.manifestPath)
            let manifestBytes = try read(manifestURL, limit: limits.maximumManifestBytes)
            let verifiedManifest = try CatalogChannelWire.verifyManifestEnvelope(
                manifestBytes,
                pointer: verifiedPointer.payload,
                expectedGame: game,
                keys: keys,
                expectedState: expectedState,
                requireProductionKey: requireProductionKey,
                limits: limits
            )
            let verifiedCatalog = try verifyShards(for: verifiedManifest, in: siteRoot, validateYuGiOh: game == "yugioh")
            try verifyFreshInstallAncestry(
                manifest: verifiedManifest,
                expectedState: expectedState,
                options: options,
                limits: limits,
                game: game,
                nextCatalog: verifiedCatalog
            )
            print(verifiedManifest.payload.revision)
        default: throw Failure.arguments
        }
    }

    static func verifyFreshInstallAncestry(
        manifest: VerifiedCatalogManifest,
        expectedState: CatalogChannelPublicationState,
        options: [String: String],
        limits: CatalogV2Limits,
        game: String,
        nextCatalog: YuGiOhCatalog?
    ) throws {
        guard expectedState == .approved else { return }
        // Magic's first revision has nothing to chain to: it is the revision
        // the app bundles, and every later revision must name its envelope.
        let genesis: Bool
        switch options["--genesis"] {
        case nil, "false": genesis = false
        case "true": genesis = true
        default: throw Failure.arguments
        }
        if genesis {
            let payload = manifest.payload
            guard game == "magic", payload.revision == 1, payload.parentRevision == nil,
                  payload.parentManifestSHA256 == nil, payload.ancestors?.isEmpty ?? true,
                  options["--bundle"] == nil, options["--bundled-anchor"] == nil,
                  options["--bundled-manifest"] == nil else { throw Failure.parent }
            return
        }

        var bundledAnchor: String?
        var legacyAnchor: String?
        var extraLegacyAnchors = Set<String>()

        if let bundledManifestPath = options["--bundled-manifest"] {
            let bundledBytes = try read(URL(fileURLWithPath: bundledManifestPath), limit: limits.maximumManifestBytes)
            let bundledManifest = try CatalogChannelWire.verifyUnsignedManifest(
                bundledBytes,
                expectedGame: game,
                expectedState: .bundled,
                limits: limits
            )
            if let bundledCapturedAt = CatalogChannelWire.parseISOUTC(bundledManifest.payload.capturedAt),
               let nextCapturedAt = CatalogChannelWire.parseISOUTC(manifest.payload.capturedAt),
               nextCapturedAt < bundledCapturedAt {
                throw Failure.catalog
            }
            bundledAnchor = bundledManifest.manifestEnvelopeSHA256
            if let embeddedLegacy = bundledManifest.payload.legacyV1AnchorSHA256 {
                legacyAnchor = embeddedLegacy
            }
        }
        if let bundlePath = options["--bundle"] {
            let bundleBytes = try read(URL(fileURLWithPath: bundlePath), limit: YuGiOhReleaseWire.maximumCatalogBytes)
            let bundleHash = YuGiOhReleaseWire.hash(bundleBytes)
            extraLegacyAnchors.insert(bundleHash)
            if game == "yugioh", let nextCatalog {
                let bundledCatalog = try YuGiOhCatalog(data: bundleBytes)
                try YuGiOhCatalog.validateTransition(
                    from: bundledCatalog,
                    to: nextCatalog,
                    reviewedSameSnapshot: expectedState == .approved
                )
            }
        }
        if let explicitBundled = options["--bundled-anchor"] {
            guard explicitBundled.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
                throw Failure.arguments
            }
            bundledAnchor = explicitBundled
        }
        if let explicitLegacy = options["--legacy-v1-anchor"] {
            guard explicitLegacy.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
                throw Failure.arguments
            }
            extraLegacyAnchors.insert(explicitLegacy)
        }

        guard bundledAnchor != nil || legacyAnchor != nil || !extraLegacyAnchors.isEmpty else {
            throw Failure.missingTrustedAnchor
        }
        guard CatalogChannelWire.canInstallFromAncestry(
            manifest: manifest, activeRevision: nil, activeManifestSHA256: nil,
            bundledAnchorSHA256: bundledAnchor, legacyV1AnchorSHA256: legacyAnchor,
            additionalLegacyV1Anchors: extraLegacyAnchors
        ) else { throw Failure.parent }
    }

    static func verifyShards(for manifest: VerifiedCatalogManifest, in siteRoot: URL, validateYuGiOh: Bool) throws -> YuGiOhCatalog? {
        var shardBytesByID: [String: Data] = [:]
        shardBytesByID.reserveCapacity(manifest.payload.shards.count)
        for shard in manifest.payload.shards {
            let shardURL = siteRoot.appendingPathComponent(shard.path)
            let shardBytes = try read(shardURL, limit: shard.bytes)
            guard shardBytes.count == shard.bytes,
                  CatalogChannelWire.sha256Hex(shardBytes) == shard.sha256 else {
                throw Failure.immutable
            }
            shardBytesByID[shard.id] = shardBytes
        }
        guard validateYuGiOh else { return nil }
        return try YuGiOhCatalog(
            shardedManifest: manifest,
            loadShard: { entry in
                guard let bytes = shardBytesByID[entry.id] else { throw Failure.immutable }
                return bytes
            },
            publicationRevision: manifest.payload.revision
        )
    }

    enum Failure: Error { case arguments, keys, revision, parent, immutable, catalog, missingTrustedAnchor }
    static func publicationState(_ raw: String) throws -> CatalogChannelPublicationState {
        guard let state = CatalogChannelPublicationState(rawValue: raw) else { throw Failure.arguments }
        return state
    }
    static func read(_ url: URL, limit: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        let bytes = try handle.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit else { throw YuGiOhCandidateError.oversized }
        return bytes
    }
    static func object(_ bytes: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { throw Failure.catalog }
        return object
    }
    static func immutable(_ bytes: Data, at url: URL, limit: Int = YuGiOhReleaseWire.maximumEnvelopeBytes) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            guard try read(url, limit: limit) == bytes else { throw Failure.immutable }
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let temporary = url.deletingLastPathComponent().appendingPathComponent(".yugioh-upload-\(UUID())")
            defer { try? FileManager.default.removeItem(at: temporary) }
            try bytes.write(to: temporary, options: .atomic)
            // Exclusive hard-link creation publishes complete bytes without
            // Foundation's unsupported atomic + withoutOverwriting combination.
            do { try FileManager.default.linkItem(at: temporary, to: url) }
            catch {
                guard (try? read(url, limit: limit)) == bytes else { throw error }
            }
        }
    }
    static func validateCatalog(_ bytes: Data, manifest: YuGiOhCandidateManifest) throws {
        // Execute the real app loader, including every typed schema, identity,
        // edition, membership, quantity and automatic-eligibility predicate.
        _ = try YuGiOhCatalog(data: bytes)
        let catalog = try object(bytes)
        guard catalog["schemaVersion"] as? Int == 1, catalog["policyVersion"] as? String == YuGiOhReleaseWire.policy,
              catalog["generation"] as? String == manifest.generation,
              catalog["capturedAt"] as? String == manifest.capturedAt,
              let captured = YuGiOhReleaseWire.date(manifest.capturedAt),
              let marketRows = catalog["printings"] as? [[String: Any]], !marketRows.isEmpty else { throw Failure.catalog }
        let rows = marketRows + (catalog["referencePrintings"] as? [[String: Any]] ?? [])
        var timestamps = Set<String>()
        for row in rows {
            guard let members = row["m"] as? [[String: Any]] else { throw Failure.catalog }
            for member in members {
                guard let stamp = member["s"] as? String else { throw Failure.catalog }
                timestamps.insert(stamp)
            }
        }
        guard timestamps.allSatisfy({ YuGiOhReleaseWire.date($0).map { $0 <= captured } == true }) else { throw Failure.catalog }
    }
    static func transition(from parent: Data, to next: Data) throws {
        let old = try YuGiOhCatalog(data: parent)
        let new = try YuGiOhCatalog(data: next)
        guard old.generation != new.generation || parent == next else { throw Failure.catalog }
        try YuGiOhCatalog.validateTransition(from: old, to: new, reviewedSameSnapshot: true)
    }
}
