import Foundation

/// Energy-onset beat detector shared by local files and YouTube.
/// Feed a linear level (0...1) ~30 times a second; returns a strength when a beat hits.
struct BeatDetector {
    private var hist: [Float] = []
    private var lastBeat = Date.distantPast
    private(set) var recentMax: Float = 0.05
    private var prev: Float = 0

    mutating func reset() {
        hist.removeAll()
        prev = 0
    }

    mutating func feed(_ x: Float, sensitivity: Double, now: Date = Date()) -> Float? {
        recentMax = max(recentMax * 0.995, x, 0.02)
        defer {
            hist.append(x)
            if hist.count > 40 { hist.removeFirst(hist.count - 40) }
            prev = x
        }
        guard hist.count >= 8 else { return nil }
        let mean = hist.reduce(0, +) / Float(hist.count)
        let s = Float(max(0, min(1, sensitivity)))
        let ratio = 1.6 - 0.5 * s                 // 1.1 (very sensitive) ... 1.6
        let minLevel = 0.008 + 0.04 * (1 - s)
        let minGap = 0.30 - 0.15 * Double(s)      // 0.15 ... 0.30 s
        guard x > minLevel, x > prev, x > mean * ratio,
              now.timeIntervalSince(lastBeat) >= minGap else { return nil }
        lastBeat = now
        let excess = mean > 0 ? (x / mean - 1) : 1
        return min(1, 0.45 + excess * 0.4)
    }
}
