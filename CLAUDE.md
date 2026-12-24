# Kroma — project guide for Claude

Kroma (renamed from Remo, then Orka; repo `isochromic/tv-player`) is a personal IPTV player for Android TV / Google TV, built for the owner's
**Nvidia Shield (2015, Android TV 11)** and **onn 4K Plus (Google TV, 2GB RAM)**.
The owner is not a developer: explain things plainly, keep changes working, and
ship them as installable builds.

## How builds and installs work

- Checking Android code without a GitHub build (works in the cloud sandbox): install the SDK from dl.google.com with `sdkmanager` into /tmp, copy the repo
  there, `gradle :app:compileDebugKotlin`; if Maven Central answers 429, add `https://maven-central.storage-download.googleapis.com/maven2/` first. Robolectric renders screens too.
- No local Android SDK is needed. Every push to `main` triggers GitHub Actions
  (`.github/workflows/build.yml`), which builds a signed release APK and publishes
  it as the latest GitHub release (`tvapp.apk`). Docs-only (`*.md`) changes don't build.
- Install/update on a TV box: Downloader app → code **3046527**
  (= https://github.com/isochromic/tv-player/releases/latest/download/tvapp.apk; the owner's
  AFTVnews code. The old code 1320771 points at the previous repo and installs the old app).
- Signing: the PKCS12 key (alias `release`) is NOT in the repo. CI decodes the repo secret
  `KEYSTORE_BASE64` into `signing/release.p12` (git-ignored) and uses `KEYSTORE_PASSWORD`; the build
  fails if either secret is missing. The owner keeps the original .p12 file backed up. Never change the key or `applicationId` (`io.github.isochromic.tv`),
  or updates stop installing over the existing app.
- Release builds run R8 (`isMinifyEnabled`, `app/proguard-rules.pro`, `-dontobfuscate` so crash logs keep names);
  added Dec 2026 for speed (Compose was running unoptimized). `android-check.yml` builds the release too, and the
  Screenshots workflow builds its debug app with `-PminifyDebug=true`, so the emulator walk-through tests R8 code.
  Speed rules from the same pass: the side menu switches screens only after resting 280ms on an item (or OK/▶),
  never per D-pad press; the game matcher and the channel-by-key index (`channelIndex`) are built off the main
  thread in `rebuildVisible` (use them as `remember` keys: `vm.matcherVersion`, `vm.channelIndex`).
- After pushing, check the run at https://github.com/isochromic/tv-player/actions and fix
  any compile errors before telling the owner a build is ready.
- **No build without Alex's go-ahead** (Alex, 23 Dec 2026): make the change, then remind Alex what is waiting and ask;
  never start a build on your own. A push to `main` starts builds by itself (Android release, iOS checks, TestFlight),
  so put `[skip ci]` in the last commit's message. After the go-ahead, start the workflow by hand and confirm it succeeded.
- **Push straight to `main`** (owner's choice, "Option A"): even when a session is
  assigned a `claude/...` branch, put finished work on `main`. No pull requests needed. If the app is ever
  opened to other users, switch to PRs plus separate test vs stable releases.
- If the owner enables wireless debugging on a box, `adb connect <ip>:5555`, then
  `adb install -r tvapp.apk` and `adb logcat` are the fastest test loop.

## Stack

Kotlin 2.0.21, AGP 8.7.3, Gradle 8.10.2 (CI installs it; no wrapper jar in repo),
Jetpack Compose + `androidx.tv:tv-material` 1.0.0, Media3/ExoPlayer 1.5.1 (+HLS, OkHttp
data source), OkHttp 4.12, Coil 2.7, org.json for parsing. minSdk 26, target 34.
No DI, no Room yet. State lives in `AppViewModel` as Compose `mutableStateOf`.

## Code map (`app/src/main/java/io/github/isochromic/tv/`)

- `AppViewModel.kt` — all app state: playlists, channels, favorites, search, settings,
  sports, playback queue.
- `data/XtreamClient.kt` — Xtream Codes API (`player_api.php`), stream URLs
  (`/live/{user}/{pass}/{id}.ts|m3u8`). Fields may be strings or numbers; use `str()`.
- `data/Repository.kt` — caches category/stream JSON on disk, refreshes after 12h.
- `data/Prefs.kt` — SharedPreferences (playlists, favorites, favorite teams, settings).
- `data/Updater.kt` — in-app updater: GitHub `releases/latest`, compares the tag's
  build number (`v0.1.N`) with `versionCode` (both = CI run number), downloads
  `tvapp.apk` to cache, installs via FileProvider (`${applicationId}.files`).
- `data/Sports.kt` — ESPN public scoreboard/teams (`site.api.espn.com`) and
  `ChannelMatcher` (matches games to channels by network aliases and team names).
- `ui/` — `AppRoot` (screen switching + sidebar), `HomeScreen` (featured slider + rows), `GuideScreen` (EPG grid:
  2-hour window, ◀▶ at the edge shifts time, per-channel `get_short_epg` fetched lazily for
  visible rows, max 4 at once, cached 30 min in `AppViewModel.epg`; or List view —
  `GuideListRow`, big channel rows with now-playing + progress, `vm.guideList`), `SportsScreen`
  (game rows, game detail, team picker), `OtherScreens` (Favorites, Search, Settings,
  Add playlist), `Components` (TvRow, TvButton, TvTextField, ChannelList),
  `player/PlayerScreen` (ExoPlayer, reconnect, channel up/down, pause).

## iPhone app (`ios/`)

Native SwiftUI, iOS 26+ (real Liquid Glass: `glassEffect`, `.glass` button styles), iPhone only,
bundle id `io.github.isochromic.tv`. Not run locally (no Swift/Xcode in the cloud sandbox): GitHub's
macOS runner is the compiler/test loop — `.github/workflows/ios.yml` (runs on `ios/**` pushes):
`swift test` for the logic package, then XcodeGen + `xcodebuild` for the simulator. Read failures
with `get_job_logs` (the "Show compile errors" step greps `error:`). The Android release workflow
ignores `ios/**` and `design/**`.

- `ios/OrkaCore/` — Swift package, Foundation only, unit-tested (15 tests): `XtreamClient`
  (login, live categories/streams, short EPG, HLS stream URLs; Codable with `FlexString`/`Lossy`
  for sloppy provider JSON), `Sports` (ESPN), `ChannelMatcher` (port of the Kotlin one),
  `LiveCacheStore` (parsed channel list on disk), `ContentKind` (live/movies/series).
  Android's Kotlin logic is NOT shared; if matcher aliases or parsing change, change both.
- `ios/Orka/` — app. `project.yml` is the XcodeGen spec (the `.xcodeproj` is generated, not
  committed). `AppModel` = all state (@Observable), `PlayerModel` = AVPlayer (HLS only — AVPlayer
  can't play raw .ts; retry/backoff like Android; PiP via AVPlayerLayer; audio continues in the
  mini player bar), `Store` (UserDefaults; playlist logins in Keychain). Views in `Views/`.
- Rules from the first review: the audio session is activated only when playback starts and
  released on stop (never at launch — it would stop the owner's music). Scores refresh from ONE
  app-level loop in `AppModel` (30s live / 120s otherwise, paused in background via scenePhase);
  don't add per-screen refresh loops. Logos go through `ImageLoader`/`RemoteImage` (memory cache,
  off-main decode), not AsyncImage. The mini player shows live video via `PlayerSurface`; On iPhone/iPad there is ONE
  video view (`VideoHostView` in PlayerView.swift) that moves into whichever spot is on screen, so PiP restores into the
  layer that is already playing (separate layers per spot made the restore hitch). Back from PiP never reloads a
  stream that is just buffering (only a failed item or a picture frozen for 6s). The player has a 15s stall
  watchdog and counts a failure once (`retryPending`). Lock screen/headphone controls are wired.
- Search is whole-word (`OrkaCore/ChannelSearch`: each query word must start a word in the name;
  squashed-substring fallback only when nothing matches) — the old squashed search made "|us|"
  match "Museum". Hidden channel groups (Settings > Library > Channel groups, per playlist in
  UserDefaults `hidden_groups_<playlistId>`, quick "by country" tags from `groupPrefix`) are
  removed from `visibleChannels`, which Guide, Search and the game matcher use; favorites/recents
  keep them. Android matches: `data/ChannelSearch.kt` (same rules) and `ui/ChannelGroupsScreen.kt`
  (Settings > Channel groups; `vm.channels` = visible, `vm.allChannels` = everything).
- Language mode is Swift 5 on purpose (fewer strict-concurrency errors without a local compiler).
- Avoid type names that clash with system types (`Category` did; it's `ChannelCategory`).

**Launch/sync policy (owner's priority: get to sports games fast):** at launch only the saved
channel list loads from disk (refreshed in the background only if >12h old) and ESPN scores load
immediately. Guide data is fetched lazily per visible channel (max 4 at once, 30 min cache).
Movies and Series must NEVER sync at launch: they are separate `ContentKind` syncs (see "Movies and Series"
below), started from Settings > Library or the Movies/Shows screens, on both Android and iOS.

**iOS UX decisions:** opens to Home (live/upcoming games summary, recently watched, favorites);
tabs Home (plain "Home" large title — no logo in the UI, per Apple's guidance), Live TV (named "Guide" until Dec 2026; code still says guide; since 23 Dec 2026 iPad, Mac and Android TV say "Live TV" too, Alex), Sports, Favorites, Search; Settings is a sheet from Home.
The iPhone Live TV tab is its OWN design (Alex, Dec 2026, "mini grid"; mockups artifact "Kroma iPhone guide mockups"):
`Views/PhoneGuideView.swift`, a compact time grid (92pt column: logo + channel name under it, name without the "EN|" tag via
`ChannelSearch.withoutPrefix`; logos under 3:1 on the dark tile (WCAG AA for graphics, `OrkaCore/LogoContrast.swift`, tested; see-through
logos only) are drawn white via `ChannelLogo(adaptive:)` → `RemoteImage.whiteIfDark`, Alex's "Fix 2 + 5"; 2 hours across, pinch = 1–4 h saved in `phone_guide_hours`,
lime now line, only three pills (Alex, Dec 2026: ♥ Favorites icon, white, red while selected, All channels, and the group last picked with the Groups button; no filter field, the magnifying glass searches channels), "Today ⌄" jump menu, "Now" button). Swipe sideways = move in time, settling on a quarter hour;
only `GuideSlide.x` changes while the finger moves (rows redraw once it settles; keep it so). Tapping the Live TV tab while it is open scrolls to the top and back to now (`AppModel.liveTVReset`, set from
the tab selection binding in RootView; after scrolling it takes two taps, as iOS uses the first to bring back the shrunken tab bar, and Alex is fine with that).
Live TV starts on All channels on every device, even with favorites (Alex, Dec 2026). Fast scroller (Alex, Dec 2026): `FastScroller` thumb on the right edge (lists over 30
channels), hold 0.2s then drag; a bubble names the channel; thumb position in `FastScrollState` so scrolling redraws only it. Tap a logo = watch, hold =
favorite, tap a program = `ChannelScheduleSheet` (today/tomorrow, Watch, Favorite). iPad narrow windows and the Mac's List
mode still use the old list `GuideView` (group tiles, one list with pinned group headers); its empty/loading states are
`GuideView.States`, shared with the grid.
Touch and hold = favorite. Kid lock (Alex, Dec 2026): the player's lock button (iPhone/iPad) hides the controls and ignores every touch until the lock badge is held 2s (`KidLockOverlay`); edge swipes need a second swipe while locked. The player's swipe-down-to-close ignores drags starting in the top 60pt or while the app was inactive (iPad Control Center closed the video). Player: live TV bottom row is CH− · play/pause · CH+ (no 15s skips on live until DVR exists, Alex Dec 2026); movies/episodes get back 15s · play/pause · ahead 15s (seek
stays within the stream's buffer); swipe up = stream info panel (now/next, picture size, bitrate);
swipe down = close to the mini bar (live TV also has a ⌄ button; movies/episodes have no ⌄; every stream has a ✕ at the far right of the top row that stops playback, Alex Dec 2026; the download size picker keeps the controls up while open). The info panel closes by swiping it down. PiP is the top-right button (full screen
closes when PiP starts; PiP "back to app" reopens it; closing the PiP window stops the stream).
The brand (logo, name, version) lives in Settings > About, not on Home.
iPad navigation (Alex, Dec 2026; mockups artifact "Kroma iPad navigation mockups"): only Apple's tab bar/sidebar
(`padTabs` in RootView). Top bar = Home, Guide, Sports, Movies, Shows, Favorites, Search; Downloads, Settings and the
server's other libraries (`TabSection` "More from <server>", `AppTab.padLibrary(id)` → `PadLibraryTab`) are
`.tabPlacement(.sidebarOnly)`. No Home ⌄ menu, no Home Settings/Search buttons and no per-screen Search button on iPad
(`Device.isPad` in HomeView / `SearchButtonModifier`). Home shows no title on iPad (Alex, Dec 2026); every other iPad tab, Live TV's
grid and Settings included, uses `tabTitle`. iPhone unchanged.
iPhone Sports (Alex, Dec 2026): Live now and the league sections are two columns (`SportsView.twoColumns`, `GameCard(compact:)`: no
team records, one network, league name only in Live now; roomy height, about 144pt, Alex's ask); My teams stays full width. League logo
buttons after Live now (after My teams when nothing is live) jump to a league's section; only leagues with games, not pinned. iPad, Mac and accessibility text sizes keep one column.
Back out of the player = mini player bar above the tab bar. Long lists use light `listPanel`
instead of glass for smoothness; glass is for cards, controls and the mini player.

**Home featured slider (Dec 2026, owner-approved mockup C + B):** top of Home, under half the screen; the
rest of Home sits below it. `Featured.swift` (`FeaturedSettings` in UserDefaults `featured_settings`, Live TV groups
per playlist in `featured_groups_<playlistId>`, `AppModel.featuredItems()`), views in `Views/FeaturedViews.swift`,
Settings > Home > Featured in `Views/FeaturedSettingsView.swift`. Style: Spotlight (default; full width, behind the
status bar and our own "Home" title row, nav bar hidden on iPhone; a rounded card on the Mac) or Compact (cards,
next one peeking). Kind: Sports (my teams → live → next 24h → later; "only games with a channel" falls back to all
when none match) or Live TV (chosen groups, else Favorites; guide fetched lazily for at most slides×3 channels).
Series/Movies are listed but disabled until their syncs exist. Several kinds can be picked at once (Alex, Dec 2026):
`kinds` list (older saves had one `kind`, still read), and the slides take turns (game, channel, game…) up to the slide count;
Settings shows a "Sports from" and a "Live TV from" section when both are on. Same on Android TV. Dot slider (no thumbnails), Watch button in the
accent color, auto-advance every 8s. The Home "Live now/Coming up" games are one sideways row, next card peeking.
Android TV got the same Home + slider (Dec 2026): `ui/HomeScreen.kt` (first menu item `Section.HOME`; the
Spotlight runs full width behind the menu and the "Home" title, so `MainScreen` gives Home no padding), settings in
`ui/FeaturedSettingsScreen.kt` (Settings > Home > Featured, `vm.showFeaturedSettings`), logic in `AppViewModel`
(`featuredItems()`, same ordering rules as iOS), `data/Featured.kt` (Prefs `featured_settings` JSON, Live TV groups
`featured_groups_<playlistId>`). Remote: ◀ ▶ on the Watch button moves between slides (◀ on the first goes to the menu);
games with channels get a "Game details" button; Compact cards play on OK, hold OK = game details, and only auto-advance
while focus isn't on them. Below: Live now/Coming up games row, Recently watched (Prefs `recent_channels`, set in
`play()`/`zap()`), Favorites. Home runs the scores refresh loop while open (as the Sports screen does). Home uses its own minimal-scroll
`BringIntoViewSpec` (the TV default pivots the focused item to a third of the screen) and scrolls to the top a moment
after focus returns to the slider, so the "Home" title shows again (Compact used to get stuck below it).

**TestFlight:** App Store Connect app "Kroma: IPTV & Xtream Player" (bundle `io.github.isochromic.tv`,
SKU `kroma-ios`; the plain name "Kroma" was taken; the home-screen name is still "Kroma"). Team ID
`QWV5JCH6AS` is in `project.yml` (`DEVELOPMENT_TEAM`, automatic signing). `.github/workflows/testflight.yml`
runs on every `ios/**` push to main (and manually): XcodeGen → `xcodebuild archive` → `-exportArchive`
with `destination=upload`, Apple-managed (cloud) signing through an App Store Connect API key — no
certificate files anywhere. Secrets: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (the .p8 text; the owner
keeps the file). Build number = that workflow's run number, version = `MARKETING_VERSION` ("1.0"; it was briefly "0.1", which TestFlight lists below the first build, 1.0 (1), so it looked missing — never lower it). Signing: the archive step never signs with a development certificate (iPhone archive is unsigned,
Mac is ad-hoc "-" so sandbox entitlements stay); only `-exportArchive` signs, via cloud signing. Signing
the archive made Xcode create a new Apple Development certificate every run (runners are wiped) until
Apple's limit stopped uploads (Dec 2026). Uploads run one at a time (`max-parallel: 1`). `TestFlight status` workflow (manual) lists the builds App Store Connect has.
`ITSAppUsesNonExemptEncryption: false` avoids the export-compliance question on each build.
First successful upload: build 5 (Dec 2026). The API key must be a **Team key with the Admin role**
(App Manager fails with "Cloud signing permission error"); the workflow checks `ASC_KEY_P8` is real .p8
text (or base64 of it). iPhone/Mac CI (ios.yml, testflight.yml, screenshots.yml) runs on GitHub's `xcode-27` runner
(newest release Xcode 27; AetherEngine needs it, and Apple needs the iOS 27 SDK from April 2027).
On 16 Dec 2026 (GitHub's hosted Macs stopped taking jobs for a day) ios.yml and testflight.yml ran on the owner's
MacBook as a self-hosted runner (`runs-on: [self-hosted, macOS, ARM64]`, runner `kroma-macbook` in ~/actions-runner, a
launchd service; the Mac must be awake). On 17 Dec the MacBook went off for a few days, so both are back on `xcode-27`
(Alex's ask); the runner is still registered (if it's off, even with "registration has been
deleted" in its log, first try `./svc.sh stop && ./svc.sh start`: on 21 Dec it quit only because its login expired while the Mac slept): when GitHub's Macs don't start, run
ios.yml / testflight.yml / screenshots.yml by hand with input `mac` = `macbook` (pushes always use GitHub's; add `[skip ci]` to the
main commit if the MacBook will build it, so the hosted runs don't fail). Both archives (iPhone and Mac) are built
unsigned and get their entitlements from an ad-hoc `codesign` before export (the Mac asked for a profile otherwise). Avoid beta Xcodes: they can't upload.
If the name ever goes to the public App Store: "Xtream" in the title is a review risk (Xtream Codes
was shut down for piracy) — move it to keywords.

**Not done yet / next:** Inter font (iOS uses the system font), Movies/Series, program search, widgets.

## Video engines on iPhone/Mac (Dec 2026, Alex picked AetherEngine)

AVPlayer first; **AetherEngine** (SPM, `exactVersion` in project.yml, FFmpeg as dynamic frameworks) as the fallback.
Rules in `OrkaCore/PlaybackEngine.swift` (`EnginePlanner`, unit-tested): HLS/MP4/no extension → AVPlayer then engine;
MKV/AVI/raw .ts → engine only; an AVPlayer format/codec error before the first picture switches at once; 6 failed
reconnects on AVPlayer → one more try on the engine. App side: `Orka/FFmpegPlayback.swift` (lazy engine, never at
launch; stub when the package is missing), `PlayerModel.activeEngine`/`tryNextEngine`, `VideoSurface` (every player
view uses it). Settings > Player > Video engine (`engine_mode`: automatic / ffmpegFirst / appleOnly, per device). With
the engine, `VodFormat.ffmpegAvailable` makes MKV/AVI titles playable. PiP works when the engine plays through its
AVPlayer layer (not on its software path yet). License duties: texts in `Orka/Licenses/*.txt`, shown in Settings >
About > Open-source licenses (`LicensesView.aetherVersion` must match the pinned version); keep FFmpeg dynamic; never
enable the engine's patent-sensitive traits (TrueHD/DTS:X heights, Dolby Vision FEL). Comparison: Claude Doc
"Kroma: video engine comparison". Android TV doesn't need it (ExoPlayer plays MKV/TS).

## Mac app (`ios/`, target `KromaMac`)

Native macOS 26 app (not Catalyst) built from the same `ios/Orka/` code; same bundle id
`io.github.isochromic.tv`, so it shares the App Store Connect record (universal purchase).
- `project.yml` target `KromaMac` (product name "Kroma"; App Sandbox + network client entitlements
  generated into `ios/Mac/`; fonts via `ATSApplicationFontsPath`). Mac icon sizes are in `AppIcon.appiconset`
  (`mac_*.png`, the iOS icon on a rounded square).
- Shared views use the shims in `Orka/Platform/Platform.swift` (no-ops on Mac for phone-only modifiers).
  Mac-only UI is in `Orka/Mac/` behind `#if os(macOS)`: `MacMainView` (sidebar in place of tabs; Home,
  Sports, Favorites, Search reuse the iPhone views; now-playing card at the sidebar bottom),
  `MacGuideView` (2-hour time grid + groups column + program panel; Grid/List toggle, List = iPhone
  GuideView), `MacPlayerView` (separate `Window` id "player"; glass controls, channel list ⌘L, info ⌘I;
  Space/←/→/↑/↓ keys), `KromaCommands` (Go and Playback menus). `MacWindowRouting` turns
  `model.showPlayer`/`showSettings` into the player window and the Settings window (⌘,). Closing the
  player window keeps playing in the sidebar card (like the iPhone mini player); ✕ or ⌘. stops.
- `ios.yml` builds the Mac app too; `testflight.yml` uploads iPhone and Mac as two matrix jobs
  (fail-fast off). The Mac upload needs macOS added to the app in App Store Connect.

## Movies and Series / "Shows" (both apps; Dec 2026, in progress)

Owner-approved plan (Claude Doc "Kroma: Movies and Series plan"; mockups artifact "Kroma Movies and Series
mockups"). Launch speed comes first: **nothing VOD runs at launch** (no network, no disk). Opening Movies/Shows
shows categories, then shelves per category (`get_vod_streams&category_id=`), details on opening a title
(`get_vod_info` / `get_series_info`). The full catalog (`get_vod_streams` / `get_series`) downloads in the
background only when asked, for search and Recently added, and is shown from the saved copy afterwards.
UI label is "Shows"; code says series. Xtream only for now (M3U playlists show "Xtream logins only").
- iOS: `OrkaCore/VOD.swift` (models, `VodParser`, `VodSearch` whole-word words), `JSONArrayStreamer.swift`
  (splits the big array as bytes arrive), `VodStore.swift` (SQLite `vod_<playlistId>.sqlite`, WAL, separate
  reader connection; `beginReplacement` = one transaction, so the new catalog appears at once and a cancel keeps
  the old), `VodSync.swift` (Xtream VOD calls, movie/episode URLs, `VodSync.run` with steps + `VodPauseGate`).
  App: `Orka/VodModel.swift` (`AppModel.vod`; `play()` pauses the sync 12s), Settings > Library rows.
- Android: `data/Vod.kt` (same: `VodParser.readItems` streams with `JsonReader` straight off the socket for the
  2GB onn, `VodStore` SQLiteOpenHelper `vod_<id>.db` WAL, `VodSync.run` blocking on IO at
  THREAD_PRIORITY_BACKGROUND; one thread for the whole transaction), `AppViewModel` "Movies and Series" section
  (`vodStatus`, `syncVod`, `cancelVod`; `play()`/`zap()` pause it), Settings rows (OK = update / cancel).
- iPhone/Mac can't play MKV/AVI (AVPlayer): such titles are shown but marked (`VodFormat.playsOnApple`).
- Progress: non-blocking strip right next to the Movies/Shows title; selecting it opens a panel (steps,
  Cancel, "Keep browsing"). Progress updates at most twice a second.
- Screens (Dec 2026): the iPhone tab bar fits only 5 items and a `role: .search` tab counts as one (option A
  as first drawn put Shows under More). Default (Alex's pick, "option 1"): tabs Home, Live TV, Sports, Movies, Shows;
  Search is a top-right magnifying glass on each tab (`searchButton()` → `SearchRoute` → `SearchResults`).
  Settings > Home > Tabs (`TabLayout`, UserDefaults `tab_layout`) can switch to one Library tab (Movies | Shows
  segmented picker) plus the round Search tab. Favorites moved to Home ("See all" pushes `FavoritesRoute`). Mac: Movies
  ⌘4 / Shows ⌘5 sidebar items. TV: `Section.MOVIES`/`SHOWS` menu items (`ui/VodScreens.kt`: title + strip,
  Continue watching, Recently added, one lazily loaded row per category; `VodSyncPanel`; `VodDetailScreen` via
  `vm.vodDetail`). Opening a screen = `openVod` (saved data at once, categories if none, auto-sync if the catalog
  is missing or >24h old; TV waits 0.5s so passing over the menu item starts nothing). Shelves come from the
  saved catalog, else `get_vod_streams&category_id=`. Search shows matching movies/shows from the saved catalog.
- Featured slider Movies/Shows (Dec 2026): `FeaturedKind.movies/series` (titles "Movies"/"Shows"). Slides = **top this
  week** (Alex's pick): titles from TMDB's weekly trending list (`/3/trending/{movie|tv}/week`, 3 pages) that the saved
  catalog has (`TitleMatch` strips provider tags/quality words/years, years ±1), best TMDB rating first, topped up with
  the catalog's best-rated titles reshuffled once per ISO week (`FeaturedPicker`; iOS `OrkaCore/Trending.swift`, Android
  `data/Trending.kt`, same rules). TMDB key: repo secret `TMDB_API_KEY` (v3 key or v4 token), baked in at build time
  (iOS Info.plist `TMDBKey` via testflight.yml; Android `BuildConfig.TMDB_KEY` via build.yml); without it only the
  fallback runs. TMDB list cached a day (`tmdb_trending_<kind>`). Loaded by Home 3s after it opens (`loadTopForHome`;
  only network call = TMDB, never a sync); empty until Movies/Shows was opened once. Movie slides Play (resume), shows
  open their page. Chips: kind, ★ rating, "#N this week" (place among the playlist's trending titles).
- Spotlight look (Alex's "Spotlight Concept AFA", Dec 2026, like the Apple TV app; canvas row "as I'd build it"):
  iPhone Spotlight ~60% of the screen (`artHeight`), chips/title/subtitle/Watch button/dots centered, the kind starts
  the subtitle ("Movies · 2024"); "Home" (Krona 28) is back in the top row, level with Search/Settings. All other iPhone
  tabs use `tabTitle()`, so their titles sit beside their buttons; Home is plain text too, with a 32pt round
  arrow button after it (Alex, Dec 2026; the word and the arrow open the same menu; the word
  and arrow stay still and the open menu starts at the left edge of "Home": `Views/ArrowMenuButton.swift`, one clear UIKit button over both, since a SwiftUI `Menu`
  animates its whole label; iOS places a menu where its preview is and ignores `menuAttachmentPoint`'s x, so it grows from an invisible strip under the row).
  TV still uses the earlier "option 4" (no Home title, kind chip leading each slide). The art fills the whole slide: Movies/Shows = wide backdrop (TMDB's when trending, else
  the provider's `get_vod_info`/`get_series_info` backdrop, asked for only when that slide shows, `loadBackdrop`; poster
  until then / when none), Sports = the two ESPN team colors (`Team.color`, near-black/white skipped) split diagonally
  with big faded logos, Live TV = channel logo on a blue glow. iOS `SpotlightArt`, Android `SpotlightArt` in HomeScreen.kt.
- Channel groups → VOD (Alex, Dec 2026): a country tag whose live groups are ALL hidden also hides VOD categories
  with that `groupPrefix` (and their titles in Recently added, search, slides). Switch "Also hide in Movies and
  Shows" (iOS) / "Movies and Shows too" (TV), key `vod_follow_groups`, default on.
- Hide categories by hand (Alex, Dec 2026): Settings > Library "Movie categories" / "Show categories" (iOS
  `VodCategoriesView` in SettingsViews.swift; TV `ui/VodCategoriesScreen.kt`, `vm.showVodCategories`), same layout as
  Channel groups (by-country tags, find, Show all/Hide all). Saved per playlist: `hidden_vod_<movies|series>_<playlistId>`
  (iOS UserDefaults, Android Prefs). `visibleVodCategories`/`visibleVodItems` apply both these and hidden countries.
  The settings screen reads saved categories, else fetches only the category list (never the catalog).
- History (Alex, Dec 2026): Settings > History clears Recently watched (all playlists) and Continue watching (the
  playlist in use; also drops resume points). TV: OK twice to clear (`ClearRow`). iPhone/Mac: confirmation dialog, and
  touch-and-hold menus remove one channel (Home Recently watched) or one title (Continue watching).
- Playing: a movie/episode is a `Channel` with streamId `vod.m.<id>` / `vod.e.<episode id>` and `url` set
  (`isVod`); never added to favorites/recents. Resume points per playlist: iOS UserDefaults / Android Prefs
  `vod_resume_<playlistId>` (saved every 10s and on leaving; resume starts 3s early; >95% = finished). Player:
  iOS seek bar (`VodSeekBar`); TV ◀▶ = 10s, ▲▼ = next/previous episode (season queue), OK at the end = play again.

## Playlist types: Xtream and M3U (both apps)

- Xtream (`kind = "xtream"`, server/username/password) and **M3U links** for legal sources
  (`kind = "m3u"` on Android with the link in `server`; `m3uURL` set on iOS). Owner's test sources:
  Free-TV (`raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8`) and iptv-org
  (`iptv-org.github.io/iptv/...` — that host is blocked from the cloud sandbox; its raw files on
  raw.githubusercontent.com/iptv-org/iptv/master/streams/*.m3u are reachable for testing).
- Parser: `ios/OrkaCore/.../M3UParser.swift` (unit-tested) and `data/M3uParser.kt` (same rules —
  change both). group-title (first of "A;B") → #EXTGRP → tvg-country → country from tvg-id → "Other";
  #EXTVLCOPT http-user-agent / http-referrer kept per channel and sent when playing; YouTube/Twitch
  pages and non-URLs skipped; channel id = "m" + 12 hex of SHA-1(url) so favorites survive refreshes.
- M3U guide = XMLTV (`ios/OrkaCore/.../XMLTV.swift`, unit-tested; `data/Xmltv.kt`, same rules):
  sources = a link the user typed (`epgUrl`, comma-separated ok) or else the playlist header's list
  (`LiveData.guideUrls`), cut by `chooseSources` to the shown channels' countries (from tvg-id
  suffix), max 8 files, plainest file per country, never "all_sources"/"dummy". Matching: tvg-id →
  id without punctuation → display name minus brackets/quality words. Window: −2h…+24h, summaries
  ≤400 chars. Saved per playlist (iOS `guide_<id>.json`, Android `guide_<id>.tsv`), refreshed in the
  background after 12h; applied to every channel's epg state at once (no per-channel requests).
  Android streams + gunzips while downloading (XmlPullParser); iOS downloads, gunzips via
  NSData(.zlib) after the gzip header, XMLParser. The header link is no longer saved into `epgUrl`
  (that field is the user's override only). Android caches the raw text
  (`cache_<id>_m3u.json`); iOS caches the parsed list like Xtream. Android plays HLS/TS/DASH (dash
  module added); iPhone plays HLS only.
- Add playlist has one-tap Free-TV / iptv-org buttons (`FREE_SOURCES` / `freeSources`).

## Jellyfin servers (iPhone/Mac; Dec 2026, Alex approved; Emby next, Plex last, TV not yet)

UHF's model (Alex's pick): a Jellyfin server is added like a playlist (Add playlist > Jellyfin: address, username,
password) and is its own entry in the playlist list. Two sources at once (Alex, Dec 2026): `AppModel.active` = the IPTV
playlist for Live TV/Sports/guide (prefers one with live TV); `AppModel.vodSource` = what fills Movies and Shows (Xtream
or Jellyfin; UserDefaults `vod_source`, per device; picked with `VodSourcePill` "Den ⌄" at the top of Movies/Shows, shown
when there are 2+). Home mixes them like UHF: games/channels from IPTV plus a "Continue watching" row from the VOD source
(Jellyfin cards get `JellyfinBadge`; `vod.loadForHome`, 2s after Home appears). Libraries are NEVER merged (Alex rejected
Lume's combined library). Home's title is a "Home ⌄" menu (UHF-style) that jumps to Live TV/Sports/Movies/Shows (no TV
Guide or Recordings, per Alex); Downloads joins it when built. Live TV shows an empty state if only Jellyfin exists.
- `OrkaCore/Jellyfin.swift` (unit-tested in `JellyfinTests`): `Playlist.jellyfin` = `JellyfinLogin` (user id + access
  token; no password kept; `server` = the address that answered, `username`). `isXtream`/`isJellyfin`/`hasLiveTV` on
  Playlist. `JellyfinClient.findServer` tries address candidates (LAN IP → http :8096 first; domain → https first) via
  `/System/Info/Public`; `signIn` = `/Users/AuthenticateByName`; header `Authorization: MediaBrowser ...` (+ `X-Emby-Authorization`).
  New routes first (`/Items?userId=`, `/UserPlayedItems`...), older `/Users/{id}/...` on 404.
- Mapping: genres = categories (plus "A–Z" = everything, id ""), titles → `VodItem`, episodes → `Episode`. Container is
  stored as `"jellyfin:<container>"` so `VodFormat.playsOnApple` is always true (`JellyfinClient.untag`).
- Playing: `streamMode` = direct file (`/Videos/{id}/stream.<ext>?static=true`; MKV → AetherEngine) when the engine is on or
  the file is MP4/MOV, else server HLS (`master.m3u8`, h264/hevc copy, fMP4). Reports `/Sessions/Playing`, `/Progress`
  (≥9s apart), `/Stopped` (server marks watched) via `PlayerModel.onVodEnded` → `VodModel.playbackEnded`.
- Every VOD call site passes `model.vodSource` (never `model.active`). `VodModel`: Jellyfin branches in open/loadShelf/search/movieInfo/seriesInfo/loadRecentForHome/loadTopForHome; no sync,
  no SQLite. Continue watching = server's resumable items (server wins, except spots saved here <2 min ago); watched
  marks come from each show page; removing from Continue watching clears the spot on the server. `serverFavorites` shelf.
- Send to TV sends Jellyfin servers too (see "Send to TV"). iCloud: the login syncs with the
  playlist (Keychain); `CloudMerge.sameSource` tells Jellyfin from Xtream.
- Device id: UserDefaults `jellyfin_device_id` (per device, not synced). Removing the server signs out (`/Sessions/Logout`).
- Mockups approved (Alex, Dec 2026): artifact "Kroma Jellyfin mockups". Add playlist type order: M3U link, Xtream, Jellyfin.
- **Downloads (offline)**: rules in `OrkaCore/Downloads.swift` (unit-tested in `DownloadsTests`; port these to Kotlin for the
  Android tablets): `DownloadQuality` original / high 1080p 8 Mbps / medium 720p 4 Mbps / small 480p 1.5 Mbps (+ AAC 192/128k
  stereo); `DownloadRules.url` = original `/Videos/{id}/stream.<ext>?static=true`, else `/Videos/{id}/stream.mp4?static=false`
  with H.264/AAC/MaxWidth/MaxHeight/VideoBitRate (server converts while sending, size unknown ahead); `offered` hides
  converted sizes that wouldn't be smaller than the file; file name `<itemId>-<quality>.<ext>` under
  `<playlistId>/`; `DownloadRecord` (JSON list); `PendingWatchUpdate` = offline watch updates, newest per title, sent later
  through `/UserItems/{id}/UserData` (+ played mark), skipped if the server's LastPlayedDate is newer.
  App: `Orka/DownloadManager.swift` (`vod.downloads`; background URLSession `io.github.isochromic.tv.downloads`, files in
  Library/KromaDownloads (no spaces in the path, so FFmpeg opens it; excluded from backup), `downloads.json`/`pending.json`,
  loaded 4s after launch to reconnect running downloads; pause keeps resume data). `VodModel.channel(for:)` plays the local
  file when there is one; a report that fails offline is queued; `loadForHome` and the Downloads screen flush the queue first.
  Views in `Views/DownloadsViews.swift`: `DownloadButton` (movie page; compact on episode rows), `DownloadSheet` (sizes from
  `JellyfinClient.mediaInfo`, free space, Wi-Fi only), `DownloadsView` (Home ⌄ menu > Downloads on iPhone, sidebar on Mac;
  Downloading / Movies / Shows, pending-updates banner, storage), Settings > Downloads (Wi-Fi only default on, delete watched
  episodes default off, delete all). Removing a server deletes its downloads.
- Player extras (Alex, Dec 2026): Jellyfin MKV/AVI stream as the server's HLS (AVPlayer) unless Video engine is
  "AetherEngine first" (`streamMode(preferEngine:)`): streaming the MKV file to AetherEngine couldn't scrub. Any seek that
  doesn't land within 20s after 6s reloads the stream at the target (`PlayerModel.checkSeekLanded`). The seek bar keeps the
  controls up while dragging (`VodSeekBar.onScrub`). Movies/episodes show no channel up/down buttons. Player top bar:
  AirPlay (`AirPlayButton`, all streams), and for Jellyfin titles a heart (server favorite of the movie/show,
  `vod.toggleFavorite`) and `DownloadButton`. Skip intro/recap/credits (`SkipSegmentButton`, `Views/PlayerExtras.swift`)
  from `/MediaSegments/{id}` (Jellyfin 10.10+, Intro Skipper fills it), else Intro Skipper's `/Episode/{id}/IntroSkipperSegments`
  or `/IntroTimestamps/v1`; in an episode's credits with a next one queued it says "Next episode".
- Chromecast (iPhone only, Alex OK'd Google's kit, Dec 2026): SPM `GoogleCast` (SRG SSR mirror of Google's dynamic
  xcframework, exactVersion in project.yml, Orka target only) + NSBonjourServices `_googlecast._tcp`/`_CC1AD845._googlecast._tcp`.
  `Orka/CastController.swift` (`#if canImport(GoogleCast)`): Cast kit set up only when a player shows `CastButton`, discovery
  after the first tap; on session start it loads the current channel (default media receiver) and pauses the phone; channel
  changes re-cast (`PlayerView` task). Media from `AppModel.castMedia`: Jellyfin = `JellyfinClient.castURL` (HLS H.264/AAC TS),
  else the stream URL (IPTV servers without CORS may not play on a Chromecast). Ending a session seeks the phone to the TV's spot.
- Grid view (Alex, Dec 2026; mockup boards 7–9 of "Kroma Jellyfin mockups"): Jellyfin Movies/Shows have a rows/grid switch
  (`VodLayoutSwitch`, UserDefaults `vod_layout_<kind>`, per device) beside the source pill. Grid = `JellyfinGridView` in
  `Views/JellyfinGridViews.swift`: 3 posters across (adaptive on Mac), title/year/progress over the art, corner mark
  (`JellyfinPosterMark`: dot = unwatched movie, number = episodes left, check = show finished). Chips Genres / Years /
  Sort by / Tags (+ ✕ to reset) open `JellyfinChoiceSheet` (multi-pick; any picked matches) and `JellyfinSortSheet`
  (sort, order, Show only Unwatched/Favorites/Downloaded). Rules in `OrkaCore/JellyfinLibrary.swift` (`JellyfinLibraryQuery`
  → /Items parameters; Downloaded = `Ids` of finished downloads). `VodModel` grid section: pages of 120
  (`libraryPage`, `TotalRecordCount`), Random = one page of 300, first page reloads after a minute; choices from
  `/Items/Filters`. Filters live in memory only.
  Poster size (Alex, Dec 2026, all apps): "Size" chip after Sort by, Small / Medium / Large, one setting for Movies and Shows, per
  device (`vod_poster_size`, not synced; ✕ doesn't reset it). Posters across: iPhone 4/3/2, iPad 7/5/3 (default Large; a narrow window
  counts like an iPhone), Mac by width (105/150/220 pt least), Android TV and tablets 8/6/4 (`PosterSize`, opens `GridSidePanel`).
  Defaults = how each grid looked before. iOS Large asks the server for 720px posters (`BackdropURL.poster`, own small cache).
- Show pages and player (Alex, Dec 2026): Shuffle button (every playable episode of every season, random order, one queue,
  each from the start); heart for the show/movie on its page; episodes are favorited on their own (server mark keyed by
  episode id; touch and hold an episode row, or the player's heart while an episode plays; a small heart marks them in the
  list). Episode thumbnails are a fixed 128×72 box with the progress bar as an overlay (it used to widen the row). The
  iPhone player shows ⏮/⏭ (previous/next episode in the queue, dimmed at the ends) instead of CH buttons for VOD; Mac too.
  Info panel (swipe up) for movies/episodes = `VodModel.fileDetails`: file name, server path (Jellyfin `MediaSources[0].Path`),
  server host, video/audio/size (`JellyfinMediaInfo`); Xtream shows only the numbered file and host (never the login URL).
  Screen titles: Krona 22, Dynamic Type capped (large titles ≤26pt, Home title ≤ `.large`).
- Round 2 (Alex, Dec 2026): Home ⌄ menu has Favorites above Downloads; the Favorites page = Jellyfin favorite Movies/Shows
  shelves + favorite Episodes (`vod.loadFavorites`, `favoriteEpisodes`) + channels. Toolbars: Search is always the right-most
  button and a screen's own button is a separate glass circle — use `.searchButton { accessory }` (one toolbar, `ToolbarSpacer`)
  instead of a separate `.toolbar`. Rows and grid pills share `FilterChip`. `RemoteImage` remembers which URL its picture is
  for (re-sorted grids reused views and kept old posters). Seek bar is custom (tap anywhere or drag; seeks on release);
  `PlayerModel.seek(to:)` uses ±1.5s tolerance, ignores clock ticks until the seek completes (`seekingTo`), reloads only if
  AVPlayer reports the seek unfinished (or after 15s). Player title sits on its own row under the buttons.
- Autoplay and auto-skip (Alex, Dec 2026; all apps): when an episode ends, an "Up next" card counts down 10s and plays the
  next one (Settings > Movies and Shows "Play next episode automatically", key `autoplay_next`, default ON; TV: OK = play now,
  Back = cancel). "Next" = next in the queue, else the first episode of the next season from the cached series info
  (`nextEpisode()`/`playNextEpisode()` in AppViewModel and PlayerModel; iOS rule `SeriesInfo.episode(after:)`, tested).
  Optional auto-skip (keys `auto_skip_intros` (intro+recap) / `auto_skip_credits`, both default OFF) uses the same Jellyfin
  segments as the Skip button, once per segment, with a "Skipped intro" note; credits skip = next episode if any, else
  segment end. iOS keys sync over iCloud (CloudMerge.keys).
- Continue watching keeps the way you were watching (Alex, Dec 2026, all apps): `resumeVod(item, episode)` (AppModel / AppViewModel)
  starts the episode at once as a one-item queue, then `episodesAround` lines up its season, or the whole show in its shuffled
  order, without touching the video (`PlayerModel.surroundCurrent`; the playing item keeps its own channel, a rebuilt one would
  start a second server session). Used by the Continue watching cards and a show page's Resume. Shuffle = a seed per show, not a
  saved list: `ShuffleOrder.sorted` sorts by a hash of seed + episode id (`OrkaCore/ShuffleOrder.swift`, tested;
  `data/ShuffleOrder.kt` must sort identically). The mark (`ShuffleMark` seed/on/updated, newest wins) is saved in
  `vod_shuffle_<playlistId>` (iCloud-synced on Apple) and, for Jellyfin, in the user's display preferences on the server
  (`/DisplayPreferences/kroma-shuffle-<showId>?client=Kroma`, CustomPrefs `kromaShuffle` = "1|seed|ms"), which is how Apple and
  Android share it. IPTV logins have no such place: Apple devices share by iCloud, each Android device keeps its own. Picking an
  episode by hand (any `playVod` without `shuffled`) turns the show's shuffle off.
- Download season (Alex, Dec 2026, all apps): every episode of a season at one size. Rules `SeasonDownload` (OrkaCore
  Downloads.swift, tested; Android data/Downloads.kt): skip episodes already downloaded/downloading, optional "Only ones not
  watched", qualities judged by the season's best file, sizes summed (converted copy capped at the file size). TV/tablets: round
  button at the end of the season page's episode buttons → `SeasonDownloadPanel` (`vm.seasonDownloadTarget`; `DownloadCenter.enqueueAll`,
  the service runs them one at a time in order). iPhone/iPad/Mac: toolbar button on `SeasonPageView` (`SeasonDownloadButton` /
  `SeasonDownloadSheet`; menu to delete the season's downloads once all are there); the background session runs 2 at a time
  (`httpMaximumConnectionsPerHost`), and a record stays "Waiting" until its first bytes.
- Other libraries (Alex, Dec 2026; mockups "Kroma other Jellyfin libraries mockups", boards 1, 2, 5): Movies/Shows ask
  for every Movie/Series on the server, whatever library it's in, so only libraries of OTHER types need this (home videos,
  music videos, mixed folders; music/photos are listed with a "can't play yet" note). Rules in `OrkaCore/JellyfinMedia.swift`
  (unit-tested) / `data/JellyfinMedia.kt`: `/UserViews` minus movies/tvshows/livetv/playlists/boxsets/books/trailers;
  folder pages = `ParentId` non-recursive (folders = `IsFolder`, titles = Movie/Video/MusicVideo/Series/Episode), "All videos"
  = recursive Movie,Video,MusicVideo; Continue watching per library (`ParentId` + IsResumable). Video/MusicVideo items are
  `VodItem` movies, so the movie page, playing, resume, downloads all work unchanged. List saved per server
  (`jellyfin_libraries_<playlistId>`), refreshed when Home opens. A 2nd+ library of type movies/tvshows is listed too (Alex's "Random"
  movies library; a lone Movies/Shows library isn't). The list comes from `libraryServer` (the Movies/Shows source if it's
  Jellyfin, else the first Jellyfin server; the default source is the IPTV login, which hid the menu at first), and opening
  a library switches the Movies/Shows source to that server. iPhone: Home ⌄ menu "More from <server>" →
  `LibraryPageView` (`Views/LibraryViews.swift`, `LibraryRoute`); Mac: sidebar items after Shows (`AppTab.otherLibrary`,
  `model.openLibrary`); TV: side menu items after Shows (`Section.LIBRARY` + `vm.openLibrary`, `MenuTarget` in AppRoot),
  `ui/LibraryScreen.kt` (4 wide cards across; Back goes up a folder). Follows the Movies/Shows source; never merged.
- Audio language (Alex, Dec 2026; iPhone/iPad/Mac): Settings > Player > Audio language (UserDefaults `audio_language`,
  default "en", "" = the file's default; iCloud-synced). Rules in `OrkaCore/AudioTracks.swift` (`AudioTrack`, `AudioLanguage`:
  code normalising eng/en-US/English → "en", `best()` skips commentary; tested). Player: `PlayerModel.audioTracks` /
  `selectAudioTrack` from three sources: AVPlayer's audible media-selection group (HLS renditions, MP4 tracks; preference via
  `setMediaSelectionCriteria`), AetherEngine (`LoadOptions.preferredAudioLanguages`, `selectAudioTrack(index:)`; nothing on
  its remoteBypass route), and Jellyfin's server HLS, which carries ONE track: `streamURL(audioStreamIndex:)` picks it, known
  up front from `Episode.audioTracks`/`MovieInfo.audioTracks`, else fixed once `mediaInfo` arrives (`learnServerAudio` →
  `player.replaceCurrent`); switching = new PlaySessionId + reload at the same spot (`VodModel.switchServerAudio`). A hand
  pick (`audioOverride`) carries to later episodes until playback stops. 
  Subtitles (Alex, Dec 2026): `SubtitleTrack`/`SubtitleChoice` (same file, tested), off by default; a hand pick
  (`subtitleOverride`, "" = off) carries to later episodes. Sources: AVPlayer's legible group (AVPlayerLayer draws them),
  AetherEngine (`selectSubtitleTrack`/`clearSubtitle`; the engine only decodes, `FFmpegSubtitles` in FFmpegPlayback.swift
  draws `subtitleCues` against `clock.sourceTime`), and Jellyfin server HLS: `streamURL(subtitle:)` adds
  `SubtitleStreamIndex` + `SubtitleMethod=Hls` (text, WebVTT rendition, selected after load) or `Encode` (PGS/DVD burned
  in). Server lists win over the stream's own (`ServerTracks` in VodModel.swift, `serverTracksFor/Switch`). UI: one
  speech-bubble button (`TracksButton` → `TracksSheet`, Audio + Subtitles sections), shown for every movie/episode
  ("This video has one audio track") and for live TV with a choice; Mac: same in a control-bar menu.
  iPhone/iPad player layout (Alex's pick, Dec 2026, mockups "Kroma player controls mockups", option "Audio and ⋯ by the
  timeline"): top row = (live ⌄) · AirPlay · Cast · PiP · ✕; right above the seek bar (live: above the buttons) a row with
  the speech bubble and ⋯. ⋯ = our own drawn menu (`moreMenu`, stays open while the controls would hide; tap outside closes):
  channel star or Jellyfin heart, Download (`DownloadButton`), Lock screen.
  Android TV/tablets (Dec 2026): Favorites screen also shows the Jellyfin source's favorite Movies/Shows/Episodes above the
  channels (`vm.loadJellyfinFavorites`, `JellyfinFavoriteRows` in VodScreens.kt; hold OK on an episode removes it), like the iPhone's page.
  Android TV/tablets (Dec 2026): Settings > Playback > Audio language (Prefs `audio_language`, same choices; rules ported in
  `data/AudioTracks.kt`, change both). ExoPlayer always has every track of the file, so the setting is ExoPlayer's preferred
  audio language plus `bestAudio` once per title (skips commentary). Picker: "Audio" button in the movie/episode control row
  (only with 2+ tracks; `audioChoices`/`applyAudio`/`TrackPickList` in PlayerExtras.kt); tablets get a 🔊 button at the top
  for every stream. A pick carries to later episodes until playback stops. Live TV on the remote: ◀▶ reach pills beside the channel info (`LiveControl`: ☆ Favorite, 🔊 Audio with 2+ tracks; OK presses);
  tablets get a ☆/★ button next to ‹. Track lists scroll (max 340dp) and keep the focused row in view.
- Not built yet: Quick Connect, Next up, Jellyfin Live TV.

**Android TV / tablets (Dec 2026, same APK; mockups "Kroma TV Jellyfin mockups"):** `data/Jellyfin.kt` (port of
Jellyfin.swift: `JellyfinClient`, `JellyfinLogin` in `Playlist.jellyfin`, kind `"jellyfin"`, `MediaSegment` + Intro Skipper
parsing), `data/Downloads.kt` (port of Downloads.swift rules), `data/DownloadCenter.kt` (list in filesDir `downloads.json` /
`pending.json`; `DownloadService` = foreground service type dataSync, one download at a time with OkHttp, Range resume for
originals; files in `getExternalFilesDirs()` → `KromaDownloads/<playlistId>/`, so the SD card works; Prefs `download_root`).
`AppViewModel`: `active` = IPTV playlist only (`hasLiveTV`), `vodSource` (Prefs `vod_source`) fills Movies/Shows; every VOD
call site uses `vodSource`; Jellyfin branches in openVod/loadVodShelf/searchVod/movieInfo/seriesInfo/loadTop/loadRecent.
ExoPlayer plays the original file always (`static=true`, any container), no server HLS. Reporting lives in the view model
(`reportJellyfin` from `vodProgress`, STOPPED from play/zap/stopPlayback), so PlayerScreen needn't know; offline reports of
downloaded files queue as `PendingWatchUpdate`, flushed 4s after launch, on Home and on Downloads. UI: Add playlist type row
(M3U link, Xtream login, Jellyfin), source pill "<name> ⌄" beside the Movies/Shows title (list below it), Jellyfin
Favorites shelf, movie page Download/Favorite/Mark watched, show page hold OK on an episode = Download / Mark watched,
`ui/DownloadsScreen.kt` (Download picker panel, menu item `Section.DOWNLOADS` shown when a Jellyfin server or download
exists, Settings > Downloads incl. "Save downloads to" SD card), Home "Continue watching" row (`JellyfinBadge`), player
Skip intro (`ui/player/PlayerExtras.kt`; OK skips while it shows; credits → next episode) and MENU = favorite. Movies/episodes on the TV have a control row under the time bar (Alex's mockup: Previous, Back 10s, Play/Pause, Ahead 10s, Next episode | Favorite, Download; `VodControlRow`/`vodControls` in PlayerExtras.kt): OK pauses and puts the remote on the row (◀▶ move, OK presses); with the row not in use ◀▶ still jump 10s. Remote (Alex, v0.1.34, like Wholphin): ▼ = time bar (`barFocus`; ◀▶ scrub 10s, 30s while held), ▼ again = control row, ▲ back up (▲ on the bar hides the overlay); ▲▼ never change episode any more: CH+/CH− and ⏮⏭ media keys do. Previous (always shown) restarts the title when past 5s, else goes to the episode before. Jellyfin movie/show details are re-fetched on every open (cache = fallback only), so favorites/watched marks from other apps show; the show's own heart comes from its user data. Subtitles (CC button, only when the file has text tracks; `subtitleChoices`/`applySubtitle`/`SubtitleList`) opens a list above the row: Off + the file's tracks; the pick sets ExoPlayer's preferred text language, so the next episode keeps it. Embedded tracks only so far (Jellyfin's external .srt files are not added yet). Download from the player opens the same `DownloadPanel` (VodScreens skips it while the player is full screen).
TV show pages (Alex, Dec 2026, "match Wholphin"; v0.1.33): `ui/ShowPage.kt` replaces the old poster + episode list for shows
(movies: `MoviePage` in the same file since Dec 2026, same look without Seasons; it stays playable when the details fail to load). Show page: full backdrop, logo art (Jellyfin `Logo`, else the name), years/runtime/rating, network,
genres, summary, Play/Resume pill + round Shuffle/Watched/Favorite (name of the focused one shown at the row's end), Seasons
posters (episodes-left badge / check), Cast & Crew (photos), More like this (`/Items/{id}/Similar`). OK on a season = season page:
tabs on top (moving onto a tab switches season, focus stays on the tabs), focused episode's title, "S1 E1 • date • 22m • Ends at",
chips (resolution, codec, HDR, audio, subtitles from MediaStreams / Xtream `info.video|audio`), summary, wide stills row, buttons
for that episode (Play, Start over, Watched, Favorite = the episode's own server mark, Download). Back = show page. Data: `SeriesInfo`
logo/years/studio/people/seasonInfo and `Episode` airDate/videoTags/audio/subtitle (all optional), labels in `MediaLabels` (Vod.kt).
iPhone/iPad/Mac got the same pages (Alex, Dec 2026): `Views/ShowPageViews.swift` (`ShowPageView`, `SeasonPageView` via
`navigationDestination(item:)`; "wide" = width > 700 puts text over the art like the TV; on the season page tap a still to choose
it, tap again to play; on iPhone (not wide) the season page is instead a vertical list of episode rows: tap = play, hold = menu, per Alex). Play/Resume pills stay on one line (scale down, Dynamic Type capped at xxLarge). `VodDetailView` routes shows there. Movies have the same page since Dec 2026 (Alex): `MoviePageView` in VodViews.swift (title art or name on the picture, facts,
summary, full-width Play + Download/heart, Cast & Crew = cast then directors and writers, More like this). Shared parts are in `Views/TitlePageParts.swift`
(`TitleHero`, `CastRow`, `artBehindTopBar()`: the picture runs behind the status bar on both pages; pass `geo.safeAreaInsets.top`). Title art, photos and
More like this come from Jellyfin only; IPTV movies show the name and cast initials. Android TV has the same movie page (`MoviePage` in ShowPage.kt).
Opening a page (Alex, Dec 2026: no stand-ins that get swapped): `VodItem.logo`/`backdrop` come with Jellyfin's lists, so art shows at once; until the
details arrive nothing stands in for the name, facts or picture (`TitleHero.known`/`settled`), then things fade in. A show's details arrive before its
episodes (`seriesInfo(onDetails:)`). The picture is decided once (`VodModel.pageBackdrop`, TMDB gets 2s), and melts into the page (no line under it).
Background pictures (Alex, Dec 2026): `BackdropImage` (ImageLoader.swift) for every full-width movie/show picture (both pages, season page, Home
Spotlight): 1280 px first, then 2048 px on iPhone / up to 3840 on iPad and Mac via `BackdropURL.sized` (OrkaCore/Backdrop.swift, tested; Jellyfin `maxWidth`,
TMDB "original"). `ImageLoader` shrinks every other picture to 400 px, so never use plain `RemoteImage` for a big picture. IPTV titles: `VodModel.tmdbBackdrop`
looks the picture up on TMDB (provider's `tmdb_id`, else same title + year; no guess), only with the `TMDB_API_KEY` secret. The secret is set (23 Dec 2026); to test it live, run ios.yml by hand with `tmdb` on (`TMDBLiveTests`, real titles). Android still decodes at 1280×720. Data in OrkaCore (`SeriesInfo`/`Episode` optional extras, `Person`,
`SeasonInfo`, `MediaLabels`; Jellyfin `similar`, `/Shows/{id}/Seasons`). Closing the player on a movie/episode keeps it in the mini player like live TV
(Alex, Dec 2026, reversing an earlier ask; iPhone/iPad/Mac and Android touch tablets). Only Android TV's Back stops a movie/episode (when the controls are showing, the first Back only hides them). Android tablets also have the kid lock (🔒 next to ✕ in the touch player, `TabletLockOverlay` in PlayerScreen.kt: touches and Back ignored, hold the badge 2s). No Tags chip in the grids.
TV grid view (Alex, Dec 2026; boards 4–6 of "Kroma TV menu and Movies grid mockups"): Jellyfin Movies/Shows have a Rows/Grid
switch beside the title (`VodLayoutSwitch`, Prefs `vod_layout_<kind>`). Grid = `ui/VodGrid.kt`: six posters across (title/year
over the art, unwatched dot / episodes-left / finished check, progress), chips Genres / Years / Sort by / Tags (+ ✕ reset) open
`GridSidePanel` on the right (multi-pick, applies at once, Back closes and refocuses the chip). Rules in `data/JellyfinLibrary.kt`
(port of JellyfinLibrary.swift); `AppViewModel` grid section (`openGrid`, pages of 120, Random = 300, `vodGridStates`).

## Send to TV / Import from phone (both apps)

First step toward sync: the iPhone/Mac app sends saved playlists (with logins) to the TV over the LAN,
no server. TV: Settings (or the empty guide) → "Import from phone" (`ui/PhoneImportScreen.kt`,
`data/PhoneImport.kt`, state in `AppViewModel.showPhoneImport`/`importPlaylists`) starts a tiny HTTP
server (port 47823, else any free one; `POST /import`, `GET /kroma`) and shows a QR code
`kroma://import?host=IP:PORT&code=CODE` (zxing core) plus the address and a 10-char code
(ABCDE-FGHJK, no 0/O/1/I) for typing on a Mac. The body is AES-GCM sealed with key = SHA-256(code)
(12-byte nonce + ciphertext + tag), so the code never crosses the network; 5 wrong codes stop the
receiver. A playlist that's already on the TV (same kind/server/username) is updated, not duplicated.
Payload v2 (all extras optional; missing = TV keeps its own): per playlist `favorites` (stream ids),
`hiddenGroups`, `featuredGroups`; top level `teams` (keys like "NFL:6"), `showScores`, `accent` (preset
name; both apps share the names). TV merges favorites/teams (adds, never removes) and replaces groups and
settings (`AppViewModel.importFromPhone`, `ImportResult`). Phone toggles in "Also send". Featured
slider settings (kind/style) are not sent yet.
Jellyfin servers (Alex, Dec 2026): item `kind: "jellyfin"` with `server`, `username`, `jellyfinUserId`, `jellyfinToken`,
`jellyfinServerId`. The phone's token is never saved on the TV: the TV starts Jellyfin Quick Connect itself
(`JellyfinClient.signInWithPhone`: `/QuickConnect/Initiate` POST, GET on 10.8), approves the code with ONE request
carrying only `MediaBrowser Token="<phone token>"` (no Device/Version fields, or the server would rename the phone's
device to the TV), then `/Users/AuthenticateWithQuickConnect` gives the TV its own token and device entry. Quick Connect
off on the server = the server is skipped and `ImportResult.problems` (sent back as `problems`) says so on both screens.
Already on the TV (same user id + server id or address) = keeps the TV's sign-in. Older TVs skip Jellyfin items (no password).
M3U links have been sent since the first version.
iPhone/Mac: Settings → Playlists → "Send to TV" (`Views/SendToTVView.swift`; iPhone scans with
AVFoundation, `kroma://` is a registered URL scheme so the Camera app opens it in Kroma via
`AppModel.openSendToTV`), logic in `OrkaCore/TVTransfer.swift` (unit-tested, incl. a vector in the
Android layout). Change both sides together. iPhone ↔ Mac use iCloud sync (below).

## iCloud sync: iPhone ↔ Mac (Dec 2026, Alex approved)

`Orka/CloudSync.swift` (rules in `OrkaCore/CloudMerge.swift`, unit-tested). Settings > iCloud toggle (UserDefaults
`icloud_sync`, default on). Starts 2s after launch (never blocks it), re-checks on foreground.
- UserDefaults keys in `CloudMerge.keys` / `playlistPrefixes` (favorites, recents, teams, featured, scores, accent,
  tab layout, vod_follow_groups; per playlist hidden_groups_, featured_groups_, hidden_vod_*, vod_resume_) are mirrored
  into `NSUbiquitousKeyValueStore` as `["v": value, "t": time]` (`"gone"` when removed); newest change wins. Local changes
  are found by diffing on `UserDefaults.didChangeNotification`, so new code just saves to UserDefaults; a new synced
  key only needs adding to `CloudMerge`. Per-key times this device has: `icloud_stamps`.
- Playlists (with passwords) go through **iCloud Keychain** (`playlists_icloud`, `kSecAttrSynchronizable`); the KV store
  only holds `playlists` = time + SHA-256 of the sorted-keys JSON; if the Keychain copy is late it retries.
- First meeting (no stamp for a key): lists are joined, resume points keep the newer, playlists with the same login
  keep iCloud's id and this device's favorites/settings move to it. A device that never synced waits (30s or iCloud's
  first answer) before sending anything, so a fresh Mac can't wipe the phone's data. Demo mode never syncs.
- Not synced: active playlist (per device), caches, Mac guide view mode. Android TV keeps Send to TV.
- Entitlement `com.apple.developer.ubiquity-kvstore-identifier` = `QWV5JCH6AS.io.github.isochromic.tv` on both targets.
  `testflight.yml` turns on the iCloud capability for the bundle id through the ASC API (`scripts/asc_enable_icloud.py`)
  and ad-hoc signs the unsigned iPhone archive with `Orka/Orka.entitlements` so export keeps the entitlement.

## Screenshots (both apps)

`.github/workflows/screenshots.yml` (manual: Actions → Screenshots → Run workflow, input `which` =
both/android/ios) runs an Android TV emulator (API 30, tv_1080p, KVM) and an iPhone 17 Pro simulator,
loads the free Free-TV playlist (keeping only USA/UK/Canada/Australia/Ireland groups, 6 favorites,
Cowboys + Lakers as "my teams"), walks through the screens and photographs them. Pictures are
attached to the run and published as the **`screenshots` pre-release** (never "latest", so it can't
become an app update): `https://github.com/isochromic/tv-player/releases/tag/screenshots`; files are
`android-NN-*.png` / `ios-NN-*.png` and can be curl'd from the sandbox.
- Debug-only demo hooks (absent from release builds): Android `src/debug/.../DemoHook.kt`
  (intent extras `demo_*`; release has a no-op stub) and iOS `ios/Orka/DemoMode.swift` (`#if DEBUG`,
  launch args `-orka*`). Android is started through the exported `.OrkaLauncher` alias (MainActivity
  isn't exported, so `am start` of it is refused); the script then drives the remote with
  `adb shell input keyevent`. iOS relaunches per screen and waits for `tmp/orka_demo_ready`.
- `which` = `ios-titles` photographs only a movie page and a show page (iPhone, then iPad) from Jellyfin's public demo server (`-orkaJellyfin`, `-orkaTitle`). **No horror titles** (Alex's rule, Dec 2026) in example pictures, screenshots or mockups: the pick skips them; check rows and grids by eye too.
- Debug builds skip the automatic update check (their version number is a throwaway).
- Search on the TV: don't press RIGHT into the search box in the script (opens the keyboard).
- Both apps show the real guide (XMLTV) and live ESPN data from the runners' internet access.

## Product decisions already made

- App opens to Home (featured slider + games row; added Dec 2026, before that it opened to the TV Guide).
  The old Live TV list section was removed; the guide's List view replaces it. No forced login. No teams are pre-selected.
- Clean dark UI inspired by Nuvio; Sports section inspired by Lume's Sports Hub.
- Player: OK = pause/play, up/down = change channel (invertible in Settings), Back = shrink to a
  small window (top-right, `AppViewModel.playerMini`) while browsing; Back again stops it;
  picking a channel (or the same one) goes full screen.
  While mini, a "Now playing" item at the bottom of the sidebar returns to full screen.
  The mini window never covers rows: the guide's header grows under it, other screens get extra end
  padding (`miniPlayerShowing` in `AppRoot`), and on a game's page it sits atop the "Watch on" column.
- `Theme.kt` provides `LocalContentColor = AppColors.Text`; tv-material's default is black, so
  any Text outside a Surface without its own color would otherwise render black.
- Sidebar: line icons (`ui/Icons.kt`, hand-drawn ImageVectors — no icon library) overlaying the
  content; collapses to icons when focus leaves it, expands when focus enters.
- TV Guide depth, TiviMate-style: the group list is a permanent column (`GroupsColumn`) left of
  the guide. In the group list the menu shows as icons; inside the channels (`vm.guideImmersive`,
  set from the guide area's focus) the menu and group column slide off left and the guide uses
  the full width. ◀ on a channel (or Back) slides the groups back with the current group focused;
  moving onto a group shows it; OK/▶ returns to the last channel. All sliding is `graphicsLayer`
  translation read in the draw phase (no re-layout per frame — keep it that way for the 2015
  Shield). Guide speed rules: guide data is per-channel state (`vm.epgFor(key)`), and the focused
  item goes into a `State` read only by `GuideHeader` — never read per-move state in GuideScreen's
  body, or every row redraws on each D-pad press.
- Accent color is user-chosen (Settings → Appearance, presets in `Theme.kt` `AccentPresets`,
  saved in Prefs). `AppColors.Accent` is state-backed, so reading it recomposes on change. Used
  tastefully: sidebar highlight (glass pill: 2dp accent border, ~16% accent fill, light top
  sheen), current-section icon, settings headers, text-field focus, guide accents, mini-player
  border. All focusable items share the glass highlight via `glassColors` / `glassBorder` /
  `glassSheen` in `Components.kt` (TvRow, TvButton, game cards, guide cells); no more solid white.
- Brand: teal (`AccentPresets[0]`, #1FE3CC) with a lime highlight (`AppColors.Highlight`,
  #C9FF3F: guide progress bar, "Now" label, Now playing icon). Logo (owner's pick, "option B"): a teal
  bar and a lime triangle with a gap between them (a K that doubles as a previous-track symbol) on a
  dark circle with gradient depth (lit top-left, darker rim, thin rim sheen, teal glow behind the glyph).
  Dec 2026 tweak (owner's pick, "option E"): the bar's rounded ends line up with the triangle's top and
  bottom points, and a masked teal overlay leaks into the triangle from its top and left point.
  Drawn in `design/logo/mark.py`; `build_assets.py` renders PNGs into `./out`: `kroma_mark.png` (round
  badge → Android `drawable-nodpi` and iOS `kroma_mark.imageset`), adaptive icon layers
  `ic_kroma_background.png` + `ic_kroma_foreground.png` → `drawable-nodpi/ic_kroma_e_background|foreground.png` (`@mipmap/ic_kroma_e`; the badge circle exactly
  fills the 288px launcher crop), `banner_kroma_xhdpi|xxhdpi.png` → `mipmap-xhdpi|xxhdpi/banner_kroma_e.png` (`@mipmap/banner_kroma_e`),
  and `ios_icon.png` → `AppIcon.appiconset/icon.png` (full bleed, iOS rounds it). Resource names change
  with each logo so TV launchers that cache icons pick up the new ones. The accent pref key is versioned (`accent_color_v2`).
- Fonts: Inter for all text (static TTFs in `res/font`, applied via `LocalTextStyle` in `Theme.kt`);
  **Krona One** (brand font, `res/font/krona_one.ttf`, `KronaOne` in `Theme.kt`; iOS
  `ios/Orka/Fonts/KronaOne-Regular.ttf` via `UIAppFonts`, `Brand.font(...)`) only for the name
  (menu wordmark, About, Welcome, TV banner) and screen titles (`ScreenTitle`) on Android. One weight, very wide:
  never use it for body text or lists. On iPhone/iPad it is for **tab titles only** (Alex, Dec 2026), not page titles,
  About or Welcome: use `.tabTitle("...")` for a tab (iPhone and iPad draw `TabTitleText`, the same text as Home's title, as a
  toolbar item because the system title lost the font on Live TV and doesn't show at all under an iPad's top tab bar) and `.tabOrPageTitle`
  for pages that are tabs only on iPad. A tab with `tabTitle` can't also have `.searchable` (the field sits open under the title). Pages that show their own name (movie, show) use `.hiddenNavigationTitle`.
- Internal names (`OrkaCore`, `ios/Orka/`, the Xcode target/scheme `Orka`, `.OrkaLauncher`,
  `OrkaIcons`, `OrkaDemo`) are leftovers from the Orka name and are kept on purpose:
  renaming them gains nothing visible and risks breaking builds, the launcher alias or the screenshot scripts.
- Back on the TV: each screen's own steps first (player → mini, guide channels → groups, detail
  screens close); with nothing left, Back opens the side menu (`MainScreen` BackHandler, off while
  the menu has focus); Back from the menu stops a mini player if one is running, then leaves Kroma.
- The home-screen entry is the `<activity-alias android:name=".OrkaLauncher">` (MainActivity is not
  exported). It was added so Google TV on the onn reloads the Kroma icon; don't rename it.
  Fire TV (the owner's TCL Fire TV) ignores `android:banner` for sideloaded apps and draws the square
  app icon centred in its tile with grey bars (a wide icon was tried in 0.1.11 and didn't show). So the
  app's and the alias's `android:icon` is `@drawable/ic_kroma_e_tile` (512px square: logo above "Kroma",
  `fire_tile.png` from `build_assets.py`). The banner is a mipmap like Wholphin's (a sideloaded app that
  does get a wide Fire TV tile on the owner's TV). Fire TV caches the tile until the app is reinstalled.
- Playlists can be edited (Settings → Edit; same screen as Add, prefilled; type is fixed). Saving
  re-checks the login or re-downloads the M3U, keeps the playlist id (favorites/hidden groups stay),
  and reloads it if it's the one in use. Same on iPhone (Settings → swipe or ⓘ → Edit).
- Tablet menu (Alex, Dec 2026, v0.1.37): Settings > Appearance > Menu "Tablet (always open)" / "TV". Prefs `tablet_menu`
  (unset = on for touch tablets via `isTouchDevice()`, off on TVs), `vm.tabletMenu`. On: the side menu is always shown
  open (`pinned` in `MainScreen`/`Sidebar`, no dim, never slides off in the guide), screens start to its right
  (`SIDEBAR_EXPANDED` padding; Home's own `startPad` drops the icon room), items ~48dp tall with 10dp gaps.
- Hold OK on a channel = toggle favorite.
- Favorites are hearts everywhere (Alex, Dec 2026; was a gold star): iOS `heart`/`heart.fill` in `Brand.live`, Android "♥"/"♡" in `AppColors.Danger` and the menu's heart icon. Ratings keep "★".
- Settings: multiple playlists, TS/HLS format, compact list, show/hide scores, my teams.

## Roadmap

1. ~~TV guide grid~~ (done). Still to do: program search and guide-based sports matching
   (need bulk EPG, e.g. `xmltv.php` — watch memory on the 2GB onn)
2. Tune sports channel matching from the owner's real channel names
3. Multi-view (Shield ~4 tiles, onn ~2; limited by provider connections)
4. Recording to USB drive (Shield has USB-A; onn needs a USB-C hub)
5. ~~Icon/banner, in-app update prompt~~ (done)

## Owner's Mac test setup (adb shortcuts)

The owner has Homebrew + `android-platform-tools` (adb 37) on their MacBook and
these shortcuts in `~/.zshrc` (between `# --- Kroma shortcuts ---` markers):

- `kroma-update` — downloads the latest release APK to `~/Downloads/tvapp.apk`,
  installs it with `adb install -r` on every box in `KROMA_BOXES`, then launches it.
- `kroma-log` — live `logcat` filtered to the app's process (`pidof io.github.isochromic.tv`).
- `KROMA_BOXES=(192.168.0.216:5555)` — Shield (Network debugging, authorized).
  onn is `192.168.0.215` (DHCP reservation) but not reachable from the Mac yet
  (ARP "incomplete"; wireless pairing fails) — unresolved.

**When the app is renamed** (currently "Kroma"), give the owner an updated
shortcuts block to replace the old one in `~/.zshrc` (delete between the markers, paste the
new block): rename `kroma-update`, `kroma-log`, `KROMA_BOXES` and the marker comments to match. If the repo name or
release asset name (`tvapp.apk`) changes, update the download URL there too, and
the Downloader code note above. Do NOT change `applicationId`
(`io.github.isochromic.tv`) as part of a rename — the display name lives in
`app/src/main/res/values/strings.xml` (`app_name`) and can change freely.
