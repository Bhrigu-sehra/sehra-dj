import SwiftUI

@main
struct SehraDJApp: App {
    @StateObject private var session = AppSession()
    @StateObject private var player = Player()
    @StateObject private var router = Router()
    @StateObject private var favorites = FavoritesStore()
    @AppStorage("theme") private var themeRaw = ThemeKind.aurora.rawValue

    private var theme: Theme { Theme.make(ThemeKind(rawValue: themeRaw) ?? .aurora) }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .environmentObject(player)
                .environmentObject(router)
                .environmentObject(favorites)
                .environment(\.theme, theme)
                .preferredColorScheme(theme.colorScheme)
                .tint(theme.accent)
                .onAppear {
                    player.client = session.client
                    if let c = session.client { ArtistPhotos.shared.fixMissingIfDue(client: c) }
                }
                .onChange(of: session.client?.token) { _, _ in
                    player.client = session.client
                    if session.client == nil { player.stopAndClear() }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var session: AppSession

    var body: some View {
        if session.isSignedIn {
            MainView()
        } else {
            LoginView()
        }
    }
}
