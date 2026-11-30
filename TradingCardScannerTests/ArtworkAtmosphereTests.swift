import XCTest
import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import TradingCardScanner

final class ArtworkAtmosphereTests: XCTestCase {
    private func repeatedPixel(_ rgba: [UInt8], count: Int) -> [UInt8] {
        Array(repeating: rgba, count: count).flatMap { $0 }
    }

    func testNeutralAndMalformedInputs() {
        XCTAssertTrue(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: []).isNeutral)
        XCTAssertTrue(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: [255, 0, 0]).isNeutral)
        let gray = repeatedPixel([128, 128, 128, 255], count: 100)
        XCTAssertTrue(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: gray).isNeutral)
        let transparent = repeatedPixel([0, 0, 0, 0], count: 100)
        XCTAssertTrue(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: transparent).isNeutral)
    }

    func testThreeDistinctHuesAndDeterminism() {
        let pixels = repeatedPixel([255, 0, 0, 255], count: 50)
            + repeatedPixel([0, 255, 0, 255], count: 30)
            + repeatedPixel([0, 0, 255, 255], count: 20)
        let palette = ArtworkAtmosphereExtractor.palette(premultipliedRGBA: pixels)
        let expectedColors: [ArtworkAtmospherePalette.RGB] = [
            .init(red: 1, green: 0, blue: 0),
            .init(red: 0, green: 1, blue: 0),
            .init(red: 0, green: 0, blue: 1)
        ]
        XCTAssertEqual(palette.colors, expectedColors)
        XCTAssertEqual(palette, ArtworkAtmosphereExtractor.palette(premultipliedRGBA: pixels))
        XCTAssertEqual(palette.weights.count, 3)
        for (actual, expected) in zip(palette.weights, [0.5, 0.3, 0.2]) {
            XCTAssertEqual(actual, expected, accuracy: 0.0001)
        }
    }

    func testTinyColoredMarkDoesNotTintNeutralCard() {
        let pixels = repeatedPixel([120, 120, 120, 255], count: 99)
            + [255, 0, 0, 255]
        XCTAssertTrue(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: pixels).isNeutral)
    }

    func testRedHueWraparoundAndPremultipliedAlpha() {
        let pixels = repeatedPixel([128, 0, 4, 128], count: 50)
            + repeatedPixel([128, 4, 0, 128], count: 50)
        let palette = ArtworkAtmosphereExtractor.palette(premultipliedRGBA: pixels)
        XCTAssertEqual(palette.colors.count, 1)
        guard let red = palette.colors.first else { return }
        XCTAssertEqual(red.red, 1, accuracy: 0.001)
        XCTAssertEqual(red.green, red.blue, accuracy: 0.001)
    }
}


extension ArtworkAtmosphereTests {
    @MainActor
    func testActualCGImageSamplingAndBorderRejection() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100), format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 8, y: 8, width: 60, height: 84))
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 68, y: 8, width: 24, height: 84))
        }
        let palette = ArtworkAtmosphereExtractor.palette(from: try XCTUnwrap(image.cgImage))
        XCTAssertEqual(palette.colors.count, 2)
        let red = try XCTUnwrap(palette.colors.first)
        XCTAssertGreaterThan(red.red, red.blue)
        XCTAssertEqual(palette.weights.count, 2)
        if let first = palette.weights.first, let second = palette.weights.dropFirst().first {
            XCTAssertGreaterThan(first, second)
        }
    }

    func testRefinementRetainsSecondaryColorWithoutTintingNeutralCard() {
        let pixels = repeatedPixel([255, 0, 0, 255], count: 90)
            + repeatedPixel([0, 0, 255, 255], count: 10)
        XCTAssertEqual(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: pixels).colors.count, 1)
        let refined = ArtworkAtmosphereExtractor.palette(premultipliedRGBA: pixels, refined: true)
        XCTAssertEqual(refined.colors.count, 2)
        XCTAssertEqual(refined.weights.last ?? 0, 0.1, accuracy: 0.0001)
        let tinyMark = repeatedPixel([120, 120, 120, 255], count: 99) + [255, 0, 0, 255]
        XCTAssertTrue(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: tinyMark, refined: true).isNeutral)
    }

    func testToneMappingLiftsDarkColorAndBoundsBrightColor() {
        let dark = ArtworkAtmospherePalette.RGB(red: 0.28, green: 0.10, blue: 0.05)
        XCTAssertGreaterThan(dark.toned.luminance, dark.luminance)
        let bright = ArtworkAtmospherePalette.RGB(red: 1, green: 1, blue: 0)
        XCTAssertLessThanOrEqual(bright.toned.luminance, 0.120001)
        XCTAssertLessThanOrEqual(bright.toned.red, 0.720001)
    }

    func testClockPausesAndResumesWithoutSuspendedTime() {
        var clock = ArtworkAtmosphereClock()
        clock.configure(active: true, speed: 1, at: 0)
        let before = clock.phase(at: 2)
        XCTAssertGreaterThan(before, 0)
        clock.configure(active: false, speed: 1, at: 2)
        XCTAssertEqual(clock.phase(at: 100), before, accuracy: 0.000001)
        clock.seek(1.25, at: 100)
        clock.configure(active: true, speed: 1, at: 100)
        XCTAssertEqual(clock.phase(at: 100), 1.25, accuracy: 0.000001)
        XCTAssertGreaterThan(clock.phase(at: 101), 1.25)
        clock.seek(2 * .pi - 0.01, at: 101)
        XCTAssertLessThan(clock.phase(at: 102), 2 * .pi)
        XCTAssertGreaterThanOrEqual(clock.phase(at: 102), 0)
    }

    func testSpeedChangePreservesPhaseAndEases() {
        var clock = ArtworkAtmosphereClock()
        clock.configure(active: true, speed: 1, at: 0)
        let before = clock.phase(at: 2)
        clock.configure(active: true, speed: 2, at: 2)
        XCTAssertEqual(clock.phase(at: 2), before, accuracy: 0.000001)
        let delta = clock.phase(at: 2.01) - before
        XCTAssertGreaterThan(delta, 0)
        XCTAssertLessThan(delta, 0.003)
    }

    func testTerminalReadinessAndPowerPolicy() {
        func state(_ fixture: Bool = true, _ art: Bool = true, _ derivative: Bool = true,
                   _ neutral: Bool = false, _ prepared: Bool = true, _ failed: Bool = false) -> ArtworkAtmosphereReadiness {
            .resolve(fixtureReady: fixture, hasArtwork: art, needsDerivative: true,
                hasDerivative: derivative, neutral: neutral, needsShader: true,
                shaderPrepared: prepared, shaderFailed: failed)
        }
        XCTAssertEqual(state(false), .preparing)
        XCTAssertEqual(state(true, false), .noArtwork)
        XCTAssertEqual(state(true, true, false), .derivativeUnavailable)
        XCTAssertEqual(state(true, true, true, true), .neutral)
        XCTAssertEqual(state(true, true, true, false, false), .preparing)
        XCTAssertEqual(state(true, true, true, false, false, true), .shaderFailed)
        XCTAssertEqual(state(), .ready)
        XCTAssertTrue(ArtworkAtmospherePowerPolicy.allowsMotion(lowPower: false, thermal: .nominal))
        XCTAssertTrue(ArtworkAtmospherePowerPolicy.allowsMotion(lowPower: false, thermal: .fair))
        XCTAssertFalse(ArtworkAtmospherePowerPolicy.allowsMotion(lowPower: true, thermal: .nominal))
        XCTAssertFalse(ArtworkAtmospherePowerPolicy.allowsMotion(lowPower: false, thermal: .serious))
        XCTAssertFalse(ArtworkAtmospherePowerPolicy.allowsMotion(lowPower: false, thermal: .critical))
        XCTAssertEqual(ArtworkAtmospherePowerPolicy.cadence(requested: 60, thermal: .fair), 15)
        XCTAssertEqual(ArtworkAtmospherePowerPolicy.cadence(requested: 30, thermal: .nominal), 30)
    }

    func testMotionPolicyRequiresAllConditions() {
        for mask in 0..<64 {
            let policy = ArtworkAtmosphereMotionPolicy(visible: mask & 1 != 0,
                requested: mask & 2 != 0, sceneActive: mask & 4 != 0,
                reduceMotion: mask & 8 != 0, reduceTransparency: mask & 16 != 0,
                rendererReady: mask & 32 != 0)
            XCTAssertEqual(policy.animates, mask == 39)
        }
    }

#if DEBUG || ARTWORK_ATMOSPHERE_LAB
    @MainActor
    func testLocalThumbnailNormalizesEXIFOrientation() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let input = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 40), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(input.cgImage),
                                   [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let thumbnail = try XCTUnwrap(ArtworkAtmosphereLab.loadLocalImage(at: url))
        XCTAssertEqual(thumbnail.imageOrientation, .up)
        XCTAssertEqual(thumbnail.size, CGSize(width: 40, height: 80))
    }

    @MainActor
    func testRefinedProfilesAndShaderPreparation() async throws {
        let input = try XCTUnwrap(ArtworkAtmosphereLab.Fixture.warm.image())
        let region = try XCTUnwrap(ArtworkAtmosphereLab.artworkRegion(input))
        XCTAssertLessThan(region.size.width, input.size.width)
        XCTAssertLessThan(region.size.height, input.size.height)
        let derivative = try XCTUnwrap(ArtworkAtmosphereLab.smallDerivative(region, longestEdge: 16))
        XCTAssertLessThanOrEqual(max(derivative.size.width, derivative.size.height), 16)
        for edge in [16, 32, 64] {
            let tiny = try XCTUnwrap(ArtworkAtmosphereLab.smallDerivative(region, longestEdge: edge))
            XCTAssertEqual(max(tiny.size.width, tiny.size.height), CGFloat(edge))
            let blurred = try XCTUnwrap(ArtworkAtmosphereLab.preblurImage(try XCTUnwrap(tiny.cgImage), radius: 30))
            XCTAssertEqual(blurred.width, Int(tiny.size.width))
            XCTAssertEqual(blurred.height, Int(tiny.size.height))
        }
        let full = ArtworkAtmosphereLab.normalizedRegion(crop: .full, fixtureID: "magic-starting-town")
        let card = ArtworkAtmosphereLab.normalizedRegion(crop: .cardAware, fixtureID: "magic-starting-town")
        XCTAssertTrue(full.contains(card))
        XCTAssertNotEqual(card, ArtworkAtmosphereLab.normalizedRegion(crop: .interior, fixtureID: "magic-starting-town"))
        let bounds = ArtworkAtmosphereLab.refinedSampleOffset(size: CGSize(width: 320, height: 390), warp: 0.22, variant: 1)
        XCTAssertGreaterThan(bounds.width, 320 * 0.62)
        XCTAssertLessThan(bounds.width, 320)
        let noise = try XCTUnwrap(ArtworkAtmosphereLab.noiseImage())
        let palette = ArtworkAtmosphereExtractor.palette(from: try XCTUnwrap(region.cgImage), refined: true)
        let size = CGSize(width: 320, height: 390)
        let renderers = ArtworkAtmosphereLab.Renderer.allCases.filter { ArtworkAtmosphereLab.profile(for: $0) != nil }
        XCTAssertEqual(renderers.count, 6)
        for renderer in renderers {
            let p = try XCTUnwrap(ArtworkAtmosphereLab.profile(for: renderer))
            XCTAssertLessThan(p.warp, 0.24)
            XCTAssertLessThan(p.speed, 1)
            if ArtworkAtmosphereLab.isRefinedWarp(renderer) {
                XCTAssertGreaterThan(p.blur, 18)
                try await ArtworkAtmosphereLab.refinedImageShader(size: size, phase: 1, texture: noise,
                    intensity: p.intensity, warp: p.warp, variant: p.variant).compile(as: .layerEffect)
            } else {
                try await ArtworkAtmosphereLab.refinedPaletteShader(size: size, phase: 1, palette: palette,
                    intensity: p.intensity, warp: p.warp, variant: p.variant).compile(as: .shapeStyle)
            }
        }
    }

    @MainActor
    func testBoundedTextureAndShaderPreparation() async throws {
        let image = try XCTUnwrap(ArtworkAtmosphereLab.Fixture.warm.image())
        let derivative = try XCTUnwrap(ArtworkAtmosphereLab.smallDerivative(image))
        XCTAssertLessThanOrEqual(max(derivative.size.width, derivative.size.height), 24)
        let noise = try XCTUnwrap(ArtworkAtmosphereLab.noiseImage())
        XCTAssertEqual(noise.size, CGSize(width: 128, height: 128))
        let palette = ArtworkAtmosphereExtractor.palette(from: try XCTUnwrap(image.cgImage))
        let size = CGSize(width: 320, height: 390)
        try await ArtworkAtmosphereLab.paletteShader(size: size, phase: 0, palette: palette,
            intensity: 1, warp: 0.24).compile(as: .shapeStyle)
        try await ArtworkAtmosphereLab.imageShader(size: size, phase: 0, texture: noise,
            intensity: 1, warp: 0.24).compile(as: .layerEffect)
    }

    func testSessionControlDecodingAndPerCardPreparation() throws {
        let minimal = try JSONDecoder().decode(ArtworkAtmosphereLab.Control.self,
            from: Data(#"{"requestID": 3, "renderer": "imageWarpBloom"}"#.utf8))
        XCTAssertEqual(minimal.requestID, 3)
        XCTAssertNil(minimal.phase)
        XCTAssertNil(minimal.intensity)
        let full = try JSONDecoder().decode(ArtworkAtmosphereLab.Control.self, from: Data(#"""
            {"requestID": 4, "renderer": "metalDepth", "phase": 3.14, "edge": 16, "crop": "full",
             "preblur": true, "motion": true, "artworkPath": "/a.png", "fixtureID": "x", "warp": 0.3}
            """#.utf8))
        XCTAssertEqual(full.edge, 16)
        XCTAssertEqual(full.warp, 0.3)
        // Switching cards in one session must invalidate prepared artwork.
        let a = ArtworkAtmosphereLab.PreparationKey(fixture: .local, crop: .cardAware, edge: 64,
            preblur: false, renderer: .imageWarpBloom, source: "/a.png|pokemon-pikachu")
        let b = ArtworkAtmosphereLab.PreparationKey(fixture: .local, crop: .cardAware, edge: 64,
            preblur: false, renderer: .imageWarpBloom, source: "/b.jpg|yugioh-dark-magician")
        XCTAssertNotEqual(a, b)
    }
#endif
}

/// Production card-detail Bloom: derivative bounds, fallbacks and the flag.
final class ArtworkBloomBackdropTests: XCTestCase {
    private func solidImage(width: Int, height: Int) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.8, green: 0.2, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    func testDerivativeIsTinyAndCroppedToTheArtworkInterior() throws {
        // A 128 px sample, the size ArtworkAccentStore already decodes.
        let derivative = try XCTUnwrap(ArtworkBloomArtworkStore.make(from: try solidImage(width: 91, height: 128)))
        XCTAssertEqual(max(derivative.width, derivative.height), ArtworkBloomArtworkStore.longestEdge)
        // The interior crop of a 91 × 128 card front is 76 × 84 px.
        XCTAssertEqual(derivative.height, 64)
        XCTAssertEqual(derivative.width, 58)
        XCTAssertLessThanOrEqual(derivative.width * derivative.height * 4, 64 * 64 * 4)
    }

    func testMissingArtworkHasNoDerivative() async {
        let derivative = await ArtworkBloomArtworkStore.derivative(localFilename: nil, remoteURL: nil)
        XCTAssertNil(derivative)
        let empty = await ArtworkBloomArtworkStore.derivative(localFilename: "", remoteURL: nil)
        XCTAssertNil(empty)
    }

    @MainActor
    func testShaderCompilesAndNoiseIsAvailable() async {
        XCTAssertNotNil(ArtworkBloomShader.noise)
        let ready = await ArtworkBloomShader.prepare()
        XCTAssertTrue(ready)
    }

    func testDevelopmentFlagCanBeSwitchedOffForComparison() {
        let defaults = UserDefaults.standard
        let key = ArtworkBloomFeature.defaultsKey
        let previous = defaults.object(forKey: key)
        defer { defaults.set(previous, forKey: key) }
        defaults.removeObject(forKey: key)
        #if DEBUG
        XCTAssertTrue(ArtworkBloomFeature.isEnabled)
        #endif
        defaults.set(false, forKey: key)
        XCTAssertFalse(ArtworkBloomFeature.isEnabled)
    }

    func testBlurScalesWithTheRenderedSurface() {
        XCTAssertEqual(ArtworkBloomBackdrop.blurRadius(for: CGSize(width: 370, height: 390)), 30, accuracy: 0.001)
        XCTAssertEqual(ArtworkBloomBackdrop.blurRadius(for: CGSize(width: 740, height: 780)), 60, accuracy: 0.001)
        XCTAssertLessThan(ArtworkBloomBackdrop.fadeStart, ArtworkBloomBackdrop.fadeEnd)
        XCTAssertLessThanOrEqual(ArtworkBloomBackdrop.fadeEnd, 1)
    }
}
