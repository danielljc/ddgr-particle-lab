#pragma once
#include "MetalSupport.hpp"
#include <cstdint>

// Stable stream compaction. A nonzero mask entry selects its original item index.
// The consumer may use indices and arguments on the GPU without a CPU count readback.
class StableSelection {
public:
    static constexpr uint32_t blockSize = 256;
    static constexpr uint32_t maxItems = blockSize * blockSize;

    // Create one scratch set per concurrently encoded frame. Pipeline states are shared.
    class Storage {
        friend class StableSelection;
        uint32_t limit_;
        Buffer offsets_;
        Buffer totals_;
        Buffer indices_;
        Buffer arguments_;

    public:
        Storage(id<MTLDevice> device, uint32_t limit);
        Buffer indices() const {
            return indices_;
        }
        Buffer arguments() const {
            return arguments_;
        }
        uint32_t limit() const {
            return limit_;
        }
        size_t bytes() const;
    };

    StableSelection(id<MTLDevice> device, id<MTLLibrary> library);
    void encode(Command command, Buffer mask, uint32_t count, const Storage &storage) const;

private:
    using Pipeline = id<MTLComputePipelineState>;
    Pipeline local_;
    Pipeline blocks_;
    Pipeline scatter_;
};
