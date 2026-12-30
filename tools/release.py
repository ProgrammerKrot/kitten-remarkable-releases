"""Build, sign and publish a release that tablets install with KittyCat > Update.

    .venv\\Scripts\\python tools/release.py 1.0.1 "What changed"             build into dist/ only
    .venv\\Scripts\\python tools/release.py 1.0.1 "What changed" --publish   and put it on GitHub

The private key stays on this computer (~/.ssh/kitten_remarkable_update.private.pem, or KC_SIGNING_KEY).
"""
import argparse
import gzip
import hashlib
import io
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DIST = ROOT / "dist"
KEY = Path(os.environ.get("KC_SIGNING_KEY", Path.home() / ".ssh/kitten_remarkable_update.private.pem"))
PUBLIC = ROOT / "keys/update.pub"
APPS = ("kittycat", "smartkitten")


def run(*cmd):
    return subprocess.run([str(c) for c in cmd], cwd=ROOT, check=True, capture_output=True, text=True).stdout.strip()


def payload(version, build):
    """Path on the tablet, relative to /home/root -> (content, mode)."""
    import PySide6

    files = {}
    for script in sorted((ROOT / "device").glob("*.sh")):
        files[f"kittycat/{script.name}"] = (script.read_bytes(), 0o755)
    for script in sorted((ROOT / "tablet-send").glob("*.sh")):
        files[script.name] = (script.read_bytes(), 0o755)
    files["xovi/exthome/qt-resource-rebuilder/kitten-send.qmd"] = ((ROOT / "tablet-send/kitten-send.qmd").read_bytes(), 0o644)
    files["xovi/scripts/post-start/kittycat.sh"] = ((ROOT / "xovi-hooks/kittycat.sh").read_bytes(), 0o755)
    rcc = next(p for p in Path(PySide6.__file__).parent.rglob("rcc*") if p.stem == "rcc" and p.is_file())
    for name in APPS:
        app, place = ROOT / "apps" / name, f"xovi/exthome/appload/{name}"
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "resources.rcc"
            run(rcc, "--binary", "--compress-algo", "zlib", "-o", out, app / "application.qrc")
            files[f"{place}/resources.rcc"] = (out.read_bytes(), 0o644)
        for part in ("manifest.json", "icon.png"):
            files[f"{place}/{part}"] = ((app / part).read_bytes(), 0o644)
    files["kittycat/update.pub"] = (PUBLIC.read_bytes(), 0o644)
    files["kittycat/VERSION"] = (f"version={version}\nbuild={build}\n".encode(), 0o644)
    for path, (content, _) in files.items():
        if not path.endswith((".png", ".rcc")) and b"\r" in content:
            sys.exit(f"{path} has Windows line endings")
    return files


def pack(files):
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for path, (content, mode) in sorted(files.items()):
            info = tarfile.TarInfo(path)
            info.size, info.mode = len(content), mode
            tar.addfile(info, io.BytesIO(content))
    return gzip.compress(raw.getvalue(), mtime=0)


def build_release(version, notes, out):
    match = re.fullmatch(r"(\d{1,3})\.(\d{1,3})\.(\d{1,3})", version)
    if not match:
        sys.exit("version must look like 1.2.3")
    if not KEY.is_file():
        sys.exit(f"signing key not found: {KEY}")
    major, minor, patch = map(int, match.groups())
    build = major * 1_000_000 + minor * 1_000 + patch
    data = pack(payload(version, build))
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    package = out / f"kitten-remarkable-{version}.tar.gz"
    package.write_bytes(data)
    manifest, signature = out / "latest.txt", out / "latest.sig"
    manifest.write_bytes((
        f"version={version}\nbuild={build}\npackage={package.name}\nsize={len(data)}\n"
        f"sha256={hashlib.sha256(data).hexdigest()}\nnotes={' '.join(notes.split())}\n").encode())
    run("openssl", "dgst", "-sha256", "-sign", KEY, "-out", signature, manifest)
    run("openssl", "dgst", "-sha256", "-verify", PUBLIC, "-signature", signature, manifest)
    return [manifest, signature, package]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("version")
    parser.add_argument("notes")
    parser.add_argument("--publish", action="store_true")
    args = parser.parse_args()

    tests = [subprocess.Popen([sys.executable, ROOT / "tests" / test]) for test in ("test_ui.py", "test_smartkitten.py")]
    if any([test.wait() for test in tests]):
        sys.exit("a test failed, nothing was built")
    files = build_release(args.version, args.notes, DIST)
    print("built:", *(f.name for f in files))
    if args.publish:
        if run("git", "status", "--porcelain"):
            sys.exit("commit your changes first")
        run("git", "fetch", "-q", "origin", "main")
        head = run("git", "rev-parse", "HEAD")
        if head != run("git", "rev-parse", "origin/main"):
            sys.exit("HEAD is not origin/main: push first")
        print(run("gh", "release", "create", f"v{args.version}", *files, "--target", head,
                  "--title", args.version, "--notes", args.notes))


if __name__ == "__main__":
    main()
