import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var player: Player
    @Environment(\.theme) private var theme

    @State private var query = ""
    @State private var results: [BaseItem] = []
    @State private var searching = false
    @State private var error: String?

    private var songs: [BaseItem] { results.filter { $0.type == "Audio" } }
    private var albums: [BaseItem] { results.filter { $0.type == "MusicAlbum" } }
    private var artists: [BaseItem] { results.filter { $0.type == "MusicArtist" } }
    private var playlists: [BaseItem] { results.filter { $0.type == "Playlist" } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Search").font(.system(size: 30, weight: .heavy)).padding(.horizontal, 20)
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(theme.subtext)
                    TextField("Songs, albums, artists, playlists", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(theme.subtext) }
                            .accessibilityLabel("Clear search")
                    }
                }
                .padding(14)
                .background(theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 20)

                LoadingOrError(loading: searching && results.isEmpty, error: error) { Task { await run(query) } }

                if !songs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionHeader(title: "Songs")
                        ForEach(Array(songs.prefix(12).enumerated()), id: \.element.id) { i, item in
                            TrackRow(item: item) { player.playItems(songs, startAt: i, from: "Search") }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                HorizontalShelf(title: "Artists", items: artists)
                HorizontalShelf(title: "Albums", items: albums)
                HorizontalShelf(title: "Playlists", items: playlists)

                if !query.isEmpty && results.isEmpty && !searching && error == nil {
                    Text("Nothing found for \"\(query)\".")
                        .foregroundStyle(theme.subtext)
                        .padding(.horizontal, 20)
                }
            }
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.immediately)
        .screenChrome()
        .toolbar(.hidden, for: .navigationBar)
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { results = []; return }
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            await run(q)
        }
    }

    private func run(_ q: String) async {
        guard let c = session.client else { return }
        searching = true
        error = nil
        defer { searching = false }
        do {
            let r = try await c.search(q)
            if !Task.isCancelled { results = r }
        } catch is CancellationError {
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            self.error = friendlyError(error)
        }
    }
}
