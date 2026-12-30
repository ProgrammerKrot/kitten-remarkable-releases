import QtQuick
import "Kitten.js" as Kitten
import "Pdf.js" as Pdf

// SmartKitten for the tablet: your account, your projects, and this tablet's documents going into them.
// The look follows the web board (light theme), the sizes follow a finger and an e-ink screen: big targets,
// pages instead of scrolling, no animations.
Rectangle {
    id: root
    anchors.fill: parent
    color: "white"

    signal close
    function unloading() { if (page === "sheet") keepDrawing(); }

    readonly property real u: Math.max(width, 600) / 100
    readonly property color ink: "#0b0f0d"
    readonly property color dim: "#56605b"
    readonly property color line: "#c9cfcb"
    readonly property color soft: "#f4f6f5"
    readonly property color green: "#0c9a5e"
    readonly property color deep: "#265c3c"
    readonly property color red: "#c5282d"

    property string page: "start"      // start, login, tablet, files, drawings, sheet, projects, account
    property string note: ""
    property bool bad: false
    property var session: ({})
    property var user: ({})
    property var projects: []
    property var project: null
    property string folder: ""         // inside the project, "" = the root
    property var memory: ({})

    function say(text) { note = text || ""; bad = false; }
    function trouble(error) {
        note = error.message; bad = true;
        if (error.signedOut && page !== "login") { if (page === "sheet") keepDrawing(); user = {}; page = "login"; }
    }
    function icon(name) { return "icons/" + name + ".png"; }
    function when(iso) { return iso ? String(iso).slice(0, 10) : ""; }
    function sizeText(n) { return !n ? "" : n < 1048576 ? Math.max(1, Math.round(n / 1024)) + " KB" : (n / 1048576).toFixed(1) + " MB"; }

    // ---------------------------------------------------------------- account
    Component.onCompleted: begin()
    function begin() {
        say("Connecting...");
        Kitten.getSession(function (s, error) {
            if (error) { trouble(error); return; }
            session = s;
            if (!s.signedIn) { say(""); page = "login"; return; }
            enter();
        });
    }
    function enter() {
        say("Loading your workspace...");
        Kitten.getCurrentUser(function (me, error) {
            if (error) { trouble(error); return; }
            user = me;
            Kitten.readState(function (state) {
                memory = state;
                loadProjects(function () {
                    say("");
                    const last = projects.filter(function (p) { return p.id === memory.project; })[0];
                    if (last) { project = last; folder = memory.folder || ""; go("tablet"); }
                    else go("projects");
                });
            });
        });
    }
    property string email: ""
    property string password: ""
    property bool remember: true
    property bool showPassword: false
    property bool busy: false
    function signIn() {
        if (busy) return;
        if (!/^\S+@\S+$|^\S+$/.test(email.trim()) || password === "") { note = "Enter your email and password."; bad = true; return; }
        busy = true; keyboard = ""; say("Signing in...");
        Kitten.login(email, password, remember, function (ok, error) {
            busy = false; password = "";
            if (error) { trouble(error); return; }
            enter();
        });
    }
    function signOut() {
        Kitten.logout(function (ok, error) {
            if (error) { trouble(error); return; }
            user = {}; projects = []; project = null; documents = []; picked = {}; say(""); page = "login";
        });
    }

    // ---------------------------------------------------------------- navigation
    function go(p) {
        say(""); keyboard = ""; chosen = null; armed = "";
        if ((p === "files" || p === "drawings") && !project) p = "projects";
        page = p;
        if (p === "tablet") loadLibrary();
        if (p === "files") loadDocuments();
        if (p === "projects") loadProjects(null);
        if (p === "drawings") loadDrawings();
        if (p === "account") loadTablet();
    }
    function loadProjects(then) {
        Kitten.findProjects(function (r, error) {
            if (error) { trouble(error); return; }
            projects = r.items.filter(function (p) { return !p.archived_at; });
            if (then) then();
        });
    }
    function openProject(p) {
        project = p; folder = ""; documents = [];
        remembered("project", p.id); remembered("folder", "");
        go("tablet");
    }
    function remembered(key, value) { memory[key] = value; Kitten.saveState(memory); }

    // ---------------------------------------------------------------- this tablet -> project
    property var trail: []             // [{ id, name }]
    property var library: []
    property bool libraryLoading: false
    property var picked: ({})          // id -> { id, name, folder, dir }
    property int pickedCount: 0
    property var results: ({})         // id -> "Added" or what went wrong
    property bool sending: false
    property bool stopping: false
    function loadLibrary() {
        const at = trail.length ? trail[trail.length - 1].id : "";
        libraryLoading = true;
        Kitten.library(at, function (list, error) {
            if (at !== (trail.length ? trail[trail.length - 1].id : "")) return;
            libraryLoading = false;
            library = list || [];
            if (error) { trouble(error); return; }
            tabletPager.idx = 0;
        });
    }
    function trailPath() { return trail.map(function (t) { return Kitten.cleanName(t.name); }).join("/"); }
    function pick(d, on) {
        const next = Object.assign({}, picked);
        if (on) next[d.id] = { id: d.id, name: d.name, folder: d.folder, dir: trailPath() }; else delete next[d.id];
        picked = next; pickedCount = Object.keys(next).length;
    }
    function pickAll() {
        const all = library.every(function (d) { return picked[d.id]; });
        const next = Object.assign({}, picked);
        library.forEach(function (d) { if (all) delete next[d.id]; else next[d.id] = { id: d.id, name: d.name, folder: d.folder, dir: trailPath() }; });
        picked = next; pickedCount = Object.keys(next).length;
    }
    function sendPicked() {
        if (sending || !pickedCount) return;
        if (!project) { go("projects"); return; }
        sending = true; stopping = false; say("Reading the library...");
        const to = project, base = folder || Kitten.UPLOAD_FOLDER;
        Kitten.collect(Object.keys(picked).map(function (id) { return picked[id]; }), function (list, error) {
            if (error) { sending = false; trouble(error); return; }
            const seen = {};
            list = list.filter(function (d) { const again = seen[d.id]; seen[d.id] = true; return !again; });
            let added = 0, failed = 0, last = null;
            function next(i) {
                if (i === list.length || stopping || (last && last.signedOut)) {
                    sending = false; picked = {}; pickedCount = 0;
                    if (last && last.signedOut) { trouble(last); return; }
                    say(added + " of " + list.length + " sent to " + to.name + (failed ? ". " + failed + " failed: " + last.message : stopping ? ". Stopped." : "."));
                    bad = failed > 0;
                    return;
                }
                const d = list[i], key = to.id + ":" + d.id;
                say("Sending " + (i + 1) + " of " + list.length + ": " + d.name);
                Kitten.storeProjectPdf(to.id, Kitten.normalizePath(base + "/" + (d.dir || "")).replace(/\/$/, ""), Kitten.pdfName(d.name), { libraryId: d.id },
                    (memory.sent || {})[key] || null, function (made, error) {
                        const r = Object.assign({}, results);
                        if (error) { failed++; last = error; r[d.id] = "Not sent"; }
                        else { added++; r[d.id] = "In SmartKitten"; const sent = memory.sent || {}; sent[key] = made.id; remembered("sent", sent); }
                        results = r;
                        next(i + 1);
                    });
            }
            next(0);
        });
    }

    // ---------------------------------------------------------------- project files
    property var documents: []
    property bool documentsLoading: false
    property var chosen: null
    property string armed: ""
    property string readerKind: ""     // "", text, image
    property var readerPages: []
    function loadDocuments() {
        const id = project.id;
        documentsLoading = true;
        Kitten.listDocuments(id, function (r, error) {
            if (!project || project.id !== id) return;
            documentsLoading = false;
            if (error) { trouble(error); return; }
            documents = r.items;
        });
    }
    readonly property var entries: {   // the open folder: folders first, then files
        const at = folder ? folder.toLowerCase() + "/" : "", folders = {}, files = [];
        documents.forEach(function (d) {
            const path = Kitten.normalizePath(d.title);
            if (path.toLowerCase().indexOf(at) !== 0) return;
            const rest = path.slice(at.length), cut = rest.indexOf("/");
            if (cut >= 0) folders[rest.slice(0, cut).toLowerCase()] = rest.slice(0, cut);
            else if (rest && !Kitten.hidden(path)) files.push({ name: rest, kind: Kitten.fileKind(rest), doc: d });
        });
        const byName = function (a, b) { return a.name.localeCompare(b.name); };
        return Object.keys(folders).map(function (k) { return { name: folders[k], kind: "folder", doc: null }; }).sort(byName).concat(files.sort(byName));
    }
    function openFolder(path) { folder = path; filesPager.idx = 0; chosen = null; say(""); remembered("folder", path); }
    function openText(entry) {
        say("Opening...");
        Kitten.readText(entry.doc.source_asset_id, function (text, error) {
            if (error) { trouble(error); return; }
            say("");
            const lines = [];
            text.replace(/\r/g, "").split("\n").forEach(function (l) {
                do { let c = l.length > 72 ? l.lastIndexOf(" ", 72) : l.length; if (c < 20) c = Math.min(l.length, 72); lines.push(l.slice(0, c)); l = l.slice(c).replace(/^ /, ""); } while (l.length);
            });
            readerPages = lines; readerPager.idx = 0; readerKind = "text";
        });
    }
    function toLibrary(entry) {
        say("Sending to this tablet...");
        Kitten.sendToLibrary(entry.doc.source_asset_id, Kitten.cleanName(entry.name), function (ok, error) {
            if (error) trouble(error); else say(entry.name + " is in the tablet's library.");
        });
    }

    // ---------------------------------------------------------------- drawing
    property var drawings: []
    property string drawingId: ""
    property var drawing: ({})         // { name, project, folder, documentId, sent, changed }
    property var sheets: [{ strokes: [] }]
    property int sheetIndex: 0
    property bool unsaved: false
    function loadDrawings() { Kitten.listDrawings(function (list, error) { if (error) trouble(error); else drawings = list; }); }
    function newDrawing() {
        const now = new Date(), two = function (n) { return (n < 10 ? "0" : "") + n; };
        drawingId = "d" + now.getTime();
        drawing = { name: "Drawing " + now.getFullYear() + "-" + two(now.getMonth() + 1) + "-" + two(now.getDate()) + " " + two(now.getHours()) + "." + two(now.getMinutes()),
            project: project.id, folder: folder, documentId: null, sent: false };
        sheets = [{ strokes: [] }]; unsaved = false; go("sheet"); showSheet(0);
    }
    function openDrawing(d) {
        Kitten.readDrawing(d.id, function (r, error) {
            if (error) { trouble(error); return; }
            drawingId = d.id; drawing = d.meta; sheets = r.pages; unsaved = false; go("sheet"); showSheet(0);
        });
    }
    function showSheet(i) { sheetIndex = i; sheet.load(sheets[i].strokes); }
    function keepSheet() { sheets[sheetIndex] = { strokes: sheet.strokes }; }
    function keepDrawing(then) {
        keepSheet();
        if (!unsaved) { if (then) then(); return; }
        Kitten.saveDrawing(drawingId, drawing, sheets, function (ok, error) {
            if (error) { trouble(error); return; }
            unsaved = false;
            if (then) then();
        });
    }
    function changedDrawing() { unsaved = true; if (drawing.sent) drawing = Object.assign({}, drawing, { sent: false }); saver.restart(); }
    Timer { id: saver; interval: 1500; onTriggered: if (sheet.drawing) restart(); else keepDrawing() }
    function uploadDrawing() {
        if (busy) return;
        const target = projects.filter(function (p) { return p.id === drawing.project; })[0];
        if (!target) { note = "The project of this drawing is not available any more."; bad = true; return; }
        saver.stop(); keepSheet();
        busy = true; say("Sending to " + target.name + "...");
        const id = drawingId;
        Kitten.storeProjectPdf(target.id, drawing.folder, Kitten.pdfName(drawing.name), { pdf: Pdf.make(drawing.name, sheets, sheet.unitsWide, sheet.unitsHigh) }, drawing.documentId, function (made, error) {
            busy = false;
            if (error) { trouble(error); return; }
            if (id !== drawingId) return;
            drawing = Object.assign({}, drawing, { documentId: made.id, sent: true });
            unsaved = true;
            keepDrawing();
            say("Sent: " + target.name + " / " + made.title);
        });
    }

    // ---------------------------------------------------------------- tablet connection
    property var myTablets: null
    readonly property bool connected: myTablets !== null && myTablets.some(function (t) { return t.handle === session.handle; })
    function loadTablet() { Kitten.getMyTablets(function (r, error) { if (error) { if (error.signedOut) trouble(error); } else myTablets = r.items; }); }
    function connectTablet() {
        Kitten.connectTablet(session.handle, function (r, error) {
            if (error) { trouble(error.status === 409 ? { message: "This tablet is connected to another account." } : error); return; }
            say("Connected. The website can now send documents to @" + session.handle + "."); loadTablet();
        });
    }

    // ---------------------------------------------------------------- keyboard target
    property string keyboard: ""       // "", email, password, name
    property string naming: ""
    function typed(t) { if (keyboard === "email") email += t; else if (keyboard === "password") password += t; else naming += t; }
    function erased() {
        if (keyboard === "email") email = email.slice(0, -1); else if (keyboard === "password") password = password.slice(0, -1); else naming = naming.slice(0, -1);
    }
    function entered() {
        if (keyboard === "email") keyboard = "password";
        else if (keyboard === "password") signIn();
        else { keyboard = ""; if (naming.trim()) { drawing = Object.assign({}, drawing, { name: Kitten.cleanName(naming) }); changedDrawing(); } }
    }

    // ================================================================ pieces
    component Pic: Image { property string name: ""; source: name ? root.icon(name) : ""; width: root.u * 3.4; height: width; smooth: true; fillMode: Image.PreserveAspectFit }
    component Label: Text { color: root.ink; font.pixelSize: root.u * 2.5; elide: Text.ElideRight; textFormat: Text.PlainText }
    component Btn: Rectangle {
        id: b
        property string label: ""
        property string pic: ""
        property bool on: false        // filled
        property bool strong: false    // outlined twice as strong
        property bool off: false
        signal tapped
        width: Math.max(root.u * 6.4, inner.width + root.u * (label ? 3.6 : 2.6))
        height: root.u * 6.4
        radius: root.u * 1.2
        color: off ? root.soft : area.pressed ? root.ink : on ? root.deep : "white"
        border { width: strong ? 5 : 2; color: off ? root.line : on ? root.deep : strong ? root.ink : root.line }
        readonly property bool light: !off && (on || area.pressed)
        Row {
            id: inner
            anchors.centerIn: parent
            spacing: root.u
            Pic { visible: b.pic !== ""; name: b.pic ? b.pic + (b.light ? "-w" : "") : ""; anchors.verticalCenter: parent.verticalCenter; opacity: b.off ? 0.35 : 1 }
            Label { visible: b.label !== ""; text: b.label; color: b.off ? "#8a938e" : b.light ? "white" : root.ink; anchors.verticalCenter: parent.verticalCenter }
        }
        MouseArea { id: area; anchors.fill: parent; enabled: !b.off; onClicked: b.tapped() }
    }
    component Pager: Row {
        id: pg
        property int count: 0
        property int per: 10
        property int idx: 0
        readonly property int pages: Math.max(1, Math.ceil(count / per))
        onPagesChanged: if (idx >= pages) idx = pages - 1
        spacing: root.u
        visible: pages > 1
        Btn { pic: "left"; off: pg.idx === 0; onTapped: pg.idx-- }
        Label { text: (pg.idx + 1) + " / " + pg.pages; anchors.verticalCenter: parent.verticalCenter }
        Btn { pic: "right"; off: pg.idx >= pg.pages - 1; onTapped: pg.idx++ }
    }
    component Line: Rectangle {        // one row of a list
        id: ln
        property string pic: ""
        property string title: ""
        property string info: ""
        property color infoColor: root.dim
        property bool tick: false      // has a tick box
        property bool ticked: false
        property bool open: false      // chevron
        property bool selected: false
        signal tapped
        signal boxTapped
        width: parent ? parent.width : 0
        height: root.u * 7.6
        color: touch.pressed || selected ? root.soft : "white"
        Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 2; color: "#e3e7e4" }
        MouseArea { id: touch; anchors.fill: parent; onClicked: ln.tapped() }
        Item {
            id: box
            visible: ln.tick
            width: ln.tick ? root.u * 7 : root.u * 1.5; height: parent.height
            Rectangle {
                anchors.centerIn: parent; width: root.u * 3.6; height: width; radius: root.u * 0.7
                color: ln.ticked ? root.deep : "white"; border { width: 3; color: ln.ticked ? root.deep : "#8a938e" }
                Pic { anchors.centerIn: parent; name: "check-w"; visible: ln.ticked; width: root.u * 3 }
            }
            MouseArea { anchors.fill: parent; onClicked: ln.boxTapped() }
        }
        Pic { id: pi; name: ln.pic; anchors { left: box.right; verticalCenter: parent.verticalCenter } }
        Label { anchors { left: pi.right; leftMargin: root.u * 1.6; right: rt.left; rightMargin: root.u; verticalCenter: parent.verticalCenter } text: ln.title; elide: Text.ElideMiddle }
        Label { id: rt; anchors { right: ch.left; rightMargin: root.u; verticalCenter: parent.verticalCenter } text: ln.info; font.pixelSize: root.u * 2; color: ln.infoColor }
        Pic { id: ch; name: ln.open ? "right" : ""; width: ln.open ? root.u * 2.6 : 1; anchors { right: parent.right; rightMargin: root.u; verticalCenter: parent.verticalCenter } }
    }
    component Empty: Column {
        property string title: ""
        property string hint: ""
        anchors.centerIn: parent
        width: parent.width - root.u * 12
        spacing: root.u
        Label { width: parent.width; horizontalAlignment: Text.AlignHCenter; text: parent.title; font { pixelSize: root.u * 3; bold: true } }
        Label { width: parent.width; horizontalAlignment: Text.AlignHCenter; text: parent.hint; wrapMode: Text.WordWrap; color: root.dim }
    }
    component Field: Column {
        id: f
        property string label: ""
        property string value: ""
        property string hint: ""
        property bool focused: false
        signal tapped
        spacing: root.u * 0.9
        Label { text: f.label; font.bold: true; font.pixelSize: root.u * 2.2 }
        Rectangle {
            width: f.width; height: root.u * 7.6; radius: root.u
            color: root.soft; border { width: f.focused ? 5 : 2; color: f.focused ? root.deep : "#aeb8b1" }
            Label { anchors { left: parent.left; right: parent.right; margins: root.u * 2; verticalCenter: parent.verticalCenter } text: f.value ? f.value + (f.focused ? "|" : "") : f.focused ? "|" : f.hint; color: f.value || f.focused ? root.ink : "#77827b"; font.pixelSize: root.u * 2.8; elide: Text.ElideLeft }
            MouseArea { anchors.fill: parent; onClicked: f.tapped() }
        }
    }

    // ================================================================ sign in
    Item {
        anchors.fill: parent
        visible: page === "login" || page === "start"
        Row {
            x: root.u * 6; y: root.u * 5; spacing: root.u * 1.6
            Image { source: "logo.png"; height: root.u * 7; width: height; fillMode: Image.PreserveAspectFit; smooth: true }
            Label { text: "SmartKitten"; font { pixelSize: root.u * 3.6; bold: true } anchors.verticalCenter: parent.verticalCenter }
        }
        Btn { anchors { right: parent.right; rightMargin: root.u * 6 } y: root.u * 5.3; pic: "close"; label: "Close"; onTapped: root.close() }
        Btn { visible: page === "start" && bad; anchors.centerIn: parent; label: "Try again"; pic: "refresh"; onTapped: begin() }
        Column {
            visible: page === "login"
            x: (parent.width - width) / 2; y: root.u * (keyboard ? 15 : 30)
            width: root.u * 68
            spacing: root.u * 2.6
            Column {
                width: parent.width; spacing: root.u
                Label { text: "Log in"; font { pixelSize: root.u * 6.4; bold: true } }
                Label { text: "Continue to your SmartKitten workspace."; color: root.dim }
            }
            Field { width: parent.width; label: "Email address"; hint: "you@example.com"; value: email; focused: keyboard === "email"; onTapped: keyboard = "email" }
            Item {
                width: parent.width; height: secret.height
                Field { id: secret; width: parent.width - root.u * 8; label: "Password"; hint: "Enter your password"; value: showPassword ? password : password.replace(/./g, "•"); focused: keyboard === "password"; onTapped: keyboard = "password" }
                Btn { anchors { right: parent.right; bottom: parent.bottom; bottomMargin: root.u * 0.6 } pic: showPassword ? "eye-off" : "eye"; onTapped: showPassword = !showPassword }
            }
            Line { width: parent.width; tick: true; ticked: remember; title: "Remember me on this tablet"; onTapped: remember = !remember; onBoxTapped: remember = !remember; color: "white" }
            Btn { width: parent.width; height: root.u * 8; on: true; off: busy; label: busy ? "Signing in..." : "Log in"; onTapped: signIn() }
            Label { visible: !keyboard; width: parent.width; wrapMode: Text.WordWrap; color: root.dim; font.pixelSize: root.u * 2.1; text: "New to SmartKitten? Create an account at " + (session.server || "smartkitten.net") + ". Google sign-in works only on the website." }
        }
    }

    // ================================================================ workspace
    Item {
        id: shell
        anchors.fill: parent
        visible: ["tablet", "files", "drawings", "projects", "account"].indexOf(page) >= 0

        Rectangle {                    // title pill
            id: pill
            x: root.u * 2; y: root.u * 2; height: root.u * 8; radius: root.u * 1.6
            width: Math.min(root.u * 74, brand.width + root.u * 4)
            border { width: 2; color: root.line }
            Row {
                id: brand
                anchors { left: parent.left; leftMargin: root.u * 1.6; verticalCenter: parent.verticalCenter }
                spacing: root.u * 1.4
                Image { source: "logo.png"; height: root.u * 5.4; width: height; fillMode: Image.PreserveAspectFit; smooth: true; anchors.verticalCenter: parent.verticalCenter }
                Label { text: "SmartKitten"; font { bold: true; pixelSize: root.u * 2.8 } anchors.verticalCenter: parent.verticalCenter }
                Rectangle { width: 2; height: root.u * 4; color: root.line; anchors.verticalCenter: parent.verticalCenter }
                Label { text: project ? project.name : "Choose a project"; width: Math.min(implicitWidth, root.u * 40); color: root.dim; font.bold: true; anchors.verticalCenter: parent.verticalCenter }
            }
            MouseArea { anchors.fill: parent; onClicked: go("projects") }
        }
        Btn { anchors { right: parent.right; rightMargin: root.u * 2 } y: root.u * 2.8; pic: "close"; label: "Close"; onTapped: root.close() }

        Rectangle {                    // dock
            id: dock
            x: root.u * 2; y: root.u * 12; width: root.u * 12; height: tools.height + root.u * 2; radius: root.u * 1.8
            border { width: 2; color: root.line }
            Column {
                id: tools
                y: root.u; width: parent.width
                Repeater {
                    model: [["tablet", "tablet", "Tablet"], ["files", "folder", "Project"], ["drawings", "pen", "Draw"], ["account", "user", "Account"]]
                    delegate: Item {
                        readonly property bool here: page === modelData[0]
                        width: dock.width; height: root.u * 11
                        Rectangle { anchors { fill: parent; margins: root.u * 0.7 } radius: root.u * 1.3; color: here ? root.ink : "white" }
                        Column {
                            anchors.centerIn: parent; spacing: root.u * 0.6
                            Pic { name: modelData[1] + (here ? "-w" : ""); width: root.u * 4; anchors.horizontalCenter: parent.horizontalCenter }
                            Label { text: modelData[2]; font.pixelSize: root.u * 2; color: here ? "white" : root.ink; anchors.horizontalCenter: parent.horizontalCenter }
                        }
                        MouseArea { anchors.fill: parent; onClicked: go(modelData[0]) }
                    }
                }
            }
        }

        Rectangle {                    // the open panel
            id: card
            anchors { left: dock.right; leftMargin: root.u * 1.6; right: parent.right; rightMargin: root.u * 2; top: dock.top; bottom: parent.bottom; bottomMargin: root.u * 2 }
            radius: root.u * 1.8
            border { width: 2; color: root.line }
            readonly property real listTop: root.u * 17
            readonly property real footer: root.u * (note ? 17 : 10)
            readonly property int per: Math.max(3, Math.floor((height - listTop - footer) / (root.u * 7.6)))

            // ---- this tablet
            Item {
                anchors { fill: parent; margins: root.u * 2 }
                visible: page === "tablet"
                Label { id: tt; text: trail.length ? trail[trail.length - 1].name : "Documents on this tablet"; width: parent.width - root.u * 20; font { pixelSize: root.u * 3.4; bold: true } }
                Btn { anchors.right: parent.right; y: -root.u * 0.8; visible: trail.length > 0; pic: "left"; label: "Back"; onTapped: { trail = trail.slice(0, -1); loadLibrary(); } }
                Row {
                    y: root.u * 7; spacing: root.u * 1.4
                    Label { text: "Goes to"; color: root.dim; anchors.verticalCenter: parent.verticalCenter }
                    Btn { pic: "folder-c"; label: project ? project.name.slice(0, 22) + " / " + (folder || Kitten.UPLOAD_FOLDER).slice(-22) : "Choose a project"; off: sending; onTapped: go(project ? "files" : "projects") }
                }
                Column {
                    y: card.listTop - root.u * 2; width: parent.width
                    Repeater {
                        model: library.slice(tabletPager.idx * card.per, (tabletPager.idx + 1) * card.per)
                        delegate: Line {
                            tick: true; ticked: !!picked[modelData.id]; open: modelData.folder
                            pic: modelData.folder ? "folder-c" : modelData.type === "notebook" ? "note-c" : "pdf-c"
                            title: modelData.name
                            info: results[modelData.id] || (modelData.folder ? "" : modelData.type)
                            infoColor: results[modelData.id] === "Not sent" ? root.red : results[modelData.id] ? root.green : root.dim
                            onBoxTapped: if (!sending) pick(modelData, !ticked)
                            onTapped: { if (sending) return; if (modelData.folder) { trail = trail.concat([{ id: modelData.id, name: modelData.name }]); loadLibrary(); } else pick(modelData, !ticked); }
                        }
                    }
                }
                Empty { visible: library.length === 0; title: libraryLoading ? "Reading the library..." : bad ? "The library is not available" : "This folder is empty"; hint: bad && !libraryLoading ? "Turn on Settings > Storage > USB web interface, then open this page again." : "" }
            }

            // ---- project files
            Item {
                id: filesPage
                anchors { fill: parent; margins: root.u * 2 }
                visible: page === "files"
                Label { text: folder ? Kitten.fileName(folder) : "Project files"; width: parent.width - root.u * 20; font { pixelSize: root.u * 3.4; bold: true } }
                Btn { anchors.right: parent.right; y: -root.u * 0.8; visible: folder !== ""; pic: "left"; label: "Back"; onTapped: openFolder(folder.indexOf("/") < 0 ? "" : folder.replace(/\/[^\/]*$/, "")) }
                Row {
                    y: root.u * 7; spacing: root.u
                    Btn { pic: "tablet"; label: "Add from this tablet"; onTapped: go("tablet") }
                    Btn { pic: "pen"; label: "Draw"; onTapped: newDrawing() }
                    Btn { pic: "refresh"; onTapped: { say(""); loadDocuments(); } }
                }
                Column {
                    y: card.listTop - root.u * 2; width: parent.width
                    Repeater {
                        model: entries.slice(filesPager.idx * card.per, (filesPager.idx + 1) * card.per)
                        delegate: Line {
                            pic: modelData.kind + (modelData.kind === "file" ? "" : "-c"); title: modelData.name; open: modelData.kind === "folder"
                            info: modelData.doc ? sizeText(modelData.doc.source_size_bytes) + "   " + when(modelData.doc.updated_at) : ""
                            selected: chosen !== null && modelData.doc !== null && chosen.doc.id === modelData.doc.id
                            onTapped: { say(""); if (modelData.kind === "folder") openFolder(folder ? folder + "/" + modelData.name : modelData.name); else chosen = modelData; }
                        }
                    }
                }
                Empty { visible: entries.length === 0; title: documentsLoading ? "Loading files..." : "No files yet"; hint: documentsLoading ? "" : "Add documents from this tablet, or draw something." }
            }

            // ---- drawings
            Item {
                anchors { fill: parent; margins: root.u * 2 }
                visible: page === "drawings"
                Label { text: "Drawings"; font { pixelSize: root.u * 3.4; bold: true } }
                Btn { y: root.u * 7; on: true; pic: "plus"; label: "New drawing"; onTapped: newDrawing() }
                Column {
                    y: card.listTop - root.u * 2; width: parent.width
                    Repeater {
                        model: drawings.slice(drawingsPager.idx * card.per, (drawingsPager.idx + 1) * card.per)
                        delegate: Item {
                            width: parent.width; height: root.u * 7.6
                            Line { width: parent.width - root.u * 8; pic: "pen"; title: modelData.meta.name; info: modelData.meta.sent ? "In SmartKitten" : modelData.meta.documentId ? "Changed" : "On this tablet"; infoColor: modelData.meta.sent ? root.green : root.dim; onTapped: openDrawing(modelData) }
                            Btn {
                                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                                pic: "trash"; strong: armed === modelData.id
                                onTapped: {
                                    if (armed !== modelData.id) { armed = modelData.id; say("Tap again to delete “" + modelData.meta.name + "” from this tablet. A copy in SmartKitten stays."); return; }
                                    armed = ""; say("");
                                    Kitten.deleteDrawing(modelData.id, function (ok, error) { if (error) trouble(error); loadDrawings(); });
                                }
                            }
                        }
                    }
                }
                Empty { visible: drawings.length === 0; title: "No drawings yet"; hint: "Drawings are kept on this tablet and go to the project when you tap Upload." }
            }

            // ---- projects
            Item {
                id: projectsPage
                anchors { fill: parent; margins: root.u * 2 }
                visible: page === "projects"
                property string space: "personal"
                readonly property var list: projects.filter(function (p) { return p.space_type === space; })
                Label { text: "Projects"; font { pixelSize: root.u * 3.4; bold: true } }
                Row {
                    y: root.u * 7; spacing: root.u
                    Repeater {
                        model: [["personal", "Personal"], ["shared", "Shared"], ["organization", "Organization"]]
                        delegate: Btn { on: projectsPage.space === modelData[0]; label: modelData[1] + "  " + projects.filter(function (p) { return p.space_type === modelData[0]; }).length; onTapped: { projectsPage.space = modelData[0]; projectsPager.idx = 0; } }
                    }
                }
                Column {
                    y: card.listTop - root.u * 2; width: parent.width
                    Repeater {
                        model: projectsPage.list.slice(projectsPager.idx * card.per, (projectsPager.idx + 1) * card.per)
                        delegate: Line { pic: "folder-c"; title: modelData.name; info: when(modelData.updated_at); open: true; selected: project !== null && project.id === modelData.id; onTapped: if (!sending) openProject(modelData) }
                    }
                }
                Empty { visible: projectsPage.list.length === 0; title: "No projects here"; hint: "Create one at " + session.server + ", then open this page again." }
            }

            // ---- account
            Column {
                anchors { fill: parent; margins: root.u * 2 }
                visible: page === "account"
                spacing: root.u * 2.4
                Label { text: "Account"; font { pixelSize: root.u * 3.4; bold: true } }
                Row {
                    spacing: root.u * 2
                    Rectangle { width: root.u * 9; height: width; radius: width / 2; color: root.deep; Label { anchors.centerIn: parent; text: String(user.username || "?").charAt(0).toUpperCase(); color: "white"; font.pixelSize: root.u * 4.4 } }
                    Column {
                        anchors.verticalCenter: parent.verticalCenter; spacing: root.u * 0.6
                        Label { text: user.username || ""; font { bold: true; pixelSize: root.u * 3 } }
                        Label { text: (user.email || "") + "  ·  " + (session.server || ""); color: root.dim; font.pixelSize: root.u * 2.2 }
                    }
                }
                Btn { label: "Log out"; off: sending; onTapped: signOut() }
                Rectangle { width: parent.width; height: 2; color: root.line }
                Label { text: "This tablet"; font { pixelSize: root.u * 2.9; bold: true } }
                Label {
                    width: parent.width; wrapMode: Text.WordWrap; color: root.dim
                    text: !session.handle ? "It has no handle yet. KittyCat > Send to Kitten > Handle makes one."
                        : connected ? "@" + session.handle + " is connected to your account. The website can send documents here."
                        : "@" + session.handle + (myTablets === null ? "" : " is not connected to your account. Connect it to receive documents from the website.")
                }
                Btn { visible: !!session.handle && myTablets !== null && !connected; on: true; pic: "tablet"; label: "Connect this tablet"; onTapped: connectTablet() }
            }

            // ---- one line of news and the page's main action
            Column {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom; margins: root.u * 2 }
                spacing: root.u
                Rectangle {
                    visible: note !== ""; width: parent.width; height: root.u * 6; radius: root.u; color: root.soft
                    Rectangle { width: root.u * 0.6; height: parent.height; color: bad ? root.red : root.green }
                    Label { anchors { fill: parent; leftMargin: root.u * 2; rightMargin: root.u } verticalAlignment: Text.AlignVCenter; text: note; font.pixelSize: root.u * 2.1; wrapMode: Text.WordWrap; maximumLineCount: 2 }
                }
                Item {
                    width: parent.width; height: root.u * 6.4
                    Pager { id: tabletPager; visible: page === "tablet" && pages > 1; count: library.length; per: card.per }
                    Pager { id: filesPager; visible: page === "files" && pages > 1 && !chosen; count: entries.length; per: card.per }
                    Pager { id: drawingsPager; visible: page === "drawings" && pages > 1; count: drawings.length; per: card.per }
                    Pager { id: projectsPager; visible: page === "projects" && pages > 1; count: projectsPage.list.length; per: card.per }
                    Row {
                        anchors.right: parent.right; spacing: root.u
                        visible: page === "tablet"
                        Btn { visible: !sending && library.length > 0; label: library.length > 0 && library.every(function (d) { return picked[d.id]; }) ? "Clear" : "Select all"; onTapped: pickAll() }
                        Btn { visible: !sending; on: true; off: pickedCount === 0; pic: "upload"; label: pickedCount ? "Upload " + pickedCount : "Upload"; onTapped: sendPicked() }
                        Btn { visible: sending; off: stopping; label: stopping ? "Stopping..." : "Stop"; onTapped: stopping = true }
                    }
                    Row {
                        visible: page === "files" && chosen !== null; spacing: root.u
                        Btn { visible: chosen !== null && chosen.kind === "note"; on: true; label: "Read"; onTapped: openText(chosen) }
                        Btn { visible: chosen !== null && chosen.kind === "image"; on: true; label: "View"; onTapped: { picture.source = Kitten.imageUrl(chosen.doc.source_asset_id); readerKind = "image"; } }
                        Btn { visible: chosen !== null && /\.(pdf|epub)$/i.test(chosen.name); on: true; pic: "tablet"; label: "Put on this tablet"; onTapped: toLibrary(chosen) }
                        Label { visible: chosen !== null && chosen.kind === "file" && !/\.epub$/i.test(chosen.name); height: root.u * 6.4; verticalAlignment: Text.AlignVCenter; text: "This type opens only on the website."; color: root.dim }
                        Btn { label: "Cancel"; onTapped: chosen = null }
                    }
                }
            }
        }
    }

    // ================================================================ reader
    Rectangle {
        anchors.fill: parent
        visible: readerKind !== ""
        MouseArea { anchors.fill: parent }
        Btn { id: rb; x: root.u * 2; y: root.u * 2; pic: "left"; label: "Back"; onTapped: { readerKind = ""; picture.source = ""; readerPages = []; } }
        Label { anchors { left: rb.right; leftMargin: root.u * 2; right: parent.right; rightMargin: root.u * 2; verticalCenter: rb.verticalCenter } text: chosen ? chosen.name : ""; font.bold: true }
        Column {
            x: root.u * 4; y: root.u * 12; width: parent.width - root.u * 8
            visible: readerKind === "text"
            Repeater { model: readerPages.slice(readerPager.idx * readerPager.per, (readerPager.idx + 1) * readerPager.per); delegate: Label { width: parent.width; height: root.u * 3.9; text: modelData } }
        }
        Pager { id: readerPager; anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: root.u * 2 } visible: readerKind === "text" && pages > 1; count: readerPages.length; per: Math.max(5, Math.floor((root.height - root.u * 24) / (root.u * 3.9))) }
        Image { id: picture; visible: readerKind === "image"; anchors { fill: parent; topMargin: root.u * 11; margins: root.u * 2 } fillMode: Image.PreserveAspectFit; asynchronous: true; cache: false; sourceSize { width: 1600; height: 2200 } }
        Label { visible: readerKind === "image" && picture.status !== Image.Ready; anchors.centerIn: parent; text: picture.status === Image.Error ? "This picture cannot be shown on the tablet." : "Loading..."; color: root.dim }
    }

    // ================================================================ sheet
    Item {
        anchors.fill: parent
        visible: page === "sheet"
        Row {
            x: root.u * 2; y: root.u * 1.4; spacing: root.u
            Btn { pic: "left"; onTapped: { saver.stop(); keepDrawing(function () { go("drawings"); }); } }
            Btn { width: root.u * 47; label: (drawing.name || "").slice(0, 32); onTapped: { naming = drawing.name; keyboard = "name"; } }
            Btn { pic: "left"; off: sheetIndex === 0; onTapped: { keepSheet(); showSheet(sheetIndex - 1); } }
            Label { text: (sheetIndex + 1) + "/" + sheets.length; anchors.verticalCenter: parent.verticalCenter }
            Btn {
                pic: sheetIndex < sheets.length - 1 ? "right" : "plus"
                onTapped: { keepSheet(); if (sheetIndex === sheets.length - 1) { sheets = sheets.concat([{ strokes: [] }]); changedDrawing(); } showSheet(sheetIndex + 1); }
            }
        }
        Btn { anchors { right: parent.right; rightMargin: root.u * 2 } y: root.u * 1.4; on: true; off: busy; pic: "upload"; label: "Upload"; onTapped: uploadDrawing() }
        Row {
            x: root.u * 2; y: root.u * 9; spacing: root.u * 0.8
            Repeater { model: ["pen", "marker", "eraser"]; delegate: Btn { pic: modelData; strong: sheet.tool === modelData; onTapped: { sheet.tool = modelData; sheet.ink = modelData === "marker" ? "#ffe14d" : sheet.ink == "#ffe14d" ? root.ink : sheet.ink; } } }
            Item { width: root.u; height: 1 }
            Repeater {
                model: [2.5, 4, 8]
                delegate: Btn { strong: sheet.size === modelData; onTapped: sheet.size = modelData; Rectangle { anchors.centerIn: parent; width: modelData * root.u / 3; height: width; radius: width / 2; color: root.ink } }
            }
            Item { width: root.u; height: 1 }
            Repeater {
                model: sheet.tool === "marker" ? ["#ffe14d", "#8fe3b0", "#ffb3c7"] : ["#0b0f0d", "#1f5fd0", "#d0302f", "#0c9a5e"]
                delegate: Btn { strong: sheet.ink == modelData; onTapped: { sheet.ink = modelData; if (sheet.tool === "eraser") sheet.tool = "pen"; } Rectangle { anchors.centerIn: parent; width: root.u * 3.4; height: width; radius: width / 2; color: modelData } }
            }
            Item { width: root.u; height: 1 }
            Btn { pic: "undo"; off: sheet.done.length === 0; onTapped: sheet.undo() }
            Btn { pic: "redo"; off: sheet.undone.length === 0; onTapped: sheet.redo() }
        }
        Sheet {
            id: sheet
            readonly property real room: parent.height - root.u * 18
            width: Math.floor(Math.min(parent.width - root.u * 4, room * unitsWide / unitsHigh))
            height: Math.floor(width * unitsHigh / unitsWide)
            x: Math.floor((parent.width - width) / 2); y: Math.floor(root.u * 16.4)
            enabled: page === "sheet" && keyboard === ""
            onEdited: changedDrawing()
        }
        Rectangle { anchors { fill: sheet; margins: -2 } color: "transparent"; border { width: 2; color: root.line } }
        Rectangle {
            visible: note !== "" && page === "sheet"; anchors { bottom: parent.bottom; bottomMargin: root.u * 2; horizontalCenter: parent.horizontalCenter }
            width: Math.min(parent.width - root.u * 8, news.implicitWidth + root.u * 6); height: root.u * 6.4; radius: root.u; color: bad ? root.red : root.ink
            Label { id: news; anchors { fill: parent; margins: root.u } horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; text: note; color: "white"; font.pixelSize: root.u * 2.2 }
            MouseArea { anchors.fill: parent; onClicked: say("") }
        }
        Rectangle {
            visible: keyboard === "name"; anchors { bottom: parent.bottom; bottomMargin: board.height; left: parent.left; right: parent.right } height: root.u * 15; color: root.soft
            Field { x: root.u * 4; y: root.u * 1.5; width: parent.width - root.u * 8; label: "Name"; value: naming; focused: true }
        }
    }

    // the line of news on the sign-in page
    Label {
        visible: (page === "login" || page === "start") && note !== ""
        anchors { bottom: board.visible ? board.top : parent.bottom; bottomMargin: root.u * (board.visible ? 2 : 6); horizontalCenter: parent.horizontalCenter }
        width: parent.width - root.u * 12; horizontalAlignment: Text.AlignHCenter; wrapMode: Text.WordWrap
        text: note; color: bad ? root.red : root.dim; font.bold: bad
    }
    Keyboard {
        id: board
        u: root.u; visible: keyboard !== ""
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        enter: keyboard === "email" ? "Next" : keyboard === "password" ? "Log in" : "Save"
        onTyped: function (text) { root.typed(text); }
        onErase: root.erased()
        onAccepted: root.entered()
        onDismissed: keyboard = ""
    }
}
