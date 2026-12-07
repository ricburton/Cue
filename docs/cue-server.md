# Cue Server

The native iPhone, iPad and Mac apps and the [CueMix jukebox](https://cuemix.app/) use the same published catalog. The [private library](https://cue-library.robotics-news.workers.dev/) lists those videos alongside its separate account tools. A link from the private library opens the selected video in CueMix. Browsing this list never imports a video or starts playback.

On iPhone and iPad, open **Videos** or choose **Video** in **Library**. On Mac, open **Videos** and choose **Any length** in the toolbar to see the whole catalog. Each published video keeps its catalog ID even if another release has the same title. A verified local file remains available for offline playback. Local Photos, private imports and backup files are never added to the public catalog automatically.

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

The public Worker is `cue-website` and the private Worker is `cue-library`. In a deployment account with access to those Workers, use the pinned Wrangler commands with existing production variables preserved.

```sh
npm run deploy -- --keep-vars
npm run deploy:library -- --keep-vars
```

Commit server changes in the private repository, then commit the updated `server` revision in Cue. Keep account secrets, private media and operational receipts out of the public repository.

## Verify a release

From the Cue root, run `python3 scripts/verify-cue-video-catalog.py` to compare each published video ID, SHA-256, size and playback URL across the two web catalogs and the origin. Pass a native `SharedLibrary/catalog.json` snapshot as an additional argument to include that app. For stronger delivery checks, save the public catalog to a temporary file and run `python3 scripts/media-catalog.py check-public PATH` to verify the first and last byte ranges of every published item.

The [public health endpoint](https://cuemix.app/health) reports catalog totals and probes one audio and one video file. The [private health endpoint](https://cue-library.robotics-news.workers.dev/health) reports session and provider configuration. An unavailable provider connection does not affect published videos.
