import XCTest
import UIKit
@testable import TradingCardScanner

final class CardFinishRenderPlanTests: XCTestCase {
    private let confirmed = VariantResolution.uniqueInCatalog

    func testConfirmedRawFoilUsesDispersedCollectionCadence() {
        let plan = CardFinishRenderPlan.make(
            variant: .foil,
            resolution: confirmed,
            treatments: [],
            motionUsage: .passive,
            reduceMotion: false,
            reduceTransparency: false,
            policy: .live
        )

        XCTAssertEqual(plan.family, .dispersed)
        XCTAssertEqual(plan.mode, .live)
        XCTAssertFalse(plan.isReverse)
    }

    func testNeonTreatmentUsesNeonFamilyForDetail() {
        let plan = CardFinishRenderPlan.make(
            variant: .foil,
            resolution: confirmed,
            treatments: [.neonInk],
            motionUsage: .detail,
            reduceMotion: false,
            reduceTransparency: false,
            policy: .live
        )

        XCTAssertEqual(plan.family, .neon)
        XCTAssertEqual(plan.mode, .live)
    }

    func testReverseIsEligibleButNonfoilIsDisabled() {
        let reverse = CardFinishRenderPlan.make(
            variant: .reverse,
            resolution: confirmed,
            treatments: [],
            motionUsage: .passive,
            reduceMotion: false,
            reduceTransparency: false,
            policy: .live
        )
        let nonfoil = CardFinishRenderPlan.make(
            variant: .nonfoil,
            resolution: confirmed,
            treatments: [],
            motionUsage: .passive,
            reduceMotion: false,
            reduceTransparency: false,
            policy: .live
        )

        XCTAssertEqual(reverse.family, .dispersed)
        XCTAssertTrue(reverse.isReverse)
        XCTAssertEqual(nonfoil.mode, .disabled)
        XCTAssertNil(nonfoil.family)
    }

    func testUnconfirmedResolutionDoesNotRenderEvenForFoil() {
        for resolution in [nil, VariantResolution.catalogSilent, .imported] {
            let plan = CardFinishRenderPlan.make(
                variant: .foil,
                resolution: resolution,
                treatments: [],
                motionUsage: .passive,
                reduceMotion: false,
                reduceTransparency: false,
                policy: .live
            )

            XCTAssertEqual(plan.mode, .disabled)
            XCTAssertNil(plan.family)
        }
    }

    func testAccessibilityAndPolicyModesKeepStaticIdentityOrDisableTransparency() {
        let reducedMotion = CardFinishRenderPlan.make(
            variant: .holo,
            resolution: confirmed,
            treatments: [],
            motionUsage: .passive,
            reduceMotion: true,
            reduceTransparency: false,
            policy: .live
        )
        let staticCollection = CardFinishRenderPlan.make(
            variant: .holo,
            resolution: confirmed,
            treatments: [],
            motionUsage: .passive,
            reduceMotion: false,
            reduceTransparency: false,
            policy: .staticCollection
        )
        let transparent = CardFinishRenderPlan.make(
            variant: .holo,
            resolution: confirmed,
            treatments: [],
            motionUsage: .passive,
            reduceMotion: false,
            reduceTransparency: true,
            policy: .live
        )

        XCTAssertEqual(reducedMotion.mode, .staticSurface)
        XCTAssertEqual(staticCollection.mode, .staticSurface)
        XCTAssertEqual(transparent.mode, .disabled)
    }

    func testStaticCollectionPolicyKeepsDetailMotionLive() {
        let plan = CardFinishRenderPlan.make(
            variant: .holo,
            resolution: confirmed,
            treatments: [],
            motionUsage: .detail,
            reduceMotion: false,
            reduceTransparency: false,
            policy: .staticCollection
        )

        XCTAssertEqual(plan.mode, .live)
    }

    func testEmergencyPoliciesHaveExplicitOutcomes() {
        let staticAll = CardFinishRenderPlan.make(
            variant: .foil,
            resolution: confirmed,
            treatments: [],
            motionUsage: .detail,
            reduceMotion: false,
            reduceTransparency: false,
            policy: .staticAll
        )
        let disabled = CardFinishRenderPlan.make(
            variant: .foil,
            resolution: confirmed,
            treatments: [],
            motionUsage: .detail,
            reduceMotion: false,
            reduceTransparency: false,
            policy: .disabled
        )

        XCTAssertEqual(staticAll.mode, .staticSurface)
        XCTAssertEqual(disabled.mode, .disabled)
        XCTAssertNil(disabled.family)
    }

    func testUnverifiedLocalPhotoDoesNotAuthorizeFoil() {
        XCTAssertFalse(CardFinishArtworkSurface.allowsLocalPhoto(filename: nil))
        XCTAssertFalse(CardFinishArtworkSurface.allowsLocalPhoto(filename: "user-photo.image"))
#if DEBUG || CARD_FINISH_PERF_HARNESS
        XCTAssertTrue(CardFinishArtworkSurface.allowsLocalPhoto(
            filename: PortfolioDebugFixtures.cardFinishPerformanceArtworkFilename
        ))
#else
        XCTAssertFalse(CardFinishArtworkSurface.allowsLocalPhoto(filename: "card-finish-performance.image"))
#endif
    }

    func testMaterialAndCoveragePreserveExistingEligibility() {
        let cases: [(PhysicalVariant, [MagicTreatment], CardFinishMaterial?, CardFinishCoverage)] = [
            (.foil, [], .standardFoil, .fullSurfaceApproximation),
            (.holo, [], .genericHolo, .fullSurfaceApproximation),
            (.reverse, [], .reverseHolo, .borderOnlyApproximation),
            (.foil, [.neonInk], .neon, .fullSurfaceApproximation),
            (.reverse, [.neonInk], .neon, .borderOnlyApproximation),
            (.etched, [], nil, .none),
            (.pokeBall, [], nil, .none),
            (.masterBall, [], nil, .none),
            (.normal, [], nil, .none),
            (.nonfoil, [], nil, .none)
        ]
        for (variant, treatments, material, coverage) in cases {
            let plan = CardFinishRenderPlan.make(
                variant: variant, resolution: confirmed, treatments: treatments,
                motionUsage: .detail, reduceMotion: false,
                reduceTransparency: false, policy: .live
            )
            XCTAssertEqual(plan.material, material, variant.id)
            XCTAssertEqual(plan.coverage, coverage, variant.id)
        }
    }

    func testInactiveSceneUsesStaticSurfaceWithoutOverridingDisabledPolicy() {
        for policy in [CardFinishPerformancePolicy.live, .staticCollection, .staticAll, .disabled] {
            let plan = CardFinishRenderPlan.make(
                variant: .holo, resolution: confirmed, treatments: [],
                motionUsage: .detail, reduceMotion: false,
                reduceTransparency: false, policy: policy, allowsLiveMotion: false
            )
            XCTAssertEqual(plan.mode, policy == .disabled ? .disabled : .staticSurface)
        }
    }

    func testBackendRequestCannotOverrideEligibilityOrAccessibility() {
        for selection in [CardFinishRendererSelection.automatic, .legacy, .shader] {
            for policy in [CardFinishPerformancePolicy.live, .staticAll, .disabled] {
                let plan = CardFinishRenderPlan.make(
                    variant: .foil, resolution: confirmed, treatments: [],
                    motionUsage: .detail, reduceMotion: false,
                    reduceTransparency: false, policy: policy
                )
                XCTAssertEqual(selection.backend(for: plan), policy == .disabled ? nil : .legacy)
            }
            for resolution in [nil, VariantResolution.catalogSilent, .imported] {
                let plan = CardFinishRenderPlan.make(
                    variant: .foil, resolution: resolution, treatments: [],
                    motionUsage: .detail, reduceMotion: false,
                    reduceTransparency: false, policy: .live
                )
                XCTAssertNil(selection.backend(for: plan))
                XCTAssertNil(plan.material)
                XCTAssertEqual(plan.coverage, .none)
            }
            let transparent = CardFinishRenderPlan.make(
                variant: .foil, resolution: confirmed, treatments: [],
                motionUsage: .detail, reduceMotion: false,
                reduceTransparency: true, policy: .live
            )
            XCTAssertNil(selection.backend(for: transparent))
        }
    }

    func testMaterialDetailRequestIsScopedAndFallsBackUntilCompiled() {
        let plan = CardFinishRenderPlan.make(
            variant: .holo, resolution: confirmed, treatments: [],
            motionUsage: .detail, reduceMotion: false,
            reduceTransparency: false, policy: .live
        )
        let selection = CardFinishRendererSelection.materialDetail
        XCTAssertEqual(selection.backend(for: plan, shaderAvailable: true), .legacy)
        XCTAssertEqual(selection.backend(for: plan, shaderAvailable: false, allowsMaterialDetail: true), .legacy)
        XCTAssertEqual(selection.backend(for: plan, shaderAvailable: true, allowsMaterialDetail: true), .shader)
        XCTAssertEqual(selection.shaderModel(allowsMaterialDetail: true), .material)
        XCTAssertEqual(selection.shaderModel(allowsMaterialDetail: false), .slice2)
        XCTAssertEqual(CardFinishRendererSelection.shader.shaderModel(allowsMaterialDetail: true), .slice2)
        XCTAssertNil(CardFinishRendererSelection.automatic.experimentalModel)
        XCTAssertNil(CardFinishRendererSelection.legacy.experimentalModel)
        XCTAssertEqual(CardFinishRendererSelection.shader.experimentalModel, .slice2)
        XCTAssertEqual(selection.experimentalModel, .material)
    }

    func testMaterialDetailPreservesAccessibilityAndMotionPolicy() {
        for policy in [CardFinishPerformancePolicy.live, .staticCollection, .staticAll, .disabled] {
            for reduceMotion in [false, true] {
                for reduceTransparency in [false, true] {
                    for visible in [false, true] {
                        let plan = CardFinishRenderPlan.make(
                            variant: .reverse, resolution: confirmed, treatments: [],
                            motionUsage: .detail, reduceMotion: reduceMotion,
                            reduceTransparency: reduceTransparency, policy: policy,
                            allowsLiveMotion: visible
                        )
                        let disabled = reduceTransparency || policy == .disabled
                        let staticOnly = reduceMotion || !visible || policy == .staticAll
                        XCTAssertEqual(plan.mode, disabled ? .disabled : (staticOnly ? .staticSurface : .live))
                        XCTAssertEqual(plan.coverage, disabled ? .none : .borderOnlyApproximation)
                        XCTAssertEqual(CardFinishRendererSelection.materialDetail.backend(
                            for: plan, shaderAvailable: true, allowsMaterialDetail: true
                        ), disabled ? nil : .shader)
                    }
                }
            }
        }
    }

    func testMaterialDetailCannotGrantUnconfirmedOrNonfoilEligibility() {
        for resolution in [nil, VariantResolution.catalogSilent, .imported, confirmed] {
            for variant in [PhysicalVariant.holo, .nonfoil] {
                let plan = CardFinishRenderPlan.make(
                    variant: variant, resolution: resolution, treatments: [],
                    motionUsage: .detail, reduceMotion: false,
                    reduceTransparency: false, policy: .live
                )
                let eligible = variant.id == PhysicalVariant.holo.id && resolution == confirmed
                XCTAssertEqual(CardFinishRendererSelection.materialDetail.backend(
                    for: plan, shaderAvailable: true, allowsMaterialDetail: true
                ), eligible ? .shader : nil)
            }
        }
    }

    func testCatalogPreviewUsesVerifiedMembershipWithoutOwnershipResolution() {
        let evidence = VariantEvidence(game: .magic, setID: "test", cardNumber: "1",
                                       catalogVariants: [.foil, .nonfoil])
        for policy in [CardFinishPerformancePolicy.live, .staticCollection, .staticAll] {
            let plan = CardFinishRenderPlan.makeCatalogPreview(
                variant: .foil, evidence: evidence, treatments: [],
                reduceTransparency: false, policy: policy
            )
            XCTAssertEqual(plan.mode, .staticSurface)
            XCTAssertEqual(plan.material, .standardFoil)
        }
        for variant in [nil, PhysicalVariant.nonfoil, .holo, .reverse] {
            XCTAssertEqual(CardFinishRenderPlan.makeCatalogPreview(
                variant: variant, evidence: evidence, treatments: [],
                reduceTransparency: false, policy: .live
            ).mode, .disabled)
        }
    }

    func testCatalogPreviewRejectsProvisionalMembershipAndAccessibilityOverrides() {
        for membership in [false, true] {
            let evidence = VariantEvidence(game: .magic, setID: "test", cardNumber: "1",
                catalogVariants: [.foil], physicalCoverageVerified: false,
                explicitMembershipSupported: membership)
            XCTAssertEqual(CardFinishRenderPlan.makeCatalogPreview(
                variant: .foil, evidence: evidence, treatments: [],
                reduceTransparency: false, policy: .live
            ).mode, .disabled)
        }
        let evidence = VariantEvidence(game: .magic, setID: "test", cardNumber: "1",
                                       catalogVariants: [.foil])
        XCTAssertEqual(CardFinishRenderPlan.makeCatalogPreview(
            variant: .foil, evidence: evidence, treatments: [],
            reduceTransparency: true, policy: .live
        ).mode, .disabled)
        XCTAssertEqual(CardFinishRenderPlan.makeCatalogPreview(
            variant: .foil, evidence: evidence, treatments: [],
            reduceTransparency: false, policy: .disabled
        ).mode, .disabled)
    }

    func testMaterialGridScopesAndComparisonPolicies() {
        let plan = CardFinishRenderPlan.make(
            variant: .holo, resolution: confirmed, treatments: [],
            motionUsage: .passive, reduceMotion: false,
            reduceTransparency: false, policy: .live
        )
        for selection in [CardFinishRendererSelection.materialStaticGrid, .materialLiveGrid] {
            XCTAssertTrue(selection.enablesCatalogPreview)
            XCTAssertEqual(selection.experimentalModel, .material)
            XCTAssertEqual(selection.backend(for: plan, shaderAvailable: true), .legacy)
            XCTAssertEqual(selection.backend(for: plan, shaderAvailable: false, allowsMaterialGrid: true), .legacy)
            XCTAssertEqual(selection.backend(for: plan, shaderAvailable: true, allowsMaterialGrid: true), .shader)
            XCTAssertEqual(selection.backend(for: plan, shaderAvailable: true, allowsMaterialDetail: true), .shader)
            XCTAssertEqual(selection.shaderModel(allowsMaterialDetail: false, allowsMaterialGrid: true), .material)
            XCTAssertFalse(selection.forcesStaticGrid(allowsMaterialGrid: false))
            XCTAssertEqual(selection.forcesStaticGrid(allowsMaterialGrid: true), selection == .materialStaticGrid)
        }
        for selection in [CardFinishRendererSelection.automatic, .legacy, .shader, .materialDetail] {
            XCTAssertFalse(selection.enablesCatalogPreview)
            XCTAssertFalse(selection.forcesStaticGrid(allowsMaterialGrid: true))
        }
        XCTAssertEqual(CardFinishRendererSelection.materialDetail.backend(
            for: plan, shaderAvailable: true, allowsMaterialGrid: true
        ), .legacy)
    }

    func testCatalogReversePreviewRetainsApproximateBorder() {
        let evidence = VariantEvidence(game: .magic, setID: "test", cardNumber: "1",
                                       catalogVariants: [.reverse])
        let plan = CardFinishRenderPlan.makeCatalogPreview(
            variant: .reverse, evidence: evidence, treatments: [],
            reduceTransparency: false, policy: .live
        )
        XCTAssertEqual(plan.mode, .staticSurface)
        XCTAssertEqual(plan.coverage, .borderOnlyApproximation)
    }

    func testSpecializedMotifsRequireExactCompatibleEvidence() {
        XCTAssertEqual(CardFoilSpecializedPattern.select(variant: .etched, treatments: []), .etched)
        XCTAssertEqual(CardFoilSpecializedPattern.select(variant: .foil, treatments: [.textured]), .textured)
        XCTAssertEqual(CardFoilSpecializedPattern.select(variant: .foil, treatments: [.surgeFoil]), .surge)
        XCTAssertEqual(CardFoilSpecializedPattern.select(variant: .foil, treatments: [.galaxyFoil]), .galaxy)
        XCTAssertEqual(CardFoilSpecializedPattern.select(variant: .foil, treatments: [.serialized, .surgeFoil]), .surge)
        for treatments: [MagicTreatment] in [[], [.cosmicFoil], [.neonInk],
                                             [.surgeFoil, .textured],
                                             [.textured, .surgeFoil],
                                             [.galaxyFoil, .unclassified("future")]] {
            XCTAssertNil(CardFoilSpecializedPattern.select(variant: .foil, treatments: treatments))
        }
        for variant in [PhysicalVariant.holo, .reverse, .nonfoil] {
            XCTAssertNil(CardFoilSpecializedPattern.select(variant: variant, treatments: [.galaxyFoil]))
        }
        XCTAssertNil(CardFoilSpecializedPattern.select(variant: .etched, treatments: [.rippleFoil]))
    }

    func testSpecializedEtchedIsOptInAndRespectsEligibility() {
        for allowed in [false, true] {
            for resolution in [nil, VariantResolution.imported, .catalogSilent, confirmed] {
                for reduceTransparency in [false, true] {
                    let plan = CardFinishRenderPlan.make(
                        variant: .etched, resolution: resolution, treatments: [],
                        motionUsage: .detail, reduceMotion: true,
                        reduceTransparency: reduceTransparency, policy: .live,
                        allowsSpecializedEvidence: allowed
                    )
                    let eligible = allowed && resolution == confirmed && !reduceTransparency
                    XCTAssertEqual(plan.mode, eligible ? .staticSurface : .disabled)
                    XCTAssertEqual(plan.specializedPattern, eligible ? .etched : nil)
                }
            }
        }
    }

    func testSpecializedRendererIsDetailScopedAndPreservesFallback() {
        let plan = CardFinishRenderPlan.make(
            variant: .foil, resolution: confirmed, treatments: [.surgeFoil],
            motionUsage: .detail, reduceMotion: false, reduceTransparency: false,
            policy: .live, allowsSpecializedEvidence: true
        )
        let selection = CardFinishRendererSelection.specializedDetail
        XCTAssertEqual(plan.specializedPattern, .surge)
        XCTAssertEqual(selection.experimentalModel, .specialized)
        XCTAssertEqual(selection.backend(for: plan, shaderAvailable: true, allowsMaterialGrid: true), .legacy)
        XCTAssertEqual(selection.backend(for: plan, shaderAvailable: false, allowsMaterialDetail: true), .legacy)
        XCTAssertEqual(selection.backend(for: plan, shaderAvailable: true, allowsMaterialDetail: true), .shader)
        XCTAssertEqual(selection.shaderModel(allowsMaterialDetail: true), .specialized)
        XCTAssertFalse(selection.enablesCatalogPreview)
        let generic = CardFinishRenderPlan.make(
            variant: .foil, resolution: confirmed, treatments: [],
            motionUsage: .detail, reduceMotion: false, reduceTransparency: false,
            policy: .live, allowsSpecializedEvidence: true
        )
        XCTAssertNil(generic.specializedPattern)
        XCTAssertEqual(selection.backend(for: generic, shaderAvailable: true, allowsMaterialDetail: true), .legacy)
        let disabled = CardFinishRenderPlan.make(
            variant: .foil, resolution: confirmed, treatments: [.surgeFoil],
            motionUsage: .detail, reduceMotion: false, reduceTransparency: false,
            policy: .disabled, allowsSpecializedEvidence: true
        )
        XCTAssertNil(selection.backend(for: disabled, shaderAvailable: true, allowsMaterialDetail: true))
    }

    @MainActor
    func testSpecializedShapeStyleCompilerOnDevice() async throws {
#if targetEnvironment(simulator)
        throw XCTSkip("Specialized shader compilation and rendering require physical-device verification.")
#else
        for pattern in CardFoilSpecializedPattern.allCases {
            try await pattern.shader(tilt: .zero, intensity: 0.7).compile(as: .shapeStyle)
        }
#endif
    }

    func testExplicitShaderRequiresAvailabilityAndNeverOverridesEligibility() {
        for policy in [CardFinishPerformancePolicy.live, .staticAll, .disabled] {
            let plan = CardFinishRenderPlan.make(
                variant: .holo, resolution: confirmed, treatments: [],
                motionUsage: .detail, reduceMotion: false,
                reduceTransparency: false, policy: policy
            )
            XCTAssertEqual(CardFinishRendererSelection.automatic.backend(for: plan, shaderAvailable: true),
                           policy == .disabled ? nil : .legacy)
            XCTAssertEqual(CardFinishRendererSelection.legacy.backend(for: plan, shaderAvailable: true),
                           policy == .disabled ? nil : .legacy)
            XCTAssertEqual(CardFinishRendererSelection.shader.backend(for: plan, shaderAvailable: true),
                           policy == .disabled ? nil : .shader)
        }
        let inaccessible = CardFinishRenderPlan.make(
            variant: .holo, resolution: confirmed, treatments: [],
            motionUsage: .detail, reduceMotion: false,
            reduceTransparency: true, policy: .live
        )
        XCTAssertNil(CardFinishRendererSelection.shader.backend(for: inaccessible, shaderAvailable: true))
    }

    @MainActor
    func testShaderCompilationGateCoalescesRequestsAndCachesSuccess() async {
        var attempts = 0
        let gate = CardFoilCompilationGate {
            attempts += 1
            await Task.yield()
        }
        XCTAssertEqual(gate.status, .idle)
        async let first: Void = gate.prepare()
        async let second: Void = gate.prepare()
        _ = await (first, second)
        await gate.prepare()
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(gate.status, .ready)
    }

    @MainActor
    func testShaderCompilationGateCachesFailureAndKeepsLegacy() async {
        struct ExpectedFailure: Error {}
        var attempts = 0
        let gate = CardFoilCompilationGate {
            attempts += 1
            throw ExpectedFailure()
        }
        await gate.prepare()
        await gate.prepare()
        XCTAssertEqual(attempts, 1)
        XCTAssertFalse(gate.status.isReady)
        guard case .failed = gate.status else { return XCTFail("Expected compiler failure") }
        let plan = CardFinishRenderPlan.make(
            variant: .holo, resolution: confirmed, treatments: [],
            motionUsage: .detail, reduceMotion: false,
            reduceTransparency: false, policy: .live
        )
        XCTAssertEqual(CardFinishRendererSelection.shader.backend(for: plan,
                    shaderAvailable: gate.status.isReady), .legacy)
    }

    @MainActor
    func testIndependentShaderGatesPreserveEitherSuccessfulModel() async {
        struct ExpectedFailure: Error {}
        for failingModel in [CardFoilShaderModel.slice2, .material] {
            let slice2 = CardFoilCompilationGate {
                if failingModel == .slice2 { throw ExpectedFailure() }
            }
            let candidate = CardFoilCompilationGate {
                if failingModel == .material { throw ExpectedFailure() }
            }
            await slice2.prepare()
            await candidate.prepare()
            XCTAssertTrue(slice2.status.isTerminal)
            XCTAssertTrue(candidate.status.isTerminal)
            for model in [CardFoilShaderModel.slice2, .material] {
                XCTAssertEqual(model.isReady(slice2: slice2.status, material: candidate.status),
                               model != failingModel)
            }
        }
        // Baseline compilation must never authorize the third shader.
        XCTAssertFalse(CardFoilShaderModel.specialized.isReady(slice2: .ready, material: .ready))
    }

    @MainActor
    func testActualShapeStyleCompilerOnDevice() async throws {
#if targetEnvironment(simulator)
        throw XCTSkip("Native Metal shape-style compilation is verified on a physical device; simulator lab captures remain supported.")
#else
        let gate = CardFoilCompilationGate()
        await gate.prepare()
        XCTAssertTrue(gate.status.isReady, String(describing: gate.status))
#endif
    }

    func testShaderInputsClampInvalidAndExtremeValues() {
        let input = CardFoilShaderInputs(
            tilt: CGSize(width: CGFloat.infinity, height: CGFloat(-4)),
            intensity: Float.nan, roughness: -8, spectralStrength: 8, neon: false
        )
        XCTAssertEqual(input.tilt, CGSize(width: CGFloat(0), height: CGFloat(-1)))
        XCTAssertEqual(input.intensity, 0)
        XCTAssertEqual(input.roughness, 0.12, accuracy: 0.0001)
        XCTAssertEqual(input.spectralStrength, 1)
    }

    func testShaderProfilesHaveBoundedUniforms() {
        for material in [CardFinishMaterial.standardFoil, .genericHolo, .reverseHolo, .neon] {
            let input = CardFoilShaderInputs(material: material, tilt: .zero)
            XCTAssertTrue((0...1).contains(input.intensity))
            XCTAssertTrue((0.12...1).contains(input.roughness))
            XCTAssertTrue((0...1).contains(input.spectralStrength))
            XCTAssertEqual(input.neon, material == .neon)
        }
    }

    func testMaterialProfilesHaveDistinctBoundedProvisionalParameters() {
        let foil = CardFoilMaterialProfile(material: .standardFoil)
        let holo = CardFoilMaterialProfile(material: .genericHolo)
        let reverse = CardFoilMaterialProfile(material: .reverseHolo)
        let neon = CardFoilMaterialProfile(material: .neon)
        XCTAssertGreaterThan(foil.highlightWidth, holo.highlightWidth)
        XCTAssertGreaterThan(holo.diffractionCycles, foil.diffractionCycles)
        // Periodic lattice microstructure is off by default for every material.
        XCTAssertEqual([foil, holo, reverse, neon].map(\.grainStrength), [0, 0, 0, 0])
        XCTAssertNotEqual(reverse, holo)
        XCTAssertNotEqual(neon, foil)
        for profile in [foil, holo, reverse, neon] {
            XCTAssertTrue((0...0.9).contains(profile.anisotropy))
            XCTAssertTrue((0.06...0.35).contains(profile.highlightWidth))
            XCTAssertTrue((0.5...4).contains(profile.diffractionCycles))
            XCTAssertTrue((0...0.25).contains(profile.grainStrength))
            XCTAssertTrue((2...36).contains(profile.grainFrequency))
            XCTAssertTrue((0...1).contains(profile.fresnelStrength))
        }
    }

    func testMaterialProfileClampsInvalidAndExtremeInputs() {
        let profile = CardFoilMaterialProfile(
            anisotropy: Float.infinity, highlightWidth: -1, diffractionCycles: 100,
            grainStrength: -1, grainFrequency: Float.nan, fresnelStrength: 2
        )
        XCTAssertEqual(profile.anisotropy, 0)
        XCTAssertEqual(profile.highlightWidth, 0.06, accuracy: 0.0001)
        XCTAssertEqual(profile.diffractionCycles, 4)
        XCTAssertEqual(profile.grainStrength, 0)
        XCTAssertEqual(profile.grainFrequency, 12)
        XCTAssertEqual(profile.fresnelStrength, 1)
    }

    func testMaterialTuningCanDisableGrainWithoutChangingDiffractionOrFresnel() {
        let original = CardFoilMaterialProfile(material: .genericHolo)
        let tuned = original.tuning(anisotropy: 0.2, grainStrength: 0, highlightWidth: 0.2)
        XCTAssertEqual(tuned.grainStrength, 0)
        XCTAssertEqual(tuned.diffractionCycles, original.diffractionCycles)
        XCTAssertEqual(tuned.grainFrequency, original.grainFrequency)
        XCTAssertEqual(tuned.fresnelStrength, original.fresnelStrength)
        XCTAssertNotEqual(tuned.anisotropy, original.anisotropy)
    }

    @MainActor
    func testMaterialShapeStyleCompilerOnDevice() async throws {
#if targetEnvironment(simulator)
        throw XCTSkip("Candidate Metal shape-style compilation requires physical-device verification.")
#else
        let input = CardFoilShaderInputs(material: .genericHolo, tilt: .zero)
        try await CardFoilMaterialProfile(material: .genericHolo)
            .shader(inputs: input).compile(as: .shapeStyle)
#endif
    }

    func testExistingTreatmentPrecedenceIsPreservedUntilCalibration() {
        let cases: [([MagicTreatment], SheenFamily)] = [
            ([.neonInk, .surgeFoil], .neon),
            ([.surgeFoil, .neonInk], .dispersed)
        ]
        for (treatments, family) in cases {
            let plan = CardFinishRenderPlan.make(
                variant: .foil, resolution: confirmed, treatments: treatments,
                motionUsage: .detail, reduceMotion: false,
                reduceTransparency: false, policy: .live
            )
            XCTAssertEqual(plan.family, family)
        }
    }

#if DEBUG || CARD_FINISH_PERF_HARNESS
    func testPerformanceFixtureSpecKeepsRequestedFinishCountAndControls() {
        let finishFixture = PortfolioDebugFixtures.cardFinishPerformanceFixtureSpec(
            scenario: .gridOnly,
            rowCount: 48
        )
        let controlFixture = PortfolioDebugFixtures.cardFinishPerformanceFixtureSpec(
            scenario: .nonfoilControl,
            rowCount: 12
        )

        XCTAssertEqual(finishFixture.eligibleFinishRowCount, 48)
        XCTAssertEqual(finishFixture.nonfoilControlRowCount, 1)
        XCTAssertEqual(finishFixture.sealedControlRowCount, 1)
        XCTAssertEqual(finishFixture.rawCardRowCount, 49)
        XCTAssertEqual(finishFixture.totalRowCount, 50)

        XCTAssertEqual(controlFixture.eligibleFinishRowCount, 0)
        XCTAssertEqual(controlFixture.nonfoilControlRowCount, 12)
        XCTAssertEqual(controlFixture.sealedControlRowCount, 1)
        XCTAssertEqual(controlFixture.totalRowCount, 13)
    }

    func testPerformanceFixtureUsesOneStableArtworkFilename() {
        XCTAssertEqual(
            PortfolioDebugFixtures.cardFinishPerformanceArtworkFilename,
            "card-finish-performance.image"
        )
    }

    func testNamedArtworkSaveReplacesTheSameFixtureFile() throws {
        let data = try XCTUnwrap(UIImage(systemName: "circle.fill")?.pngData())
        let filename = "card-finish-performance-test.image"
        defer { CollectionArtworkStore.remove(filename: filename) }

        XCTAssertEqual(CollectionArtworkStore.save(data, filename: filename), filename)
        XCTAssertEqual(CollectionArtworkStore.save(data, filename: filename), filename)
        XCTAssertNotNil(CollectionArtworkStore.image(filename: filename))
    }

    func testFreshArtworkSavePreservesCachedDerivativesAndOverwriteInvalidatesThem() throws {
        let data = try XCTUnwrap(UIImage(systemName: "circle.fill")?.pngData())
        let first = try XCTUnwrap(CollectionArtworkStore.save(data))
        defer { CollectionArtworkStore.remove(filename: first) }
        let cached = try XCTUnwrap(CollectionArtworkStore.image(filename: first, maximumPixelDimension: 100))
        let second = try XCTUnwrap(CollectionArtworkStore.save(data))
        defer { CollectionArtworkStore.remove(filename: second) }
        XCTAssertTrue(CollectionArtworkStore.image(filename: first, maximumPixelDimension: 100) === cached)
        XCTAssertEqual(CollectionArtworkStore.save(data, filename: first), first)
        XCTAssertFalse(CollectionArtworkStore.image(filename: first, maximumPixelDimension: 100) === cached)
    }
#endif
}
