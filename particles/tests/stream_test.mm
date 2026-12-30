#include "FrameStream.hpp"
#include <iostream>
#include <thread>

using namespace particles;

namespace {
Texture solid(id<MTLDevice> device, uint32_t rgba) {
    auto texture = makeTexture(device, 1, 1, true);
    [texture replaceRegion:MTLRegionMake2D(0, 0, 1, 1)
               mipmapLevel:0
                 withBytes:&rgba
               bytesPerRow:sizeof(rgba)];
    return texture;
}

void checkIdle(const FrameStream &stream, size_t size) {
    auto m = stream.stats();
    require(m.failed == 0 && m.free == size && !m.ready && !m.leased && !m.inFlight,
            "stream did not retire its resources");
}

template <class Operation> void expectError(Operation operation) {
    try {
        operation();
    } catch (const std::runtime_error &) {
        return;
    }
    throw std::runtime_error("invalid stream operation succeeded");
}

void checkBackpressure(ParticleLab &reference, id<MTLLibrary> lib) {
    FrameStream stream(reference.device(), lib, 1);
    const auto ticket = stream.submit(capacity, .45f, Path::Compact);
    require(ticket.has_value(), "could not start single-slot stream");
    require(!stream.submit(capacity, .9f, Path::Compute), "busy stream accepted second frame");
    stream.drain();
    require(!stream.submit(capacity, .9f, Path::Compute), "ready frame was overwritten");
    auto first = stream.acquire().value();
    require(first.ticket() == *ticket, "lease returned wrong sequence");
    const auto original = reference.readPixels(first.texture());
    stream.cancel();
    require(!stream.submit(capacity, .9f, Path::Compute), "cancel released a borrowed slot");
    require(original == reference.readPixels(first.texture()), "cancel modified borrowed texture");
    auto moved = std::move(first);
    expectError([&] { (void)first.texture(); });
    expectError([&] { (void)first.ticket(); });
    std::thread consumer([lease = std::move(moved)]() mutable {
        @autoreleasepool {
            lease.reset();
        }
    });
    consumer.join();
    checkIdle(stream, 1);
    auto next = stream.submit(capacity, 1, Path::Compact).value();
    stream.drain();
    auto last = stream.acquire().value();
    require(next.slot == ticket->slot && next.generation != ticket->generation,
            "slot identity reused");
    require(stream.stats().backpressure == 3, "wrong busy frame count");
    reference.render(capacity, 1, Path::Compute);
    require(reference.readPixels(last.texture()) == reference.pixels(), "stale frame after retry");
    last.reset();
    last.reset();
    checkIdle(stream, 1);
}

void checkPinnedFrames(ParticleLab &reference, id<MTLLibrary> lib) {
    FrameStream stream(reference.device(), lib, 3);
    std::vector<FrameStream::Lease> held;
    std::vector<std::vector<uint8_t>> expected;
    for (auto progress : {.2f, .45f, .8f}) {
        auto ticket = stream.submit(capacity, progress, Path::Compact);
        stream.drain();
        auto lease = stream.acquire().value();
        require(lease.ticket() == ticket, "unexpected frame identity");
        reference.render(capacity, progress, Path::Compute);
        expected.push_back(reference.pixels());
        held.push_back(std::move(lease));
    }
    require(!stream.submit(1, 0, Path::Vertex), "lease limit not enforced");
    stream.replace(solid(reference.device(), 0xff113355));
    for (size_t i = 0; i < held.size(); ++i) {
        require(reference.readPixels(held[i].texture()) == expected[i], "borrowed frame aliased");
    }
    held[0] = std::move(held[2]);
    require(stream.stats().free == 1, "move assignment leaked a slot");
    require(reference.readPixels(held[0].texture()) == expected[2], "moved frame changed");
    held.clear();
    checkIdle(stream, 3);
}

void checkReplacement(ParticleLab &reference, id<MTLLibrary> lib) {
    FrameStream stream(reference.device(), lib, 2);
    auto old = stream.submit(50000, .45f, Path::Compute).value();
    stream.drain();
    expectError([&] { stream.replace(nil); });
    expectError([&] { stream.replace(reference.lastFrame().target); });
    auto retained = stream.acquire().value();
    require(retained.ticket() == old, "failed replacement discarded a valid frame");
    retained.reset();
    const auto source = reference.snapshot();
    for (unsigned i = 0; i < 16; ++i) {
        @autoreleasepool {
            auto next = solid(reference.device(), i % 2 ? 0xff1070ef : 0xfff07010);
            auto stale = stream.submit(capacity, .41f, Path::Compact).value();
            stream.replace(next);
            require(!stream.acquire(), "old generation visible after replace");
            auto current = stream.submit(capacity, .49f, Path::Compute).value();
            require(current.generation > stale.generation, "generation did not advance");
            reference.reset(next);
            reference.render(capacity, .49f, Path::Compute);
            stream.drain();
            auto frame = stream.acquire().value();
            require(frame.ticket() == current, "wrong generation presented");
            require(reference.readPixels(frame.texture()) == reference.pixels(),
                    "replacement changed output");
        }
    }
    reference.reset(source);
    checkIdle(stream, 2);
}

void checkBurst(ParticleLab &reference, id<MTLLibrary> lib) {
    FrameStream stream(reference.device(), lib, 3);
    for (int round = 0; round < 32; ++round) {
        @autoreleasepool {
            stream.submit(capacity, .1f, Path::Vertex).value();
            stream.submit(capacity, .2f, Path::Compute).value();
            const float progress = float(round) / 31;
            auto latest = stream.submit(capacity, progress, Path::Compact).value();
            if (round % 4 == 0) {
                stream.cancel();
                stream.drain();
                require(!stream.acquire(), "cancelled frame escaped");
            } else {
                stream.drain();
                auto frame = stream.acquire().value();
                require(frame.ticket() == latest, "presentation regressed");
                reference.render(capacity, progress, Path::Compute);
                require(reference.readPixels(frame.texture()) == reference.pixels(),
                        "burst differs from sequential draw");
            }
            checkIdle(stream, 3);
        }
    }
    auto stats = stream.stats();
    require(stats.accepted == 96 && stats.acquired == 24 && stats.superseded == 72,
            "burst counters do not add up");
}

void checkOwnerLifetime(ParticleLab &reference, id<MTLLibrary> lib) {
    std::optional<FrameStream::Lease> held;
    {
        FrameStream stream(reference.device(), lib, 2);
        expectError([&] { stream.submit(capacity + 1, 0, Path::Compute); });
        expectError([&] { stream.submit(0, NAN, Path::Compact); });
        expectError([&] { stream.submit(0, .1f, Path::Cpu); });
        require(stream.stats().accepted == 0, "invalid submission reserved resources");
        stream.submit(capacity, .5f, Path::Compute).value();
        stream.drain();
        held = stream.acquire();
        stream.submit(capacity, .7f, Path::Compact).value();
        // The callback and held frame both outlive the producer.
    }
    reference.render(capacity, .5f, Path::Compute);
    require(reference.readPixels(held.value().texture()) == reference.pixels(),
            "texture lost after producer destruction");
}

} // namespace

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 2, "usage: stream-test PROJECT_ROOT");
            auto gpu = MTLCreateSystemDefaultDevice();
            require(gpu != nil, "Metal unavailable");
            auto lib = compileParticles(gpu, argv[1]);
            ParticleLab reference(gpu, lib);
            checkBackpressure(reference, lib);
            checkPinnedFrames(reference, lib);
            checkReplacement(reference, lib);
            checkBurst(reference, lib);
            checkOwnerLifetime(reference, lib);
            std::cout << "PASS frame stream: leases, 16 replacements, 96 burst submissions and "
                         "owner lifetime\n";
        } catch (const std::exception &error) {
            std::cerr << error.what() << '\n';
            return 1;
        }
    }
}
