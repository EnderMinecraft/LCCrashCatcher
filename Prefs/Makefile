TARGET := iphone:clang:latest:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = LCCrashCatcherPrefs

LCCrashCatcherPrefs_FILES = LCCCRootListController.m
LCCrashCatcherPrefs_FRAMEWORKS = UIKit Foundation
LCCrashCatcherPrefs_LDFLAGS = -Wl,-undefined,dynamic_lookup
LCCrashCatcherPrefs_INSTALL_PATH = /Library/PreferenceBundles
LCCrashCatcherPrefs_CFLAGS = -fobjc-arc -Wall

include $(THEOS_MAKE_PATH)/bundle.mk
