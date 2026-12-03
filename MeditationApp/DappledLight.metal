// Sunlight through branches, for the row card falling into the now-playing bar (RowFlightView
// in MeditationApp.swift). The light is fixed to the screen, not the card: each pixel of the
// card is taken back to where it is on screen, so as the card falls and drifts it passes
// through patches of light and shade.

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float2 hash22(float2 p) {
    float n = hash21(p);
    return float2(n, hash21(p + n + 17.0));
}

static float valueNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash21(i), hash21(i + float2(1, 0)), u.x),
               mix(hash21(i + float2(0, 1)), hash21(i + float2(1, 1)), u.x), u.y);
}

// 0 in the canopy's shade, up to 1 in a sunfleck.
static float dapple(float2 p, float time) {
    // Where the canopy is open: big, soft areas of more and less light.
    float open = smoothstep(0.35, 0.75, valueNoise(p / 210.0) * 0.7 + valueNoise(p / 90.0) * 0.3);
    // Sunflecks: one per cell at most, each a soft round spot, swaying a little like leaves.
    float cell = 46.0;
    float2 g = floor(p / cell);
    float light = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float2 c = g + float2(x, y);
            float2 h = hash22(c);
            if (h.x < 0.3) continue;
            float phase = h.y * 6.2832;
            float2 sway = float2(sin(time * 1.7 + phase), cos(time * 1.3 + phase * 1.7)) * 3.5;
            float2 centre = (c + 0.15 + 0.7 * h) * cell + sway;
            float radius = mix(9.0, 24.0, hash21(c + 3.1));
            float d = length(p - centre) / radius;
            light = max(light, 1.0 - smoothstep(0.55, 1.0, d));
        }
    }
    return clamp(light * (0.35 + 0.65 * open) + 0.25 * open, 0.0, 1.0);
}

// `origin` is where the card's middle is on screen; `size` the card's own size; `scale` and
// `angle` (radians) how it's drawn; `shift` moves the whole light field (a different patch of
// canopy for each throw); `strength` 0...1.
[[ stitchable ]] half4 dappledLight(float2 position, half4 color,
                                   float2 origin, float2 size, float2 scale, float angle,
                                   float2 shift, float time, float strength) {
    if (color.a <= 0.0 || strength <= 0.0) return color;
    float2 local = (position - size * 0.5) * scale;
    float s = sin(angle), c = cos(angle);
    float2 screen = origin + float2(local.x * c - local.y * s, local.x * s + local.y * c);
    float l = dapple(screen + shift, time);
    // Dim in the shade, brighter and a touch warm in the light.
    float gain = mix(0.84, 1.2, l);
    float3 warm = float3(0.09, 0.055, 0.0) * l;
    float3 lit = float3(color.rgb) * gain + warm * float(color.a);
    float3 rgb = mix(float3(color.rgb), lit, strength);
    return half4(half3(min(rgb, float3(color.a))), color.a);
}
