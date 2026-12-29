import Foundation

/// A song someone asked for. Same format as the desktop app's requests.ts.
///
/// Each person's requests are saved on the Jellyfin server under their own account
/// (display preferences "sehradj-requests", key "requests", a JSON list). The owner's
/// account is a Jellyfin administrator, so the owner's app can read everyone's list
/// and mark a request as added.
struct SongRequest: Codable, Identifiable, Hashable {
    var id: String
    var song: String
    var artist: String?
    var note: String?
    var at: String
    var status: String          // "waiting" or "added"

    // Filled in when reading, never saved.
    var by: String?
    var userId: String?

    enum CodingKeys: String, CodingKey { case id, song, artist, note, at, status }

    var isAdded: Bool { status == "added" }

    var date: Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: at) ?? ISO8601DateFormatter().date(from: at)
    }
}

enum SongRequests {
    private static let prefsId = "sehradj-requests"
    private static let key = "requests"

    private static func parse(_ prefs: [String: Any]) -> [SongRequest] {
        guard let custom = prefs["CustomPrefs"] as? [String: Any],
              let text = custom[key] as? String,
              let data = text.data(using: .utf8),
              let list = try? JSONDecoder().decode([SongRequest].self, from: data) else { return [] }
        return list.filter { !$0.id.isEmpty && !$0.song.isEmpty }
    }

    private static func update(_ client: JellyfinClient, userId: String?, _ change: ([SongRequest]) -> [SongRequest]) async throws {
        var prefs = try await client.getPrefs(prefsId, userId: userId)
        let list = change(parse(prefs))
        let enc = JSONEncoder()
        let text = String(data: try enc.encode(list), encoding: .utf8) ?? "[]"
        var custom = prefs["CustomPrefs"] as? [String: Any] ?? [:]
        custom[key] = text
        prefs["CustomPrefs"] = custom
        try await client.setPrefs(prefsId, prefs, userId: userId)
    }

    static func send(_ client: JellyfinClient, song: String, artist: String, note: String) async throws {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let trimmed = { (s: String) -> String? in
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        let r = SongRequest(id: UUID().uuidString.lowercased(), song: song.trimmingCharacters(in: .whitespacesAndNewlines),
                            artist: trimmed(artist), note: trimmed(note), at: f.string(from: Date()), status: "waiting")
        try await update(client, userId: nil) { [r] + $0 }
    }

    /// Your own requests, or everybody's when you are the owner (administrator).
    static func load(_ client: JellyfinClient, admin: Bool, myName: String) async throws -> [SongRequest] {
        let people: [(id: String, name: String)]
        if admin {
            people = try await client.users()
        } else {
            people = [(client.userId ?? "", myName)]
        }
        var all: [SongRequest] = []
        for p in people {
            guard let prefs = try? await client.getPrefs(prefsId, userId: p.id) else { continue }
            all += parse(prefs).map { r in
                var r = r
                r.by = p.name
                r.userId = p.id
                return r
            }
        }
        return all.sorted { a, b in
            a.status == b.status ? a.at > b.at : !a.isAdded
        }
    }

    static func setStatus(_ client: JellyfinClient, _ r: SongRequest, added: Bool) async throws {
        try await update(client, userId: r.userId) { list in
            list.map { x in
                var x = x
                if x.id == r.id { x.status = added ? "added" : "waiting" }
                return x
            }
        }
    }

    static func delete(_ client: JellyfinClient, _ r: SongRequest) async throws {
        try await update(client, userId: r.userId) { $0.filter { $0.id != r.id } }
    }
}
