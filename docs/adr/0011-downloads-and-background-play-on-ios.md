---
status: accepted
date: 2026-12-26
deciders: fork maintainer
---
# 0011. Downloads are built in, and background playback is on, on iOS in this fork

## Context and problem statement

Upstream compiles downloading out, because App Store guideline 5.2.3 forbids it, and leaves
background playback off. This fork is installed directly, and its maintainer wants both.

## Decision

- `VideoDownloadService` fetches the visionOS client's H.264 and AAC streams in ranges, puts them
  into one MP4 without re-encoding, and keeps it in the app. The Android client's 360p file is the
  fallback. The share sheet saves a download to Photos.
- `backgroundPlaybackEnabled` is on by default on iOS. `AppSettings.migrate()` turns it on once
  for existing installs, which had saved the old default.

## Consequences
- Good: offline videos up to 1080p, and videos that go on with the phone locked.
- Bad: iOS suspends downloads soon after the app leaves the screen, unless a video plays. They go
  on when it returns. Quitting the app drops the queue.
- Bad: an App Store build would have to take the downloader out again.

## Alternatives considered
- **A background `URLSession`**: goes on while the app is suspended, but YouTube slows down whole
  files, and iOS delays each of the many small ranges.
- **HLS downloads (`AVAssetDownloadTask`)**: work in the background, but the result can't be
  shared or saved to Photos.
