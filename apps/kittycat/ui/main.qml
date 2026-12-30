import QtQuick
import net.asivery.CommandExecutor 1.0
import net.asivery.AppLoad 1.0

// KittyCat 2 - app launcher for the reMarkable Paper Pro (AppLoad app).
// Every tile is a small app. The UI never runs commands itself: it talks to the KittyCat daemon
// (device/kcd.sh, http://127.0.0.1:8750) with asynchronous requests, so the tablet cannot freeze.
// The only synchronous call is "start the daemon" when it is offline, and that returns instantly.

Rectangle {
    id: root
    anchors.fill: parent
    color: "white"

    objectName: "kittycat"             // the SmartKitten app closes this menu by it when a notebook opens
    signal close
    function unloading() {}

    readonly property real u: Math.max(width, 600) / 100
    readonly property string base: "http://127.0.0.1:8750"
    readonly property color ink: "black"
    readonly property color dim: "#555555"
    readonly property color pale: "#e6e6e6"

    property string page: "home"
    property string note: ""
    property string armed: ""
    property bool offline: false
    property var st: ({})

    CommandExecutor { id: cmd }
    AppLoadLibrary { id: library }

    // ------------------------------------------------------------------ plumbing
    function api(path, cb, body) {
        var x = new XMLHttpRequest();
        var done = false;
        x.onreadystatechange = function () {
            if (x.readyState !== 4 || done) return;
            done = true;
            if (x.status === 200) { offline = false; cb(x.responseText, ""); }
            else if (x.status === 0) { offline = true; cb(null, "service offline"); }
            else cb(null, x.status + " " + x.responseText);
        };
        x.open(body === undefined ? "GET" : "POST", base + path);
        x.timeout = 40000;
        x.ontimeout = function () { if (!done) { done = true; cb(null, "timeout"); } };
        if (body === undefined) x.send(); else x.send(body);
    }
    function jget(path, cb, body) {
        api(path, function (t, e) {
            if (t === null) { cb(null, e); return; }
            try { cb(JSON.parse(t), ""); } catch (ex) { cb(null, "bad reply"); }
        }, body);
    }
    function enc(s) { return encodeURIComponent(s); }
    function say(t) { note = t; armed = ""; }
    function guarded(key, text, action) {
        if (armed === key) { armed = ""; note = ""; action(); }
        else { armed = key; note = text || "Tap again to confirm"; }
    }
    function startService() {
        say("Starting service...");
        cmd.executeCommand("/bin/sh", ["-c", "setsid /home/root/kittycat/kc-start.sh </dev/null >/dev/null 2>&1 &"]);
        retry.start();
    }
    Timer { id: retry; interval: 2500; onTriggered: { refreshStatus(); } }
    function sizeText(n) {
        if (n < 1024) return n + " B";
        if (n < 1048576) return (n / 1024).toFixed(1) + " K";
        return (n / 1048576).toFixed(1) + " M";
    }
    function fmtUp(sec) {
        var s = parseInt(sec), d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
        return (d > 0 ? d + "d " : "") + h + "h " + m + "m";
    }
    function sortItems(a) {
        return a.slice().sort(function (p, q) {
            if (p.d !== q.d) return p.d ? -1 : 1;
            return p.n.toLowerCase() < q.n.toLowerCase() ? -1 : 1;
        });
    }
    function go(p) { page = p; note = ""; armed = ""; kbOpen = false; if (p === "files" && fileItems.length === 0) lsDir(cwd); if (p === "docs") loadDocs(); if (p === "screen") loadScreen(); if (p === "ext") loadExt(); if (p === "net" || p === "sys") refreshStatus(); if (p === "ai") loadLlm(); if (p === "web" && webUrl === "") webGo("https://en.wikipedia.org/wiki/Main_Page"); if (p === "kitten") loadKitten(); if (p === "tasks") loadTasks(); if (p === "shots") loadShots(); if (p === "logs") loadLogs(""); if (p === "upd") updAct("check"); }
    function back() {
        if (kbOpen) { kbOpen = false; return; }
        if (page === "view") page = "files"; else if (page === "shot1") page = "shots"; else if (page === "home") close(); else go("home");
    }

    // ------------------------------------------------------------------ status / launcher
    property var apps: []
    function refreshStatus() {
        jget("/status", function (o, e) {
            if (o) { st = o; if (note === "Starting service...") note = ""; }
            else if (e === "service offline" && note === "") note = "";
        });
    }
    function loadApps() {
        jget("/apps", function (o, e) {
            if (o) apps = o.filter(function (a) { return a.id !== "kittycat"; });
        });
    }
    // AppLoad reads its list of apps when the UI starts, and ignores a launch of an app that is not on it
    function launch(id, name) {
        for (var i = 0; i < library.applications.length; i++) if (library.applications[i].id === id) {
            say("Opening " + name + "...");
            AppLoadLauncher.launchApplication(id, [], {}, false);
            return;
        }
        guarded("new:" + id, name + " is new. Tap it again to restart the screen once, then open it.", function () {
            say("Restarting the screen...");
            jget("/power?act=restart-ui", function (o, e) { if (!o) say("Restart failed: " + e); });
        });
    }
    Component.onCompleted: { refreshStatus(); loadApps(); }

    // ------------------------------------------------------------------ on-screen keyboard
    property bool kbOpen: false
    property string kbTitle: ""
    property string kbText: ""
    property bool kbShift: false
    property bool kbSym: false
    property var kbDone: null
    function ask(title, initial, cb) { kbTitle = title; kbText = initial || ""; kbDone = cb; kbShift = false; kbSym = false; kbOpen = true; }
    readonly property var rowsAbc: ["1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm-_."]
    readonly property var rowsSym: ["!@#$%^&*()", "~`|\\/:;\"'", "<>[]{}=+?", ",.-_ /*#"]

    // ------------------------------------------------------------------ reusable pieces
    component Btn: Rectangle {
        id: b
        property string label: ""
        property bool on: false
        property bool big: false
        signal tapped
        width: Math.max(t.implicitWidth + root.u * 3, root.u * 8)
        height: root.u * (big ? 7.5 : 6)
        color: (ma.pressed || on) ? root.ink : "white"
        border.color: root.ink
        border.width: Math.max(2, root.u * 0.25)
        radius: root.u * 0.8
        Text {
            id: t
            anchors.centerIn: parent
            text: b.label
            font.pixelSize: root.u * 2.4
            color: (ma.pressed || b.on) ? "white" : root.ink
        }
        MouseArea { id: ma; anchors.fill: parent; onClicked: b.tapped() }
    }
    component Row2: Rectangle {
        id: r
        property string title: ""
        property string sub: ""
        property string rtext: ""
        property bool sel: false
        signal tapped
        width: parent ? parent.width : 100
        height: root.u * 6.4
        color: (ma2.pressed || sel) ? root.pale : "white"
        Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: "#bbbbbb" }
        Text {
            anchors { left: parent.left; leftMargin: root.u * 2; right: rt.left; rightMargin: root.u; verticalCenter: parent.verticalCenter }
            text: r.title + (r.sub ? "   " + r.sub : "")
            elide: Text.ElideMiddle
            font.pixelSize: root.u * 2.5
            color: root.ink
        }
        Text { id: rt; anchors { right: parent.right; rightMargin: root.u * 2; verticalCenter: parent.verticalCenter } text: r.rtext; font.pixelSize: root.u * 2.1; color: root.dim }
        MouseArea { id: ma2; anchors.fill: parent; onClicked: r.tapped() }
    }
    component Pager: Row {
        id: pg
        property int count: 0
        property int per: 10
        property int idx: 0
        spacing: root.u
        function pages() { return Math.max(1, Math.ceil(count / per)); }
        Btn { label: "|<"; onTapped: pg.idx = 0 }
        Btn { label: "Page up"; onTapped: pg.idx = Math.max(0, pg.idx - 1) }
        Text { text: (pg.idx + 1) + " / " + pg.pages(); font.pixelSize: root.u * 2.4; anchors.verticalCenter: parent.verticalCenter }
        Btn { label: "Page down"; onTapped: pg.idx = Math.min(pg.pages() - 1, pg.idx + 1) }
        Btn { label: ">|"; onTapped: pg.idx = pg.pages() - 1 }
    }

    // ------------------------------------------------------------------ header
    Rectangle {
        id: head
        width: parent.width
        height: root.u * 8.5
        color: "white"
        Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: root.u * 0.3; color: root.ink }
        Btn { anchors { left: parent.left; leftMargin: root.u * 2; verticalCenter: parent.verticalCenter } label: page === "home" ? "Close" : "< Back"; onTapped: root.back() }
        Text {
            anchors.centerIn: parent
            text: ({ home: "KittyCat", files: "Files", view: "Viewer", docs: "Documents", term: "Terminal", web: "Browser", ai: "Assistant (offline)", kitten: "Send to Kitten", tasks: "Tasks", shots: "Screenshots", logs: "Logs", screen: "Screen", net: "Network", ext: "Extensions", sys: "System", upd: "Update" })[page]
            font { pixelSize: root.u * 3.4; bold: true }
        }
        Text {
            anchors { right: parent.right; rightMargin: root.u * 2; verticalCenter: parent.verticalCenter }
            text: (st.battery && st.battery !== "0") ? st.battery + " %" : ""
            font.pixelSize: root.u * 2.4
        }
    }
    // status / confirmation line + offline banner
    Rectangle {
        id: bar
        anchors.top: head.bottom
        width: parent.width
        height: (offline || note !== "") ? root.u * 6.5 : 0
        visible: height > 0
        color: offline ? root.ink : root.pale
        Text {
            anchors { left: parent.left; leftMargin: root.u * 2; right: sbtn.left; rightMargin: root.u; verticalCenter: parent.verticalCenter }
            text: offline ? "KittyCat service is offline" : note
            elide: Text.ElideRight
            color: offline ? "white" : root.ink
            font.pixelSize: root.u * 2.3
        }
        Btn { id: sbtn; visible: offline; anchors { right: parent.right; rightMargin: root.u; verticalCenter: parent.verticalCenter } label: "Start"; onTapped: root.startService() }
    }
    Item {
        id: body
        anchors { top: bar.bottom; left: parent.left; right: parent.right; bottom: parent.bottom }
        clip: true

        // ============================================================== HOME (launcher)
        Item {
            anchors.fill: parent
            visible: page === "home"
            readonly property var tiles: {
                var t = [
                    { id: "files", name: "Files", g: "/" },
                    { id: "docs", name: "Documents", g: "PDF" },
                    { id: "term", name: "Terminal", g: ">_" },
                    { id: "web", name: "Browser", g: "www" },
                    { id: "ai", name: "Assistant", g: "AI" },
                    { id: "kitten", name: "Send to Kitten", g: "=^.^=" },
                    { id: "tasks", name: "Tasks", g: "%" },
                    { id: "shots", name: "Screenshots", g: "[o]" },
                    { id: "logs", name: "Logs", g: "log" },
                    { id: "screen", name: "Screen", g: "[ ]" },
                    { id: "net", name: "Network", g: "~" },
                    { id: "ext", name: "Extensions", g: "+" },
                    { id: "sys", name: "System", g: "*" },
                    { id: "upd", name: "Update", g: "^" }
                ];
                for (var i = 0; i < apps.length; i++) t.push({ id: "app:" + apps[i].id, name: apps[i].name, g: "A" });
                return t;
            }
            Grid {
                anchors { top: parent.top; topMargin: root.u * 4; horizontalCenter: parent.horizontalCenter }
                columns: 4
                spacing: root.u * 2
                Repeater {
                    model: parent.parent.tiles
                    delegate: Item {
                        width: root.u * 22; height: root.u * 24
                        Rectangle {
                            id: ic
                            width: root.u * 16; height: width
                            anchors.horizontalCenter: parent.horizontalCenter
                            radius: root.u * 3
                            color: tm.pressed ? root.ink : "white"
                            border { color: root.ink; width: root.u * 0.45 }
                            Text { anchors.centerIn: parent; text: modelData.g; font { pixelSize: root.u * (modelData.g.length > 2 ? 4.2 : 6.5); bold: true; family: "monospace" } color: tm.pressed ? "white" : root.ink }
                        }
                        Text { anchors { top: ic.bottom; topMargin: root.u * 1.2; horizontalCenter: parent.horizontalCenter } text: modelData.name; font.pixelSize: root.u * 2.4 }
                        MouseArea {
                            id: tm; anchors.fill: parent
                            onClicked: {
                                if (modelData.id.indexOf("app:") === 0) root.launch(modelData.id.substring(4), modelData.name);
                                else root.go(modelData.id);
                            }
                        }
                    }
                }
            }
            Text {
                anchors { bottom: parent.bottom; bottomMargin: root.u * 3; horizontalCenter: parent.horizontalCenter }
                text: st.os ? "reMarkable OS " + st.os + "   -   up " + fmtUp(st.uptime) + "   -   " + st.mem + " MB" : "waiting for service..."
                font.pixelSize: root.u * 2.2
                color: root.dim
            }
        }

        // ============================================================== FILES
        Item {
            id: filesPage
            anchors.fill: parent
            visible: page === "files"
            readonly property int per: Math.max(4, Math.floor((height - root.u * 33) / (root.u * 6.4)))
            Text { id: pathTxt; x: root.u * 2; y: root.u * 0.8; width: parent.width - root.u * 4; text: cwd; elide: Text.ElideLeft; font { pixelSize: root.u * 2.5; bold: true } }
            Flow {
                id: fbtns
                x: root.u * 2; y: root.u * 4.5; width: parent.width - root.u * 4; spacing: root.u
                Btn { label: "Up"; onTapped: { var p = cwd.replace(/\/[^\/]*$/, ""); lsDir(p === "" ? "/" : p); } }
                Btn { label: "Home"; onTapped: lsDir("/home/root") }
                Btn { label: "Root"; onTapped: lsDir("/") }
                Btn { label: "xochitl"; onTapped: lsDir("/home/root/.local/share/remarkable/xochitl") }
                Btn { label: "exports"; onTapped: lsDir("/home/root/exports") }
                Btn { label: "New dir"; onTapped: root.ask("New folder name", "", function (v) { fileOp("mkdir", cwd + "/" + v, ""); }) }
                Btn { label: "New file"; onTapped: root.ask("New file name", "", function (v) { fileOp("touch", cwd + "/" + v, ""); }) }
                Btn { label: "Reload"; onTapped: lsDir(cwd) }
            }
            Item {
                id: fl
                x: 0; y: root.u * 18.5; width: parent.width; height: filesPage.per * root.u * 6.4
                Column {
                    width: parent.width
                    Repeater {
                        model: fileItems.slice(fpg.idx * filesPage.per, (fpg.idx + 1) * filesPage.per)
                        delegate: Row2 {
                            title: (modelData.d ? "[ ] " : "") + modelData.n + (modelData.l ? "  -> " + modelData.l : "")
                            rtext: modelData.d ? "" : root.sizeText(modelData.s)
                            sel: selName === modelData.n
                            onTapped: {
                                if (modelData.d) { lsDir(cwd === "/" ? "/" + modelData.n : cwd + "/" + modelData.n); }
                                else { selName = modelData.n; }
                            }
                            // long dirs: also selectable through the action bar
                        }
                    }
                }
            }
            Pager { id: fpg; x: root.u * 2; y: fl.y + fl.height + root.u; count: fileItems.length; per: filesPage.per }
            Flow {
                x: root.u * 2; y: fpg.y + root.u * 7; width: parent.width - root.u * 4; spacing: root.u
                Text { visible: selName === "" && clipb.p === ""; text: "Tap a file to select it."; font.pixelSize: root.u * 2.3; color: root.dim; height: root.u * 6; verticalAlignment: Text.AlignVCenter }
                Btn { visible: selName !== ""; label: "Open"; onTapped: viewFile(cwd + "/" + selName) }
                Btn { visible: selName !== ""; label: "Rename"; onTapped: root.ask("Rename to", selName, function (v) { fileOp("mv", cwd + "/" + selName, cwd + "/" + v); }) }
                Btn { visible: selName !== ""; label: "Copy"; onTapped: { clipb = { p: cwd + "/" + selName, m: "cp" }; say("Copied. Go to a folder and tap Paste."); } }
                Btn { visible: selName !== ""; label: "Move"; onTapped: { clipb = { p: cwd + "/" + selName, m: "mv" }; say("Marked to move. Go to a folder and tap Paste."); } }
                Btn { visible: selName !== ""; label: armed === "rm" ? "Really delete?" : "Delete"; on: armed === "rm"; onTapped: root.guarded("rm", "Delete " + selName + "? Tap again.", function () { fileOp("rm", cwd + "/" + selName, ""); }) }
                Btn { visible: clipb.p !== ""; label: "Paste (" + clipb.m + ")"; onTapped: { var nm = clipb.p.replace(/.*\//, ""); fileOp(clipb.m, clipb.p, cwd + "/" + nm); clipb = { p: "", m: "" }; } }
            }
        }

        // ============================================================== VIEWER / EDITOR
        Item {
            id: viewPage
            anchors.fill: parent
            visible: page === "view"
            readonly property int per: Math.max(4, Math.floor((height - root.u * 23) / (root.u * 5.4)))
            Text { x: root.u * 2; y: root.u; width: parent.width - root.u * 4; text: vPath + (vDirty ? "  *" : ""); elide: Text.ElideLeft; font { pixelSize: root.u * 2.4; bold: true } }
            Flow {
                x: root.u * 2; y: root.u * 4.5; width: parent.width - root.u * 4; spacing: root.u
                Btn { label: "Edit"; on: vEdit; onTapped: { if (vSize > 24000) say("Too large to edit here (limit 24 KB)."); else vEdit = !vEdit; } }
                Btn { visible: vEdit; label: "Add line"; onTapped: root.ask("New line", "", function (v) { vLines.splice(vLines.length, 0, v); vLines = vLines.slice(); vDirty = true; vp.idx = vp.pages() - 1; }) }
                Btn { visible: vDirty; label: "Save"; onTapped: saveView() }
            }
            Item {
                id: vl
                x: 0; y: root.u * 12.5; width: parent.width; height: viewPage.per * root.u * 5.4
                Column {
                    width: parent.width
                    Repeater {
                        model: vLines.slice(vp.idx * viewPage.per, (vp.idx + 1) * viewPage.per)
                        delegate: Rectangle {
                            width: vl.width; height: root.u * 5.4
                            color: (vm.pressed && vEdit) ? root.pale : "white"
                            Text { anchors { left: parent.left; leftMargin: root.u * 2; right: parent.right; rightMargin: root.u; verticalCenter: parent.verticalCenter } text: modelData; elide: Text.ElideRight; font { pixelSize: root.u * 2.2; family: "monospace" } }
                            MouseArea {
                                id: vm; anchors.fill: parent
                                onClicked: {
                                    if (!vEdit) return;
                                    var gi = vp.idx * viewPage.per + index;
                                    root.ask("Edit line " + (gi + 1) + " (empty = delete line)", vLines[gi], function (v) {
                                        var a = vLines.slice();
                                        if (v === "") a.splice(gi, 1); else a[gi] = v;
                                        vLines = a; vDirty = true;
                                    });
                                }
                            }
                        }
                    }
                }
            }
            Pager { id: vp; x: root.u * 2; y: vl.y + vl.height + root.u; count: vLines.length; per: viewPage.per }
        }

        // ============================================================== DOCUMENTS
        Item {
            id: docsPage
            anchors.fill: parent
            visible: page === "docs"
            readonly property int per: Math.max(4, Math.floor((height - root.u * 33) / (root.u * 6.4)))
            Text { x: root.u * 2; y: root.u * 0.8; width: parent.width - root.u * 4; text: (docImport ? "Import folder: /home/root/import" : "Library  /  " + docTrail.map(function (t) { return t.name; }).join(" / ")); elide: Text.ElideLeft; font { pixelSize: root.u * 2.5; bold: true } }
            Flow {
                x: root.u * 2; y: root.u * 4.5; width: parent.width - root.u * 4; spacing: root.u
                Btn { label: "Up"; onTapped: { if (docTrail.length > 0) { docTrail = docTrail.slice(0, -1); loadDocs(); } } }
                Btn { label: "Library"; on: !docImport; onTapped: { docImport = false; loadDocs(); } }
                Btn { label: "Import PDF/EPUB"; on: docImport; onTapped: { docImport = true; loadImports(); } }
                Btn { label: "Reload"; onTapped: docImport ? loadImports() : loadDocs() }
            }
            Item {
                id: dl
                x: 0; y: root.u * 12.8; width: parent.width; height: docsPage.per * root.u * 6.4
                Column {
                    width: parent.width
                    Repeater {
                        model: docItems.slice(dpg.idx * docsPage.per, (dpg.idx + 1) * docsPage.per)
                        delegate: Row2 {
                            title: (modelData.d ? "[ ] " : "") + modelData.n
                            rtext: modelData.d ? "" : modelData.t
                            sel: docSel === modelData.id
                            onTapped: {
                                if (modelData.d) { docTrail = docTrail.concat([{ id: modelData.id, name: modelData.n }]); loadDocs(); }
                                else docSel = modelData.id;
                            }
                        }
                    }
                }
            }
            Pager { id: dpg; x: root.u * 2; y: dl.y + dl.height + root.u; count: docItems.length; per: docsPage.per }
            Flow {
                x: root.u * 2; y: dpg.y + root.u * 7; width: parent.width - root.u * 4; spacing: root.u
                Text { visible: docSel === ""; text: docImport ? "Tap a file to import it into the library." : "Tap a document to select it."; font.pixelSize: root.u * 2.3; color: root.dim; height: root.u * 6; verticalAlignment: Text.AlignVCenter }
                Btn { visible: docSel !== "" && !docImport; label: "Export PDF"; onTapped: exportDoc() }
                Btn { visible: docSel !== "" && !docImport; label: "Send to Kitten"; onTapped: { say("Sending to SmartKitten..."); jget("/kitten/act?a=send&id=" + enc(docSel), function (o, e) { say(o ? o.msg : e); }); } }
                Btn { visible: docSel !== "" && docImport; label: "Import now"; onTapped: importDoc() }
            }
        }

        // ============================================================== TERMINAL
        Item {
            id: termPage
            anchors.fill: parent
            visible: page === "term"
            readonly property int per: Math.max(6, Math.floor((height - root.u * 24) / (root.u * 3.1)))
            Text { x: root.u * 2; y: root.u * 0.8; width: parent.width - root.u * 4; text: termCwd + " $"; elide: Text.ElideLeft; font { pixelSize: root.u * 2.5; bold: true; family: "monospace" } }
            Rectangle {
                id: tout
                x: root.u * 2; y: root.u * 4.5; width: parent.width - root.u * 4; height: termPage.per * root.u * 3.1 + root.u
                border { color: root.ink; width: 2 }
                color: "white"
                Column {
                    x: root.u; y: root.u * 0.5; width: parent.width - root.u * 2
                    Repeater {
                        model: termView()
                        delegate: Text { width: parent.width; text: modelData; font { pixelSize: root.u * 2.3; family: "monospace" } height: root.u * 3.1; elide: Text.ElideRight }
                    }
                }
            }
            Flow {
                id: tb1
                x: root.u * 2; y: tout.y + tout.height + root.u; width: parent.width - root.u * 4; spacing: root.u
                Btn { label: "Command..."; big: true; on: false; onTapped: root.ask("$ " + termCwd, "", function (v) { termRun(v); }) }
                Btn { label: "Up"; onTapped: termOff = Math.min(Math.max(0, termLines.length - termPage.per), termOff + Math.max(3, termPage.per - 2)) }
                Btn { label: "Down"; onTapped: termOff = Math.max(0, termOff - Math.max(3, termPage.per - 2)) }
                Btn { label: "Clear"; onTapped: { termLines = []; termOff = 0; } }
                Btn { label: "Last cmd"; onTapped: root.ask("$ " + termCwd, termHist.length ? termHist[termHist.length - 1] : "", function (v) { termRun(v); }) }
            }
            Flow {
                x: root.u * 2; y: tb1.y + root.u * 8.5; width: parent.width - root.u * 4; spacing: root.u
                Repeater {
                    model: ["ls -la", "df -h", "free", "ps", "dmesg | tail -20", "ip a", "cat /etc/os-release", "journalctl -n 30 --no-pager"]
                    delegate: Btn { label: modelData; onTapped: termRun(modelData) }
                }
            }
        }

        // ============================================================== BROWSER (text mode)
        Item {
            id: webPage
            anchors.fill: parent
            visible: page === "web"
            readonly property int per: Math.max(6, Math.floor((height - root.u * 24) / (root.u * 3.1)))
            Text { x: root.u * 2; y: root.u * 0.6; width: parent.width - root.u * 4; text: (webLoading ? "Loading... " : "") + (webTitle || webUrl); elide: Text.ElideRight; font { pixelSize: root.u * 2.4; bold: true } }
            Text { x: root.u * 2; y: root.u * 3.6; width: parent.width - root.u * 4; text: webUrl; elide: Text.ElideMiddle; font.pixelSize: root.u * 1.9; color: root.dim }
            Flow {
                id: wb1
                x: root.u * 2; y: root.u * 6.4; width: parent.width - root.u * 4; spacing: root.u
                Btn { label: "Address / search"; onTapped: root.ask("URL or search words", "", function (v) { webGo(webNorm(v)); }) }
                Btn { label: "< Prev"; onTapped: webBack() }
                Btn { label: webLinksView ? "Page" : "Links (" + webLinks.length + ")"; on: webLinksView; onTapped: { webLinksView = !webLinksView; wpg.idx = 0; } }
                Btn { label: "Home"; onTapped: webGo("https://en.wikipedia.org/wiki/Main_Page") }
                Btn { label: "Reload"; onTapped: webGo(webUrl, true) }
            }
            Rectangle {
                id: wout
                visible: !webLinksView
                x: root.u * 2; y: root.u * 13.6; width: parent.width - root.u * 4; height: webPage.per * root.u * 3.1 + root.u
                border { color: root.ink; width: 2 }
                Column {
                    x: root.u; y: root.u * 0.5; width: parent.width - root.u * 2
                    Repeater {
                        model: webLines.slice(wpg.idx * webPage.per, (wpg.idx + 1) * webPage.per)
                        delegate: Text { width: parent.width; text: modelData; height: root.u * 3.1; elide: Text.ElideRight; font { pixelSize: root.u * 2.3; family: "monospace" } }
                    }
                }
            }
            Item {
                id: wlk
                visible: webLinksView
                x: 0; y: root.u * 13.6; width: parent.width; height: webPage.per * root.u * 3.1 + root.u
                Column {
                    width: parent.width
                    Repeater {
                        model: webLinks.slice(wpg.idx * Math.floor(webPage.per / 2), (wpg.idx + 1) * Math.floor(webPage.per / 2)).map(function (l, i) { return { n: wpg.idx * Math.floor(webPage.per / 2) + i, u: l }; })
                        delegate: Row2 {
                            title: "[" + (modelData.n + 1) + "] " + modelData.u
                            onTapped: webGo(modelData.u)
                        }
                    }
                }
            }
            Pager { id: wpg; x: root.u * 2; y: wout.y + wout.height + root.u; count: webLinksView ? webLinks.length : webLines.length; per: webLinksView ? Math.max(1, Math.floor(webPage.per / 2)) : webPage.per }
            Text { x: root.u * 2; y: wpg.y + root.u * 7; width: parent.width - root.u * 4; wrapMode: Text.Wrap; font.pixelSize: root.u * 2; color: root.dim; text: "Text-mode browser: pages are flattened to text. Links appear as [n]; open the Links list and tap one. No images, scripts or logins." }
        }

        // ============================================================== ASSISTANT (offline LLM)
        Item {
            id: aiPage
            anchors.fill: parent
            visible: page === "ai"
            readonly property int per: Math.max(6, Math.floor((height - root.u * 26) / (root.u * 3.1)))
            Text { x: root.u * 2; y: root.u * 0.6; width: parent.width - root.u * 4; elide: Text.ElideRight; font.pixelSize: root.u * 2.3; font.bold: true
                text: llm.installed !== "yes" ? "Not installed" : (llm.ready === "yes" ? "Ready - " + (llm.model || "local model") : (llm.running === "yes" ? "Loading the model..." : "Model is off")) + "   free RAM " + (llm.freeMB || "?") + " MB" }
            Flow {
                x: root.u * 2; y: root.u * 4; width: parent.width - root.u * 4; spacing: root.u
                Btn { label: "Ask..."; big: true; on: llm.ready === "yes"; onTapped: root.ask("Ask the assistant", "", function (v) { aiAsk(v); }) }
                Btn { label: llm.running === "yes" ? "Stop model" : "Start model"; big: true; onTapped: llmAct(llm.running === "yes" ? "stop" : "start") }
                Btn { label: "New chat"; big: true; onTapped: { aiMsgs = []; aiLines = []; apg.idx = 0; } }
            }
            Rectangle {
                id: aout
                x: root.u * 2; y: root.u * 12.8; width: parent.width - root.u * 4; height: aiPage.per * root.u * 3.1 + root.u
                border { color: root.ink; width: 2 }
                Column {
                    x: root.u; y: root.u * 0.5; width: parent.width - root.u * 2
                    Repeater {
                        model: aiLines.slice(apg.idx * aiPage.per, (apg.idx + 1) * aiPage.per)
                        delegate: Text { width: parent.width; text: modelData; height: root.u * 3.1; elide: Text.ElideRight; font { pixelSize: root.u * 2.3; family: "monospace" } }
                    }
                }
            }
            Pager { id: apg; x: root.u * 2; y: aout.y + aout.height + root.u; count: aiLines.length; per: aiPage.per }
            Text { x: root.u * 2; y: apg.y + root.u * 7; width: parent.width - root.u * 4; wrapMode: Text.Wrap; font.pixelSize: root.u * 2; color: root.dim; text: "A small model runs on the tablet itself, fully offline. Expect a few words per second, and simple answers: it can be wrong. Stop the model when you are done to free memory." }
        }

        // ============================================================== SMARTKITTEN
        Item {
            anchors.fill: parent
            visible: page === "kitten"
            Column {
                x: root.u * 3; y: root.u * 3; width: parent.width - root.u * 6; spacing: root.u * 2
                Text { width: parent.width; font { pixelSize: root.u * 4.2; bold: true } text: kit.handle ? "@" + kit.handle : "no handle yet" }
                Text { width: parent.width; wrapMode: Text.WrapAnywhere; font.pixelSize: root.u * 2.3; color: root.dim; text: "Platform: " + (kit.api || "?") }
                Text { width: parent.width; font.pixelSize: root.u * 2.6; text: "Receiving from the web: " + (kit.poll === "active" ? "ON (checks every 30 s)" : "OFF") }
                Flow {
                    width: parent.width; spacing: root.u
                    Btn { label: kit.poll === "active" ? "Stop receiving" : "Start receiving"; big: true; on: kit.poll === "active"; onTapped: kitAct(kit.poll === "active" ? "stop" : "start") }
                    Btn { label: "Check now"; big: true; onTapped: kitAct("once") }
                    Btn { label: "Refresh handle"; big: true; onTapped: kitAct("handle") }
                }
                Btn { label: "Start with KittyCat: " + (kit.boot === "on" ? "ON" : "off"); big: true; on: kit.boot === "on"; onTapped: kitAct(kit.boot === "on" ? "auto-off" : "auto-on") }
                Text { width: parent.width; wrapMode: Text.Wrap; font.pixelSize: root.u * 2.2; color: root.dim; text: "To send a document to the web: Documents > select it > Send to Kitten. It shows up under your @handle on the board." }
                Rectangle { width: parent.width; height: 2; color: root.ink }
                Text { width: parent.width; font { pixelSize: root.u * 2.3; bold: true } text: "Poller log" }
                Text { width: parent.width; wrapMode: Text.WrapAnywhere; font { pixelSize: root.u * 2; family: "monospace" } text: kit.log || "" }
            }
        }

        // ============================================================== TASKS
        Item {
            id: taskPage
            anchors.fill: parent
            visible: page === "tasks"
            readonly property int per: Math.max(4, Math.floor((height - root.u * 26) / (root.u * 6.4)))
            Flow {
                x: root.u * 2; y: root.u; width: parent.width - root.u * 4; spacing: root.u
                Btn { label: "Processes"; on: !taskSvc; onTapped: { taskSvc = false; loadTasks(); } }
                Btn { label: "Services"; on: taskSvc; onTapped: { taskSvc = true; loadTasks(); } }
                Btn { label: "Reload"; onTapped: loadTasks() }
            }
            Item {
                id: tl
                x: 0; y: root.u * 8.5; width: parent.width; height: taskPage.per * root.u * 6.4
                Column {
                    width: parent.width
                    Repeater {
                        model: taskItems.slice(tpg.idx * taskPage.per, (tpg.idx + 1) * taskPage.per)
                        delegate: Row2 {
                            title: modelData.t
                            rtext: modelData.r
                            sel: taskSel === modelData.k
                            onTapped: taskSel = modelData.k
                        }
                    }
                }
            }
            Pager { id: tpg; x: root.u * 2; y: tl.y + tl.height + root.u; count: taskItems.length; per: taskPage.per }
            Flow {
                x: root.u * 2; y: tpg.y + root.u * 7; width: parent.width - root.u * 4; spacing: root.u
                Text { visible: taskSel === ""; text: "Tap an entry to act on it."; font.pixelSize: root.u * 2.3; color: root.dim; height: root.u * 6; verticalAlignment: Text.AlignVCenter }
                Btn { visible: taskSel !== "" && !taskSvc; label: armed === "term" ? "Really stop?" : "Stop (TERM)"; on: armed === "term"; onTapped: root.guarded("term", "Stop PID " + taskSel + "? Tap again.", function () { jget("/kill?pid=" + taskSel + "&sig=15", function (o, e) { say(o ? (o.ok ? "Sent." : o.msg) : e); loadTasks(); }); }) }
                Btn { visible: taskSel !== "" && !taskSvc; label: armed === "kill" ? "Really kill?" : "Kill -9"; on: armed === "kill"; onTapped: root.guarded("kill", "Kill PID " + taskSel + "? Tap again.", function () { jget("/kill?pid=" + taskSel + "&sig=9", function (o, e) { say(o ? (o.ok ? "Killed." : o.msg) : e); loadTasks(); }); }) }
                Btn { visible: taskSel !== "" && taskSvc; label: "Restart"; onTapped: svcAct("restart") }
                Btn { visible: taskSel !== "" && taskSvc; label: "Stop"; onTapped: root.guarded("sstop", "Stop " + taskSel + "? Tap again.", function () { svcAct("stop"); }) }
                Btn { visible: taskSel !== "" && taskSvc; label: "Start"; onTapped: svcAct("start") }
                Btn { visible: taskSel !== "" && taskSvc; label: "Logs"; onTapped: { go("logs"); loadLogs(taskSel); } }
            }
        }

        // ============================================================== SCREENSHOTS
        Item {
            id: shotPage
            anchors.fill: parent
            visible: page === "shots"
            readonly property int per: Math.max(4, Math.floor((height - root.u * 26) / (root.u * 6.4)))
            Flow {
                x: root.u * 2; y: root.u; width: parent.width - root.u * 4; spacing: root.u
                Btn { label: "Take screenshot"; big: true; onTapped: { say("Capturing..."); jget("/shot", function (o, e) { say(o ? "Saved " + o.path : e); loadShots(); }); } }
                Btn { label: "Reload"; onTapped: loadShots() }
            }
            Text { x: root.u * 2; y: root.u * 9; text: "/home/root/screenshots  (BMP)"; font.pixelSize: root.u * 2; color: root.dim }
            Item {
                id: sl
                x: 0; y: root.u * 12; width: parent.width; height: shotPage.per * root.u * 6.4
                Column {
                    width: parent.width
                    Repeater {
                        model: shotItems.slice(spg.idx * shotPage.per, (spg.idx + 1) * shotPage.per)
                        delegate: Row2 {
                            title: modelData.n
                            rtext: root.sizeText(modelData.s)
                            onTapped: { shotFile = "/home/root/screenshots/" + modelData.n; page = "shot1"; }
                        }
                    }
                }
            }
            Pager { id: spg; x: root.u * 2; y: sl.y + sl.height + root.u; count: shotItems.length; per: shotPage.per }
            Text { x: root.u * 2; y: spg.y + root.u * 7.5; width: parent.width - root.u * 4; wrapMode: Text.Wrap; font.pixelSize: root.u * 2.2; color: root.dim; text: "Tap a screenshot to view it. Copy it off with scp, or http://<tablet-ip>:8751/get?path=...&t=<token> when sharing is on." }
        }
        Item {
            anchors.fill: parent
            visible: page === "shot1"
            Image { anchors.fill: parent; anchors.margins: root.u; source: page === "shot1" ? "file://" + shotFile : ""; fillMode: Image.PreserveAspectFit; sourceSize.width: 810; asynchronous: true }
            Btn { anchors { bottom: parent.bottom; right: parent.right; margins: root.u * 2 } label: armed === "shdel" ? "Really delete?" : "Delete"; on: armed === "shdel"
                onTapped: root.guarded("shdel", "Delete this screenshot? Tap again.", function () { jget("/op?op=rm&a=" + enc(shotFile) + "&b=", function () { page = "shots"; loadShots(); }); }) }
        }

        // ============================================================== LOGS
        Item {
            id: logPage
            anchors.fill: parent
            visible: page === "logs"
            readonly property int per: Math.max(6, Math.floor((height - root.u * 17) / (root.u * 3.1)))
            Text { x: root.u * 2; y: root.u * 0.8; width: parent.width - root.u * 4; text: logUnit ? "Logs: " + logUnit : "Logs: whole system"; font { pixelSize: root.u * 2.5; bold: true } }
            Rectangle {
                id: lout
                x: root.u * 2; y: root.u * 4.5; width: parent.width - root.u * 4; height: logPage.per * root.u * 3.1 + root.u
                border { color: root.ink; width: 2 }
                Column {
                    x: root.u; y: root.u * 0.5; width: parent.width - root.u * 2
                    Repeater {
                        model: logLines.slice(Math.max(0, logLines.length - logOff - logPage.per), Math.max(0, logLines.length - logOff))
                        delegate: Text { width: parent.width; text: modelData; height: root.u * 3.1; elide: Text.ElideRight; font { pixelSize: root.u * 2; family: "monospace" } }
                    }
                }
            }
            Flow {
                x: root.u * 2; y: lout.y + lout.height + root.u; width: parent.width - root.u * 4; spacing: root.u
                Btn { label: "Older"; onTapped: logOff = Math.min(Math.max(0, logLines.length - logPage.per), logOff + logPage.per - 2) }
                Btn { label: "Newer"; onTapped: logOff = Math.max(0, logOff - logPage.per + 2) }
                Btn { label: "Reload"; onTapped: loadLogs(logUnit) }
                Btn { label: "System"; onTapped: loadLogs("") }
                Btn { label: "xochitl"; onTapped: loadLogs("xochitl") }
                Btn { label: "Poller"; onTapped: loadLogs("kitten-poll") }
            }
        }

        // ============================================================== SCREEN
        Item {
            anchors.fill: parent
            visible: page === "screen"
            Column {
                x: root.u * 3; y: root.u * 3; width: parent.width - root.u * 6; spacing: root.u * 2
                Text { width: parent.width; wrapMode: Text.Wrap; font.pixelSize: root.u * 2.6; text: "Stream this screen to a browser on your PC or phone. No cable tools needed." }
                Rectangle { width: parent.width; height: 2; color: root.ink }
                Text { width: parent.width; font { pixelSize: root.u * 2.6; bold: true } text: "Local (this tablet)" }
                Text { width: parent.width; wrapMode: Text.WrapAnywhere; font { pixelSize: root.u * 2.3; family: "monospace" } text: "http://127.0.0.1:8750/stream\nhttp://127.0.0.1:8750/screen.bmp\nhttp://127.0.0.1:8750/fbinfo" }
                Text { width: parent.width; font { pixelSize: root.u * 2.6; bold: true } text: "Over Wi-Fi / USB (needs sharing on)" }
                Btn { label: st.share === "active" ? "Sharing: ON  (tap to stop)" : "Sharing: OFF  (tap to start)"; big: true; on: st.share === "active"
                    onTapped: jget("/svc?name=share&on=" + (st.share === "active" ? 0 : 1), function (o, e) { say(o ? o.msg : e); refreshStatus(); loadScreen(); }) }
                Text { visible: st.share === "active"; width: parent.width; wrapMode: Text.WrapAnywhere; font { pixelSize: root.u * 2.3; family: "monospace" }
                    text: shareUrls }
                Text { visible: st.share !== "active"; width: parent.width; wrapMode: Text.Wrap; font.pixelSize: root.u * 2.2; color: root.dim; text: "Sharing is off by default. When on, every request needs the secret token below; only the screen, status, the document library and /home/root/{exports,import,screenshots} are reachable. Turn it off when you are done." }
                Text { width: parent.width; font.pixelSize: root.u * 2.3; text: "Token: " + token }
                Btn { label: "New token"; onTapped: root.guarded("tok", "Tap again: invalidates the old token", function () { jget("/exec?cwd=/home/root", function (o, e) { token = ""; loadScreen(); }, "rm -f /home/root/kittycat/token"); }) }
                Text { width: parent.width; wrapMode: Text.WrapAnywhere; font { pixelSize: root.u * 2; family: "monospace" } color: root.dim
                    text: "From a PC:\ncurl -s -H 'Accept-Encoding: gzip' --compressed 'http://<tablet-ip>:8751/screen.bmp?t=<token>' -o shot.bmp\nmpv/ffplay: loop that curl, or open /stream in a browser." }
            }
        }

        // ============================================================== NETWORK
        Item {
            anchors.fill: parent
            visible: page === "net"
            Column {
                x: root.u * 3; y: root.u * 3; width: parent.width - root.u * 6; spacing: root.u * 2.2
                Text { width: parent.width; wrapMode: Text.Wrap; font.pixelSize: root.u * 2.4; color: root.dim; text: st.ips ? "Addresses: " + st.ips : "Addresses: ?" }
                Btn { label: "SSH over Wi-Fi: " + (st.sshWifi === "active" ? "ON" : "off"); big: true; on: st.sshWifi === "active"
                    onTapped: root.guarded("wifi", "Tap again to switch SSH over Wi-Fi " + (st.sshWifi === "active" ? "off" : "on"), function () { svc("wifi", st.sshWifi !== "active"); }) }
                Btn { label: "SSH over USB: " + (st.sshUsb === "active" ? "ON" : "off"); big: true; on: st.sshUsb === "active"
                    onTapped: root.guarded("usb", "Switching USB SSH " + (st.sshUsb === "active" ? "off" : "on") + " - tap again", function () { svc("usb", st.sshUsb !== "active"); }) }
                Btn { label: "System partition: " + (st.rootfs === "rw" ? "WRITABLE" : "read-only"); big: true; on: st.rootfs === "rw"
                    onTapped: root.guarded("rootfs", "Tap again to make / " + (st.rootfs === "rw" ? "read-only" : "WRITABLE"), function () { svc("rootfs", st.rootfs !== "rw"); }) }
                Text { width: parent.width; font.pixelSize: root.u * 2.4; text: "USB web interface (documents): " + (st.web === "on" ? "on" : "OFF - Settings > Storage") }
                Text { width: parent.width; font.pixelSize: root.u * 2.4; text: "Screen sharing: " + (st.share === "active" ? "on (port 8751)" : "off") }
            }
        }

        // ============================================================== EXTENSIONS
        Item {
            id: extPage
            anchors.fill: parent
            visible: page === "ext"
            readonly property int per: Math.max(4, Math.floor((height - root.u * 22) / (root.u * 6.4)))
            Text { x: root.u * 2; y: root.u; width: parent.width - root.u * 4; wrapMode: Text.Wrap; font.pixelSize: root.u * 2.2; color: root.dim; text: "xovi extensions load when the UI restarts. Core ones are locked." }
            Item {
                id: el
                x: 0; y: root.u * 8; width: parent.width; height: extPage.per * root.u * 6.4
                Column {
                    width: parent.width
                    Repeater {
                        model: extList.slice(epg.idx * extPage.per, (epg.idx + 1) * extPage.per)
                        delegate: Row2 {
                            title: modelData.name
                            rtext: modelData.core ? "core" : (modelData.active ? "ON" : "off")
                            sel: modelData.active
                            onTapped: {
                                if (modelData.core) { root.say("Core extension - locked."); return; }
                                jget("/ext?name=" + enc(modelData.name) + "&on=" + (modelData.active ? 0 : 1), function (o, e) { if (o) { extList = o; extDirty = true; } else root.say(e); });
                            }
                        }
                    }
                }
            }
            Pager { id: epg; x: root.u * 2; y: el.y + el.height + root.u; count: extList.length; per: extPage.per }
            Btn { visible: extDirty; x: root.u * 2; y: epg.y + root.u * 7.5; big: true; label: armed === "rst" ? "Really restart UI?" : "Apply: restart UI"; on: armed === "rst"; onTapped: root.guarded("rst", "UI restarts, this app closes. Tap again.", function () { jget("/power?act=restart-ui", function () {}); }) }
        }

        // ============================================================== UPDATE
        Item {
            anchors.fill: parent
            visible: page === "upd"
            Column {
                x: root.u * 3; y: root.u * 3; width: parent.width - root.u * 6; spacing: root.u * 2
                Text { width: parent.width; font { pixelSize: root.u * 4.2; bold: true } text: "Version " + (upd.version || "?") }
                Text { width: parent.width; wrapMode: Text.Wrap; font.pixelSize: root.u * 2.6; text: upd.msg || "" }
                Btn { visible: upd.state === "available" && !updBusy; big: true; on: true; label: "Update to " + upd.latest; onTapped: root.updAct("apply") }
                Btn { visible: !updBusy; big: true; label: "Check for updates"; onTapped: root.updAct("check") }
                Rectangle { width: parent.width; height: 2; color: root.ink }
                Text { visible: !!upd.notes; width: parent.width; font { pixelSize: root.u * 2.3; bold: true } text: "What is in " + upd.latest }
                Text { visible: !!upd.notes; width: parent.width; wrapMode: Text.Wrap; font.pixelSize: root.u * 2.3; text: upd.notes || "" }
                Btn { visible: upd.prev === "yes" && !updBusy; label: armed === "undo" ? "Really go back?" : "Go back to the previous version"; on: armed === "undo"; onTapped: root.guarded("undo", "Tap again to restore the previous version", function () { root.updAct("rollback"); }) }
                Text { width: parent.width; wrapMode: Text.Wrap; font.pixelSize: root.u * 2.2; color: root.dim; text: "Updates come from GitHub over Wi-Fi and are checked against our signature. The tablet does not reboot; the screen may go blank for a moment." }
            }
        }

        // ============================================================== SYSTEM
        Item {
            anchors.fill: parent
            visible: page === "sys"
            Column {
                x: root.u * 3; y: root.u * 3; width: parent.width - root.u * 6; spacing: root.u * 1.8
                Repeater {
                    model: [["OS", st.os], ["Uptime", st.uptime ? fmtUp(st.uptime) : ""], ["Memory (MB used/total)", st.mem], ["Storage (/home)", st.disk], ["Battery", st.battery ? st.battery + " %" : "n/a"], ["xovi", st.xovi], ["Root partition", st.rootfs]]
                    delegate: Text { width: parent.width; font.pixelSize: root.u * 2.6; text: modelData[0] + ":  " + (modelData[1] === undefined ? "?" : modelData[1]) }
                }
                Rectangle { width: parent.width; height: 2; color: root.ink }
                Btn { label: "Refresh"; onTapped: refreshStatus() }
                Btn { label: armed === "ui" ? "Really restart UI?" : "Restart UI (with xovi)"; big: true; on: armed === "ui"; onTapped: root.guarded("ui", "Closes this app. Tap again.", function () { jget("/power?act=restart-ui", function () {}); }) }
                Btn { label: armed === "stock" ? "Really switch?" : "Stock UI (no xovi)"; big: true; on: armed === "stock"; onTapped: root.guarded("stock", "UI restarts without extensions. Tap again.", function () { jget("/power?act=stock-ui", function () {}); }) }
                Btn { label: armed === "reboot" ? "Really reboot?" : "Reboot tablet"; big: true; on: armed === "reboot"; onTapped: root.guarded("reboot", "Tap again to reboot", function () { jget("/power?act=reboot", function () {}); }) }
                Btn { label: armed === "off" ? "Really power off?" : "Power off"; big: true; on: armed === "off"; onTapped: root.guarded("off", "Tap again to power off", function () { jget("/power?act=poweroff", function () {}); }) }
            }
        }
    }

    // ------------------------------------------------------------------ on-screen keyboard view
    Rectangle {
        id: kb
        visible: kbOpen
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: root.u * 66
        color: "white"
        border { color: root.ink; width: root.u * 0.4 }
        z: 50
        Text { x: root.u * 2; y: root.u * 1; width: parent.width - root.u * 4; text: kbTitle; font.pixelSize: root.u * 2.2; color: root.dim; elide: Text.ElideRight }
        Rectangle {
            x: root.u * 2; y: root.u * 4; width: parent.width - root.u * 4; height: root.u * 7
            border { color: root.ink; width: 2 }
            Text { anchors { left: parent.left; leftMargin: root.u; right: parent.right; rightMargin: root.u; verticalCenter: parent.verticalCenter } text: kbText + "|"; font { pixelSize: root.u * 3; family: "monospace" } elide: Text.ElideLeft; horizontalAlignment: Text.AlignRight }
        }
        Column {
            x: root.u * 1.5; y: root.u * 12.5; spacing: root.u * 0.8
            Repeater {
                model: kbSym ? rowsSym : rowsAbc
                delegate: Row {
                    id: krow
                    property string keys: modelData
                    spacing: root.u * 0.8
                    x: (kb.width - root.u * 3 - keys.length * root.u * 9.2 + root.u * 0.8) / 2
                    Repeater {
                        model: krow.keys.length
                        delegate: Rectangle {
                            width: root.u * 8.4; height: root.u * 7.6
                            radius: root.u * 0.8
                            color: km.pressed ? root.ink : "white"
                            border { color: root.ink; width: 2 }
                            Text { anchors.centerIn: parent; text: kbShift && !kbSym ? krow.keys[index].toUpperCase() : krow.keys[index]; font.pixelSize: root.u * 3.4; color: km.pressed ? "white" : root.ink }
                            MouseArea { id: km; anchors.fill: parent; onClicked: kbText += (kbShift && !kbSym ? krow.keys[index].toUpperCase() : krow.keys[index]) }
                        }
                    }
                }
            }
            Row {
                spacing: root.u * 0.8
                Btn { label: kbSym ? "abc" : "123/#"; big: true; onTapped: kbSym = !kbSym }
                Btn { label: "Shift"; big: true; on: kbShift; onTapped: kbShift = !kbShift }
                Btn { label: "Space"; big: true; width: root.u * 22; onTapped: kbText += " " }
                Btn { label: "Del"; big: true; onTapped: kbText = kbText.slice(0, -1) }
                Btn { label: "Clear"; big: true; onTapped: kbText = "" }
            }
            Row {
                spacing: root.u * 0.8
                Btn { label: "Cancel"; big: true; width: root.u * 26; onTapped: kbOpen = false }
                Btn { label: "OK"; big: true; width: root.u * 62; on: true; onTapped: { var f = kbDone, v = kbText; kbOpen = false; if (f) f(v); } }
            }
        }
    }

    // ================================================================== app logic
    // ---- files
    property string cwd: "/home/root"
    property var fileItems: []
    property string selName: ""
    property var clipb: ({ p: "", m: "" })
    function lsDir(p) {
        selName = "";
        jget("/ls?path=" + enc(p), function (o, e) {
            if (!o) { say(e); return; }
            if (o.error) { say(o.error); return; }
            cwd = o.path; fileItems = sortItems(o.items); fpg.idx = 0; note = "";
        });
    }
    function fileOp(op, a, b) {
        jget("/op?op=" + op + "&a=" + enc(a) + "&b=" + enc(b), function (o, e) {
            if (!o) { say(e); return; }
            say(o.ok ? "Done." : (o.msg || "Failed"));
            lsDir(cwd);
        });
    }
    // ---- viewer
    property string vPath: ""
    property var vLines: []
    property bool vEdit: false
    property bool vDirty: false
    property int vSize: 0
    function viewFile(p) {
        vPath = p; vEdit = false; vDirty = false; vp.idx = 0;
        var it = fileItems.filter(function (i) { return cwd + "/" + i.n === p; });
        vSize = it.length ? it[0].s : 0;
        api("/cat?path=" + enc(p) + "&max=24000", function (t, e) {
            if (t === null) { say(e); return; }
            vLines = t.replace(/\r/g, "").split("\n");
            if (vLines.length && vLines[vLines.length - 1] === "") vLines.pop();
            page = "view"; note = vSize > 24000 ? "Showing the first 24 KB (read only)." : "";
        });
    }
    function saveView() {
        api("/put?path=" + enc(vPath), function (t, e) {
            if (t === null) { say(e); return; }
            vDirty = false; say("Saved.");
        }, vLines.join("\n") + "\n");
    }
    // ---- documents
    property var docTrail: []
    property var docItems: []
    property string docSel: ""
    property bool docImport: false
    function loadDocs() {
        docSel = ""; docImport = false;
        var id = docTrail.length ? docTrail[docTrail.length - 1].id : "";
        jget("/docs?id=" + enc(id), function (o, e) {
            if (!o) { say(e); return; }
            docItems = sortItems(o.map(function (d) { return { n: d.VissibleName || d.VisibleName, d: d.Type === "CollectionType", id: d.ID, t: d.fileType || "" }; }));
            dpg.idx = 0; note = "";
        });
    }
    function loadImports() {
        docSel = "";
        jget("/ls?path=" + enc("/home/root/import"), function (o, e) {
            if (!o) { say(e); return; }
            docItems = sortItems(o.items.filter(function (i) { return !i.d && /\.(pdf|epub)$/i.test(i.n); }).map(function (i) { return { n: i.n, d: false, id: i.n, t: sizeText(i.s) }; }));
            dpg.idx = 0;
            say(docItems.length ? "" : "Nothing in /home/root/import. Copy PDF/EPUB files there (scp, or the PC tools).");
        });
    }
    function exportDoc() {
        var d = docItems.filter(function (x) { return x.id === docSel; })[0];
        say("Exporting " + d.n + " (large notebooks take a while)...");
        jget("/docs/export?id=" + enc(docSel) + "&name=" + enc(d.n), function (o, e) { say(o ? (o.ok ? "Saved " + o.path : o.msg) : e); });
    }
    function importDoc() {
        say("Importing " + docSel + "...");
        jget("/docs/import?name=" + enc(docSel), function (o, e) { say(o ? o.msg : e); });
    }
    // ---- terminal
    property string termCwd: "/home/root"
    property var termLines: []
    property var termHist: []
    property int termOff: 0
    function termView() {
        var n = termPage.per, end = termLines.length - termOff, start = Math.max(0, end - n);
        return termLines.slice(start, Math.max(start, end));
    }
    function termAdd(text) {
        var out = termLines.slice();
        var raw = String(text).replace(/\r/g, "").replace(/\t/g, "    ").split("\n");
        for (var i = 0; i < raw.length; i++) {
            var l = raw[i];
            if (l.length === 0) { out.push(""); continue; }
            while (l.length > 62) { out.push(l.substring(0, 62)); l = l.substring(62); }
            out.push(l);
        }
        termLines = out.slice(-400); termOff = 0;
    }
    function termRun(line) {
        if (line.trim() === "") return;
        termHist = termHist.concat([line]);
        termAdd("$ " + line);
        termAdd("...running");
        jget("/exec?cwd=" + enc(termCwd), function (o, e) {
            termLines = termLines.slice(0, -1);
            if (!o) { termAdd("[" + e + "]"); return; }
            termAdd(o.out.replace(/\n+$/, ""));
            termCwd = o.cwd;
        }, line);
    }
    // ---- screen
    property string token: ""
    property string shareUrls: ""
    function loadScreen() {
        jget("/token", function (o, e) {
            if (!o) return;
            token = o.token;
            jget("/status", function (s) {
                if (!s) return;
                st = s;
                var ips = (s.ips || "").split(" ").filter(function (x) { return x.indexOf("/") > 0; }).map(function (x) { return x.split("/")[0]; });
                shareUrls = ips.map(function (ip) { return "http://" + ip + ":8751/stream?t=" + token; }).join("\n");
            });
        });
    }
    // ---- network
    function svc(name, on) {
        jget("/svc?name=" + name + "&on=" + (on ? 1 : 0), function (o, e) { say(o ? (o.msg || "Done.") : e); refreshStatus(); });
    }
    // ---- extensions
    property var extList: []
    property bool extDirty: false
    function loadExt() {
        jget("/ext", function (o, e) { if (o) { extList = o; epg.idx = 0; } else say(e); });
    }

    // ---- smartkitten
    property var kit: ({})
    function loadKitten() { jget("/kitten", function (o, e) { if (o) kit = o; else say(e); }); }
    function kitAct(a) {
        say("Working...");
        jget("/kitten/act?a=" + a, function (o, e) { say(o ? (o.msg || "Done.") : e); loadKitten(); });
    }
    // ---- update
    property var upd: ({})
    property bool updBusy: false
    property int updTries: 0
    function updAct(a) {
        updBusy = true; updTries = 0;
        jget("/update/act?a=" + a, function (o, e) {
            if (!o || !o.ok) say(o ? o.msg : e);
            updPoll.restart();
        });
    }
    Timer {
        id: updPoll; interval: 1500; repeat: true
        onTriggered: jget("/update", function (o, e) {
            if (o) upd = o;
            // the service restarts during an update, so a missed answer is not an error
            var busy = !o || ["checking", "downloading", "installing"].indexOf(o.state) >= 0;
            if (!busy || ++updTries > 120) { updPoll.stop(); updBusy = false; }
        })
    }
    // ---- tasks
    property bool taskSvc: false
    property var taskItems: []
    property string taskSel: ""
    function loadTasks() {
        taskSel = "";
        if (taskSvc) jget("/svcs", function (o, e) {
            if (!o) { say(e); return; }
            taskItems = o.items.map(function (i) { return { k: i.n, t: i.n, r: i.a + "/" + i.s }; }); tpg.idx = 0;
        });
        else jget("/ps", function (o, e) {
            if (!o) { say(e); return; }
            taskItems = o.map(function (i) { return { k: String(i.pid), t: i.name + "   (" + i.pid + ")", r: Math.round(i.rss / 1024) + " MB" }; }); tpg.idx = 0;
        });
    }
    function svcAct(a) {
        jget("/svcs?name=" + enc(taskSel) + "&act=" + a, function (o, e) { say(o ? (o.msg || a + " sent") : e); loadTasks(); });
    }
    // ---- screenshots
    property var shotItems: []
    property string shotFile: ""
    function loadShots() {
        jget("/ls?path=" + enc("/home/root/screenshots"), function (o, e) {
            if (!o || o.error) { shotItems = []; return; }
            shotItems = o.items.filter(function (i) { return !i.d; }).sort(function (a, b) { return a.n < b.n ? 1 : -1; }); spg.idx = 0;
        });
    }
    // ---- logs
    property var logLines: []
    property string logUnit: ""
    property int logOff: 0
    function loadLogs(unit) {
        logUnit = unit; logOff = 0;
        api("/logs?n=300&unit=" + enc(unit), function (t, e) {
            if (t === null) { say(e); return; }
            var out = [], raw = t.split("\n");
            for (var i = 0; i < raw.length; i++) { var l = raw[i].replace(/^\w+ \d+ [\d:]+ imx8mm-ferrari /, ""); while (l.length > 90) { out.push(l.substring(0, 90)); l = "  " + l.substring(90); } out.push(l); }
            logLines = out;
        });
    }

    // ---- browser
    property string webUrl: ""
    property string webTitle: ""
    property var webLines: []
    property var webLinks: []
    property var webHist: []
    property bool webLoading: false
    property bool webLinksView: false
    function webNorm(v) {
        v = v.trim();
        if (/^https?:\/\//i.test(v)) return v;
        if (v.indexOf(" ") < 0 && v.indexOf(".") > 0) return "https://" + v;
        return "https://lite.duckduckgo.com/lite/?q=" + encodeURIComponent(v);
    }
    function webGo(u, noHist) {
        if (webLoading) return;
        webLoading = true; webLinksView = false;
        var prev = webUrl;
        jget("/web?url=" + enc(u), function (o, e) {
            webLoading = false;
            if (!o) { say(e); return; }
            if (!noHist && prev !== "" && prev !== o.url) webHist = webHist.concat([prev]);
            webUrl = o.url; webTitle = o.title; webLines = o.lines; webLinks = o.links; wpg.idx = 0; note = "";
        });
    }
    function webBack() {
        if (webHist.length === 0) { say("No earlier page."); return; }
        var u = webHist[webHist.length - 1];
        webHist = webHist.slice(0, -1);
        webGo(u, true);
    }

    // ---- assistant
    property var llm: ({})
    property var aiMsgs: []
    property var aiLines: []
    property bool aiBusy: false
    function loadLlm() { jget("/llm", function (o, e) { if (o) { llm = o; if (o.running === "yes" && o.ready !== "yes" && !llmPoll.running) { llmWant = "start"; llmTries = 0; llmPoll.start(); } } else say(e); }); }
    property string llmWant: ""
    property int llmTries: 0
    function llmAct(a) {
        say(a === "start" ? "Loading model (up to a minute)..." : "Stopping...");
        llmWant = a; llmTries = 0;
        jget("/llm/act?a=" + a, function (o, e) { if (!o) { say(e); llmWant = ""; return; } llmPoll.start(); });
    }
    Timer {
        id: llmPoll; interval: 2500; repeat: true
        onTriggered: {
            llmTries++;
            jget("/llm", function (o, e) {
                if (o) llm = o;
                var done = !o || page !== "ai" || llmTries > 120 ||
                           (llmWant === "start" && o.ready === "yes") || (llmWant === "stop" && o.running === "no");
                if (done) { llmPoll.stop(); llmWant = ""; if (note.indexOf("Loading") === 0 || note === "Stopping...") note = ""; }
            });
        }
    }
    function aiRender() {
        var out = [];
        for (var i = 0; i < aiMsgs.length; i++) {
            var m = aiMsgs[i], raw = ((m.role === "user" ? "You: " : "AI: ") + m.content).replace(/\r/g, "").split("\n");
            for (var j = 0; j < raw.length; j++) {
                var l = raw[j];
                if (l.length === 0) { out.push(""); continue; }
                while (l.length > 62) { var c = l.lastIndexOf(" ", 62); if (c < 20) c = 62; out.push(l.substring(0, c)); l = l.substring(c).replace(/^ /, ""); }
                out.push(l);
            }
            out.push("");
        }
        if (aiBusy) out.push("...thinking");
        aiLines = out;
        apg.idx = Math.max(0, Math.ceil(out.length / aiPage.per) - 1);
    }
    function aiAsk(text) {
        if (aiBusy || text.trim() === "") return;
        if (llm.ready !== "yes") { say("Start the model first (Start model, then wait until it says Ready)."); return; }
        aiMsgs = aiMsgs.concat([{ role: "user", content: text }]);
        aiBusy = true; aiRender();
        var hist = aiMsgs.slice(-6);
        var req = { messages: [{ role: "system", content: "You are a concise, helpful assistant running offline on an e-ink tablet. Keep answers short." }].concat(hist), max_tokens: 220, temperature: 0.6 };
        jget("/llm/chat", function (o, e) {
            aiBusy = false;
            var ans = (o && o.choices && o.choices[0]) ? o.choices[0].message.content.trim() : "[no answer: " + (e || "model not responding") + "]";
            aiMsgs = aiMsgs.concat([{ role: "assistant", content: ans }]); aiRender();
        }, JSON.stringify(req));
    }
}
