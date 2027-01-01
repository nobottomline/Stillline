#import "Media.h"
#import <Accelerate/Accelerate.h>
#import <time.h>

#ifdef SL_TEST_AUDIO_CLOCK
extern uint64_t SLTestAudioClock(void);
#define VideoNow SLTestAudioClock
#else
static inline uint64_t VideoNow(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
#endif

enum { MaxShots = 3 * 30 + 2, MaxBytes = 40 * 1024 * 1024 };

typedef struct {
    CVPixelBufferRef image;
    double pts;
} Shot;

static vImage_Buffer Plane(CVPixelBufferRef buffer, size_t index) {
    if (!CVPixelBufferIsPlanar(buffer))
        return (vImage_Buffer){CVPixelBufferGetBaseAddress(buffer), CVPixelBufferGetHeight(buffer),
            CVPixelBufferGetWidth(buffer), CVPixelBufferGetBytesPerRow(buffer)};
    return (vImage_Buffer){CVPixelBufferGetBaseAddressOfPlane(buffer, index),
        CVPixelBufferGetHeightOfPlane(buffer, index), CVPixelBufferGetWidthOfPlane(buffer, index),
        CVPixelBufferGetBytesPerRowOfPlane(buffer, index)};
}

static BOOL CanCopy(OSType type) {
    return type == kCVPixelFormatType_32BGRA ||
        type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
        type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
}

// Copy into independent storage. Scale NV12 chroma as pairs so U and V
// never mix. Keep a single vImage workspace across both scale directions.
typedef struct { void *data; size_t size; } Workspace;
static CVPixelBufferRef CopyPixels(CVPixelBufferRef src, size_t width, size_t height,
                                  Workspace *work) CF_RETURNS_RETAINED {
    OSType type = CVPixelBufferGetPixelFormatType(src);
    BOOL bgra = type == kCVPixelFormatType_32BGRA;
    if (!CanCopy(type)) return NULL;
    CVPixelBufferRef dst = NULL;
    NSDictionary *attrs = @{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}};
    if (CVPixelBufferCreate(NULL, width, height, type, (__bridge CFDictionaryRef)attrs, &dst))
        return NULL;
    BOOL read = CVPixelBufferLockBaseAddress(src, kCVPixelBufferLock_ReadOnly) == 0;
    BOOL write = read && CVPixelBufferLockBaseAddress(dst, 0) == 0;
    BOOL ok = write;
    for (size_t plane = 0; ok && plane < (bgra ? 1 : 2); ++plane) {
        vImage_Buffer from = Plane(src, plane), to = Plane(dst, plane);
        size_t channels = bgra ? 4 : plane ? 2 : 1;
        if (!from.data || !to.data || from.width * channels > from.rowBytes ||
            to.width * channels > to.rowBytes) { ok = NO; break; }
        if (from.width == to.width && from.height == to.height) {
            for (size_t y = 0; y < from.height; ++y)
                memcpy((uint8_t *)to.data + y * to.rowBytes, (uint8_t *)from.data + y * from.rowBytes,
                       from.width * channels);
        } else {
            __typeof__(&vImageScale_Planar8) scale = bgra ? vImageScale_ARGB8888 :
                plane ? vImageScale_CbCr8 : vImageScale_Planar8;
            vImage_Error needed = scale(&from, &to, NULL, kvImageGetTempBufferSize);
            if (needed < 0) { ok = NO; break; }
            if ((size_t)needed > work->size) {
                void *data = realloc(work->data, needed);
                if (!data) { ok = NO; break; }
                *work = (Workspace){data, (size_t)needed};
            }
            ok = scale(&from, &to, work->data, kvImageNoFlags) == kvImageNoError;
        }
    }
    if (write) CVPixelBufferUnlockBaseAddress(dst, 0);
    if (read) CVPixelBufferUnlockBaseAddress(src, kCVPixelBufferLock_ReadOnly);
    if (!ok) { CVPixelBufferRelease(dst); return NULL; }
    CVBufferPropagateAttachments(src, dst);
    return dst;
}

@implementation SLVideo {
    SLMode _mode;
    BOOL _needsRefreeze;
    __weak id _source, _output;
    CMVideoFormatDescriptionRef _inputFormat, _outputFormat;
    CMTimeEpoch _epoch;
    uint64_t _failure;
    Shot _shots[MaxShots];
    size_t _count, _bytes, _width, _height;
    CVPixelBufferRef _expanded;
    Workspace _work;
    NSInteger _fps;
    double _delay, _lastPTS, _interval, _next;
    uint64_t _lastWrite;
}

- (instancetype)init {
    if ((self = [super init])) _mode = SLLive;
    return self;
}

- (void)discardFirst {
    if (_expanded) {
        _bytes -= CVPixelBufferGetDataSize(_expanded);
        CVPixelBufferRelease(_expanded);
        _expanded = NULL;
    }
    _bytes -= CVPixelBufferGetDataSize(_shots[0].image);
    CVPixelBufferRelease(_shots[0].image);
    memmove(_shots, _shots + 1, (--_count) * sizeof(Shot));
}

- (void)clear {
    // Never silently pick a new image after a frozen frame was lost.
    if (_count && _mode == SLFreeze) _needsRefreeze = YES;
    while (_count) [self discardFirst];
    if (_inputFormat) { CFRelease(_inputFormat); _inputFormat = NULL; }
    if (_outputFormat) { CFRelease(_outputFormat); _outputFormat = NULL; }
    free(_work.data);
    _work = (Workspace){0};
    _lastWrite = 0;
    _next = 0;
    _source = nil;
    _output = nil;
    _failure = 0;
}

- (void)dealloc { [self clear]; }
- (void)flush { @synchronized(self) { [self clear]; } }
- (void)flushIfUsing:(NSArray *)inputs outputs:(NSArray *)outputs {
    @synchronized(self) {
        id source = _source, output = _output;
        if (!source || !output || [inputs indexOfObjectIdenticalTo:source] != NSNotFound ||
            [outputs indexOfObjectIdenticalTo:output] != NSNotFound) [self clear];
    }
}

// A session may already have detached both endpoints when it posts Stop.
// Expire only on inactivity, never because another session stopped.
- (void)releaseIdleFrames {
    @synchronized(self) {
        if (_count && VideoNow() - _lastWrite > 1500000000) [self clear];
    }
}
- (BOOL)needsRefreeze { @synchronized(self) { return _needsRefreeze; } }
- (BOOL)unavailable {
    @synchronized(self) { return _failure && VideoNow() - _failure < 1000000000; }
}
- (size_t)bufferedBytes { @synchronized(self) { return _bytes; } }
- (SLMode)mode { @synchronized(self) { return _mode; } }
- (double)delay { @synchronized(self) { return _delay; } }
- (NSInteger)fps { @synchronized(self) { return _fps; } }
- (BOOL)holdingRandomFrame { @synchronized(self) { return _mode == SLRandomFreeze && _count; } }
- (void)setMode:(SLMode)mode { [self applyMode:mode delay:1 fps:5]; }

- (void)applyMode:(SLMode)mode delay:(double)seconds fps:(NSInteger)fps {
    if (!isfinite(seconds) || mode < SLLive || mode > SLCustom) return;
    if (mode >= SLDelay1 && mode <= SLDelay3) {
        seconds = (double)mode;
        fps = 4;
    } else if (mode == SLSmooth) {
        seconds = MAX(1, MIN(3, seconds));
        fps = 30;
    } else if (mode == SLLowFPS || mode == SLCustom) {
        seconds = mode == SLLowFPS ? 0 : MAX(0, MIN(3, seconds));
        fps = MAX(1, MIN(30, fps));
    } else {
        fps = 0;
        seconds = 0;
    }
    @synchronized(self) {
        if (mode != _mode || _needsRefreeze || seconds != _delay || fps != _fps) {
            [self clear];
            _needsRefreeze = NO;
            _mode = mode;
            _delay = seconds;
            _fps = fps;
        }
    }
}

- (BOOL)recent {
    @synchronized(self) {
        return _lastWrite && VideoNow() - _lastWrite < 1000000000;
    }
}

// Alternate live spans and short holds on the camera clock. A hold owns
// exactly one copy. On release go directly to the current live frame.
- (BOOL)randomLiveAt:(double)now {
    if (!_next) _next = now + 3 + arc4random_uniform(4001) / 1000.0;
    if (now + 0.000001 >= _next) {
        if (_count) {
            [self discardFirst];
            _next = now + 8 + arc4random_uniform(14001) / 1000.0;
        } else {
            BOOL longer = arc4random_uniform(5) == 0;
            _next = now + (longer ? 1.5 + arc4random_uniform(2501) / 1000.0
                                 : 0.5 + arc4random_uniform(1001) / 1000.0);
            return NO;
        }
    }
    return !_count;
}

// Start with a conservative thumbnail size when the requested cadence
// cannot fit at full resolution. Account for the actual IOSurface stride.
- (BOOL)append:(CVPixelBufferRef)src at:(double)now {
    size_t inputBytes = CVPixelBufferGetDataSize(src);
    if (inputBytes > MaxBytes) return NO;
    if (!_count) {
        _width = CVPixelBufferGetWidth(src);
        _height = CVPixelBufferGetHeight(src);
        _interval = _fps ? 1.0 / _fps : 0;
        // Classic normally retains full-size frames. If even two cannot
        // fit, keep its cadence and use the same bounded scaler as Smooth.
        if (_delay && (_mode == SLSmooth || _mode == SLCustom || inputBytes > MaxBytes / 2)) {
            size_t slots = (size_t)ceil(_delay * _fps) + 2;
            double budget = (MaxBytes - inputBytes) / slots;
            if (budget < inputBytes) {
                double ratio = sqrt(0.85 * budget / inputBytes);
                _width = MAX(2, (size_t)(_width * ratio) & ~(size_t)1);
                _height = MAX(2, (size_t)(_height * ratio) & ~(size_t)1);
            }
        }
    }
    BOOL scaled = _width != CVPixelBufferGetWidth(src) || _height != CVPixelBufferGetHeight(src);
    size_t reserve = (scaled && !_expanded) ? inputBytes : 0;
    if (reserve > MaxBytes - _bytes || _count >= MaxShots) return NO;
    CVPixelBufferRef image = CopyPixels(src, _width, _height, &_work);
    size_t size = image ? CVPixelBufferGetDataSize(image) : 0;
    if (!size || size > MaxBytes - _bytes - reserve) {
        if (image) CVPixelBufferRelease(image);
        return NO;
    }
    if (!_count && _delay) {
        size_t slots = MIN(MaxShots, (MaxBytes - (scaled ? inputBytes : 0)) / size);
        if (slots < 2) { CVPixelBufferRelease(image); return NO; }
        _interval = MAX(_interval, _delay / (slots - 1));
    }
    _shots[_count++] = (Shot){image, now};
    _bytes += size;
    return YES;
}

- (CMSampleBufferRef)copyFrame:(CMSampleBufferRef)sample source:(id)source output:(id)endpoint {
    return [self copyFrame:sample source:source output:endpoint detached:NULL];
}

- (CMSampleBufferRef)copyFrame:(CMSampleBufferRef)sample source:(id)source output:(id)endpoint
                      detached:(const atomic_bool *)detached {
    @synchronized(self) {
        if (detached && atomic_load(detached)) return NULL;
        if (!sample) return NULL;
        if (_mode == SLLive) return (CMSampleBufferRef)CFRetain(sample);
        if (_needsRefreeze || !source || !endpoint) return NULL;
        CMSampleTimingInfo timing;
        CVPixelBufferRef src = CMSampleBufferGetImageBuffer(sample);
        CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sample);
        if (!src || !format || CMSampleBufferGetSampleTimingInfo(sample, 0, &timing) ||
            !CMTIME_IS_NUMERIC(timing.presentationTimeStamp)) {
            [self clear];
            _failure = VideoNow();
            return NULL;
        }

        size_t inputBytes = CVPixelBufferGetDataSize(src);
        if (!CanCopy(CVPixelBufferGetPixelFormatType(src)) || inputBytes > MaxBytes) {
            [self clear];
            _failure = VideoNow();
            return _mode == SLRandomFreeze ? (CMSampleBufferRef)CFRetain(sample) : NULL;
        }
        double now = CMTimeGetSeconds(timing.presentationTimeStamp);
        if ((_lastWrite && (_source != source || _output != endpoint ||
                            _epoch != timing.presentationTimeStamp.epoch ||
                            now < _lastPTS || now - _lastPTS > 1.5)) ||
            (_count && (!_inputFormat || !CMFormatDescriptionEqual(format, _inputFormat))))
            [self clear];
        if (_needsRefreeze) return NULL;
        _failure = 0;
        _source = source;
        _output = endpoint;
        if (_inputFormat != format) {
            if (_inputFormat) CFRelease(_inputFormat);
            _inputFormat = (CMVideoFormatDescriptionRef)CFRetain(format);
        }
        _epoch = timing.presentationTimeStamp.epoch;
        _lastPTS = now;
        if (_mode == SLRandomFreeze && [self randomLiveAt:now]) {
            _lastWrite = VideoNow();
            return (CMSampleBufferRef)CFRetain(sample);
        }

        // Use a rolling deadline rather than rounding every interval up
        // to the next camera tick. Never queue missed frames after a stall.
        while (_count > 1 && _shots[1].pts <= now - _delay + 0.000001)
            [self discardFirst];
        // With jitter, the next deadline can arrive just before the oldest
        // shot can be retired. Skip that capture instead of restarting delay.
        BOOL scaled = _count && (_width != CVPixelBufferGetWidth(src) || _height != CVPixelBufferGetHeight(src));
        size_t reserve = (scaled && !_expanded) ? inputBytes : 0;
        BOOL full = _delay && _count && (_count >= MaxShots || reserve > MaxBytes - _bytes ||
            CVPixelBufferGetDataSize(_shots[0].image) > MaxBytes - _bytes - reserve);
        if (!_count || (!full && _fps && now >= _next - 0.000001)) {
            if (_fps && !_delay && _count) [self discardFirst];
            BOOL first = !_count && !_next;
            if (![self append:src at:now]) { [self clear]; _failure = VideoNow(); return NULL; }
            if (_fps)
                _next = (first || now - _next >= _interval ? now : _next) + _interval;
        }

        CVPixelBufferRef output = _shots[0].image;
        if (_width != CVPixelBufferGetWidth(src) || _height != CVPixelBufferGetHeight(src)) {
            if (!_expanded) {
                if (inputBytes > MaxBytes - _bytes) { [self clear]; _failure = VideoNow(); return NULL; }
                _expanded = CopyPixels(output, CVPixelBufferGetWidth(src), CVPixelBufferGetHeight(src), &_work);
                if (!_expanded) { [self clear]; _failure = VideoNow(); return NULL; }
                size_t expandedBytes = CVPixelBufferGetDataSize(_expanded);
                if (expandedBytes > MaxBytes - _bytes) {
                    CVPixelBufferRelease(_expanded);
                    _expanded = NULL;
                    [self clear];
                    _failure = VideoNow();
                    return NULL;
                }
                _bytes += expandedBytes;
            }
            output = _expanded;
        }
        CMVideoFormatDescriptionRef outputFormat = format;
        if (!CMVideoFormatDescriptionMatchesImageBuffer(outputFormat, output)) {
            if (!_outputFormat || !CMVideoFormatDescriptionMatchesImageBuffer(_outputFormat, output)) {
                if (_outputFormat) { CFRelease(_outputFormat); _outputFormat = NULL; }
                if (CMVideoFormatDescriptionCreateForImageBuffer(NULL, output, &_outputFormat)) {
                    [self clear];
                    _failure = VideoNow();
                    return NULL;
                }
            }
            outputFormat = _outputFormat;
        }
        CMSampleBufferRef result = NULL;
        if (CMSampleBufferCreateReadyWithImageBuffer(NULL, output, outputFormat, &timing, &result)) {
            [self clear];
            _failure = VideoNow();
            return NULL;
        }
        CMPropagateAttachments(sample, result);
        _lastWrite = VideoNow();
        return result;
    }
}
@end

SLVideo *SLCamera(void) {
    static SLVideo *camera;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ camera = [SLVideo new]; });
    return camera;
}
