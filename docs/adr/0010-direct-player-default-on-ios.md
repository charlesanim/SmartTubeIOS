---
status: accepted
date: 2026-12-25
deciders: fork maintainer
---
# 0010. The AVPlayer pipeline is the default player on iOS in this fork

## Context and problem statement

ADR-0006 made YouTube's embedded IFrame player the only iOS player. It plays ads, hides the
quality picker, and has no system Picture-in-Picture or reliable background audio (ADR-0007).
This fork exists to offer SmartTube's ad-free playback on iPhone.

## Decision

iOS opens videos in the AVPlayer pipeline. The embedded player is a persisted, off-by-default
setting (`AppSettings.useTOSPlayerOnIOS`), chosen in Settings → Compatibility.

## Consequences
- Good: no ads, manual quality, PiP and background audio on iOS.
- Bad: brings back the failures ADR-0006 removed (CDN/geo blocks, PO-token churn), so playback
  needs maintenance whenever YouTube changes its stream endpoints.

## Alternatives considered
- **Keep the embedded player as default**: that is upstream's app; it doesn't meet the goal.
- **Fall back to the embedded player automatically**: would show ads without the user choosing to.
