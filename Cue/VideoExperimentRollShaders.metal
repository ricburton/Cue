#include <metal_stdlib>
using namespace metal;

struct RollVertex {
    float4 position;
    float2 uv;
    float2 surface; // lighting, reserved
};
struct RollVarying {
    float4 position [[position]];
    float2 uv;
    float lighting;
};
struct RollCard {
    float4 metrics; // width, height, progress, flags (current=1, favourite=2)
    float4 image;   // image aspect, pressed, reserved, reserved
};
vertex RollVarying cueRollVertex(const device RollVertex *vertices [[buffer(0)]], uint id [[vertex_id]]) {
    RollVarying out;
    out.position = vertices[id].position;
    out.uv = vertices[id].uv;
    out.lighting = vertices[id].surface.x;
    return out;
}
fragment float4 cueRollFragment(RollVarying in [[stage_in]],
                                constant RollCard &card [[buffer(0)]],
                                texture2d<float> image [[texture(0)]],
                                texture2d<float> heart [[texture(1)]]) {
    constexpr sampler sampleTexture(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 size = card.metrics.xy;
    float2 p = in.uv * size;
    float radius = min(9.0, min(size.x, size.y) * 0.24);
    float2 q = abs(p - size * 0.5) - (size * 0.5 - radius);
    float distance = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    float aa = max(0.35, fwidth(distance));
    float coverage = 1.0 - smoothstep(-aa, aa, distance);
    if (coverage <= 0.001) discard_fragment();

    float cardAspect = size.x / size.y;
    float aspect = max(0.01, card.image.x);
    float2 fit = aspect > cardAspect ? float2(1.0, cardAspect / aspect) : float2(aspect / cardAspect, 1.0);
    float2 imageUV = (in.uv - 0.5) / fit + 0.5;
    float3 color = float3(0.015);
    if (all(imageUV >= 0.0) && all(imageUV <= 1.0)) color = image.sample(sampleTexture, imageUV).rgb;

    uint flags = uint(card.metrics.w + 0.5);
    bool current = (flags & 1u) != 0;
    bool favorite = (flags & 2u) != 0;
    float border = current ? 2.6 : (favorite ? 1.5 : 0.5);
    float3 borderColor = current ? float3(0.0, 0.48, 1.0) : (favorite ? float3(1.0, 0.19, 0.39) : float3(0.18));
    color = mix(color, borderColor, smoothstep(-border - aa, -border + aa, distance));
    if (current) {
        bool progress = p.y > size.y - 6.0 && p.y < size.y - 3.0 && p.x < size.x * card.metrics.z;
        float2 triangle = p - float2(7.0, size.y - 14.0);
        bool play = triangle.x >= 0.0 && triangle.x <= 6.0 && abs(triangle.y) <= (6.0 - triangle.x) * 0.62;
        if (progress || play) color = float3(1.0);
    }
    if (favorite) {
        float2 center = float2(size.x - 15.0, 15.0);
        float circle = 1.0 - smoothstep(10.5 - aa, 10.5 + aa, length(p - center));
        color = mix(color, float3(1.0), circle);
        float2 heartUV = (p - center) / 14.0 + 0.5;
        if (all(heartUV >= 0.0) && all(heartUV <= 1.0)) {
            float4 symbol = heart.sample(sampleTexture, heartUV);
            color = mix(color, float3(1.0, 0.19, 0.39), symbol.a);
        }
    }
    // Orientation lighting emphasizes the roll; geometry stays fully opaque.
    color *= in.lighting * (card.image.y > 0.5 ? 0.86 : 1.0);
    return float4(color * coverage, coverage);
}
