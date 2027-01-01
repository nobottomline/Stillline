#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import "Media.h"

extern void SLControlsConfigureForTesting(SLBarVisibility visibility, uint64_t graceNS);

static UIButton *FindButton(UIView *view, NSString *name) {
    if (view.hidden) return nil;
    if ([view isKindOfClass:UIButton.class] && [view.accessibilityLabel isEqual:name])
        return (UIButton *)view;
    for (UIView *child in view.subviews) {
        UIButton *found = FindButton(child, name);
        if (found) return found;
    }
    return nil;
}

static UIView *FindOverlayHost(UIWindow *window) {
    for (UIView *child in window.subviews) {
        if ([NSStringFromClass(child.class) isEqualToString:@"SLHost"])
            return child;
    }
    return nil;
}

static UIView *FindOverlayBar(UIWindow *window) {
    UIView *overlayHost = FindOverlayHost(window);
    for (UIView *child in overlayHost.subviews) {
        if ([child isKindOfClass:UIVisualEffectView.class] &&
            CGSizeEqualToSize(child.bounds.size, CGSizeMake(122, 50)))
            return child;
    }
    return nil;
}

@interface ControlTests : XCTestCase
@end

@implementation ControlTests {
    CGRect _initialBounds;
    UIWindow *_mainWindow;
    NSMutableArray<UIWindow *> *_extraWindows;
}

- (void)setUp {
    [super setUp];
    _extraWindows = [NSMutableArray new];
    _mainWindow = self.host;
    if (_mainWindow) _initialBounds = _mainWindow.bounds;
    SLSetSilence(NO);
    SLSetMicMode(SLMicClean, 0, 0);
    [SLCamera() applyMode:SLLive delay:0 fps:0];
    SLControlsConfigureForTesting(SLBarVisibilityAlways, 3000000000ull);
}

- (void)tearDown {
    for (UIWindow *window in _extraWindows) {
        window.hidden = YES;
        window.rootViewController = nil;
    }
    [_extraWindows removeAllObjects];
    if (_mainWindow && !_mainWindow.isKeyWindow) {
        [_mainWindow makeKeyAndVisible];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardWillHideNotification
                                                      object:nil
                                                    userInfo:@{UIKeyboardAnimationDurationUserInfoKey: @0}];
    UIWindow *host = _mainWindow ?: self.host;
    if (host) {
        if (!CGRectIsEmpty(_initialBounds)) {
            host.bounds = _initialBounds;
            [host layoutIfNeeded];
        }
        if (host.rootViewController.presentedViewController) {
            XCTestExpectation *dismissed = [self expectationWithDescription:@"dismiss modal"];
            [host.rootViewController dismissViewControllerAnimated:NO completion:^{ [dismissed fulfill]; }];
            [self waitForExpectations:@[dismissed] timeout:2];
        }
        for (UIView *v in host.subviews)
            if ([v accessibilityPerformEscape]) break;
    }
    SLSetSilence(NO);
    SLSetMicMode(SLMicClean, 0, 0);
    [SLCamera() applyMode:SLLive delay:0 fps:0];
    SLControlsConfigureForTesting(SLBarVisibilityAlways, 3000000000ull);
    [super tearDown];
}

- (BOOL)waitUntil:(NSTimeInterval)timeout condition:(BOOL (^)(void))condition {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!condition()) {
        if ([deadline timeIntervalSinceNow] <= 0) return NO;
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.015]];
    }
    return YES;
}

- (void)feedVideoFrame {
    NSObject *source = [NSObject new];
    CVPixelBufferRef pixels = NULL;
    XCTAssertEqual(CVPixelBufferCreate(NULL, 64, 32, kCVPixelFormatType_32BGRA, NULL, &pixels), 0);
    CMVideoFormatDescriptionRef desc = NULL;
    XCTAssertEqual(CMVideoFormatDescriptionCreateForImageBuffer(NULL, pixels, &desc), 0);
    CMSampleTimingInfo times = {CMTimeMake(1, 30), kCMTimeZero, kCMTimeInvalid};
    CMSampleBufferRef sample = NULL;
    XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(NULL, pixels, desc, &times, &sample), 0);
    CMSampleBufferRef filtered = [SLCamera() copyFrame:sample source:source output:source];
    if (filtered) CFRelease(filtered);
    CFRelease(sample);
    CFRelease(desc);
    CVPixelBufferRelease(pixels);
}

- (void)configureAutoIdleWithGraceNS:(uint64_t)graceNS {
    BOOL idle = [self waitUntil:1.5 condition:^BOOL { return !SLCaptureActive(graceNS); }];
    XCTAssertTrue(idle, @"Capture did not become idle before auto-show test");
    SLControlsConfigureForTesting(SLBarVisibilityAuto, graceNS);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
}
- (UIWindow *)host {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class])
            for (UIWindow *window in ((UIWindowScene *)scene).windows)
                if (window.isKeyWindow) return window;
    return nil;
}

- (void)press:(NSString *)name {
    UIWindow *host = self.host;
    [host layoutIfNeeded];
    UIButton *button = FindButton(host, name);
    XCTAssertNotNil(button, @"Missing %@", name);
    if (!button) return;
    CGPoint center = [button.superview convertPoint:button.center toView:host];
    XCTAssertEqual([host hitTest:center withEvent:nil], button, @"Obstructed %@", name);
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
}

- (void)testFreezeAgainAfterDiscard {
    NSObject *source = [NSObject new];
    [self press:@"Stillline camera"];
    [self press:@"Freeze"];
    CVPixelBufferRef pixels = NULL;
    XCTAssertEqual(CVPixelBufferCreate(NULL, 64, 32, kCVPixelFormatType_32BGRA, NULL, &pixels), 0);
    CMVideoFormatDescriptionRef desc = NULL;
    XCTAssertEqual(CMVideoFormatDescriptionCreateForImageBuffer(NULL, pixels, &desc), 0);
    CMSampleTimingInfo times = {CMTimeMake(1,30), kCMTimeZero, kCMTimeInvalid};
    CMSampleBufferRef sample = NULL;
    XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(NULL, pixels, desc, &times, &sample), 0);
    CMSampleBufferRef filtered = [SLCamera() copyFrame:sample source:source output:source];
    XCTAssertTrue(filtered != NULL);
    if (filtered) CFRelease(filtered);
    CFRelease(sample); CFRelease(desc); CVPixelBufferRelease(pixels);
    [SLCamera() flush];
    [self press:@"Stillline camera"];
    [self press:@"Freeze again"];
    XCTAssertFalse(SLCamera().needsRefreeze);
    [self press:@"Stillline camera"];
    [self press:@"Live"];
}

- (void)testOpenWithoutCall {
    [self press:@"Stillline camera"];
    XCTAssertNotNil(FindButton(self.host, @"Freeze"));
    [self press:@"Stillline camera"];
    XCTAssertNil(FindButton(self.host, @"Freeze"));
}

- (void)testModesWithoutCapture {
    [self press:@"Stillline microphone"];
    XCTAssertTrue(SLSilenceRequested());
    NSArray *titles = @[@"Live", @"Freeze", @"Delay 1 s", @"Delay 2 s", @"Delay 3 s"];
    for (NSInteger i = 0; i < (NSInteger)titles.count; ++i) {
        [self press:@"Stillline camera"];
        if (i >= 2) [self press:@"Delay"];
        [self press:titles[i]];
        XCTAssertEqual(SLCamera().mode, i - 1);
        XCTAssertNil(FindButton(self.host, @"Freeze"));
        XCTAssertTrue(SLSilenceRequested());
        UIButton *camera = FindButton(self.host, @"Stillline camera");
        XCTAssertEqualObjects(camera.accessibilityValue, i ? @"Waiting for video" : @"Unchanged");
        if (i >= 2) XCTAssertEqualObjects(camera.currentTitle, ([NSString stringWithFormat:@"%lds", (long)i - 1]));
    }
    [self press:@"Stillline camera"];
    [self press:@"Reset both"];
    XCTAssertTrue(SLSilenceRequested());
    XCTAssertEqual(SLCamera().mode, SLDelay3);
    [self press:@"Restore both"];
    XCTAssertEqual(SLCamera().mode, SLLive);
    XCTAssertFalse(SLSilenceRequested());
}

- (void)testPresetsAndCustom {
    [self press:@"Stillline microphone"];
    [self press:@"Stillline camera"];
    [self press:@"Random Freeze"];
    XCTAssertEqual(SLCamera().mode, SLRandomFreeze);
    for (NSInteger i = 1; i <= 3; ++i) {
        [self press:@"Stillline camera"];
        [self press:@"Delay"];
        [self press:[NSString stringWithFormat:@"Smooth Delay %ld s", (long)i]];
        XCTAssertEqual(SLCamera().mode, SLSmooth);
        XCTAssertEqual(SLCamera().delay, i);
        XCTAssertEqual(SLCamera().fps, 30);
    }
    for (NSNumber *rate in @[@1, @3, @5, @10]) {
        [self press:@"Stillline camera"];
        [self press:@"Low FPS"];
        [self press:[NSString stringWithFormat:@"%@ FPS", rate]];
        XCTAssertEqual(SLCamera().mode, SLLowFPS);
        XCTAssertEqual(SLCamera().delay, 0);
        XCTAssertEqual(SLCamera().fps, rate.integerValue);
    }
    [self press:@"Stillline camera"];
    [self press:@"Custom"];
    [self press:@"Increase delay"];
    [self press:@"Decrease FPS"];
    XCTAssertEqual(SLCamera().mode, SLLowFPS);
    [self press:@"Apply"];
    XCTAssertEqual(SLCamera().mode, SLCustom);
    XCTAssertEqual(SLCamera().delay, 1.5);
    XCTAssertEqual(SLCamera().fps, 4);
    [self press:@"Stillline camera"];
    [self press:@"Reset both"];
    [self press:@"‹  Camera"];
    [self press:@"Live"];
    XCTAssertTrue(SLSilenceRequested());
    XCTAssertEqual(SLCamera().mode, SLLive);
    [self press:@"Stillline microphone"];
}

- (void)testUnavailableDelayDoesNotOverlapChevron {
    UIWindow *window = self.host;
    CGRect initial = window.bounds;
    window.bounds = CGRectMake(0, 0, 320, 360);
    [window layoutIfNeeded];
    SLCamera().mode = SLDelay1;
    NSObject *source = [NSObject new];
    CVPixelBufferRef pixels = NULL;
    XCTAssertEqual(CVPixelBufferCreate(NULL, 64, 32, kCVPixelFormatType_OneComponent8, NULL, &pixels), 0);
    CMVideoFormatDescriptionRef desc = NULL;
    XCTAssertEqual(CMVideoFormatDescriptionCreateForImageBuffer(NULL, pixels, &desc), 0);
    CMSampleTimingInfo times = {CMTimeMake(1,30), kCMTimeZero, kCMTimeInvalid};
    CMSampleBufferRef sample = NULL;
    XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(NULL, pixels, desc, &times, &sample), 0);
    XCTAssertTrue([SLCamera() copyFrame:sample source:source output:source] == NULL);
    CFRelease(sample); CFRelease(desc); CVPixelBufferRelease(pixels);
    [self press:@"Stillline camera"];
    [window layoutIfNeeded];
    UIButton *row = FindButton(window, @"Delay · N/A");
    XCTAssertNotNil(row);
    XCTAssertLessThanOrEqual(CGRectGetMaxX(row.titleLabel.frame), row.bounds.size.width - 21);
    [self press:@"Delay · N/A"];
    [self press:@"‹  Camera"];
    [self press:@"Live"];
    window.bounds = initial;
    [window layoutIfNeeded];
}

- (void)testTwoButtonBar {
    UIWindow *window = self.host;
    [window layoutIfNeeded];
    UIButton *mic = FindButton(window, @"Stillline microphone");
    UIButton *camera = FindButton(window, @"Stillline camera");
    UIView *bar = mic.superview;
    while (bar && ![bar isKindOfClass:UIVisualEffectView.class]) bar = bar.superview;
    XCTAssertTrue(CGSizeEqualToSize(bar.bounds.size, CGSizeMake(122, 50)));
    XCTAssertEqual(mic.superview, camera.superview);
    XCTAssertTrue(CGRectEqualToRect(mic.frame, CGRectMake(21, 3, 44, 44)));
    XCTAssertTrue(CGRectEqualToRect(camera.frame, CGRectMake(71, 3, 44, 44)));
    XCTAssertNil(FindButton(window, @"Microphone settings"));
}

- (void)testAudioControlsInNarrowWindow {
    UIWindow *window = self.host;
    CGRect initial = window.bounds;
    window.bounds = CGRectMake(0, 0, 320, 360);
    [window layoutIfNeeded];
    [self press:@"Stillline microphone"];
    [self press:@"Stillline camera"];
    [self press:@"Microphone settings"];
    [self press:@"Custom"];
    [self press:@"Increase sound"];
    [self press:@"Decrease silence"];
    [self press:@"Apply"];
    XCTAssertTrue(SLSilenceRequested());
    XCTAssertEqual(SLGetMicMode(), SLMicCustom);
    [self press:@"Stillline camera"];
    [self press:@"Microphone settings"];
    [self press:@"Off"];
    XCTAssertTrue(SLSilenceRequested());
    [self press:@"Stillline microphone"];
    window.bounds = initial;
    [window layoutIfNeeded];
}

- (void)testOutsideDismissalAndResize {
    UIWindow *window = self.host;
    CGRect initial = window.bounds;
    CGPoint outside = CGPointMake(15, 20);
    UIView *underlying = [window hitTest:outside withEvent:nil];
    [self press:@"Stillline camera"];
    for (NSValue *size in @[[NSValue valueWithCGSize:CGSizeMake(320, 360)],
                             [NSValue valueWithCGSize:CGSizeMake(375, 667)],
                             [NSValue valueWithCGSize:CGSizeMake(667, 375)],
                             [NSValue valueWithCGSize:CGSizeMake(1024, 700)]]) {
        window.bounds = (CGRect){CGPointZero, size.CGSizeValue};
        [window layoutIfNeeded];
        for (NSString *name in @[@"Stillline microphone", @"Microphone settings", @"Stillline camera", @"Live", @"Freeze",
                                 @"Random Freeze", @"Delay", @"Low FPS", @"Custom", @"Reset both"]) {
            UIButton *button = FindButton(window, name);
            XCTAssertNotNil(button, @"Missing %@", name);
            if (!button) continue;
            UIView *ancestor = button.superview;
            while (ancestor && ![ancestor isKindOfClass:UIScrollView.class]) ancestor = ancestor.superview;
            if ([ancestor isKindOfClass:UIScrollView.class]) {
                UIScrollView *scroll = (UIScrollView *)ancestor;
                CGRect inScroll = [button convertRect:button.bounds toView:scroll];
                if (CGRectGetMaxY(inScroll) > CGRectGetHeight(scroll.bounds)) {
                    XCTAssertTrue(scroll.scrollEnabled, @"Unscrollable %@", name);
                    scroll.contentOffset = CGPointMake(0, CGRectGetMaxY(inScroll) - CGRectGetHeight(scroll.bounds));
                } else {
                    scroll.contentOffset = CGPointZero;
                }
                [scroll layoutIfNeeded];
            }
            CGRect rect = [button convertRect:button.bounds toView:window];
            XCTAssertTrue(CGRectContainsRect(window.bounds, rect), @"Offscreen %@", name);
            CGPoint center = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
            XCTAssertEqual([window hitTest:center withEvent:nil], button, @"Obstructed %@", name);
        }
    }
    window.bounds = initial;
    [window layoutIfNeeded];
    UIView *backdrop = [window hitTest:outside withEvent:nil];
    XCTAssertTrue([backdrop isKindOfClass:UIControl.class]);
    if ([backdrop isKindOfClass:UIControl.class])
        [(UIControl *)backdrop sendActionsForControlEvents:UIControlEventTouchUpInside];
    XCTAssertNil(FindButton(window, @"Live"));
    XCTAssertEqual([window hitTest:outside withEvent:nil], underlying);
}

- (void)testOverlayStaysAbovePresentedViewController {
    UIWindow *window = self.host;
    UIViewController *modal = [UIViewController new];
    modal.modalPresentationStyle = UIModalPresentationFullScreen;
    modal.view.backgroundColor = UIColor.blackColor;
    XCTestExpectation *presented = [self expectationWithDescription:@"present modal"];
    [window.rootViewController presentViewController:modal animated:NO completion:^{ [presented fulfill]; }];
    [self waitForExpectations:@[presented] timeout:2];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    [self press:@"Stillline microphone"];
    XCTAssertTrue(SLSilenceRequested());
    [self press:@"Stillline camera"];
    XCTAssertNotNil(FindButton(window, @"Freeze"));
    UIButton *camera = FindButton(window, @"Stillline camera");
    XCTAssertFalse(camera.selected);
}

- (void)testCompactPickerScrollsOverButtonsAndSupportsEscape {
    UIWindow *window = self.host;
    window.bounds = CGRectMake(0, 0, 320, 220);
    [window layoutIfNeeded];
    [self press:@"Stillline camera"];
    [window layoutIfNeeded];
    UIButton *live = FindButton(window, @"Live");
    XCTAssertNotNil(live);
    UIView *v = live.superview;
    while (v && ![v isKindOfClass:UIScrollView.class]) v = v.superview;
    UIScrollView *scroll = (UIScrollView *)v;
    XCTAssertNotNil(scroll);
    XCTAssertTrue(scroll.scrollEnabled);
    XCTAssertTrue([scroll touchesShouldCancelInContentView:live]);
    BOOL escaped = NO;
    for (UIView *child in window.subviews) {
        if ([child accessibilityPerformEscape]) { escaped = YES; break; }
    }
    XCTAssertTrue(escaped);
    XCTAssertNil(FindButton(window, @"Live"));
}

- (void)testAutoShowStartsHiddenAndPassesTouchesThrough {
    UIWindow *window = self.host;
    [window layoutIfNeeded];
    UIView *bar = FindOverlayBar(window);
    XCTAssertNotNil(bar);
    CGPoint barCenter = [bar.superview convertPoint:bar.center toView:window];

    [self configureAutoIdleWithGraceNS:150000000ull];

    UIView *overlayHost = FindOverlayHost(window);
    XCTAssertNotNil(overlayHost);
    XCTAssertTrue(overlayHost.hidden);
    XCTAssertNil(FindButton(window, @"Stillline microphone"));
    XCTAssertNil(FindButton(window, @"Stillline camera"));
    XCTAssertEqual([window hitTest:barCenter withEvent:nil], window.rootViewController.view);
}

- (void)testAutoShowRevealsOnCaptureAndHidesAfterGrace {
    UIWindow *window = self.host;
    [self configureAutoIdleWithGraceNS:200000000ull];

    UIView *overlayHost = FindOverlayHost(window);
    XCTAssertNotNil(overlayHost);
    XCTAssertTrue(overlayHost.hidden);

    [self feedVideoFrame];
    XCTAssertTrue([self waitUntil:1.0 condition:^BOOL {
        return !overlayHost.hidden && FindButton(window, @"Stillline microphone") != nil;
    }], @"Auto-show did not reveal on capture activity");
    XCTAssertGreaterThan(overlayHost.alpha, 0.99);

    UIButton *mic = FindButton(window, @"Stillline microphone");
    CGPoint micCenter = [mic.superview convertPoint:mic.center toView:window];
    XCTAssertEqual([window hitTest:micCenter withEvent:nil], mic);

    XCTAssertTrue([self waitUntil:2.0 condition:^BOOL {
        return overlayHost.hidden;
    }], @"Auto-show did not hide after grace expired");
    XCTAssertNil(FindButton(window, @"Stillline microphone"));
    XCTAssertEqual([window hitTest:micCenter withEvent:nil], window.rootViewController.view);
}

- (void)testAutoShowNeverHidesOrUnmutesWhileMuted {
    UIWindow *window = self.host;
    const uint64_t graceNS = 150000000ull;
    [self configureAutoIdleWithGraceNS:graceNS];

    UIView *overlayHost = FindOverlayHost(window);
    XCTAssertTrue(overlayHost.hidden);

    [self feedVideoFrame];
    XCTAssertTrue([self waitUntil:1.0 condition:^BOOL {
        return !overlayHost.hidden && FindButton(window, @"Stillline microphone") != nil;
    }]);

    [self press:@"Stillline microphone"];
    XCTAssertTrue(SLSilenceRequested());

    // Wait well past grace + timer + fade duration.
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.75]];
    XCTAssertFalse(SLCaptureActive(graceNS));
    XCTAssertTrue(SLSilenceRequested(), @"Auto-show must never auto-unmute a manually muted mic");
    XCTAssertFalse(overlayHost.hidden, @"Auto-show must remain visible while manual mute is active");
    XCTAssertNotNil(FindButton(window, @"Stillline microphone"));

    // Unmuting while idle should hide the bar cleanly.
    [self press:@"Stillline microphone"];
    XCTAssertFalse(SLSilenceRequested());
    XCTAssertTrue([self waitUntil:1.5 condition:^BOOL {
        return overlayHost.hidden;
    }], @"Auto-show did not hide after unmuting while idle");
}

- (void)testAutoShowNeverHidesWhileEffectsOrPickerActive {
    UIWindow *window = self.host;
    const uint64_t graceNS = 150000000ull;
    [self configureAutoIdleWithGraceNS:graceNS];
    UIView *overlayHost = FindOverlayHost(window);

    // 1. Freeze active
    [self feedVideoFrame];
    XCTAssertTrue([self waitUntil:1.0 condition:^BOOL { return !overlayHost.hidden; }]);
    [self press:@"Stillline camera"];
    [self press:@"Freeze"];
    XCTAssertEqual(SLCamera().mode, SLFreeze);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.75]];
    XCTAssertFalse(SLCaptureActive(graceNS));
    XCTAssertEqual(SLCamera().mode, SLFreeze);
    XCTAssertFalse(overlayHost.hidden);
    [self press:@"Stillline camera"];
    [self press:@"Live"];
    XCTAssertTrue([self waitUntil:1.5 condition:^BOOL { return overlayHost.hidden; }]);

    // 2. Delay active
    [self feedVideoFrame];
    XCTAssertTrue([self waitUntil:1.0 condition:^BOOL { return !overlayHost.hidden; }]);
    [self press:@"Stillline camera"];
    [self press:@"Delay"];
    [self press:@"Delay 1 s"];
    XCTAssertEqual(SLCamera().mode, SLDelay1);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.75]];
    XCTAssertEqual(SLCamera().mode, SLDelay1);
    XCTAssertFalse(overlayHost.hidden);
    [self press:@"Stillline camera"];
    [self press:@"Live"];
    XCTAssertTrue([self waitUntil:1.5 condition:^BOOL { return overlayHost.hidden; }]);

    // 3. Mic FX active
    [self feedVideoFrame];
    XCTAssertTrue([self waitUntil:1.0 condition:^BOOL { return !overlayHost.hidden; }]);
    [self press:@"Stillline camera"];
    [self press:@"Microphone settings"];
    [self press:@"Choppy"];
    XCTAssertEqual(SLGetMicMode(), SLMicChoppy);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.75]];
    XCTAssertEqual(SLGetMicMode(), SLMicChoppy);
    XCTAssertFalse(overlayHost.hidden);
    [self press:@"Stillline camera"];
    [self press:@"Microphone settings"];
    [self press:@"Off"];
    XCTAssertEqual(SLGetMicMode(), SLMicClean);
    XCTAssertTrue([self waitUntil:1.5 condition:^BOOL { return overlayHost.hidden; }]);

    // 4. Picker menu open
    [self feedVideoFrame];
    XCTAssertTrue([self waitUntil:1.0 condition:^BOOL { return !overlayHost.hidden; }]);
    [self press:@"Stillline camera"];
    XCTAssertNotNil(FindButton(window, @"Freeze"));
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.75]];
    XCTAssertFalse(SLCaptureActive(graceNS));
    XCTAssertFalse(overlayHost.hidden);
    XCTAssertNotNil(FindButton(window, @"Freeze"));
    [self press:@"Stillline camera"];
    XCTAssertNil(FindButton(window, @"Freeze"));
    XCTAssertTrue([self waitUntil:1.5 condition:^BOOL { return overlayHost.hidden; }]);
}

- (void)testElevatedCallWindowAttractsOverlayAndHidingReturnsIt {
    UIWindow *normalWindow = self.host;
    XCTAssertNotNil(FindOverlayHost(normalWindow));

    UIWindow *callWindow = [[UIWindow alloc] initWithWindowScene:normalWindow.windowScene];
    callWindow.frame = normalWindow.bounds;
    callWindow.windowLevel = UIWindowLevelNormal + 5;
    callWindow.rootViewController = [UIViewController new];
    callWindow.rootViewController.view.backgroundColor = UIColor.darkGrayColor;
    [_extraWindows addObject:callWindow];
    callWindow.hidden = NO;

    XCTAssertTrue([self waitUntil:1.0 condition:^BOOL {
        return FindOverlayHost(callWindow) != nil && FindOverlayHost(normalWindow) == nil;
    }], @"Elevated call window did not attract overlay host");

    [callWindow layoutIfNeeded];
    UIButton *mic = FindButton(callWindow, @"Stillline microphone");
    XCTAssertNotNil(mic);
    CGPoint micCenter = [mic.superview convertPoint:mic.center toView:callWindow];
    XCTAssertEqual([callWindow hitTest:micCenter withEvent:nil], mic);

    callWindow.hidden = YES;
    XCTAssertTrue([self waitUntil:1.0 condition:^BOOL {
        return FindOverlayHost(normalWindow) != nil && FindOverlayHost(callWindow) == nil;
    }], @"Hiding elevated call window did not return overlay host to normal window");
}

- (void)testTinyPiPAndAlertWindowsAreIgnored {
    UIWindow *normalWindow = self.host;
    XCTAssertNotNil(FindOverlayHost(normalWindow));

    UIWindow *pipWindow = [[UIWindow alloc] initWithWindowScene:normalWindow.windowScene];
    pipWindow.frame = CGRectMake(20, 40, 120, 180);
    pipWindow.windowLevel = UIWindowLevelNormal + 5;
    pipWindow.rootViewController = [UIViewController new];
    [_extraWindows addObject:pipWindow];
    pipWindow.hidden = NO;
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];

    XCTAssertNotNil(FindOverlayHost(normalWindow), @"Tiny PiP window should not steal overlay host");
    XCTAssertNil(FindOverlayHost(pipWindow));
    pipWindow.hidden = YES;

    UIWindow *alertWindow = [[UIWindow alloc] initWithWindowScene:normalWindow.windowScene];
    alertWindow.frame = normalWindow.bounds;
    alertWindow.windowLevel = UIWindowLevelAlert;
    alertWindow.rootViewController = [UIViewController new];
    [_extraWindows addObject:alertWindow];
    [alertWindow makeKeyAndVisible];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];

    XCTAssertNotNil(FindOverlayHost(normalWindow), @"Alert window should not steal overlay host");
    XCTAssertNil(FindOverlayHost(alertWindow));
    alertWindow.hidden = YES;

    UIWindow *nonInteractiveWindow = [[UIWindow alloc] initWithWindowScene:normalWindow.windowScene];
    nonInteractiveWindow.frame = normalWindow.bounds;
    nonInteractiveWindow.windowLevel = UIWindowLevelNormal + 5;
    nonInteractiveWindow.userInteractionEnabled = NO;
    nonInteractiveWindow.rootViewController = [UIViewController new];
    [_extraWindows addObject:nonInteractiveWindow];
    nonInteractiveWindow.hidden = NO;
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];

    XCTAssertNotNil(FindOverlayHost(normalWindow), @"Non-interactive overlay window should not steal overlay host");
    XCTAssertNil(FindOverlayHost(nonInteractiveWindow));
}

- (void)testFloatingKeyboardDoesNotPushBarUp {
    UIWindow *window = self.host;
    [window layoutIfNeeded];
    UIView *overlayHost = FindOverlayHost(window);
    UIView *bar = FindOverlayBar(window);
    XCTAssertNotNil(overlayHost);
    XCTAssertNotNil(bar);
    CGFloat initialY = bar.center.y;

    // Floating mid-screen keyboard whose bottom edge is well above the bottom of the window.
    CGRect floatingLocal = CGRectMake(20, CGRectGetMidY(overlayHost.bounds) - 110, 260, 200);
    XCTAssertLessThan(CGRectGetMaxY(floatingLocal), CGRectGetMaxY(overlayHost.bounds) - 20);
    CGRect floatingScreen = [overlayHost convertRect:floatingLocal toCoordinateSpace:window.screen.coordinateSpace];
    [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardWillChangeFrameNotification
                                                      object:nil
                                                    userInfo:@{
        UIKeyboardFrameEndUserInfoKey: [NSValue valueWithCGRect:floatingScreen],
        UIKeyboardAnimationDurationUserInfoKey: @0,
    }];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    XCTAssertEqualWithAccuracy(bar.center.y, initialY, 0.5, @"Floating keyboard should not push bar up");

    // Bottom-docked keyboard still pushes the bar above it.
    CGFloat dockedHeight = CGRectGetHeight(overlayHost.bounds) * 0.45;
    CGRect dockedLocal = CGRectMake(0, CGRectGetMaxY(overlayHost.bounds) - dockedHeight,
                                    CGRectGetWidth(overlayHost.bounds), dockedHeight);
    CGRect dockedScreen = [overlayHost convertRect:dockedLocal toCoordinateSpace:window.screen.coordinateSpace];
    [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardWillChangeFrameNotification
                                                      object:nil
                                                    userInfo:@{
        UIKeyboardFrameEndUserInfoKey: [NSValue valueWithCGRect:dockedScreen],
        UIKeyboardAnimationDurationUserInfoKey: @0,
    }];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    XCTAssertLessThan(bar.center.y, initialY - 10, @"Bottom-docked keyboard should move bar up");

    [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardWillHideNotification
                                                      object:nil
                                                    userInfo:@{UIKeyboardAnimationDurationUserInfoKey: @0}];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    XCTAssertEqualWithAccuracy(bar.center.y, initialY, 0.5);
}

- (void)testBackgroundPreservesFreezeButFlushesDelay {
    UIWindow *window = self.host;
    UIView *overlayHost = FindOverlayHost(window);

    [self press:@"Stillline camera"];
    [self press:@"Freeze"];
    [self feedVideoFrame];
    XCTAssertGreaterThan(SLCamera().bufferedBytes, (size_t)0);
    XCTAssertFalse(SLCamera().needsRefreeze);

    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    XCTAssertTrue(overlayHost.hidden);
    XCTAssertFalse(SLCamera().needsRefreeze, @"Background PiP must preserve Freeze frame");
    XCTAssertGreaterThan(SLCamera().bufferedBytes, (size_t)0);

    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    XCTAssertFalse(overlayHost.hidden);
    XCTAssertEqual(SLCamera().mode, SLFreeze);
    XCTAssertFalse(SLCamera().needsRefreeze);

    [self press:@"Stillline camera"];
    [self press:@"Delay"];
    [self press:@"Delay 1 s"];
    [self feedVideoFrame];
    XCTAssertGreaterThan(SLCamera().bufferedBytes, (size_t)0);

    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    XCTAssertEqual(SLCamera().bufferedBytes, (size_t)0, @"Background must still flush heavy Delay buffers");

    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    XCTAssertFalse(overlayHost.hidden);
}
@end
