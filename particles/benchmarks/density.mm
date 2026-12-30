#include "ParticleLab.hpp"
#include <array>
#include <iomanip>
#include <iostream>

namespace {
constexpr std::array<Path, 3> paths{Path::Compute, Path::SplitCompact, Path::Compact};
constexpr int warmup = 12;
constexpr int repeats = 90;

// Hold geometry, RGB and time constant; vary only source coverage. Using a
// single timeline frame avoids conflating particle density with dispersion.
Texture source(id<MTLDevice> device, unsigned percent) {
    constexpr unsigned side = 100;
    auto image = makeTexture(device, side, side, true);
    std::vector<uint8_t> pixels(side * side * 4);
    for (unsigned i = 0; i < side * side; ++i) {
        pixels[4 * i] = uint8_t(i);
        pixels[4 * i + 1] = uint8_t(i * 17);
        pixels[4 * i + 2] = uint8_t(i * 73);
        pixels[4 * i + 3] = (i * 37 + (i / side) * 11) % 100 < percent ? 255 : 0;
    }
    [image replaceRegion:MTLRegionMake2D(0, 0, side, side)
             mipmapLevel:0
               withBytes:pixels.data()
             bytesPerRow:4 * side];
    return image;
}

void measure(ParticleLab &lab, unsigned percent) {
    constexpr float t = .49f;
    lab.reset(source(lab.device(), percent));
    lab.render(capacity, t, Path::Compute);
    const auto reference = lab.pixels();
    lab.render(capacity, t, Path::SplitCompact);
    const auto active = lab.selectedCount();
    require(lab.pixels() == reference, "split compaction changed image");
    lab.render(capacity, t, Path::Compact);
    require(lab.selectedCount() == active && lab.pixels() == reference,
            "fused compaction changed output");
    if (percent == 0 || percent == 100) {
        require(active == (percent == 0 ? 0 : capacity), "incorrect endpoint count");
    }
    for (int round = -warmup; round < repeats; ++round) {
        @autoreleasepool {
            std::array<TimeSample, 3> times;
            for (size_t offset = 0; offset < paths.size(); ++offset) {
                const size_t index = (round + warmup + offset) % paths.size();
                times[index] = lab.render(capacity, t, paths[index]);
            }
            if (round < 0) {
                continue;
            }
            std::cout << percent << ',' << active << ',' << round;
            for (auto sample : times) {
                require(std::isfinite(sample.gpuMs) && sample.gpuMs > 0, "GPU time unavailable");
                std::cout << ',' << sample.gpuMs;
            }
            std::cout << '\n';
        }
    }
}
} // namespace

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 2, "usage: density PROJECT_ROOT");
            auto gpu = MTLCreateSystemDefaultDevice();
            require(gpu != nil, "no Metal device available");
            ParticleLab lab(gpu, compileParticles(gpu, argv[1]));
            std::cout << std::fixed << std::setprecision(9)
                      << "coverage_pct,active,round,direct_ms,split_ms,fused_ms\n";
            for (unsigned percent : {0u, 10u, 50u, 90u, 100u}) {
                measure(lab, percent);
            }
            std::cout.flush();
            require(std::cout.good(), "failed to write density samples");
        } catch (const std::exception &error) {
            std::cerr << error.what() << '\n';
            return 1;
        }
    }
}
