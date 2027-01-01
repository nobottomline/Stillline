#import "Media.h"
#include <assert.h>

static SLAudioStream *stream;
static uint64_t nowMS = 1000;
static BOOL muteOnClock;
uint64_t SLTestAudioClock(void) {
    if (muteOnClock) {
        muteOnClock = NO;
        SLSetSilence(YES);
    }
    return nowMS * 1000000;
}

static void checkMicFrame(AudioUnit unit, CMSampleBufferRef original, BOOL cut) {
    int16_t input[] = {77, 125, -300, 78};
    AudioBufferList list = {.mNumberBuffers = 1, .mBuffers = {{1, 4, input + 1}}};
    AudioUnitRenderActionFlags flags = 1;
    SLProcessAudio(unit, noErr, 0, 2, &list, &flags);
    SLProcessAudio(unit, -1, 1, 2, &list, &flags);
    assert(input[1] == 125 && input[2] == -300 && flags == 1);
    SLProcessAudio(unit, noErr, 1, 2, &list, &flags);
    assert(input[0] == 77 && input[3] == 78);
    assert(input[1] == (cut ? 0 : 125) && input[2] == (cut ? 0 : -300));
    assert(flags == (1u | (cut ? kAudioUnitRenderAction_OutputIsSilence : 0)));
    CMSampleBufferRef out = [stream copyForDelivery:original source:stream];
    assert(out && (out == original) == !cut);
    assert(!CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(out),
                          CMSampleBufferGetPresentationTimeStamp(original)));
    uint8_t bytes[64];
    assert(!CMBlockBufferCopyDataBytes(CMSampleBufferGetDataBuffer(out), 0, sizeof(bytes), bytes));
    for (size_t i = 0; i < sizeof(bytes); ++i) assert(bytes[i] == (cut ? 0 : 17));
    CFRelease(out);
}

static AudioStreamBasicDescription mono = {48000, kAudioFormatLinearPCM,
    kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, 2, 1, 2, 1, 16, 0};

static void presets(AudioUnit unit, CMSampleBufferRef original) {
    SLSetSilence(NO);
    // Same stereo PCM through both entry points. Never modify capture-pool bytes.
    AudioStreamBasicDescription interleaved = mono;
    interleaved.mChannelsPerFrame = 2;
    interleaved.mBytesPerPacket = interleaved.mBytesPerFrame = 4;
    SLTrackUnit(unit, &interleaved);
    for (SLMicMode mode = SLMicLight; mode <= SLMicExtreme; ++mode) {
        SLSetMicMode(mode, 0, 0);
        int16_t samples[32], copy[32];
        memset(samples, 17, sizeof(samples));
        AudioBufferList list = {1, {{2, sizeof(samples), samples}}};
        SLProcessAudio(unit, noErr, 1, 16, &list, NULL);
        assert(SLAudioRecent());
        CMSampleBufferRef out = [stream copyForDelivery:original source:stream];
        assert(out && out != original && SLAudioRecent() && CMSampleBufferGetNumSamples(out) == 16);
        assert(!CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(out), CMTimeMake(1, 2)));
        assert(!CMBlockBufferCopyDataBytes(CMSampleBufferGetDataBuffer(out), 0, sizeof(copy), copy));
        assert(!memcmp(samples, copy, sizeof(copy)) && samples[0] && samples[0] != 0x1111);
        assert(!CMBlockBufferCopyDataBytes(CMSampleBufferGetDataBuffer(original), 0, sizeof(copy), copy));
        for (int i = 0; i < 32; ++i) assert(copy[i] == 0x1111);
        CFRelease(out);
    }

    // Change format on the same unit. Test low-frequency speech energy and
    // treble independently, across several bursts and an uptime wrap.
    for (int rate = 16000; rate <= 48000; rate += 32000) {
        AudioStreamBasicDescription planar = {rate, kAudioFormatLinearPCM,
            kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsPacked,
            4, 1, 4, 2, 32, 0};
        SLTrackUnit(unit, &planar);
        int frames = rate / 100;
        float left[481], right[481];
        struct { UInt32 count; AudioBuffer buffers[2]; } list =
            {2, {{1, frames * 4, left}, {1, frames * 4, right}}};
        double previous = .80;
        int previousQuiet = 0;
        for (SLMicMode mode = SLMicLight; mode <= SLMicExtreme; ++mode) {
            nowMS = (uint64_t)UINT32_MAX - 930;
            SLSetMicMode(mode, 0, 0);
            double low = 0, high = 0, minimum = 100, maximum = 0;
            int quiet = 0, longest = 0, run = 0;
            for (int k = 0; k < 500; ++k, nowMS += 10) {
                for (int i = 0; i < frames; ++i) {
                    left[i] = .4 * sin(2 * M_PI * 400 * i / rate);
                    right[i] = .4 * sin(2 * M_PI * 4400 * i / rate);
                }
                left[frames] = right[frames] = 91;
                AudioUnitRenderActionFlags flags = 0;
                SLProcessAudio(unit, noErr, 1, frames, (AudioBufferList *)&list, &flags);
                assert(!flags && SLAudioRecent() && left[frames] == 91 && right[frames] == 91);
                double energy = 0;
                for (int i = 0; i < frames; ++i) {
                    energy += left[i] * left[i];
                    high += right[i] * right[i];
                }
                low += energy;
                double rms = sqrt(energy / frames);
                run = rms < .01 ? run + 1 : 0;
                if (run) ++quiet;
                longest = MAX(longest, run);
                minimum = fmin(minimum, rms);
                maximum = fmax(maximum, rms);
            }
            printf("%d Hz, preset %d: voice RMS %.3f–%.3f, treble/voice %.3f\n",
                   rate, mode, minimum, maximum, sqrt(high / low));
            printf("Quiet frames %d/500, longest %d ms\n", quiet, longest * 10);
            assert(maximum > .23 && minimum < .85 * maximum);
            // Same tone and seed across tiers. Even the strongest mode must
            // recover between bursts and leave substantial live speech.
            assert(quiet > previousQuiet);
            previousQuiet = quiet;
            if (mode == SLMicLight) assert(quiet < 75 && longest <= 18);
            if (mode == SLMicChoppy) assert(quiet > 60 && quiet < 200 && longest <= 30);
            if (mode == SLMicExtreme) assert(quiet > 180 && quiet < 300 && longest <= 40);
            assert(high / low < previous);
            previous = high / low;
        }
        // A truncated second plane must not leave the first half-processed.
        left[0] = .2f;
        list.buffers[1].mDataByteSize--;
        SLProcessAudio(unit, noErr, 1, frames, (AudioBufferList *)&list, NULL);
        assert(!SLAudioRecent() && left[0] == .2f);
    }
    AudioStreamBasicDescription wide = {44100, kAudioFormatLinearPCM,
        kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, 8, 1, 8, 2, 32, 0};
    SLTrackUnit(unit, &wide);
    int32_t stereo[22];
    for (int i = 0; i < 22; ++i) stereo[i] = i % 2 ? 0 : INT32_MIN;
    AudioBufferList list = {1, {{2, sizeof(stereo), stereo}}};
    SLProcessAudio(unit, noErr, 1, 11, &list, NULL);
    for (int i = 0; i < 22; i += 2) assert(stereo[i] < 0 && !stereo[i+1]);
    // Full-scale transitions at fractional window centers can round past
    // unity with fused multiply-add. Check both signs before narrowing.
    wide.mSampleRate = 22800; // 3.8 input samples per 6 kHz window.
    SLTrackUnit(unit, &wide);
    for (int i = 0; i < 11; ++i) {
        stereo[i*2] = i < 8 ? INT32_MIN : INT32_MAX;
        stereo[i*2+1] = i < 8 ? INT32_MAX : INT32_MIN;
    }
    SLProcessAudio(unit, noErr, 1, 11, &list, NULL);
    assert(stereo[18] > INT32_MAX - 256 && stereo[19] < INT32_MIN + 256);
    wide.mFormatFlags |= kAudioFormatFlagIsBigEndian;
    SLTrackUnit(unit, &wide);
    stereo[0] = 123;
    SLProcessAudio(unit, noErr, 1, 11, &list, NULL);
    assert(!SLAudioRecent() && stereo[0] == 123);
    SLSetSilence(YES);
    SLProcessAudio(unit, noErr, 1, 11, &list, NULL);
    assert(SLAudioRecent() && stereo[0] == 0);
    SLTrackUnit(unit, NULL);
}

// Replace a known voiced tone with a different tone as a packet goes
// missing. A concealed frame must follow the old pitch, ignore the new
// samples, fade out, then resume with the current input on both paths.
static void concealment(AudioUnit unit) {
    AudioStreamBasicDescription format = mono;
    format.mSampleRate = 16000;
    SLTrackUnit(unit, &format);
    nowMS = 1000;
    SLSetSilence(NO);
    SLSetMicMode(SLMicExtreme, 0, 0);
    CMAudioFormatDescriptionRef desc;
    assert(!CMAudioFormatDescriptionCreate(NULL, &format, 0, NULL, 0, NULL, NULL, &desc));
    int first = -1;
    for (int tick = 0; tick < 65; ++tick, nowMS += 10) {
        int16_t data[160], copy[160];
        for (int i = 0; i < 160; ++i)
            data[i] = 12000 * sin(2 * M_PI * 200 * i / 16000);
        CMBlockBufferRef block;
        assert(!CMBlockBufferCreateWithMemoryBlock(NULL, NULL, sizeof(data), NULL, NULL,
                                                    0, sizeof(data), 0, &block));
        assert(!CMBlockBufferAssureBlockMemory(block));
        assert(!CMBlockBufferReplaceDataBytes(data, block, 0, sizeof(data)));
        CMSampleBufferRef sample;
        assert(!CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, block, desc,
            160, CMTimeMake(tick, 100), NULL, &sample));
        CMSampleBufferRef out = [stream copyForDelivery:sample source:stream];
        assert(out && out != sample);
        assert(!CMBlockBufferCopyDataBytes(CMSampleBufferGetDataBuffer(out), 0, sizeof(copy), copy));
        CFRelease(out); CFRelease(sample); CFRelease(block);
        AudioBufferList list = {1, {{1, sizeof(data), data}}};
        SLProcessAudio(unit, noErr, 1, 160, &list, NULL);
        assert(!memcmp(data, copy, sizeof(copy)));
        // Find the first decay. Live cycles have a stable peak near 12000.
        if (first < 0 && abs(data[140]) < 11000) first = tick;
    }
    assert(first >= 6 && first < 40);
    // A route change or timestamp jump can occur without a wall-clock gap.
    // The new source is silent at the exact instant concealment would start.
    for (int jump = 0; jump < 2; ++jump) {
        nowMS = 1000;
        SLSetMicMode(SLMicExtreme, 0, 0);
        NSObject *other = [NSObject new];
        for (int tick = 0; tick <= first; ++tick, nowMS += 10) {
            int16_t data[160];
            for (int i = 0; i < 160; ++i)
                data[i] = tick == first ? 0 : 12000 * sin(2 * M_PI * 200 * i / 16000);
            CMBlockBufferRef block;
            assert(!CMBlockBufferCreateWithMemoryBlock(NULL, data, sizeof(data), kCFAllocatorNull,
                                                        NULL, 0, sizeof(data), 0, &block));
            CMSampleBufferRef sample;
            int pts = tick + (jump && tick == first ? 10 : 0);
            assert(!CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, block, desc,
                160, CMTimeMake(pts, 100), NULL, &sample));
            id source = !jump && tick == first ? other : stream;
            CMSampleBufferRef out = [stream copyForDelivery:sample source:source];
            assert(out && out != sample);
            if (tick == first) {
                int16_t copy[160];
                assert(!CMBlockBufferCopyDataBytes(CMSampleBufferGetDataBuffer(out), 0, sizeof(copy), copy));
                for (int i = 0; i < 160; ++i) assert(!copy[i]);
            }
            CFRelease(out); CFRelease(sample); CFRelease(block);
        }
    }
    CFRelease(desc);
    for (int scenario = 0; scenario < 7; ++scenario) {
        nowMS = 1000;
        SLSetMicMode(SLMicExtreme, 0, 0);
        int16_t data[160];
        AudioBufferList list = {1, {{1, sizeof(data), data}}};
        for (int tick = 0; tick < first; ++tick, nowMS += 10) {
            for (int i = 0; i < 160; ++i)
                data[i] = 12000 * sin(2 * M_PI * 200 * i / 16000);
            SLProcessAudio(unit, noErr, 1, 160, &list, NULL);
        }
        if (scenario == 1) {
            SLSetSilence(YES);
            SLProcessAudio(unit, noErr, 1, 160, &list, NULL);
            for (int i = 0; i < 160; ++i) assert(!data[i]);
            SLSetSilence(NO);
        }
        if (scenario == 2) SLTrackUnit(unit, &format);
        if (scenario == 3) nowMS += 200;
        if (scenario == 4) SLSetMicMode(SLMicLight, 0, 0);
        if (scenario == 5) {
            AudioUnitRenderActionFlags flags = kAudioUnitRenderAction_OutputIsSilence;
            SLProcessAudio(unit, noErr, 1, 160, &list, &flags);
        }
        if (scenario == 6) SLProcessAudio(unit, -1, 1, 160, &list, NULL);
        BOOL resumed = NO;
        for (int tick = 0; tick < 44; ++tick, nowMS += 10) {
            for (int i = 0; i < 160; ++i)
                data[i] = scenario ? 0 : 12000 * sin(2 * M_PI * 600 * i / 16000);
            SLProcessAudio(unit, noErr, 1, 160, &list, NULL);
            if (scenario) {
                for (int i = 0; i < 160; ++i) assert(!data[i]);
            } else {
                if (tick == 0) assert(data[20] > 8000 && data[60] < -8000);
                if (tick == 10) for (int i = 0; i < 160; ++i) assert(!data[i]);
                if (data[20] < -9000 && data[60] > 9000) resumed = YES;
            }
        }
        assert(scenario || resumed);
    }
    SLSetSilence(YES);
    dispatch_apply(2, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t worker) {
        for (int i = 0; i < 20000; ++i) {
            if (worker) {
                SLTrackUnit(unit, &mono);
            } else {
                int16_t value = 123;
                AudioBufferList list = {1, {{1, sizeof(value), &value}}};
                SLProcessAudio(unit, noErr, 1, 1, &list, NULL);
                assert(!value);
            }
        }
    });
    SLTrackUnit(unit, NULL);
    puts("Concealment passed: pitch, loss, recovery, capture parity and history isolation");
}

static void dropouts(AudioUnit unit, CMSampleBufferRef original, CMSampleBufferRef unknown) {
    SLTrackUnit(unit, &mono);
    SLSetSilence(NO);
    nowMS = (uint64_t)UINT32_MAX - 100;
    SLSetMicMode(SLMicCustom, 7, 11);
    assert(SLGetMicMode() == SLMicCustom && !SLAudioRecent());
    for (int cycle = 0; cycle < 3; ++cycle) {
        checkMicFrame(unit, original, NO);
        assert(SLAudioRecent());
        nowMS += 699;
        checkMicFrame(unit, original, NO);
        ++nowMS;
        checkMicFrame(unit, original, YES);
        nowMS += 1099;
        checkMicFrame(unit, original, YES);
        ++nowMS;
    }
    nowMS += 750;
    assert(!SLAudioRecent());
    assert(![stream copyForDelivery:unknown source:stream] && !SLAudioRecent());
    SLSetMicMode(SLMicCustom, 0, 1000);
    checkMicFrame(unit, original, NO);
    nowMS += 100;
    checkMicFrame(unit, original, YES);
    nowMS += 3000;
    checkMicFrame(unit, original, NO);
    SLSetSilence(YES);
    for (SLMicMode mode = SLMicClean; mode <= SLMicCustom; ++mode) {
        SLSetMicMode(mode, 3, 10);
        assert(SLSilenceRequested());
        checkMicFrame(unit, original, YES);
        nowMS += 3500;
        checkMicFrame(unit, original, YES);
    }
    SLSetMicMode(SLMicClean, 0, 0);
    SLSetSilence(NO);
    checkMicFrame(unit, original, NO);
    assert(!SLAudioRecent());
    SLTrackUnit(unit, NULL);
    puts("Mic passed: two capture paths, presets, boundaries, wrap, reset and manual mute priority");
}

static OSStatus failUnit(AudioUnit unit) { return -1; }
static OSStatus passUnit(AudioUnit unit) { return noErr; }
static OSStatus restartDuringStop(AudioUnit unit) {
    return SLStartInput(unit, &mono, SLInputConfirmed, passUnit);
}
static OSStatus stopDuringStart(AudioUnit unit) {
    assert(!SLEndInput(unit, passUnit));
    return noErr;
}
static OSStatus stopDuringFailedStart(AudioUnit unit) {
    assert(!SLEndInput(unit, passUnit));
    return -1;
}
static OSStatus overlappingFailStart(AudioUnit unit) {
    return SLStartInput(unit, &mono, SLInputConfirmed, failUnit);
}
static OSStatus failedRestartDuringStop(AudioUnit unit) {
    assert(SLStartInput(unit, &mono, SLInputConfirmed, failUnit));
    return noErr;
}

static void checkMuted(AudioUnit unit) {
    int16_t value = 12345;
    AudioBufferList data = {1, {{1, sizeof(value), &value}}};
    SLProcessAudio(unit, noErr, 1, 1, &data, NULL);
    assert(!value && SLSilenceRequested() && SLAudioRecent());
}

static void lifecycle(void) {
    int tags[17];
    AudioUnit unit = (AudioUnit)&tags[0];
    SLSetSilence(YES);
    AudioStreamBasicDescription unknown = {0};
    assert(!SLStartInput(unit, NULL, SLInputUnknown, passUnit) && !SLIsInput(unit));
    assert(SLStartInput(unit, &mono, SLInputConfirmed, failUnit) && !SLIsInput(unit));
    // Overlapping failed starts on an inactive unit must not leave it enrolled.
    assert(SLStartInput(unit, &mono, SLInputConfirmed, overlappingFailStart) && !SLIsInput(unit));
    // A confirmed mic whose stream format query fails on first start still enrolls for mute.
    assert(!SLStartInput(unit, NULL, SLInputConfirmed, passUnit) && SLIsInput(unit));
    checkMuted(unit);
    assert(!SLEndInput(unit, passUnit) && !SLIsInput(unit));
    // An overlapping Stop during Start must never unregister a newly started mic.
    assert(!SLStartInput(unit, &mono, SLInputConfirmed, stopDuringStart) && SLIsInput(unit));
    checkMuted(unit);
    // Conversely, if an active mic is stopped during a failing restart, it must unregister.
    assert(SLStartInput(unit, &mono, SLInputConfirmed, stopDuringFailedStart) && !SLIsInput(unit));
    // And if Stop started before a failing restart, it must also unregister.
    assert(!SLStartInput(unit, &mono, SLInputConfirmed, passUnit) && SLIsInput(unit));
    assert(!SLEndInput(unit, failedRestartDuringStop) && !SLIsInput(unit));
    for (int i = 0; i < 17; i++) {
        AudioUnit current = (AudioUnit)&tags[i];
        assert(!SLStartInput(current, &mono, SLInputConfirmed, passUnit));
        checkMuted(current);
    }
    AudioStreamBasicDescription changed = mono;
    changed.mFormatFlags |= kAudioFormatFlagIsBigEndian;
    assert(SLStartInput(unit, &changed, SLInputConfirmed, failUnit));
    checkMuted(unit);
    assert(SLStartInput(unit, NULL, SLInputInactive, failUnit));
    checkMuted(unit);
    assert(SLEndInput(unit, failUnit));
    checkMuted(unit);
    SLSetSilence(NO);
    SLSetMicMode(SLMicChoppy, 0, 0);
    int16_t values[4] = {3000, -3000, 3000, -3000};
    AudioBufferList list = {1, {{1, sizeof(values), values}}};
    SLProcessAudio(unit, noErr, 1, 4, &list, NULL);
    assert(values[0] != 3000 && SLAudioRecent() && !SLAudioUnavailable());
    SLProcessAudio(unit, -1, 1, 4, &list, NULL);
    assert(SLAudioUnavailable());
    assert(!SLStartInput(unit, &unknown, SLInputUnknown, passUnit));
    values[0] = 3000;
    SLProcessAudio(unit, noErr, 1, 4, &list, NULL);
    assert(values[0] == 3000 && SLAudioUnavailable() && !SLAudioRecent());
    SLSetSilence(YES);
    checkMuted(unit);
    assert(!SLStartInput(unit, NULL, SLInputInactive, passUnit) && !SLIsInput(unit));
    assert(!SLStartInput(unit, &mono, SLInputConfirmed, passUnit));
    SLSetMicMode(SLMicClean, 0, 0);
    SLSetSilence(YES);
    assert(!SLEndInput(unit, restartDuringStop));
    checkMuted(unit);
    for (int i = 0; i < 17; i++) {
        AudioUnit current = (AudioUnit)&tags[i];
        assert(!SLEndInput(current, passUnit) && !SLIsInput(current));
    }
    SLSetSilence(NO);
    puts("Audio lifecycle passed: rollback, stop, concurrent start/stop and 17 live inputs");
}

static void audio(void) {
    stream = [SLAudioStream new];
    int tag, other;
    AudioUnit unit = (AudioUnit)&tag;
    int16_t a[] = {91, 2, -3, 92};
    float b[] = {5, -5};
    struct { UInt32 count; AudioBuffer buffers[2]; } stereo =
        {2, {{1, 4, a + 1}, {1, sizeof(b), b}}};
    AudioBufferList *data = (AudioBufferList *)&stereo;
    AudioUnitRenderActionFlags flags = 1;
    SLTrackUnit(unit, &mono);
    SLProcessAudio(unit, noErr, 1, 2, data, &flags);
    SLSetSilence(YES);
    SLProcessAudio(unit, -1, 1, 2, data, &flags);
    SLProcessAudio(unit, noErr, 0, 2, data, &flags);
    SLProcessAudio((AudioUnit)&other, noErr, 1, 2, data, &flags);
    assert(!SLAudioRecent() && a[1] == 2 && b[1] == -5 && flags == 1);
    SLProcessAudio(unit, noErr, 1, 2, data, &flags);
    assert(SLAudioRecent() && flags == (1 | kAudioUnitRenderAction_OutputIsSilence));
    assert(a[0] == 91 && a[1] == 0 && a[2] == 0 && a[3] == 92 && !b[0] && !b[1]);
    SLTrackUnit(unit, NULL);
    assert(!SLIsInput(unit));
    a[1] = 3;
    SLProcessAudio(unit, noErr, 1, 2, data, NULL);
    assert(a[1] == 3);
    AudioStreamBasicDescription pcm = {48000, kAudioFormatLinearPCM,
        kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, 4, 1, 4, 2, 16, 0};
    CMAudioFormatDescriptionRef format;
    assert(!CMAudioFormatDescriptionCreate(NULL, &pcm, 0, NULL, 0, NULL, NULL, &format));
    CMBlockBufferRef bytes;
    assert(!CMBlockBufferCreateWithMemoryBlock(NULL, NULL, 64, NULL, NULL, 0, 64, 0, &bytes));
    assert(!CMBlockBufferFillDataBytes(17, bytes, 0, 64));
    CMSampleBufferRef original;
    assert(!CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, bytes, format,
        16, CMTimeMake(1, 2), NULL, &original));
    CMSampleBufferRef silent = [stream copyForDelivery:original source:stream];
    assert(silent && CMSampleBufferGetNumSamples(silent) == 16);
    assert(CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(silent), CMTimeMake(1,2)) == 0);
    uint8_t out[64];
    assert(!CMBlockBufferCopyDataBytes(CMSampleBufferGetDataBuffer(silent), 0, 64, out));
    for (int i = 0; i < 64; ++i) assert(!out[i]);
    assert(!CMBlockBufferCopyDataBytes(bytes, 0, 64, out) && out[1] == 17);
    assert(SLAudioRecent());
    assert(![stream copyForDelivery:NULL source:stream] && !SLAudioRecent());
    pcm.mFormatFlags = kAudioFormatFlagIsPacked;
    CMAudioFormatDescriptionRef unsupported;
    assert(!CMAudioFormatDescriptionCreate(NULL, &pcm, 0, NULL, 0, NULL, NULL, &unsupported));
    CMSampleBufferRef unknown;
    assert(!CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, bytes, unsupported,
        16, CMTimeMake(1, 2), NULL, &unknown));
    assert(![stream copyForDelivery:unknown source:stream] && !SLAudioRecent());
    presets(unit, original);
    concealment(unit);
    dropouts(unit, original, unknown);
    // Non-finite floats, 8 kHz / 192 kHz limits, 8-channel planar, and 9-channel rejection.
    AudioStreamBasicDescription f32 = {8000, kAudioFormatLinearPCM,
        kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 4, 1, 4, 1, 32, 0};
    SLSetSilence(NO);
    SLSetMicMode(SLMicLight, 0, 0);
    SLTrackUnit(unit, &f32);
    float dirty[8] = {NAN, INFINITY, -INFINITY, 2.5f, -2.5f, 0.25f, -0.25f, 0.f};
    AudioBufferList flist = {1, {{1, sizeof(dirty), dirty}}};
    SLProcessAudio(unit, noErr, 1, 8, &flist, NULL);
    assert(SLAudioRecent() && !SLAudioUnavailable());
    for (int i = 0; i < 8; ++i) assert(isfinite(dirty[i]) && dirty[i] >= -1.f && dirty[i] <= 1.f);
    f32.mSampleRate = 192000;
    SLTrackUnit(unit, &f32);
    SLProcessAudio(unit, noErr, 1, 8, &flist, NULL);
    assert(SLAudioRecent() && !SLAudioUnavailable());
    // Planar SLPCM on AVCaptureAudioDataOutput passes through with amber on preset, drops on mute.
    AudioStreamBasicDescription planarDesc = {48000, kAudioFormatLinearPCM,
        kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsPacked,
        4, 1, 4, 2, 32, 0};
    CMAudioFormatDescriptionRef pfmt;
    assert(!CMAudioFormatDescriptionCreate(NULL, &planarDesc, 0, NULL, 0, NULL, NULL, &pfmt));
    CMBlockBufferRef pblk;
    assert(!CMBlockBufferCreateWithMemoryBlock(NULL, NULL, 64, NULL, NULL, 0, 64, 0, &pblk));
    assert(!CMBlockBufferFillDataBytes(0, pblk, 0, 64));
    CMSampleBufferRef psample;
    assert(!CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, pblk, pfmt,
        8, CMTimeMake(1, 2), NULL, &psample));
    CMSampleBufferRef ppass = [stream copyForDelivery:psample source:stream];
    assert(ppass == psample && SLAudioUnavailable() && !SLAudioRecent());
    CFRelease(ppass);
    SLSetSilence(YES);
    assert(![stream copyForDelivery:psample source:stream] && SLAudioUnavailable() && !SLAudioRecent());
    CFRelease(psample); CFRelease(pblk); CFRelease(pfmt);
    SLSetSilence(NO);
    SLSetMicMode(SLMicClean, 0, 0);
    // Deterministic mid-callback mute toggle: flip mute inside NowNS() after
    // the initial muted == NO read so Begin() fails on generation mismatch.
    SLTrackUnit(unit, &mono);
    SLSetSilence(NO);
    SLSetMicMode(SLMicChoppy, 0, 0);
    int16_t mid[16];
    for (int j = 0; j < 16; ++j) mid[j] = 1000;
    AudioBufferList midList = {1, {{1, sizeof(mid), mid}}};
    AudioUnitRenderActionFlags midFlags = 0;
    muteOnClock = YES;
    SLProcessAudio(unit, noErr, 1, 16, &midList, &midFlags);
    assert(!muteOnClock && SLSilenceRequested() && SLAudioRecent() && !SLAudioUnavailable());
    assert((midFlags & kAudioUnitRenderAction_OutputIsSilence) != 0);
    for (int j = 0; j < 16; ++j) assert(mid[j] == 0);
    // Mid-callback mute race against an active preset must zero audio, set
    // OutputIsSilence, and never flag unavailable.
    for (int round = 0; round < 300; ++round) {
        SLSetSilence(NO);
        __block AudioUnitRenderActionFlags fl = 0;
        int16_t storage[512];
        int16_t *buf = storage;
        for (int j = 0; j < 512; ++j) buf[j] = 1000;
        dispatch_apply(2, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t worker) {
            if (worker) {
                SLSetSilence(YES);
            } else {
                AudioBufferList bl = {1, {{1, sizeof(storage), buf}}};
                SLProcessAudio(unit, noErr, 1, 512, &bl, &fl);
            }
        });
        assert(SLSilenceRequested() && !SLAudioUnavailable());
        if (fl & kAudioUnitRenderAction_OutputIsSilence) {
            for (int j = 0; j < 512; ++j) assert(buf[j] == 0);
        }
    }
    SLSetSilence(NO);
    SLSetMicMode(SLMicClean, 0, 0);
    SLTrackUnit(unit, NULL);
    CFRelease(unknown); CFRelease(unsupported);
    SLSetSilence(NO);
    CMSampleBufferRef live = [stream copyForDelivery:original source:stream];
    assert(live == original && !SLAudioRecent());
    CFRelease(live);
    CFRelease(silent); CFRelease(original); CFRelease(bytes); CFRelease(format);
    puts("Audio passed: stereo, bounds, flags, bypass, disposal, timestamped PCM");
}

static void frameEpoch(SLVideo *video, id source, OSType type, int tick, int value, int expected, int width, int epoch) {
    CVPixelBufferRef image;
    assert(!CVPixelBufferCreate(NULL, width, width / 2, type, NULL, &image));
    BOOL planar = CVPixelBufferIsPlanar(image);
    assert(!CVPixelBufferLockBaseAddress(image, 0));
    uint8_t *first = planar ? CVPixelBufferGetBaseAddressOfPlane(image, 0) : CVPixelBufferGetBaseAddress(image);
    first[0] = value;
    if (planar) *(uint8_t *)CVPixelBufferGetBaseAddressOfPlane(image, 1) = value + 1;
    CVPixelBufferUnlockBaseAddress(image, 0);
    CMVideoFormatDescriptionRef format;
    assert(!CMVideoFormatDescriptionCreateForImageBuffer(NULL, image, &format));
    CMSampleTimingInfo timing = {CMTimeMake(1,8), CMTimeMakeWithEpoch(tick,8,epoch), kCMTimeInvalid};
    CMSampleBufferRef sample;
    assert(!CMSampleBufferCreateReadyWithImageBuffer(NULL, image, format, &timing, &sample));
    CMSampleBufferRef out = [video copyFrame:sample source:source output:source];
    if (video.mode == SLLive || (type == kCVPixelFormatType_OneComponent8 && video.mode == SLRandomFreeze)) {
        assert(out == sample && !video.recent && !video.bufferedBytes);
        CFRelease(out);
    }
    else if (expected == -1) assert(!out);
    else {
        assert(out && video.recent && video.bufferedBytes <= 40 * 1024 * 1024);
        assert(!CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(out), timing.presentationTimeStamp));
        CVPixelBufferRef pixels = CMSampleBufferGetImageBuffer(out);
        assert(pixels != image && !CVPixelBufferLockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly));
        uint8_t *p = planar ? CVPixelBufferGetBaseAddressOfPlane(pixels, 0) : CVPixelBufferGetBaseAddress(pixels);
        if (*p != expected) fprintf(stderr, "tick %d mode %ld expected %d got %d\n", tick, (long)video.mode, expected, *p);
        assert(*p == expected);
        if (planar) assert(*(uint8_t *)CVPixelBufferGetBaseAddressOfPlane(pixels, 1) == expected + 1);
        CVPixelBufferUnlockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly);
        CFRelease(out);
    }
    CFRelease(sample); CFRelease(format); CVPixelBufferRelease(image);
}

static void frame(SLVideo *video, id source, OSType type, int tick, int value, int expected, int width) {
    frameEpoch(video, source, type, tick, value, expected, width, 0);
}

// Generate constant-color frames so loss of detail during scaling cannot
// hide an incorrect timestamp, a swapped chroma pair or an early live frame.
static int motion(SLVideo *video, id source, OSType type, int tick, int hz, int width) {
    int height = width == 3840 ? 2160 : width / 2;
    CVPixelBufferRef image;
    assert(!CVPixelBufferCreate(NULL, width, height, type, NULL, &image));
    BOOL planar = CVPixelBufferIsPlanar(image);
    assert(!CVPixelBufferLockBaseAddress(image, 0));
    int color = 30 + tick % 160;
    if (planar) {
        memset(CVPixelBufferGetBaseAddressOfPlane(image, 0), color,
               CVPixelBufferGetBytesPerRowOfPlane(image, 0) * height);
        uint8_t *uv = CVPixelBufferGetBaseAddressOfPlane(image, 1);
        uint8_t pair[] = {51, 199};
        memset_pattern4(uv, (uint8_t[]){pair[0], pair[1], pair[0], pair[1]},
                        CVPixelBufferGetBytesPerRowOfPlane(image, 1) * height / 2);
    } else {
        memset(CVPixelBufferGetBaseAddress(image), color, CVPixelBufferGetBytesPerRow(image) * height);
    }
    CVPixelBufferUnlockBaseAddress(image, 0);
    CMVideoFormatDescriptionRef format;
    assert(!CMVideoFormatDescriptionCreateForImageBuffer(NULL, image, &format));
    CMSampleTimingInfo timing = {CMTimeMake(1,hz), CMTimeMake(tick,hz), kCMTimeInvalid};
    CMSampleBufferRef sample;
    assert(!CMSampleBufferCreateReadyWithImageBuffer(NULL, image, format, &timing, &sample));
    CMSampleBufferRef out = [video copyFrame:sample source:source output:source];
    assert(out && video.recent && video.bufferedBytes <= 40 * 1024 * 1024);
    assert(!CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(out), timing.presentationTimeStamp));
    CVPixelBufferRef pixels = CMSampleBufferGetImageBuffer(out);
    assert(CMVideoFormatDescriptionMatchesImageBuffer(format, pixels));
    assert(!CVPixelBufferLockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly));
    uint8_t *p = planar ? CVPixelBufferGetBaseAddressOfPlane(pixels, 0) : CVPixelBufferGetBaseAddress(pixels);
    int result = p[0] - 30;
    if (planar) {
        uint8_t *uv = CVPixelBufferGetBaseAddressOfPlane(pixels, 1);
        assert(abs(uv[0] - 51) <= 1 && abs(uv[1] - 199) <= 1);
    }
    CVPixelBufferUnlockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly);
    CFRelease(out); CFRelease(sample); CFRelease(format); CVPixelBufferRelease(image);
    return result;
}

static void effects(void) {
    SLVideo *video = [SLVideo new];
    NSObject *source = [NSObject new];
    video.mode = SLRandomFreeze;
    int start = -1, resumed = -1, holds = 0;
    for (int i = 0; i < 900; ++i) {
        int value = motion(video, source, '420v', i, 10, 64);
        if (video.holdingRandomFrame) {
            if (start < 0) {
                start = i;
                if (resumed == -1) assert(i >= 30 && i <= 70);
                else assert(i - resumed >= 80 && i - resumed <= 220);
            }
            assert(value == start % 160);
        } else {
            if (start >= 0) {
                assert(i - start >= 5 && i - start <= 40);
                ++holds;
                resumed = i;
                start = -1;
            }
            assert(value == i % 160 && !video.bufferedBytes);
        }
    }
    assert(holds >= 4);
    for (NSNumber *rate in @[@1, @3, @5, @10]) {
        int fps = rate.intValue;
        [video applyMode:SLLowFPS delay:2 fps:fps];
        for (int i = 0; i < 75; ++i)
            assert(motion(video, source, '420f', i, 30, 64) == i - i % (30 / fps));
    }
    [video applyMode:SLCustom delay:1.5 fps:5];
    for (int i = 0; i < 120; i++)
        assert(motion(video, source, 'BGRA', i, 30, 64) == MAX(0, (i - 45) / 6 * 6));
    [video applyMode:SLCustom delay:0 fps:7];
    int changes = 0, prior = -1;
    for (int i = 0; i < 90; i++) {
        int value = motion(video, source, '420v', i, 30, 64);
        if (value != prior) ++changes;
        prior = value;
    }
    assert(changes == 21);
    // A late second snapshot still occupies the final free slot when the
    // next capture deadline arrives. Keep the delayed view until it ages out.
    video.mode = SLDelay3;
    int ticks[] = {0, 7, 12, 18, 24, 30, 31};
    for (size_t i = 0; i < sizeof(ticks) / sizeof(ticks[0]); ++i) {
        int tick = ticks[i];
        assert(motion(video, source, 'BGRA', tick, 8, 1920) == (tick < 31 ? 0 : 7));
    }
    for (int seconds = 1; seconds <= 3; ++seconds) {
        [video applyMode:SLSmooth delay:seconds fps:1];
        for (int i = 0; i < seconds * 30 + 35; i++) {
            int value = motion(video, source, seconds == 2 ? 'BGRA' : '420f', i, 30, 1280);
            assert(abs(value - MAX(0, i - 30 * seconds)) <= 1);
        }
    }
    video.mode = SLRandomFreeze;
    for (int i = 0; i < 80 && !video.holdingRandomFrame; ++i)
        motion(video, source, '420f', i, 10, 64);
    assert(video.holdingRandomFrame);
    [video flush];
    assert(!video.bufferedBytes && !video.holdingRandomFrame && !video.recent);
    assert(motion(video, source, '420f', 81, 10, 64) == 81);
    frame(video, source, kCVPixelFormatType_OneComponent8, 65, 1, -1, 64);
    puts("Effects passed: random holds and recovery, low FPS, custom timing, smooth delay and scaling");
}

int main(void) {
    @autoreleasepool {
        lifecycle();
        audio();
        effects();
        SLVideo *video = [SLVideo new];
        NSObject *a = [NSObject new], *b = [NSObject new];
        frame(video, a, 'BGRA', 0, 0, -1, 68);
        for (SLMode m = SLFreeze; m <= SLDelay3; ++m) {
            video.mode = m;
            assert(!video.bufferedBytes && !video.recent);
            for (int i = 0; i < 64; ++i)
                frame(video, a, '420f', i, i, m ? MAX(0, i - i % 2 - 8 * m) : 0, 68);
        }
        frame(video, b, '420f', 64, 77, 77, 68);
        frame(video, b, '420v', 65, 78, 78, 68);
        frame(video, b, 'BGRA', 66, 79, 79, 68);
        frame(video, b, 'BGRA', 0, 80, 80, 68);
        frame(video, b, 'BGRA', 32, 81, 81, 68);
        for (int i = 0; i <= 48; i++)
            frame(video, a, 'BGRA', i, i, MAX(0, (i - 24) / 6 * 6), 1920);
        [video flush];
        assert(!video.bufferedBytes && !video.recent);
        video.mode = SLFreeze;
        frame(video, a, '420f', 0, 7, 7, 68);
        [video flushIfUsing:@[b] outputs:@[]];
        frame(video, a, '420f', 1, 8, 7, 68);
        [video flushIfUsing:@[a] outputs:@[]];
        frame(video, a, '420f', 2, 9, -1, 68);
        assert(!video.recent && !video.bufferedBytes);
        video.mode = SLFreeze;
        frame(video, a, '420f', 3, 10, 10, 68);
        frame(video, b, '420f', 4, 11, -1, 68);
        assert(video.needsRefreeze);
        video.mode = SLFreeze;
        frameEpoch(video, a, 'BGRA', 1, 71, 71, 68, 1);
        frameEpoch(video, a, 'BGRA', 2, 189, -1, 68, 2);
        assert(video.needsRefreeze && !video.bufferedBytes);
        video.mode = SLDelay1;
        frameEpoch(video, a, 'BGRA', 1, 71, 71, 68, 1);
        frameEpoch(video, a, 'BGRA', 2, 189, 189, 68, 2);
        [video flushIfUsing:@[] outputs:@[b]];
        assert(video.bufferedBytes);
        [video flushIfUsing:@[] outputs:@[a]];
        assert(!video.bufferedBytes);
        for (int i = 0; i <= 6; ++i)
            assert(motion(video, a, 'BGRA', i, 4, 3840) == MAX(0, i - 4));
        [video flushIfUsing:@[] outputs:@[]];
        [video releaseIdleFrames];
        assert(video.bufferedBytes);
        nowMS += 1600;
        [video releaseIdleFrames];
        assert(!video.bufferedBytes);
        // Unsupported format drops and marks unavailable in Freeze/Delay.
        video.mode = SLFreeze;
        frame(video, a, kCVPixelFormatType_OneComponent8, 0, 1, -1, 68);
        assert(video.unavailable && !video.bufferedBytes);
        // Detached delegate callback must not repopulate video state.
        atomic_bool detached = true;
        CVPixelBufferRef pbuf;
        assert(!CVPixelBufferCreate(NULL, 64, 32, 'BGRA', NULL, &pbuf));
        CMVideoFormatDescriptionRef pfmt;
        assert(!CMVideoFormatDescriptionCreateForImageBuffer(NULL, pbuf, &pfmt));
        CMSampleTimingInfo ptime = {CMTimeMake(1, 30), CMTimeMake(1, 30), kCMTimeInvalid};
        CMSampleBufferRef psamp;
        assert(!CMSampleBufferCreateReadyWithImageBuffer(NULL, pbuf, pfmt, &ptime, &psamp));
        assert(![video copyFrame:psamp source:a output:a detached:&detached] && !video.bufferedBytes);
        // Invalid PTS clears state and marks unavailable.
        CMSampleTimingInfo badTime = {CMTimeMake(1, 30), kCMTimeInvalid, kCMTimeInvalid};
        CMSampleBufferRef badSamp;
        assert(!CMSampleBufferCreateReadyWithImageBuffer(NULL, pbuf, pfmt, &badTime, &badSamp));
        assert(![video copyFrame:badSamp source:a output:a] && video.unavailable);
        CFRelease(badSamp); CFRelease(psamp); CFRelease(pfmt); CVPixelBufferRelease(pbuf);
        // Different input IOSurface row alignment must not falsely clear Freeze or fail output creation.
        video.mode = SLFreeze;
        NSDictionary *paddedAttrs = @{(id)kCVPixelBufferBytesPerRowAlignmentKey: @4096};
        for (int tick = 0; tick < 3; ++tick) {
            CVPixelBufferRef padded;
            assert(!CVPixelBufferCreate(NULL, 68, 34, 'BGRA', (__bridge CFDictionaryRef)paddedAttrs, &padded));
            assert(!CVPixelBufferLockBaseAddress(padded, 0));
            *(uint8_t *)CVPixelBufferGetBaseAddress(padded) = 42 + tick;
            CVPixelBufferUnlockBaseAddress(padded, 0);
            CMVideoFormatDescriptionRef fmt;
            assert(!CMVideoFormatDescriptionCreateForImageBuffer(NULL, padded, &fmt));
            CMSampleTimingInfo ti = {CMTimeMake(1, 30), CMTimeMake(tick, 30), kCMTimeInvalid};
            CMSampleBufferRef s;
            assert(!CMSampleBufferCreateReadyWithImageBuffer(NULL, padded, fmt, &ti, &s));
            CMSampleBufferRef out = [video copyFrame:s source:a output:a];
            assert(out && !video.needsRefreeze);
            CVPixelBufferRef outPx = CMSampleBufferGetImageBuffer(out);
            assert(!CVPixelBufferLockBaseAddress(outPx, kCVPixelBufferLock_ReadOnly));
            assert(*(uint8_t *)CVPixelBufferGetBaseAddress(outPx) == 42);
            CVPixelBufferUnlockBaseAddress(outPx, kCVPixelBufferLock_ReadOnly);
            CFRelease(out); CFRelease(s); CFRelease(fmt); CVPixelBufferRelease(padded);
        }
        video.mode = SLLive;
        frame(video, b, '420f', 5, 12, -1, 68);
        puts("Video passed: live, freeze, delay, both planes, clock, format, source, byte cap and flush");
    }
}
