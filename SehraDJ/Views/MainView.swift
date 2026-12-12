import SwiftUI

enum MainTab: String, CaseIterable {
    case home, search, library

    var title: String {
        switch self {
        case .home: return "Home"
        case .search: return "Search"
        case .library: return "Library"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .search: return "magnifyingglass"
        case .library: return "books.vertical.fill"
        }
    }
}

struct MainView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.theme) private var theme
    @State private var tab: MainTab = .home
    @State private var showNowPlaying = false

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                NavigationStack { HomeView().withItemDestinations() }
                    .opacity(tab == .home ? 1 : 0)
                    .allowsHitTesting(tab == .home)
                NavigationStack { SearchView().withItemDestinations() }
                    .opacity(tab == .search ? 1 : 0)
                    .allowsHitTesting(tab == .search)
                NavigationStack { LibraryView().withItemDestinations() }
                    .opacity(tab == .library ? 1 : 0)
                    .allowsHitTesting(tab == .library)
            }
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: player.current == nil ? 64 : 136) }

            VStack(spacing: 6) {
                if player.current != nil {
                    MiniPlayerView { showNowPlaying = true }
                        .padding(.horizontal, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                tabBar
            }
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(colors: [theme.backgroundColors.last!.opacity(0), theme.backgroundColors.last!.opacity(0.95)],
                               startPoint: .top, endPoint: .center)
                    .ignoresSafeArea()
            )
        }
        .foregroundStyle(theme.text)
        .fullScreenCover(isPresented: $showNowPlaying) {
            NowPlayingView()
        }
        .alert("Playback problem", isPresented: Binding(get: { player.lastError != nil }, set: { if !$0 { player.lastError = nil } })) {
            Button("OK", role: .cancel) { player.lastError = nil }
        } message: {
            Text(player.lastError ?? "")
        }
        .animation(.spring(duration: 0.35), value: player.current?.id)
    }

    private var tabBar: some View {
        HStack {
            ForEach(MainTab.allCases, id: \.self) { t in
                Button {
                    tab = t
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: t.icon).font(.system(size: 20, weight: .semibold))
                        Text(t.title).font(.system(size: 11, weight: .bold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(tab == t ? theme.text : theme.subtext)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
    }
}

struct MiniPlayerView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.theme) private var theme
    var open: () -> Void

    var body: some View {
        if let t = player.current {
            HStack(spacing: 12) {
                ArtworkView(itemId: t.imageItemId, size: 120, cornerRadius: 10)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(.system(size: 14, weight: .bold)).lineLimit(1)
                    Text(t.artist).font(.system(size: 12)).foregroundStyle(theme.subtext).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 40, height: 44)
                }
                .accessibilityLabel("Next")
            }
            .buttonStyle(.plain)
            .padding(8)
            .background(theme.cardStrong, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(alignment: .bottom) {
                GeometryReader { geo in
                    let p = player.duration > 0 ? min(player.currentTime / player.duration, 1) : 0
                    Capsule().fill(theme.accent)
                        .frame(width: max(0, (geo.size.width - 24) * p), height: 2)
                        .offset(x: 12)
                }
                .frame(height: 2)
            }
            .shadow(color: .black.opacity(0.25), radius: 14, y: 8)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
        }
    }
}
