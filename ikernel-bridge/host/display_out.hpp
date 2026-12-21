// SPDX-License-Identifier: GPL-3.0-or-later
// macOS headless DisplayOut replacement for upstream 6071077 gpu-host (zero host windows).
#pragma once

#include <reims_vgpu.h>
#include <chrono>
#include <cstdint>
#include <mutex>
#include <string>

inline int64_t display_clamp_period_ns(int64_t period_ns, uint64_t fallback_ns) {
  return period_ns > 0 ? period_ns : static_cast<int64_t>(fallback_ns);
}

class DisplayOut {
 public:
  struct Shown {
    uint64_t swap = 0;
    uint64_t glass_ns = 0;
    uint64_t lead_ns = 0;
    uint64_t budget = 0;
    uint64_t delivery = 0;
  };

  explicit DisplayOut(void (*say)(const char* fmt, ...)) : say_(say) {}

  bool start(uint32_t width, uint32_t height, const std::string& relay) {
    std::lock_guard<std::mutex> hold(lock_);
    width_ = width;
    height_ = height;
    relay_ = relay;
    started_ = true;
    if (say_) {
      say_("headless macOS DisplayOut (6071077) started (%ux%u, relay=%s)",
           width_, height_, relay_.c_str());
    }
    return true;
  }

  void* window() const { return nullptr; }
  uint32_t width() const { return width_; }
  uint32_t height() const { return height_; }
  uint64_t display_period_ns() const { return 16666667ULL; }  // 60 Hz default

  bool showing() {
    std::lock_guard<std::mutex> hold(lock_);
    return started_ && !hidden_;
  }

  bool wait_until_showing(std::chrono::milliseconds) { return showing(); }
  void note_presented(uint64_t = 0, uint64_t = 0) {
    std::lock_guard<std::mutex> hold(lock_);
    ++presented_;
    hidden_ = false;
  }
  void forget_presented(uint64_t) {}
  void note_drawn(uint64_t) {}
  int take_shown(Shown*, unsigned, uint64_t, unsigned) { return 0; }

  void hide() {
    std::lock_guard<std::mutex> hold(lock_);
    hidden_ = true;
  }

 private:
  void (*say_)(const char*, ...) = nullptr;
  std::mutex lock_;
  uint32_t width_ = 0;
  uint32_t height_ = 0;
  std::string relay_;
  bool started_ = false;
  bool hidden_ = false;
  uint64_t presented_ = 0;
};
