# Tiles 2: continuous rounded-surface scrolling

Tiles 2 is a seventeenth, separate menu choice beside Tiles. Original Tiles and all other sixteen designs remain unchanged. Both use the same actual expanded player, imported mix, current time and bookmark callbacks; only the navigation surface changes.

## Why the rendering changed

Original Tiles samples its surface once at the centre of each card, applies a planar homography to the whole card and fades early. A planar transform cannot curve the interior of an image. Tiles 2 tessellates every card into triangle strips no more than 1.5 points high. Every vertex samples the same flat front and cylindrical top/bottom corner. Thus one part of a tile can remain flat while another part rolls around the corner.

The surface is continuous in position and tangent at the front/corner joins and at the receding-plane joins. One focal length and camera centre project all vertices. The visible source interval ends at the exact camera-facing tangent, where `(F + R) cos(theta) - R - flatHalf sin(theta) = 0`. Nothing fades out early to imitate depth. Orientation lighting darkens the receding surface while its geometry remains opaque.

The vertex shader receives homogeneous positions with `w = F - depth`, so Metal interpolates image coordinates with perspective. Texture UVs refer to the original whole card even when only part of its mesh remains visible. Rounded corners, outlines, the current-position mark and saved heart are drawn in those same UVs and therefore deform with the image. Real 720px frames come from the existing bounded frame cache; only visible rows and one neighbouring row retain GPU textures/cache consumers.

A native UIScrollView owns touch dragging and deceleration. Its ordinary content offset drives the fixed MetalKit viewport without a SwiftUI state update per scroll frame. Draws are requested only for scrolling, geometry, image or playback-state changes. Three reusable GPU buffers bound memory; a pending draw retries when capacity becomes available, without starting an idle render loop.

## Interaction and lifecycle

Hit testing uses the displayed triangles and the same perspective-correct barycentric UV interpolation as the GPU. It rejects gaps, transparent rounded corners and packets less than two points tall. The heart region maps to an exact saved timestamp; multiple saved moments open a native choice sheet. Context menus and individual accessibility elements expose exact favourite actions. Native accessibility scrolling pages the same UIScrollView; it is an input alternative, not a second animation system.

Physical-device hit snapshots publish from the drawable's presentation callback. Simulator's SDK omits that API, so its Metal content follows Apple's Core Animation transaction presentation path. This is transaction-synchronized submission with epoch, size and offset guards: CATransaction completion can run immediately when there are no animations and does not prove actual screen presentation. Simulator presentation timing therefore still needs live observation. Hits are rejected while the stored size/offset differ from the latest geometry. Video, section-count and layout changes invalidate old interaction epochs; late frames cannot reinstall stale indices. The first and last rows can reach the flat centre. Reduce Motion renders an entirely flat grid and suppresses programmatic scroll animation.

## Source verification

```sh
./scripts/build.sh
xcrun swiftc -swift-version 6 -default-isolation MainActor \
  Cue/VideoExperimentRollGeometry.swift scripts/verify-video-experiment-roll.swift \
  -o /tmp/cue-roll-verify
/tmp/cue-roll-verify
python3 scripts/verify-video-experiment-roll-renderer.py
```

The geometry script passed 119,292 checks for continuity, symmetry, horizon ordering, inverse mapping, full four-hour/48-tile reachability and Reduce Motion. The renderer script passed 356,857 checks against extracted production mesh/hit methods: perspective UVs, partial clipping, gaps, rounded corners, saved-heart coordinates and stale-frame guards. Maximum measured UV error was 0.00002551. These are source/arithmetic checks, not live GPU or manual-swipe proof.

The first Simulator candidate built and installed in place. An independent full unsigned iPhoneOS build also passed, including the device-only presentation callback branch. After installation, the 10 saved video identifiers, 12 audio records and 44 bookmarks were byte-for-byte equal to the pre-install snapshot. Original Tiles, all five recently added designs, the frame cache and the Simulator silence policy remain byte-for-byte unchanged from `341949fc`.

Live visual acceptance and motion capture are pending an unlocked Mac. No phone installation is authorized at this stage; the unsigned device build was compile-only. All shared media/player code remains unchanged.

## Apple references

- [MTKView](https://developer.apple.com/documentation/metalkit/mtkview/): native Metal rendering and on-demand invalidation.
- [Transaction presentation](https://developer.apple.com/documentation/quartzcore/cametallayer/presentswithtransaction): commit, wait until scheduled, and present in the Core Animation transaction.
- [Drawable presentation callbacks](https://developer.apple.com/documentation/metal/mtldrawable/addpresentedhandler(_:)): physical-device presentation timing.
- [Accessibility inspection](https://developer.apple.com/documentation/accessibility/inspecting-the-accessibility-of-screens): inspecting and invoking native accessibility actions.

### Thumbnail recovery

Failed image requests remain eligible for one retry when playback becomes ready
or the exact captured catalog bytes become available locally. Successful images
remain visible. Pending failures receive the retry after their old decode finishes;
ordinary draw/progress updates do not restart failures. Leaving and reentering a
row permits a new attempt. `verify-video-roll-recovery.py` exercises these
production lifecycle methods with deterministic decoder callbacks (36 checks).
