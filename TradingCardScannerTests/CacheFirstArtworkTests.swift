import SwiftUI
import UIKit
import XCTest
@testable import TradingCardScanner

/// Records every network fetch. Each URL either answers at once, waits for
/// the test to release it, or fails as if the device were offline.
private actor ArtworkNetwork {
    enum Response { case image(UIImage), offline, held }
    private var responses: [URL: Response]
    private(set) var requested: [URL] = []
    private var held: [URL: CheckedContinuation<UIImage, Error>] = [:]

    init(_ responses: [URL: Response] = [:]) { self.responses = responses }

    func fetch(_ url: URL) async throws -> UIImage {
        requested.append(url)
        switch responses[url] ?? .offline {
        case let .image(image): return image
        case .offline: throw URLError(.notConnectedToInternet)
        case .held: return try await withCheckedThrowingContinuation { held[url] = $0 }
        }
    }

    func release(_ url: URL, with image: UIImage) {
        held.removeValue(forKey: url)?.resume(returning: image)
    }

    func cancel(_ url: URL) {
        held.removeValue(forKey: url)?.resume(throwing: CancellationError())
    }

    func isHolding(_ url: URL) -> Bool { held[url] != nil }
}

/// The device's caches: a fixed set of URLs already stored.
private final class DeviceArtwork: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL: UIImage]
    private var lookups: [URL] = []

    init(_ stored: [URL: UIImage] = [:]) { self.stored = stored }

    func lookup(_ url: URL) -> UIImage? {
        lock.lock(); defer { lock.unlock() }
        lookups.append(url)
        return stored[url]
    }

    var lookedUp: [URL] { lock.lock(); defer { lock.unlock() }; return lookups }
}

@MainActor
final class CacheFirstArtworkTests: XCTestCase {
    private let full = URL(string: "https://images.example.com/card/full.png")!
    private let thumbnail = URL(string: "https://images.example.com/card/small.png")!

    private func artwork(pixels: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: pixels * 5 / 7, height: pixels), format: format)
            .image { context in
                UIColor.blue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
            }
    }

    private func loader(network: ArtworkNetwork, device: DeviceArtwork) -> CatalogImageLoader {
        CatalogImageLoader(
            fetch: { url, _ in try await network.fetch(url) },
            cachedLookup: { url, _ in device.lookup(url) }
        )
    }

    private func settle(_ loader: CatalogImageLoader) async {
        for _ in 0..<2_000 where loader.isLoading { await Task.yield() }
        XCTAssertFalse(loader.isLoading)
    }

    // MARK: Which image shows, and what reaches the network

    func testCachedThumbnailShowsAtOnceInASmallSlotWithNoNetworkRequest() async {
        let small = artwork(pixels: 204)
        let network = ArtworkNetwork([full: .image(artwork(pixels: 1_000))])
        let loader = loader(network: network, device: DeviceArtwork([thumbnail: small]))

        loader.load(full, targetPixelSize: 256, cachedAlternatives: [thumbnail])
        await settle(loader)

        XCTAssertTrue(loader.image === small)
        XCTAssertEqual(loader.phase, .loaded)
        XCTAssertFalse(loader.failed)
        XCTAssertTrue(loader.matchesSource(full, reloadToken: 0))
        let requested = await network.requested
        XCTAssertEqual(requested, [], "A thumbnail that fills the slot needs no full-size download")
    }

    func testAddingAnAlternativeKeepsAUsableCachedThumbnail() async {
        let fallback = URL(string: "https://images.example.com/card/fallback.png")!
        let small = artwork(pixels: 204)
        let network = ArtworkNetwork()
        let loader = loader(network: network, device: DeviceArtwork([thumbnail: small]))

        loader.load(full, targetPixelSize: 256, cachedAlternatives: [thumbnail])
        await settle(loader)
        loader.load(full, targetPixelSize: 256, cachedAlternatives: [thumbnail, fallback])
        await settle(loader)

        XCTAssertTrue(loader.image === small)
        let requested = await network.requested
        XCTAssertEqual(requested, [])
    }

    func testAddingARecoveryURLKeepsTheFailedTierReadyForFallback() async {
        let recovered = URL(string: "https://images.example.com/card/recovered.png")!
        let network = ArtworkNetwork()
        let loader = loader(network: network, device: DeviceArtwork())

        loader.load(full, targetPixelSize: 256, cachedAlternatives: [thumbnail])
        await settle(loader)
        loader.load(full, targetPixelSize: 256, cachedAlternatives: [thumbnail, recovered])

        XCTAssertTrue(loader.failed, "The fallback must stay mounted when recovery adds a URL")
        await settle(loader)
        let requested = await network.requested
        XCTAssertEqual(requested, [full])
    }

    func testCachedThumbnailShowsFirstThenUpgradesInALargeSlot() async {
        let small = artwork(pixels: 204), large = artwork(pixels: 1_000)
        let network = ArtworkNetwork([full: .held])
        let loader = loader(network: network, device: DeviceArtwork([thumbnail: small]))

        loader.load(full, targetPixelSize: 1_024, cachedAlternatives: [thumbnail])
        for _ in 0..<2_000 { if await network.isHolding(full) { break }; await Task.yield() }
        XCTAssertTrue(loader.image === small, "The cached thumbnail shows while full size downloads")
        XCTAssertEqual(loader.phase, .loaded)

        await network.release(full, with: large)
        await settle(loader)
        XCTAssertTrue(loader.image === large)
        XCTAssertFalse(loader.failed)
        let requested = await network.requested
        XCTAssertEqual(requested, [full])
    }

    func testOfflineUpgradeKeepsTheCachedThumbnailWithoutFailing() async {
        let small = artwork(pixels: 204)
        let network = ArtworkNetwork()
        let loader = loader(network: network, device: DeviceArtwork([thumbnail: small]))

        loader.load(full, targetPixelSize: 1_024, cachedAlternatives: [thumbnail])
        await settle(loader)

        XCTAssertTrue(loader.image === small)
        XCTAssertEqual(loader.phase, .loaded)
        XCTAssertFalse(loader.failed, "A failed upgrade must not advance the fallback chain")
    }

    func testCachedFullSizeShowsWithNoNetworkRequest() async {
        let large = artwork(pixels: 1_000)
        let network = ArtworkNetwork()
        let device = DeviceArtwork([full: large])
        let loader = loader(network: network, device: device)

        loader.load(full, targetPixelSize: 1_024, cachedAlternatives: [thumbnail])
        await settle(loader)

        XCTAssertTrue(loader.image === large)
        XCTAssertEqual(device.lookedUp, [full], "The preferred image is found first; nothing else is read")
        let requested = await network.requested
        XCTAssertEqual(requested, [])
    }

    func testBothSizesCachedShowsThePreferredImage() async {
        let small = artwork(pixels: 204), large = artwork(pixels: 1_000)
        let network = ArtworkNetwork()
        let loader = loader(network: network, device: DeviceArtwork([full: large, thumbnail: small]))

        loader.load(full, targetPixelSize: 1_024, cachedAlternatives: [thumbnail])
        await settle(loader)
        XCTAssertTrue(loader.image === large)

        let tile = self.loader(network: network, device: DeviceArtwork([full: large, thumbnail: small]))
        tile.load(thumbnail, targetPixelSize: 256, cachedAlternatives: [full])
        await settle(tile)
        XCTAssertTrue(tile.image === small, "A thumbnail-first tile keeps its own preference")
        let requested = await network.requested
        XCTAssertEqual(requested, [])
    }

    func testNothingCachedFetchesOnlyThePreferredImage() async {
        let large = artwork(pixels: 1_000)
        let network = ArtworkNetwork([full: .image(large)])
        let loader = loader(network: network, device: DeviceArtwork())

        loader.load(full, targetPixelSize: 1_024, cachedAlternatives: [thumbnail])
        await settle(loader)

        XCTAssertTrue(loader.image === large)
        let requested = await network.requested
        XCTAssertEqual(requested, [full])
    }

    func testNothingCachedAndOfflineStillReportsFailureForTheFallbackChain() async {
        let network = ArtworkNetwork()
        let loader = loader(network: network, device: DeviceArtwork())

        loader.load(full, targetPixelSize: 1_024, cachedAlternatives: [thumbnail])
        await settle(loader)

        XCTAssertNil(loader.image)
        XCTAssertTrue(loader.failed)
        XCTAssertEqual(loader.phase, .failed)
    }

    func testWithoutAlternativesTheDeviceLookupIsNotUsed() async {
        let large = artwork(pixels: 1_000)
        let network = ArtworkNetwork([full: .image(large)])
        let device = DeviceArtwork([full: large])
        let loader = loader(network: network, device: device)

        loader.load(full, targetPixelSize: 1_024)
        await settle(loader)

        XCTAssertTrue(loader.image === large)
        XCTAssertEqual(device.lookedUp, [], "A single-candidate load keeps the existing cache path")
    }

    // MARK: Identity when a view is reused

    func testAReusedViewNeverShowsTheEarlierCardsUpgrade() async {
        let otherFull = URL(string: "https://images.example.com/other/full.png")!
        let small = artwork(pixels: 204), staleUpgrade = artwork(pixels: 1_000), other = artwork(pixels: 1_000)
        let network = ArtworkNetwork([full: .held, otherFull: .image(other)])
        let loader = loader(network: network, device: DeviceArtwork([thumbnail: small]))

        loader.load(full, targetPixelSize: 1_024, cachedAlternatives: [thumbnail])
        for _ in 0..<2_000 { if await network.isHolding(full) { break }; await Task.yield() }
        XCTAssertTrue(loader.image === small)

        loader.load(otherFull, targetPixelSize: 1_024)
        await settle(loader)
        XCTAssertTrue(loader.image === other)

        await network.release(full, with: staleUpgrade)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(loader.image === other, "The first card's late upgrade must not replace the second card")
        XCTAssertTrue(loader.matchesSource(otherFull, reloadToken: 0))
    }

    func testCancelledUpgradeKeepsTheThumbnailVisible() async {
        let small = artwork(pixels: 204), late = artwork(pixels: 1_000)
        let network = ArtworkNetwork([full: .held])
        let loader = loader(network: network, device: DeviceArtwork([thumbnail: small]))

        loader.load(full, targetPixelSize: 1_024, cachedAlternatives: [thumbnail])
        for _ in 0..<2_000 { if await network.isHolding(full) { break }; await Task.yield() }
        loader.cancel()
        await network.release(full, with: late)
        for _ in 0..<50 { await Task.yield() }

        XCTAssertTrue(loader.image === small)
        XCTAssertTrue(loader.matchesSource(full, reloadToken: 0))
    }

    func testCancellingAnUpgradeDoesNotFetchTheNextCandidate() async {
        let intermediate = URL(string: "https://images.example.com/card/intermediate.png")!
        let small = artwork(pixels: 204)
        let network = ArtworkNetwork([full: .held])
        let loader = loader(network: network, device: DeviceArtwork([thumbnail: small]))
        loader.load(full, targetPixelSize: 1_024, cachedAlternatives: [intermediate, thumbnail])
        for _ in 0..<2_000 { if await network.isHolding(full) { break }; await Task.yield() }
        XCTAssertTrue(loader.image === small)

        loader.cancel()
        await network.cancel(full)
        for _ in 0..<50 { await Task.yield() }

        let requested = await network.requested
        XCTAssertEqual(requested, [full])
        XCTAssertTrue(loader.image === small)
    }

    // MARK: The upgrade threshold

    func testUpgradeOnlyWhenTheCachedImageIsClearlyTooSmall() {
        XCTAssertFalse(CatalogImageLoader.needsUpgrade(artwork(pixels: 204), targetPixelSize: 256))
        XCTAssertTrue(CatalogImageLoader.needsUpgrade(artwork(pixels: 204), targetPixelSize: 640))
        XCTAssertFalse(CatalogImageLoader.needsUpgrade(artwork(pixels: 1_000), targetPixelSize: 1_152))
        XCTAssertTrue(CatalogImageLoader.needsUpgrade(artwork(pixels: 204), targetPixelSize: nil))
    }

    // MARK: The view passes its remaining candidates

    func testHostedViewShowsACachedFallbackWithoutTheNetwork() async throws {
        let small = artwork(pixels: 204)
        let network = ArtworkNetwork()
        let loader = loader(network: network, device: DeviceArtwork([thumbnail: small]))
        let view = CatalogCachedImage(candidates: [.remote(full), .remote(thumbnail)], targetPixelSize: 256,
                                      imageLoader: loader).frame(width: 60, height: 84)
        let controller = UIHostingController(rootView: view)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        for _ in 0..<80 where loader.image == nil { try await Task.sleep(for: .milliseconds(25)) }

        XCTAssertTrue(loader.image === small)
        XCTAssertFalse(loader.failed)
        let requested = await network.requested
        XCTAssertEqual(requested, [])
    }

    // MARK: Time to first artwork

    /// A Collection tile prefers full size. With only the thumbnail on disk and
    /// a slow network, the old path waited for the full-size request; the
    /// cache-first path shows the thumbnail from disk. Uses the real disk cache
    /// for the lookup and a simulated 800 ms network.
    func testCacheFirstShowsArtworkWithoutWaitingForASlowNetwork() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheFirstTiming-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = try XCTUnwrap(artwork(pixels: 337).pngData())
        try png.write(to: directory.appendingPathComponent(CatalogImageCache.cacheFilename(for: thumbnail)))
        let cache = CatalogImageCache(directory: directory, responseDataLoader: { _ in
            throw URLError(.notConnectedToInternet)
        })
        let large = artwork(pixels: 1_000)
        let slowNetwork: @Sendable (URL, Int?) async throws -> UIImage = { _, _ in
            try await Task.sleep(for: .milliseconds(800))
            return large
        }
        func firstArtwork(_ loader: CatalogImageLoader, alternatives: [URL]) async -> Duration {
            let clock = ContinuousClock(), start = clock.now
            loader.load(full, targetPixelSize: 640, cachedAlternatives: alternatives)
            while loader.image == nil { await Task.yield() }
            return clock.now - start
        }

        let before = await firstArtwork(CatalogImageLoader(fetch: slowNetwork, cachedLookup: { url, size in
            await cache.cachedImage(for: url, targetPixelSize: size)
        }), alternatives: [])
        let after = await firstArtwork(CatalogImageLoader(fetch: slowNetwork, cachedLookup: { url, size in
            await cache.cachedImage(for: url, targetPixelSize: size)
        }), alternatives: [thumbnail])

        print("CacheFirstTiming before=\(before) after=\(after)")
        XCTAssertGreaterThanOrEqual(before, Duration.milliseconds(800))
        XCTAssertLessThan(after, Duration.milliseconds(200))
    }

    // MARK: The cache's device-only lookup

    func testCacheLookupReadsOnlyTheDeviceAndDropsUndecodableEntries() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheFirstArtwork-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let network = ArtworkNetwork()
        let cache = CatalogImageCache(directory: directory) { request in
            _ = try await network.fetch(request.url!)
            return Data()
        }

        let missing = await cache.cachedImage(for: full, targetPixelSize: 256)
        XCTAssertNil(missing)

        let png = try XCTUnwrap(artwork(pixels: 204).pngData())
        try png.write(to: directory.appendingPathComponent(CatalogImageCache.cacheFilename(for: thumbnail)))
        let stored = await cache.cachedImage(for: thumbnail, targetPixelSize: 256)
        XCTAssertNotNil(stored?.cgImage)

        let broken = directory.appendingPathComponent(CatalogImageCache.cacheFilename(for: full))
        try Data("<html>not an image</html>".utf8).write(to: broken)
        let undecodable = await cache.cachedImage(for: full, targetPixelSize: 256)
        XCTAssertNil(undecodable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: broken.path))

        let requested = await network.requested
        XCTAssertEqual(requested, [], "The device lookup never reaches the network")
    }
}
