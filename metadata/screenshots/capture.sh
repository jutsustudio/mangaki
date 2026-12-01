#!/bin/bash
# Captures the app screens behind the App Store slides into raw/<language>/01…06.png.
#
#   metadata/screenshots/capture.sh setup          # once: demo data in the app
#   metadata/screenshots/capture.sh                # every language
#   metadata/screenshots/capture.sh de ja          # just these
#
# What it runs:
# - the "Mangaki Shots" simulator (iPhone 17 Pro), created on first use, status
#   bar fixed at 9:41;
# - tanaki serving demo/build/library as nas.local:25600 (dns-sd proxy record);
# - the MangakiUITests/ScreenshotDriver test, which taps through the app on
#   commands written to a folder. Screens are taken with `simctl io`.
#
# `setup` fills the app the way a reader would: adds the server through a
# mangaki://add-server link, adds titles to the library, downloads chapters and
# reads the first chapters of Neon Koi; then it seeds 30 days of reading history
# and keeps a copy of the database. Every language starts from that copy, so all
# of them show the same state.
#
# Needs: Xcode, Google Chrome (demo art), ImageMagick, sqlite3, and tanaki built
# at $TANAKI (default ~/Documents/Code/Server-apps/tanaki/target/release/tanaki).

set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
DEMO="$HERE/demo"
BUILD="$DEMO/build"
WORK="$BUILD/run"
DRIVER="$WORK/driver"
# DEVICE=ipad runs everything on the "Agent iPad 13" simulator instead, into
# raw-ipad/ with its own snapshot (the iPad has its own Keychain and files).
DEVICE="${DEVICE:-iphone}"
if [[ "$DEVICE" == ipad ]]; then SUFFIX=-ipad; else SUFFIX=; fi
SNAPSHOT="$BUILD/snapshot$SUFFIX"
RAW="$HERE/raw$SUFFIX"
TANAKI="${TANAKI:-$HOME/Documents/Code/Server-apps/tanaki/target/release/tanaki}"
BUNDLE=app.mangaki.ios
SERVER_URL=http://nas.local:25600
LANGUAGES=(en ru es pt-BR fr de it id vi tr pl uk ja)
mkdir -p "$WORK" "$DRIVER"

# ------------------------------------------------------------------ plumbing

sim() {
  if [[ "$DEVICE" == ipad ]]; then echo 43B0A3B3-3665-4DBC-8772-D36E64338BE1; return; fi
  local udid
  udid=$(xcrun simctl list devices -j | python3 -c '
import json, sys
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for d in devices:
        if d["name"] == "Mangaki Shots" and d["isAvailable"]:
            print(d["udid"]); raise SystemExit
')
  if [[ -z "$udid" ]]; then
    udid=$(xcrun simctl create "Mangaki Shots" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro)
  fi
  echo "$udid"
}
SIM=$(sim)

container() { xcrun simctl get_app_container "$SIM" "$BUNDLE" data; }
database() { echo "$(container)/Library/Application Support/Mangaki/manga.sqlite"; }

# Sends commands to the driver test and prints its answer.
drive() {
  rm -f "$DRIVER/done" "$DRIVER/out"
  printf '%s\n' "$@" > "$DRIVER/cmd.tmp" && mv "$DRIVER/cmd.tmp" "$DRIVER/cmd"
  local i=0
  until [[ -f "$DRIVER/done" ]]; do
    sleep 0.2; i=$((i + 1))
    [[ $i -gt 1500 ]] && { echo "driver did not answer: $*" >&2; exit 1; }
  done
  local out; out=$(cat "$DRIVER/out")
  [[ "$out" == ok* ]] || echo "  driver: $out" >&2
}

shot() {
  local file="$1"
  mkdir -p "$(dirname "$file")"
  rm -f "$file"  # simctl io refuses to overwrite
  xcrun simctl io "$SIM" screenshot "$file" >/dev/null 2>&1
  if [[ "$DEVICE" == ipad ]]; then
    # iPadOS draws a window resize grip in the bottom-right corner; paint it
    # over with the colour just left of it.
    local bg; bg=$(magick "$file" -format '%[pixel:p{1975,2735}]' info:)
    magick "$file" -fill "$bg" -draw "rectangle 1998,2695 2063,2751" "$file"
  fi
  echo "  $(basename "$(dirname "$file")")/$(basename "$file")"
}

start() {
  xcrun simctl bootstatus "$SIM" -b >/dev/null
  xcrun simctl status_bar "$SIM" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100

  if ! curl -s -m 2 -o /dev/null "http://127.0.0.1:25600/"; then
    [[ -d "$BUILD/library" ]] || python3 "$DEMO/make_library.py"
    TANAKI_LIBRARY="$BUILD/library" TANAKI_DATA="$WORK/tanaki" TANAKI_USER=reader TANAKI_PASSWORD=demo-pass \
      TANAKI_BIND=127.0.0.1:25600 TANAKI_LIBRARY_NAME="Home library" nohup "$TANAKI" > "$WORK/tanaki.log" 2>&1 < /dev/null &
    sleep 2
  fi
  if ! curl -s -m 3 -o /dev/null "$SERVER_URL/"; then
    # A proxy mDNS record, so the app shows a NAS-like address, not 127.0.0.1.
    nohup dns-sd -P "Mangaki demo" _http._tcp local 25600 nas.local 127.0.0.1 > "$WORK/dns-sd.log" 2>&1 < /dev/null &
    sleep 3
  fi

  if ! pgrep -f "DRIVER_DIR=$DRIVER|ScreenshotDriver" >/dev/null; then
    (cd "$ROOT" && xcodegen generate -q && TEST_RUNNER_DRIVER_DIR="$DRIVER" xcodebuild test -project Mangaki.xcodeproj \
      -scheme Mangaki -destination "id=$SIM" -only-testing:MangakiUITests/ScreenshotDriver/testDrive \
      > "$WORK/xcodebuild.log" 2>&1 < /dev/null &)
  fi
  drive "dump" >/dev/null  # waits until the test is up
}

# The app's own translation of a key, so taps by label work in every language.
l10n() {
  python3 - "$ROOT/Sources/Mangaki/Resources/Localizable.xcstrings" "$1" "$2" <<'PY'
import json, sys
path, lang, key = sys.argv[1:]
units = json.load(open(path))["strings"].get(key, {}).get("localizations", {})
for k in (lang, lang.split("-")[0]):
    if k in units:
        print(units[k]["stringUnit"]["value"]); break
else:
    print(key)
PY
}

# ------------------------------------------------------------------ setup

setup() {
  python3 "$DEMO/make_library.py"
  start
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
  local c; c=$(container)
  rm -rf "$c/Library/Application Support" "$c/Library/Caches" "$c/Documents"
  mkdir -p "$c/Library/Application Support/Mangaki/local"
  cp -R "$BUILD/local/." "$c/Library/Application Support/Mangaki/local/"

  drive "launch en"; sleep 4
  xcrun simctl openurl "$SIM" "mangaki://add-server?url=$SERVER_URL&user=reader&password=demo-pass&name=Home%20library"
  sleep 2; drive "alert Open" 2>/dev/null || true; sleep 3
  drive "tapid Save"; sleep 2

  # Local files on, so its titles show in Browse.
  drive "tap 324 815"; sleep 1.5; drive "tap 200 192"; sleep 2
  drive "tap 337 194"; sleep 1; drive "tapid BackButton"; sleep 1

  # Library, with a reading status each. Menu rows: Reading 366, Planning 408, Completed 449.
  drive "tap 156 815"; sleep 3
  local entry
  for entry in "Hollow Peak:449" "Foxglove Inn:449" "The Last Lantern:408" "Midnight Tram:366" \
               "Salt Wind:366" "Sky Whale Post:408" "Starfall Academy:366" "Iron Petal:366" "Neon Koi:366"; do
    drive "tapid ${entry%:*}"; sleep 2.5
    drive "tap 360 357"; sleep 1.2; drive "tap 230 ${entry##*:}"; sleep 1
    drive "tapid BackButton"; sleep 1.2
  done

  # Downloads.
  drive "tap 72 815"; sleep 2
  for entry in "The Last Lantern:All chapters" "Midnight Tram:All chapters" "Salt Wind:Unread chapters" \
               "Starfall Academy:Unread chapters" "Foxglove Inn:All chapters" "Neon Koi:Unread chapters"; do
    drive "tapid ${entry%:*}"; sleep 2.5
    drive "tapid Select"; sleep 1; drive "tapat -46 0 Done"; sleep 1
    drive "tapid ${entry#*:}"; sleep 1; drive "tap 225 801"; sleep 3
    drive "tapid BackButton"; sleep 1.2
  done
  sleep 10

  # Read Neon Koi up to chapter 11 in the webtoon reader.
  drive "tapid Neon Koi"; sleep 2.5; drive "tap 160 357"; sleep 3
  local i
  for i in $(seq 1 20); do drive "drag 200 750 200 100 2500"; done
  sleep 1; drive "tap 200 437"; sleep 1; drive "tap 32 92"; sleep 2
  drive "tapid BackButton"; sleep 1
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
  sleep 1

  seed_history
  rm -rf "$SNAPSHOT"; mkdir -p "$SNAPSHOT"
  cp "$(database)"* "$SNAPSHOT/"
  echo "setup done; snapshot in ${SNAPSHOT#$ROOT/}"
}

# The iPad starts from the iPhone snapshot rather than tapping the whole setup
# again: it adds the server (its own Keychain needs the password), moves the
# snapshot over to the new server id and queues the downloads again, which the
# app fetches on launch.
ipad_setup() {
  local phone="$BUILD/snapshot"
  [[ -d "$phone" ]] || { echo "run '$0 setup' on the iPhone first" >&2; exit 1; }
  start
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
  local c; c=$(container)
  rm -rf "$c/Library/Application Support" "$c/Library/Caches" "$c/Documents"
  mkdir -p "$c/Library/Application Support/Mangaki/local"
  cp -R "$BUILD/local/." "$c/Library/Application Support/Mangaki/local/"

  drive "launch en"; sleep 4
  xcrun simctl openurl "$SIM" "mangaki://add-server?url=$SERVER_URL&user=reader&password=demo-pass&name=Home%20library"
  sleep 2; drive "alert Open" 2>/dev/null || true; sleep 3
  # The form sheet is short on iPad: Save sits below the fold.
  drive "drag 515 950 515 500 400"; sleep 1.5; drive "tap 316 971"; sleep 2
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true; sleep 1

  local id; id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["id"])' \
    "$c/Library/Application Support/Mangaki/personal-servers.json")
  rm -f "$(database)"*
  cp "$phone/"* "$(dirname "$(database)")/"
  python3 - "$(database)" "$id" <<'PY2'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1]); new = sys.argv[2]
old = db.execute("SELECT substr(id, 7) FROM source WHERE id LIKE 'komga:%'").fetchone()[0]
columns = {"source": ["id"], "manga": ["id", "source_id"], "chapter": ["id", "manga_id"],
           "page": ["id", "chapter_id"], "progress": ["manga_id", "chapter_id"],
           "reading_session": ["manga_id", "chapter_id", "source_id"],
           "download_item": ["chapter_id", "manga_id"]}
db.execute("PRAGMA foreign_keys = OFF")
for table, cols in columns.items():
    for col in cols:
        db.execute(f"UPDATE {table} SET {col} = replace({col}, ?, ?)", (old, new))
# The history was seeded relative to the iPhone setup day; move it to today
# so the streak and the activity chart end now.
days = db.execute("SELECT julianday(date('now', 'localtime')) - julianday(date(max(started_at)))"
                  " FROM reading_session").fetchone()[0]
for col in ("started_at", "ended_at"):
    db.execute(f"UPDATE reading_session SET {col} = strftime('%Y-%m-%d %H:%M:%f', {col}, ? || ' days')", (str(int(days)),))
db.execute("UPDATE page SET local_path = NULL")
db.execute("UPDATE chapter SET download_status = 'queued', download_local_path = NULL WHERE download_status = 'completed'")
db.execute("UPDATE download_item SET status = 'queued', completed_pages = 0, started_at = NULL, completed_at = NULL")
db.commit()
print(f"server {old} -> {new}")
PY2
  drive "launch en"; sleep 60   # downloads run on launch
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true; sleep 1
  sqlite3 "$(database)" "SELECT download_status, count(*) FROM chapter GROUP BY 1"
  rm -rf "$SNAPSHOT"; mkdir -p "$SNAPSHOT"
  cp "$(database)"* "$SNAPSHOT/"
  echo "ipad setup done; snapshot in ${SNAPSHOT#$ROOT/}"
}

# 30 days of reading on the other titles, for the profile stats and the
# unread counts. Neon Koi keeps the real sessions from the reader.
seed_history() {
  python3 - "$(database)" <<'PY'
import random, sqlite3, sys, uuid
from datetime import datetime, timedelta, timezone
db = sqlite3.connect(sys.argv[1])
r = random.Random(7)
plan = {"Iron Petal": 46, "Starfall Academy": 31, "Salt Wind": 19, "Midnight Tram": 12,
        "Hollow Peak": 31, "Foxglove Inn": 24, "Sky Whale Post": 6}
today = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
fmt = lambda d: d.astimezone(timezone.utc).strftime("%Y-%m-%d %H:%M:%S.000")
queue = []
for title, upto in plan.items():
    manga_id, source = db.execute("SELECT id, source_id FROM manga WHERE title = ?", (title,)).fetchone()
    chapters = db.execute("SELECT id FROM chapter WHERE manga_id = ? AND number <= ? ORDER BY number", (manga_id, upto)).fetchall()
    db.execute("UPDATE chapter SET read = 1 WHERE manga_id = ? AND number <= ?", (manga_id, upto))
    queue += [(manga_id, source, c[0]) for c in chapters]
r.shuffle(queue)
days = [d for d in range(29, 0, -1) if d > 13 and r.random() < 0.75 or d <= 13]  # a 13-day streak, gaps before
for i, item in enumerate(queue):
    day = days[i % len(days)]
    start = today - timedelta(days=day) + timedelta(hours=r.choice([8, 13, 19, 21, 22]), minutes=r.randrange(60))
    end = start + timedelta(minutes=r.uniform(4, 11))
    db.execute("INSERT INTO reading_session (id, manga_id, chapter_id, source_id, started_at, ended_at, completed) "
               "VALUES (?, ?, ?, ?, ?, ?, 1)", (str(uuid.uuid4()).upper(), item[0], item[2], item[1], fmt(start), fmt(end)))
db.commit()
print(f"seeded {len(queue)} sessions")
PY
}

# ------------------------------------------------------------------ capture

# Serves the demo library in this language: chapter titles, summaries and
# genres come from the server whenever the app opens a title.
serve_language() {
  local lang="$1"
  python3 "$DEMO/make_library.py" --lang "$lang" >/dev/null
  # Wait for tanaki's rescan: every book titled in this language.
  python3 - "$WORK/tanaki/tanaki.db" "$(l10n "$lang" 'Chapter %@')" <<'PY'
import json, sqlite3, sys, time
db_path, word = sys.argv[1:]
for _ in range(120):
    db = sqlite3.connect(db_path, timeout=30)
    rows = db.execute("SELECT dto FROM books").fetchall()
    db.close()
    titles = [json.loads(r[0])["metadata"]["title"] for r in rows]
    if titles and all(t.startswith(word.split("%@")[0]) and t.endswith(word.split("%@")[1]) for t in titles):
        break
    time.sleep(1)
else:
    sys.exit("tanaki did not pick up the new language")
PY
  date_books
}

# tanaki dates a book by when it first saw the file, so every chapter would
# read "today". Give them the weekly release dates the generator uses.
date_books() {
  python3 - "$WORK/tanaki/tanaki.db" "$DEMO" <<'PY'
import json, sqlite3, sys
from datetime import datetime, timezone
sys.path.insert(0, sys.argv[2])
from make_library import release_date
titles = {t["id"]: t for t in json.load(open(f"{sys.argv[2]}/titles.json"))}
db = sqlite3.connect(sys.argv[1], timeout=30)
for book_id, dto in db.execute("SELECT id, dto FROM books").fetchall():
    d = json.loads(dto)
    series, name = d["url"].split("/")
    day = release_date(titles[series], int(name.split(".")[0]))
    when = datetime(day.year, day.month, day.day, 12, tzinfo=timezone.utc)
    d["created"] = when.strftime("%Y-%m-%dT%H:%M:%SZ")
    db.execute("UPDATE books SET created = ?, dto = ? WHERE id = ?",
               (int(when.timestamp()), json.dumps(d, ensure_ascii=False), book_id))
db.commit()
PY
}

# Chapter titles and the Neon Koi page in the capture language.
localize_database() {
  local lang="$1"
  python3 - "$(database)" "$lang" "$DEMO/titles.json" "$(l10n "$lang" 'Chapter %@')" <<'PY'
import json, sqlite3, sys
from pathlib import Path
db_path, lang, titles, word = sys.argv[1:]
sys.path.insert(0, str(Path(titles).parent))
from make_library import release_date
db = sqlite3.connect(db_path)
db.execute("UPDATE chapter SET title = replace(?, '%@', CAST(CAST(number AS INTEGER) AS TEXT)) "
           "WHERE manga_id LIKE 'komga:%'", (word,))
for t in json.load(open(titles)):
    text = {"summary": t["summary"], "genres": t["genres"]} | t.get("i18n", {}).get(lang, {})
    db.execute("UPDATE manga SET description = ?, genres = ? WHERE title = ?",
               (text["summary"] or None, json.dumps(text["genres"], ensure_ascii=False), t["title"]))
    # The app keeps a book's created date when its release date has no time.
    for number in range(1, t["chapters"] + 1):
        db.execute("UPDATE chapter SET published_at = ? WHERE number = ? AND manga_id = "
                   "(SELECT id FROM manga WHERE title = ?)",
                   (f"{release_date(t, number)} 12:00:00.000", number, t["title"]))
db.commit()
PY
}

capture() {
  local lang="$1" out="$RAW/$1"
  echo "$lang"
  xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
  sleep 1
  rm -f "$(database)"*
  cp "$SNAPSHOT/"* "$(dirname "$(database)")/"
  localize_database "$lang"
  serve_language "$lang"

  drive "launch $lang"; sleep 5
  shot "$out/01.png"

  drive "tapid Neon Koi"; sleep 3
  shot "$out/03.png"

  if [[ "$DEVICE" == ipad ]]; then
    local cont; cont=$(l10n "$lang" 'Continue · ch. %@' | sed 's/%@/12/'); drive "tapat 0 0 $cont"; sleep 3  # tapid would read the trailing 12 as an index
    drive "drag 516 1100 516 450 600"; sleep 1.5
    drive "tap 516 688"; sleep 1.2
    shot "$out/02.png"
    drive "tap 40 31"; sleep 2
  else
    drive "tap 160 357"; sleep 3
    drive "drag 200 640 200 250 600"; sleep 1.5
    drive "tap 200 437"; sleep 1.2
    shot "$out/02.png"
    drive "tap 32 92"; sleep 2
  fi
  drive "tapid BackButton"; sleep 1.5

  if [[ "$DEVICE" == ipad ]]; then drive "tapid arrow.down.circle"; else drive "tap 38 82"; fi
  sleep 2.5
  shot "$out/04.png"
  drive "tapid BackButton"; sleep 1

  if [[ "$DEVICE" == ipad ]]; then drive "tap 653 54"; sleep 1.5; drive "tap 516 164"
  else drive "tap 324 815"; sleep 1.5; drive "tap 200 192"; fi
  sleep 2.5
  shot "$out/05.png"
  drive "tapid BackButton"; sleep 1

  local profile; profile=$(l10n "$lang" Profile)
  drive "scrollto $profile"; sleep 0.5
  drive "tapid $profile"; sleep 2.5
  shot "$out/06.png"
  drive "tapid BackButton"; sleep 0.5
}

case "${1:-}" in
  setup) if [[ "$DEVICE" == ipad ]]; then ipad_setup; else setup; fi ;;
  start) start ;;  # just the simulator, server and driver, for poking by hand
  *)
    [[ -d "$SNAPSHOT" ]] || { echo "run '$0 setup' first" >&2; exit 1; }
    start
    langs=("$@"); [[ ${#langs[@]} -gt 0 ]] || langs=("${LANGUAGES[@]}")
    for lang in "${langs[@]}"; do capture "$lang"; done
    ;;
esac
