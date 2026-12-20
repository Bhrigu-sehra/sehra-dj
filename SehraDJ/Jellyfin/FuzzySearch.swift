import Foundation

/// Forgiving search, the same rules as the desktop app's fuzzy.ts.
///
/// Jellyfin's own search only finds exact pieces of a name, so "8asle" never finds "8 Asle"
/// and "pyar" never finds "Pyaar". Here every name is boiled down a few ways and compared:
///   1. squashed: lower case, no accents, no spaces or punctuation   ("8 Asle" -> "8asle")
///   2. words: every word you type starts a word in the song, artist or album, in any order
///   3. sound: a rough spelling-free key for Punjabi and Hindi names  ("Pyaar", "Piyar" -> "piar")
///   4. typos: up to 1 to 3 wrong letters, depending on how long the search is
enum Fuzzy {
    private static func folded(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
    }

    static func squash(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in folded(s).unicodeScalars where CharacterSet.alphanumerics.contains(u) { out.append(u) }
        return String(out)
    }

    static func words(_ s: String) -> [String] {
        folded(s).unicodeScalars
            .split { !CharacterSet.alphanumerics.contains($0) }
            .map { String(String.UnicodeScalarView($0)) }
    }

    private static let soundRules: [(String, String)] = [
        ("ph", "f"), ("kh", "k"), ("gh", "g"), ("bh", "b"), ("dh", "d"), ("th", "t"), ("jh", "j"),
        ("sh", "s"), ("ch", "c"), ("ck", "k"), ("q", "k"), ("z", "j"), ("w", "v"), ("x", "ks"),
        ("ee", "i"), ("oo", "u"), ("ou", "u"), ("au", "o"), ("ai", "e"), ("ei", "e"), ("y", "i"),
    ]

    /// A rough "how it sounds" key, so different English spellings of the same Punjabi word match.
    static func sound(_ squashed: String) -> String {
        var s = squashed
        for (from, to) in soundRules { s = s.replacingOccurrences(of: from, with: to) }
        var out = ""
        var last: Character?
        for (i, c) in s.enumerated() {
            if i > 0 && c == "h" { continue }
            if c == last { continue }
            out.append(c)
            last = c
        }
        return out
    }

    /// Fewest letter changes needed to find `needle` somewhere inside `hay` (Sellers' algorithm).
    static func editDistanceInside(_ needle: [UInt32], _ hay: [UInt32], limit: Int) -> Int {
        let m = needle.count
        if m == 0 { return 0 }
        var prev = Array(0...m)
        var cur = Array(repeating: 0, count: m + 1)
        var best = prev[m]
        for c in hay {
            cur[0] = 0
            for i in 1...m {
                let cost = needle[i - 1] == c ? 0 : 1
                cur[i] = min(prev[i - 1] + cost, prev[i] + 1, cur[i - 1] + 1)
            }
            if cur[m] < best { best = cur[m] }
            swap(&prev, &cur)
        }
        return best <= limit ? best : limit + 1
    }

    static func codes(_ s: String) -> [UInt32] { s.unicodeScalars.map { $0.value } }

    static func typoLimit(_ len: Int) -> Int {
        if len <= 4 { return 0 }
        if len <= 7 { return 1 }
        if len <= 11 { return 2 }
        return 3
    }

    struct Prepared {
        let squashed: String
        let sound: String
        let words: [String]
        let squashedCodes: [UInt32]
        let soundCodes: [UInt32]

        init(_ s: String?) {
            let sq = Fuzzy.squash(s ?? "")
            squashed = sq
            sound = Fuzzy.sound(sq)
            words = Fuzzy.words(s ?? "")
            squashedCodes = Fuzzy.codes(sq)
            soundCodes = Fuzzy.codes(sound)
        }
    }

    struct Query {
        let p: Prepared
        let limit: Int
        let soundLimit: Int
        init(_ text: String) {
            p = Prepared(text)
            limit = Fuzzy.typoLimit(p.squashed.count)
            soundLimit = Fuzzy.typoLimit(p.sound.count)
        }
    }

    /// 0 means no match. Higher is better, 100 is an exact match.
    static func score(_ q: Query, _ f: Prepared) -> Double {
        let qs = q.p.squashed
        if qs.isEmpty || f.squashed.isEmpty { return 0 }
        if f.squashed == qs { return 100 }
        if f.squashed.hasPrefix(qs) { return 92 }
        if f.squashed.contains(qs) { return 82 }
        if q.p.words.count > 1 && q.p.words.allSatisfy({ w in f.words.contains { $0.hasPrefix(w) } }) { return 78 }
        if qs.count < 3 { return 0 }
        if f.sound == q.p.sound { return 74 }
        if f.sound.contains(q.p.sound) { return 68 }
        if q.limit > 0 {
            let d = editDistanceInside(q.p.squashedCodes, f.squashedCodes, limit: q.limit)
            if d <= q.limit { return Double(60 - d * 8) }
        }
        if q.soundLimit > 0 {
            let d = editDistanceInside(q.p.soundCodes, f.soundCodes, limit: q.soundLimit)
            if d <= q.soundLimit { return Double(52 - d * 8) }
        }
        return 0
    }

    private static func wordMatches(_ w: String, _ fw: String, loose: Bool) -> Bool {
        if fw.hasPrefix(w) { return true }
        if !loose || w.count < 3 { return false }
        if sound(fw).hasPrefix(sound(w)) { return true }
        return w.count >= 4 && editDistanceInside(codes(w), codes(fw), limit: 1) <= 1
    }

    /// Every word of the search matches the start of some word of the name, artist or album, in any order.
    static func scoreWordsAcross(_ q: Query, _ fields: [Prepared]) -> Double {
        guard q.p.words.count > 1 else { return 0 }
        let all = fields.flatMap { $0.words }
        if q.p.words.allSatisfy({ w in all.contains { wordMatches(w, $0, loose: false) } }) { return 72 }
        if q.p.words.allSatisfy({ w in all.contains { wordMatches(w, $0, loose: true) } }) { return 62 }
        return 0
    }
}

/// Keeps a light copy of every song, album, artist and playlist name so search can be forgiving.
/// Loaded once after sign-in and refreshed every 10 minutes.
@MainActor
final class SearchIndex {
    static let shared = SearchIndex()

    struct Entry {
        let item: BaseItem
        let fields: [Fuzzy.Prepared]
        let weights: [Double]
    }

    private(set) var entries: [Entry] = []
    private var loadedAt = Date.distantPast
    private weak var loadedFor: JellyfinClient?
    private var loading: Task<Void, Never>?

    var ready: Bool { !entries.isEmpty }

    /// Starts (or reuses) a load. Safe to call often.
    func warm(_ client: JellyfinClient) async {
        if loadedFor === client && Date().timeIntervalSince(loadedAt) < 600 { return }
        if let loading { await loading.value; return }
        let t = Task { await self.load(client) }
        loading = t
        await t.value
        loading = nil
    }

    private func load(_ client: JellyfinClient) async {
        do {
            var all: [BaseItem] = []
            let page = 5000
            var start = 0
            while true {
                let batch = try await client.items(["IncludeItemTypes": "Audio", "SortBy": "SortName",
                                                    "Limit": String(page), "StartIndex": String(start)])
                all += batch
                if batch.count < page { break }
                start += page
            }
            async let albums = client.items(["IncludeItemTypes": "MusicAlbum", "SortBy": "SortName"])
            async let lists = client.playlists()
            async let artists = client.allArtists()
            all += try await albums
            all += (try? await lists) ?? []
            all += (try? await artists) ?? []
            let items = all
            entries = await Task.detached(priority: .userInitiated) { items.map(Self.entry) }.value
            loadedAt = Date()
            loadedFor = client
        } catch {
            // Search falls back to Jellyfin's own search until the next try.
        }
    }

    nonisolated private static func entry(_ item: BaseItem) -> Entry {
        switch item.type {
        case "Audio":
            let artist = (item.artists?.isEmpty == false ? item.artists! : [item.albumArtist ?? ""]).joined(separator: " ")
            return Entry(item: item, fields: [.init(item.name), .init(artist), .init(item.album)], weights: [1, 0.9, 0.75])
        case "MusicAlbum":
            return Entry(item: item, fields: [.init(item.name), .init(item.albumArtist)], weights: [1, 0.85])
        default:
            return Entry(item: item, fields: [.init(item.name)], weights: [1])
        }
    }

    /// Scores every entry off the main thread and returns the best matches.
    func search(_ text: String) async -> [BaseItem] {
        let snapshot = entries
        return await Task.detached(priority: .userInitiated) { Self.rank(text, snapshot) }.value
    }

    nonisolated static func rank(_ text: String, _ entries: [Entry]) -> [BaseItem] {
        let q = Fuzzy.Query(text)
        guard !q.p.squashed.isEmpty else { return [] }
        var hits: [(item: BaseItem, score: Double)] = []
        for e in entries {
            var best = 0.0
            for i in e.fields.indices {
                best = max(best, Fuzzy.score(q, e.fields[i]) * e.weights[i])
                if best >= 100 { break }
            }
            if best < 70 && e.fields.count > 1 { best = max(best, Fuzzy.scoreWordsAcross(q, e.fields)) }
            if best >= 30 { hits.append((e.item, best)) }
        }
        hits.sort {
            $0.score != $1.score ? $0.score > $1.score
                : ($0.item.userData?.playCount ?? 0) > ($1.item.userData?.playCount ?? 0)
        }
        let limits = ["Audio": 60, "MusicAlbum": 24, "MusicArtist": 24, "Playlist": 12]
        var counts: [String: Int] = [:]
        return hits.compactMap { h in
            let t = h.item.type ?? ""
            counts[t, default: 0] += 1
            return counts[t]! <= (limits[t] ?? 12) ? h.item : nil
        }
    }

    /// Forgiving matches first, then anything extra Jellyfin's own search found.
    static func merge(_ local: [BaseItem], _ server: [BaseItem]) -> [BaseItem] {
        let seen = Set(local.map(\.id))
        return local + server.filter { !seen.contains($0.id) }
    }
}
