include $(THEOS)/makefiles/common.mk
# Recent Apple linkers have removed this legacy Theos option.
_THEOS_TARGET_LDFLAGS := $(subst -multiply_defined suppress,,$(_THEOS_TARGET_LDFLAGS))

BUNDLE_NAME = StilllinePrefs
StilllinePrefs_FILES = SLPrefsRootListController.m ../Sources/Config.m
StilllinePrefs_INSTALL_PATH = /Library/PreferenceBundles
StilllinePrefs_FRAMEWORKS = UIKit Foundation
StilllinePrefs_PRIVATE_FRAMEWORKS = Preferences
StilllinePrefs_CFLAGS = -fobjc-arc -fvisibility=hidden
StilllinePrefs_CODESIGN_FLAGS = -f -s - --timestamp=none -i com.greatlove.stillline.prefs

include $(THEOS_MAKE_PATH)/bundle.mk

after-StilllinePrefs-stage::
	@install -d "$(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences"
	@install -m 0644 entry.plist "$(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences/Stillline.plist"
