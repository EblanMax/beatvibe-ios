import Foundation
import AVFoundation
import UIKit
import MediaPlayer
import Combine

/// Owns two decks, the audio session, beat detection and haptics.
/// Local files: AVAudioPlayer metering. YouTube: levels from Web Audio in the page,
/// or a tempo pulse (BPM / tap tempo) when the page cannot be analysed.
final class BeatEngine: ObservableObject {
    let deck1: Deck
    let deck2: Deck
    var decks: [Deck] { [deck1, deck2] }

    @Published var vibrateOn = true
    @Published var sensitivity: Double = 0.5
    @Published var pulse: Float = 0
    @Published var bpm: Double = 120
    @Published var hapticStatus: String? = nil
    @Published var ytAnalyse: Bool = UserDefaults.standard.object(forKey: "ytAnalyse") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(ytAnalyse, forKey: "ytAnalyse")
            for d in decks { d.ytAnalyseBroken = false; d.reloadYouTubePlayer(keepPosition: true) }
        }
    }
    @Published private(set) var isBackground = false

    let haptics = Haptics()
    private var detector = BeatDetector()
    private var meterTimer: Timer?
    private var lastTempoBeat = Date.distantPast
    private var taps: [Date] = []
    private var keepAlive: AVAudioPlayer?
    private var lastNowPlaying = ""
    private var bag = Set<AnyCancellable>()

    init() {
        deck1 = Deck(id: 1, title: "Трек 1")
        deck2 = Deck(id: 2, title: "Трек 2")

        BeatEngine.activateSession()
        setupRemote()

        deck1.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        deck2.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)

        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setBackground(true)
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setBackground(true)
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setBackground(false)
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            BeatEngine.activateSession()
            for d in self.decks where d.isPlaying { d.play() }
        }

        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        if let t = meterTimer { RunLoop.main.add(t, forMode: .common) }
    }

    static func activateSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true)
    }

    private func setBackground(_ bg: Bool) {
        if isBackground == bg { return }
        isBackground = bg
        haptics.inBackground = bg
        if !bg { haptics.start() }
        for d in decks { d.ytController?.setBackground(bg) }
    }

    // MARK: - Test / tempo

    func testVibration() {
        hapticStatus = haptics.test()
    }

    func tapTempo() {
        let now = Date()
        if let last = taps.last, now.timeIntervalSince(last) > 2 { taps.removeAll() }
        taps.append(now)
        if taps.count > 6 { taps.removeFirst() }
        lastTempoBeat = now
        haptics.beat(0.8)
        guard taps.count >= 2 else { return }
        let span = now.timeIntervalSince(taps[0]) / Double(taps.count - 1)
        if span > 0.2 && span < 2 { bpm = (60 / span).rounded() }
    }

    // MARK: - Tick

    private func tick() {
        let now = Date()
        deck1.updateMeters()
        deck2.updateMeters()

        var level: Float = 0
        var analysed = false
        var tempoNeeded = false
        for d in decks where d.isPlaying {
            switch d.source {
            case .local:
                level = max(level, d.amp); analysed = true
            case .youtube:
                if d.ytLevelFresh(now) {
                    level = max(level, d.takeYouTubePeak()); analysed = true
                } else {
                    tempoNeeded = true
                }
            case .none: break
            }
        }

        if analysed {
            let shown = min(1, level / max(detector.recentMax, 0.02))
            if abs(shown - pulse) > 0.03 { pulse = shown }
        } else if pulse != 0 && !tempoNeeded {
            pulse = 0
        }

        updateKeepAlive()
        if Int(now.timeIntervalSince1970 * 2) % 2 == 0 { updateNowPlaying() }

        guard vibrateOn else { return }
        if analysed {
            if let s = detector.feed(level, sensitivity: sensitivity, now: now) {
                haptics.beat(s)
                if !isBackground { pulse = 1 }
            }
        } else {
            detector.reset()
        }
        if tempoNeeded && !analysed {
            let interval = 60.0 / max(40, min(240, bpm))
            let since = now.timeIntervalSince(lastTempoBeat)
            if since >= interval {
                lastTempoBeat = since > interval * 2 ? now : lastTempoBeat.addingTimeInterval(interval)
                haptics.beat(0.85)
                if !isBackground { pulse = 1 }
            } else if pulse > 0 && !isBackground {
                pulse = max(0, pulse - 0.12)
            }
        }
    }

    // MARK: - Keep the app process alive in background while YouTube plays in WebKit

    private func updateKeepAlive() {
        let needed = decks.contains { $0.source == .youtube && $0.isPlaying }
        if needed {
            if keepAlive == nil {
                keepAlive = try? AVAudioPlayer(data: BeatEngine.silentWAV())
                keepAlive?.numberOfLoops = -1
                keepAlive?.volume = 0.01  // samples are zeros anyway
                keepAlive?.prepareToPlay()
            }
            if keepAlive?.isPlaying == false { keepAlive?.play() }
        } else if keepAlive?.isPlaying == true {
            keepAlive?.pause()
        }
    }

    static func silentWAV(seconds: Int = 1, rate: Int = 8000) -> Data {
        let samples = seconds * rate
        let dataSize = samples * 2
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + dataSize))
        d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1)
        u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(dataSize))
        d.append(Data(count: dataSize))
        return d
    }

    // MARK: - Now Playing / remote

    private func updateNowPlaying() {
        let playingDeck = decks.first { $0.isPlaying }
        let name = playingDeck?.fileName ?? "BeatVibe"
        let playing = playingDeck != nil
        let sig = "\(name)|\(playing)"
        guard sig != lastNowPlaying else { return }
        lastNowPlaying = sig
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: name,
            MPMediaItemPropertyArtist: "BeatVibe",
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0
        ]
    }

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.isEnabled = true
        c.pauseCommand.isEnabled = true
        c.togglePlayPauseCommand.isEnabled = true
        c.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            for d in self.decks where d.source != .none { d.play() }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            self?.decks.forEach { $0.pause() }; return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            if self.decks.contains(where: { $0.isPlaying }) { self.decks.forEach { $0.pause() } }
            else { for d in self.decks where d.source != .none { d.play() } }
            return .success
        }
    }
}
