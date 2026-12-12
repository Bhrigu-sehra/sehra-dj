import Foundation

/// Finds artist photos that Jellyfin doesn't have, using Deezer's free public API
/// (no key needed, and it covers Punjabi and other regional artists well).
/// Found photos are uploaded to Jellyfin so every app sees them, and remembered on the phone as a fallback.
@MainActor
final class ArtistPhotos: ObservableObject {
    static let shared = ArtistPhotos()

    @Published private(set) var running = false
    @Published private(set) var lastResult: String?

    private var urls: [String: String] = [:]      // lowercased artist name -> Deezer photo URL ("" = none found)
    private let storeKey = "deezerArtistPhotos"
    private let lastRunKey = "artistPhotosLastRun"

    private init() {
        urls = (UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String]) ?? [:]
    }

    /// The remembered Deezer photo for an artist, looking it up if we haven't yet.
    func photoURL(for name: String) async -> URL? {
        let key = name.lowercased()
        if let s = urls[key] { return s.isEmpty ? nil : URL(string: s) }
        let found = await Self.lookup(name)
        urls[key] = found?.absoluteString ?? ""
        UserDefaults.standard.set(urls, forKey: storeKey)
        return found
    }

    /// Runs at most once a day on its own, or any time from Settings.
    func fixMissingIfDue(client: JellyfinClient) {
        let last = UserDefaults.standard.double(forKey: lastRunKey)
        guard Date().timeIntervalSince1970 - last > 24 * 3600 else { return }
        Task { await fixMissing(client: client) }
    }

    /// Looks up every album artist with no photo in Jellyfin and uploads what Deezer has.
    func fixMissing(client: JellyfinClient) async {
        guard !running else { return }
        running = true
        lastResult = nil
        defer { running = false }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastRunKey)

        guard let artists = try? await client.artists() else {
            lastResult = "Couldn't reach your server."
            return
        }
        let missing = artists.filter { $0.imageTags?["Primary"] == nil && $0.name != nil }
        var uploaded = 0, notFound = 0, failed = 0
        for artist in missing {
            guard let name = artist.name, let url = await photoURL(for: name) else { notFound += 1; continue }
            guard let (data, resp) = try? await URLSession.shared.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 1000 else { failed += 1; continue }
            do {
                try await client.uploadPrimaryImage(itemId: artist.id, jpeg: data)
                uploaded += 1
            } catch {
                failed += 1
            }
        }
        if missing.isEmpty {
            lastResult = "Every artist already has a photo."
        } else {
            var parts = ["Added \(uploaded) of \(missing.count) missing photos."]
            if notFound > 0 { parts.append("\(notFound) not found on Deezer.") }
            if failed > 0 { parts.append("\(failed) couldn't be saved to Jellyfin (your Jellyfin user needs to be an admin).") }
            lastResult = parts.joined(separator: " ")
        }
        if uploaded > 0 { ImageCache.shared.clearMemory() }
    }

    private struct SearchResponse: Decodable {
        struct Artist: Decodable {
            let name: String
            let picture_xl: String?
            let picture_big: String?
            let nb_fan: Int?
        }
        let data: [Artist]
    }

    private static func lookup(_ name: String) async -> URL? {
        var comps = URLComponents(string: "https://api.deezer.com/search/artist")!
        comps.queryItems = [URLQueryItem(name: "q", value: name), URLQueryItem(name: "limit", value: "5")]
        guard let url = comps.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let resp = try? JSONDecoder().decode(SearchResponse.self, from: data) else { return nil }
        func norm(_ s: String) -> String {
            s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
                .filter { $0.isLetter || $0.isNumber }
        }
        let target = norm(name)
        // Prefer an exact name match; otherwise the most popular result whose name contains ours.
        let candidates = resp.data.filter { norm($0.name) == target }
        let pick = candidates.max { ($0.nb_fan ?? 0) < ($1.nb_fan ?? 0) }
            ?? resp.data.filter { norm($0.name).contains(target) || target.contains(norm($0.name)) }
                .max { ($0.nb_fan ?? 0) < ($1.nb_fan ?? 0) }
        guard let s = pick?.picture_xl ?? pick?.picture_big,
              !s.contains("/artist//") else { return nil } // Deezer's grey placeholder
        return URL(string: s)
    }
}
