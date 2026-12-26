# Apple Silicon A12Z DTK (`ADP3,2` / macOS 11.0 Big Sur Beta 10) Progress

> [!WARNING]
> **Status: Not yet available (WIP)** — A12Z DTK support is **standalone/experimental only** and is **not yet integrated into `GhostMac.app` or `dist/bin/ikernel-linux-arm64`**. Do not expect a usable desktop yet.

## Target & Environment

| Item | Value |
|---|---|
| **Hardware Identity** | Apple Silicon Developer Transition Kit (`ADP3,2` / board `J273aAP` / `Apple A12Z Bionic`) |
| **Profile** | [`profiles/dtk-a12z-bigsur.toml`](../profiles/dtk-a12z-bigsur.toml) |
| **Guest OS** | macOS 11.0 Big Sur Beta 10, Build `20A5395g` (native `arm64e`, zero Rosetta 2) |
| **Kernel Patch Set** | [`ikernel-bridge/patches/0004-idroid-upstream-x86_64-rosetta.patch`](../ikernel-bridge/patches/0004-idroid-upstream-x86_64-rosetta.patch) |
| **Host Stack** | Debian 12 ARM64 HVF VM (`8 GB` RAM, `4G tmpfs` at `/srv/dtk_ram`) + native macOS `gpu-host` (1024 MiB GPU region / 256 MiB surface RAM) |

---

## Verified Milestones

1. **Full Native `arm64e` Boot to Live Login Screen**
   - Unmodified DTK `/sbin/launchd` + `WindowServer` + `loginwindow` + `securityd` + `opendirectoryd` + `trustd` + `SecurityAgent` render live Metal frames at `1280x720@30Hz` and `960x540@15Hz`.
2. **Interactive Password Entry (`IDKY`) & Keychain Seeding**
   - Discovered `iokit.cpp` `add_devices()` skips `Built-In=true` nodes on macOS, so `IDKK` is ignored while `IDKY` (`0x594b4449`, `Input::kKey`) routes directly to `GhostMacKeyboard`.
   - Seeded `/Library/Keychains/System.keychain` (`0:0 0644`), `/Users/darwin/Library/{Preferences,Caches}` & `/Users/darwin/Desktop` (`501:20`), and `.AppleSetupDone` (`0:0 0644`).
   - Replaced the `6016x6016` HEIC wallpaper with a lightweight 5 KB `1280x720` PNG (`DTK-BigSur-720p.png`) and removed `autoLoginUser` to avoid `tmpfs` spikes and `authorizationhost` issues.
3. **Authentication & Full `Aqua` User Session Bootstrap (115 Daemons)**
   - Verified `loginwindow` transitions past authentication (`USER_PROCESS: console`), enters `com.apple.xpc.launchd.user.domain.501.100005.Aqua` (loading `Dock.agent`, `SystemUIServer.agent`, `notificationcenterui.agent`, `AirPlayUIAgent`, etc.), and reaches **115 concurrent native `arm64e` daemons** (`NotificationCenter`, `secd`, `securityd_service`, `fontd`, `ManagedClient`, `cloudd`, `IMDPersistenceAgent`, `PerfPowerServices`, `WirelessRadioManagerd`).
   - After unblocking `/var/run/systemkeychaincheck.done`, the cursor changed from a spinning rainbow beachball back to the normal black macOS arrow pointer.

---

## Fixes Applied (in `0004-idroid-upstream-x86_64-rosetta.patch`)

| Component | Root Cause | Fix |
|---|---|---|
| **`kernel/bsd.cpp`** (`/usr/sbin/securityd` `SIGTRAP`) | `AuditMonitor::threadAction()` opens `/dev/auditsessions` and issues `ioctl(fd, 0x80045365)` (`'S'` group). Failing caused `Thread::runner()` to `delete` a stack-allocated `Thread` object (`sp + 0x60`). | Added virtual `/dev/auditsessions` device (blocking `pipe2` with write end kept open) and `'S'`/`'A'`-group ioctl stubs. `securityd` now runs with zero crashes. |
| **`kernel/bsd_misc.cpp`** (`loginwindow` `exit(229)`) | `-[LoginApp setAuditInfo]` calls `_au_get_state()` (`auditon(A_GETCOND=37, &cond, 4)`) expecting `AUC_NOAUDIT (2)`; `B_auditon` did not write `2`, causing `_au_user_mask("darwin")` to fail. | Return `int32_t cond = 2` (`AUC_NOAUDIT`) for `A_GETCOND (37)` and `A_OLDGETCOND (20)`. |
| **`kernel/iosurface.cpp`** (`classic_abi()` `st_use_count`) | On ARM64 Big Sur 11.0 (`classic_abi() == true`), `trap 0/1` used `std::atomic<uint64_t>*` at offset `0x14`, colliding with `st_attach_seed` at `0x18`. | Switched `trap 0/1` to runtime `if (classic_abi())` using `std::atomic<uint32_t>*` at `0x14`. |
| **`kernel/iosurface.cpp`** (`method 14/15` & `method 27`) | `method 14/15` (classic global use-count inc/dec) returned `kIOReturnUnsupported` (`0xe00002c7`); `method 27` (`SetBulkAttachments`) rejected Big Sur's `0x80`-byte struct (`have` `+0x68`, `changed` `+0x70`, `id` `+0x78`). | Implemented `case 14/15` forwarding to `trap(0/1)`; added `0x80`-byte Big Sur struct handling for `case 27`. |
| **`kernel/iokit.cpp`** (`IOMobileFramebufferShim` `selector 74` & diagnostics) | Big Sur calls `selector 74` (`SupportedFrameInfo`) with `scalar_out == 1`, missing the `scalar_out >= 2` guard. | Relaxed guard to `scalar_out >= 1` (writing `oscal[1]` only when `scalar_out >= 2`). Added `set_notification_port` and `async_method` diagnostic logging. |

### Post-Login Hang Resolved (Overlay Seed)
- **Symptom**: `loginwindow` main thread hung in `unix_stream_read_generic` right after `USER_PROCESS: console`, showing a rainbow beachball cursor and never launching `gui.501` / `Aqua`.
- **Root Cause**: `--only loginwindow --log missing,trap,enter,caller` traced `Security.framework` (`0x181f9e670`):
  1. `stat64("/var/run/systemkeychaincheck.done") = ENOENT`
  2. `connect("/var/run/systemkeychaincheck.socket") = 0`
  3. `read(fd, &b, 1)` — blocks forever waiting for `systemkeychaincheck`.
- **Workaround**: Creating `/private/var/run/systemkeychaincheck.done` (`0:0 0644`) immediately unblocked `loginwindow` and launched `com.apple.xpc.launchd.user.domain.501.100005.Aqua`.

---

## Remaining Blockers

1. **1:1 `IOSurface` / GPU Region Leak in `WindowServer` (Primary Blocker)**
   - Every `SwapEnd` creates a new full-size compositor `IOSurface` without releasing/recycling previous ones (e.g., ~252 `3.6 MB` surfaces at `1280x720@30Hz`; ~446 `2.0 MB` surfaces at `960x540@15Hz`).
   - Within ~26 seconds after entering `Aqua` at `960x540@15Hz`, `gpu-host` hits `context 1: no room for a block of 2080768 bytes` (`rt-imports-region-live-most 451`, `rt-texture-block-held-bytes-most 1056964608` ≈ `1008 MiB / 1024 MiB`), causing `WindowServer` to abort with `SIGTRAP` before painting `Dock` / `Finder` / `SystemUIServer`.
   - Note: `IOMobileFramebufferShim set_notification_port` only registered `type=3` (`kFrameInfoType`); zero `async_method` calls were observed.
   - `st_use_count` on leaked `.ikernel-shm/ios-*` state pages is `0`, confirming the surfaces are retained elsewhere (likely `IOSurfaceRoot` / `CoreDisplay` surface pool recycling or display swap completion signaling).
2. **`/private/var/run/systemkeychaincheck.done` Wiped on Boot**
   - `launchd` clears `/private/var/run` early during boot, so the file currently has to be recreated after boot (`t=15s`). Needs a clean virtual-file or delayed-init fix in `ikernel`.
3. **Other Non-Fatal Crashes Observed**
   - `corebrightnessd` hits `SIGTRAP` (`pc 0x18022c904`) on restart loop; `cloudd` and `accountsd` hit `SIGTRAP` under `Aqua` (likely missing iCloud/network/daemon stubs).

---

## Next Steps

1. Identify why DTK `WindowServer` / `CoreDisplay` does not recycle or release displayed swapchain `IOSurface`s (check `IOSurface` refcount/lookup/release calls and `IOMobileFramebufferShim` swap completion notification semantics).
2. Keep `/private/var/run/systemkeychaincheck.done` present across `launchd` boot cleanup inside `ikernel`.
3. Once `WindowServer` stays alive and renders live `Dock` + `Finder` + `SystemUIServer`, integrate the standalone DTK profile into `GhostMac.app` and update availability docs.
