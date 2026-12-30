#include <metal_stdlib>
using namespace metal;

// A separate 2D workload. Same host dispatcher, distinct bindings and geometry.
kernel void transformPoints(constant uint &count [[buffer(0)]], constant float4 &scaleOffset [[buffer(1)]],
                            device const float2 *input [[buffer(2)]], device float2 *out [[buffer(3)]],
                            uint i [[thread_position_in_grid]]) {
    if (i < count) out[i] = input[i] * scaleOffset.xy + scaleOffset.zw;
}
