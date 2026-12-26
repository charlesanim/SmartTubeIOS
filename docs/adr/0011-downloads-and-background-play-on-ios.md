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

- `VideoDownloadService` hands all ranges of the visionOS client's H.264 and AAC streams to a
  background `URLSession` at once. iOS wakes the app when they have arrived; it puts them into one
  MP4 without re-encoding and keeps it. The Android client's 360p file is the
  fallback. The share sheet saves a download to Photos.
- `backgroundPlaybackEnabled` is on by default on iOS. `AppSettings.migrate()` turns it on once
  for existing installs, which had saved the old default.

## Consequences
- Good: offline videos up to 1080p, and videos that go on with the phone locked.
- Bad: swiping the app away in the app switcher stops downloads until it is opened again. iOS
  leaves no way around that.
- Bad: an App Store build would have to take the downloader out again.

## Alternatives considered
- **One request per file**: simpler, but YouTube slows down requests for a whole stream.
- **One range after the other**: the app must run in between, and iOS delays requests that are
  added in the background.
- **HLS downloads (`AVAssetDownloadTask`)**: work in the background, but the result can't be
  shared or saved to Photos.
