#include "Motion.h"

uint mixBits(uint x) {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    return x ^ (x >> 16);
}
float fraction(uint x) { return float(mixBits(x) >> 8) / 16777216.f; }

kernel void captureOrigins(constant uint &count [[buffer(0)]], device Origin *out [[buffer(2)]],
                           texture2d<float, access::read> source [[texture(0)]],
                           uint i [[thread_position_in_grid]]) {
    if (i >= count) return;
    Origin s;
    s.uv = float2(fraction(4*i), fraction(4*i+1));
    s.lift = fraction(4*i+2);
    s.phase = 6.283185f * fraction(4*i+3);
    s.tint = source.read(uint2(s.uv * float2(source.get_width(), source.get_height())));
    out[i] = s;
}

kernel void simulate(constant uint &count [[buffer(0)]], constant Frame &f [[buffer(1)]],
                     device const Origin *origins [[buffer(2)]], device Sprite *out [[buffer(3)]],
                     uint i [[thread_position_in_grid]]) {
    if (i < count) out[i] = evaluate(origins[i], f);
}

constant float2 corners[] = {float2(0,0), float2(1,0), float2(0,1), float2(1,1)};
float4 clip(float2 pixel, float2 viewport) {
    return float4(pixel / viewport * float2(2,-2) + float2(-1,1), 0, 1);
}
struct Varying { float4 position [[position]]; float2 uv; float4 color; };
vertex Varying sourceVertex(uint v [[vertex_id]], constant Frame &f [[buffer(0)]]) {
    return {clip(f.corner + f.tile * corners[v], f.viewport), corners[v], float4(1)};
}
fragment float4 sourceFragment(Varying v [[stage_in]], texture2d<float> source [[texture(0)]],
                               constant Frame &f [[buffer(0)]]) {
    constexpr sampler nearest(coord::normalized, address::clamp_to_edge, filter::nearest);
    float4 color = source.sample(nearest, v.uv);
    float age = (f.progress - releaseTime(v.uv)) / 0.50f;
    float a = color.a * (1.f - smooth01(age / 0.10f));
    return float4(color.rgb * a, a);
}
vertex Varying spriteVertex(uint v [[vertex_id]], uint i [[instance_id]],
                            constant Frame &f [[buffer(0)]], device const Sprite *sprites [[buffer(1)]]) {
    Sprite s = sprites[i];
    float2 uv = corners[v] * 2.f - 1.f;
    return {clip(s.pixel + uv * s.radius, f.viewport), uv, float4(s.tint.rgb, s.opacity)};
}
fragment float4 spriteFragment(Varying v [[stage_in]]) {
    float a = v.color.a * (1.f - smoothstep(0.25f, 1.f, dot(v.uv, v.uv)));
    return float4(v.color.rgb * a, a);
}

// Fused alternative for single-consumer, independent trajectories.
vertex Varying fusedVertex(uint v [[vertex_id]], uint i [[instance_id]],
                           constant Frame &f [[buffer(0)]], device const Origin *origins [[buffer(1)]]) {
    Sprite s = evaluate(origins[i], f);
    float2 uv = corners[v] * 2.f - 1.f;
    return {clip(s.pixel + uv * s.radius, f.viewport), uv, float4(s.tint.rgb, s.opacity)};
}

// Keep partial coverage at viewport edges. No opacity threshold: even a faint
// contribution may change an 8-bit target after blending with its neighbours.
inline uint visibleMask(Sprite s, float2 viewport) {
    bool intersects = all(s.pixel + s.radius > 0.f) && all(s.pixel - s.radius < viewport);
    return s.opacity > 0.f && intersects ? 1u : 0u;
}

// Emit state and mask from the same register value. The compact draw still
// reads the full sprite record, and a diagnostic caller can inspect every item.
kernel void simulateVisible(constant uint &count [[buffer(0)]],
                            constant Frame &f [[buffer(1)]],
                            device const Origin *origins [[buffer(2)]],
                            device Sprite *out [[buffer(3)]],
                            device uint *mask [[buffer(4)]],
                            uint i [[thread_position_in_grid]]) {
    if (i >= count) return;
    Sprite state = evaluate(origins[i], f);
    out[i] = state;
    mask[i] = visibleMask(state, f.viewport);
}

kernel void markVisible(constant uint &count [[buffer(0)]],
                        constant Frame &f [[buffer(1)]],
                        device const Sprite *sprites [[buffer(2)]],
                        device uint *mask [[buffer(3)]],
                        uint i [[thread_position_in_grid]]) {
    if (i >= count) return;
    mask[i] = visibleMask(sprites[i], f.viewport);
}

vertex Varying selectedVertex(uint v [[vertex_id]], uint i [[instance_id]],
                              constant Frame &f [[buffer(0)]],
                              device const Sprite *sprites [[buffer(1)]],
                              device const uint *indices [[buffer(2)]]) {
    Sprite s = sprites[indices[i]];
    float2 uv = corners[v] * 2.f - 1.f;
    return {clip(s.pixel + uv * s.radius, f.viewport), uv, float4(s.tint.rgb, s.opacity)};
}
