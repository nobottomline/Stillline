#import "Config.h"

NSString * const SLPrefsDomain = @"com.greatlove.stillline";
NSString * const SLPrefsSelectedAppsKey = @"SelectedApplications";
NSString * const SLPrefsBarModeKey = @"BarVisibilityMode";
NSString * const SLPrefsChangedNotification = @"com.greatlove.stillline/preferencesChanged";
NSString * const SLDefaultZoomBundleID = @"us.zoom.videomeetings";
static NSString * const FilterModeKey = @"StilllineBarMode";

BOOL SLIsAllowedFilterBundleID(NSString *bundleID) {
    if (![bundleID isKindOfClass:NSString.class] || !bundleID.length || bundleID.length > 255)
        return NO;
    BOOL dot = NO, separator = YES;
    for (NSUInteger i = 0; i < bundleID.length; ++i) {
        unichar c = [bundleID characterAtIndex:i];
        if (c == '.') {
            if (separator) return NO;
            dot = separator = YES;
        } else {
            if (!(('a' <= c && c <= 'z') || ('A' <= c && c <= 'Z') ||
                  ('0' <= c && c <= '9') || c == '-')) return NO;
            separator = NO;
        }
    }
    if (!dot || separator) return NO;
    NSString *lower = bundleID.lowercaseString;
    if ([lower isEqualToString:@"com.apple"] || [lower hasPrefix:@"com.apple."] ||
        [lower containsString:@".appex"]) return NO;
    for (NSString *part in [lower componentsSeparatedByString:@"."]) {
        if ([part isEqualToString:@"springboard"] || [part isEqualToString:@"preferences"] ||
            [part isEqualToString:@"system"] || [part hasSuffix:@"daemon"]) return NO;
    }
    return YES;
}

BOOL SLShouldInjectProcess(NSString *bundleID, NSString *bundlePath,
                           NSDictionary *infoDict, BOOL hasUIApplication) {
    if (!hasUIApplication || !SLIsAllowedFilterBundleID(bundleID) ||
        ![bundlePath isKindOfClass:NSString.class] || ![infoDict isKindOfClass:NSDictionary.class] ||
        infoDict[@"NSExtension"] || ![@"APPL" isEqual:infoDict[@"CFBundlePackageType"]]) return NO;
    NSString *path = bundlePath.lowercaseString;
    return [path hasSuffix:@".app"] && ![path containsString:@".appex/"] &&
           ![path hasPrefix:@"/system/library/"];
}

SLBarVisibility SLResolveBarVisibility(NSString *bundleID, SLBarModeSetting mode) {
    if (mode == SLBarModeAlways) return SLBarVisibilityAlways;
    if (mode == SLBarModeAuto) return SLBarVisibilityAuto;
    return [SLDefaultZoomBundleID isEqual:bundleID] ? SLBarVisibilityAlways : SLBarVisibilityAuto;
}

SLBarModeSetting SLParseBarModeSetting(id value) {
    if ([value isKindOfClass:NSNumber.class]) {
        if ([value isEqualToNumber:@(SLBarModeAlways)]) return SLBarModeAlways;
        if ([value isEqualToNumber:@(SLBarModeAuto)]) return SLBarModeAuto;
    } else if ([value isKindOfClass:NSString.class]) {
        NSString *name = [value lowercaseString];
        if ([name isEqualToString:@"always"]) return SLBarModeAlways;
        if ([name isEqualToString:@"auto"]) return SLBarModeAuto;
    }
    return SLBarModeSmart;
}

SLBarModeSetting SLResolveStoredBarMode(NSString *filterPlistPath, id (^fallback)(void)) {
    @try {
        if ([filterPlistPath isKindOfClass:NSString.class] && filterPlistPath.length) {
            NSData *data = [NSData dataWithContentsOfFile:filterPlistPath];
            SLBarModeSetting mode = SLBarModeSmart;
            if (SLValidateFilterPlistData(data, NULL, &mode)) return mode;
        }
        return SLParseBarModeSetting(fallback ? fallback() : nil);
    } @catch (NSException *exception) {
        return SLBarModeSmart;
    }
}

SLBarModeSetting SLLoadBarModeSetting(NSString *filterPlistPath) {
    return SLResolveStoredBarMode(filterPlistPath, ^id {
        return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)SLPrefsBarModeKey,
                                                           (__bridge CFStringRef)SLPrefsDomain));
    });
}

NSArray<NSString *> *SLSanitizeFilterBundleIDs(NSArray *raw) {
    if (![raw isKindOfClass:NSArray.class]) return @[];
    NSMutableSet *unique = [NSMutableSet set];
    for (id item in raw)
        if (SLIsAllowedFilterBundleID(item)) [unique addObject:item];
    return [unique.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

NSData *SLFilterPlistDataForBundles(NSArray *rawBundles, SLBarModeSetting barMode, NSError **error) {
    NSDictionary *plist = @{@"Filter": @{@"Bundles": SLSanitizeFilterBundleIDs(rawBundles)},
                            FilterModeKey: @(barMode)};
    return [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListXMLFormat_v1_0
                                                    options:0 error:error];
}

BOOL SLValidateFilterPlistData(NSData *data, NSArray<NSString *> **bundlesOut, SLBarModeSetting *barModeOut) {
    if (![data isKindOfClass:NSData.class]) return NO;
    id plist = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
                                                          format:NULL error:NULL];
    if (![plist isKindOfClass:NSDictionary.class] || ![plist[@"Filter"] isKindOfClass:NSDictionary.class])
        return NO;
    NSArray *bundles = plist[@"Filter"][@"Bundles"];
    if (![bundles isKindOfClass:NSArray.class] || SLSanitizeFilterBundleIDs(bundles).count != bundles.count)
        return NO;
    if (bundlesOut) *bundlesOut = bundles;
    if (barModeOut) *barModeOut = SLParseBarModeSetting(plist[FilterModeKey]);
    return YES;
}

static _Atomic(SLCaptureObserver) observer;
static atomic_bool edgeNotified;

void SLSetCaptureObserver(SLCaptureObserver callback) {
    atomic_store(&observer, callback);
}

void SLNotifyCaptureActivity(void) {
    atomic_store_explicit(&edgeNotified, true, memory_order_seq_cst);
    SLCaptureObserver callback = atomic_load(&observer);
    if (callback) callback();
}

void SLNotifyCaptureEdge(void) {
    if (!atomic_load_explicit(&edgeNotified, memory_order_seq_cst) &&
        !atomic_exchange_explicit(&edgeNotified, true, memory_order_seq_cst)) {
        SLCaptureObserver callback = atomic_load(&observer);
        if (callback) callback();
    }
}

void SLRearmCaptureEdge(void) {
    atomic_store_explicit(&edgeNotified, false, memory_order_seq_cst);
}
