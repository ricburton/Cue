# Five more Video experiment designs

The September 21 sprint adds five working alternatives to the existing eleven. Tiles stays first and unchanged. The menu puts the five new choices together and retains all ten other choices under Earlier designs. The same expanded player owns playback, time, saved hearts and transport; switching changes only the navigation subtree. No new player or bookmark store is created.

All five retain the pinned video, hidden status bar, quiet transport and exact Video experiment tab name. Their main surfaces contain no headings, timestamps or section numbers. Accessibility and context menus retain meaningful section positions and exact saved-heart times.

| Design | Interaction |
| --- | --- |
| Ribbon | Continuous filmstrip under a fixed playhead; image taps seek within a section. A settled user scroll commits its position. The whole-mix strip seeks directly and snaps taps near saved hearts to their exact timestamps. |
| Focus | Native horizontal snapping carousel. Browse first, then tap a card to seek. Previous/next and return-to-playing controls provide alternatives to swiping. |
| Stack | Overlapping vertical card deck. A swipe or arrow promotes the next/previous card; tapping the front card commits it. |
| Atlas | Entire mix as an image map with native pinch/pan, zoom buttons, fit and find-playing controls. A locator appears only when zoomed. |
| Orbit | Real images arranged around a dial. Dragging or arrows browses chronologically; card taps commit. Compact layouts retain all three navigation controls. |

Focus, Stack and Orbit distinguish the browsed image from the actual playing section. Exact favourite actions use the shared seek callback. Readiness guards reject premature or non-finite seeks. Gesture cancellation clears transient preview/drag state without committing; rotation cannot leave Stack cards disabled or commit an obsolete Ribbon overview gesture. Reduce Motion removes the decorative transforms/animations; Orbit uses a stationary arrangement.

The new layouts use a separate real-frame cache with a 720px maximum image dimension, a 40MiB/80-image NSCache budget, three decode slots and shared requests. Leaving the last consumer cancels queued, Photos and generator work. Request UUIDs keep late completions from disturbing a same-key replacement. Large cards preserve the full scene; the narrow whole-mix Ribbon strip uses cropped fragments to represent time. Existing thumbnail-cache APIs and all media models remain unchanged.

## Verification and evidence boundaries

`./scripts/build.sh` passed for the installed candidate. `python3 scripts/verify-video-experiment-designs.py` passed 8,682 Ribbon mapping checks and 248 Focus/Stack navigation checks. Ribbon checks exercise the production timeline plus the reviewed strip-coordinate formulas, not a native gesture recognizer. A temporary harness also exercised the real cache actor with a stub decoder: eight lifecycle assertions passed for the three-slot limit, deduplication, abandoned queue/running work, replacement ownership, cancellation results and cache reuse. Native Photos callback/generator cancellation is source-reviewed and typechecked; live iCloud cancellation was not tested.

Live checks used the already imported Keinemusik mix `IMG_0014.MP4`, duration 8,068.47s, with existing hearts at 1,614s and 4,841s. Ribbon image taps sought within a section, the last partial section mapped correctly, and the overview heart returned exactly to 26:54. Focus, Stack and Orbit browse controls left the video paused at the same frame; card selection changed the actual video. Atlas zoom/find controls preserved playback, and card selection sought correctly. All five expose exact saved-heart actions; Orbit's individual card accessibility was explicitly checked after removing a parent grouping that hid them. Earlier designs retained all ten options, and Timeline rows still showed the same 26:54 paused position.

Five matched portrait captures use the same paused 1,614s frame and filled heart:

- `artifacts/video-experiment-ribbon.png`
- `artifacts/video-experiment-focus.png`
- `artifacts/video-experiment-stack.png`
- `artifacts/video-experiment-atlas.png`
- `artifacts/video-experiment-orbit.png`

All five final landscape layouts were also visually inspected and captured with `-landscape.png` suffixes. Focus and Stack now cap card width by available height in wide layouts; their portrait dimensions remain unchanged. Ribbon's compact stack fits above the tab bar. Orbit retains its browse/recall controls, and Atlas retains zoom/locate/fit controls.

The installed app was updated in place. Saved video identifiers (10), audio records (12) and bookmarks (44) were byte-for-byte equal to the pre-install preferences snapshot. Runtime logging confirmed `isMuted=true, volume=0.0`; the existing Simulator-only policy is unchanged and physical-device builds retain normal AVPlayer sound. No phone was installed, reset or modified.

Native CUA drag/wheel delivery remained unreliable; a Ribbon drag attempt did not generate an observable scroll. Gesture mathematics, cancellation paths and native wiring were reviewed, but this is not proof of a successful touch swipe or pinch. Reduce Motion is source-verified; its system setting was not changed. Full VoiceOver traversal, background interruptions and cloud-only Photos assets were outside this bounded review.

## Reproduction

```sh
./scripts/build.sh
python3 scripts/verify-video-experiment-designs.py
```

Install the resulting Simulator app over the existing bundle without uninstalling. Open Video experiment, select the existing mix, pause it, and use its saved-heart action before comparing designs. Keep the Simulator silence guard installed. Physical-phone installation remains deferred until the user reviews the comparison.
