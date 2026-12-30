#pragma once
#include "FrameStream.hpp"
#include <chrono>

namespace particles {

// Playback advances from the presentation clock, independently of render rate.
// A full pool drops intermediate work; the clear frame is retried until acquired.
class DeletionPlayer {
public:
    using Time = std::chrono::steady_clock::time_point;
    using Duration = std::chrono::steady_clock::duration;
    enum class State { Idle, Playing, Paused, Finishing, Finished, Cancelled, Failed };
    enum class Result { NoChange, Busy, Queued, TerminalQueued, Error };
    struct Effect {
        Duration duration;
        uint32_t count;
        Path path;
    };

    DeletionPlayer(id<MTLDevice> gpu, id<MTLLibrary> library, size_t slots);
    void start(Texture source, Effect effect, Time now);
    Result tick(Time now);
    void pause(Time now);
    void resume(Time now);
    void cancel();
    std::optional<FrameStream::Lease> acquire();
    void drain();
    State state() const {
        return state_;
    }
    float progress() const;
    MailboxStats stats() const {
        return stream_.stats();
    }

private:
    void advance(Time now);
    bool failed();

    FrameStream stream_;
    State state_ = State::Idle;
    Effect effect_{};
    Time last_{};
    Duration elapsed_{};
    std::optional<Duration> submitted_;
    std::optional<Ticket> terminal_;
    uint64_t failuresAtStart_ = 0;
};
} // namespace particles
