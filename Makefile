TARGET_CODESIGN = codesign
TARGET_CODESIGN_FLAGS = -f -s - --timestamp=none -i com.greatlove.stillline
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless
ifeq ($(THEOS_PACKAGE_SCHEME),rootless)
TARGET = iphone:clang:15.6:15.0
export THEOS_OBJ_DIR_NAME = obj/rootless$(_THEOS_OBJ_DIR_EXTENSION)
export THEOS_STAGING_DIR_NAME = _rootless
else
TARGET = iphone:clang:14.5:14.0
endif

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = Stillline
Stillline_FILES = Sources/Injection.m Sources/Audio.m Sources/Video.m Sources/Controls.m
Stillline_CFLAGS = -fobjc-arc -fvisibility=hidden
Stillline_FRAMEWORKS = Foundation UIKit AudioToolbox AVFoundation CoreMedia CoreVideo Accelerate
include $(THEOS)/makefiles/tweak.mk

ifeq ($(THEOS_PACKAGE_SCHEME),rootless)
before-package::
	@sed 's/^Depends:.*/Depends: ellekit, firmware (>= 15.0)/' "$(THEOS_STAGING_DIR)/DEBIAN/control" > "$(THEOS_STAGING_DIR)/DEBIAN/control.tmp" && mv "$(THEOS_STAGING_DIR)/DEBIAN/control.tmp" "$(THEOS_STAGING_DIR)/DEBIAN/control"
endif
