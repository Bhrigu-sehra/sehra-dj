import SwiftUI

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
                        circle: item.type == "MusicArtist")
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

struct TrackRow: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var session: AppSession
    @Environment(\.theme) private var theme
    let item: BaseItem
    var showArtwork = true
    var number: Int?
    let onTap: () -> Void

    @State private var favorite: Bool?

    private var isCurrent: Bool { player.current?.id == item.id }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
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
                if favorite ?? item.isFavorite {
                    Image(systemName: "heart.fill").font(.system(size: 12)).foregroundStyle(theme.accent)
                }
                if let d = item.duration {
                    Text(formatTime(d))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(theme.subtext)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { player.addNext(Track(item: item)) } label: { Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { player.addToQueue(Track(item: item)) } label: { Label("Add to queue", systemImage: "text.badge.plus") }
            let fav = favorite ?? item.isFavorite
            Button {
                favorite = !fav
                let c = session.client
                Task { try? await c?.setFavorite(item.id, !fav) }
            } label: {
                Label(fav ? "Remove from favourites" : "Add to favourites", systemImage: fav ? "heart.slash" : "heart")
            }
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
