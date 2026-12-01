# Localization

The app's text lives in two String Catalogs, with English (`en`) as the source language:

- `Sources/Mangaki/Resources/Localizable.xcstrings`: every UI string.
- `Sources/Mangaki/Resources/InfoPlist.xcstrings`: Info.plist values, such as document type names.

`scripts/l10n.py` (Python 3, standard library only) moves strings between the catalogs and translators. Supported languages are the `CFBundleLocalizations` list in `project.yml`. The in-app language picker lists whatever localizations the built app contains, so it needs no code change.

## Add a language

```bash
python3 scripts/l10n.py add-language th
```

This adds the language to `project.yml`, regenerates `Mangaki.xcodeproj` and writes `l10n/pending/th.json` with every string to translate. If the language is not in `PLURALS` in the script, add its CLDR plural categories there first. Then:

1. Add a column for the language to the fixed-terms table in `glossary.md`.
2. Translate the pending file (by hand or with a translator agent). `show th --part 1/4` prints a quarter of it compactly; `fill th part.json` merges a `{key: translation}` file into it.
3. `python3 scripts/l10n.py import th --dry-run` validates it; `import th` merges it into the catalog and marks the strings translated. Delete the pending file afterwards.
4. `python3 scripts/l10n.py check` and the test suite must pass.

A right-to-left language (Arabic) also needs a layout pass in the simulator.

## After changing UI text

Xcode adds new strings to the catalog when you build in the IDE. From the command line:

```bash
python3 scripts/l10n.py sync          # builds with SWIFT_EMIT_LOC_STRINGS=YES, adds new keys, marks unused ones stale
python3 scripts/l10n.py status        # coverage per language
python3 scripts/l10n.py export de     # pending file with the strings German is missing
```

`check` fails while any supported language misses a string, has broken format specifiers or plural categories, or while a key is stale. Delete stale keys once you have confirmed nothing uses them.

## What import checks

- Every pending key is translated, and there are no extra keys.
- Format specifiers match the English exactly (`%@`, `%lld`, `%%`; `%1$@` counts as the same argument as `%@`).
- Plural strings cover every CLDR category of the language (Polish needs `one`, `few`, `many`, `other`).
- No empty values.

A value identical to the English is reported as a warning, not an error: "Manga" or "Version" is often the right word. Review the list; `same-as-source.json` records the values a reviewer accepted, and terms from the "Never translate" list in `glossary.md` are never reported.

`LocalizationSpecifierTests` checks the specifiers of every stored translation as part of the unit tests.

## Plurals

Count strings use plural variations in the catalog, such as `%lld unread`. When a string has two numbers and only one of them takes a plural noun, the English uses a substitution (`%1$lld of %#@titles@`). Write new count strings the same way: in Xcode, right-click the string and choose Vary by Plural.

## Rules for UI code

- Use `Text("…")`, `String(localized: "…")` or `LocalizedStringKey`, never a bare `String` literal shown to the user.
- Model code that runs outside SwiftUI passes `bundle: AppSettings.localizationBundle, locale: AppSettings.effectiveLocale`, so it follows the language chosen in the app.
- Format dates and numbers with `FormatStyle` and the user's locale (`.locale(AppSettings.effectiveLocale)`), never a fixed locale. Fixed `en_US_POSIX` is only for parsing machine dates.

## Formatting

The script writes catalogs exactly as Xcode does (`"key" : value`, two-space indent, key order kept), so a catalog that went through it shows no diff when Xcode saves it. `python3 scripts/l10n.py roundtrip` rewrites the catalogs unchanged; it must leave `git diff` empty.
