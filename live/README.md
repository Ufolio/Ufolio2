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
| `update.readyTitle` | | Update Ready |
| `update.availableTitle` | | Update Available |
| `update.ready` | | Restart to install it. It takes a moment and your tabs come back. |
| `update.readyBy` | `{date}` | Restart to install it. It takes a moment and your tabs come back. Installs itself on restart after {date}. |
| `update.overdue` | | Restart to install it now. Otherwise it installs itself when Ufolio next restarts. |
| `update.available` | | A new version is out. Install it now: your tabs come back. |
| `update.downloading` | | Downloading… |
| `update.restartButton` | | Restart Now |
| `update.installButton` | | Install |
| `update.laterButton` | | Later |
| `notice.adWall.title` | | Force Field |
| `notice.adWall.detail` | | Removed a message asking you to turn off your ad blocker. |
| `bar.adWall.title` | | This site is asking you to turn off Force Field |
| `bar.adWall.detail` | | Ufolio can remove the message so you can carry on, and do it for you on this site from now on. |
| `bar.adWall.failedTitle` | | This message didn’t want to go quietly |
| `bar.adWall.failedDetail` | | Click Pick It Yourself, then click the message to hide it for good. |
| `bar.adWall.notNow` | | Not Now |
| `bar.adWall.remove` | | Remove It |
| `bar.adWall.pick` | | Pick It Yourself |
| `banner.default.title` |  | Make Ufolio your default browser? |
| `banner.default.detail` |  | Ufolio blocks ads and trackers, keeps your history on this Mac, and is light on battery. |
| `banner.default.button` |  | Make Ufolio Default |
| `updateGate.title` |  | This version of Ufolio needs updating |
| `updateGate.button` |  | Update Now |
| `updateGate.blockedTitle` |  | Time to update Ufolio |
| `updateGate.blockedDetail` |  | This version is too old to keep using safely. Update to carry on: it only takes a moment, and your tabs come back. |
| `bar.heavy.paused` |  | This page is paused, so it isn’t using any energy. |
| `bar.heavy.resume` |  | Resume |
| `bar.heavy.detail` |  | This page is using a lot of energy. |
| `bar.heavy.pause` |  | Pause Page |
| `bar.heavy.sleep` |  | Put to Sleep |
| `bar.webStore.add` |  | Add to Ufolio |
| `bar.webStore.installedDetail` |  | It works on tabs you open from now on. |
| `bar.webStore.detail` |  | Ufolio can run most Chrome extensions. You’ll see what it can access first. |
| `bar.favourite.detail` |  | Add it to your Favourites so it’s always one click away. |
| `bar.favourite.notNow` |  | Not Now |
| `bar.favourite.nextWeek` |  | Ask Me Again Next Week |
| `bar.favourite.never` |  | Never for This Site |
| `bar.favourite.add` |  | Add to Favourites |
| `updateGate.detail` | `{date}` | Update by {date} to keep using Ufolio. It takes a moment, and your tabs come back. |
| `bar.webStore.installedTitle` | `{name}` | {name} is in Ufolio |
| `bar.webStore.title` | `{name}` | Add {name} to Ufolio |
| `bar.favourite.title` | `{site}` | You visit {site} a lot |
| `bar.torrent.realLinks` |  | Green outlines are the real links. |

## Switches

| Switch | Turns off |
| --- | --- |
| `headStart` | Preloading pages and warming up sites (Head Start) |
| `tabPreviews` | The picture of a tab when you rest the pointer on it |
| `bookmarkOffer` | "You visit this site a lot: add it to your Favourites?" |
| `autoPiP` | Videos floating out automatically when you switch tabs |
| `adWall` | Spotting "turn off your ad blocker" messages and offering to remove them |

Force Field's own switches and rules are in `rules/forcefield.json`.
