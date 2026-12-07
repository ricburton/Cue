//
//  nebula.metal
//  CueMac
//
//  Feedback clouds: the previous frame flows outward through a slow swirl
//  while the waveform, drawn as a ring, keeps feeding it light.
//

#include "../SynthShared.h"

fragment float4 viz_nebula(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float t = u.misc.w;
    float r = length(p);
    float a = atan2(p.y, p.x);
    float kick = u.hits.x;

    // Advect the previous frame: outward zoom, a little rotation, curl-noise swirl.
    float zoom = 1.0 - (0.008 + 0.022 * kick + 0.010 * u.audio.y + 0.018 * u.flow.z);
    float spin = 0.004 * sin(t * 0.17) + 0.010 * (u.audio.z - 0.3);
    float2 q = synth_rot(spin) * p * zoom;
    q += synth_curl(p * 1.7 + float2(0.0, t * 0.04), t * 0.08) * 0.0032 * (0.5 + u.audio.x);
    float3 prev = synth_feedback(feedback, synth_uv(q, u));
    float lum = synth_luma(prev);
    // What's already glowing drifts through the palette as it travels.
    prev = mix(prev, synth_ramp(pal, lum * 0.5 + r * 0.45 - t * 0.02) * min(lum, 0.9), 0.05);
    prev *= 0.968 - 0.03 * u.tone.w;

    // The waveform as a ring (mirrored so it closes without a seam).
    float wave = synth_wave(sig, abs(a) / SYNTH_PI);
    float radius = 0.13 + 0.05 * u.audio.y + 0.025 * kick;
    float d = abs(r - radius - wave * (0.02 + 0.07 * u.audio.x));
    float ring = exp(-d * d * 14000.0) + 0.18 * exp(-d * 40.0);
    float3 ringColor = synth_ramp(pal, a / SYNTH_TAU + t * 0.03);
    // The ring only adds light where the cloud isn't already bright, so loud passages don't burn out.
    float gain = (0.08 + 0.22 * u.audio.x + 0.28 * kick) * (1.0 - smoothstep(0.35, 0.95, lum));
    float3 col = prev + ringColor * ring * gain;

    // Hats throw sparks around the ring; the core flares on the kick.
    float spark = step(0.985, synth_hash21(floor(float2(a * 40.0, t * 9.0)))) * u.hits.z;
    col += synth_pal(pal, PAL_GLOW) * spark * exp(-abs(r - radius - 0.04) * 30.0) * 0.6;
    col += synth_pal(pal, PAL_GLOW) * exp(-r * r * 220.0) * (0.01 + 0.10 * kick + 0.12 * u.flow.z);

    col = max(col, synth_pal(pal, PAL_BG) * 0.7);
    return float4(col, 1.0);
}
