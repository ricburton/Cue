# Video experiment

The third tab uses the same `VideoPlayerViewModel` library, `VideoPlayerExpandedView` playback lifecycle and `BookmarkManager` storage as Videos. SoundCloud and YouTube remain hidden; their service implementations remain available. Videos and Audio keep their existing layouts.

The default **Tiles** design shows five-minute image tiles from left to right, wrapping down the available area. An exact one-hour mix has twelve tiles; four hours has forty-eight. The last partial tile covers the actual remaining duration. The video occupies about the top third; the status bar is hidden and the tab bar remains visible. There are no visible timestamps, durations, segment numbers or counters. Spoken accessibility labels retain positions for navigation.

Tap a tile to seek to its section start. Favourites appear as pink hearts and outlines; the current tile has a blue outline and play marker. The main heart adds or removes the current moment. Tile context menus and accessibility actions reach individual favourites. Images are real frames from the imported mix.

The compact top switcher compares sixteen designs on the same mix and player. Tiles remains the default; Ribbon, Focus, Stack, Atlas and Orbit appear under New designs. Earlier designs retains Timeline rows, Original, Blurred, Glass sheet, Expanded glass, Bookmark glass, Sidebar glass, Sidebar transport, Fullscreen with times and Fullscreen clean. See [the five-design sprint](video-experiment-five-designs.md) for interactions and verification. The rejected six-minute rows remain only as a comparison. Nine historical options come from all fifteen historical local heads and twenty-one freshly fetched remote heads; see [the branch audit](video-viewer-branch-audit.md) for exact commits and duplicates. Historical sheet presentation is adapted beneath the persistent switcher with its entry motion; expanded drag dismissal stays on the video area. The landscape sidebar and fullscreen differences remain. Switching designs does not replace media or reset playback.

The root shares one library model to keep imports visible in both video tabs. Loading tasks and seeks have generation guards; player cleanup checks ownership before releasing shared playback controls. This prevents a disappearing player from stopping a newer one. Experiment exit saves its latest position.

## Simulator silence

`SimulatorPlaybackPolicy.swift` makes all six native Cue player paths use a Simulator-only `CuePlaybackPlayer`. It clamps underlying mute and volume at construction, item replacement and playback, and overrides both setters so later unmute requests cannot escape. Physical-device builds use an `AVPlayer` typealias and keep normal sound. Both embedded-service WebKit players suspend all media before loading HTML on Simulator; these service players do not advance there, while physical-device behavior is unchanged.

The Simulator Audio Output menu offered only device routes, with no supported mute/None option. This guard covers Cue, not other Simulator apps or system sounds. Do not play Photos/Files previews or install a pre-guard build while quiet testing is required. No Mac output-volume or microphone setting is changed. Runtime logs from the installed app confirmed `isMuted=true, volume=0.0` despite existing unmute calls. Native video still advances silently. Simulator and iPhoneOS SDK typechecks passed.

## Curved Tiles refinement

Source `76480c924aa93d784401bbaba8325325a7a32fe5` removes the viewer heading and places the eleven-design menu behind a quiet stacked-card icon beside the transport. Only the Tiles presentation changes. The video and controls remain siblings above the bounded native scroll view.

Each card is projected through one shared camera onto a surface with a flat centre and matching rounded top and bottom lips. Real viewport position determines the tangent rotation, depth, perspective and opacity. The fade completes before the perspective horizon, avoiding reversed/overlapping rows. The projection applies to the entire button; faded cards are excluded from both hit testing and accessibility. Reduce Motion uses an identity transform and full opacity. Tapping a visible tile or starting a drag stops playback following, so the card is not recentered under the finger.

The Simulator build passed and the surface verification script passed 114,830 assertions for continuity, symmetry, reversal, finite projections, positive camera denominators and separation between neighbouring tile corners. The existing timeline script still passes 2,210 assertions. The four changed Cue files were integrated byte-for-byte into the main Xcode preview and its build passed separately.

The final candidate is installed in place on iPhone 17 Pro / iOS 26.2. The ten saved video identifiers, twelve audio records and forty-four bookmarks were byte-for-byte unchanged after installation. Real tile taps changed the Keinemusik video while preserving scroll position. All eleven menu choices remained accessible. Native playback-following scrolling was observed at five-minute boundaries with `animating` then `idle` phases and changed content offsets; the video rectangle remained fixed. The clip `artifacts/video-experiment-curved-scroll.mp4` captures this automatic scrolling, not a touch swipe.

Touch-swipe verification remains limited: CUA's native drag and wheel actions produced no tracking/interacting phase, even though coordinate taps worked and content exceeded the viewport. An experimental accessibility-scroll route did not resolve tool delivery and was removed. The shipped layout retains its ordinary native ScrollView and no automation-specific controls. Reduce Motion behavior is source-verified but its system setting was not toggled during this bounded check. The phone update is deferred while the user reviews the Simulator preview.

## Verification

```sh
./scripts/build.sh
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  Cue/VideoExperimentTimeline.swift scripts/verify-video-experiment.swift \
  -o /tmp/cue-video-experiment-verify
/tmp/cue-video-experiment-verify
```

The arithmetic verification passed 2,210 assertions covering five-minute tile counts, six-minute historical rows, boundaries, final partials, bookmark/progress/tap mapping, invalid metadata and long timelines. The unsigned Simulator build passed. These checks are separate from UI proof.

The revised default was verified on the real Oracle mix: thirteen tiles for its 61-minute duration, no visible numeric labels, both persisted favourites in the third and eighth tiles, and selection changes from tile taps. Runtime logs confirmed mute enforcement. Screenshot: `artifacts/video-experiment-five-minute-tiles.png`.

The final source at `74b435435bda40bc1e39d0ac9583f3e587f50b7a` was installed over the existing `Explore.Cue` bundle. The Keinemusik Giza mix (8,068.47 seconds, `IMG_0014.MP4`) rendered 27 real five-minute tiles, including its final partial section and persisted hearts at 1,614 and 4,841 seconds. The tile accessibility action reached the exact first favourite; the main heart filled and the actual video frame changed. The final portrait view is paused at that favourite in `artifacts/video-experiment-tiles-final.png`.

All eleven menu choices and all nine historical portrait designs were selected and visually inspected. Both landscape sidebar designs retained their 70/30 layout; the fullscreen landscape capsule rendered correctly. The Sidebar transport interval sought to 30:00; switching through Timeline rows and Tiles retained that position. The runtime log contained only one player-audio configuration event across these video style switches. Screenshots: `artifacts/video-experiment-design-switcher.png`, `artifacts/video-experiment-sidebar-landscape.png`, and `artifacts/video-experiment-fullscreen-landscape.png`.

At this verification point the shared library held eight imported videos, twelve audio files, and forty saved hearts. The Audio library displayed all twelve items. Opening Le Youth, tapping its first saved heart and pausing verified a real audio seek to 12:02 and working transport. The Simulator-only player guard was active; the physical-device branch was separately typechecked. The import task owns the final two video imports and physical-iPhone signing/install; those results are separate from this Simulator proof.

Earlier six-minute comparison verification used the existing Oracle video (3,678.85 seconds) in `Explore.Cue` on iPhone 17 Pro / iOS 26.2, installed over the same bundle without uninstalling. The three tab labels, hidden experiment status bar, real frames, tap-to-seek, live progress, saved hearts, final partial row, automatic active-section scrolling, and Audio tab/status-bar restoration were observed. Paused experiment re-entry resumed at 12:16.

Two authorized sample hearts were added through the real UI at 736 and 2,206 seconds. A direct heart tap returned to 36:46; playback advanced to 36:50. A tap halfway through the last partial row sought to 1:00:39. The actual saved library and bookmark store retained one imported video and both hearts through installation. Local screenshots are in `artifacts/video-experiment-final.png` and `artifacts/video-experiment-final-partial.png`.

Manual drag scrolling remains unverified: the native Simulator automation's drag and wheel commands did not move the list or grid, including from the time-label column without gestures. Source review found no disabling or intercepting gesture in this layout. Automatic scrolling to the selected and final sections worked. Portrait/landscape rotation was verified. Full VoiceOver traversal and background/interruption behavior were not part of the bounded live check.

## Rollback

Remove the experiment entry from `ContentView` to hide it on the next build; shared media and favourites need no migration. Keep the Simulator silence guard while the user requires quiet testing. Regenerate using `./scripts/generate.sh`; do not hand-edit the generated project.
