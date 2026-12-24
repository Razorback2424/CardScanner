import SwiftUI

/// Shared app chrome for content that floats above a changing visual surface.
///
/// The iOS 26 branch uses the system material. Older deployments retain the
/// opaque fallback so white labels remain readable over a bright card or camera
/// frame, and the app can adopt the material without raising its minimum OS.
struct AppGlassBackground: ViewModifier {
    var cornerRadius: CGFloat = 18
    var tint: Color?
    var isCapsule = false
    var isInteractive = false
    var fallbackTintOpacity = 0.36
    /// The dark fallback suits white labels over the camera. Bars on ordinary
    /// pages use adaptive label colours, so they need an adaptive surface.
    var adaptsFallback = false

    private var fallbackFill: Color {
        if adaptsFallback { return Color(uiColor: .secondarySystemBackground) }
        return tint?.opacity(fallbackTintOpacity) ?? Color.black.opacity(0.62)
    }

    private var fallbackStroke: Color {
        adaptsFallback ? .primary.opacity(0.12) : .white.opacity(0.14)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if isCapsule {
                content.glassEffect(
                    .regular.tint(tint).interactive(isInteractive),
                    in: .capsule
                )
            } else {
                content.glassEffect(
                    .regular.tint(tint).interactive(isInteractive),
                    in: .rect(cornerRadius: cornerRadius)
                )
            }
        } else if isCapsule {
            content
                .background(fallbackFill, in: Capsule())
                .overlay(Capsule().stroke(fallbackStroke, lineWidth: 1))
        } else {
            content
                .background(
                    fallbackFill,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(fallbackStroke, lineWidth: 1)
                )
        }
    }
}

extension View {
    /// Page-bar pill: the same glass, readable in light and dark on iOS 18.
    func appBarPillGlass() -> some View {
        modifier(AppGlassBackground(isCapsule: true, isInteractive: true, adaptsFallback: true))
    }

    func appGlass(cornerRadius: CGFloat = 18) -> some View {
        modifier(AppGlassBackground(cornerRadius: cornerRadius, tint: nil))
    }

    func appPillGlass(
        tint: Color? = nil,
        fallbackTintOpacity: Double = 1,
        interactive: Bool = false
    ) -> some View {
        modifier(
            AppGlassBackground(
                cornerRadius: 0,
                tint: tint,
                isCapsule: true,
                isInteractive: interactive,
                fallbackTintOpacity: fallbackTintOpacity
            )
        )
    }

    /// Equal-weight option controls must not visually rank an unresolved choice.
    func appGlassOptionButton(cornerRadius: CGFloat = 13) -> some View {
        modifier(AppGlassOptionButtonModifier(cornerRadius: cornerRadius))
    }

    /// Gives mutually exclusive app surfaces a shared morph identity when the
    /// Liquid Glass API is available, while remaining a no-op on older systems.
    @ViewBuilder
    func appGlassEffectID(_ id: String, in namespace: Namespace.ID) -> some View {
        if #available(iOS 26.0, *) {
            glassEffectID(id, in: namespace)
        } else {
            self
        }
    }

    /// Groups related Liquid Glass surfaces so the system can blend them as a
    /// single control cluster while remaining a no-op on older systems.
    @ViewBuilder
    func appGlassEffectUnion(_ id: String, in namespace: Namespace.ID) -> some View {
        if #available(iOS 26.0, *) {
            glassEffectUnion(id: id, namespace: namespace)
        } else {
            self
        }
    }
}

private struct AppGlassOptionButtonModifier: ViewModifier {
    let cornerRadius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content
                .buttonStyle(.plain)
                .background(
                    .white.opacity(0.16),
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(.white.opacity(0.22), lineWidth: 1)
                )
        }
    }
}
