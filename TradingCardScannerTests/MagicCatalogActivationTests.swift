import XCTest
@testable import TradingCardScanner

/// Magic answers only from the signed v2 catalog (D3). Hosted activation,
/// projection events and failure drills live in `Stage4MagicDeliveryDrillTests`.
final class MagicCatalogActivationTests: XCTestCase {
    func testProductionOriginUsesCanonicalCatalogHostname() {
        XCTAssertEqual(MagicCatalogV2Bootstrap.productionBaseURL.absoluteString, "https://catalog.scan-stash.com")
        XCTAssertEqual(MagicCatalogV2Bootstrap.originBase(bundle: .main), MagicCatalogV2Bootstrap.productionBaseURL)
        XCTAssertTrue(MagicCatalogV2Bootstrap.isEnabled())
        XCTAssertTrue(MagicCatalogV2Bootstrap.configuredCoordinator().usesLocalAuthority)
    }

    func testMagicV2PointerAllowsStagingOnlyInLocalSigningBuilds() {
        let staging = "https://catalog-staging.scan-stash.com"
        let production = MagicCatalogV2Bootstrap.productionBaseURL
        XCTAssertEqual(MagicCatalogV2Bootstrap.originBase(staging, allowsStaging: true).absoluteString, staging)
        XCTAssertEqual(MagicCatalogV2Bootstrap.originBase(staging + "/", allowsStaging: true).absoluteString, staging)
        for raw in [staging, "https://catalog-staging.scan-stash.com.example", "http://catalog.scan-stash.com",
                    "$(MAGIC_CATALOG_BASE_URL)", ""] {
            XCTAssertEqual(MagicCatalogV2Bootstrap.originBase(raw, allowsStaging: false), production, raw)
        }
        XCTAssertEqual(MagicCatalogV2Bootstrap.originBase(nil, allowsStaging: true), production)
        XCTAssertEqual(
            MagicCatalogV2Bootstrap.pointerURL(base: MagicCatalogV2Bootstrap.originBase(staging, allowsStaging: true))
                .absoluteString,
            "https://catalog-staging.scan-stash.com/magic/v2/current.json"
        )
    }

    func testAFailedV2SeedFallsBackToBundledMetadataWithoutFetching() async {
        let builds = BuildCount()
        let coordinator = MagicCatalogCoordinator(localCatalog: { builds.increment(); return nil })
        XCTAssertTrue(coordinator.usesLocalAuthority)
        async let first = coordinator.localAuthorityCatalog()
        async let second = coordinator.localAuthorityCatalog()
        let catalogs = await [first, second]
        XCTAssertTrue(catalogs.allSatisfy { $0 == nil })
        XCTAssertEqual(builds.value, 1, "Concurrent and later callers share one seed build")

        await coordinator.bindCollection { true }
        guard case .notModified = await coordinator.refresh() else { return XCTFail("A failed seed has nothing to refresh") }
        XCTAssertEqual(builds.value, 1)
        let revision = await coordinator.revision
        XCTAssertNil(revision)
        let registry = await coordinator.registry
        XCTAssertEqual(registry.browseSets, MagicCatalogRegistry.bundledSeed.browseSets)

        let off = MagicCatalogCoordinator()
        XCTAssertFalse(off.usesLocalAuthority, "With Magic v2 off there is no local catalog to build")
        guard case .notModified = await off.refresh() else { return XCTFail("No catalog, no refresh") }
    }
}

private final class BuildCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
