import SwiftUI

struct QueueView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let cur = player.current {
                    Section {
                        row(cur, highlight: true)
                    } header: { header("Now playing") }
                }
                if player.userCount > 0 {
                    Section {
                        ForEach(Array(player.userQueue.enumerated()), id: \.offset) { offset, t in
                            queueRow(t, at: player.index + 1 + offset)
                        }
                    } header: {
                        HStack {
                            header("Next in queue")
                            Spacer()
                            Button("Clear") { withAnimation { player.clearUserQueue() } }
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(theme.accent)
                        }
                    }
                }
                let ctx = player.contextUpNext
                if !ctx.isEmpty {
                    Section {
                        ForEach(Array(ctx.prefix(300).enumerated()), id: \.offset) { offset, t in
                            queueRow(t, at: player.index + 1 + player.userCount + offset)
                        }
                    } header: {
                        header(player.contextName.map { "Next from: \($0)" } ?? "Next up")
                    }
                }
                if player.upNext.isEmpty {
                    Text("Nothing queued after this song. Swipe right on any song, or use ⋯ > Add to queue.")
                        .font(.footnote)
                        .foregroundStyle(theme.subtext)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .themedBackground()
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu("Clear queue") {
                        Button("Clear songs I added", role: .destructive) { player.clearUserQueue() }
                            .disabled(player.userCount == 0)
                        Button("Clear everything after this song", role: .destructive) { player.clearUpNext() }
                    }
                    .disabled(player.upNext.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .presentationBackground(theme.backgroundColors.first ?? .black)
    }

    private func header(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .heavy))
            .foregroundStyle(theme.text)
            .textCase(nil)
    }

    private func queueRow(_ t: Track, at i: Int) -> some View {
        Button { player.jump(to: i) } label: { row(t, highlight: false) }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .swipeActions {
                Button(role: .destructive) {
                    player.removeFromQueue(at: i)
                } label: { Label("Remove", systemImage: "trash") }
            }
    }

    private func row(_ t: Track, highlight: Bool) -> some View {
        HStack(spacing: 12) {
            ArtworkView(itemId: t.imageItemId, size: 120, cornerRadius: 8).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(highlight ? theme.accent : theme.text).lineLimit(1)
                Text(t.artist).font(.system(size: 13)).foregroundStyle(theme.subtext).lineLimit(1)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }
}

struct LyricsView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var session: AppSession
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var lines: [LyricLine] = []
    @State private var loading = true

    private var activeIndex: Int? {
        guard lines.contains(where: { $0.startSeconds != nil }) else { return nil }
        return lines.lastIndex { ($0.startSeconds ?? .infinity) <= player.currentTime }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if loading {
                            ProgressView().frame(maxWidth: .infinity).padding(40)
                        } else if lines.isEmpty {
                            Text("No lyrics for this song. Jellyfin reads lyrics from .lrc files next to your music, or from tags.")
                                .foregroundStyle(theme.subtext)
                        }
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                            Text(l.text ?? "")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(activeIndex == nil || activeIndex == i ? theme.text : theme.subtext.opacity(0.6))
                                .id(i)
                                .onTapGesture { if let s = l.startSeconds { player.seek(to: s) } }
                        }
                    }
                    .padding(24)
                }
                .onChange(of: activeIndex) { _, i in
                    if let i { withAnimation { proxy.scrollTo(i, anchor: .center) } }
                }
            }
            .themedBackground()
            .navigationTitle(player.current?.title ?? "Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .task(id: player.current?.id) {
            loading = true
            lines = []
            if let id = player.current?.id, let c = session.client {
                lines = (try? await c.lyrics(itemId: id)) ?? []
            }
            loading = false
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var themeRaw = ThemeKind.aurora.rawValue
    @ObservedObject private var photos = ArtistPhotos.shared

    var body: some View {
        NavigationStack {
            List {
                Section("Theme") {
                    ForEach(ThemeKind.allCases) { k in
                        Button { themeRaw = k.rawValue } label: {
                            HStack(spacing: 14) {
                                Circle()
                                    .fill(LinearGradient(colors: Theme.make(k).backgroundColors + [Theme.make(k).accent],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .frame(width: 30, height: 30)
                                    .overlay(Circle().stroke(theme.line))
                                Text(k.label).foregroundStyle(theme.text)
                                Spacer()
                                if themeRaw == k.rawValue {
                                    Image(systemName: "checkmark").foregroundStyle(theme.accent)
                                }
                            }
                        }
                    }
                }
                .listRowBackground(theme.card)

                Section {
                    Button {
                        if let c = session.client { Task { await photos.fixMissing(client: c) } }
                    } label: {
                        HStack {
                            Label("Find missing artist photos", systemImage: "person.crop.circle.badge.plus")
                            Spacer()
                            if photos.running { ProgressView() }
                        }
                    }
                    .disabled(photos.running)
                    if let r = photos.lastResult {
                        Text(r).font(.footnote).foregroundStyle(theme.subtext)
                    }
                } header: {
                    Text("Artist photos")
                } footer: {
                    Text("Looks up artists that have no photo on Deezer and saves the photo to your Jellyfin server, so it shows in every app. Runs by itself once a day too.")
                }
                .listRowBackground(theme.card)

                Section("Server") {
                    LabeledContent("Address", value: session.serverURL)
                    LabeledContent("Signed in as", value: session.username)
                    Button("Sign out", role: .destructive) {
                        session.signOut()
                        dismiss()
                    }
                }
                .listRowBackground(theme.card)

                Section {
                    LabeledContent("Version", value: "\(JellyfinClient.clientVersion) (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"))")
                }
                .listRowBackground(theme.card)
            }
            .themedBackground()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .environment(\.theme, Theme.make(ThemeKind(rawValue: themeRaw) ?? .aurora))
        .preferredColorScheme(Theme.make(ThemeKind(rawValue: themeRaw) ?? .aurora).colorScheme)
    }
}
