#!/usr/bin/env bash
# Runs inside the Android TV emulator (see .github/workflows/screenshots.yml).
# Loads a free playlist through the debug-only DemoHook, then walks through the screens with the
# remote's keys and photographs each one.
set -u
PKG=io.github.isochromic.tv
OUT=screenshots/android
mkdir -p "$OUT"

# The pretend Xtream server for Movies and Shows (runs on this machine, stopped when the script ends).
python3 -m venv /tmp/mockenv >/dev/null 2>&1 && /tmp/mockenv/bin/pip install -q pillow
/tmp/mockenv/bin/python .github/scripts/mock-xtream.py 8080 > "$OUT/mock-xtream-log.txt" 2>&1 &
MOCK_PID=$!
trap 'kill $MOCK_PID 2>/dev/null' EXIT

adb wait-for-device
adb install -r app/build/outputs/apk/debug/app-debug.apk

shot() { sleep "${2:-1.5}"; adb exec-out screencap -p > "$OUT/android-$1.png"; echo "shot $1"; }
key()  { adb shell input keyevent "$1"; sleep "${2:-1.5}"; }

# Waits up to 5 minutes for the app's READY line (playlist, groups and guide loaded).
wait_ready() {
  for i in $(seq 1 150); do
    adb logcat -d -s OrkaDemo:I | grep -q READY && break
    sleep 2
  done
  adb logcat -d -s OrkaDemo:I | tail -n 5
}

# Started through the exported home-screen entry (MainActivity itself isn't exported, so the
# command line is not allowed to start it directly). The extras are passed on to the app.
launch() {
  adb logcat -c
  adb shell am start -W -n "$PKG/.OrkaLauncher" \
    --es demo_m3u "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8" \
    --es demo_keep "USA,UK,Canada,Australia,Ireland" \
    --es demo_favorites 6 \
    --es demo_teams "'NFL:Dallas Cowboys|NBA:Los Angeles Lakers'" \
    "$@"
  wait_ready
}

# The emulator's network can take a moment after boot; without it the playlist can't be added.
for i in $(seq 1 60); do
  adb shell ping -c 1 -W 2 raw.githubusercontent.com >/dev/null 2>&1 && break
  sleep 2
done

# Each screen starts from a fresh launch (the extras pick the screen), so a change in the menu's
# order doesn't send the keys to the wrong place.
again() { adb shell am force-stop "$PKG"; launch "$@"; }

launch --es demo_section home --es demo_featured spotlight,sports

# Home: Spotlight slider, then the rows under it.
shot 01-home-menu 4
key KEYCODE_DPAD_RIGHT;  shot 02-home-spotlight 1.5
key KEYCODE_DPAD_RIGHT;  key KEYCODE_DPAD_RIGHT; shot 03-home-next-slide 1.5
key KEYCODE_DPAD_DOWN;   shot 04-home-games 1.5
key KEYCODE_DPAD_DOWN;   key KEYCODE_DPAD_DOWN; shot 05-home-rows 1.5
adb logcat -d -s OrkaDemo:I > "$OUT/demo-log.txt"

# Home with the Compact style.
again --es demo_section home --es demo_featured compact,sports
shot 06-home-compact 4
key KEYCODE_DPAD_RIGHT;  shot 07-home-compact-focus 1.5

# TV Guide: menu, groups column, channels (full width), a program further down.
again --es demo_section guide
shot 08-guide-menu 3
key KEYCODE_DPAD_RIGHT;  shot 09-guide-groups 1.5
key KEYCODE_DPAD_RIGHT;  shot 10-guide-channels 2
key KEYCODE_DPAD_DOWN;   key KEYCODE_DPAD_DOWN;  key KEYCODE_DPAD_RIGHT; shot 11-guide-program 1.5

# Player: just started, a moment later, paused, then Back = small window while browsing.
again --es demo_section guide --es demo_play first
shot 12-player 2
shot 13-player-later 6
key KEYCODE_DPAD_CENTER; shot 14-player-paused 1.5
key KEYCODE_DPAD_CENTER 1
key KEYCODE_BACK;        shot 15-mini-player 2

again --es demo_section sports
key KEYCODE_DPAD_RIGHT;  shot 16-sports 2
key KEYCODE_DPAD_DOWN;   key KEYCODE_DPAD_CENTER; shot 17-game-detail 2

again --es demo_section favorites
key KEYCODE_DPAD_RIGHT;  shot 18-favorites 2
again --es demo_section search
shot 19-search 2

again --es demo_section settings
key KEYCODE_DPAD_RIGHT;  shot 20-settings 2
for i in 1 2 3 4 5 6; do key KEYCODE_DPAD_DOWN 0.6; done; shot 21-settings-lower 1.5
for i in 1 2 3 4 5 6; do key KEYCODE_DPAD_DOWN 0.6; done; shot 22-settings-more 1.5
for i in 1 2 3 4 5 6 7 8; do key KEYCODE_DPAD_DOWN 0.6; done; shot 23-settings-end 1.5

# Settings > Home > Featured.
again --es demo_section home --es demo_featured spotlight,sports,live --es demo_open featured
shot 24-featured-settings 3
key KEYCODE_BACK;        shot 25-home-mixed 4

# Movies and Shows need an Xtream login: a pretend server on this machine (mock-xtream.py) serves
# made-up titles with generated posters. The emulator sees this machine as 10.0.2.2.
MOCK=http://10.0.2.2:8080
xlaunch() {
  adb shell am force-stop "$PKG"
  adb logcat -c
  adb shell am start -W -n "$PKG/.OrkaLauncher" --es demo_xtream "$MOCK" "$@"
  wait_ready
}
xlaunch --es demo_section movies --es demo_vod movies,series
shot 26-movies-menu 4
key KEYCODE_DPAD_RIGHT;  shot 27-movies 2
key KEYCODE_DPAD_DOWN;   shot 28-movies-row2 1.5
key KEYCODE_DPAD_DOWN;   key KEYCODE_DPAD_DOWN;  shot 29-movies-lower 1.5
key KEYCODE_DPAD_CENTER; shot 30-movie-opened 3
adb logcat -d -s OrkaDemo:I >> "$OUT/demo-log.txt"

xlaunch --es demo_section shows
shot 31-shows-menu 4
key KEYCODE_DPAD_RIGHT;  shot 32-shows 2
key KEYCODE_DPAD_DOWN;   key KEYCODE_DPAD_DOWN;  shot 33-shows-lower 1.5

xlaunch --es demo_section movies --es demo_detail movies:Orbital
shot 34-movie-detail 4
key KEYCODE_DPAD_DOWN;   shot 35-movie-detail-down 1.5

xlaunch --es demo_section shows --es demo_detail series:Westward
shot 36-show-detail 4
key KEYCODE_DPAD_DOWN;   shot 37-show-detail-episodes 1.5
key KEYCODE_DPAD_DOWN;   key KEYCODE_DPAD_RIGHT; shot 38-show-detail-more 1.5

xlaunch --es demo_section home --es demo_featured spotlight,movies,series
shot 39-home-movies-shows 8
key KEYCODE_DPAD_RIGHT;  shot 40-home-movies-shows-focus 1.5
key KEYCODE_DPAD_RIGHT;  key KEYCODE_DPAD_RIGHT; shot 41-home-movies-shows-next 1.5
adb logcat -d -s OrkaDemo:I >> "$OUT/demo-log.txt"
