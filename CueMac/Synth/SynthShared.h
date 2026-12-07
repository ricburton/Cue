//
//  SynthShared.h
//  CueMac
//
//  The contract between the synth engine and every visual: uniform layout,
//  buffer/texture slots, palette roles, and a helper library (noise, SDFs,
//  easing, colour, spectrum/waveform/history access).
//
//  Everything here is `static inline` so each .metal file can include it.
//  A visual's own helpers must be `static` and prefixed with its key.
//

#ifndef SYNTH_SHARED_H
#define SYNTH_SHARED_H

#include <metal_stdlib>
using namespace metal;

// MARK: - Uniforms (mirrors SynthUniforms in SynthTypes.swift — float4 fields only)

struct SynthUniforms {
    float4 time;    // x: engine seconds, y: seconds since this visual started, z: frame dt, w: mix playhead
    float4 res;     // x: width px, y: height px, z: aspect (w/h), w: 1/height
    float4 audio;   // x: level, y: bass, z: mid, w: high            (0..1, auto-gained, smoothed)
    float4 hits;    // x: kick, y: snare, z: hat, w: any onset        (1 on the hit, decays to 0)
    float4 beat;    // x: beat phase 0..1, y: bar phase 0..1, z: beat index, w: bpm
    float4 flow;    // x: energy (slow) 0..1, y: build 0..1, z: drop (1 at a drop, decays), w: bass clock (∫bass dt)
    float4 tone;    // x: brightness 0..1, y: beat confidence 0..1, z: flux 0..1, w: silence 0..1
    float4 misc;    // x: mix seed 0..1, y: per-activation seed 0..1, z: beats since this visual started, w: drive clock
    float4 hist;    // x: scroll phase 0..1 toward the next history row, y: rows pushed so far (mod 4096), z: rows per second, w: burst index
    float4 extra;   // x: burst fired this frame 0/1, y: seconds since the last burst, z: particle reset 0/1, w: particle mode
};

// "Drive clock" (misc.w) runs faster when the music is louder: use it instead of wall time for motion
// that should breathe with the mix. "Bass clock" (flow.w) advances with low-end energy.

// MARK: - Slots

#define SYNTH_PALETTE_COUNT 8
#define PAL_BG      0   // near-black ground, tinted
#define PAL_LIGHT   1   // near-white
#define PAL_A       2   // four chromatic colours, ordered as a ramp
#define PAL_B       3
#define PAL_C       4
#define PAL_D       5
#define PAL_MUTED   6
#define PAL_GLOW    7   // hot highlight

// Buffers: 0 uniforms, 1 palette (float4[8]), 2 signal
// Signal: 64 spectrum bins (0..1, lows→highs, log spaced) then 256 waveform samples (-1..1)
#define SYNTH_SPECTRUM_BINS 64
#define SYNTH_WAVE_OFFSET   64
#define SYNTH_WAVE_COUNT    256
#define SYNTH_HISTORY_ROWS  256

// Textures: 0 history (r: spectrum level; u = band lows→highs, v = age, v=0 newest; ~8 s deep),
//           1 feedback (the previous composited frame, same size as the target),
//           2 particles (this frame's additive particle layer; black for non-particle visuals)

struct SynthVertexOut {
    float4 position [[position]];
    float2 uv;      // 0..1, (0,0) top-left
};

#define SYNTH_VISUAL_ARGS \
    SynthVertexOut in [[stage_in]], \
    constant SynthUniforms &u [[buffer(0)]], \
    constant float4 *pal [[buffer(1)]], \
    constant float *sig [[buffer(2)]], \
    texture2d<float> history [[texture(0)]], \
    texture2d<float> feedback [[texture(1)]], \
    texture2d<float> particles [[texture(2)]]

constexpr sampler synthLinear(address::clamp_to_edge, filter::linear, mip_filter::linear);
constexpr sampler synthRepeat(address::repeat, filter::linear);
constexpr sampler synthMirror(address::mirrored_repeat, filter::linear);
constexpr sampler synthBorder(address::clamp_to_zero, filter::linear);

#define SYNTH_PI  3.14159265359
#define SYNTH_TAU 6.28318530718

// MARK: - Space

/// Centred scene space: y up, height spans −0.5…0.5, x spans ±aspect/2.
static inline float2 synth_p(float2 uv, constant SynthUniforms &u) {
    return (uv - 0.5) * float2(u.res.z, -1.0);
}

/// Inverse of synth_p.
static inline float2 synth_uv(float2 p, constant SynthUniforms &u) {
    return p / float2(u.res.z, -1.0) + 0.5;
}

static inline float2x2 synth_rot(float a) {
    float c = cos(a), s = sin(a);
    return float2x2(float2(c, s), float2(-s, c));
}

// MARK: - Hash and noise

static inline float synth_hash11(float p) {
    p = fract(p * 0.1031);
    p *= p + 33.33;
    p *= p + p;
    return fract(p);
}

static inline float synth_hash21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static inline float2 synth_hash22(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

static inline float3 synth_hash33(float3 p3) {
    p3 = fract(p3 * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yxz + 33.33);
    return fract((p3.xxy + p3.yxx) * p3.zyx);
}

/// Value noise, 0..1.
static inline float synth_noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 w = f * f * (3.0 - 2.0 * f);
    float a = synth_hash21(i), b = synth_hash21(i + float2(1, 0));
    float c = synth_hash21(i + float2(0, 1)), d = synth_hash21(i + float2(1, 1));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

static inline float4 synth_permute(float4 x) { return fmod(((x * 34.0) + 1.0) * x, 289.0); }

/// Simplex noise in 3D, −1..1 (Gustavson).
static inline float synth_snoise(float3 v) {
    const float2 C = float2(1.0 / 6.0, 1.0 / 3.0);
    const float4 D = float4(0.0, 0.5, 1.0, 2.0);
    float3 i = floor(v + dot(v, C.yyy));
    float3 x0 = v - i + dot(i, C.xxx);
    float3 g = step(x0.yzx, x0.xyz);
    float3 l = 1.0 - g;
    float3 i1 = min(g.xyz, l.zxy);
    float3 i2 = max(g.xyz, l.zxy);
    float3 x1 = x0 - i1 + C.xxx;
    float3 x2 = x0 - i2 + C.yyy;
    float3 x3 = x0 - D.yyy;
    i = fmod(i, 289.0);
    float4 p = synth_permute(synth_permute(synth_permute(
        i.z + float4(0.0, i1.z, i2.z, 1.0)) + i.y + float4(0.0, i1.y, i2.y, 1.0)) + i.x + float4(0.0, i1.x, i2.x, 1.0));
    float n_ = 0.142857142857;
    float3 ns = n_ * D.wyz - D.xzx;
    float4 j = p - 49.0 * floor(p * ns.z * ns.z);
    float4 x_ = floor(j * ns.z);
    float4 y_ = floor(j - 7.0 * x_);
    float4 x = x_ * ns.x + ns.yyyy;
    float4 y = y_ * ns.x + ns.yyyy;
    float4 h = 1.0 - abs(x) - abs(y);
    float4 b0 = float4(x.xy, y.xy);
    float4 b1 = float4(x.zw, y.zw);
    float4 s0 = floor(b0) * 2.0 + 1.0;
    float4 s1 = floor(b1) * 2.0 + 1.0;
    float4 sh = -step(h, float4(0.0));
    float4 a0 = b0.xzyw + s0.xzyw * sh.xxyy;
    float4 a1 = b1.xzyw + s1.xzyw * sh.zzww;
    float3 p0 = float3(a0.xy, h.x);
    float3 p1 = float3(a0.zw, h.y);
    float3 p2 = float3(a1.xy, h.z);
    float3 p3 = float3(a1.zw, h.w);
    float4 norm = rsqrt(float4(dot(p0, p0), dot(p1, p1), dot(p2, p2), dot(p3, p3)));
    p0 *= norm.x; p1 *= norm.y; p2 *= norm.z; p3 *= norm.w;
    float4 m = max(0.6 - float4(dot(x0, x0), dot(x1, x1), dot(x2, x2), dot(x3, x3)), 0.0);
    m = m * m;
    return 42.0 * dot(m * m, float4(dot(p0, x0), dot(p1, x1), dot(p2, x2), dot(p3, x3)));
}

/// Fractal simplex noise, roughly −1..1.
static inline float synth_fbm(float3 p, int octaves) {
    float sum = 0.0, amp = 0.5;
    for (int i = 0; i < octaves; i++) {
        sum += amp * synth_snoise(p);
        p = p * 2.02 + float3(17.1, 3.7, 9.3);
        amp *= 0.5;
    }
    return sum;
}

/// Divergence-free 2D flow from simplex noise.
static inline float2 synth_curl(float2 p, float t) {
    const float e = 0.01;
    float n1 = synth_snoise(float3(p.x, p.y + e, t));
    float n2 = synth_snoise(float3(p.x, p.y - e, t));
    float n3 = synth_snoise(float3(p.x + e, p.y, t));
    float n4 = synth_snoise(float3(p.x - e, p.y, t));
    return float2(n1 - n2, -(n3 - n4)) / (2.0 * e);
}

// MARK: - Signed distance fields (negative inside)

static inline float synth_sdCircle(float2 p, float r) { return length(p) - r; }

static inline float synth_sdBox(float2 p, float2 b) {
    float2 d = abs(p) - b;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

static inline float synth_sdRoundBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

static inline float synth_sdSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-8), 0.0, 1.0);
    return length(pa - ba * h);
}

static inline float synth_smin(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
    return mix(b, a, h) - k * h * (1.0 - h);
}

/// Anti-aliased fill of an SDF (negative inside) using screen derivatives.
static inline float synth_fill(float d) {
    float w = max(fwidth(d), 1e-5);
    return saturate(0.5 - d / w);
}

/// Anti-aliased fill with an explicit pixel footprint (use inside loops and branches).
static inline float synth_fill_px(float d, float px) {
    return saturate(0.5 - d / max(px, 1e-5));
}

// MARK: - Easing and shaping

static inline float synth_easeOutExpo(float x) { return x >= 1.0 ? 1.0 : 1.0 - exp2(-10.0 * saturate(x)); }
static inline float synth_easeInOutCubic(float x) {
    x = saturate(x);
    return x < 0.5 ? 4.0 * x * x * x : 1.0 - pow(-2.0 * x + 2.0, 3.0) / 2.0;
}
static inline float synth_easeOutBack(float x) {
    x = saturate(x);
    const float c1 = 1.70158, c3 = c1 + 1.0;
    return 1.0 + c3 * pow(x - 1.0, 3.0) + c1 * pow(x - 1.0, 2.0);
}
/// 0 → 1 → 0 bump centred on c with half-width w.
static inline float synth_bump(float x, float c, float w) { return saturate(1.0 - abs(x - c) / w); }

// MARK: - Colour

static inline float3 synth_pal(constant float4 *pal, int i) { return pal[clamp(i, 0, SYNTH_PALETTE_COUNT - 1)].rgb; }

/// Smooth loop through the four chromatic colours (t wraps).
static inline float3 synth_ramp(constant float4 *pal, float t) {
    t = fract(t) * 4.0;
    int i = int(floor(t)) & 3;
    float f = smoothstep(0.0, 1.0, fract(t));
    return mix(pal[PAL_A + i].rgb, pal[PAL_A + ((i + 1) & 3)].rgb, f);
}

/// Heat gradient for intensities 0..1: ground → A → B → C → D → light.
static inline float3 synth_heat(constant float4 *pal, float t) {
    t = saturate(t) * 5.0;
    int i = int(floor(t));
    float f = fract(t);
    float3 c0 = i == 0 ? pal[PAL_BG].rgb : pal[min(PAL_A + i - 1, PAL_D)].rgb;
    float3 c1 = i >= 4 ? pal[PAL_LIGHT].rgb : pal[PAL_A + i].rgb;
    return mix(c0, c1, f);
}

static inline float synth_luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

/// Filmic-ish compression for additive light: keeps hue, never clips hard.
static inline float3 synth_glow(float3 c) { return 1.0 - exp(-max(c, 0.0)); }

// MARK: - Audio

/// Spectrum at x (0 = lows … 1 = highs), interpolated, 0..1.
static inline float synth_spectrum(constant float *sig, float x) {
    float f = saturate(x) * float(SYNTH_SPECTRUM_BINS - 1);
    int i = int(floor(f));
    int j = min(i + 1, SYNTH_SPECTRUM_BINS - 1);
    return mix(sig[i], sig[j], fract(f));
}

/// Waveform at x (0…1 across the recent window), −1..1.
static inline float synth_wave(constant float *sig, float x) {
    float f = saturate(x) * float(SYNTH_WAVE_COUNT - 1);
    int i = int(floor(f));
    int j = min(i + 1, SYNTH_WAVE_COUNT - 1);
    return mix(sig[SYNTH_WAVE_OFFSET + i], sig[SYNTH_WAVE_OFFSET + j], fract(f));
}

/// Spectrum history: band (0 lows … 1 highs) at `age` rows back (0 = now, fractional ok), 0..1.
/// Subtracts the scroll phase so motion between history rows is continuous.
static inline float synth_history(texture2d<float> history, constant SynthUniforms &u, float band, float age) {
    float rows = float(SYNTH_HISTORY_ROWS);
    float v = (age - u.hist.x + 0.5) / rows;
    return history.sample(synthLinear, float2(saturate(band), saturate(v)), level(0.0)).r;
}

static inline float3 synth_feedback(texture2d<float> fb, float2 uv) {
    return fb.sample(synthLinear, uv, level(0.0)).rgb;
}

#endif
