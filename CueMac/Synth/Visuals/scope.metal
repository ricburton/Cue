//
//  scope.metal
//  CueMac
//
//  A phosphor oscilloscope: the waveform as a trace across the screen and as a
//  Lissajous figure, both with CRT persistence.
//

#include "../SynthShared.h"

/// The waveform with its fizz taken off, so the trace reads as a line.
static float scope_wave(constant float *sig, float x) {
    const float d = 0.006;
    return (synth_wave(sig, x - 2.0 * d) + 2.0 * synth_wave(sig, x - d) + 3.0 * synth_wave(sig, x)
            + 2.0 * synth_wave(sig, x + d) + synth_wave(sig, x + 2.0 * d)) / 9.0;
}

/// A heavier smoothing for the Lissajous figure, which should follow the body of the sound.
static float scope_body(constant float *sig, float x) {
    const float d = 0.014;
    float sum = 0.0;
    for (int i = -3; i <= 3; i++) sum += synth_wave(sig, x + float(i) * d);
    return sum / 7.0;
}

fragment float4 viz_scope(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float aspect = u.res.z;
    float gain = 0.35 + 0.65 * u.audio.x;

    // Persistence: the last frame fades, swelling very slightly like phosphor bloom.
    float3 prev = synth_feedback(feedback, (in.uv - 0.5) / 1.004 + 0.5) * float3(0.80, 0.86, 0.84);

    // Graticule.
    float3 col = synth_pal(pal, PAL_BG) * 0.8;
    float2 grid = abs(fract(p * 8.0 + 0.5) - 0.5) / 8.0;
    col += synth_pal(pal, PAL_MUTED) * 0.35 * (exp(-grid.x * u.res.y * 1.5) + exp(-grid.y * u.res.y * 1.5));

    // The trace across the lower half.
    float x = p.x / aspect + 0.5;
    float w = scope_wave(sig, x);
    float slope = (scope_wave(sig, x + 0.004) - scope_wave(sig, x - 0.004)) / 0.008 * 0.2 * gain / aspect;
    float d = abs(p.y + 0.24 - w * 0.2 * gain) / sqrt(1.0 + slope * slope);
    float trace = exp(-d * d * 50000.0) + 0.25 * exp(-d * 90.0);
    float3 beam = synth_pal(pal, PAL_C) * trace * (0.7 + 0.6 * u.hits.x);

    // Lissajous: the waveform against itself a quarter-window later.
    float2 centre = float2(0.0, 0.14);
    float size = 0.30 * gain + 0.06;
    float best = 1.0;
    // Only pixels near the figure walk its 64 segments.
    if (length(p - centre) < size * 1.6 + 0.03) {
        float2 last = centre + size * float2(scope_body(sig, 0.05), scope_body(sig, 0.21));
        for (int i = 1; i <= 64; i++) {
            float s = 0.05 + float(i) / 64.0 * 0.74;
            float2 pt = centre + size * float2(scope_body(sig, s), scope_body(sig, s + 0.16));
            best = min(best, synth_sdSegment(p, last, pt));
            last = pt;
        }
    }
    float figure = exp(-best * best * 90000.0) + 0.12 * exp(-best * 130.0);
    beam += synth_pal(pal, PAL_B) * figure * 0.7 + synth_pal(pal, PAL_GLOW) * figure * figure * 0.25;

    col = max(col, max(prev, beam));
    return float4(col, 1.0);
}
