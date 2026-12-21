import SwiftUI

struct LoginView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.theme) private var theme

    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: Field?

    enum Field { case server, user, pass }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Image("Logo")
                    .resizable()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                    .padding(.top, 60)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sehra DJ")
                        .font(.system(size: 38, weight: .heavy, design: .rounded))
                    Text("Sign in to your Jellyfin server.")
                        .foregroundStyle(theme.subtext)
                }

                VStack(spacing: 12) {
                    field("Server address", text: $server, field: .server, keyboard: .URL)
                    field("Username", text: $username, field: .user)
                    SecureField("Password", text: $password)
                        .focused($focus, equals: .pass)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .onSubmit(signIn)
                        .padding(16)
                        .background(theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                if let error {
                    Text(error)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(theme.isDark ? Color(hex: 0xFFB4B4) : Color(hex: 0xB42318))
                }

                Button(action: signIn) {
                    HStack {
                        if busy { ProgressView().tint(theme.onAccent) }
                        Text(busy ? "Signing in" : "Sign in").fontWeight(.bold)
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(theme.accent, in: Capsule())
                    .foregroundStyle(theme.onAccent)
                }
                .disabled(busy || username.isEmpty || server.isEmpty)

                Text("Away from home, keep Tailscale switched on so the app can reach your server.")
                    .font(.footnote)
                    .foregroundStyle(theme.subtext)
            }
            .padding(24)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
            .foregroundStyle(theme.text)
        }
        .themedBackground()
        .onAppear {
            if server.isEmpty { server = session.serverURL }
            if username.isEmpty { username = session.username }
        }
    }

    private func field(_ title: String, text: Binding<String>, field: Field, keyboard: UIKeyboardType = .default) -> some View {
        TextField(title, text: text)
            .focused($focus, equals: field)
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.next)
            .onSubmit { focus = field == .server ? .user : .pass }
            .padding(16)
            .background(theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func signIn() {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            do {
                try await session.signIn(server: server, username: username, password: password)
                password = ""
            } catch let e as JellyfinError {
                error = e.errorDescription
            } catch {
                self.error = "Couldn't reach the server. Is Tailscale on? (\(error.localizedDescription))"
            }
            busy = false
        }
    }
}
