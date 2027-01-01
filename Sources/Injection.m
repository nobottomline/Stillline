#import "Media.h"
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <substrate.h>
#include <dlfcn.h>

static OSStatus (*startUnit)(AudioUnit);
static OSStatus (*stopUnit)(AudioUnit);
static OSStatus (*disposeUnit)(AudioUnit);
static OSStatus (*render)(AudioUnit, AudioUnitRenderActionFlags *, const AudioTimeStamp *,
                          UInt32, UInt32, AudioBufferList *);

// Distinguish confirmed non-mic/non-PCM units from failed property queries
// and confirmed microphones whose stream format could not yet be read.
static const AudioStreamBasicDescription *InputFormat(AudioUnit unit, AudioStreamBasicDescription *format,
                                                      SLInputState *state) {
    AudioComponentDescription desc = {0};
    AudioComponent component = AudioComponentInstanceGetComponent(unit);
    if (!component || AudioComponentGetDescription(component, &desc)) {
        *state = SLInputUnknown;
        return NULL;
    }
    if (desc.componentType != kAudioUnitType_Output ||
        (desc.componentSubType != kAudioUnitSubType_RemoteIO &&
         desc.componentSubType != kAudioUnitSubType_VoiceProcessingIO)) {
        *state = SLInputInactive;
        return NULL;
    }
    UInt32 enabled = 0, size = sizeof(enabled);
    if (AudioUnitGetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input,
                             1, &enabled, &size) || size != sizeof(enabled)) {
        *state = SLInputUnknown;
        return NULL;
    }
    if (!enabled) {
        *state = SLInputInactive;
        return NULL;
    }
    size = sizeof(*format);
    if (AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output,
                             1, format, &size) || size != sizeof(*format)) {
        *format = (AudioStreamBasicDescription){0};
        *state = SLInputConfirmed;
        return NULL;
    }
    if (!SLPCM(format)) {
        *state = SLInputInactive;
        return NULL;
    }
    *state = SLInputConfirmed;
    return format;
}

static OSStatus Start(AudioUnit unit) {
    if (!unit) return startUnit(unit);
    AudioStreamBasicDescription format = {0};
    SLInputState state = SLInputInactive;
    const AudioStreamBasicDescription *input = InputFormat(unit, &format, &state);
    return SLStartInput(unit, input, state, startUnit);
}

static OSStatus Stop(AudioUnit unit) { return SLEndInput(unit, stopUnit); }
static OSStatus Dispose(AudioUnit unit) { return SLEndInput(unit, disposeUnit); }

static OSStatus Render(AudioUnit unit, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                       UInt32 bus, UInt32 frames, AudioBufferList *data) {
    OSStatus status = render(unit, flags, time, bus, frames, data);
    SLProcessAudio(unit, status, bus, frames, data, flags);
    return status;
}

@interface SLDelegate : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate,
                                   AVCaptureAudioDataOutputSampleBufferDelegate> {
@public
    atomic_bool detached;
}
@property (nonatomic, weak) id target;
@property (nonatomic) BOOL video;
@property (nonatomic, strong) SLAudioStream *audio;
@end

@implementation SLDelegate
- (void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sample
       fromConnection:(AVCaptureConnection *)connection {
    if (atomic_load(&detached)) return;
    id target = self.target;
    if (!target) return;
    CMSampleBufferRef filtered;
    if (self.video) {
        AVCaptureInput *input = connection.inputPorts.firstObject.input;
        if (input && ![input isKindOfClass:AVCaptureDeviceInput.class]) {
            [target captureOutput:output didOutputSampleBuffer:sample fromConnection:connection];
            return;
        }
        filtered = [SLCamera() copyFrame:sample source:input output:output detached:&detached];
    } else {
        id source = connection.inputPorts.firstObject ?: (id)connection;
        filtered = [self.audio copyForDelivery:sample source:source];
    }
    if (!filtered) return;
    if (!atomic_load(&detached))
        [target captureOutput:output didOutputSampleBuffer:filtered fromConnection:connection];
    CFRelease(filtered);
}

- (void)captureOutput:(AVCaptureOutput *)output didDropSampleBuffer:(CMSampleBufferRef)sample
       fromConnection:(AVCaptureConnection *)connection {
    if (atomic_load(&detached)) return;
    id target = self.target;
    if ([target respondsToSelector:_cmd])
        [target captureOutput:output didDropSampleBuffer:sample fromConnection:connection];
}
@end

typedef void (*SetDelegate)(id, SEL, id, dispatch_queue_t);
static SetDelegate setVideo, setAudio;
typedef id (*GetDelegate)(id, SEL);
static GetDelegate getVideo, getAudio;
static char proxyKey;

static id GetOutput(id output, SEL cmd) {
    GetDelegate original = [output isKindOfClass:AVCaptureVideoDataOutput.class] ? getVideo : getAudio;
    id delegate = original(output, cmd);
    return [delegate isKindOfClass:SLDelegate.class] ? [(SLDelegate *)delegate target] : delegate;
}

static NSRecursiveLock *OutputLock(void) {
    static NSRecursiveLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSRecursiveLock new]; });
    return lock;
}

static void SetOutput(id output, SEL cmd, id target, dispatch_queue_t queue) {
    BOOL video = [output isKindOfClass:AVCaptureVideoDataOutput.class];
    SetDelegate original = video ? setVideo : setAudio;
    NSRecursiveLock *lock = OutputLock();
    [lock lock];
    if ([target isKindOfClass:SLDelegate.class]) target = [(SLDelegate *)target target];
    SLDelegate *existing = objc_getAssociatedObject(output, &proxyKey);
    GetDelegate getter = video ? getVideo : getAudio;
    id currentDelegate = getter(output, @selector(sampleBufferDelegate));
    dispatch_queue_t currentQueue = video ? [(AVCaptureVideoDataOutput *)output sampleBufferCallbackQueue]
                                          : [(AVCaptureAudioDataOutput *)output sampleBufferCallbackQueue];
    if (existing && existing.target == target && currentDelegate == existing && currentQueue == queue) {
        original(output, cmd, existing, queue);
        [lock unlock];
        return;
    }
    SLDelegate *proxy = nil;
    if ([target respondsToSelector:@selector(captureOutput:didOutputSampleBuffer:fromConnection:)]) {
        proxy = [SLDelegate new];
        proxy.target = target;
        proxy.video = video;
        if (!video) proxy.audio = [SLAudioStream new];
    }
    if (existing) atomic_store(&existing->detached, true);
    if (video && (existing || proxy)) [SLCamera() flushIfUsing:@[] outputs:@[output]];
    objc_setAssociatedObject(output, &proxyKey, proxy, OBJC_ASSOCIATION_RETAIN);
    original(output, cmd, proxy ?: target, queue);
    [lock unlock];
}

__attribute__((constructor)) static void Install(void) {
    @autoreleasepool {
        NSBundle *bundle = NSBundle.mainBundle;
        if (!SLShouldInjectProcess(bundle.bundleIdentifier, bundle.bundlePath, bundle.infoDictionary,
                                   NSClassFromString(@"UIApplication") != nil)) return;
        Dl_info info = {0};
        NSString *plistPath = nil;
        if (dladdr((const void *)Install, &info) && info.dli_fname) {
            NSString *path = [NSString stringWithUTF8String:info.dli_fname];
            plistPath = [path.stringByDeletingPathExtension stringByAppendingPathExtension:@"plist"];
        }
        SLBarVisibility vis = SLResolveBarVisibility(bundle.bundleIdentifier, SLLoadBarModeSetting(plistPath));
        MSHookFunction((void *)AudioOutputUnitStart, (void *)Start, (void **)&startUnit);
        MSHookFunction((void *)AudioOutputUnitStop, (void *)Stop, (void **)&stopUnit);
        MSHookFunction((void *)AudioComponentInstanceDispose, (void *)Dispose, (void **)&disposeUnit);
        MSHookFunction((void *)AudioUnitRender, (void *)Render, (void **)&render);
        SEL get = @selector(sampleBufferDelegate);
        MSHookMessageEx(AVCaptureVideoDataOutput.class, get, (IMP)GetOutput, (IMP *)&getVideo);
        MSHookMessageEx(AVCaptureAudioDataOutput.class, get, (IMP)GetOutput, (IMP *)&getAudio);
        SEL set = @selector(setSampleBufferDelegate:queue:);
        MSHookMessageEx(AVCaptureVideoDataOutput.class, set, (IMP)SetOutput, (IMP *)&setVideo);
        MSHookMessageEx(AVCaptureAudioDataOutput.class, set, (IMP)SetOutput, (IMP *)&setAudio);
        dispatch_async(dispatch_get_main_queue(), ^{ SLShowControlsWithVisibility(vis); });
    }
}
