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
    : local_(Dispatch1D::withLayout(
          device, library, @"scanMask",
          {.buffers = {{stride}, {stride}, {stride, Dispatch1D::Extent::Groups}},
           .groupWidth = blockSize})),
      blocks_(Dispatch1D::withLayout(
          device, library, @"scanBlockCounts",
          {.buffers = {{stride},
                       {sizeof(MTLDrawPrimitivesIndirectArguments), Dispatch1D::Extent::Single}},
           .groupWidth = blockSize,
           .singleGroup = true})),
      scatter_(Dispatch1D::withLayout(
          device, library, @"scatterIndices",
          {.buffers = {{stride}, {stride}, {stride, Dispatch1D::Extent::Groups}, {stride}},
           .groupWidth = blockSize})) {}

void StableSelection::encode(Command command, Buffer mask, uint32_t count, const Storage &s) const {
    if (!mask || count > s.limit_ || mask == s.indices_ || mask == s.arguments_) {
        throw std::invalid_argument("invalid selection inputs");
    }
    local_.encode(command, count, @[ mask, s.offsets_, s.totals_ ]);
    // Run the middle group even when the item grid is empty: reset the draw count.
    blocks_.encode(command, blockCount(count), @[ s.totals_, s.arguments_ ]);
    scatter_.encode(command, count, @[ mask, s.offsets_, s.totals_, s.indices_ ]);
}
