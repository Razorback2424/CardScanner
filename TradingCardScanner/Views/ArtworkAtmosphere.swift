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

        /// Scale down bright colors without shifting their relative hue.
        var atmosphereColor: Color {
            let peak = max(red, green, blue)
            let scale = peak > 0 ? min(1, 0.48 / peak) : 1
            return Color(.sRGB, red: red * scale, green: green * scale, blue: blue * scale)
        }
    }

    /// Ordered by weighted coverage; at most three distinct hue neighborhoods.
    let colors: [RGB]
    var isNeutral: Bool { colors.isEmpty }

    /// The renderer has a fixed-size uniform interface. Repeat actual colors
    /// when fewer are available instead of inventing a complementary hue.
    var renderColors: [Color] {
        guard let first = colors.first else { return [.black, .black, .black] }
        return (0..<3).map { index in
            (index < colors.count ? colors[index] : first).atmosphereColor
        }
    }
}

enum ArtworkAtmosphereExtractor {
    private static let side = 48
    private static let binCount = 36

    /// The caller supplies an orientation-normalized image. Work is bounded
    /// to a 48-square sRGB sample; the input is not retained.
    static func palette(from image: CGImage) -> ArtworkAtmospherePalette {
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
        return drew ? palette(premultipliedRGBA: pixels) : .init(colors: [])
    }

    /// Pure test seam. Input is 8-bit premultiplied sRGB RGBA.
    static func palette(premultipliedRGBA pixels: [UInt8]) -> ArtworkAtmospherePalette {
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
            guard high >= 0.22, delta / high >= 0.25 else { continue }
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
        func neighborhood(_ center: Int) -> [Int] {
            (-1...1).map { (center + $0 + binCount) % binCount }
        }
        for _ in 0..<3 {
            var winner = 0
            var best = 0.0
            for center in 0..<binCount {
                let weight = neighborhood(center).reduce(0.0) { $0 + bins[$1].weight }
                if weight > best { winner = center; best = weight }
            }
            guard best >= max(minimumCoverage, total * 0.12) else { break }
            let members = neighborhood(winner)
            colors.append(.init(
                red: members.reduce(0.0) { $0 + bins[$1].red } / best,
                green: members.reduce(0.0) { $0 + bins[$1].green } / best,
                blue: members.reduce(0.0) { $0 + bins[$1].blue } / best
            ))
            // Suppress adjacent hue bins so the next color is distinct.
            for offset in -3...3 { bins[(winner + offset + binCount) % binCount] = Bin() }
        }
        return .init(colors: colors)
    }
}
