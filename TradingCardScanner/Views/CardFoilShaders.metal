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

// Slice 3 candidate. Keep cardFoilSurface unchanged for A/B captures.
// Physically inspired, not measured BRDF data: a broad area-light response,
// anisotropic highlight, angular diffraction and bounded Schlick weighting.
// Microstructure is continuous in card coordinates; suppress high spatial
// frequencies on small surfaces using a conservative view-point footprint.
// No time uniform, derivative dependency, texture or source-layer read.
[[ stitchable ]] half4 cardFoilMaterialSurface(
    float2 position, float4 rect, float2 tilt,
    float intensity, float roughness, float spectralStrength, float neon,
    float anisotropy, float highlightWidth, float diffractionCycles,
    float grainStrength, float grainFrequency, float fresnelStrength
) {
    if (!all(isfinite(rect)) || !all(isfinite(position)) ||
        rect.z <= 0.0f || rect.w <= 0.0f || intensity <= 0.0f) {
        return half4(0.0h);
    }
    float2 uv = clamp((position - rect.xy) / rect.zw, 0.0f, 1.0f);
    float2 p = (uv - 0.5f) * float2(clamp(rect.z / max(rect.w, 0.001f), 0.1f, 10.0f), 1.0f);
    float2 t = clamp(tilt, -1.0f, 1.0f);
    float r = clamp(roughness, 0.12f, 1.0f);
    float stretch = clamp(anisotropy, 0.0f, 0.9f);
    float width = clamp(highlightWidth, 0.06f, 0.35f);
    float2 axis = normalize(float2(0.42f, 1.0f));
    float2 tangent = float2(axis.y, -axis.x);
    float along = dot(p, axis);
    float across = dot(p, tangent);

    // Finite virtual light and slight curvature create a nonuniform moving
    // reflection, instead of painting fixed rainbow stripes over the art.
    float center = dot(t, float2(0.28f, 0.18f));
    float u = (along - center + 0.20f * across * across) / (width * mix(0.8f, 1.4f, r));
    float v = (across + 0.12f * t.x - 0.06f * t.y) / mix(0.40f, 1.30f, stretch);
    float energy = u*u + v*v;
    float specular = exp(-0.5f * energy);
    float shoulder = exp(-0.13f * energy);

    float3 normal = normalize(float3(0.36f*t.x + 0.20f*p.x, 0.36f*t.y + 0.12f*p.y, 1.0f));
    float3 view = normalize(float3(-0.45f*t.x, -0.45f*t.y, 1.0f));
    float oneMinus = 1.0f - clamp(dot(normal, view), 0.0f, 1.0f);
    float fifth = oneMinus*oneMinus*oneMinus*oneMinus*oneMinus;
    float fresnel = mix(1.0f, 0.82f + 0.75f*fifth, clamp(fresnelStrength, 0.0f, 1.0f));

    constexpr float tau = 6.28318530718f;
    float phase = clamp(diffractionCycles, 0.5f, 4.0f)*along
        + 0.72f*t.x - 0.42f*t.y + 0.28f*across + 0.10f*u/(1.0f+abs(u));
    float3 spectral = 0.5f + 0.5f*cos(tau*(phase + float3(0.0f, 0.333333f, 0.666667f)));
    float3 neonTint = mix(float3(0.94f, 0.25f, 0.82f), float3(0.28f, 1.0f, 0.15f),
                         0.5f + 0.5f*cos(tau*phase));
    float3 tint = mix(float3(1.0f), mix(spectral, neonTint, step(0.5f, neon)),
                      clamp(spectralStrength, 0.0f, 1.0f));
    float3 color = mix(tint, float3(1.0f), 0.52f*specular);

    // Grain stays attached to the card, not to tilt. Fade it before the
    // pattern approaches a few points per cycle; no subpixel glitter.
    float frequency = clamp(grainFrequency, 2.0f, 36.0f);
    float pointsPerCycle = min(rect.z, rect.w) / (frequency * 1.6f);
    float grainWeight = clamp(grainStrength, 0.0f, 0.25f) * smoothstep(3.0f, 7.0f, pointsPerCycle);
    float grain = sin(tau*frequency*(uv.x + 0.31f*uv.y))
        * sin(tau*frequency*(0.27f*uv.x - 0.73f*uv.y));
    float reflection = (0.24f*shoulder + 0.40f*specular) * (1.0f + grainWeight*grain);
    float alpha = clamp(clamp(intensity, 0.0f, 1.0f)*reflection*fresnel, 0.0f, 0.58f);
    return half4(half3(clamp(color, 0.0f, 1.0f)*alpha), half(alpha));
}
