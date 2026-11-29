#include <metal_stdlib>
using namespace metal;

// SwiftUI ShapeStyle shader: destination position followed by explicit arguments.
// No source layer, image texture, or offscreen blur is required.
[[ stitchable ]] half4 scanStashArtworkAtmosphere(
    float2 position, float2 size, float phase,
    half4 a, half4 b, half4 c, float intensity, float warp
) {
    float2 uv = clamp(position / max(size, float2(1.0)), 0.0, 1.0);
    float2 p = uv * float2(clamp(size.x / max(size.y, 1.0), 0.4, 2.5), 1.0);
    float2 q = float2(sin(p.x * 5.1 + cos(p.y * 4.0 + phase)),
                      cos(p.y * 4.7 + sin(p.x * 3.0 - phase)));
    float2 r = p + warp * q;
    float u = 0.5 + 0.5 * sin(r.x * 5.2 + r.y * 3.4 + phase);
    float v = 0.5 + 0.5 * cos(r.y * 5.3 - r.x * 3.0 - phase);
    half3 rgb = mix(mix(a.rgb, b.rgb, half(u)), c.rgb, half(v * 0.65));
    // Keep the financial surface black; the effect occupies the hero region.
    float fade = 1.0 - smoothstep(0.30, 0.92, uv.y);
    float vignette = 1.0 - 0.30 * abs(uv.x * 2.0 - 1.0);
    return half4(rgb * half(fade * vignette * clamp(intensity, 0.0, 1.0)), 1.0h);
}
