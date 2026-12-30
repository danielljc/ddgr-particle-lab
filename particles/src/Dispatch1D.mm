#include "Dispatch1D.hpp"
#include <algorithm>
#include <stdexcept>
#include <string>
#include <utility>

namespace {
Dispatch1D::Layout perItem(const std::vector<size_t> &strides, size_t settingsBytes, bool texture) {
    Dispatch1D::Layout result;
    result.settingsBytes = settingsBytes;
    result.needsTexture = texture;
    for (size_t stride : strides) {
        result.buffers.push_back({stride});
    }
    return result;
}
} // namespace

Dispatch1D::Dispatch1D(id<MTLDevice> device, id<MTLLibrary> library, NSString *name,
                       std::vector<size_t> strides, size_t settingsBytes, bool needsTexture)
    : Dispatch1D(perItem(strides, settingsBytes, needsTexture), device, library, name) {}

Dispatch1D Dispatch1D::withLayout(id<MTLDevice> device, id<MTLLibrary> library, NSString *name,
                                  Layout layout) {
    return Dispatch1D(std::move(layout), device, library, name);
}

Dispatch1D::Dispatch1D(Layout layout, id<MTLDevice> device, id<MTLLibrary> library, NSString *name)
    : layout_(std::move(layout)) {
    if (!device || library.device != device || !name.length || layout_.buffers.size() > 29 ||
        layout_.settingsBytes > 4096) {
        throw std::invalid_argument("unsupported kernel layout");
    }
    auto function = [library newFunctionWithName:name];
    if (!function || function.functionType != MTLFunctionTypeKernel) {
        throw std::runtime_error("missing compute function");
    }
    MTLComputePipelineReflection *reflection = nil;
    NSError *error = nil;
    pipeline_ = [device newComputePipelineStateWithFunction:function
                                                    options:MTLPipelineOptionBindingInfo |
                                                            MTLPipelineOptionBufferTypeInfo
                                                 reflection:&reflection
                                                      error:&error];
    if (!pipeline_ || !reflection) {
        throw std::runtime_error(error.localizedDescription.UTF8String
                                     ?: "compute pipeline failure");
    }
    if (!layout_.groupWidth) {
        layout_.groupWidth =
            std::min(pipeline_.threadExecutionWidth, pipeline_.maxTotalThreadsPerThreadgroup);
    }
    if (!layout_.groupWidth || layout_.groupWidth > pipeline_.maxTotalThreadsPerThreadgroup) {
        throw std::invalid_argument("unsupported threadgroup width");
    }
    validateSignature(reflection, name);
}

void Dispatch1D::validateSignature(MTLComputePipelineReflection *reflection, NSString *name) const {
    const size_t expected =
        1 + (layout_.settingsBytes != 0) + layout_.buffers.size() + size_t(layout_.needsTexture);
    auto mismatch = [name] {
        throw std::invalid_argument(std::string(name.UTF8String) + ": shader binding mismatch");
    };
    if (reflection.bindings.count != expected) {
        mismatch();
    }
    for (id<MTLBinding> binding in reflection.bindings) {
        const auto slot = binding.index;
        if (binding.type == MTLBindingTypeTexture) {
            id<MTLTextureBinding> texture = (id<MTLTextureBinding>)binding;
            if (!layout_.needsTexture || slot != 0 || texture.textureType != MTLTextureType2D ||
                binding.access != MTLBindingAccessReadOnly || texture.arrayLength != 1) {
                mismatch();
            }
            continue;
        }
        if (binding.type != MTLBindingTypeBuffer) {
            mismatch();
        }
        id<MTLBufferBinding> buffer = (id<MTLBufferBinding>)binding;
        if (slot == 0) {
            if (buffer.bufferDataType != MTLDataTypeUInt ||
                binding.access != MTLBindingAccessReadOnly) {
                mismatch();
            }
        } else if (slot == 1) {
            if (!layout_.settingsBytes || buffer.bufferDataSize != layout_.settingsBytes ||
                binding.access != MTLBindingAccessReadOnly) {
                mismatch();
            }
        } else if (slot - 2 >= layout_.buffers.size() || !buffer.bufferDataSize ||
                   layout_.buffers[slot - 2].stride != buffer.bufferDataSize) {
            mismatch();
        }
    }
}

void Dispatch1D::encode(id<MTLCommandBuffer> command, uint32_t count,
                        NSArray<id<MTLBuffer>> *buffers, const void *settings, size_t size,
                        id<MTLTexture> texture) const {
    const auto width = layout_.groupWidth;
    if (!command || command.device != pipeline_.device ||
        command.status >= MTLCommandBufferStatusCommitted ||
        buffers.count != layout_.buffers.size() || size != layout_.settingsBytes ||
        bool(settings) != bool(size) || bool(texture) != layout_.needsTexture ||
        (layout_.singleGroup && count > width)) {
        throw std::invalid_argument("kernel binding layout mismatch");
    }
    if (texture && (texture.device != pipeline_.device || texture.textureType != MTLTextureType2D ||
                    (texture.usage && !(texture.usage & MTLTextureUsageShaderRead)))) {
        throw std::invalid_argument("invalid read texture");
    }
    const NSUInteger groups = layout_.singleGroup ? 1 : (size_t(count) + width - 1) / width;
    for (size_t i = 0; i < buffers.count; ++i) {
        const auto &binding = layout_.buffers[i];
        size_t records = count;
        if (binding.extent == Extent::Groups) {
            records = groups;
        }
        if (binding.extent == Extent::Single) {
            records = 1;
        }
        if (buffers[i].device != pipeline_.device || records > buffers[i].length / binding.stride) {
            throw std::invalid_argument("kernel buffer capacity exceeded");
        }
        for (size_t j = 0; j < i; ++j) {
            if (buffers[i] == buffers[j]) {
                throw std::invalid_argument("aliased buffer slots");
            }
        }
    }
    if (!groups) {
        return;
    }
    auto encoder = [command computeCommandEncoder];
    if (!encoder) {
        throw std::runtime_error("could not allocate compute encoder");
    }
    [encoder setComputePipelineState:pipeline_];
    [encoder setBytes:&count length:sizeof(count) atIndex:0];
    if (settings) {
        [encoder setBytes:settings length:size atIndex:1];
    }
    for (size_t i = 0; i < buffers.count; ++i) {
        [encoder setBuffer:buffers[i] offset:0 atIndex:i + 2];
    }
    if (texture) {
        [encoder setTexture:texture atIndex:0];
    }
    [encoder dispatchThreadgroups:MTLSizeMake(groups, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(width, 1, 1)];
    [encoder endEncoding];
}
