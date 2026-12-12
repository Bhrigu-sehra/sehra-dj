import SwiftUI

/// Album or playlist page: big artwork header, Play and Shuffle, then the songs.
struct CollectionDetailView: View {
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var player: Player
    @Environment(\.theme) private var theme
    let collection: BaseItem

    @State private var tracks: [BaseItem] = []
    @State private var loading = false
    @State private var error: String?
    @State private var favorite: Bool?

    private var isPlaylist: Bool { collection.type == "Playlist" }

    private var totalDuration: String {
        let secs = tracks.compactMap(\.duration).reduce(0, +)
        let mins = Int(secs / 60)
        return mins >= 60 ? "\(mins / 60) hr \(mins % 60) min" : "\(mins) min"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                ArtworkView(itemId: collection.imageItemId, size: 800, cornerRadius: 24)
                    .frame(width: 250, height: 250)
                    .shadow(color: .black.opacity(0.3), radius: 24, y: 14)
                    .padding(.top, 8)
                VStack(spacing: 4) {
                    Text(collection.title)
                        .font(.system(size: 24, weight: .heavy))
                        .multilineTextAlignment(.center)
                    Text(subtitle)
                        .font(.system(size: 14))
                        .foregroundStyle(theme.subtext)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 20)
                HStack(spacing: 12) {
                    PlayShuffleButtons(play: { player.playItems(tracks, from: collection.title) }, shuffle: { player.playItems(tracks, shuffled: true, from: collection.title) })
                    Button {
                        let f = !(favorite ?? collection.isFavorite)
                        favorite = f
                        let c = session.client
                        Task { try? await c?.setFavorite(collection.id, f) }
                    } label: {
                        Image(systemName: (favorite ?? collection.isFavorite) ? "heart.fill" : "heart")
                            .font(.system(size: 18, weight: .bold))
                            .frame(width: 50, height: 50)
                            .background(theme.card, in: Circle())
                            .foregroundStyle(theme.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Favourite")
                }
                .padding(.horizontal, 20)
                .disabled(tracks.isEmpty)

                LoadingOrError(loading: loading && tracks.isEmpty, error: error) { Task { await load() } }

                LazyVStack(spacing: 2) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                        TrackRow(item: t, showArtwork: isPlaylist, number: t.indexNumber ?? (i + 1)) {
                            player.playItems(tracks, startAt: i, from: collection.title)
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.bottom, 20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .screenChrome()
        .navigationBarTitleDisplayMode(.inline)
        .task { if tracks.isEmpty { await load() } }
    }

    private var subtitle: String {
        var parts: [String] = []
        if isPlaylist {
            parts.append("Playlist")
        } else {
            parts.append(collection.albumArtist ?? collection.artistLine)
            if let y = collection.productionYear { parts.append(String(y)) }
        }
        if !tracks.isEmpty { parts.append("\(tracks.count) songs, \(totalDuration)") }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        guard let c = session.client else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            tracks = isPlaylist ? try await c.playlistTracks(playlistId: collection.id)
                                : try await c.albumTracks(albumId: collection.id)
        } catch {
            self.error = friendlyError(error)
        }
    }
}

struct ArtistDetailView: View {
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var player: Player
    @Environment(\.theme) private var theme
    let artist: BaseItem

    enum Tab: String, CaseIterable { case songs = "Songs", albums = "Albums" }

    @State private var tab: Tab = .songs
    @State private var songs: [BaseItem] = []
    @State private var albums: [BaseItem] = []
    @AppStorage("artistSongSort") private var sortRaw = SongSort.mostPlayed.rawValue
    @State private var loading = false
    @State private var error: String?

    private var sort: SongSort { SongSort(rawValue: sortRaw) ?? .mostPlayed }
    private let grid = [GridItem(.adaptive(minimum: 160, maximum: 210), spacing: 14)]

    var body: some View {
        ScrollView {
            hero
            VStack(spacing: 18) {
                PlayShuffleButtons(play: { player.playItems(songs, from: artist.title) },
                                   shuffle: { player.playItems(songs, shuffled: true, from: artist.title) })
                    .disabled(songs.isEmpty)

                HStack(spacing: 8) {
                    ForEach(Tab.allCases, id: \.self) { t in
                        Button { tab = t } label: {
                            Text(t.rawValue)
                                .font(.system(size: 14, weight: .bold))
                                .padding(.horizontal, 18)
                                .frame(minHeight: 36)
                                .background(tab == t ? theme.text : theme.card, in: Capsule())
                                .foregroundStyle(tab == t ? (theme.isDark ? Color.black : Color.white) : theme.text)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    if tab == .songs {
                        Menu {
                            Picker("Sort", selection: $sortRaw) {
                                ForEach(SongSort.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                            }
                        } label: {
                            Label(sort.rawValue, systemImage: "arrow.up.arrow.down")
                                .font(.system(size: 14, weight: .bold))
                                .lineLimit(1)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 36)
                                .background(theme.card, in: Capsule())
                                .foregroundStyle(theme.text)
                        }
                    }
                }

                LoadingOrError(loading: loading && songs.isEmpty && albums.isEmpty, error: error) { Task { await load() } }

                switch tab {
                case .songs:
                    LazyVStack(spacing: 2) {
                        ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                            TrackRow(item: s, rank: i + 1) { player.playItems(songs, startAt: i, from: artist.title) }
                        }
                    }
                case .albums:
                    LazyVGrid(columns: grid, spacing: 18) {
                        ForEach(albums) { a in
                            NavigationLink(value: a) { ItemTile(item: a, width: 160) }.buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .ignoresSafeArea(edges: .top)
        .screenChrome()
        .navigationBarTitleDisplayMode(.inline)
        .task { if songs.isEmpty && albums.isEmpty { await load() } }
        .onChange(of: sortRaw) { _, _ in Task { await loadSongs() } }
    }

    private func load() async {
        guard let c = session.client else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            async let a = c.artistAlbums(artistId: artist.id)
            async let s = c.songs(limit: 2000, sortBy: sort.sortBy, order: sort.order, artistId: artist.id)
            songs = try await s
            albums = (try? await a) ?? []
        } catch {
            self.error = friendlyError(error)
        }
    }

    /// Big full-width artist photo with the name over it, fading into the page.
    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            ArtworkView(itemId: artist.id, size: 1000, cornerRadius: 0)
                .frame(maxWidth: .infinity)
                .frame(height: 340)
            LinearGradient(colors: [.clear, .black.opacity(0.15), (theme.backgroundColors.first ?? .black).opacity(0.95)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 340)
            Text(artist.title)
                .font(.system(size: 40, weight: .black))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.4), radius: 8)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
        }
        .frame(height: 340)
        .clipped()
    }

    private func loadSongs() async {
        guard let c = session.client else { return }
        if let s = try? await c.songs(limit: 2000, sortBy: sort.sortBy, order: sort.order, artistId: artist.id) {
            songs = s
        }
    }
}
