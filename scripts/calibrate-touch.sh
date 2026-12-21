#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG_FILE="${1:-$ROOT_DIR/config/local.toml}"

echo "[calibrate-touch] 4-corner touch calibration helper (M3 milestone)."
echo "  Target config: $CONFIG_FILE"
echo "  Usage in M3: tap TL (0,0), TR (1,0), BR (1,1), BL (0,1) on the Android Kiosk calibration screen."
echo "  Computed rotation_deg / scale_x / scale_y / offset_x / offset_y will be written to [touch]."
