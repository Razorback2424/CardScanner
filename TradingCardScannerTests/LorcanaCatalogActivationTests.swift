import Foundation
import SwiftData
import XCTest
@testable import TradingCardScanner

/// Reviewed physical-catalog activation for the Debug review routes. Production
/// Lorcana delivery is the v2 channel (`LorcanaCatalogV2Tests`); the review
/// references here are synthetic.
@MainActor
final class LorcanaCatalogActivationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let canonicalID = UUID(uuidString: "80000000-0000-0000-0000-000000000001")!
    private let printingID = UUID(uuidString: "90000000-0000-0000-0000-000000000001")!
    private let secondID = UUID(uuidString: "90000000-0000-0000-0000-000000000002")!
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("LorcanaActivation-\(UUID())") }

    private func catalog(name: String = "Fixture Elsa", two: Bool = false) throws -> LorcanaPhysicalCatalogManifest {
        let footer = try LorcanaPrintedIdentity(collectorNumber: "207", denominator: "204", language: "en", printedSetMarker: "1")
        let alias = LorcanaSourceAlias(provider: "fixture", id: "family")
        let family = LorcanaPrintFamily(footer: footer, providerSetCode: "TFC", name: name, version: nil,
            rarity: "fixture", layout: "normal", sourceAliases: [alias], footerEvidenceReference: "fixture:footer")
        let records = [printingID] + (two ? [secondID] : [])
        let printings = records.map { id in
            LorcanaPhysicalPrinting(id: id, identity: .init(canonicalCardID: canonicalID, footer: footer,
                artworkID: UUID(uuidString: "A0000000-0000-0000-0000-000000000001")!, distributionID: "booster",
                stamp: nil, size: id == printingID ? .standard : .oversized, layout: "normal"),
                providerSetCode: "TFC", setName: "Fixture First Chapter", artworkLabel: "Fixture artwork",
                distributionLabel: "Fixture Booster", imageURL: nil, status: .verified,
                identityEvidence: LorcanaPhysicalEvidenceKind.allCases.map { .init(kind: $0, reference: "fixture:\($0.rawValue)") },
                finishes: [.init(finish: .normal, evidenceReferences: ["fixture:normal"]),
                           .init(finish: .foil, evidenceReferences: ["fixture:foil"])],
                finishUniverseEvidenceReference: "fixture:finishes", sourceAliases: [alias])
        }
        let manifest = LorcanaPhysicalCatalogManifest(schemaVersion: 2, reviewedAt: now.addingTimeInterval(-1),
            printFamilies: [family], canonicalCards: [.init(id: canonicalID, name: name, version: nil,
                relationshipEvidenceReferences: ["fixture:canonical"])], physicalPrintings: printings,
            universes: [.init(footer: footer, printingIDs: records, isComplete: true, evidenceReference: "fixture:universe")], corrections: [])
        return manifest
    }
    private func mutate(_ manifest: LorcanaPhysicalCatalogManifest,
                        _ change: (inout [String: Any]) -> Void) throws -> LorcanaPhysicalCatalogManifest {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        var object = try JSONSerialization.jsonObject(with: encoder.encode(manifest)) as! [String: Any]
        change(&object)
        return try decoder.decode(LorcanaPhysicalCatalogManifest.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private func source(two: Bool = false) throws -> LorcanaReviewCatalogSource {
        try LorcanaReviewCatalogSource(manifest: catalog(two: two))
    }
    private func identifier(_ snapshot: GameCatalogSnapshot) throws -> ScanIdentifier {
        guard case let .identified(subject) = snapshot.recognizer.identify([.init(text: "207/204 EN 1")]) else {
            throw CatalogLookupError.invalidAdapterOutcome
        }
        return subject.identifier
    }
    private func snapshot(_ coordinator: LorcanaReviewCatalogSource) async throws -> GameCatalogSnapshot {
        let value = await coordinator.currentSnapshot()
        return try XCTUnwrap(value)
    }
    private func container() throws -> ModelContainer {
        let schema = Schema([CollectedCard.self, PriceRecord.self, CollectionActivity.self, InventoryEvent.self,
                             ReferenceQuote.self, PriceObservation.self, PriceCheckDay.self])
        return try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
    private func waitUntil(_ predicate: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return predicate()
    }

    func testRollbackCollisionAndIdenticalRevisionPolicy() async throws {
        let source = try source()
        guard case .notModified = await source.activate(try catalog(), revision: 1) else { return XCTFail() }
        guard case .activated = await source.activate(try catalog(), revision: 2) else { return XCTFail() }
        guard case let .rejected(rollback) = await source.activate(try catalog(), revision: 1) else { return XCTFail() }
        XCTAssertEqual(rollback as? LorcanaReviewCatalogSource.ActivationError, .revisionRollback)
        guard case let .rejected(collision) = await source.activate(try catalog(name: "Changed"), revision: 2) else { return XCTFail() }
        XCTAssertEqual(collision as? LorcanaReviewCatalogSource.ActivationError, .revisionCollision)
        let revision = await source.currentSnapshot()?.revision
        XCTAssertEqual(revision, 2)
    }

    func testTransitionCannotReuseUUIDOrRemoveFinishEvidence() async throws {
        let source = try source()
        let changes: [(inout [String: Any]) -> Void] = [
            { record in var identity = record["identity"] as! [String: Any]; identity["stamp"] = "New stamp"; record["identity"] = identity },
            { $0["finishes"] = [($0["finishes"] as! [[String: Any]])[0]] },
            { record in var finishes = record["finishes"] as! [[String: Any]]; finishes[0]["evidenceReferences"] = ["fixture:replacement-proof"]; record["finishes"] = finishes },
            { $0["identityEvidence"] = LorcanaPhysicalEvidenceKind.allCases.map { ["kind": $0.rawValue, "reference": "fixture:new-proof"] } }
        ]
        for change in changes {
            let altered = try mutate(catalog()) { catalog in
                var records = catalog["physicalPrintings"] as! [[String: Any]]
                change(&records[0]); catalog["physicalPrintings"] = records
            }
            guard case let .rejected(error) = await source.activate(altered, revision: 2) else { return XCTFail() }
            XCTAssertEqual(error as? LorcanaPhysicalCatalog.ValidationError, .invalidTransition)
        }
        let revision = await source.currentSnapshot()?.revision
        XCTAssertEqual(revision, 1)
    }

    func testExplicitSupersessionRetainsOldUUIDAndWithdrawsItsAuthority() async throws {
        let source = try source()
        let corrected = try mutate(catalog()) { catalog in
            var old = (catalog["physicalPrintings"] as! [[String: Any]])[0], next = old
            old["status"] = "superseded"; next["id"] = secondID.uuidString
            var identity = next["identity"] as! [String: Any]; identity["stamp"] = "Corrected stamp"; next["identity"] = identity
            next["finishes"] = [(next["finishes"] as! [[String: Any]])[0]]
            catalog["physicalPrintings"] = [old, next]
            var universe = (catalog["universes"] as! [[String: Any]])[0]; universe["printingIDs"] = [secondID.uuidString]
            catalog["universes"] = [universe]
            catalog["corrections"] = [["id": UUID().uuidString, "fromPrintingIDs": [printingID.uuidString],
                "toPrintingIDs": [secondID.uuidString], "evidenceReferences": ["fixture:reviewed-correction"]]]
        }
        guard case let .activated(snapshot) = await source.activate(corrected, revision: 2),
              let adapter = snapshot.catalog as? LorcanaCatalogAdapter else { return XCTFail() }
        let registry = adapter.registry
        XCTAssertNotNil(registry.physicalCatalog?.printingByID[printingID])
        XCTAssertThrowsError(try LorcanaCatalogAdapter(registry: registry).validateVariantCorrection(
            printingID: printingID.uuidString.lowercased(), variantID: "normal"))
        try LorcanaCatalogAdapter(registry: registry).validateVariantCorrection(printingID: secondID.uuidString.lowercased(), variantID: "normal")
    }

    func testMetadataOnlyActivationPublishesCoherentImmutableSnapshotAndStalesChoices() async throws {
        let coordinator = try source(two: true)
        let initial = try await snapshot(coordinator), oldIdentifier = try identifier(initial)
        guard case let .needsPrintingChoice(_, choices) = try await initial.catalog.lookup(oldIdentifier) else { return XCTFail() }
        let stream = await coordinator.activationSnapshots(); var iterator = stream.makeAsyncIterator()
        guard case .activated = await coordinator.activate(try catalog(name: "Corrected fixture", two: true), revision: 2) else { return XCTFail() }
        let event = await iterator.next(), next = try XCTUnwrap(event), rebased = try next.catalog.identifierForRetry(oldIdentifier)
        XCTAssertNotEqual(next.catalog.generation, initial.catalog.generation)
        XCTAssertEqual(try identifier(next).catalogGeneration, next.catalog.generation)
        XCTAssertEqual(rebased.fields, oldIdentifier.fields)
        XCTAssertEqual(next.variantPolicy.selectableVariants, initial.variantPolicy.selectableVariants)
        XCTAssertEqual(choices[0].catalogGeneration, initial.catalog.generation)
        do { _ = try await next.catalog.resolve(choices[0], for: rebased); XCTFail() } catch CatalogLookupError.invalidPrintingChoice {}
        let oldResolution = try await initial.catalog.resolve(choices[0], for: oldIdentifier)
        XCTAssertTrue(oldResolution.card.name.hasPrefix("Fixture Elsa"))
        XCTAssertFalse(oldResolution.card.name.contains("Corrected fixture"))
    }

    func testContainerBindingRebindAndRetiredSessionProtectCollectionAuthority() async throws {
        let registry = try LorcanaCatalogRegistry(manifest: catalog())
        let coordinator = try source()
        let raw = try CardGameRuntimeContainer(runtimes: [LorcanaGameRuntime(registry: registry, coordinator: coordinator).runtime])
        let container = try container(), session = LorcanaTestSession()
        let bound = try await raw.bound(to: container, isCurrent: { session.isCurrent })
        let source = try XCTUnwrap(bound.runtime(for: .lorcana)?.activationSource)
        let first = await source.currentSnapshot()
        XCTAssertEqual(first?.revision, 1)
        guard case .activated = await coordinator.activate(try catalog(name: "Corrected fixture"), revision: 2) else { return XCTFail() }
        let updated = await source.currentSnapshot()
        XCTAssertEqual(updated?.revision, 2)
        let rebound = try await raw.bound(to: container), reboundSource = try XCTUnwrap(rebound.runtime(for: .lorcana)?.activationSource)
        let reboundSnapshot = await reboundSource.currentSnapshot()
        XCTAssertEqual(reboundSnapshot?.catalog.generation, updated?.catalog.generation)
        XCTAssertFalse(CollectionStore.canInstallCatalogAdapter(LorcanaCatalogAdapter(registry: registry), revision: 1, for: container))
        session.isCurrent = false
        guard case .activated = await coordinator.activate(try catalog(), revision: 3) else { return XCTFail() }
        let retired = await source.currentSnapshot()
        XCTAssertNil(retired)
        // The retired container retains revision 2; a replacement installs 3.
        XCTAssertTrue(CollectionStore.canInstallCatalogAdapter(updated!.catalog, revision: 2, for: container))
        let replacement = try self.container(), fresh = try await raw.bound(to: replacement)
        let freshSource = try XCTUnwrap(fresh.runtime(for: .lorcana)?.activationSource), freshSnapshot = await freshSource.currentSnapshot()
        XCTAssertEqual(freshSnapshot?.revision, 3)
    }

    func testBoundBrowseAndImportFollowTheSameActivatedPhysicalGeneration() async throws {
        let registry = try LorcanaCatalogRegistry(manifest: catalog(two: true))
        let coordinator = try source(two: true)
        let raw = try CardGameRuntimeContainer(runtimes: [LorcanaGameRuntime(registry: registry, coordinator: coordinator).runtime])
        let container = try container(), bound = try await raw.bound(to: container)
        let browse = bound.makeBrowseCatalog(), sets = try await browse.sets(for: .lorcana)
        let oldPage = try await browse.cards(in: XCTUnwrap(sets.first), cursor: nil)
        let old = try XCTUnwrap(oldPage.items.first)
        _ = try await browse.details(for: old)
        guard case let .activated(next) = await coordinator.activate(try catalog(name: "Corrected fixture", two: true), revision: 2) else { return XCTFail() }
        let nextSets = try await browse.sets(for: .lorcana)
        let page = try await browse.cards(in: XCTUnwrap(nextSets.first), cursor: nil)
        XCTAssertTrue(page.items.allSatisfy { $0.catalogGeneration == next.catalog.generation && $0.name.hasPrefix("Corrected fixture") })
        do { _ = try await browse.details(for: old); XCTFail() } catch CatalogLookupError.staleCatalog {}
        let imports = await bound.currentImportAdapters()
        XCTAssertEqual(imports.adapter(for: .lorcana)?.generation, next.catalog.generation)
        XCTAssertEqual(next.browse?.generation, next.catalog.generation)
        XCTAssertEqual(next.importer?.generation, next.catalog.generation)
        XCTAssertEqual(Set(page.items.map(\.providerID)), Set(oldPage.items.map(\.providerID)))
    }

    func testActivationRejectsInFlightOldGenerationCompletion() async throws {
        let first = try LorcanaCatalogRegistry(manifest: catalog())
        let next = try LorcanaCatalogRegistry(manifest: catalog(name: "Corrected fixture"))
        let snapshot = GameCatalogSnapshot(revision: 1, catalog: LorcanaCatalogAdapter(registry: first),
            recognizer: LorcanaRecognitionAdapter(registry: first), variantPolicy: LorcanaVariantPolicy(registry: first))
        let gate = LorcanaLookupGate()
        let catalog = CardCatalog(gameCatalogAdapters: try .init(adapters: [LorcanaDelayedAdapter(base: .init(registry: first), gate: gate)]))
        let scan = try identifier(snapshot), lookup = Task { try await catalog.lookupOutcome(for: scan) }
        await gate.waitForStart()
        await catalog.install(LorcanaCatalogAdapter(registry: next)); await gate.resume()
        do { _ = try await lookup.value; XCTFail() } catch CatalogLookupError.staleCatalog {}
    }

    func testBoundActivationReachesScannerAndRecoveryRetryReopensPhysicalChoice() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let registry = try LorcanaCatalogRegistry(manifest: catalog(two: true))
        let coordinator = try source(two: true)
        let raw = try CardGameRuntimeContainer(runtimes: [LorcanaGameRuntime(registry: registry, coordinator: coordinator).runtime])
        let container = try container(), bound = try await raw.bound(to: container)
        let source = try XCTUnwrap(bound.runtime(for: .lorcana)?.activationSource)
        let model = ScannerViewModel(gameRegistry: bound.registry, catalog: bound.makeCardCatalog(),
            unresolvedScanStore: UnresolvedScanStore(fileURL: root.appendingPathComponent("recovery.json")))
        model.start(context: container.mainContext, startCamera: false, shouldRefreshMagicDirectory: false)
        defer { model.viewDisappeared() }
        model.observeCatalogActivations([source])
        func scannerGeneration() -> String? {
            guard case let .identified(subject) = model.scanner.recognitionOutcomeForTesting(["207/204 EN 1"]) else { return nil }
            return subject.identifier.catalogGeneration
        }
        let initiallyInstalled = await waitUntil { scannerGeneration() == registry.generation }
        XCTAssertTrue(initiallyInstalled)
        let initial = try await snapshot(coordinator)
        model.scanner.onConfirmedSubjectCandidate?(nil, UUID(), .init(identifier: try identifier(initial)), nil)
        let appeared = await waitUntil { model.pendingIdentityChoice != nil }
        XCTAssertTrue(appeared)
        model.dismissIdentityChoice()
        let filed = await waitUntil { !model.unresolvedScans.isEmpty }
        XCTAssertTrue(filed)
        let rowID = try XCTUnwrap(model.unresolvedScans.first?.id)
        guard case let .activated(next) = await coordinator.activate(try catalog(name: "Corrected fixture", two: true), revision: 2) else { return XCTFail() }
        let installed = await waitUntil { scannerGeneration() == next.catalog.generation }
        XCTAssertTrue(installed)
        model.resolveUnresolved(id: rowID, choice: .retryLookup)
        let retried = await waitUntil { model.pendingIdentityChoice?.identifier.catalogGeneration == next.catalog.generation }
        XCTAssertTrue(retried)
        XCTAssertEqual(model.pendingIdentityChoice?.displayCandidates.count, 2)
        XCTAssertTrue(try container.mainContext.fetch(FetchDescriptor<CollectedCard>()).isEmpty)
    }

    #if DEBUG && LOCAL_ONLY_SIGNING
    func testExplicitDebugKitActivatesTheReviewedManifestOffline() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let first = try LorcanaLocalReviewKit.make(manifest: catalog(), root: root, now: now)
        let snapshot = try await snapshot(first.coordinator)
        XCTAssertEqual(snapshot.revision, 1)
        XCTAssertEqual(first.runtime.descriptor.capabilities, [.scan, .browse, .pricing])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertNil(CardGameRuntimeContainer.appDefaults().runtime(for: .lorcana)?.activationSource as? LorcanaReviewCatalogSource)
        XCTAssertNotNil(first.runtime.pricing); XCTAssertNotNil(first.runtime.browse); XCTAssertNotNil(first.runtime.importer)
        XCTAssertTrue(snapshot.priceAuthority?.identityByPriceKey.isEmpty == true)
    }
    #endif
}

@MainActor private final class LorcanaTestSession { var isCurrent = true }

private actor LorcanaLookupGate {
    private var started = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var paused: CheckedContinuation<Void, Never>?
    func pause() async {
        await withCheckedContinuation { continuation in
            paused = continuation; started = true; startWaiter?.resume(); startWaiter = nil
        }
    }
    func waitForStart() async {
        if started { return }
        await withCheckedContinuation { startWaiter = $0 }
    }
    func resume() { paused?.resume(); paused = nil }
}

private struct LorcanaDelayedAdapter: GameCatalogAdapter {
    let base: LorcanaCatalogAdapter
    let gate: LorcanaLookupGate
    var game: CardGame { base.game }
    var generation: String { base.generation }
    func lookup(_ identifier: ScanIdentifier) async throws -> CatalogLookupOutcome {
        await gate.pause()
        return try await base.lookup(identifier)
    }
    func resolve(_ candidate: PhysicalPrintingCandidate, for identifier: ScanIdentifier) async throws -> CardCatalog.CatalogResolution {
        try await base.resolve(candidate, for: identifier)
    }
}
