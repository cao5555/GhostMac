// SPDX-License-Identifier: GPL-3.0-or-later
// macOS no-op FrameHint (matching upstream 6071077).
#pragma once
#include <cstdint>

class FrameHint {
 public:
  explicit FrameHint(void (*)(const char*, ...) = nullptr) {}
  void add_guest(int32_t, bool) {}
  void report(int64_t, int64_t, bool = true, bool = false) {}
};
