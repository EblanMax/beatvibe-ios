import SwiftUI
import WebKit

/// Plays a YouTube video by loading the normal first-party mobile page
/// (https://m.youtube.com/watch?v=ID) in a WKWebView and driving that page's
/// <video> element with injected JavaScript. No embed/IFrame, no extraction:
/// the user's own YouTube session (cookies) applies because the page is first-party.
struct YouTubePlayerView: UIViewRepresentable {
    let videoId: String
    let start: Int
    let end: Int?
    let loop: Bool
    let volume: Double
    let applyToken: Int
    @Binding var isPlaying: Bool
    var onReady: (() -> Void)? = nil
    var onProblem: ((String) -> Void)? = nil
    var onAuth: ((Bool?) -> Void)? = nil
    var onVolumeSupport: ((Bool) -> Void)? = nil
    var onOpenURL: ((URL) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = YouTubeWeb.makeConfiguration()
        config.userContentController.add(context.coordinator, name: "ytBridge")
        config.userContentController.addUserScript(WKUserScript(
            source: Self.bootScript(id: videoId, start: start, end: end, loop: loop, volume: volume),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))

        let web = WKWebView(frame: .zero, configuration: config)
        YouTubeWeb.applyCommonSettings(to: web)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.scrollView.isScrollEnabled = true
        web.scrollView.bounces = false
        context.coordinator.webView = web
        context.coordinator.load(in: web)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let c = context.coordinator
        c.parent = self

        let sig = "\(start)|\(end ?? 0)|\(loop)"
        let tokenChanged = c.lastApplyToken != applyToken
        if c.lastConfigSig != sig || tokenChanged {
            c.lastConfigSig = sig
            c.lastApplyToken = applyToken
            c.pushConfig(in: web, seek: tokenChanged)
        }
        c.syncTransport(in: web)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.evaluateJavaScript("window.__bvPause && window.__bvPause();", completionHandler: nil)
        web.stopLoading()
        web.load(URLRequest(url: URL(string: "about:blank")!))
        web.configuration.userContentController.removeScriptMessageHandler(forName: "ytBridge")
    }

    static func bootScript(id: String, start: Int, end: Int?, loop: Bool, volume: Double) -> String {
        let boot = "window.__bvBoot = {id:'\(id)',start:\(start),end:\(end ?? 0),loop:\(loop ? "true" : "false"),volume:\(String(format: "%.3f", volume))};\n"
        return boot + pageScript
    }

    // MARK: - Injected page script

    /// Finds the page's <video>, controls it, enforces the A-B range, reports state.
    /// Written defensively: every selector is optional and nothing throws if YouTube changes markup.
    static let pageScript = #"""
    (function() {
      if (window.__bvInstalled) return;
      window.__bvInstalled = true;
      var boot = window.__bvBoot || {};
      var cfg = {
        id: boot.id || null,
        start: boot.start || 0,
        end: boot.end || 0,
        loop: !!boot.loop,
        volume: (typeof boot.volume === 'number') ? boot.volume : 1,
        startDone: false
      };
      var cur = null;
      var lastSig = '';
      var lastAuth = 'x';
      var volReported = false;
      var signinPosted = false;
      var novideoPosted = false;
      var ticks = 0;

      function post(o) {
        try { window.webkit.messageHandlers.ytBridge.postMessage(o); } catch (e) {}
      }
      function pageVideoId() {
        try { return new URL(location.href).searchParams.get('v'); } catch (e) { return null; }
      }
      function onTarget() { return !cfg.id || pageVideoId() === cfg.id; }
      function isAd() {
        try { return !!document.querySelector('.ad-showing, .ad-interrupting, .ytp-ad-player-overlay, .ytm-ad-showing'); }
        catch (e) { return false; }
      }

      // Optional compact look: hide everything below the player and the app-install banners.
      function injectCSS() {
        try {
          if (document.getElementById('__bvcss')) return;
          var s = document.createElement('style');
          s.id = '__bvcss';
          s.textContent =
            'ytm-pivot-bar-renderer, ytm-item-section-renderer, ytm-comments-entry-point-header-renderer,' +
            ' ytm-single-column-watch-next-results-renderer, ytm-mealbar-promo-renderer,' +
            ' ytm-promoted-sparkles-web-renderer, ytm-app-promo-renderer, ytm-engagement-panel,' +
            ' #related, #comments, .watch-below-the-player { display: none !important; }' +
            ' body, html { overflow-x: hidden !important; }';
          (document.head || document.documentElement).appendChild(s);
        } catch (e) {}
      }

      function applyVolume() {
        var v = cur;
        if (!v) return;
        try {
          if (cfg.volume <= 0.001) { v.muted = true; }
          else { v.muted = false; v.volume = Math.max(0, Math.min(1, cfg.volume)); }
          if (!volReported && cfg.volume > 0.001 && cfg.volume < 0.95) {
            volReported = true;
            // iOS WebKit ignores <video>.volume (always reads back 1).
            post({type: 'volume', supported: Math.abs((v.volume || 0) - cfg.volume) < 0.06});
          }
        } catch (e) {}
      }

      function clickPlayButton() {
        var sels = [
          '.ytp-large-play-button', 'button.player-control-play-pause-icon',
          '.player-control-play-pause-icon', '.ytp-play-button',
          'button[aria-label="Play"]', 'button[aria-label="Воспроизвести"]',
          'button[aria-label="Смотреть"]', '.large-media-controls-play-pause'
        ];
        for (var i = 0; i < sels.length; i++) {
          var el = null;
          try { el = document.querySelector(sels[i]); } catch (e) {}
          if (el && el.click) { try { el.click(); return true; } catch (e) {} }
        }
        return false;
      }

      function tryPlay() {
        var v = cur || document.querySelector('video');
        if (!v) { clickPlayButton(); return; }
        var p;
        try { p = v.play(); } catch (e) { p = null; }
        if (p && p.catch) {
          p.catch(function() { if (v.paused) clickPlayButton(); });
        }
      }

      function effectiveEnd(v) {
        var s = cfg.start || 0;
        if (cfg.end > s) return cfg.end;
        var d = v.duration;
        return (isFinite(d) && d > 0) ? d : 0;
      }

      // A-B range + loop. Never touches ads or another video that was opened from the page.
      function enforce() {
        var v = cur;
        if (!v || !onTarget() || isAd()) return;
        var s = cfg.start || 0;
        if (!cfg.startDone && v.readyState >= 1) {
          cfg.startDone = true;
          if (s > 0 && v.currentTime < s - 0.5) { try { v.currentTime = s; } catch (e) {} }
          return;
        }
        if (v.paused) return;
        var hasRange = cfg.end > s;
        var e = effectiveEnd(v);
        if (e <= 0) return;
        var margin = hasRange ? 0.08 : 0.35;
        if (v.currentTime >= e - margin) {
          if (cfg.loop) {
            try { v.currentTime = s; } catch (x) {}
          } else if (hasRange) {
            try { v.pause(); } catch (x) {}
          }
        }
      }

      function report(force) {
        var v = cur;
        if (!v) return;
        var d = isFinite(v.duration) ? v.duration : 0;
        var o = { type: 'state', playing: (!v.paused && !v.ended), t: v.currentTime || 0, d: d };
        var sig = o.playing + '|' + Math.floor(o.t) + '|' + Math.floor(d);
        if (force || sig !== lastSig) { lastSig = sig; post(o); }
      }

      function attach(v) {
        if (v.__bv) return;
        v.__bv = true;
        try {
          v.setAttribute('playsinline', '');
          v.setAttribute('webkit-playsinline', '');
        } catch (e) {}
        v.addEventListener('timeupdate', function() { enforce(); report(false); });
        v.addEventListener('play', function() { report(true); });
        v.addEventListener('playing', function() { report(true); });
        v.addEventListener('pause', function() { report(true); });
        v.addEventListener('ended', function() {
          if (cfg.loop && onTarget() && !isAd()) {
            try { v.currentTime = cfg.start || 0; } catch (e) {}
            tryPlay();
          }
          report(true);
        });
        v.addEventListener('loadedmetadata', function() { enforce(); });
      }

      function detectSignedIn() {
        try {
          if (window.ytcfg && typeof window.ytcfg.get === 'function') {
            var l = window.ytcfg.get('LOGGED_IN');
            if (l === true || l === false) return l;
          }
        } catch (e) {}
        try {
          if (document.querySelector('ytm-topbar-menu-button-renderer img, button[aria-label*="ccount" i] img, button[aria-label*="Аккаунт" i] img')) return true;
          if (document.querySelector('a[href*="ServiceLogin"], a[href*="accounts.google.com"]')) return false;
        } catch (e) {}
        return null;
      }

      function botWall() {
        try {
          var t = (document.body && (document.body.innerText || document.body.textContent)) || '';
          var low = t.toLowerCase();
          return t.indexOf('не бот') !== -1 || low.indexOf('not a bot') !== -1
            || low.indexOf('sign in to confirm') !== -1
            || (low.indexOf('confirm you') !== -1 && low.indexOf('bot') !== -1);
        } catch (e) { return false; }
      }

      function tick() {
        ticks++;
        injectCSS();

        var v = document.querySelector('video');
        if (v && v !== cur) {
          cur = v;
          cfg.startDone = false;
          volReported = false;
          attach(v);
          applyVolume();
          post({ type: 'ready' });
        }
        if (cur && !document.contains(cur)) { cur = null; }

        enforce();
        report(false);

        var a = detectSignedIn();
        var as = String(a);
        if (as !== lastAuth) { lastAuth = as; post({ type: 'auth', signedIn: a }); }

        var idle = (!cur) || cur.paused || cur.readyState === 0;
        if (idle && !signinPosted && ticks % 4 === 0 && botWall()) {
          signinPosted = true;
          post({ type: 'signin' });
        }
        if (!cur && !signinPosted && !novideoPosted && ticks > 40) {
          novideoPosted = true;
          post({ type: 'novideo' });
        }
      }

      window.__bvConfigure = function(id, start, end, loop, vol, seekNow) {
        cfg.id = id;
        cfg.start = start || 0;
        cfg.end = end || 0;
        cfg.loop = !!loop;
        cfg.volume = vol;
        cfg.startDone = true;
        if (seekNow && cur && onTarget()) {
          try { cur.currentTime = cfg.start; } catch (e) {}
        }
        applyVolume();
      };
      window.__bvSetVolume = function(vol) { cfg.volume = vol; applyVolume(); };
      window.__bvPlay = function() { tryPlay(); };
      window.__bvPause = function() {
        var v = cur || document.querySelector('video');
        if (v) { try { v.pause(); } catch (e) {} }
      };

      setInterval(tick, 500);
      setInterval(function() { if (cur && !cur.paused) enforce(); }, 120);
      tick();
    })();
    """#

    // MARK: - Coordinator

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var parent: YouTubePlayerView
        weak var webView: WKWebView?
        var ready = false
        var lastConfigSig = ""
        var lastApplyToken = 0
        var lastVolume = -1.0
        var lastPlaying: Bool? = nil
        /// Ignore "paused" echoes right after we sent play/pause ourselves.
        var commandUntil = Date.distantPast

        init(_ parent: YouTubePlayerView) {
            self.parent = parent
            self.lastConfigSig = "\(parent.start)|\(parent.end ?? 0)|\(parent.loop)"
            self.lastApplyToken = parent.applyToken
        }

        func load(in web: WKWebView) {
            ready = false
            lastVolume = -1
            lastPlaying = nil
            web.load(URLRequest(url: YouTubeWeb.watchURL(id: parent.videoId)))
        }

        func pushConfig(in web: WKWebView, seek: Bool) {
            guard ready else { return }
            let p = parent
            let js = "window.__bvConfigure && window.__bvConfigure('\(p.videoId)',\(p.start),\(p.end ?? 0),\(p.loop ? "true" : "false"),\(String(format: "%.3f", p.volume)),\(seek ? "true" : "false"));"
            web.evaluateJavaScript(js, completionHandler: nil)
            if seek {
                lastPlaying = true
                commandUntil = Date().addingTimeInterval(2)
                if !p.isPlaying { p.isPlaying = true }
                web.evaluateJavaScript("window.__bvPlay && window.__bvPlay();", completionHandler: nil)
            }
        }

        func syncTransport(in web: WKWebView) {
            guard ready else { return }
            if abs(lastVolume - parent.volume) > 0.001 {
                lastVolume = parent.volume
                web.evaluateJavaScript("window.__bvSetVolume && window.__bvSetVolume(\(String(format: "%.3f", parent.volume)));", completionHandler: nil)
            }
            if lastPlaying != parent.isPlaying {
                lastPlaying = parent.isPlaying
                commandUntil = Date().addingTimeInterval(2)
                let cmd = parent.isPlaying
                    ? "window.__bvPlay && window.__bvPlay();"
                    : "window.__bvPause && window.__bvPause();"
                web.evaluateJavaScript(cmd, completionHandler: nil)
            }
        }

        // MARK: Bridge

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            DispatchQueue.main.async {
                switch type {
                case "ready":
                    self.ready = true
                    self.lastPlaying = nil
                    if let web = self.webView { self.syncTransport(in: web) }
                    self.parent.onReady?()
                case "state":
                    let playing = (body["playing"] as? Bool) ?? false
                    if playing != self.parent.isPlaying && Date() < self.commandUntil { return }
                    self.lastPlaying = playing
                    if self.parent.isPlaying != playing { self.parent.isPlaying = playing }
                case "auth":
                    if let b = body["signedIn"] as? Bool { self.parent.onAuth?(b) }
                    else { self.parent.onAuth?(nil) }
                case "volume":
                    self.parent.onVolumeSupport?((body["supported"] as? Bool) ?? true)
                case "signin":
                    self.parent.onProblem?(YouTubeWeb.signInMessage)
                case "novideo":
                    self.parent.onProblem?(YouTubeWeb.noVideoMessage)
                default:
                    break
                }
            }
        }

        // MARK: Navigation

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            parent.onProblem?(YouTubeWeb.loadFailedMessage)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            if url.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }
            // Never leave the app through youtube:// / itms-apps:// "open in app" links.
            if !YouTubeWeb.isHTTPURL(url) {
                decisionHandler(.cancel)
                return
            }
            let isMain = navigationAction.targetFrame?.isMainFrame == true
            let isPopup = navigationAction.targetFrame == nil
            if YouTubeWeb.isAccountOrSupportURL(url) && (isMain || isPopup) {
                parent.onOpenURL?(url)
                decisionHandler(.cancel)
                return
            }
            if isPopup {
                if YouTubeWeb.isYouTubeHost(url) { webView.load(URLRequest(url: url)) }
                else { parent.onOpenURL?(url) }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = navigationAction.request.url, YouTubeWeb.isHTTPURL(url) else { return nil }
            if YouTubeWeb.isAccountOrSupportURL(url) || !YouTubeWeb.isYouTubeHost(url) {
                parent.onOpenURL?(url)
            } else {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}
