TARGET := iphone:clang:latest:14.0
ARCHS := arm64
DEBUG ?= 0
FINALPACKAGE ?= 1

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME := NullsModLoader
NullsModLoader_FILES := $(wildcard sources/*.mm)
NullsModLoader_CFLAGS := -fobjc-arc -std=c++17 -Wall -Wextra -Wno-deprecated-declarations -fvisibility=hidden -fvisibility-inlines-hidden -O2 -I$(ISYSROOT)/usr/include/libxml2 -I$(THEOS_INCLUDE_PATH)/libxml2
NullsModLoader_FRAMEWORKS := Foundation UIKit CoreGraphics ImageIO UniformTypeIdentifiers Security WebKit
NullsModLoader_LIBRARIES := z xml2
NullsModLoader_LDFLAGS := -install_name @rpath/NullsModLoader.dylib -Wl,-dead_strip -Wl,-x

include $(THEOS_MAKE_PATH)/library.mk