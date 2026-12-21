# Acceptance Criteria & Verification Checklist

## Hard Acceptance Gates (Verified on Mac mini M6 + Xiaomi Pad 7S Pro)

| # | Hard Criterion | Verified Result | Status |
|---|---|---|---|
| 1 | **Headless & Single Display**: Mac mini has zero VM windows; guest has exactly one `Built-in Display` | QEMU `-display none`; guest `Displays` shows single `Built-in Display` with Dynamic Island bezel | **PASS** |
| 2 | **Guest Identity (6 Fields)**: `MacBook Pro` / `14-inch PROLED XDR Display` / `Apple M5 Max` / ~`7.75 GB` (8 GB guest) / `C02MAC00IDRD` / `27.3 Beta (26C5047e)` | Verified via live tablet screenshot of About This Mac (`Mac17,11`) | **PASS** |
| 3 | **Visual Completeness & Latency**: Fullscreen 2K, Liquid Glass Dock + transparent MenuBar + Dynamic Island + 0 shader errors, glass-to-photon `<= 50 ms` | VideoToolbox HEVC encode `8.3–9.8 ms`, ~`15 ms` glass-to-photon, `0%` frame loss over USB-C TCP, `0` Metal shader errors in `gpu-host-daemon.log` | **PASS** |
| 4 | **Touch Display & Input**: Native `Touch Display` settings page, raw multitouch uplink, edge gesture exclusion, Android soft keyboard (`⌨`) | Native `Touch Display` settings verified; `TMTV` MT + `KMTV` HID keyboard verified end-to-end | **PASS** |
| 5 | **Operational Hygiene**: Manual start/stop scripts + Desktop shortcuts, logs persisted to `logs/`, Ollama warning, no `launchd` auto-start, original assets untouched | `scripts/start-ikernel-stack.sh`, `scripts/stop-ikernel-stack.sh`, Desktop `.command` shortcuts verified | **PASS** |

## Milestone Sign-Off Matrix

| Milestone | Scope | Verification Evidence | Status |
|---|---|---|---|
| **M0** | Repo scaffold, config schema, Swift `feeder`, Android `MacTouchKiosk`, lifecycle scripts | `bash -n scripts/*.sh`, `swift build -c release`, `android/build-apk.sh` | **DONE** |
| **M1** | Headless 8 GB VM + `ikernel-bridge` + dual NVDIMM + Apple M6 Metal `gpu-host`; verify About (6 fields), single Built-in Display, Touch Display, MenuBar + Liquid Glass | Live screenshots on Xiaomi Pad 7S Pro (`tablet-about-verify.png`, `tablet-displays-verify.png`, `tablet-touch-display.png`, `tablet-liquid-glass.png`) | **DONE** |
| **M2** | Zero-copy BGRA8 NVDIMM scanout -> `CVPixelBufferCreateWithBytes` -> VideoToolbox HEVC -> USB-C `adb reverse` TCP -> Android `MediaCodec` | `avg_enc=9.14–9.80 ms`, 41 ms connect-to-first-frame, 1620+ frames 0% drop | **DONE** |
| **M3** | Raw multitouch (`TMTV` -> `IDMT`), soft keyboard (`KMTV` -> `IDKY`), edge gesture exclusion, `calibrate-touch.sh` | Login password entry, Settings/Terminal touch interaction, calibration script ready | **DONE** |
| **M4** | Reconnect & instant IDR recovery, error reporting, final `README.md` + `docs/`, Mac Desktop `.command` shortcuts | `TcpStreamServer` instant cached-frame IDR on reconnect; docs & shortcuts finalized | **DONE** |
