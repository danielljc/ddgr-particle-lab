#include "StableSelection.hpp"
#include <algorithm>
#include <stdexcept>

namespace {
constexpr uint32_t blockSize = StableSelection::blockSize;
constexpr size_t stride = sizeof(uint32_t);
static_assert(sizeof(MTLDrawPrimitivesIndirectArguments) == 4 * stride);
static_assert(offsetof(MTLDrawPrimitivesIndirectArguments, instanceCount) == stride);

uint32_t blockCount(uint32_t count) {
    return (count + blockSize - 1) / blockSize;
}

using Pipeline = id<MTLComputePipelineState>;
Pipeline makePipeline(id<MTLDevice> device, id<MTLLibrary> library, NSString *name) {
    auto function = [library newFunctionWithName:name];
    require(function != nil, "missing selection kernel " + std::string(name.UTF8String));
    NSError *error = nil;
    auto pipeline = [device newComputePipelineStateWithFunction:function error:&error];
    if (!pipeline) {
        throw std::runtime_error(error.localizedDescription.UTF8String
                                     ?: "compute pipeline failure");
    }
    require(pipeline.maxTotalThreadsPerThreadgroup >= blockSize,
            "unsupported selection group size");
    return pipeline;
}

void dispatch(Command command, Pipeline pipeline, uint32_t count, NSArray<id<MTLBuffer>> *buffers,
              uint32_t groups) {
    auto encoder = [command computeCommandEncoder];
    require(encoder != nil, "selection encoder allocation failed");
    encoder.label = pipeline.label;
    [encoder setComputePipelineState:pipeline];
    [encoder setBytes:&count length:sizeof(count) atIndex:0];
    for (NSUInteger i = 0; i < buffers.count; ++i) {
        [encoder setBuffer:buffers[i] offset:0 atIndex:i + 1];
    }
    [encoder dispatchThreadgroups:MTLSizeMake(groups, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(blockSize, 1, 1)];
    [encoder endEncoding];
}
} // namespace

StableSelection::Storage::Storage(id<MTLDevice> device, uint32_t limit) : limit_(limit) {
    if (!limit || limit > maxItems) {
        throw std::invalid_argument("selection capacity outside supported range");
    }
    offsets_ = makeBuffer(device, limit * stride, MTLResourceStorageModePrivate);
    totals_ = makeBuffer(device, blockCount(limit) * stride, MTLResourceStorageModePrivate);
    indices_ = makeBuffer(device, limit * stride, MTLResourceStorageModePrivate);
    arguments_ = makeBuffer(device, sizeof(MTLDrawPrimitivesIndirectArguments),
                            MTLResourceStorageModePrivate);
}

size_t StableSelection::Storage::bytes() const {
    return offsets_.length + totals_.length + indices_.length + arguments_.length;
}

StableSelection::StableSelection(id<MTLDevice> device, id<MTLLibrary> library)
    : local_(makePipeline(device, library, @"scanMask")),
      blocks_(makePipeline(device, library, @"scanBlockCounts")),
      scatter_(makePipeline(device, library, @"scatterIndices")) {}

void StableSelection::encode(Command command, Buffer mask, uint32_t count, const Storage &s) const {
    if (!command || !mask || command.device != local_.device || mask.device != local_.device ||
        s.indices_.device != local_.device || count > s.limit_ || count > mask.length / stride ||
        mask == s.indices_ || mask == s.arguments_) {
        throw std::invalid_argument("invalid selection inputs");
    }
    // Even an empty input must overwrite the previous frame's indirect arguments.
    const uint32_t groups = blockCount(count);
    if (groups) {
        dispatch(command, local_, count, @[ mask, s.offsets_, s.totals_ ], groups);
    }
    dispatch(command, blocks_, groups, @[ s.totals_, s.arguments_ ], 1);
    if (groups) {
        dispatch(command, scatter_, count, @[ mask, s.offsets_, s.totals_, s.indices_ ], groups);
    }
}
