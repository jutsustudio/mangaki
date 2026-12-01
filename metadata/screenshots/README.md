# App Store screenshots

Six 6.9" portrait slides (1320 × 2868, PNG without alpha) for each of the 15
store locales in `metadata/version/1.0.0/`.

```
slides.html            layout of all six slides; one grid in its :root
strings/<locale>.json  caption copy per store locale
raw/<language>/        app screens 01…06.png, captured in that interface language
out/<locale>/          rendered slides 01…06.png and sheet.jpg (contact sheet)
capture.sh             fills the app with demo data and captures raw/
demo/                  generator of the demo library (titles.json, make_library.py)
../../scripts/screenshots.py   renders out/ from slides.html, strings/ and raw/
```

## Render

```bash
scripts/screenshots.py            # every locale
scripts/screenshots.py de-DE ja   # just these
```

Headless Chrome draws each slide; the script removes the alpha channel (App
Store Connect rejects it), checks the size, and writes a contact sheet per
locale. `slides.html` shrinks a long headline to fit and flags a caption that
still runs into the phone; the script then exits with an error naming the
slides. Look at `out/<locale>/sheet.jpg` by eye as well. Open
`slides.html?l=de-DE&raw=de` in a browser to see one locale side by side
(run the script once first: it writes `strings.js`).

A locale uses the captures of its own language when `raw/<locale>` or
`raw/<language>` exists, else English: en-GB uses `raw/en`, es-ES uses `raw/es`.

## Add a language

1. Add `strings/<locale>.json` (copy `en-US.json`). `*words*` in a title are set in
   the accent colour. Keep titles to two lines and the line under them to two.
2. If the app is localized into it, capture its screens:
   `metadata/screenshots/capture.sh <language>` (the app language code: `de`, `pt-BR` …).
3. `scripts/screenshots.py <locale>`.

## Capture the app screens

```bash
metadata/screenshots/capture.sh setup   # once, or after changing the demo library
metadata/screenshots/capture.sh         # every app language, or name some
```

It uses its own simulator, "Mangaki Shots" (iPhone 17 Pro), with the status bar
fixed at 9:41. The screens come only from the demo library: covers and pages are
drawn by `demo/make_library.py` from SVG shapes, and titles, authors and
summaries are invented (`demo/titles.json`). No third-party source, logo or
artwork appears. Nine titles are served by
[tanaki](../../../Server-apps/tanaki) as `nas.local:25600` (a `dns-sd` proxy
record pointing at 127.0.0.1) and added through a `mangaki://add-server` link;
two more sit in Local files.

The app is driven by the `MangakiUITests/ScreenshotDriver` UI test, which reads
commands from a folder (see the comment at the top of
`Tests/MangakiUITests/ScreenshotDriver.swift`). `setup` adds titles to the
library, downloads chapters, reads Neon Koi up to chapter 11 and seeds 30 days of
reading history, then keeps a copy of the database. Each language starts from that
copy, with chapter titles and the Neon Koi page switched to the language.

Needs Xcode, Google Chrome, ImageMagick, sqlite3, xcodegen and a release build of
tanaki (`TANAKI=/path/to/tanaki` to point elsewhere). Generated files live in
`demo/build/` (git-ignored); stop the background `tanaki` and `dns-sd` when done.
