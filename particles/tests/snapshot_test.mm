#include "ParticleLab.hpp"
#include <array>
#include <iostream>
#include <random>

namespace {
struct Fixture {
    unsigned columns;
    unsigned rows;
    uint32_t seed;
};

struct Pixel {
    uint8_t red, green, blue, alpha;
};
static_assert(sizeof(Pixel) == 4);

std::vector<Pixel> makePixels(Fixture fixture) {
    std::mt19937 rng(fixture.seed);
    std::vector<Pixel> pixels(fixture.columns * fixture.rows);
    constexpr std::array<uint8_t, 6> opacity{0, 1, 32, 128, 254, 255};
    for (auto &pixel : pixels) {
        pixel = {static_cast<uint8_t>(rng()), static_cast<uint8_t>(rng()),
                 static_cast<uint8_t>(rng()), opacity[rng() % opacity.size()]};
    }
    return pixels;
}

void compareSourceTexels(ParticleLab &lab, Fixture fixture, const std::vector<Pixel> &pixels) {
    auto *seeds = static_cast<const Origin *>(lab.origins().contents);
    for (size_t i = 0; i < capacity; ++i) {
        const auto &seed = seeds[i];
        const auto x = static_cast<unsigned>(seed.uv.x * fixture.columns);
        const auto y = static_cast<unsigned>(seed.uv.y * fixture.rows);
        require(x < fixture.columns && y < fixture.rows, "seed mapped outside source");
        const Pixel p = pixels[y * fixture.columns + x];
        const float4 expected{float(p.red), float(p.green), float(p.blue), float(p.alpha)};
        auto delta = simd_abs(seed.tint * 255.f - expected);
        require(simd_all(delta <= .002f), "captured colour differs from source texel");
    }
}

// The CPU oracle uses an explicit rectangle intersection instead of the shader predicate.
uint32_t countContributions(ParticleLab &lab, uint32_t count, float progress) {
    const auto frame = lab.frame(count, progress);
    const auto *seeds = static_cast<const Origin *>(lab.origins().contents);
    uint32_t result = 0;
    for (uint32_t i = 0; i < count; ++i) {
        const auto sprite = evaluate(seeds[i], frame);
        if (sprite.opacity <= 0) {
            continue;
        }
        const float left = std::max(0.f, sprite.pixel.x - sprite.radius);
        const float top = std::max(0.f, sprite.pixel.y - sprite.radius);
        const float right = std::min(float(width), sprite.pixel.x + sprite.radius);
        const float bottom = std::min(float(height), sprite.pixel.y + sprite.radius);
        if (left < right && top < bottom) {
            ++result;
        }
    }
    return result;
}

void checkSnapshot(ParticleLab &lab, Fixture fixture) {
    const auto pixels = makePixels(fixture);
    auto texture = makeTexture(lab.device(), fixture.columns, fixture.rows, true);
    [texture replaceRegion:MTLRegionMake2D(0, 0, fixture.columns, fixture.rows)
               mipmapLevel:0
                 withBytes:pixels.data()
               bytesPerRow:fixture.columns * sizeof(Pixel)];
    lab.reset(texture);
    compareSourceTexels(lab, fixture, pixels);
    for (auto count : {257u, 10000u, capacity}) {
        for (auto progress : {.125f, .375f, .5f, .625f, .875f}) {
            @autoreleasepool {
                const auto expected = countContributions(lab, count, progress);
                lab.render(count, progress, Path::Compute);
                const auto image = lab.pixels();
                lab.render(count, progress, Path::Compact);
                require(lab.selectedCount() == expected, "incorrect visible subset");
                require(lab.pixels() == image, "alpha layers changed after selection");
            }
        }
    }
}

// A direct and an indirect draw could share the same blending bug. Use
// overlapping layers from different scan blocks with a known source-over result.
void checkLayerOrder(ParticleLab &lab) {
    auto clear = makeTexture(lab.device(), 1, 1, true);
    Pixel transparent{};
    [clear replaceRegion:MTLRegionMake2D(0, 0, 1, 1)
             mipmapLevel:0
               withBytes:&transparent
             bytesPerRow:4];
    lab.reset(clear);
    auto *seeds = static_cast<Origin *>(lab.origins().contents);
    seeds[0] = {{.5f, .5f}, .8f, 0, {1, 0, 0, .5f}};
    seeds[256] = seeds[0];
    seeds[256].tint = {0, 0, 1, .5f};
    for (int order = 0; order < 2; ++order) {
        // At t=.4 both seeds are on the full-opacity plateau. At least one
        // pixel centre lies inside the flat core. Background RGB is (12,18,32).
        lab.render(257, .4f, Path::Compact);
        require(lab.selectedCount() == 2, "overlap fixture count mismatch");
        auto pixels = lab.pixels();
        size_t peak = 0;
        for (size_t i = 4; i < pixels.size(); i += 4) {
            if (pixels[i] + pixels[i + 2] > pixels[peak] + pixels[peak + 2]) {
                peak = i;
            }
        }
        // 0.25 * background + 0.25 * first + 0.5 * second, in byte units.
        int red = order == 0 ? 67 : 131;
        int blue = order == 0 ? 136 : 72;
        require(std::abs(int(pixels[peak]) - red) <= 1 &&
                    std::abs(int(pixels[peak + 1]) - 5) <= 1 &&
                    std::abs(int(pixels[peak + 2]) - blue) <= 1 && pixels[peak + 3] == 255,
                "source-over colour or order mismatch");
        std::swap(seeds[0], seeds[256]);
    }
}

void checkInvalidTexture(ParticleLab &lab) {
    const auto source = lab.snapshot();
    const auto origins = lab.origins();
    auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                   width:3
                                                                  height:5
                                                               mipmapped:NO];
    desc.usage = MTLTextureUsageShaderRead;
    auto wrongFormat = [lab.device() newTextureWithDescriptor:desc];
    require(wrongFormat != nil, "fixture allocation failed");
    try {
        lab.reset(wrongFormat);
    } catch (const std::runtime_error &) {
        require(lab.snapshot() == source && lab.origins() == origins,
                "invalid format partially replaced snapshot");
        return;
    }
    throw std::runtime_error("unsupported texture format accepted");
}
} // namespace

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 2, "usage: snapshot-test PROJECT_ROOT");
            auto gpu = MTLCreateSystemDefaultDevice();
            require(gpu != nil, "Metal unavailable");
            ParticleLab lab(gpu, compileParticles(gpu, argv[1]));
            checkLayerOrder(lab);
            const Fixture cases[] = {{1, 31, 101}, {37, 1, 102}, {19, 23, 103}, {197, 131, 104}};
            for (const auto &fixture : cases) {
                checkSnapshot(lab, fixture);
                checkInvalidTexture(lab);
            }
            std::cout << "PASS 200000 source texels and 60 mixed-alpha image comparisons\n";
        } catch (const std::exception &error) {
            std::cerr << error.what() << '\n';
            return 1;
        }
    }
}
