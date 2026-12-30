import QtQuick
import net.asivery.ApploadUtils

// The drawing sheet. Points are kept in sheet units (1000 x 1333), so a drawing does not depend on the screen.
// The surface is cut into tiles and only the tiles under the pen are repainted: e-ink then refreshes a small
// area and the line keeps up with the hand.
Rectangle {
    id: sheet
    color: "white"
    clip: true

    readonly property int unitsWide: 1000
    readonly property int unitsHigh: 1333
    readonly property real k: width / unitsWide
    property string tool: "pen"        // pen, marker, eraser
    property color ink: "#0b0f0d"
    property real size: 4
    property bool fingers: false       // the pen draws, the palm does not
    property var strokes: []
    property var undone: []
    property var done: []
    property var live: null
    readonly property bool drawing: live !== null || rubbing
    property bool rubbing: false
    signal edited

    readonly property int cols: 6
    readonly property int rows: 8
    readonly property int tileW: Math.ceil(width / cols)
    readonly property int tileH: Math.ceil(height / rows)

    function load(list) { strokes = list; undone = []; done = []; live = null; rubbing = false; repaint(null); }
    function change(next) { done = done.concat([strokes]).slice(-60); undone = []; strokes = next; edited(); }
    function undo() { if (done.length) { undone = undone.concat([strokes]); strokes = done[done.length - 1]; done = done.slice(0, -1); repaint(null); edited(); } }
    function redo() { if (undone.length) { done = done.concat([strokes]); strokes = undone[undone.length - 1]; undone = undone.slice(0, -1); repaint(null); edited(); } }
    function clear() { if (strokes.length) { change([]); repaint(null); } }

    function box(s) { // cached outside the stroke, which is saved as it is
        let a = 1e9, b = 1e9, c = -1e9, d = -1e9, w = 0;
        for (let i = 0; i < s.points.length; i += 3) {
            a = Math.min(a, s.points[i]); c = Math.max(c, s.points[i]);
            b = Math.min(b, s.points[i + 1]); d = Math.max(d, s.points[i + 1]);
            w = Math.max(w, s.points[i + 2]);
        }
        return [a - w, b - w, c + w, d + w];
    }
    function eachTile(area, action) { // area in units, null = everything
        for (let i = 0; i < tiles.count; i++) {
            const t = tiles.itemAt(i);
            if (!t) continue;
            if (area && (area[2] * k < t.x || area[0] * k > t.x + t.width || area[3] * k < t.y || area[1] * k > t.y + t.height)) continue;
            action(t);
        }
    }
    function repaint(area) { eachTile(area, function (t) { t.whole = true; t.fresh = []; t.requestPaint(); }); }

    function begin(x, y, w) {
        live = { tool: tool, color: String(ink), points: [x, y, w] };
        const piece = { tool: live.tool, color: live.color, points: [x, y, w] };
        eachTile(box(piece), function (t) { t.fresh.push(piece); t.requestPaint(); });
    }
    function extend(x, y, w) {
        const p = live.points, n = p.length;
        if (Math.abs(p[n - 3] - x) + Math.abs(p[n - 2] - y) < 1.2) return;
        const piece = { tool: live.tool, color: live.color, points: [p[n - 3], p[n - 2], p[n - 1], x, y, w] };
        p.push(x, y, w);
        eachTile(box(piece), function (t) { t.fresh.push(piece); t.requestPaint(); });
    }
    function finish() {
        if (!live) return;
        const s = live;
        live = null;
        change(strokes.concat([s]));
    }
    function near(s, x, y, r) {
        const p = s.points;
        if (p.length === 3) return Math.hypot(p[0] - x, p[1] - y) < r + p[2];
        for (let i = 3; i < p.length; i += 3) {
            const ax = p[i - 3], ay = p[i - 2], dx = p[i] - ax, dy = p[i + 1] - ay, l = dx * dx + dy * dy;
            const t = l ? Math.max(0, Math.min(1, ((x - ax) * dx + (y - ay) * dy) / l)) : 0;
            if (Math.hypot(ax + t * dx - x, ay + t * dy - y) < r + p[i + 2] / 2) return true;
        }
        return false;
    }
    function rub(x, y) { // takes away whole lines
        const r = 12, gone = [];
        const left = strokes.filter(function (s) {
            const b = box(s);
            if (x < b[0] - r || x > b[2] + r || y < b[1] - r || y > b[3] + r || !near(s, x, y, r)) return true;
            gone.push(b);
            return false;
        });
        if (gone.length) { change(left); gone.forEach(repaint); }
    }

    function paint(ctx, s) {
        const p = s.points;
        ctx.globalCompositeOperation = s.tool === "marker" ? "qt-darken" : "source-over"; // text stays readable
        ctx.strokeStyle = s.color;
        ctx.lineCap = "round"; ctx.lineJoin = "round";
        if (p.length === 3) {
            ctx.lineWidth = p[2]; ctx.beginPath(); ctx.moveTo(p[0], p[1]); ctx.lineTo(p[0] + 0.1, p[1]); ctx.stroke();
            return;
        }
        for (let i = 3; i < p.length; i += 3) {
            ctx.lineWidth = Math.max(0.25, Math.round((p[i - 1] + p[i + 2]) * 2) / 4);
            ctx.beginPath(); ctx.moveTo(p[i - 3], p[i - 2]); ctx.lineTo(p[i], p[i + 1]); ctx.stroke();
        }
    }

    Repeater {
        id: tiles
        model: sheet.cols * sheet.rows
        delegate: Canvas {
            property bool whole: true
            property var fresh: []
            x: (index % sheet.cols) * sheet.tileW
            y: Math.floor(index / sheet.cols) * sheet.tileH
            width: sheet.tileW
            height: sheet.tileH
            renderTarget: Canvas.Image
            renderStrategy: Canvas.Immediate
            onCanvasSizeChanged: { whole = true; requestPaint(); }
            onPaint: {
                const ctx = getContext("2d");
                ctx.resetTransform();
                let list = fresh;
                if (whole) {
                    ctx.globalCompositeOperation = "source-over";
                    ctx.fillStyle = "#ffffff"; ctx.fillRect(0, 0, width, height);
                    const a = x / sheet.k, b = y / sheet.k, c = (x + width) / sheet.k, d = (y + height) / sheet.k;
                    list = sheet.strokes.concat(sheet.live ? [sheet.live] : []).filter(function (s) {
                        const q = sheet.box(s);
                        return q[2] >= a && q[0] <= c && q[3] >= b && q[1] <= d;
                    });
                }
                ctx.translate(-x, -y); ctx.scale(sheet.k, sheet.k);
                for (let i = 0; i < list.length; i++) sheet.paint(ctx, list[i]);
                whole = false; fresh = [];
            }
        }
    }

    PointHandler {
        id: pen
        // some tablet Qt builds report the pen as a mouse; touch never does, so the palm is ignored either way
        acceptedDevices: sheet.fingers ? PointerDevice.AllDevices : PointerDevice.Stylus | PointerDevice.Mouse
        property bool started: false
        function step() {
            const x = Math.round(Math.max(0, Math.min(sheet.unitsWide, point.position.x / sheet.k)) * 10) / 10;
            const y = Math.round(Math.max(0, Math.min(sheet.unitsHigh, point.position.y / sheet.k)) * 10) / 10;
            if (sheet.rubbing) { sheet.rub(x, y); return; }
            const pen = point.device && point.device.type === PointerDevice.Stylus;
            const press = pen && point.pressure > 0 ? 0.5 + point.pressure : 1;
            const w = Math.round((sheet.tool === "marker" ? sheet.size * 6 : sheet.size * press) * 10) / 10;
            if (sheet.live) sheet.extend(x, y, w); else sheet.begin(x, y, w);
        }
        onActiveChanged: {
            if (active) { started = true; sheet.rubbing = (point.device && point.device.pointerType === PointerDevice.Eraser) || sheet.tool === "eraser"; step(); }
            else { started = false; sheet.finish(); sheet.rubbing = false; }
        }
        onPointChanged: if (active && started) step()
    }

    DisplayMethodArea { anchors.fill: parent; displayMethod: DisplayMethodArea.Fast }
}
