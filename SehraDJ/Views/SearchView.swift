import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var player: Player
    @Environment(\.theme) private var theme

    @State private var query = ""
    @State private var results: [BaseItem] = []
    @State private var searching = false
    @State private var error: String?
    @State private var requestDraft: String?
    @State private var showRequests = false
    @State private var indexReady = false

    private var songs: [BaseItem] { results.filter { $0.type == "Audio" } }
    private var albums: [BaseItem] { results.filter { $0.type == "MusicAlbum" } }
    private var artists: [BaseItem] { results.filter { $0.type == "MusicArtist" } }
    private var playlists: [BaseItem] { results.filter { $0.type == "Playlist" } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("Search").font(.system(size: 30, weight: .heavy))
                    Spacer()
                    Button { showRequests = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "tray.full.fill")
                            Text("Requests")
                            if session.waitingRequests > 0 {
                                Text("\(session.waitingRequests)")
                                    .font(.system(size: 12, weight: .heavy))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(theme.accent, in: Capsule())
                                    .foregroundStyle(theme.onAccent)
                            }
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(theme.card, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Song requests")
                }
                .padding(.horizontal, 20)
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
                            TrackRow(item: item) { player.playItems([item]) }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                HorizontalShelf(title: "Artists", items: artists)
                HorizontalShelf(title: "Albums", items: albums)
                HorizontalShelf(title: "Playlists", items: playlists)

                if !trimmed.isEmpty && results.isEmpty && !searching && error == nil {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Can't find \"\(trimmed)\"?").font(.system(size: 18, weight: .bold))
                        Text("Send a request and it will be added to the library.")
                            .foregroundStyle(theme.subtext)
                        Button { requestDraft = trimmed } label: {
                            Label("Request this song", systemImage: "paperplane.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(theme.onAccent)
                                .padding(.horizontal, 18)
                                .frame(height: 44)
                                .background(theme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.horizontal, 20)
                }

                if !trimmed.isEmpty && !results.isEmpty {
                    HStack(spacing: 4) {
                        Text("Not what you wanted?").foregroundStyle(theme.subtext)
                        Button("Request a song") { requestDraft = trimmed }
                            .fontWeight(.bold)
                            .foregroundStyle(theme.accent)
                    }
                    .font(.system(size: 15))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                }
            }
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.immediately)
        .screenChrome()
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: Binding(get: { requestDraft.map { DraftBox(text: $0) } }, set: { requestDraft = $0?.text })) { d in
            RequestSongSheet(song: d.text)
        }
        .sheet(isPresented: $showRequests) { RequestsView() }
        .task {
            if let c = session.client {
                await SearchIndex.shared.warm(c)
                indexReady = SearchIndex.shared.ready
            }
            await session.refreshRequests()
        }
        .task(id: "\(query)|\(indexReady)") {
            let q = trimmed
            guard !q.isEmpty else { results = []; return }
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled { return }
            await run(q)
        }
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private struct DraftBox: Identifiable {
        let text: String
        var id: String { text }
    }

    private func run(_ q: String) async {
        guard let c = session.client else { return }
        searching = true
        error = nil
        defer { searching = false }
        do {
            // Forgiving local matches ("8asle" finds "8 Asle") plus whatever Jellyfin's own search finds.
            // Until the local copy has loaded, Jellyfin's search is used on its own.
            if indexReady {
                async let server = c.search(q)
                let local = await SearchIndex.shared.search(q)
                let fromServer = (try? await server) ?? []
                if !Task.isCancelled { results = SearchIndex.merge(local, fromServer) }
            } else {
                let r = try await c.search(q)
                if !Task.isCancelled { results = r }
            }
        } catch is CancellationError {
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            self.error = friendlyError(error)
        }
    }
}
