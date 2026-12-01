import CoreMotion
import Foundation
import SwiftUI
import UIKit

/// Cheap counters for the opt-in finish performance route. These are plain
/// counters rather than an observable model: publishing every sensor/body
/// event would change the workload being measured. The HUD samples them on a
/// slow timeline instead.
final class CardFinishPerformanceDiagnostics {
    static let shared = CardFinishPerformanceDiagnostics()

#if DEBUG || CARD_FINISH_PERF_HARNESS
    private(set) var scenario = "-"
    private(set) var rowCount = 0
    private(set) var sensorCallbackCount = 0
    private(set) var collectionDeliveryCount = 0
    private(set) var detailDeliveryCount = 0
    private(set) var overlayBodyEvaluationCount = 0
    private(set) var liveWrapperEvaluationCount = 0
    private(set) var surfaceBodyEvaluationCount = 0
    private(set) var legacySurfaceEvaluationCount = 0
    private(set) var shaderSurfaceEvaluationCount = 0
    private(set) var materialSurfaceEvaluationCount = 0
    private(set) var specializedSurfaceEvaluationCount = 0
    private(set) var shaderCompilationSuccessCount = 0
    private(set) var shaderCompilationFailureCount = 0
    private(set) var shaderCompilationMilliseconds: Double = 0
    private(set) var registrationCount = 0
    private(set) var unregistrationCount = 0
    private(set) var samplingStartCount = 0
    private(set) var samplingStopCount = 0

    private final class WeakRendererOwner {
        weak var value: AnyObject?

        init(_ value: AnyObject) {
            self.value = value
        }
    }

    private var rendererOwners: [ObjectIdentifier: WeakRendererOwner] = [:]

    var activeRendererCount: Int {
        pruneDeadRendererOwners()
        return rendererOwners.count
    }
#endif

    func reset(scenario: String, rowCount: Int) {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        self.scenario = scenario
        self.rowCount = rowCount
        rendererOwners.removeAll()
        sensorCallbackCount = 0
        collectionDeliveryCount = 0
        detailDeliveryCount = 0
        overlayBodyEvaluationCount = 0
        liveWrapperEvaluationCount = 0
        surfaceBodyEvaluationCount = 0
        legacySurfaceEvaluationCount = 0
        shaderSurfaceEvaluationCount = 0
        materialSurfaceEvaluationCount = 0
        specializedSurfaceEvaluationCount = 0
        // Compile totals are process-lifetime: an experimental host can
        // finish compiling before the fixture resets its scenario counters.
        registrationCount = 0
        unregistrationCount = 0
        samplingStartCount = 0
        samplingStopCount = 0
#endif
    }

    func rendererAppeared(owner: AnyObject) {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        pruneDeadRendererOwners()
        rendererOwners[ObjectIdentifier(owner)] = WeakRendererOwner(owner)
#endif
    }

    func rendererDisappeared(owner: AnyObject) {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        rendererOwners.removeValue(forKey: ObjectIdentifier(owner))
#endif
    }

#if DEBUG || CARD_FINISH_PERF_HARNESS
    private func pruneDeadRendererOwners() {
        rendererOwners = rendererOwners.filter { $0.value.value != nil }
    }
#endif

    func sensorCallback() {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        sensorCallbackCount += 1
#endif
    }

    func motionDelivered(to usage: CardFinishMotionUsage) {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        switch usage {
        case .passive:
            collectionDeliveryCount += 1
        case .detail:
            detailDeliveryCount += 1
        }
#endif
    }

    /// Policy wrapper evaluations; the pre-refactor body combined policy and
    /// surface work, so historical body totals are not directly comparable.
    func overlayBodyEvaluated() {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        overlayBodyEvaluationCount += 1
#endif
    }

    func liveWrapperEvaluated() {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        liveWrapperEvaluationCount += 1
#endif
    }

    func surfaceBodyEvaluated(backend: CardFinishRendererSelection.Backend,
                              model: CardFoilShaderModel = .slice2) {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        surfaceBodyEvaluationCount += 1
        switch backend {
        case .legacy: legacySurfaceEvaluationCount += 1
        case .shader:
            shaderSurfaceEvaluationCount += 1
            if model == .material { materialSurfaceEvaluationCount += 1 }
            if model == .specialized { specializedSurfaceEvaluationCount += 1 }
        }
#endif
    }

    func shaderCompilationFinished(success: Bool, milliseconds: Double) {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        if success {
            shaderCompilationSuccessCount += 1
        } else {
            shaderCompilationFailureCount += 1
        }
        shaderCompilationMilliseconds += milliseconds
#endif
    }

    func registered() {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        registrationCount += 1
#endif
    }

    func unregistered() {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        unregistrationCount += 1
#endif
    }

    func samplingStarted() {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        samplingStartCount += 1
#endif
    }

    func samplingStopped() {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        samplingStopCount += 1
#endif
    }
}

/// The only runtime modes the foil renderer needs to distinguish. Keeping the
/// decision separate from the view makes accessibility and evidence policy
/// testable without constructing SwiftUI views.
enum CardFinishPerformancePolicy: Equatable, Sendable {
    case live
    case staticCollection
    case staticAll
    case disabled
}

/// Presentation-only material identity. These are conservative approximations,
/// not persisted printing/finish identifiers or evidence of a specific pattern.
enum CardFinishMaterial: Equatable, Sendable {
    case standardFoil
    case genericHolo
    case reverseHolo
    case neon
}

enum CardFinishCoverage: Equatable, Sendable {
    case none
    case fullSurfaceApproximation
    case borderOnlyApproximation
}

/// Automatic is deliberately legacy until device/visual benchmarks authorize
/// a default change. Explicit shader requests require a supported device and
/// never grant finish eligibility.
enum CardFinishRendererSelection: String, Equatable, Sendable {
    case automatic
    case legacy
    case shader
    case materialDetail
    case materialStaticGrid
    case materialLiveGrid
    case specializedDetail

    enum Backend: Equatable, Sendable {
        case legacy
        case shader
    }

    func backend(for plan: CardFinishRenderPlan, shaderAvailable: Bool = false,
                 allowsMaterialDetail: Bool = false,
                 allowsMaterialGrid: Bool = false) -> Backend? {
        guard plan.mode != .disabled, plan.material != nil, plan.coverage != .none else { return nil }
        switch self {
        case .automatic, .legacy:
            return .legacy
        case .shader:
            return shaderAvailable ? .shader : .legacy
        case .materialDetail:
            return shaderAvailable && allowsMaterialDetail ? .shader : .legacy
        case .specializedDetail:
            return shaderAvailable && allowsMaterialDetail && plan.specializedPattern != nil ? .shader : .legacy
        case .materialStaticGrid, .materialLiveGrid:
            return shaderAvailable && (allowsMaterialDetail || allowsMaterialGrid) ? .shader : .legacy
        }
    }

    var experimentalModel: CardFoilShaderModel? {
        switch self {
        case .automatic, .legacy: nil
        case .shader: .slice2
        case .materialDetail, .materialStaticGrid, .materialLiveGrid: .material
        case .specializedDetail: .specialized
        }
    }

    var enablesCatalogPreview: Bool {
        self == .materialStaticGrid || self == .materialLiveGrid
    }

    func forcesStaticGrid(allowsMaterialGrid: Bool) -> Bool {
        self == .materialStaticGrid && allowsMaterialGrid
    }

    func shaderModel(allowsMaterialDetail: Bool, allowsMaterialGrid: Bool = false) -> CardFoilShaderModel {
        switch self {
        case .materialDetail:
            return allowsMaterialDetail ? .material : .slice2
        case .specializedDetail:
            return allowsMaterialDetail ? .specialized : .slice2
        case .materialStaticGrid, .materialLiveGrid:
            return allowsMaterialDetail || allowsMaterialGrid ? .material : .slice2
        default:
            return .slice2
        }
    }
}

/// Rendering-only motifs. No persisted identity, pattern detection, or masks.
enum CardFoilSpecializedPattern: Int, CaseIterable, Identifiable, Sendable {
    case etched = 1, textured, surge, galaxy, cosmos
    var id: Self { self }
    var label: String {
        switch self {
        case .etched: "Etched"
        case .textured: "Textured"
        case .surge: "Surge"
        case .galaxy: "Galaxy"
        case .cosmos: "Cosmos (lab only)"
        }
    }

    /// Exact Magic finish/treatment evidence only. Unknown or conflicting
    /// surface treatments stay on the prior renderer; never infer from rarity.
    static func select(variant: PhysicalVariant?, treatments: [MagicTreatment]) -> Self? {
        guard let variant else { return nil }
        let applicable = Set(treatments.filter {
            $0.requiredFinishes.contains(where: { $0.id == variant.id })
        })
        // Unknown treatment metadata cannot authorize a named approximation.
        guard !treatments.contains(where: { if case .unclassified = $0 { return true }; return false }) else { return nil }
        if variant.id == PhysicalVariant.etched.id {
            return applicable.isEmpty ? .etched : nil
        }
        guard variant.id == PhysicalVariant.foil.id, applicable.count == 1,
              let treatment = applicable.first else { return nil }
        switch treatment {
        case .textured: return .textured
        case .surgeFoil: return .surge
        case .galaxyFoil: return .galaxy
        default: return nil
        }
    }
}

struct CardFinishRenderPlan: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case disabled
        case staticSurface
        case live
    }

    let family: SheenFamily?
    let isReverse: Bool
    let mode: Mode
    let material: CardFinishMaterial?
    var specializedPattern: CardFoilSpecializedPattern? = nil

    var coverage: CardFinishCoverage {
        guard mode != .disabled else { return .none }
        return isReverse ? .borderOnlyApproximation : .fullSurfaceApproximation
    }

    static func make(
        variant: PhysicalVariant?,
        resolution: VariantResolution?,
        treatments: [MagicTreatment],
        motionUsage: CardFinishMotionUsage,
        reduceMotion: Bool,
        reduceTransparency: Bool,
        policy: CardFinishPerformancePolicy,
        allowsLiveMotion: Bool = true,
        allowsSpecializedEvidence: Bool = false
    ) -> CardFinishRenderPlan {
        guard let variant,
              let resolution,
              resolution != .catalogSilent,
              resolution != .imported,
              !reduceTransparency,
              policy != .disabled else {
            return CardFinishRenderPlan(family: nil, isReverse: false, mode: .disabled, material: nil)
        }

        let pattern = allowsSpecializedEvidence
            ? CardFoilSpecializedPattern.select(variant: variant, treatments: treatments) : nil
        guard isSupportedSurface(variant) || pattern == .etched else {
            return CardFinishRenderPlan(family: nil, isReverse: false, mode: .disabled, material: nil)
        }
        let isStatic = !allowsLiveMotion || reduceMotion
            || policy == .staticAll
            || (policy == .staticCollection && motionUsage == .passive)
        let mode: Mode = isStatic
            ? .staticSurface
            : .live

        var plan = eligible(variant: variant, treatments: treatments, mode: mode)
        plan.specializedPattern = pattern
        return plan
    }

    /// Catalog membership describes an available printing, not the finish of
    /// a scanned or owned copy. Never manufacture a VariantResolution here.
    /// Keep the first preview deliberately conservative: exact, verified
    /// catalog membership, no inferred options and no motion registration.
    static func makeCatalogPreview(
        variant: PhysicalVariant?, evidence: VariantEvidence,
        treatments: [MagicTreatment], reduceTransparency: Bool,
        policy: CardFinishPerformancePolicy
    ) -> CardFinishRenderPlan {
        guard let variant, evidence.physicalCoverageVerified,
              evidence.catalogVariants.contains(where: { $0.id == variant.id }),
              VariantResolver.options(for: evidence).contains(where: { $0.id == variant.id }),
              isSupportedSurface(variant), !reduceTransparency, policy != .disabled else {
            return CardFinishRenderPlan(family: nil, isReverse: false, mode: .disabled, material: nil)
        }
        return eligible(variant: variant, treatments: treatments, mode: .staticSurface)
    }

    private static func eligible(variant: PhysicalVariant, treatments: [MagicTreatment],
                                 mode: Mode) -> CardFinishRenderPlan {
        let family = treatments.first?.sheenFamily ?? .dispersed
        // Preserve the existing first-treatment family behavior for visual
        // parity. More specific, order-independent treatment mapping is a
        // separate evidence/calibration change, not part of this refactor.
        let isReverse = variant.id == PhysicalVariant.reverse.id
        let material: CardFinishMaterial
        if family == .neon {
            material = .neon
        } else if isReverse {
            material = .reverseHolo
        } else if variant.id == PhysicalVariant.holo.id {
            material = .genericHolo
        } else {
            material = .standardFoil
        }
        return CardFinishRenderPlan(
            family: family,
            isReverse: isReverse,
            mode: mode,
            material: material
        )
    }

    private static func isSupportedSurface(_ variant: PhysicalVariant) -> Bool {
        let id = variant.id
        return id == PhysicalVariant.foil.id
            || id == PhysicalVariant.holo.id
            || id == PhysicalVariant.reverse.id
    }
}

struct CardFinishMotionAttitude: Sendable {
    let roll: Double
    let pitch: Double
}

@preconcurrency @MainActor
protocol CardFinishMotionSampler: AnyObject {
    var isDeviceMotionAvailable: Bool { get }
    func start(
        interval: TimeInterval,
        handler: @escaping (CardFinishMotionAttitude) -> Void
    )
    func stop()
}

@preconcurrency @MainActor
private final class CardFinishCoreMotionSampler: CardFinishMotionSampler {
    private let motionManager = CMMotionManager()

    var isDeviceMotionAvailable: Bool { motionManager.isDeviceMotionAvailable }

    func start(
        interval: TimeInterval,
        handler: @escaping (CardFinishMotionAttitude) -> Void
    ) {
        motionManager.deviceMotionUpdateInterval = interval
        motionManager.startDeviceMotionUpdates(to: .main) { motion, _ in
            guard let attitude = motion?.attitude else { return }
            handler(
                CardFinishMotionAttitude(
                    roll: attitude.roll,
                    pitch: attitude.pitch
                )
            )
        }
    }

    func stop() {
        motionManager.stopDeviceMotionUpdates()
    }
}

/// A separately observable delivery channel for one motion consumer class.
/// Collection tiles share the passive channel; the detail hero gets its own
/// cadence and can therefore move to 60 Hz without forcing every tile to
/// invalidate at that rate.
@preconcurrency @MainActor
final class CardFinishMotionChannel: ObservableObject {
    let usage: CardFinishMotionUsage
    let rateHz: Int
    @Published private(set) var tilt: CGSize = .zero
    private(set) var deliveredSampleCount = 0
    private var lastDeliveryTime: TimeInterval?
    private var lastDeliveredTilt: CGSize?

    fileprivate init(usage: CardFinishMotionUsage) {
        self.usage = usage
        self.rateHz = usage.rateHz
    }

    fileprivate func reset() {
        lastDeliveryTime = nil
        lastDeliveredTilt = nil
        if tilt != .zero {
            tilt = .zero
        }
    }

    fileprivate func deliver(
        _ nextTilt: CGSize,
        at time: TimeInterval,
        minimumDelta: CGFloat
    ) -> Bool {
        let minimumInterval = 1.0 / Double(rateHz)
        if let lastDeliveryTime,
           time - lastDeliveryTime < minimumInterval - 0.000_001 {
            return false
        }
        if let lastDeliveredTilt,
           max(abs(nextTilt.width - lastDeliveredTilt.width), abs(nextTilt.height - lastDeliveredTilt.height)) < minimumDelta {
            return false
        }

        self.lastDeliveryTime = time
        self.lastDeliveredTilt = nextTilt
        self.tilt = nextTilt
        deliveredSampleCount += 1
        CardFinishPerformanceDiagnostics.shared.motionDelivered(to: usage)
        return true
    }
}

/// One device-motion source shared by the collection grid and card detail.
///
/// Registration is reference-counted rather than screen-scoped. This avoids a
/// manager per tile and, importantly, stops Core Motion when the last eligible
/// overlay leaves the hierarchy.
@preconcurrency @MainActor
final class CardFinishMotionSource: ObservableObject {
    private final class Registration {
        let usage: CardFinishMotionUsage
        weak var owner: AnyObject?

        init(usage: CardFinishMotionUsage, owner: AnyObject) {
            self.usage = usage
            self.owner = owner
        }
    }

    private var sampler: CardFinishMotionSampler?
    private let makeSampler: () -> CardFinishMotionSampler
    private let now: () -> TimeInterval
    private let reduceMotionEnabled: @MainActor () -> Bool
    private let collectionChannel = CardFinishMotionChannel(usage: .passive)
    private let detailChannel = CardFinishMotionChannel(usage: .detail)
    private var registrations: [UUID: Registration] = [:]
    private var passiveRegistrationCount = 0
    private var detailRegistrationCount = 0
    private var currentFrequency: Double?
    private var samplingGeneration: UInt64 = 0
    private var reference: (roll: Double, pitch: Double)?
    private var currentTilt: CGSize = .zero
    private var reduceMotionObserver: NSObjectProtocol?

    /// Full travel at roughly 25°, which is a wrist movement rather than a
    /// shoulder one.
    private static let fullTravel = 0.44
    private static let minimumDeliveredTiltDelta: CGFloat = 0.005

    init(
        sampler: CardFinishMotionSampler? = nil,
        makeSampler: (() -> CardFinishMotionSampler)? = nil,
        now: @escaping () -> TimeInterval = { CACurrentMediaTime() },
        reduceMotionEnabled: @escaping @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled }
    ) {
        self.sampler = sampler
        self.makeSampler = makeSampler ?? { CardFinishCoreMotionSampler() }
        self.now = now
        self.reduceMotionEnabled = reduceMotionEnabled
        reduceMotionObserver = NotificationCenter.default.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateMotion()
            }
        }
    }

    deinit {
        if let reduceMotionObserver {
            NotificationCenter.default.removeObserver(reduceMotionObserver)
        }
    }

    var activeRegistrationCount: Int {
        if pruneDeadRegistrations() {
            updateMotion()
        }
        return registrations.count
    }

    func channel(for usage: CardFinishMotionUsage) -> CardFinishMotionChannel {
        usage == .detail ? detailChannel : collectionChannel
    }

    @discardableResult
    func register(_ usage: CardFinishMotionUsage, owner: AnyObject) -> UUID {
        _ = pruneDeadRegistrations()
        let token = UUID()
        registrations[token] = Registration(usage: usage, owner: owner)
        incrementRegistrationCount(for: usage)
        CardFinishPerformanceDiagnostics.shared.registered()
        PerformanceSignpost.emitEvent(
            "cardFinishMotion",
            "event=register usage=\(usage == .detail ? "detail" : "collection") active=\(registrations.count)"
        )
        updateMotion()
        return token
    }

    func unregister(_ token: UUID) {
        guard let registration = registrations.removeValue(forKey: token) else { return }
        decrementRegistrationCount(for: registration.usage)
        CardFinishPerformanceDiagnostics.shared.unregistered()
        if registrationCount(for: registration.usage) == 0 {
            channel(for: registration.usage).reset()
        }
        PerformanceSignpost.emitEvent(
            "cardFinishMotion",
            "event=unregister active=\(registrations.count)"
        )
        updateMotion()
    }

    private func incrementRegistrationCount(for usage: CardFinishMotionUsage) {
        switch usage {
        case .passive:
            passiveRegistrationCount += 1
        case .detail:
            detailRegistrationCount += 1
        }
    }

    private func decrementRegistrationCount(for usage: CardFinishMotionUsage) {
        switch usage {
        case .passive:
            passiveRegistrationCount = max(0, passiveRegistrationCount - 1)
        case .detail:
            detailRegistrationCount = max(0, detailRegistrationCount - 1)
        }
    }

    private func registrationCount(for usage: CardFinishMotionUsage) -> Int {
        switch usage {
        case .passive: passiveRegistrationCount
        case .detail: detailRegistrationCount
        }
    }

    /// The view owns the registration lifetime. The source keeps only a weak
    /// owner so a lazy-grid view that leaves the hierarchy cannot keep motion
    /// active forever if SwiftUI skips a disappearance callback.
    @discardableResult
    private func pruneDeadRegistrations() -> Bool {
        let deadTokens = registrations.compactMap { token, registration in
            registration.owner == nil ? token : nil
        }
        guard !deadTokens.isEmpty else { return false }

        for token in deadTokens {
            guard let registration = registrations.removeValue(forKey: token) else { continue }
            decrementRegistrationCount(for: registration.usage)
            CardFinishPerformanceDiagnostics.shared.unregistered()
        }
        if passiveRegistrationCount == 0 {
            collectionChannel.reset()
        }
        if detailRegistrationCount == 0 {
            detailChannel.reset()
        }
        return true
    }

    private var hasDetailRegistration: Bool {
        detailRegistrationCount > 0
    }

    private func updateMotion() {
        _ = pruneDeadRegistrations()
        guard !reduceMotionEnabled(),
              !registrations.isEmpty else {
            stopDeviceMotion()
            return
        }

        // Creating CMMotionManager can read system motion preferences. Keep
        // app/environment initialization and Reduce Motion paths sensor-free.
        let sampler: CardFinishMotionSampler
        if let existing = self.sampler {
            sampler = existing
        } else {
            sampler = makeSampler()
            self.sampler = sampler
        }
        guard sampler.isDeviceMotionAvailable else {
            stopDeviceMotion()
            return
        }

        let frequency = hasDetailRegistration
            ? Double(CardFinishMotionUsage.detail.rateHz)
            : Double(CardFinishMotionUsage.passive.rateHz)
        guard currentFrequency != frequency else { return }

        // Invalidate queued callbacks before stopping/restarting the sampler.
        samplingGeneration &+= 1
        let generation = samplingGeneration
        if currentFrequency != nil {
            CardFinishPerformanceDiagnostics.shared.samplingStopped()
        }
        sampler.stop()
        reference = nil
        currentTilt = .zero
        collectionChannel.reset()
        detailChannel.reset()
        currentFrequency = frequency
        PerformanceSignpost.emitEvent(
            "cardFinishMotion",
            "event=start rateHz=\(Int(frequency)) active=\(registrations.count)"
        )
        CardFinishPerformanceDiagnostics.shared.samplingStarted()
        sampler.start(interval: 1.0 / frequency) { [weak self] attitude in
            self?.receive(attitude, generation: generation)
        }
    }

    private func receive(_ attitude: CardFinishMotionAttitude, generation: UInt64) {
        guard generation == samplingGeneration, currentFrequency != nil,
              !registrations.isEmpty else { return }
        // Core Motion delivers on the main queue, so a callback can already be
        // queued when the accessibility setting changes. Re-check here rather
        // than relying only on updateMotion() to keep Reduce Motion a strict
        // no-live-delivery boundary.
        guard !reduceMotionEnabled() else {
            stopDeviceMotion()
            return
        }
        if pruneDeadRegistrations() {
            updateMotion()
            // Pruning may have restarted sampling at a different cadence.
            guard generation == samplingGeneration, currentFrequency != nil,
                  !registrations.isEmpty else { return }
        }
        CardFinishPerformanceDiagnostics.shared.sensorCallback()
        if reference == nil {
            reference = (attitude.roll, attitude.pitch)
        }
        guard let reference else { return }

        let target = CGSize(
            width: Self.normalised(attitude.roll - reference.roll),
            height: Self.normalised(attitude.pitch - reference.pitch)
        )
        // Tracks the hand rather than trailing it. A heavy damping
        // coefficient makes the sheen look stationary during the quick
        // tilt people actually use to look for foil.
        currentTilt = CGSize(
            width: currentTilt.width * 0.55 + target.width * 0.45,
            height: currentTilt.height * 0.55 + target.height * 0.45
        )
        let timestamp = now()
        if passiveRegistrationCount > 0 {
            _ = collectionChannel.deliver(
                currentTilt,
                at: timestamp,
                minimumDelta: Self.minimumDeliveredTiltDelta
            )
        }
        if detailRegistrationCount > 0 {
            _ = detailChannel.deliver(
                currentTilt,
                at: timestamp,
                minimumDelta: Self.minimumDeliveredTiltDelta
            )
        }
    }

    private func stopDeviceMotion() {
        guard currentFrequency != nil else { return }
        samplingGeneration &+= 1
        currentFrequency = nil
        sampler?.stop()
        CardFinishPerformanceDiagnostics.shared.samplingStopped()
        reference = nil
        currentTilt = .zero
        collectionChannel.reset()
        detailChannel.reset()
        PerformanceSignpost.emitEvent("cardFinishMotion", "event=stop")
    }

    private static func normalised(_ radians: Double) -> Double {
        max(-1, min(1, radians / fullTravel))
    }
}

private struct CardFinishMotionSourceKey: EnvironmentKey {
    static let defaultValue = CardFinishMotionSource()
}

extension EnvironmentValues {
    /// A reference-valued environment entry deliberately does not observe the
    /// source at the collection-screen level. Only the small sheen overlays
    /// subscribe to its published tilt values.
    var cardFinishMotionSource: CardFinishMotionSource {
        get { self[CardFinishMotionSourceKey.self] }
        set { self[CardFinishMotionSourceKey.self] = newValue }
    }

    var cardFinishPerformancePolicy: CardFinishPerformancePolicy {
        get { self[CardFinishPerformancePolicyKey.self] }
        set { self[CardFinishPerformancePolicyKey.self] = newValue }
    }

    var cardFinishRendererSelection: CardFinishRendererSelection {
        get { self[CardFinishRendererSelectionKey.self] }
        set { self[CardFinishRendererSelectionKey.self] = newValue }
    }

    var cardFinishScreenActive: Bool {
        get { self[CardFinishScreenActiveKey.self] }
        set { self[CardFinishScreenActiveKey.self] = newValue }
    }
}

private struct CardFinishScreenActiveKey: EnvironmentKey {
    static let defaultValue = true
}

private struct CardFinishRendererSelectionKey: EnvironmentKey {
    static let defaultValue = CardFinishRendererSelection.automatic
}

private struct CardFinishPerformancePolicyKey: EnvironmentKey {
    static let defaultValue: CardFinishPerformancePolicy = .live
}

enum CardFinishMotionUsage: Equatable {
    case passive
    case detail

    var rateHz: Int {
        switch self {
        case .passive: 30
        case .detail: 60
        }
    }
}

/// A scroll viewport, presentation, tab and scene are independent gates.
/// nil viewport means that the caller does not require scroll tracking.
struct CardFinishVisibility: Equatable, Sendable {
    let hasAppeared: Bool
    let sceneActive: Bool
    let screenActive: Bool
    let presentationAllowsMotion: Bool
    let scrollViewportVisible: Bool?

    var allowsLiveMotion: Bool {
        hasAppeared && sceneActive && screenActive && presentationAllowsMotion
            && scrollViewportVisible != false
    }
}

/// A decoded custom photograph does not establish the bounds of its printed
/// card. Do not simulate reflection across a holder or surrounding background.
/// The dedicated synthetic perf fixture is known, not an arbitrary user photo.
enum CardFinishArtworkSurface {
    static func allowsLocalPhoto(filename: String?) -> Bool {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        return filename == PortfolioDebugFixtures.cardFinishPerformanceArtworkFilename
#else
        return false
#endif
    }
}

/// Stable, unobserved owner. Reconciliation is idempotent and independently
/// testable; the motion source retains only a weak registration owner.
@MainActor
final class CardFinishLifecycle {
    private var registration: UUID?
    private var registeredSource: CardFinishMotionSource?
    private var registeredUsage: CardFinishMotionUsage?
    private var isCounted = false

    func reconcile(source: CardFinishMotionSource, usage: CardFinishMotionUsage,
                   mode: CardFinishRenderPlan.Mode, isVisible: Bool) {
        let wantsMotion = isVisible && mode == .live
        if !wantsMotion || registeredSource !== source || registeredUsage != usage {
            releaseMotion()
        }
        if wantsMotion && registration == nil {
            registeredSource = source
            registeredUsage = usage
            registration = source.register(usage, owner: self)
        }

        let shouldCount = isVisible && mode != .disabled
        guard shouldCount != isCounted else { return }
        isCounted = shouldCount
        if shouldCount {
            CardFinishPerformanceDiagnostics.shared.rendererAppeared(owner: self)
        } else {
            CardFinishPerformanceDiagnostics.shared.rendererDisappeared(owner: self)
        }
    }

    func disappear() {
        releaseMotion()
        if isCounted {
            CardFinishPerformanceDiagnostics.shared.rendererDisappeared(owner: self)
            isCounted = false
        }
    }

    private func releaseMotion() {
        if let registration {
            registeredSource?.unregister(registration)
        }
        registration = nil
        registeredSource = nil
        registeredUsage = nil
    }
}

/// Owns evidence/accessibility policy and registration, without subscribing
/// to high-frequency motion updates. Only the live renderer observes tilt.
struct CardFinishOverlay: View {
    let variant: PhysicalVariant?
    let resolution: VariantResolution?
    let treatments: [MagicTreatment]
    let cornerRadius: CGFloat
    let motionUsage: CardFinishMotionUsage
    let allowsLiveMotion: Bool
    let tracksScrollVisibility: Bool
    // Only explicitly scoped detail/grid artwork grants these experiments.
    let allowsMaterialDetail: Bool
    let allowsMaterialGrid: Bool
    private let catalogPreviewEvidence: VariantEvidence?
    private let allowsSpecializedEvidence: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.cardFinishPerformancePolicy) private var performancePolicy
    @Environment(\.cardFinishRendererSelection) private var rendererSelection
    @Environment(\.cardFoilShaderReady) private var shaderReady
    @Environment(\.cardFinishScreenActive) private var screenActive
    @Environment(\.scenePhase) private var scenePhase
    private let motionSource: CardFinishMotionSource
    @State private var lifecycle = CardFinishLifecycle()
    @State private var hasAppeared = false
    @State private var isInScrollViewport = false

    init(
        variant: PhysicalVariant?,
        resolution: VariantResolution?,
        treatments: [MagicTreatment],
        cornerRadius: CGFloat,
        motionSource: CardFinishMotionSource,
        motionUsage: CardFinishMotionUsage = .passive,
        allowsLiveMotion: Bool = true,
        tracksScrollVisibility: Bool = false,
        allowsMaterialDetail: Bool = false,
        allowsMaterialGrid: Bool = false,
        catalogPreviewEvidence: VariantEvidence? = nil,
        allowsSpecializedEvidence: Bool = false
    ) {
        self.variant = variant
        self.resolution = resolution
        self.treatments = treatments
        self.cornerRadius = cornerRadius
        self.motionUsage = motionUsage
        self.motionSource = motionSource
        self.allowsLiveMotion = allowsLiveMotion
        self.tracksScrollVisibility = tracksScrollVisibility
        self.allowsMaterialDetail = allowsMaterialDetail
        self.allowsMaterialGrid = allowsMaterialGrid
        self.catalogPreviewEvidence = catalogPreviewEvidence
        self.allowsSpecializedEvidence = allowsSpecializedEvidence
    }

    private var visibility: CardFinishVisibility {
        CardFinishVisibility(
            hasAppeared: hasAppeared,
            sceneActive: scenePhase == .active,
            screenActive: screenActive,
            presentationAllowsMotion: allowsLiveMotion,
            scrollViewportVisible: tracksScrollVisibility ? isInScrollViewport : nil
        )
    }

    private var renderPlan: CardFinishRenderPlan {
        if let evidence = catalogPreviewEvidence {
            // The catalog experiment is additive only after compilation.
            // No legacy sheen on catalog art if compilation fails.
            return CardFinishRenderPlan.makeCatalogPreview(
                variant: variant, evidence: evidence, treatments: treatments,
                reduceTransparency: reduceTransparency,
                policy: rendererSelection.enablesCatalogPreview && shaderReady ? performancePolicy : .disabled
            )
        }
        return CardFinishRenderPlan.make(
            variant: variant,
            resolution: resolution,
            treatments: treatments,
            motionUsage: motionUsage,
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            policy: performancePolicy,
            allowsLiveMotion: visibility.allowsLiveMotion
                && !rendererSelection.forcesStaticGrid(allowsMaterialGrid: allowsMaterialGrid),
            allowsSpecializedEvidence: allowsSpecializedEvidence && allowsMaterialDetail
                && rendererSelection == .specializedDetail && shaderReady
        )
    }

    private struct RegistrationInput: Equatable {
        let sourceID: ObjectIdentifier
        let usage: CardFinishMotionUsage
        let mode: CardFinishRenderPlan.Mode
        let visible: Bool
    }

    private var registrationInput: RegistrationInput {
        RegistrationInput(sourceID: ObjectIdentifier(motionSource), usage: motionUsage,
                          mode: renderPlan.mode, visible: hasAppeared)
    }

    var body: some View {
        let _ = CardFinishPerformanceDiagnostics.shared.overlayBodyEvaluated()
        let plan = renderPlan
        // Unlike Group, this container keeps its identity across branch changes.
        // The clear child also preserves the artwork's overlay bounds when disabled.
        ZStack {
            Color.clear
            if let backend = rendererSelection.backend(
                for: plan,
                shaderAvailable: shaderReady,
                allowsMaterialDetail: allowsMaterialDetail,
                allowsMaterialGrid: allowsMaterialGrid
            ) {
                let model = rendererSelection.shaderModel(
                    allowsMaterialDetail: allowsMaterialDetail, allowsMaterialGrid: allowsMaterialGrid
                )
                if plan.mode == .live {
                    CardFinishLiveRenderer(
                        renderPlan: plan,
                        cornerRadius: cornerRadius,
                        backend: backend,
                        shaderModel: model,
                        motionChannel: motionSource.channel(for: motionUsage)
                    )
                } else {
                    CardFinishSurfaceRenderer(
                        renderPlan: plan,
                        cornerRadius: cornerRadius,
                        tilt: .zero,
                        backend: backend,
                        shaderModel: model
                    )
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onScrollVisibilityChange(threshold: 0.1) { visible in
            if tracksScrollVisibility {
                isInScrollViewport = visible
            }
        }
        .onAppear { hasAppeared = true }
        .onDisappear {
            hasAppeared = false
            isInScrollViewport = false
            lifecycle.disappear()
        }
        .onChange(of: registrationInput, initial: true) { _, _ in
            // Read current state, rather than registering from a captured
            // value after a disappearance callback has already released it.
            lifecycle.reconcile(source: motionSource, usage: motionUsage,
                                mode: renderPlan.mode, isVisible: hasAppeared)
        }
    }
}

/// The only view observing the motion channel. Static/disabled overlays do
/// not subscribe, even when another card is actively receiving tilt.
private struct CardFinishLiveRenderer: View {
    let renderPlan: CardFinishRenderPlan
    let cornerRadius: CGFloat
    let backend: CardFinishRendererSelection.Backend
    let shaderModel: CardFoilShaderModel
    @ObservedObject var motionChannel: CardFinishMotionChannel

    var body: some View {
        let _ = CardFinishPerformanceDiagnostics.shared.liveWrapperEvaluated()
        CardFinishSurfaceRenderer(
            renderPlan: renderPlan,
            cornerRadius: cornerRadius,
            tilt: motionChannel.tilt,
            backend: backend,
            shaderModel: shaderModel
        )
    }
}

/// Original gradient rendering, deliberately unchanged in visual math.
/// Accepts plain values so the same renderer can be compared against Metal.
struct CardFinishLegacyRenderer: View {
    let renderPlan: CardFinishRenderPlan
    let cornerRadius: CGFloat
    let tilt: CGSize

    /// How far the sweep travels at full tilt, as a fraction of the gradient's
    /// own length. Chosen to preserve the travel distance used by the detail
    /// hero while remaining visible at collection-tile scale.
    private static let driveSpan = 0.275

    private struct SheenBand {
        /// Where the band rests when the card is held still.
        var phase: Double
        /// Chromatic offset from the band's centre, which opens as the card is
        /// tilted.
        var fringe: Double = 0
        /// How the band answers tilt. Negative counter-moves against the main
        /// band so the highlight reads as a surface instead of a rigid wash.
        var travelScale: Double = 1
        var width: Double
        var tint: Color
        var intensity: Double
        /// Carries the additive specular core. Exactly one band should.
        var isPrimary: Bool = false
    }

    private var counterBand: SheenBand {
        SheenBand(
            phase: -0.20,
            travelScale: -0.55,
            width: 0.09,
            tint: renderPlan.family == .neon ? .purple : .white,
            intensity: 0.42
        )
    }

    /// One dispersed band, and for now the finish every foil surface uses.
    /// The close colour components fringe one highlight rather than producing
    /// artificial stripes.
    private var dispersedFoil: [SheenBand] {
        [
            SheenBand(
                phase: 0,
                fringe: -0.035,
                width: 0.095,
                tint: .pink,
                intensity: 0.7
            ),
            SheenBand(
                phase: 0,
                width: 0.105,
                tint: .cyan,
                intensity: 1,
                isPrimary: true
            ),
            SheenBand(
                phase: 0,
                fringe: 0.035,
                width: 0.095,
                tint: .blue,
                intensity: 0.7
            ),
            counterBand
        ]
    }

    private var bands: [SheenBand] {
        switch renderPlan.family {
        case .neon:
            return [
                SheenBand(phase: 0, fringe: -0.04, width: 0.10, tint: .orange, intensity: 0.85),
                SheenBand(phase: 0, width: 0.10, tint: .green, intensity: 1, isPrimary: true),
                SheenBand(phase: 0, fringe: 0.04, width: 0.10, tint: .purple, intensity: 0.85),
                counterBand
            ]
        case .dispersed, .none:
            return dispersedFoil
        }
    }

    var body: some View {
        let _ = CardFinishPerformanceDiagnostics.shared.surfaceBodyEvaluated(backend: .legacy)
        GeometryReader { proxy in
            ZStack {
                ForEach(bands.indices, id: \.self) { index in
                    sheen(bands[index], in: proxy.size, specular: false)
                }
                // A single narrow additive core, on the band that rests
                // at centre. Everything else is soft-light.
                if let primary = bands.first(where: \.isPrimary) {
                    sheen(primary, in: proxy.size, specular: true)
                }
            }
            .mask {
                if renderPlan.coverage == .borderOnlyApproximation {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.white, lineWidth: proxy.size.width * 0.10)
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                }
            }
        }
        .allowsHitTesting(false)

    }

    private func sheen(_ band: SheenBand, in size: CGSize, specular: Bool) -> some View {
        let diagonal = sqrt(size.width * size.width + size.height * size.height)
        // Roll dominates: turning the phone in the hand is how anyone looks
        // for foil. Pitch contributes so the band still answers a nod.
        let drive = max(
            -1,
            min(1, tilt.width * 0.85 + tilt.height * 0.45)
        )
        let spread = 0.32 + 0.68 * abs(drive)
        let travel = (
            drive * band.travelScale * Self.driveSpan
                + band.phase
                + band.fringe * spread
        ) * diagonal * 2

        return LinearGradient(
            stops: stops(for: band, specular: specular),
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(width: diagonal * 2, height: diagonal * 2)
        .offset(y: travel)
        .rotationEffect(.degrees(-24))
        .position(x: size.width / 2, y: size.height / 2)
        .blendMode(specular ? .plusLighter : .softLight)
    }

    private func stops(for band: SheenBand, specular: Bool) -> [Gradient.Stop] {
        let half = (specular ? band.width * 0.34 : band.width) / 2
        let core = specular ? 0.13 * band.intensity : 0.5 * band.intensity
        let shoulder = specular ? 0 : 0.13 * band.intensity
        let outer = min(0.5, half * 2.2)
        return [
            .init(color: .clear, location: 0),
            .init(color: .clear, location: 0.5 - outer),
            .init(color: band.tint.opacity(shoulder), location: 0.5 - half),
            .init(color: .white.opacity(core), location: 0.5),
            .init(color: band.tint.opacity(shoulder), location: 0.5 + half),
            .init(color: .clear, location: 0.5 + outer),
            .init(color: .clear, location: 1)
        ]
    }

}

#if DEBUG || CARD_FINISH_PERF_HARNESS
struct CardFinishPerformanceHUD: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { _ in
            let diagnostics = CardFinishPerformanceDiagnostics.shared
            VStack(alignment: .leading, spacing: 3) {
                Text("Finish perf · \(diagnostics.scenario) · \(diagnostics.rowCount) rows")
                    .font(.caption.weight(.semibold))
                Text("renderers \(diagnostics.activeRendererCount) · policy \(diagnostics.overlayBodyEvaluationCount) · live \(diagnostics.liveWrapperEvaluationCount) · surface \(diagnostics.surfaceBodyEvaluationCount)")
                Text("legacy \(diagnostics.legacySurfaceEvaluationCount) · slice 2 \(diagnostics.shaderSurfaceEvaluationCount - diagnostics.materialSurfaceEvaluationCount - diagnostics.specializedSurfaceEvaluationCount) · material \(diagnostics.materialSurfaceEvaluationCount) · special \(diagnostics.specializedSurfaceEvaluationCount)")
                Text("compile ok \(diagnostics.shaderCompilationSuccessCount) / fail \(diagnostics.shaderCompilationFailureCount) · \(diagnostics.shaderCompilationMilliseconds, specifier: "%.1f") ms")
                Text("reg \(diagnostics.registrationCount) / unreg \(diagnostics.unregistrationCount) · start \(diagnostics.samplingStartCount) / stop \(diagnostics.samplingStopCount)")
                Text("sensor \(diagnostics.sensorCallbackCount) · collection \(diagnostics.collectionDeliveryCount) · detail \(diagnostics.detailDeliveryCount)")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.white)
            .padding(8)
            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 8))
            .padding(8)
        }
        .allowsHitTesting(false)
    }
}
#endif
