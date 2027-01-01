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
# Apple Clang 21+ signs Objective-C class_ro_t pointers on arm64e even for
# iOS 14.0 targets, which crashes iOS 14.0-14.4 libobjc. Keep class_ro_t
# unsigned on rootful (iOS 14.5+ libobjc checks objc_image_info bit 0x10).
export arm64e_CFLAGS = -fno-ptrauth-objc-class-ro
export THEOS_OBJ_DIR_NAME = obj/rootful$(_THEOS_OBJ_DIR_EXTENSION)
export THEOS_STAGING_DIR_NAME = _rootful
endif

# Use numeric root ownership even on Macs without fakeroot.
_THEOS_PLATFORM_DPKG_DEB = dpkg-deb
THEOS_PLATFORM_DEB_COMPRESSION_TYPE = xz
export TARGET ARCHS TARGET_CODESIGN TARGET_CODESIGN_FLAGS THEOS_PACKAGE_SCHEME
include $(THEOS)/makefiles/common.mk
# Recent Apple linkers have removed this legacy Theos option.
_THEOS_TARGET_LDFLAGS := $(subst -multiply_defined suppress,,$(_THEOS_TARGET_LDFLAGS))

TWEAK_NAME = Stillline
Stillline_FILES = Sources/Injection.m Sources/Audio.m Sources/Video.m Sources/Controls.m Sources/Config.m
Stillline_CFLAGS = -fobjc-arc -fvisibility=hidden
Stillline_FRAMEWORKS = Foundation UIKit AudioToolbox AVFoundation CoreMedia CoreVideo Accelerate
include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += Prefs Helper
include $(THEOS_MAKE_PATH)/aggregate.mk
_THEOS_PLATFORM_DPKG_DEB += --root-owner-group

# Theos applies the package prefix to the data archive after this hook.
# Convert resources before signing so the final packaging pass leaves them intact.
before-package::
	@plutil -convert binary1 "$(THEOS_STAGING_DIR)/Library/PreferenceBundles/StilllinePrefs.bundle/"*.plist
	@$(TARGET_CODESIGN) -f -s - --timestamp=none -i com.greatlove.stillline.prefs \
		"$(THEOS_STAGING_DIR)/Library/PreferenceBundles/StilllinePrefs.bundle"
	@rm -f "$(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/Stillline.plist"
	@chmod 4755 "$(THEOS_STAGING_DIR)/usr/libexec/stillline-filter"
	@set -e; for script in postinst postrm; do \
		dest="$(THEOS_STAGING_DIR)/DEBIAN/$$script"; \
		sed 's|__PREFIX__|$(THEOS_PACKAGE_INSTALL_PREFIX)|g' "layout/DEBIAN/$$script" > "$$dest"; \
		chmod 0755 "$$dest"; \
	done
ifeq ($(THEOS_PACKAGE_SCHEME),rootless)
	@cd "$(THEOS_STAGING_DIR)/DEBIAN" && \
		sed 's/^Depends: mobilesubstrate, firmware (>= 14.0)/Depends: ellekit, firmware (>= 15.0)/' control > control.tmp && \
		mv control.tmp control
endif
