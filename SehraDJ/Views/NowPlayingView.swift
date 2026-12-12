import SwiftUI
import UIKit
import MediaPlayer
import AVFoundation

private let npPurple = Color(hex: 0xA43BF0)
private let npBlue = Color(hex: 0x3B5BFF)
private let npGradient = LinearGradient(colors: [npPurple, npBlue], startPoint: .topLeading, endPoint: .bottomTrailing)

/// Concept D, "Soft dial": round artwork inside a volume arc, waveform scrubber,
/// Lyrics and Album side tabs, and a floating dark control bar.
struct NowPlayingView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var session: AppSession
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var router: Router

    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var favorite = false
    @State private var scrubbing: Double?
    @StateObject private var volume = VolumeController()

    private var soft: Color { theme.isDark ? theme.card : Color(hex: 0xEEF0F7) }
    private var pill: Color { theme.isDark ? Color.black.opacity(0.75) : Color(hex: 0x111018) }

    @State private var toast: String?

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            if let t = player.current {
                GeometryReader { geo in
                    // Everything scales from one number, so it looks right on an iPhone SE, a Pro Max and an iPad.
                    let s = min(max(min(geo.size.width / 390, geo.size.height / 800), 0.85), 1.7)
                    let dial = min(geo.size.width * 0.78, geo.size.height * 0.40, 300 * s)
                    ZStack {
                        content(t, dial: dial, s: s)
                            .frame(maxWidth: min(geo.size.width, 420 * s))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        sideTabs(s: s)
                    }
                }
            } else {
                Text("Nothing playing").foregroundStyle(theme.subtext)
            }
            VolumeViewHost(controller: volume).frame(width: 120, height: 40).allowsHitTesting(false).offset(y: -2000)
        }
        .foregroundStyle(theme.text)
        .sheet(isPresented: $showQueue) { QueueView() }
        .sheet(isPresented: $showLyrics) { LyricsView() }
        .task(id: player.current?.id) { await loadFavorite() }
        .gesture(DragGesture().onEnded { v in if v.translation.height > 120 { dismiss() } })
        .animation(.spring(duration: 0.3), value: toast)
    }

    @ViewBuilder
    private var background: some View {
        if theme.isDark {
            theme.background
        } else {
            Color(hex: 0xEEF0F7)
        }
    }

    private func content(_ t: Track, dial: CGFloat, s: CGFloat) -> some View {
        VStack(spacing: 0) {
            topBar(s: s)
            Spacer(minLength: 8)
            VolumeDial(volume: volume, track: t, soft: soft, trackColor: theme.isDark ? theme.line : Color(hex: 0xD6DAE6))
                .frame(width: dial, height: dial)
            VStack(spacing: 4 * s) {
                Text(t.title)
                    .font(.system(size: 24 * s, weight: .heavy))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text(t.artist)
                    .font(.system(size: 15 * s))
                    .foregroundStyle(theme.subtext)
                    .lineLimit(1)
            }
            .padding(.horizontal, 44)
            .frame(maxWidth: .infinity)
            .padding(.top, 22 * s)

            WaveformScrubber(seed: t.id, progress: progress, idle: theme.isDark ? theme.line : Color(hex: 0xC9CEDD)) { p in
                scrubbing = p
            } onCommit: { p in
                player.seek(to: p * player.duration)
                scrubbing = nil
            }
            .frame(height: 54 * s)
            .padding(.horizontal, 24)
            .padding(.top, 20 * s)

            HStack {
                Text(formatTime((scrubbing ?? progress) * player.duration)).foregroundStyle(npBlue)
                Spacer()
                Text(formatTime(player.duration)).foregroundStyle(theme.subtext)
            }
            .font(.system(size: 12 * s, weight: .bold).monospacedDigit())
            .padding(.horizontal, 26)
            .padding(.top, 4)

            transport(s: s).padding(.top, 18 * s)
            Spacer(minLength: 8)
            ZStack(alignment: .top) {
                bottomBar(s: s)
                if let toast {
                    Text(toast)
                        .font(.system(size: 14 * min(s, 1.3), weight: .bold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(theme.isDark ? Color.white : Color(hex: 0x1C1530), in: Capsule())
                        .foregroundStyle(theme.isDark ? Color.black : Color.white)
                        .offset(y: -50 * min(s, 1.3))
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
        .padding(.bottom, 8)
    }

    private func say(_ text: String) {
        toast = text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if toast == text { toast = nil }
        }
    }

    private var progress: Double {
        guard player.duration > 0 else { return 0 }
        return min(max(player.currentTime / player.duration, 0), 1)
    }

    private func topBar(s: CGFloat) -> some View {
        HStack {
            softButton("chevron.down", label: "Close", s: s) { dismiss() }
            Spacer()
            Text("Now Playing")
                .font(.system(size: 13 * s, weight: .bold))
                .padding(.horizontal, 22 * s)
                .padding(.vertical, 12 * s)
                .background(pill, in: RoundedRectangle(cornerRadius: 14 * s, style: .continuous))
                .foregroundStyle(.white)
            Spacer()
            softButton("list.bullet", label: "Up next", s: s) { showQueue = true }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
    }

    /// Lyrics and Album tabs pinned to the screen edges, at the middle of the screen.
    private func sideTabs(s: CGFloat) -> some View {
        HStack {
            Button { showLyrics = true } label: {
                Text("Lyrics")
                    .font(.system(size: 12 * s, weight: .bold))
                    .fixedSize()
                    .rotationEffect(.degrees(-90))
                    .frame(width: 34 * s, height: 104 * s)
                    .background(pill, in: UnevenRoundedRectangle(bottomTrailingRadius: 18, topTrailingRadius: 18))
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Lyrics")
            Spacer()
            Button { Task { await openAlbum() } } label: {
                Text("Album")
                    .font(.system(size: 12 * s, weight: .bold))
                    .fixedSize()
                    .rotationEffect(.degrees(90))
                    .frame(width: 34 * s, height: 104 * s)
                    .background(LinearGradient(colors: [npPurple, npBlue], startPoint: .top, endPoint: .bottom),
                                in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18))
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Go to album")
        }
        .buttonStyle(.plain)
        .frame(maxHeight: .infinity)
        .ignoresSafeArea(edges: .horizontal)
    }

    private func transport(s: CGFloat) -> some View {
        HStack(spacing: 34 * s) {
            softCircle("backward.end.fill", label: "Previous", s: s) { player.previous() }
            Button { player.togglePlayPause() } label: {
                ZStack {
                    Circle().fill(npGradient)
                    if player.isBuffering {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28 * s, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 78 * s, height: 78 * s)
                .shadow(color: npPurple.opacity(0.45), radius: 14, y: 10)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            softCircle("forward.end.fill", label: "Next", s: s) { player.next() }
        }
    }

    private func bottomBar(s: CGFloat) -> some View {
        HStack {
            Button {
                player.repeatMode = player.repeatMode.next
                switch player.repeatMode {
                case .off: say("Repeat off")
                case .all: say("Repeating the queue")
                case .one: say("Repeating this song")
                }
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.system(size: 20 * s, weight: .semibold))
                    .foregroundStyle(player.repeatMode == .off ? Color.white.opacity(0.75) : Color(hex: 0xB06BFF))
                    .frame(maxWidth: .infinity, minHeight: 56 * s)
            }
            .accessibilityLabel("Repeat")
            Button {
                toggleFavorite()
                say(favorite ? "Added to favourites" : "Removed from favourites")
            } label: {
                Image(systemName: favorite ? "heart.fill" : "heart")
                    .font(.system(size: 22 * s, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xB06BFF))
                    .frame(maxWidth: .infinity, minHeight: 56 * s)
            }
            .accessibilityLabel("Favourite")
            Button {
                player.toggleShuffle()
                say(player.shuffle ? "Shuffle on" : "Shuffle off")
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 20 * s, weight: .semibold))
                    .foregroundStyle(player.shuffle ? Color(hex: 0xB06BFF) : Color.white.opacity(0.75))
                    .frame(maxWidth: .infinity, minHeight: 56 * s)
            }
            .accessibilityLabel("Shuffle")
        }
        .buttonStyle(.plain)
        .padding(.vertical, 6)
        .background(pill, in: RoundedRectangle(cornerRadius: 24 * s, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 10)
        .padding(.horizontal, 22)
    }

    private func softButton(_ icon: String, label: String, s: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18 * s, weight: .bold))
                .frame(width: 46 * s, height: 46 * s)
                .background(soft, in: RoundedRectangle(cornerRadius: 14 * s, style: .continuous))
                .modifier(SoftShadow(dark: theme.isDark))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func softCircle(_ icon: String, label: String, s: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18 * s, weight: .bold))
                .frame(width: 54 * s, height: 54 * s)
                .background(soft, in: Circle())
                .modifier(SoftShadow(dark: theme.isDark))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func loadFavorite() async {
        favorite = false
        guard let id = player.current?.id, let c = session.client else { return }
        if let item = try? await c.item(id) { favorite = item.isFavorite }
    }

    private func toggleFavorite() {
        guard let id = player.current?.id else { return }
        favorite.toggle()
        let f = favorite
        let c = session.client
        Task { try? await c?.setFavorite(id, f) }
    }

    private func openAlbum() async {
        guard let albumId = player.current?.albumId, let c = session.client else { return }
        if let album = try? await c.item(albumId) { router.open(album) }
    }
}

struct SoftShadow: ViewModifier {
    let dark: Bool
    func body(content: Content) -> some View {
        if dark {
            content.shadow(color: .black.opacity(0.5), radius: 8, x: 5, y: 5)
        } else {
            content
                .shadow(color: Color(hex: 0xA0AAC8, alpha: 0.55), radius: 8, x: 5, y: 5)
                .shadow(color: .white, radius: 8, x: -5, y: -5)
        }
    }
}

/// Round artwork with a 270 degree arc around it that sets the phone volume.
private struct VolumeDial: View {
    @ObservedObject var volume: VolumeController
    let track: Track
    let soft: Color
    let trackColor: Color

    private let sweep: Double = 270
    private let start: Double = 135 // degrees, measured clockwise from 3 o'clock

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let r = size / 2 - 12
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let v = Double(volume.value)
            let knobAngle = Angle.degrees(start + sweep * v)
            ZStack {
                ArcShape(start: start, sweep: sweep)
                    .stroke(trackColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                ArcShape(start: start, sweep: sweep * v)
                    .stroke(LinearGradient(colors: [npBlue, npPurple], startPoint: .bottomLeading, endPoint: .topTrailing),
                            style: StrokeStyle(lineWidth: 8, lineCap: .round))
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(npPurple, lineWidth: 3))
                    .frame(width: 22, height: 22)
                    .position(x: c.x + r * cos(knobAngle.radians), y: c.y + r * sin(knobAngle.radians))
                ArtworkView(itemId: track.imageItemId, size: 600, circle: true)
                    .padding(6)
                    .background(soft, in: Circle())
                    .frame(width: size * 0.72, height: size * 0.72)
                    .modifier(SoftShadow(dark: false))
                    .position(c)
                Image(systemName: "speaker.fill")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .position(x: c.x - r * 0.95, y: c.y + r * 0.98)
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .position(x: c.x + r * 0.95, y: c.y + r * 0.98)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let dx = g.location.x - c.x, dy = g.location.y - c.y
                        let dist = sqrt(dx * dx + dy * dy)
                        guard dist > size * 0.36 else { return } // ignore drags on the artwork itself
                        var deg = atan2(dy, dx) * 180 / .pi
                        if deg < 0 { deg += 360 }
                        var rel = deg - start
                        if rel < 0 { rel += 360 }
                        if rel > sweep { rel = rel > sweep + (360 - sweep) / 2 ? 0 : sweep }
                        volume.set(Float(rel / sweep))
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Volume")
            .accessibilityValue("\(Int(v * 100)) percent")
            .accessibilityAdjustableAction { dir in
                volume.set(volume.value + (dir == .increment ? 0.0625 : -0.0625))
            }
        }
    }
}

private struct ArcShape: Shape {
    let start: Double
    let sweep: Double
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = min(rect.width, rect.height) / 2 - 12
        p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: r,
                 startAngle: .degrees(start), endAngle: .degrees(start + sweep), clockwise: false)
        return p
    }
}

/// A waveform-looking scrubber. The bar heights are a stable pattern per song (Jellyfin has no waveform data).
private struct WaveformScrubber: View {
    let seed: String
    let progress: Double
    let idle: Color
    let onChange: (Double) -> Void
    let onCommit: (Double) -> Void

    @State private var dragging: Double?

    private var heights: [CGFloat] {
        var h = UInt64(5381)
        for b in seed.utf8 { h = (h &* 33) &+ UInt64(b) }
        return (0..<46).map { i in
            h = h &* 6364136223846793005 &+ 1442695040888963407
            let noise = Double((h >> 33) % 1000) / 1000
            let shape = abs(sin(Double(i) * 0.45)) * 0.5 + 0.25
            return CGFloat(min(1, max(0.15, shape * 0.7 + noise * 0.45)))
        }
    }

    var body: some View {
        GeometryReader { geo in
            let p = dragging ?? progress
            let bars = heights
            HStack(alignment: .center, spacing: 2) {
                ForEach(bars.indices, id: \.self) { i in
                    let f = Double(i) / Double(bars.count)
                    Capsule()
                        .fill(f < p ? AnyShapeStyle(barColor(f / max(p, 0.01))) : AnyShapeStyle(idle))
                        .frame(height: geo.size.height * bars[i])
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let v = min(max(g.location.x / geo.size.width, 0), 1)
                        dragging = v
                        onChange(v)
                    }
                    .onEnded { g in
                        let v = min(max(g.location.x / geo.size.width, 0), 1)
                        dragging = nil
                        onCommit(v)
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Song position")
        .accessibilityValue("\(Int(progress * 100)) percent")
    }

    private func barColor(_ f: Double) -> Color {
        Color(red: (164 + (59 - 164) * f) / 255, green: (59 + (91 - 59) * f) / 255, blue: (240 + (255 - 240) * f) / 255)
    }
}

/// Reads and sets the system volume. iOS only lets apps change it through MPVolumeView's slider,
/// so we keep one MPVolumeView alive (almost invisible) and drive its slider.
@MainActor
final class VolumeController: ObservableObject {
    @Published var value: Float = AVAudioSession.sharedInstance().outputVolume
    let volumeView: MPVolumeView = {
        let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 120, height: 40))
        v.showsRouteButton = false
        return v
    }()
    private var observation: NSKeyValueObservation?

    init() {
        try? AVAudioSession.sharedInstance().setActive(true)
        value = AVAudioSession.sharedInstance().outputVolume
        observation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let v = change.newValue else { return }
            Task { @MainActor in self?.value = v }
        }
    }

    private func findSlider(in view: UIView) -> UISlider? {
        if let s = view as? UISlider { return s }
        for sub in view.subviews {
            if let s = findSlider(in: sub) { return s }
        }
        return nil
    }

    func set(_ v: Float) {
        let clamped = min(max(v, 0), 1)
        value = clamped
        guard let slider = findSlider(in: volumeView) else { return }
        // Setting it on the next run loop turn is what makes iOS actually apply it.
        DispatchQueue.main.async {
            slider.setValue(clamped, animated: false)
            slider.sendActions(for: .valueChanged)
            slider.sendActions(for: .touchUpInside)
        }
    }
}

private struct VolumeViewHost: UIViewRepresentable {
    let controller: VolumeController

    func makeUIView(context: Context) -> UIView {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 120, height: 40))
        container.isUserInteractionEnabled = false
        container.alpha = 0.02
        container.addSubview(controller.volumeView)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
