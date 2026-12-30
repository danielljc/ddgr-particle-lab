#include "Motion.h"
#include <cstddef>
#include <iostream>

static_assert(sizeof(Origin) == 32 && sizeof(Sprite) == 32 && sizeof(Frame) == 32);
static_assert(offsetof(Sprite, tint) == 16 && offsetof(Frame, viewport) == 16);

int main() {
    Frame frame{0, 160, {112, 88}, {512, 320}, 1, 0};
    const Origin seed{{.25f, .5f}, .6f, .2f, {1, .7f, .3f, 1}};
    const auto atStart = evaluate(seed, frame);
    if (!simd_all(atStart.pixel == float2{152, 168}) || atStart.opacity != 0) {
        return 1;
    }
    frame.progress = .46f;
    const auto moving = evaluate(seed, frame);
    if (moving.pixel.x <= atStart.pixel.x || moving.opacity <= 0 || moving.opacity > 1 ||
        !simd_all(moving.tint == seed.tint)) {
        return 1;
    }
    Origin transparent = seed;
    transparent.tint.w = 0;
    if (evaluate(transparent, frame).opacity != 0) {
        return 1;
    }
    frame.progress = 1;
    if (evaluate(seed, frame).opacity != 0) {
        return 1;
    }
    std::cout << "PASS motion layout, release, colour and terminal opacity\n";
}
