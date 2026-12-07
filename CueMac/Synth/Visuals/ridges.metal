//
//  ridges.metal
//  CueMac
//
//  Ridgelines: the last eight seconds of spectrum as stacked mountain lines,
//  each new line born at the front and walking back, hiding what's behind it.
//

#include "../SynthShared.h"

fragment float4 viz_ridges(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float aspect = u.res.z;
    float px = u.res.w;
    const int ridges = 46;
    const float step = 5.0;                         // history rows between ridges
    float scroll = fmod(u.hist.y, step) + u.hist.x; // rows since the newest ridge was born

    float3 ground = synth_pal(pal, PAL_BG) * 0.75;
    float3 col = ground;
    float halfWidth = min(aspect * 0.40, 0.66);

    for (int j = 0; j < ridges; j++) {
        float age = float(j) * step + scroll;           // in history rows
        float depth = age / (float(ridges) * step);     // 0 front … 1 back
        float persp = 1.0 / (1.0 + depth * 0.9);
        float y0 = -0.36 + 0.70 * (1.0 - persp) / (1.0 - 1.0 / 1.9);
        float x = p.x / (halfWidth * (0.55 + 0.45 * persp) * 1.25);
        // Lows in the middle, highs toward the edges; flat shoulders outside the plot.
        float env = pow(saturate(1.0 - x * x), 1.6);
        float level = synth_history(history, u, min(abs(x), 1.0) * 0.92, age);
        level = level * level * (3.0 - 2.0 * level);
        float born = smoothstep(0.0, step, age);        // the newest ridge rises out of the baseline
        float h = level * env * born * (0.05 + 0.20 * persp);
        float y = y0 + h;
        float width = (1.1 + 1.6 * persp) * px;
        float below = y - p.y;                          // > 0: under this ridge's line
        if (below > -width) {
            float line = saturate(1.0 - abs(below) / width);
            float fade = smoothstep(1.0, 0.75, depth) * (abs(x) < 1.0 ? 1.0 : 0.35);
            float3 lineColor = mix(synth_ramp(pal, depth * 0.9 + u.time.x * 0.01), synth_pal(pal, PAL_LIGHT),
                                   0.25 + 0.75 * saturate(level * 1.4 - depth * 0.6));
            lineColor *= fade * (0.55 + 0.45 * persp) * (1.0 + 1.5 * u.hits.x * (1.0 - depth) * (1.0 - depth));
            // Under the line the ridge is solid ground, so it hides everything behind.
            float3 body = ground * (0.5 + 0.5 * depth) + lineColor * 0.10 * exp(-below * 40.0);
            col = mix(body, lineColor, line);
            break;
        }
    }
    return float4(col, 1.0);
}
