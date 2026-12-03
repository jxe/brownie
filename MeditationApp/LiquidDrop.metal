// The liquid row drop's look (see `LiquidRowDrop` in MeditationApp.swift): a handful of shapes
// (the melting row, the droplets, the pool in the bar) whose distance fields are blended with
// a smooth minimum, so they run together and pull apart like one liquid, with crisp,
// antialiased edges and a little gloss along the top of every surface.

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The data, in points, in the layer's coordinates:
//  0... 4  the row: centre x, y, half width, half height, corner radius
//  5... 8  the pool: left, top, right, bottom
//  9...11  the pool's slosh: amplitude, spatial frequency, phase
// 12       blend radius
// 13       gloss, 0...1
// 14       the pool's corner radius
// then 5 per droplet: x, y, radius, and the trailing stretch (dx, dy)
constant int kHeader = 15;

static float sdRoundBox(float2 p, float2 c, float2 h, float r) {
    float2 q = abs(p - c) - h + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

static float sdCapsule(float2 p, float2 a, float2 b, float r) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-4), 0.0, 1.0);
    return length(pa - ba * h) - r;
}

static float smin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}

static float field(float2 p, device const float *d, int n) {
    float k = d[12];
    float f = 1e5;
    if (d[2] > 0.5 && d[3] > 0.5) {
        f = sdRoundBox(p, float2(d[0], d[1]), float2(d[2], d[3]), min(d[4], min(d[2], d[3])));
    }
    float left = d[5], top = d[6], right = d[7], bottom = d[8];
    if (right - left > 0.5) {
        float surface = top + d[9] * sin(p.x * d[10] + d[11]);
        float2 c = float2((left + right) * 0.5, (surface + bottom) * 0.5);
        float2 h = float2((right - left) * 0.5, (bottom - surface) * 0.5);
        f = smin(f, sdRoundBox(p, c, h, min(d[14], min(h.x, h.y))), k);
    }
    for (int i = kHeader; i + 4 < n; i += 5) {
        float r = d[i + 2];
        if (r < 0.3) continue;
        float2 a = float2(d[i], d[i + 1]);
        f = smin(f, sdCapsule(p, a, a - float2(d[i + 3], d[i + 4]), r), k);
    }
    return f;
}

[[ stitchable ]] half4 liquidDrop(float2 position, half4 current, device const float *d, int n, half4 tint) {
    float f = field(position, d, n);
    float coverage = clamp(0.5 - f, 0.0, 1.0);
    if (coverage <= 0.0) return half4(0.0);
    float3 color = float3(tint.rgb);
    float gloss = d[13];
    if (gloss > 0.0 && f > -10.0) {
        // The surface's outward normal, from the field's slope.
        float e = 1.0;
        float2 g = float2(field(position + float2(e, 0), d, n) - field(position - float2(e, 0), d, n),
                          field(position + float2(0, e), d, n) - field(position - float2(0, e), d, n));
        float2 normal = g / max(length(g), 1e-4);
        float rim = exp(f / 3.5);
        // Light from above and a little to the left catches the top edges; the undersides
        // are a shade darker.
        float lit = max(0.0, dot(normal, normalize(float2(-0.35, -1.0))));
        float under = max(0.0, dot(normal, float2(0.0, 1.0)));
        color = mix(color, float3(1.0), 0.45 * gloss * rim * lit * lit);
        color *= 1.0 - 0.12 * gloss * rim * under;
    }
    float a = coverage * float(tint.a);
    return half4(half3(color * a), half(a));
}
