#
#  DYMMars — 抖音「小火人」火星自动领取（iOS tweak）
#
#  Build:
#     make package FINALPACKAGE=1                       # rootful / default scheme
#     make package THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1
#     make package THEOS_PACKAGE_SCHEME=roothide FINALPACKAGE=1
#
#  The built dylib lives under .theos/obj/…/DYMMars.dylib after any build.
#

-include Makefile.local

TARGET := iphone:clang:latest:14.0
ARCHS := arm64 arm64e
INSTALL_TARGET_PROCESSES := Aweme

export DEBUG = 0
export THEOS_STRICT_LOGOS = 0
export ERROR_ON_WARNINGS = 0
export LOGOS_DEFAULT_GENERATOR = internal

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = DYMMars

DYMMars_FILES = \
	Tweak.xm \
	Sources/DYMMarsManager.m \
	Sources/DYMMarsNetwork.m \
	Sources/DYMMarsReflect.m \
	Sources/DYMMarsSettingsViewController.m

DYMMars_CFLAGS = -fobjc-arc -w
DYMMars_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/tweak.mk

clean::
	@rm -rf .theos packages obj

after-package::
	@echo "==> DYMMars built:"
	@ls -la packages 2>/dev/null || true
	@find .theos -name 'DYMMars.dylib' 2>/dev/null || true
