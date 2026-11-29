import XCTest
@testable import TradingCardScanner

final class ArtworkAtmosphereTests: XCTestCase {
    func testNeutralAndMalformedInputs() {
        XCTAssertTrue(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: []).isNeutral)
        XCTAssertTrue(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: [255, 0, 0]).isNeutral)
        let gray = Array(repeating: [UInt8(128), 128, 128, 255], count: 100).flatMap { $0 }
        XCTAssertTrue(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: gray).isNeutral)
        let transparent = Array(repeating: [UInt8(0), 0, 0, 0], count: 100).flatMap { $0 }
        XCTAssertTrue(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: transparent).isNeutral)
    }

    func testThreeDistinctHuesAndDeterminism() {
        let pixels = Array(repeating: [UInt8(255), 0, 0, 255], count: 50).flatMap { $0 }
            + Array(repeating: [UInt8(0), 255, 0, 255], count: 30).flatMap { $0 }
            + Array(repeating: [UInt8(0), 0, 255, 255], count: 20).flatMap { $0 }
        let palette = ArtworkAtmosphereExtractor.palette(premultipliedRGBA: pixels)
        XCTAssertEqual(palette.colors, [
            .init(red: 1, green: 0, blue: 0),
            .init(red: 0, green: 1, blue: 0),
            .init(red: 0, green: 0, blue: 1)
        ])
        XCTAssertEqual(palette, ArtworkAtmosphereExtractor.palette(premultipliedRGBA: pixels))
    }

    func testTinyColoredMarkDoesNotTintNeutralCard() {
        let pixels = Array(repeating: [UInt8(120), 120, 120, 255], count: 99).flatMap { $0 }
            + [255, 0, 0, 255]
        XCTAssertTrue(ArtworkAtmosphereExtractor.palette(premultipliedRGBA: pixels).isNeutral)
    }

    func testRedHueWraparoundAndPremultipliedAlpha() {
        let pixels = Array(repeating: [UInt8(128), 0, 4, 128], count: 50).flatMap { $0 }
            + Array(repeating: [UInt8(128), 4, 0, 128], count: 50).flatMap { $0 }
        let palette = ArtworkAtmosphereExtractor.palette(premultipliedRGBA: pixels)
        XCTAssertEqual(palette.colors.count, 1)
        guard let red = palette.colors.first else { return }
        XCTAssertEqual(red.red, 1, accuracy: 0.001)
        XCTAssertEqual(red.green, red.blue, accuracy: 0.001)
    }
}
