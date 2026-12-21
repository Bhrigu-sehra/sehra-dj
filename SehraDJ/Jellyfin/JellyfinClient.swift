import Foundation

enum JellyfinError: LocalizedError {
    case badURL
    case http(Int)
    case notSignedIn

    var errorDescription: String? {
        switch self {
        case .badURL: return "That server address doesn't look right."
        case .http(401): return "Jellyfin rejected the sign-in. Check the username and password."
        case .http(let code): return "The server answered with error \(code)."
        case .notSignedIn: return "You're not signed in."
        }
    }
}

/// A small hand-written Jellyfin client. Only the endpoints the app needs.
final class JellyfinClient {
    static let clientName = "Sehra DJ"
    static let clientVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"

    let baseURL: URL
    let deviceId: String
    var token: String?
    var userId: String?

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private let decoder = JSONDecoder()

    init(baseURL: URL, deviceId: String, token: String? = nil, userId: String? = nil) {
        self.baseURL = baseURL
        self.deviceId = deviceId
        self.token = token
        self.userId = userId
    }

    static func normalize(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "http://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        return URL(string: s)
    }

    // MARK: - Plumbing

    private var authHeader: String {
        var h = "MediaBrowser Client=\"\(Self.clientName)\", Device=\"iPhone\", DeviceId=\"\(deviceId)\", Version=\"\(Self.clientVersion)\""
        if let token { h += ", Token=\"\(token)\"" }
        return h
    }

    func url(_ path: String, _ query: [String: String] = [:]) -> URL {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return comps.url!
    }

    private func request(_ path: String, method: String = "GET", query: [String: String] = [:], body: Data? = nil) async throws -> Data {
        var req = URLRequest(url: url(path, query))
        req.httpMethod = method
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw JellyfinError.http(http.statusCode)
        }
        return data
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        let data = try await request(path, query: query)
        return try decoder.decode(T.self, from: data)
    }

    private func requireUser() throws -> String {
        guard let userId else { throw JellyfinError.notSignedIn }
        return userId
    }

    // MARK: - Auth

    func publicInfo() async throws -> PublicSystemInfo {
        try await get("System/Info/Public")
    }

    func signIn(username: String, password: String) async throws -> AuthResponse {
        let body = try JSONSerialization.data(withJSONObject: ["Username": username, "Pw": password])
        let data = try await request("Users/AuthenticateByName", method: "POST", body: body)
        let auth = try decoder.decode(AuthResponse.self, from: data)
        token = auth.accessToken
        userId = auth.user.id
        return auth
    }

    func signOut() async {
        _ = try? await request("Sessions/Logout", method: "POST")
    }

    // MARK: - Library

    private func itemQuery(_ extra: [String: String]) throws -> [String: String] {
        var q: [String: String] = [
            "userId": try requireUser(),
            "Recursive": "true",
            "EnableUserData": "true",
            "EnableImageTypes": "Primary",
            "ImageTypeLimit": "1",
            "Fields": "ChildCount,PrimaryImageAspectRatio"
        ]
        for (k, v) in extra { q[k] = v }
        return q
    }

    func items(_ extra: [String: String]) async throws -> [BaseItem] {
        let resp: ItemsResponse = try await get("Items", try itemQuery(extra))
        return resp.items
    }

    func albums(sortBy: String = "SortName", order: String = "Ascending", limit: Int? = nil) async throws -> [BaseItem] {
        var q = ["IncludeItemTypes": "MusicAlbum", "SortBy": sortBy, "SortOrder": order]
        if let limit { q["Limit"] = String(limit) }
        return try await items(q)
    }

    func artists() async throws -> [BaseItem] {
        let q: [String: String] = [
            "userId": try requireUser(),
            "SortBy": "SortName",
            "SortOrder": "Ascending",
            "EnableImageTypes": "Primary",
            "ImageTypeLimit": "1",
            "EnableUserData": "true"
        ]
        let resp: ItemsResponse = try await get("Artists/AlbumArtists", q)
        return resp.items
    }

    /// Every artist, including ones that only appear as featured artists. Used by search.
    func allArtists() async throws -> [BaseItem] {
        let q: [String: String] = [
            "userId": try requireUser(),
            "SortBy": "SortName",
            "EnableImageTypes": "Primary",
            "ImageTypeLimit": "1",
            "EnableUserData": "false"
        ]
        let resp: ItemsResponse = try await get("Artists", q)
        return resp.items
    }

    func playlists() async throws -> [BaseItem] {
        try await items(["IncludeItemTypes": "Playlist", "SortBy": "SortName", "SortOrder": "Ascending"])
    }

    func songs(limit: Int = 500, startIndex: Int = 0, sortBy: String = "SortName", order: String = "Ascending",
               artistId: String? = nil, favoritesOnly: Bool = false) async throws -> [BaseItem] {
        var q = ["IncludeItemTypes": "Audio", "SortBy": sortBy, "SortOrder": order,
                 "Limit": String(limit), "StartIndex": String(startIndex)]
        if let artistId { q["ArtistIds"] = artistId }
        if favoritesOnly {
            q["Filters"] = "IsFavorite"
            q["IsFavorite"] = "true"
        }
        return try await items(q)
    }

    func albumTracks(albumId: String) async throws -> [BaseItem] {
        try await items(["ParentId": albumId, "IncludeItemTypes": "Audio",
                         "SortBy": "ParentIndexNumber,IndexNumber,SortName"])
    }

    func playlistTracks(playlistId: String) async throws -> [BaseItem] {
        let q: [String: String] = [
            "userId": try requireUser(),
            "EnableUserData": "true",
            "EnableImageTypes": "Primary",
            "ImageTypeLimit": "1"
        ]
        let resp: ItemsResponse = try await get("Playlists/\(playlistId)/Items", q)
        return resp.items
    }

    func artistAlbums(artistId: String) async throws -> [BaseItem] {
        try await items(["AlbumArtistIds": artistId, "IncludeItemTypes": "MusicAlbum",
                         "SortBy": "ProductionYear,SortName", "SortOrder": "Descending"])
    }

    func artistSongs(artistId: String, limit: Int = 300) async throws -> [BaseItem] {
        try await items(["ArtistIds": artistId, "IncludeItemTypes": "Audio",
                         "SortBy": "Album,ParentIndexNumber,IndexNumber", "Limit": String(limit)])
    }

    func randomSongs(limit: Int = 200) async throws -> [BaseItem] {
        try await items(["IncludeItemTypes": "Audio", "SortBy": "Random", "Limit": String(limit)])
    }

    func recentlyPlayedSongs(limit: Int = 60) async throws -> [BaseItem] {
        try await items(["IncludeItemTypes": "Audio", "SortBy": "DatePlayed", "SortOrder": "Descending",
                         "Filters": "IsPlayed", "Limit": String(limit)])
    }

    func mostPlayedSongs(limit: Int = 400) async throws -> [BaseItem] {
        try await items(["IncludeItemTypes": "Audio", "SortBy": "PlayCount", "SortOrder": "Descending",
                         "Filters": "IsPlayed", "Limit": String(limit)])
    }

    func recentlyAddedAlbums(limit: Int = 20) async throws -> [BaseItem] {
        try await albums(sortBy: "DateCreated", order: "Descending", limit: limit)
    }

    func favorites(types: String = "MusicAlbum,Playlist,Audio", limit: Int = 50) async throws -> [BaseItem] {
        try await items(["IncludeItemTypes": types, "Filters": "IsFavorite", "SortBy": "SortName", "Limit": String(limit)])
    }

    func search(_ term: String) async throws -> [BaseItem] {
        try await items(["searchTerm": term, "IncludeItemTypes": "Audio,MusicAlbum,MusicArtist,Playlist",
                         "Limit": "60"])
    }

    func setFavorite(_ itemId: String, _ favorite: Bool) async throws {
        let uid = try requireUser()
        _ = try await request("UserFavoriteItems/\(itemId)", method: favorite ? "POST" : "DELETE", query: ["userId": uid])
    }

    func lyrics(itemId: String) async throws -> [LyricLine] {
        let resp: LyricsResponse = try await get("Audio/\(itemId)/Lyrics")
        return resp.lyrics ?? []
    }

    func item(_ id: String) async throws -> BaseItem? {
        try await items(["Ids": id]).first
    }

    func addToPlaylist(playlistId: String, itemIds: [String]) async throws {
        let uid = try requireUser()
        _ = try await request("Playlists/\(playlistId)/Items", method: "POST",
                              query: ["ids": itemIds.joined(separator: ","), "userId": uid])
    }

    func createPlaylist(name: String, itemIds: [String]) async throws {
        let uid = try requireUser()
        let body = try JSONSerialization.data(withJSONObject: ["Name": name, "Ids": itemIds, "UserId": uid, "MediaType": "Audio"])
        _ = try await request("Playlists", method: "POST", body: body)
    }

    /// Jellyfin's "Instant Mix": songs similar to this one. Used for "Start radio".
    func instantMix(itemId: String, limit: Int = 100) async throws -> [BaseItem] {
        let resp: ItemsResponse = try await get("Items/\(itemId)/InstantMix", [
            "userId": try requireUser(), "Limit": String(limit),
            "EnableImageTypes": "Primary", "ImageTypeLimit": "1", "EnableUserData": "true"
        ])
        return resp.items
    }

    /// Jellyfin takes a new image as base64 text in the request body.
    func uploadPrimaryImage(itemId: String, jpeg: Data) async throws {
        var req = URLRequest(url: url("Items/\(itemId)/Images/Primary"))
        req.httpMethod = "POST"
        req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.httpBody = jpeg.base64EncodedData()
        let (_, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw JellyfinError.http(http.statusCode)
        }
    }

    // MARK: - Account

    /// True when the signed-in user is a Jellyfin administrator (the owner).
    func isAdmin() async throws -> Bool {
        let uid = try requireUser()
        let data = try await request("Users/\(uid)")
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return ((json?["Policy"] as? [String: Any])?["IsAdministrator"] as? Bool) ?? false
    }

    /// All users on the server (id and name). Only works for administrators.
    func users() async throws -> [(id: String, name: String)] {
        let data = try await request("Users")
        let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return list.compactMap { u -> (id: String, name: String)? in
            guard let id = u["Id"] as? String else { return nil }
            return (id, u["Name"] as? String ?? "Someone")
        }
    }

    // MARK: - Small per-user storage on the server
    // Jellyfin keeps "display preferences" for each user and app, with a free-form CustomPrefs list
    // of text values. Song requests live there, so nothing new has to run on the NAS.
    // An administrator can read and write any user's copy.

    static let prefsClient = "sehradj"

    func getPrefs(_ id: String, userId: String? = nil) async throws -> [String: Any] {
        let uid = try userId ?? requireUser()
        let data = try await request("DisplayPreferences/\(id)", query: ["userId": uid, "client": Self.prefsClient])
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func setPrefs(_ id: String, _ prefs: [String: Any], userId: String? = nil) async throws {
        let uid = try userId ?? requireUser()
        let body = try JSONSerialization.data(withJSONObject: prefs)
        _ = try await request("DisplayPreferences/\(id)", method: "POST", query: ["userId": uid, "client": Self.prefsClient], body: body)
    }

    // MARK: - Media URLs

    func imageURL(itemId: String?, size: Int = 600) -> URL? {
        guard let itemId else { return nil }
        return url("Items/\(itemId)/Images/Primary", ["fillWidth": String(size), "fillHeight": String(size), "quality": "90"])
    }

    /// The universal endpoint sends the original file when iOS can play it and transcodes (HLS AAC) otherwise.
    func streamURL(itemId: String) -> URL {
        url("Audio/\(itemId)/universal", [
            "UserId": userId ?? "",
            "DeviceId": deviceId,
            "api_key": token ?? "",
            "Container": "mp3,aac,m4a|aac,m4b|aac,flac,alac,m4a|alac,wav,aiff,aif",
            "TranscodingContainer": "ts",
            "TranscodingProtocol": "hls",
            "AudioCodec": "aac",
            "MaxStreamingBitrate": "320000000",
            "EnableRedirection": "true",
            "EnableRemoteMedia": "false"
        ])
    }

    // MARK: - Playback reporting

    private func report(_ path: String, _ body: [String: Any]) async {
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        _ = try? await request(path, method: "POST", body: data)
    }

    func reportStart(itemId: String, positionTicks: Int64, paused: Bool) async {
        await report("Sessions/Playing", ["ItemId": itemId, "PositionTicks": positionTicks, "IsPaused": paused,
                                          "CanSeek": true, "PlayMethod": "DirectStream"])
    }

    func reportProgress(itemId: String, positionTicks: Int64, paused: Bool) async {
        await report("Sessions/Playing/Progress", ["ItemId": itemId, "PositionTicks": positionTicks, "IsPaused": paused,
                                                   "CanSeek": true, "PlayMethod": "DirectStream", "EventName": "timeupdate"])
    }

    func reportStopped(itemId: String, positionTicks: Int64) async {
        await report("Sessions/Playing/Stopped", ["ItemId": itemId, "PositionTicks": positionTicks])
    }
}
