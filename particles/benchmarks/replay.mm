#include "ParticleLab.hpp"
#include <array>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <sstream>

namespace fs = std::filesystem;

namespace {
constexpr int warmup = 16;
constexpr int framesPerCycle = 40;
constexpr int cycles = 4;
constexpr int referenceSteps = 48;
constexpr std::array<uint32_t, 3> sizes{2000, 10000, capacity};

struct Variant {
    Path path;
    const char *name;
};
constexpr std::array<Variant, 4> variants{{
    {Path::Cpu, "CPU"},
    {Path::Compute, "compute"},
    {Path::Vertex, "vertex"},
    {Path::Compact, "compact"},
}};

std::ofstream openOutput(const fs::path &path) {
    std::ofstream file;
    file.exceptions(std::ios::badbit | std::ios::failbit);
    file.open(path, std::ios::binary);
    file << std::fixed << std::setprecision(9);
    return file;
}

void saveFrame(const fs::path &dir, int frame, const std::vector<uint8_t> &rgba) {
    std::ostringstream name;
    name << std::setfill('0') << std::setw(2) << frame << ".ppm";
    auto file = openOutput(dir / name.str());
    file << "P6\n" << width << ' ' << height << "\n255\n";
    std::vector<uint8_t> row(3 * width);
    for (unsigned y = 0; y < height; ++y) {
        for (unsigned x = 0; x < width; ++x) {
            auto offset = 4 * (y * width + x);
            std::copy_n(rgba.begin() + offset, 3, row.begin() + 3 * x);
        }
        file.write(reinterpret_cast<const char *>(row.data()), row.size());
    }
    file.close();
}

void verifyFrames(ParticleLab &lab, const fs::path &output) {
    auto frames = output / "frames";
    fs::create_directory(frames);
    auto audit = openOutput(output / "visibility.csv");
    audit << "frame,progress,submitted,selected,changed_pixels\n";
    for (int i = 0; i <= referenceSteps; ++i) {
        @autoreleasepool {
            float t = static_cast<float>(i) / referenceSteps;
            lab.render(capacity, t, Path::Compute);
            const auto direct = lab.pixels();
            lab.render(capacity, t, Path::Compact);
            auto compact = lab.pixels();
            const auto selected = lab.selectedCount();
            require(selected <= capacity, "draw count exceeds input");
            size_t changed = 0;
            for (size_t j = 0; j < direct.size(); j += 4) {
                if (!std::equal(direct.begin() + j, direct.begin() + j + 4, compact.begin() + j)) {
                    ++changed;
                }
            }
            audit << i << ',' << t << ',' << capacity << ',' << selected << ',' << changed << '\n';
            require(changed == 0, "image regression at reference frame " + std::to_string(i));
            saveFrame(frames, i, compact);
        }
    }
    audit.close();
}

void measure(ParticleLab &lab, const fs::path &output) {
    auto samples = openOutput(output / "samples.csv");
    samples << "count,path,frame,progress,cpu_submit_ms,gpu_command_ms,serial_elapsed_ms,order\n";
    for (auto n : sizes) {
        for (int i = -warmup; i < framesPerCycle * cycles; ++i) {
            @autoreleasepool {
                const auto step = (i + framesPerCycle) % framesPerCycle;
                const float t = static_cast<float>(step) / (framesPerCycle - 1);
                // Rotate across cycles too: a fixed progress sees each variant first once.
                const int cycle = i < 0 ? 0 : i / framesPerCycle;
                for (size_t order = 0; order < variants.size(); ++order) {
                    const auto &variant = variants[(step + cycle + order) % variants.size()];
                    const auto time = lab.render(n, t, variant.path);
                    if (i < 0) {
                        continue;
                    }
                    samples << n << ',' << variant.name << ',' << i << ',' << t << ',' << time.cpuMs
                            << ',' << time.gpuMs << ',' << time.elapsedMs << ',' << order << '\n';
                }
            }
        }
    }
    samples.close();
}

void recordEnvironment(ParticleLab &lab, const fs::path &output) {
    const auto &resources = lab.lastFrame();
    auto info = openOutput(output / "device.txt");
    info << "device=" << lab.device().name.UTF8String << '\n'
         << "os=" << NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String << '\n'
         << "viewport=" << width << 'x' << height << '\n'
         << "snapshot=" << tile << 'x' << tile << '\n'
         << "cycles=" << cycles << '\n'
         << "frames_per_cycle=" << framesPerCycle << '\n'
         << "warmup_per_variant=" << warmup << '\n'
         << "selection_bytes_per_slot=" << resources.mask.length + resources.selection.bytes()
         << '\n'
         << "sprite_bytes_per_slot=" << resources.sprites.length << '\n';
    info.close();
}
} // namespace

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 3, "usage: particle-replay PROJECT_ROOT NEW_OUTPUT_DIR");
            fs::path dir(argv[2]);
            require(fs::create_directories(dir), "output directory must be new");
            auto gpu = MTLCreateSystemDefaultDevice();
            require(gpu != nil, "no Metal device available");
            ParticleLab lab(gpu, compileParticles(gpu, argv[1]));
            recordEnvironment(lab, dir);
            verifyFrames(lab, dir);
            measure(lab, dir);
            std::cout << "PASS 49 reference frames and 1920 timed draws\n";
        } catch (const std::exception &error) {
            std::cerr << error.what() << '\n';
            return 1;
        }
    }
}
