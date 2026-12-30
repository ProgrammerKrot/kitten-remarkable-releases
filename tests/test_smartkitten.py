"""Use the SmartKitten app as a person would, in a real Qt window (offscreen).

The app talks to the real device/kcd.sh and sk-api.sh, run by a POSIX shell, and those talk TLS to a stand-in
SmartKitten on this computer. Nothing here reaches the real site or a tablet. Windows needs Git for Windows.

    .venv\\Scripts\\python tests/test_smartkitten.py [folder for screenshots]

The three parts (account, documents, drawing) run at the same time, each with its own window and servers.
"""
import json
import os
import re
import shutil
import socket
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
os.environ.setdefault("QT_QUICK_BACKEND", "software")
if os.name == "nt":
    os.environ.setdefault("QT_QPA_FONTDIR", str(Path(os.environ["WINDIR"]) / "Fonts"))
from PySide6.QtCore import QEventLoop, QPointF, Qt, QTimer, QUrl  # noqa: E402
from PySide6.QtGui import QGuiApplication  # noqa: E402
from PySide6.QtQuick import QQuickView  # noqa: E402
from PySide6.QtTest import QTest  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
PASSWORD = "stub-only-pass"
# reMarkable's side as the app sees it: the main screen with AppLoad's windows on it, and the modules Native.qml uses
SCREEN = """import QtQuick
Rectangle {
    id: main
    property alias app: loader.item
    property var opened: []
    property bool menuClosed: false
    property bool appClosed: false
    property bool otherShrunk: other.minimized
    property QtObject windowNavigator: QtObject { function open(path, args) { main.opened = main.opened.concat([path + " " + args.documentId]); } }
    property QtObject explorer: QtObject { function rootId() { return "root-folder"; } }
    Item {
        anchors.fill: parent
        FocusScope { property bool minimized: false; Item { Item { objectName: "kittycat"; signal close; onClose: main.menuClosed = true } } }
        FocusScope { id: other; property bool minimized: false }
        FocusScope { anchors.fill: parent; property bool minimized: false
            Loader { id: loader; anchors.fill: parent; source: "ui/main.qml" }
            Connections { target: loader.item; function onClose() { main.appClosed = true; } } }
    }
}
"""
REMARKABLE = {
    "com.remarkable": {"SystemMonitor": "property bool enoughFreeSpaceForCreating: true",
                       "DocumentController": """property var templates: []
    function setTemplateForPage(id, page, name, size) { templates.push([id, page, name, size]); }"""},
    "xofm.bindings.qt": {"Unused": ""},
    "xofm.libs.devicescreen": {"DeviceScreenInfo": "property int paperSize: 7"},
    "xofm.libs.library": {"Library": """property var entries: ({})
    function entryForId(id) { return entries[id] || (/^(n|p|imported)\\d*$/.test(id) ? { id: id, visibleName: "doc " + id, parentId: "" } : null); }""",
                          "LibraryController": """function createDocument(folder, name) {
        const id = "nb-" + (Object.keys(Library.entries).length + 1);
        Library.entries[id] = { id: id, visibleName: name, parentId: folder, lastOpenedPage: 0 };
        return id;
    }
    function setOrientation(id, o) { Library.entries[id].portrait = o === Qt.Vertical; }"""},
}
PARTS = ("account", "documents", "drawing")
LIBRARY = {
    "": [("CollectionType", "f1", "Lectures", ""), ("DocumentType", "n1", "Meeting notes", "notebook"),
         ("DocumentType", "p1", "Paper.pdf", "pdf")],
    "f1": [("DocumentType", "n2", "Лекция 1", "notebook"), ("CollectionType", "f2", "Old", "")],
    "f2": [("DocumentType", "n3", "Week: 1/2", "notebook")],
}


class Kitten:
    """What the web app's backend does with the same requests."""

    def __init__(self):
        self.access, self.refresh, self.serial, self.seen, self.refreshes = None, None, 0, [], 0
        self.fail_upload = 0
        self.filenames = []
        self.homes = {}  # asset -> project it was uploaded to
        self.assets, self.documents, self.versions, self.tablets = {}, [], [], []
        self.projects = [
            {"id": 7, "name": "Biology seminar", "space_type": "personal", "archived_at": None, "updated_at": "2026-12-01T10:00:00Z"},
            {"id": 8, "name": "Team", "space_type": "shared", "archived_at": None, "updated_at": "2026-12-02T10:00:00Z"},
            {"id": 9, "name": "Archived", "space_type": "personal", "archived_at": "2026-01-01", "updated_at": "2026-01-01"}]
        self.add("playground/Photosynthesis.pdf", b"%PDF-1.4 old")
        self.add("Notes/todo.md", "Привет, plan\nsecond line".encode())
        self.add("links.tr", b"{}")
        self.add("Empty/.folder", b"")

    def add(self, title, data, project=7):
        self.serial += 1
        self.assets[f"a{self.serial}"] = data
        self.documents.append({"id": f"d{self.serial}", "project_id": project, "title": title, "source_asset_id": f"a{self.serial}",
                               "source_size_bytes": len(data), "updated_at": "2026-12-03T09:00:00Z"})
        return self.documents[-1]

    def tokens(self):
        self.serial += 1
        self.access, self.refresh = f"acc.{self.serial}.x", f"ref-{self.serial}"
        return {"access_token": self.access, "refresh_token": self.refresh, "token_type": "bearer", "expires_in": 1800}

    def answer(self, method, path, headers, body):
        self.seen.append((method, path))
        if path == "/api/v2/account/auth/login":
            data = json.loads(body)
            assert data["identifier"] == data["username"] and set(data) == {"identifier", "username", "password", "remember_me"}
            return (200, self.tokens()) if data["password"] == PASSWORD else (401, {"detail": "Invalid credentials"})
        if path == "/api/v2/account/auth/refresh":
            self.refreshes += 1
            if json.loads(body)["refresh_token"] != self.refresh:
                return 401, {"detail": "reused"}
            return 200, self.tokens()
        if not self.access or headers.get("Authorization") != f"Bearer {self.access}":
            return 401, {"detail": "expired"}
        if path == "/remarkable-api/remarkable/pdf/tablets/mine" and method == "GET":
            return 200, {"items": self.tablets, "count": len(self.tablets)}
        if path == "/api/v2/document/files/upload":
            if self.fail_upload:
                self.fail_upload -= 1
                return 413, {"detail": "Project storage is full"}
            boundary = re.search(r"boundary=(.+)", headers["Content-Type"])[1].encode()
            fields = {}
            for part in body.split(b"--" + boundary)[1:-1]:
                head, data = part[2:-2].split(b"\r\n\r\n", 1)
                fields[re.search(rb' name="([^"]+)"', head)[1].decode()] = data
                if b"filename=" in head:
                    self.filenames.append(re.search(rb'filename="([^"]+)"', head)[1].decode())
            assert fields["create_document"] == b"false" and fields["asset_kind"] == b"source" 
            self.serial += 1
            self.homes[f"a{self.serial}"] = int(fields["project_id"])
            self.assets[f"a{self.serial}"] = fields["file"]
            return 200, {"id": f"a{self.serial}", "size_bytes": len(fields["file"])}
        data = json.loads(body or b"{}")
        if path == "/api/v2/account/users/get-current":
            return 200, {"user_id": 5, "username": "kitty", "email": "kitty@example.com"}
        if path == "/api/v2/project/find":
            return 200, {"items": self.projects, "count": 3}
        if path == "/api/v2/document/documents/list":
            return 200, {"items": [d for d in self.documents if d["project_id"] == data["project_id"]], "count": 0}
        if path == "/api/v2/document/files/check-upload":
            return 404, {"detail": "Not Found"}  # like an older backend
        if path == "/api/v2/document/documents/create-from-file":
            assert data["document_type"] == "pdf"
            made = self.add(data["title"], self.assets[data["asset_id"]], self.homes[data["asset_id"]])
            made["source_asset_id"] = data["asset_id"]
            return 200, made
        if path == "/api/v2/document/versions/create":
            self.versions.append((data["document_id"], self.assets[data["source_asset_id"]]))
            next(d for d in self.documents if d["id"] == data["document_id"])["source_asset_id"] = data["source_asset_id"]
            return 200, {"id": "v1"}
        if path == "/api/v2/document/files/download":
            return 200, self.assets[data["asset_id"]]
        if path == "/remarkable-api/remarkable/pdf/tablets/connect":
            self.tablets.append({"device_name": "rm", "handle": data["handle"]})
            return 200, self.tablets[-1]
        return 404, {"detail": "Not Found"}


class Site(BaseHTTPRequestHandler):
    kitten = None

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        try:
            code, reply = self.kitten.answer(self.command, self.path, self.headers, body)
        except Exception as error:  # a wrong request must be seen by the test
            code, reply = 500, {"detail": repr(error)}
            print("stand-in:", repr(error), file=sys.stderr)
        data = reply if isinstance(reply, bytes) else json.dumps(reply).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/octet-stream" if isinstance(reply, bytes) else "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST

    def log_message(self, *args):
        pass


def posix(path):
    text = Path(path).as_posix()
    return f"/{text[0].lower()}{text[2:]}" if text[1:2] == ":" else text


def find_shell():
    # not dash: like the tablet's BusyBox, kcd.sh needs printf to know \x20
    if os.name != "nt":
        return shutil.which("busybox") or shutil.which("bash") or shutil.which("sh")
    git = Path(subprocess.run(["git", "--exec-path"], capture_output=True, text=True, check=True).stdout.strip())
    found = next((str(p / "usr/bin/sh.exe") for p in git.parents if (p / "usr/bin/sh.exe").is_file()), None)
    return found or sys.exit("no POSIX shell found: install Git for Windows")


class Tablet(socketserver.BaseRequestHandler):
    """systemd's part: one kcd.sh per connection, the socket on its stdin and stdout."""

    def handle(self):
        data = b""
        while b"\r\n\r\n" not in data:
            piece = self.request.recv(65536)
            if not piece:
                return
            data += piece
        head, body = data.split(b"\r\n\r\n", 1)
        size = re.search(rb"content-length: *(\d+)", head, re.I)
        while size and len(body) < int(size[1]):
            body += self.request.recv(65536)
        out = subprocess.run([*self.server.shell, self.server.script, "local"], input=head + b"\r\n\r\n" + body,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=self.server.env)
        self.request.sendall(out.stdout)


class SiteOnIPv6(ThreadingHTTPServer):
    address_family = socket.AF_INET6


class TabletServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = os.name != "nt"
    daemon_threads = True


def entry(folder, kind, ident, name, file_type, parent, deleted=False):
    """A document or folder as xochitl keeps it."""
    (folder / f"{ident}.metadata").write_text(json.dumps(
        {"deleted": deleted, "lastModified": "1", "parent": parent, "type": kind, "visibleName": name}, indent=4, ensure_ascii=False), encoding="utf-8")
    (folder / f"{ident}.content").write_text(json.dumps({"extraMetadata": {}, "fileType": file_type} if file_type else {"tags": []}, indent=4))


def start_backends(tmp, kitten, signed_in):
    run = lambda *cmd: subprocess.run(cmd, check=True, capture_output=True)  # noqa: E731
    cert, key = tmp / "cert.pem", tmp / "key.pem"
    run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(key), "-out", str(cert), "-days", "2",
        "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost")
    Site.kitten = kitten
    sites = [ThreadingHTTPServer(("127.0.0.1", 0), Site)]
    port = sites[0].server_port
    try:  # localhost may mean either, and a refused connection costs seconds on Windows
        sites.append(SiteOnIPv6(("::1", port), Site))
    except OSError:
        pass
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    for site in sites:
        site.socket = context.wrap_socket(site.socket, server_side=True, do_handshake_on_connect=False)
        threading.Thread(target=site.serve_forever, daemon=True).start()

    home = tmp / "kittycat"
    home.mkdir()
    for name in ("kcd.sh", "sk-api.sh"):
        shutil.copy(ROOT / "device" / name, home / name)
    (tmp / "kitten.env").write_text(f"KITTEN_DIRECT_API=https://localhost:{port}/remarkable-api\n", newline="\n")
    if signed_in:
        (home / "smartkitten").mkdir()
        kitten.tokens()
        (home / "smartkitten/session").write_text(f"server=https://localhost:{port}\naccess={kitten.access}\nrefresh={kitten.refresh}\n", newline="\n")
    # the tablet's own files, web interface and importer ; the interface answers nothing while web/off exists
    web = tmp / "web"
    web.mkdir()
    (tmp / "lib").mkdir()
    for folder, items in LIBRARY.items():
        for kind, ident, name, file_type in items:
            entry(tmp / "lib", kind, ident, name, file_type, folder)
        for kind, ident, _, _ in items:
            if kind == "DocumentType":
                (web / f"pdf-{ident}").write_bytes(b"%PDF-1.7 " + ident.encode() + bytes(range(256)) * 40)
    (home / "wget").write_text(f"""#!/bin/sh
while [ $# -gt 1 ]; do case $1 in -O) out=$2; shift;; esac; shift; done
case $1 in */download/*) f=${{1%/pdf}}; f=pdf-${{f##*/}};; esac
[ -f "{posix(web)}/$f" ] && [ ! -f "{posix(web)}/off" ] || exit 1
if [ "$out" = - ]; then cat "{posix(web)}/$f"; else cat "{posix(web)}/$f" > "$out"; fi
""", newline="\n")
    entry(web, "DocumentType", "imported", "Photosynthesis.pdf", "pdf", "")
    (home / "kc-import.sh").write_text(f"""#!/bin/sh
[ ! -f "{posix(web)}/off" ] || {{ echo "upload failed: no answer (is USB web interface on?)"; exit 1; }}
cp "$1" "{posix(web)}/imported.pdf"; cp "$1" "{posix(web)}/pdf-imported"; echo "$(basename "$1")" > "{posix(web)}/imported"
cp "{posix(web)}/imported.content" "{posix(web)}/imported.metadata" "{posix(tmp / 'lib')}/"
""", newline="\n")
    for script in home.iterdir():
        script.chmod(0o755)

    tablet = TabletServer(("127.0.0.1", 0), Tablet)
    shell = find_shell()
    tablet.shell = [shell, "sh"] if shell.endswith("busybox") else [shell]
    tablet.script = posix(home / "kcd.sh")
    tablet.env = dict(os.environ, KC_HOME=posix(home), KC_TMP=posix(tmp / "t"), SK_RAM=posix(tmp / "ram"),
                      KITTEN_ENV=posix(tmp / "kitten.env"), SSL_CERT_FILE=posix(cert), KC_WEB="http://stub", KC_LIB=posix(tmp / "lib"))
    threading.Thread(target=tablet.serve_forever, daemon=True).start()
    # the app as it is, except for the port
    shutil.copytree(ROOT / "apps/smartkitten/ui", tmp / "ui")
    api = (tmp / "ui/Kitten.js").read_text(encoding="utf-8")
    assert "127.0.0.1:8750" in api
    (tmp / "ui/Kitten.js").write_text(api.replace("127.0.0.1:8750", f"127.0.0.1:{tablet.server_address[1]}"), encoding="utf-8")
    return home / "smartkitten", web


def main():
    args = sys.argv[1:]
    if not (args and args[0] in PARTS):
        runs = [subprocess.Popen([sys.executable, __file__, part, *args]) for part in PARTS]
        if any([run.wait() for run in runs]):
            sys.exit("SmartKitten test failed")
        print("SmartKitten test passed")
        return
    tmp = Path(tempfile.mkdtemp(prefix="smartkitten-test-"))
    kitten = Kitten()
    try:
        walk(tmp, kitten, Path(args[1]) if len(args) > 1 else None, args[0])
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def walk(tmp, kitten, shots, part):
    store, web = start_backends(tmp, kitten, part != "account")
    app = QGuiApplication(sys.argv[:1])  # noqa: F841
    # AppLoad provides this module on the tablet
    module = tmp / "qml/net/asivery/ApploadUtils"
    module.mkdir(parents=True)
    (module / "qmldir").write_text("module net.asivery.ApploadUtils\nDisplayMethodArea 1.0 DisplayMethodArea.qml\n")
    (module / "DisplayMethodArea.qml").write_text(
        "import QtQuick\nItem { enum Method { UFast, Fast, Animate, Content, UI }\n property int displayMethod: 3 }\n")
    for name, types in REMARKABLE.items():
        folder = tmp / "qml" / name.replace(".", "/")
        folder.mkdir(parents=True)
        (folder / "qmldir").write_text(f"module {name}\n" + "".join(f"singleton {t} 1.0 {t}.qml\n" for t in types))
        for t, body in types.items():
            (folder / f"{t}.qml").write_text(f"pragma Singleton\nimport QtQuick\nQtObject {{\n    {body}\n}}\n")
    (tmp / "screen.qml").write_text(SCREEN)
    view, problems = QQuickView(), []
    view.engine().addImportPath(str(tmp / "qml"))
    view.engine().warnings.connect(lambda ws: problems.extend(w.toString() for w in ws))
    view.setResizeMode(QQuickView.ResizeMode.SizeRootObjectToView)
    view.resize(810, 1080)
    view.setSource(QUrl.fromLocalFile(str(tmp / "screen.qml")))
    if view.status() != QQuickView.Status.Ready:
        sys.exit("main.qml does not load:\n" + "\n".join(e.toString() for e in view.errors()))
    view.show()
    screen = view.rootObject()
    root = screen.property("app")
    assert root, problems

    def get(name):
        value = root.property(name)
        return value.toVariant() if hasattr(value, "toVariant") else value

    def pause(ms):
        loop = QEventLoop()
        QTimer.singleShot(ms, loop.quit)
        loop.exec()

    def until(what, test, seconds=40):
        end = time.time() + seconds
        while not test():
            assert time.time() < end, f"{what}: page={get('page')} note={get('note')!r} problems={problems}"
            pause(50)

    def shot(name):
        pause(120)
        if shots:
            shots.mkdir(parents=True, exist_ok=True)
            view.grabWindow().save(str(shots / f"{name}.png"))

    def tap(text, nth=0):
        """Tap what shows this text, like a finger would."""
        found = []

        def look(item):
            if not item.isVisible():
                return
            if item.property("text") == text:
                found.append(item)
            for child in item.childItems():
                look(child)
        look(root)
        if len(found) <= nth:
            shot("failed")
            raise AssertionError(f"nothing says {text!r} on {get('page')}: {get('note')} {problems}")
        item = found[nth]
        at = item.mapToScene(QPointF(item.width() / 2, item.height() / 2)).toPoint()
        QTest.mouseClick(view, Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier, at)
        pause(60)

    def tick(text):
        """Tap the box in front of a document."""
        label = next(i for i in walk_items(root) if i.isVisible() and i.property("text") == text)
        row = label.parentItem()
        at = row.mapToScene(QPointF(row.height() / 2, row.height() / 2)).toPoint()
        QTest.mouseClick(view, Qt.MouseButton.LeftButton, Qt.KeyboardModifier.NoModifier, at)
        pause(60)

    def upload(button, name="Biology seminar"):
        """Tap Upload, then the project in the list that opens."""
        tap(button)
        until("project choice", lambda: get("pending") is not None)
        tap(name, -1)  # the last one: the header shows the name of the open project too
        assert get("pending") is None

    def opened():
        value = screen.property("opened")
        return value.toVariant() if hasattr(value, "toVariant") else value

    def titles():
        return sorted(d["title"] for d in kitten.documents)

    def ready():
        return get("note") == ""

    session = store / "session"

    def account():
        # ---- sign in
        until("sign-in page", lambda: get("page") == "login")
        shot("1-login")
        tap("you@example.com")
        for key in "kitty@example.com":
            tap(key)
        assert get("email") == "kitty@example.com", get("email")
        tap("Next")
        root.setProperty("password", "wrong")
        shot("2-keyboard")
        tap("Log in", 1)
        until("wrong password", lambda: get("bad"))
        assert get("note") == "Email or password is incorrect." and get("password") == ""
        root.setProperty("password", PASSWORD)
        root.signIn()
        until("projects", lambda: get("page") == "projects" and ready())
        assert f"access={kitten.access}" in session.read_text() and get("user")["username"] == "kitty"
        left = [p for p in tmp.rglob("*") if p.is_file() and PASSWORD.encode() in p.read_bytes()]
        assert not left, f"the password was written to {left}"
        pause(200)
        shot("3-projects")
        assert [p["id"] for p in get("projects")] == [7, 8]

        tap("Biology seminar")
        until("library", lambda: get("page") == "tablet" and len(get("library") or []) == 3)
        # ---- account
        root.go("account")
        root.setProperty("session", {"signedIn": True, "server": "localhost", "handle": "amber_fox_42"})
        until("tablets", lambda: get("myTablets") is not None)
        shot("12-account")
        tap("Connect this tablet")
        until("connected", lambda: get("connected"))
        # a session that the server no longer accepts ends on the sign-in page, not in a loop
        kitten.access = kitten.refresh = "revoked"
        root.go("files")
        until("signed out", lambda: get("page") == "login")
        assert get("note") == "Please sign in again." and not session.exists()
        # not remembered: nothing on the disk
        root.setProperty("remember", False)
        root.setProperty("password", PASSWORD)
        root.signIn()
        until("signed in again", lambda: get("page") == "tablet" and get("library"))
        assert not session.exists() and (tmp / "ram/session").exists()
        assert get("project")["id"] == 7, "the project was forgotten"
        root.signOut()
        until("logged out", lambda: get("page") == "login")
        assert not (tmp / "ram/session").exists()

    def documents():
        until("projects", lambda: get("page") == "projects" and ready() and get("projects"))
        # ---- this tablet's documents, a folder included, with a token that has run out on the way
        tap("Biology seminar")
        until("library", lambda: get("page") == "tablet" and len(get("library") or []) == 3)
        shot("4-tablet")
        # ---- the other projects stay in reach once one is open
        few = kitten.projects
        kitten.projects = few + [{"id": 20 + i, "name": n, "space_type": "personal", "archived_at": None, "updated_at": "2026-12-05T10:00:00Z"}
                                 for i, n in enumerate(["new", "ad", "Study together", "2", "TestPrepMat"])]
        tap("Projects")
        until("all projects", lambda: get("page") == "projects" and len(get("projects")) == 7 and ready())
        pause(100)
        shown = [i.property("text") for i in walk_items(root) if i.isVisible() and i.property("text")]
        for name in ("Biology seminar", "new", "ad", "Study together", "2", "TestPrepMat"):
            assert name in shown, f"{name!r} is not in the list: {shown}"
        shot("4-projects")
        tap("TestPrepMat")
        until("another project", lambda: get("project")["id"] == 24 and get("page") == "tablet" and get("library"))
        tap("Projects")
        until("projects again", lambda: get("page") == "projects" and ready())
        tap("Biology seminar")
        until("back in the first project", lambda: get("project")["id"] == 7 and get("page") == "tablet" and len(get("library") or []) == 3)
        kitten.projects = few[1:] + kitten.projects[3:] + few[:1]  # the open one last
        tap("Select all")
        kitten.access = "expired"
        shot("5-picked")
        tap("Upload 3")
        until("project choice", lambda: get("pending") is not None and get("projects")[-1]["name"] == "Biology seminar")
        pause(300)
        names = [p["name"] for p in kitten.projects if p["space_type"] == "personal" and not p["archived_at"]]
        rows = [i.property("text") for i in walk_items(root) if i.isVisible() and i.property("text") in names]
        assert rows[-6:] == ["Biology seminar", "new", "ad", "Study together", "2", "TestPrepMat"], rows
        shot("5-which-project")
        tap("Cancel")
        assert get("pending") is None and not get("sending") and get("pickedCount") == 3
        upload("Upload 3")
        until("documents sent", lambda: not get("sending"), 120)
        assert get("note") == "4 of 4 sent to Biology seminar.", get("note")
        assert kitten.refreshes == 1 and f"access={kitten.access}" in session.read_text()
        for title in ("playground/Meeting notes.pdf", "playground/Paper.pdf", "playground/Lectures/Лекция 1.pdf", "playground/Lectures/Old/Week 1 2.pdf"):
            assert title in titles(), titles()
        sent = next(d for d in kitten.documents if d["title"].endswith("Лекция 1.pdf"))
        assert kitten.assets[sent["source_asset_id"]] == (web / "pdf-n2").read_bytes(), "the file changed on the way"
        assert "Лекция 1.pdf" in kitten.filenames, kitten.filenames
        shot("6-sent")
        # the same notebook again: a new version, not a second file ; then a refusal by the server
        count = len(kitten.documents)
        tick("Meeting notes")
        upload("Upload 1")
        until("second version", lambda: not get("sending"))
        assert len(kitten.documents) == count and len(kitten.versions) == 1, titles()
        # the same notebook to another project: a file of its own there, and the open project stays open
        tick("Meeting notes")
        tap("Upload 1")
        until("project choice", lambda: get("pending") is not None)
        tap("Shared  1", -1)
        tap("Team", -1)
        until("sent to the other project", lambda: not get("sending") and "1 of 1 sent to Team." == get("note"))
        there = [d["title"] for d in kitten.documents if d["project_id"] == 8]
        assert there == ["playground/Meeting notes.pdf"] and get("project")["id"] == 7 and len(kitten.versions) == 1, there
        kitten.fail_upload = 1
        tick("Paper.pdf")
        upload("Upload 1")
        until("refusal", lambda: not get("sending"))
        assert get("bad") and "Project storage is full" in get("note"), get("note")

        # ---- one tap opens a document for writing
        tap("Paper.pdf")
        until("editor", lambda: len(opened()) == 1 and not get("busy"))
        assert opened() == ["legacydevice/window/main p1"] and screen.property("appClosed"), opened()

        # ---- project files
        tap("Files")
        until("files", lambda: len(get("documents") or []) == len([d for d in kitten.documents if d["project_id"] == 7]))
        assert [e["name"] for e in get("entries")] == ["Empty", "Notes", "playground"], get("entries")
        shot("7-files")
        tap("Notes")
        tap("todo.md")
        until("text", lambda: get("readerKind") == "text")
        assert list(get("readerPages")) == ["Привет, plan", "second line"]
        shot("8-text")
        tap("Back", 1)
        tap("Back")
        tap("playground")
        tap("Photosynthesis.pdf")
        until("project file opened", lambda: len(opened()) == 2 and not get("busy"))
        assert opened()[1] == "legacydevice/window/main imported", opened()
        assert (web / "imported").read_text().strip() == "Photosynthesis.pdf" and (web / "imported.pdf").read_bytes() == b"%PDF-1.4 old"
        # written on and sent: a new version of the project's file. Tapped again: the same copy, not a second one
        (web / "pdf-imported").write_bytes(b"%PDF-1.7 with ink")
        (web / "imported").unlink()
        root.go("drawings")
        pause(100)
        assert [n["id"] for n in get("notebooks")] == ["imported", "p1"], get("notebooks")
        shot("9-written")
        count, versions = len(kitten.documents), len(kitten.versions)
        upload("Upload")
        until("sent back", lambda: not get("sending"))
        project_file = next(d for d in kitten.documents if d["title"].endswith("Photosynthesis.pdf"))
        assert len(kitten.documents) == count and len(kitten.versions) == versions + 1 and kitten.versions[-1][0] == project_file["id"], get("note")
        assert kitten.assets[project_file["source_asset_id"]] == b"%PDF-1.7 with ink"
        tap("Files")
        until("files again", lambda: not get("documentsLoading"))
        tap("Photosynthesis.pdf")
        until("same copy", lambda: len(opened()) == 3 and not get("busy"))
        assert opened()[2] == opened()[1] and not (web / "imported").exists()
        # ---- changed on the website since: a fresh copy
        project_file["source_asset_id"] = kitten.add("other", b"%PDF-1.4 newer")["source_asset_id"]
        root.loadDocuments()
        until("files reloaded", lambda: not get("documentsLoading"))
        for kind in ("metadata", "content"):
            (tmp / f"lib/imported.{kind}").replace(tmp / f"lib/n9.{kind}")
        tap("Photosynthesis.pdf")
        until("fresh copy", lambda: len(opened()) == 4 and not get("busy"))
        assert (web / "imported.pdf").read_bytes() == b"%PDF-1.4 newer"

        # ---- the USB web interface is off: the library is there, and a PDF nobody wrote in can be sent
        (web / "off").touch()
        lib = tmp / "lib"
        for thing in lib.glob("*imported*"):
            thing.unlink()
        (lib / "n9.metadata").unlink()
        entry(lib, "DocumentType", "a1", 'Say "hi" \\ {x}', "pdf", "")
        entry(lib, "DocumentType", "a2", "Thrown away", "pdf", "trash")
        entry(lib, "DocumentType", "a3", "Gone", "pdf", "", deleted=True)
        (lib / "a1.pdf").write_bytes(b"%PDF-1.5 clean")
        (lib / "p1.pdf").write_bytes(b"%PDF-1.5 without its ink")
        (lib / "p1").mkdir()
        (lib / "p1/page.rm").write_bytes(b"ink")
        tap("Tablet")
        until("library without the interface", lambda: ready() and not get("libraryLoading"))
        assert [d["name"] for d in get("library")] == ["Lectures", "Meeting notes", "Paper.pdf", 'Say "hi" \\ {x}'], get("library")
        shot("13-interface-off")
        tick('Say "hi" \\ {x}')
        upload("Upload 1")
        until("clean PDF sent", lambda: not get("sending") and "1 of 1 sent" in get("note"))
        assert kitten.assets[kitten.documents[-1]["source_asset_id"]] == b"%PDF-1.5 clean"
        count, versions = len(kitten.documents), len(kitten.versions)
        tick("Paper.pdf")
        upload("Upload 1")
        until("ink not lost", lambda: not get("sending") and "failed" in get("note"))
        assert "USB web interface" in get("note") and (len(kitten.documents), len(kitten.versions)) == (count, versions), get("note")

    def drawing():
        until("projects", lambda: get("page") == "projects" and ready() and get("projects"))
        tap("Biology seminar")
        until("library", lambda: get("page") == "tablet" and len(get("library") or []) == 3)
        # ---- a new notebook opens in the tablet's own editor, and nothing is left lying over it
        tap("Draw")
        until("drawing page", lambda: get("page") == "drawings" and ready())
        shot("10-draw")
        tap("New notebook")
        until("editor", lambda: screen.property("appClosed"))
        assert opened() == ["legacydevice/window/main nb-1"], opened()
        assert screen.property("menuClosed") and screen.property("otherShrunk")
        kept = json.loads((store / "state.json").read_text(encoding="utf-8"))
        name = kept["notebooks"][0]["name"]
        assert kept["page"] == "drawings" and re.fullmatch(r"Drawing [\d-]+ [\d.]+", name), kept
        # ---- the app is opened again: same page, and the notebook can be sent
        (web / "pdf-nb-1").write_bytes(b"%PDF-1.7 handwriting")
        root.setProperty("notebooks", [])
        root.begin()
        until("back on the page", lambda: get("page") == "drawings" and len(get("notebooks") or []) == 1)
        until("quiet", ready)
        count = len(kitten.documents)
        upload("Upload")
        until("notebook sent", lambda: not get("sending") and "1 of 1 sent" in get("note"))
        made = kitten.documents[-1]
        assert len(kitten.documents) == count + 1 and made["title"] == f"playground/{name}.pdf", made
        assert kitten.assets[made["source_asset_id"]] == b"%PDF-1.7 handwriting"
        shot("11-notebooks")
        tap(name)  # write some more, send again: a version of the same file
        until("opened again", lambda: len(opened()) == 2 and not get("busy"))
        assert opened()[1] == opened()[0]
        upload("Upload")
        until("new version", lambda: len(kitten.versions) == 1 and not get("sending"))
        assert kitten.versions[-1][0] == made["id"] and len(kitten.documents) == count + 1
        # ---- a tablet update without these modules: a plain message, the app goes on
        shutil.rmtree(tmp / "qml/xofm")
        (tmp / "ui/Native.qml").write_text("import QtQuick\nimport gone.after.update\nItem {}\n")
        broken = QQuickView()
        broken.engine().addImportPath(str(tmp / "qml"))
        broken.setSource(QUrl.fromLocalFile(str(tmp / "screen.qml")))
        again = broken.rootObject().property("app")
        end = time.time() + 30
        while again.property("page") in ("start", "login") and time.time() < end:
            pause(50)
        again.go("drawings")
        assert again.property("page") == "drawings" and "does not let the app" in again.property("note"), again.property("note")

    {"account": account, "documents": documents, "drawing": drawing}[part]()
    ours = [p for p in problems if "/ui/" in p]
    if ours:
        sys.exit("QML warnings:\n" + "\n".join(dict.fromkeys(ours)))
    print(f"{part}: ok, {len(kitten.seen)} requests to the stand-in")


def walk_items(item):
    yield item
    for child in item.childItems():
        yield from walk_items(child)


if __name__ == "__main__":
    main()
