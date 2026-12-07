//
//  radial.metal
//  CueMac
//
//  Sunburst: the spectrum wrapped around a disc, each frame pushed outward so
//  the bars leave rings behind them.
//

#include "../SynthShared.h"

fragment float4 viz_radial(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float t = u.misc.w;
    float r = length(p);
    float a = atan2(p.y, p.x);
    float kick = u.hits.x;

    // Echo: last frame, pushed outward and slowly turned.
    float2 q = synth_rot(0.004 + 0.006 * u.audio.z) * p * (1.0 - 0.016 - 0.022 * kick - 0.03 * u.flow.z);
    float3 prev = synth_feedback(feedback, synth_uv(q, u)) * 0.945;

    float disc = 0.13 + 0.03 * u.audio.y + 0.02 * kick;
    const float bars = 96.0;
    float x = fract(a / SYNTH_TAU + 0.75 + t * 0.004);
    float index = floor(x * bars), f = fract(x * bars);
    float band = abs(index / bars * 2.0 - 1.0);          // lows at the top and bottom, mirrored
    float value = synth_spectrum(sig, band * 0.92);
    float len = 0.012 + 0.27 * value * value;
    float along = (r - disc) / len;
    float bar = smoothstep(0.12, 0.24, f) * smoothstep(0.88, 0.76, f) * step(0.0, along) * smoothstep(1.0, 0.92, along);
    float3 tint = mix(synth_ramp(pal, band * 0.75 + t * 0.01), synth_pal(pal, PAL_GLOW), saturate(along) * value * 0.6);
    float3 col = max(prev, tint * bar * (0.45 + 0.6 * value));

    // The disc: a dark sun with the waveform drawn inside it.
    float inside = smoothstep(disc - 0.004, disc - 0.010, r);
    float wave = synth_wave(sig, abs(a) / SYNTH_PI);
    float trace = exp(-pow((r - disc * 0.62 - wave * 0.03) * 220.0, 2.0));
    float3 core = synth_pal(pal, PAL_BG) * 0.6 + synth_pal(pal, PAL_D) * trace * (0.5 + u.audio.x)
                + synth_ramp(pal, t * 0.02) * exp(-r * r * 220.0) * (0.15 + 0.9 * kick);
    col = mix(col, core, inside);
    col += synth_pal(pal, PAL_GLOW) * exp(-abs(r - disc) * 260.0) * (0.25 + 0.6 * kick);
    return float4(max(col, synth_pal(pal, PAL_BG) * 0.6), 1.0);
}
