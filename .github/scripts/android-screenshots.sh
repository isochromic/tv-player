#!/usr/bin/env bash
# Runs inside the Android TV emulator (see .github/workflows/screenshots.yml).
# Loads a free playlist through the debug-only DemoHook, then walks through the screens with the
# remote's keys and photographs each one.
set -u
PKG=io.github.isochromic.tv
OUT=screenshots/android
mkdir -p "$OUT"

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

launch --es demo_section home --es demo_featured spotlight,sports

# Home: Spotlight slider, then the rows under it.
shot 01-home-menu 4
key KEYCODE_DPAD_RIGHT;  shot 02-home-spotlight 1.5
key KEYCODE_DPAD_RIGHT;  key KEYCODE_DPAD_RIGHT; shot 03-home-next-slide 1.5
key KEYCODE_DPAD_DOWN;   shot 04-home-games 1.5
key KEYCODE_DPAD_DOWN;   key KEYCODE_DPAD_DOWN; shot 05-home-rows 1.5
key KEYCODE_DPAD_UP;     key KEYCODE_DPAD_UP;   key KEYCODE_DPAD_UP; shot 05b-home-back-up 2
# Back opens the menu on Home; one down is the TV Guide.
key KEYCODE_BACK;        key KEYCODE_DPAD_DOWN; shot 06-menu-guide 2
key KEYCODE_DPAD_RIGHT;  shot 07-guide-groups 1
key KEYCODE_DPAD_RIGHT;  shot 08-guide-channels 2
key KEYCODE_DPAD_DOWN;   key KEYCODE_DPAD_DOWN;  shot 09-guide-details 1
key KEYCODE_DPAD_LEFT;   shot 10-groups-back 1
key KEYCODE_DPAD_DOWN;   key KEYCODE_DPAD_DOWN;  shot 11-other-group 2
key KEYCODE_DPAD_LEFT;   key KEYCODE_DPAD_DOWN;  shot 12-sports-menu 2
key KEYCODE_DPAD_RIGHT;  shot 13-sports 2
key KEYCODE_DPAD_LEFT;   key KEYCODE_DPAD_DOWN;  key KEYCODE_DPAD_RIGHT; shot 14-favorites 2
# Search: stay in the menu (going into the search box opens the on-screen keyboard).
key KEYCODE_DPAD_LEFT;   key KEYCODE_DPAD_DOWN;  shot 15-search-menu 2
key KEYCODE_DPAD_DOWN;   key KEYCODE_DPAD_RIGHT; shot 16-settings 2
for i in 1 2 3 4 5 6; do key KEYCODE_DPAD_DOWN 0.6; done; shot 17-settings-lower 1.5
for i in 1 2 3 4 5 6; do key KEYCODE_DPAD_DOWN 0.6; done; shot 18-settings-more 1.5
adb logcat -d -s OrkaDemo:I > "$OUT/demo-log.txt"

# Home with the Compact style.
adb shell am force-stop "$PKG"
launch --es demo_section home --es demo_featured compact,sports
shot 19-home-compact 4
key KEYCODE_DPAD_RIGHT;  shot 20-home-compact-focus 1.5
key KEYCODE_DPAD_DOWN;   key KEYCODE_DPAD_DOWN;  key KEYCODE_DPAD_DOWN; shot 20b-home-compact-down 1.5
key KEYCODE_DPAD_UP;     key KEYCODE_DPAD_UP;    key KEYCODE_DPAD_UP;   shot 20c-home-compact-back-up 2

# Settings > Home > Featured with Sports and Live TV mixed; then Home with both kinds of slides.
adb shell am force-stop "$PKG"
launch --es demo_section home --es demo_featured spotlight,sports,live --es demo_open featured
shot 21-featured-settings 3
for i in 1 2 3 4 5 6 7 8; do key KEYCODE_DPAD_DOWN 0.6; done; shot 22-featured-settings-lower 1.5
key KEYCODE_BACK;        shot 23-home-mixed 4
key KEYCODE_DPAD_RIGHT;  key KEYCODE_DPAD_RIGHT; shot 24-home-mixed-next 1.5
