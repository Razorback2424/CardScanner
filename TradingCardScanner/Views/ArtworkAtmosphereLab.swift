#if DEBUG || ARTWORK_ATMOSPHERE_LAB
import CryptoKit
import ImageIO
import SwiftUI
import UIKit

/// Deliberately disconnected from production details and their image loaders.
/// The same foreground fixture is used for every renderer. No network access.
struct ArtworkAtmosphereLab: View {
    enum Renderer: String, CaseIterable, Identifiable {
        case legacy, staticPalette, mesh, metal, imageWarp
        var id: String { rawValue }
        var title: String {
            switch self {
            case .legacy: "Legacy"
            case .staticPalette: "Static"
            case .mesh: "Mesh"
            case .metal: "Metal"
            case .imageWarp: "Image warp"
            }
        }
    }

    enum Fixture: String, CaseIterable, Identifiable {
        case warm, cool, forest, neutral, local
        var id: String { rawValue }
        // Fixed sRGB fixtures, not dynamic system colors that vary by trait.
        @MainActor var colors: [UIColor] {
            switch self {
            case .warm: [UIColor(red: 0.90, green: 0.17, blue: 0.12, alpha: 1),
                         UIColor(red: 0.96, green: 0.60, blue: 0.14, alpha: 1),
                         UIColor(red: 0.50, green: 0.12, blue: 0.68, alpha: 1)]
            case .cool: [UIColor(red: 0.10, green: 0.38, blue: 0.85, alpha: 1),
                         UIColor(red: 0.10, green: 0.75, blue: 0.79, alpha: 1),
                         UIColor(red: 0.29, green: 0.19, blue: 0.64, alpha: 1)]
            case .forest: [UIColor(red: 0.12, green: 0.58, blue: 0.24, alpha: 1),
                           UIColor(red: 0.82, green: 0.72, blue: 0.14, alpha: 1),
                           UIColor(red: 0.06, green: 0.60, blue: 0.62, alpha: 1)]
            case .neutral, .local: [.darkGray, .gray, .lightGray]
            }
        }

        @MainActor func image() -> UIImage? {
            if self == .local {
                guard let path = ArtworkAtmosphereLab.argument("-ui_atmosphere_artwork_path") else { return nil }
                return ArtworkAtmosphereLab.loadLocalImage(at: URL(fileURLWithPath: path))
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            return UIGraphicsImageRenderer(size: CGSize(width: 320, height: 448), format: format).image { context in
                let rect = CGRect(x: 0, y: 0, width: 320, height: 448)
                UIColor(white: 0.18, alpha: 1).setFill()
                context.fill(rect)
                for (index, color) in colors.enumerated() {
                    color.setFill()
                    context.cgContext.fillEllipse(in: CGRect(x: -70 + index * 85, y: 25 + index * 60,
                                                              width: 250, height: 265))
                }
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.boldSystemFont(ofSize: 23), .foregroundColor: UIColor.white
                ]
                "Artwork fixture".draw(at: CGPoint(x: 22, y: 350), withAttributes: attributes)
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @State private var renderer: Renderer = Renderer(rawValue: ArtworkAtmosphereLab.argument("-ui_debug_state") ?? "") ?? .legacy
    @State private var fixture: Fixture = ArtworkAtmosphereLab.argument("-ui_atmosphere_artwork_path") == nil ? .warm : .local
    @State private var image: UIImage?
    @State private var palette = ArtworkAtmospherePalette(colors: [])
    @State private var accent: ArtworkAccent?
    @State private var motion = ArtworkAtmosphereLab.argument("-ui_atmosphere_motion") == "1"
    @State private var intensity = 0.85
    @State private var speed = 1.0
    @State private var warp = 0.24
    @State private var fixedPhase = ArtworkAtmosphereLab.initialPhase
    @State private var clock = ArtworkAtmosphereClock(phase: ArtworkAtmosphereLab.initialPhase)
    @State private var cadence = ArtworkAtmosphereLab.initialCadence
    @State private var surfaceHeight = ArtworkAtmosphereLab.initialHeight
    @State private var derivative: UIImage?
    @State private var noise: UIImage?
    @State private var prepared: Set<Renderer> = []
    @State private var failed: Set<Renderer> = []
    @State private var prepareMilliseconds: Double?
    @State private var fixtureSHA256: String?
    @State private var fixtureReady = false
    @State private var markerRevision = 0
    @State private var visible = false
    @State private var previewVisible = false

    static var isRequested: Bool { argument("-ui_debug_route") == "ArtworkAtmosphereLab" }
    static var initialPhase: Double {
        let value = Double(argument("-ui_atmosphere_phase") ?? "") ?? 0
        return value.isFinite ? min(2 * .pi, max(0, value)) : 0
    }
    static var initialCadence: Int {
        let value = Int(argument("-ui_atmosphere_hz") ?? "") ?? 30
        return [15, 30, 60].contains(value) ? value : 30
    }
    static var initialHeight: Double {
        let value = Double(argument("-ui_atmosphere_height") ?? "") ?? 390
        return value.isFinite ? min(720, max(390, value)) : 390
    }

    static func loadLocalImage(at url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,
                  [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 768,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: thumbnail)
    }

    private var rendererReady: Bool {
        switch renderer {
        case .metal: prepared.contains(.metal)
        case .imageWarp: prepared.contains(.imageWarp) && derivative != nil
        default: true
        }
    }
    private var animated: Bool {
        ArtworkAtmosphereMotionPolicy(visible: visible && previewVisible, requested: motion,
            sceneActive: scenePhase == .active, reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency, rendererReady: rendererReady &&
                !palette.isNeutral && (renderer == .mesh || renderer == .metal || renderer == .imageWarp)).animates
    }

    private var status: String {
        if fixtureReady && image == nil { return "No artwork — neutral fallback" }
        if failed.contains(renderer) { return "Shader preparation failed — static fallback" }
        if !rendererReady { return "Preparing renderer — static fallback" }
        return animated ? "Animating (requested \(cadence) Hz)" : "Static / paused"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text("Artwork Atmosphere Lab").font(.headline)
                Text("LAB · comparison, not production detail").font(.caption).foregroundStyle(.secondary)
                ZStack(alignment: .top) {
                    backdrop
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                    VStack(spacing: 10) {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFit()
                                .frame(maxWidth: 174, maxHeight: 244)
                                .clipShape(RoundedRectangle(cornerRadius: 13))
                                .shadow(color: .black.opacity(0.55), radius: 16, y: 8)
                        } else {
                            ContentUnavailableView("No artwork", systemImage: "photo")
                                .frame(height: 244)
                        }
                        Text(fixture == .local ? (Self.argument("-ui_atmosphere_fixture_label") ?? "Local card") : "Example card")
                            .font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.75)
                        Text("Illustrative pricing").font(.caption).foregroundStyle(.secondary)
                        Text("$42.80").font(.title.bold()).monospacedDigit()
                    }
                    .padding(.top, 18)
                }
                .frame(height: surfaceHeight)
                .frame(maxWidth: 520)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .accessibilityIdentifier("artwork-atmosphere-preview")
                .onScrollVisibilityChange(threshold: 0.25) { previewVisible = $0 }

                Picker("Renderer", selection: $renderer) {
                    ForEach(Renderer.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.menu)
                Picker("Artwork", selection: $fixture) {
                    ForEach(Fixture.allCases) { Text($0.rawValue.capitalized).tag($0) }
                }.pickerStyle(.menu)
                HStack {
                    ForEach(Array(palette.colors.enumerated()), id: \.offset) { entry in
                        RoundedRectangle(cornerRadius: 5).fill(entry.element.color)
                            .frame(width: 30, height: 22).accessibilityHidden(true)
                    }
                    Text(palette.isNeutral ? "Neutral palette" : palette.weights.map { "\(Int(($0 * 100).rounded()))%" }.joined(separator: " / "))
                        .font(.caption)
                }
                Text(status).font(.caption).accessibilityIdentifier("artwork-atmosphere-status")
                if let prepareMilliseconds {
                    Text("Shader preparation: \(prepareMilliseconds, specifier: "%.1f") ms").font(.caption)
                }
                Toggle("Animate", isOn: $motion)
                Picker("Requested cadence", selection: $cadence) {
                    ForEach([15, 30, 60], id: \.self) { Text("\($0) Hz").tag($0) }
                }.pickerStyle(.segmented)
                slider("Surface height (pt)", value: $surfaceHeight, range: 390...720)
                slider("Intensity", value: $intensity, range: 0...1)
                slider("Speed", value: $speed, range: 0.25...2)
                slider("Warp", value: $warp, range: 0...0.5)
                slider("Fixed phase", value: $fixedPhase, range: 0...(2 * .pi))
                    .disabled(motion)
                Text("Local fixture: launch with -ui_atmosphere_artwork_path and a readable image path.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding()
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(.black)
        .preferredColorScheme(.dark)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .onChange(of: animated, initial: true) { _, active in
            let now = ArtworkAtmosphereClock.now
            clock.configure(active: active, speed: speed, at: now)
            fixedPhase = clock.phase
            PerformanceSignpost.emitEvent("Atmosphere.motion", active ? "active" : "paused")
        }
        .onChange(of: speed) { _, value in
            clock.configure(active: animated, speed: value, at: ArtworkAtmosphereClock.now)
        }
        .onChange(of: fixedPhase) { _, value in
            if !animated { clock.seek(value, at: ArtworkAtmosphereClock.now) }
        }
        .task(id: fixture) {
            fixtureReady = false
            let selected = fixture
            // Bounded fixture decode; this is not the production loader.
            let loaded = selected.image()
            let digest: String? = selected == .local ? Self.argument("-ui_atmosphere_artwork_path").flatMap { path in
                guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
                return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            } : nil
            let result = loaded.flatMap(\.cgImage).map { ArtworkAtmosphereExtractor.palette(from: $0) }
            guard !Task.isCancelled, fixture == selected else { return }
            image = loaded
            fixtureSHA256 = digest
            palette = result ?? .init(colors: [])
            accent = loaded.flatMap { ArtworkAccentExtractor.make(from: $0) }
            derivative = loaded.flatMap { Self.smallDerivative($0) }
            fixtureReady = true
            markerRevision += 1
        }
        .task(id: renderer) {
            prepareMilliseconds = nil
            guard renderer == .metal || renderer == .imageWarp else { markerRevision += 1; return }
            let selected = renderer
            guard !prepared.contains(selected) else { markerRevision += 1; return }
            failed.remove(selected)
            let begin = ArtworkAtmosphereClock.now
            PerformanceSignpost.emitEvent("Atmosphere.prepare", selected.rawValue)
            do {
                switch selected {
                case .metal:
                    try await Self.paletteShader(size: CGSize(width: 320, height: 390), phase: 0,
                        palette: palette, intensity: 1, warp: 0.24).compile(as: .shapeStyle)
                case .imageWarp:
                    guard let texture = noise ?? Self.noiseImage() else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    noise = texture
                    try await Self.imageShader(size: CGSize(width: 320, height: 390), phase: 0,
                        texture: texture, intensity: 1, warp: 0.24).compile(as: .layerEffect)
                default: break
                }
                guard !Task.isCancelled, renderer == selected else { return }
                prepared.insert(selected)
                PerformanceSignpost.emitEvent("Atmosphere.prepared", selected.rawValue)
                prepareMilliseconds = (ArtworkAtmosphereClock.now - begin) * 1000
            } catch {
                guard !Task.isCancelled, renderer == selected else { return }
                failed.insert(selected)
                PerformanceSignpost.emitEvent("Atmosphere.prepareFailed", selected.rawValue)
                prepareMilliseconds = (ArtworkAtmosphereClock.now - begin) * 1000
            }
            markerRevision += 1
        }
        .task(id: markerRevision) {
            // Readiness means fixture and compilation outcome are known, NOT
            // proof that the GPU actually produced a valid frame.
            guard fixtureReady, rendererReady || failed.contains(renderer) || image == nil else { return }
            guard let path = Self.argument("-ui_debug_ready_path") else { return }
            let payload: [String: Any] = [
                "artworkAtmosphereReady": true, "renderer": renderer.rawValue,
                "shaderPrepared": rendererReady, "shaderFailed": failed.contains(renderer),
                "fixture": fixture.rawValue, "fixtureSHA256": fixtureSHA256 ?? "",
                "fixtureLabel": Self.argument("-ui_atmosphere_fixture_label") ?? "",
                "colors": palette.colors.count,
                "motionRequested": motion, "cadence": cadence,
                "hasArtwork": image != nil, "fixedPhase": fixedPhase, "height": surfaceHeight,
                "preparationMilliseconds": prepareMilliseconds ?? 0
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: .sortedKeys) {
                try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(title): \(value.wrappedValue, specifier: "%.2f")").font(.caption)
            Slider(value: value, in: range).accessibilityLabel(title)
        }
    }

    @ViewBuilder private var backdrop: some View {
        if reduceTransparency || palette.isNeutral && renderer != .legacy {
            Color.black
        } else if renderer == .legacy {
            AppCardDetailBackdrop(accent: accent)
        } else if animated {
            TimelineView(.animation(minimumInterval: 1 / Double([15, 30, 60].contains(cadence) ? cadence : 30))) { _ in
                surface(phase: clock.phase(at: ArtworkAtmosphereClock.now))
            }
        } else {
            surface(phase: clock.phase)
        }
    }

    @ViewBuilder private func surface(phase: Double) -> some View {
        if renderer == .metal && prepared.contains(.metal) {
            GeometryReader { proxy in
                Rectangle().fill(Self.paletteShader(size: proxy.size, phase: phase,
                    palette: palette, intensity: intensity, warp: warp))
            }
        } else if renderer == .imageWarp, prepared.contains(.imageWarp), let derivative, let noise {
            GeometryReader { proxy in
                Image(uiImage: derivative)
                    .resizable().interpolation(.high)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .blur(radius: 18, opaque: true)
                    .layerEffect(Self.imageShader(size: proxy.size, phase: phase, texture: noise,
                        intensity: intensity, warp: warp),
                        // Clamp in shader guarantees <= size * warp / 2 plus
                        // one point for edge clamp. Bound remains valid at 0.
                        maxSampleOffset: CGSize(width: proxy.size.width * warp / 2 + 1,
                                                height: proxy.size.height * warp / 2 + 1))
                    .clipped()
            }
        } else {
            let t = renderer == .mesh ? phase : 0
            let dx = Float(sin(t) * warp * 0.22)
            let dy = Float(cos(t) * warp * 0.20)
            let colors = palette.meshColors
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.5 + dx, 0.5 + dy], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1]
            ], colors: [colors[0], colors[1], colors[2],
                        colors[2], colors[0], colors[1], .black, .black, .black],
                background: .black, smoothsColors: true, colorSpace: .perceptual)
            .overlay(Color.black.opacity(1 - intensity))
            .overlay(LinearGradient(stops: [
                .init(color: .clear, location: 0.30),
                .init(color: .black, location: 0.92)
            ], startPoint: .top, endPoint: .bottom))
        }
    }

    static func paletteShader(size: CGSize, phase: Double, palette: ArtworkAtmospherePalette,
                              intensity: Double, warp: Double) -> Shader {
        let c = palette.renderColors, w = palette.renderWeights
        return ShaderLibrary.scanStashArtworkAtmosphere(.float2(size), .float(phase),
            .color(c[0]), .color(c[1]), .color(c[2]),
            .float(w[0]), .float(w[1]), .float(w[2]), .float(intensity), .float(warp))
    }

    static func imageShader(size: CGSize, phase: Double, texture: UIImage,
                            intensity: Double, warp: Double) -> Shader {
        ShaderLibrary.scanStashImageAtmosphere(.float2(size), .image(Image(uiImage: texture)),
            .float(phase), .float(intensity), .float(warp))
    }

    /// 24px longest edge, deliberately low-pass source with no full-size
    /// additional retained texture. The source layer is still rasterized by
    /// SwiftUI at display resolution: measure that cost independently.
    static func smallDerivative(_ image: UIImage) -> UIImage? {
        guard let source = image.cgImage, source.width > 0, source.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let scale = 24.0 / Double(max(source.width, source.height))
        let w = max(1, Int((Double(source.width) * scale).rounded()))
        let h = max(1, Int((Double(source.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        context.setFillColor(UIColor.black.cgColor)
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(source, in: rect)
        return context.makeImage().map { UIImage(cgImage: $0) }
    }

    /// Repeating, deterministic two-channel smooth noise, 128² RGBA8.
    /// No large bundled asset; the periodic field is seamless at the edges.
    static func noiseImage() -> UIImage? {
        let side = 128
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let u = Double(x) / Double(side) * 2 * .pi
                let v = Double(y) / Double(side) * 2 * .pi
                let a = 0.5 + 0.23 * sin(u + 2 * v) + 0.16 * cos(3 * u - v) + 0.08 * sin(5 * u + 3 * v)
                let b = 0.5 + 0.23 * cos(2 * u - v) + 0.16 * sin(u + 3 * v) + 0.08 * cos(4 * u - 5 * v)
                let i = (y * side + x) * 4
                bytes[i] = UInt8((min(1, max(0, a)) * 255).rounded())
                bytes[i + 1] = UInt8((min(1, max(0, b)) * 255).rounded())
                bytes[i + 2] = 0
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgImage = CGImage(width: side, height: side, bitsPerComponent: 8,
                bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    static func argument(_ key: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: key), args.indices.contains(index + 1) else { return nil }
        return args[index + 1]
    }
}
#endif
