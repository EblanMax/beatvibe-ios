import Foundation
import AVFoundation
import Combine

enum DeckSource {
    case none
    case local
    case youtube
}

/// One independent track: local AVAudioPlayer or YouTube IFrame.
final class Deck: ObservableObject, Identifiable {
    let id: Int
    let title: String

    @Published var source: DeckSource = .none
    @Published var fileName: String = "Ничего не выбрано"
    @Published var isPlaying = false
    @Published var volume: Double = 1.0 {
        didSet { localPlayer?.volume = Float(volume) }
    }
    @Published var loop = true
    @Published var startText: String = ""
    @Published var endText: String = ""
    /// Applied A-B values (updated on load / «Применить отрывок»)
    @Published var appliedStart: Double = 0
    @Published var appliedEnd: Double? = nil
    @Published var appliedLoop: Bool = true
    @Published var youtubeURLText: String = ""
    @Published var youtubeId: String? = nil
    @Published var youtubeStartHint: Int = 0
    @Published var errorMessage: String? = nil
    @Published var level: Float = 0
    /// Bump to recreate the YouTube page (new video / after sign-in)
    @Published var youtubeReloadToken: Int = 0
    /// Bump to re-apply the A-B range to the already loaded YouTube page and seek to start
    @Published var youtubeApplyToken: Int = 0
    /// nil = unknown, true/false = what the m.youtube page reports
    @Published var youtubeSignedIn: Bool? = nil
    /// iOS WebKit ignores <video>.volume; false once we detect that
    @Published var youtubeVolumeSupported: Bool = true

    private var localPlayer: AVAudioPlayer?
    private var abTimer: Timer?
    private var meterCallback: ((Float) -> Void)?

    init(id: Int, title: String) {
        self.id = id
        self.title = title
    }

    var youtubeStartInt: Int {
        max(youtubeStartHint, Int(appliedStart.rounded(.down)))
    }

    var youtubeEndInt: Int? {
        guard let e = appliedEnd else { return nil }
        let ei = Int(e.rounded(.down))
        return ei > youtubeStartInt ? ei : nil
    }

    func setMeterCallback(_ cb: ((Float) -> Void)?) {
        meterCallback = cb
    }

    func commitRangeFromFields() {
        appliedStart = TimeParse.seconds(from: startText) ?? 0
        if let e = TimeParse.seconds(from: endText), e > 0 {
            appliedEnd = e
        } else {
            appliedEnd = nil
        }
        appliedLoop = loop
    }

    // MARK: - Local

    func loadLocal(url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("deck\(id)-\(url.lastPathComponent)")
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            let p = try AVAudioPlayer(contentsOf: dest)
            p.isMeteringEnabled = true
            p.numberOfLoops = 0
            p.volume = Float(volume)
            p.prepareToPlay()
            stopLocalOnly()
            localPlayer = p
            youtubeId = nil
            source = .local
            fileName = url.lastPathComponent
            errorMessage = nil
            commitRangeFromFields()
            seekToStart()
            play()
        } catch {
            errorMessage = "Не удалось открыть файл"
            fileName = "Ошибка файла"
        }
    }

    // MARK: - YouTube

    func loadYouTube(from text: String? = nil) {
        let raw = (text ?? youtubeURLText).trimmingCharacters(in: .whitespacesAndNewlines)
        youtubeURLText = raw
        guard let parsed = YouTubeURL.parse(raw) else {
            errorMessage = "Неверная ссылка YouTube"
            return
        }
        stopLocalOnly()
        youtubeId = parsed.id
        youtubeStartHint = parsed.start ?? 0
        if startText.isEmpty, let s = parsed.start, s > 0 {
            startText = TimeParse.display(Double(s))
        }
        commitRangeFromFields()
        // Prefer URL timestamp if fields empty
        if appliedStart == 0, let s = parsed.start, s > 0 {
            appliedStart = Double(s)
        }
        source = .youtube
        fileName = "YouTube: \(parsed.id)"
        errorMessage = nil
        youtubeSignedIn = nil
        youtubeVolumeSupported = true
        youtubeReloadToken &+= 1
        isPlaying = true
    }

    func reloadYouTubePlayer() {
        guard source == .youtube, youtubeId != nil else { return }
        errorMessage = nil
        youtubeReloadToken &+= 1
        isPlaying = true
    }

    // MARK: - Transport

    func play() {
        errorMessage = nil
        switch source {
        case .local:
            guard let p = localPlayer else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            seekToStartIfNeeded()
            p.play()
            isPlaying = true
            startABTimer()
        case .youtube:
            isPlaying = true
        case .none:
            errorMessage = "Сначала выбери файл или вставь ссылку"
        }
    }

    func pause() {
        switch source {
        case .local:
            localPlayer?.pause()
            isPlaying = false
            level = 0
            meterCallback?(0)
            abTimer?.invalidate()
        case .youtube:
            isPlaying = false
        case .none:
            isPlaying = false
        }
    }

    func toggle() { isPlaying ? pause() : play() }

    func applyLoopAndRange() {
        commitRangeFromFields()
        if source == .local {
            seekToStart()
            if isPlaying {
                localPlayer?.play()
                startABTimer()
            }
        } else if source == .youtube {
            // Same page, no reload: the injected script re-reads the range and seeks to the start.
            youtubeApplyToken &+= 1
            isPlaying = true
        }
    }

    // MARK: - Metering (local)

    func updateMeters() {
        guard source == .local, let p = localPlayer, p.isPlaying else {
            if level != 0 { level = 0; meterCallback?(0) }
            return
        }
        p.updateMeters()
        let db = p.averagePower(forChannel: 0)
        let lin = max(0, min(1, (db + 50) / 50))
        level = lin
        meterCallback?(lin)
    }

    // MARK: - Internals

    private func seekToStart() {
        guard let p = localPlayer else { return }
        let s = appliedStart
        if s > 0 && s < p.duration { p.currentTime = s }
        else { p.currentTime = 0 }
    }

    private func seekToStartIfNeeded() {
        guard let p = localPlayer else { return }
        let s = appliedStart
        let e = appliedEnd
        if let e, e > s, p.currentTime >= e - 0.05 {
            p.currentTime = s
        } else if p.currentTime < s {
            p.currentTime = s
        }
    }

    private func startABTimer() {
        abTimer?.invalidate()
        abTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tickAB()
        }
        if let t = abTimer { RunLoop.main.add(t, forMode: .common) }
    }

    private func tickAB() {
        guard source == .local, let p = localPlayer else { return }
        if !p.isPlaying {
            if isPlaying { isPlaying = false; level = 0; meterCallback?(0) }
            return
        }
        let s = appliedStart
        let e = appliedEnd ?? p.duration
        if e > s && p.currentTime >= e - 0.02 {
            if appliedLoop {
                p.currentTime = s
                p.play()
            } else {
                p.pause()
                isPlaying = false
                level = 0
                meterCallback?(0)
                abTimer?.invalidate()
            }
        } else if !appliedLoop && p.currentTime >= p.duration - 0.05 {
            isPlaying = false
            level = 0
            meterCallback?(0)
            abTimer?.invalidate()
        }
    }

    private func stopLocalOnly() {
        abTimer?.invalidate()
        localPlayer?.stop()
        localPlayer = nil
        level = 0
        meterCallback?(0)
    }

    deinit {
        abTimer?.invalidate()
        localPlayer?.stop()
    }
}
