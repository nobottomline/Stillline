#import <XCTest/XCTest.h>

// Real touch gestures in the disposable UIKit host. A long press must
// cancel the button's short-press action, particularly while muted.
@interface MicGestureTests : XCTestCase
@end

@implementation MicGestureTests
- (void)testCameraMenuIsIndependentOfMute {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [XCUIApplication new];
    [app launch];
    XCUIElement *mic = app.buttons[@"Stillline microphone"];
    XCUIElement *settings = app.buttons[@"Microphone settings"];
    XCUIElement *camera = app.buttons[@"Stillline camera"];
    XCTAssertTrue([mic waitForExistenceWithTimeout:10]);
    XCTAssertFalse(settings.exists);
    [mic tap];
    NSString *muted = @"Silence requested. Waiting for audio.";
    XCTAssertEqualObjects(mic.value, muted);
    [camera tap];
    XCTAssertTrue(settings.isHittable);
    [settings tap];
    XCTAssertTrue(app.staticTexts[@"Mute · waiting for audio"].exists);
    XCTAssertFalse(app.buttons[@"Freeze"].exists);
    XCTAssertEqualObjects(mic.value, muted);
    [app.buttons[@"Extreme"] tap];
    XCTAssertEqualObjects(mic.value, muted);
    [camera tap];
    XCTAssertEqualObjects(settings.value, @"Extreme");
    [settings tap];
    XCTAssertTrue(app.buttons[@"Extreme"].selected);
    [camera tap];
    XCTAssertFalse(app.buttons[@"Extreme"].exists);
    XCTAssertTrue(app.buttons[@"Freeze"].exists);
    [app.buttons[@"Reset both"] tap];
    [app.buttons[@"Keep mic muted"] tap];
    XCTAssertEqualObjects(mic.value, muted);
    [camera tap];
    XCTAssertEqualObjects(settings.value, @"Off");
    [camera tap];
    [mic tap];
    XCTAssertEqualObjects(mic.value, @"Unchanged");
}

- (void)testMicIsAlwaysOneTapAway {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [XCUIApplication new];
    [app launch];
    XCUIElement *mic = app.buttons[@"Stillline microphone"];
    XCUIElement *camera = app.buttons[@"Stillline camera"];
    XCTAssertTrue([mic waitForExistenceWithTimeout:10]);
    CGRect start = mic.frame;
    [camera tap];
    [app.buttons[@"Delay"] tap];
    XCTAssertTrue(mic.isHittable);
    [mic tap];
    XCTAssertEqualObjects(mic.value, @"Silence requested. Waiting for audio.");
    [camera tap];
    [app.buttons[@"Microphone settings"] tap];
    XCTAssertTrue(mic.isHittable);
    XCTAssertTrue(CGRectEqualToRect(start, mic.frame));
    [mic tap];
    XCTAssertEqualObjects(mic.value, @"Unchanged");
    XCTAssertFalse(app.buttons[@"Extreme"].exists);
    XCTAssertTrue(camera.isHittable);
}

- (void)testHoldCannotUnmute {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [XCUIApplication new];
    [app launch];
    XCUIElement *mic = app.buttons[@"Stillline microphone"];
    XCTAssertTrue([mic waitForExistenceWithTimeout:10]);
    XCTAssertEqualObjects(mic.value, @"Unchanged");
    [mic tap];
    XCTAssertEqualObjects(mic.value, @"Silence requested. Waiting for audio.");
    [mic pressForDuration:0.55];
    XCTAssertTrue([app.staticTexts[@"Mute · waiting for audio"] waitForExistenceWithTimeout:3]);
    [app.buttons[@"Extreme"] tap];
    XCTAssertEqualObjects(mic.value, @"Silence requested. Waiting for audio.");
    [mic pressForDuration:0.55];
    XCTAssertTrue([app.staticTexts[@"Mute · waiting for audio"] waitForExistenceWithTimeout:3]);
    XCTAssertTrue(app.buttons[@"Extreme"].selected);
    [app.buttons[@"Custom"] tap];
    [app.buttons[@"Increase silence"] tap];
    [app.buttons[@"Decrease sound"] tap];
    [app.buttons[@"Apply"] tap];
    [mic pressForDuration:0.55];
    XCTAssertTrue([app.staticTexts[@"Mute · waiting for audio"] waitForExistenceWithTimeout:3]);
    XCTAssertTrue(app.buttons[@"Custom"].selected);
    [app.buttons[@"Off"] tap];
    [mic tap];
    XCTAssertEqualObjects(mic.value, @"Unchanged");
    [mic pressForDuration:0.55];
    XCTAssertTrue([app.staticTexts[@"Microphone effects"] waitForExistenceWithTimeout:3]);
    [app.buttons[@"Choppy"] tap];
    XCTAssertEqualObjects(mic.value, @"Choppy effect. Waiting for audio.");
    [mic tap];
    XCTAssertEqualObjects(mic.value, @"Silence requested. Waiting for audio.");
    [mic tap];
    XCTAssertEqualObjects(mic.value, @"Choppy effect. Waiting for audio.");
    [app.buttons[@"Stillline camera"] tap];
    [app.buttons[@"Reset both"] tap];
    [app.buttons[@"Restore both"] tap];
    XCTAssertEqualObjects(mic.value, @"Unchanged");
}

- (void)testRealTouchRoutingOverCustomHitTestWindow {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [XCUIApplication new];
    app.launchArguments = @[@"-swallowingWindow"];
    [app launch];
    XCUIElement *mic = app.buttons[@"Stillline microphone"];
    XCUIElement *hostAction = app.buttons[@"Host action"];
    XCTAssertTrue([mic waitForExistenceWithTimeout:10]);
    XCTAssertTrue([hostAction waitForExistenceWithTimeout:5]);
    XCTAssertEqualObjects(hostAction.value, @"0");
    // Real touch on overlay button works even when host window overrides hitTest.
    [mic tap];
    XCTAssertEqualObjects(mic.value, @"Silence requested. Waiting for audio.");
    // Real touch outside the 122x50 bar passes cleanly through to the host app.
    [hostAction tap];
    XCTAssertEqualObjects(hostAction.value, @"1");
    [mic tap];
    XCTAssertEqualObjects(mic.value, @"Unchanged");
}
@end
