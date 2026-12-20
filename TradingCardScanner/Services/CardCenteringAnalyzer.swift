import CoreGraphics
import CryptoKit
import UIKit
import Vision

extension UIImage {
    var centeringRasterOrientation: CardCenteringRasterOrientation {
        let exif: Int
        switch imageOrientation {
        case .up: exif = 1
        case .upMirrored: exif = 2
        case .down: exif = 3
        case .downMirrored: exif = 4
        case .leftMirrored: exif = 5
        case .right: exif = 6
        case .rightMirrored: exif = 7
        case .left: exif = 8
        @unknown default: exif = 1
        }
        return CardCenteringRasterOrientation(rawSize: .init(width: Double(cgImage?.width ?? 0),
            height: Double(cgImage?.height ?? 0)), exif: exif)
    }
}

/// Bounded native strips; no camera-sized Float/Lab buffers. Geometry remains
/// oriented-native until acceptance. Used by the disabled development path
/// and the native detail loupe; it cannot establish physical boundary truth.
enum CardCenteringNativeRefiner {
#if DEBUG
    enum Strategy: String, Codable {
        case legacySinglePeak = "native_v1_single_peak"
        case coherentCandidates = "native_v2_coherent_candidates"
        case coherentDistinctTracks = "native_v2b_distinct_tracks"
    }

    struct Seed: Codable {
        let side: CardCenteringPrecisionSide
        let geometryOrientedNative: [CardCenteringPoint]
        let source: String
    }
#endif
    struct Crop {
        let image: UIImage
        let originOrientedNative: CardCenteringPoint
        let width: Int
        let height: Int
        let rgba: [UInt8]

        func color(at p: CardCenteringPoint) -> (Double, Double, Double)? {
            // Continuous raster edge convention; interpolate pixel centres.
            let x = p.x - originOrientedNative.x - 0.5
            let y = p.y - originOrientedNative.y - 0.5
            guard x >= 0, y >= 0, x < Double(width - 1), y < Double(height - 1) else { return nil }
            let ix = Int(x), iy = Int(y), fx = x - Double(Int(x)), fy = y - Double(Int(y))
            func channel(_ c: Int) -> Double {
                func value(_ xx: Int, _ yy: Int) -> Double { Double(rgba[(yy * width + xx) * 4 + c]) }
                return (value(ix, iy) * (1 - fx) + value(ix + 1, iy) * fx) * (1 - fy)
                    + (value(ix, iy + 1) * (1 - fx) + value(ix + 1, iy + 1) * fx) * fy
            }
            return (channel(0), channel(1), channel(2))
        }
    }

    static func crop(source: UIImage, orientedRect: CGRect,
                     rgbColorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB()) -> Crop? {
        guard let raw = source.cgImage, !orientedRect.isNull, !orientedRect.isInfinite else { return nil }
        let orientation = source.centeringRasterOrientation
        let corners = [CardCenteringPoint(x: orientedRect.minX, y: orientedRect.minY),
            .init(x: orientedRect.maxX, y: orientedRect.minY), .init(x: orientedRect.maxX, y: orientedRect.maxY),
            .init(x: orientedRect.minX, y: orientedRect.maxY)].map(orientation.rawPoint(fromOriented:))
        guard corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let box = CGRect(x: floor(corners.map(\.x).min()!), y: floor(corners.map(\.y).min()!),
            width: ceil(corners.map(\.x).max()!) - floor(corners.map(\.x).min()!),
            height: ceil(corners.map(\.y).max()!) - floor(corners.map(\.y).min()!))
            .intersection(CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
        guard box.width > 2, box.height > 2, box.width * box.height <= 2_000_000,
              let cropped = raw.cropping(to: box) else { return nil }
        let cropOrientation = CardCenteringRasterOrientation(rawSize: .init(width: Double(cropped.width), height: Double(cropped.height)), exif: orientation.exif)
        let size = cropOrientation.orientedSize
        let image = UIImage(cgImage: cropped, scale: 1, orientation: source.imageOrientation)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: size.width, height: size.height), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
            image.draw(in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        }
        guard let cg = rendered.cgImage else { return nil }
        let rawCorners = [CardCenteringPoint(x: box.minX, y: box.minY), .init(x: box.maxX, y: box.minY),
            .init(x: box.maxX, y: box.maxY), .init(x: box.minX, y: box.maxY)].map(orientation.orientedPoint(fromRaw:))
        let origin = CardCenteringPoint(x: rawCorners.map(\.x).min()!, y: rawCorners.map(\.y).min()!)
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        guard let context = CGContext(data: &bytes, width: cg.width, height: cg.height, bitsPerComponent: 8,
            bytesPerRow: cg.width * 4, space: rgbColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return Crop(image: rendered, originOrientedNative: origin, width: cg.width, height: cg.height, rgba: bytes)
    }

#if DEBUG
    struct Result {
        let inner: CardCenteringQuad?
        let evidence: [CardCenteringNativeSideEvidence]
    }

    private struct Line {
        let a: Double, b: Double, c: Double
        init(_ p: CardCenteringPoint, _ q: CardCenteringPoint) {
            let length = max(hypot(q.x - p.x, q.y - p.y), 1e-12)
            a = -(q.y - p.y) / length; b = (q.x - p.x) / length; c = a * p.x + b * p.y
        }
        var coefficients: [Double] { [a, b, c] }
        func intersection(_ line: Line) -> CardCenteringPoint? {
            let det = a * line.b - line.a * b
            guard det.isFinite, abs(det) > 1e-9 else { return nil }
            let p = CardCenteringPoint(x: (c * line.b - line.c * b) / det, y: (a * line.c - line.a * c) / det)
            return p.x.isFinite && p.y.isFinite ? p : nil
        }
    }

    static func refine(source: UIImage, outer: CardCenteringQuad, inner: CardCenteringQuad,
                       strategy: Strategy = .legacySinglePeak, coarseSeeds: [Seed] = []) -> Result {
        switch strategy {
        case .legacySinglePeak: return refineV1(source: source, outer: outer, inner: inner)
        case .coherentCandidates, .coherentDistinctTracks:
            return refineCoherent(source: source, outer: outer, inner: inner, coarseSeeds: coarseSeeds, strategy: strategy)
        }
    }

    private static func refineV1(source: UIImage, outer: CardCenteringQuad, inner: CardCenteringQuad,
                                 frames: [String] = ["outer", "inner"]) -> Result {
        var evidence: [CardCenteringNativeSideEvidence] = []
        var lines = (0..<4).map { Line(inner.points[$0], inner.points[($0 + 1) % 4]) }
        var changed = false
        for frame in frames {
            let quad = frame == "inner" ? inner : outer
            for side in CardCenteringPrecisionSide.allCases {
                if Task.isCancelled { return Result(inner: nil, evidence: evidence) }
                let p = quad.points[side.index], q = quad.points[(side.index + 1) % 4]
                let length = hypot(q.x - p.x, q.y - p.y)
                guard length > 24 else { continue }
                let tx = (q.x - p.x) / length, ty = (q.y - p.y) / length
                let nx = -ty, ny = tx
                let rect = CGRect(x: min(p.x, q.x) - 16, y: min(p.y, q.y) - 16,
                    width: abs(p.x - q.x) + 32, height: abs(p.y - q.y) + 32)
                var observed: [(t: Double, offset: Double, point: CardCenteringPoint)] = []
                var alternatives: [Double] = []
                var sampleEvidence: [CardCenteringNativeSampleEvidence] = []
                var disposition = "unrefined", reason: String? = "native_strip_unavailable_or_over_memory_limit"
                var residual: Double?, coverage = 0.0, coefficients: [Double]?
                if let strip = crop(source: source, orientedRect: rect) {
                    for index in 0..<25 {
                        let t = 0.12 + 0.76 * Double(index) / 24
                        let origin = CardCenteringPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)
                        func point(_ normal: Double, _ tangent: Double = 0) -> CardCenteringPoint {
                            .init(x: origin.x + nx * normal + tx * tangent, y: origin.y + ny * normal + ty * tangent)
                        }
                        let offsets = (0...80).map { -10.0 + Double($0) * 0.25 }
                        let scores = offsets.map { offset -> Double in
                            var values: [Double] = []
                            for tangent in [-2.0, 0, 2] {
                                guard let a = strip.color(at: point(offset - 0.9, tangent)),
                                      let b = strip.color(at: point(offset + 0.9, tangent)) else { continue }
                                values.append(sqrt(pow(a.0 - b.0, 2) + pow(a.1 - b.1, 2) + pow(a.2 - b.2, 2)))
                            }
                            return values.count == 3 ? median(values) : 0
                        }
                        let baseline = median(scores), mad = median(scores.map { abs($0 - baseline) })
                        let peaks = (1..<(scores.count - 1)).filter {
                            scores[$0] >= scores[$0 - 1] && scores[$0] > scores[$0 + 1]
                                && scores[$0] >= max(10, baseline + max(3, 1.5 * mad))
                        }.sorted { scores[$0] > scores[$1] }
                        guard let best = peaks.first, abs(offsets[best]) < 9 else {
                            sampleEvidence.append(.init(progress: t, pointOrientedNative: nil, contrastRGB: peaks.first.map { scores[$0] },
                                luminancePolarity: nil, transitionHalfHeightWidthNativePixels: nil,
                                profileBaselineRGB: baseline, profileMADRGB: mad, competingPeakSeparationNativePixels: nil,
                                disposition: "weak_missing_or_search_boundary"))
                            continue
                        }
                        let rival = peaks.dropFirst().first { abs(offsets[$0] - offsets[best]) >= 2.5 && scores[$0] >= scores[best] * (frame == "outer" ? 0.4 : 0.75) }
                        var lo = best, hi = best
                        while lo > 0 && scores[lo - 1] >= scores[best] * 0.5 { lo -= 1 }
                        while hi < scores.count - 1 && scores[hi + 1] >= scores[best] * 0.5 { hi += 1 }
                        let firstColor = strip.color(at: point(offsets[best] - 0.9))!
                        let lastColor = strip.color(at: point(offsets[best] + 0.9))!
                        let polarity = 0.2126 * (lastColor.0 - firstColor.0) + 0.7152 * (lastColor.1 - firstColor.1) + 0.0722 * (lastColor.2 - firstColor.2)
                        sampleEvidence.append(.init(progress: t, pointOrientedNative: point(offsets[best]), contrastRGB: scores[best],
                            luminancePolarity: polarity, transitionHalfHeightWidthNativePixels: Double(hi - lo + 1) * 0.25,
                            profileBaselineRGB: baseline, profileMADRGB: mad,
                            competingPeakSeparationNativePixels: rival.map { abs(offsets[$0] - offsets[best]) },
                            disposition: rival == nil ? "local_transition" : "competing_transitions"))
                        if let rival {
                            alternatives.append(abs(offsets[rival] - offsets[best]))
                            continue
                        }
                        // A subpixel peak is one locally measured transition,
                        // independent of the aggregate depth proposal.
                        let denominator = scores[best - 1] - 2 * scores[best] + scores[best + 1]
                        let fraction = abs(denominator) > 1e-9
                            ? max(-0.5, min(0.5, 0.5 * (scores[best - 1] - scores[best + 1]) / denominator)) : 0
                        let offset = offsets[best] + fraction * 0.25
                        observed.append((t, offset, point(offset)))
                    }
                    reason = alternatives.count >= 5 ? "competing_native_transitions" : "insufficient_spatial_support"
                    if frame == "inner", observed.count >= 15 {
                        // Deterministic pair consensus with separated points;
                        // adjacent correlated samples cannot establish a slope.
                        var best: [(t: Double, offset: Double, point: CardCenteringPoint)] = []
                        for i in observed.indices {
                            for j in observed.indices where j > i && observed[j].t - observed[i].t >= 0.30 {
                                let slope = (observed[j].offset - observed[i].offset) / (observed[j].t - observed[i].t)
                                let inliers = observed.filter { abs($0.offset - observed[i].offset - slope * ($0.t - observed[i].t)) <= 1.5 }
                                if inliers.count > best.count { best = inliers }
                            }
                        }
                        if let first = best.first, let last = best.last {
                            coverage = last.t - first.t
                            let bins = Set(best.map { min(4, Int(($0.t - 0.12) / 0.76 * 5)) })
                            let meanT = best.map(\.t).reduce(0, +) / Double(best.count)
                            let meanOffset = best.map(\.offset).reduce(0, +) / Double(best.count)
                            let variance = best.reduce(0) { $0 + pow($1.t - meanT, 2) }
                            let slope = best.reduce(0) { $0 + ($1.t - meanT) * ($1.offset - meanOffset) } / max(variance, 1e-9)
                            let intercept = meanOffset - slope * meanT
                            let rms = sqrt(best.reduce(0) { $0 + pow($1.offset - intercept - slope * $1.t, 2) } / Double(best.count))
                            residual = rms
                            if best.count >= 15, coverage >= 0.56, bins.count >= 4, rms <= 1.1,
                               abs(slope / length) <= tan(2 * .pi / 180),
                               abs(intercept + slope * 0.12) <= 8, abs(intercept + slope * 0.88) <= 8 {
                                let start = CardCenteringPoint(x: p.x + nx * intercept, y: p.y + ny * intercept)
                                let end = CardCenteringPoint(x: q.x + nx * (intercept + slope), y: q.y + ny * (intercept + slope))
                                let line = Line(start, end)
                                lines[side.index] = line; coefficients = line.coefficients
                                disposition = "accepted_local_fit"; reason = nil; changed = true
                                observed = best
                            } else { reason = "unstable_or_unsupported_native_fit" }
                        }
                    } else if frame == "outer" {
                        // Existing robust outer transition semantics remain in
                        // charge. Strongest native gradient cannot choose a cut
                        // edge versus rim/shadow. Retain alternatives for review.
                        disposition = "observed_only"
                        reason = alternatives.count >= 5 ? "card_edge_and_shadow_may_overlap" : "outer_semantics_preserved"
                        if let first = observed.first, let last = observed.last { coverage = last.t - first.t }
                    }
                }
                evidence.append(.init(version: 1, frame: frame, side: side.rawValue,
                    disposition: disposition, reason: reason, rawSampleCount: sampleEvidence.count,
                    acceptedSampleCount: observed.count, spatialCoverage: coverage,
                    fitResidualNativePixels: residual, rejectedSampleCount: sampleEvidence.count - observed.count,
                    alternativeSeparationNativePixels: alternatives.count >= 5 ? median(alternatives) : nil,
                    observedPointsOrientedNative: observed.map(\.point), lineCoefficientsOrientedNative: coefficients,
                    samples: sampleEvidence, derivativeRadiusNativePixels: 0.9))
            }
        }
        guard changed, let tl = lines[0].intersection(lines[3]), let tr = lines[0].intersection(lines[1]),
              let br = lines[2].intersection(lines[1]), let bl = lines[2].intersection(lines[3]) else { return Result(inner: nil, evidence: evidence) }
        let fitted = CardCenteringQuad(topLeft: tl, topRight: tr, bottomRight: br, bottomLeft: bl)
        let size = source.centeringRasterOrientation.orientedSize
        let validation = CardCenteringMeasurement(imageWidth: Int(size.width), imageHeight: Int(size.height),
            outerQuad: outer, innerQuad: fitted, warnings: [])
        guard validation.hasValidFrameGeometry else {
            return Result(inner: nil, evidence: evidence.map {
                .init(version: $0.version, frame: $0.frame, side: $0.side, disposition: "rejected_quad", reason: "invalid_native_intersections",
                    rawSampleCount: $0.rawSampleCount, acceptedSampleCount: $0.acceptedSampleCount, spatialCoverage: $0.spatialCoverage,
                    fitResidualNativePixels: $0.fitResidualNativePixels, rejectedSampleCount: $0.rejectedSampleCount,
                    alternativeSeparationNativePixels: $0.alternativeSeparationNativePixels,
                    observedPointsOrientedNative: $0.observedPointsOrientedNative, lineCoefficientsOrientedNative: $0.lineCoefficientsOrientedNative,
                    samples: $0.samples, derivativeRadiusNativePixels: $0.derivativeRadiusNativePixels)
            })
        }
        return Result(inner: fitted, evidence: evidence)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted(); return sorted[sorted.count / 2]
    }
#endif
}

#if DEBUG
extension CardCenteringNativeRefiner {
    private struct Peak {
        let progress: Double
        let offset: Double
        let point: CardCenteringPoint
        let contrast: Double
        let baseline: Double
        let mad: Double
    }

    private struct CoherentFit {
        let line: Line
        let points: [Peak]
        let source: String
        let samples: [CardCenteringNativeSampleEvidence]
        let coverage: Double
        let rms: Double
        let contrast: Double
        let rejectionReasons: [String]

        var diagnostic: CardCenteringNativeLineCandidateEvidence {
            .init(seedSource: source, lineCoefficientsOrientedNative: line.coefficients,
                observedSampleCount: points.count, spatialCoverage: coverage,
                fitResidualNativePixels: rms, medianContrastRGB: contrast, rejectionReasons: rejectionReasons)
        }
    }

    /// v2 fixes two v1 implementation limits without changing fit/release
    /// tolerances: competing local peaks survive until spatial consensus, and
    /// existing coarse-profile alternatives can supply a separate bounded ROI.
    /// An unsupported original seed is never evidence that the real boundary
    /// itself is ambiguous. This remains a DEBUG opt-in engineering path.
    private static func refineCoherent(source: UIImage, outer: CardCenteringQuad,
                                       inner: CardCenteringQuad, coarseSeeds: [Seed], strategy: Strategy) -> Result {
        let distinctTracks = strategy == .coherentDistinctTracks
        var evidence = refineV1(source: source, outer: outer, inner: inner, frames: ["outer"]).evidence
        var lines = (0..<4).map { Line(inner.points[$0], inner.points[($0 + 1) % 4]) }
        var changed = false
        for side in CardCenteringPrecisionSide.allCases {
            if Task.isCancelled { return Result(inner: nil, evidence: evidence) }
            let i = side.index, j = (i + 1) % 4
            let selected = Seed(side: side, geometryOrientedNative: [inner.points[i], inner.points[j]], source: "selected_inner_proposal")
            let op = outer.points[i], oq = outer.points[j]
            let outerLength = hypot(oq.x - op.x, oq.y - op.y)
            guard outerLength > 24 else { continue }
            let onx = -(oq.y - op.y) / outerLength, ony = (oq.x - op.x) / outerLength
            func extend(_ seed: Seed) -> (CardCenteringPoint, CardCenteringPoint)? {
                guard seed.geometryOrientedNative.count == 2 else { return nil }
                if seed.source == "selected_inner_proposal" { return (seed.geometryOrientedNative[0], seed.geometryOrientedNative[1]) }
                let line = Line(seed.geometryOrientedNative[0], seed.geometryOrientedNative[1])
                let denominator = line.a * onx + line.b * ony
                guard abs(denominator) > 1e-8 else { return nil }
                func projected(_ point: CardCenteringPoint) -> CardCenteringPoint {
                    let d = (line.c - line.a * point.x - line.b * point.y) / denominator
                    return .init(x: point.x + d * onx, y: point.y + d * ony)
                }
                return (projected(op), projected(oq))
            }
            func depth(_ seed: Seed) -> Double {
                guard let p = extend(seed) else { return .infinity }
                return hypot((p.0.x + p.1.x - op.x - oq.x) / 2, (p.0.y + p.1.y - op.y - oq.y) / 2)
            }
            // Bound work, not the acceptance thresholds. Original selected
            // geometry always remains a seed; shallow alternatives come from
            // the unchanged existing profile proposal ledger.
            var seeds = [selected]
            for candidate in coarseSeeds.filter({ $0.side == side }).sorted(by: { depth($0) < depth($1) }) {
                guard let p = extend(candidate) else { continue }
                let line = Line(p.0, p.1)
                let duplicate = seeds.contains { seed in
                    guard let q = extend(seed) else { return false }
                    return max(abs(line.a * q.0.x + line.b * q.0.y - line.c),
                               abs(line.a * q.1.x + line.b * q.1.y - line.c)) < 12
                }
                if !duplicate { seeds.append(candidate) }
                if seeds.count == 7 { break }
            }
            var candidates: [CoherentFit] = []
            var availableStrips = 0
            for seed in seeds {
                if Task.isCancelled { return Result(inner: nil, evidence: evidence) }
                guard let (p, q) = extend(seed), [p.x, p.y, q.x, q.y].allSatisfy(\.isFinite) else { continue }
                let length = hypot(q.x - p.x, q.y - p.y)
                guard length > 24 else { continue }
                let tx = (q.x - p.x) / length, ty = (q.y - p.y) / length, nx = -ty, ny = tx
                func point(_ t: Double, _ offset: Double, _ tangent: Double = 0) -> CardCenteringPoint {
                    .init(x: p.x + (q.x - p.x) * t + nx * offset + tx * tangent,
                          y: p.y + (q.y - p.y) * t + ny * offset + ty * tangent)
                }
                let a = point(0.12, 0), b = point(0.88, 0)
                guard let strip = crop(source: source, orientedRect: CGRect(x: min(a.x, b.x) - 16,
                    y: min(a.y, b.y) - 16, width: abs(a.x - b.x) + 32, height: abs(a.y - b.y) + 32)) else { continue }
                availableStrips += 1
                var buckets: [[Peak]] = []
                var samples: [CardCenteringNativeSampleEvidence] = []
                for index in 0..<25 {
                    let t = 0.12 + 0.76 * Double(index) / 24
                    let offsets = (0...80).map { -10.0 + Double($0) * 0.25 }
                    let scores = offsets.map { offset -> Double in
                        var values: [Double] = []
                        for tangent in [-2.0, 0, 2] {
                            guard let c = strip.color(at: point(t, offset - 0.9, tangent)),
                                  let d = strip.color(at: point(t, offset + 0.9, tangent)) else { continue }
                            values.append(sqrt(pow(c.0 - d.0, 2) + pow(c.1 - d.1, 2) + pow(c.2 - d.2, 2)))
                        }
                        return values.count == 3 ? median(values) : 0
                    }
                    let baseline = median(scores), mad = median(scores.map { abs($0 - baseline) })
                    let indices = (1..<(scores.count - 1)).filter {
                        abs(offsets[$0]) < 9 && scores[$0] >= scores[$0 - 1] && scores[$0] > scores[$0 + 1]
                            && scores[$0] >= max(10, baseline + max(3, 1.5 * mad))
                    }.sorted { scores[$0] == scores[$1] ? offsets[$0] < offsets[$1] : scores[$0] > scores[$1] }.prefix(4)
                    let peaks = indices.map { k -> Peak in
                        let denominator = scores[k - 1] - 2 * scores[k] + scores[k + 1]
                        let fraction = abs(denominator) > 1e-9
                            ? max(-0.5, min(0.5, 0.5 * (scores[k - 1] - scores[k + 1]) / denominator)) : 0
                        let offset = offsets[k] + fraction * 0.25
                        return Peak(progress: t, offset: offset, point: point(t, offset), contrast: scores[k], baseline: baseline, mad: mad)
                    }
                    buckets.append(peaks)
                    samples.append(.init(progress: t, pointOrientedNative: peaks.first?.point,
                        contrastRGB: peaks.first?.contrast, luminancePolarity: nil,
                        transitionHalfHeightWidthNativePixels: nil, profileBaselineRGB: baseline,
                        profileMADRGB: mad, competingPeakSeparationNativePixels: nil,
                        disposition: peaks.isEmpty ? "no_local_transition" : "peaks_retained_for_spatial_consensus",
                        candidatePeaks: peaks.map { .init(normalOffsetNativePixels: $0.offset, pointOrientedNative: $0.point, contrastRGB: $0.contrast) }))
                }
                func observations(_ intercept: Double, _ slope: Double) -> [Peak] {
                    buckets.compactMap { bucket in
                        var winner: Peak?, distance = Double.infinity
                        for peak in bucket {
                            let error = abs(peak.offset - intercept - slope * peak.progress)
                            if error < distance { winner = peak; distance = error }
                        }
                        return distance <= 1.5 ? winner : nil
                    }
                }
                func fit(_ initialIntercept: Double, _ initialSlope: Double) -> CoherentFit? {
                    var intercept = initialIntercept, slope = initialSlope
                    var points: [Peak] = []
                    for _ in 0..<2 {
                        points = observations(intercept, slope)
                        guard points.count >= 5 else { return nil }
                        let mt = points.map(\.progress).reduce(0, +) / Double(points.count)
                        let mo = points.map(\.offset).reduce(0, +) / Double(points.count)
                        let variance = points.reduce(0) { $0 + pow($1.progress - mt, 2) }
                        guard variance > 1e-8 else { return nil }
                        slope = points.reduce(0) { $0 + ($1.progress - mt) * ($1.offset - mo) } / variance
                        intercept = mo - slope * mt
                    }
                    let start = point(0, intercept), end = point(1, intercept + slope)
                    let line = Line(start, end)
                    let rms = sqrt(points.reduce(0) { $0 + pow(line.a * $1.point.x + line.b * $1.point.y - line.c, 2) } / Double(points.count))
                    let coverage = points.last!.progress - points.first!.progress
                    let bins = Set(points.map { min(4, Int(($0.progress - 0.12) / 0.76 * 5)) }).count
                    var reasons: [String] = []
                    if points.count < 15 { reasons.append("sample_count_below_15") }
                    if coverage < 0.56 { reasons.append("coverage_below_0.56") }
                    if bins < 4 { reasons.append("fewer_than_4_spatial_bins") }
                    if rms > 1.1 { reasons.append("residual_above_1.1_native_pixels") }
                    if abs(slope / length) > tan(2 * .pi / 180) { reasons.append("slope_change_above_2_degrees") }
                    if max(abs(intercept + slope * 0.12), abs(intercept + slope * 0.88)) > 8 {
                        reasons.append("fit_reaches_8_native_pixel_acceptance_band")
                    }
                    return CoherentFit(line: line, points: points, source: seed.source, samples: samples,
                        coverage: coverage, rms: rms, contrast: median(points.map(\.contrast)), rejectionReasons: reasons)
                }
                var seedFits: [CoherentFit] = []
                let anchors = stride(from: 0, through: 24, by: 3).map { $0 }
                for ia in anchors {
                    for ib in anchors where ib > ia && Double(ib - ia) * 0.76 / 24 >= 0.30 {
                        for a in buckets[ia] {
                            for b in buckets[ib] {
                                let slope = (b.offset - a.offset) / (b.progress - a.progress)
                                let intercept = a.offset - slope * a.progress
                                guard max(abs(intercept + slope * 0.12), abs(intercept + slope * 0.88)) <= 10,
                                      let proposed = fit(intercept, slope) else { continue }
                                merge(proposed, into: &seedFits, compareObservations: distinctTracks)
                            }
                        }
                    }
                }
                for fit in seedFits {
                    merge(fit, into: &candidates, limit: distinctTracks ? 42 : 6, compareObservations: distinctTracks)
                }
            }
            candidates.sort(by: preferred)
            let eligible = candidates.filter { $0.rejectionReasons.isEmpty }
            let best = eligible.first ?? candidates.first
            let rivals: [CoherentFit]
            if let first = eligible.first {
                rivals = eligible.dropFirst().filter { $0.points.count >= first.points.count - 2 && $0.contrast >= first.contrast * 0.75 }
            } else { rivals = [] }
            let accepted = !eligible.isEmpty && rivals.isEmpty
            let reason = accepted ? nil : !rivals.isEmpty ? "competing_coherent_native_lines"
                : availableStrips == 0 ? "native_strip_unavailable_or_over_memory_limit"
                : best == nil ? "no_spatially_supported_native_line" : "native_fit_quality_gate"
            if accepted, let best { lines[i] = best.line; changed = true }
            evidence.append(.init(version: 2, frame: "inner", side: side.rawValue,
                disposition: accepted ? "accepted_local_fit" : "unrefined", reason: reason,
                rawSampleCount: best?.samples.count ?? (availableStrips == 0 ? 0 : 25),
                acceptedSampleCount: best?.points.count ?? 0, spatialCoverage: best?.coverage ?? 0,
                fitResidualNativePixels: best?.rms,
                rejectedSampleCount: (best?.samples.count ?? (availableStrips == 0 ? 0 : 25)) - (best?.points.count ?? 0),
                alternativeSeparationNativePixels: rivals.first.flatMap { rival in best.map { separation($0, rival) } },
                observedPointsOrientedNative: best?.points.map(\.point) ?? [],
                lineCoefficientsOrientedNative: accepted ? best?.line.coefficients : nil,
                samples: best?.samples, derivativeRadiusNativePixels: 0.9,
                configuration: strategy.rawValue, seedSource: best?.source,
                candidateLines: candidates.map(\.diagnostic)))
        }
        guard changed, let tl = lines[0].intersection(lines[3]), let tr = lines[0].intersection(lines[1]),
              let br = lines[2].intersection(lines[1]), let bl = lines[2].intersection(lines[3]) else { return Result(inner: nil, evidence: evidence) }
        let quad = CardCenteringQuad(topLeft: tl, topRight: tr, bottomRight: br, bottomLeft: bl)
        let size = source.centeringRasterOrientation.orientedSize
        guard CardCenteringMeasurement(imageWidth: Int(size.width), imageHeight: Int(size.height),
            outerQuad: outer, innerQuad: quad, warnings: []).hasValidFrameGeometry else {
            return Result(inner: nil, evidence: evidence.map { original in
                guard original.frame == "inner", original.disposition == "accepted_local_fit" else { return original }
                return .init(version: 2, frame: original.frame, side: original.side, disposition: "rejected_quad",
                    reason: "invalid_native_intersections", rawSampleCount: original.rawSampleCount,
                    acceptedSampleCount: original.acceptedSampleCount, spatialCoverage: original.spatialCoverage,
                    fitResidualNativePixels: original.fitResidualNativePixels, rejectedSampleCount: original.rejectedSampleCount,
                    alternativeSeparationNativePixels: original.alternativeSeparationNativePixels,
                    observedPointsOrientedNative: original.observedPointsOrientedNative, lineCoefficientsOrientedNative: nil,
                    samples: original.samples, derivativeRadiusNativePixels: 0.9, configuration: strategy.rawValue,
                    seedSource: original.seedSource, candidateLines: original.candidateLines)
            })
        }
        return Result(inner: quad, evidence: evidence)
    }

    private static func preferred(_ a: CoherentFit, _ b: CoherentFit) -> Bool {
        if a.rejectionReasons.isEmpty != b.rejectionReasons.isEmpty { return a.rejectionReasons.isEmpty }
        if a.points.count != b.points.count { return a.points.count > b.points.count }
        if a.rms != b.rms { return a.rms < b.rms }
        if a.contrast != b.contrast { return a.contrast > b.contrast }
        return a.source < b.source
    }

    private static func separation(_ a: CoherentFit, _ b: CoherentFit) -> Double {
        a.points.map { abs(b.line.a * $0.point.x + b.line.b * $0.point.y - b.line.c) }.max() ?? .infinity
    }

    private static func sharesObservedTrack(_ a: CoherentFit, _ b: CoherentFit) -> Bool {
        var ia = 0, ib = 0, shared = 0
        while ia < a.points.count && ib < b.points.count {
            let pa = a.points[ia], pb = b.points[ib]
            if abs(pa.progress - pb.progress) < 1e-8 {
                if hypot(pa.point.x - pb.point.x, pa.point.y - pb.point.y) <= 1 { shared += 1 }
                ia += 1; ib += 1
            } else if pa.progress < pb.progress { ia += 1 } else { ib += 1 }
        }
        // Repeated hypotheses using the same native observations are fit
        // sensitivity, not independent competing physical boundaries.
        return Double(shared) >= 0.70 * Double(min(a.points.count, b.points.count))
    }

    private static func merge(_ fit: CoherentFit, into fits: inout [CoherentFit], limit: Int = 6,
                              compareObservations: Bool = false) {
        if let index = fits.firstIndex(where: {
            max(separation($0, fit), separation(fit, $0)) < 2.5 || (compareObservations && sharesObservedTrack($0, fit))
        }) {
            if preferred(fit, fits[index]) { fits[index] = fit }
        } else { fits.append(fit) }
        fits.sort(by: preferred)
        if fits.count > limit { fits.removeLast(fits.count - limit) }
    }
}
#endif

enum CardCenteringAnalyzerError: LocalizedError {
    case unreadableImage
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .unreadableImage: "The selected image could not be opened."
        case .renderFailed: "The image could not be prepared for measurement."
        }
    }
}

struct CardCenteringAnalysis {
    let image: UIImage
    let measurement: CardCenteringMeasurement
    let coordinateMapping: CardCenteringCoordinateMapping?
    /// The skew estimated from the fitted card quad before any automatic
    /// presentation correction. Keeping this separate from the applied
    /// rotation lets tests and evidence compare the detector's estimate with
    /// the transform it chose to apply.
    let detectedSkewDegrees: Double?
    let nativeSourceData: Data?
    /// The rotation the measurement was taken at. Non-zero when the analyzer
    /// straightened the card itself, so the screen's rotation control can show
    /// what was applied instead of claiming zero.
    var appliedRotationDegrees: Double = 0

    init(
        image: UIImage,
        measurement: CardCenteringMeasurement,
        coordinateMapping: CardCenteringCoordinateMapping? = nil,
        appliedRotationDegrees: Double = 0,
        detectedSkewDegrees: Double? = nil,
        nativeSourceData: Data? = nil
    ) {
        self.image = image
        self.measurement = measurement
        self.coordinateMapping = coordinateMapping
        self.appliedRotationDegrees = appliedRotationDegrees
        self.detectedSkewDegrees = detectedSkewDegrees
        self.nativeSourceData = nativeSourceData
    }
}

enum CardCenteringInnerSource: String, Codable, Equatable {
    case scalarInner
    case visionPrintedInner
    case visionArtWindow
    case profile
    case registeredBackTemplate
    case frontBottomCandidate
    case none
}

#if DEBUG
/// Test-only observability for the profile detector. This deliberately carries
/// measurements out of the existing scoring path without changing a decision,
/// so metamorphic diagnostics can identify where a result diverges before an
/// algorithm experiment is attempted.
struct CardCenteringProfileCandidateDiagnostic: Codable, Equatable {
    let normalizedDepth: Double
    let score: Double
    let support: Double
}

struct CardCenteringProfileDiagnostic: Codable, Equatable {
    let side: String
    let workingWidth: Int
    let workingHeight: Int
    let cardWidthWorkingPx: Double
    let cardHeightWorkingPx: Double
    let sampleRadiusPixels: Double
    let sampleRadiusNormalized: Double
    let normalizedDepthStart: Double
    let normalizedDepthEnd: Double
    let samplesAlongEdge: Int
    let maxIndex: Int
    let normalizedDepths: [Double]
    let scores: [Double]
    let supports: [Double]
    let baseline: Double
    let mad: Double
    let threshold: Double
    let thresholdCandidates: [CardCenteringProfileCandidateDiagnostic]
    let shallowCandidates: [CardCenteringProfileCandidateDiagnostic]
    let selectedIndex: Int
    let selectedNormalizedDepthBeforeRefinement: Double
    let selectedNormalizedDepthAfterRefinement: Double
    let outerQuadWorking: CardCenteringQuad
    let distanceScale: Double
}

struct CardCenteringStageTimingDiagnostic: Codable, Equatable {
    let decodeOrientationDownscale: Double
    let colorPreparation: Double
    let visionRequests: Double
    let scalarFields: Double
    let outerCandidateRefinement: Double
    let innerCandidateGeneration: Double
    let jointSelection: Double
    let rectification: Double
    let resultConstruction: Double

    var total: Double {
        decodeOrientationDownscale
            + colorPreparation
            + visionRequests
            + scalarFields
            + outerCandidateRefinement
            + innerCandidateGeneration
            + jointSelection
            + rectification
            + resultConstruction
    }
}

struct CardCenteringAnalysisDiagnostic: Codable, Equatable {
    let stageTimings: CardCenteringStageTimingDiagnostic
    /// Positional ratio spread is diagnostic evidence only. It is not a
    /// confidence input and cannot establish that the selected edges are the
    /// physical card edges.
    let positionalConsistency: CardCenteringPositionalConsistency?
    let scalarOuterAgreesWithVision: Bool
    let scalarPinned: Bool?
    let outlineHasInner: Bool
    let innerSource: CardCenteringInnerSource
    let profileDisposition: String
    let visionOuterQuad: CardCenteringQuad?
    let scalarOuter: CardCenteringEdges?
    let scalarInner: CardCenteringEdges?
    let scalarOutlineQuad: CardCenteringQuad?
    let selectedOuterSource: String
    let selectedSleeveAmbiguity: Double
    let proposedOuterQuad: CardCenteringQuad?
    let refinedOuterQuad: CardCenteringQuad?
    let outerRefinementAccepted: Bool
    /// Also included in jointSelection wall time; do not add twice to total.
    var nativeLocalRefinementSeconds: Double? = nil
    var visionRequestFailure: String? = nil
}

struct CardCenteringProfileFailureDiagnostic: Codable, Equatable {
    let side: String?
    let reason: String
    let workingWidth: Int
    let workingHeight: Int
    let cardWidthWorkingPx: Double
    let cardHeightWorkingPx: Double
    let innerWidthWorkingPx: Double?
    let innerHeightWorkingPx: Double?
    let innerAspect: Double?
    let profileSupport: Double?
}

struct CardCenteringOuterRefinementDiagnostic: Codable, Equatable {
    let side: String
    let acceptedOffsets: [Double]
    let acceptedStrengths: [Double]
    let acceptedTransitionWidths: [Double]
    let acceptedContrastDeltas: [Double]
    let minimumAccepted: Int
    let maximumLocalOffset: Double
    let maximumTransitionWidth: Double
    let offsetMedian: Double?
    let offsetMAD: Double?
    let rejectionDistance: Double?
    let accepted: Bool
    let reason: String?
}

/// Candidate-level evidence for the revision-E perception spike. The analyzer
/// never reads this data when making a decision; it exists so the evaluation
/// harness can distinguish missing semantic candidates from a bad selector.
struct CardCenteringCandidateDiagnostic: Codable, Equatable {
    let family: String
    let side: String
    let source: String
    /// Pixel coordinates in the prepared detector image. These are the exact
    /// coordinates used by the proposing stage before the harness maps them
    /// back to oriented source pixels.
    let workingGeometry: [CardCenteringPoint]
    /// Oriented source-pixel coordinates derived from the exposed coordinate
    /// mapping. This is intentionally carried separately from working pixels:
    /// candidate recall must not depend on an evaluator guessing a scale.
    let nativeGeometry: [CardCenteringPoint]
    let normalizedGeometry: [CardCenteringPoint]
    let support: Double
    let transitionStrength: Double
    let transitionWidth: Double?
    let baseline: Double?
    let mad: Double?
    let threshold: Double?
    let proposedSemanticRole: String
    let selected: Bool
    let rejectionReason: String?
}

struct CardCenteringCandidateLedgerDiagnostic: Codable, Equatable {
    let workingWidth: Int
    let workingHeight: Int
    let selectedOuterSource: String
    let selectedInnerSource: CardCenteringInnerSource
    let candidates: [CardCenteringCandidateDiagnostic]
}

/// DEBUG-only evidence for the registered-back identity gate. The analyzer
/// never reads this record; it exists to measure both positive and negative
/// classes before the gate is extended.
struct CardCenteringBackIdentityDiagnostic: Codable, Equatable {
    let winner: String
    let pokemonScore: Double
    let magicScore: Double
    let winnerScore: Double
    let runnerUpScore: Double
    let identityMargin: Double
    let edgeBlueDominance: Double
    let centreBrightness: Double
    let lowerWarmth: Double
    let topBlueDominance: Double
    let centralPatchBrightness: Double
    let centralPatchWarmth: Double
    let scoreGatePassed: Bool
    let marginGatePassed: Bool
    let secondaryGatePassed: Bool
    let fullAcceptanceGatePassed: Bool
}

/// DEBUG-only evidence for the single bounded REQ-044 selector attempt. The
/// selector is deliberately switchable so its development result cannot become
/// an automatic-release claim without the remaining REQ-045 gates.
struct CardCenteringJointSelectionDiagnostic: Codable, Equatable {
    let baselineAspect: Double
    let selectedAspect: Double?
    let baselineScore: Double
    let selectedScore: Double?
    let selectedDepth: Double?
    let candidateCount: Int
    let accepted: Bool
    let rejectionReason: String?
}
#endif

/// Native port of the tuned Python centering detector. It scores long color
/// transitions instead of isolated details, separates the physical card from
/// a scanner background, then uses the top border as the reference when
/// choosing plausible left, right, and bottom frame edges.
enum CardCenteringAnalyzer {
    /// Numerical knobs used by the scalar/profile evidence paths. Production
    /// always uses `productionDefaults`; DEBUG sensitivity runs may inject a
    /// complete value object so perturbations never require editing defaults.
    struct NumericalParameters: Codable, Equatable {
        var scalarSmoothingRadius: Int
        var scalarPeakThresholdFraction: Double
        var profileRadiusNormalized: Double
        var profileSupportThresholdFraction: Double
        var profileBaselineMADFloor: Double
        var profileThresholdFloor: Double
        var profileStrongCandidateFraction: Double

        static let productionDefaults = NumericalParameters(
            scalarSmoothingRadius: 2,
            scalarPeakThresholdFraction: 0.12,
            profileRadiusNormalized: 0.0015,
            profileSupportThresholdFraction: 0.75,
            profileBaselineMADFloor: 0.75,
            profileThresholdFloor: 2.5,
            profileStrongCandidateFraction: 0.72
        )

        init(
            scalarSmoothingRadius: Int,
            scalarPeakThresholdFraction: Double,
            profileRadiusNormalized: Double,
            profileSupportThresholdFraction: Double,
            profileBaselineMADFloor: Double,
            profileThresholdFloor: Double,
            profileStrongCandidateFraction: Double
        ) {
            self.scalarSmoothingRadius = scalarSmoothingRadius
            self.scalarPeakThresholdFraction = scalarPeakThresholdFraction
            self.profileRadiusNormalized = profileRadiusNormalized
            self.profileSupportThresholdFraction = profileSupportThresholdFraction
            self.profileBaselineMADFloor = profileBaselineMADFloor
            self.profileThresholdFloor = profileThresholdFloor
            self.profileStrongCandidateFraction = profileStrongCandidateFraction
        }

        var isValid: Bool {
            scalarSmoothingRadius >= 0
                && scalarPeakThresholdFraction.isFinite
                && (0...1).contains(scalarPeakThresholdFraction)
                && profileRadiusNormalized.isFinite
                && profileRadiusNormalized > 0
                && profileRadiusNormalized <= 0.05
                && profileSupportThresholdFraction.isFinite
                && (0...1).contains(profileSupportThresholdFraction)
                && profileBaselineMADFloor.isFinite
                && profileBaselineMADFloor >= 0
                && profileThresholdFloor.isFinite
                && profileThresholdFloor >= 0
                && profileStrongCandidateFraction.isFinite
                && profileStrongCandidateFraction > 0
                && profileStrongCandidateFraction <= 1
        }

        func replacing(
            scalarSmoothingRadius: Int? = nil,
            scalarPeakThresholdFraction: Double? = nil,
            profileRadiusNormalized: Double? = nil,
            profileSupportThresholdFraction: Double? = nil,
            profileBaselineMADFloor: Double? = nil,
            profileThresholdFloor: Double? = nil,
            profileStrongCandidateFraction: Double? = nil
        ) -> NumericalParameters {
            NumericalParameters(
                scalarSmoothingRadius: scalarSmoothingRadius ?? self.scalarSmoothingRadius,
                scalarPeakThresholdFraction: scalarPeakThresholdFraction ?? self.scalarPeakThresholdFraction,
                profileRadiusNormalized: profileRadiusNormalized ?? self.profileRadiusNormalized,
                profileSupportThresholdFraction: profileSupportThresholdFraction ?? self.profileSupportThresholdFraction,
                profileBaselineMADFloor: profileBaselineMADFloor ?? self.profileBaselineMADFloor,
                profileThresholdFloor: profileThresholdFloor ?? self.profileThresholdFloor,
                profileStrongCandidateFraction: profileStrongCandidateFraction ?? self.profileStrongCandidateFraction
            )
        }
    }

#if DEBUG
    /// Controlled interpretation experiment. These broad layout regions are
    /// supplied knowledge, not automatically recognized identity or ground truth.
    /// No production entry point enables this probe or changes its proposal.
    enum ReferenceWindowPlan: String, Codable {
        case perimeterPrintedFrame, landscapeArtworkWindow

        fileprivate var bands: [ClosedRange<Double>] {
            switch self {
            case .perimeterPrintedFrame:
                return Array(repeating: 0.02...0.09, count: 4)
            case .landscapeArtworkWindow:
                // left, top, right, bottom; fractions inward from physical cut.
                return [0.04...0.12, 0.08...0.18, 0.04...0.12, 0.36...0.50]
            }
        }

        fileprivate func alongEdgeBand(side: Int) -> ClosedRange<Double>? {
            // The artwork occupies only the upper part of the card. Sample
            // inside its broad shared span, excluding title and type banners.
            self == .landscapeArtworkWindow && (side == 0 || side == 2) ? 0.20...0.48 : nil
        }
    }

    struct ReferenceWindowProbe: Codable {
        let plan: ReferenceWindowPlan
        let inputSHA256: String
        let outerNative: CardCenteringQuad
        let innerNative: CardCenteringQuad?
        let hasCurvedEdge: Bool
        let candidates: [CardCenteringBoundaryCandidate]
        let profiles: [CardCenteringProfileDiagnostic]
        let failures: [CardCenteringProfileFailureDiagnostic]
        private(set) var policy = "supplied_layout_control_only; not_automatic_identity; no_reporting"
    }

    /// A value snapshot of one diagnostic request. Callbacks run synchronously
    /// on the caller's executor; each invocation owns a separate ledger.
    struct Diagnostics: @unchecked Sendable {
        var profileDiagnosticSink: ((CardCenteringProfileDiagnostic) -> Void)?
        var analysisDiagnosticSink: ((CardCenteringAnalysisDiagnostic) -> Void)?
        var profileFailureDiagnosticSink: ((CardCenteringProfileFailureDiagnostic) -> Void)?
        var outerRefinementDiagnosticSink: ((CardCenteringOuterRefinementDiagnostic) -> Void)?
        var candidateLedgerDiagnosticSink: ((CardCenteringCandidateLedgerDiagnostic) -> Void)?
        var registeredBackIdentityDiagnosticSink: ((CardCenteringBackIdentityDiagnostic) -> Void)?
        var jointSelectionDiagnosticSink: ((CardCenteringJointSelectionDiagnostic) -> Void)?
        var frontBottomCandidateGenerationEnabled = true
        var jointSelectionEnabled = false
        var useReferenceCalculations = false
        fileprivate var referenceWindowPlan: ReferenceWindowPlan?
        /// Development-only until corpus, timing, native registration and
        /// independent visual gates pass. Never enables automatic reporting.
        var nativeLocalRefinementEnabled = false
        var nativeRefinementStrategy: CardCenteringNativeRefiner.Strategy = .legacySinglePeak

        func analyze(_ data: Data, rotationDegrees: Double = 0) throws -> CardCenteringAnalysis {
            try CardCenteringAnalyzer.$activeDiagnostics.withValue(DiagnosticContext(options: self)) {
                try CardCenteringAnalyzer.analyze(data, rotationDegrees: rotationDegrees)
            }
        }

        func analyzeForBenchmark(_ data: Data, workingMaxDimension: CGFloat, detectionMaxDimension: CGFloat? = nil) throws -> CardCenteringAnalysis {
            try CardCenteringAnalyzer.$activeDiagnostics.withValue(DiagnosticContext(options: self)) {
                try CardCenteringAnalyzer.analyzeForBenchmark(data, workingMaxDimension: workingMaxDimension, detectionMaxDimension: detectionMaxDimension)
            }
        }
    }

    private final class DiagnosticContext: @unchecked Sendable {
        let options: Diagnostics
        init(options: Diagnostics) { self.options = options }
    }

    @TaskLocal private static var activeDiagnostics: DiagnosticContext?
    @TaskLocal static var activePrintReference: CardCenteringPrintReference?
    @TaskLocal static var activePrintReferences: [CardCenteringPrintReference] = []
    @TaskLocal static var activeSelectiveBorderRepair = ProcessInfo.processInfo.arguments.contains("-ui_debug_selective_border_repair")
    @TaskLocal static var activeShadowContactSides: [CardCenteringPrecisionSide] =
        ProcessInfo.processInfo.arguments.contains("-ui_debug_shadow_contact_candidates") ? [.bottom] : []
    private static var profileDiagnosticSink: ((CardCenteringProfileDiagnostic) -> Void)? { activeDiagnostics?.options.profileDiagnosticSink }
    private static var analysisDiagnosticSink: ((CardCenteringAnalysisDiagnostic) -> Void)? { activeDiagnostics?.options.analysisDiagnosticSink }
    private static var profileFailureDiagnosticSink: ((CardCenteringProfileFailureDiagnostic) -> Void)? { activeDiagnostics?.options.profileFailureDiagnosticSink }
    private static var outerRefinementDiagnosticSink: ((CardCenteringOuterRefinementDiagnostic) -> Void)? { activeDiagnostics?.options.outerRefinementDiagnosticSink }
    private static var candidateLedgerDiagnosticSink: ((CardCenteringCandidateLedgerDiagnostic) -> Void)? { activeDiagnostics?.options.candidateLedgerDiagnosticSink }
    private static var registeredBackIdentityDiagnosticSink: ((CardCenteringBackIdentityDiagnostic) -> Void)? { activeDiagnostics?.options.registeredBackIdentityDiagnosticSink }
    private static var jointSelectionDiagnosticSink: ((CardCenteringJointSelectionDiagnostic) -> Void)? { activeDiagnostics?.options.jointSelectionDiagnosticSink }
    private static var frontBottomCandidateGenerationEnabled: Bool { activeDiagnostics?.options.frontBottomCandidateGenerationEnabled ?? false }
    private static var jointSelectionEnabled: Bool { activeDiagnostics?.options.jointSelectionEnabled ?? false }
    private static var useReferenceCalculations: Bool { activeDiagnostics?.options.useReferenceCalculations ?? false }
#endif

    private typealias Pixel = TCSCenteringPixel

    private struct Candidate {
        let position: Int
        let strength: Float
        let support: Float
    }

    private struct CandidateSet {
        let candidates: [Candidate]
        let baseline: Float
        let mad: Float
        let threshold: Float
    }

    private final class EvidenceContext: @unchecked Sendable {
        var ledger: CandidateLedger?
        var visionFailure: String?
    }
    @TaskLocal private static var activeEvidence: EvidenceContext?
    private static var activeCandidateLedger: CandidateLedger? { activeEvidence?.ledger }

    private struct CandidateLedgerEntry {
        let family: String
        let side: String
        let source: String
        let workingGeometry: [CardCenteringPoint]
        let support: Double
        let transitionStrength: Double
        let transitionWidth: Double?
        let baseline: Double?
        let mad: Double?
        let threshold: Double?
        let proposedSemanticRole: String
        var selected: Bool
        var rejectionReason: String?
        var observedPoints: [CardCenteringPoint]?
        var polarity: Double?
    }

    private final class CandidateLedger {
        let workingWidth: Int
        let workingHeight: Int
        var entries: [CandidateLedgerEntry] = []

        init(workingWidth: Int, workingHeight: Int) {
            self.workingWidth = workingWidth
            self.workingHeight = workingHeight
        }

        func append(
            family: String,
            side: String,
            source: String,
            workingGeometry: [CardCenteringPoint],
            support: Double,
            transitionStrength: Double,
            transitionWidth: Double? = nil,
            baseline: Double? = nil,
            mad: Double? = nil,
            threshold: Double? = nil,
            proposedSemanticRole: String,
            selected: Bool,
            rejectionReason: String? = nil,
            observedPoints: [CardCenteringPoint]? = nil,
            polarity: Double? = nil
        ) {
            entries.append(CandidateLedgerEntry(
                family: family,
                side: side,
                source: source,
                workingGeometry: workingGeometry,
                support: support,
                transitionStrength: transitionStrength,
                transitionWidth: transitionWidth,
                baseline: baseline,
                mad: mad,
                threshold: threshold,
                proposedSemanticRole: proposedSemanticRole,
                selected: selected,
                rejectionReason: rejectionReason,
                observedPoints: observedPoints,
                polarity: polarity
            ))
        }

        func markSelected(
            family: String,
            side: String,
            source: String,
            workingGeometry: [CardCenteringPoint]
        ) {
            for index in entries.indices where entries[index].family == family
                && entries[index].side == side
                && entries[index].source == source {
                entries[index].selected = entries[index].workingGeometry == workingGeometry
                entries[index].rejectionReason = entries[index].selected
                    ? nil
                    : "joint_shape_prior"
            }
        }

        func evidence(nativeMapping: CardCenteringCoordinateMapping) -> [CardCenteringBoundaryCandidate] {
            entries.enumerated().compactMap { index, entry in
                guard let frame = CardCenteringPrecisionFrame(rawValue: entry.family),
                      let side = CardCenteringPrecisionSide(rawValue: entry.side),
                      let first = entry.workingGeometry.first, let last = entry.workingGeometry.last else { return nil }
                let line = CardCenteringNativeLine(start: nativeMapping.nativePoint(fromWorking: first),
                    end: nativeMapping.nativePoint(fromWorking: last))
                guard line.isValid else { return nil }
                let role: CardCenteringBoundaryRole
                switch entry.proposedSemanticRole {
                case "physical_outer_candidate": role = .physicalCut
                case "sleeve_outer_candidate": role = .sleeveOrSlab
                case "printed_border": role = .printedBorder
                case "art_window": role = .artwork
                default: role = .unknown
                }
                let isProfile = entry.source.contains("gradient") || entry.source.contains("profile")
                    || entry.source.hasPrefix("registered_back_template")
                let nativeSamples = entry.observedPoints?.map(nativeMapping.nativePoint(fromWorking:))
                let residual = nativeSamples.flatMap { points -> Double? in
                    guard !points.isEmpty else { return nil }
                    let dx = line.end.x - line.start.x, dy = line.end.y - line.start.y
                    return sqrt(points.reduce(0) { sum, point in
                        let distance = (dx * (point.y - line.start.y) - dy * (point.x - line.start.x)) / hypot(dx, dy)
                        return sum + distance * distance
                    } / Double(points.count))
                }
                return CardCenteringBoundaryCandidate(id: "candidate-\(index)", frame: frame, side: side,
                    nativeLine: line, source: entry.source, proposedRole: role,
                    competingRoles: frame == .outer ? [.physicalCut, .shadow, .sleeveOrSlab] : [.printedBorder, .artwork, .unknown],
                    signal: entry.source.hasPrefix("vision") ? "rectangle_observation" : entry.source,
                    strength: isProfile ? entry.transitionStrength : nil,
                    polarity: entry.polarity, coverage: isProfile ? entry.support : nil, fitResidualNativePixels: residual,
                    sampleBands: isProfile ? [.init(start: line.start, end: line.end, sampleCount: nativeSamples?.count)] : [],
                    exclusions: entry.rejectionReason.map { [.init(role: role, reason: $0)] } ?? [],
                    selectionReason: .competingCandidate,
                    reason: entry.rejectionReason ?? "stage_proposal_requires_semantic_review",
                    observedPoints: nativeSamples)
            }
        }

        #if DEBUG
        func diagnostic(
            nativeMapping: CardCenteringCoordinateMapping,
            selectedOuterSource: String,
            selectedInnerSource: CardCenteringInnerSource
        ) -> CardCenteringCandidateLedgerDiagnostic {
            func normalized(_ point: CardCenteringPoint) -> CardCenteringPoint {
                CardCenteringPoint(
                    x: point.x / Double(max(workingWidth, 1)),
                    y: point.y / Double(max(workingHeight, 1))
                )
            }

            return CardCenteringCandidateLedgerDiagnostic(
                workingWidth: workingWidth,
                workingHeight: workingHeight,
                selectedOuterSource: selectedOuterSource,
                selectedInnerSource: selectedInnerSource,
                candidates: entries.map { entry in
                    CardCenteringCandidateDiagnostic(
                        family: entry.family,
                        side: entry.side,
                        source: entry.source,
                        workingGeometry: entry.workingGeometry,
                        nativeGeometry: entry.workingGeometry.map(nativeMapping.nativePoint(fromWorking:)),
                        normalizedGeometry: entry.workingGeometry.map(normalized),
                        support: entry.support,
                        transitionStrength: entry.transitionStrength,
                        transitionWidth: entry.transitionWidth,
                        baseline: entry.baseline,
                        mad: entry.mad,
                        threshold: entry.threshold,
                        proposedSemanticRole: entry.proposedSemanticRole,
                        selected: entry.selected,
                        rejectionReason: entry.rejectionReason
                    )
                }
            )
        }
        #endif
    }

    #if DEBUG
    private struct StageTimingAccumulator {
        var decodeOrientationDownscale = 0.0
        var colorPreparation = 0.0
        var visionRequests = 0.0
        var scalarFields = 0.0
        var outerCandidateRefinement = 0.0
        var innerCandidateGeneration = 0.0
        var jointSelection = 0.0
        var rectification = 0.0
        var resultConstruction = 0.0

        func snapshot() -> CardCenteringStageTimingDiagnostic {
            CardCenteringStageTimingDiagnostic(
                decodeOrientationDownscale: decodeOrientationDownscale,
                colorPreparation: colorPreparation,
                visionRequests: visionRequests,
                scalarFields: scalarFields,
                outerCandidateRefinement: outerCandidateRefinement,
                innerCandidateGeneration: innerCandidateGeneration,
                jointSelection: jointSelection,
                rectification: rectification,
                resultConstruction: resultConstruction
            )
        }
    }
#endif

    private struct CardOutline {
        let edges: CardCenteringEdges
        let quad: CardCenteringQuad
        let innerQuad: CardCenteringQuad?
        let innerReference: CardCenteringInnerReference
        let innerSupport: Double
        /// Positive means the card's top edge slopes down from left to right.
        let skewDegrees: Double
        /// Whether opposite sides support a trustworthy rectification.
        let edgesAreParallel: Bool
        /// A normalized measure of how much long-edge support the outline has.
        let edgeSupport: Double
        /// Evidence that another rectangle surrounds the selected card.
        let sleeveAmbiguity: Double
        let usesVision: Bool
    }

    private struct ScalarDetection {
        let rgb: [Pixel]
        let lab: [Pixel]
        let evidenceWidth: Int
        let evidenceHeight: Int
        let outputScaleX: Double
        let outputScaleY: Double
        let borderColor: UIColor
        let outline: CardOutline?
        let outer: CardCenteringEdges
        let inner: CardCenteringEdges
        let pinned: Bool
    }

    /// Skew below this is left alone: it is within the noise of the edge fit,
    /// and re-rendering costs a resample for no measurable gain.
    private static let minimumCorrectableSkew = 0.35
    /// Beyond this the card is not merely skewed, and a blind rotation would be
    /// a guess. The measurement is still returned, at the given rotation.
    private static let maximumCorrectableSkew = 25.0
    static func analyze(_ data: Data, rotationDegrees: Double = 0) throws -> CardCenteringAnalysis {
        guard rotationDegrees.isFinite else { throw CardCenteringAnalyzerError.renderFailed }
        // Only an automatic pass may straighten the card. Once the person has
        // touched the rotation control, that value is the answer.
        return try analyze(data, rotationDegrees: rotationDegrees, correctingSkew: rotationDegrees == 0)
    }

#if DEBUG
    /// Benchmark-only entry point for the resolution/latency curve. Keeping
    /// this separate from the product API prevents a test setting from
    /// changing the normal 1,200-pixel production path.
    static func analyzeForBenchmark(
        _ data: Data,
        workingMaxDimension: CGFloat,
        detectionMaxDimension: CGFloat? = nil
    ) throws -> CardCenteringAnalysis {
        guard workingMaxDimension.isFinite, workingMaxDimension > 20 else {
            throw CardCenteringAnalyzerError.renderFailed
        }
        if let detectionMaxDimension,
           !detectionMaxDimension.isFinite || detectionMaxDimension <= 20 || detectionMaxDimension > workingMaxDimension {
            throw CardCenteringAnalyzerError.renderFailed
        }
        return try analyze(
            data,
            rotationDegrees: 0,
            correctingSkew: true,
            workingMaxDimension: workingMaxDimension,
            detectionMaxDimension: detectionMaxDimension
        )
    }

    /// Reuses the actual profile fitter and the baseline physical-cut proposal.
    /// Decode before presentation rotation so the probe samples the same raster
    /// as production. The result is separate and cannot mutate reviewed frames.
    static func probeReferenceWindow(_ data: Data, baseline: CardCenteringAnalysis,
                                     plan: ReferenceWindowPlan) throws -> ReferenceWindowProbe {
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard baseline.measurement.inputRecord?.sha256 == sha,
              let source = UIImage(data: data),
              let prepared = prepare(source, rotationDegrees: 0, padding: .black, maxDimension: 1_200),
              let cg = prepared.cgImage,
              let baselineMapping = baseline.coordinateMapping else {
            throw CardCenteringAnalyzerError.renderFailed
        }
        let mapping = CardCenteringCoordinateMapping(
            orientedSourceSize: source.centeringRasterOrientation.orientedSize,
            workingSize: .init(width: Double(cg.width), height: Double(cg.height)))
        let outerNative = baselineMapping.nativeQuad(fromWorking: baseline.measurement.geometryOuterQuad)
        let lab = labPixels(from: try pixels(from: prepared))
        return scanReferenceWindow(plan: plan, sha: sha, outerNative: outerNative, mapping: mapping,
                                   lab: lab, width: cg.width, height: cg.height, recordProfiles: true)
    }

    private static func scanReferenceWindow(plan: ReferenceWindowPlan, sha: String, outerNative: CardCenteringQuad,
                                            mapping: CardCenteringCoordinateMapping, lab: [Pixel],
                                            width: Int, height: Int, recordProfiles: Bool) -> ReferenceWindowProbe {
        let outer = mapping.workingQuad(fromNative: outerNative)
        let ledger = CandidateLedger(workingWidth: width, workingHeight: height)
        var profiles: [CardCenteringProfileDiagnostic] = []
        var failures: [CardCenteringProfileFailureDiagnostic] = []
        var options = Diagnostics()
        options.referenceWindowPlan = plan
        if recordProfiles {
            options.profileDiagnosticSink = { profiles.append($0) }
            options.profileFailureDiagnosticSink = { failures.append($0) }
        }
        let evidence = EvidenceContext()
        evidence.ledger = ledger
        let result = Self.$activeDiagnostics.withValue(DiagnosticContext(options: options)) {
            Self.$activeEvidence.withValue(evidence) {
                innerQuadFromProfiles(pixels: lab, width: width, height: height,
                                      outer: outer, distanceScale: 1)
            }
        }
        return ReferenceWindowProbe(plan: plan, inputSHA256: sha, outerNative: outerNative,
            innerNative: result.map { mapping.nativeQuad(fromWorking: $0.quad) },
            hasCurvedEdge: result?.hasCurvedEdge ?? false, candidates: ledger.evidence(nativeMapping: mapping),
            profiles: profiles, failures: failures)
    }

    /// Exposes the actual production raster renderer for independent landmark
    /// tests, without detector decisions or an inverse-of-the-same-formula test.
    static func prepareRasterForCoordinateTest(_ source: UIImage, rotationDegrees: Double,
                                               maxDimension: CGFloat) -> (UIImage, CardCenteringCoordinateMapping)? {
        guard let unrotated = prepare(source, rotationDegrees: 0, padding: .black, maxDimension: maxDimension),
              let raw = unrotated.cgImage,
              let presented = prepare(unrotated, rotationDegrees: rotationDegrees, padding: .black, maxDimension: maxDimension),
              let cg = presented.cgImage else { return nil }
        return (presented, CardCenteringCoordinateMapping(orientedSourceSize: source.centeringRasterOrientation.orientedSize,
            workingSize: .init(width: Double(cg.width), height: Double(cg.height)), appliedRotationDegrees: rotationDegrees,
            unrotatedWorkingSize: .init(width: Double(raw.width), height: Double(raw.height))))
    }

    /// DEBUG-only entry point for REQ-050. It keeps the normal working
    /// resolution and production pipeline intact while injecting numerical
    /// parameters for a sensitivity sweep.
    static func analyzeForSensitivity(
        _ data: Data,
        parameters: NumericalParameters
    ) throws -> CardCenteringAnalysis {
        guard parameters.isValid else {
            throw CardCenteringAnalyzerError.renderFailed
        }
        return try analyze(
            data,
            rotationDegrees: 0,
            correctingSkew: true,
            numericalParameters: parameters
        )
    }
#endif

    private static func analyze(
        _ data: Data,
        rotationDegrees: Double,
        correctingSkew: Bool,
        padding: UIColor? = nil,
        workingMaxDimension: CGFloat = 1_200,
        detectionMaxDimension: CGFloat? = nil,
        numericalParameters: NumericalParameters = .productionDefaults
    ) throws -> CardCenteringAnalysis {
        try $activeEvidence.withValue(EvidenceContext()) {
            try analyzePass(data, rotationDegrees: rotationDegrees, correctingSkew: correctingSkew,
                padding: padding, workingMaxDimension: workingMaxDimension,
                detectionMaxDimension: detectionMaxDimension, numericalParameters: numericalParameters)
        }
    }

    private static func analyzePass(
        _ data: Data,
        rotationDegrees: Double,
        correctingSkew: Bool,
        padding: UIColor? = nil,
        workingMaxDimension: CGFloat = 1_200,
        detectionMaxDimension: CGFloat? = nil,
        numericalParameters: NumericalParameters = .productionDefaults
    ) throws -> CardCenteringAnalysis {
        // Auto-correction is a presentation transform applied after this one
        // detector pass. The old implementation rendered and re-analyzed the
        // image, which doubled both cost and the chance of measuring its padded
        // rotation wedges as card evidence.
#if DEBUG
        var stageTimings = StageTimingAccumulator()
        let decodeStart = CFAbsoluteTimeGetCurrent()
#endif
        try Task.checkCancellation()
        let detectionRotationDegrees = 0.0
        guard let source = UIImage(data: data),
              let prepared = prepare(
                  source,
                  rotationDegrees: detectionRotationDegrees,
                  padding: padding ?? .white,
                  maxDimension: workingMaxDimension
              ) else {
            throw CardCenteringAnalyzerError.unreadableImage
        }
        guard let preparedCGImage = prepared.cgImage else {
            throw CardCenteringAnalyzerError.renderFailed
        }
        let width = preparedCGImage.width
        let height = preparedCGImage.height
        guard width > 20, height > 20 else { throw CardCenteringAnalyzerError.renderFailed }
        try Task.checkCancellation()
        let candidateLedger = CandidateLedger(workingWidth: width, workingHeight: height)
        Self.activeEvidence?.ledger = candidateLedger
        var detectorMapping = CardCenteringCoordinateMapping(
            orientedSourceSize: source.centeringRasterOrientation.orientedSize,
            workingSize: CardCenteringSize(width: Double(width), height: Double(height)),
            appliedRotationDegrees: detectionRotationDegrees,
            unrotatedWorkingSize: CardCenteringSize(
                width: Double(width),
                height: Double(height)
            )
        )
        detectorMapping.rawRasterSize = source.centeringRasterOrientation.rawSize
        detectorMapping.rawEXIFOrientation = source.centeringRasterOrientation.exif

        // The benchmark can deliberately detect on a smaller image and refine
        // the selected edge on the full working image. The normal production
        // path leaves both values equal, so this is an explicit experiment,
        // not an accidental resolution change.
        let detectionImage: UIImage
        if let detectionMaxDimension,
           detectionMaxDimension < workingMaxDimension {
            guard let reduced = prepare(
                source,
                rotationDegrees: detectionRotationDegrees,
                padding: padding ?? .white,
                maxDimension: detectionMaxDimension
            ) else {
                throw CardCenteringAnalyzerError.renderFailed
            }
            detectionImage = reduced
        } else {
            detectionImage = prepared
        }
        guard let detectionCGImage = detectionImage.cgImage else {
            throw CardCenteringAnalyzerError.renderFailed
        }
        let detectionWidth = detectionCGImage.width
        let detectionHeight = detectionCGImage.height
        let detectionToWorkingX = Double(width) / Double(max(detectionWidth, 1))
        let detectionToWorkingY = Double(height) / Double(max(detectionHeight, 1))
#if DEBUG
        stageTimings.decodeOrientationDownscale += CFAbsoluteTimeGetCurrent() - decodeStart
        let visionStart = CFAbsoluteTimeGetCurrent()
#endif
        let visionOutline = visionCardOutline(
            image: detectionImage,
            width: detectionWidth,
            height: detectionHeight,
            ledgerScaleX: detectionToWorkingX,
            ledgerScaleY: detectionToWorkingY
        ).map {
            scaled($0, x: detectionToWorkingX, y: detectionToWorkingY)
        }
#if DEBUG
        stageTimings.visionRequests += CFAbsoluteTimeGetCurrent() - visionStart
        let scalarStart = CFAbsoluteTimeGetCurrent()
#endif
        // The scalar path is deliberately lazy. Vision supplies both physical
        // and printed quads for the common case; only a missing proposal or a
        // missing inner reference needs the older Lab/profile evidence. A
        // second, deliberately narrow escape hatch handles a Vision proposal
        // whose shape is not credible or whose outer edge nearly fills the
        // frame: those are the scanner-bed cases where the colour silhouette
        // has better physical-edge evidence. The scalar pass is never used to
        // replace a credible, nested sleeve/card proposal.
        let scalarNeeded = visionOutline == nil
            || visionOutline?.innerQuad == nil
            || visionOutline.map({ scalarValidationNeeded($0, width: width, height: height) }) == true
        try Task.checkCancellation()
        let scalar = scalarNeeded
            ? try scalarDetection(
                from: detectionImage,
                outputWidth: width,
                outputHeight: height,
                evidenceMaxDimension: detectionMaxDimension ?? workingMaxDimension,
                numericalParameters: numericalParameters
            )
            : nil
#if DEBUG
        stageTimings.scalarFields += CFAbsoluteTimeGetCurrent() - scalarStart
#endif
#if DEBUG
        let outerStart = CFAbsoluteTimeGetCurrent()
#endif
        var outline = preferredOutline(vision: visionOutline, scalar: scalar)
        try Task.checkCancellation()
        let proposedOuterQuad = outline?.quad ?? .axisAligned(CardCenteringEdges(
            left: 0,
            top: 0,
            right: width - 1,
            bottom: height - 1
        ))
        var refinedOuterQuad: CardCenteringQuad? = nil
        var workingRGBPixels: [Pixel]? = scalar.flatMap {
            $0.evidenceWidth == width && $0.evidenceHeight == height ? $0.rgb : nil
        }
        if let proposedOutline = outline, proposedOutline.usesVision {
            let rgbPixels = try workingRGBPixels ?? pixels(from: prepared)
            workingRGBPixels = rgbPixels
            let refined = refineOuterQuad(
                pixels: rgbPixels,
                width: width,
                height: height,
                outer: proposedOutline.quad
            )
            if let refined {
                refinedOuterQuad = refined
                outline = replacingOuterQuad(of: proposedOutline, with: refined)
            }
        }
#if DEBUG
        stageTimings.outerCandidateRefinement += CFAbsoluteTimeGetCurrent() - outerStart
#endif
        let outerRefinementAccepted = refinedOuterQuad != nil
        let outlineHasInner = outline.map { $0.innerQuad != nil } ?? false
        let selectedOuterSource: String
        if outline?.usesVision == true {
            selectedOuterSource = "vision"
        } else if outline != nil {
            selectedOuterSource = "scalar"
        } else if scalar != nil {
            selectedOuterSource = "scalar_fallback"
        } else {
            selectedOuterSource = "frame_fallback"
        }
        var notes: [String] = []
        if Self.activeEvidence?.visionFailure != nil {
            notes.append(CardCenteringDetectionNote.visionFailed)
        }
        if outline == nil {
            // The gradient scan below is a guess in exactly the conditions that
            // defeat the outline: a card that does not stand out from what it is
            // lying on, or one bled to the edges of the frame. Say so, rather
            // than letting a guess wear the same face as a measurement.
            notes.append(CardCenteringDetectionNote.outlineNotFound)
        }
        if let outline, !outline.edgesAreParallel {
            notes.append(CardCenteringDetectionNote.angledPhoto)
        }

        // Past the correctable range this is no longer a lean to be taken out;
        // it is a photo taken at an angle, and rotating by a fitted number would
        // be a guess. Rotation on this screen is a display adjustment and does
        // not re-run detection, so the person has to straighten the source.
        if let skew = outline?.skewDegrees, abs(skew) > maximumCorrectableSkew {
            notes.append(CardCenteringDetectionNote.stronglyRotated)
        }

        let outer = outline?.edges ?? scalar?.outer ?? CardCenteringEdges(
            left: 0,
            top: 0,
            right: width - 1,
            bottom: height - 1
        )
        if outline?.usesVision == false || outline == nil,
           scalar?.pinned == true,
           notes.isEmpty {
            notes.append(CardCenteringDetectionNote.borderEdgesNotFollowed)
        }

        let automaticRotation = correctingSkew
            ? ((outline?.skewDegrees).map { abs($0) >= minimumCorrectableSkew && abs($0) <= maximumCorrectableSkew ? -$0 : 0 } ?? 0)
            : rotationDegrees
        let presentationRotationDegrees = correctingSkew ? automaticRotation : rotationDegrees
#if DEBUG
        let presentationStart = CFAbsoluteTimeGetCurrent()
#endif
        let presentationImage: UIImage
        if abs(presentationRotationDegrees) >= 0.000_1 {
            presentationImage = prepare(
                prepared,
                rotationDegrees: presentationRotationDegrees,
                padding: scalar?.borderColor ?? .white,
                maxDimension: workingMaxDimension
            ) ?? prepared
        } else {
            presentationImage = prepared
        }
#if DEBUG
        stageTimings.decodeOrientationDownscale += CFAbsoluteTimeGetCurrent() - presentationStart
#endif
        guard let presentationCGImage = presentationImage.cgImage else {
            throw CardCenteringAnalyzerError.renderFailed
        }
        let rotationMapping: CardCenteringCoordinateMapping?
        if abs(presentationRotationDegrees) >= 0.000_1 {
            rotationMapping = CardCenteringCoordinateMapping(
                orientedSourceSize: CardCenteringSize(width: Double(width), height: Double(height)),
                workingSize: CardCenteringSize(
                    width: Double(presentationCGImage.width),
                    height: Double(presentationCGImage.height)
                ),
                appliedRotationDegrees: presentationRotationDegrees,
                unrotatedWorkingSize: CardCenteringSize(width: Double(width), height: Double(height))
            )
        } else {
            rotationMapping = nil
        }

        let unrotatedWorkingSize = CardCenteringSize(
            width: Double(width),
            height: Double(height)
        )
        var coordinateMapping = CardCenteringCoordinateMapping(
            orientedSourceSize: source.centeringRasterOrientation.orientedSize,
            workingSize: CardCenteringSize(
                width: Double(presentationCGImage.width),
                height: Double(presentationCGImage.height)
            ),
            appliedRotationDegrees: presentationRotationDegrees,
            unrotatedWorkingSize: unrotatedWorkingSize
        )
        coordinateMapping.rawRasterSize = source.centeringRasterOrientation.rawSize
        coordinateMapping.rawEXIFOrientation = source.centeringRasterOrientation.exif

        let detectedOuterQuad = outline?.quad ?? .axisAligned(outer)
#if DEBUG
        let innerBranchStart = CFAbsoluteTimeGetCurrent()
#endif
        var innerRGBPixels = workingRGBPixels
        if innerRGBPixels == nil, outline != nil || scalar != nil {
            let rgbPixels = try pixels(from: prepared)
            innerRGBPixels = rgbPixels
            workingRGBPixels = rgbPixels
        }
        let registeredBackTemplateResult: RegisteredBackTemplateResult?
        if (outline != nil || scalar != nil), let innerRGBPixels {
            registeredBackTemplateResult = registeredBackTemplate(
                pixels: innerRGBPixels,
                width: width,
                height: height,
                outer: detectedOuterQuad
            )
        } else {
            registeredBackTemplateResult = nil
        }
#if DEBUG
        var frontBottomCandidateResult: FrontBottomCandidateResult?
#endif
#if DEBUG
        stageTimings.innerCandidateGeneration += CFAbsoluteTimeGetCurrent() - innerBranchStart
#endif
        let usesFullResolutionRefinement = detectionMaxDimension.map {
            $0 < workingMaxDimension
        } == true
        let shouldUseWorkingProfile = usesFullResolutionRefinement
            || (outline?.usesVision == true && (scalar == nil || scalar?.pinned == true))
        let pinnedScalarHasCardShapedOutline = scalar?.pinned == true
            && scalar?.outline.map { scalarOutline in
                let measuredAspect = scalarOutline.quad.rectifiedAspectRatio
                let shortToLongAspect = measuredAspect > 1 ? 1 / measuredAspect : measuredAspect
                // A sleeve silhouette can be a few percent short or wide
                // after the scalar mask fit. Keep this broader than the
                // confidence aspect guard while excluding malformed shapes
                // such as a malformed half-height candidate.
                return abs(shortToLongAspect - (5.0 / 7.0)) / (5.0 / 7.0) <= 0.08
            } == true
        let profileWidthCoverage = pinnedScalarHasCardShapedOutline ? 0.80 : 0.85
        let profileHeightCoverage = pinnedScalarHasCardShapedOutline ? 0.80 : 0.88
        let profilePixels: [Pixel]?
#if DEBUG
        let profileColorStart = CFAbsoluteTimeGetCurrent()
#endif
        if registeredBackTemplateResult == nil, shouldUseWorkingProfile {
            if let scalar, scalar.evidenceWidth == width, scalar.evidenceHeight == height {
                profilePixels = scalar.lab
            } else {
                let rgbPixels = try workingRGBPixels ?? pixels(from: prepared)
                profilePixels = labPixels(from: rgbPixels)
            }
        } else {
            profilePixels = nil
        }
#if DEBUG
        stageTimings.colorPreparation += CFAbsoluteTimeGetCurrent() - profileColorStart
        let innerStart = CFAbsoluteTimeGetCurrent()
#endif
        let profileInnerResult: InnerProfileResult?
        if let profilePixels {
            // A pinned scalar search means its fixed-depth evidence reached a
            // limit; it does not mean the selected physical outer quad lacks
            // an inner reference. Evaluate the profile from that selected quad
            // in working pixels instead of throwing the evidence away because
            // the scalar and Vision estimators disagreed.
            profileInnerResult = innerQuadFromProfiles(
                pixels: profilePixels,
                width: width,
                height: height,
                outer: detectedOuterQuad,
                distanceScale: 1,
                minimumPortraitWidthCoverage: profileWidthCoverage,
                minimumPortraitHeightCoverage: profileHeightCoverage,
                numericalParameters: numericalParameters,
                ledgerScaleX: 1,
                ledgerScaleY: 1
            )
        } else if registeredBackTemplateResult == nil, let scalar, !scalar.pinned {
            let evidenceOuter = scaled(
                detectedOuterQuad,
                x: 1 / scalar.outputScaleX,
                y: 1 / scalar.outputScaleY
            )
            profileInnerResult = innerQuadFromProfiles(
                pixels: scalar.lab,
                width: scalar.evidenceWidth,
                height: scalar.evidenceHeight,
                outer: evidenceOuter,
                distanceScale: 1,
                minimumPortraitWidthCoverage: profileWidthCoverage,
                minimumPortraitHeightCoverage: profileHeightCoverage,
                numericalParameters: numericalParameters,
                ledgerScaleX: scalar.outputScaleX,
                ledgerScaleY: scalar.outputScaleY
            ).map {
                InnerProfileResult(
                    quad: scaled($0.quad, x: scalar.outputScaleX, y: scalar.outputScaleY),
                    support: $0.support,
                    hasCurvedEdge: $0.hasCurvedEdge,
                    inferredSide: $0.inferredSide,
                    usedSegmentedRecovery: $0.usedSegmentedRecovery
                )
            }
        } else {
            profileInnerResult = nil
        }
#if DEBUG
        if Self.frontBottomCandidateGenerationEnabled,
           registeredBackTemplateResult == nil,
           let innerRGBPixels,
           outline != nil || scalar != nil {
            // This pass only proposes semantic art-window candidates. Its
            // alternatives remain observational until the role-specific
            // joint selector is addressed after REQ-042 recall is complete.
            frontBottomCandidateResult = frontBottomCandidateGenerator(
                pixels: innerRGBPixels,
                width: width,
                height: height,
                outer: detectedOuterQuad
            )
        }
#endif
#if DEBUG
        stageTimings.innerCandidateGeneration += CFAbsoluteTimeGetCurrent() - innerStart
        let selectionStart = CFAbsoluteTimeGetCurrent()
#endif
        var detectedInnerQuad: CardCenteringQuad?
        var detectedInnerReference: CardCenteringInnerReference
        var detectedInnerSupport: Double
        var innerSource: CardCenteringInnerSource
        let fittedOuterEdges = detectedOuterQuad.projectedEdges
        let fittedOuterWidth = Double(max(fittedOuterEdges.right - fittedOuterEdges.left, 1))
        let fittedOuterHeight = Double(max(fittedOuterEdges.bottom - fittedOuterEdges.top, 1))
        let scalarOuterAgreesWithVision: Bool
        if let scalar {
            let edgeErrors = [
                abs(scalar.outer.left - fittedOuterEdges.left),
                abs(scalar.outer.right - fittedOuterEdges.right),
                abs(scalar.outer.top - fittedOuterEdges.top),
                abs(scalar.outer.bottom - fittedOuterEdges.bottom)
            ]
            scalarOuterAgreesWithVision = Double(edgeErrors[0]) / fittedOuterWidth <= 0.02
                && Double(edgeErrors[1]) / fittedOuterWidth <= 0.02
                && Double(edgeErrors[2]) / fittedOuterHeight <= 0.02
                && Double(edgeErrors[3]) / fittedOuterHeight <= 0.02
        } else {
            scalarOuterAgreesWithVision = false
        }
        let scalarMappedInner: CardCenteringQuad? = scalar.map {
            innerQuad(
                from: $0.inner,
                relativeTo: $0.outer,
                in: detectedOuterQuad
            )
        }
        let preferProfileOverScalar: Bool = {
            guard let profile = profileInnerResult, profile.inferredSide == nil else { return false }
            if profile.usedSegmentedRecovery { return true }
            guard let scalarMappedInner else { return false }
            return hasAnomalousInteriorSnap(outer: detectedOuterQuad, inner: scalarMappedInner)
                && !hasAnomalousInteriorSnap(outer: detectedOuterQuad, inner: profile.quad)
        }()
        if let registeredBackTemplateResult {
            detectedInnerQuad = registeredBackTemplateResult.quad
            detectedInnerReference = .printedBorder
            detectedInnerSupport = registeredBackTemplateResult.support
            innerSource = .registeredBackTemplate
        } else if let scalar, !scalar.pinned, outlineHasInner, scalarOuterAgreesWithVision,
                  let scalarMappedInner, !preferProfileOverScalar {
            // A complete scalar pass has an independently fitted colour edge
            // for every side. Prefer that evidence over a Vision rectangle
            // when the latter is merely a printed box or an artwork detail.
            // This is also the legacy recovery path for low-contrast synthetic
            // cards, where Vision's proposal is consistently a few pixels
            // inside the physical border.
            detectedInnerQuad = scalarMappedInner
            detectedInnerReference = .artWindow
            detectedInnerSupport = 0.5
            innerSource = .scalarInner
        } else if let profileInnerResult, profileInnerResult.inferredSide == nil {
            detectedInnerQuad = profileInnerResult.quad
            detectedInnerReference = .artWindow
            detectedInnerSupport = profileInnerResult.support
            innerSource = .profile
            if profileInnerResult.hasCurvedEdge {
                notes.append(CardCenteringDetectionNote.curvedPrintedBorder)
            }
        } else if let innerQuad = outline?.innerQuad {
            detectedInnerQuad = innerQuad
            detectedInnerReference = outline?.innerReference ?? .printedBorder
            detectedInnerSupport = outline?.innerSupport ?? 0.8
            switch outline?.innerReference {
            case .some(.printedBorder):
                innerSource = .visionPrintedInner
            case .some(.artWindow):
                innerSource = .visionArtWindow
            case .some(.none), nil:
                innerSource = .none
            }
        } else if let scalar,
                  scalarInnerFallbackIsUsable(scalar) {
            // Preserve the scalar path's independently measured inner edge when
            // it also won the physical-edge arbitration. A profile fit can be
            // unavailable on a flat or low-resolution card even though the
            // four per-side gradient candidates are valid.
            detectedInnerQuad = .axisAligned(scalar.inner)
            detectedInnerReference = .artWindow
            detectedInnerSupport = 0.5
            innerSource = .scalarInner
        } else if let profileInnerResult {
            // 3-of-4 partial profile recovery: only used when neither Vision nor
            // scalar produced a complete 4-sided inner frame, so a user still gets
            // 3 accurate starting edges instead of starting from scratch.
            detectedInnerQuad = profileInnerResult.quad
            detectedInnerReference = .artWindow
            detectedInnerSupport = profileInnerResult.support
            innerSource = .profile
            if profileInnerResult.hasCurvedEdge {
                notes.append(CardCenteringDetectionNote.curvedPrintedBorder)
            }
            if profileInnerResult.inferredSide != nil {
                notes.append("One inner edge was estimated from the opposite border. Check and adjust if needed.")
            }
        } else {
            detectedInnerQuad = nil
            detectedInnerReference = .none
            detectedInnerSupport = 0
            innerSource = .none
        }
#if DEBUG
        if Self.jointSelectionEnabled,
           registeredBackTemplateResult == nil,
           let frontBottomCandidateResult,
           let baselineInner = detectedInnerQuad,
           let selected = jointSelectFrontBottomCandidate(
               baseline: baselineInner,
               outer: detectedOuterQuad,
               candidates: frontBottomCandidateResult.alternatives
           ) {
            detectedInnerQuad = selected.quad
            detectedInnerReference = .artWindow
            detectedInnerSupport = selected.candidate.support
            innerSource = .frontBottomCandidate
            if let candidateLedger = Self.activeCandidateLedger {
                candidateLedger.markSelected(
                    family: "inner",
                    side: "bottom",
                    source: "front.art_window.bottom_generator",
                    workingGeometry: selected.candidate.geometry
                )
            }
        }
#endif
        if detectedInnerQuad == nil, !notes.contains(where: { $0.contains("inner reference") }) {
            notes.append(CardCenteringDetectionNote.noGradeableInnerReference)
        }
        try Task.checkCancellation()
#if DEBUG
        var nativeEvidence: [CardCenteringNativeSideEvidence]? = nil
        var nativeLocalRefinementSeconds: Double? = nil
        if Self.activeDiagnostics?.options.nativeLocalRefinementEnabled == true,
           let selected = detectedInnerQuad {
            let nativeStart = CFAbsoluteTimeGetCurrent()
            let nativeMapping = CardCenteringCoordinateMapping(
                orientedSourceSize: source.centeringRasterOrientation.orientedSize,
                workingSize: CardCenteringSize(width: Double(width), height: Double(height)))
            let coarseSeeds = candidateLedger.diagnostic(nativeMapping: nativeMapping,
                selectedOuterSource: selectedOuterSource, selectedInnerSource: innerSource).candidates.compactMap { candidate -> CardCenteringNativeRefiner.Seed? in
                guard innerSource == .profile || innerSource == .scalarInner,
                      candidate.family == "inner", candidate.source == "profile.normalized_gradient",
                      candidate.rejectionReason != "outside_gradeable_shallow_band",
                      candidate.nativeGeometry.count == 2,
                      let side = CardCenteringPrecisionSide(rawValue: candidate.side) else { return nil }
                return .init(side: side, geometryOrientedNative: candidate.nativeGeometry,
                    source: "existing_coarse_profile_alternative")
            }
            let refined = CardCenteringNativeRefiner.refine(source: source,
                outer: nativeMapping.nativeQuad(fromWorking: detectedOuterQuad),
                inner: nativeMapping.nativeQuad(fromWorking: selected),
                strategy: Self.activeDiagnostics?.options.nativeRefinementStrategy ?? .legacySinglePeak,
                coarseSeeds: coarseSeeds)
            nativeLocalRefinementSeconds = CFAbsoluteTimeGetCurrent() - nativeStart
            nativeEvidence = refined.evidence
            if let accepted = refined.inner {
                detectedInnerQuad = nativeMapping.workingQuad(fromNative: accepted)
            }
            let ambiguousSides = refined.evidence.filter { $0.alternativeSeparationNativePixels != nil && $0.frame == "outer" }.map(\.side)
            if !ambiguousSides.isEmpty {
                notes.append(CardCenteringDetectionNote.edgeShadowOverlap(sides: ambiguousSides))
            }
            if refined.inner == nil {
                notes.append(CardCenteringDetectionNote.nativeRefinementUnsupported)
            }
        }
#endif
        let finalOuterQuad: CardCenteringQuad
        let finalInnerQuad: CardCenteringQuad?
        // Outer and inner geometry are selected in one detector pass. After
        // automatic presentation correction, transform that same pair instead
        // of re-running the profile search on resampled pixels; a second search
        // can select a nearby artwork transition and change the ratio.
        let finalInnerSupport: Double
        if let rotationMapping {
            finalOuterQuad = rotationMapping.workingQuad(fromNative: detectedOuterQuad)
            finalInnerQuad = detectedInnerQuad.map(rotationMapping.workingQuad(fromNative:))
            finalInnerSupport = detectedInnerSupport
        } else {
            finalOuterQuad = detectedOuterQuad
            finalInnerQuad = detectedInnerQuad
            finalInnerSupport = detectedInnerSupport
        }
#if DEBUG
        stageTimings.jointSelection += CFAbsoluteTimeGetCurrent() - selectionStart
        let rectificationStart = CFAbsoluteTimeGetCurrent()
#endif
        let finalRectification = CardCenteringRectification(outerQuad: finalOuterQuad)
#if DEBUG
        stageTimings.rectification += CFAbsoluteTimeGetCurrent() - rectificationStart
        let resultStart = CFAbsoluteTimeGetCurrent()
#endif

        let automaticConfidence = confidence(
            outline: outline,
            outer: finalOuterQuad,
            inner: finalInnerQuad,
            innerSupport: finalInnerSupport,
            innerIsApproximation: innerSource == .profile
                && (profileInnerResult?.hasCurvedEdge == true || profileInnerResult?.inferredSide != nil),
            notes: notes,
            rectification: finalRectification
        )
        let referenceDefinition: CardCenteringReferenceDefinition
        switch registeredBackTemplateResult?.identifier {
        case "pokemon-back-classic-v1": referenceDefinition = .pokemonClassicBack
        case "magic-back-classic-v1": referenceDefinition = .magicClassicBack
        default: referenceDefinition = finalInnerQuad == nil ? .unavailable : .unverified
        }
        var candidates = candidateLedger.evidence(nativeMapping: detectorMapping)
        for frame in CardCenteringPrecisionFrame.allCases {
            guard let quad = frame == .outer ? finalOuterQuad : finalInnerQuad else { continue }
            let native = coordinateMapping.nativeQuad(fromWorking: quad)
            for side in CardCenteringPrecisionSide.allCases {
                candidates.append(CardCenteringBoundaryCandidate(id: "proposal-\(frame.rawValue)-\(side.rawValue)",
                    frame: frame, side: side,
                    nativeLine: .init(start: native.points[side.index], end: native.points[(side.index + 1) % 4]),
                    source: "selected.\(frame == .outer ? selectedOuterSource : innerSource.rawValue)",
                    proposedRole: frame == .outer ? .physicalCut : referenceDefinition.role,
                    competingRoles: frame == .outer ? [.shadow, .sleeveOrSlab] : [.printedBorder, .artwork, .unknown],
                    signal: "assembled_proposal", strength: nil, polarity: nil, coverage: nil,
                    fitResidualNativePixels: nil, sampleBands: [], exclusions: [],
                    selectionReason: .detectorProposal, reason: "Current detector proposal; human review required."))
            }
        }
        let inputRecord = CardCenteringInputRecord(
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), byteCount: data.count,
            rawRasterSize: source.centeringRasterOrientation.rawSize,
            exifOrientation: source.centeringRasterOrientation.exif,
            sourceColorSpace: source.cgImage?.colorSpace?.name.map { $0 as String },
            detectorMapping: detectorMapping, presentationMapping: coordinateMapping,
            priorProcessingHistory: "unknown")
        // Preserve detector evidence and independent inner slopes. The model
        // starts pending review even when the detector considers its proposal
        // confident; automatic ratios and export remain disabled.
        var measurement = CardCenteringMeasurement(
            imageWidth: presentationCGImage.width,
            imageHeight: presentationCGImage.height,
            outerQuad: finalOuterQuad,
            innerQuad: finalInnerQuad,
            warnings: [],
            detectionNotes: notes,
            coordinateMapping: coordinateMapping,
            innerReference: detectedInnerReference,
            confidence: automaticConfidence,
            rectification: finalRectification,
            inputRecord: inputRecord,
            boundaryCandidates: candidates,
            referenceDefinition: referenceDefinition
        )
#if DEBUG
        // Diagnostics and the guided result use the same independent lines.
        let detectorPositionalConsistency = measurement.positionalConsistency
#endif
        measurement.refreshWarnings()
#if DEBUG
        measurement.nativeRefinementEvidence = nativeEvidence
#endif
        try Task.checkCancellation()
#if DEBUG
        stageTimings.resultConstruction += CFAbsoluteTimeGetCurrent() - resultStart
#endif
#if DEBUG
        analysisDiagnosticSink?(CardCenteringAnalysisDiagnostic(
            stageTimings: stageTimings.snapshot(),
            positionalConsistency: detectorPositionalConsistency,
            scalarOuterAgreesWithVision: scalarOuterAgreesWithVision,
            scalarPinned: scalar?.pinned,
            outlineHasInner: outlineHasInner,
            innerSource: innerSource,
            profileDisposition: registeredBackTemplateResult != nil ? "bypassed_registered_back"
                : (profilePixels != nil || scalar?.pinned == false) ? "evaluated" : "unavailable",
            visionOuterQuad: visionOutline?.quad,
            scalarOuter: scalar?.outer,
            scalarInner: scalar?.inner,
            scalarOutlineQuad: scalar?.outline?.quad,
            selectedOuterSource: selectedOuterSource,
            selectedSleeveAmbiguity: outline?.sleeveAmbiguity ?? 0,
            proposedOuterQuad: proposedOuterQuad,
            refinedOuterQuad: refinedOuterQuad,
            outerRefinementAccepted: outerRefinementAccepted,
            nativeLocalRefinementSeconds: nativeLocalRefinementSeconds,
            visionRequestFailure: Self.activeEvidence?.visionFailure
        ))
        candidateLedgerDiagnosticSink?(candidateLedger.diagnostic(
            nativeMapping: detectorMapping,
            selectedOuterSource: selectedOuterSource,
            selectedInnerSource: innerSource
        ))
#endif
        let analysis = CardCenteringAnalysis(
            image: presentationImage,
            measurement: measurement,
            coordinateMapping: coordinateMapping,
            appliedRotationDegrees: presentationRotationDegrees,
            detectedSkewDegrees: outline?.skewDegrees,
            nativeSourceData: data
        )
#if DEBUG
        // Back-layout registration can produce front false positives. Let a
        // supplied design provide independent identity evidence; missing or
        // ambiguous matches retain the entire ordinary result, including backs.
        // Defer the extra profile scan until publisher content matches.
        let references = activePrintReference.map { [$0] } ?? activePrintReferences
        var result = analysis
        if !references.isEmpty,
           let sha = measurement.inputRecord?.sha256 {
            result = CardCenteringPrintMatcher.apply(references, baseline: analysis, source: source) { reference in
                let lab: [Pixel]
                if let profilePixels { lab = profilePixels }
                else if let scalar, scalar.evidenceWidth == width, scalar.evidenceHeight == height { lab = scalar.lab }
                else if let rgb = workingRGBPixels { lab = labPixels(from: rgb) }
                else { lab = labPixels(from: try pixels(from: prepared)) }
                return scanReferenceWindow(plan: reference.isPrintedBorder ? .perimeterPrintedFrame : .landscapeArtworkWindow, sha: sha,
                    outerNative: coordinateMapping.nativeQuad(fromWorking: measurement.geometryOuterQuad),
                    mapping: detectorMapping, lab: lab, width: width, height: height, recordProfiles: false).candidates
            }
        }
        if activeSelectiveBorderRepair {
            result = CardCenteringPrintMatcher.applySelectiveMagicRepair(baseline:result,source:source)
        }
        if !activeShadowContactSides.isEmpty {
            result = CardCenteringPrintMatcher.appendingShadowContactCandidates(
                baseline:result,source:source,sides:activeShadowContactSides)
        }
        return result
#else
        return analysis
#endif
    }

    private static func confidence(
        outline: CardOutline?,
        outer: CardCenteringQuad,
        inner: CardCenteringQuad?,
        innerSupport: Double,
        innerIsApproximation: Bool,
        notes: [String],
        rectification: CardCenteringRectification
    ) -> CardCenteringConfidence {
        let nominalAspect = 5.0 / 7.0
        let measuredAspect = outer.rectifiedAspectRatio
        let shortToLongAspect = measuredAspect > 1 ? 1 / measuredAspect : measuredAspect
        let aspectResidual = abs(shortToLongAspect - nominalAspect) / nominalAspect
        let rectificationResidual = rectification.residualDegrees
        let edgeSupport = min(1, max(0, outline?.edgeSupport ?? 0.5))
        let sleeveAmbiguity = min(1, max(0, outline?.sleeveAmbiguity ?? 0))
        let hasOuterEvidence = outline != nil
        let hasInner = inner != nil
        let sourceEdgesAreParallel = outline?.edgesAreParallel ?? true
        let parallelismPasses = sourceEdgesAreParallel
            && rectification.isValid
            && rectificationResidual <= 0.30
        let aspectPasses = aspectResidual <= 0.04
        let innerSupportPasses = innerSupport >= 0.30
        let sleeveAmbiguityPasses = sleeveAmbiguity < 0.25
        let rotationPasses = !notes.contains(where: { $0.contains("strongly rotated") })
        let state: CardCenteringConfidenceState = hasOuterEvidence
            && hasInner
            && innerSupportPasses
            && aspectPasses
            && parallelismPasses
            && sleeveAmbiguityPasses
            && rotationPasses
            && !innerIsApproximation
            ? .confident
            : .declined
        let aspectScore = max(0, 1 - aspectResidual / 0.08)
        let rectificationScore = max(0, 1 - rectificationResidual / 0.60)
        let score = min(
            1,
            max(
                0,
                0.30 * edgeSupport
                    + 0.25 * aspectScore
                    + 0.20 * rectificationScore
                    + 0.20 * min(1, max(0, innerSupport))
                    + 0.05 * (1 - sleeveAmbiguity)
            )
        )
        var reason: String?
        if !hasOuterEvidence {
            reason = "The card outline could not be established reliably. Adjust the outer guides manually before reading centering."
        } else if !aspectPasses {
            reason = "The detected object has card geometry outside the safe aspect tolerance. Adjust the outer guides onto the card first."
        } else if !parallelismPasses {
            reason = "The detected outer edges cannot be rectified reliably. Adjust the outer guides first."
        } else if !hasInner {
            reason = "The image does not contain a stable gradeable inner reference. Adjust the inner guides manually before reading centering."
        } else if innerIsApproximation {
            reason = "The printed border curves in this photo, so straight guides provide an approximation."
        } else if !innerSupportPasses {
            reason = "The inner reference is not supported consistently around the card. Adjust the inner guides manually before reading centering."
        } else if !sleeveAmbiguityPasses {
            reason = "More than one nested card boundary was found. Adjust the outer guides manually before reading centering."
        } else if notes.contains(where: { $0.contains("strongly rotated") }) {
            reason = "The card is too strongly rotated for an automatic centering reading."
        }
        return CardCenteringConfidence(
            score: state == .declined ? min(score, 0.49) : score,
            state: state,
            edgeSupport: edgeSupport,
            aspectResidual: aspectResidual,
            rectificationResidual: rectificationResidual,
            sleeveAmbiguity: sleeveAmbiguity,
            innerReferencePresent: hasInner,
            reason: reason
        )
    }

    /// Vision is intentionally the fast primary detector, but its rectangle
    /// proposal can lock onto a strong printed box instead of a pale physical
    /// silhouette. Only ask the more expensive scalar evidence pass to arbitrate
    /// when the proposal itself supplies a general geometric reason for doubt.
    private static func scalarValidationNeeded(
        _ vision: CardOutline,
        width: Int,
        height: Int
    ) -> Bool {
        let nominalAspect = 5.0 / 7.0
        let measuredAspect = vision.quad.rectifiedAspectRatio
        let shortToLongAspect = measuredAspect > 1 ? 1 / measuredAspect : measuredAspect
        let aspectResidual = abs(shortToLongAspect - nominalAspect) / nominalAspect
        let coverage = abs(polygonArea(vision.quad.points)) / max(Double(width * height), 1)

        // A full-frame rectangle with no nested sleeve is the characteristic
        // scanner-bed situation in which Vision often sees the high-contrast
        // printed region first. This is a validation trigger, not a minimum
        // framing requirement: smaller or cropped cards still use Vision.
        let silhouetteRisk = coverage >= 0.70 && vision.sleeveAmbiguity <= 0.01
        return aspectResidual > 0.04 || silhouetteRisk
    }

    private static func preferredOutline(
        vision: CardOutline?,
        scalar: ScalarDetection?
    ) -> CardOutline? {
        guard let vision else { return scalar?.outline }
        guard let scalarOutline = scalar?.outline else { return vision }
        // Outer and inner geometry are one hypothesis. Once Vision has found
        // both, replacing only its outer with a scalar silhouette would pair
        // unrelated coordinate systems and make a good inner reference look
        // wrong. Scalar validation may still arbitrate an incomplete Vision
        // proposal below.
        let nominalAspect = 5.0 / 7.0
        func aspectResidual(_ quad: CardCenteringQuad) -> Double {
            let measured = quad.rectifiedAspectRatio
            let shortToLong = measured > 1 ? 1 / measured : measured
            return abs(shortToLong - nominalAspect) / nominalAspect
        }

        let visionResidual = aspectResidual(vision.quad)
        let scalarResidual = aspectResidual(scalarOutline.quad)
        let scalarHasCardShape = scalarResidual <= 0.04
        let scalarRepairsShape = scalarHasCardShape && scalarResidual + 0.02 < visionResidual
        // A found inner rectangle cannot certify a malformed outer. Compare
        // whole hypotheses before preserving Vision's pair.
        if vision.innerQuad != nil && !scalarRepairsShape {
            return vision
        }
        if visionResidual <= 0.04 {
            // A complete-aspect Vision outer remains the best coordinate frame
            // even when its inner-reference search needs scalar evidence. The
            // scalar outline is axis-aligned and can otherwise erase the
            // fitted roll that the presentation transform must preserve.
            return vision
        }
        // A scalar silhouette can be a useful validation of a malformed Vision
        // proposal, but coverage alone is not enough to replace it. On a
        // photographed card the Lab silhouette often stops at the printed
        // texture rather than the physical cut edge, which biases every inner
        // border while still preserving a plausible 5:7 aspect ratio.
        if vision.sleeveAmbiguity == 0, scalarHasCardShape {
            // Vision can find a strong printed rectangle without exposing a
            // gradeable inner reference. Keep the scalar physical-edge and
            // inner-border evidence together instead of pairing unrelated
            // hypotheses. This also covers sideways cards, whose broad Vision
            // request is intentionally portrait-biased.
            return scalarOutline
        }
        if scalarRepairsShape {
            return scalarOutline
        }
        return vision
    }

    /// A pinned scalar candidate has reached one of its search limits and is
    /// not a gradeable inner reference. The one retained legacy exception is a
    /// card whose printed region genuinely reaches both horizontal cut edges;
    /// that still provides useful vertical guides for the existing manual
    /// recovery path, while an asymmetric near-limit candidate is rejected.
    private static func scalarInnerFallbackIsUsable(_ scalar: ScalarDetection) -> Bool {
        guard scalar.pinned else { return true }
        let outer = scalar.outer
        let width = max(1, outer.right - outer.left)
        let height = max(1, outer.bottom - outer.top)
        let aspect = Double(width) / Double(height)
        let shortToLongAspect = aspect > 1 ? 1 / aspect : aspect
        let looksLikeCard = abs(shortToLongAspect - (5.0 / 7.0)) / (5.0 / 7.0) <= 0.04
        let minimumX = max(4, Int((Double(width) * 0.01).rounded()))
        let minimumY = max(4, Int((Double(height) * 0.01).rounded()))
        let left = scalar.inner.left - outer.left
        let right = outer.right - scalar.inner.right
        let top = scalar.inner.top - outer.top
        return looksLikeCard
            && left > minimumX
            && right > minimumX
            && top <= minimumY + 1
    }

    private static func hasAnomalousInteriorSnap(
        outer: CardCenteringQuad,
        inner: CardCenteringQuad
    ) -> Bool {
        let aspect = inner.rectifiedAspectRatio
        guard (0.60...0.85).contains(aspect) || (1.00...1.55).contains(aspect) else { return false }
        let cardWidth = max(outer.topLength + outer.bottomLength, 2) / 2
        let cardHeight = max(outer.leftLength + outer.rightLength, 2) / 2
        let innerWidth = (inner.topLength + inner.bottomLength) / 2
        let innerHeight = (inner.leftLength + inner.rightLength) / 2
        guard innerWidth >= cardWidth * 0.80 && innerHeight >= cardHeight * 0.80 else { return false }
        let border = outer.borderDistances(to: inner)
        guard [border.left, border.right, border.top, border.bottom].allSatisfy({ $0 > 0 }) else { return false }
        let horizontalIsShort = cardWidth <= cardHeight
        let shortFirst = horizontalIsShort ? border.left : border.top
        let shortSecond = horizontalIsShort ? border.right : border.bottom
        let longFirst = horizontalIsShort ? border.top : border.left
        let longSecond = horizontalIsShort ? border.bottom : border.right
        let shortAxis = horizontalIsShort ? cardWidth : cardHeight
        let longAxis = horizontalIsShort ? cardHeight : cardWidth
        let shortSum = shortFirst + shortSecond
        let longSum = longFirst + longSecond
        if shortSum > longSum * 1.32 {
            let deeper = max(shortFirst, shortSecond)
            let shallower = min(shortFirst, shortSecond)
            if deeper > shallower * 1.4, deeper / shortAxis > 0.055 { return true }
        }
        if longSum > shortSum * 1.55 {
            let deeper = max(longFirst, longSecond)
            let shallower = min(longFirst, longSecond)
            if deeper > shallower * 1.4, deeper / longAxis > 0.055 { return true }
        }
        return false
    }

    /// Replaces a Vision region proposal with edge lines measured from the
    /// working raster. Vision is good at proposing a card-shaped region, but it
    /// is not the definition of the physical cut edge: its rectangle can settle
    /// on a printed border, sleeve boundary, or a nearby high-contrast detail.
    /// Each normal profile is searched around the proposal for the nearest
    /// coherent 10--90% luminance transition. The accepted points are then fit
    /// as four independent total-least-squares lines and intersected into a
    /// quad. No image resampling or ground-truth information is used here.
    private static func refineOuterQuad(
        pixels: [Pixel],
        width: Int,
        height: Int,
        outer: CardCenteringQuad
    ) -> CardCenteringQuad? {
        guard pixels.count == width * height,
              width > 20,
              height > 20,
              outer.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
            return nil
        }

        let center = midpoint(outer.points)
        let shortEdge: Double = min(outer.rectifiedWidth, outer.rectifiedHeight)
        guard shortEdge.isFinite, shortEdge > 12 else { return nil }
        // This pass is a local refinement of a credible Vision region, not a
        // second unconstrained rectangle detector. A profile can legitimately
        // find a nearby sub-pixel correction, but a large move is more likely
        // to be an artwork/banner transition than the physical cut edge. Keep
        // the replacement conservative and leave the original proposal in
        // place when the evidence is not local to it.
        let maximumLocalOffset = max(8.0, shortEdge * 0.02)
        // A physical cut edge should be a localized transition. Broad
        // transitions are commonly caused by a sleeve, glare, or artwork
        // region and do not provide a safe sub-pixel edge replacement.
        let maximumTransitionWidth = max(12.0, shortEdge * 0.02)

        let outwardDistance = max(12, shortEdge * 0.08)
        let inwardDistance = max(16, shortEdge * 0.12)
        let depthSamples = 81
        let alongProgress: [Double] = stride(from: 0.12, through: 0.88, by: 0.03).map { value in
            value
        }
        let edgeSpecifications: [(Side, CardCenteringPoint, CardCenteringPoint)] = [
            (.left, outer.topLeft, outer.bottomLeft),
            (.top, outer.topLeft, outer.topRight),
            (.right, outer.topRight, outer.bottomRight),
            (.bottom, outer.bottomLeft, outer.bottomRight)
        ]
        var lines: [Side: GeometryLine] = [:]
        var acceptedSideCount = 0

        for (side, start, end) in edgeSpecifications {
            let tangentX = end.x - start.x
            let tangentY = end.y - start.y
            let edgeLength = hypot(tangentX, tangentY)
            guard edgeLength > 8 else { return nil }
            let edgeMidpoint = interpolate(start, end, amount: 0.5)
            var normalX = -tangentY / edgeLength
            var normalY = tangentX / edgeLength
            let towardCenterX = center.x - edgeMidpoint.x
            let towardCenterY = center.y - edgeMidpoint.y
            if normalX * towardCenterX + normalY * towardCenterY < 0 {
                normalX = -normalX
                normalY = -normalY
            }

            let offsets = (0..<depthSamples).map { index in
                -outwardDistance
                    + (outwardDistance + inwardDistance)
                    * Double(index) / Double(depthSamples - 1)
            }
            var acceptedOffsets: [Double] = []
            var acceptedStrengths: [Double] = []
            var acceptedTransitionWidths: [Double] = []
            var acceptedContrastDeltas: [Double] = []
            var acceptedPolarities: [Double] = []
            var acceptedPoints: [CardCenteringPoint] = []
            let candidateLedger = Self.activeCandidateLedger
                ?? CandidateLedger(workingWidth: width, workingHeight: height)
            func appendRefinementCandidate(
                points: [CardCenteringPoint],
                selected: Bool,
                rejectionReason: String?
            ) {
                guard points.count > 1 else { return }
                let fit = fitGeometryLine(points)
                let geometry = [points.first!, points.last!].map { point in
                    let residual = fit.a * point.x + fit.b * point.y - fit.c
                    return CardCenteringPoint(x: point.x - fit.a * residual, y: point.y - fit.b * residual)
                }
                candidateLedger.append(
                    family: "outer",
                    side: String(describing: side),
                    source: "outer_refinement.normal_profile",
                    workingGeometry: geometry,
                    support: Double(points.count) / Double(max(alongProgress.count, 1)),
                    transitionStrength: median(acceptedStrengths),
                    transitionWidth: acceptedTransitionWidths.isEmpty
                        ? nil
                        : median(acceptedTransitionWidths),
                    proposedSemanticRole: "physical_outer_candidate",
                    selected: selected,
                    rejectionReason: rejectionReason,
                    observedPoints: points,
                    polarity: acceptedPolarities.isEmpty ? nil : median(acceptedPolarities)
                )
            }

            for progress in alongProgress {
                let edgePoint = interpolate(start, end, amount: progress)
                let values = offsets.map { offset in
                    luminance(samplePixel(
                        pixels,
                        width: width,
                        height: height,
                        at: CardCenteringPoint(
                            x: edgePoint.x + normalX * offset,
                            y: edgePoint.y + normalY * offset
                        )
                    ))
                }
                let smoothed = values.indices.map { index in
                    let lower = max(0, index - 1)
                    let upper = min(values.count - 1, index + 1)
                    return values[lower...upper].reduce(0, +) / Double(upper - lower + 1)
                }
                let outside = median(Array(smoothed.prefix(10)))
                let inside = median(Array(smoothed.suffix(10)))
                let delta = inside - outside
                guard abs(delta) >= 0.015 else { continue }

                let lowerTarget = outside + delta * 0.10
                let upperTarget = outside + delta * 0.90
                var candidates: [(offset: Double, strength: Double, width: Double, contrast: Double)] = []
                for index in 1..<(smoothed.count - 1) {
                    let previous = smoothed[index - 1]
                    let current = smoothed[index]
                    let next = smoothed[index + 1]
                    let gradientValue: Double = abs(next - previous)
                    let leftGradient: Double = abs(current - previous)
                    let rightGradient: Double = abs(next - current)
                    guard gradientValue >= leftGradient,
                          gradientValue >= rightGradient,
                          let lowerCrossing = crossing(
                              values: smoothed,
                              positions: offsets,
                              target: lowerTarget,
                              near: index,
                              radius: 12
                          ),
                          let upperCrossing = crossing(
                              values: smoothed,
                              positions: offsets,
                              target: upperTarget,
                              near: index,
                              radius: 12
                          ) else {
                        continue
                    }
                    let transitionOffset: Double = (lowerCrossing + upperCrossing) / 2
                    let transitionWidth: Double = abs(upperCrossing - lowerCrossing)
                    guard transitionOffset >= offsets.first!, transitionOffset <= offsets.last!,
                          transitionWidth <= maximumTransitionWidth else {
                        continue
                    }
                    candidates.append((transitionOffset, gradientValue, transitionWidth, abs(delta)))
                }
                guard let selected = candidates.min(by: { lhs, rhs in
                    if abs(lhs.offset - rhs.offset) > 0.5 {
                        return abs(lhs.offset) < abs(rhs.offset)
                    }
                    return lhs.strength > rhs.strength
                }) else {
                    continue
                }
                acceptedOffsets.append(selected.offset)
                acceptedStrengths.append(selected.strength)
                acceptedTransitionWidths.append(selected.width)
                acceptedContrastDeltas.append(selected.contrast)
                acceptedPolarities.append(delta > 0 ? 1 : -1)
                acceptedPoints.append(CardCenteringPoint(
                    x: edgePoint.x + normalX * selected.offset,
                    y: edgePoint.y + normalY * selected.offset
                ))
            }

            let minimumAccepted = max(8, Int(Double(alongProgress.count) * 0.45))
            guard acceptedOffsets.count >= minimumAccepted else {
                appendRefinementCandidate(
                    points: acceptedPoints,
                    selected: false,
                    rejectionReason: "too_few_accepted_offsets"
                )
#if DEBUG
                outerRefinementDiagnosticSink?(CardCenteringOuterRefinementDiagnostic(
                    side: String(describing: side),
                    acceptedOffsets: acceptedOffsets,
                    acceptedStrengths: acceptedStrengths,
                    acceptedTransitionWidths: acceptedTransitionWidths,
                    acceptedContrastDeltas: acceptedContrastDeltas,
                    minimumAccepted: minimumAccepted,
                    maximumLocalOffset: maximumLocalOffset,
                    maximumTransitionWidth: maximumTransitionWidth,
                    offsetMedian: nil,
                    offsetMAD: nil,
                    rejectionDistance: nil,
                    accepted: false,
                    reason: "too_few_accepted_offsets"
                ))
#endif
                lines[side] = fitGeometryLine([start, end])
                continue
            }
            let offsetMedian = median(acceptedOffsets)
            let offsetMAD = median(acceptedOffsets.map { abs($0 - offsetMedian) })
            let rejectionDistance = max(3, offsetMAD * 3)
            // A sleeve edge is a soft, broad transition; a synthetic artwork
            // edge is a sharp, high-gradient transition. Keep the accepted
            // transition localized before allowing it to replace the Vision
            // proposal.
            guard abs(offsetMedian) <= maximumLocalOffset else {
                appendRefinementCandidate(
                    points: acceptedPoints,
                    selected: false,
                    rejectionReason: "median_offset_outside_local_guard"
                )
#if DEBUG
                outerRefinementDiagnosticSink?(CardCenteringOuterRefinementDiagnostic(
                    side: String(describing: side),
                    acceptedOffsets: acceptedOffsets,
                    acceptedStrengths: acceptedStrengths,
                    acceptedTransitionWidths: acceptedTransitionWidths,
                    acceptedContrastDeltas: acceptedContrastDeltas,
                    minimumAccepted: minimumAccepted,
                    maximumLocalOffset: maximumLocalOffset,
                    maximumTransitionWidth: maximumTransitionWidth,
                    offsetMedian: offsetMedian,
                    offsetMAD: offsetMAD,
                    rejectionDistance: rejectionDistance,
                    accepted: false,
                    reason: "median_offset_outside_local_guard"
                ))
#endif
                lines[side] = fitGeometryLine([start, end])
                continue
            }
            let filteredPoints = zip(acceptedOffsets, acceptedPoints).compactMap { offset, point in
                abs(offset - offsetMedian) <= rejectionDistance ? point : nil
            }
            guard filteredPoints.count >= minimumAccepted else {
                appendRefinementCandidate(
                    points: filteredPoints,
                    selected: false,
                    rejectionReason: "too_few_offsets_after_mad_filter"
                )
#if DEBUG
                outerRefinementDiagnosticSink?(CardCenteringOuterRefinementDiagnostic(
                    side: String(describing: side),
                    acceptedOffsets: acceptedOffsets,
                    acceptedStrengths: acceptedStrengths,
                    acceptedTransitionWidths: acceptedTransitionWidths,
                    acceptedContrastDeltas: acceptedContrastDeltas,
                    minimumAccepted: minimumAccepted,
                    maximumLocalOffset: maximumLocalOffset,
                    maximumTransitionWidth: maximumTransitionWidth,
                    offsetMedian: offsetMedian,
                    offsetMAD: offsetMAD,
                    rejectionDistance: rejectionDistance,
                    accepted: false,
                    reason: "too_few_offsets_after_mad_filter"
                ))
#endif
                lines[side] = fitGeometryLine([start, end])
                continue
            }
#if DEBUG
            outerRefinementDiagnosticSink?(CardCenteringOuterRefinementDiagnostic(
                side: String(describing: side),
                acceptedOffsets: acceptedOffsets,
                acceptedStrengths: acceptedStrengths,
                acceptedTransitionWidths: acceptedTransitionWidths,
                acceptedContrastDeltas: acceptedContrastDeltas,
                minimumAccepted: minimumAccepted,
                maximumLocalOffset: maximumLocalOffset,
                maximumTransitionWidth: maximumTransitionWidth,
                offsetMedian: offsetMedian,
                offsetMAD: offsetMAD,
                rejectionDistance: rejectionDistance,
                accepted: true,
                reason: nil
            ))
#endif
            appendRefinementCandidate(
                points: filteredPoints,
                selected: true,
                rejectionReason: nil
            )
            lines[side] = fitGeometryLine(filteredPoints)
            acceptedSideCount += 1
        }

        guard acceptedSideCount > 0 else { return nil }
        guard let top = lines[.top],
              let left = lines[.left],
              let right = lines[.right],
              let bottom = lines[.bottom],
              let topLeft = intersection(top, left),
              let topRight = intersection(top, right),
              let bottomRight = intersection(bottom, right),
              let bottomLeft = intersection(bottom, left) else {
            return nil
        }
        let refined = CardCenteringQuad(
            topLeft: topLeft,
            topRight: topRight,
            bottomRight: bottomRight,
            bottomLeft: bottomLeft
        )
        guard refined.points.allSatisfy({ point in
            point.x.isFinite && point.y.isFinite
                && point.x >= -Double(width) * 0.08
                && point.x <= Double(width) * 1.08
                && point.y >= -Double(height) * 0.08
                && point.y <= Double(height) * 1.08
        }) else {
            return nil
        }
        let area = abs(polygonArea(refined.points))
        let originalArea = abs(polygonArea(outer.points))
        let aspect = refined.rectifiedAspectRatio
        let shortToLongAspect = aspect > 1 ? 1 / aspect : aspect
        let aspectResidual = abs(shortToLongAspect - (5.0 / 7.0)) / (5.0 / 7.0)
        guard area >= originalArea * 0.70,
              area <= originalArea * 1.30,
              aspectResidual <= 0.10,
              parallelismResidual(for: refined) <= 4.0 else {
            return nil
        }
        return refined
    }

    private static func crossing(
        values: [Double],
        positions: [Double],
        target: Double,
        near index: Int,
        radius: Int
    ) -> Double? {
        guard values.count == positions.count, values.count >= 2 else { return nil }
        let lower = max(0, index - radius)
        let upper = min(values.count - 2, index + radius)
        var best: (distance: Int, position: Double)?
        for segment in lower...upper {
            let first = values[segment] - target
            let second = values[segment + 1] - target
            guard first == 0 || second == 0 || first * second < 0 else { continue }
            let amount: Double
            if abs(second - first) <= .ulpOfOne {
                amount = 0
            } else {
                amount = min(max(-first / (second - first), 0), 1)
            }
            let position = positions[segment]
                + (positions[segment + 1] - positions[segment]) * amount
            let distance = min(abs(segment - index), abs(segment + 1 - index))
            if best == nil || distance < best!.distance {
                best = (distance, position)
            }
        }
        return best?.position
    }

    private static func luminance(_ pixel: Pixel) -> Double {
        0.2126 * Double(pixel.l)
            + 0.7152 * Double(pixel.a)
            + 0.0722 * Double(pixel.b)
    }

    private static func replacingOuterQuad(
        of outline: CardOutline,
        with outer: CardCenteringQuad
    ) -> CardOutline {
        let inner = outline.innerQuad.map {
            mappedQuad($0, from: outline.quad, to: outer)
        }
        return CardOutline(
            edges: outer.projectedEdges,
            quad: outer,
            innerQuad: inner,
            innerReference: outline.innerReference,
            innerSupport: outline.innerSupport,
            // Keep the proposal's roll estimate as the presentation-control
            // signal. The refinement is intentionally allowed to move an edge
            // by a few pixels, but using that independently fitted line pair
            // for auto-rotation would turn sub-pixel edge noise into a visible
            // 0.3--0.6 degree change. The refined quad still supplies the
            // measurement and rectification geometry below.
            skewDegrees: outline.skewDegrees,
            edgesAreParallel: outline.edgesAreParallel,
            edgeSupport: outline.edgeSupport,
            sleeveAmbiguity: outline.sleeveAmbiguity,
            usesVision: outline.usesVision
        )
    }

    private static func mappedQuad(
        _ quad: CardCenteringQuad,
        from source: CardCenteringQuad,
        to destination: CardCenteringQuad
    ) -> CardCenteringQuad {
        func map(_ point: CardCenteringPoint) -> CardCenteringPoint {
            guard let coordinates = bilinearCoordinates(of: point, in: source) else {
                return point
            }
            return bilinearPoint(in: destination, u: coordinates.u, v: coordinates.v)
        }
        return CardCenteringQuad(
            topLeft: map(quad.topLeft),
            topRight: map(quad.topRight),
            bottomRight: map(quad.bottomRight),
            bottomLeft: map(quad.bottomLeft)
        )
    }

    private static func bilinearPoint(
        in quad: CardCenteringQuad,
        u: Double,
        v: Double
    ) -> CardCenteringPoint {
        let top = interpolate(quad.topLeft, quad.topRight, amount: u)
        let bottom = interpolate(quad.bottomLeft, quad.bottomRight, amount: u)
        return interpolate(top, bottom, amount: v)
    }

    private static func bilinearCoordinates(
        of point: CardCenteringPoint,
        in quad: CardCenteringQuad
    ) -> (u: Double, v: Double)? {
        let a = quad.topLeft
        let b = CardCenteringPoint(x: quad.topRight.x - a.x, y: quad.topRight.y - a.y)
        let c = CardCenteringPoint(x: quad.bottomLeft.x - a.x, y: quad.bottomLeft.y - a.y)
        let d = CardCenteringPoint(
            x: a.x - quad.topRight.x - quad.bottomLeft.x + quad.bottomRight.x,
            y: a.y - quad.topRight.y - quad.bottomLeft.y + quad.bottomRight.y
        )
        var u = 0.5
        var v = 0.5
        for _ in 0..<12 {
            let predicted = CardCenteringPoint(
                x: a.x + b.x * u + c.x * v + d.x * u * v,
                y: a.y + b.y * u + c.y * v + d.y * u * v
            )
            let errorX = predicted.x - point.x
            let errorY = predicted.y - point.y
            if hypot(errorX, errorY) <= 1e-6 { break }
            let derivativeU = CardCenteringPoint(x: b.x + d.x * v, y: b.y + d.y * v)
            let derivativeV = CardCenteringPoint(x: c.x + d.x * u, y: c.y + d.y * u)
            let determinant = derivativeU.x * derivativeV.y - derivativeV.x * derivativeU.y
            guard abs(determinant) > 1e-10 else { return nil }
            let deltaU = (errorX * derivativeV.y - derivativeV.x * errorY) / determinant
            let deltaV = (derivativeU.x * errorY - errorX * derivativeU.y) / determinant
            u -= deltaU
            v -= deltaV
            guard u.isFinite, v.isFinite else { return nil }
        }
        guard u >= -0.10, u <= 1.10, v >= -0.10, v <= 1.10 else { return nil }
        return (min(max(u, 0), 1), min(max(v, 0), 1))
    }

    private static func scaled(
        _ edges: CardCenteringEdges,
        x xScale: Double,
        y yScale: Double
    ) -> CardCenteringEdges {
        CardCenteringEdges(
            left: Int((Double(edges.left) * xScale).rounded()),
            top: Int((Double(edges.top) * yScale).rounded()),
            right: Int((Double(edges.right) * xScale).rounded()),
            bottom: Int((Double(edges.bottom) * yScale).rounded())
        )
    }

    private static func scaled(
        _ point: CardCenteringPoint,
        x xScale: Double,
        y yScale: Double
    ) -> CardCenteringPoint {
        CardCenteringPoint(x: point.x * xScale, y: point.y * yScale)
    }

    private static func scaled(
        _ quad: CardCenteringQuad,
        x xScale: Double,
        y yScale: Double
    ) -> CardCenteringQuad {
        CardCenteringQuad(
            topLeft: scaled(quad.topLeft, x: xScale, y: yScale),
            topRight: scaled(quad.topRight, x: xScale, y: yScale),
            bottomRight: scaled(quad.bottomRight, x: xScale, y: yScale),
            bottomLeft: scaled(quad.bottomLeft, x: xScale, y: yScale)
        )
    }

    /// Transfers an axis-aligned scalar measurement into the fitted Vision
    /// frame without pairing its pixel coordinates with a different outer
    /// rectangle. Scalar evidence is measured in its own resized image; the
    /// four fractional edge positions are the part that survives that resize
    /// and can be applied to a perspective quad safely.
    private static func innerQuad(
        from inner: CardCenteringEdges,
        relativeTo outer: CardCenteringEdges,
        in fittedOuter: CardCenteringQuad
    ) -> CardCenteringQuad {
        let width = Double(max(outer.right - outer.left, 1))
        let height = Double(max(outer.bottom - outer.top, 1))
        let left = min(max(Double(inner.left - outer.left) / width, 0), 1)
        let right = min(max(Double(inner.right - outer.left) / width, 0), 1)
        let top = min(max(Double(inner.top - outer.top) / height, 0), 1)
        let bottom = min(max(Double(inner.bottom - outer.top) / height, 0), 1)

        func point(u: Double, v: Double) -> CardCenteringPoint {
            let topEdge = interpolate(fittedOuter.topLeft, fittedOuter.topRight, amount: u)
            let bottomEdge = interpolate(fittedOuter.bottomLeft, fittedOuter.bottomRight, amount: u)
            return interpolate(topEdge, bottomEdge, amount: v)
        }

        return CardCenteringQuad(
            topLeft: point(u: left, v: top),
            topRight: point(u: right, v: top),
            bottomRight: point(u: right, v: bottom),
            bottomLeft: point(u: left, v: bottom)
        )
    }

    private static func scaled(
        _ outline: CardOutline,
        x xScale: Double,
        y yScale: Double
    ) -> CardOutline {
        CardOutline(
            edges: scaled(outline.edges, x: xScale, y: yScale),
            quad: scaled(outline.quad, x: xScale, y: yScale),
            innerQuad: outline.innerQuad.map { scaled($0, x: xScale, y: yScale) },
            innerReference: outline.innerReference,
            innerSupport: outline.innerSupport,
            skewDegrees: outline.skewDegrees,
            edgesAreParallel: outline.edgesAreParallel,
            edgeSupport: outline.edgeSupport,
            sleeveAmbiguity: outline.sleeveAmbiguity,
            usesVision: outline.usesVision
        )
    }

    private static func parallelismResidual(for quad: CardCenteringQuad) -> Double {
        let top = atan2(quad.topRight.y - quad.topLeft.y, quad.topRight.x - quad.topLeft.x)
        let bottom = atan2(quad.bottomRight.y - quad.bottomLeft.y, quad.bottomRight.x - quad.bottomLeft.x)
        let left = atan2(quad.bottomLeft.y - quad.topLeft.y, quad.bottomLeft.x - quad.topLeft.x)
        let right = atan2(quad.bottomRight.y - quad.topRight.y, quad.bottomRight.x - quad.topRight.x)
        let radians = max(angleDifference180(top, bottom), angleDifference180(left, right))
        return radians * 180 / .pi
    }

    private enum Side: CaseIterable, Hashable {
        case left, right, top, bottom
    }

    private static func prepare(
        _ image: UIImage,
        rotationDegrees: Double,
        padding: UIColor,
        maxDimension: CGFloat = 1_200
    ) -> UIImage? {
        guard image.cgImage != nil else { return nil }
        // Camera photos commonly carry their portrait rotation in
        // `imageOrientation` while the CGImage remains landscape. Using the raw
        // CGImage dimensions here and then drawing the oriented UIImage stretches
        // the card before edge detection. Work from UIImage's display size so the
        // pixels and the orientation describe the same rectangle.
        let originalWidth = CGFloat(image.centeringRasterOrientation.orientedSize.width)
        let originalHeight = CGFloat(image.centeringRasterOrientation.orientedSize.height)
        guard originalWidth.isFinite, originalHeight.isFinite,
              originalWidth > 0, originalHeight > 0,
              maxDimension.isFinite, maxDimension > 0, rotationDegrees.isFinite else { return nil }
        if image.imageOrientation == .up, image.scale == 1,
           rotationDegrees == 0, max(originalWidth, originalHeight) <= maxDimension,
           image.cgImage?.alphaInfo == .noneSkipLast {
            return image
        }
        let scale = min(1, maxDimension / max(originalWidth, originalHeight))
        // Round the unrotated raster once. The mapping uses these actual,
        // independent axis sizes, including noninteger resize rounding.
        let size = CGSize(width: (originalWidth * scale).rounded(), height: (originalHeight * scale).rounded())
        let radians = CGFloat(rotationDegrees * .pi / 180)
        let rotatedBounds = CGRect(origin: .zero, size: size).applying(CGAffineTransform(rotationAngle: radians)).standardized

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let canvas = CGSize(width: ceil(rotatedBounds.width), height: ceil(rotatedBounds.height))
        return UIGraphicsImageRenderer(size: canvas, format: format).image { context in
            // Whatever surrounds the card, not white. Rotation leaves wedges in
            // the corners of the enlarged canvas, and filling them with a fixed
            // colour makes them foreground against any darker background — so
            // the silhouette grew to the whole canvas and the straightened pass
            // measured worse than the crooked one it was correcting.
            padding.setFill()
            context.fill(CGRect(origin: .zero, size: canvas))
            context.cgContext.translateBy(x: canvas.width / 2, y: canvas.height / 2)
            context.cgContext.rotate(by: radians)
            image.draw(in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        }
    }

    private static func pixels(from image: UIImage) throws -> [Pixel] {
        guard let cgImage = image.cgImage else { throw CardCenteringAnalyzerError.renderFailed }
        let width = cgImage.width
        let height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw CardCenteringAnalyzerError.renderFailed }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
#if DEBUG
        if useReferenceCalculations {
        var result: [Pixel] = []
        result.reserveCapacity(width * height)
        var index = 0
        while index < bytes.count {
            let red = Float(bytes[index]) / 255
            let green = Float(bytes[index + 1]) / 255
            let blue = Float(bytes[index + 2]) / 255
            result.append(Pixel(l: red, a: green, b: blue))
            index += 4
        }
        return result
        }
#endif
        var result = [Pixel](repeating: Pixel(l: 0, a: 0, b: 0), count: width * height)
        TCSCenteringDecodeRGBA(bytes, &result, width * height)
        return result
    }

    private static func scalarDetection(
        from image: UIImage,
        outputWidth: Int,
        outputHeight: Int,
        evidenceMaxDimension: CGFloat,
        numericalParameters: NumericalParameters
    ) throws -> ScalarDetection {
        // The scalar detector is evidence arbitration, not the reported
        // working image. Keep the required 1,200px working image for Vision
        // and final coordinates, but run the expensive Lab/gradient fallback
        // on a smaller evidence image and scale its fitted geometry back into
        // that working space. Synthetic images below this cap are unchanged.
        guard let evidenceImage = prepare(
            image,
            rotationDegrees: 0,
            padding: .white,
            maxDimension: evidenceMaxDimension
        ), let evidenceCGImage = evidenceImage.cgImage else {
            throw CardCenteringAnalyzerError.renderFailed
        }
        let width = evidenceCGImage.width
        let height = evidenceCGImage.height
        let pixels = try pixels(from: evidenceImage)
        let lab = labPixels(from: pixels)
        var gx = [Float](repeating: 0, count: height * (width - 1))
        var gy = [Float](repeating: 0, count: (height - 1) * width)

#if DEBUG
        if useReferenceCalculations {
        for y in 0..<height {
            for x in 0..<(width - 1) {
                gx[y * (width - 1) + x] = distance(lab[y * width + x], lab[y * width + x + 1])
            }
        }
        for y in 0..<(height - 1) {
            for x in 0..<width {
                gy[y * width + x] = distance(lab[y * width + x], lab[(y + 1) * width + x])
            }
        }

        } else {
            TCSCenteringGradients(lab, Int32(width), Int32(height), &gx, &gy)
        }
#else
        TCSCenteringGradients(lab, Int32(width), Int32(height), &gx, &gy)
#endif

        let xRange = roundedRange(0.18, 0.82, length: width)
        let smoothingRadius = numericalParameters.scalarSmoothingRadius
        let peakThresholdFraction = Float(numericalParameters.scalarPeakThresholdFraction)
        func makeCandidates(
            _ scores: [Float],
            offset: Int,
            madMultiplier: Float = 1.2
        ) -> CandidateSet {
            candidates(
                scores,
                offset: offset,
                madMultiplier: madMultiplier,
                smoothingRadius: smoothingRadius,
                peakThresholdFraction: peakThresholdFraction
            )
        }
        let outerX = max(20, Int((Double(width) * 0.22).rounded()))
        let outerY = max(20, Int((Double(height) * 0.22).rounded()))
        let topOuterSet = makeCandidates(
            horizontalScores(gy, width: width, height: height, yRange: 0..<outerY, xRange: xRange),
            offset: 0
        )
        let bottomStart = max(0, height - outerY - 1)
        let bottomOuterSet = makeCandidates(
            horizontalScores(gy, width: width, height: height, yRange: bottomStart..<(height - 1), xRange: xRange),
            offset: bottomStart
        )
        let outerTop = topOuterSet.candidates.first!.position
        let outerBottom = bottomOuterSet.candidates.last!.position

        // Measure vertical evidence only along the straight body of the card,
        // keeping rounded corners and scanner-bed marks out of the side fit.
        let detectedHeight = max(1, outerBottom - outerTop)
        let verticalInset = max(2, Int((Double(detectedHeight) * 0.08).rounded()))
        let yStart = clamped(outerTop + verticalInset, 0, height - 1)
        let yEnd = clamped(outerBottom - verticalInset, yStart + 1, height)
        let yRange = yStart..<yEnd
        let leftOuterSet = makeCandidates(
            verticalScores(gx, width: width, height: height, xRange: 0..<outerX, yRange: yRange),
            offset: 0
        )
        let rightStart = max(0, width - outerX - 1)
        let rightOuterSet = makeCandidates(
            verticalScores(gx, width: width, height: height, xRange: rightStart..<(width - 1), yRange: yRange),
            offset: rightStart
        )
        let silhouette = verticalSilhouetteEdges(
            lab: lab,
            width: width,
            height: height,
            yRange: yRange,
            cardHeight: detectedHeight
        )

        let outline = cardOutline(lab: lab, width: width, height: height)
        let outer = outline?.edges ?? CardCenteringEdges(
            left: silhouette?.left ?? leftOuterSet.candidates.first!.position,
            top: outerTop,
            right: silhouette?.right ?? rightOuterSet.candidates.last!.position,
            bottom: outerBottom
        )
        let cardWidth = max(1, outer.right - outer.left)
        let cardHeight = max(1, outer.bottom - outer.top)
        let minX = max(4, Int((Double(cardWidth) * 0.01).rounded()))
        let maxX = max(minX + 8, Int((Double(cardWidth) * 0.18).rounded()))
        let minY = max(4, Int((Double(cardHeight) * 0.01).rounded()))
        let maxY = max(minY + 8, Int((Double(cardHeight) * 0.18).rounded()))

        let leftStart = clamped(outer.left + minX, 0, width - 2)
        let leftEnd = clamped(outer.left + maxX, leftStart + 1, width - 1)
        let rightStartInner = clamped(outer.right - maxX, 0, width - 2)
        let rightEndInner = clamped(outer.right - minX, rightStartInner + 1, width - 1)
        let topStart = clamped(outer.top + minY, 0, height - 2)
        let topEnd = clamped(outer.top + maxY, topStart + 1, height - 1)
        let bottomStartInner = clamped(outer.bottom - maxY, 0, height - 2)
        let bottomEndInner = clamped(outer.bottom - minY, bottomStartInner + 1, height - 1)
        let innerSets: [Side: CandidateSet] = [
            .left: makeCandidates(
                verticalScores(gx, width: width, height: height, xRange: leftStart..<leftEnd, yRange: yRange),
                offset: leftStart,
                madMultiplier: 1.1
            ),
            .right: makeCandidates(
                verticalScores(gx, width: width, height: height, xRange: rightStartInner..<rightEndInner, yRange: yRange),
                offset: rightStartInner,
                madMultiplier: 1.1
            ),
            .top: makeCandidates(
                horizontalScores(gy, width: width, height: height, yRange: topStart..<topEnd, xRange: xRange),
                offset: topStart,
                madMultiplier: 1.1
            ),
            .bottom: makeCandidates(
                horizontalScores(gy, width: width, height: height, yRange: bottomStartInner..<bottomEndInner, xRange: xRange),
                offset: bottomStartInner,
                madMultiplier: 1.1
            )
        ]

        let searchDepths: [Side: Int] = [.left: maxX, .right: maxX, .top: maxY, .bottom: maxY]
        var chosen: [Side: Int] = [:]
        var borderWalk: [Side: Int] = [:]
        for side in Side.allCases {
            let depth = searchDepths[side] ?? maxX
            let minimum = side == .left || side == .right ? minX : minY
            if let border = borderEnd(
                side: side,
                lab: lab,
                width: width,
                height: height,
                outer: outer,
                minimum: minimum,
                maximum: depth
            ) {
                chosen[side] = border
                borderWalk[side] = border
            } else {
                chosen[side] = chooseInner(side: side, set: innerSets[side]!, outer: outer).position
            }
        }
        let inner = CardCenteringEdges(
            left: chosen[.left]!,
            top: chosen[.top]!,
            right: chosen[.right]!,
            bottom: chosen[.bottom]!
        )
        let pinned = [
            (inner.left - outer.left, minX, maxX),
            (outer.right - inner.right, minX, maxX),
            (inner.top - outer.top, minY, maxY),
            (outer.bottom - inner.bottom, minY, maxY)
        ].contains { border, lower, upper in border <= lower || border >= upper }

        let scaleX = Double(outputWidth) / Double(width)
        let scaleY = Double(outputHeight) / Double(height)
        let candidateLedger = Self.activeCandidateLedger
            ?? CandidateLedger(workingWidth: outputWidth, workingHeight: outputHeight)
        func ledgerPoint(x: Double, y: Double) -> CardCenteringPoint {
            CardCenteringPoint(x: x * scaleX, y: y * scaleY)
        }

        func ledgerLine(side: Side, position: Int) -> [CardCenteringPoint] {
            switch side {
            case .left, .right:
                return [
                    ledgerPoint(x: Double(position), y: Double(yRange.lowerBound)),
                    ledgerPoint(x: Double(position), y: Double(max(yRange.lowerBound, yRange.upperBound - 1)))
                ]
            case .top, .bottom:
                return [
                    ledgerPoint(x: Double(xRange.lowerBound), y: Double(position)),
                    ledgerPoint(x: Double(max(xRange.lowerBound, xRange.upperBound - 1)), y: Double(position))
                ]
            }
        }

        func ledgerQuadEdge(_ quad: CardCenteringQuad, side: Side) -> [CardCenteringPoint] {
            switch side {
            case .left: [quad.topLeft, quad.bottomLeft]
            case .right: [quad.topRight, quad.bottomRight]
            case .top: [quad.topLeft, quad.topRight]
            case .bottom: [quad.bottomLeft, quad.bottomRight]
            }
        }

        func appendGradientCandidates(
            _ set: CandidateSet,
            family: String,
            side: Side,
            source: String,
            selectedPosition: Int?,
            selectedReason: String,
            role: String
        ) {
            for candidate in set.candidates {
                let selected = selectedPosition == candidate.position
                candidateLedger.append(
                    family: family,
                    side: String(describing: side),
                    source: source,
                    workingGeometry: ledgerLine(side: side, position: candidate.position),
                    support: Double(candidate.support),
                    transitionStrength: Double(candidate.strength),
                    baseline: Double(set.baseline),
                    mad: Double(set.mad),
                    threshold: Double(set.threshold),
                    proposedSemanticRole: role,
                    selected: selected,
                    rejectionReason: selected ? nil : selectedReason
                )
            }
        }

        let scalarOuterPositions: [Side: Int] = [
            .left: outer.left,
            .right: outer.right,
            .top: outer.top,
            .bottom: outer.bottom
        ]
        let scalarInnerPositions: [Side: Int] = [
            .left: inner.left,
            .right: inner.right,
            .top: inner.top,
            .bottom: inner.bottom
        ]
        let outerSets: [Side: CandidateSet] = [
            .left: leftOuterSet,
            .right: rightOuterSet,
            .top: topOuterSet,
            .bottom: bottomOuterSet
        ]
        for side in Side.allCases {
            let outerReason: String
            let outerSelectedPosition: Int?
            if outline != nil {
                outerReason = "scalar_mask_outline_won"
                outerSelectedPosition = nil
            } else if (side == .left || side == .right), silhouette != nil {
                outerReason = "scalar_silhouette_won"
                outerSelectedPosition = nil
            } else {
                outerReason = "not_selected_by_scalar_selector"
                outerSelectedPosition = scalarOuterPositions[side]
            }
            appendGradientCandidates(
                outerSets[side]!,
                family: "outer",
                side: side,
                source: "scalar.gradient.outer",
                selectedPosition: outerSelectedPosition,
                selectedReason: outerReason,
                role: "physical_outer_candidate"
            )
            appendGradientCandidates(
                innerSets[side]!,
                family: "inner",
                side: side,
                source: "scalar.gradient.inner",
                selectedPosition: borderWalk[side] == nil ? scalarInnerPositions[side] : nil,
                selectedReason: borderWalk[side] == nil
                    ? "not_selected_by_scalar_selector"
                    : "scalar_border_walk_won",
                role: "untyped_inner_reference"
            )
        }

        if let silhouette {
            for (side, position) in [(Side.left, silhouette.left), (Side.right, silhouette.right)] {
                let selected = outline == nil && scalarOuterPositions[side] == position
                candidateLedger.append(
                    family: "outer",
                    side: String(describing: side),
                    source: "scalar.silhouette",
                    workingGeometry: ledgerLine(side: side, position: position),
                    support: 1,
                    transitionStrength: 1,
                    proposedSemanticRole: "physical_outer_candidate",
                    selected: selected,
                    rejectionReason: selected ? nil : "not_selected_by_scalar_selector"
                )
            }
        }

        if let outline {
            for side in Side.allCases {
                let geometry = ledgerQuadEdge(outline.quad, side: side).map {
                    ledgerPoint(x: $0.x, y: $0.y)
                }
                candidateLedger.append(
                    family: "outer",
                    side: String(describing: side),
                    source: "scalar.mask_outline",
                    workingGeometry: geometry,
                    support: outline.edgeSupport,
                    transitionStrength: outline.edgeSupport,
                    proposedSemanticRole: "physical_outer_candidate",
                    selected: true
                )
            }
        }

        for side in Side.allCases {
            guard let position = borderWalk[side] else { continue }
            candidateLedger.append(
                family: "inner",
                side: String(describing: side),
                source: "scalar.border_walk",
                workingGeometry: ledgerLine(side: side, position: position),
                support: 1,
                transitionStrength: 0,
                proposedSemanticRole: "untyped_inner_reference",
                selected: true
            )
        }
        return ScalarDetection(
            rgb: pixels,
            lab: lab,
            evidenceWidth: width,
            evidenceHeight: height,
            outputScaleX: scaleX,
            outputScaleY: scaleY,
            borderColor: borderColor(pixels: pixels, width: width, height: height),
            outline: outline.map { scaled($0, x: scaleX, y: scaleY) },
            outer: scaled(outer, x: scaleX, y: scaleY),
            inner: scaled(inner, x: scaleX, y: scaleY),
            pinned: pinned
        )
    }

    private static let linearizedBytes: [Float] = (0...255).map { byte in
        let value = Float(byte) / 255
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func labPixels(from pixels: [Pixel]) -> [Pixel] {
#if DEBUG
        if useReferenceCalculations { return pixels.map { rgbToLab($0, useByteLookup: false) } }
#endif
        var result = [Pixel](repeating: Pixel(l: 0, a: 0, b: 0), count: pixels.count)
        TCSCenteringConvertLab(pixels, &result, pixels.count, linearizedBytes)
        return result
    }

    private static func rgbToLab(_ rgb: Pixel, useByteLookup: Bool) -> Pixel {
        func linear(_ value: Float) -> Float {
            // Only decoded byte channels enter this path. The table computes
            // the same Float expression once for each of the 256 values.
            if useByteLookup { return linearizedBytes[Int((value * 255).rounded())] }
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let r = linear(rgb.l), g = linear(rgb.a), b = linear(rgb.b)
        let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
        let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
        let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
        func f(_ value: Float) -> Float {
            value > 0.008856 ? pow(value, 1 / 3) : 7.787 * value + 16 / 116
        }
        let fx = f(x), fy = f(y), fz = f(z)
        return Pixel(l: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

#if DEBUG
    /// Compare the optimized kernels with the original Float arithmetic on all
    /// channel values and 65,536 color combinations, including field boundaries.
    static func pixelKernelsMatchReferenceForDiagnostics() -> Bool {
        let rgb = (0..<65_536).map { value -> Pixel in
            let r = value / 256, g = value % 256, b = (r + g) % 256
            return Pixel(l: Float(r) / 255, a: Float(g) / 255, b: Float(b) / 255)
        }
        let bytes = (0..<65_536).flatMap { value -> [UInt8] in
            let r = value / 256, g = value % 256
            return [UInt8(r), UInt8(g), UInt8((r + g) % 256), UInt8(value % 256)]
        }
        var decoded = [Pixel](repeating: Pixel(l: 0, a: 0, b: 0), count: rgb.count)
        TCSCenteringDecodeRGBA(bytes, &decoded, rgb.count)
        for index in rgb.indices {
            guard decoded[index].l.bitPattern == rgb[index].l.bitPattern,
                  decoded[index].a.bitPattern == rgb[index].a.bitPattern,
                  decoded[index].b.bitPattern == rgb[index].b.bitPattern else { return false }
        }
        var lab = [Pixel](repeating: Pixel(l: 0, a: 0, b: 0), count: rgb.count)
        TCSCenteringConvertLab(rgb, &lab, rgb.count, linearizedBytes)
        for index in rgb.indices {
            let expected = rgbToLab(rgb[index], useByteLookup: false)
            guard lab[index].l.bitPattern == expected.l.bitPattern,
                  lab[index].a.bitPattern == expected.a.bitPattern,
                  lab[index].b.bitPattern == expected.b.bitPattern else { return false }
        }
        for count in [0, 1, 2, 3, 255, 256, 1_023] {
            let floats = lab.prefix(count).map(\.a)
            let doubles = floats.map { Double($0) / 3 }
            var floatScratch = floats, doubleScratch = doubles
            let floatMedian = floatScratch.withUnsafeMutableBufferPointer {
                TCSCenteringMedianFloat($0.baseAddress, $0.count)
            }
            let doubleMedian = doubleScratch.withUnsafeMutableBufferPointer {
                TCSCenteringMedianDouble($0.baseAddress, $0.count)
            }
            guard floatMedian.bitPattern == referenceMedian(floats).bitPattern,
                  doubleMedian.bitPattern == referenceMedian(doubles).bitPattern else { return false }
        }
        let width = 256, height = 256
        var gx = [Float](repeating: 0, count: height * (width - 1))
        var gy = [Float](repeating: 0, count: (height - 1) * width)
        TCSCenteringGradients(lab, Int32(width), Int32(height), &gx, &gy)
        for y in 0..<height {
            for x in 0..<(width - 1) {
                guard gx[y * (width - 1) + x].bitPattern == distance(lab[y * width + x], lab[y * width + x + 1]).bitPattern else { return false }
            }
        }
        for y in 0..<(height - 1) {
            for x in 0..<width {
                guard gy[y * width + x].bitPattern == distance(lab[y * width + x], lab[(y + 1) * width + x]).bitPattern else { return false }
            }
        }
        for (xRange, yRange) in [(0..<(width - 1), 0..<(height - 1)), (7..<31, 11..<43)] {
            var vertical = [Float](repeating: 0, count: xRange.count)
            var horizontal = [Float](repeating: 0, count: yRange.count)
            TCSCenteringVerticalScores(gx, Int32(width - 1), Int32(xRange.lowerBound), Int32(xRange.upperBound),
                                       Int32(yRange.lowerBound), Int32(yRange.upperBound), &vertical)
            TCSCenteringHorizontalScores(gy, Int32(width), Int32(xRange.lowerBound), Int32(xRange.upperBound),
                                         Int32(yRange.lowerBound), Int32(yRange.upperBound), &horizontal)
            for x in xRange {
                var total: Float = 0
                for y in yRange { total += gx[y * (width - 1) + x] }
                guard vertical[x - xRange.lowerBound].bitPattern == (total / Float(yRange.count)).bitPattern else { return false }
            }
            for y in yRange {
                var total: Float = 0
                for x in xRange { total += gy[y * width + x] }
                guard horizontal[y - yRange.lowerBound].bitPattern == (total / Float(xRange.count)).bitPattern else { return false }
            }
        }
        var silhouette = [Int](repeating: 0, count: width)
        var expectedSilhouette = silhouette
        for y in 0..<height {
            let row = y * width, left = lab[row], right = lab[row + width - 1]
            lab.withUnsafeBufferPointer { buffer in
                TCSCenteringSilhouetteRow(buffer.baseAddress! + row, Int32(width), left, right, &silhouette)
            }
            for x in 0..<width {
                let progress = Float(x) / Float(width - 1)
                let background = Pixel(l: left.l + progress * (right.l - left.l),
                                       a: left.a + progress * (right.a - left.a),
                                       b: left.b + progress * (right.b - left.b))
                if distance(lab[row + x], background) >= 8 { expectedSilhouette[x] += 1 }
            }
        }
        guard silhouette == expectedSilhouette else { return false }
        for threshold in [Float(0), 5, 10, 80] {
            let background = lab[32_768]
            var columns = [Int](repeating: 0, count: width), rows = [Int](repeating: 0, count: height)
            var first = [Int](repeating: -1, count: height), last = first
            TCSCenteringForeground(lab, Int32(width), Int32(height), background, threshold, &columns, &rows, &first, &last)
            var expectedColumns = [Int](repeating: 0, count: width), expectedRows = [Int](repeating: 0, count: height)
            var expectedFirst = [Int](repeating: -1, count: height), expectedLast = expectedFirst
            for y in 0..<height {
                for x in 0..<width where distance(lab[y * width + x], background) >= threshold {
                    expectedColumns[x] += 1; expectedRows[y] += 1
                    if expectedFirst[y] < 0 { expectedFirst[y] = x }
                    expectedLast[y] = x
                }
            }
            guard columns == expectedColumns, rows == expectedRows,
                  first == expectedFirst, last == expectedLast else { return false }
        }
        return true
    }
#endif

    private static func distance(_ lhs: Pixel, _ rhs: Pixel) -> Float {
        let l = lhs.l - rhs.l, a = lhs.a - rhs.a, b = lhs.b - rhs.b
        return sqrt(l * l + a * a + b * b)
    }

    private static func verticalScores(_ gradient: [Float], width: Int, height: Int, xRange: Range<Int>, yRange: Range<Int>) -> [Float] {
        let gradientWidth = width - 1
#if DEBUG
        if useReferenceCalculations {
        return xRange.map { x in
            var total: Float = 0
            for y in yRange { total += gradient[y * gradientWidth + x] }
            return total / Float(max(1, yRange.count))
        }
        }
#endif
        var scores = [Float](repeating: 0, count: xRange.count)
        TCSCenteringVerticalScores(gradient, Int32(gradientWidth), Int32(xRange.lowerBound), Int32(xRange.upperBound),
                                   Int32(yRange.lowerBound), Int32(yRange.upperBound), &scores)
        return scores
    }

    private static func horizontalScores(_ gradient: [Float], width: Int, height: Int, yRange: Range<Int>, xRange: Range<Int>) -> [Float] {
#if DEBUG
        if useReferenceCalculations {
        return yRange.map { y in
            var total: Float = 0
            for x in xRange { total += gradient[y * width + x] }
            return total / Float(max(1, xRange.count))
        }
        }
#endif
        var scores = [Float](repeating: 0, count: yRange.count)
        TCSCenteringHorizontalScores(gradient, Int32(width), Int32(xRange.lowerBound), Int32(xRange.upperBound),
                                     Int32(yRange.lowerBound), Int32(yRange.upperBound), &scores)
        return scores
    }

    private static func candidates(
        _ scores: [Float],
        offset: Int,
        madMultiplier: Float = 1.2,
        smoothingRadius: Int = 2,
        peakThresholdFraction: Float = 0.12
    ) -> CandidateSet {
        guard !scores.isEmpty else {
            return CandidateSet(
                candidates: [Candidate(position: offset, strength: 0, support: 0)],
                baseline: 0,
                mad: 0,
                threshold: 0
            )
        }
        let radius = max(0, smoothingRadius)
        let smoothed = scores.indices.map { index -> Float in
            let range = max(0, index - radius)...min(scores.count - 1, index + radius)
            return range.reduce(0) { $0 + scores[$1] } / Float(range.count)
        }
        let baseline = median(smoothed)
        let mad = median(smoothed.map { abs($0 - baseline) })
        let maximum = smoothed.max() ?? 0
        let threshold = max(baseline + madMultiplier * max(mad, 0.000_001), peakThresholdFraction * maximum)
        var found: [Int: Candidate] = [:]

        for index in smoothed.indices {
            let left = index == 0 ? -Float.infinity : smoothed[index - 1]
            let right = index == smoothed.count - 1 ? -Float.infinity : smoothed[index + 1]
            guard smoothed[index] >= left, smoothed[index] >= right, smoothed[index] >= threshold else { continue }
            let refinement = max(0, index - radius)...min(scores.count - 1, index + radius)
            let rawIndex = refinement.max(by: { scores[$0] < scores[$1] }) ?? index
            let position = offset + rawIndex
            let supportRange = max(0, rawIndex - radius)...min(scores.count - 1, rawIndex + radius)
            let support = Float(supportRange.filter { smoothed[$0] >= threshold }.count)
                / Float(max(1, supportRange.count))
            let candidate = Candidate(
                position: position,
                strength: scores[rawIndex],
                support: support
            )
            if let existing = found[position], existing.strength >= candidate.strength {
                continue
            }
            found[position] = candidate
        }
        if found.isEmpty, let strongest = scores.indices.max(by: { scores[$0] < scores[$1] }) {
            let supportRange = max(0, strongest - 2)...min(scores.count - 1, strongest + 2)
            found[offset + strongest] = Candidate(
                position: offset + strongest,
                strength: scores[strongest],
                support: Float(supportRange.filter { smoothed[$0] >= threshold }.count)
                    / Float(max(1, supportRange.count))
            )
        }
        return CandidateSet(
            candidates: found.values.sorted { $0.position < $1.position },
            baseline: baseline,
            mad: mad,
            threshold: threshold
        )
    }

    /// Separates a card from the scanner bed by comparing every row with robust
    /// background samples at the far left and right. A real card occupies a
    /// wide, continuous run of columns; dust and scanner seams do not.
    private static func verticalSilhouetteEdges(
        lab: [Pixel],
        width: Int,
        height: Int,
        yRange: Range<Int>,
        cardHeight: Int
    ) -> (left: Int, right: Int)? {
        guard width > 20, height > 20, !yRange.isEmpty else { return nil }
        let sampleWidth = clamped(Int((Double(width) * 0.02).rounded()), 6, min(24, width / 4))
        var foregroundCounts = [Int](repeating: 0, count: width)

        for y in yRange {
            let row = y * width
            let leftSamples = (0..<sampleWidth).map { lab[row + $0] }
            let rightSamples = ((width - sampleWidth)..<width).map { lab[row + $0] }
            let leftBackground = medianPixel(leftSamples)
            let rightBackground = medianPixel(rightSamples)
#if DEBUG
            if useReferenceCalculations {
            for x in 0..<width {
                let progress = Float(x) / Float(max(width - 1, 1))
                let background = Pixel(
                    l: leftBackground.l + progress * (rightBackground.l - leftBackground.l),
                    a: leftBackground.a + progress * (rightBackground.a - leftBackground.a),
                    b: leftBackground.b + progress * (rightBackground.b - leftBackground.b)
                )
                if distance(lab[row + x], background) >= 8 {
                    foregroundCounts[x] += 1
                }
            }
            } else {
                lab.withUnsafeBufferPointer { buffer in
                    TCSCenteringSilhouetteRow(buffer.baseAddress! + row, Int32(width), leftBackground, rightBackground, &foregroundCounts)
                }
            }
#else
            lab.withUnsafeBufferPointer { buffer in
                TCSCenteringSilhouetteRow(buffer.baseAddress! + row, Int32(width), leftBackground, rightBackground, &foregroundCounts)
            }
#endif
        }

        let occupancy = foregroundCounts.map { Float($0) / Float(yRange.count) }
        let smoothed = occupancy.indices.map { index -> Float in
            let range = max(0, index - 4)...min(width - 1, index + 4)
            return range.reduce(0) { $0 + occupancy[$1] } / Float(range.count)
        }

        var runs: [(lower: Int, upper: Int)] = []
        var runStart: Int?
        for x in smoothed.indices {
            if smoothed[x] >= 0.60, runStart == nil {
                runStart = x
            }
            if let start = runStart, smoothed[x] < 0.60 || x == width - 1 {
                let end = smoothed[x] < 0.60 ? x - 1 : x
                if end > start { runs.append((start, end)) }
                runStart = nil
            }
        }

        let plausible = runs.filter {
            let aspect = Double($0.upper - $0.lower) / Double(max(cardHeight, 1))
            return (0.62...0.82).contains(aspect)
        }
        guard let card = plausible.max(by: {
            ($0.upper - $0.lower) < ($1.upper - $1.lower)
        }) else { return nil }

        return (max(0, card.lower - 1), min(width - 1, card.upper))
    }

    // MARK: - Card outline

    /// The card's bounding box, from where it stops looking like the background.
    ///
    /// Background is estimated from a thin ring around the image and taken as a
    /// median, so it survives a card that touches one or two edges. A pixel is
    /// foreground when it differs from that background by more than the
    /// background's own spread, which is what lets a near-white border be found
    /// against a light table without also turning film grain into a card.
    ///
    /// Occupancy is compared against the strongest column and row rather than
    /// against the image, because "how much of the frame does a card fill" is
    /// exactly the thing that cannot be assumed here.
    ///
    /// Returns `nil` rather than a guess whenever the result is not shaped like
    /// a card — a bled-to-the-edge scan, a busy background — and the caller
    /// falls back to the gradient scan.
    /// The median colour of a thin ring around the image — what the card is
    /// sitting on. Taken in RGB so it can be used directly as a fill.
    private static func borderColor(
        pixels: [Pixel],
        width: Int,
        height: Int
    ) -> UIColor {
        let ring = ringWidth(width: width, height: height)
        var red: [Float] = [], green: [Float] = [], blue: [Float] = []
        for index in ringIndices(width: width, height: height, ring: ring) {
            let pixel = pixels[index]
            red.append(pixel.l); green.append(pixel.a); blue.append(pixel.b)
        }
        guard !red.isEmpty else { return .white }
        return UIColor(
            red: CGFloat(median(red)),
            green: CGFloat(median(green)),
            blue: CGFloat(median(blue)),
            alpha: 1
        )
    }

    private static func ringWidth(width: Int, height: Int) -> Int {
        clamped(Int((Double(Swift.min(width, height)) * 0.01).rounded()), 2, 24)
    }

    /// Indices of the ring, sampled the same way for the colour and the mask so
    /// the two always describe the same pixels.
    private static func ringIndices(width: Int, height: Int, ring: Int) -> [Int] {
        var indices: [Int] = []
        indices.reserveCapacity((width + height) * ring)
        for y in 0..<height {
            if y < ring || y >= height - ring {
                for x in stride(from: 0, to: width, by: 2) { indices.append(y * width + x) }
            } else {
                for x in 0..<ring { indices.append(y * width + x) }
                for x in (width - ring)..<width { indices.append(y * width + x) }
            }
        }
        return indices
    }

    /// Vision supplies a rectangle proposal without making the centering
    /// decision for us. It is only used to establish the physical card quad;
    /// inner geometry is still scored independently below. Working on the
    /// already orientation-normalized image keeps EXIF and detector coordinates
    /// in the same space.
    private static func visionCardOutline(
        image: UIImage,
        width: Int,
        height: Int,
        ledgerScaleX: Double = 1,
        ledgerScaleY: Double = 1
    ) -> CardOutline? {
        guard let cgImage = image.cgImage else { return nil }
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.45
        // Vision measures the shorter side over the longer side, even for a
        // landscape rectangle. Its supported maximum is 1.0.
        request.maximumAspectRatio = 1.0
        // This is a quality floor, not a framing assumption. The same image
        // may arrive cropped or with a card farther from the camera, so the
        // detector must not require a fixed fraction of the source canvas.
        request.minimumSize = 0.01
        request.quadratureTolerance = 30
        request.maximumObservations = 12
        request.minimumConfidence = 0.20

        // A card's front artwork window is not constrained to the card's
        // portrait aspect ratio. Keep this second proposal set separate from
        // the physical-card detector: a broad request is useful for finding a
        // landscape art panel, but its smaller text boxes must never be allowed
        // to replace the outer card quad.
        let broadRequest = VNDetectRectanglesRequest()
        broadRequest.minimumAspectRatio = 0.12
        broadRequest.maximumAspectRatio = 1.0
        broadRequest.minimumSize = 0.01
        broadRequest.quadratureTolerance = 30
        broadRequest.maximumObservations = 20
        broadRequest.minimumConfidence = 0.10

        do {
            try VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:]).perform([request, broadRequest])
        } catch {
            // Retain the request failure with the analysis evidence so a
            // scalar fallback does not look like a successful Vision pass.
            Self.activeEvidence?.visionFailure = String(describing: error)
            return nil
        }

        func makeQuads(
            from results: [VNRectangleObservation]?,
            minimumConfidence: Float
        ) -> [CardCenteringQuad] {
            (results ?? [])
            .filter { $0.confidence >= minimumConfidence }
            .map { observation in
                CardCenteringQuad(
                    topLeft: visionPoint(
                        observation.topLeft,
                        targetWidth: width,
                        targetHeight: height
                    ),
                    topRight: visionPoint(
                        observation.topRight,
                        targetWidth: width,
                        targetHeight: height
                    ),
                    bottomRight: visionPoint(
                        observation.bottomRight,
                        targetWidth: width,
                        targetHeight: height
                    ),
                    bottomLeft: visionPoint(
                        observation.bottomLeft,
                        targetWidth: width,
                        targetHeight: height
                    )
                )
            }
            .filter { quad in
                let area = abs(polygonArea(quad.points))
                let aspect = quad.rectifiedAspectRatio
                return area >= 100
                    && (0.45...2.0).contains(aspect)
                    && quad.points.allSatisfy { point in
                        point.x >= -Double(width) * 0.08
                            && point.x <= Double(width) * 1.08
                            && point.y >= -Double(height) * 0.08
                            && point.y <= Double(height) * 1.08
                    }
            }
            .sorted { abs(polygonArea($0.points)) > abs(polygonArea($1.points)) }
        }

        let quads = makeQuads(from: request.results, minimumConfidence: 0.20)

        guard !quads.isEmpty else { return nil }
        let nominalAspect = 5.0 / 7.0
        func aspectResidual(_ quad: CardCenteringQuad) -> Double {
            let measured = quad.rectifiedAspectRatio
            let shortToLong = measured > 1 ? 1 / measured : measured
            return abs(shortToLong - nominalAspect) / nominalAspect
        }
        let nestedPairs: [(outerIndex: Int, innerIndex: Int)] = quads.indices.flatMap { outerIndex in
            quads.indices.compactMap { innerIndex in
                guard outerIndex != innerIndex else { return nil }
                let enclosing = quads[outerIndex]
                let candidate = quads[innerIndex]
                let enclosingArea = abs(polygonArea(enclosing.points))
                let candidateArea = abs(polygonArea(candidate.points))
                guard enclosingArea > candidateArea,
                      isVisionCardShaped(candidate),
                      candidateArea / max(enclosingArea, .ulpOfOne) >= 0.90,
                      candidateArea / max(enclosingArea, .ulpOfOne) <= 0.985,
                      candidate.rectifiedAspectRatio / max(enclosing.rectifiedAspectRatio, .ulpOfOne) >= 0.96,
                      candidate.rectifiedAspectRatio / max(enclosing.rectifiedAspectRatio, .ulpOfOne) <= 1.04,
                      contains(enclosing, candidate.points) else { return nil }
                let enclosingCenter = midpoint(enclosing.points)
                let candidateCenter = midpoint(candidate.points)
                let candidateWidth = max(enclosing.topLength, enclosing.bottomLength)
                let candidateHeight = max(enclosing.leftLength, enclosing.rightLength)
                guard abs(candidateCenter.x - enclosingCenter.x) <= candidateWidth * 0.04,
                      abs(candidateCenter.y - enclosingCenter.y) <= candidateHeight * 0.04 else { return nil }
                let border = enclosing.borderDistances(to: candidate)
                guard [border.left, border.top, border.right, border.bottom].allSatisfy({ $0 >= 2 }) else {
                    return nil
                }
                return (outerIndex, innerIndex)
            }
        }
        let selectedPair = nestedPairs.max { lhs, rhs in
            let lhsArea = abs(polygonArea(quads[lhs.innerIndex].points))
            let rhsArea = abs(polygonArea(quads[rhs.innerIndex].points))
            return lhsArea < rhsArea
        }
        let largestArea = abs(polygonArea(quads[0].points))
        // A crop can leave the crop boundary as the largest card-shaped
        // rectangle. If that boundary encloses a second, similarly shaped
        // proposal with a substantial (but not sleeve-sized) inset, use the
        // contained proposal as the physical card. This is deliberately gated
        // on the enclosing quad touching the image frame; an inner printed
        // border inside a normally framed card must not win this arbitration.
        let frameEnclosedCard = quads.indices.dropFirst().filter { candidateIndex in
            let frame = quads[0]
            let candidate = quads[candidateIndex]
            // Every corner of a true image-frame crop boundary sits on an image
            // edge; checking `.min()` previously allowed a single tight margin
            // on a normally framed card to promote its printed border to outer.
            let frameMargin = frame.points.map { point in
                let horizontal = min(point.x, Double(width) - point.x) / Double(max(width, 1))
                let vertical = min(point.y, Double(height) - point.y) / Double(max(height, 1))
                return min(horizontal, vertical)
            }.max() ?? 1
            let areaRatio = abs(polygonArea(candidate.points)) / max(largestArea, .ulpOfOne)
            let candidateAspectResidual = aspectResidual(candidate)
            let candidateCenter = midpoint(candidate.points)
            let frameCenter = midpoint(frame.points)
            let candidateWidth = max(candidate.topLength, candidate.bottomLength)
            let candidateHeight = max(candidate.leftLength, candidate.rightLength)
            let frameMinX = frame.points.map(\.x).min() ?? 0
            let frameMaxX = frame.points.map(\.x).max() ?? 0
            let frameMinY = frame.points.map(\.y).min() ?? 0
            let frameMaxY = frame.points.map(\.y).max() ?? 0
            let candidateWithinFrame = candidate.points.allSatisfy { point in
                point.x >= frameMinX
                    && point.x <= frameMaxX
                    && point.y >= frameMinY
                    && point.y <= frameMaxY
            }
            // A real crop boundary is expected to touch the image frame, not
            // merely sit inside the ordinary photo margin around a card. The
            // previous 4% allowance promoted the printed image rectangle on
            // several normally framed card backs to the physical outer.
            return frameMargin <= 0.02
                && (0.75...0.90).contains(areaRatio)
                && candidateAspectResidual <= 0.04
                && abs(candidateCenter.x - frameCenter.x) <= candidateWidth * 0.06
                && abs(candidateCenter.y - frameCenter.y) <= candidateHeight * 0.06
                && candidateWithinFrame
        }.max { lhs, rhs in
            abs(polygonArea(quads[lhs].points)) < abs(polygonArea(quads[rhs].points))
        }
        // A sleeve or slab can be the largest rectangle without satisfying
        // the card's aspect guard. Give a substantial card-shaped candidate
        // priority over a plastic-rim pair; keep the pair for tight sleeves.
        let outerIndex = preferredVisionOuterIndex(
            quads, selectedPairInnerIndex: selectedPair?.innerIndex,
            frameEnclosedCard: frameEnclosedCard
        )
        let outer = quads[outerIndex]
        let outerArea = abs(polygonArea(outer.points))
        let outerWidth = (outer.topLength + outer.bottomLength) / 2
        let outerHeight = (outer.leftLength + outer.rightLength) / 2
        let sleeveAmbiguity = nestedPairs.count > 1 ? 0.25 : (selectedPair == nil ? 0 : 0.05)
        func hasBalancedOppositeEdges(_ candidate: CardCenteringQuad) -> Bool {
            let horizontalBalance = min(candidate.topLength, candidate.bottomLength)
                / max(candidate.topLength, candidate.bottomLength, .ulpOfOne)
            let verticalBalance = min(candidate.leftLength, candidate.rightLength)
                / max(candidate.leftLength, candidate.rightLength, .ulpOfOne)
            return horizontalBalance >= 0.80 && verticalBalance >= 0.80
        }
        let printedInner = quads.indices.first(where: { index in
            guard index != outerIndex else { return false }
            let candidate = quads[index]
            let candidateArea = abs(polygonArea(candidate.points))
            let candidateWidth = (candidate.topLength + candidate.bottomLength) / 2
            let candidateHeight = (candidate.leftLength + candidate.rightLength) / 2
            let printedBorderShape = (0.55...0.85).contains(candidate.rectifiedAspectRatio)
                && candidateWidth >= outerWidth * 0.65
                && candidateHeight >= outerHeight * 0.65
            return candidateArea < outerArea * 0.985
                && candidateArea > outerArea * 0.15
                && printedBorderShape
                && hasBalancedOppositeEdges(candidate)
                && contains(outer, candidate.points)
        }).map { quads[$0] }

        let broadQuads = makeQuads(from: broadRequest.results, minimumConfidence: 0.08)
        let artWindow = broadQuads.first { candidate in
            let candidateArea = abs(polygonArea(candidate.points))
            let candidateAspect = candidate.rectifiedAspectRatio
            let outerCenter = midpoint(outer.points)
            let candidateCenter = midpoint(candidate.points)
            let cardWidth = max(outer.topLength, outer.bottomLength)
            let cardHeight = max(outer.leftLength, outer.rightLength)
            let candidateWidth = (candidate.topLength + candidate.bottomLength) / 2
            let candidateHeight = (candidate.leftLength + candidate.rightLength) / 2
            let portraitArtWindow = (0.58...0.85).contains(candidateAspect)
            let landscapeArtWindow = (0.90...1.30).contains(candidateAspect)
            let heightIsGradeable = portraitArtWindow
                ? (cardHeight * 0.88...cardHeight * 0.98).contains(candidateHeight)
                : candidateHeight <= cardHeight * 0.75
            return candidateArea < outerArea * 0.96
                && candidateArea > outerArea * 0.12
                // A gradeable art window may be landscape, but an unusually
                // shallow interior field is more often a content region than
                // a stable printed frame. Staying conservative here makes the
                // result decline instead of reporting a precise-looking ratio
                // from a light region with no reliable border reference.
                && (portraitArtWindow || landscapeArtWindow)
                && candidateWidth >= cardWidth * 0.55
                && candidateHeight >= cardHeight * 0.25
                && heightIsGradeable
                && abs(candidateCenter.x - outerCenter.x) <= cardWidth * 0.10
                && candidateCenter.y <= outerCenter.y + cardHeight * 0.05
                && hasBalancedOppositeEdges(candidate)
                // A text box or a diagonal artwork detail can be rectangle-
                // shaped without being a frame. A real printed frame remains
                // close to a pair of parallel long/short edges in this macro
                // corpus; reject proposals whose opposite sides visibly fan.
                && parallelismResidual(for: candidate) <= 2.5
                && contains(outer, candidate.points)
        }
        let inner = artWindow ?? printedInner
        let innerReference: CardCenteringInnerReference = artWindow != nil
            ? .artWindow
            : (printedInner != nil ? .printedBorder : .none)
        let innerSupport = inner == nil ? 0 : 0.80
        let candidateLedger = Self.activeCandidateLedger
            ?? CandidateLedger(workingWidth: Int(Double(width) * ledgerScaleX), workingHeight: Int(Double(height) * ledgerScaleY))
        func scaledLedgerPoint(_ point: CardCenteringPoint) -> CardCenteringPoint {
            CardCenteringPoint(
                x: point.x * ledgerScaleX,
                y: point.y * ledgerScaleY
            )
        }

        func ledgerVisionEdge(_ quad: CardCenteringQuad, side: Side) -> [CardCenteringPoint] {
            switch side {
            case .left:
                return [scaledLedgerPoint(quad.topLeft), scaledLedgerPoint(quad.bottomLeft)]
            case .right:
                return [scaledLedgerPoint(quad.topRight), scaledLedgerPoint(quad.bottomRight)]
            case .top:
                return [scaledLedgerPoint(quad.topLeft), scaledLedgerPoint(quad.topRight)]
            case .bottom:
                return [scaledLedgerPoint(quad.bottomLeft), scaledLedgerPoint(quad.bottomRight)]
            }
        }

        func appendVisionCandidate(
            _ quad: CardCenteringQuad,
            family: String,
            source: String,
            role: String,
            selected: Bool,
            rejectionReason: String?
        ) {
            for side in Side.allCases {
                candidateLedger.append(
                    family: family,
                    side: String(describing: side),
                    source: source,
                    workingGeometry: ledgerVisionEdge(quad, side: side),
                    support: 1,
                    transitionStrength: 1,
                    proposedSemanticRole: role,
                    selected: selected,
                    rejectionReason: rejectionReason
                )
            }
        }

        for (index, quad) in quads.enumerated() {
            let selected = index == outerIndex
            let role: String
            if selected {
                role = "physical_outer_candidate"
            } else if selectedPair?.outerIndex == index {
                role = "sleeve_outer_candidate"
            } else {
                role = "unknown_outer_candidate"
            }
            appendVisionCandidate(
                quad,
                family: "outer",
                source: "vision.card_rectangle",
                role: role,
                selected: selected,
                rejectionReason: selected ? nil : "not_selected_by_current_outer_selector"
            )
            guard index != outerIndex else { continue }
            let isPrintedInner = printedInner == quad
            appendVisionCandidate(
                quad,
                family: "inner",
                source: "vision.card_rectangle",
                role: isPrintedInner ? "printed_border" : "unknown_inner_candidate",
                selected: isPrintedInner,
                rejectionReason: isPrintedInner ? nil : "not_selected_by_current_printed_inner_selector"
            )
        }

        for quad in broadQuads {
            let selected = artWindow == quad
            appendVisionCandidate(
                quad,
                family: "inner",
                source: "vision.broad_rectangle",
                role: selected ? "art_window" : "unknown_inner_candidate",
                selected: selected,
                rejectionReason: selected ? nil : "not_selected_by_current_art_window_selector"
            )
        }

        func skew(for quad: CardCenteringQuad) -> Double {
            let topAngle = atan2(quad.topRight.y - quad.topLeft.y, quad.topRight.x - quad.topLeft.x)
            let bottomAngle = atan2(quad.bottomRight.y - quad.bottomLeft.y, quad.bottomRight.x - quad.bottomLeft.x)
            return lineOrientationAverage([topAngle, bottomAngle]) * 180 / .pi
        }
        let topAngle = atan2(outer.topRight.y - outer.topLeft.y, outer.topRight.x - outer.topLeft.x)
        let bottomAngle = atan2(outer.bottomRight.y - outer.bottomLeft.y, outer.bottomRight.x - outer.bottomLeft.x)
        let leftAngle = atan2(outer.bottomLeft.y - outer.topLeft.y, outer.bottomLeft.x - outer.topLeft.x)
        let rightAngle = atan2(outer.bottomRight.y - outer.topRight.y, outer.bottomRight.x - outer.topRight.x)
        // Treat edge directions as unoriented lines and average all four. The
        // side directions are shifted by 90° before averaging, so roll is not
        // inferred from only the two least-shadowed edges.
        // Roll is the common direction of the two long card edges. The side
        // edges may legitimately converge under perspective; averaging their
        // directions into roll would attenuate or exaggerate the correction.
        // If nested observations caused the selected physical quad to be an
        // inner printed rectangle, its top edge can be partially obscured and
        // its roll estimate can be biased. The largest rectangle from the
        // card-focused request is the enclosing physical silhouette (or its
        // sleeve); both share the same in-plane roll, so use that stable
        // long-edge estimate for automatic presentation correction.
        let skew = skew(for: quads[0])
        // A photographed card may have mild perspective: the side edges can
        // converge by a few degrees even though the homography is stable. Keep
        // the strict top/bottom agreement for roll, while allowing that normal
        // perspective before declaring the outline unusable. A much larger
        // convergence is still surfaced by the perspective synthetic case.
        let topParallelTolerance = 1.0 * .pi / 180
        let sideParallelTolerance = 4.0 * .pi / 180
        let edgesAreParallel = angleDifference180(topAngle, bottomAngle) <= topParallelTolerance
            && angleDifference180(leftAngle, rightAngle) <= sideParallelTolerance

        return CardOutline(
            edges: outer.projectedEdges,
            quad: outer,
            innerQuad: inner,
            innerReference: innerReference,
            innerSupport: innerSupport,
            skewDegrees: skew,
            edgesAreParallel: edgesAreParallel,
            edgeSupport: selectedPair == nil ? 1 : 0.95,
            sleeveAmbiguity: sleeveAmbiguity,
            usesVision: true
        )
    }

    /// Keep the holder fallback separate so slab and ordinary sleeve cases
    /// can be checked with deterministic candidate rectangles.
    static func isVisionCardShaped(_ quad: CardCenteringQuad) -> Bool {
        let measured = quad.rectifiedAspectRatio
        let shortToLong = measured > 1 ? 1 / measured : measured
        return abs(shortToLong - 5.0 / 7.0) / (5.0 / 7.0) <= 0.04
    }

    static func preferredVisionOuterIndex(
        _ quads: [CardCenteringQuad],
        selectedPairInnerIndex: Int?,
        frameEnclosedCard: Int?
    ) -> Int {
        guard let largest = quads.first else { return 0 }
        let largestArea = abs(polygonArea(largest.points))
        let cardShapedFallback = quads.indices.dropFirst().first { index in
            let candidate = quads[index]
            let areaShare = abs(polygonArea(candidate.points)) / max(largestArea, .ulpOfOne)
            // A grading label reduces the card's share of its holder. Keep a
            // substantial contained card eligible, but reject small boxes.
            return (0.40...0.90).contains(areaShare)
                && isVisionCardShaped(candidate)
                && contains(largest, candidate.points)
        }
        return frameEnclosedCard
            ?? (!isVisionCardShaped(largest) ? cardShapedFallback : nil)
            ?? selectedPairInnerIndex
            ?? 0
    }

    private static func midpoint(_ points: [CardCenteringPoint]) -> CardCenteringPoint {
        let count = Double(max(points.count, 1))
        return CardCenteringPoint(
            x: points.reduce(0) { $0 + $1.x } / count,
            y: points.reduce(0) { $0 + $1.y } / count
        )
    }

    private static func visionPoint(
        _ point: CGPoint,
        targetWidth: Int,
        targetHeight: Int
    ) -> CardCenteringPoint {
        CardCenteringPoint(
            x: Double(point.x) * Double(targetWidth),
            y: (1 - Double(point.y)) * Double(targetHeight)
        )
    }

    private static func polygonArea(_ points: [CardCenteringPoint]) -> Double {
        guard points.count >= 3 else { return 0 }
        return points.indices.reduce(0) { result, index in
            let next = points[(index + 1) % points.count]
            return result + points[index].x * next.y - next.x * points[index].y
        } / 2
    }

    private static func contains(_ outer: CardCenteringQuad, _ points: [CardCenteringPoint]) -> Bool {
        let outerPoints = outer.points
        let signs = outerPoints.indices.map { index -> Double in
            let next = outerPoints[(index + 1) % outerPoints.count]
            return cross(outerPoints[index], next, points[0])
        }
        guard let first = signs.first, abs(first) > .ulpOfOne else { return false }
        return points.allSatisfy { point in
            outerPoints.indices.allSatisfy { index in
                let next = outerPoints[(index + 1) % outerPoints.count]
                let value = cross(outerPoints[index], next, point)
                return value * first >= -1
            }
        }
    }

    private static func cross(_ first: CardCenteringPoint, _ second: CardCenteringPoint, _ point: CardCenteringPoint) -> Double {
        (second.x - first.x) * (point.y - first.y)
            - (second.y - first.y) * (point.x - first.x)
    }

    private static func angleDifference180(_ first: Double, _ second: Double) -> Double {
        var difference = (first - second).truncatingRemainder(dividingBy: .pi)
        if difference > .pi / 2 { difference -= .pi }
        if difference < -.pi / 2 { difference += .pi }
        return abs(difference)
    }

    private static func lineOrientationAverage(_ angles: [Double]) -> Double {
        guard !angles.isEmpty else { return 0 }
        let doubled = angles.reduce(into: (sine: 0.0, cosine: 0.0)) { result, angle in
            result.sine += sin(2 * angle)
            result.cosine += cos(2 * angle)
        }
        var average = 0.5 * atan2(doubled.sine, doubled.cosine)
        if average > .pi / 2 { average -= .pi }
        if average < -.pi / 2 { average += .pi }
        return average
    }

    private enum ProfileSide: Int, CaseIterable {
        case left, top, right, bottom

        var opposite: ProfileSide {
            switch self {
            case .left: .right
            case .right: .left
            case .top: .bottom
            case .bottom: .top
            }
        }
    }

    private struct ProfileFrame {
        let start: CardCenteringPoint
        let end: CardCenteringPoint
        let normalX: Double
        let normalY: Double
        let axisLength: Double

        func point(progress: Double, depth: Double) -> CardCenteringPoint {
            let origin = CardCenteringPoint(
                x: start.x + (end.x - start.x) * progress,
                y: start.y + (end.y - start.y) * progress
            )
            return point(origin: origin, distance: depth * axisLength)
        }

        func point(origin: CardCenteringPoint, distance: Double) -> CardCenteringPoint {
            CardCenteringPoint(x: origin.x + normalX * distance, y: origin.y + normalY * distance)
        }
    }

    private static func profileFrames(for outer: CardCenteringQuad) -> [ProfileFrame]? {
#if DEBUG
        if useReferenceCalculations { return nil }
#endif
        let centre = outer.points.reduce(into: CardCenteringPoint(x: 0, y: 0)) { result, point in
            result.x += point.x / 4
            result.y += point.y / 4
        }
        return ProfileSide.allCases.map { side in
            let start: CardCenteringPoint, end: CardCenteringPoint
            switch side {
            case .left: (start, end) = (outer.topLeft, outer.bottomLeft)
            case .top: (start, end) = (outer.topLeft, outer.topRight)
            case .right: (start, end) = (outer.topRight, outer.bottomRight)
            case .bottom: (start, end) = (outer.bottomLeft, outer.bottomRight)
            }
            let dx = end.x - start.x, dy = end.y - start.y
            let length = max(hypot(dx, dy), .ulpOfOne)
            var nx = -dy / length, ny = dx / length
            let midpoint = interpolate(start, end, amount: 0.5)
            if (centre.x - midpoint.x) * nx + (centre.y - midpoint.y) * ny < 0 { nx = -nx; ny = -ny }
            return ProfileFrame(start: start, end: end, normalX: nx, normalY: ny,
                axisLength: side == .left || side == .right ? max(outer.topLength + outer.bottomLength, 2) / 2 : max(outer.leftLength + outer.rightLength, 2) / 2)
        }
    }

    private struct GeometryLine {
        let a: Double
        let b: Double
        let c: Double
    }

    private struct InnerProfileResult {
        let quad: CardCenteringQuad
        let support: Double
        var hasCurvedEdge = false
        var inferredSide: ProfileSide? = nil
        var usedSegmentedRecovery = false
    }

    private struct ProfileEdgeFit {
        let line: GeometryLine
        let points: [CardCenteringPoint]
        let support: Double
        var isCurved = false
    }

    private enum RegisteredBackTemplateKind {
        case pokemonClassic
        case magicClassic

        var identifier: String {
            switch self {
            case .pokemonClassic: "pokemon-back-classic-v1"
            case .magicClassic: "magic-back-classic-v1"
            }
        }

        var expectedDepths: [ProfileSide: Double] {
            switch self {
            case .pokemonClassic:
                return [.left: 0.037, .top: 0.051, .right: 0.037, .bottom: 0.064]
            case .magicClassic:
                return [.left: 0.034, .top: 0.055, .right: 0.035, .bottom: 0.050]
            }
        }
    }

    private struct RegisteredBackTemplateResult {
        let quad: CardCenteringQuad
        let support: Double
        let identifier: String
        let identityScore: Double
        let identityMargin: Double
    }

    private struct RegisteredBackSideCandidate {
        let line: GeometryLine
        let geometry: [CardCenteringPoint]
        let normalizedDepth: Double
        let support: Double
        let transitionStrength: Double
        let score: Double
    }

#if DEBUG
    private struct FrontBottomCandidate {
        let line: GeometryLine
        let geometry: [CardCenteringPoint]
        let normalizedDepth: Double
        let support: Double
        let transitionStrength: Double
    }

    private struct FrontBottomCandidateResult {
        let candidate: FrontBottomCandidate
        let alternatives: [FrontBottomCandidate]
    }

    private struct FrontJointSelectionResult {
        let quad: CardCenteringQuad
        let candidate: FrontBottomCandidate
        let score: Double
    }
#endif

    /// Identifies a supported card-back family from broad colour structure,
    /// then registers the observed printed border against the fitted physical
    /// outer quad. The family priors only bound the search; every returned
    /// edge is fitted from image transitions so a shifted or skewed print is
    /// measured rather than silently treated as centred.
    private static func registeredBackTemplate(
        pixels: [Pixel],
        width: Int,
        height: Int,
        outer: CardCenteringQuad
    ) -> RegisteredBackTemplateResult? {
        guard width > 20, height > 20 else { return nil }

        func bilinearPoint(u: Double, v: Double) -> CardCenteringPoint {
            let top = interpolate(outer.topLeft, outer.topRight, amount: u)
            let bottom = interpolate(outer.bottomLeft, outer.bottomRight, amount: u)
            return interpolate(top, bottom, amount: v)
        }

        func rgb(_ pixel: Pixel) -> (r: Double, g: Double, b: Double) {
            (Double(pixel.l), Double(pixel.a), Double(pixel.b))
        }

        func averageRGB(at locations: [(u: Double, v: Double)]) -> (r: Double, g: Double, b: Double) {
            let values = locations.map { rgb(samplePixel(pixels, width: width, height: height, at: bilinearPoint(u: $0.u, v: $0.v))) }
            let count = Double(max(values.count, 1))
            return (
                values.reduce(0) { $0 + $1.r } / count,
                values.reduce(0) { $0 + $1.g } / count,
                values.reduce(0) { $0 + $1.b } / count
            )
        }

        func luminance(_ value: (r: Double, g: Double, b: Double)) -> Double {
            (value.r + value.g + value.b) / 3
        }

        func unitInterval(_ value: Double, lower: Double, upper: Double) -> Double {
            guard upper > lower else { return 0 }
            return min(1, max(0, (value - lower) / (upper - lower)))
        }

        let edge = averageRGB(at: [
            (0.10, 0.25), (0.10, 0.50), (0.10, 0.75),
            (0.90, 0.25), (0.90, 0.50), (0.90, 0.75)
        ])
        let outerBorder = averageRGB(at: [
            (0.02, 0.25), (0.02, 0.50), (0.02, 0.75),
            (0.98, 0.25), (0.98, 0.50), (0.98, 0.75)
        ])
        let outerBorderBrightness = luminance(outerBorder)
        let top = averageRGB(at: [(0.50, 0.10)])
        let centre = averageRGB(at: [(0.50, 0.50)])
        let lowerCentre = averageRGB(at: [(0.50, 0.90)])
        let centralPatch = averageRGB(at: [
            (0.35, 0.38), (0.50, 0.38), (0.65, 0.38),
            (0.35, 0.50), (0.50, 0.50), (0.65, 0.50),
            (0.35, 0.62), (0.50, 0.62), (0.65, 0.62)
        ])
        // The raw RGB path is normalized to 0...1. Keep chroma features in
        // 8-bit-equivalent units so the registered family gates remain
        // legible and independent of the image decoder's channel scale.
        let edgeBlueDominance = 255 * (edge.b - (edge.r + edge.g) / 2)
        let centreBrightness = luminance(centre)
        let lowerWarmth = 255 * (lowerCentre.r - lowerCentre.g)
        let topBlueDominance = 255 * (top.b - (top.r + top.g) / 2)
        let centralPatchBrightness = luminance(centralPatch)
        let centralPatchWarmth = 255 * (centralPatch.r - centralPatch.b)

        let pokemonScore = 0.55 * unitInterval(edgeBlueDominance, lower: 18, upper: 40)
            + 0.15 * unitInterval(centreBrightness, lower: 0.45, upper: 0.72)
            + 0.10 * unitInterval(topBlueDominance, lower: 12, upper: 45)
            + 0.20 * unitInterval(centralPatchBrightness, lower: 0.42, upper: 0.68)
        let magicScore = 0.36 * unitInterval(-edgeBlueDominance, lower: 8, upper: 25)
            + 0.38 * unitInterval(centralPatchWarmth, lower: 35, upper: 85)
            + 0.26 * unitInterval(lowerWarmth, lower: 20, upper: 60)

        let ranked = [
            (kind: RegisteredBackTemplateKind.pokemonClassic, score: pokemonScore),
            (kind: RegisteredBackTemplateKind.magicClassic, score: magicScore)
        ].sorted { $0.score > $1.score }
        guard let winner = ranked.first else {
            return nil
        }
        let runnerUp = ranked.dropFirst().first?.score ?? 0
        let identityMargin = winner.score - runnerUp
        let scoreGatePassed = winner.score >= 0.72
        let marginGatePassed = identityMargin >= 0.18
        let secondaryGatePassed: Bool
        if winner.kind == .pokemonClassic {
            secondaryGatePassed = centralPatchBrightness >= 0.42
        } else {
            // Classic Magic backs have a dark black outer border and a dark
            // brown Deckmaster interior. Requiring dark border + non-bright
            // interior prevents warm yellow/orange front cards from matching.
            secondaryGatePassed = centralPatchWarmth >= 35
                && edgeBlueDominance <= -8
                && outerBorderBrightness <= 0.35
                && centralPatchBrightness <= 0.62
        }
#if DEBUG
        Self.registeredBackIdentityDiagnosticSink?(CardCenteringBackIdentityDiagnostic(
            winner: winner.kind.identifier,
            pokemonScore: pokemonScore,
            magicScore: magicScore,
            winnerScore: winner.score,
            runnerUpScore: runnerUp,
            identityMargin: identityMargin,
            edgeBlueDominance: edgeBlueDominance,
            centreBrightness: centreBrightness,
            lowerWarmth: lowerWarmth,
            topBlueDominance: topBlueDominance,
            centralPatchBrightness: centralPatchBrightness,
            centralPatchWarmth: centralPatchWarmth,
            scoreGatePassed: scoreGatePassed,
            marginGatePassed: marginGatePassed,
            secondaryGatePassed: secondaryGatePassed,
            fullAcceptanceGatePassed: scoreGatePassed
                && marginGatePassed
                && secondaryGatePassed
        ))
#endif
        guard scoreGatePassed, marginGatePassed, secondaryGatePassed else {
            return nil
        }

        func edgeEndpoints(_ side: ProfileSide) -> (CardCenteringPoint, CardCenteringPoint) {
            switch side {
            case .left: (outer.topLeft, outer.bottomLeft)
            case .top: (outer.topLeft, outer.topRight)
            case .right: (outer.topRight, outer.bottomRight)
            case .bottom: (outer.bottomLeft, outer.bottomRight)
            }
        }

        func edgePoint(_ side: ProfileSide, progress: Double) -> CardCenteringPoint {
            let endpoints = edgeEndpoints(side)
            return interpolate(endpoints.0, endpoints.1, amount: progress)
        }

        func inwardNormal(_ side: ProfileSide) -> (x: Double, y: Double) {
            let endpoints = edgeEndpoints(side)
            let tangentX = endpoints.1.x - endpoints.0.x
            let tangentY = endpoints.1.y - endpoints.0.y
            let length = max(hypot(tangentX, tangentY), .ulpOfOne)
            var normalX = -tangentY / length
            var normalY = tangentX / length
            let centre = outer.points.reduce(into: CardCenteringPoint(x: 0, y: 0)) { result, point in
                result.x += point.x / 4
                result.y += point.y / 4
            }
            let midpoint = edgePoint(side, progress: 0.5)
            if (centre.x - midpoint.x) * normalX + (centre.y - midpoint.y) * normalY < 0 {
                normalX = -normalX
                normalY = -normalY
            }
            return (normalX, normalY)
        }

        let frames = profileFrames(for: outer)

        func point(side: ProfileSide, progress: Double, normalizedDepth: Double) -> CardCenteringPoint {
            if let frames { return frames[side.rawValue].point(progress: progress, depth: normalizedDepth) }
            let origin = edgePoint(side, progress: progress)
            let normal = inwardNormal(side)
            let axisLength = side == .left || side == .right ? outer.rectifiedWidth : outer.rectifiedHeight
            let distance = normalizedDepth * axisLength
            return CardCenteringPoint(
                x: origin.x + normal.x * distance,
                y: origin.y + normal.y * distance
            )
        }

        let transitionRadius = 0.0025
        func transition(side: ProfileSide, progress: Double, depth: Double) -> Double {
            let radius = transitionRadius
            let before = samplePixel(
                pixels,
                width: width,
                height: height,
                at: point(side: side, progress: progress, normalizedDepth: max(0.001, depth - radius))
            )
            let after = samplePixel(
                pixels,
                width: width,
                height: height,
                at: point(side: side, progress: progress, normalizedDepth: depth + radius)
            )
            // The identified classic Pokémon border is darker than the
            // adjacent printed field. Preserve that direction: an unsigned
            // colour distance also rewards artwork returning to dark blue.
            if winner.kind == .pokemonClassic {
                return max(0, 255 * (luminance(rgb(after)) - luminance(rgb(before))))
            }
            // A classic Magic back enters the printed brown field from its
            // dark surround. The white-background-to-black-cut transition has
            // the opposite direction and is not a printed-border candidate.
            return luminance(rgb(after)) > luminance(rgb(before))
                ? 255 * Double(distance(before, after)) : 0
        }

        let progressValues = stride(from: 0.12, through: 0.88, by: 0.04).map { Double($0) }
        let searchHalfWidth = 0.045
        let depthCount = 73
        var lines: [ProfileSide: GeometryLine] = [:]
        var sideSupports: [Double] = []
        var sideCandidates: [ProfileSide: [RegisteredBackSideCandidate]] = [:]
        var selectedDepths: [ProfileSide: Double] = [:]

        for side in ProfileSide.allCases {
            let expectedDepth = winner.kind.expectedDepths[side] ?? 0.05
            let depths = (0..<depthCount).map { index in
                max(0.004, expectedDepth - searchHalfWidth)
                    + (2 * searchHalfWidth) * Double(index) / Double(max(depthCount - 1, 1))
            }

            // These exact transitions are reused by every candidate fit.
            // Reference diagnostics retain the original repeated calculation.
            let transitions = frames == nil ? nil : depths.map { depth in
                progressValues.map { transition(side: side, progress: $0, depth: depth) }
            }

            func evidence(at index: Int) -> (strength: Double, support: Double, coverage: Double) {
                let values = transitions?[index] ?? progressValues.map { transition(side: side, progress: $0, depth: depths[index]) }
                let strength = median(values)
                let supportThreshold = max(8, strength * 0.45)
                let support = Double(values.filter { $0 >= supportThreshold }.count)
                    / Double(max(values.count, 1))
                let occupiedBins = (0..<5).reduce(into: 0) { count, bin in
                    let start = bin * values.count / 5
                    let end = max(start + 1, (bin + 1) * values.count / 5)
                    if values[start..<min(end, values.count)].contains(where: { $0 >= supportThreshold }) {
                        count += 1
                    }
                }
                return (strength, support, Double(occupiedBins) / 5.0)
            }

            let depthEvidence = depths.indices.map { (depth: depths[$0], evidence: evidence(at: $0)) }
            let acceptedIndices = depthEvidence.indices.filter { index in
                let item = depthEvidence[index].evidence
                return item.strength >= 8
                    && item.support >= 0.45
                    && item.coverage >= 0.45
            }
            guard !acceptedIndices.isEmpty else { return nil }

            let localMaxima = acceptedIndices.filter { index in
                let score = depthEvidence[index].evidence.strength
                    * (0.55 + 0.45 * depthEvidence[index].evidence.support)
                let neighbours = [index - 1, index + 1].filter { acceptedIndices.contains($0) }
                return neighbours.allSatisfy { neighbour in
                    let neighbourScore = depthEvidence[neighbour].evidence.strength
                        * (0.55 + 0.45 * depthEvidence[neighbour].evidence.support)
                    return score >= neighbourScore
                }
            }
            let rankedIndices = (localMaxima.isEmpty ? acceptedIndices : localMaxima)
                .sorted {
                    let lhs = depthEvidence[$0].evidence
                    let rhs = depthEvidence[$1].evidence
                    return lhs.strength * (0.55 + 0.45 * lhs.support)
                        > rhs.strength * (0.55 + 0.45 * rhs.support)
                }
            let anchorIndices = Array(rankedIndices.prefix(8))
            let localHalfWidth = max(0.009, searchHalfWidth * 0.22)
            let priorScale = max(searchHalfWidth * 0.75, .ulpOfOne)
            func makeCandidate(
                anchorDepth: Double?,
                localized: Bool
            ) -> RegisteredBackSideCandidate? {
                let referenceDepth = anchorDepth ?? expectedDepth
                let allowedHalfWidth = localized ? localHalfWidth : searchHalfWidth
                var measured: [(point: CardCenteringPoint, gradient: Double)] = []
                measured.reserveCapacity(progressValues.count)
                for progressIndex in progressValues.indices {
                    let progress = progressValues[progressIndex]
                    var bestPoint: CardCenteringPoint?
                    var bestGradient = 0.0
                    var bestScore = -Double.infinity
                    for depthIndex in depths.indices where !localized || abs(depths[depthIndex] - referenceDepth) <= allowedHalfWidth {
                        let depth = depths[depthIndex]
                        let gradient = transitions?[depthIndex][progressIndex] ?? transition(side: side, progress: progress, depth: depth)
                        let prior = exp(-pow((depth - referenceDepth)
                            / max(allowedHalfWidth * 0.75, .ulpOfOne), 2))
                        let score = gradient * (localized ? 0.35 + 0.65 * prior : 0.70 + 0.30 * prior)
                        if score > bestScore {
                            bestScore = score
                            bestGradient = gradient
                            bestPoint = point(side: side, progress: progress, normalizedDepth: depth)
                        }
                    }
                    guard let bestPoint else { return nil }
                    measured.append((bestPoint, bestGradient))
                }
                let strength = median(measured.map(\.gradient))
                let supportThreshold = max(8, strength * 0.45)
                let support = Double(measured.filter { $0.gradient >= supportThreshold }.count)
                    / Double(max(measured.count, 1))
                guard strength >= 8, support >= 0.45 else { return nil }
                let fitted = fitGeometryLine(measured.map(\.point))
                let lineNorm = max(fitted.a * fitted.a + fitted.b * fitted.b, .ulpOfOne)
                let residualRMS = sqrt(measured.reduce(0) { sum, item in
                    let residual = fitted.a * item.point.x + fitted.b * item.point.y - fitted.c
                    return sum + residual * residual / lineNorm
                } / Double(measured.count))
                let projected = measured.map { measurement in
                    let residual = fitted.a * measurement.point.x
                        + fitted.b * measurement.point.y
                        - fitted.c
                    return CardCenteringPoint(
                        x: measurement.point.x - fitted.a * residual / lineNorm,
                        y: measurement.point.y - fitted.b * residual / lineNorm
                    )
                }
                let tangentX = -fitted.b
                let tangentY = fitted.a
                let ordered = projected.sorted {
                    $0.x * tangentX + $0.y * tangentY
                        < $1.x * tangentX + $1.y * tangentY
                }
                let geometry = [
                    ordered.first ?? measured[0].point,
                    ordered.last ?? measured[measured.count - 1].point
                ]
                let candidateDepth = anchorDepth ?? expectedDepth
                let expectedPrior = exp(-pow((candidateDepth - expectedDepth) / priorScale, 2))
                let score = strength
                    * (0.55 + 0.45 * support)
                    * (localized ? 0.70 + 0.30 * expectedPrior : 0.85 + 0.15 * expectedPrior)
                    / (winner.kind == .pokemonClassic ? 1 + pow(residualRMS / 1.5, 2) : 1)
                return RegisteredBackSideCandidate(
                    line: fitted,
                    geometry: geometry,
                    normalizedDepth: candidateDepth,
                    support: support,
                    transitionStrength: strength,
                    score: score
                )
            }
            var candidates = anchorIndices.compactMap { makeCandidate(
                anchorDepth: depths[$0],
                localized: true
            ) }
            if winner.kind == .pokemonClassic,
               let freeCandidate = makeCandidate(anchorDepth: nil, localized: false) {
                candidates.append(freeCandidate)
            }
            // The first supported entrance into the registered Magic field is
            // its reference. A stronger decorative rule farther inside the
            // artwork must not replace it, nor may a free fit mix both rules.
            let selected: RegisteredBackSideCandidate?
            if winner.kind == .magicClassic {
                // Nearby peaks can describe the same blurred entrance. Compare
                // their fitted positions within the transition's sampling width,
                // then retain the strongest observation of that first boundary.
                // Do not merge successive decorative rules farther into the art.
                let origin = point(side: side, progress: 0.5, normalizedDepth: 0)
                let unit = point(side: side, progress: 0.5, normalizedDepth: 1)
                let axisX = unit.x - origin.x
                let axisY = unit.y - origin.y
                let axisSquared = max(axisX * axisX + axisY * axisY, .ulpOfOne)
                func fittedDepth(_ candidate: RegisteredBackSideCandidate) -> Double {
                    let midpoint = interpolate(candidate.geometry[0], candidate.geometry[1], amount: 0.5)
                    return ((midpoint.x - origin.x) * axisX
                        + (midpoint.y - origin.y) * axisY) / axisSquared
                }
                let firstDepth = candidates.map(fittedDepth).min() ?? 0
                selected = candidates.filter {
                    fittedDepth($0) <= firstDepth + 2 * transitionRadius
                }.max(by: { $0.score < $1.score })
            } else {
                selected = candidates.max(by: { $0.score < $1.score })
            }
            guard let selected else { return nil }
            sideCandidates[side] = candidates
            selectedDepths[side] = selected.normalizedDepth
            lines[side] = selected.line
            sideSupports.append(selected.support)
        }

        guard let top = lines[.top], let left = lines[.left],
              let right = lines[.right], let bottom = lines[.bottom],
              let topLeft = intersection(top, left),
              let topRight = intersection(top, right),
              let bottomRight = intersection(bottom, right),
              let bottomLeft = intersection(bottom, left) else {
            return nil
        }
        let inner = CardCenteringQuad(
            topLeft: topLeft,
            topRight: topRight,
            bottomRight: bottomRight,
            bottomLeft: bottomLeft
        )
        let border = outer.borderDistances(to: inner)
        let aspect = inner.rectifiedAspectRatio
        let aspectIsCardReference = (0.55...0.85).contains(aspect)
            || (1.00...1.55).contains(aspect)
        guard contains(outer, inner.points),
              [border.left, border.top, border.right, border.bottom].allSatisfy({ $0 > 0 }),
              aspectIsCardReference,
              sideSupports.min() ?? 0 >= 0.45 else {
            return nil
        }

        if let candidateLedger = Self.activeCandidateLedger {
            for side in ProfileSide.allCases {
                guard let candidates = sideCandidates[side] else { continue }
                let selectedDepth = selectedDepths[side]
                for candidate in candidates {
                    candidateLedger.append(
                        family: "inner",
                        side: String(describing: side),
                        source: "registered_back_template.\(winner.kind.identifier)",
                        workingGeometry: candidate.geometry,
                        support: candidate.support,
                        transitionStrength: candidate.transitionStrength,
                        proposedSemanticRole: "printed_border",
                        selected: abs(candidate.normalizedDepth - (selectedDepth ?? 0)) < 0.000_001,
                        rejectionReason: abs(candidate.normalizedDepth - (selectedDepth ?? 0)) < 0.000_001
                            ? nil
                            : "registration_alternative"
                    )
                }
            }
        }

        return RegisteredBackTemplateResult(
            quad: inner,
            support: sideSupports.reduce(0, +) / Double(max(sideSupports.count, 1)),
            identifier: winner.kind.identifier,
            identityScore: winner.score,
            identityMargin: identityMargin
        )
    }

#if DEBUG
    /// Finds coherent horizontal inner transitions over the full front-card
    /// depth range. It deliberately emits a ledger of alternatives and leaves
    /// joint semantic selection to the later REQ-044 phase; generating the
    /// art-window candidate must not silently become a new confidence rule.
    private static func frontBottomCandidateGenerator(
        pixels: [Pixel],
        width: Int,
        height: Int,
        outer: CardCenteringQuad
    ) -> FrontBottomCandidateResult? {
        guard width > 20, height > 20 else { return nil }

        let bottomStart = outer.bottomLeft
        let bottomEnd = outer.bottomRight
        let tangentX = bottomEnd.x - bottomStart.x
        let tangentY = bottomEnd.y - bottomStart.y
        let tangentLength = max(hypot(tangentX, tangentY), .ulpOfOne)
        var normalX = -tangentY / tangentLength
        var normalY = tangentX / tangentLength
        let centre = outer.points.reduce(into: CardCenteringPoint(x: 0, y: 0)) { result, point in
            result.x += point.x / 4
            result.y += point.y / 4
        }
        let midpoint = interpolate(bottomStart, bottomEnd, amount: 0.5)
        if (centre.x - midpoint.x) * normalX + (centre.y - midpoint.y) * normalY < 0 {
            normalX = -normalX
            normalY = -normalY
        }
        let cardHeight = max(outer.rectifiedHeight, 20)

        func point(progress: Double, depth: Double) -> CardCenteringPoint {
            let edgePoint = interpolate(bottomStart, bottomEnd, amount: progress)
            let distance = depth * cardHeight
            return CardCenteringPoint(
                x: edgePoint.x + normalX * distance,
                y: edgePoint.y + normalY * distance
            )
        }

        let progressValues = stride(from: 0.10, through: 0.90, by: 0.025).map { Double($0) }
        let depthStart = 0.025
        let depthEnd = 0.55
        let depthStep = 0.0015
        let depthCount = Int(((depthEnd - depthStart) / depthStep).rounded()) + 1
        let radius = 0.0025
        func transition(progress: Double, depth: Double) -> Double {
            let before = samplePixel(
                pixels,
                width: width,
                height: height,
                at: point(progress: progress, depth: max(depthStart, depth - radius))
            )
            let after = samplePixel(
                pixels,
                width: width,
                height: height,
                at: point(progress: progress, depth: min(depthEnd, depth + radius))
            )
            return 255 * Double(distance(before, after))
        }
        var strengths: [Double] = []
        var supports: [Double] = []
        var coherences: [Double] = []

        for index in 0..<depthCount {
            let depth = depthStart + Double(index) * depthStep
            let values = progressValues.map { transition(progress: $0, depth: depth) }
            let strength = median(values)
            let threshold = max(8, strength * 0.60)
            let support = Double(values.filter { $0 >= threshold }.count)
                / Double(max(values.count, 1))
            let occupiedBins = (0..<5).reduce(into: 0) { count, bin in
                let start = bin * values.count / 5
                let end = max(start + 1, (bin + 1) * values.count / 5)
                if values[start..<min(end, values.count)].contains(where: { $0 >= threshold }) {
                    count += 1
                }
            }
            strengths.append(strength)
            supports.append(support)
            // Foil and text can interrupt a valid border transition at
            // individual samples. Require evidence in separate along-edge
            // bins instead of treating one contiguous run as the definition
            // of a coherent two-dimensional border.
            coherences.append(Double(occupiedBins) / 5.0)
        }

        func candidate(at index: Int) -> FrontBottomCandidate {
            let depth = depthStart + Double(index) * depthStep
            let localHalfWidth = max(0.006, depthStep * 4)
            var measuredPoints: [CardCenteringPoint] = []
            var measuredStrengths: [Double] = []
            for progress in progressValues {
                var best: (score: Double, point: CardCenteringPoint, strength: Double)?
                for localIndex in strengths.indices {
                    let localDepth = depthStart + Double(localIndex) * depthStep
                    guard abs(localDepth - depth) <= localHalfWidth else { continue }
                    let strength = transition(progress: progress, depth: localDepth)
                    let prior = exp(-pow((localDepth - depth) / max(localHalfWidth * 0.75, .ulpOfOne), 2))
                    let score = strength * (0.35 + 0.65 * prior)
                    if best == nil || score > best!.score {
                        best = (score, point(progress: progress, depth: localDepth), strength)
                    }
                }
                if let best {
                    measuredPoints.append(best.point)
                    measuredStrengths.append(best.strength)
                }
            }
            let fitted = fitGeometryLine(measuredPoints)
            let lineNorm = max(fitted.a * fitted.a + fitted.b * fitted.b, .ulpOfOne)
            let projected = measuredPoints.map { measuredPoint in
                let residual = (fitted.a * measuredPoint.x)
                    + (fitted.b * measuredPoint.y)
                    - fitted.c
                return CardCenteringPoint(
                    x: measuredPoint.x - fitted.a * residual / lineNorm,
                    y: measuredPoint.y - fitted.b * residual / lineNorm
                )
            }
            let tangentX = -fitted.b
            let tangentY = fitted.a
            let ordered = projected.sorted {
                $0.x * tangentX + $0.y * tangentY
                    < $1.x * tangentX + $1.y * tangentY
            }
            let geometry = [
                ordered.first ?? point(progress: 0.12, depth: depth),
                ordered.last ?? point(progress: 0.88, depth: depth)
            ]
            let measuredStrength = median(measuredStrengths)
            let measuredThreshold = max(8, measuredStrength * 0.60)
            let measuredSupport = Double(measuredStrengths.filter { $0 >= measuredThreshold }.count)
                / Double(max(measuredStrengths.count, 1))
            return FrontBottomCandidate(
                line: fitted,
                geometry: geometry,
                normalizedDepth: depth,
                support: measuredSupport,
                transitionStrength: measuredStrength
            )
        }

        let indices = strengths.indices.filter {
            strengths[$0] >= 8
                && supports[$0] >= 0.45
                && coherences[$0] >= 0.35
        }
        guard !indices.isEmpty else { return nil }
        let alternatives = indices.map(candidate)
        guard let selected = alternatives.max(by: { lhs, rhs in
            let lhsScore = lhs.transitionStrength
                * (0.55 + 0.45 * lhs.support)
            let rhsScore = rhs.transitionStrength
                * (0.55 + 0.45 * rhs.support)
            return lhsScore < rhsScore
        }) else { return nil }

        if let candidateLedger = Self.activeCandidateLedger {
            for alternative in alternatives {
                candidateLedger.append(
                    family: "inner",
                    side: "bottom",
                    source: "front.art_window.bottom_generator",
                    workingGeometry: alternative.geometry,
                    support: alternative.support,
                    transitionStrength: alternative.transitionStrength,
                    proposedSemanticRole: "art_window",
                    selected: false,
                    rejectionReason: alternative.normalizedDepth == selected.normalizedDepth
                        ? "awaiting_joint_selection"
                        : "alternative_generated_candidate"
                )
            }
        }

        return FrontBottomCandidateResult(candidate: selected, alternatives: alternatives)
    }

    /// One bounded REQ-044 experiment: retain the independently selected
    /// profile/semantic edges, replace only the front-bottom edge with each
    /// generated art-window candidate, and rank the resulting quads with the
    /// existing art-window shape guards. This deliberately stays DEBUG-only;
    /// it is evidence for the ranking hypothesis, not automatic-release logic.
    private static func jointSelectFrontBottomCandidate(
        baseline: CardCenteringQuad,
        outer: CardCenteringQuad,
        candidates: [FrontBottomCandidate]
    ) -> FrontJointSelectionResult? {
        func edgeLine(_ first: CardCenteringPoint, _ second: CardCenteringPoint) -> GeometryLine {
            fitGeometryLine([first, second])
        }

        func replacingBottom(
            of quad: CardCenteringQuad,
            with bottomLine: GeometryLine
        ) -> CardCenteringQuad? {
            let topLine = edgeLine(quad.topLeft, quad.topRight)
            let leftLine = edgeLine(quad.topLeft, quad.bottomLeft)
            let rightLine = edgeLine(quad.topRight, quad.bottomRight)
            guard let topLeft = intersection(topLine, leftLine),
                  let topRight = intersection(topLine, rightLine),
                  let bottomRight = intersection(bottomLine, rightLine),
                  let bottomLeft = intersection(bottomLine, leftLine) else {
                return nil
            }
            return CardCenteringQuad(
                topLeft: topLeft,
                topRight: topRight,
                bottomRight: bottomRight,
                bottomLeft: bottomLeft
            )
        }

        func shapeScore(_ quad: CardCenteringQuad) -> Double? {
            guard contains(outer, quad.points) else { return nil }
            let border = outer.borderDistances(to: quad)
            guard [border.left, border.top, border.right, border.bottom]
                .allSatisfy({ $0 > 0 }) else { return nil }

            let aspect = quad.rectifiedAspectRatio
            let aspectRange: ClosedRange<Double>
            if (0.58...0.85).contains(aspect) {
                aspectRange = 0.58...0.85
            } else if (0.90...1.30).contains(aspect) {
                aspectRange = 0.90...1.30
            } else {
                return nil
            }

            let outerWidth = max(outer.rectifiedWidth, .ulpOfOne)
            let outerHeight = max(outer.rectifiedHeight, .ulpOfOne)
            guard quad.rectifiedWidth >= outerWidth * 0.55,
                  quad.rectifiedHeight >= outerHeight * 0.25 else {
                return nil
            }

            let horizontalBalance = min(quad.topLength, quad.bottomLength)
                / max(quad.topLength, quad.bottomLength, .ulpOfOne)
            let verticalBalance = min(quad.leftLength, quad.rightLength)
                / max(quad.leftLength, quad.rightLength, .ulpOfOne)
            guard horizontalBalance >= 0.80, verticalBalance >= 0.80 else { return nil }

            let parallelism = parallelismResidual(for: quad)
            guard parallelism <= 2.5 else { return nil }

            let rangeMidpoint = (aspectRange.lowerBound + aspectRange.upperBound) / 2
            let rangeHalfWidth = (aspectRange.upperBound - aspectRange.lowerBound) / 2
            let aspectScore = max(
                0,
                1 - abs(aspect - rangeMidpoint) / max(rangeHalfWidth, .ulpOfOne)
            )
            let balanceScore = (horizontalBalance + verticalBalance) / 2
            let parallelismScore = max(0, 1 - parallelism / 2.5)
            return 0.50 * aspectScore
                + 0.30 * balanceScore
                + 0.20 * parallelismScore
        }

        let baselineAspect = baseline.rectifiedAspectRatio
        let baselineScore = shapeScore(baseline) ?? 0
        var best: (quad: CardCenteringQuad, candidate: FrontBottomCandidate, score: Double)?
        let maximumStrength = max(candidates.map(\.transitionStrength).max() ?? 0, .ulpOfOne)
        for candidate in candidates {
            guard let quad = replacingBottom(of: baseline, with: candidate.line),
                  let shape = shapeScore(quad) else { continue }
            let evidenceScore = 0.5 * min(1, max(0, candidate.support))
                + 0.5 * min(1, max(0, candidate.transitionStrength / maximumStrength))
            let score = 0.90 * shape + 0.10 * evidenceScore
            if best == nil || score > best!.score {
                best = (quad, candidate, score)
            }
        }

        let accepted = best.map { $0.score > baselineScore } ?? false
        Self.jointSelectionDiagnosticSink?(CardCenteringJointSelectionDiagnostic(
            baselineAspect: baselineAspect,
            selectedAspect: accepted ? best?.quad.rectifiedAspectRatio : nil,
            baselineScore: baselineScore,
            selectedScore: best?.score,
            selectedDepth: accepted ? best?.candidate.normalizedDepth : nil,
            candidateCount: candidates.count,
            accepted: accepted,
            rejectionReason: accepted ? nil : (best == nil ? "no_shape_valid_candidate" : "baseline_shape_score_wins")
        ))
        guard accepted, let best else { return nil }
        return FrontJointSelectionResult(
            quad: best.quad,
            candidate: best.candidate,
            score: best.score
        )
    }
#endif

    /// Finds a printed reference by following a coherent transition inward
    /// from each already-fitted card edge. The long-edge median rejects foil
    /// highlights and text, while the quad interpolation keeps a perspective
    /// edge aligned during sampling.
    private static func innerQuadFromProfiles(
        pixels: [Pixel],
        width: Int,
        height: Int,
        outer: CardCenteringQuad,
        distanceScale: Double,
        minimumPortraitWidthCoverage: Double = 0.85,
        minimumPortraitHeightCoverage: Double = 0.88,
        numericalParameters: NumericalParameters = .productionDefaults,
        ledgerScaleX: Double = 1,
        ledgerScaleY: Double = 1
    ) -> InnerProfileResult? {
        let cardWidth = max(outer.topLength + outer.bottomLength, 2) / 2
        let cardHeight = max(outer.leftLength + outer.rightLength, 2) / 2
        func recordFailure(
            _ side: ProfileSide?,
            _ reason: String,
            innerWidthWorkingPx: Double? = nil,
            innerHeightWorkingPx: Double? = nil,
            innerAspect: Double? = nil,
            profileSupport: Double? = nil
        ) {
#if DEBUG
            profileFailureDiagnosticSink?(CardCenteringProfileFailureDiagnostic(
                side: side.map { String(describing: $0) },
                reason: reason,
                workingWidth: width,
                workingHeight: height,
                cardWidthWorkingPx: cardWidth,
                cardHeightWorkingPx: cardHeight,
                innerWidthWorkingPx: innerWidthWorkingPx,
                innerHeightWorkingPx: innerHeightWorkingPx,
                innerAspect: innerAspect,
                profileSupport: profileSupport
            ))
#endif
        }
        guard cardWidth > 20, cardHeight > 20 else {
            recordFailure(nil, "card_geometry_too_small")
            return nil
        }

        // All four sides use the same card-normalized grid. This removes the
        // width-vs-height sampling pitch change that a quarter-turn used to
        // introduce, while keeping the original image pixels untouched.
        let radiusNormalized = numericalParameters.profileRadiusNormalized

        func edgeEndpoints(_ side: ProfileSide) -> (CardCenteringPoint, CardCenteringPoint) {
            switch side {
            case .left: (outer.topLeft, outer.bottomLeft)
            case .top: (outer.topLeft, outer.topRight)
            case .right: (outer.topRight, outer.bottomRight)
            case .bottom: (outer.bottomLeft, outer.bottomRight)
            }
        }

        func edgePoint(_ side: ProfileSide, progress: Double) -> CardCenteringPoint {
            let endpoints = edgeEndpoints(side)
            return interpolate(endpoints.0, endpoints.1, amount: progress)
        }

        func inwardNormal(_ side: ProfileSide) -> (x: Double, y: Double) {
            let endpoints = edgeEndpoints(side)
            let tangentX = endpoints.1.x - endpoints.0.x
            let tangentY = endpoints.1.y - endpoints.0.y
            let length = max(hypot(tangentX, tangentY), .ulpOfOne)
            var normalX = -tangentY / length
            var normalY = tangentX / length
            let centre = outer.points.reduce(into: CardCenteringPoint(x: 0, y: 0)) { result, point in
                result.x += point.x / 4
                result.y += point.y / 4
            }
            let midpoint = edgePoint(side, progress: 0.5)
            if (centre.x - midpoint.x) * normalX + (centre.y - midpoint.y) * normalY < 0 {
                normalX = -normalX
                normalY = -normalY
            }
            return (normalX, normalY)
        }

        let frames = profileFrames(for: outer)

        func point(side: ProfileSide, progress: Double, normalizedDepth: Double) -> CardCenteringPoint {
            if let frames { return frames[side.rawValue].point(progress: progress, depth: normalizedDepth) }
            let origin = edgePoint(side, progress: progress)
            let normal = inwardNormal(side)
            let axisLength = side == .left || side == .right ? cardWidth : cardHeight
            let distance = normalizedDepth * axisLength
            return CardCenteringPoint(
                x: origin.x + normal.x * distance,
                y: origin.y + normal.y * distance
            )
        }

        func profile(for side: ProfileSide) -> (depth: Double, score: Double, support: Double, line: GeometryLine?, isCurved: Bool)? {
            let requestedBand: ClosedRange<Double>?
            let requestedAlongBand: ClosedRange<Double>?
#if DEBUG
            requestedBand = activeDiagnostics?.options.referenceWindowPlan?.bands[side.rawValue]
            requestedAlongBand = activeDiagnostics?.options.referenceWindowPlan?.alongEdgeBand(side: side.rawValue)
#else
            requestedBand = nil
            requestedAlongBand = nil
#endif
            // Default arithmetic and grid are unchanged. A supplied layout
            // widens/moves only this side's search, retaining the sampling pitch
            // and room for the existing local fit around each admitted peak.
            let normalizedDepthStart = requestedBand.map { max(0.004, $0.lowerBound - 4 * radiusNormalized) } ?? 0.004
            let normalizedDepthEnd = requestedBand.map { $0.upperBound + 4 * radiusNormalized } ?? 0.20
            let depthSampleCount = requestedBand == nil ? 320
                : Int(ceil((normalizedDepthEnd - normalizedDepthStart) / ((0.20 - 0.004) / 319))) + 1
            let normalizedDepths = (0..<depthSampleCount).map { index in
                normalizedDepthStart + (normalizedDepthEnd - normalizedDepthStart)
                    * Double(index) / Double(max(depthSampleCount - 1, 1))
            }
            let samples = 240
            let maxIndex = depthSampleCount - 1
            let progressStart = requestedAlongBand?.lowerBound ?? 0.12
            let progressSpan = requestedAlongBand.map { $0.upperBound - $0.lowerBound } ?? 0.76
            let progressValues = (0..<samples).map {
                progressStart + progressSpan * Double($0) / Double(max(samples - 1, 1))
            }

            // The derivative width is expressed in card-normalized units, so
            // there is no absolute-pixel radius switch at a scale boundary.
            let radiusPixels = radiusNormalized
                * (side == .left || side == .right ? cardWidth : cardHeight)
            let frame = frames?[side.rawValue]
            let origins = frame.map { frame in
                progressValues.map { frame.point(progress: $0, depth: 0) }
            }
            let previousDistances = frame.map { frame in
                normalizedDepths.map { max(normalizedDepthStart, $0 - radiusNormalized) * frame.axisLength }
            }
            let currentDistances = frame.map { frame in
                normalizedDepths.map { min(normalizedDepthEnd, $0 + radiusNormalized) * frame.axisLength }
            }
            var scores = [Double](repeating: 0, count: depthSampleCount)
            var supports = [Double](repeating: 0, count: depthSampleCount)
            if let frame, let origins, let previousDistances, let currentDistances {
                let originX = origins.map(\.x)
                let originY = origins.map(\.y)
                var scratchValues = [Double](repeating: 0, count: samples)
                pixels.withUnsafeBufferPointer { pixelBuffer in
                    originX.withUnsafeBufferPointer { oxBuffer in
                        originY.withUnsafeBufferPointer { oyBuffer in
                            previousDistances.withUnsafeBufferPointer { prevBuffer in
                                currentDistances.withUnsafeBufferPointer { currBuffer in
                                    scores.withUnsafeMutableBufferPointer { scoreBuffer in
                                        supports.withUnsafeMutableBufferPointer { supportBuffer in
                                            scratchValues.withUnsafeMutableBufferPointer { scratchBuffer in
                                                TCSCenteringProfileScores(
                                                    pixelBuffer.baseAddress,
                                                    Int32(width),
                                                    Int32(height),
                                                    oxBuffer.baseAddress,
                                                    oyBuffer.baseAddress,
                                                    samples,
                                                    frame.normalX,
                                                    frame.normalY,
                                                    prevBuffer.baseAddress,
                                                    currBuffer.baseAddress,
                                                    depthSampleCount,
                                                    distanceScale,
                                                    numericalParameters.profileSupportThresholdFraction,
                                                    scoreBuffer.baseAddress,
                                                    supportBuffer.baseAddress,
                                                    scratchBuffer.baseAddress
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                for index in normalizedDepths.indices {
                    let depth = normalizedDepths[index]
                    let previousDepth = max(normalizedDepthStart, depth - radiusNormalized)
                    let currentDepth = min(normalizedDepthEnd, depth + radiusNormalized)
                    var values: [Double] = []
                    values.reserveCapacity(samples)
                    for sampleIndex in 0..<samples {
                        let progress = progressValues[sampleIndex]
                        let previous = samplePixel(
                            pixels,
                            width: width,
                            height: height,
                            at: point(side: side, progress: progress, normalizedDepth: previousDepth)
                        )
                        let current = samplePixel(
                            pixels,
                            width: width,
                            height: height,
                            at: point(side: side, progress: progress, normalizedDepth: currentDepth)
                        )
                        values.append(Double(distance(previous, current)) * distanceScale)
                    }
                    let score = values.isEmpty ? 0 : median(values)
                    scores[index] = score
                    let supportThreshold = max(1.5, score * numericalParameters.profileSupportThresholdFraction)
                    supports[index] = Double(values.filter { $0 >= supportThreshold }.count) / Double(samples)
                }
            }

            let valid = scores.indices.filter {
                requestedBand?.contains(normalizedDepths[$0]) ?? (normalizedDepths[$0] >= 0.02)
            }
            guard !valid.isEmpty else {
                recordFailure(side, "no_valid_depths")
                return nil
            }
            let baseline = median(valid.map { scores[$0] })
            let mad = median(valid.map { abs(scores[$0] - baseline) })
            // The loudest transition is often a banner or a text row deeper
            // inside the card. Keep a permissive set of local maxima, then
            // prefer the earliest member of the strongest shallow cluster.
            let threshold = max(
                baseline + max(numericalParameters.profileBaselineMADFloor, mad),
                numericalParameters.profileThresholdFloor
            )
            let candidates = valid.filter { index in
                scores[index] >= threshold
                    && scores[index] >= scores[max(0, index - 1)]
                    && scores[index] >= scores[min(scores.count - 1, index + 1)]
                    && supports[index] >= 0.24
            }
            let shallow = candidates.filter {
                requestedBand?.contains(normalizedDepths[$0])
                    ?? (normalizedDepths[$0] >= 0.02 && normalizedDepths[$0] <= 0.12)
            }
            guard let maximumScore = shallow.map({ scores[$0] }).max(), maximumScore > 0 else {
                recordFailure(side, "no_shallow_candidate")
                return nil
            }
            let strongEnough = shallow.filter {
                scores[$0] >= maximumScore * numericalParameters.profileStrongCandidateFraction
            }
            guard let amplitudeSelected = strongEnough.min() else {
                recordFailure(side, "no_strong_candidate")
                return nil
            }

            // A printed border can be weaker than a name banner. Before using
            // amplitude to rank distinct features, look for an extended straight
            // transition at the earlier peaks. Fit observed positions so print
            // rotation is retained instead of inheriting the physical edge angle.
            func coherentFit(at index: Int) -> ProfileEdgeFit? {
                let anchor = normalizedDepths[index]
                let localRadius = 4 * radiusNormalized
                let minimumSearchDepth = requestedBand?.lowerBound ?? 0.02
                let maximumSearchDepth = requestedBand?.upperBound ?? 0.12
                let minimumBeforeDepth = requestedBand == nil ? 0.015 : normalizedDepthStart
                let progress = (0..<31).map { progressStart + progressSpan * Double($0) / 30 }
                typealias Observation = (point: CardCenteringPoint, strength: Double, bin: Int, progress: Double, depth: Double)
                var observations: [Observation] = []
                for (sampleIndex, along) in progress.enumerated() {
                    var best: (point: CardCenteringPoint, strength: Double, score: Double, depth: Double)?
                    for step in -12...12 {
                        let depth = anchor + localRadius * Double(step) / 12
                        guard depth >= max(normalizedDepthStart, minimumSearchDepth),
                              depth <= min(normalizedDepthEnd, maximumSearchDepth),
                              depth - radiusNormalized >= minimumBeforeDepth else { continue }
                        let before = samplePixel(pixels, width: width, height: height,
                            at: point(side: side, progress: along, normalizedDepth: depth - radiusNormalized))
                        let after = samplePixel(pixels, width: width, height: height,
                            at: point(side: side, progress: along, normalizedDepth: depth + radiusNormalized))
                        let strength = Double(distance(before, after)) * distanceScale
                        let proximity = exp(-pow((depth - anchor) / localRadius, 2))
                        let score = strength * (0.5 + 0.5 * proximity)
                        if best == nil || score > best!.score {
                            best = (point(side: side, progress: along, normalizedDepth: depth), strength, score, depth)
                        }
                    }
                    if let best, best.strength >= max(threshold, scores[index] * 0.45) {
                        observations.append((best.point, best.strength, min(4, sampleIndex * 5 / progress.count), along, best.depth))
                    }
                }
                guard observations.count >= 21 else { return nil }
                // Rejection is tied to the derivative's spatial support, not
                // to a desired ratio or to an annotated location.
                let residualLimit = max(radiusPixels, 0.5)
                // A least-squares seed can be pulled between separate texture
                // edges. Start from the largest consensus of widely separated
                // observations, then refine that supported line below.
                func straightFit() -> ProfileEdgeFit? {
                    var retained: [Observation] = []
                    var bestResidual = Double.infinity
                    for first in observations.indices {
                        for second in observations.indices where second > first
                            && abs(observations[first].bin - observations[second].bin) >= 2 {
                            let a = observations[first].point, b = observations[second].point
                            let length = hypot(b.x - a.x, b.y - a.y)
                            guard length > 0 else { continue }
                            let normalX = (b.y - a.y) / length
                            let normalY = (a.x - b.x) / length
                            let constant = normalX * a.x + normalY * a.y
                            let consensus = observations.filter {
                                abs(normalX * $0.point.x + normalY * $0.point.y - constant) <= residualLimit
                            }
                            let residual = consensus.reduce(0.0) {
                                $0 + pow(normalX * $1.point.x + normalY * $1.point.y - constant, 2)
                            }
                            if consensus.count > retained.count
                                || (consensus.count == retained.count && residual < bestResidual) {
                                retained = consensus
                                bestResidual = residual
                            }
                        }
                    }
                    guard retained.count >= 21 else { return nil }
                    for _ in 0..<2 {
                        let fitted = fitGeometryLine(retained.map(\.point))
                        let norm = max(hypot(fitted.a, fitted.b), .ulpOfOne)
                        retained = retained.filter {
                            abs(fitted.a * $0.point.x + fitted.b * $0.point.y - fitted.c) / norm <= residualLimit
                        }
                        guard retained.count >= 21 else { return nil }
                    }
                    guard Set(retained.map(\.bin)).count >= 4 else { return nil }
                    return ProfileEdgeFit(line: fitGeometryLine(retained.map(\.point)), points: retained.map(\.point),
                                          support: Double(retained.count) / Double(progress.count))
                }
                if let straight = straightFit() { return straight }

                // A gently bowed printed edge can be coherent even when no
                // straight line explains it. Require stronger, full-span support
                // for the extra degree of freedom, and keep the original points
                // (including their deviation from the approximate straight guide).
                let requiredCount = Int(ceil(0.8 * Double(progress.count)))
                guard observations.count >= requiredCount else { return nil }
                var curved: [Observation] = []
                var bestCurveResidual = Double.infinity
                for first in observations where first.bin == 0 {
                    for middle in observations where middle.bin == 2 {
                        for last in observations where last.bin == 4 {
                            let x1 = first.progress, x2 = middle.progress, x3 = last.progress
                            let a1 = first.depth / ((x1 - x2) * (x1 - x3))
                            let a2 = middle.depth / ((x2 - x1) * (x2 - x3))
                            let a3 = last.depth / ((x3 - x1) * (x3 - x2))
                            let a = a1 + a2 + a3
                            let b = -a1 * (x2 + x3) - a2 * (x1 + x3) - a3 * (x1 + x2)
                            let c = a1 * x2 * x3 + a2 * x1 * x3 + a3 * x1 * x2
                            guard abs(a) * progressSpan * progressSpan / 4 <= localRadius else { continue }
                            func predicted(_ x: Double) -> Double { (a * x + b) * x + c }
                            guard progress.allSatisfy({ abs(predicted($0) - anchor) <= localRadius }) else { continue }
                            let consensus = observations.filter { abs(predicted($0.progress) - $0.depth) <= radiusNormalized }
                            guard consensus.count >= requiredCount,
                                  Set(consensus.map(\.bin)).count == 5 else { continue }
                            let residual = consensus.reduce(0.0) { $0 + pow(predicted($1.progress) - $1.depth, 2) }
                            if consensus.count > curved.count
                                || (consensus.count == curved.count && residual < bestCurveResidual) {
                                curved = consensus
                                bestCurveResidual = residual
                            }
                        }
                    }
                }
                guard curved.count >= requiredCount else { return nil }
                let line = fitGeometryLine(curved.map(\.point))
                let norm = max(line.a * line.a + line.b * line.b, .ulpOfOne)
                let lineResidual = curved.reduce(0.0) { $0 + pow(line.a * $1.point.x + line.b * $1.point.y - line.c, 2) / norm }
                let axisLength = side == .left || side == .right ? cardWidth : cardHeight
                guard bestCurveResidual * axisLength * axisLength < lineResidual / 4 else { return nil }
                return ProfileEdgeFit(line: line, points: curved.map(\.point),
                                      support: Double(curved.count) / Double(progress.count), isCurved: true)
            }
            var observedFit: ProfileEdgeFit?
            var selected = amplitudeSelected
            for index in shallow where index <= amplitudeSelected {
                if let fit = coherentFit(at: index) {
                    selected = index
                    observedFit = fit
                    break
                }
            }

            // A local quadratic fit gives a small sub-sample correction without
            // changing which evidence peak won. Convert its bounded index offset
            // back through the fixed normalized grid.
            let refinedIndex: Double
            if selected > valid.first!, selected < valid.last! {
                let previousScore = scores[selected - 1]
                let currentScore = scores[selected]
                let nextScore = scores[selected + 1]
                let curvature = previousScore - 2 * currentScore + nextScore
                if abs(curvature) > 1e-9 {
                    let rawOffset = 0.5 * (previousScore - nextScore) / curvature
                    refinedIndex = Double(selected)
                        + Swift.min(0.5, Swift.max(-0.5, rawOffset))
                } else {
                    refinedIndex = Double(selected)
                }
            } else {
                refinedIndex = Double(selected)
            }
            let gridStep = (normalizedDepthEnd - normalizedDepthStart)
                / Double(max(depthSampleCount - 1, 1))
            let refinedDepth = normalizedDepthStart + refinedIndex * gridStep
#if DEBUG
            func diagnosticCandidate(_ index: Int) -> CardCenteringProfileCandidateDiagnostic {
                CardCenteringProfileCandidateDiagnostic(
                    normalizedDepth: normalizedDepths[index],
                    score: scores[index],
                    support: supports[index]
                )
            }
            let diagnostic = CardCenteringProfileDiagnostic(
                side: String(describing: side),
                workingWidth: width,
                workingHeight: height,
                cardWidthWorkingPx: cardWidth,
                cardHeightWorkingPx: cardHeight,
                sampleRadiusPixels: radiusPixels,
                sampleRadiusNormalized: radiusNormalized,
                normalizedDepthStart: normalizedDepthStart,
                normalizedDepthEnd: normalizedDepthEnd,
                samplesAlongEdge: samples,
                maxIndex: maxIndex,
                normalizedDepths: normalizedDepths,
                scores: scores,
                supports: supports,
                baseline: baseline,
                mad: mad,
                threshold: threshold,
                thresholdCandidates: candidates.map(diagnosticCandidate),
                shallowCandidates: shallow.map(diagnosticCandidate),
                selectedIndex: selected,
                selectedNormalizedDepthBeforeRefinement: normalizedDepths[selected],
                selectedNormalizedDepthAfterRefinement: refinedDepth,
                outerQuadWorking: outer,
                distanceScale: distanceScale
            )
            profileDiagnosticSink?(diagnostic)
#endif
            let candidateLedger = Self.activeCandidateLedger
                ?? CandidateLedger(
                    workingWidth: Int(Double(width) * ledgerScaleX),
                    workingHeight: Int(Double(height) * ledgerScaleY)
                )
            for index in candidates {
                let selectedCandidate = index == selected
                let rejectionReason: String?
                if selectedCandidate {
                    rejectionReason = nil
                } else if !shallow.contains(index) {
                    rejectionReason = "outside_gradeable_shallow_band"
                } else if observedFit != nil, index > selected {
                    rejectionReason = "later_than_supported_frame_transition"
                } else if scores[index] < maximumScore * 0.72 {
                    rejectionReason = "below_strongest_shallow_margin"
                } else {
                    rejectionReason = "not_selected_by_current_profile_selector"
                }
                var geometry = [
                    point(side: side, progress: requestedAlongBand?.lowerBound ?? 0.15, normalizedDepth: normalizedDepths[index]),
                    point(side: side, progress: requestedAlongBand?.upperBound ?? 0.85, normalizedDepth: normalizedDepths[index])
                ]
                if selectedCandidate, let fit = observedFit {
                    let norm = max(fit.line.a * fit.line.a + fit.line.b * fit.line.b, .ulpOfOne)
                    geometry = geometry.map { p in
                        let residual = fit.line.a * p.x + fit.line.b * p.y - fit.line.c
                        return CardCenteringPoint(x: p.x - fit.line.a * residual / norm,
                                                  y: p.y - fit.line.b * residual / norm)
                    }
                }
                geometry = geometry.map {
                    CardCenteringPoint(
                        x: $0.x * ledgerScaleX,
                        y: $0.y * ledgerScaleY
                    )
                }
                candidateLedger.append(
                    family: "inner",
                    side: String(describing: side),
                    source: "profile.normalized_gradient",
                    workingGeometry: geometry,
                    support: supports[index],
                    transitionStrength: scores[index],
                    baseline: baseline,
                    mad: mad,
                    threshold: threshold,
                    proposedSemanticRole: "untyped_inner_reference",
                    selected: selectedCandidate,
                    rejectionReason: rejectionReason,
                    observedPoints: selectedCandidate ? observedFit?.points.map {
                        CardCenteringPoint(x: $0.x * ledgerScaleX, y: $0.y * ledgerScaleY)
                    } : nil
                )
            }
            return (refinedDepth, scores[selected], observedFit?.support ?? supports[selected], observedFit?.line,
                    observedFit?.isCurved ?? false)
        }

        func segmentedProfileRecovery(
            for side: ProfileSide,
            maxNormalizedDepth: Double,
            acceptsDepth: (Double) -> Bool
        ) -> (depth: Double, support: Double, line: GeometryLine)? {
            guard maxNormalizedDepth > 0.025 else { return nil }
            let depthCount = 120
            let sampleCount = 96
            let depthStart = 0.02
            let normalizedDepths = (0..<depthCount).map { index in
                depthStart + (maxNormalizedDepth - depthStart) * Double(index) / Double(depthCount - 1)
            }
            let progressSamples = (0..<sampleCount).map { index in
                0.12 + 0.76 * Double(index) / Double(sampleCount - 1)
            }
            var p75Scores = [Double](repeating: 0, count: depthCount)
            var strongFractions = [Double](repeating: 0, count: depthCount)
            for index in normalizedDepths.indices {
                let depth = normalizedDepths[index]
                let previousDepth = max(0.015, depth - radiusNormalized)
                let currentDepth = min(maxNormalizedDepth + radiusNormalized, depth + radiusNormalized)
                var values: [Double] = []
                values.reserveCapacity(sampleCount)
                for progress in progressSamples {
                    let previous = samplePixel(
                        pixels,
                        width: width,
                        height: height,
                        at: point(side: side, progress: progress, normalizedDepth: previousDepth)
                    )
                    let current = samplePixel(
                        pixels,
                        width: width,
                        height: height,
                        at: point(side: side, progress: progress, normalizedDepth: currentDepth)
                    )
                    values.append(Double(distance(previous, current)) * distanceScale)
                }
                values.sort()
                let p75 = values[Int(Double(values.count - 1) * 0.75)]
                let strongFloor = max(8.0, p75 * 0.60)
                p75Scores[index] = p75
                strongFractions[index] = Double(values.filter { $0 >= strongFloor }.count) / Double(values.count)
            }
            let p75Baseline = median(p75Scores)
            let p75MAD = median(p75Scores.map { abs($0 - p75Baseline) })
            let p75Threshold = max(p75Baseline + max(1.5, p75MAD), 7.5)
            let peakIndices = (1..<(depthCount - 1)).filter { index in
                p75Scores[index] >= p75Threshold
                    && p75Scores[index] >= p75Scores[index - 1]
                    && p75Scores[index] >= p75Scores[index + 1]
                    && strongFractions[index] >= 0.25
            }
            guard !peakIndices.isEmpty else { return nil }

            let axisLength = side == .left || side == .right ? cardWidth : cardHeight
            let radiusPixels = radiusNormalized * axisLength
            let residualLimit = max(radiusPixels, 0.5)
            let localRadius = 4 * radiusNormalized
            let progressValues = (0..<31).map { 0.12 + 0.76 * Double($0) / 30 }
            typealias Observation = (point: CardCenteringPoint, strength: Double, bin: Int, depth: Double)
            var bestRecovery: (depth: Double, support: Double, line: GeometryLine, evidenceScore: Double)?

            for peakIndex in peakIndices {
                let anchor = normalizedDepths[peakIndex]
                let peakStrengthFloor = max(8.0, p75Scores[peakIndex] * 0.45)
                var observations: [Observation] = []
                for (sampleIndex, along) in progressValues.enumerated() {
                    var best: (point: CardCenteringPoint, strength: Double, score: Double, depth: Double)?
                    for step in -12...12 {
                        let depth = anchor + localRadius * Double(step) / 12
                        guard depth >= 0.02,
                              depth <= maxNormalizedDepth,
                              depth - radiusNormalized >= 0.015 else { continue }
                        let before = samplePixel(
                            pixels,
                            width: width,
                            height: height,
                            at: point(side: side, progress: along, normalizedDepth: depth - radiusNormalized)
                        )
                        let after = samplePixel(
                            pixels,
                            width: width,
                            height: height,
                            at: point(side: side, progress: along, normalizedDepth: depth + radiusNormalized)
                        )
                        let strength = Double(distance(before, after)) * distanceScale
                        let proximity = exp(-pow((depth - anchor) / localRadius, 2))
                        let score = strength * (0.5 + 0.5 * proximity)
                        if best == nil || score > best!.score {
                            best = (point(side: side, progress: along, normalizedDepth: depth), strength, score, depth)
                        }
                    }
                    if let best, best.strength >= peakStrengthFloor {
                        observations.append((best.point, best.strength, min(4, sampleIndex * 5 / progressValues.count), best.depth))
                    }
                }
                guard observations.count >= 10 else { continue }
                var retained: [Observation] = []
                var bestResidual = Double.infinity
                for first in observations.indices {
                    for second in observations.indices where second > first
                        && abs(observations[first].bin - observations[second].bin) >= 2 {
                        let a = observations[first].point
                        let b = observations[second].point
                        let length = hypot(b.x - a.x, b.y - a.y)
                        guard length > 0 else { continue }
                        let normalX = (b.y - a.y) / length
                        let normalY = (a.x - b.x) / length
                        let constant = normalX * a.x + normalY * a.y
                        let consensus = observations.filter {
                            abs(normalX * $0.point.x + normalY * $0.point.y - constant) <= residualLimit
                        }
                        let residual = consensus.reduce(0.0) {
                            $0 + pow(normalX * $1.point.x + normalY * $1.point.y - constant, 2)
                        }
                        if consensus.count > retained.count
                            || (consensus.count == retained.count && residual < bestResidual) {
                            retained = consensus
                            bestResidual = residual
                        }
                    }
                }
                guard retained.count >= 10 else { continue }
                var refinementValid = true
                for _ in 0..<2 {
                    let fitted = fitGeometryLine(retained.map(\.point))
                    let norm = max(hypot(fitted.a, fitted.b), .ulpOfOne)
                    retained = retained.filter {
                        abs(fitted.a * $0.point.x + fitted.b * $0.point.y - fitted.c) / norm <= residualLimit
                    }
                    if retained.count < 10 {
                        refinementValid = false
                        break
                    }
                }
                guard refinementValid else { continue }
                let bins = Set(retained.map(\.bin))
                guard bins.count >= 2,
                      bins.contains(0) || bins.contains(1),
                      bins.contains(3) || bins.contains(4) else { continue }
                let fittedDepth = median(retained.map(\.depth))
                guard acceptsDepth(fittedDepth) else { continue }
                let evidenceScore = Double(retained.count) * p75Scores[peakIndex] * strongFractions[peakIndex]
                if bestRecovery == nil || evidenceScore > bestRecovery!.evidenceScore {
                    bestRecovery = (
                        depth: fittedDepth,
                        support: Double(retained.count) / 31.0,
                        line: fitGeometryLine(retained.map(\.point)),
                        evidenceScore: evidenceScore
                    )
                }
            }
            return bestRecovery.map { ($0.depth, $0.support, $0.line) }
        }

        var depths: [ProfileSide: Double] = [:]
        var supports: [ProfileSide: Double] = [:]
        var observedLines: [ProfileSide: GeometryLine] = [:]
        var hasCurvedEdge = false
        var missingSides: [ProfileSide] = []
        for side in ProfileSide.allCases {
            if let result = profile(for: side) {
                depths[side] = result.depth
                supports[side] = result.support
                observedLines[side] = result.line
                hasCurvedEdge = hasCurvedEdge || result.isCurved
            } else {
                missingSides.append(side)
            }
        }
#if DEBUG
        let isReferenceWindowProbe = activeDiagnostics?.options.referenceWindowPlan != nil
#else
        let isReferenceWindowProbe = false
#endif
        var usedSegmentedRecovery = false
        if missingSides.isEmpty && !isReferenceWindowProbe {
            let leftPx = depths[.left]! * cardWidth
            let rightPx = depths[.right]! * cardWidth
            let topPx = depths[.top]! * cardHeight
            let bottomPx = depths[.bottom]! * cardHeight
            let horizontalIsShort = cardWidth <= cardHeight
            let initialHorizontalCoverage = 1.0 - depths[.left]! - depths[.right]!
            let initialVerticalCoverage = 1.0 - depths[.top]! - depths[.bottom]!
            let initialShortCoverage = horizontalIsShort ? initialHorizontalCoverage : initialVerticalCoverage
            let initialLongCoverage = horizontalIsShort ? initialVerticalCoverage : initialHorizontalCoverage
            let initialMeetsGradeableCoverage = initialShortCoverage >= 0.78
                && initialLongCoverage >= minimumPortraitHeightCoverage

            if initialMeetsGradeableCoverage {
                let shortSides: (ProfileSide, ProfileSide) = horizontalIsShort ? (.left, .right) : (.top, .bottom)
                let longSides: (ProfileSide, ProfileSide) = horizontalIsShort ? (.top, .bottom) : (.left, .right)
                let shortSum = horizontalIsShort ? (leftPx + rightPx) : (topPx + bottomPx)
                let longSum = horizontalIsShort ? (topPx + bottomPx) : (leftPx + rightPx)

                func borderPixels(_ side: ProfileSide) -> Double {
                    switch side {
                    case .left: leftPx
                    case .right: rightPx
                    case .top: topPx
                    case .bottom: bottomPx
                    }
                }
                func outlierCandidate(from pair: (ProfileSide, ProfileSide)) -> ProfileSide? {
                    let firstPx = borderPixels(pair.0)
                    let secondPx = borderPixels(pair.1)
                    let deeper = firstPx >= secondPx ? pair.0 : pair.1
                    let shallower = firstPx >= secondPx ? pair.1 : pair.0
                    let deeperPx = borderPixels(deeper)
                    let shallowerPx = borderPixels(shallower)
                    guard deeperPx > shallowerPx * 1.4, depths[deeper]! > 0.055 else { return nil }
                    return deeper
                }

                let outlierSide: ProfileSide?
                if shortSum > longSum * 1.32 {
                    outlierSide = outlierCandidate(from: shortSides)
                } else if longSum > shortSum * 1.55 {
                    outlierSide = outlierCandidate(from: longSides)
                } else {
                    outlierSide = nil
                }

                if let outlierSide {
                    let maxRecoveryDepth = min(depths[outlierSide]! - 0.008, 0.09)
                    let acceptsDepth: (Double) -> Bool = { candidateDepth in
                        var candidateDepths = depths
                        candidateDepths[outlierSide] = candidateDepth
                        let newLeftPx = candidateDepths[.left]! * cardWidth
                        let newRightPx = candidateDepths[.right]! * cardWidth
                        let newTopPx = candidateDepths[.top]! * cardHeight
                        let newBottomPx = candidateDepths[.bottom]! * cardHeight
                        let newShortSum = horizontalIsShort ? (newLeftPx + newRightPx) : (newTopPx + newBottomPx)
                        let newLongSum = horizontalIsShort ? (newTopPx + newBottomPx) : (newLeftPx + newRightPx)
                        return newShortSum >= newLongSum * 0.76
                            && newShortSum <= newLongSum * 1.32
                            && newLongSum >= newShortSum * 0.76
                            && newLongSum <= newShortSum * 1.55
                    }
                    if let recovered = segmentedProfileRecovery(
                        for: outlierSide,
                        maxNormalizedDepth: maxRecoveryDepth,
                        acceptsDepth: acceptsDepth
                    ) {
                        depths[outlierSide] = recovered.depth
                        supports[outlierSide] = recovered.support
                        observedLines[outlierSide] = recovered.line
                        usedSegmentedRecovery = true
                    }
                }
            }
        }
        var inferredSide: ProfileSide?
        if missingSides.count == 1,
           let missingSide = missingSides.first,
           let oppositeDepth = depths[missingSide.opposite],
           (0.02...0.12).contains(oppositeDepth) {
            let foundSupports = ProfileSide.allCases.compactMap { $0 == missingSide ? nil : supports[$0] }
            let averageFoundSupport = foundSupports.reduce(0, +) / Double(max(foundSupports.count, 1))
            guard foundSupports.count == 3,
                  foundSupports.allSatisfy({ $0 >= 0.30 }),
                  averageFoundSupport >= 0.38 else {
                return nil
            }
            depths[missingSide] = oppositeDepth
            supports[missingSide] = 0.24
            inferredSide = missingSide
        } else if !missingSides.isEmpty {
            return nil
        }

        let edgeProgress = stride(from: 0.15, through: 0.85, by: 0.05).map { Double($0) }
        func line(for side: ProfileSide) -> GeometryLine {
            if let observed = observedLines[side] { return observed }
            let normalizedDepth = depths[side]!
            let points = edgeProgress.map { progress in
                point(side: side, progress: progress, normalizedDepth: normalizedDepth)
            }
            return fitGeometryLine(points)
        }
        let lines = ProfileSide.allCases.reduce(into: [ProfileSide: GeometryLine]()) { result, side in
            result[side] = line(for: side)
        }
        guard let top = lines[.top], let left = lines[.left],
              let right = lines[.right], let bottom = lines[.bottom],
              let topLeft = intersection(top, left),
              let topRight = intersection(top, right),
              let bottomRight = intersection(bottom, right),
              let bottomLeft = intersection(bottom, left) else {
            recordFailure(nil, "line_intersection")
            return nil
        }

        let inner = CardCenteringQuad(
            topLeft: topLeft,
            topRight: topRight,
            bottomRight: bottomRight,
            bottomLeft: bottomLeft
        )
        let border = outer.borderDistances(to: inner)
        guard [border.left, border.top, border.right, border.bottom].allSatisfy({ $0 > 0 }) else {
            recordFailure(nil, "inner_outside_outer")
            return nil
        }
        let aspect = inner.rectifiedAspectRatio
        // A quarter-turn makes the standard 5:7 card landscape (7:5 ≈ 1.40).
        // The previous upper bound admitted shallow landscape artwork windows
        // but rejected the same full-frame printed reference after a 90° turn,
        // forcing the scalar axis-aligned fallback and breaking INV-5.
        let portraitReference = (0.60...0.85).contains(aspect)
        let landscapeReference = (1.00...1.55).contains(aspect)
        guard portraitReference || landscapeReference else {
            recordFailure(nil, "inner_aspect_out_of_range")
            return nil
        }
        let innerWidth = (inner.topLength + inner.bottomLength) / 2
        let innerHeight = (inner.leftLength + inner.rightLength) / 2
        let hasGradeableCoverage: Bool
        if portraitReference {
            // A portrait art/printed reference should track the card's long
            // frame almost to the bottom. A shorter light field is a content
            // mask, not a stable centering reference.
            hasGradeableCoverage = innerWidth >= cardWidth * minimumPortraitWidthCoverage
                && innerHeight >= cardHeight * minimumPortraitHeightCoverage
        } else {
            hasGradeableCoverage = innerWidth >= cardWidth * 0.55
                && innerHeight >= cardHeight * 0.25
        }
        guard hasGradeableCoverage else {
            recordFailure(
                nil,
                "inner_coverage_too_small",
                innerWidthWorkingPx: innerWidth,
                innerHeightWorkingPx: innerHeight,
                innerAspect: aspect
            )
            return nil
        }
        let support = ProfileSide.allCases.compactMap { supports[$0] }.reduce(0, +) / 4
        guard support >= 0.30,
              ProfileSide.allCases.allSatisfy({ supports[$0, default: 0] >= 0.24 }) else {
            recordFailure(nil, "profile_support_too_low", profileSupport: support)
            return nil
        }
        return InnerProfileResult(
            quad: inner,
            support: support,
            hasCurvedEdge: hasCurvedEdge,
            inferredSide: inferredSide,
            usedSegmentedRecovery: usedSegmentedRecovery
        )
    }

    private static func interpolate(
        _ first: CardCenteringPoint,
        _ second: CardCenteringPoint,
        amount: Double
    ) -> CardCenteringPoint {
        CardCenteringPoint(
            x: first.x + (second.x - first.x) * amount,
            y: first.y + (second.y - first.y) * amount
        )
    }

    private static func samplePixel(
        _ pixels: [Pixel],
        width: Int,
        height: Int,
        at point: CardCenteringPoint
    ) -> Pixel {
        let x = min(max(point.x, 0), Double(width - 1))
        let y = min(max(point.y, 0), Double(height - 1))
        let lowerX = min(max(Int(x.rounded(.down)), 0), width - 1)
        let lowerY = min(max(Int(y.rounded(.down)), 0), height - 1)
        let upperX = min(lowerX + 1, width - 1)
        let upperY = min(lowerY + 1, height - 1)
        let xAmount = Float(x - Double(lowerX))
        let yAmount = Float(y - Double(lowerY))
        func mix(_ first: Pixel, _ second: Pixel, _ amount: Float) -> Pixel {
            Pixel(
                l: first.l + (second.l - first.l) * amount,
                a: first.a + (second.a - first.a) * amount,
                b: first.b + (second.b - first.b) * amount
            )
        }
        let top = mix(pixels[lowerY * width + lowerX], pixels[lowerY * width + upperX], xAmount)
        let bottom = mix(pixels[upperY * width + lowerX], pixels[upperY * width + upperX], xAmount)
        return mix(top, bottom, yAmount)
    }

    private static func fitGeometryLine(_ points: [CardCenteringPoint]) -> GeometryLine {
        let meanX = points.map(\.x).reduce(0, +) / Double(points.count)
        let meanY = points.map(\.y).reduce(0, +) / Double(points.count)
        let xx = points.reduce(0) { $0 + pow($1.x - meanX, 2) }
        let yy = points.reduce(0) { $0 + pow($1.y - meanY, 2) }
        let xy = points.reduce(0) { $0 + ($1.x - meanX) * ($1.y - meanY) }
        let angle = 0.5 * atan2(2 * xy, xx - yy)
        var a = -sin(angle)
        var b = cos(angle)
        if a < -1e-12 || (abs(a) <= 1e-12 && b < 0) {
            a = -a
            b = -b
        }
        return GeometryLine(a: a, b: b, c: a * meanX + b * meanY)
    }

    private static func intersection(_ first: GeometryLine, _ second: GeometryLine) -> CardCenteringPoint? {
        let determinant = first.a * second.b - second.a * first.b
        guard abs(determinant) > 1e-10 else { return nil }
        return CardCenteringPoint(
            x: (first.c * second.b - second.c * first.b) / determinant,
            y: (first.a * second.c - second.a * first.c) / determinant
        )
    }

    private static func cardOutline(
        lab: [Pixel],
        width: Int,
        height: Int
    ) -> CardOutline? {
        let ring = ringWidth(width: width, height: height)
        let samples = ringIndices(width: width, height: height, ring: ring).map { lab[$0] }
        guard samples.count > 32 else { return nil }

        let background = medianPixel(samples)
        let spread = median(samples.map { distance($0, background) })
        let threshold = Swift.max(5, spread * 3)

        var columnCounts = [Int](repeating: 0, count: width)
        var rowCounts = [Int](repeating: 0, count: height)
        // Where the card starts and stops on each row, kept so the same single
        // pass that finds the outline can also measure how far it leans.
        var firstForeground = [Int](repeating: -1, count: height)
        var lastForeground = [Int](repeating: -1, count: height)
#if DEBUG
        if useReferenceCalculations {
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where distance(lab[row + x], background) >= threshold {
                columnCounts[x] += 1
                rowCounts[y] += 1
                if firstForeground[y] < 0 { firstForeground[y] = x }
                lastForeground[y] = x
            }
        }

        } else {
            TCSCenteringForeground(lab, Int32(width), Int32(height), background, threshold,
                                   &columnCounts, &rowCounts, &firstForeground, &lastForeground)
        }
#else
        TCSCenteringForeground(lab, Int32(width), Int32(height), background, threshold,
                               &columnCounts, &rowCounts, &firstForeground, &lastForeground)
#endif

        guard let columns = longestRun(columnCounts),
              let rows = longestRun(rowCounts) else { return nil }

        let boxWidth = columns.upper - columns.lower
        let boxHeight = rows.upper - rows.lower
        guard boxWidth > 8, boxHeight > 8 else { return nil }

        // A trading card is 2.5 x 3.5 inches, so 0.714 — either way up, because
        // a card photographed sideways is still a card and every measurement
        // below is stated per edge rather than per axis. The range is wide
        // because a few degrees of skew and a tight crop both move it, but it
        // still rejects a background that happened to form a long run.
        let aspect = Double(boxWidth) / Double(boxHeight)
        guard (0.50...2.00).contains(aspect) else { return nil }

        // Both vertical edges are fitted and averaged. One alone can be dragged
        // by a shadow down one side; when the two disagree, neither supports a
        // trustworthy corrective rotation. Keep the outline for measurement,
        // but carry that evidence to the result instead of inferring skew.
        let inset = Swift.max(2, Int((Double(boxHeight) * 0.1).rounded()))
        let fitRows = (rows.lower + inset)...(rows.upper - inset)
        guard fitRows.lowerBound < fitRows.upperBound else { return nil }

        let leftSlope = slope(of: firstForeground, over: fitRows)
        let rightSlope = slope(of: lastForeground, over: fitRows)
        let edgesAreParallel: Bool
        if let leftSlope, let rightSlope {
            edgesAreParallel = abs(leftSlope - rightSlope) <= 0.08
        } else {
            edgesAreParallel = false
        }
        let skew: Double
        if let leftSlope, let rightSlope, abs(leftSlope - rightSlope) <= 0.08 {
            // `dx/dy` of the edges, negated. Image space has y increasing
            // downward, so a card leaning clockwise puts its lower rows further
            // *left* and the raw slope comes out negative; without the negation
            // the corrective pass rotates the same way the card already leans
            // and doubles the skew it was meant to remove.
            skew = -atan((leftSlope + rightSlope) / 2) * 180 / .pi
        } else {
            skew = 0
        }

        return CardOutline(
            edges: CardCenteringEdges(
                left: columns.lower,
                top: rows.lower,
                right: columns.upper,
                bottom: rows.upper
            ),
            quad: .axisAligned(CardCenteringEdges(
                left: columns.lower,
                top: rows.lower,
                right: columns.upper,
                bottom: rows.upper
            )),
            innerQuad: nil,
            innerReference: .none,
            innerSupport: 0,
            skewDegrees: skew,
            edgesAreParallel: edgesAreParallel,
            edgeSupport: 0.5,
            sleeveAmbiguity: 0,
            usesVision: false
        )
    }

    /// Least-squares `dx/dy` of one card edge, ignoring rows where the mask
    /// found nothing.
    private static func slope(of positions: [Int], over rows: ClosedRange<Int>) -> Double? {
        var n = 0.0, sumY = 0.0, sumX = 0.0, sumYY = 0.0, sumXY = 0.0
        for y in rows where positions[y] >= 0 {
            let dy = Double(y), dx = Double(positions[y])
            n += 1; sumY += dy; sumX += dx; sumYY += dy * dy; sumXY += dx * dy
        }
        guard n >= 8 else { return nil }
        let denominator = n * sumYY - sumY * sumY
        guard abs(denominator) > .ulpOfOne else { return nil }
        return (n * sumXY - sumY * sumX) / denominator
    }

    /// The longest run of indices whose count is a solid fraction of the
    /// strongest one. Self-normalising, so it does not need to know how much of
    /// the frame the card fills.
    private static func longestRun(_ counts: [Int]) -> (lower: Int, upper: Int)? {
        guard let peak = counts.max(), peak > 0 else { return nil }
        let needed = Swift.max(1, Int((Double(peak) * 0.6).rounded()))
        var best: (lower: Int, upper: Int)?
        var start: Int?

        func close(_ end: Int) {
            guard let lower = start else { return }
            if best == nil || (end - lower) > (best!.upper - best!.lower) {
                best = (lower, end)
            }
            start = nil
        }

        for index in counts.indices {
            if counts[index] >= needed {
                if start == nil { start = index }
            } else {
                close(index - 1)
            }
        }
        close(counts.count - 1)
        return best
    }

    private static func medianPixel(_ pixels: [Pixel]) -> Pixel {
        Pixel(
            l: median(pixels.map(\.l)),
            a: median(pixels.map(\.a)),
            b: median(pixels.map(\.b))
        )
    }

    /// Walks in from the cut edge until the border colour stops.
    ///
    /// The border is a flat printed region, so it can be recognised by what it
    /// *is* rather than by how sharply it ends — which is what makes this work
    /// where gradients do not. The colour is sampled from a thin strip just
    /// inside the cut edge, and the tolerance comes from that strip's own
    /// variation, so a faint border on dark art is followed just as well as a
    /// bright one and a slightly uneven border is not mistaken for its end.
    ///
    /// Sampled across the middle of the card only, away from rounded corners
    /// and edge wear. Returns `nil` — deferring to the gradient scan — when the
    /// border does not end inside the search band, which is what happens if the
    /// strip was never border in the first place.
    private static func borderEnd(
        side: Side,
        lab: [Pixel],
        width: Int,
        height: Int,
        outer: CardCenteringEdges,
        minimum: Int,
        maximum: Int
    ) -> Int? {
        let horizontal = side == .left || side == .right
        // Positions to walk through, and the span to average each one over.
        let spanLower: Int, spanUpper: Int
        if horizontal {
            let inset = Int(Double(outer.bottom - outer.top) * 0.2)
            spanLower = clamped(outer.top + inset, 0, height - 1)
            spanUpper = clamped(outer.bottom - inset, spanLower + 1, height)
        } else {
            let inset = Int(Double(outer.right - outer.left) * 0.2)
            spanLower = clamped(outer.left + inset, 0, width - 1)
            spanUpper = clamped(outer.right - inset, spanLower + 1, width)
        }
        guard spanUpper - spanLower >= 8 else { return nil }

        func sample(depth: Int) -> [Pixel] {
            let position: Int
            switch side {
            case .left: position = outer.left + depth
            case .right: position = outer.right - depth
            case .top: position = outer.top + depth
            case .bottom: position = outer.bottom - depth
            }
            guard position >= 0 else { return [] }
            if horizontal {
                guard position < width else { return [] }
                return (spanLower..<spanUpper).map { lab[$0 * width + position] }
            }
            guard position < height else { return [] }
            return (spanLower..<spanUpper).map { lab[position * width + $0] }
        }

        // The border's own colour and its own unevenness, from a strip that is
        // inside any border wide enough to be worth measuring.
        var strip: [Pixel] = []
        for depth in 1...3 { strip.append(contentsOf: sample(depth: depth)) }
        guard strip.count >= 24 else { return nil }
        let borderColor = medianPixel(strip)
        let unevenness = median(strip.map { distance($0, borderColor) })
        let tolerance = Swift.max(4, unevenness * 4)

        for depth in minimum...maximum {
            let line = sample(depth: depth)
            guard !line.isEmpty else { return nil }
            if distance(medianPixel(line), borderColor) > tolerance {
                switch side {
                case .left: return outer.left + depth
                case .right: return outer.right - depth
                case .top: return outer.top + depth
                case .bottom: return outer.bottom - depth
                }
            }
        }
        return nil
    }

    /// The strongest transition in the band, used when `borderEnd` cannot
    /// follow the border — an uneven or foiled one, mainly.
    ///
    /// Strength alone, deliberately. The previous rule scored candidates by how
    /// close their border width came to the *other three sides'*, which assumes
    /// the four borders are alike — the one thing a centering measurement may
    /// not assume, since unequal borders are precisely what it exists to report.
    /// It biased every reading toward the card being well centred.
    ///
    /// Nothing has replaced that prior. A shallowness preference was tried here
    /// and removed again: it changed no measurement in any case that could be
    /// constructed, and a weight that earns its keep in no test is a number
    /// waiting to be wrong in a real one.
    private static func chooseInner(
        side: Side,
        set: CandidateSet,
        outer: CardCenteringEdges
    ) -> Candidate {
        set.candidates
            .filter { border(for: side, position: $0.position, outer: outer) > 0 }
            .max { $0.strength < $1.strength }
            ?? set.candidates[0]
    }

    private static func border(for side: Side, position: Int, outer: CardCenteringEdges) -> Int {
        switch side {
        case .left: position - outer.left
        case .right: outer.right - position
        case .top: position - outer.top
        case .bottom: outer.bottom - position
        }
    }

    private static func roundedRange(_ start: Double, _ end: Double, length: Int) -> Range<Int> {
        let lower = clamped(Int((Double(length) * start).rounded()), 0, length - 1)
        let upper = clamped(Int((Double(length) * end).rounded()), lower + 1, length)
        return lower..<upper
    }

    private static func clamped(_ value: Int, _ lower: Int, _ upper: Int) -> Int {
        min(max(value, lower), upper)
    }

    private static func median(_ values: [Float]) -> Float {
#if DEBUG
        if useReferenceCalculations { return referenceMedian(values) }
#endif
        var scratch = values
        return scratch.withUnsafeMutableBufferPointer { buffer in
            TCSCenteringMedianFloat(buffer.baseAddress, buffer.count)
        }
    }

    private static func median(_ values: [Double]) -> Double {
#if DEBUG
        if useReferenceCalculations { return referenceMedian(values) }
#endif
        var scratch = values
        return scratch.withUnsafeMutableBufferPointer { buffer in
            TCSCenteringMedianDouble(buffer.baseAddress, buffer.count)
        }
    }

#if DEBUG
    private static func referenceMedian<T: BinaryFloatingPoint>(_ values: [T]) -> T {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
#endif
}
