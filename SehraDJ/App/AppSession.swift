import Foundation
import SwiftUI

/// Holds the signed-in Jellyfin connection. Server URL and user id live in UserDefaults, the token in the Keychain.
@MainActor
final class AppSession: ObservableObject {
    static let defaultServer = "http://taikhana.tail7e02ce.ts.net:8097"

    @Published private(set) var client: JellyfinClient?
    @Published private(set) var username: String = ""
    @Published private(set) var serverURL: String = ""
    /// The owner's account (a Jellyfin administrator) sees everybody's song requests.
    @Published private(set) var isAdmin = false
    /// How many requests are still waiting (only counted for the owner).
    @Published var waitingRequests = 0

    private let defaults = UserDefaults.standard

    var isSignedIn: Bool { client?.token != nil && client?.userId != nil }

    let deviceId: String = {
        let key = "deviceId"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    init() {
        serverURL = defaults.string(forKey: "serverURL") ?? Self.defaultServer
        username = defaults.string(forKey: "username") ?? ""
        if let userId = defaults.string(forKey: "userId"),
           let token = Keychain.get("token"),
           let url = JellyfinClient.normalize(serverURL) {
            client = JellyfinClient(baseURL: url, deviceId: deviceId, token: token, userId: userId)
        }
    }

    func signIn(server: String, username: String, password: String) async throws {
        guard let url = JellyfinClient.normalize(server) else { throw JellyfinError.badURL }
        let c = JellyfinClient(baseURL: url, deviceId: deviceId)
        let auth = try await c.signIn(username: username, password: password)
        Keychain.set(auth.accessToken, for: "token")
        defaults.set(url.absoluteString, forKey: "serverURL")
        defaults.set(auth.user.id, forKey: "userId")
        defaults.set(username, forKey: "username")
        self.serverURL = url.absoluteString
        self.username = username
        self.client = c
    }

    /// Checks whether this account is the owner and, if so, how many requests are waiting.
    func refreshRequests() async {
        guard let c = client else { return }
        isAdmin = (try? await c.isAdmin()) ?? false
        if isAdmin, let list = try? await SongRequests.load(c, admin: true, myName: username) {
            waitingRequests = list.filter { !$0.isAdded }.count
        } else {
            waitingRequests = 0
        }
    }

    func signOut() {
        let c = client
        Task { await c?.signOut() }
        Keychain.delete("token")
        defaults.removeObject(forKey: "userId")
        client = nil
        isAdmin = false
        waitingRequests = 0
    }
}
