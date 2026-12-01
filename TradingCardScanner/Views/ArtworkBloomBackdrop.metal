#include <metal_stdlib>
#include <SwiftUI/SwiftUI.h>
using namespace metal;

/*
Card detail "Bloom" atmosphere: a slow, bounded domain warp of a small,
blurred derivative of the card's own artwork. Adapted from the lab's
refined Bloom (configuration "B2 depth-lit") and inspired by Apple's
WWDC26 backgroundWarp sample (MIT-licensed; notice in
ArtworkAtmosphere.metal).

- Colour only ever comes from the artwork layer; nothing is invented.
- Every motion term is periodic in `phase`, so the loop is seamless.
- Samples are clamped inside the layer, so the effect never reads outside
  the provided image.
- `fadeStart`/`fadeEnd` take the surface to pure black beneath the card, so
  prices and charts always sit on black.
*/
[[ stitchable ]] half4 scanStashArtworkBloom(
    float2 position, SwiftUI::Layer layer, float2 size,
    texture2d<half> noise, float phase, float intensity,
    float fadeStart, float fadeEnd, float lightY
) {
    constexpr sampler s(address::repeat, filter::linear);
    const float frequency = 0.28;
    const float warp = 0.22;
    float2 uv = clamp(position / max(size, float2(1.0)), 0.0, 1.0);
    float2 limit = max(size - float2(1.0), float2(0.0));
    float2 travel = float2(cos(phase), sin(phase)) * 0.12;

    // Two octaves of smooth periodic noise drive a local displacement plus a
    // partial full-region remap (less than the lab's original Bloom, which
    // produced marbled contours).
    float2 q = float2(noise.sample(s, uv * frequency + travel).rg);
    float2 r = float2(noise.sample(s, uv * (frequency * 1.6) + q * 0.32 - travel).rg);
    float2 localUV = uv + (clamp(mix(q, r, 0.42), 0.0, 1.0) - 0.5) * warp;
    float2 remapped = clamp((r - 0.5) * 1.2 + 0.5, 0.0, 1.0);
    half3 rgb = layer.sample(clamp(mix(localUV, remapped, 0.40) * size, float2(0.0), limit)).rgb;

    // A broad, slower back layer gives the field depth.
    float2 backDriver = float2(noise.sample(s, uv * (frequency * 0.5) - travel * 0.5).rg);
    float2 backUV = mix(uv, clamp((backDriver - 0.5) * 1.1 + 0.5, 0.0, 1.0), 0.7);
    half3 back = layer.sample(clamp(backUV * size, float2(0.0), limit)).rgb;
    rgb = mix(rgb, back, 0.35h);

    // Vibrance: pastel artwork (e.g. lavender) gains more saturation than
    // already-vivid art, and near-neutral art stays neutral rather than
    // being tinted. Then a soft knee keeps bright hues gold rather than
    // olive while capping highlights well below white.
    half gray = dot(rgb, half3(0.2126h, 0.7152h, 0.0722h));
    half high = max(rgb.r, max(rgb.g, rgb.b));
    half chroma = (high - min(rgb.r, min(rgb.g, rgb.b))) / max(high, 0.001h);
    half vibrance = 1.06h + 0.55h * (1.0h - chroma) * smoothstep(0.04h, 0.14h, chroma);
    rgb = max(mix(half3(gray), rgb, vibrance), half3(0.0h));
    const half cap = 0.52h;
    half peak = max(rgb.r, max(rgb.g, rgb.b));
    rgb *= min(1.0h, cap * 1.25h / (peak + cap * 0.25h));

    // Key light behind the card lifts the centre and deepens the edges.
    float2 d = (uv - float2(0.5, lightY)) * float2(1.0, 1.25);
    float light = 0.78 + 0.36 * exp(-3.2 * dot(d, d));
    float fade = 1.0 - smoothstep(fadeStart, fadeEnd, uv.y);
    float vignette = 1.0 - 0.28 * pow(abs(uv.x * 2.0 - 1.0), 1.4);
    return half4(rgb * half(light * fade * vignette * clamp(intensity, 0.0, 1.0)), 1.0h);
}
