import SwiftUI

enum LibrarySection: String, CaseIterable {
    case playlists = "Playlists"
    case albums = "Albums"
    case artists = "Artists"
    case songs = "Songs"
}

enum AlbumSort: String, CaseIterable {
    case name = "A to Z"
    case added = "Recently added"
    case year = "Year"

    var sortBy: String {
        switch self {
        case .name: return "SortName"
        case .added: return "DateCreated"
        case .year: return "ProductionYear,SortName"
        }
    }

    var order: String { self == .name ? "Ascending" : "Descending" }
}

struct LibraryView: View {
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var player: Player
    @Environment(\.theme) private var theme

    @AppStorage("librarySection") private var sectionRaw = LibrarySection.playlists.rawValue
    @AppStorage("albumSort") private var albumSortRaw = AlbumSort.name.rawValue

    @State private var playlists: [BaseItem] = []
    @State private var albums: [BaseItem] = []
    @State private var artists: [BaseItem] = []
    @State private var songs: [BaseItem] = []
    @State private var songsExhausted = false
    @State private var loading = false
    @State private var error: String?

    private var section: LibrarySection { LibrarySection(rawValue: sectionRaw) ?? .playlists }
    private var albumSort: AlbumSort { AlbumSort(rawValue: albumSortRaw) ?? .name }

    private let grid = [GridItem(.adaptive(minimum: 160, maximum: 210), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Library").font(.system(size: 30, weight: .heavy))
                chips
                LoadingOrError(loading: loading && isEmpty, error: error) { Task { await load(force: true) } }
                content
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .refreshable { await load(force: true) }
        .screenChrome()
        .toolbar(.hidden, for: .navigationBar)
        .task(id: section) { await load(force: false) }
        .onChange(of: albumSortRaw) { _, _ in
            albums = []
            Task { await load(force: true) }
        }
    }

    private var isEmpty: Bool {
        switch section {
        case .playlists: return playlists.isEmpty
        case .albums: return albums.isEmpty
        case .artists: return artists.isEmpty
        case .songs: return songs.isEmpty
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LibrarySection.allCases, id: \.self) { s in
                    Button { sectionRaw = s.rawValue } label: {
                        Text(s.rawValue)
                            .font(.system(size: 14, weight: .bold))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 36)
                            .background(section == s ? theme.text : theme.card, in: Capsule())
                            .foregroundStyle(section == s ? (theme.isDark ? Color.black : Color.white) : theme.text)
                    }
                    .buttonStyle(.plain)
                }
                if section == .albums {
                    Menu {
                        Picker("Sort", selection: $albumSortRaw) {
                            ForEach(AlbumSort.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                        }
                    } label: {
                        Label(albumSort.rawValue, systemImage: "arrow.up.arrow.down")
                            .font(.system(size: 14, weight: .bold))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(theme.card, in: Capsule())
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch section {
        case .playlists:
            LazyVGrid(columns: grid, spacing: 18) {
                ForEach(playlists) { p in
                    NavigationLink(value: p) { ItemTile(item: p, width: 160) }.buttonStyle(.plain)
                }
            }
        case .albums:
            LazyVGrid(columns: grid, spacing: 18) {
                ForEach(albums) { a in
                    NavigationLink(value: a) { ItemTile(item: a, width: 160) }.buttonStyle(.plain)
                }
            }
        case .artists:
            LazyVStack(spacing: 4) {
                ForEach(artists) { a in
                    NavigationLink(value: a) {
                        HStack(spacing: 14) {
                            ArtworkView(itemId: a.id, size: 160, circle: true).frame(width: 54, height: 54)
                            Text(a.title).font(.system(size: 16, weight: .semibold))
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(theme.subtext)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        case .songs:
            LazyVStack(spacing: 2) {
                if !songs.isEmpty {
                    PlayShuffleButtons(play: { player.playItems(songs, from: "Your songs") }, shuffle: {
                        Task {
                            if let s = try? await session.client?.randomSongs(limit: 5000) { player.playItems(s, from: "Shuffle all") }
                        }
                    })
                    .padding(.bottom, 8)
                }
                ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                    TrackRow(item: s) { player.playItems(songs, startAt: i, from: "Your songs") }
                        .onAppear {
                            if i == songs.count - 20 { Task { await loadMoreSongs() } }
                        }
                }
            }
        }
    }

    private func load(force: Bool) async {
        guard let c = session.client else { return }
        if !force && !isEmpty { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            switch section {
            case .playlists: playlists = try await c.playlists()
            case .albums: albums = try await c.albums(sortBy: albumSort.sortBy, order: albumSort.order)
            case .artists: artists = try await c.artists()
            case .songs:
                songs = try await c.songs(limit: 300, startIndex: 0)
                songsExhausted = songs.count < 300
            }
        } catch {
            self.error = friendlyError(error)
        }
    }

    private func loadMoreSongs() async {
        guard let c = session.client, !songsExhausted, !loading else { return }
        loading = true
        defer { loading = false }
        if let more = try? await c.songs(limit: 300, startIndex: songs.count) {
            songs += more
            songsExhausted = more.count < 300
        }
    }
}
