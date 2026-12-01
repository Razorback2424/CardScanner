#include <metal_stdlib>
#include <SwiftUI/SwiftUI.h>
using namespace metal;

// Shared highlight distribution for the Slice 2 and Material functions.
// Composited with .screen, so any alpha far from the highlight becomes a
// card-wide veil (lifted blacks, lower contrast and saturation). Measured on
// the Charizard Collection-detail fixture at neutral tilt, the previous broad
// shoulder and wide core covered ~85% of the card above alpha 0.05.
constant float kFoilCoreWidthScale = 0.55f;
constant float kFoilCoreGain = 1.4f;
constant float kFoilShoulderFloor = 0.4f;

static inline float compactShoulder(float falloff) {
    return max(falloff - kFoilShoulderFloor, 0.0f) / (1.0f - kFoilShoulderFloor);
}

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
    // Screen-blended light lifts every pixel it touches. Keep the core
    // narrow and give the shoulder compact support (zero beyond its floor),
    // so the reflection stays local instead of veiling the whole card.
    float width = mix(0.045f, 0.24f, r) * kFoilCoreWidthScale;
    float x = offset / width;
    float reflection = exp(-0.5f * x * x);
    float shoulder = compactShoulder(exp(-0.5f * x * x * 0.16f));
    float phase = 2.5f * axis + 0.7f * t.x - 0.35f * t.y + 0.22f * p.x;
    constexpr float tau = 6.28318530718f;
    float3 spectrum = 0.5f + 0.5f * cos(tau * (phase + float3(0.0f, 0.333333f, 0.666667f)));
    float3 neonSpectrum = mix(float3(0.94f, 0.25f, 0.82f), float3(0.28f, 1.0f, 0.15f),
                              0.5f + 0.5f * cos(tau * phase));
    float3 tint = mix(float3(1.0f), mix(spectrum, neonSpectrum, step(0.5f, neon)), spectral);
    float3 color = mix(tint, float3(1.0f), reflection * 0.48f);
    float alpha = clamp(i * (0.20f * shoulder + 0.38f * kFoilCoreGain * reflection), 0.0f, 0.58f);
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
    float width = clamp(highlightWidth, 0.06f, 0.35f) * kFoilCoreWidthScale;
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
    float shoulder = compactShoulder(exp(-0.13f * energy));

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
    float reflection = (0.24f*shoulder + 0.40f*kFoilCoreGain*specular) * (1.0f + grainWeight*grain);
    float alpha = clamp(clamp(intensity, 0.0f, 1.0f)*reflection*fresnel, 0.0f, 0.58f);
    return half4(half3(clamp(color, 0.0f, 1.0f)*alpha), half(alpha));
}

// Slice 6: procedural, uncalibrated motif approximations. Existing entry
// points above are untouched for control captures. No texture, clock,
// source-layer sampling, or claimed printing-specific coverage.
[[ stitchable ]] half4 cardFoilSpecializedSurface(
    float2 position, float4 rect, float2 tilt, float intensity, float pattern
) {
    if (!all(isfinite(rect)) || !all(isfinite(position)) || !all(isfinite(tilt)) ||
        !isfinite(intensity) || !isfinite(pattern) ||
        rect.z <= 0.0f || rect.w <= 0.0f || intensity <= 0.0f ||
        pattern < 1.0f || pattern > 5.0f) {
        return half4(0.0h);
    }
    float2 uv = clamp((position - rect.xy) / rect.zw, 0.0f, 1.0f);
    float2 t = clamp(tilt, -1.0f, 1.0f);
    constexpr float tau = 6.28318530718f;
    float along = dot(uv - 0.5f, normalize(float2(0.48f, 1.0f)));
    float across = dot(uv - 0.5f, normalize(float2(1.0f, -0.48f)));
    float drive = dot(t, float2(0.28f, 0.18f));
    float span = min(rect.z, rect.w);
    float lobe = exp(-5.0f * (along - drive) * (along - drive));
    float phase = 1.6f*along + 0.50f*t.x - 0.35f*t.y;
    float3 spectrum = 0.5f + 0.5f*cos(tau*(phase + float3(0.0f, 0.333333f, 0.666667f)));
    float3 tint = mix(float3(1.0f), spectrum, 0.45f);
    float reflection = 0.14f * lobe;
    int kind = int(pattern);

    if (kind == 1 || kind == 2) {
        // Etched: quiet satin microstructure. Textured: stronger directional
        // ridges, without inventing the actual printed embossing layout.
        float frequency = kind == 1 ? 24.0f : 15.0f;
        float fade = smoothstep(3.0f, 8.0f, span/(frequency*1.5f));
        float ridges = 0.5f + 0.5f*cos(tau*frequency*(across + 0.10f*sin(tau*along)));
        float response = 0.5f + 0.5f*cos(tau*(across + 0.45f*t.x - 0.25f*t.y));
        reflection = lobe*(0.16f + fade*(kind == 1 ? 0.10f : 0.25f)*ridges*response);
        tint = mix(float3(1.0f), spectrum, kind == 1 ? 0.10f : 0.35f);
    } else if (kind == 3) {
        // Surge: broad curving waves fixed in the card coordinate system;
        // only reflection brightness and color move with tilt.
        float wave = 0.5f + 0.5f*cos(tau*(5.0f*along + 0.6f*sin(tau*across)));
        float sweep = exp(-18.0f*(along-drive)*(along-drive));
        reflection = 0.12f*lobe + 0.35f*sweep*wave*wave;
        tint = mix(float3(1.0f), spectrum, 0.55f);
    } else {
        // Galaxy and lab-only cosmos: bounded, deterministic spatial glints.
        // Fade fine features at small sizes rather than shimmer subpixels.
        float cells = kind == 4 ? 19.0f : 10.0f;
        float2 grid = uv*cells;
        float2 cell = floor(grid);
        float seed = fract(sin(dot(cell, float2(127.1f, 311.7f)))*43758.5453f);
        float2 center = 0.30f + 0.40f*float2(seed, fract(seed*19.37f));
        float distance = length(fract(grid)-center);
        float radius = kind == 4 ? 0.13f : 0.24f;
        float dotShape = 1.0f - smoothstep(radius*0.45f, radius, distance);
        float angle = 0.5f + 0.5f*cos(tau*(seed + 0.47f*t.x - 0.31f*t.y));
        float fade = smoothstep(8.0f, 20.0f, span/cells);
        reflection = 0.11f*lobe + 0.41f*fade*dotShape*angle*angle*lobe*step(0.34f, seed);
        float3 glint = 0.5f + 0.5f*cos(tau*(seed + phase + float3(0.0f, 0.333333f, 0.666667f)));
        tint = mix(float3(1.0f), glint, 0.38f);
    }
    float alpha = clamp(clamp(intensity, 0.0f, 1.0f)*reflection, 0.0f, 0.58f);
    return half4(half3(clamp(tint, 0.0f, 1.0f)*alpha), half(alpha));
}
