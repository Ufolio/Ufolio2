#!/bin/bash
# Signs Force Field's rules pack (rules/forcefield.json) so installed copies of Ufolio will use it
# (they refuse it otherwise). Raise its "version" first: Ufolio only takes a newer pack.
# Then push to main; the YouTube test run publishes it to the rules-live branch if it passes.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -I -c 'import json,sys; json.load(open("rules/forcefield.json"))' || { echo "rules/forcefield.json isn't valid JSON"; exit 1; }
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
printf 'ufolio-forcefield\n' > "$TMP"
cat rules/forcefield.json >> "$TMP"
HUSH_UPDATE_KEY="$(cat ~/.hush-update-signing-key)" swift scripts/sign-update.swift "$TMP" > rules/forcefield.json.sig
echo "Signed rules/forcefield.json (version $(python3 -I -c 'import json; print(json.load(open("rules/forcefield.json"))["version"])'))"
