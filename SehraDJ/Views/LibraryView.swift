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

enum SongSort: String, CaseIterable {
    case az = "A to Z"
    case za = "Z to A"
    case mostPlayed = "Most played"
    case recentlyAdded = "Recently added"
    case recentlyPlayed = "Recently played"
    case artist = "Artist"
    case album = "Album"

    var sortBy: String {
        switch self {
        case .az, .za: return "SortName"
        case .mostPlayed: return "PlayCount,SortName"
        case .recentlyAdded: return "DateCreated,SortName"
        case .recentlyPlayed: return "DatePlayed,SortName"
        case .artist: return "AlbumArtist,Album,ParentIndexNumber,IndexNumber"
        case .album: return "Album,ParentIndexNumber,IndexNumber"
        }
    }

    var order: String {
        switch self {
        case .za, .mostPlayed, .recentlyAdded, .recentlyPlayed: return "Descending"
        default: return "Ascending"
        }
    }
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
    @AppStorage("songSort") private var songSortRaw = SongSort.az.rawValue
    @State private var artistFilter: BaseItem?
    @State private var favoritesOnly = false
    @State private var showArtistPicker = false
    @State private var songsGeneration = 0
    @EnvironmentObject private var favorites: FavoritesStore

    /// What the Songs list shows. The favourites filter is also applied here, so the list is right
    /// even if a slow server response comes back late.
    private var shownSongs: [BaseItem] {
        favoritesOnly ? songs.filter { favorites.isFavorite($0) } : songs
    }
    private var filtersOn: Bool { favoritesOnly || artistFilter != nil }
    private var songSort: SongSort { SongSort(rawValue: songSortRaw) ?? .az }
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
        .onChange(of: songSortRaw) { _, _ in reloadSongs() }
        .onChange(of: artistFilter?.id) { _, _ in reloadSongs() }
        .onChange(of: favoritesOnly) { _, _ in reloadSongs() }
        .sheet(isPresented: $showArtistPicker) {
            ArtistPickerSheet { artistFilter = $0 }
        }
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
                if section == .songs {
                    Menu {
                        Picker("Sort", selection: $songSortRaw) {
                            ForEach(SongSort.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                        }
                    } label: { chipLabel(songSort.rawValue, icon: "arrow.up.arrow.down", on: false) }
                    Button { showArtistPicker = true } label: {
                        chipLabel(artistFilter?.title ?? "Artist", icon: "person", on: artistFilter != nil)
                    }
                    .buttonStyle(.plain)
                    if artistFilter != nil {
                        Button { artistFilter = nil } label: {
                            Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                                .frame(width: 36, height: 36).background(theme.card, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear artist filter")
                    }
                    Button { favoritesOnly.toggle() } label: {
                        chipLabel("Favourites", icon: favoritesOnly ? "checkmark.circle.fill" : "plus.circle", on: favoritesOnly)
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

    private func chipLabel(_ text: String, icon: String, on: Bool) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 14, weight: .bold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(on ? theme.accent : theme.card, in: Capsule())
            .foregroundStyle(on ? theme.onAccent : theme.text)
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
                            ArtworkView(itemId: a.id, size: 160, circle: true, fallbackArtistName: a.name).frame(width: 54, height: 54)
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
                if !shownSongs.isEmpty {
                    PlayShuffleButtons(play: { player.playItems(shownSongs, from: "Your songs") }, shuffle: {
                        if filtersOn {
                            player.playItems(shownSongs, shuffled: true, from: "Your songs")
                        } else {
                            Task {
                                if let s = try? await session.client?.randomSongs(limit: 5000) { player.playItems(s, from: "Shuffle all") }
                            }
                        }
                    })
                    .padding(.bottom, 8)
                } else if favoritesOnly && !loading {
                    Text("No favourites yet. Tap the + next to a song to add it.")
                        .foregroundStyle(theme.subtext)
                        .padding(.vertical, 20)
                }
                ForEach(Array(shownSongs.enumerated()), id: \.element.id) { i, s in
                    TrackRow(item: s) { player.playItems([s]) }
                        .onAppear {
                            if i == shownSongs.count - 20 { Task { await loadMoreSongs() } }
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
                let gen = songsGeneration
                let result = try await c.songs(limit: 300, startIndex: 0, sortBy: songSort.sortBy, order: songSort.order,
                                               artistId: artistFilter?.id, favoritesOnly: favoritesOnly)
                guard gen == songsGeneration else { return } // filters changed while loading
                songs = result
                songsExhausted = result.count < 300
            }
        } catch {
            self.error = friendlyError(error)
        }
    }

    private func reloadSongs() {
        songsGeneration += 1
        songs = []
        songsExhausted = false
        loading = false
        Task { await load(force: true) }
    }

    private func loadMoreSongs() async {
        guard let c = session.client, !songsExhausted, !loading else { return }
        loading = true
        defer { loading = false }
        let gen = songsGeneration
        if let more = try? await c.songs(limit: 300, startIndex: songs.count, sortBy: songSort.sortBy, order: songSort.order,
                                         artistId: artistFilter?.id, favoritesOnly: favoritesOnly),
           gen == songsGeneration {
            songs += more
            songsExhausted = more.count < 300
        }
    }
}

struct ArtistPickerSheet: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let picked: (BaseItem) -> Void

    @State private var artists: [BaseItem] = []
    @State private var query = ""

    private var shown: [BaseItem] {
        query.isEmpty ? artists : artists.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List(shown) { a in
                Button {
                    picked(a)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        ArtworkView(itemId: a.id, size: 120, circle: true, fallbackArtistName: a.name).frame(width: 40, height: 40)
                        Text(a.title).foregroundStyle(theme.text)
                    }
                }
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .searchable(text: $query, prompt: "Find an artist")
            .overlay { if artists.isEmpty { ProgressView() } }
            .navigationTitle("Filter by artist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(theme.backgroundColors.first ?? .black)
        .task { artists = (try? await session.client?.artists()) ?? [] }
    }
}
