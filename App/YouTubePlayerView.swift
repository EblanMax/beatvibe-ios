import SwiftUI
import WebKit

/// Official YouTube IFrame / embed player in WKWebView. No stream ripping.
/// Sends a real https embedder origin + Referer so YouTube does not return 152-4.
struct YouTubePlayerView: UIViewRepresentable {
    static let embedOrigin = "https://com.eblanmax.beatvibe"
    static let embedOriginURL = URL(string: embedOrigin)!

    let videoId: String
    let start: Int
    let end: Int?
    let loop: Bool
    let volume: Double
    @Binding var isPlaying: Bool
    var onReady: (() -> Void)? = nil
    var onState: ((Int) -> Void)? = nil
    var onError: ((Int, String) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true
        config.userContentController.add(context.coordinator, name: "ytBridge")
        config.userContentController.addUserScript(WKUserScript(
            source: Self.embedHookScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.scrollView.isScrollEnabled = false
        web.isOpaque = false
        web.backgroundColor = .black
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

        if c.ready {
            let vol = Int((volume * 100).rounded())
            if c.lastVolume != vol {
                c.lastVolume = vol
                web.evaluateJavaScript("window._ytSetVolume && window._ytSetVolume(\(vol));", completionHandler: nil)
            }
            if c.lastPlaying != isPlaying {
                c.lastPlaying = isPlaying
                let cmd = isPlaying ? "window._ytPlay && window._ytPlay();" : "window._ytPause && window._ytPause();"
                web.evaluateJavaScript(cmd, completionHandler: nil)
            }
        }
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
            return "Владелец запретил встраивание этого видео"
        case 152, 153:
            return "YouTube отклонил встроенный плеер. Попробуй другую ссылку или файл с телефона."
        default:
            return "Не удалось воспроизвести видео (код \(code))"
        }
    }

    /// Primary: official /embed URL with Referer + Origin so YouTube sees a valid embedder.
    static func embedRequest(id: String, start: Int, end: Int?, loop: Bool) -> URLRequest {
        var items: [URLQueryItem] = [
            URLQueryItem(name: "enablejsapi", value: "1"),
            URLQueryItem(name: "playsinline", value: "1"),
            URLQueryItem(name: "autoplay", value: "1"),
            URLQueryItem(name: "controls", value: "1"),
            URLQueryItem(name: "modestbranding", value: "1"),
            URLQueryItem(name: "rel", value: "0"),
            URLQueryItem(name: "fs", value: "0"),
            URLQueryItem(name: "origin", value: embedOrigin),
            URLQueryItem(name: "widget_referrer", value: embedOrigin),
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
        request.setValue(embedOrigin, forHTTPHeaderField: "Referer")
        request.setValue(embedOrigin, forHTTPHeaderField: "Origin")
        return request
    }

    /// Fallback: IFrame API HTML identified with the same https origin.
    static func html(id: String, start: Int, end: Int?, loop: Bool) -> String {
        let endJS: String
        if let e = end, e > start {
            endJS = String(e)
        } else {
            endJS = "undefined"
        }
        let loopFlag = loop ? "1" : "0"
        let playlist = loop ? ", playlist: '\(id)'" : ""
        let origin = embedOrigin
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
                onReady: function(e) {
                  window.webkit.messageHandlers.ytBridge.postMessage({type:'ready'});
                },
                onStateChange: function(e) {
                  window.webkit.messageHandlers.ytBridge.postMessage({type:'state', state: e.data});
                },
                onError: function(e) {
                  window.webkit.messageHandlers.ytBridge.postMessage({type:'error', code: e.data});
                }
              }
            });
          }
          window._ytPlay = function(){ if(player && player.playVideo) player.playVideo(); };
          window._ytPause = function(){ if(player && player.pauseVideo) player.pauseVideo(); };
          window._ytSetVolume = function(v){ if(player && player.setVolume) player.setVolume(v); };
          window._ytSeek = function(s){ if(player && player.seekTo) player.seekTo(s, true); };
        </script>
        </body></html>
        """
    }

    /// Hooks YouTube's official embed page player (when we load /embed directly).
    static let embedHookScript = """
    (function() {
      if (location.hostname.indexOf('youtube') === -1) return;
      function post(obj) {
        try { window.webkit.messageHandlers.ytBridge.postMessage(obj); } catch (e) {}
      }
      function scanEmbedError() {
        if (window._ytErrorPosted) return;
        var t = (document.body && (document.body.innerText || document.body.textContent)) || '';
        var m = t.match(/\\b(152|153|150|101|100)\\s*[-–]\\s*\\d+\\b/) || t.match(/Код ошибки:\\s*(\\d+)/i) || t.match(/Error code:\\s*(\\d+)/i);
        if (m) {
          window._ytErrorPosted = true;
          post({type:'error', code: parseInt(m[1], 10)});
        }
      }
      function attach(p) {
        if (!p || window._ytAttached) return false;
        if (typeof p.playVideo !== 'function') return false;
        window._ytAttached = true;
        window._ytPlay = function(){ try { p.playVideo(); } catch(e){} };
        window._ytPause = function(){ try { p.pauseVideo(); } catch(e){} };
        window._ytSetVolume = function(v){ try { p.setVolume(v); } catch(e){} };
        window._ytSeek = function(s){ try { p.seekTo(s, true); } catch(e){} };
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
      function find() {
        scanEmbedError();
        var p = document.getElementById('movie_player');
        if (p && attach(p)) return true;
        return false;
      }
      if (!find()) {
        var n = 0;
        var t = setInterval(function() {
          n++;
          if (find() || n > 80) clearInterval(t);
        }, 200);
      }
    })();
    """

    enum LoadMode {
        case embedRequest
        case iframeHTML
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: YouTubePlayerView
        weak var webView: WKWebView?
        var ready = false
        var loadedId = ""
        var loadedStart = 0
        var loadedEnd: Int? = nil
        var loadedLoop = false
        var lastVolume = -1
        var lastPlaying: Bool? = nil
        var mode: LoadMode = .embedRequest
        var didFallback = false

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
            mode = .embedRequest
        }

        func loadInitial(in web: WKWebView) {
            mode = .embedRequest
            didFallback = false
            ready = false
            lastVolume = -1
            lastPlaying = nil
            web.load(YouTubePlayerView.embedRequest(
                id: loadedId, start: loadedStart, end: loadedEnd, loop: loadedLoop
            ))
        }

        func fallbackToHTML() {
            guard !didFallback else { return }
            didFallback = true
            mode = .iframeHTML
            ready = false
            lastVolume = -1
            lastPlaying = nil
            webView?.loadHTMLString(
                YouTubePlayerView.html(id: loadedId, start: loadedStart, end: loadedEnd, loop: loadedLoop),
                baseURL: YouTubePlayerView.embedOriginURL
            )
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            DispatchQueue.main.async {
                switch type {
                case "ready":
                    self.ready = true
                    let vol = Int((self.parent.volume * 100).rounded())
                    self.lastVolume = vol
                    self.webView?.evaluateJavaScript("window._ytSetVolume && window._ytSetVolume(\(vol));", completionHandler: nil)
                    if self.parent.isPlaying {
                        self.lastPlaying = true
                        self.webView?.evaluateJavaScript("window._ytPlay && window._ytPlay();", completionHandler: nil)
                    }
                    self.parent.onReady?()
                case "state":
                    if let s = Self.intValue(body["state"]) {
                        if s == 1 { self.parent.isPlaying = true; self.lastPlaying = true }
                        if s == 2 || s == 0 { self.parent.isPlaying = false; self.lastPlaying = false }
                        self.parent.onState?(s)
                    }
                case "error":
                    let code = Self.intValue(body["code"]) ?? 0
                    self.handlePlayerError(code)
                default:
                    break
                }
            }
        }

        func handlePlayerError(_ code: Int) {
            let retryable = (code == 150 || code == 152 || code == 153)
            if retryable && mode == .embedRequest && !didFallback {
                fallbackToHTML()
                return
            }
            if retryable && mode == .iframeHTML && !didFallback {
                // Should not happen (didFallback is set when entering HTML), but be safe.
                return
            }
            parent.isPlaying = false
            lastPlaying = false
            parent.onError?(code, YouTubePlayerView.errorMessage(for: code))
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
