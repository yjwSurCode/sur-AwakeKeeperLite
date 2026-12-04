import Foundation
import AVFoundation
import Combine
import MediaPlayer
import UIKit

/// 播放器：支持在线试听、播放本地已下载文件，以及播放队列（列表循环 / 单曲循环 / 顺序播放）。
@MainActor
final class PlayerManager: ObservableObject {
    static let shared = PlayerManager()

    struct NowPlaying: Equatable {
        var music: MusicItem
        var subtitle: String
        var url: URL
    }

    @Published private(set) var nowPlaying: NowPlaying?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published var errorMessage: String?
    /// 操作反馈（如切换循环模式），由界面以 toast 展示
    @Published var infoMessage: String?

    /// 播放队列与当前下标
    @Published private(set) var queue: [MusicItem] = []
    @Published private(set) var currentIndex: Int?

    /// 当前歌曲的歌词（带时间轴）
    @Published private(set) var lyricLines: [LyricLine] = []
    @Published private(set) var lyricLoading = false
    private var lyricCache: [String: [LyricLine]] = [:]
    private var lyricTask: Task<Void, Never>?
    private var lyricMusicID: String?

    /// 当前应高亮的歌词行
    var currentLyricIndex: Int? {
        LyricLine.currentIndex(in: lyricLines, at: currentTime)
    }

    var currentLyricText: String? {
        guard let i = currentLyricIndex else { return nil }
        return lyricLines[i].text
    }

    var repeatMode: RepeatMode {
        get { AppSettings.shared.repeatMode }
        set {
            guard newValue != AppSettings.shared.repeatMode else { return }
            AppSettings.shared.repeatMode = newValue
            objectWillChange.send()
            infoMessage = "已切换为「\(newValue.title)」" + repeatHint(newValue)
        }
    }

    private func repeatHint(_ mode: RepeatMode) -> String {
        switch mode {
        case .all: return "，播完最后一首回到开头"
        case .one: return "，重复播放当前歌曲"
        case .off: return "，播完最后一首停止"
        }
    }

    var hasQueue: Bool { queue.count > 1 }
    var currentMusic: MusicItem? {
        guard let i = currentIndex, queue.indices.contains(i) else { return nowPlaying?.music }
        return queue[i]
    }

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var resolveTask: Task<Void, Never>?
    /// 连续解析失败计数，避免整列表都不可用时无限跳转
    private var consecutiveFailures = 0

    private init() {
        configureAudioSession()
        configureRemoteCommands()
    }

    private func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - 队列播放

    /// 播放一组歌曲（例如收藏列表），从 `index` 开始
    func playQueue(_ items: [MusicItem], startAt index: Int = 0) {
        guard !items.isEmpty else { return }
        queue = items
        currentIndex = min(max(index, 0), items.count - 1)
        consecutiveFailures = 0
        playCurrent()
    }

    /// 队列被外部修改（如收藏列表删除/排序）时同步
    func updateQueue(_ items: [MusicItem]) {
        guard !queue.isEmpty else { return }
        let currentID = currentMusic?.id
        queue = items
        if let currentID, let i = items.firstIndex(where: { $0.id == currentID }) {
            currentIndex = i
        } else if items.isEmpty {
            currentIndex = nil
        } else if let i = currentIndex {
            currentIndex = min(i, items.count - 1)
        }
    }

    func next(manual: Bool = true) {
        guard let i = currentIndex, !queue.isEmpty else { return }
        if repeatMode == .one && !manual {
            seek(to: 0)
            player?.play()
            isPlaying = true
            return
        }
        let nextIndex = i + 1
        if nextIndex >= queue.count {
            if repeatMode == .off && !manual {
                isPlaying = false
                updateNowPlayingInfo()
                return
            }
            currentIndex = 0
        } else {
            currentIndex = nextIndex
        }
        playCurrent()
    }

    func previous() {
        guard let i = currentIndex, !queue.isEmpty else { return }
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        currentIndex = i == 0 ? queue.count - 1 : i - 1
        playCurrent()
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    private func playCurrent() {
        guard let i = currentIndex, queue.indices.contains(i) else { return }
        let music = queue[i]
        resolveTask?.cancel()
        tearDownPlayer()
        isLoading = true
        isPlaying = false
        errorMessage = nil
        currentTime = 0
        duration = Double(music.duration)
        // 先展示歌曲信息，直链解析完成后再真正播放
        nowPlaying = NowPlaying(music: music, subtitle: "正在获取资源…", url: URL(fileURLWithPath: "/"))
        resolveTask = Task { [weak self] in
            guard let self else { return }
            let resolved = await self.resolve(music)
            guard !Task.isCancelled else { return }
            if let resolved {
                self.consecutiveFailures = 0
                self.startPlayback(music: music, subtitle: resolved.subtitle, url: resolved.url)
            } else {
                self.consecutiveFailures += 1
                if self.consecutiveFailures >= self.queue.count || self.queue.count <= 1 {
                    self.isLoading = false
                    self.errorMessage = "获取资源失败"
                    self.nowPlaying = nil
                    self.consecutiveFailures = 0
                } else {
                    self.errorMessage = "「\(music.title)」获取资源失败，已跳过"
                    self.next(manual: true)
                }
            }
        }
    }

    /// 解析播放地址：优先本地已下载文件，其次按设置的音质在线获取
    private func resolve(_ music: MusicItem) async -> (url: URL, subtitle: String)? {
        if let local = DownloadManager.shared.tasks.first(where: {
            $0.kind == .audio && $0.music.id == music.id && $0.status == .completed && $0.fileExists
        }), let url = local.localURL {
            return (url, "本地 · " + local.detailLine)
        }
        guard let info = AppSettings.shared.playbackQuality.pick(from: music.infos) else { return nil }
        let urlString = await KuwoAPI.shared.downloadURL(rid: music.id, info: info)
        guard let url = URL(string: urlString), !urlString.isEmpty else { return nil }
        return (url, info.subtitle)
    }

    // MARK: - 单曲播放

    /// 直接播放指定地址（会重置队列为仅此一曲）
    func play(music: MusicItem, subtitle: String, url: URL) {
        resolveTask?.cancel()
        queue = [music]
        currentIndex = 0
        startPlayback(music: music, subtitle: subtitle, url: url)
    }

    /// 在线试听：先获取直链再播放
    func preview(music: MusicItem, info: MusicInfo) async {
        resolveTask?.cancel()
        isLoading = true
        errorMessage = nil
        let url = await KuwoAPI.shared.downloadURL(rid: music.id, info: info)
        guard let playURL = URL(string: url), !url.isEmpty else {
            isLoading = false
            errorMessage = "获取资源失败"
            return
        }
        queue = [music]
        currentIndex = 0
        startPlayback(music: music, subtitle: info.subtitle, url: playURL)
    }

    // MARK: - 歌词

    private func loadLyrics(for music: MusicItem) {
        lyricTask?.cancel()
        lyricMusicID = music.id
        if let cached = lyricCache[music.id] {
            lyricLines = cached
            lyricLoading = false
            return
        }
        lyricLines = []
        lyricLoading = true
        lyricTask = Task { [weak self] in
            let lines = (try? await KuwoAPI.shared.lyric(musicId: music.id))?.timedLines ?? []
            guard !Task.isCancelled, let self else { return }
            self.lyricCache[music.id] = lines
            if self.lyricMusicID == music.id {
                self.lyricLines = lines
                self.lyricLoading = false
            }
        }
    }

    private func startPlayback(music: MusicItem, subtitle: String, url: URL) {
        tearDownPlayer()
        if lyricMusicID != music.id {
            loadLyrics(for: music)
        }
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        self.player = player
        nowPlaying = NowPlaying(music: music, subtitle: subtitle, url: url)
        isLoading = true
        currentTime = 0
        duration = Double(music.duration)

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    self.isLoading = false
                    let d = item.duration.seconds
                    if d.isFinite, d > 0 { self.duration = d }
                    self.updateNowPlayingInfo()
                case .failed:
                    self.isLoading = false
                    self.isPlaying = false
                    self.errorMessage = item.error?.localizedDescription ?? "获取歌曲信息失败"
                    if self.hasQueue { self.next(manual: true) }
                default: break
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.hasQueue || self.repeatMode == .one {
                    self.next(manual: false)
                } else {
                    self.isPlaying = false
                    self.currentTime = 0
                    self.player?.seek(to: .zero)
                    self.updateNowPlayingInfo()
                }
            }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in
                self?.currentTime = time.seconds
            }
        }
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    func togglePlayPause() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    func seek(to seconds: Double) {
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        currentTime = seconds
        updateNowPlayingInfo()
    }

    private func tearDownPlayer() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObservation?.invalidate()
        timeObserver = nil
        endObserver = nil
        statusObservation = nil
        player?.pause()
        player = nil
    }

    func stop() {
        resolveTask?.cancel()
        lyricTask?.cancel()
        lyricLines = []
        lyricLoading = false
        lyricMusicID = nil
        tearDownPlayer()
        nowPlaying = nil
        queue = []
        currentIndex = nil
        isPlaying = false
        isLoading = false
        currentTime = 0
        duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - 锁屏 / 控制中心

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if let self, !self.isPlaying { self.togglePlayPause() }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if let self, self.isPlaying { self.togglePlayPause() }
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: event.positionTime) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let nowPlaying else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: nowPlaying.music.title,
            MPMediaItemPropertyArtist: nowPlaying.music.artist,
            MPMediaItemPropertyAlbumTitle: nowPlaying.music.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let i = currentIndex {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = i
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.count
        }
        let musicID = nowPlaying.music.id
        if let existing = MPNowPlayingInfoCenter.default().nowPlayingInfo,
           existing[MPMediaItemPropertyTitle] as? String == nowPlaying.music.title,
           let artwork = existing[MPMediaItemPropertyArtwork] {
            info[MPMediaItemPropertyArtwork] = artwork
        } else if let coverURL = URL(string: nowPlaying.music.coverURL) {
            Task.detached {
                if let data = try? await URLSession.shared.data(from: coverURL).0, let image = UIImage(data: data) {
                    let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                    await MainActor.run {
                        // 仅当仍在播放同一首时写入封面
                        guard PlayerManager.shared.nowPlaying?.music.id == musicID else { return }
                        var current = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                        current[MPMediaItemPropertyArtwork] = artwork
                        MPNowPlayingInfoCenter.default().nowPlayingInfo = current
                    }
                }
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
