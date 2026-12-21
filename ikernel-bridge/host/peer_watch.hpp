// SPDX-License-Identifier: GPL-3.0-or-later
// macOS-compatible PeerWatcher (falls back cleanly to peer_gone(fd) polling).
#pragma once
#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>

class PeerWatcher {
 public:
  struct Watch {
    uint64_t id = 0;
    std::atomic<bool> gone{false};
    std::atomic<bool> fallback{true};
  };
  using OnGone = std::function<void(uint64_t)>;

  PeerWatcher() = default;
  ~PeerWatcher() { stop(); }
  PeerWatcher(const PeerWatcher&) = delete;
  PeerWatcher& operator=(const PeerWatcher&) = delete;

  bool start(OnGone) { return false; }
  void stop() {}
  std::shared_ptr<Watch> add(int) { return nullptr; }
  void remove(uint64_t, int) {}
};
