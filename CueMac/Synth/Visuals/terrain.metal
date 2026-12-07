//
//  terrain.metal
//  CueMac
//
//  Flying over a landscape made of the spectrum: each new moment of sound
//  rises at the horizon and rolls toward you as dark hills traced in contour
//  light, lows along the valley floor, highs out on the flanks.
//

#include "../SynthShared.h"

static float terrain_height(texture2d<float> history, constant SynthUniforms &u, float2 xz) {
    const float reach = 7.0;
    float band = min(abs(xz.x) / 2.2, 1.0) * 0.86;
    float age = saturate(1.0 - xz.y / reach) * 210.0;
    // Three taps across neighbouring bands so the ridges are hills, not spikes.
    float level = synth_history(history, u, band, age) * 0.5
                + synth_history(history, u, band + 0.035, age + 2.0) * 0.25
                + synth_history(history, u, max(band - 0.035, 0.0), age + 2.0) * 0.25;
    float valley = smoothstep(0.05, 0.75, abs(xz.x));
    float rolling = 0.035 * (synth_snoise(float3(xz.x * 0.9, xz.y * 0.9 + u.hist.y * 0.0, 2.0)) + 1.0);
    return (level * level * 0.50 + rolling) * (0.25 + 0.75 * valley);
}

fragment float4 viz_terrain(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float t = u.misc.w;
    float3 ro = float3(0.10 * sin(t * 0.21), 0.36 + 0.03 * sin(t * 0.33), 0.0);
    float3 rd = normalize(float3(p.x, p.y - 0.11, 0.95));

    // Sky: dark, warming toward the horizon, with a soft sun that takes the kick.
    float horizon = exp(-abs(rd.y) * 7.0);
    float3 sky = synth_pal(pal, PAL_BG) * 0.7 + (synth_pal(pal, PAL_A) * 0.55 + synth_pal(pal, PAL_B) * 0.35) * horizon * (0.45 + 0.55 * u.audio.x);
    float sun = length(float2(rd.x, (rd.y - 0.05) * 1.3));
    sky += mix(synth_pal(pal, PAL_C), synth_pal(pal, PAL_GLOW), 0.5) * (exp(-sun * sun * 220.0) * 0.9 + exp(-sun * 7.0) * (0.18 + 0.35 * u.hits.x));
    float3 col = sky;

    if (rd.y < 0.16) {
        float dist = 0.2;
        float previous = dist;
        bool hit = false;
        for (int i = 0; i < 90; i++) {
            float3 pos = ro + rd * dist;
            float gap = pos.y - terrain_height(history, u, pos.xz);
            if (gap < 0.0) { hit = true; break; }
            previous = dist;
            dist += max(0.01, gap * 0.4) * (1.0 + dist * 0.15);
            if (dist > 7.2) break;
        }
        if (hit) {
            // Close in on the surface between the last two steps.
            float lo = previous, hi = dist;
            for (int i = 0; i < 6; i++) {
                float mid = 0.5 * (lo + hi);
                float3 pos = ro + rd * mid;
                if (pos.y - terrain_height(history, u, pos.xz) < 0.0) { hi = mid; } else { lo = mid; }
            }
            dist = hi;
            float3 pos = ro + rd * dist;
            const float e = 0.04;
            float h = terrain_height(history, u, pos.xz);
            float hx = terrain_height(history, u, pos.xz + float2(e, 0.0));
            float hz = terrain_height(history, u, pos.xz + float2(0.0, e));
            float3 n = normalize(float3(h - hx, e, h - hz));
            float diff = saturate(dot(n, normalize(float3(0.0, 0.35, 0.94))));
            // Dark ground, lit from the sun, traced with contour lines that brighten with height.
            float3 ground = mix(synth_pal(pal, PAL_BG) * 1.3, synth_pal(pal, PAL_A) * 0.8, saturate(h * 3.0)) * (0.25 + 0.9 * diff);
            float lines = h * 26.0;
            float contour = 1.0 - smoothstep(0.0, 0.09 + dist * 0.035, abs(fract(lines) - 0.5) * 2.0 - 0.0) ;
            contour *= smoothstep(0.03, 0.07, h);
            float3 lineColor = synth_ramp(pal, 0.2 + h * 1.6) * (0.5 + 1.1 * saturate(h * 3.0)) + synth_pal(pal, PAL_GLOW) * saturate(h * 4.0 - 1.0) * 0.5;
            float3 surface = ground + lineColor * contour * (0.55 + 0.6 * u.audio.x + 0.5 * u.hits.x * saturate(1.0 - dist * 0.3));
            float fog = 1.0 - exp(-dist * dist * 0.045);
            col = mix(surface, sky, fog);
        }
    }
    return float4(col, 1.0);
}
