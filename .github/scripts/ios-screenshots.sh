#!/usr/bin/env bash
# Runs on the macOS runner (see .github/workflows/screenshots.yml). Starts an iPhone simulator,
# installs the debug build, and photographs each screen using the demo-mode launch arguments.
set -eu
OUT=screenshots/ios
mkdir -p "$OUT"
BUNDLE=io.github.isochromic.tv
APP=ios/build/Build/Products/Debug-iphonesimulator/Orka.app

UDID=$(xcrun simctl list devices available | grep -E "iPhone 17 Pro \(" | head -1 | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}' || true)
if [ -z "$UDID" ]; then
  UDID=$(xcrun simctl list devices available | grep -E "iPhone" | head -1 | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}')
fi
echo "Simulator: $UDID"
xcrun simctl boot "$UDID" || true
# Matters on the owner's MacBook, which isn't wiped after the run.
trap 'xcrun simctl shutdown "$UDID" || true' EXIT
xcrun simctl bootstatus "$UDID" -b
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 \
  --wifiBars 3 --cellularMode active --cellularBars 4 || true
xcrun simctl install "$UDID" "$APP"

launch() {
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  # Remove the previous launch's "ready" marker, or the next wait would return at once.
  rm -f "$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)/tmp/orka_demo_ready" 2>/dev/null || true
  xcrun simctl launch "$UDID" "$BUNDLE" "$@"
}
wait_ready() {
  local data; data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
  for i in $(seq 1 "${1:-60}"); do
    [ -f "$data/tmp/orka_demo_ready" ] && return 0
    sleep 2
  done
  echo "not ready after wait"
}
shot() { sleep "${2:-2}"; xcrun simctl io "$UDID" screenshot "$OUT/ios-$1.png"; echo "shot $1"; }

film_start() { xcrun simctl io "$UDID" recordVideo --codec h264 --force "$OUT/ios-$1.mp4" & FILM=$!; sleep 2; }
film_stop() {
  kill -INT "$FILM" 2>/dev/null || true
  for i in $(seq 1 15); do kill -0 "$FILM" 2>/dev/null || break; sleep 1; done
  kill "$FILM" 2>/dev/null || true
  wait "$FILM" || true
}

# Movie and show pages, from Jellyfin's public demo server (iPhone, then iPad).
title_pages() {
  launch -orkaJellyfin "https://demo.jellyfin.org/stable|demo|" -orkaTitle movies; wait_ready 60; shot "$1movie-page" 3
  # Filmed too: how the page fills in while it opens.
  film_start "$1show-page-opening"
  launch -orkaTitle shows; wait_ready 60; shot "$1show-page" 3
  film_stop
  film_start "$1movie-page-opening"
  launch -orkaTitle movies -orkaTitleRank 2; wait_ready 60
  film_stop
}

if [ "${WHICH:-both}" = "ios-titles" ]; then
  title_pages 12-
  for n in 1 2 3; do launch -orkaTitle movies -orkaTitleRank $n; wait_ready 60; shot "12-movie-page-$n" 3; done
  xcrun simctl shutdown "$UDID"
  UDID=$(xcrun simctl list devices available | grep -E "iPad Pro" | head -1 | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}')
  xcrun simctl boot "$UDID"
  xcrun simctl bootstatus "$UDID" -b
  xcrun simctl install "$UDID" "$APP"
  title_pages 12-ipad-
  exit 0
fi

launch
wait_ready 15
shot 01-welcome 2

launch -orkaDemoM3U "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8" \
  -orkaKeepGroups "USA,UK,Canada,Australia,Ireland" -orkaFavorites 6 -orkaRecents 4 \
  -orkaTeams "NFL:Dallas Cowboys|NBA:Los Angeles Lakers" -orkaTab home -orkaFeaturedStyle spotlight
wait_ready 150
shot 02-home 3

launch -orkaTab guide;                          wait_ready 30; shot 03-guide 3
launch -orkaTab guide -orkaGuideGroup USA;      wait_ready 30; shot 04-guide-usa 3
launch -orkaTab sports;                         wait_ready 30; shot 05-sports 4
launch -orkaTab movies;                         wait_ready 30; shot 05b-movies 3
launch -orkaTab shows;                          wait_ready 30; shot 05c-shows 3
launch -orkaTab favorites;                      wait_ready 30; shot 06-favorites 3
launch -orkaTab search -orkaSearch news;        wait_ready 30; shot 07-search 3
launch -orkaTab home -orkaSettings 1;           wait_ready 30; shot 08-settings 3
launch -orkaTab home -orkaFeaturedStyle compact; wait_ready 30; shot 09-home-compact 10
launch -orkaTab home -orkaFeaturedStyle compact -orkaFeaturedKinds sports,live; wait_ready 30; shot 10-home-mixed 12
launch -orkaTab home -orkaFeaturedStyle spotlight -orkaFeaturedKinds sports; wait_ready 30
