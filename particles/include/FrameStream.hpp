#pragma once
#include "FrameMailbox.hpp"
#include "ParticleLab.hpp"
#include <memory>

namespace particles {

// Single owner for submit, replace, cancel, drain and acquire. Completion and
// lease destruction are safe on other threads. No callback captures the owner.
class FrameStream {
    struct Pool;

public:
    class Lease {
        friend class FrameStream;
        Lease(std::shared_ptr<Pool> pool, Ticket ticket);

    public:
        Lease(const Lease &) = delete;
        Lease &operator=(const Lease &) = delete;
        Lease(Lease &&other) noexcept;
        Lease &operator=(Lease &&other) noexcept;
        ~Lease();
        Texture texture() const;
        Ticket ticket() const;
        void reset() noexcept;

    private:
        std::shared_ptr<Pool> pool_;
        Ticket ticket_;
    };

    FrameStream(id<MTLDevice> gpu, id<MTLLibrary> library, size_t slots);
    FrameStream(const FrameStream &) = delete;
    FrameStream &operator=(const FrameStream &) = delete;

    // Empty return means that the caller should drop or retry this frame.
    std::optional<Ticket> submit(uint32_t count, float progress, Path path);
    std::optional<Lease> acquire();
    void replace(Texture snapshot);
    void cancel();
    void drain();
    MailboxStats stats() const;

private:
    ParticleLab renderer_;
    std::shared_ptr<Pool> pool_;
};

} // namespace particles
