#include <metal_stdlib>
#include <SwiftUI/SwiftUI.h>
using namespace metal;

// SwiftUI ShapeStyle fill: position in view points; rect = origin + size.
// Return premultiplied destination-space RGBA. No source-layer read, texture,
// or clock. Profiles are provisional and intentionally bounded.
[[ stitchable ]] half4 cardFoilSurface(
    float2 position, float4 rect, float2 tilt,
    float intensity, float roughness, float spectralStrength, float neon
) {
    if (!all(isfinite(rect)) || !all(isfinite(position)) ||
        rect.z <= 0.0f || rect.w <= 0.0f) {
        return half4(0.0h);
    }
    float2 uv = clamp((position - rect.xy) / rect.zw, 0.0f, 1.0f);
    float2 p = (uv - 0.5f) * float2(rect.z / max(rect.w, 0.001f), 1.0f);
    float2 t = clamp(tilt, -1.0f, 1.0f);
    float r = clamp(roughness, 0.12f, 1.0f);
    float i = clamp(intensity, 0.0f, 1.0f);
    float spectral = clamp(spectralStrength, 0.0f, 1.0f);

    // Oblique specular lobe. Curvature keeps the reflection from reading like
    // rigid stripes; tilt changes both position and spectral phase.
    float axis = dot(p, normalize(float2(0.45f, 1.0f)));
    float drive = dot(t, float2(0.30f, 0.16f));
    float offset = axis - drive + 0.16f * p.x * p.x;
    float width = mix(0.045f, 0.24f, r);
    float x = offset / width;
    float reflection = exp(-0.5f * x * x);
    float shoulder = exp(-0.5f * x * x * 0.16f);
    float phase = 2.5f * axis + 0.7f * t.x - 0.35f * t.y + 0.22f * p.x;
    constexpr float tau = 6.28318530718f;
    float3 spectrum = 0.5f + 0.5f * cos(tau * (phase + float3(0.0f, 0.333333f, 0.666667f)));
    float3 neonSpectrum = mix(float3(0.94f, 0.25f, 0.82f), float3(0.28f, 1.0f, 0.15f),
                              0.5f + 0.5f * cos(tau * phase));
    float3 tint = mix(float3(1.0f), mix(spectrum, neonSpectrum, step(0.5f, neon)), spectral);
    float3 color = mix(tint, float3(1.0f), reflection * 0.48f);
    float alpha = clamp(i * (0.20f * shoulder + 0.38f * reflection), 0.0f, 0.58f);
    return half4(half3(clamp(color, 0.0f, 1.0f) * alpha), half(alpha));
}
