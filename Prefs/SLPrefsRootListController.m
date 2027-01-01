#import "SLPrefsRootListController.h"
#import "../Sources/Config.h"
#import <Preferences/PSSpecifier.h>
#include <errno.h>
#include <spawn.h>
#include <sys/wait.h>

static NSString * const AppListClass = @"ATLApplicationListMultiSelectionController";

static NSString *RootPrefix(NSString *path) {
    NSString *suffix = @"/Library/PreferenceBundles/StilllinePrefs.bundle";
    if (![path hasSuffix:suffix]) return nil;
    return [path substringToIndex:path.length - suffix.length];
}

static BOOL WriteFilter(NSString *prefix, NSArray<NSString *> *apps, SLBarModeSetting mode) {
    if (!prefix) return NO;
    NSString *helper NS_VALID_UNTIL_END_OF_SCOPE =
        [prefix stringByAppendingString:@"/usr/libexec/stillline-filter"];
    NSArray<NSString *> *pinnedApps NS_VALID_UNTIL_END_OF_SCOPE = [apps copy];
    char **args = calloc(pinnedApps.count + 5, sizeof(*args));
    if (!args) return NO;
    args[0] = (char *)helper.fileSystemRepresentation;
    args[1] = "--bar-mode";
    args[2] = mode == SLBarModeAlways ? "always" : mode == SLBarModeAuto ? "auto" : "smart";
    args[3] = "--";
    for (NSUInteger i = 0; i < pinnedApps.count; i++) args[i + 4] = (char *)pinnedApps[i].UTF8String;
    char *environment[] = {NULL};
    pid_t pid;
    int error = posix_spawn(&pid, args[0], NULL, NULL, args, environment);
    free(args);
    if (error) return NO;
    int status;
    pid_t result;
    do {
        result = waitpid(pid, &status, 0);
    } while (result < 0 && errno == EINTR);
    return result == pid && WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static id Preference(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                       (__bridge CFStringRef)SLPrefsDomain));
}

static BOOL SavePreferences(NSArray *apps, NSNumber *mode) {
    CFStringRef domain = (__bridge CFStringRef)SLPrefsDomain;
    CFPreferencesSetAppValue((__bridge CFStringRef)SLPrefsSelectedAppsKey, (__bridge CFArrayRef)apps, domain);
    CFPreferencesSetAppValue((__bridge CFStringRef)SLPrefsBarModeKey, (__bridge CFNumberRef)mode, domain);
    return CFPreferencesAppSynchronize(domain);
}

static UIView *SettingsHeader(NSBundle *bundle) {
    UIImage *image = [UIImage imageNamed:@"StilllineHeader" inBundle:bundle compatibleWithTraitCollection:nil]
                  ?: [UIImage imageNamed:@"StilllineIcon" inBundle:bundle compatibleWithTraitCollection:nil];
    UIImageView *icon = [[UIImageView alloc] initWithImage:image];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:64],
        [icon.heightAnchor constraintEqualToConstant:64],
    ]];

    UILabel *title = [UILabel new];
    title.text = @"Stillline";
    title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle2]
                  scaledFontForFont:[UIFont boldSystemFontOfSize:22]];
    title.textColor = UIColor.labelColor;
    title.accessibilityTraits |= UIAccessibilityTraitHeader;

    UILabel *subtitle = [UILabel new];
    subtitle.text = @"Local mic & camera effects";
    subtitle.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    subtitle.textColor = UIColor.secondaryLabelColor;
    for (UILabel *label in @[title, subtitle]) {
        label.adjustsFontForContentSizeCategory = YES;
        label.textAlignment = NSTextAlignmentCenter;
        label.numberOfLines = 0;
    }

    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[icon, title, subtitle]];
    header.axis = UILayoutConstraintAxisVertical;
    header.alignment = UIStackViewAlignmentCenter;
    header.spacing = 4;
    [header setCustomSpacing:10 afterView:icon];
    header.layoutMarginsRelativeArrangement = YES;
    header.layoutMargins = UIEdgeInsetsMake(20, 16, 4, 16);
    return header;
}

@implementation SLPrefsRootListController {
    UIView *_settingsHeader;
}

- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    if (![self respondsToSelector:@selector(table)]) return;
    UITableView *table = self.table;
    CGFloat width = CGRectGetWidth(table.bounds);
    if (width <= 0) return;

    // UITableView reads the header height from its frame, including after a split-view resize.
    if (!_settingsHeader) _settingsHeader = SettingsHeader([NSBundle bundleForClass:self.class]);
    CGSize size = [_settingsHeader systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                                withHorizontalFittingPriority:UILayoutPriorityRequired
                                      verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    size.width = width;
    size.height = ceil(size.height);
    if (table.tableHeaderView != _settingsHeader ||
        fabs(CGRectGetWidth(_settingsHeader.frame) - size.width) > 0.5 ||
        fabs(CGRectGetHeight(_settingsHeader.frame) - size.height) > 0.5) {
        _settingsHeader.frame = (CGRect){CGPointZero, size};
        table.tableHeaderView = _settingsHeader;
    }
}

- (NSString *)bundlePath {
    return [NSBundle bundleForClass:self.class].bundlePath;
}

- (BOOL)syncPreferencesFromActiveFilter {
    NSString *prefix = RootPrefix(self.bundlePath);
    if (!prefix) return NO;
    NSString *filterPath = [prefix stringByAppendingString:@"/Library/MobileSubstrate/DynamicLibraries/Stillline.plist"];
    NSData *data = [NSData dataWithContentsOfFile:filterPath];
    NSArray<NSString *> *activeApps = nil;
    SLBarModeSetting activeMode = SLBarModeSmart;
    if (!SLValidateFilterPlistData(data, &activeApps, &activeMode)) return NO;
    NSArray<NSString *> *canonicalApps = SLSanitizeFilterBundleIDs(activeApps);
    NSArray *storedApps = Preference(SLPrefsSelectedAppsKey);
    id storedMode = Preference(SLPrefsBarModeKey);
    if (![storedApps isKindOfClass:NSArray.class] ||
        ![storedApps isEqualToArray:canonicalApps] ||
        !storedMode || SLParseBarModeSetting(storedMode) != activeMode) {
        SavePreferences(canonicalApps, @(activeMode));
        return YES;
    }
    return NO;
}

- (NSMutableArray *)specifiers {
    if (!_specifiers) {
        [self syncPreferencesFromActiveFilter];
        // Preferences resolves detail classes as it parses the specifiers.
        NSString *parent = self.bundlePath.stringByDeletingLastPathComponent;
        NSString *altListPath = [parent stringByAppendingPathComponent:@"AltList.bundle"];
        [[NSBundle bundleWithPath:altListPath] load];
        if (!NSClassFromString(AppListClass)) {
            NSString *framework = [RootPrefix(self.bundlePath) stringByAppendingString:@"/Library/Frameworks/AltList.framework"];
            if (framework) [[NSBundle bundleWithPath:framework] load];
        }
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)showError:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Stillline" message:message
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    UIViewController *presenter = self.navigationController.visibleViewController ?: self;
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *item = [self specifierAtIndexPath:indexPath];
    if ([item.identifier isEqualToString:@"EnabledApps"] && !NSClassFromString(AppListClass)) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        [self showError:@"Install AltList from https://opa334.github.io/ and reopen Settings to choose apps."];
        return;
    }
    [super tableView:tableView didSelectRowAtIndexPath:indexPath];
}

- (NSArray *)selectedApps {
    return SLSanitizeFilterBundleIDs(Preference(SLPrefsSelectedAppsKey) ?: @[SLDefaultZoomBundleID]);
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if ([key isEqualToString:SLPrefsSelectedAppsKey]) return self.selectedApps;
    if ([key isEqualToString:SLPrefsBarModeKey]) return @(SLParseBarModeSetting(Preference(key)));
    return [super readPreferenceValue:specifier];
}

- (void)applyApps:(NSArray *)apps mode:(SLBarModeSetting)mode {
    id oldApps = Preference(SLPrefsSelectedAppsKey);
    id oldMode = Preference(SLPrefsBarModeKey);
    NSArray *clean = SLSanitizeFilterBundleIDs(apps);
    if (clean.count != [NSSet setWithArray:apps].count || !SavePreferences(clean, @(mode)) ||
        !WriteFilter(RootPrefix(self.bundlePath), clean, mode)) {
        SavePreferences(oldApps, oldMode);
        if (self.navigationController.topViewController &&
            self.navigationController.topViewController != self) {
            [self.navigationController popToViewController:self animated:NO];
        }
        [self reloadSpecifiers];
        [self showError:@"Couldn’t update Stillline. Reopen Settings and try again."];
        return;
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)SLPrefsChangedNotification, NULL, NULL, true);
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if ([key isEqualToString:SLPrefsSelectedAppsKey] && [value isKindOfClass:NSArray.class]) {
        [self applyApps:value mode:SLParseBarModeSetting(Preference(SLPrefsBarModeKey))];
    } else if ([key isEqualToString:SLPrefsBarModeKey]) {
        [self applyApps:self.selectedApps mode:SLParseBarModeSetting(value)];
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    if ([[self specifierAtIndexPath:indexPath].identifier isEqualToString:@"EnabledApps"]) {
        cell.detailTextLabel.text = @(self.selectedApps.count).stringValue;
    }
    return cell;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if ([self syncPreferencesFromActiveFilter])
        [self reloadSpecifiers];
    else if ([self respondsToSelector:@selector(table)])
        [self.table reloadData];
    else
        [self reloadSpecifierID:@"EnabledApps"];
}

- (void)resetToZoomOnly {
    [self applyApps:@[SLDefaultZoomBundleID] mode:SLBarModeSmart];
    [self reloadSpecifiers];
}

@end
