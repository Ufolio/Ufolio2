"""Builds the installer disk image with dmgbuild, with a background the latest Finder shows.

dmgbuild writes the window's picture the way Finder always kept it, and Macs before macOS 26
still show that. The macOS 26 Finder ignores it (the installer opened as a plain white box): it
keeps its own newer bookmark to the picture. So the image gets both: dmgbuild's, and the one
Finder itself wrote for this same picture, saved in scripts/dmg-finder-bookmark.json.

  python3 scripts/make-dmg.py <settings.py> <volume name> <out.dmg> app=<path> background=<path>
  python3 scripts/make-dmg.py --capture <settings.py> <volume name> app=<path> background=<path>

--capture (on a Mac with macOS 26, after the picture or volume name changes): builds an image,
has Finder set its background, and saves the bookmark Finder writes. The picture lives in
.background/background.tiff and the bookmark names the volume, so both must stay as they are.
"""
import base64
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

import dmgbuild.core as core
import ds_store.store as dsstore

HERE = os.path.dirname(os.path.abspath(__file__))
SAVED = os.path.join(HERE, "dmg-finder-bookmark.json")
CODES = ("pBB0", "pBBk")   # Finder's own entries for the picture

# The macOS 26 Finder's bookmark is a newer kind than ds_store can read: kept as plain bytes.
dsstore.codecs.pop(b"pBBk", None)


def moved(path):
    """<disk>/.background.tiff → <disk>/.background/background.tiff (anything else unchanged),
    where Finder keeps a window's picture."""
    folder, name = os.path.split(str(path))
    if name.startswith(".background."):
        return os.path.join(folder, ".background", "background" + name[len(".background"):])
    return path


_copyfile = shutil.copyfile


def copyfile(src, dst, *args, **kwargs):
    target = moved(dst)
    if target != dst:
        os.makedirs(os.path.dirname(target), exist_ok=True)
    return _copyfile(src, target, *args, **kwargs)


class Alias(core.Alias):
    @classmethod
    def for_file(cls, path):
        return super().for_file(moved(path))


shutil.copyfile = copyfile
core.Alias = Alias
# dmgbuild's own bookmark is left out: Finder's replaces it.
core.Bookmark = type("NoBookmark", (), {"for_file": staticmethod(lambda path: None)})


def run(*args):
    subprocess.run(args, check=True, stdout=subprocess.DEVNULL)


def attach(image):
    """Mounts a read-write image without opening a window; returns where."""
    out = subprocess.run(["hdiutil", "attach", image, "-nobrowse", "-noautoopen", "-plist"],
                         check=True, capture_output=True).stdout
    import plistlib
    return next(e["mount-point"] for e in plistlib.loads(out)["system-entities"] if "mount-point" in e)


def editable(dmg, work):
    rw = os.path.join(work, "rw.dmg")
    run("hdiutil", "convert", dmg, "-format", "UDRW", "-o", rw)
    return rw


def build(settings, volume, out, defines):
    with tempfile.TemporaryDirectory() as work:
        plain = os.path.join(work, "plain.dmg")
        core.build_dmg(plain, volume, settings_file=settings, defines=defines, lookForHiDPI=False)
        if not os.path.exists(SAVED):
            print("  (no saved Finder bookmark: the background shows only before macOS 26)")
            shutil.move(plain, out)
            return
        saved = json.load(open(SAVED))
        if saved.get("volume") != volume:
            sys.exit(f"dmg-finder-bookmark.json is for the volume “{saved.get('volume')}”, not “{volume}”: run --capture again")
        rw = editable(plain, work)
        mount = attach(rw)
        try:
            with dsstore.DSStore.open(os.path.join(mount, ".DS_Store"), "r+") as store:
                for code in CODES:
                    store["."][code] = ("blob", base64.b64decode(saved[code]))
        finally:
            run("hdiutil", "detach", mount, "-quiet")
        if os.path.exists(out):
            os.remove(out)
        run("hdiutil", "convert", rw, "-format", "UDZO", "-imagekey", "zlib-level=9", "-o", out)


def scrubbed(bookmark, work):
    """Finder's bookmark also notes where the image was made: this Mac's data volume and a
    temporary folder. Those are blanked (same lengths, so the bookmark stays whole); Finder
    finds the picture on the volume without them."""
    import plistlib
    info = plistlib.loads(subprocess.run(["diskutil", "info", "-plist", "/System/Volumes/Data"],
                                         capture_output=True).stdout or plistlib.dumps({}))
    secrets = [info.get("VolumeUUID", "")]
    secrets += [part for part in os.path.realpath(work).split("/") if len(part) > 6 and part not in ("private", "folders")]
    for secret in filter(None, secrets):
        raw = secret.encode()
        blank = b"00000000-0000-0000-0000-000000000000" if len(raw) == 36 and raw.count(b"-") == 4 else b"x" * len(raw)
        bookmark = bookmark.replace(raw, blank)
    return bookmark


def capture(settings, volume, defines):
    with tempfile.TemporaryDirectory() as work:
        plain = os.path.join(work, "plain.dmg")
        core.build_dmg(plain, volume, settings_file=settings, defines=defines, lookForHiDPI=False)
        rw = editable(plain, work)
        mount = attach(rw)
        try:
            # Finder sets the picture itself (it only writes its bookmark for a window it opened).
            script = f'''
            tell application "Finder"
              set d to disk "{os.path.basename(mount)}"
              open d
              delay 1
              set background picture of icon view options of container window of d to file ".background:background.tiff" of d
              delay 1
              update d without registering applications
              delay 2
              close container window of d
            end tell'''
            run("osascript", "-e", script)
            store_path = os.path.join(mount, ".DS_Store")
            found = {}
            for _ in range(30):   # Finder saves it a moment later
                time.sleep(1)
                with dsstore.DSStore.open(store_path, "r") as store:
                    found = {e.code.decode(): bytes(e.value) for e in store if e.filename == "." and e.code.decode() in CODES}
                if len(found) == len(CODES):
                    break
            if len(found) != len(CODES):
                sys.exit("Finder didn't save a bookmark for the background")
        finally:
            run("hdiutil", "detach", mount, "-quiet")
        found["pBBk"] = scrubbed(found["pBBk"], work)
    saved = {"volume": volume, **{code: base64.b64encode(found[code]).decode() for code in CODES}}
    with open(SAVED, "w") as f:
        json.dump(saved, f, indent=1)
        f.write("\n")
    print(f"Saved Finder's bookmark to {SAVED}")


if __name__ == "__main__":
    args = sys.argv[1:]
    if args and args[0] == "--capture":
        settings, volume, *pairs = args[1:]
        capture(settings, volume, dict(pair.split("=", 1) for pair in pairs))
    else:
        settings, volume, out, *pairs = args
        build(settings, volume, out, dict(pair.split("=", 1) for pair in pairs))
