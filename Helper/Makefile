include $(THEOS)/makefiles/common.mk
# Recent Apple linkers have removed this legacy Theos option.
_THEOS_TARGET_LDFLAGS := $(subst -multiply_defined suppress,,$(_THEOS_TARGET_LDFLAGS))

TOOL_NAME = stillline-filter
stillline-filter_FILES = main.m ../Sources/Config.m
stillline-filter_INSTALL_PATH = /usr/libexec
stillline-filter_FRAMEWORKS = Foundation
stillline-filter_CFLAGS = -fobjc-arc -fvisibility=hidden
stillline-filter_CODESIGN_FLAGS = -f -s - --timestamp=none -i com.greatlove.stillline.filter

include $(THEOS_MAKE_PATH)/tool.mk
