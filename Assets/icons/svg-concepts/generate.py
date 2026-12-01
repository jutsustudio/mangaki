#!/usr/bin/env python3
"""Generate 5 SVG concepts for Mangaki app icon."""
import os, base64, html

BG = "#111113"
ACCENT = "#5177FF"
ACCENT_LIGHT = "#6083FF"
ACCENT_DARK = "#4168F3"

def make_concept(svg_inner: str, name: str) -> str:
    return f"""<svg viewBox="0 0 512 512" xmlns="http://www.w3.org/2000/svg">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#1a1a1f"/>
      <stop offset="100%" stop-color="{BG}"/>
    </linearGradient>
    <radialGradient id="glow" cx="50%" cy="35%" r="55%">
      <stop offset="0%" stop-color="#5177FF" stop-opacity="0.18"/>
      <stop offset="100%" stop-color="#5177FF" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="accent" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="{ACCENT_LIGHT}"/>
      <stop offset="100%" stop-color="{ACCENT_DARK}"/>
    </linearGradient>
    <filter id="symbolShadow" x="-20%" y="-20%" width="140%" height="140%">
      <feDropShadow dx="0" dy="6" stdDeviation="10" flood-color="#5177FF" flood-opacity="0.25"/>
    </filter>
  </defs>
  <rect width="512" height="512" fill="url(#bg)"/>
  <rect width="512" height="512" fill="url(#glow)"/>
  {svg_inner}
</svg>"""

# ---- Concept 1: Brush-stroke M ----
# Single calligraphic stroke forming letter M
concept_1 = """
  <g filter="url(#symbolShadow)">
    <path d="M 110 392 L 110 142 Q 110 120 130 120 Q 148 120 160 142 L 240 282 Q 256 312 272 282 L 352 142 Q 364 120 382 120 Q 402 120 402 142 L 402 392"
          stroke="url(#accent)"
          stroke-width="44"
          stroke-linecap="round"
          stroke-linejoin="round"
          fill="none"/>
  </g>
"""

# ---- Concept 2: Page Spread (open book) ----
# Two trapezoids forming open book / V opening upward like M
concept_2 = """
  <g filter="url(#symbolShadow)">
    <!-- Left page -->
    <path d="M 96 144 L 248 192 L 248 384 L 96 360 Z" fill="url(#accent)"/>
    <!-- Right page -->
    <path d="M 264 192 L 416 144 L 416 360 L 264 384 Z" fill="url(#accent)" opacity="0.78"/>
    <!-- Spine highlight -->
    <rect x="252" y="172" width="8" height="220" rx="4" fill="#FFFFFF" opacity="0.18"/>
  </g>
"""

# ---- Concept 3: Speech bubble panel ----
# Rounded square with a corner tail, accent dot inside
concept_3 = """
  <g filter="url(#symbolShadow)">
    <!-- Main bubble -->
    <path d="M 110 140 L 380 140 Q 412 140 412 172 L 412 332 Q 412 364 380 364 L 218 364 L 162 416 L 172 364 L 142 364 Q 110 364 110 332 L 110 172 Q 110 140 142 140 Z"
          fill="url(#accent)"/>
    <!-- Inner dots (text-like) -->
    <circle cx="200" cy="252" r="18" fill="#FFFFFF" opacity="0.95"/>
    <circle cx="260" cy="252" r="18" fill="#FFFFFF" opacity="0.95"/>
    <circle cx="320" cy="252" r="18" fill="#FFFFFF" opacity="0.95"/>
  </g>
"""

# ---- Concept 4: Webtoon scroll lines ----
# Stacked horizontal lines forming pyramidal/scroll shape
concept_4 = """
  <g filter="url(#symbolShadow)">
    <rect x="100" y="140" width="312" height="36" rx="18" fill="url(#accent)"/>
    <rect x="130" y="206" width="252" height="36" rx="18" fill="url(#accent)" opacity="0.85"/>
    <rect x="170" y="272" width="172" height="36" rx="18" fill="url(#accent)" opacity="0.70"/>
    <rect x="210" y="338" width="92"  height="36" rx="18" fill="url(#accent)" opacity="0.55"/>
  </g>
"""

# ---- Concept 5: Origami fold (M-shaped paper fold) ----
# Two diagonal folded shapes forming an M silhouette
concept_5 = """
  <g filter="url(#symbolShadow)">
    <!-- Left peak (lighter fold) -->
    <path d="M 110 384 L 110 192 L 256 320 L 256 384 Z" fill="url(#accent)" opacity="0.9"/>
    <!-- Right peak (darker fold) -->
    <path d="M 402 384 L 402 192 L 256 320 L 256 384 Z" fill="url(#accent)" opacity="0.65"/>
    <!-- Top highlight strokes (fold creases) -->
    <path d="M 110 192 L 256 320 L 402 192" stroke="#FFFFFF" stroke-width="3" stroke-opacity="0.35" fill="none"/>
  </g>
"""

concepts = [
    ("01-brush-stroke-m", "Концепция 1: Brush-stroke M", concept_1),
    ("02-page-spread",    "Концепция 2: Раскрытая книга / разворот", concept_2),
    ("03-speech-bubble",  "Концепция 3: Манга-панель (speech bubble)", concept_3),
    ("04-scroll-stack",   "Концепция 4: Webtoon scroll lines", concept_4),
    ("05-origami-fold",   "Концепция 5: Origami fold (М-силуэт)", concept_5),
]

for slug, name, body in concepts:
    svg = make_concept(body, name)
    with open(f"{slug}.svg", "w") as f:
        f.write(svg)
    print(f"  wrote {slug}.svg")

# Generate preview HTML
def b64(path):
    with open(path, "rb") as f:
        return base64.b64encode(f.read()).decode()

html_parts = ['''<!DOCTYPE html>
<html><head><title>Mangaki — Icon Concepts</title><style>
body { background: #0a0a0c; color: #f1f1f1; font-family: -apple-system, system-ui, sans-serif; padding: 40px; max-width: 1100px; margin: 0 auto; }
h1 { font-weight: 300; margin-bottom: 8px; font-size: 32px; }
.subtitle { color: #888; margin-bottom: 40px; font-size: 14px; }
.concept { margin-bottom: 48px; border-bottom: 1px solid #1f1f23; padding-bottom: 32px; }
.concept h2 { font-weight: 500; margin-bottom: 4px; color: #f1f1f1; font-size: 18px; }
.concept p { color: #888; margin-bottom: 20px; font-size: 13px; line-height: 1.5; }
.sizes { display: flex; align-items: end; gap: 32px; flex-wrap: wrap; }
.size-label { color: #555; font-size: 11px; text-align: center; margin-top: 6px; font-variant-numeric: tabular-nums; }
.icon-frame { background: #0f0f12; border-radius: 12px; padding: 2px; display: inline-block; }
.icon-frame img { display: block; border-radius: 22.37%; }
</style></head><body>
<h1>Mangaki — Icon Concepts</h1>
<p class="subtitle">5 направлений по LOGO_BRIEF. Скажи номер концепции или комбинацию (например, «1 но с фоном из 5»).</p>
''']

descriptions = {
    "01-brush-stroke-m": "Единый каллиграфический мазок в форме буквы M. Чистая геометрия с акцентом на ремесло.",
    "02-page-spread":    "Раскрытая манга / разворот сверху. Две страницы с тонким акцентом на корешке.",
    "03-speech-bubble":  "Speech bubble из манга-панели с хвостом вниз-влево. Три точки = «текст».",
    "04-scroll-stack":   "Пирамидальный стек горизонтальных линий — отсылка к webtoon-скроллу.",
    "05-origami-fold":   "Origami-сгиб: два треугольных листа складываются в букву М через центр.",
}

for slug, name, _ in concepts:
    enc = b64(f"{slug}.svg")
    desc = descriptions[slug]
    html_parts.append(f'''<div class="concept">
  <h2>{html.escape(name)}</h2>
  <p>{html.escape(desc)}</p>
  <div class="sizes">
    <div><div class="icon-frame"><img src="data:image/svg+xml;base64,{enc}" width="180" height="180"></div><div class="size-label">180px (iPhone)</div></div>
    <div><div class="icon-frame"><img src="data:image/svg+xml;base64,{enc}" width="120" height="120"></div><div class="size-label">120px</div></div>
    <div><div class="icon-frame"><img src="data:image/svg+xml;base64,{enc}" width="80" height="80"></div><div class="size-label">80px</div></div>
    <div><div class="icon-frame"><img src="data:image/svg+xml;base64,{enc}" width="60" height="60"></div><div class="size-label">60px (iPad)</div></div>
    <div><div class="icon-frame"><img src="data:image/svg+xml;base64,{enc}" width="40" height="40"></div><div class="size-label">40px (Spotlight)</div></div>
    <div><div class="icon-frame"><img src="data:image/svg+xml;base64,{enc}" width="29" height="29"></div><div class="size-label">29px (Settings)</div></div>
  </div>
</div>
''')

html_parts.append("</body></html>")
with open("/tmp/icon-concepts-preview.html", "w") as f:
    f.write("".join(html_parts))
print("  wrote /tmp/icon-concepts-preview.html")
