#include <metal_stdlib>
using namespace metal;

// SwiftUI ShapeStyle shader: destination position followed by explicit arguments.
// No source layer, image texture, or offscreen blur is required.
[[ stitchable ]] half4 scanStashArtworkAtmosphere(
    float2 position, float2 size, float phase,
    half4 a, half4 b, half4 c, float wa, float wb, float wc, float intensity, float warp
) {
    float2 uv = clamp(position / max(size, float2(1.0)), 0.0, 1.0);
    float2 p = uv * float2(clamp(size.x / max(size.y, 1.0), 0.4, 2.5), 1.0);
    float2 q = float2(sin(p.x * 5.1 + cos(p.y * 4.0 + phase)),
                      cos(p.y * 4.7 + sin(p.x * 3.0 - phase)));
    float2 r = p + warp * q;
    float u = 0.5 + 0.5 * sin(r.x * 5.2 + r.y * 3.4 + phase);
    float v = 0.5 + 0.5 * cos(r.y * 5.3 - r.x * 3.0 - phase);
    // Reweight the spatial field by observed artwork coverage; zero-weight
    // slots must never introduce a phantom color. Shader colors are in the
    // SwiftUI destination color space (normally extended sRGB).
    float3 w = float3(max(0.08, 1.0 - u) * wa,
                      max(0.08, u) * wb, max(0.08, v) * wc);
    w /= max(0.0001, w.x + w.y + w.z);
    half3 rgb = a.rgb * half(w.x) + b.rgb * half(w.y) + c.rgb * half(w.z);
    // Keep the financial surface black; the effect occupies the hero region.
    float fade = 1.0 - smoothstep(0.30, 0.92, uv.y);
    float vignette = 1.0 - 0.30 * abs(uv.x * 2.0 - 1.0);
    return half4(rgb * half(fade * vignette * clamp(intensity, 0.0, 1.0)), 1.0h);
}


/*
Inspired by Apple's WWDC26 "Compose advanced graphics effects with SwiftUI"
backgroundWarp sample; adapted to bounded offsets and periodic phase.
Copyright © 2026 Apple Inc.
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so, subject to the following conditions:
The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.
THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
*/
#include <SwiftUI/SwiftUI.h>

[[ stitchable ]] half4 scanStashImageAtmosphere(
    float2 position, SwiftUI::Layer layer, float2 size,
    texture2d<half> noise, float phase, float intensity, float warp
) {
    constexpr sampler s(address::repeat, filter::linear);
    float2 uv = clamp(position / max(size, float2(1.0)), 0.0, 1.0);
    // Circular time coordinates ensure no jump when phase wraps at 2*pi.
    float2 travel = float2(cos(phase), sin(phase)) * 0.15;
    float2 q = float2(noise.sample(s, uv * 0.7 + travel).rg);
    float2 r = float2(noise.sample(s, uv * 1.4 + q * 1.8 - travel).rg);
    // Per-axis displacement <= warp * size / 2. Clamp to layer bounds.
    float2 source = clamp(position + (r - 0.5) * clamp(warp, 0.0, 0.5) * size,
                          float2(0.0), max(size - float2(1.0), float2(0.0)));
    half4 sampledColor = layer.sample(source);
    // Keep the sample opaque on black, with darkened highlights and a
    // shared fade/vignette; input is already a small blurred derivative.
    half3 rgb = sampledColor.rgb;
    half peak = max(rgb.r, max(rgb.g, rgb.b));
    rgb *= min(1.0h, 0.48h / max(peak, 0.001h));
    float fade = 1.0 - smoothstep(0.30, 0.92, uv.y);
    float vignette = 1.0 - 0.30 * abs(uv.x * 2.0 - 1.0);
    return half4(rgb * half(fade * vignette * clamp(intensity, 0.0, 1.0)), 1.0h);
}
