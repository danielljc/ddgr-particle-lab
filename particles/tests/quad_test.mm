#include "StableSelection.hpp"
#include <cmath>
#include <iostream>
#include <simd/simd.h>

namespace {
using Rect = simd_float4;
constexpr uint32_t count = 1025;
constexpr size_t argBytes = sizeof(MTLDrawPrimitivesIndirectArguments);

bool overlaps(Rect rect, Rect damage) {
    for (int i = 0; i < 4; ++i) {
        if (!std::isfinite(rect[i]) || !std::isfinite(damage[i])) {
            return false;
        }
    }
    return rect.x < rect.z && rect.y < rect.w && damage.x < damage.z && damage.y < damage.w &&
           rect.x < damage.z && rect.z > damage.x && rect.y < damage.w && rect.w > damage.y;
}

void checkQuads(id<MTLDevice> gpu, id<MTLLibrary> library) {
    auto queue = [gpu newCommandQueue];
    Dispatch1D clip(gpu, library, @"clipQuads", {sizeof(Rect), sizeof(uint32_t)}, sizeof(Rect));
    StableSelection selector(gpu, library);
    StableSelection::Storage storage(gpu, count);
    auto bounds = makeBuffer(gpu, count * sizeof(Rect), MTLResourceStorageModeShared);
    auto flags = makeBuffer(gpu, count * sizeof(uint32_t), MTLResourceStorageModePrivate);
    auto output =
        makeBuffer(gpu, argBytes + count * sizeof(uint32_t), MTLResourceStorageModeShared);
    auto *rects = static_cast<Rect *>(bounds.contents);
    for (uint32_t i = 0; i < count; ++i) {
        const float x = 10.f * (i % 32);
        const float y = 10.f * (i / 32);
        rects[i] = {x, y, x + 12, y + 12};
    }
    rects[0] = {0, 0, 0, 12};
    rects[255] = {12, 3, 2, 8};
    rects[256] = {NAN, 1, 2, 3};
    rects[511] = {0, 1, INFINITY, 3};
    const Rect cases[] = {{0, 0, 512, 512}, {12, 12, 30, 40},  {1, 1, 1, 9},    {1, 0, 2, 321},
                          {0, 0, 1, NAN},   {0, 310, 32, 340}, {-10, -10, 0, 0}};
    for (auto damage : cases) {
        auto cmd = [queue commandBuffer];
        clip.encode(cmd, count, @[ bounds, flags ], &damage, sizeof(damage));
        selector.encode(cmd, flags, count, storage);
        auto copy = [cmd blitCommandEncoder];
        require(copy != nil, "quad readback failed");
        [copy copyFromBuffer:storage.arguments()
                 sourceOffset:0
                     toBuffer:output
            destinationOffset:0
                         size:argBytes];
        [copy copyFromBuffer:storage.indices()
                 sourceOffset:0
                     toBuffer:output
            destinationOffset:argBytes
                         size:count * sizeof(uint32_t)];
        [copy endEncoding];
        finish(cmd);
        auto *args = static_cast<const MTLDrawPrimitivesIndirectArguments *>(output.contents);
        auto *ids = reinterpret_cast<const uint32_t *>(args + 1);
        uint32_t kept = 0;
        for (uint32_t i = 0; i < count; ++i) {
            if (!overlaps(rects[i], damage)) {
                continue;
            }
            require(kept < args->instanceCount && ids[kept] == i, "UI paint order changed");
            ++kept;
        }
        require(args->instanceCount == kept, "incorrect clipped quad count");
    }
}
} // namespace

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 3, "usage: quad-test TRANSFORM SELECTION");
            auto gpu = MTLCreateSystemDefaultDevice();
            require(gpu != nil, "no Metal device available");
            checkQuads(gpu, compileSource(gpu, readFile(argv[1]) + "\n" + readFile(argv[2])));
            std::cout << "PASS GPU damage culling: 7 regions x 1025 quads in paint order\n";
        } catch (const std::exception &error) {
            std::cerr << error.what() << '\n';
            return 1;
        }
    }
}
