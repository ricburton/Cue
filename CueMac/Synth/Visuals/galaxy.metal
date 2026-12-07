//
//  galaxy.metal
//  CueMac
//
//  A spiral disc of 120,000 stars turning faster near its core; bass makes it
//  breathe and a drop throws it outward. (Simulation in SynthCore.metal.)
//

#include "../SynthShared.h"

fragment float4 viz_galaxy(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float3 points = particles.sample(synthLinear, in.uv).rgb;
    float3 light = points / (1.0 + 0.7 * synth_luma(points)) * (1.4 + 0.6 * u.hits.x);
    float3 prev = synth_feedback(feedback, in.uv);
    float3 col = max(prev * 0.80, light) + light * 0.15;

    // Background stars and a faint halo around the core.
    float2 cell = floor(in.uv * u.res.xy / 3.0);
    float star = step(0.997, synth_hash21(cell)) * (0.3 + 0.5 * synth_hash21(cell + 3.0));
    float3 ground = synth_pal(pal, PAL_BG) * 0.6 + synth_pal(pal, PAL_LIGHT) * star * 0.5;
    ground += synth_pal(pal, PAL_B) * exp(-length(p * float2(0.8, 2.0)) * 5.0) * (0.10 + 0.25 * u.audio.y);
    return float4(max(col, ground), 1.0);
}
