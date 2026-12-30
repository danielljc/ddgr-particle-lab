#include "ParticleLab.hpp"
#include <array>
#include <chrono>

using Clock = std::chrono::steady_clock;

id<MTLLibrary> compileParticles(id<MTLDevice> device, const std::filesystem::path &project) {
    std::string shader = readFile(project / "shaders/Particles.metal");
    const std::string directive = "#include \"Motion.h\"";
    auto offset = shader.find(directive);
    require(offset != std::string::npos, "particle shader is missing its motion header");
    shader.replace(offset, directive.size(), readFile(project / "include/Motion.h"));
    shader += "\n" + readFile(project / "shaders/Selection.metal");
    return compileSource(device, shader);
}
Texture makeTexture(id<MTLDevice> device, unsigned w, unsigned h, bool snapshot) {
    auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                   width:w
                                                                  height:h
                                                               mipmapped:NO];
    desc.storageMode = snapshot ? MTLStorageModeShared : MTLStorageModePrivate;
    desc.usage = snapshot ? MTLTextureUsageShaderRead : MTLTextureUsageRenderTarget;
    auto texture = [device newTextureWithDescriptor:desc];
    require(texture != nil, "texture allocation failed");
    return texture;
}

// Synthetic photo thumbnail, with real transparent corners, supplied once per deletion.
static Texture makeSnapshot(id<MTLDevice> device) {
    Texture texture = makeTexture(device, tile, tile, true);
    std::vector<uint8_t> pixels(tile * tile * 4);
    for (unsigned y = 0; y < tile; ++y) {
        for (unsigned x = 0; x < tile; ++x) {
            const float u = (x + .5f) / tile, v = (y + .5f) / tile;
            const float dx = std::max(std::abs(u - .5f) - .36f, 0.f);
            const float dy = std::max(std::abs(v - .5f) - .36f, 0.f);
            std::array<float, 3> c{.27f + .60f * v, .31f + .28f * v, .64f + .07f * v};
            if (std::hypot(u - .70f, v - .31f) < .13f) {
                c = {1.f, .83f, .57f};
            }
            if (v > .63f + .12f * std::sin(6.f * u + .2f)) {
                c = {.77f, .50f, .60f};
            }
            if (v > .72f + .14f * std::sin(6.8f * u + 2.1f)) {
                c = {.39f, .35f, .56f};
            }
            if (v > .86f + .07f * std::sin(7.f * u + 3.f)) {
                c = {.20f, .23f, .39f};
            }
            size_t p = 4 * (y * tile + x);
            for (size_t k = 0; k < 3; ++k) {
                pixels[p + k] = uint8_t(std::lround(255 * c[k]));
            }
            pixels[p + 3] = uint8_t(255 * unit((.14f - std::hypot(dx, dy)) * tile + .5f));
        }
    }
    [texture replaceRegion:MTLRegionMake2D(0, 0, tile, tile)
               mipmapLevel:0
                 withBytes:pixels.data()
               bytesPerRow:tile * 4];
    return texture;
}
static DrawPipeline makeDraw(id<MTLDevice> device, id<MTLLibrary> library, NSString *v,
                             NSString *f) {
    auto desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = [library newFunctionWithName:v];
    desc.fragmentFunction = [library newFunctionWithName:f];
    auto color = desc.colorAttachments[0];
    color.pixelFormat = MTLPixelFormatRGBA8Unorm;
    color.blendingEnabled = YES;
    color.sourceRGBBlendFactor = color.sourceAlphaBlendFactor = MTLBlendFactorOne;
    color.destinationRGBBlendFactor = color.destinationAlphaBlendFactor =
        MTLBlendFactorOneMinusSourceAlpha;
    NSError *error = nil;
    auto pipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
    if (!pipeline) {
        throw std::runtime_error(error.localizedDescription.UTF8String);
    }
    return pipeline;
}

FrameResources::FrameResources(id<MTLDevice> device)
    : sprites(makeBuffer(device, capacity * sizeof(Sprite), MTLResourceStorageModePrivate)),
      mask(makeBuffer(device, capacity * sizeof(uint32_t), MTLResourceStorageModePrivate)),
      selection(device, capacity), target(makeTexture(device, width, height, false)) {}

ParticleLab::ParticleLab(id<MTLDevice> gpu, id<MTLLibrary> lib)
    : gpu_(gpu), queue_([gpu newCommandQueue]),
      capture_(gpu, lib, @"captureOrigins", {sizeof(Origin)}, 0, true),
      simulation_(gpu, lib, @"simulate", {sizeof(Origin), sizeof(Sprite)}, sizeof(Frame)),
      visibility_(gpu, lib, @"markVisible", {sizeof(Sprite), sizeof(uint32_t)}, sizeof(Frame)),
      simulateVisible_(gpu, lib, @"simulateVisible",
                       {sizeof(Origin), sizeof(Sprite), sizeof(uint32_t)}, sizeof(Frame)),
      selector_(gpu, lib), serial_(gpu),
      cpuSprites_(makeBuffer(gpu, capacity * sizeof(Sprite), MTLResourceStorageModeShared)),
      drawSource_(makeDraw(gpu, lib, @"sourceVertex", @"sourceFragment")),
      drawSprites_(makeDraw(gpu, lib, @"spriteVertex", @"spriteFragment")),
      drawFused_(makeDraw(gpu, lib, @"fusedVertex", @"spriteFragment")),
      drawSelected_(makeDraw(gpu, lib, @"selectedVertex", @"spriteFragment")) {
    require(queue_ != nil, "command queue allocation failed");
    reset(makeSnapshot(gpu));
}

void ParticleLab::reset(Texture next) {
    require(next != nil && next.device == gpu_ && next.pixelFormat == MTLPixelFormatRGBA8Unorm &&
                next.textureType == MTLTextureType2D && (next.usage & MTLTextureUsageShaderRead),
            "invalid snapshot");
    Buffer nextOrigins = makeBuffer(gpu_, capacity * sizeof(Origin), MTLResourceStorageModeShared);
    auto cmd = [queue_ commandBuffer];
    capture_.encode(cmd, capacity, @[ nextOrigins ], nullptr, 0, next);
    finish(cmd);
    // Publish source and origins together only after the capture succeeded.
    source_ = next;
    origins_ = nextOrigins;
    hasSelection_ = false;
}

Frame ParticleLab::frame(uint32_t n, float progress) const {
    require(n <= capacity && std::isfinite(progress) && progress >= 0 && progress <= 1,
            "invalid particle count or animation progress");
    float density = std::min(2.4f, std::sqrt(20000.f / std::max(1u, n)));
    return {progress, tile, {112, 88}, {width, height}, density, 0};
}

void ParticleLab::encodeSimulation(Command command, Buffer output, uint32_t count,
                                   float progress) const {
    const Frame f = frame(count, progress);
    simulation_.encode(command, count, @[ origins_, output ], &f, sizeof(f));
}

void ParticleLab::encodeMask(Command command, Buffer states, Buffer output, uint32_t count,
                             const Frame &f) const {
    visibility_.encode(command, count, @[ states, output ], &f, sizeof(f));
}

void ParticleLab::draw(Command cmd, const FrameResources &slot, Buffer states, uint32_t count,
                       const Frame &f, DrawPipeline pipeline, bool indirect) const {
    auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
    auto color = pass.colorAttachments[0];
    color.texture = slot.target;
    color.loadAction = MTLLoadActionClear;
    color.storeAction = MTLStoreActionStore;
    color.clearColor = MTLClearColorMake(12. / 255, 18. / 255, 32. / 255, 1);
    auto encoder = [cmd renderCommandEncoderWithDescriptor:pass];
    require(encoder != nil, "missing render encoder");
    [encoder setRenderPipelineState:drawSource_];
    [encoder setVertexBytes:&f length:sizeof(f) atIndex:0];
    [encoder setFragmentBytes:&f length:sizeof(f) atIndex:0];
    [encoder setFragmentTexture:source_ atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [encoder setRenderPipelineState:pipeline];
    [encoder setVertexBuffer:states offset:0 atIndex:1];
    if (indirect) {
        [encoder setVertexBuffer:slot.selection.indices() offset:0 atIndex:2];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip
                  indirectBuffer:slot.selection.arguments()
            indirectBufferOffset:0];
    } else if (count) {
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip
                    vertexStart:0
                    vertexCount:4
                  instanceCount:count];
    }
    [encoder endEncoding];
}

void ParticleLab::encodeGpu(Command command, FrameResources &slot, uint32_t count, float progress,
                            Path path) const {
    require(command && command.commandQueue == queue_ && slot.target.device == gpu_,
            "incompatible command or frame slot");
    const auto f = frame(count, progress);
    if (path == Path::Vertex) {
        draw(command, slot, origins_, count, f, drawFused_, false);
        return;
    }
    if (path == Path::Compact) {
        simulateVisible_.encode(command, count, @[ origins_, slot.sprites, slot.mask ], &f,
                                sizeof(f));
    } else {
        require(path == Path::Compute || path == Path::SplitCompact, "unknown GPU path");
        simulation_.encode(command, count, @[ origins_, slot.sprites ], &f, sizeof(f));
        if (path == Path::Compute) {
            draw(command, slot, slot.sprites, count, f, drawSprites_, false);
            return;
        }
        encodeMask(command, slot.sprites, slot.mask, count, f);
    }
    selector_.encode(command, slot.mask, count, slot.selection);
    draw(command, slot, slot.sprites, count, f, drawSelected_, true);
}

TimeSample ParticleLab::render(uint32_t count, float progress, Path path) {
    hasSelection_ = false;
    const auto start = Clock::now();
    auto cmd = [queue_ commandBuffer];
    require(cmd != nil, "command allocation failed");
    if (path == Path::Cpu) {
        Frame f = frame(count, progress);
        const auto *in = static_cast<const Origin *>(origins_.contents);
        auto *out = static_cast<Sprite *>(cpuSprites_.contents);
        for (uint32_t i = 0; i < count; ++i) {
            out[i] = evaluate(in[i], f);
        }
        draw(cmd, serial_, cpuSprites_, count, f, drawSprites_, false);
    } else {
        encodeGpu(cmd, serial_, count, progress, path);
    }
    [cmd commit];
    const auto submitted = Clock::now();
    [cmd waitUntilCompleted];
    require(cmd.status == MTLCommandBufferStatusCompleted, "frame failed");
    const auto done = Clock::now();
    hasSelection_ = path == Path::Compact || path == Path::SplitCompact;
    using Ms = std::chrono::duration<double, std::milli>;
    return {Ms(submitted - start).count(), 1000 * (cmd.GPUEndTime - cmd.GPUStartTime),
            Ms(done - start).count()};
}

uint32_t ParticleLab::selectedCount() const {
    require(hasSelection_, "last draw did not produce indirect arguments");
    auto bytes = sizeof(MTLDrawPrimitivesIndirectArguments);
    auto output = makeBuffer(gpu_, bytes, MTLResourceStorageModeShared);
    auto cmd = [queue_ commandBuffer];
    auto copy = [cmd blitCommandEncoder];
    require(copy != nil, "argument readback failed");
    [copy copyFromBuffer:serial_.selection.arguments()
             sourceOffset:0
                 toBuffer:output
        destinationOffset:0
                     size:bytes];
    [copy endEncoding];
    finish(cmd);
    return static_cast<const MTLDrawPrimitivesIndirectArguments *>(output.contents)->instanceCount;
}

std::vector<uint8_t> ParticleLab::pixels() const {
    return readPixels(serial_.target);
}

std::vector<uint8_t> ParticleLab::readPixels(Texture target) const {
    require(target.device == gpu_ && target.width == width && target.height == height &&
                target.pixelFormat == MTLPixelFormatRGBA8Unorm,
            "incompatible readback target");
    Buffer readback = makeBuffer(gpu_, width * height * 4, MTLResourceStorageModeShared);
    auto cmd = [queue_ commandBuffer];
    auto blit = [cmd blitCommandEncoder];
    require(blit != nil, "readback encoder failed");
    [blit copyFromTexture:target
                     sourceSlice:0
                     sourceLevel:0
                    sourceOrigin:MTLOriginMake(0, 0, 0)
                      sourceSize:MTLSizeMake(width, height, 1)
                        toBuffer:readback
               destinationOffset:0
          destinationBytesPerRow:width * 4
        destinationBytesPerImage:width * height * 4];
    [blit endEncoding];
    finish(cmd);
    auto *p = static_cast<const uint8_t *>(readback.contents);
    return {p, p + width * height * 4};
}
