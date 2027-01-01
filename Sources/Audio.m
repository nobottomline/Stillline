#import "Media.h"
#import "Loss.h"
#import <stdatomic.h>
#import <time.h>
#import <os/lock.h>
#import <math.h>

// Never query the AudioUnit or allocate on the render thread. Only output
// units with a microphone input and signed/float PCM are registered at start.
typedef NS_ENUM(uint8_t, Encoding) { Unsupported, PCM16, PCM32, PCMFloat };
typedef struct {
    uint32_t rate;
    uint8_t channels, planar;
    Encoding encoding;
    uint8_t reserved;
} Layout;
_Static_assert(sizeof(Layout) == 8 && __atomic_always_lock_free(8, 0),
               "Use one lock-free atomic format snapshot");
_Static_assert(SLMicLight == 1 && SLMicChoppy == 2 && SLMicExtreme == 3,
               "Loss profiles index directly by SLMicMode");
// One lock-free preset snapshot. Only Custom uses 100 ms wall-clock steps.
typedef struct {
    uint32_t startMS;
    SLMicMode mode;
    uint8_t speech, gap, reserved;
} MicPattern;
static _Atomic(MicPattern) pattern;
_Static_assert(sizeof(MicPattern) == 8 && __atomic_always_lock_free(8, 0), "Lock-free mic state required");
// One history per input. A concurrent callback never waits for its owner.
typedef struct {
    atomic_bool busy;
    atomic_uint restart;
    unsigned seenRestart, seenChange;
    Layout layout;
    MicPattern pattern;
    uint64_t endNS, frames;
    Predictor channel[8];
} History;
static atomic_uint change;
// Entries are reused after stop. Grow only on start, never free an address
// a render callback could still be reading. Size follows peak concurrency.
typedef struct Input {
    struct Input *next;
    uint64_t revision, confirmedRevision;
    unsigned starting;
    BOOL active;
    Layout activeLayout;
    _Atomic(AudioUnit) unit;
    _Atomic(Layout) layout;
    History history;
} Input;
static _Atomic(Input *) inputs;
static atomic_uint_fast64_t unavailable;
static os_unfair_lock registration = OS_UNFAIR_LOCK_INIT;
static atomic_bool requested;
static atomic_uint_fast64_t lastWrite;
static atomic_uint_fast64_t lastPatternInput;
static atomic_uint activeAudioUnits;
static atomic_uint_fast64_t lastAudioStartNS, lastAudioRenderNS, lastAudioStreamNS;

#ifdef SL_TEST_AUDIO_CLOCK
extern uint64_t SLTestAudioClock(void);
#define NowNS SLTestAudioClock
#else
static inline uint64_t NowNS(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
#endif

void SLSetMicMode(SLMicMode mode, NSInteger speech, NSInteger gap) {
    MicPattern next = {.startMS = (uint32_t)(NowNS() / 1000000), .mode = mode};
    switch (mode) {
        case SLMicClean:
        case SLMicLight:
        case SLMicChoppy:
        case SLMicExtreme: break;
        case SLMicCustom:
            next.speech = MAX(1, MIN(30, speech));
            next.gap = MAX(1, MIN(30, gap));
            break;
        default: return;
    }
    atomic_store(&pattern, next);
    atomic_store(&unavailable, 0);
    atomic_fetch_add(&change, 1);
    atomic_store(&lastPatternInput, 0);
}

SLMicMode SLGetMicMode(void) {
    MicPattern p = atomic_load(&pattern);
    return p.mode;
}

static BOOL InGap(MicPattern p, uint64_t now) {
    if (p.mode != SLMicCustom) return NO;
    uint32_t elapsed = (uint32_t)(now / 1000000) - p.startMS;
    return elapsed % ((p.speech + p.gap) * 100) >= p.speech * 100;
}

static Layout Describe(const AudioStreamBasicDescription *f) {
    if (!SLPCM(f) || f->mFramesPerPacket != 1 ||
        !(f->mSampleRate >= 8000 && f->mSampleRate <= 192000) ||
        !f->mChannelsPerFrame || f->mChannelsPerFrame > 8 ||
        (f->mFormatFlags & (kAudioFormatFlagIsBigEndian | kLinearPCMFormatFlagsSampleFractionMask)))
        return (Layout){0};
    BOOL planar = (f->mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    BOOL floating = (f->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    if ((floating && (f->mFormatFlags & kAudioFormatFlagIsSignedInteger)) ||
        (f->mBitsPerChannel != 32 && (floating || f->mBitsPerChannel != 16)) ||
        f->mBytesPerFrame != (planar ? 1 : f->mChannelsPerFrame) * (f->mBitsPerChannel / 8))
        return (Layout){0};
    return (Layout){f->mSampleRate, f->mChannelsPerFrame, planar,
                    floating ? PCMFloat : f->mBitsPerChannel == 16 ? PCM16 : PCM32, 0};
}

static Input *Lookup(AudioUnit unit) {
    if (!unit) return NULL;
    for (Input *slot = atomic_load(&inputs); slot; slot = slot->next)
        if (atomic_load(&slot->unit) == unit) return slot;
    return NULL;
}

static History *FindInput(AudioUnit unit, Layout *layout, unsigned *restart) {
    Input *slot = Lookup(unit);
    if (!slot) return NULL;
    *restart = atomic_load(&slot->history.restart);
    *layout = atomic_load(&slot->layout);
    return atomic_load(&slot->unit) == unit ? &slot->history : NULL;
}

BOOL SLIsInput(AudioUnit unit) { return Lookup(unit) != NULL; }

// Only committed transitions under registration affect the count. Notify
// after unlocking so an observer can safely reenter the lifecycle hooks.
static BOOL SetSlotActive(Input *slot, BOOL active) {
    if (slot->active == active) return NO;
    slot->active = active;
    if (active) {
        atomic_store(&lastAudioStartNS, NowNS());
        atomic_fetch_add(&activeAudioUnits, 1);
    } else {
        atomic_fetch_sub(&activeAudioUnits, 1);
    }
    return YES;
}

BOOL SLHasActiveAudioUnits(void) { return atomic_load(&activeAudioUnits) != 0; }

static BOOL WithinGrace(uint64_t now, uint64_t when, uint64_t graceNS) {
    return when && (now <= when || now - when < graceNS);
}

BOOL SLAudioCaptureActive(uint64_t graceNS) {
    uint64_t now = NowNS();
    return WithinGrace(now, atomic_load(&lastAudioStreamNS), graceNS) ||
        WithinGrace(now, atomic_load(&lastAudioRenderNS), graceNS) ||
        (SLHasActiveAudioUnits() && WithinGrace(now, atomic_load(&lastAudioStartNS), graceNS));
}

// Hold registration only while publishing a layout, never across a system
// call. The revision prevents an older completion undoing a newer start.
static void Publish(Input *slot, AudioUnit unit, Layout layout) {
    History *h = &slot->history;
    if (!unit) atomic_store(&slot->unit, NULL);
    if (!atomic_exchange(&h->busy, true)) {
        memset(h->channel, 0, sizeof(h->channel));
        h->endNS = 0;
        atomic_store(&h->busy, false);
    }
    atomic_store(&slot->layout, layout);
    atomic_fetch_add(&h->restart, 1);
    if (unit) atomic_store(&slot->unit, unit);
    ++slot->revision;
}

static Input *Reserve(void) {
    for (Input *slot = atomic_load(&inputs); slot; slot = slot->next)
        if (!atomic_load(&slot->unit)) return slot;
    Input *slot = calloc(1, sizeof(*slot));
    if (slot) {
        slot->next = atomic_load(&inputs);
        atomic_store(&inputs, slot);
    }
    return slot;
}

OSStatus SLStartInput(AudioUnit unit, const AudioStreamBasicDescription *input,
                      SLInputState state, SLUnitOperation start) {
    if (!unit) return start(unit);
    os_unfair_lock_lock(&registration);
    Input *slot = Lookup(unit);
    // An unknown query preserves an existing microphone without reusing stale
    // PCM assumptions, but never enrolls an unrecognized unit.
    BOOL enroll = (state == SLInputConfirmed) || (slot && state == SLInputUnknown);
    Layout next = (state == SLInputConfirmed && input) ? Describe(input) : (Layout){0};
    if (enroll) {
        if (!slot) slot = Reserve();
        if (slot) {
            Publish(slot, unit, next);
            ++slot->starting;
        } else {
            atomic_store(&unavailable, NowNS());
            enroll = NO;
        }
    }
    uint64_t revision = slot ? slot->revision : 0;
    os_unfair_lock_unlock(&registration);

    OSStatus status = start(unit);
    // Keep the slot registered while any start is still in flight. Roll back
    // failed starts to the last confirmed layout (or clear if never active).
    if (slot) {
        BOOL changed = NO;
        os_unfair_lock_lock(&registration);
        if (enroll) {
            --slot->starting;
            if (!status) {
                if (revision >= slot->confirmedRevision) {
                    slot->confirmedRevision = revision;
                    slot->activeLayout = next;
                }
                changed = SetSlotActive(slot, YES);
            }
            if (!slot->starting) {
                if (slot->active) {
                    if (atomic_load(&slot->unit) == unit &&
                        slot->revision != slot->confirmedRevision)
                        Publish(slot, unit, slot->activeLayout);
                } else if (atomic_load(&slot->unit) == unit) {
                    slot->confirmedRevision = 0;
                    Publish(slot, NULL, (Layout){0});
                }
            }
        } else if (!status && state == SLInputInactive &&
                   slot->revision == revision && !slot->starting) {
            changed = SetSlotActive(slot, NO);
            slot->confirmedRevision = 0;
            slot->activeLayout = (Layout){0};
            Publish(slot, NULL, (Layout){0});
        }
        os_unfair_lock_unlock(&registration);
        if (changed) SLNotifyCaptureActivity();
    }
    return status;
}

OSStatus SLEndInput(AudioUnit unit, SLUnitOperation end) {
    if (!unit) return end(unit);
    os_unfair_lock_lock(&registration);
    Input *slot = Lookup(unit);
    uint64_t revision = slot ? slot->revision : 0;
    os_unfair_lock_unlock(&registration);
    OSStatus status = end(unit);
    if (!status && slot) {
        BOOL changed = NO;
        os_unfair_lock_lock(&registration);
        if (atomic_load(&slot->unit) == unit && slot->confirmedRevision <= revision) {
            changed = SetSlotActive(slot, NO);
            slot->confirmedRevision = 0;
            slot->activeLayout = (Layout){0};
            if (!slot->starting) Publish(slot, NULL, (Layout){0});
        }
        os_unfair_lock_unlock(&registration);
        if (changed) SLNotifyCaptureActivity();
    }
    return status;
}

#ifdef SL_TEST_AUDIO_CLOCK
static OSStatus Success(AudioUnit unit) { return noErr; }
void SLTrackUnit(AudioUnit unit, const AudioStreamBasicDescription *input) {
    if (input) SLStartInput(unit, input, SLInputConfirmed, Success);
    else SLEndInput(unit, Success);
}
#endif

BOOL SLAudioUnavailable(void) {
    uint64_t when = atomic_load(&unavailable);
    return when && NowNS() - when < 750000000;
}

void SLSetSilence(BOOL enabled) {
    atomic_store(&requested, enabled);
    atomic_store(&unavailable, 0);
    atomic_fetch_add(&change, 1);
    atomic_store(&lastWrite, 0);
    atomic_store(&lastPatternInput, 0);
}

BOOL SLSilenceRequested(void) { return atomic_load(&requested); }

BOOL SLAudioRecent(void) {
    BOOL muted = SLSilenceRequested();
    if (!muted && SLGetMicMode() == SLMicClean) return NO;
    uint64_t when = muted ? atomic_load(&lastWrite) : atomic_load(&lastPatternInput);
    return when && NowNS() - when < 750000000;
}

static BOOL IsPreset(SLMicMode mode) {
    return mode >= SLMicLight && mode <= SLMicExtreme;
}

static inline float ReadPCM(const uint8_t *src, Encoding encoding) {
    if (encoding == PCM16) {
        int16_t v;
        memcpy(&v, src, sizeof(v));
        return v / 32768.f;
    }
    if (encoding == PCM32) {
        int32_t v;
        memcpy(&v, src, sizeof(v));
        return v / 2147483648.f;
    }
    float v;
    memcpy(&v, src, sizeof(v));
    return isfinite(v) ? fminf(1, fmaxf(-1, v)) : 0;
}

static inline void WritePCM(uint8_t *dst, Encoding encoding, float value) {
    // A fused interpolation step can round just beyond full scale.
    value = fminf(1, fmaxf(-1, value));
    if (encoding == PCM16) {
        int16_t v = (int16_t)roundf(value * 32767.f);
        memcpy(dst, &v, sizeof(v));
    } else if (encoding == PCM32) {
        int32_t v = (int32_t)(value * 2147483647.0);
        memcpy(dst, &v, sizeof(v));
    } else {
        memcpy(dst, &value, sizeof(value));
    }
}

// A new route, pause, mute toggle or mode change invalidates the predictor.
// Use the sample count for packet boundaries so callback jitter cannot move them.
static BOOL Begin(History *h, Layout layout, MicPattern p, uint64_t now, UInt32 frames,
                  unsigned generation, unsigned restart) {
    if (atomic_exchange(&h->busy, true)) {
        atomic_fetch_add(&h->restart, 1);
        return NO;
    }
    // A slot can be reassigned while an earlier render is validating buffers.
    if (restart != atomic_load(&h->restart) || generation != atomic_load(&change)) {
        atomic_store(&h->busy, false);
        return NO;
    }
    if (!h->endNS || h->seenChange != generation || h->seenRestart != restart ||
        memcmp(&layout, &h->layout, sizeof(layout)) ||
        memcmp(&p, &h->pattern, sizeof(p)) ||
        now > h->endNS + 40000000 || now + 1000000000 < h->endNS) {
        memset(h->channel, 0, sizeof(h->channel));
        h->frames = 0;
        h->layout = layout;
        h->pattern = p;
        h->seenChange = generation;
        h->seenRestart = restart;
    }
    h->endNS = now + frames * 1000000000ull / layout.rate;
    return YES;
}

static void Finish(History *h, UInt32 frames) {
    h->frames += frames;
    atomic_store(&h->busy, false);
}

// Average short windows, quantize on a square-root scale to retain quiet
// syllables, then interpolate between window centers at the original rate.
// Share the loss schedule across channels, never the waveform.
static void ApplyPreset(uint8_t *data, UInt32 frames, unsigned channels, Layout layout,
                        MicPattern p, History *h, unsigned firstChannel) {
    LossProfile profile = profiles[p.mode];
    unsigned target = MIN(layout.rate, profile.rate);
    unsigned bytes = layout.encoding == PCM16 ? 2 : 4;
    unsigned stride = channels * bytes;
    for (unsigned c = 0; c < channels; ++c) {
        Predictor *voice = &h->channel[firstChannel + c];
        uint8_t *base = data + c * bytes;
        float previous = 0, lastCenter = 0;
        UInt32 write = 0;
        // Carry fractional spacing so 16 kHz input still loses detail on Light.
        unsigned phase = target / 2;
        for (UInt32 start = 0; start < frames;) {
            phase += layout.rate;
            unsigned count = MIN(phase / target, frames - start);
            phase %= target;
            float sum = 0;
            for (unsigned j = 0; j < count; ++j)
                sum += ReadPCM(base + (start + j) * stride, layout.encoding);
            float q = roundf(sqrtf(fabsf(sum / count)) * 255) / 255;
            uint64_t packet = (h->frames + start) * 50 / layout.rate;
            float sample = Conceal(voice, target, LostPacket(profile, p.startMS, packet), copysignf(q * q, sum));
            float center = start + (count - 1) * .5f;
            if (!start) previous = sample;
            float slope = start ? (sample - previous) / (center - lastCenter) : 0;
            while (write <= center) {
                WritePCM(base + write * stride, layout.encoding, previous + (write - lastCenter) * slope);
                ++write;
            }
            previous = sample;
            lastCenter = center;
            start += count;
        }
        for (; write < frames; ++write) WritePCM(base + write * stride, layout.encoding, previous);
    }
}

void SLProcessAudio(AudioUnit unit, OSStatus result, UInt32 bus, UInt32 frames,
                    AudioBufferList *data, AudioUnitRenderActionFlags *flags) {
    if (bus != 1) return;
    unsigned generation = atomic_load(&change);
    MicPattern p = atomic_load(&pattern);
    BOOL muted = SLSilenceRequested();
    Layout layout;
    if (!muted && p.mode == SLMicClean) {
        if (SLHasActiveAudioUnits() && result == noErr && frames && Lookup(unit)) {
            atomic_store(&lastAudioRenderNS, NowNS());
            SLNotifyCaptureEdge();
        }
        return;
    }
    unsigned restart;
    History *h = FindInput(unit, &layout, &restart);
    if (!h) return;
    if (result != noErr || !frames || !data || !data->mNumberBuffers) {
        atomic_store(&unavailable, NowNS());
        atomic_fetch_add(&h->restart, 1);
        return;
    }
    uint64_t now = NowNS();
    atomic_store(&lastAudioRenderNS, now);
    SLNotifyCaptureEdge();
    BOOL cut = muted || InGap(p, now);

    BOOL effect = !cut && IsPreset(p.mode);
    unsigned channels = layout.planar ? 1 : layout.channels;
    size_t bytes = (size_t)frames * channels * (layout.encoding == PCM16 ? 2 : 4);
    BOOL buffersValid = YES;
    BOOL complete = !effect || (layout.encoding && frames <= 1024 * 1024 &&
        data->mNumberBuffers == (layout.planar ? layout.channels : 1));
    for (UInt32 i = 0; i < data->mNumberBuffers; ++i) {
        AudioBuffer b = data->mBuffers[i];
        if (!b.mData || !b.mDataByteSize) { buffersValid = NO; complete = NO; continue; }
        if (effect && (b.mNumberChannels != channels || b.mDataByteSize < bytes)) complete = NO;
        if (cut) memset(b.mData, 0, b.mDataByteSize);
    }
    if (complete && effect && !(flags && (*flags & kAudioUnitRenderAction_OutputIsSilence))) {
        complete = Begin(h, layout, p, now, frames, generation, restart);
        if (complete) {
            for (UInt32 i = 0; i < data->mNumberBuffers; ++i)
                ApplyPreset(data->mBuffers[i].mData, frames, channels, layout, p, h, i);
            Finish(h, frames);
        }
    } else {
        atomic_fetch_add(&h->restart, 1);
    }
    if (!cut && SLSilenceRequested()) {
        for (UInt32 i = 0; i < data->mNumberBuffers; ++i) {
            AudioBuffer b = data->mBuffers[i];
            if (b.mData && b.mDataByteSize) memset(b.mData, 0, b.mDataByteSize);
        }
        complete = buffersValid;
        cut = muted = YES;
    }
    if (complete && cut && flags) *flags |= kAudioUnitRenderAction_OutputIsSilence;
    atomic_store(&unavailable, complete ? 0 : now);
    atomic_store(muted ? &lastWrite : &lastPatternInput, complete ? now : 0);
}

BOOL SLPCM(const AudioStreamBasicDescription *format) {
    return format && format->mFormatID == kAudioFormatLinearPCM &&
        (format->mFormatFlags & (kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsFloat));
}

// Some clients use an AVCaptureAudioDataOutput instead of RemoteIO. Its
// delegate queue can allocate, but the capture pool is still read-only.
static CMSampleBufferRef CopyPCMForEffect(CMSampleBufferRef sample, BOOL cut, MicPattern p,
                                           uint64_t now, History *h, unsigned generation) {
    if (!sample) return NULL;
    CMFormatDescriptionRef desc = CMSampleBufferGetFormatDescription(sample);
    if (!desc || CMFormatDescriptionGetMediaType(desc) != kCMMediaType_Audio) return NULL;
    const AudioStreamBasicDescription *format = CMAudioFormatDescriptionGetStreamBasicDescription(desc);
    CMItemCount count = CMSampleBufferGetNumSamples(sample);
    size_t bytes = CMSampleBufferGetTotalSampleSize(sample);
    if (!SLPCM(format) || format->mFramesPerPacket != 1 || count <= 0 || !format->mBytesPerFrame)
        return NULL;
    if ((format->mFormatFlags & kAudioFormatFlagIsNonInterleaved) ||
        !bytes || bytes > 1024 * 1024 ||
        bytes % format->mBytesPerFrame || bytes / format->mBytesPerFrame != (size_t)count)
        return !cut && IsPreset(p.mode) ? (CMSampleBufferRef)CFRetain(sample) : NULL;
    if (!cut && !IsPreset(p.mode)) return (CMSampleBufferRef)CFRetain(sample);
    Layout layout = Describe(format);
    if (!cut && !layout.encoding) return (CMSampleBufferRef)CFRetain(sample);
    CMBlockBufferRef data = NULL;
    CMSampleBufferRef result = NULL;
    if (CMBlockBufferCreateWithMemoryBlock(NULL, NULL, bytes, NULL, NULL, 0, bytes, 0, &data))
        return NULL;
    BOOL ready = NO;
    if (cut) {
        ready = !CMBlockBufferFillDataBytes(0, data, 0, bytes);
    } else {
        CMBlockBufferRef source = CMSampleBufferGetDataBuffer(sample);
        char *target = NULL;
        size_t length = 0;
        if (source && !CMBlockBufferAssureBlockMemory(data) &&
            !CMBlockBufferGetDataPointer(data, 0, &length, NULL, &target) && length == bytes &&
            !CMBlockBufferCopyDataBytes(source, 0, bytes, target) &&
            Begin(h, layout, p, now, (UInt32)count, generation, atomic_load(&h->restart))) {
            ApplyPreset((uint8_t *)target, (UInt32)count, layout.channels, layout, p, h, 0);
            Finish(h, (UInt32)count);
            ready = YES;
        }
    }
    if (ready &&
        !CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, data, desc, count,
            CMSampleBufferGetPresentationTimeStamp(sample), NULL, &result)) {
        CMPropagateAttachments(sample, result);
    }
    CFRelease(data);
    return result;
}

@implementation SLAudioStream {
    History _history;
    __weak id _source;
    double _expectedPTS;
    CMTimeEpoch _epoch;
}

- (CMSampleBufferRef)copyForDelivery:(CMSampleBufferRef)sample source:(id)source {
    uint64_t now = NowNS();
    if (sample) {
        atomic_store(&lastAudioStreamNS, now);
        SLNotifyCaptureEdge();
    }
    unsigned generation = atomic_load(&change);
    MicPattern p = atomic_load(&pattern);
    BOOL muted = SLSilenceRequested();
    if (!muted && p.mode == SLMicClean)
        return sample ? (CMSampleBufferRef)CFRetain(sample) : NULL;
    // AVCapture delivers on the serial delegate queue. Arrival time alone
    // cannot distinguish a new port or a discontinuity in a queued stream.
    if (sample && !muted && IsPreset(p.mode)) {
        CMTime pts = CMSampleBufferGetPresentationTimeStamp(sample);
        double seconds = CMTimeGetSeconds(pts);
        if (!source || source != _source || pts.epoch != _epoch ||
            !isfinite(seconds) || !isfinite(_expectedPTS) || fabs(seconds - _expectedPTS) > .001)
            atomic_fetch_add(&_history.restart, 1);
        _source = source;
        _epoch = pts.epoch;
        _expectedPTS = seconds + CMTimeGetSeconds(CMSampleBufferGetDuration(sample));
    }
    CMSampleBufferRef result = CopyPCMForEffect(sample, muted || InGap(p, now), p, now, &_history, generation);
    if (!muted && SLSilenceRequested()) {
        if (result) CFRelease(result);
        muted = YES;
        result = CopyPCMForEffect(sample, YES, p, now, &_history, generation);
    }
    if (!result || result == sample) atomic_fetch_add(&_history.restart, 1);
    BOOL applied = result && (muted || !IsPreset(p.mode) || result != sample);
    atomic_store(&unavailable, applied ? 0 : now);
    atomic_store(muted ? &lastWrite : &lastPatternInput, applied ? now : 0);
    return result;
}
@end
