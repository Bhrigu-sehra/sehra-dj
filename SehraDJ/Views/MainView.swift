import SwiftUI
import UIKit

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
    @EnvironmentObject private var router: Router

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                NavigationStack(path: $router.homePath) { HomeView().withItemDestinations() }
                    .opacity(router.tab == .home ? 1 : 0)
                    .allowsHitTesting(router.tab == .home)
                NavigationStack(path: $router.searchPath) { SearchView().withItemDestinations() }
                    .opacity(router.tab == .search ? 1 : 0)
                    .allowsHitTesting(router.tab == .search)
                NavigationStack(path: $router.libraryPath) { LibraryView().withItemDestinations() }
                    .opacity(router.tab == .library ? 1 : 0)
                    .allowsHitTesting(router.tab == .library)
            }
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: player.current == nil ? 64 : 136) }

            VStack(spacing: 6) {
                if let toast = router.toast {
                    ToastView(toast: toast)
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if player.current != nil {
                    MiniPlayerView { router.showNowPlaying = true }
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
        .fullScreenCover(isPresented: $router.showNowPlaying) {
            NowPlayingView()
        }
        .sheet(isPresented: $router.showQueue) { QueueView() }
        .alert("Playback problem", isPresented: Binding(get: { player.lastError != nil }, set: { if !$0 { player.lastError = nil } })) {
            Button("OK", role: .cancel) { player.lastError = nil }
        } message: {
            Text(player.lastError ?? "")
        }
        .animation(.spring(duration: 0.35), value: player.current?.id)
        .animation(.spring(duration: 0.3), value: router.toast)
    }

    private var tabBar: some View {
        HStack {
            ForEach(MainTab.allCases, id: \.self) { t in
                Button {
                    if router.tab == t {
                        router.popToRoot(t)
                    } else {
                        router.tab = t
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: t.icon).font(.system(size: 20, weight: .semibold))
                        Text(t.title).font(.system(size: 11, weight: .bold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(router.tab == t ? theme.text : theme.subtext)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
    }
}

struct MiniPlayerView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var router: Router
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
                // Tap opens the queue; long press says how many songs are in it.
                Image(systemName: "list.bullet")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 40, height: 44)
                    .overlay(alignment: .topTrailing) {
                        if player.userCount > 0 {
                            Text("\(player.userCount)")
                                .font(.system(size: 10, weight: .heavy))
                                .padding(.horizontal, 4)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(theme.accent, in: Capsule())
                                .foregroundStyle(theme.onAccent)
                                .offset(x: -2, y: 6)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { router.showQueue = true }
                    .onLongPressGesture(minimumDuration: 0.4) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        router.showToast(queueSummary, opensQueue: true)
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Queue, \(queueSummary)")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { router.showQueue = true }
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

    private var queueSummary: String {
        let mine = player.userCount
        let rest = player.contextUpNext.count
        func songs(_ n: Int) -> String { n == 1 ? "1 song" : "\(n) songs" }
        if mine == 0 && rest == 0 { return "Queue is empty" }
        if mine == 0 { return "\(songs(rest)) up next" }
        return "\(songs(mine)) in your queue, \(rest) more after"
    }
}

struct ToastView: View {
    @EnvironmentObject private var router: Router
    @Environment(\.theme) private var theme
    let toast: Router.Toast

    var body: some View {
        HStack {
            Text(toast.message).font(.system(size: 14, weight: .semibold))
            Spacer()
            if toast.opensQueue {
                Button("Open") {
                    router.toast = nil
                    router.showQueue = true
                }
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(theme.accent)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 46)
        .background(theme.isDark ? Color.white : Color(hex: 0x1C1530), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .foregroundStyle(theme.isDark ? Color.black : Color.white)
        .shadow(color: .black.opacity(0.25), radius: 10, y: 6)
    }
}
