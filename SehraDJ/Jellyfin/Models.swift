import Foundation

/// A single item from Jellyfin. Albums, artists, playlists and songs all come back in this shape.
struct BaseItem: Codable, Identifiable, Hashable {
    let id: String
    let name: String?
    let type: String?
    let album: String?
    let albumId: String?
    let albumArtist: String?
    let artists: [String]?
    let artistItems: [NameId]?
    let albumArtists: [NameId]?
    let runTimeTicks: Int64?
    let indexNumber: Int?
    let parentIndexNumber: Int?
    let productionYear: Int?
    let childCount: Int?
    let imageTags: [String: String]?
    let albumPrimaryImageTag: String?
    let userData: UserItemData?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case type = "Type"
        case album = "Album"
        case albumId = "AlbumId"
        case albumArtist = "AlbumArtist"
        case artists = "Artists"
        case artistItems = "ArtistItems"
        case albumArtists = "AlbumArtists"
        case runTimeTicks = "RunTimeTicks"
        case indexNumber = "IndexNumber"
        case parentIndexNumber = "ParentIndexNumber"
        case productionYear = "ProductionYear"
        case childCount = "ChildCount"
        case imageTags = "ImageTags"
        case albumPrimaryImageTag = "AlbumPrimaryImageTag"
        case userData = "UserData"
    }

    var title: String { name ?? "Unknown" }

    var artistLine: String {
        if let a = artists, !a.isEmpty { return a.joined(separator: ", ") }
        if let a = albumArtist, !a.isEmpty { return a }
        return "Unknown artist"
    }

    var duration: TimeInterval? {
        guard let t = runTimeTicks else { return nil }
        return TimeInterval(t) / 10_000_000
    }

    /// The item whose Primary image best represents this one (songs fall back to their album).
    var imageItemId: String? {
        if imageTags?["Primary"] != nil { return id }
        if albumPrimaryImageTag != nil, let albumId { return albumId }
        if type == "Audio" { return albumId }
        return id
    }

    var isFavorite: Bool { userData?.isFavorite ?? false }

    /// A minimal artist item, enough to open the artist page.
    static func artist(id: String, name: String?) -> BaseItem {
        BaseItem(id: id, name: name, type: "MusicArtist", album: nil, albumId: nil, albumArtist: nil, artists: nil,
                 artistItems: nil, albumArtists: nil, runTimeTicks: nil, indexNumber: nil, parentIndexNumber: nil,
                 productionYear: nil, childCount: nil, imageTags: ["Primary": ""], albumPrimaryImageTag: nil, userData: nil)
    }
}

struct NameId: Codable, Hashable {
    let name: String?
    let id: String
    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case id = "Id"
    }
}

struct UserItemData: Codable, Hashable {
    let isFavorite: Bool?
    let playCount: Int?
    let lastPlayedDate: String?
    enum CodingKeys: String, CodingKey {
        case isFavorite = "IsFavorite"
        case playCount = "PlayCount"
        case lastPlayedDate = "LastPlayedDate"
    }
}

struct ItemsResponse: Codable {
    let items: [BaseItem]
    let totalRecordCount: Int?
    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

struct AuthResponse: Codable {
    let accessToken: String
    let user: AuthUser
    enum CodingKeys: String, CodingKey {
        case accessToken = "AccessToken"
        case user = "User"
    }
}

struct AuthUser: Codable {
    let id: String
    let name: String?
    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
    }
}

struct PublicSystemInfo: Codable {
    let serverName: String?
    let version: String?
    enum CodingKeys: String, CodingKey {
        case serverName = "ServerName"
        case version = "Version"
    }
}

/// What the player keeps for each song. Small and Codable so the queue can be saved for "Continue".
struct Track: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let album: String?
    let albumId: String?
    let imageItemId: String?
    let duration: TimeInterval?

    init(item: BaseItem) {
        id = item.id
        title = item.title
        artist = item.artistLine
        album = item.album
        albumId = item.albumId
        imageItemId = item.imageItemId
        duration = item.duration
    }
}

struct LyricsResponse: Codable {
    let lyrics: [LyricLine]?
    enum CodingKeys: String, CodingKey {
        case lyrics = "Lyrics"
    }
}

struct LyricLine: Codable, Hashable {
    let text: String?
    let start: Int64?
    enum CodingKeys: String, CodingKey {
        case text = "Text"
        case start = "Start"
    }
    var startSeconds: TimeInterval? { start.map { TimeInterval($0) / 10_000_000 } }
}
