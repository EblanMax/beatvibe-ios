import Foundation

enum TimeParse {
    /// Accepts "15", "90", "1:15", "01:15", "1:02:03". Empty / invalid -> nil.
    static func seconds(from text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if t.contains(":") {
            let parts = t.split(separator: ":").map(String.init)
            guard parts.count >= 2, parts.count <= 3 else { return nil }
            var values: [Double] = []
            for p in parts {
                guard let v = Double(p), v >= 0 else { return nil }
                values.append(v)
            }
            if values.count == 2 { return values[0] * 60 + values[1] }
            return values[0] * 3600 + values[1] * 60 + values[2]
        }
        guard let v = Double(t.replacingOccurrences(of: ",", with: ".")), v >= 0 else { return nil }
        return v
    }

    static func display(_ seconds: Double?) -> String {
        guard let s = seconds, s > 0 else { return "" }
        let total = Int(s.rounded(.down))
        let m = total / 60
        let sec = total % 60
        return String(format: "%d:%02d", m, sec)
    }
}
