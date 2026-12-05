import SwiftUI
import WebKit

/// Plays a YouTube video by loading the normal first-party mobile page
/// (https://m.youtube.com/watch?v=ID) in a WKWebView and driving that page's
/// <video> element with injected JavaScript. No embed/IFrame, no extraction:
/// the user's own YouTube session (cookies) applies because the page is first-party.
struct YouTubePlayerView: UIViewRepresentable {
    let deck: Deck
    let analyse: Bool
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
        let config = YouTubeWeb.makeConfiguration(deckId: deck.id)
        config.userContentController.add(WeakBridge(context.coordinator), name: "ytBridge")
        config.userContentController.addUserScript(WKUserScript(
            source: Self.visibilityShim,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        let resume = deck.resumeAt
        deck.resumeAt = 0
        config.userContentController.addUserScript(WKUserScript(
            source: Self.bootScript(id: videoId, start: start, end: end, loop: loop, volume: volume,
                                    analyse: analyse, resumeAt: resume),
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
        deck.ytController = context.coordinator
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

    static func bootScript(id: String, start: Int, end: Int?, loop: Bool, volume: Double,
                           analyse: Bool, resumeAt: Double) -> String {
        let boot = "window.__bvBoot = {id:'\(id)',start:\(start),end:\(end ?? 0),loop:\(loop ? "true" : "false"),volume:\(String(format: "%.3f", volume)),analyse:\(analyse ? "true" : "false"),resumeAt:\(String(format: "%.2f", resumeAt))};\n"
        return boot + pageScript
    }

    /// Runs before YouTube's own scripts: the page always believes it is visible,
    /// so it does not pause itself on visibilitychange/pagehide when the app is in background.
    static let visibilityShim = #"""
    (function() {
      if (window.__bvVis) return;
      window.__bvVis = true;
      function def(o, k, v) {
        try { Object.defineProperty(o, k, { configurable: true, get: function() { return v; } }); } catch (e) {}
      }
      def(Document.prototype, 'hidden', false);
      def(Document.prototype, 'webkitHidden', false);
      def(Document.prototype, 'visibilityState', 'visible');
      def(Document.prototype, 'webkitVisibilityState', 'visible');
      def(document, 'hidden', false);
      def(document, 'visibilityState', 'visible');
      try { Document.prototype.hasFocus = function() { return true; }; } catch (e) {}
      var types = ['visibilitychange', 'webkitvisibilitychange', 'pagehide', 'freeze', 'blur'];
      function block(e) {
        if (e.target === window || e.target === document) {
          e.stopImmediatePropagation();
        }
      }
      types.forEach(function(t) {
        try { window.addEventListener(t, block, true); } catch (e) {}
        try { document.addEventListener(t, block, true); } catch (e) {}
      });
    })();
    """#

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
        startDone: false,
        analyse: !!boot.analyse,
        resumeAt: boot.resumeAt || 0
      };
      // Intended state: true after our «Играть», false after our «Пауза» / user pause on the page.
      var want = false;
      var bg = false;
      var lastTouch = 0;
      var resumeTimes = [];
      var resumePending = false;
      var contention = false;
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
          var target = cfg.resumeAt > 0 ? cfg.resumeAt : s;
          cfg.resumeAt = 0;
          if (target > 0 && Math.abs(v.currentTime - target) > 0.5) { try { v.currentTime = target; } catch (e) {} }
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
            want = false;
            try { v.pause(); } catch (x) {}
          }
        }
      }

      function report(force) {
        var v = cur;
        if (!v) return;
        var d = isFinite(v.duration) ? v.duration : 0;
        var o = { type: 'state', playing: (!v.paused && !v.ended), t: v.currentTime || 0, d: d };
        // A pause we did not ask for is being auto-resumed: do not flip the app's button to «Играть».
        if (!o.playing && want && !contention && !v.ended && onTarget() && !isAd()) return;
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
        v.addEventListener('play', function() { resumeAudio(); report(true); });
        v.addEventListener('playing', function() { resumeAudio(); hookAudio(v); report(true); });
        v.addEventListener('pause', function() { onPaused(v); report(true); });
        v.addEventListener('ended', function() {
          if (cfg.loop && onTarget() && !isAd()) {
            try { v.currentTime = cfg.start || 0; } catch (e) {}
            tryPlay();
          } else if (onTarget() && !isAd()) {
            want = false;
          }
          report(true);
        });
        v.addEventListener('loadedmetadata', function() { enforce(); });
      }

      // ---------- Auto-resume of pauses we did not ask for (background, other deck, iOS) ----------
      function onPaused(v) {
        if (v !== cur || !want || v.ended || !onTarget() || isAd()) return;
        if (!bg && Date.now() - lastTouch < 1500) { want = false; return; } // user tapped YouTube's own pause
        scheduleResume(false);
      }
      function scheduleResume(fromBg) {
        if (contention || resumePending) return;
        if (!fromBg) {
          var now = Date.now();
          resumeTimes = resumeTimes.filter(function(t) { return now - t < 15000; });
          if (resumeTimes.length >= 5) {
            contention = true;
            post({ type: 'contention' });
            report(true);
            return;
          }
          resumeTimes.push(now);
        }
        resumePending = true;
        setTimeout(function() {
          resumePending = false;
          if (want && cur && cur.paused && !cur.ended) { resumeAudio(); tryPlay(); }
        }, bg ? 250 : 600);
      }
      document.addEventListener('touchstart', function(e) { if (!e.isTrusted) return; lastTouch = Date.now(); resumeAudio(); }, true);
      document.addEventListener('click', function(e) { if (!e.isTrusted) return; lastTouch = Date.now(); resumeAudio(); if (cur) hookAudio(cur); }, true);

      // ---------- Web Audio beat analyser ----------
      // <video> -> MediaElementSource -> destination (sound) and -> lowpass 160Hz -> ScriptProcessor (levels).
      // Hooked only when the AudioContext is already running, otherwise the sound would go silent.
      var AC = window.AudioContext || window.webkitAudioContext;
      var actx = null, lp = null, sp = null, sink = null, hookedSrc = null;
      var audioState = (cfg.analyse && AC) ? 'pending' : 'off';
      var zeroRun = 0, notRunningSince = 0, okPosted = false;

      function resumeAudio() {
        if (actx && actx.state !== 'running') {
          try { var p = actx.resume(); if (p && p.catch) p.catch(function() {}); } catch (e) {}
        }
      }
      function failAudio(reason) {
        if (audioState === 'failed' || audioState === 'off') return;
        var wasHooked = !!hookedSrc;
        audioState = 'failed';
        post({ type: 'analyser', ok: false, reason: reason, hooked: wasHooked });
      }
      function ensureCtx() {
        if (audioState === 'off' || audioState === 'failed') return null;
        if (!actx) {
          try {
            actx = new AC();
            actx.onstatechange = function() { if (actx.state !== 'running' && hookedSrc) resumeAudio(); };
          } catch (e) { failAudio('noctx'); return null; }
        }
        resumeAudio();
        return actx;
      }
      function onProc(e) {
        var d = e.inputBuffer.getChannelData(0);
        var sum = 0, mx = 0;
        for (var i = 0; i < d.length; i++) {
          var x = d[i]; sum += x * x;
          var a = x < 0 ? -x : x; if (a > mx) mx = a;
        }
        var rms = Math.sqrt(sum / d.length);
        var v = cur;
        var playing = v && !v.paused && !v.ended && !v.muted && v.readyState >= 3;
        if (!playing) return;
        if (!isAd()) {
          if (mx < 1e-6) {
            zeroRun += d.length / (e.inputBuffer.sampleRate || 44100);
            if (zeroRun > 3.5 && audioState === 'on') failAudio('silent');
          } else {
            zeroRun = 0;
            if (!okPosted && audioState === 'on') { okPosted = true; post({ type: 'analyser', ok: true }); }
          }
        }
        if (audioState === 'on') post({ type: 'lvl', v: Math.min(1, rms * 3) });
      }
      function hookAudio(v) {
        if (audioState === 'off' || audioState === 'failed' || !v) return;
        if (v.__bvSrc) return;
        var c = ensureCtx();
        if (!c) return;
        if (c.state !== 'running') {
          if (!notRunningSince) notRunningSince = Date.now();
          else if (Date.now() - notRunningSince > 8000 && !v.paused) failAudio('ctx');
          return;
        }
        try {
          if (!lp) {
            lp = c.createBiquadFilter();
            lp.type = 'lowpass'; lp.frequency.value = 160; lp.Q.value = 0.8;
            sp = c.createScriptProcessor(1024, 1, 1);
            sink = c.createGain(); sink.gain.value = 0;
            lp.connect(sp); sp.connect(sink); sink.connect(c.destination);
            sp.onaudioprocess = onProc;
          }
          var src = c.createMediaElementSource(v);
          v.__bvSrc = src;
          src.connect(c.destination);
          src.connect(lp);
          if (hookedSrc && hookedSrc !== src) { try { hookedSrc.disconnect(lp); } catch (e) {} }
          hookedSrc = src;
          audioState = 'on';
          zeroRun = 0;
        } catch (e) { failAudio('hook'); }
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
        if (cur && !cur.paused) hookAudio(cur);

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
      window.__bvPlay = function() {
        want = true; contention = false; resumeTimes = [];
        resumeAudio(); tryPlay();
      };
      window.__bvPause = function() {
        want = false;
        var v = cur || document.querySelector('video');
        if (v) { try { v.pause(); } catch (e) {} }
      };
      window.__bvSetBackground = function(b) {
        bg = !!b;
        resumeAudio();
        if (want && cur && cur.paused && !cur.ended) tryPlay();
      };
      // Keep trying while paused by the system (timers are throttled in background, still fire).
      setInterval(function() {
        if (hookedSrc) resumeAudio();
        if (!want || contention || !cur || !cur.paused || cur.ended || !onTarget() || isAd()) return;
        if (bg) { tryPlay(); } else { scheduleResume(false); }
      }, 1000);

      setInterval(tick, 500);
      setInterval(function() { if (cur && !cur.paused) enforce(); }, 120);
      tick();
    })();
    """#

    // MARK: - Coordinator

    /// Breaks the WKUserContentController -> handler retain cycle.
    final class WeakBridge: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?
        init(_ t: WKScriptMessageHandler) { target = t }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(c, didReceive: message)
        }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, YouTubeController {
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
            let url = YouTubeWeb.watchURL(id: parent.videoId)
            YouTubeWeb.syncCookies(into: web.configuration.websiteDataStore) { [weak web] in
                web?.load(URLRequest(url: url))
            }
        }

        // MARK: YouTubeController (direct path, works without a SwiftUI refresh)

        func jsPlay() {
            guard ready, let web = webView else { return }
            lastPlaying = true
            commandUntil = Date().addingTimeInterval(2)
            web.evaluateJavaScript("window.__bvPlay && window.__bvPlay();", completionHandler: nil)
        }

        func jsPause() {
            guard ready, let web = webView else { return }
            lastPlaying = false
            commandUntil = Date().addingTimeInterval(2)
            web.evaluateJavaScript("window.__bvPause && window.__bvPause();", completionHandler: nil)
        }

        func setBackground(_ bg: Bool) {
            webView?.evaluateJavaScript("window.__bvSetBackground && window.__bvSetBackground(\(bg ? "true" : "false"));", completionHandler: nil)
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
            if type == "lvl" {
                // Hot path (~40/s): no dispatch, no SwiftUI publish.
                if let v = body["v"] as? Double { parent.deck.feedYouTubeLevel(Float(v)) }
                return
            }
            DispatchQueue.main.async {
                switch type {
                case "ready":
                    self.ready = true
                    self.lastPlaying = nil
                    if let web = self.webView { self.syncTransport(in: web) }
                    self.parent.onReady?()
                case "state":
                    if let t = body["t"] as? Double { self.parent.deck.lastYouTubeTime = t }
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
                case "analyser":
                    let deck = self.parent.deck
                    if (body["ok"] as? Bool) == true {
                        deck.ytAnalyserOK = true
                    } else {
                        deck.ytAnalyserOK = false
                        if (body["hooked"] as? Bool) == true {
                            // Web Audio was attached but heard nothing: reload the page without it,
                            // so the sound is untouched; vibration falls back to the tempo pulse.
                            deck.ytAnalyseBroken = true
                            deck.reloadYouTubePlayer(keepPosition: true)
                        }
                    }
                case "contention":
                    self.parent.onProblem?(YouTubeWeb.contentionMessage)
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
