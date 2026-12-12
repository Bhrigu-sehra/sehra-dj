import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var player: Player
    @Environment(\.theme) private var theme

    @State private var recentAlbums: [BaseItem] = []
    @State private var recentlyAdded: [BaseItem] = []
    @State private var favorites: [BaseItem] = []
    @State private var playlists: [BaseItem] = []
    @State private var loading = false
    @State private var error: String?
    @State private var shuffling = false
    @State private var showSettings = false

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        switch h {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        case 17..<24: return "Good evening"
        default: return "Up late"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                quickStart.padding(.horizontal, 20)
                LoadingOrError(loading: loading && recentlyAdded.isEmpty, error: error) { Task { await load() } }
                HorizontalShelf(title: "Recently played", items: recentAlbums)
                HorizontalShelf(title: "Your playlists", items: playlists)
                HorizontalShelf(title: "Recently added", items: recentlyAdded)
                HorizontalShelf(title: "Favourites", items: favorites)
            }
            .padding(.vertical, 12)
        }
        .refreshable { await load() }
        .screenChrome()
        .toolbar(.hidden, for: .navigationBar)
        .task { if recentlyAdded.isEmpty { await load() } }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Sehra DJ").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.subtext)
                Text(greeting).font(.system(size: 30, weight: .heavy))
            }
            Spacer()
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(theme.card, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    /// The two big one-tap buttons, so starting music before a drive is instant.
    private var quickStart: some View {
        HStack(spacing: 12) {
            Button { Task { await shuffleAll() } } label: {
                VStack(alignment: .leading) {
                    if shuffling { ProgressView().tint(theme.onAccent) } else {
                        Image(systemName: "shuffle").font(.system(size: 24, weight: .bold))
                    }
                    Spacer()
                    Text("Shuffle all").font(.system(size: 17, weight: .heavy))
                }
                .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                .padding(16)
                .background(theme.accent, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .foregroundStyle(theme.onAccent)
            }
            Button { player.continueLastSession() } label: {
                VStack(alignment: .leading) {
                    Image(systemName: "play.fill").font(.system(size: 24, weight: .bold))
                    Spacer()
                    Text("Continue").font(.system(size: 17, weight: .heavy))
                    Text(player.savedSessionTitle ?? "Nothing yet")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.subtext)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                .padding(16)
                .background(theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .foregroundStyle(theme.text)
            }
            .disabled(!player.hasSavedSession)
        }
        .buttonStyle(.plain)
    }

    private func shuffleAll() async {
        guard let c = session.client, !shuffling else { return }
        shuffling = true
        defer { shuffling = false }
        do {
            let songs = try await c.randomSongs(limit: 5000)
            player.playItems(songs, from: "Shuffle all")
        } catch {
            player.lastError = friendlyError(error)
        }
    }

    private func load() async {
        guard let c = session.client else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            async let added = c.recentlyAddedAlbums(limit: 20)
            async let played = c.recentlyPlayedSongs(limit: 80)
            async let favs = c.favorites(types: "MusicAlbum,Playlist", limit: 30)
            async let lists = c.playlists()
            recentlyAdded = try await added
            let songs = (try? await played) ?? []
            recentAlbums = try await albumsFrom(songs: songs, client: c)
            favorites = (try? await favs) ?? []
            playlists = (try? await lists) ?? []
        } catch {
            self.error = friendlyError(error)
        }
    }

    /// Turn recently played songs into a list of their albums, most recent first.
    private func albumsFrom(songs: [BaseItem], client: JellyfinClient) async throws -> [BaseItem] {
        var seen = Set<String>()
        var ids: [String] = []
        for s in songs {
            if let a = s.albumId, !seen.contains(a) {
                seen.insert(a)
                ids.append(a)
            }
            if ids.count >= 15 { break }
        }
        guard !ids.isEmpty else { return [] }
        let albums = try await client.items(["Ids": ids.joined(separator: ",")])
        let byId = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { byId[$0] }
    }
}
