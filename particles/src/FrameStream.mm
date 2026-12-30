#include "FrameStream.hpp"
#include <dispatch/dispatch.h>
#include <utility>

namespace particles {
struct FrameStream::Pool {
    explicit Pool(id<MTLDevice> gpu, size_t count) : mailbox(count) {
        for (size_t slot = 0; slot < count; ++slot) {
            resources.emplace_back(std::make_unique<FrameResources>(gpu));
        }
    }
    FrameMailbox mailbox;
    std::vector<std::unique_ptr<FrameResources>> resources;
    dispatch_group_t pending = dispatch_group_create();
};

FrameStream::Lease::Lease(std::shared_ptr<Pool> pool, Ticket ticket)
    : pool_(std::move(pool)), ticket_(ticket) {}

FrameStream::Lease::Lease(Lease &&other) noexcept
    : pool_(std::move(other.pool_)), ticket_(other.ticket_) {}

FrameStream::Lease &FrameStream::Lease::operator=(Lease &&other) noexcept {
    if (this != &other) {
        reset();
        pool_ = std::move(other.pool_);
        ticket_ = other.ticket_;
    }
    return *this;
}

FrameStream::Lease::~Lease() {
    reset();
}

Texture FrameStream::Lease::texture() const {
    require(pool_ != nullptr, "frame lease has ended");
    return pool_->resources[ticket_.slot]->target;
}

Ticket FrameStream::Lease::ticket() const {
    require(pool_ != nullptr, "frame lease has ended");
    return ticket_;
}

void FrameStream::Lease::reset() noexcept {
    if (pool_) {
        pool_->mailbox.release(ticket_);
        pool_.reset();
    }
}

FrameStream::FrameStream(id<MTLDevice> gpu, id<MTLLibrary> library, size_t slots)
    : renderer_(gpu, library), pool_(std::make_shared<Pool>(gpu, slots)) {}

std::optional<Ticket> FrameStream::submit(uint32_t count, float progress, Path path) {
    // Reject bad requests even when all slots are currently occupied.
    renderer_.frame(count, progress);
    require(path == Path::Compact || path == Path::Compute || path == Path::Vertex,
            "frame stream requires a GPU path");
    auto pool = pool_;
    auto reserved = pool->mailbox.reserve();
    if (!reserved) {
        return std::nullopt;
    }
    const Ticket ticket = *reserved;
    auto command = [renderer_.queue() commandBuffer];
    try {
        renderer_.encodeGpu(command, *pool->resources[ticket.slot], count, progress, path);
    } catch (...) {
        pool->mailbox.complete(ticket, false);
        throw;
    }
    dispatch_group_enter(pool->pending);
    [command addCompletedHandler:^(id<MTLCommandBuffer> completed) {
      const bool ok = completed.status == MTLCommandBufferStatusCompleted;
      pool->mailbox.complete(ticket, ok);
      dispatch_group_leave(pool->pending);
    }];
    [command commit];
    return ticket;
}

std::optional<FrameStream::Lease> FrameStream::acquire() {
    auto ticket = pool_->mailbox.acquireLatest();
    if (!ticket) {
        return std::nullopt;
    }
    return Lease(pool_, *ticket);
}

void FrameStream::replace(Texture snapshot) {
    renderer_.reset(snapshot);
    drain();
    pool_->mailbox.invalidate();
}

void FrameStream::cancel() {
    pool_->mailbox.invalidate();
}

void FrameStream::drain() {
    dispatch_group_wait(pool_->pending, DISPATCH_TIME_FOREVER);
}

MailboxStats FrameStream::stats() const {
    return pool_->mailbox.stats();
}
} // namespace particles
