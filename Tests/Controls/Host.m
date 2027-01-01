#import <UIKit/UIKit.h>
#import "Media.h"

// The harness never loads Zoom, hooks system functions or opens a capture session.

@interface SLCustomHitTestWindow : UIWindow
@end
@implementation SLCustomHitTestWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *root = self.rootViewController.view;
    if (!root) return nil;
    return [root hitTest:[self convertPoint:point toView:root] withEvent:event];
}
@end

@interface SLHostController : UIViewController
@end
@implementation SLHostController {
    NSInteger _taps;
    UIButton *_action;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.13 green:0.16 blue:0.21 alpha:1];
    _action = [UIButton buttonWithType:UIButtonTypeSystem];
    _action.frame = CGRectMake(24, 96, 140, 44);
    [_action setTitle:@"Host action" forState:UIControlStateNormal];
    _action.accessibilityLabel = @"Host action";
    _action.accessibilityValue = @"0";
    [_action addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_action];
}
- (void)tapped {
    _action.accessibilityValue = [NSString stringWithFormat:@"%ld", (long)++_taps];
}
@end

@interface SLTestScene : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation SLTestScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)options {
    BOOL customHitTest = [NSProcessInfo.processInfo.arguments containsObject:@"-swallowingWindow"];
    Class windowClass = customHitTest ? SLCustomHitTestWindow.class : UIWindow.class;
    self.window = [[windowClass alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [SLHostController new];
    [self.window makeKeyAndVisible];
}
@end

@interface SLTestApp : UIResponder <UIApplicationDelegate>
@end

@implementation SLTestApp
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    SLShowControls();
    return YES;
}

- (UISceneConfiguration *)application:(UIApplication *)application
        configurationForConnectingSceneSession:(UISceneSession *)session
        options:(UISceneConnectionOptions *)options {
    UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:nil sessionRole:session.role];
    config.delegateClass = SLTestScene.class;
    return config;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(SLTestApp.class));
    }
}
