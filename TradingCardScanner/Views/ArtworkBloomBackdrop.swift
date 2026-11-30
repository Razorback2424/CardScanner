import CoreGraphics
import SwiftUI
import UIKit

/// The animated "Bloom" card-detail background is still being evaluated on
/// physical devices. DEBUG builds show it by default; the optimized on-device
/// `ReleaseLocal` configuration shows it only when also built with
/// `ARTWORK_BLOOM_LOCAL_BETA`, which additionally requires local-only signing
/// so a distributed build can never enable it. Either can be switched off for
/// comparison with the launch argument `-ArtworkBloomBackdrop NO`.
/// There is deliberately no user-facing setting.
enum ArtworkBloomFeature {
    static let defaultsKey = "ArtworkBloomBackdrop"

    static var isEnabled: Bool {
        #if DEBUG || (ARTWORK_BLOOM_LOCAL_BETA && LOCAL_ONLY_SIGNING)
        let defaults = UserDefaults.standard
        return defaults.object(forKey: defaultsKey) == nil || defaults.bool(forKey: defaultsKey)
        #else
        return false
        #endif
    }
}

/// A tiny derivative of the card artwork (at most 64 px on its longest edge)
/// made from the same 128 px sample `ArtworkAccentStore` decodes, so the
/// effect never downloads or retains a full-size image of its own.
enum ArtworkBloomArtworkStore {
    static let sourcePixelDimension = 128
    static let longestEdge = 64
    /// Standard artwork interior: skips the card edge, frame and most rules
    /// text without game-specific layout knowledge.
    static let artworkRegion = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.66)

    private final class Box: NSObject {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 48
        return cache
    }()

    static func derivative(localFilename: String?, remoteURL: URL?) async -> CGImage? {
        guard ArtworkBloomFeature.isEnabled else { return nil }
        let local = localFilename?.isEmpty == false ? localFilename : nil
        let keys = [local.map { "local:\($0)" }, remoteURL.map { "remote:\($0.absoluteString)" }].compactMap { $0 }
        for key in keys {
            if let cached = cache.object(forKey: key as NSString) { return cached.image }
        }
        var source: UIImage?
        var sourceKey: String?
        if let local {
            source = await Task.detached(priority: .utility) {
                CollectionArtworkStore.image(filename: local, maximumPixelDimension: sourcePixelDimension)
            }.value
            sourceKey = source == nil ? nil : "local:\(local)"
        }
        if source == nil, let remoteURL {
            source = try? await CatalogImageCache.shared.image(for: remoteURL, targetPixelSize: sourcePixelDimension)
            sourceKey = source == nil ? nil : "remote:\(remoteURL.absoluteString)"
        }
        guard !Task.isCancelled, let cgImage = source?.cgImage, let sourceKey else { return nil }
        let derivative = await Task.detached(priority: .utility) { make(from: cgImage) }.value
        if let derivative {
            cache.setObject(Box(derivative), forKey: sourceKey as NSString)
        }
        return derivative
    }

    nonisolated static func make(from source: CGImage) -> CGImage? {
        let width = CGFloat(source.width), height = CGFloat(source.height)
        let crop = CGRect(x: artworkRegion.minX * width, y: artworkRegion.minY * height,
                          width: artworkRegion.width * width, height: artworkRegion.height * height)
            .integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !crop.isEmpty, let region = source.cropping(to: crop),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let scale = Double(longestEdge) / Double(max(region.width, region.height))
        let w = max(1, Int((Double(region.width) * scale).rounded()))
        let h = max(1, Int((Double(region.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(region, in: rect)
        return context.makeImage()
    }
}

/// Compiles the Bloom shader once per process; a failure keeps every detail
/// screen on the legacy backdrop for the rest of the session.
@MainActor
enum ArtworkBloomShader {
    private enum State { case unknown, ready, failed }
    private static var state = State.unknown

    /// Repeating, deterministic two-channel smooth noise, 128² RGBA8 (64 KB),
    /// seamless at its edges. Built once, on first use.
    static let noise: Image? = {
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
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                                                           | CGBitmapInfo.byteOrder32Big.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { return nil }
        return Image(decorative: image, scale: 1)
    }()

    static func prepare() async -> Bool {
        switch state {
        case .ready: return true
        case .failed: return false
        case .unknown: break
        }
        guard let noise else { state = .failed; return false }
        do {
            try await shader(size: CGSize(width: 390, height: 700), phase: 0, noise: noise)
                .compile(as: .layerEffect)
            state = .ready
        } catch {
            state = .failed
        }
        return state == .ready
    }

    static func shader(size: CGSize, phase: Double, noise: Image) -> Shader {
        var shader = ShaderLibrary.scanStashArtworkBloom(
            .float2(size), .image(noise), .float(phase), .float(ArtworkBloomBackdrop.intensity),
            .float(ArtworkBloomBackdrop.fadeStart), .float(ArtworkBloomBackdrop.fadeEnd),
            .float(ArtworkBloomBackdrop.lightY))
        shader.dithersColor = true
        return shader
    }
}

/// Card-detail background: the legacy accent wash, with the animated Bloom
/// faded in over it once the artwork derivative and shader are ready. Any
/// missing piece (feature off, no artwork, shader failure, Reduce
/// Transparency) leaves the legacy backdrop exactly as before.
struct ArtworkBloomBackdrop: View {
    let accent: ArtworkAccent?
    let artwork: CGImage?

    // Selected lab configuration ("B2 depth-lit" Bloom).
    nonisolated static let intensity = 0.94
    nonisolated static let speed = 0.85
    /// Share of the screen the surface covers; below it is plain black.
    nonisolated static let extent = 0.78
    /// In surface coordinates: fully black from `fadeEnd`, beneath the card.
    nonisolated static let fadeStart = 0.46
    nonisolated static let fadeEnd = 0.96
    nonisolated static let lightY = 0.46
    /// Fraction of the surface's point size the field is rendered at.
    nonisolated static let renderScale: CGFloat = 1.0 / 3.0
    /// The lab tuned a 30 pt blur on a 370 × 390 pt surface; keep the same
    /// blur relative to the surface so the colour field reads the same.
    static func blurRadius(for size: CGSize) -> CGFloat {
        30 * sqrt(max(1, size.width * size.height) / (370 * 390))
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @State private var shaderReady = false
    @State private var visible = false
    @State private var clock = ArtworkAtmosphereClock()
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermalState = ProcessInfo.processInfo.thermalState

    private var showsBloom: Bool {
        ArtworkBloomFeature.isEnabled && !reduceTransparency && artwork != nil && shaderReady
    }

    private var animates: Bool {
        ArtworkAtmosphereMotionPolicy(
            visible: visible, requested: true, sceneActive: scenePhase == .active,
            reduceMotion: reduceMotion, reduceTransparency: reduceTransparency,
            rendererReady: showsBloom && ArtworkAtmospherePowerPolicy.allowsMotion(lowPower: lowPower, thermal: thermalState)
        ).animates
    }

    var body: some View {
        ZStack {
            AppCardDetailBackdrop(accent: accent)
            if showsBloom, let artwork, let noise = ArtworkBloomShader.noise {
                bloom(artwork, noise: noise)
                    .id(ObjectIdentifier(artwork))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.6), value: showsBloom)
        .animation(.easeInOut(duration: 0.45), value: artwork.map(ObjectIdentifier.init))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onAppear { visible = true; refreshPower() }
        .onDisappear { visible = false }
        .task {
            guard ArtworkBloomFeature.isEnabled else { return }
            shaderReady = await ArtworkBloomShader.prepare()
        }
        .onChange(of: animates, initial: true) { _, active in
            clock.configure(active: active, speed: Self.speed, at: ArtworkAtmosphereClock.now)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main)) { _ in refreshPower() }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: RunLoop.main)) { _ in refreshPower() }
    }

    private func refreshPower() {
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermalState = ProcessInfo.processInfo.thermalState
    }

    private func bloom(_ artwork: CGImage, noise: Image) -> some View {
        GeometryReader { proxy in
            let surface = CGSize(width: proxy.size.width, height: (proxy.size.height * Self.extent).rounded())
            let cadence = ArtworkAtmospherePowerPolicy.cadence(requested: 30, thermal: thermalState)
            // The field is a heavily blurred 64 px image, so it is rendered at
            // a fraction of the surface size and scaled up: indistinguishable,
            // with far smaller offscreen buffers and GPU fill per frame.
            let render = CGSize(width: (surface.width * Self.renderScale).rounded(),
                                height: (surface.height * Self.renderScale).rounded())
            TimelineView(.animation(minimumInterval: 1 / Double(cadence), paused: !animates)) { _ in
                Image(decorative: artwork, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: render.width, height: render.height)
                    .blur(radius: Self.blurRadius(for: render), opaque: true)
                    .layerEffect(
                        ArtworkBloomShader.shader(size: render, phase: clock.phase(at: ArtworkAtmosphereClock.now),
                                                  noise: noise),
                        // Samples are clamped inside the surface in the shader.
                        maxSampleOffset: render
                    )
                    .clipped()
                    .scaleEffect(x: surface.width / render.width, y: surface.height / render.height,
                                 anchor: .topLeading)
                    // scaleEffect leaves layout at the small size; pin it to
                    // the top-leading corner it scales from.
                    .frame(width: surface.width, height: surface.height, alignment: .topLeading)
            }
            .frame(width: surface.width, height: surface.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Color.black)
    }
}
