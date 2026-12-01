import CoreGraphics
import Foundation
import SwiftUI

/// Small, derived presentation values. No image, cache, catalog or storage
/// model is retained by the renderer. This first slice is not wired to detail.
struct ArtworkAtmospherePalette: Equatable, Sendable {
    struct RGB: Equatable, Sendable {
        let red: Double
        let green: Double
        let blue: Double

        var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }

        /// Rec.709 relative luminance in linear sRGB, not encoded RGB.
        static func linear(_ x: Double) -> Double {
            x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }

        static func encoded(_ x: Double) -> Double {
            x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
        }

        var luminance: Double {
            0.2126 * Self.linear(red) + 0.7152 * Self.linear(green) + 0.0722 * Self.linear(blue)
        }

        /// Preserve hue in linear RGB. Lift dark chromatic colors gently,
        /// bound highlights, and cap the peak to avoid out-of-gamut neon.
        var toned: RGB {
            let peak = max(Self.linear(red), Self.linear(green), Self.linear(blue))
            guard luminance > 0, peak > 0 else { return self }
            let target = min(0.12, max(0.045, luminance * 0.6))
            let scale = min(target / luminance, Self.linear(0.72) / peak)
            return .init(red: Self.encoded(Self.linear(red) * scale),
                         green: Self.encoded(Self.linear(green) * scale),
                         blue: Self.encoded(Self.linear(blue) * scale))
        }

        func mixed(with other: RGB, fraction: Double) -> RGB {
            let f = min(1, max(0, fraction))
            func blend(_ a: Double, _ b: Double) -> Double {
                Self.encoded(Self.linear(a) * (1 - f) + Self.linear(b) * f)
            }
            return .init(red: blend(red, other.red), green: blend(green, other.green),
                         blue: blend(blue, other.blue))
        }
    }

    /// Ordered by weighted coverage; at most three distinct hue neighborhoods.
    let colors: [RGB]
    /// Normalized weighted chromatic coverage of retained clusters.
    let weights: [Double]
    init(colors: [RGB], weights: [Double] = []) {
        let selected = Array(colors.prefix(3))
        self.colors = selected
        let supplied = Array(weights.prefix(selected.count))
        let total = supplied.reduce(0, +)
        if supplied.count == selected.count, total > 0, supplied.allSatisfy({ $0.isFinite && $0 >= 0 }) {
            self.weights = supplied.map { $0 / total }
        } else {
            self.weights = selected.map { _ in 1 / Double(selected.count) }
        }
    }
    var isNeutral: Bool { colors.isEmpty }
    var renderWeights: [Double] {
        (0..<3).map { $0 < weights.count ? weights[$0] : 0 }
    }

    /// The renderer has a fixed-size uniform interface. Repeat actual colors
    /// when fewer are available instead of inventing a complementary hue.
    var renderColors: [Color] {
        guard let first = colors.first else { return [.black, .black, .black] }
        return (0..<3).map { index in
            (index < colors.count ? colors[index] : first).toned.color
        }
    }

    /// Mesh uses perceptual interpolation between control points; attenuate
    /// smaller clusters toward the dominant tone using linear sRGB.
    var meshColors: [Color] {
        guard let first = colors.first else { return [.black, .black, .black] }
        return (0..<3).map { index in
            guard index < colors.count else { return first.toned.color }
            let share = weights[index] / max(weights[0], 0.0001)
            return first.toned.mixed(with: colors[index].toned, fraction: sqrt(share)).color
        }
    }
}

enum ArtworkAtmosphereExtractor {
    private static let side = 48
    private static let binCount = 36

    /// The caller supplies an orientation-normalized image. Work is bounded
    /// to a 48-square sRGB sample; the input is not retained.
    static func palette(from image: CGImage, refined: Bool = false) -> ArtworkAtmospherePalette {
        let inset = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            .insetBy(dx: CGFloat(image.width) * 0.08, dy: CGFloat(image.height) * 0.08)
        guard !inset.isEmpty,
              let cropped = image.cropping(to: inset.integral),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            return .init(colors: [])
        }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drew = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress,
                width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
                    CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drew ? palette(premultipliedRGBA: pixels, refined: refined) : .init(colors: [])
    }

    /// Pure test seam. Input is 8-bit premultiplied sRGB RGBA.
    static func palette(premultipliedRGBA pixels: [UInt8], refined: Bool = false) -> ArtworkAtmospherePalette {
        guard pixels.count >= 4, pixels.count.isMultiple(of: 4) else {
            return .init(colors: [])
        }
        struct Bin {
            var weight = 0.0
            var red = 0.0
            var green = 0.0
            var blue = 0.0
        }
        var bins = [Bin](repeating: Bin(), count: binCount)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[i + 3]) / 255
            guard alpha >= 0.5 else { continue }
            let r = min(1, Double(pixels[i]) / 255 / alpha)
            let g = min(1, Double(pixels[i + 1]) / 255 / alpha)
            let b = min(1, Double(pixels[i + 2]) / 255 / alpha)
            let high = max(r, g, b), low = min(r, g, b)
            let delta = high - low
            guard high >= 0.22, delta / high >= (refined ? 0.18 : 0.25) else { continue }
            var hue: Double
            if high == r { hue = (g - b) / delta }
            else if high == g { hue = 2 + (b - r) / delta }
            else { hue = 4 + (r - g) / delta }
            if hue < 0 { hue += 6 }
            let index = min(binCount - 1, Int(hue / 6 * Double(binCount)))
            let weight = delta * alpha
            bins[index].weight += weight
            bins[index].red += r * weight
            bins[index].green += g * weight
            bins[index].blue += b * weight
        }
        let total = bins.reduce(0.0) { $0 + $1.weight }
        // A few saturated letters on a neutral card are not an atmosphere.
        let minimumCoverage = Double(pixels.count / 4) * 0.025
        guard total >= minimumCoverage else { return .init(colors: []) }
        var colors: [ArtworkAtmospherePalette.RGB] = []
        var weights: [Double] = []
        func neighborhood(_ center: Int) -> [Int] {
            (-1...1).map { (center + $0 + binCount) % binCount }
        }
        for _ in 0..<3 {
            var winner = 0
            var best = 0.0
            for center in 0..<binCount {
                let weight = neighborhood(center).reduce(0.0) { $0 + bins[$1].weight }
                if weight > best || (weight == best && bins[center].weight > bins[winner].weight) {
                    winner = center; best = weight
                }
            }
            // Preserve smaller meaningful secondary clusters, but keep the
            // original whole-image neutrality gate for all modes.
            let clusterFloor = refined && !colors.isEmpty ? Double(pixels.count / 4) * 0.008 : minimumCoverage
            guard best >= max(clusterFloor, total * (refined && !colors.isEmpty ? 0.06 : 0.12)) else { break }
            let members = neighborhood(winner)
            colors.append(.init(
                red: members.reduce(0.0) { $0 + bins[$1].red } / best,
                green: members.reduce(0.0) { $0 + bins[$1].green } / best,
                blue: members.reduce(0.0) { $0 + bins[$1].blue } / best
            ))
            weights.append(best)
            // Suppress adjacent hue bins so the next color is distinct.
            let suppression = refined ? 2 : 3
            for offset in -suppression...suppression { bins[(winner + offset + binCount) % binCount] = Bin() }
        }
        return .init(colors: colors, weights: weights)
    }
}


/// Monotonic, analytic clock. The timeline reads it without publishing state
/// each frame. Speed transitions integrate the exponential easing exactly;
/// inactive time never advances phase. Test inputs are explicit seconds.
struct ArtworkAtmosphereClock: Equatable, Sendable {
    private(set) var phase = 0.0
    private var start: Double?
    private var initialSpeed = 0.0
    private var targetSpeed = 0.0
    private static let rate = 3.0
    private static let origin = ContinuousClock().now

    init(phase: Double = 0) {
        self.phase = Self.wrap(phase)
    }

    static var now: Double {
        let c = origin.duration(to: ContinuousClock().now).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }

    func phase(at time: Double) -> Double {
        guard let start else { return phase }
        let t = max(0, time - start)
        let integral = targetSpeed * t + (initialSpeed - targetSpeed) *
            (1 - exp(-Self.rate * t)) / Self.rate
        return Self.wrap(phase + integral)
    }

    mutating func configure(active: Bool, speed: Double, at time: Double) {
        let t = start.map { max(0, time - $0) } ?? 0
        let currentSpeed = start == nil ? 0 :
            targetSpeed + (initialSpeed - targetSpeed) * exp(-Self.rate * t)
        phase = self.phase(at: time)
        start = active ? time : nil
        initialSpeed = active ? currentSpeed : 0
        targetSpeed = active ? max(0, speed) / 5 : 0
    }

    mutating func seek(_ value: Double, at time: Double) {
        phase = Self.wrap(value)
        if start != nil { start = time }
    }

    private static func wrap(_ x: Double) -> Double {
        let remainder = x.truncatingRemainder(dividingBy: 2 * .pi)
        return remainder < 0 ? remainder + 2 * .pi : remainder
    }
}

struct ArtworkAtmosphereMotionPolicy: Equatable {
    let visible: Bool
    let requested: Bool
    let sceneActive: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let rendererReady: Bool

    var animates: Bool {
        visible && requested && sceneActive && !reduceMotion && !reduceTransparency && rendererReady
    }
}

/// Explicit terminal outcomes prevent indefinite preparation.
enum ArtworkAtmosphereReadiness: String, Equatable {
    case preparing, ready, noArtwork, derivativeUnavailable, neutral, shaderFailed
    static func resolve(fixtureReady: Bool, hasArtwork: Bool, needsDerivative: Bool,
                        hasDerivative: Bool, neutral: Bool, needsShader: Bool,
                        shaderPrepared: Bool, shaderFailed: Bool) -> Self {
        guard fixtureReady else { return .preparing }
        guard hasArtwork else { return .noArtwork }
        if needsDerivative && !hasDerivative { return .derivativeUnavailable }
        if shaderFailed { return .shaderFailed }
        if neutral { return .neutral }
        if needsShader && !shaderPrepared { return .preparing }
        return .ready
    }
}
enum ArtworkAtmospherePowerPolicy {
    static func allowsMotion(lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Bool {
        guard !lowPower else { return false }
        switch thermal {
        case .nominal, .fair: return true
        case .serious, .critical: return false
        @unknown default: return false
        }
    }
    static func cadence(requested: Int, thermal: ProcessInfo.ThermalState) -> Int {
        let valid = [15, 30, 60].contains(requested) ? requested : 30
        return thermal == .nominal ? valid : min(15, valid)
    }
}
