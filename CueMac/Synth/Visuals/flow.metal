//
//  flow.metal
//  CueMac
//
//  Particles combed through a drifting curl-noise field; long trails make the
//  currents visible. (Simulation in SynthCore.metal.)
//

#include "../SynthShared.h"

fragment float4 viz_flow(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float3 points = particles.sample(synthLinear, in.uv).rgb;
    float3 glow = synth_glow(points * (1.1 + 1.4 * u.hits.x));
    float3 prev = synth_feedback(feedback, in.uv);
    float3 col = max(prev * (0.962 - 0.06 * u.tone.w), glow) + glow * 0.12;
    float3 ground = synth_pal(pal, PAL_BG) * (0.6 + 0.3 * synth_noise(p * 2.0 + u.misc.w * 0.05));
    return float4(max(col, ground), 1.0);
}
