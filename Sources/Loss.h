// Each window contains one cluster of missing 20 ms packets. Leave live
// packets on both sides so successive bursts cannot merge into a long mute.
#pragma once
#include <stdint.h>

typedef struct {
    unsigned rate, window, shortest, longest;
} LossProfile;

static const LossProfile profiles[] = {
    [1] = {9000, 35,  3,  9},
    [2] = {8000, 24,  6, 15},
    [3] = {6000, 26, 12, 20}
};

static inline int LostPacket(LossProfile spec, uint32_t seed, uint64_t packet) {
    uint32_t x = seed + (uint32_t)(packet / spec.window) * 2654435761u;
    x = (x ^ (x >> 16)) * 2246822519u;
    x = (x ^ (x >> 13)) * 3266489917u;
    x ^= x >> 16;
    unsigned count = spec.shortest + x % (1 + spec.longest - spec.shortest);
    unsigned first = 3 + (x >> 16) % (spec.window - count - 4);
    unsigned index = packet % spec.window;
    return index >= first && index < first + count;
}

// At most 256 reduced-rate samples per channel. The last few cycles
// are enough to estimate pitch without queuing or delaying a callback.
typedef struct {
    float history[256];
    unsigned written, period, missing, recovery;
    float strength;
} Predictor;

static inline float Past(const Predictor *s, unsigned lag) {
    return s->history[(s->written - lag) & 255];
}

// Match the last 5 ms against a pitch period 2.5–13 ms earlier. Favor
// shorter matches on ties. Unvoiced sounds should die out quickly.
static inline void EstimatePitch(Predictor *s, unsigned rate) {
    unsigned length = rate / 200;
    unsigned limit = rate * 13 / 1000;
    s->strength = 0;
    s->period = 1;
    for (unsigned lag = rate / 400; lag <= limit && lag + length <= s->written; ++lag) {
        float dot = 0, energy = 1e-7f;
        for (unsigned i = 1; i <= length; ++i) {
            float a = Past(s, i), b = Past(s, lag + i);
            dot += a * b;
            energy += a*a + b*b;
        }
        float score = 2 * dot / energy;
        if (score > s->strength) {
            s->strength = score;
            s->period = lag;
        }
    }
}

static inline float Predict(const Predictor *s, unsigned rate) {
    // Keep periodic sounds longer than noisy consonants. Fade completely
    // after at most 100 ms, even if the missing run lasts much longer.
    float span = rate * (.012f + .088f * s->strength * s->strength);
    float gain = 1 - s->missing / span;
    if (gain <= 0) return 0;
    return Past(s, s->period - s->missing % s->period) * gain * gain;
}

static inline float Conceal(Predictor *s, unsigned rate, int lost, float input) {
    if (lost) {
        if (!s->missing) EstimatePitch(s, rate);
        float result = Predict(s, rate);
        ++s->missing;
        return result;
    }
    if (s->missing) {
        unsigned fade = rate / 250;
        float mix = (float)++s->recovery / fade;
        float result = input * mix + Predict(s, rate) * (1 - mix);
        ++s->missing;
        if (s->recovery == fade) {
            s->missing = s->recovery = s->written = 0;
        }
        return result;
    }
    s->history[s->written++ & 255] = input;
    return input;
}
