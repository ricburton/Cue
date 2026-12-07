//
//  silk.metal
//  CueMac
//
//  Slow folds of coloured silk, lit from one side. Made for quiet music: it
//  breathes with the level and barely notices a beat.
//

#include "../SynthShared.h"

static float silk_fold(float2 p, float t, float swell) {
    float2 q = p * 0.9;
    q += (0.30 + 0.25 * swell) * float2(synth_snoise(float3(q * 0.7, t)), synth_snoise(float3(q * 0.7 + 9.0, t)));
    float a = synth_snoise(float3(q * float2(0.8, 2.0), t * 0.8));
    float b = synth_snoise(float3(q * float2(1.3, 3.1) + a * 0.7, t * 0.6 + 4.0));
    return a * 0.62 + b * 0.38;
}

fragment float4 viz_silk(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float t = u.misc.w * 0.05;
    float swell = u.audio.y * 0.6 + u.audio.x * 0.4;
    const float e = 0.006;
    float fold = silk_fold(p, t, swell);
    float2 grad = float2(silk_fold(p + float2(e, 0.0), t, swell) - fold, silk_fold(p + float2(0.0, e), t, swell) - fold) / e;
    float3 n = normalize(float3(-grad * 0.22, 1.0));

    float3 col = mix(synth_pal(pal, PAL_A), synth_pal(pal, PAL_B), smoothstep(-0.7, 0.1, fold));
    col = mix(col, synth_pal(pal, PAL_C), smoothstep(-0.1, 0.7, fold + 0.25 * sin(p.x * 1.7 + t * 2.0)));
    col = mix(col, synth_pal(pal, PAL_D), smoothstep(0.45, 0.95, fold) * 0.7);

    float3 light = normalize(float3(-0.45, 0.5, 0.75));
    float diff = saturate(dot(n, light));
    float sheen = pow(saturate(dot(n, normalize(light + float3(0.0, 0.0, 1.0)))), 22.0);
    col = col * (0.30 + 0.85 * diff) + synth_pal(pal, PAL_GLOW) * sheen * (0.22 + 0.3 * u.audio.w);
    col *= 0.72 + 0.35 * u.audio.x + 0.08 * u.hits.x;
    return float4(col, 1.0);
}
