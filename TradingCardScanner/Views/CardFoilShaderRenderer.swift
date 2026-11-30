import Metal
import SwiftUI

/// Lazy and only queried for explicit experimental requests or the lab.
/// Availability here is a conservative device/library check, not proof of a
/// successful render. The automatic policy never activates Metal.
enum CardFoilShaderSupport {
    static let isAvailable: Bool = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = device.makeDefaultLibrary() else { return false }
        return library.functionNames.contains("cardFoilSurface")
    }()
}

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

/// Both rendering paths share the same plain inputs and motion lifecycle.
/// No source image or texture is passed to the shader.
struct CardFinishSurfaceRenderer: View {
    let renderPlan: CardFinishRenderPlan
    let cornerRadius: CGFloat
    let tilt: CGSize
    let backend: CardFinishRendererSelection.Backend
    var tuning: CardFoilShaderInputs? = nil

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
                CardFoilShaderRenderer(coverage: renderPlan.coverage, cornerRadius: cornerRadius,
                                       inputs: inputs)
            }
        }
    }
}

private struct CardFoilShaderRenderer: View {
    let coverage: CardFinishCoverage
    let cornerRadius: CGFloat
    let inputs: CardFoilShaderInputs

    var body: some View {
        let _ = CardFinishPerformanceDiagnostics.shared.surfaceBodyEvaluated()
        GeometryReader { proxy in
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            switch coverage {
            case .none:
                Color.clear
            case .fullSurfaceApproximation:
                shape.fill(inputs.shader)
            case .borderOnlyApproximation:
                // Preserve the legacy border approximation; no inferred mask.
                shape.fill(inputs.shader)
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Foil graphics lab").font(.largeTitle.bold())
                Text("Experimental • synthetic artwork • no sensor input")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Material", selection: $material) {
                    ForEach(Material.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack(alignment: .top, spacing: 12) {
                    sample("Legacy", backend: .legacy)
                    if CardFoilShaderSupport.isAvailable {
                        sample("Metal", backend: .shader)
                    } else {
                        VStack {
                            Image(systemName: "exclamationmark.triangle")
                            Text("Metal unavailable").font(.caption)
                            Text("Device or function check failed").font(.caption2)
                        }
                        .frame(maxWidth: .infinity)
                    }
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
                HStack {
                    Button("Center tilt") { roll = 0; pitch = 0 }
                    Spacer()
                    Button("Reset material") { resetMaterial() }
                }
                .buttonStyle(.bordered)
                Text("Reverse uses the existing approximate border. These are uncalibrated materials, not verified printing patterns.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding()
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemBackground))
        .onChange(of: material, initial: true) { _, _ in resetMaterial() }
        .accessibilityIdentifier("card-foil-lab")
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
    }

    private func sample(_ title: String, backend: CardFinishRendererSelection.Backend) -> some View {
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
                                              backend: backend, tuning: tuning)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .aspectRatio(5.0 / 7.0, contentMode: .fit)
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
#endif
