//
//  aurora.metal
//  CueMac
//
//  Curtains of light over a dark ridge: each curtain follows one part of the
//  spectrum, sharp along its lower edge and fading upward in rays.
//

#include "../SynthShared.h"

fragment float4 viz_aurora(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float t = u.misc.w * 0.09;

    float3 col = mix(synth_pal(pal, PAL_BG) * 1.3, synth_pal(pal, PAL_BG) * 0.35, saturate(p.y + 0.6));
    // Stars that twinkle with the highs.
    float2 cell = floor(in.uv * u.res.xy / 3.0);
    float star = step(0.9965, synth_hash21(cell));
    col += synth_pal(pal, PAL_LIGHT) * star * (0.25 + 0.6 * synth_hash21(cell + 7.0) * (0.5 + u.audio.w)) * saturate(p.y * 2.0 + 0.9);

    for (int i = 0; i < 5; i++) {
        float fi = float(i);
        float x = p.x * (0.85 + 0.22 * fi) + fi * 3.1;
        float base = -0.20 + 0.075 * fi
            + 0.11 * synth_snoise(float3(x * 0.8, fi * 2.0, t * 0.55))
            + 0.035 * synth_snoise(float3(x * 2.6, fi, t * 1.1));
        float band = synth_spectrum(sig, 0.06 + 0.17 * fi);
        float h = p.y - base;
        float height = 0.16 + 0.30 * band + 0.10 * u.audio.x;
        float rays = 0.5 + 0.5 * synth_snoise(float3(x * 8.0 + synth_snoise(float3(x * 1.8, t, fi)) * 1.6, fi * 5.0, t * 0.7));
        float body = smoothstep(-0.008, 0.012, h) * exp(-max(h, 0.0) / height * 2.4);
        float3 tint = mix(synth_ramp(pal, 0.12 + 0.19 * fi + t * 0.04), synth_pal(pal, PAL_D), saturate(h / height) * 0.7);
        col += tint * body * (0.35 + 0.65 * rays) * (0.22 + 0.75 * band + 0.25 * u.hits.x * (i == 0 ? 1.0 : 0.3));
    }

    // A ridge in silhouette, with the faintest reflection of the sky on its snow.
    float ridge = -0.36 + 0.05 * synth_snoise(float3(p.x * 1.6, 3.0, 0.0)) + 0.02 * synth_snoise(float3(p.x * 6.0, 9.0, 0.0));
    col = mix(col, synth_pal(pal, PAL_BG) * 0.25 + col * 0.04, smoothstep(0.004, -0.004, p.y - ridge));
    return float4(col, 1.0);
}
