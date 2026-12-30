#include "DeletionPlayer.hpp"
#include <iostream>

using namespace particles;
using namespace std::chrono_literals;

namespace {
using State = DeletionPlayer::State;
using Result = DeletionPlayer::Result;
using Time = DeletionPlayer::Time;
constexpr Time start{};
constexpr DeletionPlayer::Effect normal{400ms, capacity, Path::Compact};

void testClock(DeletionPlayer &player, ParticleLab &reference) {
    require(player.state() == State::Idle && player.tick(start) == Result::NoChange,
            "idle playback");
    player.start(reference.snapshot(), normal, start);
    require(player.tick(start) == Result::Queued, "first frame missing");
    player.drain();
    auto first = player.acquire().value();
    reference.render(capacity, 0, Path::Compute);
    require(reference.readPixels(first.texture()) == reference.pixels(), "incorrect initial image");
    first.reset();
    require(player.tick(start) == Result::NoChange, "duplicate clock tick");
    player.pause(start + 100ms);
    require(player.progress() == .25f && player.state() == State::Paused,
            "pause lost elapsed time");
    require(player.tick(start + 3s) == Result::NoChange, "paused clock advanced");
    player.resume(start + 4s);
    require(player.tick(start + 4100ms) == Result::Queued, "resume lost frame");
    require(player.progress() == .5f, "pause time counted");
    require(player.tick(start + 4050ms) == Result::NoChange, "clock regressed");
    player.drain();
    auto middle = player.acquire().value();
    reference.render(capacity, .5f, Path::Compute);
    require(reference.readPixels(middle.texture()) == reference.pixels(), "resume changed image");
    require(player.tick(start + 8s) == Result::Busy, "overwrote borrowed middle frame");
    require(player.progress() == 1 && player.state() == State::Playing, "terminal retry lost");
    middle.reset();
    require(player.tick(start + 8s) == Result::TerminalQueued, "clear frame did not retry");
    require(player.state() == State::Finishing, "finished before consumption");
    player.drain();
    require(player.tick(start + 9s) == Result::NoChange, "duplicate final submission");
    auto last = player.acquire().value();
    reference.render(capacity, 1, Path::Compute);
    require(reference.readPixels(last.texture()) == reference.pixels(), "terminal frame not clear");
    require(player.state() == State::Finished && !player.acquire(), "terminal delivered twice");
}

void testRestart(DeletionPlayer &player, ParticleLab &reference) {
    player.start(reference.snapshot(), normal, start);
    player.tick(start + 150ms);
    auto mustReject = [&](Texture source, DeletionPlayer::Effect effect) {
        try {
            player.start(source, effect, start);
        } catch (const std::runtime_error &) {
            require(player.state() == State::Playing && player.progress() == .375f,
                    "rejected start modified playback");
            return;
        }
        throw std::runtime_error("invalid request accepted");
    };
    mustReject(nil, normal);
    mustReject(reference.snapshot(), {0ms, 1, Path::Vertex});
    mustReject(reference.snapshot(), {-5ms, 1, Path::Compute});
    mustReject(reference.snapshot(), {1ms, capacity + 1, Path::Compute});
    mustReject(reference.snapshot(), {1ms, capacity, Path::Cpu});
    player.drain();
    require(player.acquire().has_value(), "bad replacement discarded existing frame");
    player.tick(start + 400ms);
    player.cancel();
    player.cancel();
    player.drain();
    require(!player.acquire() && player.state() == State::Cancelled,
            "cancelled terminal published");
    player.start(reference.snapshot(), normal, Time::min());
    require(player.tick(Time::max()) == Result::TerminalQueued, "large clock gap overflow");
    player.drain();
    require(player.acquire() && player.state() == State::Finished, "restart did not finish");
}

void testRefreshRates(DeletionPlayer &player, ParticleLab &reference) {
    std::vector<uint8_t> midpoint;
    for (int hz : {60, 90, 120}) {
        player.start(reference.snapshot(), {1s, 2000, Path::Compute}, start);
        for (int i = 0; i <= hz; ++i) {
            @autoreleasepool {
                auto time =
                    start + std::chrono::duration_cast<DeletionPlayer::Duration>(1s * i) / hz;
                auto result = player.tick(time);
                require(result == (i == hz ? Result::TerminalQueued : Result::Queued),
                        "refresh tick rejected");
                player.drain();
                auto frame = player.acquire().value();
                if (i * 2 == hz) {
                    auto pixels = reference.readPixels(frame.texture());
                    if (midpoint.empty()) {
                        midpoint = pixels;
                    }
                    require(pixels == midpoint, "refresh rate changed midpoint");
                }
            }
        }
        require(player.state() == State::Finished, "refresh replay did not end");
    }
}
} // namespace

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 2, "usage: player-test PROJECT_ROOT");
            auto gpu = MTLCreateSystemDefaultDevice();
            require(gpu != nil, "Metal unavailable");
            auto library = compileParticles(gpu, argv[1]);
            ParticleLab reference(gpu, library);
            DeletionPlayer player(gpu, library, 1);
            testClock(player, reference);
            testRestart(player, reference);
            testRefreshRates(player, reference);
            std::cout
                << "PASS player: pause, retry, cancellation, restart and 60/90/120 Hz clocks\n";
        } catch (const std::exception &e) {
            std::cerr << e.what() << '\n';
            return 1;
        }
    }
}
