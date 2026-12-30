#include "Dispatch1D.hpp"
#include "MetalSupport.hpp"
#include <iostream>
#include <simd/simd.h>
using float2 = simd_float2;
using float4 = simd_float4;

void expectInvalid(const auto &work) {
    try {
        work();
    } catch (const std::invalid_argument &) {
        return;
    }
    throw std::runtime_error("invalid bindings were accepted");
}
void checkGeneric(id<MTLDevice> device, id<MTLCommandQueue> queue, const Dispatch1D &transform) {
    // Sentinel cells prove tail threads do not write beyond the logical item count.
    constexpr uint32_t size = 130;
    auto a = makeBuffer(device, size * sizeof(float2), MTLResourceStorageModeShared);
    auto b = makeBuffer(device, size * sizeof(float2), MTLResourceStorageModeShared);
    auto *in = static_cast<float2 *>(a.contents);
    auto *out = static_cast<float2 *>(b.contents);
    const float4 settings = {2, 3, 7, -2};
    for (uint32_t n : {0u, 1u, 31u, 32u, 33u, 63u, 64u, 65u, 129u}) {
        for (uint32_t i = 0; i < size; ++i) {
            in[i] = {float(i), float(i + 1)};
            out[i] = {-99, -99};
        }
        auto cmd = [queue commandBuffer];
        transform.encode(cmd, n, @[ a, b ], &settings, sizeof(settings));
        finish(cmd);
        for (uint32_t i = 0; i < size; ++i) {
            const float2 want =
                i < n ? float2{2.f * i + 7.f, 3.f * (i + 1) - 2.f} : float2{-99, -99};
            require(simd_all(out[i] == want), "2D transform or tail sentinel failed");
        }
    }
    auto cmd = [queue commandBuffer];
    expectInvalid([&] { transform.encode(cmd, size + 1, @[ a, b ], &settings, sizeof(settings)); });
    expectInvalid([&] { transform.encode(cmd, 1, @[ a, a ], &settings, sizeof(settings)); });
    expectInvalid([&] { transform.encode(cmd, 1, @[ a ], &settings, sizeof(settings)); });
    expectInvalid([&] { transform.encode(cmd, 1, @[ a, b ], &settings, 4); });
    // A valid dispatch still works on the same command after validation rejected bad inputs.
    out[0] = {-99, -99};
    transform.encode(cmd, 1, @[ a, b ], &settings, sizeof(settings));
    finish(cmd);
    require(simd_all(out[0] == float2{7, 1}), "recovery after rejected binding failed");
}

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 2, "usage: dispatch-test SHADER");
            auto gpu = MTLCreateSystemDefaultDevice();
            require(gpu != nil, "no Metal device available");
            auto lib = compileSource(gpu, readFile(argv[1]));
            auto queue = [gpu newCommandQueue];
            Dispatch1D transform(gpu, lib, @"transformPoints", {sizeof(float2), sizeof(float2)},
                                 sizeof(float4));
            expectInvalid([&] { Dispatch1D bad(gpu, lib, @"transformPoints", {0}); });
            expectInvalid([&] { Dispatch1D bad(gpu, lib, @"transformPoints", {8, 8}, 4097); });
            expectInvalid(
                [&] { Dispatch1D bad(gpu, lib, @"transformPoints", std::vector<size_t>(30, 8)); });
            // The host layout must agree with the compiled shader, even when
            // a wrong declaration would still fit the supplied buffers.
            expectInvalid([&] { Dispatch1D bad(gpu, lib, @"transformPoints", {4, 4}, 16); });
            expectInvalid([&] { Dispatch1D bad(gpu, lib, @"transformPoints", {8, 8}, 4); });
            expectInvalid([&] { Dispatch1D bad(gpu, lib, @"transformPoints", {8}, 16); });
            expectInvalid([&] { Dispatch1D bad(gpu, lib, @"transformPoints", {8, 8}, 16, true); });
            checkGeneric(gpu, queue, transform);
            std::cout << "PASS dispatch bindings, bounds, tail guards and recovery\n";
        } catch (const std::exception &e) {
            std::cerr << e.what() << '\n';
            return 1;
        }
        return 0;
    }
}
