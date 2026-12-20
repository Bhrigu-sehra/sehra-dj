import SwiftUI

/// "Request a song": a short form, opened from search.
struct RequestSongSheet: View {
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var router: Router
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State var song: String
    @State private var artist = ""
    @State private var note = ""
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Song name", text: $song)
                    TextField("Singer (optional)", text: $artist)
                    TextField("Note: album, link or version (optional)", text: $note, axis: .vertical)
                } footer: {
                    Text("Can't find a song? Send a request and it will be added to the library. You'll see it marked Added under Requests.")
                }
                .listRowBackground(theme.card)

                if let error {
                    Text(error).foregroundStyle(.red).listRowBackground(Color.clear)
                }

                Section {
                    Button {
                        Task { await send() }
                    } label: {
                        HStack {
                            Spacer()
                            if sending { ProgressView().tint(theme.onAccent) } else {
                                Label("Send request", systemImage: "paperplane.fill").font(.system(size: 17, weight: .bold))
                            }
                            Spacer()
                        }
                        .foregroundStyle(theme.onAccent)
                        .padding(.vertical, 6)
                    }
                    .disabled(sending || song.trimmingCharacters(in: .whitespaces).isEmpty)
                    .listRowBackground(theme.accent)
                }
            }
            .themedBackground()
            .navigationTitle("Request a song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func send() async {
        guard let c = session.client else { return }
        sending = true
        error = nil
        do {
            try await SongRequests.send(c, song: song, artist: artist, note: note)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
            router.showToast("Request sent")
            await session.refreshRequests()
        } catch {
            self.error = friendlyError(error)
            sending = false
        }
    }
}

/// The list of requests. Everyone sees their own; the owner sees everybody's and can mark them added.
struct RequestsView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var list: [SongRequest] = []
    @State private var loading = true
    @State private var error: String?
    @State private var asking = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { asking = true } label: {
                        Label("Request a song", systemImage: "paperplane.fill").font(.system(size: 16, weight: .semibold))
                    }
                } footer: {
                    if session.isAdmin {
                        Text("Requests from everyone who uses Sehra DJ. Add the song to your music folder, then swipe or tap the tick to mark it Added so they know.")
                    }
                }
                .listRowBackground(theme.card)

                if loading {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                } else if let error {
                    Text(error).foregroundStyle(theme.subtext).listRowBackground(Color.clear)
                } else if list.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "tray").font(.system(size: 30))
                        Text("No requests yet.")
                    }
                    .foregroundStyle(theme.subtext)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(list) { r in row(r) }
                    }
                    .listRowBackground(theme.card)
                }
            }
            .themedBackground()
            .navigationTitle(session.isAdmin ? "Song requests" : "My requests")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .refreshable { await reload() }
        }
        .sheet(isPresented: $asking, onDismiss: { Task { await reload() } }) {
            RequestSongSheet(song: "")
        }
        .task { await reload() }
    }

    @ViewBuilder
    private func row(_ r: SongRequest) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(r.song).font(.system(size: 16, weight: .semibold)).foregroundStyle(theme.text)
                    .opacity(r.isAdded ? 0.7 : 1)
                Text(subtitle(r)).font(.footnote).foregroundStyle(theme.subtext).lineLimit(2)
            }
            Spacer()
            Text(r.isAdded ? "Added" : "Waiting")
                .font(.system(size: 11, weight: .heavy))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(r.isAdded ? theme.accent.opacity(0.22) : theme.line, in: Capsule())
                .foregroundStyle(r.isAdded ? theme.accent : theme.subtext)
            if session.isAdmin && !r.isAdded {
                Button { act { try await SongRequests.setStatus($0, r, added: true) } } label: {
                    Image(systemName: "checkmark.circle").font(.system(size: 22))
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent)
                .accessibilityLabel("Mark as added")
            }
        }
        .swipeActions(edge: .trailing) {
            if session.isAdmin || !r.isAdded {
                Button(role: .destructive) { act { try await SongRequests.delete($0, r) } } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
            if session.isAdmin {
                Button { act { try await SongRequests.setStatus($0, r, added: !r.isAdded) } } label: {
                    Label(r.isAdded ? "Waiting" : "Added", systemImage: r.isAdded ? "arrow.uturn.backward" : "checkmark")
                }
                .tint(.green)
            }
        }
    }

    private func subtitle(_ r: SongRequest) -> String {
        var parts: [String] = []
        if let a = r.artist { parts.append(a) }
        if session.isAdmin, let by = r.by { parts.append("asked by \(by)") }
        if let d = r.date { parts.append(d.formatted(.dateTime.day().month(.abbreviated))) }
        if let n = r.note { parts.append(n) }
        return parts.joined(separator: " · ")
    }

    private func act(_ change: @escaping (JellyfinClient) async throws -> Void) {
        guard let c = session.client else { return }
        Task {
            do { try await change(c) } catch { self.error = friendlyError(error) }
            await reload()
        }
    }

    private func reload() async {
        guard let c = session.client else { return }
        await session.refreshRequests()
        do {
            list = try await SongRequests.load(c, admin: session.isAdmin, myName: session.username)
            error = nil
        } catch {
            self.error = friendlyError(error)
        }
        loading = false
    }
}
