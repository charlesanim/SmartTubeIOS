import SmartTubeIOSCore
import SwiftUI

// MARK: - ScrubOverlay

/// What appears above the progress bar during a drag: the frame at the finger with its time and
/// chapter, and the graph of the most replayed parts. It is as wide as the bar and stands on it.
struct ScrubOverlay: View {
    private static let previewSize = CGSize(width: 160, height: 90)
    private static let graphHeight: CGFloat = 32

    let vm: PlaybackViewModel
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            preview
                .frame(width: Self.previewSize.width)
                .offset(x: previewOffset)
            if let heatmap = vm.heatmap {
                graph(heatmap)
            }
        }
        .frame(width: width, alignment: .leading)
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var progress: CGFloat {
        vm.duration > 0 ? min(max(vm.scrubTime / vm.duration, 0), 1) : 0
    }

    /// Centred on the finger, but never past the ends of the bar.
    private var previewOffset: CGFloat {
        min(max(width * progress - Self.previewSize.width / 2, 0), max(width - Self.previewSize.width, 0))
    }

    // MARK: - Preview

    private var preview: some View {
        VStack(spacing: 4) {
            if let image = vm.scrubPreview.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.8), lineWidth: 1) }
                    .frame(width: Self.previewSize.width, height: Self.previewSize.height, alignment: .bottom)
            }
            VStack(spacing: 1) {
                if isMostReplayed {
                    Text("Most replayed", bundle: .module)
                        .font(.caption2.weight(.semibold))
                }
                if let chapter = vm.chapters.last(where: { $0.startTime <= vm.scrubTime }) {
                    Text(chapter.title)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                }
                Text(formatDuration(vm.scrubTime))
                    .font(.caption.weight(.semibold).monospacedDigit())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var isMostReplayed: Bool { vm.heatmap?.mostReplayed?.contains(vm.scrubTime) == true }

    // MARK: - Graph

    private func graph(_ heatmap: Heatmap) -> some View {
        let shape = HeatmapShape(heatmap: heatmap, duration: vm.duration)
        return ZStack(alignment: .leading) {
            shape.fill(.white.opacity(0.35))
            shape.fill(.white.opacity(0.45))
                .mask(alignment: .leading) { Rectangle().frame(width: width * progress) }
        }
        .frame(width: width, height: Self.graphHeight)
    }
}

// MARK: - HeatmapShape

/// The graph as a hilly area that fills the frame from below.
struct HeatmapShape: Shape {
    let heatmap: Heatmap
    let duration: TimeInterval

    func path(in rect: CGRect) -> Path {
        guard duration > 0, let first = heatmap.points.first, let last = heatmap.points.last else { return Path() }
        func position(_ point: Heatmap.Point) -> CGPoint {
            CGPoint(
                x: rect.minX + rect.width * min(max(point.time / duration, 0), 1),
                y: rect.maxY - rect.height * point.intensity)
        }
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            var previous = CGPoint(x: rect.minX, y: position(first).y)
            path.addLine(to: previous)
            // Each point bends the line towards itself; the line passes halfway between them.
            for point in heatmap.points {
                let current = position(point)
                path.addQuadCurve(
                    to: CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2), control: previous)
                previous = current
            }
            path.addLine(to: previous)
            path.addLine(to: CGPoint(x: rect.maxX, y: position(last).y))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}
