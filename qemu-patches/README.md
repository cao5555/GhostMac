# QEMU Patches (`third_party/qemu`)

All modifications to official mainline QEMU (`third_party/qemu`, cloned from `https://gitlab.com/qemu-project/qemu.git`) are tracked here as versioned `.patch` files generated via `git format-patch`.

## Planned Patch Series

| Patch | Milestone | Target Area | Purpose | Status |
|---|---|---|---|---|
| `0001-vmapple-identity-and-dtb.patch` | M1 | `hw/vmapple/` | Guest hardware identity (`MacBook Pro` / `14-inch ProLED XDR` / `M5 Max` / `C02MAC00IDRD`) & Touch Display device tree properties | **待验证** (M1) |
| `0002-ui-shm-scanout-dcl.patch` | M2 | `ui/` | Headless `DisplayChangeListener` exporting single guest scanout to POSIX SHM + release signal for `feeder` | Planned (M2) |
| `0003-input-multitouch-unix-sock.patch` | M3 | `hw/vmapple/` or `ui/` | Raw multitouch slot injection over Unix domain socket (if QMP/D-Bus lacks MT slot support) | **待验证** (M3) |

## Workflow

```bash
# Export patches after committing in third_party/qemu
git -C third_party/qemu format-patch -o ../../qemu-patches origin/HEAD

# Re-apply cleanly onto a fresh clone
git -C third_party/qemu am ../../qemu-patches/*.patch
```
