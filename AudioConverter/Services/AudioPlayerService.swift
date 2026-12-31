import AVFoundation
import Combine
import Foundation

@MainActor
final class AudioPlayerService: NSObject, ObservableObject {
    @Published private(set) var currentlyPlayingURL: URL?
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var playbackErrorMessage: String?

    private var player: AVAudioPlayer?
    private let resourceGuard = PlaybackResourceGuard()

    override init() {
        super.init()
    }

    deinit {
        resourceGuard.cleanupAll()
    }

    static func isPlayableDirectly(url: URL, mediaKind: SourceMediaKind) -> Bool {
        guard mediaKind == .audio else { return false }
        let ext = url.pathExtension.lowercased()
        return !["pcm", "raw", "mov", "mp4", "m4v", "qt"].contains(ext)
    }

    func togglePlay(url: URL) {
        if currentlyPlayingURL == url {
            if isPlaying {
                pause()
            } else {
                resume()
            }
        } else {
            play(url: url)
        }
    }

    func play(url: URL) {
        stop()

        let didStartAccess = url.startAccessingSecurityScopedResource()
        if didStartAccess {
            resourceGuard.setSecurityScopedURL(url)
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)

            let audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer.delegate = self
            audioPlayer.prepareToPlay()

            guard audioPlayer.play() else {
                throw ConversionError.unsupportedFormat(detail: "系统播放器无法启动该文件。")
            }

            player = audioPlayer
            currentlyPlayingURL = url
            duration = max(0, audioPlayer.duration)
            currentTime = 0
            isPlaying = true
            playbackErrorMessage = nil
            startProgressPolling()
        } catch {
            stop()
            playbackErrorMessage = "试听失败：\(error.localizedDescription)"
        }
    }

    func pause() {
        guard let player, isPlaying else { return }
        player.pause()
        isPlaying = false
        currentTime = max(0, player.currentTime)
        resourceGuard.cancelProgressTask()
    }

    func resume() {
        guard let player, !isPlaying else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            playbackErrorMessage = "恢复试听失败：\(error.localizedDescription)"
            return
        }
        if player.play() {
            isPlaying = true
            playbackErrorMessage = nil
            startProgressPolling()
        } else {
            playbackErrorMessage = "无法继续播放该音频。"
        }
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        let clamped = min(max(0, time), max(0, duration))
        player.currentTime = clamped
        currentTime = clamped
    }

    func stop() {
        resourceGuard.cancelProgressTask()
        player?.stop()
        player?.delegate = nil
        player = nil
        currentlyPlayingURL = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        resourceGuard.releaseSecurityScopedURL()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func clearError() {
        playbackErrorMessage = nil
    }

    // MARK: - Progress Polling

    private func startProgressPolling() {
        resourceGuard.cancelProgressTask()
        let task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let player = self.player, self.isPlaying else { break }
                self.currentTime = min(max(0, player.currentTime), max(0, self.duration))
                do {
                    try await Task.sleep(nanoseconds: 100_000_000)
                } catch {
                    break
                }
            }
        }
        resourceGuard.setProgressTask(task)
    }
}

extension AudioPlayerService: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.resourceGuard.cancelProgressTask()
            self.isPlaying = false
            self.currentTime = 0
            if !flag {
                self.playbackErrorMessage = "音频播放中断，文件可能已损坏。"
            }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let message = error?.localizedDescription ?? "未知解码错误"
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.stop()
            self.playbackErrorMessage = "音频解码失败：\(message)"
        }
    }
}

// MARK: - Thread-safe Resource Cleanup for deinit

private final class PlaybackResourceGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var securityScopedURL: URL?
    private var progressTask: Task<Void, Never>?

    func setSecurityScopedURL(_ url: URL) {
        lock.lock()
        let previous = securityScopedURL
        securityScopedURL = url
        lock.unlock()
        previous?.stopAccessingSecurityScopedResource()
    }

    func releaseSecurityScopedURL() {
        lock.lock()
        let url = securityScopedURL
        securityScopedURL = nil
        lock.unlock()
        url?.stopAccessingSecurityScopedResource()
    }

    func setProgressTask(_ task: Task<Void, Never>) {
        lock.lock()
        let previous = progressTask
        progressTask = task
        lock.unlock()
        previous?.cancel()
    }

    func cancelProgressTask() {
        lock.lock()
        let task = progressTask
        progressTask = nil
        lock.unlock()
        task?.cancel()
    }

    func cleanupAll() {
        lock.lock()
        let task = progressTask
        let url = securityScopedURL
        progressTask = nil
        securityScopedURL = nil
        lock.unlock()
        task?.cancel()
        url?.stopAccessingSecurityScopedResource()
    }
}
