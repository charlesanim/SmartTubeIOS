import SmartTubeIOSCore
import SwiftUI

#if os(iOS)
import UIKit
#endif

// MARK: - ShortsPresentation
//
// Shared Identifiable wrapper used by HomeView, BrowseView and ChannelView to present
// ShortsPlayerView via .fullScreenCover(item:).

struct ShortsPresentation: Identifiable {
    let id = UUID()
    let source: ShortsFeedViewModel.Source

    /// A Short tapped in a feed shelf: like the official app, play it and continue
    /// with YouTube's Shorts sequence seeded from it (not the rest of the shelf).
    /// Hermetic UI tests (`--uitesting`) keep paging the shelf's stub list instead.
    init(shelf videos: [Video], startIndex: Int) {
        if ProcessInfo.processInfo.arguments.contains("--uitesting") || !videos.indices.contains(startIndex) {
            source = .list(videos, startIndex: startIndex)
        } else {
            source = .algorithm(seed: videos[startIndex])
        }
    }

    /// A Short tapped in a fixed list (a channel's Shorts): page through that list,
    /// then continue with YouTube's sequence.
    init(list videos: [Video], startIndex: Int) {
        source = .list(videos, startIndex: startIndex)
    }
}

// MARK: - ChannelDestination
//
// Identifiable wrapper used to drive navigationDestination(item:) for channel navigation
// triggered by the .openChannel NotificationCenter event.

struct ChannelDestination: Identifiable, Hashable {
    let channelId: String
    var id: String { channelId }
}

// MARK: - PlaylistDestination

/// Identifiable wrapper used to push a playlist that belongs to someone else.
struct PlaylistDestination: Identifiable, Hashable {
    let id: String
    let title: String

    init(_ playlist: PlaylistInfo) {
        id = playlist.id
        title = playlist.title
    }
}

// MARK: - Shared layout constants

/// tvOS: fixed 4 columns (flexible) — predictable across all TV sizes.
#if os(tvOS)
let videoGridColumns = [
    GridItem(.flexible(), spacing: 40),
    GridItem(.flexible(), spacing: 40),
    GridItem(.flexible(), spacing: 40),
    GridItem(.flexible(), spacing: 40),
]
let videoGridRowSpacing: CGFloat = 40
#else
let videoGridRowSpacing: CGFloat = 12

/// Fixed (not adaptive) columns avoid the rotation hit-test mismatch of issue #82.
func videoGridColumns(_ settings: AppSettings, landscape: Bool) -> [GridItem] {
    let count = landscape ? settings.gridColumnsLandscape : settings.gridColumnsPortrait
    return Array(repeating: GridItem(.flexible(), spacing: videoGridRowSpacing), count: count)
}
#endif

// MARK: - Layout orientation

private struct IsLandscapeLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// `true` when the root window is wider than tall; set by `RootView`.
    var isLandscapeLayout: Bool {
        get { self[IsLandscapeLayoutKey.self] }
        set { self[IsLandscapeLayoutKey.self] = newValue }
    }
}

private struct IsFullWidthVideoCardKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// `true` in a video grid with one column, whose cards span the screen.
    var isFullWidthVideoCard: Bool {
        get { self[IsFullWidthVideoCardKey.self] }
        set { self[IsFullWidthVideoCardKey.self] = newValue }
    }
}

#if !os(tvOS)
extension View {
    /// Side margins of a video grid: none with one column, so the cards span the screen.
    func videoGridMargins(_ settings: AppSettings, landscape: Bool) -> some View {
        let isFullWidth = videoGridColumns(settings, landscape: landscape).count == 1
        return
            padding(.horizontal, isFullWidth ? 0 : nil)
            .environment(\.isFullWidthVideoCard, isFullWidth)
    }
}
#endif

// MARK: - Accent color

extension AppSettings.AccentColorChoice {
    /// `nil` falls back to the `AccentColor` asset.
    public var color: Color? {
        switch self {
        case .system: return nil
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .mint: return .mint
        case .teal: return .teal
        case .blue: return .blue
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        }
    }

    var displayName: String {
        switch self {
        case .system: return String(localized: "Default", bundle: .module)
        case .red: return String(localized: "Red", bundle: .module)
        case .orange: return String(localized: "Orange", bundle: .module)
        case .yellow: return String(localized: "Yellow", bundle: .module)
        case .green: return String(localized: "Green", bundle: .module)
        case .mint: return String(localized: "Mint", bundle: .module)
        case .teal: return String(localized: "Teal", bundle: .module)
        case .blue: return String(localized: "Blue", bundle: .module)
        case .indigo: return String(localized: "Indigo", bundle: .module)
        case .purple: return String(localized: "Purple", bundle: .module)
        case .pink: return String(localized: "Pink", bundle: .module)
        }
    }

    /// Pre-tinted, because Picker menus re-tint template images with the current accent.
    var swatch: Image {
        #if canImport(UIKit)
        let tint = color.map { UIColor($0) } ?? UIColor(named: "AccentColor") ?? .systemBlue
        let base = UIImage(systemName: AppSymbol.colorSwatch) ?? UIImage()
        return Image(uiImage: base.withTintColor(tint, renderingMode: .alwaysOriginal))
        #else
        let tint = color.map { NSColor($0) } ?? NSColor(named: "AccentColor") ?? .systemBlue
        let base = NSImage(systemSymbolName: AppSymbol.colorSwatch, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [tint]))
        return Image(nsImage: base ?? NSImage())
        #endif
    }
}

// MARK: - DownloadAlertItem

/// Shared alert payload used by views that trigger video downloads.
struct DownloadAlertItem: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

// MARK: - Page background

#if os(iOS)
extension UIColor {
    /// Background of the app's pages: very dark gray instead of black in dark mode, and
    /// `light` in light mode.
    static func page(light: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.06, alpha: 1) : light }
    }
}
#endif

extension View {
    /// Page background for a tab or a page opened from one. `grouped` is for forms and
    /// inset lists, which are gray in light mode. Other platforms keep the system's.
    func pageBackground(grouped: Bool = false) -> some View {
        #if os(iOS)
        scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                Color(uiColor: .page(light: grouped ? .systemGroupedBackground : .systemBackground))
                    .ignoresSafeArea()
            }
        #else
        self
        #endif
    }
}

// MARK: - Video card background

extension View {
    /// Rounded surface that sets a video card apart from the page and its neighbors.
    /// `topRadius` is 0 for cards with a thumbnail across the top, which has square corners.
    func videoCardBackground(topRadius: CGFloat = 14) -> some View {
        background {
            #if os(tvOS)
            Color.secondary.opacity(0.15)
            #else
            Rectangle().fill(.background.secondary)
            #endif
        }
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: topRadius, bottomLeadingRadius: 14, bottomTrailingRadius: 14,
                topTrailingRadius: topRadius, style: .continuous
            )
        )
    }
}

// MARK: - Raised icons

extension View {
    /// Gives an icon depth: a specular highlight along the edge of `shape` and a drop shadow.
    /// `size` is the width of the icon.
    func raised(in shape: some InsettableShape, size: CGFloat) -> some View {
        overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.55), .white.opacity(0), .white.opacity(0.15)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: max(1, size / 50)
            )
        }
        .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
        .shadow(color: .black.opacity(0.25), radius: size * 0.08, y: size * 0.05)
    }
}

// MARK: - AppSymbol
//
// Single source of truth for SF Symbol names used across the app.
// Use these constants instead of raw strings in Image(systemName:) and Label(..., systemImage:).

enum AppSymbol {
    // MARK: - Navigation tabs
    static let home = "house.fill"
    static let search = "magnifyingglass"
    static let library = "square.stack.fill"
    static let channel = "person.crop.circle.fill"
    static let settings = "gearshape.fill"

    // MARK: - Navigation / chevrons
    static let chevronLeft = "chevron.left"
    static let chevronUp = "chevron.up"
    static let chevronDown = "chevron.down"

    // MARK: - Playback controls
    static let previousTrack = "backward.end.fill"
    static let nextTrack = "forward.end.fill"
    static let previousChapter = "backward.end.alt.fill"
    static let nextChapter = "forward.end.alt.fill"
    static let thumbsUp = "hand.thumbsup"
    static let thumbsDown = "hand.thumbsdown"
    static let liveChat = "message"
    static let play = "play.fill"
    static let pause = "pause.fill"
    static let skipBack10 = "gobackward.10"
    static let skipForward10 = "goforward.10"
    static let replay = "arrow.counterclockwise"
    static let captions = "captions.bubble"
    static let captionsOn = "captions.bubble.fill"
    static let transcript = "text.quote"
    static let enterFullScreen = "arrow.up.left.and.arrow.down.right"
    static let speed = "speedometer"
    static let quality = "film.stack"
    static let audioTrack = "waveform"
    static let sleepTimer = "moon.zzz"
    static let airPlay = "airplay.video"
    static let enterPiP = "pip.enter"
    static let exitPiP = "pip.exit"

    // MARK: - Actions
    static let checkmark = "checkmark"
    static let xmark = "xmark"
    static let pin = "pin.fill"
    static let sort = "arrow.up.arrow.down"
    static let xmarkCircle = "xmark.circle.fill"
    static let more = "ellipsis"
    static let moreCircle = "ellipsis.circle"
    static let addToQueue = "text.badge.plus"
    static let share = "square.and.arrow.up"
    static let shareArrow = "arrowshape.turn.up.right"
    static let copyDoc = "doc.on.doc"
    static let download = "arrow.down.to.line"
    static let downloaded = "checkmark.circle.fill"
    static let watchLater = "clock.badge"
    static let audioOnly = "waveform.circle"
    static let rename = "pencil"
    static let delete = "trash"
    static let newPlaylist = "plus.rectangle.on.rectangle"
    static let postComments = "text.bubble"

    // MARK: - Status / info
    static let alertsOn = "bell"
    static let alertsOff = "bell.slash"
    static let warning = "exclamationmark.triangle.fill"
    static let clock = "clock"
    static let views = "play.fill"
    static let questionCircle = "questionmark.circle"
    static let qrcode = "qrcode"
    static let colorSwatch = "circle.fill"

    // MARK: - Settings pages
    static let playerSettings = "play.rectangle.fill"
    static let notificationSettings = "bell.badge.fill"
    static let dislikeSettings = "hand.thumbsdown.fill"
    static let interfaceSettings = "paintbrush.fill"
    static let lock = "lock.fill"
    static let experimental = "flask.fill"
    static let info = "info.circle.fill"

    // MARK: - People / account
    static let person = "person.fill"
    static let addAccount = "person.badge.plus"
    static let personCircle = "person.crop.circle"
    static let personRectangle = "person.crop.rectangle"
    static let personCircleQuestion = "person.crop.circle.badge.questionmark"
    static let personCircleWarning = "person.crop.circle.badge.exclamationmark"

    // MARK: - Content
    static let stackLayers = "square.stack"
    static let playlist = "list.bullet.rectangle"
    static let tvMediabox = "tv.and.mediabox"
    static let tvPlay = "play.tv"
    static let tv = "tv"

    // MARK: - Shorts
    static let shortsTab = "play.square.stack.fill"
    static let thumbsUpFill = "hand.thumbsup.fill"
    static let thumbsDownFill = "hand.thumbsdown.fill"
    static let commentsFill = "text.bubble.fill"
    static let shareForward = "arrowshape.turn.up.right.fill"
    static let ellipsis = "ellipsis"
    static let playFill = "play.fill"
    static let autoScroll = "arrow.down.circle"
    static let description = "text.alignleft"
    static let saveToPlaylist = "text.badge.plus"
    static let clearScreen = "rectangle.dashed"
    static let playbackSpeed = "gauge.with.dots.needle.67percent"
    static let dontRecommendChannel = "person.slash"
    static let report = "flag"
}
