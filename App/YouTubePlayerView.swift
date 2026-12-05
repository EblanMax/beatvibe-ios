import SwiftUI
import WebKit

/// Official YouTube IFrame Player API inside WKWebView. No stream ripping.
struct YouTubePlayerView: UIViewRepresentable {
    let videoId: String
    let start: Int
    let end: Int?          // nil = play to end
    let loop: Bool
    let volume: Double     // 0...1
    @Binding var isPlaying: Bool
    var onReady: (() -> Void)? = nil
    var onState: ((Int) -> Void)? = nil  // YT.PlayerState

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(context.coordinator, name: "ytBridge")

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.scrollView.isScrollEnabled = false
        web.isOpaque = false
        web.backgroundColor = .black
        web.loadHTMLString(Self.html(id: videoId, start: start, end: end, loop: loop), baseURL: URL(string: "https://www.youtube.com"))
        context.coordinator.webView = web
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
            web.loadHTMLString(Self.html(id: videoId, start: start, end: end, loop: loop), baseURL: URL(string: "https://www.youtube.com"))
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

    static func html(id: String, start: Int, end: Int?, loop: Bool) -> String {
        let endJS: String
        if let e = end, e > start {
            endJS = String(e)
        } else {
            endJS = "undefined"
        }
        let loopFlag = loop ? "1" : "0"
        // loop requires playlist=videoId per YouTube IFrame API
        let playlist = loop ? ", playlist: '\(id)'" : ""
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
                loop: \(loopFlag)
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

        init(_ parent: YouTubePlayerView) {
            self.parent = parent
            self.loadedId = parent.videoId
            self.loadedStart = parent.start
            self.loadedEnd = parent.end
            self.loadedLoop = parent.loop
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
                    if let s = body["state"] as? Int {
                        // 1 playing, 2 paused, 0 ended
                        if s == 1 { self.parent.isPlaying = true; self.lastPlaying = true }
                        if s == 2 || s == 0 { self.parent.isPlaying = false; self.lastPlaying = false }
                        self.parent.onState?(s)
                    }
                default: break
                }
            }
        }
    }
}
