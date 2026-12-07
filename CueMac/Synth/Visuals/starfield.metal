//
//  starfield.metal
//  CueMac
//
//  Warp: stars stream past at the tempo, stretch into streaks on the kick and
//  go to hyperspace on a drop.
//

#include "../SynthShared.h"

fragment float4 viz_starfield(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float t = u.misc.w;
    float r = length(p);
    float2 dir = p / max(r, 1e-4);
    float2 perp = float2(-dir.y, dir.x);

    // A faint nebula for depth.
    float cloud = synth_fbm(float3(p * 1.3 + float2(t * 0.01, 0.0), t * 0.02), 3) * 0.5 + 0.5;
    float3 col = synth_pal(pal, PAL_BG) * 0.6 + synth_ramp(pal, cloud * 0.5 + t * 0.005) * pow(cloud, 3.0) * (0.10 + 0.14 * u.audio.x);

    float travel = u.misc.z * 0.16 + t * 0.03;
    float stretch = 1.0 + 3.0 * u.audio.y + 7.0 * u.hits.x + 26.0 * u.flow.z;
    const int layers = 18;
    for (int i = 0; i < layers; i++) {
        float fi = float(i);
        float z = fract(fi / float(layers) + travel);          // 0 far … 1 passing the camera
        float scale = mix(16.0, 0.7, z);
        float2 g = p * scale + fi * 17.31;
        float2 cell = floor(g);
        float2 jitter = (synth_hash22(cell + fi * 3.7) - 0.5) * 0.7;
        float2 delta = (fract(g) - 0.5 - jitter) / scale;      // back in screen units
        // Stretch along the direction of travel.
        float2 local = float2(dot(delta, dir) / (1.0 + stretch * z * z), dot(delta, perp));
        float size = (0.0012 + 0.004 * z) * (0.6 + 0.8 * synth_hash21(cell + 9.0));
        float star = exp(-dot(local, local) / (size * size));
        float fade = smoothstep(0.0, 0.25, z) * smoothstep(1.0, 0.85, z);
        float pick = synth_hash21(cell + fi);
        float3 tint = mix(synth_pal(pal, PAL_LIGHT), synth_ramp(pal, pick * 3.0), 0.55);
        col += tint * star * fade * step(0.35, pick) * (0.7 + 0.9 * u.audio.w);
    }
    // The vanishing point glows with the level.
    col += synth_pal(pal, PAL_GLOW) * exp(-r * 14.0) * (0.06 + 0.18 * u.audio.x + 0.5 * u.flow.z);
    return float4(col, 1.0);
}
