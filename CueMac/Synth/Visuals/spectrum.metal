//
//  spectrum.metal
//  CueMac
//
//  A classic done properly: LED bars with falling peak caps over a mirror floor.
//

#include "../SynthShared.h"

fragment float4 viz_spectrum(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float aspect = u.res.z;
    const float bars = 44.0;
    const float segments = 30.0;
    float width = aspect * 0.86;
    float floorY = -0.2;
    float barHeight = 0.56;

    float3 ground = synth_pal(pal, PAL_BG);
    float3 col = ground * (0.6 + 0.5 * exp(-abs(p.y - floorY) * 5.0) * (0.4 + u.audio.y));

    float x = (p.x + width * 0.5) / width;
    if (x > 0.0 && x < 1.0) {
        float index = floor(x * bars);
        float within = fract(x * bars);
        float band = (index + 0.5) / bars;
        float value = synth_spectrum(sig, band * 0.94);
        // Peak caps: the highest recent level, falling at a steady rate.
        float peak = 0.0;
        for (int k = 0; k < 20; k++) {
            float age = float(k) * 2.0;
            peak = max(peak, synth_history(history, u, band * 0.94, age) - age * 0.011);
        }
        bool mirror = p.y < floorY;
        float y = mirror ? (floorY - p.y) * 1.9 : p.y - floorY;
        float h = y / barHeight;
        if (h < 1.02) {
            float segment = floor(h * segments);
            float segY = fract(h * segments);
            float level = (segment + 0.5) / segments;
            float gap = smoothstep(0.10, 0.16, within) * smoothstep(0.90, 0.84, within) * smoothstep(0.16, 0.26, segY);
            float3 led = level < 0.5 ? mix(synth_pal(pal, PAL_A), synth_pal(pal, PAL_B), level * 2.0)
                                     : mix(synth_pal(pal, PAL_C), synth_pal(pal, PAL_D), level * 2.0 - 1.0);
            led = mix(synth_pal(pal, PAL_B), led, smoothstep(0.0, 0.25, level) );
            float lit = step(level, value);
            float cap = step(abs(segment - floor(min(peak, 0.999) * segments)), 0.5) * step(0.02, peak);
            float3 cell = led * (0.07 + 1.25 * lit) + synth_pal(pal, PAL_GLOW) * cap * 1.3;
            cell *= gap;
            if (mirror) cell *= 0.30 * exp(-y * 4.5);
            col = max(col, cell);
        }
    }
    // A hairline floor.
    col += synth_pal(pal, PAL_MUTED) * 0.5 * exp(-abs(p.y - floorY) * 900.0) * step(abs(p.x), width * 0.5);
    return float4(col, 1.0);
}
