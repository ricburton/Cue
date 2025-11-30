# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Always continue automatically until the requested implementation is complete.
Do not pause to ask for confirmation or review unless explicitly told to.

## Project Overview

Cue is a SwiftUI-based iOS video player application that integrates with the Photos library. The app allows users to select videos from their photo library, displays them in a grid with thumbnails, and provides a full-screen video player with advanced playback controls and timeline navigation.

## Building and Running

**Build and run in Xcode:**
```bash
open Cue.xcodeproj
# Then press Cmd+R in Xcode to build and run
```

**Build from command line:**
```bash
xcodebuild -project Cue.xcodeproj -scheme Cue -configuration Debug build
```

**Run on simulator:**
```bash
xcodebuild -project Cue.xcodeproj -scheme Cue -destination 'platform=iOS Simulator,name=iPhone 15' clean build
```

**Build and install on physical iPhone:**
```bash
# Step 1: Build for device (Debug configuration)
xcodebuild -project Cue.xcodeproj -scheme Cue -configuration Debug -destination 'generic/platform=iOS' build

# Step 2: Find the built .app path
# Usually at: ~/Library/Developer/Xcode/DerivedData/Cue-*/Build/Products/Debug-iphoneos/Cue.app

# Step 3: Get device ID (if needed)
xcrun devicectl list devices

# Step 4: Install to device
xcrun devicectl device install app --device <DEVICE_ID> /path/to/Cue.app
```

**IMPORTANT**: `xcodebuild` only builds the app - it does NOT install it. You must use `xcrun devicectl device install app` to push the build to a physical iPhone.

## Essential Rules for iOS Development

**CRITICAL**: Follow these rules when working with this iOS project to avoid common pitfalls:

1. **Never modify .pbxproj files directly**
   - Create new files using Claude Code
   - Add them to Xcode manually through the IDE
   - One corrupted project file wastes hours of debugging

2. **Document platform gotchas immediately**
   - Encounter an iOS API issue? Add it to this file in the same session
   - Example: "NO `.background()` before `.glassEffect()`"
   - These notes prevent repeating the same mistake 50+ times

3. **Use feature flags for experimental code**
   - Toggle new features on/off without rebuilding
   - Makes rolling back instant when something breaks
   - Especially useful for late-night debugging sessions

4. **Always request debug logging**
   - Add `Logger` statements for complex flows
   - Essential for debugging async operations (camera, video loading, etc.)
   - Future debugging sessions will thank you

5. **Test after every change**
   - Clean build folder: `Cmd+Shift+K`
   - Run on actual device when possible
   - Verify in console output
   - Catch issues before they compound

6. **Keep conversations focused on single components**
   - Don't ask to "refactor the whole app"
   - Smaller scope = better, more accurate results
   - Work on one feature or file at a time

7. **Document what changed in each session**
   - After major changes, note what broke, how it was fixed, and rollback steps
   - Keep a running log of architectural decisions
   - Makes it easy to understand why code exists

## iOS API Gotchas

**Background Playback**:
- `AVPlayer.audiovisualBackgroundPlaybackPolicy` is on AVPlayer, NOT AVPlayerItem
- Only available iOS 16+, requires version check: `if #available(iOS 16.0, *)`
- Must be set AFTER player creation
- Combine with Info.plist `UIBackgroundModes: ["audio"]` and audio session `.playback` category

**Photos Library Video Loading**:
- `PHImageManager.requestAVAsset` can hang indefinitely without timeout
- Always implement timeout using TaskGroup pattern (see VideoPlayerView.swift:1614-1655)
- Use `isNetworkAccessAllowed = true` for iCloud videos
- Check for both errors and cancellation in the callback info dictionary

**Swift Actor Isolation**:
- ALL functions on an actor must be called with `await`, even simple getters
- This includes `getCachedThumbnail` on VideoThumbnailCache - must be async
- Race conditions occur if you try to access actor state without proper await
- Actor isolation ensures thread safety but requires proper async/await usage
- **Critical pattern for cache + publish**: When storing in actor cache before publishing to `@Published` property:
  1. `await cache.storeThumbnail(...)` to write
  2. `await cache.getCachedThumbnail(...)` to read-back (ensures write completed)
  3. THEN update `@Published` property
  - This ensures subscribers see cached data immediately (see VideoPlayerView.swift:1721-1728)

## Architecture

### Core Components

The app follows an MVVM architecture with SwiftUI:

- **CueApp.swift**: Entry point that configures the audio session for background playback
- **ContentView.swift**: Simple root view that displays VideoPlayerView
- **VideoPlayerView.swift**: Main view with grid layout, video selection, and full-screen player
- **VideoPlayerViewModel.swift**: Manages video loading, Photos library integration, and persistence

### Data Model

**VideoItem** (VideoItem.swift:11): Represents a video with:
- `id`: Photo library asset identifier
- `name`: Filename from Photos library
- `url`: Video URL (placeholder initially, loaded lazily)
- `thumbnail`: Optional UIImage (loaded progressively)
- `duration`: Video duration in seconds
- `assetIdentifier`: PHAsset identifier for lazy loading

### Two-Tier Caching System

The app implements a sophisticated caching strategy to optimize performance:

1. **VideoPreviewCache** (VideoPreviewCache.swift:12): Generates and caches preview videos
   - Creates highlight reels (5-10 clips of 3 seconds each) distributed throughout long videos
   - Stores previews as .mp4 files in app's Documents/VideoPreviews directory
   - Used for quick video scanning without loading full videos
   - Generation happens in background, non-blocking

2. **VideoThumbnailCache** (VideoThumbnailCache.swift:13): In-memory thumbnail cache using Swift actors
   - Generates thumbnails at 15-minute intervals for videos ≥15 minutes
   - Thread-safe with actor isolation
   - Deduplicates concurrent requests for same timestamp
   - Thumbnails sized at 160x120 (2x display size)

### Performance Optimizations

**Progressive Loading Strategy** (VideoPlayerViewModel.swift:44-145):
1. **STEP 1 (Fast)**: Load basic video info immediately without thumbnails
   - Displays videos in grid instantly
   - Sorts by duration (longest first)
2. **STEP 1.5 (Progressive)**: Load thumbnails with concurrency limit (6 concurrent)
   - Uses small thumbnails (100x100) initially
   - Updates UI as each thumbnail loads
3. **STEP 2 (Background)**: Generate preview videos in background
   - Non-blocking, low priority
   - Prepares for future video thumbnail timeline feature

**AVFoundation Integration**:
- **VideoPlayerManager** singleton (VideoPlayerView.swift:16) ensures only one video plays at a time
- Properly handles player lifecycle and resource cleanup
- Audio session configured for `.playback` with `.duckOthers` to lower (not stop) other audio

### Photos Library Integration

- Uses `PhotosUI` framework for video selection
- Stores video identifiers in UserDefaults (key: "savedVideoIdentifiers")
- Handles iCloud videos gracefully (skips if not downloaded)
- Requests AVAsset with `.highQualityFormat` delivery mode

### Thumbnail Timeline Feature

**ThumbnailTimelineView.swift:11**: Horizontal scrollable timeline for long videos (≥15 minutes)
- Shows thumbnails at 15-minute intervals
- Auto-scrolls to current playback position
- Tap thumbnail to seek to that timestamp
- Only visible for videos ≥15 minutes to avoid clutter

## Key Development Considerations

### Thread Safety
- VideoThumbnailCache uses Swift actor for thread-safe cache access
- All UI updates wrapped in `MainActor.run` blocks
- Async/await throughout for clean concurrency

### Resource Management
- Thumbnails use `.opportunistic` delivery mode and `.fast` resize
- Network access disabled for initial thumbnail loads
- Timeouts (1-1.5s) prevent hanging on slow Photo library operations
- AVPlayer properly cleaned up when switching videos

### Video Playback & Background Playback
- Uses placeholder URLs initially (`placeholder://identifier`)
- Actual video URLs loaded lazily when needed
- PHAsset identifiers preserved for lazy loading
- Audio session takes focus from other apps but ducks rather than stops them

**Background Playback Requirements** (VideoPlayerView.swift:1182-1184):
- `UIBackgroundModes` with `audio` capability enabled in Info.plist
- Audio session category set to `.playback` with `.moviePlayback` mode (CueApp.swift:29-32)
- `AVPlayer.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible` (iOS 16+)
- Remote command center configured for lock screen controls
- App continues playing audio when backgrounded or device is locked

### Persistence
- Video identifiers auto-saved to UserDefaults on changes via `didSet` observer
- On app launch, loads saved videos and sorts by duration
- Gracefully handles deleted or inaccessible videos
- SoundCloud access token persisted in UserDefaults for persistent authentication

### SoundCloud Integration
The app includes SoundCloud OAuth integration to play long-form mixes:

**Authentication Flow**:
- OAuth 2.0 with Authorization Code flow
- Custom URL scheme: `cue://soundcloud/callback` (Info.plist)
- WebView-based auth in SoundCloudAuthView
- Token stored in UserDefaults for persistence

**API Integration** (SoundCloudService.swift):
- Fetches user's liked tracks from `/me/likes/tracks`
- Default filter: tracks >= 1 hour (3600 seconds)
- Debug mode available to show all tracks regardless of duration
- Authorization via `OAuth` header (not query param)
- Comprehensive logging for debugging API issues

**UI Features** (SoundCloudTabView.swift):
- Tab-based interface with Videos and SoundCloud tabs
- Grid layout showing track artwork and duration
- Full-screen player for SoundCloud tracks
- Menu options: Refresh, Show All/Filter by duration, Disconnect
- Multiple loading triggers for reliability (onAppear, onChange, task modifier)

## File Organization

```
Cue/
├── CueApp.swift                    # App entry point with OAuth callback handler
├── ContentView.swift               # Root view with TabView (Videos/SoundCloud)
├── VideoPlayerView.swift           # Main UI (grid + player)
├── VideoPlayerViewModel.swift      # Business logic
├── VideoItem.swift                 # Data model
├── VideoPreviewCache.swift         # Preview video generation
├── VideoThumbnailCache.swift       # Timeline thumbnail cache
├── ThumbnailTimelineView.swift     # Seekable thumbnail timeline
├── CustomVideoPickerView.swift     # Custom video picker UI
├── VideoPlayerThumbnailView.swift  # Grid thumbnail component
├── SoundCloudTabView.swift         # SoundCloud tab UI
├── SoundCloudService.swift         # SoundCloud API client
├── SoundCloudAuthView.swift        # OAuth WebView
├── SoundCloudPlayerView.swift      # SoundCloud playback UI
├── SoundCloudTrack.swift           # SoundCloud data models
├── Info.plist                      # App configuration (URL schemes, background modes)
└── Assets.xcassets/                # App assets
```
