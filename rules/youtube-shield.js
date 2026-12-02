// Ufolio: YouTube shield. Version: 2026120301
// Runs inside YouTube's own page (youtube.com only), before YouTube's code, so YouTube's player never
// learns an ad was planned. Ported from uBlock Origin's YouTube filters (uAssets, GPL-3.0), the same
// rules Brave's blocker runs. Updated and signed like youtube-ads.js; Ufolio refuses an unsigned copy.
// Ufolio's other YouTube script (youtube-ads.js) still skips any ad that gets through, and hides ad boxes.
(() => {
  'use strict';
  if (window.__ufolioShield) return;
  window.__ufolioShield = true;
  // Switched off for this tab by the watchdog below (a video didn't start): YouTube untouched.
  try {
    const off = JSON.parse(sessionStorage.getItem('__ufolioShieldOff') || 'null');
    if (off && Date.now() < off.until) return;
  } catch (e) {}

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
  // One pass over the text (it was four: YouTube parses megabytes of JSON, much of it ad-free).
  const AD_KEYS = /"(?:adPlacements|adSlots|playerAds|isAd)"/;
  const mayHaveAds = text => typeof text === 'string' && AD_KEYS.test(text);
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

  // 2. The watchdog: a video must always start. (Version 2026120202.)
  //
  //    Measured in WebKit (December 2026): when an ad is taken out, YouTube's server sometimes holds
  //    the video back for about the ad's length (up to ~17 s) before it plays. That wait always
  //    ends by itself, so it is left alone: nothing here reloads the page during it. (Earlier
  //    versions did, which restarted the wait, for ever.)
  //
  //    But a video must never stay stuck. If one hasn’t started 25 seconds after it should have
  //    (no ad showing, not paused, still at the start; Shorts too), the shield and the ad skipper switch off
  //    for this tab for 30 minutes and the page is reloaded once, untouched by Ufolio. Being
  //    switched off, nothing can reload it again: the worst case is an ad, never a stuck video.
  //
  //    Removed in this version, as measured: marking video requests as coming from a channel page
  //    (it made the wait longer in WebKit, never shorter), every other reload, and jumping
  //    "woven-in" ads to their end (a stale status could jump the real video to its end).
  const OFF_KEY = '__ufolioShieldOff';
  const STUCK_AFTER = 25_000;
  let watched = '', since = 0, started = false, gaveUp = false;
  function watch() {
    if (gaveUp || isTV || premium()) return;
    // Videos (/watch) and Shorts (/shorts/<id>), whose player is a different element.
    const shorts = location.pathname.startsWith('/shorts/');
    const player = shorts ? document.querySelector('#shorts-player') : document.getElementById('movie_player');
    const video = player && player.querySelector('video');
    const id = shorts ? location.pathname.split('/')[2] || ''
      : location.pathname === '/watch' ? new URLSearchParams(location.search).get('v') || '' : '';
    if (!player || !video || !id) { watched = ''; return; }
    if (id !== watched) { watched = id; since = Date.now(); started = false; return; }
    if (started) return;
    if (video.currentTime > 0.5 && !player.classList.contains('ad-showing')) { started = true; return; }
    // An ad playing, or a video waiting for a click (autoplay off, or paused): not stuck. The clock
    // starts again from when that ends.
    if (player.classList.contains('ad-showing') || video.paused) { since = Date.now(); return; }
    if (Date.now() - since < STUCK_AFTER) return;
    gaveUp = true;
    try { sessionStorage.setItem(OFF_KEY, realStringify({ until: Date.now() + 30 * 60_000 })); } catch (e) { return; }
    location.reload();
  }
  setInterval(watch, 1000);
  // 3. YouTube's "abnormality" response (what stops the video when it thinks ads are blocked) does nothing.
  //
  //    The old version matched by `Function.prototype.toString` substring on EVERY `then`, which
  //    in WebKit swallowed unrelated promises whose minified code happened to contain
  //    `onAbnormalityDetected` somewhere in a larger string — that was the cause of "related
  //    videos stopped loading and links stopped working". Match only on the same line, and only
  //    on the call site we know about (YouTube's poly for `S.poly.onAbnormalityDetected`).
  const realThen = Promise.prototype.then;
  //    Each callback is looked at once and the answer remembered: it used to be turned into text
  //    on every call (slow on older Macs, YouTube makes thousands), and a handler it had disarmed
  //    once was let through every time after that.
  const verdict = new WeakMap();
  const isAbnormalityHandler = fn => {
    let known = verdict.get(fn);
    if (known === undefined) {
      const src = Function.prototype.toString.call(fn);
      known = /^\s*(?:function\s*\(\s*\)\s*\{\s*)?(?:this\.)?onAbnormalityDetected\b/.test(src) ||
              /^\s*function\s*\(\s*\w+\s*\)\s*\{\s*return\s+this\.onAbnormalityDetected\b/.test(src);
      verdict.set(fn, known);
    }
    return known;
  };
  const noop = function () {};
  Promise.prototype.then = new Proxy(realThen, {
    apply(target, self, args) {
      if (typeof args[0] === 'function' && isAbnormalityHandler(args[0])) args[0] = noop;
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
