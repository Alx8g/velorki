# Velorki — instructions for coding agents

Velorki is a free, open-source Flutter bike route planner and ride recorder
(iOS + Android) on OpenStreetMap data. Routing runs on the phone (a Dart port
of BRouter in `app/packages/brouter_dart`); `web/` is one Next.js app serving
velorki.com and the thin relay on api.velorki.com, which only holds OAuth
secrets, the hosted LLM and shared links. Read `docs/ARCHITECTURE.md` before
changing structure.

## Repositories

- **`~/Work/velorki`** (this one, `orkitec/velorki`): the app, the website and
  relay (`web/`), the BRouter profiles and deploy files, the gazetteer builder
  and the oracle. The site and the relay deploy together, by Orkify onto the
  VPS — `docs/DEPLOY_WEB.md` is the runbook.
- **`~/Work/velorki-data`** (`orkitec/velorki-data`): the tile mirror. Its
  `publish-tiles` workflow copies brouter.de's rd5 tiles into GitHub Releases
  monthly; `publish-gazetteer` then builds a `<TILE>.gaz` per tile from
  Geofabrik extracts with *this* repo's `tools/gazetteer/build.py` and attaches
  it beside the rd5. The app follows `main/latest.json` there and merges every
  shard's `manifest.json`. A change to the `.gaz` format or the manifest shape
  touches both repos; the file format is documented here, the mirror there.

## How to work here

- **Verify on a device before committing.** Unit tests are not enough for UI
  or map changes: build (`flutter build apk --profile --dart-define-from-file=env/local.json`),
  install on the emulator or the phone, drive the flow, look at a screenshot.
  Commit after that, push in batches, never one push per fix.
- **Commits**: plain English, say what changed and why. No AI attribution,
  no `Co-Authored-By` or session trailers.
- **Before any commit**, from `app/`, over `lib test integration_test` as
  `app.yml` does: `dart format`, `flutter analyze --fatal-infos`,
  `dart analyze --fatal-infos` (riverpod_lint only runs through `dart analyze`),
  `flutter test` (and again with `--dart-define=VELORKI_TEST_LOCALE=de`, as
  CI does), `bash tool/unused_code.sh` (public code and files nothing uses), and
  `dart test` in any package you touched.
- **In `web/`** (npm, Next.js 16): `npm run dev`, `npm run build`,
  `npm test`, `npm run lint`, `npm run typecheck`, `npm run check:deps`
  (no native addons, no install scripts — the rule that keeps a fork cheap to
  host), `npm run locales -- --check`. Run
  `npm run lint && npm run typecheck && npm test` before committing anything
  under `web/`. A change to `messages/en.json` or `content/en/` carries its
  translation into every other language in the same commit, as the app's
  strings do; legal pages get a person's read before they go live. The blog
  (`content/<locale>/blog/`) is the exception: posts are not translated.
- **Delegation**: routine implementation goes to cheaper subagents with a
  precise brief; design decisions, verification and review stay with the
  main agent. Subagents must not commit.
- **Licence**: AGPL-3.0-only for the whole repository (one `LICENSE` at the
  root); an outside contribution may only be merged once its author has signed
  the CLA (`CLA.md`, checked by `.github/workflows/cla.yml`). `ADDITIONAL_TERMS.md`
  is the section 7(b) attribution term; do not add further terms.
- Keep docs terse and current. Delete rather than rewrite. No plan history.

## Toolchain facts

- Flutter/Dart/Java via mise (`mise.toml`); maplibre_gl needs Java 21,
  permission_handler needs compileSdk 37. Android SDK at `~/Android/Sdk`
  on Linux, `~/Library/Android/sdk` on macOS (`mise.toml` picks by OS).
- Codegen: `bash tool/gen.sh` (riverpod, freezed, drift, gen-l10n, and the
  in-app guide: `web/content/<locale>/docs` copied into the git-ignored
  `assets/guide/`); every workflow runs it before building. build_runner
  here has no `--delete-conflicting-outputs`.
- Strings are written in `app/lib/l10n/app_en.arb` and translated into every
  other `app_*.arb` in the same commit (by the agent, in the terms of
  `docs/GLOSSARY.md`, which also covers the website, guide and store texts);
  run `gen.sh` after editing. The push uploads them
  to Crowdin as approved; people's fixes there come back as a pull request
  on `l10n/crowdin`, which is merged before the next translation change.
- Config is `--dart-define-from-file=env/<name>.json`. `env/local.json` and
  `env/phone.json` are git-ignored: local points the tile mirror at
  `http://10.0.2.2:8000` (emulator only, debug builds only — profile builds
  block cleartext), phone at the GitHub Releases mirror.
- Emulator: start with `~/Work/bin/velorki-emu` (sizes the window for the
  tiled desktop). Two devices are usually attached: always pass `adb -s`.
  `app/tool/emu_ride.py` simulates a moving rider with course and speed
  (`adb emu geo fix` gives neither), for follow-mode and recording checks.
- Never `pkill -f <pattern>` from a shell whose own command line contains the
  pattern; use `pkill -x` or `[p]attern`.

## Code conventions

- Feature-first layout under `app/lib/features/<feature>/{data,domain,application,presentation}`;
  pure logic in `app/packages/*` (no Flutter imports).
- `app/packages/brouter_dart` is a transliteration of upstream BRouter: no
  behavioural changes inside ported files, upstream releases are ported as
  patches and proven by re-recording the oracle corpus. See its README,
  "Keeping up with upstream".
- The gazetteer file (`tools/gazetteer`, read by `GazetteerStore`) is on
  riders' phones once a build ships: change it additively (new tables or
  nullable columns the app treats as optional) and keep `schema_version`;
  a breaking change bumps the version, and the app skips files it cannot
  read.
- Riverpod 3 codegen, freezed, Drift. Screens read the map through
  `PlannerMapHost`; nothing outside `features/map` imports maplibre.
- Maps: `MapChromeInsets` tells the map what a screen's chrome covers;
  `PlannerMapHost(embedded: true)` for maps that do not reach the bottom edge.
  Route/marker colours come from the theme via `MapPalette`.
- Theme: `app/lib/app/theme.dart` (`AccentPreset`, `VelorkiColors`). Stat
  captions render upper-case (`StatTile`, `SectionCaption`), so widget tests
  look for `DISTANCE`, not `Distance`.
- The floating navigation bar overlays content (`extendBody`): scroll views
  pad by `MediaQuery.paddingOf(context).bottom`.
- Modal sheets open on the root navigator (`useRootNavigator: true`).
- Turned sideways (`ShellLayout`, `lib/app/shell_layout.dart`) the bar is
  the same floating bar turned a quarter, a rail on the side the phone's
  bottom edge went to, and each tab's sheet is the upright sheet turned with
  it (`AdaptiveDockingSheet`, `QuarterTurnedFrame`), content turned back
  upright. Screens size their sheet from `SheetGeometry`, never from the
  screen's height, and keep chrome over the map clear of it with
  `BesideSheet`. Widget tests run upright (`test/flutter_test_config.dart`);
  a landscape test clears `debugShellLayoutOverride`. Flutter's
  `landscapeLeft` is not the same physical turn on iOS and Android.
- Layout is decided by the window's size alone, never the device or its
  orientation APIs: a window wider than tall with a shortest side under 600
  is a phone on its side and gets the rail; a tablet-class window
  (`isWideWindow`: shortest side and width both 600 or more, an iPad or a
  foldable's inner screen) gets `ShellLayout.wide`: a phone placed in a
  column over a full-window map (`wide_panel.dart`), on the side the rider
  picks (Settings → Appearance, left or right; `WideColumnSide` also has a
  centre). Everything in the column runs the phone's own code: each tab's
  navigator is in it with a phone's media (`WidePanelColumn`), the bar at
  its bottom; full pages too (push `ColumnPageRoute`, `ColumnPage` for
  the router's, which keeps the map painted beside the page); modal sheets,
  dialogs and menus land there because `WideAppFrame` gives the root
  navigator display features (hinges, as a foldable has) either side of
  the column. The map takes no touch while a page covers its tab
  (`TabPages`). Anything else is upright. Each side keeps its own
  safe-area inset (a system bar can stand on one side). Camera padding in a map tab reads the window
  (`MediaQueryData.fromView`), not the column (`visibleMapPadding`), and
  counts the column as covered; nothing caches a size in `State`, and the
  widgets are the same in every layout, so a resize mid-ride switches live.

## Tests

- `app/test`: widget/unit tests per feature with `support/` harnesses and fakes.
- `app/integration_test`: emulator flows; run all with `app/tool/itest.sh`,
  one `flutter test` per file. `VELORKI_ITEST_SHARD=1/3` runs a third of the
  files (Android CI splits it three ways), `VELORKI_ITEST_DRY_RUN=1` just lists
  what a shard would run, and `VELORKI_ITEST_COMBINED=1` runs
  `integration_test/all_tests.dart` — every file grouped into one process, one
  build and one attach, which is what iOS CI does. So a test may assume neither
  a fresh process nor anything a file before it left behind.
  `app/tool/itest_mirror.sh` builds and serves the tile mirror they download
  from — the oracle rd5 plus its `.gaz` fixture — on port 8000.
- BRouter parity: `tools/brouter-oracle` with the two committed tiles in
  `tools/brouter-oracle/tiles/`; the corpus is bound to those exact bytes.
- AI features: `test/support/mock_relay.dart` mocks the relay at the HTTP
  layer in-process (the real `RelayClient`, SSE parsing and timeouts above
  it); its answers are copies of the `web/openapi.yaml` examples, held to the
  yaml by `test/features/assistant/relay_contract_test.dart`, and requests
  and scripted replies are validated against the yaml's schemas.
  `integration_test/ai_assistant_test.dart` runs the main flows on a device.
- `app/test/perf`: timings against a real gazetteer, skipped unless
  `GAZETTEER_PERF_FILE` names a `.gaz` (`--dart-define` or the environment).
- `app/test/search_quality`: the search scored per tile and corruption kind
  over `tools/gazetteer/testset/` (generated by `testset.py`, hand-written,
  adopted), skipped unless `VELORKI_GAZ_DIR` names a directory of `.gaz`
  tiles; never fails on a low score. See tools/gazetteer/README.md.
- `app/test/features/navigation/routing_scenarios_test.dart`: rides replayed
  through the navigation controller and the on-device router
  (`support/ride_replay.dart`), every scenario in every `RerouteMode`, each
  held to what its mode promises (`_expectMode`). Madeira runs always on the
  oracle tile; New York when `VELORKI_NYC_SEGMENTS_DIR` holds `W75_N40.rd5`.
  `integration_test/live_reroute_test.dart` rides each mode off the route and
  back on the iOS simulator.
- Landscape: `test/app/landscape_test.dart` (three phone sizes),
  `test/app/wide_layout_test.dart` (iPad and foldable windows, live resize) and
  `integration_test/orientation_test.dart` (turns the phone with a ride
  running). The test font draws every glyph a full em wide, so
  `expectNoClippedText` fails at a phone's width sideways where the real font
  fits (`pumpRecordingApp(expectTextFits: false)`): check text fit on a
  simulator there. An integration test that turns the screen ends with
  `setPreferredOrientations([portraitUp])`, never `[]`: unlocked, iOS turns
  back to the simulated device's last orientation and the next file of the
  one-process suite runs sideways. Over map tabs no `ColoredBox` (it takes
  every touch, transparent or not), and the native (i) button's margin is
  measured from the safe area on iOS.
- CI: `app.yml` (every push; `check` is the static checks and the unit tests,
  `apk` builds the debug artifact beside it, `fdroid` builds the
  Google-free APK with `tool/fdroid_build.sh` and fails on any Google or
  store class in its dex (`docs/FDROID.md`), and `gazetteer` builds the
  Liechtenstein extract and checks the `.gaz` fixtures), `integration.yml` and
  `integration-ios.yml` (every push to main that touches app/tiles/fixtures,
  plus nightly, which a `gate` job stops when a run on main finished in the
  last 24 hours or one tested the same commit in the last 7 days; a newer
  push cancels the older run. Android shards the suite
  three ways across API levels 31, 35 and 36, caches Gradle and the AVD
  snapshot, and boots an emulator that timed out once more (a failed test is
  never retried); its `fdroid` job runs the same suite, three ways, in the
  build `tool/fdroid_strip.sh` has stripped, on an AOSP (`default`) API 35
  image with no Google Play Services, minus the files that import a stripped
  plugin and led by `fdroid_smoke_test.dart` (`docs/FDROID.md`); iOS is one job running the whole suite in one process
  (`VELORKI_ITEST_COMBINED=1`), because there the Xcode build and the simulator
  boot cost more than the tests, and caches the derived data and the Swift
  packages; the app has no CocoaPods),
  `locales.yml` (by hand: the widget suite once per language found in
  `app/lib/l10n/app_*.arb`; `app.yml` itself runs English and German),
  `gazetteer-perf.yml` (nightly, times the search against New York off the
  mirror), `gazetteer-sample.yml` (weekly and on pushes to main touching
  `tools/gazetteer/`: builds seven real Geofabrik extracts, one per hard
  script or volume case, and runs `check.py` on every tile, ahead of the
  publish on the 1st), `routing-scenarios.yml` (nightly, the routing scenarios over the
  New York tile, cached per mirror snapshot), `brouter-oracle.yml` (weekly), `store-assets.yml` (by hand: the App Store screenshots (iPhone, iPad and the iPhone Duo's inner display, unfolded by `app/tool/duo_state.c`), slides and preview as an artifact, and from a `v*` tag, after approval in `release`, the screenshots onto an App Store version; the Google Play set from an Android emulator as an artifact, and with `upload`, after approval in `release`, onto the Play store listing), `web.yml` (every push touching
  `web/`: lint, typecheck, vitest, `check:deps`, the locale check,
  `npm audit --omit=dev` and `next build`). No rd5 comes off brouter.de; the oracle job
  does fetch the pinned upstream release zip. Every workflow declares the least
  privilege it needs (the default token is read-only) and every `uses:` is
  pinned to a commit SHA with the tag in a comment. The repository allows
  only selected third-party actions: a new `uses:` from another owner must
  be added to the patterns under Settings → Actions → General first, or
  the run ends in `startup_failure` with no log. (GitHub's "require SHA
  pinning" setting stays off: it also rejects the unpinned actions that
  composite actions such as flutter-action call internally). `workflows-lint.yml`
  runs actionlint (pinned binary, sha256-checked; shellcheck at warning level)
  on every push touching `.github/workflows/`. CodeQL is two workflows, not
  GitHub's default setup (which must stay off): `codeql.yml` (no build: TS,
  Python, Ruby, the workflows, C) on every push and pull request, and
  `codeql-native.yml` (weekly and on native changes) building the Kotlin with
  Gradle and the Swift with `xcodebuild` itself, since CodeQL cannot see a
  compile started through Flutter or anything else in `/usr/bin`. A `v*` tag push runs `release.yml`: a
  `version` job checks the tag against the pubspec and takes one build
  number, the pubspec's `+N` (raised by the release commit above every
  earlier tag's; F-Droid builds the same tag with it), for both platform
  jobs, Android (Play internal,
  GitHub Release, and the Wear OS app's AAB, uploaded to `wear:qa` only with
  the repository variable `WEAR_RELEASE=true`) and iOS (xcodebuild with cloud signing, TestFlight; one-time
  setup in `docs/RELEASE_IOS.md`), each checking it against its store first and
  waiting in the `release` environment for the maintainer's approval in the
  Actions UI before anything is signed or published. An existing tag is
  released again by dispatching `release.yml` on `main` (the current workflow,
  the tag's code) with `tag`, `platforms` (both/android/ios), `dry_run` (build
  and sign, upload nothing, no GitHub Release) and `build_number` (reuse the
  other store's number instead of computing one). Only logins in the repository
  variable `RELEASE_ACTORS` may start or re-run a release (unset: every run
  fails). A platform job whose store already has the build number reports it
  and uploads nothing; the GitHub Release is made only if missing. A push to the `production`
  branch (main merged in, which is how a release happens) also runs
  `web-app.yml` when `app/` or `deploy/cloudflare/` changed (the web planner
  onto Cloudflare Pages, after approval in `release`; also by hand, and from
  a tag through `release.yml`), and it runs
  `web-deploy.yml` in the `web-production` environment: it re-runs `web.yml`'s gate
  and then `npx orkify deploy upload .` from `web/`, with `ORKIFY_API_KEY` as
  that environment's only secret. No SSH, no host key, no deploy user. Uploading
  only publishes the artifact; the deploy is triggered in the Orkify dashboard,
  and the agent on the VPS then builds it there.
  `deploy/web/velorki-deploy`, the old forced command, stays as the SSH
  fallback for forks without an Orkify dashboard; `docs/DEPLOY_WEB.md` is the
  runbook.

## Verifying on the emulator

1. `bash app/tool/itest_mirror.sh` serves the Madeira rd5 and its `.gaz` on
   port 8000; `env/local.json` points `VELORKI_SEGMENTS_URL` at
   `http://10.0.2.2:8000` (debug only — a profile build blocks cleartext, so
   use `env/phone.json` or the real mirror there).
2. `cd app && flutter build apk --debug --dart-define-from-file=env/local.json`
   (`--profile` for anything about frame times), then
   `adb -s emulator-5554 install -r build/app/outputs/flutter-apk/app-debug.apk`.
3. Drive the flow and take a picture:
   `adb -s emulator-5554 exec-out screencap -p > /tmp/shot.png`.
4. `app/tool/itest.sh <name>` installs its own test build over the app with
   `adb install -r`, so app data survives and the downloaded tile is reused.
   A build signed differently (a release build over a debug one) does force an
   uninstall, and then the region has to be downloaded again.
