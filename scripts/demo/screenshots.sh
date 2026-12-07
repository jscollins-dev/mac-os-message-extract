#!/usr/bin/env bash
# Renders README screenshots from a synthetic Messages database, so no real
# contacts or messages appear. Output: docs/screenshots/*.png
#
# Usage: scripts/demo/screenshots.sh
# Set MESSAGE_EXTRACT_BIN to a prebuilt binary to skip the build.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$ROOT/docs/screenshots"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/message-extract-demo.XXXXXX")"
APP_PID=""
cleanup() {
  [[ -n "$APP_PID" ]] && kill "$APP_PID" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

BIN="${MESSAGE_EXTRACT_BIN:-}"
if [[ -z "$BIN" ]]; then
  swift build --package-path "$ROOT" --scratch-path "$WORK/build"
  BIN="$WORK/build/debug/MessageExtract"
fi

python3 "$ROOT/scripts/demo/make_demo_db.py" "$WORK/data"
swiftc -O "$ROOT/scripts/demo/window_id.swift" -o "$WORK/window_id"
if ! "$WORK/window_id" --check-permission; then
  echo "Allow your terminal to record the screen (System Settings > Privacy & Security > Screen Recording), then rerun." >&2
  exit 1
fi
# The app copies each database it opens into the user temp folder and deletes
# the copies at quit and at the next launch; this script also removes any it finds.
APP_TEMP="$(getconf DARWIN_USER_TEMP_DIR)"
mkdir -p "$OUT"

# shot NAME SCENE [CONVERSATION] [SEARCH]
shot() {
  local name="$1" scene="$2" conversation="${3:-}" search="${4:-}"
  local before=() f
  for f in "$APP_TEMP"/MessageExtract-*; do [[ -e "$f" ]] && before+=("$f"); done
  MESSAGE_EXTRACT_DEMO_DB="$WORK/data/chat.db" \
  MESSAGE_EXTRACT_DEMO_NAMES="$WORK/data/names.json" \
  MESSAGE_EXTRACT_DEMO_SCENE="$scene" \
  MESSAGE_EXTRACT_DEMO_CONVERSATION="$conversation" \
  MESSAGE_EXTRACT_DEMO_SEARCH="$search" \
    "$BIN" >"$WORK/app.log" 2>&1 &
  local pid=$!
  APP_PID=$pid
  local win=""
  for _ in $(seq 1 50); do
    win="$("$WORK/window_id" "$pid" 2>/dev/null || true)"
    [[ -n "$win" ]] && break
    sleep 0.2
  done
  if [[ -z "$win" ]]; then
    kill "$pid" 2>/dev/null || true
    echo "no window for $name" >&2
    return 1
  fi
  sleep "${SETTLE_SECONDS:-2.5}"  # let animations, loading and the sheet settle
  win="$("$WORK/window_id" "$pid")"
  local id wx wy ww
  read -r id wx wy ww _ <<<"$win"
  screencapture -x -o -l "$id" "$OUT/$name.png"
  # Onboarding is a sheet over the main window: crop the capture to the sheet.
  if [[ "$scene" == onboarding-* ]]; then
    local sx sy sw sh scale
    read -r _ sx sy sw sh <<<"$("$WORK/window_id" "$pid" smallest)"
    scale=$(( $(sips -g pixelWidth "$OUT/$name.png" | awk '/pixelWidth/ {print $2}') / ww ))
    sips -c $(( sh * scale )) $(( sw * scale )) \
      --cropOffset $(( (sy - wy) * scale )) $(( (sx - wx) * scale )) \
      "$OUT/$name.png" >/dev/null
  fi
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  APP_PID=""
  for f in "$APP_TEMP"/MessageExtract-*; do
    [[ -e "$f" ]] || continue
    [[ " ${before[*]-} " == *" $f "* ]] || rm -f "$f"
  done
  if grep -q '^demo mode:' "$WORK/app.log"; then
    cat "$WORK/app.log" >&2
    return 1
  fi
  echo "captured $name"
}

shot onboarding-1-welcome onboarding-welcome
shot onboarding-2-full-disk-access onboarding-fulldisk
shot onboarding-3-contacts onboarding-contacts
shot onboarding-4-contacts-connected onboarding-contacts-granted
shot onboarding-5-tip-search onboarding-tutorial-0
shot onboarding-6-tip-export onboarding-tutorial-2
shot conversation main "Maya Okafor"
shot search main "Maya Okafor" "coffee"
shot group-chat main "Climbing Crew"
shot export export "Maya Okafor"
