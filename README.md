# Cue

Cue plays shared video and audio mixes on iPhone, iPad, Mac and the web. Open [CueMix](https://cuemix.app/) to browse the current catalog.

## Music on iPhone and Mac

Open **Music → Video mixes** to scroll through muted previews on iPhone. Tap a mix to play it with sound or use its download button to keep a verified copy. **Photos** shows your own videos, including short clips, separately.

The **Cue Music** iOS release and the native **Cue Mac** app load the same server library without a pairing step. The **Cue** and **Cue Test** schemes preserve the earlier client and also point to this shared catalog. The web jukebox maintains its own published selection.

## Install the Mac release

Extract the full **Cue for Mac** folder and double-click **Install Cue.command**. The first setup needs an internet connection. It installs Cue in `~/Applications` and sets up the per-user download service. No Homebrew or administrator password is needed. Cue can download locally on another Mac without access to the owner's private backup account.

## Build the apps

Install Xcode and XcodeGen, then run these commands from the project directory.

```sh
./scripts/generate.sh
xcodebuild -project Cue.xcodeproj -scheme "Cue Music" -configuration Debug -destination 'generic/platform=iOS Simulator' build
./scripts/build-mac.sh
```

The iOS Simulator and Mac builds can run without a developer team. For device deployment, copy `Local.xcconfig.example` to `Local.xcconfig` and set your signing team and bundle prefix. See [the agent workflow](AGENTS.md) for tests and device commands.

## Work with the library

See [Cue Server](docs/cue-server.md) for the server checkout, catalog behavior, deployment and live verification. Publishing new videos is a separate, explicit operation described in [media hosting](docs/media-hosting.md). Native SoundCloud authorization requires a separately configured `SoundCloudClientSecret` in the ignored development `Cue/Secrets.plist`.

Use the [Mac download guide](docs/youtube-import.md) for the helper that saves YouTube and SoundCloud links. For a TestFlight release, `./scripts/release.sh` defaults to the Cue Music scheme.
