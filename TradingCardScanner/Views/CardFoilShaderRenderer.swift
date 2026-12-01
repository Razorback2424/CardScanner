import Foundation
import SwiftUI

/// One attempt per experimental host. SwiftUI's actual shape-style compiler,
/// not Metal's public function list, is the authority for this gate.
/// Compilation success is not proof of correct pixels or a frame-time bound.
@MainActor
final class CardFoilCompilationGate: ObservableObject {
    enum Status: Equatable {
        case idle
        case compiling
        case ready
        case failed(String)

        var isReady: Bool { self == .ready }
        var isTerminal: Bool {
            switch self {
            case .ready, .failed: true
            case .idle, .compiling: false
            }
        }

        var label: String {
            switch self {
            case .idle: "Not compiled"
            case .compiling: "Compiling Metal"
            case .ready: "Metal compiled"
            case .failed: "Metal compilation failed — legacy fallback"
            }
        }
    }

    @Published private(set) var status: Status = .idle
    private let compile: @MainActor () async throws -> Void
    private var inFlight: Task<Void, Never>?

    init(compile: @escaping @MainActor () async throws -> Void = {
        let input = CardFoilShaderInputs(material: .genericHolo, tilt: .zero)
        try await input.shader.compile(as: .shapeStyle)
    }) {
        self.compile = compile
    }

    func prepare() async {
        if let inFlight {
            await inFlight.value
            return
        }
        guard status == .idle else { return }
        status = .compiling
        let start = ProcessInfo.processInfo.systemUptime
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.compile()
                self.status = .ready
            } catch {
                self.status = .failed(String(describing: error))
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1_000
            CardFinishPerformanceDiagnostics.shared.shaderCompilationFinished(
                success: self.status.isReady, milliseconds: elapsed
            )
            self.inFlight = nil
        }
        inFlight = task
        await task.value
    }
}

private struct CardFoilShaderReadyKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var cardFoilShaderReady: Bool {
        get { self[CardFoilShaderReadyKey.self] }
        set { self[CardFoilShaderReadyKey.self] = newValue }
    }
}

/// Constructed only for explicit shader requests. Production automatic
/// selection does not instantiate or observe this compilation gate.
struct CardFoilExperimentalHost<Content: View>: View {
    @StateObject private var gate: CardFoilCompilationGate
    let content: Content

    // The selected model is fixed by launch arguments for the process.
    init(model: CardFoilShaderModel, content: Content) {
        self.content = content
        _gate = StateObject(wrappedValue: CardFoilCompilationGate.forModel(model))
    }

    var body: some View {
        content
            .environment(\.cardFoilShaderReady, gate.status.isReady)
            .task { await gate.prepare() }
    }
}

extension CardFoilCompilationGate {
    static func forModel(_ model: CardFoilShaderModel) -> CardFoilCompilationGate {
        CardFoilCompilationGate {
            let inputs = CardFoilShaderInputs(material: .genericHolo, tilt: .zero)
            switch model {
            case .slice2:
                try await inputs.shader.compile(as: .shapeStyle)
            case .material:
                try await CardFoilMaterialProfile(material: .genericHolo)
                    .shader(inputs: inputs).compile(as: .shapeStyle)
            case .specialized:
                try await CardFoilSpecializedPattern.galaxy.shader(tilt: .zero, intensity: 0.7)
                    .compile(as: .shapeStyle)
            }
        }
    }
}

#if DEBUG || CARD_FINISH_PERF_HARNESS
/// TEMPORARY on-device evaluation control. Not compiled into Release builds.
/// Each option maps onto an existing experimental renderer selection.
enum CardFinishEvaluationMode: String, CaseIterable, Identifiable {
    case raw = "Raw artwork"
    case legacy = "Legacy"
    case slice2 = "Slice 2"
    case material = "Material"
    case specialized = "Specialized"

    var id: Self { self }

    var selection: CardFinishRendererSelection {
        switch self {
        case .raw, .legacy: .legacy
        case .slice2: .shader
        // Collection detail + live grid, plus the static Catalog preview.
        case .material: .materialLiveGrid
        // Eligible raw Magic Collection detail only; everything else is legacy.
        case .specialized: .specializedDetail
        }
    }

    static func describing(_ selection: CardFinishRendererSelection) -> Self {
        switch selection {
        case .automatic, .legacy: .legacy
        case .shader: .slice2
        case .materialDetail, .materialStaticGrid, .materialLiveGrid: .material
        case .specializedDetail: .specialized
        }
    }
}

/// Switches the renderer while the app runs. Owns one compilation gate per
/// shader model and compiles a model the first time it is selected; until it
/// is ready, surfaces fall back to legacy exactly as they do at launch.
struct CardFinishEvaluationHost<Content: View>: View {
    @Binding var mode: CardFinishEvaluationMode?
    let launchSelection: CardFinishRendererSelection
    let showsPicker: Bool
    let content: Content

    @StateObject private var slice2Gate = CardFoilCompilationGate.forModel(.slice2)
    @StateObject private var materialGate = CardFoilCompilationGate.forModel(.material)
    @StateObject private var specializedGate = CardFoilCompilationGate.forModel(.specialized)

    private var model: CardFoilShaderModel? {
        (mode?.selection ?? launchSelection).experimentalModel
    }

    private func gate(_ model: CardFoilShaderModel) -> CardFoilCompilationGate {
        switch model {
        case .slice2: slice2Gate
        case .material: materialGate
        case .specialized: specializedGate
        }
    }

    var body: some View {
        content
            .environment(\.cardFoilShaderReady, model.map { gate($0).status.isReady } ?? false)
            .task(id: model) {
                if let model { await gate(model).prepare() }
            }
            .overlay(alignment: .bottomTrailing) {
                if showsPicker { picker }
            }
    }

    private var current: CardFinishEvaluationMode {
        mode ?? .describing(launchSelection)
    }

    private var statusSuffix: String {
        guard let model else { return "" }
        switch gate(model).status {
        case .ready: return ""
        case .idle, .compiling: return " · compiling"
        case .failed: return " · failed, legacy"
        }
    }

    private var picker: some View {
        Menu {
            Picker("Finish renderer", selection: Binding(
                get: { current },
                set: { mode = $0 }
            )) {
                ForEach(CardFinishEvaluationMode.allCases) { Text($0.rawValue).tag($0) }
            }
        } label: {
            Label(current.rawValue + statusSuffix, systemImage: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.black.opacity(0.72), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1))
        }
        .padding(.trailing, 12)
        .padding(.bottom, 92)
        .accessibilityLabel("Finish renderer: \(current.rawValue)")
    }
}
#endif

/// Value-only inputs shared by the lab and the production experiment.
/// Material defaults are hypotheses for calibration, not printing evidence.
struct CardFoilShaderInputs: Equatable, Sendable {
    let tilt: CGSize
    let intensity: Float
    let roughness: Float
    let spectralStrength: Float
    let neon: Bool

    init(tilt: CGSize, intensity: Float, roughness: Float,
         spectralStrength: Float, neon: Bool) {
        self.tilt = CGSize(width: Self.bounded(tilt.width, -1, 1, fallback: 0),
                           height: Self.bounded(tilt.height, -1, 1, fallback: 0))
        self.intensity = Self.bounded(intensity, 0, 1, fallback: 0)
        self.roughness = Self.bounded(roughness, 0.12, 1, fallback: 0.5)
        self.spectralStrength = Self.bounded(spectralStrength, 0, 1, fallback: 0)
        self.neon = neon
    }

    init(material: CardFinishMaterial, tilt: CGSize) {
        switch material {
        case .standardFoil:
            self.init(tilt: tilt, intensity: 0.55, roughness: 0.60, spectralStrength: 0.25, neon: false)
        case .genericHolo:
            self.init(tilt: tilt, intensity: 0.70, roughness: 0.36, spectralStrength: 0.82, neon: false)
        case .reverseHolo:
            self.init(tilt: tilt, intensity: 0.62, roughness: 0.45, spectralStrength: 0.65, neon: false)
        case .neon:
            self.init(tilt: tilt, intensity: 0.64, roughness: 0.43, spectralStrength: 0.75, neon: true)
        }
    }

    private static func bounded<T: BinaryFloatingPoint>(_ value: T, _ lower: T,
                                                         _ upper: T, fallback: T) -> T {
        value.isFinite ? min(upper, max(lower, value)) : fallback
    }

    var shader: Shader {
        ShaderLibrary.cardFoilSurface(
            .boundingRect, .float2(tilt), .float(intensity), .float(roughness),
            .float(spectralStrength), .float(neon ? 1 : 0)
        )
    }
}

/// Slice 2 is retained as the reference. The material experiment is lab-only
/// until physical-card calibration and performance validation authorize it.
enum CardFoilShaderModel: String, CaseIterable, Identifiable, Sendable {
    case slice2 = "Slice 2"
    case material = "Material"
    case specialized = "Specialized"
    var id: Self { self }

    func isReady(slice2: CardFoilCompilationGate.Status,
                 material: CardFoilCompilationGate.Status) -> Bool {
        switch self {
        case .slice2: slice2.isReady
        case .material: material.isReady
        // Specialized has its own independent gate, not either baseline gate.
        case .specialized: false
        }
    }
}

extension CardFoilSpecializedPattern {
    func shader(tilt: CGSize, intensity: Float) -> Shader {
        let input = CardFoilShaderInputs(tilt: tilt, intensity: intensity,
                                        roughness: 0.5, spectralStrength: 0.5, neon: false)
        return ShaderLibrary.cardFoilSpecializedSurface(
            .boundingRect, .float2(input.tilt), .float(input.intensity), .float(Float(rawValue))
        )
    }
}

/// Bounded, provisional optical parameters, not printing or mask evidence.
/// Grain is broad, spatially fixed microstructure, not an invented star pattern.
struct CardFoilMaterialProfile: Equatable, Sendable {
    let anisotropy: Float
    let highlightWidth: Float
    let diffractionCycles: Float
    let grainStrength: Float
    let grainFrequency: Float
    let fresnelStrength: Float

    init(anisotropy: Float, highlightWidth: Float, diffractionCycles: Float,
         grainStrength: Float, grainFrequency: Float, fresnelStrength: Float) {
        self.anisotropy = Self.clamp(anisotropy, 0, 0.9, fallback: 0)
        self.highlightWidth = Self.clamp(highlightWidth, 0.06, 0.35, fallback: 0.16)
        self.diffractionCycles = Self.clamp(diffractionCycles, 0.5, 4, fallback: 1)
        self.grainStrength = Self.clamp(grainStrength, 0, 0.25, fallback: 0)
        self.grainFrequency = Self.clamp(grainFrequency, 2, 36, fallback: 12)
        self.fresnelStrength = Self.clamp(fresnelStrength, 0, 1, fallback: 0)
    }

    /// Default microstructure is off: the shader's grain term is a fixed
    /// two-sine lattice, not measured texture, and showed as a regular diamond
    /// pattern (63% of its energy in 8 frequency bins). The lab slider keeps it
    /// available for comparison.
    init(material: CardFinishMaterial) {
        switch material {
        case .standardFoil:
            self.init(anisotropy: 0.72, highlightWidth: 0.25, diffractionCycles: 0.75,
                      grainStrength: 0, grainFrequency: 10, fresnelStrength: 0.35)
        case .genericHolo:
            self.init(anisotropy: 0.38, highlightWidth: 0.13, diffractionCycles: 2.6,
                      grainStrength: 0, grainFrequency: 24, fresnelStrength: 0.65)
        case .reverseHolo:
            self.init(anisotropy: 0.55, highlightWidth: 0.18, diffractionCycles: 1.9,
                      grainStrength: 0, grainFrequency: 20, fresnelStrength: 0.5)
        case .neon:
            self.init(anisotropy: 0.22, highlightWidth: 0.16, diffractionCycles: 1.35,
                      grainStrength: 0, grainFrequency: 14, fresnelStrength: 0.4)
        }
    }

    func tuning(anisotropy: Float, grainStrength: Float, highlightWidth: Float) -> Self {
        Self(anisotropy: anisotropy, highlightWidth: highlightWidth,
             diffractionCycles: diffractionCycles, grainStrength: grainStrength,
             grainFrequency: grainFrequency, fresnelStrength: fresnelStrength)
    }

    private static func clamp(_ x: Float, _ lower: Float, _ upper: Float, fallback: Float) -> Float {
        x.isFinite ? min(upper, max(lower, x)) : fallback
    }

    func shader(inputs: CardFoilShaderInputs) -> Shader {
        ShaderLibrary.cardFoilMaterialSurface(
            .boundingRect, .float2(inputs.tilt),
            .float(inputs.intensity), .float(inputs.roughness),
            .float(inputs.spectralStrength), .float(inputs.neon ? 1 : 0),
            .float(anisotropy), .float(highlightWidth), .float(diffractionCycles),
            .float(grainStrength), .float(grainFrequency), .float(fresnelStrength)
        )
    }
}

/// Both rendering paths share the same plain inputs and motion lifecycle.
/// No source image or texture is passed to the shader.
struct CardFinishSurfaceRenderer: View {
    let renderPlan: CardFinishRenderPlan
    let cornerRadius: CGFloat
    let tilt: CGSize
    let backend: CardFinishRendererSelection.Backend
    var tuning: CardFoilShaderInputs? = nil
    var shaderModel: CardFoilShaderModel = .slice2
    var materialTuning: CardFoilMaterialProfile? = nil

    @ViewBuilder
    var body: some View {
        if renderPlan.mode != .disabled, let material = renderPlan.material {
            let effectiveTilt = renderPlan.mode == .live ? tilt : .zero
            switch backend {
            case .legacy:
                CardFinishLegacyRenderer(renderPlan: renderPlan, cornerRadius: cornerRadius,
                                         tilt: effectiveTilt)
            case .shader:
                let defaults = CardFoilShaderInputs(material: material, tilt: effectiveTilt)
                let inputs = tuning.map {
                    CardFoilShaderInputs(tilt: effectiveTilt, intensity: $0.intensity,
                                        roughness: $0.roughness, spectralStrength: $0.spectralStrength,
                                        neon: defaults.neon)
                } ?? defaults
                let profile = shaderModel == .material
                    ? (materialTuning ?? CardFoilMaterialProfile(material: material)) : nil
                CardFoilShaderRenderer(coverage: renderPlan.coverage, cornerRadius: cornerRadius,
                                       inputs: inputs, materialProfile: profile,
                                       specializedPattern: shaderModel == .specialized ? renderPlan.specializedPattern : nil)
            }
        }
    }
}

private struct CardFoilShaderRenderer: View {
    let coverage: CardFinishCoverage
    let cornerRadius: CGFloat
    let inputs: CardFoilShaderInputs
    let materialProfile: CardFoilMaterialProfile?
    let specializedPattern: CardFoilSpecializedPattern?

    private var shader: Shader {
        if let specializedPattern {
            return specializedPattern.shader(tilt: inputs.tilt, intensity: inputs.intensity)
        }
        return materialProfile?.shader(inputs: inputs) ?? inputs.shader
    }

    var body: some View {
        let _ = CardFinishPerformanceDiagnostics.shared.surfaceBodyEvaluated(
            backend: .shader, model: specializedPattern != nil ? .specialized : (materialProfile == nil ? .slice2 : .material)
        )
        GeometryReader { proxy in
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            switch coverage {
            case .none:
                Color.clear
            case .fullSurfaceApproximation:
                shape.fill(shader)
            case .borderOnlyApproximation:
                // Preserve the legacy border approximation; no inferred mask.
                shape.fill(shader)
                    .mask { shape.strokeBorder(.white, lineWidth: proxy.size.width * 0.10) }
            }
        }
        .blendMode(.screen)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

#if DEBUG
/// Deterministic, offline laboratory: no collection writes, device sensor
/// subscription, time-driven animation, downloaded image or new texture.
struct CardFoilLabView: View {
    @StateObject private var slice2Gate = CardFoilCompilationGate()
    @StateObject private var materialGate = CardFoilCompilationGate {
        let inputs = CardFoilShaderInputs(material: .genericHolo, tilt: .zero)
        try await CardFoilMaterialProfile(material: .genericHolo)
            .shader(inputs: inputs).compile(as: .shapeStyle)
    }

    @StateObject private var specializedGate = CardFoilSpecializedLabSamples.makeGate()
    @State private var specializedFrame = CGRect.zero

    private var selectedStatus: CardFoilCompilationGate.Status {
        shaderModel == .slice2 ? slice2Gate.status : materialGate.status
    }
    private var selectedReady: Bool {
        shaderModel.isReady(slice2: slice2Gate.status, material: materialGate.status)
    }
    private var referenceIsSlice2: Bool {
        slice2Gate.status.isReady && compareSlice2 && shaderModel == .material
    }

    /// Recognize only the explicit debug launch route before app bootstrap.
    static var isRequested: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-ui_debug_route"),
              arguments.indices.contains(index + 1) else { return false }
        return arguments[index + 1] == "CardFoilLab"
    }

    private enum Material: String, CaseIterable, Identifiable {
        case foil = "Foil", holo = "Holo", reverse = "Reverse", neon = "Neon"
        var id: Self { self }
        var variant: PhysicalVariant {
            switch self {
            case .foil, .neon: .foil
            case .holo: .holo
            case .reverse: .reverse
            }
        }
        var treatments: [MagicTreatment] { self == .neon ? [.neonInk] : [] }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var material: Material = .holo
    @State private var roll = 0.0
    @State private var pitch = 0.0
    @State private var intensity = 0.70
    @State private var roughness = 0.36
    @State private var spectralStrength = 0.82
    @State private var shaderModel: CardFoilShaderModel = .material
    @State private var compareSlice2 = false
    @State private var anisotropy = 0.38
    @State private var highlightWidth = 0.13
    @State private var grainStrength = 0.12
    @State private var showSpecialized = false
    @State private var initializedPreset = false
    @State private var legacyFrame = CGRect.zero
    @State private var metalFrame = CGRect.zero
    @Environment(\.displayScale) private var displayScale

    private var tilt: CGSize { CGSize(width: roll, height: pitch) }
    private var plan: CardFinishRenderPlan {
        CardFinishRenderPlan.make(
            variant: material.variant, resolution: .uniqueInCatalog,
            treatments: material.treatments, motionUsage: .detail,
            reduceMotion: reduceMotion, reduceTransparency: reduceTransparency, policy: .live
        )
    }
    private var tuning: CardFoilShaderInputs {
        CardFoilShaderInputs(tilt: tilt, intensity: Float(intensity),
                             roughness: Float(roughness), spectralStrength: Float(spectralStrength),
                             neon: material == .neon)
    }

    private var materialProfile: CardFoilMaterialProfile? {
        guard let material = plan.material else { return nil }
        return CardFoilMaterialProfile(material: material).tuning(
            anisotropy: Float(anisotropy), grainStrength: Float(grainStrength),
            highlightWidth: Float(highlightWidth)
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Foil graphics lab").font(.largeTitle.bold())
                Text("Experimental • synthetic artwork • no sensor input")
                    .font(.caption).foregroundStyle(.secondary)
                if let preset = specializedPreset {
                    // Capture presets place the motif samples above the fold.
                    CardFoilSpecializedLabSamples(gate: specializedGate, preset: preset,
                                                  candidateFrame: $specializedFrame)
                }
                Picker("Material", selection: $material) {
                    ForEach(Material.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Metal model", selection: $shaderModel) {
                    ForEach([CardFoilShaderModel.slice2, .material]) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Compare with Slice 2 instead of legacy", isOn: $compareSlice2)
                    .disabled(!slice2Gate.status.isReady || shaderModel == .slice2)
                HStack(alignment: .top, spacing: 12) {
                    sample(referenceIsSlice2 ? "Slice 2" : "Legacy",
                           backend: referenceIsSlice2 ? .shader : .legacy,
                           model: .slice2, frame: $legacyFrame)
                    sample(selectedReady ? shaderModel.rawValue : "Legacy fallback",
                           backend: selectedReady ? .shader : .legacy,
                           model: shaderModel, frame: $metalFrame)
                }
                Text("Slice 2: " + slice2Gate.status.label)
                    .font(.caption.weight(.medium))
                    .accessibilityIdentifier("card-foil-slice2-compilation-status")
                Text("Material: " + materialGate.status.label)
                    .font(.caption.weight(.medium))
                    .accessibilityIdentifier("card-foil-material-compilation-status")
                if case .failed(let message) = selectedStatus {
                    Text(message).font(.caption2).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if reduceTransparency {
                    Text("Reduce Transparency: reflection disabled").font(.caption)
                } else if reduceMotion {
                    Text("Reduce Motion: reflection held at neutral tilt").font(.caption)
                }
                control("Roll", value: $roll, range: -1...1)
                control("Pitch", value: $pitch, range: -1...1)
                Divider()
                Text("Metal tuning").font(.headline)
                control("Intensity", value: $intensity, range: 0...1)
                control("Roughness", value: $roughness, range: 0.12...1)
                control("Spectrum", value: $spectralStrength, range: 0...1)
                if shaderModel == .material {
                    control("Directional stretch", value: $anisotropy, range: 0...0.9)
                    control("Highlight width", value: $highlightWidth, range: 0.06...0.35)
                    control("Microstructure", value: $grainStrength, range: 0...0.25)
                }
                HStack {
                    Button("Center tilt") { roll = 0; pitch = 0 }
                    Spacer()
                    Button("Reset material") { resetMaterial() }
                }
                .buttonStyle(.bordered)
                Text("Reverse uses the existing approximate border. These are uncalibrated materials, not verified printing patterns.")
                    .font(.footnote).foregroundStyle(.secondary)
                if specializedPreset == nil {
                    Toggle("Specialized motif laboratory", isOn: $showSpecialized)
                    if showSpecialized {
                        CardFoilSpecializedLabSamples(gate: specializedGate,
                                                      candidateFrame: $specializedFrame)
                    }
                }
            }
            .padding()
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemBackground))
        .task {
            applyLaunchPreset()
            // Each gate caches its own outcome. A failed candidate must
            // not disable the known reference, or vice versa.
            async let reference: Void = slice2Gate.prepare()
            async let candidate: Void = materialGate.prepare()
            _ = await (reference, candidate)
            if specializedPreset != nil { await specializedGate.prepare() }
            writeReadyMarker()
        }
        .onChange(of: material) { _, _ in resetMaterial() }
        .onChange(of: shaderModel) { _, model in
            if model == .slice2 { compareSlice2 = false }
        }
        .onChange(of: legacyFrame) { _, _ in writeReadyMarker() }
        .onChange(of: metalFrame) { _, _ in writeReadyMarker() }
        .onChange(of: specializedFrame) { _, _ in writeReadyMarker() }
        .accessibilityIdentifier("card-foil-lab")
    }

    /// Fixed inputs for screenshots. Presets use the existing debug-state
    /// argument; they do not modify persisted settings or collection data.
    private var launchPreset: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-ui_debug_state"),
              arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    /// `specialized-<motif>[-tilt-left|-tilt-right|-zero-intensity|-small]`.
    private var specializedPreset: CardFoilSpecializedLabSamples.Preset? {
        launchPreset.flatMap(CardFoilSpecializedLabSamples.Preset.init(state:))
    }

    private func applyLaunchPreset() {
        guard !initializedPreset else { return }
        initializedPreset = true
        let preset = launchPreset ?? "neutral"
        shaderModel = preset.hasPrefix("slice2-") ? .slice2 : .material
        let state = preset.hasPrefix("slice2-") ? String(preset.dropFirst(7)) : preset
        switch state {
        case "foil": material = .foil
        case "reverse": material = .reverse
        case "neon": material = .neon
        default: material = .holo
        }
        resetMaterial()
        switch state {
        case "tilt-left": roll = -1; pitch = 0.5
        case "tilt-right": roll = 1; pitch = -0.5
        default: roll = 0; pitch = 0
        }
        if state == "zero-intensity" { intensity = 0 }
        if state == "grain-off" { grainStrength = 0 }
    }

    private func writeReadyMarker() {
        guard initializedPreset, slice2Gate.status.isTerminal, materialGate.status.isTerminal,
              !legacyFrame.isEmpty, !metalFrame.isEmpty else { return }
        let specialized = specializedPreset
        if specialized != nil {
            guard specializedGate.status.isTerminal, !specializedFrame.isEmpty else { return }
        }
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-ui_debug_ready_path"),
              arguments.indices.contains(index + 1) else { return }
        func rect(_ frame: CGRect) -> [Double] {
            [Double(frame.minX), Double(frame.minY), Double(frame.width), Double(frame.height)]
        }
        var record: [String: Any] = [
            "cardFoilLabReady": true,
            "schemaVersion": 2,
            "shaderCompiled": selectedReady,
            "status": selectedStatus.label,
            "slice2Compiled": slice2Gate.status.isReady,
            "materialCompiled": materialGate.status.isReady,
            "preset": launchPreset ?? "neutral",
            "reduceMotion": reduceMotion,
            "reduceTransparency": reduceTransparency,
            "scale": Double(displayScale),
            "legacyFrame": rect(legacyFrame),
            "metalFrame": rect(metalFrame),
            "intensity": intensity,
            "shaderModel": shaderModel.rawValue,
            "material": material.rawValue,
            "reference": referenceIsSlice2 ? "Slice 2" : "Legacy",
            "renderedModel": selectedReady ? shaderModel.rawValue : "Legacy",
            "roughness": roughness,
            "spectralStrength": spectralStrength,
            "anisotropy": anisotropy,
            "highlightWidth": highlightWidth,
            "grainStrength": grainStrength,
            "diffractionCycles": Double(materialProfile?.diffractionCycles ?? 0),
            "grainFrequency": Double(materialProfile?.grainFrequency ?? 0),
            "fresnelStrength": Double(materialProfile?.fresnelStrength ?? 0),
            "roll": roll,
            "pitch": pitch
        ]
        if let specialized {
            record["specializedCompiled"] = specializedGate.status.isReady
            record["specializedPattern"] = specialized.pattern.label
            record["specializedRoll"] = specialized.roll
            record["specializedPitch"] = specialized.pitch
            record["specializedIntensity"] = specialized.intensity
            record["specializedFrame"] = rect(specializedFrame)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: record) else { return }
        try? data.write(to: URL(fileURLWithPath: arguments[index + 1]), options: .atomic)
    }

    private func resetMaterial() {
        let defaultPlan = CardFinishRenderPlan.make(
            variant: material.variant, resolution: .uniqueInCatalog, treatments: material.treatments,
            motionUsage: .detail, reduceMotion: false, reduceTransparency: false, policy: .live
        )
        guard let material = defaultPlan.material else { return }
        let inputs = CardFoilShaderInputs(material: material, tilt: .zero)
        intensity = Double(inputs.intensity)
        roughness = Double(inputs.roughness)
        spectralStrength = Double(inputs.spectralStrength)
        let profile = CardFoilMaterialProfile(material: material)
        anisotropy = Double(profile.anisotropy)
        highlightWidth = Double(profile.highlightWidth)
        grainStrength = Double(profile.grainStrength)
    }

    private func sample(_ title: String, backend: CardFinishRendererSelection.Backend,
                        model: CardFoilShaderModel, frame: Binding<CGRect>) -> some View {
        VStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 12)
                .fill(LinearGradient(colors: [.indigo, .black, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    VStack(spacing: 8) {
                        Image(systemName: "sparkles").font(.system(size: 38))
                        Text("SCANSTASH").font(.caption2.bold())
                        Text("Material sample").font(.caption2)
                    }
                    .foregroundStyle(.white.opacity(0.85))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.3), lineWidth: 1)
                }
                .overlay {
                    CardFinishSurfaceRenderer(renderPlan: plan, cornerRadius: 12, tilt: tilt,
                                              backend: backend, tuning: tuning,
                                              shaderModel: model, materialTuning: materialProfile)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .aspectRatio(5.0 / 7.0, contentMode: .fit)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { bounds in
                    frame.wrappedValue = bounds
                }
                .accessibilityLabel(title + " reflection sample")
            Text(title).font(.subheadline.weight(.medium))
        }
        .frame(maxWidth: .infinity)
    }

    private func control(_ label: String, value: Binding<Double>,
                         range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text(value.wrappedValue, format: .number.precision(.fractionLength(2)))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .accessibilityLabel(label)
        }
    }
}
/// Independent opt-in synthetic samples; baseline capture protocol is unchanged.
private struct CardFoilSpecializedLabSamples: View {
    struct Preset: Equatable {
        let pattern: CardFoilSpecializedPattern
        var roll = 0.0
        var pitch = 0.0
        var intensity = 0.7
        var small = false

        init?(state: String) {
            let parts = state.split(separator: "-").map(String.init)
            guard parts.count >= 2, parts[0] == "specialized",
                  let pattern = CardFoilSpecializedPattern.allCases.first(where: {
                      String(describing: $0) == parts[1]
                  }) else { return nil }
            self.pattern = pattern
            switch parts.dropFirst(2).joined(separator: "-") {
            case "": break
            case "tilt-left": roll = -1; pitch = 0.5
            case "tilt-right": roll = 1; pitch = -0.5
            case "zero-intensity": intensity = 0
            case "small": small = true
            default: return nil
            }
        }
    }

    static func makeGate() -> CardFoilCompilationGate {
        CardFoilCompilationGate {
            try await CardFoilSpecializedPattern.galaxy.shader(tilt: .zero, intensity: 0.7)
                .compile(as: .shapeStyle)
        }
    }

    @ObservedObject var gate: CardFoilCompilationGate
    var preset: Preset? = nil
    @Binding var candidateFrame: CGRect
    @State private var pattern = CardFoilSpecializedPattern.etched
    @State private var roll = 0.0
    @State private var pitch = 0.0
    @State private var intensity = 0.7
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Specialized motifs — provisional").font(.headline)
            Picker("Motif", selection: $pattern) {
                ForEach(CardFoilSpecializedPattern.allCases) { Text($0.label).tag($0) }
            }
            let shape = RoundedRectangle(cornerRadius: 12)
            HStack {
                shape.fill(Color.indigo.gradient)
                    .aspectRatio(5.0 / 7.0, contentMode: .fit)
                    .accessibilityLabel("Control sample")
                shape.fill(Color.indigo.gradient)
                    .overlay {
                        if gate.status.isReady && !reduceTransparency {
                            shape.fill(pattern.shader(
                                tilt: reduceMotion ? .zero : CGSize(width: roll, height: pitch),
                                intensity: Float(intensity)
                            ))
                            .blendMode(.screen)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                    .aspectRatio(5.0 / 7.0, contentMode: .fit)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        candidateFrame = $0
                    }
                    .accessibilityLabel(pattern.label + " synthetic sample")
            }
            .frame(maxWidth: preset?.small == true ? 150 : nil)
            Text(gate.status.label).font(.caption)
            Text("Roll")
            Slider(value: $roll, in: -1...1).accessibilityLabel("Specialized roll")
            Text("Pitch")
            Slider(value: $pitch, in: -1...1).accessibilityLabel("Specialized pitch")
            Text("Intensity")
            Slider(value: $intensity, in: 0...1).accessibilityLabel("Specialized intensity")
            Text("Not a measured pattern or coverage mask. Cosmos is a lab-only hypothesis.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task {
            if let preset {
                pattern = preset.pattern
                roll = preset.roll
                pitch = preset.pitch
                intensity = preset.intensity
            }
            await gate.prepare()
        }
    }
}
#endif
