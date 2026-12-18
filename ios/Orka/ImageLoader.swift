import SwiftUI
import OrkaCore

/// Keeps channel and team logos in memory so scrolling back to them is instant (AsyncImage
/// reloads every time a row reappears). Images are downloaded and decoded off the main thread.
@MainActor
final class ImageLoader {
    static let shared = ImageLoader()

    private let cache = NSCache<NSURL, PlatformImage>()
    private var inflight: [URL: Task<PlatformImage?, Never>] = [:]
    private var failed = Set<URL>()
    /// Logos checked for contrast on the dark logo tile (`LogoContrast`): true = draw it white.
    private var lightNeeded: [URL: Bool] = [:]

    private init() {
        cache.countLimit = 800
    }

    func cached(_ url: URL) -> PlatformImage? { cache.object(forKey: url as NSURL) }

    /// Whether this logo is too dark for the dark logo tile (under 3:1, WCAG AA for graphics), so it should
    /// be drawn white. Checked once per logo on a 32×32 copy (well under a millisecond), then remembered.
    func needsLightVersion(_ url: URL, _ image: PlatformImage) -> Bool {
        if let known = lightNeeded[url] { return known }
        let result = Self.tooDark(image)
        lightNeeded[url] = result
        return result
    }

    private static func tooDark(_ image: PlatformImage) -> Bool {
        #if canImport(UIKit)
        guard let cg = image.cgImage else { return false }
        #else
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
        #endif
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn && LogoContrast.needsLightVersion(rgba: pixels, premultiplied: true)
    }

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
    /// Logos: draw a logo that's too dark for the dark tile in white (`ImageLoader.needsLightVersion`).
    var whiteIfDark = false
    @ViewBuilder var placeholder: () -> Placeholder
    /// The picture and the address it came from: when a reused view gets a new address (a list re-sorted under it),
    /// the old picture must not stay (Alex, Dec 2026: sorting changed the titles but not the posters).
    @State private var loaded: (url: URL, image: PlatformImage)?

    var body: some View {
        let mine = loaded.flatMap { $0.url == url ? $0.image : nil }
        let image = mine ?? url.flatMap { ImageLoader.shared.cached($0) }
        Group {
            if let image {
                if whiteIfDark, let url, ImageLoader.shared.needsLightVersion(url, image) {
                    Image(platformImage: image)
                        .renderingMode(.template)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .foregroundStyle(Color.white.opacity(0.92))
                } else {
                    Image(platformImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
                }
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { loaded = nil; return }
            if loaded?.url == url { return }
            if let image = await ImageLoader.shared.load(url), !Task.isCancelled { loaded = (url, image) }
        }
    }
}
