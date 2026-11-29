import Foundation
import XCTest
@testable import TradingCardScanner

@MainActor
final class CardFinishMotionSourceTests: XCTestCase {
    func testStartupAndUnusedChannelsDoNotCreateMotionSampler() {
        var creationCount = 0
        let source = CardFinishMotionSource(makeSampler: {
            creationCount += 1
            return TestMotionSampler()
        })

        _ = source.channel(for: .passive)
        _ = source.channel(for: .detail)
        XCTAssertEqual(source.activeRegistrationCount, 0)
        XCTAssertEqual(creationCount, 0)
    }

    func testReduceMotionDefersSamplerUntilAnEligibleRegistration() {
        let sampler = TestMotionSampler()
        var creationCount = 0
        var reduceMotionEnabled = true
        let source = CardFinishMotionSource(
            makeSampler: {
                creationCount += 1
                return sampler
            },
            reduceMotionEnabled: { reduceMotionEnabled }
        )
        let owner = TestRegistrationOwner()
        let suppressed = source.register(.passive, owner: owner)
        source.unregister(suppressed)
        XCTAssertEqual(creationCount, 0)

        reduceMotionEnabled = false
        let active = source.register(.detail, owner: owner)
        XCTAssertEqual(creationCount, 1)
        XCTAssertFalse(sampler.isStopped)
        source.unregister(active)
        XCTAssertTrue(sampler.isStopped)

        let restarted = source.register(.passive, owner: owner)
        XCTAssertEqual(creationCount, 1)
        XCTAssertFalse(sampler.isStopped)
        source.unregister(restarted)
    }

    func testCollectionAndDetailUseIndependentDeliveryRates() {
        let sampler = TestMotionSampler()
        var now = 0.0
        let source = CardFinishMotionSource(
            sampler: sampler,
            now: { now }
        )
        let collection = source.channel(for: .passive)
        let detail = source.channel(for: .detail)
        let collectionOwner = TestRegistrationOwner()
        let detailOwner = TestRegistrationOwner()

        let collectionToken = source.register(.passive, owner: collectionOwner)
        let detailToken = source.register(.detail, owner: detailOwner)

        XCTAssertEqual(sampler.interval, 1.0 / 60.0, accuracy: 0.0001)

        sampler.emit(roll: 0.20, pitch: 0)
        now += 1.0 / 60.0
        sampler.emit(roll: 0.30, pitch: 0)

        XCTAssertEqual(collection.deliveredSampleCount, 1)
        XCTAssertEqual(detail.deliveredSampleCount, 2)

        source.unregister(collectionToken)
        source.unregister(detailToken)
        XCTAssertTrue(sampler.isStopped)
    }

    func testImmaterialTiltNoiseIsDeduplicatedPerChannel() {
        let sampler = TestMotionSampler()
        var now = 0.0
        let source = CardFinishMotionSource(sampler: sampler, now: { now })
        let collection = source.channel(for: .passive)
        let owner = TestRegistrationOwner()
        let token = source.register(.passive, owner: owner)

        sampler.emit(roll: 0.20, pitch: 0)
        now += 1.0 / 30.0
        sampler.emit(roll: 0.201, pitch: 0)

        XCTAssertEqual(collection.deliveredSampleCount, 1)
        source.unregister(token)
    }

    func testSensorStopsWhenTheLastVisibleRegistrationLeaves() {
        let sampler = TestMotionSampler()
        let source = CardFinishMotionSource(sampler: sampler)
        let collectionOwner = TestRegistrationOwner()
        let detailOwner = TestRegistrationOwner()
        let collectionToken = source.register(.passive, owner: collectionOwner)
        let detailToken = source.register(.detail, owner: detailOwner)

        source.unregister(detailToken)
        XCTAssertFalse(sampler.isStopped)
        source.unregister(collectionToken)
        XCTAssertTrue(sampler.isStopped)
        XCTAssertEqual(source.activeRegistrationCount, 0)
    }

    func testStoppingMotionResetsTheSharedChannelToCenter() {
        let sampler = TestMotionSampler()
        var now = 0.0
        let source = CardFinishMotionSource(sampler: sampler, now: { now })
        let collection = source.channel(for: .passive)
        let owner = TestRegistrationOwner()
        let token = source.register(.passive, owner: owner)

        sampler.emit(roll: 0.20, pitch: 0)
        now += 1.0 / 30.0
        sampler.emit(roll: 0.40, pitch: 0)
        XCTAssertNotEqual(collection.tilt, .zero)

        source.unregister(token)

        XCTAssertEqual(collection.tilt, .zero)
        XCTAssertTrue(sampler.isStopped)
    }

    func testChangingFromDetailToCollectionKeepsSensorAtCollectionRate() {
        let sampler = TestMotionSampler()
        let source = CardFinishMotionSource(sampler: sampler)
        let collectionOwner = TestRegistrationOwner()
        let detailOwner = TestRegistrationOwner()
        let collectionToken = source.register(.passive, owner: collectionOwner)
        let detailToken = source.register(.detail, owner: detailOwner)

        source.unregister(detailToken)

        XCTAssertEqual(sampler.interval, 1.0 / 30.0, accuracy: 0.0001)
        source.unregister(collectionToken)
    }

    func testDetailRegistrationDoesNotDeliverToUnusedCollectionChannel() {
        let sampler = TestMotionSampler()
        var now = 0.0
        let source = CardFinishMotionSource(sampler: sampler, now: { now })
        let collection = source.channel(for: .passive)
        let detail = source.channel(for: .detail)
        let owner = TestRegistrationOwner()
        let token = source.register(.detail, owner: owner)

        sampler.emit(roll: 0.20, pitch: 0)
        now += 1.0 / 60.0
        sampler.emit(roll: 0.30, pitch: 0)

        XCTAssertEqual(collection.deliveredSampleCount, 0)
        XCTAssertEqual(detail.deliveredSampleCount, 2)
        source.unregister(token)
    }

    func testDeadRegistrationOwnerIsPrunedAndStopsMotion() {
        let sampler = TestMotionSampler()
        let source = CardFinishMotionSource(sampler: sampler)
        var owner: TestRegistrationOwner? = TestRegistrationOwner()

        _ = source.register(.passive, owner: owner!)
        XCTAssertEqual(source.activeRegistrationCount, 1)

        owner = nil
        sampler.emit(roll: 0.20, pitch: 0)

        XCTAssertEqual(source.activeRegistrationCount, 0)
        XCTAssertTrue(sampler.isStopped)
    }

    func testLifecycleReconcilesLiveStaticDisabledAndDisappearance() {
        let sampler = TestMotionSampler()
        let source = CardFinishMotionSource(sampler: sampler, reduceMotionEnabled: { false })
        let lifecycle = CardFinishLifecycle()

        lifecycle.reconcile(source: source, usage: .detail, mode: .live, isVisible: false)
        XCTAssertEqual(source.activeRegistrationCount, 0)
        lifecycle.reconcile(source: source, usage: .detail, mode: .live, isVisible: true)
        lifecycle.reconcile(source: source, usage: .detail, mode: .live, isVisible: true)
        XCTAssertEqual(source.activeRegistrationCount, 1)
        XCTAssertEqual(sampler.startCount, 1)

        lifecycle.reconcile(source: source, usage: .detail, mode: .staticSurface, isVisible: true)
        XCTAssertEqual(source.activeRegistrationCount, 0)
        XCTAssertTrue(sampler.isStopped)
        lifecycle.reconcile(source: source, usage: .detail, mode: .live, isVisible: true)
        XCTAssertEqual(source.activeRegistrationCount, 1)
        XCTAssertEqual(sampler.startCount, 2)
        lifecycle.reconcile(source: source, usage: .detail, mode: .disabled, isVisible: true)
        XCTAssertEqual(source.activeRegistrationCount, 0)
        lifecycle.reconcile(source: source, usage: .detail, mode: .live, isVisible: true)
        lifecycle.disappear()
        lifecycle.disappear()
        XCTAssertEqual(source.activeRegistrationCount, 0)
        XCTAssertTrue(sampler.isStopped)
    }

    func testEachVisibilityGateReconcilesThroughRealMotionSource() {
        let sampler = TestMotionSampler()
        let source = CardFinishMotionSource(sampler: sampler, reduceMotionEnabled: { false })
        let lifecycle = CardFinishLifecycle()
        func reconcile(_ visibility: CardFinishVisibility) {
            let plan = CardFinishRenderPlan.make(
                variant: .foil, resolution: .uniqueInCatalog, treatments: [],
                motionUsage: .detail, reduceMotion: false, reduceTransparency: false,
                policy: .live, allowsLiveMotion: visibility.allowsLiveMotion
            )
            lifecycle.reconcile(source: source, usage: .detail,
                                mode: plan.mode, isVisible: visibility.hasAppeared)
        }
        let active = CardFinishVisibility(hasAppeared: true, sceneActive: true,
            screenActive: true, presentationAllowsMotion: true, scrollViewportVisible: true)
        let inactive: [CardFinishVisibility] = [
            .init(hasAppeared: false, sceneActive: true, screenActive: true,
                  presentationAllowsMotion: true, scrollViewportVisible: true),
            .init(hasAppeared: true, sceneActive: false, screenActive: true,
                  presentationAllowsMotion: true, scrollViewportVisible: true),
            .init(hasAppeared: true, sceneActive: true, screenActive: false,
                  presentationAllowsMotion: true, scrollViewportVisible: true),
            .init(hasAppeared: true, sceneActive: true, screenActive: true,
                  presentationAllowsMotion: false, scrollViewportVisible: true),
            .init(hasAppeared: true, sceneActive: true, screenActive: true,
                  presentationAllowsMotion: true, scrollViewportVisible: false)
        ]
        for gate in inactive {
            reconcile(active)
            XCTAssertEqual(source.activeRegistrationCount, 1)
            reconcile(gate)
            XCTAssertEqual(source.activeRegistrationCount, 0)
            XCTAssertTrue(sampler.isStopped)
        }
        reconcile(.init(hasAppeared: true, sceneActive: true, screenActive: true,
                        presentationAllowsMotion: true, scrollViewportVisible: nil))
        XCTAssertEqual(source.activeRegistrationCount, 1)
        lifecycle.disappear()
    }

    func testLifecycleReplacesSourceAndUsageWithoutLeakingRegistration() {
        let first = CardFinishMotionSource(sampler: TestMotionSampler(), reduceMotionEnabled: { false })
        let secondSampler = TestMotionSampler()
        let second = CardFinishMotionSource(sampler: secondSampler, reduceMotionEnabled: { false })
        let lifecycle = CardFinishLifecycle()
        lifecycle.reconcile(source: first, usage: .detail, mode: .live, isVisible: true)
        lifecycle.reconcile(source: second, usage: .detail, mode: .live, isVisible: true)
        XCTAssertEqual(first.activeRegistrationCount, 0)
        XCTAssertEqual(second.activeRegistrationCount, 1)
        lifecycle.reconcile(source: second, usage: .passive, mode: .live, isVisible: true)
        XCTAssertEqual(second.activeRegistrationCount, 1)
        XCTAssertEqual(secondSampler.interval, 1.0 / 30.0, accuracy: 0.0001)
        lifecycle.disappear()
        XCTAssertEqual(second.activeRegistrationCount, 0)
    }

    func testOldCallbackCannotEstablishReferenceAfterStopAndRestart() {
        let sampler = TestMotionSampler()
        var now = 0.0
        let source = CardFinishMotionSource(sampler: sampler, now: { now }, reduceMotionEnabled: { false })
        let owner = TestRegistrationOwner()
        let first = source.register(.detail, owner: owner)
        let stale = sampler.retainedHandler
        source.unregister(first)
        let second = source.register(.detail, owner: owner)
        let channel = source.channel(for: .detail)
        stale?(CardFinishMotionAttitude(roll: 0.8, pitch: 0))
        XCTAssertEqual(channel.deliveredSampleCount, 0)
        sampler.emit(roll: 0.1, pitch: 0)
        XCTAssertEqual(channel.tilt, .zero)
        now += 1.0 / 60.0
        sampler.emit(roll: 0.2, pitch: 0)
        XCTAssertGreaterThan(channel.tilt.width, 0)
        source.unregister(second)
        stale?(CardFinishMotionAttitude(roll: -0.8, pitch: 0))
        XCTAssertEqual(channel.tilt, .zero)
    }

    func testOldCallbackCannotCrossCadenceRestart() {
        let sampler = TestMotionSampler()
        let source = CardFinishMotionSource(sampler: sampler, reduceMotionEnabled: { false })
        let owner = TestRegistrationOwner()
        let passive = source.register(.passive, owner: owner)
        let stale = sampler.retainedHandler
        let detail = source.register(.detail, owner: owner)
        stale?(CardFinishMotionAttitude(roll: 0.8, pitch: 0))
        XCTAssertEqual(source.channel(for: .detail).deliveredSampleCount, 0)
        XCTAssertEqual(source.channel(for: .passive).deliveredSampleCount, 0)
        sampler.emit(roll: 0.1, pitch: 0)
        XCTAssertEqual(source.channel(for: .detail).tilt, .zero)
        source.unregister(detail)
        source.unregister(passive)
    }

    func testQueuedSensorCallbackAfterReduceMotionStopsWithoutDelivery() {
        let sampler = TestMotionSampler()
        var reduceMotionEnabled = false
        let source = CardFinishMotionSource(
            sampler: sampler,
            reduceMotionEnabled: { reduceMotionEnabled }
        )
        let collection = source.channel(for: .passive)
        let owner = TestRegistrationOwner()
        let token = source.register(.passive, owner: owner)

        sampler.emit(roll: 0.20, pitch: 0)
        XCTAssertEqual(collection.deliveredSampleCount, 1)

        reduceMotionEnabled = true
        sampler.emit(roll: 0.40, pitch: 0)

        XCTAssertEqual(collection.deliveredSampleCount, 1)
        XCTAssertEqual(collection.tilt, .zero)
        XCTAssertTrue(sampler.isStopped)
        source.unregister(token)
    }
}

private final class TestRegistrationOwner {}

@MainActor
private final class TestMotionSampler: CardFinishMotionSampler {
    var isDeviceMotionAvailable = true
    var isStopped = true
    var interval: TimeInterval = 0
    private var handler: ((CardFinishMotionAttitude) -> Void)?
    var retainedHandler: ((CardFinishMotionAttitude) -> Void)? { handler }
    private(set) var startCount = 0

    func start(
        interval: TimeInterval,
        handler: @escaping (CardFinishMotionAttitude) -> Void
    ) {
        startCount += 1
        self.interval = interval
        self.handler = handler
        isStopped = false
    }

    func stop() {
        isStopped = true
        handler = nil
    }

    func emit(roll: Double, pitch: Double) {
        handler?(CardFinishMotionAttitude(roll: roll, pitch: pitch))
    }
}
