#include "DeletionPlayer.hpp"
#include <type_traits>

namespace particles {

DeletionPlayer::DeletionPlayer(id<MTLDevice> gpu, id<MTLLibrary> library, size_t slots)
    : stream_(gpu, library, slots) {}

void DeletionPlayer::start(Texture source, Effect effect, Time now) {
    require(effect.duration > Duration::zero(), "duration must be positive");
    require(effect.count <= capacity, "effect exceeds particle capacity");
    require(effect.path == Path::Compute || effect.path == Path::Compact ||
                effect.path == Path::Vertex,
            "unsupported playback path");
    // An invalid new snapshot must not cancel a valid animation.
    stream_.replace(source);
    effect_ = effect;
    last_ = now;
    elapsed_ = Duration::zero();
    submitted_.reset();
    terminal_.reset();
    failuresAtStart_ = stream_.stats().failed;
    state_ = State::Playing;
}

void DeletionPlayer::advance(Time now) {
    if (now <= last_) {
        return;
    }
    // Signed time_point subtraction can overflow for synthetic test clocks
    // spanning the entire representation. Take the unsigned forward distance.
    using Unsigned = std::make_unsigned_t<Duration::rep>;
    auto delta = static_cast<Unsigned>(now.time_since_epoch().count()) -
                 static_cast<Unsigned>(last_.time_since_epoch().count());
    auto remaining = effect_.duration - elapsed_;
    elapsed_ += delta >= static_cast<Unsigned>(remaining.count()) ? remaining : Duration(delta);
    last_ = now;
}

float DeletionPlayer::progress() const {
    if (effect_.duration == Duration::zero()) {
        return 0;
    }
    return static_cast<float>(static_cast<double>(elapsed_.count()) / effect_.duration.count());
}

bool DeletionPlayer::failed() {
    if (stream_.stats().failed == failuresAtStart_) {
        return false;
    }
    stream_.cancel();
    state_ = State::Failed;
    return true;
}

DeletionPlayer::Result DeletionPlayer::tick(Time now) {
    if (state_ == State::Failed) {
        return Result::Error;
    }
    if (state_ != State::Playing && state_ != State::Finishing) {
        return Result::NoChange;
    }
    if (failed()) {
        return Result::Error;
    }
    if (state_ == State::Finishing) {
        return Result::NoChange;
    }
    advance(now);
    if (submitted_ == elapsed_) {
        return Result::NoChange;
    }
    auto ticket = stream_.submit(effect_.count, progress(), effect_.path);
    if (!ticket) {
        return Result::Busy;
    }
    submitted_ = elapsed_;
    if (elapsed_ == effect_.duration) {
        terminal_ = ticket;
        state_ = State::Finishing;
        return Result::TerminalQueued;
    }
    return Result::Queued;
}

void DeletionPlayer::pause(Time now) {
    if (state_ == State::Playing) {
        advance(now);
        state_ = State::Paused;
    }
}

void DeletionPlayer::resume(Time now) {
    if (state_ == State::Paused) {
        last_ = std::max(last_, now);
        state_ = State::Playing;
    }
}

void DeletionPlayer::cancel() {
    if (state_ == State::Playing || state_ == State::Paused || state_ == State::Finishing) {
        stream_.cancel();
        state_ = State::Cancelled;
        terminal_.reset();
    }
}

std::optional<FrameStream::Lease> DeletionPlayer::acquire() {
    if (state_ != State::Playing && state_ != State::Finishing && state_ != State::Paused) {
        return std::nullopt;
    }
    if (failed()) {
        return std::nullopt;
    }
    auto lease = stream_.acquire();
    if (lease && lease->ticket() == terminal_) {
        state_ = State::Finished;
    }
    return lease;
}

void DeletionPlayer::drain() {
    stream_.drain();
}
} // namespace particles
