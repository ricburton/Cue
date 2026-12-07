//
//  liquid.metal
//  CueMac
//
//  Marbled ink: three nested domain warps of fractal noise, stirred by the
//  bass, lit like a wet surface.
//

#include "../SynthShared.h"

static float liquid_noise(float2 p, float t) {
    return synth_fbm(float3(p, t), 3);
}

fragment float4 viz_liquid(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float t = u.misc.w * 0.045;
    float stir = u.flow.w * 0.22;
    float r = length(p);

    // A kick sends one ripple out through the ink.
    float2 base = p * 0.72;
    base += (p / max(r, 1e-4)) * sin(r * 22.0 - u.extra.y * 9.0) * 0.02 * u.hits.x;

    float warp = 1.3 + 1.0 * u.audio.y + 1.0 * u.flow.z;
    float2 q = float2(liquid_noise(base, t), liquid_noise(base + float2(5.2, 1.3), t));
    float2 w = float2(liquid_noise(base + warp * q + float2(1.7, 9.2), t * 1.2 + stir),
                      liquid_noise(base + warp * q + float2(8.3, 2.8), t * 1.2 + stir));
    float f = liquid_noise(base + warp * w, t * 0.8);
    float v = f * 0.5 + 0.5;

    float3 col = mix(synth_pal(pal, PAL_A), synth_pal(pal, PAL_B), saturate(v * 1.7 - 0.2));
    col = mix(col, synth_pal(pal, PAL_C), saturate(length(q) * 1.6 - 0.15));
    col = mix(col, synth_pal(pal, PAL_D), saturate(w.y * 1.5) * 0.75);
    col = mix(synth_pal(pal, PAL_BG) * 1.6, col, smoothstep(0.18, 0.72, v + 0.2 * u.audio.x));

    // Wet sheen from the surface gradient.
    float2 g = float2(dfdx(f), dfdy(f)) * u.res.y * 0.05;
    float3 n = normalize(float3(-g, 1.0));
    float spec = pow(saturate(dot(n, normalize(float3(0.35, 0.55, 0.76)))), 28.0);
    col *= 0.8 + 0.3 * n.y;
    col += synth_pal(pal, PAL_GLOW) * spec * (0.14 + 0.3 * u.audio.w + 0.3 * u.hits.x);
    col *= 0.72 + 0.3 * u.audio.x + 0.18 * u.hits.x;
    return float4(col, 1.0);
}
