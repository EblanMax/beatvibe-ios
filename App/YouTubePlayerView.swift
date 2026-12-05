import SwiftUI
import WebKit

/// Official YouTube IFrame / embed player in WKWebView. No stream ripping.
struct YouTubePlayerView: UIViewRepresentable {
    let videoId: String
    let start: Int
    let end: Int?
    let loop: Bool
    let volume: Double
    @Binding var isPlaying: Bool
    var onReady: (() -> Void)? = nil
    var onState: ((Int) -> Void)? = nil
    var onError: ((Int, String) -> Void)? = nil
    var onOpenURL: ((URL) -> Void)? = nil
    var onSignInRequired: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = YouTubeWeb.makeConfiguration()
        config.userContentController.add(context.coordinator, name: "ytBridge")
        config.userContentController.addUserScript(WKUserScript(
            source: Self.pageScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        ))

        let web = WKWebView(frame: .zero, configuration: config)
        YouTubeWeb.applyCommonSettings(to: web)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.scrollView.isScrollEnabled = false
        context.coordinator.webView = web
        context.coordinator.loadInitial(in: web)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let c = context.coordinator
        c.parent = self

        if c.loadedId != videoId || c.loadedStart != start || c.loadedEnd != end || c.loadedLoop != loop {
            c.loadedId = videoId
            c.loadedStart = start
            c.loadedEnd = end
            c.loadedLoop = loop
            c.resetForReload()
            c.loadInitial(in: web)
            return
        }

        c.syncTransport(in: web)
    }

    static func errorMessage(for code: Int) -> String {
        switch code {
        case 2:
            return "Неверные параметры воспроизведения"
        case 5:
            return "Ошибка проигрывателя YouTube"
        case 100:
            return "Видео не найдено или недоступно"
        case 101, 150:
            return YouTubeWeb.ownerBlockedMessage
        case 152, 153:
            return "YouTube отклонил встроенный плеер. Попробуй войти в YouTube или выбрать файл с телефона."
        default:
            return "Не удалось воспроизвести видео (код \(code))"
        }
    }

    /// Fallback: official /embed URL so YouTube cookies are first-party after sign-in.
    static func embedRequest(id: String, start: Int, end: Int?, loop: Bool) -> URLRequest {
        var items: [URLQueryItem] = [
            URLQueryItem(name: "enablejsapi", value: "1"),
            URLQueryItem(name: "playsinline", value: "1"),
            URLQueryItem(name: "autoplay", value: "1"),
            URLQueryItem(name: "controls", value: "1"),
            URLQueryItem(name: "modestbranding", value: "1"),
            URLQueryItem(name: "rel", value: "0"),
            URLQueryItem(name: "fs", value: "0"),
            URLQueryItem(name: "origin", value: YouTubeWeb.embedOrigin),
            URLQueryItem(name: "widget_referrer", value: YouTubeWeb.embedOrigin),
            URLQueryItem(name: "start", value: String(start))
        ]
        if let e = end, e > start {
            items.append(URLQueryItem(name: "end", value: String(e)))
        }
        if loop {
            items.append(URLQueryItem(name: "loop", value: "1"))
            items.append(URLQueryItem(name: "playlist", value: id))
        }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "www.youtube.com"
        comps.path = "/embed/\(id)"
        comps.queryItems = items
        var request = URLRequest(url: comps.url!)
        request.setValue(YouTubeWeb.embedOrigin, forHTTPHeaderField: "Referer")
        request.setValue(YouTubeWeb.embedOrigin, forHTTPHeaderField: "Origin")
        return request
    }

    /// Primary: IFrame API HTML with a real https origin, so play/pause/seek work via JS.
    static func html(id: String, start: Int, end: Int?, loop: Bool) -> String {
        let endJS: String
        if let e = end, e > start {
            endJS = String(e)
        } else {
            endJS = "undefined"
        }
        let loopFlag = loop ? "1" : "0"
        let playlist = loop ? ", playlist: '\(id)'" : ""
        let origin = YouTubeWeb.embedOrigin
        return """
        <!DOCTYPE html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <style>
          html,body{margin:0;padding:0;background:#000;height:100%;overflow:hidden}
          #player{position:absolute;inset:0;width:100%;height:100%}
        </style>
        </head><body>
        <div id="player"></div>
        <script>
          var tag = document.createElement('script');
          tag.src = "https://www.youtube.com/iframe_api";
          document.head.appendChild(tag);
          var player;
          function post(obj) {
            try { window.webkit.messageHandlers.ytBridge.postMessage(obj); } catch (e) {}
          }
          function onYouTubeIframeAPIReady() {
            player = new YT.Player('player', {
              height: '100%', width: '100%',
              videoId: '\(id)',
              playerVars: {
                autoplay: 1,
                controls: 1,
                playsinline: 1,
                modestbranding: 1,
                rel: 0,
                fs: 0,
                start: \(start),
                end: \(endJS),
                loop: \(loopFlag),
                origin: '\(origin)',
                widget_referrer: '\(origin)'
                \(playlist)
              },
              events: {
                onReady: function(e) { post({type:'ready'}); },
                onStateChange: function(e) { post({type:'state', state: e.data}); },
                onError: function(e) { post({type:'error', code: e.data}); }
              }
            });
          }
          window._ytPlay = function(){ if(player && player.playVideo) player.playVideo(); };
          window._ytPause = function(){ if(player && player.pauseVideo) player.pauseVideo(); };
          window._ytSetVolume = function(v){ if(player && player.setVolume) player.setVolume(v); };
          window._ytSeek = function(s){ if(player && player.seekTo) player.seekTo(s, true); };
          window._ytLoad = function(id, start, end) {
            if (!player || !player.loadVideoById) return;
            var o = {videoId: id, startSeconds: start || 0};
            if (end && end > start) o.endSeconds = end;
            player.loadVideoById(o);
          };
        </script>
        </body></html>
        """
    }

    /// Runs on YouTube documents: hooks the official player API and classifies sign-in / bot walls.
    static let pageScript = """
    (function() {
      if (location.hostname.indexOf('youtube') === -1 && location.hostname.indexOf('google') === -1) return;
      function post(obj) {
        try { window.webkit.messageHandlers.ytBridge.postMessage(obj); } catch (e) {}
      }
      function pageText() {
        return (document.body && (document.body.innerText || document.body.textContent)) || '';
      }
      function isSignInWall() {
        var t = pageText();
        if (!t) return false;
        var low = t.toLowerCase();
        if (t.indexOf('не бот') !== -1) return true;
        if (low.indexOf('not a bot') !== -1) return true;
        if (low.indexOf('sign in to confirm') !== -1) return true;
        if (t.indexOf('Войдите в аккаунт') !== -1) return true;
        if (t.indexOf('чтобы подтвердить') !== -1) return true;
        if (low.indexOf('confirm you') !== -1 && low.indexOf('bot') !== -1) return true;
        return false;
      }
      function scan() {
        if (isSignInWall()) {
          if (!window._ytSignInPosted) {
            window._ytSignInPosted = true;
            post({type:'signin'});
          }
          return true;
        }
        if (window._ytErrorPosted) return false;
        var t = pageText();
        var m = t.match(/Код ошибки:\\s*(\\d+)/i) || t.match(/Error code:\\s*(\\d+)/i) || t.match(/\\b(152|153)\\s*[-–]\\s*\\d+\\b/);
        if (m) {
          window._ytErrorPosted = true;
          post({type:'error', code: parseInt(m[1], 10)});
          return true;
        }
        return false;
      }
      function attach(p) {
        if (!p || window._ytAttached) return false;
        if (typeof p.playVideo !== 'function') return false;
        window._ytAttached = true;
        window._ytPlay = function(){ try { p.playVideo(); } catch(e){} };
        window._ytPause = function(){ try { p.pauseVideo(); } catch(e){} };
        window._ytSetVolume = function(v){ try { p.setVolume(v); } catch(e){} };
        window._ytSeek = function(s){ try { p.seekTo(s, true); } catch(e){} };
        window._ytLoad = function(id, start, end) {
          try {
            if (p.loadVideoById) {
              var o = {videoId: id, startSeconds: start || 0};
              if (end && end > start) o.endSeconds = end;
              p.loadVideoById(o);
            } else if (p.seekTo) {
              p.seekTo(start || 0, true);
              p.playVideo();
            }
          } catch(e) {}
        };
        try {
          p.addEventListener('onStateChange', function(s) {
            var state = (typeof s === 'number') ? s : (s && s.data);
            post({type:'state', state: state});
          });
          p.addEventListener('onError', function(s) {
            var code = (typeof s === 'number') ? s : (s && s.data);
            post({type:'error', code: code});
          });
        } catch (e) {}
        post({type:'ready'});
        return true;
      }
      function tick() {
        if (scan()) return true;
        var p = document.getElementById('movie_player');
        if (p && attach(p)) return true;
        return false;
      }
      if (!tick()) {
        var n = 0;
        var t = setInterval(function() {
          n++;
          if (tick() || n > 80) clearInterval(t);
        }, 200);
      }
    })();
    """

    enum LoadMode {
        case iframeHTML
        case embedRequest
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var parent: YouTubePlayerView
        weak var webView: WKWebView?
        var ready = false
        var loadedId = ""
        var loadedStart = 0
        var loadedEnd: Int? = nil
        var loadedLoop = false
        var lastVolume = -1
        var lastPlaying: Bool? = nil
        var mode: LoadMode = .iframeHTML
        var didFallback = false
        var reportedSignIn = false

        init(_ parent: YouTubePlayerView) {
            self.parent = parent
            self.loadedId = parent.videoId
            self.loadedStart = parent.start
            self.loadedEnd = parent.end
            self.loadedLoop = parent.loop
        }

        deinit {
            webView?.configuration.userContentController.removeScriptMessageHandler(forName: "ytBridge")
        }

        func resetForReload() {
            ready = false
            lastVolume = -1
            lastPlaying = nil
            didFallback = false
            reportedSignIn = false
            mode = .iframeHTML
        }

        func loadInitial(in web: WKWebView) {
            mode = .iframeHTML
            didFallback = false
            ready = false
            lastVolume = -1
            lastPlaying = nil
            reportedSignIn = false
            web.loadHTMLString(
                YouTubePlayerView.html(id: loadedId, start: loadedStart, end: loadedEnd, loop: loadedLoop),
                baseURL: YouTubeWeb.embedOriginURL
            )
        }

        /// After a 152-style embed error, or to classify a 101/150, load /embed as first-party YouTube.
        func fallbackToEmbed() {
            guard !didFallback else { return }
            didFallback = true
            mode = .embedRequest
            ready = false
            lastVolume = -1
            lastPlaying = nil
            webView?.load(YouTubePlayerView.embedRequest(
                id: loadedId, start: loadedStart, end: loadedEnd, loop: loadedLoop
            ))
        }

        func syncTransport(in web: WKWebView) {
            guard ready else { return }
            let vol = Int((parent.volume * 100).rounded())
            if lastVolume != vol {
                lastVolume = vol
                web.evaluateJavaScript("window._ytSetVolume && window._ytSetVolume(\(vol));", completionHandler: nil)
            }
            if lastPlaying != parent.isPlaying {
                lastPlaying = parent.isPlaying
                let cmd = parent.isPlaying
                    ? "window._ytPlay && window._ytPlay();"
                    : "window._ytPause && window._ytPause();"
                web.evaluateJavaScript(cmd, completionHandler: nil)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            let bodyDict = message.body as? [String: Any]
            let type: String
            if let t = bodyDict?["type"] as? String {
                type = t
            } else if let t = message.body as? String {
                type = t
            } else {
                return
            }
            DispatchQueue.main.async {
                switch type {
                case "ready":
                    self.ready = true
                    if let web = self.webView { self.syncTransport(in: web) }
                    self.parent.onReady?()
                case "state":
                    if let s = Self.intValue(bodyDict?["state"]) {
                        if s == 1 { self.parent.isPlaying = true; self.lastPlaying = true }
                        if s == 2 || s == 0 { self.parent.isPlaying = false; self.lastPlaying = false }
                        self.parent.onState?(s)
                    }
                case "signin":
                    self.handleSignInRequired()
                case "error":
                    let code = Self.intValue(bodyDict?["code"]) ?? 0
                    self.handlePlayerError(code)
                default:
                    break
                }
            }
        }

        func handleSignInRequired() {
            guard !reportedSignIn else { return }
            reportedSignIn = true
            parent.isPlaying = false
            lastPlaying = false
            parent.onSignInRequired?()
            parent.onError?(0, YouTubeWeb.signInMessage)
        }

        func handlePlayerError(_ code: Int) {
            if reportedSignIn { return }

            // Probe the page: a bot / sign-in wall must not be labeled as "owner blocked".
            webView?.evaluateJavaScript(Self.signInCheckJS) { [weak self] result, _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if (result as? Bool) == true {
                        self.handleSignInRequired()
                        return
                    }
                    self.finishPlayerError(code)
                }
            }
        }

        func finishPlayerError(_ code: Int) {
            if reportedSignIn { return }
            let classifyFirst = (code == 101 || code == 150 || code == 152 || code == 153)
            if classifyFirst && mode == .iframeHTML && !didFallback {
                // Open /embed so we can read the page (and use first-party cookies after sign-in).
                fallbackToEmbed()
                return
            }
            if code == 152 || code == 153, mode == .iframeHTML, !didFallback {
                fallbackToEmbed()
                return
            }
            parent.isPlaying = false
            lastPlaying = false
            if code == 101 || code == 150 {
                parent.onError?(code, YouTubeWeb.ownerBlockedMessage)
            } else {
                parent.onError?(code, YouTubePlayerView.errorMessage(for: code))
            }
        }

        static let signInCheckJS = """
        (function(){
          var t = (document.body && (document.body.innerText || document.body.textContent)) || '';
          var low = t.toLowerCase();
          return t.indexOf('не бот') !== -1 || low.indexOf('not a bot') !== -1
            || low.indexOf('sign in to confirm') !== -1 || t.indexOf('Войдите в аккаунт') !== -1
            || (low.indexOf('confirm you') !== -1 && low.indexOf('bot') !== -1);
        })()
        """

        // MARK: - Navigation / popups

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            openExternal(navigationAction.request.url)
            return nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let isPopup = navigationAction.targetFrame == nil
            let isMainAuth = (navigationAction.targetFrame?.isMainFrame == true) && YouTubeWeb.isAccountOrSupportURL(url)
            if isPopup || isMainAuth {
                if url.absoluteString == "about:blank" && isPopup {
                    openExternal(YouTubeWeb.signInURL)
                } else if YouTubeWeb.isHTTPURL(url) {
                    openExternal(url)
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func openExternal(_ url: URL?) {
            let target = url.flatMap { YouTubeWeb.isHTTPURL($0) ? $0 : nil } ?? YouTubeWeb.signInURL
            parent.onOpenURL?(target)
        }

        static func intValue(_ any: Any?) -> Int? {
            if let i = any as? Int { return i }
            if let n = any as? NSNumber { return n.intValue }
            if let s = any as? String { return Int(s) }
            if let d = any as? Double { return Int(d) }
            return nil
        }
    }
}
