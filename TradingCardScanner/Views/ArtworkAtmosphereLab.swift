#if DEBUG
import ImageIO
import SwiftUI
import UIKit

/// Deliberately disconnected from production details and their image loaders.
/// The same foreground fixture is used for every renderer. No network access.
struct ArtworkAtmosphereLab: View {
    enum Renderer: String, CaseIterable, Identifiable {
        case legacy, staticPalette, mesh, metal
        var id: String { rawValue }
        var title: String {
            switch self {
            case .legacy: "Legacy"
            case .staticPalette: "Static"
            case .mesh: "Mesh"
            case .metal: "Metal"
            }
        }
    }

    private enum Fixture: String, CaseIterable, Identifiable {
        case warm, cool, forest, neutral, local
        var id: String { rawValue }
        var colors: [UIColor] {
            switch self {
            case .warm: [.systemRed, .systemOrange, .systemPurple]
            case .cool: [.systemBlue, .systemTeal, .systemIndigo]
            case .forest: [.systemGreen, .systemYellow, .systemTeal]
            case .neutral, .local: [.darkGray, .gray, .lightGray]
            }
        }

        func image() -> UIImage? {
            if self == .local {
                guard let path = ArtworkAtmosphereLab.argument("-ui_atmosphere_artwork_path"),
                      let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                      let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 768
                      ] as CFDictionary) else { return nil }
                return UIImage(cgImage: thumbnail)
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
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
    @State private var renderer: Renderer = Renderer(rawValue: ArtworkAtmosphereLab.argument("-ui_debug_state") ?? "") ?? .legacy
    @State private var fixture: Fixture = ArtworkAtmosphereLab.argument("-ui_atmosphere_artwork_path") == nil ? .warm : .local
    @State private var image: UIImage?
    @State private var palette = ArtworkAtmospherePalette(colors: [])
    @State private var accent: ArtworkAccent?
    @State private var motion = false
    @State private var intensity = 0.85
    @State private var speed = 1.0
    @State private var warp = 0.24
    @State private var fixedPhase = 0.0
    @State private var accumulated = 0.0
    @State private var started: Date?
    @State private var visible = false
    @State private var previewVisible = false

    private var animated: Bool {
        visible && previewVisible && motion && !reduceMotion && !reduceTransparency && !palette.isNeutral &&
            scenePhase == .active && (renderer == .mesh || renderer == .metal)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text("Artwork Atmosphere Lab").font(.headline)
                Text("DEBUG · comparison, not production detail").font(.caption).foregroundStyle(.secondary)
                ZStack(alignment: .top) {
                    backdrop
                    VStack(spacing: 10) {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFit()
                                .frame(maxWidth: 174, maxHeight: 244)
                                .clipShape(RoundedRectangle(cornerRadius: 13))
                                .shadow(color: .black.opacity(0.55), radius: 16, y: 8)
                        } else {
                            ContentUnavailableView("No artwork", systemImage: "photo")
                                .frame(height: 244)
                        }
                        Text("Example card").font(.title3.bold())
                        Text("Illustrative pricing").font(.caption).foregroundStyle(.secondary)
                        Text("$42.80").font(.title.bold()).monospacedDigit()
                    }
                    .padding(.top, 18)
                }
                .frame(height: 390)
                .frame(maxWidth: 520)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .accessibilityIdentifier("artwork-atmosphere-preview")
                .onScrollVisibilityChange(threshold: 0.25) { previewVisible = $0 }

                Picker("Renderer", selection: $renderer) {
                    ForEach(Renderer.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                Picker("Artwork", selection: $fixture) {
                    ForEach(Fixture.allCases) { Text($0.rawValue.capitalized).tag($0) }
                }.pickerStyle(.menu)
                HStack {
                    ForEach(Array(palette.colors.enumerated()), id: \.offset) { entry in
                        RoundedRectangle(cornerRadius: 5).fill(entry.element.color)
                            .frame(width: 30, height: 22).accessibilityHidden(true)
                    }
                    Text(palette.isNeutral ? "Neutral palette" : "\(palette.colors.count) colors")
                        .font(.caption)
                }
                Toggle("Animate", isOn: $motion)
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
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .onChange(of: animated, initial: true) { _, active in
            let now = Date()
            if active {
                started = now
            } else if let started {
                accumulated += max(0, now.timeIntervalSince(started)) * speed / 5
                self.started = nil
            }
            if !motion {
                fixedPhase = (fixedPhase + accumulated).truncatingRemainder(dividingBy: 2 * .pi)
                accumulated = 0
            }
        }
        .onChange(of: speed) { old, _ in
            guard let started else { return }
            let now = Date()
            accumulated += max(0, now.timeIntervalSince(started)) * old / 5
            self.started = now
        }
        .task(id: fixture) {
            // Debug-only fixtures are bounded. Do not use this synchronous
            // fixture path for production image resolution.
            let selected = fixture
            let loaded = selected.image()
            let result = loaded.flatMap(\.cgImage).map { ArtworkAtmosphereExtractor.palette(from: $0) }
            guard !Task.isCancelled, fixture == selected else { return }
            image = loaded
            palette = result ?? .init(colors: [])
            accent = loaded.flatMap { ArtworkAccentExtractor.make(from: $0) }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(title): \(value.wrappedValue, specifier: "%.2f")").font(.caption)
            Slider(value: value, in: range).accessibilityLabel(title)
        }
    }

    @ViewBuilder private var backdrop: some View {
        if reduceTransparency || palette.isNeutral && renderer != .legacy {
            Color.black
        } else if renderer == .legacy {
            AppCardDetailBackdrop(accent: accent)
        } else if animated {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                let elapsed = started.map { max(0, context.date.timeIntervalSince($0)) } ?? 0
                surface(phase: (fixedPhase + accumulated + elapsed * speed / 5)
                    .truncatingRemainder(dividingBy: 2 * .pi))
            }
        } else {
            surface(phase: motion ? (fixedPhase + accumulated).truncatingRemainder(dividingBy: 2 * .pi) : fixedPhase)
        }
    }

    @ViewBuilder private func surface(phase: Double) -> some View {
        let colors = palette.renderColors
        switch renderer {
        case .legacy:
            AppCardDetailBackdrop(accent: accent)
        case .staticPalette, .mesh:
            let t = renderer == .staticPalette ? 0 : phase
            let dx = Float(sin(t) * warp * 0.22)
            let dy = Float(cos(t) * warp * 0.20)
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.5 + dx, 0.5 + dy], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1]
            ], colors: [colors[0], colors[1], colors[2],
                        colors[2], colors[0], colors[1], .black, .black, .black])
            .overlay(Color.black.opacity(1 - intensity))
            .overlay(LinearGradient(stops: [
                .init(color: .clear, location: 0.30),
                .init(color: .black, location: 0.92)
            ], startPoint: .top, endPoint: .bottom))
        case .metal:
            GeometryReader { proxy in
                Rectangle().fill(ShaderLibrary.scanStashArtworkAtmosphere(
                    .float2(proxy.size), .float(phase),
                    .color(colors[0]), .color(colors[1]), .color(colors[2]),
                    .float(intensity), .float(warp)
                ))
            }
        }
    }

    fileprivate static func argument(_ key: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: key), args.indices.contains(index + 1) else { return nil }
        return args[index + 1]
    }
}
#endif
