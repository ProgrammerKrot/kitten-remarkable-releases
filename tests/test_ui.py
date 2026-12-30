"""Open KittyCat in a real Qt window (offscreen) against a fake tablet API and walk through Update.

A broken main.qml would take the Update button away with it, so release.py runs this first.
"""
import json
import os
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
os.environ.setdefault("QT_QUICK_BACKEND", "software")
from PySide6.QtCore import Property, QObject, QTimer, QUrl, Slot  # noqa: E402
from PySide6.QtGui import QGuiApplication  # noqa: E402
from PySide6.QtQml import qmlRegisterSingletonType, qmlRegisterType  # noqa: E402
from PySide6.QtQuick import QQuickView  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
state = {"version": "1.0.0", "latest": "", "notes": "", "state": "", "msg": "", "prev": "no"}
actions = []
launched = []
restarts = []


class Api(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/update/act?a="):
            action = self.path.split("=")[1]
            actions.append(action)
            if action == "check":
                state.update(latest="1.0.1", notes="Test notes", state="available", msg="Version 1.0.1 is available")
            elif action == "apply":
                state.update(version="1.0.1", state="done", msg="Updated to 1.0.1.", prev="yes")
            reply = {"ok": True}
        elif self.path == "/power?act=restart-ui":
            restarts.append(self.path)
            reply = {"ok": True}
        else:
            reply = {"/update": state, "/apps": [], "/ext": [], "/status": {"os": "test", "battery": "50"}}.get(self.path, {})
        body = json.dumps(reply).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class CommandExecutor(QObject):
    @Slot(str, list)
    def executeCommand(self, program, args):
        pass


class AppLoadLauncher(QObject):
    @Slot(str, list, "QVariantMap", bool)
    def launchApplication(self, app, args, env, window):
        launched.append(app)


class AppLoadLibrary(QObject):
    @Property(list, constant=True)
    def applications(self):
        return [{"id": "kittycat"}, {"id": "known"}]


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 8750), Api)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    app = QGuiApplication(sys.argv[:1])
    qmlRegisterType(CommandExecutor, "net.asivery.CommandExecutor", 1, 0, "CommandExecutor")
    qmlRegisterSingletonType(AppLoadLauncher, "net.asivery.AppLoad", 1, 0, "AppLoadLauncher")
    qmlRegisterType(AppLoadLibrary, "net.asivery.AppLoad", 1, 0, "AppLoadLibrary")
    view = QQuickView()
    problems = []
    view.engine().warnings.connect(lambda ws: problems.extend(w.toString() for w in ws))
    view.setResizeMode(QQuickView.ResizeMode.SizeRootObjectToView)
    view.resize(810, 1080)
    view.setSource(QUrl.fromLocalFile(str(ROOT / "apps/kittycat/ui/main.qml")))
    if view.status() != QQuickView.Status.Ready:
        sys.exit("main.qml does not load:\n" + "\n".join(e.toString() for e in view.errors()))
    view.show()
    root = view.rootObject()
    shots = Path(sys.argv[1]) if len(sys.argv) > 1 else None
    pages = ["home", "files", "docs", "term", "kitten", "tasks", "shots", "logs", "screen", "net", "ext", "sys", "upd"]

    def update():
        value = root.property("upd")
        return value.toVariant() if hasattr(value, "toVariant") else value

    def wait(ms):
        from PySide6.QtCore import QEventLoop
        loop = QEventLoop()
        QTimer.singleShot(ms, loop.quit)
        loop.exec()

    def shot(name):
        if shots:
            view.grabWindow().save(str(shots / f"{name}.png"))

    for page in pages:
        root.go(page)
        wait(150)
        assert root.property("page") == page
        shot(page)
    wait(2000)
    assert update()["state"] == "available" and not root.property("updBusy"), update()
    shot("upd-available")
    root.updAct("apply")
    wait(2000)
    assert update()["version"] == "1.0.1" and update()["state"] == "done", update()
    shot("upd-done")
    assert actions == ["check", "apply"], actions
    root.go("home")
    root.launch("known", "Known app")
    assert launched == ["known"] and "Opening" in root.property("note")
    root.launch("fresh", "Fresh app")  # installed after AppLoad read its list
    wait(200)
    assert launched == ["known"] and not restarts and "Fresh app is new" in root.property("note")
    shot("new-app")
    root.launch("fresh", "Fresh app")
    wait(500)
    assert launched == ["known"] and len(restarts) == 1
    ours = [p for p in problems if "main.qml" in p]
    if ours:
        sys.exit("QML warnings:\n" + "\n".join(ours))
    print("UI test passed:", len(pages), "pages, update flow ok")


main()
