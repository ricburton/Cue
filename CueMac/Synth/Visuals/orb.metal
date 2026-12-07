//
//  orb.metal
//  CueMac
//
//  A molten sphere: bass swells it, mids ripple it, highs prickle the surface.
//

#include "../SynthShared.h"

static float orb_map(float3 p, float t, float radius, float3 audio) {
    float r = length(p);
    float3 n = p / max(r, 1e-4);
    float d = synth_snoise(n * 1.5 + float3(0.0, t * 0.30, t * 0.17)) * (0.03 + 0.085 * audio.x)
            + synth_snoise(n * 3.9 + float3(t * 0.45, 0.0, 0.0)) * (0.010 + 0.04 * audio.y)
            + synth_snoise(n * 8.5 - float3(0.0, 0.0, t * 0.8)) * 0.02 * audio.z;
    return r - radius - d;
}

fragment float4 viz_orb(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float t = u.misc.w;
    float3 audio = float3(u.audio.y, u.audio.z, u.audio.w);
    float radius = 0.20 + 0.03 * u.hits.x + 0.02 * u.audio.x + 0.05 * u.flow.z;

    // Ground: a soft halo that breathes, with faint rings pushed out by the level.
    float r2d = length(p);
    float3 col = synth_pal(pal, PAL_BG) * (0.6 + 0.8 * exp(-r2d * 3.0));
    col += synth_ramp(pal, 0.1 + t * 0.01) * exp(-r2d * 5.0) * (0.10 + 0.25 * u.audio.x);
    float ringR = fract(u.misc.z * 0.5) * 0.9;
    col += synth_pal(pal, PAL_C) * exp(-abs(r2d - 0.25 - ringR) * 90.0) * (1.0 - fract(u.misc.z * 0.5)) * 0.12 * u.tone.y;

    float3 ro = float3(0.0, 0.0, -1.0);
    float3 rd = normalize(float3(p, 1.25));
    // Only rays that pass near the sphere are marched.
    float b = dot(ro, rd);
    float c = dot(ro, ro) - 0.2;
    float disc = b * b - c;
    if (disc > 0.0) {
        float dist = -b - sqrt(disc);
        bool hit = false;
        for (int i = 0; i < 56; i++) {
            float d = orb_map(ro + rd * dist, t, radius, audio);
            if (d < 0.0015) { hit = true; break; }
            dist += d * 0.5;
            if (dist > 1.6) break;
        }
        if (hit) {
            float3 pos = ro + rd * dist;
            const float2 e = float2(0.003, -0.003);
            float3 n = normalize(e.xyy * orb_map(pos + e.xyy, t, radius, audio) + e.yyx * orb_map(pos + e.yyx, t, radius, audio)
                               + e.yxy * orb_map(pos + e.yxy, t, radius, audio) + e.xxx * orb_map(pos + e.xxx, t, radius, audio));
            float fres = pow(1.0 - saturate(dot(n, -rd)), 3.0);
            float3 light = normalize(float3(0.5, 0.7, -0.6));
            float diff = saturate(dot(n, light)) * 0.8 + 0.2;
            float spec = pow(saturate(dot(reflect(rd, n), light)), 48.0);
            // Hotter where the surface is pushed out.
            float swell = saturate((length(pos) - radius) * 9.0 + 0.4);
            float3 base = mix(synth_pal(pal, PAL_A), synth_pal(pal, PAL_B), swell);
            base = mix(base, synth_pal(pal, PAL_C), saturate(swell * 1.6 - 0.7));
            float3 surface = base * diff * (0.55 + 0.5 * u.audio.x);
            surface += synth_pal(pal, PAL_D) * fres * (0.7 + 0.8 * u.hits.x);
            surface += synth_pal(pal, PAL_GLOW) * spec * 0.9;
            col = surface;
        }
    }
    return float4(col, 1.0);
}
