#if os(iOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - Pinch to zoom

extension PlayerView {

    var zoomableVideo: some View {
        // FullScreenPlayerLayerView: wraps PersistentPlayerHostView so the AVPlayerLayer
        // survives PlayerView dismiss/re-present cycles (mini-player feature).
        FullScreenPlayerLayerView(
            hostView: playerState.playerHostView,
            videoGravity: store.settings.videoGravityMode.avGravity
        )
        .scaleEffect(videoZoom.scale)
        .offset(videoZoom.offset)
        .clipped()
        .onChange(of: vm.currentVideoId) { videoZoom = VideoZoom() }
        .onChange(of: [usesWatchPage, vm.isLandscape, transcriptSideWidth > 0]) { videoZoom = VideoZoom() }
    }

    /// A pinch while the controls are hidden, as reported by the gesture layer over the video.
    func handlePinch(_ pinch: PlayerSwipeGestureOverlay.Pinch) {
        let area = zoomArea(pinch.areaSize)
        var zoom = videoZoom
        zoom.pinch(by: pinch.scaleChange, around: pinch.location, movedBy: pinch.translation, in: area)
        videoZoom = zoom
    }

    func endPinch(areaSize: CGSize) {
        var zoom = videoZoom
        zoom.endPinch(in: zoomArea(areaSize))
        withAnimation(.easeOut(duration: 0.2)) { videoZoom = zoom }
        seekToastMessage = zoom.isZoomed ? String(format: "%.1f×", zoom.scale) : "1×"
    }

    func panZoomedVideo(by translation: CGSize, areaSize: CGSize) {
        videoZoom.pan(by: translation, in: zoomArea(areaSize))
    }

    /// How much of a pinch over the controls `videoZoom` already has.
    struct ControlsPinch {
        /// Tells one pinch from the next: SwiftUI doesn't report one that it cancels.
        let startLocation: CGPoint
        var appliedScale: CGFloat = 1
    }

    /// A pinch on top of the controls.
    func controlsPinchGesture(areaSize: CGSize, safeAreaInsets: EdgeInsets) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                var pinch = controlsPinch ?? ControlsPinch(startLocation: value.startLocation)
                if pinch.startLocation != value.startLocation || controlsPinch == nil {
                    pinch = ControlsPinch(startLocation: value.startLocation)
                    // They would take the gesture with them.
                    vm.cancelControlsHide()
                }
                let location = CGPoint(
                    x: value.startLocation.x + safeAreaInsets.leading, y: value.startLocation.y + safeAreaInsets.top)
                videoZoom.pinch(
                    by: value.magnification / pinch.appliedScale, around: location, in: zoomArea(areaSize))
                pinch.appliedScale = value.magnification
                controlsPinch = pinch
                lastPinchTime = .now
            }
            .onEnded { _ in
                controlsPinch = nil
                vm.showControls()
                lastPinchTime = .now
                endPinch(areaSize: areaSize)
            }
    }

    /// Whether a drag over the controls must not count as a swipe: a pinch looks like one too, and a
    /// zoomed picture should not be swiped away.
    var ignoresSwipes: Bool { videoZoom.isZoomed || Date.now.timeIntervalSince(lastPinchTime) < 0.5 }

    private func zoomArea(_ size: CGSize) -> VideoZoom.Area {
        VideoZoom.Area(
            size: size, videoAspect: videoAspect, isFilled: store.settings.videoGravityMode == .fill)
    }
}
#endif
