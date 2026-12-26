import Foundation

// MARK: - Heatmap

/// How often viewers replayed each part of a video: YouTube's "most replayed" graph.
public struct Heatmap: Sendable, Codable, Equatable {

    public struct Point: Sendable, Codable, Equatable {
        /// The middle of the part, in seconds.
        public let time: TimeInterval
        /// From 0, the least replayed, to 1.
        public let intensity: Double

        public init(time: TimeInterval, intensity: Double) {
            self.time = time
            self.intensity = intensity
        }
    }

    /// In order of time.
    public let points: [Point]
    /// The part that YouTube labels "Most replayed", in seconds.
    public let mostReplayed: ClosedRange<TimeInterval>?

    public init(points: [Point], mostReplayed: ClosedRange<TimeInterval>? = nil) {
        self.points = points
        self.mostReplayed = mostReplayed
    }

    /// Reads the graph from a WEB `/next` response. Videos with few views have none.
    init?(nextResponse json: [String: Any]) {
        let batch = (json["frameworkUpdates"] as? [String: Any])?["entityBatchUpdate"] as? [String: Any]
        let lists = (batch?["mutations"] as? [[String: Any]] ?? []).compactMap { mutation in
            ((mutation["payload"] as? [String: Any])?["macroMarkersListEntity"] as? [String: Any])?["markersList"]
                as? [String: Any]
        }
        guard let list = lists.first(where: { $0["markerType"] as? String == "MARKER_TYPE_HEATMAP" }) else {
            return nil
        }
        let points = (list["markers"] as? [[String: Any]] ?? []).compactMap { marker -> Point? in
            guard let start = Self.seconds(marker["startMillis"]), let length = Self.seconds(marker["durationMillis"]),
                let intensity = (marker["intensityScoreNormalized"] as? NSNumber)?.doubleValue
            else { return nil }
            return Point(time: start + length / 2, intensity: min(max(intensity, 0), 1))
        }
        guard points.count > 1 else { return nil }
        self.points = points.sorted { $0.time < $1.time }

        let decorations = (list["markersDecoration"] as? [String: Any])?["timedMarkerDecorations"] as? [[String: Any]]
        if let peak = decorations?.first, let start = Self.seconds(peak["visibleTimeRangeStartMillis"]),
            let end = Self.seconds(peak["visibleTimeRangeEndMillis"]), start <= end
        {
            mostReplayed = start...end
        } else {
            mostReplayed = nil
        }
    }

    /// YouTube writes milliseconds both as numbers and as text.
    private static func seconds(_ value: Any?) -> TimeInterval? {
        let milliseconds = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap { Double($0) }
        return milliseconds.map { $0 / 1000 }
    }
}
