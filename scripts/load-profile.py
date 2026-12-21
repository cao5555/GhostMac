#!/usr/bin/env python3
"""
GhostMac Declarative Device-Tree Profile Loader.
Usage:
  ./scripts/load-profile.py --list
  eval "$(./scripts/load-profile.py --profile mbp14-touch --shell)"
  eval "$(./scripts/load-profile.py --profile profiles/custom.toml --shell)"
"""
import argparse
import os
import shlex
import sys

try:
    import tomllib  # Python 3.11+
except ImportError:
    tomllib = None


def parse_simple_toml(text: str) -> dict:
    """Minimal fallback TOML parser for Python 3.9/3.10."""
    root: dict = {}
    cur = root
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if line.startswith("[") and line.endswith("]"):
            sec = line[1:-1].strip()
            cur = root.setdefault(sec, {})
            continue
        if "=" in line:
            k, v = [p.strip() for p in line.split("=", 1)]
            if (v.startswith('"') and v.endswith('"')) or (v.startswith("'") and v.endswith("'")):
                cur[k] = v[1:-1]
            elif v.lower() in ("true", "false"):
                cur[k] = v.lower() == "true"
            else:
                try:
                    cur[k] = int(v)
                except ValueError:
                    cur[k] = v
    return root


def load_toml(path: str) -> dict:
    with open(path, "rb") as f:
        data = f.read()
    if tomllib is not None:
        return tomllib.loads(data.decode("utf-8"))
    return parse_simple_toml(data.decode("utf-8"))


def resolve_profile(profiles_dir: str, spec: str) -> str:
    if os.path.isfile(spec):
        return spec
    cand = os.path.join(profiles_dir, spec if spec.endswith(".toml") else f"{spec}.toml")
    if os.path.isfile(cand):
        return cand
    sys.stderr.write(f"[load-profile] ERROR: profile not found: {spec}\n")
    sys.exit(1)


def main() -> None:
    root_dir = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
    profiles_dir = os.path.join(root_dir, "profiles")

    ap = argparse.ArgumentParser(description="Load GhostMac device-tree profile")
    ap.add_argument("--list", action="store_true", help="List available profiles")
    ap.add_argument("--profile", default="mbp14-touch", help="Profile name or .toml path")
    ap.add_argument("--shell", action="store_true", help="Emit shell export statements")
    args = ap.parse_args()

    if args.list:
        print(f"{'PROFILE':<18} {'MODEL':<16} {'CPU':<14} {'DISPLAY':<16} DESCRIPTION")
        print("-" * 92)
        for fn in sorted(os.listdir(profiles_dir)):
            if not fn.endswith(".toml"):
                continue
            d = load_toml(os.path.join(profiles_dir, fn))
            ident = d.get("identity", {})
            disp = d.get("display", {})
            panel = f"{disp.get('width', 2560)}x{disp.get('height', 1708)}@{disp.get('ppi', 400)}"
            print(
                f"{d.get('name', fn[:-5]):<18} "
                f"{ident.get('model', ''):<16} "
                f"{ident.get('cpu_brand', ''):<14} "
                f"{panel:<16} "
                f"{d.get('description', '')}"
            )
        return

    path = resolve_profile(profiles_dir, args.profile)
    d = load_toml(path)
    ident = d.get("identity", {})
    disp = d.get("display", {})

    exports = {
        "PROFILE_NAME": str(d.get("name", os.path.splitext(os.path.basename(path))[0])),
        "PROFILE_MODEL": str(ident.get("model", "Mac17,11")),
        "PROFILE_CPU_BRAND": str(ident.get("cpu_brand", "Apple M5 Max")),
        "PROFILE_BOARD": str(ident.get("board", "J614AP")),
        "PROFILE_TARGET_TYPE": str(ident.get("target_type", "J614")),
        "PROFILE_HOSTNAME": str(ident.get("hostname", "Mac")),
        "PROFILE_SERIAL": str(ident.get("serial", "C02MAC00IDRD")),
        "PROFILE_PANEL_WIDTH": str(disp.get("width", 2560)),
        "PROFILE_PANEL_HEIGHT": str(disp.get("height", 1708)),
        "PROFILE_PANEL_PPI": str(disp.get("ppi", 400)),
        "PROFILE_REFRESH": str(disp.get("refresh_hz", 60)),
        "PROFILE_TOUCH_ROTATE": str(disp.get("touch_rotate", 0)),
        "PROFILE_DYNAMIC_ISLAND": str(disp.get("dynamic_island", "native")),
        "PROFILE_WINDOW_TITLE": str(disp.get("window_title", f"GhostMac ({ident.get('model', 'Mac17,11')})")),
    }

    if args.shell:
        for k, v in exports.items():
            print(f"export {k}={shlex.quote(v)}")
    else:
        for k, v in exports.items():
            print(f"{k}={v}")


if __name__ == "__main__":
    main()
