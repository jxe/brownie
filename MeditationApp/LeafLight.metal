// Sunlight through leaves on the row card falling into the now-playing bar (RowFlightView in
// MeditationApp.swift). The canopy is a light mask rendered once per drop (`LeafShadows.mask`,
// white where the sun gets through), fixed to the screen like a stage light's gobo. Each
// pixel of the card is taken back to where it is on screen and lit there:
// colour × (cool sky light + warm sunlight × mask).

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// `origin`: where the card's middle is on screen; `size`: the card's own size; `scale` and
// `angle` (radians): how it's drawn there; `screen`: the mask's size in points; `sway`: how
// far the canopy has moved in the wind; `strength`: 0...1.
[[ stitchable ]] half4 leafLight(float2 position, half4 color,
                                 float2 origin, float2 size, float2 scale, float angle,
                                 float2 screen, float2 sway, texture2d<half> mask, float strength) {
    if (color.a <= 0.0h || strength <= 0.0) return color;
    float2 local = (position - size * 0.5) * scale;
    float s = sin(angle), c = cos(angle);
    float2 at = origin + float2(local.x * c - local.y * s, local.x * s + local.y * c) - sway;
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    float sun = float(mask.sample(linear, at / screen).r);
    // Shade gets only the sky: cool and much dimmer. Full sun: brighter than the card's own
    // colour, warm, so sunflecks glow.
    float3 sky = float3(0.42, 0.48, 0.64);
    float3 full = float3(1.22, 1.14, 0.98);
    float3 light = mix(float3(1.0), mix(sky, full, sun), strength);
    float3 rgb = min(float3(color.rgb) * light, float3(color.a));
    return half4(half3(rgb), color.a);
}
