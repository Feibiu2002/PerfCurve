#include <metal_stdlib>
using namespace metal;

struct StressVertex {
    float4 position [[position]];
    float2 uv;
};

vertex StressVertex stress_vertex(uint index [[vertex_id]]) {
    constexpr float2 positions[] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
    float2 position = positions[index];
    return { float4(position, 0, 1), position * 0.5f + 0.5f };
}

fragment float4 stress_fragment(StressVertex in [[stage_in]],
                                texture2d<float> input [[texture(0)]],
                                constant float &frame_phase [[buffer(0)]]) {
    constexpr sampler texture_sampler(address::repeat, filter::linear);
    float2 point_a = in.uv * float2(2.3f, 1.7f) + frame_phase * float2(0.21f, -0.37f);
    float2 point_b = in.uv.yx * float2(1.1f, 2.9f) + frame_phase * float2(-0.42f, 0.28f);
    float3 color_a = float3(0.0f);
    float3 color_b = float3(0.0f);

    // Independent sample chains allow both texture lookups to be in flight.
    for (ushort pass = 0; pass < 24; ++pass) {
        float3 a = input.sample(texture_sampler, point_a).rgb;
        float3 b = input.sample(texture_sampler, point_b).rgb;
        point_a = fma(point_a, float2(1.023f), a.rg * 0.23f - a.gb * 0.18f);
        point_b = fma(point_b, float2(1.019f), b.bg * 0.21f - b.gr * 0.15f);
        color_a = fma(color_a, float3(0.92f), a * (0.034f + 0.046f * a.zxy));
        color_b = fma(color_b, float3(0.91f), b * (0.038f + 0.041f * b.yzx));
    }

    return float4(fma(color_a, float3(0.78f), color_b * 0.65f) + color_a * color_b, 1.0f);
}

fragment float4 stress_resolve(StressVertex in [[stage_in]],
                               texture2d<float> input [[texture(0)]],
                               constant float &frame_phase [[buffer(0)]]) {
    constexpr sampler texture_sampler(address::clamp_to_edge, filter::linear);
    float2 pixel = 1.0f / float2(input.get_width(), input.get_height());
    float3 center = input.sample(texture_sampler, in.uv).rgb;
    float3 horizontal = center;
    float3 vertical = center;

    for (ushort tap = 1; tap <= 8; ++tap) {
        float2 offset = pixel * (float(tap) * (2.3f + frame_phase * 0.3f));
        float3 east = input.sample(texture_sampler, in.uv + float2(offset.x, offset.y * 0.31f)).rgb;
        float3 west = input.sample(texture_sampler, in.uv - float2(offset.x, offset.y * 0.31f)).rgb;
        float3 north = input.sample(texture_sampler, in.uv + float2(offset.x * 0.43f, -offset.y)).rgb;
        float3 south = input.sample(texture_sampler, in.uv - float2(offset.x * 0.43f, -offset.y)).rgb;
        horizontal = fma(horizontal, float3(0.87f), east * west + (east + west) * 0.19f);
        vertical = fma(vertical, float3(0.86f), north * south + (north + south) * 0.18f);
    }

    float3 color = fma(horizontal, float3(0.44f), vertical * 0.41f);
    return float4(saturate(fma(center, float3(0.22f), color * (1.17f - color * 0.21f))), 1.0f);
}
