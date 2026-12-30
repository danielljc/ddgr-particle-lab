#pragma once
#import <Metal/Metal.h>
#include <cstdint>
#include <vector>

// All kernels bind a uint count at 0, optional constants at 1, then whole buffers.
// A cooperative kernel can size its scratch by workgroup, or produce one record
// for the entire dispatch (e.g. indirect arguments), including on empty input.
class Dispatch1D {
public:
    enum class Extent { Items, Groups, Single };
    struct Binding {
        size_t stride;
        Extent extent = Extent::Items;
    };
    struct Layout {
        std::vector<Binding> buffers;
        size_t settingsBytes = 0;
        bool needsTexture = false;
        size_t groupWidth = 0; // Zero selects the device execution width.
        bool singleGroup = false;
    };

    Dispatch1D(id<MTLDevice> device, id<MTLLibrary> library, NSString *name,
               std::vector<size_t> strides, size_t settingsBytes = 0, bool needsTexture = false);
    static Dispatch1D withLayout(id<MTLDevice> device, id<MTLLibrary> library, NSString *name,
                                 Layout layout);
    void encode(id<MTLCommandBuffer> command, uint32_t count, NSArray<id<MTLBuffer>> *buffers,
                const void *settings = nullptr, size_t size = 0,
                id<MTLTexture> texture = nil) const;

private:
    Dispatch1D(Layout layout, id<MTLDevice> device, id<MTLLibrary> library, NSString *name);
    void validateSignature(MTLComputePipelineReflection *reflection, NSString *name) const;
    id<MTLComputePipelineState> pipeline_;
    Layout layout_;
};
