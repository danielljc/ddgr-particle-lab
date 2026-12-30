ifeq ($(strip $(DEVELOPER_DIR)),)
ifneq ($(wildcard /Library/Developer/CommandLineTools/usr/bin/clang++),)
export DEVELOPER_DIR := /Library/Developer/CommandLineTools
endif
endif

BUILD_DIR ?= build
CPPFLAGS += -Iinclude
CXXFLAGS += -std=c++20 -O2 -Wall -Wextra -Werror
ifeq ($(origin CXX),default)
CXX := /usr/bin/clang++
endif

.PHONY: check check-motion
check: check-motion

$(BUILD_DIR):
	mkdir -p "$@"

$(BUILD_DIR)/motion-test: tests/motion_test.cpp include/Motion.h | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) "$<" -o "$@"

check-motion: $(BUILD_DIR)/motion-test
	"$<"

METAL_FLAGS = -fobjc-arc -framework Foundation -framework Metal
SUPPORT = src/MetalSupport.mm
GPU_HEADERS = include/Dispatch1D.hpp include/MetalSupport.hpp

.PHONY: check-dispatch
check: check-dispatch

$(BUILD_DIR)/dispatch-test: tests/dispatch_test.mm $(SUPPORT) $(GPU_HEADERS) | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(METAL_FLAGS) "$<" $(SUPPORT) -o "$@"

check-dispatch: $(BUILD_DIR)/dispatch-test
	"$<" shaders/Transform.metal

SELECTOR = src/StableSelection.mm
GPU_HEADERS += include/StableSelection.hpp

.PHONY: check-selection
check: check-selection

$(BUILD_DIR)/selection-test: tests/selection_test.mm $(SUPPORT) $(SELECTOR) $(GPU_HEADERS) | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(METAL_FLAGS) "$<" $(SUPPORT) $(SELECTOR) -o "$@"

check-selection: $(BUILD_DIR)/selection-test
	"$<" shaders/Selection.metal
