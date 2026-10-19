#!/usr/bin/env python3
"""Copy the desktop web app's build into the iOS app's resources.

The modern themes are the desktop app's web UI, served from inside the phone
by LTWebServer. That only works if the bundle in Resources/webapp is the same
bundle the desktop app ships, so it is copied rather than forked - a fork would
drift and the two UIs would slowly stop matching.

The Audioninja checkout is expected at /home/superyosh23/Audioninja. When it is
not there, or the build fails, the copy already in Resources/ is used, so the
iOS build never depends on node being installed.

Run directly to refresh the copy, or with --build to also run the desktop
app's own build first.
"""

from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SOURCE = Path("/home/superyosh23/Audioninja")
DEST = HERE / "Resources" / "webapp"


def run_build() -> bool:
    if not (SOURCE / "package.json").is_file():
        print(f"no desktop checkout at {SOURCE}")
        return False
    if not shutil.which("npm"):
        print("npm not on PATH; keeping the bundled copy")
        return False
    print(f"==> building web app in {SOURCE}")
    try:
        result = subprocess.run(["npm", "run", "build"], cwd=str(SOURCE),
                                capture_output=True, text=True, timeout=600)
    except (OSError, subprocess.SubprocessError) as exc:
        print(f"build failed: {exc}")
        return False
    if result.returncode != 0:
        print(result.stdout[-2000:])
        print(result.stderr[-2000:])
        return False
    return True


def copy_dist() -> bool:
    dist = SOURCE / "dist"
    if not (dist / "index.html").is_file():
        print(f"no build output at {dist}")
        return False
    if DEST.exists():
        shutil.rmtree(DEST)
    shutil.copytree(dist, DEST)
    size = sum(f.stat().st_size for f in DEST.rglob("*") if f.is_file())
    print(f"copied web app -> {DEST} ({size // 1024} KB)")
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", action="store_true",
                        help="run the desktop app's build first")
    args = parser.parse_args()

    if args.build:
        run_build()
    copy_dist()

    if not (DEST / "index.html").is_file():
        print("FAIL: no web app bundle in Resources/webapp")
        return 1
    print("web app bundle OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
