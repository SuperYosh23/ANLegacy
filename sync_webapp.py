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
    print(f"==> building web app (mobile config) in {SOURCE}")
    try:
        result = subprocess.run(["npm", "run", "build:mobile"], cwd=str(SOURCE),
                                capture_output=True, text=True, timeout=600)
    except (OSError, subprocess.SubprocessError) as exc:
        print(f"build failed: {exc}")
        return False
    if result.returncode != 0:
        print(result.stdout[-2000:])
        print(result.stderr[-2000:])
        return False
    return True


def prune_unreferenced() -> None:
    """Delete bundle files the page does not reference.

    The mobile build produces an intermediate Vite bundle and then a lowered
    one, and only the lowered one is referenced by index.html. The intermediate
    is a couple of hundred kilobytes of source that would otherwise ship in
    every copy of the app.
    """
    index = DEST / "index.html"
    if not index.is_file():
        return
    html = index.read_text()
    assets = DEST / "assets"
    if not assets.is_dir():
        return
    removed = 0
    for path in assets.glob("*.js"):
        if path.name in html:
            continue
        path.unlink()
        removed += 1
    if removed:
        print(f"removed {removed} unreferenced bundle file(s)")


def fix_script_tag() -> None:
    """Turn the bundle's script tag into a classic one.

    The phone runs iOS 9, whose WebKit has no support for ES modules - Safari
    only gained them in iOS 10.3 - and a `type="module"` script there is
    silently ignored, leaving a blank page.

    The mobile build already emits the bundle as one classic IIFE with no
    import or export statements, so all that is needed is for the tag to stop
    claiming to be a module. Vite keeps writing `type="module"` regardless of
    the output format, so the tag is rewritten here.
    """
    index = DEST / "index.html"
    if not index.is_file():
        return
    text = index.read_text()
    before = text
    text = text.replace('<script type="module" crossorigin defer ',
                        '<script defer ')
    text = text.replace('<script type="module" defer ',
                        '<script defer ')
    text = text.replace('<script type="module" crossorigin ',
                        '<script defer ')
    text = text.replace('<script type="module" ',
                        '<script defer ')
    text = text.replace(' crossorigin src="./assets/', ' defer src="./assets/')
    if text != before:
        index.write_text(text)
        print("rewrote the bundle's script tag as a classic script")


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
    prune_unreferenced()
    fix_script_tag()

    if not (DEST / "index.html").is_file():
        print("FAIL: no web app bundle in Resources/webapp")
        return 1
    print("web app bundle OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
