TARGET := iphone:clang:latest:15.0
ARCHS = arm64

INSTALL_TARGET_PROCESSES = LiveContainer

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LCCrashCatcher

LCCrashCatcher_FILES = Tweak.x
LCCrashCatcher_CFLAGS = -fobjc-arc -Wall -Wno-unused-function
LCCrashCatcher_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += Prefs
include $(THEOS_MAKE_PATH)/aggregate.mk
