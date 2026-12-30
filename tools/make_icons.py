"""Draw the SmartKitten app's icons: .venv\\Scripts\\python tools/make_icons.py [SK-Logo.png]

Same outlines as the web board (BoardShellIcon). They are PNG because not every tablet Qt build reads SVG.
name.png is ink, name-w.png is white; file kinds have the web's colours.
"""
import os
import sys
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
from PySide6.QtCore import QByteArray, QRectF, Qt  # noqa: E402
from PySide6.QtGui import QColor, QGuiApplication, QImage, QPainter  # noqa: E402
from PySide6.QtSvg import QSvgRenderer  # noqa: E402

APP = Path(__file__).resolve().parent.parent / "apps/smartkitten"
INK, WHITE = "#0b0f0d", "#ffffff"
FOLDER = '<path d="M3.5 7.5A2.5 2.5 0 0 1 6 5h4l2 2h6A2.5 2.5 0 0 1 20.5 9.5v7A2.5 2.5 0 0 1 18 19H6a2.5 2.5 0 0 1-2.5-2.5v-9Z"/><path d="M3.5 10h17"/>'
PDF = '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8l-6-6Zm0 0v6h6M8 13h8M8 17h5"/>'
NOTE = '<path d="M14 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v9l-7 7Zm0 0v-7h7M7 8h10M7 12h4"/>'
IMAGE = '<rect x="3" y="4" width="18" height="16" rx="2.5"/><circle cx="8.5" cy="9.5" r="1.6"/><path d="m4 18 5.5-5 3.5 3 3-2.5 4.5 4"/>'
UNDO = '<path d="M8 5 4 9l4 4"/><path d="M4 9h10a5.5 5.5 0 0 1 0 11h-3"/>'
EYE = '<path d="M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12Z"/><circle cx="12" cy="12" r="2.8"/>'
ICONS = {
    "folder": FOLDER, "pdf": PDF, "note": NOTE, "image": IMAGE, "eye": EYE,
    "file": '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8l-6-6Zm0 0v6h6"/>',
    "eye-off": EYE + '<path d="M5 5l14 14"/>',
    "tablet": '<rect x="4" y="3" width="16" height="18" rx="3"/><path d="M9 17h6M9 13.5l5-5 2 2-5 5H9v-2Z"/>',
    "upload": '<path d="M7 3h7l5 5v13H7z"/><path d="M14 3v6h5"/><path d="M12 17V9"/><path d="M9 12l3-3 3 3"/>',
    "close": '<path d="m6.5 6.5 11 11M17.5 6.5l-11 11"/>',
    "check": '<path d="m5.5 12.5 4 4 9-9"/>',
    "plus": '<path d="M12 5v14M5 12h14"/>',
    "left": '<path d="M15 5.5 8.5 12l6.5 6.5"/>', "right": '<path d="M9 5.5 15.5 12 9 18.5"/>',
    "arrow": '<path d="M5 12h14M13 6l6 6-6 6"/>',
    "user": '<circle cx="12" cy="8" r="4"/><path d="M4.5 20.5a7.5 7.5 0 0 1 15 0"/>',
    "pen": '<path d="m4 20 1-4.5L16.5 4a2 2 0 0 1 2.8 0l.7.7a2 2 0 0 1 0 2.8L8.5 19 4 20Z"/><path d="m14.5 6 3.5 3.5"/>',
    "marker": '<path d="m9 14 7-10 5 3.5L14 17.5 9 14Z"/><path d="m9 14-1.5 4 2.5 1.5 4-2"/><path d="M3 21h9"/>',
    "eraser": '<path d="m4 14.5 9-9a2 2 0 0 1 2.8 0l3.7 3.7a2 2 0 0 1 0 2.8L12 19.5H8.5L4 15.500Z"/><path d="m9 9.500 6.500 6.500M8 19.500h12"/>',
    "undo": UNDO, "redo": f'<g transform="matrix(-1 0 0 1 24 0)">{UNDO}</g>',
    "trash": '<path d="M4.500 7h15M9.500 7V4.500h5V7M6.500 7l1 13h9l1-13M10 11v5.500M14 11v5.500"/>',
    "refresh": '<path d="M19.500 12a7.500 7.500 0 1 1-2.200-5.300L20 9.500"/><path d="M20 4.500v5h-5"/>',
}
KINDS = {"folder": "#b8860b", "pdf": "#d0402f", "note": "#6552c9", "image": "#0c9a5e"}


def draw(body, colour, path, size=96):
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="{colour}" '
           f'stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">{body}</svg>')
    image = QImage(size, size, QImage.Format.Format_ARGB32)
    image.fill(Qt.GlobalColor.transparent)
    painter = QPainter(image)
    QSvgRenderer(QByteArray(svg.encode())).render(painter)
    painter.end()
    image.save(str(path))


def logo(source):
    picture = QImage(source).scaled(300, 300, Qt.AspectRatioMode.KeepAspectRatio, Qt.TransformationMode.SmoothTransformation)
    picture.save(str(APP / "ui/logo.png"))
    # the launcher tile
    tile = QImage(256, 256, QImage.Format.Format_ARGB32)
    tile.fill(Qt.GlobalColor.transparent)
    painter = QPainter(tile)
    painter.setRenderHints(QPainter.RenderHint.Antialiasing | QPainter.RenderHint.SmoothPixmapTransform)
    painter.setPen(Qt.PenStyle.NoPen)
    painter.setBrush(QColor("#ffffff"))
    painter.drawRoundedRect(QRectF(4, 4, 248, 248), 48, 48)
    pen = painter.pen()
    pen.setStyle(Qt.PenStyle.SolidLine)
    pen.setColor(QColor(INK))
    pen.setWidth(7)
    painter.setPen(pen)
    painter.setBrush(Qt.BrushStyle.NoBrush)
    painter.drawRoundedRect(QRectF(7, 7, 242, 242), 46, 46)
    height = 190
    width = height * picture.width() / picture.height()
    painter.drawImage(QRectF((256 - width) / 2, 33, width, height), picture)
    painter.end()
    tile.save(str(APP / "icon.png"))


def main():
    app = QGuiApplication(sys.argv[:1])  # noqa: F841
    out = APP / "ui/icons"
    out.mkdir(parents=True, exist_ok=True)
    for name, body in ICONS.items():
        draw(body, INK, out / f"{name}.png")
        draw(body, WHITE, out / f"{name}-w.png")
        if name in KINDS:
            draw(body, KINDS[name], out / f"{name}-c.png")
    if len(sys.argv) > 1:
        logo(sys.argv[1])
    files = ["ui/logo.png"] + sorted(f"ui/icons/{p.name}" for p in out.glob("*.png"))
    code = sorted(f"ui/{p.name}" for p in (APP / "ui").iterdir() if p.suffix in (".qml", ".js"))
    (APP / "application.qrc").write_text("<RCC>\n    <qresource>\n" + "".join(
        f"        <file>{f}</file>\n" for f in code + files) + "    </qresource>\n</RCC>\n", newline="\n")


main()
