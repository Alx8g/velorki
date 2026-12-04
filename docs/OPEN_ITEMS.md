# Open items

Everything below needs a person, a Mac, a live service, or a longer test on
the phone than has happened so far. The app runs on a Pixel 3 XL and has
recorded real rides; planning, on-device routing, the map and recording are
exercised there. The items here are the parts not yet covered by that.
Velorki is live on the App Store and Google Play.

## Servers and accounts (Steffen)

- [ ] **Strava**: submit the API review once close to 10 connected athletes
      (Strava takes it only then, and caps an unreviewed app at 10); keep
      the developer account's Strava subscription active.
- [ ] **Strava API host**: `api-v3.strava.com` is available from 2027-01-04
      and required by 2027-06-01. Switch `UPSTREAMS.strava.base` in
      `web/src/server/passthrough.ts` (and `STRAVA_TOKEN_URL` in
      `web/src/server/oauth.ts`, and any Strava host in the app). Strava's
      `/oauth/deauthorize` retires 2027-06-01: move revocation to a
      relay-side `POST /oauth/revoke` before then.
- [ ] App attestation (App Attest / Play Integrity) for the relay's free
      Strava/RWGPS paths — only if abuse shows (rate limits now); unverified
      callers would get tighter limits rather than a block.
- [ ] **Head-unit sync** (Plus): send a route to Garmin, Wahoo and Hammerhead.
      None takes courses over Bluetooth from a third party; each has a cloud
      API behind a partner programme (Garmin Courses via Connect, Wahoo Cloud
      API, Hammerhead dashboard) that needs a server-side secret, so it lives
      in the relay. Garmin first. GPX export into the makers' apps works today.
- [ ] **Privacy policy, kept true**: the AI section says requests go through
      OpenRouter only to providers that neither train on nor retain them (keep
      those account settings on), and the log retention says 14 days for the
      web server's access logs and 90 for the application log lines in Orkify.
- [ ] **Geocoder**: the on-device gazetteer is done — a rider with routing
      tiles searches `<TILE>.gaz` first and only reaches Photon by tapping
      "Search online for …". The `publish-gazetteer` workflow in
      [velorki-data][data] builds them per Geofabrik extract after every
      tile snapshot. Remaining: a relay endpoint in front of Photon (Komoot
      first, a keyed OSM geocoder such as Geoapify as fallback) for everyone
      without tiles — the app goes straight to the public Photon instance
      today.
      Decided 2026-09-16: Apple and Google search are not options — Apple's
      agreement (Attachment 6, "Map Data" includes coordinates and points of
      interest; 2.4 results only on an Apple map; 2.5 not stored) and Google's
      terms (no Core Services with a non-Google map) both forbid a search pin
      on our OpenStreetMap map.

[data]: https://github.com/orkitec/velorki-data

## Weather

- [ ] **OPERA radar**: the edge of its coverage leaves a pale wedge of
      satellite estimate west of Ireland. A MeteoGate API key
      (devportal.meteogate.eu) as a relay secret once the open bucket is not
      enough; the anonymous API is rate-limited.
- [ ] **More radar countries for Plus**: Austria from GeoSphere's 1 km
      nowcast (CC BY 4.0, 240 requests an hour); Latvia, the Balkans and
      Greece's gaps not yet looked into.
- [ ] **Plus forecast maps**: 2 km regional models for 2–60 h — DMI's
      HARMONIE DINI over most of Europe (CC BY 4.0, simple-packed GRIB2 from
      its EDR API) and DWD's ICON-D2 over central Europe — and the chance of
      rain as a map (DINI's ensemble percentiles, NOAA's NBM in the US).
- [ ] **WeatherKit** for the Plus route forecast worldwide, minute by minute
      for the first hour; Apple's terms on caching and attribution first.

## On the Mac (Xcode)

- [ ] **Bluetooth on the Android phone**: scan, pair and ride with a strap or a
      cadence sensor on the Pixel; the manifest's `neverForLocation` scan flag
      and the capped legacy permissions were written without an Android SDK
      on the Mac. A combined speed-and-cadence sensor is stored with both
      kinds, so the wheel field shows for a crank-only one; reading the CSC
      Feature characteristic (0x2A5C) at pairing would settle it.
- [ ] **Wear OS app end to end** (`app/android/wear`): driven on the Wear OS 5
      emulator from adb only; pair a watch (or a Play Store phone image with
      the companion app) and ride once: start on the phone and on the wrist,
      pause, finish, heart rate in the hub, the ongoing activity, the watch
      woken by the phone's message. Add the Wear OS form factor in the Play
      Console before the first release uploads to `wear:qa`.

## Still to try on the Android phone

Done on the Pixel: planning with on-device routing, tile download over the
GitHub Releases mirror, recording a ride with the screen on, continuing a
stopped ride, the Library's rides list.

- [ ] Recording: 2 h with the screen off, no gaps; swipe the app away mid-ride
      and reopen (reattach); kill the process and relaunch (resume/finish
      restores the points); the notification updates and returns to the app on
      tap; the battery-optimisation prompt appears once.
- [ ] Open-with: a GPX from a file manager, from Gmail, and from Chrome's
      downloads; a share-sheet GPX from Komoot. (The emulator cannot grant
      content URIs from the shell.)
- [ ] OAuth callback lands in `CallbackActivity` without a chooser dialog.
- [ ] Strava upload timing against the poll backoff and `sport_type`
      acceptance; RWGPS task errors for an untimed GPX (`time_data_missing`).
- [ ] `LSApplicationQueriesSchemes` actually takes the app-to-app Strava flow.
- [ ] `velorki://share/<id>` from a browser opens the import preview.
- [ ] Tap a `https://velorki.com/s/<id>` link in Chrome: the app opens
      directly (App Links verification), not the website.

## Store consoles

Everything still unticked in [STORE_CHECKLIST.md](STORE_CHECKLIST.md).

## Later

- **Tile downloads in the background**: the rd5 download runs while the app is
  open and stops when it is killed (the `.part` file resumes next time). An
  Android `dataSync` foreground service with a progress notification, and iOS
  background URLSession, are the next step for 250 MB tiles.
- **Wi-Fi-only downloads**: `connectivity_plus` is not a dependency, so the app
  cannot tell Wi-Fi from mobile data; the download screen says so instead of
  offering a switch that would not work.
- **On-device routing performance**: about half the JVM's speed, heap 65–77 MB.
  Still to do: a measurement on a mid-range phone (target: 60 km under 3 s) and
  rd5 delta updates (`Rd5DiffTool` is a stub).
- The tile grid overlay on the map; the viewport and the planner's
  missing-tiles banner are already wired.
- **Data hosting**: the mirror is GitHub Releases, which has no
  service commitment and undocumented bandwidth limits. Decided 2026-09-16:
  move `latest.json` and the files to an S3-compatible object store with free
  egress (Cloudflare R2, or Hetzner Object Storage for a German provider),
  keep GitHub Releases as the fallback, and teach the app a list of mirrors
  in the pointer. Both publish workflows gain an upload step.
- Photon self-hosting.
- **Watch complications**: the Apple Watch app has none yet.
