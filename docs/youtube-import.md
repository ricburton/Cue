# YouTube and SoundCloud downloads on Mac

Cue for Mac accepts YouTube video and playlist URLs, and SoundCloud track and
playlist URLs. It saves YouTube videos under `~/Movies/Cue YouTube` and SoundCloud audio under
`~/Music/Cue SoundCloud`, then backs up the saved file to the configured private
Cue backup store. The downloader runs in a separate per-user helper so its work can
continue while Cue is closed. It restarts at login; the Mac must be awake and
online for downloading and backup to progress.

“Raw video” here means the best available Mac-compatible YouTube H.264 video and
AAC audio streams, joined into MP4 without re-encoding. It is the downloaded
YouTube rendition, not the creator's original upload master or necessarily the
highest-resolution codec YouTube offers. The local MP4 and private backup contain
the same saved bytes. SoundCloud downloads prefer a public downloadable original
when its format is supported, otherwise the best available compatible full audio
stream. They are not re-encoded; an HLS container may be joined or remuxed by
copying its audio stream. A stream rendition is not the creator's original upload.
The saved audio file's bytes are backed up unchanged.

Single links import the selected video or track; playlist links create a group
of individual imports. Profile downloads, livestream recording, browser cookies,
login-gated downloads, SoundCloud private
token links, and preview-only tracks are not supported. SoundCloud's standard
`on.soundcloud.com` and `soundcloud.app.goo.gl` short links are accepted when they
resolve to a supported track or playlist. An unavailable or restricted item produces an error
instead of importing browser credentials.

## Download from a link

1. Choose **File > Download from Link…** (`⌘⇧U`), the same action in **Add**,
   or **Download from Link…** in the Sources sidebar.
2. Paste a YouTube or SoundCloud single-item or playlist URL, or click **Paste**.
3. Click **Download & Back Up**. The job shows its download and backup status.
4. Use **Play** or **Show in Finder** once the local file is ready. **Retry
   Download** and **Retry Backup** address their respective failure states;
   **Cancel** stops a pending job.

**Done** closes the window while the helper continues working. Imported videos
appear in **YouTube** and tracks in **SoundCloud**, including items that would
otherwise be excluded by the library's music or 30-minute filters. SoundCloud
tracks also appear in **Audio** and **All**. **YouTube Folder** and **SoundCloud
Folder** open the corresponding download locations.

## Playlists

Supported links include:

- YouTube's `/playlist?list=…` links, and `/watch?v=…&list=…` or `youtu.be/…?list=…`
  links that specify a playlist. Remove the `list` parameter to request only that video.
- SoundCloud's `/artist/sets/playlist` links, including its standard short share
  links when they resolve to a public playlist.

Playlist imports keep the source order and show the individual video or track
jobs inside a group. Each item is saved locally and privately backed up as its
own file; a playlist is not combined into one media file. Local readiness and
verified backup progress remain separate for every item.

The group shows **X of Y backed up**, failure and unavailable counts, and a
complete or partial status. Expand it to see its available items in order;
repeated source entries can refer to the same shared download. Unavailable
entries are represented by the count rather than playable child rows.

The limit is **500 playlist entries**. A playlist above the limit fails as a
whole before its children are queued; Cue does not quietly download only the
first 500. This limit includes unavailable entries and repeated items in the
source playlist. If fetching the listing fails, its new children are not queued.
Entries omitted by the source but included in its reported total count are
counted as unavailable, so the result remains partial.
Groups and unique items also share the existing 1,000-job history limit. If a
playlist cannot fit, expansion fails without adding only some of its children.

Unavailable, private, deleted, unsupported, or preview-only items prevent the
group from being presented as fully complete. Other available items can still
finish, and the group shows that its result is partial. An item being saved on
this Mac does not count as a successful backup until its exact bytes have been
verified in the private backup store.

Items already in the queue are shared with the playlist instead of downloaded
again. A saved item whose backup failed keeps its local file when retried.
**Retry Playlist** retries failed or cancelled children; when unavailable entries
remain, it also tries to expand the playlist again. **Cancel Playlist** retains
completed files and backup receipts. An item still requested independently or by
another active playlist keeps running.

Pasting a completed playlist again refreshes its membership in the same group,
reuses existing downloads and backup receipts, rechecks saved files and their
backups, and queues newly added items.
Pasting an already-active playlist returns its current group instead of
starting another copy.

## Install the helper

Run the installer from this checkout as the signed-in Mac user, without `sudo`.
Use the exact `CFBundleIdentifier` of the Cue Mac app you run. Debug and Release
apps may have different identifiers; the helper's connection file must be in the
running app's own sandbox container.

The Mac needs Python 3.10 or later, ffmpeg with ffprobe, and either Deno 2.3 or
later or Node 22 or later. The installer detects the JavaScript runtime and saves
its absolute path. `ffmpeg` is preferred at `/opt/homebrew/bin/ffmpeg`, with a
`PATH` fallback. The installed Python 3.14 interpreter is suitable.

```sh
python3 scripts/install-youtube-helper.py \
  --bundle-id YOUR.CUE.MAC.BUNDLE.ID \
  --backup-config /absolute/private/path/config.json \
  --backup-env /absolute/private/path/cloudflare-cue.env \
  --backup-state /absolute/private/path/upload-state
```

`--backup-config` is the existing Cue provider JSON with a `backup` store and
`accessKeyEnv`/`secretKeyEnv` variable names beginning with `CUE_`. It contains
provider settings, not credential values. `--backup-env` must be an existing
regular file owned by this user with no group/world access (`chmod 600`); symlinks
are refused. The installer stores only these files' paths, leaving their contents
in place. See [the existing private-backup setup](media-hosting.md#private-originals-and-library-metadata).

Point `--backup-state` at the existing backup Store receipt directory to share
its publisher lock and verified-object receipts with the other Cue backup
tools. It must already exist. Omit it only when a separate Store state is
intentional. The installer does not start, stop, edit, or resume other backup
supervisors.

The installer creates a dedicated `.venv`, installs the pinned backup SDK from
`infrastructure/media/requirements.txt` plus `yt-dlp[default]` and `certifi`, and
copies the helper, catalog and incremental modules into a stable support folder.
It uses neither a worktree's virtual environment nor a globally installed
yt-dlp at runtime. Installed package versions are recorded in
`dependency-versions.json` inside the private support folder.

For an install without starting the service, add `--install-no-start`. It leaves
this helper stopped, including when upgrading an existing installation. To
select a Python interpreter explicitly, add `--python /absolute/path/python3`.
A first install with no backup arguments runs in download-only mode. Verified files
and playlists show **Saved on This Mac**. After setting up a backup store, click
**Back Up to Cue** to back up the existing local files. On
reinstall, omitting backup arguments preserves the existing backup configuration
and receipts. To replace the backup settings, pass both backup arguments explicitly.

The required dependency group includes yt-dlp's YouTube challenge scripts.
JavaScript runtime requirements and yt-dlp package updates follow the
[upstream installation documentation](https://github.com/yt-dlp/yt-dlp#installation)
and [YouTube JavaScript support guide](https://github.com/yt-dlp/yt-dlp/wiki/EJS).
Re-run the installer to update the helper and yt-dlp together when source-site
changes break extraction. Updating stops this helper first; finish active work before an
intentional update. Existing downloads and job state are retained.

## Service and storage

The installer filename, service label, support folder and connection-file path
retain their original YouTube names for compatibility. Both sources use this
same helper and job store; adding SoundCloud does not migrate or erase existing
YouTube downloads, jobs, or backup receipts.

| Location | Contents |
| --- | --- |
| `~/Library/Application Support/Cue YouTube/` | Private config, copied helper code, `.venv`, job state and logs |
| `~/Movies/Cue YouTube/` | Downloaded MP4 files |
| `~/Music/Cue SoundCloud/` | Downloaded SoundCloud audio files |
| `~/Library/LaunchAgents/com.cue.youtube-import.plist` | Current-user launchd service |
| `~/Library/Containers/<bundle-id>/Data/Library/Application Support/CueYouTube/connection.json` | Current loopback port and authentication token |

The helper listens only on `127.0.0.1` with an ephemeral port. It writes the
connection file with owner-only permissions; Cue reads it from its own sandbox.
The token is generated by the helper and is not copied into the app bundle or
repository. Do not print or share `connection.json`, the credential file, or
private provider configuration while troubleshooting.

The support configuration contains local paths only:

- `stateDirectory`, `downloadDirectory` and `connectionFile` retain the existing YouTube installation paths.
- `soundCloudDownloadDirectory` identifies the separate SoundCloud audio folder.
- `backupConfig` and `backupEnvFile` reference the existing private backup settings.
- `backupStateDirectory`, when supplied, shares the existing Store lock and receipts.
- `ffmpegPath` and `jsRuntimePath` identify installed executables.

The local file is retained if backup fails. A successful local download and a
verified private backup are separate states. The private backup stores each saved
media file by content hash and verifies its bytes through Cue's backup pipeline.
This does not publish the media to the public catalog or create a Stream encode.

Check whether the service is loaded without exposing connection credentials:

```sh
launchctl print "gui/$(id -u)/com.cue.youtube-import"
```

After an installation with `--install-no-start`, start it with:

```sh
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.cue.youtube-import.plist"
launchctl kickstart "gui/$(id -u)/com.cue.youtube-import"
```

## Remove the service while keeping downloaded media

The following removes only the login service and its registration. It keeps
downloaded videos and audio, job state, dependency environment, logs and backup settings:

```sh
launchctl bootout "gui/$(id -u)/com.cue.youtube-import"
rm "$HOME/Library/LaunchAgents/com.cue.youtube-import.plist"
```

If `bootout` reports that the service does not exist, it is already stopped.
Close the importer in Cue after removing its helper. Re-running the installer
restores the service using the saved state.

## Verification

Run the focused fixture tests and existing media checks from the checkout:

```sh
PYTHONPATH=infrastructure/media python3 -m unittest discover -s infrastructure/media/tests -p 'test_*_import.py'
python3 scripts/media-check.py
./scripts/verify-media-catalog.sh
./scripts/verify-media-transfer.sh
./scripts/build.sh
./scripts/build-mac.sh
```

Fixtures use temporary files and fake download/provider operations. Passing
them proves local validation and state transitions, not current YouTube or SoundCloud access,
a real download, playback, or cloud completion. Live acceptance requires pasting
an available URL from each supported source in the Mac app, confirming that its
saved media file exists and plays, observing backup completion, and independently
verifying the corresponding private remote object. Report each of these separately.
