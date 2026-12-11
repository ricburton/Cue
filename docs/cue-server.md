# Cue Server

The iOS and macOS clients request `/cue/catalog.json` at the native music service configured in `Config/Shared.xcconfig`. They send `X-Cue-Client` with the value `ios` or `macos`. No pairing or prior library is required. The header selects the app catalog. Anyone can send it, and anyone with a copied media link can read that file. The service grants no upload or private backup access through these links.

On iPhone choose **Music → Video mixes**. On Mac open **Videos** with **Any length**. The original identifier stays stable across verified compatibility renditions. New Photos videos, private backups and local imports are excluded from the shared selection until the owner publishes them. The [web jukebox](https://cuemix.app/) and its public video page retain a separate selection.

## Work on the server

The `server/` directory is a pinned Git submodule from the private Cue Server repository. The native apps build without checking out the submodule. Contributors with access to the server can run the following commands from the Cue checkout.

```sh
git submodule update --init server
cd server
npm ci
npm run check
npm test
npm run dev
```

The native music Worker is in `server/music-server/`. Its README describes deployment, tests, publication and the separation between shared and private routes. No signing or storage credentials belong in the app repository.

The public Worker is `cue-website` and the private Worker is `cue-library`. In a deployment account with access to those Workers, use the pinned Wrangler commands with existing production variables preserved.

```sh
npm run deploy -- --keep-vars
npm run deploy:library -- --keep-vars
```

Commit server changes in the private repository, then commit the updated `server` revision in Cue. Keep account secrets, private media and operational receipts out of the public repository.

## Verify a release

Run `python3 scripts/verify-native-music.py` to compare both native catalogs and check playback ranges. Use `--all` for every published media file.

To verify the web selection, run `python3 scripts/verify-cue-video-catalog.py` to compare each published video ID, SHA-256, size and playback URL across the two web catalogs and the origin. For stronger delivery checks, save the public catalog to a temporary file and run `python3 scripts/media-catalog.py check-public PATH` to verify the first and last byte ranges of every published item.

The [public health endpoint](https://cuemix.app/health) reports catalog totals and probes one audio and one video file. The [private health endpoint](https://cue-library.robotics-news.workers.dev/health) reports session and provider configuration. An unavailable provider connection does not affect published videos.
