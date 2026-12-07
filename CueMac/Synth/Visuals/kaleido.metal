//
//  kaleido.metal
//  CueMac
//
//  A mandala: a few shapes driven by the spectrum, mirrored into a wheel and
//  fed back into itself so every move leaves a spiral behind.
//

#include "../SynthShared.h"

fragment float4 viz_kaleido(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float t = u.misc.w;
    float r = length(p);
    float a = atan2(p.y, p.x);
    float kick = u.hits.x;

    // The whole image turns and breathes outward; symmetry survives because both are about the centre.
    float2 q = synth_rot(0.008 + 0.02 * (u.audio.z - 0.3)) * p * (1.0 - 0.014 - 0.03 * kick - 0.04 * u.flow.z);
    float3 prev = synth_feedback(feedback, synth_uv(q, u));
    float lum = synth_luma(prev);
    prev = mix(prev, synth_ramp(pal, lum * 0.4 + r * 0.8 - t * 0.03) * lum * 1.05, 0.06) * 0.945;

    // Fold the plane into a wedge.
    float folds = 6.0 + 2.0 * floor(u.misc.y * 3.99);
    float wedge = SYNTH_TAU / folds;
    float fa = abs(fmod(a + SYNTH_TAU + t * 0.05, wedge) - wedge * 0.5);
    float2 f = r * float2(cos(fa), sin(fa));

    float3 add = float3(0.0);
    float px = u.res.w * 1.5;
    for (int i = 0; i < 6; i++) {
        float fi = float(i);
        float level = synth_spectrum(sig, 0.04 + fi * 0.15);
        float2 c = float2(0.11 + 0.07 * fi + 0.025 * sin(t * 0.6 + fi * 1.7), 0.012 + 0.03 * (0.5 + 0.5 * sin(t * 0.9 + fi * 2.3)));
        float d = length(f - c) - (0.004 + 0.028 * level);
        float shape = synth_fill_px(d, px) + 0.35 * exp(-max(d, 0.0) * 70.0);
        add += synth_ramp(pal, fi * 0.17 + t * 0.02) * shape * (0.16 + 0.5 * level);
    }
    // A waveform spoke along each mirror line.
    float spoke = exp(-pow((f.y - 0.004 - 0.02 * synth_wave(sig, saturate(f.x * 1.6))) * 380.0, 2.0)) * smoothstep(0.03, 0.08, f.x);
    add += synth_pal(pal, PAL_D) * spoke * (0.08 + 0.2 * u.audio.x) * smoothstep(0.55, 0.3, f.x);

    float3 col = max(prev, add * (1.0 - smoothstep(0.8, 1.6, lum))) + add * 0.1;
    col += synth_pal(pal, PAL_GLOW) * exp(-r * r * 1200.0) * (0.05 + 0.3 * kick);
    return float4(max(col, synth_pal(pal, PAL_BG) * 0.6), 1.0);
}
