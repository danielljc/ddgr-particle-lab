#pragma once
#include "Dispatch1D.hpp"
#include "Motion.h"
#include "StableSelection.hpp"

constexpr uint32_t capacity = 50000;
constexpr unsigned width = 512, height = 320, tile = 160;
using DrawPipeline = id<MTLRenderPipelineState>;
enum class Path { Cpu, Compute, Vertex, Compact, SplitCompact };
struct TimeSample {
    double cpuMs;
    double gpuMs;
    double elapsedMs;
};

id<MTLLibrary> compileParticles(id<MTLDevice> device, const std::filesystem::path &project);
Texture makeTexture(id<MTLDevice> device, unsigned w, unsigned h, bool snapshot);

// All writable resources of a frame travel together. The queue must finish
// using them before the CPU can reuse this slot or inspect its pixels.
struct FrameResources {
    explicit FrameResources(id<MTLDevice> device);
    FrameResources(const FrameResources &) = delete;
    FrameResources &operator=(const FrameResources &) = delete;
    Buffer sprites;
    Buffer mask;
    StableSelection::Storage selection;
    Texture target;
};

class ParticleLab {
public:
    ParticleLab(id<MTLDevice> gpu, id<MTLLibrary> library);
    ParticleLab(const ParticleLab &) = delete;
    ParticleLab &operator=(const ParticleLab &) = delete;

    // Snapshot content must be immutable until queued draws retire.
    void reset(Texture next);
    Frame frame(uint32_t count, float progress) const;
    TimeSample render(uint32_t count, float progress, Path path);
    std::vector<uint8_t> pixels() const;

    // Inspection is deliberately separate from timed draws.
    uint32_t selectedCount() const;
    id<MTLDevice> device() const {
        return gpu_;
    }
    id<MTLCommandQueue> queue() const {
        return queue_;
    }
    Texture snapshot() const {
        return source_;
    }
    const FrameResources &lastFrame() const {
        return serial_;
    }
    Buffer origins() const {
        return origins_;
    }
    void encodeSimulation(Command command, Buffer output, uint32_t count, float progress) const;
    void encodeMask(Command command, Buffer states, Buffer output, uint32_t count,
                    const Frame &frame) const;

    // Caller owns the command and an exclusive frame slot until completion.
    void encodeGpu(Command command, FrameResources &slot, uint32_t count, float progress,
                   Path path) const;
    std::vector<uint8_t> readPixels(Texture target) const;

private:
    void draw(Command command, const FrameResources &slot, Buffer states, uint32_t count,
              const Frame &frame, DrawPipeline pipeline, bool indirect) const;
    id<MTLDevice> gpu_;
    id<MTLCommandQueue> queue_;
    Dispatch1D capture_;
    Dispatch1D simulation_;
    Dispatch1D visibility_;
    Dispatch1D simulateVisible_;
    StableSelection selector_;
    Buffer origins_;
    Texture source_;
    FrameResources serial_;
    Buffer cpuSprites_;
    DrawPipeline drawSource_;
    DrawPipeline drawSprites_;
    DrawPipeline drawFused_;
    DrawPipeline drawSelected_;
    bool hasSelection_ = false;
};
