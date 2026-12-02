#!/usr/bin/env python3
"""Publishes the start page wallpapers in wallpapers/ to every copy of Ufolio, without a release.

    1. Put the pictures in wallpapers/ (JPG or PNG, ideally 5120 x 2880 or larger, under 25 MB).
    2. Optionally give them titles and credits in wallpapers/titles.json:
         {"tripods.jpg": {"title": "The Tripods", "credit": "Artwork by …"}}
    3. Run: python3 scripts/publish-wallpapers.py
    4. Commit and push to main. GitHub checks the signature and publishes it (rules-live), and
       Ufolio picks the wallpapers up within 4 hours.

The script makes each thumbnail (wallpapers/thumbs/), works out every file's SHA-256, writes
rules/wallpapers.json with a newer version, and signs it with ~/.hush-update-signing-key. Ufolio
only shows a picture whose fingerprint matches the signed list.
"""
import datetime
import hashlib
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FOLDER = os.path.join(ROOT, "wallpapers")
THUMBS = os.path.join(FOLDER, "thumbs")
MANIFEST = os.path.join(ROOT, "rules", "wallpapers.json")


def sha(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def main():
    os.makedirs(THUMBS, exist_ok=True)
    titles = {}
    titles_file = os.path.join(FOLDER, "titles.json")
    if os.path.exists(titles_file):
        titles = json.load(open(titles_file))
    pictures = sorted(f for f in os.listdir(FOLDER)
                      if f.lower().endswith((".jpg", ".jpeg", ".png")) and os.path.isfile(os.path.join(FOLDER, f)))
    if not pictures:
        sys.exit("No pictures in wallpapers/.")
    entries = []
    for name in pictures:
        path = os.path.join(FOLDER, name)
        if os.path.getsize(path) >= 25_000_000:
            sys.exit(f"{name} is over 25 MB: Ufolio won't download it. Save it smaller.")
        thumb_name = os.path.splitext(name)[0] + ".jpg"
        thumb = os.path.join(THUMBS, thumb_name)
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "80", "-Z", "480", path, "--out", thumb],
                       check=True, capture_output=True)
        info = titles.get(name, {})
        stem = os.path.splitext(name)[0]
        entries.append({
            "id": stem,
            "title": info.get("title") or stem.replace("-", " ").replace("_", " ").title(),
            "credit": info.get("credit"),
            "file": f"wallpapers/{name}",
            "sha256": sha(path),
            "thumb": f"wallpapers/thumbs/{thumb_name}",
            "thumbSHA256": sha(thumb),
        })
    old = json.load(open(MANIFEST)).get("version", 0) if os.path.exists(MANIFEST) else 0
    today = int(datetime.date.today().strftime("%Y%m%d")) * 100
    version = max(old + 1, today + 1)
    with open(MANIFEST, "w") as f:
        json.dump({"version": version, "wallpapers": entries}, f, indent=2)
        f.write("\n")
    # Signed exactly as Ufolio checks it: "ufolio-wallpapers\n" + the file.
    key = open(os.path.expanduser("~/.hush-update-signing-key")).read().strip()
    with tempfile.NamedTemporaryFile(delete=False) as tmp:
        tmp.write(b"ufolio-wallpapers\n" + open(MANIFEST, "rb").read())
    try:
        sig = subprocess.run(["swift", os.path.join(ROOT, "scripts", "sign-update.swift"), tmp.name],
                             check=True, capture_output=True, text=True, env={**os.environ, "HUSH_UPDATE_KEY": key}).stdout
    finally:
        os.unlink(tmp.name)
    open(MANIFEST + ".sig", "w").write(sig)
    print(f"Signed rules/wallpapers.json (version {version}, {len(entries)} wallpapers). Commit and push to publish.")


if __name__ == "__main__":
    main()
