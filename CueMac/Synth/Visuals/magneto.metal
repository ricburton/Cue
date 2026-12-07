//
//  magneto.metal
//  CueMac
//
//  Magnetosphere: 120,000 particles orbit four wandering charges. Bass adds
//  mass, a kick flips the charge so the cloud bursts and falls back in.
//  (Simulation in SynthCore.metal; this pass adds the trails.)
//

#include "../SynthShared.h"

fragment float4 viz_magneto(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float3 points = particles.sample(synthLinear, in.uv).rgb;
    // Compress by luminance so dense cores stay coloured instead of burning to white.
    float3 glow = points / (1.0 + synth_luma(points)) * (1.25 + 0.7 * u.hits.x);

    // Trails drift slightly outward and fade.
    float2 q = p * (1.0 - 0.003 - 0.008 * u.hits.x);
    float3 prev = synth_feedback(feedback, synth_uv(q, u));
    float3 col = max(prev * (0.93 - 0.05 * u.tone.w), glow) + glow * 0.2;

    float3 ground = synth_pal(pal, PAL_BG) * (0.55 + 0.6 * exp(-dot(p, p) * 2.5));
    return float4(max(col, ground), 1.0);
}
