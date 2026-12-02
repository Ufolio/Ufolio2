#!/usr/bin/env python3
"""YouTube test run: plays real YouTube videos in WebKit (the engine Ufolio uses) with the YouTube
scripts in rules/, Force Field's built-in block lists and the codec script, exactly as Ufolio adds
them, and checks that every video starts.

    python3 tests/youtube/run.py              # test the rules in this checkout
    python3 tests/youtube/run.py --publish    # ...and, if every video starts, publish them

Each video is first played with nothing added (the baseline). A video YouTube won't play there
(a bot check, region block, outage) is skipped, not failed. With Ufolio's scripts, a video fails if
it hasn't started within 60 seconds, or if the page loaded more than three times (a reload loop).
If every video was skipped, nothing could be checked and the run fails, so nothing is published.

Publishing pushes this commit to the rules-live branch: the only place Ufolio downloads its YouTube
scripts and Force Field rules pack from.
"""
import json
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
HERE = os.path.join(ROOT, "tests", "youtube")
WORK = tempfile.mkdtemp(prefix="ufolio-yt-")
LIMIT = 60          # seconds a video has to start
MAX_LOADS = 3       # YouTube's own reload (1) + the shield's one untouched reload (1) + slack


def build_rig():
    out = os.path.join(WORK, "rig")
    subprocess.run(["swiftc", "-O", "-target", f"{os.uname().machine}-apple-macos15.4",
                    os.path.join(HERE, "rig.swift"), "-o", out], check=True)
    return out


def codec_script():
    """VideoCodecs.swift's page script, hiding VP9 and AV1 as on Macs without hardware for them."""
    src = open(os.path.join(ROOT, "Sources", "VideoCodecs.swift")).read()
    body = re.search(r'let source = """\n(.*?)\n        """', src, re.S).group(1)
    body = body.replace("\\(pattern)", "vp9|vp09|av01").replace("\\\\", "\\")
    path = os.path.join(WORK, "codecs.js")
    open(path, "w").write("\n".join(l[8:] if l.startswith("        ") else l for l in body.split("\n")))
    return path


def block_rules():
    """Force Field's built-in ad and tracker domains and ad hiding, plus the rules pack's own."""
    src = open(os.path.join(ROOT, "Sources", "ContentBlocker.swift")).read()

    def lst(name):
        m = re.search(r"static let " + name + r" = \[(.*?)\n    \]", src, re.S)
        return re.findall(r'"([^"]+)"', m.group(1))

    def dom(d):
        return "^[^:]+://+([^:/]+\\.)?" + d.replace(".", "\\.") + "[/:]"

    pack = json.load(open(os.path.join(ROOT, "rules", "forcefield.json")))
    domains = lst("adDomains") + lst("trackerDomains") + pack.get("blockDomains", [])
    rules = [{"trigger": {"url-filter": dom(d), "load-type": ["third-party"]}, "action": {"type": "block"}} for d in domains]
    selectors = lst("adSelectors") + pack.get("hideSelectors", [])
    rules.append({"trigger": {"url-filter": ".*"}, "action": {"type": "css-display-none", "selector": ", ".join(selectors)}})
    path = os.path.join(WORK, "rules.json")
    json.dump(rules, open(path, "w"))
    return path, pack.get("switches", {})


def play(rig, url, extra):
    """Plays one video; returns (seconds until it started or None, page loads, ad seconds)."""
    try:
        out = subprocess.run([rig, url, "--seconds", str(LIMIT + 5)] + extra,
                             capture_output=True, text=True, timeout=LIMIT + 60).stdout
    except subprocess.TimeoutExpired as e:
        # A hung page counts as a video that never started (it used to stop the whole run).
        out = e.stdout.decode() if isinstance(e.stdout, bytes) else (e.stdout or "")
    started, loads, ads = None, 0, 0
    for line in out.splitlines():
        if line.startswith("NAV "):
            loads += 1
        elif line.startswith("P {"):
            try:
                d = json.loads(line[2:])
            except ValueError:
                continue
            if "t" not in d:
                continue
            if d.get("adShowing"):
                ads += 1
            elif started is None and d.get("state") == 1 and (d.get("time") or 0) > 0.2:
                started = d["t"]
    return started, loads, ads


def main():
    rig = build_rig()
    codecs = codec_script()
    rules, switches = block_rules()
    extra = ["--codecs", codecs, "--rules", rules]
    if switches.get("youtubeShield", True):
        extra += ["--shield", os.path.join(ROOT, "rules", "youtube-shield.js")]
    if switches.get("youtubeAds", True):
        extra += ["--ads", os.path.join(ROOT, "rules", "youtube-ads.js")]

    videos = [l.strip() for l in open(os.path.join(HERE, "videos.txt")) if l.strip() and not l.startswith("#")]
    checked, failures = 0, []
    for url in videos:
        base, _, base_ads = play(rig, url, [])
        if base is None:
            print(f"SKIP {url}: YouTube didn't play it even with nothing added")
            continue
        started, loads, ads = play(rig, url, extra)
        checked += 1
        verdict = "PASS"
        if started is None:
            verdict = "FAIL"
            failures.append(f"{url} never started within {LIMIT} s")
        elif loads > MAX_LOADS:
            verdict = "FAIL"
            failures.append(f"{url} loaded {loads} times (a reload loop)")
        print(f"{verdict} {url}: started at {started} s (baseline {base} s), ad on screen {ads} s "
              f"(baseline {base_ads} s), page loads {loads}")

    if failures:
        print("\nNot published. Videos must always start:\n  " + "\n  ".join(failures))
        return 1
    if checked == 0:
        print("\nNot published: YouTube wouldn't play any test video here, so nothing could be checked.\n"
              "Run this on a Mac on a home network: python3 tests/youtube/run.py --publish")
        return 1
    print(f"\nAll {checked} videos started.")
    if "--publish" in sys.argv:
        subprocess.run(["git", "-C", ROOT, "push", "origin", "HEAD:refs/heads/rules-live", "--force"], check=True)
        print("Published to rules-live: Ufolio picks it up within 4 hours.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
