import SwiftUI

/// Lets any screen (or sheet) ask the main view to open an album, artist or the queue.
@MainActor
final class Router: ObservableObject {
    @Published var homePath = NavigationPath()
    @Published var searchPath = NavigationPath()
    @Published var libraryPath = NavigationPath()
    @Published var tab: MainTab = .home
    @Published var showQueue = false
    @Published var showNowPlaying = false
    @Published var toast: Toast?

    struct Toast: Equatable {
        let id = UUID()
        let message: String
        let opensQueue: Bool
    }

    func showToast(_ message: String, opensQueue: Bool = false) {
        let t = Toast(message: message, opensQueue: opensQueue)
        toast = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.toast == t { self?.toast = nil }
        }
    }

    /// Tapping the tab you're already on goes back to its first screen, like every iOS app.
    func popToRoot(_ t: MainTab) {
        switch t {
        case .home: homePath = NavigationPath()
        case .search: searchPath = NavigationPath()
        case .library: libraryPath = NavigationPath()
        }
    }

    func open(_ item: BaseItem) {
        showNowPlaying = false
        switch tab {
        case .home: homePath.append(item)
        case .search: searchPath.append(item)
        case .library: libraryPath.append(item)
        }
    }
}
