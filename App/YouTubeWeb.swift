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

    static let contentionMessage = "iOS ставит это видео на паузу (часто — когда играет второе YouTube-видео). Нажми «Играть» ещё раз."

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

    /// One process pool per deck (best effort: newer iOS may ignore pools).
    private static var deckPools: [Int: WKProcessPool] = [:]
    static func pool(forDeck id: Int) -> WKProcessPool {
        if let p = deckPools[id] { return p }
        let p = WKProcessPool()
        deckPools[id] = p
        return p
    }

    /// Deck 1 uses the shared default store. Deck 2 (iOS 17+) gets its own persistent store,
    /// which forces a separate WebKit web-content process so its media session does not pause
    /// deck 1. Login cookies are copied into it from the default store before each load.
    static func dataStore(forDeck id: Int) -> WKWebsiteDataStore {
        if id != 1, #available(iOS 17.0, *) {
            let uuid = UUID(uuidString: "6B1E5E2A-0000-4000-8000-00000000000\(min(id, 9))")!
            return WKWebsiteDataStore(forIdentifier: uuid)
        }
        return dataStore
    }

    /// Copies Google/YouTube cookies from the default store into `target` (no-op for the default store).
    static func syncCookies(into target: WKWebsiteDataStore, completion: @escaping () -> Void) {
        if target === dataStore { completion(); return }
        dataStore.httpCookieStore.getAllCookies { cookies in
            let wanted = cookies.filter {
                let d = $0.domain.lowercased()
                return d.contains("youtube") || d.contains("google")
            }
            let group = DispatchGroup()
            for c in wanted {
                group.enter()
                target.httpCookieStore.setCookie(c) { group.leave() }
            }
            group.notify(queue: .main) { completion() }
        }
    }

    static func makeConfiguration(deckId: Int? = nil) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        if let id = deckId {
            config.processPool = pool(forDeck: id)
            config.websiteDataStore = dataStore(forDeck: id)
        } else {
            config.processPool = processPool
            config.websiteDataStore = dataStore
        }
        config.allowsPictureInPictureMediaPlayback = true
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
