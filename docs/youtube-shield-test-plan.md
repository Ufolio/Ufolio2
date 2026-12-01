# YouTube shield test plan (rules/youtube-shield.js, 2026113001)

This is the manual test plan for the script change that should make YouTube
playback more reliable in WebKit without weakening ad blocking. The script is
shipped via the auto-update mechanism in `Sources/YouTubeAds.swift`, so to use
the patched version locally you have two choices:

1. **Easy (recommended):** create the file
   `~/Library/Application Support/Ufolio/youtube-shield.js` on your Mac and
   drop the new script there. `YouTubeAds.startUpdates` only overrides the
   file on disk when an update has a higher version stamp than what's already
   on disk, so bumping the `// Version:` line in the file ensures yours wins
   until next release.
2. **Build a test build**: set `UFOLIO_TESTS=1` per the README and use the
   in-app dev chooser.

**Ad blocking must be on in Settings → Privacy → Force Field** for any of this
to be meaningful.

## Each step records PASS / FAIL with one line

### 1. Direct video plays
- Open https://www.youtube.com/watch?v=dQw4w9WgXcQ
- Expected: page loads, spinner disappears in <5 s, video plays straight
  through. If an ad appears, it is muted/speed-16x'd and ends in ~1 s; the real
  video comes on immediately.
- PASS if any video, in <8 s, reaches a non-zero `currentTime`.
- FAIL symptom: spinner stays, then "Something went wrong. Tap to retry."

### 2. Switching between videos doesn't reset the player stack
- From the page above, click the first related video.
- Click a second one. Click back to the first with browser back.
- Expected: each transition keeps playing; no "Video unavailable" appears.
- The bug this tests is the re-mark-storm. Old code added `#reloadxhr` on every
  link navigation; new code only on the first request.

### 3. Long video edge case (seek past 30 min in)
- Open https://www.youtube.com/watch?v=jNQXAC9IVRw
- Click into the video, scrub to the 50% mark.
- Expected: progress resumes within 3 s.

### 4. Live stream
- Open https://www.youtube.com/watch?v=jfKfPfyJRdk (or any live stream that's
  currently live).
- Expected: video streams, controls work, latency steady.

### 5. Embed page
- Open https://www.youtube.com/embed/dQw4w9WgXcQ
- Expected: a shorter player loads and plays. No console error storm.

### 6. YouTube TV
- Open https://www.youtube.com/tv (will probably redirect to the web version;
  if not, the app's own check returns early on isTV, so the script is a
  no-op here.)
- Expected: normal YouTube TV UI, no broken controls.

### 7. Console check
- Open Web Inspector (⌥⌘I) on any of the above.
- Expected: no recurring "TypeError" / "Promise.prototype.then" / "JSON" errors
  in console.
- FAIL symptom: spam from the `Promise.prototype.then` proxy matching
  unrelated callbacks — this is exactly the regression that bit you before.

### 8. Forced reload recovery
- Open any /watch URL.
- Force the script into the stall path: in DevTools,
  `document.getElementById('movie_player').classList.add('ad-showing')` then
  watch what the script does in the next 1.5 s.
- Expected: at most ONE reload. The player comes back with the mark dropped.
- FAIL symptom: 5+ reloads in <10 s. Means backoff not gating.

## Out of scope for this test

- New regions / signed-in Premium behavior (premium() short-circuits to
  bypass).
- Picture-in-Picture — that has its own module (AutoPiP).
- Hardware decoding — that's `VideoCodecs.swift`, unrelated.
