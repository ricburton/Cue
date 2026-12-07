//
//  fireworks.metal
//  CueMac
//
//  A shell bursts on every kick over dark water; a drop sets them all off.
//  (Simulation in SynthCore.metal; this pass adds smoke trails and the reflection.)
//

#include "../SynthShared.h"

static float3 fireworks_light(texture2d<float> particles, float2 uv) {
    float3 points = particles.sample(synthBorder, uv).rgb;
    return points / (1.0 + synth_luma(points)) * 1.4;
}

fragment float4 viz_fireworks(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    const float water = -0.30;

    // Night sky with a little warmth near the horizon, lit up by the level.
    float3 sky = mix(synth_pal(pal, PAL_BG) * 0.5, synth_pal(pal, PAL_BG) * 1.5 + synth_pal(pal, PAL_A) * 0.10 * (0.3 + u.audio.x),
                     exp(-max(p.y - water, 0.0) * 3.0));
    float3 col;
    if (p.y > water) {
        // Sparks leave smoke that sinks slowly.
        float3 prev = synth_feedback(feedback, in.uv - float2(0.0, 0.0012));
        float3 light = fireworks_light(particles, in.uv);
        col = max(prev * 0.925, light) + light * 0.2;
        col = max(col, sky);
    } else {
        // The water mirrors the sky, broken up by ripples.
        float depth = water - p.y;
        float ripple = sin(depth * 180.0 + u.time.x * 2.0) * 0.004 + synth_noise(float2(p.x * 30.0, depth * 90.0 - u.time.x)) * 0.006;
        float2 mirrored = synth_uv(float2(p.x + ripple * (1.0 + depth * 8.0), water + depth * 1.6), u);
        float3 light = fireworks_light(particles, mirrored) + synth_feedback(feedback, mirrored) * 0.35;
        col = synth_pal(pal, PAL_BG) * 0.45 + light * 0.42 * exp(-depth * 3.0);
    }
    col += synth_pal(pal, PAL_MUTED) * 0.35 * exp(-abs(p.y - water) * 500.0);
    return float4(col, 1.0);
}
