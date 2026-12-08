import Foundation
import VideoToolbox
import WebKit

/// Hardware-decoded video on YouTube.
///
/// YouTube picks the most compact video format the browser says it can play: VP9, or AV1 on
/// newer machines. On a Mac whose graphics chip can't decode those, WebKit still says yes and
/// decodes them on the processor: a 1080p60 video kept the CPU busy, ran the fans, took longer
/// to start and dropped frames. Every Mac decodes H.264 in hardware, so on those Macs YouTube is
/// told only about the formats this Mac's hardware can decode, and it sends H.264 instead.
/// Macs that decode VP9 or AV1 in hardware keep them (nothing changes there).
///
/// It runs on YouTube's pages and YouTube videos embedded in other sites, nowhere else.
enum VideoCodecs {
    /// Settings › Performance › Video quality: "best" (the default) or "smooth".
    static let qualityKey = "videoQuality"
    /// Best quality: VP9 is offered even without hardware for it, so YouTube can send 1440p and
    /// 4K (H.264 stops at 1080p). Not in Eco or Low Power Mode, which keep the lightest formats.
    static var bestQuality: Bool {
        UserDefaults.standard.string(forKey: qualityKey) != "smooth"
            && UserDefaults.standard.string(forKey: Prefs.powerMode) != "eco"
            && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// The codec names to keep from YouTube on this Mac (empty when there's nothing to hide).
    /// AV1 without hardware is always hidden: decoding it on the processor costs far more than VP9.
    static var hidden: [String] {
        if ProcessInfo.processInfo.environment["UFOLIO_CODECS_OFF"] != nil { return [] }   // measuring only
        var names: [String] = []
        if !bestQuality && !hardwareVP9 { names += ["vp9", "vp09"] }
        if !hardwareAV1 { names += ["av01"] }
        return names
    }
    private static let hardwareVP9 = VTIsHardwareDecodeSupported(0x7670_3039)   // 'vp09'
    private static let hardwareAV1 = VTIsHardwareDecodeSupported(0x6176_3031)   // 'av01'

    /// For new pages: nil when there's nothing to hide (the script isn't added at all then).
    static var script: WKUserScript? {
        guard !hidden.isEmpty else { return nil }
        let pattern = hidden.joined(separator: "|")
        let source = """
        (function () {
          if (!/(^|\\.)(youtube\\.com|youtube-nocookie\\.com)$/.test(location.hostname)) return;
          // A video that failed to start because of the hidden formats gets them all back (below).
          try {
            var off = JSON.parse(sessionStorage.getItem('__ufolioCodecsOff') || 'null');
            if (off && Date.now() < off.until) return;
          } catch (e) {}
          // A video only available in a hidden format (some new uploads) couldn't start at all:
          // this tab is then told about every format for 30 minutes and the page reloads once.
          // (On the reload the check above returns first, so it can't happen twice.)
          if (window.top === window) document.addEventListener('error', function (e) {
            var v = e.target;
            if (!v || v.tagName !== 'VIDEO' || !v.error || v.error.code !== 4 || v.currentTime > 1) return;
            try { sessionStorage.setItem('__ufolioCodecsOff', JSON.stringify({ until: Date.now() + 1800000 })); } catch (err) { return; }
            location.reload();
          }, true);
          var soft = /(^|[^a-z0-9])(\(pattern))/i;
          function wrap(owner, name, fallback) {
            var original = owner && owner[name];
            if (typeof original !== 'function') return;
            owner[name] = function (type) {
              if (typeof type === 'string' && soft.test(type)) return fallback;
              return original.apply(this, arguments);
            };
          }
          wrap(window.MediaSource, 'isTypeSupported', false);
          wrap(window.ManagedMediaSource, 'isTypeSupported', false);
          wrap(window.HTMLMediaElement && HTMLMediaElement.prototype, 'canPlayType', '');
          var mc = navigator.mediaCapabilities;
          if (mc && typeof mc.decodingInfo === 'function') {
            var decodingInfo = mc.decodingInfo.bind(mc);
            mc.decodingInfo = function (config) {
              var type = config && config.video && config.video.contentType;
              if (typeof type === 'string' && soft.test(type)) {
                return Promise.resolve({ supported: false, smooth: false, powerEfficient: false });
              }
              return decodingInfo(config);
            };
          }
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// Best quality on YouTube: each video starts in the sharpest stream the player needs for
    /// its size on screen (never below 1080p, where there is one), and steps up in full screen.
    /// YouTube's own "Auto" often starts lower and climbs slowly. A quality you choose in
    /// YouTube's menu is left alone. Nil when Video quality is set to Smoothest.
    static var qualityScript: WKUserScript? {
        guard bestQuality else { return nil }
        let source = """
        (function () {
          if (!/(^|\\.)(youtube\\.com|youtube-nocookie\\.com)$/.test(location.hostname)) return;
          var heights = { highres: 4320, hd2880: 2880, hd2160: 2160, hd1440: 1440, hd1080: 1080, hd720: 720,
                          large: 480, medium: 360, small: 240, tiny: 144 };
          var lastVideo = '', lastNeed = 0, ours = '';
          function apply(force) {
            var p = document.getElementById('movie_player');
            if (!p || typeof p.getAvailableQualityLevels !== 'function') return;
            var data = p.getVideoData ? p.getVideoData() : null, id = data && data.video_id;
            var levels = (p.getAvailableQualityLevels() || []).filter(function (q) { return heights[q]; });
            if (!id || !levels.length) return;
            var box = p.getBoundingClientRect();
            var need = Math.max(1080, Math.round(box.height * (window.devicePixelRatio || 1)));
            if (id === lastVideo && !force) return;
            // Chosen by hand since we set it: leave it.
            if (id === lastVideo && ours && p.getPlaybackQuality && p.getPlaybackQuality() !== ours) return;
            if (id === lastVideo && need <= lastNeed) return;
            lastVideo = id; lastNeed = need;
            // The smallest stream that covers the player, or the biggest there is.
            var pick = levels[0];
            for (var i = 0; i < levels.length; i++) if (heights[levels[i]] >= need) pick = levels[i];
            ours = pick;
            try { p.setPlaybackQualityRange(pick, pick); } catch (e) {}
            try { p.setPlaybackQuality && p.setPlaybackQuality(pick); } catch (e) {}
          }
          // Only when a video starts (and once more a moment later, as YouTube lists its streams
          // just after): nothing runs while nothing plays.
          document.addEventListener('playing', function (e) {
            if (!e.target || e.target.tagName !== 'VIDEO') return;
            apply(false);
            setTimeout(function () { apply(false); }, 1200);
          }, true);
          document.addEventListener('fullscreenchange', function () { setTimeout(function () { apply(true); }, 400); });
          document.addEventListener('webkitfullscreenchange', function () { setTimeout(function () { apply(true); }, 400); });
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .page)
    }
}
