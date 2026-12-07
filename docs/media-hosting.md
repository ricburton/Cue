# Cue shared catalog and recoverable media

The app reads one public `catalog.json`. It streams and saves the same progressive
file URL on the first tap. There is no custom application server carrying media.
The publisher is Python because its operational job is hashing, resumable uploads,
verification, and metadata; provider/CDN throughput determines delivery speed.

The selected deployment is **Cloudflare R2 Standard for a public catalog/audio
bucket and a separate private original-backup bucket, plus Cloudflare Stream for
prepared video MP4s**. Stream HLS is optional catalog metadata; the shared app
download path should use the MP4 for both playback and permanent saving, avoiding
parallel HLS and MP4 transfers. Existing shipped app binaries require an update.

These files are implementation and runbooks. A provider account activation, local
fixture or successful fake-provider test alone does not prove a published catalog,
completed backup, or successful device playback. Live results belong in the task
report and `docs/media-backup-results.md` when available.

## Provider choices and current costs

Verified from primary documentation on 21 September 2026:

| Service | Published rate / practical consequence |
| --- | --- |
| R2 Standard | $0.015/GB-month, $4.50/million Class A operations, $0.36/million Class B operations; no egress charge. Account free allowance: 10 GB-month, 1 million A, 10 million B. Use Standard; Infrequent Access adds retrieval fees. |
| Stream | Prepaid $5/month increments of 1,000 stored minutes. $1 per 1,000 delivered minutes. Downloading a whole MP4 counts its whole duration even if a listener only plays a few seconds. |
| Optional independent B2 backup | $6.95/TB-month, first 10 GB free, free Class A/B/C calls. Free restore egress up to three times average monthly stored bytes, then $0.01/GB. This is an alternative, not an activated dependency. |

R2 usage rounds up to billing units; free allowances are account-wide. Object
versions, artwork, temporary multipart parts, retention, taxes and external
services add to the estimate. Sources: [R2 pricing](https://developers.cloudflare.com/r2/pricing/),
[Stream pricing](https://developers.cloudflare.com/stream/pricing/),
[B2 pricing](https://www.backblaze.com/cloud-storage/pricing).

The first proposed 10 named Simulator videos total **718.42 minutes**, fitting a
1,000-minute Stream capacity tier. One complete download of all those videos costs
about **$0.718** in Stream delivery. The 10 original videos and 12 audio files total
15.751 GB; one private R2 copy costs roughly $0.236/month before allowances. These
are the measured Simulator subset, not a claim that the phone has identical files.
The reconciliation/backup report should calculate actual unique bytes including
phone-only masters and retained snapshots.

R2 custom domains expose objects directly and support Cloudflare caching;
`r2.dev` is rate limited and intended for development. Never CNAME to `r2.dev`.
Use the approved custom domain on the **public** bucket only. The backup bucket
has neither a custom domain nor public development URL.
[R2 public buckets](https://developers.cloudflare.com/r2/buckets/public-buckets/)

Whole R2 objects larger than 512 MB are not edge cached on Free/Pro/Business;
Enterprise defaults to 5 GB. A small Range request does not bypass the whole-file
limit. Direct origin ranges still work and R2 egress remains free, but latency and
read operation counts matter. Cache JSON/artwork/audio with explicit rules as
appropriate, honor their origin Cache-Control, and do not transform media. There
is no claim that an enterprise CDN upgrade is required to play large files.
[R2 cache interaction](https://developers.cloudflare.com/cache/interaction-cloudflare-products/r2/),
[Range request behavior](https://developers.cloudflare.com/cache/reference/range-requests/)

Stream accepts inputs up to 30 GB and asynchronously creates suitable encodes.
**Stream cannot return the exact uploaded original**, so it is not the original
backup. A downloadable MP4 is a derivative; enabling it adds no extra Stream
storage fee. Do not delete/recreate the derivative behind a published URL: publish
a new item version after measuring the new file instead.
[Stream FAQ](https://developers.cloudflare.com/stream/faq/),
[MP4 downloads](https://developers.cloudflare.com/stream/viewing-videos/download-videos/)

The prepared Stream MP4 stays on Stream. The current Developer Platform terms
(2 June 2026, Images and Stream clause 2) require Stream-hosted or Stream-encoded
videos to be served through Stream. No explicit R2 exception was found in the
official terms or download documentation checked on 21 September 2026. Although
some prepared files are below R2's 512 MB edge-cache limit, that technical fit
does not establish permission to move these derivatives to R2. Keep the separate
private original backup and public audio delivery in R2, and avoid repeat video
delivery by reusing the app's verified saved file. MP4 delivery is billed by the
proportion of bytes delivered; a full save counts the video's full duration.
[Developer Platform terms](https://www.cloudflare.com/service-specific-terms-developer-platform/),
[Stream delivery pricing](https://developers.cloudflare.com/stream/pricing/)

## Credentials and setup

Use a private ignored configuration copied from
`infrastructure/media/config.r2-stream.example.json`. `config.example.json` shows
the optional R2+B2 design. Configuration contains environment variable *names*,
not keys. Use bucket-scoped S3 Object Read/Write credentials; Stream API access
needs Account → Stream → Edit on the selected account. Never add credentials,
signed URLs, library exports or upload journals to Git.

```sh
python3 -m venv infrastructure/media/.venv
infrastructure/media/.venv/bin/pip install -r infrastructure/media/requirements.txt
```

`ffmpeg`/`ffprobe` are needed only to inspect media, prepare lossless faststart
layout or generate local fixtures. `boto3` is only imported by explicit provider
operations. Plan/validate/test/range-server commands need only the standard library.

After the user has approved account activation/costs:

1. Create the public delivery and private backup buckets in R2 Standard. Keep
   originals private. Do not replace any existing unrelated domain or DNS record.
2. Attach the selected domain through R2 Settings → Custom Domains on the public
   bucket and wait for DNS/TLS activation. No Worker or paid application server is
   needed. Confirm the host is unused before attaching it.
3. Apply `infrastructure/media/r2-cors.json` using S3 `put_bucket_cors` on the
   public bucket if browser clients are needed. Native URLSession does not require
   CORS. Enable GET/HEAD only; never public writes.
4. Configure a Cache Rule for this exact host: eligible cache for `/media/*`,
   `/artwork/*`, `/catalogs/*`; respect origin TTL. Leave `/catalog.json` bypassed
   or honor `no-cache, max-age=0, must-revalidate`. Avoid a site-wide TTL override.
   `media/*` and immutable snapshots use one-year immutable/no-transform headers.
5. For a stronger backup boundary, use a separate account/provider. The selected
   private R2 bucket is independently addressable from the public bucket, with
   immutable hash keys and no deletion command, but **shares account/provider
   compromise or outage risk**. Keep local masters. Optional B2 can use different
   credentials and bucket default Object Lock retention; choose retention before
   enabling it because it changes deletability and storage costs.

[R2 CORS](https://developers.cloudflare.com/r2/buckets/cors/),
[B2 Object Lock](https://www.backblaze.com/docs/cloud-storage-object-lock)

## Private originals and library metadata

Create an explicit selection JSON; nothing scans the user's home or Photos library:

```json
{
  "items": [
    {"id": "existing-cue-stable-id", "kind": "video", "title": "Selected mix",
     "path": "/absolute/path/to/original.public.mpeg-4",
     "fileExtension": "mp4", "mimeType": "video/mp4"}
  ],
  "metadata": [
    {"name": "cue-library-and-bookmarks", "path": "/private/path/to/sanitized-library.json"}
  ]
}
```

Only unusual source filenames need the canonical extension/MIME override. It does
not rename, remux or change the original. Exact original filenames remain in the
private snapshot. Metadata should include the item IDs/titles, import references,
bookmark timestamps/names and relationships needed to reconstruct Cue's library,
but omit credentials, security-scoped bookmark blobs, OAuth tokens, and unrelated
preferences. Metadata snapshots are private and never referenced from public JSON.

```sh
python3 scripts/media-catalog.py backup-plan /private/selection.json --output /private/originals-plan.json
infrastructure/media/.venv/bin/python scripts/media-catalog.py backup /private/originals-plan.json --config /private/config.json --state .media-state/uploads
```

Planning hashes exact bytes and returns the selected count/bytes and storage
estimate. Backing up uploads immutable `originals/<sha256>.<ext>` and optional
`metadata/<sha256>.<ext>`, then fully reads them back and checks SHA-256 and length.
Only after verification does it save `backups/<version>.json`. The remote recovery
descriptor omits local absolute paths and all credentials.

Deduplication is by content hash, not filename. New metadata does not retransmit
identical media. A locally saved full-readback receipt is reused only when a fresh
HEAD has matching size, metadata SHA, ETag and provider version ID. `--force-verify`
performs a complete fresh audit. An object that conflicts at an immutable key is
an error, never silently overwritten.

Uploads use four parallel 64 MiB parts (larger parts for extremely large objects),
bounded memory, per-part MD5 transport checks, retries and atomic journals. Restart
the same command after interruption: server ListParts is reconciled against the
journal and only missing/unconfirmed parts are resent. The original's inode,
size, mtime, ctime and full hash protect against mixing changed source bytes.
Expired multipart sessions are restarted; R2's default expiry is seven days.
Do not edit a source during upload. A source-identity mismatch fails explicitly;
investigate and abort that specific upload through the provider before clearing
its journal. The CLI never performs a broad delete or garbage collection.
[R2 upload/multipart semantics](https://developers.cloudflare.com/r2/objects/upload-objects/)

For a cloud folder larger than available disk, use the incremental private runner.
Its selection has the same `items`/sanitized `metadata` shape above. Add
`"expectedByteSize": 7495288369` to pin the observed logical size and
`"provider": "icloud"` (or `"dropbox"`/`"local"`) per source. MKV originals are
accepted here and by `backup-plan`; public catalog planning still rejects MKV.
Every source needs its own stable ID even when multiple paths contain identical
bytes. Hashes deduplicate storage while the recovery snapshot retains each ID.

```sh
infrastructure/media/.venv/bin/python scripts/media-private-incremental.py \
  --selection /private/cloud-originals-selection.json \
  --base-plan /private/existing-originals-plan.json \
  --base-plan /private/recovered-phone-originals-plan.json \
  --config /private/config.json --env-file /private/cloudflare-cue.env \
  --store-state build/backup/upload-state \
  --state .media-state/cloud-incremental --reserve-gib 20 \
  --transient-margin-gib 4 \
  --pause-request-file .media-state/cloud-incremental/pause-requested
```

Use the same selection and state on restart. A different selection, merged base,
or store requires a separate run directory. Base plans may be repeated: their
local media and metadata files are never opened; their existing private objects
are verified through fresh HEAD checks and full-readback receipts. Missing or
changed base objects prevent completion. Coordinate existing upload processes
before starting: this command takes the shared Store directory's nonblocking
publisher lock as well as its own journal lock. Credential files must be regular
files owned by the current user with no group/world access; symlinks are refused,
and only configured `CUE_` backup credentials are loaded.

The runner handles one source at a time. Before opening a dataless placeholder,
it requires its full logical size plus the free-space reserve and configured
transient margin on that volume. The margin defaults to zero for compatibility;
the command above explicitly reserves another 4 GiB at each source admission.
Resident source bytes already reduce actual free space and are not charged again.
Once hydration is admitted, its full logical size and admission margin are not
charged again on each read; the reserve remains the floor throughout hydration.
It records the initial dataless state, reads the source synchronously, hashes the
original, resumes any multipart upload, verifies the remote bytes, and publishes
that source's immutable private recovery snapshot. Disk availability is checked
again while hydrating and between sources; unrelated concurrent disk use can
still change available space. `result.json` reports `needs-space` with exit code 2
before proceeding when the reserve cannot be maintained. Failed hydration stays
on the same source after restart. Verified sources resume from their remote
objects without re-opening local content. The merged `aggregate-snapshot.json`
appears only after all selected sources and every base object verify; per-source
recovery snapshots remain usable after partial completion.

Create the configured pause-request file to stop at a verified source boundary.
An in-progress source finishes remote SHA verification, its immutable snapshot,
and eligible cache handling before the pause takes effect. An existing request
prevents new source work at startup. The request is never removed automatically;
remove it deliberately before resuming the same selection and state. `paused`
returns exit code 3 and is not an upload failure or completed aggregate.

For a deterministic bounded run, add `--max-new-sources 1`. Already completed
units do not consume the allowance or re-upload their media. The next new source
finishes verification and snapshot/cache handling before the runner pauses ahead
of another pending source. If the whole selection is finished, the aggregate can
complete; a pause-request file still takes precedence before aggregate work.

These controls do not guarantee enough disk for the entire queue. iCloud may
retain CloudKit staging or cloned cache entries after an original becomes
online-only. Zero allocated bytes on the source does not establish reclaimed
physical space. Use measured free space for each admission, allow transient
headroom, and never add projected eviction savings or remove service-owned
caches. A bounded run's headroom covers only its admitted source and the stated
margin, not unbounded provider staging or unrelated volume growth.

Source deletion and cache cleanup are disabled by default. After independently
validating the macOS helper, an operator can add
`--icloud-cache-helper /absolute/path/to/media-icloud-cache`. This invokes its
supported online-only restoration action solely for entries marked
`provider: icloud` that this runner observed as dataless before hydration, and
only after the original and its private recovery snapshot are verified. The
helper receives the saved initial state, post-hash size/inode/mtime/SHA identity,
and current Store receipt. It never runs for Dropbox or initially local files.
The runner never unlinks user source files. Without the optional helper, free
space must be reclaimed separately before resuming a `needs-space` run.

## Stream ingest and prepare

Use the subset of explicitly approved public video mixes. Unknown phone videos
stay private. Ingestion verifies the chosen private original before signing a
one-hour R2 GET URL; that URL is sent to Stream but never printed or saved.

```sh
infrastructure/media/.venv/bin/python scripts/media-stream.py --config /private/config.json --state .media-state/stream ingest /private/selected-originals-plan.json --public
infrastructure/media/.venv/bin/python scripts/media-stream.py --config /private/config.json status VIDEO_UID
infrastructure/media/.venv/bin/python scripts/media-stream.py --config /private/config.json enable-download VIDEO_UID
infrastructure/media/.venv/bin/python scripts/media-stream.py --config /private/config.json status VIDEO_UID
infrastructure/media/.venv/bin/python scripts/media-stream.py --config /private/config.json prepare VIDEO_UID --originals-plan /private/selected-originals-plan.json --output .media-state/prepared
```

Without `--public`, ingestion requires signed viewing URLs by default. Only use
`publish-access VIDEO_UID` for an approved catalog item. Encoding and download-file
generation are asynchronous; use bounded status checks until both are ready.
The ingest journal plus original SHA in Stream metadata prevents accidental
duplicate billable assets, including reconciliation after an uncertain response.
An ambiguous creation does not blindly retry.

For a reviewed fixed selection, `scripts/media-delivery-run.py` can watch completed
original verification receipts, ingest only those approved videos, prepare Stream
downloads, copy verified audio and publish atomic catalog updates. It takes an
explicit original plan and matching selection, private env/config file paths,
backup receipt directory and its own state directory. `--once` does one bounded
pass; the default waits 30 seconds between passes and resumes from saved state.
It never uploads missing masters or includes files outside that selection. Its
`result.json` reports the actual published count and marks complete only after all
selected items pass public byte-range checks.

Use `--audio-only` when Stream access is unavailable. This mode never constructs
or probes the Stream API; it publishes only audio with completed private backup
verification receipts. Existing published video entries remain in the catalog.
The completion count still covers the entire approved selection, so audio alone
cannot mark a mixed audio/video catalog complete. Resume without `--audio-only`
using the same state directory when Stream credentials are available.

`prepare` downloads the ready MP4 once to local staging, hashes it, pins its ETag
and byte size, and emits selection-ready metadata. Pass `--originals-plan` to
reference the already verified master: publication will not store a duplicate
encoded MP4 in R2. Preparation's local transfer can restart after interruption;
the app's durable range downloader and original uploads have their own resumable
paths. Temporary staging can be removed after successful publication/verification.
Both `prepare` and the delivery runner retain 20 GiB of free disk space by default
(`--reserve-gib` overrides it). Before downloading, the staging volume must have
the entire MP4's declared byte size plus that reserve available. Preparation
rechecks the remaining size after each network read, before every 4 MiB write,
and checks the reserve again after flushing. Concurrent jobs can race any space
check; these guards stop at the next check and remove only generated partial
staging, without emitting a verification receipt or modifying user originals.
An interrupted download restarts at byte zero with a fresh ETag check. An already
verified prepared file remains reusable without new disk allocation. The delivery
watcher waits when space is insufficient and can still publish other ready items;
it never marks the blocked video ready or drops earlier catalog entries. Prepared
MP4s accumulate until removed after successful publication and verification, so
the default reserve also prevents that accumulation from filling the volume.
[Upload by link](https://developers.cloudflare.com/stream/uploading-videos/upload-via-link/)

## Public catalog publication

Select audio files and prepared video metadata using `selection.example.json`.
For each Stream video copy the prepared entry (path, deliveryURL, deliveryETag,
streamUID, streamHLSURL, originalBackup, originalBackupVersion) into the selection.
IDs persist across metadata/encoding changes. Supply artist and optional artwork
when known; do not invent artist metadata. A new file version uses its full SHA.

```sh
python3 scripts/media-catalog.py plan /private/public-selection.json --public-base-url https://cue-media.ricburton.com --output .media-state/public-plan.json
infrastructure/media/.venv/bin/python scripts/media-catalog.py publish .media-state/public-plan.json --config /private/config.json --state .media-state/public-uploads
python3 scripts/media-catalog.py check-public .media-state/catalog.json
```

The planner probes duration and streams, rejects unsupported formats, and checks
progressive MP4/MOV/M4A layout. Original R2 delivery can be used without Stream:
preserve a file already suited to streaming or make a **lossless** faststart remux
to a new file with `media-catalog.py faststart INPUT.mp4 OUTPUT.mp4`. This moves the
`moov` atom before `mdat`; no transcoding occurs and input files are not overwritten.
Planning does not automatically convert every file or upload an unapproved source.

Publication verifies original backup references for Stream derivatives and both
copies for directly delivered files. It snapshots the recovery descriptor and
versioned catalog before conditionally promoting `catalog.json`; a competing
publisher changing the live ETag causes a conflict instead of a lost update.
Files are content addressed and never overwritten. Previous manifests remain
available for rollback/recovery. A catalog version hashes its stable metadata.

For audio whose exact original already exists in the private R2 bucket, pass its
`originalBackup` and `originalBackupVersion` in the selection. Publication uses
server-side CopyObject to the public bucket, pins the verified source ETag, strips
private metadata, sets public MIME/cache metadata and reads the new copy back for
verification. The laptop does not upload those bytes a second time. The private
original also remains the recovery copy, avoiding a third redundant object.

The schema is `infrastructure/media/catalog.schema.json`; the Python validator
also checks stable IDs, duplicate IDs, finite durations, exact sizes/checksums,
safe extensions and HTTPS URLs without credentials or expiring query tokens.
`check-public` requires exact 206/Content-Range/Content-Length responses at the
beginning and end of each media item through its actual public delivery URL.
It does not substitute for a full SHA check or an app playback test.

## Restore drill

```sh
infrastructure/media/.venv/bin/python scripts/media-catalog.py restore BACKUP_VERSION --originals --config /private/config.json --state .media-state/restore --output /new/empty/recovery-directory
```

This reads the private snapshot, recovers originals and library metadata, verifies
every SHA/length, fsyncs and atomically renames completed files. Different existing
files are never overwritten. Failure leaves no falsely completed final file.
Keep recovery output outside any live app library; explicitly map restored IDs and
bookmarks during a deliberate app restore instead of overwriting imports.

R2-hosted catalog snapshots can also be recovered by omitting `--originals`; they
produce a republishable plan. Stream-backed catalog recovery points to its original
backup version instead: restore the exact masters and reingest/re-prepare if the
Stream derivative is unavailable. Recreated derivatives get new URLs/checksums;
keep item IDs stable. Stream storage is not a byte-identical master backup.

## Local proof

```sh
python3 scripts/media-check.py
python3 scripts/media-fixture.py --output build/cue-media/fixture --port 8765
python3 scripts/media-serve.py build/cue-media/fixture --port 8765
python3 scripts/media-catalog.py check-public build/cue-media/fixture/catalog.json --allow-local-http
```

Fixtures are generated, silent and visibly synthetic. The range server binds only
loopback, rejects traversal/directory listing/symlinks outside its root, and serves
GET/HEAD with 200/206/304/416 behavior. It is not a production server. The suite
covers catalog validation, identity/version stability, resumed/expired uploads,
source mutation, corruption, deduplication, atomic publication, exact original
restore, server-side audio copy with private metadata removal, and Stream preparation
without redundant R2 derivative storage. Provider
credentials are not needed, and no paid resources are created by tests.
