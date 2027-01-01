#import "Media.h"
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

static NSString *MicTitle(SLMicMode mode) {
    switch (mode) {
        case SLMicLight: return @"Light";
        case SLMicChoppy: return @"Choppy";
        case SLMicExtreme: return @"Extreme";
        case SLMicCustom: return @"Custom";
        case SLMicClean: return @"Off";
    }
}

@class SLHost;
@class SLOverlayWindow;

@interface SLControls : UIVisualEffectView {
@package
    SLHost *_host;
}
@end

@interface SLOverlayWindow : UIWindow
@property (nonatomic) BOOL overlayInteractive;
@end

@interface SLOverlayController : UIViewController
@property (nonatomic, weak) UIWindow *referenceWindow;
- (instancetype)initWithHost:(SLHost *)host;
@end

static BOOL SLIsEligibleWindow(UIWindow *window) {
    if (!window || [window isKindOfClass:SLOverlayWindow.class] ||
        window.hidden || !window.userInteractionEnabled || window.alpha < 0.01 || !window.rootViewController)
        return NO;
    if (window.windowLevel >= UIWindowLevelAlert) return NO;
    CGRect bounds = window.bounds;
    if (bounds.size.width < 240 || bounds.size.height < 200) return NO;
    NSString *className = NSStringFromClass(window.class);
    if ([className hasPrefix:@"_UIKeyboard"] ||
        [className isEqualToString:@"UITextEffectsWindow"] ||
        [className isEqualToString:@"UIRemoteKeyboardWindow"] ||
        [className isEqualToString:@"UIStatusBarWindow"] ||
        [className isEqualToString:@"_UIAlertControllerShimPresenterWindow"] ||
        [className isEqualToString:@"_UIInteractiveHighlightEnvironmentWindow"])
        return NO;
    return YES;
}

static UIWindow *SLBestTargetWindowInSceneExcluding(UIWindowScene *scene, UIWindow *excluded) {
    if (![scene isKindOfClass:UIWindowScene.class]) return nil;
    UIWindow *best = nil;
    for (UIWindow *window in scene.windows) {
        if (window == excluded || !SLIsEligibleWindow(window)) continue;
        if (!best ||
            window.windowLevel > best.windowLevel ||
            (window.windowLevel == best.windowLevel &&
             (window.isKeyWindow || !best.isKeyWindow))) {
            best = window;
        }
    }
    return best;
}

static UIWindow *SLBestTargetWindowInScene(UIWindowScene *scene) {
    return SLBestTargetWindowInSceneExcluding(scene, nil);
}

@interface SLList : UIScrollView
@end
@implementation SLList
- (BOOL)touchesShouldCancelInContentView:(UIView *)view { return YES; }
@end

@interface SLHost : UIView
@property (nonatomic, copy) void (^layout)(void);
@property (nonatomic, copy) BOOL (^escape)(void);
@end
@implementation SLHost
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *view = [super hitTest:point withEvent:event];
    return view == self ? nil : view;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.layout) self.layout();
}
- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    if (self.layout) self.layout();
}
- (BOOL)accessibilityPerformEscape {
    return self.escape ? self.escape() : NO;
}
@end

@implementation SLOverlayController {
    SLHost *_hostView;
}
- (instancetype)initWithHost:(SLHost *)host {
    if ((self = [super initWithNibName:nil bundle:nil])) _hostView = host;
    return self;
}
- (void)loadView {
    self.view = _hostView;
}
- (UIViewController *)topReferenceController {
    UIViewController *vc = self.referenceWindow.rootViewController;
    for (int depth = 0; depth < 16 && vc.presentedViewController; ++depth)
        vc = vc.presentedViewController;
    return vc;
}
- (UIStatusBarStyle)preferredStatusBarStyle {
    UIViewController *vc = [self topReferenceController];
    return vc ? vc.preferredStatusBarStyle : UIStatusBarStyleDefault;
}
- (BOOL)prefersStatusBarHidden {
    UIViewController *vc = [self topReferenceController];
    return vc ? vc.prefersStatusBarHidden : NO;
}
- (BOOL)prefersHomeIndicatorAutoHidden {
    UIViewController *vc = [self topReferenceController];
    return vc ? vc.prefersHomeIndicatorAutoHidden : NO;
}
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController *vc = self.referenceWindow.rootViewController;
    return vc ? vc.supportedInterfaceOrientations : UIInterfaceOrientationMaskAll;
}
@end

@implementation SLOverlayWindow
- (BOOL)_canAffectStatusBarAppearance { return NO; }
- (BOOL)_canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeKeyWindow { return NO; }

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (!self.overlayInteractive || self.hidden || self.alpha < 0.01) return NO;
    UIView *host = self.rootViewController.view;
    if (!host || host.hidden || host.alpha < 0.01) return NO;
    for (UIView *child in host.subviews) {
        if (child.hidden || child.alpha < 0.01 || !child.userInteractionEnabled) continue;
        CGPoint local = [self convertPoint:point toView:child];
        if ([child pointInside:local withEvent:event]) return YES;
    }
    return NO;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (![self pointInside:point withEvent:event]) return nil;
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self || hit == self.rootViewController.view) ? nil : hit;
}
@end

@implementation SLControls {
    SLOverlayWindow *_overlayWindow;
    SLOverlayController *_overlayController;
    UIButton *_mic, *_camera;
    __weak UILabel *_micCaption;
    __weak UIButton *_freezeRow, *_delayRow;
    UIControl *_dismiss;
    UIVisualEffectView *_choices;
    SLList *_list;
    UIStackView *_rows;
    double _customDelay;
    NSInteger _customFPS;
    NSInteger _speech, _gap;
    NSTimer *_timer;
    CGFloat _fraction;
    CGFloat _keyboard;
    BOOL _right;
    BOOL _cameraOpen;
    NSInteger _lastState;
    SLBarVisibility _visibility;
    uint64_t _autoHideGraceNS;
    BOOL _inBackground;
    BOOL _dragging;
    BOOL _visible;
    BOOL _hasTargetWindow;
}

- (instancetype)init {
    return [self initWithVisibility:SLBarVisibilityAlways];
}

- (instancetype)initWithVisibility:(SLBarVisibility)visibility {
    self = [super initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
    if (!self) return nil;
    _host = [SLHost new];
    _host.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _host.hidden = YES;
    _host.alpha = 0;
    __weak SLControls *weak = self;
    _host.layout = ^{ [weak position]; };
    _host.escape = ^BOOL {
        SLControls *controls = weak;
        if (!controls || !controls->_choices) return NO;
        [controls closeChoices];
        [controls refresh];
        return YES;
    };
    [_host addSubview:self];
    _overlayController = [[SLOverlayController alloc] initWithHost:_host];
    _visibility = visibility;
    _autoHideGraceNS = 3000000000ull;
    _right = YES;
    _fraction = 0.34;
    _customDelay = 1;
    _customFPS = 5;
    _speech = 5;
    _gap = 5;
    _lastState = -1;
    self.semanticContentAttribute = UISemanticContentAttributeForceLeftToRight;
    self.bounds = CGRectMake(0, 0, 122, 50);
    self.layer.cornerRadius = 25;
    self.clipsToBounds = YES;
    self.layer.borderWidth = 0.5;
    self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.26].CGColor;

    UIView *grip = [[UIView alloc] initWithFrame:CGRectMake(8, 17, 3, 16)];
    grip.layer.cornerRadius = 1.5;
    grip.backgroundColor = [UIColor colorWithWhite:1 alpha:0.45];
    [self.contentView addSubview:grip];
    [self addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
    _mic = [self buttonAt:21];
    _camera = [self buttonAt:71];
    [_mic addTarget:self action:@selector(toggleMic) forControlEvents:UIControlEventTouchUpInside];
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc]
        initWithTarget:self action:@selector(holdMic:)];
    hold.minimumPressDuration = 0.35;
    hold.cancelsTouchesInView = YES;
    [_mic addGestureRecognizer:hold];
    _mic.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc]
        initWithName:@"Microphone effects" actionHandler:^BOOL(UIAccessibilityCustomAction *action) {
            [weak showMic];
            return YES;
        }]];
    [_camera addTarget:self action:@selector(toggleChoices) forControlEvents:UIControlEventTouchUpInside];
    _camera.accessibilityHint = @"Choose a camera effect or open microphone settings.";
    [self updateAppearance];
    return self;
}

- (UIButton *)buttonAt:(CGFloat)x {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.frame = CGRectMake(x, 3, 44, 44);
    button.layer.cornerRadius = 22;
    button.tintColor = UIColor.whiteColor;
    button.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightSemibold];
    [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [self.contentView addSubview:button];
    return button;
}

- (UIEdgeInsets)safeInsets {
    UIEdgeInsets insets = _host.safeAreaInsets;
    insets.bottom = MAX(insets.bottom, _keyboard);
    return insets;
}

- (CGRect)travel {
    CGRect area = UIEdgeInsetsInsetRect(_host.bounds, [self safeInsets]);
    if (CGRectIsNull(area) || area.size.width < 0 || area.size.height < 0)
        return CGRectMake(CGRectGetMidX(_host.bounds), CGRectGetMidY(_host.bounds), 0, 0);
    CGRect inset = CGRectInset(area, self.bounds.size.width / 2 + 10, self.bounds.size.height / 2 + 10);
    return CGRectIsNull(inset) ? CGRectMake(CGRectGetMidX(area), CGRectGetMidY(area), 0, 0) : inset;
}

- (void)position {
    if (_dragging || !self.superview || CGRectIsEmpty(self.superview.bounds)) return;
    CGRect area = [self travel];
    self.center = CGPointMake(_right ? CGRectGetMaxX(area) : CGRectGetMinX(area),
                              CGRectGetMinY(area) + _fraction * area.size.height);
    if (_choices) [self positionChoices];
}

- (void)drag:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
        _dragging = YES;
    } else if (pan.state == UIGestureRecognizerStateEnded ||
               pan.state == UIGestureRecognizerStateCancelled ||
               pan.state == UIGestureRecognizerStateFailed) {
        _dragging = NO;
    }
    if (!self.superview || CGRectIsEmpty(self.superview.bounds)) {
        if (!_dragging) [self refresh];
        return;
    }
    CGRect area = [self travel];
    if (pan.state == UIGestureRecognizerStateBegan) [self closeChoices];
    CGPoint delta = [pan translationInView:self.superview];
    [pan setTranslation:CGPointZero inView:self.superview];
    CGFloat x = MAX(CGRectGetMinX(area), MIN(CGRectGetMaxX(area), self.center.x + delta.x));
    CGFloat y = MAX(CGRectGetMinY(area), MIN(CGRectGetMaxY(area), self.center.y + delta.y));
    self.center = CGPointMake(x, y);
    if (area.size.height > 0)
        _fraction = MAX(0, MIN(1, (y - area.origin.y) / area.size.height));
    _right = x >= CGRectGetMidX(area);
    if (pan.state == UIGestureRecognizerStateEnded ||
        pan.state == UIGestureRecognizerStateCancelled ||
        pan.state == UIGestureRecognizerStateFailed) {
        [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.2
                              delay:0
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{ [self position]; }
                         completion:nil];
        [self refresh];
    }
}

- (void)toggleMic {
    [self closeChoices];
    BOOL enable = !SLSilenceRequested();
    SLSetSilence(enable);
    [self refresh];
}

// The picker is part of the overlay so it works without a presenting
// controller. Subpages reuse the same anchor and keep the bar reachable.
- (void)positionChoices {
    CGRect safe = CGRectInset(UIEdgeInsetsInsetRect(_host.bounds, [self safeInsets]), 8, 8);
    if (CGRectIsNull(safe) || CGRectIsEmpty(safe)) return;
    CGFloat gap = 8, height = MIN(_list.contentSize.height, CGRectGetHeight(safe));
    CGFloat reserved = MIN(7 * 44, CGRectGetHeight(safe));
    CGFloat below = CGRectGetMaxY(self.frame) + gap;
    CGFloat above = CGRectGetMinY(self.frame) - gap - reserved;
    CGFloat width = MIN(208, CGRectGetWidth(safe));
    CGFloat x = _right ? CGRectGetMaxX(safe) - width : CGRectGetMinX(safe);
    CGFloat y = below;
    if (below + reserved > CGRectGetMaxY(safe)) {
        if (above >= CGRectGetMinY(safe)) {
            y = above;
        } else {
            CGFloat space = _right ? CGRectGetMinX(self.frame) - CGRectGetMinX(safe)
                                   : CGRectGetMaxX(safe) - CGRectGetMaxX(self.frame);
            width = MIN(width, MAX(1, space - gap));
            x = _right ? CGRectGetMinX(self.frame) - gap - width : CGRectGetMaxX(self.frame) + gap;
            y = MAX(CGRectGetMinY(safe), MIN(self.center.y - reserved / 2, CGRectGetMaxY(safe) - reserved));
        }
    }
    _choices.frame = CGRectMake(x, y, width, height);
    _list.frame = _choices.bounds;
    _list.contentSize = CGSizeMake(width, _list.contentSize.height);
    _list.scrollEnabled = _list.contentSize.height > height;
    _rows.frame = CGRectMake(0, 0, width, _list.contentSize.height);
    [_rows setNeedsLayout];
}

- (void)closeChoices {
    BOOL wasOpen = _choices != nil;
    [_choices removeFromSuperview];
    [_dismiss removeFromSuperview];
    _choices = nil;
    _list = nil;
    _rows = nil;
    _dismiss = nil;
    _cameraOpen = NO;
    if (wasOpen) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self);
}

- (void)apply:(SLMode)mode delay:(double)delay fps:(NSInteger)fps {
    [SLCamera() applyMode:mode delay:delay fps:fps];
    [self closeChoices];
    _lastState = -1;
    [self refresh];
}

- (void)page:(NSInteger)count {
    [_rows removeFromSuperview];
    _rows = [UIStackView new];
    _rows.axis = UILayoutConstraintAxisVertical;
    _rows.distribution = UIStackViewDistributionFillEqually;
    [_list addSubview:_rows];
    _list.contentSize = CGSizeMake(0, count * 44);
    _list.contentOffset = CGPointZero;
    [self positionChoices];
}

- (UIButton *)button:(NSString *)title selected:(BOOL)selected action:(void (^)(SLControls *))action {
    __weak SLControls *weak = self;
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button addAction:[UIAction actionWithHandler:^(UIAction *item) {
        SLControls *controls = weak;
        if (controls) action(controls);
    }] forControlEvents:UIControlEventTouchUpInside];
    button.tintColor = UIColor.whiteColor;
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.8;
    [button setTitle:title forState:UIControlStateNormal];
    button.accessibilityLabel = title;
    if (selected) {
        button.backgroundColor = [UIColor colorWithWhite:1 alpha:0.16];
        button.accessibilityTraits |= UIAccessibilityTraitSelected;
    }
    return button;
}

- (void)row:(NSString *)title selected:(BOOL)selected more:(BOOL)more action:(void (^)(SLControls *))action {
    UIButton *button = [self button:title selected:selected action:action];
    // This legacy button also runs on iOS 14. Keep horizontal breathing room
    // on every row and reserve space for the trailing glyph in narrow windows.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    button.contentEdgeInsets = (more || selected) ? UIEdgeInsetsMake(0, 8, 0, 25) : UIEdgeInsetsMake(0, 8, 0, 8);
#pragma clang diagnostic pop
    if (more || selected) {
        NSString *icon = more ? @"chevron.right" : @"checkmark";
        UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:icon]];
        mark.contentMode = UIViewContentModeScaleAspectFit;
        mark.translatesAutoresizingMaskIntoConstraints = NO;
        [button addSubview:mark];
        [NSLayoutConstraint activateConstraints:@[
            [mark.trailingAnchor constraintEqualToAnchor:button.trailingAnchor constant:-9],
            [mark.centerYAnchor constraintEqualToAnchor:button.centerYAnchor],
            [mark.widthAnchor constraintEqualToConstant:12]
        ]];
    }
    [_rows addArrangedSubview:button];
}

- (void)back {
    [self row:@"‹  Camera" selected:NO more:NO action:^(SLControls *c) { [c mainPage]; }];
}

- (UILabel *)caption:(NSString *)title {
    UILabel *label = [UILabel new];
    label.textAlignment = NSTextAlignmentCenter;
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    label.textColor = [UIColor colorWithWhite:1 alpha:0.75];
    label.adjustsFontSizeToFitWidth = YES;
    label.text = title;
    [_rows addArrangedSubview:label];
    return label;
}

- (UIStackView *)group {
    UIStackView *group = [UIStackView new];
    group.distribution = UIStackViewDistributionFillEqually;
    [_rows addArrangedSubview:group];
    return group;
}

- (void)delayPage {
    [self page:5];
    [self back];
    for (NSInteger i = 0; i < 2; ++i) {
        BOOL smooth = i == 0;
        [self caption:smooth ? @"Smooth Delay" : @"Classic Delay"];
        UIStackView *group = [self group];
        for (NSInteger seconds = 1; seconds <= 3; ++seconds) {
            SLMode mode = smooth ? SLSmooth : (SLMode)seconds;
            BOOL selected = SLCamera().mode == mode && SLCamera().delay == seconds;
            NSString *title = [NSString stringWithFormat:@"%ld s", (long)seconds];
            UIButton *button = [self button:title selected:selected action:^(SLControls *c) {
                [c apply:mode delay:seconds fps:0];
            }];
            button.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", smooth ? @"Smooth Delay" : @"Delay", title];
            [group addArrangedSubview:button];
        }
    }
}

- (void)fpsPage {
    [self page:5];
    [self back];
    for (NSNumber *rate in @[@1, @3, @5, @10]) {
        NSString *title = [NSString stringWithFormat:@"%@ FPS", rate];
        BOOL selected = SLCamera().mode == SLLowFPS && SLCamera().fps == rate.integerValue;
        [self row:title selected:selected more:NO action:^(SLControls *c) {
            [c apply:SLLowFPS delay:0 fps:rate.integerValue];
        }];
    }
}

// Each editor owns a draft until Apply. All four controls use integer
// ticks so repeatedly tapping plus/minus lands exactly on the boundaries.
- (void)stepper:(NSString *)name value:(NSInteger)initial min:(NSInteger)low max:(NSInteger)high
         scale:(double)scale change:(void (^)(SLControls *, NSInteger))change {
    [self caption:name];
    UIStackView *group = [self group];
    UILabel *value = [UILabel new];
    value.textAlignment = NSTextAlignmentCenter;
    value.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightMedium];
    value.textColor = UIColor.whiteColor;
    value.adjustsFontSizeToFitWidth = YES;
    [group addArrangedSubview:value];
    __weak UIStackView *weakGroup = group;
    __block NSInteger ticks = initial;
    void (^update)(void) = ^{
        value.text = scale == 1 ? [NSString stringWithFormat:@"%ld", (long)ticks] :
            [NSString stringWithFormat:@"%g s", ticks * scale];
        ((UIButton *)weakGroup.arrangedSubviews.firstObject).enabled = ticks > low;
        ((UIButton *)weakGroup.arrangedSubviews.lastObject).enabled = ticks < high;
    };
    for (NSInteger sign = -1; sign <= 1; sign += 2) {
        UIButton *button = [self button:sign < 0 ? @"−" : @"+" selected:NO action:^(SLControls *c) {
            ticks = MAX(low, MIN(high, ticks + sign));
            change(c, ticks);
            update();
        }];
        button.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", sign < 0 ? @"Decrease" : @"Increase",
                                     scale == 1 ? @"FPS" : name.lowercaseString];
        [group insertArrangedSubview:button atIndex:sign < 0 ? 0 : 2];
    }
    update();
}

- (void)customPage {
    [self page:6];
    [self back];
    [self stepper:@"Delay" value:(NSInteger)(_customDelay * 2) min:0 max:6 scale:0.5
           change:^(SLControls *c, NSInteger ticks) { c->_customDelay = ticks * 0.5; }];
    [self stepper:@"Frame rate" value:_customFPS min:1 max:30 scale:1
           change:^(SLControls *c, NSInteger ticks) { c->_customFPS = ticks; }];
    [self row:@"Apply" selected:NO more:NO action:^(SLControls *c) {
        [c apply:SLCustom delay:c->_customDelay fps:c->_customFPS];
    }];
}

- (void)applyMic:(SLMicMode)mode {
    SLSetMicMode(mode, _speech, _gap);
    [self closeChoices];
    [self refresh];
}

- (void)micCustomPage {
    [self page:6];
    [self row:@"‹  Microphone" selected:NO more:NO action:^(SLControls *c) { [c micPage]; }];
    [self stepper:@"Sound" value:_speech min:1 max:30 scale:0.1
           change:^(SLControls *c, NSInteger ticks) { c->_speech = ticks; }];
    [self stepper:@"Silence" value:_gap min:1 max:30 scale:0.1
           change:^(SLControls *c, NSInteger ticks) { c->_gap = ticks; }];
    [self row:@"Apply" selected:NO more:NO action:^(SLControls *c) { [c applyMic:SLMicCustom]; }];
}

- (NSString *)micStatus {
    BOOL mute = SLSilenceRequested();
    if (!mute && SLGetMicMode() == SLMicClean) return @"Microphone effects";
    if (SLAudioUnavailable()) return mute ? @"Mute unavailable" : @"Audio unavailable";
    if (!SLAudioRecent()) return mute ? @"Mute · waiting for audio" : @"Waiting for audio";
    return mute ? @"Mic stays muted" : @"Microphone effects";
}

- (void)micPage {
    [self page:6];
    _micCaption = [self caption:[self micStatus]];
    for (SLMicMode mode = SLMicClean; mode <= SLMicCustom; ++mode) {
        [self row:MicTitle(mode) selected:SLGetMicMode() == mode more:mode == SLMicCustom
           action:^(SLControls *c) {
            if (mode == SLMicCustom) [c micCustomPage];
            else [c applyMic:mode];
        }];
    }
}

- (void)holdMic:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) [self showMic];
}

- (void)showMic {
    [self closeChoices];
    [self openChoices];
    [self micPage];
}

- (void)reset {
    if (!SLSilenceRequested() && SLGetMicMode() == SLMicClean) {
        [self apply:SLLive delay:0 fps:0];
        return;
    }
    [self page:3];
    [self back];
    if (SLSilenceRequested()) {
        [self row:@"Keep mic muted" selected:NO more:NO action:^(SLControls *c) {
            SLSetMicMode(SLMicClean, 0, 0);
            [c apply:SLLive delay:0 fps:0];
        }];
    } else {
        [self caption:@"Restore mic too?"];
    }
    [self row:@"Restore both" selected:NO more:NO action:^(SLControls *c) {
        SLSetMicMode(SLMicClean, 0, 0);
        SLSetSilence(NO);
        [c apply:SLLive delay:0 fps:0];
    }];
}

- (void)mainPage {
    [self page:7];
    SLMode mode = SLCamera().mode;
    [self row:@"Live" selected:mode == SLLive more:NO action:^(SLControls *c) { [c apply:SLLive delay:0 fps:0]; }];
    [self row:SLCamera().needsRefreeze ? @"Freeze again" : @"Freeze"
        selected:mode == SLFreeze && !SLCamera().needsRefreeze more:NO
        action:^(SLControls *c) { [c apply:SLFreeze delay:0 fps:0]; }];
    _freezeRow = (UIButton *)_rows.arrangedSubviews.lastObject;
    [self row:@"Random Freeze" selected:mode == SLRandomFreeze more:NO action:^(SLControls *c) {
        [c apply:SLRandomFreeze delay:0 fps:0];
    }];
    BOOL delayed = (mode >= SLDelay1 && mode <= SLDelay3) || mode == SLSmooth;
    [self row:delayed && SLCamera().unavailable ? @"Delay · N/A" : @"Delay"
        selected:delayed more:YES action:^(SLControls *c) { [c delayPage]; }];
    _delayRow = (UIButton *)_rows.arrangedSubviews.lastObject;
    [self row:@"Low FPS" selected:mode == SLLowFPS more:YES action:^(SLControls *c) { [c fpsPage]; }];
    [self row:@"Custom" selected:mode == SLCustom more:YES action:^(SLControls *c) { [c customPage]; }];
    UIStackView *footer = [self group];
    UIButton *mic = [self button:@"Mic FX" selected:NO action:^(SLControls *c) { [c showMic]; }];
    mic.accessibilityLabel = @"Microphone settings";
    mic.accessibilityValue = MicTitle(SLGetMicMode());
    mic.backgroundColor = [UIColor colorWithWhite:1 alpha:0.09];
    [footer addArrangedSubview:mic];
    [footer addArrangedSubview:[self button:@"Reset both" selected:NO action:^(SLControls *c) { [c reset]; }]];
}

- (void)dismissChoices {
    [self closeChoices];
    [self refresh];
}

- (void)toggleChoices {
    BOOL closeOnly = _cameraOpen;
    [self closeChoices];
    if (closeOnly) {
        [self refresh];
        return;
    }
    _cameraOpen = YES;
    [self openChoices];
    [self mainPage];
}

- (void)openChoices {
    _dismiss = [[UIControl alloc] initWithFrame:_host.bounds];
    _dismiss.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _dismiss.isAccessibilityElement = YES;
    _dismiss.accessibilityLabel = @"Dismiss menu";
    _dismiss.accessibilityTraits = UIAccessibilityTraitButton;
    [_dismiss addTarget:self action:@selector(dismissChoices) forControlEvents:UIControlEventTouchUpInside];
    [_host insertSubview:_dismiss belowSubview:self];
    _choices = [[UIVisualEffectView alloc] initWithEffect:
        [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
    _choices.semanticContentAttribute = UISemanticContentAttributeForceLeftToRight;
    _choices.layer.cornerRadius = 16;
    _choices.clipsToBounds = YES;
    _list = [SLList new];
    _list.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _list.delaysContentTouches = NO;
    [_choices.contentView addSubview:_list];
    [_host addSubview:_choices];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, _choices);
}

- (BOOL)shouldKeepVisible {
    return (_visibility == SLBarVisibilityAlways)
        || SLCaptureActive(_autoHideGraceNS)
        || SLSilenceRequested()
        || SLGetMicMode() != SLMicClean
        || SLCamera().mode != SLLive
        || _choices != nil
        || _dragging;
}

- (void)updateVisibilityAnimated:(BOOL)animated {
    BOOL keepVisible = [self shouldKeepVisible];
    if (!keepVisible && _visibility == SLBarVisibilityAuto && !_inBackground) {
        SLRearmCaptureEdge();
        keepVisible = [self shouldKeepVisible];
        if (keepVisible) SLNotifyCaptureEdge();
    }
    if (keepVisible && !_inBackground && !_hasTargetWindow) [self attachBestWindow];
    BOOL desiredVisible = !_inBackground && _hasTargetWindow && keepVisible;

    if (desiredVisible) {
        if (!_visible) {
            BOOL wasHidden = _host.hidden || !_overlayWindow || _overlayWindow.hidden;
            _visible = YES;
            if (wasHidden) _host.alpha = 0;
            _host.hidden = NO;
            [self attachBestWindow];
            if (!_hasTargetWindow) {
                _visible = NO;
                _host.alpha = 0;
                _host.hidden = YES;
                return;
            }
            if (_overlayWindow) {
                _overlayWindow.overlayInteractive = YES;
                _overlayWindow.hidden = NO;
            }
            [self position];
            NSTimeInterval duration = (animated && !UIAccessibilityIsReduceMotionEnabled()) ? 0.18 : 0;
            if (duration > 0) {
                [UIView animateWithDuration:duration
                                      delay:0
                                    options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                                 animations:^{ self->_host.alpha = 1; }
                                 completion:nil];
            } else {
                [_host.layer removeAllAnimations];
                _host.alpha = 1;
            }
        } else if (_host.hidden || _host.alpha < 1 || (_overlayWindow && _overlayWindow.hidden)) {
            _host.hidden = NO;
            if (_overlayWindow) {
                _overlayWindow.overlayInteractive = YES;
                _overlayWindow.hidden = NO;
            }
            NSTimeInterval duration = (animated && !UIAccessibilityIsReduceMotionEnabled()) ? 0.18 : 0;
            if (duration > 0) {
                [UIView animateWithDuration:duration
                                      delay:0
                                    options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                                 animations:^{ self->_host.alpha = 1; }
                                 completion:nil];
            } else {
                [_host.layer removeAllAnimations];
                _host.alpha = 1;
            }
        }
        return;
    }

    if (!_visible) {
        if (!animated && (!_host.hidden || (_overlayWindow && !_overlayWindow.hidden))) {
            [_host.layer removeAllAnimations];
            _host.alpha = 0;
            _host.hidden = YES;
            _overlayWindow.overlayInteractive = NO;
            _overlayWindow.hidden = YES;
        }
        return;
    }

    _visible = NO;
    _overlayWindow.overlayInteractive = NO;
    NSTimeInterval duration = (animated && !UIAccessibilityIsReduceMotionEnabled()) ? 0.18 : 0;
    if (duration > 0) {
        __weak SLControls *weak = self;
        [UIView animateWithDuration:duration
                              delay:0
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{ self->_host.alpha = 0; }
                         completion:^(BOOL finished) {
                             SLControls *controls = weak;
                             if (controls && !controls->_visible) {
                                 controls->_host.hidden = YES;
                                 controls->_overlayWindow.hidden = YES;
                             }
                         }];
    } else {
        [_host.layer removeAllAnimations];
        _host.alpha = 0;
        _host.hidden = YES;
        _overlayWindow.hidden = YES;
    }
}

- (void)tick:(NSTimer *)timer {
    [SLCamera() releaseIdleFrames];
    if (!_inBackground && _visible) [self attachBestWindow];
    [self refresh];
}

- (void)refresh {
    [self refreshAnimated:YES];
}

- (void)refreshAnimated:(BOOL)animated {
    [self updateVisibilityAnimated:animated];
    BOOL mute = SLSilenceRequested();
    SLMode mode = SLCamera().mode;
    SLMicMode micMode = SLGetMicMode();
    BOOL effect = micMode != SLMicClean;
    BOOL autoWatching = (_visibility == SLBarVisibilityAuto) && !_inBackground && _visible;
    BOOL needed = ((mute || effect || mode != SLLive) && self.window && _visible) || autoWatching;
    if (needed && !_timer)
        _timer = [NSTimer scheduledTimerWithTimeInterval:0.35 target:self selector:@selector(tick:)
                                               userInfo:nil repeats:YES];
    if (!needed) { [_timer invalidate]; _timer = nil; }
    [self updateAppearance];
}

- (void)updateAppearance {
    BOOL unavailable = SLAudioUnavailable(), rearm = SLCamera().needsRefreeze;
    BOOL videoError = SLCamera().unavailable;
    BOOL mute = SLSilenceRequested(), audio = SLAudioRecent() && !unavailable, video = SLCamera().recent;
    SLMode mode = SLCamera().mode;
    SLMicMode micMode = SLGetMicMode();
    BOOL effect = micMode != SLMicClean;
    BOOL holding = SLCamera().holdingRandomFrame;
    NSInteger state = (micMode * 16 + mode + 1) * 16 + holding * 8 + mute * 4 + audio * 2 + video;
    state = state * 8 + unavailable * 4 + rearm * 2 + videoError;
    if (_lastState == state) return;
    _lastState = state;
    UIColor *waiting = [UIColor colorWithRed:0.62 green:0.35 blue:0.03 alpha:1];
    NSString *micIcon = mute ? @"mic.slash.fill" : effect ? @"waveform" : @"mic.fill";
    [_mic setImage:[UIImage systemImageNamed:micIcon] forState:UIControlStateNormal];
    _mic.backgroundColor = !mute && !effect ? UIColor.clearColor : !audio ? waiting :
        mute ? UIColor.systemRedColor : UIColor.systemIndigoColor;
    _mic.accessibilityLabel = @"Stillline microphone";
    NSString *micValue = @"Unchanged";
    if (mute) {
        micValue = audio ? @"Silencing input" : @"Silence requested. Waiting for audio.";
    } else if (effect) {
        micValue = [MicTitle(micMode) stringByAppendingString:
            audio ? @" effect" : @" effect. Waiting for audio."];
    }
    if ((mute || effect) && unavailable) micValue = [self micStatus];
    _micCaption.text = [self micStatus];
    _mic.accessibilityValue = micValue;
    _mic.accessibilityHint = @"Tap to toggle silence. Hold for microphone settings.";
    NSString *symbol = nil, *title = nil, *description = nil;
    switch (mode) {
        case SLLive: symbol = @"video.fill"; description = @"Unchanged"; break;
        case SLFreeze: symbol = @"pause.fill"; description = @"Frozen"; break;
        case SLRandomFreeze:
            symbol = holding ? @"pause.fill" : @"shuffle";
            description = holding ? @"Random pause" : @"Random Freeze";
            break;
        case SLLowFPS:
            title = [NSString stringWithFormat:@"%ld", (long)SLCamera().fps];
            description = [title stringByAppendingString:@" FPS"];
            break;
        case SLCustom: symbol = @"slider.horizontal.3"; description = @"Custom"; break;
        case SLSmooth: case SLDelay1: case SLDelay2: case SLDelay3:
            title = [NSString stringWithFormat:@"%gs", SLCamera().delay];
            description = [NSString stringWithFormat:@"%@ %@", mode == SLSmooth ? @"Smooth Delay" : @"Delay", title];
            break;
    }
    [_camera setImage:symbol ? [UIImage systemImageNamed:symbol] : nil forState:UIControlStateNormal];
    [_camera setTitle:title forState:UIControlStateNormal];
    _camera.backgroundColor = mode == SLLive ? UIColor.clearColor : video ? UIColor.systemIndigoColor : waiting;
    _camera.accessibilityLabel = @"Stillline camera";
    _camera.accessibilityValue = rearm ? @"Freeze again" : videoError ? @"Video unavailable" :
        mode != SLLive && !video ? @"Waiting for video" : description;
    if (_freezeRow && rearm) {
        [_freezeRow setTitle:@"Freeze again" forState:UIControlStateNormal];
        _freezeRow.accessibilityLabel = @"Freeze again";
        _freezeRow.accessibilityTraits &= ~UIAccessibilityTraitSelected;
        _freezeRow.backgroundColor = UIColor.clearColor;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        _freezeRow.contentEdgeInsets = UIEdgeInsetsMake(0, 8, 0, 8);
#pragma clang diagnostic pop
        for (UIView *child in _freezeRow.subviews)
            if ([child isKindOfClass:UIImageView.class]) child.hidden = YES;
    }
    if (_delayRow && (_delayRow.accessibilityTraits & UIAccessibilityTraitSelected)) {
        NSString *label = videoError ? @"Delay · N/A" : @"Delay";
        [_delayRow setTitle:label forState:UIControlStateNormal];
        _delayRow.accessibilityLabel = label;
    }
}

- (void)attach:(UIWindow *)window {
    if (!SLIsEligibleWindow(window)) return;
    _hasTargetWindow = YES;
    UIWindowScene *scene = window.windowScene;
    UIWindowLevel level = MIN(UIWindowLevelAlert - 0.1, MAX(UIWindowLevelNormal + 10, window.windowLevel + 1));
    if (!_overlayWindow) {
        _overlayWindow = scene ? [[SLOverlayWindow alloc] initWithWindowScene:scene]
                               : [[SLOverlayWindow alloc] initWithFrame:window.bounds];
        _overlayWindow.backgroundColor = UIColor.clearColor;
        _overlayWindow.opaque = NO;
        _overlayWindow.rootViewController = _overlayController;
        _overlayWindow.windowLevel = level;
        _overlayWindow.overlayInteractive = _visible;
        _overlayWindow.hidden = !_visible;
        _overlayController.referenceWindow = window;
        [_overlayWindow layoutIfNeeded];
        [self position];
        return;
    }
    BOOL movedScene = (scene && _overlayWindow.windowScene != scene);
    if (movedScene) {
        [self closeChoices];
        _keyboard = 0;
        _overlayWindow.windowScene = scene;
    }
    if (fabs(_overlayWindow.windowLevel - level) > 0.001)
        _overlayWindow.windowLevel = level;
    _overlayController.referenceWindow = window;
    BOOL revealed = (_visible && _overlayWindow.hidden);
    if (revealed) {
        _overlayWindow.overlayInteractive = YES;
        _overlayWindow.hidden = NO;
    }
    if ((movedScene || revealed) && !_dragging)
        [self position];
}

- (BOOL)attachScene:(UIScene *)scene state:(UISceneActivationState)state excluding:(UIWindow *)excluded {
    if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != state) return NO;
    UIWindow *best = excluded ? SLBestTargetWindowInSceneExcluding((UIWindowScene *)scene, excluded)
                              : SLBestTargetWindowInScene((UIWindowScene *)scene);
    if (!best) return NO;
    [self attach:best];
    return _overlayWindow != nil && (!best.windowScene || _overlayWindow.windowScene == best.windowScene);
}

- (BOOL)attachBestWindowPreferring:(UIScene *)preferred excluding:(UIWindow *)excluded excludingScene:(UIScene *)excludedScene {
    UISceneActivationState states[2] = {
        UISceneActivationStateForegroundActive,
        UISceneActivationStateForegroundInactive,
    };
    for (int i = 0; i < 2; ++i) {
        UISceneActivationState state = states[i];
        if (preferred && preferred != excludedScene && [self attachScene:preferred state:state excluding:excluded])
            return YES;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (scene != preferred && scene != excludedScene &&
                [self attachScene:scene state:state excluding:excluded])
                return YES;
        }
    }
    _hasTargetWindow = NO;
    _dragging = NO;
    [self closeChoices];
    _overlayController.referenceWindow = nil;
    _overlayWindow.overlayInteractive = NO;
    _overlayWindow.hidden = YES;
    return NO;
}

- (void)attachBestWindow {
    [self attachBestWindowPreferring:_overlayWindow.windowScene excluding:nil excludingScene:nil];
}

- (void)windowChanged:(UIWindow *)window hidden:(BOOL)hidden {
    if (_inBackground || [window isKindOfClass:SLOverlayWindow.class]) return;
    UIWindowScene *preferred = [window isKindOfClass:UIWindow.class] ? window.windowScene : nil;
    if (_overlayWindow.windowScene &&
        _overlayWindow.windowScene.activationState == UISceneActivationStateForegroundActive &&
        preferred != _overlayWindow.windowScene) {
        preferred = _overlayWindow.windowScene;
    }
    [self attachBestWindowPreferring:preferred excluding:hidden ? window : nil excludingScene:nil];
    [self refresh];
}

- (void)activeScene:(UIScene *)preferred {
    _inBackground = NO;
    [self attachBestWindowPreferring:preferred excluding:nil excludingScene:nil];
    [self position];
    [self refreshAnimated:NO];
}

- (void)sceneLeft:(UIScene *)scene disconnected:(BOOL)disconnected {
    if (_overlayWindow.windowScene != scene) return;
    if ([self attachBestWindowPreferring:nil excluding:nil excludingScene:scene]) {
        [self position];
        [self refreshAnimated:NO];
        return;
    }
    [self background];
    if (disconnected) _overlayWindow.windowScene = nil;
}

- (void)keyboardChanged:(NSNotification *)note hiding:(BOOL)hiding {
    CGFloat overlap = 0;
    if (!hiding && _host.window) {
        CGRect end = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
        if (!CGRectIsEmpty(end)) {
            CGRect local = [_host convertRect:end fromCoordinateSpace:_host.window.screen.coordinateSpace];
            CGRect hit = CGRectIntersection(_host.bounds, local);
            if (!CGRectIsNull(hit) && !CGRectIsEmpty(hit) &&
                CGRectGetMaxY(hit) >= CGRectGetMaxY(_host.bounds) - 2.0)
                overlap = MAX(0, CGRectGetMaxY(_host.bounds) - CGRectGetMinY(hit));
        }
    }
    if (fabs(overlap - _keyboard) < 0.5) return;
    _keyboard = overlap;
    NSTimeInterval duration = UIAccessibilityIsReduceMotionEnabled() ? 0 :
        [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    [UIView animateWithDuration:duration
                          delay:0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ [self position]; }
                     completion:nil];
}

- (void)background {
    _inBackground = YES;
    _dragging = NO;
    [self closeChoices];
    _keyboard = 0;
    [SLCamera() flushDelayOnly];
    [self refreshAnimated:NO];
}

- (void)configureVisibility:(SLBarVisibility)visibility graceNS:(uint64_t)graceNS {
    _visibility = visibility;
    _autoHideGraceNS = graceNS ?: 3000000000ull;
    _inBackground = NO;
    _dragging = NO;
    [self attachBestWindow];
    [self position];
    [self refreshAnimated:NO];
}
@end

static SLControls *activeControls;
static dispatch_source_t captureWakeSource;

static void CaptureActivityObserved(void) {
    if (captureWakeSource) dispatch_source_merge_data(captureWakeSource, 1);
}

void SLShowControlsWithVisibility(SLBarVisibility visibility) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        activeControls = [[SLControls alloc] initWithVisibility:visibility];
        captureWakeSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_OR, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(captureWakeSource, ^{
            [activeControls refresh];
        });
        dispatch_resume(captureWakeSource);
        SLSetCaptureObserver(CaptureActivityObserved);
        SLControls *controls = activeControls;
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserverForName:UIWindowDidBecomeKeyNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            [controls windowChanged:note.object hidden:NO];
        }];
        [center addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            [controls windowChanged:note.object hidden:NO];
        }];
        [center addObserverForName:UIWindowDidBecomeHiddenNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            [controls windowChanged:note.object hidden:YES];
        }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            [controls activeScene:nil];
        }];
        [center addObserverForName:UISceneDidActivateNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            [controls activeScene:note.object];
        }];
        [center addObserverForName:UISceneDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            [controls sceneLeft:note.object disconnected:NO];
        }];
        [center addObserverForName:UISceneDidDisconnectNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            [controls sceneLeft:note.object disconnected:YES];
        }];
        [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            [controls background];
        }];
        [center addObserverForName:UIKeyboardWillChangeFrameNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            [controls keyboardChanged:note hiding:NO];
        }];
        [center addObserverForName:UIKeyboardWillHideNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            [controls keyboardChanged:note hiding:YES];
        }];
        for (NSString *event in @[AVCaptureSessionDidStopRunningNotification, AVCaptureSessionWasInterruptedNotification,
                                  UIApplicationDidReceiveMemoryWarningNotification])
            [center addObserverForName:event object:nil queue:nil usingBlock:^(NSNotification *note) {
                if ([note.object isKindOfClass:AVCaptureSession.class])
                    [SLCamera() flushIfUsing:[(AVCaptureSession *)note.object inputs]
                                      outputs:[(AVCaptureSession *)note.object outputs]];
                else
                    [SLCamera() flush];
            }];
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground)
            [controls background];
        else
            [controls activeScene:nil];
    });
}

void SLShowControls(void) {
    SLShowControlsWithVisibility(SLBarVisibilityAlways);
}

void SLControlsConfigureForTesting(SLBarVisibility visibility, uint64_t graceNS) {
    SLShowControlsWithVisibility(visibility);
    [activeControls configureVisibility:visibility graceNS:graceNS];
}
