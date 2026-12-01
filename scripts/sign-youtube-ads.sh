#!/bin/bash
# Signs a YouTube script in rules/ so installed copies of Ufolio will use it (they refuse it otherwise).
# Bump the "Version:" number on its first line first: Ufolio only takes a newer copy.
#   ./scripts/sign-youtube-ads.sh                 → rules/youtube-ads.js.sig
#   ./scripts/sign-youtube-ads.sh youtube-shield  → rules/youtube-shield.js.sig
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="${1:-youtube-ads}"
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
printf 'ufolio-%s\n' "$NAME" > "$TMP"
cat "rules/$NAME.js" >> "$TMP"
HUSH_UPDATE_KEY="$(cat ~/.hush-update-signing-key)" swift scripts/sign-update.swift "$TMP" > "rules/$NAME.js.sig"
echo "Signed rules/$NAME.js (version $(grep -o 'Version: [0-9]*' "rules/$NAME.js" | head -1 | cut -d' ' -f2))"
