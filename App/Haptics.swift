import Foundation
import UIKit
import CoreHaptics
import AudioToolbox

/// Beat haptics: Core Haptics (restarted after reset/stop), then UIImpactFeedbackGenerator,
/// then the plain system vibration. In background Core Haptics is muted by iOS, so we use
/// the system vibration there (throttled, it is a long ~0.4s buzz).
final class Haptics {
    let supportsCore: Bool = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    var inBackground = false

    private var engine: CHHapticEngine?
    private var needsStart = true
    private let impact = UIImpactFeedbackGenerator(style: .heavy)
    private var lastSystemVibe = Date.distantPast

    init() {
        start()
        impact.prepare()
    }

    func start() {
        guard supportsCore else { return }
        if engine == nil {
            do {
                let e = try CHHapticEngine()
                e.playsHapticsOnly = true
                e.isAutoShutdownEnabled = false
                e.stoppedHandler = { [weak self] _ in
                    DispatchQueue.main.async { self?.needsStart = true }
                }
                e.resetHandler = { [weak self] in
                    DispatchQueue.main.async {
                        self?.needsStart = true
                        self?.start()
                    }
                }
                engine = e
            } catch {
                engine = nil
                return
            }
        }
        do {
            try engine?.start()
            needsStart = false
        } catch {
            needsStart = true
        }
    }

    /// strength 0...1
    func beat(_ strength: Float) {
        if inBackground {
            systemVibrate(minGap: 0.45)
            return
        }
        if playCore(strength) { return }
        impact.impactOccurred(intensity: CGFloat(max(0.5, min(1, strength))))
        impact.prepare()
        if !supportsCore { systemVibrate(minGap: 0.45) }
    }

    @discardableResult
    private func playCore(_ strength: Float) -> Bool {
        guard supportsCore else { return false }
        if engine == nil || needsStart { start() }
        guard let e = engine else { return false }
        do {
            let ev = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: max(0.45, min(1, strength))),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.3)
                ],
                relativeTime: 0)
            let player = try e.makePlayer(with: CHHapticPattern(events: [ev], parameters: []))
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            needsStart = true
            return false
        }
    }

    func systemVibrate(minGap: TimeInterval) {
        let now = Date()
        guard now.timeIntervalSince(lastSystemVibe) >= minGap else { return }
        lastSystemVibe = now
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
    }

    /// «Тест вибрации»: 3 taps via Core Haptics / Taptic, then one system vibration.
    func test() -> String {
        var parts: [String] = []
        if supportsCore {
            start()
            let ok = playCore(1)
            parts.append(ok ? "Core Haptics: ок" : "Core Haptics: ошибка запуска")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in _ = self?.playCore(1) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.impact.impactOccurred(intensity: 1); self?.impact.prepare()
            }
        } else {
            parts.append("Taptic Engine нет (iPad?)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
        parts.append("потом обычная вибрация")
        return parts.joined(separator: ", ")
    }
}
