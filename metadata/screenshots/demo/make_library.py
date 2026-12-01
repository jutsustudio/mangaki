#!/usr/bin/env python3
"""Build the demo library the App Store screenshots are captured from.

Every cover and page is drawn here from SVG shapes (skies, ridges, sea, a
city, silhouettes, screentone), so the screenshots show no third-party art.
Titles, authors and summaries are invented; see titles.json.

Output (git-ignored), under metadata/screenshots/demo/build/:
    library/<Series>/series.json, cover.jpg, 0001.cbz …   served by tanaki
    local/<id>/manifest.json, chapter-N/0001.jpg …        copied into the
                                                          app's Local files
Usage:
    metadata/screenshots/demo/make_library.py            # default language
    metadata/screenshots/demo/make_library.py --lang ru  # localized titles
"""

from __future__ import annotations

import argparse
import html
import json
import math
import random
import shutil
import subprocess
import tempfile
import zipfile
import zlib
from datetime import date, timedelta
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
BUILD = HERE / "build"
ART = BUILD / "art"  # rendered once, shared by every language
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

# ---------------------------------------------------------------- primitives


def seed_of(*parts: object) -> int:
    """A seed that stays the same between runs, unlike hash()."""
    return zlib.crc32(repr(parts).encode())



def gradient(gid: str, stops: list[str], vertical: bool = True) -> str:
    n = len(stops) - 1
    s = "".join(f'<stop offset="{i / n:.2f}" stop-color="{c}"/>' for i, c in enumerate(stops))
    xy = 'x1="0" y1="0" x2="0" y2="1"' if vertical else 'x1="0" y1="0" x2="1" y2="0"'
    return f'<linearGradient id="{gid}" {xy}>{s}</linearGradient>'


def ridge(r: random.Random, w: float, base: float, amp: float, color: str, step: float = 40) -> str:
    pts = [(-10, base)]
    x, y = -10, base - r.uniform(0, amp)
    while x < w + step:
        pts.append((x, y))
        x += r.uniform(step * 0.5, step * 1.4)
        y = min(base, max(base - amp, y + r.uniform(-amp * 0.45, amp * 0.45)))
    d = "M " + " L ".join(f"{px:.0f},{py:.0f}" for px, py in pts)
    return f'<path d="{d} L {w + 60},{base} L {w + 60},99999 L -10,99999 Z" fill="{color}"/>'


def peaks(r: random.Random, w: float, base: float, height: float, color: str, snow: str | None) -> str:
    out = []
    x = -80
    while x < w + 80:
        pw = r.uniform(180, 340)
        ph = height * r.uniform(0.6, 1.0)
        top = (x + pw / 2 + r.uniform(-30, 30), base - ph)
        out.append(f'<path d="M {x:.0f},{base} L {top[0]:.0f},{top[1]:.0f} L {x + pw:.0f},{base} Z" fill="{color}"/>')
        if snow:
            sx, sy = top
            out.append(
                f'<path d="M {sx - pw * 0.16:.0f},{sy + ph * 0.24:.0f} L {sx:.0f},{sy:.0f} '
                f'L {sx + pw * 0.16:.0f},{sy + ph * 0.24:.0f} L {sx + pw * 0.06:.0f},{sy + ph * 0.18:.0f} '
                f'L {sx - 2:.0f},{sy + ph * 0.28:.0f} L {sx - pw * 0.07:.0f},{sy + ph * 0.19:.0f} Z" fill="{snow}"/>'
            )
        x += pw * r.uniform(0.45, 0.8)
    return "".join(out)


def orb(cx: float, cy: float, rad: float, color: str, glow: str) -> str:
    return (
        f'<circle cx="{cx}" cy="{cy}" r="{rad * 2.6}" fill="{glow}" opacity="0.18"/>'
        f'<circle cx="{cx}" cy="{cy}" r="{rad * 1.6}" fill="{glow}" opacity="0.22"/>'
        f'<circle cx="{cx}" cy="{cy}" r="{rad}" fill="{color}"/>'
    )


def stars(r: random.Random, w: float, h: float, n: int, color: str = "#fff") -> str:
    return "".join(
        f'<circle cx="{r.uniform(0, w):.0f}" cy="{r.uniform(0, h):.0f}" r="{r.choice([1, 1, 1.5, 2, 2.6]):.1f}" '
        f'fill="{color}" opacity="{r.uniform(0.35, 1):.2f}"/>'
        for _ in range(n)
    )


def sea(r: random.Random, w: float, y: float, h: float, color: str, line: str) -> str:
    out = [f'<rect x="0" y="{y}" width="{w}" height="{h - y + 2000}" fill="{color}"/>']
    yy = y + 8
    gap = 10
    while yy < h + 200:
        for _ in range(int(w / 90)):
            x = r.uniform(0, w)
            ln = r.uniform(20, 90) * (1 + (yy - y) / 600)
            out.append(f'<rect x="{x:.0f}" y="{yy:.0f}" width="{ln:.0f}" height="{2 + (yy - y) / 220:.1f}" fill="{line}" opacity="{r.uniform(0.2, 0.6):.2f}"/>')
        gap *= 1.18
        yy += gap
    return "".join(out)


def skyline(r: random.Random, w: float, base: float, color: str, window: str, tall: float) -> str:
    out = []
    x = -20
    while x < w + 20:
        bw = r.uniform(50, 130)
        bh = r.uniform(tall * 0.35, tall)
        out.append(f'<rect x="{x:.0f}" y="{base - bh:.0f}" width="{bw:.0f}" height="{bh + 3000:.0f}" fill="{color}"/>')
        if r.random() < 0.3:
            out.append(f'<rect x="{x + bw / 2 - 2:.0f}" y="{base - bh - 40:.0f}" width="4" height="40" fill="{color}"/>')
        for wy in range(int(base - bh + 14), int(base), 22):
            for wx in range(int(x + 10), int(x + bw - 14), 18):
                if r.random() < 0.32:
                    out.append(f'<rect x="{wx}" y="{wy}" width="8" height="11" fill="{window}" opacity="{r.uniform(0.5, 1):.2f}"/>')
        x += bw + r.uniform(-8, 10)
    return "".join(out)


def pines(r: random.Random, w: float, base: float, color: str, size: float) -> str:
    out = []
    x = -20
    while x < w + 20:
        s = size * r.uniform(0.6, 1.3)
        tiers = "".join(
            f'<path d="M {x - s * 0.36 * (1 - k * 0.22):.0f},{base - s * k * 0.28:.0f} L {x:.0f},{base - s * (0.5 + k * 0.28):.0f} '
            f'L {x + s * 0.36 * (1 - k * 0.22):.0f},{base - s * k * 0.28:.0f} Z" fill="{color}"/>'
            for k in range(3)
        )
        out.append(tiers + f'<rect x="{x - 3:.0f}" y="{base - 6:.0f}" width="6" height="400" fill="{color}"/>')
        x += s * r.uniform(0.35, 0.6)
    return "".join(out)


def clouds(r: random.Random, w: float, y: float, color: str, n: int, opacity: float = 0.8) -> str:
    out = []
    for _ in range(n):
        cx, cy = r.uniform(-50, w + 50), y + r.uniform(-60, 60)
        for k in range(5):
            out.append(
                f'<ellipse cx="{cx + (k - 2) * 38 + r.uniform(-10, 10):.0f}" cy="{cy - (2 - abs(k - 2)) * 16:.0f}" '
                f'rx="{r.uniform(46, 70):.0f}" ry="{r.uniform(24, 36):.0f}" fill="{color}" opacity="{opacity}"/>'
            )
    return "".join(out)


def rain(r: random.Random, w: float, h: float, color: str, n: int = 160) -> str:
    out = []
    for _ in range(n):
        x, y = r.uniform(0, w + 100), r.uniform(-50, h)
        ln = r.uniform(30, 80)
        out.append(f'<line x1="{x:.0f}" y1="{y:.0f}" x2="{x - ln * 0.25:.0f}" y2="{y + ln:.0f}" stroke="{color}" stroke-width="1.6" opacity="{r.uniform(0.2, 0.6):.2f}"/>')
    return "".join(out)


def speed_lines(r: random.Random, cx: float, cy: float, w: float, h: float, color: str, n: int = 90) -> str:
    out = []
    R = math.hypot(w, h)
    for i in range(n):
        a = i / n * math.tau + r.uniform(-0.02, 0.02)
        r0 = r.uniform(0.28, 0.5) * min(w, h)
        spread = r.uniform(0.004, 0.014)
        p1 = (cx + math.cos(a - spread) * R, cy + math.sin(a - spread) * R)
        p2 = (cx + math.cos(a + spread) * R, cy + math.sin(a + spread) * R)
        p0 = (cx + math.cos(a) * r0, cy + math.sin(a) * r0)
        out.append(f'<path d="M {p0[0]:.0f},{p0[1]:.0f} L {p1[0]:.0f},{p1[1]:.0f} L {p2[0]:.0f},{p2[1]:.0f} Z" fill="{color}"/>')
    return "".join(out)


def birds(r: random.Random, x: float, y: float, n: int, color: str, s: float = 1) -> str:
    out = []
    for _ in range(n):
        bx, by, k = x + r.uniform(-140, 140) * s, y + r.uniform(-70, 70) * s, r.uniform(0.6, 1.3) * s
        out.append(f'<path d="M {bx - 14 * k:.0f},{by - 4 * k:.0f} Q {bx - 6 * k:.0f},{by - 8 * k:.0f} {bx:.0f},{by:.0f} Q {bx + 6 * k:.0f},{by - 8 * k:.0f} {bx + 14 * k:.0f},{by - 4 * k:.0f}" stroke="{color}" stroke-width="{2.4 * k:.1f}" fill="none"/>')
    return "".join(out)


# Silhouettes, drawn around their own origin and placed with a transform.

def figure(x: float, y: float, s: float, color: str, scarf: str | None = None, flip: bool = False) -> str:
    sx = -s if flip else s
    body = ("M -3,-84 L 3,-84 L 11,-80 L 14,-55 L 17,-30 L 6,-30 L 5,0 L 1,0 L 0,-28 L -1,0 L -5,0 "
            "L -6,-30 L -17,-30 L -14,-55 L -11,-80 Z")
    sc = scarf or color
    return (
        f'<g transform="translate({x:.0f},{y:.0f}) scale({sx:.2f},{s:.2f})">'
        f'<path d="M 4,-84 C 18,-88 30,-80 46,-86 C 38,-77 24,-78 9,-78 Z" fill="{sc}"/>'
        f'<path d="{body}" fill="{color}"/><circle cx="0" cy="-93" r="8" fill="{color}"/>'
        f'<path d="M -9,-95 L 0,-104 L 9,-95 Z" fill="{color}"/></g>'
    )


def koi(x: float, y: float, s: float, angle: float, color: str, spot: str) -> str:
    return (
        f'<g transform="translate({x:.0f},{y:.0f}) rotate({angle:.0f}) scale({s:.2f})">'
        f'<path d="M -45,0 L -80,-22 C -70,-6 -70,6 -80,22 Z" fill="{color}" opacity="0.85"/>'
        f'<path d="M 2,10 L -10,30 L 12,14 Z M 2,-11 L -12,-30 L 10,-15 Z" fill="{color}" opacity="0.85"/>'
        f'<path d="M -50,0 C -30,-19 20,-21 46,-5 C 52,0 52,3 46,6 C 20,21 -30,17 -50,0 Z" fill="{color}"/>'
        f'<circle cx="18" cy="-6" r="7" fill="{spot}"/><circle cx="-8" cy="3" r="9" fill="{spot}"/>'
        f'<circle cx="-30" cy="-2" r="5" fill="{spot}"/><circle cx="36" cy="-3" r="2.2" fill="#111"/></g>'
    )


def whale(x: float, y: float, s: float, color: str, belly: str) -> str:
    return (
        f'<g transform="translate({x:.0f},{y:.0f}) scale({s:.2f})">'
        f'<path d="M -95,0 C -120,-10 -135,-35 -142,-44 C -126,-22 -120,-6 -100,5 Z" fill="{color}"/>'
        f'<path d="M -95,2 C -120,6 -140,22 -150,32 C -128,26 -114,16 -100,8 Z" fill="{color}"/>'
        f'<path d="M -100,0 C -80,-42 40,-52 92,-10 C 106,2 96,20 70,26 C 20,40 -60,32 -100,0 Z" fill="{color}"/>'
        f'<path d="M -60,22 C -20,34 30,32 70,24 C 40,38 -20,40 -60,22 Z" fill="{belly}"/>'
        f'<path d="M 18,26 C 8,50 -12,62 -28,64 C -12,46 -2,36 4,26 Z" fill="{color}"/>'
        f'<circle cx="66" cy="2" r="3.4" fill="{belly}"/></g>'
    )


def fox(x: float, y: float, s: float, color: str) -> str:
    return (
        f'<g transform="translate({x:.0f},{y:.0f}) scale({s:.2f})">'
        f'<path d="M 14,0 C 36,-2 44,-20 32,-34 C 34,-16 26,-7 11,-7 Z" fill="{color}"/>'
        f'<path d="M -15,0 C -18,-20 -12,-35 -4,-42 L -8,-60 L 1,-49 L 6,-49 L 13,-60 L 10,-42 '
        f'C 16,-36 17,-30 12,-26 C 14,-15 16,-5 15,0 Z" fill="{color}"/></g>'
    )


def lantern(x: float, y: float, s: float, glow: str, frame: str) -> str:
    return (
        f'<g transform="translate({x:.0f},{y:.0f}) scale({s:.2f})">'
        f'<circle cx="0" cy="0" r="70" fill="{glow}" opacity="0.15"/><circle cx="0" cy="0" r="40" fill="{glow}" opacity="0.25"/>'
        f'<line x1="0" y1="-60" x2="0" y2="-26" stroke="{frame}" stroke-width="3"/>'
        f'<rect x="-14" y="-26" width="28" height="6" fill="{frame}"/>'
        f'<rect x="-17" y="-20" width="34" height="40" rx="12" fill="{glow}"/>'
        f'<rect x="-14" y="20" width="28" height="6" fill="{frame}"/></g>'
    )


def tram(x: float, y: float, s: float, color: str, light: str) -> str:
    win = "".join(f'<rect x="{-110 + i * 44}" y="-58" width="32" height="26" rx="4" fill="{light}"/>' for i in range(5))
    return (
        f'<g transform="translate({x:.0f},{y:.0f}) scale({s:.2f})">'
        f'<line x1="-40" y1="-80" x2="0" y2="-120" stroke="{color}" stroke-width="3"/>'
        f'<line x1="-400" y1="-120" x2="600" y2="-120" stroke="{color}" stroke-width="2"/>'
        f'<rect x="-130" y="-80" width="260" height="76" rx="16" fill="{color}"/>{win}'
        f'<circle cx="122" cy="-20" r="7" fill="{light}"/><ellipse cx="200" cy="-18" rx="80" ry="14" fill="{light}" opacity="0.25"/></g>'
    )


def blade(x: float, y: float, s: float, angle: float, color: str) -> str:
    return (
        f'<g transform="translate({x:.0f},{y:.0f}) rotate({angle:.0f}) scale({s:.2f})">'
        f'<path d="M 0,-200 C 10,-120 10,-40 7,0 L -7,0 C -6,-60 -4,-140 0,-200 Z" fill="{color}"/>'
        f'<rect x="-22" y="0" width="44" height="7" rx="3" fill="{color}"/>'
        f'<rect x="-5" y="7" width="10" height="60" rx="3" fill="{color}"/></g>'
    )


def flower(x: float, y: float, s: float, petal: str, core: str) -> str:
    p = "".join(f'<ellipse cx="0" cy="-16" rx="9" ry="17" fill="{petal}" transform="rotate({k * 72})"/>' for k in range(5))
    return f'<g transform="translate({x:.0f},{y:.0f}) scale({s:.2f})">{p}<circle r="7" fill="{core}"/></g>'


def school(x: float, base: float, s: float, color: str, light: str) -> str:
    win = "".join(
        f'<rect x="{-150 + c * 38}" y="{-110 + rr * 36}" width="20" height="20" fill="{light}" opacity="{0.4 + (c * 7 + rr * 3) % 5 / 8:.2f}"/>'
        for c in range(8) for rr in range(3)
    )
    return (
        f'<g transform="translate({x:.0f},{base:.0f}) scale({s:.2f})">'
        f'<rect x="-170" y="-130" width="340" height="130" fill="{color}"/>'
        f'<rect x="-30" y="-200" width="60" height="80" fill="{color}"/><circle cx="0" cy="-170" r="18" fill="{light}"/>'
        f'{win}</g>'
    )


def dunes(r: random.Random, w: float, base: float, colors: list[str]) -> str:
    out = []
    for i, c in enumerate(colors):
        y0 = base + i * 70
        a = r.uniform(30, 70)
        out.append(
            f'<path d="M -20,{y0 + 40} C {w * 0.25:.0f},{y0 - a:.0f} {w * 0.55:.0f},{y0 + a:.0f} {w + 20},{y0 - 10} '
            f'L {w + 20},99999 L -20,99999 Z" fill="{c}"/>'
        )
    return "".join(out)


def tone(gid: str, color: str, size: float = 9, rad: float = 2.6) -> str:
    """Screentone dot pattern."""
    return (
        f'<pattern id="{gid}" width="{size}" height="{size}" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">'
        f'<circle cx="{size / 2}" cy="{size / 2}" r="{rad}" fill="{color}"/></pattern>'
    )


# -------------------------------------------------------------------- worlds
# Each title's world is one scene, drawn in its own width × height, so a cover,
# a full page and a close-up panel all show the same place.


def world(t: dict, w: float, h: float, seed: int) -> str:
    r = random.Random(seed)
    p = t["palette"]
    m = t["motif"]
    defs = [gradient("sky", p["sky"])]
    body: list[str] = [f'<rect width="{w}" height="{h}" fill="url(#sky)"/>']
    hz = h * r.uniform(0.58, 0.7)

    if m == "neon":
        body += [stars(r, w, h * 0.5, 60), orb(w * 0.7, h * 0.2, w * 0.13, p["orb"], p["glow"])]
        body += [skyline(r, w, h * 0.9, p["far"], p["glow"], h * 0.55), skyline(r, w, h * 1.02, p["near"], p["accent"], h * 0.4)]
        for _ in range(3):
            body.append(koi(r.uniform(w * 0.15, w * 0.85), r.uniform(h * 0.15, h * 0.55), w / 260 * r.uniform(0.7, 1.4), r.uniform(-40, 30), p["accent"], p["orb"]))
        body.append(f'<rect x="0" y="{h * 0.9:.0f}" width="{w}" height="{h}" fill="{p["near"]}"/>')
        body.append(f'<rect x="0" y="{h * 0.9:.0f}" width="{w}" height="6" fill="{p["accent"]}" opacity="0.7"/>')
        body.append(f'<circle cx="{w * 0.32:.0f}" cy="{h * 0.85:.0f}" r="{w * 0.2:.0f}" fill="{p["glow"]}" opacity="0.18"/>')
        body.append(f'<circle cx="{w * 0.32:.0f}" cy="{h * 0.85:.0f}" r="{w * 0.12:.0f}" fill="{p["glow"]}" opacity="0.28"/>')
        body.append(figure(w * 0.32, h * 0.9, w / 360, p["near"], p["accent"]))
        body.append(rain(r, w, h, p["glow"], 80))
    elif m == "sea":
        body += [orb(w * 0.5, hz - w * 0.05, w * 0.16, p["orb"], p["glow"]), clouds(r, w, h * 0.25, p["glow"], 3, 0.35)]
        body += [sea(r, w, hz, h, p["far"], p["glow"]), ridge(r, w, h * 0.92, h * 0.22, p["near"], 30)]
        body += [birds(r, w * 0.35, h * 0.3, 7, p["near"], w / 700), figure(w * 0.72, h * 0.84, w / 420, p["near"], p["accent"])]
    elif m == "forest":
        body += [stars(r, w, h * 0.6, 80), orb(w * 0.28, h * 0.18, w * 0.08, p["orb"], p["glow"])]
        body += [pines(r, w, h * 0.72, p["far"], h * 0.32), pines(r, w, h * 0.95, p["near"], h * 0.45)]
        for _ in range(26):
            body.append(f'<circle cx="{r.uniform(0, w):.0f}" cy="{r.uniform(h * 0.4, h):.0f}" r="{r.uniform(2, 4.5):.1f}" fill="{p["glow"]}" opacity="{r.uniform(0.5, 1):.2f}"/>')
        body += [lantern(w * 0.56, h * 0.7, w / 300, p["accent"], p["near"]), figure(w * 0.42, h * 0.9, w / 330, p["near"])]
    elif m == "stars":
        body += [stars(r, w, h * 0.8, 180)]
        for _ in range(5):
            x0, y0 = r.uniform(0, w), r.uniform(0, h * 0.45)
            ln = r.uniform(90, 220) * w / 700
            body.append(f'<line x1="{x0:.0f}" y1="{y0:.0f}" x2="{x0 - ln:.0f}" y2="{y0 + ln * 0.55:.0f}" stroke="{p["glow"]}" stroke-width="3" stroke-linecap="round" opacity="0.9"/>')
        body += [ridge(r, w, h * 0.82, h * 0.1, p["far"], 70), school(w * 0.5, h * 0.84, w / 520, p["near"], p["accent"])]
        body += [ridge(r, w, h * 1.0, h * 0.12, p["near"], 50), figure(w * 0.2, h * 0.97, w / 380, p["near"], p["accent"]), figure(w * 0.3, h * 0.98, w / 420, p["near"], flip=True)]
    elif m == "autumn":
        body += [orb(w * 0.66, h * 0.24, w * 0.12, p["orb"], p["glow"]), peaks(r, w, hz, h * 0.3, p["far"], None)]
        body += [ridge(r, w, h * 0.85, h * 0.1, p["mid"], 40), pines(r, w, h * 0.9, p["accent"], h * 0.16)]
        body += [ridge(r, w, h * 1.02, h * 0.08, p["near"], 60), fox(w * 0.3, h * 0.94, w / 260, p["near"])]
        for _ in range(30):
            body.append(f'<ellipse cx="{r.uniform(0, w):.0f}" cy="{r.uniform(0, h):.0f}" rx="5" ry="2.6" fill="{p["accent"]}" transform="rotate({r.uniform(0, 180):.0f})" opacity="0.8"/>')
    elif m == "rain":
        body += [skyline(r, w, h * 0.78, p["far"], p["glow"], h * 0.5), tram(w * 0.5, h * 0.86, w / 420, p["near"], p["orb"])]
        body += [f'<rect x="0" y="{h * 0.86:.0f}" width="{w}" height="{h}" fill="{p["near"]}"/>', rain(r, w, h, p["glow"], 220)]
        body.append(figure(w * 0.15, h * 0.97, w / 360, p["near"]))
    elif m == "snow":
        body += [orb(w * 0.75, h * 0.16, w * 0.06, p["orb"], p["glow"]), peaks(r, w, hz, h * 0.42, p["far"], p["orb"])]
        body += [peaks(r, w, h * 0.92, h * 0.28, p["mid"], p["orb"]), ridge(r, w, h * 1.02, h * 0.07, p["near"], 50)]
        body.append(figure(w * 0.62, h * 0.96, w / 400, p["accent"], p["accent"]))
        for _ in range(140):
            body.append(f'<circle cx="{r.uniform(0, w):.0f}" cy="{r.uniform(0, h):.0f}" r="{r.uniform(1, 3):.1f}" fill="#fff" opacity="{r.uniform(0.3, 0.9):.2f}"/>')
    elif m == "sky":
        body += [orb(w * 0.22, h * 0.2, w * 0.09, p["orb"], p["glow"]), clouds(r, w, h * 0.72, p["glow"], 6, 0.9)]
        body += [whale(w * 0.56, h * 0.42, w / 330, p["near"], p["orb"]), clouds(r, w, h * 0.92, "#ffffff", 7, 0.95)]
        body.append(birds(r, w * 0.2, h * 0.55, 5, p["near"], w / 800))
    elif m == "blade":
        body += [orb(w * 0.5, h * 0.36, w * 0.3, p["orb"], p["glow"]), speed_lines(r, w * 0.5, h * 0.36, w, h, p["near"], 70)]
        body += [ridge(r, w, h * 0.95, h * 0.1, p["near"], 50), blade(w * 0.5, h * 0.75, w / 260, -18, p["accent"])]
        body.append(figure(w * 0.5, h * 0.97, w / 300, p["accent"], p["orb"]))
    elif m == "moon":
        body += [orb(w * 0.5, h * 0.38, w * 0.26, p["orb"], p["glow"]), stars(r, w, h, 50, p["glow"])]
        body += [sea(r, w, h * 0.78, h, p["far"], p["glow"]), figure(w * 0.5, h * 0.78, w / 330, p["near"])]
    elif m == "desert":
        body += [orb(w * 0.3, h * 0.3, w * 0.15, p["orb"], p["glow"]), dunes(r, w, h * 0.62, [p["far"], p["mid"], p["near"]])]
        for k in range(5):
            body.append(flower(w * (0.55 + k * 0.08), h * (0.82 + (k % 2) * 0.04), w / 500, p["accent"], p["orb"]))
        body.append(figure(w * 0.38, h * 0.8, w / 420, p["accent"], p["orb"]))

    defs.append(tone("dots", "#000", 10, 2.4))
    defs.append(gradient("fade", ["#fff", "#000"]))
    defs.append(f'<mask id="toneMask"><rect width="{w}" height="{h}" fill="url(#fade)"/></mask>')
    body.append(f'<rect width="{w}" height="{h}" fill="url(#dots)" mask="url(#toneMask)" opacity="0.28"/>')
    return f"<defs>{''.join(defs)}</defs>{''.join(body)}"


GRAIN = (
    '<filter id="grain"><feTurbulence type="fractalNoise" baseFrequency="0.85" numOctaves="2" seed="4"/>'
    '<feColorMatrix type="saturate" values="0"/><feComponentTransfer><feFuncA type="table" tableValues="0 0.16"/>'
    "</feComponentTransfer></filter>"
)
INK = '<filter id="ink"><feColorMatrix type="saturate" values="0"/><feComponentTransfer>' \
      '<feFuncR type="gamma" exponent="0.85"/><feFuncG type="gamma" exponent="0.85"/><feFuncB type="gamma" exponent="0.85"/>' \
      "</feComponentTransfer></filter>"


def bubble(x: float, y: float, rx: float, ry: float, text: str, tail: tuple[float, float]) -> str:
    return (
        f'<path d="M {x - rx * 0.25:.0f},{y + ry * 0.7:.0f} L {tail[0]:.0f},{tail[1]:.0f} L {x + rx * 0.2:.0f},{y + ry * 0.8:.0f} Z" '
        f'fill="#fff" stroke="#111" stroke-width="4" stroke-linejoin="round"/>'
        f'<ellipse cx="{x:.0f}" cy="{y:.0f}" rx="{rx:.0f}" ry="{ry:.0f}" fill="#fff" stroke="#111" stroke-width="4"/>'
        f'<path d="M {x - rx * 0.25:.0f},{y + ry * 0.6:.0f} L {x + rx * 0.2:.0f},{y + ry * 0.7:.0f}" stroke="#fff" stroke-width="8"/>'
        f'<text x="{x:.0f}" y="{y + 14:.0f}" font-family="Helvetica" font-weight="bold" font-size="44" text-anchor="middle" fill="#111">{text}</text>'
    )


def panel(t: dict, x: float, y: float, w: float, h: float, seed: int, zoom: float, focus: tuple[float, float], border: bool = True) -> str:
    """A crop of the title's world, `zoom` × closer around `focus` (0…1)."""
    ww, wh = 800, 1200
    vw, vh = ww / zoom, ww / zoom * h / w
    vx = min(max(focus[0] * ww - vw / 2, 0), ww - vw)
    vy = min(max(focus[1] * wh - vh / 2, 0), wh - vh)
    inner = world(t, ww, wh, seed).replace('id="', f'id="s{seed}').replace("url(#", f"url(#s{seed}")
    frame = f'<rect x="{x}" y="{y}" width="{w}" height="{h}" fill="none" stroke="#111" stroke-width="5"/>' if border else ""
    return (
        f'<svg x="{x}" y="{y}" width="{w}" height="{h}" viewBox="{vx:.0f} {vy:.0f} {vw:.0f} {vh:.0f}" preserveAspectRatio="xMidYMid slice">'
        f"{inner}</svg>{frame}"
    )


def manga_page(t: dict, n: int) -> str:
    """800 × 1200 black-and-white page in one of four panel layouts."""
    r = random.Random(seed_of(t['id'], n))
    M, G, W, H = 36, 18, 800, 1200
    layouts = [
        [(M, M, W - 2 * M, 470), (M, M + 470 + G, (W - 2 * M - G) * 0.55, H - 2 * M - 470 - G), (M + (W - 2 * M - G) * 0.55 + G, M + 470 + G, (W - 2 * M - G) * 0.45, H - 2 * M - 470 - G)],
        [(M, M, (W - 2 * M - G) / 2, 380), (M + (W - 2 * M - G) / 2 + G, M, (W - 2 * M - G) / 2, 380), (M, M + 380 + G, W - 2 * M, H - 2 * M - 380 - G)],
        [(M, M, W - 2 * M, 330), (M, M + 330 + G, W - 2 * M, 330), (M, M + 2 * (330 + G), W - 2 * M, H - 2 * M - 2 * (330 + G))],
        [(M, M, W - 2 * M, H - 2 * M)],
    ]
    cells = layouts[n % len(layouts)]
    out = []
    for i, (x, y, w, h) in enumerate(cells):
        out.append(panel(t, x, y, w, h, r.randrange(1 << 16), r.choice([1, 1.4, 2, 2.6]), (r.uniform(0.25, 0.75), r.uniform(0.4, 0.85))))
    if r.random() < 0.8:
        x, y, w, h = cells[0]
        out.append(bubble(x + w * r.uniform(0.25, 0.75), y + 80, 90, 56, r.choice(["…", "!", "?!", "…!"]), (x + w * 0.5, y + 170)))
    body = "".join(out)
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}"><defs>{INK}{GRAIN}</defs>'
        f'<rect width="100%" height="100%" fill="#f6f3ec"/><g filter="url(#ink)">{body}</g>'
        f'<rect width="100%" height="100%" filter="url(#grain)"/></svg>'
    )


def webtoon_page(t: dict, n: int) -> str:
    """800 × 2000 colour strip: wide panels with air between them."""
    r = random.Random(seed_of(t['id'], 'w', n))
    W, H = 800, 2000
    out, y = [], 0.0
    while y < H:
        h = r.choice([620, 760, 900])
        bleed = r.random() < 0.5
        x, w = (0, W) if bleed else (60, W - 120)
        # Titles can name the shots worth framing: [x, y, zoom] in their world.
        shots = t.get("shots")
        if shots:
            fx, fy, zoom = shots[(n * 7 + len(out)) % len(shots)]
        else:
            fx, fy, zoom = r.uniform(0.3, 0.7), r.uniform(0.3, 0.85), r.choice([1, 1.3, 1.8, 2.4])
        out.append(panel(t, x, y, w, h, t["seed"] if shots else r.randrange(1 << 16), zoom, (fx, fy), border=False))
        if r.random() < 0.6:
            out.append(bubble(x + w * r.uniform(0.3, 0.7), y + h + 70, 110, 60, r.choice(["…", "!", "?!", "♪", "…!"]), (x + w * 0.5, y + h - 30)))
        y += h + r.choice([180, 240, 300])
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}"><defs>{GRAIN}</defs>'
        f'<rect width="100%" height="100%" fill="{t["palette"]["paper"]}"/>{"".join(out)}'
        f'<rect width="100%" height="100%" filter="url(#grain)"/></svg>'
    )


def cover_html(t: dict, title: str) -> str:
    """720 × 1080 colour cover with the title set in type, rendered by Chrome.

    The title sits in the lower third: the app draws its own badges over the
    top corners (unread count, age) and the bottom-left corner (type)."""
    art = world(t, 720, 1080, t["seed"])
    return f"""<!doctype html><meta charset="utf-8">
<link rel="preconnect" href="https://fonts.gstatic.com">
<link href="https://fonts.googleapis.com/css2?family=Dela+Gothic+One&family=Zen+Antique&display=block" rel="stylesheet">
<style>
html,body{{margin:0;width:720px;height:1080px;overflow:hidden;background:#000}}
svg,.scrim{{position:absolute;inset:0}}
.scrim{{background:linear-gradient(180deg,transparent 48%,rgba(8,6,10,.62) 78%,rgba(8,6,10,.7))}}
.b{{position:absolute;left:44px;right:96px;bottom:150px;color:#fff8ee}}
.a{{display:flex;align-items:center;gap:14px;font:600 20px/1 'Helvetica Neue',sans-serif;letter-spacing:5px;
  text-transform:uppercase;opacity:.85;margin-bottom:18px}}
.seal{{width:36px;height:36px;border-radius:7px;background:{t['palette']['accent']};color:#fff;
  font:400 21px/36px 'Zen Antique';text-align:center;letter-spacing:0}}
.t{{font-family:'Dela Gothic One',sans-serif;font-size:{t.get('titleSize', 92)}px;line-height:.98;
  text-shadow:0 4px 0 rgba(0,0,0,.35);letter-spacing:-1px;text-wrap:balance}}
.j{{position:absolute;right:30px;top:210px;writing-mode:vertical-rl;font-family:'Zen Antique',serif;
  font-size:40px;color:#fff8ee;letter-spacing:6px;text-shadow:0 2px 8px rgba(0,0,0,.45)}}
</style>
<svg width="720" height="1080" viewBox="0 0 720 1080" xmlns="http://www.w3.org/2000/svg"><defs>{GRAIN}</defs>{art}
<rect width="100%" height="100%" filter="url(#grain)"/></svg><div class="scrim"></div>
<div class="j">{t['jp']}</div>
<div class="b"><div class="a"><span class="seal">{t['jp'][0]}</span>{html.escape(t['author'])}</div>
<div class="t">{html.escape(title)}</div></div>"""


# -------------------------------------------------------------------- render


def chrome_shot(page: Path, out: Path, w: int, h: int) -> None:
    with tempfile.TemporaryDirectory() as profile:
        for _ in range(3):
            subprocess.run(
                [CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars", f"--user-data-dir={profile}",
                 "--no-first-run", "--force-device-scale-factor=1", f"--window-size={w},{h}",
                 "--virtual-time-budget=8000", f"--screenshot={out}", page.as_uri()],
                capture_output=True, timeout=120,
            )
            if out.exists() and out.stat().st_size > 0:
                return
    raise RuntimeError(f"Chrome did not render {page}")


def to_jpeg(png: Path, jpg: Path, width: int | None = None) -> None:
    cmd = ["magick", str(png)]
    if width:
        cmd += ["-resize", f"{width}x"]
    subprocess.run(cmd + ["-quality", "80", "-sampling-factor", "4:2:0", "-strip", str(jpg)], check=True)
    png.unlink()


def svg_to_jpeg(svg: str, jpg: Path) -> None:
    src = jpg.with_suffix(".svg")
    src.write_text(svg)
    png = jpg.with_suffix(".png")
    subprocess.run(["rsvg-convert", str(src), "-o", str(png)], check=True)
    src.unlink()
    to_jpeg(png, jpg)


def render_art(titles: list[dict], lang: str, force: bool) -> None:
    jobs = []
    for t in titles:
        d = ART / t["id"]
        d.mkdir(parents=True, exist_ok=True)
        for n in range(t["pool"]):
            jpg = d / f"page{n:02d}.jpg"
            if force or not jpg.exists():
                svg = webtoon_page(t, n) if t["webtoon"] else manga_page(t, n)
                jobs.append(lambda svg=svg, jpg=jpg: svg_to_jpeg(svg, jpg))
        title = localized(t, lang)["title"]
        cover = cover_path(t, lang)
        if force or not cover.exists():
            def make_cover(t=t, title=title, cover=cover):
                page = cover.with_suffix(".html")
                page.write_text(cover_html(t, title))
                png = cover.with_suffix(".png")
                chrome_shot(page, png, 720, 1080)
                page.unlink()
                to_jpeg(png, cover)
            jobs.append(make_cover)
    with ThreadPoolExecutor(max_workers=6) as pool:
        list(pool.map(lambda job: job(), jobs))


# ------------------------------------------------------------------- library


def cover_path(t: dict, lang: str) -> Path:
    """Covers carry the title in type, so only a localized title needs its own."""
    title = localized(t, lang)["title"]
    return ART / t["id"] / ("cover.jpg" if title == t["title"] else f"cover-{lang}.jpg")


def localized(t: dict, lang: str) -> dict:
    base = {"title": t["title"], "summary": t["summary"], "genres": t["genres"]}
    base.update(t.get("i18n", {}).get(lang, {}))
    return base


def chapter_pages(t: dict, number: int) -> list[Path]:
    r = random.Random(seed_of(t['id'], number))
    pool = sorted((ART / t["id"]).glob("page*.jpg"))
    k = 3 if t["webtoon"] else 4
    start = r.randrange(len(pool))
    return [pool[(start + i) % len(pool)] for i in range(k)]


def chapter_word(lang: str) -> str:
    """The app's own "Chapter %@" in this language, so rows read naturally."""
    strings = json.loads((HERE.parents[2] / "Sources/Mangaki/Resources/Localizable.xcstrings").read_text())
    units = strings["strings"]["Chapter %@"].get("localizations", {})
    for key in (lang, lang.split("-")[0]):
        if key in units:
            return units[key]["stringUnit"]["value"]
    return "Chapter %@"


def release_date(t: dict, number: int) -> date:
    """Weekly chapters: ongoing series end a few days ago, finished ones in spring."""
    last = date(2026, 11, 13) if t["status"] == "ongoing" else date(2026, 4, 2)
    return last - timedelta(days=7 * (t["chapters"] - number) + seed_of(t["id"]) % 4)


def release(t: dict, number: int) -> str:
    day = release_date(t, number)
    return f"<Year>{day.year}</Year><Month>{day.month}</Month><Day>{day.day}</Day>"


def comic_info(t: dict, title: str, number: int, lang: str) -> str:
    rtl = "YesAndRightToLeft" if t.get("rtl") else "No"
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n<ComicInfo>'
        f"<Series>{html.escape(title)}</Series><Number>{number}</Number>"
        f"<Title>{html.escape(chapter_word(lang).replace('%@', str(number)))}</Title>"
        f"<Writer>{html.escape(t['author'])}</Writer>{release(t, number)}"
        f"<LanguageISO>{lang}</LanguageISO><Manga>{rtl}</Manga></ComicInfo>\n"
    )


def build_server(titles: list[dict], lang: str) -> Path:
    # Written in place, not wiped: a running tanaki would see every series
    # vanish at once and keep its old index.
    root = BUILD / "library"
    for t in titles:
        if t["home"] != "server":
            continue
        text = localized(t, lang)
        d = root / t["id"]
        d.mkdir(parents=True, exist_ok=True)
        shutil.copy(cover_path(t, lang), d / "cover.jpg")
        meta = {
            "title": text["title"], "summary": text["summary"], "status": t["status"], "type": t["type"],
            "readingMode": "webtoon" if t["webtoon"] else "paged", "year": t["year"], "language": lang,
            "authors": [{"name": t["author"], "role": "writer"}], "genres": text["genres"], "ageRating": t["age"],
            "altTitles": [t["jp"]],
            # Keeps the series ID the same in every language, so one app
            # database serves all of them.
            "source": {"id": "demo", "url": f"demo://{t['id']}"},
        }
        if t.get("rtl"):
            meta["readingDirection"] = "RIGHT_TO_LEFT"
        (d / "series.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2))
        for number in range(1, t["chapters"] + 1):
            with zipfile.ZipFile(d / f"{number:04d}.cbz", "w", zipfile.ZIP_STORED) as z:
                z.writestr("ComicInfo.xml", comic_info(t, text["title"], number, lang))
                for i, page in enumerate(chapter_pages(t, number)):
                    z.write(page, f"{i + 1:03d}.jpg")
    return root


def build_local(titles: list[dict], lang: str) -> Path:
    """Folders in the shape LocalSource writes after an import."""
    root = BUILD / "local"
    shutil.rmtree(root, ignore_errors=True)
    for t in titles:
        if t["home"] != "local":
            continue
        d = root / t["localID"]
        chapters = []
        for number in range(1, t["chapters"] + 1):
            cd = d / f"chapter-{number}"
            cd.mkdir(parents=True)
            names = []
            pages = chapter_pages(t, number)
            if number == 1:  # LocalSource uses the first page as the cover
                pages = [cover_path(t, lang)] + pages
            for i, page in enumerate(pages):
                names.append(f"{i + 1:04d}.jpg")
                shutil.copy(page, cd / names[-1])
            chapters.append({"remoteID": f"chapter-{number}", "title": None, "number": number, "pages": names})
        manifest = {"title": localized(t, lang)["title"], "remoteID": t["localID"], "chapters": chapters}
        (d / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False))
    return root


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--lang", default="en")
    parser.add_argument("--force", action="store_true", help="redraw art that already exists")
    args = parser.parse_args()
    titles = json.loads((HERE / "titles.json").read_text())
    render_art(titles, args.lang, args.force)
    print(build_server(titles, args.lang))
    print(build_local(titles, args.lang))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
