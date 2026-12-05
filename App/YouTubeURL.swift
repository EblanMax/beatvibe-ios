import Foundation

enum YouTubeURL {
    /// Extract 11-char video id from watch, youtu.be, shorts, embed, and optional t=/start= timestamp.
    static func parse(_ raw: String) -> (id: String, start: Int?)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let url = URL(string: trimmed), let host = url.host?.lowercased() else {
            // bare id
            if trimmed.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil {
                return (trimmed, nil)
            }
            return nil
        }
        let isYT = host.contains("youtube.com") || host == "youtu.be" || host.contains("youtube-nocookie.com")
        guard isYT else { return nil }

        var id: String?
        let path = url.path

        if host == "youtu.be" || host.hasSuffix(".youtu.be") {
            let p = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            id = String(p.prefix(11))
        } else if path.contains("/shorts/") {
            id = path.components(separatedBy: "/shorts/").last?.components(separatedBy: "/").first
        } else if path.contains("/embed/") {
            id = path.components(separatedBy: "/embed/").last?.components(separatedBy: "/").first
        } else if path.contains("/live/") {
            id = path.components(separatedBy: "/live/").last?.components(separatedBy: "/").first
        } else if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
            id = items.first(where: { $0.name == "v" })?.value
        }

        guard let videoId = id, videoId.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil else {
            return nil
        }

        var start: Int?
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
            if let t = items.first(where: { $0.name == "t" || $0.name == "start" })?.value {
                start = parseTimestamp(t)
            }
        }
        if start == nil, let frag = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment {
            // #t=1m30s
            if frag.hasPrefix("t=") {
                start = parseTimestamp(String(frag.dropFirst(2)))
            }
        }
        return (videoId, start)
    }

    private static func parseTimestamp(_ t: String) -> Int? {
        if let n = Int(t) { return n }
        // 1h2m3s / 2m30s / 90s
        var total = 0
        var num = ""
        for ch in t.lowercased() {
            if ch.isNumber { num.append(ch); continue }
            guard let v = Int(num) else { num = ""; continue }
            switch ch {
            case "h": total += v * 3600
            case "m": total += v * 60
            case "s": total += v
            default: break
            }
            num = ""
        }
        if let trailing = Int(num) { total += trailing }
        return total > 0 ? total : nil
    }
}
