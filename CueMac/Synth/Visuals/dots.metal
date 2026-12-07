//
//  dots.metal
//  CueMac
//
//  An LED wall: the spectrum leaves the centre as rings of dots that swell and
//  change colour with the level, so the last few seconds of sound spread
//  outward across the wall.
//

#include "../SynthShared.h"

fragment float4 viz_dots(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    const float rows = 35.0;
    float pitch = 1.0 / rows;
    float2 g = p / pitch;
    float2 id = floor(g + 0.5);
    float2 local = (g - id) * pitch;
    float2 centre = id * pitch;

    // Lows along the axes, highs on the diagonals; older sound further out.
    float r = length(centre);
    float a = atan2(centre.y, centre.x);
    float band = abs(fract(a / SYNTH_TAU * 2.0 + 0.5) * 2.0 - 1.0);
    float level = synth_history(history, u, band * 0.88, r * 190.0);
    level = smoothstep(0.08, 0.92, level) * smoothstep(1.05, 0.25, r);
    // The centre breathes with the bass.
    level = max(level, smoothstep(0.10 + 0.08 * u.audio.y, 0.0, r) * (0.5 + 0.5 * u.hits.x));

    float radius = pitch * (0.06 + 0.36 * level);
    float dist = length(local) - radius;
    float dot_ = synth_fill_px(dist, u.res.w);
    float halo = exp(-max(dist, 0.0) / pitch * 10.0) * level * 0.22;
    float3 tint = synth_heat(pal, 0.2 + level * 0.62);
    float3 col = synth_pal(pal, PAL_BG) * 0.65 + tint * (dot_ * (0.22 + 0.85 * level) + halo);
    return float4(col, 1.0);
}
