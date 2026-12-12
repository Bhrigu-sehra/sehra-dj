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

    @State private var albums: [BaseItem] = []
    @State private var loading = false
    @State private var error: String?

    private let grid = [GridItem(.adaptive(minimum: 160, maximum: 210), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                ArtworkView(itemId: artist.id, size: 600, circle: true)
                    .frame(width: 200, height: 200)
                    .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
                    .padding(.top, 8)
                Text(artist.title).font(.system(size: 28, weight: .heavy)).multilineTextAlignment(.center)
                PlayShuffleButtons(play: { Task { await playAll(shuffled: false) } },
                                   shuffle: { Task { await playAll(shuffled: true) } })
                LoadingOrError(loading: loading && albums.isEmpty, error: error) { Task { await load() } }
                if !albums.isEmpty {
                    SectionHeader(title: "Albums")
                    LazyVGrid(columns: grid, spacing: 18) {
                        ForEach(albums) { a in
                            NavigationLink(value: a) { ItemTile(item: a, width: 160) }.buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .screenChrome()
        .navigationBarTitleDisplayMode(.inline)
        .task { if albums.isEmpty { await load() } }
    }

    private func load() async {
        guard let c = session.client else { return }
        loading = true
        error = nil
        defer { loading = false }
        do { albums = try await c.artistAlbums(artistId: artist.id) } catch { self.error = friendlyError(error) }
    }

    private func playAll(shuffled: Bool) async {
        guard let c = session.client else { return }
        do {
            let songs = try await c.artistSongs(artistId: artist.id)
            player.playItems(songs, shuffled: shuffled, from: artist.title)
        } catch {
            player.lastError = friendlyError(error)
        }
    }
}
