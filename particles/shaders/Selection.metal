#include <metal_stdlib>
using namespace metal;

// All lanes, including padding in the last group, participate in every barrier.
// Read the previous round before any lane publishes the next partial sum.
inline uint inclusiveSum(uint value, uint lane, threadgroup uint *scratch) {
    scratch[lane] = value;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint step = 1; step < 256; step <<= 1) {
        uint addend = lane >= step ? scratch[lane - step] : 0;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        scratch[lane] += addend;
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    return scratch[lane];
}

kernel void scanMask(constant uint &count [[buffer(0)]],
                     device const uint *mask [[buffer(2)]],
                     device uint *offsets [[buffer(3)]],
                     device uint *totals [[buffer(4)]],
                     uint i [[thread_position_in_grid]],
                     uint lane [[thread_index_in_threadgroup]],
                     uint group [[threadgroup_position_in_grid]]) {
    threadgroup uint scratch[256];
    uint keep = i < count && mask[i] != 0 ? 1u : 0u;
    uint prefix = inclusiveSum(keep, lane, scratch);
    if (i < count) offsets[i] = prefix - keep;
    if (lane == 255) totals[group] = prefix;
}

kernel void scanBlockCounts(constant uint &groups [[buffer(0)]],
                            device uint *totals [[buffer(2)]],
                            device uint4 *arguments [[buffer(3)]],
                            uint lane [[thread_index_in_threadgroup]]) {
    threadgroup uint scratch[256];
    uint items = lane < groups ? totals[lane] : 0;
    uint prefix = inclusiveSum(items, lane, scratch);
    if (lane < groups) totals[lane] = prefix - items;
    // MTLDrawPrimitivesIndirectArguments: four vertices per triangle strip.
    if (lane == 255) arguments[0] = uint4(4, prefix, 0, 0);
}

kernel void scatterIndices(constant uint &count [[buffer(0)]],
                           device const uint *mask [[buffer(2)]],
                           device const uint *offsets [[buffer(3)]],
                           device const uint *bases [[buffer(4)]],
                           device uint *indices [[buffer(5)]],
                           uint i [[thread_position_in_grid]],
                           uint group [[threadgroup_position_in_grid]]) {
    if (i >= count || mask[i] == 0) return;
    // Unique destinations preserve source order across workgroups and transparent layers.
    uint destination = bases[group] + offsets[i];
    indices[destination] = i;
}
