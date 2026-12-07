# Shared media and offline saving

The Library tab loads one public catalog for every installation. Tapping an audio
or video starts durable saving immediately and opens the existing player. The
player reads from that same transfer: playback, seeking, timeline frames and the
offline copy do not independently request a whole file. Audio and video catalog
entries also appear in the existing tabs and video presentations.

## Catalog and identity

`CatalogMediaItem` uses a stable publisher ID, media kind, title, optional artist
and artwork, duration, HTTPS URL, MIME type, extension, byte count and SHA-256.
`catalog:<id>` is the app's bookmark/playback identity. Content SHA-256 is the
download identity, so equivalent entries coalesce and a changed CDN URL can reuse
already received bytes. Publication instructions are in [media-hosting.md](media-hosting.md).

Video images use a separate content identity containing the SHA-256. Each image
request carries the exact catalog-item snapshot used by its player. A running
old-version view continues to decode that version, while a new version cannot
reuse its frames or GPU textures. Image tasks refresh across all presentations,
including Tiles 2, without changing bookmark IDs or restarting the shared player.

`MediaCatalogStore` atomically persists the validated catalog in Application
Support. Failed refreshes retain the last catalog. Removed entries remain
available locally. A saved version stays playable while an explicit updated copy
downloads; the store adopts the new version only after verification.

Production builds read `CueCatalogURL` from Info.plist, generated from
`CUE_CATALOG_URL` in `Config/Shared.xcconfig`. Only Debug Simulator builds permit a
localhost catalog or the `CUE_CATALOG_URL` environment override. Provider secrets
and private backup metadata are never embedded in the app or public manifest.

## Transfer and recovery

`CatalogMediaTransfer` schedules a background URLSession with a 1 MiB initial
range followed by 4 MiB ranges, at most three requests concurrently. An
AVAssetResourceLoader serves persisted bytes and prioritizes missing ranges at
the playhead. Its owning player item retains the resource loader through playback
and asynchronous thumbnail generation. Browsing the catalog alone does not start
full media downloads.

Each completed range is copied into a durable partial file and recorded in an
atomic receipt. Relaunch reconnects existing background tasks and schedules only
missing ranges. Range status, Content-Range, content length and origin ETag are
checked. Transient failures retry with backoff; waiting, saving, retryable failure
and saved states are visible in the player. Invalid responses and checksum errors
cannot become saved files. Storage capacity is checked before transfer.

When a failed catalog player is replaced during Retry, audio and both video
players retain the current position and play/pause intent. The replacement waits
for readiness and a successful seek before resuming. New seeks and heart choices
supersede earlier recovery callbacks; pending or retired-player ticks cannot
overwrite the saved position with zero. Remote controls are installed again for
the replacement player.

The complete file is SHA-256 verified off the transfer queue before an atomic
rename and saved receipt. Crash recovery also handles a rename completed before
its receipt was written. Final files live in Application Support/OfflineMedia,
excluded from cloud device backup; they are not URLCache or temporary AVPlayer
buffers. Offline playback uses the verified local file directly.

iOS controls scheduling after suspension, and user force-quit prevents automatic
relaunch. Persisted ranges survive these interruptions; app relaunch resumes.
The implementation does not promise uninterrupted background throughput. Saving
is immediate over cellular as well as Wi-Fi, stated in the Library UI.

## Existing data

Catalog entries are not written into the existing Photos import list or
security-scoped audio bookmark list. Unresolved imported references survive
ordinary saves, and the existing BookmarkManager uses stable catalog IDs. This
work does not reset or replace the user's library. Simulator probes use a separate
disposable Simulator; no physical-phone app install is part of this validation.

Saved Photos identifiers retain their existing array order even when display
sorting or thumbnail completion changes the in-memory order. Unchanged arrays
are not rewritten. New references append deterministically; unavailable
references retain their positions, and explicit removals preserve survivor order.

## Validation

Run the repository checks followed by CLI compilation:

```sh
./scripts/verify-media-catalog.sh
./scripts/verify-media-transfer.sh
./scripts/verify-video-library-persistence.sh
./scripts/verify-video-image-identity.sh
python3 scripts/verify-video-frame-cache.py
python3 scripts/verify-catalog-player-retry.py audio
python3 scripts/verify-catalog-player-retry.py expanded
python3 scripts/verify-catalog-player-retry.py detail
python3 scripts/media-check.py
python3 scripts/verify-video-experiment-designs.py
./scripts/generate.sh
./scripts/build.sh
```

The transfer harness compiles the actual Swift engine and uses a local HTTP server
and AVFoundation. It checks duplicate taps, one copy of each byte, interruption
and resume, changed source URLs, rejected range responses and ETags, checksum and
storage failures, retry, rename recovery, playback before completion, seeks and
offline relaunch. The large-file check exercises 64-bit range math for a
4,609,380,922-byte item; it is not a complete download of that file.

The rapid-retry regression deliberately delivers retired task cancellation
callbacks after Retry clears the failure. It passes with settled task IDs and
fails against a temporary build restoring the original cancellation bug. The 20
catalog checks also exercise an update persisted before relaunch and adopted
offline only after its exact new content is saved.

An ad-hoc signed iOS Simulator build is required to exercise background
URLSession; the unsigned compile alone is insufficient. On the isolated
`CueCatalogValidation` Simulator, actual production session/player factories
played a 26,297,585-byte video and a 4,321,532-byte audio file before saving finished.
The HTTP log accounted for exactly one copy of each file (eight video ranges,
two audio ranges). After the server stopped, terminated/relaunched probes played
and sought to 72 and 144 seconds respectively from verified local files.
Reports are under `artifacts/media-validation`.
The saved video frame and the real audio player were visually inspected in the
isolated Simulator. Explicit Debug probe/presentation selection suppresses an
unrelated previous tab's automatic restoration so the test has one selected
player; normal launches retain playback restoration.

The first real public audio entry, Le Youth's Sunset Set (57,761,122 bytes), was
then tested through `https://cue-media.ricburton.com/catalog.json`. Playback began
in 4.074 seconds, before the complete saved copy finished at 43.281 seconds, and
seek reached 2888.01 seconds. An independent hash of the app's saved file matched
the published SHA-256 and size. Relaunch with the catalog endpoint unavailable
used a local-file AVPlayerItem, started in 0.219 seconds and sought successfully.
The latter verifies the local playback path; the Simulator's entire network was
not disabled. The separate stopped-server fixtures above establish no-server
audio/video replay.

These fixture checks establish local app behavior, not live Cloudflare
publication, physical-device background scheduling, or a complete original-media
backup. Cloud proof uses separate full-object SHA-256 readback receipts and
immutable private snapshots in ignored local state. See the inventory and hosting
documents for current scope and recovery commands.
