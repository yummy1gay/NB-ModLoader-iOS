TARGET := iphone:clang:latest:14.0
ARCHS := arm64
DEBUG ?= 0
FINALPACKAGE ?= 1

include $(THEOS)/makefiles/common.mk

NML_BUILD_INFO_DIR := $(THEOS_PROJECT_DIR)/.theos/obj/build-info
NML_BUILD_INFO_HEADER := $(NML_BUILD_INFO_DIR)/NMLBuildInfo.h

LIBRARY_NAME := NullsModLoader
NullsModLoader_FILES := $(wildcard sources/*.mm)
NullsModLoader_CFLAGS := -fobjc-arc -std=c++17 -Wall -Wextra -Wno-deprecated-declarations -fvisibility=hidden -fvisibility-inlines-hidden -O2 -I$(NML_BUILD_INFO_DIR) -I$(ISYSROOT)/usr/include/libxml2 -I$(THEOS_INCLUDE_PATH)/libxml2
NullsModLoader_FRAMEWORKS := Foundation UIKit CoreGraphics QuartzCore ImageIO UniformTypeIdentifiers Security WebKit
NullsModLoader_LIBRARIES := z xml2
NullsModLoader_LDFLAGS := -install_name @rpath/NullsModLoader.dylib -Wl,-dead_strip -Wl,-x

include $(THEOS_MAKE_PATH)/library.mk

before-all::
	@bash "$(THEOS_PROJECT_DIR)/build.sh" --emit-build-info "$(NML_BUILD_INFO_HEADER)"

before-NullsModLoader-all::
	@if [ ! -f "$(NML_BUILD_INFO_HEADER)" ]; then bash "$(THEOS_PROJECT_DIR)/build.sh" --emit-build-info "$(NML_BUILD_INFO_HEADER)"; fi

clean::
	@rm -rf "$(NML_BUILD_INFO_DIR)"