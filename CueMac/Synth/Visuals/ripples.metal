//
//  ripples.metal
//  CueMac
//
//  Still water at dusk: every beat drops a ring into it (or, in music without
//  drums, a slow rain), and the rings cross and bend the light.
//

#include "../SynthShared.h"

static float ripples_height(float2 p, constant SynthUniforms &u) {
    float interval = u.tone.y > 0.35 ? 60.0 / max(u.beat.w, 60.0) : 2.1;
    float burst = u.hist.w;
    float h = 0.0;
    for (int i = 0; i < 9; i++) {
        float fi = float(i);
        float age = u.extra.y + fi * interval;
        float2 seed = synth_hash22(float2(burst - fi, 3.7));
        float2 centre = (seed - 0.5) * float2(u.res.z * 0.8, 0.7);
        float r = length(p - centre);
        float front = age * 0.30;
        float envelope = exp(-age * 0.55) * exp(-pow((r - front) * 7.0, 2.0)) * smoothstep(0.0, 0.08, age);
        h += sin((r - front) * 70.0) * envelope;
    }
    // A slow swell under everything, stronger when the music is louder.
    h += synth_snoise(float3(p * 1.6, u.misc.w * 0.12)) * (0.12 + 0.3 * u.audio.y);
    return h;
}

fragment float4 viz_ripples(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    const float e = 0.004;
    float h = ripples_height(p, u);
    float2 grad = float2(ripples_height(p + float2(e, 0.0), u) - h, ripples_height(p + float2(0.0, e), u) - h) / e;
    float3 n = normalize(float3(-grad * 0.035, 1.0));

    // The sky the water reflects: ground → colours → a bright band near the top.
    float sky = saturate(p.y + 0.5 + n.y * 1.4 + n.x * 0.4);
    float3 col = mix(synth_pal(pal, PAL_BG) * 1.2, synth_pal(pal, PAL_A), smoothstep(0.1, 0.6, sky));
    col = mix(col, synth_pal(pal, PAL_B), smoothstep(0.45, 0.85, sky) * 0.8);
    col = mix(col, synth_pal(pal, PAL_C), smoothstep(0.75, 1.0, sky) * 0.7);
    col *= 0.55 + 0.35 * u.audio.x;

    float3 light = normalize(float3(0.3, 0.55, 0.78));
    float spec = pow(saturate(dot(n, light)), 90.0);
    col += synth_pal(pal, PAL_GLOW) * spec * (0.8 + 0.8 * u.hits.x);
    col += synth_pal(pal, PAL_D) * pow(saturate(abs(h)), 2.0) * 0.18;
    return float4(col, 1.0);
}
