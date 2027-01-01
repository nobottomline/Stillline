#import <Foundation/Foundation.h>
#include <stdatomic.h>

extern NSString * const SLPrefsDomain;              // @"com.greatlove.stillline"
extern NSString * const SLPrefsSelectedAppsKey;     // @"SelectedApplications"
extern NSString * const SLPrefsBarModeKey;          // @"BarVisibilityMode"
extern NSString * const SLPrefsChangedNotification; // @"com.greatlove.stillline/preferencesChanged"
extern NSString * const SLDefaultZoomBundleID;      // @"us.zoom.videomeetings"

typedef NS_ENUM(uint8_t, SLBarVisibility) {
    SLBarVisibilityAlways = 0,
    SLBarVisibilityAuto = 1,
};

typedef NS_ENUM(uint8_t, SLBarModeSetting) {
    SLBarModeSmart = 0,  // Always in Zoom, Auto in all other apps
    SLBarModeAlways = 1, // Always show in every selected app
    SLBarModeAuto = 2,   // Auto-show on capture in every selected app
};

BOOL SLIsAllowedFilterBundleID(NSString *bundleID);
BOOL SLShouldInjectProcess(NSString *bundleID,
                           NSString *bundlePath,
                           NSDictionary *infoDict,
                           BOOL hasUIApplication);
SLBarVisibility SLResolveBarVisibility(NSString *bundleID, SLBarModeSetting mode);
SLBarModeSetting SLParseBarModeSetting(id value);
SLBarModeSetting SLResolveStoredBarMode(NSString *filterPlistPath, id (^fallback)(void));
SLBarModeSetting SLLoadBarModeSetting(NSString *filterPlistPath);

NSArray<NSString *> *SLSanitizeFilterBundleIDs(NSArray *raw);
NSData *SLFilterPlistDataForBundles(NSArray *rawBundles, SLBarModeSetting barMode, NSError **error);
BOOL SLValidateFilterPlistData(NSData *data, NSArray<NSString *> **bundlesOut, SLBarModeSetting *barModeOut);

typedef void (*SLCaptureObserver)(void);
void SLSetCaptureObserver(SLCaptureObserver observer);
void SLNotifyCaptureActivity(void);
void SLNotifyCaptureEdge(void);
void SLRearmCaptureEdge(void);
