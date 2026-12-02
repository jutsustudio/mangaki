<p align="center">
  <b>Mangaki</b> ·
  <a href="https://github.com/jutsustudio/tanaki">tanaki</a> ·
  <a href="https://github.com/jutsustudio/manga-translate">manga-translate</a> ·
  <a href="https://github.com/jutsustudio/novel-translate">novel-translate</a> ·
  <a href="https://github.com/jutsustudio/chapter-tracker">chapter-tracker</a> ·
  <a href="https://mangaki.app/blog/">Blog</a>
</p>

<p align="center">
  <img src="docs/hero.jpg" alt="Mangaki: a calm reader for manga, manhwa and webtoons" width="100%">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17%2B-141414?logo=apple" alt="iOS 17+">
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white" alt="Swift 5.9">
  <img src="https://img.shields.io/badge/iPhone%20%26%20iPad-universal-141414" alt="iPhone and iPad">
  <img src="https://img.shields.io/badge/languages-13-141414" alt="13 languages">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-E0402B" alt="MIT"></a>
</p>

<p align="center">
  <a href="https://mangaki.app/">Website</a> ·
  <a href="https://mangaki.app/support/">Support</a> ·
  <a href="https://mangaki.app/privacy/">Privacy</a>
</p>

---

Mangaki is a native iOS reader for the comics you already have. It does not host, find
or sell content. You import your own files or connect your own media server, and Mangaki
gives them one library, offline downloads and a reader built for manga and webtoons.

No account, no ads, no analytics.

<p align="center">
  <img src="docs/screenshots/library.jpg" width="19%" alt="Library">
  <img src="docs/screenshots/series.jpg" width="19%" alt="Series page">
  <img src="docs/screenshots/reader.jpg" width="19%" alt="Reader">
  <img src="docs/screenshots/downloads.jpg" width="19%" alt="Downloads">
  <img src="docs/screenshots/profile.jpg" width="19%" alt="Reading stats">
</p>

## Features

<table>
  <tr>
    <td align="center" width="33%" valign="top">
      <img src="docs/features/library.jpg" width="220" alt=""><br>
      <b>Bring your own manga</b><br>
      Import CBZ, EPUB and PDF from the Files app, or connect your own Komga-compatible server.
    </td>
    <td align="center" width="33%" valign="top">
      <img src="docs/features/offline.jpg" width="220" alt=""><br>
      <b>Read offline</b><br>
      Download a chapter or a whole series. Downloads run in the background, with a Wi-Fi-only mode.
    </td>
    <td align="center" width="33%" valign="top">
      <img src="docs/features/private.jpg" width="220" alt=""><br>
      <b>Yours, not ours</b><br>
      Your library, history and reading stats stay on the device. Mangaki collects no data.
    </td>
  </tr>
</table>

**A reader that gets manga**

- Right-to-left or left-to-right pages for manga, endless vertical scroll for webtoons and
  manhwa, chosen per series.
- Pinch and double-tap zoom, tap zones, a chapter list inside the reader, and the next
  chapter loads as you finish the last page.
- A clean text reader for light novels and web novels, with adjustable font size.

**One library**

- Every series from every source in one place, with covers, progress and unread counts.
- Updates shows new chapters across the library.
- Mangaki remembers the page in every chapter.
- Filter and sort by status, source or what's left to read; mark series as reading,
  planning, completed or dropped.
- Reading streaks and stats in your profile.

**Everywhere you read**

- iPhone and iPad, portrait and landscape.
- 13 languages: English, Русский, Español, Português (Brasil), Français, Deutsch, Italiano,
  Bahasa Indonesia, Tiếng Việt, Türkçe, Polski, Українська, 日本語.

## Connect your own server

Mangaki talks to servers through the [Komga](https://komga.org) API. It works with Komga
itself and with [tanaki](https://github.com/jutsustudio/tanaki), a small Komga-compatible server for a folder of CBZ files.

In the app open **More → Sources → Add personal server** and enter the address, user name
and password. The password is stored in the iOS Keychain. Two shortcuts save typing on a
phone keyboard:

- Paste `http://user:password@192.168.0.5:25600` into the URL field.
- Open a link, or scan it as a QR code with the camera:

  ```
  mangaki://add-server?url=http://192.168.0.5:25600&user=reader&password=…&name=Home
  ```

  `tanaki connect` prints this QR code for you.

## Build from source

You need:

- a Mac with Xcode 26 or later (the app icon is an Icon Composer `.icon` file);
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`;
- an iOS 17+ simulator or device.

```bash
git clone https://github.com/jutsustudio/mangaki.git
cd mangaki
xcodegen generate
open Mangaki.xcodeproj
```

`Mangaki.xcodeproj` is generated from `project.yml` and is not checked in; run
`xcodegen generate` again after you add or move files. Pick the `Mangaki` scheme and a
simulator, then run. To run on your own iPhone, choose your team under Signing &
Capabilities and, if Xcode asks, a bundle identifier of your own.

Swift Package Manager fetches the three dependencies on first build:

| Package | Used for |
|---|---|
| [GRDB.swift](https://github.com/groue/GRDB.swift) | SQLite database: library, progress, downloads |
| [Nuke](https://github.com/kean/Nuke) | Image loading and caching |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) | Reading CBZ and EPUB archives |

## Tests

```bash
xcodebuild test -project Mangaki.xcodeproj -scheme Mangaki \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:MangakiTests
```

`MangakiUITests` is not a regular test suite: it drives the app for the App Store
screenshots (see [metadata/screenshots](metadata/screenshots/README.md)).

## Project layout

```
Sources/Mangaki/
  App/          entry point, dependency container, background tasks
  Core/         database, downloads, image pipeline, repositories, sources, settings
  Design/       design tokens and shared components
  Features/     Library, Browse, Updates, Downloads, MangaDetail, Reader, Settings, Onboarding
  Resources/    Info.plist, string catalogs, AppIcon.icon
Tests/
  MangakiTests/     unit tests
  MangakiUITests/   screenshot driver
l10n/           translation glossary and pending strings
metadata/       App Store metadata and the screenshot pipeline
scripts/        localization and screenshot tooling
```

## Localization

All UI text lives in String Catalogs with English as the source language.
`scripts/l10n.py` syncs new strings, exports what a language is missing and checks every
catalog. To fix a translation or add a language, follow [l10n/README.md](l10n/README.md).

## Contributing

Bug reports and pull requests are welcome.

- For anything larger than a small fix, open an issue first so we can agree on the
  approach.
- Keep a pull request to one change, and run the unit tests before you send it.
- New UI text goes into `Localizable.xcstrings`; `python3 scripts/l10n.py check` must pass.

## Privacy

Mangaki has no account, no ads and no analytics, and collects no data. It connects only to
the servers you add. Full policy: [mangaki.app/privacy](https://mangaki.app/privacy/).

Mangaki is a reader app. It does not provide, host or sell comics; you are responsible for
the content you add.

## Related

- [tanaki](https://github.com/jutsustudio/tanaki): a tiny Komga-compatible server for a folder
  of CBZ files. Mangaki connects to it like to any Komga server.
- [manga-translate](https://github.com/jutsustudio/manga-translate): translates manga and manhwa
  pages on your own machine and writes CBZ files that Mangaki imports.
- [novel-translate](https://github.com/jutsustudio/novel-translate): translates web novels
  chapter by chapter with any OpenAI-compatible chat model.
- [chapter-tracker](https://github.com/jutsustudio/chapter-tracker): your own reading list for
  manga, manhwa, manhua and novels on Cloudflare's free plan.

## License

MIT. See [LICENSE](LICENSE).

The illustrations were generated with Codex. The banner is rendered from `docs/hero.html`:

```bash
cd docs && "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new \
  --hide-scrollbars --force-device-scale-factor=2 --window-size=1200,800 \
  --screenshot="$PWD/hero.png" "file://$PWD/hero.html"
sips -s format jpeg -s formatOptions 86 hero.png --out hero.jpg && rm hero.png
```
