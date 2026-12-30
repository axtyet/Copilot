#!/usr/bin/env python3
"""icon_compat.py - Copy an Icon Composer document so that the selected Xcode can compile it.

The app icons use a setting of Icon Composer 27, the location of the specular highlight.
actool of Xcode 26 refuses such a document ("Could not open"), so there the copy only says
that the highlight is on. With Xcode 27 or later the copy is identical.

Usage:
    python3 tools/icon_compat.py <source.icon> <copy.icon>
"""

from __future__ import annotations

import json
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path


def actool_major() -> int:
    out = subprocess.check_output(["xcrun", "actool", "--version", "--output-format", "xml1"])
    return int(plistlib.loads(out)["com.apple.actool.version"]["short-bundle-version"].split(".")[0])


def simplify(icon: dict) -> None:
    """Replace the settings that only Icon Composer 27 knows."""
    features = [f for f in icon.pop("features", []) if f != "specular-location"]
    if features:
        icon["features"] = features
    for group in icon.get("groups", []):
        if isinstance(group.get("specular"), str):
            group["specular"] = True


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    src, dst = Path(sys.argv[1]), Path(sys.argv[2])
    if dst.suffix != ".icon" or dst.resolve() == src.resolve():
        sys.exit(f"[icon_compat] not a usable target: {dst}")
    shutil.rmtree(dst, ignore_errors=True)
    shutil.copytree(src, dst)
    if actool_major() < 27:
        path = dst / "icon.json"
        icon = json.loads(path.read_text())
        simplify(icon)
        path.write_text(json.dumps(icon, indent=2) + "\n")


if __name__ == "__main__":
    main()
