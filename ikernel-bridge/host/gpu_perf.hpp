// SPDX-License-Identifier: GPL-3.0-or-later
// macOS no-op GpuPerf (matching upstream 6071077).
#pragma once
#include "frame_hint.hpp"
#include <cstdint>

class GpuPerf {
 public:
  explicit GpuPerf(void (*)(const char*, ...) = nullptr) {}
  void init() {}
  void apply_placement(FrameHint* = nullptr) {}
  void place_thread(int32_t, const char*) {}
  void boost_tid(int32_t, int, bool) {}
  bool refresh_due(int64_t) { return false; }
};
