#if os(iOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - WatchPageControls

/// The controls on the video in portrait. The progress bar is separate: it straddles the video's lower edge.
struct WatchPageControls: View {
    let vm: PlaybackViewModel
    let isLive: Bool
    @Binding var isAutoplayOn: Bool
    let onMinimize: () -> Void
    /// Nil when this video can't go to a TV.
    let onPlayOnTV: (() -> Void)?
    let onCaptions: () -> Void
    let onSettings: () -> Void
    let onFullScreen: () -> Void
    /// Called with the horizontal position, 0 at the left edge and 1 at the right.
    let onDoubleTap: (CGFloat) -> Void

    var body: some View {
        ZStack {
            dimmedBackground
            VStack(spacing: 0) {
                topRow
                Spacer(minLength: 0)
                bottomRow
            }
            transportRow
        }
        // The preview takes their place.
        .opacity(vm.isScrubbing ? 0 : 1)
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }

    private var dimmedBackground: some View {
        GeometryReader { geo in
            Color.black.opacity(0.45)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { onDoubleTap($0.x / max(geo.size.width, 1)) }
                .onTapGesture { vm.toggleControls() }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Top

    private var topRow: some View {
        HStack(spacing: 0) {
            iconButton(AppSymbol.chevronDown, "Minimize", id: AccessibilityID.WatchPage.backButton, action: onMinimize)
            Spacer()
            AutoplaySwitch(isOn: $isAutoplayOn)
            if let onPlayOnTV {
                iconButton(
                    AppSymbol.tvMediabox, "Play on TV", id: AccessibilityID.WatchPage.playOnTVButton, action: onPlayOnTV
                )
            }
            if !vm.availableCaptions.isEmpty {
                iconButton(
                    vm.selectedCaption == nil ? AppSymbol.captions : AppSymbol.captionsOn, "Captions",
                    id: AccessibilityID.WatchPage.captionsButton, action: onCaptions)
            }
            iconButton(
                AppSymbol.settings, "Playback Settings", id: AccessibilityID.WatchPage.settingsButton,
                action: onSettings)
        }
        .padding(.horizontal, 4)
    }

    private func iconButton(
        _ symbol: String, _ label: LocalizedStringKey, id: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(label, bundle: .module))
        .accessibilityIdentifier(id)
    }

    // MARK: - Centre

    private var transportRow: some View {
        HStack(spacing: 36) {
            transportButton(
                AppSymbol.previousTrack, "Previous Video", id: AccessibilityID.WatchPage.previousButton, size: 48,
                isEnabled: vm.hasPrevious && !vm.isLoading, action: vm.playPrevious)
            transportButton(
                playPauseSymbol, vm.isPlaying ? "Pause" : "Play", id: AccessibilityID.WatchPage.playPauseButton,
                size: 64, isEnabled: !vm.isLoading, action: vm.togglePlayPause
            )
            // The loading spinner takes its place.
            .opacity(vm.isLoading ? 0 : 1)
            transportButton(
                AppSymbol.nextTrack, "Next Video", id: AccessibilityID.WatchPage.nextButton, size: 48,
                isEnabled: vm.hasNext, action: vm.playNext)
        }
    }

    private var playPauseSymbol: String {
        if vm.videoEnded { return AppSymbol.replay }
        return vm.isPlaying ? AppSymbol.pause : AppSymbol.play
    }

    // swiftlint:disable:next function_parameter_count
    private func transportButton(
        _ symbol: String, _ label: LocalizedStringKey, id: String, size: CGFloat, isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42))
                .opacity(isEnabled ? 1 : 0.35)
                .frame(width: size, height: size)
                .background(.black.opacity(0.45), in: Circle())
                .contentShape(Circle())
        }
        .disabled(!isEnabled)
        .accessibilityLabel(Text(label, bundle: .module))
        .accessibilityIdentifier(id)
    }

    // MARK: - Bottom

    private var bottomRow: some View {
        HStack {
            if isLive {
                Text("LIVE", bundle: .module)
                    .timePill()
            } else if vm.duration > 0 {
                HStack(spacing: 3) {
                    Text(formatDuration(vm.isScrubbing ? vm.scrubTime : vm.currentTime))
                        .accessibilityIdentifier(AccessibilityID.WatchPage.currentTime)
                    Text(verbatim: "/").opacity(0.7)  // verbatim: separator
                    Text(formatDuration(vm.duration))
                        .opacity(0.7)
                        .accessibilityIdentifier(AccessibilityID.WatchPage.duration)
                    if let chapter {
                        Text(verbatim: "· \(chapter.title)").lineLimit(1)  // verbatim: chapter title from YouTube
                    }
                }
                .timePill()
            }
            Spacer(minLength: 8)
            Button(action: onFullScreen) {
                Image(systemName: AppSymbol.enterFullScreen)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(.black.opacity(0.45), in: Circle())
                    .padding(5)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Full Screen", bundle: .module))
            .accessibilityIdentifier(AccessibilityID.WatchPage.fullScreenButton)
        }
        .padding(.leading, WatchPageLayout.sideMargin)
        .padding(.trailing, WatchPageLayout.sideMargin - 5)
        // Clear of the progress bar's touch area.
        .padding(.bottom, 10)
    }

    private var chapter: Chapter? {
        vm.isScrubbing ? vm.chapters.last { $0.startTime <= vm.scrubTime } : vm.currentChapter
    }
}

extension View {
    fileprivate func timePill() -> some View {
        font(.caption.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.black.opacity(0.5), in: Capsule())
    }
}

// MARK: - AutoplaySwitch

/// A small switch with a play or pause sign on its knob.
private struct AutoplaySwitch: View {
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Capsule()
                .fill(.white.opacity(isOn ? 0.55 : 0.3))
                .frame(width: 34, height: 14)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Image(systemName: isOn ? AppSymbol.play : AppSymbol.pause)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 20, height: 20)
                        .background(.white, in: Circle())
                }
                .animation(.easeOut(duration: 0.15), value: isOn)
                .frame(width: 48, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("Autoplay", bundle: .module))
        .accessibilityValue(isOn ? Text("On", bundle: .module) : Text("Off", bundle: .module))
        .accessibilityIdentifier(AccessibilityID.WatchPage.autoplayButton)
    }
}

// MARK: - WatchPageProgressBar

/// The red bar on the video's lower edge. The knob, and scrubbing, come with the controls.
struct WatchPageProgressBar: View {
    static let touchHeight: CGFloat = 28
    private static let trackHeight: CGFloat = 3
    private static let knobSize: CGFloat = 14

    let vm: PlaybackViewModel

    private var isInteractive: Bool { vm.controlsVisible || vm.isScrubbing }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let position = width * fraction(vm.isScrubbing ? vm.scrubTime : vm.currentTime)
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.3)).frame(height: Self.trackHeight)
                Rectangle().fill(.red).frame(width: position, height: Self.trackHeight)
                ForEach(vm.sponsorSegments) { segment in
                    Rectangle()
                        .fill(segment.category.color.opacity(0.8))
                        .frame(
                            width: max(width * (fraction(segment.end) - fraction(segment.start)), 2),
                            height: Self.trackHeight
                        )
                        .offset(x: width * fraction(segment.start))
                }
                ForEach(vm.chapters.dropFirst()) { chapter in
                    Rectangle()
                        .fill(.black)
                        .frame(width: 2, height: Self.trackHeight)
                        .offset(x: width * fraction(chapter.startTime))
                }
                if isInteractive {
                    Circle()
                        .fill(.red)
                        .frame(width: Self.knobSize, height: Self.knobSize)
                        .offset(x: min(max(position - Self.knobSize / 2, 0), width - Self.knobSize))
                }
            }
            .frame(maxHeight: .infinity)
            .overlay(alignment: .bottomLeading) {
                if vm.isScrubbing {
                    ScrubOverlay(vm: vm, width: width)
                        .padding(.bottom, (Self.touchHeight + Self.trackHeight) / 2)
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(scrubGesture(width: width))
        }
        .frame(height: Self.touchHeight)
        .allowsHitTesting(isInteractive)
        .accessibilityElement()
        .accessibilityLabel(Text("Position", bundle: .module))
        .accessibilityValue(formatDuration(vm.currentTime))
        .accessibilityAdjustableAction { direction in
            vm.seekRelative(seconds: direction == .increment ? 10 : -10)
        }
        .accessibilityIdentifier(AccessibilityID.WatchPage.progressBar)
    }

    private func fraction(_ time: TimeInterval) -> CGFloat {
        vm.duration > 0 ? min(max(time / vm.duration, 0), 1) : 0
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !vm.isScrubbing { vm.beginScrubbing() }
                vm.updateScrub(to: min(max(value.location.x / max(width, 1), 0), 1) * vm.duration)
            }
            .onEnded { _ in vm.commitScrub() }
    }
}
#endif
