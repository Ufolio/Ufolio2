// Ufolio: YouTube shield. Version: 2026120201
// Runs inside YouTube's own page (youtube.com only), before YouTube's code, so YouTube's player never
// learns an ad was planned. Ported from uBlock Origin's YouTube filters (uAssets, GPL-3.0), the same
// rules Brave's blocker runs. Updated and signed like youtube-ads.js; Ufolio refuses an unsigned copy.
// Ufolio's other YouTube script (youtube-ads.js) still skips any ad that gets through, and hides ad boxes.
(() => {
  'use strict';
  if (window.__ufolioShield) return;
  window.__ufolioShield = true;

  const realStringify = JSON.stringify;
  const href = () => location.href;
  const isEmbed = href().startsWith('https://www.youtube.com/embed/');
  const isTV = href().startsWith('https://www.youtube.com/tv');
  // YouTube Premium has no ads: leave everything alone.
  const premium = () =>
    window.ytInitialData?.topbar?.desktopTopbarRenderer?.logo?.topbarLogoRenderer?.iconImage?.iconType === 'YOUTUBE_PREMIUM_LOGO' ||
    document.getElementById('masthead')?.getAttribute?.('logo-type') === 'YOUTUBE_PREMIUM_LOGO';

  // 1. The video's details: the parts that plan ads are renamed, so the player has none to play.
  //    (Renamed rather than removed: taking them out altogether left the player waiting on a black screen.)
  //    As uBlock Origin does it (uAssets filters.txt and quick-fixes.txt, December 2026):
  //    - /youtubei/v1/player, /get_watch, /watch?, /playlist?list=: the video's own details.
  //    - /youtubei/v1/navigation/resolve_url: a video opened from Home, Search or a link arrives
  //      with its details already fetched (endpoint.watchEndpoint.unserializedPrefetchData.playerResponse),
  //      ads included. This was the gap that let ads through after clicking a video.
  //    - /youtubei/v1/reel/reel_watch_sequence: Shorts, where an ad is a whole entry in the list.
  const AD_URL = /\/youtubei\/v1\/(player|get_watch|navigation\/resolve_url|reel\/reel_watch_sequence)|\/watch\?|\/playlist\?list=/;
  const PLAYER_URL = /\/youtubei\/v1\/player(?:\?|$)/;
  const REEL_URL = /\/reel_watch_sequence/;
  function cleanText(text, url) {
    if (typeof text !== 'string') return text;
    if (REEL_URL.test(url) && text.includes('"isAd"')) {
      try { return realStringify(prune(JSON.parse(text))); } catch (e) { return text; }
    }
    if (!text.includes('"ad') && !text.includes('"playerAds"')) return text;
    if (PLAYER_URL.test(url)) {
      text = text.replace(/"adPlacements.*?("adSlots"|"adBreakHeartbeatParams")/gms, '$1');
    }
    return text.replace(/"adPlacements"/g, '"no_ads"').replace(/"adSlots"/g, '"no_ads"').replace(/"playerAds"/g, '"no_ads"');
  }
  // The same, on objects (uBlock's json-prune): the video's details wherever they turn up, and
  // Shorts entries that are ads taken out of the list.
  function strip(o) {
    if (o && typeof o === 'object') { delete o.adPlacements; delete o.adSlots; delete o.playerAds; }
  }
  const isReelAd = e => e?.command?.reelWatchEndpoint?.adClientParams?.isAd === true ||
                        e?.command?.reelWatchEndpoint?.adClientParams?.isAd === 'true';
  function prune(obj) {
    if (!obj || typeof obj !== 'object') return obj;
    const list = Array.isArray(obj) ? obj : [obj];
    for (const o of list) {
      if (!o || typeof o !== 'object') continue;
      strip(o);
      strip(o.playerResponse);
      strip(o.endpoint?.watchEndpoint?.unserializedPrefetchData?.playerResponse);
      for (const holder of [o, o.reelWatchSequenceResponse]) {
        if (holder && Array.isArray(holder.entries) && holder.entries.some(isReelAd)) {
          holder.entries = holder.entries.filter(e => !isReelAd(e));
        }
      }
    }
    return obj;
  }
  const mayHaveAds = text => typeof text === 'string' &&
    (text.includes('"adPlacements"') || text.includes('"adSlots"') || text.includes('"playerAds"') || text.includes('"isAd"'));
  // Anything YouTube reads with JSON.parse (pages it builds itself, cached responses) is pruned too.
  // Only text that mentions an ad is looked at, so everything else parses exactly as before.
  const realParse = JSON.parse;
  JSON.parse = new Proxy(realParse, {
    apply(target, self, args) {
      const value = Reflect.apply(target, self, args);
      if (isTV || !mayHaveAds(args[0]) || premium()) return value;
      try { return prune(value); } catch (e) { return value; }
    },
  });
  // The first video's details arrive in the page itself.
  let initial;
  try {
    Object.defineProperty(window, 'ytInitialPlayerResponse', {
      configurable: true,
      get() { return initial; },
      set(value) { initial = premium() ? value : prune(value); },
    });
  } catch (e) {}

  // The rest arrive through fetch and XMLHttpRequest.
  const realFetch = window.fetch;
  const shieldedFetch = function (input, init) {
    const url = typeof input === 'string' ? input : (input && input.url) || '';
    const result = Reflect.apply(realFetch, this, arguments);
    if (!AD_URL.test(url) || isTV) return result;
    return result.then(response => {
      if (!response || !response.ok || premium()) return response;
      return response.clone().text().then(text => {
        const cleaned = cleanText(text, url);
        if (cleaned === text) return response;
        const copy = new Response(cleaned, { status: response.status, statusText: response.statusText, headers: response.headers });
        try { Object.defineProperty(copy, 'url', { value: response.url }); } catch (e) {}
        return copy;
      }).catch(() => response);
    });
  };
  window.fetch = shieldedFetch;

  const xhrURL = new WeakMap();
  const XHR = XMLHttpRequest.prototype;
  const realOpen = XHR.open;
  XHR.open = function (method, url) { xhrURL.set(this, String(url || '')); return Reflect.apply(realOpen, this, arguments); };
  for (const key of ['responseText', 'response']) {
    const desc = Object.getOwnPropertyDescriptor(XHR, key);
    if (!desc || !desc.get) continue;
    Object.defineProperty(XHR, key, {
      configurable: true,
      get() {
        const value = desc.get.call(this);
        const url = xhrURL.get(this) || '';
        if (typeof value !== 'string' || this.readyState !== 4 || !AD_URL.test(url) || premium()) return value;
        return cleanText(value, url);
      },
    });
  }

  // 2. Asking for the video without ads woven in: each request for a video is marked as coming from
  //    a channel page (or an embed), where YouTube serves it differently. If a mark stops a video
  //    playing, the next is tried, then one more, then none.
  //
  //    Each mark is tried at most once. Recovering uses `location.assign`, which always works in
  //    WebKit (the previous `player.loadVideoById` call only worked in Chromium: in WebKit the
  //    method is not on the same element at the moment the script sees it). When every mark has
  //    failed the user is left on YouTube's own error screen rather than stuck mid-stall.
  //
  //    Only the FIRST player request is marked. Heavily-marked responses (`#reloadxhr` in the
  //    referer, `reloadxhr` in `videostatsPlaybackUrl`) are skipped so a heartbeat or seek doesn't
  //    re-add the mark and trip the server's "this was already reloaded, treat as suspicious" path.
  //    What's been tried is remembered across reloads (this tab's sessionStorage, for 30 minutes):
  //    a reload starts this script afresh, and when it forgot, a mark that failed was tried again,
  //    failed again and reloaded again, for ever. Reloads are also capped: one per video, three in
  //    ten minutes. After that the marks are dropped and the video plays as YouTube sends it
  //    (youtube-ads.js still skips any ad).
  const ALL_MARKS = isEmbed ? ['channel', 'eafg'] : ['channel', 'oaeb', 'eafg'];
  const STATE_KEY = '__ufolioShield';
  function loadState() {
    try {
      const s = realParse(sessionStorage.getItem(STATE_KEY) || 'null');
      if (s && Date.now() - s.t < 30 * 60_000 && Array.isArray(s.marks) && Array.isArray(s.reloads)) return s;
    } catch (e) {}
    return { t: Date.now(), marks: ALL_MARKS.slice(), reloads: [] };
  }
  const state = loadState();
  function saveState() {
    try { sessionStorage.setItem(STATE_KEY, realStringify({ t: state.t, marks, reloads: state.reloads })); } catch (e) {}
  }
  let marks = state.marks.filter(m => ALL_MARKS.includes(m));
  function dropMark() { marks = marks.slice(1); saveState(); }
  let stalled = false;
  function isAlreadyMarked(ua) {
    return typeof ua === 'string' && /; (channel|oaeb|eafg|yaf4)\b/.test(ua);
  }
  function marked(ua) {
    if (!marks.length || typeof ua !== 'string') return ua;
    const base = ua.replace(/; (channel|oaeb|eafg|yaf4)\b/g, '');
    const head = base.match(/Mozilla\/5\.0 \([^)]+/);
    return head ? base.replace(head[0], head[0] + '; ' + marks[0]) : base;
  }
  JSON.stringify = new Proxy(realStringify, {
    apply(target, self, args) {
      const v = args[0];
      if (v && typeof v === 'object' && !isTV && v.context && v.context.client && !premium()) {
        try {
          const client = v.context.client;
          // Only mark when we have a mark to try AND the request is not already a reload/heartbeat
          // (those already carry `#reloadxhr` somewhere; adding our mark on top stops playback).
          if (v.createCommentParams) {
            if (!isAlreadyMarked(client.userAgent)) client.userAgent = marked(client.userAgent);
          } else if ((v.attestationRequest || v.serializedThirdPartyEmbedConfig ||
                      v.context.thirdParty?.embeddedPlayerContext) && marks.length) {
            client.userAgent = marked(client.userAgent);
            const mark = marks[0];
            if (mark === 'channel' && (client.clientName === 'WEB' || client.clientName === 'WEB_EMBEDDED_PLAYER')) client.clientScreen = 'CHANNEL';
            if (mark === 'oaeb' && v.attestationRequest) v.params = 'oAEBogYBLg';
            if (mark === 'eafg') v.params = 'eAFgAQ';
            const pc = v.playbackContext && v.playbackContext.contentPlaybackContext;
            // Only touch referer on the FIRST mark — once #reloadxhr is in it, leave it alone so the
            // server doesn't see a reload-reload and reject the response.
            if (pc && !String(pc.referer || '').endsWith('#reloadxhr')) {
              pc.referer = String(pc.referer || '').replace(/(?:#reloadxhr)?$/, '#reloadxhr');
            }
          }
        } catch (e) {}
      }
      return Reflect.apply(target, self, args);
    },
  });

  // Watching the player: a mark that left the video unplayable, or stuck with nothing loaded, is
  // dropped and the video reloaded at the same moment; an ad that still came woven in is jumped past.
  function playerState() {
    const player = document.getElementById('movie_player');
    return {
      player, response: player?.getPlayerResponse?.(), stats: player?.getStatsForNerds?.(),
      progress: player?.getProgressState?.(), buffering: player?.getPlayerStateObject?.()?.isBuffering,
    };
  }
  // Nothing loaded and buffering. Every video looks like this for its first moment, so it only
  // counts as stuck once it has stayed that way for 8 seconds without any playback progress.
  const looksStuck = (buffering, stats) => buffering && stats?.buffer_health_seconds === '0.00 s' && stats?.resolution === '0x0' && marks.length > 0;
  let stuckSince = 0;
  let stuckVideo = '';
  function stuckLong(buffering, stats, progress) {
    const vid = new URLSearchParams(location.search).get('v') || '';
    if (!looksStuck(buffering, stats) || (progress && progress.current > 0.5) || vid !== stuckVideo) {
      stuckSince = looksStuck(buffering, stats) ? Date.now() : 0;
      stuckVideo = vid;
      return false;
    }
    return stuckSince > 0 && Date.now() - stuckSince > 8_000;
  }
  function noteTrouble() {
    const { player, response, stats, buffering, progress } = playerState();
    if (!stalled && player && stuckLong(buffering, stats, progress)) {
      if (response?.playbackTracking?.videostatsPlaybackUrl?.baseUrl?.includes?.('reloadxhr')) dropMark();
      stalled = true;
    }
  }
  function safeReload() {
    const vid = new URLSearchParams(location.search).get('v') || location.pathname;
    const now = Date.now();
    state.reloads = state.reloads.filter(r => r && now - r.t < 10 * 60_000);
    // Already reloaded for this video, or too often lately: stop marking and leave the page alone.
    if (state.reloads.some(r => r.v === vid) || state.reloads.length >= 3) {
      marks = [];
      saveState();
      return;
    }
    state.reloads.push({ v: vid, t: now });
    saveState();
    try {
      const u = new URL(location.href);
      u.hash = '';
      location.assign(u.toString());
    } catch (e) {
      location.reload();
    }
  }
  function check() {
    if (premium() || isTV) return;
    // A stall is noted here, on the player's own state. (uBlock also hooks Map.prototype.has and
    // Array.prototype.push for YouTube's trouble signals; in WebKit that broke YouTube's page: the
    // related videos stopped loading and links stopped working.)
    noteTrouble();
    const { player, response, stats, progress, buffering } = playerState();
    if (!player || !(href().includes('/watch?') || href().includes('/embed/'))) return;
    if (!((progress && progress.duration > 0 && (progress.loaded < progress.duration || progress.duration - progress.current > 1)) || response?.videoDetails?.isLive)) return;
    if (stats && !String(stats.debug_info || '').startsWith('SSAP, AD')) {
      const params = new URLSearchParams(location.search);
      const id = response?.videoDetails?.videoId;
      const start = response?.playerConfig?.playbackStartConfig?.startSeconds || parseInt(params.get('t'), 10) || 0;
      const screen = response?.playabilityStatus?.errorScreen;
      const why = realStringify(screen?.playerErrorMessageRenderer?.subreason?.runs ||
        screen?.playerInterstitialRenderer?.content?.interstitialViewModel?.description?.commandRuns) || '';
      if (response?.playabilityStatus?.status === 'UNPLAYABLE' && !screen?.playerErrorMessageRenderer?.playerCaptchaViewModel &&
          why.includes('WEB_PAGE_TYPE_UNKNOWN') && why.includes('https://support.google.com/youtube/answer/3037019')) {
        dropMark(); stalled = false;
        // WebKit-safe recovery: reload the page with the mark dropped. `player.loadVideoById`
        // exists here, but WebKit exposes it on a different element than Chromium; in this
        // WebView the call silently no-ops and the user stays stuck.
        safeReload();
      } else if (marks.length === 0) {
        stalled = false;
      } else if (stalled && stuckLong(buffering, stats, progress)) {
        stalled = false;
        dropMark();
        safeReload();
      }
      return;
    }
    // An ad woven into the video itself: straight to its end.
    if (stats && progress && progress.duration > 0) player.seekTo?.(progress.duration);
  }
  document.addEventListener('DOMContentLoaded', () => {
    check();
    let queued = false;
    new MutationObserver(() => {
      if (queued) return;
      queued = true;
      requestAnimationFrame(() => { queued = false; check(); });
    }).observe(document, { childList: true, subtree: true });
  });
  // 3. YouTube's "abnormality" response (what stops the video when it thinks ads are blocked) does nothing.
  //
  //    The old version matched by `Function.prototype.toString` substring on EVERY `then`, which
  //    in WebKit swallowed unrelated promises whose minified code happened to contain
  //    `onAbnormalityDetected` somewhere in a larger string — that was the cause of "related
  //    videos stopped loading and links stopped working". Match only on the same line, and only
  //    on the call site we know about (YouTube's poly for `S.poly.onAbnormalityDetected`).
  const realThen = Promise.prototype.then;
  const seen = new WeakSet();
  Promise.prototype.then = new Proxy(realThen, {
    apply(target, self, args) {
      if (typeof args[0] === 'function') {
        const src = Function.prototype.toString.call(args[0]);
        // Tight match: function-source literally starts with the abnormality handler, OR is the
        // `function (e) { return this.onAbnormalityDetected(e) }` shim. Not just substring.
        if (/^\s*(?:function\s*\(\s*\)\s*\{\s*)?(?:this\.)?onAbnormalityDetected\b/.test(src) ||
            /^\s*function\s*\(\s*\w+\s*\)\s*\{\s*return\s+this\.onAbnormalityDetected\b/.test(src)) {
          if (!seen.has(args[0])) {
            seen.add(args[0]);
            args[0] = function () {};
          }
        }
      }
      return Reflect.apply(target, self, args);
    },
  });

  // 4. The 17-second wait YouTube adds when it suspects an ad blocker passes almost at once.
  //
  //    The check is now time-boxed: YouTube uses 17000ms timers for other things too, and the
  //    old proxy would shorten those too (e.g. the 17s wait before "Sign in to confirm you're
  //    not a bot"). Only the immediate post-page-load countdown needs shortening; once 90s have
  //    passed we leave later timers alone.
  const realSetTimeout = window.setTimeout;
  const loadStarted = Date.now();
  window.setTimeout = new Proxy(realSetTimeout, {
    apply(target, self, args) {
      if (args[1] === 17000 && typeof args[0] === 'function' &&
          Function.prototype.toString.call(args[0]).includes('[native code]') &&
          Date.now() - loadStarted < 90_000) {
        args[1] = 17;
      }
      return Reflect.apply(target, self, args);
    },
  });

  // 5. No way round it: a fresh frame's own fetch (an untouched copy) is swapped for the shielded one.
  for (const method of ['appendChild', 'insertBefore']) {
    const real = Node.prototype[method];
    Node.prototype[method] = new Proxy(real, {
      apply(target, self, args) {
        const result = Reflect.apply(target, self, args);
        const node = args[0];
        if (node && node.tagName === 'IFRAME') {
          try {
            const w = node.contentWindow;
            if (w) { w.fetch = shieldedFetch; w.JSON.stringify = JSON.stringify; w.JSON.parse = JSON.parse; }
          } catch (e) {}
        }
        return result;
      },
    });
  }
})();
