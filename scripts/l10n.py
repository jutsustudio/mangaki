#!/usr/bin/env python3
"""Localization tooling for Mangaki's String Catalogs (standard library only).

    l10n.py status                     coverage table per language
    l10n.py check                      fail on untranslated keys or broken specifiers
    l10n.py export <lang> [--derived-data DIR]
                                       write l10n/pending/<lang>.json with the missing keys
                                       (with DIR, each string also lists the Swift files using it)
    l10n.py show <lang> [--part I/N]   print pending strings compactly, one per line
    l10n.py fill <lang> <file.json>    copy {key: translation} from a file into the pending file
    l10n.py import <lang> [--dry-run]  validate the filled pending file and merge it
    l10n.py add-language <lang>        register a language in project.yml and export it
    l10n.py sync [--derived-data DIR]  add keys the compiler extracted from Swift code
    l10n.py roundtrip                  rewrite every catalog unchanged (must give zero diff)

See l10n/README.md for the workflow.
"""
from __future__ import annotations

import argparse
import glob
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESOURCES = ROOT / "Sources/Mangaki/Resources"
CATALOGS = {
    "Localizable": RESOURCES / "Localizable.xcstrings",
    "InfoPlist": RESOURCES / "InfoPlist.xcstrings",
}
L10N = ROOT / "l10n"
PENDING = L10N / "pending"
GLOSSARY = L10N / "glossary.md"
SAME_AS_SOURCE = L10N / "same-as-source.json"
PROJECT = ROOT / "project.yml"
SOURCE_LANG = "en"
REFERENCE_LANG = "ru"

# CLDR cardinal plural categories (CLDR 44). Keyed by language, or by the
# full code when a region differs from its base language.
PLURALS = {
    "en": ["one", "other"],
    "ru": ["one", "few", "many", "other"],
    "uk": ["one", "few", "many", "other"],
    "pl": ["one", "few", "many", "other"],
    "es": ["one", "many", "other"],
    "pt": ["one", "many", "other"],
    "pt-BR": ["one", "many", "other"],
    "fr": ["one", "many", "other"],
    "it": ["one", "many", "other"],
    "de": ["one", "other"],
    "tr": ["one", "other"],
    "id": ["other"],
    "vi": ["other"],
    "ja": ["other"],
    "th": ["other"],
    "ko": ["other"],
    "zh-Hans": ["other"],
    "ar": ["zero", "one", "two", "few", "many", "other"],
}
# Order Xcode uses when it shows plural categories; also used in pending files.
CATEGORY_ORDER = ["zero", "one", "two", "few", "many", "other"]

# printf-style specifiers as Foundation understands them, plus Xcode's
# substitution tokens (%#@name@) and the %arg placeholder inside a substitution.
SPEC_RE = re.compile(
    r"%%"
    r"|%#@(?P<sub>\w+)@"
    r"|%arg"
    r"|%(?:(?P<pos>\d+)\$)?[-+ 0#']*(?:\d+|\*)?(?:\.(?:\d+|\*))?"
    r"(?P<len>hh|h|ll|l|q|L|z|t|j)?(?P<conv>[@dDiuUxXoOfFeEgGaAcCsSp])"
)


IDENTICAL = "identical to the English source"


class L10nError(Exception):
    pass


# ---------------------------------------------------------------- catalog I/O

def load_catalog(path: Path) -> dict:
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _encode_string(s: str) -> str:
    # Xcode writes catalogs through JSONSerialization: UTF-8 kept as is,
    # forward slashes escaped.
    return json.dumps(s, ensure_ascii=False).replace("/", "\\/")


def _dump(value, level: int) -> str:
    pad = "  " * (level + 1)
    end = "  " * level
    if isinstance(value, dict):
        if not value:
            return "{\n\n" + end + "}"
        items = [f"{pad}{_encode_string(k)} : {_dump(v, level + 1)}" for k, v in value.items()]
        return "{\n" + ",\n".join(items) + "\n" + end + "}"
    if isinstance(value, list):
        if not value:
            return "[\n\n" + end + "]"
        return "[\n" + ",\n".join(pad + _dump(v, level + 1) for v in value) + "\n" + end + "]"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, str):
        return _encode_string(value)
    if value is None:
        return "null"
    return json.dumps(value)


def dumps_catalog(catalog: dict) -> str:
    """Serialize exactly like Xcode: `"key" : value`, two-space indent, key order kept."""
    return _dump(catalog, 0) + "\n"


def save_catalog(path: Path, catalog: dict) -> None:
    path.write_text(dumps_catalog(catalog), encoding="utf-8")


def load_all() -> dict[str, dict]:
    return {name: load_catalog(path) for name, path in CATALOGS.items() if path.exists()}


# ------------------------------------------------------------- string shapes
#
# A localized value has one of three shapes, used both in the catalog
# (as Xcode stores it) and in pending files (flattened for translators):
#   plain         "text"
#   plural        {"one": "...", "other": "..."}
#   substitutions {"format": "... %#@name@ ...", "name": {"one": "...", "other": "..."}}

def _plural_from_variations(variations: dict) -> dict:
    plural = variations.get("plural")
    if plural is None:
        raise L10nError(f"unsupported variation type: {sorted(variations)}")
    return {cat: plural[cat]["stringUnit"]["value"] for cat in _ordered(plural)}


def _ordered(categories) -> list[str]:
    return sorted(categories, key=lambda c: CATEGORY_ORDER.index(c) if c in CATEGORY_ORDER else 99)


def shape_of(loc: dict):
    """Pending-file shape of one catalog localization."""
    if "substitutions" in loc:
        shape = {"format": loc["stringUnit"]["value"]}
        for name, sub in loc["substitutions"].items():
            shape[name] = _plural_from_variations(sub["variations"])
        return shape
    if "variations" in loc:
        return _plural_from_variations(loc["variations"])
    return loc["stringUnit"]["value"]


def kind_of(shape) -> str:
    if isinstance(shape, str):
        return "plain"
    return "substitutions" if "format" in shape else "plural"


def source_shape(key: str, entry: dict):
    loc = entry.get("localizations", {}).get(SOURCE_LANG)
    return shape_of(loc) if loc else key


def localization_state(loc: dict) -> str:
    """'translated' only when every unit of the localization is translated."""
    units = []
    if "stringUnit" in loc:
        units.append(loc["stringUnit"])
    for sub in loc.get("substitutions", {}).values():
        units += [v["stringUnit"] for v in sub["variations"]["plural"].values()]
    if "variations" in loc:
        units += [v["stringUnit"] for v in loc["variations"]["plural"].values()]
    states = {u.get("state") for u in units}
    return "translated" if states == {"translated"} else (states - {"translated"}).pop()


def build_localization(shape, entry_source_loc: dict) -> dict:
    """Catalog localization for `shape`, mirroring the source's argNum/formatSpecifier."""
    unit = lambda v: {"stringUnit": {"state": "translated", "value": v}}
    if isinstance(shape, str):
        return unit(shape)
    if "format" not in shape:
        return {"variations": {"plural": {c: unit(shape[c]) for c in sorted(shape)}}}
    subs = {}
    for name in shape:
        if name == "format":
            continue
        src_sub = entry_source_loc["substitutions"][name]
        subs[name] = {
            "argNum": src_sub["argNum"],
            "formatSpecifier": src_sub["formatSpecifier"],
            "variations": {"plural": {c: unit(shape[name][c]) for c in sorted(shape[name])}},
        }
    loc = unit(shape["format"])
    loc["substitutions"] = subs
    return loc


def units(shape, prefix="") -> list[tuple[str, str]]:
    """Flatten a shape into (path, text) pairs."""
    if isinstance(shape, str):
        return [(prefix or "value", shape)]
    out = []
    for k, v in shape.items():
        out += units(v, f"{prefix}.{k}" if prefix else k)
    return out


# --------------------------------------------------------------- specifiers

def specifiers(text: str) -> list[str]:
    """Normalized specifier signature: positional and sequential forms compare equal."""
    sig, seq = [], 0
    for m in SPEC_RE.finditer(text):
        tok = m.group(0)
        if tok == "%%" or tok == "%arg":
            sig.append(tok)
        elif m.group("sub"):
            sig.append(f"%#@{m.group('sub')}@")
        else:
            seq += 1
            pos = int(m.group("pos")) if m.group("pos") else seq
            length = m.group("len") or ""
            conv = m.group("conv")
            # %d and %lld are both "an integer" for the String(localized:) bridge.
            if conv in "dDiuU":
                length, conv = "ll", "d"
            sig.append(f"{pos}:{length}{conv}")
    return sorted(sig)


def display_specifiers(text: str) -> list[str]:
    return [m.group(0) for m in SPEC_RE.finditer(text) if m.group(0) != "%%"]


# ----------------------------------------------------------------- glossary

def keep_terms() -> list[str]:
    """Backticked terms in the glossary's "Never translate" section."""
    if not GLOSSARY.exists():
        return []
    text = GLOSSARY.read_text(encoding="utf-8")
    m = re.search(r"^## Never translate\n(.*?)(?=^## )", text, re.S | re.M)
    return re.findall(r"`([^`]+)`", m.group(1)) if m else []


def same_as_source_allowed() -> dict[str, list[str]]:
    if not SAME_AS_SOURCE.exists():
        return {}
    return json.loads(SAME_AS_SOURCE.read_text(encoding="utf-8"))


def needs_translation(text: str, terms: list[str]) -> bool:
    """False when nothing in `text` is translatable: only specifiers, kept terms, symbols."""
    rest = SPEC_RE.sub(" ", text)
    for term in sorted(terms, key=len, reverse=True):
        rest = re.sub(rf"(?<!\w){re.escape(term)}(?!\w)", " ", rest)
    return re.search(r"[^\W\d_]{2,}", rest) is not None


# ---------------------------------------------------------------- languages

def plural_categories(lang: str) -> list[str]:
    cats = PLURALS.get(lang) or PLURALS.get(lang.split("-")[0])
    if not cats:
        raise L10nError(f"no CLDR plural categories known for {lang}; add them to PLURALS in {Path(__file__).name}")
    return cats


def project_languages() -> list[str]:
    m = re.search(r"^\s*CFBundleLocalizations:\s*\[([^\]]*)\]", PROJECT.read_text(encoding="utf-8"), re.M)
    if not m:
        raise L10nError("CFBundleLocalizations not found in project.yml")
    return [x.strip() for x in m.group(1).split(",") if x.strip()]


def target_languages() -> list[str]:
    return [l for l in project_languages() if l != SOURCE_LANG]


def translatable(entry: dict) -> bool:
    return entry.get("shouldTranslate", True) and entry.get("extractionState") != "stale"


def iter_entries(catalogs: dict[str, dict]):
    for table, cat in catalogs.items():
        for key, entry in cat["strings"].items():
            yield table, key, entry


# ------------------------------------------------------------------- export

def missing_entries(catalogs, lang):
    for table, key, entry in iter_entries(catalogs):
        if not translatable(entry):
            continue
        loc = entry.get("localizations", {}).get(lang)
        if loc is None or localization_state(loc) != "translated" or broken(entry, key, lang, loc):
            yield table, key, entry


def empty_like(src, cats):
    if isinstance(src, str):
        return ""
    if "format" in src:
        return {k: ("" if k == "format" else {c: "" for c in cats}) for k in src}
    return {c: "" for c in cats}


def export(lang: str, derived_data: Path | None = None) -> Path:
    catalogs = load_all()
    usage = usage_by_key(derived_data) if derived_data else {}
    cats = plural_categories(lang)
    strings, seen = {}, {}
    for table, key, entry in missing_entries(catalogs, lang):
        if key in seen:
            raise L10nError(f"key {key!r} exists in both {seen[key]} and {table}")
        seen[key] = table
        src = source_shape(key, entry)
        ref_loc = entry.get("localizations", {}).get(REFERENCE_LANG)
        item = {"source": src}
        if table != "Localizable":
            item["table"] = table
        if entry.get("comment"):
            item["comment"] = entry["comment"]
        if usage.get(key):
            item["used_in"] = sorted(usage[key])
        if ref_loc and lang != REFERENCE_LANG and localization_state(ref_loc) == "translated":
            item[REFERENCE_LANG] = shape_of(ref_loc)
        specs = sorted({s for _, t in units(src) for s in display_specifiers(t)})
        if specs:
            item["specifiers"] = specs
        item["translation"] = empty_like(src, cats)
        strings[key] = item
    PENDING.mkdir(parents=True, exist_ok=True)
    path = PENDING / f"{lang}.json"
    doc = {"language": lang, "plural_categories": cats, "strings": strings}
    save_pending(path, doc)
    print(f"{path.relative_to(ROOT)}: {len(strings)} strings to translate")
    return path


# ------------------------------------------------------------- show, fill
#
# Translators work in parts: `show` prints a slice of the pending file as one
# compact JSON object per line, and `fill` merges a {key: translation} file
# back into the pending file, so nobody has to edit a 3000-line JSON by hand.

def load_pending(lang: str) -> tuple[Path, dict]:
    path = PENDING / f"{lang}.json"
    if not path.exists():
        raise L10nError(f"{path.relative_to(ROOT)} does not exist; run `export {lang}` first")
    try:
        return path, json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as e:
        raise L10nError(f"{path.relative_to(ROOT)} is not valid JSON: {e}")


def save_pending(path: Path, doc: dict) -> None:
    path.write_text(json.dumps(doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def show(lang: str, part: str | None) -> None:
    _, doc = load_pending(lang)
    keys = list(doc["strings"])
    if part:
        i, n = (int(x) for x in part.split("/"))
        if not 1 <= i <= n:
            raise L10nError("--part must be I/N with 1 <= I <= N")
        size = -(-len(keys) // n)
        keys = keys[(i - 1) * size:i * size]
    print(f"# {lang}: plural categories {doc['plural_categories']}; {len(keys)} of {len(doc['strings'])} strings")
    for key in keys:
        # The key is the English text for most strings; print it once.
        item = {k: v for k, v in doc["strings"][key].items()
                if k != "specifiers" and not (k == "source" and v == key)}
        print(json.dumps({"key": key, **item}, ensure_ascii=False))


def fill(lang: str, file: Path) -> None:
    path, doc = load_pending(lang)
    try:
        values = json.loads(file.read_text(encoding="utf-8"))
    except json.JSONDecodeError as e:
        raise L10nError(f"{file} is not valid JSON: {e}")
    unknown = [k for k in values if k not in doc["strings"]]
    if unknown:
        raise L10nError(f"keys not in the pending file: {unknown[:10]}")
    for key, value in values.items():
        doc["strings"][key]["translation"] = value
    save_pending(path, doc)
    left = sum(1 for item in doc["strings"].values() if not _filled(item["translation"]))
    print(f"filled {len(values)} strings; {left} still empty")


def _filled(value) -> bool:
    if isinstance(value, str):
        return bool(value.strip())
    return all(_filled(v) for v in value.values())


# ------------------------------------------------------------------- import

def validate(lang: str, doc: dict, catalogs: dict) -> tuple[list[str], list[str]]:
    """Errors block the import; warnings (values identical to English) are for review."""
    errors, warnings = [], []
    cats = plural_categories(lang)
    terms = keep_terms()
    allowed_same = set(same_as_source_allowed().get(lang, []))
    expected = {key: (table, entry) for table, key, entry in missing_entries(catalogs, lang)}
    got = doc.get("strings", {})
    if doc.get("language") != lang:
        errors.append(f"file is for language {doc.get('language')!r}, not {lang!r}")
    for key in sorted(set(expected) - set(got)):
        errors.append(f"missing key: {key!r}")
    for key in sorted(set(got) - set(expected)):
        errors.append(f"unexpected key (not in the catalog or already translated): {key!r}")
    for key, item in got.items():
        if key not in expected:
            continue
        src = source_shape(key, expected[key][1])
        problems = validate_value(src, item.get("translation"), cats, terms, key in allowed_same)
        errors += [f"{key!r}: {e}" for e in problems if not e.endswith(IDENTICAL)]
        warnings += [f"{key!r}: {e}" for e in problems if e.endswith(IDENTICAL)]
    return errors, warnings


def validate_value(src, tr, cats, terms, same_ok) -> list[str]:
    errors = []
    kind = kind_of(src)
    if kind == "plain":
        if not isinstance(tr, str):
            return ["translation must be a string"]
        pairs = [("value", src, tr)]
    elif kind == "plural":
        if not isinstance(tr, dict):
            return [f"translation must be an object with categories {cats}"]
        errors += _check_categories(tr, cats, "")
        pairs = [(c, src.get(c, src["other"]), tr[c]) for c in tr if c in cats or c == "zero"]
    else:
        if not isinstance(tr, dict) or set(tr) != set(src):
            return [f"translation must have exactly the fields {sorted(src)}"]
        pairs = [("format", src["format"], tr["format"])]
        for name in src:
            if name == "format":
                continue
            if not isinstance(tr[name], dict):
                errors.append(f"{name}: must be an object with categories {cats}")
                continue
            errors += _check_categories(tr[name], cats, f"{name}.")
            pairs += [(f"{name}.{c}", src[name].get(c, src[name]["other"]), tr[name][c]) for c in tr[name]
                      if c in cats or c == "zero"]
    for path, s, t in pairs:
        if not isinstance(t, str) or not t.strip():
            errors.append(f"{path}: empty")
            continue
        if t != t.strip():
            errors.append(f"{path}: leading or trailing whitespace")
        if specifiers(t) != specifiers(s):
            errors.append(f"{path}: format specifiers {display_specifiers(t)} do not match the source {display_specifiers(s)}")
        if t == s and needs_translation(s, terms) and not same_ok:
            errors.append(f"{path}: {IDENTICAL}")
    return errors


def _check_categories(tr: dict, cats: list[str], prefix: str) -> list[str]:
    errors = [f"{prefix}{c}: missing plural category" for c in cats if c not in tr]
    errors += [f"{prefix}{c}: category not used by this language" for c in tr if c not in cats and c != "zero"]
    return errors


def broken(entry: dict, key: str, lang: str, loc: dict) -> bool:
    """A stored translation whose specifiers or plural categories no longer fit."""
    try:
        return bool(validate_value(source_shape(key, entry), shape_of(loc), plural_categories(lang), [], True))
    except (L10nError, KeyError):
        return True


def import_(lang: str, dry_run: bool) -> None:
    path, doc = load_pending(lang)
    catalogs = load_all()
    errors, warnings = validate(lang, doc, catalogs)
    if warnings:
        print(f"{len(warnings)} value(s) identical to English; fine for a word that really is the same "
              f"(add the key to {SAME_AS_SOURCE.relative_to(ROOT)} to silence it):")
        for w in warnings:
            print(f"  {w}")
    if errors:
        print(f"{len(errors)} problem(s) in {path.relative_to(ROOT)}:", file=sys.stderr)
        for e in errors:
            print(f"  {e}", file=sys.stderr)
        sys.exit(1)
    if dry_run:
        print(f"{path.relative_to(ROOT)}: {len(doc['strings'])} strings valid (dry run, nothing written)")
        return
    langs_before = catalog_languages(catalogs)
    by_key = {key: (table, entry) for table, key, entry in iter_entries(catalogs)}
    for key, item in doc["strings"].items():
        table, entry = by_key[key]
        locs = entry.setdefault("localizations", {})
        locs[lang] = build_localization(item["translation"], locs.get(SOURCE_LANG, {}))
        entry["localizations"] = {k: locs[k] for k in sorted(locs)}
    for table, cat in catalogs.items():
        save_catalog(CATALOGS[table], cat)
    print(f"imported {len(doc['strings'])} strings into {lang}")
    if catalog_languages(catalogs) != langs_before:
        regenerate_project()


def catalog_languages(catalogs) -> set[str]:
    return {l for _, _, e in iter_entries(catalogs) for l in e.get("localizations", {})}


# ------------------------------------------------------------ status, check

def coverage(catalogs, lang):
    total = done = bad = 0
    for _, key, entry in iter_entries(catalogs):
        if not translatable(entry):
            continue
        total += 1
        loc = entry.get("localizations", {}).get(lang)
        if loc is None or localization_state(loc) != "translated":
            continue
        if broken(entry, key, lang, loc):
            bad += 1
        else:
            done += 1
    return total, done, bad


def status() -> None:
    catalogs = load_all()
    langs = target_languages()
    extra = sorted(catalog_languages(catalogs) - set(langs) - {SOURCE_LANG})
    print(f"{'lang':<8}{'done':>6}{'total':>7}{'broken':>8}{'cover':>8}")
    for lang in langs + extra:
        total, done, bad = coverage(catalogs, lang)
        note = "" if lang in langs else "  (not in project.yml)"
        print(f"{lang:<8}{done:>6}{total:>7}{bad:>8}{done / total:>8.0%}{note}")


def check() -> None:
    catalogs = load_all()
    failures = []
    for lang in target_languages():
        total, done, bad = coverage(catalogs, lang)
        if done != total:
            failures.append(f"{lang}: {total - done} of {total} strings missing or broken ({bad} broken)")
    stale = [k for _, k, e in iter_entries(catalogs) if e.get("extractionState") == "stale"]
    if stale:
        failures.append(f"{len(stale)} stale key(s) no longer used in code: {stale[:5]}")
    for path in CATALOGS.values():
        if path.exists() and dumps_catalog(load_catalog(path)) != path.read_text(encoding="utf-8"):
            failures.append(f"{path.relative_to(ROOT)} is not in Xcode format; run `l10n.py roundtrip`")
    if failures:
        print("l10n check failed:", file=sys.stderr)
        for f in failures:
            print(f"  {f}", file=sys.stderr)
        sys.exit(1)
    print(f"l10n check passed: {', '.join(target_languages())} complete")


# ------------------------------------------------------------- add-language

def regenerate_project() -> None:
    print("regenerating Mangaki.xcodeproj")
    subprocess.run(["xcodegen", "generate", "--quiet"], cwd=ROOT, check=True)


def add_language(lang: str) -> None:
    plural_categories(lang)  # fail early on an unknown language
    langs = project_languages()
    if lang in langs:
        print(f"{lang} is already in project.yml")
    else:
        text = PROJECT.read_text(encoding="utf-8")
        new = ", ".join(langs + [lang])
        text = re.sub(r"^(\s*CFBundleLocalizations:\s*)\[[^\]]*\]", rf"\g<1>[{new}]", text, count=1, flags=re.M)
        PROJECT.write_text(text, encoding="utf-8")
        print(f"project.yml: CFBundleLocalizations = [{new}]")
        regenerate_project()
    export(lang)


# --------------------------------------------------------------------- sync

def extracted_strings(derived_data: Path) -> dict[str, dict]:
    """Keys the compiler extracted from Swift: key -> {"comment", "files"}."""
    files = glob.glob(str(derived_data / "Build/Intermediates.noindex/Mangaki.build/**/*.stringsdata"), recursive=True)
    if not files:
        raise L10nError(f"no .stringsdata under {derived_data}; build with SWIFT_EMIT_LOC_STRINGS=YES")
    used: dict[str, dict] = {}
    for f in files:
        data = json.loads(Path(f).read_text(encoding="utf-8"))
        for table, items in data.get("tables", {}).items():
            if table != "Localizable":
                continue
            for item in items:
                info = used.setdefault(item["key"], {"comment": "", "files": set()})
                info["comment"] = info["comment"] or item.get("comment") or ""
                info["files"].add(Path(data["source"]).name)
    return used


def usage_by_key(derived_data: Path) -> dict[str, set[str]]:
    return {k: v["files"] for k, v in extracted_strings(derived_data).items()}


def sync(derived_data: Path | None) -> None:
    """Add keys that Swift code uses but the catalog lacks; mark unused keys stale.

    Xcode does this on every IDE build; command-line builds do not, so run this
    after adding UI strings when you do not open Xcode.
    """
    if derived_data is None:
        derived_data = ROOT / "build/l10n-derived-data"
        print("building with SWIFT_EMIT_LOC_STRINGS=YES (a few minutes)…")
        subprocess.run(
            ["xcodebuild", "build", "-project", "Mangaki.xcodeproj", "-scheme", "Mangaki",
             "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", str(derived_data),
             "SWIFT_EMIT_LOC_STRINGS=YES", "-quiet"],
            cwd=ROOT, check=True,
        )
    used = extracted_strings(derived_data)
    path = CATALOGS["Localizable"]
    cat = load_catalog(path)
    strings = cat["strings"]
    added = [k for k in used if k not in strings]
    for key in sorted(added):
        entry = {}
        if used[key]["comment"]:
            entry["comment"] = used[key]["comment"]
        if not needs_translation(key, keep_terms()):
            entry["shouldTranslate"] = False
        strings[key] = entry
    stale = []
    for key, entry in strings.items():
        if key not in used and entry.get("extractionState") not in ("manual", "stale"):
            entry["extractionState"] = "stale"
            stale.append(key)
        elif key in used and entry.get("extractionState") == "stale":
            del entry["extractionState"]
    save_catalog(path, cat)
    print(f"added {len(added)} key(s), marked {len(stale)} stale")
    for k in added:
        print(f"  + {k!r}")
    for k in stale:
        print(f"  - {k!r} (stale: delete it if it is really unused)")


def roundtrip() -> None:
    for path in CATALOGS.values():
        if path.exists():
            save_catalog(path, load_catalog(path))
            print(f"rewrote {path.relative_to(ROOT)}")


# --------------------------------------------------------------------- main

def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    sub.add_parser("check")
    sub.add_parser("roundtrip")
    exp = sub.add_parser("export")
    exp.add_argument("lang")
    exp.add_argument("--derived-data", type=Path)
    imp = sub.add_parser("import")
    imp.add_argument("lang")
    imp.add_argument("--dry-run", action="store_true")
    shw = sub.add_parser("show")
    shw.add_argument("lang")
    shw.add_argument("--part")
    fil = sub.add_parser("fill")
    fil.add_argument("lang")
    fil.add_argument("file", type=Path)
    sub.add_parser("add-language").add_argument("lang")
    syn = sub.add_parser("sync")
    syn.add_argument("--derived-data", type=Path)
    args = p.parse_args()
    try:
        if args.cmd == "status":
            status()
        elif args.cmd == "check":
            check()
        elif args.cmd == "roundtrip":
            roundtrip()
        elif args.cmd == "export":
            export(args.lang, args.derived_data)
        elif args.cmd == "import":
            import_(args.lang, args.dry_run)
        elif args.cmd == "show":
            show(args.lang, args.part)
        elif args.cmd == "fill":
            fill(args.lang, args.file)
        elif args.cmd == "add-language":
            add_language(args.lang)
        elif args.cmd == "sync":
            sync(args.derived_data)
    except L10nError as e:
        print(f"error: {e}", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
