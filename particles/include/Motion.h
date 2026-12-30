// Common numeric contract for Metal and the host control path.
#pragma once
#ifdef __METAL_VERSION__
#include <metal_stdlib>
using namespace metal;
#else
#include <cmath>
#include <simd/simd.h>
using float2 = simd_float2;
using float4 = simd_float4;
using std::sin;
#endif

struct Origin {
    float2 uv;
    float lift;
    float phase;
    float4 tint;
};
struct Sprite {
    float2 pixel;
    float radius;
    float opacity;
    float4 tint;
};
struct Frame {
    float progress;
    float tile;
    float2 corner;
    float2 viewport;
    float density;
    float pad;
};

inline float unit(float x) {
    return x < 0.f ? 0.f : (x > 1.f ? 1.f : x);
}
inline float smooth01(float x) {
    float t = unit(x);
    return t * t * (3.f - 2.f * t);
}
inline float releaseTime(float2 uv) {
    return 0.05f + 0.43f * (0.72f * uv.x + 0.28f * (1.f - uv.y));
}

inline Sprite evaluate(Origin seed, Frame frame) {
    const float age = unit((frame.progress - releaseTime(seed.uv)) / 0.50f);
    const float glide = age * age;
    const float curve = sin(age * 6.28f + seed.phase) - sin(seed.phase);
    const float2 delta = {(0.72f + seed.lift * 0.72f) * glide + 0.11f * age * curve,
                          -(0.12f + 0.50f * seed.lift) * age + 0.13f * age * curve};
    Sprite out;
    out.pixel = frame.corner + frame.tile * (seed.uv + delta);
    out.radius = (0.70f + 0.85f * seed.lift) * (1.f - 0.35f * age) * frame.density;
    out.opacity = seed.tint.w * smooth01(age / 0.10f) * (1.f - smooth01((age - 0.30f) / 0.70f));
    out.tint = seed.tint;
    return out;
}
