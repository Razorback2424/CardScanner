import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main struct DecodeAtmosphereVideo {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 4, let period = Double(args[3]) else { throw CocoaError(.coderInvalidValue) }
        let asset = AVURLAsset(url: URL(fileURLWithPath: args[1]))
        let output = URL(fileURLWithPath: args[2], isDirectory: true)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration >= 5 else { throw CocoaError(.fileReadCorruptFile) }
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw CocoaError(.fileReadCorruptFile) }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        let times: [Double] = period > 0 ? [0.5, duration * 0.3, duration * 0.55, 0.5 + period] :
            [0.5, duration * 0.3, duration * 0.55, duration - 0.5]
        guard times.allSatisfy({ $0 < duration }) else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (index, seconds) in times.enumerated() {
            let result = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
            let url = output.appendingPathComponent("frame-\(index).png")
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(dest, result.image, nil)
            guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        }
        // Fully decode the video stream, not just four sample images.
        let reader = try AVAssetReader(asset: asset)
        let stream = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        stream.alwaysCopiesSampleData = false
        guard reader.canAdd(stream) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(stream)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        var count = 0
        while autoreleasepool(invoking: { stream.copyNextSampleBuffer() != nil }) { count += 1 }
        guard reader.status == .completed, count > 1 else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        let data = try JSONSerialization.data(withJSONObject: ["duration": duration, "decodedFrames": count, "times": times])
        try data.write(to: output.appendingPathComponent("video.json"))
    }
}
