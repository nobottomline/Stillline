#import "Config.h"
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreMedia/CoreMedia.h>
#include <stdatomic.h>

typedef NS_ENUM(NSInteger, SLMode) {
    SLLive = -1, SLFreeze = 0, SLDelay1, SLDelay2, SLDelay3, SLRandomFreeze, SLSmooth, SLLowFPS, SLCustom
};

typedef NS_ENUM(uint8_t, SLInputState) {
    SLInputInactive, SLInputUnknown, SLInputConfirmed
};

void SLShowControls(void);
void SLShowControlsWithVisibility(SLBarVisibility visibility);
#ifdef SL_TEST_AUDIO_CLOCK
void SLTrackUnit(AudioUnit unit, const AudioStreamBasicDescription *input);
#endif
BOOL SLIsInput(AudioUnit unit);
typedef OSStatus (*SLUnitOperation)(AudioUnit);
OSStatus SLStartInput(AudioUnit unit, const AudioStreamBasicDescription *input, SLInputState state, SLUnitOperation start);
OSStatus SLEndInput(AudioUnit unit, SLUnitOperation end);
BOOL SLAudioUnavailable(void);
typedef NS_ENUM(uint8_t, SLMicMode) {
    SLMicClean, SLMicLight, SLMicChoppy, SLMicExtreme, SLMicCustom
};
// A separate manual mute always overrides the selected mic effect.
// Custom durations are counted in tenths of a second, clamped to 1...30.
void SLSetMicMode(SLMicMode mode, NSInteger speech, NSInteger gap);
SLMicMode SLGetMicMode(void);
void SLSetSilence(BOOL enabled);
BOOL SLSilenceRequested(void);
BOOL SLAudioRecent(void);
BOOL SLAudioCaptureActive(uint64_t graceNS);
BOOL SLHasActiveAudioUnits(void);
BOOL SLCaptureActive(uint64_t graceNS);
void SLProcessAudio(AudioUnit unit, OSStatus result, UInt32 bus, UInt32 frames,
                    AudioBufferList *data, AudioUnitRenderActionFlags *flags);

@interface SLVideo : NSObject
@property (nonatomic) SLMode mode;
@property (nonatomic, readonly) double delay;
@property (nonatomic, readonly) NSInteger fps;
@property (nonatomic, readonly) BOOL holdingRandomFrame;
@property (nonatomic, readonly) BOOL needsRefreeze;
@property (nonatomic, readonly) BOOL unavailable;
- (void)applyMode:(SLMode)mode delay:(double)seconds fps:(NSInteger)fps;
@property (nonatomic, readonly) BOOL recent;
@property (nonatomic, readonly) size_t bufferedBytes;
- (void)flush;
- (void)flushDelayOnly;
- (BOOL)captureActiveWithin:(uint64_t)graceNS;
- (void)flushIfUsing:(NSArray *)inputs outputs:(NSArray *)outputs;
- (void)releaseIdleFrames;
// Retained original in Live, retained replacement on success, NULL to drop.
- (CMSampleBufferRef)copyFrame:(CMSampleBufferRef)sample source:(id)source output:(id)output CF_RETURNS_RETAINED;
- (CMSampleBufferRef)copyFrame:(CMSampleBufferRef)sample source:(id)source output:(id)output
                      detached:(const atomic_bool *)detached CF_RETURNS_RETAINED;
@end
SLVideo *SLCamera(void);
BOOL SLPCM(const AudioStreamBasicDescription *format);
@interface SLAudioStream : NSObject
- (CMSampleBufferRef)copyForDelivery:(CMSampleBufferRef)sample source:(id)source CF_RETURNS_RETAINED;
@end
