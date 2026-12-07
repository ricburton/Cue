//
//  tunnel.metal
//  CueMac
//
//  A tunnel of light: glowing hoops one beat apart, panels between them lit by
//  the spectrum, and the sound's recent past receding into the distance.
//

#include "../SynthShared.h"

fragment float4 viz_tunnel(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float t = u.time.x;
    p += float2(sin(t * 0.31), cos(t * 0.23)) * 0.04;
    float r = length(p) + 1e-4;
    float a = atan2(p.y, p.x);

    float fov = 0.42 + 0.10 * u.audio.y + 0.14 * u.flow.z;
    float z = fov / r;
    // One hoop per beat; on a confident grid each beat is a lunge then a glide.
    float beats = u.misc.z;
    float lunge = floor(beats) + mix(fract(beats), synth_easeOutExpo(fract(beats)), 0.6 * u.tone.y);
    float depth = z * 1.5 + lunge;
    float twist = 0.35 * sin(t * 0.13) + 1.2 * u.flow.y * sin(depth * 0.3);
    float ang = a + twist * (0.2 + 0.04 * z);

    const float sides = 20.0;
    float sx = (ang / SYNTH_TAU + 0.5) * sides;
    float side = floor(sx), sf = fract(sx);
    float ring = floor(depth), rf = fract(depth);

    // Lows at the bottom, highs at the top; deeper hoops show older sound.
    float band = abs(fract(side / sides + 0.25) * 2.0 - 1.0);
    float level = synth_history(history, u, band * 0.9, z * 9.0);
    float fog = exp(-z * 0.16);
    float near = smoothstep(0.45, 1.1, z);          // the hoop passing the camera fades instead of flooding the frame

    float3 col = synth_pal(pal, PAL_BG) * 0.45;
    float3 tint = synth_ramp(pal, ring * 0.07 + band * 0.25);

    // Panels: dim glass that lights with its band.
    float panel = smoothstep(0.04, 0.10, sf) * smoothstep(0.96, 0.90, sf) * smoothstep(0.10, 0.18, rf) * smoothstep(0.90, 0.82, rf);
    float lit = smoothstep(0.4, 0.95, level + (synth_hash21(float2(side, ring)) - 0.5) * 0.4);
    col += tint * panel * (0.035 + 0.6 * lit) * fog * near;

    // Hoops and ribs: thin lines of light. A wave runs down them from each kick.
    float hoop = exp(-min(rf, 1.0 - rf) * (14.0 + z * 5.0));
    float rib = exp(-min(sf, 1.0 - sf) * 26.0);
    float wave = exp(-abs(z - 0.5 - u.extra.y * 14.0) * 0.9) * exp(-u.extra.y * 2.2);
    float average = synth_history(history, u, 0.25, z * 9.0);
    col += synth_ramp(pal, ring * 0.07 + 0.1) * hoop * (0.18 + 0.7 * average + 1.3 * wave) * fog * near;
    col += synth_pal(pal, PAL_MUTED) * rib * 0.35 * fog * near;

    // The far end glows with the level.
    col += mix(synth_pal(pal, PAL_D), synth_pal(pal, PAL_GLOW), 0.5) * exp(-r * r * 110.0) * (0.25 + 0.5 * u.audio.x + 0.5 * u.hits.x);
    return float4(col, 1.0);
}
