#pragma once
#import <Metal/Metal.h>
#include <algorithm>
#include <cstdint>
#include <stdexcept>
#include <utility>
#include <vector>

// One independent element per thread. Slots 0/1 hold count and optional settings.
// Buffer lengths and slot counts are checked before an encoder is opened.
class Dispatch1D {
    id<MTLComputePipelineState> pipeline_;
    std::vector<size_t> strides_;
    size_t settingsBytes_;
    bool needsTexture_;

public:
    Dispatch1D(id<MTLDevice> device, id<MTLLibrary> library, NSString *name,
               std::vector<size_t> strides, size_t settingsBytes = 0, bool needsTexture = false)
        : strides_(std::move(strides)), settingsBytes_(settingsBytes), needsTexture_(needsTexture) {
        if (!device || library.device != device || strides_.size() > 29 ||
            std::find(strides_.begin(), strides_.end(), 0) != strides_.end() ||
            settingsBytes_ > 4096) {
            throw std::invalid_argument("unsupported kernel layout");
        }
        NSError *error = nil;
        id<MTLFunction> function = [library newFunctionWithName:name];
        if (!function) {
            throw std::runtime_error("missing compute function");
        }
        pipeline_ = [device newComputePipelineStateWithFunction:function error:&error];
        if (!pipeline_) {
            throw std::runtime_error(error.localizedDescription.UTF8String
                                         ?: "compute pipeline failure");
        }
    }

    void encode(id<MTLCommandBuffer> command, uint32_t count, NSArray<id<MTLBuffer>> *buffers,
                const void *settings = nullptr, size_t size = 0,
                id<MTLTexture> texture = nil) const {
        if (!command || command.device != pipeline_.device || buffers.count != strides_.size() ||
            size != settingsBytes_ || bool(settings) != bool(size) ||
            bool(texture) != needsTexture_ || (texture && texture.device != pipeline_.device)) {
            throw std::invalid_argument("kernel binding layout mismatch");
        }
        for (size_t i = 0; i < strides_.size(); ++i) {
            if (buffers[i].device != pipeline_.device || count > buffers[i].length / strides_[i]) {
                throw std::invalid_argument("kernel buffer capacity exceeded");
            }
            for (size_t j = 0; j < i; ++j) {
                if (buffers[i] == buffers[j]) {
                    throw std::invalid_argument("aliased buffer slots");
                }
            }
        }
        if (!count) {
            return;
        }
        id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
        if (!encoder) {
            throw std::runtime_error("could not allocate compute encoder");
        }
        [encoder setComputePipelineState:pipeline_];
        [encoder setBytes:&count length:sizeof(count) atIndex:0];
        if (settings) {
            [encoder setBytes:settings length:size atIndex:1];
        }
        for (size_t i = 0; i < strides_.size(); ++i) {
            [encoder setBuffer:buffers[i] offset:0 atIndex:i + 2];
        }
        if (texture) {
            [encoder setTexture:texture atIndex:0];
        }
        const NSUInteger width =
            std::min(pipeline_.threadExecutionWidth, pipeline_.maxTotalThreadsPerThreadgroup);
        const NSUInteger groups = 1 + (static_cast<NSUInteger>(count) - 1) / width;
        [encoder dispatchThreadgroups:MTLSizeMake(groups, 1, 1)
                threadsPerThreadgroup:MTLSizeMake(width, 1, 1)];
        [encoder endEncoding];
    }
};
