#include "StableSelection.hpp"
#include <cstring>
#include <iostream>
#include <random>
#include <vector>

namespace {
constexpr uint32_t limit = StableSelection::maxItems;
constexpr size_t word = sizeof(uint32_t);
using Arguments = MTLDrawPrimitivesIndirectArguments;

struct Fixture {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    StableSelection selection;
    StableSelection::Storage storage;
    Buffer mask;
    Buffer result;

    Fixture(id<MTLDevice> gpu, id<MTLLibrary> library)
        : device(gpu), queue([gpu newCommandQueue]), selection(gpu, library), storage(gpu, limit),
          mask(makeBuffer(gpu, limit * word, MTLResourceStorageModeShared)),
          result(makeBuffer(gpu, sizeof(Arguments) + limit * word, MTLResourceStorageModeShared)) {}

    void compare(uint32_t count, uint32_t pattern) {
        std::mt19937 random(4242 + count);
        auto *flags = static_cast<uint32_t *>(mask.contents);
        std::vector<uint32_t> reference;
        for (uint32_t i = 0; i < count; ++i) {
            switch (pattern) {
            case 0:
                flags[i] = 0;
                break;
            case 1:
                flags[i] = UINT32_MAX;
                break;
            case 2:
                flags[i] = i % 2;
                break;
            case 3:
                flags[i] = (i % 256 == 255 || i % 256 == 0);
                break;
            case 4:
                flags[i] = random() % 13 == 0 ? 7 : 0;
                break;
            default:
                flags[i] = (i + 1 == count);
                break;
            }
            if (flags[i]) {
                reference.push_back(i);
            }
        }
        auto cmd = [queue commandBuffer];
        auto clear = [cmd blitCommandEncoder];
        [clear fillBuffer:storage.indices() range:NSMakeRange(0, limit * word) value:0xFF];
        [clear endEncoding];
        selection.encode(cmd, mask, count, storage);
        auto copy = [cmd blitCommandEncoder];
        [copy copyFromBuffer:storage.arguments()
                 sourceOffset:0
                     toBuffer:result
            destinationOffset:0
                         size:sizeof(Arguments)];
        [copy copyFromBuffer:storage.indices()
                 sourceOffset:0
                     toBuffer:result
            destinationOffset:sizeof(Arguments)
                         size:limit * word];
        [copy endEncoding];
        finish(cmd);
        const auto *args = static_cast<const Arguments *>(result.contents);
        require(args->instanceCount == reference.size(), "wrong selection count");
        require(args->vertexCount == 4 && args->vertexStart == 0 && args->baseInstance == 0,
                "invalid indirect draw arguments");
        const auto *indices = reinterpret_cast<const uint32_t *>(args + 1);
        for (size_t i = 0; i < reference.size(); ++i) {
            require(indices[i] == reference[i], "unstable selection order");
        }
        for (size_t i = reference.size(); i < limit; ++i) {
            require(indices[i] == UINT32_MAX, "write past selected range");
        }
    }

    void rejectInvalidInput() {
        auto reject = [](auto operation) {
            try {
                operation();
            } catch (const std::invalid_argument &) {
                return;
            }
            throw std::runtime_error("accepted invalid selection");
        };
        auto cmd = [queue commandBuffer];
        auto small = makeBuffer(device, word, MTLResourceStorageModeShared);
        reject([&] { StableSelection::Storage invalid(device, 0); });
        reject([&] { StableSelection::Storage invalid(device, limit + 1); });
        reject([&] { selection.encode(cmd, nil, 1, storage); });
        reject([&] { selection.encode(cmd, small, 2, storage); });
        reject([&] { selection.encode(cmd, storage.arguments(), 1, storage); });
        reject([&] { selection.encode(cmd, storage.indices(), 1, storage); });
        reject([&] { selection.encode(cmd, mask, limit + 1, storage); });
        selection.encode(cmd, mask, 0, storage);
        finish(cmd);
    }
};
} // namespace

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 2, "usage: selection-test SHADER");
            auto device = MTLCreateSystemDefaultDevice();
            require(device != nil, "Metal unavailable");
            auto library = compileSource(device, readFile(argv[1]));
            Fixture fixture(device, library);
            fixture.rejectInvalidInput();
            auto kernel = Dispatch1D::withLayout(
                device, library, @"scanMask",
                {.buffers = {{word}, {word}, {word, Dispatch1D::Extent::Groups}},
                 .groupWidth = 256});
            auto offsets = makeBuffer(device, 257 * word, MTLResourceStorageModePrivate);
            auto tooShort = makeBuffer(device, word, MTLResourceStorageModePrivate);
            auto cmd = [fixture.queue commandBuffer];
            bool rejected = false;
            try {
                kernel.encode(cmd, 257, @[ fixture.mask, offsets, tooShort ]);
            } catch (const std::invalid_argument &) {
                rejected = true;
            }
            require(rejected, "second workgroup would overrun scratch");
            kernel.encode(cmd, 256, @[ fixture.mask, offsets, tooShort ]);
            finish(cmd);
            for (auto count :
                 {1u, 2u, 255u, 256u, 257u, 511u, 512u, 513u, 50000u, limit - 1, limit, 0u}) {
                for (uint32_t pattern = 0; pattern < 6; ++pattern) {
                    @autoreleasepool {
                        fixture.compare(count, pattern);
                    }
                }
            }
            std::cout << "PASS stable selection: 72 GPU/CPU comparisons and binding recovery\n";
        } catch (const std::exception &error) {
            std::cerr << error.what() << '\n';
            return 1;
        }
    }
}
