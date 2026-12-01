#!/usr/bin/env python3
"""Render the App Store screenshots for every store locale.

Copy for each locale: metadata/screenshots/strings/<locale>.json.
Layout: metadata/screenshots/slides.html (one grid in its :root).
App screens: metadata/screenshots/raw/<language>/01.png … 06.png, captured by
metadata/screenshots/capture.sh; a locale without its own captures uses its
base language (es-ES → es), then English.

Headless Chrome draws each slide at 1320 × 2868 (6.9"), the size App Store
Connect scales down for every smaller iPhone. The alpha channel is removed,
because App Store Connect rejects PNGs that have one. Each locale is also
checked for a caption that runs into the phone or out of its box, and a
contact sheet goes to out/<locale>/sheet.jpg for a look by eye.

Usage:
    scripts/screenshots.py               # every locale
    scripts/screenshots.py de-DE ja      # just these
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
HERE = ROOT / "metadata" / "screenshots"
STRINGS = HERE / "strings"
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
# DEVICE=ipad renders the iPad 13" set (2064 x 2752) from raw-ipad/ into out-ipad/.
IPAD = os.environ.get("DEVICE") == "ipad"
SUFFIX = "-ipad" if IPAD else ""
RAW = HERE / f"raw{SUFFIX}"
OUT = HERE / f"out{SUFFIX}"
WIDTH, HEIGHT = (2064, 2752) if IPAD else (1320, 2868)


def raw_language(locale: str) -> str:
    for candidate in (locale, locale.split("-")[0]):
        if (RAW / candidate).is_dir():
            return candidate
    return "en"


def bundle() -> list[str]:
    """slides.html is opened from disk, where fetch() is refused, so the copy
    goes in as a script."""
    table = {p.stem: json.loads(p.read_text()) for p in sorted(STRINGS.glob("*.json"))}
    (HERE / "strings.js").write_text("window.STRINGS = " + json.dumps(table, ensure_ascii=False) + ";\n")
    return list(table)


def chrome(*args: str) -> subprocess.CompletedProcess:
    # Chrome instances sharing one profile refuse to run side by side.
    with tempfile.TemporaryDirectory() as profile:
        return subprocess.run(
            [CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--no-first-run",
             f"--user-data-dir={profile}", "--force-device-scale-factor=1", "--allow-file-access-from-files",
             "--virtual-time-budget=15000", *args],
            capture_output=True, text=True, timeout=180,
        )


def url(locale: str, slide: int | None = None) -> str:
    query = f"?l={locale}&raw={raw_language(locale)}" + (f"&n={slide}" if slide else "") + ("&device=ipad" if IPAD else "")
    return (HERE / "slides.html").as_uri() + query


def check(locale: str) -> list[int]:
    """Slides whose caption overflows, as flagged by slides.html itself."""
    dom = chrome(f"--window-size={WIDTH},{HEIGHT}", "--dump-dom", url(locale) + "&check").stdout
    sections = re.findall(r'<section class="([^"]*)"', dom)
    if not sections:
        raise RuntimeError(f"{locale}: slides.html did not render")
    return [i + 1 for i, cls in enumerate(sections) if "overflow" in cls]


def render(locale: str, slide: int) -> Path:
    out = OUT / locale / f"{slide:02d}.png"
    out.parent.mkdir(parents=True, exist_ok=True)
    for _ in range(3):
        out.unlink(missing_ok=True)
        chrome(f"--window-size={WIDTH},{HEIGHT}", f"--screenshot={out}", url(locale, slide))
        if out.exists() and out.stat().st_size > 0:
            break
    else:
        raise RuntimeError(f"{locale} slide {slide} did not render")
    subprocess.run(["magick", str(out), "-background", "#121110", "-alpha", "remove", "-alpha", "off", str(out)], check=True)
    size = subprocess.run(["magick", "identify", "-format", "%w %h %A", str(out)], capture_output=True, text=True).stdout.split()
    if size[:2] != [str(WIDTH), str(HEIGHT)] or size[2].lower() not in ("false", "undefined"):
        raise RuntimeError(f"{out}: {size}")
    return out


def sheet(locale: str, slides: int) -> Path:
    files = [str(OUT / locale / f"{n:02d}.png") for n in range(1, slides + 1)]
    out = OUT / locale / "sheet.jpg"
    subprocess.run(["magick", *files, "-resize", "440x", "-bordercolor", "#000", "-border", "8", "+append", "-quality", "85", str(out)], check=True)
    return out


def main() -> int:
    every = bundle()
    wanted = sys.argv[1:] or every
    unknown = sorted(set(wanted) - set(every))
    if unknown:
        print(f"no strings for: {', '.join(unknown)}", file=sys.stderr)
        return 1

    counts = {loc: len(json.loads((STRINGS / f"{loc}.json").read_text())["slides"]) for loc in wanted}
    with ThreadPoolExecutor(max_workers=6) as pool:
        flagged = dict(zip(wanted, pool.map(check, wanted)))
        jobs = [(loc, n) for loc in wanted for n in range(1, counts[loc] + 1)]
        list(pool.map(lambda job: render(*job), jobs))
    failed = False
    for loc in wanted:
        print(f"{loc:6} {RAW.name}/{raw_language(loc):3} {sheet(loc, counts[loc]).relative_to(ROOT)}"
              + (f"  OVERFLOW on slides {flagged[loc]}" if flagged[loc] else ""))
        failed |= bool(flagged[loc])
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
