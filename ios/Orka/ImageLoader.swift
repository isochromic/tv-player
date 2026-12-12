import SwiftUI

/// Keeps channel and team logos in memory so scrolling back to them is instant (AsyncImage
/// reloads every time a row reappears). Images are downloaded and decoded off the main thread.
@MainActor
final class ImageLoader {
    static let shared = ImageLoader()

    private let cache = NSCache<NSURL, PlatformImage>()
    private var inflight: [URL: Task<PlatformImage?, Never>] = [:]
    private var failed = Set<URL>()

    private init() {
        cache.countLimit = 800
    }

    func cached(_ url: URL) -> PlatformImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL) async -> PlatformImage? {
        if let hit = cached(url) { return hit }
        if failed.contains(url) { return nil }
        if let running = inflight[url] { return await running.value }
        let task = Task.detached(priority: .utility) { () -> PlatformImage? in
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  let image = PlatformImage(data: data) else { return nil }
            #if canImport(UIKit)
            // Movie posters often arrive at full size; shrink them so long shelves stay light.
            let w = image.size.width * image.scale
            if w > 500, image.size.width > 0 {
                let target = CGSize(width: 400, height: (400 * image.size.height / image.size.width).rounded())
                if let small = image.preparingThumbnail(of: target) { return small }
            }
            return image.preparingForDisplay() ?? image
            #else
            return image
            #endif
        }
        inflight[url] = task
        let image = await task.value
        inflight[url] = nil
        if let image {
            cache.setObject(image, forKey: url as NSURL)
        } else {
            failed.insert(url) // a broken logo link isn't retried while the app is open
        }
        return image
    }
}

/// A remote image with a placeholder, backed by ImageLoader.
struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    /// Fill the frame (posters) instead of fitting inside it (logos).
    var fill = false
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var loaded: PlatformImage?

    var body: some View {
        let image = loaded ?? url.flatMap { ImageLoader.shared.cached($0) }
        Group {
            if let image {
                Image(platformImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url, loaded == nil else { return }
            loaded = await ImageLoader.shared.load(url)
        }
    }
}
