#include <metal_stdlib>
using namespace metal;

// A separate 2D workload. Same host dispatcher, distinct bindings and geometry.
kernel void transformPoints(constant uint &count [[buffer(0)]], constant float4 &scaleOffset [[buffer(1)]],
                            device const float2 *input [[buffer(2)]], device float2 *out [[buffer(3)]],
                            uint i [[thread_position_in_grid]]) {
    if (i < count) out[i] = input[i] * scaleOffset.xy + scaleOffset.zw;
}

// Independent 2D consumer: retain nonempty quads intersecting a damage rectangle.
// Coordinates are half-open [left, right) x [top, bottom) in target pixels.
kernel void clipQuads(constant uint &count [[buffer(0)]],
                      constant float4 &damage [[buffer(1)]],
                      device const float4 *bounds [[buffer(2)]],
                      device uint *flags [[buffer(3)]],
                      uint i [[thread_position_in_grid]]) {
    if (i >= count) return;
    float4 rect = bounds[i];
    float2 lo = max(rect.xy, damage.xy);
    float2 hi = min(rect.zw, damage.zw);
    flags[i] = all(isfinite(rect)) && all(isfinite(damage)) && all(lo < hi) ? 1u : 0u;
}
