#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import "Media.h"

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

@interface ControlTests : XCTestCase
@end

@implementation ControlTests {
    CGRect _initialBounds;
}

- (void)setUp {
    [super setUp];
    UIWindow *host = self.host;
    if (host) _initialBounds = host.bounds;
    SLSetSilence(NO);
    SLSetMicMode(SLMicClean, 0, 0);
    [SLCamera() applyMode:SLLive delay:0 fps:0];
}

- (void)tearDown {
    UIWindow *host = self.host;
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
    [super tearDown];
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
@end
