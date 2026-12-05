import Foundation
import AVFoundation
import UIKit
import MediaPlayer
import Combine

/// Owns two decks, shared audio session, and haptic-to-the-beat for local meters only.
final class BeatEngine: ObservableObject {
    let deck1: Deck
    let deck2: Deck

    @Published var vibrateOn = true
    @Published var sensitivity: Double = 0.5
    @Published var pulse: Float = 0

    private var meterTimer: Timer?
    private var avg: Float = 0
    private var lastBuzz = Date.distantPast
    private let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private let medium = UIImpactFeedbackGenerator(style: .medium)
    private var bag = Set<AnyCancellable>()

    init() {
        deck1 = Deck(id: 1, title: "Трек 1")
        deck2 = Deck(id: 2, title: "Трек 2")

        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true)
        setupRemote()

        // Forward deck changes so SwiftUI refreshes
        deck1.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        deck2.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)

        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        if let t = meterTimer { RunLoop.main.add(t, forMode: .common) }
    }

    private func tick() {
        deck1.updateMeters()
        deck2.updateMeters()
        // Combine local levels only (YouTube has no meters)
        let combined = max(deck1.level, deck2.level)
        pulse = combined

        guard vibrateOn else { return }
        let anyLocalPlaying =
            (deck1.source == .local && deck1.isPlaying) ||
            (deck2.source == .local && deck2.isPlaying)
        guard anyLocalPlaying else { return }

        let lin = combined
        avg = avg * 0.9 + lin * 0.1
        let threshold = Float(0.25 - sensitivity * 0.2)
        let jump = lin - avg
        let minGap = 0.11 - sensitivity * 0.05
        if jump > threshold && lin > 0.25 && Date().timeIntervalSince(lastBuzz) > minGap {
            lastBuzz = Date()
            if jump > threshold * 1.8 {
                heavy.impactOccurred(intensity: 1.0)
            } else {
                medium.impactOccurred(intensity: CGFloat(min(1, 0.5 + jump)))
            }
            heavy.prepare(); medium.prepare()
        }
        updateNowPlaying()
    }

    private func updateNowPlaying() {
        let name: String
        if deck1.isPlaying { name = deck1.fileName }
        else if deck2.isPlaying { name = deck2.fileName }
        else { name = "BeatVibe" }
        let playing = deck1.isPlaying || deck2.isPlaying
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: name,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0
        ]
    }

    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            if self.deck1.source != .none { self.deck1.play() }
            if self.deck2.source != .none { self.deck2.play() }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            self?.deck1.pause(); self?.deck2.pause(); return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            let any = self.deck1.isPlaying || self.deck2.isPlaying
            if any { self.deck1.pause(); self.deck2.pause() }
            else {
                if self.deck1.source != .none { self.deck1.play() }
                if self.deck2.source != .none { self.deck2.play() }
            }
            return .success
        }
    }
}
