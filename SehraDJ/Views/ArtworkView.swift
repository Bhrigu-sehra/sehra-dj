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
        let req = URLRequest(url: url)
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              let img = UIImage(data: data) else {
            // Never keep a failure (like "no image yet"), so a photo added later shows up.
            session.configuration.urlCache?.removeCachedResponse(for: req)
            return nil
        }
        memory.setObject(img, forKey: url as NSURL)
        return img
    }

    func clearMemory() {
        memory.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }
}

struct ArtworkView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.theme) private var theme
    let itemId: String?
    var size: Int = 400
    var cornerRadius: CGFloat = 12
    var circle = false
    /// For artists: if Jellyfin has no photo, show the one Deezer has for this name.
    var fallbackArtistName: String? = nil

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
            if let img = await ImageCache.shared.load(url) {
                image = img
            } else if let name = fallbackArtistName,
                      let alt = await ArtistPhotos.shared.photoURL(for: name) {
                image = await ImageCache.shared.load(alt)
            }
        }
    }
}
