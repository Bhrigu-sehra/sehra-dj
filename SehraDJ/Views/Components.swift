import SwiftUI
import UIKit

extension View {
    /// Routes a tapped BaseItem to the right detail screen.
    func withItemDestinations() -> some View {
        navigationDestination(for: BaseItem.self) { item in
            switch item.type {
            case "MusicArtist":
                ArtistDetailView(artist: item)
            case "Playlist":
                CollectionDetailView(collection: item)
            default:
                CollectionDetailView(collection: item)
            }
        }
    }

    func screenChrome() -> some View {
        self
            .themedBackground()
            .toolbarBackground(.hidden, for: .navigationBar)
    }
}

struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.system(size: 20, weight: .heavy))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Square artwork tile used on Home and in grids.
struct ItemTile: View {
    @Environment(\.theme) private var theme
    let item: BaseItem
    var width: CGFloat = 140

    var subtitle: String {
        switch item.type {
        case "Playlist":
            if let n = item.childCount { return "Playlist · \(n) songs" }
            return "Playlist"
        case "MusicArtist":
            return "Artist"
        default:
            return item.albumArtist ?? item.artistLine
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkView(itemId: item.imageItemId, size: 400, cornerRadius: item.type == "MusicArtist" ? 0 : 16,
                        circle: item.type == "MusicArtist",
                        fallbackArtistName: item.type == "MusicArtist" ? item.name : nil)
                .frame(width: width, height: width)
            Text(item.title)
                .font(.system(size: 13, weight: .bold))
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(theme.subtext)
                .lineLimit(1)
        }
        .frame(width: width, alignment: .leading)
    }
}

struct HorizontalShelf: View {
    let title: String
    let items: [BaseItem]

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: title).padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(items) { item in
                            NavigationLink(value: item) { ItemTile(item: item) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }
}

/// Shared favourite state, so the + on a row and the sheet stay in step.
@MainActor
final class FavoritesStore: ObservableObject {
    @Published private var overrides: [String: Bool] = [:]

    func isFavorite(_ item: BaseItem) -> Bool { overrides[item.id] ?? item.isFavorite }

    func toggle(_ item: BaseItem, client: JellyfinClient?) {
        let new = !isFavorite(item)
        overrides[item.id] = new
        Task {
            do { try await client?.setFavorite(item.id, new) } catch { overrides[item.id] = !new }
        }
    }
}

struct TrackRow: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var favorites: FavoritesStore
    @Environment(\.theme) private var theme
    let item: BaseItem
    var showArtwork = true
    var number: Int?
    var rank: Int?
    let onTap: () -> Void

    @EnvironmentObject private var router: Router
    @State private var showActions = false
    @State private var swipe: CGFloat = 0
    @State private var swiping = false

    private let trigger: CGFloat = 80
    private var isCurrent: Bool { player.current?.id == item.id }

    var body: some View {
        ZStack(alignment: .leading) {
            // Revealed while swiping right: release past the line to add the song to the queue.
            HStack {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(theme.onAccent)
                    .scaleEffect(swipe > trigger ? 1.15 : 0.9)
                    .padding(.leading, 18)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.accent.opacity(swipe > trigger ? 1 : 0.7))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(swipe > 4 ? 1 : 0)

            rowContent
                .background(swipe > 4 ? AnyShapeStyle(theme.backgroundColors.first ?? .black) : AnyShapeStyle(Color.clear))
                .offset(x: swipe)
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 18)
                .onChanged { g in
                    let dx = g.translation.width, dy = g.translation.height
                    if !swiping && abs(dx) > abs(dy) * 1.5 && dx > 0 { swiping = true }
                    guard swiping else { return }
                    let wasPast = swipe > trigger
                    swipe = max(0, min(dx, 140))
                    if (swipe > trigger) != wasPast { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                }
                .onEnded { _ in
                    if swiping && swipe > trigger {
                        player.addToQueue(Track(item: item))
                        router.showToast("Added to queue", opensQueue: true)
                    }
                    swiping = false
                    withAnimation(.spring(duration: 0.3)) { swipe = 0 }
                }
        )
        .sheet(isPresented: $showActions) {
            SongActionsSheet(item: item)
        }
    }

    private var rowContent: some View {
        HStack(spacing: 4) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    if let rank {
                        Text("\(rank)")
                            .font(.system(size: 14, weight: .semibold).monospacedDigit())
                            .foregroundStyle(theme.subtext)
                            .frame(minWidth: 22)
                    }
                    if showArtwork {
                        ArtworkView(itemId: item.imageItemId, size: 120, cornerRadius: 8)
                            .frame(width: 48, height: 48)
                    } else if let number {
                        Text("\(number)")
                            .font(.system(size: 14, weight: .semibold).monospacedDigit())
                            .foregroundStyle(theme.subtext)
                            .frame(width: 26)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isCurrent ? theme.accent : theme.text)
                            .lineLimit(1)
                        Text(item.artistLine)
                            .font(.system(size: 13))
                            .foregroundStyle(theme.subtext)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { showActions = true } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(theme.subtext)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More options for \(item.title)")

            FavoriteButton(item: item)
        }
    }
}

/// The circled + from the reference: tap to add to favourites, shows a filled check once it is one.
struct FavoriteButton: View {
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var favorites: FavoritesStore
    @Environment(\.theme) private var theme
    let item: BaseItem

    var body: some View {
        let fav = favorites.isFavorite(item)
        Button { favorites.toggle(item, client: session.client) } label: {
            Image(systemName: fav ? "checkmark.circle.fill" : "plus.circle")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(fav ? theme.accent : theme.subtext)
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.success, trigger: fav)
        .accessibilityLabel(fav ? "Remove \(item.title) from favourites" : "Add \(item.title) to favourites")
    }
}

/// Spotify-style bottom sheet for one song.
struct SongActionsSheet: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var favorites: FavoritesStore
    @EnvironmentObject private var router: Router
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let item: BaseItem

    @State private var showPlaylists = false
    @State private var toast: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                ArtworkView(itemId: item.imageItemId, size: 160, cornerRadius: 8)
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.system(size: 17, weight: .bold)).lineLimit(1)
                    Text([item.artistLine, item.album].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 14)).foregroundStyle(theme.subtext).lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 26)
            .padding(.bottom, 16)

            Divider().overlay(theme.line)

            ScrollView {
                VStack(spacing: 0) {
                    let fav = favorites.isFavorite(item)
                    action(fav ? "Remove from favourites" : "Add to favourites", icon: fav ? "heart.slash" : "heart") {
                        favorites.toggle(item, client: session.client)
                        dismiss()
                    }
                    action("Add to playlist", icon: "plus.circle") { showPlaylists = true }
                    action("Play next", icon: "text.line.first.and.arrowtriangle.forward") {
                        player.addNext(Track(item: item)); dismiss()
                    }
                    action("Add to queue", icon: "text.badge.plus") {
                        player.addToQueue(Track(item: item))
                        router.showToast("Added to queue", opensQueue: true)
                        dismiss()
                    }
                    action("Go to queue", icon: "list.bullet") {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { router.showQueue = true }
                    }
                    if item.albumId != nil {
                        action("Go to album", icon: "square.stack") { Task { await goToAlbum() } }
                    }
                    if let artist = (item.albumArtists ?? item.artistItems)?.first {
                        action("Go to artist", icon: "person") {
                            dismiss()
                            let a = BaseItem.artist(id: artist.id, name: artist.name)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { router.open(a) }
                        }
                    }
                    action("Start radio", icon: "dot.radiowaves.left.and.right") { Task { await startRadio() } }
                }
                .padding(.vertical, 6)
            }
        }
        .foregroundStyle(theme.text)
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(theme.cardStrong, in: Capsule())
                    .padding(.bottom, 20)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .presentationBackground(theme.isDark ? Color(hex: 0x16161C) : Color.white)
        .sheet(isPresented: $showPlaylists) {
            PlaylistPickerSheet(item: item) { name in
                toast = "Added to \(name)"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { dismiss() }
            }
        }
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 18) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .regular))
                    .frame(width: 28)
                Text(title).font(.system(size: 17))
                Spacer()
            }
            .padding(.horizontal, 24)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func goToAlbum() async {
        guard let id = item.albumId, let album = try? await session.client?.item(id) else { return }
        dismiss()
        try? await Task.sleep(nanoseconds: 350_000_000)
        router.open(album)
    }

    private func startRadio() async {
        guard let c = session.client else { return }
        if let mix = try? await c.instantMix(itemId: item.id, limit: 50), !mix.isEmpty {
            // Your song first, then up to 49 similar ones.
            let rest = mix.filter { $0.id != item.id }.prefix(49)
            player.playItems([item] + rest, from: "Radio: \(item.title)")
            router.showToast("Radio started: \(rest.count + 1) songs like this one")
            dismiss()
        } else {
            toast = "Couldn't start radio for this song"
        }
    }
}

struct PlaylistPickerSheet: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let item: BaseItem
    let added: (String) -> Void

    @State private var playlists: [BaseItem] = []
    @State private var loading = true
    @State private var newName = ""
    @State private var askName = false

    var body: some View {
        NavigationStack {
            List {
                Button { askName = true } label: {
                    Label("New playlist", systemImage: "plus").font(.system(size: 16, weight: .semibold))
                }
                .listRowBackground(Color.clear)
                if loading { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
                ForEach(playlists) { p in
                    Button { add(to: p) } label: {
                        HStack(spacing: 12) {
                            ArtworkView(itemId: p.imageItemId, size: 120, cornerRadius: 6).frame(width: 44, height: 44)
                            Text(p.title).foregroundStyle(theme.text)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { dismiss() } } }
            .alert("New playlist", isPresented: $askName) {
                TextField("Name", text: $newName)
                Button("Create") { create() }
                Button("Cancel", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(theme.isDark ? Color(hex: 0x16161C) : Color.white)
        .task {
            playlists = (try? await session.client?.playlists()) ?? []
            loading = false
        }
    }

    private func add(to p: BaseItem) {
        let c = session.client
        Task {
            try? await c?.addToPlaylist(playlistId: p.id, itemIds: [item.id])
            dismiss()
            added(p.title)
        }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let c = session.client
        Task {
            try? await c?.createPlaylist(name: name, itemIds: [item.id])
            dismiss()
            added(name)
        }
    }
}

struct PlayShuffleButtons: View {
    @Environment(\.theme) private var theme
    let play: () -> Void
    let shuffle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                Label("Play", systemImage: "play.fill")
                    .font(.system(size: 16, weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(theme.accent, in: Capsule())
                    .foregroundStyle(theme.onAccent)
            }
            Button(action: shuffle) {
                Label("Shuffle", systemImage: "shuffle")
                    .font(.system(size: 16, weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(theme.card, in: Capsule())
                    .foregroundStyle(theme.text)
            }
        }
        .buttonStyle(.plain)
    }
}

struct LoadingOrError: View {
    @Environment(\.theme) private var theme
    let loading: Bool
    let error: String?
    let retry: () -> Void

    var body: some View {
        if loading {
            ProgressView().padding(40).frame(maxWidth: .infinity)
        } else if let error {
            VStack(spacing: 12) {
                Text(error).multilineTextAlignment(.center).foregroundStyle(theme.subtext)
                Button("Try again", action: retry).buttonStyle(.bordered)
            }
            .padding(30)
            .frame(maxWidth: .infinity)
        }
    }
}

func friendlyError(_ error: Error) -> String {
    if let e = error as? JellyfinError, let d = e.errorDescription { return d }
    if (error as? URLError) != nil { return "Can't reach your server. Check that Tailscale is connected." }
    return error.localizedDescription
}
