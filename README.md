# Kitten Remarkable: tablet releases

What runs on a reMarkable Paper Pro (OS 3.28-3.29, developer mode, xovi + AppLoad): the **KittyCat** menu,
the **SmartKitten** app and **Send to Kitten**. The tablet installs new versions itself, over Wi-Fi: **KittyCat > Update**. No cable, no reboot.

## Shipping an update

Change the files here, commit and push to `main`, then:

```
.venv\Scripts\python tools/release.py 1.0.1 "What changed" --publish
```

Without `--publish` it only builds into `dist/`. Every build first opens the menu in a real Qt window and
walks through the Update page (`tests/test_ui.py`), because a menu that does not load has no Update button. Then it
uses the SmartKitten app from sign-in to upload (`tests/test_smartkitten.py`) against a stand-in server on this
computer; on Windows this needs Git for Windows.

First time on a computer: `python -m venv .venv` and `.venv\Scripts\pip install PySide6-Essentials`; `gh` and `openssl`
must be installed, and the signing key must be in `~/.ssh/kitten_remarkable_update.private.pem`.

## What restarts

| Changed | Effect on the tablet |
|---|---|
| Scripts | nothing, they are read on every request |
| Menu, SmartKitten app | an update restarts the reMarkable UI. After copying by hand: close all apps and tap Reload in AppLoad; opening the app again is not enough |
| An app that was not there before | its KittyCat tile offers to restart the screen once; an update does it by itself |
| `kitten-send.qmd` | the reMarkable UI restarts, the screen is blank for a moment |

## How it is kept safe

- A release is installed only if it is signed with our key, its checksum matches and it is newer.
  The public key is `keys/update.pub`; the private key is never in this repository.
- The previous version is kept. It comes back by itself if the new one does not start, and by hand with
  **Go back to the previous version**.
- If the private key is lost, tablets need a new `update.pub` over USB.

Not covered: a reMarkable OS update turns xovi off, and the menu with it. Run `tablet-send/install.sh` from the
Kitten-Remarkable repo over USB, as before.

## The SmartKitten app

A tile of its own next to KittyCat. You sign in to your SmartKitten account and work with your projects:

- **Tablet**: tap a document to write on it in reMarkable's own editor. Tick notebooks, PDFs or whole folders of this tablet and upload them as PDF; Upload asks which project. The same
  document sent again to a project becomes a new version of the same file. Handwriting is drawn into the PDF by
  reMarkable, which needs Settings > Storage > USB web interface; a PDF without any is sent without it.
- **Projects**: all your projects; tap one to work in it. The app reopens the last one.
- **Files**: the project's files. Tap a PDF or EPUB to get it on this tablet (this needs the USB web interface too) and write on it; a PDF goes back as a new
  version of the same file. Tap notes to read them and pictures to view them.
- **Draw**: starts a notebook in the same editor, and lists what was opened from the app, each with its Upload button.
  `Native.qml` is the only file that calls reMarkable's modules; it follows OS 3.29.
- **Account**: connect this tablet to the account, log out.

It sends the same requests as the web app, through `device/sk-api.sh`, which allows only those. The password is never
stored. The tokens are in `/home/root/kittycat/smartkitten/session` (root only), or in memory without "Remember me".
The server is the site of `KITTEN_DIRECT_API` in `/home/root/kitten.env`, `https://smartkitten.net` without it.
Google sign-in, the board and the AI chat are only on the website.

Icons: `tools/make_icons.py`; it also writes `application.qrc`, so run it after adding a file to `apps/smartkitten/ui`.

## Layout

| Path | On the tablet, in `/home/root` |
|---|---|
| `apps/kittycat`, `apps/smartkitten` | `xovi/exthome/appload/...` |
| `device` | `kittycat` (`kc-update.sh` is the updater, `kcd.sh` the menu's local API, `sk-api.sh` its SmartKitten part) |
| `tablet-send` | Send to Kitten: scripts and the menu entry |
| `xovi-hooks` | `xovi/scripts/post-start` |

`apps`, `device` and `xovi-hooks` started as a copy of `OxideKitten-AppLauncher-RemarkablePro`, `tablet-send` of the
Kitten-Remarkable repo. What is here is what tablets get.

Updater tests run on a tablet, in `/tmp` only: `tests/test_update_on_tablet.sh`.
