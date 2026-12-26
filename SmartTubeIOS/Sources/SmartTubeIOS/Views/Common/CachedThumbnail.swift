import SwiftUI

// MARK: - CachedThumbnail

/// Video thumbnail that fills its frame, from `ImageStore.thumbnails`. Shows the first of
/// `urls` that loads, and a gray area until then. Clip it to the frame.
struct CachedThumbnail: View {
    static let defaultPlaceholder = Color.secondary.opacity(0.2)

    let urls: [URL]
    var placeholder = Self.defaultPlaceholder
    @State private var loaded: (urls: [URL], image: CGImage)?

    private var image: CGImage? {
        if let loaded, loaded.urls == urls { return loaded.image }
        return urls.lazy.compactMap { ImageStore.thumbnails.imageInMemory($0) }.first
    }

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(placeholder)
            }
        }
        .task(id: urls) {
            for url in urls {
                let image = await ImageStore.thumbnails.load(url)
                if Task.isCancelled { return }
                if let image {
                    loaded = (urls, image)
                    return
                }
            }
        }
    }
}
