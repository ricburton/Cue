# Cue agent workflow

Cue is generated and built entirely from the command line. Xcode.app must be installed, but do not open it or hand-edit `Cue.xcodeproj`.

## One-time setup

```bash
brew install xcodegen
cp Local.xcconfig.example Local.xcconfig
# Set BUNDLE_PREFIX and DEVELOPMENT_TEAM in Local.xcconfig.
```

The Apple Development certificate and private key must be in the login keychain. Keep signing keys, provisioning profiles, and passwords out of the repository.

## Project and build commands

```bash
./scripts/generate.sh       # regenerate Cue.xcodeproj after project.yml or file changes
./scripts/build.sh          # fast unsigned iOS Simulator compile
./scripts/build.sh --signed # Xcode ad-hoc signed Simulator app for live checks
./scripts/deploy-ios.sh     # sign and install on the sole connected iPhone
./scripts/deploy-ios.sh ID  # sign and install on a specific connected iPhone
./scripts/build-mac.sh      # ad-hoc signed macOS app (add --run to launch it)
./scripts/release.sh        # archive Release and upload it to TestFlight (see docs/testflight.md)
```

`Cue.xcodeproj` is generated output and ignored by Git. Make target, configuration, source, entitlement, or signing changes in `project.yml` and `Config/Shared.xcconfig`, then regenerate.

The unsigned simulator build is only a fast compile check. Use `--signed` for
live Simulator acceptance so Xcode generates and embeds Simulator entitlements;
post-build manual bundle signing is not equivalent. Device deployment uses the Apple Development identity and automatic provisioning. `scripts/release.sh` uses the Release bundle ID, archives with distribution signing, and uploads through `xcodebuild -exportArchive`.

There is currently no Swift Package Manager test target, so `swift test` does not apply. If tests are added, expose their command here and run them with every relevant change.

## Shared media checks

For Mac transport or seeking changes, run `python3 scripts/verify-mac-player.py`
and `./scripts/build-mac.sh`. The transport fixture checks production methods
with controlled seek callbacks; also check play/pause, six-minute skips and
continuous video playback in the installed Mac app.

For Mac headphone routing changes, run `./scripts/verify-mac-headphone-audio.sh`
and `./scripts/build-mac.sh`. The policy test checks reconnects, opt-out/quit
restoration and preservation of dedicated microphones without changing system
audio. Check actual input/output selection in the installed sandboxed app too.

Run `./scripts/verify-media-catalog.sh`, `./scripts/verify-media-transfer.sh`, and
`python3 scripts/media-check.py` for catalog/transfer/publishing changes, then
`./scripts/build.sh`. Transfer checks run real HTTP and AVFoundation on macOS;
they do not prove physical iOS background scheduling or live cloud publication.

For saved-media inventory readiness changes, also run
`./scripts/verify-media-inventory.sh`. It checks empty inventory, recovery after
atomic rename, failed checksum recovery, and main-actor readiness delivery using
the production transfer core and temporary files. Readiness must follow inventory
and initial verification results and fire only once; no live media or app is used.

For video image-source changes, also run `./scripts/verify-video-image-identity.sh`
and `python3 scripts/verify-video-frame-cache.py`. These check content identity
and the production cache actor with a stub decoder; actual image rendering and
touch interaction still require app review.

For catalog player recovery changes, run
`python3 scripts/verify-catalog-player-retry.py audio`, then repeat with
`expanded` and `detail`. These execute production recovery methods with
deterministic callbacks; they do not verify real lock-screen controls.

For playback restoration changes, run `python3 scripts/verify-playback-restoration.py`.
This executes production video restore methods with deterministic callback ordering;
ordinary launch and deep-link interaction still require app review.

For saved-video library changes, run `./scripts/verify-video-library-persistence.sh`
to check exact identifier order and retention of unavailable Photos references.

For Tiles 2 thumbnail recovery changes, run
`python3 scripts/verify-video-roll-recovery.py`. The fixture executes production
controller methods with a stub decoder and view; live rendering remains separate.

For video loading state changes, run `python3 scripts/verify-video-loading-state.py`.
It checks actual player readiness, visible errors and stale-item isolation using
the production state transition. Tiles image loading must wait for readiness;
verify frames, playback, and tile seeking in the running app as well.

For video dismissal changes, run `python3 scripts/verify-video-dismissal.py`.
It executes the production gesture and dismissal methods to check retained player
frames, cancellation and single dismissal. The native slide still needs visible
Simulator or device review.

For shared-library startup or status changes, run `./scripts/verify-catalog-library.sh`
and `python3 scripts/verify-catalog-launch.py`. These exercise presentation states
and launch intent ordering; ordinary launch and playback still require app review.
For catalog artwork changes, run `./scripts/test-catalog-artwork.sh` to verify
bounded caching, offline reuse, concurrency and corrupt-image recovery without
touching saved media. Then run `./scripts/build.sh --signed` for Simulator checks.

For existing-video reuse changes, run `./scripts/verify-local-video-copy.sh` and
`./scripts/verify-media-transfer.sh`. These check exact file identity, cache
invalidation, no media copies, and suspension/resumption of redundant transfers.
Photos authorization and real device availability still require app review.

For automatic local/cloud selection, also run
`python3 scripts/verify-automatic-video-selection.py`. Both production player
entry points must await local discovery, ignore canceled selections, preserve
retry readiness, and open verified local files directly. Browsing never starts
a new media download; a playback selection does.

For private backup queue controls (pause boundaries, source admission and resume),
run `python3 scripts/media-check.py`. These tests use synthetic files, fake cloud
storage and controlled free-space readings; they do not hydrate real sources or
prove live cloud completion. Keep production backup processes stopped when
changing their runner or supervisor.

For Mac YouTube or SoundCloud import changes, including playlists, run `python3 scripts/media-check.py` and
`./scripts/build-mac.sh`. The import tests use synthetic downloader output and
fake private storage; live provider availability, native app interaction, and
verified Cue server backup require separate checks. Update the installed helper
with `scripts/install-youtube-helper.py`, which stops only its own LaunchAgent
before replacing code. Never reuse the historical backup queue's selections or
resume its supervisors as part of an import.

For moments sync changes (`Cue/MomentsSync*.swift`, `BookmarkManager`, or
`infrastructure/moments`), run `./scripts/verify-moments-sync.sh`. It runs the
Python and Cloudflare Worker server tests, then drives two production
`BookmarkManager`s against the Python server and the production Worker (under
`wrangler dev --local`) on loopback. Deploy Worker changes with `npx wrangler deploy` from
`infrastructure/moments/cloudflare`. See `docs/moments-sync.md`.

For listening stats changes (`ListeningLog`, or any player's time reporting), run
`./scripts/verify-listening-log.sh`: normal playback counts, while seeks, scrubbing and
paused ticks don't; catalog IDs merge; totals persist.

For moment clip sharing (`MomentClip`), run `./scripts/verify-moment-clip.sh`.
For tracklist import (`TracklistImport`), run `./scripts/verify-tracklist-import.sh`.

For Sound Check changes (`SoundCheck`, or any player's volume), run
`./scripts/verify-sound-check.sh` (measurement against tones of known level, no boost,
9 dB cap). In the Simulator, `CUE_SILENT=1` mutes playback without touching `volume`;
read measurements with `xcrun simctl spawn <device> log show --info --predicate
'subsystem == "Cue" AND category == "SoundCheck"'`.

For background playback / mini player changes (`NowPlayingSession`, `AudioPlayerView`
handoff, `MiniPlayerView`), run the three `verify-catalog-player-retry.py` modes and check
in the Simulator with `CUE_MEDIA_PRESENT=<id> CUE_MEDIA_PRESENT_CLOSE_AFTER=8
CUE_MINIPLAYER_REOPEN_AFTER=20` (see CLAUDE.md).

For Spotify integration changes, run `./scripts/verify-spotify.sh`, `./scripts/build.sh --signed`, and `./scripts/build-mac.sh`. Callback, response and stub SDK-adapter fixtures do not prove Spotify authorization or audio. Verify actual local SDK play/pause/seek/queue in the installed app; iPhone WebKit initialization is separate from account-authorized audio and background playback. See `docs/spotify.md`; tokens belong only in Keychain.

For Mac local music backup changes, run `./scripts/verify-mac-music-backup.sh`
and `./scripts/build-mac.sh`. The copy tests check SHA-256 verification, immutable
APFS copies, duplicate content, changed/deleted originals, corruption repair,
free-space checks, and partial-file cleanup. Check the running app's Backup
section and `MusicBackup/status.json` separately for live download progress;
passing tests never means the real library has finished backing up.

For Cue Server catalog changes, run `python3 scripts/verify-cue-video-catalog.py` against the deployed services and the server checks in `docs/cue-server.md`. Run `./scripts/verify-catalog-video-ui.sh SIMULATOR_UDID` to check every published video button in the native Videos tab.
