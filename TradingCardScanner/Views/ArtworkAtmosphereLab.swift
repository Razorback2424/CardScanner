#if DEBUG || ARTWORK_ATMOSPHERE_LAB
import Combine
import CoreImage
import CryptoKit
import ImageIO
import SwiftUI
import UIKit

/// Deliberately disconnected from production details and their image loaders.
/// The same foreground fixture is used for every renderer. No network access.
struct ArtworkAtmosphereLab: View {
    enum Renderer: String, CaseIterable, Identifiable, Sendable {
        case legacy, staticPalette, mesh, metal, imageWarp
        case imageWarpSilk, imageWarpBloom, imageWarpDepth, metalSilk, metalBloom, metalDepth
        var id: String { rawValue }
        var title: String {
            switch self {
            case .legacy: "Legacy"
            case .staticPalette: "Static"
            case .mesh: "Mesh"
            case .metal: "Metal"
            case .imageWarp: "Image warp (original)"
            case .imageWarpSilk: "Warp · Silk"
            case .imageWarpBloom: "Warp · Bloom"
            case .imageWarpDepth: "Warp · Depth"
            case .metalSilk: "Metal · Silk"
            case .metalBloom: "Metal · Bloom"
            case .metalDepth: "Metal · Depth"
            }
        }
    }

    // Each preset is a deliberate, reproducible design alternative, not
    // a random parameter sweep. Original renderers remain untouched.
    struct Profile: Equatable {
        let variant: Double
        let blur: Double
        let warp: Double
        let intensity: Double
        let speed: Double
    }

    static func profile(for renderer: Renderer) -> Profile? {
        switch renderer {
        case .imageWarpSilk: .init(variant: 0, blur: 42, warp: 0.12, intensity: 0.88, speed: 0.65)
        case .imageWarpBloom: .init(variant: 1, blur: 30, warp: 0.22, intensity: 0.94, speed: 0.85)
        case .imageWarpDepth: .init(variant: 2, blur: 36, warp: 0.16, intensity: 0.90, speed: 0.75)
        case .metalSilk: .init(variant: 0, blur: 0, warp: 0.12, intensity: 0.90, speed: 0.65)
        case .metalBloom: .init(variant: 1, blur: 0, warp: 0.18, intensity: 0.96, speed: 0.85)
        case .metalDepth: .init(variant: 2, blur: 0, warp: 0.16, intensity: 0.92, speed: 0.75)
        default: nil
        }
    }

    static var initialRenderer: Renderer {
        Renderer(rawValue: argument("-ui_debug_state") ?? "") ?? .legacy
    }

    static func isRefinedWarp(_ renderer: Renderer) -> Bool {
        [.imageWarpSilk, .imageWarpBloom, .imageWarpDepth].contains(renderer)
    }

    static func isRefinedMetal(_ renderer: Renderer) -> Bool {
        [.metalSilk, .metalBloom, .metalDepth].contains(renderer)
    }

    enum CropMode: String, CaseIterable, Identifiable, Sendable {
        case full, interior, cardAware
        var id: String { rawValue }
    }
    struct PreparationKey: Hashable, Sendable {
        let fixture: Fixture
        let crop: CropMode
        let edge: Int
        let preblur: Bool
        let renderer: Renderer
        /// Local artwork path and fixture id; lets one running session switch cards.
        let source: String
    }
    /// Fast-iteration request read from `-ui_atmosphere_control_path`. Every
    /// omitted value falls back to the renderer's profile, as at launch.
    struct Control: Decodable, Equatable {
        let requestID: Int
        let renderer: String
        var phase: Double?
        var edge: Int?
        var crop: String?
        var preblur: Bool?
        var motion: Bool?
        var artworkPath: String?
        var fixtureID: String?
        var fixtureLabel: String?
        var intensity: Double?
        var warp: Double?
        var speed: Double?
        var blur: Double?
        var height: Double?
        /// A .metallib compiled from ArtworkAtmosphere.metal outside Xcode;
        /// replaces the bundled library without rebuilding the app.
        var shaderLibraryPath: String?
    }

    /// Lab-only: the bundled library unless a session hot-loads another.
    nonisolated(unsafe) static var shaderLibrary = ShaderLibrary.default
    struct RendererPreparation: Hashable { let renderer: Renderer; let generation: Int }
    struct PreparedArtwork: Sendable {
        let image: CGImage?
        let digest: String?
        let palette: ArtworkAtmospherePalette
        let derivative: CGImage?
        let refinedPalette: ArtworkAtmospherePalette
        let refinedDerivative: CGImage?
    }
    static func defaultEdge(for renderer: Renderer) -> Int {
        switch renderer {
        case .imageWarpSilk: 16
        case .imageWarpBloom: 64
        default: 32
        }
    }
    static var initialEdge: Int {
        let value = Int(argument("-ui_atmosphere_edge") ?? "") ?? defaultEdge(for: initialRenderer)
        return [16, 32, 64].contains(value) ? value : defaultEdge(for: initialRenderer)
    }
    static var initialCrop: CropMode {
        CropMode(rawValue: argument("-ui_atmosphere_crop") ?? "") ?? .cardAware
    }

    enum Fixture: String, CaseIterable, Identifiable, Sendable {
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
    @Environment(\.displayScale) private var displayScale
    @State private var cropMode = ArtworkAtmosphereLab.initialCrop
    @State private var derivativeEdge = ArtworkAtmosphereLab.initialEdge
    @State private var preblur = ArtworkAtmosphereLab.argument("-ui_atmosphere_preblur") == "1"
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermalState = ProcessInfo.processInfo.thermalState
    @State private var previewFrame = CGRect.zero
    @State private var cardFrame = CGRect.zero
    @State private var preparedKey: PreparationKey?
    @State private var imagePreparationMilliseconds = 0.0
    @State private var renderer: Renderer = ArtworkAtmosphereLab.initialRenderer
    @State private var fixture: Fixture = ArtworkAtmosphereLab.argument("-ui_atmosphere_artwork_path") == nil ? .warm : .local
    @State private var image: UIImage?
    @State private var palette = ArtworkAtmospherePalette(colors: [])
    @State private var accent: ArtworkAccent?
    @State private var motion = ArtworkAtmosphereLab.argument("-ui_atmosphere_motion") == "1"
    @State private var intensity = ArtworkAtmosphereLab.profile(for: ArtworkAtmosphereLab.initialRenderer)?.intensity ?? 0.85
    @State private var speed = ArtworkAtmosphereLab.profile(for: ArtworkAtmosphereLab.initialRenderer)?.speed ?? 1.0
    @State private var warp = ArtworkAtmosphereLab.profile(for: ArtworkAtmosphereLab.initialRenderer)?.warp ?? 0.24
    @State private var fixedPhase = ArtworkAtmosphereLab.initialPhase
    @State private var clock = ArtworkAtmosphereClock(phase: ArtworkAtmosphereLab.initialPhase)
    @State private var cadence = ArtworkAtmosphereLab.initialCadence
    @State private var surfaceHeight = ArtworkAtmosphereLab.initialHeight
    @State private var derivative: UIImage?
    @State private var refinedDerivative: UIImage?
    @State private var refinedPalette = ArtworkAtmospherePalette(colors: [])
    @State private var noise: UIImage?
    @State private var prepared: Set<Renderer> = []
    @State private var failed: Set<Renderer> = []
    @State private var prepareMilliseconds: Double?
    @State private var fixtureSHA256: String?
    @State private var fixtureReady = false
    @State private var markerRevision = 0
    @State private var visible = false
    @State private var previewVisible = false
    @State private var localArtworkPath = ArtworkAtmosphereLab.argument("-ui_atmosphere_artwork_path")
    @State private var fixtureID = ArtworkAtmosphereLab.argument("-ui_atmosphere_fixture_id") ?? ""
    @State private var fixtureLabel = ArtworkAtmosphereLab.argument("-ui_atmosphere_fixture_label")
    @State private var requestedPhase = ArtworkAtmosphereLab.initialPhase
    @State private var controlRequestID: Int?
    @State private var suppressRendererDefaults = false
    @State private var blurOverride: Double?
    @State private var shaderLibraryDigest = "default"
    @State private var shaderGeneration = 0
    @State private var publishedRequestID: Int?
    @State private var publishedPhase = 0.0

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

    private var profile: Profile? { Self.profile(for: renderer) }
    private var activePalette: ArtworkAtmospherePalette { Self.isRefinedMetal(renderer) ? refinedPalette : palette }
    private var preparationKey: PreparationKey {
        .init(fixture: fixture, crop: cropMode, edge: derivativeEdge, preblur: preblur, renderer: renderer,
              source: fixture == .local ? "\(localArtworkPath ?? "")|\(fixtureID)" : "")
    }
    private var needsShader: Bool { renderer == .metal || renderer == .imageWarp || profile != nil }
    private var needsDerivative: Bool { renderer == .imageWarp || Self.isRefinedWarp(renderer) }
    private var availableDerivative: Bool { Self.isRefinedWarp(renderer) ? refinedDerivative != nil : derivative != nil }
    private var readiness: ArtworkAtmosphereReadiness {
        .resolve(fixtureReady: fixtureReady && preparedKey == preparationKey,
            hasArtwork: image != nil, needsDerivative: needsDerivative,
            hasDerivative: availableDerivative, neutral: renderer != .legacy && !needsDerivative && activePalette.isNeutral,
            needsShader: needsShader, shaderPrepared: prepared.contains(renderer), shaderFailed: failed.contains(renderer))
    }
    private var rendererReady: Bool { readiness == .ready }
    private var powerAllowsMotion: Bool {
        ArtworkAtmospherePowerPolicy.allowsMotion(lowPower: lowPower, thermal: thermalState)
    }
    private var effectiveCadence: Int {
        ArtworkAtmospherePowerPolicy.cadence(requested: cadence, thermal: thermalState)
    }
    private func refreshPower() {
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermalState = ProcessInfo.processInfo.thermalState
        markerRevision += 1
    }
    private var animated: Bool {
        ArtworkAtmosphereMotionPolicy(visible: visible && previewVisible, requested: motion,
            sceneActive: scenePhase == .active, reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency, rendererReady: rendererReady &&
                powerAllowsMotion && (renderer == .mesh || needsShader)).animates
    }
    private var status: String {
        switch readiness {
        case .preparing: "Preparing renderer — static fallback"
        case .noArtwork: "No artwork — neutral fallback"
        case .derivativeUnavailable: "Artwork derivative unavailable — static fallback"
        case .neutral: "Neutral artwork — static fallback"
        case .shaderFailed: "Shader preparation failed — static fallback"
        case .ready:
            !powerAllowsMotion ? "Static — power or thermal policy" :
                (animated ? "Animating (requested \(effectiveCadence) Hz)" : "Static / paused")
        }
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
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                    cardFrame = frame; markerRevision += 1
                                }
                        } else {
                            ContentUnavailableView("No artwork", systemImage: "photo")
                                .frame(height: 244)
                        }
                        Text(fixture == .local ? (fixtureLabel ?? "Local card") : "Example card")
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
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    previewFrame = frame; markerRevision += 1
                }
                .onScrollVisibilityChange(threshold: 0.25) { previewVisible = $0 }

                Picker("Renderer", selection: $renderer) {
                    ForEach(Renderer.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.menu)
                Picker("Artwork", selection: $fixture) {
                    ForEach(Fixture.allCases) { Text($0.rawValue.capitalized).tag($0) }
                }.pickerStyle(.menu)
                HStack {
                    ForEach(Array(activePalette.colors.enumerated()), id: \.offset) { entry in
                        RoundedRectangle(cornerRadius: 5).fill(entry.element.color)
                            .frame(width: 30, height: 22).accessibilityHidden(true)
                    }
                    Text(activePalette.isNeutral ? "Neutral palette" : activePalette.weights.map { "\(Int(($0 * 100).rounded()))%" }.joined(separator: " / "))
                        .font(.caption)
                }
                Text(status).font(.caption).accessibilityIdentifier("artwork-atmosphere-status")
                if let prepareMilliseconds {
                    Text("Shader preparation: \(prepareMilliseconds, specifier: "%.1f") ms").font(.caption)
                }
                Picker("Artwork region", selection: $cropMode) {
                    ForEach(CropMode.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu)
                Picker("Derivative pixels", selection: $derivativeEdge) {
                    ForEach([16, 32, 64], id: \.self) { Text("\($0)").tag($0) }
                }.pickerStyle(.segmented)
                Toggle("Preblur derivative (comparison)", isOn: $preblur)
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
        .onAppear { visible = true; refreshPower() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in refreshPower() }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification).receive(on: RunLoop.main)) { _ in refreshPower() }
        .onChange(of: scenePhase) { _, _ in refreshPower() }
        .onDisappear { visible = false }
        .onChange(of: animated, initial: true) { _, active in
            let now = ArtworkAtmosphereClock.now
            clock.configure(active: active, speed: speed, at: now)
            fixedPhase = clock.phase
            PerformanceSignpost.emitEvent("Atmosphere.motion", active ? "active" : "paused")
            markerRevision += 1
        }
        .onChange(of: renderer) { _, selected in
            // A control request has already set every value explicitly.
            if suppressRendererDefaults { suppressRendererDefaults = false; return }
            let p = Self.profile(for: selected)
            intensity = p?.intensity ?? 0.85
            warp = p?.warp ?? 0.24
            speed = p?.speed ?? 1
            derivativeEdge = Self.defaultEdge(for: selected)
        }
        .onChange(of: speed) { _, value in
            clock.configure(active: animated, speed: value, at: ArtworkAtmosphereClock.now)
        }
        .onChange(of: fixedPhase) { _, value in
            if !animated { clock.seek(value, at: ArtworkAtmosphereClock.now) }
        }
        .task(id: preparationKey) {
            let key = preparationKey
            fixtureReady = false
            let begin = ArtworkAtmosphereClock.now
            let localPath = key.fixture == .local ? localArtworkPath : nil
            let fixtureID = self.fixtureID
            let synthetic = key.fixture == .local ? nil : key.fixture.image()?.cgImage
            let blur = Self.profile(for: key.renderer)?.blur ?? 30
            let shouldPreblur = key.preblur && Self.isRefinedWarp(key.renderer)
            let worker = Task.detached(priority: .userInitiated) {
                Self.prepareArtwork(localPath: localPath, synthetic: synthetic,
                    fixtureID: fixtureID, crop: key.crop, edge: key.edge, preblur: shouldPreblur, blur: blur)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled, preparationKey == key else { return }
            image = result.image.map { UIImage(cgImage: $0) }
            fixtureSHA256 = result.digest
            palette = result.palette
            accent = image.flatMap { ArtworkAccentExtractor.make(from: $0) }
            derivative = result.derivative.map { UIImage(cgImage: $0) }
            refinedPalette = result.refinedPalette
            refinedDerivative = result.refinedDerivative.map { UIImage(cgImage: $0) }
            preparedKey = key
            imagePreparationMilliseconds = (ArtworkAtmosphereClock.now - begin) * 1000
            fixtureReady = true
            markerRevision += 1
        }
        .task(id: RendererPreparation(renderer: renderer, generation: shaderGeneration)) {
            prepareMilliseconds = nil
            guard renderer == .metal || renderer == .imageWarp || profile != nil else { markerRevision += 1; return }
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
                case .metalSilk, .metalBloom, .metalDepth:
                    guard let p = Self.profile(for: selected) else { throw CocoaError(.coderInvalidValue) }
                    try await Self.refinedPaletteShader(size: CGSize(width: 320, height: 390), phase: 0,
                        palette: refinedPalette, intensity: p.intensity, warp: p.warp,
                        variant: p.variant).compile(as: .shapeStyle)
                case .imageWarpSilk, .imageWarpBloom, .imageWarpDepth:
                    guard let p = Self.profile(for: selected), let texture = noise ?? Self.noiseImage() else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    noise = texture
                    try await Self.refinedImageShader(size: CGSize(width: 320, height: 390), phase: 0,
                        texture: texture, intensity: p.intensity, warp: p.warp,
                        variant: p.variant).compile(as: .layerEffect)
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
        .task { await pollControl() }
        .task(id: markerRevision) {
            // Readiness means fixture and compilation outcome are known, NOT
            // proof that the GPU actually produced a valid frame.
            guard readiness != .preparing, !previewFrame.isEmpty,
                  image == nil || !cardFrame.isEmpty else { return }
            // Only transient visibility should delay a motion capture.
            if motion && profile != nil && readiness == .ready && powerAllowsMotion &&
                !reduceMotion && !reduceTransparency && !animated { return }
            guard let path = Self.argument("-ui_debug_ready_path") else { return }
            let payload: [String: Any] = [
                "artworkAtmosphereReady": true, "renderer": renderer.rawValue,
                "shaderPrepared": rendererReady, "shaderFailed": failed.contains(renderer),
                "readiness": readiness.rawValue, "cropMode": cropMode.rawValue,
                "derivativeEdge": derivativeEdge, "preblur": preblur,
                "fixtureID": fixtureID, "controlRequestID": controlRequestID ?? -1, "shaderLibrary": shaderLibraryDigest,
                "lowPower": lowPower, "thermalState": thermalState.rawValue, "effectiveCadence": effectiveCadence,
                "displayScale": displayScale,
                "previewFrame": [previewFrame.minX, previewFrame.minY, previewFrame.width, previewFrame.height],
                "cardFrame": [cardFrame.minX, cardFrame.minY, cardFrame.width, cardFrame.height],
                "imagePreparationMilliseconds": imagePreparationMilliseconds,
                "fixture": fixture.rawValue, "fixtureSHA256": fixtureSHA256 ?? "",
                "fixtureLabel": fixtureLabel ?? "",
                "colors": activePalette.colors.count, "paletteWeights": activePalette.weights,
                "motionRequested": motion, "motionActive": animated, "cadence": cadence,
                "variant": profile?.variant ?? -1, "blur": blurOverride ?? profile?.blur ?? 18,
                "intensity": intensity, "warp": warp, "speed": speed,
                "hasArtwork": image != nil, "fixedPhase": clock.phase, "requestedPhase": requestedPhase, "height": surfaceHeight,
                "preparationMilliseconds": prepareMilliseconds ?? 0
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: .sortedKeys),
               (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil,
               readiness == .ready, !motion || animated {
                publishedRequestID = controlRequestID
                publishedPhase = clock.phase
            }
        }
    }

    /// Polls the control file of a fast-iteration session (lab builds only).
    private func pollControl() async {
        guard let path = Self.argument("-ui_atmosphere_control_path") else { return }
        let url = URL(fileURLWithPath: path)
        while !Task.isCancelled {
            if let data = try? Data(contentsOf: url),
               let request = try? JSONDecoder().decode(Control.self, from: data),
               request.requestID != controlRequestID {
                apply(request)
            } else if controlRequestID != nil, publishedRequestID != controlRequestID ||
                        (!motion && abs(remainder(publishedPhase - requestedPhase, 2 * .pi)) > 1e-9) {
                // Observed on iOS 27.0 simulator: after the final preparation
                // state change the body was not re-evaluated, so neither the
                // screen nor the marker advanced. A fresh mutation from this
                // loop flushes it; publication still happens only from the
                // marker task below, after the view has been updated.
                markerRevision += 1
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    private func apply(_ request: Control) {
        let selected = Renderer(rawValue: request.renderer) ?? renderer
        let p = Self.profile(for: selected)
        if selected != renderer { suppressRendererDefaults = true }
        renderer = selected
        if let path = request.artworkPath { localArtworkPath = path; fixture = .local }
        if let id = request.fixtureID { fixtureID = id }
        if let label = request.fixtureLabel { fixtureLabel = label }
        cropMode = CropMode(rawValue: request.crop ?? "") ?? .cardAware
        let edge = request.edge ?? 0
        derivativeEdge = [16, 32, 64].contains(edge) ? edge : Self.defaultEdge(for: selected)
        preblur = request.preblur ?? false
        intensity = request.intensity ?? p?.intensity ?? 0.85
        warp = request.warp ?? p?.warp ?? 0.24
        speed = request.speed ?? p?.speed ?? 1
        blurOverride = request.blur
        let libraryDigest = request.shaderLibraryPath.flatMap { path in
            (try? Data(contentsOf: URL(fileURLWithPath: path))).map {
                SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined()
            }
        } ?? (request.shaderLibraryPath == nil ? "default" : "unreadable")
        if libraryDigest != shaderLibraryDigest {
            Self.shaderLibrary = request.shaderLibraryPath.map { ShaderLibrary(url: URL(fileURLWithPath: $0)) } ?? .default
            shaderLibraryDigest = libraryDigest
            // Recompile against the new library so a broken shader is reported
            // as shaderFailed instead of silently rendering the old one.
            prepared.removeAll()
            failed.removeAll()
            shaderGeneration += 1
        }
        if let height = request.height, height.isFinite { surfaceHeight = min(720, max(390, height)) }
        let phase = request.phase.map { $0.isFinite ? min(2 * .pi, max(0, $0)) : 0 } ?? 0
        requestedPhase = phase
        clock.seek(phase, at: ArtworkAtmosphereClock.now)
        fixedPhase = phase
        motion = request.motion ?? false
        controlRequestID = request.requestID
        markerRevision += 1
        // onChange handlers for speed/animation run after this update and
        // may re-derive the clock phase; settle a static request afterwards.
        Task { @MainActor in
            await Task.yield()
            guard controlRequestID == request.requestID, !motion, !animated else { return }
            clock.seek(phase, at: ArtworkAtmosphereClock.now)
            fixedPhase = phase
            markerRevision += 1
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(title): \(value.wrappedValue, specifier: "%.2f")").font(.caption)
            Slider(value: value, in: range).accessibilityLabel(title)
        }
    }

    @ViewBuilder private var backdrop: some View {
        if reduceTransparency {
            Color.black
        } else if readiness != .ready || renderer == .legacy {
            AppCardDetailBackdrop(accent: accent)
        } else if animated {
            TimelineView(.animation(minimumInterval: 1 / Double(effectiveCadence))) { _ in
                surface(phase: clock.phase(at: ArtworkAtmosphereClock.now))
            }
        } else {
            surface(phase: clock.phase)
        }
    }

    @ViewBuilder private func surface(phase: Double) -> some View {
        if Self.isRefinedMetal(renderer), let profile, prepared.contains(renderer) {
            GeometryReader { proxy in
                Rectangle().fill(Self.refinedPaletteShader(size: proxy.size, phase: phase,
                    palette: refinedPalette, intensity: intensity, warp: warp, variant: profile.variant))
            }
        } else if Self.isRefinedWarp(renderer), let profile, prepared.contains(renderer),
                  let refinedDerivative, let noise {
            GeometryReader { proxy in
                Image(uiImage: refinedDerivative)
                    .resizable().interpolation(.high)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .blur(radius: preblur ? 0 : (blurOverride ?? profile.blur), opaque: true)
                    .layerEffect(Self.refinedImageShader(size: proxy.size, phase: phase, texture: noise,
                        intensity: intensity, warp: warp, variant: profile.variant),
                        maxSampleOffset: Self.refinedSampleOffset(size: proxy.size, warp: warp, variant: profile.variant))
                    .clipped()
            }
        } else if renderer == .metal && prepared.contains(.metal) {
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
        return shaderLibrary.scanStashArtworkAtmosphere(.float2(size), .float(phase),
            .color(c[0]), .color(c[1]), .color(c[2]),
            .float(w[0]), .float(w[1]), .float(w[2]), .float(intensity), .float(warp))
    }

    static func imageShader(size: CGSize, phase: Double, texture: UIImage,
                            intensity: Double, warp: Double) -> Shader {
        shaderLibrary.scanStashImageAtmosphere(.float2(size), .image(Image(uiImage: texture)),
            .float(phase), .float(intensity), .float(warp))
    }

    static func refinedPaletteShader(size: CGSize, phase: Double, palette: ArtworkAtmospherePalette,
                                     intensity: Double, warp: Double, variant: Double) -> Shader {
        let c = palette.renderColors, w = palette.renderWeights
        var shader = shaderLibrary.scanStashRefinedMetal(.float2(size), .float(phase),
            .color(c[0]), .color(c[1]), .color(c[2]), .float(w[0]), .float(w[1]), .float(w[2]),
            .float(intensity), .float(warp), .float(variant))
        shader.dithersColor = true
        return shader
    }

    static func refinedImageShader(size: CGSize, phase: Double, texture: UIImage,
                                   intensity: Double, warp: Double, variant: Double) -> Shader {
        var shader = shaderLibrary.scanStashRefinedWarp(.float2(size), .image(Image(uiImage: texture)),
            .float(phase), .float(intensity), .float(warp), .float(variant))
        shader.dithersColor = true
        return shader
    }

    // Bloom blends full-region sampling with local displacement. The
    // bound is b*size + (1-b)*warp*size/2, plus one point for clamping.
    static func refinedSampleOffset(size: CGSize, warp: Double, variant: Double) -> CGSize {
        let local = min(0.5, max(0, warp)) / 2
        let blend = variant == 1 ? 0.62 : 0
        let fraction = blend + (1 - blend) * local
        return CGSize(width: size.width * fraction + 1, height: size.height * fraction + 1)
    }

    // Fixture-specific candidates, not a universal game layout parser.
    nonisolated static func normalizedRegion(crop: CropMode, fixtureID: String) -> CGRect {
        let interior = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.66)
        switch crop {
        case .full: return CGRect(x: 0, y: 0, width: 1, height: 1)
        case .interior: return interior
        case .cardAware:
            switch fixtureID {
            case "pokemon-pikachu", "lorcana-elsa": return CGRect(x: 0.06, y: 0.07, width: 0.88, height: 0.72)
            case "magic-starting-town": return CGRect(x: 0.074, y: 0.111, width: 0.85, height: 0.447)
            case "onepiece-zoro": return CGRect(x: 0.08, y: 0.10, width: 0.84, height: 0.56)
            case "yugioh-dark-magician": return CGRect(x: 0.12, y: 0.19, width: 0.76, height: 0.46)
            default: return interior
            }
        }
    }
    static func artworkRegion(_ image: UIImage) -> UIImage? {
        image.cgImage.flatMap { cropImage($0, crop: .interior, fixtureID: "") }.map { UIImage(cgImage: $0) }
    }
    nonisolated static func cropImage(_ source: CGImage, crop: CropMode, fixtureID: String) -> CGImage? {
        let region = normalizedRegion(crop: crop, fixtureID: fixtureID)
        let w = CGFloat(source.width), h = CGFloat(source.height)
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        let rect = CGRect(x: region.minX * w, y: region.minY * h,
                          width: region.width * w, height: region.height * h).integral.intersection(bounds)
        guard !rect.isEmpty else { return nil }
        return source.cropping(to: rect)
    }
    static func smallDerivative(_ image: UIImage, longestEdge: Int = 24) -> UIImage? {
        image.cgImage.flatMap { derivativeImage($0, longestEdge: longestEdge) }.map { UIImage(cgImage: $0) }
    }
    nonisolated static func derivativeImage(_ source: CGImage, longestEdge: Int) -> CGImage? {
        guard source.width > 0, source.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let scale = Double(max(1, min(64, longestEdge))) / Double(max(source.width, source.height))
        let w = max(1, Int((Double(source.width) * scale).rounded()))
        let h = max(1, Int((Double(source.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(source, in: rect)
        return context.makeImage()
    }
    nonisolated static func preblurImage(_ source: CGImage, radius: Double) -> CGImage? {
        let input = CIImage(cgImage: source)
        // Approximation for the 390pt preview; not pixel-equivalent runtime blur.
        let sigma = max(0.1, radius * Double(max(source.width, source.height)) / 390)
        let filtered = input.clampedToExtent().applyingFilter("CIGaussianBlur",
            parameters: [kCIInputRadiusKey: sigma]).cropped(to: input.extent)
        let context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return context.createCGImage(filtered, from: input.extent, format: .RGBA8, colorSpace: space)
    }
    nonisolated static func prepareArtwork(localPath: String?, synthetic: CGImage?,
        fixtureID: String, crop: CropMode, edge: Int, preblur: Bool, blur: Double) -> PreparedArtwork {
        var source = synthetic
        var digest: String?
        if let localPath {
            let url = URL(fileURLWithPath: localPath)
            // Decode the exact bytes whose digest is published; cap input.
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize, size > 0, size <= 8 * 1024 * 1024,
               let data = try? Data(contentsOf: url), data.count == size, !Task.isCancelled,
               let imageSource = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) {
                digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                source = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 768,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary)
            }
        }
        let empty = ArtworkAtmospherePalette(colors: [])
        guard let source, !Task.isCancelled else {
            return .init(image: nil, digest: digest, palette: empty, derivative: nil,
                         refinedPalette: empty, refinedDerivative: nil)
        }
        let palette = ArtworkAtmosphereExtractor.palette(from: source)
        let derivative = derivativeImage(source, longestEdge: 24)
        let region = cropImage(source, crop: crop, fixtureID: fixtureID)
        let refinedPalette = region.map { ArtworkAtmosphereExtractor.palette(from: $0, refined: true) } ?? empty
        let tiny = region.flatMap { derivativeImage($0, longestEdge: edge) }
        let refinedDerivative = preblur ? tiny.flatMap { preblurImage($0, radius: blur) } : tiny
        return .init(image: source, digest: digest, palette: palette, derivative: derivative,
                     refinedPalette: refinedPalette, refinedDerivative: refinedDerivative)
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
