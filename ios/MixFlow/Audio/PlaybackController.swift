import AVFoundation
import Foundation

@MainActor
final class PlaybackController: ObservableObject {
    @Published var isPlaying = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var abSide: String = ""

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 0)
    private var file: AVAudioFile?
    private var timer: Timer?
    private var origin: Double = 0
    private var started: Date?
    private var attached = false
    private var generation = 0

    func stop() {
        timer?.invalidate()
        timer = nil
        if player.isPlaying { player.stop() }
        isPlaying = false
        started = nil
    }

    func toggle(url: URL, gainDb: Double, from position: Double? = nil) {
        if isPlaying {
            stop()
            return
        }
        play(url: url, gainDb: gainDb, from: position ?? self.position)
    }

    func play(url: URL, gainDb: Double, from start: Double) {
        stop()
        generation += 1
        let token = generation
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            if engine.isRunning { engine.stop() }
            let audio = try AVAudioFile(forReading: url)
            file = audio
            let rate = audio.fileFormat.sampleRate
            duration = rate > 0 ? Double(audio.length) / rate : 0
            if !attached {
                engine.attach(player)
                engine.attach(eq)
                attached = true
            }
            engine.disconnectNodeOutput(player)
            engine.disconnectNodeOutput(eq)
            engine.connect(player, to: eq, format: audio.processingFormat)
            engine.connect(eq, to: engine.mainMixerNode, format: audio.processingFormat)
            eq.globalGain = Float(max(-24, min(24, gainDb)))
            if !engine.isRunning { try engine.start() }
            let begin = min(max(0, start), max(0, duration - 0.01))
            schedule(file: audio, at: begin, token: token)
            player.play()
            origin = begin
            position = begin
            started = Date()
            isPlaying = true
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        } catch {
            isPlaying = false
        }
    }

    func seek(to time: Double, resume: Bool) {
        let url = file?.url
        let gain = Double(eq.globalGain)
        let was = isPlaying || resume
        position = min(max(0, time), duration)
        guard was, let url else { return }
        play(url: url, gainDb: gain, from: position)
    }

    private func schedule(file: AVAudioFile, at start: Double, token: Int) {
        let rate = file.fileFormat.sampleRate
        let frame = AVAudioFramePosition(max(0, start) * rate)
        let remain = file.length - frame
        guard remain > 0 else { return }
        player.scheduleSegment(file, startingFrame: frame, frameCount: AVAudioFrameCount(remain), at: nil) { [weak self] in
            Task { @MainActor in
                guard let self, token == self.generation, self.isPlaying else { return }
                self.position = self.duration
                self.stop()
            }
        }
    }

    private func tick() {
        guard isPlaying, let started else { return }
        let next = origin + Date().timeIntervalSince(started)
        if duration > 0 && next >= duration {
            position = duration
            stop()
            return
        }
        position = next
    }
}
