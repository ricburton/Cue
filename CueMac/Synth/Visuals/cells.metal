//
//  cells.metal
//  CueMac
//
//  Stained glass: every pane belongs to one frequency and lights when it sounds.
//

#include "../SynthShared.h"

fragment float4 viz_cells(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float t = u.misc.w * 0.25;
    float2 g = p * 4.6 + float2(t * 0.06, 0.0);
    float2 base = floor(g), f = fract(g);

    float2 nearest = float2(0.0), nearestCell = float2(0.0);
    float d1 = 8.0;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            float2 offset = float2(float(i), float(j));
            float2 h = synth_hash22(base + offset);
            float2 point = offset + 0.5 + 0.36 * sin(t + SYNTH_TAU * h);
            float d = dot(point - f, point - f);
            if (d < d1) { d1 = d; nearest = point - f; nearestCell = base + offset; }
        }
    }
    // Distance to the nearest pane border (the lead).
    float border = 8.0;
    for (int j = -2; j <= 2; j++) {
        for (int i = -2; i <= 2; i++) {
            float2 offset = float2(float(i), float(j));
            float2 cell = base + offset;
            float2 h = synth_hash22(cell);
            float2 point = offset + 0.5 + 0.36 * sin(t + SYNTH_TAU * h) - f;
            if (dot(point - nearest, point - nearest) > 1e-4) {
                border = min(border, dot(0.5 * (nearest + point), normalize(point - nearest)));
            }
        }
    }

    float id = synth_hash21(nearestCell + 11.0);
    float level = synth_spectrum(sig, id * 0.92);
    float3 glass = synth_ramp(pal, id * 1.7 + floor(id * 4.0) * 0.25);
    // Light behind the window: a slow sun plus each pane's own frequency.
    float2 sun = float2(0.45 * sin(u.misc.w * 0.05), 0.2 * cos(u.misc.w * 0.07));
    float back = 0.5 + 0.6 * exp(-length(p - sun) * 1.6);
    float grain = 0.85 + 0.15 * synth_noise(g * 9.0 + id * 40.0);
    float3 col = glass * (0.26 + 1.25 * pow(level, 1.5) + 0.3 * u.hits.x * id) * back * grain;
    col += synth_pal(pal, PAL_GLOW) * pow(level, 4.0) * 0.25 * back;
    col *= 0.8 + 0.3 * smoothstep(0.5, 0.0, sqrt(d1));   // each pane a little brighter in its centre
    // Lead lines, with a thin bright bevel beside them.
    float lead = smoothstep(0.025, 0.045, border);
    col = mix(synth_pal(pal, PAL_BG) * 0.25, col, lead);
    col += synth_pal(pal, PAL_LIGHT) * 0.06 * synth_bump(border, 0.06, 0.012) * level;
    return float4(col, 1.0);
}
