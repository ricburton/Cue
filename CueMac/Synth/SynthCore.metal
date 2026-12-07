//
//  SynthCore.metal
//  CueMac
//
//  Engine passes shared by every visual: full-screen vertex, the GPU particle
//  system (update kernel + point sprites), the crossfade between visuals, the
//  bloom bright-pass and the final grade.
//

#include "SynthShared.h"

vertex SynthVertexOut synth_vertex(uint vid [[vertex_id]]) {
    // One oversized triangle covers the viewport.
    float2 pos = float2((vid << 1) & 2, vid & 2);
    SynthVertexOut out;
    out.position = float4(pos * 2.0 - 1.0, 0.0, 1.0);
    out.uv = float2(pos.x, 1.0 - pos.y);
    return out;
}

/// Shown if a visual's function is missing from the library.
fragment float4 viz_fallback(SYNTH_VISUAL_ARGS) {
    float2 p = synth_p(in.uv, u);
    float n = synth_fbm(float3(p * 1.4, u.misc.w * 0.08), 3);
    float3 col = mix(synth_pal(pal, PAL_BG), synth_pal(pal, PAL_A), smoothstep(-0.4, 0.8, n + p.y * 0.4) * (0.4 + u.audio.x));
    return float4(col, 1.0);
}

// MARK: - Particles

struct SynthParticle {
    float2 pos;     // scene space (y up, height 1)
    float2 vel;
    float life;     // seconds this particle lives
    float seed;     // 0..1, fixed
    float age;      // seconds since (re)spawn
    float heat;     // per-mode brightness / colour driver
};

#define PARTICLE_MAGNETO   1
#define PARTICLE_FLOW      2
#define PARTICLE_FIREWORKS 3
#define PARTICLE_GALAXY    4

static inline float2 synth_particle_attractor(int i, float t, float aspect) {
    float fi = float(i);
    float2 a = float2(cos(t * (0.31 + 0.13 * fi) + fi * 2.1), sin(t * (0.27 + 0.17 * fi) + fi * 1.3));
    return a * float2(0.26 * aspect, 0.24) * (0.6 + 0.4 * sin(t * 0.21 + fi));
}

kernel void synth_particles_update(device SynthParticle *particles [[buffer(0)]],
                                   constant SynthUniforms &u [[buffer(1)]],
                                   uint id [[thread_position_in_grid]]) {
    SynthParticle p = particles[id];
    int mode = int(u.extra.w + 0.5);
    float dt = min(u.time.z, 0.05);
    float aspect = u.res.z;
    float t = u.misc.w;
    float fid = float(id);
    bool reset = u.extra.z > 0.5;
    if (reset) {
        p.seed = synth_hash11(fid * 0.7373 + 0.11);
        p.age = synth_hash11(fid * 1.317 + 4.1) * 6.0;
        p.life = 0.0;   // forces a spawn below
        p.vel = float2(0.0);
        p.heat = 0.0;
    }
    float3 rnd = synth_hash33(float3(fid * 0.013, u.time.x * 37.0, p.seed * 91.0));
    p.age += dt;

    switch (mode) {
        case PARTICLE_MAGNETO: {
            if (p.age > p.life || length(p.pos / float2(aspect, 1.0)) > 0.9) {
                float a = rnd.x * SYNTH_TAU;
                float r = 0.05 + 0.26 * sqrt(rnd.y);
                p.pos = float2(cos(a) * aspect * 0.7, sin(a)) * r;
                p.vel = float2(-sin(a), cos(a)) * (0.18 + 0.25 * rnd.z);
                p.life = 3.0 + 5.0 * rnd.z;
                p.age = reset ? rnd.x * p.life : 0.0;
            }
            float mass = 0.12 + 0.20 * u.audio.y + 0.08 * u.audio.x;
            // A kick flips the charge for a moment: the cloud bursts, then falls back in.
            mass *= 1.0 - 2.4 * u.hits.x - 4.0 * u.flow.z;
            float2 acc = float2(0.0);
            for (int i = 0; i < 4; i++) {
                float2 d = synth_particle_attractor(i, t * 0.6, aspect) - p.pos;
                float r2 = dot(d, d) + 0.008;
                float inv = 1.0 / (r2 * sqrt(r2));
                acc += d * inv * mass * 0.06;
                acc += float2(-d.y, d.x) * inv * 0.011 * (i % 2 == 0 ? 1.0 : -1.0);
                // A hard core keeps the cloud from collapsing into a point.
                acc -= d * inv * 0.00022 / r2;
            }
            p.vel += acc * dt;
            p.vel *= exp(-dt * (0.42 + 0.5 * u.tone.w));
            float speed = length(p.vel);
            if (speed > 1.4) p.vel *= 1.4 / speed;
            p.pos += p.vel * dt;
            p.heat = saturate(speed * 1.3);
            break;
        }
        case PARTICLE_FLOW: {
            float2 bounds = float2(aspect * 0.5 + 0.06, 0.56);
            if (p.age > p.life || any(abs(p.pos) > bounds)) {
                p.pos = (rnd.xy * 2.0 - 1.0) * bounds;
                p.life = 2.5 + 6.0 * rnd.z;
                p.age = reset ? rnd.z * p.life : 0.0;
                p.vel = float2(0.0);
            }
            float scale = 1.1 + 0.9 * u.tone.x;
            float2 flow = synth_curl(p.pos * scale + float2(0.0, t * 0.05), t * 0.07);
            float2 target = flow * (0.05 + 0.16 * u.audio.x + 0.22 * u.hits.x + 0.3 * u.flow.z);
            p.vel = mix(p.vel, target, saturate(dt * 6.0));
            p.pos += p.vel * dt;
            p.heat = saturate(length(p.vel) * 4.0);
            break;
        }
        case PARTICLE_FIREWORKS: {
            const float groups = 10.0;
            float group = floor(p.seed * groups);
            float burst = u.hist.w;
            bool fire = u.extra.x > 0.5 && (fmod(burst, groups) == group || u.flow.z > 0.97);
            if (fire || reset) {
                float shell = floor(burst) + (u.flow.z > 0.97 ? group : 0.0);
                float2 h = synth_hash22(float2(shell * 1.37, 9.1));
                float2 origin = float2((h.x - 0.5) * aspect * 0.72, -0.08 + 0.36 * h.y);
                float a = rnd.x * SYNTH_TAU;
                // A filled sphere seen from the side: dense toward the rim, with a few slow sparks inside.
                float sp = (rnd.y < 0.6 ? 0.88 + 0.12 * rnd.z : sqrt(rnd.z)) * (0.30 + 0.16 * synth_hash11(shell) + 0.2 * u.audio.y);
                p.pos = origin;
                p.vel = float2(cos(a), sin(a)) * sp;
                p.life = 1.3 + 1.5 * rnd.z;
                p.age = reset ? p.life + 1.0 : 0.0;
                p.heat = synth_hash11(shell * 3.1);   // colour of this shell
            }
            p.vel.y -= 0.22 * dt;
            p.vel *= exp(-dt * 1.9);
            p.pos += p.vel * dt;
            break;
        }
        default: { // PARTICLE_GALAXY: pos holds (radius, angle offset); the vertex stage places the star.
            if (reset) {
                float arms = 2.0 + floor(synth_hash11(u.misc.x * 7.0 + 0.3) * 2.99);
                float3 r2 = synth_hash33(float3(fid * 0.031, 7.0, p.seed * 53.0));
                float r = 0.02 + 0.5 * pow(rnd.x, 0.8);
                float arm = floor(rnd.y * arms) / arms * SYNTH_TAU;
                // Most stars hug an arm (triangular scatter, wider toward the core); the rest fill the disc.
                float scatter = (rnd.z + r2.x - 1.0) * (0.55 + 0.30 / (r * 5.0 + 0.3));
                float a = r2.y < 0.2 ? r2.z * SYNTH_TAU : arm + scatter;
                p.pos = float2(r, a);
                p.life = 1000.0;
                p.heat = r2.x;
            }
            break;
        }
    }
    particles[id] = p;
}

struct SynthParticleOut {
    float4 position [[position]];
    float size [[point_size]];
    float4 color;
};

vertex SynthParticleOut synth_particle_vertex(uint vid [[vertex_id]],
                                              constant SynthParticle *particles [[buffer(0)]],
                                              constant SynthUniforms &u [[buffer(1)]],
                                              constant float4 *pal [[buffer(2)]]) {
    SynthParticle p = particles[vid];
    int mode = int(u.extra.w + 0.5);
    float aspect = u.res.z;
    float px = u.res.y / 720.0;
    float2 pos = p.pos;
    float3 color = float3(1.0);
    float size = 2.0;
    float fade = 1.0;

    switch (mode) {
        case PARTICLE_MAGNETO: {
            fade = smoothstep(0.0, 0.4, p.age) * smoothstep(p.life, p.life - 0.8, p.age);
            // Even out the palette's brightness so dark hues still read as light.
            float3 hue = synth_ramp(pal, p.seed * 0.6 + u.time.x * 0.01);
            hue *= 0.42 / max(synth_luma(hue), 0.14);
            color = mix(hue, synth_pal(pal, PAL_GLOW), p.heat * p.heat * 0.8);
            color *= 0.20 + 0.50 * p.heat + 0.20 * u.audio.x;
            size = 1.8 + 1.8 * p.seed;
            break;
        }
        case PARTICLE_FLOW: {
            fade = smoothstep(0.0, 0.5, p.age) * smoothstep(p.life, p.life - 1.0, p.age);
            float ang = atan2(p.vel.y, p.vel.x) / SYNTH_TAU;
            color = synth_ramp(pal, ang + p.seed * 0.12) * (0.16 + 0.5 * p.heat);
            size = 1.6 + 1.4 * p.seed;
            break;
        }
        case PARTICLE_FIREWORKS: {
            float k = saturate(p.age / max(p.life, 0.01));
            fade = p.age > p.life ? 0.0 : pow(1.0 - k, 1.2) * smoothstep(0.0, 0.03, p.age);
            // Late in their life the sparks crackle.
            float twinkle = mix(1.0, 0.35 + 0.65 * step(0.5, fract(p.seed * 91.0 + u.time.x * (9.0 + 14.0 * p.seed))), smoothstep(0.45, 0.9, k));
            float3 shell = synth_ramp(pal, p.heat);
            // The first instant is a small flash, not a white ball.
            color = mix(synth_pal(pal, PAL_GLOW), shell, smoothstep(0.0, 0.07, k)) * (1.5 * twinkle) * (0.12 + 0.88 * smoothstep(0.03, 0.22, p.age));
            size = 3.0 - 1.4 * k;
            break;
        }
        default: {
            // A tilted disc with a little thickness. The arms' winding breathes slowly instead of
            // tightening forever; bass swells the disc and a drop throws it outward.
            float r = pos.x;
            float wind = 1.5 + 0.45 * sin(u.misc.w * 0.045) + 0.25 * u.flow.y;
            float a = pos.y + log(r / 0.02) * wind + u.misc.w * 0.05 + u.flow.w * 0.12;
            float swell = 1.0 + 0.10 * u.audio.y + 0.14 * u.hits.x * (0.4 + p.seed) + 1.5 * u.flow.z * (0.3 + p.heat);
            float tilt = 0.40 + 0.10 * sin(u.time.x * 0.07);
            float2 q = float2(cos(a), sin(a)) * r * swell;
            float z = (p.heat - 0.5) * 0.06 * exp(-r * 4.0);
            pos = float2(q.x * 1.25, q.y * tilt + z);
            float core = exp(-r * 9.0);
            color = mix(synth_ramp(pal, 0.1 + r * 1.1 + p.heat * 0.25), synth_pal(pal, PAL_GLOW), core);
            color *= 0.16 + 0.55 * core + 0.14 * u.audio.x + 0.25 * step(0.97, p.seed);
            size = 1.4 + 1.8 * p.seed * p.seed + 2.2 * core + 1.5 * step(0.97, p.seed);
            break;
        }
    }

    SynthParticleOut out;
    out.position = float4(pos.x / (aspect * 0.5), pos.y / 0.5, 0.0, 1.0);
    out.size = max(1.0, size * px);
    out.color = float4(color * fade, 1.0);
    return out;
}

struct SynthParticleIn {
    float4 color;
};

fragment float4 synth_particle_fragment(SynthParticleIn in [[stage_in]], float2 point [[point_coord]]) {
    float d = length(point - 0.5) * 2.0;
    float a = saturate(1.0 - d);
    return float4(in.color.rgb * a * a, 1.0);
}

// MARK: - Crossfade between visuals

struct SynthTransitionUniforms {
    float4 a;   // x: progress 0..1, y: unused, z: seed 0..1, w: aspect
    float4 b;   // x: kick, y: time
};

fragment float4 synth_transition(SynthVertexOut in [[stage_in]],
                                 constant SynthTransitionUniforms &t [[buffer(0)]],
                                 texture2d<float> to [[texture(0)]],
                                 texture2d<float> from [[texture(1)]]) {
    float prog = saturate(t.a.x);
    float e = synth_easeInOutCubic(prog);
    float2 c = in.uv - 0.5;
    // The outgoing visual pushes toward the viewer while the incoming one settles from slightly wide.
    float3 a = from.sample(synthLinear, c / (1.0 + 0.12 * e) + 0.5).rgb;
    float3 b = to.sample(synthLinear, c * (1.0 + 0.08 * (1.0 - e)) + 0.5).rgb;
    return float4(mix(a, b, e), 1.0);
}

// MARK: - Bloom and post

struct SynthPostUniforms {
    float4 a;   // x: bloom, y: grain, z: aberration, w: vignette
    float4 b;   // x: time, y: kick, z: threshold, w: scanlines
    float4 c;   // x: output width, y: output height, z: flash 0..1, w: fade to black 0..1
};

fragment float4 synth_bright(SynthVertexOut in [[stage_in]],
                             constant SynthPostUniforms &p [[buffer(0)]],
                             texture2d<float> src [[texture(0)]]) {
    float3 c = src.sample(synthLinear, in.uv).rgb;
    c = select(clamp(c, 0.0, 64.0), float3(0.0), isnan(c));   // one bad texel must not bloom into a block
    float l = max(c.r, max(c.g, c.b));
    float knee = p.b.z;
    float w = smoothstep(knee, knee + 0.35, l);
    return float4(c * w, 1.0);
}

static inline float3 synth_softclip(float3 c) {
    // Fast-math tanh overflows to NaN for large arguments; tanh(10) is already 1.
    float3 hi = 0.85 + 0.15 * tanh(min((c - 0.85) / 0.15, 10.0));
    return select(c, hi, c > 0.85);
}

fragment float4 synth_post(SynthVertexOut in [[stage_in]],
                           constant SynthPostUniforms &p [[buffer(0)]],
                           texture2d<float> src [[texture(0)]],
                           texture2d<float> bright [[texture(1)]]) {
    float2 uv = in.uv;
    float2 c = uv - 0.5;
    float ab = p.a.z * (0.002 + 0.01 * p.b.y);
    float3 col;
    if (ab > 0.0001) {
        float2 dir = c * ab * 2.0;
        col = float3(src.sample(synthLinear, uv + dir).r,
                     src.sample(synthLinear, uv).g,
                     src.sample(synthLinear, uv - dir).b);
    } else {
        col = src.sample(synthLinear, uv).rgb;
    }

    if (p.a.x > 0.001) {
        float3 bloom = float3(0.0);
        bloom += bright.sample(synthLinear, uv, level(1.0)).rgb * 0.30;
        bloom += bright.sample(synthLinear, uv, level(2.0)).rgb * 0.28;
        bloom += bright.sample(synthLinear, uv, level(3.0)).rgb * 0.22;
        bloom += bright.sample(synthLinear, uv, level(4.0)).rgb * 0.14;
        bloom += bright.sample(synthLinear, uv, level(5.0)).rgb * 0.10;
        col += bloom * p.a.x;
    }

    if (p.b.w > 0.001) {
        // At least 3 output pixels per line (≤400 lines), so resampling can't alias it into moiré.
        float lines = floor(min(p.c.y / 3.0, 400.0));
        float line = 0.5 + 0.5 * sin(uv.y * lines * SYNTH_TAU);
        col *= 1.0 - p.b.w * 0.25 * line;
    }

    float vig = 1.0 - p.a.w * smoothstep(0.35, 0.95, length(c * float2(1.0, 0.9)) * 1.25);
    col *= vig;
    col = select(clamp(col, 0.0, 64.0), float3(0.0), isnan(col));
    col = synth_softclip(col);
    col += p.c.z * 0.85;
    col = mix(col, float3(0.0), p.c.w);
    float2 px = uv * float2(p.c.x, p.c.y);
    col += (synth_hash21(px / 1.7 + fract(p.b.x * 7.3) * 419.0) - 0.5) * 2.0 * p.a.y;
    // Dither keeps gradients from banding in 8-bit output.
    col += (synth_hash21(px + fract(p.b.x) * 97.0) - 0.5) / 255.0;
    return float4(saturate(col), 1.0);
}
