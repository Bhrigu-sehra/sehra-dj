import Foundation
import AVFoundation
import MediaPlayer
import Combine
import UIKit

enum RepeatMode: String, Codable {
    case off, all, one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// What gets saved so "Continue" can pick up exactly where you left off.
private struct SavedPlayback: Codable {
    var queue: [Track]
    var original: [Track]
    var index: Int
    var position: TimeInterval
    var shuffle: Bool
    var repeatMode: RepeatMode
}

/// The audio engine. AVQueuePlayer for playback (always holding the next song so changes are gapless),
/// MPNowPlayingInfoCenter + MPRemoteCommandCenter so the lock screen, AirPods, CarPlay's Now Playing
/// screen and steering wheel buttons all work.
@MainActor
final class Player: ObservableObject {
    @Published private(set) var queue: [Track] = []
    @Published private(set) var index: Int = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var shuffle = false
    @Published var repeatMode: RepeatMode = .off {
        didSet { repeatModeChanged() }
    }
    @Published private(set) var hasSavedSession = false
    @Published var lastError: String?

    var client: JellyfinClient?

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: [Track] { index + 1 < queue.count ? Array(queue[(index + 1)...]) : [] }

    private var original: [Track] = []
    private let player = AVQueuePlayer()
    private var itemIndex: [ObjectIdentifier: Int] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var timeObserver: Any?
    private var lastReportAt = Date.distantPast
    private var lastSaveAt = Date.distantPast
    private var reportedItemId: String?
    private var artworkTask: Task<Void, Never>?
    private var pendingSeek: TimeInterval?
    private var consecutiveFailures = 0

    private static let saveKey = "savedPlayback"

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
        hasSavedSession = UserDefaults.standard.data(forKey: Self.saveKey) != nil
    }

    // MARK: - Public controls

    func play(_ tracks: [Track], startAt: Int = 0, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        original = tracks
        if shuffled {
            queue = tracks.shuffled()
            shuffle = true
            index = 0
        } else {
            queue = tracks
            shuffle = false
            index = min(max(startAt, 0), tracks.count - 1)
        }
        startCurrent(at: 0)
    }

    func playItems(_ items: [BaseItem], startAt: Int = 0, shuffled: Bool = false) {
        play(items.filter { $0.type == "Audio" || $0.type == nil }.map(Track.init), startAt: startAt, shuffled: shuffled)
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        if player.currentItem == nil, current != nil {
            startCurrent(at: currentTime)
            return
        }
        activateSession()
        player.play()
        reportProgressNow()
    }

    func pause() {
        player.pause()
        saveState()
        reportProgressNow()
    }

    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count {
            index += 1
        } else if repeatMode == .all {
            index = 0
        } else {
            return
        }
        startCurrent(at: 0)
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentTime > 3 || index == 0 {
            seek(to: 0)
            return
        }
        index -= 1
        startCurrent(at: 0)
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        startCurrent(at: 0)
    }

    func seek(to time: TimeInterval) {
        currentTime = time
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlayingTime() }
        }
    }

    func toggleShuffle() {
        guard let cur = current else { shuffle.toggle(); return }
        if shuffle {
            queue = original
            index = original.firstIndex(of: cur) ?? 0
            shuffle = false
        } else {
            var rest = queue
            rest.remove(at: index)
            rest.shuffle()
            queue = [cur] + rest
            index = 0
            shuffle = true
        }
        rebuildUpcoming()
        saveState()
    }

    func addNext(_ track: Track) {
        if queue.isEmpty { play([track]); return }
        queue.insert(track, at: index + 1)
        original.append(track)
        rebuildUpcoming()
    }

    func addToQueue(_ track: Track) {
        if queue.isEmpty { play([track]); return }
        queue.append(track)
        original.append(track)
        rebuildUpcoming()
    }

    func removeFromQueue(at i: Int) {
        guard queue.indices.contains(i), i != index else { return }
        queue.remove(at: i)
        if i < index { index -= 1 }
        rebuildUpcoming()
    }

    /// "Continue": restore the saved queue and position and start playing.
    func continueLastSession() {
        guard let data = UserDefaults.standard.data(forKey: Self.saveKey),
              let saved = try? JSONDecoder().decode(SavedPlayback.self, from: data),
              !saved.queue.isEmpty else { return }
        queue = saved.queue
        original = saved.original.isEmpty ? saved.queue : saved.original
        index = min(saved.index, saved.queue.count - 1)
        shuffle = saved.shuffle
        repeatMode = saved.repeatMode
        startCurrent(at: saved.position)
    }

    var savedSessionTitle: String? {
        guard let data = UserDefaults.standard.data(forKey: Self.saveKey),
              let saved = try? JSONDecoder().decode(SavedPlayback.self, from: data),
              saved.queue.indices.contains(saved.index) else { return nil }
        return saved.queue[saved.index].title
    }

    func stopAndClear() {
        if let id = current?.id { reportStopped(id) }
        player.removeAllItems()
        queue = []
        original = []
        index = 0
        isPlaying = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - Queue plumbing

    private func makeItem(for i: Int) -> AVPlayerItem? {
        guard let client, queue.indices.contains(i) else { return nil }
        let asset = AVURLAsset(url: client.streamURL(itemId: queue[i].id))
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30
        itemIndex[ObjectIdentifier(item)] = i
        return item
    }

    private func nextIndex(after i: Int) -> Int? {
        if repeatMode == .one { return nil }
        if i + 1 < queue.count { return i + 1 }
        if repeatMode == .all && !queue.isEmpty { return 0 }
        return nil
    }

    private func startCurrent(at position: TimeInterval) {
        guard current != nil else { return }
        if let previous = reportedItemId { reportStopped(previous) }
        player.removeAllItems()
        itemIndex.removeAll()
        guard let item = makeItem(for: index) else {
            lastError = "Not connected to a server."
            return
        }
        player.insert(item, after: nil)
        if let n = nextIndex(after: index), let nextItem = makeItem(for: n) {
            player.insert(nextItem, after: item)
        }
        player.actionAtItemEnd = repeatMode == .one ? .none : .advance
        currentTime = position
        duration = current?.duration ?? 0
        pendingSeek = position > 1 ? position : nil
        if let seekTo = pendingSeek {
            player.seek(to: CMTime(seconds: seekTo, preferredTimescale: 600))
            pendingSeek = nil
        }
        activateSession()
        player.play()
        trackDidChange()
    }

    /// Keep exactly one upcoming item queued behind the current one.
    private func rebuildUpcoming() {
        guard let currentItem = player.currentItem else { return }
        for item in player.items() where item !== currentItem {
            player.remove(item)
        }
        itemIndex = itemIndex.filter { $0.key == ObjectIdentifier(currentItem) }
        itemIndex[ObjectIdentifier(currentItem)] = index
        if let n = nextIndex(after: index), let nextItem = makeItem(for: n) {
            player.insert(nextItem, after: currentItem)
        }
        player.actionAtItemEnd = repeatMode == .one ? .none : .advance
    }

    private func repeatModeChanged() {
        rebuildUpcoming()
        saveState()
    }

    private func trackDidChange() {
        guard let track = current else { return }
        duration = track.duration ?? 0
        consecutiveFailures = 0
        updateNowPlayingInfo()
        loadArtwork(for: track)
        reportedItemId = track.id
        let ticks = Int64(currentTime * 10_000_000)
        let c = client
        Task { await c?.reportStart(itemId: track.id, positionTicks: ticks, paused: false) }
        saveState()
    }

    // MARK: - Observing AVPlayer

    private func observePlayer() {
        player.publisher(for: \.currentItem)
            .receive(on: RunLoop.main)
            .sink { [weak self] item in self?.currentItemChanged(item) }
            .store(in: &cancellables)

        player.publisher(for: \.timeControlStatus)
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                guard let self else { return }
                self.isPlaying = status == .playing || (status == .waitingToPlayAtSpecifiedRate)
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate
                self.updateNowPlayingTime()
            }
            .store(in: &cancellables)

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in self?.tick(time) }
        }

        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
                if self.repeatMode == .one {
                    self.player.seek(to: .zero)
                    self.player.play()
                    self.trackDidChange()
                } else if self.player.items().count <= 1 {
                    // End of the queue.
                    if let id = self.current?.id { self.reportStopped(id) }
                    self.reportedItemId = nil
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.handleFailure() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in self?.handleInterruption(note) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
                if reason == .oldDeviceUnavailable { self?.pause() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.saveState() }
            .store(in: &cancellables)
    }

    private var statusCancellable: AnyCancellable?

    private func currentItemChanged(_ item: AVPlayerItem?) {
        statusCancellable = item?.publisher(for: \.status)
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                guard let self else { return }
                if status == .failed { self.handleFailure() }
                if status == .readyToPlay, let item, item.duration.isNumeric {
                    let d = item.duration.seconds
                    if d.isFinite && d > 0 { self.duration = d; self.updateNowPlayingInfo() }
                }
            }
        guard let item else { return }
        guard let i = itemIndex[ObjectIdentifier(item)] else { return }
        if i != index {
            // AVQueuePlayer moved on by itself (gapless advance).
            if let previous = reportedItemId { reportStopped(previous, atEnd: true) }
            index = i
            currentTime = 0
            trackDidChange()
            if let n = nextIndex(after: index), let nextItem = makeItem(for: n) {
                player.insert(nextItem, after: item)
            }
        }
    }

    private func handleFailure() {
        consecutiveFailures += 1
        let name = current?.title ?? "This song"
        lastError = "\(name) couldn't be played. Check that Tailscale is connected."
        if consecutiveFailures < 3, nextIndex(after: index) != nil {
            let failures = consecutiveFailures
            next()
            consecutiveFailures = failures
        }
    }

    private func tick(_ time: CMTime) {
        let t = time.seconds
        if t.isFinite { currentTime = t }
        let now = Date()
        if now.timeIntervalSince(lastReportAt) > 10 {
            lastReportAt = now
            reportProgressNow()
        }
        if now.timeIntervalSince(lastSaveAt) > 5 {
            lastSaveAt = now
            saveState()
        }
    }

    // MARK: - Audio session

    private func configureAudioSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, policy: .longFormAudio)
    }

    private func activateSession() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .ended,
           let optRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt,
           AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume) {
            resume()
        }
    }

    // MARK: - Lock screen, CarPlay Now Playing, steering wheel

    private func configureRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: e.positionTime) }
            return .success
        }
        c.changeShuffleModeCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggleShuffle() }
            return .success
        }
        c.changeRepeatModeCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.repeatMode = self.repeatMode.next
            }
            return .success
        }
        c.skipForwardCommand.isEnabled = false
        c.skipBackwardCommand.isEnabled = false
    }

    private func updateNowPlayingInfo() {
        guard let t = current else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        if (info[MPMediaItemPropertyPersistentID] as? String) != t.id {
            info = [:]
        }
        info[MPMediaItemPropertyPersistentID] = t.id
        info[MPMediaItemPropertyTitle] = t.title
        info[MPMediaItemPropertyArtist] = t.artist
        info[MPMediaItemPropertyAlbumTitle] = t.album ?? ""
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index
        info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.count
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func updateNowPlayingTime() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPMediaItemPropertyPlaybackDuration] = duration
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func loadArtwork(for track: Track) {
        artworkTask?.cancel()
        guard let url = client?.imageURL(itemId: track.imageItemId, size: 600) else { return }
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data), !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.current?.id == track.id else { return }
                let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                info[MPMediaItemPropertyArtwork] = art
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
        }
    }

    // MARK: - Jellyfin reporting and persistence

    private func reportProgressNow() {
        guard let id = current?.id else { return }
        let ticks = Int64(currentTime * 10_000_000)
        let paused = !isPlaying
        let c = client
        Task { await c?.reportProgress(itemId: id, positionTicks: ticks, paused: paused) }
    }

    private func reportStopped(_ id: String, atEnd: Bool = false) {
        let seconds = atEnd ? (queue.first(where: { $0.id == id })?.duration ?? currentTime) : currentTime
        let ticks = Int64(seconds * 10_000_000)
        let c = client
        Task { await c?.reportStopped(itemId: id, positionTicks: ticks) }
        if reportedItemId == id { reportedItemId = nil }
    }

    func saveState() {
        guard !queue.isEmpty else { return }
        let saved = SavedPlayback(queue: Array(queue.prefix(1000)), original: Array(original.prefix(1000)),
                                  index: min(index, 999), position: currentTime,
                                  shuffle: shuffle, repeatMode: repeatMode)
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: Self.saveKey)
            hasSavedSession = true
        }
    }
}
