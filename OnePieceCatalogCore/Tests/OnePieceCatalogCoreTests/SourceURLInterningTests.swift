import Foundation
import XCTest
@testable import OnePieceCatalogCore

final class SourceURLInterningTests: XCTestCase {
    private var sorted: JSONEncoder {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return encoder
    }

    private func bundledPayload() throws -> Data {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("TradingCardScanner/OnePieceOwnerCatalog")
        let envelope = try JSONDecoder().decode(OnePieceCatalogReleaseEnvelope.self,
            from: Data(contentsOf: directory.appendingPathComponent("one-piece-owner-catalog.json")))
        return try XCTUnwrap(OnePieceCatalogSignature.decode(envelope.payload))
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data, table: OnePieceSourceURLTable?) throws -> T {
        let decoder = JSONDecoder()
        if let table { decoder.userInfo[OnePieceSourceURLTable.userInfoKey] = table }
        return try decoder.decode(type, from: data)
    }

    func testInternedBundledReleaseIsEqualAndReencodesToTheSignedBytes() throws {
        let payload = try bundledPayload()
        let plain = try decode(OnePieceCatalogRelease.self, payload, table: nil)
        let table = OnePieceSourceURLTable()
        let interned = try decode(OnePieceCatalogRelease.self, payload, table: table)
        XCTAssertEqual(interned, plain)
        // Byte-identical canonical encoding of the signed payload, both ways.
        XCTAssertEqual(try interned.canonicalData(), payload)
        XCTAssertEqual(try plain.canonicalData(), payload)
        XCTAssertEqual(try sorted.encode(interned), try sorted.encode(plain))
        // Each observation's URL is the standard decoding of its own text.
        XCTAssertEqual(interned.observations.count, plain.observations.count)
        for (a, b) in zip(interned.observations, plain.observations) {
            XCTAssertEqual(a.sourceURL, b.sourceURL)
            XCTAssertEqual(a.sourceURL.absoluteString, b.sourceURL.absoluteString)
            XCTAssertNil(a.sourceURL.baseURL)
        }
        let distinct = Set(plain.observations.map(\.sourceURL.absoluteString)).count
        XCTAssertEqual(table.count, distinct)
        XCTAssertLessThan(distinct, plain.observations.count, "The bundled release repeats source URLs")
        print("Observations \(plain.observations.count), distinct source URLs \(distinct)")
    }

    func testEdgeCaseURLTextDecodesExactlyAsTheStandardDecoder() throws {
        let texts = ["https://example.invalid/a?b=1&c=%20d#frag", "https://example.invalid/a?b=1&c=%20d#frag",
                     "HTTPS://Example.invalid/A", "https://example.invalid/A", "relative/path", "https://x.invalid/%E2%9C%93",
                     "https://x.invalid/✓", "mailto:a@b.invalid", "https://x.invalid:8443/p/../q"]
        for text in texts {
            let json = Data(#"{"url":\#(String(data: try JSONEncoder().encode(text), encoding: .utf8)!)}"#.utf8)
            struct Box: Decodable { let url: URL }
            let expected = try JSONDecoder().decode(Box.self, from: json).url
            let observationJSON = try observation(sourceURL: text)
            let plain = try decode(OnePieceSourceObservation.self, observationJSON, table: nil)
            let table = OnePieceSourceURLTable()
            let first = try decode(OnePieceSourceObservation.self, observationJSON, table: table)
            let second = try decode(OnePieceSourceObservation.self, observationJSON, table: table)
            for url in [plain.sourceURL, first.sourceURL, second.sourceURL] {
                XCTAssertEqual(url, expected, text)
                XCTAssertEqual(url.absoluteString, expected.absoluteString, text)
                XCTAssertEqual(url.baseURL, expected.baseURL, text)
            }
            XCTAssertEqual(try sorted.encode(first), try sorted.encode(plain), text)
        }
        // Texts that differ only by case or escaping stay distinct URLs.
        let table = OnePieceSourceURLTable()
        let upper = try decode(OnePieceSourceObservation.self, try observation(sourceURL: "HTTPS://Example.invalid/A"), table: table)
        let lower = try decode(OnePieceSourceObservation.self, try observation(sourceURL: "https://example.invalid/A"), table: table)
        XCTAssertNotEqual(upper.sourceURL.absoluteString, lower.sourceURL.absoluteString)
        XCTAssertEqual(table.count, 2)
    }

    func testInvalidURLTextFailsExactlyAsWithoutTheTable() throws {
        let json = try observation(sourceURL: "")
        XCTAssertThrowsError(try decode(OnePieceSourceObservation.self, json, table: nil))
        XCTAssertThrowsError(try decode(OnePieceSourceObservation.self, json, table: OnePieceSourceURLTable()))
        let missing = try JSONSerialization.data(withJSONObject: {
            var object = try JSONSerialization.jsonObject(with: json) as! [String: Any]
            object["sourceURL"] = nil
            return object
        }())
        XCTAssertThrowsError(try decode(OnePieceSourceObservation.self, missing, table: OnePieceSourceURLTable()))
    }

    func testTheTableIsReleasedWithItsDecodeAndNothingIsGloballyRetained() throws {
        weak var released: OnePieceSourceURLTable?
        var release: OnePieceCatalogRelease?
        try autoreleasepool {
            let table = OnePieceSourceURLTable()
            released = table
            release = try decode(OnePieceCatalogRelease.self, try bundledPayload(), table: table)
        }
        XCTAssertNotNil(release)
        XCTAssertNil(released, "Decoded values must not retain the decode-scoped table")
    }

    private func observation(sourceURL: String) throws -> Data {
        let base = OnePieceSourceObservation(id: "o", alias: .init(provider: "bandai", sourceID: "s"),
            sourceURL: URL(string: "https://placeholder.invalid")!, observedAt: "2026-10-03T00:00:00Z",
            language: "en", payloadSHA256: "00")
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as! [String: Any]
        object["sourceURL"] = sourceURL
        return try JSONSerialization.data(withJSONObject: object)
    }
}
