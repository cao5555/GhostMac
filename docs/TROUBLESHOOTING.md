# Troubleshooting Guide

## 1. MenuBar Missing or Parked Off-Screen (`Y = -45`), or No Dynamic Island
- **Cause**: Legacy tablet FeatureFlag `/srv/mac-pro/root/Library/Preferences/FeatureFlags/Domain/MenuBar.plist` setting `MenuBarQFA = false` disables `com.apple.MenuBarAgent` on macOS 27.3.
- **Fix**: Ensure `MenuBar.plist` is not present in `/srv/mac-pro/root/Library/Preferences/FeatureFlags/Domain/` and restart `ikernel-linux-arm64`.

## 2. Dock Looks Flat/Frosted or MenuBar Is Opaque Instead of Liquid Glass
- **Cause**: Accessibility `reduceTransparency = True`, `EnhancedBackgroundContrastEnabled = 1`, `.GlobalPreferences` `SLSMenuBarUseBlurredAppearance = True`, or `FeatureFlags/Domain/IconServices.plist` (`EnhancedGlass = false`).
- **Fix**: Disable **Reduce Transparency** in `System Settings -> Accessibility -> Display` (or clear the keys in guest `Users/darwin/Library/Preferences/`) and remove `IconServices.plist` from `FeatureFlags/Domain/`.

## 3. Metal Shader Compilation Failures (`ERROR_INVALID_SHADER_NV` / `MTLCompilerService` XPC Interrupt)
- **Cause**: Unpatched `metal2vulkan` unrolls large Liquid Glass fragment loops (`fixed_frag_lph_cpf`) into multi-megabyte MSL with tens of thousands of `#pragma METAL fp math_mode(safe)` scopes.
- **Fix**: Ensure `ikernel-bridge/dist/lib/libreims_vgpu.dylib` is built from the patched `metal2vulkan` (`Unrolling::DontUnroll` on macOS) and clear `~/.cache/reims-vgpu-rt` and `~/.cache/reims-vgpu-pipeline-answers` before restarting `gpu-host`.

## 4. Tablet Shows Black Screen or Fails to Connect Over USB-C
- **Cause**: USB cable re-plugged without re-establishing `adb reverse tcp:19000 tcp:19000`.
- **Fix**: Re-run:
  ```bash
  ~/Library/Android/sdk/platform-tools/adb reverse tcp:19000 tcp:19000
  ```
  Then tap **MacTouch Kiosk** on the tablet; `mac-touch-feeder` automatically sends an instant cached IDR keyframe on reconnect.

## 5. Host Memory Pressure / Ollama Warning
- **Symptom**: `start-ikernel-stack.sh` prints `[WARNING] Ollama is currently running.`
- **Fix**: Quit Ollama (`pkill -x ollama`) before running the 8 GB guest VM on a 16 GB Mac mini.

## 6. Collecting Diagnostics
Run:
```bash
./scripts/collect-logs.sh
```
Logs are stored under `logs/` (`gpu-host-daemon.log`, `debian-vm-daemon.log`, `m2-feeder-live.log`, `ikernel-launchd-ssh.log`). No keys or credentials are written to logs.
