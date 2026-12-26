import CoreGraphics

// MARK: - VideoZoom

/// How far the viewer has zoomed into the video, and which part of it they look at.
struct VideoZoom: Equatable {
    static let maxScale: CGFloat = 5
    /// A pinch that ends this close to an unzoomed or screen-filling picture settles on it.
    private static let snapDistance: CGFloat = 0.08

    private(set) var scale: CGFloat = 1
    /// How far the picture's centre is from the centre of its area.
    private(set) var offset = CGSize.zero

    var isZoomed: Bool { scale > 1 }

    /// The area the video plays in, and the picture in it, which may have bars around it.
    struct Area {
        let size: CGSize
        let picture: CGSize

        /// `videoAspect` is width / height, nil while unknown. `isFilled` says whether the video is
        /// cropped to fill the area instead of having bars.
        init(size: CGSize, videoAspect: CGFloat?, isFilled: Bool) {
            self.size = size
            if let videoAspect, videoAspect > 0, !isFilled {
                picture = CGSize(
                    width: min(size.width, size.height * videoAspect),
                    height: min(size.height, size.width / videoAspect))
            } else {
                picture = size
            }
        }

        /// The zoom at which the bars are gone.
        var fillScale: CGFloat {
            guard picture.width > 0, picture.height > 0 else { return 1 }
            return max(size.width / picture.width, size.height / picture.height)
        }
    }

    /// Zooms by `factor` around `point`, measured from the area's top left corner. `movement` is how far
    /// the fingers have moved to get there.
    mutating func pinch(by factor: CGFloat, around point: CGPoint, movedBy movement: CGSize = .zero, in area: Area) {
        let newScale = min(max(scale * factor, 1), Self.maxScale)
        let change = newScale / scale
        let x = point.x - area.size.width / 2
        let y = point.y - area.size.height / 2
        let previousX = x - movement.width
        let previousY = y - movement.height
        scale = newScale
        // What is under the fingers stays there.
        setOffset(
            CGSize(
                width: x - (previousX - offset.width) * change, height: y - (previousY - offset.height) * change),
            in: area)
    }

    mutating func pan(by translation: CGSize, in area: Area) {
        setOffset(
            CGSize(width: offset.width + translation.width, height: offset.height + translation.height), in: area)
    }

    mutating func endPinch(in area: Area) {
        if scale < 1 + Self.snapDistance {
            self = VideoZoom()
        } else if abs(scale / area.fillScale - 1) < Self.snapDistance {
            scale = min(area.fillScale, Self.maxScale)
            setOffset(offset, in: area)
        }
    }

    /// Keeps the picture's edges at or beyond the area's, and centres it where it is smaller.
    private mutating func setOffset(_ new: CGSize, in area: Area) {
        let limitX = max((area.picture.width * scale - area.size.width) / 2, 0)
        let limitY = max((area.picture.height * scale - area.size.height) / 2, 0)
        offset = CGSize(
            width: min(max(new.width, -limitX), limitX), height: min(max(new.height, -limitY), limitY))
    }
}
