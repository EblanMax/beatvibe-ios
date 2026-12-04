import Foundation
import AVFoundation
import UIKit
import MediaPlayer

final class Player: ObservableObject {
    @Published var fileName: String = "Файл не выбран"
    @Published var isPlaying = false
    @Published var level: Float = 0
    @Published var sensitivity: Double = 0.5   // 0..1, выше = вибрирует чаще
    @Published var vibrateOn = true
    @Published var loop = true
    @Published var volume: Double = 1.0 { didSet { player?.volume = Float(volume) } }

    private var player: AVAudioPlayer?
    private var meterTimer: Timer?
    private var avg: Float = 0
    private var lastBuzz = Date.distantPast
    private let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private let medium = UIImpactFeedbackGenerator(style: .medium)

    init() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [])
        try? s.setActive(true)
        setupRemote()
    }

    func load(url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // копируем внутрь приложения, чтобы файл жил после закрытия доступа
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            let p = try AVAudioPlayer(contentsOf: dest)
            p.isMeteringEnabled = true
            p.numberOfLoops = loop ? -1 : 0
            p.volume = Float(volume)
            p.prepareToPlay()
            player = p
            fileName = url.lastPathComponent
            updateNowPlaying()
            play()
        } catch {
            fileName = "Не удалось открыть файл"
        }
    }

    func play() {
        guard let p = player else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        p.numberOfLoops = loop ? -1 : 0
        p.play()
        isPlaying = true
        heavy.prepare(); medium.prepare()
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(meterTimer!, forMode: .common)
        updateNowPlaying()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        meterTimer?.invalidate()
        level = 0
        updateNowPlaying()
    }

    func toggle() { isPlaying ? pause() : play() }

    func setLoop(_ v: Bool) { loop = v; player?.numberOfLoops = v ? -1 : 0 }

    private func tick() {
        guard let p = player else { return }
        if !p.isPlaying {
            if isPlaying && !loop { pause() }
            return
        }
        p.updateMeters()
        // dB (-160..0) -> 0..1
        let db = p.averagePower(forChannel: 0)
        let lin = max(0, min(1, (db + 50) / 50))
        level = lin
        avg = avg * 0.9 + lin * 0.1          // медленное среднее = «фон»
        guard vibrateOn else { return }
        let threshold = Float(0.25 - sensitivity * 0.2)   // чем выше чувствительность, тем меньше порог
        let jump = lin - avg
        let minGap = 0.11 - sensitivity * 0.05
        if jump > threshold && lin > 0.25 && Date().timeIntervalSince(lastBuzz) > minGap {
            lastBuzz = Date()
            if jump > threshold * 1.8 { heavy.impactOccurred(intensity: 1.0) }
            else { medium.impactOccurred(intensity: CGFloat(min(1, 0.5 + jump))) }
            heavy.prepare(); medium.prepare()
        }
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [MPMediaItemPropertyTitle: fileName]
        if let p = player {
            info[MPMediaItemPropertyPlaybackDuration] = p.duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = p.currentTime
            info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.play(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success }
    }
}
