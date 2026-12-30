# Kitten Remarkable: tablet releases

What runs on a reMarkable Paper Pro (OS 3.28-3.29, developer mode, xovi + AppLoad): the **KittyCat** menu and
**Send to Kitten**. The tablet installs new versions itself, over Wi-Fi: **KittyCat > Update**. No cable, no reboot.

## Shipping an update

Change the files here, commit and push to `main`, then:

```
.venv\Scripts\python tools/release.py 1.0.1 "What changed" --publish
```

Without `--publish` it only builds into `dist/`. Every build first opens the menu in a real Qt window and
walks through the Update page (`tests/test_ui.py`), because a menu that does not load has no Update button.

First time on a computer: `python -m venv .venv` and `.venv\Scripts\pip install PySide6-Essentials`; `gh` and `openssl`
must be installed, and the signing key must be in `~/.ssh/kitten_remarkable_update.private.pem`.

## What restarts

| Changed | Effect on the tablet |
|---|---|
| Menu, scripts | close KittyCat and open it again |
| `kitten-send.qmd` | the reMarkable UI restarts, the screen is blank for a moment |

## How it is kept safe

- A release is installed only if it is signed with our key, its checksum matches and it is newer.
  The public key is `keys/update.pub`; the private key is never in this repository.
- The previous version is kept. It comes back by itself if the new one does not start, and by hand with
  **Go back to the previous version**.
- If the private key is lost, tablets need a new `update.pub` over USB.

Not covered: a reMarkable OS update turns xovi off, and the menu with it. Run `tablet-send/install.sh` from the
Kitten-Remarkable repo over USB, as before.

## Layout

| Path | On the tablet, in `/home/root` |
|---|---|
| `apps/kittycat` | `xovi/exthome/appload/kittycat` |
| `device` | `kittycat` (`kc-update.sh` is the updater, `kcd.sh` the menu's local API) |
| `tablet-send` | Send to Kitten: scripts and the menu entry |
| `xovi-hooks` | `xovi/scripts/post-start` |

`apps`, `device` and `xovi-hooks` started as a copy of `OxideKitten-AppLauncher-RemarkablePro`, `tablet-send` of the
Kitten-Remarkable repo. What is here is what tablets get.

Updater tests run on a tablet, in `/tmp` only: `tests/test_update_on_tablet.sh`.
