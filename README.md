# Cue

Cue plays shared video and audio mixes on iPhone, iPad, Mac and the web. Open [CueMix](https://cuemix.app/) to browse the current catalog.

## Build the apps

Install Xcode and XcodeGen, then run these commands from the project directory.

```sh
./scripts/generate.sh
./scripts/build.sh --signed
./scripts/build-mac.sh
```

The iOS Simulator and Mac builds can run without a developer team. For device deployment, copy `Local.xcconfig.example` to `Local.xcconfig` and set your signing team and bundle prefix. See [the agent workflow](AGENTS.md) for tests and device commands.

## Work with the library

See [Cue Server](docs/cue-server.md) for the server checkout, catalog behavior, deployment and live verification. Publishing new videos is a separate, explicit operation described in [media hosting](docs/media-hosting.md). Native SoundCloud authorization requires a separately configured `SoundCloudClientSecret` in the ignored development `Cue/Secrets.plist`.
