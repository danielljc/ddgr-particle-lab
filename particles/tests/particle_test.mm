#include "ParticleLab.hpp"
#include <cstring>
#include <iomanip>
#include <iostream>

float checkState(ParticleLab &lab) {
    const auto f = lab.frame(capacity, .46f);
    auto audit =
        makeBuffer(lab.device(), (capacity + 1) * sizeof(Sprite), MTLResourceStorageModeShared);
    std::memset(audit.contents, 0xA5, audit.length);
    auto cmd = [lab.queue() commandBuffer];
    lab.encodeSimulation(cmd, audit, capacity, f.progress);
    finish(cmd);
    const auto *seed = static_cast<const Origin *>(lab.origins().contents);
    const auto *actual = static_cast<const Sprite *>(audit.contents);
    float maxError = 0;
    for (uint32_t i = 0; i < capacity; ++i) {
        Sprite expected = evaluate(seed[i], f);
        float error = simd_reduce_max(simd_abs(actual[i].pixel - expected.pixel));
        require(std::isfinite(error) && error < .002f &&
                    std::abs(actual[i].radius - expected.radius) < .0001f &&
                    std::abs(actual[i].opacity - expected.opacity) < .0001f &&
                    simd_all(actual[i].tint == expected.tint),
                "CPU/GPU state disagreement");
        maxError = std::max(maxError, error);
    }
    const auto *guard = reinterpret_cast<const uint8_t *>(actual + capacity);
    for (size_t i = 0; i < sizeof(Sprite); ++i) {
        require(guard[i] == 0xA5, "particle tail overwritten");
    }
    return maxError;
}
void checkAnimation(ParticleLab &lab) {
    lab.render(capacity, 0, Path::Compute);
    auto start = lab.pixels();
    lab.render(capacity, .46f, Path::Compute);
    auto middle = lab.pixels();
    lab.render(capacity, 1, Path::Compute);
    auto end = lab.pixels();
    size_t initialInk = 0, escaped = 0;
    for (unsigned y = 0; y < height; ++y) {
        for (unsigned x = 0; x < width; ++x) {
            const size_t k = 4 * (y * width + x);
            require(end[k] == 12 && end[k + 1] == 18 && end[k + 2] == 32 && end[k + 3] == 255,
                    "residual after deletion");
            initialInk += std::memcmp(&start[k], &end[k], 4) != 0;
            if (x >= 112 + tile || y < 88) {
                escaped += std::memcmp(&middle[k], &end[k], 4) != 0;
            }
        }
    }
    require(initialInk > tile * tile * .9 && escaped > 100,
            "missing thumbnail or released particles");
    for (auto path : {Path::Cpu, Path::Vertex}) {
        lab.render(capacity, .46f, path);
        auto other = lab.pixels();
        size_t deviations = 0;
        for (size_t i = 0; i < middle.size(); ++i) {
            deviations += std::abs(int(middle[i]) - int(other[i])) > 2;
        }
        require(deviations < 100, "control path image differs from compute path");
    }
    lab.render(capacity, .46f, Path::Compute);
    require(lab.pixels() == middle, "random access/replay changed middle frame");
    lab.render(capacity, 0, Path::Compute);
    require(lab.pixels() == start, "reset left stale particles");
    lab.render(0, 1, Path::Compute);
    require(lab.pixels() == end, "zero particle terminal frame");
    for (float t : {-0.1f, 1.1f, NAN}) {
        try {
            (void)lab.frame(1, t);
        } catch (const std::runtime_error &) {
            continue;
        }
        throw std::runtime_error("invalid progress accepted");
    }
    try {
        (void)lab.frame(capacity + 1, 0);
    } catch (const std::runtime_error &) {
        return;
    }
    throw std::runtime_error("excess particle count accepted");
}
void checkReplacementAndPeak(ParticleLab &lab) {
    auto first = lab.snapshot();
    lab.render(capacity, .49f, Path::Compute);
    auto imageA = lab.pixels();
    auto second = makeTexture(lab.device(), 1, 1, true);
    const uint8_t gold[] = {250, 180, 50, 255};
    [second replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:gold bytesPerRow:4];
    lab.reset(second);
    lab.render(capacity, .49f, Path::Compact);
    require(lab.selectedCount() == capacity, "opaque stress count mismatch");
    require(lab.pixels() != imageA, "replacement retained previous image");
    auto readback =
        makeBuffer(lab.device(), capacity * sizeof(Sprite), MTLResourceStorageModeShared);
    auto cmd = [lab.queue() commandBuffer];
    auto blit = [cmd blitCommandEncoder];
    [blit copyFromBuffer:lab.lastFrame().sprites
             sourceOffset:0
                 toBuffer:readback
        destinationOffset:0
                     size:readback.length];
    [blit endEncoding];
    finish(cmd);
    const auto *s = static_cast<const Sprite *>(readback.contents);
    for (uint32_t i = 0; i < capacity; ++i) {
        require(s[i].opacity > 0 && s[i].pixel.x >= 0 && s[i].pixel.x < width &&
                    s[i].pixel.y >= 0 && s[i].pixel.y < height && s[i].tint.x > .97f,
                "50K stress: noncontributing, offscreen or stale instance");
    }
    bool rejected = false;
    try {
        lab.reset(lab.lastFrame().target);
    } catch (const std::runtime_error &) {
        rejected = true;
    }
    require(rejected && lab.snapshot() == second, "invalid replacement corrupted scene");
    lab.reset(first);
    lab.render(capacity, .49f, Path::Compute);
    require(lab.pixels() == imageA, "repeated deletion retained a stale snapshot");
}

void checkEdges(ParticleLab &lab) {
    struct Sample {
        float x, y, alpha;
        uint32_t kept;
    };
    const Sample cases[] = {{0, 0, 1, 1},           {0, 0, 0, 0},
                            {-1, 20, 1, 0},         {-.9f, 20, 1, 1},
                            {width + 1, 10, 1, 0},  {width + .9f, 10, 1, 1},
                            {10, -1, 1, 0},         {10, -.9f, 1, 1},
                            {15, height + 1, 1, 0}, {10, height + .9f, 1, 1},
                            {30, 30, .000001f, 1}};
    constexpr auto count = std::size(cases);
    auto input = makeBuffer(lab.device(), count * sizeof(Sprite), MTLResourceStorageModeShared);
    auto output = makeBuffer(lab.device(), count * sizeof(uint32_t), MTLResourceStorageModeShared);
    auto *sprites = static_cast<Sprite *>(input.contents);
    for (size_t i = 0; i < count; ++i) {
        sprites[i] = {{cases[i].x, cases[i].y}, 1, cases[i].alpha, {1, 1, 1, 1}};
    }
    auto cmd = [lab.queue() commandBuffer];
    lab.encodeMask(cmd, input, output, count, lab.frame(count, .5f));
    finish(cmd);
    auto *mask = static_cast<const uint32_t *>(output.contents);
    for (size_t i = 0; i < count; ++i) {
        require(mask[i] == cases[i].kept, "partial coverage misclassified");
    }
}

void compareIndirect(ParticleLab &lab) {
    for (auto count : {50000u, 0u, 1u, 255u, 256u, 257u, 2000u, 49999u}) {
        for (float t : {0.f, .15f, .49f, .75f, .9f, 1.f}) {
            @autoreleasepool {
                lab.render(count, t, Path::Compute);
                const auto reference = lab.pixels();
                lab.render(count, t, Path::Compact);
                require(lab.pixels() == reference, "compaction changed the image");
                auto selected = lab.selectedCount();
                require(selected <= count, "indirect draw exceeds capacity");
                if (t == 0 || t == 1 || count == 0) {
                    require(selected == 0, "stale draw count after empty frame");
                }
                if (count == capacity && t == .9f) {
                    require(selected > 0 && selected < count / 2, "unexpected tail density");
                }
            }
        }
    }
    lab.render(0, 1, Path::Compute);
    bool rejected = false;
    try {
        (void)lab.selectedCount();
    } catch (const std::runtime_error &) {
        rejected = true;
    }
    require(rejected, "stale indirect diagnostics");
}

void checkTransparentReplacement(ParticleLab &lab) {
    auto original = lab.snapshot();
    auto transparent = makeTexture(lab.device(), 1, 1, true);
    const uint8_t rgba[] = {255, 255, 255, 0};
    [transparent replaceRegion:MTLRegionMake2D(0, 0, 1, 1)
                   mipmapLevel:0
                     withBytes:rgba
                   bytesPerRow:4];
    lab.reset(transparent);
    lab.render(capacity, .49f, Path::Compact);
    require(lab.selectedCount() == 0, "transparent snapshot emitted particles");
    auto empty = lab.pixels();
    lab.reset(original);
    lab.render(capacity, 1, Path::Compact);
    require(lab.pixels() == empty, "transparent source changed background");
}

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 2, "usage: particle-test PROJECT_ROOT");
            auto gpu = MTLCreateSystemDefaultDevice();
            require(gpu != nil, "no Metal device available");
            ParticleLab lab(gpu, compileParticles(gpu, argv[1]));
            const auto error = checkState(lab);
            checkAnimation(lab);
            checkReplacementAndPeak(lab);
            checkEdges(lab);
            compareIndirect(lab);
            checkTransparentReplacement(lab);
            std::cout << "PASS 48 direct/indirect frame comparisons and viewport edges\n";
            std::cout << "device=" << gpu.name.UTF8String << "\nos="
                      << NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String
                      << "\nmax_state_position_error_px=" << std::setprecision(9) << error
                      << "\nopaque_stress_positive_alpha_inside_view=50000\nvalidation=PASS\n";

        } catch (const std::exception &e) {
            std::cerr << e.what() << '\n';
            return 1;
        }
        return 0;
    }
}
