# Spotify in Cue

Cue has a Spotify tab on iOS and a Spotify sidebar page on Mac. It browses playlists, liked songs and track search, and contains a Spotify audio player using the official Web Playback SDK in an isolated WebKit view. Play, pause, seek, next and previous act on Cue's own SDK instance. Track and playlist selections explicitly target that instance's device ID; there is no fallback to an external Spotify or Spotifast player.

## Registration and sign-in

The dedicated Cue developer registration has website `https://cuemix.app`, Web API access and the exact redirect URI `cue-spotify://callback`. The owner approved registration. The public Client ID is configured in ignored `Local.xcconfig` as `CUE_SPOTIFY_CLIENT_ID`; no client secret is copied or shipped. Configured builds show a simple Connect Spotify button on both platforms. An unconfigured Mac development build permits entering a public Client ID. Spotifast's separate registration is unchanged.

Authorization Code + PKCE requests playlist-read-private, playlist-read-collaborative, user-library-read, user-read-playback-state, user-modify-playback-state, streaming, user-read-email and user-read-private. A pre-streaming Keychain grant remains readable, but requires reconnecting to enable Cue audio. Reconnect is available in the account menu and preserves existing credentials if login fails or is cancelled. A pending login can be cancelled. Tokens remain in a device-only Keychain item per bundle ID. Disconnect cancels login/refresh and the player, then removes only Cue's local Spotify credential.

## Playback

Spotify Premium is required. After connecting, Cue prepares its local Spotify device. Tap Enable audio if shown, then select a song or Play playlist. Activating audio before selecting a song does not attempt to resume an empty player. Playing a song queues the remaining loaded songs; the add-to-queue button or song context menu can add another song. The footer shows actual SDK state, progress, duration and the next song. Accessible slider adjustments seek fifteen seconds. Cue stops its mix/video player after the Spotify Web API accepts a new play request. Browsing never downloads Spotify audio, and Spotify controls encrypted streaming inside WebKit.

The bridge accepts only its own session-tagged main-frame messages, delivers tokens only to the official SDK, blocks unrelated frame navigation, and uses a nonpersistent WebKit data store. Tokens are not logged and are persisted only in Keychain. Cue does not save audio URLs, encrypted media or decoded samples. Errors are visible, including missing Premium, expired authorization, unsupported player initialization and denied playlist access.

Spotify development-mode restrictions still apply. Some followed playlists cannot be browsed by this registration; Cue explains that denial and links to Spotify. Lists support pagination, with current search pages limited to ten tracks.

## Capability and verification boundaries

Spotify's [Web Playback SDK](https://developer.spotify.com/documentation/web-playback-sdk) streams locally in supported browsers, including Mac and iOS browsers. Its browser support list is not a guarantee for every embedded WKWebView. Cue's embedded Mac implementation has been exercised with actual playback. iPhone WebKit initialization has been probed, but account-authorized iPhone audio and physical background playback remain unverified.

Spotify's [native iOS App Remote SDK](https://developer.spotify.com/documentation/ios) offloads playback to the installed Spotify app. That does not meet Cue's in-app-audio requirement. [Spotifast](https://github.com/crmne/spotifast) uses librespot; Cue uses the official SDK instead and does not integrate that unofficial playback route.

Run:

```sh
./scripts/verify-spotify.sh
./scripts/build.sh --signed
./scripts/build-mac.sh
./scripts/deploy-ios.sh <device id>
```

The fixture executes production callback validation, API/SDK decoding, legacy credential migration and streaming scope checks. A Node harness runs the production JavaScript adapter with a stub Spotify Player to check activation before song selection, transport, seek, one-use token delivery and disconnect cleanup. These checks use no account or live media. Builds prove compilation/signing separately from playback.

On 2026-10-06, 19 Swift checks, the JavaScript adapter checks, Mac build, signed Simulator build and signed device build passed. The installed Mac app retained its Keychain account across rebuild/restart, loaded the real library and registered Cue's own SDK device. With Spotify and Spotifast closed, track time advanced, CoreAudio reported a WebKit process outputting audio, and WebKit reported media state 1 (playing) and 2 (paused), matching the local SDK. Play/pause, a fifteen-second seek while paused, next/previous, and adding a separate track to the queue were exercised in Cue. The queued track appeared as Up next in the local SDK state. The final account-menu Reconnect completed successfully without clearing the library. Enabling audio before choosing a song no longer showed a playback error.

The signed iPhone 17 Pro Simulator app rendered the simple Connect page and opened Spotify login. Cancelling returned to an enabled Connect button and a subsequent attempt reopened login. Account sign-in remains pending, so actual iPhone audio is unverified. Physical iPhone installation was blocked by `kAMDMobileImageMounterDeviceLocked`; its existing app and data were preserved. Unlock the paired phone to finish installation. Background/lock-screen playback, cold offline launch and expired-token recovery require further live acceptance.

To remove the integration, remove the Spotify tab/sidebar, shared source entries in project.yml and the Mac mirror script, and callback/configuration keys, then regenerate. Preserve unrelated Cue changes and saved media/moments.
