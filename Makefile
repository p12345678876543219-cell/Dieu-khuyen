TARGET := iphone:clang:latest:13.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CreeperWASDMenu
CreeperWASDMenu_FILES = Tweak.xm
CreeperWASDMenu_CFLAGS = -fobjc-arc
CreeperWASDMenu_FRAMEWORKS = UIKit Foundation CoreGraphics

include $(THEOS)/makefiles/tweak.mk
