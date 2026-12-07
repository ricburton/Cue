# Moments sync

Saved moments (hearts) sync between the iPhone and Mac apps through one small
endpoint, `POST /v1/moments/sync`. Media never goes through it.

## Contract

- The app sends its **whole** moments state: `{schemaVersion: 1, bookmarks, deletedIDs}`
  with `Authorization: Bearer <recovery key>`. Bookmarks are
  `{id (UUID), videoIdentifier, timestamp (s), createdAt (s since 2001, Swift Date)}`.
- The server unions it with the stored state. A tombstone (`deletedIDs`) always wins
  and never expires, so a stale or offline device, or a restored old backup, cannot
  revive a deleted moment. Requests are idempotent and order-independent.
- Response `200`: the merged state plus `revision` (SHA-256 of the canonical state)
  and `backedUpAt` (ISO 8601). The app merges it into its local document
  (`MomentsSyncDocument.merge`) and clears `needsSync` once the server includes every
  local change.
- `401` unknown key, `400` invalid data, `409` two records share an ID but disagree
  (nothing is written), `413` over 4 MB. The client keeps everything locally and
  retries with backoff (5 s → 5 min), except `401`/`409`, which wait for "Sync now" or a
  new connection. The status line shows the error.
- The previous state is kept as a snapshot on every change (last 500).
- Clients sync on launch, on becoming active, one second after a local edit, when
  the network returns, and every two minutes while open (iOS: only while active).

## Resume positions (`POST /v1/progress/sync`)

Same key and server. The body is `{schemaVersion: 1, entries: {mediaKey: {position,
updatedAt}}}` with `updatedAt` in Unix seconds; the response is the merged map. The
newest `updatedAt` wins per key (a tie keeps the further position); past 5,000 keys the
oldest are dropped.

- Only `catalog:` keys are sent: catalog mixes have the same ID on every device, while
  Photos identifiers and file paths are device-local. `audio_catalog:X` and `catalog:X`
  are one mix (`MomentsMediaIdentity`), so audio and video resume from one position.
- Positions saved before this existed have no timestamp and are never sent.
- The client exchanges progress after every successful moments sync (poll, activation,
  Mac pause/close, iOS backgrounding). It is best effort: failures only log, and a
  server returning 404 is skipped for the session.
- iOS records per-mix catalog progress whenever the playback-state writer flushes
  (`PlaybackStateManager`, every 5 s), and the video player resumes a catalog mix from
  whichever is newer: that per-mix position or the single last-playback slot.

## Local copies of catalog mixes

A mix is often played from a local copy: a Photos original on the iPhone (Videos tab), or
a file the Mac shows in place of the server mix. `MomentsMediaIdentity.setAliases` maps
those local IDs to the catalog ID, and the canonical ID used for grouping and progress
goes through it (caches check `aliasGeneration`). A position saved under a local ID
before its alias was known moves to the catalog key if it is newer. New moments on a local copy are stored under the catalog ID
(`storageIdentifier`), so they sync. Moments saved earlier under a local ID keep it and
still show with the mix on that device.

- Mac (`MacServerLibrary.publish`): only same-recording matches (SHA-256, iCloud
  placeholder size + title, title + duration). Title-only guesses and the other
  audio/video release are not aliased. `MacLibrary.mix(withID: "catalog:…")` resolves to
  the local stand-in, so moments saved on the phone appear on the Mac's copy.
- iOS (`CatalogLocalVideos`): Photos originals verified by SHA-256. Matches record the
  Photos asset ID, and older receipts are backfilled on the next reconciliation.

## Moment names (`POST /v1/notes/sync`)

`{schemaVersion: 1, notes: {momentUUID: {text, updatedAt}}}`, with `updatedAt` in Unix
seconds. The newest wins per moment; a tie keeps the larger text; an empty `text` clears a
name. Names are at most 120 characters, with no control characters, and at most 10,000
entries. They live apart from the moment records on purpose: adding a field to a moment
would make older app versions post copies without it, and the server would reject those as
conflicting (409). Clients exchange names after progress; a 404 is skipped.

## Listening time (`POST /v1/listening/sync`)

`{schemaVersion: 1, devices: {deviceID: {updatedAt, days: {"yyyy-MM-dd": {mixKey: seconds}}, titles: {mixKey: title}}}}`.
Each device sends only its own log (`ListeningLog.deviceID`, a UUID kept in
UserDefaults) and keeps everyone else's from the response; Your Listening sums them. Each
device's entry is replaced whole by a newer `updatedAt`, so nothing is counted twice and
there are no conflicts. Limits: 20 devices, 0–86,400 seconds per mix per day, 512 KB.
Clients exchange it after names.

A 404 from any of the optional endpoints (progress, names, listening) is skipped for an
hour and then retried, so a running app picks up a server upgrade. A request in the first
seconds after `wrangler deploy` can still reach the old version.

The recovery key is the account: 43–128 characters of `[A-Za-z0-9_-]`. Servers store
only its SHA-256. Anyone with the key can read and add moments, so keep it private.

## Hosting

**Cloudflare Worker (production)**: `infrastructure/moments/cloudflare/worker.mjs`, deployed
as `cue-moments` (https://cue-moments.robotics-news.workers.dev). It stores
`moments/<MOMENTS_LIBRARY>/current.json`, an immutable revision per state
(`revisions/<sha256>.json`, listed at `GET /v1/moments/revisions`), and
`progress.json`, `notes.json` and `listening.json` in the private `cue-media-backup` R2 bucket. Every write is conditional
(If-Match / If-None-Match) and is re-merged when it loses a race. It has one recovery
key (`MOMENTS_TOKEN_SHA256` secret). The entry module has named exports; Wrangler
accepts them for this file, but keep new helpers as functions (an exported number
constant made workerd refuse to start in testing).

```bash
cd infrastructure/moments/cloudflare
npm install
npx wrangler deploy                      # wrangler.jsonc: name, bucket, MOMENTS_LIBRARY
npx wrangler secret put MOMENTS_TOKEN_SHA256   # only when changing the key
```

`/v1/progress/sync` was added and deployed on 29 September 2026 (version `d260cc0a`;
the previous version was `6653d1fa`). A server without it returns 404, and the apps skip
progress for that session.

**Python** (`infrastructure/moments/moments_server.py`, stdlib only): a self-host
alternative with the same contract. It supports several keys (accounts), keeps the last
500 snapshots, and has `snapshots`/`restore`. The apps require HTTPS, so either pass
`--cert/--key` or bind to loopback behind `tailscale serve`, Caddy or a Cloudflare tunnel.

```bash
python3 infrastructure/moments/moments_server.py new-key --root ~/cue-moments --endpoint https://box.tailnet.ts.net
python3 infrastructure/moments/moments_server.py serve --root ~/cue-moments --port 8787
```

### Recovering deleted moments (deployed Worker)

```bash
cd infrastructure/moments/cloudflare
node restore.mjs --connection ~/cue-moments.json                    # list revisions
node restore.mjs --connection ~/cue-moments.json --revision <sha> --dry-run
node restore.mjs --connection ~/cue-moments.json --revision <sha>
```

`--connection` is the provisioning JSON (`{"endpoint", "token"}`), chmod 600. It uses
only the Worker's API and follows the same additive rules as the Python `restore`
below.

### Recovering deleted moments (Python server)

```bash
python3 infrastructure/moments/moments_server.py snapshots --root ~/cue-moments
python3 infrastructure/moments/moments_server.py restore --root ~/cue-moments \
    --account <hash prefix> --snapshot <snapshot file>
```

`restore` only adds: every snapshot moment missing from the current state comes back,
skipping media/seconds that already have a moment. A deleted moment returns with a new
ID, because its tombstone never expires and a device holding it would delete it again.
Devices pick restored moments up on their next sync. Run it while the server is stopped,
or run it again afterwards (it is idempotent) in case a sync raced it. Worker snapshots
are its immutable revisions (`GET /v1/moments/revisions`, `GET /v1/moments/revisions/<sha>`).

## Connecting the apps

Library → moments backup row (iOS) or Cue → Moments Backup… (Mac): enter the server
address and recovery key. The connection is stored in the Keychain. Alternatively
drop the `new-key` JSON output as `CueMomentsProvisioning.json` in the app's
Application Support directory; it is imported into the Keychain and deleted. For the
Mac, pipe `new-key` into `python3 scripts/moments-provision-mac.py`.

## Verification

```bash
./scripts/verify-moments-sync.sh
```

Runs the Python tests (20) and the Worker tests (39, `node --test`). It then drives two
production `BookmarkManager`s ("phone" and "mac") through the Python server and through the
production Worker under `wrangler dev --local` (real workerd + simulated R2;
`CUE_MOMENTS_WORKERD=0` skips it).

Covered: legacy migration, convergence, offline delete vs stale copy, restored backup,
conflict rejection, relaunch, resume positions, and local-copy aliases. Not covered:
Keychain storage, live HTTPS, or the deployed Worker itself (`test/live-acceptance.mjs`
targets a separate `cue-moments-check` Worker).
