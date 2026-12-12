import SwiftUI
import UIKit

/// Memory + disk cached image loading. URLCache handles disk; NSCache keeps decoded images.
final class ImageCache {
    static let shared = ImageCache()
    private let memory = NSCache<NSURL, UIImage>()
    private let session: URLSession

    private init() {
        memory.countLimit = 400
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 30 * 1024 * 1024, diskCapacity: 300 * 1024 * 1024)
        config.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: config)
    }

    func cached(_ url: URL) -> UIImage? { memory.object(forKey: url as NSURL) }

    func load(_ url: URL) async -> UIImage? {
        if let img = cached(url) { return img }
        guard let (data, _) = try? await session.data(from: url), let img = UIImage(data: data) else { return nil }
        memory.setObject(img, forKey: url as NSURL)
        return img
    }
}

struct ArtworkView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.theme) private var theme
    let itemId: String?
    var size: Int = 400
    var cornerRadius: CGFloat = 12
    var circle = false

    @State private var image: UIImage?

    private var url: URL? { session.client?.imageURL(itemId: itemId, size: size) }

    var body: some View {
        // Color.clear takes exactly the size it's given; the image fills it and gets cropped to it,
        // so wide covers (like video thumbnails) never spill out over their neighbours.
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        theme.cardStrong
                        Image(systemName: "music.note")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(theme.subtext)
                    }
                }
            }
            .clipped()
            .clipShape(circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)))
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = ImageCache.shared.cached(url) { image = hit; return }
            image = nil
            image = await ImageCache.shared.load(url)
        }
    }
}
