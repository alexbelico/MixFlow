import AVFoundation
import Foundation

/// Preview playback. Level-matched A/B uses the same RMS idea as the PC app, scaled so iOS volume stays in 0...1.
final class AudioPlayback: ObservableObject {
    @Published var isPlaying = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var wasPlaying = false
    private var scrubbing = false

    func prepareSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    func load(_ url: URL) {
        stop()
        player = nil
        player = try? AVAudioPlayer(contentsOf: url)
        player?.prepareToPlay()
        duration = player?.duration ?? 0
        position = 0
    }

    func play(from start: Double? = nil, volume: Float = 1) {
        guard let player else { return }
        if let start { player.currentTime = start }
        else if player.currentTime >= player.duration - 0.05 { player.currentTime = 0 }
        player.volume = min(1, max(0, volume))
        player.play()
        position = player.currentTime
        isPlaying = true
        startTimer()
    }

    func stop() {
        player?.stop()
        isPlaying = false
        timer?.invalidate()
        timer = nil
    }

    func seek(to time: Double, resume: Bool) {
        guard let player else { position = time; return }
        let t = min(max(0, time), player.duration)
        position = t
        player.currentTime = t
        if resume {
            if !player.isPlaying { player.play() }
            isPlaying = true
            startTimer()
        } else if player.isPlaying {
            player.pause()
            isPlaying = false
            timer?.invalidate()
        }
    }

    func beginScrub() {
        if scrubbing { return }
        scrubbing = true
        wasPlaying = player?.isPlaying ?? false
        player?.pause()
        isPlaying = false
        timer?.invalidate()
    }

    func endScrub(at time: Double) {
        scrubbing = false
        seek(to: time, resume: wasPlaying)
        wasPlaying = false
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, let player = self.player else { return }
            self.position = player.currentTime
            self.duration = player.duration
            if !player.isPlaying {
                self.isPlaying = false
                self.timer?.invalidate()
                self.timer = nil
            }
        }
    }
}
