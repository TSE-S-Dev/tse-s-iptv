# TSE-S IPTV

A free IPTV player for Apple TV, with its source code public. It plays live TV, films and series from your **own**
Xtream Codes provider, records and downloads, and copies recordings to your Mac with **TSE-S Dock**.

TSE-S IPTV includes no channels or content. You need a subscription from a provider.

Licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE): you may use, change and share it for
any noncommercial purpose, but not sell it or use it commercially. TSE-S IPTV is free and must stay free.
The names and logo are trademarks: see [TRADEMARKS.md](TRADEMARKS.md). (Versions before December 2026 were
published under the Mozilla Public License 2.0.)

## What's here

| Path | What it is |
| --- | --- |
| `TSE-S-IPTV.xcworkspace` | Open this. Contains the app project and the shared package |
| `apps/TSE-S-IPTV` | tvOS 17+ app (SwiftUI; UIKit for the player view) |
| `apps/TSE-S-IPTV-TopShelf` | Top Shelf extension: Continue Watching and favourite channels |
| `apps/TSE-S-IPTV-Mobile` | iPhone, iPad and Mac (Catalyst) app: its asset catalogue; the code is shared with `apps/TSE-S-IPTV` |
| `apps/TSE-S-IPTV-Widget` | Home Screen widget for iPhone, iPad and Mac: the Top Shelf's Continue Watching and favourites |
| `apps/TSE-S-IPTV-Mobile-UITests` | Touch-driven UI tests and screenshots for iPhone and iPad |
| `apps/TSE-S-Dock` | macOS 14+ menu-bar app: auto-copy recordings, record the TV's schedule |
| `apps/TSE-S-IPTV-UITests` | Remote-driven UI tests |
| `apps/Config` | `.xcconfig` build settings, Info.plists, entitlements |
| `apps/project.yml` | [XcodeGen](https://github.com/yonaskolb/XcodeGen) spec the project is generated from |
| `packages/TSESCore` | Swift package: `XtreamKit`, `CatalogStore`, `PlayerKit`, `RecordKit`, `ShareKit`, `MediaRemux`, `FFmpegEngine` and tests |
| `testserver/` | Docker Xtream test server with free test content ([README](testserver/README.md)) |
| `design/` | Icon master (SVG layers) and `make_icons.py`, which renders every icon asset |

## Build and run

Requirements: Xcode 16 or later, plus Docker Desktop for the test server.

```sh
git clone git@ssh.bitbucket.org:andrethegiant1969/tse-s-iptv.git TSE-S-IPTV && cd TSE-S-IPTV
(cd testserver && docker compose up -d)      # Xtream test server on http://localhost:8080
open TSE-S-IPTV.xcworkspace                 # run the TSE-S IPTV scheme on an Apple TV simulator
```

Debug builds pre-fill the test server and the `demo` / `demo` login.

To run on a real Apple TV, copy `apps/Config/Signing.xcconfig.example` to `apps/Config/Signing.xcconfig`
(git-ignored) and set your team ID. Point the app at your Mac's address, for example
`http://dev-mac.local:8080`.

### Build configurations

| Configuration | Used for | Recording and downloads |
| --- | --- | --- |
| Debug | Development; defaults to the local test server | On |
| Release-Full | Build-from-source and sideloading (`TSE-S IPTV` scheme) | On |
| Release-AppStore | App Store submission (`TSE-S IPTV App Store` scheme) | On by default; can be compiled out (see `Release-AppStore.xcconfig`) |

Recording is compiled in by the `RECORDING_ENABLED` flag.

### Two Apple TV apps

| Scheme | Playback | Third-party code |
| --- | --- | --- |
| `TSE-S IPTV` (full) | Apple's player plus the FFmpeg engine | MPVKit, FFmpeg and friends (LGPL), statically linked |
| `TSE-S IPTV App Store` | The same: Apple's player plus the FFmpeg engine | The same |

The two apps build the same sources with the same bundle ID, App Group, Keychain group and settings keys,
so installing one over the other keeps every signed-in provider. The full app links the `FFmpegEngine`
package product, compiles with `FFMPEG_ENGINE`, and calls `FFmpegEngine.register()` at launch, as does the
App Store app, so it plays every format providers serve (see "FFmpeg engine and the LGPL"). They differ only in
their configuration: Release-AppStore has the tip jar and no test-server default.
Archive `TSE-S IPTV App Store` for TestFlight and the App Store (both share one App Store Connect record). CI can do this on `v*` tags once a macOS runner is set up. Install `TSE-S IPTV` from Xcode, or build it from source.

### Project file

The `.xcodeproj` is generated. Edit `apps/project.yml` or the `.xcconfig` files, then run:

```sh
brew install xcodegen
cd apps && xcodegen generate
```

## iPhone, iPad and Mac

The `TSE-S IPTV Mobile` scheme builds TSE-S IPTV for iPhone and iPad (iOS 17+) and, through Mac Catalyst
("Optimized for Mac"), for the Mac (macOS 14+). It compiles the same sources as the Apple TV app; the
differences are `#if os(tvOS)` / `#if os(iOS)` in the shared code.

Like the Apple TV app, it comes in two builds, and both add the FFmpeg engine (MPVKit, LGPL) on iPhone and
iPad for what Apple's decoders can't play, such as 10-bit H.264, MPEG-2, VP9 and AV1.
`TSE-S IPTV Mobile App Store` is the one to archive for the App Store. It runs on Apple silicon Macs as
"Designed for iPad" (with FFmpeg) rather than as a Mac Catalyst app, because MPVKit has no Mac Catalyst build.
`TSE-S IPTV Mobile` (full) still builds for Mac Catalyst, without FFmpeg, for the Developer ID Mac app.
The table below compares the Apple TV and iPhone/iPad/Mac apps:

| | Apple TV | iPhone, iPad and Mac |
| --- | --- | --- |
| Player | Siri Remote presses and swipes (`PlayerViewController`) | Touch, pointer and keyboard (`TouchPlayerViewController`): tap for controls, double-tap a side to skip or change channel; Space, ← →, ↑ ↓, R, C and Esc |
| Channel list and options while watching | Panels over the video | Sheets |
| Picture in Picture and AirPlay | n/a | Yes; the player keeps running in the floating window while you browse |
| Live TV | Categories, channels and preview side by side | The same on iPad and Mac; a category menu above the channel list on iPhone |
| Home screen | Top Shelf | Widget (`TSE-S IPTV Widget`), from the same App Group snapshot |
| Sizes | TV sizes | `Metrics` in `Views/Components.swift` scales them for iPad/Mac and iPhone |

They're separate App Store apps from the Apple TV one, each with its own record and tips:

| App | Bundle ID | Tip product IDs |
| --- | --- | --- |
| Apple TV | `cloud.thesoftwareengineer.tse-s-iptv` | `cloud.thesoftwareengineer.tse_s_iptv.tip.*` |
| iPhone and iPad | `cloud.thesoftwareengineer.tse-s-iptv-mobile` | `cloud.thesoftwareengineer.tse_s_iptv_mobile.tip.*` |
| Mac, Developer ID (Catalyst) | `maccatalyst.cloud.thesoftwareengineer.tse-s-iptv-mobile` | `cloud.thesoftwareengineer.tse_s_iptv_mac.tip.*` |

On the Mac App Store, the iPhone and iPad app is offered to Apple silicon Macs ("Designed for iPad"), so it
shares the iPhone and iPad record. `apps/Config/TipJar-Mobile.storekit` holds both sets of tips for local
testing. The App Group and Keychain group are the same as the Apple TV app's.

```sh
xcodebuild -workspace TSE-S-IPTV.xcworkspace -scheme "TSE-S IPTV Mobile" -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build
xcodebuild -workspace TSE-S-IPTV.xcworkspace -scheme "TSE-S IPTV Mobile" -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' test   # needs the test server
```

Running the Mac build needs the Mac registered in the developer account (Xcode does this when you pick
"My Mac (Mac Catalyst)" and let it manage signing).

## Tests

```sh
# Swift package: unit tests, plus integration tests when the test server is up
cd packages/TSESCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer TSES_TEST_SERVER=http://localhost:8080 swift test

# Package tests and UI tests on the tvOS simulator
TEST_RUNNER_TSES_TEST_SERVER=http://localhost:8080 xcodebuild test \
  -workspace TSE-S-IPTV.xcworkspace -scheme "TSE-S IPTV" \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)'
# …and the same for the App Store app: -scheme "TSE-S IPTV App Store"

# Test server API contract
cd testserver && BASE_URL=http://localhost:8080 python3 -m unittest discover -s tests -v
```

CI is in `bitbucket-pipelines.yml`. At the moment it runs only the test server contract tests, on
Bitbucket's Linux runners, for pull requests and `main`. The Swift tests, the simulator tests and the
TestFlight upload on `v*` tags need a self-hosted macOS runner and are turned off. The top of the file
explains how to turn them on.

## Playback engines

`PlayerKit` chooses an engine per stream:

- **AVPlayer** (built in): HLS, MP4/MOV, H.264, HEVC (including HDR10 and Dolby Vision), AAC, AC-3 and E-AC-3.
  In both apps it also plays **MKV** with H.264 or HEVC video and AAC, AC-3 or E-AC-3 audio. This goes through
  `MKVRemux`, described below.
- **FFmpeg engine** (`FFmpegEngine` module, built on [MPVKit](https://github.com/mpvkit/MPVKit)), full app
  only. It plays raw MPEG-TS, MPEG-2, VP9, AV1, DTS, TrueHD and interlaced content. Hardware decoding is
  Auto / On / Off globally, with a per-channel override. Playback switches automatically between hardware and
  software decoding (each way, once per item) when the decoder fails, drops over 30% of frames for 5 seconds,
  or nothing plays within 15 seconds. If nothing is left to try, a stall shows an error instead of a blank screen.

In **Auto**, AVPlayer plays everything Apple TV decodes in hardware, and the rest goes to the FFmpeg engine
when the app has one (every build but the Catalyst Mac app). Without it, a film the native player can't play
shows the reason, for example "This film uses VP9 video, which Apple TV can't play without the FFmpeg engine."

### Native MKV (`PlayerKit/MKV`)

There is no transcoding. `MKVRemux` copies the frames, so Apple TV still decodes them in hardware:

1. It reads the Matroska header, tracks and seek index (Cues) over HTTP range requests.
2. It cuts the film into keyframe-aligned segments of about 4 seconds, using the Cues.
3. It serves fragmented-MP4 HLS from a loopback-only server on 127.0.0.1. The playlist, init segment and each
   media segment are built on demand from the frames the player asks for. Video sample entries are avc1/hvc1,
   with colour (nclx) and pixel aspect. Audio is mp4a, ac-3 or ec-3, with dac3/dec3 built from the first
   syncframe. B-frame decode times come from the sorted presentation times.

Switching audio tracks remuxes again from the current position. These files are not supported natively and
show an explanation instead: live (unknown-size) MKVs, MKVs without Cues, encrypted or compressed tracks,
and VP9, AV1, MPEG-2, DTS, TrueHD, FLAC and Opus.

`MKVRemuxTests` cover lacing, track and Cue parsing, remuxing every segment, and AVPlayer actually playing
and seeking each fixture, on macOS and tvOS. To inspect the output with ffprobe, run
`MKV_DUMP_DIR=/some/dir swift test --filter MKVDump`.

### FFmpeg engine and the LGPL

Every App Store app ships the FFmpeg engine, so it plays every format providers serve. The engine uses
MPVKit 1.0.0's LGPL product (`MPVKit`, never `MPVKit-GPL`, whose licence is
incompatible with this project's noncommercial licence). mpv renders with `gpu-next` over Vulkan on MoltenVK into a `CAMetalLayer`. The
player (`FFmpegEngine`) is built on tvOS and iOS only. `MediaRemux`, which turns recordings into MP4, uses
FFmpeg's libavformat on every platform, so TSE-S Dock and the macOS package tests download MPVKit too. MPVKit
1.0.0 ships static libraries, so only the code that is called gets linked: the full TV app contains mpv and
FFmpeg (the Debug app is about 55 MB), and TSE-S Dock contains FFmpeg's demuxers and muxers (about 37 MB). The LGPL
allows static linking when users can relink with a modified library, so the app's complete source is public
(a GitHub mirror of each release, `AppConfig.sourceCodeURL`) and builds with a free Apple developer account.
FFmpeg is built with `--enable-version3` (LGPL 3.0), and GnuTLS brings in Nettle and GMP (LGPL 3.0).

The apps carry the notices the licences require, in `apps/Licences/`: `NOTICES.txt` (every library, its
version, licence and source, how to relink, and a written offer of the source) and the full LGPL 2.1, LGPL 3.0,
GPL 3.0, PolyForm Noncommercial 1.0.0 and Apache 2.0 texts, and the trademark notice. Settings › About › Licences and source code shows them. When MPVKit is
updated, update the versions in `NOTICES.txt` from its `Sources/BuildScripts/XCFrameworkBuild/main.swift`.
Before each App Store release, run `scripts/publish-source.sh`: it publishes main's files to the public
mirror as one commit per release (branch `public`), without the private development history.

Metal API validation is turned off in both TV schemes, because it crashes MoltenVK when HDR plays in a Debug
run from Xcode (KhronosGroup/MoltenVK#2226).

### Recording on one connection

Recordings are saved on the Apple TV, exactly as broadcast. A recording normally opens its own connection
to the provider. If the account has none to spare (`active_cons` = `max_connections`) and you record the
channel you're watching, the player gives its connection to the recorder. It then plays the recording as
it's written, about 6 seconds behind live, and the info bar shows **BEHIND LIVE**.

`GrowingTSPlaylist` (in `PlayerKit/Local`) serves the growing `.ts` file to the player as an HLS EVENT
playlist on 127.0.0.1. It cuts segments at a PAT, preferably the one just before a keyframe, and times
them with the stream's PCR clock. A reconnect or splice is marked with `EXT-X-DISCONTINUITY`. Because the
whole recording stays in the playlist, pause and rewind work. When the recording stops, the player waits
until the provider reports a free connection, then returns to the live stream. Panels go on counting a
closed connection for a while.

While the recording holds the only connection, changing channel is blocked with an explanation. In Live TV
› Channel options, "Record now" offers **Watch and record** (which uses the same sharing) or **Record anyway**
when the provider says every connection is busy. The test server's `limited` / `limited` account has one
connection: UI tests sign in with it by setting `TSES_TEST_USER=limited`.

### MP4 recordings (`MediaRemux`)

Recordings are written as `.ts` while they run. With **Settings › Recording and downloads › File format ›
MP4**, the full app copies a finished recording into an `.mp4` and deletes the `.ts`. There is no
re-encoding: `FFRemuxer` copies the video and audio packets with libavformat. Subtitle, teletext and data
streams are left out, because MP4 can't hold them. HEVC is tagged `hvc1` so Apple's players accept it, and
the index goes at the front of the file (`+faststart`). If a recording reconnected and its clock restarted,
later packets are shifted so time keeps moving forward on every stream. If the conversion fails, the `.ts`
is kept.

`FFmpegEngine.register()` installs the converter as `RecordingManager.defaultRemuxer`. The Catalyst Mac app has
no converter, so it records `.ts` only and doesn't offer MP4. `FFRemuxerTests` convert a clip whose clock
restarts halfway and check that AVFoundation plays the result. They run with `swift test` and on the tvOS
simulator.

## Share to Mac

**Settings › Share to Mac** on the Apple TV runs a small web server (`ShareServer`) on the home network. It
answers local addresses only, and advertises itself over Bonjour as `_tse-s-iptv._tcp`. A Mac uses it
through TSE-S Dock or Safari.

**Pairing.** The TV shows a 6-digit PIN. Five wrong PINs lock pairing for 5 minutes. TSE-S Dock pairs for
good and keeps its token in the Keychain. A browser gets a 12-hour session cookie. When you click **Pair…**
in the Dock, it calls `POST /api/pair/show-pin`. The TV then shows the PIN above everything, including the
player, in a window of its own. The PIN closes when the Mac pairs, after 3 minutes, or on Menu. This call
only shows the PIN on the TV screen, which someone in the room can already see.

**HTTPS** (on by default). The first time sharing starts, the TV creates a self-signed P-256 certificate
(`ShareIdentity`, kept in the Keychain) and serves TLS 1.2 or later. The Bonjour TXT record says `tls=1`,
so the Dock uses `https://`. When the Dock pairs, it records the certificate's SHA-256 fingerprint. From
then on, every request and download must present that certificate (`TLSPinning`), so another device on the
network can't pose as the Apple TV.

- A different certificate, for example after the TV app is reinstalled, unpairs that TV in the Dock and
  asks you to pair again.
- A TV paired over HTTPS that later offers only HTTP is refused, so the token is never sent unencrypted.
- The TV's settings and the Dock both show a short fingerprint, so you can compare them.
- Safari warns about the self-signed certificate the first time you open the page.

`ShareTLSTests` run the server over HTTPS on loopback. They check that pairing records the fingerprint,
that a pinned client and download work, and that a client expecting another certificate is refused. On
macOS these tests create the certificate in the login keychain under a throwaway label, then delete it.

## TSE-S Dock

A menu-bar app for the Mac:

- Finds Apple TVs over Bonjour and pairs with the PIN the TV shows (see Share to Mac). Over HTTPS it pins
  the TV's certificate.
- Copies finished recordings and downloads to `~/Movies/TSE-S IPTV` (or a folder you choose), with resume.
  It then tells the TV, which can free the space.
- Never polls, so it never wakes a sleeping Apple TV for nothing. The TV advertises a share revision (`rev`)
  in its Bonjour TXT record. It re-checks its content every 15 seconds, locally, and after every change a Mac
  makes. The network's sleep proxy answers for a sleeping TV, so the Dock reads the revision without
  contacting the TV. The Dock connects only when the revision differs from the last one it finished, when
  you pair, or when you press **Check now**. Failed syncs are retried twice, 5 minutes apart. TV builds without
  `rev` are only checked with **Check now**.
- Optionally records the TV's scheduled programmes on the Mac, so nothing is missed while the TV sleeps.
- Saves recordings as MP4 by default, so they play in QuickTime. This covers its own recordings and `.ts`
  recordings it copies from the TV. Choose **Save recordings as › MPEG-TS** to keep them as broadcast.

## App Review notes

- The app ships with no content and no provider. Reviewers use the test server deployed for review
  (installed with `testserver/review/`, see `testserver/README.md`) and its `review` login.
- `NSAllowsArbitraryLoads` is on because many IPTV providers serve only plain HTTP.
- Local network access is used only when the user turns on Share to Mac. Transfers use HTTPS with a
  certificate the Apple TV makes for itself, and need a PIN shown on the TV.
- MKV playback uses a server bound to 127.0.0.1 (loopback only) that hands remuxed HLS to AVPlayer.
- The submitted app includes FFmpeg, mpv and other open-source libraries under the LGPL and other licences,
  listed with their licences in Settings › About › Licences and source code. The app's source is public.
- Optional tips use In-App Purchase (consumables) and unlock nothing (guideline 3.1.1). The app has no
  links, buttons or QR codes for paying outside the App Store.

## Support the project

There are no ads, and every feature is free. **Settings › Support TSE-S IPTV** offers optional tips
through In-App Purchase. They are consumables: tipping unlocks nothing and changes nothing in the app.
App Review accepts these "tip jars" under guideline 3.1.1. Links to outside payment services such as
Ko-fi or Open Collective are not allowed in the App Store app outside the US storefront, so the app has
none.

`TipJar` (StoreKit 2) loads the products when Settings opens. If they don't exist yet, or the App Store
can't be reached, the Support row isn't shown, so a build can't show an empty tip jar.

Set the tips up once in App Store Connect, under the app's **Monetization › In-App Purchases** (product IDs may only use
letters, digits, periods and underscores, so these use `tse_s_iptv`, not the bundle ID's `tse-s-iptv`):

| Product ID | Type | Reference name | Suggested price |
| --- | --- | --- | --- |
| `cloud.thesoftwareengineer.tse_s_iptv.tip.small` | Consumable | Small tip | £0.99 |
| `cloud.thesoftwareengineer.tse_s_iptv.tip.medium` | Consumable | Medium tip | £2.99 |
| `cloud.thesoftwareengineer.tse_s_iptv.tip.large` | Consumable | Large tip | £4.99 |

Each needs a display name, a description (for example "A thank-you. Unlocks nothing: every feature is
free."), a price and a review screenshot of Settings › Support TSE-S IPTV. The Paid Apps agreement, with
bank and tax details, must be active. The first In-App Purchases are submitted for review together with
an app version.

`apps/Config/TipJar.storekit` holds the same three products for local testing. Both TV schemes use it
when run from Xcode, so the tip jar works in the simulator before App Store Connect has the products.
