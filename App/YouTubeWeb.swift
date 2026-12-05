import UIKit
import WebKit

/// Shared WebKit state for the YouTube pages and the in-app sign-in sheet.
/// Everything uses the persistent default data store + one process pool, so the
/// Google/YouTube login cookies are first-party and shared between decks and the sheet.
enum YouTubeWeb {
    static let processPool = WKProcessPool()
    static let dataStore = WKWebsiteDataStore.default()

    static let signInMessage = "YouTube просит войти: нажми «Войти в YouTube»"
    static let loadFailedMessage = "Не удалось загрузить YouTube. Проверь интернет и ссылку."
    static let noVideoMessage = "Видео не появилось на странице. Проверь ссылку или войди в YouTube."

    static var signInURL: URL {
        URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https://www.youtube.com/")!
    }

    static func watchURL(id: String) -> URL {
        URL(string: "https://m.youtube.com/watch?v=\(id)")!
    }

    static var safariUserAgent: String {
        let ver = UIDevice.current.systemVersion
        let os = ver.replacingOccurrences(of: ".", with: "_")
        let major = ver.split(separator: ".").first.map(String.init) ?? "18"
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(os) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(major).0 Mobile/15E148 Safari/604.1"
    }

    static func makeConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.processPool = processPool
        config.websiteDataStore = dataStore
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        return config
    }

    static func applyCommonSettings(to web: WKWebView) {
        web.customUserAgent = safariUserAgent
        web.backgroundColor = .black
        web.isOpaque = false
    }

    /// Google sign-in / account / support pages: these open in the sign-in sheet,
    /// never inside the small player view.
    static func isAccountOrSupportURL(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let path = url.absoluteString.lowercased()
        if host.contains("accounts.google.") || host.contains("accounts.youtube.") { return true }
        if host.contains("myaccount.google.") { return true }
        if host.contains("support.google.") { return true }
        if host.contains("oauth2.googleapis.com") { return true }
        if host.hasSuffix("google.com") || host.hasSuffix("google.ru") {
            if path.contains("servicelogin") || path.contains("/signin") || path.contains("identifier") { return true }
            if path.contains("/oauth") || path.contains("accountchooser") { return true }
        }
        if host.contains("youtube.com") {
            if path.contains("/signin") || path.contains("osclogin") { return true }
        }
        return false
    }

    static func isYouTubeHost(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        return host == "youtube.com" || host.hasSuffix(".youtube.com")
            || host == "youtu.be" || host.hasSuffix(".youtube-nocookie.com")
            || host.contains("consent.google.") || host.contains("consent.youtube.")
    }

    static func isHTTPURL(_ url: URL) -> Bool {
        let s = url.scheme?.lowercased()
        return s == "http" || s == "https"
    }
}
