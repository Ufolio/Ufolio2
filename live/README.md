# Live pack

`live.json` changes Ufolio's wording and switches features on or off **without a new version**.
Push a change to `main` and GitHub checks it, signs it and publishes it; copies of Ufolio pick it up
within about 4 hours (or a couple of minutes after they next open).

1. Raise `"version"` by one (Ufolio only takes a newer pack).
2. Edit:
   - `text`: wording by key. `{site}`-style names are filled in by Ufolio and must match the built-in
     wording's names exactly, or Ufolio keeps its own wording.
   - `switches`: `false` turns a feature off everywhere; remove it (or `true`) to turn it back on.
3. Commit and push. Check the **Publish live pack** run on GitHub.

## Text keys

| Key | Names | Built-in wording |
| --- | --- | --- |
| `notice.forceField.title` | | Force Field |
| `notice.forceField.detail` | `{count}` | {count} ads and trackers stopped on this page |
| `notice.youtube.title` | | Force Field on YouTube |
| `notice.youtube.detail` | | Ufolio can’t guarantee that Force Field blocks every ad on YouTube… |
| `notice.cloak.title` | `{sender}` | New in Cloak from {sender} |
| `notice.cloak.detail` | `{subject}` | {subject} — open Cloak in the toolbar to read it |
| `notice.headStart.title` | | Head Start |
| `notice.headStart.frequent` | `{site}` | We preloaded {site} because you visit it often. Preloading makes your favourite sites open faster. |
| `notice.headStart.link` | | This page was preloaded before you clicked, so it opened faster. |

## Switches

| Switch | Turns off |
| --- | --- |
| `headStart` | Preloading pages and warming up sites (Head Start) |
| `tabPreviews` | The picture of a tab when you rest the pointer on it |
| `bookmarkOffer` | "You visit this site a lot: add it to your Favourites?" |
| `autoPiP` | Videos floating out automatically when you switch tabs |

Force Field's own switches and rules are in `rules/forcefield.json`.
