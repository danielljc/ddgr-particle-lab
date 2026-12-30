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
SUPPORT = src/MetalSupport.mm src/Dispatch1D.mm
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

RENDERER = src/ParticleLab.mm $(SUPPORT) $(SELECTOR)
RENDER_HEADERS = include/ParticleLab.hpp include/Motion.h $(GPU_HEADERS)

.PHONY: check-particles
check: check-particles

$(BUILD_DIR)/particle-test: tests/particle_test.mm $(RENDERER) $(RENDER_HEADERS) | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(METAL_FLAGS) "$<" $(RENDERER) -o "$@"

check-particles: $(BUILD_DIR)/particle-test
	"$<" .

STREAM = src/FrameStream.mm src/FrameMailbox.cpp
STREAM_HEADERS = include/FrameStream.hpp include/FrameMailbox.hpp

.PHONY: check-mailbox check-stream
check: check-mailbox check-stream

$(BUILD_DIR)/mailbox-test: tests/mailbox_test.cpp src/FrameMailbox.cpp include/FrameMailbox.hpp | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) "$<" src/FrameMailbox.cpp -o "$@"

check-mailbox: $(BUILD_DIR)/mailbox-test
	"$<"

$(BUILD_DIR)/stream-test: tests/stream_test.mm $(STREAM) $(STREAM_HEADERS) $(RENDERER) $(RENDER_HEADERS) | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(METAL_FLAGS) "$<" $(STREAM) $(RENDERER) -o "$@"

check-stream: $(BUILD_DIR)/stream-test
	"$<" .

PLAYER = src/DeletionPlayer.mm $(STREAM) $(RENDERER)
PLAYER_HEADERS = include/DeletionPlayer.hpp $(STREAM_HEADERS) $(RENDER_HEADERS)

.PHONY: check-player
check: check-player

$(BUILD_DIR)/player-test: tests/player_test.mm $(PLAYER) $(PLAYER_HEADERS) | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(METAL_FLAGS) "$<" $(PLAYER) -o "$@"

check-player: $(BUILD_DIR)/player-test
	"$<" .

.PHONY: replay check-faults check-report
replay: $(BUILD_DIR)/particle-replay

$(BUILD_DIR)/particle-replay: benchmarks/replay.mm $(RENDERER) $(RENDER_HEADERS) | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(METAL_FLAGS) "$<" $(RENDERER) -o "$@"

check-faults: $(BUILD_DIR)/snapshot-test $(BUILD_DIR)/dispatch-test $(BUILD_DIR)/particle-test $(BUILD_DIR)/selection-test
	python3 -B tests/faults.py "$(BUILD_DIR)"

check-report:
	python3 -B tests/report_test.py

.PHONY: check-snapshot
check: check-snapshot

$(BUILD_DIR)/snapshot-test: tests/snapshot_test.mm $(RENDERER) $(RENDER_HEADERS) | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(METAL_FLAGS) "$<" $(RENDERER) -o "$@"

check-snapshot: $(BUILD_DIR)/snapshot-test
	"$<" .

.PHONY: check-quads
check: check-quads

$(BUILD_DIR)/quad-test: tests/quad_test.mm $(SUPPORT) $(SELECTOR) $(GPU_HEADERS) | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(METAL_FLAGS) "$<" $(SUPPORT) $(SELECTOR) -o "$@"

check-quads: $(BUILD_DIR)/quad-test
	"$<" shaders/Transform.metal shaders/Selection.metal

.PHONY: density
density: $(BUILD_DIR)/density

$(BUILD_DIR)/density: benchmarks/density.mm $(RENDERER) $(RENDER_HEADERS) | $(BUILD_DIR)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(METAL_FLAGS) "$<" $(RENDERER) -o "$@"
